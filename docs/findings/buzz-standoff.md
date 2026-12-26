# Buzz and Spyro stand against each other, neither charge lands (Spyro 3 boss)

Reported 2026-12-25 from mirror play: "When I jumped in front of Buzz he bugged out and neither of us could charge each other."

**Status: matches 30 FPS, no fix.** It happened in the 30 FPS game and in the ~310 FPS copy in the same seconds, at the same distance and for the same time. It is not a permanent deadlock: Buzz's next attack ended it after 5.3-5.6 s of holding charge. Read from the recordings and Blueprints; no test was run, and Buzz's state names are inferred (the probe's `buzz` tracker was off).

## What happened

Session `build\mirror\20261225_104706`, takes `LS301_20261225_104745` (30) and `_104746` (fast). Times are seconds after utc 1798218200 (11:03:20 local).

| | 30 FPS | fast |
|---|---|---|
| Spyro jumps beside the running Buzz | 130.5 | 130.5 |
| Buzz stops, blocked by Spyro | 130.85 | 130.70 |
| Spyro lands, turns to face him, distance | 132.05, 62.2 | 131.99, 62.2 |
| charge pressed and held, Spyro's speed 0 | 132.15 | 132.11 |
| Buzz throws Spyro (speed 550) | 137.78 | 137.44 |
| charge held until | 138.22 | 138.18 |
| Start pressed, both games paused | 140.3 | 140.3 |

- Everything is still from 140.3 until he left the level at 309.3 (the fast game's Spyro hangs in the air at a constant 155 up). That is the pause menu, not a stuck Buzz, and why the Buzz fix logs nothing after 137.3.
- The sync press was at 74.8, 56 s earlier, and only wrote to the fast game. The 30 FPS game got no import.
- The Buzz fix writes nothing at 30 FPS. In the fast game it tracked 2.00 s of car movement ending at 137.29 while he stood still, so he was running against Spyro from 135.29.

## Why

`BP_CBS3002_Buzz2` and `GA_Spyro_Charge`:

1. A `ChargeRun` ends in `Taunt` (1.33 s) if Spyro gets behind him (`IsMovingAwayFromPlayer`), which a jump past him does. `Taunt` is immune to `Damage`. The charge was pressed during it.
2. `Idle` (3 s) can be hurt. Spyro's charge region has `CollisionInterval` 0, and a held charge that was already touching Buzz did not hit him again.
3. `ChargeRun` starts with the two touching. Its damage is tagged `Damage.Charge`, and a charging Spyro owns `Damage.Charge.Front.DamageFilter`, so it does nothing to him from the front.
4. `ChargeRun` goes on to `ChargeAttack` within 60 units, on dealing damage, or after 2 s. The capsules touch at 62.2, so only the 2 s are left.
5. `ChargeAttack` is tagged only `Damage.BounceWithRecovery.Long`, which the filter doesn't stop: it throws Spyro.

The fast game's log fits: car movement ends at 131.20, then Taunt less its blend-out and 3 s of Idle give 135.3, then 2.00 s of ChargeRun and the hit 0.15 s later.

Not proven: that `CollisionInterval` 0 means one hit per target (native code), and that step 1 was `Taunt` rather than `ChargeAttack`.

Releasing and pressing charge again works: in the 30 FPS game at 119.88 a press in contact (60.7 units) did nothing, and a second one at 120.41 knocked Buzz back within 0.04 s.

## To confirm

With the probe's `buzz` tracker on (`config.lua`, off by default; it writes his state every frame): jump past Buzz as he runs, stand against him and hold charge until he throws Spyro. Then do it again, but release and press charge about 2 s after he stops. Expected in both games: thrown in the first, Buzz knocked back in the second.
