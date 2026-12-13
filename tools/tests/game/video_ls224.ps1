# In-game check for tools\Record-Clip.ps1 (docs\video.md); queue with
#   .\tools\Request-GameTest.ps1 -Script tools\tests\game\video_ls224.ps1 -Level LS224 -Timeout 1500
# Records the Cloud Temples ramp beam take (docs\findings\charge-wall-stall.md, "Bevelled step edges") with OBS:
# with FIX_STEP_UP on, a 30 FPS clip and a 320 FPS clip; with it off, 320 FPS clips until one stalls at the beam
# (the stall is intermittent above ~126 FPS, docs\cap-sweep.md), at most -Attempts. Every 320 clip also plays the
# take once without OBS first (-Baseline), for the recording's frame-time cost. Also checks -Start/-Stop.
# Clips go in this test's done folder, next to its result.
param([string] $Take = 'LS224_20261212_210309', [int] $Attempts = 3)
$ErrorActionPreference = 'Stop'
$cfg = Get-Content (Join-Path $PWD 'ue4ss\Mods\HighFpsSlidingAndJumpFix\Scripts\config.lua') -Raw
$on = $cfg -match 'FIX_STEP_UP\s*=\s*true'
$fix = if ($on) { 'fixon' } else { 'fixoff' }
Write-Output "FIX_STEP_UP in this checkout: $(if ($on) { 'on' } else { 'OFF' })"
.\tools\Invoke-Probe.ps1 state

# Seconds Spyro stood (speed < 20) between replay time 1.4 and 3.5 s: the beam is at 1.6 s, and the 30 FPS
# run charges on through that whole span.
function Get-BeamStall([string] $clip) {
    $meta = Get-Content -LiteralPath "$clip.json" -Raw | ConvertFrom-Json
    if (-not $meta.trace -or -not (Test-Path -LiteralPath $meta.trace)) { return $null }
    $stood = 0.0
    foreach ($row in (Import-Csv -LiteralPath $meta.trace)) {
        $t = [double]$row.t
        if ($t -ge 1.4 -and $t -le 3.5 -and [double]$row.speed -lt 20) { $stood += [double]$row.dt }
    }
    return [math]::Round($stood, 2)
}

$failed = 0
function Save-Clip([int] $cap, [string] $name, [switch] $Baseline) {
    $label = "FIX_STEP_UP $(if ($on) { 'on' } else { 'off' })"
    $clipArgs = @{ Replay = $true; Take = $Take; Cap = $cap; Out = $name; Label = $label; Timeout = 300 }
    if ($Baseline) { $clipArgs.Baseline = $true }
    & .\tools\Record-Clip.ps1 @clipArgs
    if ($LASTEXITCODE -ne 0) { $script:failed++ }
    $doneDir = Join-Path (Get-GameTestPath 'done') $env:SPYRO_GAMETEST_ID
    $clip = Get-ChildItem -LiteralPath $doneDir -Filter "$([IO.Path]::GetFileNameWithoutExtension($name)).*" |
        Where-Object { $_.Extension -in '.mp4', '.mkv' } | Select-Object -First 1
    if (-not $clip) { Write-Output "no clip for $name"; $script:failed++; $script:lastStall = $null; return }
    $stall = Get-BeamStall $clip.FullName
    Write-Output ("{0}: stood {1} s at the beam" -f $clip.Name, $stall)
    $script:lastStall = $stall
}
. .\tools\Config.ps1
. .\tools\GameTest.ps1

# -Start / -Stop by hand: two seconds of whatever is on screen.
& .\tools\Record-Clip.ps1 -Start -Out "manual_$fix.mp4" -Label 'Start/Stop check'
Start-Sleep -Seconds 2
& .\tools\Record-Clip.ps1 -Stop
if ($LASTEXITCODE -ne 0) { $failed++ }

if ($on) {
    Save-Clip 30 "ls224_cap30_$fix.mp4"
    Save-Clip 320 "ls224_cap320_$fix.mp4" -Baseline
} else {
    for ($i = 1; $i -le $Attempts; $i++) {
        Save-Clip 320 ("ls224_cap320_{0}_{1}.mp4" -f $fix, $i) -Baseline
        if ($script:lastStall -gt 0.3) { Write-Output "attempt $i stalled at the beam"; break }
    }
}
if ($failed) { Write-Output "$failed step(s) failed"; exit 1 }
exit 0
