# What the mirror-play watcher (tools\Compare-MirrorWindow.ps1, Watch-MirrorSession.ps1) must get right.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Harness.ps1"

$compare = 'tools\Compare-MirrorWindow.ps1'
$functions = 'Split-MirrorLines', 'Get-MirrorLines', 'Get-MirrorClock', 'Read-MirrorTrace', 'Get-StickKey', 'Get-InputKey', 'Get-InputEdges', 'Get-MirrorOffset', 'Find-Row',
    'Get-RowAt', 'Get-Span', 'Get-Outside', 'Find-MirrorParting', 'Test-Hit', 'Find-Knock', 'Get-Angle', 'Test-Glide', 'Get-MirrorEvent', 'Get-KnownIssue'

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

Property 'a press during an import only names a newer file: its window is not judged' -Script 'tools\Watch-MirrorSession.ps1' `
    -Functions 'Get-SyncEvents' -Cases 1 `
    -Check {
        $line = { param($t, $what, $detail) "$t`tx`t$what`te`tLS302`ts.txt`tutc=$t.0000`t$detail" }
        $s = Get-SyncEvents @((& $line 1800000010 export ''), (& $line 1800000010 import-start ''), (& $line 1800000011 export ''),
            (& $line 1800000011 import-replaced ''), (& $line 1800000011 import-start ''), (& $line 1800000013 import-done ''), (& $line 1800000030 export ''))
        if ((@($s | ForEach-Object { [int]$_.Judge }) -join '') -ne '101') { throw ($s | ConvertTo-Json -Compress) }
        if ($s[1].Until -ne 1800000013.5) { throw "the next window opens at $($s[1].Until)" }
    } `
    -Breaks @{ Old = 'Judge = -not $running'; New = 'Judge = $true' }

Property 'an import that did not end equal is a case by what it left, unless only the copy has collected more' -Script 'tools\Watch-MirrorSession.ps1' `
    -Functions 'Get-SyncFailures' -Cases 1 `
    -Check {
        $line = { param($what, $text) "1800000010`tx`t$what`te`tLS302`ts.txt`tutc=1800000010.5000`t$text" }
        $ahead = 'counters 1 of 11 differ (collected item 1: 84 against 78) | gems 7 of 98 differ (LS302_design/Gem_1 only in the source; ...)'
        $behind = 'counters 1 of 11 differ (collected item 1: 78 against 84) | gems ok (98)'
        $lying = 'spawned loot 1 of 4 differ (BP_S2_Gem_Purple_C: +1 in the source)'
        $want = [ordered]@{
            "0.6 s, 0 categories differ: spyro ok (9) | gems ok (98); quests 1/4" = ''
            "0.6 s, 2 categories differ: spyro ok (9) | $ahead; quests 1/4" = ''
            "0.6 s, 3 categories differ: spyro ok (9) | $ahead | $lying; quests 1/4" = ''
            "0.6 s, 1 category differ: spyro ok (9) | $lying; quests 1/4" = 'the sync left a difference in spawned loot'
            "0.6 s, 1 category differ: $behind; quests 1/4" = 'the sync left a difference in counters'
            "6.0 s with a reload, 4 categories differ: spyro 1 of 9 differ (position 1546.8 units apart) | $ahead | level actors 13 of 171 differ (LS302_design/Shield only in the source; ...); quests 1/4" = 'the sync left a difference in level actors'
            "0.6 s, 1 category differ: spyro 1 of 9 differ (position 90.0 units apart) | gems ok (98); quests 1/4" = 'the sync left a difference in spyro'
        }
        foreach ($text in $want.Keys) {
            $got = @(Get-SyncFailures @((& $line 'import-done' $text)))
            if ("$($got.Cause)" -ne $want[$text]) { throw "'$($got.Cause)' for $text" }
            if ($got.Count -and $got[0].At -ne 1800000010.5) { throw "at $($got[0].At)" }
        }
        $failed = @(Get-SyncFailures @((& $line 'import-failed' 'error: the reload took 31 s'), (& $line 'import-failed' 'error: the reload took 12 s'), (& $line 'import-replaced' 'by t.txt')))
        if ($failed.Count -ne 2 -or $failed[0].Cause -ne $failed[1].Cause) { throw "failed: $($failed.Cause -join ' / ')" }
    } `
    -Breaks @{ Old = 'if ($ahead.Count -lt $notes.Count)'; New = 'if ($true)' }, @{ Old = 'if ($left.Count) {'; New = 'if ($false) {' },
        @{ Old = '$richer -and'; New = '' }

Property 'a later press that leaves the same difference is the same case, another one is not' -Script 'tools\Watch-MirrorSession.ps1' `
    -Functions 'Get-SyncFailures' -Cases 1 `
    -Check {
        $line = { param($t, $level, $text) "$t`tx`timport-done`te`t$level`ts.txt`tutc=$t.5000`t0.6 s, 1 category differ: $text; quests 1/4" }
        $keys = @(Get-SyncFailures @((& $line 1800000010 LS302 'counters 1 of 11 differ (item 20: 4 against 5) | level actors 5 of 96 differ (LS302_design/Cage_1: v:Open)'),
                (& $line 1800000020 LS302 'counters 1 of 11 differ (item 20: 3 against 5) | level actors 5 of 94 differ (LS302_design/Cage_1: v:Open)'),
                (& $line 1800000030 LS302 'counters 1 of 11 differ (item 20: 3 against 5) | level actors 5 of 94 differ (LS302_design/Cage_2: v:Open)'),
                (& $line 1800000040 LS303 'counters 1 of 11 differ (item 20: 3 against 5) | level actors 5 of 94 differ (LS302_design/Cage_1: v:Open)')) | ForEach-Object { $_.Key })
        if ($keys[0] -ne $keys[1]) { throw "two cases for one leftover: $($keys[0]) / $($keys[1])" }
        if (@($keys | Sort-Object -Unique).Count -ne 3) { throw "one case for different leftovers: $($keys -join ' / ')" }
    } `
    -Breaks @{ Old = 'Key = "left@$($f[4]) " +'; New = 'Key = "left@$at " +' }, @{ Old = '(?<![\w.])\d+(\.\d+)?(?![\w.])'; New = '.' }

Property 'games far apart for ten seconds without a sync are told once, from where they parted' -Script 'tools\Watch-MirrorSession.ps1' `
    -Functions 'Step-Apart' -Cases 20 `
    -Gen { param($r) @{ from = $r.Next(5, 20); long = $r.Next(2, 30); sync = $r.Next(0, 2) } } `
    -Check { param($c)
        $state = @{ Since = $null; Told = $false }
        # A sync six seconds after they parted starts the count again.
        $syncs = @(@{ Kind = 'apart'; At = $c.from + 1.0; Until = $c.from + 1.0 }) + @(if ($c.sync) { @{ Kind = 'export'; At = $c.from + 6.0; Until = $c.from + 6.5 } })
        $told = @(for ($t = 0.0; $t -lt 60; $t += 0.25) {
                $gap = if ($t -ge $c.from -and $t -lt $c.from + $c.long) { 400.0 } else { 20.0 }
                Step-Apart $state $t $gap $syncs
            })
        $since = if ($c.sync -and $c.long -gt 6) { $c.from + 6.75 } else { $c.from }
        $want = if ($c.from + $c.long - 0.25 - $since -ge 10) { "$since" } else { '' }
        if (($told -join ',') -ne $want) { throw "told '$($told -join ',')', want '$want'" }
    } `
    -Breaks @{ Old = '$state.Told = $true; return'; New = 'return' }, @{ Old = '$t - $state.Since -ge $long'; New = '$true' },
        @{ Old = '$synced = $true; break'; New = '$synced = $false; break' }

Property 'open cases come out as one issue per cause, most frequent first, with the case that replays best' -Script 'tools\Watch-MirrorSession.ps1' `
    -Functions 'Get-MirrorIssues' -Cases 1 `
    -Check {
        $case = { param($name, $verdict, $cause, $rest, $seconds) [pscustomobject]@{ name = $name; verdict = $verdict; cause = $cause; fromRest = $rest; seconds = $seconds } }
        $i = @(Get-MirrorIssues @((& $case 'case_01' 'unknown' 'on the ground' $true 9), (& $case 'case_02' 'unknown' 'skateboarding' $false 4),
                (& $case 'case_03' 'known' 'on the ground' $true 3), (& $case 'case_04' 'unknown' 'skateboarding' $true 12),
                (& $case 'case_05' 'apart' 'skateboarding' $true 8), (& $case 'case_06' 'noise' $null $false $null), (& $case 'case_07' 'sync' 'the sync left a difference in chests' $false $null)))
        if (($i.Cause -join ', ') -ne 'skateboarding, on the ground, the sync left a difference in chests' -or $i.Count -ne 3) { throw ($i | ConvertTo-Json -Compress) }
        if ($i[0].Count -ne 3 -or $i[1].Count -ne 1) { throw "counts $($i[0].Count), $($i[1].Count)" }
        if ($i[0].Example.name -ne 'case_05') { throw "example $($i[0].Example.name)" }
    } `
    -Breaks @{ Old = '@{ Expression = { -not $_.fromRest } }, '; New = '' }, @{ Old = "-in 'unknown', 'world parted', 'sync', 'apart'"; New = "-in 'unknown', 'known', 'world parted', 'sync', 'apart'" }

Property 'a nudge ends a window, and only a gap beyond the timing of inputs is judged' -Script 'tools\Watch-MirrorSession.ps1' `
    -Functions 'Get-SyncEvents' -Cases 1 `
    -Check {
        $line = { param($t, $what, $detail) "$t`tx`t$what`te`tLS102`tsync_spyro.txt`tutc=$t.0000`t$detail" }
        $s = Get-SyncEvents @((& $line 1800000010 export ''), (& $line 1800000011 nudge '4.0 units, facing 0.1, camera 0.0'),
            (& $line 1800000012 import-done ''), (& $line 1800000020 nudge '12.5 units, facing 1.0, camera 2.0'),
            (& $line 1800000030 nudge '96.1 units, facing 1.0, camera 2.0'), (& $line 1800000040 apart '410.0 units, facing 1.0, camera 2.0'))
        if ((@($s | ForEach-Object { [int]$_.Judge }) -join '') -ne '10011') { throw ($s | ConvertTo-Json -Compress) }
        if ($s[0].Until -ne 1800000012.5) { throw "the sync's window ends at $($s[0].Until)" }
        if ($s[2].At -ge 1800000020 -or $s[2].Until -le 1800000020) { throw 'a nudge lies inside a window' }
    } `
    -Breaks @{ Old = 'Judge = $gap -ge 30'; New = 'Judge = $true' }, @{ Old = '$export.Until = $time + 0.5'; New = '$syncs[$syncs.Count - 1].Until = $time + 0.5' }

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

Property 'a knockback in one game only is named with who did it, a jump or one in both games is not' -Script $compare `
    -Functions ($functions + 'Get-Thrower') -Cases 12 `
    -Gen { param($r) @{ fps = $r.Next(60, 321); angle = $r.NextDouble() * 6.28; what = $r.Next(0, 4) } } `
    -Check { param($c)
        # Stands, then is thrown at $at s: by an attack, or (jump) by his own button with the same speeds.
        $game = { param($fps, $at, $jump)
            for ($i = 0; $i / $fps -le 3; $i++) {
                $t = $i / $fps; $on = $t -ge $at; $u = [Math]::Max(0.0, $t - $at) * 360
                @{ T = $t; x = $u * [Math]::Cos($c.angle); y = $u * [Math]::Sin($c.angle); z = 0.0; yaw = 0.0; vz = $(if ($on) { 75.0 } else { 0.0 }); speed = $(if ($on) { 360.0 } else { 0.0 })
                    mode = $(if ($on) { 3 } else { 1 }); lx = 0.0; ly = 0.0; rx = 0.0; ry = 0.0; buttons = $(if ($jump -and $on) { 0x1000 } else { 0 }) }
            }
        }
        $jump = $c.what -eq 2
        $ra = @(& $game 30 $(if ($c.what -eq 1) { 9 } else { 1 }) $jump)
        $rb = @(& $game $c.fps $(if ($c.what -eq 0 -or $jump) { 9 } elseif ($c.what -eq 3) { 1.3 } else { 1 }) $jump)
        $e = Get-MirrorEvent $ra $rb @{ T = 1.0; Measure = 'speed' } 30 $c.fps
        $want = @('knock-A', 'knock-B', '', '')[$c.what]
        if ("$($e.Tags -like 'knock-*')" -ne $want) { throw "case $($c.what): tags $($e.Tags)" }
        if (($e.Cause -match '^knocked back') -ne [bool]$want) { throw "cause $($e.Cause)" }
        if ($want) {
            $rows = if ($c.what -eq 1) { $rb } else { $ra }
            $place = { param($d, $turn) , @(@{ T = 1.0; class = "At$d"; x = -$d * [Math]::Cos($c.angle + $turn); y = -$d * [Math]::Sin($c.angle + $turn); z = 0.0 }) }
            $by = Get-Thrower @{ Rhynoc = (& $place 300 0); Behind = (& $place 600 0); Beside = (& $place 100 1.5) } $rows (Find-Knock $rows 0 2)
            if ($by.Name -ne 'Rhynoc') { throw "thrown by $($by.Name)" }
        }
    } `
    -Breaks @{ Old = '-and -not ($rows[$j].buttons -band 0x1000); $j--) { }'; New = '-and $false; $j--) { }; $j = 0' }, @{ Old = 'if ($knockA -xor $knockB) { $tags'; New = 'if ($knockA -or $knockB) { $tags' },
        @{ Old = '/ ($d * $far) -gt 0.98'; New = '/ ($d * $far) -gt -2' }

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
        $rows = @(0..90 | ForEach-Object { @{ T = $_ / 30.0; x = 0.0; y = 0.0; z = 0.0; yaw = 0.0; vz = 0.0; speed = 0.0; mode = 7; lx = 0.0; ly = 0.0; rx = 0.0; ry = 0.0; buttons = 0 } })
        $e = Get-MirrorEvent $rows $rows @{ T = 2.0; Measure = 'position' } 30 30
        if ($e.Tags -contains 'ground' -or $e.Tags -notcontains 'other') { throw "tags $($e.Tags)" }
        foreach ($row in $rows) { $row.mode = 6 }
        $e = Get-MirrorEvent $rows $rows @{ T = 2.0; Measure = 'position' } 30 30
        if ($e.Tags -notcontains 'skate' -or $e.Tags -contains 'other' -or $e.Cause -notmatch '^skateboarding') { throw "mode 6: tags $($e.Tags), cause $($e.Cause)" }
    } `
    -Breaks @{ Old = "elseif (`$p.mode -eq 6 -or `$q.mode -eq 6) { 'skate' }"; New = '' }, @{ Old = "elseif (`$p.mode -eq 1 -or `$q.mode -eq 1) { 'ground' } else { 'other' }"; New = "else { 'ground' }" }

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

Property 'the sync test overlooks one enemy only the target killed, and nothing else' `
    -Script 'tools\tests\game\mirror_sync.ps1' -Functions 'Hide-OwnKill' -Cases 30 `
    -Gen { param($r) @{ fault = 'none', 'enemies', 'enemySide', 'item', 'actors', 'actorSide', 'gems' | Select-Object -Index $r.Next(7) } } `
    -Check { param($c)
        function Pick($fault, $then, $else) { if ($c.fault -eq $fault) { $then } else { $else } }
        $text = "3 categories differ: spyro ok (8) | counters 1 of 11 differ (collected item $(Pick 'item' 2 1): 22 against 20)" +
            " | gems $(Pick 'gems' '1 of 113 differ (G1 only in the source)' 'ok (113)')" +
            " | enemies $(Pick 'enemies' 2 1) of 51 differ (E1 alive only in the $(Pick 'enemySide' 'target' 'source'))" +
            " | level actors $(Pick 'actors' 2 1) of 171 differ (W1 only in the $(Pick 'actorSide' 'target' 'source')); quests 1/4"
        $clean = (Hide-OwnKill $text) -notmatch ' of \d+ differ'
        if ($clean -ne ($c.fault -eq 'none')) { throw "clean: $clean" }
    } `
    -Breaks @{ Old = 'enemies 1 of'; New = 'enemies \d+ of' }, @{ Old = 'collected item 1:'; New = 'collected item \d+:' },
        @{ Old = 'alive only in the source'; New = 'alive only in the \w+' }

Property 'a test starts only once its copy stands in the level it asked for, whatever a late resume or a refused trip did' `
    -Script 'tools\tests\game\TwoCopies.ps1' -Functions 'Wait-InLevel' -Cases 40 `
    -Gen { param($r) @{ first = 'LS313', 'LS201', 'LS204' | Get-Random -SetSeed $r.Next(); resume = $r.Next(0, 5); refuse = $r.Next(0, 3); never = $r.Next(8) -eq 0 } } `
    -Check { param($c)
        $script:Level = 'LS201'; $script:at = $c.first; $script:commands = 0; $script:clock = [datetime] '2026-01-01'; $script:refused = 0
        function Say { }
        function Start-Sleep { $script:clock = $script:clock.AddSeconds(4) }
        function Get-Date { $script:clock }
        function Invoke-In([string] $dir, [string] $command) {
            $script:commands++
            if ($script:commands -eq $c.resume) { $script:at = 'LS302' } # the level it resumes, late
            $ok = $true
            if ($command -match '^(swap|travel) (.+)') {
                $script:clock = $script:clock.AddSeconds(10)
                if ($c.never -or $script:refused -lt $c.refuse) { $script:refused++; $ok = $false }
                elseif ($Matches[1] -eq 'swap') { $script:at = "LS$($Matches[2])04" } else { $script:at = $Matches[2] }
            }
            [pscustomobject]@{ Ok = $ok; Text = "level=$($script:at) travelling=false swapping=false " }
        }
        $gaveUp = $false
        try { Wait-InLevel 'x' 'g' } catch { $gaveUp = $true }
        if (-not $gaveUp -and $script:at -ne 'LS201') { throw "started in $($script:at)" }
        if ($gaveUp -and -not $c.never) { throw 'gave up on a copy that could get there' }
    } `
    -Breaks @{ Old = 'if ((Invoke-In $dir ''state'' 5).Text -match "level=$Level ") { return }'; New = 'return' },
        @{ Old = 'if ($here -eq $Level) {'; New = 'if ($true) {' }

Complete-Properties
