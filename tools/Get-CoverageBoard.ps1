<#
.SYNOPSIS
    The coverage and defeat reports as one document, for the Spyro coverage section of the Mod bug board.

.DESCRIPTION
    Runs tools\Get-Coverage.ps1 and tools\Get-DefeatMatrix.ps1 side by side (they write their reports as usual) and
    joins them into build\coverage\board.json:
      { at, highCap, entries: { covered, total }, complete: { done, total }, defeats: { enemy: { both, only30,
        onlyHigh, none, total }, fodder, boss, minigame }, levels: { LS101: { n, c, t, o, ab, k, r } } }
    Keys of a level: n name, c entries covered, t entries expected, o entries open; ab Spyro's moves (c covered, o open,
    p one cap only, n never); k [covered, expected] per kind, only the kinds expected there; r the characters and
    minigames to defeat (k kind: b e m f; n name; s b both caps, 3 only 30, h only high, n none; h how to fill the gap).
    Offline, about half a minute. -Store also writes it to measures/coverage in the board's database, which is what the
    board shows (docs\phone-workflow.md).
#>
param([switch] $Store)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"

# Entities (level, kind, key, status), the statuses that count as covered, level names and defeat rows to the board's
# levels, in order.
function Get-BoardLevels($entities, $coveredStatuses, $names, $rows) {
    $move = @{ open = 'o'; partial = 'p'; never = 'n' }   # any other is covered
    $status = @{ 'both' = 'b'; '30 only' = '3'; 'high only' = 'h'; 'none' = 'n' }
    $defeats = @{}
    foreach ($g in $rows | Group-Object level) { $defeats[$g.Name] = $g.Group }
    $levels = [ordered]@{}
    foreach ($g in $entities | Group-Object Level | Sort-Object Name) {
        $covered = @($g.Group | Where-Object { $_.Status -in $coveredStatuses })
        $moves = [ordered]@{}
        foreach ($e in $g.Group | Where-Object Kind -eq 'spyro') { $moves[$e.Key] = if ($move[$e.Status]) { $move[$e.Status] } else { 'c' } }
        $kinds = [ordered]@{}
        foreach ($k in $g.Group | Where-Object Kind -ne 'spyro' | Group-Object Kind) {
            $kinds[$k.Name] = @(@($covered | Where-Object Kind -eq $k.Name).Count, $k.Count)
        }
        $levels[$g.Name] = [ordered]@{
            n = "$($names[$g.Name])"; c = $covered.Count; t = $g.Count
            o = @($g.Group | Where-Object Status -eq 'open').Count; ab = $moves; k = $kinds
            r = @(foreach ($r in $defeats[$g.Name]) {
                [ordered]@{ k = $r.kind.Substring(0, 1); n = $r.label -replace '^C[A-Z]S\d+[A-Z]?_', ''; s = $status[$r.status]; h = "$($r.how)" }
            })
        }
    }
    $levels
}

$dir = Join-Path $BuildDir 'coverage'
$job = Start-Job { param($script) & $script -Quiet } -ArgumentList "$PSScriptRoot\Get-DefeatMatrix.ps1"
try {
    $coverage = & "$PSScriptRoot\Get-Coverage.ps1" -PassThru -Quiet
    Receive-Job $job -Wait -ErrorAction Stop | Out-Null
    if ($job.State -ne 'Completed') { throw "Get-DefeatMatrix.ps1: $($job.State)" }
} finally { Remove-Job $job -Force }
$defeats = Get-Content -LiteralPath (Join-Path $dir 'defeats.json') -Raw -Encoding UTF8 | ConvertFrom-Json

$levels = Get-BoardLevels @($coverage.Entities.Values) $coverage.Covered $coverage.LevelNames $defeats.rows
$board = [ordered]@{
    at = (Get-Date).ToString('o'); highCap = $defeats.highCap
    entries = [ordered]@{ covered = $coverage.CoveredCount; total = $coverage.Entities.Count }
    complete = [ordered]@{ done = $coverage.LevelsComplete; total = $levels.Count }
    defeats = $defeats.counts; levels = $levels
}
$out = Join-Path $dir 'board.json'
$json = $board | ConvertTo-Json -Depth 6 -Compress
[IO.File]::WriteAllText($out, $json)
"$($board.entries.covered) of $($board.entries.total) entries, $($board.complete.done) of $($levels.Count) levels complete; $($defeats.summary) -> $out ($([math]::Round($json.Length / 1KB)) KB; the board takes 256)"
if ($Store) {
    & node "$PSScriptRoot\board\store.js" set measures/coverage $out
    if ($LASTEXITCODE) { throw "the board did not take $out" }
}
