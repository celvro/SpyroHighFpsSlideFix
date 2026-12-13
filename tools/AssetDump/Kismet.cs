using System.Globalization;
using System.Text;

namespace AssetDump;

// One disassembled Kismet expression: its text (as --code prints it) plus enough structure for the
// scanners (Scanner.cs) to follow data flow without re-parsing text.
sealed class Node
{
    public string Kind = "";        // local, inst, default, outlocal, member, call, let, jump, jumpifnot, push, pop, popifnot,
                                    // computed, return, int, float, vector, rotator, bool, name, str, obj, null, struct,
                                    // structmember, cast, end, other
    public string Name = "";        // variable, function or struct name
    public string Text = "";
    public Node? Target;            // call/member context object (EX_Context), or null for self
    public List<Node> Args = new();
    public double[] Nums = Array.Empty<double>(); // literal value(s)
    public uint Offset;             // jump target (jump, jumpifnot, push)

    public override string ToString() => Text;

    public static Node Of(string kind, string text, string name = "") => new() { Kind = kind, Text = text, Name = name };
}

// Disassembles UE 4.19 Blueprint (Kismet) bytecode as serialized in cooked packages.
// Jump targets in the bytecode are in-memory offsets, where object pointers are 8 bytes and
// FScriptNames are 12 bytes (vs 4 and 8 on disk); MemPos tracks that so labels line up.
sealed class Kismet
{
    readonly Package _pkg;
    readonly Reader _r;
    readonly int _end;
    int _memDelta;

    public Kismet(Package pkg, Reader r, int end) { _pkg = pkg; _r = r; _end = end; }

    int MemPos => _r.Pos + _memDelta;

    public sealed record Statement(int Offset, Node Expr);

    public sealed class Function
    {
        public string Name = "", Super = "";
        public int DiskSize, MemSize;
        public List<Statement> Statements = new();
        public string? Error;
        public string? SizeWarning;
    }

    public static Function Parse(Package pkg, Package.Export e)
    {
        int start = (int)e.SerialOffset, end = (int)(e.SerialOffset + e.SerialSize);
        var r = new Reader(pkg.Data, pkg, start);
        new PropertyDumper(pkg, r, new StringBuilder()).ReadProperties(0, end);
        r.I32(); // UField::Next
        var fn = new Function { Name = e.ObjectName, Super = pkg.ResolveIndex(r.I32()) };
        r.Skip(r.I32() * 4); // Children (array of package indices)
        fn.MemSize = r.I32();
        fn.DiskSize = r.I32();

        var k = new Kismet(pkg, r, r.Pos + fn.DiskSize);
        int scriptStart = r.Pos;
        while (r.Pos < k._end)
        {
            int mem = k.MemPos - scriptStart;
            try
            {
                fn.Statements.Add(new Statement(mem, k.Expr()));
            }
            catch (Exception ex)
            {
                fn.Error = $"{mem}: {ex.Message}";
                break;
            }
        }
        int finalMem = k.MemPos - scriptStart;
        if (fn.Error == null && finalMem != fn.MemSize) fn.SizeWarning = $"computed memory size {finalMem} != {fn.MemSize}; labels may be off";
        return fn;
    }

    public static void DumpFunction(Package pkg, Package.Export e, StringBuilder sb)
    {
        var fn = Parse(pkg, e);
        sb.AppendLine();
        sb.AppendLine($"## {pkg.ClassOf(e)} {e.ObjectName}" + (fn.Super != "null" ? $" : {fn.Super}" : "") + $"  (script {fn.DiskSize} bytes on disk, {fn.MemSize} in memory)");
        foreach (var s in fn.Statements) sb.AppendLine($"  {s.Offset,6}: {s.Expr.Text}");
        if (fn.Error != null)
        {
            int colon = fn.Error.IndexOf(':');
            sb.AppendLine($"  {fn.Error[..colon],6}: <disassembly error:{fn.Error[(colon + 1)..]}>");
        }
        if (fn.SizeWarning != null) sb.AppendLine($"  (warning: {fn.SizeWarning})");
    }

    static string F(float v) => v.ToString("R", CultureInfo.InvariantCulture);

    string Obj() { _memDelta += 4; return _pkg.ResolveIndex(_r.I32()); }
    string Name() { _memDelta += 4; return _r.FName(); }

    List<Node> Params()
    {
        var args = new List<Node>();
        while (true)
        {
            if (Peek() == 0x16) { _r.U8(); break; }
            args.Add(Expr());
        }
        return args;
    }

    List<Node> Until(byte terminator)
    {
        var items = new List<Node>();
        while (Peek() != terminator) items.Add(Expr());
        _r.U8();
        return items;
    }

    static string Join(List<Node> nodes) => string.Join(", ", nodes.Select(n => n.Text));

    byte Peek()
    {
        int saved = _r.Pos;
        byte b = _r.U8();
        _r.Pos = saved;
        return b;
    }

    string AnsiString()
    {
        var sb = new StringBuilder();
        for (byte c; (c = _r.U8()) != 0;) sb.Append((char)c);
        return sb.ToString();
    }

    string UnicodeString()
    {
        var sb = new StringBuilder();
        for (ushort c; (c = _r.U16()) != 0;) sb.Append((char)c);
        return sb.ToString();
    }

    Node Context(string arrow)
    {
        Node target = Expr();
        _r.U32(); // skip offset
        Obj();    // r-value property
        Node inner = Expr();
        var n = new Node { Text = $"{target.Text}{arrow}{inner.Text}", Target = target };
        if (inner.Kind == "call") { n.Kind = "call"; n.Name = inner.Name; n.Args = inner.Args; }
        else if (inner.Kind is "inst" or "local" or "default") { n.Kind = "member"; n.Name = inner.Name; }
        else { n.Kind = "other"; n.Args.Add(inner); }
        return n;
    }

    static Node Call(string name, List<Node> args) => new() { Kind = "call", Name = name, Args = args, Text = $"{name}({Join(args)})" };
    static Node Lit(string kind, string text, params double[] nums) => new() { Kind = kind, Text = text, Nums = nums };
    static Node Wrap(string kind, string text, params Node[] kids) => new() { Kind = kind, Text = text, Args = kids.ToList() };
    static Node Let(Node dest, Node value) => Wrap("let", $"{dest.Text} = {value.Text}", dest, value);
    Node Jump(string kind, uint target, string text, params Node[] kids) { var n = Wrap(kind, text, kids); n.Offset = target; return n; }

    public Node Expr()
    {
        byte op = _r.U8();
        switch (op)
        {
            case 0x00: { string v = Obj(); return Node.Of("local", v, v); }          // EX_LocalVariable
            case 0x01: { string v = Obj(); return Node.Of("inst", $"this.{v}", v); } // EX_InstanceVariable
            case 0x02: { string v = Obj(); return Node.Of("default", $"default.{v}", v); }
            case 0x04: { var e = Expr(); return Wrap("return", $"return {e.Text}", e); } // EX_Return
            case 0x06: { uint t = _r.U32(); return Jump("jump", t, $"goto {t}"); }       // EX_Jump
            case 0x07: { uint t = _r.U32(); var c = Expr(); return Jump("jumpifnot", t, $"if not ({c.Text}) goto {t}", c); } // EX_JumpIfNot
            case 0x09: { _r.U16(); _r.U8(); var e = Expr(); return Wrap("other", $"assert({e.Text})", e); }
            case 0x0B: return Node.Of("nop", "nop");                                  // EX_Nothing
            case 0x0F: { Obj(); var v = Expr(); return Let(v, Expr()); }              // EX_Let
            case 0x12: return Context(" ::");                                         // EX_ClassContext
            case 0x13: { string c = Obj(); var e = Expr(); return Wrap("cast", $"MetaCast<{c}>({e.Text})", e); }
            case 0x14: { var v = Expr(); return Let(v, Expr()); }                     // EX_LetBool
            case 0x15: return Node.Of("other", "<EndParmValue>");
            case 0x16: return Node.Of("other", "<EndFunctionParms>");
            case 0x17: return Node.Of("self", "this");
            case 0x18: { _r.U32(); var e = Expr(); return Wrap("other", $"skip({e.Text})", e); }
            case 0x19: return Context(".");                                           // EX_Context
            case 0x1A: return Context("?.");                                          // EX_Context_FailSilent
            case 0x1B: { string n = Name(); return Call(n, Params()); }               // EX_VirtualFunction
            case 0x1C: { string f = Obj(); return Call(f, Params()); }                // EX_FinalFunction
            case 0x1D: { int v = _r.I32(); return Lit("int", v.ToString(), v); }
            case 0x1E: { float v = _r.F32(); return Lit("float", F(v), v); }
            case 0x1F: { string s = AnsiString(); return Node.Of("str", $"\"{s}\"", s); }
            case 0x20: { string o = Obj(); return Node.Of("obj", $"obj:{o}", o); }
            case 0x21: { string n = Name(); return Node.Of("name", $"name:{n}", n); }
            case 0x22: { float p = _r.F32(), y = _r.F32(), r = _r.F32(); return Lit("rotator", $"Rotator(P={F(p)}, Y={F(y)}, R={F(r)})", p, y, r); }
            case 0x23: { float x = _r.F32(), y = _r.F32(), z = _r.F32(); return Lit("vector", $"Vector({F(x)}, {F(y)}, {F(z)})", x, y, z); }
            case 0x24: { byte v = _r.U8(); return Lit("int", v.ToString(), v); }
            case 0x25: return Lit("int", "0", 0);
            case 0x26: return Lit("int", "1", 1);
            case 0x27: return Lit("bool", "true", 1);
            case 0x28: return Lit("bool", "false", 0);
            case 0x29: return Node.Of("str", TextConst());
            case 0x2A: return Node.Of("null", "null");
            case 0x2B: { _r.Skip(40); return Node.Of("other", "Transform(...)"); }
            case 0x2C: { byte v = _r.U8(); return Lit("int", v.ToString(), v); }
            case 0x2D: return Node.Of("null", "null-interface");
            case 0x2E: { string c = Obj(); var e = Expr(); return Wrap("cast", $"Cast<{c}>({e.Text})", e); }
            case 0x2F: { string s = Obj(); _r.I32(); var items = Until(0x30); var n = Wrap("struct", $"{s}{{{Join(items)}}}", items.ToArray()); n.Name = s; return n; } // EX_StructConst
            case 0x31: { var a = Expr(); var items = Until(0x32); return Wrap("other", $"{a.Text} = [{Join(items)}]", items.Prepend(a).ToArray()); } // EX_SetArray
            case 0x34: { string s = UnicodeString(); return Node.Of("str", $"\"{s}\"", s); }
            case 0x35: { long v = _r.I64(); return Lit("int", v.ToString(), v); }
            case 0x36: { ulong v = _r.U64(); return Lit("int", v.ToString(), v); }
            case 0x38: { byte t = _r.U8(); var e = Expr(); return Wrap("cast", $"PrimitiveCast{t}({e.Text})", e); }
            case 0x39: { var a = Expr(); _r.I32(); var items = Until(0x3A); return Wrap("other", $"{a.Text} = set{{{Join(items)}}}", items.Prepend(a).ToArray()); }
            case 0x3B: { var a = Expr(); _r.I32(); var items = Until(0x3C); return Wrap("other", $"{a.Text} = map{{{Join(items)}}}", items.Prepend(a).ToArray()); }
            case 0x3D: { Obj(); _r.I32(); var items = Until(0x3E); return Wrap("other", $"set{{{Join(items)}}}", items.ToArray()); }
            case 0x3F: { Obj(); Obj(); _r.I32(); var items = Until(0x40); return Wrap("other", $"map{{{Join(items)}}}", items.ToArray()); }
            case 0x42: { string p = Obj(); var e = Expr(); var n = Wrap("structmember", $"{e.Text}.{p}", e); n.Name = p; return n; } // EX_StructMemberContext
            case 0x43: case 0x44: case 0x5F: case 0x60:
                { var v = Expr(); return Let(v, Expr()); }
            case 0x45: { string n = Name(); return Call(n, Params()); }               // EX_LocalVirtualFunction
            case 0x46: { string f = Obj(); return Call(f, Params()); }                // EX_LocalFinalFunction
            case 0x48: { string v = Obj(); return Node.Of("outlocal", $"out {v}", v); } // EX_LocalOutVariable
            case 0x4A: return Node.Of("other", "<DeprecatedOp4A>");
            case 0x4B: { string n = Name(); return Node.Of("other", $"delegate:{n}", n); } // EX_InstanceDelegate
            case 0x4C: { uint t = _r.U32(); return Jump("push", t, $"push_flow {t}"); }
            case 0x4D: return Node.Of("pop", "pop_flow");
            case 0x4E: { var e = Expr(); return Wrap("computed", $"goto_computed({e.Text})", e); }
            case 0x4F: { var e = Expr(); return Wrap("popifnot", $"pop_flow_if_not({e.Text})", e); }
            case 0x50: return Node.Of("other", "breakpoint");
            case 0x51: { var e = Expr(); return Wrap("cast", $"Interface({e.Text})", e); }
            case 0x52: case 0x54: case 0x55: { string c = Obj(); var e = Expr(); return Wrap("cast", $"InterfaceCast<{c}>({e.Text})", e); }
            case 0x53: return Node.Of("end", "end_of_script");
            case 0x5A: return Node.Of("other", "wire_tracepoint");
            case 0x5B: return Node.Of("other", $"skip_offset:{_r.U32()}");
            case 0x5C: { var d = Expr(); var e = Expr(); return Wrap("other", $"{d.Text} += {e.Text}", d, e); }
            case 0x5D: { var e = Expr(); return Wrap("other", $"{e.Text}.Clear()", e); }
            case 0x5E: return Node.Of("other", "tracepoint");
            case 0x61: { string n = Name(); var d = Expr(); var e = Expr(); return Wrap("other", $"{d.Text}.Bind({e.Text}, {n})", d, e); }
            case 0x62: { var d = Expr(); var e = Expr(); return Wrap("other", $"{d.Text} -= {e.Text}", d, e); }
            case 0x63: { string f = Obj(); var a = Params(); var n = Call(f, a); n.Text = $"broadcast {n.Text}"; return n; }
            case 0x64: { string p = Obj(); var e = Expr(); return Let(Node.Of("local", $"frame.{p}", p), e); }
            case 0x65: { Obj(); _r.I32(); var items = Until(0x66); return Wrap("other", $"[{Join(items)}]", items.ToArray()); }
            case 0x67: { var e = Expr(); return Wrap("other", $"soft:{e.Text}", e); }
            case 0x68: { string f = Obj(); return Call(f, Params()); }                // EX_CallMath
            case 0x69: return SwitchValue();
            case 0x6A: { byte t = _r.U8(); if (t == 4) Name(); return Node.Of("other", $"instrumentation{t}"); }
            case 0x6B: { var a = Expr(); var i = Expr(); return Wrap("other", $"{a.Text}[{i.Text}]", a, i); }
            default: throw new InvalidDataException($"Unknown opcode 0x{op:X2} at {_r.Pos - 1}");
        }
    }

    string TextConst()
    {
        byte type = _r.U8();
        switch (type)
        {
            case 0: return "text:\"\"";
            case 1: { string s = Expr().Text; Expr(); Expr(); return $"text:{s}"; }
            case 2: case 3: return $"text:{Expr().Text}";
            case 4: { Obj(); Expr(); return $"stringtable:{Expr().Text}"; }
            default: throw new InvalidDataException($"Unknown text literal type {type}");
        }
    }

    Node SwitchValue()
    {
        ushort cases = _r.U16();
        _r.U32(); // end offset
        var kids = new List<Node>();
        var idx = Expr();
        kids.Add(idx);
        var sb = new StringBuilder($"switch({idx.Text}) {{ ");
        for (int i = 0; i < cases; i++)
        {
            var value = Expr();
            _r.U32(); // next case offset
            var result = Expr();
            kids.Add(result);
            sb.Append($"{value.Text}: {result.Text}; ");
        }
        var def = Expr();
        kids.Add(def);
        sb.Append($"default: {def.Text} }}");
        return Wrap("other", sb.ToString(), kids.ToArray());
    }
}
