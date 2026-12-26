# What the replay, sweep and trace measurements must get right whatever the framerate.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Harness.ps1"

$helpers = {
    $inv = [Globalization.CultureInfo]::InvariantCulture
    function Doubles($v) { , [Collections.Generic.List[double]][double[]]@($v) }
    function Ints($v) { , [Collections.Generic.List[int]][int[]]@($v) }
    function Near($got, $want, $tol, $what) { if ($null -eq $got -or [Math]::Abs($got - $want) -gt $tol) { throw "${what}: $got, want $want" } }
    # One path sampled at $fps; $at returns x, y, z, horizontal speed, vertical speed, movement mode.
    function New-Trace([double] $fps, [double] $length, $at) {
        $t = @(for ($i = 0; $i / $fps -le $length; $i++) { $i / $fps })
        $p = @($t | ForEach-Object { , @(& $at $_) })
        @{ t = Doubles $t; dt = Doubles ($t | ForEach-Object { 1 / $fps }); x = Doubles ($p | ForEach-Object { $_[0] })
           y = Doubles ($p | ForEach-Object { $_[1] }); z = Doubles ($p | ForEach-Object { $_[2] })
           speed = Doubles ($p | ForEach-Object { $_[3] }); s = Doubles ($p | ForEach-Object { $_[3] })
           vz = Doubles ($p | ForEach-Object { $_[4] }); mode = Ints ($p | ForEach-Object { $_[5] }); m = Ints ($p | ForEach-Object { $_[5] }) }
    }
}
$fpsCase = { param($r) @{ fps = $r.Next(90, 330); speed = $r.Next(200, 600) } }

Property 'the sample for a moment is the last one at or before it' -Script 'tools\RegressionMeasures.ps1' -Functions 'Find-TimeIndex' -Setup $helpers `
    -Gen { param($r) @{ times = @(1..$r.Next(1, 30) | ForEach-Object { $r.Next(0, 40) } | Sort-Object -Unique); t = $r.Next(-2, 42) } } `
    -Check {
        param($c)
        $want = @($c.times | Where-Object { $_ -le $c.t }).Count - 1
        $got = Find-TimeIndex (Doubles $c.times) $c.t
        if ($got -ne $want) { throw "index $got, want $want" }
    } -Breaks @{ Old = 'if ($list[$mid] -le $t)'; New = 'if ($list[$mid] -lt $t)' }

Property 'the same path at two framerates has no gap (regression suite)' -Script 'tools\RegressionMeasures.ps1' -Cases 5 -Setup $helpers -Gen $fpsCase `
    -Functions 'Find-TimeIndex', 'Get-PositionAt', 'Get-Distance', 'Get-MaxGap' -Check {
        param($c)
        $path = { param($t) ($c.speed * $t), 0, 0, $c.speed, 0, 1 }
        Near (Get-MaxGap (New-Trace 30 1 $path) (New-Trace $c.fps 1 $path) 0 0.9).gap 0 0.01 'gap'
        Near (Get-MaxGap (New-Trace $c.fps 1 $path) (New-Trace 30 1 $path) 0 0.9).gap 0 0.01 'gap'
    } -Breaks @{ Old = '$f = if ($span -gt 0) { ($t - $tr.t[$i]) / $span } else { 0 }'; New = '$f = 0' }

Property 'the same turn past 180 degrees at two framerates has no yaw gap, and a late one has its size' -Script 'tools\RegressionMeasures.ps1' -Cases 5 -Setup $helpers `
    -Gen $fpsCase -Functions 'Find-TimeIndex', 'Get-AngleDiff', 'Get-YawAt', 'Get-YawGaps' -Check {
        param($c)
        function Turn([double] $fps, [double] $late) {
            $tr = New-Trace $fps 1 { param($t) 0, 0, 0, 0, 0, 1 }
            $tr.yaw = Doubles ($tr.t | ForEach-Object { $y = 150 + 90 * $_ - $late; if ($y -gt 180) { $y - 360 } else { $y } })
            $tr
        }
        Near @(Get-YawGaps (Turn 30 0) (Turn $c.fps 0) @(, @(0.1, 0.8)))[0].gap 0 0.01 'gap'
        Near @(Get-YawGaps (Turn 30 0) (Turn $c.fps 7) @(, @(0.1, 0.8)))[0].gap 7 0.01 'gap'
    } -Breaks @{ Old = 'if ($d -gt 180) { $d -= 360 }'; New = 'if ($false) { }' }

Property 'a reference that stands still gives no yaw gap, so a dead take cannot pass' -Script 'tools\RegressionMeasures.ps1' -Cases 5 -Setup $helpers `
    -Gen $fpsCase -Functions 'Find-TimeIndex', 'Get-AngleDiff', 'Get-YawAt', 'Get-YawGaps' -Check {
        param($c)
        $still = { param($t) 0, 0, 0, 0, 0, 1 }
        $ref = New-Trace 30 1 $still; $ref.yaw = Doubles ($ref.t | ForEach-Object { 45 })
        $run = New-Trace $c.fps 1 $still; $run.yaw = Doubles ($run.t | ForEach-Object { 45 })
        $gap = @(Get-YawGaps $ref $run @(, @(0.1, 0.8)))[0].gap
        if ($null -ne $gap) { throw "gap $gap" }
    } -Breaks @{ Old = 'if ($turn -lt 1) { $max = $null }'; New = '' }

Property 'a jump rises from the last grounded frame, the same at every framerate' -Script 'tools\RegressionMeasures.ps1' -Functions 'Get-Jumps' `
    -Cases 5 -Setup $helpers -Gen $fpsCase -Check {
        param($c)
        # A straight climb to a held top, so only the choice of the first frame can change the rise.
        $jump = { param($t) if ($t -lt 0.5) { 0, 0, 0, 0, 0, 1 } elseif ($t -lt 1.5) { 0, 0, [Math]::Min(80, 400 * ($t - 0.5) + 10), 0, 400, 3 } else { 0, 0, 0, 0, 0, 1 } }
        foreach ($fps in 30, $c.fps) {
            $j = @(Get-Jumps (New-Trace $fps 2 $jump))
            if ($j.Count -ne 1) { throw "$($j.Count) jumps" }
            Near $j[0].rise 80 0.01 "rise at $fps"
        }
    } -Breaks @{ Old = '$z0 = $tr.z[$i - 1]'; New = '$z0 = $tr.z[$i]' }

Property 'a stop is measured from the slowdown, not from the steady run before it' -Script 'tools\RegressionMeasures.ps1' -Functions 'Get-Stops' `
    -Cases 8 -Setup $helpers -Gen { param($r) @{ fps = $r.Next(30, 330); steady = $r.NextDouble() * 0.5 + 0.1 } } -Check {
        param($c)
        $v = 300; $brake = 0.2; $from = 0.2 + $c.steady
        $run = { param($t)
            $s = if ($t -lt 0.2) { 0 } else { [Math]::Max(0.0, $v * [Math]::Min(1.0, 1 - ($t - $from) / $brake)) }
            $b = [Math]::Min($brake, [Math]::Max(0.0, $t - $from))
            ($v * [Math]::Max(0.0, [Math]::Min($t, $from) - 0.2) + $v * ($b - $b * $b / 2 / $brake)), 0, 0, $s, 0, 1 }
        $stops = @(Get-Stops (New-Trace $c.fps 1.2 $run) 150)
        if ($stops.Count -ne 1) { throw "$($stops.Count) stops" }
        Near $stops[0].distance 30 ($v / $c.fps + 0.1) 'braking distance'
    } -Breaks @{ Old = 'while ($top -gt $k + 1 -and $tr.speed[$top] -lt 0.995 * $peak)'; New = 'while ($top -gt $k + 1)' }

foreach ($s in @(@{ Script = 'tools\RegressionMeasures.ps1'; Find = 'Find-TimeIndex' }, @{ Script = 'tools\Compare-ReplayActors.ps1'; Find = 'Find-Index' })) {
    Property "a leap is not the top speed of the walk before it ($($s.Script))" -Script $s.Script -Functions $s.Find, 'Get-Starts' `
        -Cases 8 -Setup $helpers -Gen { param($r) @{ fps = $r.Next(30, 330); leap = $r.Next(80, 190) / 100 } } -Check {
            param($c)
            $ram = { param($t) if ($t -lt 0.5) { 0, 0, 0, 0, 0, 1 } elseif ($t -lt 0.5 + $c.leap) { 0, 0, 0, [Math]::Min(150, 300 * ($t - 0.45)), 0, 1 } else { 0, 0, 0, 457, 300, 3 } }
            $starts = @(Get-Starts (New-Trace $c.fps 3 $ram))
            Near $starts[0].peak 150 0.01 'top speed'
        } -Breaks @{ Old = 'if ($a.m[$k] -ne $a.m[$i - 1]) { $end = $k - 1; break }'; New = '' }
}

$checks = 'Find-TimeIndex', 'Get-PositionAt', 'Get-Distance', 'Get-Jumps', 'Format-Num', 'New-CheckResult', 'Get-Prop', 'Invoke-Check'
Property 'a run that does not exercise the fix is neither a pass nor a fail' -Script 'tools\RegressionMeasures.ps1' -Functions $checks -Cases 6 -Setup $helpers `
    -Gen { param($r) @{ still = 'ref', 'run', 'jump' | Select-Object -Index $r.Next(0, 3); far = $r.Next(50, 500); max = $r.Next(1, 1000) } } -Check {
        param($c)
        function New-Actor($d) { $a = New-Trace 30 2 { param($t) ($d * $t), 0, 0, $d, 0, 1 }; $a.class = 'Tub'; @{ Tub_1 = $a } }
        $check = [pscustomobject]@{ kind = 'actorPosition'; class = 'Tub'; max = $c.max; minRefTravel = 40; runMustMove = $true }
        $ctx = @{ refActors = New-Actor $(if ($c.still -eq 'ref') { 1 } else { $c.far }); runActors = New-Actor $(if ($c.still -eq 'run') { 0 } else { $c.far }) }
        if ($c.still -eq 'jump') {
            $check = [pscustomobject]@{ kind = 'spyroJumps'; maxRiseDiff = $c.max }
            $flat = New-Trace 30 1 { param($t) 0, 0, 0, 0, 0, 1 }
            $ctx = @{ ref = $flat; run = $flat }
        }
        $r = Invoke-Check $check $ctx
        if ($null -ne $r.pass) { throw "pass = $($r.pass)" }
    } -Breaks @(
        @{ Old = 'if ($travel -lt $minTravel)'; New = 'if ($false)' }
        @{ Old = 'if ($moved -lt 1)'; New = 'if ($false)' }
        @{ Old = 'if ($rj.Count -eq 0)'; New = 'if ($false)' })

Property 'the first failing cap is the lowest with any failing run, and uncapped is the highest' -Script 'tools\Sweep-ReplayCaps.ps1' `
    -Functions 'Get-CapKey', 'Get-CapSummary', 'Find-Threshold' `
    -Gen { param($r) @{ from = 1 + $r.Next(0, 5); good = $r.Next(0, 2) } } -Check {
        param($c)
        $caps = 30, 60, 120, 240, 320, 0
        $results = for ($i = 0; $i -lt $caps.Count; $i++) {
            foreach ($k in 0, 1) { $f = $i -ge $c.from -and $k -ne $c.good; [pscustomobject]@{ cap = $caps[$i]; error = $null; value = [double] $f; fail = $f; ran = 100 } }
        }
        $th = Find-Threshold
        if ($th.firstFail.cap -ne $caps[$c.from]) { throw "first fail $($th.firstFail.cap), want $($caps[$c.from])" }
        if ($th.lastPass.cap -ne $caps[$c.from - 1]) { throw "last pass $($th.lastPass.cap)" }
    } -Breaks @(
        @{ Old = 'if ($cap -le 0) { [int]::MaxValue } else { $cap }'; New = '$cap' }
        @{ Old = '$_.fails -gt 0 -and'; New = '$_.fails -eq $_.runs -and' })

Property 'a run that missed its cap is labelled with the framerate it reached' -Script 'tools\Sweep-ReplayCaps.ps1' -Functions 'Get-CapLabel' `
    -Gen { param($r) @{ cap = 0, 60, 320 | Select-Object -Index $r.Next(0, 3); ran = $r.Next(40, 330) } } -Check {
        param($c)
        $said = (Get-CapLabel $c) -match "ran $($c.ran)"
        if ($said -ne ($c.cap -eq 0 -or $c.ran -lt 0.95 * $c.cap)) { throw (Get-CapLabel $c) }
    } -Breaks @{ Old = '$r.ran -gt 0 -and ($r.cap -le 0 -or $r.ran -lt 0.95 * $r.cap)'; New = '$r.cap -le 0' }

Property 'acceleration and braking leave out the input latency' -Script 'tools\Compare-CharSeq.ps1' -Functions 'Get-Metrics' -Cases 5 `
    -Gen { param($r) @{ lag = $r.Next(1, 12) / 60 } } -Check {
        param($c)
        # 0.25 s up to 300, held to 1 s, 0.2 s down, all shifted by the lag; the key itself is held from 0 to 1 s.
        function New-Seq([double] $lag) {
            $x = 0.0
            for ($i = -2; $i -le 120; $i++) {
                $t = $i / 60; $u = $t - $lag
                $v = if ($u -le 0) { 0 } elseif ($u -lt 1) { [Math]::Min(300, 1200 * $u) } else { [Math]::Max(0.0, 300 - 1500 * ($u - 1)) }
                $x += $v / 60
                [pscustomobject]@{ t = $t; dt = 1 / 60; x = $x; y = 0.0; z = 0.0; vx = $v; vy = 0.0; vz = 0.0; yaw = 0.0; mode = 1; keys = $(if ($t -ge 0 -and $t -lt 1) { 'W' } else { '' }); extra = '' }
            }
        }
        $a = Get-Metrics @(New-Seq 0); $b = Get-Metrics @(New-Seq $c.lag)
        foreach ($m in 'accel90', 'dMove@0.4', 'brakeDist') { if ([Math]::Abs($a[$m] - $b[$m]) -gt 0.01) { throw "${m}: $($a[$m]) and $($b[$m])" } }
    } -Breaks @(
        @{ Old = '$m.t90 - $first.t'; New = '$m.t90' }
        @{ Old = '$i = [array]::IndexOf($run, $slow) - 1'; New = '$i = $lastHeld' })

Property 'an animation state seen at one cap only is a difference' -Script 'tools\Compare-CharSeq.ps1' -Functions 'Test-Diff' `
    -Gen { param($r) @{ s = $r.Next(2, 20) / 10 } } -Check {
        param($c)
        foreach ($d in (Test-Diff 'state:Land' $null $c.s 30), (Test-Diff 'state:Land' $c.s $null 30)) { if ($d -notmatch '^[+-]\d') { throw "'$d'" } }
        if (Test-Diff 'state:Land' $null 0.01 30) { throw 'a state shorter than a frame is flagged' }
    } -Breaks @{ Old = "if (`$name -like 'state:*')"; New = 'if ($false)' }

Property 'a segment played twice is judged by its last attempt' -Script 'tools\Compare-PadRun.ps1' -Functions 'Read-Trace' -Cases 10 -Setup $helpers `
    -Gen { param($r) @{ cut = $r.Next(1, 8); full = $r.Next(2, 12) } } -Check {
        param($c)
        $f = [IO.Path]::GetTempFileName()
        try {
            [IO.File]::WriteAllLines($f, [string[]](@('seg,t,x,y,z') + @(0..$c.cut | ForEach-Object { "3,$_,999,0,0" }) + @(0..$c.full | ForEach-Object { "3,$_,1,0,0" })))
            $rows = (Read-Trace $f)[3]
        } finally { Remove-Item $f }
        if ($rows.Count -ne $c.full + 1 -or @($rows | Where-Object { $_[1] -ne 1 }).Count) { throw "$($rows.Count) rows, want $($c.full + 1)" }
    } -Breaks @{ Old = '$segs[$s].Clear()'; New = '' }

Property 'the position step is the float32 spacing, the coarser of the two level origins' -Script 'tools\Predict-Stalls.ps1' -Functions 'Get-Spacing', 'Get-AxisStep' `
    -Gen { param($r) @{ v = [Math]::Pow(2, $r.Next(0, 31)); w = 1 + $r.NextDouble() * 600000; local = ($r.NextDouble() - 0.5) * 500000 } } -Check {
        param($c)
        function Ulp([double] $v) { $f = [float][Math]::Abs($v); [BitConverter]::ToSingle([BitConverter]::GetBytes([BitConverter]::ToInt32([BitConverter]::GetBytes($f), 0) + 1), 0) - $f }
        foreach ($v in $c.v, [Math]::Floor($c.w)) { if ((Get-Spacing $v) -ne (Ulp $v)) { throw "$v steps by $(Get-Spacing $v)" } }
        $l = [Math]::Floor($c.local)
        if ((Get-AxisStep $l) -ne [Math]::Max((Ulp (300000 + $l)), (Ulp (300000 - $l)))) { throw "axis step at $l" }
    } -Breaks (
        @{ Old = '[math]::Max((Get-Spacing (300000 + $local)), (Get-Spacing (300000 - $local)))'; New = 'Get-Spacing (300000 + $local)' })

Property 'a montage advances at the same rate however its samples fall on frames' -Script 'tools\Compare-Anims.ps1' -Functions 'Get-Advance' -Cases 20 `
    -Gen { param($r) @{ rate = 0.5 + $r.NextDouble(); dt = 0.031 + $r.NextDouble() * 0.006; every = 0.08 + $r.NextDouble() * 0.02 } } -Check {
        param($c)
        $steps = [Collections.Generic.List[double]]::new(); $last = 0
        for ($k = 1; $k -le 60; $k++) { $pos = [Math]::Floor($k * $c.every / $c.dt) * $c.dt * $c.rate; $steps.Add($pos - $last); $last = $pos }
        $runs = @{ a = @{ Steps = $steps } }
        $ratio = (Get-Advance 'a') / ($c.rate * $c.every)
        if ([Math]::Abs($ratio - 1) -gt 0.05) { throw "ratio $ratio" }
    } -Breaks @{ Old = 'return $sum / $run.Steps.Count'; New = 'return @($run.Steps | Sort-Object)[[int]($run.Steps.Count / 2)]' }

Property 'only a 30 FPS run that repeated its recording becomes the stored reference' -Script 'tools\Test-Regressions.ps1' -Functions 'Save-Reference' -Cases 4 `
    -Gen { param($r) @{ pass = @($true, $null)[$r.Next(0, 2)]; id = $r.Next() } } -Check {
        param($c)
        $dir = Join-Path $env:TEMP "saveref_$($c.id)"
        New-Item -ItemType Directory -Force $dir | Out-Null
        try {
            'good' | Set-Content "$dir\stored.csv"; 'new' | Set-Content "$dir\run.csv"
            Save-Reference @{ pass = $c.pass } "$dir\run.csv" "$dir\stored.csv"
            $want = if ($c.pass) { 'new' } else { 'good' }
            $got = Get-Content "$dir\stored.csv"
            if ($got -ne $want) { throw "stored $got, want $want" }
        } finally { Remove-Item -Recurse -Force $dir }
    } -Breaks @{ Old = 'if (-not $harness.pass) { return }'; New = '' }

Property 'a high-cap replay never runs in the probe''s full mode, and traces characters only when a check needs them' -Script 'tools\Test-Regressions.ps1' `
    -Functions 'Get-ReplayMode' -Gen { param($r) @{ cap = $r.Next(61, 400); actors = $r.Next(0, 2) -eq 1 } } -Check {
        param($c)
        $want = "mode replay actors=$(if ($c.actors) { 'on' } else { 'off' })"
        $got = (Get-ReplayMode $c.cap $c.actors) -join ' '
        if ($got -ne $want) { throw "cap $($c.cap): $got, want $want" }
        if (((Get-ReplayMode 30 $c.actors) -join ' ') -ne 'mode full actors=on') { throw '30 FPS left full mode' }
    } -Breaks @{ Old = "'mode', 'replay', `$("; New = "'mode', 'full', `$(" }

Property 'a probe value fails when it is off the 30 FPS value by more than its ratio' -Script 'tools\RegressionMeasures.ps1' `
    -Functions 'Test-ProbeValue', 'New-CheckResult', 'Format-Num', 'Get-Prop' -Setup $helpers -Gen { param($r) @{ ref = $r.Next(1, 500); ratio = $r.Next(1, 400) / 100 } } -Check {
        param($c)
        $check = [pscustomobject]@{ ratioMin = 0.7; ratioMax = 1.4 }
        if ([Math]::Min([Math]::Abs($c.ratio - 0.7), [Math]::Abs($c.ratio - 1.4)) -lt 0.001) { return }
        $want = $c.ratio -gt 0.7 -and $c.ratio -lt 1.4
        if ((Test-ProbeValue $check ($c.ref * $c.ratio) $c.ref).pass -ne $want) { throw "ratio $($c.ratio): want $want" }
        if ($null -ne (Test-ProbeValue $check $null $c.ref).pass) { throw 'a missing value was judged' }
    } -Breaks @{ Old = 'if ($ratio -gt [double]$rmax) { $pass = $false }'; New = '' }

Property 'every file of a take is told apart by take, cap and run' -Script 'tools\Takes.ps1' -Functions 'Get-TakeFile' `
    -Setup { $TakeIdPattern = '(?:LS\d{3}|S)_\d{8}_\d{6}|S_[A-Z]+' } `
    -Gen { param($r) @{ id = @('LS102_20261116_233040', 'S_SHEILA', 'S_20261216_132951')[$r.Next(0, 3)]; cap = $r.Next(0, 400); kind = @('replay', 'pad')[$r.Next(0, 2)]; tail = @('.csv', '_actors.csv')[$r.Next(0, 2)] } } -Check {
        param($c)
        $run = Get-TakeFile "$($c.kind)_$($c.id)_run$($c.cap)_20261216_194533$($c.tail)"
        if ($run.id -ne $c.id -or $run.cap -ne "$($c.cap)" -or $run.stamp -ne '20261216_194533') { throw "run read as $($run.id) $($run.cap) $($run.stamp)" }
        $rec = Get-TakeFile "$($c.kind)_$($c.id)_ref$($c.tail)"
        if ($rec.id -ne $c.id -or $rec.cap) { throw "recording read as $($rec.id) run $($rec.cap)" }
        if (Get-TakeFile 'replay_takes.txt') { throw 'the index was taken for a take' }
    } -Breaks @{ Old = '(?:_run(\d+)_(\d{8}_\d{6}))?'; New = '(?:_run(\d+)_(\d{8}))?' }

Property 'putting old runs away always leaves the newest ones' -Script 'tools\Takes.ps1' -Functions 'Select-OldRuns' -Setup $helpers `
    -Gen { param($r) @{ stamps = @(1..$r.Next(1, 12) | ForEach-Object { '202612{0:00}_{1:000000}' -f $r.Next(1, 29), $r.Next(0, 235959) }); keep = $r.Next(1, 5) } } -Check {
        param($c)
        $old = @(Select-OldRuns $c.stamps $c.keep); $left = @($c.stamps | Where-Object { $old -notcontains $_ } | Sort-Object -Unique)
        $want = [Math]::Min($c.keep, @($c.stamps | Sort-Object -Unique).Count)
        if ($left.Count -ne $want) { throw "$($left.Count) left, want $want" }
        if ($old.Count -and ($old | Sort-Object | Select-Object -Last 1) -gt $left[0]) { throw 'a newer run went before an older one' }
    } -Breaks @{ Old = 'Sort-Object -Unique -Descending'; New = 'Sort-Object -Unique' }

Property 'a release never ships the player''s settings.txt, and ships the rest' -Script 'tools\ModSettings.ps1' -Functions 'Select-ShippedFiles' `
    -Gen { param($r) @{ names = @(@('Scripts\main.lua', 'README.txt', 'settings.txt', 'Scripts\settings.txt', 'settings.example.txt') | Where-Object { $r.Next(0, 2) }) } } -Check {
        param($c)
        $dir = 'C:\mod'
        $files = @($c.names | ForEach-Object { [IO.FileInfo]::new("$dir\$_") })
        $shipped = @(Select-ShippedFiles $dir $files | ForEach-Object { $_.FullName.Substring($dir.Length + 1) })
        if ($shipped -contains 'settings.txt') { throw 'settings.txt shipped' }
        $want = @($c.names | Where-Object { $_ -ne 'settings.txt' })
        if ($shipped.Count -ne $want.Count) { throw "shipped $($shipped -join ', '), want $($want -join ', ')" }
    } -Breaks @{ Old = "-ne 'settings.txt'"; New = "-ne 'settings.text'" }

Property 'settings.example.txt lists every switch in config.lua at its default, and nothing else' -Script 'tools\ModSettings.ps1' -Functions 'Get-SettingsExample' -Cases 1 `
    -Gen { param($r) @{} } -Check {
        param($c)
        $config = [IO.File]::ReadAllText((Join-Path $Repo 'ue4ss\Mods\HighFpsSlidingAndJumpFix\Scripts\config.lua'))
        $want = @([regex]::Matches($config, '(?m)^\s*(FIX_\w+)\s*=\s*(true|false)') | ForEach-Object { "$($_.Groups[1].Value)=$(if ($_.Groups[2].Value -eq 'true') { 'on' } else { 'off' })" })
        $got = @((Get-SettingsExample $config) -split "`r`n" | Where-Object { $_ -and -not $_.StartsWith('#') } | ForEach-Object { ($_ -replace '\s*#.*$', '') -replace '\s', '' })
        if ($want.Count -lt 30 -or ($want -join ' ') -ne ($got -join ' ')) { throw "example: $($got -join ' ')`nconfig: $($want -join ' ')" }
    } -Breaks @{ Old = "'^\s*(FIX_\w+)"; New = "'^(FIX_\w+)" }

Property 'the suite plays every replay to its end, past a divergence from the recording' -Script 'tools\Test-Regressions.ps1' `
    -Functions 'Invoke-Replay' -Cases 3 -Setup {
        $NoReplay = $false
        function Resolve-ProbeFile($p) { $p }
        function Invoke-ProbeCmd([double] $timeout, [string[]] $words) { $script:sent = $words; [pscustomobject]@{ code = 0; text = 'take=x cap=30 completed trace=C:\x.csv' } }
    } -Gen { param($r) @{ cap = @(30, 144, 320)[$r.Next(0, 3)] } } -Check {
        param($c)
        Invoke-Replay 'LS102_20261116_223337' $c.cap 60 | Out-Null
        if ($script:sent -notcontains 'diverge=go') { throw "replay sent as '$($script:sent -join ' ')': the probe stops it at the first divergence" }
    } -Breaks @{ Old = ", 'diverge=go')"; New = ')' }

Property 'the queued suite holds every entry once, each request in one level and within its budget' -Script 'tools\Queue-Regressions.ps1' `
    -Functions 'Get-LevelRequests' -Cases 30 -Setup ([scriptblock]::Create(". '$((Resolve-Path "$PSScriptRoot\..\..\RegressionMeasures.ps1").Path)'; `$ANYWHERE = 'LS102'")) `
    -Gen { param($r)
        $n = $r.Next(1, 12)
        @{ budget = $r.Next(1, 6); entries = @(foreach ($i in 1..$n) {
            switch ($r.Next(0, 3)) {
                0 { [pscustomobject]@{ name = "e$i"; take = "LS10$($r.Next(1, 4))_20261116_223337" } }
                1 { [pscustomobject]@{ name = "e$i"; script = 'x.ps1'; level = "LS30$($r.Next(1, 4))" } }
                2 { [pscustomobject]@{ name = "e$i"; probe = [pscustomobject]@{ measure = 'm' } } }
            } }) }
    } -Check {
        param($c)
        $reqs = @(Get-LevelRequests $c.entries $c.budget)
        $names = @($reqs | ForEach-Object { $_.names })
        if (($names | Sort-Object) -join ',' -ne (($c.entries.name | Sort-Object) -join ',')) { throw "entries $($names -join ',') against $($c.entries.name -join ',')" }
        foreach ($q in $reqs) {
            $mine = @($c.entries | Where-Object { $q.names -contains $_.name })
            $levels = @($mine | ForEach-Object { $l = Get-EntryLevel $_; if ($l -eq 'LS999') { 'LS102' } else { $l } } | Sort-Object -Unique)
            if ($levels.Count -ne 1 -or $levels[0] -ne $q.level) { throw "request $($q.level) holds $($levels -join ',')" }
            $cost = ($mine | ForEach-Object { if ($_.script) { 3 } else { 1 } } | Measure-Object -Sum).Sum
            if ($mine.Count -gt 1 -and $cost -gt $c.budget) { throw "request $($q.names -join ',') costs $cost over $($c.budget)" }
        }
    } -Breaks @{ Old = 'if ($names.Count -and $used + $cost -gt $budget) {'; New = 'if ($false) {' }

Property 'the gap check ends where the harness window does: past it the 30 FPS run is not a reference' -Script 'tools\RegressionMeasures.ps1' `
    -Functions ($checks + 'Get-MaxGap', 'Get-TraceEnd') -Cases 6 -Setup $helpers -Gen { param($r) @{ until = $r.Next(1, 4); fps = $r.Next(90, 330) } } -Check {
        param($c)
        $ref = New-Trace 30 5 { param($t) (300 * $t), 0, 0, 300, 0, 1 }
        # The run is knocked 100 units sideways just after the window, as the take's own 30 FPS replays are.
        $run = New-Trace $c.fps 5 { param($t) (300 * $t), $(if ($t -gt $c.until + 0.1) { 100 } else { 0 }), 0, 300, 0, 1 }
        $r = Invoke-Check ([pscustomobject]@{ kind = 'spyroMaxGap'; max = 20 }) @{ ref = $ref; run = $run; until = [double]$c.until }
        if (-not $r.pass) { throw "failed within the window ($($r.value) to $($c.until) s)" }
        $r = Invoke-Check ([pscustomobject]@{ kind = 'spyroMaxGap'; max = 20 }) @{ ref = $ref; run = $run; until = 0 }
        if ($r.pass) { throw 'no window: the whole take must count' }
    } -Breaks @{ Old = 'if ($ctx.until -gt 0) {'; New = 'if ($false) {' }

Property 'a high-cap kill run is alone in the queue, within the coordinator''s limit, and only for what 30 FPS already killed' -Script 'tools\Queue-KillRuns.ps1' `
    -Functions 'Get-KillRunRequest', 'Get-KillRunLevels' -Gen { param($r) @{ cap = @(0, 30, 60, 120, 320)[$r.Next(0, 5)]; budget = @(0, 200)[$r.Next(0, 2)] } } -Check {
        param($c)
        $high = $c.cap -eq 0 -or $c.cap -gt 60
        $q = Get-KillRunRequest $c.cap $c.budget
        if ($q.Exclusive -ne $high) { throw "cap $($c.cap) exclusive: $($q.Exclusive)" }
        if ($high -and $q.Timeout -gt 420) { throw "timeout $($q.Timeout)" }
        if ($q.Stops * 25 -gt $q.Budget -or $q.Stops -gt 16) { throw "$($q.Stops) stops in $($q.Budget) s" }
        $row = { param($level, $status, $how) [pscustomobject]@{ level = $level; status = $status; how = $how } }
        $matrix = [pscustomobject]@{ tourLevels = @('LS101', 'LS102'); rows = @((& $row 'LS102' 'none' 'kill run'), (& $row 'LS101' '30 only' 'kill run (hunt)'), (& $row 'LS306' '30 only' 'hand take (Sheila)')) }
        $got = @(Get-KillRunLevels $matrix $c.cap) -join ','
        $want = if ($high) { 'LS101' } else { 'LS101,LS102' }
        if ($got -ne $want) { throw "cap $($c.cap): levels $got, want $want" }
    } -Breaks @(
        @{ Old = '$high = $Cap -le 0 -or $Cap -gt 60'; New = '$high = $false' }
        @{ Old = 'if ($high) { 300 } else { 480 }'; New = '480' }
        @{ Old = '[Math]::Min(16, [Math]::Floor($Budget / 25))'; New = '16' }
        @{ Old = '$_.status -eq ''30 only'' -and '; New = '' })

Property '-Wait asks for a kill run''s result only once it has one' -Script 'tools\Queue-KillRuns.ps1' -Functions 'Show-KillRunResults' -Cases 1 -Check {
        $root = Join-Path ([IO.Path]::GetTempPath()) "killrunprops_$PID"
        $null = New-Item -ItemType Directory -Force "$root\tools"
        [IO.File]::WriteAllText("$root\tools\Request-GameTest.ps1", 'param($Result) if (-not $env:KILLRUN_DONE) { throw "no result.json" }; Write-Host "output"; Write-Host "== $Result passed"; Write-Host "== log"')
        function Wait-GameTestResult { $env:KILLRUN_DONE = '1' }
        try { $got = @(Show-KillRunResults 'a', 'b') -join '|' } finally { $env:KILLRUN_DONE = $null; Remove-Item $root -Recurse -Force }
        if ($got -ne '== a passed|== log|== b passed|== log') { throw $got }
    } -Breaks @(
        @{ Old = 'Wait-GameTestResult $ids'; New = '' }
        @{ Old = ' 6>&1'; New = '' })

Property 'a kill run says when a stop ran below its cap' -Script 'tools\tests\game\tour_part.ps1' -Functions 'Get-ReachedFps' `
    -Gen { param($r) @{ fps = @(1..$r.Next(1, 8) | ForEach-Object { $r.Next(150, 322) }) } } -Check {
        param($c)
        $lines = @($c.fps | ForEach-Object { "[SpyroFpsProbe] autotest 320 FPS LS115 stop 7 (killFlame, BP_X_C): killed its target after 2.1 s, 22 samples, ran at $_ FPS" }) + 'autotest: LS115 at 320 FPS'
        $got = @(Get-ReachedFps $lines)
        $low = ($c.fps | Measure-Object -Minimum).Minimum
        if ($got.Count -ne 1 -or $got[0].Lowest -ne $low -or $got[0].Stops -ne $c.fps.Count) { throw "$($got | Out-String)" }
        if ($got[0].Short -ne ($low -lt 304)) { throw "lowest $low, short: $($got[0].Short)" }
    } -Breaks @{ Old = '$s[0] -lt 0.95 * [int] $cap'; New = '$false' }

$readFps = { . ([scriptblock]::Create((Get-FunctionSource 'tools\TestRuns.ps1' 'Read-ReachedFps'))) }
Property 'a level''s framerate by day averages each test''s fastest run at a cap that aims for 320' -Script 'tools\Get-LevelFps.ps1' `
    -Functions 'Test-HighCap', 'Get-LevelDays' -Setup $readFps -Gen { param($r) @{ slow = $r.Next(200, 250); fast = $r.Next(251, 320); other = $r.Next(200, 320) } } -Check {
        param($c)
        $first = @("done: take=LS102_1_2 cap=320 completed after 5.0 of 5.0 s fps=$($c.slow).0 trace=x", "cap 320: reached $($c.fast) FPS",
            'cap 30: reached 30.0 FPS', 'mode=replay actors=off run=1 fps=446.3 others=1.5%', "cap 320: $($c.other) FPS reached -> replay_LS224_1.csv")
        $tests = @(
            [pscustomobject]@{ day = '2026-12-13'; runs = @($first[0, 1, 2, 4] | ForEach-Object { Read-ReachedFps $_ 'LS102' }) }
            [pscustomobject]@{ day = '2026-12-13'; runs = @(Read-ReachedFps $first[3] 'LS102') }
            [pscustomobject]@{ day = '2026-12-12'; runs = @(Read-ReachedFps $first[2] 'LS102') }
            [pscustomobject]@{ day = '2026-12-14'; runs = @(Read-ReachedFps "reached at cap 320: median $($c.slow) FPS, lowest stop 200, 3 stop(s)" 'LS102') })
        $got = Get-LevelDays $tests
        $day = $got['LS102'][0].Values -join ','
        $want = "2026-12-13,$([math]::Round(($c.fast + 320) / 2)),2,$($c.fast),320"
        if ($day -ne $want) { throw "LS102 $day, want $want" }
        if ($got['LS102'].Count -ne 2 -or $got['LS102'][1].avg -ne $c.slow) { throw 'the second day is wrong' }
        if ($got['LS224'].Count -ne 1 -or $got['LS224'][0].avg -ne $c.other) { throw 'a replay counts for its own level' }
    } -Breaks @(
        @{ Old = 'Measure-Object -Maximum).Maximum'; New = 'Measure-Object -Minimum).Minimum' }
        @{ Old = '$run.cap -ge 300'; New = '$true' }
        @{ Old = '[math]::Min(320.0, ($g.Group.fps | Measure-Object -Maximum).Maximum)'; New = '($g.Group.fps | Measure-Object -Maximum).Maximum' })

Property 'the board''s coverage counts only covered entries and joins each level''s defeats' -Script 'tools\Get-CoverageBoard.ps1' `
    -Functions 'Get-BoardLevels' -Gen { param($r) $all = 'never', 'partial', 'measured', 'open', 'fixed', 'explained'
        @{ enemies = @(1..$r.Next(2, 8) | ForEach-Object { $all[$r.Next(6)] }) + 'partial', 'measured'; kill = @('both', '30 only', 'high only', 'none')[$r.Next(4)] } } -Check {
        param($c)
        $entities = @($c.enemies | ForEach-Object { [pscustomobject]@{ Level = 'LS102'; Kind = 'enemy'; Key = 'x'; Status = $_ } }) +
            [pscustomobject]@{ Level = 'LS102'; Kind = 'spyro'; Key = 'hop'; Status = 'open' } +
            [pscustomobject]@{ Level = 'LS101'; Kind = 'spyro'; Key = 'walk'; Status = 'partial' }
        $rows = @([pscustomobject]@{ level = 'LS102'; kind = 'enemy'; label = 'CES1015_Ram'; status = $c.kill; how = 'kill run' })
        $got = Get-BoardLevels $entities ('measured', 'open', 'fixed', 'explained') @{ LS101 = 'Artisans Home'; LS102 = 'Stone Hill' } $rows | ConvertTo-Json -Depth 5 -Compress
        $covered = @($c.enemies | Where-Object { $_ -in 'measured', 'open', 'fixed', 'explained' }).Count
        $open = 1 + @($c.enemies | Where-Object { $_ -eq 'open' }).Count
        $mark = @{ 'both' = 'b'; '30 only' = '3'; 'high only' = 'h'; 'none' = 'n' }[$c.kill]
        $n = $c.enemies.Count
        $want = '{"LS101":{"n":"Artisans Home","c":0,"t":1,"o":0,"ab":{"walk":"p"},"k":{},"r":[]},"LS102":{"n":"Stone Hill","c":' + ($covered + 1) +
            ',"t":' + ($n + 1) + ',"o":' + $open + ',"ab":{"hop":"o"},"k":{"enemy":[' + "$covered,$n" + ']},"r":[{"k":"e","n":"Ram","s":"' + $mark + '","h":"kill run"}]}}'
        if ($got -ne $want) { throw "got $got, want $want" }
    } -Breaks @(
        @{ Old = '-in $coveredStatuses'; New = "-ne 'never'" }
        @{ Old = "'high only' = 'h'"; New = "'high only' = 'b'" }
        @{ Old = '$defeats[$g.Name]) {'; New = '$rows) {' })

Property 'a mirror game wins a row only with all its eggs, one of them new' -Script 'tools\SaveEggs.ps1' -Functions 'Compare-SaveEggs' `
    -Setup { $EggWins = @(@{ Level = 'LS311'; Minigame = 'Thieves'; Eggs = @('Betty', 'Scout') }) } -Gen { param($r) @{ had = @($r.Next(2), $r.Next(2)); got = @($r.Next(2), $r.Next(2)) } } -Check {
        param($c)
        $before = @{}; $after = @{}; $i = 0
        foreach ($k in 'LS311 Betty', 'LS311 Scout') { $before[$k] = $c.had[$i]; $after[$k] = [math]::Max($c.had[$i], $c.got[$i]); $i++ }
        $after['LS311 Other'] = 1
        $won = Compare-SaveEggs $before $after
        $want = [int] ($after['LS311 Betty'] -and $after['LS311 Scout'] -and -not ($c.had[0] -and $c.had[1]))
        if ($won.Rows.Count -ne $want) { throw "$($won.Rows.Count) row(s), want $want" }
        if ("$($won.Unknown)" -ne 'LS311 Other') { throw "unknown: $($won.Unknown)" }
    } -Breaks @(
        @{ Old = '@($keys | Where-Object { -not $after[$_] }).Count -or '; New = '' }
        @{ Old = ' -or -not @($keys | Where-Object { $_ -in $new }).Count'; New = '' })

Property 'the history line of a test keeps its verdict, fixes off and the fastest run per level and cap' -Script 'tools\TestRuns.ps1' `
    -Functions 'Read-ReachedFps', 'Get-RunLine' -Gen { param($r) @{ slow = $r.Next(200, 250); fast = $r.Next(251, 320) } } -Check {
        param($c)
        $result = [pscustomobject]@{ id = 'x'; status = 'failed'; exitCode = 1; level = 'LS102'; script = 'tools\tests\game\a.ps1'
            fixOff = @('FIX_A', $null); checkout = 'C:\w\some-tree' }
        $run = Get-RunLine $result @("cap 320: reached $($c.slow) FPS", "cap 320: reached $($c.fast) FPS", 'cap 30: reached 30.0 FPS', 'noise') | ConvertFrom-Json
        $got = "$($run.status) $($run.script) $($run.checkout) $($run.fixOff -join '+') " + (($run.reached | ForEach-Object { "$($_.level):$($_.cap):$($_.fps)" }) -join ' ')
        $want = "failed a.ps1 some-tree FIX_A LS102:320:$($c.fast) LS102:30:30"
        if ($got -ne $want) { throw "got '$got', want '$want'" }
    } -Breaks @(
        @{ Old = 'Measure-Object -Maximum).Maximum'; New = 'Measure-Object -Minimum).Minimum' }
        @{ Old = 'Group-Object level, cap'; New = 'Group-Object level' })

Property 'a test whose coordinator child died is still found by level, branch and fix' -Script 'tools\TestRuns.ps1' `
    -Functions 'Read-ReachedFps', 'Get-RunLine', 'Get-LostResult' -Cases 1 -Check {
        param($c)
        $slot = [pscustomobject]@{ name = 'main'; gameDir = 'C:\g'; preload = $false; started = (Get-Date).AddSeconds(-5)
            request = [pscustomobject]@{ id = 'x'; script = 'a.ps1'; level = 'LS224'; branch = 'claude/b'; fixOff = @('FIX_STEP_UP'); arguments = @('-A'); checkout = 'C:\w\t' } }
        $run = Get-RunLine ([pscustomobject] (Get-LostResult $slot)) @('cap 320: reached 300 FPS') | ConvertFrom-Json
        $got = "$($run.status) $($run.level) $($run.branch) $($run.fixOff -join '+') $($run.arguments) $($run.reached[0].fps)"
        if ($got -ne 'error LS224 claude/b FIX_STEP_UP -A 300') { throw $got }
    } -Breaks @(
        @{ Old = 'level = $r.level; '; New = '' }
        @{ Old = 'fixOff = @($r.fixOff | Where-Object { $_ })'; New = 'x = 1' })

Property 'a second result with the same name never lands in the first one''s folder' -Script 'tools\TestRuns.ps1' -Functions 'New-ResultFolder' -Cases 2 `
    -Check {
        param($c)
        $MainRepoRoot = Join-Path ([IO.Path]::GetTempPath()) ('results_' + [guid]::NewGuid().ToString('N'))
        try {
            $a = New-ResultFolder 'kills' 'LS102_320'; $b = New-ResultFolder 'kills' 'LS102_320'
            if ($a -eq $b -or -not (Test-Path $a) -or -not (Test-Path $b)) { throw "both in $a" }
            if (-not $a.StartsWith("$MainRepoRoot\build\kills\")) { throw "not in the main checkout: $a" }
        } finally { Remove-Item -LiteralPath $MainRepoRoot -Recurse -Force -ErrorAction SilentlyContinue }
    } -Breaks @{ Old = 'if (Test-Path -LiteralPath $dir)'; New = 'if ($false)' }

Property 'a job''s cost counts each reply once, by its last usage, and its price follows the model and the cache' -Script 'tools\Get-JobCost.ps1' `
    -Functions 'Measure-JobCost' -Cases 10 -Gen { param($r) @{ out = 1e5 * $r.Next(2, 9); read = 1e6 * $r.Next(1, 9) } } -Check {
        param($c)
        $line = { param($id, $model, $out, $read, $side) '{"type":"assistant","isSidechain":' + $side + ',"effort":"' + $(if ($side -eq 'true') { 'low' } else { 'medium' }) +
            '","message":{"id":"' + $id + '","model":"claude-' + $model + '-5","usage":{"input_tokens":0,"cache_creation_input_tokens":100000,"cache_creation":{"ephemeral_1h_input_tokens":100000},"cache_read_input_tokens":' + $read + ',"output_tokens":' + $out + '}}}' }
        $got = Measure-JobCost @((& $line a opus 1 $c.read false), (& $line a opus $c.out $c.read false), (& $line b fable $c.out 0 true), '{"type":"user","text":"\"assistant\" \"usage\""}', 'cut off "assistant" "usage"')
        $a = (5 * $c.out + 0.1 * $c.read + 125000) / 1e6
        $p = (5 * $c.out + 0.05 * $c.read + 200000 + 2 * (5 * $c.out + 200000)) / 1e6
        $want = "opus medium 2 $([math]::Round(2 * $a - 1e-7 * $c.read, 2)) $([math]::Round($p, 2))"
        if ("$($got.model) $($got.effort) $($got.steps) $($got.cost) $($got.price)" -ne $want) { throw "got $got, want $want" }
    } -Breaks @(
        @{ Old = '$replies[$j.message.id] ='; New = '$replies[[guid]::NewGuid()] =' }
        @{ Old = '$price += $p * $weight[$r.family] / 1e6'; New = '$price += $p / 1e6' }
        @{ Old = '$read[$r.family] *'; New = '0.1 *' }
        @{ Old = ' + 0.75 * $u.cache_creation.ephemeral_1h_input_tokens'; New = '' }
        @{ Old = ' -and -not $j.isSidechain'; New = '' })

Property 'a job names how its bug was found in one of the known words, and a job without one is asked' -Script 'tools\Get-JobCost.ps1' `
    -Functions 'Get-FoundBy' -Cases 10 -Gen { param($r) @{ word = @('User', 'Report', 'Probe', 'Replay', 'Test Room', 'Scanner', 'Predictor', 'Tour')[$r.Next(8)] } } -Check {
        param($c)
        $got = Get-FoundBy $c.word 3>&1
        if ($got -cne $c.word.ToLowerInvariant()) { throw "$($c.word) gives $got" }
        $refused = $false
        try { Get-FoundBy "$($c.word)s" 3>$null } catch { $refused = $true }
        if (-not $refused) { throw "took $($c.word)s" }
        $asked = @(Get-FoundBy '' 3>&1)
        if ($asked.Count -ne 1 -or $asked[0] -isnot [Management.Automation.WarningRecord]) { throw "without a word: $asked" }
    } -Breaks @(
        @{ Old = 'if ($methods -notcontains $found)'; New = 'if ($false)' }
        @{ Old = '$found.ToLowerInvariant()'; New = '$found' }
        @{ Old = 'Write-Warning "If this job'; New = '$null = "If this job' })

Property 'a phone log row gives the wait to the first working time, and names the end it used' -Script 'tools\Get-PhoneLog.ps1' `
    -Functions 'Get-Stamp', 'Format-Span', 'Get-CardRow', 'Update-LogLine' -Cases 10 -Gen { param($r) @{ wait = $r.Next(3, 100); job = $r.Next(200, 6000) } } -Check {
        param($c)
        $at = { param($s) ([datetime]'2026-12-23T10:00:00').AddSeconds($s).ToString('yyyy-MM-ddTHH:mm:ssZ') }
        $card = { param($more) $h = @{ act = 'Fix a|b'; sent = (& $at 0); upd = (& $at $c.job); state = 'review' } + $more; [pscustomobject]$h }
        $row = Get-CardRow (& $card @{ first = (& $at $c.wait) }) 'x'
        $day = ([datetime]'2026-12-23T10:00:00Z').ToString('yyyy-MM-dd')
        $want = "| $day | Fix a/b (x) | board | - | - | $($c.wait) s, press to first working | review; from the card timestamps, not checked |"
        if ($row.Line -ne $want) { throw "got $($row.Line), want $want" }
        if ($row.Wait.TotalSeconds -ne $c.wait) { throw "sorts by $($row.Wait)" }
        $row = Get-CardRow (& $card @{}) 'x'
        if ($row.Line -notlike '*, press to latest upd |*') { throw "without first: $($row.Line)" }
        if ($null -ne $row.Wait) { throw 'a whole job is ranked as a wait' }
        $row = Get-CardRow (& $card @{ first = (& $at (-$c.wait)) }) 'x'
        if ($row.Line -notlike '*| not recorded |*') { throw "first before sent: $($row.Line)" }
        foreach ($state in 'working', 'needs', 'a new state', $null) {
            $open = & $card @{}; $open.state = $state
            if (Get-CardRow $open 'x') { throw "a '$state' card got a row before its job finished" }
        }
        $done = & $card @{ done = $true }; $done.state = $null
        $done = Get-CardRow $done 'x'
        if ($done.Line -notlike '*| done; *') { throw 'a done card got no row' }
        foreach ($hour in 1, 23) {
            $row = Get-CardRow ([pscustomobject]@{ act = 'Fix'; sent = "2026-12-23T$('{0:00}' -f $hour):00:00Z"; state = 'review' }) 'x'
            if (-not $row.Line.StartsWith("| $(([datetime]"2026-12-23T$('{0:00}' -f $hour):00:00Z").ToString('yyyy-MM-dd')) |")) { throw "not the local day: $($row.Line)" }
        }
        if ((Update-LogLine $want.Replace('| review;', '| done;') (Get-CardRow (& $card @{ first = (& $at $c.wait) }) 'x')) -ne $want) { throw 'a card sent again kept its old row' }
        $gone = Get-CardRow ([pscustomobject]@{ act = 'Fix a|b'; sent = (& $at 0); done = $true }) 'x'
        if ((Update-LogLine $want $gone) -ne $want.Replace('| review;', '| done;')) { throw 'marking a card done lost its wait or its result' }
        $hand = "| $day | Fix a/b (x) | board | press | 0 | 5 min | recounted, holds |"
        if ((Update-LogLine $hand $done) -ne $hand) { throw 'a row written by hand was replaced' }
    } -Breaks @(
        @{ Old = 'Get-Stamp $c.first'; New = '$null' }
        @{ Old = ' -and $end -ge $sent'; New = '' }
        @{ Old = ' -or -not ($c.done -or $c.state -eq ''review'')'; New = '' }
        @{ Old = '$c.done -or '; New = '' }
        @{ Old = '.ToLocalTime()'; New = '' }
        @{ Old = '$(if ($c.first) { $span })'; New = '$span' }
        @{ Old = 'if (-not $old.EndsWith(''; from the card timestamps, not checked |'')) { return $old }'; New = '' }
        @{ Old = 'if ($row.WaitText -ne ''not recorded'') { return $row.Line }'; New = 'return $row.Line' })

Complete-Properties
