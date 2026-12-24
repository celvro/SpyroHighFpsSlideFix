<#
.SYNOPSIS
    Runs the regression suite through the coordinator, one request per level: each request starts the game straight
    in its level (-Level), so the suite never swaps games or travels between entries.
.DESCRIPTION
    Entries are grouped by level (Get-EntryLevel; a probe measure without a level runs in LS102) and packed into
    requests of at most -Budget units (a script entry 3, a replay or probe entry 1), each queued -Main -Exclusive.
    With -Wait it waits for them all and prints every entry's result and one PASS/FAIL/ERROR summary.
.EXAMPLE
    .\tools\Queue-Regressions.ps1 -Wait
.EXAMPLE
    .\tools\Queue-Regressions.ps1 -Only push-blocks,walk-lattice -Caps 30,320 -Wait
#>
param(
    [string[]] $Only = @(),
    [string] $Caps,
    [int] $Budget = 4,
    [int] $Timeout = 420,
    [switch] $Wait,
    [switch] $List
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"
. "$PSScriptRoot\RegressionMeasures.ps1"
. "$PSScriptRoot\GameTest.ps1"

$ANYWHERE = 'LS102'

# Requests as { level, names[] }: one level each, at most $budget units, entries in manifest order.
function Get-LevelRequests($entries, [int] $budget) {
    $requests = [Collections.Generic.List[object]]::new()
    $byLevel = [ordered]@{}
    foreach ($e in $entries) {
        $level = Get-EntryLevel $e
        if (-not $level -or $level -eq 'LS999') { $level = $ANYWHERE }
        # One that changes the player's progress never runs in the main game.
        if ($e.copy) { $requests.Add([pscustomobject]@{ level = $level; names = @($e.name); copy = $true }); continue }
        if (-not $byLevel.Contains($level)) { $byLevel[$level] = [Collections.Generic.List[object]]::new() }
        $byLevel[$level].Add($e)
    }
    foreach ($level in $byLevel.Keys) {
        $names = [Collections.Generic.List[string]]::new(); $used = 0
        foreach ($e in $byLevel[$level]) {
            $cost = if ($e.script) { 3 } else { 1 }
            if ($names.Count -and $used + $cost -gt $budget) {
                $requests.Add([pscustomobject]@{ level = $level; names = @($names) })
                $names = [Collections.Generic.List[string]]::new(); $used = 0
            }
            $names.Add($e.name); $used += $cost
        }
        if ($names.Count) { $requests.Add([pscustomobject]@{ level = $level; names = @($names) }) }
    }
    $requests
}

$Only = @($Only | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
$m = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'regressions.json') -Raw | ConvertFrom-Json
$runnable = @($m.entries | Where-Object { ($_.take -or $_.script -or $_.probe) -and -not $_.needsTake -and (-not $Only.Count -or $Only -contains $_.name) })
$unknown = @($Only | Where-Object { $m.entries.name -notcontains $_ })
if ($unknown.Count) { throw "no such entry: $($unknown -join ', ')" }
$requests = @(Get-LevelRequests $runnable $Budget)
if ($List) { $requests | ForEach-Object { Write-Output ("{0}  {1}" -f $_.level, ($_.names -join ',')) }; return }

$ids = foreach ($r in $requests) {
    $arguments = @($r.names -join ',')
    if ($Caps) { $arguments += '-Caps', $Caps }
    $where = if ($r.PSObject.Properties['copy']) { @{ Copy = $true } } else { @{ Main = $true; Exclusive = $true } }
    $out = & "$PSScriptRoot\Request-GameTest.ps1" -Script tools\Test-Regressions.ps1 -Arguments $arguments -Level $r.level @where -Timeout $Timeout -Async
    $id = ($out | Select-String '^queued (\S+)').Matches[0].Groups[1].Value
    Write-Host ("queued {0}  {1}  {2}" -f $id, $r.level, ($r.names -join ','))
    $id
}
if (-not $Wait) { return }

$done = Get-GameTestPath 'done'
while ($true) {
    $left = @($ids | Where-Object { -not (Test-Path (Join-Path (Join-Path $done $_) 'result.json')) })
    if (-not $left.Count) { break }
    if (Test-Path (Get-GameTestPath 'pause')) { Write-Warning "the coordinator paused itself: $(Get-Content (Get-GameTestPath 'pause') -Raw)"; break }
    Start-Sleep -Seconds 15
}
$sum = [ordered]@{ PASS = [Collections.Generic.List[string]]::new(); FAIL = [Collections.Generic.List[string]]::new(); ERROR = [Collections.Generic.List[string]]::new() }
foreach ($i in 0..($ids.Count - 1)) {
    $dir = Join-Path $done $ids[$i]
    $res = if (Test-Path "$dir\result.json") { Get-Content "$dir\result.json" -Raw | ConvertFrom-Json } else { $null }
    Write-Output ''
    Write-Output ("== {0} {1}: {2}{3}" -f $requests[$i].level, ($requests[$i].names -join ','), $(if ($res) { $res.status } else { 'not run' }), $(if ($res.note) { " - $($res.note)" }))
    $lines = if (Test-Path "$dir\output.txt") { Get-Content "$dir\output.txt" } else { @() }
    $lines | Where-Object { $_ -match '^\S+\s+(\d+|-)\s+\S+.*\s(PASS|FAIL|ERROR)\s' } | ForEach-Object { Write-Output "  $_" }
    $seen = @{}
    foreach ($kind in 'PASS', 'FAIL', 'ERROR') {
        $line = $lines | Where-Object { $_ -match "^$kind\s+\d+:" } | Select-Object -Last 1
        if ($line) { ($line -replace "^$kind\s+\d+:\s*", '') -split ',\s*' | Where-Object { $_ } | ForEach-Object { $sum[$kind].Add($_); $seen[$_] = 1 } }
    }
    # A request that died before its summary: every entry it held is an error.
    $requests[$i].names | Where-Object { -not $seen[$_] } | ForEach-Object { $sum['ERROR'].Add("$_ (request $($res.status))") }
}
Write-Output ''
foreach ($kind in $sum.Keys) { Write-Output ("{0,-5} {1}: {2}" -f $kind, $sum[$kind].Count, ($sum[$kind] -join ', ')) }
if ($sum['FAIL'].Count -or $sum['ERROR'].Count) { exit 1 }
