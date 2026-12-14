<#
.SYNOPSIS
    Game-test script (queue -Exclusive -Main -Level LS102): is a game copy with the player's graphics and main's
    window as fast as the main game? level_fps.ps1 in main and in copy -Copy, in turn, the other game standing at
    cap 30.

.DESCRIPTION
    For docs/gametest.md "Throughput", idea 2: -Main framerate tests could also run in such a copy (a "main-class"
    slot), so two of them load at once instead of one after another in main. That is only valid if the copy measures
    the same framerate as main.

    The copy is made or refreshed with -Graphics keep (the player's settings, copied from the install's user config)
    and main's window (SPYRO_MAIN_WINDOW, default game area 8,31,640,480, so tile 0,0,656,519), started into the
    first level, and capped at 30 while main is measured. Main is capped at 30 while the copy is measured. Each game
    runs level_fps.ps1 -Levels (topmost, vsync off, PresentMon by process id) -Rounds times, alternating. Prints both
    tables and a per-level comparison. -Levels must all be in one game (travel can't cross games).
#>
param(
    [string] $Copy = 'g',
    [string[]] $Levels = @('LS102', 'LS127'),
    [int] $Rounds = 2,
    [int] $Seconds = 4
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$Levels = @($Levels | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToUpper() } | Where-Object { $_ })
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$copiesRoot = if ($env:SPYRO_COPIES_ROOT) { $env:SPYRO_COPIES_ROOT } else { 'C:\SpyroCopies' }
$copyDir = Join-Path $copiesRoot $Copy
$mainDir = $GameDir
function Say([string] $t) { [Console]::WriteLine(("[{0:HH:mm:ss}] {1}" -f (Get-Date), $t)) }
function Use-Game([string] $dir, [scriptblock] $body) {
    $saved = $env:SPYRO_GAME_DIR; $env:SPYRO_GAME_DIR = $dir
    try { & $body } finally { $env:SPYRO_GAME_DIR = $saved }
}

# Main's window: the game area SPYRO_MAIN_WINDOW asks for (Restart-Game.ps1), as a copy tile (+8 / +31 frame).
$spec = if ($env:SPYRO_MAIN_WINDOW -and $env:SPYRO_MAIN_WINDOW -ne 'none') { $env:SPYRO_MAIN_WINDOW } else { '8,31,640,480' }
$x, $y, $w, $h = @($spec -split ',' | ForEach-Object { [int] $_ })
$tile = '{0},{1},{2},{3}' -f ($x - 8), ($y - 31), ($w + 16), ($h + 39)
$exists = Test-Path (Join-Path $copyDir 'gamecopy.json')
& (Join-Path $RepoRoot 'tools\New-GameCopy.ps1') -Name $Copy -Refresh:$exists -Graphics keep -Window $tile 2>&1 | ForEach-Object { Say "  $_" }

$mainState = (@(& $probe state -Quiet 2>&1) -join ' ')
$mainCap = if ($mainState -match 'cap=(\d+)') { $Matches[1] } else { '0' }
$null = & $probe 'cap 30' -Quiet

$tables = @{ main = @(); copy = @() }
try {
    Say "starting copy $Copy into $($Levels[0])"
    Use-Game $copyDir {
        $file = Join-Path $copyDir 'Falcon\Binaries\Win64\ue4ss\Mods\SpyroFpsProbe\resume.txt'
        [IO.File]::WriteAllText($file, "$($Levels[0]) $([int]$Levels[0].Substring(2, 1) - 1) 0`r`n", [Text.UTF8Encoding]::new($false))
        & (Join-Path $RepoRoot 'tools\Restart-Game.ps1') -Wait 240 2>&1 | ForEach-Object { Say "  [$Copy] $_" }
        & $probe "settle level=$($Levels[0]) timeout=90" -Timeout 105 2>&1 | ForEach-Object { Say "  [$Copy] $_" }
        $null = & $probe 'cap 30' -Quiet
    }
    for ($r = 1; $r -le $Rounds; $r++) {
        foreach ($which in 'main', 'copy') {
            $dir = if ($which -eq 'main') { $mainDir } else { $copyDir }
            $other = if ($which -eq 'main') { $copyDir } else { $mainDir }
            Use-Game $other { $null = & $probe 'cap 30' -Quiet }
            Say "round $r, $which ($dir)"
            $out = Use-Game $dir { @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'level_fps.ps1') -Levels ($Levels -join ',') -Seconds $Seconds 2>&1 | ForEach-Object { "$_" }) }
            $out | ForEach-Object { Say "  [$which] $_" }
            foreach ($line in $out) {
                if ($line -match '^\|\s*(LS\d+)\s*\|\s*([\d.]+)\s*\|\s*([\d.]*)\s*\|\s*([\d.]*)\s*\|\s*([\d.]*)\s*\|\s*([\d.]*)\s*\|\s*([\d.]*)\s*\|\s*([\d.]*)\s*\|\s*([\d.]*)\s*\|.*\|\s*([^|]+?)\s*\|\s*$') {
                    $tables[$which] += [pscustomobject]@{ round = $r; level = $Matches[1]; fps = [double] $Matches[2]; pmFps = $Matches[3]; gtMs = $Matches[4]; cpuBusy = $Matches[6]; gpuBusy = $Matches[8]; mode = $Matches[10] }
                }
            }
        }
    }
} finally {
    foreach ($p in Get-GameProcesses -Dir $copyDir) { $null = $p.CloseMainWindow(); if (-not $p.WaitForExit(20000)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
    $null = & $probe "cap $mainCap" -Quiet
}

Write-Output ''
Write-Output "== main ($mainDir) against copy $Copy ($copyDir): the probe's FPS standing at each level's start, uncapped, vsync off"
Write-Output ('{0,-6} {1,-28} {2,-28} {3}' -f 'level', 'main FPS (rounds)', "copy FPS (rounds)", 'copy/main')
$worst = 0.0
foreach ($lvl in $Levels) {
    $m = @($tables.main | Where-Object level -eq $lvl); $c = @($tables.copy | Where-Object level -eq $lvl)
    if (-not $m.Count -or -not $c.Count) { Write-Output "$lvl  missing a measurement"; $worst = 1; continue }
    $mAvg = ($m.fps | Measure-Object -Average).Average; $cAvg = ($c.fps | Measure-Object -Average).Average
    $ratio = $cAvg / $mAvg
    $worst = [Math]::Max($worst, [Math]::Abs(1 - $ratio))
    Write-Output ('{0,-6} {1,-28} {2,-28} {3:N3}   modes: {4} / {5}' -f $lvl, (($m.fps | ForEach-Object { '{0:N1}' -f $_ }) -join ', '), (($c.fps | ForEach-Object { '{0:N1}' -f $_ }) -join ', '), $ratio,
        (($m.mode | Select-Object -Unique) -join ','), (($c.mode | Select-Object -Unique) -join ','))
}
Write-Output ('largest difference: {0:P1}' -f $worst)
exit 0
