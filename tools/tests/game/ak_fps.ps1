<#
.SYNOPSIS
    Game-test script (queue it -Exclusive -Main -Level <the take's level>): what the probe's test-only Wwise switch
    (`ak=off`, lib/akmute.lua) buys a high-cap replay. Replays one take -Runs times each way at -Cap, alternating
    (off, on, on, off, ...), all in `mode replay actors=off`, and prints the FPS each run reached.
#>
param([Parameter(Mandatory)] [string] $Take, [int] $Cap = 320, [int] $Runs = 3)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
function Say([string] $s) { Write-Output ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $s) }
function Probe([string] $command, [int] $timeout = 30) {
    $text = (@(& $probe -Command $command -Timeout $timeout -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim()
    [pscustomobject]@{ Ok = ($LASTEXITCODE -eq 0); Text = $text }
}
$res = @{ off = @(); on = @() }
$failed = $null
try {
    $order = for ($i = 0; $i -lt $Runs; $i++) { if ($i % 2) { 'on', 'off' } else { 'off', 'on' } }
    foreach ($ak in $order) {
        $m = Probe "mode replay actors=off ak=$ak"
        $r = Probe "replay take=$Take cap=$Cap" 240
        $fps = if ($r.Text -match 'fps=([\d.]+)') { [double]$Matches[1] } else { $null }
        Say ("ak={0}: {1} | {2}" -f $ak, $m.Text, $r.Text)
        if ($r.Ok -and $fps) { $res[$ak] += $fps }
    }
} catch { $failed = "$_"; Say "FAILED: $_" } finally {
    $null = Probe 'mode full ak=on'; $null = Probe 'cap 30'
}
foreach ($k in 'on', 'off') { Say ("Wwise ticks {0}: {1} FPS (runs {2})" -f $(if ($k -eq 'on') { 'on ' } else { 'off' }), $(if ($res[$k]) { '{0:N1}' -f ($res[$k] | Measure-Object -Average).Average } else { '-' }), ($res[$k] -join ', ')) }
if ($failed -or -not $res.on -or -not $res.off) { exit 1 }
