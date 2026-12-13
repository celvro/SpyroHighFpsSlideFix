# OBS Studio over its websocket API (obs-websocket 5, built into OBS 28+), for tools\Record-Clip.ps1.
# Dot-source it: . "$PSScriptRoot\Obs.ps1". docs\video.md has the setup and the reasons.
#
# The clips use a profile and a scene collection of their own (both "SpyroClips"), made here on first use
# through the API, so the user's own OBS profile and scenes are never edited: Use-ObsClips switches to them
# for a clip and Restore-ObsUser switches back. The websocket password is the one in OBS's global.ini.

$ObsDir = if ($env:SPYRO_OBS_DIR) { $env:SPYRO_OBS_DIR } else { 'C:\Program Files\obs-studio' }
$ObsExe = Join-Path $ObsDir 'bin\64bit\obs64.exe'
$ObsClipsName = 'SpyroClips'
$ObsGameExe = 'Spyro-Win64-Shipping.exe'

function Get-ObsWebSocketConfig {
    $ini = Join-Path $env:APPDATA 'obs-studio\global.ini'
    $cfg = @{ Enabled = $false; Port = 4455; Password = $null; Auth = $true }
    if (-not (Test-Path -LiteralPath $ini)) { return $cfg }
    $section = ''
    foreach ($line in [IO.File]::ReadAllLines($ini)) {
        $line = $line.TrimStart([char]0xFEFF)
        if ($line -match '^\[(.+)\]$') { $section = $Matches[1]; continue }
        if ($section -ne 'OBSWebSocket' -or $line -notmatch '^([^=]+)=(.*)$') { continue }
        switch ($Matches[1]) {
            'ServerEnabled' { $cfg.Enabled = $Matches[2] -eq 'true' }
            'ServerPort' { $cfg.Port = [int]$Matches[2] }
            'ServerPassword' { $cfg.Password = $Matches[2] }
            'AuthRequired' { $cfg.Auth = $Matches[2] -eq 'true' }
        }
    }
    return $cfg
}

function Get-Sha256Base64([string] $text) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { [Convert]::ToBase64String($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($text))) } finally { $sha.Dispose() }
}

function Receive-ObsMessage($ws, [int] $timeoutMs = 10000) {
    $buffer = New-Object byte[] 65536
    $ms = New-Object IO.MemoryStream
    $cts = New-Object Threading.CancellationTokenSource $timeoutMs
    try {
        do {
            $seg = New-Object 'ArraySegment[byte]' (, $buffer)
            $task = $ws.ReceiveAsync($seg, $cts.Token)
            try { $task.Wait() } catch { throw "OBS websocket: no message within $timeoutMs ms" }
            $res = $task.Result
            if ($res.MessageType -eq [Net.WebSockets.WebSocketMessageType]::Close) {
                throw "OBS websocket closed: $($res.CloseStatus) $($ws.CloseStatusDescription)"
            }
            $ms.Write($buffer, 0, $res.Count)
        } while (-not $res.EndOfMessage)
        return [Text.Encoding]::UTF8.GetString($ms.ToArray()) | ConvertFrom-Json
    } finally { $cts.Dispose(); $ms.Dispose() }
}

function Send-ObsMessage($ws, $message) {
    $json = $message | ConvertTo-Json -Depth 12 -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)
    $seg = New-Object 'ArraySegment[byte]' (, $bytes)
    $ws.SendAsync($seg, [Net.WebSockets.WebSocketMessageType]::Text, $true, [Threading.CancellationToken]::None).Wait()
}

# Connects and identifies; returns the socket, or throws with what to do.
function Connect-Obs([int] $timeoutMs = 3000) {
    $cfg = Get-ObsWebSocketConfig
    $ws = New-Object Net.WebSockets.ClientWebSocket
    $cts = New-Object Threading.CancellationTokenSource $timeoutMs
    try { $ws.ConnectAsync([Uri]"ws://127.0.0.1:$($cfg.Port)", $cts.Token).Wait() }
    catch {
        $ws.Dispose()
        $why = if (-not $cfg.Enabled) { "the websocket server is off in OBS (Tools > WebSocket Server Settings; docs\video.md)" } else { 'is OBS running?' }
        throw "OBS websocket: cannot connect to port $($cfg.Port): $why"
    } finally { $cts.Dispose() }
    $hello = Receive-ObsMessage $ws
    $identify = @{ rpcVersion = 1; eventSubscriptions = 0 }
    if ($hello.d.authentication) {
        if (-not $cfg.Password) { throw 'OBS websocket wants a password and global.ini has none' }
        $secret = Get-Sha256Base64 ($cfg.Password + $hello.d.authentication.salt)
        $identify.authentication = Get-Sha256Base64 ($secret + $hello.d.authentication.challenge)
    }
    Send-ObsMessage $ws @{ op = 1; d = $identify }
    $reply = Receive-ObsMessage $ws
    if ($reply.op -ne 2) { throw "OBS websocket: identify failed (op $($reply.op))" }
    return $ws
}

function Disconnect-Obs($ws) {
    if (-not $ws) { return }
    try { $ws.CloseAsync([Net.WebSockets.WebSocketCloseStatus]::NormalClosure, 'bye', [Threading.CancellationToken]::None).Wait(2000) | Out-Null } catch { }
    $ws.Dispose()
}

# One request; returns responseData. Throws on a failed request unless -AllowFail (then returns $null).
# Code 207 (NotReady) is retried for up to 20 s: a freshly started OBS answers its websocket before it has
# loaded its profile and scenes.
function Invoke-Obs($ws, [string] $type, $data = $null, [switch] $AllowFail, [int] $timeoutMs = 15000) {
    $readyBy = (Get-Date).AddSeconds(20)
    :retry while ($true) {
    $id = [guid]::NewGuid().ToString('n')
    $d = @{ requestType = $type; requestId = $id }
    if ($null -ne $data) { $d.requestData = $data }
    Send-ObsMessage $ws @{ op = 6; d = $d }
    while ($true) {
        $msg = Receive-ObsMessage $ws $timeoutMs
        if ($msg.op -ne 7 -or $msg.d.requestId -ne $id) { continue }
        if (-not $msg.d.requestStatus.result) {
            if ($msg.d.requestStatus.code -eq 207 -and (Get-Date) -lt $readyBy) { Start-Sleep -Milliseconds 250; continue retry }
            if ($AllowFail) { return $null }
            throw "OBS $type failed: $($msg.d.requestStatus.code) $($msg.d.requestStatus.comment)"
        }
        return $msg.d.responseData
    }
  }
}

function Test-ObsRunning { [bool](Get-Process obs64 -ErrorAction SilentlyContinue) }

# Starts OBS (in the tray, without the update check or the crash prompt) and waits for the websocket.
# Returns $true when this call started it. OBS must start in its own folder to find its data.
function Start-ObsIfNeeded([int] $waitSeconds = 30) {
    if (Test-ObsRunning) { return $false }
    if (-not (Test-Path -LiteralPath $ObsExe)) { throw "OBS not found: $ObsExe (set `$env:SPYRO_OBS_DIR)" }
    if (-not (Get-ObsWebSocketConfig).Enabled) {
        throw "OBS's websocket server is off: turn it on once (docs\video.md, 'Setup')"
    }
    Start-Process -FilePath $ObsExe -WorkingDirectory (Split-Path $ObsExe) `
        -ArgumentList '--minimize-to-tray', '--disable-updater', '--disable-shutdown-check', '--multi' | Out-Null
    $deadline = (Get-Date).AddSeconds($waitSeconds)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 500
        try { $ws = Connect-Obs 1000; Disconnect-Obs $ws; return $true } catch { }
    }
    throw "OBS started but its websocket did not answer within $waitSeconds s"
}

function Initialize-ObsWin {
    if (-not ('ObsWin' -as [type])) {
        Add-Type -Namespace '' -Name ObsWin -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr lParam);
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
[DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hWnd, uint msg, IntPtr w, IntPtr l);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr hWnd, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, System.Text.StringBuilder s, int n);
[DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr hWnd, [Out] int[] rect);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
'@
    }
}

# Closes an OBS this tooling started: a window close (WM_CLOSE) lets it save and exit cleanly. A tray-only
# OBS has no main window handle, so its windows are looked up by process.
function Stop-ObsGracefully([int] $waitSeconds = 20) {
    $p = Get-Process obs64 -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $p) { return $true }
    Initialize-ObsWin
    $target = [uint32]$p.Id
    $found = New-Object Collections.Generic.List[IntPtr]
    [ObsWin]::EnumWindows({ param($h, $l)
            $wpid = [uint32]0
            [void][ObsWin]::GetWindowThreadProcessId($h, [ref]$wpid)
            if ($wpid -eq $target) {
                $t = New-Object Text.StringBuilder 256
                [void][ObsWin]::GetWindowText($h, $t, 256)
                if ($t.ToString() -like 'OBS *') { $found.Add($h) }
            }
            return $true }, [IntPtr]::Zero) | Out-Null
    foreach ($h in $found) { [void][ObsWin]::PostMessage($h, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) } # WM_CLOSE
    if (-not $p.WaitForExit($waitSeconds * 1000)) { return $false }
    return $true
}

# The game's own window in this slot's game: class UnrealWindow, not MainWindowTitle, which can be UE4SS's
# console (with the console's title in the spec OBS's match ties between the two windows and may capture the
# console). Returns { title, width, height } (client area) or $null.
function Find-ObsGameWindow {
    $p = Get-GameProcesses @($ObsGameExe -replace '\.exe$') | Select-Object -First 1
    if (-not $p) { return $null }
    Initialize-ObsWin
    $target = [uint32]$p.Id
    $hits = New-Object Collections.Generic.List[object]
    [ObsWin]::EnumWindows({ param($h, $l)
            $wpid = [uint32]0
            [void][ObsWin]::GetWindowThreadProcessId($h, [ref]$wpid)
            if ($wpid -eq $target -and [ObsWin]::IsWindowVisible($h)) {
                $c = New-Object Text.StringBuilder 256
                [void][ObsWin]::GetClassName($h, $c, 256)
                if ($c.ToString() -eq 'UnrealWindow') {
                    $t = New-Object Text.StringBuilder 256
                    [void][ObsWin]::GetWindowText($h, $t, 256)
                    $r = New-Object int[] 4
                    [void][ObsWin]::GetClientRect($h, $r)
                    if ($t.Length) { $hits.Add([pscustomobject]@{ title = $t.ToString(); width = $r[2] - $r[0]; height = $r[3] - $r[1] }) }
                }
            }
            return $true }, [IntPtr]::Zero) | Out-Null
    if ($hits.Count) { return $hits[0] }
    return $null
}

# The window-capture source's window string, "title:class:exe" with ':' in a part written as '#3A'.
function Get-ObsGameWindowSpec {
    $title = 'Spyro Reignited Trilogy'
    $win = Find-ObsGameWindow
    if ($win) { $title = $win.title }
    return '{0}:{1}:{2}' -f ($title -replace ':', '#3A'), 'UnrealWindow', $ObsGameExe
}

# The canvas for a clip: -height lines at the game window's own aspect (even width), so a 640x480 window
# gives 960x720 and a 16:9 one 1280x720, with no bars. 16:9 when the window is not found.
function Get-ObsCanvasSize([int] $height = 720) {
    $win = Find-ObsGameWindow
    $aspect = if ($win -and $win.width -gt 0 -and $win.height -gt 0) { $win.width / $win.height } else { 16 / 9 }
    return @{ width = 2 * [int][math]::Round($height * $aspect / 2); height = $height }
}

# Switches OBS to the SpyroClips profile and scene collection, making and configuring them on first use.
# Returns what was current before ({ profile, collection }) for Restore-ObsUser.
function Use-ObsClips($ws, [string] $recordDir, [int] $fps = 60, [int] $width = 1920, [int] $height = 1080) {
    $profiles = Invoke-Obs $ws 'GetProfileList'
    $collections = Invoke-Obs $ws 'GetSceneCollectionList'
    $before = @{ profile = $profiles.currentProfileName; collection = $collections.currentSceneCollectionName }

    if ($profiles.profiles -notcontains $ObsClipsName) { Invoke-Obs $ws 'CreateProfile' @{ profileName = $ObsClipsName } | Out-Null }
    elseif ($before.profile -ne $ObsClipsName) { Invoke-Obs $ws 'SetCurrentProfile' @{ profileName = $ObsClipsName } | Out-Null }
    # Simple output, NVENC at "high quality", mkv (survives a crash mid-clip). Set every time: cheap, and
    # a profile someone changed by hand is put back.
    # The canvas goes in the profile too: SetVideoSettings resets the video but not the outputs, and the next
    # StartRecord then fails with only a "Starting the output failed" dialog (OBS 30.1, nothing in its log).
    $params = @(
        @('Video', 'BaseCX', "$width"), @('Video', 'BaseCY', "$height"),
        @('Video', 'OutputCX', "$width"), @('Video', 'OutputCY', "$height"),
        @('Video', 'FPSType', '1'), @('Video', 'FPSInt', "$fps"),
        @('Output', 'Mode', 'Simple'),
        @('SimpleOutput', 'RecFormat2', 'mkv'),
        @('SimpleOutput', 'RecQuality', 'HQ'),
        @('SimpleOutput', 'RecEncoder', 'nvenc'),
        @('SimpleOutput', 'RecRB', 'false'),
        @('Output', 'FilenameFormatting', 'clip_%CCYY%MM%DD_%hh%mm%ss')
    )
    foreach ($p in $params) {
        Invoke-Obs $ws 'SetProfileParameter' @{ parameterCategory = $p[0]; parameterName = $p[1]; parameterValue = $p[2] } | Out-Null
    }
    New-Item -ItemType Directory -Force $recordDir | Out-Null
    Invoke-Obs $ws 'SetRecordDirectory' @{ recordDirectory = (Resolve-Path $recordDir).Path } | Out-Null
    # A profile is applied (video reset, outputs rebuilt) only when it is loaded, so load it again.
    $other = $profiles.profiles | Where-Object { $_ -ne $ObsClipsName } | Select-Object -First 1
    if ($other) {
        Invoke-Obs $ws 'SetCurrentProfile' @{ profileName = $other } | Out-Null
        Invoke-Obs $ws 'SetCurrentProfile' @{ profileName = $ObsClipsName } | Out-Null
    }

    if ($collections.sceneCollections -notcontains $ObsClipsName) { Invoke-Obs $ws 'CreateSceneCollection' @{ sceneCollectionName = $ObsClipsName } | Out-Null }
    elseif ($before.collection -ne $ObsClipsName) { Invoke-Obs $ws 'SetCurrentSceneCollection' @{ sceneCollectionName = $ObsClipsName } | Out-Null }
    Initialize-ObsClipsScene $ws $width $height
    return $before
}

# The collection's one scene: the game window (Windows Graphics Capture, so nothing is injected into the
# game, which already carries UE4SS), scaled to fit the canvas, and the game's own audio only.
function Initialize-ObsClipsScene($ws, [int] $width, [int] $height) {
    $scene = (Invoke-Obs $ws 'GetCurrentProgramScene').currentProgramSceneName
    $inputs = (Invoke-Obs $ws 'GetInputList').inputs
    $spec = Get-ObsGameWindowSpec
    $video = $inputs | Where-Object { $_.inputName -eq 'Spyro window' }
    $settings = @{ window = $spec; priority = 2; method = 2; cursor = $false; client_area = $true }
    if (-not $video) {
        Invoke-Obs $ws 'CreateInput' @{ sceneName = $scene; inputName = 'Spyro window'; inputKind = 'window_capture'; inputSettings = $settings } | Out-Null
    } else {
        Invoke-Obs $ws 'SetInputSettings' @{ inputName = 'Spyro window'; inputSettings = $settings } | Out-Null
    }
    $item = Invoke-Obs $ws 'GetSceneItemId' @{ sceneName = $scene; sourceName = 'Spyro window' }
    Invoke-Obs $ws 'SetSceneItemTransform' @{ sceneName = $scene; sceneItemId = $item.sceneItemId; sceneItemTransform = @{
            positionX = 0; positionY = 0; boundsType = 'OBS_BOUNDS_SCALE_INNER'; boundsAlignment = 0
            boundsWidth = $width; boundsHeight = $height } } | Out-Null
    if (-not ($inputs | Where-Object { $_.inputName -eq 'Spyro audio' })) {
        Invoke-Obs $ws 'CreateInput' @{ sceneName = $scene; inputName = 'Spyro audio'; inputKind = 'wasapi_process_output_capture'
            inputSettings = @{ window = $spec; priority = 2 } } -AllowFail | Out-Null
    }
    # A new collection gets the desktop and the microphone; neither belongs in a clip.
    foreach ($i in $inputs) {
        if ($i.inputKind -in 'wasapi_output_capture', 'wasapi_input_capture') {
            Invoke-Obs $ws 'SetInputMute' @{ inputName = $i.inputName; inputMuted = $true } -AllowFail | Out-Null
        }
    }
}

function Restore-ObsUser($ws, $before) {
    if (-not $before) { return }
    $now = Invoke-Obs $ws 'GetSceneCollectionList'
    if ($before.collection -and $now.currentSceneCollectionName -ne $before.collection) {
        Invoke-Obs $ws 'SetCurrentSceneCollection' @{ sceneCollectionName = $before.collection } -AllowFail | Out-Null
    }
    $now = Invoke-Obs $ws 'GetProfileList'
    if ($before.profile -and $now.currentProfileName -ne $before.profile) {
        Invoke-Obs $ws 'SetCurrentProfile' @{ profileName = $before.profile } -AllowFail | Out-Null
    }
}

# ffmpeg/ffprobe: on PATH, or where winget's Gyan.FFmpeg puts them. $null when absent.
function Find-Ffmpeg([string] $name = 'ffmpeg') {
    $cmd = Get-Command "$name.exe" -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $root = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'
    $hit = Get-ChildItem -Path $root -Directory -Filter 'Gyan.FFmpeg*' -ErrorAction SilentlyContinue |
        ForEach-Object { Get-ChildItem -Path $_.FullName -Recurse -Filter "$name.exe" -ErrorAction SilentlyContinue } |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($hit) { return $hit.FullName }
    return $null
}
