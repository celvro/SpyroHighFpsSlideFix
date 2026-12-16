# Multiplayer spike: several test players in one game (2026-12-13)

Idea (the user's): run several independent "players" inside one game instance, like local multiplayer, each in
its own small boss or minigame arena with a few AI, so several tests run at once, possibly all at 320 FPS,
instead of one test per game process.

**Answer: no-go.** Two walls, either one enough:

- **Everything finds player 0.** 3349 of 3351 Blueprint `GetPlayer*` calls hard-code index 0, including all 238
  in the boss Blueprints and all 288 in the minigame controllers; the native enemy state machine's `Player` target
  has no index at all; and every Spyro 3 boss fight starts when player 0 moves, in every copy of the level at once.
  An extra player can't have its own boss or minigame without patching Blueprints, level scripts and native code.
- **One frame is shared.** A light boss level (LS106) already takes 2.39 ms a frame, so at 320 FPS all the extra
  arenas together may add 0.74 ms; and to beat separate game processes at all, each extra arena (level copy, its
  player, its fight) must cost under ~0.63 ms, a quarter of that level's whole frame.

What an extra player and an extra level copy really cost was to be measured by a second game test (request
`20261213_232611_718_agent-a58ee3f10900fc3ef`). It waited behind higher-priority framerate work, and was taken out
of the queue unrun on 2026-12-14 once the first wall had decided the no-go (first run: see "In game"). Its numbers
would only have said how far short the second wall falls; the first one stands either way. `mpspike.ps1` still
runs it if the question comes back.

## The structural catch

One engine has one game thread, and the game thread (with the render thread right behind it) is the limit. N
arenas in one process all tick on that thread and share its frame, so every arena runs at the one framerate
1000 / T(N) ms. N processes get N game threads on separate cores. One engine only wins if most of a frame is fixed
overhead shared by all arenas and each extra arena adds little.

**The bar an extra arena must clear**, from what is already measured:

- **The base frame.** Toasty's level (LS106, Spyro 1's first boss, a small arena) standing at the start, uncapped,
  vsync off, probe in `mode off`, fix mod on: **~2.39 ms a frame, ~420 FPS** (390–446 over 13 windows of 6 s with
  nothing changed: the noise of one window is about ±7%, ±0.16 ms). Game thread 1.86–2.22 ms of CPU a frame, render
  thread 2.1–2.4 ms (first run below).
- **"All at 320 FPS"** needs T(N) ≤ 3.125 ms, so all the extra arenas together may add 0.74 ms: 0.74, 0.37 and
  0.25 ms each for 2, 3 and 4 arenas.
- **Separate processes** (`docs/multicopy.md`, LS102, each game uncapped): each game keeps 0.79 of its lone
  framerate with 2 games, 0.65 with 3, 0.55 with 4, 0.49 with 5. One engine beats that only if each extra arena
  (its level copy, its player, its fight) costs less than T1 × (1/r − 1)/(N − 1) = **~0.63 ms** for any N from 2
  to 5 (0.63, 0.64, 0.65, 0.62), a quarter of a light level's whole frame.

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
skateboard races, Trolly, hockey, the Sparx and Agent 9 controllers, the sub, the saucer and manta rides. The
other 39 minigame classes make no such call themselves (overlaps, or the level's mission and quest actors drive
them; not traced).

**Native targeting.** Bosses and enemies run the game's native state machine: a `FalconEnemyComponent`
(`InitalStateName`) and one `FalconEnemyStateComponent` per state, each with `Triggers` whose `TriggerType` is a
bit mask of `EFalconTriggerType` (bit order as the names sit in the exe: Timer 0, DistanceLessThan 1, ...,
ReceivedDamage 6, CollisionVolume 11, CollisionVolumeExit 12, ..., BlueprintFunction 27; checked against Gulp's
`ReceivedDamage` global trigger = 64 and `Timer + BlueprintFunction` = 0x8000001). Distance, volume and sight
triggers name a target, `EFalconTargetType` Player / Target / Myself / Origin / Waypoint. **"Player" has no
index.** Across the 25 boss classes, 92 of 592 trigger conditions read "the player" this way (or `PlayerHurt`).
The exe also has a single `PlayerCharacter` / `PlayerCharacterOverride` / `RespawnAndPosessPlayerCharacter`.

**What starts each boss fight** (the user, 2026-12-13: Spyro 2 and 3 bosses wait until Spyro walks or charges
forward):

| boss | level | start condition | could an extra player start it in its own copy? |
|---|---|---|---|
| Toasty | LS106 | `Idle1` → `DistanceLessThan(Player, 350)` → `Flee1` (native) | no, if the native `Player` is player 0 (the second run, not run, would check it: an extra player walked up to a copy's Toasty) |
| Dr Shemp | LS112 | `Start1` → `CollisionVolume(Player)` (native) | as Toasty |
| Blowhard | LS118 | `P1_Float` → `DistanceLessThan(Player, 400)` | as Toasty |
| Metalhead | LS124 | `Idle` → `DistanceLessThan(Player, 1300)` | as Toasty |
| Jacques | LS130 | `Idle` → `DistanceLessThan(Player, 700)` | as Toasty |
| Gnasty Gnorc | LS134 | `IdleWait` → timer 4 s → `Idle`, then distance states | as Toasty |
| Crush | LS208 | `Idle` → timer 3 s → `TheatricRoar1` → `TheatricRoar2` → `Idle`: he roars in a loop; the chase is started from Blueprint (`TriggerChaseState`), not traced | not traced |
| Gulp | LS219 | `StartWait` → `CollisionVolumeExit(Player, BattleStartTriggerBox)` (the placed instance's override in `LS219_Enemy`); his own `HasStartedFight` reads a flag set when that state exits | as Toasty |
| Ripto | LS227 | `P1_Start` has no data trigger: the level's mission (`MissionStart`/`MissionForceStart`) starts him | no: the mission is the level's |
| Buzz, Spike, Scorch, Sorceress | LS308, LS317, LS326, LS335 | the level Blueprint polls every 0.01 s: `IsIntroDone()` (Sheila or the companion in `QuestActive`) AND `IsPlayerMoving()`, which is `GetPlayerPawn(this, 0)` cast to `SpyroCharacter` with velocity² > 25; then `NotifyBattleStarted` on the boss and the companion | **no**: every copy of the level polls player 0's velocity, so player 0 moving starts every copy's fight at once and an extra player starts none |

So the start of every Spyro 3 fight, and the targeting of every boss, reads player 0. Extra players can't each
have their own boss without patching: the 238 boss Blueprint calls (hookable from Lua only per call site, or by
rewriting the Blueprints' bytecode), the four Spyro 3 level scripts' `InitPlayable`, and the native "Player"
target of the state machine, which needs a native patch of the trigger evaluation (C++ or a code patch in the
exe). The HUD, the camera manager and the boss bar are fetched through `GetPlayerController(0)` as well. And the
game slows far actors to a 0.1 s tick by their distance from Spyro (`docs/findings/bamboo-barrels.md`), so a copy
far from player 0 would run its AI at 10 Hz unless that is patched too (the second run, not run, reads each copy's tick intervals).

## In game

`tools/tests/game/mpspike.ps1` + `mpspike.lua`, queued `-Exclusive -Main -Level LS106 -Priority 150`. The Lua is
loaded into the probe through `eval` and kept in `_G`; each step is one `eval`. Per 6 s window: the game's FPS
(the probe's frame counter between two pings), CPU ms per frame of the game thread (the first thread), the render
thread (the busiest other one) and the process, and the CPU every other process used (game copies loading ahead,
other sessions).

**First run (2026-12-13 23:20, request `20261213_225745_399`): no data on players or copies.** The module was
loaded, but into `eval`'s own environment table, which is thrown away after each call (`lib/cmd.lua` runs each
eval chunk with a fresh `setmetatable({...}, {__index = _G})`), so every later call found no `MPSPIKE`. Fixed by
assigning `_G.MPSPIKE`. Its 13 windows all measured the same unchanged level, which gives the base frame and the
noise above.

**Second run (queued 2026-12-13 23:26 at priority 150, request `20261213_232611_718_agent-a58ee3f10900fc3ef`;
taken out of the queue unrun on 2026-12-14, after the no-go).** Queued again, its output lands in
`build\gametest\done\<id>\output.txt`, with a table at the end. What it measures, in order:

| step | what changes | answers |
|---|---|---|
| `base`, `paused`, `base-b` | `SetGamePaused` on and off | the frame's fixed part: what is left with the world stopped (Slate, drawing, UE4SS) |
| `extra1..3` | `CreatePlayer(world, 1..3, true)` | own PlayerController and a Spyro pawn per player? split screen off (`bUseSplitscreen=False` in the pak, each extra local player's viewport size is printed: 0x0 means only player 0 draws); cost per player |
| `extra3-moving`, `-b` | the three extra pawns walk circles (`AddMovementInput` per frame) | do they move (positions printed), and the cost of moving players |
| `base2` | all removed (`RemovePlayer`) | back to base? |
| `inst1`, `inst2`, `inst2-b` | 1, then 2 copies of LS106's gameplay sublevels (`LoadLevelInstance`, which UE 4.19 has; the game itself streams every level as such instances), 300 000 units apart in X; Music, SFX, Voice, Cinematics, Lighting and Transport left out | cost per idle arena copy; who ticks in each copy (`GetActorTickInterval` per character) |
| `inst2+extra@boss1` | an extra player put 700 units from copy 1's Toasty and walked at him | does a second player start that copy's fight? (each Toasty's state name, before and after) |
| `inst2+fight0` | player 0 walked up to the original Toasty | the cost of an active fight |
| `fight0-only` | the extra player removed, the copies unloaded | one arena, fight on |

## The projection

Frame time with N arenas in one engine: T(N) = T1 + (N - 1) x dA, with T1 = 2.39 ms (LS106 standing) and dA what
one more arena adds (its level copy, its player, its fight active). Every arena runs at 1000 / T(N). Separate
processes: 0.79, 0.65 and 0.55 of the lone framerate (419 FPS here) for 2, 3 and 4 games (`docs/multicopy.md`).

| FPS per arena | dA 0.3 ms | dA 0.6 ms | dA 1.0 ms | dA 2.0 ms | separate processes |
|---|---|---|---|---|---|
| 2 arenas | 372 | 334 | 295 | 228 | ~331 |
| 3 arenas | 334 | 279 | 228 | 156 | ~272 |
| 4 arenas | 304 | 239 | 186 | 119 | ~230 |

- **All at 320 holds only up to dA 0.74 ms for 2 arenas, 0.37 for 3 and 0.25 for 4.**
- **What dA might be (not measured).** A light and a heavy level differ by about 1 ms of game thread: 1.9–2.2 ms
  here, ~2.4 ms in Stone Hill, 3.2–3.5 ms in LS305 (`docs/findings/frame-rate-ceiling.md`). A copy of a boss
  arena is a small level's content plus a second Spyro with its camera and an active fight; its players would
  also run without the fix mod, which acts on player 0 only. So dA is plausibly 0.3–1 ms: around the break-even
  with separate processes, never far ahead, and short of 320 past two arenas. The second run (not run) would
  measure it.
- Even a win here is bounded: it gives back at most what separate processes lose to sharing the CPU (~20% at two
  games), at the price of the patching above.

## Files

- `tools/tests/game/mpspike.ps1` + `mpspike.lua`: the game test (queue `-Exclusive -Main -Level LS106`).
- `tools/tests/game/mpspike_scan.ps1`: the offline census and boss start conditions.
