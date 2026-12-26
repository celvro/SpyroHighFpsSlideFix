# Sgt. Byrd (Spyro 3): basic abilities at 30 vs 320 FPS

Status (2026-12-14): **one difference found and fixed** (`FIX_BYRD_JUMP_RAMP`): the flappy-jump climb speed rises by a fixed step per
frame, so a tap jump went ~25% higher at high FPS; with the fix every jump is within 1% of 30 FPS at 120 and
292-295 FPS, and it fails by +25% with the fix off (regression entry `byrd-jump`, clips below). Everything else
measured matches 30 FPS. The ability survey's 320 side is one clean run at 293 FPS (exclusive, vsync off); its
heading-dependent walk and flight distances are provisional until a 320 run starts facing the home heading ("Open").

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
key and mouse messages to the game's window through `lib/realkeys.lua` (WM_KEYDOWN/UP,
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

Two more native details showed up once the fix ran (per-frame CSVs of `char_byrd_jump.ps1`):
- **Coast frame.** Above 30 FPS the frame after the last thrust keeps its speed (105.22 twice at 120, 105.84 twice
  at 293) before gravity starts; at 30 FPS gravity starts on that frame. Worth ~vz x dt on a tap: +2.1% at 120.
- **Skipped thrust frames.** At ~300 FPS the ability now and then applies no thrust on a held frame (115.161
  twice, the third frame of a climb at 298 FPS).

## The fix (`FIX_BYRD_JUMP_RAMP`, `fixes/byrdjump.lua`)

Above 30 FPS only, after each frame's tick, on `BP_CPS3341_SgtByrd_C` only:
- from the launch (Walking -> Falling at vz >= 90) the climb speed may not exceed the 30 FPS profile: 120 - 743.4 t
  for the first 1/30 s (the launch frame's loss spread over the frame it takes at 30 FPS), then 95.218 + 150 t up
  to 120; it ends when the speed drops (Space let go) or the profile reaches 120;
- a later climb (a re-press in the air) that rises by the step of 5 is limited to 150 per second;
- a climb frame that neither rises nor falls gets the climb's gravity (238.9/s), as 30 FPS has it, but does not
  end the climb (it may be a skipped thrust frame; the next frame tells);
- where it lowers the speed it takes back the height that frame gained above it (a swept `K2_SetActorLocation`),
  so the path matches 30 FPS and not only the speed.

Offline check: `lua tools\tests\byrdjump_test.lua`, a per-frame model of the native ability (launch frame at the mean
of 120 and its end speed, thrust frames at their new speed, gravity frames at the mean, the coast frame above 30
FPS, every 9th thrust frame skipped at 320). It reproduces the game unfixed (33.60 at 30, 42.13 at 320) and puts
every fixed case within 2% of 30 FPS (0.1 s tap -0.5%/-0.6%, 0.2 s tap +1.2%/-1.8%, 1 s hold +0.4%/-0.0% at
120/320).

In game (`tools/tests/game/char_byrd_jump.ps1`: two 0.1 s Space taps and a 1 s hold, real keys, probe in
`mode replay actors=off` above 60; exclusive, vsync off, shadows off). The fix-on rows are regression run
`20261214_070542_090` (`build\regressions\20261214_073628.txt`, ran in copy b); the fix-off rows and a second fix-on run are from the clip requests:

| Jump | 30 FPS | 120 off | 320 cap off (306 FPS) | 120 on | 320 cap on (292 FPS) | 320 cap on, clip run (295 FPS) |
|---|---|---|---|---|---|---|
| tap 1 | 33.60 | 42.10 (+25.3%) | 42.30 (+25.9%) | 33.41 (-0.5%) | 33.42 (-0.5%) | 33.25 (-1.0%) |
| tap 2 | 33.60 | 42.10 (+25.3%) | 42.10 (+25.3%) | 33.41 (-0.5%) | 33.55 (-0.2%) | 33.61 (+0.0%) |
| hold 1 s | 148.09 | 150.13 (+1.4%) | 150.36 (+1.5%) | 147.72 (-0.2%) | 147.82 (-0.2%) | 147.06 (-0.7%) |

Fix off: `20261214_074107_933` (`-Expect off`, ran alone in main). Clip run: `20261214_073727_967` (alone in main).


The first climb frame still differs (113.6 at 120, 117.3 at 292 against 95.2): that is the launch frame's loss
spread over its 1/30 s, by design.

Framerate reached at cap 320 against LS315's ~319 ceiling, measured with `tools/tests/game/char_byrd_fps.ps1`
(`20261214_075557_780`, alone in main, `mode replay actors=off`, vsync off, Byrd at his home spot; probe game
frames, PresentMon agrees within 2% except the jump case at 305):

| Byrd at home | FPS |
|---|---|
| standing, uncapped | 323.7 |
| standing, cap 320 | 316.1 |
| `byrd-run` with no keys (CSV row and key reads every frame), cap 320 | 311.3 |
| `byrd-run` jump schedule, cap 320 | 305–314 |

So in main a jump run lands at 305–316: the cap itself takes ~4–8 FPS off this level (`t.MaxFPS` paces a little
under its value), the run's per-frame logging ~5 more, the jumps a few more. The fix-off run (306, main) is that.
The other two were lower because of where they ran: the suite run (292) in copy b at low graphics with the other
games frozen, and the clip request's measuring run (295) in main with OBS open for the clip that followed (its
recorded run reached 286). None of this hides anything that only shows near 320: the unfixed tap is the same +25%
at 120 and at 306.

Regression entry `byrd-jump` (`tools/regressions.json`), a script entry (Agent 9's format, `docs/regressions.md`):
`char_byrd_jump.ps1 -Regression` at 30, 120 and 320, each rise within 2% of 30 FPS.

Clips (`char_byrd_jump.ps1 -Video`, which the coordinator runs alone in main; 854x480, contact sheet beside each):
`build\gametest\done\20261214_073727_967_cool-clarke-2d13d3\byrd_jump_cap{30,320}_fixon.mp4` and
`build\gametest\done\20261214_074107_933_cool-clarke-2d13d3\byrd_jump_cap{30,320}_fixoff.mp4` (build/ is not
committed; rerun the same request to regenerate).

## Launch bound (review 2026-12-14)

Any Walking -> Falling frame at 90 up or faster was taken for the flappy launch and held to the launch profile, so a
harder launch (a jump pad, a knockback) would be cut to about 117 above 30 FPS. The flappy launch is always 95-120, so
the start now also needs vz <= 120 (+0.05). `tools/tests/byrdjump_test.lua` launches him at 400: the old code cut it to
113.8 (120 FPS) and 117.7 (320), the new one leaves it.

## Open

- **A jump press while falling gives a scattered climb speed at high FPS** (mirror play, LS315, 2026-12-25, one live pair,
  jump ramp fix on). At 30 FPS the first climb speed follows the fall speed exactly: 0.5 v + 97.7, 51 of 52 presses within a
  unit. At ~260 FPS the same presses scatter around that by 23.5 units/s (58 presses, -138 to +56). At 497.8 s a press at -175 gave
  66 instead of 10: the 30 FPS Byrd touched the ground, the copy did not and stayed 20 to 30 units higher. The cause is not
  known, and whether the mod's own fix takes part is not either: measure presses in a fall with it on and off, at two caps.

- A clean 320 run with the start heading held, for the heading-dependent distances: stop forcing the actor yaw
  every frame (teleport once, turn the camera and control rotation only).
- Until then the walk and flight distances that depend on the heading (table above) are provisional.
