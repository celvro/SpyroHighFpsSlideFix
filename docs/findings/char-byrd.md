# Sgt. Byrd (Spyro 3): basic abilities at 30 vs 320 FPS

Status (2026-12-14): **one difference found, not fixed**: the flappy-jump climb speed rises by a fixed step per
frame, so a tap jump goes ~25% higher at high FPS. Everything else measured matches 30 FPS. The 320 side is one
clean run at 293 FPS (exclusive, vsync off); the heading-dependent walk and flight distances still need a 320 run
that starts facing the home heading (see "Open").

## Method

`tools/tests/game/char_byrd.ps1`, queued `-Exclusive -Level LS315` (Sgt. Byrd's Base: Byrd is the pawn on load,
open ground ahead of the start). It loads `tools/tests/game/char_byrd.lua` into the probe with `eval dofile(...)`,
which registers two commands:

- `byrd-home` stores Byrd's start (location, yaw, control rotation) and prints his CMC values.
- `byrd-run [tag=x] [len=s]` puts him back on the start, waits until he stands still, then plays a fixed 29 s key
  schedule by game time and writes one CSV row per frame (position from the start, velocity, mode, control
  rotation, the scheduled keys, the keys the game itself saw via `PlayerController:IsInputKeyDown`) plus a rocket
  CSV.

Schedule: stand 1 s, W 2 s (walk from rest), stop, D 1.5 s (walk right), one Space tap (0.1 s), sink, Space held
3 s (climb), W+Space 3 s (fly forward), D+Space 1.5 s (air turn), let go 2.5 s (descent), one tap and a 2 s hold
of each fire button (LMB = FaceR, LShift = FaceL), then 2.5 s for the rockets. `char_byrd_compare.ps1` turns the
CSVs into the table below.

**SP3 sub-characters read the native axis mappings, not the Blueprint input component.** `lib/input.lua` drives
`CharacterInputComponent_Spyro_C`, which moved nothing for Byrd (test `20261213_201448_183`). The test posts real
key and mouse messages to the game's window through `tools/tests/game/char_keys.ps1` (WM_KEYDOWN/UP,
WM_LBUTTONDOWN/UP; `DefaultInput.ini`: `SP3_Char_JoyL_X` A/D, `JoyL_Y` W/S, `FaceD` Space, `FaceL`
LShift/RMB, `FaceR` LMB). The game sees a posted key 2 frames after it is sent at 30 FPS (0.067 s).

Harness traps found on the way (fixed in the scripts):
- A one-time talk trigger ~100 units ahead of the start: the first walk forward stops in a path-following walk-in
  and Byrd stands frozen for the rest of the run. A 4 s warm-up walk spends it, then `settle` closes the text box.
- Placing with `K2_TeleportTo` + `SetControlRotation` left a 320 run facing where the previous run ended (the
  follow camera feeds the control rotation back); placing now turns `FollowCamera` too.
- Forcing the actor yaw every frame while placing makes it flip by up to 168 deg at 320 and never settle
  (test `20261214_042115_257`). Not yet resolved.

## Results

Runs: 30 FPS from three exclusive tests (`20261214_003550_068`, `_021344_439`, `_042115_257`), identical to within
0.1 units; 320 FPS from `20261214_003550_068`, which **reached 293.2 FPS** (LS315's own ceiling is ~318.5
standing; probe in `mode replay actors=off`). CSVs: `build\charbyrd\20261214_021003\`.

| Ability | 30 FPS | 320 cap (293 FPS) | Verdict |
|---|---|---|---|
| Walk top speed | 221.5 | 221.5 | match (MaxWalkSpeed 221.5) |
| Walk time to 90% top | 0.267 s | 0.209 s | match (8 frames at 30; MaxAcceleration 1000) |
| Walk right turn, 1.5 s | 176 deg | 183 deg | match within a frame of RotationRate 750 |
| Tap jump: first climb speed | 95.2 | 117.2 | **differs** |
| Tap jump: peak rise | 33.6 | 42.1 | **+25%** |
| Tap jump: time of peak | 0.600 s | 0.613 s | match |
| Hold Space 3 s: max climb speed | 120 | 120 | match (m_maxAirVelocity) |
| Hold Space 3 s: height gained | 346 | 359 | +3.7% (the same ramp) |
| Fly forward: top speed | 332.25 | 332.25 | match |
| Fly forward: time to 90% top | 0.367 s | 0.308 s | within frame quantization |
| Air turn with D | 0 deg | 0 deg | D does not turn him in the air at either cap |
| Let go: fastest descent | -542 | -562 | +3.6%, not yet explained |
| Rockets per fire tap / 2 s hold (LMB) | 1 / 1 | 1 / 1 | match; holding does not autofire |
| FaceL (LShift) | no rocket | no rocket | match |
| Rocket speed, first 0.25 s | 179–181 | 179 | match (InitialSpeed 200) |
| Rocket life | 0.25 s | 0.27 s | match |

Not comparable yet (the 320 run started at yaw 86.6 instead of -105 and walked into a wall): walk distance and
slide after release, flight and air-turn distances, horizontal drift while descending.

## The jump climb ramp

Space held from rest, per frame (`cap30_main.csv` / `cap320_main.csv`, t from 10.0 s):

- 30 FPS: vz 95.2, 100.2, 105.2, 110.2, 115.2, then 120. The first frame is 120 minus one frame of gravity
  (0.75 x 980 x 1/30 = 24.5), then **+5 per frame**.
- 293 FPS: vz 117.2 (120 minus one 1/293 s frame of gravity), then 120 on the next frame.

The step of 5 matches the third value of the FlappyJump ability's `m_thrustParams` (-1, 1, 5): it looks like a
per-tick increment rather than a per-second rate, so the climb reaches its cap in 5 frames at any framerate,
0.167 s at 30 and 0.017 s at 293. A short tap (the game saw Space for 0.1 s = 3 frames at 30) climbs less at
30, so the tap jump peaks 25% higher at high FPS. A long hold differs only by the ramp's first 0.17 s (+3.7%).

The ability is native (`SP3_CharacterComponent` / FlappyJump), so a fix would correct the CMC's vertical velocity
after the ability's tick: cap the per-frame gain to 5 x 30 x dt while the climb is below m_maxAirVelocity. Not
started.

## Open

- A clean 320 run with the start heading held, for the heading-dependent distances: stop forcing the actor yaw
  every frame (teleport once, turn the camera and control rotation only).
- The jump fix above, with a regression entry and a clip (CLAUDE.md fix recipe step 8).
- The 293 vs ~318 FPS gap of the 320 run (CLAUDE.md: a 320 run below 320 is top priority);
  `tools/tests/game/fps_ceiling.ps1` not yet run on LS315 with Byrd.
