# Dot-sourced by the scripts that run PresentMon, each in an ETW session Spyro<Name><pid>. A session leaked by a killed script
# keeps new captures from getting any rows, so clear those whose process is gone first.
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
