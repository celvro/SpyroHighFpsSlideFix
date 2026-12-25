# One video clip of a replay take (docs\video.md), into the test's done folder. -PlayOn films on after the replay diverges. Set the fixes in this checkout's config.lua before queueing:
#   .\tools\Request-GameTest.ps1 -Script tools\tests\game\video_clip.ps1 -Arguments '-Take','<id>','-Cap','320','-Label','FIX_STEP_UP on' -Level <its level> -Exclusive -Timeout 240
param([Parameter(Mandatory)] [string] $Take, [int] $Cap = 320, [string] $Label = '', [string] $Name, [switch] $Baseline, [switch] $PlayOn)
$ErrorActionPreference = 'Stop'
if (-not $Name) { $Name = "${Take}_cap$Cap.mp4" }
$clipArgs = @{ Replay = $true; Take = $Take; Cap = $Cap; Out = $Name; Label = $Label; Timeout = 180 }
if ($Baseline) { $clipArgs.Baseline = $true }
if ($PlayOn) { $clipArgs.PlayOn = $true }
& .\tools\Record-Clip.ps1 @clipArgs
exit $LASTEXITCODE
