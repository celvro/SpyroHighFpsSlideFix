// Window, CPU and power state of a game process, for the frame-rate tests (tools\tests\game\fps_limits.ps1,
// present_mode.ps1) and Restart-Game.ps1's window placement. docs/findings/frame-rate-ceiling.md.
// C# 5 (Windows PowerShell's Add-Type): no string interpolation, no out _.
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Forms;

public static class GameWindow
{
    // ---- CPU topology and per-CPU busy time ----
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetLogicalProcessorInformationEx(int rel, IntPtr buf, ref int len);
    // Efficiency class per logical CPU of group 0 (higher = faster cores; all equal on a non-hybrid CPU).
    public static int[] EfficiencyClasses()
    {
        int len = 0; GetLogicalProcessorInformationEx(0, IntPtr.Zero, ref len);
        IntPtr buf = Marshal.AllocHGlobal(len);
        try
        {
            if (!GetLogicalProcessorInformationEx(0, buf, ref len)) return null;
            int n = Environment.ProcessorCount; int[] eff = new int[n];
            for (int i = 0; i < n; i++) eff[i] = -1;
            int off = 0;
            while (off < len)
            {
                IntPtr p = new IntPtr(buf.ToInt64() + off);
                int rel = Marshal.ReadInt32(p, 0); int size = Marshal.ReadInt32(p, 4);
                if (rel == 0)
                {
                    int ec = Marshal.ReadByte(p, 9); int gc = Marshal.ReadInt16(p, 30);
                    for (int g = 0; g < gc; g++)
                    {
                        long mask = Marshal.ReadInt64(p, 32 + g * 16); int grp = Marshal.ReadInt16(p, 40 + g * 16);
                        if (grp != 0) continue;
                        for (int b = 0; b < n && b < 64; b++) if (((mask >> b) & 1) != 0) eff[b] = ec;
                    }
                }
                if (size <= 0) break;
                off += size;
            }
            return eff;
        }
        finally { Marshal.FreeHGlobal(buf); }
    }
    [DllImport("ntdll.dll")] static extern int NtQuerySystemInformation(int cls, IntPtr buf, int len, out int ret);
    // Per logical CPU: idle, kernel (includes idle), user, in 100 ns units.
    public static long[] CpuTimes()
    {
        int n = Environment.ProcessorCount; int sz = 48 * n; IntPtr buf = Marshal.AllocHGlobal(sz);
        try
        {
            int ret; if (NtQuerySystemInformation(8, buf, sz, out ret) != 0) return null;
            long[] r = new long[3 * n];
            for (int i = 0; i < n; i++) { r[3 * i] = Marshal.ReadInt64(buf, 48 * i); r[3 * i + 1] = Marshal.ReadInt64(buf, 48 * i + 8); r[3 * i + 2] = Marshal.ReadInt64(buf, 48 * i + 16); }
            return r;
        }
        finally { Marshal.FreeHGlobal(buf); }
    }
    [DllImport("ntdll.dll")] static extern int NtQueryTimerResolution(out uint min, out uint max, out uint cur);
    public static string TimerResolution() { uint a, b, c; NtQueryTimerResolution(out a, out b, out c); return string.Format("{0:N3} ms (coarsest {1:N3}, finest {2:N3})", c / 10000.0, a / 10000.0, b / 10000.0); }

    // ---- Windows power throttling (EcoQoS) for another process ----
    [StructLayout(LayoutKind.Sequential)] struct PPTS { public uint Version; public uint ControlMask; public uint StateMask; }
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool SetProcessInformation(IntPtr h, int cls, ref PPTS info, int size);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetProcessInformation(IntPtr h, int cls, ref PPTS info, int size);
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    // ProcessPowerThrottling (4): ControlMask says which policies the process decides itself, StateMask which of
    // those are on. 0x1 execution speed (EcoQoS), 0x4 ignore timer resolution. Control 0 = let Windows decide.
    public static string SetThrottle(int pid, uint control, uint state)
    {
        IntPtr h = OpenProcess(0x0200 | 0x0400, false, pid);
        if (h == IntPtr.Zero) return "open failed " + Marshal.GetLastWin32Error();
        try
        {
            PPTS s = new PPTS(); s.Version = 1; s.ControlMask = control; s.StateMask = state;
            return SetProcessInformation(h, 4, ref s, 12) ? "ok" : "set failed " + Marshal.GetLastWin32Error();
        }
        finally { CloseHandle(h); }
    }
    public static string GetThrottle(int pid)
    {
        IntPtr h = OpenProcess(0x1000, false, pid);
        if (h == IntPtr.Zero) return "open failed " + Marshal.GetLastWin32Error();
        try
        {
            PPTS s = new PPTS(); s.Version = 1;
            return GetProcessInformation(h, 4, ref s, 12) ? string.Format("control 0x{0:X} state 0x{1:X}", s.ControlMask, s.StateMask) : "get failed " + Marshal.GetLastWin32Error();
        }
        finally { CloseHandle(h); }
    }

    // ---- Windows ----
    delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern IntPtr GetShellWindow();
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint a, uint b, bool attach);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int attr, out int v, int size);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int attr, out RECT v, int size);
    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h, int attr, ref int v, int size);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")] static extern IntPtr GetWindowLongPtr(IntPtr h, int i);
    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW")] static extern IntPtr SetWindowLongPtr(IntPtr h, int i, IntPtr v);
    [StructLayout(LayoutKind.Sequential)] struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO i);
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);

    public static double IdleSeconds() { LASTINPUTINFO i = new LASTINPUTINFO(); i.cbSize = 8; GetLastInputInfo(ref i); return unchecked((uint)Environment.TickCount - i.dwTime) / 1000.0; }

    // The game's main window: class UnrealWindow, visible, owned by pid.
    public static IntPtr Find(int pid)
    {
        IntPtr found = IntPtr.Zero;
        EnumWindows(delegate (IntPtr h, IntPtr l)
        {
            uint p; GetWindowThreadProcessId(h, out p);
            if (p == pid && IsWindowVisible(h)) { StringBuilder c = new StringBuilder(64); GetClassName(h, c, 64); if (c.ToString() == "UnrealWindow") { found = h; return false; } }
            return true;
        }, IntPtr.Zero);
        return found;
    }
    public static string Describe(IntPtr h)
    {
        if (h == IntPtr.Zero) return "(none)";
        StringBuilder t = new StringBuilder(256); GetWindowText(h, t, 256); uint p; GetWindowThreadProcessId(h, out p);
        string name = "?"; try { name = Process.GetProcessById((int)p).ProcessName; } catch { }
        string title = t.ToString().Trim(); if (title.Length > 40) title = title.Substring(0, 40);
        return name + " '" + title + "'";
    }
    public static bool Focus(IntPtr h)
    {
        IntPtr fg = GetForegroundWindow(); uint dummy;
        uint fgThread = GetWindowThreadProcessId(fg, out dummy); uint me = GetCurrentThreadId();
        bool attached = fgThread != 0 && fgThread != me && AttachThreadInput(me, fgThread, true);
        BringWindowToTop(h); SetForegroundWindow(h);
        if (attached) AttachThreadInput(me, fgThread, false);
        return GetForegroundWindow() == h;
    }
    public static RECT Rect(IntPtr h) { RECT r; GetWindowRect(h, out r); return r; }
    // DWMWA_CLOAKED: 0 shown; 1 cloaked by its app, 2 by the shell (another virtual desktop), 4 inherited.
    public static int Cloaked(IntPtr h) { int v; return DwmGetWindowAttribute(h, 14, out v, 4) == 0 ? v : -1; }
    // DWMWA_CLOAK on another process's window (HRESULT; DWM may refuse it).
    public static int SetCloak(IntPtr h, bool on) { int v = on ? 1 : 0; return DwmSetWindowAttribute(h, 13, ref v, 4); }
    public static bool IsTopmost(IntPtr h) { return (GetWindowLongPtr(h, -20).ToInt64() & 0x8) != 0; }
    // HWND_TOPMOST / HWND_NOTOPMOST without moving, sizing or activating it.
    public static bool SetTopmost(IntPtr h, bool on) { return SetWindowPos(h, new IntPtr(on ? -1 : -2), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010); }
    public static bool MoveTo(IntPtr h, int x, int y) { return SetWindowPos(h, IntPtr.Zero, x, y, 0, 0, 0x0001 | 0x0004 | 0x0010); }
    // WS_EX_TOOLWINDOW: no taskbar button, and the shell shows the window on every virtual desktop.
    public static bool IsToolWindow(IntPtr h) { return (GetWindowLongPtr(h, -20).ToInt64() & 0x80) != 0; }
    public static void SetToolWindow(IntPtr h, bool on)
    {
        long ex = GetWindowLongPtr(h, -20).ToInt64();
        ex = on ? (ex | 0x80) : (ex & ~0x80L);
        SetWindowLongPtr(h, -20, new IntPtr(ex));
        SetWindowPos(h, IntPtr.Zero, 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0004 | 0x0010 | 0x0020);
    }
    // Visible, uncloaked windows above h in z-order that overlap it, and the largest share one covers.
    public static string Occluders(IntPtr game)
    {
        RECT g; GetWindowRect(game, out g); double ga = Math.Max(1.0, (double)(g.R - g.L) * (g.B - g.T));
        StringBuilder sb = new StringBuilder(); double maxFrac = 0; int count = 0;
        for (IntPtr w = GetWindow(game, 3); w != IntPtr.Zero; w = GetWindow(w, 3))
        {
            if (!IsWindowVisible(w) || IsIconic(w)) continue;
            int cl; if (DwmGetWindowAttribute(w, 14, out cl, 4) == 0 && cl != 0) continue;
            RECT r; if (DwmGetWindowAttribute(w, 9, out r, 16) != 0) GetWindowRect(w, out r);
            double ix = Math.Max(0, Math.Min(r.R, g.R) - Math.Max(r.L, g.L)), iy = Math.Max(0, Math.Min(r.B, g.B) - Math.Max(r.T, g.T));
            if (ix * iy <= 0) continue;
            double f = ix * iy / ga; if (f > maxFrac) maxFrac = f;
            if (count++ < 4) sb.AppendFormat("{0} {1:P0}; ", Describe(w), f);
        }
        return string.Format("covered up to {0:P0}{1}", maxFrac, count > 0 ? " by " + sb.ToString().TrimEnd(' ', ';') : "");
    }
    // Presses the keys down in order and lets them go in reverse (a hotkey chord, e.g. 0x12 0x10 0x79 = Alt+Shift+F10).
    public static void Chord(byte[] vks)
    {
        foreach (byte k in vks) keybd_event(k, 0, 0, UIntPtr.Zero);
        System.Threading.Thread.Sleep(60);
        for (int i = vks.Length - 1; i >= 0; i--) keybd_event(vks[i], 0, 2, UIntPtr.Zero);
    }
    // Ctrl+Win+Right (or Left): the next (previous) virtual desktop, as the user switches.
    public static void SwitchDesktop(bool right)
    {
        byte arrow = (byte)(right ? 0x27 : 0x25);
        keybd_event(0xA2, 0, 0, UIntPtr.Zero); keybd_event(0x5B, 0, 0, UIntPtr.Zero);
        keybd_event(arrow, 0, 1, UIntPtr.Zero); keybd_event(arrow, 0, 1 | 2, UIntPtr.Zero);
        keybd_event(0x5B, 0, 2, UIntPtr.Zero); keybd_event(0xA2, 0, 2, UIntPtr.Zero);
    }
}

// A plain window that covers a rectangle without taking focus: topmost (or not), no taskbar button.
public class CoverForm : Form
{
    bool top;
    public CoverForm(int x, int y, int w, int h, bool topmost)
    {
        top = topmost;
        FormBorderStyle = FormBorderStyle.None; ShowInTaskbar = false; StartPosition = FormStartPosition.Manual;
        Bounds = new System.Drawing.Rectangle(x, y, w, h); BackColor = System.Drawing.Color.DimGray; TopMost = topmost;
    }
    protected override bool ShowWithoutActivation { get { return true; } }
    protected override CreateParams CreateParams
    {
        get { CreateParams cp = base.CreateParams; cp.ExStyle |= 0x08000000 | (top ? 0x8 : 0); return cp; }
    }
}
