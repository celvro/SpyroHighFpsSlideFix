<#
.SYNOPSIS
    Queues the defeat matrix's kill runs at 30 FPS: one coordinator request per level (or part of a level),
    so the game copies work through them in parallel.

.DESCRIPTION
    The levels are the defeat matrix's "kill run" gaps (build\coverage\defeats.json, tourLevels), or -Levels.
    Each request runs tools\tests\game\tour_part.ps1 -Kill: the world tour's kill mode
    (ue4ss\DevMods\SpyroFpsProbe\Scripts\tools\worldtour\kill.lua) attacks every enemy and fodder class of the
    level with its weakness until it dies, then hunts the classes the route has no stop for. Output goes to
    build\kills\<level>_30[_p<K>of<N>][_<Suffix>], which tools\Get-DefeatMatrix.ps1 reads.

    A level with more stops than -StopsPerPart is split into parts (tour_part.ps1 -Part K/N), each its own
    request; the hunt runs in the last part. Requests are queued -Async (not exclusive: 30 FPS runs in the
    copies); -Wait waits for them all and prints each result line.

.EXAMPLE
    .\tools\Queue-KillRuns.ps1 -WhatIf
    .\tools\Queue-KillRuns.ps1 -Levels LS102,LS103 -Wait
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string[]] $Levels,
    [int] $StopsPerPart = 16,      # ~20 s a stop (walk-in, up to three attacks, the enemies put back)
    [int] $HuntStops = 6,          # what a level's hunt usually adds (kill.lua HUNT_MAX is 12)
    [int] $Budget = 480,
    [int] $Priority = 0,
    [string] $Suffix = '',         # output folder suffix (tour_part.ps1 -Suffix): a second pass keeps the first one's results
    [switch] $Wait
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..").Path

if (-not $Levels) {
    $json = Join-Path $root 'build\coverage\defeats.json'
    if (-not (Test-Path $json)) { & "$root\tools\Get-DefeatMatrix.ps1" -Quiet | Out-Null }
    $Levels = @((Get-Content $json -Raw | ConvertFrom-Json).tourLevels)
}
$Levels = @($Levels | ForEach-Object { $_ -split ',' } | Where-Object { $_ } | ForEach-Object { $_.Trim().ToUpper() })

# Kill stops per level, as plan.lua's killStops picks them: one per enemy/fodder class with a flame or
# charge stop on the route.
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
        $args = @('-Level', $level, '-Caps', '30', '-Kill', '-Budget', "$Budget")
        if ($parts -gt 1) { $args += @('-Part', "$k/$parts") }
        if ($Suffix) { $args += @('-Suffix', $Suffix) }
        $what = "$level kill run" + $(if ($parts -gt 1) { " part $k/$parts" } else { '' }) + " (~$stops stops)"
        if ($PSCmdlet.ShouldProcess($what, 'queue')) {
            $out = & "$root\tools\Request-GameTest.ps1" -Script tools\tests\game\tour_part.ps1 -Level $level `
                -Timeout ($Budget + 120) -Priority $Priority -Worker defeat-matrix -Arguments $args -Async
            $id = ($out | Select-String -Pattern '(\d{8}_\d{6}_\d+_\S+)' | Select-Object -First 1).Matches.Groups[1].Value
            Write-Host "$what -> $id"
            if ($id) { $ids += $id }
        }
    }
}
if ($Wait -and $ids.Count) {
    foreach ($id in $ids) { & "$root\tools\Request-GameTest.ps1" -Result $id | Select-Object -Last 3 }
}
