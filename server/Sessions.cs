using System.Diagnostics;
using GLink.Networking;

namespace GLink.Server;

internal sealed class Sessions(string name, string password, MapManifest? map, int maximum, string? localJoinKey = null,
    string worldMap = World.DefaultMap, HostContent? content = null, BspCollision? collision = null)
{
    private sealed record Pending(string Address, long Created);
    private sealed record Player(string Name, long Joined, long LastSeen, string SessionId, long? LastSpoke = null,
        WorkshopItem[]? Workshop = null, bool HostSimulation = false, long? LastDownload = null);
    private readonly Dictionary<string, Pending> challenges = new();
    private readonly Dictionary<string, Player> players = new();
    private readonly Queue<ChatMessage> messages = new();
    private readonly object gate = new();
    private readonly World world = new(collision);

    public Challenge? Begin(string address)
    {
        lock (gate)
        {
            Prune();
            if (challenges.Count >= 256 || challenges.Values.Count(pending => pending.Address == address) >= 12)
                return null;
            var nonce = Protocol.RandomToken();
            challenges.Add(nonce, new(address, Stopwatch.GetTimestamp()));
            return new(Protocol.Version, nonce, password.Length != 0, name, maximum);
        }
    }

    public (int, JoinResponse?) Join(string address, JoinRequest request)
    {
        lock (gate)
        {
            Prune();
            if (!challenges.TryGetValue(request.Nonce, out var pending) || pending.Address != address)
                return (401, null);
            challenges.Remove(request.Nonce);
            var localHost = localJoinKey is not null && System.Net.IPAddress.TryParse(address, out var ip) &&
                System.Net.IPAddress.IsLoopback(ip) && Protocol.MatchesProof(request.Proof, Protocol.Proof(localJoinKey, request.Nonce));
            if (!localHost && password.Length != 0 && !Protocol.MatchesProof(request.Proof, Protocol.Proof(password, request.Nonce)))
                return (401, null);
            if (players.Count >= maximum) return (503, null);
            var token = Protocol.RandomToken();
            var sessionId = Guid.NewGuid().ToString("N");
            var now = Stopwatch.GetTimestamp();
            var hostSimulation = collision is not null;
            players.Add(token, new(request.Nickname, now, now, sessionId, HostSimulation: hostSimulation));
            return (200, new(Protocol.Version, sessionId, token, Snapshot(),hostSimulation));
        }
    }

    public SessionStatus? GetStatus(string? token)
    {
        if (token is null) return null;
        lock (gate)
        {
            Prune();
            if (!players.TryGetValue(token, out var player)) return null;
            players[token] = player with { LastSeen = Stopwatch.GetTimestamp() };
            return Snapshot();
        }
    }

    public bool Leave(string? token)
    {
        if (token is null) return false;
        lock (gate)
        {
            var removed = players.Remove(token, out var player);
            if (player is not null) world.Remove(player.SessionId);
            if (players.Count == 0) messages.Clear();
            return removed;
        }
    }

    public int AuthorizeDownload(string? token)
    {
        if (token is null) return 401;
        lock (gate)
        {
            Prune();
            if (!players.TryGetValue(token,out var player)) return 401;
            if (player.LastDownload is long last && Stopwatch.GetElapsedTime(last).TotalSeconds < 20) return 429;
            var now=Stopwatch.GetTimestamp();
            players[token]=player with {LastDownload=now,LastSeen=now};
            return 200;
        }
    }

    public WorldSnapshot? ApplyWorld(string? token, WorldInput input)
    {
        if (token is null) return null;
        lock (gate)
        {
            if (!players.TryGetValue(token, out var player) || Stopwatch.GetElapsedTime(player.LastSeen).TotalSeconds > 20)
                return null;
            players[token] = player with { LastSeen = Stopwatch.GetTimestamp() };
            if (input.Workshop is not null) players[token] = players[token] with { Workshop = input.Workshop };
            return world.Update(player.SessionId, input, player.HostSimulation);
        }
    }

    public WorldSnapshot? PollWorld(string? token)
    {
        if (token is null) return null;
        lock (gate)
        {
            Prune();
            if (!players.TryGetValue(token, out var player)) return null;
            players[token] = player with {LastSeen=Stopwatch.GetTimestamp()};
            return world.Poll(player.SessionId);
        }
    }

    public bool LeaveWorld(string? token)
    {
        if (token is null) return false;
        lock (gate)
        {
            if (!players.TryGetValue(token, out var player)) return false;
            world.Remove(player.SessionId);
            return true;
        }
    }

    public async Task Simulate(CancellationToken stopping)
    {
        using var timer = new PeriodicTimer(TimeSpan.FromSeconds(1.0 / 30));
        while (await timer.WaitForNextTickAsync(stopping))
        {
            lock (gate) world.Advance();
        }
    }

    public (int, SessionStatus?) Chat(string? token, string text)
    {
        if (token is null) return (401, null);
        lock (gate)
        {
            Prune();
            if (!players.TryGetValue(token, out var player)) return (401, null);
            if (player.LastSpoke is long last && Stopwatch.GetElapsedTime(last).TotalMilliseconds < 900)
                return (429, null);
            var now = Stopwatch.GetTimestamp();
            players[token] = player with { LastSeen = now, LastSpoke = now };
            messages.Enqueue(new(player.Name, text));
            if (messages.Count > Protocol.MaxRecentMessages) messages.Dequeue();
            return (200, Snapshot());
        }
    }

    private void Prune()
    {
        foreach (var key in challenges.Where(entry => Stopwatch.GetElapsedTime(entry.Value.Created).TotalSeconds > 15)
            .Select(entry => entry.Key).ToArray())
            challenges.Remove(key);
        foreach (var key in players.Where(entry => Stopwatch.GetElapsedTime(entry.Value.LastSeen).TotalSeconds > 20)
            .Select(entry => entry.Key).ToArray())
        {
            world.Remove(players[key].SessionId);
            players.Remove(key);
        }
        if (players.Count == 0) messages.Clear();
    }

    private SessionStatus Snapshot()
    {
        return new(Protocol.Version, name, maximum,
            players.Values.Select(player => new PlayerStatus(player.Name,
                (int)Math.Min(int.MaxValue, Stopwatch.GetElapsedTime(player.Joined).TotalSeconds), null, player.SessionId)).ToArray(),
            messages.ToArray(), map, worldMap, players.Values.SelectMany(p => p.Workshop ?? [])
                .OrderByDescending(w => w.Map == worldMap).DistinctBy(w => w.Id).Take(64).ToArray(), WorldPolling: true, Content: content);
    }

    public PlayerStatus[] Roster()
    {
        lock (gate) { Prune(); return Snapshot().Players; }
    }

    public int Count()
    {
        lock (gate)
        {
            Prune();
            return players.Count;
        }
    }

    public ServerListing? Describe(string hostName, int port, string description)
    {
        lock (gate)
        {
            Prune();
            var current = Snapshot();
            return new ServerListing(hostName, port, name, description, worldMap,
                current.Players.Length, current.MaxPlayers, password.Length != 0, Protocol.Version);
        }
    }

}
