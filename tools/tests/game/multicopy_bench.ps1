<#
.SYNOPSIS
    Game-test script (queue it -Exclusive with tools\Request-GameTest.ps1): the same batch of 30 FPS tests
    run serially in one game copy, then in two copies at once, through a private coordinator.

.DESCRIPTION
    The batch is replay30.ps1 on four level replay takes (each a restart, a travel, the settle wait and a
    30 FPS replay). Both runs use game copies only (-CopyA, -CopyB, made or refreshed here), each with a
    coordinator of its own over a private queue (SPYRO_GAMETEST_DIR in build\multicopy\bench_*), so the
    queueing coordinator's game is never touched: it is capped at 30 for the duration to load the machine
    less. Prints each test's status and seconds and the wall time of both runs.
#>
param(
    [string] $CopyA = 'a',
    [string] $CopyB = 'b',
    [string[]] $Takes = @('LS102_20261116_233040', 'LS224_20261212_210309', 'LS301_20261119_231655', 'LS320_20261119_221726')
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$install = $GameDir
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$copiesRoot = if ($env:SPYRO_COPIES_ROOT) { $env:SPYRO_COPIES_ROOT } else { 'C:\SpyroCopies' }
$stamp = Get-Date -Format yyyyMMdd_HHmmss
$outRoot = Join-Path $RepoRoot "build\multicopy\bench_$stamp"
New-Item -ItemType Directory -Force $outRoot | Out-Null
function Say([string] $t) { [Console]::WriteLine(("[{0:HH:mm:ss}] {1}" -f (Get-Date), $t)) }

$mainState = (@(& $probe state -Quiet 2>&1) -join ' ')
$mainCap = if ($mainState -match 'cap=(\d+)') { $Matches[1] } else { '0' }
$null = & $probe 'cap 30' -Quiet

foreach ($c in $CopyA, $CopyB) {
    $exists = Test-Path (Join-Path $copiesRoot "$c\gamecopy.json")
    & (Join-Path $RepoRoot 'tools\New-GameCopy.ps1') -Name $c -Refresh:$exists 2>&1 | ForEach-Object { Say "  $_" }
}

function Invoke-Batch([string] $label, [string[]] $copies) {
    $dir = Join-Path $outRoot $label
    New-Item -ItemType Directory -Force "$dir\queue" | Out-Null
    $i = 0
    foreach ($take in $Takes) {
        $i++
        $id = '{0:D2}_{1}' -f $i, $take
        [ordered]@{ id = $id; worker = "bench-$label"; checkout = $RepoRoot; script = (Join-Path $PSScriptRoot 'replay30.ps1')
            arguments = @('-Take', $take); level = ($take -split '_')[0]; timeout = 900; exclusive = $false; created = (Get-Date -Format o)
        } | ConvertTo-Json | Set-Content (Join-Path "$dir\queue" "$id.json") -Encoding ascii
    }
    $saved = @{ dir = $env:SPYRO_GAMETEST_DIR; game = $env:SPYRO_GAME_DIR; coord = $env:SPYRO_GAMETEST_COORDINATOR; id = $env:SPYRO_GAMETEST_ID }
    $env:SPYRO_GAMETEST_DIR = $dir
    $env:SPYRO_GAME_DIR = Join-Path $copiesRoot $CopyA
    Remove-Item Env:\SPYRO_GAMETEST_COORDINATOR, Env:\SPYRO_GAMETEST_ID -ErrorAction SilentlyContinue
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
        $coordArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $RepoRoot 'tools\Coordinate-GameTests.ps1'), '-Once', '-NoRestore')
        if ($copies) { $coordArgs += @('-Copies', ($copies -join ',')) }
        & powershell.exe @coordArgs 2>&1 | ForEach-Object { Say "  | $_" }
    } finally {
        $env:SPYRO_GAMETEST_DIR = $saved.dir; $env:SPYRO_GAME_DIR = $saved.game
        $env:SPYRO_GAMETEST_COORDINATOR = $saved.coord; $env:SPYRO_GAMETEST_ID = $saved.id
    }
    $wall = $sw.Elapsed.TotalSeconds
    $rows = foreach ($d in Get-ChildItem "$dir\done" -Directory | Sort-Object Name) {
        $r = Get-Content (Join-Path $d.FullName 'result.json') -Raw | ConvertFrom-Json
        '{0,-28} {1,-7} slot {2,-4} {3,5:N0} s' -f $r.id, $r.status, $r.slot, $r.seconds
    }
    $passed = @(Get-ChildItem "$dir\done" -Directory | Where-Object { (Get-Content (Join-Path $_.FullName 'result.json') -Raw | ConvertFrom-Json).status -eq 'passed' }).Count
    return [pscustomobject]@{ Label = $label; Wall = $wall; Rows = $rows; Passed = $passed }
}

$results = @()
try {
    Say "serial: $($Takes.Count) tests in copy $CopyA"
    $results += Invoke-Batch 'serial' @()
    Say "parallel: $($Takes.Count) tests in copies $CopyA and $CopyB"
    $results += Invoke-Batch 'parallel' @($CopyB)
} finally {
    # Leave nothing running but the coordinator's own game.
    foreach ($c in $CopyA, $CopyB) {
        foreach ($p in Get-GameProcesses -Dir (Join-Path $copiesRoot $c)) { $null = $p.CloseMainWindow(); if (-not $p.WaitForExit(20000)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
    }
    $null = & $probe "cap $mainCap" -Quiet
}

Write-Output ''
Write-Output '== results'
foreach ($r in $results) {
    Write-Output ("{0}: {1:N0} s wall, {2}/{3} passed" -f $r.Label, $r.Wall, $r.Passed, $Takes.Count)
    $r.Rows | ForEach-Object { Write-Output "  $_" }
}
if ($results.Count -eq 2 -and $results[1].Wall -gt 0) { Write-Output ("speed-up: {0:N2}x" -f ($results[0].Wall / $results[1].Wall)) }
Write-Output "queues and outputs: $outRoot"
if (@($results | Where-Object { $_.Passed -ne $Takes.Count }).Count) { exit 1 }
exit 0
