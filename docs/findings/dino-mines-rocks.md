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

**Fix (not written)**: hook `Timeline_0__UpdateFunc` (level content, `lookup.hookLevelFunction`) and correct
that tick's 13 to `13 * dt * 30` (`util.aboveReferenceFps`), the way `fixes/sandblock.lua` does for the
Seashell Shore sand blocks.

**Status**: confirmed at high FPS, not fixed.
