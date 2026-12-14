# Compares the per-cap CSVs tools\tests\game\char_byrd.ps1 wrote (cap<N>_main.csv, cap<N>_rockets.csv): one line per
# measurement of Byrd's schedule, 30 FPS against each other cap. Offline; -Dir is the run's build\charbyrd\<stamp>.
param([Parameter(Mandatory)] [string] $Dir, [int] $Reference = 30)
$ErrorActionPreference = 'Stop'
$inv = [Globalization.CultureInfo]::InvariantCulture

function Read-Run([string] $path) {
    $rows = Import-Csv -LiteralPath $path
    $list = [Collections.Generic.List[object]]::new()
    $unwrap = 0.0; $prevYaw = $null
    foreach ($r in $rows) {
        $o = @{}
        foreach ($p in $r.PSObject.Properties) { $o[$p.Name] = [double]::Parse($p.Value, $inv) }
        if ($null -ne $prevYaw) {
            $d = $o.yaw - $prevYaw
            if ($d -gt 180) { $unwrap -= 360 } elseif ($d -lt -180) { $unwrap += 360 }
        }
        $prevYaw = $o.yaw
        $o.uyaw = $o.yaw + $unwrap
        $o.hspeed = [math]::Sqrt($o.vx * $o.vx + $o.vy * $o.vy)
        $list.Add([pscustomobject]$o)
    }
    return ,$list.ToArray()
}

function At($run, [double] $t) {
    $best = $run[0]
    foreach ($r in $run) { if ($r.t -le $t) { $best = $r } else { break } }
    return $best
}
function Between($run, [double] $a, [double] $b) { return @($run | Where-Object { $_.t -ge $a -and $_.t -lt $b }) }
function HDist($p, $q) { return [math]::Sqrt(($p.x - $q.x) * ($p.x - $q.x) + ($p.y - $q.y) * ($p.y - $q.y)) }
# time from a until speed (field) first reaches frac of its max in [a,b)
function TimeTo($run, [double] $a, [double] $b, [string] $field, [double] $frac) {
    $seg = Between $run $a $b
    if (-not $seg) { return [double]::NaN }
    $max = ($seg | Measure-Object $field -Maximum).Maximum
    if ($max -le 0) { return [double]::NaN }
    foreach ($r in $seg) { if ($r.$field -ge $frac * $max) { return $r.t - $a } }
    return [double]::NaN
}

function Measure-Run($run, $rockets) {
    $m = [ordered]@{}
    $m['fps (frames/s)'] = $run.Count / $run[-1].t
    # walking
    $m['walk: top speed 1-3 s'] = (Between $run 1 3 | Measure-Object hspeed -Maximum).Maximum
    $m['walk: t to 90% top'] = TimeTo $run 1 3 'hspeed' 0.9
    $m['walk: distance 1-3 s'] = HDist (At $run 1) (At $run 3)
    $m['walk: slide after release 3-4.5'] = HDist (At $run 3) (At $run 4.5)
    $m['walk right: yaw change 4.5-6'] = (At $run 6).uyaw - (At $run 4.5).uyaw
    $m['walk right: distance 4.5-6'] = HDist (At $run 4.5) (At $run 6)
    # takeoff / hover
    $seg = Between $run 7 10
    $peak = $seg | Sort-Object z -Descending | Select-Object -First 1
    # the tap as the game saw it (gSpace, PlayerController:IsInputKeyDown): posted keys land a frame or more late
    if ($run[0].PSObject.Properties['gSpace']) {
        $seen = @(Between $run 7 8 | Where-Object { $_.gSpace -eq 1 })
        $m['tap: game saw Space (s)'] = if ($seen) { $seen[-1].t - $seen[0].t + $seen[0].dt } else { 0 }
        $m['tap: Space seen at'] = if ($seen) { $seen[0].t - 7 } else { [double]::NaN }
        $lift = @(Between $run 7 8 | Where-Object { $_.vz -gt 1 }) | Select-Object -First 1
        $m['tap: first rising vz'] = if ($lift) { $lift.vz } else { [double]::NaN }
    }
    $m['tap: peak rise 7-10'] = $peak.z - (At $run 7).z
    $m['tap: time of peak'] = $peak.t - 7
    $m['tap: z at 10 s'] = (At $run 10).z - (At $run 7).z
    $m['tap: min vz 7-10'] = ($seg | Measure-Object vz -Minimum).Minimum
    # climb
    $m['hold: z gain 10-13'] = (At $run 13).z - (At $run 10).z
    $m['hold: max vz 10-13'] = (Between $run 10 13 | Measure-Object vz -Maximum).Maximum
    # forward flight
    $m['fly fwd: top hspeed 13-16'] = (Between $run 13 16 | Measure-Object hspeed -Maximum).Maximum
    $m['fly fwd: t to 90% top'] = TimeTo $run 13 16 'hspeed' 0.9
    $m['fly fwd: distance 13-16'] = HDist (At $run 13) (At $run 16)
    $m['fly fwd: z change 13-16'] = (At $run 16).z - (At $run 13).z
    # air turn
    $m['air turn: yaw change 16-17.5'] = (At $run 17.5).uyaw - (At $run 16).uyaw
    $m['air turn: distance 16-17.5'] = HDist (At $run 16) (At $run 17.5)
    # descent
    $m['let go: z change 17.5-20'] = (At $run 20).z - (At $run 17.5).z
    $m['let go: min vz 17.5-20'] = (Between $run 17.5 20 | Measure-Object vz -Minimum).Minimum
    $m['let go: hdist 17.5-20'] = HDist (At $run 17.5) (At $run 20)
    $m['mode at 20 s'] = (At $run 20).mode * 100 + (At $run 20).cmode
    # rockets: spawns per window, and each rocket's speed over its first 0.25 s of life
    $byId = @{}
    foreach ($r in $rockets) { if (-not $byId.ContainsKey($r.id)) { $byId[$r.id] = [Collections.Generic.List[object]]::new() }; $byId[$r.id].Add($r) }
    $spawns = @($byId.Keys | ForEach-Object { $byId[$_][0] })
    foreach ($w in @(@(20, 21, 'fire tap'), @(21, 22, 'FaceLeft tap'), @(22, 24.5, 'fire hold 2 s'), @(24.5, 29, 'FaceLeft hold 2 s'))) {
        $m["rockets: $($w[2])"] = @($spawns | Where-Object { $_.t -ge $w[0] -and $_.t -lt $w[1] }).Count
    }
    $speeds = foreach ($id in $byId.Keys) {
        $path = $byId[$id]
        $first = $path[0]
        $later = $path | Where-Object { $_.t -le $first.t + 0.25 } | Select-Object -Last 1
        if ($later.t -gt $first.t + 0.1) {
            $d = [math]::Sqrt(($later.x - $first.x) * ($later.x - $first.x) + ($later.y - $first.y) * ($later.y - $first.y) + ($later.z - $first.z) * ($later.z - $first.z))
            $d / ($later.t - $first.t)
        }
    }
    if ($speeds) { $m['rockets: mean speed first 0.25 s'] = ($speeds | Measure-Object -Average).Average }
    $lives = foreach ($id in $byId.Keys) { $byId[$id][$byId[$id].Count - 1].t - $byId[$id][0].t }
    if ($lives) { $m['rockets: mean life (s)'] = ($lives | Measure-Object -Average).Average }
    if ($spawns.Count -ge 3) {
        $ts = @($spawns | Where-Object { $_.t -ge 22 -and $_.t -lt 24.5 } | Sort-Object t | ForEach-Object { $_.t })
        if ($ts.Count -ge 2) { $m['rockets: interval in fire hold'] = ($ts[-1] - $ts[0]) / ($ts.Count - 1) }
    }
    return $m
}

$results = [ordered]@{}
foreach ($f in Get-ChildItem -LiteralPath $Dir -Filter 'cap*_main.csv' | Sort-Object { [int]($_.Name -replace '^cap(\d+)_.*', '$1') }) {
    $cap = [int]($f.Name -replace '^cap(\d+)_.*', '$1')
    $run = Read-Run $f.FullName
    $rpath = Join-Path $Dir "cap${cap}_rockets.csv"
    $rockets = if (Test-Path $rpath) { @(Import-Csv $rpath | ForEach-Object { [pscustomobject]@{ t = [double]::Parse($_.t, $inv); id = [int]$_.id; x = [double]::Parse($_.x, $inv); y = [double]::Parse($_.y, $inv); z = [double]::Parse($_.z, $inv) } }) } else { @() }
    $results["$cap"] = Measure-Run $run $rockets
}
if (-not $results.Contains("$Reference")) { Write-Host "no cap$Reference run in $Dir"; exit 2 }
$caps = @($results.Keys)
$lines = @(('{0,-36}' -f 'measurement') + (($caps | ForEach-Object { '{0,12}' -f "cap $_" }) -join '') + '   diff (worst vs 30)')
foreach ($key in $results["$Reference"].Keys) {
    $ref = $results["$Reference"][$key]
    $cells = foreach ($c in $caps) { $v = $results["$c"][$key]; if ($null -eq $v) { '{0,12}' -f '-' } else { '{0,12:N3}' -f [double]$v } }
    $worst = 0.0
    foreach ($c in $caps) { $v = $results["$c"][$key]; if ($null -ne $v -and $null -ne $ref) { $worst = [math]::Max($worst, [math]::Abs([double]$v - [double]$ref)) } }
    $rel = if ($null -ne $ref -and [math]::Abs([double]$ref) -gt 1e-6) { ' ({0:P1})' -f ($worst / [math]::Abs([double]$ref)) } else { '' }
    $lines += ('{0,-36}' -f $key) + ($cells -join '') + ('   {0:N3}{1}' -f $worst, $rel)
}
$lines | Set-Content -LiteralPath (Join-Path $Dir 'compare.txt') -Encoding ascii
$lines | ForEach-Object { Write-Host $_ }
