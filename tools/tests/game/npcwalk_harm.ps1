# Replays takes at 30 and 320 for tools/tests/game/npcwalk_speeds.lua, which compares how every character walks.
# Queue -Exclusive -Main from each version's checkout. One string is fine: <take>[:<end second>][,<take>...][,x<repeats>][,cap<fps>]
param([Parameter(ValueFromRemainingArguments)] [string[]] $Rest)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\npcwalk_go.ps1"
$parts = @($Rest | ForEach-Object { $_ -split '[,\s]+' } | Where-Object { $_ })
$repeat = 1
foreach ($p in $parts) { if ($p -match '^x(\d+)$') { $repeat = [int]$Matches[1] } }
$caps = @(foreach ($p in $parts) { if ($p -match '^cap(\d+)$') { [int]$Matches[1] } })
if (-not $caps) { $caps = 30, 320 }
Invoke-P 'mode replay actors=on' | Out-Host
try {
    foreach ($p in $parts | Where-Object { $_ -notmatch '^(x|cap)\d+$' }) {
        $take, $to = $p -split ':'
        Go-Level $take.Substring(0, 5)
        foreach ($n in 1..$repeat) {
            foreach ($cap in $caps) {
                $trim = if ($to) { " to=$to" } else { '' }
                try { Invoke-P "replay take=$take cap=$cap$trim" 120 | Out-Host } catch { Write-Host "ERROR $_" }
            }
        }
    }
} finally {
    Invoke-P 'mode full' | Out-Null
    Invoke-P 'cap 30' | Out-Null
}
exit 0
