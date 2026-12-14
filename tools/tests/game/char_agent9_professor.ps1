# Game-test script (queue: tools\Request-GameTest.ps1 -Script tools\tests\game\char_agent9_professor.ps1 -Level LS333 -Exclusive):
# the user's report "agent 9 kept his running animation while talking to the professor" (2026-12-13).
#
# Agent 9 is put 300 units from the Professor (BP_LS333_TheProfessor_C), facing him, and walked at him with a
# real W held. The conversation starts by itself about 100 units from him (2026-12-14: he stops, turns to him, and
# the box opens ~1 s later; the talk button is not needed, and F/LeftControl, Triangle, toggle free look instead,
# in which W only pitches the camera). Two ways to meet him, at each cap:
#   release  W let go as soon as the box is seen (within an eval round trip, ~0.1-0.4 s)
#   hold     W kept down 3 s into the conversation, as a player still pushing forward would
# then Enter (UI_Confirm) every 1.2 s until the box has gone, and 2 s more. Every frame (paused ones too) goes to
# a9_prof_<way>_cap<cap>.csv through tools\tests\game\char_agent9.lua with A9.watchTalk on: CMC velocity, the
# anim instance's BaseState/BaseSubState and BaseInput, whether the box is up, and the gap between his foot bones
# (the pose: it swings while a run cycle plays). The summary prints, per run, what those held while talking.
# -Video records an OBS clip of each run (the coordinator closes the copies' games for a request naming "video").
param([string] $Caps = '30,320', [string] $Ways = 'release,hold', [string] $Level = 'LS333', [double] $Distance = 300, [switch] $Video)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
. (Join-Path $repo 'tools\Config.ps1')
$probe = Join-Path $repo 'tools\Invoke-Probe.ps1'
$luaFile = Join-Path $PSScriptRoot 'char_agent9.lua'
$inv = [Globalization.CultureInfo]::InvariantCulture

function Invoke-Eval([string] $lua, [int] $Timeout = 20) {
    $out = & $probe "eval $lua" -Timeout $Timeout 2>&1 | Out-String
    return ($out.Trim() -replace '^(ok|done):\s*', '')
}

Add-Type -TypeDefinition @'
using System; using System.Text; using System.Runtime.InteropServices;
public static class A9ProfKeys {
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] public static extern uint MapVirtualKey(uint code, uint mapType);
    public static IntPtr UnrealWindow(uint want) {
        IntPtr found = IntPtr.Zero;
        EnumWindows((h, l) => {
            uint pid; GetWindowThreadProcessId(h, out pid);
            if (pid != want) return true;
            var c = new StringBuilder(64); GetClassName(h, c, 64);
            if (c.ToString() != "UnrealWindow") return true;
            found = h; return false;
        }, IntPtr.Zero);
        return found;
    }
    public static bool Key(IntPtr w, uint vk, bool down) {
        long scan = MapVirtualKey(vk, 0) & 0xFF;
        long lParam = 1 | (scan << 16) | (down ? 0 : (3L << 30));
        return PostMessage(w, down ? 0x100u : 0x101u, (IntPtr)vk, (IntPtr)lParam);
    }
}
'@
$game = Get-Process Spyro-Win64-Shipping -ErrorAction SilentlyContinue |
    Where-Object { try { $_.Path -ieq $GameExe } catch { $false } } | Select-Object -First 1
if (-not $game) { Write-Host "no game process at $GameExe"; exit 1 }
$window = [A9ProfKeys]::UnrealWindow([uint32]$game.Id)
if ($window -eq [IntPtr]::Zero) { Write-Host 'no UnrealWindow'; exit 1 }
$W = 0x57; $ENTER = 0x0D; $SPACE = 0x20
function Tap([uint32] $vk) { [void][A9ProfKeys]::Key($window, $vk, $true); Start-Sleep -Milliseconds 70; [void][A9ProfKeys]::Key($window, $vk, $false) }

$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$outDir = Join-Path $repo "build\char_agent9\prof_$stamp"
New-Item -ItemType Directory -Force $outDir | Out-Null

Write-Host (& $probe "settle level=$Level quiet=2 timeout=120" -Timeout 150 2>&1 | Out-String).Trim()
Write-Host (Invoke-Eval "return dofile([[$luaFile]])")
$deadline = (Get-Date).AddSeconds(60)
while ($true) {
    $info = Invoke-Eval 'return A9.info()'
    if ($info -match 'Agent9') { break }
    if ((Get-Date) -gt $deadline) { Write-Host "Agent 9 never took over: $info"; exit 1 }
    Write-Host "waiting for Agent 9: $info"
    Tap $SPACE
    Start-Sleep -Seconds 2
    & $probe "settle level=$Level quiet=2 timeout=30" -Timeout 40 2>&1 | Out-Null
}
Write-Host "start: $info"
# For the fire-rate fix: the gun's SP3_ProjLauncherComponent and every property its class (and supers) reflect.
Write-Host (Invoke-Eval ('local w = pawn.Weapon; if not (w and w:IsValid()) then return "no Weapon" end; local g = w.ChildActor; if not (g and g:IsValid()) then return "no ChildActor" end; ' +
    'local l = g.ProjLauncher; if not (l and l:IsValid()) then return "no ProjLauncher on " .. g:GetFullName() end; local out = { l:GetFullName() }; ' +
    'local c = l:GetClass(); while c and c:IsValid() do local cn = c:GetFName():ToString(); c:ForEachProperty(function(p) local n = p:GetFName():ToString(); local ok, v = pcall(function() return l[n] end); ' +
    'if ok and type(v) == "userdata" then local okx, x = pcall(function() return string.format("(%s,%s,%s)", tostring(v.X), tostring(v.Y), tostring(v.Z)) end); v = okx and x or tostring(v) end; ' +
    'out[#out+1] = cn .. "." .. n .. "=" .. tostring(ok and v or "?") end); if cn == "ActorComponent" then break end; c = c:GetSuperStruct() end; return table.concat(out, " ; ")') -Timeout 30)

# The spot: Agent 9 walks along the camera's forward, and setting his yaw or the control rotation does not turn the
# camera (2026-12-14: placed facing the Professor, he walked off along the camera's 180 deg into the water and
# drowned, and after that drown W moved him in none of the later runs). So A9.profSpot puts him $Distance behind the
# Professor on the camera's own line when that line is dry ground; when it is wet, free look (F, a toggle; A turns
# yaw down at ~183 deg/s, D up; measured 2026-12-14: A for 0.6 s took the camera from 180 to 69) turns the camera onto the nearest dry ray first.
$A = 0x41; $D = 0x44; $F = 0x46
function Go-Spot {
    for ($try = 0; $try -lt 4; $try++) {
        $r = Invoke-Eval "return A9.profSpot($Distance)" -Timeout 30
        if ($r -match '^at spot') { return $r }
        # the level's collision may still be streaming in (2026-12-14: no ground under him on a copy): wait and retry
        if ($r -match '^no ground') { Write-Host "  $r"; Start-Sleep -Seconds 3; continue }
        if ($r -notmatch '^turn (-?[\d.]+)') { return $r }
        $deg = [double]$Matches[1]
        Write-Host "  $r"
        Tap $F; Start-Sleep -Milliseconds 400
        $vk = if ($deg -lt 0) { $A } else { $D }
        [void][A9ProfKeys]::Key($window, $vk, $true); Start-Sleep -Milliseconds ([int]([math]::Abs($deg) / 183 * 1000)); [void][A9ProfKeys]::Key($window, $vk, $false)
        Start-Sleep -Milliseconds 400
        Tap $F; Start-Sleep -Milliseconds 800
    }
    return 'could not line the camera up with a dry ray'
}
$spotMsg = Go-Spot
Write-Host $spotMsg
if ($spotMsg -notmatch '^at spot') { Write-Host 'no usable spot; stopping'; exit 1 }
Write-Host (Invoke-Eval 'A9.watchTalk = true; return "watching the text box"')
Write-Host (Invoke-Eval 'return A9.findFeet()' -Timeout 30)

function Wait-Talk([bool] $want, [double] $timeout) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $timeout) {
        $talk = Invoke-Eval 'return A9.talking()'
        if (($talk -eq 'true') -eq $want) { return $sw.Elapsed.TotalSeconds }
        Start-Sleep -Milliseconds 50
    }
    return -1
}

$exit = 0
foreach ($cap in ($Caps -split ',')) {
    foreach ($way in ($Ways -split ',')) {
        $who = Invoke-Eval 'return A9.info()'
        if ($who -notmatch 'Agent9') { Write-Host "Agent 9 is no longer playing ($who); stopping"; $exit = 1; break }
        # anything left open from the last run
        for ($i = 0; $i -lt 6 -and (Invoke-Eval 'return A9.talking()') -eq 'true'; $i++) { Tap $ENTER; Start-Sleep -Milliseconds 800 }
        & $probe "cap $cap" -Timeout 20 | Out-Null
        # mode off: the lightest (the level ranking in frame-rate-ceiling.md used it); the recorder in char_agent9.lua runs on
        # its own game-thread loop, so it still records (2026-12-14: in mode replay actors=off the 320 run reached 268)
        Write-Host (& $probe "mode off" -Timeout 20 2>&1 | Out-String).Trim()
        Write-Host "  $(Go-Spot)"
        Start-Sleep -Seconds 2
        $placed = Go-Spot
        Write-Host "  $placed"
        if ($placed -notmatch '^at spot') { Write-Host '  no spot; stopping'; $exit = 1; break }
        # free look (a toggle) left on would make W pitch the camera instead of walking (2026-12-14)
        for ($i = 0; $i -lt 3 -and (Invoke-Eval 'return A9.baseState()') -eq 'FreeLook'; $i++) { Tap $F; Start-Sleep -Milliseconds 600 }
        Start-Sleep -Seconds 1
        $label = "prof_${way}_cap$cap"
        if ($Video) { & (Join-Path $repo 'tools\Record-Clip.ps1') -Start -Out "a9_$label.mp4" -Label "Agent 9 meets the Professor, $way, cap $cap" | Out-Host }
        Write-Host "== $label -> $(Invoke-Eval "return A9.start('$label')")"
        Start-Sleep -Milliseconds 500
        [void][A9ProfKeys]::Key($window, $W, $true)
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $open = Wait-Talk $true 8
        if ($open -lt 0) {
            [void][A9ProfKeys]::Key($window, $W, $false)
            Write-Host "  no text box within 8 s of W ($(Invoke-Eval 'return A9.profDist()') units from him, state $(Invoke-Eval 'return A9.baseState()')); visible widgets: $(Invoke-Eval 'return A9.widgets()' -Timeout 30)"
        } else {
            Write-Host ('  text box up {0:F2} s after W' -f $sw.Elapsed.TotalSeconds)
            if ($way -eq 'hold') { Start-Sleep -Seconds 3 }
            [void][A9ProfKeys]::Key($window, $W, $false)
            Write-Host ('  W up at {0:F2} s' -f $sw.Elapsed.TotalSeconds)
            Start-Sleep -Seconds 1.5
            for ($i = 0; $i -lt 25; $i++) {
                if ((Invoke-Eval 'return A9.talking()') -ne 'true') { break }
                Tap $ENTER
                Start-Sleep -Milliseconds 1200
            }
            Write-Host ('  box gone at {0:F2} s after {1} Enter' -f $sw.Elapsed.TotalSeconds, $i)
        }
        Start-Sleep -Seconds 2
        $csv = Invoke-Eval 'return A9.stop()'
        if ($Video) { & (Join-Path $repo 'tools\Record-Clip.ps1') -Stop | Out-Host }
        & $probe "mode full" -Timeout 20 | Out-Null
        if (Test-Path -LiteralPath $csv) { Copy-Item -LiteralPath $csv (Join-Path $outDir "a9_$label.csv") } else { Write-Host "missing $csv"; $exit = 1 }
        # after a drown W moved him in no later run (2026-12-14): stop rather than record nothing
        if ((Test-Path -LiteralPath $csv) -and (Select-String -LiteralPath $csv -Pattern ',Death,' -SimpleMatch -Quiet)) { Write-Host '  Agent 9 died in this run; stopping'; $exit = 1; break }
    }
    if ($exit) { break }
}
Invoke-Eval 'A9.watchTalk = false; return "off"' | Out-Null
& $probe 'cap 30' -Timeout 20 | Out-Null

# Summary per run: the frames before, during and after the text box.
foreach ($f in Get-ChildItem $outDir -Filter 'a9_prof_*.csv' | Sort-Object Name) {
    $rows = foreach ($line in [IO.File]::ReadLines($f.FullName)) {
        if ($line.StartsWith('#') -or $line.StartsWith('t,')) { continue }
        $c = $line.Split(',')
        [pscustomobject]@{ t = [double]::Parse($c[0], $inv); dt = [double]::Parse($c[1], $inv)
            hs = [math]::Sqrt([math]::Pow([double]::Parse($c[5], $inv), 2) + [math]::Pow([double]::Parse($c[6], $inv), 2))
            mode = [int]$c[8]; bstate = $c[19]; bsub = $c[20]; bx = [double]::Parse($c[21], $inv); by = [double]::Parse($c[22], $inv); talk = [int]$c[23]
            feet = if ($c.Count -gt 24) { [double]::Parse($c[24], $inv) } else { -1 } }
    }
    $rows = @($rows); if (-not $rows.Count) { continue }
    $t0 = $rows[0].t
    $moving = @($rows | Where-Object { $_.dt -gt 0 })
    $fps = if ($moving.Count -gt 1) { ($moving.Count - 1) / ($moving[-1].t - $moving[0].t) } else { 0 }
    Write-Host ("== {0}: {1} rows, {2:F1} FPS (unpaused)" -f $f.BaseName, $rows.Count, $fps)
    $talkRows = @($rows | Where-Object { $_.talk -eq 1 })
    if ($talkRows.Count) {
        $pausedTalk = @($talkRows | Where-Object { $_.dt -eq 0 }).Count
        Write-Host ("  talking: {0:F2}..{1:F2} s, {2} rows ({3} paused); max speed {4:F1}; BaseInput max |x| {5:F3} |y| {6:F3}; states {7}" -f
            ($talkRows[0].t - $t0), ($talkRows[-1].t - $t0), $talkRows.Count, $pausedTalk, ($talkRows | Measure-Object hs -Maximum).Maximum,
            ($talkRows | ForEach-Object { [math]::Abs($_.bx) } | Measure-Object -Maximum).Maximum,
            ($talkRows | ForEach-Object { [math]::Abs($_.by) } | Measure-Object -Maximum).Maximum,
            (($talkRows | ForEach-Object { "$($_.bstate)/$($_.bsub)" } | Select-Object -Unique) -join ' '))
        # the pose: how far the foot-bone gap swings (max - min) while talking against the 0.5 s of running before
        # it; a run cycle playing on while he stands would keep the running swing
        $tt = $talkRows[0].t
        # every frame before the box where he moves faster than 200 (the box can open within 1.3 s of W, 2026-12-14)
        $runRows = @($rows | Where-Object { $_.t -lt $tt -and $_.hs -gt 200 -and $_.feet -ge 0 })
        $talkFeet = @($talkRows | Where-Object { $_.t -ge $tt + 0.5 -and $_.feet -ge 0 })
        $swing = { param($r) if ($r.Count) { $m = $r | Measure-Object feet -Minimum -Maximum; '{0:F1} ({1:F1}..{2:F1})' -f ($m.Maximum - $m.Minimum), $m.Minimum, $m.Maximum } else { 'n/a' } }
        Write-Host ("  foot gap swing: running (speed over 200, before the box) {0}; talking from 0.5 s in {1}" -f (& $swing $runRows), (& $swing $talkFeet))
        $last = $talkRows[-1]
        Write-Host ("  last talking row: speed {0:F1} BaseInput {1:F3},{2:F3} state {3}/{4}" -f $last.hs, $last.bx, $last.by, $last.bstate, $last.bsub)
    } else { Write-Host '  never saw the text box' }
    # a timeline every 0.25 s
    $next = 0.0
    foreach ($r in $rows) {
        if ($r.t - $t0 -ge $next) {
            Write-Host ("  {0,6:F2} talk {1} mode {2} speed {3,6:F1} input {4,7:F3},{5,7:F3} {6}/{7} feet {8:F1}" -f ($r.t - $t0), $r.talk, $r.mode, $r.hs, $r.bx, $r.by, $r.bstate, $r.bsub, $r.feet)
            $next += 0.25
        }
    }
}
Write-Host "out: $outDir"
exit $exit
