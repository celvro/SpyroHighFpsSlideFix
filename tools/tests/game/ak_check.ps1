<#
.SYNOPSIS
    Game-test script: does the probe's test-only Wwise switch (`ak=off`) keep holding after a replay resets the
    level? Counts Wwise components and how many still tick before and after one replay of -Take.
#>
param([Parameter(Mandatory)] [string] $Take)
. "$PSScriptRoot\..\..\Config.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
function Probe([string] $command, [int] $timeout = 30) { (@(& $probe -Command $command -Timeout $timeout -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim() }
$count = "eval local n, t, cls = 0, 0, {} for _, c in ipairs(FindAllOf('AkComponent') or {}) do if c:IsValid() then n = n + 1 local ok, on = pcall(function() return c:IsComponentTickEnabled() end) if ok and on then t = t + 1 local k = c:GetClass():GetFName():ToString() cls[k] = (cls[k] or 0) + 1 end end end local s = {} for k, v in pairs(cls) do s[#s + 1] = k .. ' x' .. v end return n .. ' components, ' .. t .. ' ticking (' .. table.concat(s, ', ') .. ')'"
"before: " + (Probe $count)
"mode: " + (Probe 'mode replay actors=off ak=off')
"after mode: " + (Probe $count)
$r = Probe "replay take=$Take cap=320" 240
"replay: " + ($r -replace 'trace=.*', '')
"after replay: " + (Probe $count)
Start-Sleep -Seconds 2
"2 s later: " + (Probe $count)
"back: " + (Probe 'mode full ak=on')
$null = Probe 'cap 30'
