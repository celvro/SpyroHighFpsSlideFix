<#
.SYNOPSIS
Runs every rule, property and offline test of the repo. Needs no game and no AI. Exit code 1 on a failure.

.PARAMETER Filter
Only the properties and rules whose name or file name contains this text (e.g. rules_, mod_walking).
#>
param([string] $Filter)

$repo = Split-Path $PSScriptRoot
$tests = Join-Path $PSScriptRoot 'tests'
$lua = (Get-Command lua -ErrorAction SilentlyContinue).Source
if (-not $lua) { $lua = Join-Path $env:LOCALAPPDATA 'Programs\Lua\bin\lua.exe' }
if (-not (Test-Path $lua)) { Write-Host 'Lua 5.4 is missing: winget install --id DEVCOM.Lua --exact'; exit 1 }

$jobs = [Collections.Generic.List[object]]::new()
# All at once takes every core, which freezes a game someone is playing.
$gameRuns = [bool] (Get-Process Spyro-Win64-Shipping -ErrorAction SilentlyContinue)
$most = if ($gameRuns) { 3 } else { [int]::MaxValue }
function Wait-Slot {
    while (@($jobs | Where-Object { -not $_.Process.HasExited }).Count -ge $most) { Start-Sleep -Milliseconds 20 }
}
function Add-Job([string] $name, [string] $exe, [string] $arguments) {
    Wait-Slot
    $info = [Diagnostics.ProcessStartInfo]::new($exe, $arguments)
    $info.WorkingDirectory = $repo
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $p = [Diagnostics.Process]::Start($info)
    if ($gameRuns) { try { $p.PriorityClass = 'Idle' } catch { } } # already ended
    $jobs.Add(@{ Name = $name; Process = $p; Out = $p.StandardOutput.ReadToEndAsync(); Err = $p.StandardError.ReadToEndAsync() })
}

$ps = '-NoProfile -ExecutionPolicy Bypass -File'
if ($Filter) {
    Add-Job 'properties and rules' $lua "tools\tests\props\run.lua `"$Filter`""
} else {
    foreach ($f in Get-ChildItem "$tests\props\*_props.lua") { Add-Job $f.Name $lua "tools\tests\props\run.lua $($f.Name)" }
    foreach ($f in Get-ChildItem "$tests\props\*.props.ps1") { Add-Job $f.Name 'powershell' "$ps `"$($f.FullName)`"" }
    foreach ($f in Get-ChildItem "$tests\*_test.lua") { Add-Job $f.Name $lua "tools\tests\$($f.Name)" }
    Add-Job 'Check-Lua.ps1' 'powershell' "$ps `"$PSScriptRoot\Check-Lua.ps1`""
}

$failed = 0
foreach ($j in $jobs) {
    $j.Process.WaitForExit()
    if ($j.Process.ExitCode -eq 0) { continue }
    $failed++
    Write-Host "FAILED $($j.Name)"
    Write-Host ($j.Out.Result + $j.Err.Result).TrimEnd()
}
Write-Host "$($jobs.Count) test files, $failed failed"
exit [int]($failed -gt 0)
