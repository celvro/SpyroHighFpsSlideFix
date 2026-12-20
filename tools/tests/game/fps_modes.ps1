<#
.SYNOPSIS
    Game-test script (queue -Exclusive -Main -Level <the character's level>): why a character test at cap 320 falls short.
    Uncapped and standing, each probe mode at the level start and in the sky test room, then one charseq walk.
.DESCRIPTION
    Framerate from two probe pings $Seconds apart (frames over wall time), so it needs no PresentMon.
    Prints "FPSMODE <where> <mode> fps=<n>" lines; docs/findings/frame-rate-ceiling.md.
.EXAMPLE
    .\tools\Request-GameTest.ps1 -Script tools\tests\game\fps_modes.ps1 -Level LS301 -Exclusive -Main -Arguments @('-Character','Spyro')
#>
param([ValidateSet('Bentley', 'Agent9', 'Sheila', 'SgtByrd', 'Sparx', 'Spyro')] [string] $Character = 'Spyro', [int] $Seconds = 5)
. (Join-Path $PSScriptRoot 'Sp3Char.ps1')
$level = @{ Bentley = 'LS324'; Agent9 = 'LS333'; Sheila = 'LS306'; SgtByrd = 'LS315'; Sparx = 'LS309'; Spyro = 'LS301' }[$Character]
Initialize-Sp3Char -Family $Character -Level $level
$modes = 'off', 'replay actors=off', 'replay actors=on', 'full'

function Get-Frame { if ((Invoke-P 'ping') -match 'frame=(\d+)') { [long] $Matches[1] } else { $null } }
function Measure-Fps([string] $where, [string] $mode) {
    Invoke-P "mode $mode" | Out-Null
    Start-Sleep -Seconds 1
    $f0 = Get-Frame; $t0 = [Diagnostics.Stopwatch]::StartNew()
    Start-Sleep -Seconds $Seconds
    $f1 = Get-Frame; $secs = $t0.Elapsed.TotalSeconds
    $fps = if ($null -ne $f0 -and $null -ne $f1) { ($f1 - $f0) / $secs } else { 0 }
    Write-Host ('FPSMODE {0,-6} {1,-18} fps={2:F0}' -f $where, $mode, $fps)
}

$err = Enter-Sp3Character
if ($err) { Write-Host "setup: $err"; exit 1 }
Write-Host (Invoke-P "wait $(($modes.Count * ($Seconds + 2)) * 2 + 30) standing uncapped to measure each probe mode")
Invoke-P 'cap 0' | Out-Null
try {
    foreach ($m in $modes) { Measure-Fps 'level' $m }
    Write-Host (Invoke-Eval "require('tools.charbentley'); return 'charseq loaded'")
    $err = Enter-Sp3Room
    if ($err) { Write-Host "room: $err"; exit 1 }
    foreach ($m in $modes) { Measure-Fps 'room' $m }
    Invoke-P 'mode replay actors=off' | Out-Null
    if (Reset-Sp3Home) {
        $text = Invoke-P 'charseq name=fpsmodes keys=0:dW,1:uW,2:end wait=1 yaw=30' 90
        $fps = if ($text -match 'fps=(\d+(\.\d+)?)') { $Matches[1] } else { '?' }
        Write-Host "FPSMODE walk   replay actors=off  fps=$fps  ($text)"
    }
} finally {
    Invoke-P 'cap 30' | Out-Null
    Invoke-P 'mode full' | Out-Null
}
