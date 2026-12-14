<#
.SYNOPSIS
    Compares the per-frame CSVs the probe's charseq command writes (tools/charbentley.lua in the probe) for the
    same move at several caps: start delay, time to 50/90% of top speed, top speed, distance at fixed times, the
    stop after the keys are let go, the jump's height and air time, and the yaw turned.

.DESCRIPTION
    Each CSV is one move at one cap: charseq_<move>_cap<cap>.csv. Every move found at the reference cap (30) and
    another cap is compared metric by metric; a metric is flagged when it differs from 30 FPS by more than its
    tolerance (a frame at 30 FPS for times, 3% for speeds and distances, 1.5 units for heights).

.EXAMPLE
    .\tools\Compare-CharSeq.ps1 -Dir build\charbentley\20261213_210000_moves
#>
param(
    [Parameter(Mandatory)] [string[]] $Dir,
    [int] $Reference = 30
)
$ErrorActionPreference = 'Stop'

function Read-Seq([string] $path) {
    $rows = Import-Csv $path
    foreach ($r in $rows) {
        foreach ($c in 't', 'dt', 'x', 'y', 'z', 'vx', 'vy', 'vz', 'yaw') { $r.$c = [double] $r.$c }
        $r.mode = [int] $r.mode
    }
    return , $rows
}

function Get-Metrics($rows) {
    $run = @($rows | Where-Object { $_.t -ge 0 })
    $pre = @($rows | Where-Object { $_.t -lt 0 })
    $p0 = if ($pre.Count) { $pre[-1] } else { $run[0] }
    $m = [ordered]@{}
    $m.fps = if ($run.Count) { $run.Count / (($run | Measure-Object dt -Sum).Sum) } else { 0 }
    $speed = { param($r) [math]::Sqrt($r.vx * $r.vx + $r.vy * $r.vy) }
    $dist = { param($r) [math]::Sqrt(($r.x - $p0.x) * ($r.x - $p0.x) + ($r.y - $p0.y) * ($r.y - $p0.y)) }
    $top = 0.0; foreach ($r in $run) { $s = & $speed $r; if ($s -gt $top) { $top = $s } }
    $m.topSpeed = $top
    $first = $run | Where-Object { (& $dist $_) -gt 0.05 } | Select-Object -First 1
    $m.firstMove = if ($first) { $first.t } else { $null }
    foreach ($f in 0.5, 0.9) {
        $hit = $run | Where-Object { (& $speed $_) -ge $f * $top -and $top -gt 1 } | Select-Object -First 1
        $m["t$([int]($f * 100))"] = if ($hit) { $hit.t } else { $null }
    }
    foreach ($at in 0.25, 0.5, 1.0, 1.5, 2.0) {
        $r = $run | Where-Object { $_.t -ge $at } | Select-Object -First 1
        $m["d@$at"] = if ($r) { & $dist $r } else { $null }
    }
    # keys let go: the last row with any key held; after it, how far and how long until stopped
    $lastHeld = $null
    for ($i = $run.Count - 1; $i -ge 0; $i--) { if ($run[$i].keys) { $lastHeld = $i; break } }
    if ($null -ne $lastHeld -and $lastHeld -lt $run.Count - 1) {
        $rel = $run[$lastHeld]
        $stop = $run[($lastHeld + 1)..($run.Count - 1)] | Where-Object { (& $speed $_) -lt 1 } | Select-Object -First 1
        $m.stopTime = if ($stop) { $stop.t - $rel.t } else { $null }
        $end = $run[-1]
        $m.stopDist = [math]::Sqrt(($end.x - $rel.x) * ($end.x - $rel.x) + ($end.y - $rel.y) * ($end.y - $rel.y))
        $m.speedAtRelease = & $speed $rel
    }
    # The same without the input latency: a key reaches the movement 3 frames after it is sent at 30 FPS (0.100 s)
    # and ~5 at 320 (~0.017 s), so the times above all shift by ~0.08 s and the distances with them. These count
    # from his first move, and from the first slower frame after the keys are let go.
    if ($first -and $m.t90) {
        $m.accel90 = $m.t90 - $first.t
        $d0 = & $dist $first
        $r = $run | Where-Object { $_.t -ge $first.t + 0.4 } | Select-Object -First 1
        $m['dMove@0.4'] = if ($r) { (& $dist $r) - $d0 } else { $null }
    }
    if ($null -ne $lastHeld -and $lastHeld -lt $run.Count - 1) {
        $v0 = & $speed $run[$lastHeld]
        $slow = $run[($lastHeld + 1)..($run.Count - 1)] | Where-Object { (& $speed $_) -lt $v0 - 1 } | Select-Object -First 1
        if ($slow -and $v0 -gt 1) {
            $i = [array]::IndexOf($run, $slow) - 1
            $b0 = $run[$i]
            $stopRow = $run[$i..($run.Count - 1)] | Where-Object { (& $speed $_) -lt 1 } | Select-Object -First 1
            $m.brakeFrom = $v0
            $m.brakeTime = if ($stopRow) { $stopRow.t - $b0.t } else { $null }
            $m.brakeDist = if ($stopRow) { [math]::Sqrt(($stopRow.x - $b0.x) * ($stopRow.x - $b0.x) + ($stopRow.y - $b0.y) * ($stopRow.y - $b0.y)) } else { $null }
        }
    }
    $m.endDist = & $dist $run[-1]
    $zs = $run | ForEach-Object { $_.z }
    $m.apex = (($zs | Measure-Object -Maximum).Maximum) - $p0.z
    $air = @($run | Where-Object { $_.mode -eq 3 })
    $m.airTime = if ($air.Count) { ($air | Measure-Object dt -Sum).Sum } else { 0 }
    $yaw0 = $p0.yaw; $turned = 0.0; $prev = $yaw0
    foreach ($r in $run) { $d = $r.yaw - $prev; while ($d -gt 180) { $d -= 360 }; while ($d -lt -180) { $d += 360 }; $turned += $d; $prev = $r.yaw }
    $m.yawTurned = $turned
    $m.endZ = $run[-1].z - $p0.z
    # the extra column as tools/tests/game/char_bentley.ps1 samples it (sample=anim): the anim Blueprint's
    # BaseState/BaseSubState each frame. Per state, the time spent in it (idle states left out: they come and go
    # with how long he stood) and the order the states came in.
    $seq = @(); $stateTime = [ordered]@{}
    foreach ($r in $run) {
        $s = $r.extra
        if (-not $s -or $s -eq 'err' -or $s -match '^(TimeoutIdle|Idle)') { continue }
        if (-not $stateTime.Contains($s)) { $stateTime[$s] = 0.0 }
        $stateTime[$s] += $r.dt
        if (-not $seq.Count -or $seq[-1] -ne $s) { $seq += $s }
    }
    foreach ($k in $stateTime.Keys) { $m["state:$k"] = $stateTime[$k] }
    $m.stateSeq = ($seq | Select-Object -First 8) -join ' > '
    return $m
}

function Test-Diff([string] $name, $ref, $val, [double] $refFps) {
    if ($name -eq 'stateSeq') { return $null }
    # a state seen at one cap only counts as 0 s at the other
    if ($name -like 'state:*') { if ($null -eq $ref) { $ref = 0.0 }; if ($null -eq $val) { $val = 0.0 } }
    if ($null -eq $ref -and $null -eq $val) { return $null }
    if ($null -eq $ref -or $null -eq $val) { return 'only one' }
    if ($ref -is [string]) { if ($ref -ne $val) { return 'differs' } else { return $null } }
    $d = $val - $ref
    $tol = switch -Regex ($name) {
        '^(firstMove|t50|t90|stopTime|airTime|accel90|brakeTime)$' { 1.0 / $refFps + 0.01 }
        '^(apex|endZ)$' { 1.5 }
        '^yawTurned$' { 3.0 }
        '^state:' { 1.0 / $refFps + 0.01 }
        '^fps$' { [double]::PositiveInfinity }
        default { [math]::Max(0.03 * [math]::Abs($ref), 2.0) }
    }
    if ([math]::Abs($d) -gt $tol) { return ('{0:+0.###;-0.###}' -f $d) }
    return $null
}

$files = foreach ($d in $Dir) { Get-ChildItem $d -Filter 'charseq_*_cap*.csv' }
$byMove = @{}
foreach ($f in $files) {
    if ($f.BaseName -notmatch '^charseq_(.+)_cap(\d+)$') { continue }
    $move, $cap = $Matches[1], [int] $Matches[2]
    if (-not $byMove[$move]) { $byMove[$move] = @{} }
    $byMove[$move][$cap] = Get-Metrics (Read-Seq $f.FullName)
}
$flagged = 0
foreach ($move in ($byMove.Keys | Sort-Object)) {
    $caps = $byMove[$move]
    Write-Output "== $move"
    $capList = @($caps.Keys | Sort-Object)
    $names = @($capList | ForEach-Object { $caps[$_].Keys } | Select-Object -Unique)
    Write-Output (('{0,-30}' -f 'metric') + (($capList | ForEach-Object { '{0,14}' -f "cap $_" }) -join '') + '  flags')
    foreach ($n in $names) {
        $line = '{0,-30}' -f $n
        $flags = @()
        foreach ($c in $capList) {
            $v = $caps[$c][$n]
            $line += '{0,14}' -f $(if ($null -eq $v) { '-' } elseif ($v -is [double]) { $v.ToString('0.###') } else { "$v" })
            if ($c -ne $Reference -and $caps.ContainsKey($Reference)) {
                $diff = Test-Diff $n $caps[$Reference][$n] $v $caps[$Reference].fps
                if ($diff) { $flags += "cap ${c}: $diff" }
            }
        }
        if ($flags -and $n -ne 'stateSeq') { $flagged++ }
        Write-Output ($line + '  ' + ($flags -join '; '))
    }
}
Write-Output ''
Write-Output "flagged metrics: $flagged"
