---
name: spyro-fps-bug-hunt
description: Find, prove and fix framerate-dependent bugs in Spyro Reignited Trilogy (UE 4.19, UE4SS Lua) using this repo's own tools — AssetDump bytecode reading, the SpyroFpsProbe trackers, the world tour, the animation test room and the fix recipe. Use whenever the user reports or suspects something in Spyro behaves differently at high FPS (jumps, glides, charges, camera, enemies, NPCs, minigames, particles, animations), asks to triage a tour or compare-*.txt result, wants to check whether a flagged stop is real, or wants to turn a measured difference into a fix — even if they don't say "framerate bug".
---

# Hunting a framerate bug in Spyro

The goal is always the same: **every framerate must behave like 30 FPS**, the console tuning. A
"fix" that makes 30 FPS behave like 144 is wrong, because some glides are only possible at 30.

This repo already has the measuring tools. Don't write a new harness, don't hook
`Actor:ReceiveTick` globally, don't reach for FModel or `ObjectDump.txt`. Pick the existing tool
that fits the symptom, and spend your effort on deciding whether a difference is real. That
decision is where most of the time went on this project: most flagged differences turned out to be
noise.

Work in these stages. The user may come in partway through (for example "LS322/1556 looks real,
fix it"), so start at the stage that matches.

## 0. Is it already known?

Read the findings table in `CLAUDE.md` and grep `docs/findings/` and
`tools/tests/props/` for the character, level or mechanic.
Plenty of symptoms are already fixed, already measured as matching 30 FPS, or already ruled out
(thief chase: "not worth fixing"; Cupid: an arrow, not the framerate). If a doc exists, read it
before doing anything else. It records the false positives that have already cost days.

## 1. Offline triage, then read the Blueprint

Run `tools\Triage-Offline.ps1 -Level LS### ` (or `-Class <name>`) before any game run. It collects, for that
target, the docs and properties that already name it and every offline detector's rows: fixed per-tick steps
and one-tick events in Blueprints (`Scan-TickSteps.ps1`, `Scan-TickEvents.ps1`), native delays counted in whole
frames (`Scan-NativeTimers.ps1`) and predicted stalls from rest (`Predict-Stalls.ps1`). Together they cover the
Blueprint step, one-tick event, native timer and rounding-stall classes (`docs/process-review.md`). A row is a
place to measure, not a finding. For a feasibility idea (a new harness, a rebase, a port), look for an offline
count or a profile that decides it before spending a game run on it.

What they cannot see is native movement and camera code, collision at edges, particles and input sampling:
for those go to the character test room or a replay take (stage 2).

`build/AssetDump/AssetDump.exe <file.uasset> --code` disassembles the cooked bytecode. Find the
asset under the unpacked `chunk0|1|2\...\Plugins\<Plugin>\Content\` (mount points in `CLAUDE.md`).
Most logic is in `ExecuteUbergraph_<Class>`. Event and timeline stubs jump into it at an offset,
so read from that offset. Timeline lengths are in the `*_Template` exports.

These are the patterns that have actually caused bugs in this game, so look for these first. The
doc in brackets is the worked example.

| Pattern | Why it breaks at high FPS | Example |
|---|---|---|
| Fixed step per tick inside a timeline update or Tick (`+0.5` deg, `Counter + 1`) | Timeline update functions run once per tick, so the step is per frame | balloon-camera |
| Effect or notify that lives for one tick | Emits nothing when the tick is 3 ms | charge-dust, druid-energize |
| A phase measured in whole frames | Rounds to a different real-time length | jump-glide (zero-gravity hover) |
| A native delay or phase counted in frames (`m_cycleDelay`, `m_timeMax`, `DelayTimes`) | Lasts `(ceil(T*fps)+1)/fps`: longer at 30 | char-sparx, char-agent9; fix with `util.frameGap30` / `util.delayForFrameGap` |
| Low acceleration × tiny dt from rest | The requested move rounds to zero, so the character never starts | buzz-charge-run, sheila-buzz-walk, npc-stalls |
| Position far from origin + small per-frame delta | float32 quantization eats the step | sliding-walking, jump-glide (glide distance) |
| Blocked sweep returning zero displacement | Every blocked frame loses all speed, and there are more of them | charge-wall-stall, skelos-badlands |
| `Velocity` derived from a zero-length frame | NaN latches into anim BP variables | gem-thief-anim |
| Spawn velocity / muzzle offsets per frame | Particles spread differently | flame-breath |
| Segments or followers spaced per tick | They bunch up | fire-dragon |

Skip "turn on substepping" ideas. Never shrink `MaxSimulationTimeStep` below a frame: substeps
reproduce the sliding bug at 30 FPS and poison any comparison.

The static pass tells you where to look. It is not a result. Nothing is a finding until it is
measured.

## 2. Measure it with the right tool

| Suspect | Tool | Read |
|---|---|---|
| One character's animations / montages | the `enemy-animtest` skill (`tools/Test-EnemyAnims.ps1`) | `build\animtest\<stamp>_<enemy>\compare.txt` |
| Spyro's own movement (jump, glide, slide, charge, camera) | the probe (`ue4ss/DevMods/SpyroFpsProbe`) with the matching tracker switched on in its `config.lua`; F5/F6/F7/F8 set `t.MaxFPS` 30/60/120/0; quicksave V/B/L/N to repeat from one spot; G glide test. From a script or a Claude session, send these through `tools/Invoke-Probe.ps1` rather than keys: `cap 320`, `quicksave save`/`load`, `key G`, `teleport ... rel`, `state` | tracker log lines in `UE4SS.log`, `trace_*.csv`, `tools/Compare-Segments.ps1` |
| A stretch of real play (a whole level, or a route to one spot) | the `level-replay` skill: record a take once, then `Invoke-Probe.ps1 replay take=<id> cap=<fps>` per cap | `replay_<take>_compare.txt` (`tools/compare_replays.py`) |
| A playable character's own moves (walk, stop, turn, jumps, attack, fire) | the character test room by real keys: a script on `tools/tests/game/Sp3Char.ps1` (as `subjump.ps1` and `char_agent9.ps1`); a Spyro 3 sub-character ignores `lib/input.lua`, so post real keys or use the pad replay (`docs/pad-replay.md`). Judge every number against 30 FPS: a stop or jump that differs is a finding, never an "offset" | the script's table |
| Unknown: "something somewhere" or many levels | stage 1's triage per level first. The world tour (`tools/Tour-Unattended.ps1 -Caps 30,30,60,160`) measures coverage; as a bug finder it found nothing that got fixed in two full runs (`docs/process-review.md`) | `build\tour\<stamp>\compare-autotest.txt` and `compare-anims.txt`, never the log |
| A minigame | the probe's minigame recorder (M take, F1 mark, F2 retry, cap per take) | `minigame_*.csv` through `tools/Compare-Anims.ps1` |
| Nothing above covers it | a new tracker in the probe's `trackers/`, off by default in `config.lua`, documenting its own log lines | |

Before a run:

- Close the game before deploying (`tools/Install-UE4SS.ps1 -ModsOnly [-Probe]`). Deploying into a
  running game, or Ctrl+R, can crash this UE4SS build. Use `tools/Restart-Game.ps1` to get back
  into the level. Run `tools/Check-Lua.ps1` after any Lua edit.
- The scripts take the game window and the framerate cap. Tell the user before starting if they
  might be playing.
- **Log only what the run needs.** Every tracker, row read and trace costs game-thread time and disk,
  so before a run decide which outputs answer the question and turn everything else off:
  - `TRACE` (the session-long `trace_*.csv`, a 60-field row every frame; old ones in the probe folder
    reach 0.3–0.8 GB) is off unless no other output has the frames you need. A level replay writes its
    own per-run trace (`replay_<take>_run<cap>_*.csv`) whatever `TRACE` says.
  - `REPLAY_ACTORS` (every character in the level, every frame) only for NPC/enemy questions.
  - Trackers: only the ones whose lines you will read, plus any they depend on (`hits` keys its rows
    on the `charge` tracker's charge id). A tracker's own caps (e.g. `hits`' 8 stall lines per charge)
    keep it bounded; check a new one has them.
  - Flip them in the **deployed** probe's `config.lua` after `Install-UE4SS.ps1 -ModsOnly -Probe`
    (with the game closed), not the repo copy, so a test setup is never committed. The next
    `-Probe` deploy restores the repo settings.
  - A temporary debug `log()` in a fix gets a counter cap (first 40–60 calls), and comes out before
    the verification runs.
  Then check the reached FPS in the output (e.g. `avgFps`, or `n / sum(dt)` over a replay trace). A
  "320 FPS" pass that ran at 200 didn't test 320.
- **Keep a crash watcher running** for any session that restarts or drives the game:
  `tools/Watch-Game.ps1` (as a background monitor) restarts it through `Restart-Game.ps1` when a new
  crash folder or Windows "Application Error" for the exe appears, and ignores the shutdown fault a
  deliberate `Restart-Game.ps1` close sometimes produces (it stamps `restart.stamp`). When closing the
  game by hand before a deploy, write that stamp first, or the watcher relaunches the game under you.
- With the game running, drive the probe through `tools/Invoke-Probe.ps1` (the `cmd.txt` channel; see
  "Command channel" in `docs/probe.md`), not by sending keys. Every probe hotkey is `key <NAME>`.
  `state` reads the level, cap, reached FPS and position, and `eval <lua>` reads anything else. A
  command sent during a restart or a level load waits for Spyro.
- Trigger files written from PowerShell need no BOM:
  `[IO.File]::WriteAllText(path, text, [Text.UTF8Encoding]::new($false))`. With the game running,
  `Invoke-Probe.ps1 trigger <tool> [options]` has the probe write the file instead. Trigger files are
  still what the unattended scripts use: they are written before a restart and survive a crash.
- Scripts are PowerShell. Python is not installed. Time with the engine's dt or world time.

## 3. Decide whether it is real

This replaces any fixed "% difference" rule. A percentage threshold flagged 426 "findings" in the
first trilogy tour; the checks below left 20.

1. **Noise floor.** Run 30 FPS twice. The second pass is how far the stop lands from itself. A
   high-FPS difference smaller than that means nothing.
2. **Two fast caps must agree.** A framerate cause shows at both 60 and 160 (or 320), in the same
   direction and roughly the same size. A stop that just wandered goes somewhere different each
   time. If the direction flips between levels or runs, it's not the framerate.
3. **Above the frame-quantization bar.** Script presses land on frame boundaries, so a few units
   (two 30 FPS frames of walking, about 18 units) is input timing, not physics.
4. **Same punishment in every pass.** If Spyro was hit or knocked back a different number of times
   (count the damage montages), hold the stop back. `Compare-Autotest.ps1` does this.
5. **Same initial conditions.** A stop that starts a fixed number of *frames* after a teleport
   finds an enemy at a different point in its attack cycle at each cap (Cupid). Check that the
   teleport had landed and that montage positions at t=0 match. Also check where each pass
   started: in the montage sweep, root motion over different ground gave a repeatable false 20%.
6. **Repeat it.** Re-run a flagged montage on its own 2–3 times (`-Montage <name>`). A real
   difference repeats with the same sign and size. Particle counts (`fx`) vary between runs at a
   single cap, so only a difference that holds in every run counts.

When you report, say which of these checks the difference passed, with its numbers: floor, each
fast cap, agreement. "Charge drifts further at high FPS" isn't a finding. This is: "LS322/1556
charge: floor 0, 858 at 60, 898 at 160, agreeing within 91, same hit count".

## 4. Fix it

Follow "Hooking a Blueprint function (fix recipe)" in `CLAUDE.md`. Run `tools\Test-Rules.ps1` when it's
written: it checks the mistakes that have crashed the game or wrecked frame time (searches that miss, hit results
that weren't emptied, hooks outside `lib/lookup.lua`) and that the new module has a test. What it can't check is in
`CLAUDE.md`, "Rules only you can keep".

**Verify by A/B with the switch.** Measure with the fix off and on, at 30 and at a high cap: queue the same
script twice, once with `Request-GameTest.ps1 -FixOff FIX_<NAME>` (`docs/gametest.md`). The fix passes when high
FPS with the fix matches 30 FPS, 30 FPS stays the same with it on, and the fix-off run shows the bug: a run that
does not show it never exercised the bug, and verifies nothing. Do the fix-off run first on any hunt that takes
more than a day.

**Fix the class.** When the cause is one a fix already handles (rounding from rest: `npcwalk.lua`'s general rule;
a native frame-counted delay: `lib/util.lua`'s `frameGap30`), extend that fix or its helper instead of writing a
new per-character module, and rerun the matching scanner to see the other members of the class.

## 5. Write it up

- Measurements and conclusions go in the matching `docs/findings/*.md` (or a new one), not in
  `CLAUDE.md`. Include dates, caps and FPS reached, and the false leads you ruled out.
- New doc: add a row to the findings table in `CLAUDE.md` with its status
  (`fixed, verified` / `matches 30 FPS` / `measured, not worth fixing` / `open`).
- A new fix: a property that puts the bug back (`tools/tests/props/`), the doc's path at the top of the module, and a line in the mod's player-facing
  `README.txt` once it's verified.
- If the hunt exposed a harness artefact (the tour measuring something that isn't the game), write
  it in `docs/probe.md` and make the comparison script detect it. That's how the noise checks above
  came about.

## 6. Clean up once the fix is confirmed

Once the verification runs pass and the numbers are in the findings doc, remove what the hunt left
behind, so the next hunt doesn't trip over it and the probe folder doesn't fill the disk:

- Redeploy with the repo settings (`Install-UE4SS.ps1 -ModsOnly -Probe`, game closed) so the trackers and
  traces you switched on for the run are off again, and re-enable any mod you disabled
  (its `enabled.txt`).
- Delete this hunt's outputs from the deployed probe folder: its `trace_*.csv`, `hits_*.csv` and other
  tracker CSVs, and the replay runs (`replay_<take>_run*.csv` and their `_actors.csv`). **Keep the take**
  (`replay_<take>_inputs.csv`, `_ref.csv`, `_ref_actors.csv`, `_chests.txt` and its `replay_takes.txt`
  line): it is the regression test for the fix. Delete only files from this hunt (check the date);
  ask before deleting older ones.
- Delete scratch extracts and helper scripts from `build/` and the scratchpad, and remove temporary
  debug logging from the fix.
- Leave `resume.txt` pointing at a level the user plays, not a test spot.

## 7. Report

End with the evidence, not a verdict: one table per measured quantity, its value at 30 FPS and at each
high cap with the fix on and with it off (and the FPS each run reached), then a list of everything the runs
showed that the fix doesn't explain (a death, a stall, an outlier, a run cut short) and anything verified only
offline. Say "fixed" or "ready to merge" only when the fix-off runs show the bug, the fix-on runs match 30 FPS
and that list is empty; otherwise name what is missing. The branch stays committed and unmerged.
