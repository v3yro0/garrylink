using System.Net;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text.Json;
using System.Threading.RateLimiting;
using GLink.Hosting;
using GLink.Networking;
using GLink.Server;
using Microsoft.AspNetCore.RateLimiting;

var managed = args.Contains("--managed", StringComparer.Ordinal);
var development = !managed && args.Contains("--dev", StringComparer.Ordinal);
var start = managed ? ReadHostStart() : null;
var password = start?.Password ?? Environment.GetEnvironmentVariable("GLINK_SESSION_PASSWORD") ?? "";
if (!development && start is null && password.Length == 0)
{
    password = Protocol.RandomToken();
    Console.WriteLine("Generated session password (this run only): " + password);
}
if (!development && !HostConfiguration.ValidPassword(password))
    throw new InvalidOperationException("Enter a session password between 12 and 256 printable characters.");
if (password.Length > 256 || password.Any(char.IsControl))
    throw new InvalidOperationException("The configured session password is invalid.");

var name = start?.Configuration.Name ?? Environment.GetEnvironmentVariable("GLINK_SERVER_NAME")?.Trim() ?? "GLink experimental server";
if (name.Length is 0 or > 80 || name.Any(char.IsControl))
    throw new InvalidOperationException("The configured server name is invalid.");
var mapHash = managed ? start!.MapSha256 : Environment.GetEnvironmentVariable("GLINK_MAP_SHA256");
var mapName = managed ? (mapHash is null ? null : start!.Configuration.Map) : Environment.GetEnvironmentVariable("GLINK_MAP");
MapManifest? map = null;
if (mapName is not null || mapHash is not null)
{
    if (!Protocol.IsMapName(mapName) || !Protocol.IsToken(mapHash))
        throw new InvalidOperationException("Set both GLINK_MAP and GLINK_MAP_SHA256 to the authoritative BSP name and hash.");
    map = new(mapName!, mapHash!.ToLowerInvariant());
}

var addressText = managed ? "0.0.0.0" : Environment.GetEnvironmentVariable("GLINK_BIND") ?? "127.0.0.1";
var portText = start?.Configuration.Port.ToString() ?? Environment.GetEnvironmentVariable("GLINK_PORT") ?? Protocol.DefaultPort.ToString();
if (!IPAddress.TryParse(addressText, out var address) || !int.TryParse(portText, out var port) || port is < 1 or > 65535)
    throw new InvalidOperationException("Configure GLINK_BIND as an IP address and GLINK_PORT as a port.");
if (development && !IPAddress.IsLoopback(address))
    throw new InvalidOperationException("Development endpoints can bind only to a loopback address.");
using var cert = LoadCertificate(development, start);
if (!cert.HasPrivateKey) throw new InvalidOperationException("The TLS certificate needs a private key.");
var fingerprint = Convert.ToHexString(cert.GetCertHash(HashAlgorithmName.SHA256));
if (!managed) Console.WriteLine("TLS certificate SHA-256 " + fingerprint);

var builder = WebApplication.CreateSlimBuilder(managed ? [] : args.Where(arg => arg != "--dev").ToArray());
builder.Services.ConfigureHttpJsonOptions(json =>
{
    json.SerializerOptions.UnmappedMemberHandling=System.Text.Json.Serialization.JsonUnmappedMemberHandling.Disallow;
    json.SerializerOptions.NumberHandling=System.Text.Json.Serialization.JsonNumberHandling.Strict;
    json.SerializerOptions.MaxDepth=24;
});
if (managed) builder.Logging.AddFilter("Microsoft.AspNetCore", LogLevel.Warning);
builder.WebHost.ConfigureKestrel(options =>
{
    options.AddServerHeader = false;
    options.Limits.MaxRequestBodySize = Protocol.MaxMessageBytes;
    options.Limits.MaxRequestHeaderCount = 24;
    options.Limits.MaxConcurrentConnections = 128;
    options.Limits.RequestHeadersTimeout = TimeSpan.FromSeconds(8);
    options.Listen(address, port, listen => listen.UseHttps(https =>
    {
        https.ServerCertificate=cert;
        https.SslProtocols=System.Security.Authentication.SslProtocols.Tls12|System.Security.Authentication.SslProtocols.Tls13;
    }));
});
builder.Services.AddRateLimiter(options =>
{
    options.RejectionStatusCode = StatusCodes.Status429TooManyRequests;
    options.GlobalLimiter = PartitionedRateLimiter.Create<HttpContext, string>(context =>
        RateLimitPartition.GetFixedWindowLimiter((context.Connection.RemoteIpAddress?.ToString() ?? "") +
            (context.Request.Path == "/v1/world" ? "/world" : "/session"),
            _ => new FixedWindowRateLimiterOptions
            {
                PermitLimit = context.Request.Path == "/v1/world" ? 4000 : 160,
                Window = TimeSpan.FromSeconds(10),
                QueueLimit = 0
            }));
});

await using var app = builder.Build();
app.UseRateLimiter();
app.Use(async (context, next) =>
{
    if (start?.Configuration.Visibility == "LAN" &&
        (context.Connection.RemoteIpAddress is not { } remote || !DiscoveryPublisher.IsLanSource(remote)))
    {
        context.Response.StatusCode = StatusCodes.Status403Forbidden;
        return;
    }
    if (context.Request.ContentLength > Protocol.MaxMessageBytes)
    {
        context.Response.Headers.Connection = "close";
        context.Response.StatusCode = StatusCodes.Status413PayloadTooLarge;
        return;
    }
    await next(context);
});
var maximum = start?.Configuration.MaxPlayers ?? Protocol.MaxPlayers;
var worldMap = start?.Configuration.Map ?? map?.Name ?? Environment.GetEnvironmentVariable("GLINK_WORLD_MAP") ?? World.DefaultMap;
if (!Protocol.IsMapName(worldMap)) throw new InvalidOperationException("Invalid world map.");
var contentPath = Environment.GetEnvironmentVariable("GLINK_CONTENT_GMA");
var looseRoot = Environment.GetEnvironmentVariable("GLINK_CONTENT_ROOT");
byte[]? content = null;
if (!string.IsNullOrWhiteSpace(looseRoot))
{
    try { content = LooseContent.Pack(looseRoot); }
    catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException)
    { Console.Error.WriteLine("Loose host content unavailable: " + ex.Message); }
}
else if (!string.IsNullOrWhiteSpace(contentPath))
{
    try
    {
        using var archive = File.OpenRead(contentPath);
        if (archive.Length is < 5 or > Protocol.MaxHostContentBytes) throw new IOException("Host archive must fit within 16 MiB.");
        var data = new byte[(int)archive.Length];
        archive.ReadExactly(data);
        if (!data.AsSpan(0,5).SequenceEqual("GMAD\u0003"u8)) throw new IOException("Host content must be a GMA v3 archive.");
        content = data;
    }
    catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException)
    { Console.Error.WriteLine("Host content unavailable: " + ex.Message); }
}
var contentManifest = content is null ? null : new HostContent(Convert.ToHexString(SHA256.HashData(content)).ToLowerInvariant(),
    content.Length, Environment.GetEnvironmentVariable("GLINK_CONTENT_HAS_MAP") == "1" ? worldMap : null);
var bspPath = start?.BspPath ?? Environment.GetEnvironmentVariable("GLINK_WORLD_BSP");
BspCollision? collision = null;
if (!string.IsNullOrEmpty(bspPath))
{
    if (map is null || !Path.GetFileNameWithoutExtension(bspPath).Equals(worldMap,StringComparison.OrdinalIgnoreCase))
        throw new InvalidOperationException("The collision BSP requires the matching map name and checksum.");
    collision = BspCollision.Load(bspPath,map.Sha256);
    Console.WriteLine("Loaded server-side BSP brush collision for " + worldMap + ".");
}
var sessions = new Sessions(name, password, map, maximum, start?.LocalJoinKey, worldMap, contentManifest, collision);
var description = start?.Configuration.Description ?? Environment.GetEnvironmentVariable("GLINK_DESCRIPTION") ?? "";
if (!Protocol.IsDisplayText(description, 240, true))
    throw new InvalidOperationException("GLINK_DESCRIPTION is limited to 240 printable characters.");

app.MapPost("/v1/challenge", (Hello hello, HttpContext context) =>
{
    if (hello.Version != Protocol.Version) return Error(426, "Protocol version unsupported.");
    var challenge = sessions.Begin(Source(context));
    return challenge is null ? Error(429, "Too many pending handshakes.") : Results.Json(challenge);
});
app.MapPost("/v1/connect", (JoinRequest join, HttpContext context) =>
{
    if (join.Version != Protocol.Version) return Error(426, "Protocol version unsupported.");
    if (!Protocol.IsNickname(join.Nickname) || !Protocol.IsToken(join.Nonce) ||
        (join.Proof is not null && !Protocol.IsToken(join.Proof)))
        return Error(400, "Invalid nickname or challenge.");
    var (status, session) = sessions.Join(Source(context), join);
    return status switch
    {
        200 => Results.Json(session),
        503 => Error(503, "The server is full."),
        _ => Error(401, "Invalid or expired challenge or session password.")
    };
});
app.MapPost("/v1/world", (WorldInput input, HttpContext context) =>
{
    if (!World.Valid(input, worldMap)) return Error(400, "Invalid world input or unsupported map.");
    var snapshot = sessions.ApplyWorld(Bearer(context), input);
    return snapshot is null ? Error(401, "Session expired or unauthorized.") : Results.Json(snapshot, Protocol.Json);
});
app.MapGet("/v1/world", (HttpContext context) => sessions.PollWorld(Bearer(context)) is { } frame ?
    Results.Json(frame, Protocol.Json) : Error(401,"World membership expired."));
app.MapDelete("/v1/world", (HttpContext context) =>
    sessions.LeaveWorld(Bearer(context)) ? Results.NoContent() : Error(401, "Session expired or unauthorized."));
app.MapGet("/v1/status", (HttpContext context) =>
{
    var status = sessions.GetStatus(Bearer(context));
    return status is null ? Error(401, "Session expired or unauthorized.") : Results.Json(status);
});
app.MapGet("/v1/content/{sha}", (string sha, HttpContext context) =>
{
    var access=sessions.AuthorizeDownload(Bearer(context));
    if (access!=200) return Error(access,access==429 ? "Wait before downloading another archive." : "Session expired or unauthorized.");
    if (content is null || contentManifest?.Sha256 != sha) return Error(404,"Host content is unavailable.");
    context.Response.Headers.CacheControl = "no-store";
    return Results.Bytes(content,"application/octet-stream");
});
app.MapDelete("/v1/session", (HttpContext context) =>
    sessions.Leave(Bearer(context)) ? Results.NoContent() : Error(401, "Session expired or unauthorized."));
app.MapPost("/v1/chat", (ChatPost message, HttpContext context) =>
{
    if (!Protocol.IsChat(message.Text)) return Error(400, "Invalid chat text.");
    var (code, status) = sessions.Chat(Bearer(context), message.Text!);
    return code switch
    {
        200 => Results.Json(status),
        429 => Error(429, "Wait before sending another chat message."),
        _ => Error(401, "Session expired or unauthorized.")
    };
});

string? publisherSecret = null;
app.MapGet("/v1/reachability/{nonce}", (string nonce) =>
    Protocol.IsToken(nonce) && Volatile.Read(ref publisherSecret) is { } key ?
        Results.Text(Protocol.Proof(key, "glink-directory-v1:" + nonce)) : Results.NotFound());
await app.StartAsync();
var discoveryTasks = new List<Task> { sessions.Simulate(app.Lifetime.ApplicationStopping) };
try
{
    if (managed ? start!.Configuration.Visibility == "LAN" : Environment.GetEnvironmentVariable("GLINK_LAN") == "1")
    {
        var discoveryBind = development || IPAddress.IsLoopback(address) ? IPAddress.Loopback : address;
        var instance = Guid.NewGuid().ToString("N");
        var lanTask = DiscoveryPublisher.AdvertiseLan(
            () => sessions.Describe("127.0.0.1", port, description)! with { Instance = instance, Fingerprint = fingerprint }, Protocol.DiscoveryPort, discoveryBind,
            app.Lifetime.ApplicationStopping);
        if (lanTask.IsFaulted)
            Console.Error.WriteLine($"LAN discovery unavailable on UDP {Protocol.DiscoveryPort}: {lanTask.Exception!.GetBaseException().Message}. Direct IP remains available.");
        else discoveryTasks.Add(lanTask);
    }
    if (managed ? start!.Configuration.Visibility == "Internet" : !string.IsNullOrEmpty(Environment.GetEnvironmentVariable("GLINK_DIRECTORY_URL")))
        discoveryTasks.Add(DiscoveryPublisher.PublicHost(cert, start?.CertificateStore,
            host => sessions.Describe(host, port, description)! with { Fingerprint = fingerprint },
            key => Volatile.Write(ref publisherSecret,key), app.Lifetime.ApplicationStopping));
    if (managed)
    {
        Console.WriteLine("GLINK_READY " + JsonSerializer.Serialize(new HostReady(port, fingerprint), Protocol.Json));
        discoveryTasks.Add(WriteManagedStatus(sessions, maximum, app.Lifetime.ApplicationStopping));
        _ = Task.Run(() => WatchParent(app.Lifetime));
    }
    await app.WaitForShutdownAsync();
}
catch { await app.StopAsync(); throw; }
try { await Task.WhenAll(discoveryTasks); }
catch (OperationCanceledException) when (app.Lifetime.ApplicationStopping.IsCancellationRequested) { }

static string Source(HttpContext context) => context.Connection.RemoteIpAddress?.ToString() ?? "";
static string? Bearer(HttpContext context)
{
    var header = context.Request.Headers.Authorization.ToString();
    return header.StartsWith("Bearer ", StringComparison.Ordinal) && Protocol.IsToken(header[7..]) ? header[7..] : null;
}

static IResult Error(int status, string message) => Results.Json(new ProtocolError(message), statusCode: status);

static HostStart ReadHostStart()
{
    var json = Console.ReadLine();
    if (json is null || json.Length > 8192) throw new InvalidOperationException("Missing hosting manager configuration.");
    var start = JsonSerializer.Deserialize<HostStart>(json, Protocol.Json);
    if (start?.Configuration is null || start.Configuration.Problem() is not null ||
        !HostConfiguration.ValidPassword(start.Password) || string.IsNullOrWhiteSpace(start.CertificateStore))
        throw new InvalidOperationException("Invalid hosting manager configuration.");
    return start;
}

static X509Certificate2 LoadCertificate(bool development, HostStart? start)
{
    if (development) return Certificates.Development();
    if (start is null && Environment.GetEnvironmentVariable("GLINK_CERTIFICATE") is { Length: > 0 } pfx)
        return new X509Certificate2(pfx, Environment.GetEnvironmentVariable("GLINK_CERTIFICATE_PASSWORD"), Certificates.KeyStorage);
    if (!OperatingSystem.IsWindows())
        throw new InvalidOperationException("Supply a TLS PFX on hosts without Windows user protection.");
    var path = start?.CertificateStore ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "GLink", "Hosting", "tls.pfx.dpapi");
    return Certificates.Persistent(path);
}

static void WatchParent(IHostApplicationLifetime lifetime)
{
    try { Console.In.ReadLine(); }
    catch (IOException) { }
    finally { lifetime.StopApplication(); }
}

static async Task WriteManagedStatus(Sessions sessions, int maximum, CancellationToken stopping)
{
    using var timer = new PeriodicTimer(TimeSpan.FromSeconds(1));
    while (await timer.WaitForNextTickAsync(stopping))
    {
        var roster = sessions.Roster();
        Console.WriteLine("GLINK_STATUS " + JsonSerializer.Serialize(new HostPlayers(roster.Length, maximum, roster), Protocol.Json));
    }
}
