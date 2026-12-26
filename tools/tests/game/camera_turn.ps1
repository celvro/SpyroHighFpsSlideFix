<#
.SYNOPSIS
    How far the camera and Spyro turn for one push of the stick while walking, at 30 FPS and at each cap of -Caps.
    Queue it -Exclusive:
      .\tools\Request-GameTest.ps1 -Script tools\tests\game\camera_turn.ps1 -Arguments '-Caps','320' -Exclusive
    An exclusive test is stopped after 420 s: about 45 pushes.
    Two spare copies read one virtual pad: the first stays at 30, the second runs every cap in turn (30 is the noise
    floor). Each push starts on the same spot with the camera at rest and is read once everything rests again.
    The hold 'level' tilts both cameras up while Spyro stands and reads how fast each levels out.
#>
param([string] $Level = 'LS201', [string] $Caps = '30,120,320', [string] $Slow = 'g', [string] $Fast = 'h', [int] $Rounds = 4,
    [string] $Spot = '-1025 -2475 -6', [string] $Holds = '0.3,1.0,level',
    [string] $Off = '') # fix switches the fast copy runs without, by comma; 'all' for every one
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
. "$PSScriptRoot\..\..\GameTest.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$copyRoot = if ($env:SPYRO_COPIES_ROOT) { $env:SPYRO_COPIES_ROOT } else { 'C:\SpyroCopies' }
$a = Join-Path $copyRoot $Slow
$b = Join-Path $copyRoot $Fast
. "$PSScriptRoot\TwoCopies.ps1"

$inv = [Globalization.CultureInfo]::InvariantCulture
function Read-Turn([string] $dir) {
    $s = (Invoke-In $dir 'state' 10).Text
    if ($s -notmatch 'fps=(\d+) .* rel=([-\d.]+),([-\d.]+),([-\d.]+) yaw=([-\d.]+) speed=([\d.]+) .*mode=(\w+) camYaw=([-\d.]+)') { throw "no state: $s" }
    $m = $Matches
    @{ Fps = [int]$m[1]; X = [double]::Parse($m[2], $inv); Y = [double]::Parse($m[3], $inv); Z = [double]::Parse($m[4], $inv); Yaw = [double]::Parse($m[5], $inv)
        Speed = [double]::Parse($m[6], $inv); Mode = $m[7]; Cam = [double]::Parse($m[8], $inv) }
}
# The camera's tilt above its level, and the game's own clock.
function Read-Tilt([string] $dir) {
    $s = (Invoke-In $dir "eval string.format('%.4f;%.4f', os.clock(), pc:GetControlRotation().Pitch)" 10).Text
    if ($s -notmatch '([\d.]+);(-?[\d.]+)') { throw "no tilt: $s" }
    @{ T = [double]::Parse($Matches[1], $inv); Pitch = Get-Delta ([double]::Parse($Matches[2], $inv)) 0 }
}
function Get-Delta([double] $to, [double] $from) { $d = ($to - $from) % 360; if ($d -gt 180) { $d -= 360 } elseif ($d -lt -180) { $d += 360 }; $d }

$saved = $env:SPYRO_GAME_DIR
$started = @()
$bad = 0
try {
    $null = & $probe 'wait 700 the camera turn test runs in two other game copies' -Quiet 2>&1
    $switches = if ($Off -eq 'all') {
        @(Select-String (Join-Path $RepoRoot 'ue4ss\Mods\HighFpsSlidingAndJumpFix\Scripts\config.lua') -Pattern '^\s*(FIX_\w+)\s*=\s*true' | ForEach-Object { $_.Matches[0].Groups[1].Value })
    } else { @($Off -split ',' | Where-Object { $_ }) }
    Start-Copy $a $Slow; $started += $a
    Start-Copy $b $Fast $switches; $started += $b
    Wait-InLevel $a $Slow
    Wait-InLevel $b $Fast
    foreach ($d in $a, $b) { $null = Invoke-In $d 'mode replay actors=off' }
    $null = Invoke-In $a 'cap 30'
    Start-VirtualPad $a
    foreach ($cap in $Caps -split ',') {
        $null = Invoke-In $b "cap $cap"
        Start-Sleep -Seconds 2
        foreach ($hold in $Holds -split ',') {
            if ($hold -eq 'level') {
                $rates = @{ $a = @(); $b = @() }
                foreach ($n in 1..3) {
                    foreach ($d in $a, $b) {
                        $null = Invoke-In $d "teleport $Spot yaw=0 rel"
                        $null = Invoke-In $d 'eval (function() pc:SetControlRotation({Pitch=12,Yaw=0,Roll=0}) pawn.FollowCamera:SetCameraPitchYaw(12, 0) return 1 end)()'
                    }
                    $tilts = @{ $a = @(); $b = @() }
                    foreach ($i in 1..30) { foreach ($d in $a, $b) { $tilts[$d] += Read-Tilt $d }; Start-Sleep -Milliseconds 250 }
                    foreach ($d in $a, $b) {
                        $steepest = 0.0
                        for ($i = 3; $i -lt $tilts[$d].Count; $i++) { $steepest = [Math]::Max($steepest, ($tilts[$d][$i - 3].Pitch - $tilts[$d][$i].Pitch) / ($tilts[$d][$i].T - $tilts[$d][$i - 3].T)) }
                        $rates[$d] += $steepest
                    }
                    Say ("cap $cap level: fastest {0:F2} deg/s at 30, {1:F2} fast; tilt at the end {2:F2}, {3:F2} after {4:F1} s" -f $rates[$a][-1], $rates[$b][-1], $tilts[$a][-1].Pitch, $tilts[$b][-1].Pitch, ($tilts[$b][-1].T - $tilts[$b][0].T))
                }
                $r30, $rFast = ($rates[$a] | Measure-Object -Average).Average, ($rates[$b] | Measure-Object -Average).Average
                Say ("RESULT cap $cap level: {0:F2} deg/s at 30 and {1:F2} fast ({2:P0})" -f $r30, $rFast, ($rFast / [Math]::Max($r30, 0.01)))
                if ($r30 -lt 1) { $bad++; Say 'the camera at 30 did not level out: nothing measured' }
                continue
            }
            $diffs = @(); $slowSum = 0.0; $fastSum = 0.0; $fps = @(); $sank = @(0.0, 0.0)
            for ($n = 0; $n -lt $Rounds * 4; $n++) {
                $chain = $hold -eq 'chain'
                $length = if ($chain) { 0.0 } else { [double]::Parse($hold, $inv) + 0.011 * $n }
                $stick = ('lx=1 ly=0', 'lx=-1 ly=0', 'lx=0.7071 ly=0.7071', 'lx=-0.7071 ly=0.7071')[$n % 4]
                foreach ($d in $a, $b) {
                    $null = Invoke-In $d "teleport $Spot yaw=0 rel"
                    $null = Invoke-In $d 'eval (function() pc:SetControlRotation({Pitch=5,Yaw=0,Roll=0}) pawn.FollowCamera:SetCameraPitchYaw(5, 0) return 1 end)()'
                }
                Start-Sleep -Milliseconds 700
                $a0, $b0 = (Read-Turn $a), (Read-Turn $b)
                if ($chain) {
                    $side = ('', '-')[$n % 2]
                    $stick = "chain, ${side}right"
                    foreach ($k in 1..3) {
                        $null = Invoke-In $a "pad-press 0 lx=${side}1 ly=0 hold=2" 10
                        Start-Sleep -Milliseconds (150 + 17 * $n)
                        $null = Invoke-In $a "pad-press 0 lx=${side}0.7071 ly=0.7071 hold=$(if ($k -eq 3) { 0.2 } else { 2 })" 10
                        Start-Sleep -Milliseconds 200
                    }
                } else { $null = Invoke-In $a ("pad-press 0 $stick hold={0}" -f $length.ToString($inv)) 10 }
                Start-Sleep -Milliseconds ([int](1000 * $length) + 1300)
                $a1, $b1 = (Read-Turn $a), (Read-Turn $b)
                $pa, $pb = (Read-Tilt $a).Pitch, (Read-Tilt $b).Pitch
                $da, $db = (Get-Delta $a1.Cam $a0.Cam), (Get-Delta $b1.Cam $b0.Cam)
                $walked = [Math]::Sqrt([Math]::Pow($a1.X - $a0.X, 2) + [Math]::Pow($a1.Y - $a0.Y, 2))
                $walkedB = [Math]::Sqrt([Math]::Pow($b1.X - $b0.X, 2) + [Math]::Pow($b1.Y - $b0.Y, 2))
                $ok = $walked -gt 20 -and $walkedB -gt 20 -and $a1.Speed -eq 0 -and $b1.Speed -eq 0 -and
                    -not (@($a0, $b0, $a1, $b1) | Where-Object { $_.Mode -notmatch '^(1|walk)' -or [Math]::Abs($_.Z - $a0.Z) -gt 40 })
                Say ("cap $cap hold $hold {0,-22} camera {1,7:F2} at 30, {2,7:F2} fast ({3,6:F2}); facing {4,7:F2}, {5,7:F2}; walked {6:F0}, {7:F0}; {8} FPS, mode {10} z {11:F0}, {12:F0}; tilt from 5 to {13:F2}, {14:F2}{9}" -f $stick, $da, $db,
                    (([Math]::Abs($db)) - [Math]::Abs($da)), (Get-Delta $a1.Yaw $a0.Yaw), (Get-Delta $b1.Yaw $b0.Yaw), $walked, $walkedB, $b1.Fps, $(if ($ok) { '' } else { ' LEFT OUT' }), $b1.Mode, $a1.Z, $b1.Z, $pa, $pb)
                if (-not $ok) { continue }
                $diffs += [Math]::Abs($db) - [Math]::Abs($da); $slowSum += [Math]::Abs($da); $fastSum += [Math]::Abs($db); $fps += $b1.Fps; $sank[0] += 5 - $pa; $sank[1] += 5 - $pb
            }
            if ($diffs.Count -lt $Rounds * 2 -or $slowSum -lt 1) { $bad++; Say "cap $cap hold ${hold}: only $($diffs.Count) usable pushes, camera turned $slowSum degrees"; continue }
            $mean = ($diffs | Measure-Object -Average).Average
            $sd = [Math]::Sqrt((($diffs | ForEach-Object { [Math]::Pow($_ - $mean, 2) }) | Measure-Object -Sum).Sum / ($diffs.Count - 1))
            Say ("RESULT cap $cap hold ${hold}: {0} pushes, camera {1:F2} at 30 and {2:F2} fast on average ({3:+0.0;-0.0}%); difference {4:+0.00;-0.00} degrees, spread {5:F2}, standard error {6:F2}; tilt lost {8:F2} at 30, {9:F2} fast; {7:F0} FPS" -f $diffs.Count,
                ($slowSum / $diffs.Count), ($fastSum / $diffs.Count), (100 * ($fastSum / $slowSum - 1)), $mean, $sd, ($sd / [Math]::Sqrt($diffs.Count)), ($fps | Measure-Object -Average).Average, ($sank[0] / $diffs.Count), ($sank[1] / $diffs.Count))
        }
    }
} finally {
    $env:SPYRO_GAME_DIR = $saved
    Stop-Copies $started
}
if ($bad) { exit 1 }
exit 0
