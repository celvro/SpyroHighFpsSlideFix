<#
.SYNOPSIS
    Game-test script (queue it -Exclusive with tools\Request-GameTest.ps1): one -HighCap request beside two
    ordinary 30 FPS tests, through a private coordinator from this checkout; prints the FPS the high-cap one reached.

.DESCRIPTION
    Like multicopy_bench.ps1, the run uses game copies only, so the queueing coordinator's games are never
    touched (its main game is capped at 30 meanwhile). The private coordinator's "main" slot is copy -MainCopy
    with its own settings kept (it stands in for the player's install), and its copies are -Copies (low
    graphics). The queue: the high-cap request (highcap_replay.ps1: replays at 320, printing fps=) first, then
    one replay30.ps1 per -Takes, so the copies restart, travel and replay while the high-cap test runs.
#>
param(
    [string] $MainCopy = 'h',
    [string[]] $Copies = @('e', 'f'),
    [string] $HighCapTake = 'LS102_20261116_233040',
    [int] $HighCapRepeat = 2,
    [string[]] $Takes = @('LS224_20261212_210309', 'LS301_20261119_231655'),
    # The high-cap request with no ordinary ones beside it: the baseline its FPS is judged against.
    [switch] $Alone
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$copiesRoot = if ($env:SPYRO_COPIES_ROOT) { $env:SPYRO_COPIES_ROOT } else { 'C:\SpyroCopies' }
$stamp = Get-Date -Format yyyyMMdd_HHmmss
$dir = Join-Path $RepoRoot "build\multicopy\highcap_$stamp"
New-Item -ItemType Directory -Force "$dir\queue" | Out-Null
function Say([string] $t) { [Console]::WriteLine(("[{0:HH:mm:ss}] {1}" -f (Get-Date), $t)) }

$mainState = (@(& $probe state -Quiet 2>&1) -join ' ')
$mainCap = if ($mainState -match 'cap=(\d+)') { $Matches[1] } else { '0' }
$null = & $probe 'cap 30' -Quiet

$exists = Test-Path (Join-Path $copiesRoot "$MainCopy\gamecopy.json")
& (Join-Path $RepoRoot 'tools\New-GameCopy.ps1') -Name $MainCopy -Refresh:$exists -Graphics keep 2>&1 | ForEach-Object { Say "  $_" }
foreach ($c in $Copies) {
    $exists = Test-Path (Join-Path $copiesRoot "$c\gamecopy.json")
    & (Join-Path $RepoRoot 'tools\New-GameCopy.ps1') -Name $c -Refresh:$exists -Graphics low 2>&1 | ForEach-Object { Say "  $_" }
}

$i = 0
function Add-Request([string] $script, [string[]] $arguments, [string] $level, [bool] $highCap) {
    $script:i++
    $id = '{0:D2}_{1}' -f $script:i, $(if ($highCap) { 'highcap' } else { 'normal' })
    [ordered]@{ id = $id; worker = 'highcap-proof'; checkout = $RepoRoot; script = (Join-Path $PSScriptRoot $script)
        arguments = $arguments; level = $level; timeout = 400; exclusive = $false; highCap = $highCap; created = (Get-Date -Format o)
    } | ConvertTo-Json | Set-Content (Join-Path "$dir\queue" "$id.json") -Encoding ascii
    Start-Sleep -Milliseconds 50   # keeps the created order
}
Add-Request 'highcap_replay.ps1' @('-Take', $HighCapTake, '-Repeat', "$HighCapRepeat") ($HighCapTake -split '_')[0] $true
if ($Alone) { $Takes = @() }
foreach ($take in $Takes) { Add-Request 'replay30.ps1' @('-Take', $take) ($take -split '_')[0] $false }

$saved = @{ dir = $env:SPYRO_GAMETEST_DIR; game = $env:SPYRO_GAME_DIR; coord = $env:SPYRO_GAMETEST_COORDINATOR; id = $env:SPYRO_GAMETEST_ID }
$sw = [Diagnostics.Stopwatch]::StartNew()
try {
    $env:SPYRO_GAMETEST_DIR = $dir
    $env:SPYRO_GAME_DIR = Join-Path $copiesRoot $MainCopy
    Remove-Item Env:\SPYRO_GAMETEST_COORDINATOR, Env:\SPYRO_GAMETEST_ID -ErrorAction SilentlyContinue
    $coordArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $RepoRoot 'tools\Coordinate-GameTests.ps1'), '-Once', '-NoRestore', '-Copies', ($Copies -join ','))
    & powershell.exe @coordArgs 2>&1 | ForEach-Object { Say "  | $_" }
} finally {
    $env:SPYRO_GAMETEST_DIR = $saved.dir; $env:SPYRO_GAME_DIR = $saved.game
    $env:SPYRO_GAMETEST_COORDINATOR = $saved.coord; $env:SPYRO_GAMETEST_ID = $saved.id
    foreach ($c in @($MainCopy) + $Copies) {
        foreach ($p in Get-GameProcesses -Dir (Join-Path $copiesRoot $c)) { $null = $p.CloseMainWindow(); if (-not $p.WaitForExit(20000)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
    }
    $null = & $probe "cap $mainCap" -Quiet
}

Write-Output ''
Write-Output ("== results ({0:N0} s wall)" -f $sw.Elapsed.TotalSeconds)
$bad = 0
foreach ($d in Get-ChildItem "$dir\done" -Directory | Sort-Object Name) {
    $r = Get-Content (Join-Path $d.FullName 'result.json') -Raw | ConvertFrom-Json
    Write-Output ('{0,-12} {1,-7} slot {2,-4} started {3} script {4} {5,5:N0} s' -f $r.id, $r.status, $r.slot, $r.started, $r.scriptStarted, $r.seconds)
    if ($r.status -ne 'passed') { $bad++ }
    if ($r.highCap) { Get-Content (Join-Path $d.FullName 'output.txt') | Where-Object { $_ -match 'fps=' } | ForEach-Object { Write-Output "    $_" } }
}
Write-Output "queue and outputs: $dir"
exit $(if ($bad) { 1 } else { 0 })
