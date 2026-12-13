# Roadmap: every framerate plays like 30 FPS

**Long-term goal (set 2026-12-12):** find and fix every framerate-dependent bug in all three games of Spyro Reignited Trilogy, so that any cap from 30 to 320+ FPS plays, looks and times out the same as 30 FPS (the console tuning), at a mod cost the player cannot feel.

"Done" means all four of these hold:

1. **Coverage.** Every level, playable character, minigame, boss and enemy class has been measured at 30 and at a high cap, by the tour, a replay take or the animation test room, and the result is recorded in a findings doc.
2. **No open divergence.** Every cross-framerate difference the tools report is either fixed and verified, or explained as not the framerate (like Cupid's arrows) or as not worth fixing (a doc says why).
3. **No regressions.** Each shipped fix has a replay take or scripted check that is re-run before every release and passes.
4. **Cheap.** The fix mod stays well under 0.5 ms a frame in the heaviest level (`docs/findings/frame-rate-ceiling.md`).

## Where things stand (2026-12-12)

Fixed and verified: see the table in `CLAUDE.md`. Still open:

| Area | Doc | What is left |
|---|---|---|
| Charge camera | `charge-turn-camera.md` | a charge restarted within ~0.5 s of stopping, steered by mouse at ~210 deg/s |
| Walk-off turn snap | `sliding-walking.md` | 8-way snap below 75% walk speed decided per frame; measured, not fixed |
| NPC stalls from rest | `npc-stalls.md` | general case (low-acceleration walkers); fixed per class so far |
| Tour charge cluster | `tour-2026-11.md` | 13 cross-checked charge findings (LS322/1556 first) |
| Spyro 3 reports | `s3-reports-2026-11.md` | Lost Fleet skateboard and laps, Hunter sliding, Spooky Swamp gem rocks |
| Cloud Temples | `jump-glide.md`, `charge-wall-stall.md` | whirlwind glide ending early (not reproduced, needs a hand take at ~180 FPS); ramp beam step-up fix (`FIX_STEP_UP`, 9cd2028) needs a release |
| Animations | `animations.md` | montage sweep measured on one level only |
| Untested above 270 | `turtle-soup.md` | turtle soup at 320 |

## Bug classes seen so far

Almost every fix falls in one of these, which is what the tools below are aimed at:

- **Position rounding far from the origin** (float32 at ~300,000 units): sliding, stalls from rest (Buzz, Sheila, Gulp, rams, Tub, Skelos lizard), charge wall stall, glide distance.
- **Fixed step per tick**: Blueprint timelines and Tick events adding a constant (balloon camera, barrel spin, sand blocks, fire dragon), the zero-gravity jump phase rounding to frames.
- **One-tick events missed or multiplied**: charge dust emitting nothing, druid anim notify skipped, roof lasers hitting once per tick, flame velocity.
- **Sub-step geometry**: per-frame moves too short to clear an edge (ramp beam bevel above ~180 FPS).
- **Latched bad state**: NaN velocity latching the gem thief's anim speed.

## Tools that would help

Existing tools are listed in `CLAUDE.md` ("Repo layout"). Proposed additions, most useful first:

1. **Regression suite (`tools/Test-Regressions.ps1`).** One canonical replay take per shipped fix (glide distance, braking slide, Buzz, Sheila, rams, Gulp, sand blocks, lasers, ...), listed in a manifest with the measurement and tolerance that proves it. Replays each at 30 and 320 and prints pass/fail. Run before every release, so a fix that breaks (as the charge camera did when the `clearHit` change went in) is caught by the tool, not by the player. **Built 2026-12-12** (`docs/regressions.md`): 5 fixes have a take and pass (Tub, step-up, braking, jump height, rams); 19 fixes still need a hand-recorded take, listed in the manifest as `needsTake`. In progress 2026-12-13: takes for the 19 being scripted and run across the game copies (session "Regression takes").
2. **Per-tick-step scanner (`tools/Scan-TickSteps.ps1`).** Run `AssetDump --code` over every Blueprint in the three chunks and flag `ReceiveTick` and `Timeline_*__UpdateFunc` bodies that add, rotate or count by a literal without multiplying by a delta. This class (balloon, barrels, sand blocks, lasers) has so far only been found when a player noticed it; a static list ranked by how visible the actor is would find the rest. **Built 2026-12-12** (`docs/scanners.md`): finds all 11 known cases.
3. **One-tick event scanner.** The same pass for anim notifies and particle triggers: notifies on montage windows shorter than 1/30 s or that gate logic (the druid), emitters with a single-tick burst or spawn-per-distance (the dust), timers and `Delay`s of zero. Output: a list to check in the animation test room. **Built 2026-12-12** (`tools/Scan-TickEvents.ps1`): finds both known cases.
4. **Framerate threshold sweep for replays.** `replay take=<id> caps=30,60,90,144,180,240,320` reporting the first cap where the result diverges. Thresholds point straight at the cause (the ramp beam fails at ~180 because a frame's move drops under the 2.5 unit bevel; braking sticks at ~80 FPS from the 1/32 step). **Built 2026-12-12** as `tools/Sweep-ReplayCaps.ps1` (`docs/cap-sweep.md`): the Cloud Temples beam stalls from ~126 FPS without the fix, not ~180.
5. **Coverage report (`tools/Get-Coverage.ps1`).** Join the tour stops, replay takes, animtest results and findings docs into one table of level x character x ability, each marked measured / fixed / explained / never measured. This is the measure of goal 1 above, and it shows what to record next. **Built 2026-12-12** (`docs/coverage.md`): 463/1100 level entries covered, 9/102 levels complete; most gaps are Spyro 3 stops measured only at 30/60, and fodder, which the tour skips.
6. **Origin-recentering experiment.** Call `SetWorldOriginLocation` before a level streams in and re-run the rounding-class takes. If the content survives the shift it removes the whole first bug class at once, including cases nobody has reported (half the tour's stops are within 2,048 units of their level's origin, where the step is 1/8192 instead of 1/32). Risks: world positions Blueprints store as plain vectors (patrol targets, `ReturnToOrigin` homes), the probe's "nearest `LevelTransform`" level lookup, and a ~0.1% change to 30 FPS glides. Keep the existing fixes as a fallback either way. **Tried 2026-12-12: no-go as a runtime rebase** (`docs/findings/origin-recenter.md`). The precision gain is real, but levels streamed in afterwards ignore the new origin, and stored world positions break AI (the Stone Hill ram drops its moves even at 30 FPS). Next attempt, if any: load levels already rebased (adjust the level transform before streaming) and find where the enemy AI keeps its world-space goal.
7. **Rounding-stall predictor.** For every character class, read `MaxAcceleration`, `MaxWalkSpeed` and its levels' distance from the origin, and compute the cap at which a move from rest rounds to zero (the `npc-stalls.md` static survey, made a script). Ranks the remaining low-acceleration walkers so `npcwalk.lua`'s class list can be filled without a take per enemy. **Built 2026-12-12** as `tools/Predict-Stalls.ps1` (`docs/findings/stall-prediction.md`).
8. **Lighter replay profile.** A probe config that loads only what a replay needs (inputs, actor trace), so replays reach the real 320 cap; with everything on, this machine tops out around 186 FPS, below several thresholds of interest. **Built 2026-12-13** (probe `mode replay actors=off`, `docs/probe.md`): uncapped Zephyr replays 202–225 → 262–285 FPS, about the game's own limit there (267 with both mods off).
9. **Tour-over-tour diff.** Compare a night's `compare-autotest.txt` with the previous night's, so a new finding (or a regression in a fixed one) stands out instead of being re-triaged from scratch. **Built 2026-12-12** as `tools/Compare-Tours.ps1`, run by `Tour-Unattended.ps1` at the end.
10. **Player-report intake.** A findings doc section (or issue template) per Nexus report with level, cap, vsync and input device, each turned into a take; the gem thief and Cloud Temples reports both hinged on a setting (vsync at load, ~180 FPS) the first report did not mention. **Built 2026-12-12**: daily Nexus check into `docs/reports/inbox.md` with triage fields, desktop push on new items.
11. **Several game copies at once.** Run tests on more than one copy of the game (hard-linked paks, own binaries and saved state), with the coordinator handing tests to free copies and running framerate-sensitive tests alone. One window holding several levels was ruled out (one world, one player controller, one Spyro). **Built 2026-12-13** (`docs/multicopy.md`, coordinator `-Copies a,b,c,d`): five games run tests in parallel, `-Exclusive` tests run alone; 6 games hold 30 FPS idle, 2 copies ran 4 tests 1.56x faster. The main game is kept windowed. Firewall prompts need `tools/Add-GameCopyFirewallRules.ps1` run once, elevated.
12. **Faster restart loop.** Each coordinator test costs a full restart (~1–2 min) plus menus, cutscenes and whole replays. Cut the menu waits in the probe's resume (title screen, game select, save slot), skip cutscenes and level-intro IGCs as soon as they start, and let a replay start at a marked point and stop after the part a test checks, so a test plays seconds of gameplay rather than the whole take. Measure the per-test time before and after. **Merged 2026-12-13** (`docs/restart-loop.md`): event-driven title menu (10.9 → ~8.3 s), probe `settle` (~2 s instead of ≥12), Steam release read from its log per closed process, `replay from=/to=`; projected ~60 → ~37 s from close to script, real figure being measured. Every test is capped at 600 s (420 s exclusive) so none holds the games.
13. **Video evidence.** Record clips that show a bug or a fix at work: the same moment at 30 FPS and at a high cap, side by side, for findings docs, regression failures and Nexus replies. OBS Studio is installed (driven via its websocket API); a replay or test marks start and stop, and the clip is saved next to the test's result. **Keep it cheap to review** (clips are read by Claude, and frames cost tokens): record only the replayed span, deliver small encodes (640x360 or 854x480, 30 fps, no audio, high-CRF H.264/HEVC or AV1, well under ~1–2 MB per 10 s; NVENC so the game thread is spared), and for review produce one contact sheet per clip (a labelled grid of ~6–12 frames, or keyframes at the moment the trace diverges) instead of feeding whole videos. ffmpeg 9.1 is installed (winget Gyan.FFmpeg, on the user PATH). In progress 2026-12-13 (session "Video evidence clips").
