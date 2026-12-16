# Replay world state: power-up gates and wandering NPCs (2026-12-13)

A level replay restores Spyro's input, the characters' start positions (`lib/actorstart.lua`) and broken
chests, but two things still made Zephyr takes play differently from their recordings even at 30 FPS:
the superflame gate stayed dark, and the cowleks wandered elsewhere. Both are now carried by the take.

## Power-up gates (Spyro 2): the spirit count

**Mechanism** (bytecode, `AbilityGate_Base`):
- A gate with `ActiveOnStart` false starts hidden, `AbilityState` 0.
- Its tick (0.1 s interval) runs `AbilityInactive`, which reads the game state's
  `get player inventory item count(WatchEnum)`; when the count reaches `WatchEnum_Value` it calls
  `Initialize_Ready` (state 1, lit). 2 = starting up, 3 = granted (lasts `AbilityTimer`).
- Every Spyro 2 gate watches `EIT_S2SpiritParticle` (24). Spirit particles (`BP_S2_SpiritParticle`) come
  from killed enemies (in Zephyr the Breezebuilder parrots 2–9) and call `add item to player inventory(24, 1)`
  → the game state's `Add Spirit Particle`.
- The count lives in the game state's `checkpoint save - s2 spirit particles`
  (`saveDataList[1].itemParamList.saveParams[1].paramValue`), is cleared on a level load and is outside the
  sublevels, so the replay's sublevel reload neither clears nor restores it.
- Spyro 3 gates are active on start; Spyro 1 has none. Nothing to restore there.

| Level | Gate | Count | Level | Gate | Count |
|---|---|---|---|---|---|
| LS202 | superfly | 10 | LS214 | superjump | 14 |
| LS203 | supercharge | 8 | LS215 | superflame | 20 |
| LS204 | superjump | 11 | LS216 | supercharge | 14 |
| LS205 | supercharge (ART_MASTER) | 18 | LS217 | superfly | 2 |
| LS206 | superflame | 11 | LS218 | invincible | 18 |
| LS207 | superflame | 14 | LS223 | superjump | 20 |
| LS211 | superfly (Enemy sublevel) | 15 | LS224 | ice breath | 21 |
| LS212 | invincible | 16 | LS225 | superfly-flame | 1 |
| LS213 | superflame (`AbilityGate_Superflame_2342`) | 2 | LS226 | supercharge | 15 |

**Why the replay left it dark:** the take starts with the parrots that were dead at recording time kept
dead, so a replay after a game restart (count 0) can never collect the particles the recording had.

**Fix (`lib/replaystate.lua`, config `REPLAY_WORLD_STATE`):** recording writes
`replay_<take>_state.txt` (`spirit=N`); a replay and a reset write that count back before and after the
sublevel reload (in-place write of the save param; fallback: clear + `Add Spirit Particle` N times), and
log the gates' states at play start. Measured (fact tests `20261213_000347_043`, `20261213_011833_381`):
count 0 → gate 0; write 2 → gate 1 within a gate tick; survives the reload; write 0 + reload → gate 0.
Replay of `LS213_20261119_151043` without the file: gate 0 at the end; with `spirit=2`: lit at play
start, granted (3) when the take walks through it.

Every gate uses the same count, so this covers superfly, supercharge, superjump, invincible and ice
breath too. A gate already used (granted and expired) is not a separate state to restore: it re-lights
from the same count.

## Wandering NPCs: requested moves fed back

**Where the randomness is:** cowleks (`BP_Cowlek_C`) wander through the `FalconEnemyState_Cowlek_Wander`
state (`MovementMode` 10, `EFalconMovementMode::Wander`). The steering is native in `FalconEnemyComponent`
(Wander turn/straight times, turn rate; offsets 0x170–0x1C0) and draws from the CRT `rand()`
(`api-ms-win-crt-utility`, per-thread state). There is no reflected seed, target or event to hook, and
`srand` would reseed every other `rand()` user on the game thread, so seeding was ruled out.

**What can be fed:** the wander writes the character movement component's `RequestedVelocity` and
`bHasRequestedVelocity` each frame (about 1650 units/s long, normalized by the CMC to walk speed), and the
CMC consumes them in the next frame's movement. Writing them after the AI and before the movement makes
the cowlek walk the recorded direction **with the game's own acceleration and walk speed**: the movement
under test is untouched, only the choice is replaced. Writing a request into a cowlek that is not in
Wander does nothing (it stays put), so only Wander frames are fed.

**`lib/npcmoves.lua` (config `REPLAY_NPC_MOVES`, a class list, `{ "BP_Cowlek_C" }`):**
- Recording writes `replay_<take>_npcmoves.csv`: per frame and character, its state, the flag and the request.
- A replay feeds each character in Wander the recorded request at the take's time. Takes recorded before
  this have no such file: the moves are derived from the recording's `_actors.csv` (velocity of the next
  frame × 30, fed only while walking below 80 units/s), which is what the proof below used.
- Log: `replay: npc moves: feeding N character(s) ... (recorded|derived)` and `frames fed: ...` at the end.

## Proof: `LS213_20261119_151043` (flame, superflame, charge cowleks)

`tools/tests/game/npcmoves_proof.ps1` (requests `20261213_013939_649`, `_776`, `_833`), `spirit=2` in all
runs. Gap = largest distance from the recording per cowlek (`Compare-ReplayActors.ps1 -Class Cowlek`).
The recording knocks cowleks back 5 times (c04 3, c05 2).

| Run | Feed | Gaps (units, 7 cowleks) | First > 5 units | Knockbacks | Gate at end |
|---|---|---|---|---|---|
| 30 FPS #1 | off | 575, 352, 317, 268, 265, 264, 238 | 0.07–1.93 s | 3 | granted |
| 30 FPS #2 | off | 553, 541, 526, 245, 238, 228, 137 | 0.07–1.93 s | 5 | granted |
| 30 FPS #1 | on | unhit 9–14 (c01 12.6, c02 10.0, c03 13.5, c06 9.1, c07 32); hit c04 41, c05 701 | unhit 1.8–3.5 s | 4 | granted |
| 30 FPS #2 | on | unhit about the same; c04 565 | | 1 | lit |
| uncapped | on | unhit 8–16, c07 27; hit c04 188, c05 226 | | 5 (c04 3, c05 2) | granted |

- **Unhit wanderers now repeat** to about 10–15 units (before: 137–575, parting within 2 s), at 30 FPS
  and uncapped. Their gaps still grow slowly after 2–3 s (the request is fed, not the position, so frame
  pacing noise accumulates); that is the replay's noise, not a wander choice.
- **Cowleks Spyro hits do not repeat reliably** (c04/c05): after a hit they leave Wander (knockback, flee,
  return), which is not fed, and a hit that lands a few units elsewhere sends them elsewhere. Knockbacks
  landed 5/5 uncapped, 4/5 and 1/5 in the two 30 FPS runs. c07 parts at 0.03 s in some runs (its first
  derived frame; probably the start placement).
- **The superflame happens** in every run with the state file (gate lit at play start; granted when the
  take passes it), and without it after a restart it never does.

## Open

- A take recorded with this code (real recorded requests rather than ones derived from velocity) has not
  been made; it should tighten the unhit gaps. Ask the user for one fresh Zephyr take at 30 FPS: kill two
  parrots (or have the gate lit), superflame, flame and charge cowleks, no deaths or menus.
- Feeding the flee/return states (`FleeFromPlayer` 3, `ReturnToOrigin` 8) would make hit cowleks repeat
  if their flee direction is random too; not measured.
- Other wanderers (fodder, birds) can be added to `REPLAY_NPC_MOVES` if they move by requested moves;
  not measured.

## Cloud Temples (LS224): a vase sunk into the ramp, invisible whirlwinds (2026-12-13)

Two problems the user saw watching `LS224_20261212_210309`, the ramp-beam take of the regression suite.
Both were measured with `tools/tests/game/ls224_world_facts.ps1`, using `tools/worldexp.lua`'s `props`.
`props` lists the chests near the vase relative to its placement, and each whirlwind's particle state.

**The vase: the chest reset's spawn mode.**
- The vase is `BP_S2_TreasureChest_MetalVase3_10482` in `LS224_design`, about 240 units ahead of the take's start.
- The save already has it broken, so `lib/chestreset.lua` spawns a fresh one at the broken actor's transform after
  every reload, the first replay after a restart included.
- That spawn used `AdjustIfPossibleButAlwaysSpawn`. The vase overlaps the ramp, so the engine moved it **17.6 units
  down** into the ramp, the same on every respawn. The vase beside it (`MetalVase4_11454`) moved 0.3.
- The spawn now uses `AlwaysSpawn` (1), which puts the fresh vase exactly where the level places its own.
- Measured over three reload rounds (tests `20261213_215739_053`, then `20261213_220114_931` with the fix):

  | Vase | Placed z | Respawned z, before | Respawned z, with the fix |
  |---|---|---|---|
  | MetalVase3 | -0.0 | -17.6 | -0.0 |
  | MetalVase4 | -0.0 | +0.3 | -0.0 |

**The whirlwinds: a level-start handler the reload never calls.**
- `BP_Whirlwind`'s `ReceiveBeginPlay` binds `Begin` to the game state's `OnPlayerReady`.
- `Begin` (bytecode at 11396 → 7802 → 7636) clears `Inactive` for a saved whirlwind, sets the spin, and, when not
  `Inactive`, calls `ParticleSystem.Activate(true)`. That is the only place the particles are activated.
- A sublevel reload never broadcasts `OnPlayerReady`. So the reloaded whirlwind's capsule still lifted Spyro, but
  its particles stayed off.
- Fix: `lib/playerready.lua` calls the reloaded whirlwinds' `Begin` (`playerready.STARTERS`). The unit test is
  `tools/tests/playerready_test.lua`.
- In game, every reload logs "4 other level-start actor(s) started". All three active whirlwinds have their
  particles active after each reload. `BP_Whirlwind_542` stays `Inactive`, as on a fresh level.

**Clip (30 FPS, both fixes, test `20261214_002551_261`).** The files are in
`build\gametest\done\20261214_002551_261_nifty-cori-af75ca\`: `LS224_20261212_210309_cap30.mp4` and its sheets
`.sheet.jpg`, `.vase_whirlwind.jpg` and `.whirlwind.jpg`.
- 0.2–0.8 s: both vases stand upright on the ramp.
- 4.9–6.1 s: the whirlwind lifts Spyro with its blue particles around him.
- There is no clip with the fixes off to set beside it. The whirlwind's particle state is proven by the
  measurement above, not by the picture.

**Other level-start handlers.** 179 Blueprints bind a handler to `OnPlayerReady`, 22 of them in LS224's reloaded
sublevels (list in `onplayerready-handlers.md`). Calling them all blindly started a cinematic
before (see `docs/probe.md`), so each has to be added to `STARTERS` deliberately, once a replay shows it matters.

## The reset before a recording in Spyro 3 hubs and boss arenas (logged 2026-12-13, fixed 2026-12-14)

Both were hit by hand at 30 FPS on 2026-12-13 with `REPLAY_RESET_BEFORE_RECORD` (Home →
`startRecordAfterReset` in `tools/replay.lua`). The main game's `UE4SS.log` covers both, from 18:31:07 to 18:31:54.
The video is `build\video\scorch_30fps_hand.mp4` (trimmed copy `.trim.mp4`, contact sheet `.sheet.jpg`) in the
main checkout.

**1. LS319 Evening Lake hub: Spyro dropped into a black void, "never settled on the start spot".**
- The reset streamed out `LS319_Enemy` and `LS319_design` (level offset 300000,-300000) and streamed them back in.
- It took **12.1 s** instead of the usual ~1 s.
- While it ran, the game loaded Scorch's Pit:
  - the hooks on Sheila (`BP_Sheila_SP3NPC_Buzz`) and Buzz (`BP_CBS3002_Buzz2`, `_LS326`) registered at 18:31:19.5;
  - the probe's `camlevel` went LS319 → LS326 at 18:31:19.7.
- Spyro was meanwhile in the air, held in `Flying` mode for 1.2 s, then falling (`seg 3`: 7.4 s in the air, 3312 units
  sideways).
- The settle phase teleported him to the LS319 spot, but there was no floor there. After `SETTLE_MAX` it ended the reset
  with "aborted: never settled on the start spot", at 18:31:25.9.
- The contact sheet at 33.5 s shows Spyro falling against black. At 46.9 s he is in Scorch's Pit with Bentley's
  intro text box.
- Likely cause, not checked: the hub's `LS319_design` holds the actors that keep the hub's own streaming in step (level
  streaming volumes, the transport/portal logic). With it streamed out, the game began loading the boss level and
  dropped the hub's art under Spyro.
- To check next:
  - which of the hub's streaming volumes and portal actors live in `design` (`AssetDump` on `LS319_design.umap`);
  - whether the art sublevels (`LS319_Art01`–`03`, `ART_MASTER`) were still loaded after the reload
    (`levels`/`dumpstate`).
- Spyro 1 and 2 hubs have never shown this. Their reloads take about 1 s.

**2. LS326 Scorch's Pit, in the middle of the boss fight: the reset broke the scripted fight.**
- The reload itself worked: `LS326_Enemy` and `LS326_design` (offset 0,300000) took 1.0 s, settled, "done". Recording
  started at 18:31:44.7.
- It reset the arena to its level-start state, which is not the state the fight was in. The sheet shows Scorch and
  Bentley in the arena at 60.3 s and an empty arena at 73.7 s.
- The take `LS326_20261213_183144` (10.0 s, 302 frames) is useless.
- Neither the PlayerReady pass nor the chest pass found anything: 0 selectors, 0 dialogue actors, 0 chests. So nothing
  restarted the boss's scripted sequence. Its start is driven by the level entry (intro IGC, then the fight's mission
  actor), and a sublevel reload never replays that entry.
- A boss arena probably cannot be reset by reloading its sublevels. Options:
  - for boss levels, start the take from the level entry (travel to the level, record from the end of the intro);
  - or record without the reset there (a `REPLAY_RESET_BEFORE_RECORD` exception list, or a key that records without it).
  Either way, a replay of such a take has to start the same way.
- The full list of boss levels comes from `levels.lua`. Gulp and Buzz takes exist already (`npc-stalls.md`,
  `buzz-charge-run.md`), so check how those were recorded.

**Fixed 2026-12-14 (`lib/levelreset.lua`; tests `lua tools\tests\levelreset_test.lua` and, in game,
`tools/tests/game/s3_reset_fix.ps1`).**

What the 2026-12-14 fact-finding showed:
- **LS319:** from the same spot, in a copy whose airship was not active, the reset worked: the sublevels
  were back in 1.7 s and it recorded a 27.5 s take (`s3_reset_streams.ps1`). No art sublevel unloaded, and
  no other level loaded.
- **The hub's two airship controllers** (`BP_AirshipController_C`, trigger sphere radius 100) are in
  `LS319_Transport`. `BP_AirshipController1` is at (-1813, 731, 242), 190 units from the spot Home was
  pressed on. `BP_AirshipController2_178` (`Destination` LS326, with the Scorch intro movie) is at
  (-1114, 805, 203).
- **The cause in the hand run, most likely:** the clip shows Spyro beside the airship's sparkle, and the game
  travelled to LS326 during the reload. So the reset set off the airship trip. This was not reproduced:
  that copy's airship took nobody anywhere.
- **LS326:** travelling into the arena Spyro already stands in re-enters it in full: the intro cutscene,
  Bentley's five text boxes, then Zoe and the stand-in `BP_CPS1999_Playable_C` back
  (`s3_boss_reentry.ps1`).

What changed:
- **Boss arenas** (`levelreset.BOSS_ARENAS`: the 13 boss levels above, without the LS338 throne room) are
  reset by travel into the same level and `lib/settle.lua`. The settle is the check behind the `settle`
  command, moved into a module. It skips the intro and the text boxes the way a player does.
  - This applies to Home, PgUp and replays alike.
  - After such a re-entry, the player-ready call, the chest respawn and actorstart's removal of characters
    "absent at the take's start" are all skipped: the level ran its own start.
  - The removal is skipped because the first proof run's replay matched characters by instance name.
    `BP_CPS1999_Playable_C_3` did not match, so it was removed, and Spyro's pawn went with it.
- **A sublevel reload that ends in another level** aborts the run at once with "the game left X for Y
  during the reset", instead of "never settled on the start spot".
- **Home is refused while Spyro overlaps a portal or airship trigger** (`levelreset.transportOverlap`: one
  `FindAllOf` per transport class, on the key press only).

Proof:
- **LS326, `20261214_051140_561`:**
  - Home 15 s into the fight re-entered the arena in 16.4 s (10 skip presses). Scorch, Bentley, Zoe and the
    stand-in were back, and it recorded `LS326_20261214_060618` (8.5 s).
  - Its 30 FPS replay re-entered the same way (17.5 s), put 3 of 4 characters where the recording started
    them, and completed at 30.0 FPS.
- **LS319, `20261214_051140_662`:**
  - On `BP_AirshipController1`, `transportOverlap` named `LS319_BalloonPoint`, and Home logged "Spyro is
    inside LS319_BalloonPoint's trigger ... Not recording" with no reset started.
  - At the 2026-12-13 spot nothing overlaps, and the reset runs as usual.

Still open: a boss take's fight starts about 16–18 s after the re-entry. The settle's skip presses are 1 s
apart, so the fight's script may not stand at exactly the same point in every run. Compare the actor
traces of a longer take before trusting a boss replay to the frame.
