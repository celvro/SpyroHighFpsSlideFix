# Shared by the game test coordinator (Coordinate-GameTests.ps1), its client (Request-GameTest.ps1) and the
# scripts that touch the running game (Install-UE4SS.ps1, Restart-Game.ps1, Invoke-Probe.ps1).
# Dot-source after Config.ps1:  . "$PSScriptRoot\GameTest.ps1"
#
# There is one game and several sessions (worktrees) building things that need it. The coordinator owns the
# game while it runs: a worker queues a test, and the coordinator closes the game, deploys that worker's
# checkout, starts the game and runs the worker's test script, one request per restart. The queue lives in
# the MAIN checkout's build\gametest\ so every worktree finds the same one.
#
#   build\gametest\queue\<id>.json     waiting
#   build\gametest\running\<id>.json   the one being tested
#   build\gametest\done\<id>\          result.json, output.txt, ue4ss.log (the log lines written during the test)
#   build\gametest\coordinator.json   pid, process start time, state, current id (rewritten on every change)
#   build\gametest\priorities.json   optional { "<worker or checkout folder name>": <priority> }: a session's standing
#                                     priority, so all its tests (already queued or not) go ahead of lower ones
#   build\gametest\pause               while this exists no new test starts (the user wants to play)
#   build\gametest\stop                the coordinator exits after the current test

function Get-MainRepoRoot {
    if ($env:SPYRO_MAIN_REPO) { return $env:SPYRO_MAIN_REPO }
    # A worktree's .git is a file pointing into the main checkout's .git\worktrees\<name>; --git-common-dir
    # is the main .git either way.
    $common = $null
    try { $common = (& git -C $RepoRoot rev-parse --path-format=absolute --git-common-dir 2>$null) } catch { }
    if ($common -and (Test-Path $common)) { return (Split-Path -Parent ($common -replace '/', '\')) }
    return $RepoRoot
}

$MainRepoRoot = Get-MainRepoRoot
$GameTestDir = if ($env:SPYRO_GAMETEST_DIR) { $env:SPYRO_GAMETEST_DIR } else { Join-Path $MainRepoRoot 'build\gametest' }

function Get-GameTestPath([string] $name) { Join-Path $GameTestDir $name }

# The coordinator's state file, or $null when it is not running (no file, or that process is gone).
function Get-GameTestCoordinator {
    $file = Get-GameTestPath 'coordinator.json'
    if (-not (Test-Path -LiteralPath $file)) { return $null }
    try { $hb = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json } catch { return $null }
    $p = if ($hb.pid) { Get-Process -Id $hb.pid -ErrorAction SilentlyContinue }
    if (-not $p) { return $null }
    # A reused pid belongs to a process started at another time.
    try { if ($p.StartTime.ToString('o') -ne $hb.processStart) { return $null } } catch { }
    return $hb
}

# Throws when the coordinator owns the game and this caller is not it, nor the test it is running.
#   -Action  what the caller was about to do (for the message)
#   -IdleOk  allow it while the coordinator is idle (no test running): for Invoke-Probe, which only talks
#            to the game; deploys and restarts are refused whenever the coordinator runs.
function Assert-GameFree([string] $Action, [switch] $IdleOk) {
    if ($env:SPYRO_GAMETEST_COORDINATOR) { return }
    $hb = Get-GameTestCoordinator
    if (-not $hb) { return }
    # The coordinator owns only the games in its slots (the install, and the game copies it runs:
    # docs/multicopy.md); a heartbeat from before slots existed owns the install alone. A game folder it
    # doesn't own is free.
    $slots = if ($hb.slots) { @($hb.slots) } else { @([pscustomobject]@{ gameDir = $InstallDir; current = $hb.current }) }
    $slot = $slots | Where-Object { "$($_.gameDir)".TrimEnd('\') -ieq $GameDir.TrimEnd('\') } | Select-Object -First 1
    if (-not $slot) { return }
    if ($slot.current -and $env:SPYRO_GAMETEST_ID -eq $slot.current) { return }
    if ($IdleOk -and -not $slot.current) { return }
    $what = if ($slot.current) { "running test $($slot.current) in $GameDir" } else { 'idle' }
    throw ("The game test coordinator (pid $($hb.pid), $what) owns the game, so '$Action' is refused. " +
        "Queue a test with tools\Request-GameTest.ps1 instead (see docs/gametest.md), or stop the coordinator " +
        "by creating $(Get-GameTestPath 'stop').")
}

# The queue in serving order: highest priority first, then first come (ids sort by time). A request's
# priority is the larger of its own -Priority (default 0) and its session's entry in priorities.json, keyed by
# worker name or by the checkout's folder name.
function Get-GameTestQueue {
    $map = @{}
    $pfile = Get-GameTestPath 'priorities.json'
    if (Test-Path -LiteralPath $pfile) {
        try { (Get-Content -LiteralPath $pfile -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $map[$_.Name] = [int] $_.Value } } catch { }
    }
    $items = foreach ($f in Get-ChildItem (Get-GameTestPath 'queue') -Filter *.json -ErrorAction SilentlyContinue) {
        try { $r = Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json } catch { continue }
        $p = if ($r.PSObject.Properties['priority'] -and $r.priority -ne $null) { [int] $r.priority } else { 0 }
        foreach ($key in @($r.worker, $(if ($r.checkout) { Split-Path -Leaf $r.checkout }))) {
            if ($key -and $map.ContainsKey($key) -and $map[$key] -gt $p) { $p = $map[$key] }
        }
        [pscustomobject]@{ File = $f; Id = $f.BaseName; Priority = $p; Request = $r }
    }
    @($items | Sort-Object @{ Expression = 'Priority'; Descending = $true }, @{ Expression = 'Id'; Descending = $false })
}

function Write-JsonAtomic([string] $path, $object) {
    $tmp = "$path.$PID.tmp"
    [IO.File]::WriteAllText($tmp, ($object | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $tmp -Destination $path -Force
}
