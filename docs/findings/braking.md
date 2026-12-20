# Braking from full speed slides further at high FPS (every walking character)

Found 2026-12-14 testing Sheila (`char-sheila.md`), then measured on Spyro in game: a stop from full walk speed (all keys released) slides about 60% further at 320 FPS than at 30.

## Cause

UE 4.19's `ApplyVelocityBraking` brakes in sub-steps of at most 1/33 s: v += (−friction·v − deceleration·v̂)·step. At 30 FPS a frame is two 1/60 s steps, each multiplying speed by 1 − friction/60 = 0.733 (friction is GroundFriction 8 × BrakingFrictionFactor 2 = 16, the defaults). At 320 the step is 1/320 and the decay is nearly continuous, which loses speed more slowly over the same time. The rounding far from the origin plays no part: the same happens at the origin.

The engine model (`lib/movement.lua`, run offline) gives the measured stops exactly:

| from (decel) | 30 | 60 | 144 | 320 FPS |
|---|---|---|---|---|
| 315 (150), Sheila | 10.28 | 12.55 | 15.32 | 16.47 |
| 268.5 (100), Spyro | 8.93 | 10.88 | 13.32 | 14.27 |

`fixes/walking.lua` predicted braking with that formula at the frame's own dt, so it kept the high-framerate slide (it only removed the float32 rounding). `sliding-walking.md`'s "braking agrees to about a unit" was measured on slower stops.

## Measurement

`tools/tests/game/stop_distance.ps1` (probe `tools/stoptest.lua`): Spyro starts from the same standstill in Stone Hill (LS102), holds a real W for 0.8 s and releases it, 3 stops per cap. The braking distance is measured from the last frame at top speed to standing still, so the 3 frames of input latency (0.1 s at 30, 0.009 s at 320) are left out. Shipped mod on, vsync off, exclusive in the main game, probe `mode replay actors=off`. Stop 2 runs downhill to 360 at both caps.

| run | cap | FPS reached | stops 1 / 2 / 3 (units) |
|---|---|---|---|
| `20261214_042442_755` main | 30 | 30.0 | 8.94 / 12.50 / 8.94 |
| (shipped mod, no fix) | 320 | 317–318 | 14.28 / 19.50 / 14.22 |
| `20261214_051618_889` fix off | 320 | 316–319 | 14.28 / 19.40 / 14.22 |
| `20261214_051617_772` fix on | 30 | 30.0 | 8.94 / 12.50 / 8.94 |
| | 320 | 314–318 | 8.97 / 12.34 / 8.97 |

## Fix

`FIX_BRAKING` in `fixes/walking.lua` (its own switch; `FIX_WALKING_ACCELERATION` is unchanged). Above 30 FPS, while walking with no input (not path following, no wall hit this frame), the velocity follows 30 FPS frames. Each 1/30 s step's velocity is the engine's braking over 1/30 s from the last. The velocity written back is the one the engine's own one-frame braking turns into that step's value (`movement.unbrake`). The frame braking starts in, and each frame that crosses a step's end, moves partly at the wrong step's speed, so the next step is shortened by that extra distance. A collision (the engine's velocity off by more than rounding) or new input hands back to the engine.

`lua tools\tests\braking30_test.lua` runs the real `walking.lua` against the engine model at 60, 144, 240, 320 and 500 FPS, at the origin and 300,000 out: every stop is within 0.15 units of 30 FPS (limit 0.3). The model only runs on frames the engine brakes in one step (1/33 s or shorter): `unbrake` inverts a single step. At 31–32 FPS the engine's own stop is 0.15–0.25 from 30 FPS and is left alone; at 33–34 FPS the fix lands 0.4–0.56 from it, against 1.3–1.5 short without it (the test only asks for nearer than the engine there).

## Regression

`braking-30fps` in `tools/regressions.json`: the walking take `LS102_20261116_223337`'s first stop from full speed (2.6 s), check `spyroStops` (new: each stop's braking distance against the suite's 30 FPS run, paired in order). Re-analysed from the 2026-12-14 runs: fix on 8.98 against 8.93 (0.05), fix off 14.14 (5.21, FAIL; limit 1).

`sheila-braking` (2026-12-14): the same fix on a Spyro 3 sub-character by real keys, `char_sheila.ps1 -Only walk -Passes 3 -Regression` in LS306, check `stopDist` from her last frame at 315 (counting from the script's release time instead added ~20 units at 30 FPS, where the key reaches the game a frame or two later). Through the suite at 318–319 FPS: fix on 10.34 against 10.28 at 30, fix off 16.50 (+6.22, FAIL; limit 1.5).

Live through the coordinator (2026-12-14, exclusive, main game): `20261214_061644_474` fix on, `braking-30fps` PASS (8.90 against 8.93, 0.03) and `braking` PASS (11.3); `20261214_061644_884` fix off (`braking-fixoff`, the branch with the switch false), `braking-30fps` FAIL (14.25 against 8.93, 5.32).

## Clips

The walking take `LS102_20261116_223337` (854x480, contact sheet beside each), in `build\gametest\done\`:

- 30 FPS: `20261214_061656_853_happy-dijkstra-9e08a4\LS102_20261116_223337_cap30.mp4`
- 320, fix on: `20261214_061657_593_happy-dijkstra-9e08a4\LS102_20261116_223337_cap320.mp4`
- 320, fix off: `20261214_061658_415_braking-fixoff\LS102_20261116_223337_cap320.mp4`

The difference is about 5 units at the stop at 2.6 s, a few pixels at this size: the regression check is the proof, the clips show nothing else changed.

## The sheila-braking entry walks 0.9 s (2026-12-19)

From 2026-12-14 18:39 on, every run of `char_sheila.ps1 -Only walk` slowed Sheila from 315 to ~120 at about 1.05 s with W
still held, at 30 and 320 alike: about 250 units out from her start spot she walks into something (the first run, at
12:34 that day, had a clear path). At 320 she reaches full speed sooner and hits it before 1.0 s, so the measure (her
last full-speed frame after 1.0 s) found no stop and wrote no REGRESSION line. The walk now lets go at 0.9 s and the
stop is counted from her last full-speed frame after 0.6 s; she is at 315 from ~0.8 s at both caps.
