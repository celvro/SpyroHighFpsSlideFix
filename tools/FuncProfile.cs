// Function-level view of stack samples of the game (tools\tests\game\func_profile.ps1 records them,
// tools\Analyze-FuncProfile.ps1 reports them). No symbols: every function's bounds come from the exe's .pdata
// (x64 unwind table; a chained entry is followed to the function it belongs to), and names come from what the
// running game told us (UFunction native thunks, class default objects' vtables, GNatives, UE4SS's anchors) plus a
// hand-kept list (tools\funcprofile-names.tsv). A leaf function has no .pdata entry: its start is found in the
// decrypted .text, after the int3 padding before it, when the exe given has a readable .text.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;

public class PeFunctions
{
    public uint[] Begin, End, Primary;
    public uint TextBegin, TextEnd;
    byte[] file;
    List<uint[]> sections = new List<uint[]>();   // va, size, raw
    public bool TextReadable;

    public int Offset(uint rva)
    {
        foreach (var s in sections) if (rva >= s[0] && rva < s[0] + s[1]) return (int)(s[2] + (rva - s[0]));
        return -1;
    }

    public static PeFunctions Load(string path)
    {
        var p = new PeFunctions();
        var b = p.file = File.ReadAllBytes(path);
        int pe = BitConverter.ToInt32(b, 0x3C);
        int nsec = BitConverter.ToUInt16(b, pe + 6);
        int optSize = BitConverter.ToUInt16(b, pe + 20);
        int opt = pe + 24;
        uint excRva = BitConverter.ToUInt32(b, opt + 112 + 3 * 8), excSize = BitConverter.ToUInt32(b, opt + 112 + 3 * 8 + 4);
        for (int i = 0; i < nsec; i++)
        {
            int o = opt + optSize + 40 * i;
            string name = Encoding.ASCII.GetString(b, o, 8).TrimEnd('\0');
            uint vsize = BitConverter.ToUInt32(b, o + 8), va = BitConverter.ToUInt32(b, o + 12), rawSize = BitConverter.ToUInt32(b, o + 16), raw = BitConverter.ToUInt32(b, o + 20);
            p.sections.Add(new uint[] { va, Math.Min(vsize == 0 ? rawSize : vsize, rawSize), raw });
            if (name == ".text") { p.TextBegin = va; p.TextEnd = va + vsize; }
        }
        int n = (int)(excSize / 12), e0 = p.Offset(excRva);
        var begin = new uint[n]; var end = new uint[n]; var unwind = new uint[n];
        for (int i = 0; i < n; i++)
        {
            begin[i] = BitConverter.ToUInt32(b, e0 + 12 * i); end[i] = BitConverter.ToUInt32(b, e0 + 12 * i + 4); unwind[i] = BitConverter.ToUInt32(b, e0 + 12 * i + 8);
        }
        var primary = new uint[n];   // .pdata is sorted by BeginAddress (the binary searches rely on it)
        for (int i = 0; i < n; i++)
        {
            uint fn = begin[i], uw = unwind[i];
            for (int depth = 0; depth < 32; depth++)
            {
                if ((uw & 1) != 0) { int idx = Array.BinarySearch(begin, uw & ~1u); if (idx < 0) break; fn = begin[idx]; uw = unwind[idx]; continue; } // an indirect entry
                int u = p.Offset(uw);
                if (u < 0) break;
                int flags = b[u] >> 3;
                if ((flags & 4) == 0) break;   // UNW_FLAG_CHAININFO: this piece belongs to the function in the entry after the codes
                int codes = b[u + 2];
                int q = u + 4 + ((codes + 1) & ~1) * 2;
                fn = BitConverter.ToUInt32(b, q); uw = BitConverter.ToUInt32(b, q + 8);
            }
            primary[i] = fn;
        }
        p.Begin = begin; p.End = end; p.Primary = primary;
        // An encrypted .text (SteamStub) is noise; a decrypted one has int3 padding between functions.
        int t0 = p.Offset(p.TextBegin);
        if (t0 >= 0)
        {
            int cc = 0, len = Math.Min(1 << 20, b.Length - t0);
            for (int i = 0; i < len; i++) if (b[t0 + i] == 0xCC) cc++;
            p.TextReadable = cc > len / 200;
        }
        return p;
    }

    // The function an RVA is in: its primary start, or a leaf's start found from the padding, or 0.
    public uint FunctionOf(uint rva, out bool leaf)
    {
        leaf = false;
        int lo = 0, hi = Begin.Length - 1, at = -1;
        while (lo <= hi) { int mid = (lo + hi) >> 1; if (Begin[mid] <= rva) { at = mid; lo = mid + 1; } else hi = mid - 1; }
        if (at >= 0 && rva < End[at]) return Primary[at];
        if (rva < TextBegin || rva >= TextEnd) return 0;
        leaf = true;
        if (!TextReadable) return rva & ~0xFu;
        uint floor = at >= 0 ? End[at] : TextBegin;
        int o = Offset(rva);
        for (uint r = rva; r > floor; r--)
        {
            int k = o - (int)(rva - r);
            if (file[k - 1] == 0xCC && file[k] != 0xCC) return r;
        }
        return floor;
    }
}

public class FuncProfile
{
    public class Module { public string Name; public ulong Base, Size; }
    public static readonly string[] Opcodes = BuildOpcodes();

    static string[] BuildOpcodes()
    {
        var o = new string[256];
        string list = "00 LocalVariable,01 InstanceVariable,02 DefaultVariable,04 Return,06 Jump,07 JumpIfNot,09 Assert,0B Nothing,0F Let,12 ClassContext,13 MetaCast,14 LetBool,15 EndParmValue,16 EndFunctionParms,17 Self,18 Skip,19 Context,1A Context_FailSilent,1B VirtualFunction,1C FinalFunction,1D IntConst,1E FloatConst,1F StringConst,20 ObjectConst,21 NameConst,22 RotationConst,23 VectorConst,24 ByteConst,25 IntZero,26 IntOne,27 True,28 False,29 TextConst,2A NoObject,2B TransformConst,2C IntConstByte,2D NoInterface,2E DynamicCast,2F StructConst,30 EndStructConst,31 SetArray,32 EndArray,34 UnicodeStringConst,35 Int64Const,36 UInt64Const,38 PrimitiveCast,39 SetSet,3A EndSet,3B SetMap,3C EndMap,3D SetConst,3E EndSetConst,3F MapConst,40 EndMapConst,42 StructMemberContext,43 LetMulticastDelegate,44 LetDelegate,45 LocalVirtualFunction,46 LocalFinalFunction,48 LocalOutVariable,4A DeprecatedOp4A,4B InstanceDelegate,4C PushExecutionFlow,4D PopExecutionFlow,4E ComputedJump,4F PopExecutionFlowIfNot,50 Breakpoint,51 InterfaceContext,52 ObjToInterfaceCast,53 EndOfScript,54 CrossInterfaceCast,55 InterfaceToObjCast,5A WireTracepoint,5B SkipOffsetConst,5C AddMulticastDelegate,5D ClearMulticastDelegate,5E Tracepoint,5F LetObj,60 LetWeakObjPtr,61 BindDelegate,62 RemoveMulticastDelegate,63 CallMulticastDelegate,64 LetValueOnPersistentFrame,65 ArrayConst,66 EndArrayConst,67 SoftObjectConst,68 CallMath,69 SwitchValue,6A InstrumentationEvent,6B ArrayGetByRef";
        foreach (var e in list.Split(',')) { var parts = e.Split(' '); o[Convert.ToInt32(parts[0], 16)] = "EX_" + parts[1]; }
        return o;
    }

    // Names by RVA: hand-kept first, then the runtime sources, best first.
    public Dictionary<uint, string> Names = new Dictionary<uint, string>();
    public void AddName(uint rva, string name, bool replace)
    {
        if (rva == 0 || string.IsNullOrEmpty(name)) return;
        if (replace || !Names.ContainsKey(rva)) Names[rva] = name;
    }

    // Vtables: class -> (super, slots). A function's virtual name is the class highest up that has it at a slot
    // its super class has something else at (the class that introduced or overrode it there).
    public class VTable { public string Class, Super; public uint[] Slots; }
    public void AddVTables(List<VTable> tables)
    {
        var byClass = new Dictionary<string, VTable>();
        foreach (var t in tables) byClass[t.Class] = t;
        var best = new Dictionary<uint, KeyValuePair<int, string>>();   // rva -> (depth, name): the shallowest wins
        foreach (var t in tables)
        {
            VTable sup; byClass.TryGetValue(t.Super ?? "", out sup);
            int depth = 0; for (var c = t; c != null && depth < 64; depth++) { VTable s2; c = byClass.TryGetValue(c.Super ?? "", out s2) ? s2 : null; }
            for (int k = 0; k < t.Slots.Length; k++)
            {
                uint f = t.Slots[k];
                if (f == 0) continue;
                if (sup != null && k < sup.Slots.Length && sup.Slots[k] == f) continue;
                KeyValuePair<int, string> cur;
                if (!best.TryGetValue(f, out cur) || depth < cur.Key) best[f] = new KeyValuePair<int, string>(depth, t.Class + "::vslot" + k);
            }
        }
        foreach (var kv in best) AddName(kv.Key, kv.Value.Value, false);
    }

    public string NameOf(uint rva, bool leaf)
    {
        string n;
        if (Names.TryGetValue(rva, out n)) return n;
        return (leaf ? "leaf_" : "sub_") + rva.ToString("X");
    }

    // Analysis of one thread's samples. Frames: [0] the instruction pointer, [1..] return addresses.
    public class Node { public uint Fn; public int Count; public Dictionary<uint, Node> Kids = new Dictionary<uint, Node>(); }
    public int Samples, Truncated;
    public Dictionary<string, int> LeafModule = new Dictionary<string, int>();
    public Dictionary<uint, int> Self = new Dictionary<uint, int>(), SelfPure = new Dictionary<uint, int>(), Incl = new Dictionary<uint, int>();
    public Dictionary<uint, Dictionary<uint, int>> Callers = new Dictionary<uint, Dictionary<uint, int>>(), Callees = new Dictionary<uint, Dictionary<uint, int>>();
    public Dictionary<uint, Dictionary<string, int>> SelfOut = new Dictionary<uint, Dictionary<string, int>>();   // what a function's self time spent outside the exe
    public HashSet<uint> Leaves = new HashSet<uint>();
    public Node Root = new Node();

    static void Bump<K>(Dictionary<K, int> d, K k) { int v; d.TryGetValue(k, out v); d[k] = v + 1; }
    static void Bump2<K>(Dictionary<uint, Dictionary<K, int>> d, uint a, K b) { Dictionary<K, int> inner; if (!d.TryGetValue(a, out inner)) d[a] = inner = new Dictionary<K, int>(); Bump(inner, b); }

    public void Analyze(PeFunctions pe, List<Module> modules, string exeName, IEnumerable<ulong[]> samples, int maxFrames)
    {
        Module exe = modules.First(m => m.Name.Equals(exeName, StringComparison.OrdinalIgnoreCase));
        foreach (var s in samples)
        {
            Samples++;
            if (s.Length >= maxFrames) Truncated++;
            // Each frame: exe function (or 0) and its module name.
            var fns = new uint[s.Length]; var mods = new string[s.Length];
            for (int i = 0; i < s.Length; i++)
            {
                ulong a = s[i] - (i > 0 ? 1UL : 0UL);
                if (a >= exe.Base && a < exe.Base + exe.Size)
                {
                    bool leaf; fns[i] = pe.FunctionOf((uint)(a - exe.Base), out leaf);
                    if (leaf && fns[i] != 0) Leaves.Add(fns[i]);
                    mods[i] = exe.Name;
                }
                else
                {
                    var m = modules.FirstOrDefault(x => a >= x.Base && a < x.Base + x.Size);
                    mods[i] = m != null ? m.Name : "?";
                }
            }
            Bump(LeafModule, mods[0]);
            if (fns[0] != 0) Bump(SelfPure, fns[0]);
            int firstExe = Array.FindIndex(fns, f => f != 0);
            if (firstExe >= 0)
            {
                Bump(Self, fns[firstExe]);
                if (firstExe > 0) Bump2(SelfOut, fns[firstExe], mods[0]);
            }
            var seen = new HashSet<uint>();
            uint prev = 0;   // the exe function above, walking from the top of the stack down
            for (int i = 0; i < fns.Length; i++)
            {
                uint f = fns[i];
                if (f == 0) continue;
                if (seen.Add(f)) Bump(Incl, f);
                if (prev != 0 && prev != f) { Bump2(Callees, f, prev); Bump2(Callers, prev, f); }
                prev = f;
            }
            // Top-down tree from the outermost exe frame, consecutive repeats folded.
            var node = Root; Root.Count++;
            uint last = 0;
            for (int i = fns.Length - 1; i >= 0; i--)
            {
                uint f = fns[i];
                if (f == 0 || f == last) continue;
                last = f;
                Node kid;
                if (!node.Kids.TryGetValue(f, out kid)) node.Kids[f] = kid = new Node { Fn = f };
                kid.Count++;
                node = kid;
            }
        }
    }

    public string Report(string title, double frameMs, int top, double treeMin)
    {
        var sb = new StringBuilder();
        double n = Math.Max(1, Samples);
        Func<int, string> ms = c => string.Format("{0,6:N1}% {1,6:N3} ms", 100.0 * c / n, frameMs * c / n);
        sb.AppendLine(string.Format("== {0}: {1} samples ({2} reached the walk's depth limit), {3:N3} ms a frame", title, Samples, Truncated, frameMs));
        sb.AppendLine("where the instruction was (module):");
        foreach (var kv in LeafModule.OrderByDescending(k => k.Value).Take(12)) sb.AppendLine(string.Format("  {0}  {1}", ms(kv.Value), kv.Key));
        sb.AppendLine(string.Format("top {0} exe functions by self time (with what they called outside the exe; 'pure' is the instruction in the function itself):", top));
        foreach (var kv in Self.OrderByDescending(k => k.Value).Take(top))
        {
            int pure; SelfPure.TryGetValue(kv.Key, out pure);
            string outside = "";
            Dictionary<string, int> o;
            if (SelfOut.TryGetValue(kv.Key, out o)) outside = " [outside: " + string.Join(", ", o.OrderByDescending(x => x.Value).Take(3).Select(x => x.Key + " " + (100.0 * x.Value / n).ToString("N1") + "%")) + "]";
            sb.AppendLine(string.Format("  {0}  pure {1,5:N1}%  {2,-9} {3}{4}", ms(kv.Value), 100.0 * pure / n, kv.Key.ToString("X"), NameOf(kv.Key, Leaves.Contains(kv.Key)), outside));
        }
        sb.AppendLine(string.Format("top {0} exe functions by inclusive time (on the stack), with their top callers and callees:", top));
        foreach (var kv in Incl.OrderByDescending(k => k.Value).Take(top))
        {
            sb.AppendLine(string.Format("  {0}  {1,-9} {2}", ms(kv.Value), kv.Key.ToString("X"), NameOf(kv.Key, Leaves.Contains(kv.Key))));
            Dictionary<uint, int> c;
            if (Callers.TryGetValue(kv.Key, out c)) sb.AppendLine("      called by: " + string.Join("; ", c.OrderByDescending(x => x.Value).Take(3).Select(x => NameOf(x.Key, Leaves.Contains(x.Key)) + " " + (100.0 * x.Value / n).ToString("N1") + "%")));
            if (Callees.TryGetValue(kv.Key, out c)) sb.AppendLine("      calls:     " + string.Join("; ", c.OrderByDescending(x => x.Value).Take(4).Select(x => NameOf(x.Key, Leaves.Contains(x.Key)) + " " + (100.0 * x.Value / n).ToString("N1") + "%")));
        }
        sb.AppendLine(string.Format("call tree (outermost exe frame down; nodes under {0:N1}% left out, single-child chains folded with ' > '):", treeMin));
        WriteTree(sb, Root, 0, n, frameMs, treeMin, 0);
        return sb.ToString();
    }

    void WriteTree(StringBuilder sb, Node node, int indent, double n, double frameMs, double min, int depth)
    {
        if (depth > 60) return;
        foreach (var kid in node.Kids.Values.OrderByDescending(k => k.Count))
        {
            if (100.0 * kid.Count / n < min) break;
            // Fold a chain of nodes that keep (nearly) all of their parent's samples.
            var names = new List<string> { NameOf(kid.Fn, Leaves.Contains(kid.Fn)) };
            var cur = kid;
            while (cur.Kids.Count > 0)
            {
                var next = cur.Kids.Values.OrderByDescending(k => k.Count).First();
                if (next.Count < cur.Count * 0.97 || names.Count > 12) break;
                names.Add(NameOf(next.Fn, Leaves.Contains(next.Fn)));
                cur = next;
            }
            sb.AppendLine(string.Format("{0}{1,5:N1}% {2:N3} ms  {3}", new string(' ', 2 + indent * 2), 100.0 * kid.Count / n, frameMs * kid.Count / n, string.Join(" > ", names)));
            WriteTree(sb, cur, indent + 1, n, frameMs, min, depth + 1);
        }
    }
}
