# Game-test script: replays a take with conversations and prints where each text box closed and the run parted.
# -Off leaves the boxes alone (config REPLAY_CLOSE_TALKS). -Keep plays on past the first divergence. Queue: -Level <the take's>.
param([Parameter(Mandatory)] [string] $Take, [int] $Cap = 30, [switch] $Off, [switch] $Keep, [string] $Mode)
$root = Resolve-Path "$PSScriptRoot\..\..\.."
. "$root\tools\Config.ps1"
$probe = "$root\tools\Invoke-Probe.ps1"
$log = Join-Path $GameDir "Falcon\Binaries\Win64\ue4ss\UE4SS.log"
$from = @(Get-Content $log).Count
if ($Mode) { & $probe "mode $Mode" }
if ($Off) { & $probe "eval require('config').REPLAY_CLOSE_TALKS = false; return 'boxes left alone'" }
& $probe ("replay take=$Take cap=$Cap" + $(if ($Keep) { ' diverge=go' })) -Timeout 380
$code = $LASTEXITCODE
if ($Off) { & $probe "eval require('config').REPLAY_CLOSE_TALKS = true; return 'back on'" }
if ($Mode) { & $probe 'mode full' -Quiet | Out-Null }
Get-Content $log | Select-Object -Skip $from | Where-Object { $_ -match 'replay: |textbox|realkeys|dialogue: |rror' }
exit $code
