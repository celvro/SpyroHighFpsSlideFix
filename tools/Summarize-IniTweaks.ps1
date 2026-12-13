<#
.SYNOPSIS
    Averages the runs tools\tests\game\ini_tweak.ps1 appended to build\initweak\results.jsonl: per tweak,
    baseline against tweak (mean of runs, and the spread between runs), as a markdown table.
    docs/ini-tweaks.md.

.EXAMPLE
    .\tools\Summarize-IniTweaks.ps1
    .\tools\Summarize-IniTweaks.ps1 -Tweak gc-purge-120,stream-slice-small -Since 2026-12-13
#>
param([string] $Path = (Join-Path $PSScriptRoot '..\build\initweak\results.jsonl'), [string[]] $Tweak, [datetime] $Since)
$ErrorActionPreference = 'Stop'
if (-not (Test-Path $Path)) { throw "no results yet: $Path" }
$rows = @(Get-Content $Path | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
if ($Tweak) { $rows = @($rows | Where-Object { $Tweak -contains $_.tweak }) }
if ($Since) { $rows = @($rows | Where-Object { [datetime]$_.time -ge $Since }) }

function Get-Mean($g, [string] $p) { ($g | Measure-Object $p -Average).Average }
function Format-Spread($g, [string] $p, [int] $digits = 1) {
    $m = Get-Mean $g $p
    if ($g.Count -lt 2) { return "{0:N$digits}" -f $m }
    $min = ($g | Measure-Object $p -Minimum).Minimum; $max = ($g | Measure-Object $p -Maximum).Maximum
    "{0:N$digits} ({1:N$digits}-{2:N$digits})" -f $m, $min, $max
}

'| Tweak | config | runs | avg FPS | 1% low | 0.1% low | >2x median | first 5 s | >50 ms | max ms | CPU ms | GPU ms |'
'|---|---|---|---|---|---|---|---|---|---|---|---|'
foreach ($t in $rows | Group-Object tweak) {
    foreach ($c in $t.Group | Group-Object config | Sort-Object { $_.Name -ne 'baseline' }) {
        $g = $c.Group
        '| {0} | {1} | {2} | {3} | {4} | {5} | {6} | {7} | {8} | {9} | {10:N2} | {11:N2} |' -f $t.Name, $c.Name, $g.Count,
            (Format-Spread $g avgFps), (Format-Spread $g low1), (Format-Spread $g low01), (Format-Spread $g hitch2x),
            (Format-Spread $g hitch2xFirst5s), (Format-Spread $g over50ms), (Format-Spread $g maxMs),
            (Get-Mean $g cpuBusy), (Get-Mean $g gpuBusy)
    }
}
