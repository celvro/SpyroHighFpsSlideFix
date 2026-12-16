# Shared paths for the tooling scripts. Dot-source this file: . "$PSScriptRoot\Config.ps1"
# $env:SPYRO_GAME_DIR overrides the game location (a game copy from tools\New-GameCopy.ps1, say).

# The Steam install: game copies are made from it and never write into it.
$InstallDir = if ($env:SPYRO_INSTALL_DIR) { $env:SPYRO_INSTALL_DIR } else {
    'C:\Program Files (x86)\Steam\steamapps\common\Spyro Reignited Trilogy'
}
$GameDir = if ($env:SPYRO_GAME_DIR) { $env:SPYRO_GAME_DIR.TrimEnd('\') } else { $InstallDir }

$RepoRoot = Split-Path -Parent $PSScriptRoot
$BuildDir = Join-Path $RepoRoot 'build'

# gamecopy.json at the root marks a copy: its name, launch arguments and Saved folder (docs/multicopy.md).
$GameCopy = $null
$gameCopyFile = Join-Path $GameDir 'gamecopy.json'
if (Test-Path -LiteralPath $gameCopyFile) { $GameCopy = Get-Content -LiteralPath $gameCopyFile -Raw | ConvertFrom-Json }
$GameExe = Join-Path $GameDir 'Falcon\Binaries\Win64\Spyro-Win64-Shipping.exe'
$GameArgs = if ($GameCopy) { @($GameCopy.args) } else { @() }

$SavedDir = if ($GameCopy) { $GameCopy.savedDir } else { Join-Path $env:LOCALAPPDATA 'Falcon\Saved' }

$SaveGamesDir = Join-Path $SavedDir 'SaveGames'
$SnapshotDir = Join-Path $BuildDir 'saves'

$ProbeDir = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\Mods\SpyroFpsProbe'

# Sets key=value pairs in [$name] of an ini's lines, adding the section when missing.
function Set-IniSection([System.Collections.Generic.List[string]] $lines, [string] $name, $values) {
    $section = $lines.IndexOf("[$name]")
    if ($section -lt 0) { $lines.Add(''); $lines.Add("[$name]"); $section = $lines.Count - 1 }
    foreach ($k in $values.Keys) {
        $at = -1
        for ($i = $section + 1; $i -lt $lines.Count -and -not $lines[$i].StartsWith('['); $i++) { if ($lines[$i] -like "$k=*") { $at = $i } }
        if ($at -ge 0) { $lines[$at] = "$k=$($values[$k])" } else { $lines.Insert($section + 1, "$k=$($values[$k])") }
    }
}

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

# A game copy's lowest pixel work, in its own config. View distance, effects and foliage stay: tests depend on them.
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
    Set-IniSection $eng 'SystemSettings' ([ordered]@{ 'r.MotionBlurQuality' = '0'; MotionBlur = '0'; 'r.BloomQuality' = '0'; Bloom = '0'
        'r.SSR.Quality' = '0'; SSR = '0'; 'r.AmbientOcclusionLevels' = '0'; AmbientOcclusion = '0'; 'r.PostProcessAAQuality' = '0'
        'r.DepthOfFieldQuality' = '0'; ShadowQuality = '0'; TextureQuality = '0' })
    [IO.File]::WriteAllLines($engineIni, $eng)
}

function Get-GameProcesses([string[]] $Names = @('Spyro-Win64-Shipping', 'Spyro'), [string] $Dir = $GameDir) {
    $prefix = $Dir.TrimEnd('\') + '\'
    @(Get-Process -Name $Names -ErrorAction SilentlyContinue | Where-Object {
        $path = $null
        try { $path = $_.Path } catch { }
        $path -and $path.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)
    })
}
