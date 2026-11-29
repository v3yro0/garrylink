using System.Diagnostics;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using GLink.Hosting;
using GLink.Networking;
using Microsoft.Win32;

namespace GLink;

internal static class Launcher
{
    private const string Startup = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string OptIn = @"Software\GarryLink\Startup";
    private static readonly string[] Executables = ["GLink.exe", "GLink.Bridge.exe", "GLink.Server.exe"];

    private static string Identity(GameInstallation game) => "GLink-" + Convert.ToHexString(
        SHA256.HashData(Encoding.UTF8.GetBytes(game.Root.ToUpperInvariant())))[..24];

    internal static void WaitForRetiredLauncher(GameInstallation game)
    {
        using var gate = new Mutex(false, @"Local\GLink.Launcher." + Identity(game));
        try
        {
            if (!gate.WaitOne(TimeSpan.FromSeconds(5))) throw new IOException("The previous GLink launcher is still closing.");
        }
        catch (AbandonedMutexException) { }
        gate.ReleaseMutex();
    }

    public static void ValidateRelease()
    {
        foreach (var name in Executables)
        {
            var source = Path.Combine(AppContext.BaseDirectory, name);
            if (!File.Exists(source)) throw new FileNotFoundException($"Extract the complete GLink release first. Missing {name}.");
            GameInstallation.SafePath(source);
        }
    }

    public static bool StartsAtSignIn(GameInstallation game)
    {
        using var key=Registry.CurrentUser.OpenSubKey(OptIn);
        return key?.GetValue(Identity(game)) is int value && value==1;
    }

    public static void Install(GameInstallation game, bool startsAtSignIn)
    {
        var folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "GLink", "Runtime", AddonInstaller.Version);
        Directory.CreateDirectory(folder);
        GameInstallation.SafePath(folder);
        ValidateRelease();
        foreach (var name in Executables)
        {
            var source = Path.Combine(AppContext.BaseDirectory, name);
            var target = Path.Combine(folder, name);
            if (string.Equals(source, target, StringComparison.OrdinalIgnoreCase)) continue;
            if (File.Exists(target))
            {
                GameInstallation.SafePath(target);
                using var original = File.OpenRead(source);
                using var installed = File.OpenRead(target);
                if (SHA256.HashData(original).SequenceEqual(SHA256.HashData(installed))) continue;
            }
            var staging = target + "." + Guid.NewGuid().ToString("N");
            try { File.Copy(source, staging); File.Move(staging, target, true); }
            finally { File.Delete(staging); }
        }
        var profile = new HostProfile(game.Root, game.Data);
        profile.PublishConfiguration(profile.Read());
        StartInstalled(game,startsAtSignIn);
    }

    public static void StartInstalled(GameInstallation game,bool startsAtSignIn)
    {
        var executable = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "GLink","Runtime",AddonInstaller.Version,"GLink.exe");
        GameInstallation.SafePath(executable);
        if (!File.Exists(Path.Combine(game.Target,"glink-install.json")) || !File.Exists(executable))
            throw new IOException("Update or repair the installation first.");
        SetStartup(game,startsAtSignIn);
        using var process = Start(executable, ["--launcher", game.Root]);
    }

    internal static void SetStartup(GameInstallation game,bool startsAtSignIn)
    {
        var executable = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "GLink","Runtime",AddonInstaller.Version,"GLink.exe");
        using var run = Registry.CurrentUser.CreateSubKey(Startup);
        using var preference = Registry.CurrentUser.CreateSubKey(OptIn);
        var id=Identity(game);
        if (startsAtSignIn)
        {
            run.SetValue(id,$"\"{executable}\" --launcher \"{game.Root}\"");
            preference.SetValue(id,1,RegistryValueKind.DWord);
        }
        else
        {
            run.DeleteValue(id,false);
            preference.DeleteValue(id,false);
        }
    }

    public static void Uninstall(GameInstallation game)
    {
        using var registry = Registry.CurrentUser.OpenSubKey(Startup, writable: true);
        registry?.DeleteValue(Identity(game), false);
        using var preference=Registry.CurrentUser.OpenSubKey(OptIn,true);
        preference?.DeleteValue(Identity(game),false);
    }

    internal static void Run(GameInstallation game)
    {
        var directory = Path.Combine(game.Data, "launcher");
        Directory.CreateDirectory(directory);
        GameInstallation.SafePath(directory);
        using var mutex = new Mutex(false, @"Local\GLink.Launcher." + Identity(game));
        try { if (!mutex.WaitOne(TimeSpan.FromSeconds(4))) return; }
        catch (AbandonedMutexException) { }

        var statePath = Path.Combine(directory, "state.json");
        var started = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        var lease = Protocol.RandomToken();
        var status = new Dictionary<string, string>();
        var children = new Dictionary<string, Process>();
        var requests = new RequestBudget(4,5000);
        try
        {
            while (File.Exists(Path.Combine(game.Target, "glink-install.json")))
            {
                var now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
                foreach (var action in new[] { "bridge", "hosting" })
                {
                    var request = ReadRequest(Path.Combine(directory, $"request-{action}.json"));
                    if (request is null || request.Action != action || request.Lease != lease ||
                        !requests.Accept(request.Id)) continue;
                    try
                    {
                        if (!children.TryGetValue(action, out var process) || process.HasExited)
                        {
                            process?.Dispose();
                            children.Remove(action);
                            var report = Path.Combine(game.Data, action, "state.json");
                            if (process is not null || !Fresh(report, now, action == "bridge" ? 9 : 5))
                            {
                                var hosting = action == "hosting";
                                var executable = Path.Combine(AppContext.BaseDirectory,
                                    hosting ? "GLink.exe" : "GLink.Bridge.exe");
                                GameInstallation.SafePath(executable);
                                children[action] = Start(executable, hosting ? ["--hosting-auto", game.Root] : [game.Root]);
                            }
                        }
                        status[action] = "Waiting for " + (action == "bridge" ? "GLink Bridge" : "Hosting Manager") + " readiness…";
                    }
                    catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidOperationException
                        or System.ComponentModel.Win32Exception)
                    {
                        status[action] = "Could not start " + (action == "bridge" ? "GLink Bridge." : "Hosting Manager.");
                    }
                }

                foreach (var (action, process) in children)
                    if (process.HasExited)
                        status[action] = (action == "bridge" ? "GLink Bridge" : "Hosting Manager") +
                            $" exited (code {process.ExitCode}).";
                try
                {
                    LocalIpc.CheckPath(directory);
                    AtomicFile.Write(statePath, JsonSerializer.SerializeToUtf8Bytes(
                        new { lease, securityPolicy=1, time = now, started, status }, Protocol.Json));
                }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
                Thread.Sleep(350);
            }
        }
        finally
        {
            foreach (var process in children.Values)
            {
                using (process)
                {
                    try { if (!process.HasExited) { process.Kill(true); process.WaitForExit(1000); } }
                    catch (Exception ex) when (ex is InvalidOperationException or System.ComponentModel.Win32Exception) { }
                }
            }
            mutex.ReleaseMutex();
        }
    }

    private static Process Start(string executable, string[] args)
    {
        var info = new ProcessStartInfo(executable) { UseShellExecute = false, CreateNoWindow = true };
        foreach (var argument in args) info.ArgumentList.Add(argument);
        return Process.Start(info) ?? throw new IOException("Windows did not start the GLink companion.");
    }

    private static LaunchRequest? ReadRequest(string path)
        => LocalIpc.Read<LaunchRequest>(path,1024);

    private static bool Fresh(string path, long now, int seconds)
    {
        try
        {
            GameInstallation.SafePath(path);
            return Math.Abs(new DateTimeOffset(File.GetLastWriteTimeUtc(path)).ToUnixTimeSeconds() - now) <= seconds;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return false; }
    }

    private sealed record LaunchRequest(string? Lease, string? Id, string? Action);
}
