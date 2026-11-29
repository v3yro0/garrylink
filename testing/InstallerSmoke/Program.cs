using System.Reflection;
using System.Security.Cryptography;
using System.Text.Json.Nodes;
using System.Text;
using Microsoft.Win32;

if (args.Length != 2)
    throw new ArgumentException("Pass the real game directory for read-only inspection and an empty workspace fixture path.");

var fixture = Path.GetFullPath(args[1]);
if (Directory.Exists(fixture) || File.Exists(fixture))
    throw new IOException("Choose a new fixture directory.");

var assembly = Assembly.Load("GLink");
var gameType = assembly.GetType("GLink.GameInstallation", true)!;
var actionType = assembly.GetType("GLink.SetupAction", true)!;
var installerType = assembly.GetType("GLink.AddonInstaller", true)!;
var inspect = gameType.GetMethod("Inspect")!;
var apply = installerType.GetMethod("Apply", BindingFlags.Static | BindingFlags.NonPublic)!;
inspect.Invoke(null, [args[0]]);
Console.WriteLine("PASS inspected installed game read-only");

var originalFixture = new Dictionary<string, byte[]>
{
    ["gmod.exe"] = File.ReadAllBytes(Environment.ProcessPath!),
    ["garrysmod/gameinfo.txt"] = "GameInfo\n{\n\tSteamAppId 4000\n}\n"u8.ToArray(),
    ["garrysmod/lua/autorun/menubar.lua"] = "-- menu marker for GLink smoke tests\n"u8.ToArray(),
    ["garrysmod/html/template/servers.html"] = "<a>OpenServerBrowser</a>\n"u8.ToArray()
};
foreach (var (relative, bytesToWrite) in originalFixture)
{
    var destination = Path.Combine(fixture, relative);
    Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
    File.WriteAllBytes(destination, bytesToWrite);
}
var mod = Path.Combine(fixture, "garrysmod");
var target = Path.Combine(mod, "addons", "glink");
var data = Path.Combine(mod, "data", "glink");
var entry = Path.Combine(target, "lua", "autorun", "client", "glink_ui.lua");
var manifest = Path.Combine(target, "glink-install.json");
Directory.CreateDirectory(Path.Combine(mod, "addons"));
Directory.CreateDirectory(data);
File.WriteAllText(Path.Combine(data, "servers.json"), "persistent fixture data");
var game = inspect.Invoke(null, [fixture]);
var progress = new SilentProgress();

string Apply(string action) => (string)apply.Invoke(null, [game, Enum.Parse(actionType, action), progress])!;
void Expect(bool result, string name)
{
    if (!result) throw new InvalidOperationException(name);
    Console.WriteLine("PASS " + name);
}
void ExpectRejected(string action, string error)
{
    try { Apply(action); }
    catch (TargetInvocationException ex) when (ex.InnerException?.Message.Contains(error, StringComparison.OrdinalIgnoreCase) == true)
    {
        Console.WriteLine("PASS " + action + " rejected (" + error + ")");
        return;
    }
    throw new InvalidOperationException("Expected rejection: " + action);
}

Directory.CreateDirectory(target);
var unmanaged = Path.Combine(target, "personal.txt");
File.WriteAllText(unmanaged, "existing unmanaged addon");
ExpectRejected("Install", "manifest");
Expect(File.ReadAllText(unmanaged) == "existing unmanaged addon", "unmanaged addon preserved");
File.Delete(unmanaged);
Directory.Delete(target);

Apply("Install");
var json = JsonNode.Parse(File.ReadAllText(manifest))!;
var checksums = json["Files"]!.AsObject();
Expect(checksums.Count == assembly.GetManifestResourceNames().Count(name => name.StartsWith("Payload/")) && checksums.All(pair =>
    pair.Value!.GetValue<string>() == Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(Path.Combine(target, pair.Key))))),
    "install extracted and hash-verified all embedded payload files");
var bytes = File.ReadAllBytes(entry);
ExpectRejected("Install", "already installed");
ExpectRejected("Update", "newer package");

File.WriteAllText(entry, "local edit");
Apply("Repair");
var backup = Directory.GetDirectories(mod, ".glink-backup-*").Single();
Expect(File.ReadAllText(Path.Combine(backup, "lua", "autorun", "client", "glink_ui.lua")) == "local edit" &&
    File.ReadAllBytes(entry).SequenceEqual(bytes), "repair restored the bundled file and retained the local edit");

json = JsonNode.Parse(File.ReadAllText(manifest))!;
json["Version"] = "0.1.0-alpha";
File.WriteAllText(manifest, json.ToJsonString());
ExpectRejected("Repair", "requires the");
Apply("Update");
Expect(JsonNode.Parse(File.ReadAllText(manifest))!["Version"]!.GetValue<string>() == "0.1.7",
    "update upgraded an older managed package");

Apply("Uninstall");
Expect(!Directory.Exists(target) && Directory.GetDirectories(mod, ".glink-stage-*").Length == 0 &&
    !Directory.Exists(Path.Combine(mod, ".glink-rollback")), "uninstall removed managed files and transaction directories");
Expect(File.ReadAllText(Path.Combine(data, "servers.json")) == "persistent fixture data", "local saved data preserved");
Expect(originalFixture.All(entry => File.ReadAllBytes(Path.Combine(fixture, entry.Key)).SequenceEqual(entry.Value)),
    "original game fixture files preserved");

var launcher = assembly.GetType("GLink.Launcher", true)!;
var startup = launcher.GetMethod("SetStartup",BindingFlags.Static | BindingFlags.NonPublic)!;
var optedIn = launcher.GetMethod("StartsAtSignIn")!;
var cleanup = launcher.GetMethod("Uninstall")!;
var name = "GLink-" + Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(fixture.ToUpperInvariant())))[..24];
using var run = Registry.CurrentUser.CreateSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run");
try
{
    Expect(optedIn.Invoke(null,[game]) is false && run.GetValue(name) is null,"startup is disabled in a new installation profile");
    run.SetValue(name,"legacy fixture entry");
    startup.Invoke(null,[game,false]);
    Expect(run.GetValue(name) is null,"default install removes the previous implicit Run entry");
    startup.Invoke(null,[game,true]);
    Expect(optedIn.Invoke(null,[game]) is true && run.GetValue(name) is string command &&
        command.Contains("--launcher",StringComparison.Ordinal) && command.Contains(fixture,StringComparison.Ordinal),
        "explicit startup consent registers the exact game launcher");
    cleanup.Invoke(null,[game]);
    Expect(optedIn.Invoke(null,[game]) is false && run.GetValue(name) is null,"uninstall removes the startup command and opt-in marker");
}
finally { cleanup.Invoke(null,[game]); }

sealed class SilentProgress : IProgress<(int, string)>
{
    public void Report((int, string) value) { }
}
