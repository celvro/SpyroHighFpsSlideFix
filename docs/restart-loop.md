# The per-test restart loop: where the time goes, and what was cut (roadmap item 12, 2026-12-13)

Every game test the coordinator runs (`tools/Coordinate-GameTests.ps1`, `docs/gametest.md`) starts with a full
restart: close the game, wait for Steam, deploy, start, let the probe's resume (`lib/resume.lua`) press through
the menus and load the level, then wait for the level to settle. This doc measures each step and records what
was changed. `tools/Measure-GameTestTimes.ps1` produces the table for any set of finished tests.

## Where a test's time goes (before, 2026-12-12)

From the coordinator's `result.json` and each launch's `UE4SS.log` (20 tests in `build\gametest\done`):

| step | what it is | seconds |
|---|---|---|
| close | test picked up -> UE4SS's `Console created`: close the game (~2.5 s), the fixed 15 s Steam settle, deploy, start the exe | 19-23 |
| ue4ss | -> `Event loop start`: the engine starting, UE4SS's scan, the Lua mods starting | 9.5-12.6 |
| menu | -> Continue pressed: a fixed 8 s wait at the title, then the press | 10.5-11.4 |
| load | -> `resume: back in`: picking the game, the level loading | **3.6 for a Spyro 1 level (LS102), 31-33 for Spyro 2 (LS213, LS224)** |
| settle | -> the script starting: the coordinator's three `state` answers 4 s apart (>= 12 s), plus any swap/travel to `-Level` and its own settle | 13-17 |

Before the script: **~60 s when the noted level is Spyro 1, ~85 s for Spyro 2.** Within the script, every
`replay` costs the take's length plus ~3 s (sublevel reload 2 s, the key helper, the 1 s settle on the start spot).

Notes from the measurement:

- **Steam.** `Steam\logs\gameprocess_log.txt` logs `Remove 996580 from running list` when Steam lets go of the
  game: twice measured at **~10 s after the processes have gone** (23:51:37.9 -> :47, 23:58:17.9 -> :28). The
  relaunch then worked 5-6 s later. A launch before that line is what fails with "Game already running". (The
  `HKCU\...\Steam\Apps\996580\Running` value read 0 even while the game ran, at least from this app, so it is
  no signal.) Closing the game ends with exit code 0xC0000409 every time and a second shipping process
  (the crash reporter) appears for ~1.5 s; that is the shutdown fault `Watch-Game.ps1` already ignores.
- **Spyro 2's load** is the same ~31 s whether it comes from the title (`start game`) or from an in-game travel
  (LS224 -> LS213: 32 s), so it is the level itself, not the menu path. During it there is no pawn, no
  front-end screen drawn, and the world's `StreamingLevels` show nothing pending (0 of 14): the load happens
  before the level's sublevels are even listed. Spyro 1's LS102 takes 3.6 s.

## What changed

1. **Menu (probe, `lib/resume.lua`).** No fixed 8 s wait: the title is checked every 0.1 s, it is drawn 3.1 s
   after the resume arms, and takes Continue (`UI_Title.active`, set by its `OnLoadGameAsyncCompleteFn` once the
   buttons exist) 1.0 s later; the game is picked as soon as `UI_Main` takes it (0.1 s). Each step is logged with
   its time (`resume: title screen up after`, `resume: Continue after`, `resume: picked game ... (shown: ...)`,
   `resume: loading N s: ...` every 5 s, and `the menu is still up ... (<screens>)`).
   - **Pressed as soon as possible (Continue at 4.1 s), 1 of 10 runs went wrong:** a 4 s Spyro 1 load ended with
     a front-end screen still drawn over the level (`resume: the menu is still up after 20 checks`), and the
     coordinator's swap to Spyro 2 then waited 2 min for a title screen that never came (test
     `20261212_235222_373`, status error). Never seen in 25+ runs at the old 8 s. Which screen it was is unknown
     (the line names them since). The front-end world has no streaming levels (0 of 0) at that point, so that
     is not the signal. **So the title is now held 3 s after it is drawn (Continue at ~6.1 s):** 4 of 4 queued runs (3 Spyro 1, 1 Spyro 2, `fastloop-hold`, 2026-12-13) logged "the menu is gone" right after the level, and the menu phase is 8.0-8.6 s, still ~2.5 s under the old fixed wait.
2. **Loading budgets: tried and dropped.** Raising `s.AsyncLoadingTimeLimit`, `s.LevelStreamingActorsUpdateTimeLimit`
   and `s.PriorityAsyncLoadingExtraTime` to 200 ms between the game pick and Spyro standing in the level left
   Spyro 2's load where it was (LS213: 30.9 s from the pick, against 25-33 s without; LS102 3.6 s either way).
   `GetConsoleVariableFloatValue` also answered nothing for those names. Spyro 2's load is not bound by those
   per-frame budgets.
3. **Settle (probe `settle` command, coordinator).** `settle [level=LS###] [quiet=1.5] [skip=0] [timeout=180]`
   answers `done` once, continuously for `quiet` seconds, the resume, travel and swap are finished, Spyro is in
   the level, no streaming level is still wanted-but-not-loaded/shown (`levels.pending`), he is not falling, and
   no cinematic (`lib/igc.lua`) or text box (`lib/dialogue.lua`) is up. Judged every 0.2 s in the game: **1.6 s**
   on a settled level and after a travel, against >= 12 s for the old three answers 4 s apart.
   `Wait-LevelSettled` in the coordinator calls it and falls back to the old loop when the deployed probe
   answers "unknown command" (older checkouts).
4. **Cutscenes and level intros (same `settle`).** A cinematic that is up while settling gets a real Space (the
   `SkipCutscene` binding: Gamepad top face, SpaceBar, left mouse in `DefaultInput.ini`) through the key helper
   (`lib/realkeys.lua`), once a second; a text box gets Enter (`dialogue.advance`). Nothing is ended or closed
   from Lua (the "drive the game like a player" rule). Log: `settle: <cinematic|text box> up in LS###; pressed ...`.
   No intro played in the measured runs (the save's levels are visited), so this path is untested in the queue.
   **Spyro 2's level entry cutscene plays before the pawn exists**, so `settle` never saw it: it was most of Spyro 2's
   ~31 s "load". The resume (`lib/resume.lua`) now presses a real Space once a second while it loads with no pawn and
   no menu, from 3 s in (Spyro 1 loads in ~4). Zephyr (LS213): game pick to Spyro in 12.0 s with 8 presses, was ~31
   (`tools/tests/game/intro_skip.ps1`, queued `-Level LS213`, 2026-12-13).
   **A travel inside Spyro 2 keeps the pawn through the level's intro movie** (an MP4 played by
   `PortalTransporterTarget_Fade_C.PlayFMV`, with no IGC actor, so `lib/igc.lua` never saw it either; Spyro falls
   through the void behind it). So the no-pawn rule pressed nothing, and every travel sat through its movie: 33-35 s
   a level, LS202's two movies the whole 90 s timeout (the FPS-limits level ranking, 2026-12-13). Both travel and
   `settle` now read the game's own state (`lib/gamestate.lua`: `FalconGameStateBase.theCurrentGameState`, 3 in play,
   5 in a cutscene or intro movie), kept and IsValid-checked, a few microseconds a read, only while travelling or
   settling. Travel presses Space while it reads 5, Spyro loaded or not. `settle` presses Space only in 5: Space is
   Jump, and igc once reported a cinematic for 30 s in LS204 while Spyro was in play, so settle's 29 presses were 29
   jumps (igc's class cache, keyed on addresses that the next level's classes reused, and its "IGC in the class name"
   rule were fixed too). When the state reads something else but igc says a cinematic is up, settle waits without a
   press and believes the game after 20 s; when the state can't be read, igc decides as before.
   `tools/tests/game/cutscene_skip.ps1` (queued `-Level LS201`): LS204 13.2 s, LS202 14.6 s, LS213 13.2 s, each 2-4
   skip presses with the state reading 5, settle 1.7 s with no press and no jump, 2026-12-13.
   **A text box left over by a travel never closes (LS229, 2026-12-14).** The per-level FPS ranking marked LS229
   (Dragon Shores) invalid: settle pressed Enter on a text box there for 60 s. LS229 itself is fine: fresh, it has no
   dialogue widget at all and settles in 1.6 s. The box was Zoe's pre-fight speech from LS227 (Ripto's arena, "Spyro,
   we want to help you fight Ripto! Elora is using the Orbs..."), which comes up a few seconds after arriving there
   (4 s in the repro, game state 5 while it is up); the ranking travelled on with it up. Its speaker
   (`Spyro_IGC_DoEvent_506` in `LS227_Enemy`) is the box's `callback actor`, the one thing that closes it: Enter only
   skips the text, shows "Continue" and hands the reply to that actor (`UI_Dialogue_C`'s `HandleKeyDown`,
   `return reply`). A travel (`BP_LoadIntoLevel`) streams the speaker out
   with LS227, and `Spyro_IGC_Base`'s end-play (`IGC Shutdown`) never hides the box. The HUD, which a travel inside
   one game keeps, still holds it: `UI_Dialogue_C` in `UI_DialogueFrame_C` in the HUD's
   `UI_GenericFullScreenContainer_C`, every step visible at opacity 1 and the container in the viewport. So it stays
   on screen in LS229, and settle's presses go through (text skipped, question shown, reply returned, input back to
   game-only) to nobody. Only the next conversation, which reuses the frame and replaces the box, or a restart
   removes it. It is not stale or off screen, not a question list and not a balloonist, and no key closes it; a
   player can't travel in the middle of a conversation. `lib/dialogue.lua` now logs a box still up after 4 presses
   with its speaker (`dialogue: text box still up after 4 presses: speaker gone, reply returned false, text "Spyro,
   we want..."`; the reply went out a press or two later). `tools/dialoguediag.lua` dumps every dialogue widget's
   state, text, speaker and parent chain up to the viewport; `tools/tests/game/settle_dialogue.ps1` (queued
   `-Level LS229`, `-Arguments '-Levels','LS204,LS202,LS213'` for the cutscene levels first) reproduces the case:
   LS229, LS227 until its box is up, LS229 again. Test `20261214_035559_775` (copy a): fresh LS229 settle 1.6 s, no
   dialogue widget; LS204 travel 15.0 s (2 skips), LS202 15.7 s (4), LS213 13.8 s (2), each settle 1.6 s, no jump;
   LS227's box up 2.5 s after its settle; back in LS229 settle failed on it after 15 s, no jump.
   **Handled (2026-12-14):** the probe's travel (`quicksave.travel`, so the command channel, the world tour, the
   sweeps and B all get it) finishes a conversation before it loads, as a player would: Enter (never Space: the
   game state can read 3) every 1 s through a box or question whose speaker is alive, until nothing has been up for
   1 s or 10 s pass, then the load; with the speaker already gone it loads at once and logs that the box stays.
   Settle fails at once on a box whose speaker is gone (`dialogue.speakerGone`), naming it and its text, instead
   of pressing until its timeout (nothing closes such a box: `UI_Dialogue_C`'s autoclose timer is never armed).
   Test `20261214_050951_781` (copy a, `-OrphanMustSettle -Levels LS204,LS202,LS213`, 169 s): LS227's box up 2.4 s
   after its settle; the travel to LS229 pressed it shut in 4 presses ("conversation over after 3.4 s", the travel
   8.5 s in all), no box on arrival, LS229 settled in 1.6 s, no jump; LS204 14.4 s (2 skips), LS202 15.4 s (4),
   LS213 14.0 s (2), each settle 1.6 s, no jump. Once answered, Zoe's speech does not come back on a second visit,
   so the immediate error is a separate run from a fresh game (`-BareLoad`: a bare `BP_LoadIntoLevel` leaves the
   box behind); offline it is `cmd_test.lua`'s q6, and `tools/tests/travel_test.lua` drives the travel's side.
   **Straight into a test's level.** A request with `-Level` has the coordinator write that level into the probe's
   resume note while the game is closed, so the restart picks the right game and lands in the level: no game swap
   and travel after the restart (that path crashed at exe+0x115F48B, 2026-12-13). The travel stays as a fallback
   when the probe is not in the level after settling.
5. **Steam settle (`tools/Restart-Game.ps1`).** Waits until Steam has logged `AppID 996580 no longer tracking PID <pid>`
   for each process it closed (read from the tail of `gameprocess_log.txt`, 0.25 s polls), plus 1 s, instead of a
   fixed 15 s. Not `Remove 996580 from running list`: game copies are tracked under the same app id, so that line
   only comes once every copy is gone (seen 2026-12-13 with copies a and b running). A copy keeps its fixed 3 s; the fixed wait is the
   fallback when the log is missing, and it gives up waiting after `-SteamSettle` + 10 s. The deploy
   (`-WhileClosed`) now runs while Steam lets go rather than after. The scan check polls every 0.5 s (was 3 s),
   the wait for the resume line every 1 s (was 5 s). Expected: close ~19-20 s -> ~14-15 s.
6. **Measuring.** `result.json` gets `scriptStarted`; `tools/Measure-GameTestTimes.ps1` splits each test into the
   steps above (older results estimate the script start from the state answers, marked `~`).


## Trimmed replays (`replay take=<id> cap=<fps> from=<s> to=<s>`)

A test usually checks a few seconds of a take. `from=` starts the run at a recorded frame instead of the take's
start; `to=` ends it once its clock passes that time (`tools/replay.lua`, `trimStart`).

- **Start frame.** The latest frame at or before `from` where the recording's trace (`_ref.csv`) has Spyro
  walking, not charging, and the input row has no button held: little state in flight there. The log says
  which (`replay: trimmed: starting <take> at 7.967 s (asked 8.00; the latest quiet frame) at x,y,z yaw v`).
- **What is restored.** Spyro's position, facing and velocity from that trace row (the velocity is set when play
  starts; the 1 s settle on the spot holds him still), the camera heading and control rotation from that frame's
  input row, the stick the engine held then, and every other character where the recording's character trace had
  it at that frame (`actorstart.read(take, at)`). The run's clock starts at the recorded time, so its trace lines
  up row for row with a full run and with the recording. The sublevel reload, chests and player-ready handling
  are the same as for a full run.
- **What is not.** Enemies killed before the start frame are alive again (the character trace has no per-frame
  dead flag; the dead list is the take's start), AI timers and targets, gems and chests collected on the way, and
  the camera's own follow state. Pick `from` in a quiet stretch before the part being checked.
- **Check (2026-12-13, test `20261212_235222_480`, LS102_20261116_230304 at 30 FPS, from=8 to=19, two full and two
  trimmed runs, `tools/Compare-ReplayTraces.ps1`):**

  | pair, Spyro's 3D gap | 8-14 s max / median | 8-18 s max / median | 8-19 s max |
  |---|---|---|---|
  | full2 vs full1 (the replay's noise) | 2.18 / 0.01 | 2.43 / 1.96 | 19.30 |
  | trim1 vs full1 | 1.61 / 1.38 | 1.87 / 1.61 | 11.65 |
  | trim2 vs full1 | 3.96 / 1.38 | 4.31 / 3.47 | 19.97 |
  | trim2 vs trim1 | 2.39 / 0.00 | 2.57 / 1.92 | 9.83 |
  | full1 vs the recording | 3.81 / 1.41 | 3.81 / 3.07 | 8.62 |
  | trim1 vs the recording | 2.29 / 0.05 | 2.29 / 1.41 | 9.98 |

  The trimmed part plays like the full replay, within its noise; the only large gap, at 18.4-18.8 s where a
  charge stops, is as large between the two full runs. The trimmed run starts closer to the recording (median
  0.05 units over 8-14 s) than the full run is at that point (1.41), since it starts from the recorded state.
  Wall time: 13.8 s against 24.4 s for the full take.

`tools/tests/game/fastloop_check.ps1` (queue with `-Level LS102`) repeats the settle timings and this check.

## Results: before and after, the same three tests

`tools/tests/game/loop_bench.ps1` (one state answer, one full replay at 30 FPS), queued as LS102 / LS213 / LS224
from a checkout of `main` (before) and from this branch (after), back to back on 2026-12-13. The coordinator was
still `main`'s, so the after runs have the probe's changes (menu) but not items 3 and 5; those were projected from
their own measurements, then measured once merged (below the first table).

Per step, medians (`tools/Measure-GameTestTimes.ps1 -Id *fastloop*`):

| step | before (3 runs) | after, probe changes only (10 runs) | after, with this branch's coordinator (projected) |
|---|---|---|---|
| close (incl. Steam) | 20.4 | 19.9 | ~15 (Steam's release line ~10 s + 1 s instead of 15 s, deploy inside that wait) |
| ue4ss | 10.6 | 9.8 | same |
| menu | 10.9 | **6.7** (4.1 s Continue; 3 s title hold: 8.0-8.6, 4 of 4 runs clean) | same |
| load, Spyro 1 / Spyro 2 | 3.8 / 31.4 | 3.7 / 25-33 | same |
| settle after the restart | 13-16 (three state answers 4 s apart) | same (`main`'s coordinator) | **1.6-1.8** (`settle`, measured) |
| settle after a travel or swap | 13-16 again | same | 1.6-1.8 again |
| **before the script, no swap/travel, Spyro 1 / Spyro 2** | ~60 / ~87 | **55 / 80** (797, 916, 163, 538 / 859) | **~37 / ~63** |

**Measured with the merged coordinator** (main `aa04bb2` + `472fc96`, from 01:42 on 2026-12-13; tests `20261213_013922_*`,
the regression suite from another checkout, run on the install and copies a-d at once):

| step | projected | measured (7 tests, median and range) |
|---|---|---|
| close (incl. Steam) | ~15 | **4.3** (3.8-9.8): Steam logs "no longer tracking" within a second of the exit, and the relaunch follows 1 s later |
| ue4ss | ~10 | 10 (8.1-13.9) |
| menu | 8.0-8.6 | 10.4 (8.5-10.8): five games starting together |
| load, Spyro 1 / Spyro 2 | 3.8 / 31 | 5.6 (4.3-5.7) / 31-32 |
| settle, plus the travel to `-Level` when there is one | 1.6-1.8 | 8.7 (4.6-12.7); the column runs from "back in" to the script, so it includes the travel, the probe round trips and the restart script's own tail |
| **before the script, Spyro 1 / Spyro 2** | **~37 / ~63** | **32.6-44.1 (4 tests) / 64.4 (2 tests)** |

So the close came in far under the projection and the menu, load and settle above it; with one game running at a
time the menu and load are the solo figures above. The first copy tests after the merge failed at once (`482`,
`535`, `591`: an empty Steam log path for a copy, fixed in `472fc96`); `Measure-GameTestTimes.ps1` now ignores a log
from before the test started, which such a test leaves behind.

The three tests, whole run (`result.json` seconds; which level the restart resumed into depends on the test
before it, so a swap or a travel to `-Level` adds to some):

| test | before | after (probe only) |
|---|---|---|
| LS102 bench (resumed in Spyro 2, swap) | 131.6 (`080`) | 114.9 (`317`) |
| LS213 bench | 116.4 (`197`, resumed LS102, swap) | 120.5 (`752`, resumed LS102, swap + a 40 s travel) / 107.3 (`859`, resumed LS213) |
| LS224 bench | 148.2 (`255`, resumed LS213, travel) | 90.6 (`426`, resumed LS102, swap) |
| LS102 bench, resumed LS102 (no swap) | - | 90.3 / 89.6 / 90.8 / 90.0 |

What is left, per test: ~10 s for the engine and UE4SS, the Spyro 2 level load (~30 s, the content itself), ~4 s
of Steam beyond the process exit plus the close, ~6 s of menu. The rest of a test's time is its replays: trim them
(`from=`/`to=`) to the part a test checks. A further cut would be not restarting at all between tests from the
same checkout (the deploy only matters when the checkout changes), which is the coordinator's call.
