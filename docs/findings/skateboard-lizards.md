# The lizards of Sunny Villa's skateboard minigame (Spyro 3, LS302)

Reported 2026-12-25 from mirror play (30 FPS and a ~310 FPS copy on one pad): the lizards act differently in the fast game.

**Status: slow start at 320 FPS without the NPC walk fix, none with it (last section). The lizards were missing from the fast game after its first sync, which is a
fault of the mirror play's sync, not of the framerate or the mod. Whether they run alike at 30 and 320 has not been
measured; `tools\tests\game\lizards.ps1` does that.**

## What the session shows (`build\mirror\20261225_104706`)

Times are utc minus 1798217000. The minigame starts at 529. The first sync that reloads the sublevels starts at 553.9.

- **The fast game had no lizards after that sync.** Characters within 800 units are logged ten times a second. From 554 on
  the fast game has 0 rows of any lizard and 1,680 of Hunter, so the log itself works. Its Spyro was within 700 units
  of the 13 living lizards' places for 72 lizard-seconds in that time.
  - The 15 lizards (5 Free, 6 Hanging, 4 PatrolPath) are not placed in the level. 15 `BP_ScarletLizard_Controller_C` in
    `LS302_design` belong to them, and they appeared as the minigame began. The sync streams `LS302_design` out and back
    in, and nothing starts the running minigame again.
  - The sync reported "characters ok" each time, because it compared placed characters only.
- **Only 529 to 551 can be compared**, and in it the two games share one event: Hanging_1 is charged and thrown.

| Hanging_1 | 30 FPS | ~310 FPS |
|---|---|---|
| distance (with its landing) | 391 | 394 |
| moving | 2.0 s | 1.9 s |
| highest point | z 785.5 | z 782.2 |
| comes to rest | 635.8, -59957.8 | 625.6, -59934.5 |

  The two Spyros hit it from places a few units apart, so these agree as well as can be expected.
- **The disabled NPC walk fix (at 648.1) did not matter here:** the fast game had been without lizards for 94 s.
- No Free or PatrolPath lizard moved near the fast game's Spyro before the sync, so there is no fast number for
  patrol speed, start, turns or flight.

At 30 FPS, for reference (positions at 10 Hz): fleeing lizards run at 348-351 units/s. The first 0.1 s sample reads
17-173 and the third 340-353, so they are at full speed within 0.3 s. PatrolPath_3 ran 245 units in 0.77 s before it was
out of range.

## How they work

`BP_CES3355_ScarletLizard` (base), all states native `FalconEnemyStateComponent` movement; no Blueprint code runs per tick.

- `MaxWalkSpeed` 350, `MaxAcceleration` 2048 (default), turning 270 deg/s (PatrolPath 360).
- **Free**: `Idle` turns to face the player; within 600 it goes to `FleeFromTarget`, which is a **Wander** around its
  origin (`WanderOuterRadius` 300): random points, not a course away from him. It calms down at 750.
- **PatrolPath**: the same, but it flees with `FleeFromPlayer` along its spline (`FleeCheckRadius` 180) until 2500.
- **Hanging**: hangs from a balloon (`GravityScale` 0) and never walks. A hit sets gravity to 1 and pops the balloon.
- Caught by damage of kind Charge or Fire, from any state (`LaunchToDeath`).

**Their choices are random**: every 2 s (Hanging 3.25 s) `Idle` draws Idle / Taunt1 / Taunt2 (50/25/25; Hanging a third
each), and the Wander's points are drawn too. Two live games differ at any framerate, so two different routes are not a
bug. Only speeds, starts and time stuck can be compared, or a replay that feeds the draws back (`replay-world-state.md`).

## The log line "walked 0.06s (19 frames, 0 moving), 18 written, 0 followed the engine"

Correct, and harmless. "moving" counts the frames in which the AI asked for a move. A hanging lizard's AI never asks. This is
Hanging_1 at 538.1, just landed after the charge: the NPC walk fix braked it from the landing speed to rest and
kept the unrounded velocity in 18 of the 19 frames (the first one starts the count). It came to rest at 538.1-538.2, in the
30 FPS game at 538.2.

## What could differ

- **Starts from rest:** `Predict-Stalls.ps1` puts all three at risk above 304 FPS (one heading) to 362 (all). The NPC walk fix
  covers walking and nav-walking above 113 FPS.
- **Top speed:** the offline walking model (`tools/tests/props/engine_model.lua`, 18 headings, 2 s each) gives 338 units/s
  at 30 FPS and 327-330 at 144-310, with or without the fix: a rounded velocity over the limit makes the engine brake.
  Model only, 2-3%, and not visible in play.
- **PatrolPath on its spline** may use the custom movement mode, which the NPC walk fix does not correct, and could be held
  at a step like the lava lizard (`skelos-badlands.md`). Nothing measured points to it.

## The measurement that settles it

Free lizards, unattended: one is spawned at Free_0's place, Spyro hangs 400 above it, and it is sent fleeing 12 times.
The script prints t90, mean speed and time stuck per cap and a verdict (t90 within 0.034 s, mean within 5%, stuck within 0.3 s):

    tools\Request-GameTest.ps1 -Script tools\tests\game\lizards.ps1 -Exclusive -Main -Arguments 'spawn,30,320,30,320'

The same with `-FixOff FIX_NPC_WALK` for the A/B. PatrolPath lizards need the real minigame, played once per cap:

    tools\Request-GameTest.ps1 -Script tools\tests\game\lizards.ps1 -ByHand -Level LS302 -Arguments 'watch,30,120'
    tools\Request-GameTest.ps1 -Script tools\tests\game\lizards.ps1 -ByHand -Level LS302 -Arguments 'watch,320,120'

The script has not been run in the game yet.

## Lizards at 30 and 320 FPS in the game (2026-12-25)

`lizards.ps1`, a lizard sent fleeing 11 times per run, two runs per cap (318 FPS reached). Tests `20261225_112256_510` (on), `..._612` (off).

| | 90% of top speed after | mean speed, units/s |
|---|---|---|
| 30 FPS | 0.17 s | 320-328 |
| 320 FPS, `FIX_NPC_WALK` on | 0.14-0.15 s | 335 |
| 320 FPS, off | 0.36-0.68 s | 262-296 |

So the lizards had the slow start from rest, and the NPC walk fix covers it. A mirror session whose fast game lost that fix
(`npc-stalls.md`) can therefore show them slow. The challenge itself (all lizards, Spyro on the board) has not been run in a test.
