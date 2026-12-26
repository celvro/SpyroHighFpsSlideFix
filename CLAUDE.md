# SpyroFpsFixes

Mods for **Spyro Reignited Trilogy** (PC/Steam), built on **Unreal Engine 4.19**. Internal project name is `Falcon`. The shipped mod is a UE4SS Lua mod fixing high-framerate gameplay bugs.

**Target behaviour: every framerate must match 30 FPS** (the console tuning). Some glide distances are impossible otherwise, so a fix that makes 30 FPS behave like high FPS is wrong.

## Findings docs (read the relevant one before working on a fix)

Investigation logs live in `docs/`; each fix module in `ue4ss/Mods/HighFpsSlidingAndJumpFix/Scripts/fixes/` names its doc in its first lines. **Add new measurements and conclusions to the matching doc (or a new one, with a row in `docs/index.md` and a line below), not to this file.** `docs/index.md` has each doc's status, switches and tools.

- `docs/gametest.md`: queue in-game tests through the coordinator
- `docs/multicopy.md`: several game copies at once
- `docs/ini-tweaks.md`: "performance ini" mods, no gain
- `docs/native-port.md`: where CPU time goes; a C++ port would not show in FPS
- `docs/findings/multiplayer-spike.md`: several players in one game, no-go
- `docs/pad-replay.md`: pad session replay for every character
- `docs/mirror-play.md`: play at 30 while a 320 copy gets the same pad
- `docs/findings/replay-world-state.md`: what a level replay restores besides input (opened level, power-ups, random AI)
- `docs/findings/onplayerready-handlers.md`: handlers a replay's sublevel reload skips
- `docs/pad-standard.md`: rounds pad input before the game sees it
- `docs/findings/mirror-sync.md`: mirror play's sync button (L2, Insert): what the fast game takes over, what it can't
- `docs/findings/mirror-watcher.md`: judging mirror-play syncs offline (30 FPS and a fast copy on one pad)
- `docs/restart-loop.md`: faster test restarts, `settle`, replay trims
- `docs/video.md`: clips, side by side, contact sheets
- `docs/process-review.md`: how each bug was found and what it cost; detectors, skill and token measurements
- `docs/phone-workflow.md`: the Mod bug board, a page on this PC, and the sessions' task list
- `docs/measured-fixes.md`: every fix's measured numbers, linked from the Nexus description
- `docs/roadmap.md`: goal, definition of done, open items
- `docs/regressions.md`: the regression suite and its takes
- `docs/scanners.md`: offline scanners and triage
- `docs/cap-sweep.md`: at which framerate a replay first diverges
- `docs/coverage.md`: what counts as measured
- `docs/defeat-matrix.md`: enemies, bosses and minigames defeated at both caps, kill runs
- `docs/findings/stall-prediction.md`: static predictor of stalls from rest
- `docs/findings/origin-recenter.md`: world-origin rebasing, no-go
- `docs/reports/inbox.md`: Nexus posts and bug reports (Quick Slots Plus: `subnautica/` and `belowzero/` beside it)
- `docs/nexus-page/README.md`: the Nexus page as last seen (header, gallery, sizes); **read it instead of fetching Nexus**, update it after a page change
- `docs/findings/jump-glide.md`: jump and hover height, glide distance and start
- `docs/findings/sliding-walking.md`: braking slide, acceleration, stuck from standstill, turn from rest, stick release
- `docs/findings/braking.md`: stops from full speed
- `docs/findings/camera-follow.md`: camera behind a walk, leveling out
- `docs/findings/charge-turn-camera.md`: charge slip, steering, camera centering, stuck charge camera (one case open)
- `docs/findings/super-charge.md`: matches 30 FPS
- `docs/findings/skateboard-lizards.md`: skateboard lizards, gone after a mirror sync, framerate test open
- `docs/findings/skateboard.md`: skateboard riding matches, wipeouts stop too soon
- `docs/findings/ice-landing.md`: a charge landing on ice slides on slower at high FPS
- `docs/findings/charge-release.md`: a tapped charge is shorter at high FPS
- `docs/findings/charge-dust.md`: one-tick effects emit nothing
- `docs/findings/druid-energize.md`: Alpine Ridge green druid
- `docs/findings/fire-dragon.md`: Fireworks Factory dragon segments
- `docs/findings/thief-chase.md`: Gnorc thief speed, not worth fixing
- `docs/findings/flight.md`: Spyro 1 flight levels, match 30 FPS
- `docs/findings/char-byrd.md`: Sgt. Byrd
- `docs/findings/freed-dragon-walkin.md`: walk-in after freeing a dragon
- `docs/findings/frame-spikes.md`: hitches from `StaticFindObject` misses
- `docs/findings/charge-wall-stall.md`: charge stalls at walls and step edges
- `docs/findings/flame-breath.md`: stray flame lines
- `docs/findings/balloon-camera.md`: balloonist's and Spyro 3 rocket camera
- `docs/findings/dino-mines-rocks.md`: falling tunnel rocks
- `docs/findings/buzz-charge-run.md`: boss Buzz runs in place
- `docs/findings/buzz-standoff.md`: Buzz and a charging Spyro block each other, matches 30 FPS
- `docs/findings/sheila-buzz-walk.md`: Sheila stalls in Buzz's arena
- `docs/findings/char-sheila.md`: Sheila as the player
- `docs/findings/skelos-badlands.md`: lava lizard stuck, steam vent
- `docs/findings/turtle-soup.md`: Sunny Beach turtles, untested above 270 FPS
- `docs/findings/npc-stalls.md`: NPCs and enemies slow from rest (flying and swimming open)
- `docs/findings/bamboo-barrels.md`: Bamboo Terrace barrel spin
- `docs/findings/frozen-altars-lasers.md`: roof lasers hit per tick
- `docs/findings/s3-reports-2026-11.md`: Spyro 3 player reports (skateboard wipeouts and laps open)
- `docs/findings/sheila-sand-blocks.md`: Seashell Shore sand blocks
- `docs/findings/char-sparx.md`: Sparx's shooter levels
- `docs/findings/gem-thief-anim.md`: gem thief runs in his idle pose
- `docs/findings/char-agent9.md`: Agent 9
- `docs/findings/animations.md`: every character's animations, first level measured
- `docs/findings/bentley-push.md`: Bentley's push blocks
- `docs/findings/char-bentley.md`: Bentley's moves; walk start and position grid
- `docs/ue4ss.md`: UE4SS install, profiling, Lua GC
- `docs/tools.md`: packaging, Vortex, tool notes
- `docs/findings/tour-2026-11.md`: first trilogy tour, charge cluster open
- `docs/findings/s3-tour-2026-12.md`: Spyro 3 tour at 320, charge start open
- `docs/probe.md`: log lines, columns, hotkeys, commands
- `docs/findings/frame-rate-ceiling.md`: uncapped FPS, what the mods and the game cost

## Game install

- Game root: `C:\Program Files (x86)\Steam\steamapps\common\Spyro Reignited Trilogy`
- Executable: `Falcon\Binaries\Win64\Spyro-Win64-Shipping.exe` (launched through `Spyro.exe`)
- Paks: `Falcon\Content\Paks\pakchunk{0,1,2}-WindowsNoEditor.pak` (version 4, unencrypted index). Mod paks go in `Falcon\Content\Paks\~mods\` as `*_P.pak`.
- User config (overrides pak config): `%LOCALAPPDATA%\Falcon\Saved\Config\WindowsNoEditor\`
- UE4SS log: `Falcon\Binaries\Win64\ue4ss\UE4SS.log`. Crash dumps: `%LOCALAPPDATA%\Falcon\Saved\Crashes\*\UE4Minidump.dmp` (read with `build/DumpInfo/DumpInfo.exe <dmp>`, and pipe that through `tools/Resolve-Ue4ssStack.ps1` to turn `UE4SS.dll+0x...` into function names — it needs the local build's `UE4SS.map`, and it is how the world tour's crash was found in one go instead of bisected). A **hang** writes no crash dump: take one of the frozen process with `dbghelp`'s `MiniDumpWriteDump` (type `0x1000`; `comsvcs.dll MiniDump` writes a file only admins can read) and read it with `DumpInfo <dmp> --threads` (`docs/probe.md`, "Touching a text box during a replay").

## Unpacked reference content (read-only, never modify)

Unpacked into `Falcon\Content\Paks\chunk0|chunk1|chunk2`, each relative to its pak's mount point:

| Folder | Mount point        | Top-level dirs         |
|--------|--------------------|------------------------|
| chunk0 | `../../../`        | `Engine/`, `Falcon/`   |
| chunk1 | `../../../Falcon/` | `Content/`, `Plugins/` |
| chunk2 | `../../../Falcon/` | `Content/`, `Plugins/` |

So `chunk1\Plugins\Levels\...` is the game path `Falcon/Plugins/Levels/...`. Project config is in `chunk0\Falcon\Config\`. Game content is split into plugins under `Falcon/Plugins/` (`Characters`, `Levels`, `GameplayCommon`, …). Audio is Wwise.

## Rules that are tests

`tools\Test-Rules.ps1` runs every rule and property in `tools/tests/props/` plus the offline Lua tests. It needs no game and no AI, and the commit hook in `.githooks/` runs it (once per clone: `git config core.hooksPath .githooks`). **Run it after editing code or these files, and don't restate in prose what it checks.**

- **A bug that was fixed, or a mistake worth a warning, becomes a test, not a comment.** A property (`H.property`) names what must hold and carries the old bug in `breaks`; the run puts that bug back and fails if the property doesn't notice, or if the code it names is gone. An anti-pattern in the text becomes a rule (`H.rule`) with a `bad` and a `good` sample. How to write them: the top of `tools/tests/props/harness.lua`, and `Harness.ps1` for PowerShell (`*.props.ps1`).
- **Comments say in one or two lines what the code can't.** No history, dates, measurements or take ids: those go in `docs/`. A list that starts with Usage, Log lines, Commands, Columns, Options or Keys may be longer.
- Every module in `fixes/` needs a property or an offline test.

## Rules only you can keep

Only what no test can see belongs here, a few lines each, without history.

- **Worktree sessions stay off GitHub**: no `git fetch`/`pull`/`push`/`ls-remote`, no `gh`, no github.com fetches. Rebase onto local `main` only after a merge has moved it; merging and pushing happen in the main checkout when the user asks.
- **Work in parallel where parts are independent and it saves time**: a script for mechanical work (few tokens), subagents only for parts that need judgement, small things yourself. **Before measuring a bug, pick what shows it most cheaply** (logs, screenshots or video) and say why; confirm the fix with all three, off and on, at 30 and a high cap, and say so if one of them can't show the bug.
- **Load the `spyro-fps-bug-hunt` skill before measuring a suspected framerate difference.** Whether the answer is "bug" or "matches 30 FPS", repeat the run at each cap and check a second fast cap before believing it.
- **A high-cap run below 320 FPS is the top-priority bug**, ahead of the work you were doing: a bug that only shows above that framerate goes unseen. Find out why (probe mode, other processes, the level's own limit: `tools/tests/game/fps_ceiling.ps1 -Take <id>`, queued `-Exclusive -Main`) and report the framerate reached and its cause with the result (`docs/findings/frame-rate-ceiling.md`).
- **High-cap runs switch the probe to `mode replay actors=off`** (`actors=on` only if the run reads the actor trace) and back to `mode full` afterwards. Turn on only the trackers a run needs. **Shadows are off in every game**, the player's included, and tests run with vsync off; the coordinator and `Restart-Game.ps1` do both. A bug a player reported is tested with vsync on and off, with the framerate reached in each.
- **Before asking to merge a branch, run `/simplify` and then `/code-review` on it**, apply what they find, stamp the tip (`tools\Set-ReviewStamp.ps1 -Simplify -CodeReview`), merge `--no-ff`, and verify it: `tools\Test-Rules.ps1`, plus the fix's regression entry through the coordinator for game code (`tools\Queue-Regressions.ps1 -Only <name> -Wait`). **After every merge into `main`, run `tools/Update-AfterMerge.ps1`** (main checkout only), and start the coordinator again in its own terminal if it says so.
- **Call a fix "ready" or "fixed" only with the evidence in hand**: fix on and off against 30 FPS at each cap, the fix-off run showing the bug, and every anomaly in the runs (deaths, stalls, outliers, short runs) explained or marked unexplained. Say "offline only" when no game run backs it. Under ~0.2 ms a frame is drift until it repeats across launches.
- **While `tools/Coordinate-GameTests.ps1` runs, it owns the game**: queue a script with `tools/Request-GameTest.ps1` instead of deploying or restarting (`docs/gametest.md`); `-FixOff FIX_X` runs it with that fix off, for the A/B. High caps, cap sweeps and frame-time measurements are queued `-Exclusive`. One short, focused check per request; say at once if the queue is paused or held, and count queued requests from the queue, not the commands.
- **The coordinator closes itself once every test is done** (60 s with nothing queued or running; `-IdleExitSeconds 0` keeps it open), and `Request-GameTest.ps1` starts it again in its own window when none runs. Never leave one running idle. While it runs a test, its input guard keeps the player's keys and mouse out of the game windows and keeps them topmost without focus (`tools/Start-InputGuard.ps1`; Alt+Tab gets out).
- **A branch the user has asked to merge once tested goes first in the queue**: `tools\Set-MergeWaiting.ps1 <branch or checkout folder>` before queueing its tests (priority 1000 over everything; `Update-AfterMerge.ps1` drops it once merged).
- **A game test that stands still on purpose says so first** (`Invoke-Probe.ps1 'wait <seconds> <reason>'`): the coordinator stops a test after 60 s with nothing moving in the game (`docs/gametest.md`).
- **Close the game before deploying or editing deployed scripts.** A hot reload (Ctrl+R, or `Install-UE4SS.ps1 -ModsOnly` while it runs) can crash this UE4SS build.
- **Never search for an object that may not exist every frame** (`StaticFindObject`, `FindAllOf`): a miss costs ~10 ms. The mod is tested for this; in the probe, cache the hit and put a cooldown on the miss.
- **Check `IsValid` again before touching an object kept from an earlier frame.** A freed one crashes the game, and `pcall` doesn't catch that. `IsValid` can't see a reused address, so don't key a cache on the address alone.
- **A Blueprint hook's callback runs after the function body**, whichever of pre and post it was registered as.
- **Name a take worth keeping** in `tools/takes/names.txt` (`<level>-<what happens>`, id, what it is for) the day it is recorded: `tools/Clean-Takes.ps1` deletes unnamed ones for good. Hand-recorded takes can't be made again, so name those first.
- **Empty a struct out-param table before each call** (`util.clearHit`); leaving the param out throws.
- Per-frame errors log once: look for `error:` in `UE4SS.log` before trusting a test.
- `tools/Invoke-Probe.ps1 trigger <tool> [options]` writes a trigger file safely; from PowerShell, write one without a BOM.
- Disassembly: the exe's `.text` is encrypted on disk. `tools/Read-GameVtables.ps1 -OutExe` writes a decrypted copy from the running game for `dumpbin /DISASM /RANGE:...` (VS 2022); `tools/Find-PropertyParams.ps1` finds property offsets.

## Hooking a Blueprint function (fix recipe)

Examples: `fixes/balloon.lua` and `fixes/dragon.lua` (level Blueprints), `fixes/dust.lua` (Spyro's Blueprint), `fixes/buzz.lua` (an enemy's ReceiveTick, per actor).

1. **Find the code**: `build/AssetDump/AssetDump.exe <file.uasset> --code`. Most Blueprint logic is in `ExecuteUbergraph_<Class>`. Event and timeline stubs just jump into it, e.g. `Timeline_0__UpdateFunc` → `ExecuteUbergraph_X(7650)`, so read from that offset. Timeline lengths are in the `*_Template` exports. Timeline update functions run once per tick, so any fixed step inside one is per frame.
2. **Function path**: `/<Plugin>/<path under Content>/<Asset>.<Asset>_C:<Function>`, where the plugin is the folder under `Falcon/Plugins/`. Example: `chunk0\Falcon\Plugins\GameplayCommon\Content\LevelMechanics\...\BalloonTransporter.uasset` → `/GameplayCommon/LevelMechanics/.../BalloonTransporter.BalloonTransporter_C:Timeline_0__UpdateFunc`.
3. **Look it up without polling**: at load, call `lookup.watch("/Script/Engine.BlueprintGeneratedClass", "<Asset>_C", state)`, where `state` has `retryIn = 0, lookups = 1`. Then in `update()` call `lookup.find(state, path)`, which only spends lookups granted when the class is created.
4. **Register the hook**:
   - **Classes that stay loaded** (the player Blueprint): use `lookup.registerBlueprintHook(state, path, cb, cb, name)` once.
   - **Level Blueprints** (and characters that load with a level, like bosses): UE4SS keeps the hook by the function's path, so it outlives a level load although the function object is replaced. Register each callback once per session through `lookup.registerOnce`: a second `RegisterHook` makes the callback run twice per call. `RegisterHook` can fail while the level is still loading (`UFunction::Func 0x0`), so keep `lookups >= 1` and retry, and give up after `lookup.MAX_FAILURES`. `lookup.hookLevelFunction(target, cb, name)` does all of this and returns "hooked" once per load, for per-level state (used by `fixes/buzz.lua` and `fixes/sheila.lua`).
   - Put fixes that only hook or patch level content in `levelFixes` in `main.lua`: they run without a pawn. Fixes that act on Spyro go in `pawnFixes`.
5. **Callback**: `context:get()` is `self`, and parameters are read with `param:get()`. The callback runs after the body, so correct the result rather than the inputs. Wrap it in a guarded function: on the first error, `pcall` the body, set `fix.failed`, undo engine changes and log it once. Make it idempotent: act once per call, e.g. keyed on `engine.frame` plus the actor address. Wrap it in `profiler.wrapHook(name, cb)`: hooks run outside the timed tick, so that is the only way `PROFILE` measures them.
6. **Inside the callback**:
   - For dt, use `engine.worldDeltaSeconds(actor)` (times the actor's `CustomTimeDilation` if the Blueprint's timing uses it), not `engine.dt`, which is from the tick.
   - Leave frames alone unless `util.aboveReferenceFps(dt)`.
   - Pass out-params (e.g. `SweepHitResult`) and struct arguments as tables reused at module level, so the hook doesn't allocate every frame. Empty a reused struct out-param table before every call (`util.clearHit`).
   - To move a component, call its `K2_Set*`/`K2_Add*` function. Writing `RelativeRotation`/`RelativeLocation` directly doesn't update the transform.
7. **Wire it up**: add a `FIX_*` switch to `config.lua`, the module to `main.lua`, a findings doc plus its row in `docs/index.md` and its line above, and a `README.txt` line once it's verified.
8. **Prove it three ways**: a property whose `breaks` puts the bug back (`tools/tests/props/`, required by `Test-Rules.ps1`); a regression entry to `tools/regressions.json` whose take and measurement fail with the fix off and pass with it on (`docs/regressions.md`), and record a short video clip of it at 30 and at a high cap (roadmap item 13; small encodes and one contact sheet per clip). Put the clip paths in the findings doc.

## Repo layout

- `ue4ss/Mods/HighFpsSlidingAndJumpFix` — the shipped mod, published as "High FPS Gameplay Fixes" (`VERSION` in `main.lua`; player-facing `README.txt` in the mod folder). `Scripts/`: `config.lua` (every `FIX_*` and profiling toggle; a player's `settings.txt` in the mod folder overrides `FIX_*` switches through `lib/settings.lua`, and releases ship `settings.example.txt` generated from `config.lua` instead), `lib/` (log, cached engine handles, lookup/hook bookkeeping, UE 4.19 movement math), `fixes/` (one module per fix), `profiler.lua`, `main.lua` (the tick). A fix module returns `{ name, enabled, update(ctx) [, reset()] [, disable(ctx, err)] }`; `main.lua` builds `ctx` once per frame, runs fixes in order, and on error calls `disable` and drops that fix.
- `ue4ss/DevMods/SpyroFpsProbe` — per-frame logger for investigating framerate bugs (see `docs/probe.md`). `Scripts/`: `config.lua` (a switch per tracker, the trace CSV and the optional row reads, plus profiling), `lib/` (log, the per-frame row, the trace CSV, object dumps, level streaming queries, the per-tracker profiler), `trackers/` (one module per measurement, each documenting its log lines), `tools/quicksave.lua` (V/B/L/N), `tools/scansweep.lua` (a `scansweep.txt` trigger file: travels every level and scans it, building `routes.txt` for the world tour), `main.lua` (`sample()`, keys, notifications). Shared frame state (previous row, ids of the measurements in progress) is in `lib/state.lua`; everything else is local to its tracker. A tracker that `config.lua` turns off keeps its constants but every function on it becomes a no-op, so it costs nothing per frame.
- `tools/Install-UE4SS.ps1 [-ModsOnly] [-Probe] [-Uninstall]` — installs UE4SS (staged in `tools/bin/ue4ss-dist/`, gitignored) and the Lua mods. Use `-ModsOnly` after editing Lua. Files in its `$SeedOnly` list (`routes.txt`) are only copied when the deployed mod has none, never overwritten: the game writes to them.
- `tools/Sweep-AllGames.ps1 [-Games 1,2,3] [-Levels ...] [-Range ...] [-Resume]` — runs the scan sweep over all three games unattended: a game per run (the cross-game switch is a no-op), restarting the game and resuming from `scansweep_progress.txt` when it crashes or stalls, and pulling the stops into the repo after each game. `sweepall.stop` in the probe folder ends it.
- `tools/Tour-Unattended.ps1 [-Caps 30,30,60,160] [-Levels ...] [-Scripts ...] [-Resume]` — runs the world tour to the end unattended: restarts the game and resumes from `autotest_progress.txt` on a crash or a stall, saves each launch's `UE4SS.log` (it is truncated per launch, and the trackers' lines are nowhere else), concatenates the per-launch CSVs into one, and runs both comparisons into `build\tour\<stamp>\`. **Read `compare-autotest.txt` and `compare-anims.txt`, not the log.** `tourall.stop` in the probe folder ends it. It refuses to start while the probe's per-frame trace CSV is on, which would write tens of GB over a night.
- `tools/tests/game/Sp3Char.ps1` — dot-sourced by a playable character's test (`subjump.ps1`, `char_agent9.ps1`, `char_bentley.ps1`): takes over the character, puts it in the sky test room (probe `tools/sp3char.lua`), resets it home out of free look, runs each cap in the light probe mode, posts real keys, and writes REGRESSION lines judged against the 30 FPS run. Use it for a new character test.
- `tools/Test-EnemyAnims.ps1 -Enemy <name or class path> [-Montage ...] [-Caps 30,320] [-Level ...] [-Restart]` — one character's animations at 30 and 320 FPS, away from any level: the probe builds a flat floor in the sky (`tools/testroom.lua`), puts Spyro on it, spawns the character and plays every montage it has (`animtest.txt` with `spawn=`). Starts the game if it is not running, and writes `build\animtest\<stamp>_<enemy>\compare.txt`. The `enemy-animtest` skill (`.claude/skills/`) is the how-to.
- `tools/Watch-Game.ps1 [-MaxRestarts 5]` — restarts the game through `Restart-Game.ps1` (resuming the probe's level) whenever a new crash folder or Windows "Application Error" for the exe appears. Run it as a background monitor in any session that drives the game. It ignores the shutdown fault a deliberate restart sometimes causes: `Restart-Game.ps1` writes `restart.stamp` in the probe folder, and so must anything else that closes the game on purpose.
- `tools/Invoke-Probe.ps1 <command> [-Timeout s] [-Async]` — drives the running probe through `cmd.txt` and prints its answer from `cmd_result.txt` (`lib/cmd.lua`; exit 0 ok, 1 error, 2 no answer). `state`, `cap 320`, `travel LS103`, `replay take=<id> cap=320` (waits for the run to end), `key <any probe hotkey>`, `trigger <tool> ...`, `eval <lua>`; `help` lists them. **Prefer it to sending keys through computer use.** See "Command channel" in `docs/probe.md`.
- `tools/Compare-ReplayActors.ps1 -Take <id> [-Class <text>] [-All]` — every character (not Spyro) between the recording of a level replay take and its runs (`-All`: every run, one column each), from the `_actors.csv` the recording and each replay write (`lib/actortrace.lua`, config `REPLAY_ACTORS`): per class and per character the largest position gap, and for each move from a standstill the time to 50/90% of its top speed and the distance in its first 0.5 s. **Use it instead of reading per-frame data.** Reference: the recording (for older takes without one, the newest 30 FPS run); `-Reference`/`-Run` also take two recordings (one per framerate, for characters that wander at random). The `npc-accel-check` skill is the how-to.
- `tools/Test-Regressions.ps1 [-Only <names>] [-Caps ...]` — replays each shipped fix's take (`tools/regressions.json`) at 30 and 320 FPS and prints a pass/fail table; exit non-zero on a failure. Run it through the coordinator before a release with `tools\Queue-Regressions.ps1 -Wait`: one request per level, each starting the game in it (`docs/regressions.md`).
- `tools/Record-Clip.ps1 (-Replay -Take <id> -Cap <n> [-Baseline] | -Start/-Stop)`, `tools/Make-SideBySide.ps1`, `tools/Make-ContactSheet.ps1` — short video clips of a replay through ffmpeg (**never OBS**; it films this folder's game window alone), a side-by-side of several, and a contact sheet for review (`docs/video.md`). From a session, queue `tools\tests\game\video_clip.ps1 -Take <id> -Cap <n> -Label '<text>'` with `-Level LS### -Exclusive`.
- `tools/Sweep-ReplayCaps.ps1 -Take <id> [-Caps ...] [-Metric Gap|Final|Stall|Npc] [-Repeat n] [-Bisect] [-FromRuns <dir>]` — replays one take at each cap, labels the framerate each run really reached, and reports the first cap where it diverges from 30 FPS (`docs/cap-sweep.md`).
- `tools/Get-Coverage.ps1` — offline: which level x character/ability entries have been measured at 30 and a high cap, the classes never measured and a ranked 'record next' list, into `build\coverage\coverage.md` (`docs/coverage.md`; self-test `tools\tests\Test-Coverage.ps1`).
- `tools/Find-TestRuns.ps1 [-Level LS###] [-Script <text>] [-Fix <text>] [-Status passed|failed|...] [-Last n]` — offline, a second: the history of every finished game test (level, cap and framerate reached, fixes off, verdict). **Look here before queueing a test that may have run already.** `-Rebuild` rewrites it from the coordinator's `done` folder.
- `tools/Watch-GameTest.ps1 (-Log [-Pattern <regex>] | -Shot | -Video [-Seconds n]) [-Level LS###] [-Test <id>]` — looks into another session's running test, now or the next time a level comes up: its log lines, a picture or a clip (`docs/gametest.md`, "Looking into other tests"). **Try it before queueing a test only to see or read something.**
- Results other sessions need (kill runs, animation tests, regression reports) go to the **main checkout's** `build\`, from any worktree (`tools/TestRuns.ps1`, `New-ResultFolder`).
- `.claude/agents/` — roles a session can start as (`claude --agent <name>`): `nexus` (the Nexus pages, comments and bug reports; asks before each change) and `screenshots` (captures and clips, uploads nothing).
- `tools/tasks.js` — the sessions' task list: `list`, `add`, `start`, `set`, `done`, `drop` (`docs/phone-workflow.md`; test `node tools\tests\tasks_test.js`). A hook tells each session its row's id and what to write.
- `tools/Open-Board.ps1` — opens the Mod bug board (http://localhost:8766): `tools/board/` serves it, keeps its cards in `build\tasks.db`, and starts and answers the sessions that do its jobs. Read and write a card with `node tools/board/store.js` (`docs/phone-workflow.md`).
- `tools/mod-bench/` — the scripts and the session start the board uses; `tools/Package-ModBench.ps1` packs it as a desktop extension for the older claude.ai page.
- `tools/Get-JobCost.ps1 [-Session <id>]` — offline: a session's model, effort, steps and token cost from its log, for the board's job log (`docs/phone-workflow.md`).
- `tools/Get-LevelFps.ps1` — offline, seconds: the average framerate high-cap tests reached per level and day, into `build\coverage\level-fps.json`; the board's level map draws it (`docs/phone-workflow.md`).
- `tools/Get-CoverageBoard.ps1` — offline, ~30 s: runs the coverage and defeat reports and joins them into `build\coverage\board.json`, which the board's coverage section draws (`docs/phone-workflow.md`).
- `tools/Get-DefeatMatrix.ps1 [-HighCap 120]` — offline, ~10 s: the stricter view, whether each enemy, boss and minigame was defeated or finished in a recording at 30 and a high cap, by whom, and how to fill each gap (tour, hand take, minigame take), into `build\coverage\defeats.md` and `.json` (its `summary` line is for the dashboard; `docs/defeat-matrix.md`; self-tests `tools\tests\Test-DefeatMatrix.ps1`, `lua tools\tests\actortrace_deaths_test.lua`). Its gaps are filled by kill runs (`tools/Queue-KillRuns.ps1 [-Cap 320]`: one coordinator request per level running the world tour's kill mode, `tools/worldtour/kill.lua`, which attacks each enemy class with the weakness `tools/Get-EnemyWeakness.ps1` read from its Blueprint state machine; `lua tools\tests\killplan_test.lua`) and by hand takes listed in `build\coverage\hand-takes.md`.
- `tools/Scan-TickSteps.ps1`, `tools/Scan-TickEvents.ps1` — offline, ~5 s over all chunks: Blueprint code that steps by a fixed amount per tick, and notifies/effects/timers that a high framerate can skip or repeat, ranked into `build\scan\` (`docs/scanners.md`).
- `tools/Scan-NativeTimers.ps1 [-Only <text>]` — offline, ~10 s: Spyro 3 native ability durations and per-frame steps from Blueprint defaults, each with its whole-frame length at 30 and 320 FPS, into `build\scan\native-timers.txt` (`docs/scanners.md`).
- `tools/Triage-Offline.ps1 (-Level LS### | -Class <text>) [-NoScan]` — offline, seconds: the first step on a new level, character or report; every scanner's and the stall predictor's rows for that target plus the docs and properties naming it, into `build\triage\` (`docs/scanners.md`).
- `tools/Scan-RandomStates.ps1` — offline, ~6.5 min: every character whose AI chooses at random (a random next state, a Wander state), written to the probe's generated `lib/randomstates.lua`, which the level replay uses to feed the recording's draws back (`docs/findings/replay-world-state.md`).
- `tools/Predict-Stalls.ps1` — offline: per character class, the framerate above which a move from rest rounds to zero, with npcwalk coverage and measurements (`docs/findings/stall-prediction.md`).
- `tools/Compare-Tours.ps1 [-Old <dir>] [-New <dir>]` — new, gone, worse and better findings between two world tours (default: the two newest); `Tour-Unattended.ps1` runs it at the end into `compare-tours.txt`.
- `tools/Clean-Takes.ps1 [-Apply] [-Days 2] [-KeepRuns 3]` — deletes recorded takes without a name that nothing has replayed for days, and old runs of the rest, in every game; compresses what stays. Without `-Apply` it only lists them.
- `tools/Get-NexusReports.ps1` — dedupes a snapshot of the Nexus Posts and Bugs tabs (read in the built-in browser by `tools/nexus/Read-NexusPage.js`; the Nexus APIs and plain HTTP can't) of this mod and both Quick Slots Plus pages into `docs/reports/`, an inbox per page (the mod list is in the `.js`). Run daily by the scheduled task `nexus-reports`, which starts a session per new bug to check it and sends a desktop push.
- `tools/Sync-Routes.ps1 [-Pull] [-Push] [-Force]` — moves the world tour's stops between the deployed probe folder and the tracked seed `ue4ss/DevMods/SpyroFpsProbe/routes.txt`. `-Pull` (the default) brings recorded stops into the repo to be committed; run it after a scan sweep. **The stops exist nowhere else** — an earlier route was lost because the file was only ever in the game folder.
- `tools/Package-Release.ps1` — release zip `build/release/HighFpsGameplayFixes-<VERSION>.zip`, game-root layout, with `vortex_override_instructions.json` (`setmodtype dinput`) so Vortex deploys to the game dir. Any file a tagged release shipped that the current version dropped is written into the zip as a one-line comment, since extracting over an old install can't delete files. Needs a UE4SS experimental build (`LoopInGameThreadAfterFrames`).
- `tools/Package-UE4SS-Release.ps1` — `build/release/UE4SS-for-Spyro-<version>.zip` (only change: engine version 4.19 in the packaged settings). UE4SS is MIT: never strip its `LICENSE`/`LICENSE.txt`/`README.txt` credits.
- `tools/Config.ps1` (shared paths, `$env:SPYRO_GAME_DIR` override), `tools/Zip.ps1` (`New-ZipFromEntries`)
- `tools/Save-GameSnapshot.ps1` / `tools/Restore-GameSnapshot.ps1` — named copies of `FalconSave.106.sav` in `build/saves/` (progress only, not position; restore refuses while the game runs)
- `tools/Compare-Segments.ps1` — probe airborne segment stats
- `tools/Find-PropertyParams.ps1`, `tools/Read-GameVtables.ps1`, `tools/Find-ExeReferences.ps1` — exe reverse-engineering helpers; `tools/Capture-FlameParticles.ps1` — read-only particle sampler
- `tools/DumpInfo/` — minidump reader (`dotnet build tools/DumpInfo -c Release -o build/DumpInfo`)
- `tools/AssetDump/` — cooked UE 4.19 `.uasset` reader (`dotnet build tools/AssetDump -c Release -o build/AssetDump`; `AssetDump.exe <file.uasset> [--export <name>] [--no-props] [--code] [--hex]`; `--code` disassembles Blueprint bytecode; `--placements <dir>...` lists the actor classes each level map places or imports, `docs/defeat-matrix.md`)
- `build/` — generated output (gitignored)

## Tooling

- Scripts are PowerShell. Python is not installed (the `python` on PATH is the Store stub).
- Edit `.ps1` and other CRLF files with the Edit tool, not perl or sed. Write a multi-line commit message to a file and `git commit -F` it.
- Lua 5.4 interpreter (matches UE4SS): `winget install --id DEVCOM.Lua --exact`, installed to `%LOCALAPPDATA%\Programs\Lua\bin` (`lua`, `luac`, `luarocks`). `tools/Check-Lua.ps1 [-Path ...]` byte-compiles every `.lua` in both mods with `luac -p` and reports each parse error — run it after editing Lua, before reinstalling, to catch typos and 5.3-isms without a game restart. It cannot run the scripts: they need UE4SS globals.
- `tools/Test-Rules.ps1 [filter]` — every rule, property and offline test; the commit hook runs it.
- `tools/tests/` — the Lua that *can* run outside the game, because it reaches it only through modules that can be stubbed. `lua tools\tests\scansweep_test.lua` drives the scan sweep's state machine (every level, each option, travel and game-switch failures, the stop file, the resume) and exits non-zero on a failure. `lua tools\tests\igc_test.lua` does the same for `lib/igc.lua`'s freed-actor guard: its fake actors record any access made after they were freed, which is the crash that cost the world tour every run (run against the pre-fix file it reports six failures, all `GetClass` on a freed actor). `lua tools\tests\leftstick_test.lua` checks `input.sendLeftStick` (the level replay's left stick) against a model of Spyro's ground-movement Blueprint: every frame of a replayed key or analog sequence must consume the same input as the recording. `lua tools\tests\cmd_test.lua` drives the command channel (`lib/cmd.lua`): parsing, keys, commands waiting for Spyro, and the started/done commands. Add a test here for any tool whose logic is separable from the engine.
- No pak build pipeline (restore `tools/Build-Mod.ps1` + repak from commit 50c1467 if an asset or config pak is ever needed). Edit `.uasset`/`.uexp` with UAssetGUI or FModel set to UE4.19; ship the matching `.uexp`/`.ubulk`.
