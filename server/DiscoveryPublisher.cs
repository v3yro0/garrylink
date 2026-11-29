using System.Diagnostics;
using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Net.Sockets;
using System.Net.NetworkInformation;
using System.Text;
using System.Text.Json;
using GLink.Networking;

namespace GLink.Server;

internal static class DiscoveryPublisher
{
    public static async Task AdvertiseLan(Func<ServerListing?> describe, int discoveryPort, IPAddress bind,
        CancellationToken stopping)
    {
        using var socket = new UdpClient(new IPEndPoint(bind, discoveryPort));
        var lastWindow = Stopwatch.GetTimestamp();
        long refresh=0;
        (uint Network,uint Mask)[] scopes=[];
        var sent = 0;
        while (!stopping.IsCancellationRequested)
        {
            UdpReceiveResult packet;
            try { packet = await socket.ReceiveAsync(stopping); }
            catch (SocketException ex) when (!stopping.IsCancellationRequested)
            {
                Console.Error.WriteLine($"LAN receive failed: {ex.SocketErrorCode}");
                await Task.Delay(250, stopping);
                continue;
            }
            if (packet.Buffer.Length != 72) continue;
            var request = Encoding.ASCII.GetString(packet.Buffer);
            if (!request.StartsWith("GLINK/1 ", StringComparison.Ordinal) || !Protocol.IsToken(request[8..])) continue;
            if (Environment.TickCount64>=refresh)
            {
                try
                {
                    scopes=NetworkInterface.GetAllNetworkInterfaces().Where(n=>n.OperationalStatus==OperationalStatus.Up)
                        .SelectMany(n=>n.GetIPProperties().UnicastAddresses)
                        .Where(a=>a.Address.AddressFamily==AddressFamily.InterNetwork && a.PrefixLength is >=1 and <=30 &&
                            (bind.Equals(IPAddress.Any) || bind.Equals(a.Address)) && IsLanSource(a.Address))
                        .Select(a=>{ uint mask=AddressBits(a.IPv4Mask); return (AddressBits(a.Address)&mask,mask); }).ToArray();
                }
                catch (NetworkInformationException) { scopes=[]; }
                refresh=Environment.TickCount64+5000;
            }
            var peer=packet.RemoteEndPoint.Address;
            if (!IPAddress.IsLoopback(peer))
            {
                if (!IsLanSource(peer)) continue;
                uint bits=AddressBits(peer);
                if (!scopes.Any(scope=>(bits&scope.Mask)==scope.Network)) continue;
            }
            if (Stopwatch.GetElapsedTime(lastWindow).TotalSeconds >= 1)
            {
                sent = 0;
                lastWindow = Stopwatch.GetTimestamp();
            }
            if (sent >= 12) continue;
            var listing = describe();
            if (listing is null) continue;
            var bytes = JsonSerializer.SerializeToUtf8Bytes(new DiscoveryReply(request[8..], listing), Protocol.Json);
            if (bytes.Length > 1200)
                bytes = JsonSerializer.SerializeToUtf8Bytes(new DiscoveryReply(request[8..], listing with { Description = "" }), Protocol.Json);
            if (bytes.Length > 1200) continue;
            sent++;
            try { await socket.SendAsync(bytes, packet.RemoteEndPoint, stopping); }
            catch (SocketException ex) { Console.Error.WriteLine($"LAN reply failed: {ex.SocketErrorCode}"); }
        }
    }

    private static uint AddressBits(IPAddress address) =>
        System.Buffers.Binary.BinaryPrimitives.ReadUInt32BigEndian(address.GetAddressBytes());

    internal static bool IsLanSource(IPAddress address)
    {
        if (address.AddressFamily != AddressFamily.InterNetwork) return false;
        var bytes = address.GetAddressBytes();
        if (bytes[0] == 25)
        {
            return System.Net.NetworkInformation.NetworkInterface.GetAllNetworkInterfaces().Any(n =>
                n.OperationalStatus == System.Net.NetworkInformation.OperationalStatus.Up &&
                n.GetIPProperties().UnicastAddresses.Any(a => a.Address.AddressFamily == AddressFamily.InterNetwork &&
                    a.Address.GetAddressBytes()[0] == 25 && Enumerable.Range(0, 4).All(i =>
                        (a.Address.GetAddressBytes()[i] & a.IPv4Mask.GetAddressBytes()[i]) == (bytes[i] & a.IPv4Mask.GetAddressBytes()[i]))));
        }
        return bytes[0] is 10 or 127 || (bytes[0] == 100 && bytes[1] is >= 64 and <= 127) ||
            (bytes[0] == 172 && bytes[1] is >= 16 and <= 31) || (bytes[0] == 192 && bytes[1] == 168) ||
            (bytes[0] == 169 && bytes[1] == 254);
    }

    public static async Task PublicHost(System.Security.Cryptography.X509Certificates.X509Certificate2 cert, string? store,
        Func<string, ServerListing> listing, Action<string> setPublisher, CancellationToken stop)
    {
        while (!stop.IsCancellationRequested)
        {
            try
            {
                var endpoint = await DirectoryEndpoint.Find(stop);
                var uri = new Uri(endpoint.Origin);
                var configuredKey = Environment.GetEnvironmentVariable("GLINK_DIRECTORY_TOKEN");
                var host = Environment.GetEnvironmentVariable("GLINK_PUBLIC_HOST") ?? "auto";
                if (host != "auto" && !Protocol.IsHost(host)) throw new IOException("Invalid GLINK_PUBLIC_HOST.");
                var key = configuredKey;
                if (string.IsNullOrEmpty(key))
                {
                    if (!OperatingSystem.IsWindows()) throw new IOException("Set a persistent directory publisher credential on this platform.");
                    var profile = store ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "GLink", "Hosting", "tls.pfx.dpapi");
                    var scope = Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(Encoding.UTF8.GetBytes(uri.GetLeftPart(UriPartial.Authority))));
                    var path = profile + "." + scope + ".publisher";
                    using var gate = new FileStream(path + ".lock", FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
                    if (!File.Exists(path)) GLink.Hosting.ProtectedStore.Write(path, Encoding.ASCII.GetBytes(Protocol.RandomToken()));
                    key = Encoding.ASCII.GetString(GLink.Hosting.ProtectedStore.Read(path));
                }
                if (!Protocol.IsToken(key)) throw new IOException("Invalid directory publisher credential.");
                setPublisher(key);
                await PublishDirectory(SecureHttp.Client(uri, endpoint.Pin), key, () => listing(host), stop, cert.ExportCertificatePem(), host == "auto");
                return;
            }
            catch (Exception ex) when (!stop.IsCancellationRequested && ex is IOException or HttpRequestException or
                ArgumentException or FormatException or OperationCanceledException or System.Text.Json.JsonException or
                System.Security.Cryptography.CryptographicException or UnauthorizedAccessException)
            {
                Console.Error.WriteLine("Internet listing unavailable: " + ex.Message);
            }
            await Task.Delay(TimeSpan.FromMinutes(2),stop);
        }
    }

    private sealed record Reachability(string? Address, bool Reachable);

    public static async Task PublishDirectory(HttpClient client, string token, Func<ServerListing?> describe,
        CancellationToken stopping, string certificate, bool automatic)
    {
        using (client)
        {
            while (!stopping.IsCancellationRequested)
            {
                if (describe() is { } listing)
                {
                    using var timeout = CancellationTokenSource.CreateLinkedTokenSource(stopping);
                    timeout.CancelAfter(TimeSpan.FromSeconds(6));
                    try
                    {
                        using var request = new HttpRequestMessage(HttpMethod.Put, automatic ? "v1/hosts" : "v1/servers")
                        {
                            Content = automatic ? JsonContent.Create(new { server = listing, certificate }, options: Protocol.Json) : JsonContent.Create(listing, options: Protocol.Json)
                        };
                        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
                        using var response = await client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, timeout.Token);
                        if (!response.IsSuccessStatusCode)
                            Console.Error.WriteLine($"Directory heartbeat rejected: HTTP {(int)response.StatusCode}. " +
                                (automatic && (int)response.StatusCode == 422 ? "Inbound TLS was unreachable. Check TCP forwarding and firewall. A router WAN IP in 100.64/10 indicates possible CGNAT." : ""));
                        if (automatic && (response.IsSuccessStatusCode || (int)response.StatusCode == 422))
                        {
                            var result = await SecureHttp.Read<Reachability>(response,timeout.Token);
                            if (IPAddress.TryParse(result.Address, out var seen) && result.Reachable == response.IsSuccessStatusCode)
                            {
                                var message = result.Reachable ? $"Directory verified inbound TLS at {seen}:{listing.Port}." :
                                    $"Inbound TLS failed at {seen}:{listing.Port}. Check TCP forwarding and inbound firewall rules.";
                                Console.WriteLine(message);
                                Console.WriteLine("GLINK_REACHABILITY " + message);
                            }
                        }
                    }
                    catch (Exception ex) when (!stopping.IsCancellationRequested &&
                        ex is HttpRequestException or IOException or System.Text.Json.JsonException or OperationCanceledException)
                    {
                        Console.Error.WriteLine("Directory heartbeat could not reach the configured HTTPS service.");
                    }
                }
                await Task.Delay(TimeSpan.FromSeconds(30), stopping);
            }
        }
    }
}
