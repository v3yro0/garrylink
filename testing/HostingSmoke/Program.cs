using System.Net;
using System.Net.Http.Json;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using GLink;
using GLink.Hosting;
using GLink.Networking;

if (args.Length != 2) throw new ArgumentException("Provide the published GLink.Server.exe and a new workspace fixture path.");
var fixture = Path.GetFullPath(args[1]);
if (Directory.Exists(fixture)) throw new ArgumentException("Use a new fixture path.");
var executable = Path.GetFullPath(args[0]);
var profile = new HostProfile(fixture, Path.Combine(fixture, "data"), Path.Combine(fixture, "protected"));
using var occupied = new TcpListener(IPAddress.Any, 0) { ExclusiveAddressUse = true };
occupied.Start();
var port = ((IPEndPoint)occupied.LocalEndpoint).Port;
var config = HostConfiguration.Default with
{
    Name = "Hosting smoke fixture", Description = "Disposable local test server",
    Port = port, MaxPlayers = 1, Visibility = "Internet"
};

var password = Protocol.RandomToken();
profile.SetPassword(password);
profile.Save(config);
var reopened = new HostProfile(fixture, Path.Combine(fixture, "data"), Path.Combine(fixture, "protected"));
Check(reopened.Read() == config && reopened.Password() == password, "hosting settings and saved password survive reopening");
var secretFile = Directory.GetFiles(Path.Combine(fixture, "protected"), "password.dpapi", SearchOption.AllDirectories).Single();
Check(!Encoding.UTF8.GetString(File.ReadAllBytes(secretFile)).Contains(password, StringComparison.Ordinal),
    "password is stored using user-bound protection");

var server = new HostedProcess(executable);
var start = new HostStart(config, reopened.Password(), reopened.Certificate, null);
try
{
    await server.Start(start);
    throw new InvalidOperationException("Occupied port was accepted.");
}
catch (IOException ex) when (ex.Message.Contains("occupied", StringComparison.Ordinal))
{
    Console.WriteLine("PASS occupied TCP port rejected before server startup");
}
occupied.Stop();

try
{
    await server.Start(start);
    var snapshot = server.Snapshot();
    var ready = snapshot.Ready!;
    Check(snapshot.Phase == "Running" && Protocol.IsToken(ready.Fingerprint) && ready.Port == port,
        "running reported after managed TLS bind");
    Check(File.Exists(reopened.Certificate), "managed start generated a protected TLS certificate");
    var protectedCertificate = File.ReadAllBytes(reopened.Certificate);
    var unprotected = ProtectedStore.Read(reopened.Certificate);
    try { Check(!protectedCertificate.SequenceEqual(unprotected), "TLS private key is encrypted at rest"); }
    finally { CryptographicOperations.ZeroMemory(unprotected); }

    try
    {
        await server.Start(start);
        throw new InvalidOperationException("Duplicate server was accepted.");
    }
    catch (InvalidOperationException ex) when (ex.Message.Contains("already active", StringComparison.Ordinal))
    {
        Console.WriteLine("PASS duplicate server rejected");
    }
    var endpoint = new Uri($"https://127.0.0.1:{port}/");
    using var client = SecureHttp.Client(endpoint, ready.Fingerprint);
    client.Timeout = TimeSpan.FromSeconds(5);
    using var wrong = SecureHttp.Client(endpoint, new string('0', 64));
    wrong.Timeout = TimeSpan.FromSeconds(5);
    try
    {
        using var _ = await wrong.PostAsJsonAsync("v1/challenge", new Hello(Protocol.Version));
        throw new InvalidOperationException("Wrong fingerprint was accepted.");
    }
    catch (HttpRequestException) { Console.WriteLine("PASS incorrect TLS fingerprint rejected"); }

    var challenge = await HelloFrom(client);
    Check(challenge.Name == config.Name && challenge.MaxPlayers == 1 && challenge.PasswordRequired,
        "manager applied server name, capacity and password protection");
    using var authorized = await client.PostAsJsonAsync("v1/connect",
        new JoinRequest(Protocol.Version, challenge.Nonce, "Hosting fixture", Protocol.Proof(password, challenge.Nonce)));
    Check(authorized.IsSuccessStatusCode, "correct TLS fingerprint and password authenticated");
    var other = await HelloFrom(client);
    using var unavailable = await client.PostAsJsonAsync("v1/connect",
        new JoinRequest(Protocol.Version, other.Nonce, "Second client", Protocol.Proof(password, other.Nonce)));
    Check(unavailable.StatusCode == HttpStatusCode.ServiceUnavailable, "configured player cap enforced");

    var deadline = DateTime.UtcNow.AddSeconds(4);
    while (server.Snapshot().Players?.Players != 1 && DateTime.UtcNow < deadline) await Task.Delay(100);
    Check(server.Snapshot().Players?.Players == 1, "manager reports actual connected player count");
    await server.Stop();
    Check(server.Snapshot().Phase == "Stopped" && server.Snapshot().Ready is null, "manager shut server down cleanly");

    await server.Start(new HostStart(reopened.Read(), reopened.Password(), reopened.Certificate, null));
    Check(server.Snapshot().Ready?.Fingerprint == ready.Fingerprint &&
        File.ReadAllBytes(reopened.Certificate).SequenceEqual(protectedCertificate), "restart reused the protected TLS key");
}
finally { await server.Stop(); }

static async Task<Challenge> HelloFrom(HttpClient client)
{
    using var response = await client.PostAsJsonAsync("v1/challenge", new Hello(Protocol.Version));
    response.EnsureSuccessStatusCode();
    return (await response.Content.ReadFromJsonAsync<Challenge>())!;
}

static void Check(bool success, string name)
{
    if (!success) throw new InvalidOperationException(name);
    Console.WriteLine("PASS " + name);
}
