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

.PARAMETER Only
    Names from the list (wall-slide, lava-lizard, buzz, fire-dragon), or a level (LS320) for a take of anything there.

.PARAMETER List
    Return the list instead.
#>
[CmdletBinding()]
param([Parameter(Position = 0)] [string[]] $Only, [switch] $List)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"
. "$PSScriptRoot\GameTest.ps1"

$takes = @(
    @{ name = 'wall-slide'; level = 'LS204'; fix = 'FIX_WALL_SLIDE'
       do = 'Find a long straight wall. Charge ALONG it at a shallow angle (stick steady, ~30 deg into it) for 2-3 s, let go, then charge HEAD-ON into a wall. About 15 s. Do not die.' }
    @{ name = 'lava-lizard'; level = 'LS212'; fix = 'FIX_LIZARD_STEPS'
       do = 'Go to the lava lizard orb mission (the cavemen), stand still. Press Home just BEFORE you start the mission, start it, then do not move while the lizards walk to the cavemen over the two steps (~15 s, until the long-route lizard has arrived).' }
    @{ name = 'buzz'; level = 'LS308'; fix = 'FIX_BUZZ_CHARGE_RUN, FIX_SHEILA_BUZZ_WALK'
       do = "Buzz's Dungeon: press Home just before the fight starts, then play the first ~40 s: dodge his charge runs and rolls, let Sheila patrol and stomp. Covers Buzz and Sheila (sheila-buzz)." }
    @{ name = 'fire-dragon'; level = 'LS322'; fix = 'FIX_DRAGON_SEGMENTS'
       do = 'Fireworks Factory: press Home just before you walk into the fire-dragon fight, start it, then stand where you can see a dragon fly past for ~15 s.' }
)
if ($List) { return $takes | ForEach-Object { [pscustomobject]$_ } }
if ($Only) {
    $Only = @($Only | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $takes = @($takes | Where-Object { $Only -contains $_.name }) +
        @($Only | Where-Object { $_ -match '^LS[123]\d\d$' } | ForEach-Object { @{ name = $_; level = $_; fix = 'any take'; do = 'Play what you want recorded.' } })
}

$probe = Join-Path $PSScriptRoot 'Invoke-Probe.ps1'
function Probe([double] $timeout, [string[]] $words) {
    $out = & $probe -Quiet -Timeout $timeout @words 2>&1 | ForEach-Object { "$_" }
    [pscustomobject]@{ code = $LASTEXITCODE; text = ($out -join "`n").Trim() }
}

function Wait-Recording([string] $want) {
    while ((Probe 30 @('eval', 'require("tools.replay").recording()')).text -ne $want) {
        if (-not @(Get-GameProcesses -Names 'Spyro-Win64-Shipping').Count) { throw 'The game closed before the take was saved.' }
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
    foreach ($t in $takes) {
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
        $null = Probe 30 @('cap', '30')
        $before = (Probe 30 @('eval', 'require("tools.replay").lastSaved()')).text
        Write-Host "  30 FPS set. $($t.do)" -ForegroundColor Yellow
        Write-Host '  Press Home in the game to start recording, Home again to stop.'
        Wait-Recording 'true'
        Write-Host '  recording ...' -ForegroundColor Green
        Wait-Recording 'false'
        $after = (Probe 30 @('eval', 'require("tools.replay").lastSaved()')).text
        if ($after -eq $before -or $after -notmatch 'id=(LS\d{3}_\d{8}_\d{6})') { Write-Warning "  no new take saved ($after)"; continue }
        $id = $Matches[1]
        New-Item -ItemType Directory -Force (Join-Path $PSScriptRoot 'takes') | Out-Null
        foreach ($suffix in '_inputs.csv', '_ref.csv') {
            $src = Join-Path $ProbeDir "replay_$id$suffix"
            if (Test-Path -LiteralPath $src) { Copy-Item -LiteralPath $src (Join-Path $PSScriptRoot 'takes') }
        }
        Write-Host "  saved $id ($after), copied to tools\takes" -ForegroundColor Green
        $saved += "$($t.name) $id"
    }
} finally {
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
