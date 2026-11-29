using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using GLink.Hosting;
using GLink.Networking;

namespace GLink;

internal sealed class HostProfile
{
    private readonly string secret;
    private readonly string config;
    public string Mailbox { get; }
    public string Certificate { get; }
    public bool HasPassword => File.Exists(secret);

    public HostProfile(string gameRoot, string dataRoot, string? protectedRoot = null)
    {
        var key = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(gameRoot.ToUpperInvariant())))[..24];
        var profile = Path.Combine(protectedRoot ?? Path.Combine(Environment.GetFolderPath(
            Environment.SpecialFolder.LocalApplicationData), "GLink", "Hosting"), key);
        secret = Path.Combine(profile, "password.dpapi");
        Certificate = Path.Combine(profile, "tls.pfx.dpapi");
        config = Path.Combine(profile, "configuration.json");
        Mailbox = Path.Combine(dataRoot, "hosting");
        Directory.CreateDirectory(Mailbox);
        GameInstallation.SafePath(Mailbox);
    }

    public void PublishConfiguration(HostConfiguration value) =>
        AtomicFile.Write(Path.Combine(Mailbox, "configuration.json"), JsonSerializer.SerializeToUtf8Bytes(value, Protocol.Json));

    public HostConfiguration Read()
    {
        if (!File.Exists(config)) return HostConfiguration.Default;
        var result = JsonSerializer.Deserialize<HostConfiguration>(File.ReadAllBytes(config), Protocol.Json);
        return result?.Problem() is null && result is not null ? result : HostConfiguration.Default;
    }

    public void Save(HostConfiguration value)
    {
        if (value.Problem() is { } problem) throw new InvalidOperationException(problem);
        Directory.CreateDirectory(Path.GetDirectoryName(config)!);
        AtomicFile.Write(config, JsonSerializer.SerializeToUtf8Bytes(value, Protocol.Json));
    }

    public string Password()
    {
        var data = ProtectedStore.Read(secret);
        try { return Encoding.UTF8.GetString(data); }
        finally { CryptographicOperations.ZeroMemory(data); }
    }

    public void SetPassword(string password)
    {
        if (!HostConfiguration.ValidPassword(password)) throw new ArgumentException("Use 12 to 256 printable characters.");
        var data = Encoding.UTF8.GetBytes(password);
        try { ProtectedStore.Write(secret, data); }
        finally { CryptographicOperations.ZeroMemory(data); }
    }

    public static string NetworkDiagnostics()
    {
        var shared = Addresses().Any(address => IPAddress.TryParse(address,out var ip) &&
            ip.GetAddressBytes() is [100, >= 64 and <= 127, _, _]);
        var nat = shared ? "A local interface uses shared address space (100.64/10); carrier NAT is possible." :
            "Compare the directory-observed IP with the router WAN IP to identify upstream NAT.";
        object? instance = null;
        try
        {
            var type = Type.GetTypeFromProgID("HNetCfg.FwPolicy2");
            if (type is null || (instance=Activator.CreateInstance(type)) is null) return "Firewall status unavailable. " + nat;
            dynamic policy = instance;
            int active = policy.CurrentProfileTypes;
            var profiles = new List<string>();
            foreach (var (mask, name) in new[] { (1,"domain"),(2,"private"),(4,"public") })
            {
                if ((active & mask) == 0) continue;
                bool enabled = policy.FirewallEnabled[mask];
                profiles.Add(name + (enabled ? " on" : " off"));
            }
            return "Windows firewall: " + string.Join(", ",profiles) + ". Inbound port access requires the external probe. " + nat;
        }
        catch (Exception ex) when (ex is System.Runtime.InteropServices.COMException or UnauthorizedAccessException or
            Microsoft.CSharp.RuntimeBinder.RuntimeBinderException or System.Reflection.TargetInvocationException)
        { return "Windows firewall status unavailable. " + nat; }
        finally { if (instance is not null && System.Runtime.InteropServices.Marshal.IsComObject(instance))
            System.Runtime.InteropServices.Marshal.ReleaseComObject(instance); }
    }

    public static string[] Addresses()
    {
        try
        {
            var addresses = NetworkInterface.GetAllNetworkInterfaces()
                .Where(adapter => adapter.OperationalStatus == OperationalStatus.Up)
                .OrderBy(adapter => System.Text.RegularExpressions.Regex.IsMatch(adapter.Description,
                    "virtual|vpn|hamachi|tap|tunnel|hyper-v|radmin", System.Text.RegularExpressions.RegexOptions.IgnoreCase))
                .ThenByDescending(adapter => adapter.GetIPProperties().GatewayAddresses.Any(gateway =>
                    gateway.Address.AddressFamily == AddressFamily.InterNetwork))
                .SelectMany(adapter => adapter.GetIPProperties().UnicastAddresses)
                .Select(info => info.Address)
                .Where(address => address.AddressFamily == AddressFamily.InterNetwork && !IPAddress.IsLoopback(address))
                .Select(address => address.ToString())
                .Distinct().Take(8).ToArray();
            if (addresses.Length != 0) return addresses;
        }
        catch (NetworkInformationException) { }
        return ["127.0.0.1"];
    }
}
