# Game-test script (npcwalk generalization): replays a take at each cap in -Caps and prints the actor
# comparison for -Target (every run of the take). Queue -Exclusive for caps above 30.
param([Parameter(Mandatory)] [string] $Take, [string] $Caps = '320,320', [string] $Target = '')
$probe = "$PSScriptRoot\..\..\Invoke-Probe.ps1"
foreach ($cap in ($Caps -split ',' | Where-Object { $_ })) {
    & $probe "replay take=$Take cap=$cap" -Timeout 300 | Out-Host
}
if ($Target) { & "$PSScriptRoot\..\..\Compare-ReplayActors.ps1" -Take $Take -Class $Target -All 2>&1 | Out-Host }
exit 0
