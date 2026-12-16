# Dino Mines falling rocks

**Symptom** (found by the step scanner, `docs/scanners.md`; not reported by a player): the rocks that drop
in the Dino Mines tunnel section fall about ten times faster at 320 FPS than at 30.

**Cause** (Blueprint `/LS332_DinoMines/Blueprints/BP_CES3332_FallingRock_Base`, read with
`AssetDump --code`):

- The level `LS332_holiday_swimming_challenge` places 15 rocks (`BP_LS_332_FallingRocks_Blueprint*`) and four
  `BP_LS_332_FallingRockManager*` trigger boxes. Spyro entering a manager calls each of its rocks'
  `TriggerAvalanche` (manager ubergraph 438 and 1026, 0.2 s apart).
- `TriggerAvalanche` (ubergraph 899) shows the rock 400-600 units above where it was placed, spawns the
  avalanche effect and plays `Timeline_0` (7 s) from the start.
- Every timeline update (ubergraph 355) compares the rock's Z with its manager's and, while it is above,
  does `DefaultSceneRoot.K2_AddRelativeLocation((0, 0, -13))`: a fixed 13 units **per tick**. Once it is
  below, it explodes (`doExplode`: hidden, explosion effect, landing sound).
- A rock touching Spyro calls `TunnelManager.Reset` (ubergraph 1842): the tunnel section starts over.

**Measured** (probe `tickwatch`, 2026-12-13, Spyro standing 800 units away, the rock's own
`TriggerAvalanche` called, tests `20261213_015658_625` and `_829`):

| cap | fps | ticks moving | fall | time falling | speed |
|---|---|---|---|---|---|
| 30 | 30.0 | 76 | 988 | 2.53 s | 390 u/s |
| 320 | 314 | 76 | 988 | 0.24 s | 4049 u/s |

Same 13 units per tick and the same 76 ticks, so the same drop height, but at 314 FPS it lands in a tenth of
the time. The fall is the hazard's warning: at 30 FPS a rock takes ~2.5 s to come down, at high framerates it
is on the ground before Spyro can react to the avalanche.

**Fix** (`fixes/rockfall.lua`, `FIX_FALLING_ROCKS`): hooks `Timeline_0__UpdateFunc` (level content,
`lookup.hookLevelFunction`). The hook runs after the body, so when the body moved the rock (it is still not
`exploded` afterwards) it adds back `13 * (1 - dt * 30)`: that tick's step becomes `13 * dt * 30`, the 30 FPS
390 u/s at every framerate (dt is the world delta times the rock's `CustomTimeDilation`). Ticks of 1/30 s or
longer are left alone. The landing (`doExplode` once the rock is below its manager) is the body's own.

**Verified** (2026-12-13, regression entry `falling-rocks` through the coordinator, same probe set-up as
above; the drop height varies with the rock's random 400-600 start, so compare speeds):

| run | cap | fps | step per moving frame | fall | time falling | speed |
|---|---|---|---|---|---|---|
| fix on | 30 | 30.0 | 13.0 | 910 | 2.33 s | 390 u/s |
| fix on | 320 | 285 | 1.40 | 810 | 2.05 s | **396 u/s** (x1.015) |
| fix off | 30 | 30.0 | 13.0 | 1053 | 2.70 s | 390 u/s |
| fix off | 320 | 307 | 13.0 | 897 | 0.23 s | **3934 u/s** (x10.1) |

Tests `build\gametest\done\20261213_083431_884_laughing-keller-bc424d` (on) and
`20261213_083432_257_laughing-keller-fixoff` (off). No `error:` lines in either `UE4SS.log`; the hook
registers when LS332 loads.

**Regression**: `tools/regressions.json` entry `falling-rocks`, a script entry, `tickwatch_regression.ps1` (no replay take: the avalanche
box is walked into and a rock touching Spyro resets the tunnel): `tickwatch` per cap, `activePerSec` within
x1.1 of the 30 FPS run, harness 390 +-5%. Fix on PASS, off FAIL (above).

**Re-verified 2026-12-16** on local main 2ad6d9c (requests `20261216_003855_004` on, `_416` off; main game, vsync and
shadows off): 390.0 units/s at 30 FPS in both; 395.2 at 314 FPS with the fix (x1.013, PASS), 4044 at 307 FPS without
(x10.4, FAIL).

Video: not usable yet. Two automated rounds (2026-12-13; `tools/tests/game/video_probe.ps1`, requests `20261213_083611_*` and `20261213_191653_738`/`_926` in `build/gametest/done/`) recorded clips. Neither framed the falling rocks: the first used the player camera, and the second used a CameraActor spawned beside the rock row, which showed only the cliff wall. The fix-off copy had its level at another world offset, so its view was somewhere else entirely. The numbers above come from `tickwatch` and do not depend on the clips. **Clip still to do: a hand recording** at 30 and 320, standing by the tunnel rocks while they fall.

**Status**: fixed, verified.
