<#
.SYNOPSIS
    Game-test script (queue -Exclusive -Main -Level LS102): one virtual pad drives this game at 30 FPS and a spare copy
    at -Cap at the same moment, both record a pad trace, and the two traces are compared. Answers whether one pad
    reaches two games at once and how far two live games part with the same input.
    -Copy must not be a coordinator slot: a test cannot start those.
#>
param([int] $Cap = 320, [string] $Copy = 'e', [string] $Level = 'LS102')
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
. "$PSScriptRoot\..\..\GameTest.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$copyRoot = if ($env:SPYRO_COPIES_ROOT) { $env:SPYRO_COPIES_ROOT } else { 'C:\SpyroCopies' }
$a = $GameDir
$b = Join-Path $copyRoot $Copy
$outDir = Join-Path $MainRepoRoot ("build\mirror\{0}_cap{1}" -f (Get-Date -Format yyyyMMdd_HHmmss), $Cap)
New-Item -ItemType Directory -Force $outDir | Out-Null

function Say([string] $t) { Write-Output ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $t) }
function Invoke-In([string] $dir, [string] $command, [int] $timeout = 30) {
    $old = $env:SPYRO_GAME_DIR
    $env:SPYRO_GAME_DIR = $dir
    try { $text = (@(& $probe -Command $command -Timeout $timeout -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim() }
    finally { $env:SPYRO_GAME_DIR = $old }
    return [pscustomobject]@{ Ok = ($LASTEXITCODE -eq 0); Text = $text }
}
function Get-ProbeDir([string] $dir) { Join-Path $dir 'Falcon\Binaries\Win64\ue4ss\Mods\SpyroFpsProbe' }

# The trace of a pad take, from its first row with the stick pushed: t (s since then), x, y, z, lx, ly, buttons.
function Read-Trace([string] $path) {
    $rows = @(Import-Csv $path)
    $first = $null
    for ($i = 0; $i -lt $rows.Count; $i++) { if ([math]::Abs([double]$rows[$i].ly) -gt 0.5) { $first = $i; break } }
    if ($null -eq $first) { return $null }
    $t0 = [double]$rows[$first].t
    $out = for ($i = [math]::Max(0, $first - 1); $i -lt $rows.Count; $i++) {
        $r = $rows[$i]
        [pscustomobject]@{ T = [double]$r.t - $t0; X = [double]$r.x; Y = [double]$r.y; Z = [double]$r.z
            Lx = [math]::Round([double]$r.lx); Ly = [math]::Round([double]$r.ly); B = [int]$r.buttons; Speed = [double]$r.speed }
    }
    $span = [double]$rows[-1].t - [double]$rows[0].t
    [pscustomobject]@{ Rows = @($out); Fps = $(if ($span -gt 0) { [math]::Round(($rows.Count - 1) / $span, 1) } else { 0 })
        Start = $rows[0]; End = $out[-1].T }
}
function Get-At($trace, [double] $t, [ref] $k) {
    $rows = $trace.Rows
    while ($k.Value -lt $rows.Count - 2 -and $rows[$k.Value + 1].T -lt $t) { $k.Value++ }
    $p = $rows[$k.Value]; $q = $rows[$k.Value + 1]
    $f = if ($q.T -gt $p.T) { [math]::Min(1, [math]::Max(0, ($t - $p.T) / ($q.T - $p.T))) } else { 0 }
    [pscustomobject]@{ X = $p.X + ($q.X - $p.X) * $f; Y = $p.Y + ($q.Y - $p.Y) * $f; Z = $p.Z + ($q.Z - $p.Z) * $f
        In = "$($p.Lx),$($p.Ly),$($p.B)"; Speed = $p.Speed }
}

$saved = $env:SPYRO_GAME_DIR
$startedB = $false
try {
    if (-not (Test-Path (Join-Path $b 'gamecopy.json'))) { throw "no game copy $b" }
    & (Join-Path $RepoRoot 'tools\New-GameCopy.ps1') -Name $Copy -Refresh -Graphics keep 2>&1 |
        Where-Object { "$_" -notmatch 'up to date|Deployed Lua' } | ForEach-Object { Say "  $_" }
    $env:SPYRO_GAME_DIR = $b
    & (Join-Path $RepoRoot 'tools\Restart-Game.ps1') -Wait 0 2>&1 | ForEach-Object { Say "  [$Copy] $_" }
    $env:SPYRO_GAME_DIR = $saved
    $startedB = $true

    $deadline = (Get-Date).AddSeconds(180); $inLevel = $false
    while (-not $inLevel -and (Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 4
        $s = Invoke-In $b 'state' 5
        if ($s.Ok -and $s.Text -match 'travelling=false swapping=false' -and $s.Text -match 'level=(LS\d+) ') {
            if ($Matches[1] -ne $Level) { Say "$Copy in $($Matches[1]), travelling to $Level"; $null = Invoke-In $b "travel $Level" 120 }
            $inLevel = $true
        }
    }
    if (-not $inLevel) { throw "copy $Copy never reached a level" }
    $null = Invoke-In $b "settle level=$Level" 200
    $null = Invoke-In $a 'cap 30'
    $null = Invoke-In $b "cap $Cap"
    Say "A: $((Invoke-In $a 'state' 10).Text)"
    Say "B: $((Invoke-In $b 'state' 10).Text)"

    # The virtual pad, started by A. Neither game is playing a take, so both listen to pad 0 unless told otherwise.
    $ready = $false
    for ($i = 0; $i -lt 20 -and -not $ready; $i++) {
        $r = Invoke-In $a 'pad-press 0 hold=0.1' 10
        $ready = $r.Ok
        if (-not $ready) { Start-Sleep -Seconds 1 }
    }
    if (-not $ready) { throw "the pad helper never came up: $($r.Text)" }
    $readyText = (Get-Content (Join-Path (Get-ProbeDir $a) 'padpipe.ready') -Raw).Trim()
    Say "pad helper: $readyText"
    if ($readyText -match 'index (\d+)' -and [int]$Matches[1] -ne 0) {
        $n = [int]$Matches[1]
        foreach ($d in $a, $b) { Say "  listen to pad ${n}: $((Invoke-In $d "eval UEHelpers.GetGameplayStatics():SetPlayerControllerID(pc, $n)" 10).Text)" }
    }
    Start-Sleep -Seconds 1

    Say "A: $((Invoke-In $a 'pad-record start' 10).Text)"
    Say "B: $((Invoke-In $b 'pad-record start' 10).Text)"
    Start-Sleep -Seconds 1

    # buttons, lx, ly, hold, seconds until the next step (shorter than the hold, so the stick never centres in between)
    $steps = @(
        @(0, 0, 1, 2.0, 1.5),        # run
        @(4096, 0, 1, 0.3, 0.25),    # jump while running
        @(0, 0, 1, 1.5, 1.2),
        @(0, 1, 0, 1.5, 1.2),        # turn right
        @(16384, 0, 1, 2.0, 1.8),    # charge
        @(0, 0, -1, 1.5, 2.5),       # turn back, then stop
        @(4096, -1, 0, 0.3, 0.25),   # jump, release, hold to glide
        @(0, -1, 0, 0.3, 0.2),
        @(4096, -1, 0, 1.5, 2.5)
    )
    foreach ($st in $steps) {
        $r = Invoke-In $a ("pad-press {0} lx={1} ly={2} hold={3}" -f $st[0], $st[1], $st[2], $st[3]) 10
        if (-not $r.Ok) { Say "pad-press: $($r.Text)" }
        Start-Sleep -Milliseconds ([int]($st[4] * 1000))
    }
    Start-Sleep -Seconds 1

    $takes = @{}
    foreach ($d in $a, $b) {
        $r = Invoke-In $d 'pad-record stop' 15
        Say "$(Split-Path $d -Leaf): $($r.Text)"
        if ($r.Text -notmatch 'take=(\S+)') { throw "no take from $d" }
        $src = Join-Path (Get-ProbeDir $d) "pad_$($Matches[1])_ref.csv"
        $name = if ($d -eq $a) { 'A_cap30.csv' } else { "B_cap$Cap.csv" }
        Copy-Item $src (Join-Path $outDir $name)
        $takes[$d] = Read-Trace (Join-Path $outDir $name)
    }
    $ta = $takes[$a]; $tb = $takes[$b]
    if (-not $ta) { throw 'A never saw the stick' }
    if (-not $tb) { Say 'RESULT: B never saw the stick: one pad does NOT reach both games this way'; exit 1 }
    Say ("A: {0} FPS, start ({1}, {2}, {3})   B: {4} FPS, start ({5}, {6}, {7})" -f $ta.Fps, $ta.Start.x, $ta.Start.y, $ta.Start.z,
        $tb.Fps, $tb.Start.x, $tb.Start.y, $tb.Start.z)

    $end = [math]::Min($ta.End, $tb.End)
    $ka = [ref]0; $kb = [ref]0; $same = 0; $n = 0; $lines = @()
    Write-Output ''
    Write-Output '| t (s) | gap (units) | A speed | B speed | input A | input B |'
    Write-Output '|---|---|---|---|---|---|'
    for ($t = 0.0; $t -le $end; $t += 0.1) {
        $pa = Get-At $ta $t $ka; $pb = Get-At $tb $t $kb
        $gap = [math]::Sqrt([math]::Pow($pa.X - $pb.X, 2) + [math]::Pow($pa.Y - $pb.Y, 2) + [math]::Pow($pa.Z - $pb.Z, 2))
        $n++; if ($pa.In -eq $pb.In) { $same++ }
        $lines += '{0:F1},{1:F1},{2:F0},{3:F0},{4},{5}' -f $t, $gap, $pa.Speed, $pb.Speed, ($pa.In -replace ',', ' '), ($pb.In -replace ',', ' ')
        if ([math]::Abs($t * 2 - [math]::Round($t * 2)) -lt 0.01) {
            Write-Output ('| {0:F1} | {1:F1} | {2:F0} | {3:F0} | {4} | {5} |' -f $t, $gap, $pa.Speed, $pb.Speed, $pa.In, $pb.In)
        }
    }
    @('t,gap,speedA,speedB,inputA,inputB') + $lines | Set-Content (Join-Path $outDir 'compare.csv')
    Write-Output ''
    Say ("RESULT cap={0}: B reached {1} FPS beside A at {2}; the same input in {3} of {4} samples; output in {5}" -f $Cap, $tb.Fps, $ta.Fps, $same, $n, $outDir)
} finally {
    $env:SPYRO_GAME_DIR = $saved
    $null = Invoke-In $a 'pad-press 0 hold=0.1' 10
    if ($startedB) {
        foreach ($p in Get-GameProcesses -Dir $b) { $null = $p.CloseMainWindow(); if (-not $p.WaitForExit(20000)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
    }
}
exit 0
