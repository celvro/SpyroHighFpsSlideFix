<#
.SYNOPSIS
    Game-test script (queue it -Exclusive with tools\Request-GameTest.ps1): two exclusive requests back to back
    through a private coordinator from this checkout, with frozen batch mode on (the second loads and is frozen
    while the first loads and runs) or off (-Baseline: -PreloadMax 0, each loaded in turn). Prints the wall time.

.DESCRIPTION
    Like highcap_proof.ps1, the run uses game copies only, so the queueing coordinator's games are never touched
    (its main game is capped at 30 meanwhile). The private coordinator's "main" slot is copy -MainCopy (own
    settings kept), its copies are -Copies (low graphics). Each request is highcap_replay.ps1: a replay at 320
    printing fps=. Compare the "wall" line of a run with -Baseline against one without.
#>
param(
    [string] $MainCopy = 'h',
    [string[]] $Copies = @('e', 'f'),
    [string[]] $Takes = @('LS102_20261116_233040', 'LS224_20261212_210309'),
    [switch] $Baseline
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$copiesRoot = if ($env:SPYRO_COPIES_ROOT) { $env:SPYRO_COPIES_ROOT } else { 'C:\SpyroCopies' }
$stamp = Get-Date -Format yyyyMMdd_HHmmss
$dir = Join-Path $RepoRoot "build\multicopy\batch_$(if ($Baseline) { 'baseline' } else { 'frozen' })_$stamp"
New-Item -ItemType Directory -Force "$dir\queue" | Out-Null
function Say([string] $t) { [Console]::WriteLine(("[{0:HH:mm:ss}] {1}" -f (Get-Date), $t)) }

$mainState = (@(& $probe state -Quiet 2>&1) -join ' ')
$mainCap = if ($mainState -match 'cap=(\d+)') { $Matches[1] } else { '0' }
$null = & $probe 'cap 30' -Quiet

foreach ($c in @($MainCopy) + $Copies) {
    $exists = Test-Path (Join-Path $copiesRoot "$c\gamecopy.json")
    & (Join-Path $RepoRoot 'tools\New-GameCopy.ps1') -Name $c -Refresh:$exists -Graphics $(if ($c -eq $MainCopy) { 'keep' } else { 'low' }) 2>&1 | ForEach-Object { Say "  $_" }
}
# Every copy starts closed, so both modes pay the same loads.
foreach ($c in @($MainCopy) + $Copies) {
    foreach ($p in Get-GameProcesses -Dir (Join-Path $copiesRoot $c)) { $null = $p.CloseMainWindow(); if (-not $p.WaitForExit(20000)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
}

$i = 0
foreach ($take in $Takes) {
    $i++
    $id = '{0:D2}_exclusive' -f $i
    [ordered]@{ id = $id; worker = 'batch-proof'; checkout = $RepoRoot; script = (Join-Path $PSScriptRoot 'highcap_replay.ps1')
        arguments = @('-Take', $take, '-Repeat', '1'); level = ($take -split '_')[0]; timeout = 300; exclusive = $true; highCap = $false; created = (Get-Date -Format o)
    } | ConvertTo-Json | Set-Content (Join-Path "$dir\queue" "$id.json") -Encoding ascii
    Start-Sleep -Milliseconds 50   # keeps the created order
}

$saved = @{ dir = $env:SPYRO_GAMETEST_DIR; game = $env:SPYRO_GAME_DIR; coord = $env:SPYRO_GAMETEST_COORDINATOR; id = $env:SPYRO_GAMETEST_ID }
$sw = [Diagnostics.Stopwatch]::StartNew()
try {
    $env:SPYRO_GAMETEST_DIR = $dir
    $env:SPYRO_GAME_DIR = Join-Path $copiesRoot $MainCopy
    Remove-Item Env:\SPYRO_GAMETEST_COORDINATOR, Env:\SPYRO_GAMETEST_ID -ErrorAction SilentlyContinue
    $coordArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $RepoRoot 'tools\Coordinate-GameTests.ps1'), '-Once', '-NoRestore', '-Copies', ($Copies -join ','))
    if ($Baseline) { $coordArgs += @('-PreloadMax', '0') }
    & powershell.exe @coordArgs 2>&1 | ForEach-Object { Say "  | $_" }
} finally {
    $wall = $sw.Elapsed.TotalSeconds
    $env:SPYRO_GAMETEST_DIR = $saved.dir; $env:SPYRO_GAME_DIR = $saved.game
    $env:SPYRO_GAMETEST_COORDINATOR = $saved.coord; $env:SPYRO_GAMETEST_ID = $saved.id
    foreach ($c in @($MainCopy) + $Copies) {
        foreach ($p in Get-GameProcesses -Dir (Join-Path $copiesRoot $c)) { $null = $p.CloseMainWindow(); if (-not $p.WaitForExit(20000)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
    }
    $null = & $probe "cap $mainCap" -Quiet
}

Write-Output ''
Write-Output ("== {0}: wall {1:N0} s (coordinator start to drained)" -f $(if ($Baseline) { 'baseline, loaded in turn' } else { 'frozen batch mode' }), $wall)
$bad = 0
foreach ($d in Get-ChildItem "$dir\done" -Directory | Sort-Object Name) {
    $r = Get-Content (Join-Path $d.FullName 'result.json') -Raw | ConvertFrom-Json
    Write-Output ('{0,-14} {1,-7} slot {2,-4} started {3:HH:mm:ss} script {4:HH:mm:ss} waited frozen {5,4} s  {6,5:N0} s' -f $r.id, $r.status, $r.slot, [datetime] $r.started, $(if ($r.scriptStarted) { [datetime] $r.scriptStarted }), $r.waitedFrozen, $r.seconds)
    if ($r.status -ne 'passed') { $bad++ }
    Get-Content (Join-Path $d.FullName 'output.txt') | Where-Object { $_ -match 'fps=' } | ForEach-Object { Write-Output "    $_" }
}
Write-Output "queue and outputs: $dir"
exit $(if ($bad) { 1 } else { 0 })
