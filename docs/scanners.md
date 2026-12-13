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

**Steps: 11 of 11 known cases found** (245 rows on 165 assets).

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

## New candidates (not yet measured)

Steps, best row per asset, known cases left out. Rows 3, 6, 18 and 19 were read in the bytecode around the
offset; the rest are as the scanner reports them (the literal steps are visible in the evidence itself). None
has been measured in game yet.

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
| 18 | `/GameplayCommon/.../S3RocketTransporter` | `SpringArm_0` yaw + 0.5 per `Timeline_0_0__UpdateFunc` | **the balloon camera bug in the Spyro 3 rocket transporter; `fixes/balloon.lua` does not cover it** |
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
| 6 | `/LS308_BuzzsDungeon`, `/LS317_SpikesArena`, `/LS326_ScorchsPit`, `/LS335_SorceressLair` level Blueprints | a looping 0.01 s timer: runs once per frame up to 100 FPS, so whatever it drives runs 3x more often at 100+ FPS than at 30 |
| 7 | `/CharacterCommon/BaseClasses/BP_Base_Fodder` | looping 0.03 s timer (every fodder creature) |

The `delay-under-frame` rows (71) are mostly `Delay(0.01 .. 0.03)` used as "wait a frame"; they matter only
where the wait gates something that also moves.

## Checking a candidate

1. Read the code at the row's offset: `build\AssetDump\AssetDump.exe <file.uasset> --code --no-props` and find
   `<function>` / `<offset>`; read backwards to the block's condition to see whether it runs every tick or once.
2. Measure it at 30 and 320 the usual way: a replay take (`level-replay` skill) or the animation test room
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
