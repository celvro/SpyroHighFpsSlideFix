<#
.SYNOPSIS
    Compares two unattended world-tour runs (tools/Tour-Unattended.ps1's build\tour\<stamp>\ folders):
    what is new, what is gone, what got worse or better, and which stops only one of them played.

.DESCRIPTION
    Each tour is judged on its own first, by the very tests its compare reports use, so every guard they
    have holds here too: the repeat pass at the baseline framerate as the stop's own noise floor, the fast
    passes having to agree with each other (spread), two frames of walking as the smallest drift that
    counts, a baseline pass that has to have moved, and the damage-count guard that holds back a stop
    where Spyro was hit a different number of times in different passes (Cupid, docs/findings/
    tour-2026-11.md). Those verdicts come from tools/Compare-Autotest.ps1 -OutCsv and tools/
    Compare-Anims.ps1 -OutCsv (findings-autotest.csv and findings-anims.csv in the tour folder). A tour
    from before those existed has them generated here from its CSVs, once, and kept in its folder.

    Stops are keyed on level + route stop number + script (+ who, for animations), and a stop whose
    target class changed between the runs is a different stop: the route was rebuilt under it.

      NEW       a finding in -New that -Old did not have. "regression?" when -Old measured the stop and
                found it quiet; "newly measured" when -Old could not judge it (no repeat pass, never
                moved).
      GONE      a finding in -Old that -New does not have. "fixed?" only when -New measured it and found
                it quiet; otherwise the category it moved to says why it is not a finding any more (held
                back by a hit, fast passes now disagree, did not play) and it is not evidence of a fix.
      WORSE /   a finding in both whose least convinced fast pass moved by more than the tolerance: the
      BETTER    largest of -Tolerance, -Relative of the old value, and either run's own noise floor.
      ROUTE     stops only one run played, in levels and scripts both runs covered. A level or script
                only one run covered is counted, not listed: that is the run's filter, not the route.

    Compare two runs at the same caps where you can. With different caps the fast passes are different
    framerates, and the report says so above the table.

.PARAMETER Old
    The earlier tour folder. Default: the tour before -New in -TourRoot.

.PARAMETER New
    The later tour folder. Default: the newest tour in -TourRoot that has results.

.PARAMETER TourRoot
    Where the tours are. Default build\tour beside this script.

.PARAMETER Tolerance
    Units the least convinced fast pass has to move by before a finding counts as worse or better.

.PARAMETER Relative
    The same as a share of the old value; the larger of the two wins.

.PARAMETER AnimTolerance
    Percentage points of samples, for the animation findings.

.PARAMETER OutCsv
    Every change as a table. Default: compare-tours.csv in -New.

.PARAMETER Refresh
    Regenerate the verdict CSVs of both tours even if they are there (after a change to the compare
    scripts).

.EXAMPLE
    .\tools\Compare-Tours.ps1

.EXAMPLE
    .\tools\Compare-Tours.ps1 -Old build\tour\20261104_194938 -New build\tour\20261114_140058
#>
param(
    [string] $Old,
    [string] $New,
    [string] $TourRoot = (Join-Path $PSScriptRoot '..\build\tour'),
    [double] $Tolerance = 50,
    [double] $Relative = 0.25,
    [double] $AnimTolerance = 10,
    [int] $Baseline = 30,
    [int] $Top = 40,
    [string] $OutCsv,
    [switch] $Refresh
)

$ErrorActionPreference = 'Stop'

function Test-Tour([string] $dir) {
    foreach ($f in 'findings-autotest.csv', 'findings-anims.csv', 'autotest.csv', 'autotest_anims.csv') {
        if (Test-Path (Join-Path $dir $f)) { return $true }
    }
    return $false
}

# Tour folders are named by their start time, so the name sorts them. A folder with no CSVs is a run that
# never played a stop, and comparing against it would report the whole route as gone.
if (-not $New -or -not $Old) {
    if (-not (Test-Path $TourRoot)) { throw "No tours in $TourRoot; pass -Old and -New." }
    $tours = @(Get-ChildItem $TourRoot -Directory | Where-Object { Test-Tour $_.FullName } |
        Sort-Object Name -Descending)
    if (-not $New) {
        if ($tours.Count -eq 0) { throw "No tour in $TourRoot has results." }
        $New = $tours[0].FullName
    }
    if (-not $Old) {
        $newName = Split-Path (Resolve-Path $New).Path -Leaf
        $before = @($tours | Where-Object { $_.Name -lt $newName })
        if ($before.Count -eq 0) { throw "No tour in $TourRoot before $newName to compare it with." }
        $Old = $before[0].FullName
    }
}
$Old = (Resolve-Path $Old).Path
$New = (Resolve-Path $New).Path
if (-not $OutCsv) { $OutCsv = Join-Path $New 'compare-tours.csv' }
Write-Host "Old: $Old"
Write-Host "New: $New"

# The verdicts of one tour: the compare script's -OutCsv, made now if the tour predates it.
# Returns the rows and, when there are none, why: a tour with no CSV, or one whose compare judged
# nothing (no pass above the baseline, or no baseline pass at all).
function Get-Verdicts([string] $dir, [string] $kind) {
    $file = Join-Path $dir "findings-$kind.csv"
    if ($Refresh -or -not (Test-Path $file)) {
        $source = Join-Path $dir $(if ($kind -eq 'autotest') { 'autotest.csv' } else { 'autotest_anims.csv' })
        if (-not (Test-Path $source)) {
            return [pscustomobject] @{ Rows = @(); Why = "$(Split-Path $dir -Leaf) has no $(Split-Path $source -Leaf)" }
        }
        $script = Join-Path $PSScriptRoot $(if ($kind -eq 'autotest') { 'Compare-Autotest.ps1' } else { 'Compare-Anims.ps1' })
        Write-Host "  judging $source (once; kept as $(Split-Path $file -Leaf))"
        # The report itself is not wanted here, only the table; a large tour takes minutes.
        Remove-Item $file -ErrorAction SilentlyContinue
        try { & $script -Path $source -Baseline $Baseline -OutCsv $file *> $null }
        catch { Write-Host "    could not: $($_.Exception.Message)" }
        # Export-Csv writes nothing at all for no rows; an empty file keeps that verdict from being
        # worked out again next time.
        if (-not (Test-Path $file)) { [IO.File]::WriteAllText($file, '') }
    }
    $rows = @(Import-Csv $file)
    $why = $(if ($rows.Count -eq 0) { "$(Split-Path $dir -Leaf) judged no stop (no pass above $Baseline FPS, or no $Baseline FPS pass)" })
    return [pscustomobject] @{ Rows = $rows; Why = $why }
}

function ConvertTo-Number($v) {
    if ($null -eq $v -or $v -eq '') { return $null }
    return [double] $v
}

# A level or script is covered by a run if it judged any stop in it, whatever the verdict.
function Get-Coverage($rows) {
    $levels = @{}; $scripts = @{}
    foreach ($r in $rows) { $levels[$r.Level] = $true; $scripts[$r.Script] = $true }
    return @{ Levels = $levels; Scripts = $scripts }
}

$changes = [System.Collections.Generic.List[object]]::new()

# One kind of verdict (positions, or animations) from both runs. $who adds the character to the key;
# $ident is the column that names what the stop is about (the target for positions, the character's
# class for animations), which is how a renumbered route is noticed.
function Compare-Kind([string] $kind, $oldRows, $newRows, [string[]] $findCats, [string[]] $quietCats,
                      [double] $tol, [double] $rel, [string] $ident) {
    $keyOf = { param($r) if ($kind -eq 'anims') { "$($r.Level)|$($r.Stop)|$($r.Script)|$($r.Who)" }
                         else { "$($r.Level)|$($r.Stop)|$($r.Script)" } }
    $o = @{}; foreach ($r in $oldRows) { $o[(& $keyOf $r)] = $r }
    $n = @{}; foreach ($r in $newRows) { $n[(& $keyOf $r)] = $r }
    $oc = Get-Coverage $oldRows; $nc = Get-Coverage $newRows
    $uncovered = @{ Old = 0; New = 0 }

    $oldCaps = @($oldRows | ForEach-Object { $_.Caps -split "/" } | Where-Object { $_ } | Sort-Object { [int] $_ } -Unique)
    $newCaps = @($newRows | ForEach-Object { $_.Caps -split "/" } | Where-Object { $_ } | Sort-Object { [int] $_ } -Unique)

    foreach ($k in @($o.Keys) + @($n.Keys) | Sort-Object -Unique) {
        $a = $o[$k]; $b = $n[$k]
        $r = $(if ($a) { $a } else { $b })
        $base = [ordered] @{
            Kind = $kind; Change = ''; Verdict = ''
            Level = $r.Level; Stop = [int] $r.Stop; Script = $r.Script
            Who = $(if ($kind -eq 'anims') { $r.Who } else { '' })
            Target = $r.$ident
            OldCategory = $(if ($a) { $a.Category } else { '' }); NewCategory = $(if ($b) { $b.Category } else { '' })
            OldCaps = $(if ($a) { $a.Caps } else { '' }); NewCaps = $(if ($b) { $b.Caps } else { '' })
            OldFloor = $(if ($a) { ConvertTo-Number $a.Floor }); NewFloor = $(if ($b) { ConvertTo-Number $b.Floor })
            OldLeast = $(if ($a) { ConvertTo-Number $a.Least }); NewLeast = $(if ($b) { ConvertTo-Number $b.Least })
            OldWorst = $(if ($a) { ConvertTo-Number $a.Worst }); NewWorst = $(if ($b) { ConvertTo-Number $b.Worst })
            Delta = $null; Threshold = $null
        }
        if (-not $a -or -not $b) {
            # A stop the other run had no chance to play is its filter, not a route change.
            $other = $(if ($a) { $nc } else { $oc })
            if (-not $other.Levels.ContainsKey($r.Level) -or -not $other.Scripts.ContainsKey($r.Script)) {
                if ($a) { $uncovered.Old++ } else { $uncovered.New++ }
                continue
            }
            $base.Change = 'ROUTE'
            $base.Verdict = $(if ($a) { 'only in old' } else { 'only in new' })
            $changes.Add([pscustomobject] $base)
            continue
        }
        if ($a.$ident -ne $b.$ident) {
            $base.Change = 'ROUTE'
            $base.Verdict = "stop now plays $($b.$ident) (was $($a.$ident))"
            $changes.Add([pscustomobject] $base)
            continue
        }
        $wasF = $findCats -contains $a.Category
        $isF = $findCats -contains $b.Category
        if ($wasF -and $isF) {
            $ol = ConvertTo-Number $a.Least; $nl = ConvertTo-Number $b.Least
            $floor = [math]::Max([double] (ConvertTo-Number $a.Floor), [double] (ConvertTo-Number $b.Floor))
            $thr = [math]::Max([math]::Max($tol, $rel * $ol), $floor)
            $base.Delta = [math]::Round($nl - $ol, 1)
            $base.Threshold = [math]::Round($thr, 1)
            if ($nl - $ol -gt $thr) { $base.Change = 'WORSE' }
            elseif ($ol - $nl -gt $thr) { $base.Change = 'BETTER' }
            else { $base.Change = 'SAME' }
            if ($a.Category -ne $b.Category) { $base.Verdict = "$($a.Category) -> $($b.Category)" }
            $changes.Add([pscustomobject] $base)
        } elseif ($wasF) {
            $base.Change = 'GONE'
            $base.Verdict = $(if ($quietCats -contains $b.Category) { 'fixed?' } else { "not judged: now $($b.Category)" })
            $changes.Add([pscustomobject] $base)
        } elseif ($isF) {
            $base.Change = 'NEW'
            $base.Verdict = $(if ($quietCats -contains $a.Category) { 'regression?' } else { "newly measured (was $($a.Category))" })
            $changes.Add([pscustomobject] $base)
        }
    }
    return [pscustomobject] @{
        OldCaps = $oldCaps -join '/'; NewCaps = $newCaps -join '/'
        OnlyOldLevels = @($oc.Levels.Keys | Where-Object { -not $nc.Levels.ContainsKey($_) } | Sort-Object)
        OnlyNewLevels = @($nc.Levels.Keys | Where-Object { -not $oc.Levels.ContainsKey($_) } | Sort-Object)
        Common = @($oc.Levels.Keys | Where-Object { $nc.Levels.ContainsKey($_) }).Count
        UncoveredOld = $uncovered.Old; UncoveredNew = $uncovered.New
    }
}

function Write-Kind([string] $kind, [string] $title, $summary, [string] $unit) {
    $mine = @($changes | Where-Object { $_.Kind -eq $kind })
    Write-Host ''
    Write-Host "=== $title ==="
    Write-Host ("Levels in both runs: {0}; only in old: {1}; only in new: {2}" -f $summary.Common,
        $(if ($summary.OnlyOldLevels.Count) { ($summary.OnlyOldLevels | Select-Object -First 12) -join ',' } else { '-' }),
        $(if ($summary.OnlyNewLevels.Count) { ($summary.OnlyNewLevels | Select-Object -First 12) -join ',' } else { '-' }))
    if ($summary.UncoveredOld -or $summary.UncoveredNew) {
        Write-Host (("Not compared, because the other run did not cover that level or script: {0} stop(s) " +
            "of old, {1} of new.") -f $summary.UncoveredOld, $summary.UncoveredNew)
    }
    if ($summary.OldCaps -ne $summary.NewCaps) {
        Write-Host (("The fast passes are not the same framerates (old {0}, new {1}): a finding that moved " +
            'may have moved with the cap, not the game.') -f $summary.OldCaps, $summary.NewCaps)
    }
    $cols = 'Level', 'Stop', 'Script'
    if ($kind -eq 'anims') { $cols += 'Who' }
    $cols += 'Target', 'OldCategory', 'NewCategory', 'OldFloor', 'NewFloor', 'OldLeast', 'NewLeast', 'Verdict'
    $sections = @(
        @{ C = 'NEW';    H = "NEW: findings old did not have (by new least, $unit)"; S = { -[double] $_.NewLeast } },
        @{ C = 'GONE';   H = "GONE: findings new no longer has (by old least, $unit)"; S = { -[double] $_.OldLeast } },
        @{ C = 'WORSE';  H = 'WORSE: a finding in both, further from the baseline by more than the tolerance'; S = { -[double] $_.Delta } },
        @{ C = 'BETTER'; H = 'BETTER: a finding in both, closer to the baseline by more than the tolerance'; S = { [double] $_.Delta } }
    )
    $same = @($mine | Where-Object { $_.Change -eq 'SAME' }).Count
    Write-Host ("NEW {0}, GONE {1}, WORSE {2}, BETTER {3}, unchanged {4}, route {5}" -f
        @($mine | Where-Object { $_.Change -eq 'NEW' }).Count, @($mine | Where-Object { $_.Change -eq 'GONE' }).Count,
        @($mine | Where-Object { $_.Change -eq 'WORSE' }).Count, @($mine | Where-Object { $_.Change -eq 'BETTER' }).Count,
        $same, @($mine | Where-Object { $_.Change -eq 'ROUTE' }).Count)
    foreach ($s in $sections) {
        $rows = @($mine | Where-Object { $_.Change -eq $s.C })
        if ($rows.Count -eq 0) { continue }
        Write-Host ''
        Write-Host $s.H
        $c = $cols
        if ($s.C -eq 'WORSE' -or $s.C -eq 'BETTER') { $c = $cols + 'Delta', 'Threshold' }
        $rows | Sort-Object $s.S | Select-Object -First $Top $c | Format-Table -AutoSize -Property $c | Out-String -Width 220 | Write-Host
    }
    $route = @($mine | Where-Object { $_.Change -eq 'ROUTE' })
    if ($route.Count -gt 0) {
        Write-Host ''
        Write-Host ('ROUTE: stops only one run played, in levels and scripts both covered -- the route changed, ' +
            'or that run never got as far as them (a crash, a stall, tourall.stop)')
        foreach ($g in $route | Group-Object Level | Sort-Object Name) {
            $spots = @($g.Group | ForEach-Object {
                $w = $(if ($_.Who) { " $($_.Who)" } else { '' })
                if ($_.Verdict -like 'only in*') { "$($_.Stop) $($_.Script)$w ($($_.Verdict -replace 'only in ', ''))" }
                else { "$($_.Stop) $($_.Script)$w ($($_.Verdict))" } })
            Write-Host ("  {0}: {1}{2}" -f $g.Name, (($spots | Select-Object -First 10) -join ', '),
                $(if ($spots.Count -gt 10) { ", and $($spots.Count - 10) more" } else { '' }))
        }
    }
}

# --- positions ------------------------------------------------------------------------------------
$oldPos = Get-Verdicts $Old 'autotest'
$newPos = Get-Verdicts $New 'autotest'
# --- animations -----------------------------------------------------------------------------------
$oldAnim = Get-Verdicts $Old 'anims'
$newAnim = Get-Verdicts $New 'anims'

# Findings, and what counts as having been measured and found quiet. "granular" is quiet too: it beat
# the floor by less than two frames of walking, which is the harness. A "fought" stop is not quiet: the
# hit decided it, so whether the framerate still moves it is unknown.
$posFind = 'crossed', 'single'
$posQuiet = 'quiet', 'granular'
foreach ($pair in @(
        @{ Kind = 'autotest'; Title = 'Positions and camera (Compare-Autotest verdicts)'; Unit = 'units'
           Old = $oldPos; New = $newPos; Find = $posFind; Quiet = $posQuiet; Tol = $Tolerance; Rel = $Relative; Ident = 'Note' },
        @{ Kind = 'anims'; Title = 'Animations (Compare-Anims verdicts)'; Unit = '% of samples'
           Old = $oldAnim; New = $newAnim; Find = @('finding'); Quiet = @('quiet'); Tol = $AnimTolerance; Rel = 0; Ident = 'Class' })) {
    if ($pair.Old.Why -or $pair.New.Why) {
        Write-Host ''
        Write-Host ("=== {0} === not compared: {1}" -f $pair.Title, ((@($pair.Old.Why, $pair.New.Why) | Where-Object { $_ }) -join '; '))
        continue
    }
    $summary = Compare-Kind $pair.Kind $pair.Old.Rows $pair.New.Rows $pair.Find $pair.Quiet $pair.Tol $pair.Rel $pair.Ident
    Write-Kind $pair.Kind $pair.Title $summary $pair.Unit
}

# Every stop judged in both runs or played in only one, SAME included, so a later look can follow one
# finding across several tours.
if ($changes.Count -gt 0) {
    $changes | Export-Csv -Path $OutCsv -NoTypeInformation -Encoding UTF8
    Write-Host ''
    Write-Host "Every change as a table: $OutCsv"
}
