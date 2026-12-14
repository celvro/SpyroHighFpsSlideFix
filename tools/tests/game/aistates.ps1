# Game-test script: dumps what one character class's AI exposes for its state machine (aistates.lua).
# Arguments, one string is fine: <LS###>,<class>
#   Request-GameTest.ps1 -Script tools\tests\game\aistates.ps1 -Arguments 'LS305,BP_CFS3339_DivingDuck_C'
param([Parameter(ValueFromRemainingArguments)] [string[]] $Rest)
$ErrorActionPreference = 'Stop'
$parts = @($Rest | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
. "$PSScriptRoot\npcwalk_go.ps1"
Go-Level $parts[0]
$lua = (Resolve-Path "$PSScriptRoot\aistates.lua").Path -replace '\\', '/'
Write-Host (Invoke-P "eval AISTATES_CLASS = '$($parts[1])'; return dofile('$lua')" 60)
exit 0
