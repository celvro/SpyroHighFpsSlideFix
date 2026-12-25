# Usage: dot-source after Config.ps1; films this checkout's game window with ffmpeg, for tools\Record-Clip.ps1 (docs\video.md).
#   $rec = Start-Recorder raw.mkv; ...; $t = Get-RecorderSeconds $rec; ...; Stop-Recorder $rec; Export-ClipSpan ...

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

# The window of the game in $GameDir, never another copy's. By class UnrealWindow: MainWindowHandle can be UE4SS's console.
function Find-GameWindow {
    $p = Get-GameProcesses @('Spyro-Win64-Shipping') | Select-Object -First 1
    if (-not $p) { return $null }
    if (-not ('RecorderWin' -as [type])) {
        Add-Type -Namespace '' -Name RecorderWin -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr lParam);
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr hWnd, System.Text.StringBuilder s, int n);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
'@
    }
    $target = [uint32]$p.Id
    $hits = New-Object Collections.Generic.List[long]
    [RecorderWin]::EnumWindows({ param($h, $l)
            $owner = [uint32]0
            [void][RecorderWin]::GetWindowThreadProcessId($h, [ref]$owner)
            if ($owner -eq $target -and [RecorderWin]::IsWindowVisible($h)) {
                $c = New-Object Text.StringBuilder 256
                [void][RecorderWin]::GetClassName($h, $c, 256)
                if ($c.ToString() -eq 'UnrealWindow') { $hits.Add($h.ToInt64()) }
            }
            return $true }, [IntPtr]::Zero) | Out-Null
    if ($hits.Count) { return $hits[0] }
    return $null
}

function Get-UnixMs { [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() }
function Get-RecorderSeconds($rec) { ((Get-UnixMs) - $rec.base) / 1000.0 }

# Frames are stamped with the wall clock since .base, so any process can place a moment in the recording.
# mkv, flushed as it is written: the file is whole however the recorder ends. -t ends one that nobody stops.
function Start-Recorder([string] $raw, [int] $fps = 60) {
    $ffmpeg = Find-Ffmpeg
    if (-not $ffmpeg) { throw 'ffmpeg not found (winget install Gyan.FFmpeg)' }
    $window = Find-GameWindow
    if (-not $window) { throw "no game window found for $GameDir" }
    $log = [IO.Path]::ChangeExtension($raw, '.log')
    $base = Get-UnixMs
    $p = Start-Process $ffmpeg -PassThru -WindowStyle Hidden -RedirectStandardError $log -ArgumentList (
        '-hide_banner -loglevel warning -y -filter_complex "gfxcapture=hwnd={0}:capture_cursor=0:max_framerate={1}:width=-2:height=-2,setpts=(RTCTIME-{2}000)/1000000/TB[v]" ' -f $window, $fps, $base +
        "-map [v] -t 1800 -fps_mode vfr -c:v h264_nvenc -preset p4 -cq 20 -bf 0 -flush_packets 1 -cluster_time_limit 200 `"$raw`"")
    $null = $p.Handle # keeps ExitCode readable
    $deadline = (Get-Date).AddSeconds(10)
    while (-not ((Test-Path -LiteralPath $raw) -and (Get-Item -LiteralPath $raw).Length)) {
        if ($p.HasExited -or (Get-Date) -gt $deadline) {
            if (-not $p.HasExited) { $p.Kill() }
            throw "ffmpeg did not start recording: $((Get-Content -LiteralPath $log -TotalCount 3) -join ' ')"
        }
        Start-Sleep -Milliseconds 50
    }
    return [ordered]@{ raw = $raw; log = $log; pid = $p.Id; base = $base; window = $window
        recorder = [ordered]@{ version = (& $ffmpeg -version | Select-Object -First 1); capture = 'gfxcapture'; encoder = 'h264_nvenc cq 20'; fps = $fps } }
}

function Get-RecorderProcess($rec) { Get-Process -Id $rec.pid -ErrorAction SilentlyContinue | Where-Object ProcessName -eq 'ffmpeg' }

# The second lets the last frames reach the file. Throws when the recorder ended by itself.
function Stop-Recorder($rec) {
    Start-Sleep -Seconds 1
    $p = Get-RecorderProcess $rec
    if (-not $p) { throw "ffmpeg stopped by itself during the clip: $((Get-Content -LiteralPath $rec.log -Tail 3) -join ' ')" }
    $p | Stop-Process -Force
    $null = $p.WaitForExit(10000)
    Remove-Item -LiteralPath $rec.log -ErrorAction SilentlyContinue
}

# Re-encoded, so the cut is frame exact. -copyts keeps the recorder's clock, which does not start at 0.
function Export-ClipSpan([string] $raw, [string] $out, [double] $from, [double] $to, [int] $height, [int] $fps, [int] $crf) {
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $trim = "trim=start=$($from.ToString('0.###', $inv)):end=$($to.ToString('0.###', $inv)),setpts=PTS-STARTPTS"
    & (Find-Ffmpeg) -hide_banner -loglevel error -y -copyts -i $raw -vf "$trim,scale=-2:${height}:flags=lanczos,fps=$fps" `
        -c:v libx264 -preset slow -crf $crf -pix_fmt yuv420p -an -movflags +faststart $out
    if ($LASTEXITCODE -ne 0) { throw "ffmpeg failed ($LASTEXITCODE) writing $out from $raw" }
}

# One picture of the game window. A window that draws nothing gives no frame, so ffmpeg is not waited for long.
function Save-GameShot([string] $out, [int] $timeoutMs = 5000) {
    $window = Find-GameWindow
    if (-not $window) { throw "no game window found for $GameDir" }
    $log = "$out.log"
    $p = Start-Process (Find-Ffmpeg) -PassThru -WindowStyle Hidden -RedirectStandardError $log -ArgumentList (
        "-hide_banner -loglevel error -y -filter_complex `"gfxcapture=hwnd=${window}:capture_cursor=0:width=-2:height=-2,hwdownload,format=bgra[v]`" -map [v] -frames:v 1 -q:v 3 `"$out`"")
    $null = $p.Handle
    $done = $p.WaitForExit($timeoutMs)
    if (-not $done) { $p.Kill(); $null = $p.WaitForExit(5000) }
    $said = "$(Get-Content -LiteralPath $log -TotalCount 3 -ErrorAction SilentlyContinue)"
    Remove-Item -LiteralPath $log -ErrorAction SilentlyContinue
    if (-not $done) { throw "no picture within $($timeoutMs / 1000) s: the game window draws nothing" }
    if ($p.ExitCode -ne 0) { throw "ffmpeg failed ($($p.ExitCode)) taking a picture: $said" }
}
