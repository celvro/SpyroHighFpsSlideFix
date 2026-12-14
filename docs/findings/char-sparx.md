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
| `SP3_Char_FaceD` | Space | nothing seen |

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
| **held fire, shot spacing** | **0.1667 s (5 frames, 6.0/s)** | **0.1250 / 0.1246 s (8.0/s)** | **33% more shots** (`CHECK` −25%, FAIL) |
| slow taps (every 0.5 s) | 1 shot each | 1 shot each | match |
| **fast taps (every 0.1 s)** | **5 of 10 fire** | **7 of 10 fire** | follows from the shot spacing |
| facing (mesh yaw) | did not follow movement | same | not covered: aiming probably needs the mouse or right stick |

Input latency: a posted key takes effect about 2 frames later, 67 ms at 30 FPS against a few ms at 320. That
shifts where the distance falls between a hold and the coast after it. It does not change the total.

Framerate: the 320 cap was not reached (286–298 FPS full script, 241–266 FPS with held fire and 40–56
projectiles alive), with the probe's lightest mode on. The game copies were frozen (`-HighCap` runs in the main
game alone). The shot gap does not depend on reaching 320 (it shows from 60 FPS up, see the cause below); the
power-up run (`char_sparx.ps1` now samples the CPU every other process used during each run) records what else
ran.

## The shot: why it fires faster

The spacing matches **(ceil(m_cycleDelay / dt) + 1) frames**. The delay is counted in whole frames, and the shot
comes one frame after it runs out:

- 30 FPS: ceil(0.12 / 0.0333) = 4, plus 1, gives 5 frames = 0.1667 s (measured 0.1667).
- 226 FPS: ceil(0.12 / 0.00442) = 28, plus 1, gives 29 frames = 0.128 s (measured 0.127).
- 298 FPS: ceil(0.12 / 0.00336) = 36, plus 1, gives 37 frames = 0.124 s (measured 0.1250, vsync off).

So the rate grows with the framerate towards 1 / 0.12 = 8.3 shots a second. The same rule predicts:

- the 0.5 s weapons: 0.533 s at 30 against 0.503 at 320;
- the Sweeper (`m_cycleDelay` 0): one shot **every frame**, so 30 a second at 30 FPS and one per frame uncapped.

Power-up measurements: pending (`-Powerups Sweeper,Rocket,Ricochet`, queued 2026-12-13 22:22).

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
check: `char_sparx.ps1`'s `CHECK` lines (exit code), listed in `tools/regressions.json` as `sparx-shot`; it fails
with the fix off (−25%) and passes with it on.

## Not covered

- The other three Sparx levels. They use the same component; Starfish Reef has its own Blueprint
  (`BP_CPS3344_Sparx_Underwater`).
- Enemies and bosses of the Sparx levels (crawdads, the King Crawdad), and the shield power-up.
- Facing and aiming. With keys only, the mesh yaw did not follow movement.
