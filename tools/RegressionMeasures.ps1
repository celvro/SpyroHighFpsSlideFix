# Measurements for tools/Test-Regressions.ps1, on the files a level replay writes in the probe folder:
#   replay_<take>_ref.csv / _run<cap>_<stamp>.csv                  Spyro, one row per frame
#   replay_<take>_ref_actors.csv / _run<cap>_<stamp>_actors.csv    every other character (lib/actortrace.lua)
# Dot-source after Config.ps1. Every check returns @{ value; limit; pass; note } (pass $null = could not
# measure, which the suite reports as ERROR, never as a pass).

$script:inv = [Globalization.CultureInfo]::InvariantCulture

function Open-Shared([string] $path) {
    $fs = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite')
    New-Object IO.StreamReader($fs)
}

# Spyro's trace: parallel lists, positions level-relative (as the probe writes them).
function Import-SpyroTrace([string] $path) {
    $tr = @{ path = $path; t = [Collections.Generic.List[double]]::new(); x = [Collections.Generic.List[double]]::new()
             y = [Collections.Generic.List[double]]::new(); z = [Collections.Generic.List[double]]::new()
             vz = [Collections.Generic.List[double]]::new(); speed = [Collections.Generic.List[double]]::new()
             mode = [Collections.Generic.List[int]]::new(); charging = [Collections.Generic.List[bool]]::new() }
    $reader = Open-Shared $path
    try {
        $col = $null
        while ($null -ne ($line = $reader.ReadLine())) {
            if ($line.Length -eq 0 -or $line.StartsWith('#')) { continue }
            $c = $line.Split(',')
            if (-not $col) {
                $col = @{}; for ($i = 0; $i -lt $c.Count; $i++) { $col[$c[$i]] = $i }
                foreach ($need in 't', 'x', 'y', 'z', 'vz', 'speed', 'mode', 'charging') {
                    if (-not $col.ContainsKey($need)) { throw "$path has no '$need' column" }
                }
                continue
            }
            if ($c.Count -lt $col.Count - 2) { continue } # a line cut short by a crash
            $tr.t.Add([double]::Parse($c[$col.t], $inv)); $tr.x.Add([double]::Parse($c[$col.x], $inv))
            $tr.y.Add([double]::Parse($c[$col.y], $inv)); $tr.z.Add([double]::Parse($c[$col.z], $inv))
            $tr.vz.Add([double]::Parse($c[$col.vz], $inv)); $tr.speed.Add([double]::Parse($c[$col.speed], $inv))
            $tr.mode.Add([int]$c[$col.mode]); $tr.charging.Add($c[$col.charging] -eq 'true')
        }
    } finally { $reader.Close() }
    $tr
}

# Every character but Spyro: name -> @{ class; t; x; y; z; s (horizontal speed); m (movement mode) }.
function Import-ActorTrace([string] $path) {
    $actors = @{}
    $reader = Open-Shared $path
    try {
        while ($null -ne ($line = $reader.ReadLine())) {
            if ($line.StartsWith('# actor,')) {
                $p = $line.Split(',')
                $actors[$p[1]] = @{ class = $p[2]; t = [Collections.Generic.List[double]]::new(); x = [Collections.Generic.List[double]]::new()
                                    y = [Collections.Generic.List[double]]::new(); z = [Collections.Generic.List[double]]::new()
                                    s = [Collections.Generic.List[double]]::new(); m = [Collections.Generic.List[int]]::new() }
                continue
            }
            if ($line.Length -eq 0 -or $line.StartsWith('t,') -or $line.StartsWith('#')) { continue }
            $c = $line.Split(',')
            if ($c.Count -lt 9) { continue }
            $a = $actors[$c[1]]
            if (-not $a) { continue }
            $a.t.Add([double]::Parse($c[0], $inv)); $a.x.Add([double]::Parse($c[2], $inv))
            $a.y.Add([double]::Parse($c[3], $inv)); $a.z.Add([double]::Parse($c[4], $inv))
            $vx = [double]::Parse($c[5], $inv); $vy = [double]::Parse($c[6], $inv)
            $a.s.Add([Math]::Sqrt($vx * $vx + $vy * $vy)); $a.m.Add([int]$c[8])
        }
    } finally { $reader.Close() }
    $actors
}

# Index of the last sample at or before t (binary search), -1 before the first.
function Find-TimeIndex($list, [double] $t) {
    $lo = 0; $hi = $list.Count - 1
    if ($hi -lt 0 -or $t -lt $list[0]) { return -1 }
    while ($lo -lt $hi) { $mid = [int][Math]::Floor(($lo + $hi + 1) / 2); if ($list[$mid] -le $t) { $lo = $mid } else { $hi = $mid - 1 } }
    $lo
}

# Position at time t, interpolated between samples; $null outside the trace.
function Get-PositionAt($tr, [double] $t) {
    $i = Find-TimeIndex $tr.t $t
    if ($i -lt 0) { return $null }
    if ($i -ge $tr.t.Count - 1) {
        if ($t - $tr.t[$i] -gt 0.05) { return $null }
        return @($tr.x[$i], $tr.y[$i], $tr.z[$i])
    }
    $span = $tr.t[$i + 1] - $tr.t[$i]
    $f = if ($span -gt 0) { ($t - $tr.t[$i]) / $span } else { 0 }
    @(($tr.x[$i] + ($tr.x[$i + 1] - $tr.x[$i]) * $f), ($tr.y[$i] + ($tr.y[$i + 1] - $tr.y[$i]) * $f), ($tr.z[$i] + ($tr.z[$i + 1] - $tr.z[$i]) * $f))
}
function Get-Distance($a, $b) { [Math]::Sqrt(($a[0] - $b[0]) * ($a[0] - $b[0]) + ($a[1] - $b[1]) * ($a[1] - $b[1]) + ($a[2] - $b[2]) * ($a[2] - $b[2])) }

# The largest distance between two traces over [from, to], sampled at the reference's frames.
function Get-MaxGap($ref, $run, [double] $from, [double] $to) {
    $max = 0.0; $at = $null; $n = 0
    for ($i = 0; $i -lt $ref.t.Count; $i++) {
        $t = $ref.t[$i]
        if ($t -lt $from) { continue }; if ($t -gt $to) { break }
        $p = Get-PositionAt $run $t
        if (-not $p) { continue }
        $n++
        $d = Get-Distance @($ref.x[$i], $ref.y[$i], $ref.z[$i]) $p
        if ($d -gt $max) { $max = $d; $at = $t }
    }
    if ($n -eq 0) { return $null }
    @{ gap = $max; at = $at }
}

function Get-TraceEnd($tr) { if ($tr.t.Count) { $tr.t[$tr.t.Count - 1] } else { 0 } }

# Jumps: a grounded frame (Walking, 1) followed by Falling (3) going up. Rise = highest z of the airborne
# stretch minus z of the last grounded frame (the probe's own convention since 2026-09-13), duration =
# time from that frame to the next grounded one.
function Get-Jumps($tr) {
    $jumps = @()
    $n = $tr.t.Count
    for ($i = 1; $i -lt $n; $i++) {
        if ($tr.mode[$i - 1] -ne 1 -or $tr.mode[$i] -ne 3 -or $tr.vz[$i] -le 50) { continue }
        $z0 = $tr.z[$i - 1]; $top = $z0; $k = $i
        while ($k -lt $n -and $tr.mode[$k] -ne 1) { if ($tr.z[$k] -gt $top) { $top = $tr.z[$k] }; $k++ }
        $jumps += [pscustomobject]@{ t = $tr.t[$i - 1]; rise = $top - $z0; duration = $(if ($k -lt $n) { $tr.t[$k] - $tr.t[$i - 1] } else { $null }) }
        $i = $k
    }
    $jumps
}

# Moves from a standstill (Compare-ReplayActors.ps1's definition): horizontal speed rising through 1 after
# at least 0.1 s below it; the move ends at its first change of movement mode or after 2 s; t90 = time to
# 90% of its top speed. Twitches (top under 20) are skipped.
function Get-Starts($a) {
    $starts = @()
    $n = $a.t.Count; $stillSince = $null
    for ($i = 1; $i -lt $n; $i++) {
        if ($a.s[$i - 1] -lt 1) { if ($null -eq $stillSince) { $stillSince = $a.t[$i - 1] } } else { $stillSince = $null }
        if ($a.s[$i] -ge 1 -and $a.s[$i - 1] -lt 1 -and $null -ne $stillSince -and ($a.t[$i - 1] - $stillSince) -ge 0.1 - 1e-6) {
            $t0 = $a.t[$i - 1]
            $end = Find-TimeIndex $a.t ($t0 + 2)
            for ($k = $i; $k -le $end; $k++) { if ($a.m[$k] -ne $a.m[$i - 1]) { $end = $k - 1; break } }
            $peak = 0; for ($k = $i; $k -le $end; $k++) { if ($a.s[$k] -gt $peak) { $peak = $a.s[$k] } }
            if ($peak -lt 20) { continue }
            $t90 = $null
            for ($k = $i; $k -le $end; $k++) { if ($a.s[$k] -ge 0.9 * $peak) { $t90 = $a.t[$k] - $t0; break } }
            $starts += [pscustomobject]@{ t = $t0; peak = $peak; t90 = $t90 }
        }
    }
    $starts
}

function Get-Median($values) {
    $v = @($values | Where-Object { $null -ne $_ } | Sort-Object)
    if ($v.Count -eq 0) { return $null }
    if ($v.Count % 2) { return $v[[int](($v.Count - 1) / 2)] }
    ($v[$v.Count / 2 - 1] + $v[$v.Count / 2]) / 2
}

function Format-Num($v, [string] $f = '0.00') { if ($null -eq $v) { '-' } else { ([double]$v).ToString($f, $inv) } }
function New-CheckResult($value, $limit, $pass, [string] $note = '') { [pscustomobject]@{ value = $value; limit = $limit; pass = $pass; note = $note } }

function Get-Prop($o, [string] $name, $default = $null) {
    if ($null -ne $o.PSObject.Properties[$name]) { return $o.$name }
    $default
}

# One check of a manifest entry. $ctx: @{ ref; run; refActors; runActors; recording } with the 30 FPS run
# of this suite as ref (Spyro), the run at the other cap as run, and the actors loaded on demand.
function Invoke-Check($check, $ctx) {
    switch ($check.kind) {
        # Spyro's distance from the 30 FPS run at one moment.
        'spyroGap' {
            $a = Get-PositionAt $ctx.ref ([double]$check.at); $b = Get-PositionAt $ctx.run ([double]$check.at)
            if (-not $a -or -not $b) { return New-CheckResult $null $check.max $null "a run ended before $($check.at) s" }
            $d = Get-Distance $a $b
            return New-CheckResult (Format-Num $d '0.0') "<= $($check.max)" ($d -le $check.max) "at $($check.at) s"
        }
        # The largest distance from the 30 FPS run over a window.
        'spyroMaxGap' {
            $to = [double](Get-Prop $check 'to' (Get-TraceEnd $ctx.ref))
            $g = Get-MaxGap $ctx.ref $ctx.run ([double](Get-Prop $check 'from' 0)) $to
            if (-not $g) { return New-CheckResult $null $check.max $null 'no overlap' }
            return New-CheckResult (Format-Num $g.gap '0.0') "<= $($check.max)" ($g.gap -le $check.max) "max at $(Format-Num $g.at) s"
        }
        # Spyro's slowest speed over a window (only charging frames with charging=true): a stall.
        'spyroMinSpeed' {
            $tr = $ctx.run; $min = $null; $at = $null
            $onlyCharging = [bool](Get-Prop $check 'charging' $false)
            for ($i = 0; $i -lt $tr.t.Count; $i++) {
                if ($tr.t[$i] -lt $check.from -or $tr.t[$i] -gt $check.to) { continue }
                if ($onlyCharging -and -not $tr.charging[$i]) { continue }
                if ($null -eq $min -or $tr.speed[$i] -lt $min) { $min = $tr.speed[$i]; $at = $tr.t[$i] }
            }
            if ($null -eq $min) { return New-CheckResult $null $check.min $null "no frames in $($check.from)-$($check.to) s" }
            return New-CheckResult (Format-Num $min '0') ">= $($check.min)" ($min -ge $check.min) "min at $(Format-Num $at) s"
        }
        # Jump rises against the 30 FPS run's, in order (path-independent: the height of each jump).
        'spyroJumps' {
            $until = [double](Get-Prop $check 'until' 1e9)
            $rj = @(Get-Jumps $ctx.ref | Where-Object { $_.t -le $until }); $uj = @(Get-Jumps $ctx.run | Where-Object { $_.t -le $until })
            if ($rj.Count -eq 0) { return New-CheckResult $null $check.maxRiseDiff $null 'no jump in the 30 FPS run' }
            if ($uj.Count -ne $rj.Count) { return New-CheckResult "$($uj.Count) jumps" "$($rj.Count) jumps" $false 'jump count differs (the runs drifted?)' }
            $worst = 0.0; $wi = 0
            for ($i = 0; $i -lt $rj.Count; $i++) { $d = [Math]::Abs($uj[$i].rise - $rj[$i].rise); if ($d -gt $worst) { $worst = $d; $wi = $i } }
            return New-CheckResult (Format-Num $worst) "<= $($check.maxRiseDiff)" ($worst -le $check.maxRiseDiff) ("{0} jumps; worst #{1}: {2} vs {3}" -f $rj.Count, ($wi + 1), (Format-Num $uj[$wi].rise), (Format-Num $rj[$wi].rise))
        }
        # Time to 90% of top speed from a standstill, for a class (or one actor): slow starts. Paired per
        # character: each one's starts (before 'until') in order, the n-th at the other cap against the n-th
        # at 30 when they begin within 0.5 s of each other. A character that moved in only one run (its AI
        # reacted to something else) is left out. The value is the worst pair: how much slower it got going.
        'actorT90' {
            $until = [double](Get-Prop $check 'until' 1e9)
            $pairs = @()
            foreach ($name in $ctx.refActors.Keys) {
                $ra = $ctx.refActors[$name]; $ua = $ctx.runActors[$name]
                if (-not $ua -or ($ra.class -notlike "*$($check.class)*" -and $name -notlike "*$($check.class)*")) { continue }
                $rs = @(Get-Starts $ra | Where-Object { $_.t -le $until -and $null -ne $_.t90 })
                $us = @(Get-Starts $ua | Where-Object { $_.t -le $until -and $null -ne $_.t90 })
                for ($i = 0; $i -lt [Math]::Min($rs.Count, $us.Count); $i++) {
                    if ([Math]::Abs($rs[$i].t - $us[$i].t) -gt 0.5) { break }
                    $pairs += [pscustomobject]@{ name = $name; t = $rs[$i].t; ref = $rs[$i].t90; run = $us[$i].t90; d = $us[$i].t90 - $rs[$i].t90 }
                }
            }
            if ($pairs.Count -eq 0) {
                return New-CheckResult $null $check.maxSlower $null "no $($check.class) moved from rest at the same moment in both runs: the take does not exercise it"
            }
            $w = $pairs | Sort-Object d -Descending | Select-Object -First 1
            return New-CheckResult (Format-Num $w.d '+0.000;-0.000') "<= +$($check.maxSlower)" ($w.d -le $check.maxSlower) ("{0} moves paired; worst {1} at {2} s: t90 {3} vs {4} at 30" -f $pairs.Count, $w.name, (Format-Num $w.t), (Format-Num $w.run '0.000'), (Format-Num $w.ref '0.000'))
        }
        # Unpaired starts, for characters whose AI does not repeat across caps (bosses): the median t90 of every
        # move from a standstill that tops out at minPeak or more, for each character of the class, in this run.
        # max: absolute limit; maxRatio: against the same median in the 30 FPS run. ERROR without such a move.
        'actorStartsT90' {
            $minPeak = [double](Get-Prop $check 'minPeak' 100)
            $median = {
                param($actors)
                $t = @()
                foreach ($name in $actors.Keys) {
                    $a = $actors[$name]
                    if ($a.class -notlike "*$($check.class)*" -and $name -notlike "*$($check.class)*") { continue }
                    $t += @(Get-Starts $a | Where-Object { $_.peak -ge $minPeak -and $null -ne $_.t90 } | ForEach-Object { $_.t90 })
                }
                @{ n = $t.Count; median = (Get-Median $t); max = $(if ($t.Count) { ($t | Measure-Object -Maximum).Maximum } else { $null }) }
            }
            $u = & $median $ctx.runActors
            if (-not $u.n) { return New-CheckResult $null $null $null "no $($check.class) move reaching $minPeak in this run" }
            $limits = @(); $pass = $true; $note = "$($u.n) moves, max $(Format-Num $u.max '0.000') s"
            $max = Get-Prop $check 'max' $null
            if ($null -ne $max) { $limits += "<= $max"; if ($u.median -gt [double]$max) { $pass = $false } }
            $ratio = Get-Prop $check 'maxRatio' $null
            if ($null -ne $ratio) {
                $r = & $median $ctx.refActors
                if (-not $r.n) { return New-CheckResult (Format-Num $u.median '0.000') $null $null "no $($check.class) move reaching $minPeak at 30 FPS" }
                $limits += "<= $ratio x 30 FPS ($(Format-Num $r.median '0.000'))"
                if ($u.median -gt [double]$ratio * $r.median) { $pass = $false }
                $note += "; 30 FPS: $($r.n) moves"
            }
            return New-CheckResult (Format-Num $u.median '0.000') ($limits -join ', ') $pass $note
        }        # Where a character is at a moment (default: the end of the shorter run), against the 30 FPS run.
        'actorPosition' {
            $find = {
                param($actors)
                $actors.Keys | Where-Object { $actors[$_].class -like "*$($check.class)*" -or $_ -like "*$($check.class)*" } | Sort-Object | Select-Object -First 1
            }
            $rn = & $find $ctx.refActors; $un = & $find $ctx.runActors
            if (-not $rn -or -not $un) { return New-CheckResult $null $check.max $null "no $($check.class) in both runs" }
            $ra = $ctx.refActors[$rn]; $ua = $ctx.runActors[$un]
            $at = [double](Get-Prop $check 'at' ([Math]::Min($ra.t[$ra.t.Count - 1], $ua.t[$ua.t.Count - 1])))
            $a = Get-PositionAt $ra $at; $b = Get-PositionAt $ua $at
            if (-not $a -or -not $b) { return New-CheckResult $null $check.max $null "no $($check.class) sample at $at s" }
            # A take that never moves the character proves nothing either way.
            $travel = Get-Distance @($ra.x[0], $ra.y[0], $ra.z[0]) $a
            $minTravel = [double](Get-Prop $check 'minRefTravel' 0)
            if ($travel -lt $minTravel) {
                return New-CheckResult $null $check.max $null ("{0} moved only {1} units by {2} s at 30 FPS (needs {3}): the take does not exercise it" -f $rn, (Format-Num $travel '0'), (Format-Num $at '0.0'), $minTravel)
            }
            # Not moving at all is not the stall (unfixed Tub still creeps ~16 units): nothing asked it to
            # move, e.g. the replay's reset failed to restart the level's dialogue (2026-12-12: "game state
            # 3 ... failed on Zoe_GlowFX_C_0", so Tub's intro never played and he was never sent off).
            if ([bool](Get-Prop $check 'runMustMove' $false)) {
                $moved = 0.0
                for ($i = 0; $i -lt $ua.t.Count; $i++) { $moved = [Math]::Max($moved, (Get-Distance @($ua.x[0], $ua.y[0], $ua.z[0]) @($ua.x[$i], $ua.y[$i], $ua.z[$i]))) }
                if ($moved -lt 1) {
                    return New-CheckResult $null $check.max $null ("{0} never moved in this run: what sends it off did not happen (check the replay: lines for a failed reset step)" -f $un)
                }
            }
            $d = Get-Distance $a $b
            return New-CheckResult (Format-Num $d '0.0') "<= $($check.max)" ($d -le $check.max) ("{0} at {1} s" -f $un, (Format-Num $at '0.0'))
        }
        default { return New-CheckResult $null $null $null "unknown check kind '$($check.kind)'" }
    }
}

# probeValue: a number from the probe's regress command (tools/regress.lua) at one cap, judged absolutely
# (min, max) and/or against the same measure at 30 FPS (ratioMin, ratioMax: value / the 30 FPS value;
# maxDiff: |value - the 30 FPS value|). Every limit given must hold.
function Test-ProbeValue($c, $value, $refValue) {
    if ($null -eq $value) { return New-CheckResult $null $null $null 'no value' }
    $limits = @(); $pass = $true; $notes = @()
    $min = Get-Prop $c 'min' $null; $max = Get-Prop $c 'max' $null
    if ($null -ne $min) { $limits += ">= $min"; if ($value -lt [double]$min) { $pass = $false } }
    if ($null -ne $max) { $limits += "<= $max"; if ($value -gt [double]$max) { $pass = $false } }
    $rmin = Get-Prop $c 'ratioMin' $null; $rmax = Get-Prop $c 'ratioMax' $null; $dmax = Get-Prop $c 'maxDiff' $null
    if ($null -ne $rmin -or $null -ne $rmax -or $null -ne $dmax) {
        if ($null -eq $refValue -or $refValue -eq 0) { return New-CheckResult (Format-Num $value '0.####') $null $null 'no 30 FPS value to compare with' }
        $ratio = $value / $refValue
        $notes += "30 FPS $(Format-Num $refValue '0.####'), ratio $(Format-Num $ratio '0.###')"
        if ($null -ne $rmin) { $limits += "ratio >= $rmin"; if ($ratio -lt [double]$rmin) { $pass = $false } }
        if ($null -ne $rmax) { $limits += "ratio <= $rmax"; if ($ratio -gt [double]$rmax) { $pass = $false } }
        if ($null -ne $dmax) { $limits += "diff <= $dmax"; if ([Math]::Abs($value - $refValue) -gt [double]$dmax) { $pass = $false } }
    }
    New-CheckResult (Format-Num $value '0.####') ($limits -join ', ') $pass ($notes -join '; ')
}
