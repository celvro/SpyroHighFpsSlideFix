<#
.SYNOPSIS
    Where each game test's time went: close and Steam settle, game start, UE4SS, menus, level load, settle
    wait, the script. Read from build\gametest\done\<id>\ (result.json and the launch's ue4ss.log).

.DESCRIPTION
    One row per finished test, seconds per phase:

      close    test picked up -> UE4SS's "Console created" (closing the game, the Steam settle, the deploy,
               starting the exe; UE4SS is injected as the process starts)
      ue4ss    -> "Event loop start" (the engine starting up, UE4SS scanning and starting the Lua mods)
      menu     -> the probe's resume pressing Continue on the title ("frontend: pressed Continue")
      load     -> "resume: back in"/"arrived" (picking the game, the level loading, any travel the resume did)
      settle   -> the test script starting (result.json's scriptStarted; tests from before 2026-12-13 have
               none, so it is taken as the third of three probe `state` answers 3.5-5.5 s apart, the
               coordinator's old settle check, and marked ~)
      script   -> the test's end
      before   everything before the script (close + ue4ss + menu + load + settle)

    A phase whose line is missing (a crash, a test that never got there) shows "-". Lines from the probe
    added 2026-12-13 (resume.lua's "skipped" lines) are counted in the phase they fall in.

.PARAMETER Id
    Only these tests (wildcards allowed). Default: every finished test.

.PARAMETER Last
    Only the newest N tests.

.EXAMPLE
    .\tools\Measure-GameTestTimes.ps1 -Last 10
#>
param(
    [string[]] $Id = @('*'),
    [int] $Last = 0,
    [switch] $PassThru
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"
. "$PSScriptRoot\GameTest.ps1"

$doneRoot = Get-GameTestPath 'done'
$dirs = @(Get-ChildItem $doneRoot -Directory | Where-Object { $n = $_.Name; @($Id | Where-Object { $n -like $_ }).Count } | Sort-Object Name)
if ($Last -gt 0) { $dirs = @($dirs | Select-Object -Last $Last) }

$stampRx = '^\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+)\] (.*)$'
function Get-Stamp([string] $s) { [datetime]::ParseExact($s.Substring(0, 23), 'yyyy-MM-dd HH:mm:ss.fff', [Globalization.CultureInfo]::InvariantCulture) }

$rows = foreach ($d in $dirs) {
    $resultFile = Join-Path $d.FullName 'result.json'
    if (-not (Test-Path $resultFile)) { continue }
    $res = Get-Content $resultFile -Raw | ConvertFrom-Json
    $started = [datetime] $res.started
    $ended = $started.AddSeconds([double] $res.seconds)
    $marks = @{}
    $states = [Collections.Generic.List[datetime]]::new()
    $logFile = Join-Path $d.FullName 'ue4ss.log'
    if (Test-Path $logFile) {
        foreach ($line in [IO.File]::ReadLines($logFile)) {
            if ($line -notmatch $stampRx) { continue }
            $text = $Matches[2]
            # A test that failed before its restart has the previous launch's log: nothing in it counts.
            if ((Get-Stamp $line.Substring(1)) -lt $started) { continue }
            $key = $null
            if ($text -like 'Console created*') { $key = 'launch' }
            elseif ($text -like 'Event loop start*') { $key = 'loop' }
            elseif ($text -match 'resume: armed') { $key = 'armed' }
            elseif ($text -match 'frontend: pressed Continue') { $key = 'continue' }
            elseif ($text -match 'resume: (back in|arrived|travel ended|can''t travel)') { $key = 'back' }
            elseif ($text -match 'cmd \S+ ok: level=LS\d+ .*travelling=false swapping=false') { $states.Add((Get-Stamp $line.Substring(1))); continue }
            if ($key -and -not $marks.ContainsKey($key)) { $marks[$key] = Get-Stamp $line.Substring(1) }
        }
    }
    $script = $null; $estimated = $false
    if ($res.PSObject.Properties['scriptStarted'] -and $res.scriptStarted) {
        $script = [datetime] $res.scriptStarted
    } elseif ($marks.back) {
        # The old settle check: three state answers in a row, about 4 s apart, after the level was back.
        $run = 0; $prev = $null
        foreach ($t in $states) {
            if ($t -lt $marks.back) { continue }
            if ($prev -and ($t - $prev).TotalSeconds -ge 3.5 -and ($t - $prev).TotalSeconds -le 5.5) { $run++ } else { $run = 1 }
            $prev = $t
            if ($run -ge 3) { $script = $t; $estimated = $true; break }
        }
    }
    function Span($a, $b) { if ($a -and $b) { [Math]::Round(($b - $a).TotalSeconds, 1) } else { $null } }
    [pscustomobject] [ordered] @{
        id       = $d.Name
        status   = $res.status
        close    = Span $started $marks.launch
        ue4ss    = Span $marks.launch $marks.loop
        menu     = Span $marks.loop $marks.continue
        load     = Span $marks.continue $marks.back
        settle   = if ($script) { "$(Span $marks.back $script)$(if ($estimated) { '~' })" } else { $null }
        script   = Span $script $ended
        before   = Span $started $script
        total    = [Math]::Round([double] $res.seconds, 1)
    }
}

if ($PassThru) { return $rows }
$rows | Format-Table -AutoSize | Out-String -Width 250
$num = @($rows | Where-Object { $null -ne $_.before })
if ($num.Count) {
    function Median($xs) { $s = @($xs | Where-Object { $null -ne $_ } | ForEach-Object { [double] ($_ -replace '~', '') } | Sort-Object); if ($s.Count) { $s[[int][Math]::Floor($s.Count / 2)] } else { '-' } }
    "median over $($num.Count) tests: close $(Median $num.close)  ue4ss $(Median $num.ue4ss)  menu $(Median $num.menu)  load $(Median $num.load)  settle $(Median $num.settle)  before-script $(Median $num.before)"
}
