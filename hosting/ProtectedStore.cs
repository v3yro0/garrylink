using System.Security.Cryptography;
using System.Runtime.Versioning;

namespace GLink.Hosting;

[SupportedOSPlatform("windows")]
public static class ProtectedStore
{
    public static byte[] Read(string path)
    {
        if (new FileInfo(path).Length > 65536)
            throw new IOException("The protected hosting file is too large.");
        return ProtectedData.Unprotect(File.ReadAllBytes(path), null, DataProtectionScope.CurrentUser);
    }

    public static void Write(string path, byte[] bytes)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        AtomicFile.Write(path, ProtectedData.Protect(bytes, null, DataProtectionScope.CurrentUser));
    }
}

public static class AtomicFile
{
    public static void Write(string path, byte[] bytes)
    {
        var temp = path + "." + Guid.NewGuid().ToString("N") + ".pending";
        try
        {
            using (var stream = new FileStream(temp, FileMode.CreateNew)) stream.Write(bytes);
            File.Move(temp, path, true);
        }
        finally
        {
            try { File.Delete(temp); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        }
    }
}
