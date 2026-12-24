# Usage: dot-source after Config.ps1. Measures the files a level replay writes, for tools/Test-Regressions.ps1.
# A check returns @{ value; limit; pass; note }; pass $null = could not measure: reported as ERROR, never a pass.

$script:inv = [Globalization.CultureInfo]::InvariantCulture

# Copies a take kept in tools\takes into the probe folder, and lists it in replay_takes.txt, when that game lacks it.
function Install-RepoTake([string] $take) {
    $files = @(Get-ChildItem (Join-Path $RepoRoot 'tools\takes') -Filter "replay_${take}_*" -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '\.csv$|_level\.txt$' })
    if (-not $files.Count) { return }
    foreach ($f in $files) { $dst = Join-Path $ProbeDir $f.Name; if (-not (Test-Path $dst) -or (Get-FileHash $dst).Hash -ne (Get-FileHash $f.FullName).Hash) { Copy-Item $f.FullName $dst -Force } }
    $list = Join-Path $ProbeDir 'replay_takes.txt'
    $line = "$($take.Substring(0, 5)) $take"
    if (-not (Test-Path $list) -or -not (Select-String -LiteralPath $list -SimpleMatch $line -Quiet)) {
        [IO.File]::AppendAllText($list, "$line`r`n", [Text.UTF8Encoding]::new($false))
    }
}

function Open-Shared([string] $path) {
    $fs = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite')
    New-Object IO.StreamReader($fs)
}

# Positions are level-relative, as the probe writes them.
function Import-SpyroTrace([string] $path) {
    $tr = @{ path = $path; t = [Collections.Generic.List[double]]::new(); x = [Collections.Generic.List[double]]::new()
             y = [Collections.Generic.List[double]]::new(); z = [Collections.Generic.List[double]]::new()
             vz = [Collections.Generic.List[double]]::new(); speed = [Collections.Generic.List[double]]::new()
             yaw = [Collections.Generic.List[double]]::new()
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
            if ($col.ContainsKey('yaw')) { $tr.yaw.Add([double]::Parse($c[$col.yaw], $inv)) }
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

function Find-TimeIndex($list, [double] $t) {
    $lo = 0; $hi = $list.Count - 1
    if ($hi -lt 0 -or $t -lt $list[0]) { return -1 }
    while ($lo -lt $hi) { $mid = [int][Math]::Floor(($lo + $hi + 1) / 2); if ($list[$mid] -le $t) { $lo = $mid } else { $hi = $mid - 1 } }
    $lo
}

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

# Spyro's yaw at time t, interpolated the short way round; $null outside the trace.
function Get-YawAt($tr, [double] $t) {
    $i = Find-TimeIndex $tr.t $t
    if ($i -lt 0 -or $i -ge $tr.yaw.Count) { return $null }
    if ($i -ge $tr.t.Count - 1) { if ($t - $tr.t[$i] -gt 0.05) { return $null }; return $tr.yaw[$i] }
    $span = $tr.t[$i + 1] - $tr.t[$i]
    $share = if ($span -gt 0) { ($t - $tr.t[$i]) / $span } else { 0 }
    $tr.yaw[$i] + (Get-AngleDiff $tr.yaw[$i + 1] $tr.yaw[$i]) * $share
}
function Get-AngleDiff([double] $a, [double] $b) { $d = ($a - $b) % 360; if ($d -gt 180) { $d -= 360 } elseif ($d -le -180) { $d += 360 }; $d }

# The largest yaw difference over each window [from, to]: one @{ from; gap; at } each, gap $null without an overlap.
# A window the reference does not turn in has no gap: the take did not drive him.
function Get-YawGaps($ref, $run, $windows) {
    foreach ($w in $windows) {
        $from = [double]$w[0]; $to = [double]$w[1]; $max = $null; $at = $null; $first = $null; $turn = 0
        for ($i = 0; $i -lt $ref.t.Count; $i++) {
            $t = $ref.t[$i]
            if ($t -lt $from) { continue }; if ($t -gt $to) { break }
            if ($null -eq $first) { $first = $ref.yaw[$i] }
            $turn = [Math]::Max($turn, [Math]::Abs((Get-AngleDiff $ref.yaw[$i] $first)))
            $y = Get-YawAt $run $t
            if ($null -eq $y) { continue }
            $d = [Math]::Abs((Get-AngleDiff $y $ref.yaw[$i]))
            if ($null -eq $max -or $d -gt $max) { $max = $d; $at = $t }
        }
        if ($turn -lt 1) { $max = $null }
        @{ from = $from; gap = $max; at = $at }
    }
}

function Get-TraceEnd($tr) { if ($tr.t.Count) { $tr.t[$tr.t.Count - 1] } else { 0 } }

function Get-TraceFps($tr) { $n = $tr.t.Count; if ($n -gt 1 -and $tr.t[$n - 1] -gt $tr.t[0]) { ($n - 1) / ($tr.t[$n - 1] - $tr.t[0]) } else { 0 } }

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

function Get-Stops($tr, [double] $minTop) {
    $stops = @()
    for ($i = 1; $i -lt $tr.t.Count; $i++) {
        if ($tr.speed[$i] -ne 0 -or $tr.speed[$i - 1] -le 0 -or $tr.mode[$i] -ne 1) { continue }
        $k = $i - 1; $peak = 0.0
        while ($k -ge 0 -and $tr.speed[$k] -gt 0) { if ($tr.speed[$k] -gt $peak) { $peak = $tr.speed[$k] }; $k-- }
        if ($peak -lt $minTop) { continue }
        $top = $i - 1
        while ($top -gt $k + 1 -and $tr.speed[$top] -lt 0.995 * $peak) { $top-- }
        $grounded = $true
        for ($j = $top; $j -le $i; $j++) { if ($tr.mode[$j] -ne 1) { $grounded = $false; break } }
        if (-not $grounded) { continue }
        $dx = $tr.x[$i] - $tr.x[$top]; $dy = $tr.y[$i] - $tr.y[$top]
        $stops += [pscustomobject]@{ t = $tr.t[$top]; top = $peak; distance = [Math]::Sqrt($dx * $dx + $dy * $dy); time = $tr.t[$i] - $tr.t[$top] }
    }
    $stops
}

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

# $ctx: @{ ref; run; refActors; runActors; recording }, ref being this suite's 30 FPS run.
function Invoke-Check($check, $ctx) {
    switch ($check.kind) {
        'spyroGap' {
            $a = Get-PositionAt $ctx.ref ([double]$check.at); $b = Get-PositionAt $ctx.run ([double]$check.at)
            if (-not $a -or -not $b) { return New-CheckResult $null $check.max $null "a run ended before $($check.at) s" }
            $d = Get-Distance $a $b
            return New-CheckResult (Format-Num $d '0.0') "<= $($check.max)" ($d -le $check.max) "at $($check.at) s"
        }
        'spyroMaxGap' {
            # By default only as far as the harness showed the 30 FPS run to repeat the recording.
            $end = if ($ctx.until -gt 0) { [Math]::Min([double]$ctx.until, (Get-TraceEnd $ctx.ref)) } else { Get-TraceEnd $ctx.ref }
            $to = [double](Get-Prop $check 'to' $end)
            $g = Get-MaxGap $ctx.ref $ctx.run ([double](Get-Prop $check 'from' 0)) $to
            if (-not $g) { return New-CheckResult $null $check.max $null 'no overlap' }
            return New-CheckResult (Format-Num $g.gap '0.0') "<= $($check.max)" ($g.gap -le $check.max) "max at $(Format-Num $g.at) s"
        }
        # The worst window's largest difference in Spyro's facing, in degrees.
        'spyroYawGap' {
            $gaps = @(Get-YawGaps $ctx.ref $ctx.run @($check.windows))
            $measured = @($gaps | Where-Object { $null -ne $_.gap })
            if ($measured.Count -lt $gaps.Count) { return New-CheckResult $null $check.max $null "nothing to compare in $($gaps.Count - $measured.Count) of $($gaps.Count) windows (no turn at 30 FPS, or no overlap)" }
            $w = $measured | Sort-Object { $_.gap } -Descending | Select-Object -First 1
            $all = ($gaps | ForEach-Object { Format-Num $_.gap '0.0' }) -join ' '
            return New-CheckResult (Format-Num $w.gap '0.0') "<= $($check.max)" ($w.gap -le $check.max) ("worst at {0} s; per window: {1}" -f (Format-Num $w.at), $all)
        }
        # Only charging frames with charging=true.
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
        # Stops up to 'until', paired in order: how far each slides, whatever the path.
        'spyroStops' {
            $until = [double](Get-Prop $check 'until' 1e9); $minTop = [double](Get-Prop $check 'minTop' 150)
            $rs = @(Get-Stops $ctx.ref $minTop | Where-Object { $_.t -le $until }); $us = @(Get-Stops $ctx.run $minTop | Where-Object { $_.t -le $until })
            if ($rs.Count -eq 0) { return New-CheckResult $null $check.maxDiff $null 'no stop in the 30 FPS run' }
            if ($us.Count -ne $rs.Count) { return New-CheckResult "$($us.Count) stops" "$($rs.Count) stops" $false 'stop count differs (the runs drifted?)' }
            $worst = 0.0; $wi = 0
            for ($i = 0; $i -lt $rs.Count; $i++) { $d = [Math]::Abs($us[$i].distance - $rs[$i].distance); if ($d -gt $worst) { $worst = $d; $wi = $i } }
            return New-CheckResult (Format-Num $worst) "<= $($check.maxDiff)" ($worst -le $check.maxDiff) ("{0} stops; worst #{1}: {2} vs {3}" -f $rs.Count, ($wi + 1), (Format-Num $us[$wi].distance), (Format-Num $rs[$wi].distance))
        }
        'spyroJumps' {
            $until = [double](Get-Prop $check 'until' 1e9)
            $rj = @(Get-Jumps $ctx.ref | Where-Object { $_.t -le $until }); $uj = @(Get-Jumps $ctx.run | Where-Object { $_.t -le $until })
            if ($rj.Count -eq 0) { return New-CheckResult $null $check.maxRiseDiff $null 'no jump in the 30 FPS run' }
            if ($uj.Count -ne $rj.Count) { return New-CheckResult "$($uj.Count) jumps" "$($rj.Count) jumps" $false 'jump count differs (the runs drifted?)' }
            $worst = 0.0; $wi = 0
            for ($i = 0; $i -lt $rj.Count; $i++) { $d = [Math]::Abs($uj[$i].rise - $rj[$i].rise); if ($d -gt $worst) { $worst = $d; $wi = $i } }
            return New-CheckResult (Format-Num $worst) "<= $($check.maxRiseDiff)" ($worst -le $check.maxRiseDiff) ("{0} jumps; worst #{1}: {2} vs {3}" -f $rj.Count, ($wi + 1), (Format-Num $uj[$wi].rise), (Format-Num $rj[$wi].rise))
        }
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
        # Moves from rest reaching 90% of their top speed within maxT90, at least 'min' of them; ERROR when the 30 FPS run has none.
        'actorStarts' {
            $until = [double](Get-Prop $check 'until' 1e9)
            $maxT90 = [double](Get-Prop $check 'maxT90' 1e9)
            $min = [int](Get-Prop $check 'min' 1)
            $count = {
                param($actors)
                $who = @()
                foreach ($name in $actors.Keys) {
                    $ua = $actors[$name]
                    if ($ua.class -notlike "*$($check.class)*" -and $name -notlike "*$($check.class)*") { continue }
                    foreach ($s in @(Get-Starts $ua)) {
                        if ($s.t -le $until -and $null -ne $s.t90 -and $s.t90 -le $maxT90) { $who += "{0} at {1} s (t90 {2})" -f $name, (Format-Num $s.t), (Format-Num $s.t90 '0.000') }
                    }
                }
                , $who
            }
            $refWho = & $count $ctx.refActors
            $who = & $count $ctx.runActors
            if ($refWho.Count -eq 0) { return New-CheckResult $who.Count ">= $min" $null "the 30 FPS run sent no $($check.class) off: the take did not exercise it" }
            $note = if ($who.Count) { $who -join '; ' } else { "no $($check.class) got to speed from a standstill" }
            return New-CheckResult $who.Count ">= $min" ($who.Count -ge $min) ("{0} (30 FPS: {1})" -f $note, $refWho.Count)
        }
        # Unpaired starts (a boss's AI does not repeat): the median t90, against max and/or maxRatio x the 30 FPS median.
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
        }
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
            # Not moving at all is not the stall: the replay never set him off.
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

# A number from the probe's regress command, against fixed limits (min, max) and the 30 FPS value (ratioMin, ratioMax, maxDiff).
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

# The level an entry runs in; LS999 for a probe measure that runs anywhere.
function Get-EntryLevel($e) {
    if ($e.take) { return $e.take.Substring(0, 5) }
    if (-not $e.probe) { return [string]$e.level }
    if ($e.probe.level) { return $e.probe.level }
    if ([string](Get-Prop $e.probe 'args' '') -match 'take=(LS\d{3})') { $Matches[1] } else { 'LS999' }
}
