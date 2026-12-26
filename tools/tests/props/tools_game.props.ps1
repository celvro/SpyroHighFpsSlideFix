# Rules of the scripts that share, start, restart and watch the game.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Harness.ps1"

$temp = {
    $tempDir = Join-Path ([IO.Path]::GetTempPath()) "toolsprops_$PID"
    Remove-Item $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    $null = New-Item -ItemType Directory -Force $tempDir
    function Test-NoBom($path) { if ([IO.File]::ReadAllBytes($path)[0] -eq 0xEF) { throw "$path starts with a BOM" } }
    function Get-GameTestPath($name) { Join-Path $tempDir $name }
}

Property 'an ini key is set in its own section and nothing else changes' -Script 'tools\Config.ps1' -Functions 'Set-IniSection' `
    -Gen { param($r) @{ has = $r.Next(0, 2); other = $r.Next(0, 2); value = $r.Next(1, 9) } } -Check {
        param($c)
        $lines = [Collections.Generic.List[string]]@('[A]', 'keep=1')
        if ($c.has) { $lines.Add('key=0') }
        $lines.Add('[B]'); if ($c.other) { $lines.Add('key=77') }
        $want = @('[A]', 'keep=1', "key=$($c.value)", '[B]') + @(if ($c.other) { 'key=77' })
        foreach ($again in 1, 2) { Set-IniSection $lines 'A' @{ key = $c.value } }
        if (Compare-Object $want $lines) { throw ($lines -join '|') }
    } -Breaks @{ Old = ' -and -not $lines[$i].StartsWith(''['')'; New = '' }

Property 'shadows off writes once and keeps the rest of the player''s settings' -Script 'tools\Config.ps1' -Functions 'Set-IniSection', 'Set-ShadowsOff' -Cases 3 -Setup $temp `
    -Check {
        $ini = Join-Path $tempDir 'GameUserSettings.ini'
        [IO.File]::WriteAllLines($ini, [string[]]('[ScalabilityGroups]', 'sg.ShadowQuality=3', 'sg.FoliageQuality=3', '[X]', 'bUseVSync=True'))
        if (@(Set-ShadowsOff $tempDir).Count -ne 2) { throw 'both files must change the first time' }
        if (((Get-Content $ini) -join '|') -ne '[ScalabilityGroups]|sg.ShadowQuality=0|sg.FoliageQuality=3|[X]|bUseVSync=True') { throw (Get-Content $ini) }
        if (@(Set-ShadowsOff $tempDir).Count) { throw 'rewritten with nothing to change' }
    } -Breaks @{ Old = 'if (($lines -join "`n") -ne $before)'; New = 'if ($true)' }

Property 'a copy''s low graphics leave what the game simulates alone' -Script 'tools\Config.ps1' -Functions 'Set-IniSection', 'Set-LowGraphics' -Cases 1 -Setup $temp -Check {
        $keep = 'sg.ViewDistanceQuality=3', 'sg.EffectsQuality=3', 'sg.FoliageQuality=3'
        [IO.File]::WriteAllLines((Join-Path $tempDir 'GameUserSettings.ini'), [string[]](@('[ScalabilityGroups]') + $keep))
        Set-LowGraphics $tempDir
        $now = Get-Content (Join-Path $tempDir 'GameUserSettings.ini')
        foreach ($k in $keep) { if ($now -notcontains $k) { throw "lost $k" } }
    } -Breaks @{ Old = "'sg.TextureQuality' = '0' }"; New = "'sg.TextureQuality' = '0'; 'sg.EffectsQuality' = '0'; 'sg.ViewDistanceQuality' = '0' }" }

Property 'a game''s processes are those started from its own folder' -Script 'tools\Config.ps1' -Functions 'Get-GameProcesses' `
    -Gen { param($r) @{ mine = $r.Next(0, 3); other = $r.Next(0, 3); slash = '', '\' | Select-Object -Index $r.Next(0, 2) } } -Check {
        param($c)
        function Get-Process {
            foreach ($i in 1..3) { if ($i -le $c.mine) { [pscustomobject]@{ Path = 'C:\COPIES\a\Spyro.exe' } }; if ($i -le $c.other) { [pscustomobject]@{ Path = 'C:\Copies\ab\Spyro.exe' } } }
            [pscustomobject]@{ Path = $null }
        }
        $n = @(Get-GameProcesses -Dir "C:\Copies\a$($c.slash)").Count
        if ($n -ne $c.mine) { throw "$n processes, want $($c.mine)" }
    } -Breaks @(
        @{ Old = '$Dir.TrimEnd(''\'') + ''\'''; New = '$Dir.TrimEnd(''\'')' }
        @{ Old = '$path -and $path.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)'; New = '$path' })

Property 'a state file is replaced although a reader holds it for a moment' -Script 'tools\GameTest.ps1' -Functions 'Write-JsonAtomic' -Cases 2 -Setup $temp `
    -Gen { param($r) @{ held = $r.Next(150, 400); n = $r.Next() } } -Check {
        param($c)
        $f = Join-Path $tempDir 'state.json'
        Write-JsonAtomic $f @{ n = 0 }
        $reader = [IO.File]::Open($f, 'Open', 'Read', 'ReadWrite')
        $ps = [PowerShell]::Create().AddScript('param($f, $ms) Start-Sleep -Milliseconds $ms; $f.Dispose()').AddArgument($reader).AddArgument($c.held)
        $wait = $ps.BeginInvoke()
        try { Write-JsonAtomic $f @{ n = $c.n } } finally { $null = $ps.EndInvoke($wait); $ps.Dispose() }
        if ((Get-Content $f -Raw | ConvertFrom-Json).n -ne $c.n) { throw 'old content' }
        Test-NoBom $f
        if (@(Get-ChildItem $tempDir).Count -ne 1) { throw 'temp file left behind' }
    } -Breaks @(
        @{ Old = 'if ($try -ge 40)'; New = 'if ($try -ge 1)' }
        @{ Old = 'Replace($tmp, $path, [NullString]::Value)'; New = 'Replace($tmp, $path, $null)' }
        @{ Old = '[Text.UTF8Encoding]::new($false)'; New = '[Text.UTF8Encoding]::new($true)' })

Property 'a heartbeat counts only for the very process that wrote it' -Script 'tools\GameTest.ps1' -Functions 'Get-GameTestCoordinator' -Cases 4 -Setup $temp `
    -Gen { param($r) @{ reused = $r.Next(0, 2) } } -Check {
        param($c)
        $start = (Get-Process -Id $PID).StartTime.AddSeconds(-$c.reused).ToString('o')
        [IO.File]::WriteAllText((Get-GameTestPath 'coordinator.json'), (@{ pid = $PID; processStart = $start } | ConvertTo-Json))
        if ([bool](Get-GameTestCoordinator) -eq [bool]$c.reused) { throw "reused pid: $($c.reused)" }
    } -Breaks @{ Old = 'if ($p.StartTime.ToString(''o'') -ne $hb.processStart) { return $null }'; New = '' }

$priorities = 'Read-JsonObject', 'Get-PriorityMap', 'Write-JsonAtomic', 'Update-StalePriorities'
Property 'a merged session''s priority is parked but still applies; a fresh or working one stays live' -Script 'tools\GameTest.ps1' -Functions $priorities -Cases 1 -Setup $temp -Check {
        $ErrorActionPreference = 'Continue'
        $MainRepoRoot = Join-Path $tempDir 'main'
        function Invoke-Git { & git -C $MainRepoRoot -c user.name=t -c user.email=t@t -c commit.gpgsign=false @args 2>&1 | Out-Null }
        $null = New-Item -ItemType Directory $MainRepoRoot
        Invoke-Git init -b main; Invoke-Git commit --allow-empty -m a
        foreach ($b in 'merged', 'working', 'fresh') { if ($b -eq 'fresh') { Invoke-Git merge --no-ff -m m merged }; Invoke-Git worktree add -b $b ".claude/worktrees/$b"
            if ($b -ne 'fresh') { & git -C "$MainRepoRoot\.claude\worktrees\$b" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit --allow-empty -m $b 2>&1 | Out-Null } }
        Write-JsonAtomic (Get-GameTestPath 'priorities.json') @{ merged = 5; working = 6; fresh = 7; deleted = 8 }
        $r = Update-StalePriorities
        $got = "$($r.Parked)|$($r.Restored)|$($r.Dropped)"
        if ($got -ne 'merged||deleted') { throw $got }
        $map = Get-PriorityMap
        if ($map.merged -ne 5 -or $map.working -ne 6 -or $map.fresh -ne 7 -or $map.ContainsKey('deleted')) { throw ($map | ConvertTo-Json -Compress) }
        $null = New-Item -ItemType Directory (Get-GameTestPath 'queue')
        [IO.File]::WriteAllText((Get-GameTestPath 'queue\1.json'), '{"worker":"merged"}')
        if ("$((Update-StalePriorities).Restored)" -ne 'merged') { throw 'a session that queues again is not restored' }
    } -Breaks @(
        @{ Old = 'if ($head -and -not $firstParent[$head])'; New = 'if ($head)' }
        @{ Old = "'priorities-dormant.json', 'priorities.json'"; New = "'priorities.json'" })

# The probe's answers in order; Join-Path is what hands the function its path.
$probe = {
    $script:asked = 0; $script:sleeps = 0
    function Join-Path { 'Fake-Probe' }
    function Start-Sleep { $script:sleeps++ }
    function Log { }
    function Fake-Probe([string] $Line) {
        if ($Line -like 'settle*' -or $Line -like 'console*') { $global:LASTEXITCODE = $(if ($c.old) { 1 } else { 0 }); return $(if ($c.old) { 'unknown command' } else { 'ok' }) }
        $global:LASTEXITCODE = 0
        if ($Line -like 'eval*') { return "$($c.reads)" }
        $script:asked++
        $good = $script:asked -gt $c.answers.Count -or $c.answers[$script:asked - 1]
        "level=LS104 travelling=$(if ($good) { 'false' } else { 'true' }) swapping=false"
    }
}
Property 'a level has settled after three good answers in a row' -Script 'tools\Coordinate-GameTests.ps1' -Functions 'Wait-LevelSettled' -Setup $probe `
    -Gen { param($r) @{ old = $true; answers = @(1..8 | ForEach-Object { $r.Next(0, 3) -gt 0 }) } } -Check {
        param($c)
        Wait-LevelSettled 'LS104'
        $all = $c.answers + @($true, $true, $true)
        $want = 3; while (-not ($all[$want - 1] -and $all[$want - 2] -and $all[$want - 3])) { $want++ }
        if ($script:asked -ne $want) { throw "settled after $($script:asked) answers, want $want" }
    } -Breaks @(
        @{ Old = '{ $settled++ } else { $settled = 0 }'; New = '{ $settled++ }' }
        @{ Old = 'while ($settled -lt 3)'; New = 'while ($settled -lt 1)' })

Property 'a console variable that reads back another value is reported as failed' -Script 'tools\Coordinate-GameTests.ps1' -Functions 'Set-TestCvar' -Setup $probe `
    -Gen { param($r) @{ old = $false; reads = $r.Next(0, 4); want = $r.Next(0, 2); answers = @() } } -Check {
        param($c)
        $DryRun = $false
        $said = Set-TestCvar 'r.VSync' $c.want
        if (($said -like 'failed*') -ne ($c.reads -ne $c.want)) { throw $said }
    } -Breaks @{ Old = '[int]$read -ne $want'; New = '$false' }

$steam = { . $temp; $AppId = 996580; $steamLog = Join-Path $tempDir 'log.txt'; $SteamSettle = -9; $STEAM_MARGIN = 1; $GameCopy = $null }
Property 'a restart waits for Steam to let go of the launcher, which is enough while a copy runs' -Script 'tools\Restart-Game.ps1' `
    -Functions 'Get-SteamStillTracked', 'Wait-SteamRelease' -Cases 8 -Setup $steam `
    -Gen { param($r) @{ at = $r.Next(1, 20); exe = $r.Next(0, 2); id = $r.Next(1, 9) } } -Check {
        param($c)
        $launcher = 120 + $c.id; $game = 300 + $c.id
        $line = { param($n) [IO.File]::AppendAllText($steamLog, "AppID $AppId no longer tracking PID $n, exit code 0`r`n") }
        foreach ($n in 77, "${launcher}9", "${game}9") { & $line $n }
        $script:ticks = 0; $script:margin = 0
        function Start-Sleep([double] $Seconds, [int] $Milliseconds) {
            if ($Seconds) { $script:margin++; return }
            $script:ticks++
            if ($script:ticks -eq $c.at) { & $line $launcher; if ($c.exe) { & $line $game } }
        }
        Wait-SteamRelease $game, $launcher $launcher 3>$null 6>$null
        if ($script:ticks -ne $c.at -or $script:margin -ne 1) { throw "went on after $($script:ticks) looks, Steam let go at $($c.at)" }
    } -Breaks @(
        @{ Old = 'if ($launcherPids -and (Get-SteamStillTracked $launcherPids) -eq 0)'; New = 'if ($false)' }
        @{ Old = 'tracking PID $_\b"'; New = 'tracking PID $_"' }
        @{ Old = 'tracking PID $_\b"'; New = 'tracking PID"' })

foreach ($t in @(@{ Script = 'tools\Tour-Unattended.ps1'; File = 'autotest.txt' }, @{ Script = 'tools\Sweep-AllGames.ps1'; File = 'scansweep.txt' })) {
    $triggerFile = $t.File
    Property "a trigger file has no BOM to spoil its first option ($($t.Script))" -Script $t.Script -Functions 'Write-Trigger' -Cases 1 -Setup $temp -Check {
        $ProbeDir = $tempDir
        Write-Trigger 'game=2 restart'
        Test-NoBom (Join-Path $tempDir $triggerFile)
    } -Breaks @{ Old = "[IO.File]::WriteAllText((Join-Path `$ProbeDir '$($t.File)'), `$options, [Text.UTF8Encoding]::new(`$false))"
        New = "Set-Content -Path (Join-Path `$ProbeDir '$($t.File)') -Value `$options -Encoding utf8" }
}

Property 'only the tour''s own last line ends the run' -Script 'tools\Tour-Unattended.ps1' -Functions 'Watch-Run' -Cases 12 -Setup $temp `
    -Gen { param($r) @{ lines = $r.Next(1, 6); end = 'done', 'stopped', 'nothing', 'crash' | Select-Object -Index $r.Next(0, 4) } } -Check {
        param($c)
        $log = Join-Path $tempDir 'log.txt'; $stopFile = Join-Path $tempDir 'stop'; $StallMinutes = 99; $script:looks = 0
        $last = @{ done = 'autotest: done, 5 stops'; stopped = 'autotest: stopped'; nothing = 'autotest: none of the stops match' }
        function Start-Sleep {
            $script:looks++
            $text = if ($script:looks -le $c.lines) { 'autotest: stopped at the edge of a drop after 120 units' } else { $last[$c.end] }
            if ($text) { [IO.File]::AppendAllText($log, "[12:00] [SpyroFpsProbe] $text`r`n") }
        }
        function Get-Process { if ($c.end -ne 'crash' -and $script:looks -le $c.lines + 1 -or $script:looks -le $c.lines) { 1 } }
        $got = Watch-Run 6>$null
        if ($got -ne $c.end) { throw "ended as $got, want $($c.end)" }
    } -Breaks @(
        @{ Old = "if (`$text -eq 'autotest: stopped')"; New = "if (`$text -like 'autotest: stopped*')" }
        @{ Old = "if (`$text -match '^autotest: (no stops to run|none of the)') { return 'nothing' }"; New = '' })

Property 'a clip starts at the marked moment of a recording whose clock does not start at 0' -Script 'tools\Recorder.ps1' -Functions 'Find-Ffmpeg', 'Export-ClipSpan' -Cases 1 -Setup $temp -Check {
        $raw = Join-Path $tempDir 'raw.mkv'; $clip = Join-Path $tempDir 'clip.mp4'
        # Black, then white from 4 s of a clock that starts at 2 s.
        & (Find-Ffmpeg) -loglevel error -y -f lavfi -i 'color=black:s=64x48:r=60:d=2[a];color=white:s=64x48:r=60:d=2[b];[a][b]concat' -vf 'setpts=PTS+2/TB' -c:v libx264 -preset ultrafast $raw
        foreach ($c in @{ from = 3.5; first = 'black' }, @{ from = 4.05; first = 'white' }) {
            Export-ClipSpan $raw $clip $c.from 5.5 48 30 30
            $pixel = (& (Find-Ffmpeg) -loglevel error -i $clip -vf 'scale=1:1,format=gray,signalstats,metadata=print:key=lavfi.signalstats.YAVG:file=-' -frames:v 1 -f null - ) -join ' '
            $seen = if ($pixel -match 'YAVG=([\d.]+)') { if ([double]$Matches[1] -gt 128) { 'white' } else { 'black' } }
            if ($seen -ne $c.first) { throw "from $($c.from): first frame $seen, want $($c.first)" }
        }
    } -Breaks @{ Old = '-y -copyts -i $raw'; New = '-y -i $raw' }

Property 'the recorder stops only the ffmpeg it started, and says when that one was gone' -Script 'tools\Recorder.ps1' -Functions 'Get-RecorderProcess', 'Stop-Recorder' -Cases 1 -Setup $temp -Check {
        function Start-Sleep { }
        $log = Join-Path $tempDir 'raw.log'; [IO.File]::WriteAllText($log, 'the window closed')
        $other = Start-Process ping -ArgumentList '-n 20 127.0.0.1' -PassThru -WindowStyle Hidden
        try {
            $said = ''
            try { Stop-Recorder @{ pid = $other.Id; log = $log } } catch { $said = "$_" }
            if ($said -notmatch 'the window closed') { throw "said '$said'" }
            if ($other.HasExited) { throw 'another program was stopped' }
        } finally { if (-not $other.HasExited) { $other.Kill() } }
    } -Breaks @{ Old = " | Where-Object ProcessName -eq 'ffmpeg'"; New = '' }

Property 'a fix-off request turns only the named switches false in the deployed config' -Script 'tools\GameTest.ps1' -Functions 'Disable-FixSwitches' -Cases 3 -Setup $temp -Check {
        $dir = Join-Path $tempDir 'Falcon\Binaries\Win64\ue4ss\Mods\HighFpsSlidingAndJumpFix\Scripts'
        $null = New-Item -ItemType Directory -Force $dir
        $config = Join-Path $dir 'config.lua'
        [IO.File]::WriteAllLines($config, [string[]]('return {', '    FIX_A = true, -- a', '    FIX_AB = true,', '    FIX_B = true,', '}'))
        $changed = @(Disable-FixSwitches $tempDir @('FIX_A', 'FIX_B'))
        if (($changed -join ',') -ne 'FIX_A,FIX_B') { throw "changed: $changed" }
        $text = (Get-Content $config) -join '|'
        if ($text -ne 'return {|    FIX_A = false, -- a|    FIX_AB = true,|    FIX_B = false,|}') { throw $text }
        Test-NoBom $config
        $threw = $false; try { Disable-FixSwitches $tempDir @('FIX_NOPE') } catch { $threw = $true }
        if (-not $threw) { throw 'an unknown switch was accepted' }
    } -Breaks @{ Old = '''${1}false'''; New = '''${1}true''' }

Property 'a character test judges every cap against its own 30 FPS run, and a fix-off run passes only when it differs' -Script 'tools\tests\game\Sp3Char.ps1' -Functions 'Write-Sp3Regression', 'Compare-Sp3To30' `
    -Gen { param($r) @{ ref = 50 + $r.Next(0, 50); pct = $r.Next(-10, 11); off = $r.Next(0, 2) } } -Check {
        param($c)
        $script:Sp3Regression = $true
        $script:Sp3Inv = [Globalization.CultureInfo]::InvariantCulture
        $rows = @([pscustomobject]@{ cap = 30; v = $c.ref }, [pscustomobject]@{ cap = 320; v = $c.ref * (1 + $c.pct / 100); fps = 310 })
        $line = @(Compare-Sp3To30 $rows v apex 2.5 'apex' -ExpectDiffer:([bool]$c.off))
        if ($line.Count -ne 1 -or $line[0] -notlike 'REGRESSION 320 apex *') { throw "lines: $line" }
        $differs = [math]::Abs($c.pct) -gt 2.5
        $want = if ([bool]$c.off -eq $differs) { 'PASS' } else { 'FAIL' }
        if ($line[0] -notmatch " $want ") { throw "$($c.pct)% off=$($c.off): $($line[0])" }
        if (@(Compare-Sp3To30 @($rows[1]) v apex 2 'apex')[0] -notmatch ' ERROR ') { throw 'no 30 FPS run must be an error' }
    } -Breaks @{ Old = '{ [math]::Abs($pct) -le $TolerancePercent }'; New = '{ $true }' }

Remove-Item (Join-Path ([IO.Path]::GetTempPath()) "toolsprops_$PID") -Recurse -Force -ErrorAction SilentlyContinue
Property 'a test is idle only when the probe is writing, nothing happened for the limit, and no wait was asked for' -Script 'tools\GameTest.ps1' -Functions 'Get-IdleVerdict' -Cases 300 `
    -Gen { param($r) @{ now = 1000 + $r.Next(0, 3); written = 1000 - $r.Next(0, 9); last = 1000 - $r.Next(0, 40); wait = @(0, (1000 - $r.Next(0, 30)), (1000 + $r.Next(1, 30)))[$r.Next(0, 3)]; since = @(0, (1000 - $r.Next(0, 30)))[$r.Next(0, 2)] } } -Check {
        param($c)
        $v = Get-IdleVerdict "$($c.written) $($c.last) $($c.wait) player moved" $c.now 15 $c.since
        $fresh = $c.now - $c.written -le 5
        $idleFor = $c.written - [Math]::Max([Math]::Max($c.last, $c.wait), $c.since)
        $want = $fresh -and $c.wait -lt $c.written -and $idleFor -ge 15
        if ([bool]$v -ne $want) { throw "verdict $([bool]$v), want $want for $($c | ConvertTo-Json -Compress)" }
        if ($v -and $v.seconds -ne $idleFor) { throw "idle $($v.seconds) s, want $idleFor" }
        if (Get-IdleVerdict "$($c.written) $($c.last) $($c.wait) x" $c.now 0) { throw 'a limit of 0 must turn the check off' }
    } -Breaks @(
                @{ Old = 'if ($now - $written -gt 5) { return $null }'; New = '' },
                @{ Old = '[Math]::Max($last, $waitUntil)'; New = '$last' },
                @{ Old = '[Math]::Max([Math]::Max($last, $waitUntil), $since)'; New = '[Math]::Max($last, $waitUntil)' })

# Runs the coordinator's real test loop on a stand-in game (this process) and script (it ends at the second look).
Property 'a test loaded ahead is not idle for the time it waited frozen' -Script 'tools\Coordinate-GameTests.ps1' -Functions 'Invoke-Request', 'Get-TestTimeout' -Cases 1 -Setup {
        . $temp
        . ([scriptblock]::Create((Get-FunctionSource 'tools\GameTest.ps1' 'Get-IdleVerdict', 'Write-JsonAtomic') -join "`n"))
        function Log { }
        function Restart-WithCheckout { }
        function Wait-LevelSettled { }
        function Test-InLevel { $true }
        function Set-TestVSync { }
        function Set-TestShadows { }
        function Read-UserSettings { }
        function Get-UserSettingsPath { }
        function Compare-UserSettings { }
        function Get-GameTestCoordinator { }
        function New-HookContext { @{ active = @() } }
        function Step-TestHooks { }
        function Complete-TestHooks { }
        function Get-SlotGame { Get-Process -Id $PID }
        function Start-Sleep { }
        function taskkill.exe { }
        function Start-Process {
            $p = [pscustomobject]@{ Id = 0; Handle = 0; HasExited = $false; ExitCode = 0; looks = 0 }
            $p | Add-Member ScriptMethod WaitForExit { $this.looks++; $this.HasExited = $this.looks -gt 1; $this.HasExited } -PassThru
        }
        $Preload = $true; $DryRun = $false; $IdleSeconds = 15; $IdleStopSeconds = 60; $HangSeconds = 90; $MaxTimeout = 60; $MaxExclusiveTimeout = 60
        $SlotName = 'a'; $GameDir = $tempDir; $RunRequest = Join-Path $tempDir 'request.json'
    } -Check {
        $probe = Join-Path $tempDir 'Falcon\Binaries\Win64\ue4ss\Mods\SpyroFpsProbe'
        $null = New-Item -ItemType Directory -Force $probe
        # The probe writes again after the thaw; its last activity is 100 s old.
        $t = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        [IO.File]::WriteAllText("$probe\activity.txt", "$t $($t - 100) 0 camera turned")
        [IO.File]::WriteAllText("$RunRequest.go", '')
        Invoke-Request ([pscustomobject]@{ id = 't'; worker = 'w'; checkout = $tempDir; branch = 'b'; script = 'test.ps1'; arguments = @(); level = 'LS202'; timeout = 60; exclusive = $true; vsync = 'off'; fixOff = @(); byHand = $false; priority = 0; main = $false; highCap = $false })
        $res = Get-Content (Join-Path $tempDir 'done\t\result.json') -Raw | ConvertFrom-Json
        if ($res.status -ne 'passed') { throw "$($res.status): $($res.note)" }
    } -Breaks @{ Old = ' ([DateTimeOffset]$scriptStarted).ToUnixTimeSeconds()'; New = '' }

$pending = {
    . $temp
    foreach ($d in 'done', 'queue', 'running') { $null = New-Item -ItemType Directory -Force (Get-GameTestPath $d) }
    function Complete-Test($id) {
        $null = New-Item -ItemType Directory -Force (Get-GameTestPath "done\$id")
        [IO.File]::WriteAllText((Get-GameTestPath "done\$id\result.json"), '{"status":"passed","exitCode":0,"seconds":1}')
    }
    # A running test's done folder is there before its result.
    $null = New-Item -ItemType Directory -Force (Get-GameTestPath 'done\t1')
}
Property 'waiting for queued tests ends when each has its result, the queue is paused or no coordinator is left' -Script 'tools\GameTest.ps1' -Functions 'Wait-GameTestResult' -Cases 40 -Setup $pending `
    -Gen { param($r) @{ tests = $r.Next(1, 5); pauseAt = $r.Next(0, 6); diesAt = @(99, $r.Next(2, 5))[$r.Next(0, 2)] } } -Check {
        param($c)
        $script:polls = 0
        function Write-Warning { }
        # Away for a few looks at first, as during a restart.
        function Get-GameTestCoordinator { $script:polls -gt 0 -and $script:polls -lt $c.diesAt }
        function Start-Sleep {
            $script:polls++
            if ($script:polls -gt 40) { throw 'never ended' }
            if ($script:polls -le $c.diesAt) { Complete-Test "t$script:polls" }
            if ($script:polls -eq $c.pauseAt) { [IO.File]::WriteAllText((Get-GameTestPath 'pause'), 'why') }
        }
        Wait-GameTestResult @(1..$c.tests | ForEach-Object { "t$_" })
        $want = if ($c.diesAt -ge $c.tests) { $c.tests } else { $c.diesAt + 20 }
        if ($c.pauseAt) { $want = [Math]::Min($want, $c.pauseAt) }
        if ($script:polls -ne $want) { throw "ended after $($script:polls) tests, want $want" }
    } -Breaks @(
        @{ Old = 'if (-not $left.Count) { return }'; New = 'if ($left.Count -lt $ids.Count) { return }' }
        @{ Old = '-Raw)"; return }'; New = '-Raw)" }' }
        @{ Old = 'if ($gone -gt 20)'; New = 'if ($false)' }
        @{ Old = 'if ($gone -gt 20)'; New = 'if ($gone)' })

Property 'the result of a test that has none yet is exit code 2, not an exception' -Script 'tools\Request-GameTest.ps1' -Functions 'Show-Result' -Cases 3 -Setup $pending -Check {
        function Write-Host { }
        if ((Show-Result 't1') -ne 2) { throw 'no result must be 2' }
        Complete-Test 't1'
        if ((Show-Result 't1') -ne 0) { throw 'a passed test must be 0' }
    } -Breaks @{ Old = 'if (-not (Test-Path -LiteralPath $resultFile)) {'; New = 'if ($false) {' }

Property 'a request from a branch waiting to merge runs before every other, whatever their priority' -Script 'tools\GameTest.ps1' `
    -Functions 'Get-PriorityMap', 'Get-MergeWaiting', 'Get-AgedPriority', 'Get-GameTestQueue' -Cases 10 -Setup $temp `
    -Gen { param($r) @{ other = $r.Next(0, 999); by = @('branch', 'checkout')[$r.Next(0, 2)] } } -Check {
        param($c)
        $GameTestMergePriority = 1000; $GameTestAgePerMinute = 5; $GameTestAgeCap = 300
        $q = Get-GameTestPath 'queue'; $null = New-Item -ItemType Directory -Force $q
        Get-ChildItem $q | Remove-Item
        [IO.File]::WriteAllText((Join-Path $q '20261219_100000_000_busy.json'), "{`"worker`":`"busy`",`"priority`":$($c.other),`"checkout`":`"C:\\w\\busy`",`"branch`":`"claude/busy`"}")
        [IO.File]::WriteAllText((Join-Path $q '20261219_110000_000_ready.json'), '{"worker":"ready","priority":0,"checkout":"C:\\w\\ready-wt","branch":"claude/ready"}')
        Set-Content (Get-GameTestPath 'merge-waiting.txt') $(if ($c.by -eq 'branch') { 'claude/ready' } else { 'ready-wt' })
        $first = (Get-GameTestQueue)[0].Id
        if ($first -notlike '*_ready') { throw "first: $first (other priority $($c.other), waiting by $($c.by))" }
    } -Breaks @{ Old = 'foreach ($name in Get-MergeWaiting) {'; New = 'foreach ($name in @()) {' }

Property 'each coordinator run gets its own log, and only the newest ones are kept' -Script 'tools\GameTest.ps1' `
    -Functions 'New-CoordinatorLog', 'Add-GameTestLogLine' -Cases 8 -Setup $temp `
    -Gen { param($r) @{ old = $r.Next(0, 30); keep = $r.Next(1, 25) } } -Check {
        param($c)
        $dir = Get-GameTestPath 'logs'
        Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue; $null = New-Item -ItemType Directory -Force $dir
        foreach ($i in 1..([Math]::Max(1, $c.old))) { if ($c.old) { [IO.File]::WriteAllText((Join-Path $dir ('coordinator_20261201_{0:D6}_1.log' -f $i)), 'x') } }
        $path = New-CoordinatorLog $c.keep ([datetime]'2026-12-19 10:00:00')
        Add-GameTestLogLine $path 'one'; Add-GameTestLogLine $path 'two'
        $left = @(Get-ChildItem $dir -Filter 'coordinator_*.log' | Sort-Object Name)
        if ($left.Count -ne [Math]::Min($c.keep, $c.old + 1)) { throw "$($left.Count) logs left of $($c.old + 1), keep $($c.keep)" }
        if ($left[-1].FullName -ne $path) { throw "the new log $path was rotated out" }
        if ((Get-Content $path) -join '|' -ne 'one|two') { throw "log reads $((Get-Content $path) -join '|')" }
    } -Breaks @{ Old = 'Select-Object -Skip $keep'; New = 'Select-Object -Skip 1000' }

Property 'a request with no coordinator starts exactly one, with the copies it last ran with' -Script 'tools\GameTest.ps1' `
    -Functions 'Start-GameTestCoordinator' -Cases 6 -Setup $temp -Gen { param($r) @{ copies = @('', 'a', 'a,b')[$r.Next(0, 3)]; running = $r.Next(0, 3) -eq 0 } } -Check {
        param($c)
        $MainRepoRoot = 'C:\repo'
        Remove-Item (Get-GameTestPath 'starting') -ErrorAction SilentlyContinue
        Set-Content (Get-GameTestPath 'last-copies.txt') $c.copies
        $script:started = @()
        function Get-GameTestCoordinator { if ($c.running) { @{ pid = 1 } } }
        function Start-Process { param($FilePath, $WorkingDirectory, $ArgumentList) $script:started += , @($ArgumentList) }
        $first = Start-GameTestCoordinator; $second = Start-GameTestCoordinator
        $want = if ($c.running) { 0 } else { 1 }
        if ($script:started.Count -ne $want) { throw "started $($script:started.Count) coordinator(s) ($first, $second), want $want" }
        if (-not $c.running) {
            $a = $script:started[0] -join ' '
            if ($a -notlike '*C:\repo\tools\Coordinate-GameTests.ps1*') { throw "started $a" }
            if ($c.copies -and $a -notlike "*-Copies $($c.copies)*") { throw "copies lost: $a" }
            if ($second -ne 'starting') { throw "second request: $second" }
        }
    } -Breaks @(
        @{ Old = "-lt 90) { return 'starting' }"; New = "-lt 0) { return 'starting' }" }
        @{ Old = "if (`$copies) { `$arguments += '-Copies', `$copies }"; New = '' })

Property 'a coordinator whose heartbeat is being replaced still counts as running' -Script 'tools\GameTest.ps1' `
    -Functions 'Get-GameTestCoordinator' -Cases 4 -Setup $temp -Gen { param($r) @{ gone = $r.Next(1, 4) } } -Check {
        param($c)
        $file = Get-GameTestPath 'coordinator.json'
        $me = Get-Process -Id $PID
        $script:reads = 0
        # The file is missing for the first reads, as during a replace, then back.
        function Test-Path { param([string] $LiteralPath) $script:reads++; if ($script:reads -le $c.gone) { return $false }; [IO.File]::Exists($LiteralPath) }
        Set-Content $file (@{ pid = $PID; processStart = $me.StartTime.ToString('o') } | ConvertTo-Json)
        if (-not (Get-GameTestCoordinator)) { throw "missing for $($c.gone) read(s): taken for no coordinator" }
        Remove-Item $file
        $script:reads = 99
        if (Get-GameTestCoordinator) { throw 'a coordinator with no heartbeat at all' }
    } -Breaks @(@{ Old = '$try -le 10 -and'; New = '$try -le 1 -and' })

# A game as the coordinator sees it: a frozen one's window ignores minimize and restore, like the real one.
if (-not ('GameTestFreeze' -as [type])) {
    Add-Type -TypeDefinition @'
public static class GameTestFreeze {
    public static bool Frozen, Minimized;
    public static int Suspend(int pid) { Frozen = true; return 0; }
    public static int Resume(int pid) { Frozen = false; return 0; }
    public static bool Minimize(int pid) { if (!Frozen) Minimized = true; return Minimized; }
    public static bool Restore(int pid) { if (!Frozen) Minimized = false; return !Minimized; }
}
'@
}
Property 'a game waiting frozen is off the screen, and back on it only when shown again' -Script 'tools\Coordinate-GameTests.ps1' `
    -Functions 'Hide-SlotGame', 'Show-SlotGame', 'Suspend-SlotGame', 'Resume-SlotGame', 'Resume-UnusedSlot' -Cases 20 -Gen { param($r) @{ used = [bool] $r.Next(0, 2); steps = @(1..8 | ForEach-Object { $r.Next(0, 4) }) } } -Check {
        param($c)
        $DryRun = $false
        function Get-GameProcesses { param($Dir) [pscustomobject]@{ Id = 1 } }
        function Log { }; function Update-Heartbeat { }
        [GameTestFreeze]::Frozen = $false; [GameTestFreeze]::Minimized = $false
        $slot = [pscustomobject]@{ name = 'a'; gameDir = 'x'; frozen = $false; frozenPids = @(); used = $c.used }
        foreach ($s in $c.steps) {
            switch ($s) {
                0 { Suspend-SlotGame $slot; if (-not [GameTestFreeze]::Minimized) { throw 'frozen on screen' } }
                1 { $was = [GameTestFreeze]::Minimized; Resume-SlotGame $slot; if ([GameTestFreeze]::Minimized -ne $was) { throw 'an idle thaw brought the window back' } }
                2 { Resume-SlotGame $slot; Show-SlotGame $slot; if ([GameTestFreeze]::Minimized) { throw 'the running game is minimized' } }
                3 { $was = $slot.frozen; Resume-UnusedSlot $slot; if ($was -and [GameTestFreeze]::Minimized -ne $c.used) { throw 'only the game no test ran in comes back' } }
            }
        }
    } -Breaks @(@{ Old = "if (`$slot.frozen) { return }`n    Hide-SlotGame `$slot"; New = 'if ($slot.frozen) { return }' }, @{ Old = '[GameTestFreeze]::Restore($p.Id)'; New = '$true' }, @{ Old = '$was -and -not $slot.used'; New = '$false' })

Property 'the hidden key helper listens under the name lib/realkeys.lua connects to' -Script 'ue4ss\DevMods\SpyroFpsProbe\KeyPipe.ps1' -Functions 'Get-PipeName' -Cases 1 -Check {
        foreach ($s in '\', '/') {
            $n = Get-PipeName ('C:', 'Games (x86)', 'Spyro-1', 'SpyroFpsProbe' -join $s)
            if ($n -cne 'spyroinput_c_games_x86_spyro_1_spyrofpsprobe') { throw $n }
            if ((Get-PipeName 'C:\a' 'spyropad') -cne 'spyropad_c_a') { throw 'the pad helper needs a name of its own' }
            $lua = Get-Content -Raw (Join-Path $PSScriptRoot '..\..\..\ue4ss\DevMods\SpyroFpsProbe\Scripts\lib\realkeys.lua')
            if ($lua -notmatch 'SERVER = realkeys\.pipeName\("(\w+)"\)' -or -not (Get-PipeName 'C:\a').StartsWith($Matches[1] + '_')) { throw 'realkeys.lua connects to another kind' }
        }
    } -Breaks @(@{ Old = '.ToLowerInvariant()'; New = '' }, @{ Old = "`$kind + '_'"; New = "'spyroinput_'" }, @{ Old = '[^A-Za-z0-9]+'; New = '[^A-Za-z0-9]' })

Property 'a game copy gets every file a take is replayed with, and none of its runs' -Script 'tools\New-GameCopy.ps1' -Functions 'Test-ProbeSeed' -Cases 1 -Check {
        foreach ($k in 'inputs.csv', 'ref.csv', 'ref_actors.csv', 'npcmoves.csv', 'hockey.csv', 'level.txt', 'events.txt', 'chests.txt', 'state.txt') {
            if (-not (Test-ProbeSeed "replay_LS204_20261223_050440_$k")) { throw "$k stays behind" }
        }
        foreach ($k in 'run30_20261224_045446.csv', 'run320_20261224_045446_actors.csv', 'compare.txt') {
            if (Test-ProbeSeed "replay_LS204_20261223_050440_$k") { throw "$k is copied" }
        }
    } -Breaks @(@{ Old = '(?!run|compare)\w+\.(csv|txt)'; New = '((inputs|ref|ref_actors)\.csv|level\.txt)' }, @{ Old = '(?!run|compare)'; New = '' })

Complete-Properties
