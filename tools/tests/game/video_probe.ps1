# Video clips of something probe commands start (no replay take): for fixes no take can reach unattended (a trigger
# box, a ride). Per cap: set the cap, run the -Setup probe commands, start OBS (tools\Record-Clip.ps1 -Start), run the
# -Commands while it records, stop it. Commands are separated by ';', 'sleep <s>' waits. Always exclusive
# (docs\video.md). Example (Dino Mines rocks, docs\findings\dino-mines-rocks.md):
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
