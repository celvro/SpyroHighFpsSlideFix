# Bentley's push blocks (Bentley's Outpost, LS324)

Reported on Nexus (bug 1195499, 2026-12-18, mod 1.6.0): "pushing boxes with Bently is incredibly slow". **Fixed and
verified 2026-12-19** (`fixes/pushblock.lua`, `FIX_PUSH_BLOCKS`; regression `push-blocks`).

## Measurement (2026-12-19)

`tools/tests/game/bentley_push.ps1` (probe side `bentley_push.lua`): Bentley is put 130 units from `Pushblock1`, facing
it along Y, and W is held for 3 s by real keys (`charseq`); the block's travel is read after, and its speed and
Bentley's are sampled every frame. Probe in `mode replay actors=off`, vsync off, fresh game (see the world-time note
below). Two pushes each way per cap:

| Cap (FPS reached) | Block travel in 3 s | Block speed while moving | Frames with the block still | Bentley's mean speed |
|---|---|---|---|---|
| 30 (30) | 295 | 100–127 | 35–48% | 69–78 |
| 60 (60) | 219 | 72 | 30% | 59 |
| 120 (120) | 173 | 57 | 29% | 49–50 |
| 200 (200) | 76 | 26–31 | 33–43% | 27–28 |
| 320 (318–319) | 41 | 14–15 | 33–41% | 20 |

At 320 the block moves 7x less than at 30, and it falls off steadily with the framerate (no threshold).

## What it is not

- **Not position rounding far from the origin**: with the world origin moved next to the block (`origin level`), 320
  still gave 40.5.
- **Not the block's Blueprint**: `BP_LS324_Pushblock` only switches its dust and sound on the block's speed (40 and 0.1
  unit/s thresholds).

## What moves it

The engine's character-on-physics push: `UCharacterMovementComponent::ApplyImpactPhysicsForces`, run on each blocking hit
of Bentley's capsule against the simulated `Cube_Physics`. Bentley's settings: `bEnablePhysicsInteraction` on,
`InitialPushForceFactor` 500 (an impulse while the block is below 1 unit/s), `PushForceFactor` 750000 (a force while it
moves), `bScalePushForceToVelocity` on, `bPushForceScaledToMass` off, MaxWalkSpeed 200, MaxAcceleration 1000. The
block: mass 584, linear damping 7, X and Z translation locked. The force is applied once per hit and is not scaled by
the frame time, and a blocked Bentley restarts from about the block's speed each frame (1000 unit/s² is 33 per frame at
30, 3 at 320). How much of the loss is fewer hits and how much is the per-frame force is still open; counting Bentley's
blocking hits per second at each cap is the next measurement.

The class `Pushblock` (`GameplayCommon/LevelMechanics/Pushblocks`) is shared, so push blocks elsewhere probably behave
the same.

## Cause (2026-12-19, per-frame trace: `bentley_push.ps1 -Dump`)

At 30 FPS Bentley stays against the block: the block moves ~4.7 units in each physics step, his next step covers that and
ends blocked, and the walking velocity the CMC rebuilds from that step is about the block's speed (139.7 against the
block's 140.7 once settled). So his capsule hits the block every frame and the engine's push force lands every frame.

At 320 the block moves ~0.05 units a step, less than the sweep's pull-back, so Bentley's blocked step barely moves him
and his rebuilt velocity is **0**. He then needs 5-8 frames to accelerate back into the block, and the force (750000
for one physics step, 2.3 units/s of block speed per hit at 584 mass) lands once every 5-8 frames instead of every frame.
The block settles at ~14 units/s instead of ~140.

## Fix

`fixes/pushblock.lua`, while the player walks into a block along its free axis and touches it (within 1 unit of the
closest it has come, plus the block's 30 FPS step), above 30 FPS:

- **Follow the block**: the player's velocity along the axis is raised to the block's, as a 30 FPS step leaves it.
- **Each push carries the time since the last**: the push force for this frame is scaled by the push time owed since the
  last push landed (a push shows as the block speeding up beyond its damped speed), at most two 30 FPS frames.
- **30 FPS damping**: a damped body integrates the force, then keeps (1 - damping x dt) of its speed, so the same force
  settles faster with short steps; the force is scaled by (1 - damping/30) / (1 - damping x dt).

The force goes through `CharacterMovement.PushForceFactor` (restored once the push ends), so the engine still decides
when and where the push lands. Offline: `tools/tests/props/mod_pushblock_props.lua` (a damped block pushed every 1-10
frames at 60-500 FPS settles within 4% of 30 FPS; the follow speed).

## Verification (2026-12-19, real keys, main game, vsync off)

Each push starts with the block slid to the end of its track (`BENTLEY_PUSH.toStart`: the game saves where a block was
left, so a fresh game does not reset it), and is timed from the block's first move to 200 units:

| | 30 FPS | 120 FPS, fixed | 320 FPS, unfixed | 320 FPS, fixed |
|---|---|---|---|---|
| 200 units of push | 1.50-1.73 s | 1.525 s | never (41-64 units in 3-4 s) | 1.533-1.561 s |
| FPS reached | 30 | 120 | 305-319 | 307-318 |

Fixed 320 runs about 6% quicker than 30 FPS: the start (the engine's impulse below 1 unit/s, then the first force frames)
is shorter. Regression `push-blocks` (script entry, `push200` within 10% of the 30 FPS time): PASS fixed (-0.144 s at
318 FPS), FAIL with `-FixOff FIX_PUSH_BLOCKS` (never reached 200 units). The 305-307 FPS runs are the clip runs, with
OBS recording.

Clips (854x480): `build\video\bentley_push_side.mp4` (30 | 320 unfixed | 320 fixed, contact sheet
`bentley_push_side.sheet.jpg`), from `build\gametest\done\20261219_152832_170_merge-four-fixes` (fix off) and
`20261219_153032_695_merge-four-fixes` (fix on).

Not measured: the LS329 X/Y blocks (same class and fix, other level).

## World time in a long session

Between restarts the world's `GetTimeSeconds` reached 85,796 s after a day of uptime, where a float32 step is 7.8 ms,
more than a frame at 320 FPS. A per-frame sampler keyed on it saw 2 frames out of 1,400. Restart the game before
timing anything at a high cap after a long session.
