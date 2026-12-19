# Bentley's push blocks (Bentley's Outpost, LS324)

Reported on Nexus (bug 1195499, 2026-12-18, mod 1.6.0): "pushing boxes with Bently is incredibly slow". **Reproduced, not
fixed.**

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

## World time in a long session

Between restarts the world's `GetTimeSeconds` reached 85,796 s after a day of uptime, where a float32 step is 7.8 ms,
more than a frame at 320 FPS. A per-frame sampler keyed on it saw 2 frames out of 1,400. Restart the game before
timing anything at a high cap after a long session.
