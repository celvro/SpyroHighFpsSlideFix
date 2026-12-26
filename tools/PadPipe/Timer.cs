// Thread.Sleep(1) as 1 ms. Windows 11 ignores timeBeginPeriod in a process without a visible window, which then sleeps 15.6 ms.
using System.Runtime.InteropServices;

static class Timer1Ms
{
    [StructLayout(LayoutKind.Sequential)] struct Throttling { public uint Version, ControlMask, StateMask; }
    const int ProcessPowerThrottling = 4; const uint IgnoreTimerResolution = 4;

    [DllImport("winmm.dll")] static extern uint timeBeginPeriod(uint ms);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool SetProcessInformation(IntPtr process, int kind, ref Throttling value, int size);

    public static void Start(bool whileHidden = true)
    {
        timeBeginPeriod(1);
        if (!whileHidden) return;
        // Control without state: never ignore the resolution asked for.
        var t = new Throttling { Version = 1, ControlMask = IgnoreTimerResolution, StateMask = 0 };
        SetProcessInformation(System.Diagnostics.Process.GetCurrentProcess().Handle, ProcessPowerThrottling, ref t, Marshal.SizeOf<Throttling>());
    }

    // "PadPipe sleeptest <file> <seconds> [slow]": writes each second's mean Thread.Sleep(1) in ms. slow: without the hidden-window part.
    public static int Test(string file, int seconds, bool slow)
    {
        Start(!slow);
        var means = new List<double>(); var clock = System.Diagnostics.Stopwatch.StartNew();
        for (int s = 1; s <= seconds; s++)
        {
            int n = 0; double from = clock.Elapsed.TotalSeconds;
            while (clock.Elapsed.TotalSeconds < s) { Thread.Sleep(1); n++; }
            means.Add((clock.Elapsed.TotalSeconds - from) * 1000 / Math.Max(n, 1));
        }
        File.WriteAllText(file, string.Join(" ", means.Select(m => m.ToString("0.0", System.Globalization.CultureInfo.InvariantCulture))));
        return means.Max() < 3 ? 0 : 1;
    }
}
