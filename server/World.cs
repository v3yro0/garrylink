using System.Diagnostics;
using System.Numerics;
using GLink.Networking;

namespace GLink.Server;

internal sealed class World(BspCollision? collision = null)
{
    public const string DefaultMap = "gm_flatgrass";
    private const float Floor = -12288f;
    private const float Step = 1f / 30;
    private const float Gravity = 600;
    private const float HalfBox = 20;
    private const float PlayerRadius = 16;
    private const float PlayerHeight = 72;
    private const int MaxProps = 48;
    private static readonly Vector2 Center = new(-512, 0);
    private const float Extent = 416;
    private readonly Dictionary<string, Actor> actors = new();
    private readonly List<Box> boxes = new();
    private readonly Dictionary<string, (PropDrive Drive, long Updated)> drives = new();
    private readonly Dictionary<string,long> propAuthorities = new();
    private long nextAuthority, nextEffect;
    private readonly Queue<(long Tick,CombatEffect Effect)> effects = new();
    private readonly Dictionary<string, Npc> npcs = new();
    private const int GrabRange = 768;
    private long tick;

    private sealed class Actor(Vector3 position)
    {
        public Vector3 Position = position;
        public float Vertical;
        public WorldInput? Input;
        public long Received;
        public long LastHeartbeat;
        public long Action;
        public bool Moving;
        public int Health = 100;
        public int Life;
        public long DeathTime;
        public long LastShot;
        public long ShotId;
        public bool NativeDead;
        public readonly Dictionary<string, Replica> Entities = new();
    }

    private sealed class Box(string owner, Vector3 position)
    {
        public readonly string Owner = owner;
        public readonly string Id = Guid.NewGuid().ToString("N");
        public Vector3 Position = position;
        public Vector3 Velocity;
    }

    private sealed class Npc(string owner,NpcSpawn spawn,Vector3 position)
    {
        public string Owner { get; } = owner;
        public string Type { get; } = spawn.Class;
        public Vector3 Position = position;
        public float Yaw;
        public int Health = spawn.Class == "npc_headcrab" ? 35 : 100;
        public string Activity = "idle";
        public string? Target;
        public long AttackAt;
    }

    public static bool Valid(WorldInput input, string map) => input.Map == map && (map == DefaultMap || input.Avatar is not null && input.Action is null) && input.Sequence is > 0 and <= 1_000_000_000 &&
        float.IsFinite(input.Forward) && input.Forward is >= -1 and <= 1 &&
        float.IsFinite(input.Right) && input.Right is >= -1 and <= 1 &&
        float.IsFinite(input.Yaw) && input.Yaw is >= -360 and <= 360 &&
        (input.Workshop is null || input.Workshop.Length <= 32 && input.Workshop.All(w => w?.Valid() == true)) &&
        (input.Avatar is null || input.Avatar.Valid()) &&
        (input.Grab is null || input.Avatar is { WeaponClass: "weapon_physgun", Dead: false } && input.Grab.Valid()) &&
        (input.Npcs is null || input.Npcs.Length <= 16 && input.Npcs.All(n => n?.Valid() == true)) &&
        (input.Entities is null || input.Avatar is not null && input.Entities.Length <= 6 &&
            input.Entities.All(e => e?.Valid() == true) && input.Entities.Select(e => e.Key).Distinct().Count() == input.Entities.Length) &&
        (input.ActionId == 0 && input.Action is null ||
         input.ActionId is > 0 and <= 1_000_000_000 && input.Action is "spawn" or "push");

    public WorldSnapshot Update(string id, WorldInput input, bool hostSimulation = false)
    {
        if (!actors.TryGetValue(id, out var actor))
        {
            var slot = 0;
            while (slot < Protocol.MaxPlayers - 1 &&
                actors.Values.Any(other => Vector3.DistanceSquared(other.Position, Spawn(slot)) < 64 * 64))
                slot++;
            actor = new Actor(Spawn(slot));
            actors.Add(id, actor);
        }
        var now = Stopwatch.GetTimestamp();
        actor.LastHeartbeat = now;
        if ((actor.Input is null || input.Sequence > actor.Input.Sequence) &&
            (actor.Received == 0 || Stopwatch.GetElapsedTime(actor.Received, now).TotalMilliseconds >= 40))
        {
            actor.Received = now;
            actor.Input = input;
            if (input.Avatar is { } avatar)
            {
                actor.Position = new(avatar.Position.X, avatar.Position.Y, avatar.Position.Z);
                if (avatar.Dead && !actor.NativeDead && actor.Health>0) Damage(actor,actor.Health,now);
                actor.NativeDead=avatar.Dead;
                if (actor.Health == 0 && avatar.Respawn && Stopwatch.GetElapsedTime(actor.DeathTime, now).TotalSeconds >= 3)
                {
                    actor.Health = 100;
                    actor.Life++;
                }
                ApplyShot(id, actor, avatar, now);
                actor.Moving = Math.Abs(avatar.Velocity.X) + Math.Abs(avatar.Velocity.Y) > 2;
                var entities = input.Entities ?? [];
                foreach (var key in actor.Entities.Keys.Except(entities.Select(e => e.Key)).ToArray())
                {
                    propAuthorities.Remove(actor.Entities[key].EntityId!);
                    actor.Entities.Remove(key);
                }
                var count = actors.Values.Sum(a => a.Entities.Count);
                foreach (var entity in entities)
                {
                    if (!actor.Entities.TryGetValue(entity.Key, out var previous) && count++ >= MaxProps) continue;
                    if (previous is not null && (previous.Authority.HasValue || entity.Authority.HasValue) &&
                        propAuthorities.TryGetValue(previous.EntityId!,out var authority) && entity.Authority != authority) continue;
                    actor.Entities[entity.Key] = entity with { Owner = id, EntityId = previous?.EntityId ?? Guid.NewGuid().ToString("N") };
                }
                UpdateGrab(id, actor, input, now);
                if (hostSimulation && collision is not null)
                {
                    foreach (var spawn in input.Npcs ?? [])
                    {
                        if (npcs.Count >= 16 || npcs.Values.Count(n => n.Owner == id) >= 4 || npcs.ContainsKey(spawn.Id) ||
                            Vector3.DistanceSquared(actor.Position,Point(spawn.Position)) > 2048*2048) continue;
                        var position = Point(spawn.Position);
                        if (Ground(position) is { } grounded) npcs.Add(spawn.Id,new(id,spawn,grounded));
                    }
                }
            }
            if (input.ActionId > actor.Action)
            {
                if (input.Action == "spawn") SpawnBox(id, actor, input.Yaw);
                if (input.Action == "push") PushBox(actor, input.Yaw);
                actor.Action = input.ActionId;
            }
        }
        return Snapshot(actor);
    }

    public WorldSnapshot? Poll(string id)
    {
        if (!actors.TryGetValue(id,out var actor)) return null;
        actor.LastHeartbeat=Stopwatch.GetTimestamp();
        return Snapshot(actor);
    }

    private WorldSnapshot Snapshot(Actor actor)
    {
        return new(tick, actor.Input?.Sequence ?? 0, actor.Action,
            actors.Select(item => Body(item.Key, item.Value.Position, item.Value.Input?.Yaw ?? 0, item.Value.Moving) with { Avatar = item.Value.Input?.Avatar, Health = item.Value.Health, Life = item.Value.Life }).ToArray(),
            boxes.Select(box => Body(box.Id, box.Position, 0, box.Velocity.LengthSquared() > 4)).ToArray(),
            actors.Values.SelectMany(a => a.Entities.Values).ToArray(),
            drives.Values.Where(x => actors.TryGetValue(x.Drive.Owner, out var owner) &&
                owner.Entities.TryGetValue(x.Drive.Key, out var prop) && prop.EntityId == x.Drive.Target.EntityId)
                .Select(x => x.Drive).ToArray(),
            npcs.Select(entry => new NpcState(entry.Key,entry.Value.Type,ToTriple(entry.Value.Position),entry.Value.Yaw,
                entry.Value.Health,entry.Value.Activity,entry.Value.Target)).ToArray(),effects.Select(e=>e.Effect).ToArray());
    }

    private void UpdateGrab(string controller, Actor actor, WorldInput input, long now)
    {
        drives.TryGetValue(controller, out var existing);
        if (input.Grab is not { } grab || actor.Health == 0 ||
            Vector3.DistanceSquared(actor.Position, Point(grab.Position)) > GrabRange * GrabRange)
        {
            drives.Remove(controller);
            return;
        }
        foreach (var (owner, source) in actors)
        {
            if (owner == controller) continue;
            foreach (var prop in source.Entities.Values)
            {
                if (prop.EntityId != grab.EntityId || source.Input?.Avatar?.Grabbed == prop.Key)
                    continue;
                if (existing.Drive?.Target.EntityId != grab.EntityId &&
                    (Vector3.DistanceSquared(actor.Position, Point(prop.Position)) > GrabRange * GrabRange ||
                     Vector3.DistanceSquared(Point(grab.Position),Point(prop.Position)) > 112 * 112)) break;
                if (drives.Values.Any(x => x.Drive.Controller != controller && x.Drive.Target.EntityId == grab.EntityId)) break;
                var from = Point(prop.Position);
                var delta = Point(grab.Position)-from;
                var distance = delta.Length();
                if (distance > 1 && collision is not null)
                {
                    var clip = collision.Clip(from,delta/distance,distance);
                    if (clip < distance-.01f) grab = grab with { Position=ToTriple(from+delta*(Math.Max(0,clip-2)/distance)) };
                }
                var epoch = existing.Drive?.Target.EntityId == grab.EntityId ? existing.Drive.Authority : ++nextAuthority;
                propAuthorities[grab.EntityId] = epoch;
                drives[controller] = (new(controller,owner,prop.Key,grab,epoch),now);
                return;
            }
        }
        drives.Remove(controller);
    }

    private static Vector3 Point(Triple p) => new(p.X,p.Y,p.Z);
    private static Triple ToTriple(Vector3 p) => new(p.X,p.Y,p.Z);

    private Vector3? Ground(Vector3 feet)
    {
        var start = feet + Vector3.UnitZ*24;
        var distance = collision!.Clip(start,-Vector3.UnitZ,100);
        return distance is > .02f and < 99.98f ? start - Vector3.UnitZ*(distance-.1f) : null;
    }

    private void AdvanceNpcs()
    {
        var now = Stopwatch.GetTimestamp();
        foreach (var npc in npcs.Values)
        {
            if (npc.Health == 0) { npc.Activity = "dead"; npc.Target = null; continue; }
            npc.Activity = "idle";
            npc.Target = null;
            var eye = npc.Position+Vector3.UnitZ*(npc.Type == "npc_headcrab" ? 10 : 36);
            Actor? victim = null;
            float distance = 1024;
            foreach (var (id, actor) in actors)
            {
                if (actor.Health == 0 || actor.Input?.Avatar is not { Dead:false }) continue;
                var delta = actor.Position+Vector3.UnitZ*32-eye;
                var range = delta.Length();
                if (range >= distance || range < .01f || collision!.Clip(eye,delta/range,range)+.03f < range) continue;
                victim = actor;
                distance = range;
                npc.Target = id;
            }
            if (victim is null) continue;
            var motion = victim.Position-npc.Position;
            motion.Z = 0;
            if (motion.LengthSquared() < .01f) continue;
            var heading = Vector3.Normalize(motion);
            npc.Yaw = MathF.Atan2(heading.Y,heading.X)*180/MathF.PI;
            if (motion.LengthSquared() <= 44*44)
            {
                if (npc.AttackAt != 0 && Stopwatch.GetElapsedTime(npc.AttackAt,now).TotalSeconds < .9)
                {
                    if (Stopwatch.GetElapsedTime(npc.AttackAt,now).TotalSeconds < .35) npc.Activity = "attack";
                    continue;
                }
                npc.AttackAt = now;
                npc.Activity = "attack";
                Damage(victim,npc.Type == "npc_fastzombie" ? 16 : 12,now);
                continue;
            }
            var stride = (npc.Type == "npc_fastzombie" ? 155f : 80f)*Step;
            if (collision!.Clip(eye,heading,stride+10) >= stride+9.99f &&
                Ground(npc.Position+heading*stride) is { } next && MathF.Abs(next.Z-npc.Position.Z) <= 18)
            {
                npc.Position = next;
                npc.Activity = "run";
            }
        }
    }

    // Native traces bound the ray against each shooter's local map. Target choice, damage,
    // cooldown, life state and idempotency are determined here.
    private void ApplyShot(string owner, Actor shooter, Replica pose, long now)
    {
        if (pose.Shot is not { } shot || shot.Id <= shooter.ShotId) return;
        shooter.ShotId = shot.Id;
        var (damage, interval) = pose.WeaponClass switch
        {
            "weapon_pistol" => (12, .14), "weapon_357" => (40, .7), "weapon_smg1" => (8, .075),
            "weapon_ar2" => (11, .10), "weapon_shotgun" => (25, .7), _ => (0, 1.0)
        };
        if (damage == 0 || shooter.Health == 0 || pose.Dead ||
            shooter.LastShot != 0 && Stopwatch.GetElapsedTime(shooter.LastShot, now).TotalSeconds < interval) return;
        shooter.LastShot = now;
        var origin = shooter.Position + Vector3.UnitZ * (pose.Crouching ? 28 : 64);
        if (shot.Start is { } start)
        {
            var actual = Point(start);
            if (Vector3.DistanceSquared(origin,actual) > 32*32) return;
            origin = actual;
        }
        var offset = new Vector3(shot.End.X, shot.End.Y, shot.End.Z) - origin;
        var distance = Math.Min(offset.Length(), 8192);
        if (distance < 1) return;
        var ray = Vector3.Normalize(offset);
        var pitch = pose.Pitch * MathF.PI / 180;
        var aim = Heading(shooter.Input!.Yaw) * MathF.Cos(pitch) - Vector3.UnitZ * MathF.Sin(pitch);
        if (Vector3.Dot(aim, ray) < .97f) return;
        var surface=shot.Surface;
        if (collision is not null)
        {
            var clip=collision.Clip(origin,ray,distance);
            surface |= clip < distance-.01f;
            distance = Math.Min(distance,Math.Max(0,clip-.03f));
            if (distance <= 0) return;
        }
        Actor? hit = null;
        string? hitId = null;
        foreach (var (id, target) in actors)
        {
            if (id == owner || target.Health <= 0 || target.Input?.Avatar is not { Dead: false } other) continue;
            // Test a bounded player hull composed of overlapping spheres.
            foreach (var height in new[] { 14, other.Crouching ? 24 : 38, other.Crouching ? 32 : 60 })
            {
                var delta = target.Position + Vector3.UnitZ * height - origin;
                var along = Vector3.Dot(delta, ray);
                var radial = delta.LengthSquared() - along * along;
                if (along < 0 || radial > 16 * 16) continue;
                var entry = Math.Max(0, along - MathF.Sqrt(16 * 16 - radial));
                if (entry > distance) continue;
                distance = entry;
                hit = target;
                hitId = id;
            }
        }
        Npc? npcHit = null;
        foreach (var npc in npcs.Values)
        {
            if (npc.Health == 0) continue;
            var delta = npc.Position+Vector3.UnitZ*(npc.Type == "npc_headcrab" ? 10 : 36)-origin;
            var along = Vector3.Dot(delta,ray);
            var radius = npc.Type == "npc_headcrab" ? 14 : 28;
            var radial = delta.LengthSquared()-along*along;
            if (along < 0 || radial > radius*radius) continue;
            var entry = Math.Max(0,along-MathF.Sqrt(radius*radius-radial));
            if (entry > distance) continue;
            distance = entry;
            npcHit = npc;
        }
        var point = origin+ray*distance;
        if (npcHit is not null)
        {
            npcHit.Health = Math.Max(0,npcHit.Health-damage);
            PublishEffect(npcHit.Health==0 ? "death" : "hit",owner,null,point,-ray);
        }
        else if (hit is not null)
        {
            Damage(hit,damage,now);
            PublishEffect(hit.Health==0 ? "death" : "hit",owner,hitId,point,-ray);
        }
        else if (surface) PublishEffect("impact",owner,null,point,-ray);
    }

    private void PublishEffect(string kind,string source,string? target,Vector3 point,Vector3 normal)
    {
        if (effects.Count>=64) effects.Dequeue();
        effects.Enqueue((tick,new(++nextEffect,kind,source,target,ToTriple(point),ToTriple(Vector3.Clamp(normal,-Vector3.One,Vector3.One)))));
    }

    private static void Damage(Actor actor,int amount,long now)
    {
        actor.Health = Math.Max(0,actor.Health-amount);
        if (actor.Health == 0) actor.DeathTime = now;
    }

    public void Remove(string id)
    {
        if (!actors.Remove(id,out var actor)) return;
        foreach (var prop in actor.Entities.Values) propAuthorities.Remove(prop.EntityId!);
        foreach (var controller in drives.Where(x => x.Key == id || x.Value.Drive.Owner == id).Select(x => x.Key).ToArray())
            drives.Remove(controller);
        boxes.RemoveAll(box => box.Owner == id);
    }

    public void Advance()
    {
        tick++;
        while (effects.TryPeek(out var effect) && tick-effect.Tick > 55) effects.Dequeue();
        foreach (var controller in drives.Where(x => Stopwatch.GetElapsedTime(x.Value.Updated).TotalSeconds > .7)
            .Select(x => x.Key).ToArray()) drives.Remove(controller);
        foreach (var (id, actor) in actors.ToArray())
        {
            var elapsed = Stopwatch.GetElapsedTime(actor.Received).TotalSeconds;
            if (Stopwatch.GetElapsedTime(actor.LastHeartbeat).TotalSeconds > 10) { Remove(id); continue; }
            if (actor.Input?.Avatar is null) MoveActor(actor, elapsed < .3 ? actor.Input : null);
        }
        if (npcs.Count > 0) AdvanceNpcs();
        foreach (var box in boxes)
        {
            box.Velocity.Z -= Gravity * Step;
            box.Position += box.Velocity * Step;
            var clipped = Clamp(box.Position, HalfBox);
            if (clipped.X != box.Position.X) box.Velocity.X *= -.3f;
            if (clipped.Y != box.Position.Y) box.Velocity.Y *= -.3f;
            box.Position = clipped;
            if (box.Position.Z <= Floor + HalfBox)
            {
                box.Position.Z = Floor + HalfBox;
                box.Velocity.Z = box.Velocity.Z < -40 ? -box.Velocity.Z * .18f : 0;
                box.Velocity.X *= .88f;
                box.Velocity.Y *= .88f;
            }
        }
        for (var i = 0; i < boxes.Count; i++)
        for (var j = i + 1; j < boxes.Count; j++)
            SeparateBoxes(boxes[i], boxes[j]);
    }

    private static Vector3 Spawn(int slot) =>
        new(Center.X - 310 + slot % 8 * 86, Center.Y - 280 + slot / 8 * 172, Floor);

    private static WorldBody Body(string id, Vector3 position, float yaw, bool moving) =>
        new(id, position.X, position.Y, position.Z, yaw, moving);

    private static Vector3 Heading(float yaw)
    {
        var radians = yaw * MathF.PI / 180;
        return new(MathF.Cos(radians), MathF.Sin(radians), 0);
    }

    private void MoveActor(Actor actor, WorldInput? input)
    {
        var original = actor.Position;
        if (input is not null)
        {
            var heading = Heading(input.Yaw);
            var movement = heading * input.Forward + new Vector3(heading.Y, -heading.X, 0) * input.Right;
            if (movement.LengthSquared() > 1) movement = Vector3.Normalize(movement);
            var step = movement * (220 * Step);
            foreach (var offset in new[] { new Vector3(step.X, 0, 0), new Vector3(0, step.Y, 0) })
            {
                var candidate = Clamp(actor.Position + offset, PlayerRadius);
                if (!boxes.Any(box => OverlapPlayer(candidate, box.Position))) actor.Position = candidate;
            }
        }

        var ground = Floor;
        foreach (var box in boxes)
        {
            var top = box.Position.Z + HalfBox;
            if (top <= actor.Position.Z + 1 && Near(actor.Position, box.Position, HalfBox + PlayerRadius))
                ground = Math.Max(ground, top);
        }
        if (actor.Position.Z <= ground + 1 && actor.Vertical <= 0)
        {
            actor.Position.Z = ground;
            actor.Vertical = input?.Jump == true ? 240 : 0;
        }
        else actor.Vertical -= Gravity * Step;
        actor.Position.Z = Math.Max(ground, actor.Position.Z + actor.Vertical * Step);
        actor.Moving = Vector2.DistanceSquared(new(original.X, original.Y),
            new(actor.Position.X, actor.Position.Y)) > .001f;
    }

    private void SpawnBox(string owner, Actor actor, float yaw)
    {
        if (boxes.Count >= MaxProps || boxes.Count(box => box.Owner == owner) >= 6) return;
        var pos = Clamp(actor.Position + Heading(yaw) * 78 + Vector3.UnitZ * 44, HalfBox);
        if (actors.Values.Any(player => OverlapPlayer(player.Position, pos)) ||
            boxes.Any(box => IsBoxOverlap(box.Position, pos))) return;
        boxes.Add(new Box(owner, pos));
    }

    private void PushBox(Actor actor, float yaw)
    {
        var heading = Heading(yaw);
        Box? target = null;
        var nearest = 150f * 150;
        foreach (var box in boxes)
        {
            var offset = box.Position - actor.Position;
            var distance = offset.LengthSquared();
            if (distance < 1 || distance >= nearest || Vector3.Dot(Vector3.Normalize(offset), heading) < .55f) continue;
            target = box;
            nearest = distance;
        }
        if (target is null) return;
        target.Velocity = heading * 270 + Vector3.UnitZ * 135;
    }

    private static bool Near(Vector3 a, Vector3 b, float range) =>
        MathF.Abs(a.X - b.X) < range && MathF.Abs(a.Y - b.Y) < range;

    private static bool OverlapPlayer(Vector3 feet, Vector3 box) =>
        feet.Z < box.Z + HalfBox && feet.Z + PlayerHeight > box.Z - HalfBox &&
        Near(feet, box, PlayerRadius + HalfBox);

    private static bool IsBoxOverlap(Vector3 a, Vector3 b) =>
        Near(a, b, 2 * HalfBox) && MathF.Abs(a.Z - b.Z) < 2 * HalfBox;

    private static Vector3 Clamp(Vector3 position, float radius) => new(
        Math.Clamp(position.X, Center.X - Extent + radius, Center.X + Extent - radius),
        Math.Clamp(position.Y, Center.Y - Extent + radius, Center.Y + Extent - radius), position.Z);

    private static void SeparateBoxes(Box a, Box b)
    {
        if (!IsBoxOverlap(a.Position, b.Position)) return;
        var delta = b.Position - a.Position;
        var overlap = new Vector3(2 * HalfBox) - Vector3.Abs(delta);
        var axis = overlap.X <= overlap.Y && overlap.X <= overlap.Z ? 0 : overlap.Y <= overlap.Z ? 1 : 2;
        var signedAxis = (axis == 0 ? Vector3.UnitX : axis == 1 ? Vector3.UnitY : Vector3.UnitZ) *
            (delta[axis] >= 0 ? 1 : -1);
        var correction = signedAxis * (overlap[axis] * .5f);
        a.Position = Clamp(a.Position - correction, HalfBox);
        b.Position = Clamp(b.Position + correction, HalfBox);
        a.Position.Z = Math.Max(Floor + HalfBox, a.Position.Z);
        b.Position.Z = Math.Max(Floor + HalfBox, b.Position.Z);
        var approach = Vector3.Dot(a.Velocity - b.Velocity, signedAxis);
        if (approach <= 0) return;
        var impulse = signedAxis * (approach * .55f);
        a.Velocity -= impulse;
        b.Velocity += impulse;
    }
}
