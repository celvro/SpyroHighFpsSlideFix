<#
.SYNOPSIS
    Game-test script: the player's stop distance from full walk speed at each cap (docs/findings/braking.md).
    Queue: .\tools\Request-GameTest.ps1 -Script tools\tests\game\stop_distance.ps1 -Level LS102 -Exclusive -Main

.DESCRIPTION
    Settles in the level, brings the game window to the front (posted keys need focus, docs/probe.md),
    switches the probe to `mode replay actors=off`, then per cap runs the probe's tools/stoptest.lua: from
    the same standstill each time, W held -Hold seconds and released, -Stops times. The CSVs are copied to
    build\stoptest\<stamp>\ and tools\tests\game\stop_distance_measure.ps1 prints the braking distances.
#>
param([string] $Caps = '30,320', [int] $Stops = 3, [double] $Hold = 0.8, [double] $Dx = 0, [double] $Dy = 0,
      [string] $Level = 'LS102', [string] $Out = '')
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$probe = Join-Path $root 'tools\Invoke-Probe.ps1'
if (-not $Out) { $Out = Join-Path $root ("build\stoptest\" + $Level + "_" + (Get-Date -Format 'yyyyMMdd_HHmmss')) }
New-Item -ItemType Directory -Force $Out | Out-Null

function Invoke-P([string] $command, [double] $timeout = 20) {
    $text = & $probe $command -Timeout $timeout 2>&1 | Out-String
    return $text.Trim()
}
function Invoke-Eval([string] $lua) { return Invoke-P "eval $lua" }


Add-Type @'
using System; using System.Runtime.InteropServices; using System.Text;
public static class StopTestWin {
    public delegate bool P(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(P f, IntPtr l);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] static extern bool ShowWindowAsync(IntPtr h, int cmd);
    public static IntPtr Find(uint want) {
        IntPtr found = IntPtr.Zero;
        EnumWindows((h, l) => { uint pid; GetWindowThreadProcessId(h, out pid); if (pid != want) return true;
            var c = new StringBuilder(64); GetClassName(h, c, 64); if (c.ToString() != "UnrealWindow") return true;
            found = h; return false; }, IntPtr.Zero);
        return found;
    }
    public static bool Focus(IntPtr h) {
        if (GetForegroundWindow() == h) return true;
        keybd_event(0x12, 0, 0, UIntPtr.Zero); keybd_event(0x12, 0, 2, UIntPtr.Zero); // Alt: lifts the foreground lock
        // Async only: a frozen (suspended) game copy may own the foreground, and anything synchronous waits on it.
        ShowWindowAsync(h, 9);
        SetForegroundWindow(h);
        return GetForegroundWindow() == h;
    }
}
'@

function Set-GameFocus {
    $procs = @(Get-Process Spyro-Win64-Shipping -ErrorAction SilentlyContinue)
    # The coordinator's main game is the install's exe; with -Exclusive it is the one running the test.
    . (Join-Path $root 'tools\Config.ps1')
    $exe = $GameExe
    $game = $procs | Where-Object { try { $_.Path -ieq $exe } catch { $false } } | Select-Object -First 1
    if (-not $game) { $game = $procs | Select-Object -First 1 }
    if (-not $game) { return 'no game process' }
    $h = [StopTestWin]::Find([uint32]$game.Id)
    if ($h -eq [IntPtr]::Zero) { return 'no game window' }
    # In a runspace with a time limit: a stuck window call must not eat the test.
    $ps = [PowerShell]::Create().AddScript({ param($w) [StopTestWin]::Focus($w) }).AddArgument($h)
    $ar = $ps.BeginInvoke()
    if (-not $ar.AsyncWaitHandle.WaitOne(5000)) { return "focus timed out" }
    return "focused=" + ($ps.EndInvoke($ar) -join "")
}


Write-Host (Invoke-P "settle level=$Level timeout=120" 140)
Write-Host (Set-GameFocus)
Write-Host (Invoke-P 'state')
Write-Host (Invoke-P 'mode replay actors=off')
foreach ($cap in ($Caps -split ',')) {
    Write-Host "== cap $cap"
    Write-Host (Invoke-P "cap $cap")
    Start-Sleep -Seconds 1
    Write-Host (Set-GameFocus)
    $start = Invoke-Eval "return require('tools.stoptest').start({ cap = $cap, stops = $Stops, hold = $Hold, dx = $Dx, dy = $Dy })"
    Write-Host $start
    if ($start -notmatch 'started (.+\.csv)\s*$') { Write-Host 'FAIL: run did not start'; Invoke-P 'mode full' | Out-Null; exit 1 }
    $csv = $Matches[1]
    $deadline = (Get-Date).AddSeconds(60)
    $status = ''
    $fps = @()
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 2
        $status = Invoke-Eval "return require('tools.stoptest').status()"
        $st = Invoke-P 'state'
        if ($st -match 'fps=(\d+)') { $fps += [int]$Matches[1] }
        if ($status -notmatch 'running') { break }
    }
    Write-Host "status: $status"
    if ($fps.Count) { Write-Host ("fps samples: " + ($fps -join ' ')) }
    if ($status -match 'running') { Invoke-Eval "return require('tools.stoptest').abort()" | Out-Null }
    if (Test-Path $csv) { Copy-Item $csv (Join-Path $Out "cap$cap.csv") -Force }
}
Invoke-P 'cap 30' | Out-Null
Write-Host (Invoke-P 'mode full')
Write-Host "CSVs in $Out"
& (Join-Path $root 'tools\tests\game\stop_distance_measure.ps1') -Dir $Out
exit 0
