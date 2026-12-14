# Frame-rate ceiling: what the mods cost (2026-11-19, replays 2026-12-12)

Uncapped replays reached only ~196–265 FPS (Stone Hill ~250–265, Zephyr ~200–220) with both mods and the
probe's trace on. Question: how much of that is the two Lua mods?

**Answer: the probe was the big one, ~0.8 ms of CPU a frame, and it is now ~0.1–0.2 ms.** Most of it was
`UEHelpers.GetPlayerController()` (an object-array walk) called twice a frame. The fix mod costs 0.22 ms a frame
in Zephyr and 0.40–0.45 ms in Stone Hill, most of that the new NPC walk fix (`fixes/npcwalk.lua`). UE4SS's own
global hooks cost nothing measurable. The GPU is never the limit (busy ~1.7–2.1 ms a frame). Frames also stop
at a 320 FPS cap (3.125 ms) outside the game, so "320+" is not reachable on this machine whatever the mods do.

## How it was measured

- **Frame times come from PresentMon 2.2.0**, the copy installed with CapFrameX
  (`C:\Program Files (x86)\CapFrameX\PresentMon\PresentMon-2.2.0-x64.exe`). It needs no admin because the user is
  in *Performance Log Users*. Command: `--process_name Spyro-Win64-Shipping.exe --timed 6 --terminate_after_timed
  --no_console_stats --output_file x.csv`. Columns used: `FrameTime`, `CPUBusy`, `CPUWait`, `GPUBusy`.
  `tools/Measure-FrameTime.ps1` wraps it.
- **Spyro stood still at the level start**, where `Restart-Game.ps1`, `travel` and `swap` put him (Zephyr rel
  -2931,-2790; Stone Hill rel -1598,2184). The camera was left alone.
- **The probe was switched on and off at runtime, with no restart.** An `eval` replaces the global `pcall` with a
  wrapper. When `_G.PERF.off` is set and the wrapper is handed main.lua's `sample` (found as the main.lua function
  with a `setFpsCap` upvalue), it runs only `cmd.update`, so the command channel still works. The probe's hooks
  and `NotifyOnNewObject` callbacks stay registered. Each pair of rows below alternated on/off in 6–8 s windows,
  4 rounds per configuration.
- **Turning the fix mod off meant restarting the game**, with its `enabled.txt` renamed while the game was closed.
- **Same-session on/off differences are reliable to ~0.05 ms.** Comparisons across restarts are only good to
  about ±0.2 ms.
- **The game window was in the background** (the Claude app had focus) for every measurement.

## Results (averages over 3–4 windows; "CPU" = PresentMon CPUBusy)

| Session | Level | Probe | Fix mod | FPS | Frame ms | CPU ms |
|---|---|---|---|---|---|---|
| S1 old probe, fresh | Zephyr LS213 | on | on | 248 | 4.04 | 3.91 |
| | | sample off | on | 283 | 3.53 | 3.07 |
| S1 old probe, after swap | Stone Hill LS102 | on | on | 282 | 3.54 | 3.17 |
| | | sample off | on | 315 (cap) | 3.17 | 2.37 |
| S2 new probe, fresh | Stone Hill LS102 | on | on | 316 (cap) | 3.17 | 2.25 |
| | | sample off | on | 319 (cap) | 3.13 | 2.14 |
| S2 new probe, after swap | Zephyr LS213 | on | on | 282 | 3.55 | 3.12 |
| | | sample off | on | 299 | 3.35 | 2.88 |
| S3 new probe, fresh | Zephyr LS213 | on | **off** | 305 | 3.28 | 2.84 |
| | | sample off | **off** | 313 | 3.19 | 2.79 |
| S5 new probe, UE4SS `HookAActorTick`/`HookUObjectProcessEvent` = 0 | Stone Hill LS102 | on | on | 316 (cap) | 3.17 | 2.32 |
| | | sample off | on | 319 (cap) | 3.13 | 2.22 |

- **Probe cost, measured on vs off in the same session**: 0.85 ms CPU in Zephyr and 0.80 ms in Stone Hill with the
  old probe. With the new probe it is 0.11 ms in Stone Hill, 0.24 ms in Zephyr after a game swap, and 0.06 ms in
  Zephyr fresh. In Zephyr that is 248 → 282–305 FPS, and Stone Hill now sits on the cap with the probe on.
- **What is left with the probe sample and the fix mod both off**: 2.8 ms CPU in Zephyr, about 350 FPS before the
  cap. That is the game itself, plus UE4SS, plus one Lua callback a frame.
- **The 320 cap is outside the game.** Frames bunch at exactly 3.125 ms (the monitor is 320 Hz) and `CPUWait` rises
  as they do. The game presents with SyncInterval 0 and tearing allowed (Hardware: Independent Flip), so the cap
  is the driver's: G-SYNC with V-Sync, or a Max Frame Rate setting. `t.MaxFPS 0` cannot get past it.
- **Not measured: the game without UE4SS.** Getting from the title screen into a level needs the probe's resume.
  But turning off UE4SS's two engine-wide hooks did nothing (S5 vs S2: 2.22 vs 2.14 ms, within noise), so UE4SS
  alone is not the ceiling.
- **The replays' 196–265 FPS included more than these idle numbers.** A replay moves through the level, writes
  `REPLAY_ACTORS` rows (0.11 ms in Stone Hill, `docs/probe.md`), sends real keys, and had the old probe's 0.8 ms on
  top.

## Inside the probe (old code, Zephyr, runtime timers)

The timers were installed with `eval`: each per-frame function was wrapped with a `GetAccurateRealTime` clock
costing 3.3 µs per read, and that clock cost was subtracted from each figure. The whole `sample()` came to
≈0.68 ms net:

| Item | ms/frame |
|---|---|
| `UEHelpers.GetPlayerController()` ×2.1 (main.lua `sample`, `lib/resume.lua`, cmd polls) — `FindAllOf("PlayerController")`, 0.075 ms each | 0.25 |
| `row.build` (ROW_CAMERA 0.04, ROW_STICKS 0.011, ROW_CHARGE_TAG 0.015, the rest unconditional) | 0.19–0.22 |
| `trace.writeRow` (TRACE) | 0.034 |
| `tools/replay.lua` `update` while idle | 0.025 |
| `cmd.update` | 0.02 |
| `minigame.update` (a failed `fopen` of `minigame.txt` every frame, 11 µs) | 0.01 |
| every tracker and tool `update` together | < 0.03 |

The rest of the 0.8 ms measured on vs off is outside `sample()`: garbage collection of the ~17 KB a frame the
probe allocates (~4.6 MB/s at 270 FPS), and UE4SS's per-frame callback.

**Fixed (deployed, measured above as S2/S3):**
- `lib/controller.lua` (new) keeps the PlayerController while `IsValid()` holds and searches again at most every
  0.25 s when there is none, the way the fix mod's `engine.getPlayerController` does. `main.lua` `sample` and
  `lib/resume.lua` use it. The resume still gets back from the title screen (12 s and 40 s in this session's
  restarts).
- `tools/minigame.lua` looks for its trigger file every 10 frames instead of every frame.
- `lib/row.lua` reuses one `IGetIsCharging` out table instead of making a new one every frame (see the leak below).
- Not changed: `lib/cmd.lua`'s `context()` still calls `UEHelpers.GetPlayerController()`, but only every 10th frame
  (POLL_FRAMES) or when a command is queued, ≈0.008 ms/frame.

## Inside the fix mod (`PROFILE` + `GC_PROFILE`, standing still)

| Level | fixes avg | share of frame | allocation | of which NPC walk fix | worst frame in a 10 s window |
|---|---|---|---|---|---|
| Zephyr LS213 (Sergeant Tub) | 0.22–0.23 ms | 6.3–6.8% | 4.39 KB/frame | 2.24 | 22.6 ms (a collection freeing 16.2 MB) |
| Stone Hill LS102 (8 rams) | 0.40–0.45 ms | 12.1–13.6% | 14.8 KB/frame | 12.6 | 81.9 ms (a collection landed inside) |

The rest is camera centering switch 0.78, walking 0.64 and the tick's own reads 0.73 KB/frame, the same as in
2026-09 (`docs/ue4ss.md`). "fixes avg" includes the collector's incremental steps, which run inside whatever
code allocates. So the more garbage a fix makes, the more of the collector's time it is charged with.

**`fixes/npcwalk.lua` costs ~38 µs plus ~1.6 KB of garbage per walker per frame, even while the walker stands
still.** For every walker, every frame, `correct()` reads `actor.CharacterMovement` and calls
`IsComponentTickEnabled`, `IsPlayingRootMotion`, `GetWorldDeltaSeconds` (twice when tracked),
`K2_GetActorLocation`, `RequestedVelocity`, `Velocity` and `GetCurrentAcceleration`. Only then does it return on
"standing still". The garbage is enough for a collection every few seconds at 300 FPS, and each collection is a
20–80 ms hitch. Players get that too, not just the probe.

Per-call prices in this UE4SS build (probe `eval`, 5000–20000 calls each): `IsValid` 0.2 µs, primitive property
read 0.4, object property read 1.0, struct property read (`Velocity`, `RequestedVelocity`) 0.8,
`cmc.Acceleration` read 2.0, `GetWorldDeltaSeconds` 2.0, `IsComponentTickEnabled` 5.6, `GetCurrentAcceleration`
6.0, `IsPlayingRootMotion` 9.0, `K2_GetActorLocation` 11.8. A UFunction call is 5–12 µs, a property read about
1 µs.

**Fixed (2026-11-19).** `fixes/npcwalk.lua` now:
- Checks an idle walker (not tracked, not stepping, not blocked) with property reads only: `Velocity`, then
  `RequestedVelocity`, then `Acceleration`, and returns before the UFunction calls when it is standing still.
- Looks at an idle walker again only every 1/120 s (a quarter of a 30 FPS frame, so a move start is still seen
  inside the 30 FPS frame it falls in; frames of 1/120 s or longer look every frame). Each struct read is a new
  Lua table of ~260 B, so the fast path alone still left 8 idle rams at 6.2 KB/frame.
- Reads the frame's world delta once, from the player controller.
- Keeps each walker's `CharacterMovement` once it has existed for 0.5 s and the component has a movement mode.

Two of those broke Sergeant Tub on the way (he never left the cannon after a probe reset), and both are
written up in the code:
- **Sharing the first walker's world delta.** The streamed-out Tub stayed valid for a while with a world delta
  of 0, so the new Tub's idle wait never counted down.
- **Keeping the component from the first frame.** The reloaded Tub's component was replaced after he was
  registered, and the kept one stayed valid at mode 0 with no velocity.

Measured in Stone Hill (8 idle rams, ~320 FPS, `PROFILE` + `GC_PROFILE`): fixes avg **0.40–0.45 → 0.19–0.20
ms**, allocation **14.8 → 4.4 KB/frame**, of which the NPC walk fix **12.6 → 2.25**. The fix mod's 4.4 KB is
the same as Zephyr's before this fix existed. Behaviour unchanged:
- Rams: t90 0.32 s in 4 uncapped runs of `LS102_20261116_233040`, against 0.33 at 30 FPS.
- Tub: walks off from a probe reset and stops at (−3661 to −3662, 1482) in 3 runs, against 30 FPS's
  (−3665, 1480).

**The suggestion this followed (written before the fix):**
- Check an idle walker first, using property reads only (`Velocity`, `RequestedVelocity`, and the `Acceleration`
  property, which holds what `GetCurrentAcceleration` returns). Do that for walkers that are not tracked, not
  stepping and not blocked, and skip the calls when it is idle. This should bring an idle ram down to about 5 µs
  and well under 1 KB.
- Keep each walker's `CharacterMovement` (as `engine.characterMovement` does for the pawn).
- Read `GetWorldDeltaSeconds` once per frame for all of them: it is the same world.
- That would save about 0.3 ms a frame in Stone Hill, and most of the fix mod's garbage.

## UE4SS leaks a registry reference for every out-param table

In the deployed UE4SS (v3.0.1-1133, built 2026-09-20), every UFunction call that is passed a table for an out
param `luaL_ref`s the table and never releases it. Measured with `#debug.getregistry()` over 1000 calls:

- `GetAccurateRealTime(ctx, {}, {})`: +2000 entries.
- `IGetIsCharging({})`: +1000, and the same with a reused table.
- `cmc.Velocity` and `K2_GetActorLocation()`: +0.

Upstream fixed this in `5e627997b` (2026-10-09, `LuaUObject.cpp`, `luaL_unref` after the out-params are copied
back). The user's clone `~/code/RE-UE4SS` already has that commit, so the v4 upgrade planned in `docs/ue4ss.md`
brings the fix.

What it costs until then:
- **A reused out table leaks only a registry slot.** A fresh table every call leaks the table as well. The probe's
  `row.build` made a fresh one every frame, which is now fixed.
- **The registry is one table, and the collector marks it in one step.** A registry of millions of entries makes
  every collection cycle slower. The runtime timers above read `GetAccurateRealTime` ~60 times a frame and drove
  the probe's registry to 3.26 M entries in a few minutes; a full collect then took 131 ms with 130 MB live, and
  only a restart clears that.
- **Both mods' `PROFILE` read the clock with two out tables.** So a long profiling session slowly gets slower;
  keep profiling runs short.
- **The fix mod's own out-param calls are rare**: `spyro.isCharging` only while charging; the balloon, dragon and
  glide `SweepHitResult`s only on corrected frames.

## Other things checked

- **UE4SS's default mods** (BPModLoaderMod, ConsoleEnablerMod, CheatManagerEnablerMod, ConsoleCommandsMod,
  BPML_GenericFunctions, Keybinds, enabled in `ue4ss/Mods/mods.txt`) do no per-frame work. They only register
  hooks for level loads, `ClientRestart` and console commands.
- **`StaticFindObject` misses**: none per frame in either mod. The probe's `FindAllOf` calls outside the two
  `GetPlayerController` calls run once per run or per level (`actortrace.open`, `invuln` once per pawn,
  `playerready`/`actorstart` at resets).

## Replays toward the real cap: probe run modes and a cheaper actor trace (2026-12-12)

The roadmap's tool 8. The question was how fast a level replay can run with the probe loaded. With
everything on, Cloud Temples had reached only ~186 FPS (`jump-glide.md`), hiding thresholds above that.

**Answer: the probe's cost during a Zephyr replay is now ~0.45 ms a frame, down from ~1.2 ms, and the
replay runs at 262–285 FPS, up from 202–225.** That is with `mode replay actors=off`; it is 250–253 FPS
with the actor trace kept. What is left is the game itself moving through the level: with the fix mod
switched off as well, the same replay ran at 267–268. Standing still, the game reaches 348 FPS in replay
mode. So 320 is reachable idle, but not as an average along a Zephyr route on this machine. The 320 FPS
driver cap of 2026-11-19 was not in force this time (frames went past 3.125 ms in Independent Flip).

### Method

- **Everything went through the game test coordinator**: `tools\tests\game\frame_ceiling.ps1`, queued
  with `tools\Request-GameTest.ps1 -Level LS213`.
  - One launch per configuration. A test that closes the game is reported as a crash, so `PROFILE` on and
    the fix mod off were separate requests, each made with that change uncommitted in the worktree.
  - Each request resets to the start of the take `LS213_20261119_151147` (Zephyr, 39 s, `replay-reset`)
    and waits until Spyro stands still, uncapped (`cap 0`).
- **Replay framerate comes from the run's own trace**: rows over summed `dt`. Same take, `cap=0` every
  run, the modes alternated within a launch.
- **The probe's share comes from `PROFILE` windows of 10 s.**
  - `main.lua` now wraps `replay`, `quicksave` and `invuln` in profile buckets as well.
  - `replay_timers.lua`, sent with `-EvalFile`, gives a bucket of its own to each per-frame function the
    replay tool calls through a module table.
  - Profiling itself costs a little (two clock reads per bucket per frame), so these are upper bounds.
- **PresentMon is unreliable here.** From the second window of a launch on, most windows wrote no CSV,
  even with a retry. Windows where the game was not in front ("Composed: Flip") seemed 20–40% slower than
  "Hardware: Independent Flip" ones; that was PresentMon missing presents, not the game slowing down
  (2026-12-13, "What limits the framerate" below). Idle numbers below come from the few clean windows;
  replay numbers do not depend on PresentMon.
- **Noise.** Other sessions were busy on the same machine (AssetDump scans and the like), and the same
  configuration varied by ±15 FPS between runs. Read the replay rows as ranges, not points.

### Where the probe's time went (`PROFILE`, ms per frame, Zephyr)

| Phase | full mode | replay mode | replay, actors off |
|---|---|---|---|
| Idle at the take's start | 0.22–0.24 (row 0.18, trace 0.03, replay 0.02) | 0.09 (row 0.08) | — |
| Replay, before the actor-trace change | 1.20–1.26 | 1.11–1.17 | — |
| of which `actortrace.sample` (52 characters) | | 0.57–0.69 | |
| of which `anim.state` / `input.apply` / `input.sendLeftStick` / overlay | | 0.08–0.10 / 0.06 / 0.05–0.06 / 0.01 | |
| Replay, after the actor-trace change | 0.92–0.99 | 0.73–0.82 (actor trace 0.31–0.40) | **0.42–0.47** |

- **The rest of `replay` is about 0.2 ms**: its own code and local helpers.
  - `writeTraceRow`'s `inputDiagnostics`: three UFunction calls a frame.
  - `driveCamera` and `gameTurnedCamera`.
  - The trace row's `string.format` and write.
  - These were left alone: the trace columns are the replay's result, and `tools/replay.lua` is being
    edited by another session.
- **`anim.state` (0.1 ms) pays for failed `pcall`s on Spyro every frame**: `FalconEnemy` is absent on him,
  and each failure builds an error message. A cache of "this actor has no FalconEnemy" would save most of
  it. Not done: `lib/anim.lua` is shared with the tour.

### Replay framerate (PROFILE off, uncapped, trace rows over summed dt)

| Launch | full | replay | replay, actors off |
|---|---|---|---|
| Before (old actor trace, 2026-12-12 22:41–23:01; the last two of each with PROFILE on) | 202, 211, 218, 217 | 222, 192, 221, 232 | — |
| After, fix mod on | 242, 234 | 250, 253 | 262, 285 |
| After, fix mod **off** | 220 | 238 | 268, 267 |

- The fix mod's cost does not show at this noise level: 0.2 ms a frame in Zephyr when measured
  (above), which is ~15 FPS at 270.
- Idle in replay mode (PresentMon): 348.5 FPS, CPUBusy med 2.68 ms. Idle in full mode: 314 FPS,
  CPUBusy med 2.91 ms.

### What changed

- **`lib/mode.lua`, `config.MODE`, `mode full|replay|off [actors=on|off]` on the command channel.**
  - `replay` runs only the command channel, resume, the Sparx top-up, quicksave's reload and the replay
    tool, on `row.buildLite`.
  - `off` runs the command channel only.
  - `actors=` sets `REPLAY_ACTORS` for the runs that follow.
  - `docs/probe.md` covers it; `tools/tests/mode_test.lua` is the test.
- **`lib/actortrace.lua`: a character standing still keeps its row.** With zero velocity and its movement
  mode unchanged, it gets its last standing row under the new time, without its location and rotation
  being read again.
  - The row is refreshed at least every 1/30 s of take time. So a character moved without a velocity (a
    moving base) shows up within one 30 FPS frame.
  - The file format is unchanged. In Zephyr, 88% of rows are standing still.
  - 0.57–0.69 → 0.31–0.40 ms a frame. `tools/tests/actortrace_test.lua` is the test.

### Still open

- **A replay with the actor trace still costs ~0.3–0.4 ms in Zephyr.** That is three struct reads per
  moving character, plus a `string.format` and a write for every row. Writing only rows that changed
  would need `tools/Compare-ReplayActors.ps1` to fill the gaps.
- **Cloud Temples (LS224) was not re-measured.** Its takes are 7–11 s. Its ~186 FPS on 2026-12-12 was the
  full probe with the old actor trace.

## Why cap-320 tests fall short (2026-12-13)

Tests through the coordinator at cap 320 reached a median of 285 FPS over 90 runs (lowest 153). `tools/tests/game/fps_ceiling.ps1` replayed one Seashell Shore take (`LS305_20261213_194518`, exclusive, main slot) twice per probe mode and sampled every other process's CPU around each run:

| Probe mode | fps reached | Other processes |
|---|---|---|
| `mode full` (the default, what most tests run in) | 222.5, 214.1 | 1.5–1.8% of the machine |
| `mode replay actors=off` | 256.1, 259.5 | 1.7–1.9% |

- **Background load is not it** when the run is exclusive: everything else together used under 2% of the 20 cores.
- **The probe's full mode costs ~40 FPS here** (~0.7 ms a frame). Most sessions' tests never switch it, which is the largest fixable cause.
- **The rest is the game itself plus the fix mod**: Zephyr reaches 267 with both mods off, and LS305 is in the same range, so 320 is out of reach on this CPU in the heavier levels. The game and render threads each take ~3 ms a frame (`docs/native-port.md`).
- **Copies working beside a run** cost far more (153–157 against 243–247, `docs/multicopy.md`); frozen copies remove that.

So a high-cap test should run in `mode replay` (and `actors=off` unless it needs the actor trace), and judge against the level's own ceiling rather than a flat 320.

## What limits the framerate, measured in the game (2026-12-13)

The question behind this section: why don't our tests reach 320 FPS? The user expects this CPU to reach 320 everywhere, and has seen 500–600 FPS in uncapped runs of their own. The candidates were Windows (throttling, hybrid cores, focus), the way the window is shown, overlays, engine config caps, neighbours, and the levels themselves.

**Answer: two limits, depending on the level.**

- **The frame**: 280–310 FPS. Consecutive 5 s windows vary ±5%. The median frame is 3.2–3.6 ms, and 5% of frames take over 5.1 ms.
- **The threads**: the game thread is 88–99% busy; the render thread takes 1.4–3.0 ms a frame; the GPU is busy ~1 ms.
- **The game thread's time**:
  - 2.0–2.3 ms is the game's own code.
  - 0.45–0.5 ms is Windows: mostly `SetEvent` waking other threads, `QueryPerformanceCounter` and the heap.
  - 0.24–0.27 ms is UE4SS (the fix mod plus the probe's command channel), and 0.15 ms PhysX.
  - 14–16% of its samples are waits: for the render thread, and UE4's frame-rate wait.
- **Every Spyro 1 level presents at 301–320 FPS standing with vsync on**: held by vsync, not by its work. The cost barely depends on how many actors are loaded (719 to 2871). The other games, measured with vsync off, are in "Per level" below.
- **Nothing reached 500–600 FPS.** The fastest window measured, Stone Hill standing with vsync off, reached 401 FPS with the game thread busy ~2.4 ms a frame. 500–600 would need a frame under 2 ms.

- **Windows' throttling, focus, priority and core choice change nothing.** The game thread already runs on a P-core at 4.79 GHz.
- **NVIDIA Instant Replay was recording the game the whole time.** It cost ~4%. It is now off.
- **A covered or hidden game window runs as fast as an uncovered one.** PresentMon just miscounts it: in "Composed: Flip" it misses half or more of the presents.
- **Graphics barely matter.** The copies' low graphics gain 7%; 1920x1080 gains nothing; the GPU is busy ~1 ms a frame.
- **No frame cap from the settings is in force at `cap 0`.** Each of these was switched live, and none moved the framerate past the ±5% noise:
  - the player's `FrameRateLimit` (320), and vsync in a heavy level (see the next bullet for light ones);
  - the engine's `FixedFrameRate`;
  - frame-rate smoothing, which the pak turns on.
- **The Steam overlay waits for vblank on the render thread while `r.VSync` is 1.** It spends 9–16% of that thread's time there.
- **The CPU sampler's "os ~1.1 ms" on the game thread was mostly waiting** (`cpu_profile.ps1` counts waits as busy). Real Windows work is ~0.5 ms.
- **Exclusive tests may now run in a game copy.** Since the coordinator's frozen batch mode, an `-Exclusive` request can land in a copy, with low graphics and composed presents. A framerate measurement meant for the main game should pass `-Main` (new in `Request-GameTest.ps1`).

### Method

- `tools/tests/game/fps_limits.ps1`, queued `-Exclusive -Level LS305`.
  - Spyro stands where Seashell Shore puts him. The probe is in `mode off` (command channel only), `cap 0`, and the fix mod is on.
  - Each step changes one thing, waits 2.5 s, then measures 6 s.
- **FPS is the game's own**: the probe's frame counter (`ping`, one count per engine tick) over the window.
  - In these first runs the frames were counted over a slightly longer span than the window's time, so the game FPS in the next three tables reads ~3% high. The gap to PresentMon in Independent Flip is that: 325 against 315, for example. Comparisons within a table hold.
  - The scripts now time the count from ping to ping.
- **Thread CPU** comes from the process's thread times, split into user and kernel. The game thread is the first thread; the render thread is the busiest of the others.
- **PresentMon** (one capture per test, split by QPC time) gives CPUBusy, GPUBusy and the present mode.
- **nvidia-smi** gives the GPU's clock, P-state and encoder sessions.
- Output: `build\fpslimits\<stamp>\summary.txt` and `steps.json`.

The machine:

- i7-12700K: logical CPUs 0–15 are P-core threads, 16–19 are E-cores.
- RTX 5080 and a 320 Hz 1920x1080 monitor, Windows 11 24H2.
- Power plan "Bitsum Highest Performance" (minimum and maximum processor state 100%), timer resolution 1 ms, no Process Lasso.
- `Win32PrioritySeparation` is 0x18 (long fixed quanta, no foreground boost). That is the user's setting and was left alone; with focus making no difference, it doesn't matter here.

### Windows: throttling, hybrid cores, focus (none matters)

Steps are cumulative, in this order. NVIDIA Instant Replay was still recording during this test.

| Step | game FPS | game thread ms a frame (kernel) | render thread ms |
|---|---|---|---|
| bg: window not in front | 296 | 3.32 (0.46) | 2.73 |
| fg: in front, focused | 297 | 3.32 (0.69) | 2.65 |
| bg2 / fg2: the same again | 307 / 308 | 3.23 / 3.15 | 2.81 / 2.86 |
| nothrottle: EcoQoS opted out (execution speed and timer resolution) | 300 | 3.28 (0.74) | 2.81 |
| high: priority class High | 296 | 3.33 | 2.72 |
| pcores: affinity to the P-cores only | 297 | 3.28 | 2.60 |
| fg-all: all three, in front | 301 | 3.26 | 2.94 |
| fg-low: the copies' low graphics, applied live | 322 | 3.00 | 2.04 |
| fg-1080: own graphics, borderless 1920x1080 | 295 | 3.21 | 2.75 |

- **The game thread already runs on P-cores at 4.79 GHz** (turbo). The E-cores were ~0.1 core busy in every step.
- **Low graphics gain 7%**: the render thread drops 0.9 ms and the game thread 0.26 ms.
- **1920x1080 gains nothing.** The GPU is busy 1.85 ms instead of 1.0, and the framerate stays the same. The GPU is never the limit.

### Overlays: NVIDIA Instant Replay was recording the game

nvidia-smi showed an NVENC session the whole time. It belonged to nvcontainer: the NVIDIA App overlay's Instant Replay, recording at 640x480, 60 fps, H.264. The test switched it with its hotkey (Alt+Shift+F10) within one launch:

| Instant Replay | off | on | off | on | off |
|---|---|---|---|---|---|
| game FPS | 322 | 310 | 326 | 314 | 290 |
| render thread ms a frame | 1.65 | 1.91 | 1.49 | 1.99 | 2.33 |

- **It costs ~4%**, mostly 0.3–0.5 ms on the render thread. The last window is low with it off, most likely the overlay's own notification.
- It is now off, at the user's request.
- Windows Game Bar's background recording was already off (`HistoricalCaptureEnabled` 0).
- `Measure-FrameTime.ps1` now warns while an NVENC session runs.

### How the window is shown: the game keeps its pace, PresentMon miscounts

Instant Replay off. Steps in order:

| Step | game FPS | PresentMon FPS | present mode |
|---|---|---|---|
| front | 325 | 315 | Hardware: Independent Flip |
| covered: a topmost window over it | 317 | 151 | Composed: Flip |
| half covered | 300 | 291 | Independent Flip |
| front | 295 | 286 | Independent Flip |
| desktop: another virtual desktop shown | 296 | 111 | Composed: Flip |
| the game window topmost, a normal window over it | 320 | 311 | Independent Flip |
| the game window a topmost tool window, other desktop shown | 309 | 136 | Composed: Flip |
| covered, plus throttling off, High priority, P-cores | 314–318 | 155–157 | Composed: Flip |
| front | 319 | 309 | Independent Flip |

- **In "Composed: Flip" PresentMon 2.2 writes a row for only a third to a half of the presents.** Covered, it wrote 963 rows for 1930 game frames; on another desktop, 568 for 1800. Each row's FrameTime spans the frames it missed, so its FPS comes out far too low. The game's own frame count moves by 3% at most, within noise.
  - So the 2026-12-12 note above, that composed windows "ran 20–40% slower", was this artefact.
- **The game copies are counted correctly.** They present as "Composed: Copy with GPU GDI", and PresentMon came within 3–11% of the replay's own fps in all 28 ini-tweak runs (`docs/ini-tweaks.md`). The difference is the capture window.
- **What keeps the window in Independent Flip**:
  - Making it topmost keeps it there under other windows.
  - A tool window does not keep it shown on other virtual desktops: DWM still cloaks it.
  - DWM refuses `DWMWA_CLOAK` on another process's window.
- **Tooling fixed**:
  - `Measure-FrameTime.ps1` prints the game's own frames (probe `ping`) beside PresentMon's, and flags a composed capture.
  - `level_fps.ps1` takes its FPS from the probe.

### Engine and driver caps: none in force at `cap 0`, except vsync

- **Pak config** (`chunk0\Falcon\Config`):
  - `DefaultEngine.ini`: `bUseFixedFrameRate=True`, `FixedFrameRate=30`, `bSmoothFrameRate=False`.
  - `ConsoleVariables.ini`: `t.MaxFPS=30`.
- **The user's `GameUserSettings.ini`**: `bUseVSync=True`, `FrameRateLimit=320`.
- **None of these caps a test.** The probe's `cap 0` sets `t.MaxFPS 0`, and the game then runs past 320: 325 standing here, 348 in Zephyr on 2026-12-12. (`console get` can't read cvars in 4.19, which has no Kismet getter for them.)
- **The 2026-11-19 "driver cap" at 3.125 ms was the player's vsync**: with `r.VSync 1` a light level can't present more than once per 320 Hz refresh. `r.VSync 0` at runtime lifts it; the driver's own settings (global vsync On, G-SYNC on, no Max Frame Rate) don't cap a game that presents with tearing allowed.

### Where the game thread's time goes

`tools/tests/game/os_time.ps1` (exclusive, LS305 standing, probe `mode off`, cap 0) samples the three busiest threads with `tools/CpuSampler.cs`.

- **Splitting waits from work.** A sample whose innermost frame is a Windows wait counts as waiting: `NtWaitFor*`, `NtDelayExecution`, the vblank wait. The rest are scaled to the thread's measured CPU per frame.
- **Naming the Windows frames.** `CpuSampler.Resolve` names them by their export, since no PDBs are fetched. Each is listed with the API the thread called and the first frame outside Windows and the driver: who asked.
- **Its cost.** The sampler slows the game while it runs (~230–250 FPS), so read the shares, not the absolute numbers.
- Output: `build\ostime\<stamp>\summary.txt`.

Game thread, two runs: 311.6 FPS with the thread 88% busy, and 299.8 FPS with it 98.5% busy.

| Running samples | ms a frame |
|---|---|
| the game's code (`Spyro-Win64-Shipping.exe`) | 2.00 / 2.34 |
| Windows | 0.45 / 0.51 |
| UE4SS (fix mod; the probe's command channel) | 0.24 / 0.27 |
| PhysX, APEX, Steam | 0.13 / 0.16 |

- **Windows, by the API the game called**:
  - `SetEvent` 0.10 ms, from two call sites in the exe: waking task-graph and render threads.
  - `QueryPerformanceCounter` 0.04–0.09 ms, and `SleepEx` 0.04–0.06 ms. Both come from the frame-rate wait below.
  - Heap and critical sections ~0.05 ms each, half of it from UE4SS.
  - `GetCursorPos` 0.007 ms. There is no message-pump or input-polling cost to speak of.
- **Waiting: 14–16% of its samples.**
  - `SleepEx(0)`/`SwitchToThread` spins: 13%.
  - `WaitForSingleObject`: 1–2%.

Render thread (a different thread id per launch):

- **It runs 1.4–3.0 ms a frame.** The game's render code takes 0.7–1.9 ms; `d3d11.dll` and the NVIDIA driver (`nvwgf2umx.dll`) take 0.26–0.77 ms.
- **It waits 40–59% of the time** for the game thread (`WaitForSingleObject`).
- **9–16% of its samples are in `NtGdiDdDDIWaitForVerticalBlankEvent`, called by `dxgi.dll` from `gameoverlayrenderer64.dll`**: the Steam overlay's Present hook waiting for vblank.
  - It only happens while `r.VSync` is 1. The player's `bUseVSync=True` sets that, and the coordinator's launches keep it.
  - `r.VSync 0` live removes the wait, but the framerate stays the same (299.8 → 299.2, and 313.6 → 313.6 back and forth). The render thread is not the bottleneck.
- **A third busy thread** is the NVIDIA driver's own worker: ~1.3 ms a frame, 70% waiting.

#### The frame-rate wait at `cap 0`: frame-rate smoothing, and it costs nothing measurable

The game thread's `SleepEx(0)` spin comes from exe RVA 0x17122e4–0x1712312, which is `UEngine::UpdateTimeAndHandleMaxTickRate`. Read with `dumpbin` from the decrypted exe (`build\exe\decrypted.exe`, same build as the install):

- **The wait**: `WaitTime = max(1/MaxTickRate - DeltaTime, 0)`, then `SleepNoStats(0)` until it has passed.
- **`MaxTickRate`** is the engine's virtual `GetMaxTickRate` (vtable +0x270 → `UGameEngine::GetMaxTickRate`, RVA 0x1385B90). It is `FixedFrameRate` (engine +0x754) instead when bit 6 of the dword at engine +0x750 (`bUseFixedFrameRate`) is set.
- **`UEngine::GetMaxTickRate`** (0x141700450):
  - If `t.MaxFPS` is above 0, it returns `t.MaxFPS`.
  - Otherwise, with `bSmoothFrameRate` (bit 5), it returns `1/RunningAverageDeltaTime` (+0xBF0), clamped to `SmoothedFrameRateRange` (+0x758).
- **What the game runs with** (read from memory, flags 0x27):
  - Smoothing on and the fixed rate off (`FixedFrameRate` 60), with both range bounds open. That is the pak's `Config/Windows/WindowsEngine.ini` (`bSmoothFrameRate=True`, `bUseFixedFrameRate=False`), which overrides `DefaultEngine.ini`.
  - So at `cap 0` every frame is held to the running average of the recent ones, and at any cap above 0 smoothing is bypassed.

`tools/tests/game/frame_limit.ps1 -Main` (LS305 standing, game window topmost so PresentMon sees direct flips) switched each candidate live:

| Step | game FPS | median / p95 frame ms | game thread ms a frame |
|---|---|---|---|
| `t.MaxFPS 0` (smoothing on) | 294.2 | 3.30 / 5.47 | 3.37 |
| smoothing off (bit 5 cleared in memory) | 308.6 | 3.28 / 4.03 | 3.24 |
| smoothing on | 298.3 | 3.26 / 5.23 | 3.28 |
| smoothing off | 271.6 | 3.50 / 5.46 | 3.56 |
| smoothing on | 272.6 | 3.52 / 5.28 | 3.58 |
| `t.MaxFPS 1000` | 266.5 | 3.60 / 5.47 | 3.54 |
| `t.MaxFPS 320` | 297.9 | 3.22 / 5.14 | 3.31 |

- **Smoothing makes no difference beyond the drift between windows.** An earlier run had also switched the player's `FrameRateLimit` (0 and 320, applied without saving), vsync and `bUseFixedFrameRate`: 278–309 FPS, the same noise.
- **The game's frame really is ~3.2–3.6 ms here.** `GameUserSettings.ini` was checked byte for byte after each run: unchanged.

### Vsync: what it costs, and tests now run with it off

The player plays with vsync on (`bUseVSync=True`) on a 320 Hz monitor, and the test games use the player's settings, so every test used to run with `r.VSync 1`.

**Standing in a light level, vsync is the cap.** LS102 standing, `cap 0`, alternated 4 times in one launch:

| `r.VSync` | game FPS per window | median |
|---|---|---|
| 1 | 309.2, 304.3, 313.2, 319.0 | 311 |
| 0 | 326.6, 381.3, 386.6, 400.8 | 384 |

**In a cap-320 replay it costs little.** `tools/tests/game/vsync_replay.ps1` ran each take's replay at cap 320 in `mode replay actors=off`, 3 times each way, alternated in one launch. A trace decode from another session was using about one core beside these runs, so read the A/B difference, not the absolute numbers.

| Take | `r.VSync 1`: median (range) | `r.VSync 0`: median (range) |
|---|---|---|
| LS305 (heavy) | 246.5 (243–260) | 256.7 (248–264) |
| LS102 (light) | 301.2 (279–305) | 308.5 (296–314) |

- **A replay is held by its own per-frame work**, so vsync costs it 2–4%.
- **At cap 30 the pacing is the same** either way: median frame 33.3 ms, p5/p95 32.6/34.1 ms.
- **PresentMon's `SyncInterval` column reads the cvar directly:** 1 with `r.VSync 1`, 0 (with `AllowsTearing`) with `r.VSync 0`.
- **The driver's global vsync "On" does not override `r.VSync 0`.** This was measured before the profile below.

**The coordinator runs every test with vsync off** (user's decision, 2026-12-13; `docs/gametest.md`). It works like this:
- It sends `console r.VSync 0` after each settle and each thaw, and reads the value back with `KismetSystemLibrary.GetConsoleVariableIntValue(pc, 'r.VSync')`. In 4.19 that function takes a world context first; called with the name alone, it fails.
- A request can ask for vsync on with `Request-GameTest.ps1 -VSync on`.
- `result.json` records `vsync`, `vsyncSet` ("console, reads 0") and `gameStarted`.
- The player's `GameUserSettings.ini` is never written. If a test writes it anyway, the coordinator restores it and fails the test.

The coordinator was proved with `tools/tests/game/vsync_check.ps1` at LS102, through the merged coordinator. Each run measured these windows: standing as delivered (`cap 0`); `cap 320`; `cap 0`; after `ApplyNonResolutionSettings`; after travel to LS103; after travel back to LS102; and a cap-320 replay. For each window it took the game FPS, `r.VSync` read back, and PresentMon's `SyncInterval` and present mode:

| Request | Game started | `r.VSync` read back | PresentMon | Game FPS by window |
|---|---|---|---|---|
| default (`20261213_230414_329`) | 23:14:53 | 0 in all 7 windows | 19,305 presents, every one at `SyncInterval` 0, Hardware: Independent Flip | 344, 316, 358, 314, 307, 300, 355 (replay `fps=280`) |
| `-VSync on` (`20261213_230414_199`) | 23:12:23 | 1 in all 7 windows | no rows (a leaked session, below) | 307, 308, 280, 286, 294, 292, 315 (replay `fps=282`) |

- **A PresentMon session left behind blocks the next capture.** A script stopped at the coordinator's timeout never stops its ETW session (`SpyroLevelFps<pid>`). While it was alive, new captures got no rows: twice, until it was terminated by hand. Every PresentMon script now first stops `Spyro*` sessions whose process is gone (`tools/tests/game/PresentMonSessions.ps1`).
- **The NVIDIA profile changed at 22:35.** The user made a profile for `Spyro-Win64-Shipping.exe`: vertical sync "Use the 3D application setting", power management "Prefer maximum performance". The driver reads it at launch, so runs from launches before 22:35 are not paired with runs after it. Each run's game start time is now in its result: `gameStarted`, and level_fps's header and rows.

### Per level

LEVEL_RANKING
