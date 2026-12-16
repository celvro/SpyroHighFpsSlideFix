# A typical small game test, for timing the coordinator's per-test overhead (tools\Measure-GameTestTimes.ps1). Queue: -Level LS102.
param([Parameter(Mandatory)] [string] $Take)
$ErrorActionPreference = 'Stop'
$probe = Join-Path $PWD 'tools\Invoke-Probe.ps1'
& $probe state
$sw = [Diagnostics.Stopwatch]::StartNew()
& $probe "replay take=$Take cap=30" -Timeout 300
$code = $LASTEXITCODE
Write-Output ("replay wall time {0:N1} s" -f $sw.Elapsed.TotalSeconds)
exit $code
