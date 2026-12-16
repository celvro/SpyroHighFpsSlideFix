# Dumps what one character class's AI exposes for its state machine. One string is fine: <LS###>,<class>
param([Parameter(ValueFromRemainingArguments)] [string[]] $Rest)
$ErrorActionPreference = 'Stop'
$parts = @($Rest | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
. "$PSScriptRoot\npcwalk_go.ps1"
Go-Level $parts[0]
$lua = (Resolve-Path "$PSScriptRoot\aistates.lua").Path -replace '\\', '/'
Write-Host (Invoke-P "eval AISTATES_CLASS = '$($parts[1])'; return dofile('$lua')" 60)
exit 0
