# Game-test script: clips and contact sheets of one stretch of a take, its text boxes left alone and closed, at each cap.
param([Parameter(Mandatory)] [string] $Take, [string] $Part = 'to=10', [string] $Caps = '30,320')
$ErrorActionPreference = 'Stop'
foreach ($cap in $Caps -split ',') {
    foreach ($close in 'false', 'true') {
        $name = if ($close -eq 'true') { 'on' } else { 'off' }
        & .\tools\Invoke-Probe.ps1 "eval require('config').REPLAY_CLOSE_TALKS = $close; return 'close boxes: $close'"
        & .\tools\Record-Clip.ps1 -Start -Label "$cap FPS, close text boxes $name" -Out "talk_${cap}_$name.mp4"
        try { & .\tools\Invoke-Probe.ps1 "replay take=$Take cap=$cap diverge=go $Part" -Timeout 60 } finally { & .\tools\Record-Clip.ps1 -Stop }
    }
}
