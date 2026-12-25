<#
.SYNOPSIS
    Restarts Spyro Reignited Trilogy and puts the probe back in the level it was in.

.DESCRIPTION
    Closes the game (the window first, then the process if it doesn't go), arms the probe's resume
    (resume.go next to its resume.txt note) and starts the game again. Closing it loses the loaded level,
    so the probe notes it every few seconds and, with resume.go set, goes back there through the title
    screen (ue4ss/DevMods/SpyroFpsProbe/Scripts/lib/resume.lua).

    A test run in progress (the world tour in tools/worldtour/, tools/spawntest.lua) picks itself up from its own
    progress file once the level is back, so restarting is all that is needed to carry on.

    Needs the probe deployed: tools\Install-UE4SS.ps1 -Probe.

.PARAMETER NoResume
    Just restart: don't arm the resume, so the game sits at the title screen.

.PARAMETER ViaSteam
    Launch through the Steam store entry. The default starts the game without waiting for Steam to
    finish with the last run.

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
    # Runs while the game is closed: the only safe time to deploy.
    [scriptblock] $WhileClosed
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"
. "$PSScriptRoot\GameTest.ps1"
Assert-GameFree 'Restart-Game.ps1'

# Spyro.exe starts the shipping exe; both have to go, or Steam thinks the game still runs.
$probeDir = Join-Path $GameDir "Falcon\Binaries\Win64\ue4ss\Mods\$ModName"
if (-not (Test-Path $probeDir)) { throw "Probe not deployed: $probeDir (run tools\Install-UE4SS.ps1 -Probe)" }
if ($GameCopy -and $ViaSteam) { throw "-ViaSteam starts the Steam install, not the game copy in $GameDir." }
# A copy never waits on Steam's session.
if ($GameCopy -and -not $PSBoundParameters.ContainsKey('SteamSettle')) { $SteamSettle = 3 }

# A launch before Steam logs that it let go of the game fails ("Game already running"). -SteamSettle is the
# fallback when the log can't be read. A copy has no Steam folder above it.
$steamRoot = if (-not $GameCopy) { Split-Path (Split-Path (Split-Path $GameDir)) }
$steamLog = if ($steamRoot) { Join-Path $steamRoot 'logs\gameprocess_log.txt' }
$STEAM_MARGIN = 1.0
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

# Closing can fault in Steam's crash handler; the stamp tells tools\Watch-Game.ps1 it was meant.
$stamp = Join-Path $probeDir 'restart.stamp'
Set-Content -Path $stamp -Value (Get-Date -Format o) -Encoding ascii

$running = @(Get-GameProcesses)
$closedPids = @($running | ForEach-Object Id)
$closedLaunchers = @($running | Where-Object ProcessName -eq 'Spyro' | ForEach-Object Id)
if ($running) {
    foreach ($p in $running) {
        Write-Host "Closing $($p.ProcessName) (pid $($p.Id))..."
        # Like clicking the X: a clean shutdown keeps the save file intact.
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
while (@(Get-GameProcesses).Count) { Start-Sleep -Milliseconds 250 }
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

# A copy is started through its own Spyro.exe with Steam's environment: the shipping exe started directly
# dies in a DRM check (docs/multicopy.md).
$exe = $GameExe
$direct = -not $ViaSteam -and (Test-Path $exe)
$steamEnv = @{ SteamAppId = "$AppId"; SteamGameId = "$AppId"; SteamClientLaunch = '1'; SteamEnv = '1'; SteamOverlayGameId = "$AppId" }
function Start-GameDirect {
    if ($GameCopy) {
        $launcher = Join-Path $GameDir 'Spyro.exe'
        if (-not (Test-Path $launcher)) { throw "No Spyro.exe in the copy $GameDir (make it again: tools\New-GameCopy.ps1 -Name $($GameCopy.name) -Refresh)" }
        if ("$($GameCopy.graphics)" -ne 'keep') { Set-LowGraphics (Join-Path $SavedDir 'Config\WindowsNoEditor') }
        Write-Host "Starting $launcher $($GameArgs -join ' ')..."
        foreach ($k in $steamEnv.Keys) { Set-Item "Env:\$k" $steamEnv[$k] }
        try { Start-Process -FilePath $launcher -ArgumentList (@($GameArgs) + '-nohmd') -WorkingDirectory $GameDir }
        finally { foreach ($k in $steamEnv.Keys) { Remove-Item "Env:\$k" -ErrorAction SilentlyContinue } }
        return
    }
    # The install the same way. SPYRO_MAIN_WINDOW: the game area as x,y,width,height, or "none" for the game's own.
    $launcher = Join-Path $GameDir 'Spyro.exe'
    if (Test-Path $launcher) {
        # Steam adds -nohmd from the game's launch options.
        $mainArgs = @('-nohmd')
        $spec = if ($env:SPYRO_MAIN_WINDOW) { $env:SPYRO_MAIN_WINDOW } else { '8,31,640,480' }
        if ($spec -ne 'none') {
            $w = @($spec -split ',' | ForEach-Object { [int]$_.Trim() })
            $mainArgs += @('-windowed', "-ResX=$($w[2])", "-ResY=$($w[3])", "-WinX=$($w[0])", "-WinY=$($w[1])")
            # The game applies its saved display settings over the arguments, and without FullscreenMode goes fullscreen.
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
# FullscreenMode 2 is windowed; the file's other lines are kept.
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
foreach ($c in @(Set-ShadowsOff (Join-Path $SavedDir 'Config\WindowsNoEditor'))) { Write-Host "Shadows off: $c" }

# Hidden, so the game needs no terminal window of its own for it. An older checkout's helper can't serve.
$keyPipe = Join-Path $probeDir 'KeyPipe.ps1'
if ((Test-Path -LiteralPath $keyPipe) -and (Select-String -LiteralPath $keyPipe -Pattern '[switch] $Serve' -SimpleMatch -Quiet)) {
    Start-Process powershell.exe -WindowStyle Hidden -ArgumentList "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$keyPipe`" -Serve"
}

# The launch can land in Steam's "Game already running" window and do nothing.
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
# Without its arguments the copy would write into the install's Saved folder.
foreach ($a in $GameArgs) {
    $game = Get-GameProcesses -Names 'Spyro-Win64-Shipping' | Select-Object -First 1
    $cmd = if ($game) { (Get-CimInstance Win32_Process -Filter "ProcessId = $($game.Id)").CommandLine }
    if ($cmd -and -not $cmd.Contains($a)) {
        Get-GameProcesses | Stop-Process -Force -ErrorAction SilentlyContinue
        throw "The game copy started without '$a' (command line: $cmd); stopped it."
    }
}

$log = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'

# A direct launch can start before Steam's DRM has decrypted the code: every UE4SS pattern scan fails then.
# Start over through Steam, which decrypts first; a copy can only try again directly.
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

# UE4SS appends to the log: only lines after this count, unless it got shorter (started over).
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
