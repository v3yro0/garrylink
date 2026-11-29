using System.Runtime.InteropServices;
using System.Text.Json;
using System.Text.Json.Serialization;
using GLink.Networking;

namespace GLink.Hosting;

public static class LocalIpc
{
    private static readonly JsonSerializerOptions Strict = new(Protocol.Json)
    {
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow,
        PropertyNameCaseInsensitive = false,
        MaxDepth = 16
    };

    public static void CheckPath(string path)
    {
        for (string? current = Path.GetFullPath(path); current is not null; current = Path.GetDirectoryName(current))
        {
            try
            {
                if ((File.GetAttributes(current) & FileAttributes.ReparsePoint) != 0)
                    throw new IOException("Linked IPC paths are unsupported.");
            }
            catch (FileNotFoundException) { }
            catch (DirectoryNotFoundException) { }
        }
    }

    public static T? Read<T>(string path, int limit) where T : class
    {
        try
        {
            CheckPath(path);
            using var stream = File.Open(path,FileMode.Open,FileAccess.Read,FileShare.ReadWrite | FileShare.Delete);
            if (stream.Length > limit) return null;
            var bytes = new byte[limit+1];
            int length = stream.ReadAtLeast(bytes,bytes.Length,false);
            if (length > limit) return null;
            using var document = JsonDocument.Parse(bytes.AsMemory(0,length),new JsonDocumentOptions {MaxDepth=16});
            return Unique(document.RootElement) ? document.RootElement.Deserialize<T>(Strict) : null;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException) { return null; }
    }

    private static bool Unique(JsonElement element) => element.ValueKind switch
    {
        JsonValueKind.Object => UniqueProperties(element),
        JsonValueKind.Array => element.EnumerateArray().All(Unique),
        _ => true
    };

    private static bool UniqueProperties(JsonElement element)
    {
        var names=new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        return element.EnumerateObject().All(property => names.Add(property.Name) && Unique(property.Value));
    }
}

public sealed class RequestBudget(int burst, int windowMilliseconds)
{
    private readonly Queue<(string Id,long Time)> recent = new();
    private readonly HashSet<string> seen = new(StringComparer.OrdinalIgnoreCase);

    public bool Accept(string? id)
    {
        if (!Protocol.IsToken(id) || seen.Contains(id!)) return false;
        long now = Environment.TickCount64;
        if (recent.Count(item => now-item.Time < windowMilliseconds) >= burst) return false;
        recent.Enqueue((id!,now));
        seen.Add(id!);
        if (recent.Count > 256) seen.Remove(recent.Dequeue().Id);
        return true;
    }
}

public static class NativeApproval
{
    private static readonly SemaphoreSlim Prompt = new(1);
    private static long next;

    public static async Task<bool> Ask(string details, CancellationToken stop = default)
    {
#if GLINK_SECURITY_FIXTURE
        var decision=Environment.GetEnvironmentVariable("GLINK_FIXTURE_APPROVAL");
        if (decision is "allow" or "deny") return decision=="allow";
#endif
        if (!OperatingSystem.IsWindows() || !Environment.UserInteractive || !Prompt.Wait(0)) return false;
        bool accepted=false;
        try
        {
            if (Environment.TickCount64 < next || stop.IsCancellationRequested) return false;
            var started=Environment.TickCount64;
            accepted=await Task.Run(() => MessageBoxW(0,details,"GarryLink security approval",
                0x00040000 | 0x00010000 | 0x00000100 | 0x00000034) == 6,stop) &&
                !stop.IsCancellationRequested && Environment.TickCount64-started < 60000;
            next=Environment.TickCount64+(accepted ? 0 : 3000);
            return accepted;
        }
        finally
        {
            Prompt.Release();
        }
    }

    [DllImport("user32.dll",CharSet=CharSet.Unicode,ExactSpelling=true)]
    private static extern int MessageBoxW(nint window,string details,string title,uint flags);
}
