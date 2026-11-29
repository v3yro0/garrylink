using System.Diagnostics;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace GLink;

internal enum SetupAction { Install, Repair, Update, Uninstall }

internal sealed record InstallationManifest(int Schema, string Product, string Version,
    string GameVersion, string GameArchitecture, Dictionary<string, string> Files);

internal static class AddonInstaller
{
    private const string ManifestName = "glink-install.json";
    public const string Version = "0.1.7";
    private const string Product = "Garry's Link";
    private const string ResourcePrefix = "Payload/";
    private static readonly Assembly Assembly = typeof(AddonInstaller).Assembly;
    private static readonly JsonSerializerOptions JsonOptions = new() { WriteIndented = true };

    public static string Run(GameInstallation game, SetupAction action, IProgress<(int, string)> progress)
    {
        var lockName = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(game.Root.ToUpperInvariant())));
        using var mutex = new Mutex(false, @"Local\GLink.Install." + lockName);
        try
        {
            if (!mutex.WaitOne(0)) throw new InvalidOperationException("Another GLink setup is working on this installation.");
        }
        catch (AbandonedMutexException) { }
        try
        {
            foreach (var process in Process.GetProcessesByName("gmod").Concat(Process.GetProcessesByName("gmod_win64")))
            {
                process.Dispose();
                throw new InvalidOperationException("Close Garry's Mod before changing the installation.");
            }
            game = GameInstallation.Inspect(game.Root);
            return Apply(game, action, progress);
        }
        finally { mutex.ReleaseMutex(); }
    }

    private static string Apply(GameInstallation game, SetupAction action, IProgress<(int, string)> progress)
    {
        progress.Report((12, "Inspecting installation and available payload…"));
        var target = game.Target;
        var rollback = Path.Combine(game.Mod, ".glink-rollback");
        if (File.Exists(rollback) || Directory.Exists(rollback))
            throw new IOException($"An interrupted transaction needs recovery. Its files are at {rollback}.");

        var current = Directory.Exists(target) ? ReadManifest(target) : null;
        var currentFiles = current is null ? null : Snapshot(target);
        if (current is null && (File.Exists(target) || action != SetupAction.Install))
            throw new InvalidOperationException("No managed GLink installation was found for this operation.");
        if (current is not null && action == SetupAction.Install)
            throw new InvalidOperationException("GLink is already installed. Choose Repair, Update, or Uninstall.");
        if (current is not null && action == SetupAction.Repair && current.Version != Version)
            throw new InvalidOperationException($"Repair requires the {current.Version} package. Choose Update to install this package.");
        if (current is not null && action == SetupAction.Update &&
            CompareVersions(Version, current.Version) <= 0)
            throw new InvalidOperationException($"A newer package is required to update {current.Version}.");

        var stage = Path.Combine(game.Mod, ".glink-stage-" + Guid.NewGuid().ToString("N"));
        string? keep = null;
        bool retired = false, promoted = false;
        try
        {
            InstallationManifest? planned = null;
            if (action != SetupAction.Uninstall)
            {
                progress.Report((35, "Staging the bundled client addon…"));
                Directory.CreateDirectory(stage);
                planned = Stage(stage, game);
                Verify(stage, planned);
            }

            progress.Report((70, "Applying the approved changes…"));
            if (current is not null)
            {
                var latest = ReadManifest(target);
                if (latest.Version != current.Version || !SameFiles(current.Files, latest.Files) ||
                    !SameFiles(currentFiles!, Snapshot(target)))
                    throw new IOException("The installed addon changed during setup. Retry the operation.");
                Directory.Move(target, rollback);
                retired = true;
                Launcher.WaitForRetiredLauncher(game);
                if (!SameFiles(current.Files, Snapshot(rollback)))
                    keep = Path.Combine(game.Mod, ".glink-backup-" + Guid.NewGuid().ToString("N"));
            }

            if (planned is not null)
            {
                Directory.Move(stage, target);
                promoted = true;
                Verify(target, planned);
            }
            else if (Directory.Exists(target) || File.Exists(target))
                throw new IOException("The GLink directory could not be removed.");

            if (retired && keep is not null)
            {
                Directory.Move(rollback, keep);
                retired = false;
            }
        }
        catch
        {
            if (promoted && Directory.Exists(target)) Directory.Move(target, stage);
            if (retired && Directory.Exists(rollback)) Directory.Move(rollback, target);
            throw;
        }
        finally
        {
            if (Directory.Exists(stage)) DeleteTree(stage, game.Mod);
        }

        string? cleanup = null;
        if (retired)
        {
            try { DeleteTree(rollback, game.Mod); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                cleanup = $" Previous files remain at {rollback}. {ex.Message}";
            }
        }
        progress.Report((100, "Verified"));
        var result = action switch
        {
            SetupAction.Uninstall => $"GLink removed. Local settings and saved servers remain in {game.Data}.",
            SetupAction.Repair => $"GLink {Version} repaired and verified.",
            SetupAction.Update => $"GLink updated to {Version} and verified.",
            _ => $"GLink {Version} installed and verified. Open a map and enter glink_ui."
        };
        return result + (keep is null ? "" : $" Your changed addon files were backed up to {keep}.") + cleanup;
    }

    private static InstallationManifest Stage(string stage, GameInstallation game)
    {
        var hashes = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var name in Assembly.GetManifestResourceNames().Where(name => name.StartsWith(ResourcePrefix, StringComparison.Ordinal)))
        {
            var relative = name[ResourcePrefix.Length..].Replace('\\', '/');
            if (!SafeRelativePath(relative)) throw new InvalidDataException($"Invalid bundled path: {relative}");
            var destination = Path.Combine(stage, relative);
            Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
            using (var source = Assembly.GetManifestResourceStream(name)!)
            using (var file = new FileStream(destination, FileMode.CreateNew))
                source.CopyTo(file);
            hashes.Add(relative, Hash(destination));
        }
        if (!hashes.ContainsKey("lua/autorun/client/glink_ui.lua") || !hashes.ContainsKey("materials/glink/logo.png"))
            throw new InvalidDataException("The executable is missing a required GLink payload file.");
        var manifest = new InstallationManifest(1, Product, Version, game.Version, game.Architecture, hashes);
        File.WriteAllText(Path.Combine(stage, ManifestName), JsonSerializer.Serialize(manifest, JsonOptions));
        return manifest;
    }

    private static InstallationManifest ReadManifest(string directory)
    {
        GameInstallation.SafePath(directory);
        var path = Path.Combine(directory, ManifestName);
        if (!File.Exists(path) || new FileInfo(path).Length > 65536)
            throw new InvalidDataException("This GLink directory has no valid setup manifest. Preserve it and choose a different folder or move it aside.");
        GameInstallation.SafePath(path);
        var manifest = JsonSerializer.Deserialize<InstallationManifest>(File.ReadAllText(path));
        if (manifest is null || manifest.Schema != 1 || manifest.Product != Product ||
            !TryVersion(manifest.Version, out _, out _) || manifest.Files is null ||
            !manifest.Files.Keys.Contains("lua/autorun/client/glink_ui.lua", StringComparer.OrdinalIgnoreCase) ||
            manifest.Files.Any(pair => !SafeRelativePath(pair.Key) || pair.Value is null ||
                pair.Value.Length != 64 || !pair.Value.All(Uri.IsHexDigit)))
            throw new InvalidDataException("The installation manifest is invalid. No files were changed.");
        return manifest;
    }

    private static bool SafeRelativePath(string path) =>
        (path.StartsWith("lua/", StringComparison.Ordinal) || path.StartsWith("materials/", StringComparison.Ordinal)) &&
        path.Split('/').All(part => part.Length > 0 && part is not ("." or "..") &&
            part.All(c => char.IsAsciiLetterOrDigit(c) || c is '_' or '-' or '.'));

    private static Dictionary<string, string> Snapshot(string directory)
    {
        var files = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var entry in Directory.EnumerateFileSystemEntries(directory))
            AddEntry(entry, directory, files);
        return files;
    }

    private static void AddEntry(string entry, string root, Dictionary<string, string> files)
    {
        GameInstallation.SafePath(entry);
        var relative = Path.GetRelativePath(root, entry).Replace('\\', '/');
        if (Directory.Exists(entry))
        {
            // Record unexpected empty directories so they are preserved in a backup.
            var children = Directory.GetFileSystemEntries(entry);
            if (children.Length == 0) files.Add(relative + "/", "");
            foreach (var child in children) AddEntry(child, root, files);
        }
        else if (relative != ManifestName) files.Add(relative, Hash(entry));
    }

    private static string Hash(string path)
    {
        using var stream = File.OpenRead(path);
        return Convert.ToHexString(SHA256.HashData(stream));
    }

    private static bool SameFiles(Dictionary<string, string> expected, Dictionary<string, string> actual) =>
        expected.Count == actual.Count &&
        expected.All(pair => actual.TryGetValue(pair.Key, out var hash) &&
            string.Equals(pair.Value, hash, StringComparison.OrdinalIgnoreCase));

    private static void Verify(string directory, InstallationManifest expected)
    {
        var stored = ReadManifest(directory);
        if (stored.Version != expected.Version || !SameFiles(stored.Files, expected.Files) ||
            !SameFiles(expected.Files, Snapshot(directory)))
            throw new IOException("GLink payload failed integrity verification.");
    }

    private static void DeleteTree(string directory, string mod)
    {
        var full = Path.GetFullPath(directory);
        var name = Path.GetFileName(full);
        if (!string.Equals(Path.GetDirectoryName(full), Path.GetFullPath(mod), StringComparison.OrdinalIgnoreCase) ||
            (name != ".glink-rollback" && !name.StartsWith(".glink-stage-", StringComparison.Ordinal)))
            throw new IOException("Refusing to clean up outside the GLink transaction directory.");
        GameInstallation.SafePath(full);
        _ = Snapshot(full);
        Directory.Delete(full, true);
    }

    private static bool TryVersion(string? value, out System.Version? core, out string? tag)
    {
        var parts = (value ?? "").Split('-', 2);
        tag = parts.Length == 2 ? parts[1] : null;
        return System.Version.TryParse(parts[0], out core);
    }

    private static int CompareVersions(string left, string right)
    {
        TryVersion(left, out var leftCore, out var leftTag);
        TryVersion(right, out var rightCore, out var rightTag);
        var core = leftCore!.CompareTo(rightCore);
        if (core != 0) return core;
        if (leftTag is null) return rightTag is null ? 0 : 1;
        if (rightTag is null) return -1;
        return StringComparer.Ordinal.Compare(leftTag, rightTag);
    }
}
