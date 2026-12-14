using System.Text;
using AssetDump;

// Usage: AssetDump <file.uasset> [--export <name-substring>] [--no-props] [--code] [--hex]
//        AssetDump --scan <steps|events|all> [--out <file.tsv>] [--only <path text>] <dir or file>...  (docs/scanners.md)
//        AssetDump --placements <dir or file>...  (docs/defeat-matrix.md)
if (args.Length == 0)
{
    Console.Error.WriteLine("Usage: AssetDump <file.uasset> [--export <name-substring>] [--no-props] [--code] [--hex]");
    Console.Error.WriteLine("       AssetDump --scan <steps|events|all> [--out <file.tsv>] [--only <path text>] <dir or file>...");
    return 1;
}

// Scan mode (docs/scanners.md): AssetDump --scan <steps|events|all> [--out <file.tsv>] [--only <path text>] <dir or file>...
if (args[0] == "--scan")
{
    if (args.Length < 3 || args[1] is not ("steps" or "events" or "all"))
    {
        Console.Error.WriteLine("Usage: AssetDump --scan <steps|events|all> [--out <file.tsv>] [--only <path text>] <dir or file>...");
        return 1;
    }
    string? outPath = null, only = null;
    var roots = new List<string>();
    for (int i = 2; i < args.Length; i++)
    {
        if (args[i] == "--out" && i + 1 < args.Length) outPath = args[++i];
        else if (args[i] == "--only" && i + 1 < args.Length) only = args[++i];
        else roots.Add(args[i]);
    }
    return Scanner.Run(args[1], outPath, roots, only);
}

// Placements mode (docs/defeat-matrix.md): AssetDump --placements <dir or file>...
// One TSV line per actor a map places in its PersistentLevel (placed), and per Blueprint class it imports
// (imported: spawners, cinematics and level scripts reference what they spawn this way). Header only, so all
// 1471 level maps take a few seconds: file, kind, class, actor name (placed) or class package (imported).
if (args[0] == "--placements")
{
    var files = args.Skip(1).SelectMany(r => File.Exists(r) ? new[] { r } :
        Directory.EnumerateFiles(r, "*.umap", SearchOption.AllDirectories)).ToList();
    var lines = new System.Collections.Concurrent.ConcurrentBag<string>();
    int errors = 0;
    Parallel.ForEach(files, file =>
    {
        try
        {
            var p = Package.Load(file, headerOnly: true);
            foreach (var e in p.Exports)
            {
                string cls = p.ClassOf(e);
                if (cls.EndsWith("_C") && p.ResolveIndex(e.OuterIndex) == "PersistentLevel")
                    lines.Add($"{file}\tplaced\t{cls}\t{e.ObjectName}");
            }
            foreach (var im in p.Imports)
                if (im.ClassName == "BlueprintGeneratedClass")
                    lines.Add($"{file}\timported\t{im.ObjectName}\t{p.ResolveIndex(im.OuterIndex)}");
        }
        catch (Exception ex)
        {
            Interlocked.Increment(ref errors);
            Console.Error.WriteLine($"{file}: {ex.Message}");
        }
    });
    var outSb = new StringBuilder();
    foreach (var l in lines.OrderBy(l => l, StringComparer.Ordinal)) outSb.AppendLine(l);
    Console.Out.Write(outSb.ToString());
    Console.Error.WriteLine($"placements: {files.Count} map(s), {lines.Count} line(s), {errors} error(s)");
    return errors == files.Count && files.Count > 0 ? 1 : 0;
}

string path = args[0];
string? exportFilter = null;
bool props = true, code = false, hex = false;
for (int i = 1; i < args.Length; i++)
{
    if (args[i] == "--export" && i + 1 < args.Length) exportFilter = args[++i];
    else if (args[i] == "--no-props") props = false;
    else if (args[i] == "--code") code = true;
    else if (args[i] == "--hex") hex = true;
}

var pkg = Package.Load(path);
var sb = new StringBuilder();
sb.AppendLine($"# {Path.GetFileName(path)}  (UE4 file version {pkg.FileVersionUE4})");

sb.AppendLine($"## Imports ({pkg.Imports.Count})");
for (int i = 0; i < pkg.Imports.Count; i++)
{
    var im = pkg.Imports[i];
    sb.AppendLine($"  #{-(i + 1)} {im.ClassName} {im.ObjectName} (outer {pkg.ResolveIndex(im.OuterIndex)})");
}

sb.AppendLine($"## Exports ({pkg.Exports.Count})");
for (int i = 0; i < pkg.Exports.Count; i++)
{
    var e = pkg.Exports[i];
    sb.AppendLine($"  #{i + 1} {pkg.ClassOf(e)} {e.ObjectName} (outer {pkg.ResolveIndex(e.OuterIndex)}, super {pkg.ResolveIndex(e.SuperIndex)}, {e.SerialSize} bytes)");
    if (hex && (exportFilter == null || e.ObjectName.Contains(exportFilter, StringComparison.OrdinalIgnoreCase)))
        sb.AppendLine("    " + Convert.ToHexString(pkg.Data, (int)e.SerialOffset, (int)Math.Min(e.SerialSize, 160)));
}

if (props)
{
    for (int i = 0; i < pkg.Exports.Count; i++)
    {
        var e = pkg.Exports[i];
        if (exportFilter != null && !e.ObjectName.Contains(exportFilter, StringComparison.OrdinalIgnoreCase)) continue;
        string cls = pkg.ClassOf(e);
        // Class/function exports start with UStruct data rather than tagged properties.
        if (cls is "BlueprintGeneratedClass" or "Function" or "WidgetBlueprintGeneratedClass" or "AnimBlueprintGeneratedClass"
            or "UserDefinedStruct" or "UserDefinedEnum" || cls.EndsWith("Property")) continue;

        sb.AppendLine();
        sb.AppendLine($"## Export #{i + 1} {e.ObjectName} ({cls})");
        int start = (int)e.SerialOffset, end = (int)(e.SerialOffset + e.SerialSize);
        var r = new Reader(pkg.Data, pkg, start);
        var dumper = new PropertyDumper(pkg, r, sb);
        try
        {
            dumper.ReadProperties(1, end);
            // UObject::Serialize writes an optional object GUID for non-CDO objects.
            const uint RF_ClassDefaultObject = 0x10;
            if ((e.ObjectFlags & RF_ClassDefaultObject) == 0 && r.Pos + 4 <= end && r.I32() != 0) r.Guid();
            if (cls == "DataTable")
            {
                int rows = r.I32();
                sb.AppendLine($"  Rows ({rows}):");
                for (int row = 0; row < rows; row++)
                {
                    sb.AppendLine($"    [{r.FName()}]");
                    dumper.ReadProperties(3, end);
                }
            }
        }
        catch (Exception ex)
        {
            sb.AppendLine($"  <parse error at offset {r.Pos - start}: {ex.Message}>");
        }
        if (r.Pos < end) sb.AppendLine($"  ({end - r.Pos} bytes of native data after properties)");
    }
}

if (code)
{
    foreach (var e in pkg.Exports)
    {
        if (pkg.ClassOf(e) != "Function") continue;
        if (exportFilter != null && !e.ObjectName.Contains(exportFilter, StringComparison.OrdinalIgnoreCase)) continue;
        try { Kismet.DumpFunction(pkg, e, sb); }
        catch (Exception ex) { sb.AppendLine($"## Function {e.ObjectName} <error: {ex.Message}>"); }
    }
}

Console.Out.Write(sb.ToString());
return 0;
