<#
.SYNOPSIS
    Game-test script (queue -Exclusive -Main, -Level <the take's level>): does the player's vsync cost a cap-320
    replay framerate, and what does it do to frame pacing at cap 30?

.DESCRIPTION
    The player's GameUserSettings bUseVSync=True sets r.VSync 1, and with it the Steam overlay's Present hook waits
    for vblank on the render thread (os_time.ps1), so a frame that misses a 320 Hz vblank waits for the next one.
      1. Replays: -Take at cap 320 in probe `mode <-Mode>`, r.VSync 1 and 0 alternating, -Repeat times each
         (1,0,1,0,...). Each run's fps= is the replay's own (trace rows over summed dt).
      2. Pacing at cap 30: standing still after the last replay, -PaceSeconds windows with r.VSync 1 and 0
         alternating, -Repeat times each; frame times from PresentMon (the game window is made topmost, so
         presents are direct flips PresentMon counts in full): median, p5/p95 and the share of frames more than
         2 ms off 33.3 ms.
    Medians and spreads per setting at the end. r.VSync changes at runtime only (console); the player's
    GameUserSettings.ini is compared before and after and the test fails if it changed. Restores r.VSync 1,
    mode full, cap 30.
#>
param([Parameter(Mandatory)] [string] $Take, [int] $Repeat = 3, [string] $Mode = 'replay actors=off', [int] $PaceSeconds = 4)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$presentMon = 'C:\Program Files (x86)\CapFrameX\PresentMon\PresentMon-2.2.0-x64.exe'
$stamp = Get-Date -Format yyyyMMdd_HHmmss
$outDir = Join-Path $RepoRoot "build\vsyncreplay\$stamp"
New-Item -ItemType Directory -Force $outDir | Out-Null
$summary = [Collections.Generic.List[string]]::new()
function Out-Line([string] $s) { $summary.Add($s); Write-Output $s }
function Probe([string] $command, [int] $timeout = 20) {
    $text = (@(& $probe -Command $command -Timeout $timeout -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim()
    [pscustomobject]@{ Ok = ($LASTEXITCODE -eq 0); Text = $text }
}
function Get-Median([double[]] $v) { $s = @($v | Sort-Object); if (-not $s.Count) { return $null }; if ($s.Count % 2) { $s[($s.Count - 1) / 2] } else { ($s[$s.Count / 2 - 1] + $s[$s.Count / 2]) / 2 } }
$qpcFreq = [Diagnostics.Stopwatch]::Frequency
function Get-QpcMs { [Diagnostics.Stopwatch]::GetTimestamp() * 1000.0 / $qpcFreq }

$game = @(Get-GameProcesses -Names 'Spyro-Win64-Shipping')[0]
if (-not $game) { Write-Output 'game not running'; exit 1 }
Out-Line "game: $($game.Id) $(try { $game.Path } catch { '?' })"
Out-Line "NVENC sessions: $(try { & nvidia-smi --query-gpu=encoder.stats.sessionCount --format=csv,noheader,nounits } catch { '?' })"
$userIni = Join-Path $env:LOCALAPPDATA 'Falcon\Saved\Config\WindowsNoEditor\GameUserSettings.ini'
$iniBefore = [IO.File]::ReadAllBytes($userIni)
Add-Type -Path (Join-Path $RepoRoot 'tools\GameWindow.cs') -ReferencedAssemblies System.Windows.Forms, System.Drawing
$hwnd = [GameWindow]::Find($game.Id)
$wasTopmost = [GameWindow]::IsTopmost($hwnd)
$null = [GameWindow]::SetTopmost($hwnd, $true)

$runs = @(); $pace = @(); $failed = $false
$csv = Join-Path $outDir 'presentmon.csv'
. "$PSScriptRoot\PresentMonSessions.ps1"; Clear-StalePresentMonSessions $presentMon
$session = "SpyroVsyncPace$PID"
$pm = $null
try {
    Out-Line "probe: $((Probe "mode $Mode").Text)"
    for ($i = 1; $i -le $Repeat; $i++) {
        foreach ($v in 1, 0) {
            $null = Probe "console r.VSync $v"
            $out = Probe "replay take=$Take cap=320" 300
            $fps = if ($out.Text -match 'fps=(\d+(\.\d+)?)') { [double]$Matches[1] } else { $null }
            if (-not $out.Ok -or -not $fps) { $failed = $true }
            $runs += [pscustomobject]@{ vsync = $v; run = $i; fps = $fps }
            Out-Line ("[{0:HH:mm:ss}] replay r.VSync {1} run {2}: fps={3}" -f (Get-Date), $v, $i, $fps)
        }
    }

    # Pacing at cap 30, standing where the last replay ended.
    $null = Probe 'cap 30'
    $pm = Start-Process -FilePath $presentMon -PassThru -WindowStyle Hidden -ArgumentList @('--process_id', $game.Id, '--timed', 200,
        '--terminate_after_timed', '--no_console_stats', '--qpc_time_ms', '--session_name', $session, '--stop_existing_session', '--output_file', "`"$csv`"")
    Start-Sleep -Seconds 2
    for ($i = 1; $i -le $Repeat; $i++) {
        foreach ($v in 1, 0) {
            $null = Probe "console r.VSync $v"
            Start-Sleep -Milliseconds 1500
            $q0 = Get-QpcMs; Start-Sleep -Seconds $PaceSeconds; $q1 = Get-QpcMs
            $pace += [pscustomobject]@{ vsync = $v; run = $i; q0 = $q0; q1 = $q1 }
        }
    }
} finally {
    $null = Probe 'console r.VSync 1'
    $null = Probe 'mode full'; $null = Probe 'cap 30'
    $null = [GameWindow]::SetTopmost($hwnd, $wasTopmost)
    if ($pm) {
        $null = Start-Process -FilePath $presentMon -ArgumentList @('--session_name', $session, '--terminate_existing_session') -WindowStyle Hidden -PassThru -Wait
        $null = $pm.WaitForExit(15000)
        if (-not $pm.HasExited) { Stop-Process -Id $pm.Id -Force -ErrorAction SilentlyContinue }
    }
    $iniNow = [IO.File]::ReadAllBytes($userIni)
    if ([Convert]::ToBase64String($iniNow) -ne [Convert]::ToBase64String($iniBefore)) {
        $vsBefore = ([Text.Encoding]::UTF8.GetString($iniBefore) -split "`n" | Where-Object { $_ -match '^bUseVSync=' }) -join ''
        $vsNow = ([Text.Encoding]::UTF8.GetString($iniNow) -split "`n" | Where-Object { $_ -match '^bUseVSync=' }) -join ''
        [IO.File]::WriteAllBytes($userIni, $iniBefore)
        Out-Line "FAILED: GameUserSettings.ini was written during the test (bUseVSync '$($vsBefore.Trim())' -> '$($vsNow.Trim())'); restored"
        $failed = $true
    } else { Out-Line 'GameUserSettings.ini unchanged' }
}

Out-Line ''
Out-Line "replays of $Take at cap 320, mode $Mode"
foreach ($v in 1, 0) {
    $f = @($runs | Where-Object { $_.vsync -eq $v -and $_.fps } | ForEach-Object { $_.fps })
    if ($f.Count) { Out-Line ("  r.VSync {0}: median {1:N1} fps, range {2:N1}-{3:N1} ({4})" -f $v, (Get-Median $f), ($f | Measure-Object -Minimum).Minimum, ($f | Measure-Object -Maximum).Maximum, ($f -join ', ')) }
}
$rows = if (Test-Path $csv) { @(Import-Csv $csv) } else { @() }
if ($rows.Count) {
    Out-Line "pacing at cap 30, standing ($PaceSeconds s windows)"
    foreach ($v in 1, 0) {
        $lines = foreach ($p in ($pace | Where-Object vsync -eq $v)) {
            $ft = @($rows | Where-Object { $t = [double]$_.CPUStartQPCTime; $t -ge $p.q0 -and $t -lt $p.q1 } | ForEach-Object { [double]$_.FrameTime } | Sort-Object)
            if (-not $ft.Count) { continue }
            $off = @($ft | Where-Object { [math]::Abs($_ - 33.333) -gt 2 }).Count / $ft.Count
            $mode = (@($rows | Where-Object { $t = [double]$_.CPUStartQPCTime; $t -ge $p.q0 -and $t -lt $p.q1 }) | Group-Object PresentMode | Sort-Object Count -Descending | Select-Object -First 1).Name
            '{0} frames, median {1:N2} ms, p5 {2:N2}, p95 {3:N2}, {4:P1} more than 2 ms off 33.3, {5}' -f $ft.Count, $ft[[int]($ft.Count / 2)], $ft[[int]($ft.Count * 0.05)], $ft[[int]($ft.Count * 0.95)], $off, $mode
        }
        foreach ($l in $lines) { Out-Line "  r.VSync $v`: $l" }
    }
}
[IO.File]::WriteAllLines((Join-Path $outDir 'summary.txt'), $summary)
Write-Output "summary: $outDir\summary.txt"
exit $(if ($failed) { 1 } else { 0 })
