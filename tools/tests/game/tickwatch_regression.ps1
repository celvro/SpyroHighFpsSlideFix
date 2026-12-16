# Usage: a per-second rate from the probe's tickwatch at each cap, against the 30 FPS run (docs/regressions.md).
#   -Setup <commands> runs before each measurement (';' separates them); -Measure <tickwatch command>; -Field <its value to judge>
#   -Expect <30 FPS value>: off by more than 5% means the probe missed its target, an ERROR
#   -MaxRatio <n>: the other caps must stay within 1/n to n times the 30 FPS value
# Writes "REGRESSION <cap> <check> <value> <limit> PASS|FAIL|ERROR <note>" lines for tools\Test-Regressions.ps1.
param(
    [string] $Caps = '30,320',
    [string] $Setup = '',
    [Parameter(Mandatory)] [string] $Measure,
    [Parameter(Mandatory)] [string] $Field,
    [Parameter(Mandatory)] [double] $Expect,
    [double] $MaxRatio = 1.1
)
$ErrorActionPreference = 'Continue'
$probe = Join-Path $PSScriptRoot '..\..\Invoke-Probe.ps1'
$inv = [Globalization.CultureInfo]::InvariantCulture
$bad = 0

function Probe([string] $command, [int] $timeout = 60) {
    $text = (@(& $probe -Command $command -Timeout $timeout -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim()
    Write-Host "  > $command`n    $text"
    if ($LASTEXITCODE -ne 0) { throw "'$command' failed: $text" }
    return $text
}
function Get-Value([string] $text, [string] $name) {
    if ($text -notmatch "(?<!\S)$([regex]::Escape($name))=(-?[\d.]+)") { throw "no $name in the answer" }
    return [double]::Parse($Matches[1], $inv)
}
function Out-Row([string] $cap, [string] $check, [string] $value, [string] $limit, [string] $status, [string] $note) {
    if ($status -ne 'PASS') { $script:bad++ }
    Write-Output "REGRESSION $cap $check $value $limit $status $note"
}

$reference = $null
try {
    $null = Probe 'mode replay actors=off'
    foreach ($cap in ($Caps -split ',' | ForEach-Object { [int] $_ })) {
        $null = Probe "cap $cap"
        Start-Sleep -Seconds 2
        foreach ($c in ($Setup -split ';' | Where-Object { $_.Trim() })) { $null = Probe $c.Trim() }
        $answer = Probe $Measure
        $value = Get-Value $answer $Field
        $fps = Get-Value $answer 'fps'
        if ($null -eq $reference) {
            $ok = $cap -eq 30 -and [Math]::Abs($value - $Expect) -le 0.05 * $Expect
            Out-Row $cap 'harness' $value.ToString('0.0', $inv) "$Expect+-5%" $(if ($ok) { 'PASS' } else { 'ERROR' }) "$Field at $fps FPS"
            if (-not $ok) { break }
            $reference = $value
            continue
        }
        $ratio = $value / $reference
        $ok = $ratio -le $MaxRatio -and $ratio -ge 1 / $MaxRatio
        Out-Row $cap $Field $ratio.ToString('0.000', $inv) "x$($MaxRatio.ToString($inv))" $(if ($ok) { 'PASS' } else { 'FAIL' }) "$($value.ToString('0.0', $inv)) against $($reference.ToString('0.0', $inv)) at 30; $fps FPS"
    }
} catch {
    Out-Row '-' 'tickwatch' '-' '-' 'ERROR' $_.Exception.Message
} finally {
    foreach ($c in 'cap 30', 'mode full actors=on') { try { $null = Probe $c } catch { Write-Host $_ } }
}
exit ([int]($bad -gt 0))
