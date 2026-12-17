# Pad session replay (every character, cutscenes and levels in between)

`ue4ss/DevMods/SpyroFpsProbe/Scripts/tools/padtake.lua` records the controller every frame for whatever pawn
the game gives the player (Spyro, Sheila and the other sub-characters, which `tools/replay.lua` cannot
drive), across levels, conversations and cutscenes. It replays the inputs through a virtual Xbox pad: ViGEmBus
1.22 and `tools/PadPipe` (C#, built to `build\PadPipe`, copied by `Install-UE4SS.ps1 -Probe`).

## Files (deployed probe folder)

| File | What |
|---|---|
| `pad_<id>.csv` | the inputs, per segment: `# seg,n,level,char,anchor,x,y,z,yaw,ctrlPitch,ctrlYaw,state,cut[,gems]`, then `t,lx,ly,rx,ry,lt,rt,buttons` rows |
| `pad_<id>_ref.csv` | the recording's trace: position, velocity, movement mode, sticks, control and camera rotation, game state |
| `pad_<id>_run<cap>_<stamp>.csv` | one replay's trace, same columns |

Segments start on a level arrival or a game-state change (3 in play, 5 conversation or cutscene, 2 and 7
loads). Only state-3 segments are played; the state-5 segment before each is kept with it (`pre`).

## Replaying

Write `padreplay.go` in the probe folder before the game starts (or after; it is read once):
`<id> [from=N] [to=M] [snap=0] [cam=0] [hold=0] [anchor=<s>] [gems=<seg>:<n>]`. Start from the save the
recording started from (`Restore-GameSnapshot.ps1`). `tools\Compare-PadRun.ps1 -Id <id>` prints, per played
segment, the gap at 1, 3 and 10 s and at the end, when it first passed 5, 25 and 100 units, and the FPS.

What the replay does, and why (all measured on `S_SHEILA`, session `S_20261215_021056` trimmed to segments
1–40: new game, Sunrise Spring, Moneybags, Sheila's Alp to its exit; 30 FPS through Steam with a PS5 pad):

- **Input lead.** A row reaches the game two frames after it is sent (pipe, virtual pad, XInput poll), so the
  row for `t + 2 frames` goes out, picked to the nearest recorded frame. About 0.5% of frames still land a
  frame late (OS scheduling; PadPipe runs at High priority), and one late frame in a jump turn parts a run.
- **Right stick Y is inverted** by the virtual pad (every replayed frame read `-ry`, 602 of 602), so it is sent
  negated.
- **Conversations and cutscenes.** The recording's own presses in the conversation before a segment are
  played at their recorded times, so it ends when the recording's did; one still up 1 s after they run out
  gets Y and A in turn, held 0.3 s every 0.7 s (the opening movies miss shorter presses). Buttons still held
  when a segment starts are masked until released (a Y from a skip is free look in play).
- **Segment start.** A segment begins on the frame the game reads state 3 again, and the character is
  put on the recorded start (`snap`, default on). For about 0.9 s after a conversation the game holds the
  camera wherever it put it, whatever the right stick does; a segment started 2 s late came out 70 deg off.
- **The camera is driven from the recording by default** (`cam=0` plays the right stick instead). After a
  conversation the conversation camera blends back and then snaps the control rotation to its own yaw,
  20 deg in one frame (`S_SHEILA` 29 at 1.43 s, Sheila otherwise matching to the frame). When that happens
  depends on how long ago the conversation ended. The user saw these snaps while playing ("snapped it
  forward after spawning or talking to characters, even while holding the stick"). With the camera driven,
  Sheila's segments 29, 33, 35 and 39 went from 1,100–3,600 units off at their ends to 0.7–5. As with
  `tools/replay.lua`, the game's own camera is then not what is tested.
- **The talk press.** A segment that ended by starting a conversation ends on Y; out of the NPC's reach Y opens
  free look and locks the character (Sheila frozen for segment 31). The last rows are held for the lead,
  and a character within 50 units of the recording's last position is put there just before the press.
  Segment 30's conversation still does not start in the replay, and 31 stays frozen: open.
- **Swapped characters.** A segment for a pawn the game already replaced (two short Spyro segments in LS306
  before Sheila) is skipped.
- **Gems.** Moneybags (Sheila's door, 300) counts real gems, not the HUD's debug extra (`debug - add treasure`
  only raises the HUD). A drifted run reached him with 172–280. With `gems=17:307` the replay collects loose
  gems still in the level, teleporting each onto the character, then breaks chests with their own
  `Treasure Chest - Force Break Now` for more (never the head-bash rock, the quest egg's).
- **Anchors** (`anchor=<s>`, off by default). Every s seconds, a character walking where the recording walked,
  within 50 units, is put on the recorded position at that instant (interpolated; a row a frame early is
  10 units at full speed). Each segment logs its anchor count, mean and largest correction. That
  correction is the drift per window.

## Results (2026-12-15)

The whole trimmed session replays unattended from the new-game save, at 30 and at 320: the intro, every
conversation, Moneybags paid, Sheila's level to its exit (about 9 minutes a run). Runs and comparison are
kept in `build\padsessions\S_20261215_021056\replays\` (`compare.txt`).

At 30 FPS with `anchor=2`, most segments end within 0–30 units of the recording. Mean correction per 2 s
window is 1.6–10 units; Sheila's 29 and 33 are within 2.5. Still lost: 31 (frozen, above), 35 from 13.6 s,
and 7 and 5, which part within 2–4 s on every run.

At cap 320 (vsync off, probe `mode replay actors=off`): 313–319 FPS in every segment but the first (297, its
1.2 s at the level load). Mean correction per window 3.7–21 units, about twice the 30 FPS figures. The first
parting in segment 3 is Spyro setting off from rest (facing -106 vs -115 deg) and stopping (-143 vs -155):
the 8-way turn snap decided per frame above 30 FPS, already open in `docs/findings/sliding-walking.md`.

Open: segment 30's conversation, the remaining late frames, and making the 30 FPS replay itself repeat to
within a few units over long segments without anchors.

## Spyro 1 home world, 30 vs 320 (2026-12-16)

Session `S_20261216_132951` (30 FPS, new game, all of Artisans), kept with the save the game wrote at each portal in
`build/padsessions/s1_20261216/` (`saves/`, `replays/<level>_<cap>/`). Each level is replayed from its own save.

- **Several copies at once:** every game sees every virtual pad, so a playback moves its player to its own pad's number
  (`SetPlayerControllerID`, log `this game listens to pad N`). The game reads its pad without focus. Four copies
  (the XInput limit) held 30 FPS. High caps run one at a time.
- **New `pad-replay` options:** `rest=1` (where the recording stood still for 0.7 s, the character is put on its spot and the
  drift logged; a segment the game leaves early goes on from the next rest), `travel=1` (12 s in the wrong level: travel),
  `at=<s>` (start the first segment that far in), `cap=<fps>`.
- **A Spyro window must be in front:** Windows gives a virtual pad to every app and the one in front acts on it. These runs were
  made without the game in front, and Windows Terminal opened 115 tabs from the replayed A presses (39 of the 46 after 14:48
  within a fraction of a second of a release). `PadPipe` now keeps a Spyro window in front (any copy's) and centres the pad while
  another window is there (`tools/PadPipe/FocusGuard.cs`); the log ends with `WARNING: another window was in front N time(s)`
  when input was lost. Checked with a Terminal window pushed in front 12 times: the game was back in 34 ms on average, 46 at most,
  and no tab opened. The PC can't be used for anything else during a replay.
- **Result:** every level plays to its end at both caps. Mean drift per 2 s anchor about 4-15 units at 30 and 9-23 at 320. Most
  large gaps at a rest occur at 30 too (missed ledges, dragons freed at another time), so they are drift, not the framerate.
- **Not comparable:** the Sunny Flight segment. It starts slower than the recording (215 against 301 units/s) at both caps
  and ends in the ground after ~9 s. Cause not found.
- **Reached at cap 320:** LS103, LS105 and LS106 mostly 313-315 (one LS106 segment 289), LS104 270-301, LS102 256-304,
  Artisans 295-317 except one segment at 218. Not traced.
- **Stuck in a wall corner** (LS102, level position (-1411, 453, 327), segment 80 at 79.3-80.9 s): a charge released in the corner
  leaves Spyro moving under 1 unit a frame for ~1.5 s. Same with the fix mod off at 30 FPS (`at=77.2 anchor=0.25`), and at
  320 with it on: the game's own.
- **Charge into the wall at segment 80, 19.5 s:** one 320 run bounced off, a second one slid along as at 30 (with the mod on and
  off). Contact angle, not the framerate.
- **Short jumps** come out one 30 FPS step too high in 9 of 39 at 320: `docs/findings/jump-glide.md`.
