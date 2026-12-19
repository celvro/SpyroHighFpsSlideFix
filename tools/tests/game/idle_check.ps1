# Game-test script: the probe's activity.txt (docs/gametest.md, idle check). Queue: -Level LS102 -Timeout 120.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\..\Config.ps1')
. (Join-Path $PSScriptRoot '..\..\GameTest.ps1')
$probe = Join-Path $PSScriptRoot '..\..\Invoke-Probe.ps1'
$file = Join-Path $ProbeDir 'activity.txt'
function Now { [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() }
function Read-Activity { $t = [IO.File]::ReadAllText($file).Trim(); "  activity.txt: $t (now $(Now))" | Write-Host; $t }
$ok = $true
function Check([bool] $cond, [string] $what) { if ($cond) { "PASS $what" } else { "FAIL $what"; $script:ok = $false } }

$null = & $probe 'replay-reset' -Timeout 60 -Quiet
$a = Read-Activity
Start-Sleep -Seconds 18
$b = Read-Activity
$v = Get-IdleVerdict $b (Now) 15
Check ($v -ne $null) "standing still 18 s is idle ($(if ($v) { "$($v.seconds) s, last: $($v.what)" } else { 'no verdict' }))"
Check (([long]$b.Split(' ')[0]) -ge (Now) - 2) 'the file is written every second'

& $probe 'teleport 0 0 50 rel' -Timeout 15 -Quiet | Write-Host
Start-Sleep -Seconds 2
$c = Read-Activity
Check ((Get-IdleVerdict $c (Now) 15) -eq $null -and $c -match 'player moved') 'a teleport counts as the player moving'

& $probe 'wait 40 checking the wait command' -Timeout 15 -Quiet | Write-Host
Start-Sleep -Seconds 18
$d = Read-Activity
Check ((Get-IdleVerdict $d (Now) 15) -eq $null -and $d -match 'checking the wait command') 'a declared wait keeps it from counting as idle'
if (-not $ok) { exit 1 }
