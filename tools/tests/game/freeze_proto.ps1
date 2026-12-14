<#
.SYNOPSIS
    Game-test script (queue it -Exclusive): prototype of "load several copies at once, freeze the waiting ones,
    run each test alone at full framerate". Answers: does a frozen copy cost the running one anything, and does
    a copy frozen for minutes run a replay correctly once thawed?

.DESCRIPTION
    Uses spare copies only (not coordinator slots): -Measured (default h, its own settings) and -Frozen (default
    e, f; low graphics). All of them are restarted at once into their takes' levels. Then:
      1. the frozen copies are suspended (NtSuspendProcess, every thread of the process);
      2. the measured copy replays its take at cap 320 -Repeat times (fps= is its framerate: compare 243-247
         alone and 153-157 next to two busy copies, docs/multicopy.md);
      3. each frozen copy in turn is resumed, its probe timed until it answers, the level checked, and its take
         replayed at 320, as the next test would be.
    Prints memory per copy while frozen, the freeze lengths, each replay's answer and how long each step took.
    The main game (the coordinator's) waits at 30 meanwhile.
#>
param(
    [string] $Measured = 'h',
    [string] $MeasuredTake = 'LS102_20261116_233040',
    [string[]] $Frozen = @('e', 'f'),
    [string[]] $FrozenTakes = @('LS224_20261212_210309', 'LS102_20261116_233040'),
    [int] $Repeat = 2
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$copyRoot = if ($env:SPYRO_COPIES_ROOT) { $env:SPYRO_COPIES_ROOT } else { 'C:\SpyroCopies' }
$savedEnv = $env:SPYRO_GAME_DIR
function Say([string] $s) { Write-Output ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $s) }
function Write-NoBom([string] $path, [string] $text) { [IO.File]::WriteAllText($path, $text, [Text.UTF8Encoding]::new($false)) }
function Invoke-In([string] $gameDir, [string] $command, [int] $timeout = 30) {
    $env:SPYRO_GAME_DIR = $gameDir
    try { $text = (@(& $probe -Command $command -Timeout $timeout -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim() }
    finally { $env:SPYRO_GAME_DIR = $savedEnv }
    [pscustomobject]@{ Ok = ($LASTEXITCODE -eq 0); Text = $text }
}
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class ProcFreeze {
    [DllImport("ntdll.dll")] static extern int NtSuspendProcess(IntPtr h);
    [DllImport("ntdll.dll")] static extern int NtResumeProcess(IntPtr h);
    [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(uint a, bool i, int pid);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    static int Call(int pid, bool suspend) {
        IntPtr h = OpenProcess(0x0800 /* SUSPEND_RESUME */, false, pid);
        if (h == IntPtr.Zero) return -1;
        try { return suspend ? NtSuspendProcess(h) : NtResumeProcess(h); } finally { CloseHandle(h); }
    }
    public static int Suspend(int pid) { return Call(pid, true); }
    public static int Resume(int pid) { return Call(pid, false); }
}
'@

$copies = @(@{ Name = $Measured; Take = $MeasuredTake; Graphics = 'keep' })
for ($i = 0; $i -lt $Frozen.Count; $i++) { $copies += @{ Name = $Frozen[$i]; Take = $FrozenTakes[$i]; Graphics = 'low' } }
foreach ($c in $copies) {
    $c.Dir = Join-Path $copyRoot $c.Name
    $c.Level = ($c.Take -split '_')[0]
    $c.GameIndex = [int]$c.Level.Substring(2, 1) - 1
}

$mainState = (@(& $probe state -Quiet 2>&1) -join ' ')
$mainCap = if ($mainState -match 'cap=(\d+)') { $Matches[1] } else { '0' }
$null = & $probe 'cap 30' -Quiet
$frozenPids = @()
$log = Join-Path $RepoRoot "build\multicopy\freeze_$(Get-Date -Format yyyyMMdd_HHmmss)"
New-Item -ItemType Directory -Force $log | Out-Null
try {
    foreach ($c in $copies) {
        $exists = Test-Path (Join-Path $c.Dir 'gamecopy.json')
        & (Join-Path $RepoRoot 'tools\New-GameCopy.ps1') -Name $c.Name -Refresh:$exists -Graphics $c.Graphics 2>&1 | Out-Null
        foreach ($p in Get-GameProcesses -Dir $c.Dir) { $null = $p.CloseMainWindow(); if (-not $p.WaitForExit(20000)) { Stop-Process -Id $p.Id -Force } }
    }
    # 1. Load every copy at once: one Restart-Game per copy, in parallel.
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $jobs = foreach ($c in $copies) {
        Write-NoBom (Join-Path $c.Dir 'Falcon\Binaries\Win64\ue4ss\Mods\SpyroFpsProbe\resume.txt') "$($c.Level) $($c.GameIndex) 0`r`n"
        $env:SPYRO_GAME_DIR = $c.Dir
        $out = Join-Path $log "restart_$($c.Name).txt"
        Start-Process powershell -PassThru -WindowStyle Hidden -RedirectStandardOutput $out -RedirectStandardError "$out.err" -ArgumentList @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $RepoRoot 'tools\Restart-Game.ps1'), '-Wait', '200')
        $env:SPYRO_GAME_DIR = $savedEnv
        Start-Sleep -Seconds 2
    }
    foreach ($j in $jobs) { $null = $j.WaitForExit(260000) }
    foreach ($c in $copies) {
        $s = Invoke-In $c.Dir 'state' 20
        if (-not ($s.Ok -and $s.Text -match "level=$($c.Level) ")) { throw "copy $($c.Name) is not in $($c.Level): $($s.Text) (see $log)" }
    }
    Say ("loaded {0} copies at once in {1:N0} s" -f $copies.Count, $sw.Elapsed.TotalSeconds)

    # 2. Freeze the waiting copies.
    foreach ($c in $copies | Select-Object -Skip 1) {
        $null = Invoke-In $c.Dir 'mode replay actors=off' 10
        $c.Pid = @(Get-GameProcesses -Dir $c.Dir -Names 'Spyro-Win64-Shipping')[0].Id
        $r = [ProcFreeze]::Suspend($c.Pid)
        $c.FrozenAt = Get-Date
        $frozenPids += $c.Pid
        Say "froze copy $($c.Name) (pid $($c.Pid), NTSTATUS $r)"
    }
    Start-Sleep -Seconds 3
    foreach ($c in $copies) {
        $p = @(Get-GameProcesses -Dir $c.Dir -Names 'Spyro-Win64-Shipping')[0]
        $cpu0 = $p.TotalProcessorTime.TotalMilliseconds; Start-Sleep -Seconds 2; $p.Refresh()
        Say ("  copy {0}: working set {1:N2} GB, private {2:N2} GB, CPU {3:N0} ms in 2 s" -f $c.Name, ($p.WorkingSet64 / 1GB), ($p.PrivateMemorySize64 / 1GB), ($p.TotalProcessorTime.TotalMilliseconds - $cpu0))
    }

    # 3. The measured copy, alone among frozen ones.
    $m = $copies[0]
    $null = Invoke-In $m.Dir 'mode replay actors=off' 10
    for ($n = 1; $n -le $Repeat; $n++) {
        $r = Invoke-In $m.Dir "replay take=$($m.Take) cap=320" 120
        Say "  copy $($m.Name) replay $n`: $($r.Text)"
    }
    foreach ($p in Get-GameProcesses -Dir $m.Dir) { $null = $p.CloseMainWindow(); if (-not $p.WaitForExit(20000)) { Stop-Process -Id $p.Id -Force } }

    # 4. Thaw each frozen copy in turn and run its test, as the next test would be.
    foreach ($c in $copies | Select-Object -Skip 1) {
        $frozenFor = ((Get-Date) - $c.FrozenAt).TotalSeconds
        $t = [Diagnostics.Stopwatch]::StartNew()
        $r = [ProcFreeze]::Resume($c.Pid)
        $frozenPids = @($frozenPids | Where-Object { $_ -ne $c.Pid })
        $s = Invoke-In $c.Dir 'state' 30
        $answered = $t.Elapsed.TotalSeconds
        Say ("thawed copy {0} after {1:N0} s frozen (NTSTATUS {2}); probe answered in {3:N1} s: {4}" -f $c.Name, $frozenFor, $r, $answered, $s.Text)
        Start-Sleep -Seconds 3
        $rp = Invoke-In $c.Dir "replay take=$($c.Take) cap=320" 120
        Say "  copy $($c.Name) replay: $($rp.Text)"
        $ue = Join-Path $c.Dir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'
        $errs = @(Select-String -Path $ue -Pattern 'error' -SimpleMatch -ErrorAction SilentlyContinue | Select-Object -Last 3 | ForEach-Object Line)
        if ($errs) { Say "  UE4SS.log errors: $($errs -join ' | ')" }
        foreach ($p in Get-GameProcesses -Dir $c.Dir) { $null = $p.CloseMainWindow(); if (-not $p.WaitForExit(20000)) { Stop-Process -Id $p.Id -Force } }
    }
} finally {
    foreach ($fp in $frozenPids) { $null = [ProcFreeze]::Resume($fp) }
    foreach ($c in $copies) { foreach ($p in Get-GameProcesses -Dir $c.Dir) { $null = $p.CloseMainWindow(); if (-not $p.WaitForExit(20000)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } } }
    $null = & $probe "cap $mainCap" -Quiet
}
