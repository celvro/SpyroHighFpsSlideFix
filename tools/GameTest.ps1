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

# Standing priorities, keyed by worker name or checkout folder name. priorities.json holds the live ones;
# priorities-dormant.json holds those of finished sessions (Update-StalePriorities), which still apply: a
# finished session that queues again keeps its priority, and the next prune moves it back to priorities.json.
function Get-PriorityMap {
    $map = @{}
    foreach ($name in 'priorities-dormant.json', 'priorities.json') {
        $pfile = Get-GameTestPath $name
        if (-not (Test-Path -LiteralPath $pfile)) { continue }
        try { (Get-Content -LiteralPath $pfile -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $map[$_.Name] = [int] $_.Value } } catch { }
    }
    return $map
}

# Aging (the user's choice, 2026-12-14): a waiting request gains $GameTestAgePerMinute priority a minute, up to
# $GameTestAgeCap, the level of the 320 FPS and probe work. A steady stream of priority-300 requests starved the
# priority-0 ones (the character tests got no slot for over 2 hours on 2026-12-13); now a priority-0 request
# reaches 300 after an hour and, being older, goes before the fresh 300s. A priority at or above the cap never
# changes, so a request above it (310, 330) still goes first. Age counts from the request's id (yyyyMMdd_HHmmss,
# its queue time, kept when a request is put back), so it keeps counting while it waits loaded in a slot.
# SPYRO_GAMETEST_AGING=<priority per minute> overrides the rate (0: no aging).
$GameTestAgePerMinute = if ($env:SPYRO_GAMETEST_AGING) { [double] $env:SPYRO_GAMETEST_AGING } else { 5 }
$GameTestAgeCap = 300
function Get-AgedPriority([int] $priority, [string] $id, [datetime] $now = (Get-Date)) {
    if ($GameTestAgePerMinute -le 0 -or $priority -ge $GameTestAgeCap -or $id -notmatch '^(\d{8}_\d{6})') { return $priority }
    $queued = [datetime]::ParseExact($Matches[1], 'yyyyMMdd_HHmmss', [Globalization.CultureInfo]::InvariantCulture)
    $aged = $priority + [int][Math]::Floor([Math]::Max(0, ($now - $queued).TotalMinutes) * $GameTestAgePerMinute)
    return [Math]::Min($GameTestAgeCap, $aged)
}

# The queue in serving order: highest priority first, then first come (ids sort by time). A request's base
# priority is the larger of its own -Priority (default 0) and its session's standing priority (Get-PriorityMap);
# its Priority is that, aged (Get-AgedPriority).
function Get-GameTestQueue {
    $map = Get-PriorityMap
    $now = Get-Date
    $items = foreach ($f in Get-ChildItem (Get-GameTestPath 'queue') -Filter *.json -ErrorAction SilentlyContinue) {
        try { $r = Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json } catch { continue }
        $p = if ($r.PSObject.Properties['priority'] -and $r.priority -ne $null) { [int] $r.priority } else { 0 }
        foreach ($key in @($r.worker, $(if ($r.checkout) { Split-Path -Leaf $r.checkout }))) {
            if ($key -and $map.ContainsKey($key) -and $map[$key] -gt $p) { $p = $map[$key] }
        }
        [pscustomobject]@{ File = $f; Id = $f.BaseName; Priority = (Get-AgedPriority $p $f.BaseName $now); BasePriority = $p; Request = $r }
    }
    @($items | Sort-Object @{ Expression = 'Priority'; Descending = $true }, @{ Expression = 'Id'; Descending = $false })
}

function Read-JsonObject([string] $path) {
    if (Test-Path -LiteralPath $path) { try { return (Get-Content -LiteralPath $path -Raw | ConvertFrom-Json) } catch { } }
    return [pscustomobject]@{}
}

# Keeps priorities.json to sessions with work in flight. A session is finished when nothing queued or running
# is from it and its checkout was merged: its HEAD is in main's history but not on main's first-parent line
# (merges are --no-ff, so a merged branch tip is only reachable through a merge; a fresh worktree still
# sitting on a main commit is on the first-parent line and stays live). A finished entry is parked in
# priorities-dormant.json, still applied, and moved back once that session queues again or commits new work;
# an entry whose checkout is deleted is dropped from both. The checkout is found from a request's checkout
# path, else <main>\.claude\worktrees\<key>. Returns @{ Parked; Restored; Dropped } (names).
function Update-StalePriorities {
    $result = @{ Parked = @(); Restored = @(); Dropped = @() }
    $pfile = Get-GameTestPath 'priorities.json'
    $dfile = Get-GameTestPath 'priorities-dormant.json'
    $active = Read-JsonObject $pfile
    $dormant = Read-JsonObject $dfile
    $all = @($active.PSObject.Properties | ForEach-Object { $_.Name }) + @($dormant.PSObject.Properties | ForEach-Object { $_.Name })
    if (-not $all.Count) { return $result }

    $live = @{}
    $checkouts = @{}
    foreach ($dir in 'queue', 'running') {
        foreach ($f in Get-ChildItem (Get-GameTestPath $dir) -Filter *.json -ErrorAction SilentlyContinue) {
            try { $r = Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json } catch { continue }
            $leaf = if ($r.checkout) { Split-Path -Leaf $r.checkout }
            foreach ($k in @($r.worker, $leaf)) { if ($k) { $live[$k] = $true; if ($r.checkout) { $checkouts[$k] = $r.checkout } } }
        }
    }
    $mainHead = (& git -C $MainRepoRoot rev-parse main 2>$null)
    if (-not $mainHead) { return $result }
    $firstParent = @{}
    foreach ($c in (& git -C $MainRepoRoot rev-list --first-parent main 2>$null)) { $firstParent[$c] = $true }

    # 'live', 'finished' or 'gone'
    $stateOf = {
        param($name)
        if ($live[$name]) { return 'live' }
        $dir = if ($checkouts[$name]) { $checkouts[$name] } else { Join-Path $MainRepoRoot ".claude\worktrees\$name" }
        if (-not (Test-Path -LiteralPath $dir)) { return 'gone' }
        $head = (& git -C $dir rev-parse HEAD 2>$null)
        if ($head -and -not $firstParent[$head]) {
            & git -C $MainRepoRoot merge-base --is-ancestor $head main 2>$null
            if ($LASTEXITCODE -eq 0) { return 'finished' }
        }
        return 'live'
    }

    foreach ($p in @($active.PSObject.Properties)) {
        $st = & $stateOf $p.Name
        if ($st -eq 'live') { continue }
        $active.PSObject.Properties.Remove($p.Name)
        if ($st -eq 'finished') { $dormant | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value -Force; $result.Parked += $p.Name }
        else { $dormant.PSObject.Properties.Remove($p.Name); $result.Dropped += $p.Name }
    }
    foreach ($p in @($dormant.PSObject.Properties)) {
        if ($result.Parked -contains $p.Name) { continue }
        $st = & $stateOf $p.Name
        if ($st -eq 'finished') { continue }
        $dormant.PSObject.Properties.Remove($p.Name)
        if ($st -eq 'live') {
            if (-not $active.PSObject.Properties[$p.Name]) { $active | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value }
            $result.Restored += $p.Name
        } else { $result.Dropped += $p.Name }
    }
    if ($result.Parked.Count -or $result.Restored.Count -or $result.Dropped.Count) {
        Write-JsonAtomic $pfile $active
        Write-JsonAtomic $dfile $dormant
    }
    return $result
}

# Our own C++ UE4SS mods (Spyro*, with a dlls\ folder: the probe's SpyroFpsProbeNative, the rand() spike's
# SpyroRandHook) are deployed, and disabled again, by the Install-UE4SS.ps1 of a checkout that knows them. A
# checkout that predates one leaves it as it was, so a DLL that one branch's test enabled kept loading in every
# later test of that game slot, whatever checkout queued it (SpyroFpsProbeNative in the main game from 21:37 on
# 2026-12-13; the rand hook patches the exe's rand imports as soon as it loads). Run after a checkout's deploy:
# disables every such mod that its Install-UE4SS.ps1 does not name, and returns the names it disabled.
function Disable-ForeignCppMods([string] $gameDir, [string] $install) {
    $mods = Join-Path $gameDir 'Falcon\Binaries\Win64\ue4ss\Mods'
    if (-not (Test-Path -LiteralPath $mods) -or -not (Test-Path -LiteralPath $install)) { return }
    $text = Get-Content -LiteralPath $install -Raw
    foreach ($m in Get-ChildItem -LiteralPath $mods -Directory | Where-Object { $_.Name -like 'Spyro*' }) {
        $enabled = Join-Path $m.FullName 'enabled.txt'
        if (-not (Test-Path -LiteralPath (Join-Path $m.FullName 'dlls')) -or -not (Test-Path -LiteralPath $enabled)) { continue }
        if ($text -match "\b$([regex]::Escape($m.Name))\b") { continue }
        Remove-Item -LiteralPath $enabled -Force
        $m.Name
    }
}

function Write-JsonAtomic([string] $path, $object) {
    $tmp = "$path.$PID.tmp"
    [IO.File]::WriteAllText($tmp, ($object | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    # A reader holding the file open (the dashboard, Request-GameTest -Status) makes the replace fail for a
    # moment, so it is retried for up to 2 s: a single failed heartbeat write stopped the coordinator at 23:33 on
    # 2026-12-13 ("Cannot create a file when that file already exists"), with a loaded test left in running\.
    for ($try = 1; ; $try++) {
        try {
            # [NullString]::Value: a plain $null reaches a .NET string parameter as "" (no backup file wanted).
            if (Test-Path -LiteralPath $path) { [IO.File]::Replace($tmp, $path, [NullString]::Value) } else { [IO.File]::Move($tmp, $path) }
            return
        } catch {
            if ($try -ge 40) { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue; throw }
            Start-Sleep -Milliseconds 50
        }
    }
}
