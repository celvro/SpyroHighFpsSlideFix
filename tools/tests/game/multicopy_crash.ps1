<#
.SYNOPSIS
    Game-test script: a game copy started directly with steam_appid.txt dies ~75 s in with an access violation
    at Spyro-Win64-Shipping.exe+0x2623 (inside a SHA-1 routine). Which launch keeps it alive?

.DESCRIPTION
    Starts the copy (no probe resume: it sits at the title screen) once per variant and records how long it
    lives (up to -Watch seconds), its exit code and the Application Error event, then closes it:
      appid     steam_appid.txt only (what the feasibility test did)
      env       plus the environment Steam gives a game it launches (SteamAppId, SteamGameId, SteamClientLaunch, SteamEnv)
      launcher  the copy's own Spyro.exe (the Steam entry's bootstrap), with the env too
      nosteam   steam_appid.txt and -nosteam (no Steam online subsystem)
#>
param([string] $CopyName = 'cx', [int] $Watch = 150, [string[]] $Variants = @('appid', 'env', 'launcher', 'nosteam'))
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$copyRoot = if ($env:SPYRO_COPIES_ROOT) { $env:SPYRO_COPIES_ROOT } else { 'C:\SpyroCopies' }
$copy = Join-Path $copyRoot $CopyName
$newCopy = Join-Path $RepoRoot 'tools\New-GameCopy.ps1'
function Say([string] $t) { Write-Output ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $t) }
$exists = Test-Path (Join-Path $copy 'gamecopy.json')
& $newCopy -Name $CopyName -Refresh:$exists 2>&1 | ForEach-Object { Say "  $_" }
Copy-Item -LiteralPath (Join-Path $InstallDir 'Spyro.exe') (Join-Path $copy 'Spyro.exe') -Force
$exe = Join-Path $copy 'Falcon\Binaries\Win64\Spyro-Win64-Shipping.exe'
$probeDir = Join-Path $copy 'Falcon\Binaries\Win64\ue4ss\Mods\SpyroFpsProbe'
Remove-Item (Join-Path $probeDir 'resume.go') -ErrorAction SilentlyContinue
$steamEnv = @{ SteamAppId = '996580'; SteamGameId = '996580'; SteamClientLaunch = '1'; SteamEnv = '1'; SteamOverlayGameId = '996580' }
$results = [ordered]@{}

foreach ($v in $Variants) {
    $setEnv = $v -in 'env', 'launcher'
    if ($setEnv) { foreach ($k in $steamEnv.Keys) { Set-Item "Env:\$k" $steamEnv[$k] } }
    try {
        $start = Get-Date
        $argsList = @("-saveddirsuffix=$CopyName")
        if ($v -eq 'nosteam') { $argsList += '-nosteam' }
        if ($v -eq 'launcher') { Start-Process -FilePath (Join-Path $copy 'Spyro.exe') -ArgumentList $argsList -WorkingDirectory $copy }
        else { Start-Process -FilePath $exe -ArgumentList $argsList -WorkingDirectory (Split-Path -Parent $exe) }
    } finally {
        if ($setEnv) { foreach ($k in $steamEnv.Keys) { Remove-Item "Env:\$k" -ErrorAction SilentlyContinue } }
    }
    Say "variant $v launched"
    $game = $null
    for ($i = 0; $i -lt 30 -and -not $game; $i++) { Start-Sleep -Seconds 1; $game = Get-GameProcesses -Dir $copy -Names 'Spyro-Win64-Shipping' | Select-Object -First 1 }
    if (-not $game) { $results[$v] = 'never came up'; Say '  never came up'; continue }
    $null = $game.Handle
    $deadline = $start.AddSeconds($Watch)
    while (-not $game.HasExited -and (Get-Date) -lt $deadline) { Start-Sleep -Seconds 2; $game.Refresh() }
    $life = [math]::Round(((Get-Date) - $start).TotalSeconds)
    $log = Join-Path $copy 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'
    $scan = if (Select-String -LiteralPath $log -Pattern 'PS scan successful' -Quiet -ErrorAction SilentlyContinue) { 'scan ok' } else { 'scan FAILED' }
    if ($game.HasExited) {
        Start-Sleep -Seconds 3
        $ev = Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'Application Error'; StartTime = $start } -ErrorAction SilentlyContinue |
            Where-Object { $_.Message -like "*$copy*" } | Select-Object -First 1
        $fault = if ($ev -and $ev.Message -match 'Fault offset: (0x[0-9a-f]+)') { "fault at +$($Matches[1])" } else { 'no Application Error' }
        $results[$v] = "DIED after $life s (exit $($game.ExitCode), $fault, $scan)"
    } else {
        $results[$v] = "ALIVE after $life s ($scan)"
        foreach ($p in Get-GameProcesses -Dir $copy) { $null = $p.CloseMainWindow() }
        Start-Sleep -Seconds 10
        Get-GameProcesses -Dir $copy | Stop-Process -Force -ErrorAction SilentlyContinue
    }
    Say "  $($results[$v])"
    while (@(Get-GameProcesses -Dir $copy).Count) { Start-Sleep -Seconds 1 }
    Start-Sleep -Seconds 3
}
& $newCopy -Name $CopyName -Remove 2>&1 | ForEach-Object { Say "  $_" }
Write-Output ''
Write-Output '== results'
foreach ($k in $results.Keys) { Write-Output "$k : $($results[$k])" }
exit 0
