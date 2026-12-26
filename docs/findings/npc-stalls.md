# NPC and enemy stalls from rest (all characters)

Question (2026-09-19): do other characters have the rounding bug that stopped Spyro (`sliding-walking.md`), Buzz (`buzz-charge-run.md`) and Sheila (`sheila-buzz-walk.md`) from moving?

## Mechanism and threshold

- Every level streams onto the 300,000 grid (`docs/probe.md`), so at least one horizontal axis of every level is on the 1/32 position grid. Z and an axis at 0 have fine spacing.
- In Walking, NavWalking, Flying and Swimming, UE 4.19 resets `Velocity = displacement / dt` after the move, unless anim root motion drives it. A character that builds speed from rest through acceleration moves `MaxAcceleration·dt²·|heading component|` on its first frame. When that's under half a step (1/64) on both axes, the move rounds to 0 and velocity resets to 0 every frame. After a hitch it moves one step per frame and locks near (1/32)/dt (Buzz crawled at ~16/s), because each frame's gain a·dt² still rounds away.
- It stalls from rest above **fps ≈ √(64·a) with an axis-aligned heading and ≈ √(45·a) on a diagonal**:

| MaxAcceleration | stalls above |
|---|---|
| 25 | 34–40 FPS |
| 100 | 67–80 |
| 400–512 | 134–181 |
| 650–800 | 171–226 |
| 1000–1200 | 212–277 |
| 2048 (default) | 304–362 |
| 3000–5000 | 367–566 |

- Exempt: velocity set directly (`bRequestedMoveUseAcceleration` false, only `BP_CES1062_HauntedTinSoldier`), anim root motion, car movement once Buzz's fix covers it, and the velocity reset itself in Phasmid custom movement (mode 6, the thieves' flee and the waypoint traversal), which keeps its speed instead — but a mode-6 character can still be blocked completely by a step or wall, see `skelos-badlands.md` (2026-10-06).

## Static survey (2026-09-19)

Every asset that references a `CharacterMovementComponent` was dumped with AssetDump (1,367 files, 1,141 Blueprint classes), and each class was resolved through its parent chain. For each class the survey takes the movement component overrides and the `FalconEnemyStateComponent` states' `EFalconMovementMode`. Result: `build/npc_movement_survey.csv`, gitignored. Regenerate it by dumping and resolving again (the script was a one-off).

- 735 classes derive from `PhasmidCharacter` (NPCs and enemies). 594 have at least one state that moves them (TraverseWaypointsOnce 398, SeekPlayer 154, TraverseWaypointsLooped 112, Wander 78, FleeFromPlayer 52, ReturnToOrigin(WithoutFacing) 70, ReverseTraverseWaypoints(Looped) 22). The rest only FacePlayer/None.
- Of the 594, 550 keep the default MaxAcceleration 2048: from rest they stall only above ~300–360 FPS, which is the uncapped range. Land modes: NavWalking 265, unset (native default) 241, Flying 57, Walking 24.
- 1 of 556 anim Blueprints sets `RootMotionFromEverything` and 1 `IgnoreRootMotion`; the rest use the default `RootMotionFromMontagesOnly`. So locomotion is physics-driven, and only montages (attacks, special moves) carry root motion.
- Low MaxAcceleration, stalling at lower framerates if they accelerate from rest:
  - 25: `BP_LS207_Fish_C` (Aquaria Towers, Wander).
  - 100: `BP_CFS3339_DivingDuck(_Swimmer)_C` (Flee, Wander, waypoints).
  - 400: `BP_CES3023_Octopus_C`, `BP_CES3024_SwimmingRhynoc(_Tube)_C` (Flying, waypoints).
  - 500: `BP_CBS2002_Gulp_C` (boss, Walking, SeekPlayer), `CNS2133B_MrBones_C`.
  - 512: `BP_CES1015_Ram_C`, `BP_CES2047_YoungEarthshaper_C`, `BP_CES2019_WaterWorker_B_C`.
  - 650: Hunter NPCs `BP_CNS3706_Hunter*`, `BP_CNS3707_HunterSkater*` (waypoints).
  - 680: Coward Rhynocs, Rhynoc Spearmen, Hockey Rhynoc.
  - 780–900: `BP_CES3035_CatHockeyRhynoc_C`, `BP_CBS1000_Toasty_C` (boss, 800), `BP_CES3062_CatWitch_C`.
  - 1000–1200: Goon, Flying Gecko, Mosquito, sheep fodder (1200, Flee/Wander).
  - `BP_207Seahorse_C` has 0.
- Unknown from assets: how the native Falcon state modes move a character. Sheila's SeekPlayer requests a velocity through `RequestedVelocity`, accelerating at MaxAcceleration, so it's affected. TraverseWaypoints (Phasmid spline movement, `DefaultSplineTraversalMode`), Wander, Flee and ReturnToOrigin haven't been observed at high FPS. The thief was measured at 144 FPS only, where 2048 is safe.

**Regenerable since 2026-12-12:** `tools/Predict-Stalls.ps1` rebuilds this survey with each class's levels
and placements, and ranks the classes by the framerate at which their first step from rest rounds away.
Method, validation and the ranked list: `stall-prediction.md`.

## Runtime check (probe `trackers/stalls.lua`, `tools/tour.lua`, removed 2026-09-22)

- The tracker watches every `PhasmidCharacter` except the player's pawn. A stretch runs while it wants to move, meaning nonzero input acceleration or a nonzero `RequestedVelocity` that changed since the last frame, in Walking/NavWalking/Swimming/Flying/Custom. For each stretch it writes framerate, first move, t50 against the mode's max speed, still frames and MaxAcceleration to `stalls_<stamp>.csv`. It logs `stall` lines for stretches that didn't move for 0.05 s (and 5 frames), or that reached 50% of max speed later than 2× what their acceleration allows plus 0.1 s. It logs `stallsummary` per class on each level change.
- **T** tours every level (LS101…LS337) uncapped, 25 s each, starting at the current one. It skips the flight levels and speedways (105, 111, 117, 123, 129, 209, 220, 221, 228, 307, 316, 325, 334): Spyro never walks there, and a crash stops on a Retry/Quit screen. Spyro stands at the level start, so this catches patrols and wanderers. Seek/Flee characters need normal play near them, uncapped, with the same tracker running.
- Custom mode (6, Phasmid spline and flee traversal) counts as wanting to move for its whole duration, since it may not use `Acceleration`/`RequestedVelocity`. A mode-6 stretch flagged "stalled" could be a real stall or just an idle custom mode, so check those by hand.

- **U** (`tools/spawntest.lua`) spawns each of the 185 chase/flee types (`tools/spawnlist.lua`, generated from the survey, bosses last) 450 in front of Spyro, one at a time, uncapped. It watches each for 8 s and logs a `spawntest` verdict per type: stalled / moved / idle / failed. The verdict comes from per-state time spent wanting to move and time standing still meanwhile. Rows go to `spawntest_<stamp>.csv`. Progress is kept in `spawntest_progress.txt`, and a type that crashed the game is skipped on the next run. Before each spawn, the spawn test puts Spyro back where the run started, facing the same way (knockback and respawns move him). `BP_CES3361_HoverCannonRhynoc_C` crashed on spawn with an access violation (14:34), a different failure from the class-load aborts. During the spawn test and the tour, `lib/invuln.lua` tops Sparx up to full every 2 s (the game's `GE_BasicHeal`, once per missing point of `HealthCurrent` vs `HealthMax`). He still takes hits and knockback. Dropped approaches: `GE_Invincibility` (`DamageSystem.CannotTakeDamage`) didn't stop hits or knockback, because the `GA_Spyro_Damage_*` knockbacks are triggered straight by gameplay events and `DamageLibrary` `MakeInvulnerable(Force)` strips every effect that grants the tag. A "ghost" Spyro (collision off, held in Flying) slowly rose through the air. Loading a variant class aborted with "Could not find SuperStruct ..." (types 101 and 107, later 111), each right after the previous type sharing its parent was destroyed. A forced garbage collection after each removal didn't help (type 111, `LaserRhynoc_Gallery`, crashed the same way right after `LaserRhynoc`). Keeping only the previous type alive stopped the obvious cases, but type 160 (`BP_LS328_MoneybagsRevenge_C`, a subclass of the Spyro 3 Blue Thief tested earlier) crashed the same way. Every crashing type subclasses an enemy Blueprint that was spawned and destroyed earlier in the session. The test now keeps every tested type alive (hidden, frozen with time dilation 0, no collision) until the run ends. The Spyro 3 skate-race crab `BP_CES3056_GiantCrab_SkateRace_Blue_C` aborted the engine on spawn (13:56), so it and `_SkateRace_C` are skipped. Out of their home level these types have no waypoints or level triggers, so "idle" only means the triggers didn't fire, not that the type is fine.

## Spawn test results (2026-09-19 13:42–14:54, Stone Hill LS102, uncapped 240–370 FPS)

Combined per type in `build/spawntest_results.csv` (newest result per type, from `spawntest_*.csv` in the probe folder; the first 450-distance run is left out). 178 of 185 types have a result. 7 crashed and were skipped: 94, 95, 101, 107, 111, 129, 160. Verdicts: 58 moved, 116 idle (never asked to move out of their home level, so inconclusive), 1 moved without a request, 3 stalled.

**Caveat: LS102 sits at (0, −300000), so X has fine position steps.** A move from rest with any X component isn't rounded away, and only the Y part is on the 1/32 grid. Most levels sit at (±300000, ±300000). This run understates the stalls: re-run it in one of those (the start line now logs Spyro's position).

| Type | MaxAcceleration | FPS | Stall |
|---|---|---|---|
| `BP_CES2019_WaterWorker_B_C` (Spyro 2) | 512 | 280, 340 | Both runs. NoWater_Patrol: first move after 3.54 s, still 3.52 of 5.77 s wanting to move. Recovery: first move 1.25 s. |
| `BP_CES3016_RhynocSpearmen_C` (Spyro 3) | 680 | 342 | ChargeTarget: first move after 2.34 s, still 2.31 of 3.76 s. |
| `BP_CES1015_Ram_C` (Spyro 1) | 512 | 228 | First run only (450 away): Charge still 0.94 of 4.74 s, Attack 0.61 of 0.79 s. Moved normally at 351 FPS in the later run, since the rounding depends on heading and position. |
| `BP_CES3056_GiantCrab_C` (Spyro 3) | 2048 | 340 | PatrolWander still for its whole 0.42 s, then attacked. Too short to call. |

- The default-acceleration chasers and chargers that moved (Army Gnorc, Metalback Spider, Demon Dog, Yak, Horned Rabbit, Crab, ...) started within 3–10 ms at 300–370 FPS. With a fine X axis that's expected, so it doesn't clear them for other levels.
- Low-acceleration types that never triggered here: Diving Ducks (100), Gulp (500), Young Earthshaper (512), Hockey and Cat Hockey Rhynoc (680, 780), Toasty (800), the Spyro 1 and 3 sheep (1200). Most bosses were idle too. Only Fire Worm and Buzz (LS326) moved.
- Crashes on spawn: the skate-race crab and the Hover Cannon Rhynoc (access violation) depend on their level setup. The Ninja Rhynoc Backflip Wall, Shooting Ninja Rhynoc Spawned, Laser Rhynoc Gallery and Moneybags Revenge classes aborted the loader (see the spawn test notes above).

## Spawn test on a coarse level (2026-09-19 15:20–16:03, Spyro at (−298858, −297981), both axes on the 1/32 grid)

Three sessions (`spawntest_20260919_152017/154736/155918.csv`, combined in `build/spawntest_results_coarse.csv`). Bosses, egg thieves, crashers and never-moving types were skipped. 84 types were measured at 260 FPS or more: 47 moved, 30 idle, 1 moved without a request, 6 flagged.

| Type | MaxAcceleration | FPS | Flag |
|---|---|---|---|
| `BP_CES1015_Ram_C` | 512 | 301–302 | Charge: first move after 1.97 s (still 1.98 of 5.49 s wanting to move; under the half-still rule, so not flagged for it). Attack: still 0.61 of 0.81 s. **Rounding stall.** |
| `BP_CES2019_WaterWorker_B_C` | 512 | 266 | NoWater_Recovery: still 1.36 of 2.37 s. Stalled in every run. **Rounding stall.** |
| `BP_Cowlek_C` | 2048 | 299 | Flee: still 5.30 of 7.98 s, 130 units, max speed 61. **Not the bug:** at 30 FPS it was also still about half the time (2.67 of 5.60 s, 152 units, same max speed 55), so its flee is stop-start by design. It covered 27 units per second of wanting to move at 30 FPS against 16 at 299, which is too small a difference to call. |
| `BP_CES3056_GiantCrab(_Blue/_Scorch)_C` | 2048 | 306–317 | TurnAway/return: about 2 s wanting to move, almost no movement. **Not the bug:** all three were identical in a 30 FPS control run (still 2.00 of 2.00 s), so it is crab behaviour out of its level. |

- Rhynoc Spearmen (680) moved normally here, although it stalled for 2.3 s in the Stone Hill run. Low-acceleration stalls depend on heading and position, so one clean run doesn't clear a type.
**30 FPS control run (2026-09-19 20:26, `fps=30 only=Cowlek,GiantCrab`)**: the trigger file now takes `fps=<cap>` and `only=<name,name>`, which ignore the skip rules and the progress file. It cleared the crabs and the Cowlek, so no default-acceleration type is confirmed yet.

- The default-acceleration types that moved at ~300 FPS started within a few ms. They're near their threshold (~304–362 FPS), so they may still stall at higher framerates or other headings.

## 30 FPS controls (2026-09-19 20:26–20:28, same spot)

Each flagged type re-run with `fps=30 only=...`. Distance per second of wanting to move is the clearest measure.

| Type | Accel | 30 FPS | high FPS | Verdict |
|---|---|---|---|---|
| `BP_CES1015_Ram_C` | 512 | charge starts in 0.033 s, still 0.03 of 1.07 s, 148 units/s | 301 FPS: starts after 1.97 s, still 1.98 of 5.49 s, 32 units/s; attack still 0.61 of 0.81 s | **rounding stall** |
| `BP_CES2019_WaterWorker_B_C` | 512 | still 0.07 of 2.30 s (3%), 83 units/s | 266 FPS: still 1.36 of 2.37 s (57%), 33 units/s | **rounding stall** |
| `BP_CES3016_RhynocSpearmen_C` | 680 | charge starts in 0.033 s, still 0.04 of 0.70 s, 209 units/s | 342 FPS (Stone Hill): starts after 2.34 s, still 2.31 of 3.76 s, 39 units/s | **rounding stall** |
| `BP_CES3056_GiantCrab(_Blue/_Scorch)_C` | 2048 | still 2.00 of 2.00 s | 306–317 FPS: the same | not the bug |
| `BP_Cowlek_C` | 2048 | still 2.67 of 5.60 s, 27 units/s | 299 FPS: still 5.30 of 7.98 s, 16 units/s | not the bug (stop-start flee) |

Status: static survey done. Three enemy types confirmed by 30 FPS controls (Ram, Water Worker, Rhynoc Spearmen: all low-acceleration walkers, 512–680), none fixed. No default-acceleration (2048) type confirmed yet; they were tested at ~300 FPS, just above their ~304–362 FPS threshold. Untested: the low-acceleration types that never triggered outside their level (Gulp 500, Young Earthshaper 512, Hockey Rhynocs 680/780, Toasty 800, sheep 1200, Diving Ducks 100, `BP_LS207_Fish_C` 25), patrols (the tour), and Spyro 2/3 characters in their own levels.

## Planned fix: one module for every NPC's walking

Three unrelated enemy types are confirmed and more are untested, so a per-character hook (as `fixes/sheila.lua` and `fixes/buzz.lua` do) doesn't scale: 594 classes have moving states. Plan a single `fixes/npcwalking.lua` (`FIX_NPC_WALKING`) in `levelFixes` (it needs no pawn), reusing the movement model the walking fix already has.

**What it does per tracked character**, once `util.aboveReferenceFps(dt)`:

1. Gate on movement mode Walking or NavWalking, no anim root motion, and `bEnableCarMovement` false (Buzz's fix owns car movement).
2. Predict the unrounded velocity with `lib/movement.lua`: `calcRequestedWalkingVelocity` while the AI's move is live (`RequestedVelocity` nonzero and changed since last frame, as `fixes/sheila.lua` decides it), otherwise input acceleration or braking.
3. Write it back only when the engine's velocity differs from the prediction by rounding alone (per axis within `quantizationTolerance`), so collisions and scripted moves are followed instead.

**Finding the characters without polling:** `NotifyOnNewObject("/Script/Phasmid.PhasmidCharacter")` for spawns, plus a `FindAllOf` on load and on pawn change with the usual `lookup` budget. Keep a table keyed by address with the movement component cached (`engine.characterMovement` style), dropped when the actor goes invalid.

**Cost is the main risk.** `docs/ue4ss.md` puts a struct read at ~330 B and the whole mod at 2.14 KB/frame idle. A level can hold dozens of characters, and the naive version reads `MovementMode`, `Velocity`, `RequestedVelocity` and `Acceleration` from each one every frame (~1.3 KB per character per frame), which would dwarf the current budget. So:

- Only track characters within `NPC_RADIUS` (start at 3000) of the player, refreshed every 0.25 s from one location read per character; a character outside it costs one read per refresh.
- A character that is idle (no request, no acceleration, zero velocity) is checked every Nth frame instead of every frame; a stall lasts many frames, so a few frames of delay costs nothing.
- Profile with `PROFILE` plus `GC_PROFILE` before and after, in a busy level (Town Square, Midday Gardens), and compare against the 2.14 KB/frame idle baseline.

**Verification:** re-run the probe spawn test on the three confirmed types at 30 FPS and uncapped (`fps=30 only=CES1015_Ram,CES2019_WaterWorker,CES3016_RhynocSpearmen`), and check that distance per second of wanting to move matches the 30 FPS numbers in the table above (148 / 83 / 209 units) within about 10%. Then the tour for patrols, and a pass through a Spyro 2 water level for the Water Worker in its own level.

**Open questions:** whether the AI's requested moves in Custom movement mode (the thieves' flee, waypoint traversal) need the same treatment (the tour should say); and whether writing velocity on characters whose Blueprints move them directly (`K2_SetActorLocation`, montage root motion) can be told apart by the root-motion and tolerance checks alone.

## Zephyr's Sergeant Tub never leaves the cannon (measured and fixed 2026-11-18, `FIX_NPC_WALK`, `fixes/npcwalk.lua`)

The first stall of a walking NPC confirmed in a real level. In Zephyr (LS213), when Tub's first
conversation ends, `BP_LS213_TubController` sends him into his `Move` state (`PhasmidPatrolPath_1`), which
walks him off the turret so the next conversations happen by it. His AI requests the move directly
(`RequestedVelocity`, `bRequestedMoveUseAcceleration`), in Walking mode, with `MaxAcceleration` 2048 and
`MaxWalkSpeed` 100. The level sits on the 300,000 grid on both axes. His move was started with the
controller's `MissionAlert`, which is what the end of the conversation sends.

- **30 FPS:** 100 units/s from the first half second, about 300 units in 3 s, then Idle at the bottom
  (−3665, 1480, z 738).
- **220–300 FPS, unfixed (2 runs):** 0–8 units/s, about 10 units in 4 s, then the `Move` state gives up,
  and he is Idle on the turret for good.
- **Frame-by-frame record at 320 FPS:** after one 4.4-unit move he sat at exactly x = −3371.156 for
  720 frames, with his AI requesting the move every frame and his velocity flicking between 0 and the
  (1/32)/dt lock of about 7. The front of his 34-unit capsule was at the edge of the turret's top: every
  0.03-unit move was blocked, which rounding the velocity alone cannot fix. The first version of the fix
  (velocity only) left him there, with 669 of 1250 frames not a rounding difference.
- **The fix does two things, per actor, from the mod's tick:**
  - It keeps the unrounded velocity, with Sheila's model (`fixes/sheila.lua`).
  - It gives a blocked walker its time in 30 FPS portions, the lava lizard's trick
    (`fixes/lizard.lua`). `CustomTimeDilation` gives one tick in every 1/30 s a whole 30 FPS frame of
    time, until two portions in a row move it. Two details were needed beyond the lizard's version:
    - **The trigger is slow progress, not zero displacement.** The portions start once the AI has been
      asking for 0.1 s and the walker covers under a quarter of the asked speed for 3 frames in a row.
      In some runs Tub didn't stand still at the edge: he crept sideways one 1/32 step a frame
      (`vy` ≈ −9) until his `Move` state timed out, which a zero-displacement test never caught.
    - **Each portion starts at the asked walking speed,** in the direction of the AI's last request.
      From a standstill a portion covers only 2.3 units (2048 × (1/30)²). In one run all 211 portions
      started from 0 and none got past the edge in 7 s. At 30 FPS he arrives there already walking
      (3.3 units a frame).
- Characters are found through `NotifyOnNewObject(PhasmidCharacter)` and kept when their class is in
  `fix.WALKERS`. Only Tub is listed so far; add a class once its stall is measured.
- **Fixed, 6 runs at 220–310 FPS from a fresh reset:** every run walked off and stopped at
  (−3661 to −3662, 1482, z 738), against 30 FPS's (−3665, 1480).
  - At 3 s he was at x −3591 to −3615, against −3619 at 30 FPS.
  - The edge held him for 0.04–0.31 s (2–10 portions).
  - Earlier versions of the fix, without those two details, left him on the cannon or held him up to
    3.2 s, and once took him up to z 792 on the way, which 30 FPS never does.
- An unexplained crash happened once: an access violation in UE4SS reading a property of a freed
  object, right after a probe level reset at 320 FPS. Seven resets after it did not crash.

## Stone Hill rams accelerate slowly from rest at high FPS (measured and fixed 2026-11-19, `fixes/npcwalk.lua`)

Reported by the user ("the rams accelerate more slowly at high fps") and measured with the replay's
character traces (`tools/Compare-ReplayActors.ps1`, `docs/probe.md`). `BP_CES1015_Ram_C` (8 in LS102) has
`MaxAcceleration` 512 and `MaxWalkSpeed` 180 in NavWalking, the lowest acceleration in the level (sheep
1200, shepherds and the thief 2048, Spyro 1000), which is the low-acceleration group this doc is about.

Take `LS102_20261116_233040`, 30 FPS run against an uncapped (~254 FPS) run. `BP_CES1015_Ram_681` makes
one clean move from a standstill in both (at 1.53 / 1.55 s); speed after the start of the move:

| after | 30 FPS | ~254 FPS |
|---|---|---|
| 0.05 s | 50.6 | 15.3 |
| 0.10 s | 67.6 | 19.7 |
| 0.20 s | 118.5 | 80.3 |
| 0.30 s | 169.1 | 133.1 |
| 0.40 s | 180.1 | 156.9 |
| 0.50 s | 180.0 | 182.9 |

At 30 FPS it reaches 180 in ~0.35 s, which is what 512 units/s² allows; uncapped it has a third of
that speed for the first 0.1 s and reaches 180 at ~0.5 s, covering 47.9 units in the first 0.5 s
against 54.8. Both then leap (Falling, ~457 units/s) at the same moment. One move only: the other rams
stood still in this take, or moved after Spyro's own run had drifted (the walk-off turn snap,
`sliding-walking.md`). A take that keeps the rams walking will give more moves.

**Fixed:** `BP_CES1015_Ram_C` added to `fixes/npcwalk.lua`'s `WALKERS`. The rams move like Tub: requested
moves with `bRequestedMoveUseAcceleration`, so the fix's velocity model (the walking fix's, keeping the
unrounded velocity while the engine's differs only by rounding) covers them; the 30 FPS portions never
started (no edge). It wrote 271 of 272 walking frames of the move. `BP_CES1015_Ram_681` in every run of
the same take, against one 30 FPS reference (`tools\Compare-ReplayActors.ps1 -Class Ram`; t90 is the time
from rest to 90% of the move's top speed, cut at the leap):

| run | t90 | distance in the first 0.5 s |
|---|---|---|
| 30 FPS (3 runs) | 0.33 s | 60.8, 54.8, 54.8 |
| ~60 FPS, unfixed | 0.32 s | 61.6 |
| ~246-254 FPS, unfixed (2 runs) | 0.44 / 0.46 s | 47.9 / 45.8 |
| ~251-252 FPS, fixed (2 runs) | 0.32 / 0.32 s | 58.4 / 58.2 |

The distance column moves by about one 30 FPS frame of walking between 30 FPS runs whose ram paths agree
to 0.2 units (where a move starts is only known to the frame), so t90 is the measure. Still one ram and one
move; the ram's later position gap (~130 units from 2.7 s) is Spyro's own uncapped drift, which the rams
react to.

## Gulp never charges (Spyro 2 boss, measured and fixed 2026-11-19, `fixes/npcwalk.lua`)

Reported as "Gulp fails to charge". `BP_CBS2002_Gulp_C`: `MaxAcceleration` 500, `MaxWalkSpeed` 530 (his own
Blueprint ramps it toward ~800 during a charge), Walking, requested moves (`RequestedVelocity` aimed to reach
the next point in one frame, ~125,000 units/s). Gulp's Overlook (LS219) is on the 300,000 grid on both axes,
and √(64 × 500) ≈ 180 FPS is where his first step from rest starts rounding to nothing.

**Method (no replay needed).** Each run is a fresh level load (`tools\Restart-Game.ps1` into LS219: a probe
reset leaves the fight broken, with his `MaxWalkSpeed` dropping to 0 after 31 units). Then forward plus Space
taps through `lib/realkeys.lua` until his AI asks for a move, and an `eval` loop records his position, speed and
request every frame for 45 s. The fight starts 1.4–1.8 s in at every cap.

| run | distance walked in 45 s | his moves (top speed, time to 90% of it) |
|---|---|---|
| 30 FPS | 1493 | top 196–442, t90 0.33–1.00 s, alternating ~0.9 s and ~2.3 s charges |
| ~400 FPS, unfixed | 212 (126 in the first attempt, then 35 s standing with a live request every frame) | none past 141 |
| ~400 FPS, fixed (first version) | 6305 | top 530–606 from the first frame (t90 0.00): wrong, see below |
| ~400 FPS, fixed | 3792 | top 178–419, t90 0.32–1.01 s, the same alternation |

How far he walks in 45 s depends on his attack choices (the 30 FPS run spent its first 14 s on other attacks),
so the per-move columns are the measure.

**The first version launched him.** The fix's "blocked at an edge" test, written for Tub, judged a walker
blocked once it covered under a quarter of the asked speed after 0.1 s of asking. Tub (2048 / 100) is at full
speed by 0.05 s, but after 0.1 s Gulp is meant to be at only 50 of 530, so every start of his counted as blocked,
and each 30 FPS portion set his velocity to the full asked speed. Both now use `min(asked speed,
MaxAcceleration × time asked)`, what 30 FPS would have reached. For Tub that changes nothing (2048 × 0.1 > 100),
checked again afterwards: two reset runs ended at (−3662, 1482) with 2 portions at the edge, as before.

## Zephyr's cowleks: no slow start (checked 2026-11-19, `npc-accel-check` skill)

`BP_Cowlek_C` (7 in LS213): `MaxAcceleration` 2048, `MaxWalkSpeed` 55, NavWalking, requested moves with
acceleration. They wander at random, so a replay cannot repeat the flames and charges on them (they leave
their recorded paths within 0.1-0.5 s even at 30 FPS); the user recorded the test once per framerate
instead, flaming, super-flaming and charging cowleks, and the two recordings were compared
(`tools\Compare-ReplayActors.ps1 -Reference <30 take>_ref_actors.csv -Run <uncapped take>_ref_actors.csv`).

| take | FPS | moves from rest | t90 (median) | walking speed (distance / time) | knocked flying |
|---|---|---|---|---|---|
| `LS213_20261119_151043` | 30 | 20 | 0.03 s | 43.2 (69 s of walking) | 418 / 482 units/s |
| `LS213_20261119_150914` | 30 | 12 | 0.03 s | - | 276 / 417 |
| `LS213_20261119_151147` | ~212 | 34 | 0.03 s | 43.7 (129 s) | 482 |

Every cowlek reaches walking speed within one 30 FPS frame at both framerates (2048 units/s² gets to 55 in
0.027 s), and walks at the same speed. Their `Velocity` reads 59-60 at the top uncapped against 55-56 at
30: at ~212 FPS a cowlek moves 0.26 units a frame, and walking recomputes `Velocity` from a position on
the 1/32 grid, so it carries a few units/s of rounding; the distance actually covered matches. Not added to
`fixes/npcwalk.lua`.

## One rule for every walker, no class list (2026-12-13, `fixes/npcwalk.lua`)

The class list (Tub, the rams, Gulp, each added after a take) is gone. `npcwalk.lua` now registers every
`PhasmidCharacter` from `NotifyOnNewObject` and decides per character, from its own values, whether a
frame can stall it:

- **At risk** when its first frame from rest moves under `RISK_STEPS` (2) position steps
  (`MaxAcceleration·dt² < 2·step`), or when rounding can shift the moment it reaches its speed by more than half a
  30 FPS frame (`MaxWalkSpeed / (2·MaxAcceleration·steps) > 1/60`). The step is the float spacing of its coarser
  horizontal coordinate, read where it stands when a move starts. With step 1/32 that is 181 FPS for a default 2048
  walker at 100 units/s (Tub), 88 for sheep (1200/200), 39 for the rams (512/180), and any framerate above 30 for Gulp
  (500/530) and the diving duck (100/67). Logged once per class.
  - The second half was added 2026-12-16, when main's property for the class list was run on the rule. With the first
    half alone, Hunter (650/600) reached 90% of his speed in 0.753 s at 85 FPS against 0.831 at 30: each frame's gain is
    rounded the same way, so a slow accelerator drifts ahead or behind long before a frame rounds to nothing.
  - Acceleration and speed are read again at every look (2026-12-16). Before that, a walker once judged safe stayed
    judged, even when its Blueprint changed both.
- **Below its cap** a walker costs a look every 0.25 s: two floats and its request. One that is asked to walk and is
  under a quarter of the asked speed is watched every frame for 0.25 s, so an edge that blocks short moves (Tub's
  turret) still gets the 30 FPS portions at 60-180 FPS, as with the class list. Frames of 1/30 s or longer are never
  touched.
- **Left out**: classes another fix owns (`fix.OWNED_ELSEWHERE`: Sheila in Buzz's fight, Buzz, the lava
  lizard) and the possessed pawn (`walking.lua`). Flying, Swimming and Custom mode are not corrected.
- **Cruising** (new): once a walker moves at 98% of the requested speed and its acceleration wins a frame's
  rounding back within the frame (`a·dt² ≥ step/2`), it is only looked at once per 30 FPS frame until it
  drops under 75% of that speed or its Blueprint raises `MaxWalkSpeed` (Gulp's charge). A slower
  accelerator (rams at 320) stays tracked, since it would lock a few units under its speed.
- **Idle**: a walker with no live request (`RequestedVelocity` unchanged since the last look) and no input
  (`AnalogInputModifier` 0) is looked at once per 30 FPS frame: one struct and one float, no UFunction. Half
  a frame was tried first and cost Zephyr 2.1 KB and ~0.06 ms a frame. 30 FPS itself starts a move on the
  frame after the AI decides, so a whole frame is no later on average.
- **Braking** (2026-12-13): an idle look also reads `Velocity`. A walker with speed and nothing asking it to
  move (pushed, or left with speed when a move ends) gets the walking model's braking, written back while the
  engine differs only by rounding, until it is at rest; one still moving after `COAST_MAX` (3 s) is not
  braking (held, carried) and is left alone until it stops or is asked again. This replaced the class-list
  entry for Lost Fleet's Hunter (`BP_CNS3707_HunterSkater_C`, merged from `claude/focused-liskov-40f907`):
  `MaxAcceleration` 650, `BrakingDecelerationWalking` 150, on the 1/32 grid, so one frame's braking is under
  half a position step above ~100 FPS and he creeps on one step a frame. `tools/tests/game/hunter_brake.ps1`
  (Velocity set to (48, 36), no input, LS320): 30 FPS at rest within 0.5 s after 4.7 units; fix off at 320
  20.0 units at 0.5 s and still 25 units/s (35.1 at 1 s; an earlier run 25.9, 14.1 units/s); the general
  rule at 315 FPS at rest by 0.5 s after 6.3 units (55 velocity writes in 0.18 s), as the class entry did
  (6.1-6.5). Without the braking part the general rule missed him entirely: the offline model's push
  (`npcwalk_test.lua`, "braking") goes 116.8 units in 2 s, as unfixed. Details in
  `s3-reports-2026-11.md`, "Lost Fleet skateboard and Hunter".
- **Giving up** (2026-12-16): portions stop after 1 s without one that moved the walker, and it is tried again when its
  AI stops asking or turns more than 30 deg. Zephyr's cowleks (`MaxStepHeight` 0, 20 deg floor limit) push against edges
  they cannot cross at 30 FPS either, and spent up to 3 s at a time being stepped. Everything the portions really freed
  (Tub, the imps, the duck) cleared within 0.61 s.
- **Cost after merging main** (2026-12-16, uncapped Zephyr, same take; the whole fix mod, 10 s averages): class list
  0.217-0.230 ms a frame standing and 0.208-0.261 replaying; the rule 0.250-0.265 standing and 0.336-0.387 replaying
  (0.284-0.430 before giving up after 1 s). NPC walk 0.5 KB a frame against 1.9-4.9. The replayed take reached
  258.6 FPS on the class list and 245.1 on the rule (one run each). The rest of the replay cost is the cowleks.
- **Cost** before that (`PROFILE` and `GC_PROFILE`, `tools\tests\game\npcwalk_cost.ps1`, Zephyr uncapped, 2026-12-13).
  The whole fix mod with the class list: 0.17-0.20 ms a frame, NPC walk 0.24-0.50 KB a frame. The general
  rule before braking: 0.22-0.25 ms, 1.2-1.4 KB. With braking (request `20261213_084057_445`), standing
  0.231-0.234 ms and replaying `LS213_20261119_151147` 0.229-0.313 ms (frames 3.2-4.6 ms), NPC walk
  1.94-2.22 KB a frame. The extra `Velocity` read costs about 0.7 KB and no measurable time. Stone Hill
  (before braking): 0.190-0.220 ms, against 0.194-0.223 with the class list. All well under the 0.5 ms
  budget.

Offline model (`lua tools\tests\npcwalk_test.lua`: float32 rounding, jittered frame times, the engine's
requested-move code): t90 at 320 FPS with the fix 0.350 / 0.069 / 0.184 s for a ram (512/180), a default
walker (2048/100) and a sheep (1200/200), against 0.333 / 0.067 / 0.167 at 30; never reached without it. A
push braked with Hunter's values: 30 FPS 1.3 units, 320 unfixed 116.8 (still 58 units/s at 0.5 s), fixed 3.4
(the idle look sees the push up to 1/30 s late).

**Which classes** (`tools\Predict-Stalls.ps1`, the "covered" column now follows this rule;
`stall-prediction.md`, "Coverage of the general fix"): at a 144 cap 6 classes are at risk (fish and both
diving ducks covered, the octopus and both swimming rhynocs are Flying); at 240, 35 (26 covered, 8 Flying, 1
Swimming); at 320, 564 (509 covered, 52 Flying, 1 Swimming, 2 owned by another fix).

**Measured in game** (regression suite, `tools/regressions.json`):

| entry | class (acceleration) | 30 FPS | fixed (cap 320, ~225-250 FPS) | unfixed |
|---|---|---|---|---|
| `rams` | `BP_CES1015_Ram_C` (512) | t90 0.333 s | 0.325 (PASS, after the idle change) | 0.44-0.46 (2026-11-19) |
| `tub` | `CNS2140_SergeantTub_C` (2048) | at the cannon's foot | 3.7 and 16.2 units off (PASS, limit 30) | never leaves the cannon |
| `diving-duck` | `BP_CFS3339_DivingDuck_C` (100) | take `LS305_20261213_194518` (random choices fed): Duck_02 off at 8.7 / 13.9 / 22.4 s, t90 0.60-0.87 | off at 8.54 / 13.62 / 21.98 s, t90 0.64 / 0.63 / 0.97 (PASS) | never gets going (FAIL) |
| (`hunter_brake.ps1`) | `BP_CNS3707_HunterSkater_C` (650), braking | at rest in 4.7 units | at rest in 6.3 | 20.0 units at 0.5 s, still moving |

**After merging main** (2026-12-16, main game, exclusive): no replay frame over 50 ms in the runs on the final code.

| entry | runs on the rule | framerate at cap 320 |
|---|---|---|
| `rams` | 4 PASS (t90 0.325-0.329 s against 0.333), 1 harness ERROR (a 400 ms frame in its 30 FPS run, as another session committed) | 281-288 |
| `tub` | 5 PASS (3.0-5.2 units off, limit 30) | 227-231 |
| `diving-duck` | 2 PASS (2 starts, 3 at 30 FPS; one needed the suite's own repeat) | 190-193 |
| `diving-duck`, class list | FAIL, as it should (0 starts) | 202 |

**Harm check** (2026-12-16, `npcwalk_harm.ps1` and `npcwalk_speeds.lua`): eight takes with many characters (LS101, LS102,
LS213, LS224, LS302, LS303, LS304, LS306) replayed at 30 and 320 on the rule and on main's class list. At 30 FPS both
walk alike. At 320 (210-316 FPS) no class the list never touched walks faster than on the list: top speeds (p99) are
within a few units/s of 30 FPS on both, e.g. ducklings 25.5 / 29.6 / 28.4 (30 FPS / rule / list), slugs 50.4 / 53.1 / 54.0,
imps 299.8 / 303.1 / 300.5, boobies 85.4 / 89.1 / 89.0, warthogs 350.4 / 352.4 / 353.4. Cowleks Spyro does not hit
walk as far and stand as long as at 30 FPS (c01 642 units against 659). Two differences were looked into and are not the
rule's: a caterpillar that comes loose at 14.1 s also did in a 30 FPS run from 2026-11-19, and the warthogs' chase has
two courses that both show at 30 FPS on either version.

**Spyro's deaths in 30 FPS replays are not the rule's** (2026-12-16). The harm check had him die on the rule in LS303 and
LS304 and not on the class list, one run each. Six more 30 FPS replays of each take per version, to 45 s, alternating,
with only `npcwalk.lua` different (the rule's copy logging every stretch it steers or steps):

| take | rule | class list | how |
|---|---|---|---|
| `LS303_20261214_214635` | 0 of 6 | 1 of 6 (37.6 s) | falls past the same edge as in the harm run, at no health, with no damage animation |
| `LS304_20261214_215539` | 5 of 6 (39.3-41.5 s) | 5 of 6 (39.3-41.5 s) | off the recorded course he falls into the lava twice or takes hits first, and drowns |

Both versions leave the recording alike: LS304 by 25 units at 1.50 s in all 12 runs; LS303 at 10.4-11.2 s, or 9.6 s in
one run of each version. The rule logged no steering and no portions in any of its 12 replays, and 4 portion stretches
and 51 steered ones outside them, at higher framerates.

**Cowlek 03 standing still is not the rule's** (2026-12-16): in some 320 replays of `LS213_20261119_151043` it skips its
last walks (203 units walked against 363 at 30 FPS). Ten replays each, alternating: 6 of 10 on the class list, 3 of 10
on the rule. In all 20 it happens exactly when the replay takes its other course (2 knockbacks instead of 4-6), mostly
in runs over 230 FPS. Why the replay has two courses there is not known.

The diving ducks are a new class for this fix (Seashell Shore). Their AI (a wander) picks at random which
duck walks off, so the hand take recorded as Sheila (`LS305_20261120_010846`) started Duck_03 and/or Duck_06
in 3 of 5 runs at 30 FPS and none in 2, and its replays rendered black for the clips. The entry now uses a
scripted Spyro take, `LS305_20261213_040524` (`tools\tests\game\npcwalk_take.ps1`: Spyro stands near the
ducks, 13.1 s), where every 30 FPS run sends Duck_02 off at 1.9 s, but only after an earlier replay or the
recording in the same game session: the first replay after a restart sent none (two suite runs), so the
entry sets the suite's new `"warmup": true` (one 30 FPS replay thrown away). The check is `actorStarts` over
the whole take (judged against the 30 FPS run of the same request: ERROR when that run sent no duck, FAIL when
it did and the high-cap run gets none to 90% of its speed within 0.8 s). Fixed runs start Duck_02 at 1.9 s or,
in 2 of 4, at 5.2 s (the AI choosing later; the move itself reaches speed as at 30 FPS), so a paired t90 check
could not be kept. With the fix off: FAIL (30 FPS 1 start, 320 none; requests `20261213_050353_908`,
`082930_927`).

Standing still for 25 s per cap (`tools\tests\game\npcwalk_wander.ps1 LS305,DivingDuck_C,25,30,320,30,320`):
fixed, the walking ducks covered 180 and 61 units at 30 FPS and 0 and 127 at ~290 FPS; fix off, 199 and 78
at 30 and 0 and 0 at ~290. At 30 FPS a wanderer's `RequestedVelocity` holds one value through a straight walk
(2001 at exactly 1/30 s frames), but at a high cap the frame-time jitter changes it every frame (13704-20089),
so the change test sees the move; `bHasRequestedVelocity` reads false at rest and true while walking
(`tools\tests\game\npcwalk_flag.ps1`) and would be the fallback if a wanderer ever held its request still.

**The stall itself, sampled** (`npcwalk_flag.ps1 LS305,BP_CFS3339_DivingDuck_C,60,320`, ~3 samples a second
for 60 s, 2026-12-13): with the fix off, every sample in which Duck_02 asks to move (flag true, request
12,700-19,400) has it at speed 0 (66 of 66, stretches of up to 5 s); with the fix on, every such sample has
it walking (46 of 46, 17-67 units/s, none at 0; requests `20261213_185921_631` off, `_486` on). That is
the proof that does not depend on the AI's timing. The replay entry does: a fixed run on
`20261213_185316_630` FAILed because its 30 FPS run sent Duck_02 off only at 11.4 s and the 320 run (192
FPS) not within the take's 13.1 s, and across the take's 25 runs the 30 FPS starts fall at 1.9, 5.2 or 11.4
s or not at all. The cause is the duck's random state choice (Idle 25 / Idle_Alt 25 / Wander 50 every 3.3 s),
not the framerate. The level replay now feeds the recording's draws back (`replay-world-state.md`, "Random
state choices"). In take `LS305_20261213_194518`, Duck_02 walks off at the recorded 8.5 / 13.6 / 22.0 s in
every replay at 30 and ~200 FPS (8 of 8).

Not provable from existing takes: sheep reach speed within one 30 FPS frame (t90 0.03, launched, not
accelerated), and at 320 two of three in the rams take never start, with or without this fix, so that is
something else. Zephyr's breezebuilder falcons and caterpillars (2048) reach speed within a 30 FPS frame at
both caps (their stall only begins above ~300 FPS, beyond what a replay reaches here). Scripted takes for
the low-acceleration walkers (Water Worker LS207, young earthshaper LS217, goon LS101, spearmen and coward
rhynocs LS302) produced no move from rest: these seekers and fleers react to the player in ways a scripted
stand or approach does not trigger. They need hand takes.

Video (`tools/Record-Clip.ps1`, `tools\tests\game\npcwalk_clip.ps1`, take `LS305_20261213_040524`, one warm-up
replay first), in `build\gametest\done\`, each with a `.sheet.jpg`: fixed at 30
`20261213_045105_019_epic-cartwright-9a767e\LS305_20261213_040524_cap30.mp4`, fixed at 320 (203 FPS)
`20261213_045105_147_epic-cartwright-9a767e\LS305_20261213_040524_cap320.mp4`, fix off at 320 (206 FPS)
`20261213_045105_218_epic-cartwright-fixoff\LS305_20261213_040524_cap320.mp4`. They play properly, but the camera
faces the house and the duck is small in the contact sheets: the numbers above are the proof, the clips only
show the replay is the same run.

## The same error a second time (Sunny Villa, 2026-12-25)

Seen again in a mirror sync that reloads the sublevels ("Sublevel reload" has the cause and the fix). Also since then: a new character
at a freed one's address removes the old entry even when another fix owns its class. Offline only: the property "an NPC
freed by a level unload ..." (`mod_actors_props.lua`).

## The ram's lunge in mirror play: matches 30 FPS with the fix (2026-12-24)

Mirror play reported `BP_CES1015_Ram_681` at 301 units/s top speed at 30 FPS and 181 at ~278 (fix on). The ram's
`Attack` state raises `MaxWalkSpeed` from 180 to 300 (no root motion), so this looked like an acceleration that
rounds away. It isn't: in those replays Spyro jumps over the ram, clears it at 30 FPS and lands against it at
~278, where it crawls under him (43-88 units/s) before reaching 300. The attack starts at the same time and place
in both.

Checked away from Spyro with `tools\tests\game\ramlunge.ps1` (Stone Hill, the ram charging from ~600 away gets
`MaxWalkSpeed` 300 and is read every frame; t90 is to 270 units/s):

| cap (FPS reached) | `FIX_NPC_WALK` | runs | t90 | distance in 0.8 s |
|---|---|---|---|---|
| 30 | on, off | 2 | 0.200 s | 227.8 |
| 200 (193-200) | on | 2 | 0.176-0.180 s | 226.2-227.1 |
| 320 (304-309) | on | 2 | 0.174-0.176 s | 226.0-227.5 |
| 320 (308-310) | off | 2 | 0.369-0.502 s | 201.0-205.7 |

So `npcwalk.lua` already covers the speed-up, and no change was made. The fix-off 200 FPS run never got a ram
walking steadily (best 156), so there is no number for it. The mirror replay's "every fix off" ram (sets off late,
167) is the slow start above, which the `rams` regression covers.

The runs above had the probe in full mode. Rerun on 2026-12-25 in `mode replay actors=off`, fix on: 320 reached 318 FPS
(t90 0.182 s, 226.5) and 200 reached 198 (0.200 s, 224.7), against 0.200 s and 227.8 at 30.

## Sublevel reload: the fix turned itself off (2026-12-25)

Seen once (test `20261224_205517`, Colossus at 320, 0.26 s after the sublevels were streamed out):
`npcwalk.lua:91: attempt to compare TrivialObject with number`. The module kept each walker's `CharacterMovement`
once it was 0.5 s old; a freed one's address was taken by another object, `IsValid` said yes, and
`MaxAcceleration` read as something else. **Fixed:** the component is read from the actor at every look, as
`animspeed.lua` does. Offline: the "streamed back in" property in `tools/tests/props/mod_actors_props.lua` puts the
cache back. Game test: `tools\tests\game\npcwalk_reload.ps1` (queue with `-Level LS204`).

- **Reload run** (`20261225_060834_771`, LS204, cap 320, 315 FPS in the closing state read): 30 sublevel reloads of
  take `LS204_20261224_070953`, no `error:` or "disabled" line, walkers still corrected. The error had shown once in
  about ten reloads; no run reproduced it with the old code.
- **Cost** (`npcwalk_cost.ps1`, Zephyr uncapped, `PROFILE` and `GC_PROFILE`, two launches each, standing): NPC walk
  allocates 3.1-4.0 KB a frame against 1.9-2.4 with the cache; the whole fix mod 0.29-0.34 ms a frame against
  0.26-0.28. The replay halves vary too much between launches to compare.
