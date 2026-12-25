<#
.SYNOPSIS
    Opens the Mod bug board (http://localhost:8766), starting its server when none runs.

.DESCRIPTION
    The server runs hidden until the PC restarts, and takes over new code by itself after a merge (tools\board\server.js).
    From a worktree it serves that worktree's page, on the same data.

.PARAMETER NoBrowser
    Only make sure the server runs.
#>
param([switch] $NoBrowser, [int] $Port = 8766)

$url = "http://localhost:$Port"
# By address: Windows tries localhost over IPv6 first, which takes 2 seconds.
function Test-Board { try { (Invoke-WebRequest "http://127.0.0.1:$Port/client.js" -UseBasicParsing -TimeoutSec 2).StatusCode -eq 200 } catch { $false } }
if (-not (Test-Board)) {
    Start-Process node -ArgumentList "`"$PSScriptRoot\board\server.js`" $Port" -WindowStyle Hidden
    $until = (Get-Date).AddSeconds(10)
    while (-not (Test-Board)) {
        if ((Get-Date) -gt $until) { throw "The board's server didn't start. Run this to see why: node `"$PSScriptRoot\board\server.js`"" }
        Start-Sleep -Milliseconds 300
    }
}
if (-not $NoBrowser) { Start-Process $url }
Write-Output "Mod bug board: $url"
