<#
.SYNOPSIS
    Game-test script (queue -Exclusive, -Level <a level>): what limits the framerate of the coordinator's game. The same
    standing frame, uncapped, under each condition in turn, in one launch (docs/findings/frame-rate-ceiling.md).
.DESCRIPTION
    Each step changes one thing and keeps it, waits -Settle s and measures -Seconds s:
      bg, bg2         the game window not in front
      fg, fg2         the game window brought to the front
      nothrottle      Windows power throttling off for the game, window in the background
      high            priority class High as well
      pcores          affinity to the P-cores only as well
      fg-all          all three, with the window in front
      fg-low          the copies' low graphics as well
      fg-1080         the player's graphics, borderless 1920x1080, in front
    How Windows shows the window (each puts the window back):
      front           nothing over the game window, game in front
      covered, half   a topmost window over all of it, or its left half
      cloak           the game window cloaked
      desktop         the next virtual desktop shown; only when the user has been idle -MinIdle s
      topmost-covered the game window made topmost, then a normal window put over it
      toolwin-desktop the game window topmost and a tool window, then as 'desktop'
    NVIDIA Instant Replay, by its hotkey, left as found:
      replay-on, replay-off
    Writes build\fpslimits\<stamp>\summary.txt, steps.json and the PresentMon CSV. Everything is put back at the end.
.PARAMETER Steps
    Which steps to run, in order (default all of the above).
#>
param([int] $Seconds = 6, [double] $Settle = 2.5, [double] $MinIdle = 10,
      [string[]] $Steps = @('bg', 'fg', 'bg2', 'fg2', 'nothrottle', 'high', 'pcores', 'fg-all', 'fg-low', 'fg-1080'))
# From Request-GameTest -Arguments (powershell -File), a list arrives as one comma-separated string.
$Steps = @($Steps | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$presentMon = 'C:\Program Files (x86)\CapFrameX\PresentMon\PresentMon-2.2.0-x64.exe'
$stamp = Get-Date -Format yyyyMMdd_HHmmss
$outDir = Join-Path $RepoRoot "build\fpslimits\$stamp"
New-Item -ItemType Directory -Force $outDir | Out-Null
$summary = [Collections.Generic.List[string]]::new()
function Out-Line([string] $s) { $summary.Add($s); Write-Output $s }
function Probe([string] $command, [int] $timeout = 20) {
    $text = (@(& $probe -Command $command -Timeout $timeout -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim()
    [pscustomobject]@{ Ok = ($LASTEXITCODE -eq 0); Text = $text }
}

Add-Type -Path (Join-Path $RepoRoot 'tools\GameWindow.cs') -ReferencedAssemblies System.Windows.Forms, System.Drawing
[GameWindow]::SetProcessDPIAware() | Out-Null

$game = @(Get-GameProcesses -Names 'Spyro-Win64-Shipping')[0]
if (-not $game) { Write-Output 'game not running'; exit 1 }
$gamePid = $game.Id
$hwnd = [GameWindow]::Find($gamePid)
if ($hwnd -eq [IntPtr]::Zero) { Write-Output 'no game window'; exit 1 }
$eff = [GameWindow]::EfficiencyClasses()
$n = [Environment]::ProcessorCount
$topClass = ($eff | Measure-Object -Maximum).Maximum
$pMask = [int64]0; for ($i = 0; $i -lt $n; $i++) { if ($eff[$i] -eq $topClass) { $pMask = $pMask -bor ([int64]1 -shl $i) } }
$allMask = [int64]0; for ($i = 0; $i -lt $n; $i++) { $allMask = $allMask -bor ([int64]1 -shl $i) }
$pCpus = @(0..($n - 1) | Where-Object { $eff[$_] -eq $topClass }); $eCpus = @(0..($n - 1) | Where-Object { $eff[$_] -ne $topClass })
$startFg = [GameWindow]::GetForegroundWindow()
$awayFrom = if ($startFg -ne $hwnd -and $startFg -ne [IntPtr]::Zero) { $startFg } else { [GameWindow]::GetShellWindow() }

Out-Line ("CPU: {0}; logical CPUs {1}; efficiency classes {2}; P (class {3}): {4}; E: {5}" -f (Get-CimInstance Win32_Processor).Name, $n, ($eff -join ''), $topClass, ($pCpus -join ','), ($eCpus -join ','))
Out-Line ("power plan: {0}" -f ((powercfg /getactivescheme) -replace '^.*\(|\)$', ''))
Out-Line ("timer resolution: {0}; game throttling setting: {1}; priority {2}; affinity 0x{3:X}" -f [GameWindow]::TimerResolution(), [GameWindow]::GetThrottle($gamePid), $game.PriorityClass, [int64]$game.ProcessorAffinity)
Out-Line ("in front at start: {0}; user idle {1:N0} s; game window {2}" -f [GameWindow]::Describe($startFg), [GameWindow]::IdleSeconds(), ((& { $r = [GameWindow]::Rect($hwnd); "{0},{1} {2}x{3}" -f $r.L, $r.T, ($r.R - $r.L), ($r.B - $r.T) })))
Out-Line ("game processes: {0}" -f ((Get-Process Spyro-Win64-Shipping -ErrorAction SilentlyContinue | ForEach-Object { "$($_.Id) $(try { $_.Path } catch { '?' })" }) -join '; '))

$r = Probe 'mode off'; Out-Line "probe: $($r.Text)"
$r = Probe 'cap 0'; Out-Line "probe: $($r.Text)"
$r = Probe 'console get t.MaxFPS r.VSync r.OneFrameThreadLag r.GTSyncType r.FinishCurrentFrame rhi.SyncInterval r.DynamicRes.OperationMode r.ScreenPercentage'
Out-Line "cvars: $($r.Text)"

# Per-CPU frequency (Processor Information: nominal MHz x % Processor Performance), primed now.
$perfCounters = @{}
foreach ($i in 0..($n - 1)) {
    try { $perfCounters[$i] = New-Object Diagnostics.PerformanceCounter('Processor Information', '% Processor Performance', "0,$i"); $null = $perfCounters[$i].NextValue() } catch { }
}
$nominal = @{}
foreach ($i in 0..($n - 1)) { try { $nominal[$i] = (New-Object Diagnostics.PerformanceCounter('Processor Information', 'Processor Frequency', "0,$i")).NextValue() } catch { $nominal[$i] = 0 } }

function Get-ThreadTimes {
    $game.Refresh(); $h = @{}
    foreach ($t in $game.Threads) { try { $h[$t.Id] = @($t.TotalProcessorTime.TotalMilliseconds, $t.UserProcessorTime.TotalMilliseconds, $t.PrivilegedProcessorTime.TotalMilliseconds) } catch { } }
    $h
}
$mainThread = ($game.Threads | Sort-Object { try { $_.StartTime } catch { [datetime]::MaxValue } } | Select-Object -First 1).Id
function Get-Frame { $p = Probe 'ping' 5; if ($p.Text -match 'frame=(\d+)') { [int64]$Matches[1] } else { $null } }
function Get-Gpu { try { (& nvidia-smi --query-gpu=pstate,clocks.gr,clocks.mem,utilization.gpu,power.draw,encoder.stats.sessionCount --format=csv,noheader,nounits 2>$null | Select-Object -First 1) -replace '\s', '' } catch { '?' } }
function Get-Encoders { try { [int]((& nvidia-smi --query-gpu=encoder.stats.sessionCount --format=csv,noheader,nounits 2>$null | Select-Object -First 1).Trim()) } catch { -1 } }
$startEncoders = Get-Encoders
Out-Line ("NVIDIA encoder sessions at start: {0} (Instant Replay {1})" -f $startEncoders, $(if ($startEncoders -gt 0) { 'recording' } else { 'off' }))
# NVIDIA Instant Replay on or off with its hotkey; true once the encoder count shows the wanted state.
function Set-Recorder([bool] $on) {
    if (((Get-Encoders) -gt 0) -eq $on) { return $true }
    [GameWindow]::Chord([byte[]](0x12, 0x10, 0x79)); Start-Sleep -Seconds 3
    $now = Get-Encoders
    if (($now -gt 0) -ne $on) { Out-Line ("  (Alt+Shift+F10 did not switch Instant Replay {0}: {1} encoder sessions)" -f $(if ($on) { 'on' } else { 'off' }), $now); return $false }
    $true
}
$qpcFreq = [Diagnostics.Stopwatch]::Frequency
function Get-QpcMs { [Diagnostics.Stopwatch]::GetTimestamp() * 1000.0 / $qpcFreq }

$lowGraphics = 'sg.ResolutionQuality 50; sg.AntiAliasingQuality 0; sg.ShadowQuality 0; sg.PostProcessQuality 0; r.MotionBlurQuality 0; r.BloomQuality 0; r.SSR.Quality 0; r.AmbientOcclusionLevels 0; r.PostProcessAAQuality 0; r.DepthOfFieldQuality 0'
# The player's graphics, shadows off.
$ownGraphics = 'sg.ResolutionQuality 100; sg.AntiAliasingQuality 3; sg.ShadowQuality 0; sg.PostProcessQuality 3; r.MotionBlurQuality 3; r.BloomQuality 5; r.SSR.Quality 3; r.AmbientOcclusionLevels 3; r.PostProcessAAQuality 4'
$state = @{ focused = $false; throttle = 'windows'; priority = 'Normal'; affinity = 'all'; graphics = 'own'; window = '640x480 windowed'; view = 'as launched' }
$script:cover = $null; $script:after = $null; $script:switched = $false
# Sleep, pumping the cover window's messages so it never goes Not Responding (DWM would ghost it).
function Wait-Ms([int] $ms) {
    $end = [Diagnostics.Stopwatch]::StartNew()
    while ($end.ElapsedMilliseconds -lt $ms) { if ($script:cover) { [Windows.Forms.Application]::DoEvents() }; Start-Sleep -Milliseconds 30 }
}
function Set-Cover([double] $share, [bool] $topmost) {
    if ($script:cover) { $script:cover.Close(); $script:cover.Dispose(); $script:cover = $null }
    if ($share -le 0) { return }
    $r = [GameWindow]::Rect($hwnd)
    $script:cover = New-Object CoverForm($r.L, $r.T, [int]((($r.R - $r.L) * $share)), ($r.B - $r.T), $topmost)
    $script:cover.Show(); [Windows.Forms.Application]::DoEvents()
}
# Wait until the user has left keyboard and mouse alone for -MinIdle s (up to 60 s); false if they never did.
function Wait-UserIdle { for ($i = 0; $i -lt 120; $i++) { if ([GameWindow]::IdleSeconds() -ge $MinIdle) { return $true }; Start-Sleep -Milliseconds 500 }; $false }
# Show the next virtual desktop if the game's is the one shown; true if the game window is hidden after it.
function Switch-Away {
    if ([GameWindow]::Cloaked($hwnd) -ne 0) { Out-Line '  (the game window is already hidden: not switching)'; return $false }
    if (-not (Wait-UserIdle)) { Out-Line '  (the user kept working: not switching desktops)'; return $false }
    [GameWindow]::SwitchDesktop($true); Wait-Ms 1500
    $c = [GameWindow]::Cloaked($hwnd)
    if ($c -eq 0 -and [GameWindow]::IsToolWindow($hwnd)) { $script:switched = $true; return $true }
    if ($c -eq 0) { Out-Line '  (Ctrl+Win+Right showed no other desktop: the game window is still shown)'; return $false }
    $script:switched = $true; return $true
}
function Switch-Back { if ($script:switched) { [GameWindow]::SwitchDesktop($false); $script:switched = $false; Wait-Ms 1000 } }
function Set-Focus([bool] $on) {
    $ok = if ($on) { [GameWindow]::Focus($hwnd) } else { [GameWindow]::Focus($awayFrom) }
    if (-not $ok) { Out-Line ("  (focus {0} did not take: in front is {1})" -f $(if ($on) { 'game' } else { 'away' }), [GameWindow]::Describe([GameWindow]::GetForegroundWindow())) }
    $state.focused = $on
}
function Invoke-Step([string] $name) {
    switch ($name) {
        'bg'         { Set-Focus $false }
        'bg2'        { Set-Focus $false }
        'fg'         { Set-Focus $true }
        'fg2'        { Set-Focus $true }
        'nothrottle' { Set-Focus $false; $res = [GameWindow]::SetThrottle($gamePid, 0x5, 0x0); $state.throttle = "off ($res; now $([GameWindow]::GetThrottle($gamePid)))" }
        'high'       { Set-Focus $false; $game.PriorityClass = 'High'; $state.priority = 'High' }
        'pcores'     { Set-Focus $false; $game.ProcessorAffinity = [IntPtr]$pMask; $state.affinity = 'P-cores' }
        'fg-all'     { Set-Focus $true }
        'fg-low'     { $null = Probe "console $lowGraphics"; $state.graphics = 'low'; Set-Focus $true }
        'fg-1080'    { $null = Probe "console $ownGraphics"; $state.graphics = 'own'; $null = Probe 'console r.SetRes 1920x1080wf'; $state.window = '1920x1080 borderless'
                       Start-Sleep -Seconds 2; Set-Focus $true }
        'front'      { Set-Cover 0 $false; Set-Focus $true; $state.view = 'nothing over it' }
        'replay-on'  { $null = Set-Recorder $true; $state.view = "Instant Replay on ({0} encoder sessions)" -f (Get-Encoders) }
        'replay-off' { $null = Set-Recorder $false; $state.view = "Instant Replay off ({0} encoder sessions)" -f (Get-Encoders) }
        'covered'    { Set-Cover 1 $true; $state.view = 'covered by a topmost window' }
        'half'       { Set-Cover 0.5 $true; $state.view = 'left half covered' }
        'cloak'      { Set-Cover 0 $false; $hr = [GameWindow]::SetCloak($hwnd, $true); $state.view = ('cloaked by DWMWA_CLOAK (hr 0x{0:X8})' -f $hr)
                       $script:after = { $null = [GameWindow]::SetCloak($hwnd, $false) } }
        'desktop'    { Set-Cover 0 $false; $state.view = if (Switch-Away) { 'another virtual desktop shown' } else { 'desktop switch skipped' }
                       $script:after = { Switch-Back } }
        'topmost-covered' { Set-Cover 0 $false; $null = [GameWindow]::SetTopmost($hwnd, $true); Set-Cover 1 $false; $state.view = 'topmost, a normal window over it'
                       $script:after = { Set-Cover 0 $false; $null = [GameWindow]::SetTopmost($hwnd, $false) } }
        'toolwin-desktop' { Set-Cover 0 $false; [GameWindow]::SetToolWindow($hwnd, $true); $null = [GameWindow]::SetTopmost($hwnd, $true)
                       $state.view = if (Switch-Away) { 'topmost tool window, another virtual desktop shown' } else { 'topmost tool window, desktop switch skipped' }
                       $script:after = { Switch-Back; [GameWindow]::SetToolWindow($hwnd, $false); $null = [GameWindow]::SetTopmost($hwnd, $false) } }
        default      { throw "unknown step $name" }
    }
}

# One PresentMon capture for the whole test (a capture per window often writes no CSV), cut into windows by QPC time.
$csv = Join-Path $outDir 'presentmon.csv'
. "$PSScriptRoot\PresentMonSessions.ps1"; Clear-StalePresentMonSessions $presentMon
$session = "SpyroFpsLimits$PID"
$pm = Start-Process -FilePath $presentMon -PassThru -WindowStyle Hidden -ArgumentList @('--process_id', $gamePid, '--timed', 600,
    '--terminate_after_timed', '--no_console_stats', '--qpc_time_ms', '--session_name', $session, '--stop_existing_session', '--output_file', "`"$csv`"")
Start-Sleep -Seconds 2

$results = @()
try {
    foreach ($step in $Steps) {
        Invoke-Step $step
        Wait-Ms ([int]($Settle * 1000))
        $inFront = [GameWindow]::Describe([GameWindow]::GetForegroundWindow()); $covering = [GameWindow]::Occluders($hwnd)
        $shown = 'cloaked {0}, topmost {1}, tool window {2}' -f [GameWindow]::Cloaked($hwnd), [GameWindow]::IsTopmost($hwnd), [GameWindow]::IsToolWindow($hwnd)
        foreach ($c in $perfCounters.Values) { $null = $c.NextValue() }
        $f0 = Get-Frame; $g0 = Get-QpcMs; $c0 = [GameWindow]::CpuTimes(); $t0 = Get-ThreadTimes; $p0 = $game.TotalProcessorTime.TotalMilliseconds; $q0 = Get-QpcMs
        Wait-Ms ($Seconds * 500)
        $gpu = Get-Gpu
        Wait-Ms ($Seconds * 500)
        $q1 = Get-QpcMs; $c1 = [GameWindow]::CpuTimes(); $t1 = Get-ThreadTimes; $game.Refresh(); $p1 = $game.TotalProcessorTime.TotalMilliseconds; $f1 = Get-Frame; $g1 = Get-QpcMs
        $wall = $q1 - $q0
        $busy = @(for ($i = 0; $i -lt $n; $i++) { (($c1[3*$i+1] - $c0[3*$i+1]) + ($c1[3*$i+2] - $c0[3*$i+2]) - ($c1[3*$i] - $c0[3*$i])) / 10000.0 / $wall })
        $mhz = @{}
        foreach ($i in $perfCounters.Keys) { $mhz[$i] = $perfCounters[$i].NextValue() * $nominal[$i] / 100 }
        function ClassClock($cpus) { $w = 0.0; $s = 0.0; foreach ($i in $cpus) { $w += $busy[$i]; $s += $busy[$i] * $mhz[$i] }; if ($w -gt 0.01) { $s / $w } else { 0 } }
        $threads = foreach ($id in $t1.Keys) { if ($t0.ContainsKey($id)) { [pscustomobject]@{ Id = $id; Total = $t1[$id][0] - $t0[$id][0]; User = $t1[$id][1] - $t0[$id][1]; Kernel = $t1[$id][2] - $t0[$id][2] } } }
        $gt = $threads | Where-Object Id -eq $mainThread
        $rt = $threads | Where-Object Id -ne $mainThread | Sort-Object Total -Descending | Select-Object -First 1
        $third = $threads | Where-Object { $_.Id -ne $mainThread -and $_.Id -ne $rt.Id } | Sort-Object Total -Descending | Select-Object -First 1
        $results += [pscustomobject]@{
            step = $step; q0 = $q0; q1 = $q1; wallMs = $wall; pingMs = $g1 - $g0; frames = $(if ($f0 -ne $null -and $f1 -ne $null) { $f1 - $f0 } else { $null })
            gtMs = $gt.Total; gtUserMs = $gt.User; gtKernelMs = $gt.Kernel; rtMs = $rt.Total; rtUserMs = $rt.User; rtKernelMs = $rt.Kernel; thirdMs = $third.Total
            procMs = $p1 - $p0; pBusy = ($pCpus | ForEach-Object { $busy[$_] } | Measure-Object -Sum).Sum; eBusy = ($eCpus | ForEach-Object { $busy[$_] } | Measure-Object -Sum).Sum
            pMhz = ClassClock $pCpus; eMhz = ClassClock $eCpus; topCpus = (0..($n - 1) | Sort-Object { -$busy[$_] } | Select-Object -First 4 | ForEach-Object { '{0}:{1:P0}' -f $_, $busy[$_] }) -join ' '
            gpu = $gpu; inFront = $inFront; cover = $covering; shown = $shown; view = $state.view
            focused = $state.focused; throttle = $state.throttle; priority = $state.priority; affinity = $state.affinity; graphics = $state.graphics; window = $state.window
        }
        Write-Output ("[{0:HH:mm:ss}] {1} done ({2} frames by the probe)" -f (Get-Date), $step, $results[-1].frames)
        $state.view = 'as launched'
        if ($script:after) { $a = $script:after; $script:after = $null; & $a }
    }
} finally {
    try { if ($script:after) { & $script:after } } catch { }
    try { Switch-Back } catch { }
    try { $null = Set-Recorder ($startEncoders -gt 0) } catch { }
    try { Set-Cover 0 $false; $null = [GameWindow]::SetCloak($hwnd, $false); [GameWindow]::SetToolWindow($hwnd, $false); $null = [GameWindow]::SetTopmost($hwnd, $false) } catch { }
    try { $null = Probe 'console r.SetRes 640x480w' } catch { }
    try { $null = Probe "console $ownGraphics" } catch { }
    try { $game.ProcessorAffinity = [IntPtr]$allMask; $game.PriorityClass = 'Normal' } catch { }
    try { $null = [GameWindow]::SetThrottle($gamePid, 0, 0) } catch { }
    try { $null = [GameWindow]::Focus($startFg) } catch { }
    try { $null = Probe 'cap 30'; $null = Probe 'mode full' } catch { }
    # Stop the capture by its session name; PresentMon then writes out its CSV and exits.
    $null = Start-Process -FilePath $presentMon -ArgumentList @('--session_name', $session, '--terminate_existing_session') -WindowStyle Hidden -PassThru -Wait
    $null = $pm.WaitForExit(15000)
    if (-not $pm.HasExited) { Stop-Process -Id $pm.Id -Force -ErrorAction SilentlyContinue }
}

$rows = if (Test-Path $csv) { @(Import-Csv $csv) } else { @() }
$timeCol = if ($rows.Count) { @($rows[0].PSObject.Properties.Name | Where-Object { $_ -like 'CPUStart*' })[0] } else { $null }
Out-Line ''
Out-Line ("PresentMon rows: {0} (time column {1}); per step the frames between {2:N1} s after the window opened and its end" -f $rows.Count, $timeCol, 0.2)
Out-Line ''
Out-Line '| step | window | in front | throttling | prio | affinity | graphics | FPS (PresentMon) | FPS (probe) | frame ms | CPUBusy | CPUWait | GPUBusy | GT ms/frame (user/kernel) | RT ms/frame (user/kernel) | 3rd | process ms/frame | P busy | E busy | P MHz | E MHz | GPU (pstate,MHz,mem,util,W,encoders) | present mode |'
Out-Line '|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|'
foreach ($s in $results) {
    $w = @($rows | Where-Object { $t = [double]$_.$timeCol; $t -ge $s.q0 + 200 -and $t -lt $s.q1 })
    $ft = @($w | ForEach-Object { [double]$_.FrameTime })
    $pmFps = if ($ft.Count) { 1000 * $ft.Count / ($ft | Measure-Object -Sum).Sum } else { $null }
    $med = if ($ft.Count) { ($ft | Sort-Object)[[int]($ft.Count / 2)] } else { $null }
    function Avg($col) { $v = @($w | ForEach-Object { $x = $_.$col; if ($x -and $x -ne 'NA') { [double]$x } }); if ($v.Count) { ($v | Measure-Object -Average).Average } else { $null } }
    $modes = ($w | Group-Object PresentMode | Sort-Object Count -Descending | ForEach-Object { "$($_.Name) x$($_.Count)" }) -join ', '
    $probeFps = if ($s.frames) { 1000 * $s.frames / $s.pingMs } else { $null }   # ping return to ping return (the probe counts frames between the two pings)
    # PresentMon misses presents when the window is composed, so the probe's frames first.
    $framesForPer = if ($probeFps) { $probeFps * $s.wallMs / 1000 } elseif ($ft.Count) { $pmFps * $s.wallMs / 1000 } else { $null }
    function Per($ms) { if ($framesForPer -and $ms -ne $null) { '{0:N2}' -f ($ms / $framesForPer) } else { '?' } }
    $s | Add-Member -NotePropertyName pmFps -NotePropertyValue $pmFps -Force
    $s | Add-Member -NotePropertyName medFrameMs -NotePropertyValue $med -Force
    $s | Add-Member -NotePropertyName cpuBusy -NotePropertyValue (Avg 'CPUBusy') -Force
    $s | Add-Member -NotePropertyName cpuWait -NotePropertyValue (Avg 'CPUWait') -Force
    $s | Add-Member -NotePropertyName gpuBusy -NotePropertyValue (Avg 'GPUBusy') -Force
    $s | Add-Member -NotePropertyName presentModes -NotePropertyValue $modes -Force
    Out-Line ('| {0} | {26} | {1} | {2} | {3} | {4} | {5} | {6:N1} | {7:N1} | {8:N2} | {9:N2} | {10:N2} | {11:N2} | {12} ({13}/{14}) | {15} ({16}/{17}) | {18} | {19} | {20:N2} | {21:N2} | {22:N0} | {23:N0} | {24} | {25} |' -f `
        $s.step, $(if ($s.focused) { 'game' } else { 'other' }), ($s.throttle -replace ' \(.*', ''), $s.priority, $s.affinity, "$($s.graphics), $($s.window)",
        $pmFps, $probeFps, $med, $s.cpuBusy, $s.cpuWait, $s.gpuBusy,
        (Per $s.gtMs), (Per $s.gtUserMs), (Per $s.gtKernelMs), (Per $s.rtMs), (Per $s.rtUserMs), (Per $s.rtKernelMs), (Per $s.thirdMs), (Per $s.procMs),
        $s.pBusy, $s.eBusy, $s.pMhz, $s.eMhz, $s.gpu, $modes, $s.view)
}
Out-Line ''
foreach ($s in $results) { Out-Line ("{0}: {1} ({2}); in front {3}; {4}; busiest CPUs {5}; throttling {6}" -f $s.step, $s.view, $s.shown, $s.inFront, $s.cover, $s.topCpus, $s.throttle) }
$summary | Set-Content -Path (Join-Path $outDir 'summary.txt') -Encoding utf8
$results | ConvertTo-Json -Depth 3 | Set-Content -Path (Join-Path $outDir 'steps.json') -Encoding utf8
Out-Line "written to $outDir"
exit 0
