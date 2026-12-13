# Game-test script: replays one level replay take at 30 FPS (queue with -Level set to the take's level).
# Used by multicopy_bench.ps1 as a typical small 30 FPS test.
param([Parameter(Mandatory)] [string] $Take)
& "$PSScriptRoot\..\..\Invoke-Probe.ps1" "replay take=$Take cap=30" -Timeout 600
exit $LASTEXITCODE
