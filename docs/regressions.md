# Regression suite (`tools/Test-Regressions.ps1`, added 2026-12-12)

One replay take per shipped fix, listed in `tools/regressions.json` with the measurement and tolerance that
prove it. The suite replays each take at 30 FPS and at 320, judges the 320 run against **the suite's own
30 FPS run**, and prints a pass/fail table. Run it before every release, and after any change to a shared
library (`lib/util.lua`, `lib/movement.lua`, ...), so a fix that breaks is caught by the tool, not a player.

## Running it

While the game test coordinator runs (the usual case, `docs/gametest.md`), queue it a level per request:

```powershell
.\tools\Queue-Regressions.ps1 -Wait
.\tools\Queue-Regressions.ps1 -Only rams,step-up -Wait
```

Each request starts the game straight in its level (`-Level`), so no entry follows a game swap and travel: on
2026-12-19 the whole suite in one request crashed on travels into a game still streaming in (exe+0x115F48B, four of
four), and a diving-duck replay entered by travel left its recording at 1.4 s where one started in LS305 matched.
`-List` shows the requests. One request for everything still works (`Request-GameTest.ps1 -Script
tools\Test-Regressions.ps1`) but needs splitting under the coordinator's 420 s exclusive limit.

The entries for the game that is loaded run first, then the rest by take; after a swap or travel the suite waits until Spyro has stood in the level for ~12 s (a replay reset started while a swapped-in level was still streaming crashed the game, 2026-12-12). Pass entry names **positionally** (`-Arguments 'rams,step-up'`): the coordinator starts the script with `powershell -File`, which takes `'-Only','a,b'` sent from bash as one token `-Only,a,b`; that is now refused as an unknown parameter rather than running everything. Without a coordinator,
with the game running and the probe deployed, run it directly: `.\tools\Test-Regressions.ps1 [-Only ...]`.

**Split it into short requests** (the coordinator stops a script after 600 s, 420 s exclusive, and the whole
suite takes longer than that). Queue 30 FPS as ordinary requests, which spread over the game copies, and
320 FPS as `-Exclusive` ones once the 30 FPS runs are done: a run without 30 in `-Caps` judges against the
30 FPS run stored in `build\regressions\ref\` (`<take>_30.csv`, or `<name>_30.json` for a probe entry), so
the two halves can run on different games. Pass `-Level` so the coordinator starts in the entry's level:

```powershell
.\tools\Request-GameTest.ps1 -Script tools\Test-Regressions.ps1 -Arguments 'glide','-Caps','30' -Level LS102 -Timeout 600 -Async
.\tools\Request-GameTest.ps1 -Script tools\Test-Regressions.ps1 -Arguments 'glide','-Caps','320' -Level LS102 -Exclusive -Timeout 420 -Async
```

| Option | Does |
|---|---|
| `-Only a,b` | only these entries |
| `-Caps 60,320` | other caps for every entry; with 30 in the list it runs first as the reference, without it the stored 30 FPS run (`build\regressions\ref\`) is the reference |
| `-NoReplay` | replays nothing: judges the newest existing run of each take at each cap (re-analyse a run, or try new checks without the game) |
| `-List` | the runnable entries and the fixes that still need a take |

It needs the probe with `REPLAY_ACTORS` on (the default) for the NPC entries. Exit 0 only when every
entry passed. The report is also written to `build\regressions\<stamp>_<pid>.txt` in the main checkout.

**The runner looks after itself** (2026-12-16): above 60 FPS a take replays in the probe's `mode replay` (full mode
costs ~40 FPS; `actors=off` unless a check reads other characters), each row's note gives the framerate reached, a
pair that could not be judged (ERROR, never FAIL) is replayed once (`retries` in the manifest), and a 30 FPS run is
stored as the reference only when it repeated its recording.

## Reading the result

One row per check, then a summary:

- **PASS** – within tolerance.
- **FAIL** – out of tolerance: the fix regressed (or the tolerance is wrong; the `why` in the manifest gives
  the numbers it came from).
- **ERROR** – could not measure, which never counts as a pass: a replay or travel failed, the take did not
  exercise the fix (`actorT90` with no start in both runs, `actorPosition` whose character did not move
  at 30 FPS), or the **harness** row failed.
- **harness** (one per entry, cap 30): the 30 FPS run against the take's own recording. A 30→30 replay
  repeats its recording to a unit or two (`docs/probe.md`, "Level replay"), so a larger gap means the
  replay itself is broken (start state, input capture, a reset that did not happen) and nothing measured
  against that run means anything. `harness.until` limits it to the part of the take the checks use:
  takes that meet enemies later stop repeating there.
- **TODO** – fixes with no take yet (`needsTake`). They never fail the suite.

## Check kinds (`tools/RegressionMeasures.ps1`)

All compare the run at the other cap with the suite's 30 FPS run, matched by time (the clocks start with
the take), unless marked absolute.

| kind | fields | measures |
|---|---|---|
| `spyroGap` | `at`, `max` | Spyro's distance from the 30 FPS run at one moment |
| `spyroMaxGap` | `from`, `to` (default whole take), `max` | the largest such distance over a window |
| `spyroMinSpeed` | `from`, `to`, `min`, `charging` | absolute: Spyro's slowest speed in the window (charging frames only with `charging`); a stall |
| `spyroJumps` | `until`, `maxRiseDiff` | each jump's rise (highest z minus the last grounded frame's), paired in order; also fails when the number of jumps differs |
| `spyroStops` | `until`, `minTop`, `maxDiff` | each stop on the ground from at least `minTop` to a standstill: its braking distance (from the last frame at 99.5% of the top speed, so input latency is left out), paired in order; also fails when the number of stops differs |
| `spyroYawGap` | `windows` (list of `[from, to]`), `max` | the largest difference of his yaw in any window; ERROR when the 30 FPS run turns less than 1 deg in a window, since a take that moves nobody proves nothing |
| `actorT90` | `class`, `maxSlower`, `until` | time from a standstill to 90% of top speed (`Compare-ReplayActors.ps1`'s definition), paired per character whose class (or name) contains `class`: its n-th start (before `until`) at each cap, when they begin within 0.5 s. Value: the worst pair. ERROR when no pair |
| `actorStarts` | `class`, `until`, `maxT90`, `min` (default 1) | moves from a standstill by characters whose class (or name) contains `class`, starting before `until` and reaching 90% of top speed within `maxT90` s. For characters whose AI picks at random who moves (no pair lines up with 30 FPS). ERROR when the 30 FPS run has none (the take did not exercise it); else FAIL with fewer than `min` in the run |
| `actorPosition` | `class`, `at` (default the end), `max`, `minRefTravel`, `runMustMove` | where the first such character is; ERROR when it moved less than `minRefTravel` at 30 FPS, or (`runMustMove`) not at all in the other run: nothing sent it off, which is the harness, not the stall |

Add `"all": true` to a check to judge the 30 FPS run with it too (absolute checks only make sense there).

| kind | fields | measures |
|---|---|---|
| `actorStartsT90` | `class`, `minPeak`, `max`, `maxRatio` | unpaired, for AI that does not repeat across caps (bosses): the median t90 of every move from a standstill reaching `minPeak`, for the class, in this run; `max` absolute, `maxRatio` against the same median at 30 |
| `probeValue` | `min`, `max`, `ratioMin`, `ratioMax`, `maxDiff` | a probe entry's number (below): absolute (`min`/`max`) and/or against the 30 FPS value (ratio, difference) |

## Probe entries (`"probe"`, added 2026-12-13)

Fixes on level actors, assets or effects leave nothing in Spyro's trace or the character trace. Their entries
name a measurement of the probe's `regress` command (`ue4ss/DevMods/SpyroFpsProbe/Scripts/tools/regress.lua`)
instead of a take: `{ "measure", "level", "args", "timeout", "fresh", "before" }`. The suite gets into `level`,
then for each cap sets it, waits 3 s and runs `regress <measure> <args>`, which answers `value=<number> ...`
measured frame by frame in the game thread. `before` (commands separated by `;`) runs first at every cap, and
`fresh` is a level to travel to and back from, for a fresh load (a fight or quest state a replay reset cannot
put back). A measure given `take=<id>` plays that take itself and measures during it.

| measure | level | what | 30 FPS / fixed vs unfixed |
|---|---|---|---|
| `barrel` | LS314 | PandaRock1 rolled from Lua, Spyro beside it; capsule yaw rate | 300 deg/s vs 3184 |
| `laser` | LS321 | roof laser aimed at the clubber rhynoc from Lua; first hit to LaserDamage 10 (it dies at 30, so it survives the next cap) | ~0.3 s vs ~10x faster |
| `druid` | LS114 | Energize notify time of the green druid's up-cast montage | 0.24986 vs 0.25089 |
| `flame` | any | the flame muzzle emitter's StartVelocity (the fix scales it by (1/30)/dt) | ratio ~cap/30 vs 1 |
| `dust` | take | dust effects that emit per grounded charge second during a charge take | ~30 vs the framerate |
| `sand` | LS305 | B11 switched off with its own `ChangeState`, B12's drop time (not run yet: travel into LS305 never gave Spyro control, 3 tries on 2026-12-13) | 0.87 s vs 0.27 |
| `nan` | LS101 | the gem thief's anim `Speed` set to NaN; time until it is a number | < 0.25 s vs never |
| `camera` | take | camrepro's cold 33 deg preset inside a charge-only take with the camera free; gap after 3 s | caught up vs ~82 deg |
| `dragon` | take | mean horizontal link between fire-dragon segments at head speed 650+ | ~60 vs ~13 |
| `gulp` | LS219 fresh | W and Space as real keys start the fight; Gulp's top speed over 30 s | 196-442 vs <= 141 |
| `readjust` | LS301 fresh | egg-reset (saved), Spyro dropped onto the rock and head-bashes; time to the quest walk's spot (walking up and jumping missed the rock at 320 FPS) | ~1.0-1.5 s vs ~5.5 |

`regress` acts on level actors and assets through Lua (switching a laser on, rolling a rock, dropping a block):
never on HUD or dialogue widgets. Spyro's own inputs are a replay's, real keys, or his input component's events.

## Takes in the repo (`tools\takes\`)

Takes used to live only in the deployed probe folder. The suite now copies `replay_<id>_inputs.csv` and
`_ref.csv` from `tools\takes\` into the probe folder when it lacks them and adds the take to
`replay_takes.txt`, so a game copy or a fresh install can run the whole suite. Keep a copy of every take the
manifest names there.

**Hand-written takes** (`tools\New-ReplayTake.ps1`): an input script such as `'1; 1.2:ly=0.3; 1; 2:ly=1,charge'`
(seconds, then the inputs held) on a known start spot. They have no recording: the suite keeps the first
30 FPS run as `_ref.csv` (in the probe folder and in `tools\takes\`, to be committed) and judges a second
30 FPS run against it as the harness. A take also needs `_ref_actors.csv` in `tools\takes\`:
without it the replay can't put characters back where they stood, and one of them may be in Spyro's way (a ram
stopped the `glide` take on a game copy, 2026-12-16).

## Takes to record by hand

The Mod bug board's Record a take button, or `tools\Start-HandSession.ps1 -Take <name>`, queues one take and starts the game for it.
With the game already open, `tools\Record-RegressionTakes.ps1 [names]` walks through them in one sitting: it pauses the coordinator (and
waits for the running test), travels to each level in game order, sets 30 FPS and prints what to play; Home
starts and stops each take, and the script copies it into `tools\takes\` and lists the ids at the end.

| name | level | play | covers |
|---|---|---|---|
| `wall-slide` | LS204 | charge along a wall at a shallow angle 2-3 s, then head-on into a wall | `FIX_WALL_SLIDE` |
| `lava-lizard` | LS212 | Home just before starting the orb mission, start it, stand still ~15 s | `FIX_LIZARD_STEPS` |
| `buzz` | LS308 | Home just before the fight, ~40 s of it, dodging | `FIX_BUZZ_CHARGE_RUN`, `FIX_SHEILA_BUZZ_WALK` |
| `fire-dragon` | LS322 | Home just before the fight, start it, watch a dragon ~15 s | `FIX_DRAGON_SEGMENTS` |

Parked (`needsTake` holds the reason; the probe spec stays in the entry, so removing the line turns it back on):
`sand-blocks` (travel into LS305 never gave Spyro control, 3 tries), `readjust-walk` (the scripted head bash
missed the rock at 320 FPS walking up, and slid 77 units off it dropped from above at 30) and `camera` (with
`FIX_STUCK_CAMERA` off it read 33.5 at 320 FPS, the same as with it on, so it cannot fail).

Not coverable yet: `balloon-camera` (the ride starts from a FreeLook conversation, which replays never send,
and ends in a level transition) and the mouse half of `charge-turn` (a replay writes the stored right stick the
mouse fix computes, so it bypasses the fix).
## Adding an entry

1. **Record a take** that goes straight at the fix, at 30 FPS, from a fresh level entry (`level-replay`
   skill: `Invoke-Probe.ps1 cap 30`, `replay-record start`, play, `replay-record stop`). Short is better:
   the runs at different caps separate after the first real difference, and enemies do not repeat.
   Takes live only in the deployed probe folder: copy `replay_<id>_inputs.csv` somewhere safe.
2. **Find the measurement** in the fix's findings doc: the number that differed before the fix, at 30 FPS,
   unfixed and fixed. The tolerance goes between the fixed and the unfixed number, and the `why` field
   quotes them.
3. **Add the entry** to `tools/regressions.json` (`name`, `fix`, `doc`, `switch` when it has one, `take`,
   `what`, `harness` if the default whole-take 5 units does not fit, `checks`; `"warmup": true` if the
   first replay after a game restart plays differently, which throws one 30 FPS replay away first;
   `"retries": n` for a character whose AI picks at random whether it moves: when the pair did not exercise
   the fix (ERROR, no FAIL) it is replayed again, up to n times; a FAIL is never retried).
   Remove its `needsTake` placeholder.
4. **Calibrate without the game**: replay it once at 30 and once at 320 (`Invoke-Probe.ps1 replay
   take=<id> cap=30`, then `cap=320`), then `Test-Regressions.ps1 -NoReplay -Only <name>`.
5. **Prove it fails**: set the fix's `FIX_*` switch to `false` in your checkout's
   `ue4ss/Mods/HighFpsSlidingAndJumpFix/Scripts/config.lua`, queue `-Only <name>`, expect FAIL; set it back.
   An entry that cannot fail proves nothing.
6. A new check kind goes in `Invoke-Check` in `tools/RegressionMeasures.ps1`, returning value, limit and
   pass (`$null` for "could not measure").

### Script entries (2026-12-14)

For what a replay cannot drive (the Spyro 3 sub-characters read native input axes that the probe's replay does
not feed), an entry can name a game-test script instead of a take: `script` (repo-relative), `level`, and
`scriptArgs` (an object splatted as named parameters; `Caps` is added from the suite's own `-Caps`). The suite
runs it and turns each `REGRESSION <cap> <check> <value> <limit> PASS|FAIL|ERROR <note>` line of its output into
a row. `-NoReplay` skips these entries (there is nothing to read back without running the script), and `-List`
shows them as `<level> script`. First one: `sp3-gun` (`tools/tests/game/char_agent9.ps1 -Only firehold
-Regression`, `docs/findings/char-agent9.md`): FAIL unfixed at 144 (-0.026 s) and 320 (-0.032 s), PASS fixed
(+0.000 s at 314 FPS). Then `subchar-melee` (Sheila's kick, `char_sheila.ps1`), `byrd-jump`
(`char_byrd_jump.ps1`) and `subchar-held-jump` (Bentley's held jump, `subjump.ps1`), each documented in its
character's findings doc. Since 2026-12-14 every playable character's fix has one: `sparx-shot` (`char_sparx.ps1``
-Regression`, LS309), `subchar-held-jump-agent9` (LS333) and `subchar-held-jump-sheila` (LS306) beside Bentley's, and
`sheila-braking` (`char_sheila.ps1 -Only walk`, `FIX_BRAKING` on a sub-character by real keys, measured from her
last full-speed frame since the release reaches the game a frame or two late at 30 FPS). And `subchar-double-jump`
(`char_sheila.ps1 -Only double`): a guard, not a fix's own check, so it passes with its switch off; it failed on the
held-jump fix as first merged (the held double jump added 121.5 at 320 against 56.0) and passes since its correction
(`char-bentley.md`, "Double jumps").

`tools/tests/game/tickwatch_regression.ps1` is a ready-made one for a per-second rate the probe's `tickwatch`
reads (`docs/scanners.md`): `Setup` and `Measure` commands, the `Field` to judge, its 30 FPS value `Expect` (off by
more than 5%: ERROR, the probe missed its target) and `MaxRatio` (default 1.1). Entries: `falling-rocks` (Dino Mines)
and `rocket-camera` (Spyro 3 rocket).

## Proven (2026-12-12, through the coordinator)

| test id | fix mod | result |
|---|---|---|
| `20261212_220346_713_regressions-all` | all on | **crashed** before any entry: a replay reset 0.2 s after `swap 1` reported done, while LS102 was still streaming (native AV at `Spyro-Win64-Shipping.exe+0x115F48B`). Led to the settle wait. |
| `20261212_222724_519_regressions-all` | all on | tub, step-up, jump-height, rams PASS; braking ERROR (harness: every replay of `223337` is now deflected at 4.5 s, so the harness was cut to 4.4 s; re-analysed with `-NoReplay`: PASS, 13.7 units) |
| `20261212_223849_547_regressions-fixoff` | `FIX_STEP_UP` and `FIX_NPC_WALK` off | **tub FAIL** (285.9 units from the 30 FPS spot, limit 30), **step-up FAIL** (min charge speed 0 at 1.97 s; 279 units off at 3.0 s), **rams FAIL** (t90 +0.237 s, limit +0.033); braking PASS |
| `20261212_225140_667_regressions-final` | all on | step-up (459 / 12.1 units), braking (13.9), jump-height (0.04), rams (−0.015 s) PASS; tub read 297 units off because the 320 replay's reset failed to restart Zephyr's dialogue (`game state 3 sent to 13 ... failed on Zoe_GlowFX_C_0`), so Tub was never sent off and did not move at all. `runMustMove` now reports that as ERROR (re-analysed), not FAIL |
| `20261212_231052_364_regressions-final2` | all on | **all 5 PASS**, exit 0, 317 s: tub 4.2, step-up 459 / 14.8, braking 14.1, jump-height 0.04, rams −0.013 s |

Known flakiness: the replay reset's dialogue restart (`lib/playerready.lua`) failed once in four LS213 runs. Re-run an ERROR before believing it.

## Proven (2026-12-13: 16 entries, split over the game copies)

Fix-on, 30 FPS as ordinary requests and 320 FPS as `-Exclusive` ones (the `-Caps` split above). Every runnable
entry passes:

| entry | 30 FPS (harness or value) | 320 FPS | limit |
|---|---|---|---|
| braking | 0.0 | 9.6 | <= 20 |
| jump-height | 1.1 | 0.04 | |
| rams | 0.3 | t90 -0.016 s | |
| tub | 0.1 | 4.1 | <= 30 |
| step-up | 0.2 | min 459, 14.5 at 3.0 s | >= 200, <= 25 |
| walking-acceleration | 0.5 | 2.8 | <= 15 (to 3.9 s) |
| glide | 4.1 | 12.2 | <= 16 |
| charge-turn | 2.5 (to 4.0 s) | 12.2 | <= 20 |
| charge-dust | 30 per s | ratio 1.0 | 0.7-1.4 |
| flame-lines | 23.2 | ratio 9.8 | >= 3 |
| druid | 0.24986 | 0.2499 | <= 0.25 |
| barrel-spin | 299.9 deg/s | 299.9 | 240-360 |
| roof-laser | 0.300 s | ratio 1.0 | 0.6-1.6 |
| nan-anim-speed | 0.067 s | 0.088 | <= 1.0 |
| gulp | 433.8 | 346.5 | >= 170 |

**Fix-off** (a second worktree with the switches off, 320 FPS against the stored 30 FPS runs): every entry
with a switch FAILs. walking-acceleration 196.9 over the take, 24-39 units before 4 s (`FIX_WALKING_ACCELERATION`);
glide 20.7 (`FIX_GLIDE_START`, `FIX_GLIDE_DISTANCE`); charge-turn 42.2 (`FIX_CHARGE_TURN_SLIP`); charge-dust ratio
8.2 (`FIX_CHARGE_DUST`); flame-lines ratio 1 (`FIX_FLAME_MUZZLE_LINES`); druid 0.2509 (`FIX_DRUID_ENERGIZE`);
barrel-spin 2736 deg/s (`FIX_BARREL_SPIN`); roof-laser ratio 0.11 (`FIX_ROOF_LASER`); nan-anim-speed 2.0 s, never
healed (`FIX_NAN_ANIM_SPEED`); gulp 40 (`FIX_NPC_WALK`). tub, rams and step-up were shown on 2026-12-12; braking and
jump-height have no switch. camera PASSED with its fix off and is parked.

**Time.** 30 FPS half: 20 requests over 5 games in 1104 s of wall clock (1854 s of game time, requeues and the
crashed ones included). 320 FPS half: 1057 s of exclusive game time (~45-170 s per entry, each with its game
restart), spread over 48 min between other sessions' requests. A clean run of the whole suite is therefore
~18 min of exclusive time plus ~6-10 min on the copies.

Incidents: two travel crashes at `Spyro-Win64-Shipping.exe+0x115F48B` (step-up and walking-acceleration, both
passed when requeued); a sideways walk-off take drifted 89.6 units at 320 FPS from the unfixed 8-way turn snap
(replaced by a straight-ahead take); the straight take meets an obstacle at ~4 s, so it is judged to 3.9 s.

## Proven (2026-12-16: after the merge into main)

The 15 entries of the 2026-12-13 table plus braking-30fps, walk-off-turn and diving-duck, 30 FPS on three games and
320 alone in the main game: **all 18 PASS**. At 320:

| entry | 320 FPS | framerate reached |
|---|---|---|
| walking-acceleration | 1.3 | 308 |
| glide | 9.1 | 308 |
| charge-turn (to 4.0 s) | 8.2 | 299 |
| braking | 4.6 | 314 |
| braking-30fps | 0.25 | 303 (before light mode) |
| walk-off-turn | 1.9 deg | 314 |
| jump-height | 0.04 | 303 |
| rams | t90 -0.008 s | 293 (actor trace) |
| tub | 3.4 | 240 (actor trace) |
| step-up | min 459, 7.4 at 3.0 s | 281 |
| diving-duck | 3 starts of 3 | 214 (actor trace) |
| charge-dust | ratio 1.0 | its replay 261 |
| flame-lines, nan-anim-speed, gulp, roof-laser | ratio 10.3, 0.021 s, 490, ratio 1.0 | 320 |
| druid | 0.2499 | 319 |
| barrel-spin | 300.1 deg/s | 302 |

The first 320 pass ran in the probe's full mode and reached 201-306 FPS; light mode gave 214-314. The rest is the
levels' own ceiling (LS213 281, LS224 293, LS305 273 without the actor trace, `frame-rate-ceiling.md`) and the actor
trace that rams, tub and diving-duck are judged by.

Three first 30 FPS runs strayed from their recordings, none because of a fix: glide met a ram (missing
`_ref_actors.csv`), walk-off-turn and step-up had 38-60 ms frames while other games were loading, which moved an
input by a frame. charge-turn read 19.5 of 20 over the whole take; two 30 FPS runs part in the straight after the
turn too, so it is judged to 4.0 s (7.3-9.6 fixed, 39.4-42.3 unfixed).
33

## Names and cleanup of takes

`tools\takes\names.txt` names every take worth keeping (`<name> <id> <what for>`). A rule in `tools\tests\props` fails
when a tool, a test or `tools\takes\` uses a take without one. A name works wherever an id does in `Invoke-Probe.ps1`,
`Compare-ReplayActors.ps1`, `Sweep-ReplayCaps.ps1` and `Record-Clip.ps1`.

`tools\Clean-Takes.ps1 -Apply` deletes, in the main game and every copy, unnamed takes with no new file for two days and
all but the newest three runs per take and cap (an older run with the only record of a death stays), then compresses the
rest with `compact /exe:lzx`, which every reader opens as before. The coverage and defeat reports read takes and runs as
evidence: run both before and after, and name a take whose loss would change them.

Size, 2026-12-16: 94% of 7.5 GB was the other characters' traces, a row per character per frame. Standing characters are
now written ~30 times a second (4-8 times fewer rows in four measured 320 FPS runs); compression takes off another ~12x.

Checked in game the same day: `tub` and `diving-duck` pass at 30 and 320; their 320 FPS traces shrank from 9.3 to 2.3 MB
and from 36.8 to 8.0 MB before compression. The framerate did not rise (235 and 196 FPS, 240 and 214 before).

## step-up's harness at 10 units (2026-12-19)

From 2026-12-19 every 30 FPS replay of `LS224_20261212_210309` leaves its recording by 6.6-9.1 units at 1.57-1.60 s
(it passed at 1.5-2.8 until 2026-12-16), so the entry stopped at its harness check. Bisected in game at 30 FPS: with
`FIX_WALK_START`, `FIX_STICK_RELEASE` and `FIX_WALK_LATTICE` off 9.1; with the probe's old input order (buttons after
axes) 8.8; with the whole fix mod as of 2026-12-16 (v1.6.0) 8.8. So neither the fix mod nor the input order; the
probe's replay otherwise, or the game, is left. The harness limit is 10 meanwhile. With it the fix is clear: on, min
charging speed 459 and 6.5 units from 30 FPS at 3.0 s (295 FPS); off, stuck at the beam (speed 0) and 619 units off
(300 FPS). Cloud Temples' own ceiling is 233 standing, so 295-300 is the level's limit.
