<#
.SYNOPSIS
    Game-test script: a restart that resumes into a Spyro 2 level skips the level's entry cutscene, which plays
    before Spyro exists (lib/resume.lua, "pressing Space (skip)"). Queue it with -Level LS213: the coordinator
    then restarts the game straight into Zephyr. Reads this launch's UE4SS.log and reports the time from the
    game pick to Spyro standing in the level. Before the skip that took ~31 s; pass if it is under -MaxLoad.

.EXAMPLE
    .\tools\Request-GameTest.ps1 -Script tools\tests\game\intro_skip.ps1 -Level LS213 -Timeout 300
#>
param([string] $Level = 'LS213', [double] $MaxLoad = 20)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$log = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'
$lines = @(Select-String -Path $log -Pattern 'resume: |realkeys: ' | ForEach-Object { $_.Line })
$lines | ForEach-Object { "  $_" }
function Get-Time([string] $pattern) {
    $l = $lines | Where-Object { $_ -match $pattern } | Select-Object -First 1
    if ($l -and $l -match '^\[([\d\- :.]+)\]') { return [datetime]$Matches[1] }
    return $null
}
$picked = Get-Time 'resume: picked game'
$in = Get-Time "resume: back in $Level"
$skips = $lines | Where-Object { $_ -match 'Spyro is in after (\d+) skip' } | ForEach-Object { [int]$Matches[1] } | Select-Object -First 1
if (-not ($picked -and $in)) { Write-Output "FAIL: no game pick or arrival in $Level in this launch's log (was the test queued with -Level $Level?)"; exit 1 }
$load = ($in - $picked).TotalSeconds
Write-Output ("game pick to Spyro in {0}: {1:N1} s, {2} skip press(es) (was ~31 s before the skip)" -f $Level, $load, $(if ($skips) { $skips } else { 0 }))
if ($load -gt $MaxLoad) { Write-Output "FAIL: over $MaxLoad s"; exit 1 }
Write-Output 'PASS'
exit 0
