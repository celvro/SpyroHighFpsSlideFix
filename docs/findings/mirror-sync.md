# Mirror play: taking over the other game's level state (sync)

In mirror play one game runs at 30 FPS under the player's hands and a second copy at a high cap gets the same pad
input (`docs/mirror-play.md`). When the two part, one press makes the fast game take over the slow game's level:
the probe's `tools/sync.lua` (commands and file formats in its first lines, state model in `lib/syncstate.lua`).

## Using it

- `mirror role=source dir=<folder>` in the 30 FPS game and `mirror role=target dir=<same folder>` in the fast one
  (the launcher sends both). Then **Insert**, or **both stick buttons together (L3+R3)**, in the source.
  - The game uses each stick button alone (L3 has Sparx point at treasure) but not the two together, so a press also
    does what each does alone, once. Insert is free in the game, the probe and UE4SS.
  - The source writes a state file and `sync_request.txt` into the folder; the target looks for the request every 0.1 s.
    No watcher script.
  - For 12 s after a press the source also writes where its Spyro is, ten times a second (`sync_spyro.txt`), so the
    target ends where the source is now, not where it was at the press.
  - A press while the source is paused is kept and runs with the next unpaused frame; a paused target imports when it
    is unpaused. The probe does not run its frame while the game is paused.
  - Insert in a game that was not given `mirror role=source` does nothing.
- By hand: `sync-export [<file or folder>]`, `sync-diff <file>` (compares, changes nothing), `sync-import
  [reload=auto|always|never] <file>`.
- Each step appends a line to `sync_events.txt` in the folder (`export`, `import-start`, `import-done` /
  `import-failed`), with `utc=<Unix seconds with a fraction>`: the pad trace's shared clock (`syncstate.utc`).
  `GameplayStatics:GetAccurateRealTime` counts from each process's start and is not shared.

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

A **sublevel reload** comes first only when the target is ahead of the source in something no call can undo: a placed
enemy dead here and alive there, a chest broken here and whole there, a level actor gone. It adds about 1.5 s. Boss
arenas are never reloaded (`levelreset.byTravel`).

After a reload the import also
- sends the level-start events (`lib/playerready.lua`),
- asks Spyro 3's quest manager to start the level's quest script again (`QuestLevelManager:OnGameStateChanged(7, 3)`,
  what a level entry does). Without it no Spyro 3 NPC can be talked to or walks its route: Hunter at the skate parks
  and Crazy Ed in Lost Fleet are driven by that script, not by a Blueprint (`docs/probe.md`, "A reload kills the
  level's quest script"),
- restores references into sublevels a reload leaves alone. The level's exit portal arch points at the return portal
  in `LS###_Transport`; `levelstate` could not resolve that and left the arch without its portal.

## Facts the import relies on (measured 2026-12-24, Stone Hill, `mirror_facts.ps1`)

- **A collected gem is not destroyed.** It is parked at the world's origin with collision off
  (`CollectionSequenceState` 4, back to 0 after a reload, still parked). All 54 placed gems exist the whole time. "Still
  there" is therefore: sequence state 0 and collision on.
- **A reload does not bring a collected gem back**: its record stays, the level's treasure count stayed 64.
- **The per-colour gem counts (inventory types 2-11) are not level counts.** With the same gems present, two copies
  read 84/252/126 against 90/270/135: the same numbers times 14 and times 15. Unexplained; the import compares the
  treasure total only.
- **A spawned character has another name in each game** (`SaveFairy_C_0`), so only placed characters are compared.
- **A chest without a state yet has a null `CurrentState`**; asking it for its name crashes the game past `pcall`.

## What cannot be synced

| What | Why |
|---|---|
| A gem, egg, orb, dragon or talisman collected **only in the target** | the save record cannot be removed, so the target's count stays ahead until the source collects it too |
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

**Not exercised by any run:** two games holding the level at different world offsets (every position in the file is
level-relative, both copies sat at the same offset each time), a paused or swimming target, a door switch pressed in
one game only (Summer Forest's are `levelstate` actors like the ones compared), health below full, talking to a
Spyro 3 NPC after an import with reload (only that a quest script runs again was read).

## Open

- **The shipped mod's NPC walk fix turned itself off once after an import with reload** (Colossus, test
  `20261224_205517`): `fixes\npcwalk.lua:91: attempt to compare TrivialObject with number`, a kept movement
  component at a reused address. Not seen again in six later runs. Until it is fixed, a mirror session's fast game
  may lose that fix after a sync.
- The level replay's reload does not restart the quest script (`lib/playerready.lua`); takes recorded after a reset
  were recorded with it dead, so that change needs its own check.
- Power-ups, and a kill that leaves the game's own record for enemies without a `Death` state.
