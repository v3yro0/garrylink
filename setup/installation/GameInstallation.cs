using System.Reflection.PortableExecutable;
using System.Text.RegularExpressions;
using Microsoft.Win32;

namespace GLink;

internal sealed record GameInstallation(string Root, string Mod, string Version, string Architecture, bool LegacyAction)
{
    public string Addons => Path.Combine(Mod, "addons");
    public string Target => Path.Combine(Addons, "glink");
    public string Data => Path.Combine(Mod, "data", "glink");
    public string Description => $"Game {Version} | {Architecture} | Legacy Browser action {(LegacyAction ? "found" : "unrecognized")}";

    public static GameInstallation Inspect(string input)
    {
        if (string.IsNullOrWhiteSpace(input))
            throw new InvalidOperationException("Select the Garry's Mod installation directory.");
        var root = Path.TrimEndingDirectorySeparator(Path.GetFullPath(input.Trim()));
        var mod = Path.Combine(root, "garrysmod");
        if (!Directory.Exists(root) || !File.Exists(Path.Combine(mod, "gameinfo.txt")) ||
            !Directory.Exists(Path.Combine(mod, "lua")) || !Directory.Exists(Path.Combine(mod, "addons")))
            throw new InvalidOperationException("Select the game folder containing garrysmod/gameinfo.txt, lua and addons.");

        SafePath(root);
        foreach (var path in new[] { mod, Path.Combine(mod, "addons"), Path.Combine(mod, "gameinfo.txt") })
            SafePath(path);
        var gameInfo = Path.Combine(mod, "gameinfo.txt");
        if (new FileInfo(gameInfo).Length > 1024 * 1024 ||
            !Regex.IsMatch(File.ReadAllText(gameInfo), @"(?im)^\s*""?SteamAppId""?\s+""?4000""?(?:\s|$)"))
            throw new InvalidOperationException("The gameinfo.txt file does not identify Garry's Mod (Steam app 4000).");

        var architectures = new HashSet<string>();
        string? version = null;
        foreach (var executable in new[] { "gmod_win64.exe", "gmod.exe", "hl2.exe" })
        {
            var file = Path.Combine(root, executable);
            if (!File.Exists(file)) continue;
            SafePath(file);
            using var stream = File.OpenRead(file);
            using var image = new PEReader(stream);
            var arch = image.PEHeaders.CoffHeader.Machine switch
            {
                Machine.Amd64 => "x64",
                Machine.I386 => "x86",
                _ => null
            };
            if (arch is null) continue;
            architectures.Add(arch);
            version ??= System.Diagnostics.FileVersionInfo.GetVersionInfo(file).FileVersion;
        }
        if (architectures.Count == 0)
            throw new InvalidOperationException("No compatible Windows Garry's Mod executable was found.");

        var manifest = Path.Combine(root, "..", "..", "appmanifest_4000.acf");
        if (File.Exists(manifest))
        {
            var build = ReadValue(File.ReadAllText(manifest), "buildid");
            if (build is not null) version = $"{version ?? "Steam"} (build {build})";
        }

        var legacyFound = new[] { "lua/menu/mainmenu.lua", "html/template/servers.html" }.Any(relative =>
        {
            var path = Path.Combine(mod, relative);
            return File.Exists(path) && new FileInfo(path).Length <= 1024 * 1024
                && File.ReadAllText(path).Contains("OpenServerBrowser", StringComparison.Ordinal);
        });
        if (!File.Exists(Path.Combine(mod, "lua", "autorun", "menubar.lua")))
            throw new InvalidOperationException("The supported in-game menu implementation could not be identified.");
        return new(root, mod, version ?? "unknown", string.Join(" / ", architectures.Order()), legacyFound);
    }

    public static IEnumerable<string> Detect()
    {
        var steam = Registry.GetValue(@"HKEY_CURRENT_USER\Software\Valve\Steam", "SteamPath", null) as string;
        if (string.IsNullOrWhiteSpace(steam)) yield break;
        var libraries = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { steam };
        var config = Path.Combine(steam, "steamapps", "libraryfolders.vdf");
        if (File.Exists(config))
        {
            foreach (Match match in Regex.Matches(File.ReadAllText(config), "\"path\"\\s+\"([^\"\\r\\n]+)\""))
                libraries.Add(match.Groups[1].Value.Replace(@"\\", @"\"));
        }
        foreach (var library in libraries)
        {
            var apps = Path.Combine(library, "steamapps");
            var manifest = Path.Combine(apps, "appmanifest_4000.acf");
            var name = File.Exists(manifest) ? ReadValue(File.ReadAllText(manifest), "installdir") : null;
            if (string.IsNullOrEmpty(name) || name.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 || name is "." or "..")
                name = "GarrysMod";
            var candidate = Path.Combine(apps, "common", name);
            if (File.Exists(Path.Combine(candidate, "garrysmod", "gameinfo.txt"))) yield return candidate;
        }
    }

    private static string? ReadValue(string text, string name)
    {
        var match = Regex.Match(text, $"\"{Regex.Escape(name)}\"\\s+\"([^\"\\r\\n]+)\"");
        return match.Success ? match.Groups[1].Value : null;
    }

    public static void SafePath(string path)
    {
        for (var current = Path.GetFullPath(path); current is not null; current = Path.GetDirectoryName(current))
        {
            if ((File.GetAttributes(current) & FileAttributes.ReparsePoint) != 0)
                throw new IOException($"Linked folders and files are unsupported: {current}");
        }
    }
}
