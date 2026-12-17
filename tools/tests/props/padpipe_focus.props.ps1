# tools/PadPipe/FocusGuard.cs: a replay's virtual pad presses nothing unless a Spyro window is in front.
$ErrorActionPreference = 'Stop'
$source = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\..\PadPipe\FocusGuard.cs')).Replace("`r`n", "`n")

# The guard against a modelled desktop: another window comes to the front at random, and bringing the game back may be refused.
$model = @'
public static class Desk__N__ {
    public static string Run() {
        for (int seed = 1; seed <= 200; seed++) {
            var r = new System.Random(seed);
            bool game = r.Next(2) == 0, refuse = false; int brought = 0; double lastBring = -9, lost = 0;
            string bad = null; double now = 0;
            var g = new FocusGuard__N__(() => game, () => { if (now - lastBring < 0.49) bad = "asks for the front every step"; lastBring = now; brought++; if (!refuse) game = true; });
            for (int i = 0; i < 300; i++) { now += 0.01; if (g.Step(false, now) && !game) bad = "lets a press through"; }
            if (brought > 0) bad = "takes the front before the replay presses anything";
            g.Arm();
            for (int i = 0; i < 3000 && bad == null; i++) {
                now += 0.01;
                if (r.Next(100) == 0) { game = false; refuse = r.Next(2) == 0; }
                if (r.Next(100) == 0) refuse = false;
                bool pressed = r.Next(3) > 0, pass = g.Step(pressed, now);
                if (pass && !game) bad = "pressed into another window";
                if (!pass && game) bad = "held back with the game in front";
                if (!game && !refuse && now - lastBring > 0.52) bad = "left another window in front";
                if (pressed && !pass) lost += 0.01;
            }
            if (bad == null && lost > 0 != g.Holds > 0) bad = "does not say that input was lost";
            if (bad != null) return "seed " + seed + ": " + bad;
        }
        return "";
    }
}
'@
$script:n = 0
function Test-Guard([string]$code) {
    $script:n++
    Add-Type -IgnoreWarnings -TypeDefinition ($code.Replace('FocusGuard', "FocusGuard$script:n") + "`n" + $model.Replace('__N__', "$script:n"))
    ([type]"Desk$script:n")::Run()
}
$failed = 0
$said = Test-Guard $source
if ($said) { Write-Host "FAIL the pad presses nothing in another window: $said"; $failed++ }
$breaks = @(
    @('return front;', 'return true;'),
    @('if (!front && _armed && now >= _nextBring)', 'if (now < -1)'),
    @('if (!front && _armed && now >= _nextBring)', 'if (!front && _armed)'),
    @('if (!front && _armed && now >= _nextBring)', 'if (!front && now >= _nextBring)'),
    @('Holds++;', '')
)
foreach ($b in $breaks) {
    if (-not $source.Contains($b[0])) { Write-Host "FAIL text not found: $($b[0])"; $failed++; continue }
    if (-not (Test-Guard $source.Replace($b[0], $b[1]))) { Write-Host "FAIL passes with the bug put back: $($b[1])"; $failed++ }
}
$program = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\..\PadPipe\Program.cs'))
if ([regex]::Matches($program, '(?<!void )\bSubmit\(').Count -ne 1) { Write-Host 'FAIL Program.cs must press the pad only after asking the guard'; $failed++ }
if ($program -match 'FindWindow') { Write-Host 'FAIL Program.cs: FindWindow needs the exact title, and the game''s ends in spaces'; $failed++ }
Write-Host "1 property, $failed failed"
exit [Math]::Min($failed, 1)
