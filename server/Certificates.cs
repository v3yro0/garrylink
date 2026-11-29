using System.Net;
using System.Runtime.Versioning;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using GLink.Hosting;

namespace GLink.Server;

internal static class Certificates
{
    public static X509KeyStorageFlags KeyStorage => OperatingSystem.IsWindows() ?
        X509KeyStorageFlags.UserKeySet : X509KeyStorageFlags.EphemeralKeySet;

    [SupportedOSPlatform("windows")]
    public static X509Certificate2 Persistent(string path)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        using var gate = new FileStream(path + ".lock", FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
        if (File.Exists(path))
        {
            var bytes = ProtectedStore.Read(path);
            try
            {
                var saved = new X509Certificate2(bytes, (string?)null, KeyStorage);
                if (saved.HasPrivateKey && saved.NotBefore.ToUniversalTime() <= DateTime.UtcNow &&
                    saved.NotAfter.ToUniversalTime() > DateTime.UtcNow.AddDays(1)) return saved;
                saved.Dispose();
            }
            finally { CryptographicOperations.ZeroMemory(bytes); }
        }

        using var generated = Create(TimeSpan.FromDays(365));
        var pfx = generated.Export(X509ContentType.Pkcs12);
        try
        {
            ProtectedStore.Write(path, pfx);
            return new X509Certificate2(pfx, (string?)null, KeyStorage);
        }
        finally { CryptographicOperations.ZeroMemory(pfx); }
    }

    public static X509Certificate2 Development()
    {
        var generated = Create(TimeSpan.FromDays(1));
        if (!OperatingSystem.IsWindows()) return generated;
        using (generated)
        {
            var pfx = generated.Export(X509ContentType.Pkcs12);
            try { return new X509Certificate2(pfx, (string?)null, KeyStorage); }
            finally { CryptographicOperations.ZeroMemory(pfx); }
        }
    }

    private static X509Certificate2 Create(TimeSpan lifetime)
    {
        using var key = RSA.Create(2048);
        var request = new CertificateRequest("CN=GLink server", key, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        var names = new SubjectAlternativeNameBuilder();
        names.AddDnsName("localhost");
        names.AddIpAddress(IPAddress.Loopback);
        names.AddIpAddress(IPAddress.IPv6Loopback);
        request.CertificateExtensions.Add(names.Build());
        request.CertificateExtensions.Add(new X509KeyUsageExtension(X509KeyUsageFlags.DigitalSignature |
            X509KeyUsageFlags.KeyEncipherment, true));
        request.CertificateExtensions.Add(new X509EnhancedKeyUsageExtension(
            new OidCollection { new Oid("1.3.6.1.5.5.7.3.1") }, false));
        return request.CreateSelfSigned(DateTimeOffset.UtcNow.AddMinutes(-5), DateTimeOffset.UtcNow.Add(lifetime));
    }
}
