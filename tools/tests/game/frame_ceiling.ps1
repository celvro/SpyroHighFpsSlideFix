<#
.SYNOPSIS
    Game test (tools\Request-GameTest.ps1 -Level LS213): how fast the game runs uncapped with the probe in
    each of its modes (lib/mode.lua: full, replay, off), standing still and during a level replay, with
    and without the fix mod, plus one PROFILE pass for where the probe's time goes.

.DESCRIPTION
    Phase A, as deployed (fix mod on, probe MODE full): idle at the level start, rounds of full / replay /
    off, PresentMon each; then the same replay take in full and replay mode, alternated.
    Phase B, the fix mod disabled (restart): the same idle rounds and one replay per mode. Probe "off" with
    the fix mod off is the nearest this harness gets to no mods at all: UE4SS stays loaded, since nothing
    else gets from the title screen into a level unattended.
    Phase C, the probe's PROFILE on (restart): idle in full and replay mode, one replay in each; the
    profile lines from UE4SS.log are printed.
    Phase D: a last restart that puts back what A-C changed in the deployed mods.

    A replay's own framerate comes from its trace (rows over summed dt), PresentMon's from the frames it
    saw in a window that starts once the replay is playing. docs/findings/frame-rate-ceiling.md.
#>
param(
    [string] $Take = 'LS213_20261119_151147', # Zephyr, 39 s
    [int] $IdleSeconds = 6,
    [int] $IdleRounds = 3,
    [int] $ReplayDelay = 8,    # seconds from the replay command to the PresentMon window (reload + settle)
    [int] $ReplayWindow = 25
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$tools = Resolve-Path "$PSScriptRoot\..\.."
$probe = Join-Path $tools 'Invoke-Probe.ps1'
$measure = Join-Path $tools 'Measure-FrameTime.ps1'
$modsDir = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\Mods'
$fixEnabled = Join-Path $modsDir 'HighFpsSlidingAndJumpFix\enabled.txt'
$fixEnabledOff = "$fixEnabled.off"
$probeConfig = Join-Path $modsDir 'SpyroFpsProbe\Scripts\config.lua'
$ue4ssLog = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'

function P([string] $command, [int] $timeout = 60) {
    $out = & $probe $command -Timeout $timeout 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { Write-Host "  probe '$command' -> exit $LASTEXITCODE $($out.Trim())" }
    return $out
}

# PresentMon now and then writes no CSV for a window that starts right after the last one ended (its
# trace session not yet gone): wait and try once more, and never let one window end the run.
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

# Back to a known idle spot: the replay take's start, after a sublevel reload (PageUp), then wait for
# Spyro to stand still on the ground.
function Settle([string] $why) {
    $null = P 'cap 0'
    $null = P 'replay-reset' 180
    $deadline = (Get-Date).AddSeconds(60)
    do {
        Start-Sleep -Seconds 2
        $s = P 'state'
    } while ((Get-Date) -lt $deadline -and $s -notmatch 'speed=0\.0 vz=0\.0 mode=Walking')
    Start-Sleep -Seconds 3
    Write-Output "  settled ($why): $($s.Trim())"
}

function Get-TraceFps([string] $path) {
    if (-not $path -or -not (Test-Path -LiteralPath $path)) { return "trace not found ($path)" }
    $dts = New-Object System.Collections.Generic.List[double]
    foreach ($line in [IO.File]::ReadLines($path)) {
        if ($line -notmatch '^\d') { continue }
        $f = $line.Split(',')
        $dt = 0.0
        if ([double]::TryParse($f[1], [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref] $dt) -and $dt -gt 0) {
            $dts.Add($dt)
        }
    }
    if ($dts.Count -lt 10) { return "trace has $($dts.Count) rows" }
    $sum = ($dts | Measure-Object -Sum).Sum
    $sorted = $dts | Sort-Object
    $med = $sorted[[int]($sorted.Count / 2)]
    $p99 = $sorted[[int]($sorted.Count * 0.99)]
    '{0} frames, {1:N1} FPS avg, median {2:N0} FPS, 1% low {3:N0} FPS' -f $dts.Count, ($dts.Count / $sum), (1 / $med), (1 / $p99)
}

function Replay([string] $label) {
    $job = Start-Job -ScriptBlock {
        param($measure, $delay, $window, $label)
        Start-Sleep -Seconds $delay
        try { & $measure -Seconds $window -Label $label 2>&1 | Out-String } catch { "PresentMon window failed: $_" }
    } -ArgumentList $measure, $ReplayDelay, $ReplayWindow, $label
    $answer = P "replay take=$Take cap=0" 240
    $pm = Receive-Job $job -Wait -AutoRemoveJob | Out-String
    $trace = if ($answer -match 'trace=(\S+)') { $Matches[1] } else { $null }
    Write-Output "[$label] $($answer.Trim())"
    Write-Output "  trace: $(Get-TraceFps $trace)"
    Write-Output ("  " + $pm.Trim())
}

function IdleRounds([string] $phase, [string[]] $modes) {
    Settle $phase
    for ($i = 1; $i -le $IdleRounds; $i++) {
        foreach ($m in $modes) {
            $null = P "mode $m"
            Start-Sleep -Seconds 1
            Measure-Window "$phase-idle-$m-$i" $IdleSeconds
        }
    }
    $null = P 'mode full'
}

function Restart-With([scriptblock] $whileClosed, [string] $why) {
    Write-Output "--- restart: $why"
    $null = P 'mode full'
    & (Join-Path $tools 'Restart-Game.ps1') -WhileClosed $whileClosed 2>&1 | Select-Object -Last 3 | ForEach-Object { "  $_" }
    $state = P 'state' 180
    Write-Output "  $($state.Trim())"
}

$restoreNeeded = $false
try {
    Write-Output "=== A: fix mod on, PROFILE off"
    Write-Output (P 'state').Trim()
    IdleRounds 'A' @('full', 'replay', 'off')
    foreach ($m in @('full', 'replay', 'full', 'replay')) {
        $null = P "mode $m"
        Replay "A-replay-$m"
    }
    $null = P 'mode full'

    Write-Output "=== B: fix mod off, PROFILE off"
    $restoreNeeded = $true
    Restart-With ([scriptblock]::Create("Move-Item -LiteralPath '$fixEnabled' -Destination '$fixEnabledOff' -Force")) 'fix mod disabled'
    IdleRounds 'B' @('full', 'replay', 'off')
    foreach ($m in @('full', 'replay')) {
        $null = P "mode $m"
        Replay "B-replay-$m"
    }
    $null = P 'mode full'

    Write-Output "=== C: fix mod on, probe PROFILE on"
    $logStart = 0
    Restart-With ([scriptblock]::Create(@"
Move-Item -LiteralPath '$fixEnabledOff' -Destination '$fixEnabled' -Force
`$c = [IO.File]::ReadAllText('$probeConfig') -replace 'PROFILE = false,', 'PROFILE = true,'
[IO.File]::WriteAllText('$probeConfig', `$c, [Text.UTF8Encoding]::new(`$false))
"@)) 'probe PROFILE on'
    $logStart = @(Get-Content -LiteralPath $ue4ssLog).Count
    Settle "C"
    foreach ($m in @('full', 'replay')) {
        $null = P "mode $m"
        $null = P "eval return 'idle $m'"
        Measure-Window "C-idle-$m" 22
    }
    foreach ($m in @('full', 'replay')) {
        $null = P "mode $m"
        $null = P "eval return 'replay $m'"
        Replay "C-replay-$m"
    }
    $null = P 'mode full'
    Write-Output "--- profile lines (UE4SS.log; 'cmd' lines mark the phases)"
    Get-Content -LiteralPath $ue4ssLog | Select-Object -Skip $logStart |
        Where-Object { $_ -match 'profile|SpyroFpsProbe\].*cmd .*(mode|eval|replay)' } | ForEach-Object { "  $_" }
}
finally {
    if ($restoreNeeded) {
        Restart-With ([scriptblock]::Create(@"
if (Test-Path -LiteralPath '$fixEnabledOff') { Move-Item -LiteralPath '$fixEnabledOff' -Destination '$fixEnabled' -Force }
`$c = [IO.File]::ReadAllText('$probeConfig') -replace 'PROFILE = true,', 'PROFILE = false,'
[IO.File]::WriteAllText('$probeConfig', `$c, [Text.UTF8Encoding]::new(`$false))
"@)) 'restore: fix mod on, PROFILE off'
    }
}
exit 0
