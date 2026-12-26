# The follow camera: late start behind a walk, slow leveling at rest

Found 2026-12-25 in mirror play (30 FPS and a fast copy on one pad): the cameras drift apart while walking, and after
looking up or down the 30 FPS one levels out while the fast one stays tilted. Both are the game's own, with every fix off
too. Status: both fixes work in the game at 120 and 320 (LS201). Still to do: a regression entry, a clip, the README line.
Held diagonals still turn 5% less, below.

## Causes (native `FollowCameraComponent` update, 0x141EF54C0; notes on it: `charge-turn-camera.md`)

**Start** (0x141EF6BB1 to 0x141EF6C94). While he walks with the right stick let go, the camera swings behind him by a spring
(`m_centerActiveInterpParams`: 8, 1, 80) whose top speed is 80 deg/s times `|direction . camera right| * level * 2 / 300 - 0.1`,
0 to 1. `level` climbs to Spyro's speed by `ActiveCamAcceleration` (500) * dt and is used in the same frame, so a frame's
turn is ahead by half a frame's climb. A walk that starts across the view turns the camera about 1.2 degrees less at high FPS.
At a steady walk both cameras turn alike.

**Leveling at rest** (0x141EF6901, 0x141EF7004). After `m_idleTime` the pitch returns by a spring (`m_centerIdleParams`: 7, 1, 180),
but the game sets the spring's speed back to 0 each frame. A step is then 1/2 * 7^2 * gap * dt^2: 2.3% of the gap per frame
at 30 FPS, 0.02% at 320, so about 10 times slower per second. Mirror session `20261225_082144`: 17.1 to -5.1 degrees in 2.7 s at 30; the
fast copy lost 3.6 degrees in the same time.

**Leveling while walking** is reset the same way (the spring above, 8 per second), but its speed also drives the left-right
turn, so it cannot be raised there. Open, not measured on its own.

## Fixes (`fixes/camera.lua`)

- `FIX_CAMERA_FOLLOW_START`: tracks the level and writes `ActiveCamAcceleration` so that it runs half a 30 FPS frame less
  half a frame ahead, as at 30.
- `FIX_CAMERA_LEVELING`: writes the `m_centerIdleParams.X` whose steps level as fast as 7 does at 30 FPS.

Both settings belong to the component alone: camera blends do not touch them.

## Measured (2026-12-25, `camera_turn.ps1`, LS201, camera at rest to camera at rest, 12 pushes each)

| | both fixes off, 320 | on, 320 | on, 120 |
|---|---|---|---|
| 0.3 s push, camera against 30 | -1.15 degrees (-6.7%) | -0.13 (-0.7%) | -0.17 (-1.0%) |
| 1 s push | not run; -2.25 (-3.5%) the same morning | -1.77 (-2.8%) | -1.11 (-1.7%) |
| tilt lost 1.3 s after a 0.3 s push (13.0 to 13.2 at 30) | 0.50 | 13.13 | 13.11 |
| fastest leveling at rest, deg/s (5.4 to 6.3 at 30) | 2.84 | 7.03 | 5.88 |

- Runs: `20261225_084132_792`, `_085049_912`, `_085826_474` (off), `_090339_748`. The 30 FPS column is each run's own.
- The fast copy reached 194 to 250 FPS at cap 320 with two games running; the 120 runs held 111 to 120.
- The fastest leveling comes out 9 to 12% high; both cameras end at -9.00. Not explained: three samples 0.4 s apart are a coarse measure.
- The model of the start says -1.19 degrees at 258 FPS and -0.91 at 120 for 0.3 s; without the fixes the game gave -1.24 and -1.01.

## Held diagonals: his path trails a turning stick

The 1 s remainder above is all in the diagonals: -2.6 to -3.9 degrees of about 55 at 320, -2.0 to -2.9 at 120. While a diagonal is held
the stick steers relative to the turning camera, so it turns too, and Spyro trails it. Two steps per frame trail more at high FPS:

- **Facing follows the stick** through `RInterpTo` at speed 5 (`MoveAlongActorForwardVector`): behind by rate x (1/5 - dt).
- **Velocity follows facing** through `GroundFriction` 8 and `MaxAcceleration` 1000, the charge slip's formula (`charge-turn-camera.md`).

| session `20261225_082144`, degrees behind | 30 | fast copy |
|---|---|---|
| facing behind stick | 9.96 | 10.99 |
| path behind facing | 3.7 | 4.6 |

A path nearer the camera's own direction makes the camera turn slower, which closes the loop. `FIX_WALK_TURN` corrects both while he runs
on with the stick held: `fixes/walkoff.lua` swaps the smooth turn's input for one that trails as at 30, `fixes/charge.lua` raises
`GroundFriction` in those frames only, so braking is unchanged. The first 0.3 s of a walk-off stay with `FIX_WALK_OFF_TURN`.

A model of the loop, largest difference from 30 FPS over the 1.6 s after the turn, at 300 FPS:

| stick | camera, off | camera, on | place, off | place, on |
|---|---|---|---|---|
| forward, then 45 | 8.0 | 0.5 | 34 | 7 |
| forward, then 90 | 3.0 | 1.1 | 31 | 6 |
| right, then left | 6.3 | 1.4 | 45 | 10 |

Measured the same day (`camera_turn.ps1`, LS201, camera against 30 FPS, 12 pushes per number, the diagonals 6):

| | off, 320 | on, 320 | on, 120 |
|---|---|---|---|
| 0.3 s push | -0.43 degrees (-2.5%) | -0.36 (-2.1%) | -0.21 (-1.2%) |
| 1 s push | -1.52 (-2.4%) | -0.35 (-0.5%) | -0.32 (-0.5%) |
| of these, diagonals | -3.05 | -0.87 | see the run |

- Runs: `20261225_092323_751` (off), `_092534_026`, `_092325_509`. Reached 230 to 235 FPS off, 200 to 221 on, 120 at cap 120.
- Three pushes of the fix-on run held only 107 to 127 FPS. Cause not checked; two games share the processor in this test.
- The 0.3 s push came out 0.2 to 0.3 degrees shorter than that morning with the fix off as well, so not from this fix. Not explained.
- Still open: a regression take, a clip and a player's check at full framerate with one game.
- The tilt starts of this test are not the 5 and 12 degrees it asks for: `SetCameraPitchYaw` picks from a coarse list (`mirror-sync.md`). Both
  copies start alike, so the comparison holds; the "tilt lost" numbers count from 5 and are not the true amount.
