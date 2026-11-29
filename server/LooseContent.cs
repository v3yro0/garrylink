using System.Text;
using GLink.Networking;

namespace GLink.Server;

// The operator prepares an export directory. Paths from network clients never
// enter the exporter. GMA v3 wraps the selected loose files for Source mounting.
internal static class LooseContent
{
    private static readonly Dictionary<string,string[]> Extensions = new(StringComparer.Ordinal)
    {
        ["models"] = [".mdl",".vvd",".vtx",".phy",".ani"], ["materials"] = [".vmt",".vtf"],
        ["sound"] = [".wav",".mp3"], ["maps"] = [".bsp"]
    };

    public static byte[] Pack(string directory)
    {
        var root = Path.TrimEndingDirectorySeparator(Path.GetFullPath(directory));
        var files = new List<(string Path,byte[] Data,uint Crc)>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        var pending = new Stack<string>();
        pending.Push(root);
        int total = 256, entries = 0;
        while (pending.TryPop(out var current))
        {
            RejectLink(current);
            foreach (var item in Directory.EnumerateFileSystemEntries(current))
            {
                if (++entries > 4096) throw new IOException("Loose export contains too many entries.");
                RejectLink(item);
                if (Directory.Exists(item)) { pending.Push(item); continue; }
                var relative = Path.GetRelativePath(root,item).Replace(Path.DirectorySeparatorChar,'/').ToLowerInvariant();
                var parts = relative.Split('/');
                if (parts.Length < 2 || relative.Length > 180 || relative.Contains("..") ||
                    relative.Any(c => !char.IsAsciiLetterOrDigit(c) && c is not ('/' or '_' or '-' or '.' or ' ')) ||
                    parts.Any(UnsafePart) || !Extensions.TryGetValue(parts[0],out var extensions) ||
                    !extensions.Contains(Path.GetExtension(relative),StringComparer.Ordinal))
                    throw new IOException("Unsupported loose content path: " + relative);
                if (!seen.Add(relative)) throw new IOException("Duplicate loose content path: " + relative);
                using var file = File.OpenRead(item);
                if (file.Length < 1 || file.Length + total + relative.Length + 20 > Protocol.MaxHostContentBytes)
                    throw new IOException("Loose export is empty or exceeds the 16 MiB limit.");
                var bytes = new byte[(int)file.Length];
                file.ReadExactly(bytes);
                files.Add((relative,bytes,Crc(bytes)));
                total += bytes.Length+relative.Length+20;
            }
        }
        if (files.Count == 0) throw new IOException("No loose content files were found.");
        files.Sort((a,b) => StringComparer.Ordinal.Compare(a.Path,b.Path));
        using var output = new MemoryStream(total);
        using var writer = new BinaryWriter(output,Encoding.UTF8,true);
        writer.Write("GMAD\u0003"u8);
        writer.Write(0L); writer.Write(0L); writer.Write((byte)0);
        WriteString("GarryLink host content"); WriteString(""); WriteString("GarryLink");
        writer.Write(1);
        for (int i=0; i<files.Count; i++)
        {
            var item = files[i];
            writer.Write(i+1); WriteString(item.Path); writer.Write((long)item.Data.Length); writer.Write(item.Crc);
        }
        writer.Write(0);
        foreach (var item in files) writer.Write(item.Data);
        writer.Flush();
        writer.Write(Crc(output.GetBuffer().AsSpan(0,(int)output.Length)));
        writer.Flush();
        return output.ToArray();

        void WriteString(string value) { writer.Write(Encoding.ASCII.GetBytes(value)); writer.Write((byte)0); }
    }

    private static bool UnsafePart(string part)
    {
        if (part.Length == 0 || part[0] == '.' || part[^1] is '.' or ' ') return true;
        var stem = part.Split('.',2)[0].TrimEnd();
        return stem is "con" or "aux" or "nul" or "prn" ||
            (stem.Length == 4 && (stem.StartsWith("com",StringComparison.Ordinal) || stem.StartsWith("lpt",StringComparison.Ordinal)) &&
             char.IsAsciiDigit(stem[3]));
    }

    private static void RejectLink(string path)
    {
        if ((File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0)
            throw new IOException("Linked files and directories are unsupported in loose exports.");
    }

    private static uint Crc(ReadOnlySpan<byte> bytes)
    {
        uint value = uint.MaxValue;
        foreach (byte next in bytes) value = (value>>8)^CrcTable[(value^next)&255];
        return ~value;
    }

    private static readonly uint[] CrcTable = Enumerable.Range(0,256).Select(index =>
    {
        uint value = (uint)index;
        for(int bit=0;bit<8;bit++) value = (value>>1)^((value&1)==0 ? 0u : 0xedb88320u);
        return value;
    }).ToArray();
}
