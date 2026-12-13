# In-game check for tools\Record-Clip.ps1 (docs\video.md): ONE clip of the Cloud Temples ramp beam take
# (docs\findings\charge-wall-stall.md, "Bevelled step edges") per request, so a request holds the game for
# about a minute (docs\gametest.md, "Keep tests short"). Queue as exclusive (OBS cannot tell game copies'
# windows apart, and the encoder should not share the machine with other games):
#   .\tools\Request-GameTest.ps1 -Script tools\tests\game\video_ls224.ps1 -Arguments '-Cap','320' -Level LS224 -Exclusive -Timeout 300
# FIX_STEP_UP is read from this checkout's config (set it before queueing). -Baseline plays the take once
# without OBS first, for the recording's frame-time cost. With FIX_STEP_UP off the stall at the beam is
# intermittent above ~126 FPS (docs\cap-sweep.md): -Attempts records again until one stalls.
# The clip goes in this test's done folder, next to its result.
param([string] $Take = 'LS224_20261212_210309', [int] $Cap = 320, [switch] $Baseline, [int] $Attempts = 1)
$ErrorActionPreference = 'Stop'
. .\tools\Config.ps1
. .\tools\GameTest.ps1
$cfg = Get-Content (Join-Path $PWD 'ue4ss\Mods\HighFpsSlidingAndJumpFix\Scripts\config.lua') -Raw
$on = $cfg -match 'FIX_STEP_UP\s*=\s*true'
$fix = if ($on) { 'fixon' } else { 'fixoff' }
Write-Output "FIX_STEP_UP in this checkout: $(if ($on) { 'on' } else { 'OFF' })"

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

$doneDir = Join-Path (Get-GameTestPath 'done') $env:SPYRO_GAMETEST_ID
for ($i = 1; $i -le $Attempts; $i++) {
    $name = if ($Attempts -gt 1) { "ls224_cap${Cap}_${fix}_$i.mp4" } else { "ls224_cap${Cap}_$fix.mp4" }
    $clipArgs = @{ Replay = $true; Take = $Take; Cap = $Cap; Out = $name; Label = "FIX_STEP_UP $(if ($on) { 'on' } else { 'off' })"; Timeout = 120 }
    if ($Baseline) { $clipArgs.Baseline = $true }
    & .\tools\Record-Clip.ps1 @clipArgs
    if ($LASTEXITCODE -ne 0) { exit 1 }
    $clip = Get-ChildItem -LiteralPath $doneDir -Filter "$([IO.Path]::GetFileNameWithoutExtension($name)).*" |
        Where-Object { $_.Extension -in '.mp4', '.mkv' } | Select-Object -First 1
    if (-not $clip) { Write-Output "no clip for $name"; exit 1 }
    $stall = Get-BeamStall $clip.FullName
    Write-Output ("{0}: stood {1} s at the beam" -f $clip.Name, $stall)
    if ($on -or $stall -gt 0.3) { break }
}
exit 0
