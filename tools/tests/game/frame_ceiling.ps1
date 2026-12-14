<#
.SYNOPSIS
    Game test (tools\Request-GameTest.ps1 -Level LS213): how fast the game runs uncapped with the probe in
    each of its modes (lib/mode.lua: full, replay, off), standing still and during a level replay.

.DESCRIPTION
    One launch, no restart (a test that closes the game is reported as a crash by the coordinator, so a
    load-time change such as the fix mod off or the probe's PROFILE on is a separate request, made with
    that change in the checkout):
      1. Settle: reset to the take's start (replay-reset) and wait for Spyro to stand still, uncapped.
      2. Idle rounds: for each of -IdleModes, a PresentMon window (tools\Measure-FrameTime.ps1).
      3. Replays: the take once per entry of -ReplayModes, in that order. Each run's framerate comes from
         its own trace (rows over summed dt), so it needs no PresentMon.
      4. With -ProfileLines: the probe's "profile" lines from UE4SS.log (its PROFILE must be on in the
         deployed config), with the cmd lines that mark which phase each window belongs to.

    PresentMon misses some windows here (no CSV); a miss is retried once and never ends the run. Note each
    window's present mode: in "Composed: Flip" (the game window covered, or its virtual desktop not shown)
    PresentMon misses half or more of the presents, so its FPS is far too low although the game runs as fast;
    Measure-FrameTime.ps1 prints the game's own frames beside it. docs/findings/frame-rate-ceiling.md, 2026-12-13.
#>
param(
    [string] $Take = 'LS213_20261119_151147', # Zephyr, 39 s
    [string] $IdleModes = 'full,replay,off,full,replay,off,full,replay,off',
    [int] $IdleSeconds = 6,
    [string] $ReplayModes = 'full,replay,replay+noactors,full,replay,replay+noactors',
    [string] $EvalFile, # Lua run once through `eval` after settling (lines starting with -- dropped)
    [switch] $ProfileLines
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$tools = Resolve-Path "$PSScriptRoot\..\.."
$probe = Join-Path $tools 'Invoke-Probe.ps1'
$measure = Join-Path $tools 'Measure-FrameTime.ps1'
$ue4ssLog = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'

function P([string] $command, [int] $timeout = 60) {
    $out = & $probe $command -Timeout $timeout 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { Write-Host "  probe '$command' -> exit $LASTEXITCODE $($out.Trim())" }
    return $out
}

function Measure-Window([string] $label, [int] $seconds) {
    for ($try = 1; $try -le 2; $try++) {
        try {
            $lines = & $measure -Seconds $seconds -Label $label 2>&1 | Out-String
            Write-Output ($lines.TrimEnd())
            return
        } catch {
            Write-Output "  ${label}: try $try failed: $_"
            Start-Sleep -Seconds 3
        }
    }
}

function Settle {
    $null = P 'cap 0'
    $null = P 'replay-reset' 180
    $deadline = (Get-Date).AddSeconds(60)
    do {
        Start-Sleep -Seconds 2
        $s = P 'state'
    } while ((Get-Date) -lt $deadline -and $s -notmatch 'speed=0\.0 vz=0\.0 mode=Walking')
    Start-Sleep -Seconds 3
    Write-Output "settled: $($s.Trim())"
}

function Get-TraceFps([string] $path) {
    if (-not $path -or -not (Test-Path -LiteralPath $path)) { return "trace not found ($path)" }
    $dts = New-Object System.Collections.Generic.List[double]
    foreach ($line in [IO.File]::ReadLines($path)) {
        if ($line -notmatch '^\d') { continue }
        $dt = 0.0
        if ([double]::TryParse($line.Split(',')[1], [Globalization.NumberStyles]::Float,
                [Globalization.CultureInfo]::InvariantCulture, [ref] $dt) -and $dt -gt 0) { $dts.Add($dt) }
    }
    if ($dts.Count -lt 10) { return "trace has $($dts.Count) rows" }
    $sum = ($dts | Measure-Object -Sum).Sum
    $sorted = $dts | Sort-Object
    '{0} frames, {1:N1} FPS avg, median {2:N0}, 1% low {3:N0}, worst {4:N1} ms' -f $dts.Count, ($dts.Count / $sum),
        (1 / $sorted[[int]($sorted.Count / 2)]), (1 / $sorted[[int]($sorted.Count * 0.99)]), ($sorted[-1] * 1000)
}

$logStart = if (Test-Path $ue4ssLog) { @(Get-Content -LiteralPath $ue4ssLog).Count } else { 0 }
Write-Output (P 'state').Trim()
Settle
if ($EvalFile) {
    $code = (Get-Content -LiteralPath $EvalFile | Where-Object { $_ -notmatch "^\s*--" }) -join " "
    Write-Output "eval ${EvalFile}: $((P "eval $code").Trim())"
}
$i = 0
foreach ($m in ($IdleModes -split ',' | Where-Object { $_ })) {
    $i++
    $null = P "mode $m"
    $null = P "eval return 'idle $m $i'"
    Start-Sleep -Seconds 1
    Measure-Window "idle-$m-$i" $IdleSeconds
}
$null = P 'mode full'
$i = 0
foreach ($m in ($ReplayModes -split ',' | Where-Object { $_ })) {
    $i++
    # "replay+noactors": that mode with the other characters untraced (REPLAY_ACTORS off for the run)
    $modeName, $actors = if ($m -match "^(\w+)\+noactors$") { $Matches[1], "off" } else { $m, "on" }
    Write-Output "  $((P "mode $modeName actors=$actors").Trim())"
    $null = P "eval return 'replay $m $i'"
    $answer = P "replay take=$Take cap=0" 240
    $trace = if ($answer -match 'trace=(.+?\.csv)') { $Matches[1] } else { $null }
    Write-Output "[replay-$m-$i] $(($answer.Trim() -split "`n")[-1])"
    Write-Output "  trace: $(Get-TraceFps $trace)"
}
$null = P "mode full actors=on"
if ($ProfileLines) {
    Write-Output "--- profile lines (UE4SS.log; the eval lines mark the phases)"
    Get-Content -LiteralPath $ue4ssLog | Select-Object -Skip $logStart |
        Where-Object { $_ -match 'profile|cmd .*(idle|replay) (full|replay|off)\S* \d' } | ForEach-Object { "  $_" }
}
exit 0
