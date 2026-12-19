<#
.SYNOPSIS
First step on a new level, character or report: every offline detector's rows for it in one list, no game.

.DESCRIPTION
Runs the step, event and native-timer scanners (seconds) and reads the stall predictor's table (runs it if it has
never run, ~5 min), then keeps the rows for the target:
  -Level LS305   the level's own Blueprints plus every class its maps place or import (AssetDump --placements)
  -Class Sheila  any asset or class whose path contains the text
It also lists the findings docs and properties that already name the target, which is where to read first.
Output: build\triage\<target>.txt. docs/process-review.md says why this comes first.

.EXAMPLE
.\tools\Triage-Offline.ps1 -Level LS332
.\tools\Triage-Offline.ps1 -Class Bentley -MaxCap 400
#>
param(
    [string]$Level,
    [string]$Class,
    [double]$MaxCap = 360,  # stall rows only below this onset
    [switch]$NoScan         # reuse the scanners' last CSVs
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\TickScan.ps1"
if (-not $Level -and -not $Class) { throw 'Give -Level LS### or -Class <text>' }

$scanDir = Join-Path $BuildDir 'scan'
$csv = @{ steps = Join-Path $scanDir 'tick-steps.csv'; events = Join-Path $scanDir 'tick-events.csv'; native = Join-Path $scanDir 'native-timers.csv' }
if (-not $NoScan -or -not (Test-Path $csv.steps)) { & "$PSScriptRoot\Scan-TickSteps.ps1" *> $null }
if (-not $NoScan -or -not (Test-Path $csv.events)) { & "$PSScriptRoot\Scan-TickEvents.ps1" *> $null }
if (-not $NoScan -or -not (Test-Path $csv.native)) { & "$PSScriptRoot\Scan-NativeTimers.ps1" *> $null }
$stallsCsv = Join-Path $BuildDir 'predict-stalls\stalls.csv'
if (-not (Test-Path $stallsCsv)) { & "$PSScriptRoot\Predict-Stalls.ps1" *> $null }

$classes = @{}
if ($Level) {
    $paks = Join-Path $GameDir 'Falcon\Content\Paks'
    $maps = Get-ChildItem $paks -Directory -Filter 'chunk*' | ForEach-Object {
        Get-ChildItem $_.FullName -Recurse -Directory -Filter "$($Level)_*" -ErrorAction SilentlyContinue |
            Where-Object { $_.Parent.Name -eq 'Levels' }
    }
    if (-not $maps) { throw "No level folder $($Level)_* under $paks" }
    $exe = Get-AssetDumpExe
    $ErrorActionPreference = 'Continue'
    foreach ($m in $maps) {
        foreach ($line in (& $exe --placements $m.FullName 2>$null)) {
            $f = $line -split "`t"
            if ($f.Count -ge 3 -and $f[2] -like '*_C') { $classes[$f[2] -replace '_C$', ''] = $f[1] }
        }
    }
    $ErrorActionPreference = 'Stop'
}
$target = if ($Level) { $Level } else { $Class }
function Test-Target([string]$path, [string]$cls) {
    $name = ($path -split '/')[-1]
    if ($Class -and ($path -match [regex]::Escape($Class) -or $cls -match [regex]::Escape($Class))) { return $true }
    if ($Level -and ($path -match "/$($Level)_" -or $classes.ContainsKey($name) -or $classes.ContainsKey(($cls -replace '_C$', '')))) { return $true }
    $false
}

$sb = [Text.StringBuilder]::new()
function Out-Line([string]$s = '') { $null = $sb.AppendLine($s) }
Out-Line "# Offline triage: $target  ($(Get-Date -Format 'yyyy-MM-dd HH:mm'))"
if ($Level) { Out-Line "$($classes.Count) Blueprint classes placed or imported by its maps." }
Out-Line

Out-Line '## Already written about (read these first)'
$needles = @($target) + @($classes.Keys | Where-Object { $_ -match '^(BP_)?C[BEFNP]S\d{4}' })
$docs = Get-ChildItem (Join-Path $RepoRoot 'docs') -Recurse -Filter *.md
$props = Get-ChildItem (Join-Path $RepoRoot 'tools\tests\props') -File
$hits = foreach ($f in @($docs) + @($props)) {
    $text = [IO.File]::ReadAllText($f.FullName)
    $found = @($needles | Where-Object { $text.Contains($_) })
    if ($found) { '  {0}  ({1})' -f $f.FullName.Substring($RepoRoot.Length + 1), (($found | Select-Object -First 4) -join ', ') }
}
if ($hits) { $hits | ForEach-Object { Out-Line $_ } } else { Out-Line '  nothing' }
Out-Line

$sections = @(
    @{ Title = 'Fixed per-tick steps (Scan-TickSteps)'; Csv = $csv.steps; Next = 'read the offset with AssetDump --code, then tools\tests\game\tickwatch.ps1 at 30 and 320' }
    @{ Title = 'One-tick events (Scan-TickEvents)'; Csv = $csv.events; Next = 'logic notifies: Test-EnemyAnims.ps1; emitters: eyes or a particle count' }
    @{ Title = 'Native frame-counted timers (Scan-NativeTimers)'; Csv = $csv.native; Next = 'a test-room run at 30 and 320 (tools\tests\game\char_*.ps1)' }
)
foreach ($s in $sections) {
    $rows = @(Import-Csv $s.Csv | Where-Object { Test-Target $_.asset $_.class })
    Out-Line "## $($s.Title): $($rows.Count) rows"
    if ($rows) { Out-Line "   next: $($s.Next)" }
    foreach ($r in $rows | Select-Object -First 25) {
        if ($s.Csv -eq $csv.native) {
            Out-Line ('  #{0,-4} {1,-15} {2}  {3} = {4}  gap {5}%' -f $r.rank, $r.kind, $r.asset, $r.field, $r.value, $r.gapPct)
        } else {
            $ev = if ($r.evidence.Length -gt 140) { $r.evidence.Substring(0, 140) + '...' } else { $r.evidence }
            Out-Line ('  #{0,-4} {1,-26} {2}  {3} @{4}' -f $r.rank, $r.kind, $r.asset, $r.function, $r.offset)
            Out-Line "         $ev"
        }
    }
    if ($rows.Count -gt 25) { Out-Line "  ... $($rows.Count - 25) more in $($s.Csv)" }
    Out-Line
}

$stalls = @(Import-Csv $stallsCsv | Where-Object {
    [double]$_.Onset -lt $MaxCap -and $_.Moving -and (
        ($Level -and ($_.Levels -split ' ') -contains $Level) -or ($Class -and ($_.Class -match [regex]::Escape($Class) -or $_.Path -match [regex]::Escape($Class))))
} | Sort-Object { [double]$_.Onset })
Out-Line "## Stalls from rest (Predict-Stalls, onset under $MaxCap FPS): $($stalls.Count) classes"
if ($stalls) { Out-Line '   next: the general rule in npcwalk.lua covers Walking/NavWalking walkers, not Flying or Swimming; to check one, the npc-accel-check skill' }
foreach ($r in $stalls | Select-Object -First 25) {
    Out-Line ('  {0,-42} accel {1,5} speed {2,5} onset {3,4} all {4,4}  {5}  covered: {6}' -f $r.Class, $r.Accel, $r.Speed, $r.Onset, $r.All, $r.Land, $(if ($r.Covered) { $r.Covered } else { '-' }))
}
Out-Line
Out-Line 'Not covered offline: native movement and camera code, collision (sweeps refusing tiny moves at edges), particles,'
Out-Line 'input sampling. For those: a character test room or a replay take (docs/process-review.md, "Per class").'

$outDir = Join-Path $BuildDir 'triage'
New-Item -ItemType Directory -Force $outDir | Out-Null
$report = Join-Path $outDir "$($target -replace '[^\w-]', '_').txt"
[IO.File]::WriteAllText($report, $sb.ToString(), [Text.UTF8Encoding]::new($false))
Write-Host $sb.ToString()
Write-Host "Report: $report"
