# Landing on ice in a charge

**A charge that lands on ice slides on about 30 units/s slower at high FPS.** Fixed by `fixes/icelanding.lua` (`FIX_ICE_LANDING`),
measured 2026-12-25 on one landing, in LS311 (Icy Peak). Still missing: a second level, vsync on, a regression entry and a clip.

## Cause

Ice is `GE_SpyroIceSkating` (ground friction 0, top speed 205), started by `CheckShouldIceSkate` in `BP_CPS1999_Playable` from the
floor of the frame before. So the frame Spyro lands in still moves as on ordinary ground, and a charge accelerates there by
1000 units/s². That is 33 units/s in a frame at 30 FPS and 3 at 320. After it the ice only slows him down, by about 100 units/s² at
every framerate, so the difference stays for the whole slide. Seen frame by frame: 358 to 391.3 at 30, 358 to 358.3 at 320.

## Fix

In the frame a charge goes from the air to ground with friction 0, the acceleration of the rest of a 30 FPS frame is added along the
way he moves, up to the charge's top speed on the ground (458.5). Charges only: a landing out of a jump or a glide has the same extra
frame at 30, but was not measured. Property tests: `tools/tests/props/mod_icelanding_props.lua`.

## Measured

The player's own pad inputs (`mirror_case.ps1`, case 46 of session `20261225_150626`). Speed and distance after the landing:

| | FPS over that second | Speed at 0 s | at 0.5 s | at 1 s | Distance after 0.5 s | after 1 s |
|---|---|---|---|---|---|---|
| 30 FPS, fix on and off | 30 | 391 | 341 | 291 | 182 | 338 |
| 144, on (2 runs) | 144, 144 | 386, 388 | 335, 340 | 283, 288 | 179, 182 | 332, 337 |
| 320, on (2 runs) | 286, 278 | 392, 393 | 339, 336 | 286, 283 | 181, 181 | 335, 333 |
| 144, off | 144 | 367 | 315 | 263 | 170 | 313 |
| 320, off | 286 | 362 | 306 | 256 | 167 | 305 |

- The 320 runs stayed below 320 FPS, cause not looked into; the difference is as clear at 144.
- Requests `20261225_163438_752` to `_163439_420`; six earlier replays without the fix (`_161928_431` to `_893`) gave 391 at 30 both
  times and 354 to 359 at 144 and 320. Per-frame data: `build/mirror/20261225_150626/ice`.
- Both 320 runs still part from 30 FPS at 7.4 s: at 30 he lands 20 units further along and clips a step edge.
