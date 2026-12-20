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

    Results: PASS, FAIL (a measurement out of tolerance: the fix regressed) or ERROR (could not measure:
    a replay failed, the take did not exercise the fix, the harness drifted). Entries with 'needsTake'
    have no take yet and are listed as TODO; they never fail the suite.

    A script entry ('script' instead of 'take', with 'level' and optional 'scriptArgs', an object of named
    parameters) is for what a replay cannot drive, such as the Spyro 3 sub-characters' native input: the suite
    gets into 'level', runs the script with -Caps <caps> and its scriptArgs, and reads each line it writes of the
    form "REGRESSION <cap> <check> <value> <limit> PASS|FAIL|ERROR <note>" as a row.

    A probe entry ('probe': measure, level, args, fresh, before) is a number the probe measures itself
    (regress <measure>, tools\regress.lua), judged with 'probeValue' checks.

    Meant to be queued with the game test coordinator (docs/gametest.md):
        tools\Request-GameTest.ps1 -Script tools\Test-Regressions.ps1 -Timeout 3600
    and works the same against a game you started yourself when no coordinator runs.

.PARAMETER Only
    Entry names to run (comma-separated or several). Default: every runnable entry.

.PARAMETER Caps
    Override every entry's caps. Without 30 the 30 FPS reference is not run: the one the last run with 30
    stored in build\regressions\ref\ is used, so a game test coordinator with game copies can run the 30 FPS
    half on the copies (-Caps 30, shared) and the uncapped half alone (-Caps 320, -Exclusive).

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
# -Only a,b arrives as one string through -Arguments.
$Only = @($Only | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$known = @($m.entries | ForEach-Object { $_.name })
foreach ($n in $Only) { if ($known -notcontains $n) { throw "-Only: no entry '$n' in $Manifest (entries: $($known -join ', '))" } }

$runnable = @($m.entries | Where-Object { ($_.take -or $_.script -or $_.probe) -and -not $_.needsTake -and (-not $Only.Count -or $Only -contains $_.name) })
$todo = @($m.entries | Where-Object { $_.needsTake -and (-not $Only.Count -or $Only -contains $_.name) })

if ($List) {
    Write-Output 'Runnable:'
    $runnable | ForEach-Object { Write-Output ("  {0,-22} {1,-24} {2}" -f $_.name, $(if ($_.take) { $_.take } elseif ($_.probe) { "$($_.probe.measure) (probe)" } else { "$($_.level) script" }), $_.fix) }
    Write-Output 'Needs a take (record by hand):'
    $todo | ForEach-Object { Write-Output ("  {0,-22} {1}" -f $_.name, $_.needsTake) }
    exit 0
}

$probe = Join-Path $PSScriptRoot 'Invoke-Probe.ps1'
function Invoke-ProbeCmd([double] $timeout, [string[]] $words) {
    $out = & $script:probe -Quiet -Timeout $timeout @words 2>&1 | ForEach-Object { "$_" }
    [pscustomobject]@{ code = $LASTEXITCODE; text = ($out -join "`n").Trim() }
}

# Three quiet states in a row: no travel or swap running, in -Level when given. A travel started while a swap's game
# still streamed in crashed the game (exe+0x115F48B).
function Wait-Settled([string] $what, [string] $level) {
    $deadline = (Get-Date).AddSeconds(90); $settled = 0
    while ($settled -lt 3) {
        if ((Get-Date) -gt $deadline) { throw "$what did not settle within 90 s" }
        Start-Sleep -Seconds 4
        $st = Invoke-ProbeCmd 60 @('state')
        $inLevel = -not $level -or $st.text -match "level=$level "
        if ($st.code -eq 0 -and $inLevel -and $st.text -match 'travelling=false swapping=false') { $settled++ } else { $settled = 0 }
    }
}

function Enter-Level([string] $level) {
    $st = Invoke-ProbeCmd 150 @('state')
    if ($st.code -ne 0) { throw "state failed: $($st.text)" }
    $here = if ($st.text -match 'level=(\S+)') { $Matches[1] } else { '' }
    if ($here -eq $level) { return }
    if ($here -notmatch '^LS(\d)' -or $Matches[1] -ne $level.Substring(2, 1)) {
        Write-Host "  swap $($level.Substring(2, 1)) (in $here)"
        $r = Invoke-ProbeCmd 240 @('swap', $level.Substring(2, 1))
        if ($r.code -ne 0) { throw "swap failed: $($r.text)" }
        Wait-Settled "the swap to Spyro $($level.Substring(2, 1))"
    }
    Write-Host "  travel $level"
    $r = Invoke-ProbeCmd 240 @('travel', $level)
    if ($r.code -ne 0) { throw "travel $level failed: $($r.text)" }
    # A travel answers "done" while its sublevels still stream in; a replay started then crashes the game.
    Wait-Settled "$level after the travel" $level
}

function Resolve-ProbeFile([string] $p) { if ([IO.Path]::IsPathRooted($p)) { $p } else { Join-Path $ProbeDir $p } }

# A probe measurement (tools\regress.lua in the probe): value from "value=<number>".
function Invoke-Measure($spec, [int] $cap) {
    if ($NoReplay) { throw 'probe entries need the game (-NoReplay has nothing to re-read)' }
    $r = Invoke-ProbeCmd 30 @('cap', "$cap")
    if ($r.code -ne 0) { throw "cap $cap failed: $($r.text)" }
    Start-Sleep -Seconds 3 # the frame time settles (and the fixes' frame-time averages with it)
    $words = @('regress', $spec.measure) + @(([string](Get-Prop $spec 'args' '')) -split '\s+' | Where-Object { $_ })
    $r = Invoke-ProbeCmd ([double](Get-Prop $spec 'timeout' 120)) $words
    if ($r.code -ne 0) { return New-CheckResult $null $null $null "regress $($spec.measure) at $cap failed: $($r.text)" }
    if ($r.text -notmatch 'value=(-?[\d.]+(?:[eE][-+]?\d+)?)') { return New-CheckResult $null $null $null "no value in: $($r.text)" }
    $value = [double]::Parse($Matches[1], $inv) # before the next -match overwrites $Matches
    $st = Invoke-ProbeCmd 30 @('state')
    $fps = if ($st.text -match 'fps=([\d.]+)') { $Matches[1] } else { '?' }
    @{ value = $value; text = $r.text; fps = $fps }
}

# One probe entry: the measure at every cap, then each check on each value (probeValue in RegressionMeasures.ps1).
function Invoke-ProbeEntry($e, [int[]] $caps) {
    $spec = $e.probe
    $level = $spec.level
    $argText = [string](Get-Prop $spec 'args' '')
    if ($argText -match 'take=(LS\d{3}_\d{8}_\d{6})') { $take = $Matches[1]; Install-RepoTake $take; if (-not $level) { $level = $take.Substring(0, 5) } }
    if ($level) { Enter-Level $level }
    $values = [ordered]@{}
    $store = Join-Path $RefStore "$($e.name)_30.json"
    if ($caps -notcontains 30) {
        if (-not (Test-Path -LiteralPath $store)) { throw "no stored 30 FPS value ($store): run -Caps 30 first" }
        $values['30'] = Get-Content -LiteralPath $store -Raw | ConvertFrom-Json
        Write-Host "  30 FPS value from $(Split-Path -Leaf $store) ($($values['30'].when)): $($values['30'].value)"
    }
    foreach ($cap in $caps) {
        # Set-up the measure needs before each run (egg-reset ...), then a fresh load of the level (travel to
        # `fresh` and back) for fights and quest states a probe reset cannot put back.
        foreach ($c in @(([string](Get-Prop $spec 'before' '')) -split ';' | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
            $r = Invoke-ProbeCmd 60 @($c -split '\s+')
            Write-Host "  $c -> $($r.text -replace "`n", ' | ')"
            if ($r.code -ne 0) { Add-Row $e.name $cap 'before' (New-CheckResult $null $null $null "$c failed: $($r.text)"); return }
        }
        $fresh = Get-Prop $spec 'fresh' $null
        if ($fresh) { Enter-Level $fresh; Enter-Level $level }
        $v = Invoke-Measure $spec $cap
        if ($v -is [hashtable] -and $v.ContainsKey('fps')) {
            $values["$cap"] = $v
            Write-Host "  cap $cap (fps $($v.fps)): $($v.text)"
            if ($cap -eq 30) {
                $v.when = (Get-Date).ToString('s')
                [IO.File]::WriteAllText($store, ($v | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
            }
        } else { Add-Row $e.name $cap 'measure' $v; return }
    }
    if ($caps.Count -eq 1 -and $caps[0] -eq 30) { Add-Row $e.name 30 'reference' (New-CheckResult $values['30'].value $null $true 'stored in build\regressions\ref for -Caps 320') }
    foreach ($cap in $caps) {
        foreach ($c in $e.checks) {
            if ($cap -eq 30 -and -not (Get-Prop $c 'all' $false)) { continue }
            $res = Test-ProbeValue $c $values["$cap"].value $values['30'].value
            $res.note = "fps $($values["$cap"].fps); $($res.note)"
            Add-Row $e.name $cap $c.kind $res
        }
    }
}

# Keeps a 30 FPS run for a later run without 30, only when it repeated the recording.
function Save-Reference($harness, [string] $trace, [string] $stored) {
    if (-not $harness.pass) { return }
    Copy-Item -LiteralPath $trace $stored -Force
    $act = $trace -replace '\.csv$', '_actors.csv'
    if (Test-Path -LiteralPath $act) { Copy-Item -LiteralPath $act ($stored -replace '\.csv$', '_actors.csv') -Force }
}

# The probe's full mode costs ~40 FPS, so a high cap runs in its replay mode, tracing other characters only for a check on them.
function Get-ReplayMode([int] $cap, [bool] $needActors) {
    if ($cap -le 60) { return 'mode', 'full', 'actors=on' }
    'mode', 'replay', $(if ($needActors) { 'actors=on' } else { 'actors=off' })
}
function Set-ProbeMode([string[]] $words) {
    if ($NoReplay) { return }
    $r = Invoke-ProbeCmd 20 $words
    if ($r.code -ne 0) { throw "$($words -join ' ') failed: $($r.text)" }
}

function Invoke-Replay([string] $take, [int] $cap, [double] $timeout) {
    if ($NoReplay) {
        $files = @(Get-ChildItem $ProbeDir -Filter "replay_${take}_run${cap}_*.csv" | Where-Object { $_.Name -notlike '*_actors.csv' })
        if (-not $files.Count -and $cap -gt 30) { $files = @(Get-ChildItem $ProbeDir -Filter "replay_${take}_run0_*.csv" | Where-Object { $_.Name -notlike '*_actors.csv' }) }
        if (-not $files.Count) { throw "no existing run of $take at $cap (-NoReplay)" }
        return ($files | Sort-Object LastWriteTime | Select-Object -Last 1).FullName
    }
    # Played to the end: each entry judges its own drift.
    $r = Invoke-ProbeCmd $timeout @('replay', "take=$take", "cap=$cap", 'diverge=go')
    if ($r.code -ne 0) { throw "replay at $cap failed: $($r.text)" }
    if ($r.text -notmatch 'trace=(.+)$') { throw "replay at $cap answered without a trace: $($r.text)" }
    Resolve-ProbeFile $Matches[1].Trim()
}

# The 30 FPS reference of each entry, kept for a later run without 30.
$RefStore = Join-Path $RepoRoot 'build\regressions\ref'
New-Item -ItemType Directory -Force $RefStore | Out-Null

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
function Get-EntryLevel($e) {
    if ($e.take) { return $e.take.Substring(0, 5) }
    if (-not $e.probe) { return [string]$e.level }
    if ($e.probe.level) { return $e.probe.level }
    if ([string](Get-Prop $e.probe 'args' '') -match 'take=(LS\d{3})') { $Matches[1] } else { 'LS999' }
}
foreach ($e in ($runnable | Sort-Object { if ((Get-EntryLevel $_).Substring(2, 1) -eq $game) { 0 } else { 1 } }, { Get-EntryLevel $_ })) {
    $level = Get-EntryLevel $e
    $caps = if ($Caps) { @($Caps | Sort-Object) } else { @(Get-Prop $e 'caps' $m.defaults.caps) }
    # A script entry compares within its own run, so it always needs 30.
    if (-not $Caps -or $e.script) { $caps = @(@(30) + @($caps | Where-Object { $_ -ne 30 })) }
    $harness = Get-Prop $e 'harness' $m.defaults.harness
    $timeout = [double](Get-Prop $e 'replayTimeout' $m.defaults.replayTimeout)
    if ($e.script) {
        Write-Host ''
        Write-Host "== $($e.name): $($e.script) in $level ($($e.fix))"
        if ($NoReplay) { Write-Host '  skipped: a script entry needs the game'; continue }
        try {
            Enter-Level $level
            $sa = @{ Caps = ($caps -join ',') }
            $given = Get-Prop $e 'scriptArgs' $null
            if ($given) { foreach ($p in $given.PSObject.Properties) { $sa[$p.Name] = $p.Value } }
            $seen = 0
            & (Join-Path $RepoRoot $e.script) @sa | ForEach-Object {
                if ("$_" -match '^REGRESSION (\S+) (\S+) (\S+) (\S+) (PASS|FAIL|ERROR) ?(.*)$') {
                    $seen++
                    $pass = switch ($Matches[5]) { 'PASS' { $true } 'FAIL' { $false } default { $null } }
                    Add-Row $e.name $Matches[1] $Matches[2] (New-CheckResult $Matches[3] $Matches[4] $pass $Matches[6])
                }
            }
            if (-not $seen) { Add-Row $e.name '-' 'script' (New-CheckResult $null $null $null 'the script wrote no REGRESSION line') }
        } catch {
            Add-Row $e.name '-' 'script' (New-CheckResult $null $null $null $_.Exception.Message)
        }
        continue
    }
    if ($e.probe) {
        Write-Host ''
        Write-Host "== $($e.name): regress $($e.probe.measure) ($($e.fix))"
        try { Invoke-ProbeEntry $e $caps } catch { Add-Row $e.name '-' 'run' (New-CheckResult $null $null $null $_.Exception.Message) }
        continue
    }
    Write-Host ''
    Write-Host "== $($e.name): $($e.take) ($($e.fix))"
    try {
        if (-not $NoReplay) { Install-RepoTake $e.take; Enter-Level $level }
        $needActors = @($e.checks | Where-Object { $_.kind -like 'actor*' }).Count -gt 0
        $recPath = Join-Path $ProbeDir "replay_$($e.take)_ref.csv"
        $stored = Join-Path $RefStore "$($e.take)_30.csv"
        # A hand-written take has no recording: its first 30 FPS run becomes it.
        if (-not $NoReplay -and $caps -contains 30 -and -not (Test-Path -LiteralPath $recPath)) {
            $first = Invoke-Replay $e.take 30 $timeout
            Copy-Item -LiteralPath $first $recPath
            Copy-Item -LiteralPath $first (Join-Path $PSScriptRoot "takes\replay_$($e.take)_ref.csv")
            $firstActors = $first -replace '\.csv$', '_actors.csv'
            if (Test-Path -LiteralPath $firstActors) { Copy-Item -LiteralPath $firstActors ($recPath -replace '\.csv$', '_actors.csv'); Copy-Item -LiteralPath $firstActors (Join-Path $PSScriptRoot "takes\replay_$($e.take)_ref_actors.csv") }
            Write-Host "  no recording: the first 30 FPS run ($(Split-Path -Leaf $first)) is kept as it"
        }
        # One 30 FPS replay first, thrown away: the first one after a restart can play differently.
        if (-not $NoReplay -and (Get-Prop $e 'warmup' $false)) {
            [void](Invoke-Replay $e.take 30 $timeout)
            Write-Host "  warm-up replay at 30 done"
        }
        # Replay the pair again when the take did not exercise the fix (an ERROR and no FAIL). A FAIL is never retried.
        $retries = if ($NoReplay) { 0 } else { [int](Get-Prop $e 'retries' $m.defaults.retries) }
        for ($attempt = 0; $attempt -le $retries; $attempt++) {
            $mark = $rows.Count
            $traces = [ordered]@{}
            foreach ($cap in $caps) {
                Set-ProbeMode (Get-ReplayMode $cap $needActors)
                $traces["$cap"] = Invoke-Replay $e.take $cap $timeout
                Write-Host "  cap $cap -> $(Split-Path -Leaf $traces["$cap"])"
            }
            if ($caps -notcontains 30) {
                if (-not (Test-Path -LiteralPath $stored)) { throw "no stored 30 FPS run ($stored): run -Caps 30 first" }
                $traces["30"] = $stored
                Write-Host "  30 FPS reference: $(Split-Path -Leaf $stored) ($((Get-Item -LiteralPath $stored).LastWriteTime.ToString('s')))"
            }
            $ref = Import-SpyroTrace $traces["30"]
            $hres = @{ pass = $true }
            if ($caps -contains 30) {
                # Harness: the 30 FPS run must repeat the recording, or nothing below means anything.
                $rec = Import-SpyroTrace $recPath
                $until = [double]$harness.until; if ($until -le 0) { $until = Get-TraceEnd $rec }
                $g = Get-MaxGap $rec $ref 0 $until
                $hres = if (-not $g) { New-CheckResult $null $harness.max $null 'no overlap with the recording' }
                        elseif ($g.gap -le $harness.max) { New-CheckResult (Format-Num $g.gap '0.0') "<= $($harness.max)" $true "30 FPS run vs recording to $(Format-Num $until '0.0') s" }
                        else { New-CheckResult (Format-Num $g.gap '0.0') "<= $($harness.max)" $null "30 FPS run left the recording at $(Format-Num $g.at) s: replay harness, not the fix" }
                Add-Row $e.name 30 'harness' $hres
                if (-not $NoReplay) { Save-Reference $hres $traces["30"] $stored }
            }
            if ($null -ne $hres.pass) {
                $ctx = @{ ref = $ref; run = $null; refActors = $null; runActors = $null }
                if ($needActors) {
                    $a = $traces["30"] -replace '\.csv$', '_actors.csv'
                    if (-not (Test-Path $a)) { throw "no actors file for the 30 FPS run ($a): REPLAY_ACTORS off in the probe config?" }
                    $ctx.refActors = Import-ActorTrace $a
                }
                foreach ($cap in $caps) {
                    if ($cap -eq 30 -and -not @($e.checks | Where-Object { Get-Prop $_ 'all' $false }).Count) {
                        if ($caps.Count -eq 1) { Add-Row $e.name 30 'reference' (New-CheckResult 'stored' $null $true 'kept in build\regressions\ref for a run without 30') }
                        continue
                    }
                    $ctx.run = if ($cap -eq 30) { $ref } else { Import-SpyroTrace $traces["$cap"] }
                    if ($needActors) {
                        $ctx.runActors = if ($cap -eq 30) { $ctx.refActors } else { Import-ActorTrace ($traces["$cap"] -replace '\.csv$', '_actors.csv') }
                    }
                    foreach ($c in $e.checks) {
                        if ($cap -eq 30 -and -not (Get-Prop $c 'all' $false)) { continue }
                        $res = try { Invoke-Check $c $ctx } catch { New-CheckResult $null $null $null "check threw: $($_.Exception.Message)" }
                        $res.note = "fps $(Format-Num (Get-TraceFps $ctx.run) '0'); $($res.note)"
                        Add-Row $e.name $cap $c.kind $res
                    }
                }
            }
            $mine = @($rows | Select-Object -Skip $mark)
            if ($attempt -lt $retries -and $mine.result -contains 'ERROR' -and $mine.result -notcontains 'FAIL') {
                Write-Host "  not exercised: replaying the pair again ($($attempt + 1) of $retries)"
                $rows.RemoveRange($mark, $rows.Count - $mark)
                continue
            }
            break
        }
    } catch {
        Add-Row $e.name '-' 'run' (New-CheckResult $null $null $null $_.Exception.Message)
    } finally {
        try { Set-ProbeMode 'mode', 'full', 'actors=on' } catch { Write-Host "  $($_.Exception.Message)" }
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
