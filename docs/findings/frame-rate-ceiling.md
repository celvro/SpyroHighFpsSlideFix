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
|---|---|---|---|---|---|---|---|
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
|---|---|---|---|---|---|---|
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
- **With vsync on, every Spyro 1 level presents at 301–320 FPS standing**: held by vsync, not by its work.
- **With vsync off (how tests now run), standing still**, measured level by level in "Per level" below:

  | Game | FPS range | Levels below 320 FPS |
  |---|---|---|
  | Spyro 1 | 248–446 | 7 of 30 |
  | Spyro 2 | 228–405 | 15 of 21 |
  | Spyro 3 | 230–508 | 16 of 29 |

  - The slow levels are held by the game thread or by the render thread, depending on the level. Their actor, skeletal-mesh and particle counts don't predict which.
  - In Lofty Castle, a render-bound level, shadows cost ~100 FPS.
- **500–700 FPS only in small maps.** The boss arenas, standing idle, reach 588–706 FPS, and Sheila's Alp reaches 508. Every full level is held at 228–446.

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
|---|---|---|---|---|---|---|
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
- **Near the cap, `t.MaxFPS 320` paces under its value** (2026-12-14: LS315 as Sgt. Byrd at his home spot, main alone, `mode replay actors=off`, vsync off). Measured 323.7 FPS uncapped and 316.1 at cap 320 (PresentMon 308). A test run logging a CSV row per frame reached 311, and 305–314 while jumping. So a cap-320 run in a level whose own ceiling is about 320 lands at about 305–316 for reasons that are not a bug (`docs/findings/char-byrd.md`).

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
|---|---|---|---|---|---|
| default (`20261213_230414_329`) | 23:14:53 | 0 in all 7 windows | 19,305 presents, every one at `SyncInterval` 0, Hardware: Independent Flip | 344, 316, 358, 314, 307, 300, 355 (replay `fps=280`) |
| `-VSync on` (`20261213_230414_199`) | 23:12:23 | 1 in all 7 windows | no rows (a leaked session, below) | 307, 308, 280, 286, 294, 292, 315 (replay `fps=282`) |

- **A PresentMon session left behind blocks the next capture.** A script stopped at the coordinator's timeout never stops its ETW session (`SpyroLevelFps<pid>`). While it was alive, new captures got no rows: twice, until it was terminated by hand. Every PresentMon script now first stops `Spyro*` sessions whose process is gone (`tools/tests/game/PresentMonSessions.ps1`).
- **The NVIDIA profile changed at 22:35.** The user made a profile for `Spyro-Win64-Shipping.exe`: vertical sync "Use the 3D application setting", power management "Prefer maximum performance". The driver reads it at launch, so runs from launches before 22:35 are not paired with runs after it. Each run's game start time is now in its result: `gameStarted`, and level_fps's header and rows.

### Per level

`tools/tests/game/level_fps.ps1`, queued `-Exclusive -Main` with vsync off, in chunks of up to 12 levels per launch (2026-12-13/14).
- **Per level:** travel there, then the probe's `settle`, `mode off`, `cap 0` and `r.VSync 0`. After 1.5 s, measure 4 s standing at the level's start.
- **Probe mode:** every window here, and in `level_cost.ps1` and `os_time.ps1` below, ran with the probe in `mode off` (only its command channel). The ~0.8 ms that `mode full` adds to the game thread is in none of these numbers; a test in `mode full` would read lower. The fix mod was on, all 24 fixes.
- **Columns:** FPS from the probe's frame counter; game-thread and render-thread CPU per frame from the threads' CPU times; CPUBusy and GPUBusy from PresentMon; the actor and component counts, taken after the window.
- **Order:** each game is sorted by CPUBusy.
- **"Bound by"** names the thread more than 0.25 ms busier per frame.
- **Not measured:**
  - the speedways and flight levels, which have no standing start;
  - LS229 Dragon Shores: a text box was still up after 60 s of settle;
  - LS338, the Sorceress's throne room: its travel did not finish in 90 s.
- **Invalid:** LS227 Ripto's Arena. It settled, but a text box came up during its window.

**Below 320 FPS standing:** 7 of 30 Spyro 1 levels, 15 of 21 Spyro 2 levels and 16 of 29 Spyro 3 levels (boss arenas and invalid rows left out). The slowest is 228 FPS.

**The five slowest in Spyro 2 and 3, by CPUBusy:**

| Level | CPUBusy ms | FPS | bound by | actors / skeletal meshes / particle systems |
|---|---|---|---|---|---|
| LS212 Skelos Badlands | 4.28 | 228 | game thread (4.32 ms) | 3552 / 107 / 430 |
| LS322 Fireworks Factory | 4.20 | 230 | game thread (4.35 ms) | 2981 / 446 / 526 |
| LS224 Cloud Temples | 4.13 | 233 | render thread (4.21 ms) | 3171 / 59 / 176 |
| LS323 Charmed Ridge | 4.01 | 241 | both (4.07 / 4.00 ms) | 2967 / 162 / 362 |
| LS204 Colossus | 3.86 | 252 | render thread (3.92 ms) | 4199 / 73 / 392 |

- **Each game is limited by a different thread.**
  - Spyro 1's slow levels are held by the render thread (LS127, LS120, LS135, LS125, LS130).
  - Most Spyro 3 levels are held by the game thread.
  - Spyro 2 is mixed.
- **The counts don't predict the cost.**
  - Colossus (4199 actors) runs at 252, and Gnasty Gnorc (4181) at 357.
  - The levels with the most particle systems (Midnight Mountain 1136, Desert Ruins 937) run at 274.
  - Fireworks Factory has by far the most skeletal meshes (446), and it is the slowest Spyro 3 level.
- **500–700 FPS is real in small maps.** The boss arenas, standing idle (400–660 actors), reach 588–706 FPS, and Sheila's Alp reaches 508. The user's 500–600 FPS fits those. The big levels are held at 230–400 by one thread or the other.
- **Boss arenas are measured idle.** Spyro 2 and 3 bosses don't move until Spyro walks forward, so these rows understate a fight. At 588–706 idle, none is near the slow end.
- **The launch matters.**
  - Spyro 1 LS113–LS124 ran in a launch from 22:34, before the NVIDIA profile; every other row ran in a launch after it.
  - Each row's launch time is in the table and in `build\levelfps\results.jsonl` (`gameStarted`).
**Spyro 1**

| Level | FPS | CPUBusy ms | game thread ms | render thread ms | GPUBusy ms | actors | skeletal meshes | particle systems | bound by | launch |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| LS127 Lofty Castle | 248 | 3.86 | 3.35 | 3.92 | 1.35 | 1227 | 84 | 269 | render | 22:43 |
| LS120 Terrace Village | 254 | 3.77 | 3.40 | 3.78 | 1.08 | 2682 | 67 | 418 | render | 22:34 |
| LS135 Gnasty Loot | 270 | 3.50 | 2.91 | 3.56 | 1.01 | 1742 | 19 | 139 | render | 22:43 |
| LS125 Dream Weaver Home | 275 | 3.46 | 2.94 | 3.38 | 0.94 | 1686 | 52 | 288 | render | 22:43 |
| LS130 Jacques | 302 | 3.16 | 2.84 | 3.15 | 1.09 | 2431 | 46 | 191 | render | 22:43 |
| LS119 Beast Home | 308 | 3.13 | 3.04 | 3.03 | 1.00 | 1684 | 35 | 413 | both | 22:34 |
| LS128 Haunted Towers | 303 | 3.10 | 3.20 | 3.06 | 1.18 | 1991 | 77 | 243 | both | 22:43 |
| LS114 Alpine Ridge | 321 | 2.99 | 3.06 | 2.14 | 0.83 | 3634 | 60 | 272 | game | 22:34 |
| LS108 Dry Canyon | 337 | 2.85 | 2.90 | 2.66 | 1.00 | 1899 | 182 | 286 | both | 00:04 |
| LS109 Cliff Town | 344 | 2.80 | 2.86 | 2.56 | 0.83 | 1150 | 73 | 422 | game | 00:04 |
| LS122 Tree Tops | 347 | 2.79 | 2.51 | 2.82 | 0.73 | 3024 | 53 | 304 | render | 22:34 |
| LS115 High Caves | 348 | 2.76 | 2.73 | 2.75 | 0.89 | 3919 | 47 | 288 | both | 22:34 |
| LS132 Gnorc Cove | 345 | 2.74 | 2.85 | 2.08 | 1.13 | 1901 | 58 | 151 | game | 22:43 |
| LS101 Artisans Home | 356 | 2.71 | 2.46 | 2.78 | 1.08 | 1377 | 78 | 144 | render | 00:04 |
| LS113 Magic Home | 358 | 2.68 | 2.76 | 2.50 | 0.84 | 2731 | 56 | 180 | game | 22:34 |
| LS110 Ice Cavern | 361 | 2.67 | 2.38 | 2.67 | 0.86 | 2882 | 69 | 199 | render | 00:04 |
| LS103 Dark Hollow | 360 | 2.66 | 2.41 | 2.73 | 1.24 | 1883 | 43 | 139 | render | 00:04 |
| LS134 Gnasty Gnorc | 357 | 2.64 | 2.11 | 2.76 | 0.89 | 4181 | 11 | 158 | render | 22:43 |
| LS104 Townsquare | 369 | 2.61 | 2.69 | 2.37 | 0.85 | 742 | 40 | 915 | game | 00:04 |
| LS102 Stone Hill | 371 | 2.59 | 2.64 | 2.60 | 1.06 | 1314 | 52 | 132 | both | 00:04 |
| LS126 Dark Passage | 362 | 2.59 | 2.67 | 2.22 | 0.79 | 1419 | 105 | 460 | game | 22:43 |
| LS124 Metal Head | 378 | 2.56 | 2.41 | 2.52 | 0.84 | 2641 | 66 | 254 | both | 22:34 |
| LS107 Peacekeeper Home | 375 | 2.54 | 2.57 | 1.78 | 0.86 | 1399 | 114 | 493 | game | 00:04 |
| LS121 Misty Bog | 384 | 2.50 | 2.50 | 2.49 | 0.86 | 2547 | 85 | 402 | both | 22:34 |
| LS118 Blowhard | 387 | 2.47 | 2.40 | 2.52 | 0.97 | 1815 | 28 | 164 | both | 22:34 |
| LS116 Wizard Peak | 390 | 2.46 | 2.51 | 2.37 | 0.82 | 1758 | 60 | 310 | both | 22:34 |
| LS131 Gnasty Home | 397 | 2.34 | 2.16 | 2.41 | 0.90 | 573 | 21 | 69 | both | 22:43 |
| LS106 Toasty | 414 | 2.33 | 2.14 | 2.35 | 0.90 | 1074 | 35 | 44 | both | 00:04 |
| LS112 Dr Shemp | 444 | 2.14 | 2.20 | 2.12 | 0.86 | 957 | 45 | 80 | both | 00:04 |
| LS133 Twilight Harbour | 446 | 2.08 | 2.21 | 2.03 | 0.70 | 1721 | 67 | 180 | both | 22:43 |

**Spyro 2**

| Level | FPS | CPUBusy ms | game thread ms | render thread ms | GPUBusy ms | actors | skeletal meshes | particle systems | bound by | launch |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| LS212 Skelos Badlands | 228 | 4.28 | 4.32 | 3.49 | 1.05 | 3552 | 107 | 430 | game | 23:38 |
| LS224 Cloud Temples | 233 | 4.13 | 2.91 | 4.21 | 1.31 | 3171 | 59 | 176 | render | 23:43 |
| LS204 Colossus | 252 | 3.86 | 3.12 | 3.92 | 1.09 | 4199 | 73 | 392 | render | 23:25 |
| LS222 Winter Tundra (home) | 252 | 3.80 | 2.85 | 3.95 | 1.16 | 2396 | 23 | 147 | render | 23:43 |
| LS217 Magma Cone | 274 | 3.52 | 3.62 | 3.07 | 1.18 | 1648 | 51 | 220 | game | 23:38 |
| LS213 Zephyr | 280 | 3.44 | 3.36 | 3.12 | 1.15 | 3796 | 68 | 423 | both | 23:38 |
| LS203 Idol Springs | 280 | 3.43 | 3.53 | 3.31 | 0.99 | 2287 | 83 | 576 | both | 23:25 |
| LS207 Aquaria Towers | 288 | 3.35 | 3.45 | 2.34 | 0.81 | 2759 | 77 | 392 | game | 23:38 |
| LS205 Hurricos | 290 | 3.32 | 3.28 | 3.25 | 1.25 | 1478 | 57 | 274 | both | 23:25 |
| LS223 Mystic Marsh | 292 | 3.27 | 3.26 | 3.29 | 1.17 | 2224 | 81 | 553 | both | 23:43 |
| LS216 Fracture Hills | 302 | 3.22 | 3.25 | 2.47 | 0.93 | 1975 | 71 | 561 | game | 23:38 |
| LS210 Autumn Plains (home) | 307 | 3.14 | 2.68 | 3.15 | 1.08 | 1586 | 25 | 265 | render | 23:38 |
| LS211 Crystal Glacier | 315 | 3.06 | 3.13 | 2.33 | 0.87 | 1835 | 107 | 321 | game | 23:38 |
| LS214 Breeze Harbor | 316 | 3.04 | 3.06 | 2.89 | 0.89 | 2161 | 59 | 499 | both | 23:38 |
| LS215 Scorch | 318 | 3.01 | 3.08 | 2.67 | 0.99 | 1319 | 59 | 275 | game | 23:38 |
| LS202 Glimmer | 324 | 2.97 | 2.99 | 2.93 | 1.09 | 3632 | 42 | 194 | both | 23:25 |
| LS206 Sunny Beach | 346 | 2.79 | 2.83 | 2.69 | 0.92 | 1666 | 56 | 408 | both | 23:25 |
| LS201 Summer Forest (home) | 347 | 2.77 | 2.86 | 2.60 | 1.01 | 2078 | 48 | 314 | game | 23:25 |
| LS226 Robotica Farms | 350 | 2.71 | 2.85 | 2.54 | 1.01 | 1423 | 49 | 181 | game | 23:43 |
| LS218 Shady Oasis | 366 | 2.62 | 2.66 | 2.53 | 0.84 | 1458 | 49 | 264 | both | 23:38 |
| LS225 Metropolis | 405 | 2.32 | 2.45 | 2.20 | 0.86 | 1312 | 51 | 292 | both | 23:43 |
| LS227 Ripto's Arena | 559 | 1.66 | 1.71 | 1.51 | 0.71 | 604 | 27 | 82 | invalid: a text box came up | 23:43 |
| LS219 Gulp's Overlook | 588 | 1.56 | 1.61 | 1.52 | 0.70 | 528 | 10 | 24 | boss idle | 23:43 |
| LS208 Crush's Dungeon | 645 | 1.48 | 1.51 | 1.45 | 0.70 | 405 | 10 | 33 | boss idle | 23:38 |

**Spyro 3**

| Level | FPS | CPUBusy ms | game thread ms | render thread ms | GPUBusy ms | actors | skeletal meshes | particle systems | bound by | launch |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| LS322 Fireworks Factory | 230 | 4.20 | 4.35 | 3.58 | 1.18 | 2981 | 446 | 526 | game | 23:55 |
| LS323 Charmed Ridge | 241 | 4.01 | 4.07 | 4.00 | 1.20 | 2967 | 162 | 362 | both | 23:55 |
| LS312 Enchanted Towers | 253 | 3.80 | 3.90 | 3.27 | 1.06 | 1921 | 137 | 310 | game | 23:51 |
| LS320 Lost Fleet | 254 | 3.79 | 3.83 | 3.13 | 0.86 | 2330 | 114 | 386 | game | 23:55 |
| LS321 Frozen Altars | 256 | 3.74 | 3.87 | 2.67 | 0.80 | 1443 | 87 | 846 | game | 23:55 |
| LS330 Desert Ruins | 274 | 3.57 | 3.60 | 2.54 | 0.80 | 2611 | 92 | 937 | game | 23:59 |
| LS328 Midnight Mountain (home) | 274 | 3.57 | 3.54 | 3.35 | 1.05 | 1819 | 75 | 1136 | both | 23:59 |
| LS329 Crystal Islands | 273 | 3.55 | 3.63 | 3.09 | 1.02 | 2633 | 169 | 338 | game | 23:59 |
| LS304 Molten Crater | 281 | 3.46 | 3.52 | 3.03 | 1.05 | 3280 | 119 | 399 | game | 23:51 |
| LS327 Starfish Reef | 288 | 3.36 | 2.86 | 1.84 | 0.66 | 2191 | 195 | 240 | game | 23:59 |
| LS319 Evening Lake (home) | 293 | 3.27 | 3.21 | 3.15 | 0.93 | 1993 | 87 | 434 | both | 23:55 |
| LS302 Sunny Villa | 298 | 3.25 | 3.35 | 2.97 | 1.13 | 1095 | 128 | 279 | game | 23:51 |
| LS313 Spooky Swamp | 300 | 3.24 | 3.32 | 2.53 | 0.91 | 2804 | 100 | 495 | game | 23:55 |
| LS333 Agent 9's Lab | 301 | 3.21 | 3.28 | 2.55 | 0.92 | 1708 | 104 | 190 | game | 23:59 |
| LS305 Seashell Shore | 304 | 3.19 | 3.23 | 2.60 | 0.96 | 1828 | 222 | 594 | game | 23:51 |
| LS315 Sgt Byrd Base | 319 | 3.04 | 3.12 | 2.87 | 1.09 | 1374 | 142 | 265 | both | 23:55 |
| LS303 Cloud Spires | 324 | 3.01 | 2.97 | 2.63 | 0.93 | 2108 | 122 | 237 | game | 23:51 |
| LS318 Spider Town | 325 | 2.95 | 2.62 | 1.71 | 0.76 | 993 | 119 | 153 | game | 23:55 |
| LS331 Haunted Tomb | 330 | 2.93 | 3.03 | 2.44 | 0.74 | 2128 | 69 | 219 | game | 23:59 |
| LS314 Bamboo Terrace | 334 | 2.88 | 2.91 | 2.20 | 0.88 | 1377 | 171 | 251 | game | 23:55 |
| LS311 Icy Peak | 336 | 2.88 | 2.95 | 2.67 | 0.79 | 3155 | 102 | 203 | game | 23:51 |
| LS309 Crawdad Farm | 343 | 2.82 | 2.63 | 1.48 | 0.68 | 1575 | 143 | 74 | game | 23:51 |
| LS337 Super Bonus Round | 354 | 2.74 | 2.76 | 1.80 | 0.71 | 3101 | 64 | 306 | game | 23:59 |
| LS301 Sunrise Spring (home) | 354 | 2.72 | 2.67 | 2.72 | 0.99 | 1592 | 97 | 178 | both | 23:51 |
| LS310 Midday Gardens (home) | 357 | 2.70 | 2.78 | 2.36 | 0.98 | 1378 | 66 | 350 | game | 23:51 |
| LS332 Dino Mines | 368 | 2.62 | 2.68 | 2.08 | 0.77 | 2125 | 106 | 265 | game | 23:59 |
| LS336 Bugbot Factory | 395 | 2.44 | 2.19 | 1.37 | 0.62 | 1534 | 92 | 80 | game | 23:59 |
| LS324 Bentley's Outpost | 458 | 2.09 | 2.14 | 2.06 | 0.82 | 1153 | 60 | 141 | both | 23:55 |
| LS306 Sheila's Alp | 508 | 1.88 | 1.94 | 1.54 | 0.74 | 1348 | 36 | 90 | game | 23:51 |
| LS317 Spike's Arena | 611 | 1.55 | 1.60 | 1.48 | 0.69 | 410 | 14 | 36 | boss idle | 23:55 |
| LS308 Buzz's Dungeon | 619 | 1.52 | 1.57 | 1.50 | 0.87 | 396 | 12 | 36 | boss idle | 23:51 |
| LS335 Sorceress Lair | 644 | 1.47 | 1.51 | 1.39 | 0.65 | 542 | 19 | 71 | boss idle | 23:59 |
| LS326 Scorch's Pit | 706 | 1.33 | 1.36 | 1.35 | 0.67 | 659 | 9 | 30 | boss idle | 23:59 |

**The same level reads 5–20% apart between launches, so read the ranking in tiers, not as an exact order.** Repeated measurements, standing:

| Level | Ranking window | Later launches |
|---|---|---|
| LS212 Skelos Badlands | 228 | 249 (level_cost baseline, 16 windows 236–263), 250 (os_time) |
| LS322 Fireworks Factory | 230 | 261 (level_cost, 246–278), 278 (os_time) |
| LS127 Lofty Castle | 248 | 287 (level_cost, 275–293) |

Reaching a level by travel is not what lowers it. In one launch, Lofty Castle read 270.6 FPS as the launch level, and 260.8 and 278.1 when reached by travel (Dark Passage between them: 411.6, 383.9).

### What a slow level spends its time on

`tools/tests/game/level_cost.ps1` (queued `-Exclusive -Main -Level <level>`) works like this:
- The player's settings (every scalability group at 3) alternate, standing still, with one group lowered to 0.
- Each step is judged against the baseline windows on either side of it, 3 rounds in one launch, so the ±5% drift between windows cancels out.
- Its first run read the groups wrong. `GetConsoleVariableFloatValue` returns 0 for an int cvar, so the run "put back" 0 after each step and ended up lowering everything. The script now asks both getters, checks the value against `GameUserSettings.ini`, and reads back every set and every restore.

FPS change against the baselines either side, median and range over 3 rounds, plus the change in CPU ms per frame where it is clear:

| Level (bound by) | baseline FPS | shadows 0 | view distance 0 | effects 0 | foliage 0 | post-process 0 |
|---|---|---|---|---|---|---|---|
| LS127 Lofty Castle (render) | 287 (275–293) | **+99** (+86 to +118); render −1.06, driver −0.55, game −0.27 ms | +7 (+6 to +10) | +2 (−1 to +5) | +6 (+5 to +8) | +6 (−8 to +7) |
| LS212 Skelos Badlands (game) | 249 (236–263) | −3 (−25 to +3); render −0.67 ms | −2 (−10 to +2) | −2 (−3 to −1) | +7 (−23 to +8) | −2 (−4 to +4) |
| LS322 Fireworks Factory (game) | 261 (246–278) | +17 (+3 to +23); render −0.59, game −0.23 ms | +13 (+4 to +16) | +2 (−3 to +12) | +9 (−6 to +18) | −19 (−22 to −7); game +0.26 ms |

`tools/tests/game/os_time.ps1` gives the game thread per frame. The LS305 column is from 2026-12-13 above:

| | LS305 | LS212 | LS322 |
|---|---|---|---|
| FPS (unsampled) | 300–312 | 249.5 | 277.8 |
| game thread busy | 88–99% | 98.9% (3.96 ms) | 98.2% (3.54 ms) |
| the game's own code | 2.00–2.34 ms | 2.64 ms | 2.64 ms |
| Windows (mostly `SetEvent` waking workers, timers, heap) | 0.45–0.51 ms | 0.74 ms (`SetEvent` 0.21) | 0.48 ms |
| UE4SS (fix mod and the probe's command channel) | 0.24–0.27 ms | 0.32 ms | 0.31 ms |
| PhysX and APEX | 0.13–0.16 ms | 0.25 ms | 0.11 ms |

The render thread spends 3.1–3.4 ms a frame in both levels: 1.9–2.3 ms in the game's render code, ~0.75 ms in d3d11 and the driver, ~0.4 ms in Windows, and it waits 43–46% of the time.

- **In a render-bound level, shadows are the cost.** In Lofty Castle, lowering shadow quality alone gains ~35%, from 287 to ~390 FPS; every other group is within +2 to +7. A player who wants more frames there gets them from shadows.
- **In a game-bound level, the graphics settings barely help.**
  - Skelos Badlands gains nothing from any group. Shadows take 0.67 ms off its render thread, but its game thread holds the frame.
  - Fireworks Factory gains +13 to +17 from view distance or shadows, the work they take off the game thread.
  - Post-processing at 0 makes it ~7% slower, consistently over 3 rounds. Not explained.
- **The game thread's extra time in those levels is the game's own code.** It runs 2.64 ms a frame there against 2.0–2.3 in LS305. Lua (0.31 ms) and Windows (0.5–0.7 ms) add up to about what they cost in LS305.
- **Naming that code would need symbols.** The sampler only attributes the exe by offset. A next step would count samples under the Blueprint VM, animation and physics entry points: UE4SS logs `ProcessEvent` and friends at startup.

### Shadows, level by level (ShadowQuality 3, 2, 1, 0; 2026-12-14)

**Decision (the user, 2026-12-14): shadows are off in every game, the install's included.** `tools/Restart-Game.ps1` writes `sg.ShadowQuality=0` into each game's `GameUserSettings.ini`, and `ShadowQuality=0` into its `Engine.ini` for the graphics menu, before every launch. The coordinator also sets the value at runtime and records it in `result.json`; see `docs/gametest.md`.

Every framerate in this doc measured before that change ran at the player's 3. `level_fps.ps1` rows now record `shadowQuality`. Compare a row only with rows at the same value.

`level_cost.ps1 -Levels <two levels> -Steps 'sq2=sg.ShadowQuality 2,sq1=sg.ShadowQuality 1,sq0=sg.ShadowQuality 0'` ran six requests, two levels each, in the main game.
- The player's 3 was measured against each lower setting, 3 rounds per level, every step judged against the baselines either side of it.
- Changes were made at runtime only. Each set and restore was read back, and every run ended reading `sg.ShadowQuality 3`.
- Before and after each level the game state read 3 (in play).
- Other processes used 1.1–1.9% of the machine.

The game keeps the engine's own shadow levels (`Engine/Config/BaseScalability.ini`; `Falcon/Config/DefaultScalability.ini` has no shadow section):

| Setting | Sun-shadow cascades | Shadow resolution | Also |
|---|---|---|---|
| 3 (the player's) | 10 | 2048 | distance-field shadows and AO, volumetric fog (8 px grid) |
| 2 | 4 | 1024 (CSM 2048) | as 3, volumetric fog at a 16 px grid |
| 1 | 1 | 1024 | no distance-field shadows, no volumetric fog, lights drawn to half distance |
| 0 | 1 | 512 | as 1, light functions off, lights' draw distance 0 |

FPS change against the baselines either side, median and range over 3 rounds. The last column is the render thread's ms per frame at 3 and at 0:

| Level | bound by | FPS at 3 (10 windows) | 2 | 1 | 0 | render thread ms, 3 → 0 |
|---|---|---|---|---|---|---|---|
| LS127 Lofty Castle | render | 284 (276–287) | +23 (+22 to +36) | **+75** (+75 to +76) | +92 (+89 to +106) | 3.46 → 2.44 |
| LS120 Terrace Village | render | 302 (297–311) | +10 (−2 to +12) | +29 (+27 to +29) | +53 (+50 to +55) | 3.24 → 2.69 |
| LS135 Gnasty's Loot | render | 336 (326–350) | +7 (−2 to +15) | +23 (+16 to +31) | +75 (+55 to +84) | 2.89 → 2.35 |
| LS125 Dream Weaver home | render | 309 (274–312) | +8 (+5 to +11) | +6 (−2 to +33) | +37 (+27 to +50) | 3.14 → 2.81 |
| LS130 Jacques | render | 339 (325–346) | +1 (−6 to +17) | +20 (+4 to +20) | +85 (+60 to +86) | 2.86 → 2.29 |
| LS128 Haunted Towers | both | 362 (340–368) | −5 (−8 to +19) | +28 (+7 to +34) | +62 (+43 to +63) | 2.68 → 1.95 |
| LS224 Cloud Temples | render | 250 (242–255) | +4 (−2 to +6) | +12 (+3 to +14) | +39 (+34 to +41) | 3.92 → 3.39 |
| LS204 Colossus | render | 258 (243–268) | +2 (−11 to +11) | +16 (−29 to +17) | +44 (+42 to +57) | 3.78 → 3.10 |
| LS222 Winter Tundra home | render | 246 (244–252) | +9 (+1 to +10) | +20 (+3 to +24) | +46 (+40 to +50) | 3.98 → 3.28 |
| LS323 Charmed Ridge | both | 268 (254–274) | +5 (0 to +11) | +16 (+11 to +18) | +17 (−5 to +37) | 3.61 → 3.22 |
| LS203 Idol Springs (control) | game | 300 (285–307) | +3 (−8 to +10) | +1 (−5 to +10) | +20 (+16 to +24) | 3.16 → 2.38 |
| LS312 Enchanted Towers (control) | game | 273 (267–280) | +4 (−3 to +4) | +6 (+6 to +8) | +1 (−3 to +9) | 2.98 → 2.31 |

These two came from the all-groups run above:

| Level | bound by | FPS at 3 | 0 |
|---|---|---|---|
| LS212 Skelos Badlands | game | 249 | −3 |
| LS322 Fireworks Factory | game | 261 | +17 |

- **2 (four cascades) gains nothing measurable**, except +23 (+8%) in Lofty Castle.
- **1 (one cascade, no distance-field shadows or fog) is the middle setting worth having.** It wins most of the gain only in Lofty Castle: +75 of +92, +26%, from 284 to ~356. Elsewhere it gives +12 to +29 (+4–10%).
- **0 gains the most: +37 to +92 FPS (+12–32%) in the render-bound levels.** It is also the setting where shadows look lowest.
- **Spyro 2's slow levels stay render-bound with shadows at 0.** Cloud Temples, Colossus and Winter Tundra keep a 3.1–3.4 ms render thread, so shadows are only part of their cost. Spyro 1's render-bound levels drop to 2.3–2.8 ms.
- **The controls behave as expected.**
  - In the game-bound Enchanted Towers and Skelos Badlands, the render thread loses 0.67 ms and the framerate doesn't move.
  - Charmed Ridge, limited by both threads, tops out at +16–17, held by its 3.5 ms game thread.
- **The ranking's Spyro 1 numbers read low.** Each level's baseline here is 12–24% above its ranking row: Lofty Castle 284 against 248, Gnasty's Loot 336 against 270, Jacques 339 against 302, Haunted Towers 362 against 303. Those ranking rows were measured in launches at 22:34 and 22:43, while another session's trace decodes (`xperf`) were using the machine. `level_fps.ps1` now records other processes' CPU per level (`othersCpu`), and those levels are queued again.

### The game-bound levels: fix mod against none (cpu_profile, 2026-12-14)

`tools/tests/game/cpu_profile.ps1 -Level LS212` and `-Level LS322` ran in spare copy h, uncapped and standing, at the copy's own graphics. The copy runs in a composed window, so its FPS sits below the main game's: LS212 222–241 here against 249 there. Read the game-thread split, not the FPS.

The split is the stack sampler's, in ms per frame:

| | LS212 Skelos Badlands, fix mod | LS212, without | LS322 Fireworks Factory, fix mod | LS322, without |
|---|---|---|---|---|---|
| FPS (unsampled) | 222 | 241 | 236 | 240 |
| game thread busy | 4.39 | 4.04 | 4.09 | 4.10 |
| game code | 2.80 | 2.57 | 2.90 | 2.80 |
| Windows | 0.84 | 0.88 | 0.67 | 0.84 |
| all Lua | 0.34 | 0.20 | 0.36 | 0.24 |
| UE4SS outside Lua | 0.14 | 0.09 | 0.06 | 0.08 |
| PhysX | 0.28 | 0.32 | 0.17 | 0.15 |

- **The fix mod costs 0.12–0.14 ms of Lua a frame in both levels**, the same as the ~0.15 measured in LS305.
- **The probe (command channel) and UE4SS's default mods** account for the other 0.20–0.24 ms of Lua.
- **Without any mod, at most ~0.5 ms would come back** (all Lua plus UE4SS outside it), about 10% of the frame.
- **The game's own code is 2.6–2.9 ms of a 4.0–4.4 ms game thread** in both levels, and that is what holds them near 250 FPS.
- **The FPS gap between the LS212 runs (222 against 241) is bigger than its Lua and UE4SS difference (0.19 ms).** Their game code differs by 0.23 ms too, between two launches, so the rest is launch-to-launch noise. LS322's two runs differ by 0.07 ms.

### The game's own code, function by function, and what can be cut (func_profile, cut_test, 2026-12-14)

**Tools.**
- `tools/tests/game/func_profile.ps1 -Levels <LS###>`, queued `-Exclusive -Main`:
  - samples the game and render threads' stacks for 20 s;
  - takes a census of what ticks (`tools/profdump.lua census`);
  - collects names for the exe's code from the running game: every UFunction's native thunk, every native class default object's vtable, GNatives (the Blueprint VM's opcodes) and the functions UE4SS's log names.
- `tools/Analyze-FuncProfile.ps1 -Dir build\funcprofile\<stamp>` turns that into self and inclusive time per exe function. Function bounds come from the exe's `.pdata` (`tools/FuncProfile.cs`), reports are written as `report_<level>.txt`, and names kept by hand go in `tools/funcprofile-names.tsv`.
  - The exe's base was the same on every launch (0x7FF78EEE0000), so one run's names serve the others (`-NamesDir`).
  - A vtable name such as `TextRenderActor::vslot118` is the shallowest class with that function in that slot. That is often not the class actually ticking, so read it as "some virtual", not as the class.
- `tools/tests/game/cut_test.ps1 -Level <LS###> -Cuts a,b,...` switches each cut on and off in the running game in 8 interleaved pairs of 2.5 s windows and prints the paired difference with its standard error. The cuts are in the probe's `tools/cuttest.lua`; a cvar works too, as `name=value`.

All runs below are in the main game with the probe in `mode off`, `cap 0` and vsync off, standing at the level's start. Shadows were at the player's 3: the coordinator still ran main's code from before the shadows change. That costs the render thread, not the game thread.

**Where the game thread's frame goes** (ms per frame, from about 3,850 samples per thread per level, read off the call tree; sampling slows the game to ~200–218 FPS, so the shares are what to read):

| | LS212 Skelos Badlands | LS322 Fireworks Factory | LS305 |
|---|---|---|---|
| FPS unsampled; game / render thread CPU ms | 263; 3.92 / 3.48 | 280; 3.61 / 3.33 | 307; 3.31 / 2.61 |
| engine loop's frame | 3.81 | 3.57 | 3.26 |
| `UGameEngine::Tick` | 2.80 | 2.55 | 2.28 |
| ↳ `UWorld::Tick` | 2.57 | 2.35 | 2.05 |
| ↳↳ tick tasks run on the game thread: component ticks | 1.17 | 0.80 | 0.75 |
| ↳↳ tick tasks: actor ticks (Blueprint ReceiveTick, UI widgets) | 0.47 | 0.50 | 0.43 |
| ↳↳ rest of the world tick (queueing tasks, waiting on workers, timers, physics sync) | ~0.9 | ~1.0 | ~0.9 |
| ↳ viewport and HUD | 0.17 | 0.13 | 0.17 |
| end of frame: waiting on the render thread (`sub_1712040`, mostly in ntdll) | 0.52 | 0.58 | 0.53 |
| Slate (menus, HUD widgets) | 0.21 | 0.21 | 0.18 |
| Blueprint VM (`ProcessEvent`, counted inside the ticks above) | 0.62 | 0.50 | 0.47 |

- **No function stands out.** The largest self time in LS212 is 0.30 ms, the end-of-frame wait. After that come waits on worker tasks (0.21–0.22 ms each), then a long tail: 35 functions over 0.02 ms each and none of the game's own code over 0.12.
- **Component ticks are the biggest piece.** In LS212 these were the largest, in ms:

  | Component tick | ms |
  |---|---|
  | Spyro's movement (Phasmid character movement into the SP3 character code) | 0.26 |
  | Skeletal mesh anim update | 0.20 |
  | A component tick that waits on worker tasks (particles, by its callees) | 0.16 |
  | Wwise components | 0.11 |
  | Enemy components | 0.08 |

- **The Blueprint VM is 0.47–0.62 ms**, nested up to six deep through `ProcessInternal`. Most of it is actor ReceiveTick events: enemy and fodder AI controllers, and HUD widgets.
- **What ticks** (census):

  | | LS212 | LS322 | LS305 |
  |---|---|---|---|
  | Actors, ticking of all | 368 of 3,509 | 442 of 2,981 | 392 of 1,933 |
  | Components, ticking of all | 1,214 of 12,247 | 1,506 of 18,157 | 1,210 of 10,540 |
  | Wwise components ticking | 326 | 299 | 243 |
  | Skeletal meshes | 105 | 446 | 222 |
  | Skeletal meshes on screen | 16 | 16 | 15 |
  | Particle systems active of all | 124 of 441 | 52 of 496 | 208 of 593 |

  - Almost nothing has a tick interval.
  - The mesh update flag is mostly 1, AlwaysTickPose. 4.19 has four values: 0 AlwaysTickPoseAndRefreshBones, 1 AlwaysTickPose, 2 OnlyTickMontagesWhenNotRendered, 3 OnlyTickPoseWhenRendered.
  - Update rate optimisation (URO) is on for 2 meshes in LS322 and none in the others.
- **Stat commands in this build:** `stat unit` draws (LS212: frame 4.05, game 3.92, draw 3.29, GPU 4.10 ms). `stat game`, `stat anim` and `stat particles` draw nothing.

**What cuts save** (game thread ms a frame and FPS, paired on/off windows, ± one standard error). Each cut is an upper bound, not a fix: none touches the fix mod, and none ships.

| Cut | What it changes | LS212 | LS322 | LS305 | Touches gameplay? |
|---|---|---|---|---|---|
| `skel` | off-screen skeletal meshes (all but Spyro's) set to OnlyTickMontagesWhenNotRendered: the anim graph and state machine pause off screen, montages still play | −0.41 ± 0.07 (+26), −0.28 ± 0.06 (+20), −0.34 ± 0.08 (+24) | −0.24 ± 0.07 (+21), −0.23 ± 0.06 (+19) | −0.36 ± 0.06 (+24); its 202 meshes include 35 sand blocks and 22 Sheila turrets | yes, as is: enemies' state-machine notifies and anything a Blueprint reads from their anim state stop off screen |
| `skelprops` | the same, only meshes whose owner is not a pawn | −0.10 ± 0.03 (+6); 20 meshes: cacti, bridge, chest, skeletal mesh actors | −0.25 ± 0.09 (+20); 65 meshes: 23 ninja boxes, 18 skeletal mesh actors, 10 skeletal projectiles, 3 launch cannons, 3 eggs | not run | maybe: the projectiles, cannons, eggs and bridge are gameplay objects |
| `ak` | Wwise components stop ticking | −0.33 ± 0.05 (+23), −0.21 ± 0.06 (+13), −0.23 ± 0.05 (+17) | −0.23 ± 0.09 (+17), −0.21 ± 0.06 (+18) | −0.25 ± 0.06 (+15) | no (audio only), but audio may change |
| `akocclusion` | Wwise occlusion traces off | 0 components had them on | 0 | not run | — |
| `akidle` | Wwise components with no event playing stop ticking | changed 0 | changed 0 | changed 0 | — (`HasActiveEvents` never answered false: probably not callable in this Wwise build, so nothing was measured) |
| `particles` | off-screen particle systems stop ticking | −0.08 ± 0.05 (noise) | not run | not run | no |

- **The two worthwhile cuts are both ~0.2–0.4 ms**, 5–10% of the game thread. Neither is a sure win:
  - `skel` would need checking class by class (a regression replay with `tools/Compare-ReplayActors.ps1`, since enemies off screen must still move and attack the same).
  - `ak` needs a narrower version that keeps audio right. Most of the ticking Wwise components belong to gems, chests and ambient sounds, so a version that skips only components with nothing playing would be the next try. It needs another test of "playing" than `HasActiveEvents`, which changed nothing.
- **AlwaysTickPose for off-screen meshes is already the game's setting** for 99 of LS212's 105 meshes. It is the baseline these cuts were measured against, so it has nothing left to give.
- **Both cuts can be set from Lua** (a property write or `SetComponentTickEnabled` when an object spawns): no native patch is needed. Whether to build either is the user's call.

**Wwise ticks off as a test-only probe switch: no-go (2026-12-14).** The idea: tests don't need sound, so high-cap tests could switch the Wwise component ticks off. Not in the fix mod: a moving sound would stop following its source. I built it as `mode ... ak=off` in the probe, tested it and took it back out. The commits are kept on the branch with their reverts (6ce2f5f to 9c7c0b1).

- **The switch didn't hold through a replay.** A replay's level reload turns Wwise ticks back on: 234 ticking, 0 after the switch, 153 again after one LS213 replay and still 2 s later. Two re-apply schemes didn't catch them: new components muted two frames after creation, then one pass when the reload is done. The reload probably re-registers the components later than either point.
- **It crashed the game.** An access violation in `UE4SS.dll` (`FFieldClassVariant::GetFName`) came right after the regression suite travelled from LS213 to LS224 with the switch on. That is CLAUDE.md's freed or reused object case: the switch kept the component wrappers it changed and touched them again, and `pcall` doesn't catch it. A redo would have to keep no wrapper across a level change, and to need no restore list.
- **Gameplay:**
  - In the first pair of runs, with the leaky switch, every regression entry and the actor traces matched. The rams' biggest gap, Ram2 at 11.47 s, also happened in a normal run on 2026-12-13.
  - The rerun with the switch off failed `jump-height` at 320 (5.73 against a limit of 1.0, jump 2 at 78.9 against 84.6). By the merge rule it counts as a gameplay change until a same-launch on/off pair shows otherwise.
- **FPS at cap 320** (`mode replay actors=off`, 4 alternating pairs per level in one launch, off minus on with its standard error). With most ticks back on after the reload, this is a partial mute:

  | Level, take | FPS with Wwise ticking | FPS with it off | Off minus on |
  |---|---|---|---|
  | LS305_20261213_194518 | 273.3 | 274.5 | +1.2 ± 3.8 (noise) |
  | LS213_20261117_161516 | 280.6 | 286.0 | +5.4 ± 1.3 |
  | LS224_20261212_210309 | 292.5 | 295.9 | +3.4 ± 1.0 |

  That is about 1–2%. An earlier round of 3 pairs, before the re-apply, gave +5.5 ± 6.8, +4.1 ± 1.9 and −4.5 ± 2.2.

## Fix mod cost before the 1.7 release (2026-12-19)

`npcwalk_cost.ps1` with `PROFILE` + `GC_PROFILE`, uncapped, branch `claude/release-prep` (push blocks included):

| | fixes avg | share of frame | allocation |
|---|---|---|---|
| Stone Hill LS102, standing | 0.21–0.22 ms | 8.0–8.4% (2.5–2.75 ms frames) | 5.2–5.3 KB/frame |
| Stone Hill LS102, replaying the ram take | 0.26–0.32 ms | 7.8–9.2% | 6.7–7.4 KB/frame |
| Zephyr LS213, standing | 0.27 ms | 8.7% | 5.7 KB/frame |
| Zephyr LS213, replaying the Tub take | 0.27 ms | 8.3% | 5.7 KB/frame |

Up from 0.19–0.20 ms standing in Stone Hill (2026-11-19): more fixes, each a few µs. The NPC walk fix is still the
largest allocator (1.2–2.0 KB/frame), then the camera centering switch (0.78) and walking (0.6–1.4).

## Why the 1.7 regression runs fall short of 320 (2026-12-19)

Every short run against its level's own ceiling (the per-level table above, standing uncapped):

| Entry | Level | Reached at cap 320 | Cause |
|---|---|---|---|
| roof-laser | LS321 Frozen Altars | 274 | the level (256 standing) |
| rocket-camera | LS319 Evening Lake | 290 | the level (293) |
| byrd-jump, sparx-shot | LS315, LS309 | 282–284 | not measured apart; same harness as below |
| stick-release, walk-lattice | LS301 sky room | 288–313 | the machine: Spyro walking reaches 327 uncapped (below) |
| tub | LS213 Zephyr | 229–240 | actor trace (the check reads it) on the level's 280 |
| diving-duck | LS305 Seashell Shore | 164–214 | actor trace ~1.3 ms, and the replay ~0.8 ms slower than on 2026-12-13 |

`tools/tests/game/fps_modes.ps1` (LS301, Spyro, uncapped, probe pings 5 s apart):

| Where | probe off | replay, actors off | replay, actors on | full |
|---|---|---|---|---|
| level start, standing | 319 | 303 | 310 | 286 |
| sky test room, standing | 407 | 369 | 387 | 357 |
| sky room, a charseq walk | | 327 | | |

The probe modes differ by about ±10 FPS of noise, apart from `full` (~5% slower). A walk leaves 2% headroom over the
cap, and `t.MaxFPS 320` already paces a little under its value, so those runs land at 288–313.

`fps_ceiling.ps1 -Take LS305_20261213_194518 -Modes 'replay actors=off,replay actors=on'`: 219 and 204 with the
actor trace off, 168 and 164 with it on. The same take reached 246–274 with the trace off on 2026-12-13. Since then
the fix mod's walker rule covers every walker (`npcwalk`, 0.26–0.32 ms replaying), and the replay feeds random NPC
choices and runs the divergence check every frame; which of these accounts for the 0.8 ms is not measured yet.

While measuring this, two coordinator faults showed up and were fixed: a replay whose take stands still (this take
watches the duck) was stopped as idle after 60 s, and a heartbeat read during its replace made a request start a
second coordinator.

## Our own test runs froze the game (2026-12-25)

In mirror session `20261225_104706` the fast copy fell from ~270 to 72-94 FPS several times for 20-30 s, and the 30 FPS game froze for up to 0.8 s
(11:09:10, 11:10:20, 11:11:10, 11:13:50, 11:16:50). Three of the five line up with a full `Test-Rules.ps1` run by a session (11:10:17, the commit hook at
11:11:10, 11:16:50), which started ~70 programs at once; the other two were not traced. While a game runs it now starts 3 at a time at idle priority.
