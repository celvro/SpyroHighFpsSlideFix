<#
.SYNOPSIS
    Real key presses for the probe: reads commands from stdin and posts them to Spyro's game window as
    WM_KEYDOWN / WM_KEYUP, the same messages a keyboard produces. The game does not need to be in front.

.DESCRIPTION
    tools/Restart-Game.ps1 starts this hidden with -Serve, before the game: it listens on a named pipe of this mod
    folder, and lib/realkeys.lua connects to it. With no such pipe (a game started another way) realkeys.lua starts
    it with io.popen(..., "w"), whose terminal window nothing can prevent. Commands, one per line:

        d <vk>    key down          u <vk>    key up          t <vk>    down, 60 ms, up

    <vk> is a Windows virtual-key code in decimal (32 Space, 13 Enter). When the window is found and the
    pipe is ready, keypipe.ready is written next to this script. It exits when its input closes (the game
    exited) or the game window is gone; with -Serve, once no game has run from this folder for 90 s.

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
    [IO.File]::WriteAllText($ready, "$($game.Id) $window")
    try {
        while ($null -ne ($line = $source.ReadLine())) {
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

# lib/realkeys.lua makes the same name from the same folder.
function Get-PipeName([string] $folder) { 'spyrokeys_' + ($folder -replace '[^A-Za-z0-9]+', '_').ToLowerInvariant() }

if (-not $Serve) { exit (Send-Keys ([Console]::In)) }

# One server per folder: a restart's server waits for the last one to go.
$pipe = $null
for ($try = 0; -not $pipe; $try++) {
    # The buffer keeps a write from waiting for this side to read: it would hold up the game's frame.
    try { $pipe = New-Object IO.Pipes.NamedPipeServerStream((Get-PipeName $PSScriptRoot), 'InOut', 1, 'Byte', 'Asynchronous', 4096, 4096) }
    catch { if ($try -ge 100) { exit 3 }; Start-Sleep -Seconds 1 }
}
$seen = Get-Date
while ($true) {
    $wait = $pipe.BeginWaitForConnection($null, $null)
    while (-not $wait.AsyncWaitHandle.WaitOne(10000)) {
        if (Get-Game) { $seen = Get-Date } elseif (((Get-Date) - $seen).TotalSeconds -gt 90) { exit 0 }
    }
    try {
        $pipe.EndWaitForConnection($wait)
        $null = Send-Keys (New-Object IO.StreamReader($pipe))
    } catch [IO.IOException] { }
    try { $pipe.Disconnect() } catch { }
    $seen = Get-Date
}
