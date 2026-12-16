# Fact-finding: the streamed sublevels and Spyro's position each second while Home resets a Spyro 3 hub. Queue: -Level LS319 -Timeout 240
param([string] $Spot = '-1810.7 541.5 260', [double] $Yaw = -90, [int] $Seconds = 30)
$ErrorActionPreference = 'Continue'
$root = Join-Path $PSScriptRoot '..\..'
$probe = Join-Path $root 'Invoke-Probe.ps1'
. (Join-Path $root 'Config.ps1')
function P([string] $c, [int] $t = 30) { "> $c"; & $probe $c -Timeout $t }
$streams = "eval require('tools.worldexp').streams()"

P 'state'
if ($Spot) { P "teleport $Spot yaw=$Yaw rel"; Start-Sleep 2 }
P $streams
"> replay-record start (async)"
& $probe 'replay-record start' -Async
$end = (Get-Date).AddSeconds($Seconds)
while ((Get-Date) -lt $end) {
    & $probe $streams -Timeout 10
    Start-Sleep -Milliseconds 700
}
P 'replay-record stop' 30
P $streams
"===== UE4SS.log reset lines"
Select-String -Path (Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log') -Pattern 'reload:|replay: (level reset|resetting|RECORDING|take )|camlevel|error' |
    Select-Object -Last 30 | ForEach-Object { $_.Line }
exit 0
