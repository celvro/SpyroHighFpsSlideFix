# Mirror play: one pad, a 30 FPS game and a 320 FPS copy at once

The player plays at 30 FPS. A game copy at 320 gets the same pad input at the same moment. Where the two part, there
is a framerate bug.

## Use

```powershell
.\tools\Start-MirrorSession.ps1 -Level LS102
```

It queues a hand session (ahead of every test). Wait for `GO`, play in the left window with the pad, close either game
to end. `-Cap`, `-Copy` (default `e`, never a coordinator slot), `-Raw` (never round the pad), `-Unattended` (a
scripted pad, ends by itself). Output in the main checkout's `build\mirror\<stamp>\`:

| File | What |
|---|---|
| `A_cap30.csv`, `B_cap320.csv` | the two pad traces (`pad_<id>_ref.csv`, `docs/pad-replay.md`) |
| `A_cap30_inputs.csv`, `B_cap320_inputs.csv` | the takes' `pad_<id>.csv`: a `# seg,n,level,char,...` line per segment, then the pad rows |
| `session.json` | level, caps, take ids, trace paths, written at `GO` with the live traces in the probe folders; rewritten at the end with the copies here, character(s), framerate reached, frames with input and the share of samples with the same input (`inputSamples` only in the final write) |
| `start.sav`, `A_end.sav`, `B_end.sav` | the save both games start from and each game's at the end: what each won counts in the defeat matrix (`docs/defeat-matrix.md`), and the board's coverage is refreshed after the session |

- **Aligning the traces:** the `utc` column is Unix time in seconds, the same clock in every game: `os.clock()` plus an
  offset measured once by waiting for `os.time()` to tick at `pad-record start` (under a second). `wall` is `os.clock()`,
  per process. `GameplayStatics::GetAccurateRealTime` counts from each process's own start, so it cannot be used.
- The traces are flushed every second, so a game closed mid-recording loses at most its last second.
- At the start the copy gets the install's save, and its Spyro and camera are put where yours are. Enemies and other
  actors are each game's own.
- **Keyboard and mouse reach only the focused game**: mirror play is pad only.

## How the pad reaches both games

A game started by these tools has no Steam overlay, so it never sees the DualSense itself (`docs/pad-standard.md`).
`PadPipe std` reads it over USB and drives one virtual Xbox pad, and every game reads XInput without focus
(`docs/pad-replay.md`). By default the pad is rounded while recording (8 stick directions, whole-1/30 s presses),
which also gives both framerates the same press lengths; the pad's mute button switches that off.

## Proof (2026-12-24, `tools/tests/game/mirror_proof.ps1`, probe pad as the input, LS102)

- One virtual pad drove the install at 30 and copy `e`: the same input in 147-148 of 150 samples.
- 30 against 30: 0.1 units apart after 1.5 s of steady running, about one 30 FPS frame of distance added at each stick
  or button change, 35 units after 14 s. That is the noise floor.
- 30 against 320 (272.6 FPS reached, probe in full mode, LS102's own ceiling is about 280): the gap jumped from 5 to
  83 units in half a second where Spyro set off again after a jump (speed 47 against 185), ten times over the noise.

## Unattended check of the launcher (2026-12-24, `.\tools\Start-MirrorSession.ps1 -Unattended`, LS102)

A scripted pad (`PadPipe std --source`) stood in for the player, pad-only, through the coordinator (slot main, copy `e`):

- The same input at the same instant (`utc`) in 159 of 161 samples; neither game loaded Steam's overlay.
- In the steady part the game held 30 FPS and the copy about 290 (cap 320); the reported figure was 239, as the slowed
  frames under 50 ms around the stall below still count. LS102's own ceiling is about 280-316
  (`docs/findings/frame-rate-ceiling.md`); two games share the CPU.
- Both games stalled (about 10 frames over 50 ms, up to 0.6 s) as the scripted pad's program ended and unplugged the
  virtual pad. A hand session keeps the pad until the end. The reported framerate leaves such frames out and counts
  them (`hitchesA`/`hitchesB` in `session.json`).
- The sync button (Insert, or both stick buttons) and what it takes over: `docs/findings/mirror-sync.md`.

## Live test with the PS5 pad (2026-12-24, 20:36, LS102, `build\mirror\20261224_203617`)

The player's DualSense on USB drove both games through `PadPipe std`, with the install in front:

- Input in 398 frames of the 30 FPS game and 3800 of the copy; the same input at the same instant in 606 of 620 samples.
- The game held 30 FPS (one frame over 50 ms); the copy 303.6 (cap 320), no hitches.
- The session ended by closing a game, and the traces and `session.json` were written.
