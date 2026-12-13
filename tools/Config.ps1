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
