<#
.SYNOPSIS
    Game-test script (queue -Exclusive -Main -Level <level>): what a level's frame costs, by graphics feature,
    standing still. The player's settings alternate with each scalability group lowered, -Rounds times.

.DESCRIPTION
    level_fps.ps1 ranks the levels; this says where a slow one's time goes. Standing at the level's start (the
    coordinator settles it), probe `mode off`, `cap 0` and r.VSync 0, it measures a window of -Seconds for each
    step in turn, with a baseline window (the player's own settings) before every step:
        base, view, base, shadow, base, effects, ... , base   (and again, -Rounds times)
    so each step is judged against the baselines either side of it, which cancels most of the ±5% drift between
    windows. A step is "name=cvar value[+cvar value...]" (console commands, live only); after its window every cvar
    it touched is set back to the value read before the run (KismetSystemLibrary GetConsoleVariableFloatValue).

    Per window: the game's own FPS (the probe's frame counter), and CPU ms per frame of the game thread (the
    process's first thread), the render thread (the busiest other thread started in the exe, picked in the first
    baseline) and the NVIDIA driver's busiest thread (started in nvwgf2umx.dll), from the threads' CPU times.
    Also what every other process used over the run (a decode or a copy beside it shows here).

    The default steps lower one scalability group at a time to 0 (the game's own ini sections for each level):
    view distance, shadows, effects (particles), foliage, post-processing. Nothing is saved: the coordinator's
    GameUserSettings.ini check covers that, and the next test restarts the game anyway.

    Shadows are off in every game since 2026-12-14 (sg.ShadowQuality 0 in the ini and, from the coordinator, at
    runtime: SPYRO_GAMETEST_SHADOWS=off), so the default shadow step measures nothing: step shadows up instead
    ('sq3=sg.ShadowQuality 3,sq1=sg.ShadowQuality 1'). The start values are checked against GameUserSettings.ini,
    except sg.ShadowQuality under the coordinator's shadows off, which must read 0.

    -Levels LS###,LS### measures several levels of the game the coordinator loaded, in one launch: each is reached
    by travel and the probe's `settle`, and measured only if the game state reads 3 (in play; lib/gamestate.lua) before
    its first window and after its last. A level that would not finish inside -Budget s is not started.
    Example (ShadowQuality at each level, player's 3 against 2, 1, 0):
        -Levels LS224,LS204 -Steps 'sq2=sg.ShadowQuality 2,sq1=sg.ShadowQuality 1,sq0=sg.ShadowQuality 0'
#>
param([string] $Steps = 'view=sg.ViewDistanceQuality 0,shadow=sg.ShadowQuality 0,effects=sg.EffectsQuality 0,foliage=sg.FoliageQuality 0,post=sg.PostProcessQuality 0',
      [string[]] $Levels, [int] $Rounds = 3, [double] $Seconds = 4, [double] $Settle = 1.5, [switch] $NoTopmost, [int] $Budget = 380,
      [int] $TravelTimeout = 90, [int] $SettleTimeout = 60)
$ErrorActionPreference = 'Stop'
$scriptStart = Get-Date
. "$PSScriptRoot\..\..\Config.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$stamp = Get-Date -Format yyyyMMdd_HHmmss
$outDir = Join-Path $RepoRoot "build\levelcost\$stamp"
New-Item -ItemType Directory -Force $outDir | Out-Null
$summary = [Collections.Generic.List[string]]::new()
function Out-Line([string] $s) { $summary.Add($s); Write-Output $s }
function Probe([string] $command, [int] $timeout = 20) {
    $text = (@(& $probe -Command $command -Timeout $timeout -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim()
    [pscustomobject]@{ Ok = ($LASTEXITCODE -eq 0); Text = $text }
}
$qpcFreq = [Diagnostics.Stopwatch]::Frequency
function Get-QpcMs { [Diagnostics.Stopwatch]::GetTimestamp() * 1000.0 / $qpcFreq }
function Get-Frame { $p = Probe 'ping' 5; if ($p.Text -match 'frame=(\d+)') { [int64]$Matches[1] } else { $null } }
function Get-CvarValue([string] $name) {
    # KismetSystemLibrary's getters only find a cvar of their own type (GetConsoleVariableFloatValue returns 0 for an
    # int cvar such as sg.ShadowQuality, with no error), so ask both and take the one that found it.
    $r = Probe "eval local k = require('UEHelpers').GetKismetSystemLibrary(); local oi, i = pcall(function() return k:GetConsoleVariableIntValue(pc, '$name') end) local of, f = pcall(function() return k:GetConsoleVariableFloatValue(pc, '$name') end) return tostring(oi and i or '?') .. ' ' .. tostring(of and f or '?')"
    $iv, $fv = @(($r.Text -replace '^ok:\s*', '') -split '\s+')
    $num = { param($s) if ($s -match '^-?[\d.]+(e-?\d+)?$') { [double]$s } else { $null } }
    $i = & $num $iv; $fl = & $num $fv
    if ($null -ne $i -and $i -ne 0) { '{0:G}' -f $i } elseif ($null -ne $fl -and $fl -ne 0) { '{0:G}' -f $fl } elseif ($null -ne $i -or $null -ne $fl) { '0' } else { $null }
}
function Set-Cvar([string] $name, [string] $value) {
    $null = Probe "console $name $value"
    $now = Get-CvarValue $name
    if ($null -eq $now -or [double]$now -ne [double]$value) { throw "set $name $value, but it reads $now" }
}
Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class ThreadStart {
    [DllImport("ntdll.dll")] static extern int NtQueryInformationThread(IntPtr h, int cls, out IntPtr info, int len, IntPtr ret);
    [DllImport("kernel32.dll")] static extern IntPtr OpenThread(int access, bool inherit, int id);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    // ThreadQuerySetWin32StartAddress (9): where the thread began, which names the module that made it.
    public static long Address(int tid) {
        IntPtr h = OpenThread(0x0040, false, tid);
        if (h == IntPtr.Zero) return 0;
        try { IntPtr a; return NtQueryInformationThread(h, 9, out a, IntPtr.Size, IntPtr.Zero) == 0 ? a.ToInt64() : 0; }
        finally { CloseHandle(h); }
    }
}
"@
Add-Type -Path (Join-Path $RepoRoot 'tools\GameWindow.cs') -ReferencedAssemblies System.Windows.Forms, System.Drawing
[GameWindow]::SetProcessDPIAware() | Out-Null

$game = @(Get-GameProcesses -Names 'Spyro-Win64-Shipping')[0]
if (-not $game) { Write-Output 'game not running'; exit 1 }
$hwnd = [GameWindow]::Find($game.Id)
$mainThread = ($game.Threads | Sort-Object { try { $_.StartTime } catch { [datetime]::MaxValue } } | Select-Object -First 1).Id
$modules = @($game.Modules | ForEach-Object { [pscustomobject]@{ Name = $_.ModuleName; Base = $_.BaseAddress.ToInt64(); End = $_.BaseAddress.ToInt64() + $_.ModuleMemorySize } })
function Get-ThreadModule([int] $tid) {
    $a = [ThreadStart]::Address($tid)
    $m = $modules | Where-Object { $a -ge $_.Base -and $a -lt $_.End } | Select-Object -First 1
    if ($m) { $m.Name } else { '?' }
}
function Get-ThreadTimes {
    $game.Refresh(); $h = @{}
    foreach ($t in $game.Threads) { try { $h[$t.Id] = $t.TotalProcessorTime.TotalMilliseconds } catch { } }
    $h
}
function Get-CpuTimes { $h = @{}; foreach ($p in Get-Process) { if ($p.CPU) { $h[$p.Id] = @{ n = $p.ProcessName; c = $p.CPU } } }; $h }
function Format-Others($before, [double] $secs) {
    $now = Get-CpuTimes; $cores = [Environment]::ProcessorCount
    $use = foreach ($id in $now.Keys) { if ($id -eq $game.Id -or -not $before.ContainsKey($id)) { continue }; [pscustomobject]@{ n = $now[$id].n; pct = 100 * ($now[$id].c - $before[$id].c) / $secs / $cores } }
    '{0:N1}% (top: {1})' -f ($use | Measure-Object pct -Sum).Sum, (($use | Sort-Object pct -Descending | Select-Object -First 5 | ForEach-Object { '{0} {1:N1}' -f $_.n, $_.pct }) -join ', ')
}

# Steps, and the cvars they touch with the values to put back.
$stepList = [ordered]@{}
foreach ($s in @($Steps -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
    $n, $acts = $s -split '=', 2
    $stepList[$n] = @($acts -split '\+' | ForEach-Object { $c, $v = $_.Trim() -split '\s+', 2; [pscustomobject]@{ Name = $c; Value = $v } })
}
function Get-Level { ((Probe 'state').Text | Select-String -Pattern 'level=(LS\d+)' | ForEach-Object { $_.Matches[0].Groups[1].Value }) | Select-Object -First 1 }
function Get-GameState {
    # lib/gamestate.lua: 3 in play, 5 a cutscene or intro movie, nil when it can't be read (a lookup is retried at most once a second).
    for ($i = 0; $i -lt 3; $i++) { $v = ((Probe "eval require('lib.gamestate').current(pawn)").Text -replace '^ok:\s*', '').Trim(); if ($v -match '^\d+$') { return $v }; Start-Sleep -Milliseconds 1100 }
    "unreadable ($v)"
}
$startLevel = Get-Level
$levelList = @(if ($Levels) { $Levels | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToUpper() } | Where-Object { $_ } } else { $startLevel })
Out-Line ("levels {0} (loaded: {1}); game {2}, started {3:HH:mm:ss}; {4} round(s) of {5} step(s), {6} s windows" -f ($levelList -join ','), $startLevel, $game.Id, $game.StartTime, $Rounds, $stepList.Count, $Seconds)
$orig = @{}
foreach ($c in ($stepList.Values | ForEach-Object { $_ } | ForEach-Object Name | Sort-Object -Unique)) {
    $orig[$c] = Get-CvarValue $c
    if ($null -eq $orig[$c]) { Out-Line "cannot read $c; not measured"; exit 1 }
}
$shadowsOff = $env:SPYRO_GAMETEST_SHADOWS -eq 'off'
Out-Line ("values at the start: {0}{1}" -f (($orig.Keys | Sort-Object | ForEach-Object { "$_ $($orig[$_])" }) -join ', '), $(if ($shadowsOff) { ' (coordinator: shadows off, sg.ShadowQuality 0)' } else { " (the player's)" }))
if ($shadowsOff -and $orig.ContainsKey('sg.ShadowQuality') -and [double]$orig['sg.ShadowQuality'] -ne 0) {
    Out-Line "FAILED: the coordinator set shadows off but sg.ShadowQuality reads $($orig['sg.ShadowQuality']); not measured"; exit 1
}
# The scalability groups the game read at launch, from this game's GameUserSettings.ini: a read that disagrees
# means the getter is wrong, and putting its value back would change the player's graphics for the rest of the run.
$userIni = Join-Path $SavedDir 'Config\WindowsNoEditor\GameUserSettings.ini'
if (Test-Path $userIni) {
    foreach ($line in [IO.File]::ReadAllLines($userIni)) {
        if ($line -match '^(sg\.\w+)=([\d.]+)$' -and $orig.ContainsKey($Matches[1]) -and -not ($shadowsOff -and $Matches[1] -eq 'sg.ShadowQuality') -and [double]$orig[$Matches[1]] -ne [double]$Matches[2]) {
            Out-Line "FAILED: $($Matches[1]) reads $($orig[$Matches[1]]) but GameUserSettings.ini has $($Matches[2]); not measured"; exit 1
        }
    }
}

$wasTopmost = [GameWindow]::IsTopmost($hwnd)
if (-not $NoTopmost) { $null = [GameWindow]::SetTopmost($hwnd, $true) }
$windows = [Collections.Generic.List[object]]::new()
$renderThread = $null; $driverThread = $null
$cpu0 = Get-CpuTimes; $t0 = Get-Date
function Measure-Window([string] $name, [int] $round) {
    Start-Sleep -Milliseconds ([int]($Settle * 1000))
    $a = Get-ThreadTimes; $q0 = Get-QpcMs; $f0 = Get-Frame; $p0 = Get-QpcMs
    Start-Sleep -Milliseconds ([int]($Seconds * 1000))
    $f1 = Get-Frame; $p1 = Get-QpcMs; $q1 = Get-QpcMs; $b = Get-ThreadTimes
    $fps = if ($null -ne $f0 -and $null -ne $f1) { 1000 * ($f1 - $f0) / ($p1 - $p0) } else { $null }
    $frames = if ($fps) { $fps * ($q1 - $q0) / 1000 } else { $null }
    $d = @{}; foreach ($id in $b.Keys) { if ($a.ContainsKey($id)) { $d[$id] = $b[$id] - $a[$id] } }
    if (-not $script:renderThread) {
        $script:renderThread = ($d.Keys | Where-Object { $_ -ne $mainThread -and (Get-ThreadModule $_) -like 'Spyro-Win64-Shipping*' } | Sort-Object { $d[$_] } -Descending | Select-Object -First 1)
        $script:driverThread = ($d.Keys | Where-Object { (Get-ThreadModule $_) -like 'nvwgf2um*' } | Sort-Object { $d[$_] } -Descending | Select-Object -First 1)
        Out-Line ("threads: game {0}, render {1} (busiest other started in the exe), driver {2} (busiest started in nvwgf2umx.dll)" -f $mainThread, $script:renderThread, $script:driverThread)
    }
    function PerFrame($id) { if ($frames -and $null -ne $id -and $d.ContainsKey($id)) { $d[$id] / $frames } }
    $w = [pscustomobject]@{ step = $name; round = $round; fps = $fps; gt = (PerFrame $mainThread); rt = (PerFrame $script:renderThread); drv = (PerFrame $script:driverThread)
        all = $(if ($frames) { ($d.Values | Measure-Object -Sum).Sum / $frames }) }
    $script:windows.Add($w)
    Out-Line ("[{0:HH:mm:ss}] r{1} {2,-8} {3,6:N1} FPS  game {4:N2}  render {5:N2}  driver {6:N2}  all threads {7:N2} ms a frame" -f (Get-Date), $round, $name, $w.fps, $w.gt, $w.rt, $w.drv, $w.all)
}

$stopped = $null; $failed = $null; $bad = 0
$results = [Collections.Generic.List[object]]::new()
$perLevel = (1 + 2 * $Rounds * $stepList.Count) * ($Settle + $Seconds + 1.2) + 20   # windows, probe calls, travel and settle
try {
    foreach ($lv in $levelList) {
        if (((Get-Date) - $scriptStart).TotalSeconds + $perLevel -gt $Budget) { $stopped = "budget $Budget s: not started $lv (~$([int]$perLevel) s a level)"; break }
        if ($lv -ne (Get-Level)) {
            $null = Probe 'mode full'
            $tr = Probe "travel $lv" $TravelTimeout
            if (-not $tr.Ok) { Out-Line "$lv INVALID, travel failed: $($tr.Text)"; $bad++; continue }
            $st = Probe "settle level=$lv quiet=1.5 timeout=$SettleTimeout" ($SettleTimeout + 10)
            if (-not $st.Ok) { Out-Line "$lv INVALID, not measured: $($st.Text)"; $bad++; continue }
        }
        $gs = Get-GameState
        if ($gs -ne '3') { Out-Line "$lv INVALID, not measured: game state $gs (3 is in play)"; $bad++; continue }
        Out-Line "== $lv (game state $gs)"
        $null = Probe 'mode off'; $null = Probe 'cap 0'; $null = Probe 'console r.VSync 0'
        $script:windows = [Collections.Generic.List[object]]::new()
        Measure-Window 'base' 0
        for ($r = 1; $r -le $Rounds; $r++) {
            foreach ($name in $stepList.Keys) {
                foreach ($c in $stepList[$name]) { Set-Cvar $c.Name $c.Value }
                Measure-Window $name $r
                foreach ($c in $stepList[$name]) { Set-Cvar $c.Name $orig[$c.Name] }
                Measure-Window 'base' $r
            }
        }
        $null = Probe 'mode full'
        $gs = Get-GameState
        $note = if ($gs -ne '3') { "INVALID: game state $gs after the last window"; $bad++ } else { '' }
        $results.Add([pscustomobject]@{ level = $lv; windows = $script:windows; note = $note })
    }
} catch { $failed = "$_" } finally {
    foreach ($c in $orig.Keys) { $null = Probe "console $c $($orig[$c])" }
    $back = ($orig.Keys | Sort-Object | ForEach-Object { "$_ $(Get-CvarValue $_)" }) -join ', '
    Out-Line "put back: $back"
    Out-Line "others' CPU over the run: $(Format-Others $cpu0 ((Get-Date) - $t0).TotalSeconds)"
    $null = Probe 'cap 30'; $null = Probe 'mode full'
    if (-not $NoTopmost) { $null = [GameWindow]::SetTopmost($hwnd, $wasTopmost) }
}
if ($stopped) { Out-Line "stopped early: $stopped" }
if ($failed) { Out-Line "FAILED: $failed" }

# Each step against the mean of the baselines either side of it (the windows just before and after).
function Median([double[]] $v) { $s = @($v | Sort-Object); if (-not $s.Count) { return $null }; if ($s.Count % 2) { $s[($s.Count - 1) / 2] } else { ($s[$s.Count / 2 - 1] + $s[$s.Count / 2]) / 2 } }
foreach ($res in $results) {
    $windows = $res.windows
    $rows = foreach ($name in $stepList.Keys) {
        $deltas = for ($i = 1; $i -lt $windows.Count - 1; $i++) {
            $w = $windows[$i]
            if ($w.step -ne $name -or $windows[$i - 1].step -ne 'base' -or $windows[$i + 1].step -ne 'base') { continue }
            $pre = $windows[$i - 1]; $post = $windows[$i + 1]
            [pscustomobject]@{ fps = $w.fps; dFps = $w.fps - ($pre.fps + $post.fps) / 2; dGt = $w.gt - ($pre.gt + $post.gt) / 2; dRt = $w.rt - ($pre.rt + $post.rt) / 2; dDrv = $w.drv - ($pre.drv + $post.drv) / 2 }
        }
        $deltas = @($deltas)
        if (-not $deltas.Count) { continue }
        $dF = @($deltas | ForEach-Object dFps | Sort-Object)
        $fs = @($deltas | ForEach-Object fps | Sort-Object)
        [pscustomobject]@{ step = $name; n = $deltas.Count; fps = (Median $fs); fLo = $fs[0]; fHi = $fs[-1]; dFps = (Median $dF); lo = $dF[0]; hi = $dF[-1]
            gt = (Median ($windows | Where-Object step -eq $name | ForEach-Object gt)); rt = (Median ($windows | Where-Object step -eq $name | ForEach-Object rt))
            dGt = (Median ($deltas | ForEach-Object dGt)); dRt = (Median ($deltas | ForEach-Object dRt)); dDrv = (Median ($deltas | ForEach-Object dDrv)) }
    }
    $base = @($windows | Where-Object step -eq 'base')
    Out-Line ''
    Out-Line ("{0}{1}: baseline (player's settings), {2} windows: {3:N1} FPS median ({4:N1}-{5:N1}); game {6:N2}, render {7:N2}, driver {8:N2} ms a frame" -f $res.level, $(if ($res.note) { " ($($res.note))" }), $base.Count,
        (Median ($base | ForEach-Object fps)), ($base | Measure-Object fps -Minimum).Minimum, ($base | Measure-Object fps -Maximum).Maximum,
        (Median ($base | ForEach-Object gt)), (Median ($base | ForEach-Object rt)), (Median ($base | ForEach-Object drv)))
    Out-Line ''
    Out-Line '| level | step | cvars | windows | FPS median (range) | FPS vs baselines either side, median (range) | game thread ms | render thread ms | driver ms |'
    Out-Line '|---|---|---|---|---|---|---|---|---|'
    foreach ($r in $rows) {
        $cv = ($stepList[$r.step] | ForEach-Object { "$($_.Name) $($_.Value)" }) -join ' + '
        Out-Line ('| {0} | {1} | `{2}` | {3} | {4:N1} ({5:N0}-{6:N0}) | {7:+0.0;-0.0} ({8:+0.0;-0.0} to {9:+0.0;-0.0}) | {10:N2} ({11:+0.00;-0.00}) | {12:N2} ({13:+0.00;-0.00}) | {14:+0.00;-0.00} |' -f $res.level, $r.step, $cv, $r.n, $r.fps, $r.fLo, $r.fHi, $r.dFps, $r.lo, $r.hi, $r.gt, $r.dGt, $r.rt, $r.dRt, $r.dDrv)
    }
}$results | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $outDir 'windows.json') -Encoding ascii
[IO.File]::WriteAllLines((Join-Path $outDir 'summary.txt'), $summary)
Write-Output "summary: $outDir\summary.txt"
if ($failed -or $bad -or $stopped) { exit 1 }
