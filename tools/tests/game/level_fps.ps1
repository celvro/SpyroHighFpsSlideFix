<#
.SYNOPSIS
    Game-test script (queue -Exclusive, -Level <first level of the list>): every level's own framerate, standing
    at its start uncapped, one level after another in one launch. docs/findings/frame-rate-ceiling.md.

.DESCRIPTION
    For each of -Levels (all in the game -Level loaded; travel can't cross games): `mode full`, travel, settle,
    then `mode off` (the probe's command channel only) and `cap 0`, wait -Settle s and measure -Seconds s:
    the game's own FPS (the probe's frame counter, `ping`, before and after), CPU time per game frame of the
    game thread (the process's first thread) and the render thread (the busiest other one), and from PresentMon
    (one capture for the whole run, split by QPC time) its FPS, CPUBusy/GPUBusy and present mode. After the window, how many actors, skeletal mesh components
    and particle system components are loaded (FindAllOf, outside the measured window).

    The game window is made topmost for the run (unless -NoTopmost), so no other window can cover it and every
    frame is presented directly ("Hardware: Independent Flip"). A covered window is composed ("Composed: Flip"):
    the game runs as fast, but PresentMon then misses half or more of its presents and reports a framerate far
    too low (fps_limits.ps1, 2026-12-13). It is put back at the end.

    Prints one line per level and a table sorted slowest first; appends each level to
    build\levelfps\results.jsonl (with the fix mod's state, read from the deployed config.lua).
#>
param([string[]] $Levels, [int] $Seconds = 4, [double] $Settle = 1.5, [switch] $NoTopmost, [int] $TravelTimeout = 90, [int] $SettleTimeout = 30, [int] $VSync = 0)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$Levels = @($Levels | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToUpper() } | Where-Object { $_ })
if (-not $Levels.Count) { throw '-Levels LS###,LS###,...' }
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$presentMon = 'C:\Program Files (x86)\CapFrameX\PresentMon\PresentMon-2.2.0-x64.exe'
$outDir = Join-Path $RepoRoot 'build\levelfps'
New-Item -ItemType Directory -Force $outDir | Out-Null
$stamp = Get-Date -Format yyyyMMdd_HHmmss
function Probe([string] $command, [int] $timeout = 20) {
    $text = (@(& $probe -Command $command -Timeout $timeout -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim()
    [pscustomobject]@{ Ok = ($LASTEXITCODE -eq 0); Text = $text }
}
Add-Type -Path (Join-Path $RepoRoot 'tools\GameWindow.cs') -ReferencedAssemblies System.Windows.Forms, System.Drawing
[GameWindow]::SetProcessDPIAware() | Out-Null

$game = @(Get-GameProcesses -Names 'Spyro-Win64-Shipping')[0]
if (-not $game) { Write-Output 'game not running'; exit 1 }
$hwnd = [GameWindow]::Find($game.Id)
$mainThread = ($game.Threads | Sort-Object { try { $_.StartTime } catch { [datetime]::MaxValue } } | Select-Object -First 1).Id
$fixConfig = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\Mods\HighFpsSlidingAndJumpFix\Scripts\config.lua'
$fixOn = @(Select-String -LiteralPath $fixConfig -Pattern '^\s*FIX_\w+\s*=\s*true' -ErrorAction SilentlyContinue).Count
$fixAll = @(Select-String -LiteralPath $fixConfig -Pattern '^\s*FIX_\w+\s*=' -ErrorAction SilentlyContinue).Count
$fixState = "$fixOn of $fixAll fixes on"
Write-Output ("fix mod: {0}; game window topmost for the run: {1}; r.VSync {2} while measuring" -f $fixState, (-not $NoTopmost), $VSync)
$qpcFreq = [Diagnostics.Stopwatch]::Frequency
function Get-Frame { $p = Probe 'ping' 5; if ($p.Text -match 'frame=(\d+)') { [int64]$Matches[1] } else { $null } }
function Get-QpcMs { [Diagnostics.Stopwatch]::GetTimestamp() * 1000.0 / $qpcFreq }
function Get-ThreadTimes {
    $game.Refresh(); $h = @{}
    foreach ($t in $game.Threads) { try { $h[$t.Id] = $t.TotalProcessorTime.TotalMilliseconds } catch { } }
    $h
}
$countLua = '(function() local function n(c) local t = FindAllOf(c); return t and #t or 0 end; return n("Actor"), n("SkeletalMeshComponent"), n("ParticleSystemComponent") end)()'

$csv = Join-Path $outDir "${stamp}_presentmon.csv"
$session = "SpyroLevelFps$PID"
$pm = Start-Process -FilePath $presentMon -PassThru -WindowStyle Hidden -ArgumentList @('--process_id', $game.Id, '--timed', 900,
    '--terminate_after_timed', '--no_console_stats', '--qpc_time_ms', '--session_name', $session, '--stop_existing_session', '--output_file', "`"$csv`"")
$wasTopmost = [GameWindow]::IsTopmost($hwnd)
if (-not $NoTopmost) { $null = [GameWindow]::SetTopmost($hwnd, $true) }
Start-Sleep -Seconds 2

$marks = @()
$bad = 0
try {
    foreach ($level in $Levels) {
        $t0 = Get-Date
        $null = Probe 'mode full'
        $tr = Probe "travel $level" $TravelTimeout
        if (-not $tr.Ok) { Write-Output "$level travel failed: $($tr.Text)"; $bad++; continue }
        $st = Probe "settle level=$level quiet=1.5 timeout=$SettleTimeout" ($SettleTimeout + 10)
        if (-not $st.Ok) { Write-Output "$level settle: $($st.Text)" }
        $null = Probe 'mode off'
        $null = Probe 'cap 0'
        $null = Probe "console r.VSync $VSync"   # the player's vsync (on) holds a level at the 320 Hz refresh: the Steam overlay waits for vblank in Present
        Start-Sleep -Milliseconds ([int]($Settle * 1000))
        $a = Get-ThreadTimes; $q0 = Get-QpcMs; $f0 = Get-Frame; $p0 = Get-QpcMs
        Start-Sleep -Seconds $Seconds
        $f1 = Get-Frame; $p1 = Get-QpcMs; $q1 = Get-QpcMs; $b = Get-ThreadTimes
        $counts = Probe "eval $countLua"
        $d = foreach ($id in $b.Keys) { if ($a.ContainsKey($id)) { [pscustomobject]@{ Id = $id; Ms = $b[$id] - $a[$id] } } }
        $gt = ($d | Where-Object Id -eq $mainThread).Ms
        $rt = ($d | Where-Object Id -ne $mainThread | Sort-Object Ms -Descending | Select-Object -First 1).Ms
        $marks += [pscustomobject]@{ level = $level; q0 = $q0; q1 = $q1; frames = $(if ($null -ne $f0 -and $null -ne $f1) { $f1 - $f0 }); p0 = $p0; p1 = $p1; gtMs = $gt; rtMs = $rt; counts = ($counts.Text -replace '\s', ''); shown = ('cloaked {0} topmost {1}' -f [GameWindow]::Cloaked($hwnd), [GameWindow]::IsTopmost($hwnd)); secs = ((Get-Date) - $t0).TotalSeconds }
        Write-Output ("[{0:HH:mm:ss}] {1} measured ({2:N0} s for travel, settle and window)" -f (Get-Date), $level, $marks[-1].secs)
    }
} finally {
    if (-not $NoTopmost) { $null = [GameWindow]::SetTopmost($hwnd, $wasTopmost) }
    try { $null = Probe 'cap 30'; $null = Probe 'mode full'; $null = Probe 'console r.VSync 1' } catch { }
    $null = Start-Process -FilePath $presentMon -ArgumentList @('--session_name', $session, '--terminate_existing_session') -WindowStyle Hidden -PassThru -Wait
    $null = $pm.WaitForExit(15000)
    if (-not $pm.HasExited) { Stop-Process -Id $pm.Id -Force -ErrorAction SilentlyContinue }
}

$rows = if (Test-Path $csv) { @(Import-Csv $csv) } else { @() }
$timeCol = if ($rows.Count) { @($rows[0].PSObject.Properties.Name | Where-Object { $_ -like 'CPUStart*' })[0] } else { $null }
$out = foreach ($m in $marks) {
    $w = @($rows | Where-Object { $t = [double]$_.$timeCol; $t -ge $m.q0 -and $t -lt $m.q1 })
    $ft = @($w | ForEach-Object { [double]$_.FrameTime })
    $pmFps = if ($ft.Count) { 1000 * $ft.Count / ($ft | Measure-Object -Sum).Sum } else { $null }
    $frames = $m.frames
    $fps = if ($frames) { 1000 * $frames / ($m.p1 - $m.p0) } else { $null }   # ping return to ping return
    $frames = if ($fps) { $fps * ($m.q1 - $m.q0) / 1000 } else { $null }   # frames over the thread-time window
    function Avg($col) { $v = @($w | ForEach-Object { $x = $_.$col; if ($x -and $x -ne 'NA') { [double]$x } }); if ($v.Count) { ($v | Measure-Object -Average).Average } else { $null } }
    $c = $m.counts -split ','
    [pscustomobject][ordered]@{
        level = $m.level; fps = $(if ($fps) { [math]::Round($fps, 1) }); gtMs = $(if ($frames) { [math]::Round($m.gtMs / $frames, 2) }); rtMs = $(if ($frames) { [math]::Round($m.rtMs / $frames, 2) })
        cpuBusy = $(if ($w.Count) { [math]::Round((Avg 'CPUBusy'), 2) }); gpuBusy = $(if ($w.Count) { [math]::Round((Avg 'GPUBusy'), 2) }); cpuWait = $(if ($w.Count) { [math]::Round((Avg 'CPUWait'), 2) }); vsync = $VSync; pmFps = $(if ($pmFps) { [math]::Round($pmFps, 1) })
        actors = $c[0]; skelMeshes = $(if ($c.Count -gt 1) { $c[1] }); particles = $(if ($c.Count -gt 2) { $c[2] })
        present = (($w | Group-Object PresentMode | Sort-Object Count -Descending | Select-Object -First 1).Name); shown = $m.shown
        fixMod = $fixState; time = (Get-Date).ToString('s')
    }
}
foreach ($o in $out) { Add-Content -LiteralPath (Join-Path $outDir 'results.jsonl') -Value ($o | ConvertTo-Json -Compress) -Encoding utf8 }
Write-Output ''
Write-Output '| level | FPS | PresentMon FPS | game thread ms | render thread ms | CPUBusy | CPUWait | GPUBusy | actors | skeletal meshes | particle systems | present mode |'
Write-Output '|---|---|---|---|---|---|---|---|---|---|---|---|'
foreach ($o in ($out | Sort-Object fps)) {
    Write-Output ('| {0} | {1} | {10} | {2} | {3} | {4} | {11} | {5} | {6} | {7} | {8} | {9} |' -f $o.level, $o.fps, $o.gtMs, $o.rtMs, $o.cpuBusy, $o.gpuBusy, $o.actors, $o.skelMeshes, $o.particles, $o.present, $o.pmFps, $o.cpuWait)
}
Write-Output "PresentMon CSV: $csv"
exit $(if ($bad) { 1 } else { 0 })
