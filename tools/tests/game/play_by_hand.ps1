# The player has the game (tools\Start-HandSession.ps1): ends when they close it.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
Write-Host 'The game is yours. Close it when you are done.'
while (@(Get-GameProcesses -Names 'Spyro-Win64-Shipping').Count) { Start-Sleep -Seconds 2 }
Write-Host 'You closed the game.'
