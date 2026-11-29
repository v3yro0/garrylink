using System.Runtime.Versioning;
using System.Security.Cryptography;
using System.Text;
using GLink.Networking;

namespace GLink.Hosting;

[SupportedOSPlatform("windows")]
public static class LocalHostIdentity
{
    private static string IdentityPath(string gameRoot)
    {
        var root = Path.TrimEndingDirectorySeparator(Path.GetFullPath(gameRoot)).ToUpperInvariant();
        var key = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(root)))[..24];
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "GLink", "Hosting", key, "identity.dpapi");
    }

    public static void Publish(string gameRoot, string pin, string localKey)
    {
        var path=IdentityPath(gameRoot);
        LocalIpc.CheckPath(path);
        var secret=Convert.FromHexString(pin+localKey);
        try { ProtectedStore.Write(path,secret); }
        finally { CryptographicOperations.ZeroMemory(secret); }
    }

    public static bool Matches(string gameRoot, string pin)
    {
        try
        {
            var path=IdentityPath(gameRoot);
            LocalIpc.CheckPath(path);
            var data=ProtectedStore.Read(path);
            try { return data.Length==64 && CryptographicOperations.FixedTimeEquals(data.AsSpan(0,32),Convert.FromHexString(pin)); }
            finally { CryptographicOperations.ZeroMemory(data); }
        }
        catch (CryptographicException) { return false; }
    }

    public static string Proof(string gameRoot,string pin,string nonce)
    {
        var path=IdentityPath(gameRoot);
        LocalIpc.CheckPath(path);
        var data=ProtectedStore.Read(path);
        try
        {
            if (data.Length!=64 || !CryptographicOperations.FixedTimeEquals(data.AsSpan(0,32),Convert.FromHexString(pin)))
                throw new IOException("The local hosting identity has changed.");
            return Protocol.Proof(Convert.ToHexString(data.AsSpan(32)).ToLowerInvariant(),nonce);
        }
        finally { CryptographicOperations.ZeroMemory(data); }
    }

    public static void Clear(string gameRoot)
    {
        var path=IdentityPath(gameRoot);
        LocalIpc.CheckPath(path);
        File.Delete(path);
    }
}
