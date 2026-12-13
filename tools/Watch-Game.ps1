<#
.SYNOPSIS
    Restarts Spyro (with the probe's resume) whenever it crashes. Closing the game yourself is left alone.

.DESCRIPTION
    A crash is a new folder under %LOCALAPPDATA%\Falcon\Saved\Crashes, or a Windows "Application Error"
    event for the shipping exe (some crashes leave only that). Prints one line per crash, then runs
    Restart-Game.ps1, which resumes into the level the probe last noted.

    A crash within -Grace seconds of tools\Restart-Game.ps1 running is ignored: that script stamps
    restart.stamp in the probe folder, and closing the game sometimes faults in Steam's crash handler on
    the way out. Gives up after -MaxRestarts so a game that crashes on load does not loop.

.EXAMPLE
    .\tools\Watch-Game.ps1
#>
param(
    [int] $MaxRestarts = 5,
    [int] $Grace = 60
)
. "$PSScriptRoot\Config.ps1"
$crashDir = Join-Path $env:LOCALAPPDATA 'Falcon\Saved\Crashes'
$stamp = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\Mods\SpyroFpsProbe\restart.stamp'

function Get-CrashTime([datetime] $since) {
    $times = @()
    $times += Get-ChildItem $crashDir -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.CreationTime -gt $since } | ForEach-Object { $_.CreationTime }
    $times += Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'Application Error'; StartTime = $since } -ErrorAction SilentlyContinue |
        Where-Object { $_.Message -match 'Spyro-Win64-Shipping' } | ForEach-Object { $_.TimeCreated }
    $times | Sort-Object | Select-Object -First 1
}

$since = Get-Date
$restarts = 0
while ($restarts -lt $MaxRestarts) {
    Start-Sleep -Seconds 5
    $crash = Get-CrashTime $since
    if (-not $crash) { continue }
    # Let a restart that is closing the game right now finish and stamp first.
    Start-Sleep -Seconds 10
    $stamped = if (Test-Path $stamp) { (Get-Item $stamp).LastWriteTime } else { [datetime]::MinValue }
    $restarting = [math]::Abs(($crash - $stamped).TotalSeconds) -le $Grace
    $since = Get-Date
    if ($restarting -or (Get-Process -Name 'Spyro-Win64-Shipping' -ErrorAction SilentlyContinue)) {
        Write-Output "ignored a fault at $($crash.ToString('HH:mm:ss')) (a restart was in progress, or the game is running)"
        continue
    }
    $restarts++
    Write-Output "CRASH $($crash.ToString('HH:mm:ss')) (restart $restarts of $MaxRestarts)"
    & "$PSScriptRoot\Restart-Game.ps1" -SteamSettle 3 *>&1 | Select-Object -Last 1 | ForEach-Object { Write-Output "$_" }
    $since = Get-Date
}
Write-Output "Watch-Game: stopped after $MaxRestarts restarts"
