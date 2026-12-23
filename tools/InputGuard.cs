// Usage: tools/Start-InputGuard.ps1 (started by the coordinator). Drops physical keys and mouse input (not flagged
// injected) while a game window is in front and a test runs. Tests post their keys as window messages, which no hook
// sees, or send them injected, which pass. Alt, Tab and the Windows keys always pass, so Alt+Tab still gets out.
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
    static void Topmost(HashSet<uint> pids, bool on)
    {
        EnumWindows((h, l) => {
            uint pid; GetWindowThreadProcessId(h, out pid);
            if (!pids.Contains(pid)) return true;
            var c = new StringBuilder(64); GetClassName(h, c, 64);
            if (c.ToString() == "UnrealWindow") SetWindowPos(h, new IntPtr(on ? -1 : -2), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010);
            return true;
        }, IntPtr.Zero);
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
                    var pids = new HashSet<uint>();
                    foreach (var p in Process.GetProcessesByName(processName)) pids.Add((uint)p.Id);
                    gamePids = pids;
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
