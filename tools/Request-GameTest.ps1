<#
.SYNOPSIS
    Queues an in-game test with the game test coordinator and waits for its result.

.DESCRIPTION
    For sessions working in their own worktree while other sessions share the one game (docs/gametest.md).
    Don't deploy (Install-UE4SS.ps1) or restart the game yourself while the coordinator runs: queue a test.
    When its turn comes the coordinator closes the game, deploys THIS checkout's mods (fix mod and probe),
    starts the game, waits for the level, then runs -Script from this checkout with the working directory
    at its root, so the script may use tools\Invoke-Probe.ps1 freely. What it prints is printed back here.

    Exit code: the script's own exit code; 2 when no result came within -Wait; 3 when the test itself
    timed out or the game crashed (see the printed result).

.PARAMETER Script
    A .ps1 in this checkout (relative to its root, or absolute) that performs the test.

.PARAMETER Arguments
    Extra arguments passed to the script.

.PARAMETER Level
    Travel here (LS###) after the restart, before the script runs.

.PARAMETER Timeout
    Seconds the script may run before the coordinator stops it (default 900).

.PARAMETER Priority
    Higher runs sooner (default 0; ties run first come). A session can also hold a standing priority in
    build\gametest\priorities.json (docs/gametest.md).

.PARAMETER Exclusive
    Run with nothing beside it (docs/multicopy.md): for cap sweeps, frame-time measurements and video. It may
    run in a game copy with the other games frozen; pass -Main as well to run it in the main game.

.PARAMETER Copy
    Only in a game copy, never the player's game: for a test that changes progress.

.PARAMETER Main
    With -Exclusive: run in the main game (the Steam install), never in a copy.

.PARAMETER FixOff
    FIX_ switches to deploy as false for this test only (the A/B with a fix off, docs/gametest.md), e.g. FIX_SP3_GUN_RATE.

.PARAMETER VSync
    off (default): the coordinator sets r.VSync 0 at runtime, so the test isn't held at the monitor's refresh.
    on: r.VSync 1, for a bug a player reported (test those both ways). GameUserSettings.ini is never written.

.PARAMETER Worker
    A name for this request in the queue listing (default: this checkout's folder name).

.PARAMETER HighCap
    The test needs a high framerate (uncapped or 320 FPS replays) but not frame-time precision: it runs in
    the main game while the copies go on with ordinary tests, so report the framerate the test reached.

.PARAMETER ByHand
    The player plays it (tools\Start-HandSession.ps1): alone in the main game, in a larger window, with their keys let
    through and no idle stop, and its output printed as it comes.

.PARAMETER Async
    Queue and return the request id without waiting.

.PARAMETER Wait
    Seconds to wait for the result (default 7200: the queue may be long).

.PARAMETER Status
    List the coordinator state and the queue, and exit.

.PARAMETER Result
    Print the result of an earlier request id, and exit (2 when it has none yet).

.EXAMPLE
    .\tools\Request-GameTest.ps1 -Script tools\tests\game\check_glide.ps1 -Level LS204

.EXAMPLE
    .\tools\Request-GameTest.ps1 -Status
#>
param(
    [string] $Script,
    [string[]] $Arguments = @(),
    [string] $Level,
    [int] $Timeout = 900,
    [int] $Priority = 0,
    [switch] $Exclusive,
    [switch] $HighCap,
    [switch] $Main,
    [switch] $Copy,
    [switch] $ByHand,
    [ValidateSet('on', 'off')] [string] $VSync = 'off',
    [string[]] $FixOff = @(),
    [string] $Worker,
    [switch] $Async,
    [int] $Wait = 7200,
    [switch] $Status,
    [string] $Result
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"
. "$PSScriptRoot\GameTest.ps1"

# What a queued session of the player's waits for.
function Get-HandWait($heartbeat, [bool] $paused, [int] $ahead) {
    if ($paused) { return 'Waiting: the test queue is paused (build\gametest\pause).' }
    if (-not $heartbeat) { return 'Starting the test queue.' }
    if ($heartbeat.waitingFor) { return "Waiting: $($heartbeat.waitingFor)" }
    if ($ahead) { return "Waiting: $ahead before this one." }
    return 'Waiting for the tests in progress to end.'
}

# The lines a running test added to its output since $seen (a list of what was printed).
function Show-NewOutput([string] $path, $seen) {
    if (-not (Test-Path -LiteralPath $path)) { return }
    $lines = @(Get-Content -LiteralPath $path -ErrorAction SilentlyContinue)
    for ($i = $seen.Count; $i -lt $lines.Count; $i++) { Write-Host $lines[$i]; $seen.Add($lines[$i]) }
}

function Show-Result([string] $id) {
    $dir = Join-Path (Get-GameTestPath 'done') $id
    if (-not (Test-Path -LiteralPath (Join-Path $dir 'result.json'))) {
        $where = if (Test-Path -LiteralPath (Join-Path (Get-GameTestPath 'running') "$id.json")) { 'still running' }
            elseif (Test-Path -LiteralPath (Join-Path (Get-GameTestPath 'queue') "$id.json")) { 'still queued' } else { 'not known' }
        Write-Host "== test ${id}: no result, $where"
        return 2
    }
    $res = Get-Content -LiteralPath (Join-Path $dir 'result.json') -Raw | ConvertFrom-Json
    $out = Join-Path $dir 'output.txt'
    # Write-Host: anything written to the output stream would become part of the return value.
    if (Test-Path $out) { Get-Content -LiteralPath $out | ForEach-Object { Write-Host $_ } }
    Write-Host ''
    Write-Host ("== test {0}: {1} (exit {2}, {3:N0} s{5}{6}{7}{8}){4}" -f $id, $res.status, $res.exitCode, $res.seconds,
        $(if ($res.note) { " - $($res.note)" } else { '' }), $(if ($res.slot) { ", slot $($res.slot)" } else { '' }),
        $(if ($res.vsync) { ", vsync $($res.vsync)$(if ($res.vsyncSet -like 'failed*') { ' NOT SET' })" } else { '' }),
        $(if ($res.shadows) { ", shadows $($res.shadows)$(if ($res.shadowsSet -like 'failed*') { ' NOT SET' })" } else { '' }),
        $(if ($res.fixOff) { ", fix off: $($res.fixOff -join ' ')" } else { '' }))
    Write-Host "== UE4SS log lines from the test: $(Join-Path $dir 'ue4ss.log')"
    if ($res.status -eq 'passed' -or $res.status -eq 'failed') { return [int] $res.exitCode }
    return 3
}

if ($Status) {
    $hb = Get-GameTestCoordinator
    if ($hb) {
        Write-Output "coordinator: pid $($hb.pid), $($hb.state)$(if ($hb.current) { ", running $($hb.current)" })"
        foreach ($s in @($hb.slots)) {
            if ($s) { Write-Output ("  slot {0,-6} {1}{2}  {3}" -f $s.name, $(if ($s.current) { "$($s.current)$(if ($s.exclusive) { ' (exclusive)' } elseif ($s.highCap) { ' (high cap)' })$(if ($s.phase -eq 'preparing') { ', loading ahead' } elseif ($s.phase -eq 'ready') { ', loaded, waiting' })" } else { 'free' }), $(if ($s.frozen) { ' [frozen]' } else { '' }), $s.gameDir) }
        }
    }
    else { Write-Output 'coordinator: not running (queued tests wait until it starts)' }
    if (Test-Path (Get-GameTestPath 'pause')) { Write-Output 'paused: the pause file exists, no new test starts' }
    foreach ($q in Get-GameTestQueue) {
        Write-Output ("queued  p{0,-4} {1}  {2}  {3}{4}{5}{6}" -f $q.Priority, $q.Id, $q.Request.worker, $q.Request.script, $(if ($q.Request.exclusive) { '  (exclusive)' } elseif ($q.Request.highCap) { '  (high cap)' }), $(if ($q.Request.vsync -eq 'on') { '  (vsync on)' }), $(if ($q.Request.fixOff) { "  (off: $($q.Request.fixOff -join ' '))" }))
    }
    exit 0
}
if ($Result) { exit (Show-Result $Result) }
if (-not $Script) { throw 'Give -Script (or -Status / -Result).' }

$scriptPath = if ([IO.Path]::IsPathRooted($Script)) { $Script } else { Join-Path $RepoRoot $Script }
if (-not (Test-Path -LiteralPath $scriptPath)) { throw "No such script: $scriptPath" }
if (-not $Worker) { $Worker = Split-Path -Leaf $RepoRoot }
$FixOff = @($FixOff | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
$modConfig = Get-Content -Raw (Join-Path $RepoRoot 'ue4ss\Mods\HighFpsSlidingAndJumpFix\Scripts\config.lua')
foreach ($n in $FixOff) { if ($modConfig -notmatch "(?m)^\s*$([regex]::Escape($n))\s*=") { throw "No switch $n in this checkout's config.lua" } }

$queue = Get-GameTestPath 'queue'
New-Item -ItemType Directory -Force $queue | Out-Null
$safe = $Worker -replace '[^\w-]', ''
if ($safe.Length -gt 24) { $safe = $safe.Substring(0, 24) }
# Two sessions can ask in the same millisecond: the one that makes the folder has the id.
$ids = Get-GameTestPath 'ids'
New-Item -ItemType Directory -Force $ids | Out-Null
Get-ChildItem -LiteralPath $ids -Directory | Where-Object { $_.CreationTime -lt (Get-Date).AddHours(-1) } | Remove-Item -ErrorAction SilentlyContinue
while ($true) {
    $id = '{0}_{1}' -f (Get-Date -Format 'yyyyMMdd_HHmmss_fff'), $safe
    try { $null = New-Item -ItemType Directory (Join-Path $ids $id) -ErrorAction Stop; break } catch { Start-Sleep -Milliseconds 3 }
}
$request = [ordered]@{
    id        = $id
    worker    = $Worker
    checkout  = $RepoRoot
    branch    = [string](& git -C $RepoRoot rev-parse --abbrev-ref HEAD 2>$null)
    script    = (Resolve-Path -LiteralPath $scriptPath).Path
    arguments = @($Arguments)
    level     = $Level
    timeout   = $Timeout
    priority  = $Priority
    exclusive = [bool] $Exclusive -or [bool] $ByHand
    highCap   = [bool] $HighCap -and -not $Exclusive
    main      = [bool] $Main -or [bool] $ByHand
    copy      = [bool] $Copy
    byHand    = [bool] $ByHand
    waiter    = $(if ($ByHand) { $PID } else { $null })
    vsync     = $VSync
    fixOff    = @($FixOff)
    created   = (Get-Date -Format o)
}
Write-JsonAtomic (Join-Path $queue "$id.json") $request
if (-not $ByHand) { Write-Output "queued $id" }
if (-not (Get-GameTestCoordinator)) {
    # It closes itself once every test is done, so the next request starts it again.
    $how = Start-GameTestCoordinator
    if (-not $ByHand) { Write-Output "coordinator: $how" }
}
if ($Async) { exit 0 }

$resultFile = Join-Path (Join-Path (Get-GameTestPath 'done') $id) 'result.json'
$deadline = (Get-Date).AddSeconds($Wait)
$lastPos = $null
$idleShown = $false
$seen = New-Object System.Collections.Generic.List[string]
$outFile = Join-Path (Split-Path $resultFile) 'output.txt'
try {
while (-not (Test-Path -LiteralPath $resultFile)) {
    # One that closed as this was queued, or died since, is started again.
    if ($ByHand -and -not (Get-GameTestCoordinator)) { $null = Start-GameTestCoordinator }
    if ((Get-Date) -gt $deadline) {
        Write-Error "No result for $id within $Wait s. Check later with: tools\Request-GameTest.ps1 -Result $id" -ErrorAction Continue
        exit 2
    }
    $order = @(Get-GameTestQueue | ForEach-Object Id)
    $ahead = [Math]::Max(0, [Array]::IndexOf($order, $id))
    $running = Test-Path -LiteralPath (Join-Path (Get-GameTestPath 'running') "$id.json")
    $pos = if ($ByHand) { if ($running) { "Starting the game in $Level. This takes about a minute." } else { Get-HandWait (Get-GameTestCoordinator) (Test-Path (Get-GameTestPath 'pause')) $ahead } }
        elseif ($running) { 'running' } else { "$ahead ahead in the queue" }
    if ($pos -ne $lastPos) { Write-Output "  $pos"; $lastPos = $pos }
    $idleFile = Join-Path (Join-Path (Get-GameTestPath 'done') $id) 'idle.txt'
    if (-not $idleShown -and (Test-Path -LiteralPath $idleFile)) { Write-Output "  $(Get-Content -LiteralPath $idleFile -Raw)"; $idleShown = $true }
    if ($ByHand) { Show-NewOutput $outFile $seen }
    Start-Sleep -Seconds $(if ($ByHand) { 1 } else { 5 })
}
} finally {
    # Given up before its turn (Ctrl+C too).
    if ($ByHand) { Remove-Item -LiteralPath (Join-Path $queue "$id.json") -ErrorAction SilentlyContinue }
}
if ($ByHand) {
    Show-NewOutput $outFile $seen
    $res = Get-Content -LiteralPath $resultFile -Raw | ConvertFrom-Json
    if ($res.status -eq 'passed') { exit 0 }
    if ($res.note) { Write-Host $res.note }
    exit 1
}
exit (Show-Result $id)
