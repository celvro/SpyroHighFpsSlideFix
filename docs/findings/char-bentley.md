# Bentley's basic moves at 30 vs 320 FPS

Measured 2026-12-14 in Bentley's Outpost (LS324), where Bentley is the pawn as soon as the level loads, standing on flat
ground at the level start (about (302756, -298199), rel (2756, 1801)). Every result below comes from runs with vsync off
(coordinator result `vsync: off`), the probe in `mode replay actors=off`, and real key events (`lib/realkeys.lua`).

**Verdict: everything matches 30 FPS except the held jump, which peaks up to 2.9 units (8.5%) higher above 30 FPS.**
The cause is native and shared by every Spyro 3 sub-character on the native jump (`SP3CharAbilParamsJump`): Bentley,
Agent 9 and Sheila. Fixed by `fixes/subjump.lua` (`FIX_SUBCHAR_HELD_JUMP`) and verified in game for all three at 60, 144
and 320: see "Held jump" and "Fix".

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

Since 2026-12-19 `char_bentley.ps1` runs on the shared harness (`tools/tests/game/Sp3Char.ps1`): the moves start from
one spot on the probe's sky test room rather than his start in LS324, and a move is skipped once he is no longer
Bentley or cannot leave free look. The results below are from the level spot. First test-room run (2026-12-19,
`20261219_125220_273`, main game, 318–320 FPS): all 14 moves ran at both caps, no `error:` in the log; walk 189.0 at
30 against 183.6, tap 21.5 against 16.5 (top 166.7 against 151.6, the press-length rounding below). `subjump.ps1`
on the harness the same day: tap apex 20.00 at both, held 34.46 against 34.50 at 318 FPS, both PASS.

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

## Walk distance and the short tap (2026-12-19)

The first test-room run left two gaps: the 1 s walk ended at 183.6 at 320 against 189.0 at 30, and a 0.15 s tap
topped at 151.6 against 166.7. `tools/tests/game/walk_lattice.ps1` (on `Sp3Char.ps1`, main game, vsync off) walks
1 s on two headings (-103.6 and 30 deg), twice each per cap, and taps W for 4, 5 and 4.5 frames' worth.

**The key window is the same.** Each press reaches the game 3 frames after it is posted at both caps; the walk is seen
for 1.000 s at 30 and 0.998–1.002 at 320. Stops match (5.92 against 5.90 units from the first slowing frame).

**Walk: 1.6% short at full speed, from the position grid (fixed).** Bentley's level is ~300,000 units out, where a
float32 position moves in 1/32 steps. Each frame's move is cut to that grid the same way every frame, so at 320 the
ground covered drifts from the velocity by heading: at -103.6 deg a 0.625-unit move becomes (-5/32, -19/32), 196.5 u/s
predicted, 196.2 measured, while the trace's velocity reads 200. It is the glide's position rounding
(`jump-glide.md`), never corrected for walking. `FIX_WALK_LATTICE` (`fixes/walking.lua`, shared `lib/lattice.lua`,
which the glide fix now uses too) carries what each walking frame's rounding lost and puts it back in whole grid
steps with a swept move.

| ground per second at full speed | 30 FPS | 320 FPS, fix off | 320 FPS, fix on |
|---|---|---|---|
| heading -103.6, two runs | 199.66, 199.66 | 196.15, 196.67 (319, 315 FPS) | 199.73, 199.76 (319, 318 FPS) |
| heading 30, two runs | 199.66, 199.66 | 196.26, 196.22 (319, 319 FPS) | 199.74, 199.75 (319, 318 FPS) |

Runs `20261219_132709_461` (on) and `_565` (`-FixOff FIX_WALK_LATTICE`). Regression `walk-lattice` (walkRate within
0.5% of 30 FPS). No clip: a 1.6% speed difference over a 1 s walk is about 3 units, not visible at 854x480.

**Walk: the rest, 2.5 units, is the start (fixed, every playable walker).** With the grid fix alone the 1 s walk
covered 185.8–186.6 at 320 against 188.97 at 30. A 30 FPS frame moves at the speed it has at the frame's end, so
getting up to speed covers v·dt/2 more than at a high cap: 3.3 units at 30 against 0.3 at 320 for 200 u/s. It is the
starting counterpart of the braking steps `FIX_BRAKING` reproduces (a stop at 30 covers v·dt/2 less, so at 30
the two cancel; at a high cap with the braking fix only the start was missing). `FIX_WALK_START`
(`fixes/walking.lua`) runs the 30 FPS velocity steps alongside the engine while the stick is held and adds
(v30 − v)·dt each frame to the grid carry (`lib/lattice.lua`), so it is applied with the same swept whole-grid moves.
A character that reaches top speed in one 30 FPS frame gets nothing from it; one that needs several gets the 30 FPS
lead.

`tools/tests/game/walk_lattice.ps1 -Character <name>`, main game, vsync off, each heading twice per cap. walkDist is the
1 s walk and its stop; walkLoss is top speed × the time the press was seen, less that distance: the start and the
stop without the press window (whose length jitters by ±2 ms at 320). Means over both headings:

| character (level) | walkDist 30 | 320 both on | 320 start off | 320 grid off | walkLoss 30 | 320 both on | 320 start off | FPS reached |
|---|---|---|---|---|---|---|---|---|
| Spyro (LS301) | 254.50 | 246.6 | 242.5 | 248.1 | 22.95 | 22.65 | 26.66 | 317–319 |
| Sheila (LS306) | 254.09 | 254.16 | 249.66 | 256.84 | 60.91 | 60.86 | 65.50 | 318–319 |
| Bentley (LS324) | 188.97 | 189.21 | 186.46 | 183.5 (earlier run) | 11.03 | 10.71 | 13.72 | 318–319 |
| Agent 9 (LS333) | 269.09 | 268.79 | 265.31 | 272.24 | 5.91 | 5.59 | 9.60 | 313–318 |
| Sgt. Byrd (LS315) | 206.94 | 207.42 | 204.22 | 205.45 | 14.56 | 14.31 | 17.51 | 308–317 |
| Sparx (LS309) | 281.06 | 282.10 | 278.34 | 284.62 | 3.94 | 3.25 | 6.91 | 296–306 |

Ground per second at full speed with both on: within 0.2% of 30 FPS for all six; grid off: −1.2% to +1.6% by
character and level, Spyro +0.5%. Sparx's runs stay at his level's known ceiling (286–301 FPS before,
`char-sparx.md`), not a new limit. The fix-on runs are `20261219_134704_*`, start off `20261219_140210_*`, grid off
`20261219_140211_*` (build `walk_lattice`).

**Spyro's walk was still 3% short: his release is a frame late (fixed, `FIX_STICK_RELEASE`).** In every run, at
both caps, Spyro starts moving 2 frames after the key is seen and slows 3 frames after it is let go (Bentley: 3 and 3),
so his stick counts for one frame more than it is held: 33 ms at 30 against 3 ms at 320, 8 units at 268.5 u/s. His
walkLoss, which leaves the press window out, matched (22.65 against 22.95). The cause and the fix are in
`sliding-walking.md`, "Stick release". With it the 1 s walk is 254.75–255.59 at 304–318 FPS against 254.50 at 30;
without it 246.3–247.9 at 312–318 (runs `20261219_151231_627` and `_745`; one 30 FPS walk of the first ran through a
machine stall at 24 FPS and is no reference, so the script now leaves such runs out).

**Tap: the press, not the physics, and not a framerate bug.** Top speed is 1000 u/s² times the time the press
was seen at both caps (tapAccel 999.6–1000.0 at 320, 1000 at 30). What differs is that time: 0.1333 s → 4 frames at
30, 0.15 → 5, 0.1667 → 6, against 0.131, 0.150, 0.167 at 320. That rounding up is the harness's: `charseq` posts each
key on the first frame whose game time has reached its scheduled time, so the release is sent a whole 30 FPS frame
after the press plus the rounding. A player presses and lets go at random points within a frame; both edges move to
the next frame start, so the time seen is the time held on average, ±1/30 s each press. Nothing to fix. One fix-off tap at 320 ran through an unexplained ~2 s machine stall (frames of 50–230 ms, no other
test running); every walk reached 315–319 FPS.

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

## Fix: `fixes/subjump.lua` (`FIX_SUBCHAR_HELD_JUMP`)

Built 2026-12-14 for every Spyro 3 sub-character on the native jump. Sgt. Byrd is not covered: his `Jump` ability is
disabled and his flappy jump has its own fix (`fixes/byrdjump.lua`).

- **Who:** any pawn whose `SP3_Character` has an enabled ability named `Jump` with `m_holdForce > 0`. The fix reads
  that state from the character, not from a class list.
- **What:** above 30 FPS, from the launch (vz rises to sqrt(2 g `m_heightMin`), from the ground or a late jump), every
  frame:
  - The native boost (vz change beyond gravity) is cancelled, and the height it added is taken back.
  - `m_holdForce` is added at 4/30, 5/30 and 6/30 s after the launch frame's start, if the jump button was down then
    and has not been let go since. The kick's height for the part of the frame after the kick time is added too, with
    a swept `K2_SetActorLocation`.
  - A ceiling (vz below gravity alone) or a landing ends it.
- **The button:** the jump button is read through the controller's key state (`IsInputKeyDown`) for each key mapped to
  `SP3_Char_FaceD`.
  - The pawn's own `GetInputAxisValue("SP3_Char_FaceD")` reads 0 throughout a held jump. Measured 2026-12-14 with probe
    `charseq sample=input`: the key state read the press, the axis never did.
  - Reading `PlayerInput.AxisMappings` failed in game, so the keys are the game's defaults: SpaceBar and
    `Gamepad_FaceButton_Bottom`. A jump starts with the button down, so when no key reads down at the launch (jump
    rebound to another key) the fix uses the native boost alone for that jump (below; the offline test checks it).
  - Without a readable button, the fix judges a release from the native boost stopping early. That is right except
    for a release between 0.175 and 0.2 s, which gets the third kick it would not get at 30 FPS. The offline test
    prints both.
- **Uneven frames (2026-12-25):** in mirror play at ~280 FPS Agent 9's held jump rose 55.9 units, twice, against 64.6 at 30
  (`LS333_20261225_142715`). The native boost had ended a frame early, the fix took that for a release and left out the
  third kick. A button that reads down now overrules it. The model gives 55.93 without this and 64.64 with it.
- **Offline model test:** `lua tools\tests\subjump_test.lua`. It runs the native rule above at 60–320 against 30 FPS
  for Bentley, Agent 9 and Sheila: tap, release at 0.12, 0.15 and 0.19 s, and full hold. It fails beyond 2%. With
  the fix, every case is within 0.1 units of 30 FPS.
- **In game** (`tools/tests/game/subjump.ps1`, the probe's sky test room over each character's level, real keys,
  vsync off, `mode replay actors=off`, two runs per cap, identical). Apex above the floor, with the FPS reached:

| Character (level) | Move | 30 | 60 off → on | 144 off → on | 320 off → on | FPS reached at 320 |
|---|---|---|---|---|---|---|
| Bentley (LS324) | held | 34.46 | 36.23 → 34.48 | 36.68 → 34.49 | 37.39 → 34.49 | 317–319 |
| Bentley | let go at 0.15 s | 24.26 | 25.73 → 24.33 | 26.72 → 24.33 | 30.04 → 24.33 | 319 |
| Bentley | tapped | 20.00 | 20.00 → 20.00 | 20.00 → 20.00 | 20.00 → 20.00 | 317–319 |
| Agent 9 (LS333) | held | 64.63 | 66.38 → 64.63 | 66.83 → 64.64 | 67.49 → 64.64 | 317–319 |
| Agent 9 | let go at 0.15 s | 47.67 | 49.80 → 47.70 | 51.33 → 47.71 | 56.37 → 47.71 | 317–319 |
| Agent 9 | tapped | 40.00 | 40.00 → 40.00 | 40.00 → 40.00 | 40.00 → 40.00 | 316–318 |
| Sheila (LS306) | held | 117.35 | 120.46 → 117.35 | 121.24 → 117.35 | 122.50 → 117.35 | 318–319 |
| Sheila | let go at 0.15 s | 71.59 | 76.46 → 71.59 | 80.18 → 71.59 | 92.71 → 71.59 | 319 |
| Sheila | tapped | 53.42 | 53.50 → 53.50 | 53.50 → 53.50 | 53.50 → 53.50 | 319 |

  - The fix-off runs are requests `20261214_055629_927` (Bentley), `055630_345` (Agent 9) and `055630_768` (Sheila),
    from a local branch that only switches the fix off. The fix-on runs are `064358_801`, `064359_167` and
    `064359_551`. Every held jump with the fix on is within 0.1% of 30 FPS; off, it is 2.7–8.5% high.
  - The early release is worse than the full hold. A release at 0.15 s gets one 30 FPS kick, but up to 0.15 s of the
    smooth native boost: Sheila +29% at 320, Bentley +24%.
  - Sheila's tapped jump: 53.42 at 30 against 53.50 above it. That is her 30 FPS apex falling between two frames, the
    same with the fix off.
  - An earlier fix-on run (`055628_659`) read the button through the pawn's axis. That read 0, so every high-cap held
    jump lost its whole boost (apex 20.00): the reason the button is read from the key state.
- **Regression:** `subjump.ps1 -Regression` writes `REGRESSION <cap> heldApex|tapApex <%> <limit> PASS|FAIL` lines in
  Agent 9's script-entry format (`-Expect off` passes a held jump over +2%). Its `tools/regressions.json` entry is
  `subchar-held-jump` (Bentley in LS324, caps 30 and 320), with `subchar-held-jump-agent9` (LS333) and
  `subchar-held-jump-sheila` (LS306) beside it since 2026-12-14. Through the suite at 317–319 FPS: heldApex fix on +0.0%
  for both, fix off +4.5% (Agent 9, 67.53 vs 64.63) and +4.2% (Sheila, 122.28 vs 117.35), FAIL.
- **Clips** (fix on, Bentley, tap then held jump, request `20261214_071341_498`, exclusive in the main game):
  `build\gametest\done\20261214_071341_498_jolly-gauss-0dfd66\subjump_Bentley_cap30.mp4` and `..._cap320.mp4`, each
  with a `.sheet.jpg`. The same run re-checked the rebound guard (default keys read down at the launch): held 34.49
  at 318 FPS against 34.46 at 30, tapped 20.00 at both. A 3-unit difference does not show on video. The clips show the
  jump itself and the frame counter; the numbers are the proof.

## Double jumps (review 2026-12-14)

The fix as first merged boosted Sheila's double jump. Its "late jump" start (vz rising by more than half a launch
while falling) catches the double jump (286.9 up), and with the button read as held it paid the three 30 FPS kicks,
though the native double jump has no hold boost (56.0 added at 30, held or tapped; `char-sheila.md`). Measured in game
before the correction (request `20261214_182820_171`, `char_sheila.ps1 -Only double`): peak 173-193 at 318-319 FPS
against 127.6 at 30, the second jump adding 121.5 against 56.0. Corrected in `heldAt`: with the button readable, a
kick is paid only once the native boost has been seen in this jump (above ~45 FPS it starts by 0.1 s + 2 frames, before
the first 30 FPS kick at 0.133 s; below that the kick is deferred and its height made up). `tools/tests/subjump_test.lua`
has a held double jump at 0.3/0.45/0.6 s (the old code: +65 at 144 and 320, FAIL), and `tools/regressions.json` the
game check `subchar-double-jump` (`char_sheila.ps1 -Only double -Passes 2 -Regression`, `doubleAdds` within 3%).
