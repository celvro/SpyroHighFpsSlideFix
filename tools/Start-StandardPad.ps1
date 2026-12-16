<#
.SYNOPSIS
    Plays Spyro through the standard-input filter: your DualSense in, clean repeatable input out (docs/pad-standard.md).
.DESCRIPTION
    Runs build\PadPipe\PadPipe.exe std until Ctrl+C. The pad's mute button switches between standard and raw input.
    Start the game with tools\Restart-Game.ps1: launched that way Steam does not feed it the DualSense as well.
    Needs ViGEmBus, the pad on USB and: dotnet build tools\PadPipe -c Release -o build\PadPipe
.PARAMETER Record
    Also record a standard pad session from where the character stands; Ctrl+C saves it and prints its id.
.PARAMETER Raw
    Start with raw input.
#>
param([switch] $Record, [switch] $Raw)
$ErrorActionPreference = 'Stop'
$exe = Join-Path $PSScriptRoot '..\build\PadPipe\PadPipe.exe'
if (-not (Test-Path $exe)) { throw 'PadPipe is not built: dotnet build tools\PadPipe -c Release -o build\PadPipe' }
$probe = Join-Path $PSScriptRoot 'Invoke-Probe.ps1'
if ($Record) {
    & $probe 'pad-record start std=1' -Timeout 10
    if ($LASTEXITCODE) { throw 'The recording did not start (is the game running with the probe?)' }
}
try {
    if ($Raw) { & $exe std --raw } else { & $exe std }
} finally {
    if ($Record) { & $probe 'pad-record stop' -Timeout 10 }
}
