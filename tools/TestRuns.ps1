# Usage: dot-sourced after GameTest.ps1. Where finished tests leave their results, and the one-line-per-test history
# in the main checkout's build\gametest\runs.jsonl (searched with tools\Find-TestRuns.ps1).

$RunsFile = Get-GameTestPath 'runs.jsonl'

# A new folder for a result in the main checkout's build\, so it outlives the worktree. An earlier result is never reused.
function New-ResultFolder([string] $sub, [string] $name, [datetime] $now = (Get-Date)) {
    $dir = Join-Path $MainRepoRoot "build\$sub\$name"
    if (Test-Path -LiteralPath $dir) { $dir += $now.ToString('_yyyyMMdd_HHmmss') + "_$PID" }
    New-Item -ItemType Directory -Force $dir | Out-Null
    $dir
}

# The level, cap and framerate a line of test output reports, or nothing. Cap 0 is uncapped.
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
    # fps_ceiling.ps1: its replays are all capped at 320.
    elseif ($line -match "^\s*mode=\S.*?\s+run=\d+ fps=$n") { $cap = 320; $fps = $Matches[1] }
    elseif ($line -match "^\[[\d:]+\] (?:r\d+ )?base\s+$n FPS") { $cap = 0; $fps = $Matches[1] }
    else { return }
    if ($level -notmatch '^LS\d{3}$') { return }
    [pscustomobject]@{ level = $level; cap = [int] $cap; fps = [double] $fps }
}

# One finished test as a history line: its result, and the fastest run per level and cap in its output.
function Get-RunLine($result, [string[]] $output) {
    $runs = @(foreach ($line in $output) { Read-ReachedFps $line "$($result.level)" })
    $reached = @(foreach ($g in $runs | Group-Object level, cap) {
        [ordered]@{ level = $g.Group[0].level; cap = $g.Group[0].cap; fps = ($g.Group.fps | Measure-Object -Maximum).Maximum }
    })
    [ordered]@{
        id = $result.id; started = $result.started; seconds = $result.seconds; status = $result.status; exit = $result.exitCode
        level = $result.level; script = "$($result.script)" -replace '^.*[\\/]'; arguments = "$($result.arguments)"
        fixOff = @($result.fixOff | Where-Object { $_ }); reached = $reached
        checkout = "$($result.checkout)" -replace '^.*[\\/]'; branch = $result.branch; slot = $result.slot; note = $result.note
    } | ConvertTo-Json -Depth 4 -Compress
}

# The result of a test whose coordinator child died before writing one, with what the request asked for.
function Get-LostResult($slot, [datetime] $now = (Get-Date)) {
    $r = $slot.request
    [ordered]@{
        id = $r.id; worker = $r.worker; checkout = $r.checkout; branch = $r.branch; script = $r.script
        arguments = @($r.arguments); level = $r.level; fixOff = @($r.fixOff | Where-Object { $_ })
        status = 'error'; exitCode = $null; note = 'the coordinator child for this test died without a result'
        slot = $slot.name; gameDir = $slot.gameDir; exclusive = [bool] $r.exclusive; deployed = $null; preloaded = [bool] $slot.preload
        started = $slot.started.ToString('o'); seconds = [math]::Round(($now - $slot.started).TotalSeconds, 1)
    }
}

function Read-RunLine([string] $doneDir) {
    $file = Join-Path $doneDir 'result.json'
    if (-not (Test-Path -LiteralPath $file)) { return }
    $output = Join-Path $doneDir 'output.txt'
    $lines = if (Test-Path -LiteralPath $output) { [IO.File]::ReadAllLines($output) } else { @() }
    Get-RunLine (Get-Content -LiteralPath $file -Raw | ConvertFrom-Json) $lines
}
