<#
.SYNOPSIS
Lists native ability parameters that are durations or per-frame steps, with how far whole-frame counting moves
them between 30 and 320 FPS. Offline, ~1 min the first time (dumps cached), seconds after. docs/scanners.md.

.DESCRIPTION
Spyro 3's native components (SP3_CharacterComponent abilities, SP3_SparxComponent, SP3_ProjLauncherComponent) count
their delays and phases in whole frames: a delay T ends on the first frame its elapsed time reaches T, and the next
action comes a frame later, so it lasts (ceil(T*fps)+1)/fps. Their parameters sit in the Blueprint defaults. This
lists every such value (names like m_*Time, m_*Delay, m_*Interval, m_holdRange, DelayTimes, ...) with t30, t320 and
the gap, the per-frame steps (m_thrustParams) for reading, and the ability structs whose timing fields keep their
native default (not in the asset; the defaults known from measurements are filled in).

Output: build\scan\native-timers.txt (known-case recall, then rows by gap) and native-timers.csv.

.EXAMPLE
.\tools\Scan-NativeTimers.ps1
.\tools\Scan-NativeTimers.ps1 -Only Sparx -Top 20
#>
param(
    [int]$Top = 60,
    [string]$Only,          # only assets whose path contains this text
    [switch]$Refresh,       # redo the dumps
    [string]$OutDir
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\TickScan.ps1"

if (-not $OutDir) { $OutDir = Join-Path $BuildDir 'scan' }
$dumpDir = Join-Path $OutDir 'native-dumps'
New-Item -ItemType Directory -Force $dumpDir | Out-Null
$paks = Join-Path $GameDir 'Falcon\Content\Paks'
$roots = 'chunk0', 'chunk1', 'chunk2' | ForEach-Object { Join-Path $paks $_ } | Where-Object { Test-Path $_ }
if (-not $roots) { throw "No unpacked chunks under $paks (see CLAUDE.md, 'Unpacked reference content')" }

$durationName = '(?i)(time|delay|interval|duration|cooldown|holdrange|holdmax|wait)'
$stepName = '(?i)thrust'
$filter = [regex]'m_[A-Za-z]*(Time|Delay|Interval|Duration|Cooldown|Hold|Thrust)|DelayTimes|SP3CharAbilParams'
$ignore = '(?i)(Class|Socket|Anim|Bar|Sound|Effect|Tag)$'

# Native defaults of fields an asset leaves out (it lists only overrides), from the doc each names.
$nativeDefaults = @(
    @{ Struct = 'SP3CharAbilParamsJump'; Field = 'm_holdRange'; Value = '(0.1, 0.175)'; Source = 'docs/findings/char-bentley.md' }
)

# Shipped fixes for this class: each must be found.
$known = @(
    @{ Label = 'Sparx shot rate (sparxshot.lua)'; Asset = '/BP_CPS3344_Sparx$'; Field = 'm_level\.\[0\]\.m_cycleDelay' }
    @{ Label = 'Agent 9 gun rate (sp3gun.lua)'; Asset = '/BP_CPS3342_Agent9Gun$'; Field = 'DelayTimes' }
    @{ Label = 'Sheila kick (submelee.lua)'; Asset = '/BP_CPS3339_Sheila$'; Field = 'm_timeMax' }
    @{ Label = 'Bentley club (submelee.lua)'; Asset = '/BP_CPS3340_Bentley$'; Field = 'm_timeMax' }
    @{ Label = 'held jump (subjump.lua)'; Asset = '/BP_CPS3340_Bentley$'; Field = 'm_holdRange' }
    @{ Label = 'Byrd flappy climb (byrdjump.lua)'; Asset = '/BP_CPS3341_SgtByrd$'; Field = 'm_thrustParams' }
)

function Get-FrameTime([double]$t, [double]$fps) { ([math]::Ceiling($t * $fps - 1e-6) + 1) / $fps }

function Get-Visibility([string]$path) {
    switch -regex ($path) {
        '/Characters/Player/' { 1.5; break }
        '/Characters/(Boss|Enemy)/' { 1.3; break }
        '/Levels/' { 1.3; break }
        '/Characters/Npc/' { 1.2; break }
        default { 1.0 }
    }
}

$exe = Get-AssetDumpExe
$assets = foreach ($root in $roots) {
    Get-ChildItem $root -Recurse -Filter *.uasset -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -match "\\Plugins\\" -and $_.FullName -notmatch '\\(Animations|Textures|Materials|Meshes|Audio|FX|Particles)\\' -and (-not $Only -or $_.FullName -match [regex]::Escape($Only)) } |
        Where-Object { $filter.IsMatch([Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($_.FullName))) }
}
Write-Host "$(@($assets).Count) assets name a native timing parameter"

$rows = [Collections.Generic.List[object]]::new()
foreach ($a in $assets) {
    $rel = $a.FullName.Substring($paks.Length + 1)
    $inPlugins = $rel -replace '^chunk\d\\(Falcon\\)?Plugins\\', ''
    $game = '/' + (($inPlugins -replace '^(Characters\\[^\\]+|Levels)\\', '' -replace '\\Content\\', '\' -replace '\.uasset$', '') -replace '\\', '/')
    $plugin = ''
    $dump = Join-Path $dumpDir (($rel -replace '[\\/:]', '_') + '.txt')
    if ($Refresh -or -not (Test-Path $dump) -or (Get-Item $dump).LastWriteTime -lt $a.LastWriteTime) {
        & $exe $a.FullName > $dump
    }
    $vis = Get-Visibility ("/$plugin/" + ($rel -replace '\\', '/'))
    $export = ''; $stack = @{}; $structs = @{}
    foreach ($line in [IO.File]::ReadLines($dump)) {
        if ($line -match '^## Export #\d+ (\S+)') { $export = $Matches[1]; $stack = @{}; continue }
        if ($line -notmatch '^( +)(\S+)(?: \(([^)]*)\))?( = (.*)|:)$') { continue }
        $depth = $Matches[1].Length / 2; $name = $Matches[2]; $type = $Matches[3]; $value = $Matches[5]
        foreach ($d in @($stack.Keys)) { if ($d -ge $depth) { $stack.Remove($d) } }
        if (-not $Matches[4].StartsWith(' =')) {
            $stack[$depth] = $name
            if ($type -match '^SP3\w*Params') { $structs["$export|$(($stack.Keys | Sort-Object | ForEach-Object { $stack[$_] }) -join '.')"] = $type }
            continue
        }
        $path = (@($stack.Keys | Sort-Object | ForEach-Object { $stack[$_] }) + $name) -join '.'
        $native = $path -match '(^|\.)m_' -or $name -eq 'DelayTimes'
        if (-not $native -or $name -match $ignore) { continue }
        $isStep = $name -match $stepName
        if (-not $isStep -and $name -notmatch $durationName) { continue }
        $nums = @([regex]::Matches($value, '-?\d+(\.\d+)?(e-?\d+)?') | ForEach-Object { [double]$_.Value })
        if ($nums.Count -eq 0 -or $value -match '[A-Za-z_]{3,}') { continue }
        $worst = $null
        if (-not $isStep) {
            foreach ($t in $nums) {
                if ($t -lt 0 -or ($t -eq 0 -and $nums.Count -gt 1)) { continue }
                $t30 = Get-FrameTime $t 30; $t320 = Get-FrameTime $t 320
                $gap = ($t30 - $t320) / $t30
                if (-not $worst -or $gap -gt $worst.Gap) { $worst = @{ T = $t; T30 = $t30; T320 = $t320; Gap = $gap } }
            }
            if (-not $worst) { continue }
        }
        $rows.Add([pscustomobject]@{
            asset = $game; export = $export; field = $path; value = $value
            kind = if ($isStep) { 'per-frame-step' } elseif ($worst.T -eq 0) { 'zero-delay' } else { 'frame-counted' }
            t = if ($worst) { $worst.T } else { $null }; t30 = if ($worst) { [math]::Round($worst.T30, 4) } else { $null }
            t320 = if ($worst) { [math]::Round($worst.T320, 4) } else { $null }
            gapPct = if ($worst) { [math]::Round(100 * $worst.Gap, 1) } else { $null }
            score = if (-not $worst) { 50 * $vis } elseif ($worst.T -eq 0) { 5 * $vis } else { [math]::Round(100 * $worst.Gap * $vis, 1) }
            note = ''
        })
    }
    foreach ($key in $structs.Keys) {
        foreach ($nd in $nativeDefaults | Where-Object { $_.Struct -eq $structs[$key] }) {
            $export, $sp = $key -split '\|', 2
            if ($rows | Where-Object { $_.asset -eq $game -and $_.field -eq "$sp.$($nd.Field)" }) { continue }
            $nums = @([regex]::Matches($nd.Value, '\d+(\.\d+)?') | ForEach-Object { [double]$_.Value })
            $t = ($nums | Measure-Object -Minimum).Minimum
            $t30 = Get-FrameTime $t 30; $t320 = Get-FrameTime $t 320; $gap = ($t30 - $t320) / $t30
            $rows.Add([pscustomobject]@{
                asset = $game; export = $export; field = "$sp.$($nd.Field)"; value = "$($nd.Value) native default"
                kind = 'frame-counted'; t = $t; t30 = [math]::Round($t30, 4); t320 = [math]::Round($t320, 4)
                gapPct = [math]::Round(100 * $gap, 1); score = [math]::Round(100 * $gap * $vis, 1); note = $nd.Source
            })
        }
    }
}

$ranked = @($rows | Sort-Object @{ e = 'score'; Descending = $true }, asset, field)
$i = 0; foreach ($r in $ranked) { $i++; $r | Add-Member rank $i }
$csv = Join-Path $OutDir 'native-timers.csv'
$ranked | Select-Object rank, score, kind, gapPct, t, t30, t320, asset, export, field, value, note | Export-Csv $csv -NoTypeInformation -Encoding UTF8

$sb = [Text.StringBuilder]::new()
$null = $sb.AppendLine("# native-timers  ($(Get-Date -Format 'yyyy-MM-dd HH:mm'), $($ranked.Count) rows on $(@($ranked | Select-Object -Unique -ExpandProperty asset).Count) assets)")
$null = $sb.AppendLine('Native durations counted in whole frames: t30/t320 = (ceil(T*fps)+1)/fps, gap = (t30 - t320)/t30. Per-frame steps need reading.')
$null = $sb.AppendLine('zero-delay rows (an action every frame while active, often a disabled feature) rank last.')
$null = $sb.AppendLine('Confirm a row with a test-room run at 30 and 320 (tools/tests/game/char_*.ps1) before fixing it.')
$null = $sb.AppendLine()
$found = 0
$knownLines = foreach ($k in $known) {
    $hit = $ranked | Where-Object { $_.asset -match $k.Asset -and $_.field -match $k.Field } | Select-Object -First 1
    if ($hit) { $found++; '  {0,-34} row {1,4}  {2} {3} = {4}' -f $k.Label, $hit.rank, $hit.kind, $hit.field, $hit.value }
    else { '  {0,-34} MISSING' -f $k.Label }
}
$null = $sb.AppendLine("## Known cases: $found of $($known.Count) found")
$knownLines | ForEach-Object { $null = $sb.AppendLine($_) }
$null = $sb.AppendLine()
$null = $sb.AppendLine("## Top $Top rows (* = a known case)")
foreach ($r in $ranked | Select-Object -First $Top) {
    $mark = if ($known | Where-Object { $r.asset -match $_.Asset -and $r.field -match $_.Field }) { '*' } else { ' ' }
    $timing = if ($r.kind -eq 'frame-counted') { 'T {0,-6} 30: {1,-7} 320: {2,-7} gap {3,5}%' -f $r.t, $r.t30, $r.t320, $r.gapPct } else { 'per-frame step: read the native code' }
    $null = $sb.AppendLine(('{0,4}{1} {2,5:0.0} {3}  {4}' -f $r.rank, $mark, $r.score, $r.asset, $r.field))
    $null = $sb.AppendLine("        $($r.value)   $timing$(if ($r.note) { "   ($($r.note))" })")
}
$report = Join-Path $OutDir 'native-timers.txt'
[IO.File]::WriteAllText($report, $sb.ToString(), [Text.UTF8Encoding]::new($false))
Write-Host $sb.ToString()
Write-Host "Report: $report"
Write-Host "All rows: $csv"
if ($found -lt $known.Count) { exit 1 }
