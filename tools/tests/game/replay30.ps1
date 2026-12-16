# Game-test script: replays one take at 30 FPS. Queue: -Level <the take's level>. Used by multicopy_bench.ps1.
param([Parameter(Mandatory)] [string] $Take)
& "$PSScriptRoot\..\..\Invoke-Probe.ps1" "replay take=$Take cap=30" -Timeout 600
exit $LASTEXITCODE
