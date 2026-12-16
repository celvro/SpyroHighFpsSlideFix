# In-game check for tools\Sweep-ReplayCaps.ps1 on the Cloud Temples ramp beam take (docs\cap-sweep.md).
# Queue: -Level LS224. With FIX_STEP_UP on no cap should fail.
param([string] $Take = 'LS224_20261212_210309', [int] $Repeat = 2)
$ErrorActionPreference = 'Stop'
$cfg = Get-Content (Join-Path $PWD 'ue4ss\Mods\HighFpsSlidingAndJumpFix\Scripts\config.lua') -Raw
$on = $cfg -match 'FIX_STEP_UP\s*=\s*true'
Write-Output "FIX_STEP_UP in this checkout: $(if ($on) { 'on' } else { 'OFF' })"
.\tools\Invoke-Probe.ps1 state
# The beam is at t 1.6 s. Stall is the bug; the gap also grows with smooth drift.
.\tools\Sweep-ReplayCaps.ps1 -Take $Take -Window 3.5 -Metric Stall -Repeat $Repeat -Bisect -MaxBisect 3 -Timeout 120 `
    -Out (Join-Path $PWD ("build\capsweep\{0}_{1}_{2}" -f $Take, $(if ($on) { 'fixon' } else { 'fixoff' }), (Get-Date -Format 'HHmmss')))
