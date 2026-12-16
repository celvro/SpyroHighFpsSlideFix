# Game-test script: Sgt. Byrd's basic moves at 30 and a high cap (char_byrd.lua). Queue: -Level LS315 -HighCap or -Exclusive.
# CSVs go to build\charbyrd\<stamp>\; compare with char_byrd_compare.ps1 -Dir <that folder>.
param([string] $Caps = '30,320', [string] $Character = 'SgtByrd')
$ErrorActionPreference = 'Stop'
$probe = Join-Path $PSScriptRoot '..\..\Invoke-Probe.ps1'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$out = Join-Path $root ("build\charbyrd\" + (Get-Date -Format 'yyyyMMdd_HHmmss'))
New-Item -ItemType Directory -Force $out | Out-Null

function Probe([string] $line, [int] $timeout = 30) {
    $text = & $probe $line -Timeout $timeout 2>&1 | Out-String
    $code = $LASTEXITCODE
    Write-Host ("> {0}  [{1}]`n  {2}" -f $line, $code, $text.Trim())
    return @{ Code = $code; Text = $text.Trim() }
}

Probe 'settle timeout=60' 80 | Out-Null
Probe 'state' | Out-Null
$who = Probe 'play-as'
if ($who.Text -notmatch 'Byrd') {
    $r = Probe "play-as $Character" 60
    if ($r.Code -ne 0) { Write-Host 'FAIL: could not switch to Byrd'; exit 1 }
}
Probe 'settle quiet=2 timeout=60' 80 | Out-Null
$who = Probe 'play-as'
if ($who.Text -notmatch 'Byrd') { Write-Host 'FAIL: Byrd is not playing'; exit 1 }
Probe 'state' | Out-Null

$lua = (Join-Path $PSScriptRoot 'char_byrd.lua') -replace '\\', '/'
$r = Probe "eval dofile([[$lua]])"
if ($r.Code -ne 0) { Write-Host 'FAIL: char_byrd.lua did not load'; exit 1 }
$homeR = Probe 'byrd-home'
if ($homeR.Code -ne 0) { exit 1 }

# Warm-up: the first walk forward runs into a one-time talk trigger; walk it once so every measured run starts alike.
Probe 'cap 30' | Out-Null
Probe 'byrd-run tag=warmup len=4' 60 | Out-Null
Probe 'settle quiet=2 timeout=60' 80 | Out-Null

$failed = $false
foreach ($cap in ($Caps -split ',')) {
    if ([int]$cap -gt 60) { Probe 'mode replay actors=off' | Out-Null }
    Probe "cap $cap" | Out-Null
    Start-Sleep -Milliseconds 500
    $r = Probe "byrd-run tag=cap$cap" 120
    if ([int]$cap -gt 60) { Probe 'mode full' | Out-Null }
    if ($r.Text -match 'fps=(\d+(\.\d+)?)') { Write-Host ("cap {0}: reached {1} FPS" -f $cap, $Matches[1]) }
    if ($r.Code -ne 0) { $failed = $true; continue }
    # every run must start facing the home heading
    if ($r.Text -match ' yaw=(-?\d+(\.\d+)?)') {
        $startYaw = [double]$Matches[1]
        if ($homeR.Text -match ' yaw (-?\d+(\.\d+)?)') {
            $off = [math]::Abs(((($startYaw - [double]$Matches[1]) + 540) % 360) - 180)
            if ($off -gt 1) { Write-Host ("FAIL: cap {0} started at yaw {1}, {2:N1} deg off home" -f $cap, $startYaw, $off); $failed = $true }
        }
    }
    foreach ($key in 'main', 'rockets') {
        if ($r.Text -match "$key=(.+?\.csv)") {
            Copy-Item -LiteralPath $Matches[1] -Destination (Join-Path $out ("cap{0}_{1}.csv" -f $cap, $key)) -Force
        }
    }
    Set-Content -LiteralPath (Join-Path $out "cap${cap}_done.txt") -Value $r.Text -Encoding ascii
}
Set-Content -LiteralPath (Join-Path $out 'home.txt') -Value $homeR.Text -Encoding ascii
Probe 'cap 30' | Out-Null
Write-Host "CSV folder: $out"
if (Test-Path (Join-Path $PSScriptRoot 'char_byrd_compare.ps1')) {
    & (Join-Path $PSScriptRoot 'char_byrd_compare.ps1') -Dir $out
}
if ($failed) { exit 1 }
exit 0
