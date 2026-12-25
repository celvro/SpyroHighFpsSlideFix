<#
.SYNOPSIS
    Mirror play: you play the game at 30 FPS while a second copy at -Cap gets the same pad at the same moment
    (docs/mirror-play.md). Where the two part, there is a framerate bug.

.DESCRIPTION
    Queues a session with the coordinator like tools\Start-HandSession.ps1 does (tools\tests\game\mirror_session.ps1
    runs it): your game and the copy side by side, both in -Level, both recording a pad trace. Close either game to end.
    The two traces and session.json land in the main checkout's build\mirror\<stamp>\.

.PARAMETER Level
    Where to play, LS###.

.PARAMETER Cap
    The copy's framerate cap.

.PARAMETER Copy
    A game copy (tools\New-GameCopy.ps1) that is not a coordinator slot. Made again from this checkout each session.

.PARAMETER Raw
    Never round the pad. By default it is rounded while recording (docs/pad-standard.md); the mute button switches too.

.PARAMETER Unattended
    A scripted virtual pad stands in for you and the session ends by itself. Queued -Exclusive -Main.

.EXAMPLE
    .\tools\Start-MirrorSession.ps1 -Level LS102
#>
param(
    [ValidatePattern('^LS[123]\d\d$')] [string] $Level = 'LS102',
    [int] $Cap = 320,
    [ValidatePattern('^[A-Za-z0-9]{1,16}$')] [string] $Copy = 'e',
    [switch] $Raw,
    [switch] $Unattended
)

$ErrorActionPreference = 'Stop'
$arguments = @('-Level', $Level, '-Cap', "$Cap", '-Copy', $Copy)
if ($Raw) { $arguments += '-Raw' }
$request = @{ Script = 'tools\tests\game\mirror_session.ps1'; Level = $Level; Worker = "mirror-$Level" }
if ($Unattended) {
    $arguments += '-Unattended'
    $request += @{ Exclusive = $true; Main = $true; Timeout = 420 }
} else {
    # As a hand session: ahead of the queue, up to six hours, and this waits for its turn.
    $request += @{ ByHand = $true; Priority = 1500; Timeout = 21600; Wait = 43200 }
}
& "$PSScriptRoot\Request-GameTest.ps1" @request -Arguments $arguments
exit $LASTEXITCODE
