# Game-test script: times probe travels into Spyro 2 levels, whose entry cutscene the travel skips. Queue: -Level LS201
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
