<#
    Real key and mouse-button messages for tools/tests/game/char_byrd.lua (Spyro 3's sub-characters read the
    native SP3_Char_* axis mappings from the keyboard, not the character input component's Blueprint events).
    The probe's KeyPipe.ps1 does keys only; this adds the left and right mouse buttons. Started by the Lua with
    io.popen(..., "w"); one command per line on stdin:

        d <vk> / u <vk>      WM_KEYDOWN / WM_KEYUP (decimal virtual-key code)
        md L|R / mu L|R      WM_xBUTTONDOWN / WM_xBUTTONUP at the window's centre

    -Exe is the game exe whose window gets them (each game copy has its own). <ready file> is written when the
    window is found.
#>
param([Parameter(Mandatory)] [string] $Exe, [Parameter(Mandatory)] [string] $Ready)
$ErrorActionPreference = 'Stop'
Add-Type -TypeDefinition @'
using System; using System.Text; using System.Runtime.InteropServices;
public static class CharKeys {
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] public static extern uint MapVirtualKey(uint code, uint mapType);
    [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr h, out RECT r);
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
    public static bool Mouse(IntPtr window, bool right, bool down) {
        RECT r; GetClientRect(window, out r);
        long lParam = (long)(((uint)((r.B - r.T) / 2) << 16) | (uint)((r.R - r.L) / 2));
        uint msg = right ? (down ? 0x204u : 0x205u) : (down ? 0x201u : 0x202u);
        long wParam = down ? (right ? 0x2 : 0x1) : 0;
        return PostMessage(window, msg, (IntPtr)wParam, (IntPtr)lParam);
    }
}
'@
$exe = [IO.Path]::GetFullPath($Exe)
$game = Get-Process Spyro-Win64-Shipping -ErrorAction SilentlyContinue |
    Where-Object { try { $_.Path -ieq $exe } catch { $false } } | Select-Object -First 1
if (-not $game) { exit 1 }
$window = [CharKeys]::UnrealWindow([uint32]$game.Id)
if ($window -eq [IntPtr]::Zero) { exit 2 }
[IO.File]::WriteAllText($Ready, "$($game.Id) $window")
try {
    while ($null -ne ($line = [Console]::In.ReadLine())) {
        if ($line -match '^([du])\s+(\d+)') {
            $ok = [CharKeys]::Key($window, [uint32]$Matches[2], $Matches[1] -eq 'd')
        } elseif ($line -match '^m([du])\s+([LR])') {
            $ok = [CharKeys]::Mouse($window, $Matches[2] -eq 'R', $Matches[1] -eq 'd')
        } else { continue }
        if (-not $ok) { break }
    }
} finally {
    Remove-Item $Ready -ErrorAction SilentlyContinue
}
