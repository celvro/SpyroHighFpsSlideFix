# Sheila's moves at 30 vs 320 FPS (Spyro 3)

Sheila the kangaroo as the player (`BP_CPS3339_Sheila_C`, driven by the native `SP3_CharacterComponent`), from a standstill on flat ground at the start of Sheila's Alp (LS306): walking off, top speed, stopping, turning, a side start, the tap, held and double jumps, the stomp, the kick and a running jump. Measured 2026-12-14.

## Tool

- `ue4ss/DevMods/SpyroFpsProbe/Scripts/tools/chartest_sheila.lua`: the in-game driver. It presses real keys (`lib/realkeys.lua`, posted to the game window; `lib/input.lua` cannot drive her native axes), teleports her to a start before each move and stands her still for 1.2 s. It writes one CSV row per frame: position relative to home, velocity, movement mode, yaw, keys held and the anim montage playing. `map(step, radius)` prints an ASCII floor map from `lib/ground.lua` traces, which was used to pick the starts.
- `tools/tests/game/char_sheila.ps1` (coordinator test, `-Level LS306 -Exclusive`): it gets into the level, presses Continue until she has the controller, switches the probe to `mode replay actors=off` and runs every move twice at each cap. The CSVs go to `build\chartest\sheila_<stamp>\`.
- `tools/tests/game/char_sheila_measure.ps1 -Dir <dir>`: the table below.

Her inputs: W/A/S/D is `SP3_Char_JoyL`, Space jumps (FaceD), F stomps in the air (FaceU), and LeftShift or RMB is FaceL. Her CDO: m_walkSpeed 315, MaxAcceleration 650, BrakingDecelerationWalking 150 (GroundFriction 8 and BrakingFrictionFactor 2, the defaults, so braking friction is 16). `m_jump` has m_heightMin 53.5 and m_holdForce 62.25. Gravity in her jumps is 735 /s², and a stomp falls at 2572.5 /s².

### Pitfalls the runs hit

- **Falling off the start** kills her. She respawns, and her input is dead for 20 s or more, so every move after it measures nothing. The ledge is about 560 units forward (+X) of the spawn. The flat ground runs about X −300..+500 and Y −200..+400 around the spawn.
- **A trigger beside the start** (about X −340..−150, Y +40..+110 from the spawn) hands the player back to Spyro: one frame she stops dead, a little later Spyro stands somewhere else. Each move has its own start, chosen so its path keeps clear of it, and the driver stops as soon as the player is not Sheila.
- **The second start (the next cap)** must use the first start's home: it was taken from wherever the last move left her and put the 320 run over the void. Home is kept for the whole game run.
- **A frozen game copy hung `AttachThreadInput`/`ShowWindow`**, and the script lost its whole 410 s. Exclusive tests freeze the other copies. Focusing now uses only asynchronous calls, with a 5 s limit.
- **Yaw offsets at the start do nothing**: a teleport with a different yaw leaves her facing +X and W still walks +X.
- **Input latency is three frames at every cap**: 0.1 s at 30 FPS and 0.009 s at 320. Every timing below is measured from the frame the game responded (takeoff, first move, release taking effect), not from the key, or it would mostly measure that latency. For the same reason the double jump's second press and the stomp's F land at different points of the first jump at the two caps. Those two are compared by what the press did, not by the peak.

## Results

Run `20261214_032039_167` (vsync off): copy a, cap 30 at 30.0 FPS, cap 320 at 314–319 FPS (one state sample of 179 in 21). Two passes per cap; they agree to within 0.03 units except where noted.

| Move | 30 FPS | 320 FPS | Verdict |
|---|---|---|---|
| Walk off: time from the first move to 50% / 90% of 315 | 0.233 / 0.433 s | 0.241 / 0.435 s | matches |
| Top speed (walk, side start) | 315 | 315 | matches |
| Turn (W then D): yaw by 1.4 s, slowest speed in the turn | 130.1 deg, 238 | 135.3 deg, 228 | matches within the D press's latency |
| Side start (D from rest): turned at release | 4.5 deg | 4.4 deg | matches |
| **Braking from 315: distance, time** | **10.28, 0.167 s** | **16.47, 0.172 s** | **slides 60% further** |
| Tap jump: peak, air time | 53.42, 0.767 s | 53.50, 0.770 s | matches (m_heightMin 53.5) |
| **Held jump: peak** | **117.35** | **122.35–122.50** | **+5 (4%)** |
| Double jump: vz the second jump sets, height it adds | 286.9, 56.0 | 286.9, 55.1 | matches |
| Stomp: hover, fall acceleration | 0.333 s, 2572.5 | 0.32 s, 2572 | matches (the landing speed only follows the hover height) |
| Running jump: length | 212.3 | 200.3 / 202.4 | follows the held jump (taken off with the jump held) |
| Kick: walking speed while it lasts, length | 204.75 (0.65 × 315), 0.700 s | 204.75, 0.650 s unfixed, 0.700 fixed | **fixed** (`FIX_SUBCHAR_MELEE`): phase timers ended on whole frames at 30 (Kick, below) |
| Kick end: speed after its braking frame, 0.2 s distance | 105.6, 31.97 | unfixed 196.0, 52.0; fixed 106.9, 31.2 | **fixed** (`FIX_SUBCHAR_MELEE`): one engine braking frame, 1/30 s at 30 (Kick, below) |

### Braking

Braking is the engine's own `ApplyVelocityBraking` (friction 16, deceleration 150). It brakes in sub-steps of at most 1/33 s, so at 30 FPS each frame is two 1/60 s steps of ×0.733 and −2.5: 315 → 228.5 → 165.1 → 84.4 → 41.1 → 17.8 → 0, exactly the trace. At 320 it is nearly the continuous decay. The model (the walking fix's `lib/movement.lua`, run offline) gives the measured numbers exactly:

| from | decel | 30 | 60 | 144 | 320 FPS |
|---|---|---|---|---|---|
| 315 (Sheila) | 150 | 10.28 | 12.55 | 15.32 | 16.47 |
| 268.5 (Spyro) | 100 | 8.93 | 10.88 | 13.32 | 14.27 |

So the stop distance grows with framerate for **every** walking character, Spyro included (5.3 units for Spyro at 320). `fixes/walking.lua` predicts braking with the same formula at the frame's own dt, so it keeps the high-framerate value (it only removes the float32 rounding). `sliding-walking.md`'s "braking agrees to about a unit" was measured on slower stops. Matching 30 FPS would mean braking in 1/30 s steps, holding each step's velocity for 1/30 s, in `walking.lua`'s braking branch.

### Held jump

The held jump adds 3 × m_holdForce = 186.75 to vz at both caps. At 30 it is 62.25 on each of three frames. At 320 it is 7.78 a frame (62.25 × 40 /s) for 24 frames (0.075 s). Only the timing differs. Measured from the start of the frame she left the ground in, the boost covers frames starting 0.133, 0.167 and 0.2 s at 30 FPS (centre 0.167), and 0.103 to 0.176 s at 320 (centre 0.14). With gravity g, an impulse I at time t after a launch at v0 peaks at v0²/2g + I(v0 − g·t)/g + I²/2g. With v0 = 280.44, g = 735 and I = 186.75 that gives 117.3 at t = 0.167 and 122.3 at t = 0.14, the two measured peaks. At 30 FPS the boost seems to start one frame late: it begins once the jump has run 0.1 s, and three frames of 1/30 add up to just under 0.1 in float.

That is not verified in the native code. The difference is 5 units on a 117 jump, and higher rather than lower, so nothing becomes impossible. **Fixed** by the shared sub-character held-jump fix (`FIX_SUBCHAR_HELD_JUMP`, branch `claude/jolly-gauss-0dfd66`, c79eb17, made for Bentley): in game 117.35 at 30, and 122.50 before against 117.35 after at 320 (318–319 FPS); a jump released at 0.15 s matches 30 FPS within 0.1 units.

### Kick

The kick is `m_melee`'s one attack (`Kick`: `m_timeMax` = 0.05, 0.2, 0.25, 0.15 s, `m_moveScalar` 0.65, `m_allowAir`). It is on both FaceL and FaceR, so Left Shift (VK 0xA0, as Sparx's dash uses: the generic VK_SHIFT 0x10 did nothing) and the left mouse button both kick. The mouse goes through Sparx's helper `tools/tests/game/sparx_keys.ps1` (WM_LBUTTONDOWN at the window centre). Standing, nothing this tool reads changes, since her moves play no montage the probe can see. So she kicks while walking (W from rest, the kick pressed at 0.5 s, moves `walkkick2` and `walkkicklmb2`): for as long as the kick lasts her speed is held at 0.65 × 315 = 204.75.

| Kick while walking (3 each, run `20261214_080038_699`: 320 at 318–320 FPS, then 30; vsync off; `mode replay actors=off`) | 30 FPS | 320 FPS |
|---|---:|---:|
| held at 204.75 from (s after the press) | 0.133 | 0.034–0.040 |
| held at 204.75 for (s) | 0.700 | 0.623–0.628 |
| distance 0.5 to 1.25 s | 157.25 | 153.9–155.1 |

The start is the three-frame input latency (0.1 s at 30, 0.009 at 320) plus a frame. The length is the four phase timers (0.65 s in all), each ending on the first frame at or past its time. At 30 FPS that rounds each phase up to whole frames, 2 + 6 + 8 + 5 = 21 frames = 0.700 s, while at 320 the phases end within 3 ms of their times. So unfixed, a kick at 30 FPS holds her slowed 0.050 s longer (0.700 against 0.650; the plateau figures above read 0.075 because at 320 the plateau starts after a short braking ramp), and the hit window inside it starts at 0.067 s instead of 0.05. The Shift and mouse kicks match each other at every cap. The 0.133 against 0.035 s start is input latency and is left alone.

**Fixed: `FIX_SUBCHAR_MELEE`** (`fixes/submelee.lua`). Above 30 FPS, every frame, each phase length of each of the pawn's `m_melee.m_attacks` is set so that the phase ends within half a frame of its 30 FPS end. The frame counts come from the cumulative 30 FPS boundaries, round(C_i / dt) − round(C_(i−1) / dt), so the half-frame errors do not add up over four phases. At 30 FPS or slower, and when the pawn changes, the original lengths go back. The same code runs Bentley's club (`Melee/Spin` 0.633 s at 30 against 0.604 at 320, `docs/findings/char-bentley.md`), so the fix covers any SP3 sub-character with melee attacks, but only Sheila's kick was measured with it. `lua tools\tests\submelee_test.lua` runs the real module against a model of the native timers. From 40 FPS up, every phase starts and the attack ends within a frame of 30 FPS (0.700 at 60, 120, 240, 320 and 500). At 31–33 FPS it is never further off than the engine alone.

The kick is measured from the frame her speed drops to the frame it ends. That last frame is one engine braking frame with no acceleration, at every cap (see below). Moves `walkkick3` (Left Shift) and `walkkicklmb3` (mouse), kicked at 0.4 s, 3 each. Run order 320, 120, 30 (the mouse quirk below); vsync off; `mode replay actors=off`:

| kick length (s) | 30 FPS | 120 FPS | 320 FPS |
|---|---:|---:|---:|
| fix on (`20261214_081538_938`, 120 at 119.9–120.0, 320 at 318.6–319.8) | 0.700 | 0.700 | 0.698–0.703 |
| fix off (`20261214_081539_360`, branch `claude/sheila-melee-fixoff`, never merged; 320 at 319.6–319.8) | 0.700 | 0.650 | 0.650–0.655 |

Regression: `subchar-melee` in `tools/regressions.json` is a script entry (`tools/tests/game/char_sheila.ps1 -Only walkkick3 -Passes 3 -Regression`). Script entries need `Test-Regressions.ps1` from Agent 9's branch (`claude/happy-bhaskara-0ffb9c`), not yet on main. On the runs above its lines read fix on `120 kickLength +0.0000 PASS`, `320 +0.0002 PASS` (limit a frame at the cap plus 0.001 s: 0.0093 and 0.0041), and fix off `120 -0.0500 FAIL`, `320 -0.0498 FAIL`.

Clips (`-Video`, alone in the main game, `walkkick3` once, 854x480, contact sheet beside each), in `build\gametest\done\`: fix on `20261214_082121_804_happy-dijkstra-9e08a4\sheila_cap320.mp4` (kick 0.699 s) and `sheila_cap30.mp4` (0.700), fix off `20261214_082122_216_sheila-melee-fixoff\sheila_cap320.mp4` (0.650). The 0.05 s is a few frames of the kick pose at this size: the regression line is the proof.

**The kick's end brakes one frame, fixed as at 30 FPS (`FIX_SUBCHAR_MELEE`, 2026-12-14).** While a walking kick lasts, MaxWalkSpeed is 0.65 x 315 = 204.75 (`maxws` column; nothing else reflected on `SP3_Character` changes, `kickdump`). The frame the kick ends puts 315 back. The frame after that has no acceleration (`acc` column 0), so the engine brakes for one frame (friction 16, deceleration 150), then she accelerates again. At 30 FPS that frame is two 1/60 s braking steps: 204.4 → 105.6, a loss of 98.8. At 120 it loses 28.75 and at 320 10.8, in every run.

Coverage: `FIX_BRAKING_30FPS` (branch `claude/braking-30fps`) keys on zero engine acceleration (`GetCurrentAcceleration`), not on the stick, so it would act on this frame too. But it hands back on the next frame, when acceleration returns, so it brakes the frame as 1/30 s without holding it for 1/30 s. Not measured together; `submelee.lua` handles the frame itself.

Fix (`fixes/submelee.lua`, under `FIX_SUBCHAR_MELEE`): above 30 FPS, the end is MaxWalkSpeed coming back from base x an attack's `m_moveScalar`. On the next walking frame with zero acceleration, the velocity is set to the engine's 1/30 s braking of the velocity before it (`movement.brake`). It is put back to that after every frame until 1/30 s has passed since that frame began, then she accelerates as at 30 FPS. The braking frame's own distance is not corrected ((v − v30) x dt: 0.28 units at 320, 0.6 at 120). Offline model in `tools/tests/submelee_test.lua`: at 40–500 FPS the braking frame costs 28.3–31.4 units over the next 0.5 s, against 29.7 at 30 (unfixed 24.0 at 40, 6.5 at 120, 2.3 at 320).

Measured A/B, the same moves as the kick length, vsync off, `mode replay actors=off`. Speed after the braking frame, and distance covered in the 0.2 s (six 30 FPS frames) from its start. 0.2 s because by 0.5 s she reaches a bump near home x = 0 that deflects her.

| | 30 | 120 | 320 |
|---|---|---|---|
| fix on, speed after (`20261214_083158_368`) | 105.57 | 106.58 | 106.87 |
| fix on, 0.2 s distance | 31.97 | 31.59 (−0.37) | 31.03–31.31 (−0.78) |
| fix off, speed after (`20261214_083158_771`, `claude/sheila-melee-fixoff`) | 105.57 | 177.50 | 195.97 |
| fix off, 0.2 s distance | 31.97 | 47.97 (+16.00) | 52.00–52.03 (+20.04) |

Framerates: 120 at 119.9–120.0, 320 at 317.9–319.6. The fixed speed after is 1.0–1.3 above 30 FPS because the kick's last frame ends faster at high caps (206.8 at 320 against 204.4 at 30), before this frame. Regression lines (`subchar-melee`, `kickEndDist`, limit ±2.5 units: the model is 1.4–1.75 short from walking acceleration over the longer ramp): fix on `REGRESSION 120 kickEndDist -0.37 PASS`, `320 -0.78 PASS`; fix off `+16.00 FAIL`, `+20.04 FAIL`. No `error:` lines in either `UE4SS.log`.

With `FIX_BRAKING_30FPS` too (scratch branch `claude/sheila-kick-braking-combined`, this branch plus `claude/braking-30fps` 460f80d, never merged; run `20261214_083818_642`): the two fixes do not brake that frame twice. `walking.lua` runs first and writes its velocity, then `submelee.lua` overwrites it with the 1/30 s braking of the speed before the frame. Results match this branch alone: kick 0.700 s at every cap, speed after 105.57 / 106.58 / 106.87, `kickEndDist` â0.37 at 120 (119.9 FPS) and â0.25 at 320 (319.2â319.8 FPS), PASS. `Test-Regressions -Only braking-30fps` on the same branch (`20261214_083819_032`): Spyro's stop 8.93 vs 8.93 at 320 (the stop at 318.2 FPS), PASS.

The mouse quirk: in the two runs that did cap 30 first (`20261214_075018_662`, `20261214_075658_434`), the mouse kick did nothing at 30, every pass, and then kicked at 320. With 320 first, it kicked at every cap in every run (`080038_699`, `081538_938`, `081539_360`). That points to the posted mouse message (Sparx's helper), not the framerate, so runs with the mouse do 320 first. The standing Shift kick that first did nothing used VK 0x10.


## Review fixes (2026-12-14)

- Her held double jump went far too high at high FPS once `FIX_SUBCHAR_HELD_JUMP` was merged (the fix took it for a
  new jump and added the hold boost the native double jump does not have): corrected, see `char-bentley.md`, "Double
  jumps"; regression `subchar-double-jump`.
- `fixes/submelee.lua` kept each component's original phase times by address for good; a later component at a freed
  one's address (Bentley's after Sheila's) took her kick's times, at 320 and, restored, at 30 FPS. The cache now lives
  only while its component is current (`tools/tests/submelee_test.lua`, "reused address"; the old code fails it).

- Her bounce jump (jump again right after landing: `SP3CharAbilParamsBounceJump`, far higher than the double jump) was
  never measured. Moves `bounce78/82/88` (second press at 0.78/0.82/0.88 s, held 1 s) and `bouncetap` in
  `tools/chartest_sheila.lua`, requests `20261214_184038_847` (held-jump fix on) and `184039_381` (off): peak 392.12 at
  30 and at 314-319 FPS in every run, held or tapped, fix on or off, so it has no hold boost and matches. It bounced
  from 0.013 to 0.133 s after landing at both caps; the edge of its window (`m_lateTime`) was not looked for.
  Guard entry `subchar-bounce-jump` (`bouncePeak` within 2%).
## Open

- **Braking** (above): fixed for every walker by `FIX_BRAKING_30FPS` (branch `claude/braking-30fps`, `docs/findings/braking.md`), measured on Spyro first (8.9 at 30, 14.3 before and 9.0 after at 320); Sheila is covered by the offline test only, no in-game take yet.
- **The held jump** (above): fixed by `FIX_SUBCHAR_HELD_JUMP` on `claude/jolly-gauss-0dfd66` (117.35 at both caps).
- The CSVs: `build\chartest\sheila_20261214_041504\` (gitignored).
