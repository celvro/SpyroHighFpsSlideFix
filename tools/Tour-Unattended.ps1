<#
.SYNOPSIS
    Runs the probe's world tour to the end with nobody watching, then compares the framerate passes.

.DESCRIPTION
    The tour plays every recorded stop at every framerate in -Caps: a night's work. This starts the game,
    drops an autotest.txt trigger and follows UE4SS.log; when the game dies or stops making progress it
    restarts and resumes from autotest_progress.txt.

    Everything lands in build\tour\<stamp>\: each launch's UE4SS.log, the launches' CSVs joined into
    autotest.csv and autotest_anims.csv, both comparisons (compare-autotest.txt, compare-anims.txt,
    findings-*.csv) and, when there is an earlier tour, compare-tours.txt. Read those, not the log.
    tourall.stop in the probe folder ends it.

.PARAMETER Caps
    The framerate caps to compare, as a comma list; the first is the baseline. Default "30,30,60,160":
    two passes at 30 show how much a stop differs from itself, its noise floor.

.PARAMETER Scripts
    Only stops with these scripts (the tour's script= option), e.g. walk,enterPlay. Default: all of
    them.

.PARAMETER Levels
    Only these levels (the tour's level= option). For trying the driver out without a night of running.

.PARAMETER StartLevel
    The level the game is pointed at before the first launch. Default LS101 (Spyro 1's first), so a
    full run starts in the first game and swaps forward through the title screen as it goes.

.PARAMETER MaxRestarts
    Restarts allowed before giving up. Default 40: a long run is expected to need some, and each one
    costs under a minute.

.PARAMETER StallMinutes
    Minutes without a stop being played before the run is treated as stuck and restarted. Default 15:
    a first visit to a level plays an intro cutscene, and the travel timeout alone is 90 s.

.PARAMETER Resume
    Carry on from autotest_progress.txt instead of starting the route over. Without it the first
    trigger says "restart".

.PARAMETER NoLead
    Leave out the lead stops (Spyro's own flame, charge, hop and glide at the head of each level), so
    a run plays exactly one stop per character and script.

.PARAMETER AllowTrace
    Run even though the probe's per-frame trace CSV is on, which writes tens of gigabytes in a night.

.EXAMPLE
    .\tools\Tour-Unattended.ps1
    .\tools\Tour-Unattended.ps1 -Caps 30,30,60,160
    .\tools\Tour-Unattended.ps1 -Levels LS101,LS102 -Caps 30,60
    .\tools\Tour-Unattended.ps1 -Resume
#>
param(
    [string[]] $Caps = @('30', '30', '60', '160'),
    [string[]] $Scripts,
    [string[]] $Levels,
    [string] $StartLevel = 'LS101',
    [int] $MaxRestarts = 40,
    [int] $StallMinutes = 15,
    [switch] $Resume,
    [switch] $NoLead,
    [switch] $AllowTrace
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"

$log = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'
$stopFile = Join-Path $ProbeDir 'tourall.stop'
$processNames = @('Spyro-Win64-Shipping', 'Spyro')
$started = Get-Date
$runStamp = $started.ToString('yyyyMMdd_HHmmss')
$runDir = Join-Path $PSScriptRoot "..\build\tour\$runStamp"
$capList = ($Caps -join ',')
$baseline = [int] ($Caps | ForEach-Object { [int] $_ } | Sort-Object | Select-Object -First 1)

if (-not (Test-Path $ProbeDir)) {
    throw "The probe is not deployed: $ProbeDir (run tools\Install-UE4SS.ps1 -ModsOnly -Probe)."
}

$deployedConfig = Join-Path $ProbeDir 'Scripts\config.lua'
if (-not $AllowTrace -and (Test-Path $deployedConfig)) {
    $traceOn = Select-String -Path $deployedConfig -Pattern '^\s*TRACE\s*=\s*true' -Quiet
    if ($traceOn) {
        throw ("The probe's per-frame trace CSV is on (TRACE = true in $deployedConfig). " +
               "A night at 160 FPS writes tens of GB of it and the comparisons do not read it. " +
               'Set TRACE = false there, or pass -AllowTrace.')
    }
}

# With ROW_CAMERA off the camera's distance is NAN, and the tour can't tell when the game takes the camera.
if (Test-Path $deployedConfig) {
    $camOff = Select-String -Path $deployedConfig -Pattern '^\s*ROW_CAMERA\s*=\s*false' -Quiet
    if ($camOff) {
        throw ("ROW_CAMERA is off in $deployedConfig. The tour needs the camera distance to notice that " +
               'the game has taken control of a stop; without it a level that keeps the input is ' +
               'recorded as a standstill. Set ROW_CAMERA = true there.')
    }
}

$null = New-Item -ItemType Directory -Force $runDir
$runDir = (Resolve-Path $runDir).Path
# Left by a previous run, either would stop this one.
Remove-Item $stopFile -Force -ErrorAction SilentlyContinue
Remove-Item (Join-Path $ProbeDir 'autotest.stop') -Force -ErrorAction SilentlyContinue

function Write-Step($text) {
    $line = "[{0:HH:mm:ss}] {1}" -f (Get-Date), $text
    Write-Host $line
    Add-Content -Path (Join-Path $runDir 'driver.log') -Value $line -Encoding ascii
}

function Stop-Game {
    $running = @(Get-Process -Name $processNames -ErrorAction SilentlyContinue)
    foreach ($p in $running) { $null = $p.CloseMainWindow() }
    foreach ($p in $running) {
        if (-not $p.WaitForExit(20000)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
    }
    while (Get-Process -Name $processNames -ErrorAction SilentlyContinue) { Start-Sleep -Seconds 1 }
    # The crash reporter holds the Steam session open and would block the relaunch.
    Get-Process -Name 'CrashReportClient' -ErrorAction SilentlyContinue |
        Stop-Process -Force -ErrorAction SilentlyContinue
}

# "<level> <game index> <save slot>". The probe rewrites it while the game runs: set it with the game closed.
function Set-Resume([string] $level) {
    $game = [int] ($level -replace '^LS(\d).*$', '$1') - 1
    Set-Content -Path (Join-Path $ProbeDir 'resume.txt') -Value "$level $game 0" -Encoding ascii
}

function Write-Trigger([string] $options) {
    [IO.File]::WriteAllText((Join-Path $ProbeDir 'autotest.txt'), $options, [Text.UTF8Encoding]::new($false))
}

# UE4SS truncates its log on every launch, so each launch's is saved before the next one starts.
$launch = 0
function Save-Log {
    if ($launch -lt 1 -or -not (Test-Path $log)) { return }
    $name = 'UE4SS_launch{0:d2}.log' -f $launch
    Copy-Item $log (Join-Path $runDir $name) -Force -ErrorAction SilentlyContinue
}

function Start-Game {
    # Restart-Game.ps1 reports with Write-Host, so ask the log, not its output.
    & (Join-Path $PSScriptRoot 'Restart-Game.ps1') -Wait 300
    if (-not (Get-Process -Name 'Spyro-Win64-Shipping' -ErrorAction SilentlyContinue)) {
        Write-Step '  the game is not running after the restart'
        return $false
    }
    $arrived = @(Select-String -Path $log -Pattern 'resume: (back in|arrived)' -ErrorAction SilentlyContinue)
    if ($arrived.Count -gt 0) {
        Write-Step "  in a level: $(($arrived[-1].Line -split 'SpyroFpsProbe\] ')[-1])"
        return $true
    }
    Write-Step '  the game never reached a level'
    return $false
}

# Returns done / crash / stall / stopped / nothing.
function Watch-Run {
    $seen = 0                       # UE4SS starts the log over each launch, so count from zero
    $lastProgress = Get-Date
    $stops = 0
    while ($true) {
        Start-Sleep -Seconds 10
        if (Test-Path $stopFile) {
            Write-Step '  tourall.stop was set; ending the run'
            Remove-Item $stopFile -Force -ErrorAction SilentlyContinue
            [IO.File]::WriteAllText((Join-Path $ProbeDir 'autotest.stop'), '', [Text.UTF8Encoding]::new($false))
            Start-Sleep -Seconds 3
            return 'stopped'
        }
        if (-not (Get-Process -Name 'Spyro-Win64-Shipping' -ErrorAction SilentlyContinue)) { return 'crash' }
        if (-not (Test-Path $log)) { continue }
        $all = @(Get-Content $log -ErrorAction SilentlyContinue)
        if ($all.Count -lt $seen) { $seen = 0 }
        $new = @($all | Select-Object -Skip $seen)
        $seen = $all.Count
        foreach ($line in $new) {
            if ($line -notmatch 'autotest|igc: \d+ cinematic') { continue }
            $text = ($line -split 'SpyroFpsProbe\] ')[-1]
            if ($text -match '^autotest \d+ FPS ') {
                $stops++
                $lastProgress = Get-Date
                if ($text -notmatch ': played') { Write-Host "    $text" }
                continue
            }
            Write-Host "    $text"
            if ($text -match '^autotest: LS\d+ at \d+ FPS') { $lastProgress = Get-Date }
            if ($text -match '^autotest: done,') { return 'done' }
            if ($text -eq 'autotest: stopped') { return 'stopped' }
            if ($text -match '^autotest: (no stops to run|none of the)') { return 'nothing' }
        }
        if (((Get-Date) - $lastProgress).TotalMinutes -ge $StallMinutes) {
            Write-Step "  $stops stop(s) this launch, then nothing for $StallMinutes min"
            return 'stall'
        }
    }
}

Write-Step "Tour: caps $capList (baseline $baseline FPS), output in $runDir"
if ($Scripts) { Write-Step "  scripts: $($Scripts -join ',')" }
if ($Levels)  { Write-Step "  levels: $($Levels -join ',')" }

# Taken by time, because each launch stamps its own names.
$csvCutoff = (Get-Date).AddSeconds(-5)

$attempt = 0
# A trigger left behind is read the moment the probe loads, before this run's own.
Remove-Item (Join-Path $ProbeDir 'autotest.txt'), (Join-Path $ProbeDir 'review.txt') -ErrorAction SilentlyContinue
$fresh = -not $Resume
$outcome = 'gave up'
while ($attempt -le $MaxRestarts) {
    if ($attempt -gt 0) { Write-Step "restart $attempt of $MaxRestarts" }
    Stop-Game
    Save-Log
    if ($attempt -eq 0) { Set-Resume $StartLevel }
    if (-not (Start-Game)) { $attempt++; continue }
    $launch++

    $options = @()
    if ($fresh) { $options += 'restart' }
    $options += "caps=$capList"
    if ($Levels)  { $options += "level=$($Levels -join ',')" }
    if ($Scripts) { $options += "script=$($Scripts -join ',')" }
    if ($NoLead) { $options += 'nolead' }
    Write-Trigger ($options -join ' ')
    Write-Step "  trigger: $($options -join ' ')"

    $result = Watch-Run
    $fresh = $false                # anything after the first attempt resumes from the progress file
    switch ($result) {
        'done'    { $outcome = 'done' }
        'crash'   { Write-Step '  the game died; restarting and resuming from the progress file' }
        'stall'   { Write-Step '  no progress; restarting' }
        'stopped' { $outcome = 'stopped' }
        'nothing' { $outcome = 'nothing to run'; Write-Step '  the filters matched no stops; not restarting' }
    }
    if ($outcome -ne 'gave up') { break }
    $attempt++
}

Save-Log
Stop-Game
Write-Step "$outcome after $([int]((Get-Date) - $started).TotalMinutes) min and $attempt restart(s)"

function Join-Csvs([string] $pattern, [string] $into) {
    $files = @(Get-ChildItem (Join-Path $ProbeDir $pattern) -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -ge $csvCutoff -and $_.Length -gt 0 } |
        Sort-Object LastWriteTime)
    if ($files.Count -eq 0) { return $null }
    $out = Join-Path $runDir $into
    $first = $true
    foreach ($f in $files) {
        $lines = Get-Content $f.FullName
        if ($lines.Count -eq 0) { continue }
        if ($first) { Set-Content -Path $out -Value $lines -Encoding ascii; $first = $false }
        else { Add-Content -Path $out -Value ($lines | Select-Object -Skip 1) -Encoding ascii }
    }
    if ($first) { return $null }
    Write-Step ("  {0}: {1} row(s) from {2} launch(es)" -f $into,
        (@(Get-Content $out).Count - 1), $files.Count)
    return $out
}

$tourCsv = Join-Csvs 'autotest_2*.csv' 'autotest.csv'
$animCsv = Join-Csvs 'autotest_anims_*.csv' 'autotest_anims.csv'
foreach ($extra in 'autotest_deaths.txt', 'autotest_nohit.txt', 'autotest_progress.txt') {
    Copy-Item (Join-Path $ProbeDir $extra) $runDir -Force -ErrorAction SilentlyContinue
}

# *>&1: the comparisons report with Write-Host, which Tee-Object would not see.
if ($tourCsv) {
    Write-Step 'comparing positions and camera (Compare-Autotest.ps1)'
    & (Join-Path $PSScriptRoot 'Compare-Autotest.ps1') -Path $tourCsv -Baseline $baseline `
        -OutCsv (Join-Path $runDir 'findings-autotest.csv') *>&1 |
        Tee-Object -FilePath (Join-Path $runDir 'compare-autotest.txt')
}
if ($animCsv) {
    Write-Step 'comparing animations (Compare-Anims.ps1)'
    & (Join-Path $PSScriptRoot 'Compare-Anims.ps1') -Path $animCsv -Baseline $baseline `
        -OutCsv (Join-Path $runDir 'findings-anims.csv') *>&1 |
        Tee-Object -FilePath (Join-Path $runDir 'compare-anims.txt')
}

# Only a report: a failure here must not make a finished run look failed.
$previous = @(Get-ChildItem (Split-Path $runDir) -Directory |
    Where-Object { $_.Name -lt $runStamp -and
        ((Test-Path (Join-Path $_.FullName 'autotest.csv')) -or (Test-Path (Join-Path $_.FullName 'findings-autotest.csv'))) } |
    Sort-Object Name -Descending | Select-Object -First 1)
if (($tourCsv -or $animCsv) -and $previous.Count -gt 0) {
    Write-Step "comparing with the previous tour $($previous[0].Name) (Compare-Tours.ps1)"
    try {
        & (Join-Path $PSScriptRoot 'Compare-Tours.ps1') -Old $previous[0].FullName -New $runDir -Baseline $baseline *>&1 |
            Tee-Object -FilePath (Join-Path $runDir 'compare-tours.txt')
    } catch {
        Write-Step "  Compare-Tours.ps1 failed: $($_.Exception.Message)"
    }
}

Write-Host ''
Write-Host "Tour $outcome in $([int]((Get-Date) - $started).TotalMinutes) min. Everything is in:"
Write-Host "  $runDir"
Write-Host '    compare-autotest.txt   stops worst first: how far each pass ends up from the baseline'
Write-Host '    compare-anims.txt      the same for what the characters were animating'
if (Test-Path (Join-Path $runDir 'compare-tours.txt')) {
    Write-Host "    compare-tours.txt      against $($previous[0].Name): findings new, gone, worse, better"
}
Write-Host '    autotest.csv           every sample of every pass, joined'
Write-Host '    UE4SS_launch*.log      each launch, for the trackers own lines'
if ($outcome -eq 'gave up' -or $outcome -eq 'nothing to run') { exit 1 }
