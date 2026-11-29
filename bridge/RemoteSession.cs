using System.Diagnostics;
using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Security.Authentication;
using System.Security.Cryptography.X509Certificates;
using System.Text.Json;
using GLink.Networking;

namespace GLink.Bridge;

internal sealed class RemoteSession : IDisposable
{
    private readonly HttpClient client;
    private Challenge? challenge;
    private string? token;
    private volatile string stage = "connecting";
    public string Stage => stage;
    public string? PresentedPin { get; private set; }
    public bool SystemTrusted { get; private set; }
    public bool LanPeer { get; private set; }
    public string? CertificateError { get; private set; }
    public bool Connected => token is not null;

    public RemoteSession(string? host, int port, string? pin, string? adapter = null)
    {
        if (host is null || port is < 1 or > 65535) throw new ArgumentException("Invalid endpoint.");
        host = host.Trim('[', ']');
        if (Uri.CheckHostName(host) == UriHostNameType.Unknown || host.IndexOfAny(['%', '\\', '/', '@', '?', '#']) != -1)
            throw new ArgumentException("Invalid endpoint address.");
        pin = Protocol.NormalizeFingerprint(pin);

        var bind = Discovery.AdapterAddress(adapter);
        var expected = string.IsNullOrEmpty(pin) ? null : Convert.FromHexString(pin);
        var handler = new SocketsHttpHandler
        {
            AllowAutoRedirect = false, UseProxy = false, UseCookies = false,
            ConnectCallback = async (context, stopping) =>
            {
                stage = "connecting";
                var socket = bind is null ? new Socket(SocketType.Stream, ProtocolType.Tcp) : new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp);
                socket.NoDelay = true;
                try
                {
                    if (bind is not null) socket.Bind(new IPEndPoint(bind, 0));
                    await socket.ConnectAsync(context.DnsEndPoint, stopping);
                    LanPeer = socket.RemoteEndPoint is IPEndPoint peer && IsPrivatePeer(peer.Address);
                    stage = "certificate";
                    return new NetworkStream(socket, ownsSocket: true);
                }
                catch { socket.Dispose(); throw; }
            },
            SslOptions = new SslClientAuthenticationOptions
            {
                EnabledSslProtocols=SslProtocols.Tls12|SslProtocols.Tls13,
                CertificateRevocationCheckMode=expected is null ? X509RevocationMode.Online : X509RevocationMode.NoCheck,
                RemoteCertificateValidationCallback = (_, cert, _, errors) =>
                {
                    PresentedPin = null;
                    CertificateError = null;
                    if (cert is null) { CertificateError = "The peer supplied no TLS certificate."; return false; }
                    using var leaf = new X509Certificate2(cert.GetRawCertData());
                    var digest = SHA256.HashData(leaf.RawData);
                    if (!SecureHttp.ValidLeaf(leaf))
                    {
                        CertificateError = "The certificate is outside its validity period or disallows TLS server authentication.";
                        return false;
                    }
                    PresentedPin = Convert.ToHexString(digest);
                    SystemTrusted = errors == SslPolicyErrors.None;
                    var valid = expected is null ? SystemTrusted :
                        CryptographicOperations.FixedTimeEquals(expected, digest);
                    if (!valid) CertificateError = expected is null ?
                        $"Windows certificate verification failed ({errors})." :
                        "The expected SHA-256 fingerprint differs from the certificate presented by this endpoint.";
                    if (valid) stage = token is null ? "challenge" : "initializing";
                    return valid;
                }
            }
        };
        client = new HttpClient(handler)
        {
            BaseAddress = new UriBuilder("https", host, port).Uri,
            Timeout = Timeout.InfiniteTimeSpan
        };
    }

    private static bool IsPrivatePeer(IPAddress ip)
    {
        if (ip.IsIPv4MappedToIPv6) ip = ip.MapToIPv4();
        if (IPAddress.IsLoopback(ip) || ip.IsIPv6LinkLocal) return true;
        var b = ip.GetAddressBytes();
        if (b.Length == 16) return (b[0] & 0xFE) == 0xFC;
        return b[0] == 10 || b[0] == 192 && b[1] == 168 || b[0] == 172 && b[1] is >= 16 and <= 31 ||
            b[0] == 169 && b[1] == 254 || b[0] == 100 && b[1] is >= 64 and <= 127;
    }

    public async Task<(Challenge, int)> Begin(CancellationToken stopping)
    {
        var start = Stopwatch.GetTimestamp();
        challenge = await Request<Challenge>(HttpMethod.Post, "v1/challenge", new Hello(Protocol.Version), stopping);
        if (challenge.Version != Protocol.Version || !Protocol.IsToken(challenge.Nonce) ||
            !ValidName(challenge.Name) || challenge.MaxPlayers is < 1 or > Protocol.MaxPlayers)
            throw new InvalidOperationException("The endpoint did not provide a compatible GLink challenge.");
        return (challenge, (int)Stopwatch.GetElapsedTime(start).TotalMilliseconds);
    }

    public async Task<JoinResponse> Join(string nickname, string? proof, CancellationToken stopping)
    {
        if (challenge is null) throw new InvalidOperationException("Request a challenge first.");
        stage = "authenticating";
        var joined = await Request<JoinResponse>(HttpMethod.Post, "v1/connect",
            new JoinRequest(Protocol.Version, challenge.Nonce, nickname, proof), stopping);
        challenge = null;
        if (joined.Version != Protocol.Version || !Protocol.IsToken(joined.Token) ||
            !Guid.TryParseExact(joined.SessionId, "N", out _))
            throw new InvalidOperationException("The endpoint did not establish a compatible GLink session.");
        stage = "initializing";
        ValidateStatus(joined.Status);
        token = joined.Token;
        return joined;
    }

    public async Task<(SessionStatus, int)> Poll(CancellationToken stopping)
    {
        var start = Stopwatch.GetTimestamp();
        var status = await Request<SessionStatus>(HttpMethod.Get, "v1/status", null, stopping);
        ValidateStatus(status);
        return (status, (int)Stopwatch.GetElapsedTime(start).TotalMilliseconds);
    }

    public async Task<SessionStatus> Chat(string message, CancellationToken stopping)
    {
        var status = await Request<SessionStatus>(HttpMethod.Post, "v1/chat", new ChatPost(message), stopping);
        ValidateStatus(status);
        return status;
    }

    public Task<WorldSnapshot> ReadWorld(CancellationToken stopping) => Request<WorldSnapshot>(HttpMethod.Get, "v1/world", null, stopping);

    public async Task<byte[]> Download(HostContent manifest, CancellationToken stopping)
    {
        if (token is null || !manifest.Valid()) throw new InvalidOperationException("Host content is unavailable.");
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(stopping);
        timeout.CancelAfter(TimeSpan.FromSeconds(10));
        using var request = new HttpRequestMessage(HttpMethod.Get, "v1/content/" + manifest.Sha256.ToLowerInvariant());
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer",token);
        using var response = await client.SendAsync(request,HttpCompletionOption.ResponseHeadersRead,timeout.Token);
        response.EnsureSuccessStatusCode();
        if (response.Content.Headers.ContentLength != manifest.Bytes) throw new IOException("Host content length mismatch.");
        var bytes = new byte[manifest.Bytes];
        await using var stream = await response.Content.ReadAsStreamAsync(timeout.Token);
        await stream.ReadExactlyAsync(bytes,timeout.Token);
        if (!CryptographicOperations.FixedTimeEquals(SHA256.HashData(bytes),Convert.FromHexString(manifest.Sha256)))
            throw new IOException("Host content checksum mismatch.");
        return bytes;
    }

    public Task<WorldSnapshot> SendWorld(WorldInput input, CancellationToken stopping) =>
        Request<WorldSnapshot>(HttpMethod.Post, "v1/world", input, stopping);

    public Task LeaveWorld(CancellationToken stopping) =>
        Request<WorldSnapshot>(HttpMethod.Delete, "v1/world", null, stopping);

    public async Task Leave()
    {
        if (token is null) return;
        try { await Request<SessionStatus>(HttpMethod.Delete, "v1/session", null, CancellationToken.None); }
        finally { token = null; }
    }

    private async Task<T> Request<T>(HttpMethod method, string path, object? value, CancellationToken stopping)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(stopping);
        timeout.CancelAfter(method == HttpMethod.Delete ? TimeSpan.FromSeconds(2) : TimeSpan.FromSeconds(5));
        using var request = new HttpRequestMessage(method, path);
        if (token is not null) request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
        if (value is not null) request.Content = JsonContent.Create(value, options: Protocol.Json);
        using var response = await client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, timeout.Token);
        if (method == HttpMethod.Delete) return default!;
        var limit = path == "v1/world" ? 786432 : Protocol.MaxMessageBytes;
        if (response.Content.Headers.ContentLength > limit)
            throw new IOException("The remote response exceeded the protocol size limit.");
        using var stream = await response.Content.ReadAsStreamAsync(timeout.Token);
        var data = System.Buffers.ArrayPool<byte>.Shared.Rent(limit + 1);
        try
        {
        var length = await stream.ReadAtLeastAsync(data.AsMemory(0, limit + 1), limit + 1, false, timeout.Token);
        if (length > limit) throw new IOException("The remote response exceeded the protocol size limit.");
        if (!response.IsSuccessStatusCode)
        {
            var error = response.StatusCode switch
            {
                HttpStatusCode.Unauthorized => "Session authorization failed or expired.",
                HttpStatusCode.TooManyRequests => "The compatible endpoint is rate limiting requests.",
                HttpStatusCode.UpgradeRequired => "The compatible endpoint uses a different protocol version.",
                HttpStatusCode.Forbidden => "The server denied this address. Check whether it is restricted to its LAN.",
                HttpStatusCode.Conflict => "This nickname is already in use on the server.",
                HttpStatusCode.ServiceUnavailable => "The compatible endpoint is full or unavailable.",
                _ => $"The endpoint returned HTTP {(int)response.StatusCode}."
            };
            throw new InvalidOperationException(error);
        }
        return JsonSerializer.Deserialize<T>(data.AsSpan(0, length), Protocol.Json) ??
            throw new JsonException("Missing protocol response.");
        }
        finally { System.Buffers.ArrayPool<byte>.Shared.Return(data, clearArray: true); }
    }

    private static bool ValidName(string? value) => value is { Length: > 0 and <= 80 } && !value.Any(char.IsControl);

    private static void ValidateStatus(SessionStatus? status)
    {
        if (status is null || status.Version != Protocol.Version || !ValidName(status.Name) ||
            (status.Workshop is { } items && (items.Length > 64 || items.Any(w => w?.Valid() != true))) ||
            status.Content?.Valid() == false ||
            status.MaxPlayers is < 1 or > Protocol.MaxPlayers || status.Players is null ||
            status.Players.Length > status.MaxPlayers || status.Players.Any(player => player is null ||
                !Protocol.IsNickname(player.Nickname) || player.PlaytimeSeconds < 0 || player.PingMs is < 0) ||
            status.Chat is null || status.Chat.Length > Protocol.MaxRecentMessages ||
            status.Chat.Any(message => message is null || !Protocol.IsNickname(message.Nickname) || !Protocol.IsChat(message.Text)) ||
            (status.Map is not null && (!Protocol.IsMapName(status.Map.Name) || !Protocol.IsToken(status.Map.Sha256))) ||
            (status.WorldMap is not null && !Protocol.IsMapName(status.WorldMap)))
            throw new InvalidOperationException("The endpoint returned invalid session status.");
    }

    public void Dispose() => client.Dispose();
}
