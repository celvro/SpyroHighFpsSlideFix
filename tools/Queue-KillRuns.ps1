<#
.SYNOPSIS
    Queues the defeat matrix's kill runs at -Cap (default 30): one coordinator request per level (or part of a level).
    At 30 the game copies work through them in parallel; above 60 each runs -Exclusive, one at a time.

.DESCRIPTION
    The levels are the defeat matrix's "kill run" gaps (build\coverage\defeats.json, tourLevels), or -Levels.
    Above 60 FPS: only the levels with a class a kill run killed at 30 and nothing has at a high cap.
    Each request runs tools\tests\game\tour_part.ps1 -Kill: the world tour's kill mode
    (ue4ss\DevMods\SpyroFpsProbe\Scripts\tools\worldtour\kill.lua) attacks every enemy and fodder class of the
    level with its weakness until it dies, then hunts the classes the route has no stop for. Output goes to
    build\kills\<level>_<cap>[_p<K>of<N>][_<Suffix>] in the main checkout (a repeat adds its time to the name),
    which tools\Get-DefeatMatrix.ps1 reads.

    A level with more stops than -StopsPerPart is split into parts (tour_part.ps1 -Part K/N), each its own
    request; the hunt runs in the last part. Requests are queued -Async; -Wait waits for them all and prints each result line.

.EXAMPLE
    .\tools\Queue-KillRuns.ps1 -WhatIf
    .\tools\Queue-KillRuns.ps1 -Levels LS102,LS103 -Wait
.EXAMPLE
    .\tools\Queue-KillRuns.ps1 -Cap 320 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string[]] $Levels,
    [int] $Cap = 30,               # 0 is uncapped
    [int] $StopsPerPart = 0,       # 0: what fits the budget at 25 s a stop, 16 at most
    [int] $HuntStops = 6,          # what a level's hunt usually adds (kill.lua HUNT_MAX is 12)
    [int] $Budget = 0,             # seconds of tour; 0: 480, or 300 above 60 FPS
    [int] $Priority = 0,
    [string] $Suffix = '',         # output folder suffix: a second pass keeps the first one's results
    [switch] $Wait
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..").Path
. "$PSScriptRoot\Config.ps1"
. "$PSScriptRoot\GameTest.ps1"

# How one kill run is queued. The coordinator stops an exclusive script at 420 s.
function Get-KillRunRequest([int] $Cap, [int] $Budget) {
    $high = $Cap -le 0 -or $Cap -gt 60
    if ($Budget -le 0) { $Budget = if ($high) { 300 } else { 480 } }
    if ($high -and $Budget -gt 300) { throw "-Budget $Budget is too long for an exclusive run (at most 300)" }
    @{ Exclusive = $high; Budget = $Budget; Timeout = $Budget + 120; Stops = [int] [Math]::Max(1, [Math]::Min(16, [Math]::Floor($Budget / 25))) }
}

# The levels worth a kill run at this cap: any gap at 30, only what is already killed at 30 above that.
function Get-KillRunLevels($Matrix, [int] $Cap) {
    if ($Cap -gt 0 -and $Cap -le 60) { return @($Matrix.tourLevels) }
    @($Matrix.rows | Where-Object { $_.status -eq '30 only' -and $_.how -like 'kill run*' } | ForEach-Object { $_.level } | Sort-Object -Unique)
}

# Waits for the queued runs, then gives the result lines of each (-Result prints with Write-Host).
function Show-KillRunResults([string[]] $ids) {
    $null = Wait-GameTestResult $ids
    foreach ($id in $ids) { & "$root\tools\Request-GameTest.ps1" -Result $id 6>&1 | Select-Object -Last 2 | ForEach-Object { "$_" } }
}

$run = Get-KillRunRequest $Cap $Budget
if ($StopsPerPart -le 0) { $StopsPerPart = $run.Stops }

if (-not $Levels) {
    $json = Join-Path $root 'build\coverage\defeats.json'
    if (-not (Test-Path $json)) { & "$root\tools\Get-DefeatMatrix.ps1" -Quiet | Out-Null }
    $Levels = Get-KillRunLevels (Get-Content $json -Raw | ConvertFrom-Json) $Cap
}
$Levels = @($Levels | ForEach-Object { $_ -split ',' } | Where-Object { $_ } | ForEach-Object { $_.Trim().ToUpper() })

# One stop per enemy/fodder class with a flame or charge stop, as plan.lua's killStops picks them.
$perLevel = @{}
foreach ($line in [IO.File]::ReadAllLines((Join-Path $root 'ue4ss\DevMods\SpyroFpsProbe\routes.txt'))) {
    if ($line -match '^\s*#' -or -not $line.Trim()) { continue }
    $f = $line.TrimStart([char]0xFEFF).Split('|')
    if ($f.Count -lt 11 -or $f[9] -notin 'flame', 'charge' -or $f[10] -notmatch '^(BP_)?C[EF]S\d') { continue }
    if (-not $perLevel.ContainsKey($f[0])) { $perLevel[$f[0]] = @{} }
    $perLevel[$f[0]][$f[10]] = $true
}

$ids = @()
foreach ($level in $Levels) {
    $stops = $HuntStops + $(if ($perLevel.ContainsKey($level)) { $perLevel[$level].Count } else { 0 })
    $parts = [Math]::Max(1, [Math]::Ceiling($stops / $StopsPerPart))
    for ($k = 1; $k -le $parts; $k++) {
        $args = @('-Level', $level, '-Caps', "$Cap", '-Kill', '-Budget', "$($run.Budget)")
        if ($parts -gt 1) { $args += @('-Part', "$k/$parts") }
        if ($Suffix) { $args += @('-Suffix', $Suffix) }
        $what = "$level kill run at $Cap" + $(if ($parts -gt 1) { " part $k/$parts" } else { '' }) + " (~$stops stops)"
        if ($PSCmdlet.ShouldProcess($what, 'queue')) {
            $out = & "$root\tools\Request-GameTest.ps1" -Script tools\tests\game\tour_part.ps1 -Level $level `
                -Exclusive:$run.Exclusive -Timeout ($run.Timeout) -Priority $Priority -Worker defeat-matrix -Arguments $args -Async
            $id = ($out | Select-String -Pattern '(\d{8}_\d{6}_\d+_\S+)' | Select-Object -First 1).Matches.Groups[1].Value
            Write-Host "$what -> $id"
            if ($id) { $ids += $id }
        }
    }
}
if ($Wait -and $ids.Count) {
    Show-KillRunResults $ids
}
