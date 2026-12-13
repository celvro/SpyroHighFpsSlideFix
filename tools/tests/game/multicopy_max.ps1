<#
.SYNOPSIS
    Game-test script: how many games can run at once? Caps the coordinator's game at 30, then starts game
    copies one at a time (each into a level, capped at 30) and after each one measures every running game's
    framerate from the probe's frame counter, the free RAM and the GPU memory in use. Stops at the first
    copy that fails to reach a level, a game that dies, or a game that can no longer hold 30 FPS. Saves a
    desktop screenshot (build\multicopy\max_<time>.png), closes the copies and removes the ones it made
    (a and b are kept).

    The default names already have firewall rules (copies made earlier), so Windows does not ask about them.
#>
param([string[]] $Copies = @('a', 'b', 'feas', 'cx', 'nx'), [int] $Window = 10, [double] $MinFps = 28)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$install = $InstallDir
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$newCopy = Join-Path $RepoRoot 'tools\New-GameCopy.ps1'
$copyRoot = if ($env:SPYRO_COPIES_ROOT) { $env:SPYRO_COPIES_ROOT } else { 'C:\SpyroCopies' }
$keep = @('a', 'b')
$outDir = Join-Path $RepoRoot 'build\multicopy'
New-Item -ItemType Directory -Force $outDir | Out-Null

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

# Every running game's framerate over the same $Window seconds.
function Measure-All([string[]] $dirs) {
    $a = @{}; foreach ($d in $dirs) { $a[$d] = Get-Frame $d }
    Start-Sleep -Seconds $Window
    $out = [ordered]@{}
    foreach ($d in $dirs) {
        $b = Get-Frame $d
        $out[$d] = if ($a[$d] -and $b) { [math]::Round(($b.Frame - $a[$d].Frame) / ($b.Time - $a[$d].Time).TotalSeconds, 1) } else { $null }
    }
    return $out
}
function Get-Memory([string[]] $dirs) {
    $os = Get-CimInstance Win32_OperatingSystem
    $ws = 0; foreach ($d in $dirs) { foreach ($p in Get-Shipping $d) { $ws += $p.WorkingSet64 } }
    $gpu = $null
    try { $gpu = ((Get-Counter '\GPU Process Memory(*)\Dedicated Usage' -ErrorAction Stop).CounterSamples | Measure-Object CookedValue -Sum).Sum } catch { }
    '{0:N1} GB free RAM, games {1:N1} GB working set, GPU dedicated in use {2}' -f ($os.FreePhysicalMemory / 1MB), ($ws / 1GB), $(if ($gpu) { '{0:N1} GB' -f ($gpu / 1GB) } else { 'n/a' })
}

$started = @()       # copy dirs started by this test
$made = @()          # copy names this test created
$launched = @{}
$table = @()
$saved = $env:SPYRO_GAME_DIR
try {
    if (-not (Get-Shipping $install).Count) { throw 'the coordinator''s game is not running' }
    $null = Invoke-In $install 'cap 30'
    $running = @($install)
    $fps = Measure-All $running
    Say "1 game: main $($fps[$install]) FPS; $(Get-Memory $running)"
    $table += "| 1 | $($fps[$install]) | $(Get-Memory $running) |"

    foreach ($c in $Copies) {
        $dir = Join-Path $copyRoot $c
        $exists = Test-Path (Join-Path $dir 'gamecopy.json')
        if (-not $exists) { $made += $c }
        & $newCopy -Name $c -Refresh:$exists 2>&1 | Where-Object { "$_" -notmatch 'up to date|Deployed Lua' } | ForEach-Object { Say "  $_" }
        $env:SPYRO_GAME_DIR = $dir
        & (Join-Path $RepoRoot 'tools\Restart-Game.ps1') -Wait 0 2>&1 | ForEach-Object { Say "  [$c] $_" }
        $env:SPYRO_GAME_DIR = $saved
        $launched[$dir] = Get-Date
        $started += $dir
        $state = $null
        $deadline = (Get-Date).AddSeconds(150)
        while ((Get-Date) -lt $deadline -and (Get-Shipping $dir).Count) {
            Start-Sleep -Seconds 5
            $s = Invoke-In $dir 'state' 10
            if ($s.Ok -and $s.Text -match 'level=LS\d+ ' -and $s.Text -match 'travelling=false swapping=false') { $state = $s.Text; break }
        }
        if (-not $state) { Say "copy $c did not reach a level (alive: $([bool](Get-Shipping $dir).Count)); stopping"; $table += "| $($running.Count + 1) | copy $c never reached a level | |"; break }
        Say "copy $c in a level after $([int]((Get-Date) - $launched[$dir]).TotalSeconds) s"
        $null = Invoke-In $dir 'cap 30'
        $running += $dir
        $dead = @($running | Where-Object { -not (Get-Shipping $_).Count })
        if ($dead.Count) { Say "died: $($dead -join ', '); stopping"; $table += "| $($running.Count) | died: $($dead -join ', ') | |"; break }
        $fps = Measure-All $running
        $list = ($running | ForEach-Object { $n = if ($_ -eq $install) { 'main' } else { Split-Path $_ -Leaf }; "$n $($fps[$_])" }) -join ', '
        $mem = Get-Memory $running
        Say "$($running.Count) games: $list; $mem"
        $table += "| $($running.Count) | $list | $mem |"
        $low = @($running | Where-Object { $null -eq $fps[$_] -or $fps[$_] -lt $MinFps })
        if ($low.Count) { Say "below $MinFps FPS or no answer: $($low -join ', '); stopping"; break }
    }

    # The DRM check kills a badly launched copy at ~75 s: make sure the first copy has lived past it.
    if ($started.Count) {
        $wait = 85 - ((Get-Date) - $launched[$started[0]]).TotalSeconds
        if ($wait -gt 0) { Start-Sleep -Seconds ([int]$wait) }
        Say "alive after 85 s+: $((@($started | Where-Object { (Get-Shipping $_).Count }) | ForEach-Object { Split-Path $_ -Leaf }) -join ', ')"
    }
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    Add-Type 'using System.Runtime.InteropServices; public static class MaxDpi { [DllImport("user32.dll")] public static extern bool SetProcessDPIAware(); }'
    [MaxDpi]::SetProcessDPIAware() | Out-Null
    $b = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $bmp = New-Object Drawing.Bitmap $b.Width, $b.Height
    [Drawing.Graphics]::FromImage($bmp).CopyFromScreen($b.Location, [Drawing.Point]::Empty, $b.Size)
    $png = Join-Path $outDir ("max_{0}.png" -f (Get-Date -Format yyyyMMdd_HHmmss))
    $bmp.Save($png, [Drawing.Imaging.ImageFormat]::Png)
    Say "screenshot: $png"
    Write-Output ''
    Write-Output '| Games | FPS at cap 30 | Memory |'
    Write-Output '|---|---|---|'
    $table | ForEach-Object { Write-Output $_ }
} finally {
    $env:SPYRO_GAME_DIR = $saved
    foreach ($dir in $started) {
        foreach ($p in Get-GameProcesses -Dir $dir) { $null = $p.CloseMainWindow(); if (-not $p.WaitForExit(20000)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
    }
    foreach ($c in $made) { if ($keep -notcontains $c) { Start-Sleep -Seconds 2; & $newCopy -Name $c -Remove 2>&1 | ForEach-Object { Say "  $_" } } }
}
exit 0
