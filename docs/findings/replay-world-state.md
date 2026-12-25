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

- **After merging main, with the general NPC rule** (2026-12-16, feed on): two 30 FPS runs, unhit 9-16 (c07 28-30), 6 and 5
  knockbacks; ten runs at 218-236 FPS, the unhit ones walk as far as at 30 FPS, except c03 in the runs that take another
  course (`npc-stalls.md`, "Cowlek 03").
- **Unhit wanderers now repeat** to about 10–15 units (before: 137–575, parting within 2 s), at 30 FPS
  and uncapped. Their gaps still grow slowly after 2–3 s (the request is fed, not the position, so frame
  pacing noise accumulates); that is the replay's noise, not a wander choice.
- **Cowleks Spyro hits do not repeat reliably** (c04/c05): after a hit they leave Wander (knockback, flee,
  return), which is not fed, and a hit that lands a few units elsewhere sends them elsewhere. Knockbacks
  landed 5/5 uncapped, 4/5 and 1/5 in the two 30 FPS runs. c07 parts at 0.03 s in some runs (its first
  derived frame; probably the start placement).
- **The superflame happens** in every run with the state file (gate lit at play start; granted when the
  take passes it), and without it after a restart it never does.

## Random state choices, and every character with random AI (2026-12-13)

**The second kind of randomness.** The cowleks' randomness is their Wander steering. The Seashell Shore
diving duck (`BP_CFS3339_DivingDuck_C`) has another kind: its states' triggers set `bChooseRandomNextState`.
After 3.333 s of `State_FodderIdle` it draws Idle 25, Idle_Alt 25 or Wander 50 (an Idle draw re-enters
Idle). After 1.701 s of Wander it draws again from the same set. So whether and when it walks off is a draw
every 3.3 s. In the 13.1 s regression take, 30 FPS runs sent Duck_02 off at 1.9, 5.2 or 11.4 s, or not
at all, and the fixed `diving-duck` entry FAILed on such a run (`npc-stalls.md`). This is the same CRT
`rand()` as the wander, but feeding the moves cannot fix it: the draw decides whether there is a move at all.

**Every character with random AI** (`tools/Scan-RandomStates.ps1`, ~6.5 min over all 1438 Blueprints that
name `FalconEnemyStateComponent`; characters also live in level plugins, like the cowlek in
`Levels\LS213_Zephyr`). It writes `lib/randomstates.lua` (generated, committed) and
`build\scan\random-states.txt`:
- 141 classes with a random state choice (169 triggers). In 43 of them the draw chooses between moving and
  standing, or between routes: fodder Idle/Wander (duckling, slug, rabbit, kiwi, turtle, beetle, the diving
  duck, ...), Spyro 2's ladybug, snakes, pigs and peacocks, patrol-or-idle (ice-pick and Pyradama rhynocs,
  gardener, bomb tosser, scorpions, giant crab, mosquito, flying beaver), alternative routes (ninja rhynoc
  MoveTo/MoveToAlt, Scorch's MoveCW/CCW, vulture and shark patrols, the tractor and bear rides, Spyro 1's
  gnorc sentry). The other 98 only draw idle variants, which shift when the next move or attack starts.
- 25 classes with a Wander state, including every fodder class through `BP_Base_Fodder_C`.
- The list for the defeat matrix: `side-session-notes\...\random-ai-characters.md`.

**Fed back** (`lib/npcmoves.lua`, config `REPLAY_RANDOM_AI`, on by default): every character whose class
chain is in the table is recorded with the take, with one more column per row:
- `sn`: the state's own name (`GetStateName`, which the triggers choose by).
- `k`: an entry counter. In a state that holds a random trigger, a re-entry is seen as its
  `GetCurrentStateTime` going back, since an Idle-to-Idle draw changes no component.

In a replay, each state entry the character makes is paired in order with the recording's next entry from
the same state (time drift does not matter; a non-random change such as a hit, Alert or the player coming
close resyncs it within 1.5 s). When the pair drew different options of one random trigger, the character
is put into the recording's choice at once (`FalconEnemyComponent.BP_ChangeState_StateComponent`, forced).
The request the drawn state's AI already wrote for that frame is cleared. Otherwise a Wander draw moved
the duck for one frame, a counted start at 30 FPS. Only the outcome of the draw is fed, never when a
trigger fires, so the AI's timing at each framerate stays the game's own.

The wander moves are fed as before, with two changes:
- The request's length is rescaled to the frame time, as the AI's own is (walk speed over frame time:
  2,001 at 30 FPS, 13,700-20,100 at ~250), so it changes every frame at a high cap and npcwalk's
  live-request test still sees the move.
- **Not for a walker npcwalk steers the whole way.** Both mods run once a frame from `LoopInGameThreadAfterFrames`, and
  the fix mod loads first (alphabetically; neither is in `mods.txt`). npcwalk corrects the walk for the AI's own
  request, and the feed would then swap in another direction.
  - With the wander fed at ~200 FPS, the duck was at 20-51 units/s after 0.5 s and topped out at 49-67. With it not
    fed, it was at 43-51 units/s and reached 67 every time; 30 FPS gives 43-54.
  - npcwalk lets go of a walker once it is at speed, unless its acceleration cannot win a frame's rounding back
    (`MaxAcceleration * dt^2` under half a step). Only those are left unfed: above 80 FPS for the duck, 362 for a cowlek.
    The first version (2026-12-13) stopped at npcwalk's own cap, 181 FPS for a cowlek, which would have let the cowleks
    wander freely again in every uncapped run.
  - The choices are still fed to all of them, so moves start at the recorded times; only the walk's direction is the AI's.
  - Making the probe load before the fix mod would remove the conflict, but it would change what every
    probe tracker reads (Spyro's velocity before the fix mod's writes), so it was not done.

Log: `replay: npc moves: Duck_02 chose Idle_Alt at 5.18 s, fed the take's Idle` (the first 20 per run),
and the end-of-run summary gives the number of choices per character.

**Offline:** `lua tools\tests\npcmoves_test.lua` models the duck's AI (seeded draws, re-entries, Wander
requests), records it at 30 FPS and replays it at 30 and ~320 with other seeds:
- Every entry matches, including with the replay's timers 0.3 s apart.
- No request is left after a fed choice, and fed requests change from frame to frame at 320.
- An Alert is never forced or undone.
- With the feed switched off, it reports 34 failures.

**In game:** take `LS305_20261213_194518` (25.3 s, `npcwalk_take.ps1 LS305,DivingDuck_C,700,25,0`, Spyro
700 units from Duck_02). The recording sends Duck_02 off at 8.47, 13.60 and 22.10 s. Replays with the
fed choices (requests `20261213_193830_784`, `195010_291`):

| run | Duck_02 walks off at |
|---|---|
| 30 FPS (two runs) | 8.70 / 13.87 / 22.44 and 8.72 / 13.89 / 22.49 |
| ~200 FPS (six runs) | 8.53-8.57 / 13.60-13.64 / 21.99-22.02, every run |

The 30 FPS runs' AI timers run ~0.25 s behind the recording's from the start, and the pairing absorbs
that. In the same runs, about 20 other characters had choices fed: sailor, swimming and seashell rhynocs,
and the octopus (2-7 a run each). Five more runs since (smoothed steering, then the cap) also put Duck_02 off at 8.5 / 13.6 / 22.0 s, 16 of 16 in all. Regression `diving-duck` on this take: fixed PASS (Duck_02 at 8.54 / 13.62 / 21.98 s, t90 0.64 / 0.63 / 0.97; request `20261213_202428_642`), fix off FAIL (no walk; `202428_789`). Before the in-order pairing and the request clearing, two 30 FPS runs
still went their own way (Duck_02 at 1.92 / 5.32 / 8.72 / 13.88 / 19.02 and at 5.32 / 21.55).
## Open

- A take recorded with this code (real recorded requests rather than ones derived from velocity) has not
  been made; it should tighten the unhit gaps. Ask the user for one fresh Zephyr take at 30 FPS: kill two
  parrots (or have the gate lit), superflame, flame and charge cowleks, no deaths or menus.
- Feeding the flee/return states (`FleeFromPlayer` 3, `ReturnToOrigin` 8) would make hit cowleks repeat
  if their flee direction is random too; not measured.
- Other wanderers: done 2026-12-13, every class with a Wander state or a random state choice is fed (section above).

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

## Skill points (2026-12-23)

The game never gives a skill point twice, so a take of earning one could be recorded once and its replay never earned it.
`lib/skillpoints.lua` takes the level's points away while a level take or a pad session is recorded or replayed. After a
recording the player has what they had plus what it earned; after a replay, exactly what they had. If the game closes or
crashes in between, `skillpoints_held.txt` in the probe folder gives them back at the next start.

- Earned points are item type 36 of `GameState.PhasmidObjectSave.objectSaveData` (one save param per point, its value the
  `ESkillPoint`), which `GetSkillPointObtained` and `SetSkillPointObtained` read; the same list is in the save object's
  `Global` record. Clearing only the saved one changes nothing in the game.
- Test: `tools/tests/game/skillpoint_reset.ps1`, regressions `skill-point-s1`, `-s2`, `-s3` (LS102, LS204, LS320), only in a
  game copy. All 8 checks passed in each on 2026-12-23. It earns the point by the game's own call, not by playing for it.
- **Another game's points blocked every take (2026-12-24).** A Spyro 2 replay whose game closed left a record in
  `skillpoints_held.txt`, and all seven Lost Fleet recordings logged `NOT reset ... an earlier take's are not back yet`. Each game
  and slot now has its own line and waits for its own game. Offline only.
- Not covered: what a skill point counts on besides the flag (the skateboard's record time was not looked at).

## Opened levels: a take keeps what the player has opened (2026-12-24)

**The report (Colossus, LS204, 2026-12-23).** Home and every replay reloaded the gameplay sublevels, which stopped the
moving pillar, the whirlwind at the end and the ghost around the Professor, so a recording could not start partway.

**What the game saves, and what it does not** (bytecode):
- `SM_LS204_HeadPillar_Blueprint` (the moving pillar): Brother Curtis' `Spyro_IGC_DoEvent3_242` sends it `MissionAlert`, and it
  loops for good (2.5 s move, 2 s wait). It has no save functions, so no record can bring it back.
- `204_WhirlwindTrigger` saves a permanent Collected flag. Its reload restores the flag, but only its `PlayerReady` passes it on
  to `BP_Whirlwind_990`, and a reload never sends that.
- The ghost is an actor of its own, `BP_CNS2016_EvilSpirit_506`: it starts to orbit when Spyro enters its `TriggerVolume`
  (`State_OrbitProfessor`, `Orbit`). That is why the Professor's Blueprint shows nothing.
- Over the common mechanics and all levels, 303 Blueprints name `MissionAlert` (the call that opens things) and 219 of them never
  name `restoreObjectSaveData` (text search of the assets, so a count of names, not of proven gaps).

**The two ways compared.**
- *A, the save records*: cannot work alone, since the pillar has none.
- *B, no reset at all*: right for the recording. A replay still has to reset, because the take itself, or a game restart, has
  changed the level since.
- **Built: B for the recording and a saved state for the replay** (`lib/levelstate.lua`, config `REPLAY_LEVEL_STATE`).
  `REPLAY_RESET_BEFORE_RECORD` is now `"arenas"`: only boss arenas still reset first, because their replays re-enter by travel.

**How it works.**
- Home reads every placed actor of the reloaded sublevels (373 in Colossus, 0.07 s) three frames before the take starts: place,
  visibility, collision, simple Blueprint variables, references to actors, components, timelines and the state machine's state.
  They go in `replay_<take>_level.txt`.
- A replay reloads as before, then sets only what differs from the fresh level, and removes placed actors the take did not have.
  It does so after the reload and again half a second before the start.
- A pause between two moves is a latent delay, which cannot be read. So the recording also notes every timeline start, stop and jump of its first
  10 s, and a replay holds the opened actors' timelines to those (0.1 s tolerance) until their own loop has taken over.
  An actor that is as the fresh level has it, such as a door the player opens during the take, is never held.
- **Killed enemies and broken chests** stay as the take found them: `actorstart` removes the characters that were dead or gone,
  `chestreset` leaves the listed chests broken and respawns the ones broken since.
- **After a game restart** nothing else is needed: the opened level comes from the take's file, not from the game's memory.
- Takes without the file replay as they did.

**Measured** (`tools/tests/game/opened_level.ps1`; takes, CSVs, clips and sheets in `build\opened`). Colossus with the pillar,
whirlwind and ghost set going, a 12 s take recorded at 30 FPS, replayed in a game started afresh:

| Replay | FPS | Pillar moves | Off the recording | Whirlwind | Ghost |
|---|---|---|---|---|---|
| recording | 30 | 270 | | on | orbits, visible |
| 30, saved level off | 29.9 | 0 | 270 | off | not orbiting |
| 30, on | 28.3 | 270 | 5.8 | on | orbits, visible |
| 320, off | 255.9 | 0 | 270 | off | not orbiting |
| 320, on | 262.2 | 270 | 10.8 | on | orbits, visible |

Take `LS204_20261224_065559`, in the main game alone. The pillar covers at most 3.6 units a frame at 30 FPS, so 10.8 is 0.1 s: the tolerance the timelines are held to. 320 is out
of reach here: Colossus tops out near 252 FPS on the render thread (`frame-rate-ceiling.md`). The same in one game without a
restart. Sheets: `opened_LS204_20261224_065559_pillar_{off,on}{30,320}.sheet.jpg`. The whirlwind's
own pair is `whirlwind_off_on.png` (take `LS204_20261224_070953`, 245 and 244 FPS). The ghost is out of view in every clip, so it is
proven by its `Orbit` and hidden flags only. The regression entry is `opened-level`.

**Not covered:** a reference to an actor of a sublevel that is not reloaded (one here, the exit portal's transporter), arrays and maps in Blueprints, Spyro 3's quest boards, movement by `InterpToMovement` or level sequences,
actors spawned at runtime, and a delay longer than 10 s. A trimmed replay (`from=`) starts with the level as at the take's start.

**Properties of a reloaded class.** The installed UE4SS remembers each Blueprint property by class address and name and never
forgets it (`FPropertyCacheKey` in `UStruct::FindProperty`, fixed upstream in `c3dcec8`). A reload frees the classes and reuses
their addresses, so the next `actor[name]` could read a freed property: the first replay with a saved level crashed the game that
way, past any `pcall`. Functions are found through the same cache, so `actor:PlayerReady()` on a spawned cutscene actor is as exposed: keeping only
the classes of placed actors still crashed one replay in a dozen. `levelstate` therefore adds each class of the reloaded sublevels to the asset manager's `ObjectReferenceList` before it reads a value,
and before a replay's reload (`levelreset.lua`): such a class is not freed and kept its address over two reloads, while the ones left out moved every time. Level script
actors are left out (names only), since their class is part of the level.

**The log line "failed on ..."** after a reset: `lib/playerready.lua` remembered by class address whether an actor is a dialogue
or a cutscene. A reload frees those classes and the engine gives their addresses to others, so a goat or a goalie was taken for a
cutscene and had no `GameStateChange` to call: a different set each time. Those failures did nothing. The opposite error mattered:
a real dialogue at the address of, say, a goat was skipped without a word, which would leave its NPC silent, and is the likely
cause of Zephyr's dialogue restart failing now and then (`docs/regressions.md`, not re-measured). It now forgets the classes
before each pass.
