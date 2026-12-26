# Defeat matrix (`tools/Get-DefeatMatrix.ps1`)

The stricter view of the roadmap's first "done" criterion (`docs/roadmap.md`). `tools/Get-Coverage.ps1`
(`docs/coverage.md`) counts an enemy as measured when a recording saw it near Spyro. This report counts it
only when a recording shows it **defeated** (a minigame: **finished**), at 30 FPS and at a high cap, by the
character who fights it there. Offline, about 10 s.

```powershell
.\tools\Get-DefeatMatrix.ps1                 # build\coverage\defeats.md and defeats.json, prints the summary line
.\tools\Get-DefeatMatrix.ps1 -HighCap 160    # what counts as "high" (default 120; uncapped always counts)
.\tools\Get-DefeatMatrix.ps1 -RefreshPlacements   # re-read the level maps (cached in build\coverage\placements.tsv)
```

Summary line (also `summary` in the JSON; the coordinator dashboard, `tools/Show-GameTestDashboard.ps1`, shows it as card "1b" with its own "record next" table, regenerating the JSON in the background like coverage): `enemies defeated at both caps:
N/M; bosses ...; minigames finished ...; fodder ...`.

## Rows

| Kind | One row per | Source |
|---|---|---|
| enemy (CES), fodder (CFS) | class x level | the level maps: an actor of the class placed in a map's PersistentLevel ("placed N"), or its Blueprint class imported by a map ("spawned": spawners, level scripts). `AssetDump --placements` over all 1471 `.umap` under `Plugins\Levels`, about a second |
| boss (CBS) | boss class x level it is placed in | the same placements. A boss folder also holds helpers (Metalhead's tesla coils, Crush's circles, Gulp's egg manager): they make the row but their death is not the boss's |
| minigame | named activity x level | the list below, checked against the game's own Blueprint for it |

The character is the level's: Spyro, or Sheila (LS306), Sgt Byrd (LS315), Bentley (LS324), Agent 9 (LS333),
Sparx (LS309, LS318, LS327, LS336). A sub-character section is a level of its own. The Colossus yeti
(CBS3009, LS321) is Bentley's boxing match. Minigame rows name their own player (Spyro flying, on a
skateboard, in the sub; Sheila's, Byrd's, Bentley's and Agent 9's challenges inside Spyro's levels).

### Minigames: the source

The wiki and guide sites refuse automated fetches (spyro.fandom.com 402, strategywiki.org 403, 2026-12-13),
so the list is the one the user supplied on 2026-12-13: a Google summary of the Reignited Trilogy's Orb
challenges, Egg minigames and bonus activities, per level. It is in the script as `$MinigameTable`, with
descriptive names. Left out: Spyro 1's egg thief chases (the thieves are rows of their own), the companion
and Sparx stages (their enemies and bosses are rows of their own), and egg fights against a boss class
(Sleepyhead, the twin dragons, the Ox, which are boss rows).

Each row also names, where one exists, the game's own Blueprint that runs it, found in that level's maps
(`HockeySetup_Blueprint_C`, `BP_Orb_Turtle_Controller_C`, `BP_SkateboardRaceChallenge_C`,
`LS331_design_minigame_tank_C`, a map of its own such as `LS329_Whack_A_Mole`...). The "In level" column
shows that class, or `list` when none was identified; a pattern the maps do not have reads
`list (class not found)` and is listed under the summary. First run: 81 of 122 have their class, 41 are
from the list alone, none missing.

### Random AI column

`tools/random-ai.txt` lists the characters whose AI draws at random from the CRT `rand()`, which nothing
can seed. From `tools/Scan-RandomStates.ps1` over the 1438 Blueprints with AI states (2026-12-13, branch
`claude/epic-cartwright-9a767e`; the NPC-stalls session sent it). `wander` is a state with MovementMode
Wander, and every fodder class wanders through `BP_Base_Fodder_C`. `moves` is a weighted draw between
moving and standing, or between routes. `idle` means random idle variants only: no movement, but when the
next move or attack starts shifts. Such a character parts from its recording even at 30 FPS. A
30-vs-high comparison of it is noise unless the replay fed the draws (`lib/npcmoves.lua`, config
`REPLAY_RANDOM_AI`, on that branch; the take must be recorded with it). A defeat still counts, but read the
column before blaming the framerate for a difference. First run: all 84 fodder rows wander, 11 enemy rows
wander and 17 draw their moves, 51 enemy rows only draw idles, and 7 of the 28 boss rows draw something.

## What counts as a defeat

Decided from the data on 2026-12-13:

- **Actor traces cannot show a defeat** (every replay take's `*_actors.csv` before 2026-12-13). A killed
  enemy is not freed: it stays in the level as a dead actor and keeps its rows (Zephyr's birds,
  `lib/actorstart.lua`). Of 290 traces, the only characters whose rows stop early went in groups at the same
  instant (Zephyr's birds at ~27.5 s in every uncapped run of take LS213_20261119_151147) or are spirit
  particles: a sublevel streaming out, not a kill.
- **The world tour does show them.** `autotest_anims.csv` samples the stop's target (`who=target`) every
  0.1 s with its `FalconEnemy` state. A **tour defeat** is a stop and pass whose target is seen in a living
  state and then in a death state: `Death`, `Dead`, `InstantDeath`, `DeathByFire`, `LaunchToDeath`,
  `Death_*` (`Death_GemDrop`), `BeastKilled`, `Shell_Destroy` (every state the 2026-11 and 2026-12 tours
  logged for a target was read). Not a defeat: `Explode` (a bomber's own attack), `*Burned` (an enemy that
  takes a second hit), and a target already dead when the stop starts (a corpse a previous stop left). Any
  script counts, not only flame and charge: a TNT rat walked into dies too. Sources: `build\tour\*\` and
  the probe folder's `autotest_anims_*.csv` and `minigame_anims_*.csv`.
- **Replay takes from 2026-12-13 on** carry a death log (below). A **replay defeat** is a `# death` line
  within `-DefeatRadius` (2000 units) of the player. The recording's cap is read from the death frame's dt,
  a run's from its file name (`run0` = uncapped).
- **Manual** (`tools/defeats-manual.json`): a hand-checked entry, for what no log shows yet (a minigame
  finished, a boss beaten): level, `minigame` or `class`, cap (0 = uncapped), take, note (the proof).
- **Mirror play** (`docs/mirror-play.md`), from 2026-12-26 on: a session keeps the save both games started from
  (`start.sav`) and each game's save at the end (`A_end.sav`, `B_end.sav`). `tools/SaveEggs.ps1` lists the Spyro 3 eggs
  and the flight levels with all five rewards that each game won in between, and names the boss or minigame that gives
  them. An egg no row names is listed under the report's summary. Not read: Spyro 1 and 2 bosses, orb challenges, and
  the enemies killed.
  - A win counts only the first time, because an egg the starting save already holds proves nothing: beating Scorch
    again needs a save slot without his egg, or a manual entry.
  - A minigame with two eggs needs both in one session.
- **Not counted**: animtest (the test room plays death montages, nothing is defeated), and the probe log
  (it has no kill lines).

30 FPS is a cap of 45 or less; "high" is `-HighCap` or more, or uncapped. A status is `both`, `30 only`,
`high only` or `none`.

## The death log (`lib/actortrace.lua`)

Every replay recording and run that traces the characters (config `REPLAY_ACTORS`) now also asks
`IsDead` of 4 living characters a frame, round robin (Zephyr's 52 go round in 13 frames), and the first time
one answers yes writes a comment line into the same `*_actors.csv`:

```
# death,t,name,class,x,y,z,dist,who,charging,montage,state,dt
```

`dist` is from the player, `who` the played character's class, `charging` and `montage` what he was doing
(a flame shows in the montage), `state` the enemy's `FalconEnemy` state as it died, `dt` that frame's delta
time. The header has a `# deaths,on` line, so a trace with none reads "nobody died" rather than "made before
the log". It is a comment line, not a sibling file, because the tools that pick a run's trace take
`replay_<take>_run*.csv` but not `*_actors.csv`; every reader of the actor traces skips `#` lines past the
header. A character dead at the start, one without `IsDead`, and one that was freed are never asked.
`lua tools\tests\actortrace_deaths_test.lua` checks it against fake characters.

Run in game 2026-12-13 through the coordinator (`tools\tests\game\deathlog_check.ps1`, slot a, 110 s), at 30:
`LS213_20261119_151147` and `_150914` wrote the header and no deaths (nothing died during those runs; their
victims were already dead in the ref headers), and `LS213_20261119_145814` wrote
`# death,3.66668,BP_CES2038_BreezebuilderChick2_3381,BP_CES2038_BreezebuilderChick_C,...,150.6,BP_CPS1999_Playable_C,false,,Death,0.03333`
and logged "1 traced character(s) died during the run", with no Lua errors. Older takes have no death log
until they are replayed again; the matrix counts a replay defeat only from runs made since.

## Record next

Per gap, in this order: **minigame take** for a minigame; **hand take (boss)**; **hand take (flight)** in a
flight or speedway level; **hand take (<character>)** in Sheila's, Sgt Byrd's, Bentley's, Agent 9's or a Sparx
level; **hand take (<weakness>)** for an enemy only a power-up, a headbash or another character can kill
(Weakness column, below); **kill run** when the route has a flame or charge stop for the class in that level;
**kill run (hunt)** otherwise (the kill run's hunt finds it alive in the level). The table ranks level x
method by bosses, then gaps. Every hand take is also listed, per level, in `build\coverage\hand-takes.md`: the
list for the user to record by hand (a level replay take that kills it at 30; its replay at a high cap is the
other half).

## Weakness (`tools/Get-EnemyWeakness.ps1`)

How each enemy can be hurt is in its own Blueprint: the `FalconEnemyComponent` (global triggers) and each
`FalconEnemyStateComponent` (one per state) hold triggers that name the damage they react to
(`ReceiveDamageTypes`, gameplay tags), optionally the component that must be hit (`ReceiveDamageComponents`),
and the state they go to (`NextStateName`); a state can list `Immunities`. The Stone Hill ram, for one, goes to
`LaunchToDeath` on `Damage.Charge, Damage.Fire, Damage.SuperFire, Damage.SuperCharge`. The tags seen across
the 485 enemy, boss and fodder Blueprints include `Damage.Fire`, `Damage.Charge`, `Damage.Fire.Back` (flame
from behind only: front armour), `Damage.Charge.Front`, `Damage.HeadBash`, `Damage.SuperFire`/`SuperCharge`
(a power-up), `Damage.IceBreath`, and sub-character damage (`Damage.SgtByrd`, `Damage.Agent9.*`,
`Damage.Bentley.Club.Smash`, `Damage.Turret`, `Damage.Friendly`).

`Get-EnemyWeakness.ps1` (about 45 s the first time, dumps cached in `build\weak\`) merges each Blueprint with
its parents (a child's component overrides the parent's of the same name), takes the damage that leads to a
death state (else any damage) and the first state's immunities, and gives each class a method: **flame**
(fire or plain damage), **charge** (charge and no fire: metal, big), **flameBack**, **headbash**, **powerup**
(only super fire/charge or ice breath), **character**, **other** (barrels, lava, zaps), or **none** (nothing in
the state machine: damage handled in Blueprint code, as the Glimmer indigo lizard's `OnDamage`, or not an
enemy). First run: flame 239, none 171, charge 40, powerup 28, headbash 2, flameBack 2, other 2, character 1.
It writes `build\coverage\weakness.md` and the probe's `tools\worldtour\weakness.lua` (committed: the game
copies have no AssetDump). The matrix's Weakness column is the most hopeful method among a class id's
Blueprints.

## Kill runs (the world tour's kill mode)

`autotest` option `kill` (`ue4ss\DevMods\SpyroFpsProbe\Scripts\tools\worldtour\kill.lua`, plan.lua's
`killStops`): one stop per enemy and fodder class per level, taken from the route's flame or charge stop at
it, its script replaced by the class's kill plan:

| Weakness | Tries, in order (a fresh walk-in each) |
|---|---|
| flame | killFlame, killFlame, killCharge |
| flameBack | killFlameBack x3 (put behind the target, then flame) |
| charge | killCharge x3 |
| none | killFlame, killCharge, killFlame |
| headbash, powerup, character, other, and Spyro 1 and 3 egg thieves (chase; Spyro 2's thieves fight) | not tried: logged to `autotest_killskip.txt`, a hand take |

`killFlame` is four flames a second apart; `killCharge` a 1.6 s charge from 350 units. A stop ends 1.5 s after
the target reaches a death state (so the samples show it) or after its last try, and logs
`autotest: kill <level> stop <n> <class> <method> at <cap> FPS: KILLED by <script> on try <n>` or `not
killed after <n> tries`, also into `autotest_kills.txt`. After a level's route kill stops a **hunt** marker
adds a stop beside the nearest living actor of every wanted class the route has none for (up to 12; mostly
fodder, which the scan never made stops for). There are no lead stops. Bosses, NPCs, flight levels and other
characters' levels are never attacked.

From a session, one request per level, 30 FPS in the game copies:

```powershell
.\tools\Queue-KillRuns.ps1 -WhatIf      # the levels with kill-run gaps, split into parts above 16 stops
.\tools\Queue-KillRuns.ps1              # -Wait waits for them all and prints each result
```

`-Cap 320` queues the same runs at a high cap: `-Exclusive`, 300 s budget, and by default only the levels with a
class a kill run killed at 30 and nothing has at a high cap. The tour needs the probe's `mode full`, so
`tour_part.ps1` only turns the per-frame trace CSV off, and it prints the framerate the stops reached
(`reached at cap 320: ...`). The matrix files a kill under the cap, not under the framerate reached.

Each run writes `build\kills\<level>_<cap>[_p<K>of<N>]\` in the main checkout (`autotest_anims.csv`, `autotest.log`), which the
matrix reads, as it reads `build\tour\` and `build\s3tour\` in every checkout (this one, main and each
worktree). `lua tools\tests\killplan_test.lua` checks the plan offline. A second pass over some levels takes
`-Suffix r2` (folders `<level>_30_r2`), so it adds to the first pass's results instead of overwriting them.

## Kill runs, first pass (2026-12-14)

70 requests (69 levels, LS322 in two parts) at 30 in copies a-d and the main game, about 75 min of queue.
65 ran to the end. Four Spyro 2 levels never started: LS201, LS202, LS204 and LS205 stayed in a text box for
the coordinator's 120 s settle, so the test never ran. LS329 crashed in the game itself, a null read at
`Spyro-Win64-Shipping.exe+0x1EF4627` with no UE4SS frame on the stack.

- **219 of 283 attacked classes killed**:

  | Killed by | Try 1 | Try 2 | Try 3 |
  |---|---|---|---|
  | killFlame | 116 | 13 | 5 |
  | killCharge | 11 | 5 | 5 |

- **64 not killed**, by weakness: flame 48, charge 8, none 7, flameBack 1. Most are hunt stops at fodder that
  flees: sheep, frogs, rabbits, ducks, birds, flies. Others are flyers, such as the flying gecko, mosquito,
  cupid and flying ghost rhynoc, or enemies that are no target until something else happens, such as
  the TNT boxes and the seashell rhynoc's shell.
- **50 stops skipped**, with no result line:
  - 45 "teleport never landed". 24 of them were a retry judged against the stop's original spot while
    Spyro stood beside the target (fixed: a retry's spot is where he stands, and a skipped kill stop now
    logs its `not killed` line). 8 came right after the enemies were put back, 13 elsewhere.
  - 5 spots over a drop.
- **The matrix after it**:
  - Enemies defeated at 30: 111 of 299 (40 at both caps, 71 at 30 only), was 47 on 2026-12-13.
  - Fodder: 35 of 84 at 30, was 0.
  - The "30 only" rows still need the same kills at a high cap.
- **Gaps left in the levels that ran: 119.** 72 are classes the route has a stop for but the run never
  attacked (the skips above). 47 are classes the hunt found no living actor of, all spawned or in a sublevel
  that was not loaded.

## Kill runs, second pass (2026-12-14, `-Suffix r2`)

38 requests: the 37 levels with a skipped stop, which includes the four that never started and LS329. All
38 ran to the end; this time the Spyro 2 text boxes cleared and LS329 did not crash.

- **Results**: 186 classes killed and 85 not killed. 50 stops were still skipped as "teleport never landed"
  and 6 as over a drop. The retry fix worked: these skips are now first tries, and each logs its
  `not killed ... (skipped, ...)` line.
- **The matrix after both passes**:
  - Enemies defeated at 30: 118 of 299 (40 at both caps, 78 at 30 only).
  - Fodder: 47 of 84 at 30.
- **Still not killed**, recurring kinds:
  - flyers: gecko, cupid, flying ghost rhynoc, flying beaver, vulture;
  - swimmers and divers: octopus, seahorse, swimming rhynoc, diving duck;
  - enemies a hit only stuns or turns away, or that are no target until triggered: box turtle, clock fool,
    gnorc sentry, TNT boxes, the seashell;
  - Toadstool mushrooms;
  - ceiling ninja rhynocs.
  These go to the hand-take list unless a later kill mode handles them.
- **Open:** a first-try teleport that never lands (about 1 stop in 6). Most of these follow the "putting
  enemies back" sublevel reload. Each run leaves the class untried, so the only cure so far is running the
  level again.

## Kill runs at 320, Spyro 1 (2026-12-22)

LS115 as a trial, then the 25 other Spyro 1 levels with a class killed at 30 only, exclusive in the main game, vsync and
shadows off; then a second pass (`-Suffix r2`) over the 7 levels with a miss. 33 runs, no crash. Spyro 2 is below; Spyro 3
has not been run.

- **46 of the 51 rows killed at 30 now have a kill at 320.** Enemies at both caps 44 → 78 of 299, fodder 0 → 12 of 84.
- **Framerate reached**: 300-317 FPS at most stops. Short in LS107 (260-277, both passes); single stops lower in LS114
  (282, 292), LS126 (265), LS128 (271) and LS118 (240 in the second pass, 313 in the first), not looked into.
  - LS107: `tools\tests\game\spot_fps.ps1`, uncapped and standing. At the level start 380-416 FPS with the probe off,
    but 294-308 beside the cannon gnorc and 308-333 beside the army gnorc. So the level itself does not hold 320 there,
    and other processes used 0.5-6% of the CPU. The probe's full mode costs up to ~35 FPS more (one 181 reading did not
    repeat).
- **Five rows left, none shown to be the framerate**:

  | Row | At 320 (two passes) | At 30 |
  |---|---|---|
  | LS112 red dress lady | never hit, twice | never hit once, killed once |
  | LS118 green druid | never hit, Spyro died in the third try, twice | the same in its kill run; its kill at 30 is from a tour |
  | LS127 puffer bird | Spyro died before the first flame, twice | the same once, killed once |
  | LS127 gnorc balloonist | teleport never landed, twice: never attacked | killed twice |
  | LS124 strongarms | walked off an edge during the first attack, twice | killed on try 2 once; survived two flames in the other run |

  The balloonist is the one row missed only at 320 (its stop never started), so check that one first.
- These runs show that a class can be killed at 320, not that the fight plays as at 30.

## Kill runs at 320, Spyro 2 (2026-12-23)

The 21 Spyro 2 levels with a class killed at 30 only, exclusive in the main game and copies, vsync and shadows off; a
second pass (`-Suffix r2`) over LS216, LS223 and LS225.

- **45 of the 46 rows killed at 30 now have a kill at 320.** Enemies at both caps 78 → 104 of 299, fodder 12 → 31 of 84.
  Left: the small snail elephant (`CES2053B`) in LS223, never hit at 320 in either pass.
- **Median framerate of the stops** (first good run): LS201 297, LS202 314, LS203 271, LS204 313, LS205 275,
  LS206 301, LS207 306, LS210 304, LS211 302, LS212 204, LS213 277, LS214 286, LS215 303, LS216 290, LS217 279,
  LS218 312, LS222 314, LS223 291 and 294, LS224 307, LS225 313, LS226 305. LS212, LS203, LS205, LS213 and LS217
  also measure under 320 standing still (`frame-rate-ceiling.md`); no new measurement was made here. Single
  stops at 178 (LS201) and 48 (LS206) are unexplained.
- **12 runs of the first pass never started their stops**: a preloaded copy that waits frozen more than about 55 s
  was stopped as idle seconds after it thawed. Queued one at a time, all 12 passed. Fixed 2026-12-24: only time
  since the script started counts (`gametest.md`), and `Queue-KillRuns.ps1 -Wait`, which threw, waits for the results.
- LS223 part 2/2 crashed once in UE4SS (`FFieldClassVariant::GetFName`, a property read from Lua) right after
  "putting enemies back"; the rerun passed.

## The player's own sessions (2026-12-25)

The mirror-play sessions of 2026-12-25 and the hand takes of 2026-12-23 and -24 were not counted: the report read only
`replay_LS*` traces and tours, and a mirror session writes `pad_*` traces, which log no deaths and no eggs. Their wins are
in `tools/defeats-manual.json`, each with its proof: an egg in the copy's save (copied from the 30 FPS game's save at the
start of the last session, so what was won before it was won at 30), the treasure count per segment, or the egg scene
(game state 5) at the end of a fight.

- **Bosses 0 → 4 at 30**: King Crawdad, Spike, Scorch, Sleepyhead. Crawdad also at 320, by the copy's own egg scene.
  At 320 Scorch beat the copy on every try, and Spike and Sleepyhead ended without an egg scene.
- **Minigames 0 → 9 at 30**, none at 320.
- **Fought but not won in either game**: Buzz (left after 266 s) and the Fireworks Factory dragons (left after 106 s).
  Sunny Villa's skating (700 s) has no egg either.
- **Open**: whether the copy won Honey Speedway's boat chase. Its segments look like the 30 FPS game's, but nothing
  proves the egg.

## First run (2026-12-13)

Enemies defeated at both caps 28/299 (19 at 30 only, 16 high only), bosses 0/28, minigames finished 0/122,
fodder 0/84. Every defeat so far is from the tours (393 stop defeats); no replay has the death log yet.
Tour gaps are in 64 levels; the hand takes that close most are the bosses (Gulp's Overlook, Ripto's Arena
and Crush's Dungeon first) and the Sparx levels.

## Self-test

```powershell
powershell -NoProfile -File tools\tests\Test-DefeatMatrix.ps1
lua tools\tests\actortrace_deaths_test.lua
```

The first builds a fixture (content, placements, route, a tour, replay traces with and without the death log,
a manual entry) and checks each rule: death after a living state at 30 and high, a corpse and `Explode` not
counting, a boss helper not being the boss, the replay radius, the sub-character, minigame evidence, the
record-next method and the summary line.
