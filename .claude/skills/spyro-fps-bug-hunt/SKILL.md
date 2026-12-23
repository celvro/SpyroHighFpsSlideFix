---
name: spyro-fps-bug-hunt
description: Find and prove framerate-dependent bugs in Spyro Reignited Trilogy (UE 4.19, UE4SS Lua) using this repo's own tools — AssetDump bytecode reading, the SpyroFpsProbe trackers, the world tour, the animation and character test rooms. Use before measuring any character, level or mechanic at 30 FPS and a high cap, whenever the user reports or suspects something in Spyro behaves differently at high FPS (jumps, glides, charges, camera, enemies, NPCs, minigames, particles, animations), asks to triage a tour or compare-*.txt result, wants to check whether a flagged stop is real, or wants to turn a measured difference into a fix — even if they don't say "framerate bug".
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

Check the findings table in `docs/index.md`, and grep `docs/findings/` and `tools/tests/props/` for the character, level
or mechanic. Read a matching doc first: it records what is fixed, what matches 30 FPS and the false positives.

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

Before a run, on top of the rules in `CLAUDE.md` (the coordinator, probe modes, deploying):

- **Log only what the run needs.** Decide which outputs answer the question and turn the rest off, in the deployed
  probe's `config.lua`, not the repo copy. `TRACE` stays off unless nothing else has the frames (a replay writes its
  own trace), and `REPLAY_ACTORS` is for NPC questions only. A temporary `log()` in a fix gets a counter cap.
- **Make the script fail when nothing happened**: the character never moved, died, or is no longer the player. Such
  runs have ended in a PASS.
- Check the FPS each run reached. A "320 FPS" pass that ran at 200 didn't test 320.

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
6. **Repeat it**, also when the answer is "matches 30 FPS": one run per cap settles neither. Re-run a flagged montage on its own 2–3 times (`-Montage <name>`). A real
   difference repeats with the same sign and size. Particle counts (`fx`) vary between runs at a
   single cap, so only a difference that holds in every run counts.

An AI that chooses at random, a death or a turn that could go either way needs several runs per version before it
counts for or against a fix.

When you report, say which of these checks the difference passed, with its numbers: floor, each
fast cap, agreement. "Charge drifts further at high FPS" isn't a finding. This is: "LS322/1556
charge: floor 0, 858 at 60, 898 at 160, agreeing within 91, same hit count".

## 4. Fix it, write it up, report

`CLAUDE.md` has the steps: "Hooking a Blueprint function (fix recipe)" for the fix, its proof and the write-up, and
"Rules only you can keep" for the fix on/off runs and when to call it fixed. Two things it doesn't say:

- **Fix the class.** When a fix already handles the cause (rounding from rest: `npcwalk.lua`'s general rule; a native
  frame-counted delay: `lib/util.lua`'s `frameGap30`), extend that fix or its helper instead of writing a
  per-character module, and rerun the matching scanner for the other members of the class.
- **A harness artefact** (the tool measured something that isn't the game) goes in `docs/probe.md`, and the
  comparison script learns to detect it.

## 5. Clean up once the fix is confirmed

- Redeploy with the repo settings (game closed) so the run's trackers and traces are off, and re-enable any mod you
  disabled.
- Delete this hunt's trace, tracker and replay-run CSVs from the deployed probe folder, going by their date; ask
  before deleting older ones. **Keep the take** (`replay_<take>_inputs.csv`, `_ref.csv`, `_ref_actors.csv`,
  `_chests.txt` and its `replay_takes.txt` line): it is the fix's regression test.
- Remove scratch files from `build/` and temporary logging from the fix, and leave `resume.txt` at a level the user
  plays.
