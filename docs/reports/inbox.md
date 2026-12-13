# Nexus inbox

New posts and bug reports from the mod's Nexus page (Posts and Bugs tabs), appended by
`tools/Get-NexusReports.ps1` (once a day by the "Nexus reports" scheduled task). Newest run last.
Queue states: `to-triage` (a bug to reproduce: fill in the triage fields), `to-read`,
then edit to `testing`, `fixed`, `answered` or `no-action` as it is handled. The seen-list is
`inbox.json` next to this file; never edit keys there by hand.

## Run 2026-12-13T04:06:46Z

### Bug 1144145: something to look into  `to-triage`
- ThePunisher2, 2026-10-03 20:36 UTC. Nexus status: New issue. Version: High Fps Gameplay Fixes - Version 1.5.0
- Link: https://www.nexusmods.com/spyroreignitedtrilogy/mods/286?tab=bugs

> In Spyro 2 Skelos Badlands where you have to defeat the dinosaurs that hatch from the eggs, one of them is supposed to jump up 2 steps which it never does (the second round of that minigame) and gets stuck there
>
> In Sunny Beach when you encounter the Master Chef and his turtle soup minigame, one of them comes out of the tube then turns around and walks against the wall

Triage (fill in; "?" = ask the reporter):
- Game / level: Spyro 2 Skelos Badlands (LS212) orb mission, round 2; Sunny Beach (LS206) turtle soup, round 2
- FPS cap (and actual FPS): ~90 through RTSS with the in-game limiter off (his Posts reply 180813570, 2026-11-29); the turtle problem went away with the in-game limiter
- Vsync / external limiter (RTSS, driver): RTSS at 90, in-game unlimited
- Input device: ?
- Mod version: 1.5.0 (the Skelos fix shipped after this report)
- Repro steps: turtle soup, second game: one turtle leaves the tube, turns round and walks into the wall
- Likely related (findings doc / fix): Skelos: `docs/findings/skelos-badlands.md`, `FIX_LIZARD_STEPS` (fixed, verified; already answered in Posts). Turtles: `docs/findings/turtle-soup.md` (matched 30 FPS at 220-270 with the in-game cap; never measured with an external limiter or at ~90)
- Suggested test: turtle soup round 2 with the in-game cap off and frames paced outside the game at ~90, against 30. `MoveOutOfTube` is `TraverseWaypointsOnce` with a 4 s / 80 unit exit, so uneven frame times are the suspect. Hand-record a take of LS206 round 2 (`level-replay` skill), replay it and compare with `tools/Compare-ReplayActors.ps1 -Class BoxTurtle`. Mark the Skelos half fixed on Nexus.

### Bug 1192023: Cloud Temples Gliding Glitch  `to-triage`
- ABCR2018, 2026-12-12 23:04 UTC. Nexus status: New issue. Version: High Fps Sliding And Jump Fix 1.0.0 - Version 1.6.0
- Link: https://www.nexusmods.com/spyroreignitedtrilogy/mods/286?tab=bugs

> On the level "Cloud Temples" in Spyro: Ripto's Rage, gliding terminates almost immediately after gliding off the first magic whirlwind in the level. This issue occurs when setting the FPS a8 180, but the actual in-game FPS can vary from 140 to 180 FPS depending on the level since my GPU is maxing out.

Triage (fill in; "?" = ask the reporter):
- Game / level: Spyro 2 Cloud Temples (LS224), first whirlwind (`BP_Whirlwind2_592`)
- FPS cap (and actual FPS): in-game cap 180, actual 140-180 (GPU bound, so frame times vary)
- Vsync / external limiter (RTSS, driver): ?
- Input device: ?
- Mod version: 1.6.0
- Repro steps: walk to the first whirlwind and ride it; the forced glide at the end of the ride stops almost at once
- Likely related (findings doc / fix): `docs/findings/jump-glide.md`, "Cloud Temples whirlwind glide ends at once" (not reproduced with teleport-in and scripted input at 30/144/180/uncapped). Candidate there: `Glide_CheckAltitudeGain` cancels a glide whose Z has not dropped since the last tick, which uneven GPU-bound frame times could trigger. Not the ramp beam (`FIX_STEP_UP`, charge-wall-stall.md)
- Suggested test: ask the reporter about vsync, input device and whether it happens on every ride. Hand-record the walk-in, ride and glide at cap 180 with the GPU loaded (high `r.ScreenPercentage`) so frame times vary, and replay at 30 (`level-replay` skill, queued through `tools/Request-GameTest.ps1`).

