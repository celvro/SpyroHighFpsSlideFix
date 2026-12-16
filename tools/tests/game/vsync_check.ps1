<#
.SYNOPSIS
    Game-test script (queue -Exclusive -Main -Level LS102, once as is and once with -VSync on): does the vsync state the
    coordinator set hold for the whole test? Exit 1 when a window has under 95% of presents at the expected SyncInterval.
.DESCRIPTION
    PresentMon's SyncInterval follows r.VSync in this game, so it reads the cvar from outside. Windows:
      delivered, cap320, cap0   as the coordinator left it, then the probe's caps
      applysettings             after GameUserSettings ApplyNonResolutionSettings, as the game's menu calls it
      travel <lvl>              after travelling to -TravelTo, then back to -Back
      replay                    after a cap-320 replay of -Take
    -Set off|on sets r.VSync itself first, for a coordinator without the vsync setting.
#>
param([string] $Take = 'LS102_20261116_223337', [string] $TravelTo = 'LS103', [string] $Back = 'LS102', [double] $Seconds = 3, [double] $Settle = 1.5,
      [ValidateSet('', 'on', 'off')] [string] $Set = '')
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$presentMon = 'C:\Program Files (x86)\CapFrameX\PresentMon\PresentMon-2.2.0-x64.exe'
$outDir = Join-Path $RepoRoot "build\vsynccheck\$(Get-Date -Format yyyyMMdd_HHmmss)"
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

$want = if ($Set) { $Set } elseif ($env:SPYRO_GAMETEST_VSYNC) { $env:SPYRO_GAMETEST_VSYNC } else { 'on' }
$expect = if ($want -eq 'on') { 1 } else { 0 }
$game = @(Get-GameProcesses -Names 'Spyro-Win64-Shipping')[0]
if (-not $game) { Write-Output 'game not running'; exit 1 }
Out-Line "game $($game.Id), started $($game.StartTime.ToString('HH:mm:ss')); coordinator vsync: $(if ($env:SPYRO_GAMETEST_VSYNC) { $env:SPYRO_GAMETEST_VSYNC } else { '(not set: an older coordinator)' })$(if ($Set) { "; -Set $Set" }), so SyncInterval $expect expected"
if ($Set) { Out-Line "set by this script: $((Probe "console r.VSync $expect").Text)" }
Add-Type -Path (Join-Path $RepoRoot 'tools\GameWindow.cs') -ReferencedAssemblies System.Windows.Forms, System.Drawing
$hwnd = [GameWindow]::Find($game.Id)
$wasTopmost = [GameWindow]::IsTopmost($hwnd)
$null = [GameWindow]::SetTopmost($hwnd, $true)

$csv = Join-Path $outDir 'presentmon.csv'
. "$PSScriptRoot\PresentMonSessions.ps1"; Clear-StalePresentMonSessions $presentMon
$session = "SpyroVsyncCheck$PID"
$windows = [Collections.Generic.List[object]]::new()
function Measure-Window([string] $name) {
    Start-Sleep -Milliseconds ([int]($Settle * 1000))
    $f0 = Get-Frame; $q0 = Get-QpcMs
    Start-Sleep -Milliseconds ([int]($Seconds * 1000))
    $f1 = Get-Frame; $q1 = Get-QpcMs
    $read = ((Probe "eval local ok, v = pcall(function() return require('UEHelpers').GetKismetSystemLibrary():GetConsoleVariableIntValue(pc, 'r.VSync') end) return ok and v or '?'").Text) -replace '^ok:\s*', ''
    $windows.Add([pscustomobject]@{ name = $name; q0 = $q0; q1 = $q1; read = $read; fps = $(if ($f0 -ne $null -and $f1 -ne $null) { 1000 * ($f1 - $f0) / ($q1 - $q0) } else { $null }) })
    Write-Output ("[{0:HH:mm:ss}] {1} measured" -f (Get-Date), $name)
}
# Other processes' CPU (% of the machine) since a snapshot: what shared the machine with the test.
function Get-CpuTimes { $h = @{}; foreach ($p in Get-Process) { if ($p.CPU) { $h[$p.Id] = @{ n = $p.ProcessName; c = $p.CPU } } }; $h }
function Format-Others($before, [double] $secs) {
    $now = Get-CpuTimes; $cores = [Environment]::ProcessorCount
    $use = foreach ($id in $now.Keys) { if ($id -eq $game.Id -or -not $before.ContainsKey($id)) { continue }; [pscustomobject]@{ n = $now[$id].n; pct = 100 * ($now[$id].c - $before[$id].c) / $secs / $cores } }
    '{0:N1}% (top: {1})' -f ($use | Measure-Object pct -Sum).Sum, (($use | Sort-Object pct -Descending | Select-Object -First 5 | ForEach-Object { '{0} {1:N1}' -f $_.n, $_.pct }) -join ', ')
}
$gus = '(function() local cdo = StaticFindObject("/Script/Engine.Default__GameUserSettings"); return cdo:GetGameUserSettings() end)()'
$pm = $null
try {
    $pm = Start-Process -FilePath $presentMon -PassThru -WindowStyle Hidden -ArgumentList @('--process_id', $game.Id, '--timed', 300,
        '--terminate_after_timed', '--no_console_stats', '--qpc_time_ms', '--session_name', $session, '--stop_existing_session', '--output_file', "`"$csv`"")
    # PresentMon can take a while to deliver its first rows on a busy machine: wait for them (up to 20 s).
    $until = (Get-Date).AddSeconds(20)
    while ((Get-Date) -lt $until -and -not ((Test-Path $csv) -and (Get-Item $csv).Length -gt 4096)) { Start-Sleep -Milliseconds 500 }
    Out-Line "PresentMon rows flowing: $((Test-Path $csv) -and (Get-Item $csv).Length -gt 4096)"
    $cpu0 = Get-CpuTimes; $t0 = Get-Date
    $null = Probe 'mode off'
    $null = Probe 'cap 0'
    Measure-Window 'delivered'
    $null = Probe 'cap 320'; Measure-Window 'cap320'
    $null = Probe 'cap 0'; Measure-Window 'cap0'
    $r = Probe "eval (function() local g = $gus; g:ApplyNonResolutionSettings(); return tostring(g:IsVSyncEnabled()) end)()"
    Out-Line "ApplyNonResolutionSettings: $($r.Text) (the game setting, bUseVSync)"
    Measure-Window 'applysettings'
    foreach ($to in $TravelTo, $Back) {
        $null = Probe 'mode full'   # travel runs in the probe's tick, which `mode off` stops
        $r = Probe "travel $to" 120
        $s = Probe "settle level=$to quiet=1.5 timeout=60" 75
        Out-Line "travel $to`: $($r.Text) / $($s.Text)"
        $null = Probe 'mode off'; $null = Probe 'cap 0'
        Measure-Window "travel $to"
    }
    $null = Probe 'mode replay actors=off'
    $r = Probe "replay take=$Take cap=320" 300
    Out-Line "replay: $(if ($r.Text -match 'fps=\S+') { $Matches[0] } else { $r.Text })"
    $null = Probe 'mode off'; $null = Probe 'cap 0'
    Measure-Window 'replay'
} finally {
    if ($cpu0) { Out-Line "others' CPU over the run: $(Format-Others $cpu0 ((Get-Date) - $t0).TotalSeconds)" }
    $null = Probe 'mode full'; $null = Probe 'cap 30'
    $null = [GameWindow]::SetTopmost($hwnd, $wasTopmost)
    if ($pm) {
        $null = Start-Process -FilePath $presentMon -ArgumentList @('--session_name', $session, '--terminate_existing_session') -WindowStyle Hidden -PassThru -Wait
        $null = $pm.WaitForExit(15000)
        if (-not $pm.HasExited) { Stop-Process -Id $pm.Id -Force -ErrorAction SilentlyContinue }
    }
}

$rows = if (Test-Path $csv) { @(Import-Csv $csv) } else { @() }
$bad = 0
Out-Line ''
Out-Line ('| window | game FPS | PresentMon FPS | presents at SyncInterval {0} | r.VSync reads | present mode |' -f $expect)
Out-Line '|---|---|---|---|---|---|'
foreach ($w in $windows) {
    $in = @($rows | Where-Object { $t = [double]$_.CPUStartQPCTime; $t -ge $w.q0 -and $t -lt $w.q1 })
    $share = if ($in.Count) { @($in | Where-Object { [int]$_.SyncInterval -eq $expect }).Count / $in.Count } else { 0 }
    $ftSum = 0.0; foreach ($r in $in) { $ftSum += [double]$r.FrameTime }
    $pmFps = if ($ftSum -gt 0) { 1000 * $in.Count / $ftSum } else { 0 }
    $mode = ($in | Group-Object PresentMode | Sort-Object Count -Descending | Select-Object -First 1).Name
    $readOk = $w.read -eq "$expect"
    if (($in.Count -and $share -lt 0.95) -or (-not $in.Count -and -not $readOk) -or ($w.read -match '^\d+$' -and -not $readOk)) { $bad++ }
    Out-Line ('| {0} | {1:N1} | {2:N1} | {3:P0} of {4} | {6} | {5} |' -f $w.name, $w.fps, $pmFps, $share, $in.Count, $mode, $w.read)
}
$all = @($rows | Group-Object SyncInterval | ForEach-Object { "SyncInterval $($_.Name): $($_.Count)" }) -join ', '
Out-Line "whole run, every present PresentMon saw: $all"
Out-Line $(if ($bad) { "FAILED: $bad window(s) not at r.VSync / SyncInterval $expect" } else { "vsync held at $expect in every window (r.VSync read back, and SyncInterval where PresentMon saw presents)" })
[IO.File]::WriteAllLines((Join-Path $outDir 'summary.txt'), $summary)
Write-Output "summary: $outDir\summary.txt"
exit $(if ($bad) { 1 } else { 0 })
