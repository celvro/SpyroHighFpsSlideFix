<#
.SYNOPSIS
    How each enemy can be damaged and killed, read from the game's own enemy state machines, and the attack
    the world tour's kill mode uses on it.

.DESCRIPTION
    Every enemy Blueprint has a FalconEnemyComponent (global triggers) and one FalconEnemyStateComponent per
    state. A trigger names the damage it reacts to (ReceiveDamageTypes, gameplay tags such as Damage.Fire,
    Damage.Charge, Damage.Fire.Back, Damage.HeadBash, Damage.SuperFire), optionally which of the enemy's
    components has to be hit (ReceiveDamageComponents), and the state it goes to (NextStateName). A state can
    also list Immunities. A Blueprint inherits its parent's components and overrides them by name, so the
    parent chain is merged first.

    Per class: the damage that leads to a death state ("lethal"), the damage that leads anywhere else
    ("hurts"), the initial state's immunities, and from those the method:

      flame       Damage.Fire (or plain Damage) kills it and its first state is not immune
      flameBack   only Damage.Fire.Back: flame it from behind (front armour)
      charge      Damage.Charge (or .Front) and no fire: charge it (metal, big)
      headbash    only Damage.HeadBash
      powerup     only Damage.SuperFire / SuperCharge / IceBreath: needs a level's power-up (manual)
      character   only a sub-character's damage (Sgt Byrd, Agent 9, Bentley, turret): manual
      other       only other tags (barrels, lava, zaps): manual
      none        nothing damages it (an NPC that only looks like an enemy, or one driven by a level script)

    Writes build\coverage\weakness.md and ue4ss\DevMods\SpyroFpsProbe\Scripts\tools\worldtour\weakness.lua
    (the table the tour's kill mode reads; committed, since the probe has no AssetDump).

.EXAMPLE
    .\tools\Get-EnemyWeakness.ps1
#>
param(
    [string] $ContentDir = '',
    [string] $DumpDir = '',
    [string] $LuaOut = '',
    [string] $MdOut = '',
    [switch] $Refresh,
    [switch] $PassThru
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..").Path
. "$root\tools\Config.ps1"
if (-not $ContentDir) { $ContentDir = Join-Path $GameDir 'Falcon\Content\Paks' }
if (-not $DumpDir) { $DumpDir = Join-Path $root 'build\weak' }
if (-not $LuaOut) { $LuaOut = Join-Path $root 'ue4ss\DevMods\SpyroFpsProbe\Scripts\tools\worldtour\weakness.lua' }
if (-not $MdOut) { $MdOut = Join-Path $root 'build\coverage\weakness.md' }
$null = New-Item -ItemType Directory -Force $DumpDir, (Split-Path $MdOut)

$assetDump = Join-Path $root 'build\AssetDump\AssetDump.exe'
if (-not (Test-Path $assetDump)) { throw "AssetDump not built: dotnet build tools/AssetDump -c Release -o build/AssetDump" }

# Enemy and boss Blueprints, plus the shared bases they inherit from.
$files = @(Get-ChildItem -Path (Join-Path $ContentDir 'chunk*') -Recurse -Filter '*.uasset' -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -match '\\Plugins\\Characters\\' -and $_.FullName -match '\\Blueprints?\\' -and
                   ($_.BaseName -match '^(BP_)?C[EBF]S\d' -or $_.BaseName -match '^BP_Base_') })
foreach ($f in $files) {
    $dump = Join-Path $DumpDir ($f.BaseName + '.txt')
    if ($Refresh -or -not (Test-Path $dump)) { & $assetDump $f.FullName > $dump 2>&1 }
}

$deathPattern = '^(Death|Dead|InstantDeath|DeathByFire|LaunchToDeath|BeastKilled|Shell_Destroy)(_|$)'

# One dump: the class, its parent, and its enemy components keyed by export name.
function Read-Dump([string] $path) {
    $lines = [IO.File]::ReadAllLines($path)
    $info = @{ Class = $null; Super = $null; Parts = @{} }
    $current = $null
    $trigger = $null
    $readComps = 0
    foreach ($line in $lines) {
        if (-not $info.Class -and $line -match '^\s+#\d+ BlueprintGeneratedClass (\S+_C) \(outer null, super (\S+?)(_C)?, ') {
            $info.Class = $Matches[1]; $info.Super = $Matches[2] + '_C'
            continue
        }
        if ($line -match '^## Export #\d+ (.+) \((FalconEnemyComponent|FalconEnemyStateComponent)\)$') {
            $name = $Matches[1]
            $state = 'global'
            if ($Matches[2] -eq 'FalconEnemyStateComponent') {
                $state = ($name -replace '_GEN_VARIABLE$', '' -replace '^FalconEnemyState_', '' -replace '^State: ', '')
            }
            $current = @{ State = $state; Immunities = @(); Triggers = New-Object System.Collections.ArrayList; Initial = $null }
            $info.Parts[$name] = $current
            $trigger = $null; $readComps = 0
            continue
        }
        if ($line -match '^## ') { $current = $null; continue }
        if (-not $current) { continue }
        if ($readComps -gt 0) {
            if ($line -match '^\s+\[\d+\] = (\S+)') { $trigger.Components += $Matches[1]; $readComps--; continue }
            $readComps = 0
        }
        if ($line -match '^\s+InitalStateName = (\S+)') { $current.Initial = $Matches[1]; continue }
        if ($line -match '^\s{2,4}Immunities \(GameplayTagContainer\) = \[(.*)\]') {
            $current.Immunities = @($Matches[1] -split ',\s*' | Where-Object { $_ })
            continue
        }
        if ($line -match '^\s+NextStateName = (\S+)') {
            $trigger = @{ Next = $Matches[1]; Tags = @(); Components = @() }
            $null = $current.Triggers.Add($trigger)
            continue
        }
        if ($trigger -and $line -match '^\s+ReceiveDamageTypes \(GameplayTagContainer\) = \[(.*)\]') {
            $trigger.Tags = @($Matches[1] -split ',\s*' | Where-Object { $_ })
            continue
        }
        if ($trigger -and $line -match '^\s+ReceiveDamageComponents \(Array<NameProperty>, (\d+)\)') {
            $readComps = [int]$Matches[1]
            continue
        }
        if ($trigger -and $line -match '^\s+RandomNextState \(Map<NameProperty, FloatProperty>, [1-9]') {
            $trigger.Random = $true
        }
    }
    return $info
}

$dumps = @{}
foreach ($file in Get-ChildItem $DumpDir -Filter '*.txt') {
    $info = Read-Dump $file.FullName
    if ($info.Class) { $dumps[$info.Class] = $info }
}

# Components after inheritance: the parent's first, the child's of the same name over them.
function Get-Parts([string] $class, [int] $depth = 0) {
    $parts = @{}
    $info = $dumps[$class]
    if (-not $info -or $depth -gt 8) { return $parts }
    if ($info.Super -and $dumps.ContainsKey($info.Super)) {
        $inherited = Get-Parts $info.Super ($depth + 1)
        foreach ($k in $inherited.Keys) { $parts[$k] = $inherited[$k] }
    }
    foreach ($k in $info.Parts.Keys) { $parts[$k] = $info.Parts[$k] }
    return $parts
}

$charTags = '^Damage\.(SgtByrd|Agent9|Bentley|Turret|Friendly|Sheila|SpitItem|Sparx)'
$results = New-Object System.Collections.ArrayList
foreach ($class in ($dumps.Keys | Sort-Object)) {
    if ($class -notmatch '^(BP_)?C[EBF]S\d') { continue }
    $parts = Get-Parts $class
    $lethal = @{}; $hurts = @{}; $comps = @{}
    $initial = 'Idle'
    $states = @{}
    foreach ($p in $parts.Values) {
        if ($p.State -eq 'global' -and $p.Initial) { $initial = $p.Initial }
        $states[$p.State] = $p
    }
    foreach ($p in $parts.Values) {
        foreach ($t in $p.Triggers) {
            if (-not $t.Tags.Count) { continue }
            # A trigger to a state that itself goes straight on to death on damage counts as hurting; only
            # a trigger into a death state is lethal.
            $isDeath = $t.Next -match $deathPattern
            foreach ($tag in $t.Tags) {
                if ($isDeath) { $lethal[$tag] = $true } else { $hurts[$tag] = $true }
            }
            foreach ($c in $t.Components) { $comps[$c] = $true }
        }
    }
    $immune = @()
    if ($states.ContainsKey($initial)) { $immune = @($states[$initial].Immunities) }

    $use = if ($lethal.Count) { @($lethal.Keys) } else { @($hurts.Keys) }
    $fireImmune = ($immune -contains 'Damage') -or ($immune -contains 'Damage.Fire')
    $chargeImmune = ($immune -contains 'Damage') -or ($immune -contains 'Damage.Charge')
    $has = { param($pattern) @($use | Where-Object { $_ -match $pattern }).Count -gt 0 }
    $method = 'none'; $why = ''
    if ((& $has '^Damage(\.Fire)?$') -and -not $fireImmune) { $method = 'flame' }
    elseif ((& $has '^Damage\.Charge(\.Front)?$') -and -not $chargeImmune) { $method = 'charge' }
    elseif (& $has '^Damage\.Fire\.Back$') { $method = 'flameBack' }
    elseif ((& $has '^Damage(\.Fire)?$')) { $method = 'flame'; $why = 'immune at first (' + ($immune -join ' ') + '): has to be woken' }
    elseif ((& $has '^Damage\.Charge(\.Front)?$')) { $method = 'charge'; $why = 'immune at first (' + ($immune -join ' ') + '): has to be woken' }
    elseif (& $has '^Damage\.HeadBash$') { $method = 'headbash' }
    elseif (& $has '^Damage\.(Super(Fire|Charge)|IceBreath)$') { $method = 'powerup' }
    elseif (& $has $charTags) { $method = 'character' }
    elseif ($use.Count) { $method = 'other' }
    if ($method -eq 'charge' -and (& $has '^Damage\.Charge\.Front$') -and -not (& $has '^Damage\.Charge$')) { $why = (($why, 'charge from the front') | Where-Object { $_ }) -join '; ' }
    $null = $results.Add([pscustomobject]@{
        Class = $class
        Id = ($class -replace '^BP_', '' -replace '_C$', '')
        Method = $method
        Lethal = (@($lethal.Keys) | Sort-Object) -join ' '
        Hurts = (@($hurts.Keys) | Sort-Object) -join ' '
        Components = (@($comps.Keys) | Sort-Object) -join ' '
        Initial = $initial
        Immune = $immune -join ' '
        Note = $why
    })
}

# The Lua table for the probe.
$lua = New-Object System.Text.StringBuilder
$null = $lua.AppendLine('-- Generated by tools/Get-EnemyWeakness.ps1 from the enemy Blueprints'' state machines: do not edit.')
$null = $lua.AppendLine('-- class = method: flame, flameBack, charge, headbash, powerup, character, other, none')
$null = $lua.AppendLine('-- (docs/defeat-matrix.md, "Kill runs").')
$null = $lua.AppendLine('return {')
foreach ($r in $results) { $null = $lua.AppendLine(('    ["{0}"] = "{1}",' -f $r.Class, $r.Method)) }
$null = $lua.AppendLine('}')
[IO.File]::WriteAllText($LuaOut, $lua.ToString(), [Text.UTF8Encoding]::new($false))

$md = New-Object System.Text.StringBuilder
$null = $md.AppendLine('# Enemy weaknesses (from the game''s enemy state machines)')
$null = $md.AppendLine('')
$null = $md.AppendLine(('Generated {0} by `tools/Get-EnemyWeakness.ps1`. {1} classes.' -f (Get-Date -Format 'yyyy-MM-dd HH:mm'), $results.Count))
$null = $md.AppendLine('')
foreach ($g in ($results | Group-Object Method | Sort-Object Count -Descending)) { $null = $md.AppendLine(('- {0}: {1}' -f $g.Name, $g.Count)) }
$null = $md.AppendLine('')
$null = $md.AppendLine('| Class | Method | Lethal damage | Other damage | Hit components | First state | Immune there | Note |')
$null = $md.AppendLine('|---|---|---|---|---|---|---|---|')
foreach ($r in $results) {
    $null = $md.AppendLine(('| {0} | {1} | {2} | {3} | {4} | {5} | {6} | {7} |' -f $r.Id, $r.Method, $r.Lethal, $r.Hurts, $r.Components, $r.Initial, $r.Immune, $r.Note))
}
[IO.File]::WriteAllText($MdOut, $md.ToString(), [Text.UTF8Encoding]::new($false))
Write-Host ("weakness: {0} classes -> {1}, {2}" -f $results.Count, $MdOut, $LuaOut)
$results | Group-Object Method | Sort-Object Count -Descending | ForEach-Object { Write-Host ("  {0,-10} {1}" -f $_.Name, $_.Count) }
if ($PassThru) { $results }
