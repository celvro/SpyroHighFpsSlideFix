# Balloon camera spin

**Symptom** (320 FPS, Spyro 1, balloon out of Artisans): near the end of the loading screen the
camera whirls around the balloon.

**Cause** (Blueprint, `GameplayCommon/.../LevelStreaming/Actors/BalloonTransporter`, read with
`AssetDump --code`):

- `Timeline_0` (length 45 s) is started with `PlayFromStart` after the ascent. Its update
  (`Timeline_0__UpdateFunc` -> ubergraph 7650) does
  `SpringArm.K2_SetRelativeRotation(Yaw = SpringArm.RelativeRotation.Yaw + 0.5)`: a fixed step
  per tick, so 15 deg/s at 30 FPS and 160 deg/s at 320 FPS.
- The timeline runs behind the loading screen. When the level load completes (ubergraph 3648)
  the Blueprint calls `ShowLoadScreen(false)`, starts a 1 s camera fade in, and after
  `Delay(1)` (ubergraph 2860) calls `Timeline_0.Stop()` and sets the arm to yaw 180. So the
  spin is visible for that ~1 s fade: ~15 deg of drift at 30 FPS, ~160 deg at 320 FPS.
- `S3BalloonTransporter` (Spyro 3) has the same update (ubergraph 12446).

Not caused by the mod's camera fixes: those only touch Spyro's `FollowCameraComponent`, and
the balloon view is the transporter's own camera on its `SpringArm`.

**Fix** (`fixes/balloon.lua`, `FIX_BALLOON_CAMERA_SPIN`): hook `Timeline_0__UpdateFunc` on both
classes (the hook runs after the body) and replace that tick's 0.5 deg with
`0.5 * dt * 30` (dt includes the actor's `CustomTimeDilation`, as the timeline does).
Frames of 1/30 s or longer are left alone. The final arm yaw is unaffected (the Blueprint
snaps it to 180 when the timeline stops).

**Other transporters**:
- **Spyro 3's rocket (`S3RocketTransporter`, Evening Lake home `LS319`) has the same bug, fixed
  2026-12-13**: its 45 s `Timeline_0_0` update (ubergraph 11804-11969) does
  `SpringArm_0` yaw + 0.5 per tick, started at ubergraph 11106 and stopped (arm reset to roll 90) at 3243,
  the same sequence as the balloon. Found by the step scanner (`docs/scanners.md`) and measured with the
  probe's `tickwatch` (2026-12-13, timeline started directly, tests `20261213_015658_413` and `_692`):
  15.0 deg/s at 30 FPS, 142.3 deg/s at 285 FPS, 0.5 deg every frame in both. `fixes/balloon.lua` now has
  it as a third target (class `S3RocketTransporter_C`, function `Timeline_0_0__UpdateFunc`, arm
  `SpringArm_0`; each target names its arm). Verified with the regression entry `rocket-camera`
  (a script entry, `tickwatch_regression.ps1`: `tickwatch ... comp=SpringArm_0 what=relrot start=Timeline_0_0`, yaw rate within x1.1 of
  30 FPS), tests `build\gametest\done\20261213_083431_884_laughing-keller-bc424d` (on) and
  `20261213_083432_257_laughing-keller-fixoff` (`FIX_BALLOON_CAMERA_SPIN` off):

  | run | cap | fps | per frame | yaw in 3 s | rate |
  |---|---|---|---|---|---|
  | fix on | 30 | 30.0 | 0.500 | 45.5 | 15.0 deg/s |
  | fix on | 320 | 286 | 0.053 | 45.5 | **15.2 deg/s** (x1.010) PASS |
  | fix off | 30 | 30.0 | 0.500 | 45.0 | 15.0 deg/s |
  | fix off | 320 | 287 | 0.500 | 430.5 | **143.4 deg/s** (x9.56) FAIL |

  The hook registers on every LS319 load, no `error:` lines. The rocket trip itself (a cutscene and a
  load) has not been watched by a player at high FPS; the timeline is the same one the trip plays.
  **Rocket re-verified 2026-12-16** on local main 2ad6d9c (requests `20261216_003855_004` on, `_416` off; main game,
  vsync and shadows off): 15.0 deg/s at 30 FPS in both; 15.1 at 287 FPS with the fix (x1.010, PASS), 155.5 at 311 FPS
  without (x10.4, FAIL). Why the cap of 320 was not reached in LS319 was not investigated.

  Video: not usable yet. Two automated rounds (2026-12-13, requests `20261213_083611_878`/`_014` and `20261213_191653_859`/`_984`) recorded only a fixed view from inside the rocket. Switching to the camera on `SpringArm_0` failed both times (`UObject instance is nullptr` when reading the cameras' attach parents). The `tickwatch` runs inside those requests still repeat the numbers: 15.0 deg/s at 30, 15.1 at 289 FPS with the fix, 148.2 at 297 without. **Clip still to do: a hand recording** of the rocket ride from Evening Lake at 30 and 320.
- Spyro 3's home world Whirligig (`S3WhirligigTransporter`) runs the same 45 s `Timeline_0` spin
  already scaled by dt: `Yaw += 30 * DeltaSecs * 0.5` (ubergraph 8355). The fix uses the same
  15 deg/s, so it matches what the developers intended. It needs no fix; tested at high FPS, no whirl.
- `WhirlwindTransporter` and `HubWhirlwind` have no per-tick yaw step.
- In the level Blueprints searched so far, `S3BalloonTransporter` is only referenced from
  `LS326_ScorchsPit/.../LS326HunterEscapeController`. Its hook registers, but it hasn't been
  seen running in game.

**Status**: fixed, verified (2026-09-18, high FPS, Spyro 1 balloon): only a slow drift during
the fade in, no whirl. UE4SS.log: `balloon camera spin hook registered` for both classes, with no
hook errors. `S3BalloonTransporter_C` is hooked again on each level load, because its class is
recreated each time; that's expected.
