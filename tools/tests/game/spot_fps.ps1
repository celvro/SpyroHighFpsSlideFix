# Usage: why a level falls short of cap 320 away from its start: uncapped FPS standing at spots, in each probe mode, twice each.
#   -Level LS107 -Exclusive -Arguments '-Spots','-312,-1034,87,180;-117,-629,105,196'     (x,y,z,yaw from the level origin)
# Log lines: SPOTFPS <spot> <mode> run=<n> fps=<frames over wall time> others=<CPU % of the machine used by everything but the games>
param([Parameter(Mandatory)] [string] $Spots, [string] $Modes = 'off;replay actors=off;full', [int] $Seconds = 4, [int] $Repeat = 2)
$ErrorActionPreference = 'Stop'
$probe = "$PSScriptRoot\..\..\Invoke-Probe.ps1"
function Invoke-P([string] $command) { (& $probe $command -Timeout 30) -join ' ' }
function Get-Frame { if ((Invoke-P 'ping') -match 'frame=(\d+)') { [long] $Matches[1] } else { throw 'no answer to ping' } }
function Get-OtherCpu {
    $sum = 0.0
    foreach ($p in Get-Process) { if ($p.ProcessName -notlike 'Spyro*' -and $p.ProcessName -ne 'Idle' -and $p.CPU) { $sum += $p.CPU } }
    $sum
}

$modeList = @($Modes -split ';')
$spotList = @('start') + @($Spots -split ';')
Write-Host (Invoke-P "wait $($spotList.Count * $modeList.Count * $Repeat * ($Seconds + 4) + 30) standing uncapped at each spot")
$null = Invoke-P 'cap 0'
$bad = 0
try {
    foreach ($spot in $spotList) {
        if ($spot -ne 'start') {
            $c = $spot -split ','
            $null = Invoke-P 'mode full'
            Write-Host (Invoke-P "teleport $($c[0]) $($c[1]) $($c[2]) yaw=$($c[3]) rel")
            Start-Sleep -Seconds 3
        }
        foreach ($n in 1..$Repeat) {
            foreach ($mode in $modeList) {
                $null = Invoke-P "mode $mode"
                Start-Sleep -Seconds 1
                $cpu = Get-OtherCpu; $f0 = Get-Frame; $clock = [Diagnostics.Stopwatch]::StartNew()
                Start-Sleep -Seconds $Seconds
                $f1 = Get-Frame; $secs = $clock.Elapsed.TotalSeconds
                $others = 100 * ((Get-OtherCpu) - $cpu) / $secs / [Environment]::ProcessorCount
                if ($f1 -le $f0) { $bad++ }
                Write-Host ('SPOTFPS {0,-24} {1,-18} run={2} fps={3:F0} others={4:F1}%' -f $spot, $mode, $n, (($f1 - $f0) / $secs), $others)
            }
        }
        $null = Invoke-P 'mode full'
        Write-Host (Invoke-P 'state')
    }
} finally {
    $null = Invoke-P 'mode full'
    $null = Invoke-P 'cap 30'
}
exit [Math]::Min($bad, 1)
