<#
.SYNOPSIS
    Queues the main game for the player: play a level by hand, or record a take there with -Take.

.DESCRIPTION
    The Mod bug board's "start the game" and "record a take" buttons run this (tools\mod-bench). The coordinator, started
    when none runs, closes nothing the player has open: it runs the session ahead of every queued test, once the tests in
    progress end and a game it did not start is closed. Stopping this script takes a waiting session off the queue.

.PARAMETER Level
    Where to play. Ends when the player closes the game.

.PARAMETER Take
    A take of tools\Record-RegressionTakes.ps1 (wall-slide, ...), the start of several (lostfleet), or a level for a take of anything there.

.EXAMPLE
    .\tools\Start-HandSession.ps1 -Take wall-slide
#>
[CmdletBinding()]
param([string] $Level, [string] $Take)

$ErrorActionPreference = 'Stop'
# Above branches waiting to merge ($GameTestMergePriority): the player is sitting at the PC.
$request = @{ Script = 'tools\tests\game\play_by_hand.ps1'; Priority = 1500 }
if ($Take) {
    $known = & "$PSScriptRoot\Record-RegressionTakes.ps1" -List
    $found = @($known | Where-Object { $_.name -eq $Take -or $_.name -like "$Take-*" })[0]
    $Level = if ($found) { $found.level } else { $Take }
    if ($Level -notmatch '^LS[123]\d\d$') { Write-Host "No take called '$Take'. Known: $($known.name -join ', '), or a level such as LS320."; exit 1 }
    $request = @{ Script = 'tools\Record-RegressionTakes.ps1'; Arguments = @('-Only', $Take); Priority = 2000 }
}
if ($Level -notmatch '^LS[123]\d\d$') { Write-Host 'Give a level such as LS204, or a take.'; exit 1 }
# Six hours: how long a session may hold the game, and how long this waits for its turn.
& "$PSScriptRoot\Request-GameTest.ps1" @request -Level $Level -ByHand -Timeout 21600 -Wait 43200 -Worker "by-hand-$(if ($Take) { $Take } else { $Level })"
exit $LASTEXITCODE
