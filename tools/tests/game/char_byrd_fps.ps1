# What limits the Byrd runs' framerate at LS315: Byrd standing, a run with no keys, the jump schedule (docs/findings/char-byrd.md).
# Queue: -Exclusive -Main -Level LS315.
param([int] $Seconds = 10)
$ErrorActionPreference = 'Stop'
$probe = Join-Path $PSScriptRoot '..\..\Invoke-Probe.ps1'
$measure = Join-Path $PSScriptRoot '..\..\Measure-FrameTime.ps1'

function Probe([string] $line, [int] $timeout = 30, [switch] $Async) {
    $text = & $probe $line -Timeout $timeout -Async:$Async 2>&1 | Out-String
    $code = $LASTEXITCODE
    Write-Host ("> {0}  [{1}]`n  {2}" -f $line, $code, $text.Trim())
    return @{ Code = $code; Text = $text.Trim() }
}
function Get-ByrdFps([string] $label) {
    $lines = @(& $measure -Seconds $Seconds -Label "byrdfps_$label" | ForEach-Object { "$_" })
    $lines | ForEach-Object { Write-Host "  $_" }
    $game = $lines | Where-Object { $_ -match 'game frames \(probe\): ([\d.,]+) FPS' } | Select-Object -First 1
    $fps = if ($game) { $Matches[1] } else { '?' }
    $pm = $lines | Where-Object { $_ -match ' FPS, FrameTime' } | Select-Object -First 1
    return [pscustomobject]@{ case = $label; gameFps = $fps; presentMon = $(if ($pm -match '([\d.,]+) FPS') { $Matches[1] } else { '?' }) }
}

Probe 'settle timeout=60' 80 | Out-Null
$who = Probe 'play-as'
if ($who.Text -notmatch 'Byrd') { Probe 'play-as SgtByrd' 60 | Out-Null; Probe 'settle quiet=2 timeout=60' 80 | Out-Null }
$lua = (Join-Path $PSScriptRoot 'char_byrd.lua') -replace '\\', '/'
if ((Probe "eval dofile([[$lua]])").Code -ne 0) { Write-Host 'ERROR: char_byrd.lua did not load'; exit 2 }
if ((Probe 'byrd-home').Code -ne 0) { Write-Host 'ERROR: byrd-home failed'; exit 2 }

$rows = @()
try {
    Probe 'mode replay actors=off' | Out-Null
    Probe 'cap 0' | Out-Null
    Start-Sleep 2
    $rows += Get-ByrdFps 'still_uncapped'
    Probe 'cap 320' | Out-Null
    Start-Sleep 2
    $rows += Get-ByrdFps 'still_cap320'
    Probe "byrd-run sched=idle tag=fpsidle len=$($Seconds + 4)" 10 -Async | Out-Null
    Start-Sleep 2
    $rows += Get-ByrdFps 'run_idle_cap320'
    Start-Sleep 4
    Probe 'byrd-home' | Out-Null
    Probe 'byrd-run sched=jump tag=fpsjump' 10 -Async | Out-Null
    $rows += Get-ByrdFps 'run_jump_cap320'
    Start-Sleep 2
} finally {
    Probe 'cap 30' | Out-Null
    Probe 'mode full' | Out-Null
}
Write-Host ''
Write-Host 'Byrd at home, LS315, mode replay actors=off, vsync as the coordinator set it'
$rows | Format-Table -AutoSize | Out-String | Write-Host
