# Fact-finding for the replay's world state (lib/replaystate.lua, lib/npcmoves.lua), Zephyr (LS213):
# the spirit-particle count that lights the power-up gates, what a sublevel reload does to it and to the
# gate, and how a cowlek's native wander requests its moves. Queue with:
#   .\tools\Request-GameTest.ps1 -Script tools\tests\game\worldstate_facts.ps1 -Level LS213 -Timeout 900
$ErrorActionPreference = 'Continue'
$probe = Join-Path $PSScriptRoot '..\..\Invoke-Probe.ps1'
. (Join-Path $PSScriptRoot '..\..\Config.ps1')
$out = Join-Path $ProbeDir 'worldexp.txt'
if (Test-Path $out) { Remove-Item $out }
function P([string] $c, [int] $t = 60) { "> $c"; & $probe $c -Timeout $t }
function X([string] $lua, [int] $t = 30) { P ("eval require('tools.worldexp').$lua") $t }

P 'state'
P 'cap 30'
Start-Sleep 2
X 'spirit()'
X 'gates()'
X 'cowlekProps()'
X 'sample(45)'
Start-Sleep 3

"--- spirit count written in place, then a reload"
X 'setSpiritDirect(2)'
Start-Sleep 1.5
X 'gates()'
P 'reload' 120
Start-Sleep 3
X 'spirit()'
X 'gates()'
"--- zero, reload"
X 'setSpiritDirect(0)'
P 'reload' 120
Start-Sleep 3
X 'spirit()'
X 'gates()'
"--- the game's own add, twice"
X 'setSpiritAdd(2)'
Start-Sleep 1.5
X 'spirit()'
X 'gates()'

$none = 0
$enum = Get-Content $out -ErrorAction SilentlyContinue | Where-Object { $_ -match '^EFalconMovementMode' }
if ($enum -and $enum -match 'None=(\d+)') { $none = [int]$Matches[1] }
"--- wander suppressed on cowlek 1 (MovementMode -> $none)"
X "sample(60, 'suppress', $none)"
Start-Sleep 4
"--- suppressed and driven with a request of (55,0)"
X "sample(60, 'drive', $none)"
Start-Sleep 4

"===== worldexp.txt"
Get-Content $out -ErrorAction SilentlyContinue
"===== UE4SS.log errors"
Select-String -Path (Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log') -Pattern 'error|worldexp' | Select-Object -Last 30 | ForEach-Object { $_.Line }
exit 0
