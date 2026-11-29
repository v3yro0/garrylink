import { get as getHTTPS } from 'node:https';
import { createHmac, randomBytes, X509Certificate } from 'node:crypto';
import { createHash, timingSafeEqual } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { createServer } from 'node:https';
import { isIP } from 'node:net';
import { DatabaseSync } from 'node:sqlite';

const tokenPattern = /^[0-9a-f]{64}$/i;
const hash = value => createHash('sha256').update(value).digest();
const tokens = (process.env.GLINK_MASTER_TOKENS ?? '').split(',').filter(Boolean);
const selfRegistration = process.env.GLINK_MASTER_SELF_REGISTER === '1';
if ((!selfRegistration && tokens.length === 0) || tokens.length > 256 || tokens.some(token => !tokenPattern.test(token))) {
    throw Error('Configure GLINK_MASTER_TOKENS with 1–256 comma-separated, 64-character hexadecimal tokens.');
}
const allowed = tokens.map(token => hash(token.toLowerCase()));
const bind = process.env.GLINK_MASTER_BIND ?? '127.0.0.1';
const port = Number(process.env.GLINK_MASTER_PORT ?? 8443);
const integer = (value, min, max) => Number.isInteger(value) && value >= min && value <= max;
if (!isIP(bind) || !integer(port, 1, 65535)) throw Error('Invalid directory listen address.');
const certificate = readFileSync(process.env.GLINK_MASTER_CERT ?? '');
const key = readFileSync(process.env.GLINK_MASTER_KEY ?? '');
const db = new DatabaseSync(process.env.GLINK_MASTER_DB ?? 'glink-directory.sqlite');
db.exec(`
    PRAGMA journal_mode = WAL;
    CREATE TABLE IF NOT EXISTS listings (id TEXT PRIMARY KEY, seen INTEGER NOT NULL, payload TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS reports (id INTEGER PRIMARY KEY, listing TEXT NOT NULL, time INTEGER NOT NULL, reason TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS endpoint_claims (endpoint TEXT PRIMARY KEY, id TEXT NOT NULL, seen INTEGER NOT NULL);
    CREATE INDEX IF NOT EXISTS listing_seen ON listings(seen);
    CREATE INDEX IF NOT EXISTS report_time ON reports(time);
`);
const upsert = db.prepare('INSERT INTO listings VALUES (?, ?, ?) ON CONFLICT(id) DO UPDATE SET seen=excluded.seen,payload=excluded.payload');
const list = db.prepare('SELECT id,payload FROM listings WHERE seen > ? AND id > ? ORDER BY id LIMIT 13');
const listingExists = db.prepare('SELECT 1 FROM listings WHERE id = ? AND seen > ?');
const insertReport = db.prepare('INSERT INTO reports(listing,time,reason) VALUES (?,?,?)');
const sweepListings = db.prepare('DELETE FROM listings WHERE seen < ?');
const sweepReports = db.prepare('DELETE FROM reports WHERE time < ?');
const sweepClaims = db.prepare('DELETE FROM endpoint_claims WHERE seen < ?');
const claim = db.prepare(`INSERT INTO endpoint_claims VALUES (?, ?, ?)
    ON CONFLICT(endpoint) DO UPDATE SET id=excluded.id, seen=excluded.seen
    WHERE endpoint_claims.id=excluded.id OR endpoint_claims.seen <= excluded.seen-90`);
const active = new Map();
const probes = new Set();
const now = () => Math.floor(Date.now() / 1000);

setInterval(() => {
    const t = now();
    for (const [key, entry] of active) if (entry.until < t) active.delete(key);
    sweepListings.run(t - 86400);
    sweepReports.run(t - 30 * 86400);
    sweepClaims.run(t - 90);
}, 60000).unref();

function throttle(identity, limit, duration) {
    const t = now();
    let bucket = active.get(identity);
    if (!bucket || bucket.until <= t) {
        if (active.size >= 8192 && !bucket) return false;
        bucket = { until: t + duration, count: 0 };
        active.set(identity, bucket);
    }
    return ++bucket.count <= limit;
}

function publicHost(host) {
    if (typeof host !== 'string' || host.length > 253 || !/^[A-Za-z0-9.:-]+$/.test(host)) return false;
    if (isIP(host)) {
        if (bind === '127.0.0.1' || bind === '::1') return true;
        if (isIP(host) === 6) return /^[23][0-9a-f]{0,3}:/i.test(host);
        const [a, b] = host.split('.').map(Number);
        return a > 0 && a < 224 && a !== 10 && a !== 127 && !(a === 100 && b >= 64 && b <= 127) &&
            !(a === 169 && b === 254) && !(a === 172 && b >= 16 && b <= 31) && !(a === 192 && b === 168);
    }
    return host.includes('.') && host.split('.').every(label =>
        label.length <= 63 && /^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$/i.test(label));
}

function text(value, low, high) {
    return typeof value === 'string' && value.length >= low && value.length <= high && !/[\p{Cc}]/u.test(value);
}

function listing(value) {
    if (!value || !publicHost(value.host) || !integer(value.port, 1, 65535) || !text(value.name, 1, 80) ||
        !text(value.description, 0, 240) || !integer(value.maxPlayers, 1, 32) ||
        !integer(value.players, 0, value.maxPlayers) || !integer(value.protocol, 1, 65535) ||
        typeof value.password !== 'boolean' ||
        (value.map != null && (typeof value.map !== 'string' || !/^[A-Za-z0-9_-]{1,64}$/.test(value.map))) ||
        (value.nativePort != null && !integer(value.nativePort, 1, 65535))) return null;
    if (value.fingerprint != null && (typeof value.fingerprint !== 'string' || !/^[0-9a-f]{64}$/i.test(value.fingerprint))) return null;
    const { host, port, name, description, map, players, maxPlayers, protocol, password, nativePort } = value;
    return { host, port, name, description, map: map ?? null, players, maxPlayers, protocol, password, nativePort: nativePort ?? null, fingerprint: value.fingerprint?.toUpperCase() ?? null };
}

// Only the authenticated inbound socket's own numeric address can be probed.
async function reachable(address, port, certificate, fingerprint, secret) {
    const leaf = new X509Certificate(certificate);
    if (leaf.fingerprint256.replaceAll(':','') !== fingerprint ||
        Date.now() < Date.parse(leaf.validFrom) || Date.now() > Date.parse(leaf.validTo)) return false;
    return new Promise(resolve => {
        const nonce=randomBytes(32).toString('hex');
        const expected=createHmac('sha256',secret).update('glink-directory-v1:' + nonce).digest('hex').toUpperCase();
        const request = getHTTPS({hostname:address,port,path:'/v1/reachability/'+nonce,agent:false,
            ca:certificate,allowPartialTrustChain:true,minVersion:'TLSv1.2',rejectUnauthorized:true,
            checkServerIdentity:(_,peer)=>peer.fingerprint256===leaf.fingerprint256 ? undefined : Error('Certificate changed')
        }, response => {
            let data='';
            if (!response.socket.authorized || response.socket.getPeerCertificate().fingerprint256!==leaf.fingerprint256 ||
                response.statusCode!==200) { finish(false); return; }
            response.on('data',chunk=>{data+=chunk.toString('ascii'); if(data.length>64) finish(false);});
            response.once('end',()=>finish(data===expected));
            response.once('error',()=>finish(false));
        });
        const finish=result=>{clearTimeout(timer);request.destroy();resolve(result);};
        const timer=setTimeout(()=>finish(false),2500);
        request.once('error',()=>finish(false));
    });
}

function reply(res, status, body) {
    res.writeHead(status, {'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store'});
    res.end(JSON.stringify(body));
}

async function read(req) {
    const parts = [];
    let size = 0;
    for await (const part of req.iterator({destroyOnReturn: false})) {
        size += part.length;
        if (size > 8192) return null;
        parts.push(part);
    }
    try { return JSON.parse(Buffer.concat(parts).toString('utf8')); }
    catch { return null; }
}

const server = createServer({ cert: certificate, key, minVersion: 'TLSv1.2', requestTimeout: 8000, headersTimeout: 6000 },
    async (req, res) => {
        try {
            const url = new URL(req.url, 'https://directory.invalid');
            const source = req.socket.remoteAddress ?? '';
            const t = now();
            if (!throttle('http:' + source, 70, 30)) return reply(res, 429, {error: 'Rate limit'});
            if (req.method === 'GET' && url.pathname === '/v1/servers') {
                const after = url.searchParams.get('after') ?? '';
                if (after && !tokenPattern.test(after)) return reply(res, 400, {error: 'Invalid cursor'});
                const rows = list.all(t - 90, after);
                const listings = rows.slice(0, 12).map(row => ({id: row.id, server: JSON.parse(row.payload)}));
                return reply(res, 200, {listings, next: rows.length > 12 ? listings.at(-1).id : null});
            }
            if (req.method === 'PUT' && url.pathname === '/v1/hosts') {
                if (!selfRegistration) return reply(res,403,{error:'Self-registration disabled'});
                const auth = /^Bearer ([0-9a-f]{64})$/i.exec(req.headers.authorization ?? '');
                const address = source.replace(/^::ffff:/,'');
                if (!auth || !isIP(address) || !publicHost(address)) return reply(res,403,{error:'Public source required'});
                if (!throttle('probe:' + address,4,30)) return reply(res,429,{error:'Rate limit'});
                const body = await read(req);
                const entry = listing({...body?.server, host:address});
                if (!entry?.fingerprint || entry.port < 1024 || typeof body.certificate !== 'string' ||
                    body.certificate.length > 8192 || body.certificate.split('-----BEGIN CERTIFICATE-----').length !== 2)
                    return reply(res,400,{error:'Invalid public identity'});
                const endpoint=address+'|'+entry.port;
                if (probes.size>=16 || probes.has(endpoint)) return reply(res,429,{error:'Reachability probe busy'});
                let ok=false;
                probes.add(endpoint);
                try { ok=await reachable(address,entry.port,body.certificate,entry.fingerprint,auth[1]); } catch {}
                finally { probes.delete(endpoint); }
                if (!ok) return reply(res,422,{address,reachable:false,error:'Inbound TLS endpoint could not be verified'});
                // Scope the auto-publisher bearer to a proved server identity. A second
                // publisher cannot claim an existing listing merely by copying its public certificate.
                const id=hash('auto:' + auth[1].toLowerCase()).toString('hex');
                if (!claim.run(endpoint,id,t).changes) return reply(res,409,{error:'Endpoint is already registered'});
                upsert.run(id,t,JSON.stringify(entry));
                return reply(res,200,{id,address,reachable:true});
            }
            if (req.method === 'PUT' && url.pathname === '/v1/servers') {
                const authorization = /^Bearer ([0-9a-f]{64})$/i.exec(req.headers.authorization ?? '');
                const digest = authorization && hash(authorization[1].toLowerCase());
                if (!digest || !allowed.some(token => timingSafeEqual(token, digest))) return reply(res, 401, {error: 'Registration denied'});
                const id = digest.toString('hex');
                if (!throttle('register:' + id, 4, 30)) return reply(res, 429, {error: 'Rate limit'});
                const entry = listing(await read(req));
                if (!entry) return reply(res, 400, {error: 'Invalid listing'});
                upsert.run(id, t, JSON.stringify(entry));
                return reply(res, 200, {id});
            }
            const report = /^\/v1\/servers\/([0-9a-f]{64})\/report$/.exec(url.pathname);
            if (req.method === 'POST' && report) {
                if (!throttle('report:' + source, 3, 300)) return reply(res, 429, {error: 'Rate limit'});
                if (!listingExists.get(report[1], t - 90)) return reply(res, 404, {error: 'Listing unavailable'});
                const data = await read(req);
                const reason = typeof data?.reason === 'string' ? data.reason.trim() : '';
                if (!text(reason, 1, 240)) return reply(res, 400, {error: 'Invalid report'});
                insertReport.run(report[1], t, reason);
                return reply(res, 201, {accepted: true});
            }
            return reply(res, 404, {error: 'Unknown route'});
        } catch {
            if (!res.headersSent && !res.writableEnded) reply(res, 500, {error: 'Directory request failed'});
        }
    });
server.maxConnections = 256;
server.listen(port, bind, () => console.log('GLink Master listening on HTTPS port ' + port));
