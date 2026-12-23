<#
.SYNOPSIS
    The framerate tests reach in each level, day by day, for the Mod bug board's level view.

.DESCRIPTION
    Reads the coordinator's finished tests (build\gametest\done in the main checkout). A test counts for a level
    when it aimed at 300 FPS or more, or ran uncapped, and printed the framerate it reached there. Its value is its
    fastest run, and a day's value is the average over that day's tests. Uncapped runs count as 320 at most, so they
    compare with capped ones. Tests in the sky test room say nothing about the level and are left out.
    Writes build\coverage\level-fps.json: { at, target, levels: { LS102: [{ day, avg, tests, low, high }, ...] } }.
    Offline, a few seconds. The board shows it once a session writes the file's content to measures/level-fps in its database
    (docs\phone-workflow.md).
#>
. "$PSScriptRoot\Config.ps1"
. "$PSScriptRoot\GameTest.ps1"

# The level, cap and framerate a line of test output reports, or nothing.
function Read-ReachedFps([string] $line, [string] $level) {
    $n = '(\d+(?:\.\d+)?)'
    if ($line -match "take=(LS\d{3})\S* cap=(\d+) .*?completed.*?fps=$n") { $level = $Matches[1]; $cap = $Matches[2]; $fps = $Matches[3] }
    elseif ($line -match "reached at cap (\d+): median $n FPS") { $cap = $Matches[1]; $fps = $Matches[2] }
    elseif ($line -match "\bcap (\d+): $n FPS reached(?:.*?replay_(LS\d{3}))?") {
        $cap = $Matches[1]; $fps = $Matches[2]
        if ($Matches[3]) { $level = $Matches[3] }
    }
    elseif ($line -match "\bcap (\d+): reached $n FPS") { $cap = $Matches[1]; $fps = $Matches[2] }
    elseif ($line -match "^\s*run\d+_cap(\d+): .*?mean $n FPS") { $cap = $Matches[1]; $fps = $Matches[2] }
    elseif ($line -match "^\s*mode=\S+\s+run=\d+ fps=$n") { $cap = 0; $fps = $Matches[1] }
    elseif ($line -match "^\[[\d:]+\] (?:r\d+ )?base\s+$n FPS") { $cap = 0; $fps = $Matches[1] }
    else { return }
    if ($level -notmatch '^LS\d{3}$') { return }
    if ([int] $cap -ne 0 -and [int] $cap -lt 300) { return }
    [pscustomobject]@{ level = $level; fps = [math]::Min(320, [double] $fps) }
}

# Tests ({ day, runs }) to each level's days, oldest first.
function Get-LevelDays($tests) {
    $best = foreach ($t in $tests) {
        foreach ($g in $t.runs | Group-Object level) {
            [pscustomobject]@{ level = $g.Name; day = $t.day; fps = ($g.Group.fps | Measure-Object -Maximum).Maximum }
        }
    }
    $levels = [ordered]@{}
    foreach ($g in $best | Group-Object level | Sort-Object Name) {
        $levels[$g.Name] = @(foreach ($d in $g.Group | Group-Object day | Sort-Object Name) {
            $m = $d.Group.fps | Measure-Object -Average -Minimum -Maximum
            [ordered]@{ day = $d.Name; avg = [math]::Round($m.Average); tests = $m.Count; low = [math]::Round($m.Minimum); high = [math]::Round($m.Maximum) }
        })
    }
    $levels
}

$skyRoom = @(Get-ChildItem "$PSScriptRoot\tests\game\*.ps1" |
    Where-Object { Select-String -LiteralPath $_.FullName -Pattern 'Sp3Char\.ps1|sky test room' -Quiet } | ForEach-Object Name)
$tests = foreach ($dir in Get-ChildItem (Get-GameTestPath 'done') -Directory) {
    $output = Join-Path $dir.FullName 'output.txt'
    $result = Read-JsonObject (Join-Path $dir.FullName 'result.json')
    if (-not $result.script -or -not (Test-Path -LiteralPath $output)) { continue }
    if ($skyRoom -contains (Split-Path -Leaf $result.script)) { continue }
    $runs = @(foreach ($line in [IO.File]::ReadAllLines($output)) { Read-ReachedFps $line $result.level })
    if ($runs) { [pscustomobject]@{ day = $dir.Name.Substring(0, 8) -replace '(....)(..)(..)', '$1-$2-$3'; runs = $runs } }
}
$levels = Get-LevelDays $tests
$out = Join-Path $BuildDir 'coverage\level-fps.json'
New-Item -ItemType Directory -Force (Split-Path $out) | Out-Null
$json = [ordered]@{ at = (Get-Date).ToString('o'); target = 320; levels = $levels } | ConvertTo-Json -Depth 5 -Compress
[IO.File]::WriteAllText($out, $json)
"$($levels.Count) levels from $(@($tests).Count) tests -> $out"
