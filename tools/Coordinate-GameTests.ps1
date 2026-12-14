<#
.SYNOPSIS
    Owns the game (and its copies) and runs queued in-game tests, one per restart, each with its own checkout
    deployed; one test per game copy at a time, in parallel.

.DESCRIPTION
    Several sessions build things in their own worktrees but there is one game. Each queues a test with
    tools\Request-GameTest.ps1. The coordinator has a slot per game: "main" (the Steam install) and one per
    -Copies name (game copies made by tools\New-GameCopy.ps1, docs/multicopy.md). It hands the oldest request
    to a free slot, and a child process of this script runs it there:

      1. closes that slot's game (Restart-Game.ps1, which only touches processes started from that game
         folder), deploys the request's checkout while it is closed (its tools\Install-UE4SS.ps1 -ModsOnly
         -Probe with SPYRO_GAME_DIR set to the slot: never deploy into a running game, CLAUDE.md), starts the
         game and waits for the probe's resume to put Spyro back in a level;
      2. travels to the request's -Level, if it gave one;
      3. runs the request's script from its checkout (working directory = that checkout, with
         SPYRO_GAMETEST_ID, SPYRO_GAMETEST_SLOT, SPYRO_GAMETEST_VSYNC and SPYRO_GAME_DIR set, so its tools\Invoke-Probe.ps1 calls
         reach this slot's game and are let through), stopping it after its timeout;
      4. writes build\gametest\done\<id>\result.json, output.txt and the UE4SS.log of that launch.

    Status: passed (exit 0), failed (non-zero exit), timeout, crashed (the game exited during or right after
    the test), hung (the game stayed Not Responding for -HangSeconds; a minidump of it is saved and it is
    killed), error (the deploy, restart or travel failed, or the level never settled, so the script never ran).

    A test starts only once the level has settled: three probe `state` answers in a row, 4 s apart, in the
    level with travelling=false swapping=false, after the restart and again after any swap or travel.

    Vsync: once the level has settled (and again after a thaw in frozen batch mode), the coordinator sets
    r.VSync 0 through the probe's command channel (`console`, or `eval` for an older probe), whichever checkout
    queued the test, so no test is held at the 320 Hz refresh by the player's vsync; a request with
    vsync = 'on' (Request-GameTest.ps1 -VSync on) gets r.VSync 1. result.json says which (vsync, vsyncSet). The
    slot's GameUserSettings.ini is compared around the script: a test that wrote it fails, and the file is put
    back (settingsChanged in result.json).

    Exclusive requests (Request-GameTest.ps1 -Exclusive: high caps, cap sweeps, frame-time measurements) run
    in the main slot alone: the queue waits for every slot to finish, the copies' games are closed, and no
    other test starts until it is done. A request from a checkout whose tools predate game copies (its
    Config.ps1 has no Get-GameProcesses, so its Restart-Game.ps1 would close every copy's game too) is run
    the same way. The queue is served in order: a waiting exclusive request holds back the ordinary ones
    behind it. In frozen batch mode (the default with copies, -PreloadMax) exclusive requests instead load ahead
    in free slots, wait frozen and run one at a time, highest priority first; one that can't load yet (it needs
    main and main is busy) keeps its place while exclusive requests behind it load in the copies.

    High-cap requests (Request-GameTest.ps1 -HighCap: a high framerate, but not frame-time precision) run
    in the main slot while the copies keep running ordinary tests; at most -HighCapSlots at once (default 1).
    A high-cap request waiting for main reserves it: ordinary requests behind it start only in copies.

    Crash watch: while a script runs, its slot's game process is checked every 2 s. A crash or hang stops
    the script at once and saves crash.txt in the test's done folder: the new crash folders under that
    game's Saved\Crashes (a copy has its own Saved folder), DumpInfo's stack of their minidump (UE4SS frames
    named by Resolve-Ue4ssStack.ps1 when its map exists) and the Windows Application Error events for that
    exe. The next test's restart brings the game back. -MaxBadInARow crashes/hangs/failed restarts in a row
    pause the queue (build\gametest\pause, with the reason inside), since the game probably no longer starts.
    While it runs, Install-UE4SS.ps1 and Restart-Game.ps1 refuse anyone else for the games in its slots,
    and Invoke-Probe.ps1 refuses anyone but a slot's running test while one runs there.

    When the queue drains, the copies' games are closed, and if the last test in the main slot deployed
    another checkout, the main checkout's mods are put back with one more restart (unless -NoRestore), so
    the game is left as main has it.

    Create build\gametest\pause to hold new tests (to play), build\gametest\stop to exit after the
    current ones. Run it in a terminal of its own; it keeps going until stopped.

.PARAMETER Copies
    Names of game copies (tools\New-GameCopy.ps1 -Name <n>) to run tests in as well as the install.

.PARAMETER DryRun
    Skip the restart, deploy and travel; just run the scripts. For testing this loop without the game
    (tools\tests\Test-Coordinator.ps1). Copies need not exist in a dry run.

.PARAMETER Once
    Exit when the queue is empty and every slot is idle instead of waiting for more.

.PARAMETER NoRestore
    Leave the last tested checkout deployed when the queue drains.
#>
param(
    [string[]] $Copies = @(),
    [string] $CopiesRoot = $(if ($env:SPYRO_COPIES_ROOT) { $env:SPYRO_COPIES_ROOT } else { 'C:\SpyroCopies' }),
    [switch] $DryRun,
    [switch] $Once,
    [switch] $NoRestore,
    [int] $Poll = 2,
    # Seconds the game may stay "Not Responding" during a test before it counts as hung (a dump is written).
    [int] $HangSeconds = 90,
    # After this many tests in a row end in a crash, hang or failed restart, the queue pauses itself.
    [int] $MaxBadInARow = 3,
    # Longest a test's script may run, whatever its -Timeout asks: a slot (or, for an exclusive test, every
    # game) is held the whole time, so tests stay short and the queue keeps moving (docs/gametest.md).
    [int] $MaxTimeout = 600,
    [int] $MaxExclusiveTimeout = 420,
    # Slots a -HighCap request may run in: main, plus the first (n-1) copies. Two games uncapped at once reach only
    # ~200-225 FPS each (docs/multicopy.md), so the default is main alone: one high-cap test at a time.
    [int] $HighCapSlots = 1,
    # The process watched for crashes. Only for testing the loop with a stand-in process (watched by name).
    [string] $GameProcess = 'Spyro-Win64-Shipping',
    # Internal: run this one request (its running\ file) in the slot named -SlotName, then exit.
    [string] $RunRequest,
    [string] $SlotName = 'main',
    # A child running longer than the request's timeout plus this is killed (restart, deploy, settle and travel).
    [int] $ChildGrace = 900,
    # Frozen batch mode (docs/multicopy.md): how many exclusive requests may load ahead at once, each in a slot of
    # its own (~2.5 GB of RAM per game), and how long a loaded one may wait frozen before it is given up on.
    # -PreloadMax 0 turns the mode off: each exclusive request waits for every slot and runs in main, loaded in turn.
    [int] $PreloadMax = 4,
    [int] $MaxPreloadWait = 3600,
    # Internal (child): load the request's game, report ready, and wait to be thawed before running the script.
    [switch] $Preload,
    # CPU placement while a -HighCap test runs (docs/multicopy.md, "Copies beside a high-cap test"): the other slots'
    # games get -CopyAffinity and -CopyPriority, the high-cap test's own game -HighCapAffinity and -HighCapPriority, so
    # the copies' 30 FPS tests and level loads stay off the cores the measured game runs on. An affinity is a
    # logical-processor mask (0xF0000) or P / E (this CPU's performance or efficiency cores); a priority is a
    # ProcessPriorityClass (Idle, BelowNormal, Normal, AboveNormal). Empty leaves it alone. When no high-cap test
    # runs, every game is put back on every processor at Normal. Measured 2026-12-14: it does not keep the high-cap
    # game's framerate (LS102 at 320: 225 FPS beside two working copies at best, 280 alone), so it is off by default.
    [string] $CopyAffinity = '',
    [string] $CopyPriority = '',
    [string] $HighCapAffinity = '',
    [string] $HighCapPriority = ''
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"
. "$PSScriptRoot\GameTest.ps1"

$env:SPYRO_GAMETEST_COORDINATOR = '1'
$dumpInfo = Join-Path $MainRepoRoot 'build\DumpInfo\DumpInfo.exe'

# A request's timeout after the caps above.
function Get-TestTimeout($request) {
    $cap = if ($request.exclusive) { $MaxExclusiveTimeout } else { $MaxTimeout }
    [Math]::Min([int] $request.timeout, $cap)
}

function Log([string] $text) { Write-Host ("[{0:HH:mm:ss}] [{1}] {2}" -f (Get-Date), $SlotName, $text) }

# This slot's game process ($GameDir's; a stand-in -GameProcess is found by name alone).
function Get-SlotGame {
    if ($GameProcess -ne 'Spyro-Win64-Shipping') { return Get-Process -Name $GameProcess -ErrorAction SilentlyContinue | Select-Object -First 1 }
    return Get-GameProcesses -Names 'Spyro-Win64-Shipping' | Select-Object -First 1
}

# Closes $checkout's game, deploys its mods while it is closed, starts it and waits for the level.
# With $level (a test's -Level), the probe's resume note is set to that level while the game is closed, so the
# restart loads straight into it (the right game picked from the menu): no game swap and travel after the
# restart, which crashed at exe+0x115F48B (2026-12-13), and nothing is left for Enter-Level but a check.
function Restart-WithCheckout([string] $checkout, [string] $level) {
    if ($DryRun) { Log "(dry run) would restart $GameDir with $checkout deployed"; return }
    $install = Join-Path $checkout 'tools\Install-UE4SS.ps1'
    if (-not (Test-Path $install)) { throw "No tools\Install-UE4SS.ps1 in $checkout" }
    # SPYRO_GAME_DIR is this slot's game (set for the whole child process), so the checkout's own
    # Install-UE4SS.ps1 deploys into it.
    $note = ''
    if ($level -match '^LS([123])\d\d$') {
        $file = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\Mods\SpyroFpsProbe\resume.txt'
        $note = "; [IO.File]::WriteAllText('$file', '$level $([int]$Matches[1] - 1) 0' + [char]13 + [char]10, [Text.UTF8Encoding]::new(`$false))"
    }
    # Then main's guard: a C++ mod of ours that this checkout's deploy does not know about is disabled
    # (Disable-ForeignCppMods in GameTest.ps1).
    $guard = "; foreach (`$n in @(Disable-ForeignCppMods '$GameDir' '$install')) { Write-Host `"Disabled C++ mod `$n (the test's checkout does not deploy it)`" }"
    $whileClosed = [scriptblock]::Create("& '$install' -ModsOnly -Probe$guard$note")
    & (Join-Path $PSScriptRoot 'Restart-Game.ps1') -WhileClosed $whileClosed -Wait 240
}

# A swap or travel answers "done" as soon as the new level is named, while its sublevels are still streaming
# in, and a probe reload started then crashed the game (2026-12-12, the regression suite's first run). So no
# test starts until three state answers in a row, 4 s apart, show Spyro in the level (the given one, or any
# after a plain restart) with travelling=false swapping=false.
function Wait-LevelSettled([string] $level, [int] $timeoutSeconds = 120) {
    $probe = Join-Path $PSScriptRoot 'Invoke-Probe.ps1'
    # A probe with the `settle` command (2026-12-13, docs/restart-loop.md) judges this itself every 0.2 s: the
    # level loaded and streamed in, no travel, swap, resume, cutscene or text box, for 1.5 s (it presses through
    # a cutscene with a real Space). 1.6-1.8 s instead of >= 12 s of state answers. An older checkout's probe
    # answers "unknown command" and gets the loop below.
    $text = (@(& $probe "settle$(if ($level) { " level=$level" }) timeout=$timeoutSeconds" -Timeout ($timeoutSeconds + 15) -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim()
    if ($LASTEXITCODE -eq 0) { Log "  $text"; return }
    if ($text -notmatch 'unknown command') {
        throw "the level did not settle$(if ($level) { " in $level" }): $text, so the test did not run"
    }
    $want = if ($level) { "level=$level " } else { 'level=LS\d+ ' }
    $deadline = (Get-Date).AddSeconds($timeoutSeconds)
    $settled = 0; $last = ''
    while ($settled -lt 3) {
        if ((Get-Date) -gt $deadline) {
            throw "the level did not settle within $timeoutSeconds s$(if ($level) { " in $level" }) (last state: $last), so the test did not run"
        }
        Start-Sleep -Seconds 4
        $last = (@(& $probe state -Timeout 30 -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim()
        if ($LASTEXITCODE -eq 0 -and "$last " -match $want -and $last -match 'travelling=false swapping=false') { $settled++ } else { $settled = 0 }
    }
    Log "  level settled: $(($last -split ' ' | Where-Object { $_ -like 'level=*' }) -join '')"
}

# Whether the probe says Spyro is in $level now.
function Test-InLevel([string] $level) {
    $text = (@(& (Join-Path $PSScriptRoot 'Invoke-Probe.ps1') state -Timeout 30 -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ')
    return ($LASTEXITCODE -eq 0 -and "$text " -match "level=$level ")
}

# LS1xx is Spyro 1, LS2xx Spyro 2, LS3xx Spyro 3. Travel only works inside the loaded game, so swap first.
function Enter-Level([string] $level) {
    $probe = Join-Path $PSScriptRoot 'Invoke-Probe.ps1'
    $text = @(& $probe "travel $level" -Timeout 300 2>&1 | ForEach-Object { "$_" })
    $text | ForEach-Object { Log "  $_" }
    if ($LASTEXITCODE -eq 0) { return }
    if (($text -join ' ') -match 'another game' -and $level -match '^LS(\d)') {
        Log "  swapping to Spyro $($Matches[1]) first"
        & $probe "swap $($Matches[1])" -Timeout 300 2>&1 | ForEach-Object { Log "  $_" }
        & $probe "travel $level" -Timeout 300 2>&1 | ForEach-Object { Log "  $_" }
        if ($LASTEXITCODE -eq 0) { return }
    }
    throw "could not travel to $level, so the test did not run"
}

# Tests run with vsync off (CLAUDE.md, 2026-12-13): the player's bUseVSync=True sets r.VSync 1, which holds a light
# level at one frame per 320 Hz refresh (Stone Hill standing: 311 against 384 FPS, docs/findings/frame-rate-ceiling.md).
# Set at runtime through the console, which outranks the game setting (ECVF_SetByConsole) and is never written to
# GameUserSettings.ini: the probe's `console` verb, or `eval` with ExecuteConsoleCommand for a probe without it.
# A request with vsync = 'on' (Request-GameTest.ps1 -VSync on: a bug a player reported) gets r.VSync 1.
# Returns how it was set, for result.json: "console" or "eval" (with ", reads <n>" when it could be read back), "dry run"
# or "failed: <answer>".
function Set-TestVSync($request) {
    Set-TestCvar 'r.VSync' $(if ("$($request.vsync)" -eq 'on') { 1 } else { 0 })
}

# Shadows are off in every game (the user, 2026-12-14): Restart-Game.ps1 writes sg.ShadowQuality 0 into each game's
# GameUserSettings.ini before it starts (Config.ps1 Set-ShadowsOff), and the coordinator sets it at runtime too and
# reads it back, as proof in result.json (shadowsSet) and for a game started some other way. 12-32% more FPS in
# the render-bound levels, and no test looks at shadows (docs/findings/frame-rate-ceiling.md). A test measuring
# shadows sets them itself at runtime (tools\tests\game\level_cost.ps1 -Steps 'sq3=sg.ShadowQuality 3').
function Set-TestShadows($request) {
    Set-TestCvar 'sg.ShadowQuality' 0
}

# Sets an int console variable in the slot's game and reads it back (KismetSystemLibrary's int getter through eval;
# in 4.19 it takes a world context first, and the float getter reads an int cvar as 0).
function Set-TestCvar([string] $name, [int] $want) {
    if ($DryRun) { return 'dry run' }
    $probe = Join-Path $PSScriptRoot 'Invoke-Probe.ps1'
    $text = (@(& $probe "console $name $want" -Timeout 20 -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim()
    $how = 'console'
    if ($LASTEXITCODE -ne 0 -and $text -match 'unknown command') {
        $how = 'eval'
        $text = (@(& $probe "eval UEHelpers.GetKismetSystemLibrary():ExecuteConsoleCommand(pc, '$name $want', pc) or '$name $want'" -Timeout 20 -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim()
    }
    if ($LASTEXITCODE -ne 0) { Log "  WARNING: could not set $name $want ($how): $text"; return "failed: $text" }
    $read = (@(& $probe "eval local ok, v = pcall(function() return UEHelpers.GetKismetSystemLibrary():GetConsoleVariableIntValue(pc, '$name') end) return ok and v or '?'" -Timeout 20 -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim() -replace '^ok:\s*', ''
    if ($read -match '^\d+$' -and [int]$read -ne $want) { Log "  WARNING: set $name $want ($how) but it reads $read"; return "failed: set $want ($how), reads $read" }
    Log "  $name $want ($how$(if ($read -match '^\d+$') { ", reads $read" }))"
    return "$how$(if ($read -match '^\d+$') { ", reads $read" })"
}

# The slot's GameUserSettings.ini (the player's settings for the main game). A test may change settings at runtime,
# never on disk: the coordinator compares it around every script, restores it and fails the test if it changed.
# SPYRO_GAMETEST_USERSETTINGS points it elsewhere, {slot} standing for the slot's name (tools\tests\Test-Coordinator.ps1).
# A dry run without it checks nothing (it must never restore the real file under a real coordinator's restart).
function Get-UserSettingsPath {
    if ($env:SPYRO_GAMETEST_USERSETTINGS) { return $env:SPYRO_GAMETEST_USERSETTINGS.Replace('{slot}', $SlotName) }
    if ($DryRun) { return $null }
    return Join-Path $SavedDir 'Config\WindowsNoEditor\GameUserSettings.ini'
}
function Read-UserSettings {
    $f = Get-UserSettingsPath
    if ($f -and (Test-Path -LiteralPath $f)) { return , [IO.File]::ReadAllBytes($f) } else { return $null }
}
function Get-BytesKey($bytes) { if ($null -eq $bytes) { '' } else { [Convert]::ToBase64String($bytes) } }
# The keys whose value differs between two snapshots, as "key: before -> after".
function Compare-UserSettings($before, $after, [string[]] $only) {
    $read = { param($b) $h = [ordered]@{}; if ($b) { foreach ($l in ([Text.Encoding]::UTF8.GetString($b) -split "\r?\n")) { if ($l -match '^([^=;\[]+)=(.*)$') { $h[$Matches[1]] = "$($h[$Matches[1]])$(if ($h.Contains($Matches[1])) { ',' })$($Matches[2])" } } }; $h }
    $a = & $read $before; $b = & $read $after
    foreach ($k in @(@($a.Keys) + @($b.Keys) | Select-Object -Unique)) {
        if ($only -and $k -notin $only) { continue }
        if ("$($a[$k])" -ne "$($b[$k])") { "${k}: $(if ($a.Contains($k)) { $a[$k] } else { '(none)' }) -> $(if ($b.Contains($k)) { $b[$k] } else { '(none)' })" }
    }
}

# A minidump of the hung game (type 0x1000, as docs/probe.md "Touching a text box during a replay" describes; read it with DumpInfo --threads).
function Save-HangDump([int] $gamePid, [string] $path) {
    if (-not ("GameTestDump" -as [type])) {
        Add-Type -TypeDefinition @"
using System; using System.Runtime.InteropServices; using Microsoft.Win32.SafeHandles; using System.IO;
public static class GameTestDump {
    [DllImport("dbghelp.dll", SetLastError = true)]
    static extern bool MiniDumpWriteDump(IntPtr hProcess, uint pid, SafeFileHandle hFile, uint type, IntPtr e, IntPtr u, IntPtr c);
    public static bool Write(System.Diagnostics.Process p, string path) {
        using (var fs = new FileStream(path, FileMode.Create, FileAccess.ReadWrite, FileShare.None))
            return MiniDumpWriteDump(p.Handle, (uint)p.Id, fs.SafeFileHandle, 0x1000, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
    }
}
"@
    }
    try { return [GameTestDump]::Write((Get-Process -Id $gamePid), $path) } catch { Log "  hang dump failed: $_"; return $false }
}

# Collects what a crash left behind into crash.txt and returns a one-line summary.
function Save-CrashReport([string] $doneDir, [datetime] $since, [string] $extraDump) {
    $crashRoot = Join-Path $SavedDir 'Crashes'
    $lines = New-Object System.Collections.Generic.List[string]
    $dumps = @()
    foreach ($d in Get-ChildItem $crashRoot -Directory -ErrorAction SilentlyContinue | Where-Object { $_.CreationTime -ge $since }) {
        $lines.Add("crash folder: $($d.FullName)")
        $dumps += @(Get-ChildItem $d.FullName -Filter *.dmp -ErrorAction SilentlyContinue | ForEach-Object FullName)
    }
    if ($extraDump -and (Test-Path $extraDump)) { $dumps += $extraDump }
    $summary = $null
    foreach ($dmp in $dumps) {
        $lines.Add("== $dmp")
        if (-not (Test-Path $dumpInfo)) { $lines.Add("(no ${dumpInfo}: dotnet build tools/DumpInfo -c Release -o build/DumpInfo)"); continue }
        $stack = @(& $dumpInfo $dmp 40 2>&1 | ForEach-Object { "$_" })
        try {
            $named = @($stack | & (Join-Path $PSScriptRoot 'Resolve-Ue4ssStack.ps1') 2>$null | ForEach-Object { "$_" })
            if ($named.Count) { $stack = $named }
        } catch { }
        $stack | ForEach-Object { $lines.Add($_) }
        if (-not $summary) { $summary = ($stack | Where-Object { $_ -match '!|\+0x' } | Select-Object -First 1) }
    }
    # Only this slot's exe: another copy's crash names its own path.
    $exePath = $GameExe.ToLowerInvariant()
    $events = Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'Application Error'; StartTime = $since } -ErrorAction SilentlyContinue |
        Where-Object { $_.Message -match $GameProcess -and ($GameProcess -ne 'Spyro-Win64-Shipping' -or ($_.Message -replace '/', '\').ToLowerInvariant().Contains($exePath)) }
    foreach ($e in $events) {
        $lines.Add("== Application Error $($e.TimeCreated)")
        $lines.Add($e.Message)
        if (-not $summary -and $e.Message -match 'Faulting module name: ([^,]+), .*Exception code: (0x[0-9a-f]+)') { $summary = "$($Matches[1]) $($Matches[2])" }
    }
    if (-not $lines.Count) { $lines.Add('no crash folder, dump or Application Error event (closed or killed without a crash report)') }
    [IO.File]::WriteAllLines((Join-Path $doneDir 'crash.txt'), $lines)
    return $summary
}

# Runs one request in this process's slot ($GameDir) and writes its result.json.
function Invoke-Request($request) {
    $id = $request.id
    $doneDir = Join-Path (Get-GameTestPath 'done') $id
    New-Item -ItemType Directory -Force $doneDir | Out-Null
    $out = Join-Path $doneDir 'output.txt'
    $started = Get-Date
    $status = 'error'; $exitCode = $null; $note = $null; $deployed = $null; $scriptStarted = $null; $waited = $null
    $vsync = if ("$($request.vsync)" -eq 'on') { 'on' } else { 'off' }; $vsyncSet = $null
    $shadows = 'off'; $shadowsSet = $null; $settingsChanged = $null; $gameStarted = $null
    $settingsBefore = Read-UserSettings
    try {
        Log "test $id ($($request.worker)$(if ($request.exclusive) { ', exclusive' } elseif ($request.highCap) { ', high cap' })$(if ($vsync -eq 'on') { ', vsync on' })): $($request.script)"
        Restart-WithCheckout $request.checkout $request.level
        $deployed = $request.checkout
        if (-not $DryRun) {
            Wait-LevelSettled
            if ($request.level -and -not (Test-InLevel $request.level)) { Enter-Level $request.level; Wait-LevelSettled $request.level }
        }
        $vsyncSet = Set-TestVSync $request
        $shadowsSet = Set-TestShadows $request
        # The player's vsync and frame limit across the restart: the game or the previous test's game on exit.
        # (Restart-Game.ps1 itself writes the window size keys and sg.ShadowQuality=0 there.)
        $restartChange = @(Compare-UserSettings $settingsBefore (Read-UserSettings) @('bUseVSync', 'FrameRateLimit'))
        if ($restartChange.Count) { Log "  WARNING: GameUserSettings.ini changed during the restart: $($restartChange -join '; ')"; $settingsChanged = @($restartChange | ForEach-Object { "during the restart: $_" }) }
        $game = Get-SlotGame
        if (-not $game -and -not $DryRun) { throw 'the game is not running after the restart' }
        $deadlineFrom = $started
        if ($Preload) {
            # Frozen batch mode: loaded, so say so and wait. The coordinator freezes this game (the whole
            # process) and thaws it when the machine is free, then writes the go file. Nothing watches the game
            # meanwhile: a frozen window reads as Not Responding, which is not a hang.
            Write-JsonAtomic "$RunRequest.ready" ([ordered]@{ pid = $(if ($game) { $game.Id } else { $null }); at = (Get-Date -Format o) })
            Log "  loaded; waiting (frozen) for the machine"
            $waitFrom = Get-Date
            while (-not (Test-Path -LiteralPath "$RunRequest.go")) { Start-Sleep -Milliseconds 500 }
            $waited = ((Get-Date) - $waitFrom).TotalSeconds
            Log ("  thawed after {0:N0} s; settling" -f $waited)
            # The script's timeout counts from here, not from the restart.
            $deadlineFrom = Get-Date
            if (-not $DryRun) { Wait-LevelSettled $request.level 60 }
            $game = Get-SlotGame
            if (-not $game -and -not $DryRun) { throw 'the game is not running after the thaw' }
            $vsyncSet = Set-TestVSync $request
            $shadowsSet = Set-TestShadows $request
        }
        $settingsAtScript = Read-UserSettings
        # When the game process started: driver settings (an NVIDIA profile) are read at launch, so a framerate is
        # comparable only between runs whose games started under the same ones.
        if ($game) { try { $gameStarted = $game.StartTime.ToString('o') } catch { } }
        $env:SPYRO_GAMETEST_ID = $id
        $env:SPYRO_GAMETEST_SLOT = $SlotName
        $env:SPYRO_GAMETEST_VSYNC = $vsync   # what the coordinator set (off, or on for -VSync on)
        $env:SPYRO_GAMETEST_SHADOWS = $shadows   # off: sg.ShadowQuality 0
        $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$($request.script)`"") +
            @($request.arguments | ForEach-Object { if ($_ -match '\s') { "`"$_`"" } else { $_ } })
        $errFile = "$out.stderr"
        $scriptStarted = Get-Date   # for tools\Measure-GameTestTimes.ps1
        $p = Start-Process powershell.exe -ArgumentList $argList -WorkingDirectory $request.checkout -NoNewWindow `
            -RedirectStandardOutput $out -RedirectStandardError $errFile -PassThru
        # Without touching the handle now, Windows PowerShell never reports the exit code.
        $null = $p.Handle
        $deadline = $deadlineFrom.AddSeconds((Get-TestTimeout $request))
        $notResponding = $null
        $hangDump = $null
        while (-not $p.WaitForExit(2000)) {
            if ($game) {
                $game.Refresh()
                if ($game.HasExited) {
                    & taskkill.exe /T /F /PID $p.Id | Out-Null
                    $status = 'crashed'; $note = "the game exited during the test$(try { if ($game.ExitCode -ne $null) { " (exit code $($game.ExitCode))" } } catch { })"
                    break
                }
                if (-not $game.Responding) {
                    if (-not $notResponding) { $notResponding = Get-Date }
                    elseif (((Get-Date) - $notResponding).TotalSeconds -ge $HangSeconds) {
                        & taskkill.exe /T /F /PID $p.Id | Out-Null
                        $hangDump = Join-Path $doneDir 'hang.dmp'
                        Log "  game Not Responding for $HangSeconds s: dumping and killing it"
                        $null = Save-HangDump $game.Id $hangDump
                        Stop-Process -Id $game.Id -Force -ErrorAction SilentlyContinue
                        $status = 'hung'; $note = "the game stopped responding for $HangSeconds s"
                        break
                    }
                } else { $notResponding = $null }
            }
            if ((Get-Date) -gt $deadline) {
                & taskkill.exe /T /F /PID $p.Id | Out-Null
                $status = 'timeout'; $note = "stopped after $(Get-TestTimeout $request) s"
                break
            }
        }
        if ($p.HasExited -and $status -eq 'error') {
            $p.WaitForExit()
            $exitCode = $p.ExitCode
            $status = if ($exitCode -eq 0) { 'passed' } else { 'failed' }
        }
        if (Test-Path $errFile) {
            $err = Get-Content -LiteralPath $errFile -Raw
            if ($err) { Add-Content -LiteralPath $out -Value "`n--- stderr ---`n$err" }
            Remove-Item -LiteralPath $errFile
        }
        if ($game -and $status -in 'passed', 'failed', 'timeout') {
            # A crash in the last moments, after the script had already finished.
            Start-Sleep -Seconds 2
            $game.Refresh()
            if ($game.HasExited) { $note = "the game exited right after the test (script status $status)"; $status = 'crashed' }
        }
        # The player's settings file must come out as it went in.
        $settingsAfter = Read-UserSettings
        if ((Get-UserSettingsPath) -and (Get-BytesKey $settingsAtScript) -ne (Get-BytesKey $settingsAfter)) {
            $diff = @(Compare-UserSettings $settingsAtScript $settingsAfter)
            if (-not $diff.Count) { $diff = @('rewritten, no value changed') }
            if ($settingsAtScript) { [IO.File]::WriteAllBytes((Get-UserSettingsPath), $settingsAtScript) }
            $settingsChanged = @(@($settingsChanged) + @($diff | ForEach-Object { "during the test: $_" }) | Where-Object { $_ })
            $why = "the test wrote GameUserSettings.ini ($($diff -join '; ')); restored"
            Log "  FAILED: $why"
            $note = if ($note) { "$note; $why" } else { $why }
            if ($status -eq 'passed') { $status = 'failed' }
            Add-Content -LiteralPath $out -Value "`n--- coordinator: $why ---"
        }
        if ($status -in 'crashed', 'hung') {
            $summary = Save-CrashReport $doneDir $started $hangDump
            if ($summary) { $note = "$note; $summary" }
            Log "  $note (crash.txt)"
        }
    } catch {
        $note = "$_"
        Add-Content -LiteralPath $out -Value "`n--- coordinator error ---`n$_"
        Log "  error: $_"
        # A game that died during the restart, settle or travel is a crash, not just an error.
        if (-not $DryRun -and $status -eq 'error' -and $deployed -and -not (Get-SlotGame)) {
            $status = 'crashed'
            $summary = Save-CrashReport $doneDir $started $null
            $note = "the game exited before the script ran ($note)$(if ($summary) { "; $summary" })"
            Log "  $note (crash.txt)"
        }
    } finally {
        Remove-Item Env:\SPYRO_GAMETEST_ID -ErrorAction SilentlyContinue
        Remove-Item Env:\SPYRO_GAMETEST_SLOT -ErrorAction SilentlyContinue
        Remove-Item Env:\SPYRO_GAMETEST_VSYNC -ErrorAction SilentlyContinue
    }
    $ue4ssLog = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'
    if (-not $DryRun -and (Test-Path $ue4ssLog)) {
        # UE4SS starts its log over each launch, so this is the whole launch the test ran in.
        try { Copy-Item -LiteralPath $ue4ssLog (Join-Path $doneDir 'ue4ss.log') } catch { }
    }
    # Every slot the coordinator had (tools\Get-TestThroughput.ps1 counts idle copies from it).
    $coordSlots = try { @((Get-GameTestCoordinator).slots | ForEach-Object { $_.name }) } catch { @() }
    Write-JsonAtomic (Join-Path $doneDir 'result.json') ([ordered]@{
        id = $id; worker = $request.worker; checkout = $request.checkout; script = $request.script
        arguments = @($request.arguments); level = $request.level; priority = $request.priority; main = [bool] $request.main
        coordinatorSlots = $coordSlots
        status = $status; exitCode = $exitCode; note = $note
        slot = $SlotName; gameDir = $GameDir; exclusive = [bool] $request.exclusive; highCap = [bool] $request.highCap; deployed = $deployed
        started = $started.ToString('o'); seconds = [math]::Round(((Get-Date) - $started).TotalSeconds, 1)
        scriptStarted = if ($scriptStarted) { $scriptStarted.ToString('o') } else { $null }
        preloaded = [bool] $Preload; waitedFrozen = if ($waited -ne $null) { [math]::Round($waited, 1) } else { $null }
        vsync = $vsync; vsyncSet = $vsyncSet; shadows = $shadows; shadowsSet = $shadowsSet; settingsChanged = $settingsChanged; gameStarted = $gameStarted
    })
    Log "  -> $id $status$(if ($exitCode -ne $null) { " (exit $exitCode)" })"
}

# ---- child: one request in one slot ----
if ($RunRequest) {
    $request = Get-Content -LiteralPath $RunRequest -Raw | ConvertFrom-Json
    Invoke-Request $request
    exit 0
}

# ---- the coordinator ----
foreach ($d in 'queue', 'running', 'done') { New-Item -ItemType Directory -Force (Get-GameTestPath $d) | Out-Null }
Remove-Item -LiteralPath (Get-GameTestPath 'stop') -ErrorAction SilentlyContinue

$existing = Get-GameTestCoordinator
if ($existing -and $existing.pid -ne $PID) { throw "Another coordinator is running (pid $($existing.pid))." }

# A slot's state. phase: idle, preparing (a preloading child restarting and loading its game), ready (loaded and
# frozen, waiting for the machine), running (a test's script, or a whole ordinary test). frozen: its game's
# processes are suspended (a loaded exclusive test waiting, or an idle game while an exclusive test runs).
function New-Slot([string] $name, [string] $dir) {
    [pscustomobject]@{ name = $name; gameDir = $dir; proc = $null; request = $null; runningFile = $null; started = $null
        deployed = $null; gameOpen = $true; phase = 'idle'; preload = $false; frozen = $false; frozenPids = @(); goAt = $null; readyAt = $null; order = 0
        priority = 0; basePriority = 0; placement = 'default'; placedPids = '' }
}

# Slots: the game this was started for (the install, or SPYRO_GAME_DIR), then each copy.
# -Copies a,b from powershell -File arrives as one string.
$Copies = @($Copies | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$slots = New-Object System.Collections.Generic.List[object]
$slots.Add((New-Slot 'main' $GameDir))
foreach ($c in $Copies) {
    if ($c -notmatch '^[A-Za-z0-9]{1,16}$' -or $c -eq 'main') { throw "Bad copy name '$c'." }
    $dir = Join-Path $CopiesRoot $c
    if (-not $DryRun -and -not (Test-Path -LiteralPath (Join-Path $dir 'gamecopy.json'))) {
        throw "No game copy at $dir (make it with tools\New-GameCopy.ps1 -Name $c)."
    }
    $slots.Add((New-Slot $c $dir))
}

$state = @{ state = 'starting' }
$myStart = (Get-Process -Id $PID).StartTime.ToString('o')
# The commit this coordinator's code was loaded from, and when (the pid is the hosting shell's, which can be
# much older): tools\Update-AfterMerge.ps1 restarts it only when its own files differ from main's.
$myCode = try { git -C $RepoRoot rev-parse HEAD 2>$null } catch { $null }
$myLoaded = Get-Date -Format o
# Rewritten on every state change. Readers trust it while process $PID with this start time is alive.
# "current" is the main slot's test, which is all a checkout from before slots existed reads.
# The heartbeat is rewritten every poll, so one that cannot be written is logged and skipped: it must never stop
# the coordinator (a failed write did, at 23:33 on 2026-12-13).
function Update-Heartbeat {
    $main = $slots[0]
    try {
    Write-JsonAtomic (Get-GameTestPath 'coordinator.json') ([ordered]@{
        pid = $PID; processStart = $myStart; code = $myCode; loaded = $myLoaded; state = $state.state
        current = $(if ($main.request) { $main.request.id } else { $null })
        slots = @($slots | ForEach-Object { [ordered]@{ name = $_.name; gameDir = $_.gameDir; current = $(if ($_.request) { $_.request.id } else { $null }); exclusive = [bool]($_.request -and $_.request.exclusive); highCap = [bool]($_.request -and $_.request.highCap); phase = $_.phase; frozen = [bool] $_.frozen; placement = $_.placement } })
        updated = (Get-Date -Format o); dryRun = [bool] $DryRun
    })
    } catch { Write-Warning "heartbeat not written: $_" }
}
Update-Heartbeat

$badInARow = 0
$SlotName = 'coord'

# Can this checkout's tools run a test in a game copy? Its Restart-Game.ps1 has to touch only its own
# game's processes (Config.ps1's Get-GameProcesses came with that), or it would close every copy's game.
function Test-CopyAware([string] $checkout) {
    $cfg = Join-Path $checkout 'tools\Config.ps1'
    return (Test-Path -LiteralPath $cfg) -and (Select-String -LiteralPath $cfg -Pattern 'function Get-GameProcesses' -Quiet)
}

# Freezing a slot's game: every process started from its folder (Spyro.exe and the shipping exe), suspended whole
# with NtSuspendProcess. A frozen game costs no CPU (docs/multicopy.md, "Frozen copies"). In a dry run only the
# flag changes.
if (-not ('GameTestFreeze' -as [type])) {
    Add-Type -TypeDefinition @"
using System; using System.Runtime.InteropServices;
public static class GameTestFreeze {
    [DllImport("ntdll.dll")] static extern int NtSuspendProcess(IntPtr h);
    [DllImport("ntdll.dll")] static extern int NtResumeProcess(IntPtr h);
    [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(uint a, bool i, int pid);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    static int Call(int pid, bool suspend) {
        IntPtr h = OpenProcess(0x0800, false, pid);
        if (h == IntPtr.Zero) return -1;
        try { return suspend ? NtSuspendProcess(h) : NtResumeProcess(h); } finally { CloseHandle(h); }
    }
    public static int Suspend(int pid) { return Call(pid, true); }
    public static int Resume(int pid) { return Call(pid, false); }
}
"@
}
function Suspend-SlotGame($slot) {
    if ($slot.frozen) { return }
    if (-not $DryRun) {
        $slot.frozenPids = @(Get-GameProcesses -Dir $slot.gameDir | ForEach-Object Id)
        foreach ($p in $slot.frozenPids) { $null = [GameTestFreeze]::Suspend($p) }
        if (-not $slot.frozenPids.Count) { return }
    }
    $slot.frozen = $true
    Log "froze the game in slot $($slot.name)"
    Update-Heartbeat
}
function Resume-SlotGame($slot) {
    if (-not $slot.frozen) { return }
    foreach ($p in $slot.frozenPids) { $null = [GameTestFreeze]::Resume($p) }
    $slot.frozenPids = @(); $slot.frozen = $false
    Log "thawed the game in slot $($slot.name)"
    Update-Heartbeat
}
# ---- CPU placement beside a high-cap test (-CopyAffinity, -CopyPriority, -HighCapAffinity, -HighCapPriority) ----
# A logical-processor mask from 0x..., a number, or P / E: this CPU's performance or efficiency cores (on the
# i7-12700K, P = 0xFFFF, logical 0-15, and E = 0xF0000, logical 16-19). $null for '' (leave alone).
function Get-CoreMask([string] $spec) {
    if (-not $spec) { return $null }
    if ($spec -match '^0x([0-9a-f]+)$') { return [Convert]::ToInt64($Matches[1], 16) }
    if ($spec -match '^\d+$') { return [int64] $spec }
    if ($spec -notin 'P', 'E') { throw "Bad affinity '$spec': a mask (0xF0000) or P / E." }
    if (-not ('GameTestCpu' -as [type])) {
        Add-Type -TypeDefinition @"
using System; using System.Runtime.InteropServices;
public static class GameTestCpu {
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetLogicalProcessorInformationEx(int rel, IntPtr buf, ref int len);
    // The mask of the cores with the highest (performance) or lowest (efficiency) EfficiencyClass.
    public static long Mask(bool performance) {
        int len = 0; GetLogicalProcessorInformationEx(0, IntPtr.Zero, ref len);
        IntPtr buf = Marshal.AllocHGlobal(len);
        try {
            if (!GetLogicalProcessorInformationEx(0, buf, ref len)) return 0;
            int best = performance ? -1 : 256; long mask = 0;
            for (int off = 0; off < len; ) {
                IntPtr p = new IntPtr(buf.ToInt64() + off);
                int rel = Marshal.ReadInt32(p), size = Marshal.ReadInt32(p, 4);
                if (rel == 0) {   // RelationProcessorCore: Flags, EfficiencyClass, Reserved[20], GroupCount, GroupMask[0]
                    int eff = Marshal.ReadByte(p, 9); long m = Marshal.ReadInt64(p, 32);
                    if (eff == best) mask |= m;
                    else if (performance ? eff > best : eff < best) { best = eff; mask = m; }
                }
                off += size;
            }
            return mask;
        } finally { Marshal.FreeHGlobal(buf); }
    }
}
"@
    }
    $m = [GameTestCpu]::Mask($spec -eq 'P')
    if (-not $m) { throw "Could not read this CPU's $spec cores." }
    return $m
}
$allCpus = [int64]([Math]::Pow(2, [Environment]::ProcessorCount) - 1)
$placementOn = [bool]($CopyAffinity -or $CopyPriority -or $HighCapAffinity -or $HighCapPriority)
$placements = @{
    default = @{ mask = $allCpus; priority = 'Normal' }
    copy    = @{ mask = (Get-CoreMask $CopyAffinity); priority = $CopyPriority }
    highcap = @{ mask = (Get-CoreMask $HighCapAffinity); priority = $HighCapPriority }
}
# Puts a slot's game processes in a placement (default, copy or highcap), once per set of processes: a game
# relaunched under a placement is picked up on the next poll. A frozen game takes it too.
function Set-SlotPlacement($slot, [string] $name) {
    if ($DryRun) {
        if ($slot.placement -ne $name) { Log "placement: slot $($slot.name) -> $name"; $slot.placement = $name; Update-Heartbeat }
        return
    }
    $procs = @(Get-GameProcesses -Dir $slot.gameDir)
    $pids = ($procs | ForEach-Object Id | Sort-Object) -join ','
    if ($slot.placement -eq $name -and ($name -eq 'default' -or $slot.placedPids -eq $pids)) { return }
    $want = $placements[$name]
    foreach ($p in $procs) {
        try { if ($want.mask) { $p.ProcessorAffinity = [IntPtr] $want.mask } } catch { Log "  placement: affinity of pid $($p.Id) failed: $_" }
        try { if ($want.priority) { $p.PriorityClass = $want.priority } } catch { Log "  placement: priority of pid $($p.Id) failed: $_" }
    }
    if ($procs.Count -and ($slot.placement -ne $name -or $slot.placedPids -ne $pids)) {
        Log ("placement: slot {0} -> {1} (affinity 0x{2:X}, {3}; pids {4})" -f $slot.name, $name, $(if ($want.mask) { $want.mask } else { 0 }), $(if ($want.priority) { $want.priority } else { 'priority unchanged' }), $pids)
    }
    $slot.placement = $name; $slot.placedPids = $pids
    Update-Heartbeat
}
# While a high-cap test runs, its game gets the highcap placement and every other slot's the copy one.
function Update-Placements {
    if (-not $placementOn) { return }
    $hc = @($slots | Where-Object { $_.proc -and $_.request.highCap -and $_.phase -eq 'running' })
    foreach ($s in $slots) {
        $name = if (-not $hc.Count) { 'default' } elseif ($hc -contains $s) { 'highcap' } else { 'copy' }
        Set-SlotPlacement $s $name
    }
}

# Must this request run in main? Video (OBS can't tell the games apart), tools that find the game by process
# name, and Request-GameTest.ps1 -Main.
function Test-NeedsMain($request) {
    if ($request.main) { return $true }
    return ("$($request.script) $($request.arguments -join ' ')" -match 'video|Record-Clip|Measure-FrameTime|Tour-Unattended|Sweep-AllGames|Test-EnemyAnims|Capture-FlameParticles|Watch-Game')
}

# A test that records video needs the only game window: OBS's window capture can't tell the copies' windows apart,
# so tools\Record-Clip.ps1 refuses while more than one game runs, and in frozen batch mode the copies' games stay
# open (frozen) between tests. Every clip failed that way until 2026-12-14 (smart-replay's LS224 clip: "4 games are
# running"). Such a test is run like an old checkout's: after every slot is done, with the copies' games closed.
# Tests that record video need the only game window: video_clip.ps1, Record-Clip.ps1, or a script's own -Clip switch
function Test-NeedsOnlyGame($request) {
    return ("$($request.script) $($request.arguments -join ' ')" -match 'video|Record-Clip|(^|\s)-Clip\b')
}

function Close-SlotGame($slot) {
    Resume-SlotGame $slot   # a frozen process can't be asked to close
    if ($DryRun) { if ($slot.gameOpen) { Log "(dry run) would close the game in slot $($slot.name)" }; $slot.gameOpen = $false; return }
    $procs = @(Get-GameProcesses -Dir $slot.gameDir)
    if ($procs.Count) { Log "closing the game in slot $($slot.name)" }
    foreach ($p in $procs) { $null = $p.CloseMainWindow() }
    foreach ($p in $procs) { if (-not $p.WaitForExit(20000)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
    $slot.gameOpen = $false
}

function Start-SlotRequest($slot, $file, $request, [switch] $Preload, [int] $Priority = 0) {
    $runningFile = Join-Path (Get-GameTestPath 'running') $file.Name
    try { Move-Item -LiteralPath $file.FullName $runningFile -ErrorAction Stop } catch { return $false }
    # The child reads the request from here, with any exclusive mark the coordinator added.
    Write-JsonAtomic $runningFile $request
    Resume-SlotGame $slot   # an idle game frozen during an exclusive test; the child restarts it
    $script:startOrder++
    $slot.request = $request; $slot.runningFile = $runningFile; $slot.started = Get-Date; $slot.gameOpen = $true
    $slot.preload = [bool] $Preload; $slot.phase = if ($Preload) { 'preparing' } else { 'running' }; $slot.goAt = $null; $slot.order = $script:startOrder
    # Base priority (unaged); the loop ages it every poll, so a test waiting loaded keeps its place (Get-AgedPriority).
    $slot.basePriority = $Priority; $slot.priority = Get-AgedPriority $Priority $request.id
    Update-Heartbeat
    $saved = $env:SPYRO_GAME_DIR
    $env:SPYRO_GAME_DIR = $slot.gameDir
    try {
        $childArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", '-RunRequest', "`"$runningFile`"",
            '-SlotName', $slot.name, '-HangSeconds', $HangSeconds, '-GameProcess', $GameProcess)
        if ($DryRun) { $childArgs += '-DryRun' }
        if ($Preload) { $childArgs += '-Preload' }
        $slot.proc = Start-Process powershell.exe -ArgumentList $childArgs -NoNewWindow -PassThru
        $null = $slot.proc.Handle
    } finally { $env:SPYRO_GAME_DIR = $saved }
    Log "test $($request.id) -> slot $($slot.name)$(if ($request.exclusive) { ' (exclusive)' } elseif ($request.highCap) { ' (high cap)' })$(if ($Preload) { ', loading ahead' })"
    return $true
}

# A test loaded ahead but never let go goes back to the queue unrun, its game thawed (stopping, or waiting frozen
# past -MaxPreloadWait, e.g. behind a long run of higher-priority tests).
function Undo-SlotPreload($slot, [string] $why) {
    Log "${why}: test $($slot.request.id) in slot $($slot.name) goes back to the queue"
    & taskkill.exe /T /F /PID $slot.proc.Id | Out-Null
    $null = $slot.proc.WaitForExit(10000)
    Resume-SlotGame $slot
    foreach ($x in "$($slot.runningFile).ready", "$($slot.runningFile).go") { Remove-Item -LiteralPath $x -ErrorAction SilentlyContinue }
    Move-Item -LiteralPath $slot.runningFile (Join-Path (Get-GameTestPath 'queue') (Split-Path $slot.runningFile -Leaf)) -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath (Join-Path (Get-GameTestPath 'done') $slot.request.id) -Recurse -Force -ErrorAction SilentlyContinue
    $slot.proc = $null; $slot.request = $null; $slot.runningFile = $null; $slot.started = $null
    $slot.phase = 'idle'; $slot.preload = $false; $slot.goAt = $null; $slot.priority = 0; $slot.basePriority = 0
}

# A finished child: its result, the bad-in-a-row count, the slot freed.
function Complete-Slot($slot) {
    $id = $slot.request.id
    $doneDir = Join-Path (Get-GameTestPath 'done') $id
    $resultFile = Join-Path $doneDir 'result.json'
    if (-not (Test-Path -LiteralPath $resultFile)) {
        New-Item -ItemType Directory -Force $doneDir | Out-Null
        Write-JsonAtomic $resultFile ([ordered]@{
            id = $id; worker = $slot.request.worker; checkout = $slot.request.checkout; script = $slot.request.script
            status = 'error'; exitCode = $null; note = 'the coordinator child for this test died without a result'
            slot = $slot.name; gameDir = $slot.gameDir; exclusive = [bool] $slot.request.exclusive; deployed = $null; preloaded = [bool] $slot.preload
            started = $slot.started.ToString('o'); seconds = [math]::Round(((Get-Date) - $slot.started).TotalSeconds, 1)
        })
    }
    $res = Get-Content -LiteralPath $resultFile -Raw | ConvertFrom-Json
    if ($res.deployed) { $slot.deployed = $res.deployed }
    $wasExclusive = [bool] $slot.request.exclusive
    Resume-SlotGame $slot   # a child that died while its game was frozen
    foreach ($x in $slot.runningFile, "$($slot.runningFile).ready", "$($slot.runningFile).go") { Remove-Item -LiteralPath $x -ErrorAction SilentlyContinue }
    $slot.proc = $null; $slot.request = $null; $slot.runningFile = $null; $slot.started = $null
    $slot.phase = 'idle'; $slot.preload = $false; $slot.goAt = $null; $slot.priority = 0; $slot.basePriority = 0
    # Idle games frozen for an exclusive test are thawed when it ends (Invoke-Probe may talk to an idle slot);
    # the next exclusive test freezes them again.
    if ($wasExclusive) { foreach ($s in $slots) { if (-not $s.proc -and $s.frozen) { Resume-SlotGame $s } } }
    Update-Heartbeat
    if ($res.status -in 'crashed', 'hung', 'error') { $script:badInARow++ } else { $script:badInARow = 0 }
    if ($script:badInARow -ge $MaxBadInARow) {
        $why = "paused by the coordinator: $($script:badInARow) tests in a row crashed, hung or could not start (last: $id in slot $($res.slot), $($res.status), $($res.note)). Delete this file to resume."
        [IO.File]::WriteAllText((Get-GameTestPath 'pause'), $why)
        Log "PAUSED: $why"
        $script:badInARow = 0
    }
}

Log "coordinator up (pid $PID), slots $(($slots | ForEach-Object { "$($_.name)=$($_.gameDir)" }) -join ', '), queue $(Get-GameTestPath 'queue')$(if ($DryRun) { ' [dry run]' })"
$restored = $false
try {
    # A request left in running\ by a coordinator that died is put back at the head of the queue, and its
    # loaded-ahead markers (.ready, .go) are dropped: left behind, a .ready would read as "loaded" the moment the
    # request started again, before its game had even restarted.
    foreach ($f in Get-ChildItem (Get-GameTestPath 'running') -Filter *.json) {
        Move-Item -LiteralPath $f.FullName (Join-Path (Get-GameTestPath 'queue') $f.Name) -Force
    }
    Get-ChildItem (Get-GameTestPath 'running') -File | Where-Object { $_.Name -match '\.json\.(ready|go)$' } |
        Remove-Item -Force -ErrorAction SilentlyContinue
    $nextPrune = [datetime]::MinValue
    while ($true) {
        # Finished sessions' standing priorities (merged or deleted checkouts), every few minutes.
        if ((Get-Date) -ge $nextPrune) {
            $nextPrune = (Get-Date).AddMinutes(5)
            try {
                $pr = Update-StalePriorities
                if ($pr.Parked.Count) { Log "priorities: dormant (merged) $($pr.Parked -join ', ')" }
                if ($pr.Restored.Count) { Log "priorities: active again $($pr.Restored -join ', ')" }
                if ($pr.Dropped.Count) { Log "priorities: dropped (checkout deleted) $($pr.Dropped -join ', ')" }
            } catch { Log "priorities: prune failed: $_" }
        }
        # Reap finished children; kill one that outlived its test's timeout by far.
        foreach ($slot in $slots) {
            if (-not $slot.proc) { continue }
            if ($slot.proc.HasExited) { Complete-Slot $slot; continue }
            # A loading-ahead child says it is loaded with a .ready file: freeze its game until the machine is free.
            if ($slot.phase -eq 'preparing' -and (Test-Path -LiteralPath "$($slot.runningFile).ready")) {
                $slot.phase = 'ready'; $slot.readyAt = Get-Date
                Log ("slot {0}: test {1} loaded in {2:N0} s" -f $slot.name, $slot.request.id, ((Get-Date) - $slot.started).TotalSeconds)
                Suspend-SlotGame $slot
                Update-Heartbeat
            }
            # Limits: loading ($ChildGrace), waiting frozen ($MaxPreloadWait), then the test's timeout plus
            # $ChildGrace from when it was let go (or from the start, for a test that never waited).
            $from = if ($slot.goAt) { $slot.goAt } elseif ($slot.phase -eq 'ready') { $slot.readyAt } else { $slot.started }
            $limit = switch ($slot.phase) { 'preparing' { $ChildGrace } 'ready' { $MaxPreloadWait } default { (Get-TestTimeout $slot.request) + $ChildGrace } }
            if (((Get-Date) - $from).TotalSeconds -gt $limit) {
                if ($slot.phase -eq 'ready') { Undo-SlotPreload $slot "slot $($slot.name) waited frozen over $limit s"; Update-Heartbeat; continue }
                Log "slot $($slot.name): test $($slot.request.id) still $($slot.phase) after $limit s; stopping it"
                & taskkill.exe /T /F /PID $slot.proc.Id | Out-Null
                $null = $slot.proc.WaitForExit(10000)
                Complete-Slot $slot
            }
        }
        $busy = @($slots | Where-Object { $_.proc })
        $stopping = Test-Path (Get-GameTestPath 'stop')
        $paused = Test-Path (Get-GameTestPath 'pause')
        if ($stopping) {
            # Tests loaded ahead but not started go back to the queue (a later coordinator runs them).
            foreach ($slot in @($slots | Where-Object { $_.proc -and $_.phase -in 'preparing', 'ready' })) { Undo-SlotPreload $slot 'stopping' }
            Update-Heartbeat
            $busy = @($slots | Where-Object { $_.proc })
            if (-not $busy.Count) { break }
            Start-Sleep -Seconds $Poll; continue
        }

        # The queue in serving order. An exclusive request from a checkout that predates copies waits for every
        # slot and holds back everything behind it. A high-cap request runs only in a high-cap slot (main, or the first
        # -HighCapSlots), one per such slot; while it waits for one, ordinary requests behind it still start
        # in free copies, but none takes a high-cap slot from it. Ordinary requests take a copy before main,
        # so main is usually free when a high-cap request comes.
        # Frozen batch mode (docs/multicopy.md): an exclusive request loads ahead in a slot of its own while
        # other tests run, is frozen once loaded, and is let go only when nothing else is loading or running:
        # the loaded one highest in the queue (priority, then the order it started loading) is thawed and runs
        # alone, every other game frozen or closed. So loads overlap, scripts never do.
        # No head-of-line blocking: an exclusive request that can't load yet (it needs main and main is busy, or
        # the free slots are ones it can't use) keeps its place but doesn't stop the scan, so exclusive requests
        # behind it load ahead in slots it can't use. Main is left to tests that need it while one is queued.
        # The scan comes before the let-go: when a test ends, a higher-priority exclusive request starts loading
        # first and is let go before a lower one that was already waiting loaded (letting that one go at once
        # would make the higher one wait a whole test).
        $exclusiveRunning = @($busy | Where-Object { $_.request.exclusive -and $_.phase -eq 'running' }).Count -gt 0
        # Loaded tests age like queued ones (Get-AgedPriority), so the guards and the let-go below compare like with like.
        foreach ($s in $slots) { if ($s.request) { $s.priority = Get-AgedPriority $s.basePriority $s.request.id } }
        if (-not $paused -and -not $exclusiveRunning) {
            # While a loaded-ahead exclusive request waits, nothing ordinary of its priority or lower starts (it
            # would hold it back); a higher-priority ordinary request still does, and the loaded one waits for it.
            # An exclusive request seen ahead in the queue holds back every ordinary one behind it.
            $holdOrdinary = $false
            $preloadTop = @($slots | Where-Object { $_.proc -and $_.preload } | ForEach-Object { $_.priority } | Sort-Object -Descending) | Select-Object -First 1
            $hcSlots = @($slots | Select-Object -First ([Math]::Max(1, $HighCapSlots)))
            $reserved = $false   # a high-cap request ahead is waiting for a high-cap slot
            $queue = @(Get-GameTestQueue)
            # An exclusive request that must run in main is queued: other exclusive requests load in copies.
            $mainWanted = @($queue | Where-Object { $_.Request -and $_.Request.exclusive -and (Test-NeedsMain $_.Request) }).Count -gt 0
            # A loaded test waits for every load in progress, so only a higher-priority load may start beside it,
            # unless an ordinary or high-cap test is running: the loaded one waits for that anyway.
            $readyTop = @($slots | Where-Object { $_.proc -and $_.phase -eq 'ready' } | ForEach-Object { $_.priority } | Sort-Object -Descending) | Select-Object -First 1
            if (@($slots | Where-Object { $_.proc -and $_.phase -eq 'running' -and -not $_.request.exclusive }).Count) { $readyTop = $null }
            foreach ($q in $queue) {
                $next = $q.File
                $request = $null
                try { $request = Get-Content -LiteralPath $next.FullName -Raw | ConvertFrom-Json } catch { }
                if (-not $request) { continue }
                $copyAware = Test-CopyAware $request.checkout
                if (-not $copyAware -and $slots.Count -gt 1 -and -not $request.exclusive) {
                    $request | Add-Member -NotePropertyName exclusive -NotePropertyValue $true -Force
                    $request | Add-Member -NotePropertyName exclusiveWhy -NotePropertyValue 'checkout predates game copies' -Force
                }
                $onlyGame = $slots.Count -gt 1 -and (Test-NeedsOnlyGame $request)
                if ($onlyGame -and -not $request.exclusive) {
                    $request | Add-Member -NotePropertyName exclusive -NotePropertyValue $true -Force
                    $request | Add-Member -NotePropertyName exclusiveWhy -NotePropertyValue 'records video' -Force
                }
                $busyNow = @($slots | Where-Object { $_.proc })
                if ($request.exclusive -and $slots.Count -gt 1 -and $copyAware -and $PreloadMax -gt 0 -and -not $onlyGame) {
                    # Load it ahead in a free slot (main for tests that need it; else main first, then copies, or
                    # copies only while a test that needs main is queued); requests behind it may only load ahead too.
                    $holdOrdinary = $true
                    if (@($busyNow | Where-Object { $_.preload }).Count -ge $PreloadMax) { break }
                    if ($null -ne $readyTop -and $q.Priority -le $readyTop) { break }   # the queue is sorted: the rest are no higher
                    $free = @(if (Test-NeedsMain $request) { $slots[0] | Where-Object { -not $_.proc } }
                        else { $slots | Where-Object { -not $_.proc -and -not ($mainWanted -and $_ -eq $slots[0]) } })
                    # None it can use: it keeps its place (the scan starts at the head, so it gets the next such slot),
                    # and requests behind it may take slots it can't use.
                    if (-not $free.Count) { continue }
                    $restored = $false
                    $null = Start-SlotRequest $free[0] $next $request -Preload -Priority $q.BasePriority
                    continue
                }
                if ($holdOrdinary -or ($null -ne $preloadTop -and $q.Priority -le $preloadTop)) { break }
                if ($request.exclusive -and $slots.Count -gt 1) {
                    # A checkout that predates game copies (its Restart-Game closes every game), or a test that
                    # records video (Test-NeedsOnlyGame): wait for every slot to finish, close the copies' games,
                    # then run it alone in main. It holds back every request behind it.
                    if (-not $busyNow.Count) {
                        foreach ($s in $slots | Select-Object -Skip 1) { if ($s.gameOpen) { Close-SlotGame $s } }
                        $restored = $false
                        $null = Start-SlotRequest $slots[0] $next $request
                    }
                    break
                }
                if ($request.highCap -and $slots.Count -gt 1) {
                    $free = $hcSlots | Where-Object { -not $_.proc } | Select-Object -First 1
                    if ($free) { $restored = $false; $null = Start-SlotRequest $free $next $request; break }
                    $reserved = $true
                    continue
                }
                $free = $slots | Select-Object -Skip 1 | Where-Object { -not $_.proc } | Select-Object -First 1
                if (-not $free -and -not $slots[0].proc -and -not $reserved) { $free = $slots[0] }
                if ($free) { $restored = $false; $null = Start-SlotRequest $free $next $request }
                break
            }
        }
        if (-not $exclusiveRunning) {
            $busy = @($slots | Where-Object { $_.proc })
            $waiting = @($busy | Where-Object { $_.phase -eq 'ready' } | Sort-Object @{ Expression = 'priority'; Descending = $true }, @{ Expression = 'order'; Descending = $false })
            $others = @($busy | Where-Object { $_.phase -eq 'preparing' -or ($_.phase -eq 'running' -and -not $_.request.exclusive) })
            if ($waiting.Count -and -not $others.Count) {
                $go = $waiting[0]
                foreach ($s in $slots) { if ($s -ne $go -and -not $s.proc -and $s.gameOpen) { Suspend-SlotGame $s } }
                Resume-SlotGame $go
                $go.phase = 'running'; $go.goAt = Get-Date
                [IO.File]::WriteAllText("$($go.runningFile).go", (Get-Date -Format o))
                Log ("test {0} in slot {1}: thawed after waiting {2:N0} s, runs alone" -f $go.request.id, $go.name, ($go.goAt - $go.readyAt).TotalSeconds)
                Update-Heartbeat
            }
        }

        try { Update-Placements } catch { Log "placement failed: $_" }
        $busy = @($slots | Where-Object { $_.proc })
        $queued = @(Get-ChildItem (Get-GameTestPath 'queue') -Filter *.json -ErrorAction SilentlyContinue).Count
        $state.state = if ($busy.Count) { 'testing' } elseif ($paused) { 'paused' } else { 'idle' }
        Update-Heartbeat
        if (-not $busy.Count -and ($paused -or -not $queued)) {
            # Drained: close the copies' games, and leave the main game as main has it.
            if (-not $restored -and $state.state -eq 'idle') {
                foreach ($s in $slots | Select-Object -Skip 1) { if ($s.gameOpen) { Close-SlotGame $s } }
                $main = $slots[0]
                if (-not $NoRestore -and $main.deployed -and $main.deployed -ne $MainRepoRoot) {
                    Log "queue empty: putting the main checkout's mods back"
                    $SlotName = 'main'
                    try { Restart-WithCheckout $MainRepoRoot; $main.deployed = $MainRepoRoot } catch { Log "  restore failed: $_" }
                    $SlotName = 'coord'
                }
                $restored = $true
            }
            if ($Once) { break }
        }
        Start-Sleep -Seconds $Poll
    }
} finally {
    foreach ($slot in $slots) {
        if ($slot.proc -and -not $slot.proc.HasExited) { & taskkill.exe /T /F /PID $slot.proc.Id | Out-Null }
        # Nothing is left suspended: a frozen game would sit there forever.
        try { Resume-SlotGame $slot } catch { }
        if ($placementOn) { try { Set-SlotPlacement $slot 'default' } catch { } }
    }
    Remove-Item -LiteralPath (Get-GameTestPath 'coordinator.json') -ErrorAction SilentlyContinue
    Log 'coordinator stopped'
}
