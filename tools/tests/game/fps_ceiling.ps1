# Game-test script (queue -Exclusive with -Level set to the take's level): why a 320 FPS replay falls short.
# Replays one take at cap 320 under each probe mode (full, then `replay actors=off`), twice each, and around
# every run samples which other processes used CPU (they share the machine). Prints one line per run:
#   mode=<m> run=<n> fps=<reached> others=<CPU % of the machine used by everything but this game> top=<name pct,...>
# Then restores `mode full` and cap 30.
param([Parameter(Mandatory)] [string] $Take, [int] $Repeat = 2)
$probe = "$PSScriptRoot\..\..\Invoke-Probe.ps1"
$cores = [Environment]::ProcessorCount
$gameIds = @(Get-Process Spyro-Win64-Shipping -ErrorAction SilentlyContinue | ForEach-Object Id)

function Get-CpuTimes { $h = @{}; foreach ($p in Get-Process) { if ($p.CPU) { $h[$p.Id] = @{ n = $p.ProcessName; c = $p.CPU } } }; $h }

$bad = 0
foreach ($mode in 'full', 'replay actors=off') {
    & $probe "mode $mode" -Quiet | Out-Null
    for ($n = 1; $n -le $Repeat; $n++) {
        $t0 = Get-Date; $a = Get-CpuTimes
        $out = (& $probe "replay take=$Take cap=320" -Timeout 300) -join ' '
        if ($LASTEXITCODE -ne 0) { $bad++ }
        $secs = ((Get-Date) - $t0).TotalSeconds; $b = Get-CpuTimes
        $use = foreach ($id in $b.Keys) {
            if ($gameIds -contains $id -or -not $a.ContainsKey($id)) { continue }
            [pscustomobject]@{ n = $b[$id].n; pct = 100 * ($b[$id].c - $a[$id].c) / $secs / $cores }
        }
        $others = ($use | Measure-Object pct -Sum).Sum
        $top = ($use | Sort-Object pct -Descending | Select-Object -First 4 | ForEach-Object { '{0} {1:N1}' -f $_.n, $_.pct }) -join ', '
        $fps = if ($out -match 'fps=(\d+(\.\d+)?)') { $Matches[1] } else { '?' }
        '{0,-18} run={1} fps={2} others={3:N1}% top={4}' -f "mode=$mode", $n, $fps, $others, $top
    }
}
& $probe 'mode full' -Quiet | Out-Null
& $probe 'cap 30' -Quiet | Out-Null
exit $(if ($bad) { 1 } else { 0 })
