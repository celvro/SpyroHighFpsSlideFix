<#
.SYNOPSIS
    Offline: Sheila's moves from tools\tests\game\char_sheila.ps1's CSVs (cap<N>.csv, one per cap) as a table of
    heights, distances, speeds and times, one column per cap and pass (docs/findings/char-sheila.md).
#>
param([Parameter(Mandatory)] [string] $Dir, [switch] $Regression)
# -Regression: also one "REGRESSION <cap> kickLength <diff> <limit> PASS|FAIL|ERROR <note>" line per cap for the kick
# (walkkick3) against the 30 FPS run, for tools\Test-Regressions.ps1's script entry subchar-melee.
$ErrorActionPreference = 'Stop'
$inv = [Globalization.CultureInfo]::InvariantCulture

function Get-Moves([string] $path) {
    $rows = Import-Csv $path
    foreach ($r in $rows) {
        foreach ($k in 't','dt','x','y','z','vx','vy','vz','yaw') { $r.$k = [double]::Parse($r.$k, $inv) }
        $r.mode = [int]$r.mode
        $r.pass = [int]$r.pass
    }
    # Heights from where she stood when the move started (a start off the level's spawn is a few units off its floor).
    foreach ($g in ($rows | Group-Object move, pass)) { $z0 = $g.Group[0].z; foreach ($r in $g.Group) { $r.z -= $z0 } }
    return $rows | Group-Object move, pass
}

function Hs($r) { [math]::Sqrt($r.vx * $r.vx + $r.vy * $r.vy) }
function Hd($a, $b) { [math]::Sqrt(($a.x - $b.x) * ($a.x - $b.x) + ($a.y - $b.y) * ($a.y - $b.y)) }
function AngDiff([double] $a, [double] $b) { $d = ($a - $b) % 360; if ($d -gt 180) { $d -= 360 }; if ($d -lt -180) { $d += 360 }; $d }

# The kick of a walkkick*3 move (kicked at 0.4 s while walking): from the first frame her speed drops (the kick holds
# her at 0.65 x 315 = 204.75) to the frame it ends. That frame is one engine braking frame with no acceleration, at every
# cap: the first frame, at least 0.2 s after the start, whose speed drops by more than 0.5 from the frame before
# (30 FPS: 204.4 -> 105.6, two 1/60 s braking steps; 320: 206.8 -> 196.0). $null when either is missing.
function Get-Kick($rows) {
    $start = $null; $prev = $null; $prevRow = $null
    foreach ($r in $rows) {
        if ($r.t -lt 0.4) { continue }
        $s = Hs $r
        if (-not $start) { if ($null -ne $prev -and $s -lt $prev - 1) { $start = $r } }
        elseif ($r.t -gt $start.t + 0.2 -and $s -lt $prev - 0.5) {
            # after the kick: the braking frame's speed, the speed 1/30 s after it began, and the distance covered in the
            # 0.2 s from its start (the row before it; 0.5 s reaches a bump near home x = 0 that deflects her)
            $later = $rows | Where-Object { $_.t -ge $prevRow.t + 1 / 30 - 1e-4 } | Select-Object -First 1
            # the position 0.2 s (six 30 FPS frames) after the braking frame began, interpolated between rows
            $at = $prevRow.t + 0.2
            $i2 = [array]::IndexOf($rows, ($rows | Where-Object { $_.t -ge $at - 1e-4 } | Select-Object -First 1))
            $dist = $null
            if ($i2 -ge 1) {
                $b = $rows[$i2]; $a = $rows[$i2 - 1]
                $f = if ($b.t -gt $a.t) { [math]::Min(1, [math]::Max(0, ($at - $a.t) / ($b.t - $a.t))) } else { 1 }
                $p = @{ x = $a.x + ($b.x - $a.x) * $f; y = $a.y + ($b.y - $a.y) * $f }
                $dist = Hd $p $prevRow
            }
            $after30 = if ($later) { Hs $later } else { $null }
            return @{ start = $start.t; end = $r.t; length = $r.t - $start.t; dip = $prev - $s; after = $s; after30 = $after30; dist = $dist }
        }
        $prev = $s; $prevRow = $r
    }
    return $null
}

# Walking (1) after a frame in the air: the landing. Air = any other mode (3 falling).
function Get-Air($rows) {
    $first = $null; $land = $null; $peak = $rows[0]
    foreach ($r in $rows) {
        if ($null -eq $first -and $r.mode -ne 1) { $first = $r }
        if ($first -and $null -eq $land -and $r.mode -eq 1 -and $r.t -gt $first.t) { $land = $r }
        if ($r.z -gt $peak.z) { $peak = $r }
    }
    [pscustomobject]@{ Takeoff = $first; Land = $land; Peak = $peak }
}

function Measure-Move([string] $name, $rows) {
    $m = [ordered]@{}
    switch -Regex ($name) {
        '^(walk|sidestart)$' {
            $release = if ($name -eq 'walk') { 1.4 } else { 1.0 }
            $hold = @($rows | Where-Object { $_.t -lt $release })
            $onset = $hold | Where-Object { (Hd $_ $rows[0]) -gt 0.5 } | Select-Object -First 1
            $top = ($hold | ForEach-Object { Hs $_ } | Measure-Object -Maximum).Maximum
            $m['start (s, moved 0.5)'] = if ($onset) { $onset.t } else { $null }
            foreach ($f in 0.5, 0.9) {
                $hit = $hold | Where-Object { (Hs $_) -ge $f * 315 } | Select-Object -First 1
                $m["t to $([int]($f*100))% of 315 (s)"] = if ($hit) { $hit.t } else { $null }
            }
            $m['top speed'] = $top
            if ($onset) {
                $at = $rows | Where-Object { $_.t -ge $onset.t + 0.5 } | Select-Object -First 1
                $m['dist first 0.5 s'] = Hd $at $onset
            }
            $rel = $rows | Where-Object { $_.t -ge $release } | Select-Object -First 1
            $end = $rows[-1]
            $m['dist at release'] = Hd $rel $rows[0]
            $m['stop distance'] = Hd $end $rel
            $stopped = $rows | Where-Object { $_.t -gt $release -and (Hs $_) -lt 1 } | Select-Object -First 1
            $m['stop time (s)'] = if ($stopped) { $stopped.t - $release } else { $null }
            $m['final speed'] = Hs $end
            if ($name -eq 'sidestart') {
                $y0 = $rows[0].yaw
                $m['yaw turned at 0.3 s'] = [math]::Abs((AngDiff ($rows | Where-Object { $_.t -ge 0.3 } | Select-Object -First 1).yaw $y0))
                $m['yaw turned at release'] = [math]::Abs((AngDiff $rel.yaw $y0))
            }
        }
        '^turn$' {
            $at = $rows | Where-Object { $_.t -ge 0.6 } | Select-Object -First 1
            $after = @($rows | Where-Object { $_.t -ge 0.6 -and $_.t -lt 1.4 })
            $target = [math]::Abs((AngDiff $after[-1].yaw $at.yaw))
            $m['speed at 0.6 s (W to D)'] = Hs $at
            $m['yaw turned by 1.4 s'] = $target
            foreach ($f in 0.5, 0.9) {
                $hit = $after | Where-Object { [math]::Abs((AngDiff $_.yaw $at.yaw)) -ge $f * $target } | Select-Object -First 1
                $m["t to $([int]($f*100))% of turn (s)"] = if ($hit) { $hit.t - 0.6 } else { $null }
            }
            $m['min speed in turn'] = ($after | ForEach-Object { Hs $_ } | Measure-Object -Minimum).Minimum
            $m['dist 0.6-1.4 s'] = Hd $after[-1] $at
        }
        '^ex\d+$' {
            $fall = $rows | Where-Object { $_.mode -ne 1 } | Select-Object -First 1
            $m['walked before a drop'] = if ($fall) { Hd $fall $rows[0] } else { $null }
            $m['max horiz moved'] = ($rows | ForEach-Object { Hd $_ $rows[0] } | Measure-Object -Maximum).Maximum
            $m['lowest z'] = ($rows | Measure-Object z -Minimum).Minimum
        }
        '^walkkick.*3$' {
            # Kicked at 0.4 s: Get-Kick
            $k = Get-Kick $rows
            $m['kick from (s)'] = if ($k) { $k.start } else { $null }
            $m['kick to (s)'] = if ($k) { $k.end } else { $null }
            $m['kick length (s)'] = if ($k) { $k.length } else { $null }
            $m['speed lost at its end'] = if ($k) { $k.dip } else { $null }
            $m['speed after its braking frame'] = if ($k) { $k.after } else { $null }
            $m['speed 1/30 s after it'] = if ($k) { $k.after30 } else { $null }
            $m['dist 0.2 s from it'] = if ($k) { $k.dist } else { $null }
        }
        '^walkkick.*2$' {
            # Kicked at 0.5 s: the kick holds her at 0.65 x 315 = 204.75 while it lasts.
            $k = @($rows | Where-Object { $_.t -ge 0.5 -and [math]::Abs((Hs $_) - 204.75) -lt 0.5 })
            $m['kick speed from (s)'] = if ($k) { $k[0].t } else { $null }
            $m['kick speed to (s)'] = if ($k) { $k[-1].t } else { $null }
            $m['kick speed for (s)'] = if ($k) { ($k | Measure-Object dt -Sum).Sum } else { 0 }
            $m['speed at 0.5 s'] = Hs ($rows | Where-Object { $_.t -ge 0.5 } | Select-Object -First 1)
            $e = $rows | Where-Object { $_.t -ge 1.25 } | Select-Object -First 1
            $m['dist 0.5 to 1.25 s'] = Hd $e ($rows | Where-Object { $_.t -ge 0.5 } | Select-Object -First 1)
        }
        '^walkkick$|^walkkicklmb$' {
            # The kick at 0.8 s while walking at 315: m_moveScalar 0.65 slows her while it lasts.
            $press = $rows | Where-Object { $_.t -ge 0.8 } | Select-Object -First 1
            $after = @($rows | Where-Object { $_.t -ge 0.8 -and $_.t -lt 2.0 })
            $slow = $after | Where-Object { (Hs $_) -lt 300 } | Select-Object -First 1
            $m['speed at press'] = Hs $press
            $m['slowed below 300 at (s)'] = if ($slow) { $slow.t } else { $null }
            $m['min speed'] = ($after | ForEach-Object { Hs $_ } | Measure-Object -Minimum).Minimum
            if ($slow) {
                $back = $after | Where-Object { $_.t -gt $slow.t -and (Hs $_) -ge 314 } | Select-Object -First 1
                $m['back to 314 at (s)'] = if ($back) { $back.t } else { $null }
                $m['slow for (s)'] = if ($back) { $back.t - $slow.t } else { $null }
            }
            $end = $rows | Where-Object { $_.t -ge 2.0 } | Select-Object -First 1
            $m['dist 0.8 to 2.0 s'] = Hd $end $press
        }
        '^kick' {
            $mv = $rows | Where-Object { (Hd $_ $rows[0]) -gt 0.5 } | Select-Object -First 1
            $m['first moved at (s)'] = if ($mv) { $mv.t } else { $null }
            $m['max horiz moved'] = ($rows | ForEach-Object { Hd $_ $rows[0] } | Measure-Object -Maximum).Maximum
            $m['max z'] = ($rows | Measure-Object z -Maximum).Maximum
            $m['final moved'] = Hd $rows[-1] $rows[0]
        }
        default {
            $air = Get-Air $rows
            $base = if ($air.Takeoff) { $air.Takeoff } else { $rows[0] }
            $m['takeoff (s)'] = if ($air.Takeoff) { $air.Takeoff.t } else { $null }
            $m['peak height'] = $air.Peak.z
            $m['peak at (s)'] = $air.Peak.t
            $m['landed at (s)'] = if ($air.Land) { $air.Land.t } else { $null }
            $m['air time (s)'] = if ($air.Land -and $air.Takeoff) { $air.Land.t - $air.Takeoff.t } else { $null }
            $m['max fall speed'] = - ($rows | Measure-Object vz -Minimum).Minimum
            if ($name -in 'runjump') {
                $m['jump length'] = if ($air.Land -and $air.Takeoff) { Hd $air.Land $air.Takeoff } else { $null }
                $m['speed at takeoff'] = if ($air.Takeoff) { Hs $air.Takeoff } else { $null }
            }
            if ($name -eq 'double') {
                # The second press at 0.45 s: the highest point after it, and the rise it added.
                $p2 = $rows | Where-Object { $_.t -ge 0.45 } | Select-Object -First 1
                $peak2 = ($rows | Where-Object { $_.t -ge 0.45 } | Measure-Object z -Maximum).Maximum
                $m['z at 2nd press'] = $p2.z
                $m['peak after 2nd press'] = $peak2
            }
            if ($name -like 'bounce*') {
                # The jump off the first landing: the first air frame after she walked again.
                $land = $air.Land
                $second = if ($land) { $rows | Where-Object { $_.t -gt $land.t -and $_.mode -ne 1 } | Select-Object -First 1 } else { $null }
                $m['ground time before 2nd (s)'] = if ($second) { $second.t - $land.t } else { $null }
                $m['2nd vz at takeoff'] = if ($second) { $second.vz } else { $null }
                $m['2nd max vz'] = if ($second) { ($rows | Where-Object { $_.t -ge $second.t } | Measure-Object vz -Maximum).Maximum } else { $null }
                $m['2nd peak height'] = if ($second) { ($rows | Where-Object { $_.t -ge $second.t } | Measure-Object z -Maximum).Maximum } else { $null }
            }
            if ($name -eq 'stomp') {
                $f = $rows | Where-Object { $_.t -ge 0.8 } | Select-Object -First 1
                $m['z at F'] = $f.z
                $m['F to landing (s)'] = if ($air.Land) { $air.Land.t - $f.t } else { $null }
            }
            $m['final horiz moved'] = Hd $rows[-1] $rows[0]
        }
    }
    return $m
}

$files = Get-ChildItem $Dir -Filter 'cap*.csv' | Sort-Object { [int]($_.BaseName -replace '\D', '') }
$table = [ordered]@{} # move -> metric -> column -> value
$columns = @()
foreach ($file in $files) {
    $cap = $file.BaseName -replace '^cap', ''
    foreach ($g in Get-Moves $file.FullName) {
        $rows = @($g.Group)
        $name = $rows[0].move
        $col = "$cap/$($rows[0].pass)"
        if ($columns -notcontains $col) { $columns += $col }
        $fps = 1 / (($rows | Where-Object { $_.dt -gt 0 } | Measure-Object dt -Average).Average)
        $metrics = Measure-Move $name $rows
        $metrics['fps'] = $fps
        # A fall out of the level (mode 0, or 500 below home) spoils this move and her input for ~20 s after.
        $metrics['DIED'] = if (@($rows | Where-Object { $_.mode -eq 0 -or $_.z -lt -500 }).Count) { 1 } else { 0 }
        # Anim montages (the kick does not move her): when each started and how long it played.
        if ($rows[0].PSObject.Properties['anim']) {
            $names = $rows | ForEach-Object { if ($_.anim -and $_.anim -ne '?') { $_.anim } } | Sort-Object -Unique
            foreach ($n in $names) {
                $on = @($rows | Where-Object { $_.anim -eq $n })
                $metrics["montage $n at (s)"] = $on[0].t
                $metrics["montage $n for (s)"] = ($on | Measure-Object dt -Sum).Sum
            }
        }
        # Abilities (SP3_CharacterComponent's active flags): when each first came on and how long it stayed on.
        if ($rows[0].PSObject.Properties['abil']) {
            $names = $rows | ForEach-Object { if ($_.abil -and $_.abil -ne '?') { $_.abil -split '\+' } } | Sort-Object -Unique
            foreach ($n in $names) {
                $on = @($rows | Where-Object { ($_.abil -split '\+') -contains $n })
                $metrics["$n on at (s)"] = $on[0].t
                $metrics["$n on for (s)"] = ($on | Measure-Object dt -Sum).Sum
            }
        }
        if (-not $table.Contains($name)) { $table[$name] = [ordered]@{} }
        foreach ($k in $metrics.Keys) {
            if (-not $table[$name].Contains($k)) { $table[$name][$k] = @{} }
            $table[$name][$k][$col] = $metrics[$k]
        }
    }
}

$lines = @()
$lines += '| move | metric | ' + ($columns -join ' | ') + ' |'
$lines += '|---|---|' + (($columns | ForEach-Object { '---:' }) -join '|') + '|'
foreach ($move in $table.Keys) {
    foreach ($metric in $table[$move].Keys) {
        $cells = foreach ($c in $columns) {
            $v = $table[$move][$metric][$c]
            if ($null -eq $v) { '' } else { ([double]$v).ToString('0.###', $inv) }
        }
        $lines += "| $move | $metric | " + ($cells -join ' | ') + ' |'
    }
}
$lines | Set-Content -Encoding utf8 (Join-Path $Dir 'moves.md')
$lines | ForEach-Object { Write-Host $_ }

if ($Regression) {
    # Every pass of walkkick3 at each cap, the mean against the 30 FPS run's: within a frame at that cap plus 0.001 s (0.0041 at 320, 0.0093 at 120;
    # unfixed, 0.050 s short at 120 and 320).
    $caps = @{}
    foreach ($f in Get-ChildItem $Dir -Filter 'cap*.csv') {
        $cap = [int]($f.BaseName -replace '^cap', '')
        $rows = @(Import-Csv $f.FullName | Where-Object { $_.move -eq 'walkkick3' })
        foreach ($r in $rows) { foreach ($k in 't', 'dt', 'vx', 'vy', 'x', 'y') { $r.$k = [double]::Parse($r.$k, $inv) } }
        $kicks = @($rows | Group-Object pass | ForEach-Object { Get-Kick $_.Group } | Where-Object { $_ })
        $lengths = @($kicks | ForEach-Object { $_.length })
        $dists = @($kicks | Where-Object { $null -ne $_.dist } | ForEach-Object { $_.dist })
        $dts = @($rows | Where-Object { $_.dt -gt 0 } | ForEach-Object { $_.dt })
        $caps[$cap] = @{ lengths = $lengths; dists = $dists; fps = $(if ($dts.Count) { $dts.Count / ($dts | Measure-Object -Sum).Sum } else { 0 }) }
    }
    # Her stop from full walk speed (the walk move, W released at 1.4 s), for entry sheila-braking (-Only walk):
    # FIX_BRAKING_30FPS, within 1.5 units of the 30 FPS run (unfixed 16.5 at 320 against 10.3; docs/findings/braking.md).
    $stops = @{}
    foreach ($file in $files) {
        $cap = [int]($file.BaseName -replace '^cap', '')
        foreach ($g in Get-Moves $file.FullName) {
            $rows = @($g.Group)
            if ($rows[0].move -ne 'walk') { continue }
            # From her last frame at full speed (the release reaches the game a frame or two after 1.4 s, more at 30 FPS:
            # counting from 1.4 s adds ~20 units of walking at 30) to the end.
            $full = $rows | Where-Object { $_.t -ge 1.0 -and (Hs $_) -ge 314 } | Select-Object -Last 1
            if (-not $full) { continue }
            if (-not $stops.ContainsKey($cap)) { $stops[$cap] = @{ d = @(); fps = @() } }
            $stops[$cap].d += Hd $rows[-1] $full
            $stops[$cap].fps += 1 / (($rows | Where-Object { $_.dt -gt 0 } | Measure-Object dt -Average).Average)
        }
    }
    if ($stops.Count) {
        if (-not $stops.ContainsKey(30)) { Write-Output 'REGRESSION - stopDist - - ERROR no walk stop in a 30 FPS run' }
        else {
            $refS = ($stops[30].d | Measure-Object -Average).Average
            foreach ($cap in ($stops.Keys | Where-Object { $_ -ne 30 } | Sort-Object)) {
                $meanS = ($stops[$cap].d | Measure-Object -Average).Average
                $ds = $meanS - $refS
                $okS = if ([math]::Abs($ds) -le 1.5) { 'PASS' } else { 'FAIL' }
                Write-Output ('REGRESSION {0} stopDist {1} +-1.5 {2} stop from 315 {3} vs {4} at 30 ({5} stops); run at {6:F0} FPS' -f $cap,
                    $ds.ToString('+0.00;-0.00', $inv), $okS, $meanS.ToString('0.00', $inv), $refS.ToString('0.00', $inv), $stops[$cap].d.Count,
                    ($stops[$cap].fps | Measure-Object -Average).Average)
            }
        }
    }
    # Her double jump with Space held (the double move: second press at 0.45 s, held to 1.2 s), for entry
    # subchar-double-jump: the height the second jump adds, from the frame before its vz jump to the peak after it.
    # The native double jump has no hold boost (56.0 at 30), and FIX_SUBCHAR_HELD_JUMP must not give it one
    # (before 2026-12-14's correction it added three: peak 173-193 at 320 against 127.6). Within 3% of 30 FPS.
    $doubles = @{}
    foreach ($file in $files) {
        $cap = [int]($file.BaseName -replace '^cap', '')
        foreach ($g in Get-Moves $file.FullName) {
            $rows = @($g.Group)
            if ($rows[0].move -ne 'double') { continue }
            $i = 1
            while ($i -lt $rows.Count -and -not ($rows[$i].t -ge 0.3 -and $rows[$i].vz - $rows[$i - 1].vz -gt 150)) { $i++ }
            if ($i -ge $rows.Count) { continue }
            $peak = ($rows[$i..($rows.Count - 1)] | Measure-Object z -Maximum).Maximum
            if (-not $doubles.ContainsKey($cap)) { $doubles[$cap] = @{ d = @(); fps = @() } }
            $doubles[$cap].d += $peak - $rows[$i - 1].z
            $doubles[$cap].fps += 1 / (($rows | Where-Object { $_.dt -gt 0 } | Measure-Object dt -Average).Average)
        }
    }
    if ($doubles.Count) {
        if (-not $doubles.ContainsKey(30)) { Write-Output 'REGRESSION - doubleAdds - - ERROR no double jump in a 30 FPS run' }
        else {
            $refJ = ($doubles[30].d | Measure-Object -Average).Average
            foreach ($cap in ($doubles.Keys | Where-Object { $_ -ne 30 } | Sort-Object)) {
                $meanJ = ($doubles[$cap].d | Measure-Object -Average).Average
                $pctJ = 100 * ($meanJ - $refJ) / $refJ
                $okJ = if ([math]::Abs($pctJ) -le 3) { 'PASS' } else { 'FAIL' }
                Write-Output ('REGRESSION {0} doubleAdds {1}% +-3% {2} held double jump adds {3} vs {4} at 30 ({5} jumps); run at {6:F0} FPS' -f $cap,
                    $pctJ.ToString('+0.0;-0.0', $inv), $okJ, $meanJ.ToString('0.00', $inv), $refJ.ToString('0.00', $inv), $doubles[$cap].d.Count,
                    ($doubles[$cap].fps | Measure-Object -Average).Average)
            }
        }
    }
    # Her bounce jump (jump again right after landing; moves bounce*), for entry subchar-bounce-jump: the peak after
    # the second takeoff. 392.12 at 30 and 320, held or tapped, held-jump fix on or off (2026-12-14). Within 2% of 30 FPS.
    $bounces = @{}
    foreach ($file in $files) {
        $cap = [int]($file.BaseName -replace '^cap', '')
        foreach ($g in Get-Moves $file.FullName) {
            $rows = @($g.Group)
            if ($rows[0].move -notlike 'bounce*') { continue }
            $mm = Measure-Move $rows[0].move $rows
            if ($null -eq $mm['2nd peak height']) { continue }
            if (-not $bounces.ContainsKey($cap)) { $bounces[$cap] = @{ d = @(); fps = @() } }
            $bounces[$cap].d += $mm['2nd peak height']
            $bounces[$cap].fps += 1 / (($rows | Where-Object { $_.dt -gt 0 } | Measure-Object dt -Average).Average)
        }
    }
    if ($bounces.Count) {
        if (-not $bounces.ContainsKey(30)) { Write-Output 'REGRESSION - bouncePeak - - ERROR no bounce jump in a 30 FPS run' }
        else {
            $refB = ($bounces[30].d | Measure-Object -Average).Average
            foreach ($cap in ($bounces.Keys | Where-Object { $_ -ne 30 } | Sort-Object)) {
                $meanB = ($bounces[$cap].d | Measure-Object -Average).Average
                $pctB = 100 * ($meanB - $refB) / $refB
                $okB = if ([math]::Abs($pctB) -le 2) { 'PASS' } else { 'FAIL' }
                Write-Output ('REGRESSION {0} bouncePeak {1}% +-2% {2} bounce jump peak {3} vs {4} at 30 ({5} jumps); run at {6:F0} FPS' -f $cap,
                    $pctB.ToString('+0.0;-0.0', $inv), $okB, $meanB.ToString('0.00', $inv), $refB.ToString('0.00', $inv), $bounces[$cap].d.Count,
                    ($bounces[$cap].fps | Measure-Object -Average).Average)
            }
        }
    }
    $anyKick = @($caps.Values | Where-Object { $_.lengths.Count }).Count
    if (-not $anyKick -and ($stops.Count -or $doubles.Count -or $bounces.Count)) { return }
    if (-not $caps.ContainsKey(30) -or -not $caps[30].lengths.Count) { Write-Output 'REGRESSION - kickLength - - ERROR no kick in a 30 FPS run'; return }
    $ref = ($caps[30].lengths | Measure-Object -Average).Average
    foreach ($cap in ($caps.Keys | Where-Object { $_ -ne 30 } | Sort-Object)) {
        $c = $caps[$cap]
        if (-not $c.lengths.Count) { Write-Output "REGRESSION $cap kickLength - - ERROR no kick found"; continue }
        $mean = ($c.lengths | Measure-Object -Average).Average
        $d = $mean - $ref
        $limit = 1 / $cap + 0.001
        $ok = if ([math]::Abs($d) -le $limit) { 'PASS' } else { 'FAIL' }
        Write-Output ('REGRESSION {0} kickLength {1} {2} {3} kick {4} s vs {5} at 30 ({6} kicks); run at {7:F0} FPS' -f $cap,
            $d.ToString('+0.0000;-0.0000', $inv), ('+-' + $limit.ToString('0.0000', $inv)), $ok, $mean.ToString('0.000', $inv), $ref.ToString('0.000', $inv), $c.lengths.Count, $c.fps)
        # The braking frame at the kick's end: the distance covered in the 0.2 s from its start, within 2.5 units of 30 FPS
        # (fixed, 1.4-1.75 short in tools\tests\submelee_test.lua's model, walking acceleration over a longer ramp;
        # unfixed, 16 over at 120 and 20 at 320).
        if (-not $caps[30].dists.Count -or -not $c.dists.Count) { Write-Output "REGRESSION $cap kickEndDist - - ERROR no distance after the kick"; continue }
        $refD = ($caps[30].dists | Measure-Object -Average).Average
        $meanD = ($c.dists | Measure-Object -Average).Average
        $dd = $meanD - $refD
        $okD = if ([math]::Abs($dd) -le 2.5) { 'PASS' } else { 'FAIL' }
        Write-Output ("REGRESSION {0} kickEndDist {1} +-2.5 {2} 0.2 s after the kick's braking frame {3} vs {4} at 30 ({5} kicks); run at {6:F0} FPS" -f $cap,
            $dd.ToString('+0.00;-0.00', $inv), $okD, $meanD.ToString('0.00', $inv), $refD.ToString('0.00', $inv), $c.dists.Count, $c.fps)
    }
}
