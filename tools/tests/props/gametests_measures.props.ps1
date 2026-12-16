# What the game tests' own measurements must get right whatever the framerate.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Harness.ps1"

$helpers = {
    function Near($got, $want, $tol, $what) { if ($null -eq $got -or [Math]::Abs($got - $want) -gt $tol) { throw "${what}: $got, want $want within $tol" } }
    # Frames along +X; $speedAt gives the speed a frame ends with.
    function New-Walk([double] $fps, [double] $length, $speedAt) {
        $x = 0.0
        for ($i = 0; $i / $fps -le $length; $i++) {
            $v = [double](& $speedAt ($i / $fps)); $x += $v / $fps
            [pscustomobject]@{ t = $i / $fps; dt = 1 / $fps; x = $x; y = 0.0; z = 0.0; vx = $v; vy = 0.0; hs = $v; mode = 1
                yaw = 0.0; camyaw = 0.0; cyaw = 0.0; pid = 0; px = 0.0; py = 0.0; pz = 0.0 }
        }
    }
}

Property 'a kick is timed from its slowdown to its one braking frame, and the distance after it covers 0.2 s' `
    -Script 'tools\tests\game\char_sheila_measure.ps1' -Functions 'Hs', 'Hd', 'Get-Kick' -Cases 25 -Setup $helpers `
    -Gen { param($r) @{ fps = $r.Next(30, 331); start = 0.42 + 0.1 * $r.NextDouble(); length = 0.3 + 0.5 * $r.NextDouble() } } `
    -Check { param($c)
        $end = $c.start + $c.length
        $dip = [Math]::Min(99.0, 3400 / $c.fps) # one engine braking frame
        $rows = @(New-Walk $c.fps ($end + 0.4) {
            param($t)
            if ($t -lt $c.start) { 315 } elseif ($t -ge $end) { 204.75 - $dip } else { [Math]::Max(204.75, 315 - 1500 * ($t - $c.start + 1 / $c.fps)) }
        })
        $k = Get-Kick $rows
        if (-not $k) { throw 'no kick found' }
        Near $k.length $c.length (1 / $c.fps + 1e-6) 'kick length'
        Near $k.dist (0.2 * (204.75 - $dip)) ((204.75 - $dip) / 2 / $c.fps + 1e-3) 'distance after it'
    } `
    -Breaks @{ Old = '$s -lt $prev - 0.5)'; New = '$s -lt $prev - 50)' },
        @{ Old = '$r.t -gt $start.t + 0.2 -and '; New = '' },
        @{ Old = '$f = if ($b.t -gt $a.t) { [math]::Min(1, [math]::Max(0, ($at - $a.t) / ($b.t - $a.t))) } else { 1 }'; New = '$f = 1' }

Property 'a phase is measured from its own onset and its true top speed, not the host clock or a one-frame spike' `
    -Script 'tools\tests\game\char_agent9_compare.ps1' -Functions 'AngleDiff', 'Measure-Phase' -Cases 15 -Setup $helpers `
    -Gen { param($r) @{ fps = $r.Next(60, 321); late = 0.1 + 0.4 * $r.NextDouble(); spike = $r.Next(2) -eq 1 } } `
    -Check { param($c)
        $release = $c.late + 1
        $rows = @(New-Walk $c.fps ($release + 0.4) {
            param($t)
            if ($t -lt $c.late) { 0 } elseif ($t -lt $release) { [Math]::Min(315.0, 650 * ($t - $c.late)) } else { [Math]::Max(0.0, 315 - 1575 * ($t - $release)) }
        })
        if ($c.spike) { $rows[[int]($c.fps * ($c.late + 0.8))].hs = 400 }
        $m = Measure-Phase @{ rows = $rows; shots = @() } @{ start = 0.1 } ($release + 0.4)
        Near $m['t90'] (0.9 * 315 / 650) (3 / $c.fps) 'time to 90% speed'
        Near $m['stop time'] 0.19 (3 / $c.fps) 'stop time'
    } `
    -Breaks @{ Old = '{ $peak = $sortedHs[2] }'; New = '{ }' },
        @{ Old = '$start = if ($i0 -gt 0) { $w[$i0 - 1] } else { $onset }'; New = '$start = $w[0]' }

Property 'a replay that never ran is an error, not a comparison with the trace an earlier request left' `
    -Script 'tools\tests\game\npcmoves_proof.ps1' -Functions 'Get-NewRun' -Cases 8 `
    -Gen { param($r) @{ ran = $r.Next(2) -eq 1; old = $r.Next(1, 4) } } `
    -Check { param($c)
        $dir = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid())
        New-Item -ItemType Directory $dir | Out-Null
        try {
            $since = Get-Date
            for ($i = 1; $i -le $c.old; $i++) {
                $f = New-Item (Join-Path $dir "replay_T_run320_old${i}_actors.csv")
                $f.LastWriteTime = $since.AddMinutes(-$i)
            }
            if ($c.ran) { (New-Item (Join-Path $dir 'replay_T_run30_new_actors.csv')).LastWriteTime = $since.AddSeconds(30) }
            $got = try { (Get-NewRun $dir 'T' $since).Name } catch { 'none' }
            $want = if ($c.ran) { 'replay_T_run30_new_actors.csv' } else { 'none' }
            if ($got -ne $want) { throw "got $got, want $want" }
        } finally { Remove-Item -Recurse -Force $dir }
    } `
    -Breaks @{ Old = ' | Where-Object { $_.LastWriteTime -ge $since }'; New = '' }

Property 'a tweak replaces its key once in its own section, keeps every other line and writes no byte order mark' `
    -Script 'tools\tests\game\ini_tweak.ps1' -Functions 'Write-NoBom', 'Set-IniValues' -Cases 20 `
    -Gen { param($r) @{ has = $r.Next(2) -eq 1; section = $r.Next(2) -eq 1 } } `
    -Check { param($c)
        $path = [IO.Path]::GetTempFileName()
        try {
            $lines = @('[Other]', 'r.A=1', 'r.B=2')
            if ($c.section) { $lines += '[Mine]'; if ($c.has) { $lines += 'r.A=5' }; $lines += 'r.C=3', '[Last]', 'r.A=7' }
            [IO.File]::WriteAllLines($path, [string[]]$lines)
            Set-IniValues $path 'Mine' ([pscustomobject]@{ 'r.A' = '9' })
            if ([IO.File]::ReadAllBytes($path)[0] -ne [byte][char]'[') { throw 'a byte order mark' }
            $got = @(Get-Content $path | Where-Object { $_ })
            $at = [array]::IndexOf($got, '[Mine]')
            $mine = @(for ($i = $at + 1; $i -lt $got.Count -and $got[$i] -notlike '`[*'; $i++) { $got[$i] })
            if (@($mine -like 'r.A=*').Count -ne 1 -or $mine -notcontains 'r.A=9') { throw "[Mine] is $mine" }
            $rest = @($got | Where-Object { $_ -notin 'r.A=9', '[Mine]' }) -join ' '
            $want = @($lines | Where-Object { $_ -notin 'r.A=5', '[Mine]' }) -join ' '
            if ($rest -ne $want) { throw "the rest is $rest" }
        } finally { [IO.File]::Delete($path) }
    } `
    -Breaks @{ Old = '"$($p.Name)=$($p.Value)"; $found = $true }'; New = '"$($p.Name)=$($p.Value)" }' },
        @{ Old = 'for ($i = $start + 1; $i -lt $end; $i++)'; New = 'for ($i = 0; $i -lt $lines.Count; $i++)' },
        @{ Old = '[Text.UTF8Encoding]::new($false)'; New = '[Text.UTF8Encoding]::new($true)' }

Complete-Properties
