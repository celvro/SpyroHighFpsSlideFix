# Sparx the dragonfly: the top-down shooter levels (Spyro 3)

Spyro 3 has four Sparx levels, all played top-down as `BP_CPS3344_Sparx_C` (`_Underwater_C` in Starfish Reef):
LS309 Crawdad Farm, LS318 Spider Town, LS327 Starfish Reef and LS336 Bugbot Factory. Everything here was measured
in **LS309 Crawdad Farm**, the first one, on 2026-12-13, at cap 30 against cap 320.

## Tools

- `tools/tests/game/char_sparx.ps1`: the game-test script. Queue it with
  `tools\Request-GameTest.ps1 -Script tools\tests\game\char_sparx.ps1 -Level LS309 -HighCap [-Arguments ...]`.
  A restart straight into LS309 comes up with Sparx already the pawn, and the runs here never needed the opening
  conversation pressed through. The script still runs `settle` and taps a real Space until the pawn is Sparx.
  It runs the probe in `mode replay actors=off` at every cap (full mode costs ~40 FPS) and prints a `CHECK` line per
  high cap: the held-fire spacing against 30 FPS. It exits non-zero when that spacing is more than 4% off.
  Options: `-Caps 30,320`, `-Repeat n`, `-Powerups Sweeper,Rocket,Ricochet` (pick each up, then hold fire),
  `-SkipFull`, `-InfoOnly`. The CSVs and component dumps are copied into `build\sparx\`.
- `ue4ss/DevMods/SpyroFpsProbe/Scripts/tools/sparxtest.lua`: loaded through `eval require("tools.sparxtest")`.
  It is not in `main.lua`. It registers the probe command `sparx info|home|powerup <Name>|run`. `run` puts Sparx
  back on the start spot, plays a fixed key script on game time and returns a summary. It also writes one CSV row
  per frame (position, speed, mesh yaw, projectiles alive and spawned) to `sparx_<label>_<cap>_<stamp>.csv`.
- `tools/tests/game/sparx_keys.ps1`: the key helper `sparxtest.lua` starts with `io.popen`. It posts
  `WM_KEYDOWN`/`WM_KEYUP` and left-mouse `WM_LBUTTONDOWN`/`UP` to this game copy's window, and brings the window to
  the front first.

### Why real keys

The probe's `lib/input.lua` events did nothing to Sparx: he moved 0 units and fired 0 shots over the whole script
(first run, 2026-12-13 20:59). The controller only has `CharacterInputComponent_Spyro`. Sparx, like the other
Spyro 3 sub-characters (`docs/probe.md`), reads native input axes from `DefaultInput.ini`:

| axis | key | does |
|---|---|---|
| `SP3_Char_JoyL_X/Y` | WASD | move |
| `SP3_Char_FaceR` | left mouse | shoot |
| `SP3_Char_FaceL` | Left Shift | dash |
| `SP3_Char_FaceD` | Space | fires the power-up weapon (nothing without one) |
| `SP3_Char_Trig2R` | X | fires the default shot, like the left mouse button |

Posted keys only reach the game when its window has the focus. The helper takes the focus (AttachThreadInput, an Alt
tap, SetForegroundWindow) and every run so far reported `window focused true`. Keyboard input is digital, so
half-stick moves are not covered.

## Sparx's tuning (live `SP3_SparxComponent` dump)

- Movement: `m_moveSpeed` 285, `m_dashSpeed` 428, `m_rotInterp` (15, 0.75, 1200), `m_rotQuantize` 45, `m_joyMin` 0.1.
- CMC: Walking, `MaxWalkSpeed` 285, `MaxAcceleration` 5000, `BrakingDecelerationWalking` 5000.
- Weapons, `m_attack.m_level[1..5]`:

  | level | weapon | `m_cycleDelay` | ammo |
  |---|---|---|---|
  | 1 | default shot `SparxProjDefault`, speed 500, `m_lifetime` 1.8 | 0.12 s | unlimited |
  | 2 | Sweeper | 0 | 300 |
  | 3 | Rocket | 0.5 | 9 |
  | 4 | Sea Mine | 0.5 | 9 |
  | 5 | Ricochet | 0.5 | 9 |

  All five weapons are automatic (`m_automatic`). A power-up (`SP3_SparxPowerup`, `m_level` 1 for the Sweeper) sets
  the weapon when Sparx touches it. LS309 places 11 `BP_SparxPowerup_Controller` and one Rocket power-up.

Projectiles are pooled. A spent one is parked at the world origin and reused, never destroyed.

## Measured: LS309, vsync off (2026-12-14 00:40, main game, `-HighCap`, test 20261213_222250_211, fix off)

Vsync off in every run (`result.json`: `vsync off`, `vsyncSet console, reads 0`). The probe ran in `mode replay
actors=off`. Two passes per cap; the 30 FPS passes repeated each other exactly. The 320-cap passes reached **298
and 286 FPS** (frames / game time). An earlier set with vsync on (2026-12-13 22:19, 226–234 FPS) gave the same
verdicts.

| ability | 30 FPS | 320 cap (286–298 FPS) | verdict |
|---|---|---|---|
| top speed, every direction and the diagonals | 285 | 290–292 (from positions over uneven frame times; the CMC's own is 285) | match |
| distance for a 0.8 s key hold, hold plus coast | 205.1 + 19.0 = 224.1 | 219 + 5 = 224 (±1) | match; the split differs by input latency |
| reaching speed / stopping | t90 0.133 s / stopped 0.100 s after release | 0.062 s / 0.037 s | match: both are 5000 u/s², one frame at 30, plus 2 frames of input latency |
| reversing (D then A) | 148.1 + 121.8 | 162 + 144 | follows the input-latency split above |
| dash (Left Shift) | 428 for 0.100 s, 42.9 units above 300 u/s | 429–433 for 0.105–0.109 s, 42.2–44.6 units | match |
| Space while moving | nothing | nothing | match |
| projectile speed | 499.7 | 499.9–500.0 | match |
| projectile flight before it is parked | 1.40 s | 1.43 s | match (one frame later) |
| projectile flight on open ground (power-up runs, nothing in the way) | 1.800 s, 404 units from where it was first seen | 1.84 s, 420 units | match: `m_lifetime` 1.8; the probe first sees a shot one frame after launch, 16.7 units out at 30 against 2 at 250, about the size of the gap (16 units, 0.04 s) |
| **held fire, shot spacing** | **0.1667 s (5 frames, 6.0/s)** | **0.1250 / 0.1246 s (8.0/s)** | **33% more shots** (`CHECK` −25%, FAIL) |
| slow taps (every 0.5 s) | 1 shot each | 1 shot each | match |
| **fast taps (every 0.1 s)** | **5 of 10 fire** | **7 of 10 fire** | follows from the shot spacing |
| facing (mesh yaw) | did not follow movement | same | not covered: aiming probably needs the mouse or right stick |

Input latency: a posted key takes effect about 2 frames later, 67 ms at 30 FPS against a few ms at 320. That
shifts where the distance falls between a hold and the coast after it. It does not change the total.

Framerate: the 320 cap was not reached (286–298 FPS full script, 241–266 FPS with held fire and 40–56
projectiles alive), with the probe's lightest mode on and the game copies frozen (`-HighCap` runs in the main
game alone). `char_sparx.ps1` now samples the CPU every other process used during each run: 1.5–5% of the machine
in every later run, so the shortfall is not other programs. One later run (20261214_004723_945) reached only 187
FPS (full script) and 154–166 (held fire) with the same 4–5% from others, while the runs either side of it reached
253–301; that one is unexplained. The shot comparison does not depend on reaching 320: the gap shows from 60 FPS
up (see the cause below), and the fixed spacing held from 154 to 301 FPS.

## The shot: why it fires faster

The spacing matches **(ceil(m_cycleDelay / dt) + 1) frames**. The delay is counted in whole frames, and the shot
comes one frame after it runs out:

- 30 FPS: ceil(0.12 / 0.0333) = 4, plus 1, gives 5 frames = 0.1667 s (measured 0.1667).
- 226 FPS: ceil(0.12 / 0.00442) = 28, plus 1, gives 29 frames = 0.128 s (measured 0.127).
- 298 FPS: ceil(0.12 / 0.00336) = 36, plus 1, gives 37 frames = 0.124 s (measured 0.1250, vsync off).

So the rate grows with the framerate towards 1 / 0.12 = 8.3 shots a second. The same rule predicts:

- the 0.5 s weapons: 0.533 s at 30 against 0.503 at 320;
- the Sweeper (`m_cycleDelay` 0): one shot **every frame**, so 30 a second at 30 FPS and one per frame uncapped.

Power-ups (2026-12-14, main game, `-HighCap`, vsync off; fix on 03:49, test 20261214_034907_779; fix off 04:40, test
20261214_043837_684 from a scratch checkout with `FIX_SPARX_SHOT_RATE = false`;
`char_sparx.ps1 -SkipFull -Powerups Sweeper,Rocket,Ricochet -PowerupScript special`). The probe spawns the
power-up 120 units left of the start and Sparx walks into it with a real A key; the HUD then shows the weapon and
its ammo. Spawned on top of him, it is never picked up (no overlap begins). The left mouse button still fires the
default shot after a pickup; **Space** fires the power-up weapon. The `special` script holds Space, F, E, Q and X
for 1.5 s each:

| weapon (button) | 30 FPS | 320 cap, fix off (144–153 FPS) | 320 cap, fix on (153–163 FPS) |
|---|---|---|---|
| Sweeper (Space), 1.5 s held | 44 shots, every 0.0333 s | **176 shots, every 0.0083 s (4x)** | 45 shots, every 0.0333 s |
| Rocket (Space) | 3 launches of 3 rockets, every 0.533 s | 3 launches, every 0.5125 s | 3 launches, every 0.535 s |
| Ricochet (Space) | 3 launches of 3, every 0.533 s | not run | 3 launches, every 0.533 s |
| default shot (X) | every 0.1667 s | every 0.129–0.131 s | every 0.165–0.169 s |
| F, E, Q | nothing | nothing | nothing |

The Sweeper (`m_cycleDelay` 0) is the worst case unfixed: a shot every frame or two. Sea Mine (level 4) was not
picked up; its delay is the same 0.5 s as the Rocket's and Ricochet's. Both runs reached
only 144–163 FPS at the 320 cap, with other processes at 3–5% of the machine, as in run 20261214_004723_945
(also `-HighCap`); the other `-HighCap` runs reached 286–301. Not explained.

## Fix: `fixes/sparxshot.lua` (`FIX_SPARX_SHOT_RATE`)

Each weapon has a 30 FPS spacing, T30 = (ceil(d · 30) + 1) / 30. While a frame is shorter than 1/30 s, the fix
writes d' = T30 − 1.5 · dt into each weapon's `m_cycleDelay`, so that (ceil(d' / dt) + 1) · dt lands on T30
within half a frame. dt is a running average (weight 0.1), and a delay is only rewritten when it moves by more
than 0.5 ms. At 30 FPS and below, and on an error, the original delays are put back. The originals are read the
first time a component is seen. A component whose delays no longer hold the last written values is a new one, and
its delays are read again.

Status: **verified** 2026-12-14 00:43 (test 20261214_004100_211, main game, `-HighCap`, vsync off, fix on, 2 passes
per cap):

| | 30 FPS | 320 cap, pass 1 (287 FPS) | 320 cap, pass 2 (301 FPS) |
|---|---|---|---|
| held fire, shot spacing | 0.1667 s, 12+1 shots in 2 s | 0.1666 s, 12+1 | 0.1661 s, 13+0 |
| fast taps (every 0.1 s) | 5 of 10 fire, [1 0 1 0 …] | 5 of 10, same pattern | 5 of 10, same pattern |
| slow taps | 1 each | 1 each | 1 each |
| `CHECK` | | −0.1% PASS | −0.4% PASS |

Unfixed in the same conditions (the measured table above): 0.1250 / 0.1246 s, fast taps 7 of 10. Regression
entry `sparx-shot` in `tools/regressions.json` (a script entry since 2026-12-14: `char_sparx.ps1 -Regression` in LS309 writes
one `shotSpacing` line per high cap, limit 4%). Through the suite 2026-12-14: fix on −0.1% (0.1666 s), fix off −25.0%
(0.1251 s), both at 308 FPS, this level's own ceiling with the test running (286–301 above).

Video (2026-12-14, `char_sparx.ps1 -SkipFull -Clip '<label>'`, queued `-Exclusive -Level LS309`; Sparx steps left
onto open ground, then holds fire 5 s, lets go 1 s, holds 2 s; the shots stream to the right). Each clip has a
contact sheet beside it (`.sheet.jpg`):

| clip | fix | framerate reached | held-fire spacing | file |
|---|---|---|---|---|
| 30 FPS | on | 30 | 0.1667 s | `build\gametest\done\20261214_022530_721_great-leavitt-abae55\sparx_fire_cap30.mp4` |
| 320 cap | on | 230 (OBS recording) | 0.1660 s | `build\gametest\done\20261214_022530_721_great-leavitt-abae55\sparx_fire_cap320.mp4` |
| 320 cap | off | 280 (OBS recording) | 0.1254 s | `build\gametest\done\20261214_012301_936_great-leavitt-fixoff\sparx_fire_cap320.mp4` |

The fix-off clip ran from a scratch checkout of this branch with `FIX_SPARX_SHOT_RATE = false`. At 854x480 the
difference shows as tighter spacing between the bolts in the fix-off clip (63 units apart against 83).

Why the 320-cap clips fell short (both: main game alone, `-Exclusive` with the copies' games closed, vsync off,
the main game's own graphics settings, probe `mode replay actors=off`, OBS recording, other processes 2.5–2.7% of
the machine with OBS the largest at 0.6–0.8%):

- 320 cap, fix on, 230 FPS: the last of six runs in one game session (Sweeper and Rocket pickups at 30 and 320
  before it). The same script in the same game without OBS just before reached 253 and 254, so OBS cost ~23 FPS here.
- 320 cap, fix off, 280 FPS: the first run in a fresh game. The same fire script without OBS reached 254–256 FPS
  late in a session, after four full-script runs (fix off, 00:42; fix on 241–266, 00:43). So a fresh game most likely
  runs this script faster (not measured head to head), and OBS costs less than that difference.
- The fix itself costs nothing measurable. Fix off against fix on, no OBS, same script and conditions: full
  script 298 / 286 FPS against 287 / 301; held fire 254–256 against 241–266 and 253–254. `sparxshot.lua` reads five
  floats a frame and writes only when the smoothed delay moves by more than 0.5 ms.
- The 320 cap itself is not reached in LS309 with the probe loaded, OBS or not (286–301 FPS at best, see
  Framerate above).

## Not covered

- The other three Sparx levels. They use the same component; Starfish Reef has its own Blueprint
  (`BP_CPS3344_Sparx_Underwater`).
- Enemies and bosses of the Sparx levels (crawdads, the King Crawdad), and the shield power-up.
- Facing and aiming. With keys only, the mesh yaw did not follow movement.
