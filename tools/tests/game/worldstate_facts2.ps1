# Second fact-finding pass for the replay's world state (Zephyr, LS213): can a cowlek's native wander be
# paused (its Wander state's MovementMode set to None) and driven by writing its requested move; and does
# the spirit-particle restore light the superflame gate in a replay of LS213_20261119_151043 (30 FPS, runs
# through the gate at 12.9 s): one replay with no state file (count 0), one with spirit=2.
#   .\tools\Request-GameTest.ps1 -Script tools\tests\game\worldstate_facts2.ps1 -Level LS213 -Timeout 1200
$ErrorActionPreference = 'Continue'
$probe = Join-Path $PSScriptRoot '..\..\Invoke-Probe.ps1'
. (Join-Path $PSScriptRoot '..\..\Config.ps1')
$out = Join-Path $ProbeDir 'worldexp.txt'
if (Test-Path $out) { Remove-Item $out }
function P([string] $c, [int] $t = 60) { "> $c"; & $probe $c -Timeout $t }
function X([string] $lua, [int] $t = 30) { P ("eval require('tools.worldexp').$lua") $t }
$take = 'LS213_20261119_151043'
$stateFile = Join-Path $ProbeDir "replay_${take}_state.txt"
$log = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'

P 'state'
P 'cap 30'
Start-Sleep 2
"--- watch / suppress / drive, 150 frames each"
X 'sample(150)'
Start-Sleep 7
X "sample(150, 'suppress', 0)"
Start-Sleep 7
X "sample(150, 'drive', 0)"
Start-Sleep 7

"--- replay with no state file, count 0 (before)"
if (Test-Path $stateFile) { Remove-Item $stateFile }
X 'setSpiritDirect(0)'
P "replay take=$take cap=30" 600
X 'spirit()'
X 'gates()'

"--- replay with spirit=2 (after)"
[IO.File]::WriteAllText($stateFile, "spirit=2`n", [Text.UTF8Encoding]::new($false))
X 'setSpiritDirect(0)'
P "replay take=$take cap=30" 600
X 'spirit()'
X 'gates()'

"===== worldexp.txt (sample rows: cowlek 1 only)"
Get-Content $out -ErrorAction SilentlyContinue | ForEach-Object { if ($_ -match '^f\d+ ') { ($_ -split ' \| ')[0] } else { $_ } }
"===== UE4SS.log replay/world lines"
Select-String -Path $log -Pattern 'world state|power-up gates|replay: run of|error' | Select-Object -Last 30 | ForEach-Object { $_.Line }
exit 0
