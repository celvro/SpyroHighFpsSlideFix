# Usage: dot-source after Config.ps1, GameTest.ps1 and Recorder.ps1: hooks into other sessions' running tests (docs\gametest.md,
# "Looking into other tests"). tools\Watch-GameTest.ps1 adds one to build\gametest\hooks; the coordinator's child that runs a
# test serves it. They only read the log and film the window: nothing here may talk to the probe or fail the test.

function Get-HookPath([string] $name) { Join-Path (Get-GameTestPath 'hooks') $name }

# The level the log says the game is in after these lines; $null while one loads. $before: the level before them.
function Get-LogLevel([string[]] $lines, [string] $before) {
    $level = $before
    foreach ($line in $lines) {
        if (-not $line -or ($line.IndexOf('LS') -lt 0 -and $line.IndexOf('gameswap:') -lt 0)) { continue }
        if ($line -match 'travel: loading LS\d+|gameswap: (?:swapping to|left the level)') { $level = $null }
        elseif ($line -match '(?:travel: arrived in |\(now in | done: settled in | ok: level=)(LS\d+)') { $level = $Matches[1] }
    }
    return $level
}

# The lines written while the game was in $level (all of them without one) that match $pattern.
function Select-LevelLines([string[]] $lines, [string] $level, [string] $pattern) {
    $now = $null
    foreach ($line in $lines) {
        $now = Get-LogLevel @($line) $now
        if ((-not $level -or $now -eq $level) -and (-not $pattern -or $line -match $pattern)) { $line }
    }
}

# Filming costs frame time, so while a test here or in another slot measures it, only a hook that says so films.
function Test-HookMatch($hook, $request, [string] $level, [bool] $measuringBeside) {
    if ($hook.expires -and [datetime] $hook.expires -lt (Get-Date)) { return $false }
    if ($hook.test -and $request.id -notlike "*$($hook.test)*") { return $false }
    if ($hook.script -and "$($request.script)" -notlike "*$($hook.script)*") { return $false }
    if ($hook.action -eq 'video' -and -not $hook.measuring -and ($request.exclusive -or $request.highCap -or $request.byHand -or $measuringBeside)) { return $false }
    return (-not $hook.level -or $hook.level -eq $level)
}

function Read-NewLines($ctx) {
    try {
        $fs = [IO.File]::Open($ctx.log, 'Open', 'Read', 'ReadWrite, Delete')
        try {
            if ($fs.Length -lt $ctx.offset) { $ctx.offset = 0 }
            $null = $fs.Seek($ctx.offset, 'Begin')
            $text = [IO.StreamReader]::new($fs).ReadToEnd()
        } finally { $fs.Dispose() }
    } catch { return @() }
    # A line still being written waits for the next read.
    $end = $text.LastIndexOf("`n") + 1
    $ctx.offset += [Text.Encoding]::UTF8.GetByteCount($text.Substring(0, $end))
    if (-not $end) { return @() }
    return @($text.Substring(0, $end).TrimEnd("`r", "`n") -split "`r?`n")
}

function New-HookContext($request, [string] $log) { @{ request = $request; log = $log; offset = 0; level = $null; active = @() } }

function Test-MeasuringBeside($heartbeat, [string] $slot) {
    [bool] @($heartbeat.slots | Where-Object { $_ -and $_.name -ne $slot -and $_.phase -eq 'running' -and ($_.highCap -or $_.byHand) }).Count
}

# A hook whose test's process is gone without an answer waits for the next test. Called by the coordinator itself.
function Restore-LostHooks {
    foreach ($f in @(Get-ChildItem (Get-HookPath 'taken') -Filter *.json -File -ErrorAction SilentlyContinue)) {
        $id, $owner = $f.BaseName -split '\.'
        if (Get-Process -Id $owner -ErrorAction SilentlyContinue) { continue }
        Remove-Item -LiteralPath (Join-Path (Get-HookPath 'done') $id) -Recurse -Force -ErrorAction SilentlyContinue
        Move-Item -LiteralPath $f.FullName (Join-Path (Get-GameTestPath 'hooks') "$id.json") -ErrorAction SilentlyContinue
    }
}

# Renaming is the claim: of two tests that see a hook, one gets it. The claimed name carries the process id.
function Get-MatchingHooks($ctx, [string[]] $actions, [string] $level) {
    $files = @(Get-ChildItem (Get-GameTestPath 'hooks') -Filter *.json -File -ErrorAction SilentlyContinue)
    if (-not $files) { return }
    $beside = Test-MeasuringBeside (Get-GameTestCoordinator) $env:SPYRO_GAMETEST_SLOT
    foreach ($f in $files) {
        $hook = Read-JsonObject $f.FullName
        if (-not $hook -or $hook.action -notin $actions -or -not (Test-HookMatch $hook $ctx.request $level $beside)) { continue }
        $taken = Join-Path (Get-HookPath 'taken') "$($f.BaseName).$PID.json"
        try { $null = New-Item -ItemType Directory -Force (Split-Path $taken); Move-Item -LiteralPath $f.FullName $taken -ErrorAction Stop } catch { continue }
        $dir = Join-Path (Get-HookPath 'done') $hook.id
        $null = New-Item -ItemType Directory -Force $dir
        @{ hook = $hook; taken = $taken; dir = $dir; level = $level; due = (Get-Date).AddSeconds([double] $hook.delay); rec = $null; until = $null; note = $null }
    }
}

function Complete-Hook($ctx, $h, [string[]] $files, [string] $note) {
    Write-JsonAtomic (Join-Path $h.dir 'result.json') ([ordered]@{ id = $h.hook.id; ok = -not $note; note = $note; test = $ctx.request.id
        script = $ctx.request.script; level = $h.level; gameDir = $GameDir; files = @($files); at = (Get-Date -Format o) })
    Remove-Item -LiteralPath $h.taken -ErrorAction SilentlyContinue
    $h.over = $true
}

function Undo-Hook($h) {
    Remove-Item -LiteralPath $h.dir -Recurse -Force -ErrorAction SilentlyContinue
    Move-Item -LiteralPath $h.taken (Join-Path (Get-GameTestPath 'hooks') "$($h.hook.id).json") -ErrorAction SilentlyContinue
    $h.over = $true
}

function Stop-HookClip($h) {
    if ($h.until) { return }
    $h.until = Get-RecorderSeconds $h.rec
    try { Stop-Recorder $h.rec } catch { $h.note = "$_" }
}

# Every couple of seconds while the test's script runs.
function Step-TestHooks($ctx) {
    $ctx.level = Get-LogLevel (Read-NewLines $ctx) $ctx.level
    $ctx.active += @(Get-MatchingHooks $ctx @('shot', 'video') $ctx.level)
    foreach ($h in $ctx.active) {
        try {
            if ($h.rec) {
                if ((Get-RecorderSeconds $h.rec) -ge $h.from + $h.hook.seconds) { Stop-HookClip $h }
            } elseif ($h.hook.level -and $ctx.level -ne $h.level) { Undo-Hook $h }
            elseif ((Get-Date) -ge $h.due) {
                if ($h.hook.action -eq 'shot') {
                    $shot = Join-Path $h.dir 'shot.jpg'
                    Save-GameShot $shot
                    Complete-Hook $ctx $h @($shot)
                } else {
                    $h.rec = Start-Recorder (Join-Path $h.dir 'raw.mkv')
                    $h.from = Get-RecorderSeconds $h.rec
                }
            }
        } catch { Complete-Hook $ctx $h @() "$_" }
    }
    $ctx.active = @($ctx.active | Where-Object { -not $_.over })
}

# Once the script has ended: the encoding waits until here so it costs the test nothing.
function Complete-TestHooks($ctx) {
    foreach ($h in $ctx.active) {
        try {
            if (-not $h.rec) { Undo-Hook $h; continue }
            Stop-HookClip $h
            $clip = Join-Path $h.dir 'clip.mp4'
            # ffmpeg inherits the priority: other slots' tests go first.
            $me = Get-Process -Id $PID; $was = $me.PriorityClass
            try { $me.PriorityClass = 'Idle'; Export-ClipSpan $h.rec.raw $clip $h.from ([math]::Min($h.until, $h.from + $h.hook.seconds)) 480 30 30 }
            finally { $me.PriorityClass = $was }
            Remove-Item -LiteralPath $h.rec.raw -ErrorAction SilentlyContinue
            $label = "$($h.level) $([IO.Path]::GetFileNameWithoutExtension("$($ctx.request.script)"))".Trim()
            $null = & "$PSScriptRoot\Make-ContactSheet.ps1" -Clip $clip -Label $label -Quiet
            Complete-Hook $ctx $h @($clip, (Join-Path $h.dir 'clip.sheet.jpg')) $h.note
        } catch { Complete-Hook $ctx $h @() "$($h.note) $_".Trim() }
    }
    $ctx.active = @()
    if (-not @(Get-ChildItem (Get-GameTestPath 'hooks') -Filter *.json -File -ErrorAction SilentlyContinue)) { return }
    $ctx.offset = 0
    $lines = @(Read-NewLines $ctx)
    $now = $null
    $levels = @(foreach ($line in $lines -match 'LS\d|gameswap:') { $was = $now; $now = Get-LogLevel @($line) $now; if ($now -and $now -ne $was) { $now } }) | Select-Object -Unique
    foreach ($level in @($levels) + @('')) {
        foreach ($h in @(Get-MatchingHooks $ctx @('log') $level)) {
            try {
                $file = Join-Path $h.dir 'log.txt'
                [IO.File]::WriteAllLines($file, [string[]] @(Select-LevelLines $lines $h.hook.level $h.hook.pattern))
                Complete-Hook $ctx $h @($file)
            } catch { Complete-Hook $ctx $h @() "$_" }
        }
    }
}
