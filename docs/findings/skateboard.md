# Skateboard (Spyro 3: Lizard skating LS302, Lost Fleet LS320)

Does Spyro's skateboard move at high FPS as at 30? **Riding matches. Wipeouts don't: they stop about 3.5 times sooner.**
`fixes/skateboard.lua` (`FIX_SKATEBOARD_CRASH`), written 2026-12-25: **between 350 and 50 units/s a wipeout is within 4% of 30 FPS at 45, 144 and
320 in the game, fix off it is not** ("Game test" below). Vsync on, a regression entry and a clip are still missing.

## Measurement (2026-12-25)

One mirror-play session in LS302 (`docs/mirror-play.md`): the player at 30 FPS, a copy at ~310 on the same pad, both pad
traces read offline. Skateboarding is `mode` 6 in the trace (custom movement mode 4). Four rides were compared, each from its
start until the two games part. Rides 2 and 4 start close to a sync's end, so their first second is less certain
(positions agreed to 10-13 units). The pad is read once a frame, so one frame at 30 is the noise floor.

| Phase | 30 FPS | ~310 FPS | Repeats | Verdict |
|---|---|---|---|---|
| Speed from rest, every 0.1 s from 0.2 s | 307, 334, 356, 373, 388, 399, 408, 416, 422 | 310, 336, 357, 374, 388, 400, 409, 416, 422 | 4 | same |
| Top speed | 448 | 448 | 4 | same |
| Turning | 150 deg/s | 150 deg/s | ~30 stick taps, within ~0.5 deg for equal holds | same |
| Air gravity | 570/s² | 570/s² | every jump | same |
| Half-pipe height | 370 | 378 | 1 | same: takeoff 653 and 686, from the earlier parting |
| Ramp jump, upward speed | 460, 447, 462 | 444, 448, 474 | 3 | same within timing |
| **Wipeout, speed kept** | 0.8778 a frame, ~3.9/s | 0.9575 a frame, ~13-14/s | 14 frames; ~270 frames in ~10 wipeouts | **3.5x faster loss** |
| **Wipeout, turning to the direction of travel** | 7.2% a frame, 2.25/s | 2.5% a frame, ~7.9/s | same frames | **3.5x faster** |

Landing speed is the fall projected on the slope hit (522 of 685 at 49.5 deg, 461 of 688 at 41 deg), so it differs only
with the spot landed on.

**Why the two games part while riding: press timing, not physics.** A tap held 0.167 s in one game and 0.136 s in the other
turned 25.1 and 20.4 deg, and that 4.6 deg stays. Gaps grow 5, 30, 60 units over 5-7 s, then an edge or a landing makes
them large: at one point the 30 FPS game clipped an edge (482 to 325) that the fast one, 45 units away, missed.

## Cause

Native, in `PhasmidCharacterMovementComponent` (addresses in the decrypted exe):

- `PhysCustom` (0x141EE4370) skates in `ceil(dt * 60)` equal substeps: three a frame at 30 FPS (a frame is a hair over
  33.33 ms; 2 of 16 wipeout frames had two), one above 60 FPS. So ~90 a second at 30 and ~310 at 310.
- The wipeout step (0x141EF1150) ends with `velocity *= 1 - clamp(CrashFriction, 0, 1)` (0x141EF13A9): no dt.
  `CrashFriction` is 0.0425 in `BP_CPS1999_Playable`'s `SkateTuning`: 0.9575 a substep, and 0.9575³ = 0.8778.
  Both are the measured factors.
- `AirLevelInterp` (0.025) is a raw interpolation share per substep too: facing during a wipeout (0x141EE51B0), levelling
  the board in the air (0x141EE56AF) and in the half-pipe (0x141EE5308). 1 - 0.975³ = 7.3% matches the measured turning.
  The levelling is measured in the game test below.
- `RollFriction` and `AirGlideFriction` are multiplied by dt * 30, accelerations and gravity by dt: right at any framerate.

On a wall the same friction caps the fall of a wiped-out Spyro at ~57/s at 310 FPS (measured) against ~212 at 30
(computed), so he hangs there. A wipeout ends at rest or after 2.23 s.

## What starts a wipeout

Read from the code, native again (state 5 of the skateboard, set by 0x141EEDDE0):

- **Landing** (0x141EF05D0): side speed across the board of `LandSideVelMax` (360) or more, or backwards out of the
  half-pipe. Neither counts while Spyro has the tag `DamageSystem.CannotTakeDamage` or `CannotTakeWorldDamage`. The board
  up to `LandAngMaxUp` (60 deg) off the ground still lands.
- **On the ground**: riding into a wall at 360 or more, or a move that is blocked completely (0x141EE6780).
- It ends after `CrashTimeMax` (2.233 s), or earlier, apparently by the stick or the jump button. Then he walks.

## Fix

Above 30 FPS, while skateboarding, both constants become the share for the frame's substeps that takes as much per second
as at 30 FPS: `1 - (1 - k)^(90 * dt / ceil(dt * 60))`. The game's own values go back when he stops skating, at 30 FPS,
without a pawn, and on an error. Property tests: `tools/tests/props/mod_skateboard_props.lua`.

**Friction in whole steps.** Far from the origin that share alone is not enough. A substep takes the speed from the rounded
move, so a loss under half a step of the float32 grid never happens: 300000 units out the grid is 0.031 units, and at 320 FPS
a wipeout stuck at 187.7 units/s, moving 19 or 38 steps every frame. In frames of one substep the fix now saves the friction up
until it is a whole step, and takes that off in one frame.

## Game test (2026-12-25)

`skateboard.ps1 -What crash` on the probe's sky floor in LS302, six wipeouts per cap, every one usable. Speed loss, slide
and time are between 350 and 50 units/s. Fix on `20261225_161324_693` (30, 45, 144, 320), fix off `20261225_161326_877`.

| | 30 FPS | 45, on | 144, on | 320, on | 320, off |
|---|---|---|---|---|---|
| Speed loss per second | 3.870 | 3.867 | 3.963 | 3.769 | 1.0 to 13.6, no two alike |
| Slide | 120.2 | 119.9 | 116.2 | 118.7 | 35 to 192 |
| Seconds | 0.503 | 0.503 | 0.491 | 0.516 | 0.14 to 1.91 |
| Whole slide | 156.2 | 160.8 | 159 to 168 | 148 to 157 | 100 to 165 |
| Speed at the start of the wipeout | 397 | 415 | 421 to 445 | 417 | 451 |

**Levelling in the air** (`-What tip`, tilt from 30 to 6 deg, five runs per cap): 2.279/s at 30, 45 and 144 and 2.278 to 2.282 at 320
with the fix (`20261225_162817_943`), 8.101/s at 320 without it (`_162818_076`). Without the fix only one of the five runs at
320 gave a number: in the other four Spyro was off the board when the run started, unexplained. The 8.10 and 8.09 of the first
test say the same.

- The whole slide goes with the speed the wipeout starts at, which is read after the first frame's friction: that is why
  30 FPS starts lower.
- The first test (`20261225_114851_005`, `_114859_156`, `_120446_899`) timed 400 to 20 units/s and lost half its runs. It
  shoved Spyro while he was still on the ground, where the board drops its sideways speed, and started runs during the
  wipeout of the levelling run before. Its "11% slow" was the grid.
- The property test compares with 30 FPS near the origin, and below 60 FPS only looks there: its model loses friction to the
  grid in frames of several substeps, and the game at 30 FPS does not. 45 FPS is covered by the game run above.

## Open

- **Wipeouts on nothing (Lost Fleet report, `s3-reports-2026-11.md`) are not explained by this**: the session doesn't
  show wipeouts starting more often at high FPS. They start at a side speed of 360 or more on landing, a backwards landing
  out of the half-pipe, or a blocked move on the ground.
- Takes from before 2026-12-25 12:00 have no `skaterace crash` lines: the tracker compared the movement mode with 4 (it is 6; 4 is the
  custom mode). Fixed since.
