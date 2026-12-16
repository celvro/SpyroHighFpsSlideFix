<#
.SYNOPSIS
    Compares the framerate passes of a scripted tour run (the probe's autotest_<stamp>.csv).

.DESCRIPTION
    Every pass plays the same input script from the same teleport, so at each sample time the character
    should be in the same place and the camera at the same angle as at 30 FPS. This joins the passes on
    (level, stop, script, t) and reports, per stop, how far the other framerates end up from the 30 FPS
    run: the largest distance during the script, the distance at the end, and the largest camera yaw and
    pitch difference. Stops are listed worst first.

    Position is measured from the stop, so it does not matter that a level streams in at a different
    offset each load. -Tolerance only changes which rows are called out, not what is measured.

.PARAMETER Path
    The CSV. Without it, the newest autotest_*.csv in the deployed probe folder.

.PARAMETER OutCsv
    Also write one row per stop (level, stop, script) with its category and the numbers behind it, for
    tools/Compare-Tours.ps1: crossed or single (a finding), fought (decided by a hit), wandered, granular,
    quiet, still, nofloor or unmeasured.

.EXAMPLE
    .\tools\Compare-Autotest.ps1 -Tolerance 20
#>
param(
    [string] $Path,
    [double] $Tolerance = 10,
    [int] $Baseline = 30,
    [int] $Top = 40,
    [double] $FloorFactor = 3,
    [string] $Anims,
    [string] $OutCsv
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"

if (-not $Path) {
    $probeDir = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\Mods\SpyroFpsProbe'
    $newest = Get-ChildItem (Join-Path $probeDir 'autotest_*.csv') -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $newest) { throw "No autotest_*.csv in $probeDir; pass -Path." }
    $Path = $newest.FullName
}
Write-Host "Reading $Path"

$rows = Import-Csv $Path

# A run sampled before the teleport landed is dropped whole: its origin and input are another place's.
$PLACED_CAM = 1000      # units; farther, and he is not placed yet
$unplaced = @{}
foreach ($r in $rows) {
    if ([double] $r.camDist -gt $PLACED_CAM) { $unplaced["$($r.pass)|$($r.stop)|$($r.script)"] = $true }
}
if ($unplaced.Count -gt 0) {
    $before = $rows.Count
    $rows = @($rows | Where-Object { -not $unplaced.ContainsKey("$($_.pass)|$($_.stop)|$($_.script)") })
    $spots = @($unplaced.Keys | ForEach-Object { $p = $_ -split '\|'; "$($p[1]) $($p[2])" } | Sort-Object -Unique)
    Write-Host (("Dropped {0} run(s) of {1} stop(s) whose samples start before the teleport landed " +
        '({2} of {3} rows). Those stops are measured by their remaining passes only: {4}') -f `
        $unplaced.Count, $spots.Count, ($before - $rows.Count), $before,
        (($spots | Select-Object -First 10) -join ', '))
}

$hasPass = $null -ne $rows[0].PSObject.Properties['pass']
if (-not $hasPass) {
    Write-Host 'This CSV has no pass column (written before 2026-11-04); treating each cap as one pass.'
    foreach ($r in $rows) { Add-Member -InputObject $r -NotePropertyName pass -NotePropertyValue $r.cap -Force }
}
$passes = @($rows | Group-Object pass | ForEach-Object {
    [pscustomobject] @{ Pass = $_.Name; Cap = [int] $_.Group[0].cap }
} | Sort-Object { [int] $_.Pass })
$basePass = @($passes | Where-Object { $_.Cap -eq $Baseline } | Select-Object -First 1)
if ($basePass.Count -eq 0) {
    throw "No $Baseline FPS pass in this run (passes: $(($passes | ForEach-Object { "$($_.Pass)=$($_.Cap)" }) -join ', '))."
}
$basePass = $basePass[0].Pass
Write-Host ("Passes: {0}; baseline is pass {1} at {2} FPS" -f `
    (($passes | ForEach-Object { "$($_.Pass)=$($_.Cap)FPS" }) -join ', '), $basePass, $Baseline)

$base = @{}
$baseMove = @{}
foreach ($r in $rows) {
    if ($r.pass -ne $basePass) { continue }
    $base["$($r.stop)|$($r.script)|$($r.t)"] = $r
    $d = [math]::Sqrt([math]::Pow([double] $r.x, 2) + [math]::Pow([double] $r.y, 2) + [math]::Pow([double] $r.z, 2))
    $mk = "$($r.stop)|$($r.script)"
    if (-not $baseMove.ContainsKey($mk) -or $d -gt $baseMove[$mk]) { $baseMove[$mk] = $d }
}

$results = @()
foreach ($group in $rows | Where-Object { $_.pass -ne $basePass } | Group-Object pass, stop, script) {
    $sorted = $group.Group | Sort-Object { [double] $_.t }
    $first = $sorted[0]
    $maxDist = 0.0; $maxYaw = 0.0; $maxPitch = 0.0; $endDist = $null; $matched = 0
    foreach ($r in $sorted) {
        $b = $base["$($r.stop)|$($r.script)|$($r.t)"]
        if (-not $b) { continue }
        $matched++
        $d = [math]::Sqrt([math]::Pow([double] $r.x - [double] $b.x, 2) +
                          [math]::Pow([double] $r.y - [double] $b.y, 2) +
                          [math]::Pow([double] $r.z - [double] $b.z, 2))
        $dy = [math]::Abs((([double] $r.camYaw - [double] $b.camYaw) + 540) % 360 - 180)
        $dp = [math]::Abs((([double] $r.camPitch - [double] $b.camPitch) + 540) % 360 - 180)
        if ($d -gt $maxDist) { $maxDist = $d }
        if ($dy -gt $maxYaw) { $maxYaw = $dy }
        if ($dp -gt $maxPitch) { $maxPitch = $dp }
        $endDist = $d
    }
    if ($matched -eq 0) { continue }
    $results += [pscustomobject] @{
        Pass     = [int] $first.pass
        Cap      = [int] $first.cap
        Level    = $first.level
        Stop     = [int] $first.stop
        Script   = $first.script
        Note     = $first.note
        Samples  = $matched
        MaxDist  = [math]::Round($maxDist, 1)
        EndDist  = [math]::Round($endDist, 1)
        MaxCamYaw = [math]::Round($maxYaw, 1)
        MaxCamPitch = [math]::Round($maxPitch, 1)
    }
}

$results | Sort-Object MaxDist -Descending | Select-Object -First $Top | Format-Table -AutoSize

$floorOf = @{}
foreach ($r in $results) {
    if ($r.Cap -ne $Baseline) { continue }     # the repeat pass at the baseline framerate
    $key = "$($r.Stop)|$($r.Script)"
    if (-not $floorOf.ContainsKey($key) -or $r.MaxDist -gt $floorOf[$key]) { $floorOf[$key] = $r.MaxDist }
}
$MIN_BASE_MOVE = 10   # units the baseline pass must cover; a hop covers ~40
$AGREE = 0.5   # the fast passes may differ by this share of their own drift

# Two frames of walking: the script presses and releases on a frame boundary, so less means nothing.
$moving = @($rows | Where-Object { [double] $_.speed -gt 50 } | ForEach-Object { [double] $_.speed } | Sort-Object)
$frameUnits = $(if ($moving.Count -gt 0) { $moving[[int] ($moving.Count / 2)] / $Baseline } else { 0 })
$floorUnits = [math]::Max($Tolerance, 2 * $frameUnits)

$firstFast = @($passes | Where-Object { $_.Cap -ne $Baseline } | Select-Object -First 1)
$isBaseCap = @{}
foreach ($p in $passes) { if ($p.Cap -eq $Baseline) { $isBaseCap[$p.Pass] = $true } }
$spreadOf = @{}
if ($firstFast.Count -gt 0) {
    $ref = @{}
    foreach ($r in $rows) {
        if ($r.pass -ne $firstFast[0].Pass) { continue }
        $ref["$($r.stop)|$($r.script)|$($r.t)"] = $r
    }
    foreach ($r in $rows) {
        if ($isBaseCap.ContainsKey($r.pass) -or $r.pass -eq $firstFast[0].Pass) { continue }
        $o = $ref["$($r.stop)|$($r.script)|$($r.t)"]
        if (-not $o) { continue }
        $d = [math]::Sqrt([math]::Pow([double] $r.x - [double] $o.x, 2) +
                          [math]::Pow([double] $r.y - [double] $o.y, 2) +
                          [math]::Pow([double] $r.z - [double] $o.z, 2))
        $k = "$($r.stop)|$($r.script)"
        if (-not $spreadOf.ContainsKey($k) -or $d -gt $spreadOf[$k]) { $spreadOf[$k] = $d }
    }
}

$hitsOf = @{}
if (-not $Anims) {
    $leaf = [IO.Path]::GetFileName($Path)
    if ($leaf -like 'autotest*') {
        $guess = Join-Path ([IO.Path]::GetDirectoryName($Path)) ($leaf -replace '^autotest', 'autotest_anims')
        if (Test-Path $guess) { $Anims = $guess }
    }
}
if ($Anims -and (Test-Path $Anims)) {
    $wasHit = @{}; $lastPos = @{}
    foreach ($a in Import-Csv $Anims) {
        if ($a.who -ne 'player') { continue }
        $id = "$($a.stop)|$($a.script)|$($a.pass)"
        $dmg = $a.montage -like '*Damage*'
        if ($dmg -and (-not $wasHit[$id] -or [double] $a.montagePos -lt $lastPos[$id])) {
            $hitsOf[$id] = 1 + $(if ($hitsOf.ContainsKey($id)) { $hitsOf[$id] } else { 0 })
        }
        $wasHit[$id] = $dmg
        $lastPos[$id] = [double] $a.montagePos
    }
} else {
    Write-Host ('No animation CSV beside this one, so stops decided by a hit cannot be told from stops ' +
        'decided by the framerate. Pass -Anims to get that check.')
}

$byStop = @{}
foreach ($r in $results) {
    if ($r.Cap -eq $Baseline) { continue }
    $k = "$($r.Stop)|$($r.Script)"
    if (-not $byStop.ContainsKey($k)) { $byStop[$k] = @() }
    $byStop[$k] += $r
}
$graded = @(); $still = @(); $unmeasured = @()
foreach ($k in $byStop.Keys) {
    $fast = $byStop[$k]
    $floor = $floorOf[$k]
    $moved = $baseMove[$k]
    $least = ($fast | Measure-Object MaxDist -Minimum).Minimum   # the least convinced fast pass
    $most = ($fast | Measure-Object MaxDist -Maximum).Maximum
    $spread = $(if ($spreadOf.ContainsKey($k)) { $spreadOf[$k] } else { 0 })
    $counts = @()
    foreach ($pp in $passes) {
        $id = "$($fast[0].Stop)|$($fast[0].Script)|$($pp.Pass)"
        if ($wasHit.ContainsKey($id) -or $hitsOf.ContainsKey($id)) {
            $counts += $(if ($hitsOf.ContainsKey($id)) { $hitsOf[$id] } else { 0 })
        }
    }
    $hitLo = $(if ($counts.Count -gt 0) { ($counts | Measure-Object -Minimum).Minimum } else { 0 })
    $hitHi = $(if ($counts.Count -gt 0) { ($counts | Measure-Object -Maximum).Maximum } else { 0 })
    $row = [pscustomobject] @{
        Level = $fast[0].Level; Stop = $fast[0].Stop; Script = $fast[0].Script; Note = $fast[0].Note
        Caps = ($fast | ForEach-Object { $_.Cap } | Sort-Object -Unique) -join '/'
        Fast = @($fast | ForEach-Object { $_.Cap } | Sort-Object -Unique).Count
        BaseMove = $(if ($null -eq $moved) { 0 } else { [math]::Round($moved, 1) })
        Floor = $(if ($null -eq $floor) { $null } else { $floor })
        Least = [math]::Round($least, 1)
        Worst = [math]::Round($most, 1)
        Spread = [math]::Round($spread, 1)
        Hits = $(if ($hitLo -eq $hitHi) { $hitLo } else { "$hitLo-$hitHi" })
        Fought = ($hitLo -ne $hitHi)
        Ratio = $(if ($null -eq $floor) { $null }
                  elseif ($floor -lt 1) { [math]::Round($least, 1) }
                  else { [math]::Round($least / $floor, 1) })
    }
    if ($null -eq $floor) { $unmeasured += $row; continue }
    if ($row.BaseMove -lt $MIN_BASE_MOVE) { $still += $row; continue }
    $graded += $row
}
Write-Host ''
if ($floorOf.Count -eq 0) {
    # -f binds tighter than +, hence the parentheses.
    Write-Host (("No per-stop noise floor: this run has only one pass at {0} FPS. Run the tour with " +
        "the baseline framerate twice (caps={0},{0},...) and the stops that cannot repeat themselves " +
        'stop looking like framerate bugs.') -f $Baseline)
} else {
    if ($spreadOf.Count -eq 0) {
        Write-Host (('Only one framerate above {0} FPS in this run, so there is nothing to cross-check ' +
            'it against: the findings below rest on the noise floor alone, and a stop that simply ' +
            'wandered can still reach the table. Three caps (e.g. caps={0},{0},60,160) fix that.') -f $Baseline)
    }
    $found = @($graded | Where-Object {
        $_.Least -gt $floorUnits -and $_.Least -gt ($_.Floor * $FloorFactor) -and
        $_.Spread -le ($AGREE * $_.Least)
    } | Sort-Object Worst -Descending)
    $wandered = @($graded | Where-Object {
        $_.Least -gt $floorUnits -and $_.Least -gt ($_.Floor * $FloorFactor) -and
        $_.Spread -gt ($AGREE * $_.Least)
    })
    $granular = @($graded | Where-Object {
        $_.Least -le $floorUnits -and $_.Least -gt $Tolerance -and $_.Least -gt ($_.Floor * $FloorFactor)
    })
    Write-Host ('' +
        ("One 30 FPS frame of walking is {0:0.0} units at the {1:0} units/s this run measured, so " -f `
            $frameUnits, ($frameUnits * $Baseline)) +
        ("nothing under {0:0.0} is a finding: the script presses and releases on a frame boundary." -f $floorUnits))
    $fought = @($found | Where-Object { $_.Fought })
    $found = @($found | Where-Object { -not $_.Fought })
    $crossed = @($found | Where-Object { $_.Fast -ge 2 })
    $single = @($found | Where-Object { $_.Fast -lt 2 })
    $cols = 'Level', 'Stop', 'Script', 'Note', 'Caps', 'BaseMove', 'Floor', 'Least', 'Worst', 'Spread', 'Hits'
    Write-Host (("FINDINGS: {0} of {1} measured stops, {2} of them cross-checked at more than one " +
        "framerate. Every pass above {3} FPS beats the stop's own noise floor by {4}x, and they agree " +
        'with each other to within {5} of that drift, so it is the framerate and not the stop ' +
        'wandering.') -f $found.Count, $graded.Count, $crossed.Count, $Baseline, $FloorFactor, $AGREE)
    if ($fought.Count -gt 0) {
        Write-Host ''
        Write-Host (("{0} stop(s) are left out because Spyro was hit a different number of times in " +
            'different passes, so the distance between them is the hit and its knockback. The enemy is ' +
            'further into its attack cycle at 30 FPS than at 160, which is why it sorts by framerate ' +
            'and passes the cross-check:') -f $fought.Count)
        $fought | Sort-Object Worst -Descending | Select-Object -First $Top `
            Level, Stop, Script, Note, Caps, Hits, Floor, Least, Worst | Format-Table -AutoSize
    }
    if ($granular.Count -gt 0) {
        Write-Host (("{0} more stop(s) beat their floor but by less than two frames of walking, which is " +
            'the harness and not the game.') -f $granular.Count)
    }
    if ($crossed.Count -gt 0) {
        Write-Host ''
        Write-Host 'Cross-checked -- two or more framerates above the baseline agree:'
        $crossed | Select-Object -First $Top $cols | Format-Table -AutoSize
    }
    if ($single.Count -gt 0) {
        Write-Host ("Floor only -- one framerate above the baseline, nothing to cross-check it against " +
            '(weaker: a stop that just wandered can be in here):')
        $single | Select-Object -First $Top $cols | Format-Table -AutoSize
    }
    if ($wandered.Count -gt 0) {
        Write-Host (("{0} more stop(s) drift past their floor but the fast passes disagree among " +
            'themselves, so the drift is the stop and not the framerate.') -f $wandered.Count)
    }
    if ($still.Count -gt 0) {
        $spots = @($still | ForEach-Object { "$($_.Level)/$($_.Stop) $($_.Script)" } | Sort-Object -Unique)
        Write-Host (("{0} stop(s) measured nothing: the {1} FPS pass itself moved less than {2} units, so " +
            'the stop never played. Not findings -- look at why (the game holding the input, a spot ' +
            'against a wall, a script with no walk). {3}') -f $still.Count, $Baseline, $MIN_BASE_MOVE,
            (($spots | Select-Object -First 12) -join ', '))
    }
    if ($unmeasured.Count -gt 0) {
        $spots = @($unmeasured | ForEach-Object { "$($_.Level)/$($_.Stop) $($_.Script)" } | Sort-Object -Unique)
        Write-Host (("{0} stop(s) have no floor (the repeat pass never played them) and are not " +
            'ranked: {1}') -f $unmeasured.Count, (($spots | Select-Object -First 12) -join ', '))
    }
}

# The same tests, in the same order, as the report above.
if ($OutCsv) {
    $export = foreach ($row in @($graded) + @($still) + @($unmeasured)) {
        $cat = $(
            if ($null -eq $row.Floor) { $(if ($floorOf.Count -eq 0) { 'nofloor' } else { 'unmeasured' }) }
            elseif ($row.BaseMove -lt $MIN_BASE_MOVE) { 'still' }
            elseif ($row.Least -gt $floorUnits -and $row.Least -gt ($row.Floor * $FloorFactor)) {
                if ($row.Spread -gt ($AGREE * $row.Least)) { 'wandered' }
                elseif ($row.Fought) { 'fought' }
                elseif ($row.Fast -ge 2) { 'crossed' }
                else { 'single' }
            }
            elseif ($row.Least -gt $Tolerance -and $row.Least -gt ($row.Floor * $FloorFactor)) { 'granular' }
            else { 'quiet' })
        [pscustomobject] @{
            Level = $row.Level; Stop = $row.Stop; Script = $row.Script; Note = $row.Note
            Category = $cat; Caps = $row.Caps; Fast = $row.Fast; BaseMove = $row.BaseMove
            Floor = $row.Floor; Least = $row.Least; Worst = $row.Worst; Spread = $row.Spread
            Hits = $row.Hits; FloorUnits = [math]::Round($floorUnits, 1)
        }
    }
    @($export) | Sort-Object Level, Stop, Script | Export-Csv -Path $OutCsv -NoTypeInformation -Encoding UTF8
    Write-Host "Wrote $(@($export).Count) stop verdict(s) to $OutCsv"
}

$bad = $results | Where-Object { $_.MaxDist -gt $Tolerance }
Write-Host ""
Write-Host ("{0} of {1} stop/pass pairs drift more than {2} units from the baseline run." -f `
    $bad.Count, $results.Count, $Tolerance)

$floorPasses = @($passes | Where-Object { $_.Cap -eq $Baseline -and $_.Pass -ne $basePass })
if ($floorPasses.Count -gt 0) {
    Write-Host ''
    Write-Host 'Noise floor -- the same framerate against itself:'
    foreach ($fp in $floorPasses) {
        $own = @($results | Where-Object { $_.Pass -eq [int] $fp.Pass })
        if ($own.Count -eq 0) { continue }
        $dists = @($own | ForEach-Object { $_.MaxDist } | Sort-Object)
        $median = $dists[[int] ($dists.Count / 2)]
        $p95 = $dists[[int] [math]::Floor($dists.Count * 0.95)]
        Write-Host ("  pass {0} at {1} FPS over {2} stop(s): median {3}, 95th percentile {4}, worst {5} units" -f `
            $fp.Pass, $fp.Cap, $own.Count, $median, $p95, $dists[-1])
        Write-Host ("  -> treat a drift under about {0} units as noise." -f $p95)
    }
}
foreach ($g in $bad | Group-Object Script | Sort-Object Count -Descending) {
    $spots = @($g.Group | ForEach-Object { "$($_.Level)/$($_.Stop)@$($_.Cap)" })
    Write-Host ("  {0}: {1} ({2}{3})" -f $g.Name, $g.Count,
        (($spots | Select-Object -First 8) -join ', '),
        $(if ($spots.Count -gt 8) { ", and $($spots.Count - 8) more" } else { '' }))
}
