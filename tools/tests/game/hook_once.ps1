# Does a level hook still run, once per call, after its level reloads, after leaving it and after a game swap?
# Queue with the fix mod's PROFILE on in the checkout: its "profile hook" lines count calls and repeats (docs/findings/frame-spikes.md).
param([string] $Level = 'LS314', [string] $Between = 'LS301', [string] $Hook = 'barrelspin',
      [string] $Steps = 'stay,reload,leave,swap',
      [string] $TickClass = 'BP_LS314_PandaRock_C', # its tick is switched on after each step; '' leaves the actors alone
      [string] $Function = '/LS314_BambooTerrace/Blueprints/BP_LS314_DestructibleBarrel.BP_LS314_DestructibleBarrel_C:ReceiveTick',
      [int] $Seconds = 24)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$mod = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss'
$log = Join-Path $mod 'UE4SS.log'
if (-not (Select-String -Path (Join-Path $mod 'Mods\HighFpsSlidingAndJumpFix\Scripts\config.lua') -Pattern '^\s*PROFILE\s*=\s*true' -Quiet)) {
    Write-Output 'the deployed fix mod has PROFILE off: no hook profile lines to read'
    exit 1
}
$script:bad = 0
function Fail([string] $why) { Write-Output "  FAIL $why"; $script:bad++ }
function P([string] $command, [int] $timeout = 120) {
    $text = (@(& $probe $command -Timeout $timeout 2>&1 | ForEach-Object { "$_" }) -join ' ')
    $script:ok = $LASTEXITCODE -eq 0
    return $text
}
function Go([string] $to) {
    $null = P 'settle' 130
    if ((P 'state' 20) -match "level=$to\b") { return }
    $r = P "travel $to" 120
    if (-not $ok) { Fail "travel $to`: $r" }
    $null = P 'settle' 130
}
$game = $Level.Substring(2, 1)
$rates = @()
foreach ($step in $Steps -split ',') {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    switch ($step) {
        'stay' { Go $Level }
        'reload' { $r = P 'reload' 130; if (-not $ok) { Fail "reload: $r" }; $null = P 'settle' 130 }
        'leave' { Go $Between; Go $Level }
        'swap' {
            foreach ($g in $(if ($game -eq '1') { 2 } else { 1 }), $game) { $r = P "swap $g" 130; if (-not $ok) { Fail "swap $g`: $r" }; $null = P 'settle' 130 }
            Go $Level
        }
        default { throw "unknown step $step" }
    }
    $where = if ((P 'state' 20) -match 'level=(\w+)') { $Matches[1] } else { '?' }
    if ($where -ne $Level) { Fail "in $where, not $Level" }
    $address = P "eval local f = StaticFindObject('$Function') return f and f:IsValid() and string.format('%X', f:GetAddress()) or 'not loaded'" 20
    $actors = if ($TickClass) { P "eval local n = 0 for _, a in ipairs(FindAllOf('$TickClass') or {}) do if a:IsValid() then a:SetActorTickEnabled(true) n = n + 1 end end return n" 20 } else { '-' }
    $mark = (Get-Item $log).Length
    Write-Output ("{0} ({1:N0} s): in {2}, function at {3}, {4} ticking: {5}" -f $step, $clock.Elapsed.TotalSeconds, $where, $address, $TickClass, $actors)
    Start-Sleep -Seconds $Seconds
    $fs = [IO.File]::Open($log, 'Open', 'Read', 'ReadWrite')
    try { $null = $fs.Seek($mark, 'Begin'); $text = (New-Object IO.StreamReader($fs)).ReadToEnd() } finally { $fs.Close() }
    # The first window began before the actors ticked, so the last one is the rate.
    $windows = @([regex]::Matches($text, "profile hook $Hook`: (\d+) calls, (\d+) repeats") | ForEach-Object { , @([int]$_.Groups[1].Value, [int]$_.Groups[2].Value) })
    Write-Output ("  {0}: {1}" -f $Hook, (($windows | ForEach-Object { "$($_[0]) calls $($_[1]) repeats" }) -join '; '))
    if (-not $windows) { Fail "$Hook never ran after $step"; continue }
    if (($windows | ForEach-Object { $_[1] } | Measure-Object -Sum).Sum -gt 0) { Fail "$Hook ran more than once per call after $step" }
    $rates += $windows[-1][0]
}
Write-Output "calls in the last window of each step: $($rates -join ', ')"
Write-Output '-- every level hook of this launch'
Select-String -Path $log -Pattern 'hook (registered|kept)|disabled' | ForEach-Object { $_.Line }
exit [int]($script:bad -gt 0)
