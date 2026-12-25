# What the mirror-play watcher (tools\Compare-MirrorWindow.ps1, Watch-MirrorSession.ps1) must get right.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Harness.ps1"

$compare = 'tools\Compare-MirrorWindow.ps1'
$functions = 'Split-MirrorLines', 'Get-MirrorLines', 'Get-MirrorClock', 'Read-MirrorTrace', 'Get-StickKey', 'Get-InputKey', 'Get-InputEdges', 'Get-MirrorOffset', 'Find-Row',
    'Get-RowAt', 'Get-Span', 'Get-Outside', 'Find-MirrorParting', 'Test-Hit', 'Get-Angle', 'Test-Glide', 'Get-MirrorEvent', 'Get-KnownIssue'

$games = {
    # Spyro along +X: rests, runs from 1 s to 3 s, rests. The game reads the pad at its own frames, $lag late.
    # $stall: seconds after which he is held for 0.3 s while the stick stays pushed.
    function New-Game([double] $fps, [double] $lag, [double] $stall = 99) {
        $x = 0.0
        for ($i = 0; $i / $fps -le 4; $i++) {
            $t = $i / $fps
            $push = $t -ge 1 + $lag -and $t -lt 3 + $lag
            $v = if ($push -and -not ($t -ge $stall -and $t -lt $stall + 0.3)) { 270.0 } else { 0.0 }
            $x += $v / $fps
            @{ T = $t; x = $x; y = 0.0; z = 0.0; yaw = 0.0; vz = 0.0; speed = $v; mode = 1; lx = 0.0; ly = $(if ($push) { 1.0 } else { 0.0 }); rx = 0.0; ry = 0.0; buttons = 0 }
        }
    }
}

Property 'two games that read the same pad up to a frame apart never part' -Script $compare -Functions $functions -Cases 12 -Setup $games `
    -Gen { param($r) @{ fps = $r.Next(30, 321); lag = $r.NextDouble() / 40 } } `
    -Check { param($c)
        $found = Find-MirrorParting @(New-Game 30 0) @(New-Game $c.fps $c.lag) 0 3.9
        if ($found) { throw "parted on $($found.Measure) at $($found.T)" }
    } `
    -Breaks @{ Old = '$allowed = 8.0 + [Math]::Max($p0.speed, $q0.speed) / 30; $lastKey'; New = '$allowed = 0; $lastKey' }

Property 'a game held up under a pushed stick is found when it happens, and named a hit in that game' -Script $compare -Functions $functions -Cases 8 -Setup $games `
    -Gen { param($r) @{ fps = $r.Next(60, 321); at = 1.5 + $r.NextDouble() } } `
    -Check { param($c)
        $ra = @(New-Game 30 0); $rb = @(New-Game $c.fps 0 $c.at)
        $found = Find-MirrorParting $ra $rb 0 3.9
        if (-not $found -or [Math]::Abs($found.T - $c.at) -gt 0.1) { throw "stall at $($c.at) reported at $($found.T)" }
        if ($found.Measure -ne 'speed') { throw "found by $($found.Measure), want speed" }
        $e = Get-MirrorEvent $ra $rb $found 30 $c.fps
        if ($e.Tags -notcontains 'hit-B' -or $e.Measures -notcontains 'speed' -or $e.Signature -notmatch '270 vs 0 units/s') { throw "$($e.Tags) | $($e.Signature)" }
    } `
    -Breaks @{ Old = '(Get-Outside $q.speed @($sa | ForEach-Object { $_.speed })) -gt 25 -and'; New = '$false -and' },
        @{ Old = 'if ($hitA -xor $hitB)'; New = 'if ($false)' }

Property 'two traces are aligned by all their input changes, so one stray change does not shift them' -Script $compare -Functions $functions -Cases 20 `
    -Gen { param($r) @{ offset = $r.Next(-500, 500) / 10.0; gaps = @(1..8 | ForEach-Object { 0.3 + $r.NextDouble() }) } } `
    -Check { param($c)
        $t = 1.0; $n = 0
        $a = @(foreach ($g in $c.gaps) { $t += $g; $n++; @{ T = $t; Key = "0|$($n % 4)|0" } })
        # B's first change came 0.5 s late.
        $b = @(foreach ($e in $a) { @{ T = $e.T + $c.offset; Key = $e.Key } }); $b[0].T += 0.5
        $o = Get-MirrorOffset $a $b
        if ([Math]::Abs($o.Offset - $c.offset) -gt 0.001) { throw "offset $($o.Offset), want $($c.offset)" }
    } `
    -Breaks @{ Old = '@($edgesA | Select-Object -First 4) + @($edgesA | Select-Object -Last 4)'; New = '@($edgesA | Select-Object -First 1)' }

Property 'a parting is a known issue only when it meets every condition of the entry' -Script $compare -Functions 'Get-KnownIssue' -Cases 1 `
    -Check {
        $issues = @((Get-Content -Raw (Join-Path $script:Repo 'tools\mirror-known.json') | ConvertFrom-Json).issues)
        foreach ($i in $issues) {
            foreach ($need in 'doc', 'title') { if (-not $i.$need) { throw "$($i.id): no $need" } }
            if (-not (Test-Path (Join-Path $script:Repo $i.doc))) { throw "$($i.id): no $($i.doc)" }
        }
        $names = @((Get-Content -Raw (Join-Path $script:Repo 'tools\regressions.json') | ConvertFrom-Json).entries | ForEach-Object { $_.name })
        foreach ($i in $issues) { if ($names -notcontains $i.regression) { throw "$($i.id): no regression entry $($i.regression)" } }
        # Stopped by something in mid-air is no known issue: a debugger gets it.
        $hit = Get-KnownIssue $issues @('air', 'jump', 'after-release', 'hit', 'hit-B') @('speed', 'height')
        if ($hit) { throw "a mid-air hit matched $($hit.id)" }
        if ((Get-KnownIssue $issues @('air', 'jump') @('height')).id -ne 'jump-height') { throw 'a jump that rises differently is not jump-height' }
    } `
    -Breaks @{ Old = 'if (@($i.when.not | Where-Object { $tags -contains $_ }).Count) { continue }'; New = '' }

Property 'a case is replayed from the last rest before its window' -Script 'tools\Watch-MirrorSession.ps1' `
    -Functions 'Get-TraceSlice', 'Get-Segment', 'Write-PadTake' -Cases 10 `
    -Setup { . (Join-Path $script:Repo 'tools\Compare-MirrorWindow.ps1') } `
    -Gen { param($r) @{ from = $r.Next(30, 60) / 10.0 } } `
    -Check { param($c)
        $dir = Join-Path ([IO.Path]::GetTempPath()) "mirrortest_$PID"
        New-Item -ItemType Directory -Force $dir | Out-Null
        try {
            # Still until 2 s, then running.
            $lines = @('seg,t,x,y,z,yaw,speed,mode,lx,ly,rx,ry,lt,rt,buttons,cpitch,cyaw,utc') + @(0..80 | ForEach-Object {
                    $t = $_ / 10.0; $on = [int]($t -gt 2)
                    '1,{0},{1},0,0,90,{2},1,0,{3},0,0,0,0,0,-9,90,{4}' -f $t, $_, (270 * $on), $on, (1800000000 + $t) })
            Set-Content -LiteralPath (Join-Path $dir 'a.csv') -Value $lines
            $take = Write-PadTake (Join-Path $dir 'a.csv') (1800000000 + $c.from) 1800000008 'LS102' 'BP_X_C' $dir 'm'
            if (-not $take.FromRest) { throw 'not from a rest' }
            $pad = @(Get-Content (Join-Path $dir 'pad_m.csv'))
            if ($pad[2] -ne '# seg,1,LS102,BP_X_C,here,20,0,0,90,-9,90,3,0') { throw "header: $($pad[2])" }
            if ($pad[3] -ne '0.0000,0,0,0,0,0,0,0') { throw "first row: $($pad[3])" }
            # The recorded inputs say where the window's segment was played, whatever the session started in.
            Set-Content -LiteralPath (Join-Path $dir 'a_inputs.csv') -Value '# v2', '# seg,1,LS201,BP_Y_C,arrival,0,0,0,0,0,0,3,0,5'
            $take = Write-PadTake (Join-Path $dir 'a.csv') (1800000000 + $c.from) 1800000008 'LS102' 'BP_X_C' $dir 'm'
            $pad = @(Get-Content (Join-Path $dir 'pad_m.csv'))
            if ($take.Level -ne 'LS201' -or $pad[2] -notlike '# seg,1,LS201,BP_Y_C,here,*') { throw "level $($take.Level), header: $($pad[2])" }
        } finally { Remove-Item -Recurse -Force $dir }
    } `
    -Breaks @{ Old = '{ $start = $n; $rest = $true }'; New = '{ }' }, @{ Old = 'if ($named) { $level = $named.Level; $char = $named.Char }'; New = '' }

Property 'a sync is judged at its export, and the next window opens once the target had taken it over' -Script 'tools\Watch-MirrorSession.ps1' `
    -Functions 'Get-SyncEvents' -Cases 1 `
    -Check {
        $lines = "1800000010`tx`texport`tgame`tLS102`ts.txt`tutc=1800000010.2000 ", "1800000010`tx`timport-start`te`tLS102`ts.txt`tutc=1800000010.3000",
            "1800000012`tx`timport-done`te`tLS102`ts.txt`tutc=1800000012.0000 ", "1800000030`tx`texport`tgame`tLS102`tt.txt`t"
        $s = Get-SyncEvents $lines
        if ($s.Count -ne 2) { throw "$($s.Count) syncs" }
        if ($s[0].At -ne 1800000010.2 -or $s[0].Until -ne 1800000012.5 -or $s[1].At -ne 1800000030) { throw ($s | ConvertTo-Json -Compress) }
    } `
    -Breaks @{ Old = 'if ($event -eq ''export'')'; New = 'if ($true)' }

Property 'traces are laid side by side on their utc column, and rows from before it was calibrated are left out' -Script $compare `
    -Functions 'Split-MirrorLines', 'Get-MirrorLines', 'Get-MirrorClock', 'Read-MirrorTrace' -Cases 1 `
    -Check {
        $file = Join-Path ([IO.Path]::GetTempPath()) "mirrorutc_$PID.csv"
        try {
            Set-Content -LiteralPath $file -Value 'x,y,z,yaw,vz,speed,mode,lx,ly,rx,ry,buttons,wall,utc', '0,0,0,0,0,0,1,0,0,0,0,0,3,-1.0000', '0,0,0,0,0,0,1,0,0,0,0,0,4,1800000000.5000'
            $t = Read-MirrorTrace $file
            if (-not $t.Shared -or $t.Rows.Count -ne 1 -or $t.Rows[0].T -ne 1800000000.5) { throw "shared $($t.Shared), $($t.Rows.Count) rows, T $($t.Rows[0].T)" }
        } finally { Remove-Item $file }
    } `
    -Breaks @{ Old = 'if ($clock.Shared -and $r.T -lt 0) { continue }'; New = '' }

Property 'what was hit is the nearest character the two games had in different places' -Script $compare `
    -Functions 'Get-Contact', 'Get-PartedCharacter' -Cases 20 `
    -Gen { param($r) @{ moved = 40.0 + $r.Next(0, 300); where = $r.Next(0, 80) } } `
    -Check { param($c)
        $row = { param($x, $t) , @(@{ T = $t; class = 'X_C'; x = $x; y = 0.0; z = 0.0 }) }
        $a = @{ Ram = (& $row (100.0 + $c.moved) 10.0); Gem = (& $row 5.0 10.0); Duck = (& $row 900.0 10.0) }
        $b = @{ Ram = (& $row $c.where 50.0); Gem = (& $row 8.0 50.0); Duck = (& $row 1200.0 50.0) }
        $contact = Get-Contact $a $b 10 50 @{ x = 0.0; y = 0.0; z = 0.0 }
        if ($contact.Name -contains 'Duck') { throw 'a far character counts as touched' }
        $p = Get-PartedCharacter $contact
        $want = [Math]::Abs(100 + $c.moved - $c.where) -gt 30
        if ($want -ne ($p.Name -eq 'Ram')) { throw "Ram $($c.where) vs $(100 + $c.moved): parted $($p.Name)" }
        # Elsewhere in the two games, but too far from the contact to be what he hit.
        $far = Get-PartedCharacter (Get-Contact @{ Sheep = (& $row 200.0 10.0) } @{ Sheep = (& $row (200.0 + $c.moved) 50.0) } 10 50 @{ x = 0.0; y = 0.0; z = 0.0 })
        if ($far) { throw "a sheep 200 units off counts as hit" }
    } `
    -Breaks @{ Old = '$_.Apart -gt $tolerance'; New = '$false' }, @{ Old = 'if ($closest -gt $reach) { continue }'; New = '' },
        @{ Old = '$_.Closest -le $touch -and '; New = '' }

Property 'mode 5 is a glide only out of a fall with the jump button: swimming at the surface and flying are no known issue' -Script $compare -Functions $functions -Cases 6 `
    -Gen { param($r) @{ fps = $r.Next(60, 321); enter = $r.Next(0, 3) } } `
    -Check { param($c)
        # On the ground, then mode 5 from 1 s: out of a jump with the button (0), a fall into water (1), up from a dive with it (2).
        $game = { param($fps)
            for ($i = 0; $i / $fps -le 3; $i++) {
                $t = $i / $fps
                $mode = if ($t -lt 0.6) { 1 } elseif ($t -lt 1) { @(3, 3, 4)[$c.enter] } else { 5 }
                $jump = $c.enter -ne 1 -and $t -ge 0.95 -and $t -lt 1.2
                @{ T = $t; x = 300.0 * $t; y = 0.0; z = 0.0; yaw = 0.0; vz = 0.0; speed = 300.0; mode = $mode; lx = 0.0; ly = 1.0; rx = 0.0; ry = 0.0; buttons = $(if ($jump) { 0x1000 } else { 0 }) }
            }
        }
        $ra = @(& $game 30); $rb = @(& $game $c.fps)
        $e = Get-MirrorEvent $ra $rb @{ T = 2.0; Measure = 'speed' } 30 $c.fps
        $want = if ($c.enter -eq 0) { 'glide' } else { 'fly' }
        if ($e.Tags -notcontains $want) { throw "entered by $($c.enter): tags $($e.Tags), want $want" }
        $issues = @((Get-Content -Raw (Join-Path $script:Repo 'tools\mirror-known.json') | ConvertFrom-Json).issues)
        $known = Get-KnownIssue $issues $e.Tags $e.Measures
        if (($c.enter -eq 0) -ne ($known.id -eq 'glide')) { throw "entered by $($c.enter): known issue '$($known.id)'" }
    } `
    -Breaks @{ Old = 'if ($rows[$i].mode -ne 3) { return $false }'; New = '' },
        @{ Old = 'if ($rows[$j].buttons -band 0x1000) { return $true }'; New = 'return $true' }

Property 'a movement mode the table does not name is not the ground' -Script $compare -Functions $functions -Cases 1 `
    -Check {
        $rows = @(0..90 | ForEach-Object { @{ T = $_ / 30.0; x = 0.0; y = 0.0; z = 0.0; yaw = 0.0; vz = 0.0; speed = 0.0; mode = 6; lx = 0.0; ly = 0.0; rx = 0.0; ry = 0.0; buttons = 0 } })
        $e = Get-MirrorEvent $rows $rows @{ T = 2.0; Measure = 'position' } 30 30
        if ($e.Tags -contains 'ground' -or $e.Tags -notcontains 'other') { throw "tags $($e.Tags)" }
    } `
    -Breaks @{ Old = "elseif (`$p.mode -eq 1 -or `$q.mode -eq 1) { 'ground' } else { 'other' }"; New = "else { 'ground' }" }

Property 'a trace read from its end has every row from the asked time on, and never a row still being written' -Script $compare -Functions 'Split-MirrorLines', 'Get-MirrorLines' -Cases 8 `
    -Gen { param($r) $n = $r.Next(400, 900); @{ rows = $n; since = $n - $r.Next(5, 60) } } `
    -Check { param($c)
        $file = Join-Path ([IO.Path]::GetTempPath()) "mirrortail_$PID.csv"
        try {
            $all = @('seg,t,utc') + @(1..$c.rows | ForEach-Object { '1,{0},{1}.5000' -f $_, (1800000000 + $_) })
            # The last row is half written.
            [IO.File]::WriteAllText($file, ($all -join "`n") + "`n1,9,18000")
            $since = 1800000000.0 + $c.since
            $got = @(Get-MirrorLines $file $since 512)
            if ($got[0] -ne $all[0]) { throw "header: $($got[0])" }
            $want = @($all | Select-Object -Skip $c.since)
            $have = @($got | Where-Object { $_ -match '^1,\d+,(\d+\.\d+)$' -and [double]$Matches[1] -ge $since })
            if (($have -join '|') -ne ($want -join '|')) { throw "$($have.Count) rows from $since on, want $($want.Count)" }
            if ($got.Count -ge $all.Count) { throw 'read the whole file' }
            if ($got -contains '1,9,18000' -or @(Get-MirrorLines $file) -contains '1,9,18000') { throw 'a half-written row was read' }
        } finally { Remove-Item $file }
    } `
    -Breaks @{ Old = '-and $first -ge 0 -and $first -le $since'; New = '' }, @{ Old = '$lines[0..($lines.Count - 2)]'; New = '$lines' }

Property 'a window with nothing in it is not called noise' -Script $compare `
    -Functions ($functions + 'Get-MirrorOrigin', 'Get-Fps', 'Read-Near', 'Get-Contact', 'Get-PartedCharacter', 'Compare-Mirror') -Cases 1 -Setup $games `
    -Check {
        $dir = Join-Path ([IO.Path]::GetTempPath()) "mirrorempty_$PID"
        New-Item -ItemType Directory -Force $dir | Out-Null
        try {
            $keys = 'x', 'y', 'z', 'yaw', 'vz', 'speed', 'mode', 'lx', 'ly', 'rx', 'ry', 'buttons', 'T'
            foreach ($g in @(@('a', 30), @('b', 240))) {
                $lines = @(($keys -join ',') -replace 'T$', 't') + @(New-Game $g[1] 0 | ForEach-Object { $r = $_; ($keys | ForEach-Object { $r[$_] }) -join ',' })
                Set-Content -LiteralPath (Join-Path $dir "$($g[0]).csv") -Value $lines
            }
            # The sync before ended after this one began.
            $r = Compare-Mirror (Join-Path $dir 'a.csv') (Join-Path $dir 'b.csv') 3 10 3.5 @()
            if ($r.Verdict -ne 'unusable') { throw "verdict $($r.Verdict)" }
            $r = Compare-Mirror (Join-Path $dir 'a.csv') (Join-Path $dir 'b.csv') 3.9 10 ([double]::NaN) @()
            if ($r.Verdict -ne 'noise') { throw "the same pad: verdict $($r.Verdict), $($r.Why)" }
        } finally { Remove-Item -Recurse -Force $dir }
    } `
    -Breaks @{ Old = 'if ($start -ge $end) {'; New = 'if ($false) {' }

Complete-Properties
