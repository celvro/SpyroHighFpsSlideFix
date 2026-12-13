<#
.SYNOPSIS
    Replays one level replay take at a range of framerate caps and reports, per cap, how far the run
    parts from the 30 FPS run, and the first cap past a threshold. Optionally bisects between caps.

.DESCRIPTION
    Each run goes through the probe's command channel (tools\Invoke-Probe.ps1 replay take=<id> cap=<fps>),
    so the game must be running with the probe and standing in the take's level. Under the game test
    coordinator, queue a script that calls this one (docs\gametest.md); docs\cap-sweep.md has an example.

    Per run it reads the trace the replay wrote (replay_<take>_run<cap>_<stamp>.csv) and works out:
      ran       the framerate the run actually reached (frames / sum of dt). The machine may not reach the
                cap: a "320" that ran at 186 is labelled "320 (ran 186)", and the threshold is given in both.
      gap       largest 3D distance between Spyro in this run and in the reference at the same time
                (reference interpolated at each run frame), and when it first passed 5, 25 and 100 units
      final     the gap at the end of the compared span
      stall     seconds Spyro stood (speed < 20) while the reference was moving (speed > 150)
      npc       largest gap of any other character (the replay's _actors.csv), and how many parted by > 5
    The metric chosen with -Metric decides pass or fail against -Threshold.

    The reference is the 30 FPS run of this sweep (30 is added to -Caps when missing), or the recording
    itself (-Reference Recording). With a 30 FPS run, the report also gives its gap from the recording:
    that is the harness's noise floor, and any cap's gap near it is not a finding.

    Replays are free-run: after the first real difference the runs drift apart for good. So a gap says
    that a cap differs, the "first >25" time says where; -Window limits every number to the first N seconds
    of the take, to judge a bug early in a long take without the drift after it.

.PARAMETER Take
    The take id (Invoke-Probe.ps1 takes LS###, or replay_takes.txt in the probe folder).

.PARAMETER Caps
    The caps to run, in FPS (default 30,60,90,120,144,180,240,320). 0 is uncapped.

.PARAMETER Metric
    What decides pass/fail: Gap (default), Final, Stall or Npc.

.PARAMETER Threshold
    Fail when the metric exceeds this. Default 25 units (Gap, Final, Npc) or 0.2 s (Stall).

.PARAMETER Window
    Compare only the first N seconds of each run (default 0: all of it).

.PARAMETER Repeat
    Runs per cap (default 1). A cap fails when any of its runs fails; the report shows how many did.

.PARAMETER Bisect
    After the sweep, bisect between the highest passing cap below the first failing one and that failing
    cap, until they are -BisectStep FPS apart or -MaxBisect more caps were run.

.PARAMETER Reference
    Run30 (default): the sweep's own 30 FPS run. Recording: the trace recorded with the take.

.PARAMETER Analyze
    Replay nothing: use the newest trace on disk for each cap (works with the game closed).

.PARAMETER FromRuns
    Replay nothing: judge the traces listed in an earlier sweep's runs.csv (or its folder) again, in the same
    order, for example with another -Metric, -Threshold or -Window.

.PARAMETER Actors
    Also run tools\Compare-ReplayActors.ps1 for each cap against the reference, into the output folder.

.PARAMETER Timeout
    Seconds one replay may take (default 900).

.PARAMETER Out
    Output folder (default build\capsweep\<take>_<stamp>): report.txt and runs.csv.

.EXAMPLE
    tools\Sweep-ReplayCaps.ps1 -Take LS224_20261212_210309 -Window 4 -Metric Stall -Bisect

.EXAMPLE
    tools\Sweep-ReplayCaps.ps1 -Take LS224_20261212_210309 -Caps 30,120,0 -Analyze
#>
param(
    [Parameter(Mandatory)] [string] $Take,
    [int[]] $Caps = @(30, 60, 90, 120, 144, 180, 240, 320),
    [ValidateSet('Gap', 'Final', 'Stall', 'Npc')] [string] $Metric = 'Gap',
    [double] $Threshold = -1,
    [double] $Window = 0,
    [int] $Repeat = 1,
    [switch] $Bisect,
    [int] $BisectStep = 10,
    [int] $MaxBisect = 4,
    [ValidateSet('Run30', 'Recording')] [string] $Reference = 'Run30',
    [switch] $Analyze,
    [string] $FromRuns,
    [switch] $Actors,
    [int] $Timeout = 900,
    [string] $Out
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"
$inv = [Globalization.CultureInfo]::InvariantCulture
if ($Threshold -lt 0) { $Threshold = if ($Metric -eq 'Stall') { 0.2 } else { 25 } }
$unit = if ($Metric -eq 'Stall') { 's' } else { 'u' }
$horizon = if ($Window -gt 0) { $Window } else { [double]::MaxValue }

if (-not $Out) { $Out = Join-Path $BuildDir ("capsweep\{0}_{1}" -f $Take, (Get-Date -Format 'yyyyMMdd_HHmmss')) }
New-Item -ItemType Directory -Force $Out | Out-Null
$report = [Collections.Generic.List[string]]::new()
function Say([string] $line) { Write-Output $line; $report.Add($line) }

# Uncapped (0) sorts above every cap.
function Get-CapKey([int] $cap) { if ($cap -le 0) { [int]::MaxValue } else { $cap } }
function Get-CapLabel($r) {
    $name = if ($r.cap -le 0) { 'uncapped' } else { "$($r.cap)" }
    if ($r.ran -gt 0 -and ($r.cap -le 0 -or $r.ran -lt 0.95 * $r.cap)) { "$name (ran $([Math]::Round($r.ran)))" } else { $name }
}

# ---------------------------------------------------------------- traces

# t, x, y, z, speed, dt from a replay trace (t,dt,x,y,z,yaw,vx,vy,vz,speed,...). Opened shared: the game
# may still hold the file.
function Read-Trace([string] $path) {
    $tr = @{ t = [Collections.Generic.List[double]]::new(); x = [Collections.Generic.List[double]]::new()
             y = [Collections.Generic.List[double]]::new(); z = [Collections.Generic.List[double]]::new()
             s = [Collections.Generic.List[double]]::new(); dt = [Collections.Generic.List[double]]::new() }
    $fs = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite')
    $reader = New-Object IO.StreamReader($fs)
    try {
        $null = $reader.ReadLine() # header
        while ($null -ne ($line = $reader.ReadLine())) {
            $c = $line.Split(',', 11)
            if ($c.Count -lt 10) { continue }
            $tr.t.Add([double]::Parse($c[0], $inv)); $tr.dt.Add([double]::Parse($c[1], $inv))
            $tr.x.Add([double]::Parse($c[2], $inv)); $tr.y.Add([double]::Parse($c[3], $inv))
            $tr.z.Add([double]::Parse($c[4], $inv)); $tr.s.Add([double]::Parse($c[9], $inv))
        }
    } finally { $reader.Close() }
    $tr
}

# The framerate a run reached: frames over the time they took. Rows before the first input (the settle)
# are part of the trace too and run at the same cap.
function Get-Pace($tr) {
    $sum = 0.0; $worst = 0.0
    foreach ($d in $tr.dt) { $sum += $d; if ($d -gt $worst) { $worst = $d } }
    if ($sum -le 0) { return @{ ran = 0; med = 0; worst = 0 } }
    $sorted = [double[]] $tr.dt.ToArray(); [Array]::Sort($sorted)
    $mid = $sorted[[int][Math]::Floor($sorted.Length / 2)]
    @{ ran = $tr.dt.Count / $sum; med = $(if ($mid -gt 0) { 1 / $mid } else { 0 }); worst = $worst }
}
function Get-Ran($tr) { (Get-Pace $tr).ran }

# Spyro in `run` against `ref` at the same time, ref interpolated at every run frame up to the horizon.
function Compare-Trace($ref, $run) {
    $res = [ordered]@{ gap = 0.0; gapAt = $null; first5 = $null; first25 = $null; first100 = $null; final = 0.0; stall = 0.0; stallAt = $null; span = 0.0; short = $false; length = 0.0 }
    $end = [Math]::Min([Math]::Min($ref.t[$ref.t.Count - 1], $run.t[$run.t.Count - 1]), $horizon)
    $j = 0
    for ($i = 0; $i -lt $run.t.Count; $i++) {
        $t = $run.t[$i]
        if ($t -gt $end) { break }
        while ($j + 1 -lt $ref.t.Count - 1 -and $ref.t[$j + 1] -le $t) { $j++ }
        $t0 = $ref.t[$j]; $t1 = $ref.t[$j + 1]
        $f = if ($t1 -gt $t0) { [Math]::Min(1, [Math]::Max(0, ($t - $t0) / ($t1 - $t0))) } else { 0 }
        $rx = $ref.x[$j] + ($ref.x[$j + 1] - $ref.x[$j]) * $f
        $ry = $ref.y[$j] + ($ref.y[$j + 1] - $ref.y[$j]) * $f
        $rz = $ref.z[$j] + ($ref.z[$j + 1] - $ref.z[$j]) * $f
        $rs = $ref.s[$j] + ($ref.s[$j + 1] - $ref.s[$j]) * $f
        $dx = $run.x[$i] - $rx; $dy = $run.y[$i] - $ry; $dz = $run.z[$i] - $rz
        $g = [Math]::Sqrt($dx * $dx + $dy * $dy + $dz * $dz)
        if ($g -gt $res.gap) { $res.gap = $g; $res.gapAt = $t }
        if ($null -eq $res.first5 -and $g -gt 5) { $res.first5 = $t }
        if ($null -eq $res.first25 -and $g -gt 25) { $res.first25 = $t }
        if ($null -eq $res.first100 -and $g -gt 100) { $res.first100 = $t }
        if ($run.s[$i] -lt 20 -and $rs -gt 150) { $res.stall += $run.dt[$i]; if ($null -eq $res.stallAt) { $res.stallAt = $t } }
        $res.final = $g; $res.span = $t
    }
    $res.short = $run.t[$run.t.Count - 1] -lt [Math]::Min($ref.t[$ref.t.Count - 1], $horizon) - 0.5
    $res.length = $run.t[$run.t.Count - 1]
    $res
}

# Every other character: name -> @{ t; x; y; z } from a replay's _actors.csv (lib/actortrace.lua).
function Read-Actors([string] $path) {
    $actors = @{}
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $fs = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite')
    $reader = New-Object IO.StreamReader($fs)
    try {
        while ($null -ne ($line = $reader.ReadLine())) {
            if ($line.StartsWith('# actor,')) {
                $p = $line.Split(',')
                $actors[$p[1]] = @{ class = $p[2]; t = [Collections.Generic.List[double]]::new(); x = [Collections.Generic.List[double]]::new()
                                    y = [Collections.Generic.List[double]]::new(); z = [Collections.Generic.List[double]]::new() }
                continue
            }
            if ($line.Length -eq 0 -or $line[0] -eq 't' -or $line[0] -eq '#') { continue }
            $c = $line.Split(',', 6)
            $a = $actors[$c[1]]
            if (-not $a) { continue }
            $a.t.Add([double]::Parse($c[0], $inv)); $a.x.Add([double]::Parse($c[2], $inv))
            $a.y.Add([double]::Parse($c[3], $inv)); $a.z.Add([double]::Parse($c[4], $inv))
        }
    } finally { $reader.Close() }
    $actors
}

# Largest gap of any character present in both, the run interpolated at each reference sample.
function Compare-Actors($refActors, $runActors) {
    $res = @{ gap = 0.0; who = ''; parted = 0; count = 0 }
    if (-not $refActors -or -not $runActors) { return $null }
    foreach ($name in $refActors.Keys) {
        $a = $refActors[$name]; $b = $runActors[$name]
        if (-not $b -or $a.t.Count -eq 0 -or $b.t.Count -lt 2) { continue }
        $res.count++
        $worst = 0.0; $j = 0
        $end = [Math]::Min($b.t[$b.t.Count - 1], $horizon)
        for ($i = 0; $i -lt $a.t.Count; $i++) {
            $t = $a.t[$i]
            if ($t -lt $b.t[0]) { continue }
            if ($t -gt $end) { break }
            while ($j + 1 -lt $b.t.Count - 1 -and $b.t[$j + 1] -le $t) { $j++ }
            $t0 = $b.t[$j]; $t1 = $b.t[$j + 1]
            $f = if ($t1 -gt $t0) { [Math]::Min(1, [Math]::Max(0, ($t - $t0) / ($t1 - $t0))) } else { 0 }
            $dx = $a.x[$i] - ($b.x[$j] + ($b.x[$j + 1] - $b.x[$j]) * $f)
            $dy = $a.y[$i] - ($b.y[$j] + ($b.y[$j + 1] - $b.y[$j]) * $f)
            $dz = $a.z[$i] - ($b.z[$j] + ($b.z[$j + 1] - $b.z[$j]) * $f)
            $g = [Math]::Sqrt($dx * $dx + $dy * $dy + $dz * $dz)
            if ($g -gt $worst) { $worst = $g }
        }
        if ($worst -gt 5) { $res.parted++ }
        if ($worst -gt $res.gap) { $res.gap = $worst; $res.who = "$name ($($a.class))" }
    }
    $res
}

function Get-ActorsPath([string] $trace) { $trace -replace '\.csv$', '_actors.csv' }

# ---------------------------------------------------------------- runs

$used = @{} # traces already taken by an -Analyze run, so -Repeat picks older ones

function Invoke-Run([int] $cap) {
    if ($FromRuns) {
        $row = $fromRows | Where-Object { [int]$_.cap -eq $cap -and -not $used[$_.trace] } | Select-Object -First 1
        if (-not $row) { return @{ cap = $cap; error = "no more runs at cap $cap in $FromRuns" } }
        $used[$row.trace] = $true
        if ($row.error) { return @{ cap = $cap; error = $row.error } }
        return @{ cap = $cap; trace = $row.trace; reason = $row.reason }
    }
    if ($Analyze) {
        $found = @(Get-ChildItem $ProbeDir -Filter "replay_${Take}_run${cap}_*.csv" |
            Where-Object { $_.Name -notmatch '_actors\.csv$' -and -not $used[$_.FullName] } | Sort-Object LastWriteTime -Descending)
        if ($found.Count -eq 0) { return @{ cap = $cap; error = "no trace of $Take at cap $cap in $ProbeDir" } }
        $used[$found[0].FullName] = $true
        return @{ cap = $cap; trace = $found[0].FullName; reason = 'on disk' }
    }
    Write-Host ("  replaying {0} at cap {1} ..." -f $Take, $(if ($cap -le 0) { 'uncapped' } else { $cap }))
    $answer = & "$PSScriptRoot\Invoke-Probe.ps1" "replay take=$Take cap=$cap" -Timeout $Timeout -Quiet 2>&1 | Out-String
    $code = $LASTEXITCODE
    $trace = if ($answer -match 'trace=(.+?)\s*$') { $Matches[1].Trim() } else { $null }
    $reason = if ($answer -match 'cap=\S+\s+(.+?)\s+after') { $Matches[1] } else { $answer.Trim() }
    if ($code -ne 0 -and -not ($trace -and (Test-Path -LiteralPath $trace))) {
        return @{ cap = $cap; error = "replay failed (exit $code): $($answer.Trim())" }
    }
    @{ cap = $cap; trace = $trace; reason = $reason }
}

$fromRows = $null
if ($FromRuns) {
    if (Test-Path -LiteralPath $FromRuns -PathType Container) { $FromRuns = Join-Path $FromRuns 'runs.csv' }
    $fromRows = @(Import-Csv -LiteralPath $FromRuns)
    $Analyze = $true # no new runs, no bisect
}
$refTrace = $null; $refActors = $null; $refRan = 30
if ($Reference -eq 'Recording') {
    $path = Join-Path $ProbeDir "replay_${Take}_ref.csv"
    if (-not (Test-Path -LiteralPath $path)) { throw "no recording trace for $Take ($path)" }
    $refTrace = Read-Trace $path
    $refRan = Get-Ran $refTrace
    $refActors = Read-Actors (Join-Path $ProbeDir "replay_${Take}_ref_actors.csv")
}

$results = [Collections.Generic.List[object]]::new()
function Measure-Run($run) {
    $r = [ordered]@{ cap = $run.cap; trace = $run.trace; reason = $run.reason; error = $run.error; ran = 0.0
                     gap = $null; gapAt = $null; first5 = $null; first25 = $null; first100 = $null; final = $null; stall = $null
                     npc = $null; npcWho = ''; npcParted = $null; value = $null; fail = $false; span = 0.0 }
    if ($run.error) { $r.fail = $true; return $r }
    $tr = Read-Trace $run.trace
    $pace = Get-Pace $tr
    $r.ran = $pace.ran; $r.med = $pace.med; $r.worstMs = $pace.worst * 1000
    if (-not $script:refTrace) { # the first 30 FPS run is the reference
        $script:refTrace = $tr; $script:refRan = $r.ran
        $script:refActors = Read-Actors (Get-ActorsPath $run.trace)
        $script:refPath = $run.trace
    }
    $c = Compare-Trace $script:refTrace $tr
    foreach ($k in $c.Keys) { $r[$k] = $c[$k] }
    $na = Compare-Actors $script:refActors (Read-Actors (Get-ActorsPath $run.trace))
    if ($na) { $r.npc = $na.gap; $r.npcWho = $na.who; $r.npcParted = $na.parted }
    $r.value = switch ($Metric) { 'Gap' { $r.gap } 'Final' { $r.final } 'Stall' { $r.stall } 'Npc' { $r.npc } }
    $r.fail = ($null -ne $r.value) -and $r.value -gt $Threshold
    if ($run.reason -and $run.reason -notin @('completed', 'on disk')) { $r.fail = $true }
    if ($Actors -and $run.trace -ne $script:refPath -and (Test-Path -LiteralPath (Get-ActorsPath $run.trace))) {
        $refA = if ($Reference -eq 'Recording') { Join-Path $ProbeDir "replay_${Take}_ref_actors.csv" } else { Get-ActorsPath $script:refPath }
        $name = Join-Path $Out ("actors_cap{0}_{1}.txt" -f $run.cap, (Split-Path -Leaf $run.trace).Split('_')[-1].Replace('.csv', ''))
        try { & "$PSScriptRoot\Compare-ReplayActors.ps1" -Take $Take -Reference $refA -Run (Get-ActorsPath $run.trace) -Out $name | Out-Null }
        catch { Write-Warning "Compare-ReplayActors failed for cap $($run.cap): $_" }
    }
    $r
}

function Invoke-Cap([int] $cap) {
    $n = if ($FromRuns) { @($fromRows | Where-Object { [int]$_.cap -eq $cap }).Count } else { $Repeat }
    for ($k = 0; $k -lt $n; $k++) {
        $r = Measure-Run (Invoke-Run $cap)
        $r.seq = $results.Count
        $results.Add([pscustomobject] $r)
        $v = if ($null -ne $r.value) { '{0:N2}{1}' -f $r.value, $unit } else { '-' }
        Write-Host ("    {0}: {1} {2}{3}" -f (Get-CapLabel $r), $Metric.ToLower(), $v, $(if ($r.error) { " ERROR $($r.error)" } elseif ($r.fail) { ' FAIL' } else { '' }))
    }
}

# The 30 FPS run first: it is the reference.
if ($FromRuns) { $Caps = @($fromRows | ForEach-Object { [int]$_.cap }) }
$order = @($Caps | Sort-Object { Get-CapKey $_ } -Unique)
if ($Reference -eq 'Run30') { $order = @(30) + @($order | Where-Object { $_ -ne 30 }) }
Write-Host "Sweeping $Take at $($order -join ', ') ($Metric > $Threshold$unit fails)"
foreach ($cap in $order) { Invoke-Cap $cap }

# Pass/fail per cap: a cap fails when any of its runs fails.
function Get-CapSummary {
    $results | Where-Object { -not $_.error } | Group-Object cap | ForEach-Object {
        $runs = @($_.Group)
        $worst = $runs | Sort-Object { if ($null -ne $_.value) { $_.value } else { [double]::MaxValue } } -Descending | Select-Object -First 1
        [pscustomobject] @{ cap = [int]$_.Name; key = Get-CapKey ([int]$_.Name); fails = @($runs | Where-Object fail).Count; runs = $runs.Count
                            ran = ($runs | Measure-Object ran -Average).Average; worst = $worst }
    } | Sort-Object key
}
function Find-Threshold {
    $caps = @(Get-CapSummary)
    $firstFail = $caps | Where-Object { $_.fails -gt 0 -and $_.cap -ne 30 } | Select-Object -First 1
    $lastPass = if ($firstFail) { $caps | Where-Object { $_.key -lt $firstFail.key -and $_.fails -eq 0 } | Select-Object -Last 1 } else { $null }
    @{ caps = $caps; firstFail = $firstFail; lastPass = $lastPass }
}

if ($Bisect -and $Analyze) { Write-Warning '-Bisect needs new runs; ignored with -Analyze' }
if ($Bisect -and -not $Analyze) {
    $done = 0
    while ($done -lt $MaxBisect) {
        $th = Find-Threshold
        if (-not $th.firstFail -or -not $th.lastPass) { break }
        # Bisect in the framerates actually reached: a cap above what the machine reaches runs at the same rate.
        $hi = if ($th.firstFail.cap -le 0 -or $th.firstFail.ran -lt 0.95 * $th.firstFail.cap) { [int][Math]::Floor($th.firstFail.ran) } else { $th.firstFail.cap }
        $lo = $th.lastPass.cap
        if ($hi - $lo -le $BisectStep) { break }
        $mid = [int][Math]::Round(($lo + $hi) / 2)
        if (@($results | Where-Object cap -eq $mid).Count -gt 0) { break }
        Write-Host "  bisecting: $lo passes, $hi fails, trying $mid"
        Invoke-Cap $mid
        $done++
    }
}

# ---------------------------------------------------------------- report

function Fmt($v, [string] $f = '{0:N1}') { if ($null -eq $v) { '-' } else { $f -f $v } }
$th = Find-Threshold
Say "Cap sweep of $Take ($(Get-Date -Format 'yyyy-MM-dd HH:mm'))"
Say ("Reference: {0}, ran {1:N0} FPS{2}" -f $(if ($Reference -eq 'Recording') { 'the recording' } else { 'the 30 FPS run' }), $refRan,
    $(if ($Window -gt 0) { "; first $Window s only" } else { '' }))
Say "Metric: $Metric, fails above $Threshold$unit. Gaps in units (time-aligned), times in seconds into the take. med: median FPS, worst: longest frame."
if ($Reference -eq 'Run30') {
    $rec = Join-Path $ProbeDir "replay_${Take}_ref.csv"
    if ($script:refTrace -and (Test-Path -LiteralPath $rec)) {
        $noise = Compare-Trace (Read-Trace $rec) $script:refTrace
        Say ("Noise floor (the 30 FPS run against the recording): gap {0:N2} at {1}, final {2:N2}" -f $noise.gap, (Fmt $noise.gapAt '{0:N2}'), $noise.final)
    }
}
Say ''
Say ('{0,-18} {1,5} {2,6} {3,8} {4,6} {5,6} {6,6} {7,6} {8,8} {9,6} {10,6} {11,8} {12,6}  {13}' -f 'cap', 'med', 'worst', 'gap', 'at', '>5', '>25', '>100', 'final', 'stall', 'from', 'npc', 'parted', 'result')
foreach ($r in ($results | Sort-Object { Get-CapKey $_.cap }, seq)) {
    $verdict = if ($r.error) { "ERROR: $($r.error)" } elseif ($r.fail) { 'FAIL' } else { 'pass' }
    if ($r.reason -and $r.reason -notin @('completed', 'on disk') -and -not $r.error) { $verdict += " ($($r.reason))" }
    if ($r.short) { $verdict += (" (trace ends at {0:N1} s)" -f $r.length) }
    Say ('{0,-18} {1,5} {2,6} {3,8} {4,6} {5,6} {6,6} {7,6} {8,8} {9,6} {10,6} {11,8} {12,6}  {13}' -f (Get-CapLabel $r), (Fmt $r.med '{0:N0}'), (Fmt $r.worstMs '{0:N0}ms'),
        (Fmt $r.gap), (Fmt $r.gapAt '{0:N2}'), (Fmt $r.first5 '{0:N2}'), (Fmt $r.first25 '{0:N2}'), (Fmt $r.first100 '{0:N2}'), (Fmt $r.final),
        (Fmt $r.stall '{0:N2}'), (Fmt $r.stallAt '{0:N2}'),
        (Fmt $r.npc), (Fmt $r.npcParted '{0}'), $verdict)
}
Say ''
if ($th.firstFail) {
    $ff = $th.firstFail.worst
    $line = "THRESHOLD: first failing cap $(Get-CapLabel $ff) ($($th.firstFail.fails)/$($th.firstFail.runs) runs, $Metric $(Fmt $ff.value '{0:N2}')$unit)"
    if ($th.lastPass) { $line += "; highest passing cap below it $(Get-CapLabel $th.lastPass.worst)" } else { $line += '; no passing cap below it' }
    Say $line
    $later = @($th.caps | Where-Object { $_.key -gt $th.firstFail.key -and $_.fails -eq 0 })
    if ($later.Count -gt 0) { Say "  note: passes again at $(($later | ForEach-Object { Get-CapLabel $_.worst }) -join ', ') - not a clean threshold (flaky, or a window)" }
} else {
    Say "THRESHOLD: none - every cap within $Threshold$unit"
}
$top = ($results | Where-Object { $_.ran -gt 0 } | Measure-Object ran -Maximum).Maximum
if ($top) { Say ("Highest framerate reached: {0:N0} FPS" -f $top) }

$report | Set-Content -Encoding utf8 (Join-Path $Out 'report.txt')
$results | Select-Object cap, ran, med, worstMs, reason, gap, gapAt, first5, first25, first100, final, stall, stallAt, npc, npcParted, npcWho, value, fail, error, trace |
    Export-Csv -NoTypeInformation -Encoding utf8 (Join-Path $Out 'runs.csv')
Write-Output "Report: $(Join-Path $Out 'report.txt')"
