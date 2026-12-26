// Commands driving a virtual Xbox 360 pad (ViGEmBus), from the named pipe in the second argument, or stdin without one.
// It writes "ok <serial>" or "error <text>" to the ready file (first argument).
//   p <lx> <ly> <rx> <ry> <lt> <rt> <buttons>   sticks -1..1, triggers 0..1, buttons as XInput wButtons bits
//   f   bring a Spyro window to the front and keep one there      q   quit (also on end of input)
// The pad is centred while any other window is in front (FocusGuard.cs). "<ready file>.held" then says "<times> <seconds>".
// Other modes: "PadPipe std" (StandardPad.cs), "PadPipe selftest", "PadPipe sleeptest" (Timer.cs).
using Nefarius.ViGEm.Client;
using Nefarius.ViGEm.Client.Targets;
using Nefarius.ViGEm.Client.Targets.Xbox360;
using System.Globalization;
using System.IO.Pipes;

if (args.Length > 0 && args[0] == "selftest") return FilterTest.Run();
if (args.Length > 2 && args[0] == "sleeptest") return Timer1Ms.Test(args[1], int.Parse(args[2]), args.Contains("slow"));
Timer1Ms.Start();
var std = args.Length > 0 && args[0] == "std";
if (!std) Focus.MinimizeConsole();
if (!std && EventWaitHandle.TryOpenExisting(StandardPad.QuitEvent, out var running)) { running.Set(); running.Dispose(); Thread.Sleep(300); }
var ready = std ? null : args.Length > 0 ? args[0] : null;
NamedPipeServerStream? server = null;
void Ready(string text) { if (ready != null) File.WriteAllText(ready, text); }

ViGEmClient client;
IXbox360Controller pad;
try
{
    // The buffer keeps a write from waiting for this side to read: it would hold up the game's frame.
    if (!std && args.Length > 1) server = new NamedPipeServerStream(args[1], PipeDirection.InOut, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous, 4096, 4096);
    client = new ViGEmClient();
    pad = client.CreateXbox360Controller();
    pad.AutoSubmitReport = false;
    pad.Connect();
}
catch (Exception e)
{
    Ready("error " + e.GetType().Name + ": " + e.Message);
    Console.Error.WriteLine(e);
    return 1;
}
// Windows needs a moment to enumerate the pad before the game is told it is there.
Thread.Sleep(500);
Ready("ok xbox360 index " + pad.UserIndex);

var buttons = new (int bit, Xbox360Button button)[]
{
    (0x0001, Xbox360Button.Up), (0x0002, Xbox360Button.Down), (0x0004, Xbox360Button.Left), (0x0008, Xbox360Button.Right),
    (0x0010, Xbox360Button.Start), (0x0020, Xbox360Button.Back), (0x0040, Xbox360Button.LeftThumb), (0x0080, Xbox360Button.RightThumb),
    (0x0100, Xbox360Button.LeftShoulder), (0x0200, Xbox360Button.RightShoulder), (0x0400, Xbox360Button.Guide),
    (0x1000, Xbox360Button.A), (0x2000, Xbox360Button.B), (0x4000, Xbox360Button.X), (0x8000, Xbox360Button.Y),
};
static short Stick(double v) => (short)Math.Round(Math.Clamp(v, -1, 1) * (v < 0 ? 32768 : 32767));
static byte Trigger(double v) => (byte)Math.Round(Math.Clamp(v, 0, 1) * 255);

// A helper scheduled late makes the game read a row one frame late.
try { System.Diagnostics.Process.GetCurrentProcess().PriorityClass = System.Diagnostics.ProcessPriorityClass.High; } catch { }
System.Threading.Thread.CurrentThread.Priority = System.Threading.ThreadPriority.Highest;
void Submit(Pad p)
{
    pad.SetAxisValue(Xbox360Axis.LeftThumbX, Stick(p.LX));
    pad.SetAxisValue(Xbox360Axis.LeftThumbY, Stick(p.LY));
    pad.SetAxisValue(Xbox360Axis.RightThumbX, Stick(p.RX));
    pad.SetAxisValue(Xbox360Axis.RightThumbY, Stick(p.RY));
    pad.SetSliderValue(Xbox360Slider.LeftTrigger, Trigger(p.LT));
    pad.SetSliderValue(Xbox360Slider.RightTrigger, Trigger(p.RT));
    foreach (var (bit, button) in buttons) pad.SetButtonState(button, (p.Buttons & bit) != 0);
    pad.SubmitReport();
}
var gate = new object();
var clock = System.Diagnostics.Stopwatch.StartNew();
var guard = new FocusGuard(Focus.InFront, Focus.Game);
var heldFile = ready == null ? null : ready + ".held";
if (heldFile != null) File.Delete(heldFile);
Pad wanted = new(), sent = new();
int holds = 0; bool quitting = false, holding = false;
void Step()
{
    lock (gate)
    {
        if (quitting) return;
        double now = clock.Elapsed.TotalSeconds;
        bool pressed = !wanted.Equals(new Pad()), pass = guard.Step(pressed, now);
        var next = pass ? wanted : new Pad();
        if (!next.Equals(sent)) { Submit(next); sent = next; }
        bool hold = pressed && !pass;
        if (heldFile != null && (guard.Holds != holds || hold != holding))
            try { File.WriteAllText(heldFile, string.Create(CultureInfo.InvariantCulture, $"{guard.Holds} {guard.HeldFor(now):0.00}")); } catch (IOException) { }
        holds = guard.Holds; holding = hold;
    }
}
if (!std) new Thread(() => { while (!quitting) { Step(); Thread.Sleep(2); } }) { IsBackground = true, Priority = ThreadPriority.Highest }.Start();
try
{
    if (std) Console.WriteLine(pad.UserIndex == 0 ? "virtual pad is pad 1" : $"WARNING: virtual pad is pad {pad.UserIndex + 1}; the game only listens to pad 1 (is another virtual pad running?)");
    if (std) return StandardPad.Run(args, Submit);
    if (server != null && !server.WaitForConnectionAsync().Wait(20000)) return 1;
    var input = server == null ? Console.In : new StreamReader(server);
    string? line;
    while ((line = input.ReadLine()) != null)
    {
        var f = line.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        if (f.Length == 0) continue;
        if (f[0] == "q") break;
        if (f[0] == "f") { lock (gate) guard.Arm(); Step(); continue; }
        if (f[0] != "p" || f.Length < 8) continue;
        double D(int i) => double.Parse(f[i], CultureInfo.InvariantCulture);
        var read = new Pad { LX = D(1), LY = D(2), RX = D(3), RY = D(4), LT = D(5), RT = D(6), Buttons = int.Parse(f[7], CultureInfo.InvariantCulture) };
        lock (gate) wanted = read;
        Step();
    }
}
finally
{
    lock (gate) quitting = true;
    pad.ResetReport();
    pad.SubmitReport();
    pad.Disconnect();
    client.Dispose();
    server?.Dispose(); // last: the game waits for it, then reads the held file
}
return 0;

static class Focus
{
    delegate bool EachWindow(IntPtr h, IntPtr l);
    [System.Runtime.InteropServices.DllImport("user32.dll")] static extern bool EnumWindows(EachWindow each, IntPtr l);
    [System.Runtime.InteropServices.DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [System.Runtime.InteropServices.DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [System.Runtime.InteropServices.DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [System.Runtime.InteropServices.DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [System.Runtime.InteropServices.DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
    [System.Runtime.InteropServices.DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);

    [System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
    static extern int GetClassNameW(IntPtr h, char[] text, int max);
    [System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
    static extern int GetWindowTextW(IntPtr h, char[] text, int max);

    const string Class = "UnrealWindow", Title = "Spyro Reignited Trilogy";

    // The game's title ends in spaces, so an exact title search misses it.
    static bool IsGame(IntPtr h)
    {
        if (h == IntPtr.Zero) return false;
        var text = new char[64];
        if (new string(text, 0, GetClassNameW(h, text, 64)) != Class) return false;
        return new string(text, 0, GetWindowTextW(h, text, 64)).StartsWith(Title, StringComparison.Ordinal);
    }

    [System.Runtime.InteropServices.DllImport("kernel32.dll")] static extern IntPtr GetConsoleWindow();
    // Started by hand it has a terminal; from KeyPipe.ps1 it has none.
    public static void MinimizeConsole() { var h = GetConsoleWindow(); if (h != IntPtr.Zero) ShowWindow(h, 7); }

    // Any copy of the game will do: each one listens to its own pad.
    public static bool InFront() => IsGame(GetForegroundWindow());

    // Windows only lets the last input source hand focus over: an Alt key event from here makes this process it.
    public static void Game()
    {
        if (InFront()) return;
        var h = IntPtr.Zero;
        EnumWindows((w, _) => { if (!IsWindowVisible(w) || !IsGame(w)) return true; h = w; return IsIconic(w); /* a minimized one may be frozen: last choice */ }, IntPtr.Zero);
        if (h == IntPtr.Zero) return;
        keybd_event(0x12, 0, 0, UIntPtr.Zero);
        keybd_event(0x12, 0, 2, UIntPtr.Zero);
        if (IsIconic(h)) ShowWindow(h, 9);
        SetForegroundWindow(h);
    }
}