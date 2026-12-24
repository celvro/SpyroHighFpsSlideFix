<#
.SYNOPSIS
    Walks the player through the regression takes only a person can record (docs/regressions.md, "Takes to
    record by hand"): travels to each level in turn, sets 30 FPS, says what to play, and notices the Home
    presses that start and stop each take. The takes are copied into tools\takes\.

.DESCRIPTION
    Run it in a terminal of its own with the game running (the probe deployed). If the game test coordinator
    runs, this pauses it (build\gametest\pause), waits for the test in progress to end, and lifts the pause
    when it is done, so nobody's test restarts the game under you.

    For each take:
      1. the script travels there (swapping game when needed) and sets the cap to 30;
      2. read the instruction it prints, get into position, press Home in the game (the probe resets the
         level and starts recording once Spyro has settled: the overlay shows [REC]);
      3. play what it says, press Home again. The script picks the take up, copies it and moves on.
    Ctrl+C stops between takes; -Only reruns some.

    The pad goes through the standard filter (tools\PadFilter.ps1) the whole time. A take with `pad` is a pad session
    (docs\pad-replay.md): it also catches talking, races and other characters, starts from a copy of the save taken
    first (build\saves\<name>-<stamp>), and is named in tools\takes\names.txt.

.PARAMETER Only
    Names from the list (-List), the start of several (lostfleet: all of them in turn), or a level (LS320) for a take
    of anything there.

.PARAMETER List
    Return the list instead.
#>
[CmdletBinding()]
param([Parameter(Position = 0)] [string[]] $Only, [switch] $List)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"
. "$PSScriptRoot\GameTest.ps1"
. "$PSScriptRoot\PadFilter.ps1"

$takes = @(
    @{ name = 'wall-slide'; level = 'LS204'; fix = 'FIX_WALL_SLIDE'
       do = 'Find a long straight wall. Charge ALONG it at a shallow angle (stick steady, ~30 deg into it) for 2-3 s, let go, then charge HEAD-ON into a wall. About 15 s. Do not die.' }
    @{ name = 'lava-lizard'; level = 'LS212'; fix = 'FIX_LIZARD_STEPS'
       do = 'Go to the lava lizard orb mission (the cavemen), stand still. Press Home just BEFORE you start the mission, start it, then do not move while the lizards walk to the cavemen over the two steps (~15 s, until the long-route lizard has arrived).' }
    @{ name = 'buzz'; level = 'LS308'; fix = 'FIX_BUZZ_CHARGE_RUN, FIX_SHEILA_BUZZ_WALK'
       do = "Buzz's Dungeon: press Home just before the fight starts, then play the first ~40 s: dodge his charge runs and rolls, let Sheila patrol and stomp. Covers Buzz and Sheila (sheila-buzz)." }
    @{ name = 'fire-dragon'; level = 'LS322'; fix = 'FIX_DRAGON_SEGMENTS'
       do = 'Fireworks Factory: press Home just before you walk into the fire-dragon fight, start it, then stand where you can see a dragon fly past for ~15 s.' }
    @{ name = 'lostfleet-sololap'; level = 'LS320'; fix = 'skateboard laps and skill point'; pad = $true; cap = 0
       do = 'Stand still beside Hunter, press Home, start the solo skateboard run for the skill point (its record is reset, so you can earn it again). Halfway round lap 1 crash on purpose just before a gate and push forward as Spyro comes back; again just after another gate. Then finish and beat the time.' }
    @{ name = 'lostfleet-wipeout30'; level = 'LS320'; fix = 'skateboard wipeouts'; pad = $true; cap = 30
       do = 'Stand still, press Home, skate for about 2 minutes without trying to crash.' }
    @{ name = 'lostfleet-wipeoutfast'; level = 'LS320'; fix = 'skateboard wipeouts'; pad = $true; cap = 0
       do = 'The same route again for about 2 minutes, now at full framerate.' }
    @{ name = 'lostfleet-hunterrace'; level = 'LS320'; fix = 'FIX_NPC_WALK (Hunter)'; pad = $true; cap = 30
       do = 'Stand still beside Hunter, press Home, race him to the end, talk to him again, then let go of the pad for 10 seconds.' }
)
if ($List) { return $takes | ForEach-Object { [pscustomobject]$_ } }
if ($Only) {
    $Only = @($Only | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $takes = @($takes | Where-Object { $n = $_.name; @($Only | Where-Object { $n -eq $_ -or $n -like "$_-*" }).Count }) +
        @($Only | Where-Object { $_ -match '^LS[123]\d\d$' } | ForEach-Object { @{ name = $_; level = $_; fix = 'any take'; do = 'Play what you want recorded.' } })
}

$probe = Join-Path $PSScriptRoot 'Invoke-Probe.ps1'
function Probe([double] $timeout, [string[]] $words) {
    $out = & $probe -Quiet -Timeout $timeout @words 2>&1 | ForEach-Object { "$_" }
    [pscustomobject]@{ code = $LASTEXITCODE; text = ($out -join "`n").Trim() }
}

function Test-GameOpen { @(Get-GameProcesses -Names 'Spyro-Win64-Shipping').Count -gt 0 }
function Wait-Recording([string] $want) {
    while ((Probe 30 @('eval', "require('tools.$tool').recording()")).text -ne $want) {
        if (-not (Test-GameOpen)) { throw 'The game closed before the take was saved.' }
        Start-Sleep -Milliseconds 500
    }
}

# The coordinator owns the game while it runs: hold its queue for the session, unless it started this one.
$pausedHere = $false
$hb = if (-not $env:SPYRO_GAMETEST_ID) { Get-GameTestCoordinator }
if ($hb) {
    $pause = Get-GameTestPath 'pause'
    if (-not (Test-Path -LiteralPath $pause)) {
        [IO.File]::WriteAllText($pause, "held by tools\Record-RegressionTakes.ps1 (recording regression takes by hand)")
        $pausedHere = $true
    }
    while ((Get-GameTestCoordinator).current) { Write-Host "waiting for test $((Get-GameTestCoordinator).current) to finish ..."; Start-Sleep -Seconds 10 }
}

$saved = @()
try {
    Start-PadFilter
    foreach ($t in $takes) {
        if ($saved.Count -and -not (Test-GameOpen)) { break }
        $tool = if ($t.pad) { 'padtake' } else { 'replay' }
        Write-Host ''
        Write-Host "=== $($t.name) ($($t.fix)) in $($t.level)" -ForegroundColor Cyan
        $st = Probe 150 @('state')
        if ($st.code -ne 0) { throw "the probe does not answer ($($st.text)): is the game running?" }
        $here = if ($st.text -match 'level=(\S+)') { $Matches[1] } else { '' }
        if ($here -ne $t.level) {
            if ($here -notmatch '^LS(\d)' -or $Matches[1] -ne $t.level.Substring(2, 1)) {
                Write-Host "  swapping to Spyro $($t.level.Substring(2, 1)) ..."
                $r = Probe 240 @('swap', $t.level.Substring(2, 1)); if ($r.code -ne 0) { throw "swap: $($r.text)" }
            }
            Write-Host "  travelling to $($t.level) ..."
            $r = Probe 240 @('travel', $t.level); if ($r.code -ne 0) { throw "travel: $($r.text)" }
        }
        $cap = if ($null -ne $t.cap) { $t.cap } else { 30 }
        $null = Probe 30 @('mode', 'full')
        $null = Probe 30 @('cap', "$cap")
        $null = Probe 30 @('pad-record', "home=$([int] [bool] $t.pad)")
        if ($t.pad) { & "$PSScriptRoot\Save-GameSnapshot.ps1" ("{0}-{1:yyyyMMdd-HHmmss}" -f $t.name, (Get-Date)) 3>$null 6>$null }
        $before = (Probe 30 @('eval', "require('tools.$tool').lastSaved()")).text
        Write-Host "  $(if ($cap) { "$cap FPS" } else { 'Full framerate' }) set. $($t.do)" -ForegroundColor Yellow
        Write-Host '  Press Home in the game to start recording, Home again to stop.'
        Wait-Recording 'true'
        Write-Host '  recording ...' -ForegroundColor Green
        Wait-Recording 'false'
        $after = (Probe 30 @('eval', "require('tools.$tool').lastSaved()")).text
        if ($after -eq $before -or $after -notmatch '(LS\d{3}_\d{8}_\d{6})') { Write-Warning "  no new take saved ($after)"; continue }
        $id = $Matches[1]
        $to = if ($t.pad) { Join-Path $RepoRoot "build\padsessions\$($t.name)_$id" } else { Join-Path $PSScriptRoot 'takes' }
        New-Item -ItemType Directory -Force $to | Out-Null
        $files = if ($t.pad) { "pad_$id.csv", "pad_${id}_ref.csv", '..\..\UE4SS.log' } else { "replay_${id}_inputs.csv", "replay_${id}_ref.csv" }
        foreach ($f in $files) { Copy-Item -LiteralPath (Join-Path $ProbeDir $f) $to -ErrorAction SilentlyContinue }
        if ($t.pad) {
            $names = Join-Path $PSScriptRoot 'takes\names.txt'
            $taken = @([IO.File]::ReadAllLines($names) | Where-Object { $_ -match "^$($t.name)(-\d+)?\s" }).Count
            $name = if ($taken) { "$($t.name)-$($taken + 1)" } else { $t.name }
            [IO.File]::AppendAllText($names, ("{0,-28} {1}  hand-played pad session: {2}`n" -f $name, $id, $t.fix))
        }
        Write-Host "  saved $id, copied to $to" -ForegroundColor Green
        $saved += "$($t.name) $id"
    }
} finally {
    Stop-PadFilter
    if ($pausedHere) { Remove-Item -LiteralPath (Get-GameTestPath 'pause') -ErrorAction SilentlyContinue }
    if ($saved.Count) {
        $out = Join-Path $RepoRoot 'build\regressions'
        New-Item -ItemType Directory -Force $out | Out-Null
        $file = Join-Path $out ("recorded_{0:yyyyMMdd_HHmmss}.txt" -f (Get-Date))
        [IO.File]::WriteAllLines($file, [string[]]$saved)
        Write-Host ''
        Write-Host "Recorded: $($saved -join '; ') (list in $file). Tell Claude these ids." -ForegroundColor Cyan
    }
}
if (-not $saved.Count) { exit 1 }
