# Several copies of the game at once

The game test coordinator (`docs/gametest.md`) used to own one game, and every queued test cost a restart of it, so the one game was the bottleneck. One window holding several levels is not possible (one world, one player controller, one Spyro), but several **copies of the game folder** can run side by side, each with its own mods deployed and its own saves, and the coordinator now runs one test per copy in parallel.

## Feasibility (2026-12-12)

Measured with `tools\tests\game\multicopy_feasibility.ps1`, queued through the coordinator while its game (the install, probe loaded) stood in LS102. The FPS figures come from the probe's frame counter (`ping`, 10 s apart in both games at once).

| Question | Answer |
|---|---|
| Does Steam allow a second copy, started directly? | **Only with `steam_appid.txt`** (996580) next to the copy's exe. Without it the exe quits within 4 s with exit code 53 and UE4SS's pattern scan fails (SteamStub never decrypted `.text`). With it, it starts at once: no Steam dialog, no "game already running", and Steam did not start the install instead. It started 5 s after the failed launch, while the install was running, so a copy needs none of the install's 15 s Steam settle wait. |
| Does it keep running? | **Only when started through its own `Spyro.exe`.** Started as the shipping exe itself, a copy dies **75 s after launch, every time** (5 of 5, title screen or in a level): access violation at `Spyro-Win64-Shipping.exe+0x2623`, no UE crash folder. The faulting code is a SHA-1 block routine (SHA-NI instructions, read from the decrypted exe in `build\exe`) restoring registers from a corrupted `rax`: a DRM check that breaks the process on purpose. Steam's launch environment (`SteamAppId`, `SteamGameId`, `SteamClientLaunch`, `SteamEnv`) did not help, nor did `-nosteam`. The copy's own `Spyro.exe` (the bootstrap the Steam entry runs; copied into the copy's root) with that environment kept it alive past 150 s (`tools\tests\game\multicopy_crash.ps1`). Whether the environment is needed with the launcher was not tested; `Restart-Game.ps1` sets it. The install has always been running from `Spyro.exe` too (its game process is that launcher's child), so this check probably bit the install's direct launches as well. |
| Does SteamStub decrypt it? | Yes, with `steam_appid.txt`: `PS scan successful` 3 s after launch, mods loaded, and the probe's resume took it from the title screen into LS102 in 38 s. |
| Can each copy keep its own Saved state? | Yes: `-saveddirsuffix=<name>` (a string in the exe; UE 4.19 `FPaths::ProjectSavedDir`) moves everything to `%LOCALAPPDATA%\Falcon\Saved_<name>`. The copy wrote its save (`SaveGames\FalconSave.106.sav`), every user `.ini` and its crash-reporter config there, and **nothing** in the real `Saved` folder changed while it ran. `-userdir=` is also in the exe but was not needed. The real save was backed up first anyway (`build\saves\pre-multicopy-*`). |
| Disk | Creating a copy takes 1.2 s and 221 MB of real data; the 36 GB of paks are hard links (`fsutil hardlink list` shows both names). |

| FPS (probe loaded, 2560x1440 monitor, windowed 1366x768) | main (install) | copy |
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

## Coordinator slots

```powershell
.\tools\Coordinate-GameTests.ps1 -Copies a,b
```

- A **slot** per game: `main` (the install) and one per `-Copies` name. The oldest request goes to the first free slot, and a child process of the coordinator runs it there (restart with the request's checkout deployed into that game, settle, `-Level`, the script, result), with `SPYRO_GAME_DIR`, `SPYRO_GAMETEST_ID` and `SPYRO_GAMETEST_SLOT` set for the script. So a test script needs no change: its `tools\Invoke-Probe.ps1` calls reach its own slot's game.
- **Crash and hang watch per slot**: each child watches its own game process (by path), reads crash folders from that game's `Saved\Crashes` and Application Error events naming that exe. The bad-in-a-row pause counts results in the order they finish, across slots.
- **`-Exclusive`** (`Request-GameTest.ps1 -Exclusive`): for framerate-sensitive tests (high caps, cap sweeps, frame-time measurements). The queue waits until every slot is free, closes the copies' games and runs the request alone in `main`; nothing else starts until it ends. The queue is first in, first out, so an exclusive request at the head holds back the ones behind it.
- **Old checkouts run exclusive.** A request whose checkout's `tools\Config.ps1` has no `Get-GameProcesses` is from before game copies: its `Restart-Game.ps1` would close every game by process name. It is run as if `-Exclusive`, until that branch is rebased.
- **Ownership** (`Assert-GameFree`): the heartbeat lists each slot's game folder and running test. `Install-UE4SS.ps1` and `Restart-Game.ps1` are refused for a slot's game except to the test running there, `Invoke-Probe.ps1` also while that slot is idle; game folders outside the slots are free. A heartbeat without slots (an older coordinator) owns the install alone. The top-level `current` is the `main` slot's test, which is all an older checkout reads.
- **Draining**: when the queue is empty and every slot is idle, the copies' games are closed (an idle game costs the others frame time) and, as before, `main` gets the main checkout's mods back.
- `-DryRun` works with copies that don't exist. `tools\tests\Test-Coordinator.ps1` runs the loop offline (a private queue, two made-up copies, seven requests: three in parallel, an exclusive one, an old checkout, a failure and a timeout) and checks Assert-GameFree per slot.

## Measured speed-up

BENCH_RESULTS

## Switching the live coordinator

SWITCH_NOTE
