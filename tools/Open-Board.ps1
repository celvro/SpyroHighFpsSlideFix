<#
.SYNOPSIS
    Opens the Mod bug board (http://localhost:8766), starting its server when none runs.

.DESCRIPTION
    The server runs hidden until the PC restarts, and takes over new code by itself after a merge (tools\board\server.js).
    From a worktree it serves that worktree's page, on the same data.

.PARAMETER Phone
    Let your own phone open the board through Tailscale, and print the address. Needed once; Tailscale keeps it after a restart.
    Tailscale must be installed and signed in here and on the phone. Undo: tailscale serve reset, and delete build\board-phone.json.

.PARAMETER NoBrowser
    Only make sure the server runs.
#>
param([switch] $NoBrowser, [switch] $Phone, [int] $Port = 8766)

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
if ($Phone) {
    $exe = (Get-Command tailscale -ErrorAction SilentlyContinue).Source
    if (-not $exe) { $exe = "$env:ProgramFiles\Tailscale\tailscale.exe" }
    if (-not (Test-Path $exe)) { throw 'Tailscale is not installed. Install it, sign in, and run this again.' }
    $status = (& $exe status --json) -join "`n" | ConvertFrom-Json
    if ($status.BackendState -ne 'Running') { throw "Tailscale is not connected ($($status.BackendState)). Sign in from its tray icon, and run this again." }
    $name = $status.Self.DNSName.TrimEnd('.')
    $login = $status.User."$($status.Self.UserID)".LoginName
    if (-not $name -or -not $login) { throw 'Tailscale gave no address or login for this PC.' }
    # The first time, this may print a link to turn on Serve for your network, and it waits until you have.
    & $exe serve --bg $Port
    if ($LASTEXITCODE) { throw 'Tailscale could not share the board. Its message is above.' }
    . "$PSScriptRoot\Config.ps1"
    . "$PSScriptRoot\GameTest.ps1"
    if (-not $MainRepoRoot) { throw "The main checkout was not found." }
    New-Item -ItemType Directory -Force "$MainRepoRoot\build" | Out-Null
    [IO.File]::WriteAllText("$MainRepoRoot\build\board-phone.json", (@{ host = $name; login = $login } | ConvertTo-Json -Compress))
    Write-Output "On your phone: https://$name"
}
if (-not $NoBrowser -and -not $Phone) { Start-Process $url }
Write-Output "Mod bug board: $url"
