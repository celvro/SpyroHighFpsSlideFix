<#
.SYNOPSIS
    Static scan of every cooked Blueprint for fixed per-tick steps (docs/scanners.md).

.DESCRIPTION
    Follows each per-tick entry (ReceiveTick, Timeline_*__UpdateFunc, BlueprintUpdateAnimation, axis input
    events, and Blueprint events another actor's tick calls) into the event graph at the stub's offset and
    through every function of the same Blueprint it calls, and flags code that moves, rotates, counts or
    smooths by an amount with no delta seconds in it:
      add-step            K2_Add*Rotation / K2_Add*Offset / AddImpulse by a literal or plain variable
      set-step            K2_Set*Location/Rotation/Scale(Get*() + step) on the same object
      accumulate/counter  this.X = X + step (float/vector/rotator, or int/byte)
      smoothing/decay     this.X = Lerp(X, T, fixed alpha), this.X = X * 0.9
      set-smoothing       Set*(Lerp(Get*(), T, fixed alpha))
      interp-fixed-delta  *InterpTo with a DeltaTime that is not the tick's
      delta-floor         FMax(DeltaTime, 0.033): every short frame counts as a long one
      per-tick-call       a damage/hit event on another actor every tick
    Ranked by evidence times a visibility guess from the plugin folder (player 1.5, levels/enemies/bosses
    1.3, ...). Writes build\scan\tick-steps.csv (every row) and tick-steps.txt (known-case recall and the top
    assets). Runs in seconds; no game needed.

.EXAMPLE
    tools\Scan-TickSteps.ps1
.EXAMPLE
    tools\Scan-TickSteps.ps1 -Only LS2 -Top 20      # one game's levels
#>
param(
    [int]$Top = 40,
    [string]$Only,          # only files whose path contains this text
    [string[]]$Kinds,       # only these kinds
    [string]$OutDir,
    [switch]$Rebuild
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\TickScan.ps1"

# Shipped fixes for this class (ue4ss/Mods/HighFpsSlidingAndJumpFix/Scripts/fixes/): each must be found.
$known = @(
    @{ Label = 'balloon camera (S1)'; Asset = '/BalloonTransporter$' }
    @{ Label = 'balloon camera (S3)'; Asset = '/S3BalloonTransporter$' }
    @{ Label = 'barrel spin'; Asset = '/BP_LS314_DestructibleBarrel$'; Kind = 'add-step' }
    @{ Label = 'sand block fall'; Asset = '/BP_LS305_SandBlock$'; Kind = 'set-step' }
    @{ Label = 'roof laser hits'; Asset = '/BP_LS321_RoofLaser$'; Kind = 'per-tick-call' }
    @{ Label = 'laser target: Clubber'; Asset = '/BP_CES3354_ClubberRhynoc$' }
    @{ Label = 'laser target: Hot Coal'; Asset = '/BP_CES3352_HotCoalRhynoc$' }
    @{ Label = 'laser target: Mammoth'; Asset = '/BP_CES3353_TinyMammoth$' }
    @{ Label = 'laser target: Snowman'; Asset = '/BP_CES3054_Snowman$' }
    @{ Label = 'laser target: Ice Wall'; Asset = '/BP_LS321_IceWall$' }
    @{ Label = 'fire dragon segments'; Asset = '/BP_CBS3012_FireDragon$'; Kind = 'delta-floor' }
    @{ Label = 'Dino Mines falling rocks'; Asset = '/BP_CES3332_FallingRock_Base$'; Kind = 'add-step' }
    @{ Label = 'rocket camera (S3)'; Asset = '/S3RocketTransporter$' }
)

$result = Invoke-TickScan -Scanner steps -Name 'tick-steps' -Known $known -Top $Top -Only $Only -Kinds $Kinds -OutDir $OutDir -Rebuild:$Rebuild `
    -Header 'Fixed per-tick steps in Blueprint tick paths. Check a candidate with AssetDump --code at the offset, then measure it (docs/scanners.md).'
$null = $result
