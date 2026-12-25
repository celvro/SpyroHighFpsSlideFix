<#
.SYNOPSIS
    Watches a mirror-play session: after each sync it compares the ten seconds before, and writes a case folder.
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
# Until, when the target had taken it over (the traces are not comparable in between).
function Get-SyncEvents($lines) {
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $syncs = New-Object Collections.Generic.List[object]
    foreach ($line in $lines) {
        $f = $line -split "`t"
        $time = $null
        if ($line -match '\butc=(\d+(\.\d+)?)') { $time = [double]::Parse($Matches[1], $inv) }
        elseif ($f.Count -gt 1 -and $f[0] -match '^\d+$') { $time = [double]$f[0] }
        if ($null -eq $time) { continue }
        # A bare utc= line is an export.
        $event = @($f | Where-Object { $_ -cmatch '^(export|import-start|import-done|import-failed)$' })[0]
        if (-not $event -and $f.Count -eq 1) { $event = 'export' }
        if ($event -eq 'export') { $syncs.Add(@{ At = $time; Until = $time + 6 }) }
        elseif ($event -like 'import-*' -and $event -ne 'import-start' -and $syncs.Count) { $syncs[$syncs.Count - 1].Until = $time + 0.5 }
    }
    return , $syncs.ToArray()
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
            "Mirror play: Spyro bumped into **$($r.Character.Name)** ($($r.Character.Class)), which was in another place in the two games."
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

function Write-CaseList {
    $rows = @(foreach ($f in Get-ChildItem -Path (Join-Path $casesDir '*\verdict.json') -ErrorAction SilentlyContinue | Sort-Object FullName) {
            $v = Get-Content -Raw -LiteralPath $f.FullName | ConvertFrom-Json
            $what = if ($v.signature) { $v.signature } else { $v.why }
            $doc = @('brief.md', 'npc.md' | Where-Object { Test-Path (Join-Path $f.DirectoryName $_) })[0]
            $next = if ($doc) { "[$($doc -replace '\.md$')](cases/$($f.Directory.Name)/$doc) $($v.character)" } else { "$($v.known)" }
            "| [$($f.Directory.Name)](cases/$($f.Directory.Name)/report.md) | $($v.verdict) | $what | $next |"
        })
    @('# Mirror cases', '', '| case | verdict | what | brief, character or known issue |', '|---|---|---|---|') + $rows |
        Set-Content -LiteralPath (Join-Path $Session 'cases.md') -Encoding UTF8
}

# One sync: the window before $time (shared clock, or seconds into the reference trace), never before $previous.
function New-MirrorCase([string] $name, [double] $time, [double] $previous) {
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
    if ($null -ne $r.Start) {
        Get-TraceSlice $pathA ($r.Origin + $r.Start - 1) ($r.Origin + $r.End) | Set-Content -LiteralPath (Join-Path $dir 'A_window.csv') -Encoding ascii
        Get-TraceSlice $pathB ($r.Origin + $r.Start - 1 + $r.Offset) ($r.Origin + $r.End + $r.Offset) | Set-Content -LiteralPath (Join-Path $dir 'B_window.csv') -Encoding ascii
    }
    Format-MirrorReport $r | Set-Content -LiteralPath (Join-Path $dir 'report.md') -Encoding UTF8
    if ($r.Verdict -in 'unknown', 'world parted' -or $r.Tags -contains 'hit') { Write-CaseTests $r $dir $name $info $pathA }
    @{ verdict = $r.Verdict; signature = $r.Signature; why = $r.Why; known = $r.Known.id; character = $r.Character.Name; tags = $r.Tags; measures = $r.Measures } |
        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $dir 'verdict.json') -Encoding UTF8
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
    for ($n = 0; $n -lt $syncTimes.Count; $n++) { New-MirrorCase ('case_{0:D2}' -f ($n + 1)) $syncTimes[$n] $(if ($n) { $syncTimes[$n - 1] } else { [double]::NaN }) }
    return
}

$pidFile = Join-Path $Session 'watch.pid'
Set-Content -LiteralPath $pidFile -Value $PID
try {
    while ($true) {
        # Read before the syncs, so none written just before the session ended is missed.
        $info = Get-SessionInfo
        $over = $Once -or (Test-Path (Join-Path $Session 'watch.stop')) -or $null -ne $info.inputSamples
        $syncs = @()
        if (Test-Path -LiteralPath $SyncFile) { $syncs = Get-SyncEvents @(Get-Content -LiteralPath $SyncFile) }
        for ($n = 0; $n -lt $syncs.Count; $n++) {
            $name = 'case_{0:D2}' -f ($n + 1)
            if (Test-Path (Join-Path $casesDir "$name\verdict.json")) { continue }
            if (-not $over) { Wait-Trace $syncs[$n].At }
            New-MirrorCase $name $syncs[$n].At $(if ($n) { $syncs[$n - 1].Until } else { [double]::NaN })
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
