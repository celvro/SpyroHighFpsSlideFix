// Options of "PadPipe std", the player's DualSense (HID) through StandardFilter to a virtual Xbox pad (mute button: standard / raw):
//   --source <csv>   play rows t,lx,ly,rx,ry,lt,rt,buttons instead of the DualSense, then exit
//   --raw            start unfiltered
//   --standard-while <file>   filtered while the file exists, unfiltered otherwise; the mute button still switches
//   --invert-ry      negate the right stick's Y
using System.Globalization;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

static class StandardPad
{
    public const string QuitEvent = "SpyroStandardPad.quit"; // a replay's helper sets it: two pads would both drive the game

    [DllImport("hid.dll")] static extern void HidD_GetHidGuid(out Guid g);
    [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode)] static extern int CM_Get_Device_Interface_List_SizeW(out int len, ref Guid g, string? id, int flags);
    [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode)] static extern int CM_Get_Device_Interface_ListW(ref Guid g, string? id, char[] buf, int len, int flags);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern SafeFileHandle CreateFileW(string n, uint access, uint share, IntPtr sec, uint disp, uint flags, IntPtr t);

    // Another virtual pad asks this one to quit; a person who is recording keeps theirs.
    public static bool Ends(bool asked, bool recording) => asked && !recording;

    static FileStream? Open()
    {
        HidD_GetHidGuid(out var g);
        if (CM_Get_Device_Interface_List_SizeW(out int n, ref g, null, 0) != 0) return null;
        var buf = new char[n];
        if (CM_Get_Device_Interface_ListW(ref g, null, buf, n, 0) != 0) return null;
        foreach (var p in new string(buf).Split('\0', StringSplitOptions.RemoveEmptyEntries))
        {
            if (!p.Contains("vid_054c&pid_0ce6", StringComparison.OrdinalIgnoreCase)) continue;
            var h = CreateFileW(p, 0x80000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
            if (!h.IsInvalid) return new FileStream(h, FileAccess.Read, 1);
        }
        return null;
    }

    static readonly int[] Hat = { 1, 1 | 8, 8, 8 | 2, 2, 2 | 4, 4, 4 | 1 };
    // USB input report 0x01; returns false for anything else (Bluetooth uses other layouts)
    static bool Parse(byte[] r, int n, out Pad p, out bool mute)
    {
        p = new Pad(); mute = false;
        if (n < 11 || r[0] != 1) return false;
        static double S(byte b) => Math.Clamp((b - 128) / 127.0, -1, 1);
        p.LX = S(r[1]); p.LY = -S(r[2]); p.RX = S(r[3]); p.RY = -S(r[4]); p.LT = r[5] / 255.0; p.RT = r[6] / 255.0;
        int b = 0, hat = r[8] & 15;
        if (hat < 8) b |= Hat[hat];
        if ((r[8] & 0x10) != 0) b |= 0x4000; if ((r[8] & 0x20) != 0) b |= 0x1000; // square X, cross A
        if ((r[8] & 0x40) != 0) b |= 0x2000; if ((r[8] & 0x80) != 0) b |= 0x8000; // circle B, triangle Y
        if ((r[9] & 0x01) != 0) b |= 0x0100; if ((r[9] & 0x02) != 0) b |= 0x0200; // L1, R1
        if ((r[9] & 0x10) != 0) b |= 0x0020; if ((r[9] & 0x20) != 0) b |= 0x0010; // create Back, options Start
        if ((r[9] & 0x40) != 0) b |= 0x0040; if ((r[9] & 0x80) != 0) b |= 0x0080; // L3, R3
        p.Buttons = b; mute = (r[10] & 0x04) != 0;
        return true;
    }

    public static int Run(string[] args, Action<Pad> submit)
    {
        string? source = null; bool raw = args.Contains("--raw"), inv = args.Contains("--invert-ry");
        int si = Array.IndexOf(args, "--source"); if (si >= 0) source = args[si + 1];
        int wi = Array.IndexOf(args, "--standard-while"); string? flag = wi >= 0 ? args[wi + 1] : null; bool flagged = false; int look = 0;
        using var quit = new EventWaitHandle(false, EventResetMode.AutoReset, QuitEvent);
        quit.Reset();
        bool ctrlC = false; Console.CancelKeyPress += (_, e) => { e.Cancel = true; ctrlC = true; };
        var gate = new object(); Pad latest = default; bool toggled = false;
        List<double[]>? rows = null;
        if (source != null)
            rows = File.ReadLines(source).Where(l => l.Length > 0 && char.IsDigit(l[0]))
                .Select(l => l.Split(',').Select(x => double.Parse(x, CultureInfo.InvariantCulture)).ToArray()).ToList();
        else
            new Thread(() =>
            {
                bool wasMute = false, said = false; var buf = new byte[78];
                while (true)
                {
                    using var fs = Open();
                    if (fs == null) { if (!said) Console.WriteLine("no DualSense on USB; waiting for one"); said = true; Thread.Sleep(1000); continue; }
                    Console.WriteLine("DualSense connected"); said = false; bool understood = false;
                    try
                    {
                        while (true)
                        {
                            int n = fs.Read(buf, 0, buf.Length);
                            if (!Parse(buf, n, out var p, out var mute))
                            { if (!understood) { Console.WriteLine("this pad's reports are not the USB kind: use the cable"); understood = true; } continue; }
                            lock (gate) { latest = p; if (mute && !wasMute) toggled = true; }
                            wasMute = mute;
                        }
                    }
                    catch (IOException) { Console.WriteLine("DualSense disconnected"); lock (gate) latest = default; }
                }
            }) { IsBackground = true, Priority = ThreadPriority.Highest }.Start();

        Console.WriteLine($"{(raw ? "RAW" : "STANDARD")} input; the pad's mute button switches, Ctrl+C ends");
        if (source != null) Focus.Game();
        var filter = new StandardFilter(); var clock = System.Diagnostics.Stopwatch.StartNew();
        Pad sent = default; bool first = true; int ri = 0;
        while (!ctrlC && !Ends(quit.WaitOne(0), flagged))
        {
            double now = clock.Elapsed.TotalSeconds; Pad p; bool flip;
            if (rows != null)
            {
                while (ri + 1 < rows.Count && rows[ri + 1][0] <= now) ri++;
                var v = rows[ri]; p = new Pad { LX = v[1], LY = v[2], RX = v[3], RY = v[4], LT = v[5], RT = v[6], Buttons = (int)v[7] }; flip = false;
                if (now > rows[^1][0] + 0.2) break;
            }
            else lock (gate) { p = latest; flip = toggled; toggled = false; }
            if (flip)
            {
                raw = !raw; Console.WriteLine(raw ? "RAW input" : "STANDARD input");
                int hz = raw ? 400 : 1200; ThreadPool.QueueUserWorkItem(_ => Console.Beep(hz, 120));
            }
            if (flag != null && look++ % 50 == 0 && File.Exists(flag) != flagged)
            {
                flagged = !flagged; raw = !flagged; Console.WriteLine(raw ? "RAW input" : "STANDARD input");
            }
            var o = filter.Step(p, now); // also while raw, so a switch back starts from the pad's real state
            if (raw) o = p;
            if (inv) o.RY = -o.RY;
            if (first || !o.Equals(sent)) { submit(o); sent = o; first = false; }
            Thread.Sleep(1);
        }
        return 0;
    }
}
