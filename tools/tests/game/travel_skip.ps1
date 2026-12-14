# Game-test script (queue with -Level LS201): times probe travels into Spyro 2 levels, whose entry cutscene the
# travel now skips with Space while there is no pawn (tools/quicksave.lua updateTravelIntro). Before the skip the way
# into Zephyr was a fixed 32.5 s and into Summer Forest 8.8 s (docs/ini-tweaks.md). Prints each travel's time and the
# probe's travel lines (arrival, skip presses, whether a pawn existed during the cutscene).
param([string[]] $Levels = @('LS213', 'LS202', 'LS201'), [string] $Mode = '')
$probe = "$PSScriptRoot\..\..\Invoke-Probe.ps1"
. "$PSScriptRoot\..\..\Config.ps1"
$bad = 0
if ($Mode) { & $probe $Mode -Quiet | Out-Null; Write-Output "probe: $Mode" }
foreach ($l in $Levels) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $r = (@(& $probe "travel $l" -Timeout 120 2>&1 | ForEach-Object { "$_" }) -join ' ')
    $ok = $LASTEXITCODE -eq 0
    if (-not $ok) { $bad++ }
    Write-Output ("travel {0}: {1:N1} s, {2}: {3}" -f $l, $sw.Elapsed.TotalSeconds, $(if ($ok) { 'ok' } else { 'FAILED' }), $r)
    $s = (@(& $probe state -Quiet 2>&1) -join ' ')
    Write-Output "  state: $s"
}
$log = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'
Write-Output '-- probe travel lines'
Select-String -Path $log -Pattern 'travel: |igc: ' -ErrorAction SilentlyContinue | Select-Object -Last 30 | ForEach-Object { $_.Line }
exit $(if ($bad) { 1 } else { 0 })
