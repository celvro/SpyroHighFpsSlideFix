# Compares the runs tools\tests\game\char_agent9.ps1 wrote into one folder (a9_run<n>_cap<cap>.csv + phases.csv):
# per input phase, Agent 9's walking, turning, jumping and shooting numbers, one column per run.
#   .\tools\tests\game\char_agent9_compare.ps1 -Dir build\char_agent9\<stamp>
# Phase windows come from the host's schedule (phases.csv); the recording starts up to ~0.4 s before the host
# clock (the eval round trip), so every measure finds its own onset inside the window instead of trusting it.
param([Parameter(Mandatory)] [string] $Dir, [switch] $Regression)
# -Regression: also writes "REGRESSION <cap> <check> <value> <limit> PASS|FAIL <note>" lines to the output for
# tools\Test-Regressions.ps1 (a script entry), judging each run against the 30 FPS run (the first a9_*cap30.csv).
$ErrorActionPreference = 'Stop'
$inv = [Globalization.CultureInfo]::InvariantCulture

function Read-Run([string] $path) {
    $rows = [System.Collections.Generic.List[object]]::new()
    $shots = [System.Collections.Generic.List[double]]::new()
    $first = $true
    foreach ($line in [IO.File]::ReadLines($path)) {
        if ($first) { $first = $false; continue }
        if ($line.StartsWith('#')) {
            if ($line -match '^# shot \d+ t=([\d.]+)') { $shots.Add([double]::Parse($Matches[1], $inv)) }
            continue
        }
        $f = $line.Split(',')
        $rows.Add([pscustomobject]@{
            t = [double]::Parse($f[0], $inv); dt = [double]::Parse($f[1], $inv)
            x = [double]::Parse($f[2], $inv); y = [double]::Parse($f[3], $inv); z = [double]::Parse($f[4], $inv)
            vx = [double]::Parse($f[5], $inv); vy = [double]::Parse($f[6], $inv); vz = [double]::Parse($f[7], $inv)
            mode = [int]$f[8]; yaw = [double]::Parse($f[9], $inv); cyaw = [double]::Parse($f[10], $inv)
            cpitch = [double]::Parse($f[11], $inv); camyaw = [double]::Parse($f[12], $inv)
            shots = [int]$f[14]; pid = [int]$f[15]
            px = [double]::Parse($f[16], $inv); py = [double]::Parse($f[17], $inv); pz = [double]::Parse($f[18], $inv)
        })
    }
    $t0 = $rows[0].t
    foreach ($r in $rows) { $r.t -= $t0; $r | Add-Member hs ([math]::Sqrt($r.vx * $r.vx + $r.vy * $r.vy)) }
    return [pscustomobject]@{ rows = $rows; shots = @($shots | ForEach-Object { $_ - $t0 }) }
}

function AngleDiff([double] $a, [double] $b) { $d = ($b - $a) % 360; if ($d -gt 180) { $d -= 360 }; if ($d -lt -180) { $d += 360 }; return $d }

function Measure-Phase($run, $phase, $nextStart) {
    $from = $phase.start - 0.1; $to = $nextStart
    $w = @($run.rows | Where-Object { $_.t -ge $from -and $_.t -lt $to })
    $m = [ordered]@{}
    if ($w.Count -lt 3) { $m['frames'] = $w.Count; return $m }
    $fps = ($w.Count - 1) / ($w[-1].t - $w[0].t)
    $m['fps'] = $fps
    $peak = ($w | Measure-Object hs -Maximum).Maximum
    $m['top speed'] = $peak
    # the stop and t50/t90 use the third-highest speed: a landing frame at 320 read 293 for one frame (0.003 s)
    $sortedHs = @($w | ForEach-Object { $_.hs } | Sort-Object -Descending)
    if ($sortedHs.Count -ge 3) { $peak = $sortedHs[2] }
    $onset = $w | Where-Object { $_.hs -gt 5 } | Select-Object -First 1
    if ($onset -and $peak -gt 20) {
        $i0 = [array]::IndexOf($w, $onset)
        $start = if ($i0 -gt 0) { $w[$i0 - 1] } else { $onset }
        $t50 = $w | Where-Object { $_.t -ge $start.t -and $_.hs -ge 0.5 * $peak } | Select-Object -First 1
        $t90 = $w | Where-Object { $_.t -ge $start.t -and $_.hs -ge 0.9 * $peak } | Select-Object -First 1
        $m['t50'] = $t50.t - $start.t; $m['t90'] = $t90.t - $start.t
        $at = $w | Where-Object { $_.t -le $start.t + 0.5 } | Select-Object -Last 1
        $m['dist 0.5s'] = [math]::Sqrt(($at.x - $start.x) * ($at.x - $start.x) + ($at.y - $start.y) * ($at.y - $start.y))
        # the stop: from the last frame at >= 95% of the peak to the first below 1 u/s after it
        $lastFast = $w | Where-Object { $_.hs -ge 0.95 * $peak } | Select-Object -Last 1
        $rest = $w | Where-Object { $_.t -gt $lastFast.t -and $_.hs -lt 1 } | Select-Object -First 1
        if ($rest) {
            $m['stop time'] = $rest.t - $lastFast.t
            $m['stop slide'] = [math]::Sqrt(($rest.x - $lastFast.x) * ($rest.x - $lastFast.x) + ($rest.y - $lastFast.y) * ($rest.y - $lastFast.y))
        } else { $m['stop time'] = 'never' }
        $endRow = $w[-1]
        $m['path'] = [math]::Sqrt(($endRow.x - $start.x) * ($endRow.x - $start.x) + ($endRow.y - $start.y) * ($endRow.y - $start.y))
    }
    $m['yaw change'] = AngleDiff $w[0].yaw $w[-1].yaw
    $m['cam yaw change'] = AngleDiff $w[0].camyaw $w[-1].camyaw
    $m['ctrl yaw change'] = AngleDiff $w[0].cyaw $w[-1].cyaw
    # peak turn rates over 0.1 s
    $best = 0; $bestCam = 0; $j = 0
    for ($i = 0; $i -lt $w.Count; $i++) {
        while ($j -lt $w.Count -and $w[$j].t - $w[$i].t -lt 0.1) { $j++ }
        if ($j -ge $w.Count) { break }
        $span = $w[$j].t - $w[$i].t
        $rate = [math]::Abs((AngleDiff $w[$i].yaw $w[$j].yaw) / $span); if ($rate -gt $best) { $best = $rate }
        $rc = [math]::Abs((AngleDiff $w[$i].camyaw $w[$j].camyaw) / $span); if ($rc -gt $bestCam) { $bestCam = $rc }
    }
    $m['peak turn deg/s'] = $best
    $m['peak cam turn deg/s'] = $bestCam
    # air time and rise: the first stretch in MOVE_Falling (3)
    $air = @($w | Where-Object { $_.mode -eq 3 })
    if ($air.Count -gt 0) {
        $a0 = [array]::IndexOf($w, $air[0])
        $a1 = $a0; while ($a1 + 1 -lt $w.Count -and $w[$a1 + 1].mode -eq 3) { $a1++ }
        $take = if ($a0 -gt 0) { $w[$a0 - 1] } else { $w[$a0] }
        $land = if ($a1 + 1 -lt $w.Count) { $w[$a1 + 1] } else { $w[$a1] }
        $m['air time'] = $land.t - $take.t
        $m['rise'] = (($w[$a0..$a1] | Measure-Object z -Maximum).Maximum) - $take.z
        $m['air dist'] = [math]::Sqrt(($land.x - $take.x) * ($land.x - $take.x) + ($land.y - $take.y) * ($land.y - $take.y))
        $m['takeoff speed'] = $take.hs
    }
    # shots
    $s = @($run.shots | Where-Object { $_ -ge $from -and $_ -lt $to })
    $m['shots'] = $s.Count
    if ($s.Count -ge 2) {
        $gaps = for ($i = 1; $i -lt $s.Count; $i++) { $s[$i] - $s[$i - 1] }
        $m['shot gap min'] = ($gaps | Measure-Object -Minimum).Minimum
        $m['shot gap mean'] = ($gaps | Measure-Object -Average).Average
    }
    # projectile speed: per projectile, straight-line displacement over its tracked rows (first to last)
    $speeds = @()
    foreach ($g in ($w | Where-Object { $_.pid -gt 0 } | Group-Object pid)) {
        $p = @($g.Group)
        if ($p.Count -ge 3) {
            $d = [math]::Sqrt([math]::Pow($p[-1].px - $p[1].px, 2) + [math]::Pow($p[-1].py - $p[1].py, 2) + [math]::Pow($p[-1].pz - $p[1].pz, 2))
            $span = $p[-1].t - $p[1].t
            if ($span -gt 0.05) { $speeds += $d / $span }
        }
    }
    if ($speeds.Count) { $m['proj speed'] = ($speeds | Measure-Object -Average).Average; $m['proj tracked'] = $speeds.Count }
    return $m
}

$phases = @(Import-Csv (Join-Path $Dir 'phases.csv') | ForEach-Object {
    [pscustomobject]@{ name = $_.name; start = [double]::Parse($_.start, $inv); length = [double]::Parse($_.length, $inv) } })
$files = @(Get-ChildItem $Dir -Filter 'a9_*.csv' | Sort-Object Name)
if (-not $files) { Write-Host "no a9_*.csv in $Dir"; exit 1 }
$runs = foreach ($f in $files) { [pscustomobject]@{ name = $f.BaseName -replace '^a9_', ''; data = Read-Run $f.FullName } }

$out = [System.Collections.Generic.List[string]]::new()
# The framerate each run reached (CLAUDE.md: a cap-320 run below 320 must say so and why).
foreach ($r in $runs) {
    $dts = @($r.data.rows | Where-Object { $_.dt -gt 0 } | ForEach-Object { $_.dt } | Sort-Object)
    if ($dts.Count) {
        $mean = $dts.Count / ($dts | Measure-Object -Sum).Sum
        $p5 = 1 / $dts[[int][math]::Floor(0.95 * ($dts.Count - 1))]
        $out.Add(('{0}: {1} frames, mean {2:F1} FPS, 5th percentile {3:F1} FPS' -f $r.name, $dts.Count, $mean, $p5))
    }
}
$out.Add(('{0,-10} {1,-20}' -f 'phase', 'measure') + (($runs | ForEach-Object { '{0,14}' -f $_.name }) -join ''))
for ($p = 0; $p -lt $phases.Count; $p++) {
    $next = if ($p + 1 -lt $phases.Count) { $phases[$p + 1].start - 0.1 } else { 1e9 }
    $results = foreach ($r in $runs) { Measure-Phase $r.data $phases[$p] $next }
    $keys = [System.Collections.Generic.List[string]]::new()
    foreach ($res in $results) { foreach ($k in $res.Keys) { if (-not $keys.Contains($k)) { $keys.Add($k) } } }
    foreach ($k in $keys) {
        $cells = foreach ($res in $results) {
            $v = $res[$k]
            if ($null -eq $v) { '{0,14}' -f '-' } elseif ($v -is [double]) { '{0,14}' -f $v.ToString('0.000', $inv) } else { '{0,14}' -f $v }
        }
        $out.Add(('{0,-10} {1,-20}' -f $phases[$p].name, $k) + ($cells -join ''))
    }
}
$out | Set-Content -Path (Join-Path $Dir 'compare.txt') -Encoding ascii
$out | ForEach-Object { Write-Host $_ }

if ($Regression) {
    $refRun = $runs | Where-Object { $_.name -match '_cap30$' } | Select-Object -First 1
    $fire = $phases | Where-Object { $_.name -eq 'firehold' } | Select-Object -First 1
    if (-not $refRun -or -not $fire) { Write-Output 'REGRESSION - firehold - - ERROR no 30 FPS run or no firehold phase'; exit 1 }
    $fi = [array]::IndexOf($phases, $fire)
    $next = if ($fi + 1 -lt $phases.Count) { $phases[$fi + 1].start - 0.1 } else { 1e9 }
    $ref = Measure-Phase $refRun.data $fire $next
    foreach ($r in $runs) {
        if ($r -eq $refRun) { continue }
        $cap = if ($r.name -match 'cap(\d+)$') { $Matches[1] } else { $r.name }
        $m = Measure-Phase $r.data $fire $next
        $dts = @($r.data.rows | Where-Object { $_.dt -gt 0 } | ForEach-Object { $_.dt })
        $fps = if ($dts.Count) { $dts.Count / ($dts | Measure-Object -Sum).Sum } else { 0 }
        if ($null -eq $m['shot gap mean'] -or $null -eq $ref['shot gap mean']) { Write-Output "REGRESSION $cap gunGap - - ERROR fewer than two shots held"; continue }
        $d = $m['shot gap mean'] - $ref['shot gap mean']
        $ok = if ([math]::Abs($d) -le 0.01) { 'PASS' } else { 'FAIL' }
        Write-Output ('REGRESSION {0} gunGap {1} {2} {3} held-fire gap vs 30 FPS {4} ({5} shots vs {6}); run at {7:F0} FPS' -f $cap, $d.ToString('+0.000;-0.000', $inv), '+-0.010', $ok, $ref['shot gap mean'].ToString('0.000', $inv), $m['shots'], $ref['shots'], $fps)
    }
}
