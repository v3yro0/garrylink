using System.Diagnostics;
using System.Net;
using System.Net.Http.Json;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using GLink.Networking;
using GLink.Hosting;

namespace GLink.Bridge;

internal sealed class Discovery(string directory, string lease)
{
    private readonly RequestBudget budget = new(6,10000);

    public async Task Run(CancellationToken stopping)
    {
        var requestPath = Path.Combine(directory, "discovery-request.json");
        var statePath = Path.Combine(directory, "discovery.json");
        while (!stopping.IsCancellationRequested)
        {
            var request = Read(requestPath);
            if (request is not null && request.Lease == lease && request.Action is "lan" or "internet" or "report" &&
                request.Directory?.Length is null or <=512 && request.Pin?.Length is null or <=128 &&
                request.Adapter?.Length is null or <=45 && budget.Accept(request.Id))
            {
                DiscoveredServer[]? listings = null;
                string? error = null;
                try
                {
                    if (request.Action=="report" && (!Protocol.IsToken(request.ListingId) || !Protocol.IsDisplayText(request.Reason,240)))
                        throw new ArgumentException("Select a public listing and enter a report reason.");
                    if (!string.IsNullOrEmpty(request.Directory) &&
                        (!Uri.TryCreate(request.Directory,UriKind.Absolute,out var uri) || uri.Scheme!=Uri.UriSchemeHttps ||
                         uri.UserInfo.Length!=0 || uri.AbsolutePath!="/" || uri.Query.Length!=0 || uri.Fragment.Length!=0))
                        throw new ArgumentException("Enter a plain HTTPS directory origin.");
                    var fingerprint=Protocol.NormalizeFingerprint(request.Pin);
                    var approval = request.Action switch {
                        "lan" => "Scan the local subnet for GarryLink servers?",
                        "internet" => "Contact the GarryLink Internet directory?",
                        _ => "Send the selected listing report to the GarryLink Internet directory?"
                    };
                    if (request.Action!="lan")
                    {
                        approval += "\n\n"+(request.Directory?.Length>0 ? request.Directory : "Automatic directory configuration");
                        if (fingerprint is not null) approval += "\n\nExplicit TLS SHA-256\n"+fingerprint;
                    }
                    if (request.Action=="report")
                    {
                        string safe=string.Concat(request.Reason!.Select(c => char.GetUnicodeCategory(c)==System.Globalization.UnicodeCategory.Format ?
                            $"\\u{(int)c:X4}" : c.ToString()));
                        approval += "\n\nListing "+request.ListingId+"\n"+safe;
                    }
                    if (!await NativeApproval.Ask(approval,stopping)) throw new InvalidOperationException("Discovery was declined in Windows.");
                    using var timeout = CancellationTokenSource.CreateLinkedTokenSource(stopping);
                    timeout.CancelAfter(TimeSpan.FromSeconds(8));
                    switch (request.Action)
                    {
                        case "lan": listings = await Lan(request.Adapter, timeout.Token); break;
                        case "internet":
                        case "report":
                            if (string.IsNullOrWhiteSpace(request.Directory))
                            {
                                var endpoint = await DirectoryEndpoint.Find(timeout.Token);
                                request = request with { Directory = endpoint.Origin, Pin = endpoint.Pin };
                            }
                            if (request.Action == "report") await Report(request, timeout.Token);
                            else listings = await Internet(request, timeout.Token);
                            break;
                        default: throw new ArgumentException("Unsupported discovery action.");
                    }
                }
                catch (Exception ex) when (!stopping.IsCancellationRequested && ex is ArgumentException or IOException or
                    InvalidOperationException or HttpRequestException or JsonException or OperationCanceledException or SocketException)
                {
                    error = ex switch
                    {
                        HttpRequestException => "The directory did not provide a trusted HTTPS connection.",
                        OperationCanceledException => "Discovery timed out.",
                        JsonException => "Discovery returned invalid data.",
                        _ => ex.Message
                    };
                }
                var response = JsonSerializer.SerializeToUtf8Bytes(new { lease, id = request.Id, origin = request.Directory, listings, error }, Protocol.Json);
                await Write(statePath, response, stopping);
            }
            await Task.Delay(250, stopping);
        }
    }

    private static Request? Read(string path) => LocalIpc.Read<Request>(path,8192);

    private static async Task Write(string path, byte[] data, CancellationToken stopping)
    {
        var staging = path + "." + Guid.NewGuid().ToString("N");
        try
        {
            LocalIpc.CheckPath(Path.GetDirectoryName(path)!);
            await using (var file = new FileStream(staging, FileMode.CreateNew)) await file.WriteAsync(data, stopping);
            for (var retry = 0; retry < 12; retry++)
            {
                try { File.Move(staging, path, true); return; }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
                { await Task.Delay(125, stopping); }
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        finally
        {
            try { File.Delete(staging); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        }
    }

    private static async Task<DiscoveredServer[]> Lan(string? adapter, CancellationToken stopping)
    {
        var bind = AdapterAddress(adapter);
        using var client = new UdpClient(new IPEndPoint(bind ?? IPAddress.Any, 0)) { EnableBroadcast = true };
        var nonce = Protocol.RandomToken();
        var bytes = Encoding.ASCII.GetBytes("GLINK/1 " + nonce);
        var targets = Broadcasts(bind);
        var start = Stopwatch.GetTimestamp();
        var sending = Task.WhenAll(targets.Select(async target =>
        {
            try { await client.SendAsync(bytes, new IPEndPoint(target, Protocol.DiscoveryPort), stopping); }
            catch (SocketException) { }
        }));
        using var window = CancellationTokenSource.CreateLinkedTokenSource(stopping);
        window.CancelAfter(TimeSpan.FromMilliseconds(1250));
        var listings = new Dictionary<(string, int), DiscoveredServer>();
        while (listings.Count < 64)
        {
            UdpReceiveResult packet;
            try { packet = await client.ReceiveAsync(window.Token); }
            catch (OperationCanceledException) when (!stopping.IsCancellationRequested) { break; }
            catch (SocketException ex) when (ex.SocketErrorCode == SocketError.ConnectionReset) { continue; }
            if (packet.RemoteEndPoint.Port != Protocol.DiscoveryPort || packet.Buffer.Length > 1200 ||
                !IsLocalResponder(packet.RemoteEndPoint.Address,bind)) continue;
            try
            {
                var decoded = JsonSerializer.Deserialize<DiscoveryReply>(packet.Buffer, Protocol.Json);
                if (decoded?.Nonce != nonce || !Protocol.IsListing(decoded.Server) || decoded.Server.NativePort is not null) continue;
                var listing = decoded.Server with { Host = packet.RemoteEndPoint.Address.ToString() };
                listings.TryAdd((listing.Host, listing.Port), new(null, listing,
                    Math.Max(1,(int)Stopwatch.GetElapsedTime(start).TotalMilliseconds)));
            }
            catch (JsonException) { }
        }
        await sending;
        var routes = NetworkInterface.GetAllNetworkInterfaces().Where(n => n.OperationalStatus == OperationalStatus.Up &&
            n.NetworkInterfaceType is NetworkInterfaceType.Ethernet or NetworkInterfaceType.Wireless80211 &&
            !System.Text.RegularExpressions.Regex.IsMatch(n.Description, "virtual|vpn|hamachi|tap|tunnel|hyper-v|radmin",
                System.Text.RegularExpressions.RegexOptions.IgnoreCase))
            .SelectMany(n => n.GetIPProperties().UnicastAddresses)
            .Where(a => a.Address.AddressFamily == AddressFamily.InterNetwork).ToArray();
        bool PhysicalSubnet(string host)
        {
            var target = IPAddress.Parse(host).GetAddressBytes();
            return routes.Any(a => {
                var ip = a.Address.GetAddressBytes();
                var mask = a.IPv4Mask.GetAddressBytes();
                return Enumerable.Range(0, 4).All(i => (target[i] & mask[i]) == (ip[i] & mask[i]));
            });
        }
        return listings.Values.GroupBy(e => Guid.TryParseExact(e.Server.Instance, "N", out _) &&
                Protocol.IsToken(e.Server.Fingerprint) ? e.Server.Instance + e.Server.Fingerprint :
                (Protocol.IsToken(e.Server.Fingerprint) ? e.Server.Fingerprint!.ToUpperInvariant() : e.Server.Host) + ":" + e.Server.Port)
            .Select(group =>
            {
                var ordered = group.OrderBy(e => e.PingMs is null).ThenByDescending(e => PhysicalSubnet(e.Server.Host))
                    .ThenBy(e => e.PingMs).ToArray();
                return ordered[0] with { Endpoints = ordered.Select(e => e.Server.Host).Distinct().ToArray() };
            }).ToArray();
    }

    internal static string[] Interfaces() => NetworkInterface.GetAllNetworkInterfaces()
        .Where(n => n.OperationalStatus == OperationalStatus.Up)
        .SelectMany(n => n.GetIPProperties().UnicastAddresses)
        .Select(ip => ip.Address).Where(ip => ip.AddressFamily == AddressFamily.InterNetwork && !IPAddress.IsLoopback(ip))
        .Select(ip => ip.ToString()).Distinct().ToArray();

    internal static IPAddress? AdapterAddress(string? value)
    {
        if (string.IsNullOrEmpty(value)) return null;
        if (!Interfaces().Contains(value)) throw new ArgumentException("The selected LAN interface is offline.");
        return IPAddress.Parse(value);
    }

    private static bool IsPrivateLan(IPAddress address)
    {
        if (address.AddressFamily!=AddressFamily.InterNetwork) return false;
        var b=address.GetAddressBytes();
        return b[0] is 10 or 127 || b[0]==192 && b[1]==168 || b[0]==172 && b[1] is >=16 and <=31 ||
            b[0]==169 && b[1]==254 || b[0]==100 && b[1] is >=64 and <=127;
    }

    private static bool IsLocalResponder(IPAddress peer,IPAddress? bind)
    {
        if (IPAddress.IsLoopback(peer)) return bind is null || IPAddress.IsLoopback(bind);
        if (!IsPrivateLan(peer)) return false;
        var bytes=peer.GetAddressBytes();
        return NetworkInterface.GetAllNetworkInterfaces().Where(n=>n.OperationalStatus==OperationalStatus.Up)
            .SelectMany(n=>n.GetIPProperties().UnicastAddresses)
            .Where(a=>a.PrefixLength is >=1 and <=30 && IsPrivateLan(a.Address) && (bind is null || a.Address.Equals(bind)))
            .Any(a=>{
                var local=a.Address.GetAddressBytes();
                var mask=a.IPv4Mask.GetAddressBytes();
                return Enumerable.Range(0,4).All(i=>(local[i]&mask[i])==(bytes[i]&mask[i]));
            });
    }

    private static HashSet<IPAddress> Broadcasts(IPAddress? bind)
    {
        var addresses = new HashSet<IPAddress> { IPAddress.Loopback };
        if (bind is not null) addresses.Clear();
        foreach (var network in NetworkInterface.GetAllNetworkInterfaces().Where(n => n.OperationalStatus == OperationalStatus.Up))
        foreach (var ip in network.GetIPProperties().UnicastAddresses)
        {
            if (!IsPrivateLan(ip.Address) || ip.PrefixLength is < 1 or > 30 ||
                IPAddress.IsLoopback(ip.Address)) continue;
            if (bind is not null && !bind.Equals(ip.Address)) continue;
            var host = ip.Address.GetAddressBytes();
            var mask = ip.IPv4Mask.GetAddressBytes();
            for (var i = 0; i < host.Length; i++) host[i] = (byte)(host[i] | ~mask[i]);
            addresses.Add(new IPAddress(host));
        }
        return addresses;
    }

    private static HttpClient DirectoryClient(Request request)
    {
        if (!Uri.TryCreate(request.Directory, UriKind.Absolute, out var origin))
            throw new ArgumentException("Enter a directory HTTPS address.");
        return SecureHttp.Client(origin, request.Pin);
    }

    private sealed record Catalog(string Origin, long Time, Dictionary<string, DiscoveredServer> Entries);
    private volatile Catalog? catalog;

    internal ServerListing Resolve(string origin, string id, string? host, int port)
    {
        var current = catalog;
        if (current is null || current.Origin != origin || Environment.TickCount64 - current.Time > 90000 ||
            !current.Entries.TryGetValue(id, out var found) || found.Server.Port != port ||
            !string.Equals(found.Server.Host, host, StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("Refresh the Internet directory and select the server again.");
        return found.Server;
    }

    private async Task<DiscoveredServer[]> Internet(Request request, CancellationToken stopping)
    {
        using var client = DirectoryClient(request);
        var listings = new Dictionary<string, DiscoveredServer>(StringComparer.Ordinal);
        string? cursor = null;
        for (var page = 0; page < 8; page++)
        {
            using var response = await client.GetAsync(cursor is null ? "v1/servers" : "v1/servers?after=" + cursor,
                HttpCompletionOption.ResponseHeadersRead, stopping);
            if (!response.IsSuccessStatusCode) throw new IOException($"Directory returned HTTP {(int)response.StatusCode}.");
            var result = await SecureHttp.Read<DirectoryPage>(response, stopping);
            if (result.Listings is null || result.Listings.Length > 12) throw new JsonException("Invalid directory page.");
            foreach (var entry in result.Listings)
            {
                if (entry is not null && Protocol.IsToken(entry.Id) && Protocol.IsListing(entry.Server) && entry.Server.NativePort is null)
                    listings.TryAdd(entry.Id, new(entry.Id, entry.Server, null));
            }
            if (result.Next is null) break;
            if (!Protocol.IsToken(result.Next) || string.CompareOrdinal(cursor, result.Next) >= 0)
                throw new JsonException("Invalid directory pagination.");
            cursor = result.Next;
        }
        catalog = new Catalog(request.Directory!, Environment.TickCount64, listings);
        return listings.Values.ToArray();
    }

    private static async Task Report(Request request, CancellationToken stopping)
    {
        if (!Protocol.IsToken(request.ListingId) || !Protocol.IsDisplayText(request.Reason, 240))
            throw new ArgumentException("Select a public listing and enter a report reason.");
        using var client = DirectoryClient(request);
        using var message = new HttpRequestMessage(HttpMethod.Post, "v1/servers/" + request.ListingId + "/report")
        { Content = JsonContent.Create(new ListingReport(request.Reason!), options: Protocol.Json) };
        using var response = await client.SendAsync(message, HttpCompletionOption.ResponseHeadersRead, stopping);
        if (response.StatusCode != HttpStatusCode.Created)
            throw new IOException($"The directory refused the report (HTTP {(int)response.StatusCode}).");
    }

    private sealed record Request(string? Lease, string? Id, string? Action, string? Directory,
        string? Pin, string? ListingId, string? Reason, string? Adapter = null);
}
