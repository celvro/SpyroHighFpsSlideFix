<#
.SYNOPSIS
    Static scan for one-tick events whose outcome depends on where frames land (docs/scanners.md).

.DESCRIPTION
    Flags:
      notify-at-blend-out        a montage notify less than one 30 FPS frame after the montage starts blending
                                 out (the green druid's Energize: high FPS lands on the blend-out, the cast is
                                 interrupted, the notify never fires)
      notify-window-under-frame  a notify state shorter than 1/30 s
      emitter-respawn-per-tick   a tick path deactivates a particle effect and spawns a new one every tick, so
                                 each effect emits one tick's worth (the charge dust)
      emitter-spawn-in-tick      a particle effect spawned somewhere in a tick path (usually gated; weak)
      delay-under-frame          Delay/RetriggerableDelay shorter than 1/30 s (0 = one tick)
      timer-under-frame(-looping) a timer shorter than 1/30 s; looping ones run once per frame
      timer-next-tick            SetTimerForNextTick
      spawn-per-distance         particle systems with ParticleModuleSpawnPerUnit (weak, informational)
    Logic notifies (anything but sound/particle/footstep effects, and skeleton notifies handled by name) rank
    above effect notifies. Writes build\scan\tick-events.csv and tick-events.txt. Runs in seconds.

.EXAMPLE
    tools\Scan-TickEvents.ps1
.EXAMPLE
    tools\Scan-TickEvents.ps1 -Kinds notify-at-blend-out,notify-window-under-frame
#>
param(
    [int]$Top = 40,
    [string]$Only,
    [string[]]$Kinds,
    [string]$OutDir,
    [switch]$IncludeParticleAssets, # list spawn-per-distance systems in the top list too (they are many and weak)
    [switch]$Rebuild
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\TickScan.ps1"

$known = @(
    @{ Label = 'druid Energize notify'; Asset = '/AM_CES1035_GreenDruid_Casting_Up$'; Kind = 'notify-at-blend-out' }
    @{ Label = 'charge dust'; Asset = '/BP_CPS1999_Playable$'; Kind = 'emitter-respawn-per-tick'; Evidence = 'Charge_GroundEffects' }
)
if (-not $Kinds -and -not $IncludeParticleAssets) {
    $Kinds = 'notify-at-blend-out', 'notify-window-under-frame', 'emitter-respawn-per-tick', 'emitter-spawn-in-tick',
        'delay-under-frame', 'timer-under-frame', 'timer-under-frame-looping', 'timer-next-tick'
}

$result = Invoke-TickScan -Scanner events -Name 'tick-events' -Known $known -Top $Top -Only $Only -Kinds $Kinds -OutDir $OutDir -Rebuild:$Rebuild `
    -Header 'One-tick events: notifies near a blend-out, sub-frame notify windows, per-tick effect respawns, sub-frame delays and timers. Check candidates in the animation test room (tools/Test-EnemyAnims.ps1) or a replay.'
$null = $result
