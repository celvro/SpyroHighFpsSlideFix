<#
.SYNOPSIS
    Game-test script: a playable character's walk and short taps at each cap by real keys on the sky test room
    (fixes/walking.lua FIX_WALK_LATTICE and FIX_WALK_START, docs/findings/char-bentley.md "Walk distance").
.DESCRIPTION
    Per cap, each walk heading twice (the noise floor), then taps of 4, 5 and 4.5 frames at 30 FPS.
    Measures from each CSV: the frames the press was seen (first move to first slowing), the full-speed ground rate
    from positions against the velocity, the distance and the top speed.
    -Regression writes REGRESSION lines against the 30 FPS run: walkRate per heading (ground per second at full
    speed, +-0.5%) and tapAccel (a tap's top speed per second the press was seen, +-1.5%; at 30 FPS a release is seen
    on the next frame, so the press itself differs; taps that reach top speed are left out), walkDist per heading
    (the 1 s walk and its stop, +-0.5%) and walkLoss per heading (top speed times the time the press was seen, less
    the distance: the start and the stop without the press window, +-5%).
    For the A/B queue -FixOff with the switches and say which: -LatticeOff (walkRate and walkDist must then differ on a
    heading the grid rounds), -StartOff (walkDist and walkLoss must differ).
.EXAMPLE
    .\tools\Request-GameTest.ps1 -Script tools\tests\game\walk_lattice.ps1 -Level LS324 -Exclusive -Main -Arguments @('-Regression')
    .\tools\Request-GameTest.ps1 -Script tools\tests\game\walk_lattice.ps1 -Level LS306 -Exclusive -Main -FixOff FIX_WALK_START -Arguments @('-Character','Sheila','-Regression','-StartOff')
#>
param(
    [ValidateSet('Bentley', 'Agent9', 'Sheila', 'SgtByrd', 'Sparx', 'Spyro')] [string] $Character = 'Bentley',
    [string] $Caps = '30,320',
    [string] $Yaws = '-103.6,30',
    [switch] $Regression,
    [switch] $LatticeOff,
    [switch] $StartOff
)
. (Join-Path $PSScriptRoot 'Sp3Char.ps1')
$level = @{ Bentley = 'LS324'; Agent9 = 'LS333'; Sheila = 'LS306'; SgtByrd = 'LS315'; Sparx = 'LS309'; Spyro = 'LS301' }[$Character]
Initialize-Sp3Char -Family $Character -Level $level -Regression:$Regression
$inv = $script:Sp3Inv
$outDir = Join-Path $script:Sp3Repo "build\walk_lattice\$(Get-Date -Format 'yyyyMMdd_HHmmss')_$Character"
New-Item -ItemType Directory -Force $outDir | Out-Null

$err = Enter-Sp3Character
if ($err) { Write-Sp3Regression '-' 'setup' '-' '-' 'ERROR' $err; exit 1 }
Write-Host (Invoke-Eval "require('tools.charbentley'); return 'charseq loaded'")
$err = Enter-Sp3Room
if ($err) { Write-Sp3Regression '-' 'setup' '-' '-' 'ERROR' $err; exit 1 }

# A press seen from its first moving frame to its first slowing one; full speed is the walk's top.
function Measure-Seq([string] $csv) {
    $rows = @(Import-Csv $csv | Where-Object { [double]::Parse($_.t, $inv) -ge 0 })
    $p = foreach ($r in $rows) {
        [pscustomobject]@{ t = [double]::Parse($r.t, $inv); dt = [double]::Parse($r.dt, $inv); x = [double]::Parse($r.x, $inv); y = [double]::Parse($r.y, $inv)
            v = [math]::Sqrt([math]::Pow([double]::Parse($r.vx, $inv), 2) + [math]::Pow([double]::Parse($r.vy, $inv), 2)) }
    }
    $top = ($p | Measure-Object v -Maximum).Maximum
    $first = $p | Where-Object { $_.v -gt 0 } | Select-Object -First 1
    $peak = [array]::IndexOf(@($p.v), $top)
    $slow = $p[$peak..($p.Count - 1)] | Where-Object { $_.v -lt $top - 0.05 } | Select-Object -First 1
    $ground = 0; $time = 0
    for ($i = 1; $i -lt $p.Count; $i++) {
        if ($p[$i].v -ge $top - 0.05 -and $p[$i - 1].v -ge $top - 0.05) {
            $ground += [math]::Sqrt([math]::Pow($p[$i].x - $p[$i - 1].x, 2) + [math]::Pow($p[$i].y - $p[$i - 1].y, 2)); $time += $p[$i].dt
        }
    }
    $dist = [math]::Sqrt([math]::Pow($p[-1].x - $p[0].x, 2) + [math]::Pow($p[-1].y - $p[0].y, 2))
    $fps = $p.Count / ($p | Measure-Object dt -Sum).Sum
    [pscustomobject]@{
        top = $top; dist = $dist; fps = $fps
        seen = if ($first -and $slow) { $slow.t - $first.t } else { $null }
        rate = if ($time -gt 0.2) { $ground / $time } else { $null }
    }
}

$moves = [ordered]@{}
foreach ($yaw in ($Yaws -split ',')) { foreach ($rep in 1, 2) { $moves["walk${yaw}_$rep"] = @{ keys = '0:dW,1:uW,2:end'; yaw = $yaw; kind = "walk$yaw" } } }
$moves['tap4'] = @{ keys = '0:dW,0.1333:uW,1.2:end'; yaw = ($Yaws -split ',')[0]; kind = 'tap4' }
$moves['tap5'] = @{ keys = '0:dW,0.1667:uW,1.2:end'; yaw = ($Yaws -split ',')[0]; kind = 'tap5' }
$moves['tap4.5'] = @{ keys = '0:dW,0.15:uW,1.2:end'; yaw = ($Yaws -split ',')[0]; kind = 'tap4.5' }

$results = [System.Collections.Generic.List[object]]::new()
Invoke-Sp3Caps $Caps {
    param($cap)
    foreach ($name in $moves.Keys) {
        if (-not (Reset-Sp3Home)) { Write-Host "  stopping cap ${cap} before $name"; return 'stop' }
        $m = $moves[$name]
        $text = Invoke-P "charseq name=${name}_$cap keys=$($m.keys) wait=1 yaw=$($m.yaw)" 90
        if ($text -notmatch '-> (.+\.csv)') { Write-Host "  ${name}: $text"; continue }
        $src = $Matches[1].Trim()
        Copy-Item $src $outDir -Force
        $r = Measure-Seq $src
        Write-Host ('  {0,-14} cap {1}: seen {2} s, top {3:F2}, ground {4} u/s at full speed, distance {5:F2}, {6:F0} FPS' -f $name, $cap,
            $(if ($r.seen) { $r.seen.ToString('0.0000', $inv) } else { '-' }), $r.top, $(if ($r.rate) { $r.rate.ToString('0.00', $inv) } else { '-' }), $r.dist, $r.fps)
        # A 30 FPS run through a machine stall is no reference.
        if ([int] $cap -le 30 -and $r.fps -lt 0.95 * [int] $cap) { Write-Host "  $name left out: $([math]::Round($r.fps)) FPS"; continue }
        $results.Add([pscustomobject]@{ cap = $cap; name = $name; kind = $m.kind; top = $r.top; dist = $r.dist; rate = $r.rate; seen = $r.seen; fps = $r.fps
            accel = if ($r.seen) { $r.top / $r.seen } else { $null }; loss = if ($r.seen) { $r.top * $r.seen - $r.dist } else { $null } })
    }
}
Exit-Sp3Room
$results | Export-Csv -NoTypeInformation (Join-Path $outDir 'walk_lattice.csv')

foreach ($yaw in ($Yaws -split ',')) {
    $rows = @($results | Where-Object { $_.kind -eq "walk$yaw" -and $_.rate })
    Compare-Sp3To30 $rows rate "walkRate$yaw" 0.5 "$Character ground per second at full speed, heading $yaw" -ExpectDiffer:$LatticeOff
    $rows = @($results | Where-Object { $_.kind -eq "walk$yaw" })
    Compare-Sp3To30 $rows dist "walkDist$yaw" 0.5 "$Character 1 s walk and stop, heading $yaw" -ExpectDiffer:($LatticeOff -or $StartOff)
    Compare-Sp3To30 @($rows | Where-Object loss) loss "walkLoss$yaw" 5 "$Character walk: top speed x time seen, less distance, heading $yaw" -ExpectDiffer:$StartOff
}
$walkTop = ($results | Where-Object kind -like 'walk*' | Measure-Object top -Maximum).Maximum
$taps = @($results | Where-Object { $_.kind -like 'tap*' -and $_.accel -and $_.top -lt $walkTop - 0.5 })
if ($taps | Where-Object { [int] $_.cap -eq 30 }) { Compare-Sp3To30 $taps accel tapAccel 1.5 "$Character tap top speed per second seen" }
Write-Host "csv: $outDir"
exit 0
