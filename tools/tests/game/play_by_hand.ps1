# The player has the game (tools\Start-HandSession.ps1): ends when they close it.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
. "$PSScriptRoot\..\..\PadFilter.ps1"
try {
    Start-PadFilter -RawUntilRecording
    Write-Host 'The game is yours. Close it when you are done.'
    while (@(Get-GameProcesses -Names 'Spyro-Win64-Shipping').Count) { Start-Sleep -Seconds 2 }
} finally { Stop-PadFilter }
Write-Host 'You closed the game.'
