# tools/InputGuard.cs: which terminal windows the guard minimizes.
$ErrorActionPreference = 'Stop'
$source = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\..\InputGuard.cs')).Replace("`r`n", "`n")

# Random processes over several looks: each cmd.exe a game started is reported at its first look and never again.
$model = @'
public static class Look__N__ {
    public static string Run() {
        for (int seed = 1; seed <= 100; seed++) {
            var r = new System.Random(seed); var games = new HashSet<uint> { 10, 11 };
            var alive = new Dictionary<uint, uint>(); var told = new HashSet<uint>(); uint next = 100;
            for (int look = 0; look < 30; look++) {
                if (r.Next(2) == 0) alive[next++] = (uint)(10 + r.Next(4));
                foreach (uint pid in new List<uint>(alive.Keys)) if (r.Next(8) == 0) { alive.Remove(pid); told.Remove(pid); }
                var got = new HashSet<uint>(InputGuard__N__.NewHelpers(alive, games));
                foreach (var c in alive) {
                    bool want = c.Value < 12 && !told.Contains(c.Key);
                    if (got.Contains(c.Key) != want) return "seed " + seed + ": terminal of " + (c.Value < 12 ? "a game" : "another program") + (want ? " left open" : " minimized");
                    if (c.Value < 12) told.Add(c.Key);
                }
            }
        }
        // Asked again at each look until the window is found minimized, ten times at most.
        for (uint pid = 1000; pid < 1015; pid++) {
            int follows = (int)(pid - 999), asked = 0; var one = new Dictionary<uint, uint> { { pid, 10 } };
            for (int look = 0; look < 30; look++)
                foreach (uint p in InputGuard__N__.NewHelpers(one, new HashSet<uint> { 10 })) { asked++; InputGuard__N__.Looked(p, asked >= follows); }
            if (asked != System.Math.Min(follows, 10)) return "a terminal minimized at look " + follows + " was looked at " + asked + " times";
        }
        return "";
    }
}
'@
function Test-Guard([int] $n, [string] $old, [string] $new) {
    if ($old -and -not $source.Contains($old)) { throw "PATCH: not in InputGuard.cs: $old" }
    $code = if ($old) { $source.Replace($old, $new) } else { $source }
    Add-Type -TypeDefinition (($code -replace '\bclass InputGuard\b', "class InputGuard$n") + "`n" + $model.Replace('__N__', "$n"))
    ([type] "Look$n")::Run()
}
$failed = 0
$why = Test-Guard 0
if ($why) { $failed++; Write-Host "FAIL a game's helper terminal is minimized once, other programs' never`n     $why" }
$n = 0
foreach ($b in @(@('if (games.Contains(c.Value)) {', '{'), @('if (!seen.Contains(c.Key)) fresh', 'fresh'), @('seen = now;', 'foreach (var x in cmds) now.Add(x.Key); seen = now; fresh.Clear();'), @('tries[pid] = n + 1; seen.Remove(pid);', ''), @('minimized || n >= 9', 'minimized'))) {
    $n++
    if (-not (Test-Guard $n $b[0] $b[1])) { $failed++; Write-Host "FAIL passes even with the bug put back: $($b[1])" }
}
Write-Host "1 properties, $failed failed"
exit [Math]::Min($failed, 1)
