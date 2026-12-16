# Unreal config tweaks: measuring "performance ini" changes (2026-12-13)

Many UE4 games get "performance mods" that are only ini lines (`Engine.ini` `[SystemSettings]`, streaming and GC settings). This is a repeatable way to measure one on this game, and what the usual ones do here.

## How to measure one

```powershell
.\tools\Request-GameTest.ps1 -Script tools\tests\game\ini_tweak.ps1 -Arguments '-Tweak','gc-quiet' -Exclusive -Timeout 420
.\tools\Summarize-IniTweaks.ps1          # every run so far, baseline against tweak per tweak
```

- **Tweaks are named in `tools\ini-tweaks.json`.** A `console` tweak is a list of console commands. The harness applies them live through the probe's new `console` verb (`tools\Invoke-Probe.ps1 'console r.Foo 1; r.Bar 0'`), and its `reset` puts the game's own values back. An `ini` tweak names file → section → key → value, written into the user config before a launch.
- **It runs in spare copy `h`**, which is not a coordinator slot (`docs/multicopy.md`). A tweak written into its `Saved_h` config can never reach the games other tests use. Every launch starts from `build\initweak\pristine_h` (the copy's config as first seen), so a run that dies with a tweak written in cannot leak it into the next. `h` runs in a 1280x720 window with the player's graphics settings (`-Graphics keep`). The main game waits at cap 30, which costs an uncapped game nothing measurable (`docs/multicopy.md`).
- **The workload** is a replay of a fixed take, uncapped (`replay take=<id> cap=0`, probe `mode replay actors=off`). The default take is `LS213_20261119_151147`, 39 s of Zephyr. A replay first reloads the level's gameplay sublevels (`tools/replay.lua`), so its first ~5 s are a level entry: two ~1 s frames of the reload itself, then a few 15–150 ms frames while the reloaded actors start. The rest is ordinary play through a level that streams.
- **Order.** Console tweaks: one launch, a 12 s warm-up replay (not counted), then baseline and tweak alternating ABBA, so a cold first run counts against neither. Ini tweaks: one launch per run (~95 s each), so one baseline/tweak pair per request. Queue a second request with `-TweakFirst` for the reverse order.
- **What is reported**, per run, from PresentMon for the copy's process only, between the replay command and its end:
  - average FPS
  - 1% and 0.1% lows: 1000 / the 99th and 99.9th percentile frame time
  - frames over 2x the median, and how many of those fell in the first 5 s (the level entry)
  - frames over 50 ms, and the longest frame
  - mean `CPUBusy`/`GPUBusy`
  - the probe's own replay FPS, as a cross-check

  Each run is appended to `build\initweak\results.jsonl`, and its PresentMon CSV is kept under `build\initweak\<stamp>_<tweak>\`.
- **Noise floor** (`baseline` against itself, 2 runs each, one launch): average FPS 235 vs 231 (±2%), 1% low 151 vs 147, frames over 2x median 75 vs 71, frames over 50 ms 5 vs 5.5. Across launches (ini tweaks) the baseline itself ranged 221–236 FPS. **Differences under ~4% in FPS, or ~10 in the hitch count, are noise.**
- **Not changed by any tweak: gameplay timing.** Every tweak here is rendering, streaming or memory management. None touches `t.MaxFPS`, the fixed-frame-rate settings, `MaxSimulationTimeStep` or anything that sets dt, so every framerate still plays like 30 FPS. A tweak that changes how the game looks is marked as such.

## What the game ships (chunk0 `Falcon/Config/DefaultEngine.ini` over `Engine/Config/BaseEngine.ini`)

The usual suspects are mostly done already:

| Setting | Shipped | UE default |
|---|---|---|
| `s.AsyncLoadingThreadEnabled` | **True** | False |
| `gc.TimeBetweenPurgingPendingKillObjects` | **30** | 61.1 |
| `gc.MergeGCClusters` | True | False |
| `s.PriorityAsyncLoadingExtraTime` | 5 | 20 |
| `s.LevelStreamingActorsUpdateTimeLimit` | 15 | 5 |
| `s.LevelStreamingComponentsRegistrationGranularity` | 5 | 10 |
| `r.Streaming.PoolSize` | 1500 (`RendererSettings`), but `sg.TextureQuality` sets it per level: 400/600/800/1000 MB at 0–3 (`BaseScalability.ini`) | |
| `s.ForceGCAfterLevelStreamedOut` | 1 (not set) | 1 |
| `[ConsoleVariables]` | `t.MaxFPS=30` at startup; the user's `FrameRateLimit` replaces it | |

There is no shader pipeline cache (no `PipelineCaches` folder in the paks), and on D3D11 in 4.19 `r.ShaderPipelineCache.*` does nothing anyway.

## Results: replay (Zephyr, uncapped, 2026-12-13)

Runs from `.\tools\Summarize-IniTweaks.ps1`; the mean, with the range over the runs. "Entry stall" is the time spent beyond 16.7 ms in frames longer than that during the replay's first 6 s (its sublevel reload). "Own" frames over 50 ms are the ones the main game did not show at the same moment.

| Tweak | config | runs | avg FPS | 1% low | entry stall ms | own >50 ms in level | machine stalls >50 ms | CPU / GPU ms |
|---|---|---|---|---|---|---|---|---|
| baseline (noise floor) | A | 2 | 239 (237–241) | 159 | 2,095 | 0 | 3 | 3.58 / 1.15 |
| | A again | 2 | 237 (233–241) | 155 | 2,097 | 0 | 3 | 3.65 / 1.16 |
| gc-purge-120 | baseline | 2 | 225 (223–227) | 148 | 2,378 | 0 | 9 | 3.81 / 1.16 |
| | tweak | 2 | 235 (231–239) | 159 | 1,668 | 0 | 9 | 3.69 / 1.16 |
| no-gc-after-streamout | baseline | 2 | 235 (231–238) | 152 | 1,658 | 0 | 4 | 3.81 / 1.15 |
| | tweak | 2 | 235 (231–239) | 160 | 1,464 | 0 | 4 | 3.82 / 1.13 |
| stream-slice-small | baseline | 2 | 228 (226–231) | 146 | 2,140 | 0 | 6 | 3.76 / 1.16 |
| | tweak | 2 | 231 (228–234) | 148 | 1,587 | 0 | 4 | 3.80 / 1.17 |
| texture-pool-3g | baseline | 2 | 231 (230–232) | 155 | 2,201 | 0 | 4 | 3.73 / 1.16 |
| | tweak | 2 | 232 (232–232) | 151 | 2,212 | 0 | 4 | 3.75 / 1.16 |
| create-shaders-on-load (ini) | baseline | 2 | 228 (224–233) | 141 | 2,153 | 0 | 5 | 3.80 / 1.18 |
| | tweak | 2 | 236 (233–239) | 148 | 1,627 | 0 | 3 | 3.81 / 1.17 |
| copy-graphics (ini) | baseline | 1 | 229 | 149 | 2,072 | 0 | 4 | 3.80 / 1.17 |
| | tweak | 1 | 242 | 152 | 2,119 | 0 | 5 | 3.70 / **0.47** |
| lowest-graphics (ini) | baseline | 1 | 244 | 154 | 1,281 | 0 | 2 | 3.58 / 1.16 |
| | tweak | 1 | 234 | 142 | 2,083 | 0 | 10 | 3.86 / **0.41** |

- **The game has no hitches of its own in the level.** In every run, every frame over 50 ms after the replay's first 6 s also showed in the main game at the same moment (to within 20 ms). The main game is a different process, waiting at 30, so those were the machine's: other sessions' work on this shared PC, or the compositor both windows present through. There were 2–10 of them per 40 s, up to 0.6 s, and how many depended on the launch (that is, on what else was running), not on the config. Without the canary they look like a tweak's hitches: `lowest-graphics`' tweak run had 10, and its "worse" FPS came from them. As the user expected, the small levels stream without traversal hitches.
- **The ~2.1 s "entry stall" is the replay's own reload**, two ~1 s frames as `quicksave.reloadLevel` unloads and reloads the gameplay sublevels. A real level entry is behind a loading screen. It also comes out at ~1.1 s now and then, in baselines too (`lowest-graphics` baseline, one of each pair in several tweaks), so the lower means of `gc-purge-120`, `stream-slice-small` and `create-shaders-on-load` are that coin, not the tweak.
- **Average FPS** moves by up to ±4% between launches. Within a launch, no tweak moved it beyond the noise floor, except the graphics settings: `copy-graphics` halves GPU time (1.17 → 0.47 ms), so the game honours those ini values, and it gains ~5% FPS on a CPU-bound game. Shadows, texture pool, GC and streaming time slices do nothing measurable.
- **The usual suspects are already in the game's config** (table above): the async loading thread, a short GC purge interval, and tight streaming time limits. The texture pool is the scalability default, and 3 GB instead of 400 MB changed nothing: Spyro's textures fit.

## Results: level entry (`-Workload travel`)

`-Workload travel` travels to one level and then to another of the same game, and times each travel from the command until Spyro stands in the new level. For the 8 s after each arrival it counts the copy's own frames over 50 ms, judged against the main game as above. The baseline against itself (3 runs, `build\gametest\done\20261213_092944_670_*`, Zephyr → Summer Forest → Zephyr; the test hit the 420 s limit before its fourth run):

| Travel | seconds (3 runs) | own frames >50 ms in the 8 s after | longest frame after | FPS after |
|---|---|---|---|---|
| LS213 Zephyr → LS201 Summer Forest | 8.82, 8.82, 8.88 | 0, 0, 0 | 166 (a machine stall), 27, 29 ms | 268–277 |
| LS201 → LS213 | 32.47, 32.52, 32.47 | 0, 0, 0 | 21, 22, 40 ms | 226–247 |

- **A level entry is clean.** Nothing of the game's own over 50 ms right after arriving, and nothing over 40 ms apart from one machine stall.
- **Travel time is fixed, not loading.** It repeats to ±0.06 s, and the way into Zephyr is a constant 32.5 s, so the fades and the arrival sequence set it (Spyro 2 plays a level entry cutscene, which a travel waits out), not the disk. The paks sit in the file cache after the first load. Loading tweaks have nothing to win here, on a machine with this much RAM. A cold first load after boot was not measured.
- The harness now travels LS201 ↔ LS202 (`-TravelTo`, `-TravelBack`) so a run fits the time limit. Two runs with that pair were queued and had not run when the coordinator was paused (10:05): `create-shaders-on-load` and `async-loading-thread-off` (`20261213_100553_646`/`_783`). `.\tools\Summarize-IniTweaks.ps1` shows them once they have run.

## Verdict

**No player-facing ini recommendation.** On this game and this PC:
- The game is CPU-bound (~3.6 ms CPU against ~1.2 ms GPU per frame at 1280x720), so GPU-side settings change little.
- The loading and GC settings the usual mods set are already in the shipped `DefaultEngine.ini`.
- Neither the levels nor the level entries show hitches of the game's own.

The only measurable gain is lower graphics settings (`copy-graphics`: +5% FPS, half the GPU time). That changes how the game looks, which the game's own menu already offers. None of the tweaks touches gameplay timing.

Not run, because everything above landed in the noise: `stream-slice-big`, `one-frame-lag-off` (a latency setting, not a framerate one), `texture-streaming-off` and `shadows-cheaper` (in `tools\ini-tweaks.json`, one request each). Worth a look on a slower machine, where GPU and disk matter more: the same harness, with a cold file cache for the travel workload.

## Files

- `tools\tests\game\ini_tweak.ps1`: the test (`-Tweak`, `-Workload replay|travel`, `-Take`, `-Repeat`, `-TweakFirst`, `-Copy`, `-Window`)
- `tools\ini-tweaks.json`: the tweaks
- `tools\Summarize-IniTweaks.ps1`: the tables, recomputed from the kept PresentMon CSVs (replays) and `results.jsonl` (travel)
- probe `console` verb (`lib/cmd.lua`)