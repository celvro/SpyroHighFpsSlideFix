# World-origin rebasing, step 2 (docs/findings/origin-recenter.md): replay a Stone Hill take uncapped with
# and without the world rebased onto the level (the probe's `originfollow` mode, which goes back to zero while
# levels stream), and compare Spyro and the rams with the 30 FPS recording; then a reload and a travel away
# and back under follow mode. Switch the rounding fixes OFF in this checkout before queueing (fixes/walking.lua
# `enabled = false`, config.lua `FIX_NPC_WALK = false`) and back on after: the 2026-12-12 run did.
#   .\tools\Request-GameTest.ps1 -Script tools\tests\game\origin_step2.ps1 -Timeout 1500
param(
    [string] $Take = 'LS102_20261116_233040',
    [int] $Cap = 320
)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot '..\..\Config.ps1')
$probe = Join-Path $PSScriptRoot '..\..\Invoke-Probe.ps1'
$probeDir = $ProbeDir

function P([string] $c, [int] $t = 60) {
    "> $c"
    & $probe $c -Timeout $t
}

function Read-Trace([string] $path) {
    Import-Csv $path | ForEach-Object {
        [pscustomobject]@{ t = [double]$_.t; x = [double]$_.x; y = [double]$_.y; z = [double]$_.z
                           speed = [double]$_.speed; mode = [int]$_.mode; dt = [double]$_.dt }
    }
}

# Spyro in a run against the recording, matched by time: largest and final horizontal gap, when the gap
# first passed 5 units, and the frames spent creeping (0 < speed < 20 on the ground: the braking slide).
function Compare-Spyro([string] $refPath, [string] $runPath) {
    $ref = @(Read-Trace $refPath); $run = @(Read-Trace $runPath)
    $j = 0; $max = 0; $tMax = 0; $first = $null; $creep = 0; $creepRef = 0
    foreach ($r in $run) {
        while ($j + 1 -lt $ref.Count -and $ref[$j + 1].t -le $r.t) { $j++ }
        $a = $ref[$j]
        $g = [math]::Sqrt(($r.x - $a.x) * ($r.x - $a.x) + ($r.y - $a.y) * ($r.y - $a.y))
        if ($g -gt $max) { $max = $g; $tMax = $r.t }
        if ($null -eq $first -and $g -gt 5) { $first = $r.t }
        if ($r.mode -eq 1 -and $r.speed -gt 0 -and $r.speed -lt 20) { $creep += $r.dt }
    }
    foreach ($a in $ref) { if ($a.mode -eq 1 -and $a.speed -gt 0 -and $a.speed -lt 20) { $creepRef += $a.dt } }
    $last = $run[-1]; $a = $ref[-1]
    $fps = if ($run.Count -gt 1) { ($run.Count - 1) / ($last.t - $run[0].t) } else { 0 }
    '{0}: {1} rows, {2:N0} FPS; gap max {3:N1} at {4:N2} s, first >5 at {5}, final {6:N1}; creeping {7:N2} s (recording {8:N2} s); final speed {9:N1}' -f `
        (Split-Path $runPath -Leaf), $run.Count, $fps, $max, $tMax, $(if ($null -eq $first) { 'never' } else { '{0:N2} s' -f $first }),
        [math]::Sqrt(($last.x - $a.x) * ($last.x - $a.x) + ($last.y - $a.y) * ($last.y - $a.y)), $creep, $creepRef, $last.speed
}

function Newest-Run([int] $cap, [datetime] $since) {
    Get-ChildItem $probeDir -Filter "replay_${Take}_run*_*.csv" |
        Where-Object { $_.Name -notlike '*_actors.csv' -and $_.LastWriteTime -ge $since } |
        Sort-Object LastWriteTime | Select-Object -Last 1
}

$runs = [ordered]@{}
P 'state'
$level = (& $probe 'state' -Quiet) -replace '^.*?level=(\S+).*$', '$1'
if ($level -notmatch '^LS1') { P 'swap 1' 300; Start-Sleep 5 }
if ($level -ne 'LS102') { P 'travel LS102' 240; Start-Sleep 5 }
P 'state'
P 'originfollow off'
P 'origin reset'

foreach ($pass in @(
        @{ name = "unshifted $Cap"; cap = $Cap; shift = $false },
        @{ name = "rebased $Cap"; cap = $Cap; shift = $true },
        @{ name = 'rebased 30'; cap = 30; shift = $true },
        @{ name = "unshifted $Cap again"; cap = $Cap; shift = $false })) {
    "=== $($pass.name)"
    if ($pass.shift) { P 'originfollow on'; Start-Sleep 2 } else { P 'originfollow off'; P 'origin reset' }
    P 'originreport'
    $since = Get-Date
    P "replay take=$Take cap=$($pass.cap)" 300
    P 'originfollow'
    P 'originreport'
    $f = Newest-Run $pass.cap $since
    if ($f) { $runs[$pass.name] = $f.FullName; "  run file: $($f.Name)" } else { '  no run file' }
}

"=== streaming under follow mode: probe reload, travel away and back"
P 'originfollow on'
Start-Sleep 2
P 'originreport'
P 'reload' 120
Start-Sleep 2
P 'originreport'
P 'travel LS103' 240
Start-Sleep 4
P 'originreport'
P 'state'
P 'travel LS102' 240
Start-Sleep 4
P 'originreport'
P 'state'
P 'originfollow off'
P 'origin reset'
P 'originreport'

"=== Spyro against the recording ($Take, ref = 30 FPS recording)"
$refPath = Join-Path $probeDir "replay_${Take}_ref.csv"
foreach ($k in $runs.Keys) { "${k}: " + (Compare-Spyro $refPath $runs[$k]) }

"=== characters (Compare-ReplayActors -All, rams)"
& (Join-Path $PSScriptRoot '..\..\Compare-ReplayActors.ps1') -Take $Take -Class Ram -All 2>&1 | Select-Object -First 80
exit 0
