<#
.SYNOPSIS
    Real keys and left mouse for tools/sparxtest.lua (Sparx reads his controls natively as input axes:
    SP3_Char_JoyL_X/Y = WASD, SP3_Char_FaceR = left mouse, SP3_Char_FaceL = Left Shift, SP3_Char_FaceD = Space,
    so lib/input.lua's component events do nothing to him; docs/probe.md).

.DESCRIPTION
    Started by the probe with io.popen(..., "w"), like the probe's own KeyPipe.ps1 (which only sends keys), and
    fed one command per line:

        d <vk> / u <vk>   key down / up (WM_KEYDOWN / WM_KEYUP)
        md / mu           left mouse down / up at the window centre (WM_LBUTTONDOWN / WM_LBUTTONUP)
        f                 bring the game window to the front (posted keys need the window focused)

    Args: the probe folder (Win64\ue4ss\Mods\SpyroFpsProbe, to find this copy's exe) and the ready file to write.
    The ready file holds "<pid> <window> <focused 0|1>" and is rewritten after every `f`.
#>
param([string] $ProbeDir, [string] $Ready)
$ErrorActionPreference = 'Stop'
Add-Type -TypeDefinition @'
using System; using System.Text; using System.Runtime.InteropServices;
public static class SparxKeys {
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] public static extern uint MapVirtualKey(uint code, uint mapType);
    [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint a, uint b, bool attach);
    [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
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
    // The usual way round the foreground lock: attach to the foreground thread's input, tap Alt, then ask.
    public static bool Focus(IntPtr window) {
        IntPtr fg = GetForegroundWindow();
        if (fg == window) return true;
        uint pid; uint fgThread = GetWindowThreadProcessId(fg, out pid);
        uint me = GetCurrentThreadId();
        AttachThreadInput(me, fgThread, true);
        keybd_event(0x12, 0, 0, UIntPtr.Zero); keybd_event(0x12, 0, 2, UIntPtr.Zero);
        ShowWindow(window, 9);
        BringWindowToTop(window);
        SetForegroundWindow(window);
        AttachThreadInput(me, fgThread, false);
        return GetForegroundWindow() == window;
    }
}
'@

$exe = [IO.Path]::GetFullPath((Join-Path $ProbeDir '..\..\..\Spyro-Win64-Shipping.exe'))
$game = Get-Process Spyro-Win64-Shipping -ErrorAction SilentlyContinue |
    Where-Object { try { $_.Path -ieq $exe } catch { $false } } | Select-Object -First 1
if (-not $game) { exit 1 }
$window = [SparxKeys]::UnrealWindow([uint32]$game.Id)
if ($window -eq [IntPtr]::Zero) { exit 2 }
function Write-Ready([bool] $focused) {
    [IO.File]::WriteAllText($Ready, "$($game.Id) $window $([int]$focused)")
}
Write-Ready ([SparxKeys]::GetForegroundWindow() -eq $window)

try {
    while ($null -ne ($line = [Console]::In.ReadLine())) {
        $ok = $true
        if ($line -match '^([du])\s+(\d+)') {
            $ok = [SparxKeys]::Key($window, [uint32]$Matches[2], $Matches[1] -eq 'd')
        } elseif ($line -match '^m([du])') {
            $ok = [SparxKeys]::Mouse($window, $Matches[1] -eq 'd')
        } elseif ($line -match '^f') {
            Write-Ready ([SparxKeys]::Focus($window))
        }
        if (-not $ok) { break }
    }
} finally {
    Remove-Item $Ready -ErrorAction SilentlyContinue
}
