# Usage (game-test script): replays a take with conversations and prints where each text box closed and the run parted.
# -Off leaves the boxes alone (config REPLAY_CLOSE_TALKS). -Keep plays on past the first divergence.
# -Warm 'from=27 to=150' plays that part first: a freshly started game stalls where it loads something for the first time. 
# -Segments 20-30,56-67 plays only those parts, at -Cap and then (with -SegmentCap) at that cap. Queue: -Level <the take's>.
param([Parameter(Mandatory)] [string] $Take, [int] $Cap = 30, [switch] $Off, [switch] $Keep, [string] $Mode, [string] $Warm, [string[]] $Segments, [int] $SegmentCap)
$root = Resolve-Path "$PSScriptRoot\..\..\.."
. "$root\tools\Config.ps1"
$probe = "$root\tools\Invoke-Probe.ps1"
$log = Join-Path $GameDir "Falcon\Binaries\Win64\ue4ss\UE4SS.log"
$from = @(Get-Content $log).Count
if ($Mode) { & $probe "mode $Mode" }
if ($Warm) { & $probe "replay take=$Take cap=$Cap diverge=go $Warm" -Timeout 380 }
$Segments = @($Segments | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
if ($Off) { & $probe "eval require('config').REPLAY_CLOSE_TALKS = false; return 'boxes left alone'" }
$code = 0
if ($Segments) {
    foreach ($c in @($Cap, $SegmentCap) | Where-Object { $_ }) {
        foreach ($s in $Segments) {
            $a, $b = $s -split '-'
            & $probe "replay take=$Take cap=$c from=$a to=$b diverge=go" -Timeout 90
            if ($LASTEXITCODE) { $code = 1 }
        }
    }
} else {
    & $probe ("replay take=$Take cap=$Cap" + $(if ($Keep) { ' diverge=go' })) -Timeout 380
    $code = $LASTEXITCODE
}
if ($Off) { & $probe "eval require('config').REPLAY_CLOSE_TALKS = true; return 'back on'" }
if ($Mode) { & $probe 'mode full' -Quiet | Out-Null }
Get-Content $log | Select-Object -Skip $from | Where-Object { $_ -match 'replay: |textbox|realkeys|dialogue: |rror' }
exit $code
