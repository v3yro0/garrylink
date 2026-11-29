using System.Diagnostics;
using System.Text.Json;
using GLink.Networking;

namespace GLink.Bridge;

internal sealed class WorldPump(string directory, string sessionId, string map, RemoteSession remote, bool canPoll)
{
    public async Task Run(CancellationToken stopping)
    {
        var inputFile = Path.Combine(directory, "world-input.json");
        var stateFile = Path.Combine(directory, "world.json");
        WorldInput? previous = null;
        long lastSend = 0;
        long sent = 0;
        bool requireFull = true;
        using var timer = new PeriodicTimer(TimeSpan.FromMilliseconds(50));
        while (await timer.WaitForNextTickAsync(stopping))
        {
            try
            {
                var request = Read(inputFile);
                var live = Fresh(request);
                var input = live ? request!.Input : previous;
                if (input is null || input.Sequence < sent ||
                    (input.Sequence == sent && (!canPoll || !live) && Stopwatch.GetElapsedTime(lastSend).TotalSeconds < 1)) continue;
                var snapshot = canPoll && !requireFull && input.Sequence == sent ?
                    await remote.ReadWorld(stopping) : await remote.SendWorld(input, stopping);
                requireFull = false;
                if (!Valid(snapshot)) continue;
                previous = input;
                lastSend = Stopwatch.GetTimestamp();
                sent = input.Sequence;
                Write(stateFile, snapshot);
            }
            catch (Exception ex) when (!stopping.IsCancellationRequested &&
                ex is IOException or UnauthorizedAccessException or HttpRequestException or JsonException or
                    InvalidOperationException or OperationCanceledException) { requireFull = true; }
        }
    }

    private bool Fresh(LocalWorld? world) => world?.SessionId == sessionId && world.Input?.Map == map &&
        Math.Abs(DateTimeOffset.UtcNow.ToUnixTimeSeconds() - (double)world.Time) <= 2;

    private static LocalWorld? Read(string path)
    {
        try
        {
            GLink.Hosting.LocalIpc.CheckPath(path);
            if (!File.Exists(path) || (File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0) return null;
            using var source = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            return source.Length <= Protocol.MaxMessageBytes ? JsonSerializer.Deserialize<LocalWorld>(source, Protocol.Json) : null;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException) { return null; }
    }

    private static bool Valid(WorldSnapshot snapshot) => snapshot.Tick >= 0 && snapshot.Sequence >= 0 &&
        (snapshot.Drives is null || snapshot.Drives.Length <= Protocol.MaxPlayers && snapshot.Drives.All(d => d?.Valid() == true)) &&
        (snapshot.Npcs is null || snapshot.Npcs.Length <= 16 && snapshot.Npcs.All(n => n?.Valid() == true)) &&
        (snapshot.Effects is null || snapshot.Effects.Length <= 64 && snapshot.Effects.All(e => e?.Valid() == true)) &&
        snapshot.Players is { Length: <= Protocol.MaxPlayers } && snapshot.Props is { Length: <= 48 } &&
        (snapshot.Entities is null || snapshot.Entities.Length <= 48 && snapshot.Entities.All(e => e?.Valid() == true &&
            Guid.TryParseExact(e.EntityId, "N", out _) && Guid.TryParseExact(e.Owner, "N", out _))) &&
        snapshot.Players.All(b => ValidBody(b) && b.Health is >= 0 and <= 100 && b.Life >= 0) && snapshot.Props.All(ValidBody);

    private static bool ValidBody(WorldBody? body) => body is not null && Guid.TryParseExact(body.Id, "N", out _) &&
        float.IsFinite(body.X) && Math.Abs(body.X) <= 32768 &&
        float.IsFinite(body.Y) && Math.Abs(body.Y) <= 32768 &&
        float.IsFinite(body.Z) && Math.Abs(body.Z) <= 32768 &&
        float.IsFinite(body.Yaw) && Math.Abs(body.Yaw) <= 360 && (body.Avatar is null || body.Avatar.Valid());

    private void Write(string path, WorldSnapshot snapshot)
    {
        GLink.Hosting.LocalIpc.CheckPath(Path.GetDirectoryName(path)!);
        var temp = path + "." + Guid.NewGuid().ToString("N") + ".pending";
        try
        {
            var bytes = JsonSerializer.SerializeToUtf8Bytes(new { sessionId, snapshot }, Protocol.Json);
            using (var file = new FileStream(temp, FileMode.CreateNew)) file.Write(bytes);
            File.Move(temp, path, true);
        }
        finally
        {
            try { File.Delete(temp); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        }
    }

    private sealed record LocalWorld(string? SessionId, long Time, WorldInput? Input);
}
