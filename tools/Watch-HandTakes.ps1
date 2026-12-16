<#
.SYNOPSIS
    While someone plays by hand, records a level replay take per level visit at 30 FPS and checks each one.

.DESCRIPTION
    Polls the probe (`state`) every -Interval seconds. Once the player has stood in a level for two polls in
    a row, it sets the cap (-Cap, default 30: the reference the takes are replayed against at high caps) and
    starts a take (`replay-record start`); at the first sign of leaving (the level changes, the probe stops
    answering through a loading screen, or a travel starts) it stops it. A recording does not stop by itself
    across a level load, which is why this watches for it.

    After each take it writes one line to -Out (and the console): the take id, its length, the rows with any
    stick or button input, who was playing (Spyro takes replay; Sheila, Sparx, Byrd, Bentley and Agent 9 only
    record a reference trace), the framerate recorded at, deaths in its actor trace, and a verdict: OK, SHORT
    (under -MinSeconds), NO INPUT (no input rows: the replay could not read this character's input) or
    NO FILES. Lines starting "TAKE" are for a Monitor to read as they come.

    Stop it by creating build\handtakes\stop (it stops a take in progress first).
.EXAMPLE
    .\tools\Watch-HandTakes.ps1 -Out build\handtakes\session.log
#>
param([int] $Cap = 30, [double] $Interval = 2, [double] $MinSeconds = 5, [string] $Out = '')
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Config.ps1')
$probe = Join-Path $PSScriptRoot 'Invoke-Probe.ps1'
$dir = Join-Path $RepoRoot 'build\handtakes'
New-Item -ItemType Directory -Force $dir | Out-Null
if (-not $Out) { $Out = Join-Path $dir ("session_{0:yyyyMMdd_HHmmss}.log" -f (Get-Date)) }
$stopFile = Join-Path $dir 'stop'
Remove-Item $stopFile -ErrorAction SilentlyContinue
$inv = [Globalization.CultureInfo]::InvariantCulture

function Write-Line([string] $text) {
    $line = "{0:HH:mm:ss} {1}" -f (Get-Date), $text
    # A reader tailing the file can hold it for a moment.
    for ($i = 0; $i -lt 20; $i++) {
        try {
            $fs = [IO.FileStream]::new($Out, 'Append', 'Write', 'ReadWrite')
            $bytes = [Text.Encoding]::ASCII.GetBytes($line + "`r`n")
            $fs.Write($bytes, 0, $bytes.Length); $fs.Close(); break
        } catch { Start-Sleep -Milliseconds 50 }
    }
    Write-Output $line
}
function Invoke-P([string] $command, [int] $timeout = 8) {
    $text = & $probe $command -Timeout $timeout 2>$null | Out-String
    if ($LASTEXITCODE -ne 0) { return $null }
    return $text.Trim()
}
function Get-State {
    $s = Invoke-P 'state' 5
    if (-not $s -or $s -notmatch '^ok: level=(\S+)') { return $null }
    $h = @{}
    foreach ($m in [regex]::Matches($s, '(\w+)=(\S+)')) { $h[$m.Groups[1].Value] = $m.Groups[2].Value }
    return $h
}
function Get-Pawn {
    $c = Invoke-P 'eval local p = UEHelpers.GetPlayerController().Pawn; return (p and p:IsValid()) and p:GetClass():GetFName():ToString() or "none"' 5
    if ($c -match '^ok:\s*(.+)$') { return $Matches[1].Trim() }
    return '?'
}

function Test-Take([string] $id, [string] $pawn, [string] $level) {
    $inputs = Join-Path $ProbeDir "replay_${id}_inputs.csv"
    if (-not (Test-Path $inputs)) { Write-Line "TAKE $id $level NO FILES (no inputs csv)"; return }
    $rows = @(Import-Csv $inputs)
    $secs = if ($rows.Count) { [double]::Parse($rows[-1].t, $inv) } else { 0 }
    $active = 0
    foreach ($r in $rows) {
        $any = $false
        foreach ($p in $r.PSObject.Properties) {
            if ($p.Name -in 't', 'cpitch', 'cyaw') { continue }
            $v = 0.0
            if ([double]::TryParse($p.Value, [Globalization.NumberStyles]::Float, $inv, [ref] $v) -and [math]::Abs($v) -gt 0.01) { $any = $true; break }
        }
        if ($any) { $active++ }
    }
    $fps = if ($rows.Count -gt 1 -and $secs -gt 0) { ($rows.Count - 1) / $secs } else { 0 }
    $deaths = 0
    foreach ($a in Get-ChildItem $ProbeDir -Filter "replay_${id}*actors*.csv" -ErrorAction SilentlyContinue) {
        $deaths += @(Select-String -LiteralPath $a.FullName -Pattern '^# death,' -ErrorAction SilentlyContinue).Count
    }
    $verdict = if ($rows.Count -eq 0 -or $active -eq 0) { 'NO INPUT' } elseif ($secs -lt $MinSeconds) { 'SHORT' } else { 'OK' }
    $who = if ($pawn -match 'Spyro|CPS1999_Playable') { "$pawn (replayable)" } else { "$pawn (reference trace only)" }
    Write-Line ("TAKE {0} {1} {2}: {3:N1} s, {4} rows ({5} with input), recorded at {6:N1} FPS, {7} death(s), {8}" -f
        $id, $level, $verdict, $secs, $rows.Count, $active, $fps, $deaths, $who)
}

$rec = $null      # { level, pawn, started }
$seen = $null     # level seen at the last poll while standing
$seenPos = $null  # where Spyro stood when the level was first seen
$moved = $false   # the player has moved him since
$quiet = 0
Write-Line "WATCH started: cap $Cap, poll ${Interval} s, log $Out"
while ($true) {
    $stopping = Test-Path $stopFile
    $s = Get-State
    if ($rec) {
        $leaving = $stopping -or -not $s -or $s.level -ne $rec.level -or $s.travelling -eq 'true' -or $s.replay -ne 'recording'
        if ($leaving) {
            $why = if ($stopping) { 'watch stopped' } elseif (-not $s) { 'probe silent (loading?)' } elseif ($s.level -ne $rec.level) { "now in $($s.level)" } elseif ($s.travelling -eq 'true') { 'travel' } else { "recording ended ($($s.replay))" }
            $ans = if ($s -and $s.replay -ne 'recording') { $null } else { Invoke-P 'replay-record stop' 15 }
            if ($ans -match '(LS\d+_\d+_\d+)') { Test-Take $Matches[1] $rec.pawn $rec.level }
            else {
                # Stopped already (Home, or the probe ended it).
                $t = Invoke-P "takes $($rec.level)" 8
                if ($t -match '(LS\d+_\d+_\d+)') { Test-Take $Matches[1] $rec.pawn $rec.level } else { Write-Line "TAKE ? $($rec.level) stop failed ($why): $ans" }
            }
            Write-Line "STOP $($rec.level): $why"
            $rec = $null; $seen = $null; $quiet = 0; $moved = $false
            # $s is from before the stop: poll again rather than adopt the take just stopped.
            if (-not $stopping) { Start-Sleep -Milliseconds ([int]($Interval * 1000)); continue }
        }
    }
    if ($stopping) { break }
    if (-not $rec -and $s -and $s.replay -eq 'recording' -and $s.level -match '^LS\d+$') {
        $rec = @{ level = $s.level; pawn = (Get-Pawn); started = Get-Date }
        Write-Line "START $($s.level) as $($rec.pawn) (a recording already running)"
    }
    if (-not $rec -and $s -and $s.level -match '^LS\d+$' -and $s.travelling -ne 'true' -and $s.replay -eq 'idle' -and $s.mode -match 'Walking|Falling|Swimming|Flying|Custom') {
        if ($seen -eq $s.level) { $quiet++ } else { $seen = $s.level; $quiet = 1; $seenPos = $s.rel; $moved = $false }
        # Starting a take reloads the level's gameplay sublevels, which breaks an intro or cutscene.
        if (-not $moved -and ($s.rel -ne $seenPos -or [double]::Parse($s.speed, $inv) -gt 1)) { $moved = $true }
        if ($quiet -ge 2 -and $moved -and (Invoke-P 'settle skip=0 quiet=1 timeout=4' 8) -notmatch '(?m)^done') { $quiet = 1 }
        if ($quiet -ge 2 -and $moved) {
            Invoke-P "cap $Cap" 5 | Out-Null
            # No level reset before a hand take: the reload drops what the story placed.
            Invoke-P 'eval require("config").REPLAY_RESET_BEFORE_RECORD = false; return "ok"' 5 | Out-Null
            $ans = Invoke-P 'replay-record start' 10
            if ($ans -match '^(ok|started|done)') {
                $rec = @{ level = $s.level; pawn = (Get-Pawn); started = Get-Date }
                Write-Line "START $($s.level) as $($rec.pawn) at cap $Cap"
            } else {
                Write-Line "START $($s.level) failed: $ans"
                $quiet = 0
            }
        }
    }
    Start-Sleep -Milliseconds ([int]($Interval * 1000))
}
Write-Line 'WATCH stopped'
