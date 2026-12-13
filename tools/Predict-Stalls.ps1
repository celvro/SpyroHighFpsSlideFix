<#
.SYNOPSIS
Predicts, from the cooked assets alone, which characters stall when they start moving from rest at
high FPS, and from which framerate.

.DESCRIPTION
The cause (docs/findings/npc-stalls.md): in Walking, NavWalking, Flying and Swimming UE 4.19 resets
Velocity to displacement / dt after each move. Levels stream onto the 300,000 grid, where a float32
position moves in steps of 1/32. A character starting from rest moves min(a*dt, speed)*dt on its first
frame (lib/movement.lua, calcRequestedWalkingVelocity from rest); when that is under half a step on
every axis it rounds to nothing, its velocity is reset to 0, and the next frame starts from rest again.

For every character Blueprint this reads the movement component's defaults through the parent chain
(MaxAcceleration, MaxWalkSpeed/FlySpeed/SwimSpeed, BrakingDecelerationWalking, DefaultLandMovementMode,
bRequestedMoveUseAcceleration, spline and car movement) and its FalconEnemyStateComponent movement
modes. For every level it reads which classes the level's maps reference and where the placed ones
stand (their root component's RelativeLocation, relative to the level's LevelTransform). With the
position step there, it gives two caps per class:

  onset  the lowest framerate at which some heading's first step from rest rounds to zero
         (the heading whose two axis components sit at the same fraction of their step):
         fps > min( sqrt(a / T), speed / T ),  T = sqrt(sx^2 + sy^2) / 2
  all    every heading rounds to zero:  T = min(sx, sy) / 2
         With sx = sy = 1/32 these are sqrt(45 a) and sqrt(64 a), the table in npc-stalls.md.

The X origin of a level differs between loads (0 or +-300000; LS204 has streamed at y +300000 and
-300000), so the step is the worst case over origins of +-300000 on both axes at the actor's local
position. A class referenced by a level but not placed in it (spawned) gets that worst case at the
level origin, 1/32. Measured symptoms between onset and all range from a slow start to standing still.

Output, in build\predict-stalls\: stalls.csv (every character class), stalls.txt (the ranked table and
the validation against measured cases). Dumps are cached in build\predict-stalls\dumps; -Refresh
redoes them.

.EXAMPLE
.\tools\Predict-Stalls.ps1
.\tools\Predict-Stalls.ps1 -Top 40 -MaxCap 400
#>
param(
    [int]$Top = 30,          # rows of the ranked table printed to the console
    [double]$MaxCap = 360,   # rank only classes whose onset cap is below this (uncapped is ~320 here)
    [switch]$Refresh,        # redo the AssetDump dumps
    [int]$Threads = 8,
    [string]$AssetDump       # path to AssetDump.exe (default: build\AssetDump, else the main checkout's)
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"

$Paks = Join-Path $GameDir 'Falcon\Content\Paks'
$OutDir = Join-Path $BuildDir 'predict-stalls'
$DumpDir = Join-Path $OutDir 'dumps'
$NpcWalk = Join-Path $RepoRoot 'ue4ss\Mods\HighFpsSlidingAndJumpFix\Scripts\fixes\npcwalk.lua'
$Routes = Join-Path $RepoRoot 'ue4ss\DevMods\SpyroFpsProbe\routes.txt'

if (-not $AssetDump) {
    $AssetDump = Join-Path $BuildDir 'AssetDump\AssetDump.exe'
    if (-not (Test-Path $AssetDump)) {
        # A worktree has no build\ of its own: use the main checkout's build if there is one.
        $common = (& git -C $RepoRoot rev-parse --git-common-dir 2>$null)
        if ($common) {
            if (-not [IO.Path]::IsPathRooted($common)) { $common = Join-Path $RepoRoot $common }
            $main = Join-Path (Split-Path -Parent ([IO.Path]::GetFullPath($common))) 'build\AssetDump\AssetDump.exe'
            if (Test-Path $main) { $AssetDump = $main }
        }
    }
}
if (-not (Test-Path $AssetDump)) {
    Write-Host "Building AssetDump..."
    & dotnet build (Join-Path $RepoRoot 'tools\AssetDump') -c Release -o (Join-Path $BuildDir 'AssetDump') | Out-Null
    $AssetDump = Join-Path $BuildDir 'AssetDump\AssetDump.exe'
}
New-Item -ItemType Directory -Force $DumpDir | Out-Null

# ---------------------------------------------------------------------------------------------------
# Known results (docs/findings/*.md). Measured: 'stall' / 'no stall' / 'not the bug', with where.
$Measured = @{
    'CNS2140_SergeantTub_C'           = 'stall 220-300 FPS, mostly a blocked edge (npc-stalls.md, Zephyr)'
    'BP_CES1015_Ram_C'                = 'stall: slow start at ~250 FPS (npc-stalls.md, Stone Hill)'
    'BP_CBS2002_Gulp_C'               = 'stall at ~400 FPS (npc-stalls.md, Gulp''s Overlook)'
    'BP_CES2019_WaterWorker_B_C'      = 'stall 266-340 FPS (npc-stalls.md, spawn test)'
    'BP_CES3016_RhynocSpearmen_C'     = 'stall 342 FPS (npc-stalls.md, spawn test; moved in another run)'
    'BP_Cowlek_C'                     = 'no stall at ~212 FPS (npc-stalls.md, Zephyr)'
    'BP_CES3056_GiantCrab_C'          = 'not the bug (same at 30 FPS; spawn test)'
    'BP_CES3056_GiantCrab_Blue_C'     = 'not the bug (same at 30 FPS; spawn test)'
    'BP_CES3056_GiantCrab_Scorch_C'   = 'not the bug (same at 30 FPS; spawn test)'
    'BP_Sheila_SP3NPC_Buzz_C'         = 'stall 400-530 FPS (sheila-buzz-walk.md)'
    'BP_LavaLizard_C'                 = 'blocked at steps, custom mode (skelos-badlands.md)'
}
# Classes other fix modules own (npcwalk.lua's list is read from the file).
$OtherFixes = @{
    'BP_Sheila_SP3NPC_Buzz_C' = 'sheila.lua'
    'BP_CBS3002_Buzz2_C'      = 'buzz.lua'
    'BP_CBS3002_Buzz2_LS326_C' = 'buzz.lua'
    'BP_LavaLizard_C'         = 'lizard.lua'
}
# fixes/npcwalk.lua covers every walking NPC (Walking/NavWalking land mode, requested moves with
# acceleration) except the classes it leaves to another module, above the framerate where its first frame
# from rest moves under RISK_STEPS position steps: fps > sqrt(a / (RISK_STEPS * step)). Both read from the file.
$NpcWalkRiskSteps = 0
$NpcWalkOwned = @{}
if (Test-Path $NpcWalk) {
    $text = [IO.File]::ReadAllText($NpcWalk)
    $m = [regex]::Match($text, '(?m)^local RISK_STEPS\s*=\s*([\d.]+)')
    if ($m.Success) { $NpcWalkRiskSteps = [double]$m.Groups[1].Value }
    $block = [regex]::Match($text, '(?s)fix\.OWNED_ELSEWHERE\s*=\s*\{(.*?)\r?\n\}').Groups[1].Value
    foreach ($m in [regex]::Matches($block, '(?m)^\s*(\w+_C)\s*=\s*"([^"]+)"')) { $NpcWalkOwned[$m.Groups[1].Value] = $m.Groups[2].Value }
}

# ---------------------------------------------------------------------------------------------------
# Game paths: /<Plugin>/<path under Content>/<Asset> -> file. chunk0 holds Falcon/Plugins/..., chunk1/2 Plugins/...
$PluginRoots = @("$Paks\chunk0\Falcon\Plugins", "$Paks\chunk1\Plugins", "$Paks\chunk2\Plugins")
# Plugins are nested in category folders (Characters\Enemy\CES1015_Ram, Levels\LS213_Zephyr): a plugin is
# a folder with a Content folder, found up to three levels down.
$PluginDirs = @{}   # plugin name -> list of folders (one per chunk)
foreach ($root in $PluginRoots) {
    if (-not (Test-Path $root)) { continue }
    foreach ($depth in 0..2) {
        $pattern = Join-Path $root ((@('*') * ($depth + 1)) -join '\')
        foreach ($d in Get-Item $pattern -ErrorAction SilentlyContinue | Where-Object PSIsContainer) {
            if ($d.Name -ne 'Content' -and (Test-Path (Join-Path $d.FullName 'Content'))) {
                if (-not $PluginDirs[$d.Name]) { $PluginDirs[$d.Name] = @() }
                $PluginDirs[$d.Name] += $d.FullName
            }
        }
    }
}
function Resolve-GamePath([string]$path) {
    if ($path -notmatch '^/([^/]+)/(.+)$') { return $null }
    $plugin, $rest = $Matches[1], ($Matches[2] -replace '/', '\')
    foreach ($dir in @($PluginDirs[$plugin])) {
        if (-not $dir) { continue }
        $f = Join-Path $dir "Content\$rest.uasset"
        if (Test-Path -LiteralPath $f) { return $f }
    }
    return $null
}
function Get-DumpPath([string]$file) {
    $rel = $file.Substring($Paks.Length).TrimStart('\') -replace '[\\/:]', '_'
    Join-Path $DumpDir "$rel.txt"
}

# Dumps files in parallel (AssetDump takes ~0.15 s a file).
function Invoke-Dumps([string[]]$files) {
    $todo = @($files | Where-Object { $Refresh -or -not (Test-Path -LiteralPath (Get-DumpPath $_)) } | Select-Object -Unique)
    if ($todo.Count -eq 0) { return }
    if ($todo.Count -gt 1) { Write-Host ("Dumping {0} assets..." -f $todo.Count) }
    $pool = [runspacefactory]::CreateRunspacePool(1, $Threads); $pool.Open()
    $jobs = foreach ($f in $todo) {
        $ps = [powershell]::Create().AddScript({
            param($exe, $in, $out)
            $text = & $exe $in 2>&1 | Out-String
            [IO.File]::WriteAllText($out, $text)
        }).AddArgument($AssetDump).AddArgument($f).AddArgument((Get-DumpPath $f))
        $ps.RunspacePool = $pool
        [pscustomobject]@{ PS = $ps; Handle = $ps.BeginInvoke() }
    }
    foreach ($j in $jobs) { $j.PS.EndInvoke($j.Handle) | Out-Null; $j.PS.Dispose() }
    $pool.Close()
}
function Read-Dump([string]$file) { [IO.File]::ReadAllLines((Get-DumpPath $file)) }

# Parses an AssetDump listing into imports, exports and per-export top-level properties.
function Parse-Dump([string[]]$lines) {
    $imports = New-Object System.Collections.Generic.List[object]
    $exports = New-Object System.Collections.Generic.List[object]
    $props = @{}   # export index -> list of lines (indent kept)
    $section = $null; $cur = $null
    foreach ($l in $lines) {
        if ($l.StartsWith('## Imports')) { $section = 'i'; continue }
        if ($l.StartsWith('## Exports')) { $section = 'e'; continue }
        if ($l -match '^## Export #(\d+) ') { $section = 'p'; $cur = New-Object System.Collections.Generic.List[string]; $props[[int]$Matches[1]] = $cur; continue }
        if ($section -eq 'i' -and $l -match '^  #-(\d+) (\S+) (\S+) \(outer (.*)\)$') {
            $imports.Add([pscustomobject]@{ Class = $Matches[2]; Name = $Matches[3]; Outer = $Matches[4] })
        } elseif ($section -eq 'e' -and $l -match '^  #(\d+) (\S+) (\S+) \(outer (.*?), super (.*?), \d+ bytes\)$') {
            $exports.Add([pscustomobject]@{ Index = [int]$Matches[1]; Class = $Matches[2]; Name = $Matches[3]; Outer = $Matches[4]; Super = $Matches[5] })
        } elseif ($section -eq 'p' -and $null -ne $cur) { $cur.Add($l) }
    }
    [pscustomobject]@{ Imports = $imports; Exports = $exports; Props = $props }
}
function Get-TopProps($lines) {
    $h = @{}
    foreach ($l in $lines) { if ($l -match '^  (\w+)(?: \(\w+\))? = (.*)$') { $h[$Matches[1]] = $Matches[2] } }
    $h
}

# ---------------------------------------------------------------------------------------------------
# Classes: every Blueprint in the Characters/CharacterCommon plugins that names the movement component,
# plus whatever the levels reference (resolved lazily through the parent chain below).
Write-Host "Listing character Blueprints..."
$latin1 = [Text.Encoding]::GetEncoding(28591)
$charFiles = foreach ($root in $PluginRoots) {
    foreach ($plugin in 'Characters', 'CharacterCommon') {
        $dir = Join-Path $root $plugin
        if (-not (Test-Path $dir)) { continue }
        Get-ChildItem $dir -Recurse -Filter *.uasset -File | Where-Object { $_.DirectoryName -match '\\Blueprints?(\\|$)' } |
            Where-Object { $latin1.GetString([IO.File]::ReadAllBytes($_.FullName)).Contains('CharacterMovementComponent') } |
            ForEach-Object FullName
    }
}

# Levels: every map of LS### except the ones that never hold characters.
$mapFiles = foreach ($root in $PluginRoots) {
    $dir = Join-Path $root 'Levels'
    if (-not (Test-Path $dir)) { continue }
    Get-ChildItem $dir -Recurse -Filter *.umap -File |
        Where-Object { $_.FullName -match '\\Levels\\LS\d{3}' -and $_.BaseName -notmatch '_(Lighting|Music|SFX|Voice|Fx)$' } |
        ForEach-Object FullName
}
Invoke-Dumps (@($charFiles) + @($mapFiles))

# Position step (float32 spacing) at magnitude v.
function Get-Spacing([double]$v) {
    $v = [math]::Abs($v)
    if ($v -lt 1) { return [math]::Pow(2, -24) }
    $e = [math]::Floor([math]::Log($v, 2))
    if ([math]::Pow(2, $e + 1) -le $v) { $e++ } elseif ([math]::Pow(2, $e) -gt $v) { $e-- }
    [math]::Pow(2, $e - 23)
}
# Worst case over the level's possible origins (+-300000 on the axis).
function Get-AxisStep([double]$local) { [math]::Max((Get-Spacing (300000 + $local)), (Get-Spacing (300000 - $local))) }

Write-Host "Reading levels..."
$classLevels = @{}     # class -> level -> @{ Placed = n; Steps = list of (sx, sy) }
$classPaths = @{}      # class -> game path (from the levels' imports)
foreach ($map in $mapFiles) {
    if ($map -notmatch '\\(LS\d{3})[^\\]*\\Content\\') { continue }
    $level = $Matches[1]
    $d = Parse-Dump (Read-Dump $map)
    $bgc = @{}
    foreach ($im in $d.Imports) {
        if ($im.Class -eq 'BlueprintGeneratedClass' -and $im.Name.EndsWith('_C')) { $bgc[$im.Name] = $true; $classPaths[$im.Name] = $im.Outer }
    }
    foreach ($e in $d.Exports) { if ($e.Class -eq 'BlueprintGeneratedClass' -and $e.Name.EndsWith('_C')) { $bgc[$e.Name] = $true } }
    foreach ($c in $bgc.Keys) {
        if (-not $classLevels[$c]) { $classLevels[$c] = @{} }
        if (-not $classLevels[$c][$level]) { $classLevels[$c][$level] = @{ Placed = 0; Steps = New-Object System.Collections.Generic.List[object] } }
    }
    # Placed actors: their root component's RelativeLocation (a Character's is CollisionCylinder).
    $byOuter = @{}
    foreach ($e in $d.Exports) { if (-not $byOuter[$e.Outer]) { $byOuter[$e.Outer] = @() }; $byOuter[$e.Outer] += $e }
    foreach ($e in $d.Exports) {
        if ($e.Outer -ne 'PersistentLevel' -or -not $bgc[$e.Class]) { continue }
        $root = @($byOuter[$e.Name]) | Where-Object { $_ -and $_.Name -eq 'CollisionCylinder' } | Select-Object -First 1
        $x = 0.0; $y = 0.0
        if ($root -and $d.Props[$root.Index]) {
            foreach ($l in $d.Props[$root.Index]) {
                if ($l -match '^  RelativeLocation \(Vector\) = \(([-\d.eE+]+), ([-\d.eE+]+), ') { $x = [double]$Matches[1]; $y = [double]$Matches[2] }
            }
        } elseif (-not $root) { continue }   # not a Character
        $entry = $classLevels[$e.Class][$level]
        $entry.Placed++
        $entry.Steps.Add(@((Get-AxisStep $x), (Get-AxisStep $y)))
    }
}

# ---------------------------------------------------------------------------------------------------
# Class data through the parent chain.
$classInfo = @{}   # class -> merged record, or $null for non-characters
$fileByClass = @{}
foreach ($f in $charFiles) { $fileByClass[[IO.Path]::GetFileNameWithoutExtension($f) + '_C'] = $f }

function Get-ClassRecord([string]$class, [string]$gamePath, [int]$depth = 0) {
    if ($classInfo.ContainsKey($class)) { return $classInfo[$class] }
    if ($depth -gt 20) { return $null }
    $file = $fileByClass[$class]
    if (-not $file -and $gamePath) { $file = Resolve-GamePath $gamePath }
    if (-not $file) { $classInfo[$class] = $null; return $null }
    Invoke-Dumps @($file)
    $d = Parse-Dump (Read-Dump $file)
    $self = $d.Exports | Where-Object { $_.Class -match 'BlueprintGeneratedClass$' -and $_.Name -eq $class } | Select-Object -First 1
    if (-not $self) { $classInfo[$class] = $null; return $null }
    $super = $self.Super
    $parentImport = $d.Imports | Where-Object { $_.Name -eq $super -and $_.Class -match 'BlueprintGeneratedClass$' } | Select-Object -First 1
    if ($parentImport) {
        $parent = Get-ClassRecord $super $parentImport.Outer ($depth + 1)
        if (-not $parent) { $classInfo[$class] = $null; return $null }
        $rec = @{ Cmc = $parent.Cmc.Clone(); Modes = @{} + $parent.Modes; Native = $parent.Native; Parent = $super }
    } else {
        # Native parent: only characters are of interest.
        if ($super -notmatch 'Character$') { $classInfo[$class] = $null; return $null }
        $rec = @{ Cmc = @{}; Modes = @{}; Native = $super; Parent = $super }
    }
    foreach ($e in $d.Exports) {
        if ($e.Class -match 'CharacterMovementComponent$' -and $e.Outer -eq "Default__$class" -and $d.Props[$e.Index]) {
            $p = Get-TopProps $d.Props[$e.Index]
            foreach ($k in $p.Keys) { $rec.Cmc[$k] = $p[$k] }
        }
        if ($e.Class -eq 'FalconEnemyStateComponent' -and $d.Props[$e.Index]) {
            foreach ($l in $d.Props[$e.Index]) {
                if ($l -match '^    MovementMode = EFalconMovementMode::(\w+)') { $rec.Modes[$Matches[1]] = $true }
            }
        }
    }
    $rec.Path = $file.Substring($Paks.Length).TrimStart('\')
    $classInfo[$class] = $rec
    $rec
}

Write-Host "Resolving classes..."
foreach ($c in @($fileByClass.Keys)) { [void](Get-ClassRecord $c $null) }
foreach ($c in @($classLevels.Keys)) { if ($classPaths[$c]) { [void](Get-ClassRecord $c $classPaths[$c]) } }

# ---------------------------------------------------------------------------------------------------
$MovingModes = 'SeekPlayer', 'FleeFromPlayer', 'Wander', 'TraverseWaypointsOnce', 'TraverseWaypointsLooped',
    'ReverseTraverseWaypoints', 'ReverseTraverseWaypointsLooped', 'ReturnToOrigin', 'ReturnToOriginWithoutFacing'
function Num($h, [string]$k, [double]$default) { if ($h.ContainsKey($k)) { [double]($h[$k] -replace '[^\d.eE+-]', '') } else { $default } }
function Get-Cap([double]$a, [double]$speed, [double]$t) {
    if ($a -le 0 -or $speed -le 0) { return [double]::NaN }
    [math]::Min([math]::Sqrt($a / $t), $speed / $t)
}

# Playable characters (Spyro, Bentley, Sheila, Sgt. Byrd, Agent 9...) walk from input, and fixes/walking.lua
# acts on whichever pawn is possessed. Their abilities can set MaxAcceleration at run time (Spyro's CDO says
# 2048, he walks at 1000), so their caps here are only the defaults.
function Test-Playable([string]$class) {
    for ($i = 0; $i -lt 20 -and $class; $i++) {
        if ($class -eq 'BP_Base_Playable_C') { return $true }
        $r = $classInfo[$class]
        if (-not $r -or $r.Parent -eq $class) { return $false }
        $class = $r.Parent
    }
    $false
}

$rows = foreach ($c in $classInfo.Keys) {
    $r = $classInfo[$c]
    if (-not $r) { continue }
    $playable = Test-Playable $c
    $cmc = $r.Cmc
    $accel = Num $cmc 'MaxAcceleration' 2048
    $land = if ($cmc.ContainsKey('DefaultLandMovementMode')) { $cmc['DefaultLandMovementMode'] -replace '^(EMovementMode::)?MOVE_', '' } else { '(Walking)' }
    $speed = switch -Wildcard ($land) { 'Flying' { Num $cmc 'MaxFlySpeed' 600 } 'Swimming' { Num $cmc 'MaxSwimSpeed' 300 } default { Num $cmc 'MaxWalkSpeed' 600 } }
    $reqAccel = -not ($cmc['bRequestedMoveUseAcceleration'] -eq 'False')
    $spline = $cmc['bEnableSplineMovement'] -eq 'True'
    $car = $cmc['bEnableCarMovement'] -eq 'True'
    $modes = @($r.Modes.Keys | Sort-Object)
    $moving = @($modes | Where-Object { $MovingModes -contains $_ })
    $lv = $classLevels[$c]
    $levels = if ($lv) { @($lv.Keys | Sort-Object) } else { @() }
    $placed = 0; $sx = 1 / 32; $sy = 1 / 32; $have = $false
    if ($lv) {
        foreach ($k in $lv.Keys) {
            $placed += $lv[$k].Placed
            foreach ($s in $lv[$k].Steps) {
                # Worst (coarsest) placement decides the cap: the lowest framerate at which it stalls.
                if (-not $have -or [math]::Max($s[0], $s[1]) -gt [math]::Max($sx, $sy)) { $sx = $s[0]; $sy = $s[1]; $have = $true }
            }
        }
    }
    $onset = Get-Cap $accel $speed ([math]::Sqrt($sx * $sx + $sy * $sy) / 2)
    $all = Get-Cap $accel $speed ([math]::Min($sx, $sy) / 2)
    $exempt = if (-not $reqAccel) { 'velocity set directly' } elseif ($accel -le 0) { 'no acceleration' } else { '' }
    # npcwalk.lua acts on the live movement mode, so a class whose land mode is None or Falling (Moneybags,
    # the TNT dinos) is covered whenever it walks.
    $walker = $land -notin 'Flying', 'Swimming'
    $npcwalkFrom = if ($NpcWalkRiskSteps -gt 0 -and $walker -and $reqAccel -and $accel -gt 0 -and -not $NpcWalkOwned[$c]) {
        [math]::Round([math]::Sqrt($accel / ($NpcWalkRiskSteps * [math]::Max($sx, $sy))))
    } else { $null }
    # Flying and Swimming round the same way (UE 4.19 PhysFlying/PhysSwimming reset Velocity too) but
    # npcwalk.lua's model is walking-only: "not covered (flying)".
    $covered = if ($OtherFixes[$c]) { $OtherFixes[$c] } elseif ($playable) { 'walking.lua' } elseif ($null -ne $npcwalkFrom) { "npcwalk>$npcwalkFrom" } elseif ($land -in 'Flying', 'Swimming') { "no ($($land.ToLower()))" } else { '' }
    [pscustomobject]@{
        Playable = $playable
        Class = $c; Accel = $accel; Speed = $speed; Land = $land
        Onset = if ([double]::IsNaN($onset)) { $null } else { [math]::Round($onset) }
        All = if ([double]::IsNaN($all)) { $null } else { [math]::Round($all) }
        Step = "1/{0}" -f [math]::Round(1 / [math]::Max($sx, $sy))
        Moving = ($moving -join ' '); Modes = ($modes -join ' ')
        Spline = $spline; Car = $car; Exempt = $exempt
        Levels = ($levels -join ' '); Placed = $placed
        Covered = $covered; Measured = $Measured[$c]; Parent = $r.Parent; Path = $r.Path
    }
}
$rows = @($rows | Sort-Object { if ($_.Onset) { $_.Onset } else { 1e9 } }, Class)
$rows | Export-Csv (Join-Path $OutDir 'stalls.csv') -NoTypeInformation -Encoding UTF8

# Ranked: in a level, a moving state, not exempt, onset below MaxCap. A base class that levels only
# reference (casts in level scripts) and that other characters derive from is left out.
$parents = @{}
foreach ($r in $classInfo.Values) { if ($r) { $parents[$r.Parent] = $true } }
$ranked = @($rows | Where-Object {
    $_.Levels -and $_.Moving -and -not $_.Exempt -and $_.Onset -and $_.Onset -lt $MaxCap -and ($_.Placed -gt 0 -or -not $parents[$_.Class])
})
$fmt = '{0,-40} {1,5} {2,5} {3,-10} {4,5} {5,5} {6,-11} {7,-11} {8,6}  {9}'
$out = New-Object System.Collections.Generic.List[string]
$out.Add("Predicted stalls from rest (tools\Predict-Stalls.ps1, $(Get-Date -Format 'yyyy-MM-dd HH:mm'))")
$out.Add("onset: some heading's first step from rest rounds to zero above this FPS; all: every heading. Worst placement, origin +-300000 on both axes.")
$out.Add("$($rows.Count) character classes, $($ranked.Count) ranked (in a level, a moving state, onset < $MaxCap FPS).")
$out.Add('')
$out.Add(($fmt -f 'class', 'accel', 'speed', 'land', 'onset', 'all', 'covered', 'measured', 'placed', 'levels (moving states)'))
foreach ($r in $ranked) {
    $m = if ($r.Measured -match '^(no stall|not the bug|blocked|stall)') { $Matches[1] } else { '' }
    $extra = @(); if ($r.Spline) { $extra += 'spline' }; if ($r.Car) { $extra += 'car' }
    $tail = if ($extra) { ' [' + ($extra -join ',') + ']' } else { '' }
    $where = "{0} ({1}){2}" -f $r.Levels, $r.Moving, $tail
    $out.Add(($fmt -f $r.Class, $r.Accel, $r.Speed, $r.Land, $r.Onset, $r.All, $r.Covered, $m, $r.Placed, $where))
}
$out.Add('')
$out.Add('Playable characters (walking.lua fixes the possessed pawn; their abilities may change MaxAcceleration at run time):')
foreach ($r in $rows | Where-Object { $_.Playable -and $_.Onset -and $_.Onset -lt $MaxCap }) {
    $out.Add(("  {0,-40} accel {1,5} speed {2,4} onset {3,4} all {4,4}  {5}" -f $r.Class, $r.Accel, $r.Speed, $r.Onset, $r.All, $r.Levels))
}
$out.Add('')
$out.Add('Validation against measured cases:')
foreach ($c in $Measured.Keys | Sort-Object) {
    $r = $rows | Where-Object Class -eq $c | Select-Object -First 1
    if (-not $r) { $out.Add("  $c : not found in the assets"); continue }
    $out.Add(("  {0,-34} accel {1,5} speed {2,4} onset {3,4} all {4,4} step {5} | {6}" -f $c, $r.Accel, $r.Speed, $r.Onset, $r.All, $r.Step, $Measured[$c]))
}
$txt = Join-Path $OutDir 'stalls.txt'
[IO.File]::WriteAllLines($txt, $out)
$out | Select-Object -First ([math]::Min($Top + 5, $ranked.Count + 5)) | Write-Host
Write-Host ''
$out | Select-Object -Skip ($out.IndexOf('Validation against measured cases:')) | Write-Host
Write-Host "`nWrote $txt and stalls.csv"
