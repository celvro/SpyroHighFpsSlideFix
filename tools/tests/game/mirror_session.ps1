# A mirror-play session (queued by tools\Start-MirrorSession.ps1, docs/mirror-play.md): this game at 30 FPS, a copy
# at -Cap beside it, one virtual pad driving both, both recording a pad trace. -Unattended: a scripted pad plays.
param([string] $Level = 'LS102', [int] $Cap = 320, [string] $Copy = 'e', [switch] $Raw, [switch] $Unattended)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
. "$PSScriptRoot\..\..\GameTest.ps1"
. "$PSScriptRoot\..\..\TestRuns.ps1"
. "$PSScriptRoot\..\..\PadFilter.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$copyRoot = if ($env:SPYRO_COPIES_ROOT) { $env:SPYRO_COPIES_ROOT } else { 'C:\SpyroCopies' }
$a = $GameDir
$b = Join-Path $copyRoot $Copy
$stamp = Get-Date -Format yyyyMMdd_HHmmss

function Say([string] $t) { Write-Output ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $t) }
function Invoke-In([string] $dir, [string] $command, [int] $timeout = 30) {
    $old = $env:SPYRO_GAME_DIR
    $env:SPYRO_GAME_DIR = $dir
    try { $text = (@(& $probe -Command $command -Timeout $timeout -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim() }
    finally { $env:SPYRO_GAME_DIR = $old }
    return [pscustomobject]@{ Ok = ($LASTEXITCODE -eq 0); Text = $text }
}
function Get-ProbeDir([string] $dir) { Join-Path $dir 'Falcon\Binaries\Win64\ue4ss\Mods\SpyroFpsProbe' }
function Get-TracePath([string] $dir) { Join-Path (Get-ProbeDir $dir) "pad_$($takes[$dir])_ref.csv" }
function Test-GameUp([string] $dir) { @(Get-GameProcesses -Names 'Spyro-Win64-Shipping' -Dir $dir).Count -gt 0 }
# A copy of a game's newest save in the session folder. Without one the session still counts, only not its wins.
function Save-Progress([string] $dir, [string] $name) {
    try {
        $save = Get-ChildItem (Join-Path $dir 'FalconSave*.sav') | Sort-Object LastWriteTime | Select-Object -Last 1
        if ($save) { Copy-Item -LiteralPath $save.FullName (Join-Path $out $name) -Force }
    } catch { Say "  save not kept ($name): $_" }
}
# A virtual pad that is not the first (another one is plugged in) has to be pointed out to the games.
function Set-Pads {
    if (-not $padIndex) { return }
    foreach ($d in $args) { $null = Invoke-In $d "eval UEHelpers.GetGameplayStatics():SetPlayerControllerID(pc, $padIndex)" }
}
function Test-Overlay([string] $dir) {
    foreach ($p in Get-GameProcesses -Names 'Spyro-Win64-Shipping' -Dir $dir) {
        try { @($p.Modules | Where-Object ModuleName -like 'gameoverlayrenderer*').Count -gt 0 } catch { }
    }
}

Add-Type -Namespace Mirror -Name Window -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
[DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
'@
Add-Type -AssemblyName System.Windows.Forms
# The two games side by side, each half the screen wide with a 16:9 picture.
function Set-Side([string] $dir, [int] $half) {
    $area = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    $width = [int]($area.Width / 2)
    $height = [int](($width - 16) * 9 / 16) + 39
    foreach ($p in Get-GameProcesses -Names 'Spyro-Win64-Shipping' -Dir $dir) {
        $p.Refresh()
        if ($p.MainWindowHandle -ne [IntPtr]::Zero) {
            # SWP_NOZORDER | SWP_NOACTIVATE
            $null = [Mirror.Window]::SetWindowPos($p.MainWindowHandle, [IntPtr]::Zero, $area.X + $half * $width, $area.Y, $width, $height, 0x14)
        }
    }
}
# The keyboard goes to the game in front, so that is the player's. Windows lets the last input source hand focus over.
function Set-Front([string] $dir) {
    foreach ($p in Get-GameProcesses -Names 'Spyro-Win64-Shipping' -Dir $dir) {
        $p.Refresh()
        [Mirror.Window]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
        [Mirror.Window]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
        $null = [Mirror.Window]::SetForegroundWindow($p.MainWindowHandle)
    }
}

# A pad trace: frames with their input on the shared clock (utc), the framerate over ordinary frames (so hitches
# don't drag it) and the frames over 50 ms. Read line by line: a long session must finish soon after the game closes.
function Read-Trace([string] $path) {
    $utc = New-Object System.Collections.Generic.List[double]
    $keys = New-Object System.Collections.Generic.List[string]
    $steps = New-Object System.Collections.Generic.List[double]
    $col = @{}; $pressed = 0; $hitches = 0; $seg = $null; $last = 0.0
    foreach ($line in [IO.File]::ReadLines($path)) {
        $v = $line.Split(',')
        if (-not $col.Count) { for ($i = 0; $i -lt $v.Count; $i++) { $col[$v[$i]] = $i }; continue }
        if ($v.Count -lt $col.Count) { continue }   # the last line of a killed game
        $t = [double]$v[$col.t]
        if ($v[$col.seg] -eq $seg) { $steps.Add($t - $last); if ($t - $last -gt 0.05) { $hitches++ } }
        $seg = $v[$col.seg]; $last = $t
        $lx = [math]::Round([double]$v[$col.lx]); $ly = [math]::Round([double]$v[$col.ly])
        if ($lx -or $ly -or $v[$col.buttons] -ne '0') { $pressed++ }
        $at = [double]$v[$col.utc]
        if ($at -gt 0) { $utc.Add($at); $keys.Add("$lx $ly $($v[$col.buttons])") }
    }
    # os.clock ticks in whole milliseconds, so the mean of the ordinary frames, not the median
    $sum = 0.0; $n = 0
    foreach ($s in $steps) { if ($s -le 0.05) { $sum += $s; $n++ } }
    [pscustomobject]@{ Utc = $utc; Keys = $keys; Count = $utc.Count; Pressed = $pressed; Hitches = $hitches
        Fps = $(if ($sum -gt 0) { [math]::Round($n / $sum, 1) } else { 0 }) }
}
# How often the two games read the same input at the same instant, every 0.1 s of the shared clock (utc).
function Compare-Input($one, $two) {
    $n = 0; $same = 0; $j = 0; $next = 0.0
    for ($i = 0; $i -lt $one.Count -and $two.Count; $i++) {
        $at = $one.Utc[$i]
        if ($at -lt $next) { continue }
        $next = $at + 0.1
        while ($j -lt $two.Count - 1 -and $two.Utc[$j + 1] -le $at) { $j++ }
        if ([math]::Abs($two.Utc[$j] - $at) -gt 0.2) { continue }
        $n++
        if ($one.Keys[$i] -eq $two.Keys[$j]) { $same++ }
    }
    [pscustomobject]@{ Samples = $n; Same = $same }
}

# The scripted pad: seconds, stick x, stick y, buttons, each held until the next row.
function Write-ScriptedPad([string] $path) {
    $steps = @(
        @(0.0, 0, 0, 0), @(2.0, 0, 1, 0), @(3.5, 0, 1, 4096), @(3.8, 0, 1, 0), @(5.0, 1, 0, 0), @(6.2, 0, 1, 16384),
        @(8.0, 0, -1, 0), @(10.5, -1, 0, 4096), @(10.8, -1, 0, 0), @(11.0, -1, 0, 4096), @(12.5, 0, 0, 0), @(14.0, 0, 0, 0))
    $lines = @('t,lx,ly,rx,ry,lt,rt,buttons') + @($steps | ForEach-Object { '{0},{1},{2},0,0,0,0,{3}' -f $_[0], $_[1], $_[2], $_[3] })
    Set-Content -LiteralPath $path -Value $lines -Encoding ascii
}

$saved = $env:SPYRO_GAME_DIR
$startedB = $false
$takes = @{}
$recording = @{}
$info = [ordered]@{ level = $Level; capA = 30; capB = $Cap; copy = $Copy; unattended = [bool]$Unattended; raw = [bool]$Raw; started = (Get-Date -Format o) }
$out = $null
try {
    $slots = @((Get-GameTestCoordinator).slots | ForEach-Object { $_.name })
    if ($slots -contains $Copy) { throw "copy $Copy is a coordinator slot; pick another (-Copy)" }
    if (-not (Test-Path (Join-Path $b 'gamecopy.json'))) { throw "no game copy $b (tools\New-GameCopy.ps1 -Name $Copy)" }
    $padBuild = Join-Path $RepoRoot 'build\PadPipe'
    if (-not (Test-Path (Join-Path $padBuild 'PadPipe.exe'))) {
        New-Item -ItemType Directory -Force (Split-Path $padBuild) | Out-Null
        Copy-Item (Join-Path $MainRepoRoot 'build\PadPipe') $padBuild -Recurse -Force
    }
    Say "Setting up the $Cap FPS copy. Wait for GO before you play."
    & (Join-Path $RepoRoot 'tools\New-GameCopy.ps1') -Name $Copy -Refresh 2>&1 |
        Where-Object { "$_" -notmatch 'up to date|Deployed Lua' } | ForEach-Object { Say "  $_" }
    # The copy gets your progress, so both games show the same gems and open the same doors.
    $copyInfo = Get-Content (Join-Path $b 'gamecopy.json') -Raw | ConvertFrom-Json
    $copySaves = Join-Path $copyInfo.savedDir 'SaveGames'
    if (Test-Path (Join-Path $SaveGamesDir '*.sav')) {
        New-Item -ItemType Directory -Force $copySaves | Out-Null
        Copy-Item (Join-Path $SaveGamesDir '*.sav') $copySaves -Force
    }
    $env:SPYRO_GAME_DIR = $b
    $startedB = $true
    & (Join-Path $RepoRoot 'tools\Restart-Game.ps1') -Wait 0 2>&1 | ForEach-Object { Say "  [$Copy] $_" }
    $env:SPYRO_GAME_DIR = $saved

    $deadline = (Get-Date).AddSeconds(180); $inLevel = $false
    while (-not $inLevel -and (Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 3
        $s = Invoke-In $b 'state' 5
        if ($s.Ok -and $s.Text -match 'travelling=false swapping=false' -and $s.Text -match 'level=(LS\d+) ') {
            if ($Matches[1] -ne $Level) { Say "copy in $($Matches[1]), travelling to $Level"; $null = Invoke-In $b "travel $Level" 120 }
            $inLevel = $true
        }
    }
    if (-not $inLevel) { throw "copy $Copy never reached a level" }
    $r = Invoke-In $b "settle level=$Level" 200
    if (-not $r.Ok) { throw "the copy did not settle in ${Level}: $($r.Text)" }

    foreach ($g in @(@{ dir = $a; cap = 30 }, @{ dir = $b; cap = $Cap })) {
        foreach ($c in 'mode replay actors=off', "cap $($g.cap)", 'console r.VSync 0') {
            $r = Invoke-In $g.dir $c
            if (-not $r.Ok) { throw "'$c' failed: $($r.Text)" }
        }
    }

    # The same start: the copy's Spyro and camera are put where yours are.
    $r = Invoke-In $a "eval local l,y,c = pawn:K2_GetActorLocation(), pawn:K2_GetActorRotation(), pc:GetControlRotation() return string.format('at %.3f %.3f %.3f %.3f %.3f %.3f', l.X, l.Y, l.Z, y.Yaw, c.Pitch, c.Yaw)"
    if ($r.Text -notmatch 'at (\S+) (\S+) (\S+) (\S+) (\S+) ([-\d.]+)') { throw "could not read your position: $($r.Text)" }
    $at = $Matches.Clone()
    # Each game loads a level at its own world offset (a travel and a resume differ), so the spot is carried over
    # relative to the level: state's pos minus rel is that game's offset.
    $offset = @{}
    foreach ($g in $a, $b) {
        $s = Invoke-In $g 'state'
        if ($s.Text -notmatch 'level=(LS\d+) .*pos=([-\d.]+),([-\d.]+),[-\d.]+ rel=([-\d.]+),([-\d.]+),') { throw "could not read the level offset: $($s.Text)" }
        if ($Matches[1] -ne $Level) { throw "a game is in $($Matches[1]), not ${Level}: $($s.Text)" }
        $offset[$g] = @(([double]$Matches[2] - [double]$Matches[4]), ([double]$Matches[3] - [double]$Matches[5]))
    }
    $at[1] = '{0:F3}' -f ([double]$at[1] - $offset[$a][0] + $offset[$b][0])
    $at[2] = '{0:F3}' -f ([double]$at[2] - $offset[$a][1] + $offset[$b][1])
    $r = Invoke-In $b ("eval pawn.CharacterMovement:StopMovementImmediately() pawn:K2_TeleportTo({{X={0},Y={1},Z={2}}}, {{Pitch=0,Yaw={3},Roll=0}}) pc:SetControlRotation({{Pitch={4},Yaw={5},Roll=0}}) pawn.FollowCamera:SetCameraPitchYaw({4},{5})" -f $at[1], $at[2], $at[3], $at[4], $at[5], $at[6])
    if (-not $r.Ok) { throw "could not place the copy's Spyro: $($r.Text)" }
    Start-Sleep -Milliseconds 1500
    $s = Invoke-In $b 'state'
    if ($s.Text -notmatch "level=$Level .*pos=[-\d.]+,[-\d.]+,([-\d.]+) " -or [math]::Abs([double]$Matches[1] - [double]$at[3]) -gt 150) {
        throw "the copy's Spyro is not standing where yours is (yours at z $($at[3])): $($s.Text)"
    }

    Set-Side $a 0
    Set-Side $b 1
    if (-not $Unattended) {
        Start-PadFilter -RawUntilRecording -Raw:$Raw
        Set-Pads $a $b
    }
    foreach ($d in $a, $b) {
        $r = Invoke-In $d 'pad-record start near=1'
        if ($r.Text -notmatch 'recording (\S+)') { throw "no recording in ${d}: $($r.Text)" }
        $takes[$d] = $Matches[1]
        $recording[$d] = $true
    }
    # The session folder exists from GO, with the live traces in session.json, for whoever watches along.
    $out = New-ResultFolder 'mirror' $stamp
    # What both games start from; their saves at the end show what each won (tools\SaveEggs.ps1).
    Save-Progress $SaveGamesDir 'start.sav'
    $info.takeA = $takes[$a]; $info.takeB = $takes[$b]
    $info.traceA = Get-TracePath $a
    $info.traceB = Get-TracePath $b
    [IO.File]::WriteAllText((Join-Path $out 'session.json'), ($info | ConvertTo-Json))
    # The state sync's probe command (dir= last: it may hold spaces); a checkout without it goes on unsynced.
    foreach ($g in @(@{ dir = $a; role = 'source' }, @{ dir = $b; role = 'target' })) {
        $r = Invoke-In $g.dir "mirror role=$($g.role) dir=$out" 10
        if (-not $r.Ok) { Say "no state sync ($($g.role)): $($r.Text)"; break }
    }
    $info.overlayA = [bool](Test-Overlay $a)
    $info.overlayB = [bool](Test-Overlay $b)
    Start-Sleep -Seconds 1
    Set-Front $a

    $traceB = Get-TracePath $b
    if ($Unattended) {
        $pad = Join-Path ([IO.Path]::GetTempPath()) "mirrorpad_$PID.csv"
        Write-ScriptedPad $pad
        Say 'GO (scripted pad)'
        Start-PadFilter -Raw -Source $pad
        Set-Pads $a $b
        Set-Front $a
        if (-not $padFilter.WaitForExit(60000)) { throw 'the scripted pad did not finish' }
        Start-Sleep -Seconds 1
    } else {
        Say "GO: play in the left window. Close either game to end."
    }

    # Until a game is closed. The copy's framerate comes from its trace, so nothing is asked of either game.
    $reader = $null; $at = $null
    while (-not $Unattended -and (Test-GameUp $a) -and (Test-GameUp $b)) {
        Start-Sleep -Seconds 2
        if (-not $reader -and (Test-Path $traceB)) {
            $reader = New-Object IO.StreamReader([IO.File]::Open($traceB, 'Open', 'Read', 'ReadWrite'))
            while ($null -ne $reader.ReadLine()) { }
            $at = Get-Date
        }
        if ($reader -and ((Get-Date) - $at).TotalSeconds -ge 30) {
            $new = 0
            while ($null -ne $reader.ReadLine()) { $new++ }
            Say ("copy: {0:N0} FPS (cap {1})" -f ($new / ((Get-Date) - $at).TotalSeconds), $Cap)
            $at = Get-Date
        }
    }
    if ($reader) { $reader.Close() }
    # Unattended ends the way a player closing the copy does.
    if ($Unattended) {
        $r = Invoke-In $b 'pad-record stop' 15
        if ($r.Ok) { $recording[$b] = $false }
        foreach ($p in Get-GameProcesses -Dir $b) { $null = $p.CloseMainWindow() }
    }
    foreach ($d in $a, $b) {
        if ($recording[$d] -and (Test-GameUp $d)) {
            $r = Invoke-In $d 'pad-record stop' 15
            Say "stopped: $($r.Text)"
            if ($r.Ok) { $recording[$d] = $false }
        }
    }

    foreach ($g in @(@{ dir = $a; name = 'A_cap30.csv' }, @{ dir = $b; name = "B_cap$Cap.csv" })) {
        $src = Get-TracePath $g.dir
        if (-not (Test-Path $src)) { throw "no trace $src" }
        Copy-Item $src (Join-Path $out $g.name)
        $inputs = Join-Path (Get-ProbeDir $g.dir) "pad_$($takes[$g.dir]).csv"
        Copy-Item $inputs (Join-Path $out ($g.name -replace '\.csv$', '_inputs.csv'))
        $near = $src -replace '_ref\.csv$', '_near.csv'
        if (Test-Path $near) { Copy-Item $near (Join-Path $out ($g.name -replace '\.csv$', '_near.csv')) }
    }
    $info.traceA = Join-Path $out 'A_cap30.csv'; $info.traceB = Join-Path $out "B_cap$Cap.csv"
    [IO.File]::WriteAllText((Join-Path $out 'session.json'), ($info | ConvertTo-Json))
    $info.char = @(Select-String -Path (Join-Path $out 'A_cap30_inputs.csv') -Pattern '^# seg,\d+,[^,]+,([^,]+),' | ForEach-Object { $_.Matches[0].Groups[1].Value } | Select-Object -Unique) -join ' '
    $ta = Read-Trace $info.traceA; $tb = Read-Trace $info.traceB
    $agree = Compare-Input $ta $tb
    $info.fpsA = $ta.Fps; $info.fpsB = $tb.Fps
    $info.hitchesA = $ta.Hitches; $info.hitchesB = $tb.Hitches
    $info.framesA = $ta.Count; $info.framesB = $tb.Count
    $info.inputFramesA = $ta.Pressed; $info.inputFramesB = $tb.Pressed
    $info.inputSame = $agree.Same; $info.inputSamples = $agree.Samples
    [IO.File]::WriteAllText((Join-Path $out 'session.json'), ($info | ConvertTo-Json))

    Say ("RESULT: copy reached {0} FPS (cap {1}, {2} hitches over 50 ms); your game {3} FPS ({4} hitches)" -f $tb.Fps, $Cap, $tb.Hitches, $ta.Fps, $ta.Hitches)
    if ($tb.Fps -lt [math]::Min($Cap, 320) - 5) {
        Say '  Below cap: two games share the CPU, and a level has its own ceiling (LS102 about 280): docs/findings/frame-rate-ceiling.md.'
    }
    Say ("PAD: input in {0} of your frames and {1} of the copy's; the same input at the same instant in {2} of {3} samples" -f $ta.Pressed, $tb.Pressed, $agree.Same, $agree.Samples)
    Say "Saved to $out"
    if ($ta.Pressed -eq 0 -or $tb.Pressed -eq 0) { Say 'FAIL: a game never saw the pad'; $code = 1 }
    elseif ($agree.Samples -lt 20 -or $agree.Same / $agree.Samples -lt 0.9) { Say 'FAIL: the two games read different input'; $code = 1 }
    else { $code = 0 }
    # A player who closed only the copy still has the game, and its pad: the session ends when they close it too.
    if (-not $Unattended) {
        foreach ($p in Get-GameProcesses -Dir $b) { $null = $p.CloseMainWindow() }
        $null = Invoke-In $a 'mode full' 10
        if (Test-GameUp $a) { Say 'The mirror is over. Close your game when you are done.' }
        while (Test-GameUp $a) { Start-Sleep -Seconds 2 }
    }
} finally {
    Stop-PadFilter
    $env:SPYRO_GAME_DIR = $saved
    if (Test-GameUp $a) {
        if ($recording[$a]) { $null = Invoke-In $a 'pad-record stop' 15 }
        $null = Invoke-In $a 'mode full' 10
    }
    if ($startedB) {
        foreach ($p in Get-GameProcesses -Dir $b) { $null = $p.CloseMainWindow() }
        foreach ($p in Get-GameProcesses -Dir $b) { if (-not $p.WaitForExit(20000)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
    }
    # Both games are closed, so their last saves are written.
    if ($out) {
        Save-Progress $SaveGamesDir 'A_end.sav'
        Save-Progress $copySaves 'B_end.sav'
        if (-not $Unattended) {
            # On its own, so the test slot is free at once.
            Start-Process powershell.exe -WindowStyle Hidden -RedirectStandardOutput (Join-Path $out 'coverage.log') -RedirectStandardError (Join-Path $out 'coverage.err.log') `
                -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$(Join-Path $RepoRoot 'tools\Get-CoverageBoard.ps1')`"", '-Store'
        }
    }
}
exit $code
