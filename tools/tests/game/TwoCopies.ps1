# Two spare game copies driven side by side: dot-sourced by the mirror_*.ps1 scripts and camera_turn.ps1.
# Needs Config.ps1 and $probe; Start-Copy and Wait-InLevel also $Level and $saved (the SPYRO_GAME_DIR to go back to).

function Say([string] $t) { Write-Output ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $t) }
function Invoke-In([string] $dir, [string] $command, [int] $timeout = 30) {
    $old = $env:SPYRO_GAME_DIR
    $env:SPYRO_GAME_DIR = $dir
    try { $text = (@(& $probe -Command $command -Timeout $timeout -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim() }
    finally { $env:SPYRO_GAME_DIR = $old }
    return [pscustomobject]@{ Ok = ($LASTEXITCODE -eq 0); Text = $text }
}
function Eval-In([string] $dir, [string] $lua) {
    $r = Invoke-In $dir "eval $lua" 25
    if (-not $r.Ok) { throw "eval in $(Split-Path $dir -Leaf) failed: $($r.Text)" }
    $r.Text
}

# $off: fix switches this copy runs without; the next refresh puts them back.
function Start-Copy([string] $dir, [string] $name, [string[]] $off = @()) {
    if (-not (Test-Path (Join-Path $dir 'gamecopy.json'))) { throw "no game copy $dir" }
    & (Join-Path $RepoRoot 'tools\New-GameCopy.ps1') -Name $name -Refresh -Graphics keep 2>&1 |
        Where-Object { "$_" -notmatch 'up to date|Deployed Lua' } | ForEach-Object { Say "  $_" }
    if ($off) { Disable-FixSwitches $dir $off | ForEach-Object { Say "  [$name] without $_" } }
    $env:SPYRO_GAME_DIR = $dir
    try { & (Join-Path $RepoRoot 'tools\Restart-Game.ps1') -Wait 0 2>&1 | ForEach-Object { Say "  [$name] $_" } }
    finally { $env:SPYRO_GAME_DIR = $saved }
}
# A copy can still be on its own way to the level it resumes, which undoes a trip asked for before: look again after each.
function Wait-InLevel([string] $dir, [string] $name) {
    $deadline = (Get-Date).AddSeconds(480)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 4
        $s = Invoke-In $dir 'state' 5
        if ($s.Ok -and $s.Text -match 'travelling=false swapping=false' -and $s.Text -match 'level=(LS\d+) ') {
            $here = $Matches[1]
            if ($here -eq $Level) {
                $null = Invoke-In $dir "settle level=$Level" 60
                if ((Invoke-In $dir 'state' 5).Text -match "level=$Level ") { return }
                continue
            }
            $trip = if ($here.Substring(2, 1) -ne $Level.Substring(2, 1)) { "swap $($Level.Substring(2, 1))" } else { "travel $Level" }
            Say "$name in $here, wanted $($Level): $trip"
            $r = Invoke-In $dir $trip 120
            if (-not $r.Ok) { Say "$name $trip failed: $($r.Text)" }
        }
    }
    throw "copy $name never reached $Level"
}

# The probe's virtual pad, which every game reads, held by the copy in $dir.
# Throws unless both $a and $b see it: a test without its pad measures nothing.
function Start-VirtualPad([string] $dir) {
    $padDest = Join-Path $dir 'Falcon\Binaries\Win64\ue4ss\Mods\SpyroFpsProbe\PadPipe'
    if (-not (Test-Path (Join-Path $padDest 'PadPipe.exe'))) { Copy-Item (Join-Path $MainRepoRoot 'build\PadPipe') $padDest -Recurse -Force }
    $stick = "eval string.format('%.2f', pc:GetInputAnalogKeyState({KeyName=FName('Gamepad_LeftX')}))"
    for ($try = 1; $try -le 5; $try++) {
        $until = (Get-Date).AddSeconds(20)
        do { $r = Invoke-In $dir 'pad-press 0 hold=0.1' 10; Start-Sleep -Milliseconds 500 } while (-not $r.Ok -and (Get-Date) -lt $until)
        if (-not $r.Ok) { throw "the virtual pad did not start: $($r.Text)" }
        $null = Invoke-In $dir 'pad-press 0 lx=1 hold=1.5' 10
        Start-Sleep -Milliseconds 300
        $seen = @(foreach ($d in $a, $b) { (Invoke-In $d $stick 10).Text })
        Start-Sleep -Milliseconds 1500
        if (@($seen | Where-Object { $_ -match '(0\.[5-9]|1\.0)' }).Count -eq 2) { Say "virtual pad: both games see it (try $try)"; return }
        Say "virtual pad: the stick at full right reads $($seen -join ' and ') (try $try); plugging it in again"
        # Running games can miss the pad being plugged in. The first press after this finds the helper gone.
        Get-Process PadPipe -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$padDest\*" } | Stop-Process -Force
        Start-Sleep -Seconds 2
        $null = Invoke-In $dir 'pad-press 0 hold=0.1' 10
    }
    throw 'the virtual pad is up, but the games do not see it'
}

function Stop-Copies($dirs) {
    foreach ($d in $dirs) {
        foreach ($p in Get-GameProcesses -Dir $d) { $null = $p.CloseMainWindow(); if (-not $p.WaitForExit(20000)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
    }
}
