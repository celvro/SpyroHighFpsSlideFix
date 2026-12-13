<#
.SYNOPSIS
    Game-test script (queue it -Exclusive): can several games hold a high framerate at once? Brings up game
    copies that are not coordinator slots (default e, f, g, h; created if missing, removed afterwards unless kept)
    next to the coordinator's game, puts every game in the same level, then for each settings set (the games'
    current settings, then every graphics setting at its lowest, applied live through the probe's `console`)
    runs N = 1..all games uncapped (the rest at cap 30) and measures each game's framerate over the same window,
    from the probe's frame counter and from PresentMon (CPUBusy/GPUBusy per process).

    The coordinator's own copies (its slots) cannot be started from a test, hence copies outside the slots.
    docs/multicopy.md, "Copies at a high framerate", has the results.
#>
param([string[]] $Copies = @('e', 'f', 'g', 'h'), [int] $Window = 8, [string] $Level = 'LS102',
      [string[]] $Keep = @('h'), [string[]] $Sets = @('current', 'low'), [switch] $Background)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$install = $InstallDir
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$newCopy = Join-Path $RepoRoot 'tools\New-GameCopy.ps1'
$copyRoot = if ($env:SPYRO_COPIES_ROOT) { $env:SPYRO_COPIES_ROOT } else { 'C:\SpyroCopies' }
$presentMon = 'C:\Program Files (x86)\CapFrameX\PresentMon\PresentMon-2.2.0-x64.exe'
$outDir = Join-Path $RepoRoot ("build\multicopy\fps_{0}" -f (Get-Date -Format yyyyMMdd_HHmmss))
New-Item -ItemType Directory -Force $outDir | Out-Null

# Lowest graphics: every scalability group at 0 (sg.ResolutionQuality 50 is UE's low render scale), plus the
# r.* the game's own graphics menu writes into [SystemSettings] (Engine.ini), each at its lowest.
$LowCommands = 'sg.ResolutionQuality 50; sg.ViewDistanceQuality 0; sg.AntiAliasingQuality 0; sg.ShadowQuality 0; ' +
    'sg.PostProcessQuality 0; sg.TextureQuality 0; sg.EffectsQuality 0; sg.FoliageQuality 0; r.MotionBlurQuality 0; ' +
    'r.BloomQuality 0; r.SSR.Quality 0; r.AmbientOcclusionLevels 0; r.Tonemapper.Quality 0; r.PostProcessAAQuality 0; ' +
    'r.DepthOfFieldQuality 0'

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
function Get-Shipping([string] $dir) { @(Get-GameProcesses -Dir $dir -Names 'Spyro-Win64-Shipping') }
function Get-Name([string] $dir) { if ($dir -eq $install) { 'main' } else { Split-Path $dir -Leaf } }

# The [ScalabilityGroups] and [SystemSettings] values a game started with, as console commands, to put the
# coordinator's game back afterwards (console changes are not written to the ini, but the next test should
# not inherit them either way).
function Get-RestoreCommands([string] $savedDir) {
    $cfg = Join-Path $savedDir 'Config\WindowsNoEditor'
    $cmds = @()
    foreach ($f in 'GameUserSettings.ini', 'Engine.ini') {
        $p = Join-Path $cfg $f
        if (-not (Test-Path $p)) { continue }
        $section = ''
        foreach ($line in Get-Content $p) {
            if ($line -match '^\[(.+)\]') { $section = $Matches[1]; continue }
            if ($section -in 'ScalabilityGroups', 'SystemSettings' -and $line -match '^((?:sg|r)\.[\w.]+)=(.+)$') { $cmds += "$($Matches[1]) $($Matches[2])" }
        }
    }
    $cmds -join '; '
}

# Probe frame counters and PresentMon over the same window. Returns name -> { fps, pmFps, cpu, gpu }.
function Measure-All([string[]] $dirs) {
    $csv = Join-Path $outDir ("pm_{0:HHmmss}.csv" -f (Get-Date))
    $pm = Start-Process -FilePath $presentMon -PassThru -WindowStyle Hidden -ArgumentList @('--process_name',
        'Spyro-Win64-Shipping.exe', '--timed', $Window, '--terminate_after_timed', '--no_console_stats',
        '--stop_existing_session', '--output_file', "`"$csv`"")
    $a = @{}; foreach ($d in $dirs) { $a[$d] = Get-Frame $d }
    $cpu0 = Get-Date
    $cpuSamples = (Get-Counter '\Processor(_Total)\% Processor Time' -SampleInterval 1 -MaxSamples ([math]::Max(1, $Window - 2)) -ErrorAction SilentlyContinue).CounterSamples
    $left = $Window - ((Get-Date) - $cpu0).TotalSeconds
    if ($left -gt 0) { Start-Sleep -Milliseconds ([int]($left * 1000)) }
    $out = [ordered]@{}
    foreach ($d in $dirs) {
        $b = Get-Frame $d
        $out[$d] = [ordered]@{ fps = $(if ($a[$d] -and $b) { [math]::Round(($b.Frame - $a[$d].Frame) / ($b.Time - $a[$d].Time).TotalSeconds, 1) } else { $null }) }
    }
    $null = $pm.WaitForExit(($Window + 15) * 1000)
    if (Test-Path $csv) {
        $rows = @(Import-Csv $csv)
        foreach ($d in $dirs) {
            $ids = @(Get-Shipping $d | ForEach-Object { "$($_.Id)" })
            $mine = @($rows | Where-Object { $ids -contains $_.ProcessID })
            if ($mine.Count -lt 5) { continue }
            $ft = ($mine | ForEach-Object { [double]$_.FrameTime } | Measure-Object -Average).Average
            $out[$d].pmFps = [math]::Round(1000 / $ft, 1)
            $out[$d].cpu = [math]::Round(($mine | ForEach-Object { [double]$_.CPUBusy } | Measure-Object -Average).Average, 2)
            $out[$d].gpu = [math]::Round(($mine | ForEach-Object { [double]$_.GPUBusy } | Measure-Object -Average).Average, 2)
        }
    }
    $out['_cpuTotal'] = if ($cpuSamples) { [math]::Round(($cpuSamples | Measure-Object CookedValue -Average).Average, 0) } else { $null }
    return $out
}

$started = @(); $made = @(); $launched = @{}
$saved = $env:SPYRO_GAME_DIR
$restoreMain = Get-RestoreCommands $SavedDir
$results = @()
try {
    if (-not (Test-Path $presentMon)) { throw "PresentMon not found: $presentMon" }
    if (-not (Get-Shipping $install).Count) { throw 'the coordinator''s game is not running' }
    $null = Invoke-In $install 'cap 30'
    $mainState = (Invoke-In $install 'state' 10).Text
    Say "main: $mainState"

    # Start every copy, then wait for them together.
    foreach ($c in $Copies) {
        $dir = Join-Path $copyRoot $c
        $exists = Test-Path (Join-Path $dir 'gamecopy.json')
        if (-not $exists) { $made += $c }
        & $newCopy -Name $c -Refresh:$exists -Graphics keep 2>&1 | Where-Object { "$_" -notmatch 'up to date|Deployed Lua' } | ForEach-Object { Say "  $_" }
        $env:SPYRO_GAME_DIR = $dir
        & (Join-Path $RepoRoot 'tools\Restart-Game.ps1') -Wait 0 2>&1 | ForEach-Object { Say "  [$c] $_" }
        $env:SPYRO_GAME_DIR = $saved
        $launched[$dir] = Get-Date
        $started += $dir
    }
    $ready = @($install)
    $deadline = (Get-Date).AddSeconds(150)
    $pending = @($started)
    while ($pending.Count -and (Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 4
        foreach ($dir in @($pending)) {
            if (-not (Get-Shipping $dir).Count) { Say "$(Get-Name $dir) exited"; $pending = @($pending | Where-Object { $_ -ne $dir }); continue }
            $s = Invoke-In $dir 'state' 5
            if ($s.Ok -and $s.Text -match 'travelling=false swapping=false' -and $s.Text -match 'level=(LS\d+) ') {
                $lv = $Matches[1]
                $null = Invoke-In $dir 'cap 30'
                if ($lv -ne $Level) {
                    Say "$(Get-Name $dir) in $lv, travelling to $Level"
                    $null = Invoke-In $dir "travel $Level" 90
                }
                Say "$(Get-Name $dir) ready after $([int]((Get-Date) - $launched[$dir]).TotalSeconds) s"
                $ready += $dir
                $pending = @($pending | Where-Object { $_ -ne $dir })
            }
        }
    }
    if ($pending.Count) { Say "never reached a level: $(($pending | ForEach-Object { Get-Name $_ }) -join ', ')" }
    Start-Sleep -Seconds 3   # let the last travel's loading settle

    # -Background: only the main game uncapped (its own settings), the copies at 30 as a 30 FPS test would run
    # them: all copies at their current settings, then at the lowest, then closed one at a time down to none;
    # last, the main game alone at the lowest.
    if ($Background) {
        $null = Invoke-In $install 'cap 0' 10
        $steps = @(@{ label = 'copies current'; act = $null }, @{ label = 'copies low'; act = 'low' })
        for ($k = $ready.Count - 1; $k -ge 1; $k--) { $steps += @{ label = 'copies low'; act = "close $k" } }
        $steps += @{ label = 'main low, alone'; act = 'mainlow' }
        $alive = @($ready)
        foreach ($st in $steps) {
            if ($st.act -eq 'low') { foreach ($d in $alive | Where-Object { $_ -ne $install }) { $null = Invoke-In $d "console $LowCommands" 10 } }
            elseif ($st.act -eq 'mainlow') { $null = Invoke-In $install "console $LowCommands" 10 }
            elseif ($st.act -like 'close *') {
                $d = $alive[-1]
                foreach ($p in Get-GameProcesses -Dir $d) { $null = $p.CloseMainWindow(); if (-not $p.WaitForExit(20000)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
                $alive = @($alive | Where-Object { $_ -ne $d })
            }
            Start-Sleep -Seconds 2
            $m = Measure-All $alive
            $x = $m[$install]
            $copiesFps = ($alive | Where-Object { $_ -ne $install } | ForEach-Object { $m[$_].fps }) -join ','
            Say ("{0}, {1} copies at 30: main {2} (pm {3}, cpu {4} gpu {5} ms) | copies {6} | CPU total {7}%" -f $st.label, ($alive.Count - 1), $x.fps, $x.pmFps, $x.cpu, $x.gpu, $copiesFps, $m['_cpuTotal'])
            $results += [pscustomobject]@{ Set = $st.label; Uncapped = "main + $($alive.Count - 1) at 30"; Fps = $x.fps; Min = $x.fps
                Cpu = $x.cpu; Gpu = $x.gpu; Capped = $copiesFps; CpuTotal = $m['_cpuTotal'] }
        }
        $Sets = @()
    }

    foreach ($set in $Sets) {
        if ($set -eq 'low') {
            foreach ($d in $ready) { $r = Invoke-In $d "console $LowCommands" 10; if (-not $r.Ok) { Say "$(Get-Name $d) console: $($r.Text)" } }
            Say "low settings applied; read back in main: $((Invoke-In $install 'console get sg.ShadowQuality r.ScreenPercentage' 10).Text)"
            Start-Sleep -Seconds 2
        }
        for ($n = 1; $n -le $ready.Count; $n++) {
            for ($i = 0; $i -lt $ready.Count; $i++) { $null = Invoke-In $ready[$i] ($(if ($i -lt $n) { 'cap 0' } else { 'cap 30' })) 10 }
            Start-Sleep -Seconds 2
            $m = Measure-All $ready
            $fast = @($ready[0..($n - 1)])
            $line = ($fast | ForEach-Object { $x = $m[$_]; '{0} {1} (pm {2}, cpu {3} gpu {4} ms)' -f (Get-Name $_), $x.fps, $x.pmFps, $x.cpu, $x.gpu }) -join '; '
            $slow = ($ready | Where-Object { $fast -notcontains $_ } | ForEach-Object { $m[$_].fps }) -join ','
            Say "$set, $n uncapped: $line | capped 30: $slow | CPU total $($m['_cpuTotal'])%"
            $fpsList = @($fast | ForEach-Object { $m[$_].fps } | Where-Object { $_ })
            $results += [pscustomobject]@{ Set = $set; Uncapped = $n; Fps = ($fpsList -join ', ')
                Min = $(if ($fpsList.Count) { ($fpsList | Measure-Object -Minimum).Minimum } else { $null })
                Cpu = (($fast | ForEach-Object { $m[$_].cpu }) -join ', '); Gpu = (($fast | ForEach-Object { $m[$_].gpu }) -join ', ')
                Capped = $slow; CpuTotal = $m['_cpuTotal'] }
        }
    }
    Write-Output ''
    Write-Output '| Settings | Games uncapped | FPS each (probe) | min | CPUBusy ms | GPUBusy ms | others at 30 | CPU total % |'
    Write-Output '|---|---|---|---|---|---|---|---|'
    foreach ($r in $results) { Write-Output ('| {0} | {1} | {2} | {3} | {4} | {5} | {6} | {7} |' -f $r.Set, $r.Uncapped, $r.Fps, $r.Min, $r.Cpu, $r.Gpu, $r.Capped, $r.CpuTotal) }
    $results | ConvertTo-Json | Set-Content (Join-Path $outDir 'results.json')
    Say "output in $outDir"
} finally {
    $env:SPYRO_GAME_DIR = $saved
    if ($restoreMain) { $null = Invoke-In $install "console $restoreMain" 10 }
    $null = Invoke-In $install 'cap 30' 10
    foreach ($dir in $started) {
        foreach ($p in Get-GameProcesses -Dir $dir) { $null = $p.CloseMainWindow(); if (-not $p.WaitForExit(20000)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
    }
    foreach ($c in $made) { if ($Keep -notcontains $c) { Start-Sleep -Seconds 2; & $newCopy -Name $c -Remove 2>&1 | ForEach-Object { Say "  $_" } } }
}
exit 0
