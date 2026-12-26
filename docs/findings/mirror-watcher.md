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

- It reads `sync_events.txt` in the session folder, one case per `export` line (`utc=<seconds>`, else the line's Unix
  second), window = the 10 s before, never before the previous sync's import. `-At <s,...>` judges times by hand instead.
- Traces: `-TraceA`/`-TraceB`, else `traceA`/`traceB` in `session.json`, else `A_cap*.csv`/`B_cap*.csv` in the folder. It
  ends when `session.json` holds the launcher's result (`inputSamples`) or `watch.stop` exists.
- The launcher writes `session.json` at GO with the live traces and the level, so `-Session` alone is enough.
- `cases\case_NN\`: the two trace windows, `report.md`, `verdict.json`; `cases.md` lists them. An unknown case also gets
  `brief.md` (for a debugger session; the watcher starts none) and a pad take plus `tests.json`: replays at 30 and the
  copy's cap with every `FIX_*` on and off, queued by `Queue-MirrorCases.ps1` after play. The take starts at the last
  rest before the window, because a replay cannot give Spyro a speed. Its level and character are those of the
  window's segment in the recorded inputs (`# seg` line), so a case played after a portal is replayed in that level;
  `-Level` and `session.json` only stand in when the inputs do not say.
- A live trace is read from its end (the rows the window needs), and what follows its last line break is left out:
  the game writes in blocks that end in the middle of a row.
- Two more kinds of case, numbered in the order they are found:
  - `sync`: an import that failed or left a difference. What only the copy has collected is left out, no sync takes that back
    (`mirror-sync.md`). Nothing to replay.
  - a stretch of 10 s without a sync in which the games stayed over 150 units apart: the window before it began, `apart` when
    that window does not show why. One case per stretch.
- `cases.md` begins with **Issues**: the open cases by cause (movement, charging, a hit, the character that parted, or what the sync
  left), with the count and the case that replays best (from a rest, then the shortest take).
- A press during an import is not judged: it only names a newer file.
- `tools/Compare-MirrorWindow.ps1 -A <trace> -B <trace>` is the comparison alone.

## Alignment and noise model

Traces are aligned on the `utc` column when both have it, else by the offset under which the most stick and button
changes coincide. They part when, for longer than a few frames:

- speed: each game's speed is over 25 units/s outside the other's within ±0.05 s;
- movement mode: neither game has the other's mode within ±0.05 s;
- position: the drift since the window opened exceeds 8 units, plus one 30 FPS frame of travel per input change, plus
  1 unit a second and 2% of the distance covered (a turn taken a frame apart leaves a heading difference).

The last allowance comes from the 30-against-30 pair (`build\mirror\20261224_193845_cap30`, up to 35 units over 14 s),
which stays quiet at every window end.

Verdicts: `noise`, `known`, `world parted`, `unknown`, `sync`, `apart`, `unusable` (no alignment, or the games read different input).
`tools/mirror-known.json` holds the known signatures; only Spyro's own movement can be told from a pad trace.

Movement mode 5 is tagged `glide` only when Spyro went into it out of a fall with the jump button down; otherwise it is
`fly` (surface swimming and flight levels are mode 5 too, `docs/findings/jump-glide.md`). Mode 6 (custom) is `skate`: of the 49 cooked
assets that set a movement mode only `GA_Spyro_Skateboard` sets it, to 6/4. Native code was not searched, and the trace has no
column for the 4. Any other mode is `other`. None of these matches a known issue, so those partings come out `unknown`. From the
code and the docs only: the glide rule has not been checked against a trace of a swim or a flight level.

## Hits: what Spyro bumped into

- The launcher and the replays record with `near=1`: `lib/nearby.lua` writes every character within 800 units, ten times
  a second, to `..._near.csv`. The live cost to the fast game's framerate is unmeasured.
- A `hit` case lists the characters within 250 units of the contact point in both games. One within 120 units of it
  that was over 30 units apart makes the verdict `world parted`, with `npc.md` (the `npc-accel-check` question) instead
  of a debugger brief. The 120 is a guess at touching distance (the ram below was 56 away): a character that wanders
  at random is elsewhere in two live games anyway, and must not turn a wall hit into an NPC question.
- A hit case's queued replays with every fix on are filmed: `clips\side_by_side.mp4` and its `.sheet.jpg`, linked from
  `report.md`.

- A **knockback** in one game only is named: from one row to the next to 300 units/s or more in the air, rising, with no
  jump button in the 0.2 s before. Sgt. Byrd's is always 360 units/s and 75 up, at 30 and at ~260 FPS alike. The nearest character
  he was thrown straight away from (within 11 degrees) makes it `world parted`; it presumably threw something, which is not
  recorded. A knockback in both games within half a second is not reported.
- `Get-RowAt` does not interpolate: `[Math]::Max(0, <double>)` takes the integer overload, so it returns the nearer row. Correcting
  it makes the comparison stricter (a bump half a second long became a parting), so the noise model has to be measured
  again with it.

## Checked on Sgt. Byrd: `20261225_111922` (LS315)

| Case | What it was |
|---|---|
| 01, 11 | knocked back in one game only, thrown straight away from a `GardenerRhynoc` 371 and 258 units off |
| 02, 12 | what followed 01 and 11: the copy stood elsewhere and bumped into something the other never reached |
| 03 | a talk's walk-in that began one 30 FPS frame later in the 30 FPS game |
| 04, 07, 10, 13 | the bird cages (`mirror-sync.md`); a later press that leaves the same difference is now the same case |
| 08 | a flight whose height parted at one jump press in a fall (`char-byrd.md`, "Open"), then different bumps |

## Checked on a session: `20261225_104706` (LS301, LS302)

Judged again offline from its traces: 34 cases, 16 of them open, in 5 causes. Skateboarding 7 (3 of them stretches no sync
had marked), an import that left level actors or chests different 7, a mid-air charge 1, a hit 1. It took 4 minutes for
9 minutes of play, most of it the comparisons.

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

**It was the ram** (replayed again with character positions and clips, 2026-12-24). `BP_CES1015_Ram_681` runs down
Spyro's line, and is 117 units apart in the two games at the contact, 56 from Spyro in the fast one. Verdict
`world parted`; no debugger brief is needed. Clip: `cases\case_01\clips\side_by_side.mp4`.

The ram's own speed in these replays says nothing about the framerate: it was touching Spyro. At 30 FPS Spyro clears it
and it lunges at about 300 units/s; in the fast replays they meet and it is held under him (181; with every `FIX_*` off it
also sets off late, the known slow start of `npc-stalls.md`, and reached 167). With Spyro out of its way and
the NPC walk fix on, it speeds up at 200 and 320 FPS as it does at 30: not a framerate bug (`npc-stalls.md`).
