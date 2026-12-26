<#
.SYNOPSIS
    Watches a mirror-play session: after each sync it compares the ten seconds before, and writes a case folder. A sync
    that did not end equal and ten seconds far apart without a sync are cases too.
    No AI: an unknown case gets a debugger brief and a tests file (docs/findings/mirror-watcher.md).
.PARAMETER Session
    The session's folder (build\mirror\<stamp>). Cases go in its cases\ folder, listed in cases.md.
.PARAMETER At
    Judge these times instead of reading sync_events.txt: seconds since the reference trace's first row.
.PARAMETER Once
    Handle the syncs recorded so far and exit.
.PARAMETER TraceA
    The traces, when session.json does not name them (traceA, traceB: absolute, or relative to the session).
#>
param([Parameter(Mandatory = $true)] [string] $Session, [double[]] $At, [string] $SyncFile, [string] $TraceA, [string] $TraceB,
    [string] $Level, [double] $Seconds = 10, [switch] $Once)
$ErrorActionPreference = 'Stop'
# Dot-sourcing runs its param block in this scope, over $At among others.
$syncTimes = $At; $window = $Seconds
. "$PSScriptRoot\Compare-MirrorWindow.ps1"
$Seconds = $window
$Session = (Resolve-Path -LiteralPath $Session).Path
if (-not $SyncFile) { $SyncFile = Join-Path $Session 'sync_events.txt' }
$casesDir = Join-Path $Session 'cases'
$issues = @((Get-Content -Raw -LiteralPath "$PSScriptRoot\mirror-known.json" | ConvertFrom-Json).issues)

function Get-SessionInfo {
    $f = Join-Path $Session 'session.json'
    if (Test-Path -LiteralPath $f) { try { return Get-Content -Raw -LiteralPath $f | ConvertFrom-Json } catch { } }
}

function Resolve-Trace([string] $given, [string] $named, [string] $pattern) {
    foreach ($p in $given, $named) {
        if (-not $p) { continue }
        $full = if ([IO.Path]::IsPathRooted($p)) { $p } else { Join-Path $Session $p }
        if (Test-Path -LiteralPath $full) { return $full }
    }
    $hit = @(Get-ChildItem -Path (Join-Path $Session $pattern) -ErrorAction SilentlyContinue)[0]
    if ($hit) { return $hit.FullName }
}

# The syncs in sync_events.txt: At, the source's export (utc=<seconds>, else the line's leading Unix second), and
# Until, when the target had taken it over. A nudge or a gap too large for one (apart) ends a window too: mirror-sync.md.
function Get-SyncEvents($lines) {
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $syncs = New-Object Collections.Generic.List[object]
    $export = $null; $running = $false
    foreach ($line in $lines) {
        $f = $line -split "`t"
        $time = $null
        if ($line -match '\butc=(\d+(\.\d+)?)') { $time = [double]::Parse($Matches[1], $inv) }
        elseif ($f.Count -gt 1 -and $f[0] -match '^\d+$') { $time = [double]$f[0] }
        if ($null -eq $time) { continue }
        # A bare utc= line is an export.
        $event = @($f | Where-Object { $_ -cmatch '^(export|import-start|import-done|import-failed|import-replaced|nudge|apart)$' })[0]
        if (-not $event -and $f.Count -eq 1) { $event = 'export' }
        # During an import there is nothing to judge: the press only names a newer file.
        if ($event -eq 'export') { $export = @{ Kind = 'export'; At = $time; Until = $time + 6; Judge = -not $running }; $syncs.Add($export) }
        elseif ($event -in 'nudge', 'apart') {
            $gap = if ($line -match '([\d.]+) units') { [double]::Parse($Matches[1], $inv) } else { 0 }
            $syncs.Add(@{ Kind = $event; At = $time - 0.05; Until = $time + $(if ($event -eq 'nudge') { 0.1 } else { 0 }); Judge = $gap -ge 30 })
        }
        elseif ($event -eq 'import-start') { $running = $true }
        elseif ($event -like 'import-*') { $running = $false; if ($export) { $export.Until = $time + 0.5 } }
    }
    return , $syncs.ToArray()
}

# The imports that failed or did not end equal: At, Cause (which categories), Text. What only the copy has collected
# is left out: no sync can take that back (mirror-sync.md). Key: the same for a later press that left the same.
function Get-SyncFailures($lines) {
    foreach ($line in $lines) {
        $f = $line -split "`t"
        if ($f.Count -lt 8 -or $f[2] -notin 'import-done', 'import-failed' -or $f[6] -notmatch '^utc=(\d+(\.\d+)?)') { continue }
        $at = [double]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture)
        if ($f[2] -eq 'import-failed') {
            [pscustomobject]@{ At = $at; Cause = 'sync failed: ' + ($f[7] -replace 'LS\d+', 'LS###' -replace '\d+', 'N'); Text = $f[7]; Key = 'left@{0:F3}' -f $at }
            continue
        }
        if ($f[7] -notmatch 'differ: (.*?)(; quests [^;]*)?$') { continue }
        $parts = $Matches[1] -split ' \| '
        # Its gems lie there in the source only because this game has picked them up.
        $richer = $f[7] -match 'collected item 1: (\d+) against (\d+)' -and [int]$Matches[1] -gt [int]$Matches[2]
        $left = @(foreach ($part in $parts) {
                if ($part -notmatch '^(.+?) \d+ of \d+ differ \((.*)\)$') { continue }
                $name = $Matches[1]
                $notes = @($Matches[2] -split '; ' | Where-Object { $_ -ne '...' })
                $ahead = @($notes | Where-Object {
                        ($name -eq 'gems' -and $_ -match ' only in the source$') -or
                        ($name -eq 'spawned loot' -and $richer -and $_ -match '_Gem_\w+: \+\d+ in the source$') -or
                        ($name -eq 'counters' -and $_ -match '^collected item \d+: (\d+) against (\d+)$' -and [int]$Matches[1] -gt [int]$Matches[2]) })
                if ($ahead.Count -lt $notes.Count) { @{ Name = $name; Part = $part } }
            })
        if ($left.Count) {
            # Where Spyro is follows from the timing; what else is left says more.
            $names = @($left | ForEach-Object { $_.Name })
            if ($names.Count -gt 1) { $names = @($names | Where-Object { $_ -ne 'spyro' }) }
            $text = @($left | ForEach-Object { $_.Part }) -join ' | '
            [pscustomobject]@{ At = $at; Cause = 'the sync left a difference in ' + ($names -join ', '); Text = $text
                Key = "left@$($f[4]) " + ($text -replace '(?<![\w.])\d+(\.\d+)?(?![\w.])', 'N') }
        }
    }
}

# One look at how far apart the games are. $state: Since (when they went beyond $far), Told. Returns the time a stretch
# without a sync began once it has lasted $long seconds, else nothing.
function Step-Apart($state, [double] $t, [double] $gap, $syncs, [double] $far = 150, [double] $long = 10) {
    $synced = $false
    foreach ($s in $syncs) { if ($s.Kind -ne 'apart' -and $s.At -le $t -and ($s.Until -ge $t -or ($null -ne $state.Since -and $s.At -gt $state.Since))) { $synced = $true; break } }
    if ($synced -or $gap -le $far) { $state.Since = $null; $state.Told = $false; return }
    if ($null -eq $state.Since) { $state.Since = $t }
    if (-not $state.Told -and $t - $state.Since -ge $long) { $state.Told = $true; return $state.Since }
}

# Where Spyro was in a trace, by quarter seconds of its utc clock, from $from on: { quarter = x, y, z }.
function Get-TracePlaces([string] $path, [double] $from) {
    $places = @{}
    $lines = @(Get-MirrorLines $path $from 128KB)
    $clock = Get-MirrorClock $lines
    if (-not $clock.Shared) { return $places }
    $inv = [Globalization.CultureInfo]::InvariantCulture
    for ($n = 1; $n -lt $lines.Count; $n++) {
        $v = $lines[$n] -split ','
        if ($v.Count -ne $clock.Count) { continue }
        $t = [double]::Parse($v[$clock.Time], $inv)
        if ($t -lt $from) { continue }
        $quarter = [long][Math]::Floor($t * 4)
        if (-not $places.ContainsKey($quarter)) { $places[$quarter] = @('x', 'y', 'z' | ForEach-Object { [double]::Parse($v[$clock.Col[$_]], $inv) }) }
    }
    return $places
}

# The stretches that have reached their length since the last look; $state.Next is where that one ended.
function Find-ApartStretches($state, [string] $pathA, [string] $pathB, $syncs) {
    $a = Get-TracePlaces $pathA $state.Next
    $b = Get-TracePlaces $pathB $state.Next
    foreach ($quarter in @($a.Keys | Where-Object { $b.ContainsKey($_) } | Sort-Object)) {
        $p = $a[$quarter]; $q = $b[$quarter]
        Step-Apart $state ($quarter / 4) ([Math]::Sqrt([Math]::Pow($p[0] - $q[0], 2) + [Math]::Pow($p[1] - $q[1], 2) + [Math]::Pow($p[2] - $q[2], 2))) $syncs
        $state.Next = ($quarter + 1) / 4
    }
}

# The header and the rows of a live or finished trace between two times of its own clock.
function Get-TraceSlice([string] $path, [double] $from, [double] $to) {
    $lines = @(Get-MirrorLines $path $from)
    $clock = Get-MirrorClock $lines
    $lines[0]
    for ($n = 1; $n -lt $lines.Count; $n++) {
        $v = $lines[$n] -split ','
        if ($v.Count -ne $clock.Count) { continue }
        $t = [double]::Parse($v[$clock.Time], [Globalization.CultureInfo]::InvariantCulture)
        if ($t -ge $from -and $t -le $to) { $lines[$n] }
    }
}

# The utc of a live trace's last whole row, -1 when it has none.
function Get-TraceEnd([string] $path) {
    $s = New-Object IO.FileStream($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
        $reader = New-Object IO.StreamReader($s)
        $names = @($reader.ReadLine() -split ',')
        $utc = [array]::IndexOf($names, 'utc')
        $null = $s.Seek(-[Math]::Min([long]4096, $s.Length), [IO.SeekOrigin]::End); $reader.DiscardBufferedData()
        $end = -1.0
        foreach ($l in Split-MirrorLines $reader.ReadToEnd()) {
            $v = $l -split ','; $t = 0.0
            if ($utc -ge 0 -and $v.Count -eq $names.Count -and [double]::TryParse($v[$utc], [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref] $t)) { $end = $t }
        }
        return $end
    } finally { $s.Dispose() }
}

# The level and character of a trace's segment, from the recorded inputs: <trace>_inputs.csv in a finished session,
# pad_<take>.csv beside a live trace. $null when they do not say.
function Get-Segment([string] $trace, [string] $seg) {
    foreach ($inputs in ($trace -replace '\.csv$', '_inputs.csv'), ($trace -replace '_ref\.csv$', '.csv')) {
        if ($inputs -eq $trace -or -not (Test-Path -LiteralPath $inputs)) { continue }
        foreach ($l in Get-MirrorLines $inputs) { if ($l -match "^# seg,$seg,([^,]+),([^,]+),") { return @{ Level = $Matches[1]; Char = $Matches[2] } } }
    }
}

# The reference trace's window as a pad take (docs/pad-replay.md), from the last rest before it: a replay cannot give
# Spyro a speed. $level and $char only stand in when the recorded inputs do not name the window's segment.
function Write-PadTake([string] $trace, [double] $from, [double] $to, [string] $level, [string] $char, [string] $dir, [string] $id) {
    $lines = @(Get-TraceSlice $trace ($from - 15) $to)
    $clock = Get-MirrorClock $lines
    $col = $clock.Col
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $rows = @(for ($n = 1; $n -lt $lines.Count; $n++) { , ($lines[$n] -split ',') })
    if (-not $rows.Count) { return $null }
    $seg = $rows[-1][$col['seg']]
    $named = Get-Segment $trace $seg
    if ($named) { $level = $named.Level; $char = $named.Char }
    if (-not $level) { return $null }
    $rows = @($rows | Where-Object { $_[$col['seg']] -eq $seg })
    $start = 0; $rest = $false
    for ($n = 0; $n -lt $rows.Count -and [double]::Parse($rows[$n][$clock.Time], $inv) -le $from + 0.5; $n++) {
        $r = $rows[$n]
        if ([double]$r[$col['speed']] -lt 1 -and [double]$r[$col['lx']] -eq 0 -and [double]$r[$col['ly']] -eq 0 -and $r[$col['mode']] -eq '1' -and $r[$col['buttons']] -eq '0') { $start = $n; $rest = $true }
    }
    $rows = @($rows | Select-Object -Skip $start)
    $first = $rows[0]
    $t0 = [double]::Parse($first[$col['t']], $inv)
    $pad = New-Object Collections.Generic.List[string]
    $pad.Add("# v2|mirror=$id"); $pad.Add('t,lx,ly,rx,ry,lt,rt,buttons')
    $pad.Add(('# seg,1,{0},{1},here,{2},{3},{4},{5},{6},{7},3,0' -f $level, $char, $first[$col['x']], $first[$col['y']], $first[$col['z']],
                $first[$col['yaw']], $first[$col['cpitch']], $first[$col['cyaw']]))
    $ref = New-Object Collections.Generic.List[string]
    $ref.Add($lines[0])
    foreach ($r in $rows) {
        $t = ([double]::Parse($r[$col['t']], $inv) - $t0).ToString('F4', $inv)
        $pad.Add((@($t) + @('lx', 'ly', 'rx', 'ry', 'lt', 'rt', 'buttons' | ForEach-Object { $r[$col[$_]] })) -join ',')
        $copy = @($r); $copy[$col['seg']] = '1'; $copy[$col['t']] = $t
        $ref.Add($copy -join ',')
    }
    [IO.File]::WriteAllLines((Join-Path $dir "pad_$id.csv"), $pad)
    [IO.File]::WriteAllLines((Join-Path $dir "pad_${id}_ref.csv"), $ref)
    return @{ Id = $id; Level = $level; FromRest = $rest; Length = ([double]::Parse($rows[-1][$col['t']], $inv) - $t0) }
}

function Get-FixSwitches {
    $config = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\ue4ss\Mods\HighFpsSlidingAndJumpFix\Scripts\config.lua')
    @($config | ForEach-Object { if ($_ -match '^\s*(FIX_\w+)\s*=\s*true') { $Matches[1] } })
}

# The replay take and tests of a case; an unknown one also gets a debugger brief, a parted world a character brief.
function Write-CaseTests($r, [string] $dir, [string] $name, $info, [string] $pathA) {
    $level = if ($Level) { $Level } elseif ($info.level) { $info.level } else { $null }
    $cap = if ($info.capB) { [int]$info.capB } else { 320 }
    $take = Write-PadTake $pathA ($r.Origin + $r.Start) ($r.Origin + $r.End) $level '__CHAR__' $dir "mirror_$name"
    if ($take) {
        $r.FromRest = $take.FromRest; $r.Seconds = [Math]::Round($take.Length, 1)
        $level = $take.Level
        $off = @(Get-FixSwitches)
        $tests = @(foreach ($c in 30, $cap) {
                @{ cap = $c; fixes = 'on'; fixOff = @() }
                @{ cap = $c; fixes = 'off'; fixOff = $off }
            })
        @{ take = $take.Id; level = $level; seconds = [Math]::Round($take.Length, 1); clip = ($r.Tags -contains 'hit'); tests = $tests } |
            ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $dir 'tests.json') -Encoding UTF8
    }
    $queued = if ($take) {
        "Queued after play by ``tools\Queue-MirrorCases.ps1``: take ``$($take.Id)`` ($([Math]::Round($take.Length, 1)) s$(if (-not $take.FromRest) { ', NOT starting at rest: it may not reproduce' })) at 30 and $cap, fixes on and off; runs land in ``runs\``."
    } else { 'No replay test: the level is unknown (give -Level) or the window has no rows.' }
    if ($r.Verdict -eq 'world parted') {
        @(
            "# Character question: $name"
            ''
            $(if ($r.Tags -like 'knock-*') { "Mirror play: in one game only, Spyro was knocked back from the direction of **$($r.Character.Name)** ($($r.Character.Class))." }
                else { "Mirror play: Spyro bumped into **$($r.Character.Name)** ($($r.Character.Class)), which was in another place in the two games." })
            "Level $level, $($r.FpsA) vs $($r.FpsB) FPS reached. Not a Spyro movement bug."
            'The question: does this character move differently with the framerate? Load the `npc-accel-check` skill (`tools/Compare-ReplayActors.ps1`).'
            "- $queued"
        ) | Set-Content -LiteralPath (Join-Path $dir 'npc.md') -Encoding UTF8
        return
    }
    if ($r.Verdict -ne 'unknown') { return }
    @(
        "# Debugger brief: $name"
        ''
        'Load the `spyro-fps-bug-hunt` skill first. Mirror play: one pad drove a 30 FPS game and a faster copy, and they parted.'
        ''
        "- What happened: **$($r.Signature)**"
        "- Level $level, $($r.FpsA) vs $($r.FpsB) FPS reached, at $('{0:F2}' -f $r.Time) s of the window's clock (report.md)."
        '- Files here: `report.md`, `A_window.csv` (30 FPS), `B_window.csv`, `pad_*.csv` (the replay take), `tests.json`.'
        "- $queued"
        '- It matched no entry of `tools/mirror-known.json`. Check `docs/findings/` for it before measuring; if it is known after all, add the entry.'
        '- One live pair is not proof: repeat at each cap and a second fast cap before calling it a framerate bug.'
    ) | Set-Content -LiteralPath (Join-Path $dir 'brief.md') -Encoding UTF8
}

# The cases nobody knows a reason for, by cause, most frequent first. Example: the one that replays best, from a rest and short.
function Get-MirrorIssues($cases) {
    $open = @($cases | Where-Object { $_.cause -and $_.verdict -in 'unknown', 'world parted', 'sync', 'apart' })
    $groups = @($open | Group-Object { $_.cause } | Sort-Object @{ Expression = 'Count'; Descending = $true }, Name)
    foreach ($g in $groups) {
        $best = @($g.Group | Sort-Object @{ Expression = { -not $_.fromRest } }, @{ Expression = { if ($_.seconds) { $_.seconds } else { 1e6 } } }, name)[0]
        [pscustomobject]@{ Cause = $g.Name; Count = $g.Count; Example = $best; Names = @($g.Group | ForEach-Object { $_.name }) }
    }
}

function Write-CaseList {
    $cases = New-Object Collections.Generic.List[object]
    $rows = @(foreach ($f in Get-ChildItem -Path (Join-Path $casesDir '*\verdict.json') -ErrorAction SilentlyContinue | Sort-Object FullName) {
            $v = Get-Content -Raw -LiteralPath $f.FullName | ConvertFrom-Json
            $v | Add-Member name $f.Directory.Name
            $cases.Add($v)
            $what = if ($v.signature) { $v.signature } else { $v.why }
            $doc = @('brief.md', 'npc.md' | Where-Object { Test-Path (Join-Path $f.DirectoryName $_) })[0]
            $next = if ($doc) { "[$($doc -replace '\.md$')](cases/$($f.Directory.Name)/$doc) $($v.character)" } else { "$($v.known)" }
            "| [$($f.Directory.Name)](cases/$($f.Directory.Name)/report.md) | $($v.verdict) | $what | $next |"
        })
    $issues = @(Get-MirrorIssues $cases)
    $top = @(if ($issues.Count) {
            "## Issues: $(($issues | Measure-Object Count -Sum).Sum) open case(s), $($issues.Count) cause(s)"
            '', '| cause | cases | best example | all |', '|---|---|---|---|'
            foreach ($i in $issues) { "| $($i.Cause) | $($i.Count) | [$($i.Example.name)](cases/$($i.Example.name)/report.md): $($i.Example.signature) | $($i.Names -join ', ') |" }
            '', '## All cases', ''
        })
    @('# Mirror cases', '') + $top + @('| case | verdict | what | brief, character or known issue |', '|---|---|---|---|') + $rows |
        Set-Content -LiteralPath (Join-Path $Session 'cases.md') -Encoding UTF8
}

# The case folder's verdict, by which later looks know the case ($key) and the list is written.
function Write-Verdict($r, [string] $dir, [string] $key) {
    @{ verdict = $r.Verdict; signature = $r.Signature; why = $r.Why; known = $r.Known.id; character = $r.Character.Name; tags = $r.Tags
        measures = $r.Measures; key = $key; cause = $r.Cause; fromRest = [bool]$r.FromRest; seconds = $r.Seconds } |
        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $dir 'verdict.json') -Encoding UTF8
}

# An import that did not make the games equal: nothing to replay, only what it left.
function New-SyncCase([string] $name, $failure, [string] $key) {
    $dir = Join-Path $casesDir $name
    New-Item -ItemType Directory -Force $dir | Out-Null
    @("# Sync case: $($failure.Cause)", '', "- $($failure.Text)", '- The import''s lines: `sync_events.txt`, and `sync:` in the copy''s UE4SS.log. How an import works: `docs/findings/mirror-sync.md`.') |
        Set-Content -LiteralPath (Join-Path $dir 'report.md') -Encoding UTF8
    Write-Verdict @{ Verdict = 'sync'; Signature = $failure.Cause; Cause = $failure.Cause } $dir $key
    Write-CaseList
    Write-Output "${name}: sync - $($failure.Cause)"
}

# One sync: the window before $time (shared clock, or seconds into the reference trace), never before $previous.
# $apart: the games then stayed far apart, which is a case also when the window does not show why.
function New-MirrorCase([string] $name, [double] $time, [double] $previous, [string] $key, [switch] $apart) {
    $dir = Join-Path $casesDir $name
    New-Item -ItemType Directory -Force $dir | Out-Null
    $info = Get-SessionInfo
    $pathA = Resolve-Trace $TraceA $info.traceA 'A_cap*.csv'
    $pathB = Resolve-Trace $TraceB $info.traceB 'B_cap*.csv'
    if (-not $pathA -or -not $pathB) { $r = @{ Verdict = 'unusable'; Why = 'no traces: give -TraceA and -TraceB' } }
    else {
        try { $r = Compare-Mirror $pathA $pathB $time $Seconds $previous $issues }
        catch { $r = @{ Verdict = 'unusable'; Why = "comparison failed: $_" } }
    }
    if ($apart) {
        $r.Apart = 'After this the two games stayed more than 150 units apart for over 10 s without a sync.'
        if ($r.Verdict -in 'noise', 'unusable') {
            $r.Verdict = 'apart'; $r.Cause = 'apart for over 10 s'
            $r.Signature = "apart for over 10 s without a sync$(if ($r.Why) { ": $($r.Why)" } else { ', parted little by little' })"
        }
    }
    if ($null -ne $r.Start) {
        Get-TraceSlice $pathA ($r.Origin + $r.Start - 1) ($r.Origin + $r.End) | Set-Content -LiteralPath (Join-Path $dir 'A_window.csv') -Encoding ascii
        Get-TraceSlice $pathB ($r.Origin + $r.Start - 1 + $r.Offset) ($r.Origin + $r.End + $r.Offset) | Set-Content -LiteralPath (Join-Path $dir 'B_window.csv') -Encoding ascii
    }
    Format-MirrorReport $r | Set-Content -LiteralPath (Join-Path $dir 'report.md') -Encoding UTF8
    if ($r.Verdict -in 'unknown', 'world parted' -or $r.Tags -contains 'hit') { Write-CaseTests $r $dir $name $info $pathA }
    Write-Verdict $r $dir $key
    Write-CaseList
    Write-Output "${name}: $($r.Verdict)$(if ($r.Signature) { " - $($r.Signature)" } elseif ($r.Why) { " - $($r.Why)" })"
}

# Waits until both live traces have reached $time; the probe writes them out about once a second.
function Wait-Trace([double] $time) {
    $info = Get-SessionInfo
    $paths = @((Resolve-Trace $TraceA $info.traceA 'A_cap*.csv'), (Resolve-Trace $TraceB $info.traceB 'B_cap*.csv'))
    for ($i = 0; $i -lt 30 -and $paths[0] -and $paths[1]; $i++) {
        $late = @($paths | Where-Object { (Get-TraceEnd $_) -lt $time })
        if (-not $late.Count) { return }
        Start-Sleep -Milliseconds 500
    }
}

New-Item -ItemType Directory -Force $casesDir | Out-Null
if ($syncTimes) {
    for ($n = 0; $n -lt $syncTimes.Count; $n++) { New-MirrorCase ('case_{0:D2}' -f ($n + 1)) $syncTimes[$n] $(if ($n) { $syncTimes[$n - 1] } else { [double]::NaN }) "at@$n" }
    return
}

# Cases by what they are of, so that a look at the same events again makes none twice.
$caseOf = @{}
foreach ($f in Get-ChildItem -Path (Join-Path $casesDir '*\verdict.json') -ErrorAction SilentlyContinue) {
    $key = (Get-Content -Raw -LiteralPath $f.FullName | ConvertFrom-Json).key
    if ($key) { $caseOf[$key] = $f.Directory.Name }
}
function Get-NewCaseName([string] $key) {
    if ($caseOf[$key]) { return }
    $last = @(Get-ChildItem -Path $casesDir -Directory -Filter 'case_*' | ForEach-Object { [int]($_.Name -replace '\D') } | Sort-Object)[-1]
    $caseOf[$key] = 'case_{0:D2}' -f ([int]$last + 1)
    return $caseOf[$key]
}
$apartState = @{ Since = $null; Told = $false; Next = 0.0 }

$pidFile = Join-Path $Session 'watch.pid'
Set-Content -LiteralPath $pidFile -Value $PID
try {
    while ($true) {
        # Read before the syncs, so none written just before the session ended is missed.
        $info = Get-SessionInfo
        $over = $Once -or (Test-Path (Join-Path $Session 'watch.stop')) -or $null -ne $info.inputSamples
        $lines = @(); $syncs = @()
        if (Test-Path -LiteralPath $SyncFile) { $lines = @(Get-Content -LiteralPath $SyncFile) }
        if ($lines.Count) { $syncs = Get-SyncEvents $lines }
        for ($n = 0; $n -lt $syncs.Count; $n++) {
            if (-not $syncs[$n].Judge) { continue }
            $key = '{0}@{1:F3}' -f $syncs[$n].Kind, $syncs[$n].At
            $name = Get-NewCaseName $key
            if (-not $name) { continue }
            if (-not $over) { Wait-Trace $syncs[$n].At }
            New-MirrorCase $name $syncs[$n].At $(if ($n) { $syncs[$n - 1].Until } else { [double]::NaN }) $key
        }
        foreach ($failure in @(Get-SyncFailures $lines)) {
            $name = Get-NewCaseName $failure.Key
            if ($name) { New-SyncCase $name $failure $failure.Key }
        }
        $pathA = Resolve-Trace $TraceA $info.traceA 'A_cap*.csv'
        $pathB = Resolve-Trace $TraceB $info.traceB 'B_cap*.csv'
        if ($pathA -and $pathB) {
            try { $stretches = @(Find-ApartStretches $apartState $pathA $pathB $syncs) }
            catch { $stretches = @(); Write-Output "how far apart the games are was not read: $_" }
            foreach ($since in $stretches) {
                $key = 'apart-for@{0:F3}' -f $since
                $name = Get-NewCaseName $key
                $before = @($syncs | Where-Object { $_.Until -le $since })
                if ($name) { New-MirrorCase $name ($since + 0.5) $(if ($before.Count) { $before[-1].Until } else { [double]::NaN }) $key -apart }
            }
        }
        if ($over) { break }
        Start-Sleep -Seconds 2
    }
} finally { Remove-Item -LiteralPath $pidFile -ErrorAction SilentlyContinue }
$briefs = @(Get-ChildItem -Path (Join-Path $casesDir '*\brief.md') -ErrorAction SilentlyContinue)
if ($briefs.Count) {
    Write-Output 'Debugger briefs (start none while the user plays):'
    $briefs | ForEach-Object { Write-Output "  $($_.FullName)" }
}
