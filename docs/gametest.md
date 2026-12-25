# Game test coordinator: several sessions, one game

Sessions working in their own worktrees share one game. Deploying (`Install-UE4SS.ps1`) into a running game can crash it, and a restart or a `travel` from one session wrecks another's test. So while `tools\Coordinate-GameTests.ps1` runs, it owns the game and everyone else queues.

## For a worker session

1. Write the in-game check as a `.ps1` in your checkout (for example under `tools\tests\game\`). It runs with the working directory at your checkout's root, after the game was restarted with **your checkout's** fix mod and probe deployed and Spyro back in a level. It may call `tools\Invoke-Probe.ps1` freely (`travel`, `cap`, `replay`, `eval` ...). Print what you measured; exit 0 for pass, non-zero for fail.
   **A C++ UE4SS mod of ours** (a `Spyro*` folder with `dlls\`) loads only in tests from a checkout whose `Install-UE4SS.ps1` names it: after each deploy the coordinator disables every other one (`Disable-ForeignCppMods` in `tools\GameTest.ps1`, self-test `tools\tests\Test-CppModGuard.ps1`). Before 2026-12-14 one branch's DLL stayed enabled in its slot for every later test there. So a branch that adds one must deploy it from its own `Install-UE4SS.ps1` (enabled with `-Probe` when built, disabled otherwise).
2. Queue it and wait:

   ```powershell
   .\tools\Request-GameTest.ps1 -Script tools\tests\game\my_check.ps1 -Level LS204 -Timeout 900
   ```

   It prints the script's output, the status and the path of that launch's `UE4SS.log` copy. Exit code: the script's, 2 if no result came in time (`-Result <id>` later), 3 for a timeout or a crash.
3. `-Async` returns at once with the id; `-Status` lists the queue.
   - **`-FixOff FIX_A,FIX_B` runs the test with those fix switches off**, for the A/B that proves a fix (`docs/process-review.md`, change 6): after deploying your checkout the coordinator sets them `false` in the deployed `config.lua` (`Disable-FixSwitches` in `tools\GameTest.ps1`); the next test's deploy puts them back. `Request-GameTest.ps1` refuses a name your checkout's `config.lua` does not have. `result.json` records it in `fixOff`. Queue the same script once with and once without it, instead of a second worktree with the switch edited.
   - **Vsync is off in every test.** Once the level has settled (and again after a thaw in frozen batch mode), the coordinator sets `r.VSync 0` through the probe: the `console` verb, or `eval` for an older probe. This happens whichever checkout queued the test. With the player's vsync on, a light level can't present more than once per 320 Hz refresh (Stone Hill standing: 311 against 384 FPS, `docs/findings/frame-rate-ceiling.md`).
   - **`-VSync on` keeps it on**, as the player plays. Use it for a bug a player reported, tested both ways.
   - **The script sees the state** in `SPYRO_GAMETEST_VSYNC`, and `result.json` records it in `vsync` and `vsyncSet`: `console` or `eval`, plus `reads 0` when the value could be read back through `KismetSystemLibrary`, or `failed: ...`.
   - **Shadows are off in every game** (the user, 2026-12-14). `tools/Restart-Game.ps1` writes `sg.ShadowQuality=0` into each game's `GameUserSettings.ini`, and the graphics menu's `ShadowQuality=0` into its `Engine.ini`, before every launch while the game is closed (`Config.ps1` `Set-ShadowsOff`). This includes the install's, overwriting the player's setting, as the user asked.
     - The coordinator also sets `sg.ShadowQuality 0` at runtime beside vsync and reads it back: `shadows` and `shadowsSet` in `result.json`, `SPYRO_GAMETEST_SHADOWS=off` for the script.
     - It gains 12–32% FPS in the render-bound levels (`docs/findings/frame-rate-ceiling.md`, "Shadows, level by level").
     - A test that measures shadows sets them itself at runtime.
   - **The player's settings are never written by a test.** Vsync is set at runtime only. The coordinator compares the slot's `GameUserSettings.ini` before and after the script; a test that changed it fails, the file is put back, and `settingsChanged` says what changed.
   - **When the game started** is in `result.json` as `gameStarted`. The driver reads its settings (an NVIDIA program profile) only when a game starts, so compare framerates only between runs started under the same settings.
4. **Closing, starting, and the player's input** (2026-12-19). The coordinator closes itself 60 s after its last test (queue empty, every slot idle; `-IdleExitSeconds 0` keeps it open). Once the queue drains it closes every game a test ran in, the main game included (a main game no test touched stays open), and if the last main test came from another checkout or ran with `-FixOff`, deploys the main checkout's mods into the closed game without starting it; before 2026-12-20 it restarted the main game for that and left it running, with a fix-off test's switch still off. A request that finds none running starts one from the main checkout in its own window, with the copies the last one ran (`last-copies.txt`, `Start-GameTestCoordinator`; a `starting` mark keeps two requests from starting two). Each coordinator run logs to `build\gametest\logs\coordinator_<stamp>_<pid>.log` (its slot processes too), the newest 20 kept. While a test runs, `tools/Start-InputGuard.ps1` (`InputGuard.cs`, a low-level keyboard and mouse hook) drops physical input while a game window is in front, and keeps every game window topmost without focus, so you can watch while typing elsewhere. Tests' keys pass: posted window messages never reach a hook, and injected input is let through. Alt, Tab and the Windows keys always pass. Dropped input is counted per minute in `logs\inputguard.txt`. A game no test runs in is minimized, and so is the terminal window that opens when a game starts its key or pad helper (the guard does it within about two seconds, whichever branch's probe is deployed, and looks again until it stays down; `-NoInputGuard` turns that off too). A real gamepad is not blocked (no hook sees it); `-NoInputGuard` turns the guard off.
5. **Branches waiting to merge go first**: a request whose branch, checkout folder or worker is listed in `build\gametest\merge-waiting.txt` (`tools\Set-MergeWaiting.ps1 <name>`; `-Remove`, `-Prune`) runs at priority 1000, ahead of everything else. `Update-AfterMerge.ps1` prunes the merged branches. Requests record their branch (`branch` in the request file).
6. `-Priority N` puts a test ahead of lower ones (default 0; ties run first come). **Waiting tests age** (2026-12-14, `Get-AgedPriority` in `tools/GameTest.ps1`): a queued or loaded-ahead test gains 5 a minute, up to 300 (the 320 FPS and probe work's level), so a priority-0 test reaches 300 after an hour of waiting and then goes before fresh 300s, being older. A steady stream of 300s had kept the character tests from any slot for over 2 hours. Priorities above 300 never age and always go first, so keep them for a check others are waiting on. `SPYRO_GAMETEST_AGING` (priority a minute, 0 = off) overrides the rate in the coordinator's environment. A session can hold a standing priority in `build\gametest\priorities.json`, e.g. `{ "sharp-dewdney-edab3a": 100 }`, keyed by worker name or checkout folder name; it applies to its tests already in the queue too. A running test is never interrupted. Every 5 minutes the coordinator tidies the list (`Update-StalePriorities` in `tools/GameTest.ps1`): a finished session (nothing of its queued or running, its HEAD merged into `main`) moves to `priorities-dormant.json`, which still applies, so a merged session that queues again keeps its priority and moves back once it does; a deleted checkout's entry is dropped. A fresh worktree still sitting on a `main` commit counts as live.

While the coordinator runs, `Install-UE4SS.ps1` and `Restart-Game.ps1` refuse to run from anywhere but the coordinator or the running test, and `Invoke-Probe.ps1` is refused while someone else's test runs. Don't work around the refusal: queue a test.

Each request costs one restart (about 1–2 minutes), so put everything a change needs into one script rather than queueing many small ones.

## For the user

- Start it in a terminal of its own and leave it: `.\tools\Coordinate-GameTests.ps1`
- `build\gametest\pause` (any file) holds new tests while you play; delete it to resume.
- `build\gametest\stop` makes it exit after the current test.
- When the queue drains, it restarts once more with the main checkout's mods, so the game is left as `main` has it (`-NoRestore` skips that).
- **Crashes and hangs:** while a test runs, the game is checked every 2 s. If it exits, or stays Not Responding for 90 s (`-HangSeconds`; a `hang.dmp` is written first), the test is stopped and marked `crashed`/`hung`, and `crash.txt` in its done folder holds the crash folders, the DumpInfo stack (UE4SS frames named when the map exists) and the Windows Application Error events. The next test's restart brings the game back. Three bad results in a row (crash, hang, or a restart/travel that failed) pause the queue: `build\gametest\pause` says why; delete it to resume. Don't run `tools\Watch-Game.ps1` alongside: the coordinator does its job.
- `-Level` in another game than the loaded one is reached with `swap` first; if travel still fails the test is not run (`error`).
- `-DryRun -Once` runs the queue without touching the game (tests the loop itself).
- **Dashboard:** `.\tools\Show-GameTestDashboard.ps1` serves a live page at http://localhost:8765/ (in the Claude app: the browser pane's `gametest-dashboard` launch config). Read-only, refreshed every 3 s. Top: progress towards the roadmap's goal: coverage at 30 and a high cap (`tools\Get-Coverage.ps1`, regenerated in the background when over 30 min old), open divergences, fixes with a regression take (`tools\regressions.json`), the roadmap's open items as next steps (its "Where things stand" table, so keep that table current) and the levels to record next. Below: the slots and what each runs, the queue in serving order with priorities, and the last 30 results.

Files: `build\gametest\queue\`, `running\`, `done\<id>\` (`result.json`, `output.txt`, `ue4ss.log`), `runs.jsonl` (one line per finished test: level, cap and framerate reached, fixes off, verdict; search it with `tools\Find-TestRuns.ps1`), `coordinator.json` (pid and state). The queue is always in the main checkout's `build\`, found from any worktree through git.

## Looking into other tests

`tools\Watch-GameTest.ps1` hooks into a test that another session runs, without touching it (nothing is sent to its game):

```powershell
.\tools\Watch-GameTest.ps1 -Log -Level LS204 -Pattern 'error|replay:'   # its log lines, the next time LS204 comes up
.\tools\Watch-GameTest.ps1 -Shot                                        # a picture of the next running test, within ~2 s
.\tools\Watch-GameTest.ps1 -Video -Seconds 15 -Level LS224 -Delay 5     # a clip and its contact sheet
```

- `-Level`, `-Test` (part of the id) and `-Script` (part of the path) choose the test; without them any running one will do. `-Async`
  returns an id for `-Result`; `-List` and `-Remove` manage the waiting ones, which are dropped after `-Hours` (24).
- **Each hook fires once**, for one test. A picture or clip whose level is left before its `-Delay` is over waits for the next test.
- **Clips skip tests that need their framerate** (exclusive, high cap, by hand), and wait while one runs in another slot, unless `-Measuring` is given. They are encoded, and
  logs are cut out, when the test's script ends. If the game crashes, the clip up to then is kept.
- How: `build\gametest\hooks\*.json`, served every 2 s by the coordinator's process for that test (`tools\TestHooks.ps1`); results
  in `hooks\done\<id>\`. The level is read from the probe's log lines.

## Nothing happening (idle check)

While a test runs, the coordinator reads the probe's `activity.txt` (`lib/activity.lua`, written once a second): the
last time the player moved 2 units or the camera turned 2 degrees, a level was loading, or a probe tool said it was
busy (the animation test does). After `-IdleSeconds` (15) with none of that, it says so in its log and to the waiting
`Request-GameTest.ps1` (`IDLE: ...`, also `idle.txt` in the test's done folder); after `-IdleStopSeconds` (60) it
stops the test with status `idle`, and the result records the longest idle stretch (`idleSeconds`, `idleLast`).
Only the time since the test's script started counts: a test loaded ahead waited frozen before that, which stopped
12 of the 22 Spyro 2 kill runs of 2026-12-23 seconds after their thaw.

A test that stands still on purpose (frame-time and CPU measurements) first sends the probe
`wait <seconds> <reason>`; `Measure-FrameTime.ps1` does it itself. A probe that stops writing (loading, frozen, hung)
is left to the hang check.

## The player's own sessions

`tools\Start-HandSession.ps1 -Level LS204` (play) or `-Take wall-slide` (record), also buttons on the Mod bug board, queue a
`-ByHand` request, and start the coordinator when none runs. Recordings have priority 2000, playing 1500, above branches
waiting to merge (1000). The request runs alone in the main game, in a 1600x900 window, with the player's keys let through
and no idle stop. No new test starts while one waits; tests loaded ahead go back to the queue, running ones finish. A game
that the coordinator did not start is left alone: the request waits until the player closes it. Closing the game ends a
session, and stopping the script while it waits takes it off the queue.

## Keep tests short

A test holds its game for its whole run, and an exclusive one holds every game, so the queue behind it waits. Queue one focused check per request (a replay or two, one measurement), not a batch that idles at the title screen or waits on something else; split long work into several requests so others' tests interleave. Use `-Exclusive` only when the framerate must not be shared (frame-time measurements, cap sweeps, video capture), and keep those shortest. A test that needs a high framerate but not frame-time precision (a replay at 320 judged by where things end up) is queued with `-HighCap`: it runs in `main` while the copies keep running ordinary tests, one high-cap test at a time, and its framerate drops while the copies restart and load levels: a Stone Hill replay at 320 reached 153–157 FPS next to two busy copies against 243–247 alone (2026-12-13). So it must report the framerate it reached (replays print `fps=`) and judge against that, and a bug that only shows above ~200 FPS stays `-Exclusive` (`docs/multicopy.md`). The coordinator enforces it: a script is stopped after `-MaxTimeout` (600 s) or, exclusive, `-MaxExclusiveTimeout` (420 s), whatever `-Timeout` the request asked for.

## Throughput (2026-12-13)

How much testing the coordinator gets done, and where the rest of the time goes: `tools\Get-TestThroughput.ps1` reads every `done\<id>\result.json` (about 2 s for 400 results; self-test `tools\tests\Test-TestThroughput.ps1`).

```powershell
.\tools\Get-TestThroughput.ps1 -From '2026-12-13 18:43' -Split '2026-12-13 21:54' -Opportunities
.\tools\Get-TestThroughput.ps1 -Hourly
```

- **Active hours.** Every per-hour figure is per hour with a request queued or running. Stretches of 5 min or more where requests waited but no slot ran anything (coordinator stopped or paused) are left out.
- **Figures.**
  - script busy share and script-seconds per hour;
  - tests per hour by kind;
  - load (start to script, minus any frozen wait) per slot type;
  - the gap between back-to-back exclusive scripts;
  - queue waits;
  - slot-minutes lost to crashed, hung, error and timeout results;
  - **blocked copy-minutes**: a copy slot standing idle while an ordinary request waited, split into time during an exclusive script (copies must be idle then) and other time.
  - **idle copy-minutes, queue non-empty**: a copy slot standing idle while any request waited, same split. The part outside exclusive scripts is what scheduling alone could win back.
- **Requests without a result yet.** Requests still in `queue\` or `running\` count as waiting, or as holding their slot, up to now (`-NoPending` leaves them out). Without that, a period that ends now looks unblocked while requests in it are still waiting. Copies come from `-Copies`, else the copies the period's tests ran in, the `coordinatorSlots` their results name, and the running coordinator's.
- **Opportunities.** `-Opportunities` adds back-to-back same-checkout pairs (a game that could have been reused), exclusive tests by worker, repeated scripts and the failures.
- **More detail from 2026-12-13.** `result.json` now also records the request's `arguments`, `level`, `priority` and `main`.

Today's history (active hours; four copies, a–d; the first three periods read at 23:18, the last at 00:59, with the requests still queued counted; the coordinator stalled 23:33–23:38 on a heartbeat write, fixed in 67bcc3c, and that window is left out):

| | 18:43–21:54 (before frozen batch mode) | 21:54–22:49 (batch mode) | 22:49–23:12 (Steam release fix, e2f04d0) | 23:38–00:59 (head-of-line fixes 1afb9c5 and 7bb376e, Spyro 2 intro skip d1784f7) |
|---|---|---|---|---|
| Tests | 92 in 3.0 h | 27 in 0.9 h | 5 in 0.4 h | 25 in 1.4 h |
| Script busy | 66% | 69% | 77% | 79% |
| Script-seconds per hour | 2492 | 2710 | 2789 | 3029 |
| Tests per hour (ordinary / high cap / exclusive) | 30.3 (5.9 / 0.7 / 23.7) | 29.2 (10.8 / 1.1 / 17.3) | 13.1 (0 / 0 / 13.1) | 18.5 (5.2 / 1.5 / 11.8) |
| Load, main (median) | 33 s | 61 s (Steam wait, fixed in 7cc0419: the close phase went from 31 s to 4–7 s) | 42 s | 54 s (copies 48 s) |
| Exclusive back-to-back gap (median) | 34 s | 68 s | 50 s | 58 s |
| Ordinary queue wait, median | 42 min | 55 min | (none started) | 13 min |
| Copies idle while ordinary requests waited (blocked) | 570 copy-min (360 during exclusive scripts), **188 per hour** | 164 copy-min (97), **177 per hour** | 69 copy-min (53), **180 per hour** | 238 copy-min (167), **175 per hour** |
| Copies idle while anything was queued, per hour (outside exclusive scripts) | 228 (89) | 210 (85) | 240 (54) | 182 (54) |
| Lost to crashes, hangs, errors, timeouts | 2.9 slot-min (2 crashes) | 0 | 16.4 machine-min (2 timeouts) | 8.8 machine-min (1 timeout, `char_sheila.ps1` at 410 s) |

What the numbers say:
- **Three quarters of the tests are exclusive.** 86 of the 88 before batch mode ran in main, one after another. Their loads sit on the critical path, and the copies stand idle the whole time.
- **The largest loss is head-of-line blocking.** Ordinary requests wait behind exclusive ones (often a priority-300 stream), while the copies are free. Batch mode did not change it: three ordinary `char_*` requests queued at 22:01–22:06 were still waiting at 23:18. About two thirds of the idle copy-minutes fall during exclusive scripts, when the copies must be idle anyway. The rest, 54–89 copy-min per hour, is lost between and around them: loads, and requests that can only use main.
- **After main's head-of-line fixes (23:38–00:59), ordinary requests wait a median 13 min instead of 42–55.**
  - The copies stand idle as much as before: 175 blocked copy-min per hour, 70% of it during exclusive scripts. Those stay exclusive, because #1 below is a no-go.
  - Of the 16 exclusive tests in the period, all 16 loaded ahead (frozen wait median 37 s) and 7 ran in a copy.
  - Script busy rose to 79%.
- **Long exclusive scripts lose everything at the cap.** Two `level_fps.ps1` sweeps were stopped at the 420 s exclusive cap after measuring 8 and 12 levels (~40 s a level, 127 s for one that would not settle). That cost 16.4 machine-min, and no rows were kept, because the script writes `results.jsonl` only after its loop. Remedies: at most ~6 levels per request, or a script that writes each row as it is measured.
- **Failures cost little otherwise.** Most `failed` results are genuine fix-off A/B outcomes. Of the quick ones (script under 30 s), most are short regression entries, not broken harnesses.
- **Game reuse.** 32 of the 122 tests (26%) started within 120 s of a test from the same checkout ending. Their loads add up to 25 slot-min, 22 of them exclusive.

Ideas ranked by projected time saved per active hour:

| # | Idea | Projected saving | Status |
|---|---|---|---|
| 1 | While a `-HighCap` test runs, put the copies on the E-cores at low priority, so outcome-judged exclusive tests (tours, regressions, npcwalk, char_*: ~70% of exclusive script time) can run `-HighCap` while the copies keep working | up to ~130 of the 188 idle copy-min/h, if the high-cap game keeps its framerate | **measured 2026-12-14: no-go.** Beside two working copies the LS102 replay at 320 reached 201 FPS unplaced, 211 with the copies on the E-cores, and 225 with main also on the P-cores, against 280 alone. The copies' own 30 FPS replays fell to 27.6 FPS (`docs/multicopy.md`, "Copies beside a high-cap test"). The switches stay, off by default |
| 2 | A second "main-class" copy (player's graphics, main's window) for `-Main` tests | Loads never overlap an exclusive script, so main-class slots load two at a time and halve the gap: ~20 s per `-Main` test, ~5 min/h during a `-Main` stream | **measured 2026-12-14: the copy does not meet the framerate-limit session's conditions.** It presents through the legacy blt path ("Composed: Copy with GPU GDI") where main is upgraded to Independent Flip. It runs ~3% slower with vsync on and matches within noise with vsync off. Not built ("Main-class copy A/B" below) |
| 3 | Reuse a loaded game (same checkout, same deploy, the test opts in) | ~4–5 machine-min/h (26% of tests, ~75% of their load) | not built: state leaks (probe mode, cap, cvars, one UE4SS.log for several tests) |
| 4 | Let ordinary requests run ahead of a high-priority exclusive stream | none (it moves time from exclusive to ordinary tests) | a policy choice |
| 5 | Fail-fast, caching 30 FPS runs, shortest job first, grouping by level, more load trimming | under 2 min/h each (regression scripts take 4–20 s, so loads dominate; SJF only moves latency) | not built |

### Main-class copy A/B (2026-12-14)

Question (#2 above): can a copy with the player's settings and main's window measure what main measures? Then `-Main` framerate tests could also run there, and two of them load at once. The framerate-limit session named the conditions:
- the Steam overlay loaded;
- the player's `GameUserSettings.ini` and graphics;
- main's client size, uncovered, in "Hardware: Independent Flip";
- PresentMon by process id.

`tools\tests\game\maincopy_ab.ps1` (`-Exclusive -Main`, five requests) builds the copy and measures it:
- It makes copy g at main's live window rectangle with `-Graphics keep`, and copies the player's `bUseVSync`, `FrameRateLimit`, `bUseDynamicResolution`, `[ScalabilityGroups]` and Engine.ini `[SystemSettings]` into its config.
- It checks the conditions and runs that session's own checks in main and in the copy in turn, the other game standing at cap 30:
  - `vsync_check.ps1`: seven windows in LS102, each taking about 3 s;
  - `level_fps.ps1 -Levels LS305`: three rounds.

| Request | Check | copy/main FPS, mean (range over windows) |
|---|---|---|
| `20261213_232310_647` | vsync off, main first | 1.045 (0.991–1.113) |
| `_772` | vsync off, copy first | 0.961 (0.926–0.997) |
| `_843` | vsync on, main first | 0.984 (0.951–1.044) |
| `_918` | vsync on, copy first | 0.961 (0.948–0.978) |
| `_992` | LS305, vsync off, 3 rounds | 0.978 (rounds 0.965, 0.943, 1.030) |

- **Conditions met:**
  - the overlay is loaded in both;
  - the client size is the same (640x480);
  - all 32 settings keys match;
  - the vsync state held in every window of both games (every present at the expected `SyncInterval`).
- **Not met: the present mode, in every window of every run.** Main is "Hardware: Independent Flip" with vsync off and "Hardware Composed: Independent Flip" with it on. The copy is always "Composed: Copy with GPU GDI", the legacy blt model presented through DWM, even while topmost and uncovered. Every copy has always presented that way (`docs/findings/frame-rate-ceiling.md`).
  - **Likely cause, untested:** Windows' game list (`HKCU\System\GameConfigStore\Children`) matches only main's exe path (`MatchedExeFullPath`, a `TitleId`). A copy's exe under `C:\SpyroCopies` is not on it, so Windows does not upgrade its windowed blt swap chain to flip.
  - Nothing in `HKCU\Software\Microsoft\DirectX\UserGpuPreferences` sets the upgrade for either path.
- **The framerate, vsync off: the same within run variance.** The game that runs second is ~4% faster in both orders. Averaged over the two orders, copy/main is 1.003, and LS305 gives 0.978.
- **The framerate, vsync on: the copy is ~3% slower.** It is 0.973 over both orders, and lower in 13 of the 14 windows.
- **What follows.** A main-class copy is not main for anything about vsync, frame pacing or the present path, which is what most `-Main` framerate tests are about. The saving was ~5 min/h, so #2 is not built.
  - It might become equivalent if Windows treated the copy's exe as a game: the "Optimizations for windowed games" switch under Settings > System > Display > Graphics, for `C:\SpyroCopies\g\Falcon\Binaries\Win64\Spyro-Win64-Shipping.exe`. That is a Windows setting, so it is the user's call; then rerun the A/B.
- **Unexplained, not reproduced.** In the first request, main's `GameUserSettings.ini` was rewritten during the test from 640x480 windowed to 1920x1080 fullscreen (`ResolutionSize`, `FullscreenMode`, `PreferredFullscreenMode`). The coordinator restored it.
  - Nothing in the script writes that file.
  - Steam's remote storage for the game holds only the save.
  - The other four requests compared the file after each step (making the copy, starting it, each run, closing it) and saw no write.
