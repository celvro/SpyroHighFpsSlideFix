<#
.SYNOPSIS
    Regression suite for the shipped fix mod: replays one take per fix at 30 FPS and at 320, judges each
    against its manifest entry and prints a pass/fail table. Exit 0 only when every check passed.

.DESCRIPTION
    The manifest (tools/regressions.json, see docs/regressions.md) lists one entry per shipped fix. A
    runnable entry names a level replay take and the checks that prove the fix. For each one the suite:

      1. gets Spyro into the take's level (swap to its game first when needed, then travel),
      2. replays the take at every cap in the entry's 'caps' (30 first) through tools\Invoke-Probe.ps1,
      3. harness check: the 30 FPS run against the take's own recording (replay_<take>_ref.csv), whose
         largest gap over 'harness.until' seconds (0 = the whole take) must stay under 'harness.max'.
         A failure here means the replay itself is off, so the entry reports ERROR, not FAIL,
      4. judges every other cap's run against THIS suite's 30 FPS run with the entry's checks
         (tools/RegressionMeasures.ps1 has the kinds). A check with "all": true judges the 30 FPS run too.

    A probe entry ('probe' instead of 'take') is for a fix no replay can reach unattended (a trigger box, a
    ride): at each cap it runs probe commands (usually tickwatch) in the entry's level and judges one number
    of the last command's answer against the 30 FPS run's ('probeValue'); its harness checks the 30 FPS value
    against the one the entry expects.

    Results: PASS, FAIL (a measurement out of tolerance: the fix regressed) or ERROR (could not measure:
    a replay failed, the take did not exercise the fix, the harness drifted). Entries with 'needsTake'
    have no take yet and are listed as TODO; they never fail the suite.

    Meant to be queued with the game test coordinator (docs/gametest.md):
        tools\Request-GameTest.ps1 -Script tools\Test-Regressions.ps1 -Timeout 3600
    and works the same against a game you started yourself when no coordinator runs.

.PARAMETER Only
    Entry names to run (comma-separated or several). Default: every runnable entry.

.PARAMETER Caps
    Override every entry's caps (30 is always added first).

.PARAMETER NoReplay
    Replay nothing: judge the newest existing run of each take at each cap (re-analysis, or a dry run of
    the checks without a game).

.PARAMETER List
    Print the manifest (runnable entries and the takes still needed) and exit.

.PARAMETER Manifest
    Another manifest file (default tools\regressions.json).

.EXAMPLE
    tools\Test-Regressions.ps1 -Only rams,step-up

.EXAMPLE
    tools\Request-GameTest.ps1 -Script tools\Test-Regressions.ps1 -Arguments 'step-up' -Timeout 1800
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)] [string[]] $Only,
    [int[]] $Caps,
    [switch] $NoReplay,
    [switch] $List,
    [string] $Manifest
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"
. "$PSScriptRoot\RegressionMeasures.ps1"

if (-not $Manifest) { $Manifest = Join-Path $PSScriptRoot 'regressions.json' }
$m = Get-Content -LiteralPath $Manifest -Raw | ConvertFrom-Json
# -Only a,b arrives as one string when the coordinator passes it through -Arguments.
$Only = @($Only | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$known = @($m.entries | ForEach-Object { $_.name })
foreach ($n in $Only) { if ($known -notcontains $n) { throw "-Only: no entry '$n' in $Manifest (entries: $($known -join ', '))" } }

$runnable = @($m.entries | Where-Object { ($_.take -or $_.probe) -and -not $_.needsTake -and (-not $Only.Count -or $Only -contains $_.name) })
$todo = @($m.entries | Where-Object { $_.needsTake -and (-not $Only.Count -or $Only -contains $_.name) })

if ($List) {
    Write-Output 'Runnable:'
    $runnable | ForEach-Object { Write-Output ("  {0,-22} {1,-24} {2}" -f $_.name, $(if ($_.take) { $_.take } else { "probe $($_.probe.level)" }), $_.fix) }
    Write-Output 'Needs a take (record by hand):'
    $todo | ForEach-Object { Write-Output ("  {0,-22} {1}" -f $_.name, $_.needsTake) }
    exit 0
}

$probe = Join-Path $PSScriptRoot 'Invoke-Probe.ps1'
function Invoke-ProbeCmd([double] $timeout, [string[]] $words) {
    $out = & $probe -Quiet -Timeout $timeout @words 2>&1 | ForEach-Object { "$_" }
    [pscustomobject]@{ code = $LASTEXITCODE; text = ($out -join "`n").Trim() }
}

# Spyro into the take's level: LS1xx is Spyro 1, LS2xx Spyro 2, LS3xx Spyro 3.
function Enter-Level([string] $level) {
    $st = Invoke-ProbeCmd 150 @('state')
    if ($st.code -ne 0) { throw "state failed: $($st.text)" }
    $here = if ($st.text -match 'level=(\S+)') { $Matches[1] } else { '' }
    if ($here -eq $level) { return }
    if ($here -notmatch '^LS(\d)' -or $Matches[1] -ne $level.Substring(2, 1)) {
        Write-Host "  swap $($level.Substring(2, 1)) (in $here)"
        $r = Invoke-ProbeCmd 240 @('swap', $level.Substring(2, 1))
        if ($r.code -ne 0) { throw "swap failed: $($r.text)" }
    }
    Write-Host "  travel $level"
    $r = Invoke-ProbeCmd 240 @('travel', $level)
    if ($r.code -ne 0) { throw "travel $level failed: $($r.text)" }
    # A swap answers "done" as soon as the new game's level is named, while its sublevels are still
    # streaming in; a replay started then (its reset reloads those sublevels) crashed the game on
    # 2026-12-12. Wait until Spyro has stood in the level for a while.
    $deadline = (Get-Date).AddSeconds(90); $settled = 0
    while ($settled -lt 3) {
        if ((Get-Date) -gt $deadline) { throw "$level did not settle within 90 s after the travel" }
        Start-Sleep -Seconds 4
        $st = Invoke-ProbeCmd 60 @('state')
        if ($st.code -eq 0 -and $st.text -match "level=$level " -and $st.text -match 'travelling=false swapping=false') { $settled++ } else { $settled = 0 }
    }
}

function Resolve-ProbeFile([string] $p) { if ([IO.Path]::IsPathRooted($p)) { $p } else { Join-Path $ProbeDir $p } }

# One replay at one cap; returns the trace path.
function Invoke-Replay([string] $take, [int] $cap, [double] $timeout) {
    if ($NoReplay) {
        $files = @(Get-ChildItem $ProbeDir -Filter "replay_${take}_run${cap}_*.csv" | Where-Object { $_.Name -notlike '*_actors.csv' })
        if (-not $files.Count -and $cap -gt 30) { $files = @(Get-ChildItem $ProbeDir -Filter "replay_${take}_run0_*.csv" | Where-Object { $_.Name -notlike '*_actors.csv' }) }
        if (-not $files.Count) { throw "no existing run of $take at $cap (-NoReplay)" }
        return ($files | Sort-Object LastWriteTime | Select-Object -Last 1).FullName
    }
    $r = Invoke-ProbeCmd $timeout @('replay', "take=$take", "cap=$cap")
    if ($r.code -ne 0) { throw "replay at $cap failed: $($r.text)" }
    if ($r.text -notmatch 'trace=(.+)$') { throw "replay at $cap answered without a trace: $($r.text)" }
    Resolve-ProbeFile $Matches[1].Trim()
}

# A probe entry at one cap: set the cap, run the setup commands, then the measuring command, whose answer's
# key=value numbers are returned (a value with commas gives its components too: perSec=0,0,-390 also sets
# perSec.z). Restores cap 30.
function Invoke-ProbeEntry($probeDef, [int] $cap) {
    if ($NoReplay) { throw 'probe entries have nothing to re-analyse (-NoReplay)' }
    try {
        $r = Invoke-ProbeCmd 30 @('cap', "$cap")
        if ($r.code -ne 0) { throw "cap $cap failed: $($r.text)" }
        Start-Sleep -Seconds 2
        foreach ($c in @(Get-Prop $probeDef 'setup' @())) {
            $r = Invoke-ProbeCmd 60 @($c -split ' ')
            if ($r.code -ne 0) { throw "'$c' failed: $($r.text)" }
        }
        $r = Invoke-ProbeCmd 120 @($probeDef.measure -split ' ')
        if ($r.code -ne 0) { throw "'$($probeDef.measure)' failed: $($r.text)" }
    } finally {
        Invoke-ProbeCmd 30 @('cap', '30') | Out-Null
    }
    $values = @{ text = $r.text }
    foreach ($mt in [regex]::Matches($r.text, '(\w+)=(-?[\d.]+(?:,-?[\d.]+)*)')) {
        $parts = $mt.Groups[2].Value -split ','
        $values[$mt.Groups[1].Value] = [double]::Parse($parts[0], $inv)
        if ($parts.Count -eq 3) {
            foreach ($i in 0..2) { $values["$($mt.Groups[1].Value).$('xyz'[$i])"] = [double]::Parse($parts[$i], $inv) }
        }
    }
    $values
}

function Get-EntryLevel($e) { if ($e.take) { $e.take.Substring(0, 5) } else { $e.probe.level } }

$rows = [Collections.Generic.List[object]]::new()
function Add-Row($entry, $cap, [string] $check, $res) {
    $status = if ($null -eq $res.pass) { 'ERROR' } elseif ($res.pass) { 'PASS' } else { 'FAIL' }
    $rows.Add([pscustomobject]@{ entry = $entry; cap = $cap; check = $check; value = $res.value; limit = $res.limit; result = $status; note = $res.note })
    Write-Host ("  {0,-5} {1,-4} {2,-14} {3,10} {4,-10} {5}" -f $status, $cap, $check, $res.value, $res.limit, $res.note)
}

$started = Get-Date
Write-Host "Regression suite: $($runnable.Count) entries$(if ($NoReplay) { ' (no replay: newest existing runs)' }), probe folder $ProbeDir"
# Fewest swaps and travels: the running game's entries first, then by game and level.
$game = ''
if (-not $NoReplay) {
    $st = Invoke-ProbeCmd 150 @('state')
    if ($st.code -eq 0 -and $st.text -match 'level=LS(\d)') { $game = $Matches[1] }
}
foreach ($e in ($runnable | Sort-Object { if ((Get-EntryLevel $_).Substring(2, 1) -eq $game) { 0 } else { 1 } }, { Get-EntryLevel $_ })) {
    $level = Get-EntryLevel $e
    $caps = if ($Caps) { $Caps } else { @(Get-Prop $e 'caps' $m.defaults.caps) }
    $caps = @(@(30) + @($caps | Where-Object { $_ -ne 30 }))
    $harness = Get-Prop $e 'harness' $m.defaults.harness
    $timeout = [double](Get-Prop $e 'replayTimeout' $m.defaults.replayTimeout)
    Write-Host ''
    Write-Host "== $($e.name): $(if ($e.take) { $e.take } else { "probe in $level" }) ($($e.fix))"
    if ($e.probe) {
        try {
            if (-not $NoReplay) { Enter-Level $level }
            $vals = [ordered]@{}
            foreach ($cap in $caps) {
                $vals["$cap"] = Invoke-ProbeEntry $e.probe $cap
                Write-Host "  cap $cap -> $($vals["$cap"].text)"
            }
            # Harness: the 30 FPS value must be the one the entry was written against, or the probe did not
            # reach the thing (wrong actor, not triggered, far-actor ticks) and nothing below means anything.
            $field = $harness.field
            $v30 = $vals["30"][$field]
            $tol = [double]$harness.tolerance * [double]$harness.expect
            $hres = if ($null -eq $v30) { New-CheckResult $null $harness.expect $null "no $field in the 30 FPS answer" }
                    elseif ([Math]::Abs($v30 - [double]$harness.expect) -le $tol) { New-CheckResult (Format-Num $v30 '0.0') "$($harness.expect)+-$(Format-Num $tol '0.0')" $true "30 FPS $field" }
                    else { New-CheckResult (Format-Num $v30 '0.0') "$($harness.expect)+-$(Format-Num $tol '0.0')" $null "30 FPS $field is not the expected one: probe harness, not the fix" }
            Add-Row $e.name 30 'harness' $hres
            if ($null -eq $hres.pass) { continue }
            foreach ($cap in $caps) {
                if ($cap -eq 30) { continue }
                foreach ($c in $e.checks) {
                    $v = $vals["$cap"][$c.field]; $ref = $vals["30"][$c.field]
                    $fps = $vals["$cap"]['fps']
                    $res = if ($null -eq $v -or -not $ref) { New-CheckResult $null $null $null "no $($c.field) in the answer" }
                           else {
                               $ratio = $v / $ref
                               $ok = $ratio -le [double]$c.maxRatio -and $ratio -ge 1 / [double]$c.maxRatio
                               New-CheckResult (Format-Num $ratio '0.000') "x$($c.maxRatio)" $ok "$($c.field) $(Format-Num $v '0.0') vs $(Format-Num $ref '0.0') at 30 (fps $(Format-Num $fps '0'))"
                           }
                    Add-Row $e.name $cap $c.kind $res
                }
            }
        } catch {
            Add-Row $e.name '-' 'run' (New-CheckResult $null $null $null $_.Exception.Message)
        }
        continue
    }
    try {
        if (-not $NoReplay) { Enter-Level $level }
        $traces = [ordered]@{}
        foreach ($cap in $caps) {
            $traces["$cap"] = Invoke-Replay $e.take $cap $timeout
            Write-Host "  cap $cap -> $(Split-Path -Leaf $traces["$cap"])"
        }
        $recPath = Join-Path $ProbeDir "replay_$($e.take)_ref.csv"
        $ref = Import-SpyroTrace $traces["30"]
        # Harness: the 30 FPS run must repeat the recording, or nothing below means anything.
        $rec = Import-SpyroTrace $recPath
        $until = [double]$harness.until; if ($until -le 0) { $until = Get-TraceEnd $rec }
        $g = Get-MaxGap $rec $ref 0 $until
        $hres = if (-not $g) { New-CheckResult $null $harness.max $null 'no overlap with the recording' }
                elseif ($g.gap -le $harness.max) { New-CheckResult (Format-Num $g.gap '0.0') "<= $($harness.max)" $true "30 FPS run vs recording to $(Format-Num $until '0.0') s" }
                else { New-CheckResult (Format-Num $g.gap '0.0') "<= $($harness.max)" $null "30 FPS run left the recording at $(Format-Num $g.at) s: replay harness, not the fix" }
        Add-Row $e.name 30 'harness' $hres
        if ($null -eq $hres.pass) { continue }

        $ctx = @{ ref = $ref; run = $null; refActors = $null; runActors = $null }
        $needActors = @($e.checks | Where-Object { $_.kind -like 'actor*' }).Count -gt 0
        if ($needActors) {
            $a = $traces["30"] -replace '\.csv$', '_actors.csv'
            if (-not (Test-Path $a)) { throw "no actors file for the 30 FPS run ($a): REPLAY_ACTORS off in the probe config?" }
            $ctx.refActors = Import-ActorTrace $a
        }
        foreach ($cap in $caps) {
            if ($cap -eq 30 -and -not @($e.checks | Where-Object { Get-Prop $_ 'all' $false }).Count) { continue }
            $ctx.run = if ($cap -eq 30) { $ref } else { Import-SpyroTrace $traces["$cap"] }
            if ($needActors) {
                $ctx.runActors = if ($cap -eq 30) { $ctx.refActors } else { Import-ActorTrace ($traces["$cap"] -replace '\.csv$', '_actors.csv') }
            }
            foreach ($c in $e.checks) {
                if ($cap -eq 30 -and -not (Get-Prop $c 'all' $false)) { continue }
                $res = try { Invoke-Check $c $ctx } catch { New-CheckResult $null $null $null "check threw: $($_.Exception.Message)" }
                Add-Row $e.name $cap $c.kind $res
            }
        }
    } catch {
        Add-Row $e.name '-' 'run' (New-CheckResult $null $null $null $_.Exception.Message)
    }
}

$report = [Collections.Generic.List[string]]::new()
$report.Add('')
$report.Add(("Regression suite {0:yyyy-MM-dd HH:mm}, {1:N0} s{2}" -f $started, ((Get-Date) - $started).TotalSeconds, $(if ($NoReplay) { ', no replay' })))
$report.Add(($rows | Format-Table entry, cap, check, value, limit, result, note -AutoSize -Wrap | Out-String -Width 220).TrimEnd())
$byEntry = $rows | Group-Object entry
$failed = @($byEntry | Where-Object { $_.Group.result -contains 'FAIL' } | ForEach-Object { $_.Name })
$errored = @($byEntry | Where-Object { $_.Group.result -notcontains 'FAIL' -and $_.Group.result -contains 'ERROR' } | ForEach-Object { $_.Name })
$passed = @($byEntry | Where-Object { $_.Group.result -notcontains 'FAIL' -and $_.Group.result -notcontains 'ERROR' } | ForEach-Object { $_.Name })
$report.Add('')
$report.Add("PASS  $($passed.Count): $($passed -join ', ')")
$report.Add("FAIL  $($failed.Count): $($failed -join ', ')")
$report.Add("ERROR $($errored.Count): $($errored -join ', ')")
if ($todo.Count) { $report.Add("TODO  $($todo.Count) fixes without a take (tools\Test-Regressions.ps1 -List): $(($todo | ForEach-Object { $_.name }) -join ', ')") }
$report | ForEach-Object { Write-Output $_ }

$outDir = Join-Path $RepoRoot 'build\regressions'
New-Item -ItemType Directory -Force $outDir | Out-Null
$outFile = Join-Path $outDir ("{0:yyyyMMdd_HHmmss}.txt" -f $started)
[IO.File]::WriteAllLines($outFile, [string[]]$report)
Write-Output "report: $outFile"
if ($failed.Count -or $errored.Count -or -not $rows.Count) { exit 1 }
exit 0
