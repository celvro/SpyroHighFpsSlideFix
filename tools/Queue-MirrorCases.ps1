<#
.SYNOPSIS
    After a mirror-play session: queues the replay tests of its unknown cases with the coordinator
    (tools\tests\game\mirror_case.ps1). Never while the session is still being played.
.PARAMETER Session
    The session's folder (build\mirror\<stamp>), after tools\Watch-MirrorSession.ps1.
.PARAMETER WhatIf
    List what would be queued.
#>
param([Parameter(Mandatory = $true)] [string] $Session, [switch] $WhatIf, [switch] $Again)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"
. "$PSScriptRoot\GameTest.ps1"
$Session = (Resolve-Path -LiteralPath $Session).Path

$pidFile = Join-Path $Session 'watch.pid'
if ((Test-Path $pidFile) -and (Get-Process -Id ([int](Get-Content $pidFile)) -ErrorAction SilentlyContinue)) {
    throw 'The watcher is still running: the session is not over (watch.stop in its folder ends it).'
}
# A game nobody's coordinator started is being played.
if (-not $WhatIf -and (Get-GameProcesses) -and -not (Get-GameTestCoordinator)) { throw 'The game is running: queue when you have stopped playing.' }

$queued = 0
foreach ($f in Get-ChildItem -Path (Join-Path $Session 'cases\*\tests.json') -ErrorAction SilentlyContinue | Sort-Object FullName) {
    $dir = $f.DirectoryName
    $done = Join-Path $dir 'queued.txt'
    if ((Test-Path $done) -and -not $Again) { continue }
    $t = Get-Content -Raw -LiteralPath $f.FullName | ConvertFrom-Json
    foreach ($test in $t.tests) {
        $queued++
        if ($WhatIf) { Write-Output "$($f.Directory.Name): $($t.take) in $($t.level) at $($test.cap), fixes $($test.fixes)"; continue }
        $request = @{ Script = 'tools\tests\game\mirror_case.ps1'; Level = $t.level; Exclusive = $true; Main = $true; Async = $true
            Timeout = 600; Worker = "mirror-$($f.Directory.Name)"; Arguments = @('-Case', $dir, '-Cap', "$($test.cap)", '-Fixes', $test.fixes) }
        # A hit is filmed, fixes on: the clips and their side by side land in the case's clips\.
        if ($t.clip -and $test.fixes -eq 'on') { $request.Arguments += '-Clip' }
        if (@($test.fixOff).Count) { $request.FixOff = @($test.fixOff) }
        & "$PSScriptRoot\Request-GameTest.ps1" @request | ForEach-Object { Add-Content -LiteralPath $done -Value $_; Write-Output $_ }
    }
}
Write-Output "$queued test(s)$(if ($WhatIf) { ' would be' }) queued."
