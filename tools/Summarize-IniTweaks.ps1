<#
.SYNOPSIS
    Baseline against tweak for every config tweak measured by tools\tests\game\ini_tweak.ps1, computed again from
    the PresentMon CSVs it keeps (build\initweak\<stamp>_<tweak>\<nn>_<baseline|tweak>.csv), as a markdown table.
    docs/ini-tweaks.md.

.DESCRIPTION
    Per run: the copy's process is the one with the most frames in the CSV (the main game sits at 30). Frames
    from 1.5 s into the capture on are the replay (the harness starts PresentMon 1.5 s before it). The replay's
    first 6 s are the level entry (it reloads the gameplay sublevels: two ~1 s frames of its own, then the
    actors starting up); the rest is in-level play.

      avg FPS         over the whole replay
      1% low          1000 / 99th percentile frame time, whole replay
      entry ms        time spent in frames over 16.7 ms during the entry, beyond 16.7 ms each (stall time)
      in-level >25/50/100   frames over 25, 50, 100 ms after the entry
      in-level max    the longest frame after the entry

.EXAMPLE
    .\tools\Summarize-IniTweaks.ps1
    .\tools\Summarize-IniTweaks.ps1 -Tweak gc-quiet,baseline
#>
param([string] $Root = (Join-Path $PSScriptRoot '..\build\initweak'), [string[]] $Tweak, [double] $EntrySeconds = 6)
$ErrorActionPreference = 'Stop'

function Measure-Csv([string] $path) {
    try { $rows = Import-Csv $path } catch { return $null }   # a run still being written
    $groups = @($rows | Group-Object ProcessID | Sort-Object Count -Descending)
    $m = @($groups[0].Group)
    if ($m.Count -lt 1000) { return $null }
    $t0 = [double]$m[0].CPUStartTime + 1500
    # The main game waits at 30 FPS during every run: a stall it shows at the same moment is the machine's
    # (other processes, the compositor), not the tweak's. Its frames over 50 ms, as [start, end] in ms.
    $canary = @(if ($groups.Count -gt 1) { $groups[1].Group | Where-Object { [double]$_.FrameTime -gt 50 } | ForEach-Object { , @(([double]$_.CPUStartTime), ([double]$_.CPUStartTime + [double]$_.FrameTime)) } })
    $shared = { param($start, $len) foreach ($c in $canary) { if ($start -lt $c[1] + 20 -and $start + $len -gt $c[0] - 20) { return $true } }; $false }
    $own50 = 0; $own100 = 0; $ownMax = 0.0; $machine = 0
    $ft = New-Object System.Collections.Generic.List[double]
    $entryStall = 0.0; $o25 = 0; $o50 = 0; $o100 = 0; $max = 0.0
    foreach ($r in $m) {
        $t = [double]$r.CPUStartTime - $t0
        if ($t -lt 0) { continue }
        $f = [double]$r.FrameTime
        $ft.Add($f)
        if ($t -lt $EntrySeconds * 1000) { if ($f -gt 16.7) { $entryStall += $f - 16.7 } }
        else {
            if ($f -gt 25) { $o25++ }; if ($f -gt 50) { $o50++ }; if ($f -gt 100) { $o100++ }; if ($f -gt $max) { $max = $f }
            if ($f -gt 50) {
                if (& $shared ([double]$r.CPUStartTime) $f) { $machine++ }
                else { $own50++; if ($f -gt 100) { $own100++ }; if ($f -gt $ownMax) { $ownMax = $f } }
            }
        }
    }
    $sorted = @($ft | Sort-Object)
    $n = $sorted.Count
    [pscustomobject]@{ avgFps = 1000 * $n / ($ft | Measure-Object -Sum).Sum; low1 = 1000 / $sorted[[int][math]::Floor($n * 0.99)]
        entryMs = $entryStall; o25 = $o25; o50 = $o50; o100 = $o100; maxMs = $max; own50 = $own50; own100 = $own100; ownMax = $ownMax; machine = $machine
        cpu = ($m | ForEach-Object { [double]$_.CPUBusy } | Measure-Object -Average).Average
        gpu = ($m | ForEach-Object { [double]$_.GPUBusy } | Measure-Object -Average).Average }
}
function Format-Spread($g, [string] $p, [int] $digits = 0) {
    $v = @($g | ForEach-Object { $_.$p })
    $mean = ($v | Measure-Object -Average).Average
    if ($v.Count -lt 2) { return "{0:N$digits}" -f $mean }
    "{0:N$digits} ({1:N$digits}-{2:N$digits})" -f $mean, ($v | Measure-Object -Minimum).Minimum, ($v | Measure-Object -Maximum).Maximum
}

$runs = foreach ($d in Get-ChildItem $Root -Directory) {
    $dm = [regex]::Match($d.Name, '^\d{8}_\d{6}_(.+)$')
    if (-not $dm.Success -or $d.Name -like '*-travel') { continue }
    $name = $dm.Groups[1].Value
    if ($Tweak -and $Tweak -notcontains $name) { continue }
    foreach ($f in Get-ChildItem $d.FullName -Filter *.csv) {
        $fm = [regex]::Match($f.Name, '^\d+_(baseline|tweak)\.csv$')
        if (-not $fm.Success) { continue }
        $config = $fm.Groups[1].Value
        $r = Measure-Csv $f.FullName
        if ($r) { $r | Add-Member -PassThru -NotePropertyMembers @{ tweak = $name; config = $config; run = $d.Name } }
    }
}

'| Tweak | config | runs | avg FPS | 1% low | entry stall ms | in-level >25 ms | >50 ms | >100 ms | max ms | own >50 ms | own >100 ms | own max ms | machine stalls | CPU / GPU ms |'
'|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|'
foreach ($t in $runs | Group-Object tweak) {
    foreach ($c in $t.Group | Group-Object config | Sort-Object { $_.Name -ne 'baseline' }) {
        $g = $c.Group
        '| {0} | {1} | {2} | {3} | {4} | {5} | {6} | {7} | {8} | {9} | {10} | {11} | {12} | {13} | {14:N2} / {15:N2} |' -f $t.Name, $c.Name, $g.Count,
            (Format-Spread $g avgFps), (Format-Spread $g low1), (Format-Spread $g entryMs), (Format-Spread $g o25),
            (Format-Spread $g o50), (Format-Spread $g o100), (Format-Spread $g maxMs), (Format-Spread $g own50),
            (Format-Spread $g own100), (Format-Spread $g ownMax), (Format-Spread $g machine),
            ($g | Measure-Object cpu -Average).Average, ($g | Measure-Object gpu -Average).Average
    }
}

# -Workload travel runs: from results.jsonl (their CSVs hold two travels each, not a replay).
$jsonl = Join-Path $Root 'results.jsonl'
$travel = @(if (Test-Path $jsonl) { Get-Content $jsonl | Where-Object { $_ -match '"workload":"travel"' } | ForEach-Object { $_ | ConvertFrom-Json } })
if ($Tweak) { $travel = @($travel | Where-Object { $Tweak -contains $_.tweak }) }
if ($travel.Count) {
    ''
    '| Tweak (travel) | config | runs | there s | own >50 ms after | max ms after | back s | own >50 ms after | max ms after |'
    '|---|---|---|---|---|---|---|---|---|'
    foreach ($t in $travel | Group-Object tweak) {
        foreach ($c in $t.Group | Group-Object config | Sort-Object { $_.Name -ne 'baseline' }) {
            $g = $c.Group
            '| {0} | {1} | {2} | {3} | {4} | {5} | {6} | {7} | {8} |' -f $t.Name, $c.Name, $g.Count, (Format-Spread $g travel1Sec 2),
                (Format-Spread $g after1Own50), (Format-Spread $g after1MaxMs), (Format-Spread $g travel2Sec 2),
                (Format-Spread $g after2Own50), (Format-Spread $g after2MaxMs)
        }
    }
}