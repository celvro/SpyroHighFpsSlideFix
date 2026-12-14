# Shared paths for the tooling scripts. Dot-source this file: . "$PSScriptRoot\Config.ps1"
# Override the game location by setting $env:SPYRO_GAME_DIR (a game copy from tools\New-GameCopy.ps1, say).

# The real Steam install. Game copies are made from it (tools\New-GameCopy.ps1) and never write into it.
$InstallDir = if ($env:SPYRO_INSTALL_DIR) { $env:SPYRO_INSTALL_DIR } else {
    'C:\Program Files (x86)\Steam\steamapps\common\Spyro Reignited Trilogy'
}
$GameDir = if ($env:SPYRO_GAME_DIR) { $env:SPYRO_GAME_DIR.TrimEnd('\') } else { $InstallDir }

$RepoRoot = Split-Path -Parent $PSScriptRoot
$BuildDir = Join-Path $RepoRoot 'build'

# A game copy has gamecopy.json at its root (tools\New-GameCopy.ps1): its name and the launch arguments
# that give it a Saved folder of its own (-saveddirsuffix=<name>: %LOCALAPPDATA%\Falcon\Saved_<name>).
$GameCopy = $null
$gameCopyFile = Join-Path $GameDir 'gamecopy.json'
if (Test-Path -LiteralPath $gameCopyFile) { $GameCopy = Get-Content -LiteralPath $gameCopyFile -Raw | ConvertFrom-Json }
$GameExe = Join-Path $GameDir 'Falcon\Binaries\Win64\Spyro-Win64-Shipping.exe'
$GameArgs = if ($GameCopy) { @($GameCopy.args) } else { @() }

# The game's Saved folder: saves, user config, crash reports, logs. Each copy has its own.
$SavedDir = if ($GameCopy) { $GameCopy.savedDir } else { Join-Path $env:LOCALAPPDATA 'Falcon\Saved' }

# Game save files, and where Save-GameSnapshot.ps1 keeps named copies of them.
$SaveGamesDir = Join-Path $SavedDir 'SaveGames'
$SnapshotDir = Join-Path $BuildDir 'saves'

# The deployed probe folder: where the probe writes its CSVs, logs and the files it is driven with
# (routes.txt, the trigger files). Install-UE4SS.ps1 -Probe creates it.
$ProbeDir = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\Mods\SpyroFpsProbe'

# key=value into [$name] of an ini held as a List[string] of lines (the section is added at the end if missing).
function Set-IniSection([System.Collections.Generic.List[string]] $lines, [string] $name, $values) {
    $section = $lines.IndexOf("[$name]")
    if ($section -lt 0) { $lines.Add(''); $lines.Add("[$name]"); $section = $lines.Count - 1 }
    foreach ($k in $values.Keys) {
        $at = -1
        for ($i = $section + 1; $i -lt $lines.Count -and -not $lines[$i].StartsWith('['); $i++) { if ($lines[$i] -like "$k=*") { $at = $i } }
        if ($at -ge 0) { $lines[$at] = "$k=$($values[$k])" } else { $lines.Insert($section + 1, "$k=$($values[$k])") }
    }
}

# Shadows off in a game's user config (the user, 2026-12-14: in every game, the install's included, overwriting the
# player's setting): sg.ShadowQuality 0 in GameUserSettings.ini, and the game's graphics menu's own ShadowQuality key
# in Engine.ini to match, as Set-LowGraphics writes them. Worth 12-32% FPS in the render-bound levels (Lofty Castle
# 284 -> 375 standing; docs/findings/frame-rate-ceiling.md, "Shadows, level by level"). Restart-Game.ps1 writes them
# before each launch, while the game is closed; a file is only rewritten when a value differs. Returns what changed.
function Set-ShadowsOff([string] $configDir) {
    New-Item -ItemType Directory -Force $configDir | Out-Null
    foreach ($f in @(@{ file = 'GameUserSettings.ini'; section = 'ScalabilityGroups'; key = 'sg.ShadowQuality' },
                     @{ file = 'Engine.ini'; section = 'SystemSettings'; key = 'ShadowQuality' })) {
        $path = Join-Path $configDir $f.file
        $lines = New-Object System.Collections.Generic.List[string]
        if (Test-Path -LiteralPath $path) { $lines.AddRange([string[]](Get-Content -LiteralPath $path)) }
        $before = $lines -join "`n"
        Set-IniSection $lines $f.section ([ordered]@{ $f.key = '0' })
        if (($lines -join "`n") -ne $before) { [IO.File]::WriteAllLines($path, $lines); "$($f.key)=0 in $path" }
    }
}

# A game copy's graphics at their lowest pixel work, in its own user config (Saved_<name>\Config\WindowsNoEditor;
# never the install's): half resolution, no AA, shadows, post-processing or reflections. View distance, effects and
# foliage keep the player's settings: low effects lower the detail mode (particle effects some regressions count can
# go) and a shorter view distance changes which meshes count as rendered (animation ticking). The game honours these
# from the ini (GPU 1.17 -> 0.47 ms a frame); a copy at 30 then costs an uncapped neighbour less (docs/multicopy.md).
# New-GameCopy.ps1 writes them on create and -Refresh, Restart-Game.ps1 before each launch of a copy.
function Set-LowGraphics([string] $configDir) {
    New-Item -ItemType Directory -Force $configDir | Out-Null
    $gus = Join-Path $configDir 'GameUserSettings.ini'
    $lines = New-Object System.Collections.Generic.List[string]
    if (Test-Path -LiteralPath $gus) { $lines.AddRange([string[]](Get-Content -LiteralPath $gus)) }
    Set-IniSection $lines 'ScalabilityGroups' ([ordered]@{ 'sg.ResolutionQuality' = '50.000000'; 'sg.AntiAliasingQuality' = '0'
        'sg.ShadowQuality' = '0'; 'sg.PostProcessQuality' = '0'; 'sg.TextureQuality' = '0' })
    [IO.File]::WriteAllLines($gus, $lines)
    $engineIni = Join-Path $configDir 'Engine.ini'
    $eng = New-Object System.Collections.Generic.List[string]
    if (Test-Path -LiteralPath $engineIni) { $eng.AddRange([string[]](Get-Content -LiteralPath $engineIni)) }
    # The r.* the game's graphics menu writes, each at its lowest, and the menu's own keys to match.
    Set-IniSection $eng 'SystemSettings' ([ordered]@{ 'r.MotionBlurQuality' = '0'; MotionBlur = '0'; 'r.BloomQuality' = '0'; Bloom = '0'
        'r.SSR.Quality' = '0'; SSR = '0'; 'r.AmbientOcclusionLevels' = '0'; AmbientOcclusion = '0'; 'r.PostProcessAAQuality' = '0'
        'r.DepthOfFieldQuality' = '0'; ShadowQuality = '0'; TextureQuality = '0' })
    [IO.File]::WriteAllLines($engineIni, $eng)
}

# The game's processes started from $GameDir (Spyro-Win64-Shipping, and Spyro, the Steam launcher), and
# only those: another copy's game runs under the same process names.
function Get-GameProcesses([string[]] $Names = @('Spyro-Win64-Shipping', 'Spyro'), [string] $Dir = $GameDir) {
    $prefix = $Dir.TrimEnd('\') + '\'
    @(Get-Process -Name $Names -ErrorAction SilentlyContinue | Where-Object {
        $path = $null
        try { $path = $_.Path } catch { }
        $path -and $path.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)
    })
}
