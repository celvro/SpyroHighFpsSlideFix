// Stack sampler for tools\tests\game\cpu_profile.ps1 (compiled with Add-Type): suspends each given thread of
// another process every few milliseconds, walks its stack with dbghelp's StackWalk64 (x64 unwind data, so no
// symbols are needed) and records the frame addresses. The thread stays suspended for the walk, which slows
// it a little; WalkMicros reports by how much.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;

public static class CpuSampler
{
    [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
    [DllImport("kernel32.dll")] static extern IntPtr OpenThread(uint access, bool inherit, int tid);
    [DllImport("kernel32.dll")] static extern uint SuspendThread(IntPtr h);
    [DllImport("kernel32.dll")] static extern uint ResumeThread(IntPtr h);
    [DllImport("kernel32.dll")] static extern bool GetThreadContext(IntPtr h, IntPtr ctx);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll", CharSet = CharSet.Ansi)] static extern IntPtr GetProcAddress(IntPtr module, string name);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr GetModuleHandle(string name);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern int GetThreadDescription(IntPtr h, out IntPtr desc);
    [DllImport("kernel32.dll")] static extern IntPtr LocalFree(IntPtr p);
    [DllImport("winmm.dll")] static extern uint timeBeginPeriod(uint ms);
    [DllImport("winmm.dll")] static extern uint timeEndPeriod(uint ms);
    [DllImport("dbghelp.dll")] static extern uint SymSetOptions(uint options);
    [DllImport("dbghelp.dll", CharSet = CharSet.Ansi)] static extern bool SymInitialize(IntPtr process, string path, bool invade);
    [DllImport("dbghelp.dll")] static extern bool SymCleanup(IntPtr process);
    [DllImport("dbghelp.dll")] static extern bool StackWalk64(uint machine, IntPtr process, IntPtr thread, IntPtr frame,
        IntPtr context, IntPtr readMemory, IntPtr functionTableAccess, IntPtr getModuleBase, IntPtr translateAddress);

    [DllImport("dbghelp.dll")] static extern bool SymFromAddr(IntPtr process, ulong address, out ulong displacement, IntPtr symbol);

    const uint PROCESS_ALL_READ = 0x0400 | 0x0010;        // QUERY_INFORMATION | VM_READ
    const uint THREAD_ACCESS = 0x0002 | 0x0008 | 0x0040;  // SUSPEND_RESUME | GET_CONTEXT | QUERY_INFORMATION
    const int CONTEXT_SIZE = 1232;
    const uint CONTEXT_FULL = 0x10000B;

    public static double WalkMicros;   // mean time a thread was held suspended per sample

    public static string ThreadName(int tid)
    {
        IntPtr h = OpenThread(0x0800 /* QUERY_LIMITED_INFORMATION */, false, tid);
        if (h == IntPtr.Zero) return "";
        try
        {
            IntPtr p;
            if (GetThreadDescription(h, out p) < 0 || p == IntPtr.Zero) return "";
            string s = Marshal.PtrToStringUni(p);
            LocalFree(p);
            return s ?? "";
        }
        catch (EntryPointNotFoundException) { return ""; }
        finally { CloseHandle(h); }
    }

    // Returns one array per sample: [thread index, frame 0 (the instruction pointer), frame 1, ...].
    public static List<ulong[]> Sample(int pid, int[] tids, int durationMs, int maxFrames)
    {
        var result = new List<ulong[]>();
        IntPtr process = OpenProcess(PROCESS_ALL_READ, false, pid);
        if (process == IntPtr.Zero) throw new Exception("OpenProcess failed: " + Marshal.GetLastWin32Error());
        var threads = new IntPtr[tids.Length];
        for (int i = 0; i < tids.Length; i++)
        {
            threads[i] = OpenThread(THREAD_ACCESS, false, tids[i]);
            if (threads[i] == IntPtr.Zero) throw new Exception("OpenThread failed for " + tids[i]);
        }
        SymSetOptions(0x4 /* DEFERRED_LOADS */ | 0x200 /* FAIL_CRITICAL_ERRORS */);
        if (!SymInitialize(process, System.IO.Path.GetTempPath(), true)) throw new Exception("SymInitialize failed");
        IntPtr dbghelp = GetModuleHandle("dbghelp.dll");
        IntPtr fta = GetProcAddress(dbghelp, "SymFunctionTableAccess64");
        IntPtr gmb = GetProcAddress(dbghelp, "SymGetModuleBase64");
        IntPtr ctxRaw = Marshal.AllocHGlobal(CONTEXT_SIZE + 16);
        IntPtr ctx = new IntPtr((ctxRaw.ToInt64() + 15) & ~15L);
        IntPtr frame = Marshal.AllocHGlobal(1024);
        var rnd = new Random(1);
        var sw = new Stopwatch();
        double held = 0; int walks = 0;
        timeBeginPeriod(1);
        try
        {
            var total = Stopwatch.StartNew();
            var frames = new List<ulong>(maxFrames + 1);
            while (total.ElapsedMilliseconds < durationMs)
            {
                for (int i = 0; i < threads.Length; i++)
                {
                    frames.Clear();
                    frames.Add((ulong)i);
                    sw.Restart();
                    if (SuspendThread(threads[i]) == 0xFFFFFFFF) continue;
                    try
                    {
                        for (int b = 0; b < CONTEXT_SIZE; b += 8) Marshal.WriteInt64(ctx, b, 0);
                        Marshal.WriteInt32(ctx, 0x30, unchecked((int)CONTEXT_FULL));
                        if (!GetThreadContext(threads[i], ctx)) continue;
                        for (int b = 0; b < 1024; b += 8) Marshal.WriteInt64(frame, b, 0);
                        Marshal.WriteInt64(frame, 0, Marshal.ReadInt64(ctx, 0xF8));   // AddrPC  = Rip
                        Marshal.WriteInt32(frame, 12, 3);                              // AddrModeFlat
                        Marshal.WriteInt64(frame, 32, Marshal.ReadInt64(ctx, 0xA0));  // AddrFrame = Rbp
                        Marshal.WriteInt32(frame, 44, 3);
                        Marshal.WriteInt64(frame, 48, Marshal.ReadInt64(ctx, 0x98));  // AddrStack = Rsp
                        Marshal.WriteInt32(frame, 60, 3);
                        for (int n = 0; n < maxFrames; n++)
                        {
                            if (!StackWalk64(0x8664, process, threads[i], frame, ctx, IntPtr.Zero, fta, gmb, IntPtr.Zero)) break;
                            ulong pc = (ulong)Marshal.ReadInt64(frame, 0);
                            if (pc == 0) break;
                            frames.Add(pc);
                        }
                    }
                    finally { ResumeThread(threads[i]); }
                    held += sw.Elapsed.TotalMilliseconds * 1000; walks++;
                    if (frames.Count > 1) result.Add(frames.ToArray());
                }
                Thread.Sleep(2 + rnd.Next(3));   // 2-4 ms, jittered so samples don't lock to the frame rhythm
            }
        }
        finally
        {
            timeEndPeriod(1);
            SymCleanup(process);
            Marshal.FreeHGlobal(ctxRaw); Marshal.FreeHGlobal(frame);
            foreach (var t in threads) CloseHandle(t);
            CloseHandle(process);
        }
        WalkMicros = walks > 0 ? held / walks : 0;
        return result;
    }

    // Names addresses in the running process: "symbol+0xoffset", or null. Without PDBs (none are downloaded) dbghelp
    // falls back to each module's exports, so a Windows DLL's address names the exported function at or before it:
    // right for the Nt*/user32 entry points a thread calls, approximate inside them.
    public static string[] Resolve(int pid, ulong[] addrs)
    {
        var names = new string[addrs.Length];
        IntPtr process = OpenProcess(PROCESS_ALL_READ, false, pid);
        if (process == IntPtr.Zero) throw new Exception("OpenProcess failed: " + Marshal.GetLastWin32Error());
        SymSetOptions(0x2 /* UNDNAME */ | 0x4 /* DEFERRED_LOADS */ | 0x200 /* FAIL_CRITICAL_ERRORS */);
        if (!SymInitialize(process, System.IO.Path.GetTempPath(), true)) { CloseHandle(process); throw new Exception("SymInitialize failed"); }
        const int SIZE = 88, MAXNAME = 500;   // sizeof(SYMBOL_INFO) on x64; Name at 84, NameLen at 76, MaxNameLen at 80
        IntPtr sym = Marshal.AllocHGlobal(SIZE + MAXNAME + 8);
        try
        {
            for (int i = 0; i < addrs.Length; i++)
            {
                for (int b = 0; b < SIZE; b += 4) Marshal.WriteInt32(sym, b, 0);
                Marshal.WriteInt32(sym, 0, SIZE);
                Marshal.WriteInt32(sym, 80, MAXNAME);
                ulong disp;
                if (!SymFromAddr(process, addrs[i], out disp, sym)) continue;
                int len = Math.Min(Marshal.ReadInt32(sym, 76), MAXNAME);
                names[i] = Marshal.PtrToStringAnsi(new IntPtr(sym.ToInt64() + 84), len) + "+0x" + disp.ToString("x");
            }
        }
        finally { Marshal.FreeHGlobal(sym); SymCleanup(process); CloseHandle(process); }
        return names;
    }
}
