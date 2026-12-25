# Mirror-play watcher

Mirror play (`docs/mirror-play.md`): one pad drives a 30 FPS game and a faster copy. The watcher judges each sync
offline, with no AI until a case is unknown.

## Use

```powershell
.\tools\Watch-MirrorSession.ps1 -Session <build\mirror\stamp> -TraceA <live ref trace> -TraceB <live ref trace> -Level LS102
```

```powershell
.\tools\Queue-MirrorCases.ps1 -Session <build\mirror\stamp>
```

- It reads `sync_events.txt` in the session folder (`qpc=<seconds>` or the first decimal number of each line), one case per
  line, window = the 10 s before, never before the previous sync. `-At <s,...>` judges times by hand instead.
- Traces: `-TraceA`/`-TraceB`, else `traceA`/`traceB` in `session.json`, else `A_cap*.csv`/`B_cap*.csv` in the folder. It
  ends when `session.json` holds the launcher's result (`inputSamples`) or `watch.stop` exists.
- The launcher copies the traces and writes `session.json` when the session ends; during play they are only in each
  game's probe folder, so a live watch needs `-TraceA`/`-TraceB`/`-Level`.
- `cases\case_NN\`: the two trace windows, `report.md`, `verdict.json`; `cases.md` lists them. An unknown case also gets
  `brief.md` (for a debugger session; the watcher starts none) and a pad take plus `tests.json`: replays at 30 and the
  copy's cap with every `FIX_*` on and off, queued by `Queue-MirrorCases.ps1` after play. The take starts at the last
  rest before the window, because a replay cannot give Spyro a speed.
- `tools/Compare-MirrorWindow.ps1 -A <trace> -B <trace>` is the comparison alone.

## Alignment and noise model

Traces are aligned on the `qpc` column when both have it, else by the offset under which the most stick and button
changes coincide. They part when, for longer than a few frames:

- speed: each game's speed is over 25 units/s outside the other's within ±0.05 s;
- movement mode: neither game has the other's mode within ±0.05 s;
- position: the drift since the window opened exceeds 8 units, plus one 30 FPS frame of travel per input change, plus
  1 unit a second and 2% of the distance covered (a turn taken a frame apart leaves a heading difference).

The last allowance comes from the 30-against-30 pair (`build\mirror\20261224_193845_cap30`, up to 35 units over 14 s),
which stays quiet at every window end.

Verdicts: `noise`, `known`, `unknown`, `unusable` (no alignment, or the games read different input).
`tools/mirror-known.json` holds the known signatures; only Spyro's own movement can be told from a pad trace.

## The first unknown: a mid-air hit (`20261224_194156_cap320`, 30 against ~270 FPS)

The gap that jumps at 2.0-2.5 s after the first push is not a start after a landing: Spyro is still airborne. Both games
jump, let go of the stick and push forward again while falling. At the push the fast game, about 1 unit behind and
higher, is stopped by something at y 1671.8, z 414.9: its fall speed drops from -110 to -5 and it creeps (10-40 units/s,
sliding in -x) for about 0.2 s, while the 30 FPS game passes the same spot at z 414 and keeps falling. It lands 0.3 s
later and stays behind.

**Replayed** (the case's take, 2026-12-24, `cases\case_01\runs\`): 30 FPS passes, 320 (271 reached) is stopped at the same
spot with every fix on, and 320 (258) with every `FIX_*` off hits there too, about 3.5 units earlier. Takeoff at 320 is
about 6 units behind and lower than at 30, and passes y 1672.9 1.3 units higher. One 30 and one 320 run each way: repeat,
and try a second fast cap, before calling it a bug.

From the traces alone it matches no known issue: `sliding-walking.md` is walking only, and `jump-glide.md` is rise,
release and glide (landing on ledge edges is listed there as untested). Whether it is a framerate bug or a 1-unit
knife edge on a lip is open: the slow rebuild from zero resembles the zero-displacement frames of
`charge-wall-stall.md`, which were framerate-dependent, but that is a lead, not a finding.
