# In-game check for tools\Sweep-ReplayCaps.ps1 (queue with tools\Request-GameTest.ps1 -Level LS224).
# Sweeps the Cloud Temples ramp beam take (docs\findings\charge-wall-stall.md, "Bevelled step edges")
# over the default caps, twice per cap, bisecting the threshold. With FIX_STEP_UP on no cap should fail;
# with it off the sweep should fail from around 180-240 FPS. Prints which way the deployed config has it.
param([string] $Take = 'LS224_20261212_210309', [int] $Repeat = 2)
$ErrorActionPreference = 'Stop'
$cfg = Get-Content (Join-Path $PWD 'ue4ss\Mods\HighFpsSlidingAndJumpFix\Scripts\config.lua') -Raw
$on = $cfg -match 'FIX_STEP_UP\s*=\s*true'
Write-Output "FIX_STEP_UP in this checkout: $(if ($on) { 'on' } else { 'OFF' })"
.\tools\Invoke-Probe.ps1 state
# The beam is at t 1.6 s; the path to 3.5 s matched 30 FPS within ~15 units with the fix (charge-wall-stall.md).
.\tools\Sweep-ReplayCaps.ps1 -Take $Take -Window 3.5 -Metric Gap -Threshold 25 -Repeat $Repeat -Bisect -MaxBisect 3 -Timeout 120 `
    -Out (Join-Path $PWD ("build\capsweep\{0}_{1}_{2}" -f $Take, $(if ($on) { 'fixon' } else { 'fixoff' }), (Get-Date -Format 'HHmmss')))
