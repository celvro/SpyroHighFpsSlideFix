# Video evidence: clips of a replay at 30 FPS and at a high cap

Roadmap item 13. A clip shows a bug or a fix at work: the same level replay take (`.claude/skills/level-replay`)
at 30 FPS and at a high cap, cut to exactly the replayed part, and put side by side for a findings doc, a
regression failure or a Nexus reply.

```powershell
.\tools\Record-Clip.ps1 -Replay -Take LS224_20261212_210309 -Cap 320 -Label 'FIX_STEP_UP off' -Baseline
.\tools\Make-SideBySide.ps1 -Clips a_cap30.mp4, b_cap320.mp4 -Title 'Cloud Temples ramp beam' -Slow 2
.\tools\Record-Clip.ps1 -Start -Out build\video\by_hand.mp4    # ... then
.\tools\Record-Clip.ps1 -Stop
```

## How it records

- **OBS Studio** (installed, 30.1.2), driven over its built-in websocket API (obs-websocket 5) from PowerShell
  (`tools/Obs.ps1`: connect, authenticate with the password in OBS's `global.ini`, send requests). Nothing to
  install, and OBS keeps the encoding on the GPU (NVENC).
- **Its own profile and scene collection, both `SpyroClips`**, made through the API on first use and set up
  again before every clip (cheap, and puts back anything changed by hand): simple output, NVENC "high
  quality", mkv (a crash mid-clip leaves a playable file), 1280x720 at 60 FPS, one scene with the game window
  (`window_capture` with Windows Graphics Capture, matched by exe, client area, no cursor, scaled to fit) and
  the game's own audio (`wasapi_process_output_capture`); the desktop and microphone of a new collection are
  muted. The user's profile and collection are switched back after each clip and never edited.
- **Window capture, not game capture**: game capture injects OBS's graphics hook into the game, which already
  carries UE4SS. Window Graphics Capture reads the window's own surface, so the game window may be covered by
  others (not minimized). The game runs windowed (`FullscreenMode=0`).
- **OBS only runs while a clip is recorded** when the script started it: it is started in the tray
  (`--minimize-to-tray --disable-updater --disable-shutdown-check --multi`) and closed with a window close
  afterwards. An OBS left running would keep capturing (the user's own collection has a display capture) and
  cost every later test frame time. An OBS that was already running is left running, and a recording already
  in progress is refused.
- **Clip span**: `replay ... record=1` (probe, `lib/cmd.lua`) writes `record_marks.txt` in the probe folder:
  a `start` line on the frame the take starts playing (replay time 0, after the level reload and the settle;
  `tools/replay.lua`'s `onPlay`) and an `end` line when the run ends (with game seconds played and frames).
  `Record-Clip.ps1` starts OBS recording before the replay, polls that file every 5 ms and reads OBS's
  recording time (`GetRecordStatus.outputDuration`) at each mark, then cuts the raw recording to that span with
  ffmpeg (re-encoded with x264, so the cut is frame exact). The probe's replay overlay (`[PLAY] <take> @<cap>
  fps play t/T s`) is burnt into every clip, so the alignment can be checked by eye.
- **Under the game test coordinator** a relative `-Out` without a folder goes in the test's done folder,
  `build\gametest\done\<id>\`, next to `result.json`. Elsewhere clips default to `build\video\`.

Each clip gets `<clip>.json`: take, cap, label, `fps` and `frameMs` (frames / game time of the run, from the
probe's end mark: the frame rate the run *reached*, recording included), the trace CSV, the span cut, OBS's
settings and, with `-Baseline`, the same replay's frame rate without OBS and `recordingCostMs`.

## Side by side

`tools/Make-SideBySide.ps1 -Clips <left>, <right> [, ...]` scales each clip to 1/N of 1280 wide, labels it from
its metadata ("cap 320 (ran 214 FPS)" and the `-Label` underneath), holds a clip that ends early on its last
frame and runs as long as the longest. Every clip starts at replay time 0, so starting them together aligns
them; replays are free-run, so after the first real difference the two diverge for good, which is the point.
`-Slow 2` plays at half speed (a step-edge stall is over in a few frames), `-Title` adds a line on top. The
output gets `<out>.json` with the clips and labels.

## Size: what is kept and what Claude looks at

Video is costly to hand around and costlier to look at, so the deliverables are small and a picture of a clip
is a single sheet (the user's rule, roadmap item 13):

- **Only the replayed span** is kept (the marks above). OBS records 1280x720 at 60 FPS with NVENC (capture and
  encode on the GPU, off the game thread); that raw file is deleted once cut unless `-KeepRaw` (the full
  quality original, only on request).
- **The clip**: 854x480, 30 FPS, x264 CRF 30 `slow`, no audio (`-ClipHeight`, `-ClipFps`, `-Crf`). The
  side by side: 1280 wide (two 640x360 cells, three 426x240), 30 FPS, CRF 30. Encoded after the replay, between
  runs, so x264 costs the game nothing.
- **One contact sheet per clip** (`tools/Make-ContactSheet.ps1`, written beside every clip and side by side as
  `<clip>.sheet.jpg`): 9 frames in a 3x3 grid, 320 wide each, every tile stamped with its time (= replay time
  for a Record-Clip clip; for a `-Slow` side by side, divide by the factor), the clip's take, cap, reached FPS
  and label on top. `-At 1.5,1.6,1.7` or `-From 1.4 -To 2.4` put the tiles on the moment the trace diverges.
  To review a clip, read the sheet, never the video or a run of frames.
- **Token cost** (image tokens are about width x height / 750, after a resize to at most 1568 px on the long
  edge): a 964x578 sheet is about 740 tokens; the same nine frames read one by one at 854x480 are about
  9 x 550 = 4,900; one full 1920x1080 frame alone is about 1,840 (resized to 1568x882). A sheet of nine costs
  about what 1.3 small frames cost.

SIZES

## Setup (once)

1. Turn OBS's websocket server on: `.\tools\Enable-ObsWebSocket.ps1` with OBS closed (or in OBS, Tools >
   WebSocket Server Settings > Enable). It keeps the port (4455) and the generated password; authentication
   stays on. Run it from a normal terminal: inside the Claude desktop app's package, writes to `%APPDATA%` go
   to a private copy that the real OBS never reads (found 2026-12-12). For the same reason a clip is best
   recorded from a script the coordinator runs (it runs in the user's terminal), so the OBS it starts is the
   real one.
2. ffmpeg for cutting and side by side: `winget install Gyan.FFmpeg` (`Find-Ffmpeg` also finds it in winget's
   package folder when PATH has not caught up). Without it a clip is the raw mkv, uncut, with the span in its
   metadata, and there is no side by side.

## Cost

Recording costs frame time on the same machine: window capture and compositing on the GPU the game renders
with, NVENC, and OBS's own threads. A clip's frame rate is therefore not the game's own, and a framerate
measurement must never be taken with a clip running. `-Baseline` plays the take once without OBS before
recording it and stores both.

MEASUREMENTS

## Proof: Cloud Temples ramp beam (`FIX_STEP_UP`)

PROOF
