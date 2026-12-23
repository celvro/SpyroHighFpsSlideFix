<#
.SYNOPSIS
    Game-test script: holds the main game for picture taking and runs the .ps1 steps dropped in -Steps (docs/nexus-page/README.md).
    Queue: .\tools\Request-GameTest.ps1 -Script tools\tests\game\gallery_session.ps1 -Level LS102 -Exclusive -Main -Timeout 420 -Async
.DESCRIPTION
    Each step runs in this scope (P = probe command, Lua = eval, Shot = screenshot) and is renamed to .done; its output
    goes to <step>.txt. A file named stop, or -Idle seconds without a step, ends the session.
#>
param([string] $Steps = '', [int] $Idle = 60, [int] $Max = 400)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
. (Join-Path $root 'tools\Config.ps1')
$probe = Join-Path $root 'tools\Invoke-Probe.ps1'
if (-not $Steps) { $Steps = Join-Path (Split-Path (git -C $root rev-parse --path-format=absolute --git-common-dir)) 'build\gallery\steps' }
New-Item -ItemType Directory -Force $Steps | Out-Null
Remove-Item (Join-Path $Steps 'stop') -ErrorAction SilentlyContinue

function P([string] $command, [double] $timeout = 30) { (& $probe $command -Timeout $timeout -Quiet 2>&1 | Out-String).Trim() }
function Lua([string] $code, [double] $timeout = 30) { P ("eval " + ($code -replace '\s*\r?\n\s*', ' ')) $timeout }

Write-Host (P "wait $Max taking pictures")
Write-Host (P 'state')
Set-Content (Join-Path $Steps 'ready') (Get-Date -Format o)
$clock = [Diagnostics.Stopwatch]::StartNew(); $last = 0
try {
    while ($clock.Elapsed.TotalSeconds -lt $Max -and $clock.Elapsed.TotalSeconds - $last -lt $Idle) {
        if (Test-Path (Join-Path $Steps 'stop')) { break }
        $step = Get-ChildItem $Steps -Filter *.ps1 | Sort-Object Name | Select-Object -First 1
        if (-not $step) { Start-Sleep -Milliseconds 200; continue }
        $text = try { . $step.FullName *>&1 | Out-String } catch { "ERROR $_`n$($_.ScriptStackTrace)" }
        $text | Set-Content -Encoding utf8 (Join-Path $Steps "$($step.BaseName).tmp")
        Move-Item $step.FullName (Join-Path $Steps "$($step.BaseName).done") -Force
        Move-Item (Join-Path $Steps "$($step.BaseName).tmp") (Join-Path $Steps "$($step.BaseName).txt") -Force
        $last = $clock.Elapsed.TotalSeconds
    }
} finally { Remove-Item (Join-Path $Steps 'ready') -ErrorAction SilentlyContinue }
exit 0
