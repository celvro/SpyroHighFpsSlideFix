# Game-test script: replays one take at 320 FPS -Repeat times. Queue: -HighCap, -Level <the take's level>.
# -Mode switches the probe first (e.g. 'replay actors=off') and back to full after.
param([Parameter(Mandatory)] [string] $Take, [int] $Repeat = 1, [string] $Mode)
$probe = "$PSScriptRoot\..\..\Invoke-Probe.ps1"
$bad = 0
if ($Mode) { & $probe "mode $Mode" }
for ($n = 1; $n -le $Repeat; $n++) {
    Write-Output ("run {0} start {1}" -f $n, (Get-Date -Format o))
    & $probe "replay take=$Take cap=320" -Timeout 300
    if ($LASTEXITCODE -ne 0) { $bad++ }
    Write-Output ("run {0} end {1}" -f $n, (Get-Date -Format o))
}
if ($Mode) { & $probe 'mode full' -Quiet | Out-Null }
& $probe 'cap 30' -Quiet | Out-Null
exit $(if ($bad) { 1 } else { 0 })
