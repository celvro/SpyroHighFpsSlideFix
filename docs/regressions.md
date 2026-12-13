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
| `actorT90` | `class`, `maxSlower`, `until` | time from a standstill to 90% of top speed (`Compare-ReplayActors.ps1`'s definition), paired per character whose class (or name) contains `class`: its n-th start (before `until`) at each cap, when they begin within 0.5 s. Value: the worst pair. ERROR when no pair |
| `actorPosition` | `class`, `at` (default the end), `max`, `minRefTravel` | where the first such character is; ERROR when it moved less than `minRefTravel` at 30 FPS |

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
   `what`, `harness` if the default whole-take 5 units does not fit, `checks`). Remove its `needsTake`
   placeholder.
4. **Calibrate without the game**: replay it once at 30 and once at 320 (`Invoke-Probe.ps1 replay
   take=<id> cap=30`, then `cap=320`), then `Test-Regressions.ps1 -NoReplay -Only <name>`.
5. **Prove it fails**: set the fix's `FIX_*` switch to `false` in your checkout's
   `ue4ss/Mods/HighFpsSlidingAndJumpFix/Scripts/config.lua`, queue `-Only <name>`, expect FAIL; set it back.
   An entry that cannot fail proves nothing.
6. A new check kind goes in `Invoke-Check` in `tools/RegressionMeasures.ps1`, returning value, limit and
   pass (`$null` for "could not measure").

## Proven (2026-12-12)

Through the coordinator, see the report in the commit that added the suite:
<!-- filled in below after the runs -->
