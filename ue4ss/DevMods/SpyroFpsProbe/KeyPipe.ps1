<#
.SYNOPSIS
    Real key and mouse presses for the probe: reads commands from stdin and posts them to Spyro's game window,
    the same messages a keyboard produces. The game does not need to be in front, except for Sparx.

.DESCRIPTION
    tools/Restart-Game.ps1 starts this hidden with -Serve, before the game: it listens on a named pipe of this mod
    folder, and lib/realkeys.lua connects to it. With no such pipe (a game started another way) realkeys.lua starts
    it with io.popen(..., "w"), whose terminal window nothing can prevent. Commands, one per line:

        d <vk>    key down          u <vk>    key up          t <vk>    down, 60 ms, up
        md / mu   left mouse down / up at the window's centre
        f         bring the game window to the front
        pad       start PadPipe\PadPipe.exe without a window, on a pipe of its own (tools/padtake.lua)

    <vk> is a Windows virtual-key code in decimal (32 Space, 13 Enter). When the window is found and the
    pipe is ready, keypipe.ready ("<pid> <window> <in front 0|1>", again after each f) is written next to this
    script. It exits when its input closes (the game
    exited) or the game window is gone; with -Serve, once no game has run from this folder for 90 s,
    or once a deploy has replaced this script.

    Why: a level replay plays the take's Jump presses as real Space presses, so a press that the recording
    made into a conversation's text box (Space is Jump and UI_Confirm) reaches the box the same way.
    Calling the box's own Blueprint press function from Lua froze the game (docs/probe.md).

    The window is found by class (UnrealWindow) in the Spyro-Win64-Shipping process: the process's
    MainWindowHandle is UE4SS's console.
#>
param([switch] $Serve)
$ErrorActionPreference = 'Stop'
Add-Type -TypeDefinition @'
using System; using System.Text; using System.Runtime.InteropServices;
public static class SpyroKeys {
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] public static extern uint MapVirtualKey(uint code, uint mapType);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
    [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr h, int cmd);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    public static IntPtr UnrealWindow(uint want) {
        IntPtr found = IntPtr.Zero;
        EnumWindows((h, l) => {
            uint pid; GetWindowThreadProcessId(h, out pid);
            if (pid != want) return true;
            var c = new StringBuilder(64); GetClassName(h, c, 64);
            if (c.ToString() != "UnrealWindow") return true;
            found = h; return false;
        }, IntPtr.Zero);
        return found;
    }
    // lParam as a keyboard sets it: repeat count 1, the scan code, and for an up the previous-state and
    // transition bits.
    public static bool Key(IntPtr window, uint vk, bool down) {
        long scan = MapVirtualKey(vk, 0) & 0xFF;
        long lParam = 1 | (scan << 16) | (down ? 0 : (3L << 30));
        return PostMessage(window, down ? 0x100u : 0x101u, (IntPtr)vk, (IntPtr)lParam);
    }
    public static bool Mouse(IntPtr window, bool down) {
        RECT r; GetClientRect(window, out r);
        long lParam = (long)(((uint)((r.B - r.T) / 2) << 16) | (uint)((r.R - r.L) / 2));
        return PostMessage(window, down ? 0x201u : 0x202u, (IntPtr)(down ? 1 : 0), (IntPtr)lParam);
    }
    // An Alt tap lifts the foreground lock. Nothing here waits on the window in front: it may be a frozen game's.
    public static bool Focus(IntPtr window) {
        if (GetForegroundWindow() == window) return true;
        keybd_event(0x12, 0, 0, UIntPtr.Zero); keybd_event(0x12, 0, 2, UIntPtr.Zero);
        ShowWindowAsync(window, 9);
        SetForegroundWindow(window);
        return GetForegroundWindow() == window;
    }
}
'@

$ready = Join-Path $PSScriptRoot 'keypipe.ready'
# This mod folder is Win64\ue4ss\Mods\SpyroFpsProbe: the game is the exe in that Win64, not another copy of
# the game running next to it (tools\New-GameCopy.ps1).
$exe = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..\Spyro-Win64-Shipping.exe'))
function Get-Game {
    Get-Process Spyro-Win64-Shipping -ErrorAction SilentlyContinue |
        Where-Object { try { $_.Path -ieq $exe } catch { $false } } | Select-Object -First 1
}

# lib/realkeys.lua makes the same names from the same folder. A new command needs a new kind: an older checkout's helper
# may still listen on the last one, and ignores what it does not know.
function Get-PipeName([string] $folder, [string] $kind = 'spyroinput') { $kind + '_' + ($folder -replace '[^A-Za-z0-9]+', '_').ToLowerInvariant() }

# Its input is closed at once: a PadPipe.exe built before it knew the pipe then ends instead of keeping its pad.
function Start-Pad {
    $padReady = Join-Path $PSScriptRoot 'padpipe.ready'
    try {
        $info = New-Object Diagnostics.ProcessStartInfo (Join-Path $PSScriptRoot 'PadPipe\PadPipe.exe'), "`"$padReady`" $(Get-PipeName $PSScriptRoot 'spyropad')"
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.RedirectStandardInput = $true
        [Diagnostics.Process]::Start($info).StandardInput.Close()
    } catch { [IO.File]::WriteAllText($padReady, "error $($_.Exception.Message)") }
}

# Posts the keys $source names until it ends or the window is gone. 1: no game, 2: no window.
function Send-Keys([IO.TextReader] $source) {
    # The game may connect before its window is up.
    for ($i = 0; $i -lt 60; $i++) {
        $game = Get-Game
        if (-not $game) { return 1 }
        $window = [SpyroKeys]::UnrealWindow([uint32]$game.Id)
        if ($window -ne [IntPtr]::Zero) { break }
        Start-Sleep -Milliseconds 500
    }
    if ($window -eq [IntPtr]::Zero) { return 2 }
    $say = { param($front) [IO.File]::WriteAllText($ready, "$($game.Id) $window $([int]$front)") }
    & $say ([SpyroKeys]::GetForegroundWindow() -eq $window)
    try {
        while ($null -ne ($line = $source.ReadLine())) {
            if ($line -eq 'pad') { Start-Pad; continue }
            if ($line -eq 'f') { & $say ([SpyroKeys]::Focus($window)); continue }
            if ($line -match '^m([du])$') {
                if ([SpyroKeys]::Mouse($window, $Matches[1] -eq 'd')) { continue } else { break }
            }
            if ($line -notmatch '^([dut])\s+(\d+)') { continue }
            $vk = [uint32]$Matches[2]
            $ok = switch ($Matches[1]) {
                'd' { [SpyroKeys]::Key($window, $vk, $true) }
                'u' { [SpyroKeys]::Key($window, $vk, $false) }
                't' { $a = [SpyroKeys]::Key($window, $vk, $true); Start-Sleep -Milliseconds 60; $a -and [SpyroKeys]::Key($window, $vk, $false) }
            }
            if (-not $ok) { break } # the window is gone
        }
    } catch [IO.IOException] { } finally {
        Remove-Item $ready -ErrorAction SilentlyContinue
    }
    return 0
}

if (-not $Serve) { exit (Send-Keys ([Console]::In)) }

# One server per folder: a restart's server waits for the last one to go.
$pipe = $null
for ($try = 0; -not $pipe; $try++) {
    # The buffer keeps a write from waiting for this side to read: it would hold up the game's frame.
    try { $pipe = New-Object IO.Pipes.NamedPipeServerStream((Get-PipeName $PSScriptRoot), 'InOut', 1, 'Byte', 'Asynchronous', 4096, 4096) }
    catch { if ($try -ge 100) { exit 3 }; Start-Sleep -Seconds 1 }
}
$version = (Get-Item $PSCommandPath).LastWriteTimeUtc
function Test-Replaced { (Get-Item $PSCommandPath).LastWriteTimeUtc -ne $version }
$seen = Get-Date
while (-not (Test-Replaced)) {
    $wait = $pipe.BeginWaitForConnection($null, $null)
    while (-not $wait.AsyncWaitHandle.WaitOne(10000)) {
        if (Test-Replaced) { exit 0 }
        if (Get-Game) { $seen = Get-Date } elseif (((Get-Date) - $seen).TotalSeconds -gt 90) { exit 0 }
    }
    try {
        $pipe.EndWaitForConnection($wait)
        $null = Send-Keys (New-Object IO.StreamReader($pipe))
    } catch [IO.IOException] { }
    try { $pipe.Disconnect() } catch { }
    $seen = Get-Date
}
