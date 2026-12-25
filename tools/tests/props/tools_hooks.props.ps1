# Rules of the hooks into other sessions' running tests (tools\TestHooks.ps1).
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Harness.ps1"

$all = 'Get-HookPath', 'Get-LogLevel', 'Select-LevelLines', 'Test-HookMatch', 'Test-MeasuringBeside', 'Restore-LostHooks', 'Read-NewLines', 'New-HookContext', 'Get-MatchingHooks', 'Complete-Hook', 'Undo-Hook', 'Stop-HookClip', 'Step-TestHooks', 'Complete-TestHooks'
$setup = {
    $tempDir = Join-Path ([IO.Path]::GetTempPath()) "hookprops_$PID"
    Remove-Item $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    $null = New-Item -ItemType Directory -Force "$tempDir\hooks"
    $GameDir = 'game'; $logFile = "$tempDir\UE4SS.log"
    $request = [pscustomobject]@{ id = '20261224_1_worker'; script = 'tools\tests\game\x.ps1'; exclusive = $false; highCap = $false; byHand = $false }
    function Get-GameTestPath($name) { Join-Path $tempDir $name }
    function Read-JsonObject($path) { Get-Content -LiteralPath $path -Raw | ConvertFrom-Json }
    function Write-JsonAtomic($path, $object) { [IO.File]::WriteAllText($path, ($object | ConvertTo-Json)) }
    function Get-GameTestCoordinator { }
    function Save-GameShot($out) { [IO.File]::WriteAllText($out, 'picture') }
    function Add-Hook($hook) { $hook.id = 'h'; Write-JsonAtomic "$tempDir\hooks\h.json" $hook }
    function Add-Lines([string[]] $lines) { [IO.File]::AppendAllText($logFile, (($lines -join "`r`n") + "`r`n")) }
    function Get-HookResult { $f = "$tempDir\hooks\done\h\result.json"; if (Test-Path $f) { Read-JsonObject $f } }
}

Property 'a log hook gets the lines of its level only, and those that match' -Script 'tools\TestHooks.ps1' -Functions $all -Cases 1 -Setup $setup -Check {
        Add-Lines 'early error', 'travel: arrived in LS101 after 3 s', 'one error', 'travel: loading LS102 (game index 1)', 'loading error', 'travel: arrived in LS102 after 3 s', 'two error', 'fine'
        Add-Hook @{ action = 'log'; level = 'LS101'; pattern = 'error' }
        Complete-TestHooks (New-HookContext $request $logFile)
        $got = (Get-Content (Get-HookResult).files[0]) -join '|'
        if ($got -ne 'one error') { throw "got '$got'" }
        if (Test-Path "$tempDir\hooks\h.json") { throw 'the hook would fire again' }
    } -Breaks @(
        @{ Old = "{ `$level = `$null }`n        elseif"; New = "{ }`n        elseif" }
        @{ Old = '(-not $pattern -or $line -match $pattern)'; New = '$true' })

Property 'a picture is taken once its level comes up, and the hook waits on when the level is left before it was due' -Script 'tools\TestHooks.ps1' -Functions $all -Cases 1 -Setup $setup -Check {
        $ctx = New-HookContext $request $logFile
        Add-Hook @{ action = 'shot'; level = 'LS102'; delay = 60 }
        Add-Lines 'travel: arrived in LS101 after 3 s'; Step-TestHooks $ctx
        if (-not (Test-Path "$tempDir\hooks\h.json")) { throw 'taken in another level' }
        Add-Lines 'resume: arrived after 32 s (now in LS102)'; Step-TestHooks $ctx
        if ($ctx.active.Count -ne 1 -or (Get-HookResult)) { throw 'not waiting for its delay' }
        Add-Lines 'travel: loading LS103 (game index 1)'; Step-TestHooks $ctx
        if (-not (Test-Path "$tempDir\hooks\h.json") -or $ctx.active.Count) { throw 'the hook was lost' }
        Add-Hook @{ action = 'shot'; level = 'LS103'; delay = 0 }
        Add-Lines 'travel: arrived in LS103 after 3 s'; Step-TestHooks $ctx
        if (-not (Get-HookResult).ok) { throw 'no picture' }
    } -Breaks @(
        @{ Old = '{ Undo-Hook $h }
            elseif'; New = '{ $h.over = $true }
            elseif' }
        @{ Old = '(-not $hook.level -or $hook.level -eq $level)'; New = '$true' })

Property 'a test that needs its framerate is filmed only when the hook asks for it' -Script 'tools\TestHooks.ps1' -Functions 'Test-HookMatch' -Cases 60 -Gen { param($r) @{ kind = $r.Next(0, 5); measuring = [bool] $r.Next(0, 2); action = 'video', 'shot', 'log' | Select-Object -Index $r.Next(0, 3) } } -Check {
        param($c)
        $test = [pscustomobject]@{ id = 'x'; script = 's'; exclusive = $c.kind -eq 1; highCap = $c.kind -eq 2; byHand = $c.kind -eq 3 }
        $got = Test-HookMatch ([pscustomobject]@{ action = $c.action; measuring = $c.measuring }) $test 'LS101' ($c.kind -eq 4)
        if ($got -ne ($c.action -ne 'video' -or $c.kind -eq 0 -or $c.measuring)) { throw "matched: $got" }
    } -Breaks @(
        @{ Old = '$request.exclusive -or $request.highCap -or'; New = '$request.exclusive -or' }
        @{ Old = '$request.byHand -or $measuringBeside'; New = '$request.byHand' })

Property 'swapping to another game leaves the level' -Script 'tools\TestHooks.ps1' -Functions 'Get-LogLevel' -Cases 1 -Check {
        $level = Get-LogLevel @('travel: arrived in LS102 after 3 s', 'gameswap: swapping to Spyro 2 through the title screen', 'title') $null
        if ($level) { throw "still in $level" }
    } -Breaks @{ Old = '|gameswap: (?:swapping to|left the level)'; New = '' }

Property 'a hook whose test''s process died waits again, and a live test keeps its own' -Script 'tools\TestHooks.ps1' -Functions $all -Cases 1 -Setup $setup -Check {
        $null = New-Item -ItemType Directory -Force "$tempDir\hooks\taken", "$tempDir\hooks\done\lost"
        [IO.File]::WriteAllText("$tempDir\hooks\taken\lost.999999.json", '{}'); [IO.File]::WriteAllText("$tempDir\hooks\taken\mine.$PID.json", '{}')
        Restore-LostHooks
        if (-not (Test-Path "$tempDir\hooks\lost.json") -or (Test-Path "$tempDir\hooks\done\lost")) { throw 'the lost hook did not come back' }
        if (Test-Path "$tempDir\hooks\mine.json") { throw 'a running test lost its hook' }
    } -Breaks @{ Old = 'if (Get-Process -Id $owner -ErrorAction SilentlyContinue) { continue }'; New = '' }

Property 'a hook that fails says so and leaves the test running' -Script 'tools\TestHooks.ps1' -Functions $all -Cases 1 -Setup $setup -Check {
        function Save-GameShot { throw 'no game window' }
        Add-Hook @{ action = 'shot'; delay = 0 }
        Step-TestHooks (New-HookContext $request $logFile)
        $res = Get-HookResult
        if ($res.ok -or $res.note -ne 'no game window') { throw "result: $($res | ConvertTo-Json -Compress)" }
    } -Breaks @{ Old = "} catch { Complete-Hook `$ctx `$h @() `"`$_`" }`n    }`n    `$ctx.active = @(`$ctx.active"; New = "} finally { }`n    }`n    `$ctx.active = @(`$ctx.active" }

Complete-Properties
