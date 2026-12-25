# Several copies of the game at once

The game test coordinator (`docs/gametest.md`) used to own one game, and every queued test cost a restart of it, so the one game was the bottleneck. One window holding several levels is not possible (one world, one player controller, one Spyro), but several **copies of the game folder** can run side by side, each with its own mods deployed and its own saves, and the coordinator now runs one test per copy in parallel.

## Feasibility (2026-12-12)

Measured with `tools\tests\game\multicopy_feasibility.ps1`, queued through the coordinator while its game (the install, probe loaded) stood in LS102. The FPS figures come from the probe's frame counter (`ping`, 10 s apart in both games at once).

| Question | Answer |
|---|---|
| Does Steam allow a second copy, started directly? | **Only with `steam_appid.txt`** (996580) next to the copy's exe. Without it the exe quits within 4 s with exit code 53 and UE4SS's pattern scan fails (SteamStub never decrypted `.text`). With it, it starts at once: no Steam dialog, no "game already running", and Steam did not start the install instead. It started 5 s after the failed launch, while the install was running, so a copy needs none of the install's 15 s Steam settle wait. |
| Does it keep running? | **Only when started through its own `Spyro.exe`.** Started as the shipping exe itself, a copy dies **75 s after launch, every time** (5 of 5, title screen or in a level): access violation at `Spyro-Win64-Shipping.exe+0x2623`, no UE crash folder. The faulting code is a SHA-1 block routine (SHA-NI instructions, read from the decrypted exe in `build\exe`) restoring registers from a corrupted `rax`: a DRM check that breaks the process on purpose. Steam's launch environment (`SteamAppId`, `SteamGameId`, `SteamClientLaunch`, `SteamEnv`) did not help, nor did `-nosteam`. The copy's own `Spyro.exe` (the bootstrap the Steam entry runs; copied into the copy's root) with that environment kept it alive past 150 s (`tools\tests\game\multicopy_crash.ps1`). Through the launcher a copy runs even without `steam_appid.txt` (alive past 100 s, `multicopy_launcher_noappid.ps1`), which is how the install runs; whether Steam's environment is needed with the launcher was not tested, `Restart-Game.ps1` sets it. The install has always been running from `Spyro.exe` too (its game process is that launcher's child), so this check probably bit the install's direct launches as well. |
| Does SteamStub decrypt it? | Yes, with `steam_appid.txt`: `PS scan successful` 3 s after launch, mods loaded, and the probe's resume took it from the title screen into LS102 in 38 s. |
| Can each copy keep its own Saved state? | Yes: `-saveddirsuffix=<name>` (a string in the exe; UE 4.19 `FPaths::ProjectSavedDir`) moves everything to `%LOCALAPPDATA%\Falcon\Saved_<name>`. The copy wrote its save (`SaveGames\FalconSave.106.sav`), every user `.ini` and its crash-reporter config there, and **nothing** in the real `Saved` folder changed while it ran. `-userdir=` is also in the exe but was not needed. The real save was backed up first anyway (`build\saves\pre-multicopy-*`). |
| Disk | Creating a copy takes 1.2 s and 221 MB of real data; the 36 GB of paks are hard links (`fsutil hardlink list` shows both names). |

| FPS (probe loaded, 1920x1080 screen) | main (install) | copy |
|---|---|---|
| main alone, uncapped | 316.6 | — |
| both uncapped | 262.4 | 257.6 |
| main uncapped, copy at 30 | 317.1 | 30.0 |
| main at 30, copy uncapped | 30.0 | 317.2 |
| both at 30 | 30.0 | — (the copy had just died: the 75 s check below, as it was started directly) |

So a game at 30 costs the other nothing measurable (317 against 317 alone; 320 is the driver cap, `docs/findings/frame-rate-ceiling.md`), while two uncapped games each lose ~17%. Tests at 30 FPS can share the machine; anything that measures frame time or runs uncapped should not, hence `-Exclusive`.

## Making a copy: `tools\New-GameCopy.ps1`

```powershell
.\tools\New-GameCopy.ps1 -Name a          # C:\SpyroCopies\a, mods of this checkout deployed
.\tools\New-GameCopy.ps1 -List
.\tools\New-GameCopy.ps1 -Name a -Refresh # again over an existing copy (after a game or UE4SS update)
.\tools\New-GameCopy.ps1 -Name a -Remove
```

- **Layout.** `C:\SpyroCopies\<name>` (`-Root`, or `$env:SPYRO_COPIES_ROOT`; it must be on the install's volume). Hard links: `Falcon\Content\Paks\pakchunk*.pak` (36 GB), `Falcon\Content\Movies`, `Engine\` (third-party DLLs; the exe finds `steam_api64.dll` at `..\..\..\Engine\...`). Real copies: the shipping exe, `Spyro.exe` (the launcher a copy is started through), `dwmapi.dll`, `ue4ss\` with its mods (the probe's `Scripts` only, not its 13 GB of traces), the mod paks in `~mods` and `LogicMods`. The unpacked `chunk0..2` reference folders and `Win64\backup` are left out. A copy takes about a second and ~0.2 GB.
- **The probe's data.** A copy's probe folder is seeded with what the probe is driven by: `routes.txt`, `replay_takes.txt`, every take's `_inputs.csv`, `_ref.csv` and `_ref_actors.csv`, and `resume.txt`. Replays write their runs into the copy's own probe folder; a take recorded in a copy stays there.
- **Its own Saved folder.** A copy is started with `-saveddirsuffix=<name>` (in `gamecopy.json` at its root), which UE 4.19 turns into `%LOCALAPPDATA%\Falcon\Saved_<name>` (only letters and digits survive, hence the name rule). Saves, user config, logs and crash reports go there. It is seeded with the real save and user config.
- **`steam_appid.txt`** (996580) is written next to the copy's exe (`-NoSteamAppId` leaves it out). Without it SteamStub refuses the copy (exit code 53). It changes nothing for the install, which never sees the file.
- **Removing** checks the folder has `gamecopy.json`, lies under the root, does not overlap the install, runs no game and holds no junction or symbolic link, then deletes file by file: deleting a hard link removes that name only. It checks the install's pak sizes afterwards, and deletes `Saved_<name>`.
- **After a game update**, recreate every copy (`-Refresh`): the exe and the hard-linked paks are the old ones.

## Tools in a copy

Every tool that dot-sources `tools\Config.ps1` works on a copy once `$env:SPYRO_GAME_DIR` points at it: `Config.ps1` reads `gamecopy.json` and sets `$GameExe`, `$GameArgs` and `$SavedDir` (so `$SaveGamesDir`, the crash folder). `Get-GameProcesses` returns only the game processes started from `$GameDir`, and `Restart-Game.ps1` closes and waits for only those, starts a copy through the copy's own `Spyro.exe` with its arguments and Steam's launch environment (and checks the shipping exe got `-saveddirsuffix`), never through the Steam store entry (`-ViaSteam` is refused: the store entry starts the install), and when UE4SS's pattern scan fails it starts the copy again directly (twice more) instead of going through Steam. The probe's `KeyPipe.ps1` posts its real keys to the game whose `Win64` it lives in, not the first `Spyro-Win64-Shipping` it finds. `Save-GameSnapshot.ps1`/`Restore-GameSnapshot.ps1` work on the copy's save.

Still install-only (they find the game by process name): `Tour-Unattended.ps1`, `Sweep-AllGames.ps1`, `Test-EnemyAnims.ps1`, `Watch-Game.ps1`, `Capture-FlameParticles.ps1`, `Measure-FrameTime.ps1` (PresentMon by process name). Run them in the install, as exclusive tests.

## Windows: every game in a window, tiled

On a 1920x1080 screen a fullscreen game hides the others, so every game runs in a window.

- **Copies.** `gamecopy.json` holds the copy's tile (`window`, outer x,y,width,height; `New-GameCopy.ps1 -Window x,y,w,h` sets it, `-Refresh` keeps it). By default the tiles are thirds of the primary screen's work area (taskbar excluded): the right column top to bottom, then the bottom row left to right, then a cascade. The launch arguments are `-windowed -ResX -ResY -WinX -WinY` for the client area inside that tile: Windows adds 8 px of frame on each side and 31 px of title bar, so `-WinX`/`-WinY` are the tile's corner plus 8/31 and the game area is 16x39 smaller (a 640x344 tile is a 624x305 game). The copy's `GameUserSettings.ini` is also set to windowed at that size, so the menu agrees. A copy's UE4SS has no console window (`ConsoleEnabled = 0`, `GuiConsoleEnabled = 0` in its `UE4SS-settings.ini`); its log is still written. Display settings are per copy (they live in `Saved_<name>\Config`), so changing them in a copy's menu sticks to that copy.
- **The install.** It came up fullscreen because the old `Restart-Game.ps1` started its shipping exe directly, which quits at once (exit 53, no `steam_appid.txt`), and only the `steam://rungameid` fallback a minute later brought it up, with the game's own settings (`FullscreenMode=0` in the real `GameUserSettings.ini`). `Restart-Game.ps1` now starts the install the way Steam does, through its own `Spyro.exe` with Steam's environment, with window arguments from `$env:SPYRO_MAIN_WINDOW` (x,y,width,height of the game area; default `8,31,640,480`, the top-left corner; `none` leaves the window to the game's settings). The arguments alone are not enough: about 3 s after its window appears the game reapplies `GameUserSettings.ini`, and an ini without `FullscreenMode` lines (the install's, as the game rewrites it) sends it fullscreen at 1920x1080. So `Restart-Game.ps1` also writes `FullscreenMode=2` and the window size into the install's ini before each launch, as `New-GameCopy.ps1` does for a copy. `tools\tests\Test-WindowMode.ps1` shows it in ~15 s per variant on a spare copy (`h`), without the coordinator. The coordinator always restarts games with the main checkout's `Restart-Game.ps1`, so a fix there works only once merged. Until the live coordinator runs this version, Steam's launch options (`-windowed -ResX=640 -ResY=480 -WinX=8 -WinY=31`) do the same.
- `tools\tests\game\multicopy_tiles.ps1` starts copies a and b next to the coordinator's game and saves a desktop screenshot with every game window's position (`build\multicopy\tiles_*.png`): three games at once, a at 1280,0 and b at 1280,344, 640x344 each.

## Logs

Nothing is shared: each copy has its own `UE4SS.log` (`<copy>\Falcon\Binaries\Win64\ue4ss\`), its own engine log and crash folder (`Saved_<name>\Logs`, `Saved_<name>\Crashes`) and its own probe folder, where its CSVs, replays and `cmd_result.txt` go. A coordinator test's `output.txt` names its slot and game folder (`result.json`: `slot`, `gameDir`).

## Windows Firewall

Windows asks "allow on public and private networks?" the first time an exe at a new path listens, and every copy is a new path, so a new copy name means a new prompt (the game keeps running whatever the answer; tests need no incoming connections). Answering it, either way, writes a rule for that path and the question never comes back for that name. To never see it, run once from an **elevated** PowerShell:

```powershell
.\tools\Add-GameCopyFirewallRules.ps1 -RemoveOthers
```

Which socket: a copy holds `udp 0.0.0.0:11111` (plus a loopback-only TCP listener, which needs no permission) from its launch, and neither `-nosteam` nor `-nomessaging -nosteam` removes it (`tools\tests\game\multicopy_nolisten.ps1`: the copy stays up and scans fine with either, the socket stays). The install, started by Steam, holds `udp 0.0.0.0:27015` (Steam's game-server port) and ~30 more UDP ports instead. So the prompt cannot be avoided with a launch switch; a rule per copy path is the fix.
It adds an inbound **Block** rule for copies `a`..`h` (both exes; `-Names` for others) and for OBS (`C:\Program Files\obs-studio\bin\64bit\obs64.exe`, which the video-clip tests started until 2026-12-24; `-ExtraPrograms` for others), replaces the rules the prompts made for those paths, and with `-RemoveOthers` deletes the rules left by experiment copies that no longer exist. Outgoing traffic (Steam) and the install's own rules are untouched. `New-GameCopy.ps1` warns when the copy's exe has no rule. Sessions cannot do this themselves: firewall rules need administrator.

## How many at once

`tools\tests\game\multicopy_max.ps1` (exclusive test, 2026-12-13) caps the coordinator's game at 30, then starts copies one at a time into LS102 at 30 and measures every game's framerate over the same 10 s after each:

| Games | FPS at cap 30 | Free RAM | Games' working set |
|---|---|---|---|
| 1 | 30.1 | 15.5 GB | 1.8 GB |
| 2 | 30, 30 | 14.0 GB | 3.1 GB |
| 3 | 30.2, 29.9, 29.9 | 13.0 GB | 4.3 GB |
| 4 | 30.1, 29.8, 30.1, 29.8 | 11.5 GB | 5.7 GB |
| 5 | 29.9, 30, 30, 30, 30 | 10.2 GB | 7.0 GB |
| 6 | 30.1, 30.1, 30.1, 30.1, 29.8, 30.1 | 8.8 GB | 8.3 GB |

**Six games (the install and five copies) all hold 30**, every copy reached its level 20 s after launch and all lived past the 75 s DRM check (`build\multicopy\max_20261213_005107.png`: five tiles plus the main game). The test stopped at the five copy names it had, not at a limit. Each game takes ~1.3 GB of RAM, so this 32 GB machine has room for a few more; the five default tiles (right column, bottom row) fill the screen around a 1280x688 main window. The test only stood still in a level: tests that restart and load levels at the same time compete for the disk and CPU (the 2-game bench above lost a few seconds per test), so how far the speed-up scales past two is not measured.
## Copies at a high framerate (2026-12-13)

Question: high-cap tests (320) run `-Exclusive` in the main game alone, so the copies sit idle while they queue. Can several games each hold a high framerate at once, with graphics at their lowest?

**No. The games are CPU-bound, so lowering graphics settings buys only ~12–15%.** Two uncapped games get ~200–225 FPS each and five get ~125–135, against ~250–280 for one. An uncapped main game keeps its 316–318 next to one idle copy at 30. With more copies at 30 it falls to ~300 (2), ~283 (3) and 258–273 (4). So high-cap tests stay exclusive.

Measured with `tools\tests\game\multicopy_fps.ps1` (exclusive test; `-Background` for the second table). It starts copies `e`–`h`, which are not coordinator slots: a test may not restart a slot's game. It puts every game in Stone Hill (LS102), standing at the start, and measures each game over the same 8 s window with the probe's frame counter and PresentMon (`CPUBusy`/`GPUBusy` per process, split by process id). "Low" is applied live through the probe's new `console` verb: every `sg.*` group at 0 (`sg.ResolutionQuality 50`), plus the `r.*` the game's menu writes, each at its lowest. The probe ran in its full mode. The main game is 640x480 and the copies 624x305. The machine is an i7-12700K (12 cores, 20 threads) with an RTX 5080.

**Several games uncapped at once** (the rest at cap 30; `build\multicopy\fps_20261213_084412`):

| Games uncapped | FPS each, current settings | CPUBusy / GPUBusy ms | FPS each, lowest settings | CPUBusy / GPUBusy ms | CPU total (current / low) |
|---|---|---|---|---|---|
| 1 | 251 | 3.6 / 1.4 | 281 | 2.9 / 0.6 | 39 / 31% |
| 2 | 198, 197 | 4.7 / 1.8 | 225, 225 | 4.3 / 0.7 | 53 / 46% |
| 3 | 162, 163, 162 | 5.9 / 2.1 | 182, 185, 188 | 5.6 / 0.8 | 66 / 64% |
| 4 | 132, 141, 141, 141 | 7.2 / 2.4 | 151, 155, 155, 154 | 6.9 / 0.8 | 81 / 74% |
| 5 | 122, 125, 124, 125, 125 | 8.1 / 2.6 | 136, 139, 135, 137, 136 | 7.8 / 0.9 | 90 / 84% |

- **CPU-bound throughout.** Each game's `CPUBusy` grows from 3.6 to 8.1 ms as games are added, while `GPUBusy` stays under 3 ms. The GPU is never the limit, even at the current settings. The games compete for cores and cache: five uncapped games use 90% of the machine.
- **Lowest settings** halve the GPU time and take ~0.6 ms of CPU off one game (fewer shadow and post-process passes for the render thread). That is +12% with one game and +10–14% with several.

**One uncapped main game next to idle copies at 30** (`build\multicopy\fps_20261213_085720`):

| Copies at 30 | main FPS | main CPUBusy ms |
|---|---|---|
| 4, current settings | 258 | 3.9 |
| 4, lowest settings | 273 | 3.7 |
| 3, lowest | 283 | 2.9 |
| 2, lowest | 300 | 2.6 |
| 1, lowest | 316 | 2.4 |
| 0 | 318 (the 320 cap) | 2.3 |
| 0, main also lowest | 318 (cap) | 1.7 |

The 2026-12-12 finding that "a game at 30 costs the other nothing" holds for one copy, not for four. The copies here only stood in a level. Copies running tests also restart, load levels and replay, which costs a neighbour more; that was not measured.

**What follows for the coordinator.**
- **Two high-cap tests never share the machine.** Two games uncapped get ~200–225 each, which is not a "320 FPS" test. `-HighCapSlots` (default 1) allows more, but nothing measured justifies it.
- **Implemented (2026-12-13): `-HighCap` requests** (`Request-GameTest.ps1 -HighCap`). One runs in `main` while the copies keep running ordinary 30 FPS tests: 258–273 FPS next to four copies standing in a level, 300 next to two, but much less next to copies that are working. Proof run (`tools/tests/game/highcap_proof.ps1`, a private coordinator over copies h, e and f): the LS102 take at cap 320 reached **153 and 157 FPS** while the two copies restarted, loaded LS224/LS301 and replayed, against **243 and 247** with the copies idle (`-Alone`, the same copy and take). That is a 37% drop, mostly from level loads. A high-cap request waiting for `main` reserves it, and ordinary requests behind it go to the copies only. So such a test reports the framerate it reached (replays print `fps=`) and judges against it. A bug that only shows above ~200 FPS (Sheila's stall above ~250, the step-edge stall above ~180) stays `-Exclusive`. Frame-time measurements, cap sweeps and video stay `-Exclusive`. The main game's graphics are the player's own and are left alone.
- **Implemented: copies draw as little as they can.** `New-GameCopy.ps1 -Graphics low` (the default on create; a `-Refresh` keeps the copy's previous choice, stored in `gamecopy.json`; `-Graphics keep` leaves the settings alone), and `Restart-Game.ps1` applies it again before every copy launch, so the live copies get it without a refresh, writes into the copy's own user config: half resolution, and no AA, shadows, post-processing or reflections (`sg.ResolutionQuality 50`, `sg.AntiAliasingQuality`/`ShadowQuality`/`PostProcessQuality`/`TextureQuality` 0, and the menu's `r.*` keys in `Engine.ini` `[SystemSettings]` at their lowest). A copy at 30 then costs the main game less (273 against 258 with four). View distance, effects and foliage keep the player's settings on purpose. Low effects lower the detail mode, which can drop particle effects that regressions count (charge dust, flame lines). A shorter view distance changes which meshes count as rendered, and so which skeletal meshes tick their animation. Graphics settings don't touch gameplay timing otherwise. The live copies `a`–`d` get it with `New-GameCopy.ps1 -Name <x> -Refresh` from the main checkout, while their games are closed. The game honours them from the ini (its menu writes its own keys into `[SystemSettings]` too): the `copy-graphics` run in `docs/ini-tweaks.md` launched a copy with exactly these values and its GPU time fell from 1.17 to 0.47 ms a frame. Setting every group to 0 from the ini (`lowest-graphics`) was no faster on this CPU-bound game.

## Copies beside a high-cap test (2026-12-14)

Question (#1 in `docs/gametest.md`'s ranking): could the copies keep running ordinary 30 FPS tests while a high-cap test runs in main, if they were kept off main's cores? If so, the outcome-judged exclusive tests (tours, regressions, npcwalk, `char_*`) could run `-HighCap`. The copies would then stop standing idle through them, about 170 copy-min per active hour.

**No. Two working copies beside it cost the high-cap game 20–28%, whatever the placement.**

The coordinator switches, all off by default:
- `-CopyAffinity` and `-CopyPriority` go to every other slot's game, launcher and shipping process.
- `-HighCapAffinity` and `-HighCapPriority` go to the high-cap test's own game.
- An affinity is a mask or `P`/`E`; on the i7-12700K, `P` is 0xFFFF (logical 0–15) and `E` is 0xF0000 (16–19).
- The coordinator applies them within ~2 s of a game starting while the high-cap test runs, and puts every game back on every processor at Normal when it ends.
- `tools\tests\Test-Coordinator.ps1` checks this in a dry run.

How it was measured: `tools\tests\game\affinity_proof.ps1 -Variant <v>`, an exclusive test.
- A private coordinator runs over copy h as main (the player's graphics, 1280x720) and copies e and f at low graphics.
- Main replays `LS102_20261116_233040` at cap 320 eight times, with the probe in `mode replay actors=off`.
- The copies restart, load and replay six LS224/LS320 takes at 30. The requests are the same in every variant.
- Vsync is off. The real coordinator's other games stayed frozen throughout.

| Variant | Placement | Main FPS, median (range) of 8 runs | Against alone | Copies' 30 FPS replays reached | Copy load, median |
|---|---|---|---|---|---|
| alone | no copies | 279.9 (276.9–283.3) | | | |
| none | copies working, no placement | 201.4 (180.5–264.9) | −28% | 29.9–30.0 | 44 s |
| ecores | copies on the E-cores at BelowNormal | 211.1 (202.4–248.6) | −25% | 28.1–30.0 | 54 s |
| ecores-main | that, plus main on the P-cores at AboveNormal | 224.9 (208.8–269.8) | −20% | 27.6–30.0 | 53 s |

Results are in `build\gametest\done\20261213_2259*_strange-mclean-f0c192\output.txt`. `affinity_proof.ps1 -Analyze <dir>` re-reports a run from `build\multicopy\affinity_<variant>_<stamp>`.

- **Alone, 280 FPS is the LS102 replay's own ceiling on this CPU**, not a harness cost: the frozen-copy prototype below reached 274–285 in the same mode.
- **Placement wins back at most a third of the loss.** Each run's framerate follows what the copies were doing. Runs with both copies loading the whole time were the slowest: 180–201 FPS unplaced, 209–253 with ecores-main. Runs where they mostly replayed were the fastest: 243–270.
  - So the loads cost the most, and not as core time alone: on the E-cores they still share the L3 cache, memory and the GPU with main.
  - Even copies only standing at 30 cost an uncapped main 1–6% (318 → 300 FPS with two, above).
- **The copies pay too.** Pinned to four E-cores at BelowNormal, their loads take ~54 s instead of ~44 s. Their 30 FPS replays fall to 27.6–29.5 FPS, and a 30 FPS run that doesn't hold 30 is no 30 FPS reference.
- **What follows.** An outcome-judged test at a high cap must reach the level's own ceiling, so this is a no-go for anything judged at 320.
  - Such tests stay `-Exclusive`, where frozen batch mode already keeps their loads off the critical path.
  - The switches stay in the coordinator, off by default, for re-measuring on other hardware.
  - `-HighCap` (copies working, no placement) stays for tests that report the framerate they reached and judge against it. With the probe in `mode replay actors=off` that framerate is ~200 FPS here, against 153–157 in full mode.

## Frozen copies (prototype, 2026-12-13)

The idea: load several copies at once while nothing is being measured, freeze every copy that is waiting (the whole process, `NtSuspendProcess`), then thaw one at a time and run its test. It gets the machine to itself, and no restart or level load sits in front of it. `tools/tests/game/freeze_proto.ps1` (exclusive; copies h, e and f; main waiting at 30):

| Step | Result |
|---|---|
| Load 3 copies at once (one `Restart-Game.ps1` each, in parallel), each into its own level | 40 s for all three |
| A frozen copy | 0 ms of CPU; 2.3–2.5 GB private memory (working set 1.3–1.4 GB) |
| Copy h replaying LS102 at cap 320 beside two frozen copies | **274 and 275 FPS**. Against 153–157 beside two working copies. The 243–247 "alone" baseline was taken with the probe in full mode, this run in `mode replay actors=off`, so the two are not directly comparable |
| Thaw copy e after 74 s frozen | probe answered in 0.2 s, still in LS224 and settled; its LS224 replay at 320 completed at 269 FPS |
| Thaw copy f after 116 s frozen | probe answered in 0.2 s; its LS102 replay at 320 completed at 285 FPS |

What this settles: a frozen copy costs the running one nothing, and a copy frozen for two minutes picks up where it was. The first frame after a thaw is as long as the freeze, but nothing in a replay depends on it: a replay reloads the level's gameplay sublevels first. Nothing in `UE4SS.log` beyond the usual startup lines.

Not checked yet:
- The replays' outcomes against 30 FPS (each only reported "completed").
- Longer freezes, and Steam over a long freeze.
- How many copies fit. At ~2.5 GB each, 32 GB holds about 8 beside the main game.

## Frozen batch mode in the coordinator (2026-12-13)

The coordinator now loads exclusive tests ahead (`tools/Coordinate-GameTests.ps1`, `-PreloadMax 4` by default; `-PreloadMax 0` switches it off). The rule is that loads overlap, but scripts never do.

How it runs:
- **Loading ahead.** An exclusive request (from a checkout whose tools know about copies) takes a free slot at once: main if free, else a copy, or main only for tests that need it (`Test-NeedsMain`: video, `Record-Clip`, `Measure-FrameTime`, tours and sweeps). It restarts and loads there, alongside whatever else runs, up to `-PreloadMax` at a time. Exclusive requests behind it may load ahead too, while ordinary requests behind it wait. An ordinary request of higher priority than every test loading or loaded ahead still starts in a free copy, and the loaded tests wait for it (2026-12-13; before, a priority-0 exclusive test loaded ahead held back a priority-330 ordinary one).
- **No head-of-line blocking** (2026-12-13). An exclusive request that can't load yet keeps its place in the queue, but exclusive requests behind it still load ahead in slots it can't use. Before this, a test that needs main stopped the queue scan while main was busy, so a run of main-only tests (`-Main`) left every copy idle for its whole length. While a test that needs main is queued, other exclusive tests load only in copies, so main is free for it.
- **Frozen.** Once its level has settled, the child writes `running\<id>.json.ready`, and the coordinator freezes that slot's game. That means every process started from its folder, suspended whole. Its window is minimized first (a frozen one can't follow) and comes back, without focus, when its test is let go; a game whose test ended stays minimized until it is restarted or closed.
- **Let go.** When no slot is loading and no ordinary or high-cap test is running, the loaded request highest in the queue is let go: highest priority first, then the one that started loading first. Each poll starts new loads before it lets one go. So when a test ends, a higher-priority request that can load now loads first and goes ahead of a lower one already waiting. While a test waits loaded, only higher-priority requests start loading, since it waits for every load in progress. Every other open game is frozen, its own game is thawed, and `<id>.json.go` is written. The child then settles the level again (`settle`, about 2 s) and runs the script. The script's timeout counts from the thaw.
- **Afterwards.** When it ends, the idle games are thawed and the next loaded one goes.
- **Timeouts.** A load is limited to `-ChildGrace`. A frozen wait is limited to `-MaxPreloadWait` (3600 s); after that the test goes back to the queue unrun instead of failing, for example a low-priority test that waited behind a long run of higher ones.
- **Hang watch.** Only a test's own game is watched, and only while its script runs. A frozen game reads as Not Responding, so it is never watched.
- **Thawing.** Closing a slot's game thaws it first. A finished or dead child's game is thawed. Stopping the coordinator puts loaded-ahead tests that have not started back in the queue. Its `finally` thaws every slot.
- **Visible state.** `coordinator.json` carries `phase` (idle, preparing, ready, running) and `frozen` per slot. The dashboard shows them as "loading ahead", "loaded, waiting" and a "frozen" pill, and so does `Request-GameTest.ps1 -Status`. A result says `preloaded` and `waitedFrozen` (seconds).
- **Old checkouts.** A checkout whose tools predate copies still runs the old way: it waits for every slot and runs in main, because its `Restart-Game.ps1` closes every game.

Offline checks: `tools\tests\Test-Coordinator.ps1` covers loading ahead in separate slots, both requests waiting frozen, scripts never overlapping, thawing in queue order, ordinary requests waiting, every freeze getting a thaw, and stopping while one waits. The head-of-line run checks that copy-able exclusive tests load in copies while main-only tests wait for main, never in main, and that the main-only tests still run first.

Real run: `tools/tests/game/batch_proof.ps1` (queued `-Exclusive`; private coordinator, main = copy h, copies e and f). It runs two exclusive replays at 320, once with `-Baseline` (loaded in turn) and once frozen.

| | Loaded in turn (`-PreloadMax 0`) | Frozen batch mode |
|---|---|---|
| Wall time, coordinator start to drained | 140 s | **86 s** (−54 s, −39%) |
| Test 1 (LS102 in h) | loaded 26 s, replay 262.5 FPS | loaded in 30 s, frozen 8.7 s, replay 257.0 FPS |
| Test 2 (LS224) | in h after test 1: close, restart and load 74 s; replay 230.1 FPS | in e, loaded in 38 s **during test 1's load**, frozen 24.6 s, thawed and settled in 1.6 s, replay 238.0 FPS |

Both runs passed (`build\multicopy\batch_*_20261213_*`). Every freeze had its thaw. Each replay ran with the other game frozen, and its FPS matches running alone. The saving per exclusive test after the first is its whole close, restart and load (40–75 s). It only shrinks when the queue holds a single exclusive test.
## Coordinator slots

```powershell
.\tools\Coordinate-GameTests.ps1 -Copies a,b
```

- A **slot** per game: `main` (the install) and one per `-Copies` name. The oldest request goes to the first free slot, and a child process of the coordinator runs it there (restart with the request's checkout deployed into that game, settle, `-Level`, the script, result), with `SPYRO_GAME_DIR`, `SPYRO_GAMETEST_ID` and `SPYRO_GAMETEST_SLOT` set for the script. So a test script needs no change: its `tools\Invoke-Probe.ps1` calls reach its own slot's game.
- **Crash and hang watch per slot**: each child watches its own game process (by path), reads crash folders from that game's `Saved\Crashes` and Application Error events naming that exe. The bad-in-a-row pause counts results in the order they finish, across slots.
- **`-Exclusive`** (`Request-GameTest.ps1 -Exclusive`): for framerate-sensitive tests (high caps, cap sweeps, frame-time measurements). The queue waits until every slot is free, closes the copies' games and runs the request alone in `main`; nothing else starts until it ends. The queue is first in, first out, so an exclusive request at the head holds back the ones behind it.
- **`-HighCap`** (`Request-GameTest.ps1 -HighCap`): for tests that need a high framerate but not frame-time precision. It runs in `main` only (the first `-HighCapSlots` slots, default 1) while copies keep running ordinary tests. While it waits for `main`, the requests behind it still start, in copies only.
- **Old checkouts run exclusive.** A request whose checkout's `tools\Config.ps1` has no `Get-GameProcesses` is from before game copies: its `Restart-Game.ps1` would close every game by process name. It is run as if `-Exclusive`, until that branch is rebased.
- **Ownership** (`Assert-GameFree`): the heartbeat lists each slot's game folder and running test. `Install-UE4SS.ps1` and `Restart-Game.ps1` are refused for a slot's game except to the test running there, `Invoke-Probe.ps1` also while that slot is idle; game folders outside the slots are free. A heartbeat without slots (an older coordinator) owns the install alone. The top-level `current` is the `main` slot's test, which is all an older checkout reads.
- **Draining**: when the queue is empty and every slot is idle, the copies' games are closed (an idle game costs the others frame time) and, as before, `main` gets the main checkout's mods back.
- `-DryRun` works with copies that don't exist. `tools\tests\Test-Coordinator.ps1` runs the loop offline (a private queue, two made-up copies, seven requests: three in parallel, an exclusive one, an old checkout, a failure and a timeout) and checks Assert-GameFree per slot.

## Measured speed-up

`tools\tests\game\multicopy_bench.ps1` (queued as one test, 2026-12-13) runs the same four level replays at cap 30 (LS102, LS224, LS301, LS320; 75–111 s each) through two private coordinators on copies a and b: first one slot, then two.

| | wall time | per test |
|---|---|---|
| one game (serial) | 345 s | 75, 78, 111, 75 s |
| two games (`-Copies b`) | 221 s | 84, 111, 82, 99 s |

**1.56x** with two games; all 8 tests passed. A test costs a little more with a neighbour (restarts and level loads share the disk and CPU), and the remainder is the four tests not splitting evenly. Outputs in `build\multicopy\bench_20261213_002738`.

## Switching the live coordinator

The coordinator runs from the main checkout, so switching means merging this branch there and restarting it:

1. Create `build\gametest\stop` in the main checkout; the running coordinator finishes its current test and exits.
2. Merge the branch into `main` (the main checkout).
3. Make the copies once (`.\tools\New-GameCopy.ps1 -Name a`, `-Name b`) and, elevated, `.\tools\Add-GameCopyFirewallRules.ps1`.
4. Start `.\tools\Coordinate-GameTests.ps1 -Copies a,b`.

Requests already queued keep working; requests from checkouts that are not rebased run exclusive in `main`.
