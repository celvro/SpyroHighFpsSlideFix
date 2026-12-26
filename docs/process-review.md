# Process review: how each framerate bug was found, and the cheapest way to find the next ones

Written 2026-12-19 on main a07011a. Sources: every `docs/findings/*.md`, `docs/scanners.md`, `docs/regressions.md`,
`docs/findings/stall-prediction.md`, both tour docs, `docs/reports/inbox.md` (main checkout, gitignored) and
`git log` (482 commits up to 2026-12-14, 70 more to 2026-12-16). Costs are calendar days, commits touching the
doc and fix module, and the dead ends each doc records. Many docs were split out of CLAUDE.md on 2026-09-18 in
one commit, so for September fixes the dates come from earlier commit subjects.

## Summary

- **About 42 shipped fixes or fix parts**, plus ~15 things measured and found to match 30 FPS. They came in three
  waves: 2026-09-13..18 (21, from what the user saw while playing, reports and probe traces), 2026-10-06..11-20
  (8, all from reports), 2026-12-12..16 (13, from scanners, the stall predictor, character test rooms and reports).
- **The world tours found no bug that got fixed**: 45 cross-checked findings over two tours (20 in November,
  25 in December), 0 fixes. Building the tour took ~80 commits (2026-09-20..11-06) plus 1012 min of running.
- **The static scanners, rerun 2026-12-19, find every Blueprint per-tick bug and every one-tick-event bug that
  was ever fixed** (13 of 13 steps including the two they found themselves, 2 of 2 events) in ~5 s. Five of
  those bugs had earlier cost a player report and 1–3 days each.
- **The rounding stall was rediscovered class by class** (Buzz, Sheila, lizard, Tub, rams, Gulp, Hunter,
  diving duck) over three months before a general rule (2026-12-13) replaced the class list. The cause was
  understood on 2026-09-16.
- **The native SP3 "whole-frame timer" bugs** (Sparx shot, Agent 9 gun, held jump, kick/club, Byrd ramp) were
  found by five separate character sessions on 2026-12-13/14. Their parameters sit in the Blueprint defaults the
  stall predictor already dumps; a grep of those dumps lists all five, and 17 more classes with the same kind of
  parameter that nobody has measured.

## Scanner rerun (2026-12-19)

| Tool | Rows | Known cases found | Notes |
|---|---|---|---|
| `tools\Scan-TickSteps.ps1` | 245 rows on 165 assets (same as 2026-12-12) | 11/11 of its `$known` list; plus Dino Mines rocks (asset rank 12 in `scanners.md`'s candidate list) and the S3 rocket camera (#18), both fixed 2026-12-13 from this list, are not yet in `$known` | ~5 s |
| `tools\Scan-TickEvents.ps1` | 163 rows on 132 assets (same) | 2/2: charge dust asset rank 2, druid notify rank 3 | ~5 s |
| `tools\Predict-Stalls.ps1` | 742 classes, 549 ranked (onset under 360) | every measured rounding stall agrees (Gulp 150, rams 152, Sheila at Buzz 304, diving ducks 67 at the top of the list, Hunter skater 172 at line 20); not Tub or the lava lizard (collision) | 6.5 min with cached dumps |
| grep of the predictor's dumps for SP3 native time parameters (`m_cycleDelay`, `m_timeMax`, `m_holdRange`, `m_thrustParams`, `DelayTimes`, ...) | 22 classes | all 5 native whole-frame bugs' parameters (Sparx `m_cycleDelay 0.12`, Sheila `m_timeMax (0.05, 0.2, 0.25, 0.15)`, Bentley/Agent 9/Sheila `m_holdRange`, Byrd `m_thrustParams (-1, 1, 5)`; Agent 9's gun `DelayTimes (0, 0, 0.33)` from `AssetDump BP_CPS3342_Agent9Gun.uasset`) | seconds; now `tools/Scan-NativeTimers.ps1` (below) |

What the scanners do **not** list (checked by asset name in both CSVs): Buzz, Sheila's Buzz walk, the lava
lizard, Gulp's walk, the rams, Tub, the gem thief, Hunter's braking, the readjust walk, any SP3 sub-character
ability, Spyro's glide/jump/charge/camera. All of these live in native code (CMC, Phasmid movement, SP3
components, the follow camera), which the bytecode scanners cannot see by design. The Sheila row that does appear
(`HitBySheila`, rank 193) is a state-gated one-off, not her stall; the Agent 9 and Hunter rows are a jet ski
effect and a minigame score.

## Per bug

Found by: **U** the user playing, **R** a report (Nexus or relayed by the user), **P** probe measurement during
other work, **LR** level replay, **CT** character test room (`tools/tests/game/char_*.ps1`), **SS** step/event
scanner, **SP** stall predictor, **T** world tour. "Would catch" judges the cheapest detector that exists now.

| Bug (fix) | Class | Found by | Cost | Cheapest detector now | Would catch |
|---|---|---|---|---|---|
| Braking slide that never ends (`walking.lua`) | rounding | U | 09-13, initial release | regression `braking`; predictor's playable table | yes (predictor gives Spyro's onset) |
| Acceleration lanes (`FIX_WALKING_ACCELERATION`) | rounding | P (charge traces) | 09-14, side effect | stop/start test in a test room | partly: a start test shows it; no static tool does |
| Stuck from standstill at 320 (`walking.lua`) | rounding, mod gap | R at 320 | 09-16, 1 commit | regression `walking-acceleration` | yes, as a regression; it was the fix's own gap |
| Jump/hover height (`jump.lua`) | whole-frame timer (GameplayEffect) | U + P | 09-13..14; heights first measured wrong | test room jump at 30/320 | yes (CT); no static rule for GameplayEffect durations |
| Glide start one frame late (`FIX_GLIDE_START`) | whole-frame timer | P (glide tracker) | 09-18, one revert | test room glide | yes (CT) |
| Glide distance drift (`FIX_GLIDE_DISTANCE`) | rounding (moving) | P | 09-18 + 10-10 log-spam follow-up | test room glide | yes (CT) |
| Braking from full speed +60% (`FIX_BRAKING`) | engine braking sub-steps | CT (Sheila) | 12-14; **dismissed earlier the same day** on Agent 9 and Bentley as "integration offset"; an older doc claimed braking agreed to a unit | stop test `stop_distance.ps1` | yes; it was visible in every character's stop since September |
| Walk-off turn (`walkoff.lua`) | per-frame decision (8-way snap) | LR | seen 11-17, fixed 12-16 | replay of a walk-off take | yes (LR); not static: anim/input logic in `CharacterInputComponent_Spyro` |
| Charge wall stall (`FIX_WALL_SLIDE`) | collision sweep + rounding | R + quicksave | 09-18, ~3 sessions; spot stopped reproducing after a reload | regression `wall-slide` (no take yet) | partly: needs the spot |
| Cloud Temples ramp beam (`FIX_STEP_UP`) | collision sweep threshold (~126 FPS) | R + hand take | 12-12, one day; threshold revised 180 → 126 by the cap sweep | cap sweep on a take | yes, once a take exists |
| Charge turn slip (`FIX_CHARGE_TURN_SLIP`) | native per-frame step (friction blend) | R | 09-14 | regression `charge-turn` | yes (CT/LR) |
| Mouse charge steering (`FIX_MOUSE_CHARGE_STEERING`) | input sampling | R | 09-14 | none automated (mouse) | no: no mouse test exists |
| Camera centering speed and switch (`camera.lua`) | native per-frame step | R | 09-14..16, disassembly | regression `camera-reset` | yes as a regression; found only by feel |
| Stuck charge camera (`FIX_STUCK_CAMERA`) | native latch (also at 30) | R | **09-14..10-11, ~8 sessions**; 09-16 "verified" runs never hit the bug; 10-10 proposal to delete the fix withdrawn after an A/B | `camrepro` A/B | partly; the first controlled A/B (10-11) is what settled it |
| Charge dust (`dust.lua`) | one-tick emitter | R | 09-14, one day | event scanner, asset rank 2 | **yes, 5 s** |
| Flame breath lines (`flame.lua`) | particle velocity from a per-frame move | R + Nexus screenshot | **09-15..17, ~6 sessions**, particle disassembly, first fix (disable) replaced | none (particle asset, not bytecode) | no |
| Frame spikes (`lib/lookup`) | mod bug (`StaticFindObject` miss) | R | 09-15 | probe frame-time profile | n/a (mod bug) |
| Green druid notify (`druid.lua`) | one-tick notify | R | 09-14, 3 sessions | event scanner, asset rank 3 (only logic notify at a blend-out in the game) | **yes, 5 s** |
| Fire dragon segments (`dragon.lua`) | clamped delta + native per-call lerp | R | 09-14..15, disassembly | step scanner, asset rank 36 (`delta-floor`) | partly: listed, below 35 assets with louder evidence |
| Freed dragon walk-in (`walking.lua`) | mod bug + rounding from rest | R | 09-17, 4 attempts | replay of a walk-in | yes (LR); mod regression |
| Balloon camera S1/S3 (`balloon.lua`) | per-tick step | R | 09-18, one day | step scanner, asset rank 20/22 | **yes, 5 s** |
| Rocket camera S3 (`balloon.lua`) | per-tick step | SS | 12-13, one tickwatch run each cap | step scanner #18 | **yes (it did)** |
| Dino Mines rocks (`rockfall.lua`) | per-tick step | SS | 12-13, same day | step scanner #12 | **yes (it did)** |
| Bamboo barrels (`barrelspin.lua`) | per-tick step | R 11-19 | one day; first measured from far away (0.1 s tick hides it) | step scanner, asset rank 9 | **yes, 5 s** |
| Frozen Altars lasers (`rooflaser.lua`) | per-tick call | R 11-19 | one day | step scanner, rank 41, targets 43–48 | **yes, 5 s** |
| Sand blocks (`sandblock.lua`) | per-tick step | R 11-20 | measured 11-20, committed 12-12; far-actor pitfall again; long-tick bug found in review 12-14 | step scanner, asset rank 8 | **yes, 5 s** |
| Buzz runs in place (`buzz.lua`) | rounding from rest (car mode) | R | 09-18, 3 versions; a session measured the unfixed game (NavWalking unhandled) | stall predictor | partly: predictor covers CMC walkers, not Phasmid car mode |
| Sheila stalls at Buzz (`sheila.lua`) | rounding from rest | R | 09-18 | stall predictor (onset 304) | **yes** |
| Lava lizard (`lizard.lua`) | sweep refusing tiny moves | R | 10-06, 3 runs | none | no: collision, like Tub |
| Tub (`npcwalk.lua`) | sweep at an edge, below rounding onset | R? | 11-18..19 | none | no: predictor validation says so |
| Stone Hill rams (`npcwalk.lua`) | rounding from rest | R + LR | 11-19 | stall predictor (onset 152) | **yes** |
| Gulp (`npcwalk.lua`) | rounding from rest | R 11-19 | one day; first fix launched him | stall predictor (onset 150) | **yes** |
| Hunter braking creep (`npcwalk.lua`) | rounding (braking) | R 11-19 | 11-19..12-13; race can't be scripted, synthetic push | stall predictor (onset 172, line 20 of 549) | partly: lists the class; the braking creep needed the general rule |
| Diving ducks (`npcwalk.lua`) | rounding from rest | SP | 12-13; random AI needed `Scan-RandomStates` and replay feeds | stall predictor (top of 549, onset 67) | **yes (it did)** |
| Gem thief idle pose (`animspeed.lua`) | NaN latch | R | 09-27..10-06, a session lost to unrelated pak mods; real poisoning never reproduced | none | no |
| Readjust walk short (`readjust.lua`) | native path timing after a delayed landing | R 11-19 | ~2 days incl. quest-save reverse engineering, `egg-reset` tool | none | no |
| Sparx shot +33% (`sparxshot.lua`) | native whole-frame timer | CT | 12-13; harness rediscovered that SP3 characters ignore `lib/input.lua` | dump grep: `m_cycleDelay 0.12` | **yes, seconds** |
| Agent 9 gun +9% (`sp3gun.lua`) | native whole-frame timer | CT | 12-13..14, 14 doc commits (with the held jump and Professor checks) | `DelayTimes 0.33` | **yes** |
| SP3 held jump (`subjump.lua`) | native whole-frame timer | CT, **found twice in parallel** (Agent 9, Bentley) | 12-14; review found it boosted Sheila's double jump | `m_holdRange (0.1, 0.225)` | **yes** |
| Kick/club phases (`submelee.lua`) | native whole-frame timer | CT | 12-14 | `m_timeMax` | **yes** |
| Byrd flappy climb +25% (`byrdjump.lua`) | native per-frame step | CT | 12-14; three harness traps | `m_thrustParams (-1, 1, 5)` | partly: lists the param, a per-frame step needs reading |

Measured and found to match 30 FPS (not bugs): super charge, flight speed (S1), thief chase (2%, not worth it),
turtle soup at 220–270, steam vent, Spooky Swamp rocks, Agent 9/Bentley/Sparx/Sheila/Byrd basic moves, the
Professor animation report, the boss-level 0.01 s timers and Moneybags/fan/flight-pitch scanner rows.
Open: Lost Fleet wipeouts and laps, Cloud Temples whirlwind, Bentley push blocks (Nexus, 2026-12-18), Icy Peak
thief, Byrd descent (+3.6%), stuck camera with fast mouse steering, the 4 Spyro 3 charge-start stops.

## Per class

| Class | Fixed | Cheapest detector | Cost per find with it | Gap |
|---|---|---|---|---|
| Per-tick step in Blueprint (timeline, tick, per-tick hit) | 8 (balloon x2, rocket, rocks, barrels, lasers, sand, dragon) | step scanner | 5 s + one `tickwatch` run per cap (~2 min coordinator) | particle assets; native steps; rows need a read to drop one-offs (3 of ~10 top rows checked were false) |
| One-tick event (notify, emitter, timer) | 2 (dust, druid) | event scanner | 5 s + a look in the test room | visual-only rows need eyes; flame lines (particle module) are outside it |
| Rounding from rest / braking creep (CMC walkers) | 10 (Spyro x3, glide distance, Buzz, Sheila, rams, Gulp, Hunter, ducks) | stall predictor + one general `npcwalk` rule | 5 min offline; the general rule makes per-class finds unnecessary | Flying/Swimming classes (53 at 320) not covered; Phasmid car mode |
| Sweep refusing tiny moves at edges | 4 (wall slide, step-up, lizard, Tub) | none | a report + a take each | no detector: candidate = collision probe sweeping a capsule over level geometry at 1/320 s steps (not built) |
| Native whole-frame timer / per-frame ramp (SP3 abilities, GameplayEffect, glide wait, jump) | 8 (jump, glide start, Sparx, gun, held jump, melee, Byrd, kick braking frame) | **none yet**; grep of CDO dumps lists the parameters | seconds to list, one test-room run per character to confirm | build it (process change 2) |
| Engine braking sub-steps | 2 (Spyro/all walkers, Sheila's kick end) | stop test `stop_distance.ps1` | one run per character | visible in every character test since 09-13 but filed as noise |
| Native per-frame step (camera, charge blend) | 3 | test room or replay A/B | 1–3 days with disassembly | no static view of native code |
| Input sampling / per-frame decision | 2 (mouse steering, walk-off) | level replay | days | mouse never automated |
| NaN latch, quest timing, particle velocity | 3 (gem thief, readjust, flame) | none | 2–9 days each | one-offs; report-driven is right for these |

## Dead ends and false alarms, by cost

| What | Cost | Result | Early check that would have cut it |
|---|---|---|---|
| World tour (Nov) + S3 tour at 320 (Dec) | ~80 commits 09-20..11-06 (45 on 09-21 alone, mostly dialogue/input-gate handling), 1012 min run, 63 coordinator pieces in Dec | 45 cross-checked findings, **0 fixes**; 34 were input order (stick before button), unlanded teleports, noise or initial conditions; Cupid was an arrow | a 30-vs-30 pass first (noise floor), and a unit test of the input order; both are cheap and would have removed ~3/4 of the findings |
| Stuck charge camera | ~8 sessions over 4 weeks | fix kept after a controlled A/B | do the A/B with the fix off first; the 09-16 "verified" runs never reached the bug |
| Flame lines | ~6 sessions, particle disassembly | velocity scaling | a localSpace on/off toggle (which disproved rounding) before disassembling modules |
| Origin rebasing | 1 day | no-go: AI stores world positions | rebase at 30 FPS and watch one AI first |
| Multiplayer spike | 2 days, 2 game runs (first produced no data) | no-go | `mpspike_scan.ps1` (offline `GetPlayer*` count) decided it alone |
| ini tweaks, native port | 1 day each | no gain | the CPU profile (game thread 3 of 3.3 ms; fix mod 0.15–0.2 ms) already predicted both |
| SP3 character harness | each of 5 character sessions rediscovered: SP3 characters ignore `lib/input.lua`, free look on F/LeftControl, talk triggers near the start, `eval` globals discarded | | one shared "SP3 test room" helper (real keys, free look off, clear spot) before the first character |
| Far actors tick every 0.1 s | barrels and sand blocks first measured "no difference" | | `tickwatch forcetick=1` / stand next to it, now in `scanners.md` |
| Braking dismissed as offset | the 60% braking gap was in the Agent 9 and Bentley data hours before Sheila's run fixed it | | judge every stop distance against 30 FPS, never as "integration offset" |

## Process changes, ranked

1. **On any new level, character or report, run the three offline tools first and read the rows for that
   asset** (`Scan-TickSteps -Only <level or class>`, `Scan-TickEvents`, `Predict-Stalls`). 5 s to 5 min, no game.
   They cover 16 of the ~42 fixes (21 with change 2 below). Expected saving: the 1–3 days and the player report each of barrels, lasers,
   sand blocks, balloon, dust and druid cost; for the remaining unmeasured rows (Haunted Tomb boulder, robot
   Gulp worms/orb, Super Bonus saucer, emitter respawns) one `tickwatch` run each instead of waiting for reports.
2. **Build `Scan-NativeTimers.ps1`** (~half a day): from the Blueprint defaults the predictor already dumps, list
   every native ability parameter that is a duration or a per-frame step (`m_*Delay`, `m_timeMax`, `m_holdRange`,
   `m_thrustParams`, `DelayTimes`, `m_flapInterval`, ...) with its 30 FPS frame-rounding error
   `(ceil(T·30)+1)/30` against `T`. It would have listed all five SP3 bugs before the five character sessions
   ran. Unmeasured rows it would hand over today: Colossus Yeti boxing `m_timeMax` (Bentley's boxing minigame),
   Hunter `m_delay (1, 0, 0.65)` and `m_holdRange`, Hunter Wings and Crazy Ed, Byrd `m_flapInterval 0.466` and
   `m_delay 0.6` (a candidate for the unexplained +3.6% descent), Sparx `m_cycleDelay 0.5` weapons and
   `m_damageTime` on 12 Sparx-realm enemies and bosses.
3. **Fix the class, not the instance, once a cause is known.** The rounding stall was understood 2026-09-16
   and fixed per class until 2026-12-13 (Buzz, Sheila, Tub, rams, Gulp, Hunter: six separate investigations).
   Same for the whole-frame timers: one shared helper for "delay counted in frames" would have served Sparx, the
   gun and the melee. Saving: roughly one session per later instance.
4. **Drop the world tour as a bug finder**; keep it only for coverage. 0 fixes from 45 findings. If it runs,
   run a 30-vs-30 pass first and discard anything within that noise. Saving: the tour's night runs and the
   triage of each finding (the December tour alone was 63 coordinator pieces).
5. **Make the character test room the default for anything native** (movement, abilities): one scripted run per
   character at 30 and 320 with walk, stop, turn, tap and held jump, attack, fire. Six fixes came from it in two
   days. First write the shared SP3 harness (real keys, free look off, spot clear of talk triggers) once, and
   judge every quantity against 30 FPS with no "offset" exceptions. Saving: the harness rediscovery in each of
   five sessions, and the braking fix would have come in September.
6. **Run a controlled A/B with the fix off before any long investigation or any "verified".** The stuck camera
   (4 weeks), flame lines and the gem thief all had a phase where runs never exercised the bug. Saving: the
   largest single sinks in the log.
7. **Offline go/no-go before feasibility spikes**: an asset count or a CPU profile settled multiplayer, ini
   tweaks and the native port, each after a day of game work.
8. **Housekeeping**: add the rocks and rocket camera to `Scan-TickSteps.ps1`'s `$known` list so the recall
   check covers them; give the 2026-11-19/20 report batch a source line in `inbox.md` (their origin is unrecorded).

## What was built from this (2026-12-19)

| Change | Built | Where |
|---|---|---|
| 1. Offline tools first | `tools/Triage-Offline.ps1 -Level LS### / -Class <name>`: docs and properties naming the target, then every scanner's and the predictor's rows, in one file | `docs/scanners.md`; stage 1 of the bug-hunt skill |
| 2. Native timer scanner | `tools/Scan-NativeTimers.ps1`: 143 rows on 44 assets, all 6 shipped native fixes found (rows 2–29); the model's gap matches the measured one (gun 8.8% vs 9%, Sparx 25% vs 25%) | `docs/scanners.md`, "Native frame-counted timers", with the unmeasured candidates |
| 3. Fix the class | `util.frameGap30` / `util.delayForFrameGap` in the fix mod, used by `sp3gun.lua` and `sparxshot.lua` (the property puts the bug back in the helper); the skill's fix stage says to extend the class's fix | `lib/util.lua`, `mod_spyro_props.lua` |
| 4. Tour | the input-order artefact behind 21 of the December tour's 25 findings is fixed in the probe (`input.apply` sends a frame's buttons before its axes, a property puts the old order back); `Compare-Autotest.ps1` already had the 30-vs-30 floor; the skill lists the tour as coverage, not a bug finder | `lib/input.lua`, `probelib_input_props.lua` |
| 5. Character test room | `tools/tests/game/Sp3Char.ps1` (dot-sourced) with the probe's `tools/sp3char.lua`: take over the character (conversations, play-as), the sky test room, one home spot with the camera behind, leave free look, light probe mode per cap, posted key schedules, and `Compare-Sp3To30` judging every cap against the 30 FPS run (a property checks it, with `-ExpectDiffer` for fix-off runs). `subjump.ps1`, `char_agent9.ps1` and `char_bentley.ps1` use it (Bentley's moves now run in the test room); Sheila's, Sparx's and Byrd's scripts keep their own probe runners and can take its setup steps | `.claude/skills/spyro-fps-bug-hunt` |
| 6. A/B with the fix off | `Request-GameTest.ps1 -FixOff FIX_A,FIX_B`: the coordinator deploys the checkout and turns those switches off for that test only (no second worktree); recorded in `result.json` | `docs/gametest.md`, `tools_game.props.ps1` |
| (checks) | 2026-12-19 through the coordinator: `sp3-gun` PASS (0.367 s at 30 and uncapped 387 FPS, on the harness), `sparx-shot` PASS (0.1675 against 0.1667 s, 292 FPS, LS309's own ceiling with the probe; a first run in game copy a measured nothing: Sparx's real keys need the focused main game, queue it `-Main`), `subjump.ps1` Bentley and `char_bentley.ps1` on the harness ran every move (above) | |
| 7. Offline go/no-go | a line in the skill's stage 1 | skill |
| 8. Housekeeping | rocks and rocket in `Scan-TickSteps.ps1`'s `$known` (13 of 13). The report batch's source line is in `docs/findings/s3-reports-2026-11.md`: typed in by the user, not from the Nexus inbox | |

The input order changes what replays and the tour send on frames with both a button and the stick, so stored 30 FPS
regression references made before it may need refreshing where a charge starts with the stick held.

No class has a cheap detector for sweeps refusing tiny moves at edges (wall slide, step-up, lizard, Tub); these
came from reports and takes and will keep doing so until a geometry probe exists, which is the most expensive
tool on this list and not recommended before 1–5.

## Tokens per fix, short and long sessions (2026-12-22)

From the session logs: 26 sessions that produced 40 fixes, each fix credited to the session that wrote it (by commits
and first use of its switch; some September ones by hand). Cost is in millions of input-token equivalents: cache read
0.1, cache write 1.25, output 5. The main dispatch session (3645 steps, 116 in cost, 1 fix of its own) is left out.

| Session length | Sessions | Fixes | Raw tokens per fix | Cost per fix |
|---|---|---|---|---|
| up to 150 steps | 12 | 18 | 17M | 2.5 |
| 151-300 | 8 | 10 | 49M | 6.6 |
| over 300 | 6 | 12 | 82M | 10.3 |

- Sessions with two or more fixes cost 4.2 per fix, with one 8.2.
- In December alone 151-300 and over 300 steps cost the same (7.3 and 7.6); only one session was shorter (1.3, 2 fixes).
- A step costs 19k input equivalents at 100-200k of context, 37k at 300-400k and 58k above 400k, nearly all of it
  re-reading the conversation.
- Limits: hard bugs make sessions long, and December's sessions also carry A/B runs, regression entries and clips that
  September's did not, so the 4x is not all caused by length. The rise per step is.
- All Spyro sessions together cost 646; the fix sessions are 235 of it. The rest is tools, tours, docs and dispatch.

A hand-off rule was modelled on 2026-12-23 and **rejected**: at a finished fix with more than 200k of context, give the
unrelated remaining work to a new session with a note (goal, branch and commit, evidence and run ids, what is ruled out,
open items, next command, files to read). Each session's log was replayed step by step, in the cost unit above, with a
smaller context after each split, at split points picked by hand; without splits the model was within 6% of the real
cost. The new session reads 30k tokens again with a good note, or 75k (the median of what 40 sessions took in before
their first edit, which took them a median 22 steps and a cost of 0.5).

| Session | Steps | Cost without splits | Split at step | Saved at 30k / 75k |
|---|---|---|---|---|
| 2b412cc0, as it ran (context up to 776k) | 842 | 41.2 | 143, 348, 380, 628, 684 | 10.1 / 5.6 |
| 2b412cc0, had it compacted at 366k (modelled) | 842 | 28.1 | the same | 0.8 / -1.7 |
| 36141daf | 429 | 12.6 | 254, 366 | 0.7 / -0.6 |
| d8092a40 | 631 | 19.0 | 431, 549 | 0.0 / -1.2 |

Except for 2b412cc0 as it ran, break-even is at about 30k to 50k read again. Splitting on context size alone (200k or
250k, at the next commit or message) was worse: at 75k it lost 1.6 to 5.2 in all three sessions with compaction at 366k.
Automatic compaction, which most sessions now get at 366k, already gives most of the saving. This is a model: no session
was really split, and quality was not measured.

### Repeated 2026-12-23: no new data

**Unchanged: 2.5, 6.6 and 10.3 per fix, from the same 40 fixes in 26 sessions.** No commit has changed the fix mod since
2026-12-20, so the 20 session logs that are new since the first count wrote no fix, and none of the 26 fix sessions ran
on. The comparison cannot move until more fixes are written.

- Method: the first count's scripts, rerun over every Spyro log on this PC (107 sessions then, 127 now). `scan.js` sums
  each session's replies (helpers included, each reply once); `compare.js` holds the hand-made table of fixes per
  session and groups by number of replies ("steps"). Both are in `build/sessions/` of the `zealous-carson-1bff1e`
  worktree, which is not in git.
- Checks: the old data gives the old table exactly, and so does the rescan. All sessions now cost 679 (was 646).

## Cost by kind of fix (2026-12-23)

30 fixes, by how the code corrects the bug, cheapest first. Same cost unit as above, counting the whole job: finding,
measuring, fixing, testing and later rework. "Wide" gives a step to the last fix it named, "narrow" only counts steps that
name the fix. The true cost lies between or near them; the order is what matters, and it is nearly the same in both.

| # | Kind of fix | Fixes, with wide cost | Median, wide | Median, narrow |
|---|---|---|---|---|
| 1 | Play the player's movement in 30 FPS portions | stick release 2.8, walk lattice and start 3.8, braking 5.8, walk-off turn 13.3 | 4.8 | 1.9 |
| 2 | Turn a per-tick Blueprint step into a per-second one | rocks 1.8, rocket 2.6, lasers 5.5, sand blocks 5.9, barrels 9.1, dragon 9.3, balloon 13.7 | 5.9 | 1.8 |
| 3 | Catch or move an event that lasts one tick | druid 6.9, dust 10.0 | 8.5 | 2.6 |
| 4 | Get a blocked move past an edge or wall | wall slide 4.3, push blocks 7.0, step up 11.9, lava lizard 16.5 | 9.5 | 3.3 |
| 5 | Correct a native Spyro 3 timer or ramp | melee 3.5, held jump 5.4, Agent 9 gun 13.0, Sparx shot 13.5, Byrd 32.0 | 13.0 | 4.2 |
| 6 | Detect a bad state and repair it | NaN animation 12.1, quest walk 14.6, stuck camera 21.1 | 14.6 | 5.0 |
| 7 | Keep velocity that rounds away | Sheila 0.6, Buzz 8.8, glide 21.8, NPC walk 115.3 (several characters, then the general rule) | 15.3 | 4.3 |
| 8 | Rescale a particle asset | flame 69.3 | 69.3 | 15.2 |

- Kinds 1 and 2 swap places between the counts, as do 6 and 7: treat each pair as equal.
- Later fixes are cheap when they reuse an earlier one: balloon 13.7 then rocket 2.6,
  Buzz 8.8 then Sheila 0.6. The exception is NPC walk, which went class by class for three months before the general rule.
- Not ranked, because their logs are gone or the search has no name for them: jump height, charge slip, mouse steering, camera centering, first walking fix.
- Limits: steps are matched by words, so flame (also Spyro's attack), Byrd and balloon (also level names) read high, and
  a walk start sharing work with the lattice reads low (0.1 alone). September work before the oldest log (17th) is missing
  for dust, dragon, druid and flame. 28% of all cost names no fix in the wide count, 79% in the narrow one. Kinds 3 and 8 have one or two fixes.
  A kind's cost is also its bugs' difficulty: it says what to expect, not that another kind would have been cheaper.

## Cost per confirmed bug, by method (2026-12-24)

**The methods can't be ranked yet.** The one clear result: the world tour cost 35-85 and found no bug that got fixed.

Cost is in millions of weighted tokens, as above, and is the whole job (find, measure, fix, test, rework), grouped by the
"Found by" column. "Wide" and "narrow" are the two counts of "Cost by kind of fix".

| Found by | Bugs | Mean per bug, wide / narrow | Median per job, wide / narrow | Largest single job, wide |
|---|---|---|---|---|
| Report (R) | 17 | 13.3 / 3.8 | 9.3 / 2.8 | flame 69 |
| Character test room (CT) | 9 | 8.9 / 3.2 | 5.4 / 2.3 | Byrd 32 |
| Probe trace (P): glide start and distance, one job | 2 | 10.9 / 2.3 | (one job) | |
| Scanner (SS) | 2 | 2.2 / 0.7 | 2.2 / 0.7 | rocket 2.6 |
| Level replay (LR) | 1 | 13.3 / 6.9 | | walk-off turn |
| NPC walk, one general rule (R, R+LR, SP) | 5 | 23 / 6.7 | | one job, 115 |
| World tour (T) | 0 | all 35-85 wasted as a bug finder | | |
| User playing (U), stall predictor alone (SP) | - | not measurable | | |

Why this is not a fair comparison:

- "Found by" says who noticed the bug. The job cost mostly says how hard that bug was to fix (flame is 30% of R).
- Samples are 1 or 2 for every method but R and CT. CT's finds are mostly one easy class (native timers, walk start),
  so its lower median is not evidence that it is the cheaper way to find the same bug.
- Dead ends are missing: reports that did not reproduce and test room runs that matched 30 FPS are not charged to R or CT.
- The detectors' own building and running cost is separate, matched by tool name (wide / narrow): scanners 3.4 / 1.5,
  stall predictor 3.3 / 1.7, test room 4.5 / 1.9, level replay 40 / 8, world tour 85 / 35. Replay and probe also serve
  testing, and the tour also serves coverage and kill runs, so none of these is a pure finding cost.
- The user's playing and the players' reports cost no tokens to find, only their time.
- U's two (braking slide, jump height) and the other September fixes without logs are left out: 36 bugs are counted.

Method: the two scripts behind "Cost by kind of fix" (step matched to a fix by words; logs to 2026-12-22, and no fix
was written after 12-20), rerun, then grouped by found-by. Scripts and output are in `build/method-cost/` of the main
checkout (not in git). The rerun reproduces that section's per-fix costs.

To make it measurable: board jobs about a bug now record `found` in their job log, dead ends included
(`docs/phone-workflow.md`). Next time, group the job log by it: total `cost` of a method's jobs, those with result "matches
30 FPS" or "not solved" too, over its bugs with result "solved". Jobs from before 2026-12-24 have no `found`.

## How well the project skills work (2026-12-22)

**8 of 9 skill runs worked or mostly worked: 1 worked, 7 mostly worked, 1 failed.** Open: 2 fundamental fixes and
7 edge cases. This replaces the earlier strict count of 1 of 9, which marked a run down for any repeated step.

| Run | Outcome | Goal, and what went wrong on the way |
|---|---|---|
| `restart-game` 11-17 | worked | both restarts reached the level first time |
| `level-replay` 11-17, uncapped check | mostly worked | found the walk-off turn, since fixed; two bugs in the compare script gave false gaps first |
| `level-replay` 12-15, Spyro 3 hand takes | mostly worked | the takes were usable and are kept; the first ones broke the intro and lost story characters |
| `level-replay` 12-19, Icy Peak thief | **failed** | one take recorded, but no replay matched it far enough to compare 30 with 320 FPS |
| `npc-accel-check` 11-20 | mostly worked | caught a change that broke Tub, and confirmed the repair; the replay alone could not say why he stood still |
| `spyro-fps-bug-hunt` 11-20, five reports | mostly worked | three fixed, two not reproduced and reported as such |
| `spyro-fps-bug-hunt` 12-13, Cloud Temples | mostly worked | the reported glide was never reproduced; the user redirected it to the ramp stall, which it fixed |
| `spyro-fps-bug-hunt` 12-13, charge cluster | mostly worked | traced the findings to the tour's input order; 7 of 12 stops and the camera A/B were still queued at its report |
| `spyro-fps-bug-hunt` 12-13, Spyro 3 tour | mostly worked | coverage 101 to 309 entries, Hunter's slide fixed; first run cut short, most findings were the tour's own |

`enemy-animtest` has no runs.

### Corrections and repeated steps, by type

One row per cause; "covered" was checked in the files on local `main` at c759900, not tested in game.

| Type | Cause (run) | Needs | On `main` |
|---|---|---|---|
| Skill instructions | no stopping point for a report that scripts can't reproduce (Cloud Temples, five reports) | edge case | open |
| | recording resets the level, which breaks a new save's story (hand takes) | edge case | open in the skill; `Watch-HandTakes.ps1` turns it off |
| | race eggs already collected, so the thief was missing (thief) | edge case | partly: the divergence check stops the run |
| | a PS5 pad needs a launch through Steam (hand takes) | edge case | open |
| | Sheila's inputs are not recorded (hand takes) | edge case | open in the skill; `docs/pad-replay.md` does it |
| | a walk started by a story event (npc check) | edge case | open |
| | logging too much, no crash watcher, reached FPS not checked (Cloud Temples) | nothing more | covered in the bug-hunt skill |
| Script or tool | random choices are replayed a frame late (thief) | fundamental | open |
| | replays fall short of 320 FPS (thief) | fundamental | open |
| | queued arguments merged into one when sent from Bash (charge cluster) | edge case | open |
| | compare script: stale timestamps, jump height (uncapped check) | nothing more | covered |
| | the tour sent the stick before the button (charge cluster, tour) | nothing more | covered, with a property |
| | replay played on past a missing thief; `egg-reset` picked the wrong quest (thief) | nothing more | covered |
| | tour stop pattern; hand-take watcher start and log errors; crash watcher acting on a planned restart | nothing more | covered |
| Skill not followed | deployed into a running game, which crashed (Cloud Temples) | nothing | covered |
| | absolute coordinates; file read too early; two PowerShell names differing only in case | nothing (one-off) | the last has no check |
| Game or environment | game window took focus and mouse (Cloud Temples) | nothing more | covered by the coordinator's input guard |
| | opening movie blocked Spyro (five reports); travel crash after a game swap (charge cluster) | nothing more | covered by `settle` |
| | native hang on a level change (tour); a crash after a 320 run (thief); a crash in a level reset (five reports) | not known | the hang is documented; the crashes' causes were not confirmed |
| User changed direction | ramp instead of glide; hand session cancelled, resumed, then moved to Sheila | not a fault | |

### Changes needed

Fundamental:

1. **Feed random choices without the extra frame.** In the thief replay at 30 FPS the forced jump branch started one
   frame late (about 40 units), and Spyro hit the thief a second early. Any take that meets an enemy choosing at random
   can part the same way. `docs/probe.md` still describes it. File: `ue4ss/DevMods/SpyroFpsProbe/Scripts/lib/npcmoves.lua`.
2. **Get replays back to 320 FPS.** The thief runs reached 148–229 FPS with the character trace and 185–285 without;
   a later run in LS305 measured 164–168 and 204–219 (`docs/findings/frame-rate-ceiling.md`). The cause is not split
   up yet. The divergence check needs that trace for other characters. Files: `lib/npcmoves.lua`, `lib/divergence.lua`,
   `lib/actortrace.lua`; the `level-replay` skill should also name `mode replay actors=off`.

Edge cases:

1. `spyro-fps-bug-hunt`: when scripted tries at two caps don't show a player's report, stop and ask for a hand take.
2. `level-replay`: (now the default) on a new save or during a story scene, record with `REPLAY_RESET_BEFORE_RECORD` off, or use
   `tools/Watch-HandTakes.ps1`, which the skill doesn't mention.
3. `level-replay`: before a take or replay of an egg race or quest, reset its eggs (`egg-reset`).
4. `level-replay`: launch through Steam when the player uses a controller.
5. `level-replay`: its limits still say Spyro only; point to `docs/pad-replay.md` for other characters.
6. `npc-accel-check`: for a walk that a conversation or event starts, trigger the event directly and compare with the
   fix off (Tub's `MissionAlert`, `docs/probe.md`).
7. `tools/Request-GameTest.ps1` or `docs/gametest.md`: `powershell -File` turns an `-Arguments` list into one string;
   `-Command` keeps it a list (checked with a small script). Split it, or say so.

Also out of date, though it broke no run: `level-replay` step 4 says the game PC has no Python. The compare script ran
there on 11-17, and Python 3.14 answers today.

### Method and limits

- 126 session and subagent logs on this PC (2026-09-14 to 2026-12-22) were searched for Skill calls and typed slash
  commands; repeats from resumed or compacted sessions were counted once. All nine runs were Skill calls.
- **Worked**: reached the goal. **Mostly worked**: reached it with steps corrected or done again. **Failed**: goal not
  reached, wrong result, or approach dropped. Length and the number of repeats don't count. None was unclear.
- One reader followed each run to its closing report in a condensed timeline (messages, tool titles, errors), opening
  full tool output only where a cause was unclear. Small slips may be missing from the table.
- Closest calls: the thief run, where the recording itself worked and the user turned the session to the divergence
  check; and Cloud Temples, graded on the bug the user redirected it to. The hand-take run ends where the Spyro takes
  end; the controller replay built afterwards was a new tool.
- Nine runs are too few for a rate per skill, and several used versions of the skills that have since changed.
- 12 more sessions opened a `SKILL.md` without calling the skill and are not counted. Cloud sessions and deleted logs
  would not show up.

## Missed uses of the project skills (2026-12-22)

**19 of 37 matching tasks ran without the skill's text: the skill was neither loaded nor its file read.** Another 9
read `SKILL.md` as a plain file, so 28 of 37 never called the Skill tool. Missed most: `spyro-fps-bug-hunt`, 12 of 17.

| Skill | Matching tasks | Loaded | File read by hand | Missed |
|---|---|---|---|---|
| `spyro-fps-bug-hunt` | 17 | 4 | 1 | **12** |
| `restart-game` | 8 | 1 | 3 | 4 |
| `level-replay` | 10 | 3 | 4 | 3 |
| `npc-accel-check` | 2 | 1 | 1 | 0 |
| `enemy-animtest` | 0 | 0 | 0 | 0 |

### The misses

| Task (session) | Skill | Why it matches |
|---|---|---|
| Stone Hill rams, 11-19 (`372db9c6`) | bug-hunt | user: "accelerating more slowly at high fps", then "fix the rams" |
| General NPC stall fix, 12-13 (`8092a40d`) | bug-hunt | turns a measured difference into a fix; the brief names the skill |
| Walk-off turn, 12-13 (`334da40a`) | bug-hunt, level-replay | same, with a scripted take at 30, 144 and 320; the brief names both skills |
| Dino Mines rocks and rocket camera, 12-13 (`ff1d235f`) | bug-hunt | fix two confirmed framerate bugs |
| Scorch's sliding boxes, 12-14 (`5cb792e7`) | bug-hunt | is it the framerate or the design (it was the design) |
| Sheila, Byrd, Bentley, Agent 9, Sparx, 12-14 (5 sessions) | bug-hunt | compare at 30 and 320, fix what differs; all five wrote a fix |
| Nexus report, 12-18 (`95abb43`) | bug-hunt, restart-game | user: "Verify the bugs in that report and start the fixes" |
| Bentley's push blocks, 12-19 (`24c23cc`) | bug-hunt | fix for a reproduced player report |
| Scorch hand take, 12-14 (`24c23cc`) | level-replay | user: "while I record the replay" |
| Cloud Temples ramp, 12-13 (`d34b9b3`) | level-replay | user: "use the latest replay"; bug-hunt was loaded |
| Fodder and replay work, 11-17 (`372db9c6`) | restart-game | restarted the game about 30 times to load Lua changes |
| Why uncapped stops at 220 FPS, 11-19 (`4206643a`) | restart-game | restarted 6 times to load changes |
| Spyro 3 hand takes, 12-15 (`24c23cc`) | restart-game | started the game into Spyro 3 for the user |

### Does the description explain it?

Mostly not, for `spyro-fps-bug-hunt`:

- Seven of its 12 misses are covered by its own words: a reported difference, a check whether something is real, or a
  measured difference to fix. The five character tests are a partial gap: they start as "measure this character at 30
  and 320", and the description then only spoke of a bug that is reported or suspected.
- Naming the skill did not settle it either. Four briefs told a session to use two skills each; of those 8
  instructions 2 were loaded, 2 were read by hand and 4 were ignored (one of the 4, `level-replay` in the charge
  session, is not in the table above because the work used tour stops, not takes).
- Nine of the 12 were child sessions working from a long brief. The seven whose brief did not name the skill all missed it.
- Likely but not proven: the briefs and `CLAUDE.md` already carry the fix recipe, so the session had steps to follow
  without the skill. The logs show those sessions going to `CLAUDE.md`, the findings docs and the fix modules first.

For `restart-game` the sessions ran `tools/Restart-Game.ps1` directly. Its description fits, but the script covers the need.

### Method and limits

- Sample: the 56 sessions on this PC from 2026-11-17 to 2026-12-22 whose log shows the project skills being offered
  (10 are the daily Nexus check), and 15 subagents. Earlier logs do not record what was offered. The session doing
  this count is left out. `npc-accel-check` exists from 11-19.
- Every user message and brief was read against the five descriptions, whose wording has not changed since each skill
  was added. A match needs the task itself to be what the description names; one task counts once per skill.
- Loaded: a Skill call, or one earlier in the same session. By hand: `SKILL.md` opened for the task, whole or in large
  part. Searching or editing the file does not count. The dispatch session had opened the bug-hunt file on 12-15 to
  turn rules into tests; its push block task on 12-19 is still a miss.
- Left out as unclear: building replay, tour and coverage tools, framerate ceiling work, the origin experiment, the
  Nexus triage runs, and restarts done by the test coordinator, which `CLAUDE.md` tells sessions to leave to it.
- One reader judged the matches, so the borderline ones could move the total by several either way. The order holds:
  without the five character tests, bug-hunt still has the most misses (7).
- A miss is not a failure: 10 of the 12 bug-hunt misses still produced a fix. The next section has what they lost.

## What the bug-hunt misses cost (2026-12-22)

**About 55 of roughly 620 active minutes (9%) in the 12 tasks went on noise, about 50 of them in one session, and
another 50 or so (8%) on runs that measured nothing.** No wrong fix was found. Five of the 12 skipped a check the skill
asks for. Ten produced a fix; Scorch needed none, and the Nexus session confirmed the push block bug.

| Lost on | Active time | What |
|---|---|---|
| Noise, NPC stall fix (`8092a40d`) | ~50 min | diving ducks that wander at random; two deaths at 30 FPS that were chance |
| Noise, walk-off turn (`334da40a`) | ~5 min | one wrong turn in an exact 180-degree reversal |
| Void runs, Sheila, Byrd, Bentley, Agent 9, Sparx | ~40 min | probe input that Spyro 3 characters ignore, falls, lost control, harness bugs |
| Void runs, walk-off turn | ~11 min | a script bug, then a take that never moved Spyro and still ended in PASS |

Not counted as noise: 25 minutes making replays repeat the ducks' random choices (now a tool), and 27 on the Professor
report that did not reproduce. The void stretches lasted 1 to 8 hours by the clock per character, mostly queueing.

Checks skipped, all in the skill since 2026-11-15:

- **Two fast caps must agree:** rams, NPC stall, rocks and rocket, Scorch and Sparx relied on one high cap. The rocks
  were 10x too fast, so it mattered little there.
- **Repeat it:** Scorch's "matches 30 FPS" rests on one run per angle and cap; one pair differed by 0.17 s, put down to
  a different start and not rerun. The weakest conclusion of the 12.
- **Claimed too early:** the NPC session's "ready" and the walk-off session's "coin flip" were withdrawn when
  challenged, then settled with repeats.

Would the skill have helped? With the noise, possibly. With the void runs mostly not: its real-keys advice dates from
2026-12-19, after them. Neither was tested.

Changed as a result: the skill now covers finding and judging a bug and points to `CLAUDE.md` for the fix and
write-up; its description names measuring a character or level; `CLAUDE.md` says to load it, to repeat runs and to
check a second fast cap.

Method: condensed logs (messages and game commands) of the 12 tasks, read by one reader, so small detours may be
missing. Active time counts gaps under 5 minutes between log entries, which leaves out queue waits. The lost stretches
are upper bounds, since other work ran in them.

## Do the model picks fit? (2026-12-23)

**Too early to judge: 15 finished board jobs, under the 20 needed. No change recommended.**

| Kind of job | Model | Jobs | Solved, not sent back | Median price |
|---|---|---|---|---|
| a: run a script and report | Sonnet | 4 | 4 of 4 | 0.085 |
| b: follow a written method or draft | Sonnet | 8 | 5 of 8 | 0.14 |
| c: find causes or change code | Opus | 3 | 2 of 3 | 0.34 |

- Method: every document in the board database's `joblog`. The kind is the board's own default pick for the job id (`pickOf` in the page), not stored in the log. Price is in millions of Opus input tokens (`tools/Get-JobCost.ps1`).
- The rows that were not solved were all "partly"; none was sent back (`back` 0 on all 15). One (`lost-fleet`, b) logged 3 failed tries.
- Limits: each kind ran on one model only, so the log cannot yet say whether another model would do as well or cheaper, even past 20 jobs. That needs the same kind of job on two models. The jobs span about a day, several are follow-ups of one another, and a price is read before the job's last steps.

## Fixes that lasted (2026-12-25)

**20 of 25 shipped fixes needed no correction in their first 14 days; 5 did.** Read it as at most 20: a reopening nobody
looked for does not show. 17 fixes first shipped in 1.7.0 (2026-12-19) are younger than 14 days and left out.

| First shipped | Fixes | Corrected within 14 days |
|---|---|---|
| 1.0.0, 09-13 | sliding, jump height | sliding: stuck from standstill (757f408, 09-16), scripted walks undone (c70718b, 09-17) |
| 1.1.0, 09-14 | speeding up, charge turn, mouse steering, charge camera, charge dust, druids | speeding up (same `walking.lua` standstill gap, 09-16); druids: lookup hitches (d44fedf, 09-15) |
| 1.2.0, ~09-15 (no tag) | fire dragons | the same hitches (09-15) |
| 1.3.0, 09-16 | camera lock, flame breath | flame: hiding the emitter replaced by scaling it (75695dd, 09-17) |
| 1.4.0, 09-17 | freed dragon walk-in | none |
| 1.5.0, 09-18 | glide distance, glide start, walls, balloon camera, Buzz, Sheila | none |
| 1.6.0, 11-19 | lizard, Tub, rams, Gulp, barrels, lasers, NaN animation | none |

- 1.0.0-1.5.0: 5 of 18 corrected. 1.6.0: 0 of 7, but no commit touched the repository from 11-20 to 12-11, so nobody
  was working on them in that window.
- Corrections seen later than 14 days, not counted: camera centering compounding (470d3e6, 12-16), the quest walk retry
  (682cca3, 12-14), the NaN animation fix switching itself off after a reload (3b5d26e, 12-16), the stuck camera reported
  again (10-10, held up in an A/B).
- Nothing was reopened by a player report: neither bug report on an old-enough version (10-03, 1.5.0; 12-12, up to
  1.6.0) is about a shipped fix coming back. The inbox only starts 12-13; earlier relayed reports show only through
  commits and findings docs.

Method: a fix is a player-facing README entry (the mod's switch), shipped on the date of the first release tag that
lists it (1.2.0 from `frame-spikes.md`). Corrected means a later commit repaired its module's behaviour or speed, or
replaced its approach, within 14 days of that date, or its findings doc or `docs/reports/inbox.md` reopened the bug.
Allocation-only cleanups, renames, new fixes for other bugs (the wall stall, 5 days after `walking.lua`) and new features
do not count. Sources: `git log` of `ue4ss/Mods`, the README diffs between tags, `docs/findings/`, the inbox. Judged by
one reader.
