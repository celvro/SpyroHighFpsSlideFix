# Agent 9 (Spyro 3): basic abilities at 30 vs high FPS

Agent 9 is a Spyro 3 sub-character: `BP_CPS3342_Agent9_C` (super `BP_Base_Playable_C`), moved by the native
`SP3_CharacterComponent` (not Spyro's Blueprint movement), with a blaster (`BP_CPS3342_Agent9Gun_C`, a child actor
on the pawn's `Weapon` component). His home level is LS333 (Agent 9's Lab); he also appears in LS322, LS328, LS331
(top-down shooter, `BP_CPS3342_Agent9TopDown`), LS332 (first-person shooting challenge, `BP_CPS3342_Agent9FPS`)
and LS335, plus a rail shooter class. Only the third-person character in LS333 is measured here.

## Settings (read in game, LS333)

CMC: MaxWalkSpeed 275, MaxAcceleration 2000, BrakingDecelerationWalking 150, GroundFriction 8, BrakingFrictionFactor
0.5 (separate braking friction), JumpZVelocity 207 (242.48 once a jump starts: sqrt(2 * 735 * `m_jump.m_heightMin`
40)), GravityScale 0.75 (735), RotationRate yaw 720. `SP3_CharacterComponent`: `m_autoStrafe` true, `m_walkSpeed` 275,
gun `m_aimOffset` (0, -150), `m_aimInterp` (7, 0.85). Follow camera `m_rotSpeedH` 210.

Gun launcher (`SP3_ProjLauncherComponent` "ProjLauncher" on the gun): `DelayTimes` (0, 0, 0.33), `Automatic` true,
`ProjClass` `BP_CPS3342_Agent9GunProj_C` (its `SP3_ProjectileMovementComponent`: InitialSpeed 1000, no gravity).

## How he is driven

Agent 9 reads the native `SP3_Char_*` input axes (`DefaultInput.ini`): JoyL = WASD/arrows, FaceD = Space (jump),
FaceL = LShift/RMB, FaceR = LMB, FaceU = F/LeftControl, Trig1L/R = Q/E, Trig2L = 2, Trig2R = X, JoyR = the mouse
(raw input). The probe's `lib/input.lua` (Blueprint input-component events) cannot drive him and replays cannot
either, so the test posts real WM_KEYDOWN/UP messages to the game window:

- `tools/tests/game/char_agent9.ps1 [-Caps 30,144,320] [-Only <phases>] [-Regression] [-Map]`: in LS333, builds the
  probe's sky test room (`tools/testroom.lua`, the lab is narrow walkways over water: the first run walked off one and
  drowned), puts Agent 9 on it and plays one fixed key schedule per cap, recording every frame with
  `char_agent9.lua` (position, velocity, movement mode, yaw, control and camera rotation, shots from a hook on the
  gun's `OnSpawnProj` handler, the newest projectile's position, the anim instance's `BaseState`/`BaseSubState`/
  `BaseInput`). After the high caps it records 3 s uncapped standing still, the spot's own ceiling.
- `tools/tests/game/char_agent9_compare.ps1 -Dir build\char_agent9\<stamp>`: per phase, one column per run.
- Posted left-mouse messages fired the gun on a game copy but **not in the main game**, so the schedule fires with X.
  F is a **toggle** into free look: the schedule sends it twice. Mouse aim (raw input) is not tested.

## Results (2026-12-14, test `20261213_221457_669`, `build\char_agent9\20261214_003617`)

Vsync off, probe in `mode replay actors=off`, run on game copy a (low graphics; the request was `-Exclusive`
without `-Main`, so the other games were frozen). Framerate reached: 30.0; 144.0; **308.4 mean, 266.7 5th
percentile at cap 320**. The 320 shortfall was not split at the time; later runs record the uncapped ceiling at
the same spot (below).

| ability | 30 | 144 | 320 (308) | verdict |
|---|---|---|---|---|
| walk off: t90 / distance in first 0.5 s | 0.133 s / 122.9 | 0.125 / 119.4 | 0.124 / 117.9 | engine integration, see below |
| top speed (walk, back, strafe Q/E, sideways A/D) | 275 | 275 | 275 | matches |
| stop from 275: time / slide | 0.167 s / 8.8 | 0.160 / 13.2 | 0.166 / 14.2 | engine integration, see below |
| tapped jump (80 ms): rise / air time | 40.00 / 0.700 | 40.00 / 0.673 | 40.00 / 0.670 | matches (air time within a 30 FPS frame) |
| held jump (0.8 s): rise / air time | 64.63 / 0.900 | 66.83 / 0.909 | 66.12 / 0.899 | **+2.2 / +1.5 units (2-3%)**, open |
| running jump: air distance | 247.2 | 250.0 | 248.4 | the held-jump difference |
| fire tap: shots per press | 1 | 1 | 1 | matches |
| **held fire (X, 3 s): gap between shots** | **0.367 s** | **0.340** | **0.335** | **about 9% faster, fixed** |
| projectile speed | 1000.4 | 1001.0 | 996.4 | matches |
| free look (F) keyboard turn | 183.0 deg/s | 183.1 | 183.3 | matches |
| Q / E | strafe sideways at 275, no turn | same | same | matches |
| 2 (Trig2L) | nothing | nothing | nothing | - |

There is no first-person or turret mode in his third-person play: F switches the camera into free look, in which A/D
turn him at 183 deg/s and X still fires.

### Held fire (fixed: `fixes/sp3gun.lua`, `FIX_SP3_GUN_RATE`)

A held trigger fires, waits `DelayTimes.Z` (0.33 s) counted in whole frames, and fires a frame after the wait ends,
so the gap is ceil(0.33 / dt) * dt + dt: 11 frames at 30 (0.367 s), 0.340 at 144, 0.334 at 320. The fix sets
`DelayTimes.Z` every frame above 30 FPS to gap30 - 1.5 dt, which lands the gap within half a frame of the 30 FPS
one; gap30 comes from the launcher's own delay, so another gun keeps its own 30 FPS rhythm. At 30 FPS or below
the original delay is put back. The launcher is looked up through reflected properties (`pawn.Weapon.ChildActor.
ProjLauncher`) every 60 frames; a pawn without one (Spyro) costs a property miss every 60 frames.

Verified (2026-12-14, test `20261214_003804_761`, main game, vsync off, fix on): held fire 0.367 s at 30 and 0.367
at 320 (299 FPS reached in that phase), 9 shots in 3 s at both; walking with fire and the free-look shots 0.367 /
0.366. The 320 run reached 306.4 FPS mean (259.1 5th percentile); the same spot standing uncapped reached 370 mean,
386 median, so the shortfall is the run's own load (recording every frame, key posting), not the level.

### Held jump (open)

Holding jump adds a boost from about 0.1 s after takeoff (per-frame vertical speed, `scratchpad boost.ps1`-style
analysis of the same runs):

| cap | boost start after takeoff | length | net vz gain rate | vz gain | height at start / end |
|---|---|---|---|---|---|
| 30 | 0.133 s | 0.100 s (3 frames) | +315 /s | +31.5 | 25.8 / 43.6 |
| 144 | 0.111 s | 0.076 s (11 frames) | +640 /s | +48.9 | 22.4 / 36.9 |
| 320 (308) | 0.104 s | 0.075 s (23 frames) | +603 /s | +45.4 | 21.1 / 35.6 |
| 320 (311, vsync on, provisional run) | 0.106 s | 0.075 s | +725 /s | +54.5 | 21.5 / 36.0 |

The boost seems gated by height above the takeoff point (starting at ~21 units, ending by ~36), which a 30 FPS frame
overshoots, but the force is not one per-second constant: 315/s net at 30 and 600-725/s at high caps, varying
between two runs at the same cap. The parameters are native (`SP3CharAbilParamsJump`: `m_heightMin`, `m_holdForce`,
`m_holdRange`, `m_lateTime`, `m_inheritVelH/V`, `m_inheritOnlyForward`, `m_gravityScalar`, `m_fallFriction`) and
shared by every Spyro 3 sub-character, so the formula needs the native jump code (decrypted exe, `build\exe\
decrypted.exe`). Not fixed.

The running held jump varies more between runs: in the fixed run (`20261214_003804_761`, 311 FPS in that phase) it rose
80.3 units with 1.001 s of air and 271.3 of air distance, against 64.6 / 0.900 / 247.2 at 30 and 66.1 at 320 in the
unfixed run; the standing held jump rose 67.3 (30: 64.6). The gun fix does not touch the jump (it only writes
`DelayTimes`), so this is the same open boost, landing differently from run to run.

The same boost (the same total, arriving earlier at high FPS) was found on Bentley. One shared fix for every Spyro 3
sub-character is owned by Bentley's session (2026-12-14), which will check it on Agent 9 too; there is no separate
Agent 9 jump fix.

### Walk-off and stop (engine, not Agent 9)

From 275 the 30 FPS stop takes 5 frames (275, 143.6, 72.9, 34.9, 14.4, 0) and slides 8.8 units; at 144-320 the slide
is 13.2-14.2. The walk-off is ~5 units ahead at 30 after 0.5 s. Both come from the engine's per-frame integration
(braking friction ~16 applied in substeps of at most 1/33 s, then the move made with the end-of-frame velocity),
which every walking character shares. Spyro's own walking is corrected by `fixes/walking.lua`; this braking is
smaller (0.2 s) and was left alone.

## The Professor report

Reported: "agent 9 kept his running animation while talking to the professor".

`tools/tests/game/char_agent9_professor.ps1 [-Caps 30,320] [-Ways release,hold]` puts Agent 9 300 units from
`BP_LS333_TheProfessor_C` on dry ground facing him, holds W until the text box (`UI_Dialogue_C`) opens, then either
lets go (release) or keeps W down 3 s more (hold), and pages the box away with Enter; it records `BaseState`,
`BaseInput` and the CMC velocity every frame, paused frames included. None of the ability runs above pressed a
movement key while a box was open.

First run (2026-12-14, `20261213_221044_951`, copy d, vsync off): no conversation. The spot on the straight line
from the Professor back to Agent 9's start was water (ground z 11; Agent 9 drowned, `Death/Drown`), so the script
now scans every 10 degrees for a dry ray.

Second run (`20261213_225015_165`, copy a, vsync on, 268-277 FPS at cap 320): the spot was dry, but Agent 9 walks
along the **camera's** forward, and setting his yaw or the control rotation does not turn the camera; he walked off
along the camera's 180 deg into the water and drowned, and W moved him in none of the later runs. The script now puts
him on the camera's own line behind the Professor (`A9.profSpot`), turns the camera with free look onto the nearest
dry ray when that line is wet, and stops after a death. Third and fourth runs (`20261214_003715_458`, copy d, vsync
off; `20261214_004957_202`, copy a, vsync on): no ground under the Professor, a bug in the test: `A9.profSpot` read
`pawn` and `pc` as globals, which exist only in the probe's eval environment, so every trace had no world context. The fix mod's NaN animation-speed guard healed the Professor twice as
LS333 loaded in that run (`BP_LS333_TheProfessor_C`, animation speed not a number).

Fifth run (`20261214_022636_178`, copy a, vsync on, 248-258 FPS at cap 320): placed on dry ground at last, but no text box
was seen. The Professor is quest-driven (`Agent9FoyerNpc`, a `QuestMobileDenizenController`, press-to-talk:
`BP_PressToTalk`), so walking into him starts nothing: talking is Triangle, `SP3_Char_FaceU` = F or LeftControl. In the
first 30 FPS run Agent 9 walked 238 units and stopped about 100 units short of him with W still held, and in every later
run W did not move him: what the drowned runs showed too. `A9.talking` also kept the first `UI_Dialogue_C` it found
even when closed, so a later box would never have been seen. The test now taps LeftControl within 200 units while he
still runs, searches for an open box again whenever the cached one is shut, and lists the visible widgets when none
opens.

Sixth run (`20261214_032713_468`, copy c, vsync off, 290 FPS at cap 320): LeftControl, like F, toggles **free look**
(`BaseState` FreeLook), in which W only pitches the camera: that is why W "stopped moving him" after every earlier
first run. In the one run that left free look (the press toggled it off), he ran at the Professor with W held,
**stopped by himself ~100 units from him at 30 FPS, turned to face him, and the box opened 1.0 s later**: the
conversation starts on approach (the first run of the fifth test stopped at the same distance; the box check missed
it). From the stop on, speed 0 within a frame, `BaseState` Locomotion, `BaseInput` (0, 0), which reads (0, 0) while
he runs too, so it is not the locomotion's speed. The test now presses no talk key, leaves free look before each run,
and records the gap between his two foot bones every frame (the pose: a run cycle swings it), with `-Video` for a clip.

## Regression and clip

`tools/regressions.json` entry `sp3-gun` is the first **script entry** (`tools/Test-Regressions.ps1` runs a script
and reads its `REGRESSION <cap> <check> <value> <limit> PASS|FAIL <note>` lines, for what replays cannot drive):
`char_agent9.ps1 -Only firehold -Regression` holds X for 3 s at each cap and judges the gap against the 30 FPS run,
within 0.010 s. Unfixed (the run above): **FAIL** at 144 (-0.026 s) and 320 (-0.032 s). Fixed: the gap matched to
within 0.001 s at 320 in `20261214_003804_761`. Through the suite
(`tools\Test-Regressions.ps1 -Only sp3-gun`, test `20261214_003956_424`, main game, vsync off): **PASS**, +0.000 s,
9 shots vs 9, at 314.1 FPS mean (287.4 5th percentile; uncapped standing ceiling there 331 mean, 341 median).

Clip (2026-12-14, test `20261214_022045_782`, main game alone, vsync off, fix on, held fire 3 s): 30 FPS and cap 320
(270.6 FPS mean while OBS recorded; held-fire gap 0.367 / 0.366, 9 shots each), in
`build\gametest\done\20261214_022045_782_happy-bhaskara-0ffb9c\`: `a9_run1_cap30.mp4`, `a9_run2_cap320.mp4` (each with
a `.sheet.jpg`), side by side `a9_firehold_sbs.mp4` and `a9_firehold_sbs.sheet.jpg`. The clip is queued with `-Video`
(an alias of `-Clip`) so the coordinator closes the copies' games first (OBS cannot tell their windows apart).

Seventh run (`20261214_035240_189`, copy a, vsync on; feet = `L_ankle`/`R_ankle`): **30 FPS, release**: the box opened
1.81 s after W; speed 0 from the stop, and the ankle gap swung **19.4 units while running** (11.4..30.9, 1.5-1.0 s before
the box) against **0.0 from 0.5 s into the conversation** (17.6 throughout): a still pose, no run cycle, at 30 FPS. No
later run in the same game opened a conversation (one got within 33 units of him), so the Professor's talk starts once
per level load: each cap and way is now its own test (`-Caps 320 -Ways release [-Video]`, and so on).

**Cap 320, release, vsync off, with a clip** (`20261214_045001_368`, main game alone): the box opened 1.72 s after W;
speed 0 from the stop; ankle gap swing **22.1 running** (9.3..31.4) against **0.0 talking** (17.7 throughout), the same
still pose as at 30. The clip (`build\gametest\done\20261214_045001_368_happy-bhaskara-0ffb9c\a9_prof_release_cap320.mp4`
and `.sheet.jpg`) shows him standing, blaster held, through all three lines. Framerate reached: **219.7 FPS mean**
(178-244 per second), with OBS recording in the lab itself (the test-room clip run reached 271 with OBS, the room
alone 330-386 uncapped); the runs queued without video measure it without OBS. Not reproduced so far.

**30 FPS, hold** (`20261214_045001_608`, copy a, vsync off; W kept down 3 s into the talk): box at 1.81 s, speed 0,
ankle gap swing 19.4 running against 0.0 talking. Still pose.

**Cap 320, hold** (`20261214_045001_518`, main game alone, vsync off, no OBS: **268.0 FPS mean**): box at 1.64 s, W
held 3 s into the talk, speed 0, ankle gap swing 22.1 running against 0.0 talking. Still pose.

Why that run reached 268, not 320: LS333's own ceiling, standing at its start with the probe in `mode off` and no
cap, is **301 FPS**, game-thread bound (level ranking, `docs/findings/frame-rate-ceiling.md`). This run had the probe in
`mode replay actors=off` plus this test's per-frame recorder, and by phase it reached 239 walking in (7 frames over
8 ms), 269 talking and 278 after the talk. The walk-in hitches were the test's own text-box check (a `FindAllOf
("UI_Dialogue_C")` once a second while no box was up, a whole object-array walk). The check now takes the box from
`NotifyOnNewObject`, and the probe runs in `mode off` (the recorder is its own game-thread loop, so it still
records); the vsync-on run is the first with both. The still pose does not depend on the framerate reached: the same
0.0 swing at 30, 220 and 268.

**Cap 320, release, vsync on** (`20261214_045001_694`, main game alone, probe `mode off`, the text box from
`NotifyOnNewObject`: **290.2 FPS mean**, against LS333's 301 standing ceiling): box 1.31 s after W, speed 0, ankle gap
swing **22.5 running** (9.3..31.8, 239 frames over 200 speed) against **0.1 talking** (17.6..17.7). Still pose.

### Professor report: not reproduced

| run | cap (reached) | vsync | W | running swing | talking swing |
|---|---|---|---|---|---|
| `035240_189` | 30 | on | release | 19.4 | 0.0 |
| `045001_608` | 30 | off | hold 3 s | 19.4 | 0.0 |
| `045001_368` (clip) | 320 (220, OBS) | off | release | 22.1 | 0.0 |
| `045001_518` | 320 (268) | off | hold 3 s | 22.1 | 0.0 |
| `045001_694` | 320 (290) | on | release | 22.5 | 0.1 |

In every case the conversation starts on approach about 100 units from the Professor, Agent 9 stops within a frame,
turns to him and stands in a still pose for the whole talk, at 30 and at 220-290 FPS, vsync on and off, W let go or
held. The report's conditions must differ: the first meeting as the level opens, coming in from a jump or a charge,
another of the Professor's spots (he teleports between several), or a later conversation in the quest. Those need a
hand take or the player's own description of what they were doing.
