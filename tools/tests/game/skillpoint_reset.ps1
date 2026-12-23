# Usage: queued in a game copy, in a level with a skill point (LS102, LS204, LS320):
#   .\tools\Request-GameTest.ps1 -Script tools\tests\game\skillpoint_reset.ps1 -Level LS320 -Wait
# With the level's skill point earned, records a level take, replays it and records a pad session. Each must start with it
# unearned, take it when it is earned again, and leave the player's progress right. REGRESSION lines: 1 is right, 0 wrong.
param([int] $Id, [double[]] $Caps, [switch] $Regression)
$ErrorActionPreference = 'Stop'
$probe = Join-Path $PSScriptRoot '..\..\Invoke-Probe.ps1'
if ($env:SPYRO_GAMETEST_SLOT -eq 'main') { throw 'it takes skill points away and gives them: only in a game copy' }

function Probe([string] $command, [int] $timeout = 60) {
    $text = (& $probe $command -Quiet -Timeout $timeout | ForEach-Object { "$_" }) -join "`n"
    if ($LASTEXITCODE) { throw "$command failed: $text" }
    $text
}
function Eval([string] $lua) { Probe "eval $lua" 25 }
$component = 'UEHelpers.GetGameplayStatics():GetGameState(pc).skillPointComponent'
function Test-Earned { (Eval "return $component`:GetSkillPointObtained($Id)") -match 'true' }
function Earn { $null = Eval "$component`:SetSkillPointObtained($Id) return 1" }
function Set-Earned([bool] $on) { $null = Eval "require('lib.skillpoints').set(pc, $Id, $("$on".ToLower())) return 1" }
$bad = 0
function Check([string] $name, [bool] $ok, [string] $note) {
    if (-not $ok) { $script:bad++ }
    'REGRESSION 30 {0} {1} 1 {2} {3}' -f $name, [int] $ok, $(if ($ok) { 'PASS' } else { 'FAIL' }), $note
}

$level = if ((Probe 'state') -match 'LS\d{3}') { $Matches[0] } else { throw 'no level in the probe state' }
if (-not $Id) { $Id = [int] (Eval "return require('lib.skillpoints').ofLevel('$level')[1]") }
$before = Test-Earned
"skill point $Id in $level, $(if ($before) { 'earned' } else { 'not earned' }) in this copy"
try {
    Earn
    Check 'earned' (Test-Earned) 'the game itself gives it'

    $null = Probe 'replay-record start' 90
    Check 'recordReset' (-not (Test-Earned)) 'gone while a take is recorded'
    Start-Sleep 2
    Earn
    Check 'recordEarn' (Test-Earned) 'earned again in the recording'
    $take = if ((Probe 'replay-record stop' 90) -match 'take=(\S+)') { $Matches[1] } else { throw 'no take saved' }
    Check 'recordKeep' (Test-Earned) 'still earned after it'

    $null = & $probe "replay take=$take cap=30" -Quiet -Async
    $during = $true
    for ($i = 0; $i -lt 40 -and $during; $i++) { Start-Sleep -Milliseconds 300; $during = Test-Earned }
    Check 'replayReset' (-not $during) 'gone while it is replayed'
    for ($i = 0; $i -lt 60 -and (Eval "return require('tools.replay').running()") -match 'true'; $i++) { Start-Sleep 1 }
    Check 'replayBack' (Test-Earned) 'back after the replay, although the replay did not earn it'

    $null = Probe 'pad-record start'
    Start-Sleep 2
    Check 'padReset' (-not (Test-Earned)) 'gone while a pad session is recorded'
    $null = Probe 'pad-record stop'
    Check 'padBack' (Test-Earned) 'back when the session ends without it'
} finally {
    Set-Earned $before
}
if ($bad) { exit 1 }
