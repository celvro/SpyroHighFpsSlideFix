# Regression suite (`tools/Test-Regressions.ps1`, added 2026-12-12)

One replay take per shipped fix, listed in `tools/regressions.json` with the measurement and tolerance that
prove it. The suite replays each take at 30 FPS and at 320, judges the 320 run against **the suite's own
30 FPS run**, and prints a pass/fail table. Run it before every release, and after any change to a shared
library (`lib/util.lua`, `lib/movement.lua`, ...), so a fix that breaks is caught by the tool, not a player.

## Running it

While the game test coordinator runs (the usual case, `docs/gametest.md`), queue it:

```powershell
.\tools\Request-GameTest.ps1 -Script tools\Test-Regressions.ps1 -Timeout 2400
.\tools\Request-GameTest.ps1 -Script tools\Test-Regressions.ps1 -Arguments 'rams,step-up' -Timeout 1200
```

The entries for the game that is loaded run first, then the rest by take; after a swap or travel the suite waits until Spyro has stood in the level for ~12 s (a replay reset started while a swapped-in level was still streaming crashed the game, 2026-12-12). Pass entry names **positionally** (`-Arguments 'rams,step-up'`): the coordinator starts the script with `powershell -File`, which takes `'-Only','a,b'` sent from bash as one token `-Only,a,b`; that is now refused as an unknown parameter rather than running everything. Without a coordinator,
with the game running and the probe deployed, run it directly: `.\tools\Test-Regressions.ps1 [-Only ...]`.

| Option | Does |
|---|---|
| `-Only a,b` | only these entries |
| `-Caps 60,320` | other caps for every entry (30 is always run first, as the reference) |
| `-NoReplay` | replays nothing: judges the newest existing run of each take at each cap (re-analyse a run, or try new checks without the game) |
| `-List` | the runnable entries and the fixes that still need a take |

It needs the probe with `REPLAY_ACTORS` on (the default) for the NPC entries. Exit 0 only when every
entry passed. The report is also written to `build\regressions\<stamp>.txt`.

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
`sheila-braking` (`char_sheila.ps1 -Only walk`, `FIX_BRAKING_30FPS` on a sub-character by real keys, measured from her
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
