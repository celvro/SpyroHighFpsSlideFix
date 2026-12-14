# Self-test for Disable-ForeignCppMods (tools\GameTest.ps1): after a checkout's deploy, the coordinator disables
# every C++ UE4SS mod of ours (Spyro*, with dlls\) that the checkout's Install-UE4SS.ps1 does not name, so one
# branch's DLL does not load in other checkouts' tests. Offline, a temp folder: powershell -File tools\tests\Test-CppModGuard.ps1
param([string] $Repo = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)))
. (Join-Path $Repo 'tools\Config.ps1'); . (Join-Path $Repo 'tools\GameTest.ps1')
$root = Join-Path $env:TEMP "cppguard_$PID"
$game = Join-Path $root 'Game (x86)'
$mods = Join-Path $game 'Falcon\Binaries\Win64\ue4ss\Mods'
function New-Mod([string] $name, [switch] $dll, [switch] $enabled) {
    $d = Join-Path $mods $name; New-Item -ItemType Directory -Force $d | Out-Null
    if ($dll) { New-Item -ItemType Directory -Force (Join-Path $d 'dlls') | Out-Null }
    if ($enabled) { Set-Content (Join-Path $d 'enabled.txt') '' -NoNewline }
}
function Reset-Mods {
    Remove-Item $mods -Recurse -Force -ErrorAction SilentlyContinue
    New-Mod 'SpyroRandHook' -dll -enabled          # not named by the checkout: disabled
    New-Mod 'SpyroFpsProbeNative' -dll -enabled    # named: left alone
    New-Mod 'SpyroFpsProbe' -enabled               # a Lua mod (no dlls): left alone
    New-Mod 'SpyroFpsProbeNativeX' -dll -enabled   # a longer name containing a named one: disabled
    New-Mod 'BPModLoaderMod' -dll -enabled         # not ours: left alone
    New-Mod 'SpyroOff' -dll                        # already disabled: nothing to do
}
$install = Join-Path $root 'Install-UE4SS.ps1'
New-Item -ItemType Directory -Force $root | Out-Null
Set-Content $install "# deploys SpyroFpsProbe and `$nativeDir = 'Mods\SpyroFpsProbeNative'"
$fail = 0
function Check([bool] $ok, [string] $what) { if ($ok) { "  ok   $what" } else { "  FAIL $what"; $script:fail++ } }
function Test-On([string] $name) { Test-Path (Join-Path $mods "$name\enabled.txt") }

Reset-Mods
$out = @(Disable-ForeignCppMods $game $install)
Check (($out -join ',') -eq 'SpyroFpsProbeNativeX,SpyroRandHook') "returns the disabled mods (got: $($out -join ','))"
Check (-not (Test-On 'SpyroRandHook')) 'an unnamed C++ mod is disabled'
Check (-not (Test-On 'SpyroFpsProbeNativeX')) 'a name containing a named mod is not taken for it'
Check (Test-On 'SpyroFpsProbeNative') 'a C++ mod the checkout names stays enabled'
Check (Test-On 'SpyroFpsProbe') 'a Lua mod is left alone'
Check (Test-On 'BPModLoaderMod') 'a mod that is not ours is left alone'
Check (@(Disable-ForeignCppMods $game $install).Count -eq 0) 'a second run disables nothing'
Check (@(Disable-ForeignCppMods (Join-Path $root 'nogame') $install).Count -eq 0) 'no Mods folder: nothing, no error'

# The command string Restart-WithCheckout builds, run inside another script the way Restart-Game.ps1 runs it.
Reset-Mods
$GameDir = $game
$guard = "; foreach (`$n in @(Disable-ForeignCppMods '$GameDir' '$install')) { Write-Host `"Disabled C++ mod `$n (the test's checkout does not deploy it)`" }"
$whileClosed = [scriptblock]::Create("Write-Output 'deploy ran'$guard")
$runner = Join-Path $root 'Runner.ps1'
Set-Content $runner 'param([scriptblock] $WhileClosed) & $WhileClosed'
$o = @(& $runner -WhileClosed $whileClosed 6>&1 | ForEach-Object { "$_" })
Check ($o -contains 'deploy ran') 'the deploy runs first'
Check (-not (Test-On 'SpyroRandHook') -and (Test-On 'SpyroFpsProbeNative')) "the guard runs inside the called script (output: $($o -join ' | '))"

Remove-Item $root -Recurse -Force
if ($fail) { "$fail check(s) failed"; exit 1 } else { 'all checks passed' }
