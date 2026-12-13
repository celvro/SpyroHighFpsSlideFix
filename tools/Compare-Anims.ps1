<#
.SYNOPSIS
    Compares what the characters were animating in each framerate pass of a scripted tour
    (the probe's autotest_anims_<stamp>.csv).

.DESCRIPTION
    Every pass plays the same input script from the same teleport, so at each sample time the played
    character and the character the stop was recorded in front of should be in the same animation, the
    same distance into it, and in the same enemy state as they were at 30 FPS. This joins the passes on
    (stop, t, who) and reports, per stop and character, how often that is not the case.

    Columns: Differ is the share of samples playing an animation the baseline was not playing at that
    sample or either side of it; Shift is the share that played the baseline's animation one sample early
    or late, which is a timing difference rather than a different animation; State is the share of samples
    in a different enemy state; Drift is the largest difference in how far into the montage they were
    while both played the same one, over the largest distance between where that character had moved to.
    Stop is the level and the route stop number, and stops are listed worst first.

    A live level is not a controlled test: enemies wander, Spyro is knocked about, and a target that
    strolled off gives a large move distance with nothing wrong. Read this as a screen for stops worth
    looking at (and re-running), not as a verdict; tools/Compare-Animtest.ps1 is the controlled measurement.

.PARAMETER OutCsv
    Also write one row per stop and character (level, stop, script, who) with its category -- finding,
    quiet (inside the repeat passs own share) or unmeasured (no repeat pass) -- and the shares behind
    it. tools/Compare-Tours.ps1 reads it to compare two tours without parsing this report.

.PARAMETER Path
    The CSVs, wildcards allowed. Without it, the newest autotest_anims_*.csv in the deployed probe
    folder. A whole run is several files, one per game segment: pass them all.

.EXAMPLE
    .\tools\Compare-Anims.ps1 -Who target

.EXAMPLE
    .\tools\Compare-Anims.ps1 -Path "...\SpyroFpsProbe\autotest_anims_*.csv"
#>
param(
    [string[]] $Path,
    [ValidateSet('both', 'player', 'target')]
    [string] $Who = 'both',
    [double] $PosTolerance = 0.05,
    [double] $MoveTolerance = 10,
    [int] $Baseline = 30,
    [int] $Top = 40,
    [string] $OutCsv
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"

# A run is split across files: each restart stamps a new CSV (and runs before 2026-09-22 split at each game,
# when a restart was the only way from one game into the next; tools/worldtour/). Stop numbers are the
# route's own in every segment, so several files join into one comparison.
if (-not $Path) {
    $probeDir = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\Mods\SpyroFpsProbe'
    $newest = Get-ChildItem (Join-Path $probeDir 'autotest_anims_*.csv') -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $newest) { throw "No autotest_anims_*.csv in $probeDir; pass -Path." }
    $Path = @($newest.FullName)
}
$files = @($Path | ForEach-Object { Get-ChildItem $_ -ErrorAction Stop } | Select-Object -ExpandProperty FullName -Unique)
Write-Host "Reading $($files.Count) file(s):"
foreach ($f in $files) { Write-Host "  $f" }

$rows = @($files | ForEach-Object { Import-Csv $_ })
if ($Who -ne 'both') { $rows = $rows | Where-Object { $_.who -eq $Who } }
# The cap is not an identity: a run asked for caps=30,30,60,160 has two passes that both say 30, and the
# second is the point -- it is what a stop does against ITSELF, the noise floor every other pass has to
# beat to be a finding. The `pass` column tells them apart; a CSV from before that column existed
# (2026-11-04) has one pass per cap, so the cap stands in for it.
if ($null -eq $rows[0].PSObject.Properties['pass']) {
    Write-Host 'This CSV has no pass column (written before 2026-11-04); treating each cap as one pass.'
    foreach ($r in $rows) { Add-Member -InputObject $r -NotePropertyName pass -NotePropertyValue $r.cap -Force }
}
$passCap = @{}
foreach ($g in $rows | Group-Object pass) { $passCap[$g.Name] = [int] $g.Group[0].cap }
$ordered = @($passCap.Keys | Sort-Object { [int] $_ })
$basePass = @($ordered | Where-Object { $passCap[$_] -eq $Baseline } | Select-Object -First 1)
if ($basePass.Count -eq 0) {
    throw "No $Baseline FPS pass in this run (passes: $(($ordered | ForEach-Object { "$_=$($passCap[$_])" }) -join ', '))."
}
$basePass = $basePass[0]
Write-Host ("Passes: {0}; baseline is pass {1} at {2} FPS; characters: {3}" -f `
    (($ordered | ForEach-Object { "$_=$($passCap[$_])FPS" }) -join ', '), $basePass, $Baseline, $Who)

# A stop that is retried writes its samples twice: the recovery for a conversation that will not close
# loads the level and plays the stop again, and the abandoned attempt is already in the CSV. Keep the
# last of each (cap, stop, script, t, who), which is the attempt that ran to the end. Mixing two separate runs
# of the same stops collapses the same way, so pass one file per stop range if that is what you have.
$byKey = [ordered] @{}
$dupes = 0
foreach ($r in $rows) {
    $key = "$($r.pass)|$($r.stop)|$($r.script)|$($r.t)|$($r.who)"
    if ($byKey.Contains($key)) { $dupes++ }
    $byKey[$key] = $r
}
if ($dupes -gt 0) {
    Write-Host ("Dropped {0} samples of abandoned attempts (a stop retried after a level reload writes twice)." -f $dupes)
    $rows = @($byKey.Values)
}
# A montage played through a slot rather than from an asset is a runtime object named AnimMontage_<n>,
# where n is a counter that keeps climbing for as long as the game is running. The 30 FPS pass got
# AnimMontage_0..9 and the 320 pass AnimMontage_33..41 for the same NPC dialogue, so comparing the names
# marked every one of those samples as a different animation. The counter is not an identity: all of them
# compare as one token, and how far into it they were still tells them apart.
function Get-MontageKey($name) {
    if ($name -match '^AnimMontage_\d+$') { return '(dynamic)' }
    return $name
}
foreach ($r in $rows) { $r.montage = Get-MontageKey $r.montage }

# A looping montage is at a different point in its loop in each pass, because the character started
# looping at a different moment: 484 of 1398 montage runs in the Spyro 2 segment wrapped, and comparing
# their positions said a box turtle idle was 10 seconds apart when nothing was wrong. What is worth
# comparing for those is how fast the position advances, so each run keeps the median step it made
# between samples, and runs that wrapped are timed by that instead of by where they happened to be.
$runs = @{}
foreach ($r in $rows) {
    if ($r.montage -eq '' -or $r.montage -eq '(dynamic)') { continue }
    $k = "$($r.pass)|$($r.stop)|$($r.script)|$($r.who)|$($r.montage)"
    if (-not $runs.ContainsKey($k)) { $runs[$k] = [pscustomobject]@{ Last = $null; Steps = [System.Collections.Generic.List[double]]::new(); Looped = $false } }
    $run = $runs[$k]
    $pos = [double] $r.montagePos
    if ($null -ne $run.Last) {
        $step = $pos - $run.Last
        if ($step -lt -0.001) { $run.Looped = $true } elseif ($step -ge 0) { $run.Steps.Add($step) }
    }
    $run.Last = $pos
}
function Get-Advance($key) {
    $run = $runs[$key]
    if (-not $run -or $run.Steps.Count -lt 5) { return $null }
    # The mean, not the median: at 30 FPS the montage moves in 33 ms chunks, so a single step between
    # two samples is quantised and a median lands either side of the truth for no reason (a sheep walk
    # read 0.09 against 0.1004 on that alone). Averaging the run cancels it, and a montage genuinely
    # running at a different speed still shows.
    $sum = 0.0
    foreach ($s in $run.Steps) { $sum += $s }
    return $sum / $run.Steps.Count
}
function Test-Looped($key) { $run = $runs[$key]; return ($null -ne $run -and $run.Looped) }

$base = @{}
foreach ($r in $rows) {
    if ($r.pass -ne $basePass) { continue }
    $base["$($r.stop)|$($r.script)|$($r.t)|$($r.who)"] = $r
}

$results = @()
foreach ($group in $rows | Where-Object { $_.pass -ne $basePass } | Group-Object pass, stop, script, who) {
    $sorted = $group.Group | Sort-Object { [double] $_.t }
    $first = $sorted[0]
    $matched = 0; $differ = 0; $shifted = 0; $stateDiffer = 0; $looped = @{}
    $maxPos = 0.0; $maxMove = 0.0
    $firstDiffer = $null
    foreach ($r in $sorted) {
        $b = $base["$($r.stop)|$($r.script)|$($r.t)|$($r.who)"]
        if (-not $b) { continue }
        $matched++
        if ($r.montage -ne $b.montage) {
            # The baseline one sample earlier or later: the same animation, started at a slightly
            # different moment, which is what a 0.1 s sample grid does to a montage that begins between
            # two samples. Counted apart from playing something else entirely.
            $t = [double] $r.t
            $before = $base["$($r.stop)|$($r.script)|$(('{0:0.000}' -f ($t - 0.1)))|$($r.who)"]
            $after = $base["$($r.stop)|$($r.script)|$(('{0:0.000}' -f ($t + 0.1)))|$($r.who)"]
            if (($before -and $before.montage -eq $r.montage) -or ($after -and $after.montage -eq $r.montage)) {
                $shifted++
            } else {
                $differ++
                if ($null -eq $firstDiffer) { $firstDiffer = "$($t)s $($b.montage)->$($r.montage)" }
            }
        } else {
            # Only a montage that played straight through can be compared by where it had got to. One
            # that wrapped is compared by how fast it advances instead, after the loop.
            $rk = "$($r.pass)|$($r.stop)|$($r.script)|$($r.who)|$($r.montage)"
            $bk = "$($b.pass)|$($b.stop)|$($b.script)|$($b.who)|$($b.montage)"
            if ((Test-Looped $rk) -or (Test-Looped $bk)) {
                $looped[$rk] = $bk
            } else {
                $dPos = [math]::Abs([double] $r.montagePos - [double] $b.montagePos)
                if ($dPos -gt $maxPos) { $maxPos = $dPos }
            }
        }
        if ($r.state -ne $b.state) { $stateDiffer++ }
        $d = [math]::Sqrt([math]::Pow([double] $r.x - [double] $b.x, 2) +
                          [math]::Pow([double] $r.y - [double] $b.y, 2) +
                          [math]::Pow([double] $r.z - [double] $b.z, 2))
        if ($d -gt $maxMove) { $maxMove = $d }
    }
    if ($matched -eq 0) { continue }
    $results += [pscustomobject] @{
        Pass    = [int] $first.pass
        Cap     = [int] $first.cap
        Level   = $first.level
        Stop    = "$($first.level)#$($first.stop)"
        Number  = [int] $first.stop
        Script  = $first.script
        Who     = $first.who
        Class   = $first.class
        Samples = $matched
        Differ  = [math]::Round(100 * $differ / $matched, 0)
        Shift   = [math]::Round(100 * $shifted / $matched, 0)
        dPos    = [math]::Round($maxPos, 3)
        dMove   = [math]::Round($maxMove, 1)
        State   = [math]::Round(100 * $stateDiffer / $matched, 0)
        Drift   = "{0:0.00}/{1:0.0}" -f $maxPos, $maxMove
        First   = $firstDiffer
    }
}

$shown = $results | Sort-Object Differ, dMove -Descending | Select-Object -First $Top
$shown |
    Select-Object Cap, Stop, Script, Who, Class, Samples, Differ, Shift, State, Drift |
    Format-Table -AutoSize | Out-String -Width 200 | Write-Host

# The findings, by the same two tests tools/Compare-Autotest.ps1 uses on position, because the table
# above has the same flaw its raw table had: it is sorted by how much a pass differs, and the loudest
# rows are stops where the SECOND 30 FPS pass differs just as much -- the enemy was simply in a
# different mood that time round. Those are at 100% in both, so they say nothing about the framerate.
#
#   floor = what the repeat pass at the baseline framerate did on this stop and character
#   least = the least convinced pass above the baseline
# A finding needs every fast pass past the floor, and, where there is more than one, needs them to agree
# with each other -- a difference caused by the framerate shows up at 60 and at 160 alike.
$floorOf = @{}
foreach ($r in $results) {
    if ($r.Cap -ne $Baseline -or $r.Pass -eq [int] $basePass) { continue }
    $k = "$($r.Stop)|$($r.Script)|$($r.Who)"
    if (-not $floorOf.ContainsKey($k) -or $r.Differ -gt $floorOf[$k]) { $floorOf[$k] = $r.Differ }
}
$byStop = @{}
foreach ($r in $results) {
    if ($r.Cap -eq $Baseline) { continue }
    $k = "$($r.Stop)|$($r.Script)|$($r.Who)"
    if (-not $byStop.ContainsKey($k)) { $byStop[$k] = @() }
    $byStop[$k] += $r
}
$anim = @()
$verdicts = @()
foreach ($k in $byStop.Keys) {
    $fast = $byStop[$k]
    $measured = $floorOf.ContainsKey($k)               # the repeat pass never played it: unmeasured
    $floor = $(if ($measured) { $floorOf[$k] } else { $null })
    $least = ($fast | Measure-Object Differ -Minimum).Minimum
    $caps = @($fast | ForEach-Object { $_.Cap } | Sort-Object -Unique)
    $row = [pscustomobject] @{
        Stop = $fast[0].Stop; Script = $fast[0].Script; Who = $fast[0].Who; Class = $fast[0].Class
        Caps = $caps -join '/'
        Floor = $floor
        Least = $least
        Worst = ($fast | Measure-Object Differ -Maximum).Maximum
        # The fast passes differing from the baseline by about the same share is the cross-check; with
        # one fast pass there is nothing to compare, and the row rests on the floor alone.
        Agree = $(if ($caps.Count -lt 2) { 'one pass' }
                  else { "{0}pp" -f (($fast | Measure-Object Differ -Maximum).Maximum - $least) })
        Drift = $fast[0].Drift
    }
    # Inside what the same framerate does to itself is quiet; the rest is a finding.
    $cat = $(if (-not $measured) { 'unmeasured' } elseif ($least -le $floor + 10) { 'quiet' } else { 'finding' })
    if ($cat -eq 'finding') { $anim += $row }
    $verdicts += [pscustomobject] @{
        Level = $fast[0].Level; Stop = $fast[0].Number; Script = $row.Script; Who = $row.Who
        Class = $row.Class; Category = $cat; Caps = $row.Caps; Fast = $caps.Count
        Floor = $floor; Least = $least; Worst = $row.Worst; Agree = $row.Agree; Drift = $row.Drift
    }
}
if ($OutCsv) {
    $verdicts | Sort-Object Level, Stop, Script, Who | Export-Csv -Path $OutCsv -NoTypeInformation -Encoding UTF8
    Write-Host "Wrote $($verdicts.Count) stop/character verdict(s) to $OutCsv"
}
Write-Host ''
Write-Host (("ANIMATION FINDINGS: {0} of {1} stop/character pairs play something the baseline did not, " +
    "by more than the repeat pass at {2} FPS did on the same stop.") -f $anim.Count, $byStop.Count, $Baseline)
if ($anim.Count -gt 0) {
    $anim | Sort-Object Least -Descending | Select-Object -First $Top `
        Stop, Script, Who, Class, Caps, Floor, Least, Worst, Agree, Drift |
        Format-Table -AutoSize | Out-String -Width 200 | Write-Host
}

$bad = @($results | Where-Object { $_.Differ -gt 0 -or $_.dPos -gt $PosTolerance -or $_.dMove -gt $MoveTolerance })
Write-Host ""
Write-Host ("{0} of {1} stop/character/framerate groups differ from the {2} FPS pass (a different
animation, a different distance into it, or somewhere else by the end)." -f `
    $bad.Count, $results.Count, $Baseline)
foreach ($g in $bad | Group-Object Script | Sort-Object Count -Descending) {
    Write-Host ("  {0}: {1} ({2})" -f $g.Name, $g.Count,
        (($g.Group | ForEach-Object { "$($_.Class)@$($_.Cap)" } | Select-Object -Unique -First 6) -join ', '))
}

# Where each flagged group first played something the baseline was not playing: the sample time and the
# swap, which is the one line worth reading before deciding whether a stop is worth re-running.
$firsts = @($shown | Where-Object { $_.First })
if ($firsts) {
    Write-Host ""
    Write-Host "First animation that differs:"
    foreach ($r in $firsts) {
        Write-Host ("  {0} {1} {2} {3}: {4}" -f $r.Stop, $r.Script, $r.Who, $r.Class, $r.First)
    }
}

# Looping montages, compared by how fast they advance rather than by where they were. A montage that
# runs at a different speed at a high framerate is the thing this whole investigation is looking for,
# and a loop is the one case where the position alone cannot show it.
$rates = @()
foreach ($k in $runs.Keys) {
    # pass | stop | script | who | montage
    $parts = $k -split '\|'
    if ($parts[0] -eq $basePass) { continue }
    $bk = "$basePass|$($parts[1])|$($parts[2])|$($parts[3])|$($parts[4])"
    if (-not $runs.ContainsKey($bk)) { continue }
    $a = Get-Advance $k
    $b = Get-Advance $bk
    # Only montages that are actually running, and with enough samples to average: a Damage_Flatten that
    # creeps along at 0.01 a sample is barely advancing at all, and the ratio of two numbers that small
    # says nothing. Half real time is the bar, over at least ten steps.
    if ($null -eq $a -or $null -eq $b -or $b -lt 0.05) { continue }
    if ($runs[$k].Steps.Count -lt 10 -or $runs[$bk].Steps.Count -lt 10) { continue }
    $rates += [pscustomobject] @{
        Pass    = [int] $parts[0]
        Cap     = $passCap[$parts[0]]
        Stop    = $parts[1]
        Script  = $parts[2]
        Who     = $parts[3]
        Montage = $parts[4]
        Base    = [math]::Round($b, 4)
        This    = [math]::Round($a, 4)
        Ratio   = [math]::Round($a / $b, 3)
    }
}
if ($rates.Count -gt 0) {
    $off = @($rates | Where-Object { $_.Ratio -lt 0.95 -or $_.Ratio -gt 1.05 })
    Write-Host ""
    Write-Host ("Montage advance per sample, {0} runs compared against {1} FPS: {2} differ by more than 5%." -f
        $rates.Count, $Baseline, $off.Count)
    if ($off.Count -gt 0) {
        $off | Sort-Object { [math]::Abs($_.Ratio - 1) } -Descending |
            Select-Object -First 15 Pass, Cap, Stop, Script, Who, Montage, Base, This, Ratio |
            Format-Table -AutoSize | Out-String -Width 200 | Write-Host
    }
}
