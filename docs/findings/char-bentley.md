# Bentley's basic moves at 30 vs 320 FPS

Measured 2026-12-14 in Bentley's Outpost (LS324), where Bentley is the pawn as soon as the level loads, standing on flat
ground at the level start (about (302756, -298199), rel (2756, 1801)). Every result below comes from runs with vsync off
(coordinator result `vsync: off`), the probe in `mode replay actors=off`, and real key events (`lib/realkeys.lua`).

**Verdict: everything matches 30 FPS except the held jump, which peaks up to 2.9 units (8.5%) higher above 30 FPS.**
The cause is native and shared by every Spyro 3 sub-character (`SP3CharAbilParamsJump`). It is not fixed here: see
"Held jump" for the per-frame rule a fix would need.

## How it is measured

- `tools/tests/game/char_bentley.ps1 -Phase moves -Caps 30,320` (queue it with `-Level LS324 -Exclusive`) loads the
  level, then runs each move in its `$Moves` table at each cap. Before every move it puts Bentley back on the start
  spot and turns the camera and control rotation back to the start heading, as `tools/replay.lua` does. The move
  itself is a timed real-key schedule run by the probe command `charseq`. That command lives in
  `ue4ss/DevMods/SpyroFpsProbe/Scripts/tools/charbentley.lua` and is loaded with
  `eval require('tools.charbentley')`. It writes one per-frame CSV per move and cap: position, velocity, yaw,
  movement mode, keys held, and the anim Blueprint's `BaseState/BaseSubState`.
- `tools/Compare-CharSeq.ps1 -Dir <run dir>` reduces each CSV to metrics and flags any that differ from 30 FPS by more
  than a frame (times), 3% (speeds and distances) or 1.5 units (heights).
- Bentley's parameters (`pawn.SP3_Character`, dumped by `-Phase explore`):
  - walk speed 200; CMC MaxAcceleration 500 and BrakingDecelerationWalking 150, though the native component drives
    the real ramp (below);
  - jump: `m_heightMin 20`, `m_holdRange (0.1, 0.175)`, `m_holdForce 35`, `m_lateTime 0.075`;
  - melee: Spin and Smash;
  - ground pound: disabled for Bentley;
  - push blocks: `BP_LS324_Pushblock_C` and the LS329 ones.
- Keys: WASD is the stick (camera-relative), Space jumps, LeftShift is the club (FaceL), F is FaceU.
  **F toggles free look** (anim state `FreeLook`), where he cannot move, so send it twice.

### Harness pitfalls found on the way (all fixed in the script)

- **A walk of more than ~300 units from the start runs into something.** After it, Bentley turned on his own and took
  no input for the rest of the run (2026-12-13, walk_y 2 s). No text box showed. Every move now stays within ~250 units.
- **An F tap leaves him in free look.** On 2026-12-14 an F tap at the end of the cap-30 list left every cap-320 move
  standing still in `FreeLook`. The script now checks after each move that the pawn is still Bentley and free to move,
  and stops that cap if not.
- **The camera follows his turns.** Without a camera reset each move's W pointed somewhere else, about 45 deg apart at
  30 and 320. `FollowCamera:ResetBehind(true)`, then `SetControlRotation`, then `FollowCamera:SetCameraPitchYaw` holds
  it. The actor's own yaw from `K2_TeleportTo` does not stick, so each move starts facing where the previous one
  ended. That is why `yawTurned` is flagged on some moves even though the travel direction matches.
- **Input latency is the largest raw difference and is not gameplay.** A key reaches his movement 3 frames after it is
  sent at 30 FPS (0.100 s) and ~0.017 s at 320. Every raw time (`firstMove`, `t50`, `t90`, `stopTime`) and every
  distance at a fixed time shifts with it. The comparison therefore also counts from his first move (`accel90`,
  `dMove@0.4`) and from the first slower frame after a release (`brakeTime`, `brakeDist`).

## Results

Final run: `build/charbentley/20261214_043032_moves` (request `20261214_033015_539`, copy b, exclusive, vsync off).
`compare.txt` is next to the CSVs. Framerate reached: **30.0 at cap 30, 317.6–319.3 at cap 320** (every move within 1%
of the cap, so none fell short).

| Ability | 30 FPS | 320 FPS (fps reached) | Verdict |
|---|---|---|---|
| Walking off from rest | 1000/s, full speed 0.167 s after the first move | 1000/s, 0.172 s (319) | matches |
| Running speed | 200 | 200 (319) | matches |
| Stopping | speed about halves every 1/30 s (200, 103, 51, 23, 0); 0.133 s, 5.9 units | 0.147 s, 9.9 units (319) | matches apart from the integration offset (*) |
| Turning while running (W then W+D) | travel direction -103.7 then a curve | -104.0, same curve (319) | matches |
| Turning from a standstill (D, S) | travel -13.7, turns in place first | -14.0 (320) | matches (the `yawTurned` flag is the start facing, above) |
| Short tap (W 0.15 s) | top 166.7 | 151.7 (319) | harness: the tap is held for a rounded 5 frames at 30, so it gets 1000/s × 0.167 |
| Jump, tapped | apex 20.00, air 0.467 s | 20.00, 0.479 (318) | matches |
| **Jump, held** | **apex 34.46**, air 0.667 s | **37.39**, 0.706 (319) | **differs: +2.93** |
| Jump off a run | apex 34.72 | 37.64 (319) | differs (same as held) |
| Club, standing (tap or hold) | `Melee/Spin` 0.633 s, no movement | 0.604 s (318–319) | matches (within a frame) |
| Club while running | stops him: 200, 103, 23, 0 | same shape (319) | matches |
| Club in the air | `Melee/Air` 0.500 s | 0.476 s (319) | matches; its apex is the held jump's |
| F (FaceU) | free look on, 1.0 s | 1.003 s (319) | matches |
| Ground pound | disabled for Bentley | | n/a |
| Push block | not tested (none at the start spot) | | open |

(*) At 30 FPS the engine moves him each frame with the end-of-frame velocity. A start from rest therefore runs about
half a frame of speed ahead (200 × (1/30) / 2 ≈ 3.3 units), and a stop ends ~4 units shorter. The two cancel over a
walk and a stop: walk endDist was 189.0 at 30 and 187.6 at 320. This is the "timing only" offset already measured for
Spyro's glide speed-up (`jump-glide.md`) and for Agent 9, and it is not a fix target.

## Held jump

Run `build/charbentley/20261214_052318_moves` (request `20261214_043405_625`, exclusive, vsync off): jump_hold and
jump_tap at five caps. The fps reached is in brackets.

| Cap | 30 (30.0) | 60 (60.0) | 144 (144.1) | 240 (239.8) | 320 (319.0) |
|---|---|---|---|---|---|
| Held apex | 34.46 | 36.23 | 36.68 | 37.34 | 37.39 |
| Tapped apex | 20.00 | 20.00 | 20.00 | 20.00 | 20.00 |

Per frame (vz change beyond gravity, gravity 735/s² at every cap):

| Cap | Boost frames | Boost per frame | Total | First boost frame after the launch frame |
|---|---|---|---|---|
| 30 | 3 | 35.00 | 105 | 4 (0.133 s) |
| 60 | 5 | 21.00 | 105 | 7 (0.117 s) |
| 144 | 11 | 9.54 | 105 | 16 (0.111 s) |
| 320 | 24 | 4.38 | 105 | 33 (0.103 s) |

- **The rule, as measured:**
  - number of boost frames: n = ceil((holdRange.Y − holdRange.X)/dt) = ceil(0.075/dt);
  - first boost frame: ceil(holdRange.X/dt) + 1 frames after the launch frame (a frame after the timer passes 0.1);
  - size: 105/n each, so the total is always 3 × `m_holdForce` = 105.
- Launch speed is sqrt(2 · 735 · `m_heightMin`) = 171.5 at every cap. The tapped jump is exact at every cap.
- So a held jump always gets the same total kick. At 30 FPS it lands as three 35-unit steps 0.133–0.233 s after
  launch. At high FPS it lands smoothly over ~0.103–0.178 s: earlier, while Bentley is still rising faster, so he peaks
  higher (apex ≈ 20 + (2 · v · 105 + 105²)/(2 · 735), with v his vz when the kick lands). That is +1.8 at 60 and +2.9
  at 240–320. It only matters for a ledge within ~3 units of a full jump's height.
- **Not Bentley-specific.** Agent 9's session (`char-agent9`) measured the same boost on Agent 9 (`m_heightMin 40`;
  rise 64.6 at 30, 66.1–68.8 at 144–320, tap identical). All the sub-characters use `SP3CharAbilParamsJump`, so one fix
  belongs in a shared module (e.g. `fixes/sp3jump.lua`), not a Bentley one.
- **Fix design** (not built): above 30 FPS, from an SP3 sub-character's launch (vz jumps to sqrt(2 g heightMin) as it
  leaves the ground):
  - cancel each frame's native boost (vz change beyond gravity);
  - add `m_holdForce` at the 30 FPS frame starts 4/30, 5/30 and 6/30 s after the launch frame, while the native boost
    shows the button still held. A release inside the native window ends the kicks. A full native window counts as held
    for the 6/30 kick, so a release in the 0.178–0.2 s gap is the one case it gets wrong.
  - The "3 × holdForce" total and the start frame come from Bentley at five caps only. Check them on a second character
    (Agent 9: `m_heightMin 40`) before shipping.
  - A regression entry needs the script-entry kind that Agent 9's branch adds to `tools/Test-Regressions.ps1`: replays
    cannot drive the sub-characters.
