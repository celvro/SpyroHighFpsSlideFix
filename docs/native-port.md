# Lua fixes as C++ or pak: what could move, and is it worth it

Status: research, 2026-12-13. Nothing ported.

## Question

The shipped fix mod is UE4SS Lua. Could some fixes run as a UE4SS C++ mod or as a pak (cooked asset or config
edits) and cost less frame time? Related: where the game's CPU time goes (game thread vs render thread, and how
much of the game thread is Lua): `tools/tests/game/cpu_profile.ps1`, results below.

## What the Lua costs today (measured before this)

From `docs/findings/frame-rate-ceiling.md` and `docs/ue4ss.md`:

- The whole fix mod: **0.19–0.23 ms a frame** (Zephyr; Stone Hill with 8 rams after the npcwalk rework), about
  6–7% of a ~3.1 ms frame at 320 FPS, 3% at 144, 0.6% at 30. Garbage: ~4.4 KB a frame, which makes a Lua
  collection every few seconds at high FPS (~1 ms per MB freed).
- Prices in this UE4SS build: a UFunction call from Lua 5–12 µs, a property read ~1 µs (a struct read is a new
  ~260 B table), `IsValid` 0.2 µs. The same work in C++ is tens of nanoseconds. So the Lua cost is nearly all
  the crossing between Lua and the engine, not the arithmetic.
- The probe adds 0.06–0.45 ms depending on its mode; it is a dev tool and not shipped.

## The options

### Pak (cooked asset or config edits)

Zero runtime cost, but a pak can only change what an asset holds: a constant, a property default, a notify
time. Every fix here is either framerate-dependent (it scales by this frame's dt, which no static value can) or
acts on engine state each frame. Per fix:

| Fix | Pak possible? | Why |
|---|---|---|
| druid (`Energize` notify time) | **yes**, exactly | A one-time montage edit (TriggerTimeOffset). But the Lua already does it once at level load: no per-frame cost to save. |
| rooflaser (1/30 s tick interval) | no | A class-default `TickInterval` would be reset by the game, which sets 0 for near actors and 0.1 s for far ones; the Lua re-applies it. |
| barrelspin, sandblock, balloon | only by editing Blueprint bytecode | The per-tick step would need `* DeltaSeconds * 30` in the cooked bytecode (UAssetGUI's Kismet editing). Possible but fragile, and the hooks only run in one level each, for a few actors: microseconds. |
| flame | no | The scale is (1/30)/dt, framerate-dependent. A static change would alter the look at 30 FPS. |
| dragon | no | The cause is in a native component (`DragonSineMovementComponent`). |
| everything on movement (walking, npcwalk, sheila, buzz, lizard, jump, glide, charge, camera, readjust, dust, animspeed) | no | Corrections to engine movement state per frame. |

Conclusion: **no pak saves frame time.** The one exact pak candidate (druid) costs nothing in Lua today. Paks
also bring conflicts with other mods that touch the same asset, and the repo has no pak pipeline any more
(restore from 50c1467).

### UE4SS C++ mod

Feasible here: UE4SS supports C++ mods (`CppUserModBase`, a `dlls/main.dll` in the mod folder), the UE4SS
source is at `~/code/RE-UE4SS` (examples in `cppmods/`), and the deployed `UE4SS.dll` is a local build (its
linker map matches). A C++ mod can do everything the Lua does (reflection reads and writes, Blueprint function
hooks through the same mechanism, `NotifyOnNewObject`) plus detour native engine functions directly.

What it would buy:
- Up to the fix mod's whole cost: ~0.2 ms a frame (+6–7% FPS at 300+, +3% at 144, nothing visible at 60).
- No Lua garbage, so no collection hitches from the fix mod.
- Cleaner fixes for the movement bugs: a detour on the engine's own walking code could fix the quantization at
  its source instead of correcting the result every frame.

What it costs:
- **ABI lock-in.** A C++ mod is compiled against one UE4SS version's headers. Players would need exactly the
  UE4SS build it was compiled for (we ship "UE4SS for Spyro" ourselves, so this is controllable, but a player
  with another UE4SS gets a crash rather than a Lua error).
- No hot reload; every change is a game restart (~37 s through the coordinator).
- Every fix's verification (regression takes, clips) has to be redone.
- Two languages for one mod during any transition.

### Hybrid

The cost is concentrated in the fixes that run every frame in every level: `walking`, `jump`, `glide`, `charge`,
`camera`, `dust`, `flame` (Spyro, every frame), `npcwalk` (every walker) and `animspeed` (every character, at
intervals). The level-specific hooks (`barrelspin`, `sandblock`, `balloon`, `rooflaser`, `dragon`, `druid`,
`lizard`, `buzz`, `sheila`, `readjust`) run only in their levels and only for a few actors. A port would start
with the always-on group and leave the level hooks in Lua.

## Where the CPU time goes (cpu_profile.ps1)

Run 2026-12-13 (`build\cpuprofile\20261213_192454\summary.txt`): copy h with the player's own graphics settings, Stone Hill (LS102, 8 rams), standing still, uncapped. The probe was in its cheapest per-frame mode (`mode replay actors=off`). There is one launch per config, and the main game waited at 30 meanwhile.

| | fix mod on | fix mod off |
|---|---|---|
| FPS (unsampled) | 299.2 | 294.9 |
| frame | 3.34 ms | 3.39 ms |
| game thread CPU | 3.17 ms/frame (95% busy) | 3.11 (92%) |
| render thread CPU | 2.99 ms/frame (90% busy) | 3.09 (91%) |
| third thread (likely the task graph or the async loader) | 1.65 | 1.24 |

**Both the game thread and the render thread are nearly saturated.** The game is bound by both. Taking time off one thread alone buys less than its share, because the other is close behind.

Game thread, where the sampled time goes (ms per frame scaled to the unsampled frame):

| Bucket | fix on | fix off |
|---|---|---|
| game exe (gameplay, Blueprint VM, movement, not under Lua) | 1.55 | 1.62 |
| OS (ntdll, kernelbase, win32u: syscalls, waits that spin) | 1.09 | 1.21 |
| **Lua, all of it** (VM + UE4SS bindings + engine code called from Lua) | **0.45** | **0.30** |
| PhysX | 0.12 | 0.14 |
| UE4SS hooks not under Lua | 0.07 | 0.05 |

Render thread: the game's render code ~0.9–1.1 ms, the driver ~0.45–0.5, the OS 1.7–2.0. No Lua.

What this says:
- **Lua is not where most of the time goes.** With the fix mod and a minimal probe it is ~13% of the game thread (0.45 ms). The fix mod's share is the on/off difference, ~0.15 ms (~5%), which agrees with its own `PROFILE` (0.19–0.23 ms). The other ~0.3 ms is the probe plus UE4SS's default mods (Keybinds, BPModLoader, ConsoleCommands...), and players don't run the probe.
- The fix mod did not cost measurable FPS: 299 with it, 295 without, inside the ±2–4% between launches.
- Inside UE4SS the top self-time is reflection lookup (`TFieldIterator<FProperty>::IterateToNext`, `FindProperty`: finding a property by name on every access), then the Lua VM (`luaV_execute`, table lookups). A C++ port would skip both.
- The OS share is large on both threads and is not explained yet. CPU time counts it, so it is not idle waiting: kernel time in Present/D3D on the render thread, and spin or yield loops or syscalls on the game thread. The next measurement would split user and kernel time per thread (`UserProcessorTime`/`PrivilegedProcessorTime`) and name the ntdll/win32u exports the samples land in (dbghelp resolves exports without a pdb).

Limits: one launch per config, standing still in one level. Sampling held each thread ~0.9 ms per walk and slowed the game from ~297 to ~231 FPS, so shares are of the sampled run. The game exe has no symbols, so the game's own time is not broken down further.

## Verdict

- **Pak:** saves nothing (above).
- **C++ port of the fix mod:** at most ~0.15–0.2 ms on the game thread. With the render thread nearly as busy, that is below what a launch-to-launch FPS comparison can show. Its real benefits are no Lua garbage, so no collection hitches, and cleaner native fixes for the movement bugs, not FPS. It also brings ABI lock-in to one UE4SS build and slower iteration. Not worth doing for performance alone.
- **For the test harness** the bigger Lua cost is the probe (~0.3 ms with the default UE4SS mods, more in full mode). Disabling the unused UE4SS default mods in copies, and keeping the probe in its replay mode, is the cheap lever there.
