# The fix mod's frame cost uncapped, standing and then replaying -Take, from its own profile lines. Exclusive.
# Queue it from a checkout whose config has PROFILE (and GC_PROFILE for the garbage) on.
param([Parameter(Mandatory)] [string] $Take, [int] $IdleSeconds = 22)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$probe = "$PSScriptRoot\..\..\Invoke-Probe.ps1"
$log = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'
. "$PSScriptRoot\npcwalk_go.ps1"
if ($Take -match '^(LS\d{3})_') { Go-Level $Matches[1] }
& $probe "mode replay actors=off" | Out-Null
& $probe "replay-reset" -Timeout 120 | Out-Null
& $probe "cap 0" | Out-Null
$start = (Get-Content $log).Count
Start-Sleep -Seconds $IdleSeconds
$mid = (Get-Content $log).Count
& $probe "replay take=$Take cap=0" -Timeout 300 | Out-Host
$lines = Get-Content $log
function Show([string] $label, [int] $from, [int] $to) {
    Write-Host "--- $label"
    $lines[$from..($to - 1)] | Where-Object { $_ -match '\[HighFpsSlidingAndJumpFix\] (profile:|gc:|gc alloc:|NPC walk fix)' } |
        ForEach-Object { ($_ -replace '^.*\[HighFpsSlidingAndJumpFix\] ', '') } | Out-Host
}
Show "standing ($IdleSeconds s, uncapped)" $start $mid
Show "replay $Take (uncapped)" $mid $lines.Count
exit 0
