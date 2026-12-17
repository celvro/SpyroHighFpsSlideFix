// Whether the pad may be pressed: only with a Spyro window in front. Windows hands a virtual pad to every app, and the one in
// front acts on it (Windows Terminal opens a tab on A). No Windows calls and C# 5 only: tools/tests/props compiles this file.
using System;

public sealed class FocusGuard
{
    public const double RetryEvery = 0.5; // seconds between attempts to bring the game back
    readonly Func<bool> _inFront; readonly Action _bring;
    double _nextBring = double.NegativeInfinity, _heldSince = -1, _held;
    bool _armed;
    public int Holds; // times a press was held back

    public FocusGuard(Func<bool> inFront, Action bring) { _inFront = inFront; _bring = bring; }

    // Keep the game in front from here on.
    public void Arm() { _armed = true; _nextBring = double.NegativeInfinity; }

    public double HeldFor(double now) { return _held + (_heldSince < 0 ? 0 : now - _heldSince); }

    // pressed: the pad is wanted off centre. False: send a centred pad instead.
    public bool Step(bool pressed, double now)
    {
        bool front = _inFront();
        if (pressed) _armed = true;
        if (!front && _armed && now >= _nextBring) { _nextBring = now + RetryEvery; _bring(); front = _inFront(); }
        bool hold = pressed && !front;
        if (hold && _heldSince < 0) { _heldSince = now; Holds++; }
        if (!hold && _heldSince >= 0) { _held += now - _heldSince; _heldSince = -1; }
        return front;
    }
}
