# Multiplayer spike: several test players in one game (2026-12-13)

Idea (the user's): run several independent "players" inside one game instance, like local multiplayer, each in
its own small boss or minigame arena with a few AI, so several tests run at once, possibly all at 320 FPS,
instead of one test per game process.

**Answer: no-go.** IN_GAME_SUMMARY

## The structural catch

One engine has one game thread, and the game thread (with the render thread right behind it) is the limit: a light
Spyro 1 level stands at ~320–400 FPS uncapped with vsync off, 2.9–3.1 ms of game-thread CPU a frame
(`docs/findings/frame-rate-ceiling.md`, "Per level"). N arenas in one process all tick on that thread, and their
frame is shared, so every arena runs at the one framerate 1000 / T(N) ms. N processes get N game threads on
separate cores. One engine only wins if most of a frame is fixed overhead shared by all arenas and each extra
arena adds little.

## Offline: how bosses and minigames find the player

`tools/tests/game/mpspike_scan.ps1` (offline, ~3 min; writes `build\mpspike\scan.txt`).

**Blueprint lookups.** Every cooked asset that imports `GameplayStatics.GetPlayerCharacter/Pawn/Controller/
CameraManager`, disassembled with `AssetDump --code`:

| set | assets calling GetPlayer* | calls | index constant 0 | other index |
|---|---|---|---|---|
| all assets | 737 | 3351 | 3349 | 2 |
| boss assets (`Characters/Boss`, boss level maps) | 41 | 238 | 238 | 0 |
| minigame assets (classes the defeat matrix names) | 28 of 67 | 288 | 288 | 0 |

The two exceptions are HUD timer components (`BP_HudTimerComponent`, `BP_HudTimerUpperRightComponent`) that take
a player index variable. By function: GetPlayerCharacter 2398, GetPlayerController 603, GetPlayerPawn 186,
GetPlayerCameraManager 164. The minigame controllers among them: flight stages (60 calls), Hunter's races,
skateboard races, Trolly, hockey, the Sparx/Agent 9 controllers, the sub, the saucer and manta rides.

**Native targeting.** Bosses and enemies run the game's native state machine: a `FalconEnemyComponent`
(`InitalStateName`) and one `FalconEnemyStateComponent` per state, each with `Triggers` whose `TriggerType` is a
bit mask of `EFalconTriggerType` (bit order as the names sit in the exe: Timer 0, DistanceLessThan 1, ...,
ReceivedDamage 6, CollisionVolume 11, CollisionVolumeExit 12, ..., BlueprintFunction 27; checked against Gulp's
`ReceivedDamage` global trigger = 64 and `Timer + BlueprintFunction` = 0x8000001). Distance, volume and sight
triggers name a target, `EFalconTargetType` Player / Target / Myself / Origin / Waypoint. **"Player" has no
index.** Across the 25 boss classes, 92 of 592 trigger conditions read "the player" this way (or `PlayerHurt`).

**What starts each boss fight** (the user: Spyro 2 and 3 bosses wait until Spyro walks or charges forward):

| boss | level | start condition | an extra player in its own copy could start it? |
|---|---|---|---|
| Toasty | LS106 | `Idle1` → `DistanceLessThan(Player, 350)` → `Flee1` (native) | TOASTY_RESULT |
| Dr Shemp | LS112 | `Start1` → `CollisionVolume(Player)` (native) | no, if "Player" is player 0 (as Toasty shows) |
| Blowhard | LS118 | `P1_Float` → `DistanceLessThan(Player, 400)` | same |
| Metalhead | LS124 | `Idle` → `DistanceLessThan(Player, 1300)` | same |
| Jacques | LS130 | `Idle` → `DistanceLessThan(Player, 700)` | same |
| Gnasty Gnorc | LS134 | `IdleWait` → timer 4 s → `Idle`, then distance states | same |
| Crush | LS208 | `Idle` → timer 3 s → `TheatricRoar1` (the next hops not traced) | not traced |
| Gulp | LS219 | `StartWait` → `CollisionVolumeExit(Player, BattleStartTriggerBox)` (the placed instance's override in `LS219_Enemy`) | same as Toasty |
| Ripto | LS227 | `P1_Start` has no data trigger: the level's mission (`MissionStart`/`MissionForceStart` events) starts him | no: the mission is the level's |
| Buzz, Spike, Scorch, Sorceress | LS308, LS317, LS326, LS335 | the level Blueprint polls every 0.01 s: `IsIntroDone()` (Sheila/the companion in `QuestActive`) AND `IsPlayerMoving()`, which is `GetPlayerPawn(this, 0)` cast to `SpyroCharacter` with velocity² > 25; then `NotifyBattleStarted` on the boss and the companion | **no**: every copy of the level polls player 0's velocity, so player 0 moving starts every copy's fight at once and an extra player starts none |

So the start of every Spyro 3 fight, and the targeting of every boss, reads player 0. Extra players can't each
have their own boss without patching: the 238 boss Blueprint calls (hookable from Lua only per call site, or by
rewriting the Blueprints' bytecode), the four Spyro 3 level scripts' `InitPlayable`, and the native "Player"
target of the state machine, which would need a native patch of the trigger evaluation (C++ or a code patch in
the exe). On top of that, the HUD, camera manager and boss bar are fetched through `GetPlayerController(0)`.

## In game

IN_GAME_SECTION

## Files

- `tools/tests/game/mpspike.ps1` + `mpspike.lua`: the game test (queue `-Exclusive -Main -Level LS106`).
- `tools/tests/game/mpspike_scan.ps1`: the offline census and boss start conditions.
