# Game-test script: the regression suite's entries for one level, reached with npcwalk_go.ps1's settled
# swap and travel. Arguments (one string is fine): <LS###>,<entry>[,<entry>...]
param([Parameter(ValueFromRemainingArguments)] [string[]] $Rest)
. "$PSScriptRoot\npcwalk_go.ps1"
$parts = @($Rest | ForEach-Object { $_ -split '[,\s]+' } | Where-Object { $_ })
Go-Level $parts[0]
& "$PSScriptRoot\..\..\Test-Regressions.ps1" ($parts[1..($parts.Count - 1)] -join ',')
exit $LASTEXITCODE
