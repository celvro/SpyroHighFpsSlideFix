// Thread.Sleep(1) as 1 ms. Windows 11 ignores timeBeginPeriod in a process without a visible window, which then sleeps 15.6 ms.
using System.Runtime.InteropServices;

static class Timer1Ms
{
    [StructLayout(LayoutKind.Sequential)] struct Throttling { public uint Version, ControlMask, StateMask; }
    const int ProcessPowerThrottling = 4; const uint IgnoreTimerResolution = 4;

    [DllImport("winmm.dll")] static extern uint timeBeginPeriod(uint ms);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool SetProcessInformation(IntPtr process, int kind, ref Throttling value, int size);

    public static void Start()
    {
        timeBeginPeriod(1);
        // Control without state: never ignore the resolution asked for.
        var t = new Throttling { Version = 1, ControlMask = IgnoreTimerResolution, StateMask = 0 };
        SetProcessInformation(System.Diagnostics.Process.GetCurrentProcess().Handle, ProcessPowerThrottling, ref t, Marshal.SizeOf<Throttling>());
    }
}
