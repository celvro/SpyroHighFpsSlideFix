# High FPS Gameplay Fixes for Spyro Reignited Trilogy

Spyro Reignited Trilogy was tuned for 30 FPS. At higher framerates Spyro jumps lower, slides after you let go, charges wider, some glides fall short, and some enemies, bosses and level machinery stop working. This mod fixes about 40 of these bugs across all three games, so every framerate plays like 30 FPS. At 30 FPS it changes nothing, apart from one camera fix for a bug the game has at every framerate. Every fix can be turned off on its own in `settings.txt`.

## What it fixes

The before/after numbers measured for each fix are in [`README.txt`](ue4ss/Mods/HighFpsSlidingAndJumpFix/README.txt), [`docs/measured-fixes.md`](docs/measured-fixes.md) and [`nexus-description.bbcode`](nexus-description.bbcode); the investigation behind each one is in [`docs/`](docs/).

**Spyro's movement (all three games)**
- **Sliding** after you let go of the stick, and **stopping** about 60% further from full speed.
- **Speeding up** unevenly, faster in some directions than others, and **walking distance** up to 2% off depending on heading.
- **Walks coming up short**: a little lost getting up to speed (every character), and Spyro stopping early when you let go of the stick.
- **Walking off** from a standstill turning differently, most of all when turning right around.
- **Jump height** and the glide-end hover peaking lower, so some ledges and glides are out of reach.
- **Glide distance** up to 1% off depending on heading, and an early **glide start** beginning lower.
- **Walls and small sloped ledges** stopping Spyro dead or making him charge in place.

**Charging and the camera (all three games)**
- **Charge turning** swinging wider, **mouse charge steering** turning far less, and the **camera** trailing further behind.
- **Camera lock**: the camera getting stuck beside a charging Spyro (also fixed at 30 FPS, where the game has it too).
- **Charge dust** missing above 60 FPS, and stray **flame breath** streaks.

**Characters and enemies (all three games)**
- **Slow to accelerate**: characters that walk on their own accelerating slowly, crawling or standing still. Fixed for every walking character.
- **Idle animation while running**, e.g. the Artisans gem thief sliding along in his idle pose.

**Spyro 1**: freed dragons' walk-in, the balloonist camera, Stone Hill rams, Alpine Ridge wizards, Fireworks Factory fire dragons.

**Spyro 2**: Sergeant Tub stuck on his cannon (Zephyr), the Skelos Badlands lizards stuck at their steps, Gulp standing still.

**Spyro 3, levels and bosses**: Bentley's push blocks barely moving, Buzz running in place, Sheila in the Buzz fight, the Sunrise Spring head-bash egg, Moneybags' rocket camera, Seashell Shore sand blocks, Bamboo Terrace boulders, Frozen Altars lasers, Dino Mines rocks, Hunter sliding on his skateboard in Lost Fleet.

**Spyro 3, the other playable characters**: the held jump of Sheila, Bentley and Agent 9, Sheila's kick, Sgt. Byrd's tap jump, Agent 9's blaster, and Sparx's shot and Sweeper.

## How the fixes are tested

- **Measured in game, before and after.** A frame-by-frame logger (`ue4ss/DevMods/SpyroFpsProbe`) records positions, speeds, timers and animations. Each fix is measured at 30 FPS and at a high framerate (usually 320, about the game's limit), with the fix off and on.
- **About 40 in-game regression checks** ([`docs/regressions.md`](docs/regressions.md)): recorded play replayed with the same inputs at 30 and 320 FPS, and scripted tests driving each playable character with real key presses. Each must match 30 FPS with the fix on and fail with it off. A coordinator runs them across several game copies at once ([`docs/gametest.md`](docs/gametest.md)).
- **Over 200 offline tests and rules** ([`tools/tests/props`](tools/tests/props)): each fix's math against random framerates and inputs, each also run with the original bug put back to prove it catches it. A commit hook runs them.
- **Static scanners** over every cooked Blueprint for fixed per-frame steps and one-frame events, and a scripted world tour of all three games at several framerates ([`docs/scanners.md`](docs/scanners.md)).
- **Video clips** of the newer fixes at 30 FPS and a high framerate ([`docs/video.md`](docs/video.md)).

## Requirements

- Spyro Reignited Trilogy on **Steam** (the only version tested).
- **UE4SS experimental build**, a free mod loader. Tested with `v3.0.1-1133-gb4cefa18`. The older "stable" UE4SS v3.0.1 release does **not** work with this mod.

## Installation

### 1. Find the game folder

In Steam, right-click **Spyro Reignited Trilogy** → **Manage** → **Browse local files**. This opens the game folder, usually:

```
C:\Program Files (x86)\Steam\steamapps\common\Spyro Reignited Trilogy
```

### 2. Install UE4SS

1. Go to the [UE4SS experimental release](https://github.com/UE4SS-RE/RE-UE4SS/releases/tag/experimental-latest) and download the file named `UE4SS_v3.0.1-....zip`. Don't download the ones starting with `zDEV` or `zCustomGameConfigs`.
2. Open `Spyro Reignited Trilogy\Falcon\Binaries\Win64` (the folder with `Spyro-Win64-Shipping.exe`).
3. Extract the UE4SS zip into that folder. Afterwards it should contain:

```
Win64\
├── dwmapi.dll                  ← must be next to the .exe
├── Spyro-Win64-Shipping.exe
└── ue4ss\
    ├── UE4SS.dll
    ├── UE4SS-settings.ini
    └── Mods\
```

**Linux and Steam Deck:** set the game's Steam launch options to `WINEDLLOVERRIDES="dwmapi.dll=n,b" %command%`

### 3. Install the mod

1. Download `HighFpsGameplayFixes-<version>.zip` from the [Releases page](../../releases/latest). Versions up to 1.2.1 were named `HighFpsSlidingAndJumpFix-<version>.zip`.
2. Extract it into the **game folder** (`Spyro Reignited Trilogy`), not into `Win64`. The zip already contains the `Falcon\Binaries\Win64\...` folders, so the mod lands in the folder below. It keeps the mod's original name, so a new version replaces an older one:

```
Spyro Reignited Trilogy\Falcon\Binaries\Win64\ue4ss\Mods\HighFpsSlidingAndJumpFix\
├── enabled.txt
├── README.txt
└── Scripts\
    └── main.lua
```

If Windows asks whether to merge folders, choose **Yes**.

### 4. Check that it works

Start the game. No window or message appears in game; that's normal. Open this file in Notepad:

```
Spyro Reignited Trilogy\Falcon\Binaries\Win64\ue4ss\UE4SS.log
```

Near the end you should see:

```
[HighFpsSlidingAndJumpFix] v1.7.0 loaded
```

## Troubleshooting

- **There's no `UE4SS.log`:** UE4SS isn't loading. Make sure `dwmapi.dll` is directly in the `Win64` folder, next to `Spyro-Win64-Shipping.exe`. Some antivirus programs quarantine this file; check your antivirus history and restore it if needed.
- **The log exists but has no `[HighFpsSlidingAndJumpFix] ... loaded` line:** check the mod's folder layout matches step 3, including `enabled.txt`.
- **The log shows `EngineTick hook unavailable` or a Lua `error`:** you're probably on the old stable UE4SS. Install the experimental build from step 2.
- **The game crashed after pressing Ctrl+R:** that's UE4SS's mod reload, which can crash this game. Don't use it; restart the game instead.
- **Want the UE4SS log window visible?** Set `ConsoleEnabled = 1` in `Win64\ue4ss\UE4SS-settings.ini`.

## Uninstall

- **Remove this mod:** delete the `Falcon\Binaries\Win64\ue4ss\Mods\HighFpsSlidingAndJumpFix` folder.
- **Remove UE4SS entirely:** also delete `dwmapi.dll` and the `ue4ss` folder from `Falcon\Binaries\Win64`.

## Development

The rest of this repository contains the tools used to find and fix these bugs. `CLAUDE.md` has the research notes.

- `ue4ss/Mods/HighFpsSlidingAndJumpFix`: the mod. `VERSION` in `main.lua` sets the release version; `PROFILE = true` logs its per-frame cost.
- `ue4ss/DevMods/SpyroFpsProbe`: per-frame movement logger used to measure the bugs.
- `tools/`: installer, release packager, asset/Blueprint dumper, trace comparison, crash dump reader.

Install UE4SS and the mods into your game from the repo:

1. Extract a UE4SS experimental release into `tools\bin\ue4ss-dist\` (so `dwmapi.dll` is directly in that folder).
2. If the game isn't in the default Steam folder, set `$env:SPYRO_GAME_DIR` to the game root.
3. Run:

```powershell
.\tools\Install-UE4SS.ps1
```

After editing the mod, run `.\tools\Install-UE4SS.ps1 -ModsOnly` and restart the game. Add `-Probe` to also deploy the movement logger. `-Uninstall` removes UE4SS from the game.

Build the release zip (named from `VERSION` in `main.lua`):

```powershell
.\tools\Package-Release.ps1
```

This writes `build\release\HighFpsGameplayFixes-<version>.zip` for the GitHub release. The mod folder inside stays `HighFpsSlidingAndJumpFix` so updates overwrite older installs.

Build the UE4SS bundle (a separate download: UE4SS itself, repackaged for this game and preset to engine version 4.19):

```powershell
.\tools\Package-UE4SS-Release.ps1
```

This writes `build\release\UE4SS-for-Spyro-<ue4ss version>.zip` from `tools\bin\ue4ss-dist\`, plus a filled-in copy of `nexus-description-ue4ss.bbcode`. UE4SS is MIT licensed, so the zip ships its `LICENSE` (in place and as `LICENSE.txt`) together with `README-ue4ss.txt` (packaged as `README.txt`), which credits the UE4SS team and lists the one change made to the release (the engine version).

## License

[MIT](LICENSE)
