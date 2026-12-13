# Game-test script (npcwalk generalization, exclusive): how far characters that wander on their own walk
# while Spyro stands still, at each cap in turn. For classes whose AI picks at random who moves (Seashell
# Shore's diving ducks), where a replay starts one, two or none: over many seconds the distance evens out.
# Spyro stands -Distance from the nearest one (far actors tick only every 0.1 s). Positions come from the
# probe's `characters` list every second; each character's path is summed (moves under 1 unit
# between samples are left out: a standing character's position jitters).
#
# Arguments, one string is fine: <LS###>,<class text>,<seconds per cap>,<cap>[,<cap>...]
#   Request-GameTest.ps1 -Script tools\tests\game\npcwalk_wander.ps1 -Exclusive -Arguments 'LS305,DivingDuck_C,20,30,320,30,320'
param([Parameter(ValueFromRemainingArguments)] [string[]] $Rest)
$ErrorActionPreference = 'Stop'
$parts = @($Rest | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
$level, $target, $seconds = $parts[0], $parts[1], [double]$parts[2]
$caps = @($parts[3..($parts.Count - 1)] | ForEach-Object { [int]$_ })
$Distance = 400; $Every = 1  # the list is a FindAllOf (~10 ms): not every frame
. "$PSScriptRoot\npcwalk_go.ps1"
Go-Level $level

function Get-Characters {
    $list = Invoke-P "characters $target"
    foreach ($line in $list -split "`n") {
        if ($line -match '^(\S+) (\S+) rel=(-?[\d.]+),(-?[\d.]+),(-?[\d.]+) dist=([\d.]+)') {
            [pscustomobject]@{ Name = $Matches[1]; Class = $Matches[2]; X = [double]$Matches[3]; Y = [double]$Matches[4]; Z = [double]$Matches[5]; Dist = [double]$Matches[6] }
        }
    }
}

$state = Invoke-P 'state'
if ($state -notmatch 'rel=(-?[\d.]+),(-?[\d.]+),(-?[\d.]+)') { throw "no rel= in state" }
$sx = [double]$Matches[1]; $sy = [double]$Matches[2]
$c = Get-Characters | Where-Object { $_.Class -like "*$target*" } | Sort-Object Dist | Select-Object -First 1
if (-not $c) { throw "no character matches $target" }
$dx = $sx - $c.X; $dy = $sy - $c.Y
$len = [math]::Max([math]::Sqrt($dx * $dx + $dy * $dy), 1)
$step = [math]::Min($Distance, $len)
$tx = $c.X + $dx / $len * $step; $ty = $c.Y + $dy / $len * $step
Write-Host ("near {0} at rel {1:0},{2:0}; Spyro to {3:0},{4:0}" -f $c.Name, $c.X, $c.Y, $tx, $ty)
Invoke-P ("teleport {0:0} {1:0} {2:0} rel" -f $tx, $ty, ($c.Z + 60)) | Out-Null
Start-Sleep -Seconds 3

$rows = @()
foreach ($cap in $caps) {
    Invoke-P "cap $cap" | Out-Null
    Start-Sleep -Seconds 2
    $last = @{}; $path = @{}
    $end = (Get-Date).AddSeconds($seconds)
    $fps = @()
    while ((Get-Date) -lt $end) {
        foreach ($ch in Get-Characters) {
            if ($ch.Class -notlike "*$target*") { continue }
            if ($last.ContainsKey($ch.Name)) {
                $p = $last[$ch.Name]
                $d = [math]::Sqrt(($ch.X - $p.X) * ($ch.X - $p.X) + ($ch.Y - $p.Y) * ($ch.Y - $p.Y))
                if ($d -ge 1) { $path[$ch.Name] = $path[$ch.Name] + $d }
            } else { $path[$ch.Name] = 0.0 }
            $last[$ch.Name] = $ch
        }
        if ((Invoke-P 'state') -match 'fps=(\d+)') { $fps += [int]$Matches[1] }
        Start-Sleep -Milliseconds ([int]($Every * 1000))
    }
    $total = ($path.Values | Measure-Object -Sum).Sum
    $moving = @($path.Keys | Where-Object { $path[$_] -gt 0 }).Count
    $avg = if ($fps.Count) { [int](($fps | Measure-Object -Average).Average) } else { 0 }
    $detail = ($path.Keys | Sort-Object | ForEach-Object { '{0}:{1:0}' -f ($_ -replace '^.*_(\w+?_\d+)$', '$1'), $path[$_] }) -join ' '
    Write-Host ("cap {0,3} (~{1} FPS): {2:0} units walked in {3} s by {4} of {5} ({6})" -f $cap, $avg, $total, $seconds, $moving, $path.Count, $detail)
    $rows += [pscustomobject]@{ cap = $cap; fps = $avg; total = $total; moving = $moving }
}
Invoke-P 'cap 30' | Out-Null
$rows | Group-Object cap | ForEach-Object {
    Write-Host ("summary cap {0}: {1:0} units per run on average over {2} run(s)" -f $_.Name, ($_.Group.total | Measure-Object -Average).Average, $_.Count)
}
exit 0
