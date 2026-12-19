# Usage: dot-source. The player's settings.txt for the mod: never shipped, and the example the release ships instead.

# The mod's own files to ship: everything but the player's settings.txt.
function Select-ShippedFiles([string] $modDir, [IO.FileInfo[]] $files) {
    @($files | Where-Object { $_.FullName.Substring($modDir.TrimEnd('\').Length + 1) -ne 'settings.txt' })
}

# settings.example.txt from config.lua: every FIX_ switch at its default, with what turning it off does.
function Get-SettingsExample([string] $configText) {
    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add('# Your own settings for High FPS Gameplay Fixes.')
    $lines.Add('# Copy this file to settings.txt in the same folder, set a fix to off to turn it off, and restart the game.')
    $lines.Add('# Updates replace this file but never settings.txt. A fix you leave out of settings.txt keeps its default.')
    $lines.Add('')
    foreach ($line in $configText -split "`r?`n") {
        if ($line -notmatch '^\s*(FIX_\w+)\s*=\s*(true|false),\s*(?:--\s*(?:false:\s*)?(.*))?$') { continue }
        $entry = '{0} = {1}' -f $Matches[1], $(if ($Matches[2] -eq 'true') { 'on' } else { 'off' })
        if ($Matches[3]) { $entry = '{0,-36} # off: {1}' -f $entry, $Matches[3].Trim() }
        $lines.Add($entry)
    }
    ($lines -join "`r`n") + "`r`n"
}
