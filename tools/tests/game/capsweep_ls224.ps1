# In-game check for tools\Sweep-ReplayCaps.ps1 (queue with tools\Request-GameTest.ps1 -Level LS224).
# Sweeps the Cloud Temples ramp beam take (docs\findings\charge-wall-stall.md, "Bevelled step edges")
# over the default caps, twice per cap, bisecting the threshold. With FIX_STEP_UP on no cap should fail;
# with it off the sweep stalls in some runs from ~126 FPS (docs\cap-sweep.md). Prints which way the deployed config has it.
param([string] $Take = 'LS224_20261212_210309', [int] $Repeat = 2)
$ErrorActionPreference = 'Stop'
$cfg = Get-Content (Join-Path $PWD 'ue4ss\Mods\HighFpsSlidingAndJumpFix\Scripts\config.lua') -Raw
$on = $cfg -match 'FIX_STEP_UP\s*=\s*true'
Write-Output "FIX_STEP_UP in this checkout: $(if ($on) { 'on' } else { 'OFF' })"
.\tools\Invoke-Probe.ps1 state
# The beam is at t 1.6 s. Stall (Spyro standing while the 30 FPS run moves) is the bug; the gap also grows with smooth drift.
.\tools\Sweep-ReplayCaps.ps1 -Take $Take -Window 3.5 -Metric Stall -Repeat $Repeat -Bisect -MaxBisect 3 -Timeout 120 `
    -Out (Join-Path $PWD ("build\capsweep\{0}_{1}_{2}" -f $Take, $(if ($on) { 'fixon' } else { 'fixoff' }), (Get-Date -Format 'HHmmss')))
