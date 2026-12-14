<#
.SYNOPSIS
    Game-test script (queue it -Exclusive -Main): what a runtime cut saves, measured in one launch by switching it
    on and off in interleaved windows while Spyro stands still.

.DESCRIPTION
    In the level given (travel and settle when not already there; game state 3 required), probe `mode off`, cap 0,
    r.VSync 0. For each cut in -Cuts, -Pairs pairs of windows in alternating order (off,on then on,off, ...), each
    -WindowSec s after a 0.7 s settle: FPS from the probe's frame counter and the game thread's CPU ms a frame.
    Prints per cut the mean of each and the paired difference with its standard error.
    A cut is either a name from the probe's tools/cuttest.lua (skel, particles, ak: upper bounds on cosmetic-only
    changes) or a console variable as name=value (the value it had is read first and put back).
#>
param([string] $Level, [string[]] $Cuts = @('skel', 'particles', 'ak'), [int] $Pairs = 8, [double] $WindowSec = 2.5,
      [int] $Budget = 390, [int] $TravelTimeout = 90, [int] $SettleTimeout = 60)
$ErrorActionPreference = 'Stop'
$scriptStart = Get-Date
. "$PSScriptRoot\..\..\Config.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
function Say([string] $s) { Write-Output ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $s) }
function Probe([string] $command, [int] $timeout = 20) {
    $text = (@(& $probe -Command $command -Timeout $timeout -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim()
    [pscustomobject]@{ Ok = ($LASTEXITCODE -eq 0); Text = ($text -replace '^ok:\s*', '') }
}
$qpcFreq = [Diagnostics.Stopwatch]::Frequency
function Get-QpcMs { [Diagnostics.Stopwatch]::GetTimestamp() * 1000.0 / $qpcFreq }
function Get-Frame { $p = Probe 'ping' 5; if ($p.Text -match 'frame=(\d+)') { [int64]$Matches[1] } else { $null } }
function Get-Level { ((Probe 'state').Text | Select-String -Pattern 'level=(LS\d+)' | ForEach-Object { $_.Matches[0].Groups[1].Value }) | Select-Object -First 1 }
function Get-GameState { ((Probe "eval require('lib.gamestate').current(pawn)").Text).Trim() }
function Get-CvarInt([string] $name) { (Probe "eval local ok, v = pcall(function() return UEHelpers.GetKismetSystemLibrary():GetConsoleVariableIntValue(pc, '$name') end) return ok and v or '?'").Text }

$game = @(Get-GameProcesses -Names 'Spyro-Win64-Shipping')[0]
if (-not $game) { Say 'game not running'; exit 1 }
$mainThread = ($game.Threads | Sort-Object { try { $_.StartTime } catch { [datetime]::MaxValue } } | Select-Object -First 1).Id
function Get-GameMs { $game.Refresh(); foreach ($x in $game.Threads) { if ($x.Id -eq $mainThread) { return $x.TotalProcessorTime.TotalMilliseconds } }; 0 }
function Measure-Window {
    Start-Sleep -Milliseconds 700
    $c0 = Get-GameMs; $f0 = Get-Frame; $q0 = Get-QpcMs
    Start-Sleep -Milliseconds ([int]($WindowSec * 1000))
    $f1 = Get-Frame; $q1 = Get-QpcMs; $c1 = Get-GameMs
    [pscustomobject]@{ Fps = 1000 * ($f1 - $f0) / ($q1 - $q0); GameMs = ($c1 - $c0) / [math]::Max(1, $f1 - $f0) }
}
function Stat([double[]] $d) { $m = ($d | Measure-Object -Average).Average; $sd = [math]::Sqrt((($d | ForEach-Object { ($_ - $m) * ($_ - $m) }) | Measure-Object -Sum).Sum / [math]::Max(1, $d.Count - 1)); @($m, ($sd / [math]::Sqrt($d.Count))) }

$Cuts = @($Cuts | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
$failed = $null; $bad = 0; $state = @{ last = $null }
try {
    if ($Level -and $Level -ne (Get-Level)) {
        $null = Probe 'mode full'
        $tr = Probe "travel $Level" $TravelTimeout; if (-not $tr.Ok) { throw "travel failed: $($tr.Text)" }
        $st = Probe "settle level=$Level quiet=1.5 timeout=$SettleTimeout" ($SettleTimeout + 10); if (-not $st.Ok) { throw "not settled: $($st.Text)" }
    }
    $gs = Get-GameState; if ($gs -ne '3') { throw "game state $gs (3 is in play)" }
    $null = Probe 'mode off'; $null = Probe 'cap 0'; $null = Probe 'console r.VSync 0'
    Say ("level {0}, game thread {1}, {2} pairs of {3} s windows per cut" -f (Get-Level), $mainThread, $Pairs, $WindowSec)
    $perCut = $Pairs * 2 * ($WindowSec + 1.4) + 5
    foreach ($cut in $Cuts) {
        if (((Get-Date) - $scriptStart).TotalSeconds + $perCut -gt $Budget) { Say "budget $Budget s: not measured $cut"; break }
        if ($cut -match '^([\w.]+)=(.+)$') {
            $cv = $Matches[1]; $onVal = $Matches[2]; $offVal = Get-CvarInt $cv
            $on = { $null = Probe "console $cv $onVal" }.GetNewClosure(); $off = { $null = Probe "console $cv $offVal" }.GetNewClosure()
            $what = "$cv $offVal -> $onVal"
        } else {
            $on = { $r = Probe "eval return require('tools.cuttest').apply('$cut')"; $state.last = $r.Text }.GetNewClosure()
            $off = { $null = Probe "eval return require('tools.cuttest').revert('$cut')" }.GetNewClosure()
            $what = $cut
        }
        $offW = @(); $onW = @(); $applied = @()
        for ($p = 0; $p -lt $Pairs; $p++) {
            $order = if ($p % 2) { 'on', 'off' } else { 'off', 'on' }
            foreach ($o in $order) {
                if ($o -eq 'on') { & $on; $applied += $state.last; $onW += Measure-Window; & $off } else { $offW += Measure-Window }
            }
        }
        $fpsD = Stat @(for ($i = 0; $i -lt $Pairs; $i++) { $onW[$i].Fps - $offW[$i].Fps })
        $msD = Stat @(for ($i = 0; $i -lt $Pairs; $i++) { $onW[$i].GameMs - $offW[$i].GameMs })
        $fpsOff = ($offW.Fps | Measure-Object -Average).Average; $fpsOn = ($onW.Fps | Measure-Object -Average).Average
        $msOff = ($offW.GameMs | Measure-Object -Average).Average; $msOn = ($onW.GameMs | Measure-Object -Average).Average
        Say ("{0}: FPS {1:N1} -> {2:N1} ({3:+0.0;-0.0} +/- {4:N1}); game thread {5:N3} -> {6:N3} ms ({7:+0.000;-0.000} +/- {8:N3}){9}" -f $what, $fpsOff, $fpsOn, $fpsD[0], $fpsD[1], $msOff, $msOn, $msD[0], $msD[1], $(if ($applied) { "; " + ($applied | Select-Object -First 1) } else { '' }))
    }
    $gs = Get-GameState; if ($gs -ne '3') { Say "INVALID: game state $gs at the end"; $bad++ }
} catch { $failed = "$_"; Say "FAILED: $_" } finally {
    $null = Probe 'cap 30'; $null = Probe 'mode full'
}
if ($failed -or $bad) { exit 1 }
