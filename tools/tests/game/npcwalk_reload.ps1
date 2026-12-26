# The NPC walk fix stays on through sublevel reloads: replay resets of the level's newest take at cap 320, watched for
# an error line (docs/findings/npc-stalls.md). Queue with -Level LS204.
param([int] $Reloads = 30)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
. "$PSScriptRoot\npcwalk_go.ps1"
$log = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'
$bad = '\[HighFpsSlidingAndJumpFix\] (error:|NPC walk fix disabled)'
$before = @(Get-Content $log).Count # only lines this run wrote count
Invoke-P 'mode replay actors=off' | Out-Null
try {
    Invoke-P 'cap 320' | Out-Null
    foreach ($i in 1..$Reloads) {
        Invoke-P 'replay-reset' 150 | Write-Host
        Start-Sleep -Seconds 3 # the walkers are looked at, and their AI gets going
        if (Get-Content $log | Select-Object -Skip $before | Select-String -Pattern $bad -Quiet) { Write-Host "error after reset $i"; break }
    }
    Write-Host (Invoke-P 'state')
} finally {
    Invoke-P 'mode full' | Out-Null
}
$lines = @(Get-Content $log | Select-Object -Skip $before)
$done = @($lines | Where-Object { $_ -match '\[SpyroFpsProbe\] reload: done' }).Count
$errors = @($lines | Where-Object { $_ -match $bad })
$lines | Where-Object { $_ -match 'NPC walk fix' } | ForEach-Object { $_ -replace '^.*\[HighFpsSlidingAndJumpFix\] ', '' } | Write-Host
$errors | Write-Host
Write-Host "REGRESSION npcwalk-reload: $(if ($done -ge $Reloads -and -not $errors) { 'PASS' } else { 'FAIL' }) ($done sublevel reload(s), $($errors.Count) error line(s))"
exit [int]($done -lt $Reloads -or [bool]$errors)
