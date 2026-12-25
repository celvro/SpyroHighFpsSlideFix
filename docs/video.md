# Video evidence: clips of a replay at 30 FPS and at a high cap

Roadmap item 13. A clip shows a bug or a fix at work: the same level replay take (`.claude/skills/level-replay`)
at 30 FPS and at a high cap, cut to exactly the replayed part, and put side by side for a findings doc, a
regression failure or a Nexus reply. A fix session records one with a single queued request: "Video-verifying a fix" below.

```powershell
.\tools\Record-Clip.ps1 -Replay -Take LS224_20261212_210309 -Cap 320 -Label 'FIX_STEP_UP off' -Baseline
.\tools\Make-SideBySide.ps1 -Clips a_cap30.mp4, b_cap320.mp4 -Title 'Cloud Temples ramp beam' -Slow 2
.\tools\Record-Clip.ps1 -Start -Out build\video\by_hand.mp4    # ... then
.\tools\Record-Clip.ps1 -Stop
```

## Recorder: ffmpeg, not OBS

Decided 2026-12-24: every new clip is filmed with ffmpeg. The recorder makes no difference to review tokens (those
depend on the images opened); ffmpeg can be pointed at one game copy's window, and needs no websocket, profile or password.

- **`gfxcapture`** (in the installed ffmpeg 9.1) is the one to use: Windows Graphics Capture of a single window by
  `hwnd`, as OBS does it, with `h264_nvenc` for encoding. Only its options have been read so far; no clip has been made with it.
- **`gdigrab`** has filmed clips (`Save-Clip` in `tools/tests/game/opened_level.ps1`, 20 FPS). It films the screen area, so anything
  covering the window is in the picture. Its cost per frame wasn't measured.
- **Still on OBS:** `Record-Clip.ps1` and everything that calls it (`video_clip.ps1`, the character tests' `-Clip`/`-Video`).
  Switching it must keep the cut to the probe's marks, the metadata and `-Baseline`; game audio would be lost, which clips drop anyway.

The rest of this page describes the OBS recorder until then; sizes, contact sheets and side by side stay as they are.

## How it records (OBS, being replaced)

- **OBS Studio** (installed, 30.1.2), driven over its built-in websocket API (obs-websocket 5) from PowerShell
  (`tools/Obs.ps1`: connect, authenticate with the password in OBS's `global.ini`, send requests). Nothing to
  install, and OBS keeps the encoding on the GPU (NVENC).
- **Its own profile and scene collection, both `SpyroClips`**, made through the API on first use and set up
  again before every clip (cheap, and puts back anything changed by hand): simple output, NVENC "high
  quality", mkv (a crash mid-clip leaves a playable file), 720 lines at the game window's own aspect (960x720 for the coordinator's 640x480 window, 1280x720 for 16:9; `Get-ObsCanvasSize`) at 60 FPS, one scene with the game window
  (`window_capture` with Windows Graphics Capture, matched on the game's own window: its `UnrealWindow` title, class and exe; client area, no cursor, scaled to fit) and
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

- **Only the replayed span** is kept (the marks above). OBS records 720 lines (at the window's aspect) at 60 FPS with NVENC (capture and
  encode on the GPU, off the game thread); that raw file is deleted once cut unless `-KeepRaw` (the full
  quality original, only on request).
- **The clip**: 480 lines at the window's aspect (640x480 for a 4:3 window, 854x480 for 16:9), 30 FPS, x264 CRF 30 `slow`, no audio (`-ClipHeight`, `-ClipFps`, `-Crf`). The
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

Measured on the Cloud Temples take (11.1 s replayed, 2026-12-13): the three clips are 560, 655 and 740 KB
(854x480, 30 FPS, ~0.5-0.7 MB per 10 s), each sheet 57 KB, and the three-up side by side at half speed
(1278x296, 22 s) 880 KB with a 61 KB sheet. Those clips were recorded on a 16:9 canvas with side bars around the coordinator's 640x480 (4:3) window;
since 2026-12-13 the canvas follows the window's aspect, so a clip is 640x480 with no bars (verified 2026-12-13: `build\gametest\done\20261213_021459_290_zealous-carson-1bff1e\LS224_20261212_210309_cap320.mp4`, 640x480, 747 KB for 11.1 s, 244.8 FPS reached at cap 320; its 3x3 sheet is 964x758, 81 KB, about 975 image tokens).

## Video-verifying a fix (one command per clip)

From a session's own worktree, with the fix set as wanted in that checkout's `config.lua`:

```powershell
.\tools\Request-GameTest.ps1 -Script tools\tests\game\video_clip.ps1 -Arguments '-Take','<take id>','-Cap','320','-Label','FIX_X on' -Level <LS###> -Exclusive -Timeout 240
```

- **Always `-Exclusive`.** Every game copy's window has the same title, class and exe, so OBS cannot be
  pointed at one slot's game, and `Record-Clip.ps1` refuses to record while more than one game runs. An
  exclusive request also keeps other games off the GPU and CPU while the clip records and encodes.
  `-Exclusive` alone stopped being enough with the coordinator's frozen batch mode, which keeps the copies' games
  open (frozen) between tests: every clip failed with "4 games are running". Since 2026-12-14 the coordinator
  sends a request whose script or arguments mention `video` or `Record-Clip` (`Test-NeedsOnlyGame`) the way it
  sends an old checkout's: it waits for every slot, closes the copies' games, and runs it alone in main.
- **One clip per request** (about 1-2 minutes with the restart): the fix on at the high cap, then off (flip it
  in `config.lua`, queue, wait for the result before flipping it back: the coordinator deploys the working
  tree when the request starts), and a 30 FPS reference if the take has none. Add `-Baseline` only when the
  recording's frame-time cost matters.
- The clip, its `.json` (reached FPS, trace CSV, span) and its `.sheet.jpg` land in that request's
  `build\gametest\done\<id>\` in the main checkout. Read the sheet, not the video; put a side by side together
  afterwards with `Make-SideBySide.ps1` (offline, no game).
- An intermittent bug (a stall above some framerate) may not show in every run; check the clip's trace, as
  `video_ls224.ps1`'s `-Attempts` does, and record again if it did not.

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

Measured with `-Baseline` at cap 320 on the Cloud Temples take, the probe loaded, exclusive (2026-12-13):

| Run | Without OBS | Recording | Cost |
|---|---|---|---|
| `FIX_STEP_UP` off | 256.1 FPS (3.905 ms) | 248.8 FPS (4.019 ms) | 0.115 ms a frame |
| `FIX_STEP_UP` on | 226.3 FPS (4.418 ms) | 208.0 FPS (4.808 ms) | 0.390 ms a frame |

So recording costs roughly 0.1-0.4 ms a frame (3-8% at ~250 FPS), within the run-to-run spread of the
baseline itself (226 against 256 FPS for the same take). Enough to matter for a frame-time measurement
(never take one with a clip running) and for a stall that only shows above some framerate: a clip at cap 320
runs at ~210-250 FPS, so check the clip's `fps` against the cap the bug needs (`docs/cap-sweep.md`).

## Proof: Cloud Temples ramp beam (`FIX_STEP_UP`)

Take `LS224_20261212_210309` (Spyro charges up the ramp and over the bevelled beam at replay time ~1.6 s),
`tools\tests\game\video_ls224.ps1`, one clip per exclusive coordinator request, 2026-12-13:

| Clip | Reached | Stood at the beam (t 1.4-3.5 s, speed < 20) | Size |
|---|---|---|---|
| `build\gametest\done\20261213_015419_568_zealous-carson-1bff1e\ls224_cap30_fixon.mp4` | 30 FPS | 0 s | 655 KB |
| `build\gametest\done\20261213_014107_478_zealous-carson-1bff1e\ls224_cap320_fixoff_1.mp4` | 248.8 FPS | **1.02 s** | 560 KB |
| `build\gametest\done\20261213_015419_373_zealous-carson-1bff1e\ls224_cap320_fixon.mp4` | 208 FPS | 0 s | 740 KB |

The sheets show it at a glance: with the fix off Spyro is still in the beam corridor from 4.3 s to the end of
the take (the replay's inputs run on without him), while with it on, at 320 as at 30, he charges out across the
courtyard and into the next room. Side by side: `build\video\ls224_beam_sbs.mp4` (three-up, half speed,
in the branch's worktree) and a beam-moment sheet made with `-From 2.6 -To 5.0`; at three cells across the
sheet tiles are small, so the per-clip sheets are the better evidence for a stall.

Two harness bugs this run found and fixed: `SetVideoSettings` over the websocket left OBS's recording output
unable to start (a "Starting the output failed" dialog, nothing in OBS's log; the canvas now goes in the
profile, which is reloaded), and the window spec took its title from `MainWindowTitle`, which is UE4SS's
console when the game starts through `Spyro.exe`, so OBS captured the console (it now names the game's own
`UnrealWindow`).
