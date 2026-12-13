# Game-test script: replays one level replay take at 320 FPS -Repeat times (queue with -Level set to the take's
# level, -HighCap). Prints each run's answer, whose fps= is the framerate it reached. Used by highcap_proof.ps1.
param([Parameter(Mandatory)] [string] $Take, [int] $Repeat = 1)
$probe = "$PSScriptRoot\..\..\Invoke-Probe.ps1"
$bad = 0
for ($n = 1; $n -le $Repeat; $n++) {
    & $probe "replay take=$Take cap=320" -Timeout 300
    if ($LASTEXITCODE -ne 0) { $bad++ }
}
& $probe 'cap 30' -Quiet | Out-Null
exit $(if ($bad) { 1 } else { 0 })
