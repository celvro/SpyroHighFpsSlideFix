# Seashell Shore sand blocks (Spyro 3, LS305: Sheila's turret section)

Reported 2026-11-20: in the section where Sheila stomps turrets, she gets stuck on the sand blocks instead of
smashing through them all.

## The blocks

`BP_LS305_SandBlock_C` (54 in `LS305_design`), stacked in columns of two or three, 117 units apart, many with a
`BP_LS305_SheilaTurret_C` at the bottom (column LB: turret LB1 at z 645, blocks LB2 and LB3 above it; column FR:
turret FR1, FR2, FR3). A stomp (`OnDamage` with `Damage.Sheila.Stomp` or the kick tag) calls `ChangeState(false, ...)`,
which turns the block off and sets the block on top of it (`Above`) falling, ticking:

    ExecuteUbergraph_BP_LS305_SandBlock(1018), if Falling and On:
        Target = the location of Below (or FarBelow when both are off)
        if z + Speed <= Target.z: land (location = Target, Falling = false, Speed = 0, tick off)
        else: Speed = Speed - DeltaSeconds * 9.8; z = z + Speed

`Speed` is a distance per tick, so the drop is a sum of per-frame steps: 147 * t^2 units at 30 FPS, ten times that
at 300. `SheilaCastleManager_C:ChangeAll(true, false, false)` puts every block back (what the castle's reset does).

## Measured (2026-11-20, B11/B12, a 117-unit drop, Spyro standing beside them)

| cap | drop time, unfixed | with `fixes/sandblock.lua` |
|---|---|---|
| 30 | 0.866 s (x2) | 0.867 s |
| 240 | | 0.873 s |
| 320 | 0.273 s (x2) | 0.875 s (x2) |

Measured from far away both caps gave 1.5 s: the block then ticks every 0.1 s (`bamboo-barrels.md`'s trap).

## Fix

`fixes/sandblock.lua` (`FIX_SAND_BLOCK_FALL`) hooks the block's `ReceiveTick` (it runs after the body) and, above 30
FPS, puts a falling block at the 30 FPS drop, `z0 - 147 * (t^2 + t / 30)` (the per-tick sum written in time), keeps
`Speed` at 0 so the body's own step and landing check stay out of the way, and lands it as the body does.

## Long ticks during a fall (review 2026-12-14)

The fix first skipped every tick of 1/30 s or longer, falls under way included: that tick the body moved the block by
the Speed 0 the fix leaves (about 9.8 dt^2) and the fall's clock left the tick out, so every hitch delayed the drop by
its length, and a 30 FPS cap whose frames land either side of 1/30 s could restart the fall from rest at its first
short frame. Now a fall starts under the fix on a short tick only, every later tick counts, and a fall taken over
partway (Speed = -9.8 x the time fallen) stays on the 30 FPS curve at that time. `tools/tests/sandblock_test.lua`
(model of the body): the old code 1.87 s for the 0.90 s drop with frames alternating 1/31 and 1/29 s, 1.23 s with one
short frame at a 30 cap, 0.98 s with a 0.1 s hitch at 320, 2.12 s at 144 with every fifth frame 1/25 s; the new one
within 0.03 s of 30 FPS in every case. Not re-measured in game (no take reaches Sheila's stomp; `regressions.json`
`sand-blocks` still needs one).

## Sheila stomping down a full stack (2026-11-20, with the fix)

A broken block hides at once, then switches its collision off after `Delay(TopDelaySpeed = 0.2)`, plus 0.5 or 1 s
while one or two visible blocks sit above it (`ExecuteUbergraph` 2795 → 15 → 802; latent delays, so real time). A
stomp breaks only the block it lands on, and Sheila then stands on the broken block until its collision goes.

Test (scratchpad `sheilaauto.lua`, real keys through `lib/realkeys.lua`; the game window does not need to be in
front): Sheila dropped from 200 units above column LB, F (her stomp, `SP3_Char_FaceU`) as she falls, then whenever she
has stood 0.3 s, Space and F once she comes down. `SheilaCastleManager_C:ChangeAll(true, false, false)` between
runs.

| cap (reached) | LB3 breaks | LB2 breaks | turret LB1 `Death` | stomps |
|---|---|---|---|---|
| 30 (x3) | 0.86 | 2.96 | 5.54 | 3 |
| 320 (246–253, x3) | 0.85–0.91 | 3.01–3.08 | 5.81–5.87 | 3 |

The same three stomps, one block each, landing at the same heights (z 859, 859, 742), so the stack and turret go as
at 30 FPS. The 0.3 s lag at 320 comes from her jumps off a block whose collision has gone. At 30 she drops 0.27 s
after Space, and at 320 it takes 0.42–0.44 s. From an intact block she is airborne 0.10 s after Space at 30 and
0.01 s at 320, which is input latency (three 30 FPS frames). Neither shows up as a block missed. Without the fix not
measured: a stomp from the top makes no block fall (the one above is already off), so the falling blocks only come
into it when a lower block breaks under visible ones (a kick from the side).

## Driving Sheila

The probe gets into her minigame (`play-as Sheila`, `docs/probe.md`), but `lib/input.lua` cannot press her
buttons: Spyro 3's other characters read their
controls natively as input axes (`SP3_Char_JoyL_X/Y`, `SP3_Char_FaceD` = Space, `SP3_Char_FaceL` = Left Shift,
`SP3_Char_FaceR` = left mouse, `SP3_Char_FaceU` = F; `DefaultInput.ini`), not through the
`FalconCharacterInputComponent` events `lib/input.lua` fires (the controller has only `CharacterInputComponent_Spyro`,
`_Empty` and `_Spectator`, and Sheila's own Blueprint has no input events; `SP3_CharacterComponent` has no input
functions). Real key presses (`lib/realkeys.lua`, posted window messages) do reach her, without focusing the window:
F stomps in the air, Space jumps, Left Shift did nothing in the air. Her stomp is an
ability with `StompStart` / `StompHit` / `StompLand` animation events (`BP_CPS3339_Sheila`).
