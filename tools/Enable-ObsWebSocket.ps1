<#
.SYNOPSIS
    Turns on OBS Studio's websocket server (one-time setup for tools\Record-Clip.ps1; docs\video.md).

.DESCRIPTION
    Sets ServerEnabled=true in the [OBSWebSocket] section of %APPDATA%\obs-studio\global.ini, keeping the
    port and the password OBS generated (authentication stays on). OBS must be closed: it rewrites the file
    on exit. The same switch is Tools > WebSocket Server Settings > Enable WebSocket server in OBS.

    Run it from a normal terminal, not a sandboxed session: inside the Claude desktop app's package, writes
    to %APPDATA% land in a private copy that the real OBS never reads.

.PARAMETER Disable
    Turn the server off again.
#>
param([switch] $Disable)
$ErrorActionPreference = 'Stop'
if (Get-Process obs64 -ErrorAction SilentlyContinue) { throw 'Close OBS first: it writes global.ini when it exits' }
$ini = Join-Path $env:APPDATA 'obs-studio\global.ini'
if (-not (Test-Path -LiteralPath $ini)) { throw "No OBS config at $ini (start OBS once first)" }
$lines = [Collections.Generic.List[string]]([IO.File]::ReadAllLines($ini))
$value = if ($Disable) { 'false' } else { 'true' }
$start = -1
for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i].TrimStart([char]0xFEFF) -eq '[OBSWebSocket]') { $start = $i; break } }
if ($start -lt 0) {
    $lines.Add(''); $lines.Add('[OBSWebSocket]'); $lines.Add("ServerEnabled=$value")
    if (-not $Disable) {
        $chars = [char[]]'abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789'
        $lines.Add('ServerPort=4455'); $lines.Add('AuthRequired=true')
        $lines.Add('ServerPassword=' + (-join (1..16 | ForEach-Object { $chars | Get-Random })))
    }
} else {
    $set = $false
    for ($i = $start + 1; $i -lt $lines.Count -and -not $lines[$i].StartsWith('['); $i++) {
        if ($lines[$i] -match '^ServerEnabled=') { $lines[$i] = "ServerEnabled=$value"; $set = $true }
    }
    if (-not $set) { $lines.Insert($start + 1, "ServerEnabled=$value") }
}
[IO.File]::WriteAllLines($ini, $lines, [Text.UTF8Encoding]::new($true))
Write-Output "OBS websocket server $(if ($Disable) { 'off' } else { 'on' }) in $ini"
