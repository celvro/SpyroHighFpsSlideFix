<#
.SYNOPSIS
    How far the roadmap's first "done" criterion is: every level, playable character, minigame, boss and
    enemy class measured at 30 FPS and at a high cap. Offline: reads what the tools already wrote.

.DESCRIPTION
    Joins everything that counts as a measurement into one report, build\coverage\coverage.md:

      tour         build\tour\*\autotest.csv and the probe folder's autotest_*.csv (cap, level, script,
                   note per row). A stop's note is the character it stands at, or "Spyro <ability>".
                   The script played at an enemy (walk / flame / charge) also counts for Spyro's ability.
      tour finds   build\tour\*\compare-autotest.txt, its "Cross-checked" table. An entity is open when
                   the newest tour that measured it flagged it.
      minigames    the probe folder's minigame_*.csv (same columns as the tour's).
      replay takes replay_takes.txt and replay_<take>_*.csv in the probe folder. The recording's cap is
                   read from its frame times; each run's from its file name (run0 = uncapped = high).
                   Spyro's abilities come from the recording (walk; charge from "charging"; hop from
                   "pressed_jump"), the characters from the "# actor" header of each *_actors.csv.
      animtest     build\animtest\*\animtest.csv and the probe folder's animtest_<stamp>.csv. Class-wide:
                   the test room is not the level, so it counts in the class list, not the level matrix.
      findings     docs\findings\*.md. A doc that names a class id (CES1015) or a level (LS213 or its
                   name) marks that entity with the doc's status, read from the findings table in
                   CLAUDE.md (open / fixed / explained). Ability docs (jump-glide, charge-*, flame-*,
                   sliding-walking, flight) apply to Spyro's matching abilities in the levels they name.
      fix modules  a class id named in ue4ss\Mods\...\Scripts\fixes\*.lua is "fixed" wherever it was
                   measured.

    What each level should contain comes from the route seed (routes.txt: the scan sweep found every
    character there), the classes seen in tours and takes, and the tables at the top of this script
    (flight levels, the levels you play as someone else, minigames the route does not name). The class
    list is every character folder under Falcon/Plugins/Characters in the unpacked paks; asset names map
    back to their folder's id, so BP_Cowlek_C counts as CFS2186_Cowlek.

    Status of one entity, worst news first:
      never     no measurement at 30 and at a high cap
      partial   measured, but not at both 30 and >= HighCap
      measured  30 and >= HighCap
      open      a findings doc with an open status names it, or the newest tour flagged it
      fixed     a fix module names the class, or a "fixed" findings doc names it
      explained a findings doc names it as matching 30 FPS / not worth fixing / not the framerate
    Precedence of the notes on a measured entity: fix module > open doc > fixed doc > explained doc >
    tour flag. Missing inputs are skipped and read as "never".

.EXAMPLE
    tools\Get-Coverage.ps1
.EXAMPLE
    tools\Get-Coverage.ps1 -HighCap 160 -Out build\coverage\coverage-160.md
#>
param(
    [int] $HighCap = 120,          # lowest cap that counts as "high" (uncapped counts too)
    [string] $BuildDir,            # tours and animtests (default: this checkout's build\, else the main checkout's)
    [string] $ProbeDir,            # deployed probe folder (default: tools\Config.ps1)
    [string] $ContentDir,          # unpacked paks folder holding chunk0/1/2 (default: the game's)
    [string] $RoutesFile,          # route seed (default: ue4ss\DevMods\SpyroFpsProbe\routes.txt)
    [string] $DocsDir,             # findings docs (default: docs\findings)
    [string] $StatusTable,         # file with the findings table (default: CLAUDE.md)
    [string] $FixesDir,            # fix modules (default: the shipped mod's Scripts\fixes)
    [string] $Out,                 # report path (default: build\coverage\coverage.md)
    [int] $Next = 12,              # rows in "record next"
    [switch] $PassThru,            # return the model (for tools\tests\Test-Coverage.ps1)
    [switch] $Quiet
)
$ErrorActionPreference = 'Stop'
# Config.ps1 sets $BuildDir and $ProbeDir too: keep the ones given.
$givenBuild = $BuildDir; $givenProbe = $ProbeDir
. "$PSScriptRoot\Config.ps1"
$defaultProbe = $ProbeDir
$BuildDir = $givenBuild; $ProbeDir = $givenProbe
$inv = [Globalization.CultureInfo]::InvariantCulture

# Lines of a file the game may still be writing (a replay trace in progress): opened shared, read lazily so
# a header-only read can stop early. A file that cannot be opened reads as empty.
if (-not ('CoverageIO' -as [type])) {
    Add-Type -TypeDefinition @"
using System.Collections.Generic;
using System.IO;
public static class CoverageIO {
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

# ---------------------------------------------------------------- tables -------------------------------
# Flight levels and speedways (tools/scansweep.lua's SKIP): Spyro flies, so his ability there is "fly".
$FlightLevels = @('LS105','LS111','LS117','LS123','LS129','LS209','LS220','LS221','LS228',
                  'LS307','LS316','LS325','LS334')
# Levels played as someone other than Spyro: no Spyro abilities, one playable expected.
$PlayAsLevels = @{
    LS306 = 'CPS3339'; LS315 = 'CPS3341'; LS324 = 'CPS3340'; LS333 = 'CPS3342'   # Sheila, Sgt Byrd, Bentley, Agent 9
    LS309 = 'CPS3344'; LS318 = 'CPS3344'; LS327 = 'CPS3344'; LS336 = 'CPS3344'   # Sparx
}
# Spyro's own classes and Sparx (who follows him everywhere): never "another playable" from a route note.
$SpyroIds = @('CPS1001','CPS1155','CPS1999','CPS1999B','CPS3343','CPS1156','CPS1194','CPS3344')
# Notes that are a minigame (tools/minigame.lua's ENTRIES that you board rather than play as).
$MinigamePattern = 'SharkSub|PlaneThief|Trolley'
# Minigames the route has no stop for, named by the findings docs.
$KnownMinigames = @{ LS206 = 'Turtle soup'; LS320 = 'Skateboard' }
$Abilities = @('walk','hop','glide','charge','flame')
# Findings doc file name -> Spyro abilities it measures.
$DocAbilities = [ordered]@{ 'jump|glide' = @('hop','glide'); 'charge' = @('charge'); 'flame' = @('flame');
                            'slid|walk' = @('walk'); 'flight' = @('fly') }

# ---------------------------------------------------------------- paths --------------------------------
function Get-MainCheckout {
    try {
        $common = (& git -C $RepoRoot rev-parse --path-format=absolute --git-common-dir 2>$null)
        if ($LASTEXITCODE -eq 0 -and $common) { return Split-Path -Parent $common.Trim() }
    } catch { }
    return $null
}
if (-not $BuildDir) {
    $BuildDir = Join-Path $RepoRoot 'build'
    if (-not (Test-Path (Join-Path $BuildDir 'tour')) -and -not (Test-Path (Join-Path $BuildDir 'animtest'))) {
        $main = Get-MainCheckout
        if ($main -and (Test-Path (Join-Path $main 'build'))) { $BuildDir = Join-Path $main 'build' }
    }
}
if (-not $PSBoundParameters.ContainsKey('ProbeDir')) { $ProbeDir = $defaultProbe }
if (-not $ContentDir) { $ContentDir = Join-Path $GameDir 'Falcon\Content\Paks' }
if (-not $RoutesFile) { $RoutesFile = Join-Path $RepoRoot 'ue4ss\DevMods\SpyroFpsProbe\routes.txt' }
if (-not $DocsDir) { $DocsDir = Join-Path $RepoRoot 'docs\findings' }
if (-not $StatusTable) { $StatusTable = Join-Path $RepoRoot 'CLAUDE.md' }
if (-not $FixesDir) { $FixesDir = Join-Path $RepoRoot 'ue4ss\Mods\HighFpsSlidingAndJumpFix\Scripts\fixes' }
if (-not $Out) { $Out = Join-Path $RepoRoot 'build\coverage\coverage.md' }

$inputs = [ordered]@{}   # what was read, for the report's header
function Note-Input([string] $what, $value) { $inputs[$what] = $value }
function Test-Dir([string] $p) { return ($p -and (Test-Path -LiteralPath $p -PathType Container)) }
function Test-File([string] $p) { return ($p -and (Test-Path -LiteralPath $p -PathType Leaf)) }

# ---------------------------------------------------------------- content: levels and classes ----------
$levelNames = [ordered]@{}            # LS101 -> "Artisans Home"
$classInfo = @{}                      # id -> @{ Id; Name; Category; Game }
$assetToId = @{}                      # asset base name (lower) -> id

function Split-Camel([string] $s) {
    $s = $s -replace '_Home$', '' -replace '_', ' '
    return ([regex]::Replace($s, '(?<=[a-z0-9])(?=[A-Z])', ' ')).Trim()
}
$idRegex = '^(C[A-Z]S\d+[A-Z]?)_(.+)$'

$chunks = @()
if (Test-Dir $ContentDir) {
    foreach ($c in @('chunk0\Falcon', 'chunk1', 'chunk2')) {
        $p = Join-Path $ContentDir "$c\Plugins"
        if (Test-Dir $p) { $chunks += $p }
    }
}
foreach ($plugins in $chunks) {
    $lv = Join-Path $plugins 'Levels'
    if (Test-Dir $lv) {
        foreach ($d in [IO.Directory]::EnumerateDirectories($lv)) {
            $n = [IO.Path]::GetFileName($d)
            if ($n -match '^(LS(\d)(\d\d))_(.+)$' -and [int]$Matches[3] -ge 1) {
                if (-not $levelNames.Contains($Matches[1])) { $levelNames[$Matches[1]] = Split-Camel $Matches[4] }
            }
        }
    }
    $ch = Join-Path $plugins 'Characters'
    if (-not (Test-Dir $ch)) { continue }
    foreach ($catDir in [IO.Directory]::EnumerateDirectories($ch)) {
        $cat = [IO.Path]::GetFileName($catDir)
        if ($cat -notin @('Boss','Enemy','Fodder','Npc','Player')) { continue }
        foreach ($folder in [IO.Directory]::EnumerateDirectories($catDir)) {
            $fn = [IO.Path]::GetFileName($folder)
            if ($fn -notmatch $idRegex) { continue }
            $id = $Matches[1]; $cname = $Matches[2]
            if (-not $classInfo.ContainsKey($id)) {
                $game = 0; if ($id -match '^C[A-Z]S(\d)') { $game = [int]$Matches[1] }
                $classInfo[$id] = @{ Id = $id; Name = $cname; Category = $cat; Game = $game }
            } elseif ($classInfo[$id].Name -eq 'NameHere') {
                $classInfo[$id].Name = $cname   # a template folder shares the id (CBS1000_NameHere / _Toasty)
            }
            foreach ($f in [IO.Directory]::EnumerateFiles($folder, '*.uasset', [IO.SearchOption]::AllDirectories)) {
                $b = [IO.Path]::GetFileNameWithoutExtension($f).ToLowerInvariant()
                if (-not $assetToId.ContainsKey($b)) { $assetToId[$b] = $id }
            }
        }
    }
}
if ($levelNames.Count -eq 0) {
    foreach ($r in @(@(101,135), @(201,229), @(301,337))) { for ($n = $r[0]; $n -le $r[1]; $n++) { $levelNames["LS$n"] = '' } }
}
Note-Input 'levels' $levelNames.Count
Note-Input 'character classes' $classInfo.Count

# A class name from a note or a trace -> @{ Key; Kind; Id }. Key is the class id when it maps to one.
$resolveCache = @{}
function Resolve-Class([string] $name) {
    if ($resolveCache.ContainsKey($name)) { return $resolveCache[$name] }
    $base = $name -replace '_C$', ''
    $id = $assetToId[$base.ToLowerInvariant()]
    if (-not $id -and $base -match '(?:^|_)(C[A-Z]S\d+[A-Z]?)(?:_|$)') { $id = $Matches[1] }
    if (-not $id -and $base -match '(C[A-Z]S\d+[A-Z]?)') { $id = $Matches[1] }
    $cat = $null; if ($id -and $classInfo.ContainsKey($id)) { $cat = $classInfo[$id].Category }
    if (-not $cat -and $id -match '^C([A-Z])S') {
        $cat = @{ B = 'Boss'; E = 'Enemy'; F = 'Fodder'; N = 'Npc'; P = 'Player' }[$Matches[1]]
    }
    $kind = 'other'
    if ($name -match $MinigamePattern) { $kind = 'minigame' }
    elseif ($id -and $SpyroIds -contains $id) { $kind = 'spyro' }
    elseif ($cat -eq 'Player') { $kind = 'playable' }
    elseif ($cat -eq 'Boss') { $kind = 'boss' }
    elseif ($cat -eq 'Enemy') { $kind = 'enemy' }
    elseif ($cat -eq 'Fodder') { $kind = 'fodder' }
    elseif ($cat -eq 'Npc') { $kind = 'npc' }
    $key = $base; if ($id) { $key = $id }
    $r = @{ Key = $key; Kind = $kind; Id = $id; Name = $base }
    $resolveCache[$name] = $r
    return $r
}

# ---------------------------------------------------------------- the model ----------------------------
$entities = @{}           # "LS101|enemy|CES1009" -> entity
$classSeen = @{}          # key -> HashSet of levels it is expected in
$classCaps = @{}          # key -> HashSet[int] caps measured anywhere (any level, animtest included)
$classSources = @{}       # key -> HashSet[string]
$UNCAPPED = 1000

function Get-Entity([string] $level, [string] $kind, [string] $key, [string] $label) {
    $k = "$level|$kind|$key"
    $e = $entities[$k]
    if (-not $e) {
        $e = [pscustomobject]@{ Level = $level; Kind = $kind; Key = $key; Label = $label
            Caps = (New-Object 'System.Collections.Generic.HashSet[int]')
            Sources = (New-Object 'System.Collections.Generic.HashSet[string]')
            Notes = (New-Object 'System.Collections.Generic.List[object]')
            Status = 'never'; HasRoute = $false }
        $entities[$k] = $e
        if ($kind -ne 'spyro') {
            if (-not $classSeen.ContainsKey($key)) { $classSeen[$key] = New-Object 'System.Collections.Generic.HashSet[string]' }
            [void]$classSeen[$key].Add($level)
        }
    }
    return $e
}
function Add-ClassCap([string] $key, [int] $cap, [string] $source) {
    if (-not $classCaps.ContainsKey($key)) {
        $classCaps[$key] = New-Object 'System.Collections.Generic.HashSet[int]'
        $classSources[$key] = New-Object 'System.Collections.Generic.HashSet[string]'
    }
    [void]$classCaps[$key].Add($cap); [void]$classSources[$key].Add($source)
}
function Add-Measure($e, [int] $cap, [string] $source) {
    [void]$e.Caps.Add($cap); [void]$e.Sources.Add($source)
    if ($e.Kind -ne 'spyro') { Add-ClassCap $e.Key $cap $source }
}

# Expected entities: Spyro's abilities per level, the play-as levels, the known minigames.
foreach ($lvl in @($levelNames.Keys)) {
    if ($FlightLevels -contains $lvl) { [void](Get-Entity $lvl 'spyro' 'fly' 'fly') }
    elseif (-not $PlayAsLevels.ContainsKey($lvl)) { foreach ($a in $Abilities) { [void](Get-Entity $lvl 'spyro' $a $a) } }
    if ($PlayAsLevels.ContainsKey($lvl)) {
        $id = $PlayAsLevels[$lvl]; $label = $id
        if ($classInfo.ContainsKey($id)) { $label = "${id}_$($classInfo[$id].Name)" }
        [void](Get-Entity $lvl 'playable' $id $label)
    }
    if ($KnownMinigames.ContainsKey($lvl)) { [void](Get-Entity $lvl 'minigame' $KnownMinigames[$lvl] $KnownMinigames[$lvl]) }
}

# An entity for a note at a level (a character, or "Spyro <ability>"). Returns $null for Spyro's own class.
function Get-NoteEntity([string] $level, [string] $note) {
    if ($note -match '^Spyro\b') {
        $a = ''; if ($note -match '^Spyro (\w+)') { $a = $Matches[1] }
        return Get-AbilityEntity $level $a
    }
    if (-not $note) { return $null }
    $r = Resolve-Class $note
    if ($r.Kind -eq 'spyro') { return $null }
    $label = $r.Name; if ($r.Id -and $classInfo.ContainsKey($r.Id)) { $label = "$($r.Id)_$($classInfo[$r.Id].Name)" }
    return Get-Entity $level $r.Kind $r.Key $label
}
function Get-AbilityEntity([string] $level, [string] $script) {
    $a = $script; if ($a -eq 'flameClose') { $a = 'flame' }
    if ($FlightLevels -contains $level) { $a = 'fly' }
    if ($a -ne 'fly' -and $Abilities -notcontains $a) { return $null }
    if ($PlayAsLevels.ContainsKey($level)) { return $null }
    return Get-Entity $level 'spyro' $a $a
}

# ---------------------------------------------------------------- routes -------------------------------
$routeStops = 0
if (Test-File $RoutesFile) {
    foreach ($line in [CoverageIO]::Lines($RoutesFile)) {
        $line = $line.TrimStart([char]0xFEFF)
        if (-not $line -or $line.StartsWith('#')) { continue }
        $f = $line.Split('|')
        if ($f.Count -lt 11 -or $f[0] -notmatch '^LS\d{3}$') { continue }
        $routeStops++
        $e = Get-NoteEntity $f[0] $f[10]
        if ($e) { $e.HasRoute = $true }
        $a = Get-AbilityEntity $f[0] $f[9]
        if ($a) { $a.HasRoute = $true }
    }
}
Note-Input 'route stops' $routeStops

# ---------------------------------------------------------------- tour and minigame CSVs ---------------
# Reads one CSV of cap,level,...,script,note rows. $flagMeasured, when given, collects the entity keys it
# measured (for "the newest tour that measured it").
function Read-StopCsv([string] $path, [string] $source, $measuredSet, [bool] $withAbilities) {
    $rows = 0
    $iCap = 0; $iLevel = 1; $iScript = 4; $iNote = 5
    $seen = @{}
    $first = $true
    foreach ($line in [CoverageIO]::Lines($path)) {
        if ($first) {
            $first = $false
            $h = $line.TrimStart([char]0xFEFF).Split(',')
            $iCap = [array]::IndexOf($h, 'cap'); $iLevel = [array]::IndexOf($h, 'level')
            $iScript = [array]::IndexOf($h, 'script'); $iNote = [array]::IndexOf($h, 'note')
            if ($iCap -lt 0 -or $iLevel -lt 0 -or $iNote -lt 0) { return 0 }
            continue
        }
        if ($line.StartsWith('cap,')) { continue }   # a concatenated file repeats the header
        $f = $line.Split(',')
        if ($f.Count -le $iNote) { continue }
        $rows++
        $k = $f[$iCap] + '|' + $f[$iLevel] + '|' + $(if ($iScript -ge 0) { $f[$iScript] } else { '' }) + '|' + $f[$iNote]
        if ($seen.ContainsKey($k)) { continue }
        $seen[$k] = $true
        $cap = 0; if (-not [int]::TryParse($f[$iCap], [ref]$cap)) { continue }
        if ($cap -le 0) { $cap = $UNCAPPED }
        $level = $f[$iLevel]
        if ($level -notmatch '^LS\d{3}$') { continue }
        $e = Get-NoteEntity $level $f[$iNote]
        if ($e) { Add-Measure $e $cap $source; if ($measuredSet) { [void]$measuredSet.Add("$($e.Level)|$($e.Kind)|$($e.Key)") } }
        if ($withAbilities -and $iScript -ge 0) {
            $a = Get-AbilityEntity $level $f[$iScript]
            if ($a) { Add-Measure $a $cap $source }
        }
    }
    return $rows
}

# The "Cross-checked" table of a compare-autotest.txt: entity keys it flags.
function Read-CrossChecked([string] $path) {
    $keys = New-Object 'System.Collections.Generic.HashSet[string]'
    $in = $false
    foreach ($line in [CoverageIO]::Lines($path)) {
        if ($line -match '^Cross-checked') { $in = $true; continue }
        if (-not $in) { continue }
        if ($line -match '^(LS\d{3})\s+\d+\s+(\S+)\s+(.+?)\s+\d+(?:/\d+)*\s+-?[\d.]+\s+-?[\d.]+') {
            $e = Get-NoteEntity $Matches[1] $Matches[3].Trim()
            if ($e) { [void]$keys.Add("$($e.Level)|$($e.Kind)|$($e.Key)") }
            continue
        }
        if ($line -match '^(Level|-----)') { continue }
        if ($line.Trim() -eq '') { if ($keys.Count -gt 0) { break } else { continue } }
        if ($line -match '^\S' -and $keys.Count -gt 0) { break }
    }
    return ,$keys
}

$tourFlag = @{}        # entity key -> @{ Stamp; Flagged }
$tourCount = 0; $tourRows = 0
$tourRoot = Join-Path $BuildDir 'tour'
if (Test-Dir $tourRoot) {
    foreach ($d in (Get-ChildItem $tourRoot -Directory | Sort-Object Name)) {
        $csv = Join-Path $d.FullName 'autotest.csv'
        if (-not (Test-File $csv)) { continue }
        $tourCount++
        $measured = New-Object 'System.Collections.Generic.HashSet[string]'
        $tourRows += Read-StopCsv $csv "tour $($d.Name)" $measured $true
        $flagged = New-Object 'System.Collections.Generic.HashSet[string]'
        $cmp = Join-Path $d.FullName 'compare-autotest.txt'
        if (Test-File $cmp) { $flagged = Read-CrossChecked $cmp }
        foreach ($k in $measured) { $tourFlag[$k] = @{ Stamp = $d.Name; Flagged = $flagged.Contains($k) } }
        foreach ($k in $flagged) { if (-not $measured.Contains($k)) { $tourFlag[$k] = @{ Stamp = $d.Name; Flagged = $true } } }
    }
}
$probeCsvs = 0
if (Test-Dir $ProbeDir) {
    foreach ($f in (Get-ChildItem $ProbeDir -Filter 'autotest_*.csv' | Where-Object { $_.Name -match '^autotest_\d{8}_\d{6}\.csv$' })) {
        $probeCsvs++; $tourRows += Read-StopCsv $f.FullName "tour $($f.BaseName -replace '^autotest_','')" $null $true
    }
    foreach ($f in (Get-ChildItem $ProbeDir -Filter 'minigame_*.csv' | Where-Object { $_.Name -match '^minigame_\d{8}_\d{6}\.csv$' })) {
        $probeCsvs++; $tourRows += Read-StopCsv $f.FullName "minigame $($f.BaseName -replace '^minigame_','')" $null $false
    }
}
Note-Input 'tours (build\tour)' $tourCount
Note-Input 'stop CSVs in the probe folder' $probeCsvs
Note-Input 'stop rows' $tourRows

# ---------------------------------------------------------------- replay takes ------------------------
function Read-ActorClasses([string] $path) {
    $classes = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($line in [CoverageIO]::Lines($path)) {
        if ($line.StartsWith('#')) {
            $f = $line.Split(',')
            if ($f.Count -ge 3 -and $f[0] -match 'actor') { [void]$classes.Add($f[2].Trim()) }
            continue
        }
        if ($line.StartsWith('t,')) { continue }
        break
    }
    return ,$classes
}
# Recording cap from frame times, and the abilities Spyro used.
function Read-TakeTrace([string] $path) {
    $dts = New-Object 'System.Collections.Generic.List[double]'
    $abil = New-Object 'System.Collections.Generic.HashSet[string]'
    $iDt = -1; $iSpeed = -1; $iCharge = -1; $iJump = -1
    $first = $true
    foreach ($line in [CoverageIO]::Lines($path)) {
        if ($first) {
            $first = $false; $h = $line.Split(',')
            $iDt = [array]::IndexOf($h, 'dt'); $iSpeed = [array]::IndexOf($h, 'speed')
            $iCharge = [array]::IndexOf($h, 'charging'); $iJump = [array]::IndexOf($h, 'pressed_jump')
            continue
        }
        if ($line.StartsWith('#')) { continue }
        $f = $line.Split(',')
        if ($iDt -ge 0 -and $dts.Count -lt 400 -and $f.Count -gt $iDt) {
            $v = 0.0; if ([double]::TryParse($f[$iDt], [Globalization.NumberStyles]::Float, $inv, [ref]$v) -and $v -gt 0) { $dts.Add($v) }
        }
        if ($iSpeed -ge 0 -and $f.Count -gt $iSpeed -and -not $abil.Contains('walk')) {
            $v = 0.0; if ([double]::TryParse($f[$iSpeed], [Globalization.NumberStyles]::Float, $inv, [ref]$v) -and $v -gt 1) { [void]$abil.Add('walk') }
        }
        if ($iCharge -ge 0 -and $f.Count -gt $iCharge -and $f[$iCharge] -eq 'true') { [void]$abil.Add('charge') }
        if ($iJump -ge 0 -and $f.Count -gt $iJump -and $f[$iJump] -eq 'true') { [void]$abil.Add('hop') }
    }
    $cap = 0
    if ($dts.Count -gt 0) {
        $s = $dts.ToArray(); [array]::Sort($s); $med = $s[[int][math]::Floor($s.Length / 2)]
        $cap = [int][math]::Round(1.0 / $med)
    }
    return @{ Cap = $cap; Abilities = $abil }
}

$takeIds = New-Object 'System.Collections.Generic.HashSet[string]'
$takeSummary = New-Object 'System.Collections.Generic.List[object]'
if (Test-Dir $ProbeDir) {
    $idx = Join-Path $ProbeDir 'replay_takes.txt'
    if (Test-File $idx) {
        foreach ($line in [CoverageIO]::Lines($idx)) {
            $f = $line.Trim().TrimStart([char]0xFEFF) -split '\s+'
            if ($f.Count -ge 2 -and $f[1] -match '^LS\d{3}_\d{8}_\d{6}$') { [void]$takeIds.Add($f[1]) }
        }
    }
    $replayFiles = @(Get-ChildItem $ProbeDir -Filter 'replay_LS*.csv')
    foreach ($f in $replayFiles) { if ($f.Name -match '^replay_(LS\d{3}_\d{8}_\d{6})_') { [void]$takeIds.Add($Matches[1]) } }
    $byTake = @{}
    foreach ($f in $replayFiles) {
        if ($f.Name -match '^replay_(LS\d{3}_\d{8}_\d{6})_') {
            if (-not $byTake.ContainsKey($Matches[1])) { $byTake[$Matches[1]] = New-Object 'System.Collections.Generic.List[object]' }
            $byTake[$Matches[1]].Add($f)
        }
    }
    foreach ($take in $takeIds) {
        $level = $take.Substring(0, 5)
        $files = $byTake[$take]; if (-not $files) { continue }
        # file -> cap
        $traceCaps = New-Object 'System.Collections.Generic.HashSet[int]'
        $refInfo = $null
        $ref = $files | Where-Object { $_.Name -eq "replay_${take}_ref.csv" } | Select-Object -First 1
        $runs = @($files | Where-Object { $_.Name -match '_run(\d+)_\d{8}_\d{6}\.csv$' })
        if ($ref) { $refInfo = Read-TakeTrace $ref.FullName }
        elseif ($runs.Count -gt 0) { $refInfo = Read-TakeTrace ($runs | Sort-Object Name | Select-Object -First 1).FullName; $refInfo.Cap = 0 }
        if ($refInfo -and $refInfo.Cap -gt 0) { [void]$traceCaps.Add($refInfo.Cap) }
        foreach ($r in $runs) { [void]($r.Name -match '_run(\d+)_\d{8}_\d{6}\.csv$'); $c = [int]$Matches[1]; if ($c -le 0) { $c = $UNCAPPED }; [void]$traceCaps.Add($c) }
        $src = "take $take"
        # Spyro
        $abil = @('walk'); if ($refInfo) { $abil = @($refInfo.Abilities) }
        if ($FlightLevels -contains $level) { $abil = @('fly') }
        if (-not $PlayAsLevels.ContainsKey($level)) {
            foreach ($a in $abil) { $e = Get-Entity $level 'spyro' $a $a; foreach ($c in $traceCaps) { Add-Measure $e $c $src } }
        }
        # characters, cap by cap
        $actorFiles = 0
        foreach ($af in ($files | Where-Object { $_.Name -match '_actors\.csv$' })) {
            $cap = 0
            if ($af.Name -match '_ref_actors\.csv$') { if ($refInfo) { $cap = $refInfo.Cap } }
            elseif ($af.Name -match '_run(\d+)_\d{8}_\d{6}_actors\.csv$') { $cap = [int]$Matches[1]; if ($cap -le 0) { $cap = $UNCAPPED } }
            if ($cap -le 0) { continue }
            $actorFiles++
            foreach ($cls in (Read-ActorClasses $af.FullName)) {
                $e = Get-NoteEntity $level $cls
                if ($e) { Add-Measure $e $cap $src }
            }
        }
        $capText = (@($traceCaps) | Sort-Object | ForEach-Object { if ($_ -eq $UNCAPPED) { 'uncapped' } else { "$_" } }) -join ','
        $takeSummary.Add([pscustomobject]@{ Take = $take; Caps = $capText; ActorFiles = $actorFiles })
    }
}
Note-Input 'replay takes' $takeSummary.Count

# ---------------------------------------------------------------- animtest -----------------------------
$animFiles = @()
$animRoot = Join-Path $BuildDir 'animtest'
if (Test-Dir $animRoot) { $animFiles += @(Get-ChildItem $animRoot -Recurse -Filter 'animtest.csv') }
if (Test-Dir $ProbeDir) { $animFiles += @(Get-ChildItem $ProbeDir -Filter 'animtest_*.csv' | Where-Object { $_.Name -match '^animtest_\d{8}_\d{6}\.csv$' }) }
$animClasses = New-Object 'System.Collections.Generic.HashSet[string]'
foreach ($f in $animFiles) {
    $iCap = -1; $iClass = -1; $first = $true
    foreach ($line in [CoverageIO]::Lines($f.FullName)) {
        $p = $line.Split(',')
        if ($first) { $first = $false; $iCap = [array]::IndexOf($p, 'cap'); $iClass = [array]::IndexOf($p, 'class'); if ($iCap -lt 0 -or $iClass -lt 0) { break }; continue }
        if ($p.Count -le $iClass) { continue }
        $cap = 0; if (-not [int]::TryParse($p[$iCap], [ref]$cap)) { continue }
        if ($cap -le 0) { $cap = $UNCAPPED }
        $r = Resolve-Class $p[$iClass]
        Add-ClassCap $r.Key $cap 'animtest'
        [void]$animClasses.Add($r.Key)
    }
}
Note-Input 'animtest files' $animFiles.Count

# ---------------------------------------------------------------- findings docs and fix modules ------
function Get-DocStatusClass([string] $status) {
    $s = $status.ToLowerInvariant()
    if ($s -match '\bopen\b|not fixed|not reproduced|stalls confirmed') { return 'open' }
    if ($s -match '\bfixed\b') { return 'fixed' }
    if ($s -match 'matches 30|not worth|not the framerate|no stall|explained') { return 'explained' }
    return 'measured'
}
$docStatus = @{}       # doc file name -> @{ Text; Class }
if (Test-File $StatusTable) {
    foreach ($line in [CoverageIO]::Lines($StatusTable)) {
        if ($line -match '^\|\s*`docs/findings/([^`]+\.md)`\s*\|[^|]*\|\s*(.+?)\s*\|\s*$') {
            $docStatus[$Matches[1]] = @{ Text = $Matches[2]; Class = (Get-DocStatusClass $Matches[2]) }
        }
    }
}
# Level names as letters only, for matching prose ("Cloud Temples", "Sheila's Alp").
$levelMatch = @{}
foreach ($lvl in $levelNames.Keys) {
    $n = ($levelNames[$lvl] -replace '[^A-Za-z]', '').ToLowerInvariant()
    if ($n.Length -ge 6) { $levelMatch[$lvl] = $n }
}
$docNotes = New-Object 'System.Collections.Generic.List[object]'   # @{ Doc; Class; Levels; Ids; Abilities }
if (Test-Dir $DocsDir) {
    foreach ($doc in (Get-ChildItem $DocsDir -Filter '*.md' | Sort-Object Name)) {
        $text = [IO.File]::ReadAllText($doc.FullName)
        $st = $docStatus[$doc.Name]
        $cls = 'measured'; $stText = ''
        if ($st) { $cls = $st.Class; $stText = $st.Text }
        $levels = New-Object 'System.Collections.Generic.HashSet[string]'
        foreach ($m in [regex]::Matches($text, '\bLS\d{3}\b')) { if ($levelNames.Contains($m.Value)) { [void]$levels.Add($m.Value) } }
        $letters = ($text -replace '[^A-Za-z]', '').ToLowerInvariant()
        foreach ($lvl in $levelMatch.Keys) { if ($letters.Contains($levelMatch[$lvl])) { [void]$levels.Add($lvl) } }
        $ids = New-Object 'System.Collections.Generic.HashSet[string]'
        foreach ($m in [regex]::Matches($text, '(?<![A-Za-z0-9])C[A-Z]S\d{3,4}[A-Z]?(?=_|\b)')) { [void]$ids.Add($m.Value) }
        $abil = @()
        foreach ($pat in $DocAbilities.Keys) { if ($doc.BaseName -match $pat) { $abil += $DocAbilities[$pat] } }
        $docNotes.Add(@{ Doc = $doc.Name; Class = $cls; Status = $stText; Levels = $levels; Ids = $ids; Abilities = @($abil | Select-Object -Unique) })
    }
}
Note-Input 'findings docs' $docNotes.Count

$fixedIds = @{}        # class id -> module name
if (Test-Dir $FixesDir) {
    foreach ($f in (Get-ChildItem $FixesDir -Filter '*.lua')) {
        foreach ($m in [regex]::Matches([IO.File]::ReadAllText($f.FullName), '(?<![A-Za-z0-9])C[A-Z]S\d{3,4}[A-Z]?(?=_)')) {
            if (-not $fixedIds.ContainsKey($m.Value)) { $fixedIds[$m.Value] = $f.Name }
        }
    }
}
Note-Input 'classes named by fix modules' $fixedIds.Count

# ---------------------------------------------------------------- status ------------------------------
$rank = @{ never = 0; partial = 1; measured = 2; open = 3; explained = 4; fixed = 5 }
function Get-CapStatus($caps) {
    if ($caps.Count -eq 0) { return 'never' }
    $has30 = $false; $hasHigh = $false
    foreach ($c in $caps) { if ($c -le 30) { $has30 = $true }; if ($c -ge $HighCap) { $hasHigh = $true } }
    if ($has30 -and $hasHigh) { return 'measured' }
    return 'partial'
}
# Notes: @{ Prio; Status; Why }. Higher Prio wins.
foreach ($e in $entities.Values) {
    $docMentioned = $false
    foreach ($d in $docNotes) {
        $hit = $false
        if ($e.Kind -eq 'spyro') {
            if ($d.Abilities -contains $e.Key -and $d.Levels.Contains($e.Level)) { $hit = $true }
        } elseif ($d.Ids.Contains($e.Key) -and $d.Levels.Contains($e.Level)) { $hit = $true }
        if (-not $hit) { continue }
        $docMentioned = $true
        $prio = @{ open = 4; fixed = 3; explained = 2; measured = 0 }[$d.Class]
        $e.Notes.Add(@{ Prio = $prio; Status = $d.Class; Why = $d.Doc })
    }
    if ($e.Kind -ne 'spyro' -and $fixedIds.ContainsKey($e.Key)) {
        $e.Notes.Add(@{ Prio = 5; Status = 'fixed'; Why = "fixes/$($fixedIds[$e.Key])" })
    }
    $tk = "$($e.Level)|$($e.Kind)|$($e.Key)"
    if ($tourFlag.ContainsKey($tk) -and $tourFlag[$tk].Flagged) {
        $e.Notes.Add(@{ Prio = 1; Status = 'open'; Why = "tour $($tourFlag[$tk].Stamp) cross-checked" })
    }
    $base = Get-CapStatus $e.Caps
    if ($base -eq 'never' -and $docMentioned) { $base = 'measured'; [void]$e.Sources.Add('doc') }
    $status = $base
    if ($base -ne 'never') {
        $best = $null
        foreach ($n in $e.Notes) { if ($n.Prio -gt 0 -and (-not $best -or $n.Prio -gt $best.Prio)) { $best = $n } }
        if ($best) { $status = $best.Status }
    }
    $e.Status = $status
}

# Class-wide status, for the class list.
$classRows = New-Object 'System.Collections.Generic.List[object]'
foreach ($id in ($classInfo.Keys | Sort-Object)) {
    $ci = $classInfo[$id]
    $caps = $classCaps[$id]; if (-not $caps) { $caps = @() }
    $st = Get-CapStatus $caps
    if ($st -eq 'never') {
        foreach ($d in $docNotes) { if ($d.Ids.Contains($id)) { $st = 'measured'; break } }
    }
    $levels = @(); if ($classSeen.ContainsKey($id)) { $levels = @($classSeen[$id] | Sort-Object) }
    $srcs = @(); if ($classSources.ContainsKey($id)) { $srcs = @($classSources[$id]) }
    $classRows.Add([pscustomobject]@{ Id = $id; Name = $ci.Name; Category = $ci.Category; Game = $ci.Game
        Status = $st; Levels = $levels; Sources = $srcs })
}

# ---------------------------------------------------------------- report ------------------------------
$columns = [ordered]@{ spyro = 'Spyro'; playable = 'Playables'; enemy = 'Enemies'; fodder = 'Fodder'
                      npc = 'NPCs'; boss = 'Bosses'; minigame = 'Minigames'; other = 'Other actors' }
$letter = @{ fixed = 'F'; explained = 'E'; open = 'O'; partial = 'p' }
$covered = @('measured', 'open', 'fixed', 'explained')

$byLevel = @{}
foreach ($e in $entities.Values) {
    if (-not $byLevel.ContainsKey($e.Level)) { $byLevel[$e.Level] = New-Object 'System.Collections.Generic.List[object]' }
    $byLevel[$e.Level].Add($e)
}
function Format-Cell($list, [string] $kind) {
    $items = @($list | Where-Object { $_.Kind -eq $kind })
    if ($items.Count -eq 0) { return '-' }
    $n = $items.Count
    $m = @($items | Where-Object { $covered -contains $_.Status }).Count
    $extra = @()
    foreach ($s in @('open', 'fixed', 'explained', 'partial')) {
        $c = @($items | Where-Object { $_.Status -eq $s }).Count
        if ($c -gt 0) { $extra += "$($letter[$s])$c" }
    }
    if ($kind -eq 'spyro') {
        $parts = foreach ($i in ($items | Sort-Object { [array]::IndexOf(@('walk','hop','glide','charge','flame','fly'), $_.Key) })) {
            $mark = switch ($i.Status) { 'measured' { '' } 'never' { '' } default { $letter[$i.Status] } }
            $label = $i.Key; if ($i.Status -eq 'never') { $label = "~~$label~~" }
            if ($mark) { "$label($mark)" } else { $label }
        }
        return ($parts -join ' ')
    }
    $cell = "$m/$n"
    if ($extra.Count) { $cell += ' ' + ($extra -join ' ') }
    return $cell
}

$all = @($entities.Values)
$counts = [ordered]@{}
foreach ($s in @('never', 'partial', 'measured', 'open', 'fixed', 'explained')) { $counts[$s] = @($all | Where-Object { $_.Status -eq $s }).Count }
$coveredCount = @($all | Where-Object { $covered -contains $_.Status }).Count
$levelsComplete = 0
foreach ($lvl in $byLevel.Keys) { if (-not @($byLevel[$lvl] | Where-Object { $covered -notcontains $_.Status }).Count) { $levelsComplete++ } }
$kindCounts = [ordered]@{}
foreach ($k in $columns.Keys) {
    $items = @($all | Where-Object { $_.Kind -eq $k })
    $kindCounts[$k] = @{ Total = $items.Count; Covered = @($items | Where-Object { $covered -contains $_.Status }).Count
                         Open = @($items | Where-Object { $_.Status -eq 'open' }).Count }
}
$classCounts = [ordered]@{}
foreach ($cat in @('Player', 'Boss', 'Enemy', 'Fodder', 'Npc')) {
    $rows = @($classRows | Where-Object { $_.Category -eq $cat })
    $classCounts[$cat] = @{ Total = $rows.Count; Measured = @($rows | Where-Object { $_.Status -eq 'measured' }).Count
                            Partial = @($rows | Where-Object { $_.Status -eq 'partial' }).Count
                            SeenNever = @($rows | Where-Object { $_.Status -eq 'never' -and $_.Levels.Count -gt 0 }).Count
                            Unseen = @($rows | Where-Object { $_.Status -eq 'never' -and $_.Levels.Count -eq 0 }).Count }
}

# Record next: levels ranked by never + partial + 2x open; per level what is missing.
$nextRows = New-Object 'System.Collections.Generic.List[object]'
foreach ($lvl in $byLevel.Keys) {
    $list = $byLevel[$lvl]
    $never = @($list | Where-Object { $_.Status -eq 'never' })
    $partial = @($list | Where-Object { $_.Status -eq 'partial' })
    $open = @($list | Where-Object { $_.Status -eq 'open' })
    $score = $never.Count + $partial.Count + 2 * $open.Count
    if ($score -eq 0) { continue }
    $how = @()
    $missing = @($never + $partial)
    if (@($missing | Where-Object { $_.Kind -eq 'spyro' -and $_.Key -eq 'fly' }).Count) { $how += 'flight: hand take' }
    if (@($missing | Where-Object { $_.Kind -in @('playable', 'minigame') }).Count) { $how += 'play-as/minigame: hand take (tools/minigame.lua)' }
    # The tour plays Spyro's abilities everywhere and every route stop except fodder (worldtour/plan.lua skips it).
    $gaps = @($missing | Where-Object { $_.Kind -notin @('playable', 'minigame') -and -not ($_.Kind -eq 'spyro' -and $_.Key -eq 'fly') })
    if (@($gaps | Where-Object { $_.Kind -eq 'spyro' -or ($_.HasRoute -and $_.Kind -ne 'fodder') }).Count) { $how += 'tour' }
    $fodder = @($gaps | Where-Object { $_.Kind -eq 'fodder' }).Count
    if ($fodder) { $how += "$fodder fodder (tour skips): animtest or replay take" }
    $noRoute = @($gaps | Where-Object { -not $_.HasRoute -and $_.Kind -notin @('spyro', 'fodder') }).Count
    if ($noRoute) { $how += "$noRoute with no route stop: replay take" }
    if ($open.Count) { $how += 'triage open' }
    $nextRows.Add([pscustomobject]@{ Level = $lvl; Score = $score; Never = $never.Count; Partial = $partial.Count; Open = $open.Count
        Missing = (@($never + $partial | ForEach-Object { if ($_.Kind -eq 'spyro') { "Spyro $($_.Key)" } else { $_.Label } }) | Select-Object -First 6) -join ', '
        OpenList = (@($open | ForEach-Object { if ($_.Kind -eq 'spyro') { "Spyro $($_.Key)" } else { $_.Label } }) | Select-Object -First 4) -join ', '
        How = ($how -join '; ') })
}
$nextRows = @($nextRows | Sort-Object @{ Expression = 'Score'; Descending = $true }, Level)

$sb = New-Object System.Text.StringBuilder
function W([string] $s = '') { [void]$sb.AppendLine($s) }
W '# Coverage: measured at 30 and a high cap'
W ''
W ("Generated {0} by ``tools/Get-Coverage.ps1`` (high cap: >= {1} FPS or uncapped). Roadmap criterion 1: every level, playable character, minigame, boss and enemy class measured at 30 and a high cap. See ``docs/coverage.md`` for what each source counts as." -f (Get-Date -Format 'yyyy-MM-dd HH:mm'), $HighCap)
W ''
W ('Inputs: ' + (($inputs.Keys | ForEach-Object { "$_ $($inputs[$_])" }) -join ', ') + '.')
W ''
W '## Summary'
W ''
W ("- **Entities** (level x character or Spyro ability): {0} of {1} covered ({2:P0}); never {3}, partial {4}, measured {5}, open {6}, fixed {7}, explained {8}." -f `
    $coveredCount, $all.Count, $(if ($all.Count) { $coveredCount / $all.Count } else { 0 }), $counts.never, $counts.partial, $counts.measured, $counts.open, $counts.fixed, $counts.explained)
W ("- **Levels** with every expected entity covered: {0} of {1}." -f $levelsComplete, $byLevel.Count)
foreach ($k in $kindCounts.Keys) {
    $c = $kindCounts[$k]; if ($c.Total -eq 0) { continue }
    W ("- {0}: {1}/{2} covered, {3} open." -f $columns[$k], $c.Covered, $c.Total, $c.Open)
}
W ("- **Character classes** (unpacked ``Plugins/Characters``), measured at 30 and high anywhere (animtest included):")
foreach ($cat in $classCounts.Keys) {
    $c = $classCounts[$cat]
    W ("  - {0}: {1}/{2} measured, {3} partial, {4} seen in a level but never measured, {5} never seen (no route stop or trace)." -f $cat, $c.Measured, $c.Total, $c.Partial, $c.SeenNever, $c.Unseen)
}
W ''
W '## Record next'
W ''
W 'Levels ranked by gaps (never + partial + 2 x open).'
W ''
W '| Level | Name | Never | Partial | Open | Missing (first 6) | Open | How |'
W '|---|---|---:|---:|---:|---|---|---|'
foreach ($r in ($nextRows | Select-Object -First $Next)) {
    W ("| {0} | {1} | {2} | {3} | {4} | {5} | {6} | {7} |" -f $r.Level, $levelNames[$r.Level], $r.Never, $r.Partial, $r.Open, $r.Missing, $r.OpenList, $r.How)
}
$tourLevels = @($nextRows | Select-Object -First $Next | Where-Object { $_.How -match '\btour\b' } | ForEach-Object { $_.Level })
if ($tourLevels.Count) {
    W ''
    W ('The tour reaches the gaps in {0} of these; one night at 30 and the top cap covers them:' -f $tourLevels.Count)
    W ''
    W '```powershell'
    W ('.\tools\Tour-Unattended.ps1 -Caps 30,30,320 -Levels ' + ($tourLevels -join ','))
    W '```'
}
$seenNever = @($classRows | Where-Object { $_.Status -eq 'never' -and $_.Levels.Count -gt 0 -and $_.Category -ne 'Npc' } | Sort-Object { -$_.Levels.Count }, Id)
if ($seenNever.Count) {
    W ''
    W 'Classes the route reaches but nothing has measured (players, bosses, enemies, fodder; most levels first):'
    W ''
    foreach ($c in ($seenNever | Select-Object -First $Next)) { W ("- ``{0}_{1}`` ({2}) in {3}" -f $c.Id, $c.Name, $c.Category, ($c.Levels -join ', ')) }
}
W ''
W '## Level matrix'
W ''
W 'Spyro: the abilities expected there (~~struck~~ = never measured; (O) open, (F) fixed, (E) explained, (p) only one side of 30/high). Other columns: covered/expected, then counts of O open, F fixed, E explained, p partial. "-": none expected.'
W ''
W ('| Level | Name | ' + (($columns.Values) -join ' | ') + ' |')
W ('|---|---|' + (($columns.Values | ForEach-Object { '---' }) -join '|') + '|')
foreach ($lvl in ($byLevel.Keys | Sort-Object)) {
    $list = $byLevel[$lvl]
    $cells = foreach ($k in $columns.Keys) { Format-Cell $list $k }
    W ("| {0} | {1} | {2} |" -f $lvl, $levelNames[$lvl], ($cells -join ' | '))
}
W ''
W '## Open'
W ''
$openList = @($all | Where-Object { $_.Status -eq 'open' } | Sort-Object Level, Kind, Key)
if (-not $openList.Count) { W 'Nothing open.' }
foreach ($e in $openList) {
    $why = (@($e.Notes | Where-Object { $_.Status -eq 'open' } | ForEach-Object { $_.Why }) | Select-Object -Unique) -join ', '
    $label = $e.Label; if ($e.Kind -eq 'spyro') { $label = "Spyro $($e.Key)" }
    W ("- {0} {1}: {2}" -f $e.Level, $label, $why)
}
W ''
W '## Character classes never measured'
W ''
W 'At 30 and a high cap, in any level or the animation test room. "Seen" classes have a route stop or appear in a trace; the rest were never found standing in a level (cutscene-only, spawned later, or unused).'
foreach ($cat in @('Player', 'Boss', 'Enemy', 'Fodder', 'Npc')) {
    $rows = @($classRows | Where-Object { $_.Category -eq $cat -and $_.Status -ne 'measured' })
    if (-not $rows.Count) { continue }
    W ''
    W "### $cat"
    W ''
    $seen = @($rows | Where-Object { $_.Levels.Count -gt 0 })
    $unseen = @($rows | Where-Object { $_.Levels.Count -eq 0 })
    if ($seen.Count) {
        W ('Seen: ' + ((@($seen | ForEach-Object { $s = "``$($_.Id)_$($_.Name)`` ($($_.Levels -join ' '))"; if ($_.Status -eq 'partial') { $s += ' partial' }; $s })) -join ', ') + '.')
        W ''
    }
    if ($unseen.Count) { W ("Never seen ({0}): " -f $unseen.Count + ((@($unseen | ForEach-Object { "$($_.Id)_$($_.Name)" })) -join ', ') + '.') }
}
W ''
W '## Replay takes read'
W ''
if (-not $takeSummary.Count) { W 'None.' }
foreach ($t in ($takeSummary | Sort-Object Take)) { W ("- {0}: caps {1}; {2} actor trace(s)" -f $t.Take, $t.Caps, $t.ActorFiles) }

$outDir = Split-Path -Parent $Out
if ($outDir -and -not (Test-Path $outDir)) { New-Item -ItemType Directory -Force $outDir | Out-Null }
[IO.File]::WriteAllText($Out, $sb.ToString(), (New-Object Text.UTF8Encoding($false)))

if (-not $Quiet) {
    Write-Host ("Coverage: {0}/{1} entities covered (never {2}, partial {3}, measured {4}, open {5}, fixed {6}, explained {7}); {8}/{9} levels complete" -f `
        $coveredCount, $all.Count, $counts.never, $counts.partial, $counts.measured, $counts.open, $counts.fixed, $counts.explained, $levelsComplete, $byLevel.Count)
    foreach ($cat in $classCounts.Keys) { $c = $classCounts[$cat]; Write-Host ("  {0,-7} classes {1,4}/{2,-4} measured, {3} partial, {4} seen-never, {5} unseen" -f $cat, $c.Measured, $c.Total, $c.Partial, $c.SeenNever, $c.Unseen) }
    Write-Host "Report: $Out"
}
if ($PassThru) {
    [pscustomobject]@{ Entities = $entities; Classes = $classRows; Counts = $counts; LevelsComplete = $levelsComplete
                       Next = $nextRows; Inputs = $inputs; Takes = $takeSummary }
}
