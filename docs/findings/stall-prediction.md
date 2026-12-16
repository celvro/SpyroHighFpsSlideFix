# Predicting stalls from rest (`tools/Predict-Stalls.ps1`)

Static: it reads only the cooked assets, so it needs no game. Cause and measurements: `npc-stalls.md`.

## What it computes

In Walking, NavWalking, Flying and Swimming, UE 4.19 resets `Velocity` to displacement / dt after each
move. A character starting from rest moves `min(a·dt, speed)·dt` on its first frame (`lib/movement.lua`,
`calcRequestedWalkingVelocity` from rest, with `bRequestedMoveUseAcceleration`). When that is under half a
position step on every axis, it rounds to nothing and the next frame starts from rest again. Per class:

- **onset**: the lowest framerate at which some heading's first step rounds to zero, which is the heading whose
  axis components sit at the same fraction of their steps: `fps > min(sqrt(a/T), speed/T)`, with
  `T = sqrt(sx² + sy²)/2`.
- **all**: the framerate above which every heading does, with `T = min(sx, sy)/2`.

With both steps 1/32 these are √(45·a) and √(64·a), the table in `npc-stalls.md`. Between onset and all,
the measured symptom ranges from a slow start (the rams at ~250 FPS) to standing still (Gulp at ~400).

Inputs:

- **Classes**: every Blueprint under `Blueprints/` in the Characters and CharacterCommon plugins that names
  `CharacterMovementComponent`, plus every Blueprint class a level map imports, resolved through its parent
  chain to a native `*Character`. A plugin is any folder with a `Content` folder, up to three levels deep
  (`Characters\Enemy\CES1015_Ram`, `Levels\LS213_Zephyr`). The movement component's properties come from the
  `Default__<Class>` subobject of each class in the chain, child over parent, and the movement modes from
  every `FalconEnemyStateComponent` template in the chain. Missing values take the engine defaults
  (MaxAcceleration 2048, MaxWalkSpeed 600, MaxFlySpeed 600, MaxSwimSpeed 300).
- **Levels**: every `LS###` map except Lighting/Music/SFX/Voice/Fx. A class is "in" a level when a map
  imports it. It is placed when a `PersistentLevel` actor of that class has a `CollisionCylinder`, and that
  component's `RelativeLocation` is the actor's position relative to the level's `LevelTransform`.
- **Position step**: the worst case over origins of ±300000 on both axes at that local position. One load
  can put a level's X at 0 (`routes.txt` has LS101 at (0, −300000) and LS102 at (−300000, −300000), while
  `npc-stalls.md` measured LS102 at (0, −300000)), so the worst case is the one that will happen sooner or
  later. Every placed character in the trilogy is within ±37856 of its level origin, so every step is 1/32.
  Spawned characters, which a level references but does not place, get 1/32 too.

The ranked table keeps classes that are in a level, have a moving state (SeekPlayer, Flee, Wander,
TraverseWaypoints*, ReturnToOrigin*), set velocity through acceleration, and have onset below `-MaxCap`
(default 360). It leaves out base classes that levels only reference (casts in level scripts). The "covered"
column follows `fixes/npcwalk.lua`'s own rule (2026-12-13, no class list): `npcwalk>N` for a class that
walks (not Flying or Swimming) through acceleration, N being the framerate above which the fix corrects it,
`sqrt(a / (steps * step))`, with steps the larger of `RISK_STEPS` and `speed / (2 * a / 60)` and never under 30 FPS (39 for the
rams, 181 for a default 2048 walker at 100 units/s). Classes in
the module's `OWNED_ELSEWHERE` name their own fix (`sheila.lua`, `buzz.lua`, `lizard.lua`), playable
characters name `walking.lua` (it fixes the possessed pawn), and the rest say `no (flying)` or `no
(swimming)`.

**Run time**: ~5 min the first time (1,744 dumps, cached in `build\predict-stalls\dumps`), then ~2–4 min,
which is PowerShell parsing the cached dumps. Output: `build\predict-stalls\stalls.txt` (ranked table,
playable characters, validation) and `stalls.csv` (all 742 character classes).

## Validation (2026-12-12)

| class | accel | speed | onset / all | measured | agrees |
|---|---|---|---|---|---|
| `BP_CBS2002_Gulp_C` | 500 | 530 | 150 / 179 | stood still at ~400 FPS | yes |
| `BP_CES1015_Ram_C` | 512 | 180 | 152 / 181 | slow start at ~250 FPS | yes (slow start rather than standstill above "all") |
| `BP_CES2019_WaterWorker_B_C` | 512 | 90 | 152 / 181 | stalled at 266–340 | yes |
| `BP_CES3016_RhynocSpearmen_C` | 680 | 170 | 175 / 209 | stalled at 342, moved in another run | yes (heading-dependent) |
| `BP_Sheila_SP3NPC_Buzz_C` | 2048 | 400 | 304 / 362 | stalled at 400–530 | yes |
| `BP_Cowlek_C` | 2048 | 55 | 304 / 362 | no slow start at ~212 | yes (below onset) |
| `BP_CES3056_GiantCrab*_C` | 2048 | 100 | 304 / 362 | same at 30 FPS (behaviour) at 306–317 | no contradiction |
| `CNS2140_SergeantTub_C` | 2048 | 100 | 304 / 362 | stalled at 220–300 | **not by rounding alone**: below onset. The measured cause was the turret edge blocking 0.03-unit moves, which `npcwalk.lua`'s 30 FPS portions fix. The predictor cannot see collision |

So the predictor explains every measured rounding stall and the cowlek's absence of one. It misses a stall
whose real cause is a sweep refusing tiny moves at an edge (Tub). That needs collision data, so such stalls
can happen below onset for any class that walks over a lip.

## Ranked (onset under 300 FPS, 35 classes)

| class | accel | speed | land | onset / all | levels | moving states | status |
|---|---|---|---|---|---|---|---|
| `BP_LS207_Fish_C` | 25 | 600 | (Walking) | 34 / 40 | LS207 | Traverse, Wander | npcwalk >30 |
| `BP_CFS3339_DivingDuck_C` | 100 | 67 | NavWalking | 67 / 80 | LS305 | Flee, TraverseLooped, Wander | npcwalk >30, **fix measured 2026-12-13** (regression `diving-duck`) |
| `BP_CFS3339_DivingDuck_Swimmer_C` | 100 | 133 | NavWalking | 67 / 80 | LS305 | Flee, Traverse(Reverse)Looped, Wander | npcwalk >30 |
| `BP_CES3023_Octopus_C` | 400 | 200 | Flying | 135 / 160 | LS305 LS329 | TraverseOnce | not covered (Flying) |
| `BP_CES3024_SwimmingRhynoc_C` | 400 | 200 | Flying | 135 / 160 | LS305 | TraverseOnce | not covered (Flying) |
| `BP_CES3024_SwimmingRhynoc_Tube_C` | 400 | 900 | Flying | 135 / 160 | LS305 | TraverseOnce | not covered (Flying) |
| `BP_CBS2002_Gulp_C` | 500 | 530 | Walking | 150 / 179 | LS219 | Seek, ReturnToOrigin | npcwalk >30, measured |
| `CNS2133B_MrBones_C` | 500 | 100 | (Walking) | 150 / 179 | LS212 | TraverseOnce | npcwalk >52 |
| `BP_CES1015_Ram_C` | 512 | 180 | NavWalking | 152 / 181 | LS102 | Seek | npcwalk >39, measured (regression `rams`) |
| `BP_CES2019_WaterWorker_B_C` | 512 | 90 | NavWalking | 152 / 181 | LS207 | Seek | npcwalk >56; stall measured, fix not yet |
| `BP_CES2047_YoungEarthshaper_C` | 512 | 350 | NavWalking | 152 / 181 | LS217 | Flee | npcwalk >30 |
| `BP_CES3365_RhynocWaverunner_C` | 540 | 270 | Swimming | 156 / 186 | LS333 | TraverseLooped | not covered (Swimming) |
| `BP_CNS3706_Hunter_C` (+ `_StoneFeet`, `HunterSkater`, `_LS302`) | 650 | 400 | (Walking) | 172 / 204 | LS216 LS301 LS302 LS307 LS310 LS316 LS320 LS325 LS334 LS337 | TraverseOnce/Looped | npcwalk >34 |
| `BP_CES3016_RhynocSpearmen_C` (+ `_Trigger`) | 680 | 170 | NavWalking | 175 / 209 | LS302 | Seek, ReturnToOrigin | npcwalk >54; stall measured, fix not yet |
| `BP_CES3017_CowardRhynoc_C` and 6 `BP_CowardRhynoc_*` | 680 | 340 | NavWalking | 175 / 209 | LS302 | TraverseLooped/Once | npcwalk >38 |
| `BP_CES3035_CatHockeyRhynoc_C` | 780 | 260 | NavWalking | 188 / 223 | LS321 | Seek, TraverseLooped | npcwalk >50 |
| `BP_CBS1000_Toasty_C` | 800 | 310 | NavWalking | 190 / 226 | LS106 | Flee, Seek, TraverseOnce | npcwalk >47 |
| `BP_CES3062_CatWitch_C` | 900 | 450 | Flying | 202 / 240 | LS323 (spawned) | Seek, Traverse* | not covered (Flying) |
| `BP_CES1009_Goon_C` | 1000 | 220 | NavWalking | 213 / 253 | LS101 | ReturnToOrigin, TraverseOnce | npcwalk >70 |
| `BP_CES3038_FlyingGecko_C` (+ `_StartAir`, `_StartPatrol`) | 1024 | 250 | Flying | 215 / 256 | LS312 | Flee, Wander, ... | not covered (Flying) |
| `BP_CES3043_Mosquito_C` | 1024 | 125 | Flying | 215 / 256 | LS313 | Seek, TraverseLooped | not covered (Flying) |
| `BP_CFS1166_Sheep_C` (+ `_Stone`), `BP_CFS3321_Sheep_C` | 1200 | 200 | NavWalking | 233 / 277 | LS101 LS102 LS201 LS210 LS224 LS226 LS301 LS312 | Flee | npcwalk >88 |

Not yet confirmed for any of the unmeasured rows: whether the native state modes move them through
acceleration (`TraverseWaypoints*` may use Phasmid spline or custom mode, which is exempt). The Flying
and Swimming ones are outside `npcwalk.lua`, which acts only in Walking/NavWalking.

## Coverage of the general fix (2026-12-13)

Classes at risk (in a level, a moving state, moving through acceleration, onset under the cap), by cap:

| cap | at risk | `npcwalk.lua` | Flying (not covered) | Swimming (not covered) | another fix |
|---|---|---|---|---|---|
| 144 | 6 | 3 (Fish, both diving ducks) | 3 (Octopus, both SwimmingRhynocs) | 0 | 0 |
| 240 | 35 | 26 | 8 | 1 (RhynocWaverunner, LS333) | 0 |
| 320 | 564 | 509 | 52 | 1 | 2 (`lizard.lua`, `sheila.lua`) |

At 320 the onset of the default 2048 (304) is passed, which is why nearly every class is listed. Proven in
game on the measured classes (rams, Tub, Gulp's cruise rule, regressions `rams` and `tub`) and the diving
duck (regression `diving-duck`; `npc-stalls.md`). The 53 Flying and Swimming classes are a follow-up:
`npcwalk.lua` would need the flying/swimming velocity model before it can write their velocity.

Playable characters (default `MaxAcceleration`; their abilities may set it at run time, since Spyro's CDO
says 2048 and he walks at 1000): Bentley 500 (onset 150; LS314 LS324 LS326 LS329), Sheila 650 (172; LS302
LS305 LS306 LS313 LS330), Agent 9 FPS/rail shooter 900 (202; LS322). `walking.lua` fixes whichever pawn is
possessed, but none of them has been measured.
