<#
.SYNOPSIS
    Game-test script: the regression suite (tools\Test-Regressions.ps1) with the probe's test-only Wwise switch
    set one way, to show whether stopping Wwise component ticks changes gameplay (docs/findings/frame-rate-ceiling.md).

.DESCRIPTION
    Sets the probe to `mode full actors=on ak=<Ak>` (actors on, so tools\Compare-ReplayActors.ps1 can compare the
    other characters run by run), runs the suite on the -Only entries, then puts the probe back to `mode full ak=on`.
    Queue it twice, -Ak off and -Ak on, and compare the two tables and the actor traces.
#>
param([ValidateSet('on', 'off')] [string] $Ak = 'off', [string[]] $Only)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
function Say([string] $s) { Write-Output ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $s) }
$Only = @($Only | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
$r = (@(& $probe -Command "mode full actors=on ak=$Ak" -Timeout 30 -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ')
Say "probe: $r"
$code = 1
try {
    & (Join-Path $RepoRoot 'tools\Test-Regressions.ps1') -Only $Only
    $code = $LASTEXITCODE
} finally {
    $r = (@(& $probe -Command 'mode full ak=on' -Timeout 30 -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ')
    Say "probe back: $r"
}
exit $code
