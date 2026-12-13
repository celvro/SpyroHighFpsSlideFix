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

    Status: passed (exit 0), failed (non-zero exit), timeout, crashed (the game was gone afterwards),
    error (the deploy or restart failed). While it runs, Install-UE4SS.ps1 and Restart-Game.ps1 refuse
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
    [int] $Poll = 5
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
        if ($request.level -and -not $DryRun) {
            & (Join-Path $PSScriptRoot 'Invoke-Probe.ps1') "travel $($request.level)" -Timeout 300 | ForEach-Object { Log "  $_" }
        }
        $env:SPYRO_GAMETEST_ID = $id
        $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$($request.script)`"") +
            @($request.arguments | ForEach-Object { if ($_ -match '\s') { "`"$_`"" } else { $_ } })
        $errFile = "$out.stderr"
        $p = Start-Process powershell.exe -ArgumentList $argList -WorkingDirectory $request.checkout -NoNewWindow `
            -RedirectStandardOutput $out -RedirectStandardError $errFile -PassThru
        # Without touching the handle now, Windows PowerShell never reports the exit code.
        $null = $p.Handle
        $timeoutMs = [int] $request.timeout * 1000
        if (-not $p.WaitForExit($timeoutMs)) {
            & taskkill.exe /T /F /PID $p.Id | Out-Null
            $status = 'timeout'; $note = "stopped after $($request.timeout) s"
        } else {
            $p.WaitForExit()
            $exitCode = $p.ExitCode
            $status = if ($exitCode -eq 0) { 'passed' } else { 'failed' }
        }
        if (Test-Path $errFile) {
            $err = Get-Content -LiteralPath $errFile -Raw
            if ($err) { Add-Content -LiteralPath $out -Value "`n--- stderr ---`n$err" }
            Remove-Item -LiteralPath $errFile
        }
        if (-not $DryRun -and -not (Get-Process -Name 'Spyro-Win64-Shipping' -ErrorAction SilentlyContinue)) {
            $status = 'crashed'; $note = 'the game was not running after the test'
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
