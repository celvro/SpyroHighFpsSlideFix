<#
.SYNOPSIS
    How much game testing the coordinator got done, per period: busy share, script-seconds and tests per hour,
    load and gap medians, queue waits, time lost to failures, and copies left idle while tests waited.

.DESCRIPTION
    Reads every build\gametest\done\<id>\result.json (docs/gametest.md) and works out, for each period:

      active h        hours with a request queued or running, minus stretches of 5+ min where requests
                      waited and no slot ran anything (coordinator stopped or paused): the time the
                      coordinator could have been testing. Every per-hour figure is per active hour.
      script busy     share of active time with at least one test script running
      script-s/h      script-seconds per active hour (two scripts at once count twice)
      tests/h         tests started per active hour, by kind: ordinary (any slot), high cap (main beside the
                      copies), exclusive (the machine alone)
      load            started -> script start, minus any frozen wait (close, deploy, start, menu, level, settle),
                      median per slot type (main, copy)
      excl gap        between back-to-back exclusive scripts: end of one to the start of the next, when the next
                      was already queued (median)
      queue wait      queued (the id's time) -> started, median and 90th percentile per kind
      lost            slot-minutes of tests that ended crashed, hung, error or timeout; an exclusive one
                      held every slot, so it also counts as machine-minutes
      blocked         copy-minutes a copy slot stood idle while an ordinary request waited: head-of-line
                      blocking (split: while an exclusive script ran, when copies must be idle; otherwise)
      idle, queued    copy-minutes a copy slot stood idle while any request waited (the raw loss, same split;
                      the part outside exclusive scripts is what better scheduling can win back)

    Requests still in queue\ or running\ (beside done\) count as waiting, or as holding their slot, up to now, so a
    period that ends now sees the copies idle behind requests that have no result yet (-NoPending leaves them out).

    -Opportunities adds what the history says about the ideas in docs/gametest.md ("Throughput"): back-to-back
    tests in one slot from the same checkout in the same level (a loaded game could be reused), the share of
    exclusive tests that need main, and repeated scripts.

.PARAMETER From
    Only tests started at or after this time (default: the first result that has scriptStarted).

.PARAMETER To
    Only tests started before this time.

.PARAMETER Split
    Times that cut [From, To) into periods, e.g. -Split '2026-12-13 21:54' compares before and after.

.PARAMETER Hourly
    One period per clock hour instead.

.PARAMETER Opportunities
    Also print the reuse / main-only / repeat analysis.

.PARAMETER DoneDir
    Read results from here (default: the coordinator's build\gametest\done).

.EXAMPLE
    .\tools\Get-TestThroughput.ps1 -From '2026-12-13 18:43' -Split '2026-12-13 21:54' -Opportunities
#>
param(
    [Nullable[datetime]] $From,
    [Nullable[datetime]] $To,
    # Times, or one comma-separated string of them (as powershell -File passes a list).
    [string[]] $Split = @(),
    [switch] $Hourly,
    [switch] $Opportunities,
    [string] $DoneDir,
    # The coordinator's copy slots. Default, per period: the copies its tests ran in, the coordinator's slots its
    # results name (coordinatorSlots, from 2026-12-13 23:15), and the running coordinator's if the period ends after
    # it loaded (a period where the copies ran nothing still had them standing idle).
    [string[]] $Copies,
    [int] $StallMinutes = 5,
    # Leave out requests still queued or running (default: they count as waiting, or holding their slot, up to now).
    [switch] $NoPending,
    # The time pending requests count up to (default: now; the self-test fixes it).
    [Nullable[datetime]] $Now,
    [switch] $PassThru
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"
. "$PSScriptRoot\GameTest.ps1"
if (-not $DoneDir) { $DoneDir = Get-GameTestPath 'done' }
[datetime[]] $Split = @($Split | ForEach-Object { $_ -split ',' } | Where-Object { $_.Trim() } | ForEach-Object { [datetime] $_.Trim() })

$culture = [Globalization.CultureInfo]::InvariantCulture
function Get-QueuedTime([string] $id) {
    if ($id -match '^(\d{8}_\d{6}_\d{3})') { return [datetime]::ParseExact($Matches[1], 'yyyyMMdd_HHmmss_fff', $culture) }
    return $null
}

# ---- every result ----
$tests = New-Object System.Collections.Generic.List[object]
foreach ($d in Get-ChildItem -LiteralPath $DoneDir -Directory) {
    $f = Join-Path $d.FullName 'result.json'
    if (-not (Test-Path -LiteralPath $f)) { continue }
    try { $r = Get-Content -LiteralPath $f -Raw | ConvertFrom-Json } catch { continue }
    if (-not $r.started) { continue }
    $start = [datetime] $r.started
    $end = $start.AddSeconds([double] $r.seconds)
    $queued = Get-QueuedTime $d.Name
    if (-not $queued -or $queued -gt $start) { $queued = $start }
    $scriptStart = if ($r.PSObject.Properties['scriptStarted'] -and $r.scriptStarted) { [datetime] $r.scriptStarted } else { $null }
    $waited = if ($r.PSObject.Properties['waitedFrozen'] -and $r.waitedFrozen -ne $null) { [double] $r.waitedFrozen } else { 0 }
    $kind = if ($r.exclusive) { 'exclusive' } elseif ($r.PSObject.Properties['highCap'] -and $r.highCap) { 'highcap' } else { 'ordinary' }
    $slot = if ($r.PSObject.Properties['slot'] -and $r.slot) { [string] $r.slot } else { 'main' }
    $tests.Add([pscustomobject]@{
        Id = $d.Name; Dir = $d.FullName; Status = [string] $r.status; Kind = $kind; Slot = $slot
        SlotType = $(if ($slot -eq 'main') { 'main' } else { 'copy' })
        Queued = $queued; Start = $start; End = $end; ScriptStart = $scriptStart
        Load = $(if ($scriptStart) { ($scriptStart - $start).TotalSeconds - $waited } else { $null })
        Waited = $waited; Preloaded = [bool]($r.PSObject.Properties['preloaded'] -and $r.preloaded)
        ScriptSec = $(if ($scriptStart) { ($end - $scriptStart).TotalSeconds } else { 0 })
        Seconds = [double] $r.seconds; Checkout = [string] $r.checkout; Script = [string] $r.script
        Worker = [string] $r.worker; Note = [string] $r.note
        CoordCopies = @(if ($r.PSObject.Properties['coordinatorSlots']) { @($r.coordinatorSlots) | Where-Object { $_ -and $_ -ne 'main' } })
    })
}
if (-not $tests.Count) { throw "No results in $DoneDir" }

# ---- requests still waiting or running (queue\ and running\ beside done\), up to now ----
# They have no result yet, so they count only towards the time arrays (waiting, slots busy), not the per-test figures:
# without them a period that ends now misses the copies standing idle behind requests that are still queued.
if (-not $Now) { $Now = Get-Date }
$pending = New-Object System.Collections.Generic.List[object]
if (-not $NoPending) {
    $root = Split-Path -Parent $DoneDir
    $beat = $null
    $beatFile = Join-Path $root 'coordinator.json'
    if (Test-Path -LiteralPath $beatFile) { try { $beat = Get-Content -LiteralPath $beatFile -Raw | ConvertFrom-Json } catch { } }
    foreach ($state in 'queue', 'running') {
        $dir = Join-Path $root $state
        if (-not (Test-Path -LiteralPath $dir)) { continue }
        foreach ($f in Get-ChildItem -LiteralPath $dir -Filter '*.json' -File) {
            try { $r = Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json } catch { continue }
            $id = [IO.Path]::GetFileNameWithoutExtension($f.Name)
            $queued = Get-QueuedTime $id
            if (-not $queued -or $queued -gt $Now) { continue }
            $kind = if ($r.exclusive) { 'exclusive' } elseif ($r.PSObject.Properties['highCap'] -and $r.highCap) { 'highcap' } else { 'ordinary' }
            $start = $null; $scriptStart = $null; $slot = $null
            if ($state -eq 'running') {
                $start = $f.LastWriteTime   # moved into running\ when a slot took it
                if ($start -lt $queued) { $start = $queued }
                $go = "$($f.FullName).go"; $ready = "$($f.FullName).ready"
                if (Test-Path -LiteralPath $go) { $scriptStart = (Get-Item -LiteralPath $go).LastWriteTime }
                elseif ($kind -ne 'exclusive' -and (Test-Path -LiteralPath $ready)) { $scriptStart = (Get-Item -LiteralPath $ready).LastWriteTime }
                if ($beat -and $beat.slots) { $slot = @($beat.slots | Where-Object { $_.current -eq $id } | ForEach-Object name)[0] }
                if (-not $slot) { $slot = 'main' }
            }
            $pending.Add([pscustomobject]@{
                Id = $id; Kind = $kind; Queued = $queued; Start = $start; ScriptStart = $scriptStart; Slot = $slot
                SlotType = $(if ($slot -and $slot -ne 'main') { 'copy' } else { 'main' })
            })
        }
    }
}

if (-not $From) {
    $first = $tests | Where-Object ScriptStart | Sort-Object Start | Select-Object -First 1
    $From = if ($first) { $first.Start } else { ($tests | Sort-Object Start | Select-Object -First 1).Start }
}
if (-not $To) { $To = if ($pending.Count) { $Now } else { ($tests | Measure-Object -Property End -Maximum).Maximum } }

# ---- periods ----
$bounds = New-Object System.Collections.Generic.List[datetime]
$bounds.Add($From)
if ($Hourly) {
    $h = $From.Date.AddHours($From.Hour + 1)
    while ($h -lt $To) { $bounds.Add($h); $h = $h.AddHours(1) }
} else {
    foreach ($s in $Split | Sort-Object) { if ($s -gt $From -and $s -lt $To) { $bounds.Add($s) } }
}
$bounds.Add($To)

$fixedCopies = if ($Copies) { @($Copies | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -ne 'main' }) }
# The running coordinator's copies count for periods after it loaded (result.json does not say which copies an
# earlier coordinator had, so before that only the copies a test ran in count).
$live = Get-GameTestCoordinator
$liveCopies = if ($live -and $live.slots) { @($live.slots | Where-Object { $_.name -ne 'main' } | ForEach-Object name) } else { @() }
$liveSince = if ($live -and $live.loaded) { [datetime] $live.loaded } else { [datetime]::MaxValue }

function Get-Median($xs) {
    $s = @($xs | Where-Object { $_ -ne $null } | ForEach-Object { [double] $_ } | Sort-Object)
    if (-not $s.Count) { return $null }
    if ($s.Count % 2) { return $s[($s.Count - 1) / 2] }
    return ($s[$s.Count / 2 - 1] + $s[$s.Count / 2]) / 2
}
function Get-Pct($xs, [double] $p) {
    $s = @($xs | Where-Object { $_ -ne $null } | ForEach-Object { [double] $_ } | Sort-Object)
    if (-not $s.Count) { return $null }
    return $s[[Math]::Min($s.Count - 1, [int][Math]::Floor($p * $s.Count))]
}

# Adds +v over [a, b) to a per-second difference array that starts at $t0.
function Add-Span([int[]] $diff, [datetime] $t0, [datetime] $a, [datetime] $b, [int] $v = 1) {
    $n = $diff.Length - 1
    $i = [int][Math]::Floor(($a - $t0).TotalSeconds); $j = [int][Math]::Ceiling(($b - $t0).TotalSeconds)
    if ($j -le 0 -or $i -ge $n) { return }
    $i = [Math]::Max(0, $i); $j = [Math]::Min($n, $j)
    if ($j -le $i) { return }
    $diff[$i] += $v; $diff[$j] -= $v
}
function Get-Levels([int[]] $diff) {
    $out = New-Object 'int[]' ($diff.Length - 1); $acc = 0
    for ($k = 0; $k -lt $out.Length; $k++) { $acc += $diff[$k]; $out[$k] = $acc }
    return , $out
}

$periods = for ($p = 0; $p -lt $bounds.Count - 1; $p++) {
    $p0 = $bounds[$p]; $p1 = $bounds[$p + 1]
    $mine = @($tests | Where-Object { $_.Start -ge $p0 -and $_.Start -lt $p1 })
    if (-not $mine.Count) { continue }
    # Time arrays span the period, and run on past its end for tests that started in it.
    $t0 = $p0
    $tEnd = ($mine | Measure-Object -Property End -Maximum).Maximum
    if ($tEnd -lt $p1) { $tEnd = $p1 }
    $n = [int][Math]::Ceiling(($tEnd - $t0).TotalSeconds) + 1
    $copyNames = if ($fixedCopies) { $fixedCopies } else {
        @(@($mine | Where-Object SlotType -eq 'copy' | ForEach-Object Slot) + @($mine | ForEach-Object { $_.CoordCopies }) +
            $(if ($p1 -gt $liveSince) { $liveCopies }) | Where-Object { $_ } | Sort-Object -Unique)
    }
    $slotNames = @(@('main') + $copyNames | Sort-Object -Unique)

    $dDemand = New-Object 'int[]' ($n + 1); $dScript = New-Object 'int[]' ($n + 1); $dAnySlot = New-Object 'int[]' ($n + 1)
    $dOrdWait = New-Object 'int[]' ($n + 1); $dExclScript = New-Object 'int[]' ($n + 1); $dCopyBusy = New-Object 'int[]' ($n + 1)
    $dAnyWait = New-Object 'int[]' ($n + 1)
    # Every test that overlaps the period counts towards its time arrays (a test started just before still
    # holds its slot); only tests started in it count towards the per-test figures.
    foreach ($t in $tests) {
        if ($t.End -le $t0 -or $t.Queued -ge $tEnd) { continue }
        Add-Span $dDemand $t0 $t.Queued $t.End
        Add-Span $dAnySlot $t0 $t.Start $t.End
        if ($t.SlotType -eq 'copy') { Add-Span $dCopyBusy $t0 $t.Start $t.End }
        if ($t.ScriptStart) {
            Add-Span $dScript $t0 $t.ScriptStart $t.End
            if ($t.Kind -eq 'exclusive') { Add-Span $dExclScript $t0 $t.ScriptStart $t.End }
        }
        if ($t.Kind -eq 'ordinary') { Add-Span $dOrdWait $t0 $t.Queued $t.Start }
        Add-Span $dAnyWait $t0 $t.Queued $t.Start
    }
    foreach ($t in $pending) {
        if ($t.Queued -ge $tEnd) { continue }
        Add-Span $dDemand $t0 $t.Queued $Now
        $waitEnd = if ($t.Start) { $t.Start } else { $Now }
        if ($t.Kind -eq 'ordinary') { Add-Span $dOrdWait $t0 $t.Queued $waitEnd }
        Add-Span $dAnyWait $t0 $t.Queued $waitEnd
        if ($t.Start) {
            Add-Span $dAnySlot $t0 $t.Start $Now
            if ($t.SlotType -eq 'copy') { Add-Span $dCopyBusy $t0 $t.Start $Now }
        }
        if ($t.ScriptStart) {
            Add-Span $dScript $t0 $t.ScriptStart $Now
            if ($t.Kind -eq 'exclusive') { Add-Span $dExclScript $t0 $t.ScriptStart $Now }
        }
    }
    $demand = Get-Levels $dDemand; $script = Get-Levels $dScript; $anySlot = Get-Levels $dAnySlot
    $ordWait = Get-Levels $dOrdWait; $exclScript = Get-Levels $dExclScript; $copyBusy = Get-Levels $dCopyBusy
    $anyWait = Get-Levels $dAnyWait

    # Active seconds: demand, minus long stalls (demand but no slot busy for StallMinutes or more).
    $limit = [int][Math]::Floor(($p1 - $t0).TotalSeconds)
    if ($limit -gt $n - 1) { $limit = $n - 1 }
    $active = New-Object 'bool[]' $n
    $k = 0
    while ($k -lt $limit) {
        if ($demand[$k] -gt 0 -and $anySlot[$k] -eq 0) {
            $j = $k; while ($j -lt $limit -and $demand[$j] -gt 0 -and $anySlot[$j] -eq 0) { $j++ }
            if (($j - $k) -lt $StallMinutes * 60) { for ($q = $k; $q -lt $j; $q++) { $active[$q] = $true } }
            $k = $j; continue
        }
        if ($demand[$k] -gt 0) { $active[$k] = $true }
        $k++
    }
    $activeS = 0; $scriptAnyS = 0; $scriptSum = 0; $blockedExcl = 0; $blockedOther = 0; $stallS = 0; $idleQueuedExcl = 0; $idleQueuedOther = 0
    for ($k = 0; $k -lt $limit; $k++) {
        if ($demand[$k] -gt 0 -and $anySlot[$k] -eq 0) { $stallS++ }
        if (-not $active[$k]) { continue }
        $activeS++
        if ($script[$k] -gt 0) { $scriptAnyS++ }
        $scriptSum += $script[$k]
        # Every idle copy while anything at all waits in the queue (the raw loss; some of it unavoidable, e.g. during
        # an exclusive script or while a main-only request waits for main).
        if ($copyNames.Count -and $anyWait[$k] -gt 0) {
            $idleCopies = $copyNames.Count - $copyBusy[$k]
            if ($idleCopies -gt 0) { if ($exclScript[$k] -gt 0) { $idleQueuedExcl += $idleCopies } else { $idleQueuedOther += $idleCopies } }
        }
        if ($copyNames.Count -and $ordWait[$k] -gt 0) {
            $idleCopies = $copyNames.Count - $copyBusy[$k]
            if ($idleCopies -gt 0) {
                $b = [Math]::Min($idleCopies, $ordWait[$k])
                if ($exclScript[$k] -gt 0) { $blockedExcl += $b } else { $blockedOther += $b }
            }
        }
    }
    $activeH = $activeS / 3600.0

    # Back-to-back exclusive scripts.
    $excl = @($mine | Where-Object { $_.Kind -eq 'exclusive' -and $_.ScriptStart } | Sort-Object ScriptStart)
    $gaps = for ($i = 1; $i -lt $excl.Count; $i++) {
        if ($excl[$i].Queued -le $excl[$i - 1].End) { ($excl[$i].ScriptStart - $excl[$i - 1].End).TotalSeconds }
    }
    $bad = @($mine | Where-Object { $_.Status -in 'crashed', 'hung', 'error', 'timeout' })
    $byKind = @{}
    foreach ($kd in 'ordinary', 'highcap', 'exclusive') { $byKind[$kd] = @($mine | Where-Object Kind -eq $kd) }

    [pscustomobject][ordered]@{
        Period          = '{0:MM-dd HH:mm}-{1:HH:mm}' -f $p0, $p1
        From            = $p0; To = $p1
        Slots           = ($slotNames -join ',')
        Tests           = $mine.Count
        ActiveH         = [Math]::Round($activeH, 2)
        StalledMin      = [Math]::Round($stallS / 60.0, 1)
        ScriptBusyPct   = if ($activeS) { [Math]::Round(100.0 * $scriptAnyS / $activeS, 0) } else { $null }
        ScriptSecPerH   = if ($activeH) { [Math]::Round($scriptSum / $activeH, 0) } else { $null }
        TestsPerH       = if ($activeH) { [Math]::Round($mine.Count / $activeH, 1) } else { $null }
        OrdinaryPerH    = if ($activeH) { [Math]::Round($byKind.ordinary.Count / $activeH, 1) } else { $null }
        HighCapPerH     = if ($activeH) { [Math]::Round($byKind.highcap.Count / $activeH, 1) } else { $null }
        ExclusivePerH   = if ($activeH) { [Math]::Round($byKind.exclusive.Count / $activeH, 1) } else { $null }
        PassedPerH      = if ($activeH) { [Math]::Round(@($mine | Where-Object Status -eq 'passed').Count / $activeH, 1) } else { $null }
        LoadMainMed     = Get-Median (@($mine | Where-Object { $_.SlotType -eq 'main' }).Load)
        LoadCopyMed     = Get-Median (@($mine | Where-Object { $_.SlotType -eq 'copy' }).Load)
        ScriptMed       = Get-Median (@($mine | Where-Object ScriptStart).ScriptSec)
        ExclGapMed      = Get-Median $gaps
        ExclGaps        = @($gaps).Count
        WaitOrdMed      = Get-Median (@($byKind.ordinary | ForEach-Object { ($_.Start - $_.Queued).TotalSeconds }))
        WaitOrdP90      = Get-Pct (@($byKind.ordinary | ForEach-Object { ($_.Start - $_.Queued).TotalSeconds })) 0.9
        WaitExclMed     = Get-Median (@($byKind.exclusive | ForEach-Object { ($_.Start - $_.Queued).TotalSeconds }))
        WaitExclP90     = Get-Pct (@($byKind.exclusive | ForEach-Object { ($_.Start - $_.Queued).TotalSeconds })) 0.9
        Failed          = @($mine | Where-Object Status -eq 'failed').Count
        Bad             = $bad.Count
        BadDetail       = (@($bad | Group-Object Status | ForEach-Object { "$($_.Count) $($_.Name)" }) -join ', ')
        LostSlotMin     = [Math]::Round((($bad | Measure-Object -Property Seconds -Sum).Sum) / 60.0, 1)
        LostMachineMin  = [Math]::Round((($bad | Where-Object Kind -eq 'exclusive' | Measure-Object -Property Seconds -Sum).Sum) / 60.0, 1)
        LostPerH        = if ($activeH) { [Math]::Round((($bad | Measure-Object -Property Seconds -Sum).Sum) / 60.0 / $activeH, 1) } else { $null }
        BlockedExclMin  = [Math]::Round($blockedExcl / 60.0, 1)
        BlockedOtherMin = [Math]::Round($blockedOther / 60.0, 1)
        BlockedPerH     = if ($activeH) { [Math]::Round(($blockedExcl + $blockedOther) / 60.0 / $activeH, 1) } else { $null }
        IdleQueuedExclMin  = [Math]::Round($idleQueuedExcl / 60.0, 1)
        IdleQueuedOtherMin = [Math]::Round($idleQueuedOther / 60.0, 1)
        IdleQueuedPerH  = if ($activeH) { [Math]::Round(($idleQueuedExcl + $idleQueuedOther) / 60.0 / $activeH, 1) } else { $null }
        IdleQueuedOtherPerH = if ($activeH) { [Math]::Round($idleQueuedOther / 60.0 / $activeH, 1) } else { $null }
    }
}

if ($PassThru -and -not $Opportunities) { return $periods }

# ---- table: one column per period ----
$rowsSpec = [ordered]@{
    'slots seen'                       = 'Slots'
    'tests'                            = 'Tests'
    'active hours'                     = 'ActiveH'
    'stalled (queue waiting, no slot busy) min' = 'StalledMin'
    'script busy %'                    = 'ScriptBusyPct'
    'script-seconds per hour'          = 'ScriptSecPerH'
    'tests per hour'                   = 'TestsPerH'
    '  ordinary'                       = 'OrdinaryPerH'
    '  high cap'                       = 'HighCapPerH'
    '  exclusive'                      = 'ExclusivePerH'
    '  passed'                         = 'PassedPerH'
    'load, main (median s)'            = 'LoadMainMed'
    'load, copy (median s)'            = 'LoadCopyMed'
    'script (median s)'                = 'ScriptMed'
    'excl back-to-back gap (median s)' = 'ExclGapMed'
    '  gaps counted'                   = 'ExclGaps'
    'queue wait ordinary med/p90 s'    = { param($x) '{0:N0} / {1:N0}' -f $x.WaitOrdMed, $x.WaitOrdP90 }
    'queue wait exclusive med/p90 s'   = { param($x) '{0:N0} / {1:N0}' -f $x.WaitExclMed, $x.WaitExclP90 }
    'failed (script said so)'          = 'Failed'
    'crashed/hung/error/timeout'       = { param($x) "$($x.Bad)$(if ($x.BadDetail) { " ($($x.BadDetail))" })" }
    'lost slot-min (machine-min excl)' = { param($x) '{0} ({1})' -f $x.LostSlotMin, $x.LostMachineMin }
    'lost slot-min per hour'           = 'LostPerH'
    'copies idle, ordinary waiting, min' = { param($x) '{0} excl script + {1} other' -f $x.BlockedExclMin, $x.BlockedOtherMin }
    'blocked copy-min per hour'        = 'BlockedPerH'
    'copies idle, queue non-empty, min' = { param($x) '{0} excl script + {1} other' -f $x.IdleQueuedExclMin, $x.IdleQueuedOtherMin }
    'idle copy-min per hour (queue non-empty)' = { param($x) '{0} ({1} outside excl scripts)' -f $x.IdleQueuedPerH, $x.IdleQueuedOtherPerH }
}
$table = foreach ($label in $rowsSpec.Keys) {
    $row = [ordered]@{ metric = $label }
    foreach ($p in $periods) {
        $spec = $rowsSpec[$label]
        $v = if ($spec -is [scriptblock]) { & $spec $p } else { $p.$spec }
        if ($v -is [double]) { $v = [Math]::Round($v, 1) }
        $row[$p.Period] = $v
    }
    [pscustomobject] $row
}
$table | Format-Table -AutoSize | Out-String -Width 300

if (-not $Opportunities) { return }

# ---- opportunities (docs/gametest.md, "Throughput") ----
$inRange = @($tests | Where-Object { $_.Start -ge $From -and $_.Start -lt $To } | Sort-Object Start)
# The level each launch came back in (the coordinator arms the resume with the request's -Level).
foreach ($t in $inRange) {
    $lvl = $null
    $log = Join-Path $t.Dir 'ue4ss.log'
    if (Test-Path -LiteralPath $log) {
        $m = Select-String -LiteralPath $log -Pattern 'resume: (?:back in|arrived (?:in|at)?) ?(LS\d{3})' | Select-Object -First 1
        if ($m) { $lvl = $m.Matches[0].Groups[1].Value }
    }
    $t | Add-Member -NotePropertyName Level -NotePropertyValue $lvl -Force
}
"Reuse of a loaded game: back-to-back tests in one slot (next started within 60 s of the previous end)"
$pairs = foreach ($slotGroup in $inRange | Group-Object Slot) {
    $s = @($slotGroup.Group | Sort-Object Start)
    for ($i = 1; $i -lt $s.Count; $i++) {
        $a = $s[$i - 1]; $b = $s[$i]
        if (($b.Start - $a.End).TotalSeconds -gt 60) { continue }
        [pscustomobject]@{ Slot = $slotGroup.Name; SameCheckout = ($a.Checkout -eq $b.Checkout); SameLevel = ($a.Level -and $a.Level -eq $b.Level)
            SameGame = ($a.Level -and $b.Level -and $a.Level.Substring(0, 3) -eq $b.Level.Substring(0, 3)); Load = $b.Load; PrevOk = ($a.Status -in 'passed', 'failed') }
    }
}
$pairs = @($pairs)
$sc = @($pairs | Where-Object { $_.SameCheckout -and $_.PrevOk })
"  back-to-back pairs: $($pairs.Count); same checkout (previous ended normally): $($sc.Count) ($([Math]::Round(100.0 * $sc.Count / [Math]::Max(1, $pairs.Count)))%)"
"    of those, same level: $(@($sc | Where-Object SameLevel).Count), same game (travel instead of restart): $(@($sc | Where-Object SameGame).Count)"
$saveable = ($sc | Where-Object { $_.Load -ne $null } | Measure-Object -Property Load -Sum).Sum
"    their loads add up to $([Math]::Round($saveable / 60.0, 1)) slot-min (median $(Get-Median $sc.Load) s)"
""
"Exclusive tests"
$ex = @($inRange | Where-Object Kind -eq 'exclusive')
$exMain = @($ex | Where-Object { $_.Slot -eq 'main' })
"  $($ex.Count) exclusive, $($exMain.Count) ran in main; preloaded $(@($ex | Where-Object Preloaded).Count); frozen wait median $(Get-Median (@($ex | Where-Object Preloaded).Waited)) s"
"  by worker: $((@($ex | Group-Object Worker | Sort-Object Count -Descending | ForEach-Object { "$($_.Name) $($_.Count)" }) -join ', '))"
""
"Repeated scripts (same script file, same checkout)"
$inRange | Group-Object { "$($_.Checkout)|$($_.Script)" } | Where-Object Count -gt 2 | Sort-Object Count -Descending | Select-Object -First 12 |
    ForEach-Object { "  {0,3}x  {1}  ({2})" -f $_.Count, (Split-Path -Leaf ($_.Group[0].Script)), (Split-Path -Leaf $_.Group[0].Checkout) }
""
"Failures in range"
$inRange | Where-Object { $_.Status -in 'crashed', 'hung', 'error', 'timeout' } | ForEach-Object {
    "  {0}  {1,-8} {2,-5} {3,6:N0} s  {4}  {5}" -f $_.Id, $_.Status, $_.Slot, $_.Seconds, (Split-Path -Leaf $_.Script), ($_.Note -replace '\s+', ' ').Substring(0, [Math]::Min(90, ($_.Note -replace '\s+', ' ').Length))
}
if ($PassThru) { return $periods }
