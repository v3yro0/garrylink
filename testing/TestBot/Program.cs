using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Security.Cryptography;
using System.Text;
using GLink.Networking;

var gamePeer = args.Length == 3 && args[2] == "--game-peer";
if ((!gamePeer && args.Length != 2) || !Uri.TryCreate(args[0], UriKind.Absolute, out var endpoint) ||
    endpoint.Scheme != Uri.UriSchemeHttps || !endpoint.IsLoopback || !Protocol.IsToken(args[1]))
{
    Console.Error.WriteLine("Usage: GLink.TestBot https://127.0.0.1:<port>/ <development certificate SHA-256>");
    return 2;
}

var secret = Environment.GetEnvironmentVariable("GLINK_SESSION_PASSWORD");
if (string.IsNullOrEmpty(secret))
{
    Console.Error.WriteLine("Set GLINK_SESSION_PASSWORD to the development server password.");
    return 2;
}

var pin = Convert.FromHexString(args[1]);
using var handler = new HttpClientHandler
{
    AllowAutoRedirect = false,
    UseProxy = false,
    ServerCertificateCustomValidationCallback = (_, certificate, _, _) =>
        certificate is not null && CryptographicOperations.FixedTimeEquals(pin, certificate.GetCertHash(HashAlgorithmName.SHA256))
};
using var client = new HttpClient(handler) { BaseAddress = endpoint, Timeout = TimeSpan.FromSeconds(6) };
var active = new List<string>();

try
{
    if (gamePeer)
    {
        var challenge = await Challenge();
        var proof = Protocol.Proof(secret!,challenge.Nonce);
        using var joined = await client.PostAsJsonAsync("v1/connect",
            new JoinRequest(Protocol.Version, challenge.Nonce, "Native smoke peer", proof));
        joined.EnsureSuccessStatusCode();
        var peer = (await joined.Content.ReadFromJsonAsync<JoinResponse>())!;
        active.Add(peer.Token);
        var avatar = Native(peer.SessionId, "models/player/kleiner.mdl", 60);
        var prop = Native(Guid.NewGuid().ToString("N"), "models/props_c17/oildrum001.mdl", 80);
        var observed = false;
        for (var seq = 1; seq <= 110; seq++)
        {
            var frame = await NativeFrame(peer, seq, avatar, [prop]);
            observed |= frame.Players.Any(p => p.Id != peer.SessionId && p.Avatar is not null) &&
                frame.Entities!.Any(e => e.Owner != peer.SessionId);
        }
        Check(observed, "second independent client received live GMod avatar and Sandbox prop");
        return 0;
    }
    using (var invalidVersion = await client.PostAsJsonAsync("v1/challenge", new Hello(Protocol.Version + 1)))
        Check(invalidVersion.StatusCode == HttpStatusCode.UpgradeRequired, "incompatible version rejected");

    using (var malformed = await client.PostAsync("v1/challenge", new StringContent("{bad", Encoding.UTF8, "application/json")))
        Check(malformed.StatusCode == HttpStatusCode.BadRequest, "invalid JSON rejected");
    using (var unsupported = await client.PostAsJsonAsync("v1/challenge",new {version=Protocol.Version, approved=true}))
        Check(unsupported.StatusCode == HttpStatusCode.BadRequest, "unknown multiplayer request fields rejected");
    using (var sizeCheck = new HttpRequestMessage(HttpMethod.Post,"v1/challenge"))
    {
        sizeCheck.Headers.ExpectContinue = true;
        sizeCheck.Content = new StringContent(new string(' ', Protocol.MaxMessageBytes + 1000),Encoding.UTF8,"application/json");
        using var oversized = await client.SendAsync(sizeCheck);
        Check(oversized.StatusCode == HttpStatusCode.RequestEntityTooLarge,"oversized request rejected before body upload");
    }

    using (var anonymous = await client.GetAsync("v1/status"))
        Check(anonymous.StatusCode == HttpStatusCode.Unauthorized, "anonymous status rejected");

    var bad = await Challenge();
    using (var rejected = await client.PostAsJsonAsync("v1/connect",
        new JoinRequest(Protocol.Version, bad.Nonce, "Wrong password", Protocol.Proof("wrong", bad.Nonce))))
        Check(rejected.StatusCode == HttpStatusCode.Unauthorized, "incorrect proof rejected");

    var firstChallenge = await Challenge();
    var first = await Authorize("First TestBot", firstChallenge);
    using (var replay = await client.PostAsJsonAsync("v1/connect",
        new JoinRequest(Protocol.Version, firstChallenge.Nonce, "Replay", Protocol.Proof(secret!, firstChallenge.Nonce))))
        Check(replay.StatusCode == HttpStatusCode.Unauthorized, "consumed challenge rejected");

    var second = await Authorize("Second TestBot", await Challenge());
    Check(second.SessionId != first.SessionId && second.Status.Players.Any(p => p.Nickname == "First TestBot") &&
        second.Status.Players.Any(p => p.Nickname == "Second TestBot"), "independent clients joined with distinct sessions");
    using (var sent = await Auth(HttpMethod.Post, "v1/chat", first.Token, new ChatPost("A real session message")))
        Check(sent.StatusCode == HttpStatusCode.OK, "authorized client sent text chat");
    using (var limited = await Auth(HttpMethod.Post, "v1/chat", first.Token, new ChatPost("Too soon")))
        Check(limited.StatusCode == HttpStatusCode.TooManyRequests, "chat burst rate limited");
    using (var received = await Auth(HttpMethod.Get, "v1/status", second.Token))
    {
        var roster = await received.Content.ReadFromJsonAsync<SessionStatus>();
        Check(roster!.Chat.Single() == new ChatMessage("First TestBot", "A real session message"),
            "second client received server-attributed text chat");
    }

    using (var deniedWorld = await client.PostAsJsonAsync("v1/world", new WorldInput("gm_flatgrass", 1, 0, 0, 0, false)))
        Check(deniedWorld.StatusCode == HttpStatusCode.Unauthorized, "anonymous world input rejected");
    using (var wrongMap = await Auth(HttpMethod.Post, "v1/world", first.Token, new WorldInput("gm_construct", 1, 0, 0, 0, false)))
        Check(wrongMap.StatusCode == HttpStatusCode.BadRequest, "world input rejected for another map");
    var spawn = (await SendWorld(first, 1)).Players.Single(p => p.Id == first.SessionId);
    var both = await SendWorld(second, 1);
    Check(both.Players.Length == 2 && both.Players.Any(p => p.Id == first.SessionId),
        "two ticket-free participants received the same authoritative roster");

    for (var seq = 2; seq < 9; seq++)
    {
        await Task.Delay(90);
        await SendWorld(first, seq, forward: 1);
    }
    var moved = (await SendWorld(second, 2)).Players.Single(p => p.Id == first.SessionId);
    Check(moved.X - spawn.X > 90, "first player's movement reached the second client");
    await Task.Delay(80);
    await SendWorld(first, 9, jump: true);
    await Task.Delay(190);
    var jumped = (await SendWorld(second, 3)).Players.Single(p => p.Id == first.SessionId);
    Check(jumped.Z - spawn.Z > 16, "second client received the authoritative jump");
    for (var seq = 10; seq < 20; seq++)
    {
        await Task.Delay(85);
        await SendWorld(first, seq);
    }
    await Task.Delay(70);
    var created = (await SendWorld(first, 20, actionId: 1, action: "spawn")).Props.Single();
    await Task.Delay(380);
    var settled = (await SendWorld(second, 4)).Props.Single();
    Check(settled.Id == created.Id && settled.Z < created.Z - 10, "crate gravity replicated to the other client");
    await SendWorld(first, 21, actionId: 1, action: "spawn");
    Check((await SendWorld(second, 5)).Props.Length == 1, "repeated world action did not create a duplicate prop");
    await Task.Delay(70);
    await SendWorld(first, 22, actionId: 2, action: "push");
    await Task.Delay(280);
    var pushed = (await SendWorld(second, 6)).Props.Single();
    Check(pushed.X - settled.X > 24, "server-applied prop impulse replicated to the other client");
    using (var leftWorld = await Auth(HttpMethod.Delete, "v1/world", first.Token))
        Check(leftWorld.StatusCode == HttpStatusCode.NoContent, "participant left world without dropping chat session");
    await Task.Delay(55);
    var remaining = await SendWorld(second, 7);
    Check(remaining.Props.Length == 0 && remaining.Players.All(body => body.Id != first.SessionId),
        "departed participant and owned props were removed");

    var firstAvatar = Native(first.SessionId, "models/player/kleiner.mdl", 125);
    var secondAvatar = Native(second.SessionId, "models/player/police.mdl", -230);
    var propA = Native(Guid.NewGuid().ToString("N"), "models/props_c17/oildrum001.mdl", 300);
    var propB = Native(Guid.NewGuid().ToString("N"), "models/props_junk/wood_crate001a.mdl", -300);
    await NativeFrame(first, 101, firstAvatar, [propA]);
    var shared = await NativeFrame(second, 102, secondAvatar, [propB]);
    Check(shared.Players.Single(p => p.Id == first.SessionId).Avatar?.Model == firstAvatar.Model &&
        shared.Entities?.Length == 2, "second participant received first native avatar and both Sandbox props");
    var frozen = propA with { Position = new(420, 60, 45), Frozen = true };
    shared = await NativeFrame(first, 103, firstAvatar, [frozen]);
    Check(shared.Players.Single(p => p.Id == second.SessionId).Avatar?.Position == secondAvatar.Position &&
        shared.Entities!.Any(p => p.Owner == second.SessionId && p.Model == propB.Model), "first participant received second native avatar and prop");
    shared = await NativeFrame(second, 104, secondAvatar, []);
    Check(shared.Entities is [{ Frozen: true, Position.X: 420 }] && shared.Entities[0].Owner == first.SessionId,
        "physgun transform, freeze, removal and ownership replicated");
    var owned = shared.Entities![0];
    var grabber = secondAvatar with { Position=new(330,2,3), WeaponClass="weapon_physgun" };
    var grab = new PropGrab(owned.EntityId!, new Triple(425,2,3), new Triple(0,70,0));
    shared = await NativeFrame(second,105,grabber,[propB],grab);
    Check(shared.Drives is [{ Target.Angles.Y:70 }] && shared.Drives[0].Owner==first.SessionId &&
        shared.Drives[0].Controller==second.SessionId, "second participant can request rotation of first participant's prop");
    shared = await NativeFrame(first,105,firstAvatar,[frozen with { Position=grab.Position }]);
    Check(shared.Drives!.Single().Key == frozen.Key && shared.Entities!.Any(e=>e.EntityId==owned.EntityId && e.Position.X==425),
        "owner receives the drive and publishes movement under the same entity ID");
    shared = await NativeFrame(second,106,grabber,[propB],grab with { Freeze=true });
    Check(shared.Drives!.Single().Target.Freeze, "remote freeze request reaches the owner");
    shared = await NativeFrame(second,107,grabber,[propB]);
    Check(shared.Drives is [], "release clears the remote drive");
    var secondOwned=shared.Entities!.Single(e=>e.Owner==second.SessionId);
    var reverse = new PropGrab(secondOwned.EntityId!, propB.Position, propB.Angles);
    shared=await NativeFrame(first,106,firstAvatar with { WeaponClass="weapon_physgun" },[frozen],reverse);
    Check(shared.Drives!.Single().Owner==second.SessionId, "reverse-direction prop drive is granted");
    await Task.Delay(850);
    shared=await NativeFrame(second,108,secondAvatar,[]);
    Check(shared.Drives is [], "remote drive expires when the controller stops sending frames");
    var position = new Triple(0,0,0);
    var target = secondAvatar with { Position = new(100,0,0), Velocity=position };
    var shooter = firstAvatar with { Position=position, Velocity=position, WeaponClass="weapon_357", Hold="revolver",
        Tint=new(.1f,.5f,1), Beam=new(100,0,64), Grabbed=frozen.Key, WeaponSkin=1, Skin=2, Groups=[1,2],
        Sounds=[new SoundCue(1,"weapons/pistol/pistol_fire2.wav",position,100,1)] };
    await NativeFrame(second,110,target,[]);
    shared=await NativeFrame(first,110,shooter with { Shot=new(1,new(200,0,64)) },[frozen]);
    Check(shared.Players.Single(p=>p.Id==second.SessionId).Health==60,"server validated a supported weapon ray and applied its damage");
    var decoded=shared.Players.Single(p=>p.Id==first.SessionId).Avatar!;
    Check(decoded.Skin==2 && decoded.Groups!.SequenceEqual([1,2]) && decoded.Tint==shooter.Tint && decoded.Grabbed==frozen.Key &&
        decoded.Sounds!.Single().Id==1,"replicated appearance, beam target, weapon class and sound event identity");
    shared=await NativeFrame(first,111,shooter with { Shot=new(1,new(200,0,64)) },[frozen]);
    Check(shared.Players.Single(p=>p.Id==second.SessionId).Health==60,"replayed shot ignored");
    shared=await NativeFrame(first,112,shooter with { Shot=new(2,new(200,0,64)) },[frozen]);
    Check(shared.Players.Single(p=>p.Id==second.SessionId).Health==60,"weapon fire-rate limit enforced");
    for(var shot=3;shot<=4;shot++)
    {
        await Task.Delay(710);
        shared=await NativeFrame(first,112+shot,shooter with { Shot=new(shot,new(200,0,64)) },[frozen]);
    }
    Check(shared.Players.Single(p=>p.Id==second.SessionId).Health==0,"lethal damage entered shared death state");
    var rag=target with {Dead=true,Respawn=true,Bones=[new(3,new(100,0,5),new(0,0,90))]};
    shared=await NativeFrame(second,111,rag,[]);
    var dead=shared.Players.Single(p=>p.Id==second.SessionId);
    Check(dead.Health==0 && dead.Avatar!.Bones!.Single().Index==3,"early respawn denied and ragdoll bone survived transport");
    await Task.Delay(3100);
    shared=await NativeFrame(second,112,rag,[]);
    Check(shared.Players.Single(p=>p.Id==second.SessionId) is {Health:100,Life:1},"respawn cooldown and new life verified");
    var late = await Authorize("Late arrival", await Challenge());
    shared = await NativeFrame(late, 1, Native(late.SessionId, firstAvatar.Model, 0), []);
    Check(shared.Entities?.Single().Position == frozen.Position, "late participant received existing native prop");
    using (await Auth(HttpMethod.Delete, "v1/session", late.Token)) { }
    active.Remove(late.Token);
    await Task.Delay(1100);
    using (var status = await Auth(HttpMethod.Get, "v1/status", first.Token))
    {
        var roster = await status.Content.ReadFromJsonAsync<SessionStatus>();
        Check(status.IsSuccessStatusCode && roster!.Players.Single(p => p.Nickname == "First TestBot").PlaytimeSeconds >= 1,
            "server measured elapsed session playtime");
    }

    using (var leave = await Auth(HttpMethod.Delete, "v1/session", first.Token))
        Check(leave.StatusCode == HttpStatusCode.NoContent, "client left");
    active.Remove(first.Token);
    using (var retired = await Auth(HttpMethod.Get, "v1/status", first.Token))
        Check(retired.StatusCode == HttpStatusCode.Unauthorized, "retired session token rejected");

    var rejoined = await Authorize("First TestBot", await Challenge());
    Check(rejoined.SessionId != first.SessionId && rejoined.Token != first.Token, "rejoining established a fresh session");
}
finally
{
    foreach (var token in active)
    {
        try { using var _ = await Auth(HttpMethod.Delete, "v1/session", token); }
        catch (HttpRequestException) { }
    }
}
return 0;

async Task<Challenge> Challenge()
{
    using var response = await client.PostAsJsonAsync("v1/challenge", new Hello(Protocol.Version));
    response.EnsureSuccessStatusCode();
    return (await response.Content.ReadFromJsonAsync<Challenge>())!;
}

async Task<JoinResponse> Authorize(string name, Challenge challenge)
{
    using var response = await client.PostAsJsonAsync("v1/connect",
        new JoinRequest(Protocol.Version, challenge.Nonce, name, Protocol.Proof(secret!, challenge.Nonce)));
    response.EnsureSuccessStatusCode();
    var joined = (await response.Content.ReadFromJsonAsync<JoinResponse>())!;
    active.Add(joined.Token);
    return joined;
}

async Task<HttpResponseMessage> Auth(HttpMethod method, string path, string token, object? content = null)
{
    using var request = new HttpRequestMessage(method, path);
    request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
    if (content is not null) request.Content = JsonContent.Create(content);
    return await client.SendAsync(request);
}

async Task<WorldSnapshot> SendWorld(JoinResponse user, int sequence, float forward = 0, bool jump = false,
    int actionId = 0, string? action = null)
{
    using var response = await Auth(HttpMethod.Post, "v1/world", user.Token,
        new WorldInput("gm_flatgrass", sequence, forward, 0, 0, jump, actionId, action));
    response.EnsureSuccessStatusCode();
    return (await response.Content.ReadFromJsonAsync<WorldSnapshot>())!;
}

static Replica Native(string key, string model, float x) => new(key, model, new(x, 2, 3), new(0, 15, 0),
    new(10, 0, 0), new(0, 0, 0), false, Animation: "idle_all_01");

async Task<WorldSnapshot> NativeFrame(JoinResponse user, int seq, Replica avatar, Replica[] entities, PropGrab? grab = null)
{
    await Task.Delay(65);
    using var response = await Auth(HttpMethod.Post, "v1/world", user.Token,
        new WorldInput(user.Status.WorldMap!, seq, 0, 0, 0, false, Avatar: avatar, Entities: entities, Grab: grab));
    response.EnsureSuccessStatusCode();
    return (await response.Content.ReadFromJsonAsync<WorldSnapshot>())!;
}

static void Check(bool condition, string description)
{
    if (!condition) throw new InvalidOperationException(description);
    Console.WriteLine("PASS " + description);
}
