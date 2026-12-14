<#
.SYNOPSIS
    Restarts Spyro Reignited Trilogy and puts the probe back in the level it was in.

.DESCRIPTION
    Closes the game (the window first, then the process if it doesn't go), arms the probe's resume
    (resume.go next to its resume.txt note) and starts the game again. The game only saves which level
    was loaded at an autosave or a menu quit, so closing it this way loses that; the probe writes its
    own note every few seconds instead and, with resume.go set, drives the title screen itself:
    "start game"(game index, save slot), then travel to the noted level (ue4ss/DevMods/SpyroFpsProbe/
    Scripts/lib/resume.lua).

    A test run in progress (the world tour in tools/worldtour/, tools/spawntest.lua) picks itself up from its own
    progress file once the level is back, so restarting is all that is needed to carry on.

    Needs the probe deployed: tools\Install-UE4SS.ps1 -Probe.

.PARAMETER NoResume
    Just restart: don't arm the resume, so the game sits at the title screen.

.PARAMETER ViaSteam
    Launch through the Steam store entry instead of running the shipping exe directly. The direct launch
    is the default so a restart does not wait for Steam to finish with the last run.

.PARAMETER SteamSettle
    Seconds to wait after the game is gone before starting it again (default 15). Steam keeps the game
    marked as running for a moment, and a launch in that window fails with "Game already running".

.PARAMETER Wait
    Seconds to wait for the level to come back before returning (default 180). The log line to look for
    is "resume: back in LS###" or "resume: arrived".

.EXAMPLE
    .\tools\Restart-Game.ps1
#>
param(
    [string] $ModName = 'SpyroFpsProbe',
    [int] $AppId = 996580,
    [switch] $NoResume,
    [switch] $ViaSteam,
    [int] $SteamSettle = 15,
    [int] $Wait = 180,
    # Runs once the game is closed and Steam has let go, before it starts again: the game test coordinator
    # deploys a checkout here (never deploy into a running game, CLAUDE.md).
    [scriptblock] $WhileClosed
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"
. "$PSScriptRoot\GameTest.ps1"
Assert-GameFree 'Restart-Game.ps1'

# The Steam entry starts "Spyro.exe", which launches the game itself as "Spyro-Win64-Shipping.exe";
# both have to go, or Steam thinks the game is still running and the relaunch does nothing. Only this
# game folder's processes: a game copy (tools\New-GameCopy.ps1) runs under the same names.
$probeDir = Join-Path $GameDir "Falcon\Binaries\Win64\ue4ss\Mods\$ModName"
if (-not (Test-Path $probeDir)) { throw "Probe not deployed: $probeDir (run tools\Install-UE4SS.ps1 -Probe)" }
# Steam's store entry starts the install, never a copy.
if ($GameCopy -and $ViaSteam) { throw "-ViaSteam starts the Steam install, not the game copy in $GameDir." }
# A copy starts directly with steam_appid.txt and never waits on Steam's session (it started 5 s after a
# failed launch while the install ran, 2026-12-12, docs/multicopy.md), so it needs no long settle.
if ($GameCopy -and -not $PSBoundParameters.ContainsKey('SteamSettle')) { $SteamSettle = 3 }

# Steam logs in logs\gameprocess_log.txt when it stops tracking each of the game's processes, "AppID 996580 no
# longer tracking PID <pid>", about 9 s after the process has gone; a launch before that lands in Steam's "Game
# already running" window and one after it works (seen 5-6 s after, 2026-12-13, docs/restart-loop.md). Game
# copies are tracked under the same app id, so the line to wait for is the closed processes' own, not "Remove
# 996580 from running list", which only comes once every copy is gone. The fixed -SteamSettle is the fallback
# when the log cannot be read (at most -SteamSettle + 10 s either way). A copy keeps its short fixed settle.
# Only the Steam install has a Steam folder three levels up; a copy (C:\SpyroCopies\<name>) runs out of path.
$steamRoot = if (-not $GameCopy) { Split-Path (Split-Path (Split-Path $GameDir)) }
$steamLog = if ($steamRoot) { Join-Path $steamRoot 'logs\gameprocess_log.txt' }
$STEAM_MARGIN = 1.0
# How many of $pids Steam has not yet logged as no longer tracked, or -1 if the log is unreadable.
function Get-SteamStillTracked([int[]] $pids) {
    if (-not $steamLog -or -not (Test-Path -LiteralPath $steamLog)) { return -1 }
    try {
        $fs = [IO.File]::Open($steamLog, 'Open', 'Read', 'ReadWrite')
        try {
            $fs.Seek([Math]::Max(0, $fs.Length - 65536), 'Begin') | Out-Null
            $tail = (New-Object IO.StreamReader($fs)).ReadToEnd()
        } finally { $fs.Close() }
    } catch { return -1 }
    return @($pids | Where-Object { $tail -notmatch "AppID $AppId no longer tracking PID $_\b" }).Count
}
# While a game copy runs under the same app id, Steam logs the launcher's (Spyro.exe) exit about 5 s after the
# close but the shipping exe's only at its next process change, which is the next launch: every main restart
# then waited out the timeout below, 25 s, and the launch after it always worked with the old shipping exe
# still tracked (2026-12-13, 11 main restarts in a row in batch mode). So the launcher's line is enough: it
# comes with the shipping exe's when no copy runs, and on its own when one does.
function Wait-SteamRelease([int[]] $pids, [int[]] $launcherPids) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    if ($GameCopy -or -not $pids -or (Get-SteamStillTracked $pids) -lt 0) {
        Write-Host "Waiting ${SteamSettle}s for Steam to release the game session..."
        Start-Sleep -Seconds $SteamSettle
        return
    }
    Write-Host 'Waiting for Steam to stop tracking the game (logs\gameprocess_log.txt)...'
    while ((Get-SteamStillTracked $pids) -gt 0) {
        if ($launcherPids -and (Get-SteamStillTracked $launcherPids) -eq 0) {
            Start-Sleep -Seconds $STEAM_MARGIN
            Write-Host ("Steam let go of the launcher after {0:N1} s (a game copy runs, so the game's own exit is logged later)." -f $sw.Elapsed.TotalSeconds)
            return
        }
        if ($sw.Elapsed.TotalSeconds -gt $SteamSettle + 10) {
            Write-Warning "Steam still tracks the game after $([int] $sw.Elapsed.TotalSeconds) s; starting anyway."
            return
        }
        Start-Sleep -Milliseconds 250
    }
    Start-Sleep -Seconds $STEAM_MARGIN
    Write-Host ("Steam let go after {0:N1} s." -f $sw.Elapsed.TotalSeconds)
}

# Closing the game sometimes faults in Steam's crashhandler64.dll on the way out, which looks like a crash
# to tools\Watch-Game.ps1; this stamp tells it the restart was meant.
$stamp = Join-Path $probeDir 'restart.stamp'
Set-Content -Path $stamp -Value (Get-Date -Format o) -Encoding ascii

$running = @(Get-GameProcesses)
$closedPids = @($running | ForEach-Object Id)
$closedLaunchers = @($running | Where-Object ProcessName -eq 'Spyro' | ForEach-Object Id)
if ($running) {
    foreach ($p in $running) {
        Write-Host "Closing $($p.ProcessName) (pid $($p.Id))..."
        # CloseMainWindow is the same as clicking the X: the game still does not save the loaded level,
        # but it shuts down cleanly, which keeps the save file itself intact.
        $null = $p.CloseMainWindow()
    }
    foreach ($p in $running) {
        if (-not $p.WaitForExit(20000)) {
            Write-Host "$($p.ProcessName) did not close; stopping the process."
            Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
            $null = $p.WaitForExit(20000)
        }
    }
} else {
    Write-Host 'The game is not running.'
}
# The exe asks Steam to launch it, and Steam keeps the game marked as running for a while after the
# process is gone; launching in that window fails with "Game already running" and nothing starts. So wait
# for the processes to disappear and then give Steam time to let go.
while (@(Get-GameProcesses).Count) { Start-Sleep -Milliseconds 250 }
# The deploy goes first: the processes are gone, and the wait for Steam usually covers it.
if ($WhileClosed) { & $WhileClosed }
Wait-SteamRelease $closedPids $closedLaunchers

$note = Join-Path $probeDir 'resume.txt'
function Set-ResumeArmed {
    if ($NoResume) {
        Remove-Item (Join-Path $probeDir 'resume.go') -ErrorAction SilentlyContinue
    } elseif (Test-Path $note) {
        Set-Content -Path (Join-Path $probeDir 'resume.go') -Value '' -Encoding utf8
    }
}
if ($NoResume) { Set-ResumeArmed }
elseif (Test-Path $note) { Write-Host "Resuming: $(Get-Content $note -TotalCount 1)"; Set-ResumeArmed }
else { Write-Warning "No $note yet, so the game will stop at the title screen." }

# The shipping exe directly, so a restart doesn't wait on Steam finishing with the last run (Steam itself
# stays running, and Steam's own overlay and cloud sync are skipped). -ViaSteam goes through the store
# entry instead, which is what a player does.
#
# A game copy passes its own arguments ($GameArgs: its own Saved folder) and is started through its own
# Spyro.exe (the bootstrap launcher the Steam entry runs) with the environment Steam gives a game: started
# as the shipping exe itself it dies 75 s in, every time, with an access violation at
# Spyro-Win64-Shipping.exe+0x2623 inside a SHA-1 routine (a DRM check), with or without that environment or
# -nosteam; through the launcher it keeps running (docs/multicopy.md, 2026-12-12).
$exe = $GameExe
$direct = -not $ViaSteam -and (Test-Path $exe)
$steamEnv = @{ SteamAppId = "$AppId"; SteamGameId = "$AppId"; SteamClientLaunch = '1'; SteamEnv = '1'; SteamOverlayGameId = "$AppId" }
function Start-GameDirect {
    if ($GameCopy) {
        $launcher = Join-Path $GameDir 'Spyro.exe'
        if (-not (Test-Path $launcher)) { throw "No Spyro.exe in the copy $GameDir (make it again: tools\New-GameCopy.ps1 -Name $($GameCopy.name) -Refresh)" }
        # Copies draw as little as they can (Config.ps1 Set-LowGraphics), unless made with -Graphics keep.
        if ("$($GameCopy.graphics)" -ne 'keep') { Set-LowGraphics (Join-Path $SavedDir 'Config\WindowsNoEditor') }
        Write-Host "Starting $launcher $($GameArgs -join ' ')..."
        foreach ($k in $steamEnv.Keys) { Set-Item "Env:\$k" $steamEnv[$k] }
        try { Start-Process -FilePath $launcher -ArgumentList (@($GameArgs) + '-nohmd') -WorkingDirectory $GameDir }
        finally { foreach ($k in $steamEnv.Keys) { Remove-Item "Env:\$k" -ErrorAction SilentlyContinue } }
        return
    }
    # The install the same way: its own Spyro.exe with Steam's environment, in a window. Its shipping exe
    # started directly quits at once (exit 53, as a copy without steam_appid.txt does) and only the Steam
    # fallback below ever brought it up, a minute later and fullscreen. SPYRO_MAIN_WINDOW is the game area
    # as x,y,width,height (default 8,31,640,480: the top-left corner, 640x480 inside its frame); "none" leaves
    # the window to the game's own settings.
    $launcher = Join-Path $GameDir 'Spyro.exe'
    if (Test-Path $launcher) {
        # -nohmd: Steam adds it from the game's launch options, so the game starts the same either way. (It is not
        # what kept the window: tools\tests\Test-WindowMode.ps1 showed the ini below is.)
        $mainArgs = @('-nohmd')
        $spec = if ($env:SPYRO_MAIN_WINDOW) { $env:SPYRO_MAIN_WINDOW } else { '8,31,640,480' }
        if ($spec -ne 'none') {
            $w = @($spec -split ',' | ForEach-Object { [int]$_.Trim() })
            $mainArgs += @('-windowed', "-ResX=$($w[2])", "-ResY=$($w[3])", "-WinX=$($w[0])", "-WinY=$($w[1])")
            # The arguments alone are not enough: the game applies its saved display settings once it is up,
            # and an ini without FullscreenMode (as it rewrites it) puts it back to fullscreen. Copies keep
            # FullscreenMode=2 in theirs (New-GameCopy.ps1), so the install's gets the same before each launch.
            Set-WindowedUserSettings (Join-Path $SavedDir 'Config\WindowsNoEditor\GameUserSettings.ini') $w[2] $w[3]
        }
        Write-Host "Starting $launcher $($mainArgs -join ' ')..."
        foreach ($k in $steamEnv.Keys) { Set-Item "Env:\$k" $steamEnv[$k] }
        try {
            if ($mainArgs.Count) { Start-Process -FilePath $launcher -ArgumentList $mainArgs -WorkingDirectory $GameDir }
            else { Start-Process -FilePath $launcher -WorkingDirectory $GameDir }
        } finally { foreach ($k in $steamEnv.Keys) { Remove-Item "Env:\$k" -ErrorAction SilentlyContinue } }
        return
    }
    Write-Host "Starting $exe..."
    Start-Process -FilePath $exe -WorkingDirectory (Split-Path -Parent $exe)
}
# FullscreenMode 2 (windowed) at width x height in a GameUserSettings.ini, other lines kept.
function Set-WindowedUserSettings([string] $path, [int] $width, [int] $height) {
    New-Item -ItemType Directory -Force (Split-Path -Parent $path) | Out-Null
    $lines = New-Object System.Collections.Generic.List[string]
    if (Test-Path -LiteralPath $path) { $lines.AddRange([string[]](Get-Content -LiteralPath $path)) }
    $want = [ordered]@{ FullscreenMode = '2'; LastConfirmedFullscreenMode = '2'; PreferredFullscreenMode = '2'
        ResolutionSizeX = "$width"; ResolutionSizeY = "$height"
        LastUserConfirmedResolutionSizeX = "$width"; LastUserConfirmedResolutionSizeY = "$height" }
    $section = $lines.IndexOf('[/Script/Engine.GameUserSettings]')
    if ($section -lt 0) { $lines.Insert(0, '[/Script/Engine.GameUserSettings]'); $lines.Insert(1, ''); $section = 0 }
    $changed = $false
    foreach ($k in $want.Keys) {
        $at = -1
        for ($i = $section + 1; $i -lt $lines.Count -and -not $lines[$i].StartsWith('['); $i++) { if ($lines[$i] -like "$k=*") { $at = $i } }
        if ($at -ge 0) { if ($lines[$at] -ne "$k=$($want[$k])") { $lines[$at] = "$k=$($want[$k])"; $changed = $true } }
        else { $lines.Insert($section + 1, "$k=$($want[$k])"); $changed = $true }
    }
    if ($changed) { [IO.File]::WriteAllLines($path, $lines); Write-Host "Display settings set to windowed ${width}x$height in $path" }
}
function Wait-GameUp([int] $seconds = 30) {
    for ($i = 0; $i -lt $seconds; $i++) {
        Start-Sleep -Seconds 1
        if (@(Get-GameProcesses -Names 'Spyro-Win64-Shipping').Count) { return $true }
    }
    return $false
}
# Shadows off in every game, the install's included (Config.ps1 Set-ShadowsOff), written while it is closed.
foreach ($c in @(Set-ShadowsOff (Join-Path $SavedDir 'Config\WindowsNoEditor'))) { Write-Host "Shadows off: $c" }

# The launch can still land in Steam's "Game already running" window and do nothing at all, so this checks
# that the process actually came up and tries again if it didn't.
for ($try = 1; $try -le 3; $try++) {
    if ($direct) {
        Start-GameDirect
    } else {
        Write-Host "Starting the game (steam://rungameid/$AppId)..."
        Start-Process "steam://rungameid/$AppId"
    }
    if (Wait-GameUp) { break }
    Write-Warning "The game did not start (attempt $try); Steam may still think it is running."
    Start-Sleep -Seconds $SteamSettle
}
if (-not @(Get-GameProcesses -Names 'Spyro-Win64-Shipping').Count) {
    throw 'The game would not start. Close any Steam "Game already running" dialog and try again.'
}
Set-Content -Path $stamp -Value (Get-Date -Format o) -Encoding ascii
# The launcher has to hand the copy's arguments on, or the copy would write into the install's Saved folder.
foreach ($a in $GameArgs) {
    $game = Get-GameProcesses -Names 'Spyro-Win64-Shipping' | Select-Object -First 1
    $cmd = if ($game) { (Get-CimInstance Win32_Process -Filter "ProcessId = $($game.Id)").CommandLine }
    if ($cmd -and -not $cmd.Contains($a)) {
        Get-GameProcesses | Stop-Process -Force -ErrorAction SilentlyContinue
        throw "The game copy started without '$a' (command line: $cmd); stopped it."
    }
}

$log = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'

# Steam's DRM wrapper is what decrypts the game's code, and a direct launch sometimes gets going before
# that has happened: every UE4SS pattern scan then fails ("[PS] Scan failed" with nothing found) and the
# game sits there with no mods and no level. Watch for the scan result and, if it never succeeds, start
# over through Steam, which always decrypts first. A copy can't go through Steam: it is started directly
# again, up to twice more.
if ($direct) {
    $attempts = if ($GameCopy) { 3 } else { 1 }
    for ($scanTry = 1; $scanTry -le $attempts; $scanTry++) {
        $scanDeadline = (Get-Date).AddSeconds(60)
        $scanned = $false
        while ((Get-Date) -lt $scanDeadline) {
            Start-Sleep -Milliseconds 500
            if (-not (Test-Path $log)) { continue }
            if (Select-String -Path $log -Pattern 'PS scan successful' -Quiet) { $scanned = $true; break }
        }
        if ($scanned) { break }
        $scanPids = @(Get-GameProcesses | ForEach-Object Id)
        Get-GameProcesses | Stop-Process -Force -ErrorAction SilentlyContinue
        while (@(Get-GameProcesses).Count) { Start-Sleep -Milliseconds 250 }
        Wait-SteamRelease $scanPids
        Set-ResumeArmed
        if ($GameCopy) {
            if ($scanTry -eq $attempts) { throw "UE4SS found none of its patterns in $attempts launches of the copy (the game code stayed encrypted)." }
            Write-Warning "UE4SS found none of its patterns (the game code was still encrypted); starting the copy again."
            Start-GameDirect
            $null = Wait-GameUp
        } else {
            Write-Warning 'UE4SS found none of its patterns (the game code was still encrypted); restarting through Steam.'
            Write-Host "Starting the game (steam://rungameid/$AppId)..."
            Start-Process "steam://rungameid/$AppId"
        }
    }
}

if ($NoResume -or $Wait -le 0) { return }

# Only lines written after this point count: UE4SS appends to the same log, so an older run's resume
# lines are still in there. A shorter file than before means the log was started over.
$before = if (Test-Path $log) { (Get-Content $log | Measure-Object -Line).Lines } else { 0 }
$deadline = (Get-Date).AddSeconds($Wait)
Write-Host "Waiting up to $Wait s for the level..."
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 1
    if (-not (Test-Path $log)) { continue }
    $all = Get-Content $log
    $new = if ($all.Count -lt $before) { $all } else { $all | Select-Object -Skip $before }
    $line = $new | Where-Object { $_ -match 'resume: (back in|arrived|gave up|can''t travel|start game.*failed)' } | Select-Object -Last 1
    if ($line) {
        Write-Host $line
        return
    }
}
Write-Warning "No resume line in the log after $Wait s; check $log."
