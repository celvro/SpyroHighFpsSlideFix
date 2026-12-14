<#
.SYNOPSIS
    The stricter coverage view: has every enemy, boss and minigame been DEFEATED (or finished) in a
    recording, at 30 FPS and at a high cap? Offline and quick: writes build\coverage\defeats.md and .json.

.DESCRIPTION
    Rows (docs/defeat-matrix.md):
      enemy / fodder  one per character class x level, from the level maps: an actor of that class placed
                      in the map's PersistentLevel ("placed"), or its Blueprint class imported by the map
                      ("spawned": spawners, level scripts). Read with AssetDump --placements over every
                      .umap under Plugins\Levels (about a second; cached in build\coverage\placements.tsv).
      boss            one per boss class (Characters\Boss) x level it is placed in.
      minigame        one per minigame x level: the named side activities of the list in $MinigameTable
                      (docs/defeat-matrix.md cites it), each checked against the game Blueprint that runs it.
    The character who fights it is the level's: Spyro, or Sheila / Sgt Byrd / Bentley / Agent 9 / Sparx in
    their own levels (a sub-character section is a level of its own).

    What counts as a defeat, per cap (the rule is in docs/defeat-matrix.md, decided from the data):
      tour     a world-tour stop whose target (autotest_anims.csv, who=target) is seen in a living state
               and then in a death state (Death, Dead, InstantDeath, DeathByFire, LaunchToDeath,
               Death_*, BeastKilled, Shell_Destroy) during the same stop and pass. build\tour\*\ and the
               probe folder's autotest_anims_*.csv / minigame_anims_*.csv.
      replay   a "# death,..." line in a replay's *_actors.csv (lib/actortrace.lua, from 2026-12-13): the
               character turned IsDead during the recording or a run, within DefeatRadius of the player.
               Older actor traces cannot show a defeat: a killed enemy stays in the level with its rows,
               and the actors that do vanish went with a sublevel streaming out.
      manual   tools\defeats-manual.json: a hand-checked entry (a minigame finished in a take, a boss
               beaten), with its take and cap.
    "High" is a cap >= HighCap, or uncapped.

    Record next, per gap: "tour" when the route has a stop for that class in that level (Spyro's levels;
    Tour-Unattended.ps1 -Levels ...), "hand take" otherwise (bosses, fodder, sub-character levels, classes
    the route has no stop for), "minigame take" for a minigame.

.EXAMPLE
    tools\Get-DefeatMatrix.ps1
.EXAMPLE
    tools\Get-DefeatMatrix.ps1 -HighCap 160
#>
param(
    [int] $HighCap = 120,
    [double] $DefeatRadius = 2000,   # a replay death further than this from the player is not his
    [string] $BuildDir,              # tours (default: this checkout's build\, else the main checkout's)
    [string] $ProbeDir,              # deployed probe folder (default: tools\Config.ps1)
    [string] $ContentDir,            # unpacked paks holding chunk0/1/2 (default: the game's)
    [string] $Placements,            # placements TSV (default: build\coverage\placements.tsv, made when missing)
    [string] $RoutesFile,            # route seed (default: ue4ss\DevMods\SpyroFpsProbe\routes.txt)
    [string] $ManualFile,            # hand-checked defeats (default: tools\defeats-manual.json)
    [string] $RandomAiFile,          # classes whose AI draws at random (default: tools\random-ai.txt)
    [string] $WeaknessFile,          # class -> kill method (default: the probe's tools\worldtour\weakness.lua)
    [string] $Out,                   # report (default: build\coverage\defeats.md; the .json beside it)
    [int] $Next = 15,
    [switch] $RefreshPlacements,     # re-read the level maps even when the cached TSV exists
    [switch] $PassThru,
    [switch] $Quiet
)
$ErrorActionPreference = 'Stop'
$givenBuild = $BuildDir; $givenProbe = $ProbeDir
. "$PSScriptRoot\Config.ps1"
$defaultProbe = $ProbeDir
$BuildDir = $givenBuild; $ProbeDir = $givenProbe
$inv = [Globalization.CultureInfo]::InvariantCulture
$UNCAPPED = 1000

# ---------------------------------------------------------------- tables -------------------------------
# Levels played as someone other than Spyro (tools\Get-Coverage.ps1's $PlayAsLevels, by name).
$LevelCharacter = @{
    LS306 = 'Sheila'; LS315 = 'Sgt Byrd'; LS324 = 'Bentley'; LS333 = 'Agent 9'
    LS309 = 'Sparx'; LS318 = 'Sparx'; LS327 = 'Sparx'; LS336 = 'Sparx'
}
# Classes fought by someone other than the level's character (the yeti is Bentley's boxing match).
$ClassCharacter = @{ CBS3009 = 'Bentley' }
# Minigames: every named side activity in the list the user supplied on 2026-12-13 (a Google summary of the
# Reignited Trilogy's Orb challenges, Egg minigames and bonus activities; docs/defeat-matrix.md), one per
# level. Pattern, where one is known, is the game's own Blueprint (placed or imported in that level's maps,
# or "map:<name>" for a map of its own) that proves it is there; the report lists any pattern not found.
# Who: the character who plays it. Left out: Spyro 1's egg thief chases (thieves are fodder rows), the
# companion and Sparx stages (their enemies are rows of their own), and egg fights against a boss class
# (Sleepyhead, the twin dragons, the Ox: boss rows).
# Level|Name|Who|Pattern
$MinigameTable = @'
LS105|Flight time trial|Spyro (flying)|^Flight_StageController
LS111|Flight time trial|Spyro (flying)|^Flight_StageController
LS117|Flight time trial|Spyro (flying)|^Flight_StageController
LS123|Flight time trial|Spyro (flying)|^Flight_StageController
LS129|Flight time trial|Spyro (flying)|^Flight_StageController
LS201|Hunter's glide challenge|Spyro|^BP_LS201_FirstJump_HunterController_C$
LS202|Light the gem lamps|Spyro|
LS202|Lizard hunt|Spyro|
LS203|Idol block puzzle|Spyro|^BP_8BlockController_C$
LS203|Feed the fish idol|Spyro|^Controller_Fish_Game_C$
LS203|Coloured stone jumping|Spyro|^BP_5-ColorBlock_Controller_C$
LS203|Hula girl rescue|Spyro|^HulaController_C$
LS204|Hockey vs goalie|Spyro|^Goal_Blueprint_C$
LS204|Hockey one on one|Spyro|^HockeySetup_Blueprint_C$
LS205|Factory glide|Spyro|
LS205|Lightning thief chase|Spyro|^BP_205_ThiefSpawnerController_C$
LS206|Turtle soup I|Spyro|^BP_Orb_Turtle_Controller_C$
LS206|Turtle soup II|Spyro|^BP_Orb_Turtle_Controller_C$
LS206|Turtle boxes|Spyro|^BP_OrbChallenge_BoxTurtle_Spawner_C$
LS207|Manta ray ring ride I|Spyro|^BP_Spyro_MantaRayRide_C$
LS207|Manta ray ring ride II|Spyro|^BP_Spyro_MantaRayRide_C$
LS207|Seahorse rescue|Spyro (sub)|^SharkSub1_C$
LS209|Time attack|Spyro (flying)|^Flight_StageController
LS209|Hunter's ring race|Spyro (flying)|^209_Ring_Hunter_C$
LS211|Draclet cave|Spyro|
LS211|Snow leopard rescue|Spyro|
LS212|Lava lizard egg protection I|Spyro|
LS212|Lava lizard egg protection II|Spyro|
LS212|Dem bones dance|Spyro|
LS213|Cowlek herding|Spyro|^BP_LS213_Cowlek_HerdedTrigger_C$
LS213|Seed planting|Spyro|^BP_LS213_SeedResetController_C$
LS214|Trouble with the trolley|Spyro (trolley)|^Trolly_C$
LS214|Mine field|Spyro|
LS215|Capture the flags|Spyro|
LS215|Duck and cover|Spyro|
LS216|Earthshaper bash|Spyro|
LS216|Alchemist escort|Spyro|
LS216|Supercharge door smash|Spyro|
LS217|Crystal geysers I|Spyro|^SpitObject_CheddaChallenge_C$
LS217|Crystal geysers II|Spyro|^SpitObject_CheddaChallenge_C$
LS217|Party crashers|Spyro|^HunterMiniGameController_Blueprint_C$
LS218|Hippo berry feeding|Spyro|
LS218|Lamp thieves|Spyro|
LS220|Time attack|Spyro (flying)|^Flight_StageController
LS220|Hunter's parasail challenge|Spyro (flying)|^220_Gate_Hunter_C$
LS221|Time attack|Spyro (flying)|^Flight_StageController
LS221|Hunter's bungee jump challenge|Spyro (flying)|^CNS2186_HunterJetpack_C$
LS223|Fix the fountain|Spyro|
LS223|Chase the thieves|Spyro|
LS223|Professor's pencil trading|Spyro|
LS224|Break down doors|Spyro|
LS224|Agent Zero's secret hideout|Spyro|
LS224|Ring the bells|Spyro|^2Bells_Controller_C$
LS225|UFO alien invasion|Spyro|^225_SheepSaucer_C$
LS225|Bombing run|Spyro|^OxBombingSetup_C$
LS226|Bug extermination|Spyro|
LS226|Supercharge scarecrows|Spyro|
LS226|Switch puzzle|Spyro|
LS228|Time attack|Spyro (flying)|^Flight_StageController
LS228|Hunter's balloon shootout|Spyro (flying)|^CNS2111_Hunter_C$
LS229|Tunnel of love|Spyro|
LS229|Shooting gallery|Spyro|^229_ShootingGallery_C$
LS229|Dunk tank|Spyro|^229_DunkTankTarget_C$
LS302|Lizard skating I|Spyro (skateboard)|^BP_SkateboardTriggerVolume_C$
LS302|Lizard skating II|Spyro (skateboard)|^BP_CNS3707_HunterSkater_LS302_C$
LS302|Sheila's courtyard|Sheila|
LS303|Sun seed spirits|Spyro|^BP_CNS3702_SunSeed_Controller_C$
LS303|Bell tower glide|Spyro|^LS303_Bell_Idle_Loop_Controller_C$
LS304|Tiki lodge|Spyro|^BP_LS304_TikiBaseController_C$
LS304|Egg thief supercharge|Spyro|
LS304|Sgt Byrd's idol heads|Sgt Byrd|^BP_LS304_TikiHeadController_C$
LS305|Bluto's nuclear shark|Spyro|^BP_LS305_BlutoCamController_C$
LS305|High-speed underwater tunnel|Spyro|^BP_SharkRiverFluidSimTrigger_C$
LS305|Sheila's sandcastle|Sheila|
LS307|Time attack|Spyro (flying)|^Flight_StageController
LS307|Race the butterflies|Spyro (flying)|^butterflyTargetController_C$
LS307|Hunter's dogfight|Spyro (flying)|^Mission_Master_Flight_Race_C$
LS311|Nancy's ice skating|Spyro|^BP_LS311_NancyCameraController_C$
LS311|Egg thief supercharge|Spyro|^BP_SpyroThiefChallengeRespawner_C$
LS311|TNT ice cave|Spyro|
LS312|Skate park trick competition|Spyro (skateboard)|^BP_SkateScoreChallenge_C$
LS312|Wolfie the dog fetch|Spyro|^BP_LS312_FarleyBallController_C$
LS312|Sgt Byrd's bone hunt|Sgt Byrd|
LS313|Escort the twins|Spyro|
LS313|Sheila's mushroom bounce|Sheila|
LS314|Panda boat escort|Spyro|^BP_RailShooter_314_C$
LS314|Egg thief supercharge|Spyro|^BP_CES3047_UmbrellaRhynoc_BambooTerrace_Pursuer_C$
LS314|Bentley's bamboo smash|Bentley|^BP_LS314_BambooShoots_C$
LS316|Time attack|Spyro (flying)|^Flight_StageController
LS316|Race the planes|Spyro (flying)|^BP_CES3341_CowsFlyingPlane_Plane_Race_C$
LS316|Hunter's UFO chase|Spyro (flying)|^BP_HunterUFOPath_C$
LS320|Submarine shark battle|Spyro (sub)|^BP_LS320_SubMinigame_C$
LS320|Skateboard race vs Rhynocs|Spyro (skateboard)|^BP_SkateboardRaceChallenge_C$
LS320|Acid river swim|Spyro|
LS321|Yeti boxing|Bentley|^BP_BoxingChallenge_C$
LS321|Cat hockey|Spyro|^BP_LS321_CatHockeyChallenge_C$
LS321|Snowman laser melting|Spyro|
LS322|Agent 9's ninja shooter|Agent 9|^LS322_Agent9NonSpawnerController_C$
LS322|Ninja box smash|Spyro|
LS323|Jack and the beanstalk|Spyro|
LS323|Cat witch chess puzzle|Spyro|^BP_LS323_SlidingBlockGroupController_C$
LS323|Sgt Byrd's temple|Sgt Byrd|^BP_LS323_TempleGateController_C$
LS325|Time attack|Spyro (flying)|^Flight_StageController
LS325|Race the bumblebees|Spyro (flying)|^BP_BeeTarget_Controller_C$
LS325|Hunter's boat chase|Spyro (flying)|^BP_LS325_MinigameSplineBoat_C$
LS329|Bentley's whack-a-mole|Bentley|^map:LS329_Whack_A_Mole$
LS329|Crystal slide|Spyro|
LS329|Flying thief chase|Spyro|
LS330|Jamal's tank battle|Spyro|
LS330|Manta ray shark battle|Spyro|^BP_LS330_MantaRaySpawn_C$
LS330|Sheila's temple|Sheila|
LS331|Hovercraft demolition derby|Agent 9|^LS331_design_minigame_tank_C$
LS331|Rockslide cave|Spyro|
LS331|Agent 9's tomb shooter|Agent 9|^BP_LS331_Agent9TopDownController_C$
LS332|Bailey gang shootout|Agent 9|^map:LS332_agent9_shooting_challenge$
LS332|Underwater dinosaur tunnel|Spyro|^map:LS332_holiday_swimming_challenge$
LS334|Time attack|Spyro (flying)|^Flight_StageController
LS334|Race the blue-footed boobies|Spyro (flying)|^BP_SeagullTarget_Controller_C$
LS334|Hunter's UFO race|Spyro (flying)|^BP_UFORaceEndTriggerController_C$
LS337|Yeti skateboarding race|Spyro (skateboard)|^BP_SkateboardRaceChallenge_C$
LS337|Submarine battle|Spyro (sub)|^BP_LS337_SubmarineMinigame_C$
LS337|Final sorceress UFO fight|Spyro|^BP_Spyro_SaucerRide_C$
'@
$Minigames = @(foreach ($line in $MinigameTable -split "`r?`n") {
    $f = $line.Split('|')
    if ($f.Count -ge 4 -and $f[0] -match '^LS\d{3}$') { @{ Level = $f[0]; Name = $f[1]; Who = $f[2]; Pattern = $f[3] } }
})
# Enemy states that mean it was defeated (FalconEnemy's BP_GetCurrentStateName; every state the 2026-11 and
# 2026-12 tours logged for a target was read: 'Explode' is a bomber's own attack and '*Burned' an enemy that
# takes a second hit, so neither counts).
$DeathStatePattern = '^(Death|Dead|InstantDeath|DeathByFire|LaunchToDeath|BeastKilled|Shell_Destroy)(_|$)'

# ---------------------------------------------------------------- paths --------------------------------
function Get-MainCheckout {
    try {
        $common = (& git -C $RepoRoot rev-parse --path-format=absolute --git-common-dir 2>$null)
        if ($LASTEXITCODE -eq 0 -and $common) { return Split-Path -Parent $common.Trim() }
    } catch { }
    return $null
}
# Tours are read from every checkout's build\: tour parts and kill runs are written by whichever worktree
# queued them, and a whole tour usually sits in the main checkout's. A -BuildDir given reads that one only.
$BuildDirs = @()
if ($BuildDir) { $BuildDirs = @($BuildDir) }
else {
    $BuildDirs = @(Join-Path $RepoRoot 'build')
    $main = Get-MainCheckout
    if ($main) {
        $BuildDirs += Join-Path $main 'build'
        $wt = Join-Path $main '.claude\worktrees'
        if (Test-Path $wt) { $BuildDirs += @(Get-ChildItem $wt -Directory | ForEach-Object { Join-Path $_.FullName 'build' }) }
    }
    $seenDirs = @{}
    $BuildDirs = @($BuildDirs | Where-Object { $k = ([IO.Path]::GetFullPath($_)).TrimEnd('\').ToLowerInvariant(); $new = -not $seenDirs[$k]; $seenDirs[$k] = $true; $new -and (Test-Path $_) })
    $BuildDir = $BuildDirs[0]
}
if (-not $PSBoundParameters.ContainsKey('ProbeDir')) { $ProbeDir = $defaultProbe }
if (-not $ContentDir) { $ContentDir = Join-Path $GameDir 'Falcon\Content\Paks' }
if (-not $RoutesFile) { $RoutesFile = Join-Path $RepoRoot 'ue4ss\DevMods\SpyroFpsProbe\routes.txt' }
if (-not $ManualFile) { $ManualFile = Join-Path $RepoRoot 'tools\defeats-manual.json' }
if (-not $RandomAiFile) { $RandomAiFile = Join-Path $RepoRoot 'tools\random-ai.txt' }
if (-not $WeaknessFile) { $WeaknessFile = Join-Path $RepoRoot 'ue4ss\DevMods\SpyroFpsProbe\Scripts\tools\worldtour\weakness.lua' }
if (-not $Out) { $Out = Join-Path $RepoRoot 'build\coverage\defeats.md' }
$jsonOut = [IO.Path]::ChangeExtension($Out, '.json')
if (-not $Placements) { $Placements = Join-Path (Split-Path -Parent $Out) 'placements.tsv' }
function Test-Dir([string] $p) { return ($p -and (Test-Path -LiteralPath $p -PathType Container)) }
function Test-File([string] $p) { return ($p -and (Test-Path -LiteralPath $p -PathType Leaf)) }
# Lines of a file the game may still be writing: opened shared; one that cannot be opened reads as empty.
# Lazy, so a loop that stops at the header reads no further.
if (-not ('DefeatIO' -as [type])) {
    Add-Type -TypeDefinition @"
using System.Collections.Generic;
using System.IO;
public static class DefeatIO {
    public static IEnumerable<string> Lines(string path) {
        FileStream fs;
        try { fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete); }
        catch (IOException) { yield break; }
        catch (System.UnauthorizedAccessException) { yield break; }
        using (var r = new StreamReader(fs)) {
            string line;
            while ((line = r.ReadLine()) != null) yield return line;
        }
    }
}
"@
}
$inputs = [ordered]@{}

# ---------------------------------------------------------------- content: levels and classes ----------
$levelNames = [ordered]@{}
$classInfo = @{}          # id -> @{ Id; Name; Category }
$assetToId = @{}          # asset base name (lower) -> id
$idRegex = '^(C[A-Z]S\d+[A-Z]?)_(.+)$'
function Split-Camel([string] $s) {
    $s = $s -replace '_Home$', '' -replace '_', ' '
    return ([regex]::Replace($s, '(?<=[a-z0-9])(?=[A-Z])', ' ')).Trim()
}
$pluginDirs = @()
if (Test-Dir $ContentDir) {
    foreach ($c in @('chunk0\Falcon', 'chunk1', 'chunk2')) { $p = Join-Path $ContentDir "$c\Plugins"; if (Test-Dir $p) { $pluginDirs += $p } }
}
foreach ($plugins in $pluginDirs) {
    $lv = Join-Path $plugins 'Levels'
    if (Test-Dir $lv) {
        foreach ($d in [IO.Directory]::EnumerateDirectories($lv)) {
            $n = [IO.Path]::GetFileName($d)
            if ($n -match '^(LS\d(\d\d))_(.+)$' -and [int]$Matches[2] -ge 1 -and -not $levelNames.Contains($Matches[1])) { $levelNames[$Matches[1]] = Split-Camel $Matches[3] }
        }
    }
    $ch = Join-Path $plugins 'Characters'
    if (-not (Test-Dir $ch)) { continue }
    foreach ($catDir in [IO.Directory]::EnumerateDirectories($ch)) {
        $cat = [IO.Path]::GetFileName($catDir)
        if ($cat -notin @('Boss', 'Enemy', 'Fodder', 'Npc', 'Player')) { continue }
        foreach ($folder in [IO.Directory]::EnumerateDirectories($catDir)) {
            $fn = [IO.Path]::GetFileName($folder)
            if ($fn -notmatch $idRegex) { continue }
            $id = $Matches[1]; $cname = $Matches[2]
            if (-not $classInfo.ContainsKey($id)) { $classInfo[$id] = @{ Id = $id; Name = $cname; Category = $cat } }
            elseif ($classInfo[$id].Name -eq 'NameHere') { $classInfo[$id].Name = $cname }
            foreach ($f in [IO.Directory]::EnumerateFiles($folder, '*.uasset', [IO.SearchOption]::AllDirectories)) {
                $b = [IO.Path]::GetFileNameWithoutExtension($f).ToLowerInvariant()
                if (-not $assetToId.ContainsKey($b)) { $assetToId[$b] = $id }
            }
        }
    }
}
$inputs['levels'] = $levelNames.Count
$inputs['character classes'] = $classInfo.Count

# A class name (BP_CES2038_BreezebuilderChick_C) -> its character id and category, or $null.
$resolveCache = @{}
function Resolve-Class([string] $name) {
    if ($resolveCache.ContainsKey($name)) { return $resolveCache[$name] }
    $base = $name -replace '_C$', ''
    $id = $assetToId[$base.ToLowerInvariant()]
    if (-not $id -and $base -match '(?:^|_)(C[A-Z]S\d+[A-Z]?)(?:_|$)') { $id = $Matches[1] }
    $r = $null
    if ($id) {
        $cat = $null
        if ($classInfo.ContainsKey($id)) { $cat = $classInfo[$id].Category }
        elseif ($id -match '^C([A-Z])S') { $cat = @{ B = 'Boss'; E = 'Enemy'; F = 'Fodder'; N = 'Npc'; P = 'Player' }[$Matches[1]] }
        # A boss folder also holds its helpers (Metalhead's tesla coils, Crush's circles): only the boss's own
        # Blueprint (BP_CBS1003_Metalhead_C, BP_208_CBS2003_Ripto_C) is the boss being defeated. The helper
        # names are every non-boss class the level maps place from a boss folder (2026-12-13).
        $main = -not ($cat -eq 'Boss' -and $base -match 'TeslaCoil|TargetDummy|Circle|MoveTarget|Manager|Watcher|Mount|Projectile|OrbDropper|Spawner|Cutscene')
        $r = @{ Id = $id; Category = $cat; Main = $main }
    }
    $resolveCache[$name] = $r
    return $r
}
function Get-Kind([string] $category) {
    switch ($category) { 'Boss' { 'boss' } 'Enemy' { 'enemy' } 'Fodder' { 'fodder' } default { $null } }
}

# ---------------------------------------------------------------- placements ---------------------------
if ($RefreshPlacements -or -not (Test-File $Placements)) {
    $exe = Join-Path $RepoRoot 'build\AssetDump\AssetDump.exe'
    if (-not (Test-File $exe)) { $main = Get-MainCheckout; if ($main) { $exe = Join-Path $main 'build\AssetDump\AssetDump.exe' } }
    $roots = @($pluginDirs | ForEach-Object { Join-Path $_ 'Levels' } | Where-Object { Test-Dir $_ })
    if ((Test-File $exe) -and $roots.Count) {
        $dir = Split-Path -Parent $Placements
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
        # AssetDump prints a summary line on stderr; with 'Stop' Windows PowerShell 5.1 turns that into a
        # terminating NativeCommandError even through 2>$null, so relax it for this call.
        $eap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        try { $text = & $exe --placements @roots 2>$null } finally { $ErrorActionPreference = $eap }
        if ($LASTEXITCODE -eq 0) { [IO.File]::WriteAllLines($Placements, [string[]]@($text)) }
        else { Write-Warning "AssetDump --placements failed ($LASTEXITCODE): build it with dotnet build tools/AssetDump -c Release -o build/AssetDump" }
    } else { Write-Warning "no AssetDump or no unpacked levels: rows come from the route and the recordings only" }
}
$rows = @{}                # "LS213|enemy|CES2038" -> row
$levelClasses = @{}        # level -> HashSet of class names placed/imported there, plus "map:<map name>"
function Get-Row([string] $level, [string] $kind, [string] $key, [string] $label) {
    $k = "$level|$kind|$key"
    $r = $rows[$k]
    if (-not $r) {
        $who = 'Spyro'; if ($LevelCharacter.ContainsKey($level)) { $who = $LevelCharacter[$level] }
        $r = [pscustomobject]@{ Level = $level; Kind = $kind; Key = $key; Label = $label; Who = $who
            Placed = 0; Spawned = $false; RouteStop = $false; Evidence = ''; RandomAi = ''
            At30 = (New-Object 'System.Collections.Generic.List[string]')
            AtHigh = (New-Object 'System.Collections.Generic.List[string]')
            Status = 'none'; How = ''; Weakness = '' }
        $rows[$k] = $r
    }
    return $r
}
function Get-ClassRow([string] $level, [string] $className, [switch] $Defeat) {
    $c = Resolve-Class $className
    if (-not $c -or ($Defeat -and -not $c.Main)) { return $null }
    $kind = Get-Kind $c.Category
    if (-not $kind) { return $null }
    $label = $c.Id; if ($classInfo.ContainsKey($c.Id)) { $label = "$($c.Id)_$($classInfo[$c.Id].Name)" }
    $r = Get-Row $level $kind $c.Id $label
    if ($ClassCharacter.ContainsKey($c.Id)) { $r.Who = $ClassCharacter[$c.Id] }
    return $r
}
$placementLines = 0
if (Test-File $Placements) {
    foreach ($line in [DefeatIO]::Lines($Placements)) {
        $f = $line.Split("`t")
        if ($f.Count -lt 4) { continue }
        if ($f[0] -notmatch '[\\/]Levels[\\/](LS\d{3})_[^\\/]+[\\/]') { continue }
        $level = $Matches[1]
        $placementLines++
        if (-not $levelClasses.ContainsKey($level)) { $levelClasses[$level] = New-Object 'System.Collections.Generic.HashSet[string]' }
        [void]$levelClasses[$level].Add($f[2])
        [void]$levelClasses[$level].Add('map:' + [IO.Path]::GetFileNameWithoutExtension($f[0]))
        $r = Get-ClassRow $level $f[2]
        if (-not $r) { continue }
        if ($f[1] -eq 'placed') { $r.Placed++ } else { $r.Spawned = $true }
    }
}
$inputs['placement lines'] = $placementLines

# Minigames present in the content (or listed, when there is no placements file to check them against).
$missingMinigames = New-Object 'System.Collections.Generic.List[string]'
foreach ($m in $Minigames) {
    $r = Get-Row $m.Level 'minigame' $m.Name $m.Name
    $r.Who = $m.Who
    if (-not $m.Pattern) { $r.Evidence = 'list'; continue }
    $found = $null
    if ($levelClasses.ContainsKey($m.Level)) { foreach ($c in $levelClasses[$m.Level]) { if ($c -match $m.Pattern) { $found = $c; break } } }
    if ($found) { $r.Evidence = $found -replace '^map:', 'map ' ; $r.Placed = 1 }
    else { $r.Evidence = 'list (class not found)'; if ($levelClasses.Count -gt 0) { $missingMinigames.Add("$($m.Level) $($m.Name)") } }
}

# ---------------------------------------------------------------- route --------------------------------
$routeStops = 0
if (Test-File $RoutesFile) {
    foreach ($line in [DefeatIO]::Lines($RoutesFile)) {
        $line = $line.TrimStart([char]0xFEFF)
        if (-not $line -or $line.StartsWith('#')) { continue }
        $f = $line.Split('|')
        if ($f.Count -lt 11 -or $f[0] -notmatch '^LS\d{3}$') { continue }
        $routeStops++
        if ($f[9] -notin @('flame', 'flameClose', 'charge')) { continue }   # stops that attack it
        $r = Get-ClassRow $f[0] $f[10]
        if ($r) { $r.RouteStop = $true }
    }
}
$inputs['route stops'] = $routeStops

function Add-Defeat($r, [int] $cap, [string] $source) {
    if (-not $r) { return }
    if ($cap -le 0) { $cap = $UNCAPPED }
    if ($cap -le 45) { if (-not $r.At30.Contains($source)) { $r.At30.Add($source) } }
    elseif ($cap -ge $HighCap) { if (-not $r.AtHigh.Contains($source)) { $r.AtHigh.Add($source) } }
}

# ---------------------------------------------------------------- tour (target death states) -----------
# Returns the defeats in one autotest_anims CSV: @{ Cap; Level; Stop; Script; Class } per stop and pass whose
# target went from a living state to a death state.
function Read-TourDefeats([string] $path) {
    $found = New-Object 'System.Collections.Generic.List[object]'
    $iCap = -1; $iPass = -1; $iLevel = -1; $iStop = -1; $iScript = -1; $iWho = -1; $iClass = -1; $iState = -1
    $alive = @{}; $done = @{}
    $first = $true
    foreach ($line in [DefeatIO]::Lines($path)) {
        if ($first) {
            $first = $false
            $h = $line.TrimStart([char]0xFEFF).Split(',')
            $iCap = [array]::IndexOf($h, 'cap'); $iPass = [array]::IndexOf($h, 'pass'); $iLevel = [array]::IndexOf($h, 'level')
            $iStop = [array]::IndexOf($h, 'stop'); $iScript = [array]::IndexOf($h, 'script'); $iWho = [array]::IndexOf($h, 'who')
            $iClass = [array]::IndexOf($h, 'class'); $iState = [array]::IndexOf($h, 'state')
            if ($iWho -lt 0 -or $iState -lt 0 -or $iClass -lt 0) { return ,$found }
            if ($iPass -lt 0) { $iPass = $iStop }   # minigame_anims has no pass column
            continue
        }
        if ($line.IndexOf(',target,', [StringComparison]::Ordinal) -lt 0) { continue }
        $f = $line.Split(',')
        if ($f.Count -le $iState -or $f[$iWho] -ne 'target') { continue }
        $k = $f[$iCap] + '|' + $f[$iPass] + '|' + $f[$iLevel] + '|' + $f[$iStop] + '|' + $f[$iScript] + '|' + $f[$iClass]
        if ($done.ContainsKey($k)) { continue }
        $state = $f[$iState]
        if ($state -match $DeathStatePattern) {
            if ($alive.ContainsKey($k)) {
                $done[$k] = $true
                $cap = 0; [void][int]::TryParse($f[$iCap], [ref]$cap)
                $found.Add(@{ Cap = $cap; Level = $f[$iLevel]; Stop = $f[$iStop]; Script = $f[$iScript]; Class = $f[$iClass]; State = $state })
            }
        } elseif ($state -ne '') { $alive[$k] = $true }
    }
    return ,$found
}
$tourFiles = @()
# Whole tours (Tour-Unattended.ps1), tour parts through the coordinator (tour_part.ps1) and its kill runs.
foreach ($bd in $BuildDirs) {
    foreach ($sub in 'tour', 's3tour', 'kills') {
        $tourRoot = Join-Path $bd $sub
        if (-not (Test-Dir $tourRoot)) { continue }
        foreach ($d in (Get-ChildItem $tourRoot -Directory | Sort-Object Name)) {
            $f = Join-Path $d.FullName 'autotest_anims.csv'
            if (Test-File $f) { $tourFiles += @{ Path = $f; Source = "$sub $($d.Name)" } }
        }
    }
}
if (Test-Dir $ProbeDir) {
    foreach ($f in (Get-ChildItem $ProbeDir -Filter '*_anims_*.csv' | Where-Object { $_.Name -match '^(autotest|minigame)_anims_(\d{8}_\d{6})\.csv$' })) {
        $tourFiles += @{ Path = $f.FullName; Source = "$($Matches[1]) $($Matches[2])" }
    }
}
$tourDefeats = 0
foreach ($t in $tourFiles) {
    foreach ($d in (Read-TourDefeats $t.Path)) {
        if ($d.Level -notmatch '^LS\d{3}$') { continue }
        $r = Get-ClassRow $d.Level $d.Class -Defeat
        if (-not $r) { continue }
        $tourDefeats++
        Add-Defeat $r $d.Cap "$($t.Source) stop $($d.Stop) $($d.Script)"
    }
}
$inputs['tour anim files'] = $tourFiles.Count
$inputs['tour defeats'] = $tourDefeats

# ---------------------------------------------------------------- replay deaths ------------------------
# "# death,t,name,class,x,y,z,dist,who,charging,montage,state,dt" lines of one *_actors.csv.
function Read-ReplayDeaths([string] $path) {
    $found = New-Object 'System.Collections.Generic.List[object]'
    $on = $false
    foreach ($line in [DefeatIO]::Lines($path)) {
        if ($line.StartsWith('# deaths,')) { $on = $true; continue }
        if (-not $on -and $line.StartsWith('t,')) { break }   # a trace from before the death log: header only
        if (-not $line.StartsWith('# death,')) { continue }
        $f = $line.Split(',')
        if ($f.Count -lt 13) { continue }
        $dist = -1.0; [void][double]::TryParse($f[7], [Globalization.NumberStyles]::Float, $inv, [ref]$dist)
        $dt = 0.0; [void][double]::TryParse($f[12], [Globalization.NumberStyles]::Float, $inv, [ref]$dt)
        $found.Add(@{ T = $f[1]; Name = $f[2]; Class = $f[3]; Dist = $dist; Who = $f[8]; State = $f[11]; Dt = $dt })
    }
    return @{ On = $on; Deaths = $found }
}
$replayFiles = 0; $replayTraced = 0; $replayDefeats = 0
if (Test-Dir $ProbeDir) {
    foreach ($af in (Get-ChildItem $ProbeDir -Filter 'replay_LS*_actors.csv')) {
        if ($af.Name -notmatch '^replay_((LS\d{3})_\d{8}_\d{6})_(ref|run(\d+)_\d{8}_\d{6})_actors\.csv$') { continue }
        $take = $Matches[1]; $level = $Matches[2]; $isRef = $Matches[3] -eq 'ref'; $runCap = if ($isRef) { -1 } else { [int]$Matches[4] }
        $replayFiles++
        $res = Read-ReplayDeaths $af.FullName
        if (-not $res.On) { continue }
        $replayTraced++
        foreach ($d in $res.Deaths) {
            if ($d.Dist -lt 0 -or $d.Dist -gt $DefeatRadius) { continue }
            $r = Get-ClassRow $level $d.Class -Defeat
            if (-not $r) { continue }
            $cap = $runCap
            if ($isRef) { $cap = if ($d.Dt -gt 0) { [int][math]::Round(1.0 / $d.Dt) } else { 30 } }
            $what = if ($isRef) { 'recording' } else { "run$runCap" }
            $replayDefeats++
            Add-Defeat $r $cap "take $take $what"
        }
    }
}
$inputs['replay actor traces'] = $replayFiles
$inputs['  with the death log'] = $replayTraced
$inputs['replay defeats'] = $replayDefeats

# ---------------------------------------------------------------- manual entries -----------------------
$manualCount = 0
if (Test-File $ManualFile) {
    $m = Get-Content -LiteralPath $ManualFile -Raw | ConvertFrom-Json
    foreach ($e in @($m.entries)) {
        if (-not $e.level -or $null -eq $e.cap) { continue }   # cap 0 = uncapped
        $r = $null
        if ($e.minigame) { $r = $rows["$($e.level)|minigame|$($e.minigame)"] }
        elseif ($e.class) { $r = Get-ClassRow $e.level $e.class -Defeat }
        if (-not $r) { Write-Warning "defeats-manual: no row for $($e.level) $($e.minigame)$($e.class)"; continue }
        $manualCount++
        Add-Defeat $r ([int]$e.cap) ("manual: " + $(if ($e.take) { "take $($e.take)" } else { $e.note }))
    }
}
$inputs['manual entries'] = $manualCount

# ---------------------------------------------------------------- random AI ----------------------------
# A class whose AI draws at random parts from its recording even at 30 FPS, so a 30-vs-high comparison of it
# is noise unless the replay fed the draws (tools\random-ai.txt). Strongest kind per class id: wander, then
# moves, then idle; every fodder class wanders through BP_Base_Fodder_C.
$randomRank = @{ wander = 3; moves = 2; idle = 1 }
$randomById = @{}
$randomClasses = 0
if (Test-File $RandomAiFile) {
    foreach ($line in [DefeatIO]::Lines($RandomAiFile)) {
        if (-not $line -or $line.StartsWith('#')) { continue }
        $f = $line.Split('|')
        if ($f.Count -lt 2 -or -not $randomRank.ContainsKey($f[1])) { continue }
        $c = Resolve-Class $f[0]
        if (-not $c) { continue }
        $randomClasses++
        if (-not $randomById.ContainsKey($c.Id) -or $randomRank[$f[1]] -gt $randomRank[$randomById[$c.Id]]) { $randomById[$c.Id] = $f[1] }
    }
}
foreach ($r in $rows.Values) {
    if ($r.Kind -eq 'minigame') { continue }
    if ($r.Kind -eq 'fodder' -and $randomClasses -gt 0) { $r.RandomAi = 'wander'; continue }   # through BP_Base_Fodder_C
    if ($randomById.ContainsKey($r.Key)) { $r.RandomAi = $randomById[$r.Key] }
}
$inputs['random AI classes'] = $randomClasses

# ---------------------------------------------------------------- weakness -----------------------------
# How each class can be killed (tools/Get-EnemyWeakness.ps1, from the enemy state machines). A class id with
# several Blueprints takes the most hopeful method of them, as the probe's kill mode does.
$weakRank = @{ flame = 8; charge = 7; flameBack = 6; none = 5; headbash = 4; powerup = 3; character = 2; other = 1 }
$weakById = @{}
$weakClasses = 0
if (Test-File $WeaknessFile) {
    foreach ($line in [DefeatIO]::Lines($WeaknessFile)) {
        if ($line -notmatch '^\s*\["([^"]+)"\]\s*=\s*"(\w+)"') { continue }
        $m = $Matches[2]
        $c = Resolve-Class $Matches[1]
        if (-not $c -or -not $weakRank.ContainsKey($m)) { continue }
        $weakClasses++
        $have = $weakById[$c.Id]
        if (-not $have -or $weakRank[$m] -gt $weakRank[$have]) { $weakById[$c.Id] = $m }
    }
}
foreach ($r in $rows.Values) {
    if ($r.Kind -ne 'minigame' -and $weakById.ContainsKey($r.Key)) { $r.Weakness = $weakById[$r.Key] }
}
$inputs['weakness classes'] = $weakClasses
$manualWeakness = @{ headbash = $true; powerup = $true; character = $true; other = $true }

# ---------------------------------------------------------------- status and record next ---------------
foreach ($r in $rows.Values) {
    $r.Status = if ($r.At30.Count -and $r.AtHigh.Count) { 'both' } elseif ($r.At30.Count) { '30 only' } elseif ($r.AtHigh.Count) { 'high only' } else { 'none' }
    if ($r.Status -eq 'both') { continue }
    # Kill runs (the tour's kill mode, at 30) take what an automatic attack can reach; the rest is a hand
    # take, with the reason: bosses, flight and speedway levels, other characters' levels, enemies only a
    # power-up, a headbash or another character can kill, and classes the route has no attack stop for.
    $name = [string]$levelNames[$r.Level]
    $r.How = if ($r.Kind -eq 'minigame') { 'minigame take' }
             elseif ($r.Kind -eq 'boss') { 'hand take (boss)' }
             elseif ($name -match 'Flight|Speedway') { 'hand take (flight)' }
             elseif ($r.Who -ne 'Spyro') { "hand take ($($r.Who))" }
             elseif ($manualWeakness.ContainsKey($r.Weakness)) { "hand take ($($r.Weakness))" }
             elseif ($r.Label -match '^CES[13]\d+_[A-Za-z]*Thief') { 'hand take (chase)' }   # Spyro 1 and 3 egg thieves flee: never hit by a kill run (Spyro 2's thieves fight)
             elseif ($r.RouteStop) { 'kill run' }
             else { 'kill run (hunt)' }   # no route stop: the kill run's hunt finds it alive in the level
}
$kindOrder = @{ boss = 0; enemy = 1; minigame = 2; fodder = 3 }
$sorted = @($rows.Values | Sort-Object @{ e = { $kindOrder[$_.Kind] } }, Level, Label)

function Get-Counts([string] $kind) {
    $all = @($rows.Values | Where-Object Kind -eq $kind)
    [ordered]@{ kind = $kind; total = $all.Count
        both = @($all | Where-Object Status -eq 'both').Count
        only30 = @($all | Where-Object Status -eq '30 only').Count
        onlyHigh = @($all | Where-Object Status -eq 'high only').Count
        none = @($all | Where-Object Status -eq 'none').Count }
}
$counts = [ordered]@{}
foreach ($k in 'enemy', 'boss', 'minigame', 'fodder') { $counts[$k] = Get-Counts $k }
$plural = @{ enemy = 'enemies'; boss = 'bosses'; minigame = 'minigames'; fodder = 'fodder' }
$verb = @{ enemy = 'defeated'; boss = 'defeated'; minigame = 'finished'; fodder = 'defeated' }
$summaryLine = (@('enemy', 'boss', 'minigame', 'fodder') | ForEach-Object {
    "$($plural[$_]) $($verb[$_]) at both caps: $($counts[$_].both)/$($counts[$_].total)" }) -join '; '

# Record next: per method, the levels that close the most gaps.
$gaps = @($sorted | Where-Object Status -ne 'both')
$groups = [ordered]@{}
foreach ($r in $gaps) {
    $k = "$($r.How)|$($r.Level)"
    if (-not $groups.Contains($k)) { $groups[$k] = New-Object 'System.Collections.Generic.List[object]' }
    $groups[$k].Add($r)
}
$nextRows = New-Object 'System.Collections.Generic.List[object]'
foreach ($g in $groups.Values) {
    $labels = @(); foreach ($r in $g) { if ($labels.Count -lt 6) { $labels += $r.Label } }
    $bosses = 0; foreach ($r in $g) { if ($r.Kind -eq 'boss') { $bosses++ } }
    $nextRows.Add([pscustomobject]@{ How = $g[0].How; Level = $g[0].Level; Gaps = [int]$g.Count; Bosses = $bosses
        Items = ($labels -join ', ') + $(if ($g.Count -gt 6) { ', ...' } else { '' }) })
}
$nextRows = @($nextRows | Sort-Object @{ Expression = 'Bosses'; Descending = $true }, @{ Expression = 'Gaps'; Descending = $true }, Level)
$tourLevels = @($gaps | Where-Object How -like 'kill run*' | ForEach-Object Level | Sort-Object -Unique)

# ---------------------------------------------------------------- report -------------------------------
$sb = New-Object Text.StringBuilder
function W([string] $s = '') { [void]$sb.AppendLine($s) }
function Show-Cap([System.Collections.Generic.List[string]] $l) {
    if ($l.Count -eq 0) { return '' }
    $s = $l[0]; if ($l.Count -gt 1) { $s += " (+$($l.Count - 1))" }
    return $s
}
W '# Defeat matrix'
W ''
W "Generated $((Get-Date).ToString('yyyy-MM-dd HH:mm')) by tools\Get-DefeatMatrix.ps1 (high cap >= $HighCap or uncapped; docs\defeat-matrix.md)."
W ''
W "**Summary**: $summaryLine"
W ''
W '| Kind | Rows | Both caps | 30 only | High only | None |'
W '|---|---|---|---|---|---|'
foreach ($c in $counts.Values) { W "| $($c.kind) | $($c.total) | $($c.both) | $($c.only30) | $($c.onlyHigh) | $($c.none) |" }
W ''
W ('Inputs: ' + (($inputs.GetEnumerator() | ForEach-Object { "$($_.Key) $($_.Value)" }) -join ', '))
if ($missingMinigames.Count) { W ''; W "Minigames whose game class was not found in the level maps (kept, from the list): $($missingMinigames -join '; ')" }
W ''
W '## Record next'
W ''
if ($tourLevels.Count) {
    W "Kill runs (the tour's kill mode attacks each class with its weakness until it dies; one request per level, docs\defeat-matrix.md):"
    W ''
    W '```powershell'
    W ".\tools\Request-GameTest.ps1 -Script tools\tests\game\tour_part.ps1 -Level <level> -Arguments '-Level','<level>','-Caps','30','-Kill','-Budget','480'"
    W '```'
    W ''
    W "Levels: $($tourLevels -join ', ')"
    W ''
}
W '| How | Level | Name | Gaps | Bosses | First gaps |'
W '|---|---|---|---|---|---|'
foreach ($n in ($nextRows | Select-Object -First $Next)) { W "| $($n.How) | $($n.Level) | $($levelNames[$n.Level]) | $($n.Gaps) | $($n.Bosses) | $($n.Items) |" }
W ''
W '## Matrix'
foreach ($kind in 'boss', 'enemy', 'minigame', 'fodder') {
    W ''
    W "### $($plural[$kind])"
    W ''
    W '| Level | Name | Class / minigame | Fought by | In level | Random AI | Weakness | Defeated at 30 | Defeated high | Status | Record next |'
    W '|---|---|---|---|---|---|---|---|---|---|---|'
    foreach ($r in ($sorted | Where-Object Kind -eq $kind)) {
        $where = if ($r.Kind -eq 'minigame') { $r.Evidence } elseif ($r.Placed) { "placed $($r.Placed)" } elseif ($r.Spawned) { 'spawned' } else { 'seen' }
        if ($r.RouteStop) { $where += ', route' }
        W "| $($r.Level) | $($levelNames[$r.Level]) | $($r.Label) | $($r.Who) | $where | $($r.RandomAi) | $($r.Weakness) | $(Show-Cap $r.At30) | $(Show-Cap $r.AtHigh) | $($r.Status) | $($r.How) |"
    }
}
$outDir = Split-Path -Parent $Out
if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Force $outDir | Out-Null }
[IO.File]::WriteAllText($Out, $sb.ToString(), [Text.UTF8Encoding]::new($false))

# The hand takes, per level, for the user to record (bosses, flight levels, other characters, power-ups).
$hand = @($gaps | Where-Object { $_.How -like 'hand take*' })
$sb = New-Object Text.StringBuilder
W '# Hand takes to record'
W ''
W "Generated $((Get-Date).ToString('yyyy-MM-dd HH:mm')) by tools\Get-DefeatMatrix.ps1: the enemies, bosses and fodder an automatic kill run cannot reach, and what is missing (a defeat at 30, at a high cap, or both). Record each as a level replay take that kills it at 30 (the level-replay skill); its replay at a high cap is the other half. Minigames are in defeats.md."
W ''
W '| Level | Name | Kind | Class | Weakness | Why by hand | Missing |'
W '|---|---|---|---|---|---|---|'
foreach ($r in ($hand | Sort-Object Level, @{ e = { $kindOrder[$_.Kind] } }, Label)) {
    $why = $r.How -replace '^hand take \((.*)\)$', '$1'
    $missing = switch ($r.Status) { 'none' { '30 and high' } '30 only' { 'high' } 'high only' { '30' } }
    W "| $($r.Level) | $($levelNames[$r.Level]) | $($r.Kind) | $($r.Label) | $($r.Weakness) | $why | $missing |"
}
$handOut = Join-Path $outDir 'hand-takes.md'
[IO.File]::WriteAllText($handOut, $sb.ToString(), [Text.UTF8Encoding]::new($false))

$json = [ordered]@{
    generated = (Get-Date).ToString('s'); highCap = $HighCap; summary = $summaryLine; counts = $counts
    inputs = $inputs; tourLevels = $tourLevels
    next = @($nextRows | Select-Object -First $Next | ForEach-Object { [ordered]@{ how = $_.How; level = $_.Level; name = $levelNames[$_.Level]; gaps = $_.Gaps; bosses = $_.Bosses } })
    rows = @($sorted | ForEach-Object { [ordered]@{ level = $_.Level; kind = $_.Kind; key = $_.Key; label = $_.Label; who = $_.Who
        placed = $_.Placed; spawned = $_.Spawned; evidence = $_.Evidence; randomAi = $_.RandomAi; weakness = $_.Weakness; routeStop = $_.RouteStop; at30 = @($_.At30); atHigh = @($_.AtHigh); status = $_.Status; how = $_.How } })
}
[IO.File]::WriteAllText($jsonOut, ($json | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))

if (-not $Quiet) {
    Write-Host $summaryLine
    Write-Host "Wrote $Out and $jsonOut"
}
if ($PassThru) { return [pscustomobject]@{ Rows = $rows; Counts = $counts; Summary = $summaryLine; Next = $nextRows; TourLevels = $tourLevels; MissingMinigames = $missingMinigames } }
