# Game-test script: Sparx's top-down shooter level at 30 FPS and a high cap (docs/findings/char-sparx.md).
# Queue with the level: tools\Request-GameTest.ps1 -Script tools\tests\game\char_sparx.ps1 -Level LS309 [-HighCap|-Exclusive]
#
# Gets to Sparx like a player (the level opens with a conversation, then hands control from Spyro to Sparx):
# the probe's `settle` presses through cutscenes and text boxes with real keys, and a real Space is tapped
# until the pawn is Sparx. Then tools/sparxtest.lua (loaded through eval, so main.lua is untouched) plays
# the same scripted inputs at each cap and prints its summary; CSVs and dumps are copied to build\sparx\.
param([string] $Caps = '30,320', [switch] $InfoOnly, [int] $Repeat = 1, [string] $Powerups = '', [switch] $SkipFull, [double] $Tolerance = 0.04)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\..\Config.ps1')
$probe = Join-Path $PSScriptRoot '..\..\Invoke-Probe.ps1'
$started = Get-Date
$helper = (Resolve-Path (Join-Path $PSScriptRoot 'sparx_keys.ps1')).Path -replace '\\', '/'

function Invoke-P([string] $command, [int] $timeout = 30) {
    $out = & $probe $command -Timeout $timeout 2>&1 | Out-String
    return $out.Trim()
}

$pawnLua = 'eval local p = UEHelpers.GetPlayerController().Pawn; return (p and p:IsValid()) and p:GetClass():GetFName():ToString() or "none"'
$class = ''
$deadline = (Get-Date).AddSeconds(150)
while ((Get-Date) -lt $deadline) {
    $class = Invoke-P $pawnLua 15
    if ($class -match 'Sparx') { break }
    Write-Host "pawn: $class; settling"
    Write-Host (Invoke-P 'settle quiet=1 timeout=20' 30)
    $class = Invoke-P $pawnLua 15
    if ($class -match 'Sparx') { break }
    # Continue / skip like a player: a real Space (Jump, UI_Confirm, SkipCutscene).
    Invoke-P 'eval local k = require("lib.realkeys"); k.start(); return tostring(k.tap(32))' 10 | Out-Null
    Start-Sleep -Milliseconds 700
}
Write-Host "pawn: $class after $([int]((Get-Date) - $started).TotalSeconds) s"
if ($class -notmatch 'Sparx') { Write-Host 'never became Sparx'; exit 1 }
Start-Sleep -Seconds 1

Write-Host (Invoke-P 'eval require("tools.sparxtest"); return "loaded"' 15)
Write-Host '== info'
Write-Host (Invoke-P 'sparx info' 30)
Write-Host (Invoke-P 'sparx home' 15)

if (-not $InfoOnly) {
    # Full mode costs ~40 FPS at a high cap; replay mode keeps the command channel and the Sparx top-up, and
    # this test's loop runs on its own (tools/sparxtest.lua), so every run is in replay mode, at every cap alike.
    Write-Host (Invoke-P 'mode replay actors=off' 15)
    $intervals = @()
    for ($i = 1; $i -le $Repeat -and -not $SkipFull; $i++) {
        foreach ($cap in ($Caps -split ',')) {
            Invoke-P "cap $cap" 15 | Out-Null
            Start-Sleep -Milliseconds 800
            Write-Host "== cap $cap (pass $i)"
            $out = Invoke-P "sparx run label=p$i helper=$helper" 150
            Write-Host $out
            if ($out -match 'mean interval ([\d.]+) s') { $intervals += ,@([int]$cap, [double]$Matches[1]) }
        }
    }
    # Power-up weapons (-Powerups Sweeper,Rocket,Ricochet): picked up at each cap, then fire held.
    foreach ($name in ($Powerups -split ',' | Where-Object { $_ })) {
        foreach ($cap in ($Caps -split ',')) {
            Invoke-P "cap $cap" 15 | Out-Null
            Start-Sleep -Milliseconds 500
            Write-Host "== $name, cap $cap"
            Write-Host (Invoke-P "sparx powerup $name" 15)
            Start-Sleep -Milliseconds 500
            Write-Host (Invoke-P "sparx run script=fire label=$name helper=$helper" 120)
        }
    }
    Invoke-P 'cap 30' 15 | Out-Null
    Write-Host (Invoke-P 'mode full' 15)
}

# Pass/fail (the regression check for fixes/sparxshot.lua): the held-fire spacing at every other cap
# within $Tolerance of the 30 FPS one (unfixed: 0.1667 at 30, 0.127 at ~230 FPS).
$exitCode = 0
if (-not $InfoOnly -and -not $SkipFull) {
    $ref = $intervals | Where-Object { $_[0] -eq 30 } | Select-Object -First 1
    if (-not $ref) { Write-Host 'CHECK: no 30 FPS interval'; $exitCode = 1 }
    foreach ($x in $intervals | Where-Object { $_[0] -ne 30 }) {
        $diff = ($x[1] - $ref[1]) / $ref[1]
        $verdict = if ([Math]::Abs($diff) -le $Tolerance) { 'PASS' } else { 'FAIL'; $exitCode = 1 }
        Write-Host ("CHECK held-fire spacing cap {0}: {1:0.0000} s vs {2:0.0000} at 30 ({3:+0.0%;-0.0%}) {4}" -f $x[0], $x[1], $ref[1], $diff, $verdict)
    }
}

$dest = Join-Path (Get-Location) 'build\sparx'
New-Item -ItemType Directory -Force $dest | Out-Null
Get-ChildItem $ProbeDir -File | Where-Object {
    $_.LastWriteTime -gt $started -and ($_.Name -like 'sparx_*.csv' -or $_.Name -like 'camdump_*sparx*.txt')
} | ForEach-Object { Copy-Item $_.FullName $dest -Force; Write-Host "copied $($_.Name)" }
exit $exitCode
