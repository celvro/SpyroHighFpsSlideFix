# Usage: dot-sourced by the coordinator, Request-GameTest.ps1 and the scripts that touch the running game.
# State lives in the main checkout's build\gametest\ (docs/gametest.md); $env:SPYRO_GAMETEST_DIR overrides it.

function Get-MainRepoRoot {
    if ($env:SPYRO_MAIN_REPO) { return $env:SPYRO_MAIN_REPO }
    # --git-common-dir is the main checkout's .git, from any worktree.
    $common = $null
    try { $common = (& git -C $RepoRoot rev-parse --path-format=absolute --git-common-dir 2>$null) } catch { }
    if ($common -and (Test-Path $common)) { return (Split-Path -Parent ($common -replace '/', '\')) }
    return $RepoRoot
}

$MainRepoRoot = Get-MainRepoRoot
$GameTestDir = if ($env:SPYRO_GAMETEST_DIR) { $env:SPYRO_GAMETEST_DIR } else { Join-Path $MainRepoRoot 'build\gametest' }

function Get-GameTestPath([string] $name) { Join-Path $GameTestDir $name }

function Get-GameTestCoordinator {
    $file = Get-GameTestPath 'coordinator.json'
    # A read can land while the coordinator replaces the file: missing or locked for a moment.
    $hb = $null
    for ($try = 1; $try -le 10 -and -not $hb; $try++) {
        if ($try -gt 1) { Start-Sleep -Milliseconds 100 }
        if (-not (Test-Path -LiteralPath $file)) { continue }
        try { $hb = Get-Content -LiteralPath $file -Raw -ErrorAction Stop | ConvertFrom-Json } catch { }
    }
    if (-not $hb) { return $null }
    $p = if ($hb.pid) { Get-Process -Id $hb.pid -ErrorAction SilentlyContinue }
    if (-not $p) { return $null }
    try { if ($p.StartTime.ToString('o') -ne $hb.processStart) { return $null } } catch { }
    return $hb
}

# Throws when the coordinator owns this game and the caller is not its running test. -IdleOk: fine while it is idle.
function Assert-GameFree([string] $Action, [switch] $IdleOk) {
    if ($env:SPYRO_GAMETEST_COORDINATOR) { return }
    $hb = Get-GameTestCoordinator
    if (-not $hb) { return }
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

# A new log file for this coordinator run in build\gametest\logs; only the newest $keep runs' logs are kept.
function New-CoordinatorLog([int] $keep = 20, [datetime] $now = (Get-Date)) {
    $dir = Get-GameTestPath 'logs'
    New-Item -ItemType Directory -Force $dir | Out-Null
    $path = Join-Path $dir ('coordinator_{0:yyyyMMdd_HHmmss}_{1}.log' -f $now, $PID)
    [IO.File]::WriteAllText($path, '')
    Get-ChildItem -LiteralPath $dir -Filter 'coordinator_*.log' | Sort-Object Name -Descending | Select-Object -Skip $keep |
        Remove-Item -Force -ErrorAction SilentlyContinue
    return $path
}

# One line onto a log several processes write: a few tries when another holds the file.
function Add-GameTestLogLine([string] $path, [string] $line) {
    foreach ($try in 1..5) {
        try { [IO.File]::AppendAllText($path, $line + "`r`n"); return } catch { Start-Sleep -Milliseconds 20 }
    }
}

# Starts the coordinator in its own window from the main checkout, with the copies it last ran with, unless one runs
# or was started in the last 90 s. Returns what it did.
function Start-GameTestCoordinator {
    if (Get-GameTestCoordinator) { return 'running' }
    $mark = Get-GameTestPath 'starting'
    if ((Test-Path -LiteralPath $mark) -and ((Get-Date) - (Get-Item -LiteralPath $mark).LastWriteTime).TotalSeconds -lt 90) { return 'starting' }
    Set-Content -LiteralPath $mark -Value (Get-Date -Format o) -Encoding ascii
    $copiesFile = Get-GameTestPath 'last-copies.txt'
    $copies = if (Test-Path -LiteralPath $copiesFile) { (Get-Content -LiteralPath $copiesFile -Raw).Trim() } else { '' }
    # No -NoExit: its window, and the input guard tied to it, close when it does.
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $MainRepoRoot 'tools\Coordinate-GameTests.ps1'))
    if ($copies) { $arguments += '-Copies', $copies }
    Start-Process powershell.exe -WorkingDirectory $MainRepoRoot -ArgumentList $arguments | Out-Null
    return "started$(if ($copies) { " with copies $copies" })"
}

# Worker or checkout name -> priority. Dormant ones belong to finished sessions and still apply.
function Get-PriorityMap {
    $map = @{}
    foreach ($name in 'priorities-dormant.json', 'priorities.json') {
        $pfile = Get-GameTestPath $name
        if (-not (Test-Path -LiteralPath $pfile)) { continue }
        try { (Get-Content -LiteralPath $pfile -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $map[$_.Name] = [int] $_.Value } } catch { }
    }
    return $map
}

# Branches or checkout folder names waiting to merge into main (one per line in merge-waiting.txt): their tests run
# first. tools\Set-MergeWaiting.ps1 adds them; Update-AfterMerge.ps1 drops the merged ones.
$GameTestMergePriority = 1000
function Get-MergeWaiting {
    $file = Get-GameTestPath 'merge-waiting.txt'
    if (-not (Test-Path -LiteralPath $file)) { return @() }
    @(Get-Content -LiteralPath $file | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -notmatch '^#' })
}

# Aging: a waiting request gains this much priority a minute, up to the cap.
$GameTestAgePerMinute = if ($env:SPYRO_GAMETEST_AGING) { [double] $env:SPYRO_GAMETEST_AGING } else { 5 }
$GameTestAgeCap = 300
function Get-AgedPriority([int] $priority, [string] $id, [datetime] $now = (Get-Date)) {
    if ($GameTestAgePerMinute -le 0 -or $priority -ge $GameTestAgeCap -or $id -notmatch '^(\d{8}_\d{6})') { return $priority }
    $queued = [datetime]::ParseExact($Matches[1], 'yyyyMMdd_HHmmss', [Globalization.CultureInfo]::InvariantCulture)
    $aged = $priority + [int][Math]::Floor([Math]::Max(0, ($now - $queued).TotalMinutes) * $GameTestAgePerMinute)
    return [Math]::Min($GameTestAgeCap, $aged)
}

function Get-GameTestQueue {
    $map = Get-PriorityMap
    foreach ($name in Get-MergeWaiting) { $map[$name] = [Math]::Max($GameTestMergePriority, [int]$map[$name]) }
    $now = Get-Date
    $items = foreach ($f in Get-ChildItem (Get-GameTestPath 'queue') -Filter *.json -ErrorAction SilentlyContinue) {
        try { $r = Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json } catch { continue }
        $p = if ($r.PSObject.Properties['priority'] -and $r.priority -ne $null) { [int] $r.priority } else { 0 }
        $branch = if ($r.PSObject.Properties['branch']) { $r.branch } else { $null }
        foreach ($key in @($r.worker, $(if ($r.checkout) { Split-Path -Leaf $r.checkout }), $branch)) {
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

# Parks the priorities of sessions with nothing queued and a merged checkout; drops those of deleted ones.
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

# Disables our C++ mods (Spyro*, with a dlls\ folder) that $install, the deploying script, doesn't know.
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

# Sets each named FIX_ switch false in the deployed fix mod's config.lua; returns the ones it changed.
function Disable-FixSwitches([string] $gameDir, [string[]] $names) {
    $config = Join-Path $gameDir 'Falcon\Binaries\Win64\ue4ss\Mods\HighFpsSlidingAndJumpFix\Scripts\config.lua'
    if (-not $names -or -not (Test-Path -LiteralPath $config)) { return }
    $text = [IO.File]::ReadAllText($config)
    foreach ($n in $names) {
        if ($n -notmatch '^FIX_\w+$') { throw "not a fix switch: $n" }
        $re = "(?m)^(\s*$n\s*=\s*)true\b"
        if ($text -notmatch "(?m)^\s*$n\s*=") { throw "$n is not in $config" }
        if ($text -match $re) { $text = [regex]::Replace($text, $re, '${1}false'); $n }
    }
    [IO.File]::WriteAllText($config, $text, (New-Object Text.UTF8Encoding $false))
}

function Write-JsonAtomic([string] $path, $object) {
    $tmp = "$path.$PID.tmp"
    [IO.File]::WriteAllText($tmp, ($object | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    for ($try = 1; ; $try++) {
        try {
            if (Test-Path -LiteralPath $path) { [IO.File]::Replace($tmp, $path, [NullString]::Value) } else { [IO.File]::Move($tmp, $path) }
            return
        } catch {
            if ($try -ge 40) { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue; throw }
            Start-Sleep -Milliseconds 50
        }
    }
}

# Waits until every test has its result. Gives up when the queue is paused, or no coordinator ran for 5 minutes
# (Update-AfterMerge.ps1 restarts it, which takes less).
function Wait-GameTestResult([string[]] $ids) {
    $gone = 0
    while ($true) {
        $left = @($ids | Where-Object { -not (Test-Path -LiteralPath (Get-GameTestPath "done\$_\result.json")) })
        if (-not $left.Count) { return }
        if (Test-Path (Get-GameTestPath 'pause')) { Write-Warning "the test queue is paused: $(Get-Content (Get-GameTestPath 'pause') -Raw)"; return }
        $gone = if (Get-GameTestCoordinator) { 0 } else { $gone + 1 }
        if ($gone -gt 20) { Write-Warning "no test coordinator runs; $($left.Count) test(s) have no result: $($left -join ', ')"; return }
        Start-Sleep -Seconds 15
    }
}

# The idle seconds and last activity from the probe's activity.txt ("<now> <last activity> <wait until> <what>", docs/gametest.md),
# or $null when not idle. Time before $since, the script's start, never counts: a game loaded ahead was frozen then.
function Get-IdleVerdict([string] $text, [long] $now, [int] $limit, [long] $since = 0) {
    if ($limit -le 0 -or $text -notmatch '^(\d+) (\d+) (\d+) ?(.*)') { return $null }
    $written, $last, $waitUntil, $what = [long]$Matches[1], [long]$Matches[2], [long]$Matches[3], $Matches[4].Trim()
    # A probe that stopped writing is loading, frozen or hung: the hang check covers that.
    if ($now - $written -gt 5) { return $null }
    $idle = $written - [Math]::Max([Math]::Max($last, $waitUntil), $since)
    if ($idle -lt $limit) { return $null }
    [pscustomobject]@{ seconds = $idle; what = $what }
}
