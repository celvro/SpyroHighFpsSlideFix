# Dot-sourced by the game-test scripts that run PresentMon (level_fps, vsync_check, vsync_replay, frame_limit,
# fps_limits). Each names its ETW session Spyro<Name><pid>. A script the coordinator kills at its timeout never
# stops its session, and a leaked session kept new PresentMon captures from getting any rows until it was stopped
# (2026-12-13: two vsync_check runs got none while SpyroLevelFps45316/61500 were alive; rows came the moment they
# were stopped). So each script clears the stale ones first: sessions of that pattern whose process is gone.
function Clear-StalePresentMonSessions([string] $presentMon) {
    $names = @(& logman query -ets 2>$null | ForEach-Object { ($_ -split '\s{2,}')[0] } | Where-Object { $_ -match '^Spyro[A-Za-z]+(\d+)$' })
    $cleared = @()
    foreach ($n in $names) {
        $null = $n -match '(\d+)$'
        if (Get-Process -Id ([int]$Matches[1]) -ErrorAction SilentlyContinue) { continue }
        $null = Start-Process -FilePath $presentMon -ArgumentList @('--session_name', $n, '--terminate_existing_session') -WindowStyle Hidden -PassThru -Wait
        $cleared += $n
    }
    if ($cleared.Count) { Write-Output "stopped stale PresentMon sessions: $($cleared -join ', ')" }
}
