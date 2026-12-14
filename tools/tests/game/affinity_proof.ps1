<#
.SYNOPSIS
    Game-test script (queue it -Exclusive): does pinning the copies' games to the E-cores keep a high-cap test's
    framerate while the copies keep working? One -HighCap request (replays at 320) beside a queue of ordinary 30 FPS
    tests, through a private coordinator from this checkout, under one CPU placement -Variant.

.DESCRIPTION
    Like highcap_proof.ps1, it uses game copies only, so the queueing coordinator's games are never touched (its own
    game is capped at 30 meanwhile). The private coordinator's "main" slot is copy -MainCopy with its own graphics
    kept, standing in for the install; its copies (-Copies) draw at low graphics. Main replays -HighCapTake -Repeat
    times at 320 in the probe's replay mode (actors=off); the copies restart, load and replay -CopyTakes at 30, one
    test after another, so they are loading or replaying throughout.

    Variants (Coordinate-GameTests.ps1's placement switches, docs/multicopy.md "Copies beside a high-cap test"):
      alone        the high-cap request alone (the ceiling the others are judged against)
      none         copies working, no placement (as the live coordinator runs today)
      ecores       copies' games on the E-cores at BelowNormal while the high-cap test runs
      ecores-main  that, plus the high-cap game on the P-cores at AboveNormal

    Prints each main run's FPS with what the copies were doing during it (copies loading / replaying, averaged over
    the run), the copies' own FPS (a 30 FPS test must still hold 30) and their load times. Exit 0 when every request
    passed.
#>
param(
    [ValidateSet('alone', 'none', 'ecores', 'ecores-main')] [string] $Variant = 'none',
    [string] $MainCopy = 'h',
    [string[]] $Copies = @('e', 'f'),
    [string] $HighCapTake = 'LS102_20261116_233040',
    [int] $Repeat = 8,
    [string[]] $CopyTakes = @('LS224_20261212_210309', 'LS320_20261119_221726', 'LS224_20261212_210309', 'LS320_20261119_221726', 'LS224_20261212_210309', 'LS320_20261119_221726'),
    # Only print the report for an earlier run's folder (build\multicopy\affinity_*).
    [string] $Analyze
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
function Say([string] $t) { [Console]::WriteLine(("[{0:HH:mm:ss}] {1}" -f (Get-Date), $t)) }
$sw = [Diagnostics.Stopwatch]::StartNew()
$coordLog = New-Object System.Collections.Generic.List[string]
$placement = @()
if ($Analyze) {
    $dir = $Analyze
    if ((Split-Path -Leaf $dir) -match '^affinity_([a-z-]+)_\d') { $Variant = $Matches[1] }
    if (Test-Path "$dir\coordinator.log") { foreach ($l in Get-Content "$dir\coordinator.log") { $coordLog.Add($l) } }
} else {
$copiesRoot = if ($env:SPYRO_COPIES_ROOT) { $env:SPYRO_COPIES_ROOT } else { 'C:\SpyroCopies' }
$stamp = Get-Date -Format yyyyMMdd_HHmmss
$dir = Join-Path $RepoRoot "build\multicopy\affinity_${Variant}_$stamp"
New-Item -ItemType Directory -Force "$dir\queue" | Out-Null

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
    [ordered]@{ id = $id; worker = 'affinity-proof'; checkout = $RepoRoot; script = (Join-Path $PSScriptRoot $script)
        arguments = $arguments; level = $level; timeout = 400; exclusive = $false; highCap = $highCap; created = (Get-Date -Format o)
    } | ConvertTo-Json | Set-Content (Join-Path "$dir\queue" "$id.json") -Encoding ascii
    Start-Sleep -Milliseconds 50   # keeps the created order
}
Add-Request 'highcap_replay.ps1' @('-Take', $HighCapTake, '-Repeat', "$Repeat", '-Mode', 'replay actors=off') ($HighCapTake -split '_')[0] $true
if ($Variant -ne 'alone') { foreach ($take in $CopyTakes) { Add-Request 'replay30.ps1' @('-Take', $take) ($take -split '_')[0] $false } }

$placement = switch ($Variant) {
    'ecores' { @('-CopyAffinity', 'E', '-CopyPriority', 'BelowNormal') }
    'ecores-main' { @('-CopyAffinity', 'E', '-CopyPriority', 'BelowNormal', '-HighCapAffinity', 'P', '-HighCapPriority', 'AboveNormal') }
    default { @() }
}
$saved = @{ dir = $env:SPYRO_GAMETEST_DIR; game = $env:SPYRO_GAME_DIR; coord = $env:SPYRO_GAMETEST_COORDINATOR; id = $env:SPYRO_GAMETEST_ID }
try {
    $env:SPYRO_GAMETEST_DIR = $dir
    $env:SPYRO_GAME_DIR = Join-Path $copiesRoot $MainCopy
    Remove-Item Env:\SPYRO_GAMETEST_COORDINATOR, Env:\SPYRO_GAMETEST_ID -ErrorAction SilentlyContinue
    $coordArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $RepoRoot 'tools\Coordinate-GameTests.ps1'), '-Once', '-NoRestore', '-Copies', ($Copies -join ',')) + $placement
    & powershell.exe @coordArgs 2>&1 | ForEach-Object { $coordLog.Add("$_"); Say "  | $_" }
} finally {
    $env:SPYRO_GAMETEST_DIR = $saved.dir; $env:SPYRO_GAME_DIR = $saved.game
    $env:SPYRO_GAMETEST_COORDINATOR = $saved.coord; $env:SPYRO_GAMETEST_ID = $saved.id
    foreach ($c in @($MainCopy) + $Copies) {
        foreach ($p in Get-GameProcesses -Dir (Join-Path $copiesRoot $c)) { $null = $p.CloseMainWindow(); if (-not $p.WaitForExit(20000)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
    }
    $null = & $probe "cap $mainCap" -Quiet
    [IO.File]::WriteAllLines("$dir\coordinator.log", [string[]] $coordLog)
}
}   # not -Analyze

# ---- what each main run overlapped ----
$results = @(Get-ChildItem "$dir\done" -Directory | Sort-Object Name | ForEach-Object { Get-Content (Join-Path $_.FullName 'result.json') -Raw | ConvertFrom-Json | Add-Member -NotePropertyName dir -NotePropertyValue $_.FullName -PassThru })
$phases = foreach ($r in $results | Where-Object { -not $_.highCap }) {
    $s = [datetime] $r.started; $e = $s.AddSeconds([double] $r.seconds)
    $ss = if ($r.scriptStarted) { [datetime] $r.scriptStarted } else { $e }
    [pscustomobject]@{ slot = $r.slot; kind = 'loading'; from = $s; to = $ss }
    [pscustomobject]@{ slot = $r.slot; kind = 'replaying'; from = $ss; to = $e }
}
function Get-Overlap([datetime] $a, [datetime] $b, [string] $kind) {
    $sum = 0.0
    foreach ($p in @($phases | Where-Object kind -eq $kind)) {
        $lo = if ($p.from -gt $a) { $p.from } else { $a }; $hi = if ($p.to -lt $b) { $p.to } else { $b }
        if ($hi -gt $lo) { $sum += ($hi - $lo).TotalSeconds }
    }
    return $sum / [Math]::Max(0.001, ($b - $a).TotalSeconds)   # average number of copies in that phase
}

Write-Output ''
Write-Output ("== variant {0}: {1:N0} s wall; placement {2}" -f $Variant, $sw.Elapsed.TotalSeconds, $(if ($placement) { $placement -join ' ' } else { 'none' }))
$coordLog | Where-Object { $_ -match 'placement:' } | ForEach-Object { Write-Output "  $_" }
$bad = 0
$runRows = @()
foreach ($r in $results) {
    Write-Output ('{0,-12} {1,-7} slot {2,-4} load {3,5:N1} s  total {4,5:N0} s' -f $r.id, $r.status, $r.slot, $(if ($r.scriptStarted) { ([datetime] $r.scriptStarted - [datetime] $r.started).TotalSeconds } else { [double]::NaN }), $r.seconds)
    if ($r.status -ne 'passed') { $bad++ }
    $out = @(Get-Content (Join-Path $r.dir 'output.txt'))
    if ($r.highCap) {
        $starts = @{}
        foreach ($line in $out) {
            if ($line -match '^run (\d+) start (\S+)') { $starts[$Matches[1]] = [datetime] $Matches[2]; $cur = $Matches[1] }
            elseif ($line -match 'fps=([\d.]+)') { $fps = [double] $Matches[1]; $runFps = $fps }
            elseif ($line -match '^run (\d+) end (\S+)' -and $starts[$Matches[1]]) {
                $a = $starts[$Matches[1]]; $b = [datetime] $Matches[2]
                $row = [pscustomobject]@{ run = [int] $Matches[1]; fps = $runFps; loading = (Get-Overlap $a $b 'loading'); replaying = (Get-Overlap $a $b 'replaying') }
                $runRows += $row
                Write-Output ('    run {0}: fps={1,6:N1}   copies loading {2:N1}, replaying {3:N1} (average over the run)' -f $row.run, $row.fps, $row.loading, $row.replaying)
                $runFps = $null
            }
        }
    } else {
        $out | Where-Object { $_ -match 'fps=' } | ForEach-Object { Write-Output ("    {0}" -f ($_ -replace ' trace=.*$', '')) }
    }
}
if ($runRows.Count) {
    $med = { param($xs) $s = @($xs | Sort-Object); if ($s.Count) { $s[[int][Math]::Floor(($s.Count - 1) / 2)] } }
    $busy = @($runRows | Where-Object { $_.loading + $_.replaying -ge 1 })
    $load = @($runRows | Where-Object { $_.loading -ge 0.5 })
    Write-Output ('summary {0}: main fps median {1:N1} over {2} runs; with >=1 copy working {3:N1} ({4} runs); with copies loading (>=0.5) {5:N1} ({6} runs)' -f $Variant,
        (& $med $runRows.fps), $runRows.Count, (& $med $busy.fps), $busy.Count, (& $med $load.fps), $load.Count)
}
exit $(if ($bad) { 1 } else { 0 })
