# Fact-finding: does a travel into the level Spyro is already in enter a boss arena afresh? Queue: -Level LS326 -Timeout 280
param([string] $Level = 'LS326', [int] $Wait = 20)
$ErrorActionPreference = 'Continue'
$root = Join-Path $PSScriptRoot '..\..'
$probe = Join-Path $root 'Invoke-Probe.ps1'
. (Join-Path $root 'Config.ps1')
function P([string] $c, [int] $t = 30) { "> $c"; & $probe $c -Timeout $t }
$streams = "eval require('tools.worldexp').streams()"
$gs = "eval require('lib.gamestate').current(pawn)"

"===== after the restart into $Level"
P 'state'; P $gs; P 'characters'; P $streams
"===== $Wait s later (the fight going)"
Start-Sleep $Wait
P 'state'; P $gs; P 'characters'
"===== travel into $Level again"
P "eval require('tools.quicksave').travel(pawn, '$Level')"
$end = (Get-Date).AddSeconds(60)
while ((Get-Date) -lt $end) {
    $t = & $probe "eval require('tools.quicksave').travelling()" -Timeout 10
    & $probe $streams -Timeout 10
    if ($t -match 'ok: false') { break }
    Start-Sleep 1
}
P "settle level=$Level timeout=90" 100
"===== after the travel"
P 'state'; P $gs; P 'characters'; P $streams
"===== UE4SS.log lines"
Select-String -Path (Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log') -Pattern 'travel:|settle:|camlevel|error' |
    Select-Object -Last 30 | ForEach-Object { $_.Line }
exit 0
