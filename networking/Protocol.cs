using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace GLink.Networking;

public static class Protocol
{
    public const int Version = 1;
    public const int DefaultPort = 27020;
    public static int DiscoveryPort => int.TryParse(Environment.GetEnvironmentVariable("GLINK_LAN_DISCOVERY_PORT"), out var port) &&
        port is >= 1024 and <= 65535 ? port : 27021;
    public const int MaxMessageBytes = 32768;
    public const int MaxHostContentBytes = 16 * 1024 * 1024;
    public const int MaxPlayers = 32;
    public const int MaxChatLength = 180;
    public const int MaxRecentMessages = 18;
    public static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web)
    { DefaultIgnoreCondition = System.Text.Json.Serialization.JsonIgnoreCondition.WhenWritingNull };

    public static string RandomToken() => Convert.ToHexString(RandomNumberGenerator.GetBytes(32)).ToLowerInvariant();

    public static bool IsToken(string? value) =>
        value is { Length: 64 } && value.All(Uri.IsHexDigit);

    public static string? NormalizeFingerprint(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return null;
        var value = string.Concat(text.Where(c => !char.IsWhiteSpace(c) && c is not ':' and not '-'));
        if (!IsToken(value)) throw new ArgumentException("Enter the SHA-256 fingerprint as 32 hex bytes.");
        return value.ToUpperInvariant();
    }

    public static bool IsNickname(string? value) =>
        value is { Length: > 0 and <= 32 } && !value.Any(char.IsControl) && value == value.Trim();

    public static bool IsChat(string? value) =>
        value is { Length: > 0 and <= MaxChatLength } && !value.Any(char.IsControl) && value == value.Trim();

    public static bool IsMapName(string? value) =>
        value is { Length: > 0 and <= 64 } && value.All(c => char.IsAsciiLetterOrDigit(c) || c is '_' or '-');

    public static bool IsHost(string? value) => value is { Length: > 0 and <= 253 } &&
        value.All(c => char.IsAsciiLetterOrDigit(c) || c is '.' or '-' or ':') &&
        Uri.CheckHostName(value) != UriHostNameType.Unknown;

    public static bool IsDisplayText(string? value, int maximum, bool empty = false) =>
        value is not null && (empty || value.Length > 0) && value.Length <= maximum && !value.Any(char.IsControl);

    public static bool IsListing(ServerListing? listing) => listing is not null &&
        IsHost(listing.Host) && listing.Port is >= 1 and <= 65535 && listing.Protocol is >= 1 and <= 65535 &&
        IsDisplayText(listing.Name, 80) && IsDisplayText(listing.Description, 240, true) &&
        (listing.Map is null || IsMapName(listing.Map)) && listing.MaxPlayers is >= 1 and <= MaxPlayers &&
        listing.Players >= 0 && listing.Players <= listing.MaxPlayers &&
        (listing.NativePort is null || listing.NativePort is >= 1 and <= 65535);

    public static string Proof(string password, string nonce) =>
        Convert.ToHexString(HMACSHA256.HashData(Encoding.UTF8.GetBytes(password), Encoding.ASCII.GetBytes(nonce)));

    public static bool MatchesProof(string? received, string expected) =>
        IsToken(received) && CryptographicOperations.FixedTimeEquals(
            Convert.FromHexString(received!), Convert.FromHexString(expected));
}

public sealed record Hello(int Version);
public sealed record Challenge(int Version, string Nonce, bool PasswordRequired, string Name, int MaxPlayers);
public sealed record JoinRequest(int Version, string Nonce, string Nickname, string? Proof);
public sealed record JoinResponse(int Version, string SessionId, string Token, SessionStatus Status, bool HostSimulation = false);
public sealed record PlayerStatus(string Nickname, int PlaytimeSeconds, int? PingMs, string? ParticipantId = null);
public sealed record ChatPost(string? Text);
public sealed record ChatMessage(string Nickname, string Text);
public sealed record MapManifest(string Name, string Sha256);
public sealed record SessionStatus(int Version, string Name, int MaxPlayers, PlayerStatus[] Players, ChatMessage[] Chat,
    MapManifest? Map, string? WorldMap = null, WorkshopItem[]? Workshop = null, bool WorldPolling = false,
    HostContent? Content = null);

public sealed record HostContent(string Sha256, int Bytes, string? Map = null)
{
    public bool Valid() => Protocol.IsToken(Sha256) && Bytes is > 0 and <= Protocol.MaxHostContentBytes &&
        (Map is null || Protocol.IsMapName(Map));
}
public sealed record ProtocolError(string Error);
public sealed record ServerListing(string Host, int Port, string Name, string Description, string? Map, int Players,
    int MaxPlayers, bool Password, int Protocol, int? NativePort = null, string? Instance = null, string? Fingerprint = null);
public sealed record DirectoryListing(string Id, ServerListing Server);
public sealed record DirectoryPage(DirectoryListing[] Listings, string? Next);
public sealed record DiscoveryReply(string Nonce, ServerListing Server);
public sealed record DiscoveredServer(string? Id, ServerListing Server, int? PingMs, string[]? Endpoints = null);
public sealed record ListingReport(string Reason);
public sealed record WorldInput(string Map, long Sequence, float Forward, float Right, float Yaw,
    bool Jump, long ActionId = 0, string? Action = null, Replica? Avatar = null, Replica[]? Entities = null, WorkshopItem[]? Workshop = null,
    PropGrab? Grab = null, NpcSpawn[]? Npcs = null);
public sealed record WorldBody(string Id, float X, float Y, float Z, float Yaw, bool Moving, Replica? Avatar = null, int Health = 100, int Life = 0);
public sealed record WorldSnapshot(long Tick, long Sequence, long ActionId, WorldBody[] Players, WorldBody[] Props, Replica[]? Entities = null,
    PropDrive[]? Drives = null, NpcState[]? Npcs = null, CombatEffect[]? Effects = null);

public sealed record CombatEffect(long Id,string Kind,string Source,string? Target,Triple Position,Triple Normal)
{
    public bool Valid() => Id>0 && Kind is "impact" or "hit" or "death" &&
        Guid.TryParseExact(Source,"N",out _) && (Target is null || Guid.TryParseExact(Target,"N",out _)) &&
        Position?.Within(32768)==true && Normal?.Within(1)==true;
}

public sealed record NpcSpawn(string Id, string Class, Triple Position)
{
    public bool Valid() => Guid.TryParseExact(Id,"N",out _) && Class is "npc_zombie" or "npc_fastzombie" or "npc_headcrab"
        && Position?.Within(32768) == true;
}

public sealed record NpcState(string Id,string Class,Triple Position,float Yaw,int Health,string Activity,string? Target)
{
    public bool Valid() => new NpcSpawn(Id,Class,Position).Valid() && Yaw is >= -360 and <= 360 && Health is >= 0 and <= 100 &&
        Activity is "idle" or "run" or "attack" or "dead" && (Target is null || Guid.TryParseExact(Target,"N",out _));
}

public sealed record PropGrab(string EntityId, Triple Position, Triple Angles, bool Freeze = false, bool Unfreeze = false)
{
    public bool Valid() => Guid.TryParseExact(EntityId,"N",out _) && Position?.Within(32768) == true && Angles?.Within(360) == true &&
        !(Freeze && Unfreeze);
}

public sealed record PropDrive(string Controller, string Owner, string Key, PropGrab Target, long Authority = 0)
{
    public bool Valid() => Guid.TryParseExact(Controller,"N",out _) && Guid.TryParseExact(Owner,"N",out _) &&
        Guid.TryParseExact(Key,"N",out _) && Target?.Valid() == true && Authority >= 0;
}

public sealed record Triple(float X, float Y, float Z)
{
    public bool Within(float limit) => Math.Abs(X) <= limit && Math.Abs(Y) <= limit && Math.Abs(Z) <= limit;
}

public sealed record Replica(string Key, string Model, Triple Position, Triple Angles, Triple Velocity,
    Triple Spin, bool Frozen, int Skin = 0, int[]? Groups = null, string? Animation = null,
    float Cycle = 0, string? Weapon = null, float Pitch = 0, bool Crouching = false, bool Airborne = false,
    string? Owner = null, string? EntityId = null, string? WeaponClass = null, string? Hold = null,
    int WeaponSkin = 0, Triple? Tint = null, Triple? Beam = null, string? Grabbed = null,
    float Playback = 1, SoundCue[]? Sounds = null, BonePose[]? Bones = null, bool Dead = false,
    Shot? Shot = null, bool Respawn = false, Triple? Color = null, bool Ragdoll = false, long? Authority = null)
{
    public static bool ModelPath(string? path) => path is { Length: >= 12 and <= 180 } &&
        path.StartsWith("models/", StringComparison.OrdinalIgnoreCase) && path.EndsWith(".mdl", StringComparison.OrdinalIgnoreCase) &&
        !path.Contains("..") && !path.Contains("//") && path.All(c => !char.IsControl(c) &&
            c is not ('\\' or ':' or '?' or '*' or '"' or '<' or '>' or '|'));

    public bool Valid() => Guid.TryParseExact(Key, "N", out _) && ModelPath(Model) &&
        Position?.Within(32768) == true && Angles?.Within(360) == true && Velocity?.Within(32768) == true &&
        Spin?.Within(32768) == true && Skin is >= 0 and <= 255 &&
        (Groups is null || Groups.Length <= 32 && Groups.All(i => i is >= 0 and <= 255)) &&
        (Animation is null || Protocol.IsDisplayText(Animation, 96, true)) && Cycle is >= 0 and <= 1 &&
        Pitch is >= -90 and <= 90 && (Weapon is null || ModelPath(Weapon)) &&
        Identifier(WeaponClass) && Identifier(Hold) && WeaponSkin is >= 0 and <= 255 &&
        (Tint is null || Tint.Within(1)) && (Beam is null || Beam.Within(32768)) &&
        (Color is null || Color.Within(1)) && (Authority is null or >= 0 and <= int.MaxValue) &&
        (Grabbed is null || Guid.TryParseExact(Grabbed, "N", out _)) && Playback is >= 0 and <= 8 &&
        (Sounds is null || Sounds.Length <= 4 && Sounds.All(s => s?.Valid() == true)) &&
        (Bones is null || Bones.Length <= 24 && Bones.All(b => b?.Valid() == true && (!Ragdoll || b.Name is not null)) &&
            Bones.Select(b => b.Name ?? b.Index.ToString()).Distinct(StringComparer.OrdinalIgnoreCase).Count() == Bones.Length) &&
        (Shot is null || Shot.Valid());

    private static bool Identifier(string? s) => s is null || s.Length <= 64 &&
        s.All(c => char.IsAsciiLetterOrDigit(c) || c == '_');
}

public sealed record Shot(long Id, Triple End, Triple? Start = null, bool Surface = false)
{
    public bool Valid() => Id > 0 && End?.Within(32768) == true && (Start is null || Start.Within(32768));
}
public sealed record BonePose(int Index, Triple Position, Triple Angles, string? Name = null)
{
    public bool Valid() => Index is >= 0 and < 256 && Position?.Within(Name is null ? 32768 : 192) == true &&
        Angles?.Within(360) == true && (Name is null || Protocol.IsDisplayText(Name,96));
}
public sealed record SoundCue(long Id, string Path, Triple Position, int Pitch, float Volume)
{
    public bool Valid() => Id > 0 && Path is { Length: > 4 and <= 160 } && !Path.StartsWith('/') &&
        !Path.Contains("..") && Path.All(c => char.IsAsciiLetterOrDigit(c) || c is '/' or '_' or '-' or '.') &&
        (Path.EndsWith(".wav") || Path.EndsWith(".mp3")) && Position?.Within(32768) == true &&
        Pitch is >= 30 and <= 200 && Volume is >= 0 and <= 1;
}

public sealed record WorkshopItem(string Id, string Title, string? Map)
{
    public bool Valid() => Id is { Length: >= 1 and <= 20 } && Id.All(char.IsAsciiDigit) &&
        Id[0] != '0' && Protocol.IsDisplayText(Title, 80) && (Map is null || Protocol.IsMapName(Map));
}
