using System.Buffers.Binary;
using System.Numerics;
using System.Security.Cryptography;

namespace GLink.Server;

// Source VBSP world-model brush collision. Inline models and displacement surfaces
// have separate collision data and are outside this brush tracer.
internal sealed class BspCollision
{
    private const int ShotContents = 0x1 | 0x2 | 0x8 | 0x4000;
    private readonly Plane[] planes;
    private readonly Node[] nodes;
    private readonly Leaf[] leaves;
    private readonly ushort[] leafBrushes;
    private readonly Brush[] brushes;
    private readonly ushort[] sides;
    private readonly int root;

    private readonly record struct Node(int Plane, int Front, int Back);
    private readonly record struct Leaf(int First, int Count);
    private readonly record struct Brush(int First, int Count, int Contents);

    private BspCollision(byte[] bytes)
    {
        if (bytes.Length < 1036 || !bytes.AsSpan(0,4).SequenceEqual("VBSP"u8) || I32(bytes,4) is < 19 or > 21)
            throw new InvalidDataException("Unsupported Source BSP file.");
        var planeLump = Lump(1,20);
        planes = ReadTable(planeLump,20,(b,p) => {
            var normal = new Vector3(F32(b,p),F32(b,p+4),F32(b,p+8));
            var distance = F32(b,p+12);
            if (normal.LengthSquared() is < .95f or > 1.05f || !float.IsFinite(normal.LengthSquared()) ||
                !float.IsFinite(distance)) throw new InvalidDataException("Invalid BSP plane.");
            return new Plane(normal,distance);
        });
        nodes = ReadTable(Lump(5,32),32,(b,p) => new Node(I32(b,p),I32(b,p+4),I32(b,p+8)));
        var leafVersion = I32(bytes,8+10*16+8);
        var leafSize = leafVersion switch { 0 => 56, 1 => 32, _ => throw new InvalidDataException("Unsupported BSP leaf format.") };
        leaves = ReadTable(Lump(10,leafSize),leafSize,(b,p) => new Leaf(U16(b,p+24),U16(b,p+26)));
        var models = Lump(14,48);
        if (models.Length < 48) throw new InvalidDataException("Missing BSP world model.");
        root = I32(bytes,models.Offset+36);
        leafBrushes = ReadTable(Lump(17,2),2,U16);
        brushes = ReadTable(Lump(18,12),12,(b,p) => new Brush(I32(b,p),I32(b,p+4),I32(b,p+8)));
        sides = ReadTable(Lump(19,8),8,U16);
        if (!ChildValid(root) || nodes.Any(n => !Index(n.Plane,planes.Length) || !ChildValid(n.Front) || !ChildValid(n.Back)) ||
            leaves.Any(l => !Range(l.First,l.Count,leafBrushes.Length)) || leafBrushes.Any(b => b >= brushes.Length) ||
            brushes.Any(b => !Range(b.First,b.Count,sides.Length) || b.Count > 256) || sides.Any(p => p >= planes.Length))
            throw new InvalidDataException("Invalid BSP collision indices.");

        bool ChildValid(int child) => child >= 0 ? Index(child,nodes.Length) : Index(~child,leaves.Length);
        (int Offset,int Length) Lump(int id, int stride)
        {
            var at = 8+id*16;
            var offset = I32(bytes,at);
            var length = I32(bytes,at+4);
            if (!Range(offset,length,bytes.Length) || length % stride != 0 || length/stride > 262144 || I32(bytes,at+12) != 0)
                throw new InvalidDataException($"Invalid or compressed BSP lump {id}.");
            return (offset,length);
        }
        T[] ReadTable<T>((int Offset,int Length) lump,int stride,Func<byte[],int,T> decode)
        {
            var table = new T[lump.Length/stride];
            for (int index=0; index<table.Length; index++) table[index] = decode(bytes,lump.Offset+index*stride);
            return table;
        }
    }

    public static BspCollision Load(string path, string? expectedHash)
    {
        using var file = File.OpenRead(path);
        if (file.Length is < 1036 or > 256L*1024*1024) throw new InvalidDataException("BSP size is unsupported.");
        var bytes = new byte[(int)file.Length];
        file.ReadExactly(bytes);
        if (expectedHash is not null && !Convert.ToHexString(SHA256.HashData(bytes)).Equals(expectedHash,StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("BSP collision file does not match the advertised map checksum.");
        return new BspCollision(bytes);
    }

    public float Clip(Vector3 start, Vector3 direction, float maxDistance)
    {
        if (maxDistance <= 0) return 0;
        var end = start+direction*maxDistance;
        var fraction = 1f;
        var pending = new Stack<(int Child,float Begin,float End)>();
        var visited = new HashSet<int>();
        pending.Push((root,0,1));
        var budget = nodes.Length*2+leaves.Length+1;
        while (pending.TryPop(out var step))
        {
            if (--budget < 0) return 0;
            if (step.Begin > fraction) continue;
            if (step.Child < 0)
            {
                var leaf = leaves[~step.Child];
                for (int i=leaf.First; i<leaf.First+leaf.Count; i++)
                {
                    var id = leafBrushes[i];
                    if (visited.Add(id) && (brushes[id].Contents & ShotContents) != 0)
                        fraction = Math.Min(fraction,Enter(brushes[id],start,end));
                }
                continue;
            }
            var node = nodes[step.Child];
            var plane = planes[node.Plane];
            var from = Vector3.Dot(plane.Normal,Vector3.Lerp(start,end,step.Begin))-plane.D;
            var to = Vector3.Dot(plane.Normal,Vector3.Lerp(start,end,step.End))-plane.D;
            if (from >= 0 && to >= 0) pending.Push((node.Front,step.Begin,step.End));
            else if (from < 0 && to < 0) pending.Push((node.Back,step.Begin,step.End));
            else
            {
                var split = step.Begin+(step.End-step.Begin)*Math.Clamp(from/(from-to),0,1);
                pending.Push((from < 0 ? node.Front : node.Back,split,step.End));
                pending.Push((from < 0 ? node.Back : node.Front,step.Begin,split));
            }
        }
        return fraction*maxDistance;
    }

    private float Enter(Brush brush,Vector3 start,Vector3 end)
    {
        float enter = 0, leave = 1;
        for (int i=brush.First; i<brush.First+brush.Count; i++)
        {
            var plane = planes[sides[i]];
            var from = Vector3.Dot(plane.Normal,start)-plane.D;
            var to = Vector3.Dot(plane.Normal,end)-plane.D;
            if (from > 0 && to > 0) return 1;
            if (from <= 0 && to <= 0) continue;
            var crossing = from/(from-to);
            if (from > to) enter = Math.Max(enter,crossing);
            else leave = Math.Min(leave,crossing);
            if (enter > leave) return 1;
        }
        return brush.Count == 0 ? 1 : enter;
    }

    private static bool Index(int index,int count) => (uint)index < (uint)count;
    private static bool Range(int start,int length,int count) => start >= 0 && length >= 0 && length <= count-start;
    private static int I32(byte[] b,int p) => BinaryPrimitives.ReadInt32LittleEndian(b.AsSpan(p,4));
    private static ushort U16(byte[] b,int p) => BinaryPrimitives.ReadUInt16LittleEndian(b.AsSpan(p,2));
    private static float F32(byte[] b,int p) => BitConverter.Int32BitsToSingle(I32(b,p));
}
