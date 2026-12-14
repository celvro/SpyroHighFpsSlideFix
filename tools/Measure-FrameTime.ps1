<#
.SYNOPSIS
    Frame time of the running game, from PresentMon: average/median/p99 frame time, CPU busy/wait and GPU busy.

.DESCRIPTION
    Uses the PresentMon 2.x that CapFrameX installs (or -PresentMon). PresentMon needs admin or membership of the
    "Performance Log Users" group. CPUBusy close to the frame time with GPUBusy well below it means the game is
    CPU-bound; frames bunching at one value with CPUWait rising means a cap outside the game (the driver's).
    docs/findings/frame-rate-ceiling.md has the method and the 2026-11-19 numbers.

    PresentMon counts presents, not game frames, and in "Composed: Flip" (the main game's window covered by
    another window, or on a virtual desktop not shown) it misses half or more of them, so its FPS there is far
    too low while the game runs as fast as ever (2026-12-13). When the probe answers, the game's own frames over
    the same window (its frame counter, `ping`) are printed too, and a composed capture is flagged. A running
    NVENC session (NVIDIA Instant Replay recording the game costs ~4%) is flagged as well.

.EXAMPLE
    .\tools\Measure-FrameTime.ps1 -Seconds 8 -Label probe-on
#>
param(
    [int] $Seconds = 8,
    [string] $Label = 'run',
    [string] $OutDir = (Join-Path $PSScriptRoot '..\build\frametime'),
    [string] $PresentMon = 'C:\Program Files (x86)\CapFrameX\PresentMon\PresentMon-2.2.0-x64.exe'
)
$ErrorActionPreference = 'Stop'
if (-not (Test-Path $PresentMon)) { throw "PresentMon not found: $PresentMon (pass -PresentMon)" }
New-Item -ItemType Directory -Force $OutDir | Out-Null
$csv = Join-Path (Resolve-Path $OutDir) ('{0}_{1}.csv' -f $Label, (Get-Date -Format yyyyMMdd_HHmmss))
$args = @('--process_name', 'Spyro-Win64-Shipping.exe', '--timed', $Seconds, '--terminate_after_timed',
          '--no_console_stats', '--stop_existing_session', '--output_file', "`"$csv`"")
function Get-GameFrame {
    try {
        $out = (@(& (Join-Path $PSScriptRoot 'Invoke-Probe.ps1') -Command ping -Timeout 3 -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ')
        if ($LASTEXITCODE -eq 0 -and $out -match 'frame=(\d+)') { return [pscustomobject]@{ Frame = [int64]$Matches[1]; At = [Diagnostics.Stopwatch]::GetTimestamp() } }
    } catch { }
    $null
}
$p = Start-Process -FilePath $PresentMon -ArgumentList $args -PassThru -WindowStyle Hidden
Start-Sleep -Milliseconds 1500   # PresentMon's session takes about a second to start
$g0 = Get-GameFrame
Start-Sleep -Milliseconds ([math]::Max(1000, $Seconds * 1000 - 3000))
$g1 = Get-GameFrame
$null = $p.WaitForExit(($Seconds + 15) * 1000)
if (-not (Test-Path $csv)) { throw "PresentMon wrote no CSV (is the game running?)" }
$rows = @(Import-Csv $csv)
if ($rows.Count -lt 10) { throw "Only $($rows.Count) frames captured" }

function Get-Stat([string] $column) {
    $v = @($rows | ForEach-Object { [double]$_.$column } | Sort-Object)
    $avg = ($v | Measure-Object -Average).Average
    '{0} avg {1:N3} med {2:N3} p99 {3:N3}' -f $column, $avg, $v[[int]($v.Count / 2)], $v[[int]($v.Count * 0.99)]
}
$frame = ($rows | ForEach-Object { [double]$_.FrameTime } | Measure-Object -Average).Average
'{0}: {1} frames, {2:N1} FPS, {3}' -f $Label, $rows.Count, (1000 / $frame), (Get-Stat FrameTime)
'  {0} | {1}' -f (Get-Stat CPUBusy), (Get-Stat CPUWait)
'  {0} | {1}' -f (Get-Stat GPUBusy), (Get-Stat GPUWait)
'  present mode: {0}; csv {1}' -f (($rows | Group-Object PresentMode | ForEach-Object { "$($_.Name) x$($_.Count)" }) -join ', '), $csv
if ($g0 -and $g1 -and $g1.At -gt $g0.At) {
    $s = ($g1.At - $g0.At) / [Diagnostics.Stopwatch]::Frequency
    '  game frames (probe): {0:N1} FPS over {1:N1} s' -f (($g1.Frame - $g0.Frame) / $s), $s
}
if (@($rows | Where-Object { $_.PresentMode -like 'Composed: Flip*' }).Count -gt $rows.Count / 10) {
    '  WARNING: "Composed: Flip" presents: PresentMon misses many of them here, so its FPS is too low; trust the game frames'
}
try {
    $enc = (& nvidia-smi --query-gpu=encoder.stats.sessionCount --format=csv,noheader,nounits 2>$null | Select-Object -First 1)
    if ($enc -and [int]$enc -gt 0) { "  WARNING: $enc NVENC session(s) running (NVIDIA Instant Replay or another recorder), ~4% slower" }
} catch { }
