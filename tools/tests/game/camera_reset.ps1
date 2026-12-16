# Usage: the camera keeps the game's own speeds when Spyro goes away and comes back (docs/findings/charge-turn-camera.md).
#   -Away <n> times without a pawn at each cap, then level changes with -Travel LS103,LS102
#   -Regression writes "REGRESSION <cap> <check> <value> <limit> PASS|FAIL|ERROR <note>" lines
# The values at cap 30 are the game's own: the fix gives them back there.
param([string] $Caps = '30,320', [int] $Away = 6, [int] $Frames = 5, [string] $Travel = '', [switch] $Regression)
$ErrorActionPreference = 'Continue'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$probe = Join-Path $root 'tools\Invoke-Probe.ps1'
$lua = Join-Path $PSScriptRoot 'camera_reset.lua'
$inv = [Globalization.CultureInfo]::InvariantCulture

function Probe([string] $command, [int] $timeout = 20) {
    return (@(& $probe -Command $command -Timeout $timeout -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim()
}
function Read-Camera([string] $label) {
    $text = ''
    foreach ($i in 1..20) {
        $text = Probe 'eval return CAMERA_RESET.read()'
        if ($text -match 'blending=false') { break }
        Start-Sleep -Milliseconds 500
    }
    Write-Host ("{0,-26} {1}" -f $label, $text)
    if ($text -notmatch 'interp=([\d.]+) modifier=([\d.]+)') { return $null }
    return [pscustomobject]@{ Interp = [double]::Parse($Matches[1], $inv); Modifier = [double]::Parse($Matches[2], $inv) }
}
function Set-Cap([int] $cap) { $null = Probe "cap $cap"; Start-Sleep -Seconds 2 }
function Get-Fps { if ((Probe 'state') -match 'fps=([\d.]+)') { $Matches[1] } else { '?' } }

$bad = 0
function Out-Check([string] $cap, [string] $check, $value, $own, [string] $note) {
    $ok = $value -and [Math]::Abs($value - $own) -le 0.01 * $own
    if (-not $ok) { $script:bad++ }
    $line = 'REGRESSION {0} {1} {2} +-1% {3} game''s own {4}; {5}' -f $cap, $check, $value, $(if ($ok) { 'PASS' } else { 'FAIL' }), $own, $note
    if ($Regression) { Write-Output $line } else { Write-Host $line }
}

Write-Host (Probe "eval dofile([[$lua]])")
$null = Probe 'console r.VSync 0'
Set-Cap 30
$own = Read-Camera 'cap 30, start'
if (-not $own) { Write-Output 'REGRESSION - harness - - ERROR no camera to read'; exit 2 }

foreach ($cap in ($Caps -split ',' | ForEach-Object { [int] $_ })) {
    Set-Cap $cap
    $null = Read-Camera "cap $cap, before"
    $fps = Get-Fps
    for ($i = 1; $i -le $Away; $i++) {
        $null = Probe "eval CAMERA_RESET.away($Frames)"
        Start-Sleep -Milliseconds 700
        $null = Read-Camera "cap $cap, return $i"
    }
    Set-Cap 30
    $after = Read-Camera "cap 30, after $cap"
    Out-Check $cap 'centeringSpeed' $after.Interp $own.Interp "$Away returns at $fps FPS"
    Out-Check $cap 'turnModifier' $after.Modifier $own.Modifier "$Away returns at $fps FPS"
}

if ($Travel) {
    Set-Cap 320
    foreach ($level in $Travel -split ',') {
        Write-Host "travel $level`: $(Probe "travel $level" 120)"
        $null = Probe "settle level=$level timeout=40" 60
        $null = Read-Camera "cap 320, in $level"
    }
    Set-Cap 30
    $after = Read-Camera 'cap 30, after travel'
    Out-Check 320 'centeringSpeedTravel' $after.Interp $own.Interp $Travel
    Out-Check 320 'turnModifierTravel' $after.Modifier $own.Modifier $Travel
}
Write-Host "watcher error: $(Probe 'eval CAMERA_RESET.stopped = true return tostring(CAMERA_RESET.error)')"
exit ([int]($bad -gt 0))
