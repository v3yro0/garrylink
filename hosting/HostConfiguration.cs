using GLink.Networking;

namespace GLink.Hosting;

public sealed record HostConfiguration(string Name, string Description, int Port, int MaxPlayers,
    string Map, string Visibility)
{
    public static HostConfiguration Default => new("GLink server", "", Protocol.DefaultPort, 8, "gm_flatgrass", "LAN");

    public string? Problem()
    {
        if (!Protocol.IsDisplayText(Name, 80) || string.IsNullOrWhiteSpace(Name))
            return "Enter a server name of up to 80 printable characters.";
        if (!Protocol.IsDisplayText(Description, 240, true))
            return "Enter a description of up to 240 printable characters.";
        if (Port is < 1 or > 65535) return "Choose a port from 1 to 65535.";
        if (MaxPlayers is < 1 or > Protocol.MaxPlayers) return $"Choose 1 to {Protocol.MaxPlayers} players.";
        if (!Protocol.IsMapName(Map)) return "Select a valid map.";
        if (Visibility is not ("LAN" or "Internet")) return "Choose LAN or Internet visibility.";
        return null;
    }

    public static bool ValidPassword(string? value) =>
        value is { Length: >= 12 and <= 256 } && !value.Any(char.IsControl);
}

public sealed record HostStart(HostConfiguration Configuration, string Password, string CertificateStore,
    string? MapSha256, string? LocalJoinKey = null, string? BspPath = null);
public sealed record HostReady(int Port, string Fingerprint);
public sealed record HostPlayers(int Players, int Maximum, PlayerStatus[]? Roster = null);
