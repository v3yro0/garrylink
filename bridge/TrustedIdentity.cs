using System.Security.Cryptography;
using System.Text;
using GLink.Hosting;
using GLink.Networking;

namespace GLink.Bridge;

internal sealed class TrustedIdentity
{
    private readonly string path;
    private readonly string prefix;
    public TrustedIdentity(string mailbox, string identity)
    {
        static string Hash(string value) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(value)));
        prefix = Hash(identity) + "|";
        path = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "GLink",
            "Trust", Hash(Path.GetFullPath(mailbox).ToUpperInvariant()), Hash(identity) + ".dpapi");
    }

    public string? Read()
    {
        if (!OperatingSystem.IsWindows()) throw new IOException("Saved certificate trust requires Windows user protection.");
        try
        {
            LocalIpc.CheckPath(path);
            var data = Encoding.ASCII.GetString(ProtectedStore.Read(path));
            if (!data.StartsWith(prefix, StringComparison.Ordinal) || !Protocol.IsToken(data[prefix.Length..]))
                throw new IOException("Invalid saved server identity.");
            return data[prefix.Length..];
        }
        catch (FileNotFoundException) { return null; }
        catch (DirectoryNotFoundException) { return null; }
        catch (CryptographicException ex) { throw new IOException("Windows could not verify the saved server identity.", ex); }
    }

    public void Save(string pin)
    {
        if (!OperatingSystem.IsWindows()) throw new IOException("Windows user protection is unavailable.");
        try { LocalIpc.CheckPath(path); ProtectedStore.Write(path, Encoding.ASCII.GetBytes(prefix + pin)); }
        catch (CryptographicException ex) { throw new IOException("Windows could not protect the server identity.", ex); }
    }
}
