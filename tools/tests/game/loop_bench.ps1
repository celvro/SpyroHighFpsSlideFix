# A typical small game test, for timing the coordinator's per-test overhead before and after a change to the
# restart loop (docs/gametest.md, "Where a test's time goes"): one state answer and one full replay of a take
# at 30 FPS. Queue the same three before and after, e.g.
#   .\tools\Request-GameTest.ps1 -Script tools\tests\game\loop_bench.ps1 -Level LS102 -Arguments '-Take','LS102_20261116_233040'
# then read both sets with tools\Measure-GameTestTimes.ps1.
param([Parameter(Mandatory)] [string] $Take)
$ErrorActionPreference = 'Stop'
$probe = Join-Path $PWD 'tools\Invoke-Probe.ps1'
& $probe state
$sw = [Diagnostics.Stopwatch]::StartNew()
& $probe "replay take=$Take cap=30" -Timeout 300
$code = $LASTEXITCODE
Write-Output ("replay wall time {0:N1} s" -f $sw.Elapsed.TotalSeconds)
exit $code
