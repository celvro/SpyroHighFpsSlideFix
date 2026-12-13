<#
.SYNOPSIS
    Records the game window with OBS Studio: by hand (-Start/-Stop) or exactly one level replay (-Replay).

.DESCRIPTION
    OBS is driven over its websocket API (tools\Obs.ps1) with a profile and scene collection of its own,
    "SpyroClips" (window capture of the game, the game's audio, NVENC, 1080p60, mkv), made on first use; the
    user's own profile and scenes are switched back afterwards and never edited. An OBS this script started
    is closed again when the clip is done. docs\video.md has the setup (the websocket server must be on once).

    -Replay plays one take through the probe (`replay take=<id> cap=<fps> record=1`). The probe marks the
    frame the take starts playing (replay time 0, after the level reload and settle) and the frame it ends
    in record_marks.txt; this script reads OBS's recording time at each mark and cuts the raw recording to
    that span with ffmpeg, so the clip is the replayed part only. Without ffmpeg the raw mkv is kept and
    the span is in the metadata.

    Every clip gets <clip>.json: take, cap, the frame rate the run reached (frames / game time, from the
    probe), the span cut, OBS's settings, and with -Baseline the recording's frame-time cost.

    Recording costs frame time on the same GPU and CPU (window capture, compositing, NVENC): a clip's own
    frame rate is not the game's. -Baseline plays the replay once more without OBS first and puts both
    frame rates in the metadata.

.PARAMETER Start
    Start recording now (paired with -Stop). -Out names the clip.

.PARAMETER Stop
    Stop the recording -Start began, and write the clip to the -Out given at -Start.

.PARAMETER Replay
    Record one replay of -Take at -Cap: start OBS, replay, cut to the marks, stop.

.PARAMETER Out
    The clip's path (always written as .mp4). Default build\video\<take>_cap<cap>_<stamp>.mp4.
    Under the game test coordinator a relative -Out goes in the test's done folder
    (build\gametest\done\<id>\), next to its result.

.PARAMETER ClipHeight
    Deliverable size, -ClipFps and -Crf: 480 lines, 30 FPS, x264 CRF 30, no audio by default (docs\video.md,
    "Size"). OBS records 1280x720 at 60 FPS; that raw file is deleted unless -KeepRaw.

.PARAMETER NoSheet
    Skip the contact sheet (<clip>.sheet.jpg, tools\Make-ContactSheet.ps1) written beside every clip.

.PARAMETER Label
    A note for the metadata ("FIX_STEP_UP off", ...); tools\Make-SideBySide.ps1 prints it on the clip.

.PARAMETER Baseline
    With -Replay: play the take once without recording first, and record both frame rates.

.EXAMPLE
    .\tools\Record-Clip.ps1 -Replay -Take LS224_20261212_210309 -Cap 320 -Out ramp_320.mp4 -Label 'fix on' -Baseline

.EXAMPLE
    .\tools\Record-Clip.ps1 -Start -Out build\video\by_hand.mp4
    .\tools\Record-Clip.ps1 -Stop
#>
[CmdletBinding(DefaultParameterSetName = 'Replay')]
param(
    [Parameter(ParameterSetName = 'Start', Mandatory)] [switch] $Start,
    [Parameter(ParameterSetName = 'Stop', Mandatory)] [switch] $Stop,
    [Parameter(ParameterSetName = 'Replay', Mandatory)] [switch] $Replay,
    [Parameter(ParameterSetName = 'Replay', Mandatory)] [string] $Take,
    [Parameter(ParameterSetName = 'Replay', Mandatory)] [int] $Cap,
    [Parameter(ParameterSetName = 'Replay')] [switch] $Baseline,
    [Parameter(ParameterSetName = 'Replay')] [int] $Timeout = 600,
    [Parameter(ParameterSetName = 'Start')] [Parameter(ParameterSetName = 'Replay')] [string] $Out,
    [Parameter(ParameterSetName = 'Start')] [Parameter(ParameterSetName = 'Replay')] [string] $Label = '',
    [int] $Fps = 60,
    [int] $ClipHeight = 480,
    [int] $ClipFps = 30,
    [int] $Crf = 30,
    [switch] $NoSheet,
    [switch] $KeepRaw
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"
. "$PSScriptRoot\GameTest.ps1"
. "$PSScriptRoot\Obs.ps1"

$videoDir = Join-Path $BuildDir 'video'
$rawDir = Join-Path $videoDir 'raw'
$stateFile = Join-Path $videoDir 'recording.json'
$marksFile = Join-Path $ProbeDir 'record_marks.txt'
$noBom = [Text.UTF8Encoding]::new($false)

function Resolve-ClipPath([string] $path, [string] $default) {
    if (-not $path) { $path = $default }
    if (-not [IO.Path]::IsPathRooted($path)) {
        $base = if ($env:SPYRO_GAMETEST_ID -and -not ($path -match '[\\/]')) { Join-Path (Get-GameTestPath 'done') $env:SPYRO_GAMETEST_ID } else { $PWD.Path }
        $path = Join-Path $base $path
    }
    if (-not [IO.Path]::GetExtension($path)) { $path += '.mp4' }
    New-Item -ItemType Directory -Force (Split-Path $path) | Out-Null
    return [IO.Path]::GetFullPath($path)
}

# OBS's recording time in seconds (outputDuration counts the frames handed to the encoder).
function Get-RecordSeconds($ws) { [double](Invoke-Obs $ws 'GetRecordStatus').outputDuration / 1000.0 }

function Start-ClipRecording([string] $outPath) {
    # Every game copy's window has the same title, class and exe, so OBS could capture any of them: record
    # only with one game running (a coordinator test requested with -Exclusive, docs/multicopy.md).
    $games = @(Get-Process ($ObsGameExe -replace '\.exe$') -ErrorAction SilentlyContinue)
    if ($games.Count -gt 1) { throw "$($games.Count) games are running and OBS cannot tell their windows apart; request the test with -Exclusive" }
    $launched = Start-ObsIfNeeded
    $ws = Connect-Obs
    try {
        $status = Invoke-Obs $ws 'GetRecordStatus'
        if ($status.outputActive) { throw 'OBS is already recording; not touching it' }
        $canvas = Get-ObsCanvasSize 720 # the game window's aspect: no bars in the clip or its sheet
        $before = Use-ObsClips $ws $rawDir $Fps $canvas.width $canvas.height
        Start-Sleep -Milliseconds 500 # the window capture's first frames after a collection switch are black
        Invoke-Obs $ws 'StartRecord' | Out-Null
        $deadline = (Get-Date).AddSeconds(10)
        while (-not (Invoke-Obs $ws 'GetRecordStatus').outputActive) {
            if ((Get-Date) -gt $deadline) { throw 'OBS did not start recording within 10 s' }
            Start-Sleep -Milliseconds 50
        }
        $video = Invoke-Obs $ws 'GetVideoSettings'
        return [ordered]@{ ws = $ws; out = $outPath; launched = $launched; before = $before
            obs = [ordered]@{ version = (Invoke-Obs $ws 'GetVersion').obsVersion; encoder = 'nvenc (simple output, HQ)'
                capture = 'window_capture, Windows Graphics Capture'; width = $video.outputWidth; height = $video.outputHeight
                fps = [double]$video.fpsNumerator / $video.fpsDenominator } }
    } catch {
        # Put the user's profile back and close an OBS we started (a failed start leaves a modal dialog in it).
        $err = $_
        try { if ($before) { Restore-ObsUser $ws $before } } catch { }
        Disconnect-Obs $ws
        if ($launched) { Get-Process obs64 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue }
        throw $err
    }
}

# Stops OBS's recording, restores the user's profile, closes an OBS we started. Returns the raw file.
function Stop-ClipRecording($rec) {
    $ws = $rec.ws
    $raw = $null
    try {
        $res = Invoke-Obs $ws 'StopRecord' -AllowFail
        if ($res) { $raw = $res.outputPath }
        $deadline = (Get-Date).AddSeconds(15)
        while ((Invoke-Obs $ws 'GetRecordStatus').outputActive -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 100 }
        Restore-ObsUser $ws $rec.before
    } finally { Disconnect-Obs $ws }
    if ($rec.launched -and -not (Stop-ObsGracefully)) { Write-Warning 'OBS did not close; it is still running' }
    if (-not $raw) { $raw = Get-ChildItem $rawDir -Filter '*.mkv' | Sort-Object LastWriteTime -Descending | Select-Object -First 1 -ExpandProperty FullName }
    # The muxer may still hold the file for a moment after the output stops.
    for ($i = 0; $i -lt 50; $i++) { try { [IO.File]::Open($raw, 'Open', 'Read', 'None').Dispose(); break } catch { Start-Sleep -Milliseconds 100 } }
    return $raw
}

# The raw recording to the deliverable clip: cut to [from, from + length] (re-encoded, so the cut is frame
# exact), small (-ClipHeight lines, -ClipFps, H.264 at -Crf, no audio: a few hundred KB for a 10 s replay),
# plus a contact sheet (tools\Make-ContactSheet.ps1). The raw recording is deleted unless -KeepRaw.
function Write-Clip([string] $raw, [string] $outPath, $from, $length) {
    $ffmpeg = Find-Ffmpeg
    if (-not $ffmpeg) {
        $keep = [IO.Path]::ChangeExtension($outPath, '.mkv')
        Move-Item -LiteralPath $raw -Destination $keep -Force
        return @{ path = $keep; cut = $false; note = 'no ffmpeg: the raw recording, uncut; the replayed span is in the metadata' }
    }
    $outPath = [IO.Path]::ChangeExtension($outPath, '.mp4')
    $ffArgs = @('-hide_banner', '-loglevel', 'error', '-y')
    if ($null -ne $from) { $ffArgs += @('-ss', ('{0:0.###}' -f $from)) }
    $ffArgs += @('-i', $raw)
    if ($null -ne $length) { $ffArgs += @('-t', ('{0:0.###}' -f $length)) }
    $ffArgs += @('-vf', "scale=-2:${ClipHeight}:flags=lanczos,fps=$ClipFps", '-c:v', 'libx264', '-preset', 'slow',
        '-crf', "$Crf", '-pix_fmt', 'yuv420p', '-an', '-movflags', '+faststart', $outPath)
    & $ffmpeg @ffArgs
    if ($LASTEXITCODE -ne 0) { throw "ffmpeg failed ($LASTEXITCODE) writing $outPath from $raw" }
    if ($KeepRaw) { Move-Item -LiteralPath $raw -Destination ([IO.Path]::ChangeExtension($outPath, '.raw.mkv')) -Force }
    else { Remove-Item -LiteralPath $raw -Force }
    $sheet = $null
    if (-not $NoSheet) {
        $sheet = & "$PSScriptRoot\Make-ContactSheet.ps1" -Clip $outPath -Quiet
    }
    return @{ path = $outPath; cut = ($null -ne $from); bytes = (Get-Item -LiteralPath $outPath).Length; sheet = $sheet }
}

function Write-Meta([string] $clip, $meta) {
    [IO.File]::WriteAllText("$clip.json", ($meta | ConvertTo-Json -Depth 6), $noBom)
}

# The probe's marks: { start = @{take, cap, trace}, end = @{take, cap, reason, elapsed, frames} }.
function Read-Marks {
    $marks = @{}
    if (-not (Test-Path -LiteralPath $marksFile)) { return $marks }
    try {
        $fs = [IO.File]::Open($marksFile, 'Open', 'Read', 'ReadWrite')
        try { $text = ([IO.StreamReader]::new($fs, $noBom)).ReadToEnd() } finally { $fs.Dispose() }
    } catch { return $marks }
    foreach ($line in ($text -split "`r?`n")) {
        $parts = $line.Split("`t")
        if ($parts[0] -notin 'start', 'end') { continue }
        $fields = @{}
        foreach ($p in $parts[1..($parts.Count - 1)]) { if ($p -match '^([^=]+)=(.*)$') { $fields[$Matches[1]] = $Matches[2] } }
        $marks[$parts[0]] = $fields
    }
    return $marks
}

# One replay through the probe (Invoke-Probe in a job, so this thread can watch the marks). With $ws the
# marks are timed against OBS's recording clock. Returns the marks, OBS times and the probe's answer.
function Invoke-MarkedReplay($ws) {
    [IO.File]::WriteAllText($marksFile, '', $noBom)
    $command = "replay take=$Take cap=$Cap record=1"
    $job = Start-Job -ScriptBlock {
        param($root, $command, $timeout)
        Set-Location $root
        $text = & "$root\tools\Invoke-Probe.ps1" $command -Timeout $timeout 2>&1 | Out-String
        [pscustomobject]@{ code = $LASTEXITCODE; text = $text.Trim() }
    } -ArgumentList $RepoRoot, $command, $Timeout
    $times = @{}
    $deadline = (Get-Date).AddSeconds($Timeout + 30)
    try {
        while ($true) {
            $marks = Read-Marks
            if ($ws) {
                if ($marks.start -and -not $times.ContainsKey('start')) { $times.start = Get-RecordSeconds $ws }
                if ($marks.end -and -not $times.ContainsKey('end')) { $times.end = Get-RecordSeconds $ws }
            }
            if ($job.State -ne 'Running') { break }
            if ((Get-Date) -gt $deadline) { throw "the replay did not finish within $Timeout s" }
            Start-Sleep -Milliseconds 5
        }
        $answer = Receive-Job $job -Wait | Select-Object -Last 1
    } finally { Remove-Job $job -Force -ErrorAction SilentlyContinue }
    $marks = Read-Marks
    $result = [ordered]@{ marks = $marks; times = $times; answer = $answer.text; ok = ($answer.code -eq 0) }
    if ($marks.end -and [double]$marks.end.elapsed -gt 0) {
        $result.fps = [math]::Round([double]$marks.end.frames / [double]$marks.end.elapsed, 1)
        $result.frameMs = [math]::Round(1000.0 * [double]$marks.end.elapsed / [double]$marks.end.frames, 3)
    }
    return $result
}

New-Item -ItemType Directory -Force $rawDir | Out-Null

if ($Start) {
    if (Test-Path -LiteralPath $stateFile) { throw "A clip is already being recorded ($stateFile); -Stop it first" }
    $outPath = Resolve-ClipPath $Out (Join-Path $videoDir ("clip_{0}.mp4" -f (Get-Date -Format 'yyyyMMdd_HHmmss')))
    $rec = Start-ClipRecording $outPath
    Disconnect-Obs $rec.ws
    $rec.Remove('ws')
    $rec.label = $Label
    $rec.started = (Get-Date).ToString('o')
    [IO.File]::WriteAllText($stateFile, ($rec | ConvertTo-Json -Depth 6), $noBom)
    Write-Output "recording to $outPath (-Stop ends it)"
    exit 0
}

if ($Stop) {
    if (-not (Test-Path -LiteralPath $stateFile)) { throw 'No clip is being recorded (no -Start)' }
    $saved = Get-Content -LiteralPath $stateFile -Raw | ConvertFrom-Json
    $rec = @{ ws = (Connect-Obs); launched = $saved.launched
        before = @{ profile = $saved.before.profile; collection = $saved.before.collection } }
    $raw = Stop-ClipRecording $rec
    Remove-Item -LiteralPath $stateFile
    $clip = Write-Clip $raw $saved.out $null $null
    Write-Meta $clip.path ([ordered]@{ kind = 'manual'; label = $saved.label; started = $saved.started
        stopped = (Get-Date).ToString('o'); obs = $saved.obs; note = $clip.note; bytes = $clip.bytes; sheet = $clip.sheet })
    Write-Output "clip: $($clip.path)"
    exit 0
}

# -Replay
$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$outPath = Resolve-ClipPath $Out (Join-Path $videoDir ("{0}_cap{1}_{2}.mp4" -f $Take, $Cap, $stamp))
$meta = [ordered]@{ kind = 'replay'; take = $Take; cap = $Cap; label = $Label; recorded = (Get-Date).ToString('o') }

if ($Baseline) {
    if (Test-ObsRunning) { Write-Warning 'OBS is already running: the baseline includes whatever it is capturing' }
    Write-Output "baseline: replaying $Take at $Cap FPS without recording"
    $base = Invoke-MarkedReplay $null
    if (-not $base.ok) { throw "baseline replay failed: $($base.answer)" }
    $meta.baseline = [ordered]@{ fps = $base.fps; frameMs = $base.frameMs; obsRunning = (Test-ObsRunning); answer = $base.answer }
    Write-Output ("baseline: {0} FPS ({1} ms a frame)" -f $base.fps, $base.frameMs)
}

$rec = Start-ClipRecording $outPath
$run = $null
try { $run = Invoke-MarkedReplay $rec.ws }
finally { $raw = Stop-ClipRecording $rec }
if (-not $run.ok) { Write-Warning "the replay did not complete: $($run.answer)" }

$meta.obs = $rec.obs
$meta.fps = $run.fps
$meta.frameMs = $run.frameMs
$meta.trace = $run.marks.start.trace
$meta.reason = $run.marks.end.reason
$meta.gameSeconds = if ($run.marks.end) { [double]$run.marks.end.elapsed } else { $null }
$meta.frames = if ($run.marks.end) { [int]$run.marks.end.frames } else { $null }
$meta.probeAnswer = $run.answer
if ($meta.baseline -and $run.frameMs -and $meta.baseline.frameMs) {
    $meta.recordingCostMs = [math]::Round($run.frameMs - $meta.baseline.frameMs, 3)
}
$from, $length = $null, $null
if ($run.times.start -ne $null) {
    $from = $run.times.start
    if ($run.times.end -ne $null) { $length = $run.times.end - $run.times.start }
    $meta.span = [ordered]@{ fromSeconds = [math]::Round($from, 3); lengthSeconds = $(if ($length) { [math]::Round($length, 3) })
        note = 'OBS recording time when the probe marked replay time 0 and the end (polled every 5 ms; OBS counts whole output frames)' }
} else {
    Write-Warning 'no start mark seen: the clip is the whole recording'
}
$clip = Write-Clip $raw $outPath $from $length
if ($clip.note) { $meta.note = $clip.note }
$meta.cut = $clip.cut
$meta.bytes = $clip.bytes
$meta.sheet = $clip.sheet
$meta.encode = "${ClipHeight}p $ClipFps fps, x264 crf $Crf, no audio"
Write-Meta $clip.path $meta
Write-Output ("clip: {0}  ({1} FPS reached at cap {2}{3})" -f $clip.path, $run.fps, $Cap,
    $(if ($meta.recordingCostMs -ne $null) { ", recording cost {0} ms a frame against {1} FPS without" -f $meta.recordingCostMs, $meta.baseline.fps } else { '' }))
if (-not $run.ok) { exit 1 }
exit 0
