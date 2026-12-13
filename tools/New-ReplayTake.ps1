<#
.SYNOPSIS
    Writes a hand-written level replay take (replay_<id>_inputs.csv) from a short segment script, for
    regression entries the automation can play without a person (docs/regressions.md).

.DESCRIPTION
    A take is one input row per frame at -Cap (tools/replay.lua's loadTake reads it). The script is a list
    of segments separated by ';', each "<seconds>[:<input>,<input>...]": the inputs hold for that long.

        lx=<-1..1> ly=<-1..1>   left stick (also written as the raw stick rlx/rly the walking reads)
        rx=<-1..1> ry=<-1..1>   right stick (rx is what mouse charge steering reads)
        jump charge flame       buttons held
        cyaw=<deg>              camera heading from here on (absolute)
        cturn=<deg/s>           camera heading turning at this rate during the segment

    Example: '1; 2:ly=1,charge; 0.5; 2:ly=1,lx=1,charge' stands 1 s, charges forward 2 s, stops 0.5 s, then
    charges turning right at full lock for 2 s.

    The camera heading is written on every row (the replay sets it each frame unless the game turns the
    camera itself), so the stick's world direction is fixed by -CamYaw. -FreeCamera leaves the camera
    columns out: the game's own camera runs, as in takes recorded before 2026-11-16.

    The take goes to tools\takes\ (with -Out elsewhere); Test-Regressions.ps1 copies takes from there into
    the probe folder and adds them to replay_takes.txt. A hand-written take has no recording
    (_ref.csv): Test-Regressions.ps1 -SeedRef keeps the first 30 FPS run as the recording.

.EXAMPLE
    .\tools\New-ReplayTake.ps1 -Id LS102_20261213_000001 -Origin -300000,-300000 -Start -1597.8,2183.8,329.5 `
        -Yaw -90 -Script '1; 3:ly=1,charge'
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^LS\d{3}_\d{8}_\d{6}$')] [string] $Id,
    [Parameter(Mandatory)] [double[]] $Origin,
    [Parameter(Mandatory)] [double[]] $Start,
    [Parameter(Mandatory)] [double] $Yaw,
    [Parameter(Mandatory)] [string] $Script,
    [double] $CamYaw = [double]::NaN,
    [double] $CamPitch = -9.0,
    [int] $Cap = 30,
    [string] $Char = 'BP_CPS1999_Playable_C',
    [switch] $FreeCamera,
    [string] $Out
)
$ErrorActionPreference = 'Stop'
$inv = [Globalization.CultureInfo]::InvariantCulture
function F([double] $v, [string] $f = '0.00000') { $v.ToString($f, $inv) }
if ($Origin.Count -ne 2) { throw '-Origin x,y' }
if ($Start.Count -ne 3) { throw '-Start x,y,z (level-relative)' }
if ([double]::IsNaN($CamYaw)) { $CamYaw = $Yaw }
if (-not $Out) { $Out = Join-Path $PSScriptRoot 'takes' }
New-Item -ItemType Directory -Force $Out | Out-Null

$lines = [Collections.Generic.List[string]]::new()
$lines.Add(('# v1|level={0}|cap={1}|origin={2},{3}|start={4},{5},{6}|rot=0.000,{7},0.000|ctrl={8},{9}|char={10}|handwritten=1' -f
    $Id.Substring(0, 5), $Cap, (F $Origin[0] '0.0'), (F $Origin[1] '0.0'), (F $Start[0] '0.000'), (F $Start[1] '0.000'),
    (F $Start[2] '0.000'), (F $Yaw '0.000'), (F $CamPitch '0.000'), (F $CamYaw '0.000'), $Char))
$lines.Add('t,lx,ly,rx,ry,tl,tr,jump,charge,flame,shoulderL,shoulderR,triggerL,triggerR,rlx,rly,cpitch,cyaw')

$frame = 0; $cam = $CamYaw
foreach ($seg in ($Script -split ';' | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
    $parts = $seg -split ':', 2
    $secs = [double]::Parse($parts[0].Trim(), $inv)
    $in = @{ lx = 0.0; ly = 0.0; rx = 0.0; ry = 0.0; jump = 0; charge = 0; flame = 0; cturn = 0.0 }
    if ($parts.Count -gt 1) {
        foreach ($tok in ($parts[1] -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
            if ($tok -match '^(\w+)=(.+)$') {
                $k = $Matches[1]; $v = [double]::Parse($Matches[2], $inv)
                if ($k -eq 'cyaw') { $cam = $v } elseif ($in.ContainsKey($k)) { $in[$k] = $v } else { throw "unknown input '$k' in '$seg'" }
            } elseif (@('jump', 'charge', 'flame') -contains $tok) { $in[$tok] = 1 }
            else { throw "unknown input '$tok' in '$seg'" }
        }
    }
    $n = [int][Math]::Round($secs * $Cap)
    for ($i = 0; $i -lt $n; $i++) {
        $row = '{0},{1},{2},{3},{4},0,0,{5},{6},{7},0,0,0,0,{1},{2}' -f (F ($frame / $Cap)), (F $in.lx '0.0000'), (F $in.ly '0.0000'),
            (F $in.rx '0.0000'), (F $in.ry '0.0000'), $in.jump, $in.charge, $in.flame
        if (-not $FreeCamera) { $row += ',{0},{1}' -f (F $CamPitch), (F $cam) }
        $lines.Add($row)
        $cam += $in.cturn / $Cap
        $frame++
    }
}
$path = Join-Path $Out "replay_${Id}_inputs.csv"
[IO.File]::WriteAllLines($path, [string[]]$lines, [Text.UTF8Encoding]::new($false))
Write-Output ("{0}: {1} rows, {2:0.0} s" -f $path, $frame, ($frame / $Cap))
