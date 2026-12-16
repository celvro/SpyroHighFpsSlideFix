# One video clip of a take at one cap, exclusive. One string is fine: <take>,<cap>,<label words...>
param([Parameter(ValueFromRemainingArguments)] [string[]] $Rest)
$ErrorActionPreference = 'Stop'
$parts = @($Rest | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
$take, $cap = $parts[0], [int]$parts[1]
$label = ($parts[2..($parts.Count - 1)] -join ' ')
. "$PSScriptRoot\npcwalk_go.ps1"
if ($take -match '^(LS\d{3})_') { Go-Level $Matches[1] }
# One unrecorded run first: a run that switches characters is black in the clip.
Invoke-P "replay take=$take cap=30" 120 | Out-Null
& .\tools\Record-Clip.ps1 -Replay -Take $take -Cap $cap -Out "${take}_cap$cap.mp4" -Label $label -Timeout 180
exit $LASTEXITCODE
