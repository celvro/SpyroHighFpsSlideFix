<#
.SYNOPSIS
    Owns the game and runs queued in-game tests, one per restart, each with its own checkout deployed.

.DESCRIPTION
    Several sessions build things in their own worktrees but there is one game. Each queues a test with
    tools\Request-GameTest.ps1; this loop takes the oldest, and:

      1. closes the game (Restart-Game.ps1), deploys that request's checkout while it is closed
         (its tools\Install-UE4SS.ps1 -ModsOnly -Probe: never deploy into a running game, CLAUDE.md),
         starts the game and waits for the probe's resume to put Spyro back in a level;
      2. travels to the request's -Level, if it gave one;
      3. runs the request's script from its checkout (working directory = that checkout, with
         SPYRO_GAMETEST_ID set so its Invoke-Probe calls are let through), stopping it after its timeout;
      4. writes build\gametest\done\<id>\result.json, output.txt and the UE4SS.log of that launch.

    Status: passed (exit 0), failed (non-zero exit), timeout, crashed (the game exited during or right after
    the test), hung (the game stayed Not Responding for -HangSeconds; a minidump of it is saved and it is
    killed), error (the deploy, restart or travel failed, or the level never settled, so the script never ran).

    A test starts only once the level has settled: three probe `state` answers in a row, 4 s apart, in the
    level with travelling=false swapping=false, after the restart and again after any swap or travel.

    Crash watch: while a script runs, the game process is checked every 2 s. A crash or hang stops the
    script at once and saves crash.txt in the test's done folder: the new crash folders under
    %LOCALAPPDATA%\Falcon\Saved\Crashes, DumpInfo's stack of their minidump (UE4SS frames named by
    Resolve-Ue4ssStack.ps1 when its map exists) and the Windows Application Error events. The next test's
    restart brings the game back. -MaxBadInARow crashes/hangs/failed restarts in a row pause the queue
    (build\gametest\pause, with the reason inside), since the game probably no longer starts. While it runs, Install-UE4SS.ps1 and Restart-Game.ps1 refuse
    anyone else, and Invoke-Probe.ps1 refuses anyone but the running test while a test runs.

    When the queue drains and the last test deployed another checkout, the main checkout's mods are put
    back with one more restart (unless -NoRestore), so the game is left as main has it.

    Create build\gametest\pause to hold new tests (to play), build\gametest\stop to exit after the
    current one. Run it in a terminal of its own; it keeps going until stopped.

.PARAMETER DryRun
    Skip the restart, deploy and travel; just run the scripts. For testing this loop without the game.

.PARAMETER Once
    Exit when the queue is empty instead of waiting for more.

.PARAMETER NoRestore
    Leave the last tested checkout deployed when the queue drains.
#>
param(
    [switch] $DryRun,
    [switch] $Once,
    [switch] $NoRestore,
    [int] $Poll = 5,
    # Seconds the game may stay "Not Responding" during a test before it counts as hung (a dump is written).
    [int] $HangSeconds = 90,
    # After this many tests in a row end in a crash, hang or failed restart, the queue pauses itself.
    [int] $MaxBadInARow = 3,
    # The process watched for crashes. Only for testing the loop with a stand-in process.
    [string] $GameProcess = 'Spyro-Win64-Shipping'
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"
. "$PSScriptRoot\GameTest.ps1"

$env:SPYRO_GAMETEST_COORDINATOR = '1'
foreach ($d in 'queue', 'running', 'done') { New-Item -ItemType Directory -Force (Get-GameTestPath $d) | Out-Null }
Remove-Item -LiteralPath (Get-GameTestPath 'stop') -ErrorAction SilentlyContinue

$existing = Get-GameTestCoordinator
if ($existing -and $existing.pid -ne $PID) { throw "Another coordinator is running (pid $($existing.pid))." }

$state = @{ state = 'starting'; current = $null }
$myStart = (Get-Process -Id $PID).StartTime.ToString('o')
# Rewritten on every state change. Readers trust it while process $PID with this start time is alive.
function Update-Heartbeat {
    Write-JsonAtomic (Get-GameTestPath 'coordinator.json') ([ordered]@{
        pid = $PID; processStart = $myStart; state = $state.state; current = $state.current
        updated = (Get-Date -Format o); dryRun = [bool] $DryRun
    })
}
Update-Heartbeat

$ue4ssLog = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'
$deployed = $null   # checkout whose mods are in the game now ($null: unknown, assume main)
$badInARow = 0
$crashRoot = Join-Path $env:LOCALAPPDATA 'Falcon\Saved\Crashes'
$dumpInfo = Join-Path $MainRepoRoot 'build\DumpInfo\DumpInfo.exe'

function Log([string] $text) { Write-Host ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $text) }

# Closes the game, deploys $checkout's mods while it is closed, starts it and waits for the level.
function Restart-WithCheckout([string] $checkout) {
    if ($DryRun) { Log "(dry run) would restart with $checkout deployed"; return }
    $install = Join-Path $checkout 'tools\Install-UE4SS.ps1'
    if (-not (Test-Path $install)) { throw "No tools\Install-UE4SS.ps1 in $checkout" }
    $whileClosed = [scriptblock]::Create("& '$install' -ModsOnly -Probe")
    & (Join-Path $PSScriptRoot 'Restart-Game.ps1') -WhileClosed $whileClosed -Wait 240
    $script:deployed = $checkout
}

# A swap or travel answers "done" as soon as the new level is named, while its sublevels are still streaming
# in, and a probe reload started then crashed the game (2026-12-12, the regression suite's first run). So no
# test starts until three state answers in a row, 4 s apart, show Spyro in the level (the given one, or any
# after a plain restart) with travelling=false swapping=false.
function Wait-LevelSettled([string] $level, [int] $timeoutSeconds = 120) {
    $probe = Join-Path $PSScriptRoot 'Invoke-Probe.ps1'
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
    $events = Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'Application Error'; StartTime = $since } -ErrorAction SilentlyContinue |
        Where-Object { $_.Message -match $GameProcess }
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
    $status = 'error'; $exitCode = $null; $note = $null
    try {
        Log "test $id ($($request.worker)): $($request.script)"
        Restart-WithCheckout $request.checkout
        if (-not $DryRun) {
            Wait-LevelSettled
            if ($request.level) { Enter-Level $request.level; Wait-LevelSettled $request.level }
        }
        $game = Get-Process -Name $GameProcess -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $game -and -not $DryRun) { throw 'the game is not running after the restart' }
        $env:SPYRO_GAMETEST_ID = $id
        $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$($request.script)`"") +
            @($request.arguments | ForEach-Object { if ($_ -match '\s') { "`"$_`"" } else { $_ } })
        $errFile = "$out.stderr"
        $p = Start-Process powershell.exe -ArgumentList $argList -WorkingDirectory $request.checkout -NoNewWindow `
            -RedirectStandardOutput $out -RedirectStandardError $errFile -PassThru
        # Without touching the handle now, Windows PowerShell never reports the exit code.
        $null = $p.Handle
        $deadline = $started.AddSeconds([int] $request.timeout)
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
                $status = 'timeout'; $note = "stopped after $($request.timeout) s"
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
        if ($status -in 'crashed', 'hung') {
            $summary = Save-CrashReport $doneDir $started $hangDump
            if ($summary) { $note = "$note; $summary" }
            Log "  $note (crash.txt)"
        }
    } catch {
        $note = "$_"
        Add-Content -LiteralPath $out -Value "`n--- coordinator error ---`n$_"
        Log "  error: $_"
    } finally {
        Remove-Item Env:\SPYRO_GAMETEST_ID -ErrorAction SilentlyContinue
    }
    if (-not $DryRun -and (Test-Path $ue4ssLog)) {
        # UE4SS starts its log over each launch, so this is the whole launch the test ran in.
        try { Copy-Item -LiteralPath $ue4ssLog (Join-Path $doneDir 'ue4ss.log') } catch { }
    }
    Write-JsonAtomic (Join-Path $doneDir 'result.json') ([ordered]@{
        id = $id; worker = $request.worker; checkout = $request.checkout; script = $request.script
        status = $status; exitCode = $exitCode; note = $note
        started = $started.ToString('o'); seconds = [math]::Round(((Get-Date) - $started).TotalSeconds, 1)
    })
    Log "  -> $status$(if ($exitCode -ne $null) { " (exit $exitCode)" })"
    if ($status -in 'crashed', 'hung', 'error') { $script:badInARow++ } else { $script:badInARow = 0 }
    if ($script:badInARow -ge $MaxBadInARow) {
        $why = "paused by the coordinator: $($script:badInARow) tests in a row crashed, hung or could not start (last: $id, $status, $note). Delete this file to resume."
        [IO.File]::WriteAllText((Get-GameTestPath 'pause'), $why)
        Log "  PAUSED: $why"
        $script:badInARow = 0
    }
}

Log "coordinator up (pid $PID), queue $(Get-GameTestPath 'queue')$(if ($DryRun) { ' [dry run]' })"
try {
    # A request left in running\ by a coordinator that died is put back at the head of the queue.
    foreach ($f in Get-ChildItem (Get-GameTestPath 'running') -Filter *.json) {
        Move-Item -LiteralPath $f.FullName (Join-Path (Get-GameTestPath 'queue') $f.Name) -Force
    }
    while (-not (Test-Path (Get-GameTestPath 'stop'))) {
        $next = $null
        if (-not (Test-Path (Get-GameTestPath 'pause'))) {
            $next = Get-ChildItem (Get-GameTestPath 'queue') -Filter *.json | Sort-Object Name | Select-Object -First 1
        }
        if (-not $next) {
            $state.state = if (Test-Path (Get-GameTestPath 'pause')) { 'paused' } else { 'idle' }
            $state.current = $null
            Update-Heartbeat
            if (-not $NoRestore -and $deployed -and $deployed -ne $MainRepoRoot -and $state.state -eq 'idle') {
                Log "queue empty: putting the main checkout's mods back"
                try { Restart-WithCheckout $MainRepoRoot } catch { Log "  restore failed: $_" }
            }
            if ($Once) { break }
            Start-Sleep -Seconds $Poll
            continue
        }
        $runningFile = Join-Path (Get-GameTestPath 'running') $next.Name
        try { Move-Item -LiteralPath $next.FullName $runningFile -ErrorAction Stop } catch { continue }
        $request = Get-Content -LiteralPath $runningFile -Raw | ConvertFrom-Json
        $state.state = 'testing'; $state.current = $request.id
        Update-Heartbeat
        Invoke-Request $request
        Remove-Item -LiteralPath $runningFile -ErrorAction SilentlyContinue
    }
} finally {
    Remove-Item -LiteralPath (Get-GameTestPath 'coordinator.json') -ErrorAction SilentlyContinue
    Log 'coordinator stopped'
}
