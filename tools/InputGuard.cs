// Usage: tools/Start-InputGuard.ps1 (started by the coordinator). Minimizes the terminals games open for helpers.
// Drops physical keys and mouse input (not flagged injected) while a game window is in front and a test runs.
// Tests post their keys as window messages, which no hook sees, or send them injected, which pass. Alt, Tab and the
// Windows keys always pass, so Alt+Tab still gets out.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

public static class InputGuard
{
    delegate IntPtr HookProc(int code, IntPtr w, IntPtr l);
    [StructLayout(LayoutKind.Sequential)] struct KBD { public uint vk, scan, flags, time; public IntPtr extra; }
    [StructLayout(LayoutKind.Sequential)] struct MSLL { public int x, y; public uint data, flags, time; public IntPtr extra; }
    [StructLayout(LayoutKind.Sequential)] struct MSG { public IntPtr h; public uint m; public IntPtr w, l; public uint t; public int x, y; }
    [DllImport("user32.dll")] static extern IntPtr SetWindowsHookEx(int id, HookProc proc, IntPtr mod, uint thread);
    [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr h, int code, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern int GetMessage(out MSG m, IntPtr h, uint a, uint b);
    [DllImport("user32.dll")] static extern bool PostThreadMessage(uint thread, uint m, IntPtr w, IntPtr l);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("kernel32.dll")] static extern IntPtr GetModuleHandle(string name);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);

    const uint LLKHF_INJECTED = 0x10, LLMHF_INJECTED = 0x01;
    static readonly HashSet<uint> Pass = new HashSet<uint> { 0x09, 0x12, 0xA4, 0xA5, 0x5B, 0x5C }; // Tab, Alt, LAlt, RAlt, LWin, RWin

    static volatile bool guarding;   // a test runs: set by the watcher
    static volatile bool gameInFront;
    static HashSet<uint> gamePids = new HashSet<uint>();
    public static long Dropped;
    static HookProc kbProc, msProc;  // kept alive: the hooks call them

    // The game is in front and a test runs. Updated every 100 ms by Watch, read by the hooks (which must be quick).
    public static bool Blocking() { return guarding && gameInFront; }

    static IntPtr Keyboard(int code, IntPtr w, IntPtr l)
    {
        if (code >= 0 && Blocking()) {
            KBD k = (KBD)Marshal.PtrToStructure(l, typeof(KBD));
            if ((k.flags & LLKHF_INJECTED) == 0 && !Pass.Contains(k.vk)) { Interlocked.Increment(ref Dropped); return (IntPtr)1; }
        }
        return CallNextHookEx(IntPtr.Zero, code, w, l);
    }

    static IntPtr Mouse(int code, IntPtr w, IntPtr l)
    {
        if (code >= 0 && Blocking()) {
            MSLL m = (MSLL)Marshal.PtrToStructure(l, typeof(MSLL));
            // Moves too: they turn the camera.
            if ((m.flags & LLMHF_INJECTED) == 0) { Interlocked.Increment(ref Dropped); return (IntPtr)1; }
        }
        return CallNextHookEx(IntPtr.Zero, code, w, l);
    }

    // A test runs: the coordinator's heartbeat names a current request (its own or a slot's), and the player isn't the one playing it.
    public static bool Testing(string heartbeat)
    {
        try { string s = File.ReadAllText(heartbeat); return Regex.IsMatch(s, "\"current\"\\s*:\\s*\"") && !Regex.IsMatch(s, "\"byHand\"\\s*:\\s*true"); } catch { return false; }
    }

    static bool Alive(int pid)
    {
        try { return !Process.GetProcessById(pid).HasExited; } catch { return false; }
    }

    // Every game window above other windows (on) or back among them, without taking focus.
    // Without waiting for the window (0x4000): a frozen game never answers, and would hold the guard until it runs again.
    public static void Topmost(HashSet<uint> pids, bool on)
    {
        EnumWindows((h, l) => {
            uint pid; GetWindowThreadProcessId(h, out pid);
            if (!pids.Contains(pid)) return true;
            var c = new StringBuilder(64); GetClassName(h, c, 64);
            if (c.ToString() == "UnrealWindow") SetWindowPos(h, new IntPtr(on ? -1 : -2), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010 | 0x4000);
            return true;
        }, IntPtr.Zero);
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] struct PROCESSENTRY32 {
        public uint size, usage, pid; public IntPtr heap; public uint module, threads, parent; public int pri; public uint flags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string exe; }
    [DllImport("kernel32.dll")] static extern IntPtr CreateToolhelp32Snapshot(uint flags, uint pid);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern bool Process32FirstW(IntPtr snap, ref PROCESSENTRY32 e);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern bool Process32NextW(IntPtr snap, ref PROCESSENTRY32 e);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll")] static extern bool AttachConsole(uint pid);
    [DllImport("kernel32.dll")] static extern bool FreeConsole();
    [DllImport("kernel32.dll")] static extern IntPtr GetConsoleWindow();
    [DllImport("user32.dll")] static extern bool ShowWindowAsync(IntPtr h, int cmd);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h, uint flags);

    static HashSet<uint> seen = new HashSet<uint>();
    // The cmd.exe of each helper a game started, once each: a window the player opens again stays open.
    public static List<uint> NewHelpers(IEnumerable<KeyValuePair<uint, uint>> cmds, HashSet<uint> games)
    {
        var now = new HashSet<uint>(); var fresh = new List<uint>();
        foreach (var c in cmds) if (games.Contains(c.Value)) { now.Add(c.Key); if (!seen.Contains(c.Key)) fresh.Add(c.Key); }
        seen = now;
        return fresh;
    }

    static readonly Dictionary<uint, int> tries = new Dictionary<uint, int>();
    // A terminal minimized while it opens shows itself again: its helper stays new until a later look finds it
    // minimized, for ten looks.
    public static void Looked(uint pid, bool minimized)
    {
        int n; tries.TryGetValue(pid, out n);
        if (minimized || n >= 9) { tries.Remove(pid); return; }
        tries[pid] = n + 1; seen.Remove(pid);
    }

    // One look at every process: the games, and each cmd.exe with its parent.
    static HashSet<uint> Look(string game, List<KeyValuePair<uint, uint>> cmds)
    {
        var games = new HashSet<uint>();
        IntPtr snap = CreateToolhelp32Snapshot(2, 0);
        var e = new PROCESSENTRY32(); e.size = (uint)Marshal.SizeOf(typeof(PROCESSENTRY32));
        for (bool ok = Process32FirstW(snap, ref e); ok; ok = Process32NextW(snap, ref e))
            if (string.Equals(e.exe, game + ".exe", StringComparison.OrdinalIgnoreCase)) games.Add(e.pid);
            else if (string.Equals(e.exe, "cmd.exe", StringComparison.OrdinalIgnoreCase)) cmds.Add(new KeyValuePair<uint, uint>(e.pid, e.parent));
        CloseHandle(snap);
        return games;
    }

    // The window belongs to the terminal program, not to cmd.exe: it owns the console's own, invisible one.
    static void MinimizeHelpers(List<KeyValuePair<uint, uint>> cmds, HashSet<uint> games)
    {
        foreach (uint pid in NewHelpers(cmds, games)) {
            FreeConsole();
            IntPtr h = AttachConsole(pid) ? GetConsoleWindow() : IntPtr.Zero;
            FreeConsole();
            IntPtr top = GetAncestor(h, 3);   // GA_ROOTOWNER
            var c = new StringBuilder(64); GetClassName(top, c, 64);
            bool minimized = c.ToString() != "PseudoConsoleWindow" && IsWindowVisible(top) && IsIconic(top);
            if (!minimized && h != IntPtr.Zero) { ShowWindowAsync(h, 7); if (top != h) ShowWindowAsync(top, 7); }
            Looked(pid, minimized);
        }
    }

    // Until the coordinator (coordinatorPid) exits: guards while a test runs, and keeps the game windows topmost.
    public static void Run(string heartbeat, int coordinatorPid, string processName)
    {
        Func<bool> isTesting = () => Testing(heartbeat);
        Func<bool> alive = () => Alive(coordinatorPid);
        bool wasTop = false;
        uint thread = GetCurrentThreadId();
        var watcher = new Thread(() => {
            int tick = 0;
            while (alive()) {
                if (tick++ % 10 == 0) {
                    var cmds = new List<KeyValuePair<uint, uint>>();
                    var pids = Look(processName, cmds);
                    gamePids = pids;
                    MinimizeHelpers(cmds, pids);
                    guarding = isTesting();
                    if (guarding || wasTop) Topmost(pids, guarding);
                    wasTop = guarding;
                }
                uint pid; GetWindowThreadProcessId(GetForegroundWindow(), out pid);
                gameInFront = gamePids.Contains(pid);
                Thread.Sleep(100);
            }
            if (wasTop) Topmost(gamePids, false);
            PostThreadMessage(thread, 0x12, IntPtr.Zero, IntPtr.Zero); // WM_QUIT
        });
        watcher.IsBackground = true;
        kbProc = Keyboard; msProc = Mouse;
        IntPtr mod = GetModuleHandle(null);
        IntPtr kb = SetWindowsHookEx(13, kbProc, mod, 0), ms = SetWindowsHookEx(14, msProc, mod, 0);
        watcher.Start();
        MSG msg;
        while (GetMessage(out msg, IntPtr.Zero, 0, 0) > 0) { }
        UnhookWindowsHookEx(kb); UnhookWindowsHookEx(ms);
    }
}
