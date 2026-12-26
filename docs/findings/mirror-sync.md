# Mirror play: taking over the other game's level state (sync)

In mirror play one game runs at 30 FPS under the player's hands and a second copy at a high cap gets the same pad
input (`docs/mirror-play.md`). When the two part, one press makes the fast game take over the slow game's level:
the probe's `tools/sync.lua` (commands and file formats in its first lines, state model in `lib/syncstate.lua`).

## Using it

- `mirror role=source dir=<folder>` in the 30 FPS game and `mirror role=target dir=<same folder>` in the fast one
  (the launcher sends both). Then **L2**, or **Insert**, in the source.
  - L2 is the game's camera centering, so every press centers the camera in both games and syncs. A press during an
    import replaces it with the newest file (`import-replaced`); a reload under way is kept, not run again. Insert is free in the game, the probe and UE4SS.
  - The source writes a state file and `sync_request.txt` into the folder; the target looks for the request every 0.1 s.
    No watcher script.
  - The source also writes where its Spyro is, ten times a second (`sync_spyro.txt`), so the target ends where the source is now, not where it was at the press.
  - A press while the source is paused is kept and runs with the next unpaused frame; a paused target imports when it
    is unpaused. The probe does not run its frame while the game is paused.
  - Insert in a game that was not given `mirror role=source` does nothing.
- By hand: `sync-export [<file or folder>]`, `sync-diff <file>` (compares, changes nothing), `sync-import
  [reload=auto|always|never] <file>`.
- Each step appends a line to `sync_events.txt` in the folder (`export`, `import-start`, `import-done` /
  `import-failed` / `import-replaced`), with `utc=<Unix seconds with a fraction>`: the pad trace's shared clock (`syncstate.utc`).
  `GameplayStatics:GetAccurateRealTime` counts from each process's start and is not shared.

## Drift: the fast Spyro is put onto the slow one while both stand

Both games read one virtual pad, so the rounding of the input reaches both. A game reads a change at its own next frame,
up to 33 ms later at 30 FPS, and each change leaves up to 9 units at a run, plus a turn begun at another moment. In the
session `20261225_062141` stick and buttons agreed at 3478 of 3538 instants; the gap was 0.0 after every sync, grew with
the first steps, stood at 20 to 110 units whenever he stopped, and the facing was up to 10 degrees off.

`lib/nudge.lua` puts the target's Spyro, facing and camera onto the source's once **both** have stood still for 0.25 s
(on the ground or swimming, no jump). `mirror role=target nudge=off dir=...` leaves it out.

- **Never while he moves**: a run, jump or glide ends where the framerate takes it, so a framerate bug still shows. The
  two therefore still part a little during a long run.
- Further apart than 150 units, or 40 in height, or only one of them swimming, is no drift: he is left there and the gap
  is reported once.
- Each is a line in `sync_events.txt` (`nudge`, `apart`) with the gap. The watcher ends its window there, and judges the
  time before a gap of 30 units or more like the time before a sync, so a parting opens a case without a press.
- In the game (`20261225_074817_486`, 30 of 30 checks): after a short push by both, 0.4 units and 1.5 degrees of camera went
  to 0; no further nudge while both stood; 1239 units apart was reported once and left.

### The camera's tilt is not synced

For one session (`20261225_093845`, LS301) the nudge also set the tilt with `FollowCamera:SetCameraPitchYaw`, and looped: 11 nudges in a minute, several
at 0.0 units. The call (0x141EECEF0) does not take the tilt it is given: it tries 20 arm angles between the limits of `m_rotLimitV` and
keeps the nearest. Asked for -9 it left the camera at 1.18, asked for 0 at 6.44. The copy then leveled out for 4 s, came to rest just
short of -9 and was nudged again. Now only the heading is set (`SetCameraYaw`) and compared; both games level the tilt themselves
(`FIX_CAMERA_LEVELING`). A tilt set by the right stick can stay apart until it levels.

### Why the gap grows while he moves: the camera angle

The stick steers relative to the camera, so a camera a few degrees off sends the same stick somewhere else. Same session,
132 half-second windows with both walking on the ground (2.5 s after a sync left out):

| Cameras apart | Windows | Parting, units/s | What the angle alone predicts |
|---|---|---|---|
| under 1 degree, straight | 15 | 3.5 | 3.1 |
| under 1 degree, turning | 21 | 6.3 | 2.4 |
| 1 to 3 | 40 | 10.2 | 9.0 |
| 3 to 8 | 31 | 28.6 | 22.4 |
| over 8 | 25 | 81.8 | 79.2 |

- Speed is not it: 18102 units walked at 30 FPS, 18012 in the fast copy (-0.5%).
- Framerate dips do not look like it: the largest jumps came in seconds without a slow frame. Not tested on its own.
- **The fast camera turns less while he walks**, with the mod's fixes and more so without them. In the session: 1902 degrees against 2007 over 43
  turns (-5.2%). With equal pushes from one flat spot, camera at rest to camera at rest (`tools/tests/game/camera_turn.ps1`,
  LS201, 12 pushes each):

| Push | 30 against 30 | 120 against 30 | 320 against 30 (230 to 258 FPS reached) | the same, every fix off (253 to 259 FPS) |
|---|---|---|---|---|
| 0.3 s | 0.00 degrees | -1.01 (-6.0%), all 12 less | -1.24 (-7.3%), all 12 less | -1.96 (-10.6%), all 12 less |
| 1 s | -0.05 | -2.49 (-4.0%), 11 of 12 less | -2.25 (-3.5%), 10 of 12 less | -2.87 (-4.4%), 10 of 12 less |

  Spyro himself turns about 5 degrees further on a short diagonal push (42 against 48). The cause is in the game: `camera-follow.md`.
- Many direction changes in a row add it up: 26 degrees apart at most in 12 runs of six changes, and 84 degrees and 267
  units once in `mirror_sync.ps1`.
- Runs of `camera_turn.ps1` on 2026-12-25 before 07:35 do not count: the spot was over a hole, so he turned while falling.

### A nudge after every small step (2026-12-25, LS301, session `20261225_102004`)

Every tap ended 1 to 7 units apart with camera, facing and direction equal: the two games had seen pushes of different length.
The hidden pad filter ran on a 15.6 ms timer (`docs/pad-standard.md`), so a push lasted 2.3 or 3.5 thirtieths of a second
instead of 2 or 3; the 30 FPS game reads that as 2 or 3 frames, the fast one as it is. The timer was corrected in the running filter
halfway through the session, on the same pad and in the same level:

| Moves on the ground under 60 units | Before | After |
|---|---|---|
| Length of an input in the fast game | any length, up to 0.5 thirtieths off a whole number | up to 0.2 off |
| Gap at the end | 0.1 to 8.6 units, mostly 1 to 7 | 0.0 to 1.9 units |
| Facing | up to 1.3 deg | up to 1.5 deg, one 3.4 |

What is left is below what can be seen, so a nudge now starts at 3 units or 2 deg (was 1 and 1); smaller gaps that add up are
still put right.

A tapped charge parted the games too, in the air and on the ground: a real framerate difference, `docs/findings/charge-release.md`.

### Sgt. Byrd was nudged again and again for his facing (2026-12-25, LS315, session `20261225_111922`)

Place and camera took, the facing stayed at -0.134 through an import and three nudges. Spyro 3's other characters are
driven by the native `SP3_CharacterComponent`, which keeps its own facing and turns the actor to it every tick. From the
disassembly (0x14045C90B, 0x14045F4A1, 0x14044F960), in radians: +0xEB0 the facing asked for, +0xEB4 and +0xEB8 the
interpolation's remaining error and rate, +0xEBC the facing now. Where the game itself takes over the actor's facing it
writes the first and last and sets the error to 0; `lib/spyroplace.lua` now does the same, for Byrd, Sheila, Bentley and
Agent 9. It writes only when +0xEBC agrees with the actor's facing within 5 degrees. An import said `spyro ok` all the same:
it reads the facing in the frame that set it. `lib/nudge.lua` stops nudging for the facing alone once a nudge left it
unchanged. **Offline only: not yet tried in the game.**

### Bird cages reported after every sync (same session)

"level actors 5 of 96 differ" were Sgt. Byrd's Base's five cages, and no real difference:

- each swings on a 2 s looping timeline (`Pendulum`, `bLoop` in `BP_LS315_BirdCage`), which moves on while an import runs.
  A timeline that plays the same way in both games, its variables and the actor's component places and turns are no longer
  compared (`syncstate.lua`). So a looping platform out of step is not reported either;
- two stand at -180 in one game and 180 in the other, which counted as a turn (`levelstate.lua`).

The two gems (`BP_S2_Gem_Green_835`, `BP_S2_Gem_Red_1294`) were collected in the copy only: at 11:23:43 the shipped mod's quest walk
retry walked Byrd past them on his own (`FIX_READJUST_WALK`, "Open"). No sync brings them back, with or without a reload.

## How the import works: live where it can, a reload where it must

The game counts treasure, eggs, dragons, orbs and talismans from the save's records of what was collected, and
those counts cannot be written. So the import does not write state where the game has its own call:

| What | How the target gets it |
|---|---|
| Spyro: position, rotation, velocity, movement mode, control rotation, camera yaw | set, twice 0.3 s apart, and held until the check |
| Collected gems | `Loot - Force Loot Collect` on each gem the source no longer has: the record, the count and the HUD follow |
| Broken chests | `Treasure Chest - Force Break Now`; the gems it drops are collected unless they still lie in the source |
| Killed enemies | the enemy component's `Death` state; one still standing 0.3 s later is removed. The check waits up to 12 s for a death to finish |
| Living placed characters | position, facing, velocity and enemy state |
| Doors, platforms, triggers, timelines | `lib/levelstate.lua`'s restore |
| Life orbs, health item, butterflies, Spyro 2 spirit count | written (the game state holds them as numbers) |

Onto the ground the import lets Spyro **land** instead of setting him to walking (`lib/spyroplace.lua`). The jump ability
covers every fall and ends only on the game's touchdown event. In the session `20261225_055733` a sync took the fast
Spyro out of the water: the end of the swim is a fall, the import then set mode Walking, and he stood there with
`Character.MoveState.Jumping` active and the falling animation for the rest of the session, while the import reported
"spyro ok". The jump and swim abilities are compared since.

The last 0.1 s of a mirror import puts Spyro where the source's is **now**: its latest note, moved on by its speed over the
note's age. The comparison that follows is against that place.

**Skateboarding** is custom movement mode 6/4. Only the skateboard ability (`GA_Spyro_Skateboard`) sets it, with the board, its
camera and its jump, so the import does not write the mode: it lets the nearest `BP_SkateboardTriggerVolume_C` start him
(`ForceEnterTrigger`), and ends the ability by `OnSetSkateboardState("None")` when the source is off the board.

A **sublevel reload** comes first only when the source has something that is gone here and that no call can bring back
(`syncstate.missing`): a placed enemy alive there and dead here, a level actor, a chest broken here with its gems still
lying there. A chest whose gems are gone is replaced without one. It adds about 1.5 s. Not for:
- a collected gem or a dead enemy's body: a reload brings back neither;
- what a reload was already run for and did not bring back, until it is there again or the level changes;
- a challenge under way (either Spyro skates, or both games have the same spawned enemies): next section;
- boss arenas (`levelreset.byTravel`);
- a level whose quest script runs (Spyro 3): a reload starts the quests over. What is gone stays gone and is listed.

After a reload the import also
- sends the level-start events (`lib/playerready.lua`),
- asks Spyro 3's quest manager to start the level's quest script again (`QuestLevelManager:OnGameStateChanged(7, 3)`,
  what a level entry does). Without it no Spyro 3 NPC can be talked to or walks its route: Hunter at the skate parks
  and Crazy Ed in Lost Fleet are driven by that script, not by a Blueprint (`docs/probe.md`, "A reload kills the
  level's quest script"),
- restores references into sublevels a reload leaves alone. The level's exit portal arch points at the return portal
  in `LS###_Transport`; `levelstate` could not resolve that and left the arch without its portal.

## A challenge under way: Sunny Villa's lizards (2026-12-25, session `20261225_104706`)

Seven imports in LS302, each with a reload and 6 s long, each with 4 or 5 categories different at its end, once 1546 units
apart. What the "30 things gone" were, from the state files:

| Things | What | Why a reload could not help |
|---|---|---|
| 13 | bodies of Rhynocs dead in the source too | the import itself removes them again after each reload |
| 13 | those Rhynocs' gear (9 `BP_CowardRhynocShield_C`, 4 `BP_BigChickenWeapon_C`) | goes with the body |
| 4 | gems only the target had collected | the save's record keeps them collected |

Later 3 gems and the chest `Basket5_5743`: an import had replaced it, and the fresh one has another name. The first
import (4 things gone) most likely reloaded for gems alone; its names were not logged. They are now.

- **The reload ended the minigame.** The lizards are spawned by the placed `BP_ScarletLizard_Controller_C`. After the first reload the
  target's character trace has none until the session's end, while the source still met them. Before it they had the same names and
  places in both games, so spawned enemies of one name and class are now compared (`challenge`), and one caught in the source is
  caught in the target by its `Death` state.
- **The time went into waiting.** The reload took 0.7 s; 4 s were spent waiting for the treasure count to equal the source's, which
  a target that is ahead never does, and Spyro ran free meanwhile. More than the source's now ends the wait.
- **Skating**: only the movement mode was copied, without the ability.

Offline only so far (`probetools_sync_props.lua`, `probetools_spyroplace_props.lua`, `syncstate_test.lua`). Only the game can show
that the volume starts him in the middle of the park, that the board and camera are right, and that the challenge counts a
lizard killed by its state: `mirror_sync.ps1 -Level LS302`.

## Facts the import relies on (measured 2026-12-24, Stone Hill, `mirror_facts.ps1`)

- **A collected gem is not destroyed.** It is parked at the world's origin with collision off
  (`CollectionSequenceState` 4, back to 0 after a reload, still parked). All 54 placed gems exist the whole time. "Still
  there" is therefore: sequence state 0 and collision on. In Sunny Villa (Spyro 3) collected gems do leave the list of actors.
- **A reload does not bring a collected gem back**: its record stays, the level's treasure count stayed 64.
- **The per-colour gem counts (inventory types 2-11) are not level counts.** With the same gems present, two copies
  read 84/252/126 against 90/270/135: the same numbers times 14 and times 15. Unexplained; the import compares the
  treasure total only.
- **A spawned character has another name in each game** (`SaveFairy_C_0`), so only placed characters are compared. A challenge's enemies are the
  exception: spawned in one order, they had the same names in both.
- **A chest without a state yet has a null `CurrentState`**; asking it for its name crashes the game past `pcall`.

## What cannot be synced

| What | Why |
|---|---|
| A gem, egg, orb, dragon or talisman collected **only in the target** | the save record cannot be removed, so the target's count stays ahead until the source collects it too |
| A challenge's enemy caught **only in the target** | no reload brings it back without ending the challenge; `challenge` stays different |
| Spyro's ability in progress (a charge, glide, flame, headbash under way) | only the movement component's state is copied; the ability starts again with the next input |
| Characters the game spawned (fodder, the fairy, thrown things) | their names differ per game; they are left as they are |
| Wandering characters after the sync | placed where the source has them, then each game's random AI goes its own way |
| Game-wide totals from other levels, lives | the copies' saves; give both games the same save before a session |
| Latent delays, arrays and maps inside Blueprints | `levelstate`'s limits (`docs/findings/replay-world-state.md`) |
| A level the target is not in | the import refuses: travel first |
| Boss arenas, when the target is ahead | no reload there; the live part still applies |
| Active power-ups (superflame, superfly and their gate timers) | not built: only the spirit count is copied |
| Spyro 3 quest progress (which NPC task is done, eggs handed out) | the quest script starts again from the save's quest board; nothing of the source's script is copied |
| Sublevels only one game has streamed in | their gems and characters are left alone in the target |
| An import during a level replay or recording | not guarded; do not sync while a take runs |

## Measurements (2026-12-24, `tools/tests/game/mirror_sync.ps1`)

The test starts two spare copies in a level with one save, the source at 30 FPS and the target at cap 320. In the
source it collects four gems by putting Spyro on them, breaks a chest and kills an enemy; in the target it breaks
another chest and kills another enemy, so the target is ahead and the import must reload. Then `sync-export`,
`sync-diff`, `sync-import`, and each category is compared. A second round collects two more gems in the source and
presses Insert there with both games in mirror mode.

| Level | Test | First import (with reload) | Insert round | Target started after the export | Target FPS at cap 320 | Checks |
|---|---|---|---|---|---|---|
| Stone Hill LS102 | `20261224_215337_573` | 2.3 s, 0 categories differ | 0.6 s, 0 differ | 0.06 s | 267 | 17 of 17 |
| Colossus LS204 | `20261224_220114_278` | 2.5 s, 0 differ | 0.7 s, 0 differ | 0.15 s | 216 | 17 of 17 |
| Sunny Villa LS302 | `20261224_215622_890` | 2.4 s, 0 differ (quest scripts 1 of 4 running, as in the source) | 0.6 s, 0 differ | 0.11 s | 206 | 17 of 17 |
| Summer Forest LS201 | `20261224_222116_539` | 2.4 s, 0 differ | 0.7 s, 0 differ | 0.12 s | 230 | 17 of 17 |

Compared per run: Spyro (6 values), 11 counters, the spirit count, every placed gem, chest and enemy, the living
characters' places and states, dropped gems, and 86 to 205 level actors. Logs and state files: the main checkout's
`build\mirror\sync_<level>_<stamp>`.

The first three ran one change before the last: the comparison has since stopped counting the talk prompts and icons
that turn to the camera (`cr:Prompt`, `cr:Icon`), the one check Summer Forest failed in the run before
(`20261224_220444_773`, 16 of 17).

- **The target did not reach 320 FPS** (206 to 267): the two copies ran beside the coordinator's other games. The
  cause was not looked into further; a sync copies state and does not depend on the framerate, but nothing here was
  shown at 320.
- **A removed actor stays listed until the next garbage collection.** `K2_DestroyActor` leaves it valid for UE4SS and
  in `FindAllOf`, and `IsActorBeingDestroyed` reads false for it; the object's pending-kill flag is what tells
  (`levelstate.destroyed`). Before that, goats, frogs and sheep the import had removed counted as alive for seconds.
- **Colossus goats and yaks, Summer Forest frogs and sheep and Sunny Villa's chasing Rhynoc do not die by the `Death`
  state**: the import removes them. Their death record and gem are then not as in the source.
- Earlier rounds that failed and why are fixed in the code as it is: a chest broken only in the target (reload), the
  exit portal's arch after a reload (`elsewhere`), shields attached to enemies, billboards right after a reload (the
  check waits 1 s), Blueprints' copies of the frame time, removed actors still listed.

**Out of the water and into it, by L2 on the virtual pad** (Summer Forest, `20261225_061412_621`, 26 of 26 checks; the
target on a slot-less copy reached 175 FPS of 320 beside other games, cause not looked into):

| Round | Target before | Target 2 s after the sync |
|---|---|---|
| control: mode only copied, source on land | swimming, mode 5 | mode 1, **jump ability active**: the bug |
| the same stuck Spyro, synced again with the landing | mode 1, jump active | mode 1, no jump or swim |
| landing, source on land | swimming, mode 5 | mode 1, no jump or swim |
| source swimming | walking | mode 5, swim ability active, as the source |

All at the water's surface; a dive (`Character.MoveState.Swimming.Underwater`) in either game is not covered.

**Not exercised by any run:** two games holding the level at different world offsets (every position in the file is
level-relative, both copies sat at the same offset each time), a paused target, a door switch pressed in
one game only (Summer Forest's are `levelstate` actors like the ones compared), health below full, talking to a
Spyro 3 NPC after an import with reload (only that a quest script runs again was read).

## Open

- **The shipped mod's NPC walk fix turned itself off once after an import with reload** (Colossus, test
  `20261224_205517`): `fixes\npcwalk.lua:91: attempt to compare TrivialObject with number`, a kept movement
  component at a reused address. Fixed 2026-12-25 (`npc-stalls.md`, "Sublevel reload").
- **The quest walk retry (`fixes/readjust.lua`) takes a talk's walk-in for the quest's walk** (LS315, 11:23:40): "the walk stopped
  1681 units short of its target; walking on", then Byrd ran across the level without input, in the fast game only. It takes
  the first path move of a level with a target set for its own, up to 3000 units away. Changed: only a move that heads
  for the target, and at most 500 units (the known case stopped 95 short).
- The level replay's reload does not restart the quest script (`lib/playerready.lua`); takes recorded after a reset
  were recorded with it dead, so that change needs its own check.
- Power-ups, and a kill that leaves the game's own record for enemies without a `Death` state.

## Flight races (2026-12-25)

LS325 in mirror play: the fast game's race ended 17 s in (why is open), and a sync 9 s later put its Spyro back in the air beside the
other one. A race that has ended has taken the controls: he hung there for 160 s with a frozen stick, rising 3 units/s. So in a flight
level or speedway a sync is refused (`import-failed`) while only one of the games is still flying (`syncstate.raceOver`). The race has to
be started again in both. Offline test only.

## Levels at different heights: Spooky Swamp (2026-12-25, session `20261225_142625`)

The sync reloaded the level, broke its quests and gave the sign skill point (38). One cause:

- A level loads at another place each time, in height too. The fast game had LS313 300000 units higher than the 30 FPS
  game ("apart 300000.0 units"). Only x and y were taken relative to the level, so the first import (14:50:05) moved 213
  level actors, the characters and Spyro to the other game's height, and he fell (1704 units/s).
- 22 enemies were then gone, so the next press reloaded the level (`gone=22`), and its quests started over.
- `LS313_SkillPointCheck` skips signs that no longer exist, so with all of them destroyed it counts every sign as broken.

Now places are relative in height too (`lib/levels.lua` and everything that uses its origin: sync, drift, pad takes,
nearby characters). Pad takes recorded before hold world heights; a height over 100000 is reduced to the level's when read.
**Level replays (`tools/replay.lua`), quicksaves and routes still store world heights**: a level replay recorded after going
through a portal can start at the wrong height. A sync also no longer reloads a level with running quests, and takes back
a skill point earned while it ran.

Game runs in LS313 (both copies had the level at height 0; three detours did not change that, so the **height fix is
offline only**):

| Run | What | Result |
|---|---|---|
| `20261225_145558_704` | default | no reload, quests 1/4 in both, no skill point, Spyro stands; one enemy and the treasure count (13 against 8) stay different |
| `20261225_145600_802` | reload forced | 0 categories differ, 216 level actors, quests 1/4, no skill point |

LS302 (`20261225_201515_772`) leaves the same: the enemy only the target killed, its weapon and 2 treasure. `mirror_sync.ps1` accepts exactly that.

Same session, judged by hand:

- **Race, LS334**: both starts were ~240 units apart because the fast game's race began ~0.4 s earlier. In the second race the gap stayed
  237-247 for the first 15 s, so the flying speed matches. The courses then met different obstacles. A press right after
  the start would line them up.
- **Scorch, LS326**: beaten at 30, lost three times in the fast game. They first parted when an enemy hit Spyro in one game and
  not in the other. Enemy timing; no framerate difference shown.
- **Agent 9, LS333**: his held jump was too low (`char-bentley.md`, "Uneven frames"). The other partings were enemy shots that
  hit in one game only. From 14:31 on the fast game kept restarting its own shooting section, whose progress no sync copies.
## Spooky Swamp again, and three more levels (2026-12-25, session `20261225_150626`)

LS313, LS311, LS322 and LS329, 34 syncs, takes `LS328_20261225_150712` (30) and `_150713` (fast).

- **Spooky Swamp's syncs held**: 12 presses, no reload, quests 1/4 in both throughout, no skill point line, Spyro stood after each. The level had
  loaded 300000 below the hub in both games, so places relative to the level work at another height. The two games had the **same** height,
  so the case that failed before (different heights) is still offline only.
- **What stays different after a press**: a gem or an enemy the fast game already took and the 30 FPS game still has, and with it the treasure
  count. That needs a reload, which running quests and spawned enemies forbid.
- **Partings**: 48 where the games went from under 16 to over 60 units apart. 14 were the charge release fix (`charge-release.md`).
  Most of the rest that were looked at: an enemy or a wall hit in one game only, in either game about equally often.
- **Ice, LS311 (15:23:00)**: a charge that lands on ice slid on ~30 units/s slower in the fast game. Fixed: `ice-landing.md`.
- **The fast copy averaged 227 FPS** (162-301 per minute) with both games running.
