<#
.SYNOPSIS
    Keeps the player's keyboard and mouse out of the game while the coordinator runs a test, and keeps the game windows
    in front without focus (tools/InputGuard.cs). The coordinator starts it; it ends with the coordinator.
.DESCRIPTION
    Physical keys and mouse input are dropped while a game window is in front and a test runs. Tests' own keys
    (posted window messages, or injected input) pass. Alt, Tab and the Windows keys always pass: Alt+Tab gets out.
    Writes a line to build\gametest\logs\inputguard.txt each minute something was dropped.
#>
param([Parameter(Mandatory)] [int] $CoordinatorPid)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"
. "$PSScriptRoot\GameTest.ps1"
if (-not ('InputGuard' -as [type])) { Add-Type -Path (Join-Path $PSScriptRoot 'InputGuard.cs') }
$log = Join-Path (Get-GameTestPath 'logs') 'inputguard.txt'
New-Item -ItemType Directory -Force (Split-Path $log) | Out-Null
# The hooks need this thread's message loop; the report runs beside it.
$report = [PowerShell]::Create().AddScript({
    param($log, $pid0)
    $last = 0
    while ($true) {
        Start-Sleep -Seconds 60
        $n = [InputGuard]::Dropped
        if ($n -gt $last) { Add-Content -LiteralPath $log ("{0:yyyy-MM-dd HH:mm:ss} dropped {1} key or mouse events sent to the game during a test" -f (Get-Date), ($n - $last)); $last = $n }
        if (-not (Get-Process -Id $pid0 -ErrorAction SilentlyContinue)) { break }
    }
}).AddArgument($log).AddArgument($CoordinatorPid)
$null = $report.BeginInvoke()
[InputGuard]::Run((Get-GameTestPath 'coordinator.json'), $CoordinatorPid, 'Spyro-Win64-Shipping')
