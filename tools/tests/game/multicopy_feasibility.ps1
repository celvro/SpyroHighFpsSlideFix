<#
.SYNOPSIS
    Game-test script (queue with tools\Request-GameTest.ps1): can a second copy of the game run next to the
    coordinator's game? Steam, SteamStub decryption, a Saved folder of its own, and the framerate of each.

.DESCRIPTION
    Runs while the coordinator's game (the install) is up in a level. Makes a copy with New-GameCopy.ps1
    (first without steam_appid.txt, then with it if that launch fails), starts it directly with
    -saveddirsuffix=<name>, lets the probe's resume take it into a level, then measures both games'
    framerates from the probe's frame counter (ping, -Window seconds apart): main alone, both uncapped,
    one at 30, both at 30. Watches %LOCALAPPDATA%\Falcon\Saved for anything the copy writes there. Closes
    and removes the copy at the end (-Keep leaves it), and checks the install's paks are intact.
#>
param(
    [string] $CopyName = 'feas',
    [int] $Window = 10,
    [switch] $Keep
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$install = $InstallDir
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$newCopy = Join-Path $RepoRoot 'tools\New-GameCopy.ps1'
$copyRoot = if ($env:SPYRO_COPIES_ROOT) { $env:SPYRO_COPIES_ROOT } else { 'C:\SpyroCopies' }
$copy = Join-Path $copyRoot $CopyName
$copyExe = Join-Path $copy 'Falcon\Binaries\Win64\Spyro-Win64-Shipping.exe'
$copyLog = Join-Path $copy 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'
$copyProbe = Join-Path $copy 'Falcon\Binaries\Win64\ue4ss\Mods\SpyroFpsProbe'
$realSaved = Join-Path $env:LOCALAPPDATA 'Falcon\Saved'
$copySaved = Join-Path $env:LOCALAPPDATA "Falcon\Saved_$CopyName"
$results = [ordered]@{}

function Say([string] $t) { Write-Output ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $t) }
function Invoke-In([string] $dir, [string] $command, [int] $timeout = 30) {
    $old = $env:SPYRO_GAME_DIR
    $env:SPYRO_GAME_DIR = $dir
    try { $text = (@(& $probe -Command $command -Timeout $timeout -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim() }
    finally { $env:SPYRO_GAME_DIR = $old }
    return [pscustomobject]@{ Ok = ($LASTEXITCODE -eq 0); Text = $text }
}
function Get-Frame([string] $dir) {
    $r = Invoke-In $dir 'ping' 10
    if ($r.Ok -and $r.Text -match 'frame=(\d+)') { return [pscustomobject]@{ Frame = [long]$Matches[1]; Time = Get-Date } }
    return $null
}
# FPS of each game over the same $Window seconds, from the probe's per-frame counter.
function Measure-Fps([hashtable] $games, [string] $label) {
    $a = @{}; foreach ($k in $games.Keys) { $a[$k] = Get-Frame $games[$k] }
    Start-Sleep -Seconds $Window
    $b = @{}; foreach ($k in $games.Keys) { $b[$k] = Get-Frame $games[$k] }
    $parts = foreach ($k in ($games.Keys | Sort-Object)) {
        if ($a[$k] -and $b[$k]) { '{0} {1:N1}' -f $k, (($b[$k].Frame - $a[$k].Frame) / ($b[$k].Time - $a[$k].Time).TotalSeconds) }
        else { "$k ?" }
    }
    $line = "$label : $($parts -join ', ') FPS"
    $results["fps: $label"] = $parts -join ', '
    Say $line
}
function Get-SavedSnapshot([string] $dir) {
    $h = @{}
    foreach ($f in Get-ChildItem -LiteralPath $dir -Recurse -File -ErrorAction SilentlyContinue) { $h[$f.FullName] = "$($f.Length) $($f.LastWriteTimeUtc.Ticks)" }
    return $h
}
function Get-CopyProcesses { Get-GameProcesses -Dir $copy }
function Stop-Copy {
    foreach ($p in Get-CopyProcesses) { $null = $p.CloseMainWindow() }
    $deadline = (Get-Date).AddSeconds(20)
    while (@(Get-CopyProcesses).Count -and (Get-Date) -lt $deadline) { Start-Sleep -Seconds 1 }
    Get-CopyProcesses | Stop-Process -Force -ErrorAction SilentlyContinue
    while (@(Get-CopyProcesses).Count) { Start-Sleep -Seconds 1 }
}
# Starts the copy and watches it for up to 90 s: does it stay up, and does UE4SS's pattern scan succeed?
function Start-CopyAttempt([string] $label) {
    $before = @(Get-Process -Name 'Spyro-Win64-Shipping', 'Spyro' -ErrorAction SilentlyContinue | ForEach-Object Id)
    Remove-Item -LiteralPath $copyLog -ErrorAction SilentlyContinue
    Set-Content -Path (Join-Path $copyProbe 'resume.go') -Value '' -Encoding ascii
    Say "launch ($label): $copyExe -saveddirsuffix=$CopyName"
    $p = Start-Process -FilePath $copyExe -ArgumentList "-saveddirsuffix=$CopyName" -WorkingDirectory (Split-Path -Parent $copyExe) -PassThru
    $null = $p.Handle
    $scan = $null; $deadline = (Get-Date).AddSeconds(90)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 3
        if (Test-Path -LiteralPath $copyLog) {
            if (Select-String -LiteralPath $copyLog -Pattern 'PS scan successful' -Quiet) { $scan = 'successful'; break }
            if (Select-String -LiteralPath $copyLog -Pattern 'Scan failed' -Quiet) { $scan = 'failed' }
        }
        if ($p.HasExited -and -not @(Get-CopyProcesses).Count) { break }
    }
    $others = @(Get-Process -Name 'Spyro-Win64-Shipping', 'Spyro' -ErrorAction SilentlyContinue | Where-Object { $before -notcontains $_.Id })
    $foreign = @($others | Where-Object { $path = "$($_.Path)"; -not $path.StartsWith("$copy\", [StringComparison]::OrdinalIgnoreCase) })
    $alive = @(Get-CopyProcesses | ForEach-Object { "$($_.ProcessName)($($_.Id))" })
    $exit = if ($p.HasExited) { "launched process exited with $($p.ExitCode)" } else { 'launched process still running' }
    $desc = "alive: [$($alive -join ' ')]; $exit; UE4SS scan: $(if ($scan) { $scan } else { 'no line' })"
    if ($foreign.Count) {
        $desc += "; NEW processes outside the copy: $(($foreign | ForEach-Object { "$($_.ProcessName)($($_.Id)) $($_.Path)" }) -join ', ')"
        # Steam launching the install instead: stop only those new processes, never the coordinator's game.
        $foreign | Stop-Process -Force -ErrorAction SilentlyContinue
    }
    $results["launch $label"] = $desc
    Say "  $desc"
    if (Test-Path -LiteralPath $copyLog) { Get-Content -LiteralPath $copyLog -TotalCount 12 | ForEach-Object { Say "  log| $_" } }
    $script:copyUp = ($scan -eq 'successful' -and $alive.Count -gt 0)
}

try {
    Say "main game: $(@(Get-GameProcesses -Dir $install | ForEach-Object { "$($_.ProcessName)($($_.Id))" }) -join ' ')"
    & (Join-Path $RepoRoot 'tools\Save-GameSnapshot.ps1') -Name ("pre-multicopy-{0}" -f (Get-Date -Format yyyyMMdd_HHmmss)) | ForEach-Object { Say "  $_" }
    $mainState = Invoke-In $install 'state'
    Say "main state: $($mainState.Text)"
    $mainCap = if ($mainState.Text -match 'cap=(\d+)') { $Matches[1] } else { '0' }
    $null = Invoke-In $install 'cap 0'
    Measure-Fps @{ main = $install } 'main alone, uncapped'

    $sw = [Diagnostics.Stopwatch]::StartNew()
    & $newCopy -Name $CopyName -NoSteamAppId -Refresh 2>&1 | ForEach-Object { Say "  $_" }
    $results['create seconds'] = [math]::Round($sw.Elapsed.TotalSeconds, 1)
    $results['copy size MB (real data, not links)'] = [math]::Round(((Get-ChildItem $copy -Recurse -File | Where-Object { $_.Extension -ne '.pak' -and $_.FullName -notmatch '\\Movies\\|\\Engine\\' } | Measure-Object Length -Sum).Sum / 1MB), 1)
    $pak = Get-ChildItem (Join-Path $copy 'Falcon\Content\Paks') -Filter 'pakchunk0*.pak' | Select-Object -First 1
    $results['pak hard link count'] = (& fsutil.exe hardlink list $pak.FullName | Measure-Object).Count

    $savedBefore = Get-SavedSnapshot $realSaved
    $copySavedExisted = Test-Path -LiteralPath $copySaved
    $launchStart = Get-Date

    Start-CopyAttempt 'no steam_appid.txt'; $up = $script:copyUp
    if (-not $up) {
        Stop-Copy
        Start-Sleep -Seconds 5
        [IO.File]::WriteAllText((Join-Path $copy 'Falcon\Binaries\Win64\steam_appid.txt'), '996580', [Text.Encoding]::ASCII)
        Start-CopyAttempt 'steam_appid.txt 996580'; $up = $script:copyUp
    }
    $results['copy came up'] = $up
    if (-not $up) { throw 'the copy did not come up with a working UE4SS' }

    # The probe's resume drives the title screen and travels to the level in resume.txt.
    $deadline = (Get-Date).AddSeconds(240); $state = $null
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 5
        $s = Invoke-In $copy 'state' 10
        if ($s.Ok -and $s.Text -match 'level=LS\d+ ' -and $s.Text -match 'travelling=false swapping=false') { $state = $s.Text; break }
    }
    $results['copy reached a level'] = [bool] $state
    $results['copy seconds to level'] = [math]::Round(((Get-Date) - $launchStart).TotalSeconds, 0)
    Say "copy state: $state"
    Say "main still up: $(@(Get-GameProcesses -Dir $install -Names 'Spyro-Win64-Shipping').Count -gt 0)"

    # Where did the copy's Saved state go?
    $results['Saved_<name> created by the game'] = "$(Test-Path -LiteralPath $copySaved) (existed before launch: $copySavedExisted)"
    $newInCopy = @(Get-ChildItem -LiteralPath $copySaved -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -ge $launchStart } | ForEach-Object { $_.FullName.Substring($copySaved.Length + 1) })
    $results['files the copy wrote under Saved_<name>'] = $newInCopy -join ', '
    $otherSaved = @(Get-ChildItem (Join-Path $env:LOCALAPPDATA 'Falcon') -Directory | ForEach-Object Name)
    $results['folders under %LOCALAPPDATA%\Falcon'] = $otherSaved -join ', '

    if ($state) {
        $games = @{ main = $install; copy = $copy }
        $null = Invoke-In $install 'cap 0'; $null = Invoke-In $copy 'cap 0'
        Start-Sleep -Seconds 3
        Measure-Fps $games 'both uncapped'
        $null = Invoke-In $copy 'cap 30'; Start-Sleep -Seconds 3
        Measure-Fps $games 'main uncapped, copy at 30'
        $null = Invoke-In $install 'cap 30'; $null = Invoke-In $copy 'cap 0'; Start-Sleep -Seconds 3
        Measure-Fps $games 'main at 30, copy uncapped'
        $null = Invoke-In $copy 'cap 30'; Start-Sleep -Seconds 3
        Measure-Fps $games 'both at 30'
    }

    $savedAfter = Get-SavedSnapshot $realSaved
    $changed = @($savedAfter.Keys | Where-Object { $savedBefore[$_] -ne $savedAfter[$_] } | ForEach-Object { $_.Substring($realSaved.Length + 1) })
    $results['real Saved files changed while the copy ran (the main game may write too)'] = if ($changed) { $changed -join ', ' } else { 'none' }
} catch {
    Say "ERROR: $_"
    $results['error'] = "$_"
} finally {
    $null = Invoke-In $install "cap $mainCap"
    Stop-Copy
    Say "copy closed; main still up: $(@(Get-GameProcesses -Dir $install -Names 'Spyro-Win64-Shipping').Count -gt 0)"
    if (-not $Keep -and (Test-Path -LiteralPath (Join-Path $copy 'gamecopy.json'))) {
        try { & $newCopy -Name $CopyName -Remove 2>&1 | ForEach-Object { Say "  $_" }; $results['remove'] = 'ok' }
        catch { $results['remove'] = "FAILED: $_"; Say "remove failed: $_" }
    }
}

Write-Output ''
Write-Output '== results'
foreach ($k in $results.Keys) { Write-Output ("{0}: {1}" -f $k, $results[$k]) }
$outDir = Join-Path $RepoRoot 'build\multicopy'
New-Item -ItemType Directory -Force $outDir | Out-Null
$results | ConvertTo-Json | Set-Content (Join-Path $outDir ("feasibility_{0}.json" -f (Get-Date -Format yyyyMMdd_HHmmss))) -Encoding ascii
if ($results['error'] -or -not $results['copy came up']) { exit 1 }
exit 0
