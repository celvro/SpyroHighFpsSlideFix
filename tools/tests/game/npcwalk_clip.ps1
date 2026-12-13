# Game-test script (npcwalk generalization, exclusive): one video clip of a take at one cap, after
# npcwalk_go.ps1's settled travel (queued without -Level: the coordinator's swap-then-travel crashed).
# Arguments, one string is fine: <take>,<cap>,<label words...>
param([Parameter(ValueFromRemainingArguments)] [string[]] $Rest)
$ErrorActionPreference = 'Stop'
$parts = @($Rest | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
$take, $cap = $parts[0], [int]$parts[1]
$label = ($parts[2..($parts.Count - 1)] -join ' ')
. "$PSScriptRoot\npcwalk_go.ps1"
if ($take -match '^(LS\d{3})_') { Go-Level $Matches[1] }
& .\tools\Record-Clip.ps1 -Replay -Take $take -Cap $cap -Out "${take}_cap$cap.mp4" -Label $label -Timeout 180
exit $LASTEXITCODE
