# The pad filter behind the player's own sessions (docs/pad-standard.md): dot-source it, Start-PadFilter, Stop-PadFilter in a finally.
# The game gets no DualSense but through it. -RawUntilRecording: unfiltered until the probe records; -Raw: never.
$script:padFilter = $null
$script:padIndex = 0

function Start-PadFilter([switch] $RawUntilRecording, [switch] $Raw, [string] $Source) {
    $exe = Join-Path $ProbeDir 'PadPipe\PadPipe.exe'
    if (-not (Test-Path -LiteralPath $exe)) { $exe = Join-Path $MainRepoRoot 'build\PadPipe\PadPipe.exe' }
    if (-not (Test-Path -LiteralPath $exe)) { Write-Host 'No pad filter built, so the controller is not rounded (docs\pad-standard.md).'; return }
    $flag = Join-Path $ProbeDir 'recording.flag'
    Remove-Item -LiteralPath $flag -ErrorAction SilentlyContinue
    $log = Join-Path ([IO.Path]::GetTempPath()) "padfilter_$PID.txt"
    $arguments = @('std') + $(if ($Raw) { '--raw' } elseif ($RawUntilRecording) { '--raw', '--standard-while', "`"$flag`"" })
    if ($Source) { $arguments += '--source', "`"$Source`"" }
    $script:padFilter = Start-Process $exe -ArgumentList $arguments -WindowStyle Hidden -RedirectStandardOutput $log -PassThru
    Start-Sleep -Seconds 2
    $said = [string] (Get-Content -LiteralPath $log -Raw -ErrorAction SilentlyContinue)
    $script:padIndex = if ($said -match 'virtual pad is pad (\d+)') { [int]$Matches[1] - 1 } else { 0 }
    Write-Host $(if ($padFilter.HasExited) { "The pad filter did not start: $said" }
        elseif ($said -match 'WARNING') { $said.Trim() }
        elseif ($Source) { 'Scripted pad playing.' }
        elseif ($said -notmatch 'DualSense connected') { 'No controller on USB. Plug it in with the cable: it is picked up when it appears.' }
        elseif ($RawUntilRecording) { 'Controller ready. Recordings are rounded to clean input; the rest is untouched.' }
        else { 'Controller ready: 8 clean stick directions, presses of at least 0.1 s. Its mute button switches that off and on.' })
}

function Stop-PadFilter {
    if ($padFilter -and -not $padFilter.HasExited) { Stop-Process -InputObject $padFilter -Force -ErrorAction SilentlyContinue }
    $script:padFilter = $null
}
