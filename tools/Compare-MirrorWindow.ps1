<#
.SYNOPSIS
    Compares two mirror-play pad traces and says where they first part beyond the noise of two games at 30 FPS.
.DESCRIPTION
    docs/findings/mirror-watcher.md. -A is the 30 FPS reference. The traces are aligned by a shared clock column
    when both have one (utc; -1 means not calibrated), else by every change of stick or buttons. -At is a Unix time
    on that clock or seconds since A's first row; without it the window ends at A's last row.
.PARAMETER From
    Never look before this time (the previous sync), same clock as -At.
.PARAMETER PassThru
    Return the result object instead of printing the report.
#>
param([string] $A, [string] $B, [double] $At = [double]::NaN, [double] $Seconds = 10, [double] $From = [double]::NaN,
    [string] $Known = "$PSScriptRoot\mirror-known.json", [string] $Report, [switch] $PassThru)
$ErrorActionPreference = 'Stop'

function Get-MirrorLines([string] $path) {
    # The game holds a live trace open for writing.
    $s = New-Object IO.FileStream($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try { (New-Object IO.StreamReader($s)).ReadToEnd() -split "`r?`n" } finally { $s.Dispose() }
}

# Rows as hashtables: T (the shared clock, else the game's own monotonic one), position, speed, mode, pad.
function Read-MirrorTrace([string] $path) {
    $lines = @(Get-MirrorLines $path)
    $col = @{}; $names = $lines[0] -split ','
    for ($i = 0; $i -lt $names.Count; $i++) { $col[$names[$i].Trim()] = $i }
    $shared = @('utc' | Where-Object { $col.ContainsKey($_) })[0]
    if ($shared -and -not ($lines | Where-Object { $_ -match '^\d.*,\d{6,}\.\d+$' } | Select-Object -First 1)) { $shared = $null }
    $time = if ($shared) { $col[$shared] } elseif ($col.ContainsKey('wall')) { $col['wall'] } else { $col['t'] }
    $rows = New-Object Collections.Generic.List[object]
    $inv = [Globalization.CultureInfo]::InvariantCulture
    for ($n = 1; $n -lt $lines.Count; $n++) {
        $v = $lines[$n] -split ','
        if ($v.Count -ne $names.Count) { continue } # the last line of a live trace may be half written
        $r = @{ T = [double]::Parse($v[$time], $inv) }
        if ($shared -and $r.T -lt 0) { continue } # before the clock was calibrated
        foreach ($k in 'x', 'y', 'z', 'yaw', 'vz', 'speed', 'lx', 'ly', 'rx', 'ry') { $r[$k] = [double]::Parse($v[$col[$k]], $inv) }
        $r.mode = [int]$v[$col['mode']]; $r.buttons = [int]$v[$col['buttons']]
        $rows.Add($r)
    }
    return @{ Rows = $rows.ToArray(); Shared = [bool]$shared }
}

# A stick as 0 (centred) or one of 8 directions, plus 8 when pushed fully.
function Get-StickKey([double] $x, [double] $y) {
    $m = [Math]::Sqrt($x * $x + $y * $y)
    if ($m -lt 0.05) { return 0 }
    $d = ([int][Math]::Round([Math]::Atan2($y, $x) / ([Math]::PI / 4)) + 8) % 8 + 1
    if ($m -ge 0.7) { return $d + 8 }
    return $d
}
function Get-InputKey($r) { '{0}|{1}|{2}' -f $r.buttons, (Get-StickKey $r.lx $r.ly), (Get-StickKey $r.rx $r.ry) }

function Get-InputEdges($rows) {
    $edges = New-Object Collections.Generic.List[object]
    $last = $null
    foreach ($r in $rows) {
        $k = Get-InputKey $r
        if ($null -ne $last -and $k -ne $last) { $edges.Add(@{ T = $r.T; Key = $k }) }
        $last = $k
    }
    return , $edges.ToArray()
}

# B's clock minus A's: the offset under which the most input changes of both traces coincide.
function Get-MirrorOffset($edgesA, $edgesB) {
    $byKey = @{}
    foreach ($e in $edgesB) { if (-not $byKey[$e.Key]) { $byKey[$e.Key] = New-Object Collections.Generic.List[double] }; $byKey[$e.Key].Add($e.T) }
    $residuals = {
        param($c)
        foreach ($e in $edgesA) {
            $best = $null
            foreach ($t in $byKey[$e.Key]) { $d = $t - $e.T - $c; if ([Math]::Abs($d) -le 0.1 -and ($null -eq $best -or [Math]::Abs($d) -lt [Math]::Abs($best))) { $best = $d } }
            if ($null -ne $best) { $best }
        }
    }
    $win = $null; $count = 0
    $anchors = @($edgesA | Select-Object -First 4) + @($edgesA | Select-Object -Last 4)
    foreach ($a in $anchors) {
        foreach ($t in $byKey[$a.Key]) {
            $c = $t - $a.T
            $n = @(& $residuals $c).Count
            if ($n -gt $count) { $count = $n; $win = $c }
        }
    }
    if ($null -eq $win) { return @{ Offset = $null; Matched = 0; Edges = @($edgesA).Count } }
    $r = @(& $residuals $win | Sort-Object)
    return @{ Offset = $win + $r[[int][Math]::Floor($r.Count / 2)]; Matched = $count; Edges = @($edgesA).Count }
}

# The index of the last row at or before t.
function Find-Row($rows, [double] $t) {
    $lo = 0; $hi = $rows.Count - 1
    while ($lo -lt $hi) { $mid = ($lo + $hi + 1) -shr 1; if ($rows[$mid].T -le $t) { $lo = $mid } else { $hi = $mid - 1 } }
    return $lo
}

# The row at t: position and speed interpolated, the rest from the row before.
function Get-RowAt($rows, [double] $t) {
    $i = Find-Row $rows $t
    $p = $rows[$i]; $q = $rows[[Math]::Min($i + 1, $rows.Count - 1)]
    $f = if ($q.T -gt $p.T) { [Math]::Max(0, [Math]::Min(1, ($t - $p.T) / ($q.T - $p.T))) } else { 0 }
    $r = $p.Clone()
    foreach ($k in 'x', 'y', 'z', 'speed') { $r[$k] = $p[$k] + ($q[$k] - $p[$k]) * $f }
    return $r
}

# The rows within +-w of t, with the interpolated ends.
function Get-Span($rows, [double] $t, [double] $w) {
    Get-RowAt $rows ($t - $w)
    for ($i = (Find-Row $rows ($t - $w)) + 1; $i -lt $rows.Count -and $rows[$i].T -le $t + $w; $i++) { $rows[$i] }
    Get-RowAt $rows ($t + $w)
}

function Get-Outside([double] $v, $values) {
    $m = $values | Measure-Object -Minimum -Maximum
    return [Math]::Max(0, [Math]::Max($m.Minimum - $v, $v - $m.Maximum))
}

# The first time the traces differ by more than timing noise, or $null. B is already on A's clock.
function Find-MirrorParting($ra, $rb, [double] $start, [double] $end) {
    $step = 1.0 / 60
    $p0 = Get-RowAt $ra $start; $q0 = Get-RowAt $rb $start
    $d0 = @(($q0.x - $p0.x), ($q0.y - $p0.y), ($q0.z - $p0.z))
    $since = @{ speed = $null; mode = $null; position = $null }
    $need = @{ speed = 0.045; mode = 0.095; position = 0.095 }
    # the window may open in motion, a frame apart
    $allowed = 8.0 + [Math]::Max($p0.speed, $q0.speed) / 30; $lastKey = Get-InputKey $p0; $inputsOff = 0; $samples = 0
    for ($t = $start; $t -le $end; $t += $step) {
        $p = Get-RowAt $ra $t; $q = Get-RowAt $rb $t; $samples++
        $key = Get-InputKey $p
        $v = [Math]::Max($p.speed, $q.speed)
        # One 30 FPS frame of travel per input change, and a unit a second of drift.
        if ($key -ne $lastKey) { $allowed += [Math]::Max($v, 100) / 30; $lastKey = $key }
        # A turn taken a frame apart leaves a heading difference that grows with the distance covered.
        $allowed += $step * (1 + 0.02 * $v)
        $sa = @(Get-Span $ra $t 0.05); $sb = @(Get-Span $rb $t 0.05)
        if (@($sb | ForEach-Object { Get-InputKey $_ }) -notcontains $key) { $inputsOff++ }
        $gap = [Math]::Sqrt([Math]::Pow($q.x - $p.x - $d0[0], 2) + [Math]::Pow($q.y - $p.y - $d0[1], 2) + [Math]::Pow($q.z - $p.z - $d0[2], 2))
        $bad = @{
            speed    = (Get-Outside $q.speed @($sa | ForEach-Object { $_.speed })) -gt 25 -and (Get-Outside $p.speed @($sb | ForEach-Object { $_.speed })) -gt 25
            mode     = @($sa | ForEach-Object { $_.mode }) -notcontains $q.mode -and @($sb | ForEach-Object { $_.mode }) -notcontains $p.mode
            position = $gap -gt $allowed
        }
        foreach ($m in 'speed', 'mode', 'position') {
            if (-not $bad[$m]) { $since[$m] = $null; continue }
            if ($null -eq $since[$m]) { $since[$m] = $t }
            if ($t - $since[$m] -ge $need[$m]) {
                return @{ T = $since[$m]; Measure = $m; Gap = $gap; Allowed = $allowed; InputsOff = $inputsOff / $samples }
            }
        }
    }
    if ($samples -and $inputsOff / $samples -gt 0.25) { return @{ T = $start; Measure = 'inputs'; InputsOff = $inputsOff / $samples } }
    return $null
}

# Stopped by something: in the air the fall is cancelled, on the ground the speed goes at once under a held stick.
function Test-Hit($rows, [double] $from, [double] $to) {
    for ($i = [Math]::Max(1, (Find-Row $rows $from)); $i -lt $rows.Count -and $rows[$i].T -le $to; $i++) {
        $p = $rows[$i - 1]; $r = $rows[$i]
        if ($r.mode -eq 3 -and $p.mode -eq 3 -and $p.vz -lt -30 -and $r.vz - $p.vz -gt 30) { return $true }
        if ($r.mode -eq 1 -and $p.mode -eq 1 -and $p.speed - $r.speed -gt 100 -and ($r.lx -or $r.ly) -and $r.buttons -eq $p.buttons) { return $true }
    }
    return $false
}

function Get-Angle([double] $d) { [Math]::Abs((($d + 540) % 360) - 180) }

# What was going on where they parted: tags, what differs, and one line naming it.
function Get-MirrorEvent($ra, $rb, $found, [double] $fpsA, [double] $fpsB) {
    $t = $found.T
    $p = Get-RowAt $ra $t; $q = Get-RowAt $rb $t
    $before = @(Get-Span $ra ($t - 0.5) 0.5)
    $tags = New-Object Collections.Generic.List[string]
    $mode = if ($p.mode -eq 5 -or $q.mode -eq 5) { 'glide' } elseif ($p.mode -eq 4 -or $q.mode -eq 4) { 'swim' }
        elseif ($p.mode -eq 3 -or $q.mode -eq 3) { 'air' } else { 'ground' }
    $tags.Add($mode)
    $stick = [Math]::Sqrt($p.lx * $p.lx + $p.ly * $p.ly)
    if ($p.buttons -band 0x4000) { $tags.Add('charge') }
    if (@($before | Where-Object { $_.buttons -band 0x1000 }).Count) { $tags.Add('jump') }
    if ($stick -lt 0.05) { $tags.Add('stop') }
    else {
        if ($stick -lt 0.7) { $tags.Add('light-stick') }
        if (@($before | Where-Object { $_.speed -lt 60 -and $_.mode -eq 1 }).Count) { $tags.Add('start-from-rest') }
        if (@($before | Where-Object { [Math]::Abs($_.lx) + [Math]::Abs($_.ly) -lt 0.05 }).Count) { $tags.Add('after-release') }
    }
    $long = @(Get-Span $ra ($t - 0.75) 0.75)
    for ($i = 1; $i -lt $long.Count; $i++) { if ($long[$i - 1].mode -eq 3 -and $long[$i].mode -eq 1) { $tags.Add('after-landing'); break } }
    if ((Get-Angle ((Get-RowAt $ra ($t + 0.3)).yaw - (Get-RowAt $ra ($t - 0.3)).yaw)) -gt 15) { $tags.Add('turn') }
    # A glancing hit shows as a difference only a moment later.
    $hitA = Test-Hit $ra ($t - 0.25) ($t + 0.15); $hitB = Test-Hit $rb ($t - 0.25) ($t + 0.15)
    if ($hitA -or $hitB) { $tags.Add('hit') }
    if ($hitA -xor $hitB) { $tags.Add($(if ($hitA) { 'hit-A' } else { 'hit-B' })) }

    # The largest speed difference in the 0.4 s after the parting.
    $measures = New-Object Collections.Generic.List[string]
    $measures.Add($found.Measure)
    $peak = @{ d = -1.0 }; $dz = 0.0; $yaw = 0.0
    $z0 = $q.z - $p.z
    for ($u = $t; $u -le $t + 0.4; $u += 1.0 / 60) {
        $pa = Get-RowAt $ra $u; $pb = Get-RowAt $rb $u
        if ([Math]::Abs($pa.speed - $pb.speed) -gt $peak.d) { $peak = @{ d = [Math]::Abs($pa.speed - $pb.speed); a = $pa.speed; b = $pb.speed } }
        $dz = [Math]::Max($dz, [Math]::Abs($pb.z - $pa.z - $z0)); $yaw = [Math]::Max($yaw, (Get-Angle ($pb.yaw - $pa.yaw)))
    }
    if ($peak.d -gt 25 -and -not $measures.Contains('speed')) { $measures.Add('speed') }
    if ($dz -gt 6) { $measures.Add('height') }
    if ($yaw -gt 10) { $measures.Add('heading') }

    $change = $null
    foreach ($e in (Get-InputEdges $ra)) { if ($e.T -le $t + 0.02) { $change = $e.T } }
    $words = @{ ground = 'on the ground'; air = 'in the air'; glide = 'gliding'; swim = 'swimming'; charge = 'charging'
        'start-from-rest' = 'start from rest'; stop = 'stick released'; turn = 'turning'; 'after-landing' = 'after landing'
        'after-release' = 'after a stick release'; 'hit-A' = "the $fpsA FPS game hit something"; 'hit-B' = "the $fpsB FPS game hit something" }
    $what = @($tags | Where-Object { $words.ContainsKey($_) } | ForEach-Object { $words[$_] }) -join ', '
    $sig = '{0}: {1:F0} vs {2:F0} units/s' -f $what, $peak.a, $peak.b
    if ($null -ne $change) { $sig += ' at +{0:F1} s' -f [Math]::Max(0, $t - $change) }
    return @{ Tags = $tags.ToArray(); Measures = $measures.ToArray(); Signature = $sig; A = $p; B = $q }
}

# The first entry of the table whose every condition the event meets.
function Get-KnownIssue($issues, $tags, $measures) {
    foreach ($i in $issues) {
        if (@($i.when.tags | Where-Object { $tags -notcontains $_ }).Count) { continue }
        if (@($i.when.not | Where-Object { $tags -contains $_ }).Count) { continue }
        if (-not @($i.when.measures | Where-Object { $measures -contains $_ }).Count) { continue }
        return $i
    }
}

function Get-Fps($rows, [double] $from, [double] $to) {
    $i = Find-Row $rows $from; $j = Find-Row $rows $to
    if ($rows[$j].T -le $rows[$i].T) { return 0 }
    return [Math]::Round(($j - $i) / ($rows[$j].T - $rows[$i].T))
}

# The character positions a game wrote beside its trace (lib/nearby.lua), by name; $null when there are none.
function Read-Near([string] $trace) {
    foreach ($path in ($trace -replace '_ref\.csv$', '_near.csv'), ($trace -replace '\.csv$', '_near.csv')) {
        if ($path -eq $trace -or -not (Test-Path -LiteralPath $path)) { continue }
        $byName = @{}
        $inv = [Globalization.CultureInfo]::InvariantCulture
        foreach ($line in Get-MirrorLines $path) {
            $v = $line -split ','
            if ($v.Count -ne 6 -or $v[0] -eq 'utc') { continue }
            if (-not $byName[$v[1]]) { $byName[$v[1]] = New-Object Collections.Generic.List[object] }
            $byName[$v[1]].Add(@{ T = [double]::Parse($v[0], $inv); class = $v[2]; x = [double]::Parse($v[3], $inv); y = [double]::Parse($v[4], $inv); z = [double]::Parse($v[5], $inv) })
        }
        return $byName
    }
}

# The characters within reach of the contact point in either game, nearest first: how far each was from it, and how
# far apart the two games had it (-1: the other game did not have it near Spyro).
function Get-Contact($nearA, $nearB, [double] $tA, [double] $tB, $point, [double] $reach = 250) {
    $at = {
        param($rows, $t)
        $best = $null
        foreach ($r in $rows) { if ([Math]::Abs($r.T - $t) -le 0.25 -and ($null -eq $best -or [Math]::Abs($r.T - $t) -lt [Math]::Abs($best.T - $t))) { $best = $r } }
        $best
    }
    $distance = { param($p, $q) [Math]::Sqrt([Math]::Pow($p.x - $q.x, 2) + [Math]::Pow($p.y - $q.y, 2) + [Math]::Pow($p.z - $q.z, 2)) }
    $all = foreach ($name in @($nearA.Keys) + @($nearB.Keys) | Sort-Object -Unique) {
        $p = & $at $nearA[$name] $tA; $q = & $at $nearB[$name] $tB
        if (-not $p -and -not $q) { continue }
        $da = if ($p) { & $distance $p $point } else { -1 }
        $db = if ($q) { & $distance $q $point } else { -1 }
        $closest = @($da, $db | Where-Object { $_ -ge 0 } | Sort-Object)[0]
        if ($closest -gt $reach) { continue }
        $apart = if ($p -and $q) { & $distance $p $q } else { -1 }
        [pscustomobject]@{ Name = $name; Class = $(if ($p) { $p.class } else { $q.class }); DistA = $da; DistB = $db; Apart = $apart; Closest = $closest
            A = $p; B = $q }
    }
    return , @($all | Sort-Object Closest)
}

# The nearest character the two games had in different places.
function Get-PartedCharacter($contact, [double] $tolerance = 30) {
    @($contact | Where-Object { $_.Apart -lt 0 -or $_.Apart -gt $tolerance })[0]
}

# verdict: noise (no parting), known, unknown, world parted (something he hit was elsewhere), or unusable (no alignment, or the pads got different input).
function Compare-Mirror([string] $pathA, [string] $pathB, [double] $at, [double] $seconds, [double] $notBefore, $issues) {
    $a = Read-MirrorTrace $pathA; $b = Read-MirrorTrace $pathB
    $ra = $a.Rows; $rb = $b.Rows
    if ($ra.Count -lt 2 -or $rb.Count -lt 2) { return @{ Verdict = 'unusable'; Why = 'a trace has no rows' } }
    $shared = $a.Shared -and $b.Shared -and $ra[0].T -lt $rb[-1].T -and $rb[0].T -lt $ra[-1].T
    # Times are given on the shared clock (Unix seconds) or as seconds into A, and reported as the latter.
    $origin = $ra[0].T
    if ($at -gt 1e8) { $at -= $origin }
    if ($notBefore -gt 1e8) { $notBefore -= $origin }
    $end = if ([double]::IsNaN($at)) { $ra[-1].T } else { [Math]::Min($origin + $at, $ra[-1].T) }
    $start = [Math]::Max($end - $seconds, $ra[0].T)
    if (-not [double]::IsNaN($notBefore)) { $start = [Math]::Max($start, $origin + $notBefore) }
    $result = @{ A = $pathA; B = $pathB; Aligned = 'shared clock'; Offset = 0.0; Start = $start - $origin; End = $end - $origin; Origin = $origin }
    if (-not $shared) {
        $ea = @((Get-InputEdges $ra) | Where-Object { $_.T -ge $start - 0.5 -and $_.T -le $end })
        $o = Get-MirrorOffset $ea (Get-InputEdges $rb)
        if ($null -eq $o.Offset) { $result.Verdict = 'unusable'; $result.Why = 'no input change in the window matches between the traces'; return $result }
        $result.Offset = $o.Offset; $result.Aligned = "$($o.Matched) of $($o.Edges) input changes"
        $rb = @(foreach ($r in $rb) { $c = $r.Clone(); $c.T = $r.T - $o.Offset; $c })
    }
    $end = [Math]::Min($end, $rb[-1].T); $start = [Math]::Max($start, $rb[0].T)
    $result.FpsA = Get-Fps $ra $start $end; $result.FpsB = Get-Fps $rb $start $end
    $found = Find-MirrorParting $ra $rb $start $end
    if (-not $found) { $result.Verdict = 'noise'; return $result }
    $result.Time = $found.T - $origin
    if ($found.Measure -eq 'inputs' -or $found.InputsOff -gt 0.25) {
        $result.Verdict = 'unusable'; $result.Why = 'the two games read different input ({0:P0} of samples)' -f $found.InputsOff; return $result
    }
    $e = Get-MirrorEvent $ra $rb $found $result.FpsA $result.FpsB
    $result.Signature = $e.Signature; $result.Tags = $e.Tags; $result.Measures = $e.Measures
    $result.Gap = $found.Gap; $result.Allowed = $found.Allowed; $result.RowA = $e.A; $result.RowB = $e.B
    $known = Get-KnownIssue $issues $e.Tags $e.Measures
    $result.Verdict = if ($known) { 'known' } else { 'unknown' }
    $result.Known = $known
    if ($e.Tags -contains 'hit') {
        $nearA = Read-Near $pathA; $nearB = Read-Near $pathB
        if ($null -ne $nearA -and $null -ne $nearB) {
            $point = if ($e.Tags -contains 'hit-A') { $e.A } else { $e.B }
            $result.Contact = Get-Contact $nearA $nearB $found.T ($found.T + $result.Offset) $point
            $result.Character = Get-PartedCharacter $result.Contact
            if ($result.Character) { $result.Verdict = 'world parted'; $result.Known = $null }
        }
    }
    return $result
}

function Format-MirrorReport($r) {
    "# Mirror comparison: $($r.Verdict)"
    ''
    "- A: ``$($r.A)`` ($($r.FpsA) FPS); B: ``$($r.B)`` ($($r.FpsB) FPS)"
    if ($null -ne $r.Start) { "- Window: {0:F2}-{1:F2} s; aligned by {2} (offset {3:F3} s)" -f $r.Start, $r.End, $r.Aligned, $r.Offset }
    if ($r.Why) { "- $($r.Why)" }
    if ($r.Verdict -eq 'noise') { '- The traces do not part beyond timing noise.' }
    if ($r.Signature) {
        "- **$($r.Signature)**"
        "- Parted at {0:F2} s; gap {1:F1} units (noise allows {2:F1})" -f $r.Time, $r.Gap, $r.Allowed
        "- Differs in: $($r.Measures -join ', '); tags: $($r.Tags -join ', ')"
        '',  '| | stick | buttons | mode | speed | height |', '|---|---|---|---|---|---|'
        foreach ($s in @(@('A', $r.RowA), @('B', $r.RowB))) {
            '| {0} | {1:F2}, {2:F2} | {3} | {4} | {5:F0} | {6:F1} |' -f $s[0], $s[1].lx, $s[1].ly, $s[1].buttons, $s[1].mode, $s[1].speed, $s[1].z
        }
    }
    if ($r.Tags -contains 'hit') {
        ''
        if ($null -eq $r.Contact) { 'Characters: no positions were recorded, so what he hit is not known.' }
        elseif (-not @($r.Contact).Count) { 'Characters: none near the contact point in either game: geometry or a prop.' }
        else {
            '| character near the contact | from it in A | from it in B | apart between A and B |'
            '|---|---|---|---|'
            $show = { param($d) if ($d -lt 0) { 'not near' } else { '{0:F0}' -f $d } }
            foreach ($c in @($r.Contact) | Select-Object -First 4) { '| {0} ({1}) | {2} | {3} | {4} |' -f $c.Name, $c.Class, (& $show $c.DistA), (& $show $c.DistB), (& $show $c.Apart) }
        }
        if ($r.Character) { '', "World parted: **$($r.Character.Name)** was in another place in the two games. Not Spyro's movement; whether the character moves differently with the framerate is the question." }
    }
    if ($r.Known) {
        $k = $r.Known
        $switch = if ($k.switch) { ", $($k.switch)" } else { '' }
        '', "Known: **$($k.id)**, $($k.title) ($($k.doc)$switch); $($k.status)."
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    if (-not $A -or -not $B) { throw 'Give -A and -B (pad traces).' }
    $issues = @((Get-Content -Raw -LiteralPath $Known | ConvertFrom-Json).issues)
    $res = Compare-Mirror (Resolve-Path -LiteralPath $A).Path (Resolve-Path -LiteralPath $B).Path $At $Seconds $From $issues
    $text = @(Format-MirrorReport $res)
    if ($Report) { Set-Content -LiteralPath $Report -Value $text -Encoding UTF8 }
    if ($PassThru) { $res } else { $text }
}
