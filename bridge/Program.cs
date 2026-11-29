using GLink.Bridge;

if (args.Length != 1)
{
    Console.Error.WriteLine("Usage: GLink.Bridge.exe \"<Garry's Mod installation directory>\"");
    return 2;
}

var root = Path.GetFullPath(args[0]);
var mod = Path.Combine(root, "garrysmod");
if (!File.Exists(Path.Combine(mod, "gameinfo.txt")))
{
    Console.Error.WriteLine("Select the Garry's Mod game directory.");
    return 2;
}
var directory = Path.Combine(mod, "data", "glink", "bridge");
for (var path = directory; path is not null; path = Path.GetDirectoryName(path))
{
    if (Directory.Exists(path) && (File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0)
        throw new IOException("Linked directories are unsupported for the companion mailbox.");
}
Directory.CreateDirectory(directory);
GLink.Hosting.LocalIpc.CheckPath(Path.Combine(directory,"bridge.lock"));
FileStream gate;
try
{
    gate = new FileStream(Path.Combine(directory, "bridge.lock"), FileMode.OpenOrCreate,
        FileAccess.ReadWrite, FileShare.None, 1, FileOptions.None);
}
catch (IOException)
{
    // A second launcher may race the lock owner before its first state report.
    for (var attempt = 0; attempt < 16; attempt++)
    {
        try
        {
            using var state = File.Open(Path.Combine(directory, "state.json"), FileMode.Open, FileAccess.Read,
                FileShare.ReadWrite | FileShare.Delete);
            using var document = System.Text.Json.JsonDocument.Parse(state);
            if (document.RootElement.TryGetProperty("time", out var time) && time.TryGetInt64(out var stamp) &&
                Math.Abs(DateTimeOffset.UtcNow.ToUnixTimeSeconds() - (double)stamp) < 3) return 0;
        }
        catch (Exception ex) when (ex is IOException or System.Text.Json.JsonException) { }
        await Task.Delay(125);
    }
    Console.Error.WriteLine("Another process holds the mailbox without a recent readiness report.");
    return 2;
}
using var mailboxLock = gate;

using var stopping = new CancellationTokenSource();
Console.CancelKeyPress += (_, e) => { e.Cancel = true; stopping.Cancel(); };
Console.WriteLine("GLink Bridge is ready. Keep this console open while using independent sessions.");
try
{
    await new Mailbox(directory).Run(stopping.Token);
}
catch (OperationCanceledException) when (stopping.IsCancellationRequested) { }
return 0;
