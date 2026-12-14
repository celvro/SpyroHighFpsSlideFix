<#
.SYNOPSIS
    Game-test script: Sheila's basic moves at each cap (docs/findings/char-sheila.md).
    Queue: .\tools\Request-GameTest.ps1 -Script tools\tests\game\char_sheila.ps1 -Level LS306 -Exclusive

.DESCRIPTION
    Sheila's Alp (LS306) starts as Spyro with a short conversation; control switches to Sheila once it is
    over. This presses Continue the way a player does (settle's Enter on a text box, a real Space otherwise)
    until a Sheila pawn holds the controller, brings the game window to the front (posted keys need focus,
    docs/probe.md), then per cap runs the probe's tools/chartest_sheila.lua: each move from the same
    standstill, real keys, one CSV row per frame. The CSVs are copied to build\chartest\<stamp>\ and
    tools\tests\game\char_sheila_measure.ps1 prints the comparison.
#>
param([string] $Caps = '30,320', [int] $Passes = 2, [string] $Only = '', [double] $Yaw = 0, [double] $Dx = 0, [double] $Dy = -150, [double] $Dz = 15, [switch] $Map, [string] $Out = '', [switch] $Regression,
      [Alias('Video')] [switch] $Clip, [string] $ClipLabel = '')
# -Regression: the measure's REGRESSION lines (kick length, walkkick3) go to the output for tools\Test-Regressions.ps1
# (entry subchar-melee: -Only walkkick3 -Passes 3 -Regression); everything else goes to the host.
# -Video (-Clip): an OBS clip of each cap's moves (tools\Record-Clip.ps1 -Start/-Stop); queue -Exclusive -Main, since
# OBS cannot tell game copies apart (the coordinator closes them for a test with "video" in its arguments).
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$probe = Join-Path $root 'tools\Invoke-Probe.ps1'
if (-not $Out) { $Out = Join-Path $root ("build\chartest\sheila_" + (Get-Date -Format 'yyyyMMdd_HHmmss')) }
New-Item -ItemType Directory -Force $Out | Out-Null

function Invoke-P([string] $command, [double] $timeout = 20) {
    $text = & $probe $command -Timeout $timeout 2>&1 | Out-String
    return $text.Trim()
}
function Invoke-Eval([string] $lua) { return Invoke-P "eval $lua" }

Add-Type @'
using System; using System.Runtime.InteropServices; using System.Text;
public static class SheilaWin {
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
    $h = [SheilaWin]::Find([uint32]$game.Id)
    if ($h -eq [IntPtr]::Zero) { return 'no game window' }
    # In a runspace with a time limit: a stuck window call must not eat the test.
    $ps = [PowerShell]::Create().AddScript({ param($w) [SheilaWin]::Focus($w) }).AddArgument($h)
    $ar = $ps.BeginInvoke()
    if (-not $ar.AsyncWaitHandle.WaitOne(5000)) { return "focus timed out" }
    return "focused=" + ($ps.EndInvoke($ar) -join "")
}

Write-Host (Invoke-P 'settle level=LS306 timeout=120' 140)
# Press Continue until Sheila holds the controller (the conversation at the level's start).
$who = ''
$deadline = (Get-Date).AddSeconds(60)
while ((Get-Date) -lt $deadline) {
    $who = Invoke-Eval "return require('lib.playas').current(pawn)"
    if ($who -match 'Sheila') { break }
    Invoke-Eval "local rk = require('lib.realkeys'); rk.start(); if rk.ready() then rk.tap(rk.SPACE) end; return 'tap'" | Out-Null
    Start-Sleep -Milliseconds 800
}
Write-Host "pawn: $who"
if ($who -notmatch 'Sheila') { Write-Host 'FAIL: Sheila never took over'; exit 1 }
Write-Host (Invoke-P 'settle level=LS306 timeout=60' 80)
Write-Host (Set-GameFocus)
Write-Host (Invoke-P 'state')
if ($Map) { Write-Host (Invoke-Eval "return require('tools.chartest_sheila').map(100, 1500)") }

# The probe's trackers cost ~40 FPS (full mode); the moves need none of them, only this tool's own loop.
Write-Host (Invoke-P 'mode replay actors=off')
$onlyLua = if ($Only) { ", only = '$Only'" } else { '' }
$mouse = (Resolve-Path (Join-Path $PSScriptRoot 'sparx_keys.ps1')).Path -replace '\\', '/'
$csvs = @()
foreach ($cap in ($Caps -split ',')) {
    Write-Host "== cap $cap"
    Write-Host (Invoke-P "cap $cap")
    Start-Sleep -Seconds 1
    if ($Clip) { & (Join-Path $root 'tools\Record-Clip.ps1') -Start -Out "sheila_cap$cap.mp4" -Label "Sheila cap $cap $ClipLabel" | Out-Host }
    Write-Host (Set-GameFocus)
    $start = Invoke-Eval "return require('tools.chartest_sheila').start({ cap = $cap, passes = $Passes, yaw = $Yaw, dx = $Dx, dy = $Dy, dz = $Dz, mouse = '$mouse'$onlyLua })"
    Write-Host $start
    if ($start -notmatch 'started (.+\.csv)\s*$') { Write-Host 'FAIL: run did not start'; Invoke-P 'mode full' | Out-Null; exit 1 }
    $csv = $Matches[1]
    $deadline = (Get-Date).AddSeconds(200)
    $status = ''
    $fps = @()
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 3
        $status = Invoke-Eval "return require('tools.chartest_sheila').status()"
        if ($status -match 'fps=') { }
        $st = Invoke-P 'state'
        if ($st -match 'fps=(\d+)') { $fps += [int]$Matches[1] }
        if ($status -notmatch 'running') { break }
    }
    if ($Clip) { & (Join-Path $root 'tools\Record-Clip.ps1') -Stop | Out-Host }
    Write-Host "status: $status"
    if ($fps.Count) { Write-Host ("fps samples: " + ($fps -join ' ')) }
    if ($status -match 'running') { Invoke-Eval "return require('tools.chartest_sheila').abort()" | Out-Null }
    if (Test-Path $csv) {
        $dest = Join-Path $Out ("cap$cap.csv")
        Copy-Item $csv $dest -Force
        $csvs += $dest
    }
}
Invoke-P 'cap 30' | Out-Null
Write-Host (Invoke-P 'mode full')
Write-Host "CSVs in $Out"
& (Join-Path $root 'tools\tests\game\char_sheila_measure.ps1') -Dir $Out -Regression:$Regression |
    ForEach-Object { if ("$_" -like 'REGRESSION *') { Write-Output "$_" } else { Write-Host "$_" } }
exit 0
