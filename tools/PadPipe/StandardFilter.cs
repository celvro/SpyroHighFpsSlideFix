// Rounds a person's pad input to the standard set (docs/pad-standard.md). No pad and no clock here, so "PadPipe selftest" can check it.
// Left stick: off or one of 8 directions, each axis exactly -1, 0 or 1, because the game reads the signs of the axes.
struct Pad
{
    public double LX, LY, RX, RY, LT, RT; // sticks -1..1, up and right positive; triggers 0..1
    public int Buttons;                   // XInput wButtons bits
}

sealed class StandardFilter
{
    const double Frame = 1 / 30.0;
    public const double MinHold = 3 * Frame, MinGap = 2 * Frame;
    const double StickOn = 0.5, StickOff = 0.35;   // apart, so a thumb resting near one doesn't flicker
    const double StickSettle = 0.025; // s from crossing StickOn until the direction is read
    const double SectorSlack = 5;                  // deg past a sector's edge before the direction changes
    const double TriggerOn = 0.4, TriggerOff = 0.2;

    sealed class Press
    {
        bool _down; double _since = double.NegativeInfinity; bool _queued;
        public bool Step(bool want, double now)
        {
            double held = now - _since;
            if (_down)
            {
                if (!want) _released = true; else if (_released) _queued = true;
                double need = Math.Max(MinHold, Math.Ceiling((_releaseAt(want, now) - _since) / Frame - 1e-6) * Frame);
                if (_released && held >= need - 1e-9) { _down = false; _since = now; _released = false; _rel = null; }
            }
            else if ((want || _queued) && held >= MinGap) { _down = true; _since = now; _released = !want; _queued = false; _rel = null; }
            else if (want) _queued = true;
            return _down;
        }
        bool _released; double? _rel;
        double _releaseAt(bool want, double now) { if (_released && _rel == null) _rel = now; return _rel ?? now; }
    }

    readonly Press[] _buttons = Enumerable.Range(0, 16).Select(_ => new Press()).ToArray();
    readonly Press _lt = new(), _rt = new();
    bool _ltWant, _rtWant, _stick; double _stickSince; int _sector = -1; double _rx, _ry;

    static bool Latch(bool on, double v, double up, double down) => on ? v > down : v >= up;

    static double Level(double last, double v)
    {
        double a = Math.Abs(v), l = v * last > 0 ? Math.Abs(last) : 0;
        double lo = l > 0 ? 0.25 : 0.35, hi = l == 1 ? 0.8 : 0.9;
        return a < lo ? 0 : Math.Sign(v) * (a < hi ? 0.5 : 1);
    }

    public Pad Step(Pad p, double now)
    {
        var o = new Pad();
        double r = Math.Sqrt(p.LX * p.LX + p.LY * p.LY);
        bool on = Latch(_stick, r, StickOn, StickOff);
        if (on && !_stick) { _stickSince = now; _sector = -1; }
        _stick = on;
        if (on && (_sector >= 0 || now - _stickSince >= StickSettle))
        {
            double deg = Math.Atan2(p.LX, p.LY) * 180 / Math.PI; // 0 up, 90 right
            double off = _sector < 0 ? 360 : Math.Abs(Math.IEEERemainder(deg - _sector * 45, 360));
            if (off > 22.5 + SectorSlack) _sector = ((int)Math.Round(deg / 45) + 8) % 8;
            o.LX = _sector is 1 or 2 or 3 ? 1 : _sector is 5 or 6 or 7 ? -1 : 0;
            o.LY = _sector is 7 or 0 or 1 ? 1 : _sector is 3 or 4 or 5 ? -1 : 0;
        }
        o.RX = _rx = Level(_rx, p.RX);
        o.RY = _ry = Level(_ry, p.RY);
        o.LT = _lt.Step(_ltWant = Latch(_ltWant, p.LT, TriggerOn, TriggerOff), now) ? 1 : 0;
        o.RT = _rt.Step(_rtWant = Latch(_rtWant, p.RT, TriggerOn, TriggerOff), now) ? 1 : 0;
        for (int i = 0; i < 16; i++) if (_buttons[i].Step((p.Buttons & (1 << i)) != 0, now)) o.Buttons |= 1 << i;
        return o;
    }
}

static class FilterTest
{
    public static int Run()
    {
        int bad = 0;
        void Check(bool ok, string what) { Console.WriteLine((ok ? "ok    " : "FAIL  ") + what); if (!ok) bad++; }
        var rnd = new Random(1);
        int wrong = 0;
        for (int n = 0; n < 2000; n++)
        {
            int s = n % 8; double err = rnd.NextDouble() * 34 - 17, tilt = 0.65 + rnd.NextDouble() * 0.35;
            var f = new StandardFilter(); var seen = new HashSet<(double, double)>();
            for (int i = 0; i < 300; i++)
            {
                double a = (s * 45 + err + rnd.NextDouble() * 4 - 2) * Math.PI / 180, k = tilt * Math.Min(1, i / 15.0);
                var o = f.Step(new Pad { LX = Math.Sin(a) * k, LY = Math.Cos(a) * k }, i * 0.004);
                if (o.LX != 0 || o.LY != 0) seen.Add((o.LX, o.LY));
            }
            double w = s * Math.PI / 4;
            if (seen.Count != 1 || !seen.Contains((Math.Round(Math.Sin(w)), Math.Round(Math.Cos(w))))) wrong++;
        }
        Check(wrong == 0, $"2000 sloppy pushes give one clean direction each ({wrong} wrong)");
        double shortest = 9, worstStep = 0, latest = 0; int lost = 0;
        for (int n = 0; n < 2000; n++)
        {
            double len = 0.008 + rnd.NextDouble() * 0.5; var f = new StandardFilter(); double down = -1, up = -1;
            for (int i = 0; i < 1000; i++)
            {
                double t = i * 0.001; bool b = f.Step(new Pad { Buttons = t >= 0.1 && t < 0.1 + len ? 0x1000 : 0 }, t).Buttons != 0;
                if (b && down < 0) down = t; if (!b && down >= 0 && up < 0) up = t;
            }
            if (down < 0 || up < 0) { lost++; continue; }
            double h = up - down, st = h * 30; shortest = Math.Min(shortest, h);
            worstStep = Math.Max(worstStep, Math.Abs(st - Math.Round(st)) / 30); if (len > 0.1) latest = Math.Max(latest, h - len);
        }
        Check(lost == 0 && shortest >= 0.0995, $"shortest press out {shortest * 1000:0} ms, {lost} lost");
        Check(worstStep <= 0.0021, $"press lengths within {worstStep * 1000:0.0} ms of whole 1/30 s");
        Check(latest <= 0.036, $"a release comes at most {latest * 1000:0} ms late");
        var g = new StandardFilter(); int edges = 0; bool was = false;
        for (int i = 0; i < 1000; i++)
        {
            double t = i * 0.001; bool b = g.Step(new Pad { Buttons = t < 0.05 || (t >= 0.09 && t < 0.13) ? 0x1000 : 0 }, t).Buttons != 0;
            if (b && !was) edges++; was = b;
        }
        Check(edges == 2, $"a double tap inside 130 ms gives {edges} presses");
        var z = new StandardFilter(); bool quiet = true;
        for (int i = 0; i < 1000; i++) { var o = z.Step(new Pad { LX = rnd.NextDouble() * .3, RY = rnd.NextDouble() * .2, LT = .1 }, i * .004); quiet &= o.Equals(new Pad()); }
        Check(quiet, "stick drift and a resting finger give nothing");
        return bad == 0 ? 0 : 1;
    }
}
