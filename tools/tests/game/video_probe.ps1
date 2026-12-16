# Usage: video clips of something probe commands start, for fixes no take reaches (docs/video.md). Queue it -Exclusive.
# Per cap: -Setup commands, recording on, -Commands, recording off, -After. ';' separates commands, 'sleep <s>' waits.
#   .\tools\Request-GameTest.ps1 -Script tools\tests\game\video_probe.ps1 -Level LS332 -Exclusive -Timeout 300 `
#       -Arguments '-Caps','30,320','-Name','rocks','-Label','FIX_FALLING_ROCKS on','-Setup','<cmds>','-Commands','<cmds>'
# Clips: <Name>_cap<cap>.mp4 (+ .json, .sheet.jpg) in the test's done folder.
param(
    [string] $Caps = '30,320',
    [Parameter(Mandatory)] [string] $Name,
    [string] $Label = '',
    [string] $Setup = '',
    [Parameter(Mandatory)] [string] $Commands,
    [string] $After = ''
)
$ErrorActionPreference = 'Continue'
$probe = Join-Path $PSScriptRoot '..\..\Invoke-Probe.ps1'
$clip = Join-Path $PSScriptRoot '..\..\Record-Clip.ps1'
$fails = 0
function Invoke-List([string] $list) {
    foreach ($c in ($list -split ';')) {
        $c = $c.Trim()
        if (-not $c) { continue }
        if ($c -match '^sleep (\d+(\.\d+)?)$') { Start-Sleep -Milliseconds ([int]([double]$Matches[1] * 1000)); continue }
        "> $c"
        & $probe $c -Timeout 120
        if ($LASTEXITCODE -ne 0) { $script:fails++ }
    }
}

& $probe 'state'
foreach ($cap in ($Caps -split ',')) {
    & $probe "cap $cap"
    Start-Sleep 2
    Invoke-List $Setup
    & $clip -Start -Out "${Name}_cap$cap.mp4" -Label "$Label, cap $cap"
    if ($LASTEXITCODE -ne 0) { $fails++; continue }
    Invoke-List $Commands
    & $clip -Stop
    if ($LASTEXITCODE -ne 0) { $fails++ }
    Invoke-List $After
}
& $probe 'cap 30'
exit $fails
