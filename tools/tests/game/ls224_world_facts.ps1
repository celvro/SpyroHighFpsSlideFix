# Fact-finding for two Cloud Temples replay bugs (2026-12-13): the metal vase in front of the ramp-beam take's
# start comes back sunk into the ramp after a replay's reload, and the whirlwinds are invisible after it.
# Dumps the vases near the start and every whirlwind (tools/worldexp.lua props) on the fresh level, after one
# full replay (which breaks the vase), after a short replay (reload + chest respawn), and after calling the
# whirlwinds' own Begin (their OnPlayerReady handler, which activates the particles).
#   .\tools\Request-GameTest.ps1 -Script tools\tests\game\ls224_world_facts.ps1 -Level LS224 -Timeout 300
$ErrorActionPreference = 'Continue'
$root = Join-Path $PSScriptRoot '..\..'
$probe = Join-Path $root 'Invoke-Probe.ps1'
. (Join-Path $root 'Config.ps1')
$take = 'LS224_20261212_210309'
function P([string] $c, [int] $t = 60) { "> $c"; & $probe $c -Timeout $t }

"===== fresh level"
P "eval require('tools.worldexp').props()"
"===== after a full replay"
P "replay take=$take cap=30" 120
P "eval require('tools.worldexp').props()"
"===== after a short replay (reload, chests respawned)"
P "replay take=$take cap=30 to=0.3" 120
P "eval require('tools.worldexp').props()"
"===== after a second full replay and a short one (does the vase sink further each respawn?)"
P "replay take=$take cap=30" 120
P "replay take=$take cap=30 to=0.3" 120
P "eval require('tools.worldexp').props()"
"===== UE4SS.log replay lines"
Select-String -Path (Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log') -Pattern 'replay: chests|PlayerReady|error' |
    Select-Object -Last 20 | ForEach-Object { $_.Line }
exit 0
