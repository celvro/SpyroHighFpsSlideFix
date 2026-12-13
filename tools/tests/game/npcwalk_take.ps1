# Game-test script (npcwalk generalization): records a short 30 FPS take next to one character, so its
# moves from rest can be replayed at 30 and at a high cap (tools\Compare-ReplayActors.ps1).
#
# Spyro is teleported -Distance units from the character (on the side of the level start, where he stood),
# facing it, the cap set to 30, then the take records -Seconds: optionally holding W (real key events, as
# a player) for the first -Walk seconds. With -Replay, it replays the new take at each cap listed and prints
# the actor comparison for -Target.
#
#   Request-GameTest.ps1 -Script tools\tests\game\npcwalk_take.ps1 -Exclusive -Arguments 'LS302,Spearmen,1200,15,1.5'
param(
    [Parameter(Mandatory)] [string] $Target,   # character name or class text (probe `characters <text>`)
    [double] $Distance = 700,
    [double] $Seconds = 12,
    [double] $Walk = 0,
    [string] $Replay = '30,320,320',          # caps to replay at afterwards (queue -Exclusive for high caps)
    [string] $Pick = '',                      # a particular character's name; default the nearest
    [string] $Level = ''                      # travel here first (npcwalk_go.ps1); queue without -Level
)
$ErrorActionPreference = 'Stop'
# The coordinator hands a bash-quoted argument list over as one comma string: 'Spearmen,1200,15,1.5'.
if ($Target -match ',') {
    $parts = $Target -split ','
    if ($parts[0] -match '^LS\d{3}$') { $Level = $parts[0]; $parts = $parts[1..($parts.Count - 1)] }
    $Target = $parts[0]
    if ($parts.Count -gt 1) { $Distance = [double]$parts[1] }
    if ($parts.Count -gt 2) { $Seconds = [double]$parts[2] }
    if ($parts.Count -gt 3) { $Walk = [double]$parts[3] }
    if ($parts.Count -gt 4) { $Replay = ($parts[4..($parts.Count - 1)] | Where-Object { $_ -notmatch '^[A-Za-z]' }) -join ',' }
}
$probe = "$PSScriptRoot\..\..\Invoke-Probe.ps1"
function P([string] $command, [int] $timeout = 60) {
    $out = & $probe $command -Timeout $timeout 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { throw "probe '$command' -> exit $LASTEXITCODE $($out.Trim())" }
    return $out.Trim()
}

. "$PSScriptRoot\npcwalk_go.ps1"
if ($Level) { Go-Level $Level }
Wait-Settled 90
$state = P 'state'
Write-Host $state
if ($state -notmatch 'rel=(-?[\d.]+),(-?[\d.]+),(-?[\d.]+)') { throw "no rel= in state" }
$sx = [double]$Matches[1]; $sy = [double]$Matches[2]

$list = P "characters $Target"
Write-Host $list
$chars = foreach ($line in $list -split "`n") {
    if ($line -match '^(\S+) (\S+) rel=(-?[\d.]+),(-?[\d.]+),(-?[\d.]+) dist=([\d.]+)') {
        [pscustomobject]@{ Name = $Matches[1]; Class = $Matches[2]; X = [double]$Matches[3]; Y = [double]$Matches[4]; Z = [double]$Matches[5]; Dist = [double]$Matches[6] }
    }
}
$c = if ($Pick) { $chars | Where-Object Name -eq $Pick | Select-Object -First 1 } else { $chars | Sort-Object Dist | Select-Object -First 1 }
if (-not $c) { throw "no character matches $Target" }
# Stand on the line from the character to where Spyro is now (open ground he walked over), facing it.
$dx = $sx - $c.X; $dy = $sy - $c.Y
$len = [math]::Max([math]::Sqrt($dx * $dx + $dy * $dy), 1)
$step = [math]::Min($Distance, $len); $tx = $c.X + $dx / $len * $step; $ty = $c.Y + $dy / $len * $step
$yaw = [math]::Atan2(-$dy, -$dx) * 180 / [math]::PI
Write-Host ("target {0} ({1}) at rel {2:0},{3:0},{4:0}; Spyro to {5:0},{6:0} yaw {7:0}" -f $c.Name, $c.Class, $c.X, $c.Y, $c.Z, $tx, $ty, $yaw)
P ("teleport {0:0} {1:0} {2:0} yaw={3:0} rel" -f $tx, $ty, ($c.Z + 60), $yaw) | Write-Host
# Point the camera the same way, so W walks toward the character.
P ("eval pc:SetControlRotation({{ Pitch = -10, Yaw = {0:0}, Roll = 0 }}); return true" -f $yaw) | Out-Null
P 'cap 30' | Out-Null
# Let him land and the area stream in: recording starts with a level reset onto this spot, which gives up
# if he is still falling ("never settled on the start spot").
for ($i = 0; $i -lt 20; $i++) {
    Start-Sleep -Milliseconds 500
    if ((P 'state') -match 'speed=0\.0 vz=0\.0 mode=(Nav)?Walking') { break }
}
Wait-Settled 30

if ($Walk -gt 0) {
    P "eval local k = require('lib.realkeys'); k.start(); return k.ready()" | Out-Null
    for ($i = 0; $i -lt 20; $i++) {
        if ((P "eval return require('lib.realkeys').ready()") -match 'true') { break }
        Start-Sleep -Milliseconds 500
    }
}
P 'replay-record start' | Write-Host
if ($Walk -gt 0) {
    P "eval return require('lib.realkeys').down(87)" | Out-Null   # W
    Start-Sleep -Milliseconds ([int]($Walk * 1000))
    P "eval return require('lib.realkeys').up(87)" | Out-Null
    P 'state' | Write-Host
}
Start-Sleep -Milliseconds ([int](($Seconds - $Walk) * 1000))
$stop = P 'replay-record stop'
Write-Host $stop
if ($stop -notmatch '(LS\d{3}_\d{8}_\d{6})') { throw "no take id in '$stop'" }
$take = $Matches[1]
Write-Host "TAKE $take"

foreach ($cap in ($Replay -split ',' | Where-Object { $_ })) {
    P "replay take=$take cap=$cap" 300 | Write-Host
}
if ($Replay) {
    & "$PSScriptRoot\..\..\Compare-ReplayActors.ps1" -Take $take -Class $Target -All 2>&1 | Out-Host
}
exit 0
