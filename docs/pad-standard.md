# Standard pad input (the same moves from a person and from a script)

Nobody pushes a stick exactly straight or holds a button for exactly 0.1 s, so the rounding is done on the way to
the game: `PadPipe std` reads the DualSense (USB HID), rounds it (`tools/PadPipe/StandardFilter.cs`) and drives a
virtual Xbox pad. The player sees and plays the rounded input, and the recording holds only that.

## Use

1. `tools\Restart-Game.ps1`. Started that way the game does not load Steam's overlay (`gameoverlayrenderer64.dll`,
   which feeds it the DualSense), so it only gets the filter's pad. Started from the Steam library, turn Steam Input
   off for the game, or both pads drive it.
2. `tools\Start-StandardPad.ps1 -Record`, play, Ctrl+C. It prints the session id, how many frames were off the
   standard (should be 0) and how many camera stops it rounded. Without `-Record`: the filter only.
3. `pad-replay <id>` as usual (`docs/pad-replay.md`). It shuts a running filter down first.

**The board's buttons and `tools\Record-RegressionTakes.ps1` do this by themselves** (`tools\PadFilter.ps1`): standard
input for the whole of a recording session; in a play session the pad is untouched until something records
(`--standard-while`, a file the probe keeps while it records). Until 2026-12-23 only step 2 turned the filter on, so
no Home take before that went through it: in the LS204 takes of that day 23-47% of the stick frames were an exact direction.

The pad's **mute button** switches standard (high beep) / raw (low beep). Raw is for what needs an analog stick:
aiming, flying, slow walking. Raw frames count as off the standard.

## The standard

| Input | What the game gets |
|---|---|
| Left stick | off, or one of 8 directions at full tilt, axes exactly -1, 0, 1 (a keyboard's input). On above 50% tilt, off below 35%; a direction holds until 5 deg past its sector's edge |
| Right stick | each axis off, half or full. On from 50% tilt, off below 35%, full from 90%. The middle value of the last 36 ms counts, so a push is ~18 ms late |
| Both sticks | a push goes out at once, then each value lasts a whole number of 1/30 s, so a 30 FPS game and a fast one see the same length |
| Triggers | off or full |
| Buttons, triggers | held 0.1 s at least, then to a whole 1/30 s; 2/30 s between two presses of one button (a second press inside that is kept) |
| Camera | standing with both sticks let go and the camera at rest for 0.25 s (it coasts ~1 s after the stick), yaw eased to the nearest 5 deg. Only while recording with `std=1`; done by the probe (`updateStandard` in `padtake.lua`) |

Eight exact directions because the game picks a slow start's direction from the signs of the stick axes
(`docs/findings/sliding-walking.md`): an X of -0.05 under a full Y aims 45 deg off until 201 u/s, for longer at
30 FPS than at 320. With an exact 0 there is nothing to snap.

**Those whole 1/30 s need a 1 ms timer.** Windows 11 ignores `timeBeginPeriod` in a process without a visible window,
so the filter, started hidden by a mirror session, woke 64 times a second and let go of the stick up to 15 ms late.
`tools/PadPipe/Timer.cs` tells Windows not to (`SetProcessInformation`, `PROCESS_POWER_THROTTLING_IGNORE_TIMER_RESOLUTION`).
Measured on the running filter (2026-12-25): 64 wakes/s before, 520 after. A short hidden run (`PadPipe sleeptest`) does not show
the slow timer, so the property checks the setting. What it did to short steps: `docs/findings/mirror-sync.md`.

A replay's virtual pad asks a running filter to quit, since two pads would both drive the game. During a recording (`recording.flag`)
the filter stays: on 2026-12-25 another session's pad test ended it in the middle of a mirror session.

Cost: a release reaches the game up to 1/30 s late, a push 25 ms late. What it hides: bugs that need a partly
tilted or off-axis stick, the turn snap among them. Those need raw takes.

## A worn stick (2026-12-25)

The camera pulled left while the player aimed right. The DualSense's own reports (250 a second, read past the filter): in 85 s of
moving the right stick its X jumped by 40 or more of 255 between two reports 208 times (225, 241, 199, 159, 126, 133, 187, 220), Y never
and X at rest never. So the sensor, although the stick was new, not the filter. The filter made each jump last 1/30 s. With the
middle value of 9 reports, a simulation on that log gives 144 changes of the camera stick instead of 330 and 6 short pushes instead of 61.
Raw mode still passes the jumps on.

## Measured (2026-12-15, flat sky room over LS102, vsync off)

Four moves with stops (run, run with a tap jump, run into a charge, diagonal run), played by three generated
"hands": stick up to 15 deg off, 70-100% tilt, tremor, jump taps of 40-170 ms. Where Spyro ended:

| | filtered | raw |
|---|---|---|
| farthest apart of the three hands, 30 FPS | 42 units | 336 |
| same, 320 (313-316 reached) | 34 | 152 |
| one hand, 30 against 320 | 11-25 | 28-436 |
| replay against its recording, 30 (3 runs) | 2-3 | 6-12 |
| replay of a 30 FPS recording at 320 (3 runs) | 5-6 | 14-16 |

The replay rows are one take of each kind, and the replay drives the recorded camera. Not tested yet: a person
playing through it, a real level, the sub-characters. Traces: `build\padsessions\std_20261215\`.
Offline checks: `build\PadPipe\PadPipe.exe selftest`.
