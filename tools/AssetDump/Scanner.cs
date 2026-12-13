using System.Collections.Concurrent;
using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace AssetDump;

// Static scanners for framerate-dependent Blueprint content (docs/scanners.md).
//
//   steps  - code that runs once per tick (ReceiveTick, timeline updates, anim updates, axis events, and
//            everything they call in the same Blueprint) and adds, rotates, counts or smooths by an amount
//            with no delta seconds in it: a fixed step per frame.
//   events - things that happen on one tick and so depend on where frames land: anim notifies in the first
//            frame after a montage starts blending out or in sub-frame notify windows, particle effects
//            respawned every tick, spawn-per-distance emitters, and Delays/timers shorter than a frame.
//
// Each finding is a TSV row; tools/Scan-TickSteps.ps1 and tools/Scan-TickEvents.ps1 rank and report them.
sealed class Scanner
{
    public sealed record Finding(string Scanner, double Score, string Kind, string Group, string Asset, string Class,
        string Function, int Offset, string Entry, string Evidence);

    const double Frame30 = 1.0 / 30;

    readonly ConcurrentBag<Finding> _findings = new();
    readonly ConcurrentDictionary<string, string> _crossCalls = new(); // function name -> first caller ("Class.Function")
    readonly bool _steps, _events;

    Scanner(bool steps, bool events) { _steps = steps; _events = events; }

    // ---- entry point -------------------------------------------------------------------------------------

    public static int Run(string mode, string? outPath, List<string> roots, string? only)
    {
        var s = new Scanner(mode is "steps" or "all", mode is "events" or "all");
        var files = roots.SelectMany(r => File.Exists(r) ? new[] { r } :
            Directory.EnumerateFiles(r, "*.*", SearchOption.AllDirectories)
                .Where(f => f.EndsWith(".uasset", StringComparison.OrdinalIgnoreCase) || f.EndsWith(".umap", StringComparison.OrdinalIgnoreCase)))
            .Where(f => only == null || f.Contains(only, StringComparison.OrdinalIgnoreCase))
            .ToList();
        int errors = 0, blueprints = 0, anims = 0, particles = 0;
        var defines = new ConcurrentDictionary<string, ConcurrentBag<string>>(); // BP function name -> files defining it

        Parallel.ForEach(files, file =>
        {
            try
            {
                var head = Package.Load(file, headerOnly: true);
                var classes = head.Exports.Select(head.ClassOf).ToHashSet();
                bool bp = classes.Contains("Function");
                bool anim = s._events && (classes.Contains("AnimMontage") || classes.Contains("AnimSequence"));
                bool fx = s._events && classes.Contains("ParticleSystem");
                if (!bp && !anim && !fx) return;
                var pkg = Package.Load(file);
                var ctx = new AssetInfo(file, pkg);
                if (bp)
                {
                    Interlocked.Increment(ref blueprints);
                    foreach (var e in pkg.Exports)
                        if (pkg.ClassOf(e) == "Function") defines.GetOrAdd(e.ObjectName, _ => new()).Add(file);
                    new BlueprintScan(s, ctx, pkg).Run(null);
                }
                if (anim) { Interlocked.Increment(ref anims); s.ScanAnims(ctx, pkg); }
                if (fx) { Interlocked.Increment(ref particles); s.ScanParticles(ctx, pkg); }
            }
            catch (Exception ex)
            {
                Interlocked.Increment(ref errors);
                Console.Error.WriteLine($"{file}: {ex.Message}");
            }
        });

        // Pass 2: Blueprint functions that some tick calls on another actor (the roof laser calls each target's
        // OnReceiveLaserTowerDamage every tick it hits) run once per tick too, so scan them as tick entries.
        if (s._steps)
        {
            var second = s._crossCalls.Keys.Where(n => defines.ContainsKey(n) && !CrossCallStop.IsMatch(n)).ToHashSet();
            var byFile = second.SelectMany(n => defines[n].Distinct().Select(f => (f, n))).GroupBy(p => p.f);
            Parallel.ForEach(byFile, g =>
            {
                try
                {
                    var pkg = Package.Load(g.Key);
                    new BlueprintScan(s, new AssetInfo(g.Key, pkg), pkg).Run(g.Select(p => p.n).ToHashSet());
                }
                catch (Exception ex) { Console.Error.WriteLine($"{g.Key}: {ex.Message}"); }
            });
        }

        // Several entries can reach the same statement: keep the best-scored row per (asset, function, offset, kind).
        var rows = s._findings
            .GroupBy(f => (f.Asset, f.Function, f.Offset, f.Kind))
            .Select(g => g.OrderByDescending(f => f.Score).First())
            .OrderByDescending(f => f.Score).ThenBy(f => f.Asset).ThenBy(f => f.Offset)
            .ToList();
        var sb = new StringBuilder("scanner\tscore\tkind\tgroup\tasset\tclass\tfunction\toffset\tentry\tevidence\n");
        foreach (var f in rows)
            sb.Append(string.Join('\t', f.Scanner, f.Score.ToString("0.0", CultureInfo.InvariantCulture), f.Kind, f.Group, f.Asset,
                f.Class, f.Function, f.Offset, Clean(f.Entry), Clean(f.Evidence))).Append('\n');
        if (outPath != null) File.WriteAllText(outPath, sb.ToString());
        else Console.Out.Write(sb.ToString());
        (outPath != null ? Console.Out : Console.Error).WriteLine($"scanned {files.Count} files: {blueprints} with Blueprint code, {anims} with animations, {particles} particle systems; {rows.Count} findings, {errors} unreadable");
        return 0;
    }

    static string Clean(string s)
    {
        s = s.Replace('\t', ' ').Replace('\n', ' ').Replace('\r', ' ');
        return s.Length > 400 ? s[..400] + "..." : s;
    }

    static readonly Regex CrossCallStop = new(@"^(Receive|K2_|BP_|Get|Set|Is|Can|Has|Break|Make|Conv_|Print|Add|Remove|Clear|Find|Play|Stop|Update|Tick|Init|Reset|Destroy|Spawn|Activate|Deactivate|Enable|Disable|Show|Hide|On(Begin|End)Overlap|UserConstructionScript|ExecuteUbergraph)", RegexOptions.Compiled);

    // ---- asset info ----------------------------------------------------------------------------------------

    sealed class AssetInfo
    {
        public string Path = "", Group = "", Class = "";
        public double Visibility = 1;

        public AssetInfo(string file, Package pkg)
        {
            string f = file.Replace('\\', '/');
            var m = Regex.Match(f, @"/Plugins/((?:[^/]+/)*?)([^/]+)/Content/(.*)\.(uasset|umap)$", RegexOptions.IgnoreCase);
            string[] groups;
            if (m.Success)
            {
                Path = $"/{m.Groups[2].Value}/{m.Groups[3].Value}";
                groups = (m.Groups[1].Value + m.Groups[2].Value).Split('/', StringSplitOptions.RemoveEmptyEntries);
            }
            else
            {
                var g = Regex.Match(f, @"/Content/(.*)\.(uasset|umap)$", RegexOptions.IgnoreCase);
                Path = g.Success ? "/Game/" + g.Groups[1].Value : f;
                groups = new[] { "Game" };
            }
            // Group: the plugin folder (Levels, GameplayCommon, ...), and for characters their kind (Characters/Enemy).
            Group = groups[0] == "Characters" && groups.Length > 1 ? $"Characters/{groups[1]}" : groups[0];
            Visibility = Group switch
            {
                "Characters/Player" => 1.5,
                "Levels" => 1.3,
                "Characters/Enemy" or "Characters/Boss" => 1.3,
                "Characters/Fodder" or "Characters/Npc" => 1.2,
                "GameplayCommon" or "CharacterCommon" => 1.2,
                "Shared_Spyro" or "Global_Spyro" or "Phasmid" => 1.1,
                "Characters/Ambient" or "VFX_Spryo" or "Characters/Templates" => 1.0,
                "UserInterface" => 0.5,
                _ => 0.8,
            };
            Class = pkg.Exports.Where(e => pkg.ClassOf(e).EndsWith("GeneratedClass")).Select(e => e.ObjectName).FirstOrDefault()
                ?? System.IO.Path.GetFileNameWithoutExtension(file);
        }
    }

    void Add(string scanner, double baseScore, string kind, AssetInfo a, string function, int offset, string entry, string evidence, double factor = 1)
        => _findings.Add(new Finding(scanner, Math.Round(baseScore * a.Visibility * factor, 1), kind, a.Group, a.Path, a.Class, function, offset, entry, evidence));

    // ---- Blueprint code ------------------------------------------------------------------------------------

    sealed class BlueprintScan
    {
        readonly Scanner _s;
        readonly AssetInfo _a;
        readonly Dictionary<string, Kismet.Function> _fns = new();
        readonly Dictionary<string, Dictionary<string, List<(int off, Node val)>>> _defs = new();
        readonly Dictionary<string, Dictionary<int, int>> _index = new();
        readonly HashSet<string> _dtInstVars = new();
        readonly HashSet<string> _visited = new();
        readonly Dictionary<(string, string, int), int> _power = new();
        string? _uber;

        // What one entry reached: every statement with the function it is in and the call chain to it.
        readonly List<(Kismet.Function fn, Kismet.Statement st, string chain)> _reached = new();

        public BlueprintScan(Scanner s, AssetInfo a, Package pkg)
        {
            _s = s; _a = a;
            foreach (var e in pkg.Exports)
            {
                if (pkg.ClassOf(e) != "Function") continue;
                Kismet.Function fn;
                try { fn = Kismet.Parse(pkg, e); } catch { continue; }
                if (fn.Statements.Count == 0) continue;
                _fns[fn.Name] = fn;
                if (fn.Name.StartsWith("ExecuteUbergraph_")) _uber = fn.Name;
            }
            foreach (var fn in _fns.Values)
            {
                var defs = new Dictionary<string, List<(int, Node)>>();
                var idx = new Dictionary<int, int>();
                for (int i = 0; i < fn.Statements.Count; i++)
                {
                    idx[fn.Statements[i].Offset] = i;
                    CollectDefs(fn.Statements[i].Expr, fn.Statements[i].Offset, defs);
                }
                _defs[fn.Name] = defs;
                _index[fn.Name] = idx;
            }
            // Instance variables that hold a copy of the tick's delta (the barrel's DeltaT, the laser's DeltaSeconds).
            foreach (var fn in _fns.Values)
                foreach (var st in fn.Statements)
                    if (st.Expr.Kind == "let" && st.Expr.Args[0].Kind == "inst" && st.Expr.Args[1].Kind is "local" && IsDtName(st.Expr.Args[1].Name))
                        _dtInstVars.Add(st.Expr.Args[0].Name);
        }

        static void CollectDefs(Node n, int off, Dictionary<string, List<(int, Node)>> defs)
        {
            if (n.Kind == "let" && n.Args[0].Kind is "local" or "outlocal")
                Def(defs, n.Args[0].Name, off, n.Args[1]);
            if (n.Kind == "call")
            {
                // Out-params are locals named CallFunc_<Function>_<Param>; they are defined by the call itself.
                string prefix = $"CallFunc_{n.Name}_";
                foreach (var arg in n.Args)
                    if (arg.Kind == "local" && arg.Name.StartsWith(prefix, StringComparison.Ordinal)) Def(defs, arg.Name, off, n);
            }
            if (n.Target != null) CollectDefs(n.Target, off, defs);
            foreach (var k in n.Args) CollectDefs(k, off, defs);
        }

        static void Def(Dictionary<string, List<(int, Node)>> defs, string name, int off, Node value)
        {
            if (!defs.TryGetValue(name, out var list)) defs[name] = list = new();
            list.Add((off, value));
        }

        // The definitions of a local that reach a use at offset `at`: the nearest one before it. Event graph
        // temporaries are reused by every event, so taking them all would mix unrelated code. With none before
        // (a value carried around a loop), all of them.
        List<(int off, Node val)> DefsAt(Kismet.Function fn, string name, int at, out int key)
        {
            key = -1;
            if (!_defs[fn.Name].TryGetValue(name, out var list)) return new();
            int best = -1;
            foreach (var d in list) if (d.off < at && d.off > best) best = d.off;
            if (best < 0) return list;
            key = best;
            return list.Where(d => d.off == best).ToList();
        }

        static readonly Regex TickEntry = new(@"^(ReceiveTick|Tick|BlueprintUpdateAnimation|InpAxisEvt_.*|InpAxisKeyEvt_.*|.*__UpdateFunc)$", RegexOptions.Compiled);

        public void Run(HashSet<string>? crossEntries)
        {
            foreach (var fn in _fns.Values)
            {
                bool tick = crossEntries == null ? TickEntry.IsMatch(fn.Name) : crossEntries.Contains(fn.Name);
                if (tick && _s._steps | _s._events)
                {
                    _visited.Clear();
                    _reached.Clear();
                    string entry = crossEntries == null ? fn.Name : $"{fn.Name} (called per tick by {_s._crossCalls.GetValueOrDefault(fn.Name)})";
                    Visit(fn.Name, null, entry);
                    // A handler another actor hits every tick (OnReceiveLaserTowerDamage) counts per call: as strong as a tick.
                    bool hitEntry = crossEntries != null && HitName.IsMatch(fn.Name);
                    double factor = fn.Name == "BlueprintUpdateAnimation" ? 0.8 : crossEntries != null && !hitEntry ? 0.8 : 1;
                    CheckReached(factor, crossEntries == null, hitEntry);
                }
            }
            if (_s._events && crossEntries == null) CheckTimers();
        }

        void Visit(string name, int? start, string chain)
        {
            if (!_fns.TryGetValue(name, out var fn) || !_visited.Add($"{name}@{start}") || _visited.Count > 400) return;
            IEnumerable<Kismet.Statement> body;
            if (start == null)
            {
                body = fn.Statements;
                // An event stub: "ExecuteUbergraph_X(N)" runs the event graph from offset N.
                foreach (var st in fn.Statements)
                    if (_uber != null && name != _uber && st.Expr.Kind == "call" && st.Expr.Name == _uber && st.Expr.Args.Count == 1 && st.Expr.Args[0].Kind == "int")
                        Visit(_uber, (int)st.Expr.Args[0].Nums[0], chain);
            }
            else body = Reach(fn, start.Value);

            foreach (var st in body)
            {
                if (st.Expr.Kind == "call" && st.Expr.Name == _uber) continue;
                _reached.Add((fn, st, chain));
                foreach (var call in Calls(st.Expr))
                {
                    bool self = call.Target == null || call.Target.Kind == "self";
                    if (self && call.Name != name && _fns.ContainsKey(call.Name) && call.Name != _uber)
                        Visit(call.Name, null, $"{chain} > {call.Name}");
                }
            }
        }

        IEnumerable<Kismet.Statement> Reach(Kismet.Function fn, int start)
        {
            var idx = _index[fn.Name];
            if (!idx.TryGetValue(start, out int first)) yield break;
            var seen = new HashSet<int>();
            var todo = new Stack<int>();
            todo.Push(first);
            while (todo.Count > 0)
            {
                int i = todo.Pop();
                if (i < 0 || i >= fn.Statements.Count || !seen.Add(i)) continue;
                var st = fn.Statements[i];
                yield return st;
                var e = st.Expr;
                switch (e.Kind)
                {
                    case "jump": if (idx.TryGetValue((int)e.Offset, out int t)) todo.Push(t); break;
                    case "jumpifnot": case "push":
                        if (idx.TryGetValue((int)e.Offset, out int t2)) todo.Push(t2);
                        todo.Push(i + 1); break;
                    case "pop": case "return": case "end": case "computed": break;
                    default: todo.Push(i + 1); break;
                }
            }
        }

        static IEnumerable<Node> Calls(Node n)
        {
            if (n.Kind == "call") yield return n;
            if (n.Target != null) foreach (var c in Calls(n.Target)) yield return c;
            foreach (var k in n.Args) foreach (var c in Calls(k)) yield return c;
        }

        // ---- data flow: does a value carry delta seconds? -------------------------------------------------

        static readonly Regex DtName = new(@"(?i)(delta ?(sec|time)|^delta_?t\d*$|^dt\d*$|_dt$|frame ?time|^K2Node_Event_DeltaSeconds)", RegexOptions.Compiled);
        static bool IsDtName(string name) => DtName.IsMatch(name);

        // The power of delta seconds in a value: 1 for dt * rate (a proper per-tick amount), 0 for a constant or
        // a state variable (even one integrated with dt, like the sand block's Speed), 2 for dt * dt.
        int Power(Kismet.Function fn, Node n, int at, int depth = 0)
        {
            if (depth > 12) return 0;
            switch (n.Kind)
            {
                case "local": case "outlocal":
                    if (IsDtName(n.Name)) return 1;
                    var defs = DefsAt(fn, n.Name, at, out int defKey);
                    var key = (fn.Name, n.Name, defKey);
                    if (_power.TryGetValue(key, out int known)) return known;
                    _power[key] = 0; // in progress: a cycle counts as no dt
                    int best = 0;
                    if (defs.Count > 0)
                    {
                        best = int.MinValue;
                        foreach (var d in defs) best = Math.Max(best, Power(fn, d.val, d.off, depth + 1));
                    }
                    _power[key] = best;
                    return best;
                case "inst": case "default": case "member":
                    return IsDtName(n.Name) || n.Kind == "inst" && _dtInstVars.Contains(n.Name) ? 1 : 0;
                case "call":
                    if (Regex.IsMatch(n.Name, "^(K2_)?Get(World)?DeltaSeconds$|^GetDeltaTime$")) return 1;
                    if (n.Name.Contains("InterpTo")) return 0; // the result is a state, not a step
                    if (n.Name.StartsWith("Multiply_") && n.Args.Count == 2) return Math.Clamp(Power(fn, n.Args[0], at, depth + 1) + Power(fn, n.Args[1], at, depth + 1), -2, 2);
                    if (n.Name.StartsWith("Divide_") && n.Args.Count == 2) return Math.Clamp(Power(fn, n.Args[0], at, depth + 1) - Power(fn, n.Args[1], at, depth + 1), -2, 2);
                    goto default;
                default:
                    int m = 0;
                    bool any = false;
                    foreach (var k in n.Args) { int p = Power(fn, k, at, depth + 1); m = any ? Math.Max(m, p) : p; any = true; }
                    return m;
            }
        }

        // Follows locals to the expressions that define them (up to `hops` times).
        IEnumerable<Node> Resolve(Kismet.Function fn, Node n, int at, int hops = 3)
        {
            yield return n;
            if (hops > 0 && n.Kind is "local" or "outlocal")
                foreach (var d in DefsAt(fn, n.Name, at, out _)) foreach (var r in Resolve(fn, d.val, d.off, hops - 1)) yield return r;
        }

        // Is pred true anywhere inside n, following locals' definitions? While pred runs, _predAt is the offset
        // its node is evaluated at (for following that node's own locals).
        int _predAt;
        bool Contains(Kismet.Function fn, Node n, int at, Func<Node, bool> pred, int depth = 0, HashSet<string>? seen = null, Func<Node, bool>? prune = null)
        {
            if (depth > 10) return false;
            _predAt = at;
            if (pred(n)) return true;
            if (prune != null && prune(n)) return false;
            seen ??= new();
            if (n.Kind is "local" or "outlocal")
            {
                if (!seen.Add($"{n.Name}@{at}")) return false;
                foreach (var d in DefsAt(fn, n.Name, at, out _)) if (Contains(fn, d.val, d.off, pred, depth + 1, seen, prune)) return true;
                return false;
            }
            foreach (var k in n.Args) if (Contains(fn, k, at, pred, depth + 1, seen, prune)) return true;
            return false;
        }

        bool IsPureDt(Kismet.Function fn, Node n, int at) => Resolve(fn, n, at).Any(r =>
            r.Kind is "local" or "outlocal" or "inst" or "default" or "member" && IsDtName(r.Name)
            || r.Kind == "inst" && _dtInstVars.Contains(r.Name)
            || r.Kind == "call" && Regex.IsMatch(r.Name, "^(K2_)?Get(World)?DeltaSeconds$"));

        // A step a few statements after "this.State = <literal>" usually runs on the tick a state changes, not
        // every tick (Sheila's HitBySheila follows SheilaBuzzJump_State = 2).
        bool OneShot(Kismet.Function fn, int offset)
        {
            if (!_index[fn.Name].TryGetValue(offset, out int i)) return false;
            for (int j = i - 1; j >= Math.Max(0, i - 6); j--)
            {
                var e = fn.Statements[j].Expr;
                if (e.Kind is "jump" or "jumpifnot" or "pop" or "popifnot" or "push") break; // another block
                if (e.Kind == "let" && e.Args[0].Kind == "inst" && e.Args[1].Kind is "int" or "bool") return true;
            }
            return false;
        }

        static bool IsZero(Node n) =>
            n.Kind is "int" or "float" or "vector" or "rotator" && n.Nums.All(v => v == 0)
            || n.Kind == "struct" && n.Args.All(IsZero);

        // A step that is a literal or a plain Blueprint variable (a designer's per-tick constant, like the barrel's
        // RotationAxis or the sand block's Speed) is stronger evidence than one computed from other values.
        double StepScore(Kismet.Function fn, Node step, int at) =>
            Resolve(fn, step, at).Any(r => IsLiteral(r) || r.Kind is "inst" or "default" || r.Kind == "call" && r.Name is "MakeRotator" or "MakeVector" && r.Args.All(a => IsLiteral(a) || a.Kind is "inst" or "default")) ? 10 : 8;

        static bool IsLiteral(Node n) => n.Kind is "int" or "float" or "vector" or "rotator" or "struct";

        static string TargetText(Node? t) => t == null || t.Kind == "self" ? "this" : t.Text;

        // ---- step detectors ------------------------------------------------------------------------------

        static readonly HashSet<string> AddSinks = new()
        {
            "K2_AddActorWorldRotation", "K2_AddActorLocalRotation", "K2_AddLocalRotation", "K2_AddWorldRotation", "K2_AddRelativeRotation",
            "K2_AddRelativeLocation", "K2_AddLocalOffset", "K2_AddWorldOffset", "K2_AddActorWorldOffset", "K2_AddActorLocalOffset",
            "K2_AddWorldTransform", "K2_AddLocalTransform", "K2_AddActorWorldTransform", "K2_AddActorLocalTransform",
            "AddImpulse", "AddImpulseAtLocation", "AddAngularImpulse", "AddAngularImpulseInDegrees", "AddAngularImpulseInRadians",
        };

        static readonly Regex Setter = new(@"^(K2_)?Set(Actor|Relative|World)?(Location|Rotation|Scale3D|LocationAndRotation|RelativeLocation|RelativeRotation|RelativeScale3D)$|^K2_SetActor(Relative)?(Location|Rotation|LocationAndRotation|Transform)$|^SetActorScale3D$|^SetWorldScale3D$|^SetRelativeScale3D$", RegexOptions.Compiled);
        static readonly Regex Getter = new(@"^(K2_)?Get(Actor|Component|Relative|World)?(Location|Rotation|Scale3D|Scale)$|^K2_GetComponent(Location|Rotation|Scale)$|^GetActor(Location|Rotation|Scale3D)$|^GetComponentScale$", RegexOptions.Compiled);
        static readonly Regex StateMember = new(@"^Relative(Location|Rotation|Scale3D)$", RegexOptions.Compiled);
        static readonly Regex Transparent = new(@"^((Break|Make)(Vector|Rotator|Transform|Vector2D)$|Add_|Subtract_|Multiply_|Divide_|Conv_|ComposeRotators|NormalizeAxis|ClampAngle|Negate|SelectFloat|SelectVector|SelectRotator)", RegexOptions.Compiled);
        static readonly Regex StepOp = new(@"^(Add|Subtract)_|^ComposeRotators$", RegexOptions.Compiled);
        static readonly Regex LerpOp = new(@"^(Lerp|VLerp|RLerp|LinearColorLerp|TLerp|Ease)$", RegexOptions.Compiled);
        static readonly Regex HitName = new(@"(?i)damage|hit|hurt|kill|attack|laser|shoot|burn|freeze|zap|stun", RegexOptions.Compiled);

        void CheckReached(double factor, bool firstPass, bool hitEntry)
        {
            var done = new HashSet<(string, int)>();
            var respawned = new HashSet<string>();      // this.V assigned a newly spawned emitter
            var deactivated = new HashSet<string>();    // this.V deactivated/destroyed
            var spawns = new List<(Kismet.Function, Kismet.Statement, string, string)>();
            var adds = new List<(Kismet.Function fn, Kismet.Statement st, string chain, Node call, double score)>();
            var sets = new List<(Kismet.Function fn, int off, string target, string name)>();
            foreach (var (fn, st, chain) in _reached)
            {
                if (!done.Add((fn.Name, st.Offset))) continue;
                string where = fn.Name;
                int at = st.Offset;
                void Step(double score, string kind, string evidence)
                {
                    bool once = OneShot(fn, st.Offset);
                    _s.Add("steps", score * factor * (once ? 0.5 : 1), kind, _a, where, st.Offset, chain, once ? evidence + "   (after a state write: likely once)" : evidence);
                }

                foreach (var call in Calls(st.Expr))
                {
                    if (_s._steps)
                    {
                        // 1. AddRotation/AddOffset/AddImpulse by an amount with no dt in it.
                        if (AddSinks.Contains(call.Name) && call.Args.Count > 0 && !Resolve(fn, call.Args[0], at).Any(IsZero) && Power(fn, call.Args[0], at) <= 0)
                            adds.Add((fn, st, chain, call, StepScore(fn, call.Args[0], at)));

                        // 2. Set(Get() + step) on the same object.
                        if (Setter.IsMatch(call.Name) && call.Args.Count > 0)
                        {
                            sets.Add((fn, st.Offset, TargetText(call.Target), call.Name));
                            string target = TargetText(call.Target);
                            bool IsOwnGetter(Node x) =>
                                x.Kind == "call" && Getter.IsMatch(x.Name) && TargetText(x.Target) == target
                                || x.Kind == "member" && StateMember.IsMatch(x.Name) && TargetText(x.Target) == target;
                            // The current value only counts when it reaches the setter through plain math, not
                            // through a trace or a helper (the barrel snaps to FindGround(location + move) + 65).
                            bool Opaque(Node x) => x.Kind == "call" && !Getter.IsMatch(x.Name) && !Transparent.IsMatch(x.Name);
                            bool HasOwn(Node x, int xat) => Contains(fn, x, xat, IsOwnGetter, prune: Opaque);
                            Node? step = null; string kind = ""; int stepAt = at;
                            Contains(fn, call.Args[0], at, x =>
                            {
                                if (x.Kind != "call" || x.Args.Count < 2) return false;
                                int xat = _predAt;
                                if (StepOp.IsMatch(x.Name))
                                {
                                    for (int i = 0; i < 2; i++)
                                    {
                                        Node own = x.Args[i], other = x.Args[1 - i];
                                        if (HasOwn(own, xat) && !HasOwn(other, xat)
                                            && !Resolve(fn, other, xat).Any(IsZero) && Power(fn, other, xat) <= 0)
                                        { step = other; stepAt = xat; kind = "set-step"; return true; }
                                    }
                                }
                                if (LerpOp.IsMatch(x.Name) && x.Args.Count >= 3 && HasOwn(x.Args[0], xat) && Power(fn, x.Args[2], xat) <= 0
                                    && !Resolve(fn, x.Args[2], xat).Any(IsZero))
                                { step = x.Args[2]; stepAt = xat; kind = "set-smoothing"; return true; }
                                return false;
                            }, prune: Opaque); // only through plain math: an interp toward a target already uses dt
                            if (step != null)
                                Step(kind == "set-step" ? StepScore(fn, step, stepAt) : 6, kind, $"{st.Expr.Text}   [step: {step.Text}]");
                        }

                        // 4. Interp with a fixed delta.
                        if (call.Name.Contains("InterpTo") && call.Args.Count >= 3 && Power(fn, call.Args[2], at) <= 0)
                            Step(6, "interp-fixed-delta", st.Expr.Text);

                        // 5. A floor on delta seconds (the fire dragon's FMax(DeltaTime, 0.033)).
                        if (call.Name is "FMax" or "FClamp" && call.Args.Count >= 2)
                        {
                            // FMax(dt, c) either way round; FClamp(dt, c, max). The dt must be the delta itself, not a sum.
                            int di = call.Name == "FClamp" ? 0 : call.Args.FindIndex(a => IsPureDt(fn, a, at));
                            var floor = di < 0 || !IsPureDt(fn, call.Args[di], at) ? null : call.Name == "FClamp" ? call.Args[1] : call.Args[1 - di];
                            if (floor != null && floor.Kind == "float" && floor.Nums[0] > 1.0 / 60) Step(9, "delta-floor", st.Expr.Text);
                        }

                        // 6. A Blueprint event on another actor, every tick, with no dt passed.
                        bool other = call.Target != null && call.Target.Kind != "self";
                        if (other && firstPass && !CrossCallStop.IsMatch(call.Name) && call.Args.All(a => Power(fn, a, at) <= 0))
                        {
                            _s._crossCalls.TryAdd(call.Name, $"{_a.Class}.{fn.Name}");
                            if (HitName.IsMatch(call.Name)) Step(9, "per-tick-call", st.Expr.Text);
                        }
                    }
                    if (_s._events && Regex.IsMatch(call.Name, "^SpawnEmitter"))
                        spawns.Add((fn, st, chain, ""));
                    if (_s._events && call.Name is "Deactivate" or "DestroyComponent" or "K2_DestroyComponent" or "DeactivateSystem" && call.Target != null)
                        deactivated.Add(call.Target.Text);
                }

                // A spawned emitter kept in an instance variable (directly or through the call's return local).
                if (_s._events && st.Expr.Kind == "let" && st.Expr.Args[0].Kind == "inst"
                    && Contains(fn, st.Expr.Args[1], at, x => x.Kind == "call" && x.Name.StartsWith("SpawnEmitter")))
                {
                    spawns.Add((fn, st, chain, st.Expr.Args[0].Text));
                    respawned.Add(st.Expr.Args[0].Text);
                }

                // 3. this.X = X + step / X * k / Lerp(X, T, alpha), with no dt in the step.
                if (_s._steps && st.Expr.Kind == "let" && st.Expr.Args[0].Kind is "inst" or "member")
                {
                    var dest = st.Expr.Args[0];
                    bool IsDest(Node x) => Resolve(fn, x, at).Any(r => r.Text == dest.Text);
                    foreach (var op in Resolve(fn, st.Expr.Args[1], at).Where(r => r.Kind == "call" && r.Args.Count >= 2))
                    {
                        string? kind = null; Node? step = null; double score = 0;
                        if (StepOp.IsMatch(op.Name))
                        {
                            for (int i = 0; i < 2 && kind == null; i++)
                                if (IsDest(op.Args[i]) && !IsDest(op.Args[1 - i]) && !Resolve(fn, op.Args[1 - i], at).Any(IsZero) && Power(fn, op.Args[1 - i], at) <= 0)
                                {
                                    step = op.Args[1 - i];
                                    bool counter = Regex.IsMatch(op.Name, "(Int|Byte)(Int|Byte)$");
                                    kind = counter ? "counter" : "accumulate";
                                    score = counter && !hitEntry ? 5 : 8;
                                }
                        }
                        else if (op.Name.StartsWith("Multiply_") && op.Args.Count == 2)
                        {
                            for (int i = 0; i < 2 && kind == null; i++)
                                if (IsDest(op.Args[i]) && op.Args[1 - i].Kind == "float" && op.Args[1 - i].Nums[0] is > 0.5 and < 1)
                                { step = op.Args[1 - i]; kind = "decay"; score = 6; }
                        }
                        else if (LerpOp.IsMatch(op.Name) && op.Args.Count >= 3 && IsDest(op.Args[0]) && Power(fn, op.Args[2], at) <= 0 && !Resolve(fn, op.Args[2], at).Any(IsZero))
                        { step = op.Args[2]; kind = "smoothing"; score = 6; }
                        if (kind != null)
                        {
                            if (Resolve(fn, step!, at).Any(IsLiteral)) score += 0.5;
                            Step(score, kind, $"{st.Expr.Text}   [{op.Text}]");
                            break;
                        }
                    }
                }
            }

            // Add steps, except a literal one undone by the opposite literal on the same object in the same function
            // (the fire dragon lifts its mesh by 20 around its MoveUpdate calls and lowers it again).
            foreach (var add in adds)
            {
                var lit = add.call.Args[0];
                bool undone = IsLiteral(lit) && lit.Nums.Length > 0 && adds.Any(o => o.fn == add.fn && o.call != add.call && o.call.Name == add.call.Name
                    && TargetText(o.call.Target) == TargetText(add.call.Target) && IsLiteral(o.call.Args[0])
                    && o.call.Args[0].Nums.Length == lit.Nums.Length && o.call.Args[0].Nums.Zip(lit.Nums).All(p => p.First == -p.Second));
                // Nor one that follows an absolute Set of the same thing on the same object earlier in the function
                // (the train engine sets its spline rotation every tick, then turns it 180 when reversed).
                string what = add.call.Name.Contains("Rotation") ? "Rotation" : "Location";
                string addTarget = TargetText(add.call.Target);
                bool afterSet = sets.Any(o => o.fn == add.fn && o.off < add.st.Offset && o.target == addTarget
                    && (o.name.Contains(what) || o.name.Contains("Transform") || what == "Location" && o.name.Contains("Offset")));
                bool once = OneShot(add.fn, add.st.Offset);
                if (!undone && !afterSet) _s.Add("steps", add.score * factor * (once ? 0.5 : 1), "add-step", _a, add.fn.Name, add.st.Offset, add.chain,
                    once ? add.st.Expr.Text + "   (after a state write: likely once)" : add.st.Expr.Text);
            }

            // Emitters spawned in a tick path: a respawn (the old one deactivated, a new one spawned every tick)
            // only ever emits one tick's worth of particles, which rounds to nothing at high FPS (the charge dust).
            foreach (var (fn, st, chain, assigned) in spawns)
            {
                if (assigned == "" && st.Expr.Kind == "let" && st.Expr.Args[0].Kind == "local"
                    && spawns.Any(o => o.Item4 != "" && o.Item1 == fn && Contains(fn, o.Item2.Expr.Args[1], o.Item2.Offset, x => x.Text == st.Expr.Args[0].Text)))
                    continue; // reported at the assignment to the instance variable
                bool respawn = assigned != "" && deactivated.Contains(assigned);
                _s.Add("events", (respawn ? 10 : 3) * factor, respawn ? "emitter-respawn-per-tick" : "emitter-spawn-in-tick", _a, fn.Name, st.Offset, chain, st.Expr.Text);
            }
        }

        // Delays and timers shorter than a 30 FPS frame, anywhere in the Blueprint.
        void CheckTimers()
        {
            foreach (var fn in _fns.Values)
                foreach (var st in fn.Statements)
                    foreach (var call in Calls(st.Expr))
                    {
                        if (call.Name is "Delay" or "RetriggerableDelay")
                        {
                            var d = call.Args.Skip(1).FirstOrDefault();
                            if (d != null && d.Kind is "float" or "int" && d.Nums[0] < Frame30)
                                _s.Add("events", d.Nums[0] == 0 ? 4 : 5, "delay-under-frame", _a, fn.Name, st.Offset, "", st.Expr.Text);
                        }
                        else if (call.Name is "K2_SetTimer" or "K2_SetTimerDelegate" or "SetTimer")
                        {
                            int ti = call.Args.FindIndex(a => a.Kind == "float");
                            if (ti >= 0 && call.Args[ti].Nums[0] < Frame30)
                            {
                                bool looping = ti + 1 < call.Args.Count && call.Args[ti + 1].Kind == "bool" && call.Args[ti + 1].Nums[0] != 0;
                                _s.Add("events", looping ? 7 : 4, looping ? "timer-under-frame-looping" : "timer-under-frame", _a, fn.Name, st.Offset, "", st.Expr.Text);
                            }
                        }
                        else if (call.Name is "K2_SetTimerForNextTick" or "SetTimerForNextTick" or "K2_SetTimerDelegateForNextTick")
                            _s.Add("events", 3, "timer-next-tick", _a, fn.Name, st.Offset, "", st.Expr.Text);
                    }
        }
    }

    // ---- animations ----------------------------------------------------------------------------------------

    static readonly Regex EffectNotify = new(@"(?i)AkEvent|Sound|Particle|Footstep|Foot_?Step|VFX|_FX|Fx_|CameraShake|Trail|Rumble|Decal|Audio|Wwise", RegexOptions.Compiled);

    void ScanAnims(AssetInfo a, Package pkg)
    {
        for (int i = 0; i < pkg.Exports.Count; i++)
        {
            var e = pkg.Exports[i];
            string cls = pkg.ClassOf(e);
            if (cls is not ("AnimMontage" or "AnimSequence")) continue;
            var text = new StringBuilder();
            var r = new Reader(pkg.Data, pkg, (int)e.SerialOffset);
            try { new PropertyDumper(pkg, r, text).ReadProperties(1, (int)(e.SerialOffset + e.SerialSize)); }
            catch { }
            var lines = text.ToString().Split('\n').Select(l => l.TrimEnd('\r')).ToList();

            double length = TopFloat(lines, "SequenceLength") ?? 0;
            if (length <= 0) continue;
            double blendOut = 0.25, trigger = -1; // UAnimMontage defaults
            if (cls == "AnimMontage")
            {
                int bo = lines.FindIndex(l => l.StartsWith("  BlendOut (AlphaBlend)"));
                if (bo >= 0)
                    for (int j = bo + 1; j < lines.Count && lines[j].StartsWith("    "); j++)
                        if (lines[j].Trim().StartsWith("BlendTime = ")) blendOut = ParseF(lines[j]);
                blendOut = TopFloat(lines, "BlendOutTime") ?? blendOut;
                trigger = TopFloat(lines, "BlendOutTriggerTime") ?? -1;
            }
            double blendStart = cls == "AnimMontage" ? (trigger >= 0 ? length - trigger : length - blendOut) : double.NaN;

            foreach (var n in ReadNotifies(lines, pkg))
            {
                bool logic = n.Class == "" || !EffectNotify.IsMatch(n.Class + " " + n.Name);
                string what = $"{n.Name} [{(n.Class == "" ? "skeleton notify" : n.Class)}] at {n.Time:0.#####} s of {length:0.###} s";
                if (n.Duration > 0 && n.Duration < Frame30 - 1e-4)
                    Add("events", logic ? 6 : 3, "notify-window-under-frame", a, e.ObjectName, 0, cls, $"{what}, window {n.Duration:0.#####} s");
                if (!double.IsNaN(blendStart) && blendStart > 0 && n.Time >= blendStart - 1e-4 && n.Time < blendStart + Frame30 && n.Duration == 0)
                    Add("events", logic ? 10 : 3, "notify-at-blend-out", a, e.ObjectName, 0, cls,
                        $"{what}, {(n.Time - blendStart) * 1000:0.##} ms after the blend-out starts ({blendStart:0.#####} s){(n.TickType.Contains("BranchingPoint") ? ", branching point" : "")}");
            }
        }
    }

    sealed record Notify(string Name, string Class, double Time, double Duration, string TickType);

    static IEnumerable<Notify> ReadNotifies(List<string> lines, Package pkg)
    {
        int start = lines.FindIndex(l => l.StartsWith("  Notifies (Array<AnimNotifyEvent>"));
        if (start < 0) yield break;
        var cur = new Dictionary<string, string>();
        Notify? Flush()
        {
            if (cur.Count == 0) return null;
            string name = cur.GetValueOrDefault("NotifyName", "None");
            string cls = "";
            foreach (var key in new[] { "Notify", "NotifyStateClass" })
            {
                var m = Regex.Match(cur.GetValueOrDefault(key, "null"), @"\(#(-?\d+)\)");
                if (!m.Success) continue;
                int idx = int.Parse(m.Groups[1].Value);
                cls = idx > 0 ? pkg.ClassOf(pkg.Exports[idx - 1]) : pkg.ResolveIndex(idx);
                if (cls == "BlueprintGeneratedClass" || key == "NotifyStateClass") cls = pkg.ResolveIndex(idx);
            }
            double t = ParseF(cur.GetValueOrDefault("LinkValue", "0")) + ParseF(cur.GetValueOrDefault("TriggerTimeOffset", "0"));
            var n = new Notify(name, cls, t, ParseF(cur.GetValueOrDefault("Duration", "0")), cur.GetValueOrDefault("MontageTickType", ""));
            cur.Clear();
            return n;
        }
        for (int i = start + 1; i < lines.Count && lines[i].StartsWith("    "); i++)
        {
            string l = lines[i];
            if (l.StartsWith("    [") && l.TrimEnd().EndsWith("]:")) { var n = Flush(); if (n != null) yield return n; continue; }
            if (!l.StartsWith("      ") || l.StartsWith("       ")) continue; // only the notify's own fields
            int eq = l.IndexOf(" = ");
            if (eq > 0) cur[l[..eq].Trim()] = l[(eq + 3)..].Trim();
        }
        var last = Flush();
        if (last != null) yield return last;
    }

    static double? TopFloat(List<string> lines, string key)
    {
        var l = lines.FirstOrDefault(x => x.StartsWith($"  {key} = "));
        return l == null ? null : ParseF(l);
    }

    static double ParseF(string s)
    {
        int eq = s.IndexOf(" = ");
        if (eq >= 0) s = s[(eq + 3)..];
        return double.TryParse(s.Trim(), NumberStyles.Float, CultureInfo.InvariantCulture, out var v) ? v : 0;
    }

    // ---- particle systems ----------------------------------------------------------------------------------

    void ScanParticles(AssetInfo a, Package pkg)
    {
        int perUnit = pkg.Exports.Count(e => pkg.ClassOf(e) == "ParticleModuleSpawnPerUnit");
        if (perUnit > 0)
            Add("events", 2, "spawn-per-distance", a, Path.GetFileName(a.Path), 0, "ParticleSystem",
                $"{perUnit} ParticleModuleSpawnPerUnit module(s): spawns by distance moved, so a frame's spawn count depends on how far one frame moves");
    }
}
