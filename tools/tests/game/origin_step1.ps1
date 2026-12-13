# World-origin rebasing, step 1 (docs/findings/origin-recenter.md): rebase the level Spyro is in onto its own
# LevelTransform and see what survives -- Spyro, the camera, walking, braking, the characters -- then what a
# plain rebase does to a probe sublevel reload and a travel away and back (it breaks them: streamed-in levels
# ignore the origin). Queue with:
#   .\tools\Request-GameTest.ps1 -Script tools\tests\game\origin_step1.ps1
# The coordinator's -Level cannot cross games, so the script swaps to Spyro 1 itself.

$ErrorActionPreference = 'Continue'
$probe = Join-Path $PSScriptRoot '..\..\Invoke-Probe.ps1'
$fails = 0
function P([string] $c, [int] $t = 60) {
    "> $c"
    & $probe $c -Timeout $t
    if ($LASTEXITCODE -ne 0) { $script:fails++ }
}

$level = (& $probe 'state' -Quiet) -replace '^.*?level=(\S+).*$', '$1'
if ($level -notmatch '^LS1') { P 'swap 1' 300; Start-Sleep 5 }
if ($level -ne 'LS102') { P 'travel LS102' 240; Start-Sleep 5 }
P 'originfollow off'
P 'state'
P 'cap 60'
Start-Sleep 2
P 'originreport'
P 'origincheck walk=1.5' 90
P 'originreport'

"--- probe sublevel reload (design/Enemy/Loot/Cinematics stream out and back in) while rebased"
P 'reload' 120
Start-Sleep 2
P 'originreport'

"--- travel to Town Square and back while rebased"
P 'travel LS103' 240
Start-Sleep 3
P 'originreport'
P 'travel LS102' 240
Start-Sleep 3
P 'originreport'

P 'origin reset'
Start-Sleep 1
P 'originreport'
"failed commands: $fails"
exit 0
