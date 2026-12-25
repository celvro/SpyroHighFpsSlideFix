# Coverage report (`tools/Get-Coverage.ps1`)

Measures the roadmap's first "done" criterion (`docs/roadmap.md`): every level, playable character,
minigame, boss and enemy class measured at 30 FPS and at a high cap. Offline: it only reads what the
other tools already wrote, so it needs no game and runs in about 30 s.

```powershell
.\tools\Get-Coverage.ps1                 # writes build\coverage\coverage.md, prints the counts
.\tools\Get-Coverage.ps1 -HighCap 160    # what counts as "high" (default 120; uncapped always counts)
```

`tools\Get-CoverageBoard.ps1` runs it with the defeat matrix and writes both as one file for the Mod bug board
(`docs/phone-workflow.md`).

From any worktree it reads the main checkout's `build\`
(`-BuildDir` overrides). The probe folder is read in place and opened shared, so it can run while the
game is writing a trace.

## The report

- **Summary**: entities (a level x a character, or a level x one of Spyro's abilities) by status, levels
  with nothing missing, the same per column, and character classes measured anywhere, per category.
- **Record next**: levels ranked by never + partial + 2 x open, the first gaps in each and how to fill
  them (the tour, a hand take for flight / play-as / minigames, the animation test room or a replay take
  for fodder, which the tour skips, a replay take for a character with no route stop), then one `Tour-Unattended.ps1 -Caps 30,30,320 -Levels ...` line for the ones the tour
  reaches, and the bosses / enemies / fodder / players the route reaches that nothing has measured.
- **Level matrix**: one row per level. Spyro's cell lists his abilities there (struck through: never;
  `(O)` open, `(F)` fixed, `(E)` explained, `(p)` partial). The other columns (Playables, Enemies, Fodder,
  NPCs, Bosses, Minigames, Other actors) read `covered/expected`, then counts of each note.
- **Open**: every open entity and what makes it open (a findings doc, or a tour's cross-check).
- **Character classes never measured**: per category, split into "seen" (a route stop or a trace has
  it, with its levels) and "never seen" (cutscene-only, spawned later, unused).
- **Replay takes read**, with the caps found for each.

## Statuses

| Status | Meaning |
|---|---|
| never | nothing measured it at any cap |
| partial | measured, but not at both 30 and >= `HighCap` (the 2026-11 tour's 160 pass skipped many Spyro 3 stops, so those read 30 + 60) |
| measured | 30 and >= `HighCap` (or a findings doc names it in that level) |
| open | a findings doc whose status is open names it, or the newest tour that measured it flagged it in its "Cross-checked" table |
| fixed | a fix module names the class, or a "fixed" findings doc names it |
| explained | a findings doc names it as matching 30 FPS / not worth fixing / not the framerate |

Notes on a measured entity, strongest first: fix module > open doc > fixed doc > explained doc > tour
flag. "Covered" in the counts is measured, open, fixed or explained.

## Sources

| Source | What counts |
|---|---|
| `routes.txt` seed | what each level should contain: every character the scan sweep found, by note |
| `build\tour\*\autotest.csv`, probe `autotest_*.csv` | a stop's note at its cap; the script played at an enemy (walk / flame / charge / hop / glide) also counts for Spyro's ability there |
| `build\tour\*\compare-autotest.txt` | the "Cross-checked" table only, per tour; a later tour that re-measured the stop without flagging it clears it |
| probe `minigame_*.csv` | same columns as the tour (none recorded yet) |
| probe `replay_takes.txt`, `replay_<take>_*.csv` | the recording's cap from its frame times, each run's from `run<cap>` (`run0` = uncapped = high); Spyro's walk, charge (`charging`) and hop (`pressed_jump`) from the recording; characters from each `*_actors.csv`'s `# actor` header, at that file's cap |
| `build\animtest\*\animtest.csv`, probe `animtest_<stamp>.csv` | class-wide only (the test room is not the level): counts in the class list, not the matrix |
| `docs\findings\*.md` + the table in `docs/index.md` | a class id (`CES1015`) and a level (`LS102`, or its name in prose) named in the same doc mark that entity with the doc's status; a doc naming no level only counts its classes as measured, class-wide. Ability docs by file name: `jump`/`glide` -> hop, glide; `charge` -> charge; `flame` -> flame; `slid`/`walk` -> walk; `flight` -> fly |
| `Scripts\fixes\*.lua` | a class id in a fix module is fixed wherever it was measured |
| unpacked `Plugins\Characters\{Boss,Enemy,Fodder,Npc,Player}\<id>_<name>` | the class list; every asset under a folder maps back to its id, so `BP_Cowlek_C` is `CFS2186_Cowlek` and `SaveFairy_C` is `CNS1154_SaveFairy` |
| unpacked `Plugins\Levels\LS###_<Name>` | the level list and names (falls back to LS101-135, 201-229, 301-337) |

Tables at the top of the script add what no file says: the flight levels and speedways (Spyro's only
ability there is "fly"), the levels played as someone else (Sheila, Sgt Byrd, Bentley, Agent 9, Sparx:
no Spyro abilities, one playable expected), and minigames the route has no stop for (turtle soup in
LS206, the Lost Fleet skateboard in LS320). Spyro and Sparx's own classes are never "another playable".

## Limits

- A findings doc's status is the whole doc's: `tour-2026-11.md` is "charge cluster open", so Cupid, which
  that doc explains as an arrow, still reads open in LS126/LS127. Narrow it by giving the explanation its
  own doc, or by naming the explained class in a doc with an explained status.
- Docs that write a class by name only (`Gulp`, `the rams`) are not matched; ids are. The fix modules
  carry the ids, so a fixed class is caught there.
- Expected characters are only as complete as the route: a level the scan sweep never scanned, or a
  character that spawns later, is missing from its row ("never seen" in the class list).
- Replay takes do not record flame, and hop and glide are not told apart.

## Self-test

```powershell
powershell -NoProfile -File tools\tests\Test-Coverage.ps1
```

Builds a fixture in `%TEMP%` (three levels, a few classes, two tours, a take, an animtest, docs, a fix
module) and checks each status rule, the asset-name mapping, the newest-tour rule and that missing inputs
read as never.

## First run (2026-12-12)

463 of 1100 entities covered (42%): never 307, partial 330, measured 396, open 34, fixed 28,
explained 5; 9 of 102 levels complete. Classes measured anywhere: players 4/16, bosses 11/30, enemies
103/289, fodder 10/51, NPCs 62/339. Most gaps are partial (Spyro 3 stops the 2026-11 tour only ran at
30 and 60, so one tour night at 30/320 over the "record next" levels closes most of them) and fodder,
which the world tour skips on purpose (`tools/worldtour/plan.lua`: a walk cycle and a death) and only
the animation test room or a replay take can cover. Whether fodder belongs in criterion 1 at all is a
roadmap call; the report keeps it in its own column so it can be read either way.
