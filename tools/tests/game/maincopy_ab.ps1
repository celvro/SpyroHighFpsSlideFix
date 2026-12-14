<#
.SYNOPSIS
    Game-test script (queue -Exclusive -Main -Level LS102 for -Check vsync, -Level LS305 for -Check level): does a
    game copy with the player's settings and main's window measure the same framerate as the main game? Runs the
    framerate-limit session's own checks in main and in copy -Copy in turn, the other game standing at cap 30.

.DESCRIPTION
    For docs/gametest.md "Throughput", idea 2: -Main framerate tests could also run in such a copy (a "main-class"
    slot), so two of them load at once instead of one after another in main. That only holds if the copy measures
    what main measures. The framerate-limit session's conditions (2026-12-13), each checked and printed:
      overlay   gameoverlayrenderer64.dll loaded in both games (with r.VSync 1 the vblank wait comes from its
                Present hook)
      settings  the player's bUseVSync, FrameRateLimit, bUseDynamicResolution and [ScalabilityGroups] from
                GameUserSettings.ini, and Engine.ini [SystemSettings], copied into the copy's user config before it
                starts (New-GameCopy.ps1 -Graphics keep), and compared again once it is up
      window    the copy made at main's window rectangle as it is now (same client size); the measuring scripts
                make the measured game topmost, so it is uncovered; the present mode of each window is printed
                ("Hardware: Independent Flip" expected; PresentMon miscounts "Composed: Flip")
    The checks, as that session asked for them:
      vsync     tools\tests\game\vsync_check.ps1 -Set <-VSync> (game FPS, r.VSync read back, SyncInterval share,
                present mode per window). ~80 s a run, so one round (main, copy) per request; queue it 2-3 times per
                vsync setting, with -CopyFirst on every other request. A run travels to LS103 and back to LS102 (its travel window).
      level     tools\tests\game\level_fps.ps1 -Levels <-Level> (game FPS, PresentMon FPS, present mode), -Rounds
                rounds of main then copy (copy then main with -CopyFirst).
    Single runs vary by about +-5%, so the verdict is the average ratio over runs and requests.
#>
param(
    [string] $Copy = 'g',
    [ValidateSet('vsync', 'level')] [string] $Check = 'vsync',
    [ValidateSet('off', 'on')] [string] $VSync = 'off',
    [string] $Level = 'LS305',
    [int] $Rounds = 0,
    [switch] $CopyFirst,
    [int] $Seconds = 4
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
if (-not $Rounds) { $Rounds = if ($Check -eq 'vsync') { 1 } else { 3 } }
$startLevel = if ($Check -eq 'vsync') { 'LS102' } else { $Level.ToUpper() }
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$copiesRoot = if ($env:SPYRO_COPIES_ROOT) { $env:SPYRO_COPIES_ROOT } else { 'C:\SpyroCopies' }
$copyDir = Join-Path $copiesRoot $Copy
$mainDir = $GameDir
function Say([string] $t) { [Console]::WriteLine(("[{0:HH:mm:ss}] {1}" -f (Get-Date), $t)) }
function Use-Game([string] $dir, [scriptblock] $body) {
    $saved = $env:SPYRO_GAME_DIR; $env:SPYRO_GAME_DIR = $dir
    try { & $body } finally { $env:SPYRO_GAME_DIR = $saved }
}
Add-Type -Path (Join-Path $RepoRoot 'tools\GameWindow.cs') -ReferencedAssemblies System.Windows.Forms, System.Drawing

function Get-Shipping([string] $dir) { @(Get-GameProcesses -Names 'Spyro-Win64-Shipping' -Dir $dir)[0] }
function Get-Overlay($proc) {
    if (-not $proc) { return 'not running' }
    try { $m = @($proc.Modules | Where-Object { $_.ModuleName -like 'gameoverlayrenderer*' }) } catch { return "unreadable ($($_.Exception.Message))" }
    if ($m.Count) { 'loaded' } else { 'MISSING' }
}
function Get-WindowSize($proc) {
    if (-not $proc) { return $null }
    $h = [GameWindow]::Find($proc.Id)
    if ($h -eq [IntPtr]::Zero) { return $null }
    $r = [GameWindow]::Rect($h)
    [pscustomobject]@{ X = $r.L; Y = $r.T; W = $r.R - $r.L; H = $r.B - $r.T }
}
function Read-IniLines([string] $path) {
    $l = New-Object System.Collections.Generic.List[string]
    if (Test-Path -LiteralPath $path) { $l.AddRange([string[]](Get-Content -LiteralPath $path)) }
    , $l
}
# Every key=value of one section (the last one wins, as the game reads it).
function Get-IniSection($lines, [string] $name, [string[]] $only) {
    $out = [ordered]@{}
    $at = $lines.IndexOf("[$name]")
    if ($at -lt 0) { return $out }
    for ($i = $at + 1; $i -lt $lines.Count -and -not $lines[$i].StartsWith('['); $i++) {
        if ($lines[$i] -match '^([^=;]+)=(.*)$' -and (-not $only -or $only -contains $Matches[1])) { $out[$Matches[1]] = $Matches[2] }
    }
    $out
}
$realConfig = Join-Path $env:LOCALAPPDATA 'Falcon\Saved\Config\WindowsNoEditor'
$gusKeys = @('bUseVSync', 'FrameRateLimit', 'bUseDynamicResolution')
function Get-Settings([string] $configDir) {
    $gus = Read-IniLines (Join-Path $configDir 'GameUserSettings.ini')
    $eng = Read-IniLines (Join-Path $configDir 'Engine.ini')
    $all = [ordered]@{}
    foreach ($e in (Get-IniSection $gus '/Script/Engine.GameUserSettings' $gusKeys).GetEnumerator()) { $all[$e.Key] = $e.Value }
    foreach ($e in (Get-IniSection $gus 'ScalabilityGroups').GetEnumerator()) { $all[$e.Key] = $e.Value }
    foreach ($e in (Get-IniSection $eng 'SystemSettings').GetEnumerator()) { $all["Engine $($e.Key)"] = $e.Value }
    $all
}
function Compare-Settings([string] $copyConfig) {
    $m = Get-Settings $realConfig; $c = Get-Settings $copyConfig
    $diff = @(foreach ($k in @($m.Keys) + @($c.Keys) | Select-Object -Unique) { if ("$($m[$k])" -ne "$($c[$k])") { "$k main=$($m[$k]) copy=$($c[$k])" } })
    [pscustomobject]@{ Count = $m.Count; Diff = $diff }
}

# Main's GameUserSettings.ini, step by step. The first run (20261213_232310_647) left it rewritten from 640x480
# windowed to 1920x1080 fullscreen (ResolutionSize, FullscreenMode, PreferredFullscreenMode), which the coordinator
# caught and restored; this names the step after which it changed. Nothing here writes it.
$mainGus = Join-Path $realConfig 'GameUserSettings.ini'
function Read-MainGus { if (Test-Path -LiteralPath $mainGus) { [IO.File]::ReadAllText($mainGus) } else { '' } }
$gusLast = Read-MainGus
$gusWrites = New-Object System.Collections.Generic.List[string]
function Watch-MainSettings([string] $step) {
    $now = Read-MainGus
    if ($now -eq $script:gusLast) { return }
    $read = { param($t) $h = @{}; foreach ($l in ($t -split "\r?\n")) { if ($l -match '^([^=;\[]+)=(.*)$') { $h[$Matches[1]] = $Matches[2] } }; $h }
    $a = & $read $script:gusLast; $b = & $read $now
    $d = @(foreach ($k in @(@($a.Keys) + @($b.Keys) | Select-Object -Unique)) { if ("$($a[$k])" -ne "$($b[$k])") { "$k $($a[$k]) -> $($b[$k])" } })
    $msg = "main's GameUserSettings.ini changed after $step (file written $((Get-Item -LiteralPath $mainGus).LastWriteTime.ToString('HH:mm:ss.fff'))): $(if ($d.Count) { $d -join '; ' } else { 'rewritten, no value changed' })"
    Say $msg; $gusWrites.Add($msg)
    $script:gusLast = $now
}

# ---- the copy: main's window as it is now, the player's settings ----
$mainProc = Get-Shipping $mainDir
if (-not $mainProc) { Write-Output 'main game not running'; exit 1 }
$mainWin = Get-WindowSize $mainProc
if (-not $mainWin) { Write-Output 'main game window not found'; exit 1 }
$tile = '{0},{1},{2},{3}' -f $mainWin.X, $mainWin.Y, $mainWin.W, $mainWin.H
$exists = Test-Path (Join-Path $copyDir 'gamecopy.json')
& (Join-Path $RepoRoot 'tools\New-GameCopy.ps1') -Name $Copy -Refresh:$exists -Graphics keep -Window $tile 2>&1 | ForEach-Object { Say "  $_" }
$copyConfig = Join-Path ((Get-Content (Join-Path $copyDir 'gamecopy.json') -Raw | ConvertFrom-Json).savedDir) 'Config\WindowsNoEditor'
New-Item -ItemType Directory -Force $copyConfig | Out-Null
$src = Read-IniLines (Join-Path $realConfig 'GameUserSettings.ini'); $dst = Read-IniLines (Join-Path $copyConfig 'GameUserSettings.ini')
Set-IniSection $dst '/Script/Engine.GameUserSettings' (Get-IniSection $src '/Script/Engine.GameUserSettings' $gusKeys)
Set-IniSection $dst 'ScalabilityGroups' (Get-IniSection $src 'ScalabilityGroups')
[IO.File]::WriteAllLines((Join-Path $copyConfig 'GameUserSettings.ini'), $dst)
$src = Read-IniLines (Join-Path $realConfig 'Engine.ini'); $dst = Read-IniLines (Join-Path $copyConfig 'Engine.ini')
Set-IniSection $dst 'SystemSettings' (Get-IniSection $src 'SystemSettings')
[IO.File]::WriteAllLines((Join-Path $copyConfig 'Engine.ini'), $dst)
Watch-MainSettings 'making the copy'

$mainState = (@(& $probe state -Quiet 2>&1) -join ' ')
$mainCap = if ($mainState -match 'cap=(\d+)') { $Matches[1] } else { '30' }
$null = & $probe 'cap 30' -Quiet

$runs = New-Object System.Collections.Generic.List[object]
$conditions = New-Object System.Collections.Generic.List[string]
$failedRuns = 0
try {
    Say "starting copy $Copy into $startLevel"
    Use-Game $copyDir {
        $file = Join-Path $copyDir 'Falcon\Binaries\Win64\ue4ss\Mods\SpyroFpsProbe\resume.txt'
        [IO.File]::WriteAllText($file, "$startLevel $([int]$startLevel.Substring(2, 1) - 1) 0`r`n", [Text.UTF8Encoding]::new($false))
        & (Join-Path $RepoRoot 'tools\Restart-Game.ps1') -Wait 240 2>&1 | ForEach-Object { Say "  [$Copy] $_" }
        & $probe "settle level=$startLevel timeout=90" -Timeout 105 2>&1 | ForEach-Object { Say "  [$Copy] $_" }
        $null = & $probe 'cap 30' -Quiet
    }
    Watch-MainSettings 'starting the copy'
    $copyProc = Get-Shipping $copyDir
    $copyWin = Get-WindowSize $copyProc
    $set = Compare-Settings $copyConfig
    $conditions.Add(('overlay      main {0}, copy {1}' -f (Get-Overlay $mainProc), (Get-Overlay $copyProc)))
    $conditions.Add(('window       main {0}x{1} at {2},{3}; copy {4}' -f $mainWin.W, $mainWin.H, $mainWin.X, $mainWin.Y,
        $(if ($copyWin) { '{0}x{1} at {2},{3}' -f $copyWin.W, $copyWin.H, $copyWin.X, $copyWin.Y } else { 'not found' })))
    $conditions.Add(('settings     {0} keys compared, {1}' -f $set.Count, $(if ($set.Diff.Count) { "DIFFERENT: $($set.Diff -join '; ')" } else { 'all the same' })))
    $conditions | ForEach-Object { Say $_ }

    $order = if ($CopyFirst) { @('copy', 'main') } else { @('main', 'copy') }
    for ($r = 1; $r -le $Rounds; $r++) {
        foreach ($which in $order) {
            $dir = if ($which -eq 'main') { $mainDir } else { $copyDir }
            $other = if ($which -eq 'main') { $copyDir } else { $mainDir }
            Use-Game $other { $null = & $probe 'cap 30' -Quiet }
            Say "round $r, $which ($dir)"
            $script = if ($Check -eq 'vsync') { 'vsync_check.ps1' } else { 'level_fps.ps1' }
            $scriptArgs = if ($Check -eq 'vsync') { @('-Set', $VSync) } else { @('-Levels', $Level, '-Seconds', $Seconds, '-VSync', $(if ($VSync -eq 'on') { 1 } else { 0 })) }
            $out = Use-Game $dir { @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot $script) @scriptArgs 2>&1 | ForEach-Object { "$_" }) }
            $code = $LASTEXITCODE
            if ($code) { $failedRuns++ }
            $out | ForEach-Object { Say "  [$which] $_" }
            Watch-MainSettings "round $r, $which"
            # The scripts' markdown tables, columns found by their header (vsync_check: window, game FPS, presents at
            # SyncInterval n, r.VSync reads, present mode; level_fps: level, FPS, PresentMon FPS, present mode).
            $col = $null
            foreach ($line in $out) {
                $cells = @($line.Trim() -split '\|' | ForEach-Object { $_.Trim() })
                if ($cells.Count -lt 4) { continue }
                if ($cells[1] -in 'window', 'level') {
                    $col = @{}
                    for ($i = 1; $i -lt $cells.Count; $i++) {
                        $n = $cells[$i]
                        if ($n -in 'game FPS', 'FPS') { $col.fps = $i } elseif ($n -like 'presents at SyncInterval*') { $col.sync = $i }
                        elseif ($n -eq 'r.VSync reads') { $col.read = $i } elseif ($n -eq 'PresentMon FPS') { $col.pm = $i } elseif ($n -eq 'present mode') { $col.mode = $i }
                    }
                    continue
                }
                if (-not $col -or -not $col.fps -or $cells[$col.fps] -notmatch '^[\d,.]+$') { continue }
                if ($Check -eq 'level' -and $cells[1] -notmatch '^LS\d+$') { continue }
                $get = { param($k) if ($col.ContainsKey($k) -and $col[$k] -lt $cells.Count) { $cells[$col[$k]] } else { '' } }
                $runs.Add([pscustomobject]@{ round = $r; game = $which; window = $cells[1]; fps = [double]($cells[$col.fps] -replace ',', '')
                    sync = (& $get 'sync'); read = $(if ($Check -eq 'vsync') { & $get 'read' } else { & $get 'pm' }); mode = (& $get 'mode'); exit = $code })
            }
        }
    }
} finally {
    foreach ($p in Get-GameProcesses -Dir $copyDir) { $null = $p.CloseMainWindow(); if (-not $p.WaitForExit(20000)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
    Start-Sleep -Seconds 2
    Watch-MainSettings 'closing the copy'
    $null = & $probe "cap $mainCap" -Quiet
}

Write-Output ''
Write-Output ("== main against copy $Copy ($copyDir), $Check check, vsync $VSync, $(if ($CopyFirst) { 'copy first' } else { 'main first' })")
$conditions | ForEach-Object { Write-Output "  $_" }
$extra = if ($Check -eq 'vsync') { 'SyncInterval share main / copy' } else { 'PresentMon FPS main / copy' }
Write-Output ('| window | main FPS | copy FPS | copy/main | {0} | present mode main / copy |' -f $extra)
Write-Output '|---|---|---|---|---|---|'
$ratios = @(); $modeDiff = 0
foreach ($w in @($runs | ForEach-Object window | Select-Object -Unique)) {
    $m = @($runs | Where-Object { $_.window -eq $w -and $_.game -eq 'main' }); $c = @($runs | Where-Object { $_.window -eq $w -and $_.game -eq 'copy' })
    if (-not $m.Count -or -not $c.Count) { Write-Output "| $w | missing a measurement | | | | |"; continue }
    $mAvg = ($m.fps | Measure-Object -Average).Average; $cAvg = ($c.fps | Measure-Object -Average).Average
    $ratio = if ($mAvg) { $cAvg / $mAvg } else { $null }
    if ($ratio) { $ratios += $ratio }
    if ((($m.mode | Select-Object -Unique) -join ',') -ne (($c.mode | Select-Object -Unique) -join ',')) { $modeDiff++ }
    $x =if ($Check -eq 'vsync') { '{0} / {1}' -f ($m.sync -join ','), ($c.sync -join ',') } else { '{0} / {1}' -f ($m.read -join ','), ($c.read -join ',') }
    Write-Output ('| {0} | {1} | {2} | {3:N3} | {4} | {5} / {6} |' -f $w, (($m.fps | ForEach-Object { '{0:N1}' -f $_ }) -join ', '), (($c.fps | ForEach-Object { '{0:N1}' -f $_ }) -join ', '),
        $ratio, $x, (($m.mode | Select-Object -Unique) -join ','), (($c.mode | Select-Object -Unique) -join ','))
}
if ($ratios.Count) { Write-Output ('copy/main over {0} windows: mean {1:N3}, range {2:N3}-{3:N3}' -f $ratios.Count, ($ratios | Measure-Object -Average).Average, ($ratios | Measure-Object -Minimum).Minimum, ($ratios | Measure-Object -Maximum).Maximum) }
if ($failedRuns) { Write-Output "$failedRuns run(s) exited non-zero" }
# The copies are not on Windows' game list (HKCU\System\GameConfigStore matches main's exe path only), and they
# present through the legacy blt path ("Composed: Copy with GPU GDI") where main is upgraded to flip
# ("Hardware: Independent Flip"): a copy that differs here does not measure what main measures.
if ($modeDiff) { Write-Output "present mode DIFFERENT between main and the copy in $modeDiff window(s)" }
if ($gusWrites.Count) { $gusWrites | ForEach-Object { Write-Output "  $_" } } else { Write-Output "main's GameUserSettings.ini: unchanged through every step" }
exit $(if ($runs.Count -and -not $modeDiff -and -not (@($conditions) -match 'MISSING|DIFFERENT|not found')) { 0 } else { 1 })
