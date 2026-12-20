# High-framerate sliding bug

Above ~80 FPS, Spyro keeps sliding at a constant low speed after a short step. The cause was confirmed with probe traces (steady 144 FPS vs 60 FPS):

- Levels sit far from the origin (e.g. x≈-301,800, y≈-299,500), where float32 positions have 1/32 unit spacing.
- UE 4.19 `PhysWalking` resets `Velocity = (location change) / dt` after every move, so velocity is quantized to multiples of (1/32)/dt: 4.5 at 144 FPS, 1.875 at 60.
- Braking is stock `ApplyVelocityBraking`, fitted from traces as friction 16.0 and deceleration 100 (speed drop per second = 16·speed + 100). At high FPS one frame's braking is less than half a quantization step, so the rounded move restores the old speed, e.g. stuck at (−9, −9) forever. At 60 FPS braking always exceeds half a step, so he stops in 9 frames. The threshold is where deceleration < (1/32)/(2·dt²), about 80 FPS at this spacing.
- Frame pacing is not the cause: frame times were a steady 6.9–7.4 ms. The "uncapped + VSync" workaround just holds a 60 Hz display at 60 FPS.
- Fix: `ue4ss/Mods/HighFpsSlidingAndJumpFix` (always on). While walking with zero acceleration, it tracks the unquantized braked velocity using the engine formula. It writes that value back when the engine's value differs only by quantization, and never when a real collision changed it.
- **The same quantization also distorts acceleration** (found 2026-09-14 11:47, trace `build/probe/charge_fix_mk.csv`). At 144 FPS a frame's 1000·dt = 6.94 lands on multiples of 4.5 per axis, so speed climbs in "lanes" of +4.5 (648/s) or +9 (1297/s) depending on heading and position. One charge start averaged ~870/s; 30 FPS gains exactly 33.3 per frame (1000/s). Top speeds are unaffected (running 268.5, charge 458.5 at both), but pickup differs ("feels like he runs faster" at 30).
  - Fix: `fixWalkingVelocity` (toggle `FIX_WALKING_ACCELERATION`) generalizes the braking fix to the full 4.19 `CalcVelocity` for walking. That covers the analog modifier and max input speed, braking when over max, the friction direction blend, and adding acceleration with the clamp. Standing still seeds tracking at zero, so the first move is predicted. With the flag off, only braking is fixed, as before.
  - **Verified 2026-09-14 12:10–12:13** (trace `build/probe/fix_verify_mk.csv`), with no errors in `UE4SS.log`:
    - Charges from standstill reach 400 speed (`t400`) in 0.400–0.405 s at 144 FPS, 0.400–0.410 at 60 (one 0.431, a blocked run) and 0.402 at 30. The ideal is 0.400.
    - Charge speedMax is 458.5 at 144 FPS (it was 461+ from quantization overshoot).
    - Stops after running are still normal: `drift` lines of 0.10–0.19 s.
  - Swimming/flying (PhysFlying also resets velocity from displacement) are not covered.
  - The ground covered at a steady speed still drifted by heading at high FPS (each move cut to the grid), up to ~2%: `FIX_WALK_LATTICE` since 2026-12-19, measured on Bentley (`char-bentley.md`, "Walk distance"); measured on all six playable walkers with the start fix `FIX_WALK_START` (`char-bentley.md`, "Walk distance").
- **Stuck from a standstill at high FPS (reported 2026-09-16 at 320 FPS: Spyro turns but doesn't move; fixed and verified at 320 FPS).** The first frame's move from rest is MaxAcceleration·dt² per unit of heading: 0.048 at 144 FPS but 0.0098 at 320. That's under half the 1/32 spacing, so it rounds to 0 and velocity resets to 0 every frame. With full input it starts at ~253 FPS; with partial stick it happens at lower rates (e.g. 30% stick at ~140 FPS). Whether the unmodded game does it too is untested (the player suspects it may not have, so it isn't listed in the READMEs or Nexus description). `fixWalkingVelocity` returned early at zero velocity to save engine calls, so it never predicted from rest. Now it returns early only when acceleration is also zero.


## Stick release: Spyro is pushed one frame longer than the stick is held (fixed 2026-12-19, `FIX_STICK_RELEASE`)

- **Cause.** `RequestGroundMovement` runs from the X and the Y event, each building its push from both stored axes, X
  first (below). A frame where Y returns to the dead zone still gets the X event's push from the old Y, so forward or
  back input lasts one frame past the stick: a whole 1/30 s at 30 FPS, a few ms at a high cap, about 8 units less per
  stop from a run at 320 (`char-bentley.md`, "Walk distance"). Sideways (X) releases add nothing.
- **Fix (`fixes/stickrelease.lua`).** Hooks `RequestGroundMovement`. Above 30 FPS, on a frame where an earlier request
  had the stick out and the last one is in the dead zone, it reads that frame's push (`GetPendingMovementInputVector`)
  and adds it again on the following frames until it has lasted 1/30 s, to the nearest frame. Property in
  `tools/tests/props/mod_walkoff_props.lua` (one full axis held and let go; the walk and stop within 0.8 units of
  30 FPS).
- **Left as is: the press side of a light or diagonal stick.** The frame the stick leaves the dead zone, the X event's
  push uses last frame's Y (0): with a full Y alone that is nothing and the Y event's push is full anyway, but with
  |Y| under 1 that frame pushes at |Y| instead of the clamped double, and with X out it pushes sideways alone. At 30
  FPS that frame lasts 33 ms: in the model, (0, 0.6) held 0.5 s walks 3.7 units less at 30 than at 180, (-0.6, 0.8)
  1.8 units. It is the "forward input lags half a frame at 30 FPS" above in general; matching it would mean emulating
  the stale axis on every frame inside the walk-off fix's path.

## Walking off from rest turns differently above 30 FPS (level replay, 2026-11-16; fixed and measured in game 2026-12-16, `FIX_WALK_OFF_TURN`)

Found by replaying 30 FPS takes uncapped (~250 FPS) with `tools/replay.lua`. The stick and camera are identical at every timestamp in both runs, so this is the game, not the harness (`docs/probe.md`, level replay).

- **How ground input becomes a direction** (`CharacterInputComponent_Spyro`, `RequestGroundMovement`, Ubergraph 29530-32320):
  - **Below 0.75 x MaxWalkSpeed (201 u/s)**, or when not moving forward: `AddMovementInput(Normal(fwd*sign(Y) + right*sign(X)), |(X, Y)|)`. The direction is snapped to **8 ways by the signs of the stick axes**, so an X of -0.048 under a Y of 0.9 aims the push at a full 45 deg diagonal.
  - **Above it**, moving forward with the stick within ~105 deg of his facing: `MoveAlongActorForwardVector`, which turns his facing toward the true stick angle with `RInterpTo` at speed 5.
- **The difference: the branch is decided once per frame.** At 30 FPS a frame that starts below 201 pushes toward the snapped diagonal for a whole 33 ms. Uncapped, the switch to the smooth branch comes within ~4 ms of crossing 201.
  - Take `LS102_20261116_233040` f165-166 (a gamepad take, stick (-0.048, 0.895) after a start from rest): both runs turn -25 deg on f165. The 30 FPS recording starts f166 at 190.8 u/s, still under the threshold, and turns another -20 deg to 132.9. The uncapped run was at 200.9 and turned back, ending f166 at 153.6.
  - Result: 14 deg apart within one frame. 1.6 s later the uncapped run lands a jump 30 units away, past an edge, and the takes part for good.
- **A smaller contributor: forward input lags half a frame at 30 FPS.** A frame consumes |(x_k, y_(k-1))| + |(x_k, y_k)| (the X event fires before Y), so half of the forward push uses last frame's Y. On an analog ramp from rest the uncapped run is ~9 u/s faster for the first few frames (f159: 17.8 vs 11.0), which is also why it reaches 201 sooner.
- **Other facing differences of 3-9 deg** in the same takes appear wherever Spyro stops, turns in place or slows out of a charge: the same low-speed branch, entered and left on different frames. Speeds, acceleration, charge speed and jump arcs all match (below).
- **What matches uncapped** (four LS102 takes, 7-21 s each):
  - Walking acceleration and top speed are identical (1000 u/s^2 from rest, 268.5), and braking agrees to about a unit.
  - Charge speed: 458.5 at both.
  - Jumps: the probe's `rise` tracker gave apex +84.68 uncapped against +84.64 at 30, with 0.263 s gravity-off hold.
  - A walking-only take (`223337`) stays within 5 units over 9.7 s, with facing ~1 deg off after turns.
- **More of the Blueprint (2026-12-13).** The condition is `VSize2D(Velocity) >= 0.75 x` the `MaxWalkSpeed` attribute (201.375), `Velocity . ActorForward >= 0.9` (velocity not normalized, so: within ~90 deg) and `ActorForward . Forward(ControlRotation + atan2(X, Y)) >= -0.25`. It is first sent to `INotifyForwardVectorMovement` (BP_CPS1999_Playable: only the turn anims). The fast branch is `MoveAlongActorForwardVector(X, Y, 0, 5, ControlRotation, false)` (Ubergraph 9740 with CheckForGeo off): it only adds input along his yaw `RInterpTo`'d toward the stick's world yaw with that frame's dt. Neither branch sets his rotation; he turns to the acceleration at 750 deg/s (25 deg a 30 FPS frame in the traces). Called from the X axis event (11300) and the Y one (12691), so twice a frame.
- **A second framerate dependence: the fast branch's `RInterpTo`** closes 5 x dt of the gap a call, 1/6 a frame at 30 FPS (an effective ~5.5/s) but 5/s at high FPS, so he also turns toward the stick later once he is in the fast branch.
- **Knife edge on keys.** From rest on a key his speed is 33.3 x n after n 30 FPS frames: 200.0 after six, 1.4 under 201.375, so 30 FPS pushes along the snap for a seventh frame. A high-FPS frame that starts 1.4 ms after that 30 FPS frame's start already sees the fast branch. A reversal on S then ends 17 deg apart (in-game, 144 FPS, first fix version).
- **Fix (`fixes/walkoff.lua`, `FIX_WALK_OFF_TURN`).** Above 30 FPS, the choice is sampled like 30 FPS: 1/30 s windows counted from the frame the stick leaves the dead zone. The window's first frame decides, with the speed test redone at the 30 FPS frame's start (speed extrapolated by its rate over the last frame); the rest of the window keeps the choice, and a frame whose Blueprint went the other way has its input swapped for the held branch's vector (`AddMovementInput(wanted - taken)`, `INotifyForwardVectorMovement` resent). The fast vector closes 1 - (5/6)^(30 dt) of the gap, 30 FPS's rate. Hooks `RequestGroundMovement` and `MoveAlongActorForwardVector` (filtered to the ground call: scale 0, speed 5, no geo check). `lib/lookup.lua`'s `watch` now keeps a list of states per class, since `fixes/charge.lua` watches the same component.
- **Only the walk-off (2026-12-16).** The smooth turn runs at 30 FPS's rate until 0.3 s after the last snapped push, then the Blueprint's own takes over. Left on for the whole run, the `braking` take (a run with the camera turning) ended 23-32 units off at 320, against 10-11.5 without the fix. Why is not settled: giving his velocity 30 FPS's friction turn as well did not help (below).
- **Model** (`tools/tests/props/mod_walkoff_props.lua`: both branches, the hooks, UE 4.19 walking at 750 deg/s; yaw over 0.5 s against 30 FPS, limit 2 deg):

  | walk-off | 144 off | 144 on | 320 off | 320 on |
  |---|---|---|---|---|
  | analog -0.048,0.895 | 5.0 | 0.5 | 5.9 | 0.2 |
  | analog 0.9,0.3 | 3.2 | 0.3 | 3.8 | 0.1 |
  | analog -0.2,0.95, facing 30 | 4.0 | 1.3 | 4.7 | 0.2 |
  | key S, facing 0 (reversal) | 19.6 | 1.7 | 18.8 | 0.6 |
  | key D, W+D | 0.0 | 0.0 | 0.0 | 0.0 |

  Without the speed test at the 30 FPS frame's start the reversal stays at 19.3 at 144. The rest at 144 is the window grid: a window opens up to half a 7 ms frame off 30 FPS's, 2.6 deg of turning.
- **In game, first version** (no speed test at the frame start; take `LS102_20261213_120000`, eight walk-offs in a row, 2026-12-13): fixed 0.2-7 deg against unfixed 1.6-157. The 30 FPS repeat matched itself within 0.1 deg. Two flaws of that take: each walk-off started from the facing the last one left, so offsets carried over and late reversals turned the other way.
- **Take `LS102_20261213_130000`** (`lua tools\tests\game\walkoff_take.lua` writes it; camera at yaw 45, 50 for the two reversals): ten walk-offs (analog and keys, 5 to 175 deg), each after a 1 s walk on W or S. The check is `tools\tests\game\walkoff_turn.ps1` (queue `-Level LS102 -Exclusive -Main -Timeout 410`). A run before 2026-12-16 passed for nothing: the take left the raw stick columns `rlx,rly` at 0, so Spyro never moved. The generator writes them now, and a reference that does not turn gives no result.
- **In game (2026-12-16, vsync off, worst yaw gap to 30 FPS over the first 0.5 s of any walk-off):**

  | | 144 | 320 (reached) |
  |---|---|---|
  | fix off | 21.0, 19.4 | 19.5 (314), 19.8 (304) |
  | fix on (as shipped) | 2.4 | 2.2 (297) |

  Limits: `walkoff_turn.ps1` defaults to 2 deg. An earlier version of the fix reached 2.7 at 144, so it was then run with 3: half a 144 FPS frame at 750 deg/s is 2.6. The regression entry `walk-off-turn` allows 5, since one 25 ms machine stall on the deciding frame cost 4.9.
- **Where he ends up**: units from the 30 FPS run 0.95 s after the walk-off starts (each run measured from its own start; fix off twice, on once):

  | walk-off | 144 off | 144 on | 320 off | 320 on |
  |---|---|---|---|---|
  | W reversal | 22.2, 20.7 | 9.0 | 21.6, 22.5 | 11.7 |
  | S reversal | 21.0, 20.9 | 11.9 | 21.2, 20.8 | 11.4 |
  | analog -0.048,0.895 | 7.8, 9.7 | 9.8 | 9.4, 9.5 | 11.5 |
  | analog 0.9,0.3 | 2.5, 2.8 | 5.3 | 4.1, 4.0 | 5.1 |
  | analog -0.9,-0.3 | 4.1, 2.4 | 5.3 | 4.7, 3.9 | 4.9 |
  | analog -0.5,0.75 | 6.0, 7.9 | 6.9 | 7.2, 6.6 | 6.6 |
  | W+D | 3.9, 2.0 | 0.3 | 0.3, 0.3 | 0.3 |
  | S+A | 10.5, 10.4 | 9.9 | 11.7, 11.4 | 11.5 |
  | D | 4.8, 4.8 | 4.8 | 4.0, 4.1 | 3.8 |

  Reversals end about 10 units closer. Three small analog turns end up to 3 units further away; the slower friction turn below explains about a quarter of that in the model, the rest is open. Analog 0.5,0.75 is left out: that walk-off starts 26 units behind and runs into a wall, fix on or off.
- **Clips (2026-12-16)**, recorded through the coordinator: `build\video\walkoff_30_320on_320off.mp4` (30, 320 on, 320 off side by side; recording cost took the high-cap runs to 279 and 283 FPS) and `build\video\walkoff_crop.jpg` (the W reversal every 0.1 s from 6.6 s, one row each): with the fix he has his back to the camera by 7.1 s as at 30 FPS, without it he is still turned aside. The same runs measured again: heading 1.8 deg on, 19.7 off; W and S reversals 12.1 and 11.8 units on, 21.6 and 21.0 off; the three small analog turns 11.1, 5.5, 5.6 on, 10.4, 3.4, 3.3 off.
- **What is left of the path gap** (a model that comes close to these paths): letting go of W or S walks him one more frame, since the X event still sees last frame's Y (~8 units at 30 FPS, under 1 at 320); from rest, 30 FPS moves each whole frame at its end speed (~4 units); friction turns his velocity less in many small steps than in one (`GroundFriction` 8: 26.7% per 1/30 s in one step, ~23.4% in many; under 1 unit in a walk-off). The first two are not fixed: they need walking itself stepped at 30 Hz.
- **Tried and dropped: correcting the friction turn** (velocity turned by the missing share in `fixes/walking.lua`, smooth turn at 30 FPS's rate for the whole run). Walk-offs moved by under 2 units either way, and the `braking` regression failed in all three runs (24.7 at 144, 46.5 and 40.7 at 320, limit 20; 4.0-4.6 with the fix as shipped).
- **An exact 180 deg reversal is a tie.** His facing is then within 0.00005 deg of the exact opposite, and rounding picks the side. 30 FPS goes either way depending on the camera angle (9 settled reversals: 4 one way, 5 the other), and 60, 144 and 320 took its side in all 18 reversals of `LS102_20261216_030000` (`walkoff_reverse.ps1`, run on the version without the 0.3 s limit). But for one input repeated on its own, 30 FPS went the same way 3 times of 3, and the others differed from it in 1 of 2 runs at 60, 3 of 4 at 144 and 1 of 3 at 320. So the fix cannot promise the side there; the take's reversals are 175 deg for that reason.
- **Not fixed: releasing a diagonal.** On the release frame the X event still sees last frame's Y (the stick is (0, Y) for one call), and in the fast branch that one call turns him 1/6 of the way toward pure Y at 30 FPS (-6 deg) but 1/64 at 320 (-1 deg). It changes where he faces when he stops, not the walk-off.
