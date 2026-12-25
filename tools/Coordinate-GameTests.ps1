<#
.SYNOPSIS
    Owns the game (and its copies) and runs queued in-game tests, one per restart, each with its own checkout
    deployed; one test per game copy at a time, in parallel.

.DESCRIPTION
    The coordinator has a slot per game: "main" (the Steam install) and one per -Copies name
    (tools\New-GameCopy.ps1, docs/multicopy.md). It hands the first request in the queue to a free slot,
    where a child process of this script:

      1. closes that slot's game, deploys the request's checkout while it is closed, starts the game and
         waits for the probe's resume to put Spyro back in a level;
      2. travels to the request's -Level, if it gave one, and waits for the level to settle;
      3. sets r.VSync 0 (1 for -VSync on) and shadows off, at runtime only;
      4. runs the request's script from its checkout, stopping it after its timeout;
      5. writes build\gametest\done\<id>\result.json, output.txt and the UE4SS.log of that launch.

    Status: passed (exit 0), failed (non-zero exit), timeout, crashed (the game exited), hung (Not
    Responding for -HangSeconds; a minidump is saved and the game killed), idle (nothing happened in the game for
    -IdleStopSeconds: the probe's activity.txt; flagged in the log after -IdleSeconds), error (the script never ran).
    A crash or hang leaves crash.txt in the done folder. A test that wrote GameUserSettings.ini fails, and
    the file is put back.

    Exclusive requests (-Exclusive) run with nothing beside them. In frozen batch mode (the default with
    copies, -PreloadMax) they load ahead in free slots, wait frozen and run one at a time.
    High-cap requests (-HighCap) run in the main slot while the copies go on with ordinary tests.
    The player's own sessions (-ByHand) run alone in the main game, once a game they have open is closed.

    -MaxBadInARow crashes, hangs or failed restarts in a row pause the queue (build\gametest\pause, with
    the reason inside). While it runs, Install-UE4SS.ps1, Restart-Game.ps1 and Invoke-Probe.ps1 refuse
    anyone else for the games in its slots. When the queue drains, every game a test ran in is closed and the
    main checkout's mods are put back (unless -NoRestore).

    tools\Watch-GameTest.ps1 looks into a running test: a screenshot, a clip or its log (tools\TestHooks.ps1).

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
    # Seconds with every test done (queue empty, nothing running) before the coordinator closes; 0 keeps it open.
    [int] $IdleExitSeconds = 60,
    # No input guard (tools/Start-InputGuard.ps1): the player's keys and mouse reach the game during tests.
    [switch] $NoInputGuard,
    [switch] $NoRestore,
    [int] $Poll = 2,
    [int] $HangSeconds = 90,
    # Nothing happening in the game (probe activity.txt): flagged after this many seconds, the test stopped after the second.
    [int] $IdleSeconds = 15,
    [int] $IdleStopSeconds = 60,
    # After this many tests in a row end in a crash, hang or failed restart, the queue pauses itself.
    [int] $MaxBadInARow = 3,
    # Longest a test's script may run, whatever its -Timeout asks: it holds its slot the whole time.
    [int] $MaxTimeout = 600,
    [int] $MaxExclusiveTimeout = 420,
    # Slots a -HighCap request may run in: main, plus the first (n-1) copies.
    [int] $HighCapSlots = 1,
    # The process watched for crashes; a stand-in is found by name.
    [string] $GameProcess = 'Spyro-Win64-Shipping',
    # Internal: run this one request (its running\ file) in the slot named -SlotName, then exit.
    [string] $RunRequest,
    [string] $SlotName = 'main',
    # A child running longer than the request's timeout plus this is killed (restart, deploy, settle and travel).
    [int] $ChildGrace = 900,
    # Frozen batch mode: exclusive requests that may load ahead at once, and how long one may wait frozen.
    [int] $PreloadMax = 4,
    [int] $MaxPreloadWait = 3600,
    # Internal (child): load the request's game, report ready, and wait to be thawed before running the script.
    [switch] $Preload,
    # CPU placement while a -HighCap test runs, for the other slots' games and for its own (docs/multicopy.md).
    [string] $CopyAffinity = '',
    [string] $CopyPriority = '',
    [string] $HighCapAffinity = '',
    [string] $HighCapPriority = ''
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"
. "$PSScriptRoot\GameTest.ps1"
. "$PSScriptRoot\TestRuns.ps1"
. "$PSScriptRoot\Recorder.ps1"
. "$PSScriptRoot\TestHooks.ps1"

$env:SPYRO_GAMETEST_COORDINATOR = '1'
$dumpInfo = Join-Path $MainRepoRoot 'build\DumpInfo\DumpInfo.exe'

function Get-TestTimeout($request) {
    $cap = if ($request.byHand) { [int]::MaxValue } elseif ($request.exclusive) { $MaxExclusiveTimeout } else { $MaxTimeout }
    [Math]::Min([int] $request.timeout, $cap)
}

# Also into this coordinator run's log file (build\gametest\logs), which its slot processes inherit.
function Log([string] $text) {
    $line = "[{0:HH:mm:ss}] [{1}] {2}" -f (Get-Date), $SlotName, $text
    Write-Host $line
    if ($env:SPYRO_GAMETEST_LOG) { Add-GameTestLogLine $env:SPYRO_GAMETEST_LOG $line }
}

function Get-GameKey($process) { if ($process) { try { "$($process.Id) $($process.StartTime.Ticks)" } catch { "$($process.Id)" } } }

function Get-SlotGame {
    if ($GameProcess -ne 'Spyro-Win64-Shipping') { return Get-Process -Name $GameProcess -ErrorAction SilentlyContinue | Select-Object -First 1 }
    return Get-GameProcesses -Names 'Spyro-Win64-Shipping' | Select-Object -First 1
}

# Closes the game, deploys $checkout's mods, starts it and waits for the level ($level: where the resume goes).
function Restart-WithCheckout([string] $checkout, [string] $level, [string[]] $fixOff) {
    if ($DryRun) { Log "(dry run) would restart $GameDir with $checkout deployed"; return }
    $install = Join-Path $checkout 'tools\Install-UE4SS.ps1'
    if (-not (Test-Path $install)) { throw "No tools\Install-UE4SS.ps1 in $checkout" }
    $note = ''
    if ($level -match '^LS([123])\d\d$') {
        $file = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\Mods\SpyroFpsProbe\resume.txt'
        $note = "; [IO.File]::WriteAllText('$file', '$level $([int]$Matches[1] - 1) 0' + [char]13 + [char]10, [Text.UTF8Encoding]::new(`$false))"
    }
    $off = if ($fixOff) { "; foreach (`$n in @(Disable-FixSwitches '$GameDir' @($(($fixOff | ForEach-Object { "'$_'" }) -join ',')))) { Write-Host `"Fix switch off: `$n`" }" } else { '' }
    # Then main's guard against a C++ mod that this checkout's deploy does not know.
    $guard = "; foreach (`$n in @(Disable-ForeignCppMods '$GameDir' '$install')) { Write-Host `"Disabled C++ mod `$n (the test's checkout does not deploy it)`" }"
    $whileClosed = [scriptblock]::Create("& '$install' -ModsOnly -Probe$guard$note$off")
    & (Join-Path $PSScriptRoot 'Restart-Game.ps1') -WhileClosed $whileClosed -Wait 240
}

# Deploys $checkout's mods into the main game while it is closed.
function Install-Checkout([string] $checkout) {
    if ($DryRun) { Log "(dry run) would deploy $checkout into $GameDir"; return }
    $install = Join-Path $checkout 'tools\Install-UE4SS.ps1'
    if (-not (Test-Path $install)) { throw "No tools\Install-UE4SS.ps1 in $checkout" }
    $null = & $install -ModsOnly -Probe
    foreach ($n in @(Disable-ForeignCppMods $GameDir $install)) { Log "  disabled C++ mod $n (the checkout does not deploy it)" }
}

# A swap or travel answers "done" while its sublevels still stream in; a reload then crashes the game.
function Wait-LevelSettled([string] $level, [int] $timeoutSeconds = 120) {
    $probe = Join-Path $PSScriptRoot 'Invoke-Probe.ps1'
    # The probe's `settle` judges this itself; an older probe needs three good `state` answers in a row.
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

function Test-InLevel([string] $level) {
    $text = (@(& (Join-Path $PSScriptRoot 'Invoke-Probe.ps1') state -Timeout 30 -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ')
    return ($LASTEXITCODE -eq 0 -and "$text " -match "level=$level ")
}

# Travel only works inside the loaded game, so swap first.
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

# At runtime only, never in the player's ini. The thaw of a frozen game sets it again.
function Set-TestVSync($request) {
    Set-TestCvar 'r.VSync' $(if ("$($request.vsync)" -eq 'on') { 1 } else { 0 })
}

# Shadows at runtime too: an older checkout's Restart-Game.ps1 doesn't write them off.
function Set-TestShadows($request) {
    Set-TestCvar 'sg.ShadowQuality' 0
}

# In 4.19 the int getter takes a world context first, and the float getter reads an int cvar as 0.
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

# A test may change settings at runtime, never on disk: the file is compared around every script.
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
function Compare-UserSettings($before, $after, [string[]] $only) {
    $read = { param($b) $h = [ordered]@{}; if ($b) { foreach ($l in ([Text.Encoding]::UTF8.GetString($b) -split "\r?\n")) { if ($l -match '^([^=;\[]+)=(.*)$') { $h[$Matches[1]] = "$($h[$Matches[1]])$(if ($h.Contains($Matches[1])) { ',' })$($Matches[2])" } } }; $h }
    $a = & $read $before; $b = & $read $after
    foreach ($k in @(@($a.Keys) + @($b.Keys) | Select-Object -Unique)) {
        if ($only -and $k -notin $only) { continue }
        if ("$($a[$k])" -ne "$($b[$k])") { "${k}: $(if ($a.Contains($k)) { $a[$k] } else { '(none)' }) -> $(if ($b.Contains($k)) { $b[$k] } else { '(none)' })" }
    }
}

# A minidump of the hung game; read it with DumpInfo --threads.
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

function Invoke-Request($request) {
    $id = $request.id
    $doneDir = Join-Path (Get-GameTestPath 'done') $id
    New-Item -ItemType Directory -Force $doneDir | Out-Null
    $out = Join-Path $doneDir 'output.txt'
    $started = Get-Date
    $status = 'error'; $exitCode = $null; $note = $null; $idle = $null; $deployed = $null; $scriptStarted = $null; $waited = $null
    $vsync = if ("$($request.vsync)" -eq 'on') { 'on' } else { 'off' }; $vsyncSet = $null
    $shadows = 'off'; $shadowsSet = $null; $settingsChanged = $null; $gameStarted = $null
    $settingsBefore = Read-UserSettings; $hooks = $null
    if ($request.byHand) { $env:SPYRO_MAIN_WINDOW = '160,40,1600,900' }
    try {
        Log "test $id ($($request.worker)$(if ($request.exclusive) { ', exclusive' } elseif ($request.highCap) { ', high cap' })$(if ($vsync -eq 'on') { ', vsync on' })$(if ($request.fixOff) { ", fix off: $($request.fixOff -join ' ')" })): $($request.script)"
        Restart-WithCheckout $request.checkout $request.level @($request.fixOff | Where-Object { $_ })
        $deployed = $request.checkout
        if (-not $DryRun) {
            Wait-LevelSettled
            if ($request.level -and -not (Test-InLevel $request.level)) { Enter-Level $request.level; Wait-LevelSettled $request.level }
        }
        $vsyncSet = Set-TestVSync $request
        $shadowsSet = Set-TestShadows $request
        # The game rewrites its settings on exit, so the restart itself is compared too.
        $restartChange = @(Compare-UserSettings $settingsBefore (Read-UserSettings) @('bUseVSync', 'FrameRateLimit'))
        if ($restartChange.Count) { Log "  WARNING: GameUserSettings.ini changed during the restart: $($restartChange -join '; ')"; $settingsChanged = @($restartChange | ForEach-Object { "during the restart: $_" }) }
        $game = Get-SlotGame
        if (-not $game -and -not $DryRun) { throw 'the game is not running after the restart' }
        $deadlineFrom = $started
        if ($Preload) {
            # Frozen batch mode: the coordinator freezes this game and writes the go file when the machine is free.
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
        # Driver settings are read at launch, so a result names its game's start time.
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
        $activityFile = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\Mods\SpyroFpsProbe\activity.txt'
        $hooks = New-HookContext $request (Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log')
        while (-not $p.WaitForExit(2000)) {
            try { Step-TestHooks $hooks } catch { Log "  hooks: $_" }
            if ($request.byHand -and -not (Get-Process -Id $request.waiter -ErrorAction SilentlyContinue)) {
                & taskkill.exe /T /F /PID $p.Id | Out-Null
                $status = 'failed'; $note = 'the player stopped it'
                break
            }
            if ($game) {
                $game.Refresh()
                if ($game.HasExited) {
                    # The player closes their own game: the script sees it and ends by itself.
                    if ($request.byHand -and $p.WaitForExit(40000)) {
                        if (@(Get-ChildItem (Join-Path $SavedDir 'Crashes') -Directory -ErrorAction SilentlyContinue | Where-Object { $_.CreationTime -ge $started }).Count) {
                            $status = 'crashed'; $note = 'the game crashed'
                        }
                        break
                    }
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
            if ($game -and -not $DryRun -and -not $request.byHand) {
                $text = try { [IO.File]::ReadAllText($activityFile) } catch { '' }
                $v = Get-IdleVerdict $text ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) $IdleSeconds ([DateTimeOffset]$scriptStarted).ToUnixTimeSeconds()
                if ($v) {
                    if (-not $idle -or $v.seconds -gt $idle.seconds) {
                        if (-not $idle) {
                            $flag = "IDLE: nothing has happened in the game for $($v.seconds) s (last: $($v.what))"
                            Log "  $flag"
                            try { [IO.File]::WriteAllText((Join-Path $doneDir 'idle.txt'), $flag) } catch { }
                        }
                        $idle = $v
                    }
                    if ($IdleStopSeconds -gt 0 -and $v.seconds -ge $IdleStopSeconds) {
                        & taskkill.exe /T /F /PID $p.Id | Out-Null
                        $status = 'idle'
                        $note = "stopped: nothing happened in the game for $($v.seconds) s (last: $($v.what)). A test that must stand still sends the probe 'wait <seconds> <reason>' first"
                        break
                    }
                }
            }
            if ((Get-Date) -gt $deadline) {
                & taskkill.exe /T /F /PID $p.Id | Out-Null
                $status = 'timeout'; $note = "stopped after $(Get-TestTimeout $request) s"
                break
            }
        }
        try { Complete-TestHooks $hooks } catch { Log "  hooks: $_" }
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
        if ($game -and -not $request.byHand -and $status -in 'passed', 'failed', 'timeout', 'idle') {
            Start-Sleep -Seconds 2
            $game.Refresh()
            if ($game.HasExited) { $note = "the game exited right after the test (script status $status)"; $status = 'crashed' }
        }
        $settingsAfter = Read-UserSettings
        if (-not $request.byHand -and (Get-UserSettingsPath) -and (Get-BytesKey $settingsAtScript) -ne (Get-BytesKey $settingsAfter)) {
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
        if (-not $DryRun -and $status -eq 'error' -and $deployed -and -not (Get-SlotGame)) {
            $status = 'crashed'
            $summary = Save-CrashReport $doneDir $started $null
            $note = "the game exited before the script ran ($note)$(if ($summary) { "; $summary" })"
            Log "  $note (crash.txt)"
        }
    } finally {
        if ($hooks -and $hooks.active.Count) { try { Complete-TestHooks $hooks } catch { Log "  hooks: $_" } }
        Remove-Item Env:\SPYRO_GAMETEST_ID -ErrorAction SilentlyContinue
        Remove-Item Env:\SPYRO_GAMETEST_SLOT -ErrorAction SilentlyContinue
        Remove-Item Env:\SPYRO_GAMETEST_VSYNC -ErrorAction SilentlyContinue
    }
    $ue4ssLog = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'
    if (-not $DryRun -and (Test-Path $ue4ssLog)) {
        try { Copy-Item -LiteralPath $ue4ssLog (Join-Path $doneDir 'ue4ss.log') } catch { }
    }
    $coordSlots = try { @((Get-GameTestCoordinator).slots | ForEach-Object { $_.name }) } catch { @() }
    Write-JsonAtomic (Join-Path $doneDir 'result.json') ([ordered]@{
        id = $id; worker = $request.worker; checkout = $request.checkout; branch = $request.branch; script = $request.script
        arguments = @($request.arguments); level = $request.level; priority = $request.priority; main = [bool] $request.main
        coordinatorSlots = $coordSlots
        status = $status; exitCode = $exitCode; note = $note
        slot = $SlotName; gameDir = $GameDir; exclusive = [bool] $request.exclusive; highCap = [bool] $request.highCap; deployed = $deployed
        started = $started.ToString('o'); seconds = [math]::Round(((Get-Date) - $started).TotalSeconds, 1)
        scriptStarted = if ($scriptStarted) { $scriptStarted.ToString('o') } else { $null }
        preloaded = [bool] $Preload; waitedFrozen = if ($waited -ne $null) { [math]::Round($waited, 1) } else { $null }
        fixOff = @($request.fixOff | Where-Object { $_ })
        idleSeconds = if ($idle) { $idle.seconds } else { $null }; idleLast = if ($idle) { $idle.what } else { $null }
        vsync = $vsync; vsyncSet = $vsyncSet; shadows = $shadows; shadowsSet = $shadowsSet; settingsChanged = $settingsChanged; gameStarted = $gameStarted
    })
    Log "  -> $id $status$(if ($exitCode -ne $null) { " (exit $exitCode)" })"
}

if ($RunRequest) {
    $request = Get-Content -LiteralPath $RunRequest -Raw | ConvertFrom-Json
    Invoke-Request $request
    exit 0
}

foreach ($d in 'queue', 'running', 'done') { New-Item -ItemType Directory -Force (Get-GameTestPath $d) | Out-Null }
Remove-Item -LiteralPath (Get-GameTestPath 'stop') -ErrorAction SilentlyContinue

$existing = Get-GameTestCoordinator
if ($existing -and $existing.pid -ne $PID) { throw "Another coordinator is running (pid $($existing.pid))." }

# phase: idle, preparing (loading ahead), ready (loaded and frozen) or running.
function New-Slot([string] $name, [string] $dir) {
    [pscustomobject]@{ name = $name; gameDir = $dir; proc = $null; request = $null; runningFile = $null; started = $null
        deployed = $null; gameOpen = $true; used = $false; fixOff = $false; ownGame = $null; phase = 'idle'; preload = $false; frozen = $false; frozenPids = @(); goAt = $null; readyAt = $null; order = 0
        priority = 0; basePriority = 0; placement = 'default'; placedPids = '' }
}

# -Copies a,b from powershell -File arrives as one string.
$Copies = @($Copies | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
# A request that finds no coordinator starts one with the same copies (Start-GameTestCoordinator).
if (-not $DryRun) { Set-Content -LiteralPath (Get-GameTestPath 'last-copies.txt') -Value ($Copies -join ',') -Encoding ascii }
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

$state = @{ state = 'starting'; waitingFor = $null }
$myStart = (Get-Process -Id $PID).StartTime.ToString('o')
# The commit this code was loaded from: tools\Update-AfterMerge.ps1 compares it.
$myCode = try { git -C $RepoRoot rev-parse HEAD 2>$null } catch { $null }
$myLoaded = Get-Date -Format o
# Readers trust it while process $PID with this start time lives. "current" is for checkouts without slots.
function Update-Heartbeat {
    $main = $slots[0]
    try {
    Write-JsonAtomic (Get-GameTestPath 'coordinator.json') ([ordered]@{
        pid = $PID; processStart = $myStart; code = $myCode; loaded = $myLoaded; state = $state.state; waitingFor = $state.waitingFor
        current = $(if ($main.request) { $main.request.id } else { $null })
        slots = @($slots | ForEach-Object { [ordered]@{ name = $_.name; gameDir = $_.gameDir; current = $(if ($_.request) { $_.request.id } else { $null }); exclusive = [bool]($_.request -and $_.request.exclusive); highCap = [bool]($_.request -and $_.request.highCap); byHand = [bool]($_.request -and $_.request.byHand); phase = $_.phase; frozen = [bool] $_.frozen; placement = $_.placement } })
        updated = (Get-Date -Format o); dryRun = [bool] $DryRun
    })
    } catch { Write-Warning "heartbeat not written: $_" }
}
Update-Heartbeat
try { Restore-LostHooks } catch { Write-Warning "hooks: $_" }

$badInARow = 0
$SlotName = 'coord'
$env:SPYRO_GAMETEST_LOG = New-CoordinatorLog
Log "log: $env:SPYRO_GAMETEST_LOG"
if (-not $NoInputGuard -and -not $DryRun) {
    $guard = Start-Process powershell.exe -WindowStyle Hidden -PassThru -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass',
        '-File', (Join-Path $PSScriptRoot 'Start-InputGuard.ps1'), '-CoordinatorPid', $PID)
    Log "input guard: pid $($guard.Id) (your keys and mouse stay out of the game during a test; Alt+Tab gets out)"
}
$idleSince = $null

# A checkout without Get-GameProcesses would close every copy's game too.
function Test-CopyAware([string] $checkout) {
    $cfg = Join-Path $checkout 'tools\Config.ps1'
    return (Test-Path -LiteralPath $cfg) -and (Select-String -LiteralPath $cfg -Pattern 'function Get-GameProcesses' -Quiet)
}

# Suspends every process of the slot's game whole; it then costs no CPU.
if (-not ('GameTestFreeze' -as [type])) {
    Add-Type -TypeDefinition @"
using System; using System.Diagnostics; using System.Runtime.InteropServices; using System.Text; using System.Threading;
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
    delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern bool ShowWindowAsync(IntPtr h, int cmd);
    // Neither takes the focus. False when the window did not follow within 3 s.
    public static bool Minimize(int pid) { return Show(pid, 7, true); }
    public static bool Restore(int pid) { return Show(pid, 4, false); }
    static bool Show(int pid, int cmd, bool iconic) {
        bool done = true;
        EnumWindows((h, l) => {
            uint p; GetWindowThreadProcessId(h, out p);
            if (p != pid || !IsWindowVisible(h) || IsIconic(h) == iconic) return true;
            var c = new StringBuilder(64); GetClassName(h, c, 64);
            if (c.ToString() != "UnrealWindow") return true;
            ShowWindowAsync(h, cmd);
            var t = Stopwatch.StartNew();
            while (IsIconic(h) != iconic && t.ElapsedMilliseconds < 3000) Thread.Sleep(20);
            done &= IsIconic(h) == iconic;
            return true;
        }, IntPtr.Zero);
        return done;
    }
}
"@
}
# A game no test runs in leaves the screen. A frozen window can't follow, so before the freeze and after the thaw.
function Hide-SlotGame($slot) {
    if ($DryRun) { return }
    foreach ($p in @(Get-GameProcesses -Dir $slot.gameDir)) { if (-not [GameTestFreeze]::Minimize($p.Id)) { Log "slot $($slot.name): the game window did not minimize" } }
}
function Show-SlotGame($slot) {
    if ($DryRun) { return }
    foreach ($p in @(Get-GameProcesses -Dir $slot.gameDir)) { if (-not [GameTestFreeze]::Restore($p.Id)) { Log "slot $($slot.name): the game window stayed minimized" } }
}
function Suspend-SlotGame($slot) {
    if ($slot.frozen) { return }
    Hide-SlotGame $slot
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
# A game no test ran in is the player's: it comes back to the screen as well.
function Resume-UnusedSlot($slot) {
    $was = $slot.frozen
    Resume-SlotGame $slot
    if ($was -and -not $slot.used) { Show-SlotGame $slot }
}
# ---- CPU placement beside a high-cap test: a mask from 0x..., a number, or P / E (core kinds) ----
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
# Once per set of processes; a frozen game takes it too.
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
function Update-Placements {
    if (-not $placementOn) { return }
    $hc = @($slots | Where-Object { $_.proc -and $_.request.highCap -and $_.phase -eq 'running' })
    foreach ($s in $slots) {
        $name = if (-not $hc.Count) { 'default' } elseif ($hc -contains $s) { 'highcap' } else { 'copy' }
        Set-SlotPlacement $s $name
    }
}

function Test-NeedsMain($request) {
    if ($request.main) { return $true }
    return ("$($request.script) $($request.arguments -join ' ')" -match 'video|Record-Clip|Measure-FrameTime|Tour-Unattended|Sweep-AllGames|Test-EnemyAnims|Capture-FlameParticles|Watch-Game')
}

# A test that records video needs the only game window: an older checkout's recorder can't tell the games apart.
function Test-NeedsOnlyGame($request) {
    return ("$($request.script) $($request.arguments -join ' ')" -match 'video|Record-Clip|(^|\s)-Clip\b')
}

function Close-SlotGame($slot) {
    Resume-SlotGame $slot   # a frozen process can't be asked to close
    if ($DryRun) { if ($slot.gameOpen) { Log "(dry run) would close the game in slot $($slot.name)" }; $slot.gameOpen = $false; return }
    $procs = @(Get-GameProcesses -Dir $slot.gameDir)
    if ($procs.Count) {
        Log "closing the game in slot $($slot.name)"
        # Closing can fault in Steam's crash handler; the stamp tells tools\Watch-Game.ps1 it was meant.
        $stamp = Join-Path $slot.gameDir 'Falcon\Binaries\Win64\ue4ss\Mods\SpyroFpsProbe\restart.stamp'
        try { Set-Content -LiteralPath $stamp -Value (Get-Date -Format o) -Encoding ascii -ErrorAction Stop } catch { }
    }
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
    $slot.request = $request; $slot.runningFile = $runningFile; $slot.started = Get-Date; $slot.gameOpen = $true; $slot.used = $true
    if (@($request.fixOff | Where-Object { $_ }).Count) { $slot.fixOff = $true }   # its switches stay off until a redeploy
    $slot.preload = [bool] $Preload; $slot.phase = if ($Preload) { 'preparing' } else { 'running' }; $slot.goAt = $null; $slot.order = $script:startOrder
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

# A test loaded ahead but never let go goes back to the queue unrun.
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
    if ($slot -eq $slots[0]) { $slot.ownGame = Get-GameKey (Get-SlotGame) }
}

function Complete-Slot($slot) {
    try { Restore-LostHooks } catch { Log "hooks: $_" }
    $id = $slot.request.id
    $doneDir = Join-Path (Get-GameTestPath 'done') $id
    $resultFile = Join-Path $doneDir 'result.json'
    if (-not (Test-Path -LiteralPath $resultFile)) {
        New-Item -ItemType Directory -Force $doneDir | Out-Null
        Write-JsonAtomic $resultFile (Get-LostResult $slot)
    }
    $res = Get-Content -LiteralPath $resultFile -Raw | ConvertFrom-Json
    if ($res.deployed) { $slot.deployed = $res.deployed }
    if (-not $DryRun) { try { Add-GameTestLogLine $RunsFile (Read-RunLine $doneDir) } catch { Log "history: $_" } }
    $wasExclusive = [bool] $slot.request.exclusive
    # The game this test left open, so a later one of the player's own is told apart from it.
    if ($slot -eq $slots[0]) { $slot.ownGame = Get-GameKey (Get-SlotGame) }
    Resume-SlotGame $slot   # a child that died while its game was frozen
    Hide-SlotGame $slot
    foreach ($x in $slot.runningFile, "$($slot.runningFile).ready", "$($slot.runningFile).go") { Remove-Item -LiteralPath $x -ErrorAction SilentlyContinue }
    $slot.proc = $null; $slot.request = $null; $slot.runningFile = $null; $slot.started = $null
    $slot.phase = 'idle'; $slot.preload = $false; $slot.goAt = $null; $slot.priority = 0; $slot.basePriority = 0
    # An idle game is thawed again: Invoke-Probe may talk to it.
    if ($wasExclusive) { foreach ($s in $slots) { if (-not $s.proc -and $s.frozen) { Resume-UnusedSlot $s } } }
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
    # Left by a coordinator that died: requeued, its .ready and .go dropped so they don't read as a loaded test.
    foreach ($f in Get-ChildItem (Get-GameTestPath 'running') -Filter *.json) {
        Move-Item -LiteralPath $f.FullName (Join-Path (Get-GameTestPath 'queue') $f.Name) -Force
    }
    Get-ChildItem (Get-GameTestPath 'running') -File | Where-Object { $_.Name -match '\.json\.(ready|go)$' } |
        Remove-Item -Force -ErrorAction SilentlyContinue
    $nextPrune = [datetime]::MinValue
    while ($true) {
        if ((Get-Date) -ge $nextPrune) {
            $nextPrune = (Get-Date).AddMinutes(5)
            try {
                $pr = Update-StalePriorities
                if ($pr.Parked.Count) { Log "priorities: dormant (merged) $($pr.Parked -join ', ')" }
                if ($pr.Restored.Count) { Log "priorities: active again $($pr.Restored -join ', ')" }
                if ($pr.Dropped.Count) { Log "priorities: dropped (checkout deleted) $($pr.Dropped -join ', ')" }
            } catch { Log "priorities: prune failed: $_" }
        }
        foreach ($slot in $slots) {
            if (-not $slot.proc) { continue }
            if ($slot.proc.HasExited) { Complete-Slot $slot; continue }
            if ($slot.phase -eq 'preparing' -and (Test-Path -LiteralPath "$($slot.runningFile).ready")) {
                $slot.phase = 'ready'; $slot.readyAt = Get-Date
                Log ("slot {0}: test {1} loaded in {2:N0} s" -f $slot.name, $slot.request.id, ((Get-Date) - $slot.started).TotalSeconds)
                Suspend-SlotGame $slot
                Update-Heartbeat
            }
            # Loading, then waiting frozen, then the test's timeout from when it was let go.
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

        # The queue in serving order (docs/multicopy.md). The scan comes before the let-go, so a higher-priority exclusive request starts loading before a lower loaded one is let go.
        $exclusiveRunning = @($busy | Where-Object { $_.request.exclusive -and $_.phase -eq 'running' }).Count -gt 0
        foreach ($s in $slots) { if ($s.request) { $s.priority = Get-AgedPriority $s.basePriority $s.request.id } }
        $state.waitingFor = $null
        if (-not $paused -and -not $exclusiveRunning) {
            $holdOrdinary = $false
            $preloadTop = @($slots | Where-Object { $_.proc -and $_.preload } | ForEach-Object { $_.priority } | Sort-Object -Descending) | Select-Object -First 1
            $hcSlots = @($slots | Select-Object -First ([Math]::Max(1, $HighCapSlots)))
            $reserved = $false   # a high-cap request ahead is waiting for a high-cap slot
            $queue = @(Get-GameTestQueue)
            $mainWanted = @($queue | Where-Object { $_.Request -and $_.Request.exclusive -and (Test-NeedsMain $_.Request) }).Count -gt 0
            $readyTop = @($slots | Where-Object { $_.proc -and $_.phase -eq 'ready' } | ForEach-Object { $_.priority } | Sort-Object -Descending) | Select-Object -First 1
            if (@($slots | Where-Object { $_.proc -and $_.phase -eq 'running' -and -not $_.request.exclusive }).Count) { $readyTop = $null }
            foreach ($q in $queue) {
                $next = $q.File
                $request = $null
                try { $request = Get-Content -LiteralPath $next.FullName -Raw | ConvertFrom-Json } catch { }
                if (-not $request) { continue }
                if ($request.byHand) {
                    if (-not (Get-Process -Id $request.waiter -ErrorAction SilentlyContinue)) {
                        Log "test $($request.id): nobody waits for it any more, dropped"
                        Remove-Item -LiteralPath $next.FullName -ErrorAction SilentlyContinue
                        continue
                    }
                    foreach ($s in @($slots | Where-Object { $_.proc -and $_.preload -and $_.phase -ne 'running' })) { Undo-SlotPreload $s 'the player goes first' }
                    # Nothing behind it starts, so the machine is soon free.
                    if (@($slots | Where-Object { $_.proc }).Count) { break }
                    $open = Get-GameKey (Get-SlotGame)
                    if ($open -and $open -ne $slots[0].ownGame) { $state.waitingFor = 'close the game that is open, then yours starts.'; break }
                    foreach ($s in $slots | Select-Object -Skip 1) { if ($s.gameOpen) { Close-SlotGame $s } }
                    $restored = $false
                    $null = Start-SlotRequest $slots[0] $next $request
                    break
                }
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
                    $holdOrdinary = $true
                    if (@($busyNow | Where-Object { $_.preload }).Count -ge $PreloadMax) { break }
                    if ($null -ne $readyTop -and $q.Priority -le $readyTop) { break }   # the queue is sorted: the rest are no higher
                    $free = @(if (Test-NeedsMain $request) { $slots[0] | Where-Object { -not $_.proc } }
                        else { $slots | Where-Object { -not $_.proc -and -not ($mainWanted -and $_ -eq $slots[0]) } })
                    if (-not $free.Count) { continue }
                    $restored = $false
                    $null = Start-SlotRequest $free[0] $next $request -Preload -Priority $q.BasePriority
                    continue
                }
                if ($holdOrdinary -or ($null -ne $preloadTop -and $q.Priority -le $preloadTop)) { break }
                if ($request.exclusive -and $slots.Count -gt 1) {
                    # It needs the machine or the only game window: wait for every slot, then run it in main.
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
                # One for copies only waits for a copy; with none at all its script says so itself.
                $copyOnly = $request.PSObject.Properties['copy'] -and $request.copy -and $slots.Count -gt 1
                if (-not $free -and -not $slots[0].proc -and -not $reserved -and -not $copyOnly) { $free = $slots[0] }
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
                Show-SlotGame $go   # a minimized game draws nothing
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
            # Drained: close every game a test ran in (each test starts its own), then put main's mods back.
            if (-not $restored -and $state.state -eq 'idle') {
                foreach ($s in $slots | Select-Object -Skip 1) { if ($s.gameOpen) { Close-SlotGame $s } }
                $main = $slots[0]
                if ($main.used) { Close-SlotGame $main; $main.used = $false }
                if (-not $NoRestore -and $main.deployed -and ($main.deployed -ne $MainRepoRoot -or $main.fixOff)) {
                    Log "queue empty: putting the main checkout's mods back"
                    $SlotName = 'main'
                    try {
                        if ($main.gameOpen) { Restart-WithCheckout $MainRepoRoot } else { Install-Checkout $MainRepoRoot }
                        $main.deployed = $MainRepoRoot; $main.fixOff = $false
                    } catch { Log "  restore failed: $_" }
                    $SlotName = 'coord'
                }
                $restored = $true
            }
            if ($Once) { break }
            if ($IdleExitSeconds -gt 0 -and $state.state -eq 'idle') {
                if (-not $idleSince) { $idleSince = Get-Date }
                elseif (((Get-Date) - $idleSince).TotalSeconds -ge $IdleExitSeconds) {
                    Log "every test done for $IdleExitSeconds s: closing (a new request starts it again)"
                    break
                }
            } else { $idleSince = $null }
        } else { $idleSince = $null }
        Start-Sleep -Seconds $Poll
    }
} finally {
    foreach ($slot in $slots) {
        if ($slot.proc -and -not $slot.proc.HasExited) { & taskkill.exe /T /F /PID $slot.proc.Id | Out-Null }
        # Nothing is left suspended: a frozen game would sit there forever.
        try { Resume-UnusedSlot $slot } catch { }
        if ($placementOn) { try { Set-SlotPlacement $slot 'default' } catch { } }
    }
    Remove-Item -LiteralPath (Get-GameTestPath 'coordinator.json') -ErrorAction SilentlyContinue
    Log 'coordinator stopped'
}
