<#
.SYNOPSIS
    Game-test script (queue it -Exclusive): does an Unreal config tweak change the frame rate or the hitches?
    Replays a fixed take uncapped in a spare game copy (default h, not a coordinator slot, so a tweak written
    into its user config never reaches the games other tests use) with and without the tweak, and reports
    from PresentMon per run: average FPS, 1% and 0.1% lows (1000 / 99th and 99.9th percentile frame time),
    frames over 2x the median, frames over 50 ms, the longest frame, and how many of the hitches fell in the
    first 5 s (the replay reloads the level's gameplay sublevels, so that part is level entry).

    Tweaks are named in tools\ini-tweaks.json:
      console tweaks  one launch: a warm-up run (reported, not counted), then baseline and tweak alternating
                      ABBA (-Repeat pairs), applied live through the probe's `console` verb.
      ini tweaks      a launch per run: the copy's user config is restored from its first-seen copy and the tweak
                      written in while the copy is closed; -Repeat pairs, alternating
                      which goes first. A pair costs ~3 min, so queue -Repeat 1 twice (once with -TweakFirst).

    Each run is appended to build\initweak\results.jsonl; tools\Summarize-IniTweaks.ps1 averages them.
    docs/ini-tweaks.md has the method and the results.

.EXAMPLE
    .\tools\Request-GameTest.ps1 -Script tools\tests\game\ini_tweak.ps1 -Arguments '-Tweak','gc-purge-120' -Exclusive -Timeout 420
#>
param([Parameter(Mandatory)] [string] $Tweak, [string] $Take = 'LS213_20261119_151147', [string] $Copy = 'h',
      [string] $Window = '0,0,1296,759', [int] $Repeat = 0, [switch] $TweakFirst, [int] $Cap = 0,
      [string] $Mode = 'mode replay actors=off', [switch] $NoWarmup,
      [ValidateSet('replay', 'travel')] [string] $Workload = 'replay', [string] $TravelTo = 'LS201', [string] $TravelBack = 'LS202')
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$install = $InstallDir
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$copyRoot = if ($env:SPYRO_COPIES_ROOT) { $env:SPYRO_COPIES_ROOT } else { 'C:\SpyroCopies' }
$dir = Join-Path $copyRoot $Copy
$presentMon = 'C:\Program Files (x86)\CapFrameX\PresentMon\PresentMon-2.2.0-x64.exe'
$stamp = Get-Date -Format yyyyMMdd_HHmmss
$outDir = Join-Path $RepoRoot ("build\initweak\${stamp}_$Tweak" + $(if ($Workload -eq 'travel') { '-travel' } else { '' }))
$jsonl = Join-Path $RepoRoot 'build\initweak\results.jsonl'
New-Item -ItemType Directory -Force $outDir | Out-Null

$all = (Get-Content (Join-Path $RepoRoot 'tools\ini-tweaks.json') -Raw | ConvertFrom-Json).tweaks
$t = $all | Where-Object { $_.name -eq $Tweak } | Select-Object -First 1
if (-not $t) { throw "no tweak '$Tweak' in tools\ini-tweaks.json (have: $(($all | ForEach-Object name) -join ', '))" }
$isIni = [bool]$t.ini
if ($Repeat -le 0) { $Repeat = if ($isIni) { 1 } else { 2 } }
$level = ($Take -split '_')[0]
$gameIndex = [int]$level.Substring(2, 1) - 1

# Write-Host, not Write-Output: Measure-Run returns its result, and its progress lines must not end up in it.
function Say([string] $s) { Write-Host ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $s) }
function Invoke-In([string] $gameDir, [string] $command, [int] $timeout = 30) {
    $old = $env:SPYRO_GAME_DIR
    $env:SPYRO_GAME_DIR = $gameDir
    try { $text = (@(& $probe -Command $command -Timeout $timeout -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim() }
    finally { $env:SPYRO_GAME_DIR = $old }
    return [pscustomobject]@{ Ok = ($LASTEXITCODE -eq 0); Text = $text }
}
function Write-NoBom([string] $path, [string] $text) { [IO.File]::WriteAllText($path, $text, [Text.UTF8Encoding]::new($false)) }

# key=value into [section] of an ini (the section is added when missing; an existing key is replaced).
function Set-IniValues([string] $path, [string] $section, $values) {
    $lines = [Collections.Generic.List[string]]::new()
    if (Test-Path $path) { $lines.AddRange([string[]](Get-Content $path)) }
    $start = $lines.IndexOf("[$section]")
    if ($start -lt 0) { $lines.Add(''); $lines.Add("[$section]"); $start = $lines.Count - 1 }
    foreach ($p in $values.PSObject.Properties) {
        $end = $start + 1
        while ($end -lt $lines.Count -and $lines[$end] -notmatch '^\[') { $end++ }
        $found = $false
        for ($i = $start + 1; $i -lt $end; $i++) {
            if ($lines[$i] -match ('^\s*' + [regex]::Escape($p.Name) + '\s*=')) { $lines[$i] = "$($p.Name)=$($p.Value)"; $found = $true }
        }
        if (-not $found) { $lines.Insert($start + 1, "$($p.Name)=$($p.Value)") }
    }
    Write-NoBom $path (($lines -join "`r`n") + "`r`n")
}

$cfgDir = $null   # the copy's Saved_<name>\Config\WindowsNoEditor, from its gamecopy.json
# The copy's config as first seen (one per copy, kept): every run starts from it, so a run that died with a tweak
# written in cannot leak it into the next. Delete the folder to take a new one (after changing the copy's settings).
$backup = Join-Path $RepoRoot "build\initweak\pristine_$Copy"

# The copy's sg.* groups as console commands: re-applying them resets r.Streaming.*, shadows and the rest a
# console tweak may have touched through a scalability group.
function Get-ScalabilityCommands {
    $cmds = @()
    $section = ''
    foreach ($line in Get-Content (Join-Path $backup 'GameUserSettings.ini')) {
        if ($line -match '^\[(.+)\]') { $section = $Matches[1]; continue }
        if ($section -eq 'ScalabilityGroups' -and $line -match '^(sg\.\w+)=(.+)$') { $cmds += "$($Matches[1]) $($Matches[2])" }
    }
    $cmds -join '; '
}

function Stop-Copy {
    foreach ($p in Get-GameProcesses -Dir $dir) { $null = $p.CloseMainWindow(); if (-not $p.WaitForExit(20000)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
    Start-Sleep -Seconds 1
}

# The copy is not a coordinator slot, so this test closes it, rewrites its config and starts it itself.
function Start-Copy([bool] $withTweak) {
    Stop-Copy
    Copy-Item (Join-Path $backup '*') $cfgDir -Force
    if ($withTweak -and $isIni) {
        foreach ($f in $t.ini.PSObject.Properties) { foreach ($s in $f.Value.PSObject.Properties) { Set-IniValues (Join-Path $cfgDir $f.Name) $s.Name $s.Value } }
    }
    Write-NoBom (Join-Path $dir 'Falcon\Binaries\Win64\ue4ss\Mods\SpyroFpsProbe\resume.txt') "$level $gameIndex 0`r`n"
    $env:SPYRO_GAME_DIR = $dir
    try { & (Join-Path $RepoRoot 'tools\Restart-Game.ps1') -Wait 150 2>&1 | ForEach-Object { Say "  [restart] $_" } }
    finally { $env:SPYRO_GAME_DIR = $script:savedEnv }
    $s = Invoke-In $dir 'state' 20
    if (-not ($s.Ok -and $s.Text -match "level=$level ")) { throw "copy $Copy is not in $level after the restart: $($s.Text)" }
    $null = Invoke-In $dir $Mode 10
    Start-Sleep -Seconds 3
}

function Measure-Run([string] $label) {
    $pid0 = @(Get-GameProcesses -Dir $dir -Names 'Spyro-Win64-Shipping' | ForEach-Object { "$($_.Id)" })
    $csv = Join-Path $outDir ("{0:D2}_{1}.csv" -f $script:runNo, $label)
    $script:runNo++
    $pm = Start-Process -FilePath $presentMon -PassThru -WindowStyle Hidden -ArgumentList @('--process_name',
        'Spyro-Win64-Shipping.exe', '--timed', ($script:takeSeconds + 4), '--terminate_after_timed', '--no_console_stats',
        '--stop_existing_session', '--output_file', "`"$csv`"")
    Start-Sleep -Milliseconds 1500   # the ETW session takes a moment to start
    $t0 = (Get-Date) - $pm.StartTime
    $r = Invoke-In $dir "replay take=$Take cap=$Cap" 150
    $t1 = (Get-Date) - $pm.StartTime
    $null = $pm.WaitForExit(($script:takeSeconds + 40) * 1000)
    if (-not $r.Ok) { Say "  replay: $($r.Text)" }
    # PresentMon stops at a fixed time; a replay that ran past it is measured only up to there.
    if ($t1.TotalSeconds -gt $script:takeSeconds + 4) { Say ("  the replay ran {0:N1} s past PresentMon's window" -f ($t1.TotalSeconds - $script:takeSeconds - 4)) }
    $probeFps = if ($r.Text -match 'fps=([\d.]+)') { [double]$Matches[1] } else { $null }
    $ft = @()
    $times = @()
    if (Test-Path $csv) {
        foreach ($row in Import-Csv $csv) {
            if ($pid0 -notcontains $row.ProcessID) { continue }
            $ms = [double]$row.CPUStartTime
            if ($ms -lt $t0.TotalMilliseconds -or $ms -gt $t1.TotalMilliseconds) { continue }
            $ft += [double]$row.FrameTime; $times += $ms - $t0.TotalMilliseconds
        }
    }
    if ($ft.Count -lt 50) { Say "  $label`: only $($ft.Count) frames"; return $null }
    $sorted = @($ft | Sort-Object)
    $n = $sorted.Count
    $median = $sorted[[int]($n / 2)]
    $sum = ($ft | Measure-Object -Sum).Sum
    $hitch = 0; $hitchEarly = 0; $big = 0
    for ($i = 0; $i -lt $n; $i++) {
        if ($ft[$i] -gt 2 * $median) { $hitch++; if ($times[$i] -lt 5000) { $hitchEarly++ } }
        if ($ft[$i] -gt 50) { $big++ }
    }
    $res = [pscustomobject][ordered]@{
        time = (Get-Date).ToString('s'); tweak = $Tweak; config = $label; take = $Take; cap = $Cap; copy = $Copy
        frames = $n; seconds = [math]::Round($sum / 1000, 1); avgFps = [math]::Round(1000 * $n / $sum, 1)
        low1 = [math]::Round(1000 / $sorted[[int][math]::Floor($n * 0.99)], 1); low01 = [math]::Round(1000 / $sorted[[int][math]::Floor($n * 0.999)], 1)
        medianMs = [math]::Round($median, 3); hitch2x = $hitch; hitch2xFirst5s = $hitchEarly; over50ms = $big
        maxMs = [math]::Round($sorted[$n - 1], 1); probeFps = $probeFps
        cpuBusy = [math]::Round((Import-Csv $csv | Where-Object { $pid0 -contains $_.ProcessID } | ForEach-Object { [double]$_.CPUBusy } | Measure-Object -Average).Average, 2)
        gpuBusy = [math]::Round((Import-Csv $csv | Where-Object { $pid0 -contains $_.ProcessID } | ForEach-Object { [double]$_.GPUBusy } | Measure-Object -Average).Average, 2)
    }
    Say ("  {0,-9} {1,6} FPS  1% {2,6}  0.1% {3,6}  >2x med {4,3} ({5} in first 5 s)  >50ms {6}  max {7} ms  cpu {8} gpu {9} ms  (probe {10})" -f `
        $label, $res.avgFps, $res.low1, $res.low01, $res.hitch2x, $res.hitch2xFirst5s, $res.over50ms, $res.maxMs, $res.cpuBusy, $res.gpuBusy, $res.probeFps)
    return $res
}

# -Workload travel: a level entry as a player gets it. Travels to -TravelTo, then to -TravelBack (same game as the take; the take's level is only where the copy starts), and for
# each: the time from the travel command until Spyro stands in the new level, and the 8 s after arrival
# (frames over 50 ms that the main game, waiting at 30, did not show at the same moment: the game's own).
function Measure-Travel([string] $label) {
    $pid0 = @(Get-GameProcesses -Dir $dir -Names 'Spyro-Win64-Shipping' | ForEach-Object { "$($_.Id)" })
    $csv = Join-Path $outDir ("{0:D2}_{1}.csv" -f $script:runNo, $label)
    $script:runNo++
    $pm = Start-Process -FilePath $presentMon -PassThru -WindowStyle Hidden -ArgumentList @('--process_name',
        'Spyro-Win64-Shipping.exe', '--timed', 70, '--terminate_after_timed', '--no_console_stats',
        '--stop_existing_session', '--output_file', "`"$csv`"")
    Start-Sleep -Milliseconds 1500
    $marks = @()
    foreach ($to in @($TravelTo, $TravelBack)) {
        $a = ((Get-Date) - $pm.StartTime).TotalMilliseconds
        $r = Invoke-In $dir "travel $to" 90
        $b = ((Get-Date) - $pm.StartTime).TotalMilliseconds
        if (-not $r.Ok) { Say "  travel $to`: $($r.Text)" }
        Start-Sleep -Seconds 8
        $marks += [pscustomobject]@{ To = $to; Start = $a; Arrived = $b; End = $b + 8000 }
    }
    $null = $pm.WaitForExit(90000)
    if (-not (Test-Path $csv)) { return $null }
    $rows = @(Import-Csv $csv)
    # CPUStartTime counts from PresentMon's own start, a few hundred ms after its process started: the windows
    # are good to that.
    $mine = @($rows | Where-Object { $pid0 -contains $_.ProcessID })
    $canary = @($rows | Where-Object { $pid0 -notcontains $_.ProcessID -and [double]$_.FrameTime -gt 50 } | ForEach-Object { , @([double]$_.CPUStartTime, ([double]$_.CPUStartTime + [double]$_.FrameTime)) })
    $res = [ordered]@{ time = (Get-Date).ToString('s'); tweak = $Tweak; config = $label; workload = 'travel'; copy = $Copy }
    $i = 0
    foreach ($m in $marks) {
        $i++
        $after = @($mine | Where-Object { [double]$_.CPUStartTime -ge $m.Arrived -and [double]$_.CPUStartTime -lt $m.End })
        $own = @($after | Where-Object { $f = [double]$_.FrameTime; $st = [double]$_.CPUStartTime
            $f -gt 50 -and -not ($canary | Where-Object { $st -lt $_[1] + 20 -and $st + $f -gt $_[0] - 20 }) })
        $res["travel${i}To"] = $m.To
        $res["travel${i}Sec"] = [math]::Round(($m.Arrived - $m.Start) / 1000, 2)
        $res["after${i}Own50"] = $own.Count
        $res["after${i}MaxMs"] = if ($after.Count) { [math]::Round(($after | ForEach-Object { [double]$_.FrameTime } | Measure-Object -Maximum).Maximum, 1) } else { $null }
        $res["after${i}Fps"] = if ($after.Count) { [math]::Round(1000 * $after.Count / ($after | ForEach-Object { [double]$_.FrameTime } | Measure-Object -Sum).Sum, 1) } else { $null }
    }
    $o = [pscustomobject]$res
    Say ("  {0,-9} to {1}: {2} s, after: own >50ms {3}, max {4} ms, {5} FPS | to {6}: {7} s, after: own >50ms {8}, max {9} ms, {10} FPS" -f $label,
        $o.travel1To, $o.travel1Sec, $o.after1Own50, $o.after1MaxMs, $o.after1Fps, $o.travel2To, $o.travel2Sec, $o.after2Own50, $o.after2MaxMs, $o.after2Fps)
    return $o
}

function Measure-Any([string] $label) { if ($Workload -eq 'travel') { Measure-Travel $label } else { Measure-Run $label } }

$script:savedEnv = $env:SPYRO_GAME_DIR
$script:runNo = 0
$results = @()
try {
    if (-not (Test-Path $presentMon)) { throw "PresentMon not found: $presentMon" }
    $null = Invoke-In $install 'cap 30'
    $exists = Test-Path (Join-Path $dir 'gamecopy.json')
    & (Join-Path $RepoRoot 'tools\New-GameCopy.ps1') -Name $Copy -Refresh:$exists -Window $Window -Graphics keep 2>&1 | Where-Object { "$_" -notmatch 'up to date|Deployed Lua' } | ForEach-Object { Say "  $_" }
    $cfgDir = Join-Path (Get-Content (Join-Path $dir 'gamecopy.json') -Raw | ConvertFrom-Json).savedDir 'Config\WindowsNoEditor'
    Stop-Copy
    if (-not (Test-Path (Join-Path $backup 'Engine.ini'))) {
        New-Item -ItemType Directory -Force $backup | Out-Null
        Copy-Item (Join-Path $cfgDir '*.ini') $backup -Force
    }
    $inputs = Join-Path $dir "Falcon\Binaries\Win64\ue4ss\Mods\SpyroFpsProbe\replay_${Take}_inputs.csv"
    if (-not (Test-Path $inputs)) { throw "take $Take is not in copy $Copy ($inputs)" }
    $script:takeSeconds = [int][math]::Ceiling([double]((Get-Content $inputs -Tail 1) -split ',')[0]) + 8
    Say "tweak $Tweak ($(if ($isIni) { 'ini, a launch per run' } else { 'console, live' })): $($t.note); take $Take ~$($script:takeSeconds) s, cap $Cap, copy $Copy"

    if ($isIni) {
        for ($i = 0; $i -lt $Repeat; $i++) {
            $order = if (($i % 2 -eq 0) -xor [bool]$TweakFirst) { @($false, $true) } else { @($true, $false) }
            foreach ($withTweak in $order) {
                Start-Copy $withTweak
                $r = Measure-Any $(if ($withTweak) { 'tweak' } else { 'baseline' })
                if ($r) { $results += $r }
            }
        }
    } else {
        Start-Copy $false
        $resetCmd = (@($t.reset, (Get-ScalabilityCommands)) | Where-Object { $_ }) -join '; '
        # Warm-up: the first replay after a launch loads what later runs find cached; the first 12 s of it are enough.
        if (-not $NoWarmup) {
            if ($Workload -eq 'travel') { foreach ($to in $TravelTo, $TravelBack) { $w = Invoke-In $dir "travel $to" 90; Say "  warm-up travel: $($w.Text)" } }
            else { $w = Invoke-In $dir "replay take=$Take cap=$Cap to=12" 90; Say "  warm-up: $($w.Text)" }
        }
        $seq = @(); for ($i = 0; $i -lt $Repeat; $i++) { $seq += $(if ($i % 2 -eq 0) { @($false, $true) } else { @($true, $false) }) }
        if ($TweakFirst) { $seq = @($seq | ForEach-Object { -not $_ }) }
        foreach ($withTweak in $seq) {
            if ($resetCmd) { $null = Invoke-In $dir "console $resetCmd" 10 }
            if ($withTweak -and $t.console) { $a = Invoke-In $dir "console $($t.console)" 10; if (-not $a.Ok) { Say "  console: $($a.Text)" } }
            Start-Sleep -Seconds 2
            $r = Measure-Any $(if ($withTweak) { 'tweak' } else { 'baseline' })
            if ($r) { $results += $r }
        }
    }
    foreach ($r in $results) { Add-Content -Path $jsonl -Value ($r | ConvertTo-Json -Compress) -Encoding ascii }
    Write-Output ''
    if ($Workload -eq 'travel') {
        Write-Output "| $Tweak (travel) | runs | to $TravelTo s | own >50 ms after | max ms after | to $TravelBack s | own >50 ms after | max ms after |"
        Write-Output '|---|---|---|---|---|---|---|---|'
    } else {
        Write-Output "| $Tweak | runs | avg FPS | 1% low | 0.1% low | >2x median | of them first 5 s | >50 ms | max ms |"
        Write-Output '|---|---|---|---|---|---|---|---|---|'
    }
    foreach ($g in $results | Group-Object config) {
        $avg = { param($p) [math]::Round(($g.Group | Measure-Object $p -Average).Average, 1) }
        if ($Workload -eq 'travel') {
            Write-Output ("| {0} | {1} | {2} | {3} | {4} | {5} | {6} | {7} |" -f $g.Name, $g.Count, (& $avg travel1Sec), (& $avg after1Own50), (& $avg after1MaxMs), (& $avg travel2Sec), (& $avg after2Own50), (& $avg after2MaxMs))
        } else {
            Write-Output ("| {0} | {1} | {2} | {3} | {4} | {5} | {6} | {7} | {8} |" -f $g.Name, $g.Count, (& $avg avgFps), (& $avg low1), (& $avg low01), (& $avg hitch2x), (& $avg hitch2xFirst5s), (& $avg over50ms), (& $avg maxMs))
        }
    }
    Say "output in $outDir"
} finally {
    $env:SPYRO_GAME_DIR = $script:savedEnv
    Stop-Copy
    if ($cfgDir -and (Test-Path (Join-Path $backup 'Engine.ini'))) { Copy-Item (Join-Path $backup '*') $cfgDir -Force }
}
exit 0
