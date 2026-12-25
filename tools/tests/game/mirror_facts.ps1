<#
.SYNOPSIS
    Fact-finding for the cross-game sync (docs/findings/mirror-sync.md): starts spare copy -Copy in -Level, loads a Lua
    file into the probe and prints what each -Eval line answers. `sleep <s>` waits. Queue it -Exclusive.
#>
param([string] $Level = 'LS102', [string] $Copy = 'g', [string] $Lua, [string] $EvalFile)
$ErrorActionPreference = 'Stop'
$Eval = @(Get-Content $EvalFile | Where-Object { $_.Trim() })
. "$PSScriptRoot\..\..\Config.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$copyRoot = if ($env:SPYRO_COPIES_ROOT) { $env:SPYRO_COPIES_ROOT } else { 'C:\SpyroCopies' }
$dir = Join-Path $copyRoot $Copy
function In([string] $command, [int] $timeout = 30) {
    $old = $env:SPYRO_GAME_DIR
    $env:SPYRO_GAME_DIR = $dir
    try { (@(& $probe -Command $command -Timeout $timeout -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim() }
    finally { $env:SPYRO_GAME_DIR = $old }
}
$saved = $env:SPYRO_GAME_DIR
$null = & $probe 'wait 400 the facts are read in another game copy' -Quiet 2>&1
try {
    & (Join-Path $RepoRoot 'tools\New-GameCopy.ps1') -Name $Copy -Refresh -Graphics keep 2>&1 | Out-Null
    $env:SPYRO_GAME_DIR = $dir
    try { & (Join-Path $RepoRoot 'tools\Restart-Game.ps1') -Wait 0 2>&1 | Out-Null } finally { $env:SPYRO_GAME_DIR = $saved }
    $deadline = (Get-Date).AddSeconds(240); $ready = $false
    while (-not $ready -and (Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 4
        $s = In 'state' 5
        if ($s -match 'travelling=false swapping=false' -and $s -match 'level=(LS\d+) ') {
            $here = $Matches[1]
            if ($here -ne $Level) {
                if ($here.Substring(2, 1) -ne $Level.Substring(2, 1)) { $null = In "swap $($Level.Substring(2, 1))" 240 }
                $null = In "travel $Level" 120
            }
            $null = In "settle level=$Level" 200
            $ready = $true
        }
    }
    if (-not $ready) { throw "copy $Copy never reached a level" }
    if ($Lua) { "load: $(In "eval dofile([[$Lua]])")" }
    foreach ($line in $Eval) {
        if ($line -match '^sleep ([\d.]+)$') { Start-Sleep -Milliseconds ([int] ([double] $Matches[1] * 1000)); continue }
        $command = if ($line -match '^!(.*)$') { $Matches[1] } else { "eval $line" }
        "> $line"
        "  $(In $command 60)"
    }
} finally {
    $env:SPYRO_GAME_DIR = $saved
    foreach ($p in Get-GameProcesses -Dir $dir) { $null = $p.CloseMainWindow(); if (-not $p.WaitForExit(20000)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
}
