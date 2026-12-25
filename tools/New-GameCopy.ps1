<#
.SYNOPSIS
    Makes (or removes) a second copy of the game that can run next to the Steam install, for parallel tests.

.DESCRIPTION
    A copy lives in <Root>\<Name> (default C:\SpyroCopies\<Name>) and costs about 200 MB (docs/multicopy.md):

      paks, movies, Engine\**              hard links to the install (the root must be on its volume)
      mod paks, the exes, ue4ss\**         copies, without the probe's data
      steam_appid.txt, gamecopy.json       written here

    The probe folder gets the stops, replay takes and resume.txt of the install's probe, then this
    checkout's mods are deployed into the copy.

    The copy's saves, user config, logs and crash reports are its own: -saveddirsuffix=<Name> moves its
    Saved folder to %LOCALAPPDATA%\Falcon\Saved_<Name>, seeded with the real save and user config and
    forced into a window (-Window). Point $env:SPYRO_GAME_DIR at the copy and every tool here uses it.

    -Remove deletes the copy and its Saved_<Name> folder, after checking that it is a copy, that no game
    runs from it and that it holds no junction or symbolic link.

    After a game update, remove and recreate every copy.

.PARAMETER Name
    Letters and digits only (the game drops anything else from -saveddirsuffix).

.PARAMETER Remove
    Delete the copy instead of making it.

.PARAMETER List
    List the copies under -Root.

.PARAMETER Refresh
    Make the copy again over an existing one (exe, UE4SS, seed files, deploy); the saved folder is kept.

.PARAMETER NoDeploy
    Don't deploy this checkout's mods into the copy.

.PARAMETER NoSteamAppId
    Don't write steam_appid.txt next to the copy's exe.

.EXAMPLE
    .\tools\New-GameCopy.ps1 -Name b
    $env:SPYRO_GAME_DIR = 'C:\SpyroCopies\b'; .\tools\Restart-Game.ps1
    .\tools\New-GameCopy.ps1 -Name b -Remove
#>
param(
    [string] $Name,
    [switch] $Remove,
    [switch] $List,
    [switch] $Refresh,
    [switch] $NoDeploy,
    [switch] $NoSteamAppId,
    # The copy's window: x,y,width,height. Default: the next free third-of-the-screen tile.
    [string] $Window,
    # low (a new copy's default): the lowest pixel work, set before each launch too; keep: as they are.
    [ValidateSet('', 'low', 'keep')] [string] $Graphics,
    [string] $Root = $(if ($env:SPYRO_COPIES_ROOT) { $env:SPYRO_COPIES_ROOT } else { 'C:\SpyroCopies' })
)

$ErrorActionPreference = 'Stop'
# The source is always the real install, whatever SPYRO_GAME_DIR says.
$savedGameDir = $env:SPYRO_GAME_DIR
$env:SPYRO_GAME_DIR = $null
try { . "$PSScriptRoot\Config.ps1" } finally { $env:SPYRO_GAME_DIR = $savedGameDir }

$Root = [IO.Path]::GetFullPath($Root).TrimEnd('\')
$install = [IO.Path]::GetFullPath($InstallDir).TrimEnd('\')

if ($List) {
    foreach ($d in Get-ChildItem -LiteralPath $Root -Directory -ErrorAction SilentlyContinue) {
        $f = Join-Path $d.FullName 'gamecopy.json'
        if (-not (Test-Path -LiteralPath $f)) { continue }
        $c = Get-Content -LiteralPath $f -Raw | ConvertFrom-Json
        $running = @(Get-GameProcesses -Dir $d.FullName).Count -gt 0
        Write-Output ("{0,-10} {1}  saved: {2}{3}" -f $c.name, $d.FullName, $c.savedDir, $(if ($running) { '  [running]' }))
    }
    return
}

if ($Name -notmatch '^[A-Za-z0-9]{1,16}$') { throw "-Name must be 1-16 letters or digits (got '$Name')." }
$copy = Join-Path $Root $Name
$savedDir = Join-Path $env:LOCALAPPDATA "Falcon\Saved_$Name"

function Assert-SafeCopyPath([string] $path) {
    $full = [IO.Path]::GetFullPath($path).TrimEnd('\')
    if (-not $full.StartsWith("$Root\", [StringComparison]::OrdinalIgnoreCase)) { throw "$full is not under $Root" }
    if ($install.StartsWith("$full\", [StringComparison]::OrdinalIgnoreCase) -or $full -ieq $install -or
        $full.StartsWith("$install\", [StringComparison]::OrdinalIgnoreCase)) {
        throw "$full overlaps the install $install"
    }
}

if ($Remove) {
    if (-not (Test-Path -LiteralPath $copy)) { Write-Host "No copy at $copy"; }
    else {
        Assert-SafeCopyPath $copy
        if (-not (Test-Path -LiteralPath (Join-Path $copy 'gamecopy.json'))) { throw "$copy has no gamecopy.json: not a game copy, not touching it." }
        if (@(Get-GameProcesses -Dir $copy).Count) { throw "The game is running from $copy; close it first." }
        $links = @(Get-ChildItem -LiteralPath $copy -Recurse -Force -Attributes ReparsePoint -ErrorAction SilentlyContinue)
        if ($links.Count) { throw "$copy holds a junction or symbolic link ($($links[0].FullName)); delete it by hand." }
        $paks = @(Get-ChildItem (Join-Path $install 'Falcon\Content\Paks') -Filter '*.pak' | ForEach-Object { [pscustomobject]@{ Path = $_.FullName; Length = $_.Length } })
        # File by file: deleting a hard link removes this name of it, never the install's data.
        foreach ($f in Get-ChildItem -LiteralPath $copy -Recurse -Force -File) {
            if ($f.IsReadOnly) { $f.IsReadOnly = $false }
            [IO.File]::Delete($f.FullName)
        }
        Get-ChildItem -LiteralPath $copy -Recurse -Force -Directory | Sort-Object { $_.FullName.Length } -Descending |
            ForEach-Object { [IO.Directory]::Delete($_.FullName) }
        [IO.Directory]::Delete($copy)
        foreach ($p in $paks) {
            $now = Get-Item -LiteralPath $p.Path -ErrorAction SilentlyContinue
            if (-not $now -or $now.Length -ne $p.Length) { throw "After removing the copy, $($p.Path) changed: check the install!" }
        }
        Write-Host "Removed $copy (the install's paks are intact)"
    }
    $savedFull = [IO.Path]::GetFullPath($savedDir)
    if ((Test-Path -LiteralPath $savedFull) -and (Split-Path -Leaf $savedFull) -eq "Saved_$Name") {
        Remove-Item -LiteralPath $savedFull -Recurse -Force
        Write-Host "Removed $savedFull"
    }
    return
}

if ([IO.Path]::GetPathRoot($Root) -ine [IO.Path]::GetPathRoot($install)) {
    throw "$Root is not on the install's volume ($([IO.Path]::GetPathRoot($install))): the paks are hard links, which can't cross volumes."
}
Assert-SafeCopyPath $copy
if ((Test-Path -LiteralPath (Join-Path $copy 'gamecopy.json')) -and -not $Refresh) { throw "$copy exists (use -Refresh to make it again, -Remove to delete it)." }
if (@(Get-GameProcesses -Dir $copy).Count) { throw "The game is running from $copy; close it first." }
New-Item -ItemType Directory -Force $copy | Out-Null

function New-Link([string] $target, [string] $link) {
    $existing = Get-Item -LiteralPath $link -ErrorAction SilentlyContinue
    if ($existing) {
        if ($existing.Length -eq (Get-Item -LiteralPath $target).Length) { return }
        [IO.File]::Delete($link)
    }
    New-Item -ItemType Directory -Force (Split-Path -Parent $link) | Out-Null
    New-Item -ItemType HardLink -Path $link -Target $target | Out-Null
}
function Copy-Tree([string] $from, [string] $to, [string[]] $excludeDirs = @()) {
    if (-not (Test-Path -LiteralPath $from)) { return }
    $rc = @($from, $to, '/E', '/NFL', '/NDL', '/NJH', '/NJS', '/NP', '/R:1', '/W:1')
    if ($excludeDirs) { $rc += '/XD'; $rc += $excludeDirs }
    & robocopy.exe @rc | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "robocopy $from -> $to failed ($LASTEXITCODE)" }
}

# Hard links: the paks, movies and the engine's third-party DLLs, none of which the game writes.
$links = 0
foreach ($f in @(Get-ChildItem (Join-Path $install 'Falcon\Content\Paks') -Filter 'pakchunk*.pak') +
               @(Get-ChildItem (Join-Path $install 'Falcon\Content\Movies') -Recurse -File -ErrorAction SilentlyContinue) +
               @(Get-ChildItem (Join-Path $install 'Engine') -Recurse -File)) {
    New-Link $f.FullName (Join-Path $copy $f.FullName.Substring($install.Length + 1))
    $links++
}
# Copies: mod paks, the exe and UE4SS with its mods (of the probe only its Scripts).
$srcWin64 = Join-Path $install 'Falcon\Binaries\Win64'
$dstWin64 = Join-Path $copy 'Falcon\Binaries\Win64'
foreach ($d in '~mods', 'LogicMods') {
    Copy-Tree (Join-Path $install "Falcon\Content\Paks\$d") (Join-Path $copy "Falcon\Content\Paks\$d")
}
New-Item -ItemType Directory -Force $dstWin64 | Out-Null
foreach ($f in 'Spyro-Win64-Shipping.exe', 'dwmapi.dll') { Copy-Item -LiteralPath (Join-Path $srcWin64 $f) (Join-Path $dstWin64 $f) -Force }
# A copy is started through Spyro.exe: the shipping exe started directly dies (docs/multicopy.md).
Copy-Item -LiteralPath (Join-Path $install 'Spyro.exe') (Join-Path $copy 'Spyro.exe') -Force
$srcProbe = Join-Path $srcWin64 'ue4ss\Mods\SpyroFpsProbe'
Copy-Tree (Join-Path $srcWin64 'ue4ss') (Join-Path $dstWin64 'ue4ss') @($srcProbe)
$dstProbe = Join-Path $dstWin64 'ue4ss\Mods\SpyroFpsProbe'
New-Item -ItemType Directory -Force $dstProbe | Out-Null
Remove-Item -LiteralPath (Join-Path $dstWin64 'ue4ss\UE4SS.log') -ErrorAction SilentlyContinue
$ue4ssIni = Join-Path $dstWin64 'ue4ss\UE4SS-settings.ini'
if (Test-Path -LiteralPath $ue4ssIni) {
    $ini = [IO.File]::ReadAllText($ue4ssIni)
    $ini = $ini -replace '(?m)^ConsoleEnabled = .*$', 'ConsoleEnabled = 0' -replace '(?m)^GuiConsoleEnabled = .*$', 'GuiConsoleEnabled = 0' -replace '(?m)^GuiConsoleVisible = .*$', 'GuiConsoleVisible = 0'
    [IO.File]::WriteAllText($ue4ssIni, $ini)
}
# Every file of a take but its runs: without its text boxes, chests or NPC moves a replay drifts from the recording.
function Test-ProbeSeed([string] $name) {
    $name -in 'routes.txt', 'replay_takes.txt', 'resume.txt' -or
        $name -match '^replay_LS\d+_\d{8}_\d{6}_(?!run|compare)\w+\.(csv|txt)$'
}
$seeded = 0
if (Test-Path -LiteralPath $srcProbe) {
    foreach ($f in Get-ChildItem -LiteralPath $srcProbe -File | Where-Object { Test-ProbeSeed $_.Name }) {
        Copy-Item -LiteralPath $f.FullName (Join-Path $dstProbe $f.Name) -Force
        $seeded++
    }
}
if ($NoSteamAppId) { Remove-Item -LiteralPath (Join-Path $dstWin64 'steam_appid.txt') -ErrorAction SilentlyContinue }
else { [IO.File]::WriteAllText((Join-Path $dstWin64 'steam_appid.txt'), '996580', [Text.Encoding]::ASCII) }

$realSaved = Join-Path $env:LOCALAPPDATA 'Falcon\Saved'
foreach ($d in 'SaveGames', 'Config') {
    $to = Join-Path $savedDir $d
    if (-not (Test-Path -LiteralPath $to)) { Copy-Tree (Join-Path $realSaved $d) $to }
}

# In the user config and on the command line: an argument wins over the saved settings.
if (-not $Window) {
    $prev = $null
    $f0 = Join-Path $copy 'gamecopy.json'
    if (Test-Path -LiteralPath $f0) { $prev = (Get-Content -LiteralPath $f0 -Raw | ConvertFrom-Json).window }
    if ($prev) { $Window = $prev }
    else {
        $taken = @(Get-ChildItem -LiteralPath $Root -Directory -ErrorAction SilentlyContinue | Where-Object { $_.FullName -ne $copy } |
            ForEach-Object { $j = Join-Path $_.FullName 'gamecopy.json'; if (Test-Path $j) { (Get-Content $j -Raw | ConvertFrom-Json).window } })
        # Down the right column, then along the bottom row, then cascading; the top left stays the install's.
        Add-Type -AssemblyName System.Windows.Forms
        $area = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
        $tw = [int]($area.Width / 3); $th = [int]($area.Height / 3)
        $x2 = $area.X + 2 * $tw; $y1 = $area.Y + $th; $y2 = $area.Y + 2 * $th
        $tiles = @(
            "$x2,$($area.Y),$tw,$th", "$x2,$y1,$tw,$th", "$x2,$y2,$tw,$th",
            "$($area.X),$y2,$tw,$th", "$($area.X + $tw),$y2,$tw,$th") + @(1..12 | ForEach-Object { '{0},{1},{2},{3}' -f (40 * $_), (40 * $_), $tw, $th })
        $Window = $tiles | Where-Object { $taken -notcontains $_ } | Select-Object -First 1
    }
}
$win = @($Window -split ',' | ForEach-Object { [int]$_.Trim() })
# These place the client area: leave room in the tile for the frame and the title bar.
$client = @(($win[0] + 8), ($win[1] + 31), ($win[2] - 16), ($win[3] - 39))
if ($win.Count -ne 4) { throw "-Window must be x,y,width,height (got '$Window')." }
$userSettings = Join-Path $savedDir 'Config\WindowsNoEditor\GameUserSettings.ini'
New-Item -ItemType Directory -Force (Split-Path -Parent $userSettings) | Out-Null
$lines = New-Object System.Collections.Generic.List[string]
if (Test-Path -LiteralPath $userSettings) { $lines.AddRange([string[]](Get-Content -LiteralPath $userSettings)) }
$want = [ordered]@{ FullscreenMode = '2'; LastConfirmedFullscreenMode = '2'; PreferredFullscreenMode = '2'
    ResolutionSizeX = "$($client[2])"; ResolutionSizeY = "$($client[3])"
    LastUserConfirmedResolutionSizeX = "$($client[2])"; LastUserConfirmedResolutionSizeY = "$($client[3])" }
$section = $lines.IndexOf('[/Script/Engine.GameUserSettings]')
if ($section -lt 0) { $lines.Insert(0, '[/Script/Engine.GameUserSettings]'); $lines.Insert(1, '') }
Set-IniSection $lines '/Script/Engine.GameUserSettings' $want
[IO.File]::WriteAllLines($userSettings, $lines)
# Not given: the copy's earlier choice.
if (-not $Graphics) {
    $f0 = Join-Path $copy 'gamecopy.json'
    $Graphics = if ((Test-Path -LiteralPath $f0) -and (Get-Content -LiteralPath $f0 -Raw | ConvertFrom-Json).graphics -eq 'keep') { 'keep' } else { 'low' }
}
if ($Graphics -eq 'low') { Set-LowGraphics (Split-Path -Parent $userSettings) }

$info = [ordered]@{
    name     = $Name
    source   = $install
    savedDir = $savedDir
    args     = @("-saveddirsuffix=$Name", '-windowed', "-ResX=$($client[2])", "-ResY=$($client[3])", "-WinX=$($client[0])", "-WinY=$($client[1])")
    window   = ($win -join ',')
    graphics = $Graphics
    created  = (Get-Date -Format o)
}
[IO.File]::WriteAllText((Join-Path $copy 'gamecopy.json'), ($info | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
Write-Host "Copy $Name at $copy, window $($win -join ',') ($links hard links, $seeded probe seed files, saved folder $savedDir)"

# Windows Firewall asks about every new exe path; reading the rules needs no elevation.
try {
    $exe = (Join-Path $copy 'Falcon\Binaries\Win64\Spyro-Win64-Shipping.exe').ToLowerInvariant()
    $ruled = @(Get-NetFirewallApplicationFilter -ErrorAction Stop | Where-Object { $_.Program -and $_.Program.ToLowerInvariant() -eq $exe })
    if ($ruled.Count -eq 0) {
        Write-Warning "No firewall rule for this copy's exe: Windows will ask about it on the first launch. Run once from an elevated PowerShell: tools\Add-GameCopyFirewallRules.ps1 -Names $Name (or use one of the names a..h after running it with its defaults)."
    }
} catch { }

if (-not $NoDeploy) {
    $env:SPYRO_GAME_DIR = $copy
    try { & (Join-Path $PSScriptRoot 'Install-UE4SS.ps1') -ModsOnly -Probe } finally { $env:SPYRO_GAME_DIR = $savedGameDir }
}
