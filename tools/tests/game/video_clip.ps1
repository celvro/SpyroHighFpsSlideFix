# One video clip of a level replay take, for any fix (docs\video.md, "Video-verifying a fix"). Queue it, always
# exclusive (OBS cannot tell game copies' windows apart, and the encoder must not share the machine):
#   .\tools\Request-GameTest.ps1 -Script tools\tests\game\video_clip.ps1 -Arguments '-Take','LS224_20261212_210309','-Cap','320','-Label','FIX_STEP_UP on' -Level LS224 -Exclusive -Timeout 240
# The clip (<take>_cap<cap>.mp4, its .json and .sheet.jpg) goes in the test's done folder. Fixes are set in
# the requesting checkout's config.lua before queueing; one request per clip keeps the game's hold short.
param([Parameter(Mandatory)] [string] $Take, [int] $Cap = 320, [string] $Label = '', [string] $Name, [switch] $Baseline)
$ErrorActionPreference = 'Stop'
if (-not $Name) { $Name = "${Take}_cap$Cap.mp4" }
$clipArgs = @{ Replay = $true; Take = $Take; Cap = $Cap; Out = $Name; Label = $Label; Timeout = 180 }
if ($Baseline) { $clipArgs.Baseline = $true }
& .\tools\Record-Clip.ps1 @clipArgs
exit $LASTEXITCODE
