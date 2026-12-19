# Static scanners: per-tick steps and one-tick events

Roadmap tools 2 and 3. They read every cooked Blueprint, montage, anim sequence and particle system in the
unpacked chunks and list the places where the game's content does something once per frame that was tuned
for 30 frames a second. The whole pass takes about 5 seconds and needs no game.

```powershell
tools\Scan-TickSteps.ps1            # fixed steps in tick code      -> build\scan\tick-steps.txt / .csv
tools\Scan-TickEvents.ps1           # one-tick events                -> build\scan\tick-events.txt / .csv
tools\Scan-TickSteps.ps1 -Only LS2 -Top 20         # paths containing "LS2" (Spyro 2's levels)
tools\Scan-TickEvents.ps1 -Kinds notify-at-blend-out,notify-window-under-frame
```

Both scripts build `tools/AssetDump` if its sources changed, run `AssetDump --scan`, rank the rows, check the
known cases and write two files: the `.csv` has every row, the `.txt` has the known-case recall and the top
assets (one line per asset, its best row, `(+N more)` for its other rows). Read the `.txt`.

The scan itself is `AssetDump --scan <steps|events|all> [--out file.tsv] [--only <path text>] <dir or file>...`
(`tools/AssetDump/Scanner.cs`).

## How the step scanner works

1. **Bytecode as a tree.** `Kismet.cs` now builds a `Node` tree per expression (the `--code` text is unchanged:
   it is each node's `Text`), so the scanner follows data flow instead of parsing text.
2. **Per-tick entries.** `ReceiveTick`, `Tick`, `*__UpdateFunc` (timeline updates run once per tick),
   `BlueprintUpdateAnimation`, `InpAxisEvt_*` (axis events fire every frame). An entry that is a stub
   (`ExecuteUbergraph_X(N)`) is followed into the event graph from offset `N` along its jumps and
   `push_flow`/`pop_flow`; every function of the same Blueprint it calls is followed too, and so are custom
   events whose stub jumps back into the event graph (Spyro's `Charge_UpdateGroundEffects`). The `entry`
   column is the chain, e.g. `ReceiveTick > Charge_Update > Charge_UpdateGroundEffects`.
3. **Second pass: events another actor calls every tick.** A Blueprint function called on another object from
   a tick path, with no delta passed, is itself scanned as a tick entry in every Blueprint that defines it
   (`entry` reads `OnReceiveLaserTowerDamage (called per tick by BP_LS321_RoofLaser_C...)`). That is how the
   laser targets' hit counters are found.
4. **Delta power.** Every value gets the power of delta seconds in it: 1 for `DeltaSeconds * rate`, 0 for a
   literal or a Blueprint variable, even one integrated with dt (the sand block's `Speed`), the sum for a
   product and the difference for a quotient. Locals resolve to their nearest earlier definition (event graph
   temporaries are shared by every event, so taking all definitions mixes unrelated code). Variables named like
   a delta (`DeltaSeconds`, `DeltaTime`, `DeltaT`, `dt`) and instance variables assigned from one count as dt.
   A step whose power is 0 is a per-frame step.

| Kind | Pattern | Base |
|---|---|---|
| `add-step` | `K2_Add*Rotation`, `K2_Add*Offset`, `K2_AddRelativeLocation`, `AddImpulse` by a step with no dt | 10 (literal or variable), 8 (computed) |
| `set-step` | `K2_Set*Location/Rotation/Scale(Get() + step)` on the same object, the current value reaching the setter through plain math only (Break/Make/Add/Subtract/...) | 10 / 8 |
| `accumulate` / `counter` | `this.X = X + step` (float, vector, rotator / int, byte) | 8 / 5 (8 inside a per-tick hit handler) |
| `smoothing`, `decay`, `set-smoothing` | `X = Lerp(X, T, fixed alpha)`, `X = X * 0.9`, `Set(Lerp(Get(), T, fixed alpha))` | 6 |
| `interp-fixed-delta` | `*InterpTo` with a delta that is not the tick's | 6 |
| `delta-floor` | `FMax(dt, c)` / `FClamp(dt, c, ...)` with `c > 1/60`: every shorter frame counts as `c` | 9 |
| `per-tick-call` | a damage/hit/laser event on another actor every tick, or `ApplyDamage` | 9 |

Suppressed: an add undone by the opposite literal on the same object in the same function (the fire dragon
lifts its mesh 20 and lowers it 20), and an add after an absolute set of the same thing on the same object
(the train engine sets its spline rotation, then adds 180 when reversed). Halved, with
`(after a state write: likely once)` in the evidence: a step within six statements after `this.State = <literal>`
in the same block, which usually runs on the tick a state changes (Sheila's `HitBySheila` after
`SheilaBuzzJump_State = 2`).

Score = base x visibility (from the plugin folder: `Characters/Player` 1.5; `Levels`, `Characters/Enemy`,
`Characters/Boss` 1.3; `Fodder`, `Npc`, `GameplayCommon`, `CharacterCommon` 1.2; `Shared_Spyro`,
`Global_Spyro`, `Phasmid` 1.1; `VFX_Spryo`, `Ambient` 1.0; `UserInterface` 0.5; other 0.8) x 0.8 for
`BlueprintUpdateAnimation` and for second-pass entries that are not hit handlers.

## How the event scanner works

| Kind | Pattern | Base |
|---|---|---|
| `notify-at-blend-out` | a montage notify less than one 30 FPS frame after the montage starts blending out (`SequenceLength - BlendOut.BlendTime`, default 0.25, or `BlendOutTriggerTime`) | 10 for logic notifies, 3 for sound/particle/footstep |
| `notify-window-under-frame` | a notify state shorter than 1/30 s | 6 / 3 |
| `emitter-respawn-per-tick` | a tick path assigns a newly spawned emitter to a variable it also deactivates or destroys | 10 |
| `emitter-spawn-in-tick` | any other emitter spawn in a tick path (usually gated by a state change) | 3 |
| `timer-under-frame-looping` / `timer-under-frame` | `K2_SetTimer*` shorter than 1/30 s, looping or not | 7 / 4 |
| `delay-under-frame` | `Delay`/`RetriggerableDelay` shorter than 1/30 s (0: next tick) | 5 (4 for 0) |
| `timer-next-tick` | `SetTimerForNextTick` | 3 |
| `spawn-per-distance` | particle systems with `ParticleModuleSpawnPerUnit` (284 of them; only listed with `-IncludeParticleAssets`) | 2 |

"Logic" means anything but an effect notify: custom Blueprint notifies (`AnimNotify_Energize_C`), notify states,
and skeleton notifies handled by name in an anim Blueprint. Same visibility factor as above.

## Validation (2026-12-12, 70,138 files: 3,231 with Blueprint code, 9,133 with animations, 3,564 particle systems)

**Steps: 11 of 11 known cases found** (245 rows on 165 assets; 13 of 13 since the Dino Mines rocks, row 21, and the rocket camera, row 35, joined the list).

| Known case (fix) | Row | Asset rank | Finding |
|---|---|---|---|
| Sand block fall (`fixes/sandblock.lua`) | 15 | 8 | `set-step` `K2_SetActorLocation(MakeVector(x, y, z + this.Speed))` |
| Barrel spin (`fixes/barrelspin.lua`) | 16 | 9 | `add-step` `Capsule.K2_AddLocalRotation(this.RotationAxis)` |
| Balloon camera, Spyro 1 (`fixes/balloon.lua`) | 30 | 20 | `set-step` spring arm yaw + 0.5 in `Timeline_0__UpdateFunc` |
| Balloon camera, Spyro 3 | 34 | 22 | same |
| Fire dragon (`fixes/dragon.lua`) | 51 | 36 | `delta-floor` `FMax(DeltaTime, 0.033)` in `UpdatePrevActors` |
| Roof laser (`fixes/rooflaser.lua`) | 58 | 41 | `per-tick-call` `OnReceiveLaserTowerDamage()` on each target |
| Laser targets: Snowman, Hot Coal, Mammoth, Clubber, Ice Wall | 64-70 | 43-48 | second pass: their hit handlers count per call (`LaserDamage + 1`, scale - 0.01, ice - 1) |

Sand block and barrel are in the top 10 assets, the balloons in the top 25; the dragon and the laser are in the
top quarter (asset 36 and 41 of 165), below many literal steps that score higher on the same evidence. Nothing
the scanner knows separates the dragon's clamped delta from a visible per-tick spin, so the list should be read
by kind as well as by rank.

**Events: 2 of 2 known cases found** (163 rows on 132 assets, particle assets excluded).

| Known case (fix) | Row | Asset rank | Finding |
|---|---|---|---|
| Charge dust (`fixes/dust.lua`) | 4 | 2 | `emitter-respawn-per-tick` `this.Charge_GroundEffects = SpawnEmitterAttached(...)`, deactivated every tick, via `ReceiveTick > Charge_Update > Charge_UpdateGroundEffects` |
| Druid Energize notify (`fixes/druid.lua`) | 6 | 3 | `notify-at-blend-out` Energize at 0.25089 s, 0.89 ms after the blend-out starts at 0.25 s |

The druid montage is the only **logic** notify in any montage's first post-blend-out frame; the other 29
`notify-at-blend-out` rows are sounds and particle puffs.

## New candidates

Steps, best row per asset, known cases left out. Rows 3, 6, 18 and 19 were read in the bytecode around the
offset; the rest are as the scanner reports them (the literal steps are visible in the evidence itself). What
has been measured or read since is in "In-game checks" below.

| # | Asset | What runs per tick | Note |
|---|---|---|---|
| 1 | `/CBS2213_Robot_Gulp/.../BP_CBS2213_FireWorm` | `Body1..N.K2_AddRelativeLocation(MakeVector(...))` in `Sway__UpdateFunc` | Spyro 2 robot Gulp's fire worms sway further at high FPS |
| 2 | `/CBS2213_Robot_Gulp/.../BP_CBS2213_RobotGulp` | `OrbToRunTo.K2_AddActorWorldOffset` in `OrbUpward__UpdateFunc` | an orb rises faster |
| 3 | `/LS105_Sunnyflight/Blueprints/105_Plane` | `K2_AddActorLocalOffset(MakeVector(-10, 3, 0))` from `ReceiveTick` | Sunny Flight planes: read, the branch it sits in not yet |
| 4 | `/LS105_Sunnyflight/.../Flight_StageController_S2` | rotates the player in `SuccessTimelin__UpdateFunc` | flight level success spin |
| 5 | `/LS127_LoftyCastle/Blueprints/BP_ShootingStar` | `K2_AddLocalOffset((0, 750, 0))` per timeline update | cosmetic |
| 6 | `/LS214_BreezeHarbor/.../T_LS214_FanJump_2_Blueprint` | `K2_AddActorLocalRotation(MakeRotator(0, 0, RotationValue))`, `RotationValue` a timeline track | fan spin speed scales with FPS |
| 7 | `/LS300_Common/Blueprints/Flight_StageController_S3` | as 4, Spyro 3 | |
| 8 | `/LS319_EveningLake_Home/.../LS319LowerMoneybags` | `K2_AddRelativeLocation((0, 0, -3))` in `ReceiveTick` | Moneybags lowers ten times faster at 300 FPS |
| 9 | `/LS323_CharmedRidge/.../SM_LS323_Windmill_A_BP` | `K2_AddLocalRotation((-1.8, 0, 0))` in `ReceiveTick` | windmill spin |
| 10 | `/LS331_HauntedTomb/.../BP_LS331_FallingBoulder` | `Capsule.K2_AddLocalRotation(this.RollRotation)` in `ReceiveTick` | the barrel bug again, Spyro 3 Haunted Tomb |
| 11 | `/LS331_HauntedTomb/.../BP_VFX_LS331_Boulder_Shadow` | `K2_AddWorldRotation` in `ScaleAndRotate__UpdateFunc` | its shadow |
| 12 | `/LS332_DinoMines/.../BP_CES3332_FallingRock_Base` | `K2_AddRelativeLocation((0, 0, -13))` in `Timeline_0__UpdateFunc` | Dino Mines rocks fall at framerate speed: gameplay |
| 13 | `/LS337_SuperBonusRound/.../BP_LS337_SorceressSaucer` | `Mesh.K2_SetRelativeLocation(z + Sink track)` per `Sink__UpdateFunc` | adds a timeline value per tick instead of setting it |
| 14 | `/CPS1999_Spyro/Blueprints/BP_CPS1999_Playable` | `FlyPitchInput += -0.3` in `Flying_GroundCheck` (`ReceiveTick > Fly_Update`) | flight pitch nudge near the ground, per tick |
| 15 | `/GameplayCommon/Cinematics/Util/NPC_IGC_Trigger` | `LootActor.K2_SetActorLocation(... + LootTraversal track)` | loot handed over in a cutscene |
| 16 | `/GameplayCommon/LevelMechanics/CampfireWood/BP_BigShip` | `SetActorLocation(z + this.OffsetZ)` per `Timeline_0__UpdateFunc` | |
| 17 | `/GameplayCommon/.../BP_Collectible_Dragon_LeaveFX` | `VectorField.K2_AddLocalRotation` per timeline update | freed-dragon leave effect |
| 18 | `/GameplayCommon/.../S3RocketTransporter` | `SpringArm_0` yaw + 0.5 per `Timeline_0_0__UpdateFunc` | the balloon camera bug in the Spyro 3 rocket transporter; fixed 2026-12-13 in `fixes/balloon.lua` |
| 19 | `/GameplayCommon/.../PortalTransporter` | `SetActorRotation(yaw + 180, -pitch, -roll)` in `UpdatePortalOrientation` | probably a one-off flip (false positive) |
| 20 | `/GameplayCommon/LevelMechanics/Loot/...` and `TreasureChest/...` | gem, key, orb, talisman and chest gem spins (3 to 10 deg per tick) | cosmetic, many assets |

Events, besides the known two:

| # | Asset | Finding |
|---|---|---|
| 1 | `/CPS1194_SparxNew/Blueprints/BP_CPS1194_Sparx` | `CurHealthParticle` respawned per tick in `UpdateSparxAudioVisuals` (reached from `ReceiveTick` through the health-changed notification; may be gated) |
| 2 | `/CPS1999_Spyro/Blueprints/BP_CPS1999_Playable` | two more respawns of the dust kind: `GlideBackPedalDust` (`Glide_Update > CheckGroundForDustEffect`) and `FlightWaterWake` (`Fly_Update > FlyShouldUpdateSurfaceEffects`) |
| 3 | `/LS330_DesertRuins/Blueprints/BP_LS330_SinkingPlatform` | `VFX_Warning` respawned in `PlatformSinkTimeline__UpdateFunc > VFX_State` |
| 4 | `/CharacterCommon/Components/SuperchargeManager` | `ActiveParticle` respawned via `ReceiveTick > UpdateParticles > NewActiveParticle` |
| 5 | `/GameplayCommon/LevelMechanics/Trolly/Trolly` | wheel sparks respawned from the movement axis event |
| 6 | `/LS308_BuzzsDungeon`, `/LS317_SpikesArena`, `/LS326_ScorchsPit`, `/LS335_SorceressLair` level Blueprints | a looping 0.01 s timer; read 2026-12-13: it only polls for the battle start (see In-game checks) |
| 7 | `/CharacterCommon/BaseClasses/BP_Base_Fodder` | looping 0.03 s timer (every fodder creature) |

The `delay-under-frame` rows (71) are mostly `Delay(0.01 .. 0.03)` used as "wait a frame"; they matter only
where the wait gates something that also moves.

## In-game checks (2026-12-13)

Each candidate gets one test per framerate through the coordinator (`tools\tests\game\tickwatch.ps1`, which
sets the cap and runs probe commands): the probe's `tickwatch` command (`tools/tickwatch.lua` in the probe)
samples the flagged transform every frame and reports the change per second and per changed frame. A fixed
step per tick shows as the same step per frame at both caps and a per-second rate that follows the framerate.
`goto=` puts Spyro next to the actor, `start=` plays the flagged timeline, `call=` runs a trigger event, and
`forcetick=1` keeps the actor at a 0 s tick interval (far actors get 0.1 s).

| Candidate | Level | How | 30 FPS | High cap | Verdict |
|---|---|---|---|---|---|
| Dino Mines falling rocks (`BP_CES3332_FallingRock_Base`, steps #12) | LS332 | Spyro 800 away, `call=TriggerAvalanche` | 13 u/frame, 988 u in 2.53 s (390 u/s) | 13 u/frame, 988 u in 0.24 s (4049 u/s) at 314 FPS | **real at high FPS, gameplay**; fixed 2026-12-13 (`fixes/rockfall.lua`, 396 u/s at 285 FPS) (`docs/findings/dino-mines-rocks.md`) |
| Spyro 3 rocket camera (`S3RocketTransporter`, steps #18) | LS319 | `start=Timeline_0_0` | 0.5 deg/frame, 15.0 deg/s | 0.5 deg/frame, 142.3 deg/s at 285 FPS | **real at high FPS**, camera; fixed 2026-12-13 (`fixes/balloon.lua`, 15.2 deg/s at 286 FPS) (`docs/findings/balloon-camera.md`) |
| Charmed Ridge windmill (`SM_LS323_Windmill_A_BP`, steps #9) | LS323 | `goto=600`, then `forcetick=1` | ~100 deg/s | ~930 deg/s at 286-300 FPS | real at high FPS, cosmetic (tickwatch smoke test) |
| Haunted Tomb boulder roll (`BP_LS331_FallingBoulder`, steps #10) | LS331 | Spyro into the `BP_BoulderManager` box | not caught: the boulders near Spyro were idle or back in the pool at the origin (Capsule rotation change 0) | same | **code-confirmed, not measured**: the `Rolling` branch adds `RollRotation` (0, 10, 0) to `Capsule` per tick while its travel is `RollSpeed` (500) x dt, the bamboo barrel bug (`fixes/barrelspin.lua`); cosmetic. A retry that watches three boulders twice after standing in the manager box is queued (`20261213_022953_061`/`_187_awesome-pike-d5b0ec`) |

Read in the bytecode, not measured:

| Candidate | Verdict |
|---|---|
| Sunny Flight planes (`105_Plane`, steps #3) | the per-tick offsets run only after `Hit`: a shot-down plane's fall drifts faster. Cosmetic; flying planes move on a spline timeline |
| Evening Lake Moneybags lowering (`LS319LowerMoneybags`, steps #8) | **not a step**: the tick moves him 3 units once and then disables its own tick (ubergraph 10) |
| Breeze Harbor fan (`T_LS214_FanJump_2_Blueprint`, steps #6) | per-tick spin once `MissionAlert` (which takes arguments) switches it on; the jump does not use the rotation. Cosmetic |
| Spyro `FlyPitchInput -= 0.3` (steps #14) | only while diving near the ground, and the pitch axis event overwrites `FlyPitchInput` each frame, so it does not accumulate; `docs/findings/flight.md` measured flight speed as matching 30 FPS |
| Boss level 0.01 s looping timers (events #6) | **not a bug**: all four (`LS308`, `LS317`, `LS326`, `LS335`) drive `OnBattleStartCheck`, a poll for the battle to start |

Can't reach unattended (hand recordings or a later pass): the Haunted Tomb boulder roll until the queued retry reports, robot Gulp's fire worms and orb (steps #1, #2: a
boss fight), the flight levels' success spin (#4, #7: finishing a flight level), the Super Bonus Round saucer
sink (#13), the emitter respawns (events #1-#5: visual, need eyes or a particle count, as the charge dust
did), and the gem, key, orb, talisman and chest gem spins (#20: cosmetic, same kind as the windmill).

Hand recordings that would settle the rest (one take each, played at 30 and again at 320, or one take
replayed at both through the `level-replay` skill):

| Level | Start | What to do | Look for |
|---|---|---|---|
| Haunted Tomb (LS331) | the boulder corridor | walk into the boulder zone and let three or four boulders roll past | the boulders' spin against their travel (about 10x faster at 320) |
| Evening Lake (LS319) | Moneybags' rocket | ride the rocket to its destination | the camera circling (measured 15 vs 142 deg/s with the timeline started by hand) |
| Spyro 2 boss, robot Gulp | arena start | fight until the fire worms and the orb appear | how far and fast the worms and orb travel |
| Any Spyro 1 flight level | level start | finish it | the success spin's speed and length |
| Super Bonus Round (Spyro 3) | the saucer | play until the saucer sinks | how fast it sinks |

## Native frame-counted timers (`tools/Scan-NativeTimers.ps1`, 2026-12-19)

The two scanners above read bytecode, so native code is invisible to them. Spyro 3's native components
(`SP3_CharacterComponent` abilities, `SP3_SparxComponent`, `SP3_ProjLauncherComponent`) count their delays and
phases in whole frames, and their parameters sit in the Blueprint defaults, which AssetDump prints. The scanner
reads every asset whose name table mentions such a parameter (51 of 34,088 plugin assets, ~10 s), dumps them
(cached in `build\scan\native-dumps\`), and lists each duration with its model
`t(fps) = (ceil(T * fps) + 1) / fps` at 30 and 320 and the gap between them; per-frame steps (`m_thrustParams`)
are listed for reading; ability structs whose timing field keeps its native default (not in the asset) get the
measured default (`m_holdRange` (0.1, 0.175), `char-bentley.md`). Zero delays (often a feature that is off) rank last.

```powershell
tools\Scan-NativeTimers.ps1                # -> build\scan\native-timers.txt / .csv
tools\Scan-NativeTimers.ps1 -Only Bentley
```

**Recall: 6 of 6 shipped fixes** (143 rows on 44 assets). The model's gap matches what was measured: Agent 9's gun
8.8% (measured 9%), Sparx's shot 25% (25%).

| Shipped fix | Row | Parameter |
|---|---|---|
| Byrd flappy climb (`byrdjump.lua`) | 2 | `m_flappyJump.m_thrustParams (-1, 1, 5)`, a per-frame step |
| Sheila kick, Bentley club (`submelee.lua`) | 3, 4 | `m_melee.m_attacks[0].m_timeMax`, shortest phase 0.05 s: 0.1 at 30, 0.053 at 320 |
| Sparx shot (`sparxshot.lua`) | 11 | `m_attack.m_level[0].m_cycleDelay 0.12` |
| held jump (`subjump.lua`) | 14 | `m_jump.m_holdRange`, native default |
| Agent 9 gun (`sp3gun.lua`) | 29 | `DelayTimes (0, 0, 0.33)` |

Not measured yet, by rank: Mushroom Speedway Hunter jet `DelayTimes 0.025` (1), Agent 9's alternate gun
`DelayTimes 0.05` (6), Crazy Ed and Hunter `m_landTime 0.05` (7–9), Spyro's camera `m_centerToHoldTime 0.05` on
`BP_Base_Playable` (10), Sparx underwater (12), Bentley's boxing attacks and the Colossus yeti's
(`m_attack[i].m_timeMax`, 15–22), Crazy Ed and Hunter `m_jump.m_holdRange (0.1, 0.225)` (23–25), damage
invulnerability windows `m_damageTime` 0.35–0.75 on the sub-characters and Sparx-realm enemies (6–12% gaps).

## Offline triage of one target (`tools/Triage-Offline.ps1`)

The first step on a new level, character or report (`docs/process-review.md`): every detector's rows for one
target, plus the docs and properties that already name it, in one file. Seconds once the scanners' CSVs exist.

```powershell
tools\Triage-Offline.ps1 -Level LS332        # level Blueprints + every class its maps place or import
tools\Triage-Offline.ps1 -Class Bentley       # any asset or class path containing the text
tools\Triage-Offline.ps1 -Level LS305 -NoScan # reuse the last scanner CSVs
```

Output `build\triage\<target>.txt`: findings docs and properties that mention it, step rows, event rows, native
timer rows, and predicted stalls (onset under `-MaxCap`, default 360), each with the next step. LS332 lists the
falling rocks (step row 21), Agent 9's gun and held jump, and 14 predicted walkers.

## Checking a candidate

1. Read the code at the row's offset: `build\AssetDump\AssetDump.exe <file.uasset> --code --no-props` and find
   `<function>` / `<offset>`; read backwards to the block's condition to see whether it runs every tick or once.
2. Measure it at 30 and 320: the probe's `tickwatch` through `tools\tests\game\tickwatch.ps1` (In-game checks), a replay take (`level-replay` skill) or the animation test room
   (`tools/Test-EnemyAnims.ps1`) for notifies; a far actor ticks every 0.1 s, so stand next to it.
3. Fix it with the Blueprint hook recipe (CLAUDE.md), and add the asset to the scripts' `$known` list so the
   scanner keeps being checked against it.

## Limits

- Only Blueprint bytecode. Native code (the C++ `DragonSineMovementComponent`, the character movement
  component) is invisible except where a Blueprint hands it a clamped delta.
- No path conditions: a step inside a branch that runs once is reported like one that runs every tick (the
  state-write demotion catches the common case). Timeline updates do run every tick while the timeline plays.
- Interface and message calls on other actors are followed only by function name (second pass), so a name two
  unrelated Blueprints share is scanned in both.
- Anim Blueprint state machines and transition rules are not bytecode and are not scanned; montage
  `BranchingPoint` notifies fire exactly, which the evidence mentions but the score does not use.
- `spawn-per-distance` emitters are listed, not judged: spawning per unit moved is framerate-independent
  unless the emitter lives for one tick.
