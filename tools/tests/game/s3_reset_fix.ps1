# Proof for lib/levelreset.lua (2026-12-14), one level per run.
#   Boss arena (LS326 Scorch's Pit), queue:
#     .\tools\Request-GameTest.ps1 -Script tools\tests\game\s3_reset_fix.ps1 -Level LS326 -Timeout 280
#   Mid-fight, Home re-enters the arena by travel and records once it has settled. The short take is then
#   replayed at 30 FPS, which re-enters the arena the same way. The script logs the characters after each
#   re-entry.
#   Hub (LS319 Evening Lake), queue with -Arguments '-Level','LS319':
#   - First, where the airships' triggers are and whether Spyro overlaps one at the spot where the 2026-12-13
#     reset failed.
#   - Then Spyro is put on the first airship and Home pressed there: the reset should refuse, or, if the
#     airship takes him away, the log shows it.
param([string] $Level = 'LS326', [int] $Wait = 15)
$ErrorActionPreference = 'Continue'
$root = Join-Path $PSScriptRoot '..\..'
$probe = Join-Path $root 'Invoke-Probe.ps1'
. (Join-Path $root 'Config.ps1')
function P([string] $c, [int] $t = 30) { "> $c"; & $probe $c -Timeout $t }
$log = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'
$started = Get-Date

if ($Level -eq 'LS326') {
    "===== in the fight, $Wait s after the restart"
    Start-Sleep $Wait
    P 'state'; P 'characters'
    "===== Home: reset by re-entry, then record"
    P 'replay-record start' 90
    P 'state'; P 'characters'
    Start-Sleep 8
    $stop = P 'replay-record stop'
    $stop
    $take = ([regex]::Match(($stop -join "`n"), 'take=(\S+)')).Groups[1].Value
    if ($take) {
        "===== replay $take at 30"
        P "replay take=$take cap=30" 120
        P 'state'; P 'characters'
    } else { "no take saved" }
} else {
    $airships = "eval local t = {} for _, a in ipairs(FindAllOf('BP_AirshipController_C') or {}) do local l = a:K2_GetActorLocation() local r = -1 pcall(function() r = a.SphereComponent:GetScaledSphereRadius() end) t[#t + 1] = string.format('%s at %.0f %.0f %.0f r=%.0f overlap=%s', a:GetFName():ToString(), l.X - 300000, l.Y + 300000, l.Z, r, tostring(pawn:IsOverlappingActor(a))) end return table.concat(t, '; ')"
    $overlap = "eval return tostring(require('lib.levelreset').transportOverlap(pawn))"
    "===== at the spot of the 2026-12-13 failure"
    P 'teleport -1810.7 541.5 260 yaw=-90 rel'
    Start-Sleep 2
    P $airships; P $overlap
    "===== on the first airship (BP_AirshipController1)"
    P 'teleport -1812.6 730.8 300 yaw=-90 rel'
    Start-Sleep 3
    P 'state'; P $airships; P $overlap
    "===== Home there"
    P 'replay-record start' 15 # refused: no answer, times out
    Start-Sleep 5
    P 'state'
    P 'replay-record stop'
}
"===== UE4SS.log"
Get-Content $log | Where-Object { $_ -match 'levelreset|replay: |reload:|travel:|settle:|camlevel|error' } |
    Where-Object { $_ -match '^\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)' -and [datetime]$Matches[1] -ge $started.AddSeconds(-2) } |
    Select-Object -Last 60
