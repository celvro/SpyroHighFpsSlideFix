# Spyro 3 reports not reproduced (2026-11-19)

Source: a numbered list the user typed into a session on 2026-11-19 (Gulp not charging, Bamboo Terrace barrels,
Frozen Altars lasers, the Sunrise Spring head-bash rock, Lost Fleet's skateboard and Hunter), and two more on
2026-11-20 (Lost Fleet solo laps, Spooky Swamp rocks). Where they came from was not written down; none is in the
Nexus Posts or Bugs inbox, so they came from the user's own play or a player who wrote to them directly.

Two of the five reports of 2026-11-19 could not be reproduced unattended (no hand-played takes were available).
What was tried, and where to pick each up. The other three are fixed: Gulp (`npc-stalls.md`), Bamboo Terrace's
barrels (`bamboo-barrels.md`), Frozen Altars' lasers (`frozen-altars-lasers.md`).

## Sunrise Spring head-bash rock and egg (LS301)

Report: "Jump and press triangle to break the rock and reveal an egg next to Molten Crater: Spyro gets stuck."

- **The rock:** `BP_S2_TreasureChest_HeadbashRock_C` "Boulder", 407 units from the LS304 portal, beside
  `Egg_Liam` (`QuestEggController_C`). `LS_301_Rock_And_Roll_Camera_Blueprint` rotates the rock each tick from an
  animated socket while its state is `Rotate` (a teleporting `K2_SetActorRotation`).
- **Reaching it:** the rock's top is a dome; Spyro dropped on it always slides off to its foot, ~72 units from the
  center. A head bash needs a jump (Triangle during a plain fall does nothing). What worked: Spyro 120 units behind
  the rock along the camera's facing, 0.15 s of stick forward, jump, Triangle (`InputAction_FaceTop`, added to
  `lib/input.lua`'s `BUTTONS` at runtime) at the apex.
- **Uncapped, once:** the rock broke (state `Death`), Spyro landed, was moved to the rock's center ~0.8 s later
  (the egg reveal) and could not move for at least 4 s, then walked normally when tried a few seconds later. That
  fits the hatchling moment, which holds Spyro at any framerate; it was not stuck for good.
- **Trying to reset it (2026-11-19, not done).** The rock (`Boulder`, `BP_S2_TreasureChest_HeadbashRock_C`) is in
  `LS301_ART_MASTER`, which the replay reload never touches. Its own save record can be removed from the live save map
  (`docs/probe.md`, "What a reload resets"), and a fresh rock could be spawned as the replay's chest reset does, but
  that would not bring the egg moment back: `LS_301_Rock_And_Roll_Camera_Blueprint` holds the rock in its own `Rock`
  variable, and the rock's `AchievementWatcher` is empty, so the egg reveal comes from the level's native quest script
  (`QuestLevelActor` "Main" in `LS301_design`, `Script` = `/Script/Falcon.LS301_SunriseSpringHome`), which watches
  the rock as a quest target. Its board keys are plain strings in the exe ("Liam", "boulder", "destroyed", "hidden"
  sit together). From Lua, `Main:GetBoardValue(key)` and `GetBoardValueWithField(key, field)` (`ETargetField`:
  CurrentState 3, Visibility 13, ...) return `None` for every key tried, Sheila's included, and `Main.m_manager` is
  null; `QuestLevelManager:GetActiveQuestLevel()` returns an object UE4SS cannot use. The saved board is
  `FalconModuleSaveGame.QuestSaveData`: `names` (`QuestNameTable.m_names`) and `boards`, a TMap of `QuestSavable`
  {`namePart`, `valPart`} (indexes into the name table) to `QuestSavedBoard` {`keyValues`}. Editing that copy would
  only take effect on a load. Next step: the native `QuestLevelActor::GetBoardValue` (disassembly, CLAUDE.md) to see
  which board it reads, or decode `QuestSaveData`, clear the rock's and Liam's entries, and reload the save.
- **The quest board, from the native code (2026-11-19, disassembled).** `UFunction::Func` is at +0xB0;
  `QuestLevelActor:GetBoardValue`'s thunk is 0x1404CE230 and its body 0x140235980, `SetBoardValue`'s body 0x14023CE80.
  Both go through the running script object at `QuestLevelActor+0x3E8` (its board at `+0x1A8`, vtable +0x18 get,
  +0x10 set) and return `None` / do nothing when it is null. `QuestLevelManager:GetActiveQuestLevel` (0x14025DEB0)
  follows a weak pointer at `manager+0x178`. **The field is the key FName's number**: `GetBoardValueWithField(k, f)`
  builds `k` with number `f` (plus a 0x40/0x80 target-type flag), so `SetBoardValue(FName("Liam_2"), FName("Hidden"))`
  writes field 3 (CurrentState) and `"_6"` writes field 7 (NextState). Measured on a fresh load: `boulder` CurrentState
  `Defeated` (Gems field `pocketedgems`), `Liam` `OutOfWorld`, uncollected eggs `Revealed`. Writing `boulder` → `Idle`
  and `Liam` → `Hidden` took (and reached the saved board), but no state handler ran (`EggController` has `Hidden`,
  `Revealed`, `OutOfWorld`, `GiveEgg` handlers; a CurrentState write skips them).
- **What still blocks the egg moment: the egg is recorded as collected on the global game board.** Decoded
  `QuestSaveData` (`names.m_names.m_names` is the string table; each board is keyed by
  `QuestSavable{namePart, valPart}`, two copies per level, `valPart` 197122 and 197121): `GameBoard` (197121) holds
  `Liam` field 4 (Eggs) = `collectedegg`. A head bash after the reset above broke the rock (whole again since its save
  record was removed), and `Liam` went straight from `Hidden` to `OutOfWorld`: no reveal, Spyro walked off 0.6 s
  later. The level board functions do not reach the game board (`Liam_3`, `_67`, `_131` all read `None`). Next:
  find the game board's owner (where 197121/197122 are written, `QuestLevelManager:OnStoreSaveData`) or remove the
  entry from `QuestSaveData` and get it onto disk before a load. The save was backed up first:
  `build/saves/before-egg-reset-20261119` (`tools/Restore-GameSnapshot.ps1`, game closed).
- **What taking the egg changes (2026-11-19, snapshot after the egg was taken, `eggsnap.lua` in the session's scratchpad).**
  (1) The save object: Sunrise Spring's `Main` record (`saveDataMapArray[7]` → level → `Main`, read as
  `ov:get().saveDataList[i]`: UE4SS hands back the inner array one level early) holds one `EIT_S3Egg` (29) item per egg,
  its `itemParamList.saveParams[1].paramName` the egg's name; Liam's `itemData.collected` goes true. (2) `GameBoard`
  (197121) gains `Liam#4 = collectedegg`. (3) The level board (197121) gets `Liam#3 = OutOfWorld` and
  `Boulder#7 = Defeated`. (4) A `Boulder` record appears in the save map. The 197121 boards change the moment the egg is
  taken (197121 is save slot 0; see the correction below), and TMap edits to the active slot's copy take effect at
  once; the egg item flag is a field in the live save object. So everything but the rock can be undone in memory. The
  rock is the problem: it sits in `LS301_ART_MASTER`, and its gem records sit in the native store, so a reloaded rock
  would come back broken and a respawned one would not be the quest's bound "boulder".
- **A brand-new save answers it (2026-11-19, a new Spyro 3 game in the empty slot 2, `start game(2, 2)` from the
  title).** The starting board is `Liam` `Hidden`, `boulder` `Idle` (Gems `pocketedgems`), `Coltrane` `Hidden`, the
  other eggs `Revealed`: the values the reset above wrote, so the reset was right. **Correction:** the board copies'
  `valPart` is the save slot, 197121 + slot (slot 0 = 197121, slot 2 = 197123), not "live" and "last saved"; the
  active slot's copy is the live one. The first head bash in the new save, uncapped, changed exactly: level board
  `Liam` `Hidden → OutOfWorld`, `boulder` `Idle → Defeated` (`Boulder#7` NextState `Defeated`), game board
  `Liam#4 = collectedegg` (and `camera status#0 = Active`), egg count (inventory item 29) 0 → 1, the `Main` record's
  `EIT_S3Egg "Liam"` item `collected = true`, and a `Boulder` record. **And no egg moment there either**: the egg was
  collected the moment the rock broke, no `Rotate` state, Spyro walked off 0.6 s later. So the reset reproduces a
  first break exactly, and the scripted head bash does not reproduce the hold, on a real first break too.
- **The egg moment still did not play after a full reset** (all four undone in the save, loaded fresh: `Liam` `Hidden`,
  rock whole and `Idle`, egg not collected): the head bash broke the rock and `Liam` went straight to `OutOfWorld`, the
  rock never entered `Rotate` (the egg camera), and Spyro walked off 0.6 s later. The first uncapped test, on the real
  first break, did move Spyro to the rock and hold him 4-6 s. So `Hidden` is probably not the state the egg starts in;
  the starting state is in the native script (`LS301_SunriseSpringHome`, the code around 0x14025CBB7 that builds the
  "Liam" name).
- **Editing the save file: the game loads it from Steam's storage, not `%LOCALAPPDATA%`.** It writes
  `%LOCALAPPDATA%\Falcon\Saved\SaveGames\FalconSave.106.sav` and
  `Steam\userdata\<id>\996580\remote\Falcon\Saved\SaveGames\FalconSave.106.sav` together (15 ms apart, tracked in
  `remotecache.vdf`), and loads the second, even with Steam Cloud off and the exe started directly. A file written with
  `GameplayStatics:SaveGameToSlot` (plain GVAS) took effect only once copied over the `remote` one with the game closed.
- **Why no 30 FPS control:** the rock cannot be reset. `BP_TreasureChest_BASE` "restore save data" puts it straight
  into `State_Death` whenever any of its gems has a save record under its name (`getSaveDataForActorByName`), and
  the probe's `reload` brings it back broken. The egg's reveal is quest-board state (`QuestSaveData`). Clearing
  both is the next step: the gem records, by name, and the egg's quest entry.

### Which path moves are readjust walks (review 2026-12-14)

`fixes/readjust.lua` takes a path move for a readjust walk when SpyroReadjust's target moved since the last one. It
forgot the last target on every reset (main.lua resets the fixes on any frame without a pawn: loading screens,
cutscenes), so the next ordinary path move, a scripted walk after a conversation, was taken for one and re-requested
toward the old target up to 8 times when it ended 30-3000 units from it. Now the last target is kept until the
QuestLevelActor changes, and a zero target (a fresh one whose readjust never ran) is none. `tools/tests/readjust_test.lua`:
the old code fails three of five cases, the new one passes all. The egg walk itself is not re-measured (it needs a
save restored per run).

A talk's walk-in was taken for one (mirror session `20261225_111922`, LS315 as Sgt. Byrd, 11:23:40, fast game only): "stopped 1681 units
short … walking on", and he ran across the level without input until 8 requests were used up, 801 units off. The one real case
stopped 95 units short, so the limit is now 500 units instead of 3000, and a walk counts only if it heads for the target. Offline test only
(`tools/tests/readjust_test.lua`).

## Lost Fleet skateboard and Hunter (LS320)

Report: "In the skateboard section of Lost Fleet, Spyro often wipes out on nothing. Also when talking to Hunter
there he slowly slides around."

- **Wipeouts are native.** `GA_Spyro_Skateboard` only reacts to `Character.Event.Skateboard.Crash`; Spyro's
  Blueprint sends it when a native skateboard state machine enters `Crash` (`IsSkateboardCrashing`). The reflected
  skateboard settings include `SlideAlongSurfaceCrashSpeed`, `CrashLinImpulseRange`, `CrashAngImpulseRange`: a crash
  when sliding along a surface faster than a threshold. A suspect at high FPS: more frames blocked by small seams or
  lips (as with the Skelos Badlands lizard's steps), each counting as sliding along a surface. Confirming needs the
  native code (`tools/Read-GameVtables.ps1 -OutExe`, `dumpbin`).
- **Scripted runs did not show it.** Spyro put into the level's one `BP_SkateboardTriggerVolume_C` starts
  skateboarding (custom movement mode 4); steering in a fixed world direction: 0° crashes at the same spot and time
  at 30 and ~290 FPS (a real obstacle 290 units ahead), 180° the same at 330 units, 90° and 270° mostly ended the
  skateboarding without any crash at both caps. One 270° uncapped run crashed at speed 414 where 30 FPS did not, and
  three repeats did not crash at either cap.
- **Hunter** (`BP_CNS3707_HunterSkater_C` "CNS2111_Hunter_TEMP", 455 units from the skate volume): `MaxAcceleration`
  650, `MaxWalkSpeed` 400, `BrakingDecelerationWalking` 150, on the 1/32 grid, which is the low-acceleration,
  slow-braking profile that rounds badly. Talking to him (Triangle and Space from 150–160 units, in front and at his
  side) opened the conversation, but he never moved or turned in 12 s at ~300 FPS. If he does move in the reported
  case, `fixes/npcwalk.lua`'s `WALKERS` is where he would go once measured.
- **Hunter after the second egg (report 2026-11-20: "slowly sliding to the right while talking to me").** The second
  egg is the skateboard race against him, so the talk follows the race and he is the skater
  (`BP_CNS3707_HunterSkater_C`, braking 150). Not measured: the race could not be started by script ("Lost Fleet
  solo laps" below), and the talk tested on 2026-11-19 was before any race.
- **Cause and fix (2026-12-13, `fixes/npcwalk.lua`, `FIX_NPC_WALK`): braking creep, not a stall from rest.** Whatever
  leaves the skater with a little velocity and no move requested (the end of the race, a bump), Walking braking takes
  `150 * dt` off his speed each frame; on the 300,000 grid of Lost Fleet a position step is 1/32, and once
  `150 * dt^2` drops under half of it (above ~100 FPS) the frame's move rounds back to whole steps and the speed the
  CMC derives from it is restored. He then creeps one step per frame on each axis, 10 units/s per axis at 320 FPS,
  for as long as nothing else moves him. Measured with `tools/tests/game/hunter_brake.ps1` (Spyro put 250 units from
  him, his `Velocity` set to (48, 36), no input), LS320:

  | run | cap (reached) | moved at 0.5 s | speed at 0.5 s | at 1 s |
  |---|---|---|---|---|
  | fix off | 30 (30) | 4.7 | 0 | 4.7 |
  | fix off | 320 (320) | 24.5 | 14.1 | 25.9, still 14.1 |
  | fix on | 320 (320) | 6.5 | 0 | 6.5 |
  | fix on | 320 (~287) | 6.1 | 0 | 6.1 |
  | fix on | 30 (30) | 4.7 | 0 | 4.7 |

  The fix first added the class to `WALKERS`: the module keeps his unrounded velocity with the walking model (here,
  braking) and writes it back whenever the engine's velocity differs from it only by rounding, so he brakes to rest
  as at 30 FPS. Since the general rule (2026-12-13, no class list; `npc-stalls.md`, "One rule for every walker") he
  is covered by his values (acceleration 650: corrected above 102 FPS), and a walker with speed and nothing asking
  it to move gets the braking model. Re-measured on that build (requests `20261213_082655_583`, `083107_757`):

  | run | cap (reached) | moved at 0.5 s | speed at 0.5 s | at 1 s |
  |---|---|---|---|---|
  | general rule | 30 (30) | 4.7 | 0 | 4.7 |
  | general rule | 320 (315) | 6.3 | 0 | 6.3 (log: 55 velocity writes in 0.18 s) |
  | fix off | 320 (320) | 20.0 | 25.1 | 35.1, still 28.3 |

  Before the braking part the general rule missed him (an idle look only asked about a request and input), which
  the offline model shows: 116.8 units in 2 s, the same as unfixed. Regression entry `hunter-braking` (`tools/regressions.json`) waits on a hand take of the race and the talk after
  it; until then `hunter_brake.ps1` is the A/B.
- **Built (2026-11-19): `egg-reset`** (`lib/eggreset.lua`, `docs/probe.md` "Resetting a Spyro 3 egg"). In memory it
  undoes everything but the rock; with `save` and a restart the rock is whole too. Verified on slot 0: reset, restart,
  head bash, egg taken again. The stuck moment itself is still not reproduced: the scripted head bash collects the egg
  at once, on a brand-new save as well.
- **Reproduced (2026-11-20): at high FPS Spyro stops beside the hatched egg for ~4.5 s, then slides off; at 30 FPS he
  walks straight off.** Each run: `egg-reset ... save`, a restart, the cap, a head bash, then no input for 10 s
  (Spyro's position every frame, relative to the rock). After the rock breaks the game walks Spyro (Walking, ~270
  units/s peak) to the same final spot, about (115, -2):

  | cap (reached) | VSync | path after the break |
  |---|---|---|
  | 30 (30) | off | lands at (0, 31), walks a curve (3,33) → (37,52) → (94,14) → (115,-1) in ~1.0 s, then stands |
  | 240 (237) | off | walks (4,29) → (22,-10) and stops at (21,-8) by 0.75 s; stands there until ~5.3 s, then slides to (115,-2) in ~0.3 s |
  | 240 (237) | on | same: (21,-8) from 0.75 s to ~5.3 s |
  | 320 (306) | off | same |
  | 320 (305) | on | same |

  (21, -8) is beside the rock's center, where the egg hatches: what the player sees as Spyro standing inside the egg,
  then sliding to the side after it hatches. The 30 FPS walk curves away around that spot; the high-FPS one runs into
  it and stops, which looks like the blocked-move stall from rest seen elsewhere (`charge-wall-stall.md`,
  `npc-stalls.md`), with something giving up after ~4.5 s and moving him on. **VSync made no difference**, but it also
  did not change the framerate: the game was windowed (fullscreen mode 2) and stayed at the cap with VSync on, through
  both `GameUserSettings:SetVSyncEnabled` and `r.VSync`. Next: find what walks Spyro there (likely the quest's
  `SpyroReadjust`, `QuestFramework/SpyroReadjust.cpp` in the exe's strings) and why it stops at high FPS.
- **Cause and fix (2026-11-20, `fixes/readjust.lua`, `FIX_READJUST_WALK`).** The walk off the egg is the quest's
  `SpyroReadjust:MovementReadjust` (native, 0x140261810): it stores a target at component offset 0x104 (read with a
  UE4SS custom property: (115.6, -1.8, 22) from the rock, Spyro's final spot) and starts a path move on the controller's
  `SP3_PathFollowingComponent` (requested velocity, no input; the walking fix's path prediction was ruled out by a run
  with it off). At 30 FPS the rock breaks while Spyro is still dropping into it, he lands at once, the move is requested
  0.2 s after the break and its path goes round the north side via ~(21, 48). At 240-320 he first rests on the rock's top
  (z 79), falls ~57 units from a standstill when it breaks (0.35 s), the move is requested 0.4 s after the break, and its
  path leads south to (21, -8) beside the egg and ends there: a partial path, most likely while the navigation mesh
  around the broken rock is rebuilt. SpyroReadjust waits ~4.5 s, then slides him over. The fix re-requests the move
  (`NavigationSystem.SimpleMoveToLocation` to the stored target) when a SpyroReadjust walk ends more than 30 units
  short, every 0.25 s up to 8 times, above 30 FPS only.
  **Verified:** 320 FPS reached the spot at ~1.25 s, 240 FPS at ~1.25-1.5 s (one re-request each, logged `quest walk
  retry: the walk stopped 95 units short ... arrived after 1 re-request(s)`), against ~5.5 s unfixed; 30 FPS unchanged
  (same path, ~1.0 s, no re-request). Still 0.25-0.5 s behind 30 FPS: the fall off the rock top and the short first leg.

## Lost Fleet solo laps (report 2026-11-20: "counts two laps as one when going solo for the skill point")

Three `BP_SkateboardRaceChallenge_C` quest controllers in `LS320_design` (`Aiden`, `Oliver`, `Skillpoint`; skill point
`ESPT_S3_11`, record 105000 ms), each 3 laps over the same 14 `SkateRace_Checkpoint_Trigger_C` boxes (about 2200 wide,
80 deep, 1280 high). Lap counting is native, `SkateboardRaceChallenge::CheckpointOverlapBegin` (0x140414390, its thunk
0x1404DC350). For each racer (array at +0x518, 0x18 bytes each: weak actor, +8 last checkpoint, +0x10 lap, +0x14
is-player):

- the overlapping actor must be that racer;
- for the player, the overlap is **ignored** if Spyro has `Character.Disable.Input` or `DamageSystem.CannotTakeDamage`
  (0x1404422B0, tag names at 0x14232F008 / 0x14232F048);
- it counts only if it is the next checkpoint in order; the 14th closes the lap (lap = min(lap + 1, NumLaps + 1)).

An overlap only begins once, so a checkpoint crossed while either tag is on is never counted, and nothing after it
counts until the racer comes round to it again: exactly one lap lost. The race Blueprint gives Spyro both conditions on
a crash or a fall: `ResetPlayerToTrack` applies `GE_Invincibility` (an infinite effect granting
`DamageSystem.CannotTakeDamage`), fades out (0.5 s timer), puts him at the last checkpoint's `RespawnLocation`, and only
removes the effect after the fade-in (0.7 s + 0.15 s timers). If he can skate into the next checkpoint within that
window, the lap is gone. The nearest pair is checkpoint 7's respawn point, 244 units before checkpoint 8 (the others
are 700–2900 units out; none lies inside the next box). The timers are real time, so the framerate only comes into it
through how often Spyro crashes, which is the earlier wipe-out report. **Not measured:** calling `StartRaceTimed(QuestActions)`
on the `Skillpoint` controller returned without starting anything (the racer array stayed empty), so a race needs its
real start (the conversation) and a person on the board. What to log in that run: per frame, the player racer's
checkpoint and lap from +0x518 and the two tags.

### Hand takes recorded 2026-12-24 (30 FPS, level takes)

| take | content | put back on the track |
|---|---|---|
| `lostfleet-solo-first` | two solo runs | 5 |
| `lostfleet-solo-second` | two solo runs | 3 |
| `lostfleet-solo-clean` | one solo run | 0 |
| `lostfleet-solo-skillpoint` | one solo run, skill point earned (the player's word) | 1 |
| `lostfleet-races` | Oliver three times, Aiden, one solo run | 11 |

- "Put back" is a position jump into the race's reset, read from the `_ref.csv`. None of the 20 came with a `skaterace crash`
  line. **The logger was wrong**: it compared the movement mode with 4, which is the custom mode (corrected 2026-12-25), so
  whether these were wipeouts is not known. The gates crossed in a reset
  were logged `ignored=1`, as predicted above.
- The solo takes start outside the portal and have no text box, so a level replay should be able to play them. **Not replayed yet.**
- `lostfleet-races` leaves the level at 26 s and comes back, so it cannot be replayed from its start, and its character trace
  (Hunter included) ends there. The talk after the race is still not recorded for `hunter-braking`.
- The log stops at 400 `skaterace` lines, during `lostfleet-solo-clean`; the limit is now 5000.

**Home inside the skate area stopped the races.** The portal `LS320_ToSkateRace` activates `SkateboardRaceQuestLevelActor`
(its `QuestsToActivate`). Home reloaded `LS320_design`, and the fresh quest actor stays inactive until Spyro walks through the
portal again (`docs/probe.md`, "A reload kills the level's quest script"). Recording without the reset
(`REPLAY_LEVEL_STATE`, branch `claude/festive-perlman-f3ac89`) avoids it for the recording. A replay still reloads, so a take
that starts inside the skate area would replay with the quest off: start takes outside the portal. Idea, not built: after the
reload, put Spyro through the portal whose partner's `LandingPoint` is nearest to the take's start.

### Hand takes for the skateboard and Hunter (prepared 2026-12-23, partly recorded)

Evidence: the log (`skaterace` lines), which counts wipeouts and ignored checkpoints without video.

- `skaterace` is on in the probe's `config.lua`. It logs each race checkpoint (`ignored=1` when it cannot count) and,
  new, `skaterace crash` for every wipeout, race or not (`IsSkateboardCrashing`; needs the probe from branch
  `claude/lost-fleet-takes` until merged). **Neither line has been seen in a game run yet**: the race cannot be
  started by script, and putting Spyro in the skate volume did not start skating on 2026-12-23 (he reappeared walking).
- Takes are **pad sessions** (`pad-record`, `docs/pad-replay.md`) on the PS5 pad: the level replay (Home) never
  captures Triangle, so it cannot start a conversation or a race.
- **Easiest: "Record a take" on the board with `lostfleet`** (or `tools\Start-HandSession.ps1 -Take lostfleet`): all four in
  turn, Home starts and stops each, and the save copy, cap, filter, log copy and name are done for you. By hand:
- Before recording: `tools\Save-GameSnapshot.ps1 lostfleet-before-takes` (a pad replay starts from that save), Spyro 3
  in Lost Fleet, probe `mode full`. Start and stop each take with `tools\Invoke-Probe.ps1 'pad-record start'` /
  `'pad-record stop'`; stand still where it starts. Copy `UE4SS.log` afterwards: the next launch truncates it.

| take | cap | play |
|---|---|---|
| 1 wipeouts | `cap 30`, then a second take at F8 (uncapped) | Skate the same route for ~2 minutes each time, without trying to crash. Say when a wipeout looked like it hit nothing. |
| 2 solo lap | F8 | Start the solo skill-point run from Hunter. About halfway round lap 1, crash on purpose before the next gate and keep pushing forward as Spyro reappears. Do it again just after a different gate, then finish. Note the lap counter on screen. |
| 3 Hunter race | `cap 30` | Stand beside Hunter, talk, race him to the end, talk to him again, then let go of the pad for ~10 s. |

Name the takes in `tools/takes/names.txt` (`lostfleet-wipeout30`, `lostfleet-wipeoutfast`, `lostfleet-sololap`,
`lostfleet-hunterrace`). After take 2, check that the log has `skaterace:` lines. Take 3 gives `hunter-braking` its
input, but does not finish it: the regression's `actorPosition` measure reads a level replay's character trace, which
a pad replay does not write, so it needs a measure that reads Hunter during the pad replay.

## Spooky Swamp rocks in Sheila's area (report 2026-11-20: "the rocks you destroy don't respawn as they did in the original")

The rocks are the level's 14 `BP_S3_TreasureChest_HeadbashRock_C` gem rocks (`DamageTag_Headbash` = head bash, Sheila's
stomp and kick), in one field 5–8k units past `SheilaSign_0`. Neither the rock nor its parents
(`BP_TreasureChest_BASE`, `BP_LevelActor_Base`) has any respawn path: once in `Death` it stays broken until the level
loads again. Measured on `Moby66` (2026-11-20), broken by a jump plus head bash:

| cap (reached) | broken at | 30 s later | after leaving and re-entering the level |
|---|---|---|---|
| 30 (30) | 1.37 s | `Death` (also 60 s+) | `Default` |
| 320 (268) | 1.38 s | `Death` | `Default` |

The same at both framerates, so not a framerate bug: Reignited only brings the rocks back on a level load. Whatever
the original did, this remake does not do it at 30 FPS either. (The stomp mushrooms in the same level,
`BP_LS313_Mushroom_C`, pop back up after a fixed `Delay(4)`, which does not depend on the framerate either.)
