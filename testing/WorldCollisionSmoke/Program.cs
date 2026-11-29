using System.Numerics;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using GLink.Networking;
using GLink.Server;

if (args.Length != 2 || Directory.Exists(args[1])) throw new ArgumentException("Pass gm_construct.bsp and a new fixture directory.");
var path = args[0];
var digest = Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(path)));
using (var rsa=RSA.Create(2048))
{
    var request=new CertificateRequest("CN=TLS purpose fixture",rsa,HashAlgorithmName.SHA256,RSASignaturePadding.Pkcs1);
    request.CertificateExtensions.Add(new X509EnhancedKeyUsageExtension(new OidCollection {new("1.3.6.1.5.5.7.3.2")},true));
    using var wrongPurpose=request.CreateSelfSigned(DateTimeOffset.UtcNow.AddMinutes(-1),DateTimeOffset.UtcNow.AddMinutes(1));
    Check(!SecureHttp.ValidLeaf(wrongPurpose),"TLS client-only certificate is rejected by leaf pin policy");
}
var collision = BspCollision.Load(path,digest);
try { BspCollision.Load(path,new string('0',64)); throw new Exception("Hash mismatch accepted."); }
catch (InvalidDataException) { Console.WriteLine("PASS BSP digest mismatch rejected"); }

var feet = new Vector3(704,132,-143);
var eye = feet + Vector3.UnitZ*64;
var headings = Enumerable.Range(0,36).Select(i => i*10f).Select(yaw =>
{
    float radians = yaw*MathF.PI/180;
    var direction = new Vector3(MathF.Cos(radians),MathF.Sin(radians),0);
    return (yaw,direction,distance:collision.Clip(eye,direction,2048));
}).ToArray();
var clear = headings.OrderByDescending(h => h.distance).First();
var wall = headings.Where(h=>h.distance is > 48 and < 1500).OrderBy(h=>h.distance).First();
Check(clear.distance>135,"actual gm_construct has a clear line from a map spawn");
Check(wall.distance<1500,"loaded map geometry clips a ray against a real wall");

var player = Guid.NewGuid().ToString("N");
var target = Guid.NewGuid().ToString("N");
WorldSnapshot Fire(World world,(float yaw,Vector3 direction,float distance) heading,float range)
{
    var victim = feet+heading.direction*range;
    world.Update(target,Frame(target,victim));
    var shot = new Shot(1,AsTriple(eye+heading.direction*(range+50)));
    return world.Update(player,Frame(player,feet,heading.yaw,shot));
}
Check(Fire(new World(collision),wall,wall.distance+35).Players.Single(p=>p.Id==target).Health==100,
    "server rejects a client ray claiming to hit a player behind a real BSP wall");
Check(Fire(new World(collision),clear,100).Players.Single(p=>p.Id==target).Health==60,
    "server accepts a valid player hit on the clear side of the map");

const string password = "fixture password";
var localKey = Protocol.RandomToken();
var sessions = new Sessions("Geometry fixture",password,null,4,localKey,"gm_construct",null,collision);
var guest = Join(password,"Guest");
var host = Join(localKey,"Host");
Check(host.HostSimulation && guest.HostSimulation,"host and guest share the same NPC capability");
var spawn = new NpcSpawn(Guid.NewGuid().ToString("N"),"npc_zombie",AsTriple(feet+clear.direction*35));
Check(sessions.ApplyWorld(guest.Token,Frame(guest.SessionId,feet) with { Npcs=[spawn] })!.Npcs!.Length==1,
    "member creates a shared NPC");
var hosted = sessions.ApplyWorld(host.Token,Frame(host.SessionId,feet+clear.direction*125) with { Npcs=[spawn] })!;
Check(hosted.Npcs!.Length==1,"repeated NPC creation from the host is idempotent");
using (var stop = new CancellationTokenSource(300))
{
    try { await sessions.Simulate(stop.Token); }
    catch (OperationCanceledException) when (stop.IsCancellationRequested) { }
}
var guestFrame = sessions.PollWorld(guest.Token)!;
var hostFrame = sessions.PollWorld(host.Token)!;
var sharedNpc = hostFrame.Npcs!.Single();
Check(guestFrame.Npcs!.Single()==sharedNpc && sharedNpc.Target==guest.SessionId,
    "two players receive the same NPC and its authoritative remote target");
Check(hostFrame.Players.Single(p=>p.Id==guest.SessionId).Health==88,"one server-side melee attack affects shared remote player health");

var combat = new World(collision);
var endFeet = feet + clear.direction*100;
var opposite = (clear.yaw+180)%360;
var start = AsTriple(eye);
var backwards = new Shot(1,AsTriple(eye-clear.direction*20),AsTriple(endFeet+Vector3.UnitZ*64));
var forwards = new Shot(1,AsTriple(eye+clear.direction*120),start);
combat.Update(player,Frame(player,feet));
combat.Update(target,Frame(target,endFeet,opposite,backwards));
await Task.Delay(65);
var crossfire = combat.Update(player,Frame(player,feet,clear.yaw,forwards) with {Sequence=2});
Check(crossfire.Players.All(p=>p.Health==60),"member can hit host and host can hit member with actual muzzle starts");
var notifications=crossfire.Effects!;
Check(notifications is [{Kind:"hit"},{Kind:"hit"}] && notifications[0].Source==target && notifications[0].Target==player &&
    notifications[1].Source==player && notifications[1].Target==target &&
    combat.Poll(target)!.Effects!.SequenceEqual(notifications),"both participants receive matching blood and pain event IDs");
await Task.Delay(65);
var noRepeat = combat.Update(target,Frame(target,endFeet,opposite,backwards) with {Sequence=2});
Check(noRepeat.Effects!.Length==2,"duplicate shot emits no duplicate impact or damage event");
await Task.Delay(720);
var impact = combat.Update(player,Frame(player,feet,wall.yaw,new Shot(2,AsTriple(eye+wall.direction*2048),start)) with {Sequence=3});
Check(impact.Effects!.Last() is {Kind:"impact",Target:null},"map collision publishes a surface impact");
for(int id=2;id<=3;id++)
{
    await Task.Delay(720);
    crossfire=combat.Update(target,Frame(target,endFeet,opposite,backwards with {Id=id}) with {Sequence=id+1});
}
Check(crossfire.Players.Single(p=>p.Id==player).Health==0 && crossfire.Effects!.Last().Kind=="death",
    "member can kill the host and both receive the death event");
await Task.Delay(3050);
var life=Frame(player,feet);
crossfire=combat.Update(player,life with {Sequence=4,Avatar=life.Avatar! with {Dead=true,Respawn=true}});
Check(crossfire.Players.Single(p=>p.Id==player) is {Health:100,Life:1},"host respawns after the same damage and cooldown rules");

var props = new World();
var objectA = life.Avatar! with {Key=Guid.NewGuid().ToString("N"),Position=new(30,0,0),Authority=0,
    Ragdoll=true,Bones=[new(0,new(4,0,6),new(0,15,0),"ValveBiped.Bip01_Pelvis")]};
var objectB = objectA with {Key=Guid.NewGuid().ToString("N"),Position=new(-30,0,0)};
WorldInput Manipulator(string id, int sequence, Replica item, PropGrab? grab=null)
{
    var frame=Frame(id,Vector3.Zero);
    return frame with {Sequence=sequence,Avatar=frame.Avatar! with {WeaponClass="weapon_physgun"},Entities=[item],Grab=grab};
}
props.Update(player,Manipulator(player,1,objectA));
var objects=props.Update(target,Manipulator(target,1,objectB)).Entities!;
foreach (var (controller, owner, ownProp, otherProp, controllerSequence, ownerSequence) in new[]
    { (target,player,objectB,objectA,2,2), (player,target,objectA,objectB,5,5) })
{
    await Task.Delay(65);
    var entity=objects.Single(p=>p.Owner==owner);
    var goal=entity.Position with {Z=16};
    var grab=new PropGrab(entity.EntityId!,goal,new(0,45,0),Freeze:true);
    var granted=props.Update(controller,Manipulator(controller,controllerSequence,ownProp,grab));
    var command=granted.Drives!.Single();
    Check(command.Authority>0 && command.Target.Freeze,"server grants a stamped ragdoll rotation and freeze to either role");
    var stale=props.Update(owner,Manipulator(owner,ownerSequence,otherProp with {Authority=null,Position=new(500,0,0)}));
    Check(stale.Entities!.Single(p=>p.Owner==owner).Position==entity.Position,"stale owner transforms cannot overwrite a granted control epoch");
    await Task.Delay(65);
    var acknowledged=props.Update(owner,Manipulator(owner,ownerSequence+1,otherProp with {Authority=command.Authority,Position=goal,Frozen=true}));
    Check(acknowledged.Entities!.Single(p=>p.Owner==owner) is { Frozen:true, Position.Z:16 } replica &&
        replica.Bones!.Single().Name==objectA.Bones![0].Name,"matching owner acknowledgement preserves transform and named ragdoll pose");
    var unfrozen=props.Update(controller,Manipulator(controller,controllerSequence+1,ownProp,grab with {Freeze=false,Unfreeze=true}));
    Check(unfrozen.Drives!.Single().Target.Unfreeze,"either role can unfreeze using the same control lease");
    await Task.Delay(65);
    Check(props.Update(controller,Manipulator(controller,controllerSequence+2,ownProp)).Drives is [],"either role can release the prop");
}

var export = Path.Combine(args[1],"export");
Directory.CreateDirectory(Path.Combine(export,"models"));
File.WriteAllBytes(Path.Combine(export,"models","fixture.mdl"),[1,2,3]);
Directory.CreateDirectory(Path.Combine(export,"maps"));
var map = new byte[1036];
"VBSP"u8.CopyTo(map);
System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(map.AsSpan(4,4),20);
System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(map.AsSpan(8,4),map.Length);
var entities = """{"classname" "worldspawn"}"""u8.ToArray();
System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(map.AsSpan(12,4),entities.Length);
File.WriteAllBytes(Path.Combine(export,"maps","gm_demo.bsp"),[..map,..entities]);
var archive = LooseContent.Pack(export);
File.WriteAllBytes(Path.Combine(args[1],"generated.gma"),archive);
Check(archive.AsSpan(0,5).SequenceEqual("GMAD\u0003"u8),"loose export generates a Source GMA archive");
Directory.CreateDirectory(Path.Combine(export,"lua"));
File.WriteAllText(Path.Combine(export,"lua","test.lua"),"-- rejected");
try { LooseContent.Pack(export); throw new Exception("Script path accepted."); }
catch (IOException ex) when (ex.Message.StartsWith("Unsupported loose content path",StringComparison.Ordinal))
{ Console.WriteLine("PASS loose export refuses Lua files"); }

JoinResponse Join(string key,string name)
{
    var hello = sessions.Begin("127.0.0.1")!;
    return sessions.Join("127.0.0.1",new(Protocol.Version,hello.Nonce,name,Protocol.Proof(key,hello.Nonce))).Item2!;
}

static Triple AsTriple(Vector3 position) => new(position.X,position.Y,position.Z);
static WorldInput Frame(string id,Vector3 position,float yaw=0,Shot? shot=null) => new("gm_construct",1,0,0,yaw,false,
    Avatar:new(id,"models/player/kleiner.mdl",AsTriple(position),new(0,yaw,0),new(0,0,0),new(0,0,0),false,
        WeaponClass:"weapon_357",Shot:shot));
static void Check(bool condition,string message)
{
    if (!condition) throw new InvalidOperationException(message);
    Console.WriteLine("PASS " + message);
}
