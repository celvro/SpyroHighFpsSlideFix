# In-game check for tools\Record-Clip.ps1: one clip of the Cloud Temples ramp beam take (docs\video.md). Queue: -Level LS224 -Exclusive -Timeout 300.
# -Baseline plays the take once without recording first. -Attempts records again until one stalls (with FIX_STEP_UP off the stall is intermittent).
param([string] $Take = 'LS224_20261212_210309', [int] $Cap = 320, [switch] $Baseline, [int] $Attempts = 1)
$ErrorActionPreference = 'Stop'
. .\tools\Config.ps1
. .\tools\GameTest.ps1
$cfg = Get-Content (Join-Path $PWD 'ue4ss\Mods\HighFpsSlidingAndJumpFix\Scripts\config.lua') -Raw
$on = $cfg -match 'FIX_STEP_UP\s*=\s*true'
$fix = if ($on) { 'fixon' } else { 'fixoff' }
Write-Output "FIX_STEP_UP in this checkout: $(if ($on) { 'on' } else { 'OFF' })"

# Seconds Spyro stood (speed < 20) between replay time 1.4 and 3.5 s: the beam is at 1.6 s, and the 30 FPS run never stops there.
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
