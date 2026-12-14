<#
.SYNOPSIS
    Offline part of the multiplayer spike (not a game test; docs/findings/multiplayer-spike.md): how bosses and
    minigames find the player, and what starts each boss fight.

.DESCRIPTION
    1. Census. Every cooked asset whose name table imports GameplayStatics' GetPlayerCharacter, GetPlayerPawn,
       GetPlayerController or GetPlayerCameraManager (a byte search over the .uasset headers of the unpacked
       chunks), disassembled with AssetDump --code: each call, and whether its player index is the constant 0.
       Counted for all of them, for the boss Blueprints (Plugins/Characters/Boss) and boss level maps, and for
       the minigame Blueprints the defeat matrix names (build\coverage\defeats.json, column "evidence").
    2. Native targeting. Bosses and enemies run the game's native state machine (FalconEnemyComponent with one
       FalconEnemyStateComponent per state). Each state's triggers are data: a bit mask of trigger types
       (EFalconTriggerType, bit order as the names appear in the exe) and a target per kind (DistanceTarget,
       CollisionVolumeTarget, SightTarget: EFalconTargetType Player / Target / Myself / Origin / Waypoint).
       "Player" has no index. For each boss: the initial state, the triggers that leave it (the fight's start
       condition) and how many trigger conditions in all its states read "the player".

    Writes build\mpspike\scan.txt (and prints it). About 3-5 minutes, most of it the byte search.
#>
param([string] $OutDir, [switch] $SkipCensus)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
. "$PSScriptRoot\..\..\TickScan.ps1"   # Get-AssetDumpExe
if (-not $OutDir) { $OutDir = Join-Path $BuildDir 'mpspike' }
New-Item -ItemType Directory -Force $OutDir | Out-Null
$exe = Get-AssetDumpExe
$paks = Join-Path $GameDir 'Falcon\Content\Paks'
$roots = 'chunk0', 'chunk1', 'chunk2' | ForEach-Object { Join-Path $paks $_ } | Where-Object { Test-Path $_ }
$lines = [Collections.Generic.List[string]]::new()
function Out-Line([string] $s) { $lines.Add($s); Write-Host $s }

Add-Type -TypeDefinition @'
using System; using System.IO; using System.Text; using System.Collections.Generic; using System.Threading.Tasks;
public static class NameTableSearch {
    public static string[] Find(string[] roots, string[] needles) {
        var files = new List<string>();
        foreach (var r in roots) { files.AddRange(Directory.GetFiles(r, "*.uasset", SearchOption.AllDirectories)); files.AddRange(Directory.GetFiles(r, "*.umap", SearchOption.AllDirectories)); }
        var hits = new System.Collections.Concurrent.ConcurrentBag<string>();
        var pats = new List<byte[]>(); foreach (var n in needles) pats.Add(Encoding.ASCII.GetBytes(n));
        Parallel.ForEach(files, f => {
            byte[] b; try { b = File.ReadAllBytes(f); } catch { return; }
            foreach (var p in pats) { if (IndexOf(b, p) >= 0) { hits.Add(f); return; } }
        });
        var a = hits.ToArray(); Array.Sort(a, StringComparer.Ordinal); return a;
    }
    static int IndexOf(byte[] h, byte[] n) {
        for (int i = 0; i <= h.Length - n.Length; i++) {
            if (h[i] != n[0]) continue;
            int j = 1; while (j < n.Length && h[i + j] == n[j]) j++;
            if (j == n.Length) return i;
        }
        return -1;
    }
}
'@

$getters = 'GetPlayerCharacter', 'GetPlayerPawn', 'GetPlayerController', 'GetPlayerCameraManager'
$callRe = [regex]'GameplayStatics\.(GetPlayerCharacter|GetPlayerPawn|GetPlayerController|GetPlayerCameraManager)\((?:[^,()]|\([^()]*\))+,\s*([^)]*)\)'

function Get-Calls([string] $file) {
    $text = & $exe $file --code --no-props 2>&1 | Out-String
    $calls = foreach ($m in $callRe.Matches($text)) { [pscustomobject]@{ Fn = $m.Groups[1].Value; Index = $m.Groups[2].Value.Trim() } }
    [pscustomobject]@{ File = $file; Calls = @($calls) }
}

# --- 1. census
$minigameClasses = @()
$defeats = Join-Path $BuildDir 'coverage\defeats.json'
if (-not (Test-Path $defeats)) {   # a worktree: the main checkout's build\ has it (tools\Get-DefeatMatrix.ps1)
    $common = (& git -C $RepoRoot rev-parse --path-format=absolute --git-common-dir 2>$null)
    if ($common) { $defeats = Join-Path (Split-Path -Parent $common) 'build\coverage\defeats.json' }
}
if (Test-Path $defeats) {
    $minigameClasses = @((Get-Content $defeats -Raw | ConvertFrom-Json).rows | Where-Object kind -eq 'minigame' |
        ForEach-Object { $_.evidence } | Where-Object { $_ } | ForEach-Object { $_ -split '[,; ]+' } | Where-Object { $_ } |
        ForEach-Object { $_ -replace '_C$', '' } | Sort-Object -Unique)
}
if (-not $SkipCensus) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $files = [NameTableSearch]::Find([string[]]$roots, [string[]]$getters)
    Out-Line ("census: {0} assets import a GetPlayer* function ({1:N0} s byte search)" -f $files.Count, $sw.Elapsed.TotalSeconds)
    $results = foreach ($f in $files) { Get-Calls $f }
    $bossRe = '\\Characters\\Boss\\|\\Levels\\LS(106|112|118|124|130|134|208|219|227|308|317|326|335)_[^\\]+\\Content\\Maps\\'
    $sets = [ordered]@{
        'all assets'        = { $true }
        'boss assets'       = { param($r) $r.File -match $bossRe }
        'minigame assets'   = { param($r) $n = [IO.Path]::GetFileNameWithoutExtension($r.File); $minigameClasses -contains $n }
    }
    Out-Line ''
    Out-Line '| set | assets calling GetPlayer* | calls | index constant 0 | other index |'
    Out-Line '|---|---|---|---|---|'
    foreach ($name in $sets.Keys) {
        $sel = @($results | Where-Object { & $sets[$name] $_ } | Where-Object { $_.Calls.Count })
        $calls = @($sel | ForEach-Object { $_.Calls })
        $zero = @($calls | Where-Object Index -eq '0').Count
        Out-Line ('| {0} | {1} | {2} | {3} | {4} |' -f $name, $sel.Count, $calls.Count, $zero, ($calls.Count - $zero))
    }
    $other = @($results | ForEach-Object { $r = $_; $r.Calls | Where-Object Index -ne '0' | ForEach-Object { '{0} {1}({2})' -f [IO.Path]::GetFileName($r.File), $_.Fn, $_.Index } })
    Out-Line ''
    Out-Line "calls with an index other than the constant 0: $($other.Count)"
    $other | Select-Object -First 40 | ForEach-Object { Out-Line "  $_" }
    $byFn = $results | ForEach-Object { $_.Calls } | Group-Object Fn | ForEach-Object { "$($_.Name) $($_.Count)" }
    Out-Line "by function: $($byFn -join ', ')"
    # Minigame classes the defeat matrix names, and whether each calls GetPlayer* at all.
    if ($minigameClasses.Count) {
        $withCalls = @($results | Where-Object { $minigameClasses -contains [IO.Path]::GetFileNameWithoutExtension($_.File) -and $_.Calls.Count } |
            ForEach-Object { '{0} ({1})' -f [IO.Path]::GetFileNameWithoutExtension($_.File), $_.Calls.Count })
        Out-Line ''
        Out-Line ("minigame classes named by the defeat matrix: {0}; calling GetPlayer*(0): {1}" -f $minigameClasses.Count, $withCalls.Count)
        Out-Line "  $($withCalls -join ', ')"
    }
}

# --- 2. boss state machines
$triggerNames = 'Timer', 'DistanceLessThan', 'DistanceGreaterThan', 'MontageDone', 'MoveDone', 'CausedDamage', 'ReceivedDamage',
    'AnyInWatchListDestroyed', 'AllInWatchListDestroyed', 'WatchCountLessThan', 'WatchCountGreaterThan', 'CollisionVolume',
    'CollisionVolumeExit', 'TargetVisible', 'TargetNotVisible', 'HitPointsEqual', 'OnScreenFoV', 'OffScreenFoV', 'SignalReceived',
    'ReachedSplinePoint', 'LaunchToTheHeavensDone', 'Dist2DLessThan', 'Dist2DGreaterThan', 'PlayerHurt', 'OnGround',
    'IsSkateboarding', 'IsNotSkateboarding', 'BlueprintFunction', 'CurrentStateIsNot'
$targetField = @{ DistanceLessThan = 'DistanceTarget'; DistanceGreaterThan = 'DistanceTarget'; Dist2DLessThan = 'DistanceTarget'
    Dist2DGreaterThan = 'DistanceTarget'; CollisionVolume = 'CollisionVolumeTarget'; CollisionVolumeExit = 'CollisionVolumeTarget'
    TargetVisible = 'SightTarget'; TargetNotVisible = 'SightTarget'; OnScreenFoV = 'SightTarget'; OffScreenFoV = 'SightTarget' }

function Read-StateMachine([string] $file) {
    $text = & $exe $file 2>&1
    $states = [ordered]@{}; $initial = $null; $cur = $null; $trig = $null
    foreach ($l in $text) {
        if ($l -match '^## Export #\d+ (\S+) \((\w+)\)') {
            $cur = $null; $trig = $null
            if ($Matches[2] -eq 'FalconEnemyStateComponent') { $cur = @{ Name = $Matches[1]; Triggers = [Collections.Generic.List[object]]::new() } }
            elseif ($Matches[2] -eq 'FalconEnemyComponent') { $cur = @{ Name = '(global)'; Triggers = [Collections.Generic.List[object]]::new(); Global = $true } ; $states['(global)'] = $cur }
            continue
        }
        if (-not $cur) { continue }
        if ($l -match '^\s+InitalStateName = (\S+)') { $initial = $Matches[1]; continue }
        if ($l -match '^\s{4}StateName = (\S+)') { $cur.Name = $Matches[1]; $states[$Matches[1]] = $cur; continue }
        if ($l -match '^\s+\[\d+\]:\s*$' -and $l.Length - $l.TrimStart().Length -le 6) { $trig = @{}; $cur.Triggers.Add($trig); continue }
        if ($trig -and $l -match '^\s+(NextStateName|TriggerType|Distance|DistanceTarget|CollisionVolume|CollisionVolumeTarget|SightTarget|Time|TriggerSignals \(GameplayTagContainer\)) = (.*)$') {
            $trig[($Matches[1] -replace ' .*$', '')] = $Matches[2].Trim(); continue
        }
        if ($trig -and $l -match '^\s+\[0\] = (\S+)$' -and -not $trig.Bp) { $trig.Bp = $Matches[1] }
    }
    [pscustomobject]@{ Initial = $initial; States = $states }
}
function Describe-Trigger($t) {
    $mask = [int64]$t.TriggerType
    $parts = for ($b = 0; $b -lt $triggerNames.Count; $b++) {
        if (-not ($mask -band ([int64]1 -shl $b))) { continue }
        $n = $triggerNames[$b]
        $f = $targetField[$n]
        switch ($n) {
            'Timer' { "Timer $($t.Time)s" }
            { $f } { $tgt = ($t[$f] -replace '^EFalconTargetType::', ''); if ($n -like 'CollisionVolume*') { "$n($tgt, $($t.CollisionVolume))" } else { "$n($tgt$(if ($n -like '*Dist*') { ", $($t.Distance)" }))" } }
            'BlueprintFunction' { "BlueprintFunction($($t.Bp))" }
            'SignalReceived' { "SignalReceived($($t.TriggerSignals))" }
            default { $n }
        }
    }
    "$($parts -join ' + ') -> $($t.NextStateName)"
}
function Test-ReadsPlayer($t) {
    $mask = [int64]$t.TriggerType
    for ($b = 0; $b -lt $triggerNames.Count; $b++) {
        if (-not ($mask -band ([int64]1 -shl $b))) { continue }
        $n = $triggerNames[$b]
        if ($n -eq 'PlayerHurt') { return $true }
        $f = $targetField[$n]
        if ($f -and $t[$f] -eq 'EFalconTargetType::Player') { return $true }
    }
    $false
}

Out-Line ''
Out-Line '## Boss start conditions (initial state and the triggers that leave it; native state machine data)'
$bossFiles = Get-ChildItem ($roots | ForEach-Object { Get-ChildItem $_ -Recurse -Directory -Filter Boss -ErrorAction SilentlyContinue | Where-Object { $_.FullName -match '\\Characters\\Boss$' } } | Select-Object -ExpandProperty FullName) -Recurse -Filter 'BP_CBS*.uasset' |
    Where-Object { $_.Name -notmatch 'Projectile|Destruct|Dmg|Segment|Pickup|Enum|Spline|Path|Egg|Circle|MoveTarget|Mount|Base|Node|Dart|Blast|Mine|Baby|Phase2|Sailor|Watcher|TargetDummy|TeslaCoil|Manager|Rockets|DualShot|FlameBreath' }
$totalPlayer = 0; $totalTriggers = 0
foreach ($f in $bossFiles) {
    $sm = Read-StateMachine $f.FullName
    $n = @($sm.States.Values | ForEach-Object { $_.Triggers } | Where-Object { $_.TriggerType }).Count
    $p = @($sm.States.Values | ForEach-Object { $_.Triggers } | Where-Object { $_.TriggerType -and (Test-ReadsPlayer $_) }).Count
    $totalPlayer += $p; $totalTriggers += $n
    Out-Line ("- {0}: {1} states, {2} of {3} triggers read the player natively; initial state {4}" -f $f.BaseName, ($sm.States.Count - [int]$sm.States.Contains('(global)')), $p, $n, $(if ($sm.Initial) { $sm.Initial } else { '(none)' }))
    if ($sm.Initial -and $sm.States.Contains($sm.Initial)) {
        foreach ($t in $sm.States[$sm.Initial].Triggers) { if ($t.TriggerType) { Out-Line "    $(Describe-Trigger $t)" } }
    }
}
Out-Line ("bosses: {0} of {1} trigger conditions read 'the player' (EFalconTargetType::Player, no index) or PlayerHurt" -f $totalPlayer, $totalTriggers)
[IO.File]::WriteAllLines((Join-Path $OutDir 'scan.txt'), $lines, [Text.UTF8Encoding]::new($false))
Write-Host "written: $(Join-Path $OutDir 'scan.txt')"
