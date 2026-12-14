# Game-test script for the Sgt. Byrd jump ramp fix (fixes/byrdjump.lua, docs/findings/char-byrd.md). Queue it
# with -Level LS315 -Exclusive. Plays char_byrd.lua's `sched=jump` (two 0.1 s Space taps and a 1 s hold, real keys)
# once per cap and prints each jump's rise, the framerate reached, and the gap to 30 FPS. The fix's switch is read
# from this checkout's config.lua (deployed by the coordinator), so a fix-off run is the same request with
# FIX_BYRD_JUMP_RAMP = false. -Clip also records the schedule at 30 and at the highest cap through OBS
# (tools/Record-Clip.ps1 -Start/-Stop, after the measured runs: recording costs frame time).
# Exit 1 with -Expect on|off when the high caps do not match (on) or do not miss (off) 30 FPS by -Tolerance %;
# exit 2 when the harness failed (Byrd not playing, a run that did not finish): an ERROR, not a FAIL.
param([string] $Caps = '30,120,320', [Alias('Video')] [switch] $Clip, [ValidateSet('', 'on', 'off')] [string] $Expect = '',
    [double] $Tolerance = 2.0, [switch] $Regression)
$ErrorActionPreference = 'Stop'
# -Regression (tools/Test-Regressions.ps1, entry byrd-jump): judge as -Expect on and write one
# "REGRESSION <cap> <check> <value> <limit> PASS|FAIL|ERROR <note>" line per jump and high cap to the output
if ($Regression) { $Expect = 'on' }
function Write-Regression([string] $cap, [string] $check, [string] $value, [string] $limit, [string] $result, [string] $note) {
    if ($Regression) { Write-Output ("REGRESSION {0} {1} {2} {3} {4} {5}" -f $cap, $check, $value, $limit, $result, $note) }
}
$probe = Join-Path $PSScriptRoot '..\..\Invoke-Probe.ps1'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$out = Join-Path $root "build\charbyrd\jump_$stamp"
New-Item -ItemType Directory -Force $out | Out-Null
$inv = [Globalization.CultureInfo]::InvariantCulture

function Probe([string] $line, [int] $timeout = 30) {
    $text = & $probe $line -Timeout $timeout 2>&1 | Out-String
    $code = $LASTEXITCODE
    Write-Host ("> {0}  [{1}]`n  {2}" -f $line, $code, $text.Trim())
    return @{ Code = $code; Text = $text.Trim() }
}

$config = Get-Content (Join-Path $root 'ue4ss\Mods\HighFpsSlidingAndJumpFix\Scripts\config.lua') -Raw
$fixOn = $config -match 'FIX_BYRD_JUMP_RAMP\s*=\s*true'
Write-Host ("FIX_BYRD_JUMP_RAMP = {0}" -f $(if ($fixOn) { 'true' } else { 'false' }))

Probe 'settle timeout=60' 80 | Out-Null
$who = Probe 'play-as'
if ($who.Text -notmatch 'Byrd') {
    Probe 'play-as SgtByrd' 60 | Out-Null
    Probe 'settle quiet=2 timeout=60' 80 | Out-Null
    $who = Probe 'play-as'
}
if ($who.Text -notmatch 'Byrd') { Write-Host 'ERROR: Byrd is not playing'; Write-Regression '-' 'harness' '-' '-' 'ERROR' 'Byrd is not playing'; exit 2 }
$lua = (Join-Path $PSScriptRoot 'char_byrd.lua') -replace '\\', '/'
if ((Probe "eval dofile([[$lua]])").Code -ne 0) { Write-Host 'ERROR: char_byrd.lua did not load'; Write-Regression '-' 'harness' '-' '-' 'ERROR' 'char_byrd.lua did not load'; exit 2 }
if ((Probe 'byrd-home').Code -ne 0) { Write-Regression '-' 'harness' '-' '-' 'ERROR' 'byrd-home failed'; exit 2 }

# each jump's rise: highest z in its window minus z at the window's start (Byrd stands on the start between them)
$windows = @(@{ name = 'tap 1'; a = 1.0; b = 4.0 }, @{ name = 'tap 2'; a = 4.0; b = 7.0 }, @{ name = 'hold 1 s'; a = 7.0; b = 10.0 })
function Measure-Jumps([string] $csv) {
    $rows = @(Import-Csv -LiteralPath $csv | ForEach-Object {
            [pscustomobject]@{ t = [double]::Parse($_.t, $inv); z = [double]::Parse($_.z, $inv); vz = [double]::Parse($_.vz, $inv) } })
    $res = [ordered]@{ fps = $rows.Count / $rows[-1].t }
    foreach ($w in $windows) {
        $seg = @($rows | Where-Object { $_.t -ge $w.a -and $_.t -lt $w.b })
        $base = ($rows | Where-Object { $_.t -lt $w.a } | Select-Object -Last 1).z
        $res[$w.name] = ($seg | Measure-Object z -Maximum).Maximum - $base
        $res[$w.name + ' first vz'] = ($seg | Where-Object { $_.vz -gt 1 } | Select-Object -First 1).vz
    }
    return $res
}

function Run-Cap([int] $cap, [string] $tag) {
    if ($cap -gt 60) { Probe 'mode replay actors=off' | Out-Null }
    Probe "cap $cap" | Out-Null
    Start-Sleep -Milliseconds 500
    $r = Probe "byrd-run sched=jump tag=$tag" 60
    if ($cap -gt 60) { Probe 'mode full' | Out-Null }
    if ($r.Code -ne 0 -or $r.Text -notmatch 'main=(.+?\.csv)') { return $null }
    $dest = Join-Path $out "$tag.csv"
    Copy-Item -LiteralPath $Matches[1] $dest
    return $dest
}

$results = [ordered]@{}
$failed = $false
$harnessFailed = $false
foreach ($cap in ($Caps -split ',' | ForEach-Object { [int]$_ })) {
    $csv = Run-Cap $cap "cap$cap"
    if (-not $csv) { Write-Host "ERROR: cap $cap run failed"; Write-Regression "$cap" 'harness' '-' '-' 'ERROR' 'the run did not finish'; $harnessFailed = $true; continue }
    $results["$cap"] = Measure-Jumps $csv
    Write-Host ("cap {0}: reached {1:N1} FPS" -f $cap, $results["$cap"].fps)
}
Probe 'cap 30' | Out-Null

$lines = @("Sgt. Byrd jump rise, FIX_BYRD_JUMP_RAMP = $fixOn ($stamp)")
$lines += ('{0,-20}' -f 'measurement') + (($results.Keys | ForEach-Object { '{0,22}' -f "cap $_" }) -join '')
$ref = $results['30']
foreach ($key in @('fps') + ($windows | ForEach-Object { $_.name; $_.name + ' first vz' })) {
    $row = '{0,-20}' -f $key
    foreach ($cap in $results.Keys) {
        $v = $results[$cap][$key]
        if ($key -ne 'fps' -and $ref -and $cap -ne '30' -and $ref[$key]) {
            $pct = ($v - $ref[$key]) / $ref[$key] * 100
            $row += '{0,22}' -f ('{0:N2} ({1:+0.0;-0.0}%)' -f $v, $pct)
            if ($key -notmatch 'first vz') {
                if ($Expect -eq 'on' -and [math]::Abs($pct) -gt $Tolerance) { $failed = $true }
                if ($Expect -eq 'off' -and $key -match 'tap' -and [math]::Abs($pct) -le $Tolerance) { $failed = $true }
                $ok = [math]::Abs($pct) -le $Tolerance
                Write-Regression $cap ($key -replace ' ', '') ('{0:+0.0;-0.0}%' -f $pct) ('+-{0}%' -f $Tolerance) $(if ($ok) { 'PASS' } else { 'FAIL' }) ('rise {0:N2} vs {1:N2} at 30 FPS, run at {2:N0} FPS, fix {3}' -f $v, $ref[$key], $results[$cap].fps, $(if ($fixOn) { 'on' } else { 'off' }))
            }
        } else { $row += '{0,22}' -f ('{0:N2}' -f $v) }
    }
    $lines += $row
}
$lines | ForEach-Object { Write-Host $_ }
[IO.File]::WriteAllLines((Join-Path $out 'jumps.txt'), [string[]]$lines)

if ($Clip) {
    $record = Join-Path $root 'tools\Record-Clip.ps1'
    $high = ($Caps -split ',' | ForEach-Object { [int]$_ } | Measure-Object -Maximum).Maximum
    foreach ($cap in @(30, $high)) {
        $name = "byrd_jump_cap{0}_fix{1}.mp4" -f $cap, $(if ($fixOn) { 'on' } else { 'off' })
        & $record -Start -Out $name -Label ("Sgt. Byrd jump, cap {0}, fix {1}" -f $cap, $(if ($fixOn) { 'on' } else { 'off' }))
        Run-Cap $cap "clip$cap" | Out-Null
        & $record -Stop
    }
}
Write-Host "CSV folder: $out"
if ($harnessFailed) { exit 2 }
if ($failed) { exit 1 }
