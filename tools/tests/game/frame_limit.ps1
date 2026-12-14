<#
.SYNOPSIS
    Game-test script (queue -Exclusive, -Level <a level>): is the game holding itself at the player's frame rate
    limit (GameUserSettings FrameRateLimit, 320 here) even with the probe's `cap 0` (t.MaxFPS 0)?

.DESCRIPTION
    os_time.ps1 found the game thread spinning in a QueryPerformanceCounter + SleepEx(0) loop (UE4's max-tick-rate
    wait) at cap 0, and level_fps.ps1 found every level presenting at 301-320 FPS, never above. This switches the
    candidates live, standing still with the probe in `mode off`, and measures each for -Seconds:
      as-is        what a test gets now (cap 0)
      maxfps1000   t.MaxFPS 1000
      limit0       GameUserSettings SetFrameRateLimit(0) + ApplyNonResolutionSettings (not saved)
      limit320     the same back to 320
      limit0-vs0   limit 0 again, and r.VSync 0
    Per step: the game's own FPS (probe frame counter), PresentMon FPS, the share of frames within 0.03 ms of the
    limit's frame time (1000/320 = 3.125 ms), and the game thread's CPU per frame.
    The player's settings are read first and put back at the end (limit, vsync, cap 30, mode full); the user
    config folder's GameUserSettings.ini is copied first and restored if anything wrote to it.
#>
param([int] $Seconds = 5, [double] $Settle = 2)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$presentMon = 'C:\Program Files (x86)\CapFrameX\PresentMon\PresentMon-2.2.0-x64.exe'
$stamp = Get-Date -Format yyyyMMdd_HHmmss
$outDir = Join-Path $RepoRoot "build\framelimit\$stamp"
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

$game = @(Get-GameProcesses -Names 'Spyro-Win64-Shipping')[0]
if (-not $game) { Write-Output 'game not running'; exit 1 }
$mainThread = ($game.Threads | Sort-Object { try { $_.StartTime } catch { [datetime]::MaxValue } } | Select-Object -First 1).Id
function Get-GtMs { $game.Refresh(); ($game.Threads | Where-Object Id -eq $mainThread).TotalProcessorTime.TotalMilliseconds }

$userIni = Join-Path $env:LOCALAPPDATA 'Falcon\Saved\Config\WindowsNoEditor\GameUserSettings.ini'
$iniBefore = if (Test-Path $userIni) { [IO.File]::ReadAllBytes($userIni) } else { $null }

# Lua: the GameUserSettings object (through the CDO's static getter; the CDO always exists, so no lookup misses).
$gus = '(function() local cdo = StaticFindObject("/Script/Engine.Default__GameUserSettings"); return cdo:GetGameUserSettings() end)()'
function Gus([string] $call) { Probe "eval (function() local g = $gus; return $call end)()" }

$csv = Join-Path $outDir 'presentmon.csv'
$session = "SpyroFrameLimit$PID"
$pm = Start-Process -FilePath $presentMon -PassThru -WindowStyle Hidden -ArgumentList @('--process_id', $game.Id, '--timed', 300,
    '--terminate_after_timed', '--no_console_stats', '--qpc_time_ms', '--session_name', $session, '--stop_existing_session', '--output_file', "`"$csv`"")
$marks = @()
$limit0 = $null; $vsync0 = $null
try {
    Out-Line "probe: $((Probe 'mode off').Text)"
    Out-Line "probe: $((Probe 'cap 0').Text)"
    $r = Gus 'g:GetFullName(), g:GetFrameRateLimit(), g:IsVSyncEnabled()'
    Out-Line "GameUserSettings: $($r.Text)"
    if ($r.Text -match ',\s*([\d.]+),\s*(true|false)') { $limit0 = [double]$Matches[1]; $vsync0 = $Matches[2] -eq 'true' }
    Start-Sleep -Seconds 2

    $steps = [ordered]@{
        'as-is'      = @()
        'maxfps1000' = @('console t.MaxFPS 1000')
        'limit0'     = @('console t.MaxFPS 0', 'GUS g:SetFrameRateLimit(0); g:ApplyNonResolutionSettings(); return g:GetFrameRateLimit()')
        'limit320'   = @('GUS g:SetFrameRateLimit(320); g:ApplyNonResolutionSettings(); return g:GetFrameRateLimit()')
        'limit0-vs0' = @('GUS g:SetFrameRateLimit(0); g:SetVSyncEnabled(false); g:ApplyNonResolutionSettings(); return g:GetFrameRateLimit(), g:IsVSyncEnabled()', 'console r.VSync 0')
    }
    foreach ($name in $steps.Keys) {
        foreach ($c in $steps[$name]) {
            $res = if ($c -like 'GUS *') { Probe "eval (function() local g = $gus; $($c.Substring(4)) end)()" } else { Probe $c }
            Out-Line ("  {0}: {1} -> {2}" -f $name, $c, $res.Text)
        }
        Start-Sleep -Milliseconds ([int]($Settle * 1000))
        $g0 = Get-GtMs; $q0 = Get-QpcMs; $f0 = Get-Frame; $p0 = Get-QpcMs
        Start-Sleep -Seconds $Seconds
        $f1 = Get-Frame; $p1 = Get-QpcMs; $q1 = Get-QpcMs; $g1 = Get-GtMs
        $fps = if ($null -ne $f0 -and $null -ne $f1) { 1000 * ($f1 - $f0) / ($p1 - $p0) } else { $null }
        $marks += [pscustomobject]@{ step = $name; q0 = $q0; q1 = $q1; fps = $fps; gtMs = $(if ($fps) { ($g1 - $g0) / ($fps * ($q1 - $q0) / 1000) }) }
        Out-Line ("[{0:HH:mm:ss}] {1}: {2:N1} game FPS" -f (Get-Date), $name, $fps)
    }
} finally {
    if ($null -ne $limit0) {
        $v = if ($vsync0) { 'true' } else { 'false' }
        $r = Probe "eval (function() local g = $gus; g:SetFrameRateLimit($limit0); g:SetVSyncEnabled($v); g:ApplyNonResolutionSettings(); return g:GetFrameRateLimit(), g:IsVSyncEnabled() end)()"
        Out-Line "restored GameUserSettings: $($r.Text)"
        $null = Probe "console r.VSync $(if ($vsync0) { 1 } else { 0 })"
    }
    $null = Probe 'cap 30'; $null = Probe 'mode full'
    $null = Start-Process -FilePath $presentMon -ArgumentList @('--session_name', $session, '--terminate_existing_session') -WindowStyle Hidden -PassThru -Wait
    $null = $pm.WaitForExit(15000)
    if (-not $pm.HasExited) { Stop-Process -Id $pm.Id -Force -ErrorAction SilentlyContinue }
    if ($iniBefore) {
        $iniNow = [IO.File]::ReadAllBytes($userIni)
        if ([Convert]::ToBase64String($iniNow) -ne [Convert]::ToBase64String($iniBefore)) {
            [IO.File]::WriteAllBytes($userIni, $iniBefore); Out-Line 'GameUserSettings.ini had been written during the test: restored'
        } else { Out-Line 'GameUserSettings.ini unchanged' }
    }
}

$rows = if (Test-Path $csv) { @(Import-Csv $csv) } else { @() }
Out-Line ''
Out-Line '| step | game FPS | PresentMon FPS | frames at 3.10-3.15 ms | game thread ms a frame | GPUBusy | present mode |'
Out-Line '|---|---|---|---|---|---|---|'
foreach ($m in $marks) {
    $w = @($rows | Where-Object { $t = [double]$_.CPUStartQPCTime; $t -ge $m.q0 -and $t -lt $m.q1 })
    $ft = @($w | ForEach-Object { [double]$_.FrameTime })
    $pmFps = if ($ft.Count) { 1000 * $ft.Count / ($ft | Measure-Object -Sum).Sum } else { $null }
    $at = if ($ft.Count) { @($ft | Where-Object { $_ -ge 3.095 -and $_ -le 3.155 }).Count / $ft.Count } else { $null }
    $gpu = @($w | ForEach-Object { if ($_.GPUBusy -ne 'NA') { [double]$_.GPUBusy } }) | Measure-Object -Average
    $mode = ($w | Group-Object PresentMode | Sort-Object Count -Descending | Select-Object -First 1).Name
    Out-Line ('| {0} | {1:N1} | {2:N1} | {3:P0} | {4:N2} | {5:N2} | {6} |' -f $m.step, $m.fps, $pmFps, $at, $m.gtMs, $gpu.Average, $mode)
}
[IO.File]::WriteAllLines((Join-Path $outDir 'summary.txt'), $summary)
Write-Output "summary: $outDir\summary.txt"
