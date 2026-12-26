# A tapped charge is shorter at high FPS

Found 2026-12-25 in mirror play (30 FPS and a fast copy on one pad): a charge tapped in mid-air from a standstill covers
about 25 units less at ~300 FPS. On the ground too. The game's own bug, no fix of the mod touches it.
Status: cause found in the recordings and the bytecode; `FIX_CHARGE_RELEASE` matches 30 FPS at 320 in the test room, long charges and repeated presses included.

## Cause

`GA_Spyro_Charge` keeps every charge going for a minimum time, `WaitForMinTimeElapsed`: `WaitDelay(0.2)`, which sets
`MinTimeElasped` (their spelling) when it fires. While the button is up, `Charge_Update` (Spyro's tick) asks the ability to end in every frame,
and `RequestAbilityEnd` refuses until that flag is set. Whole frames are lost at three places:

| | 30 FPS | 300 FPS |
|---|---|---|
| first frame: the delay starts at its end | 1/30 s | 1/300 s |
| the delay, rounded up to frames | 6/30 s | 0.2 s |
| the frame that ends it still accelerates | 1/30 s | 1/300 s |
| shortest charge | **8 frames, 0.267 s** | **0.21 s** |

A charge held longer than that ends one frame after the release: N + 1 frames at 30, the hold plus 1/300 s fast.
So it is not "two frames after the release": after a hold of 3, 4 or 5 frames a 30 FPS charge goes on for 5, 4 or 3 more, 8 in all.

## Measured

Every charge from a standstill without the stick, both games on one pad (mirror sessions `20261225_102004` and `20261225_104706`, LS301).
Time is from the press to the top speed; the speed climbs 1000 units/s each second in both games.

| held (1/30 s) | charges | time 30 / fast | top speed 30 / fast | distance 30 / fast |
|---|---|---|---|---|
| 3 to 6, air | 7 | 0.267 / 0.208-0.210 | 267 / 208-209 | 73.3-105.8 / 57.1-65.4 |
| 3 to 5, flat ground | 9 | 0.266-0.268 / 0.210-0.212 | 267 / 209-213 | 48.9 / 32.3-33.3 |
| 7, air | 1 | 0.267 / 0.239 | 267 / 236 | 87.7 / 75.9 |
| 7, ground | 1 | 0.267 / 0.241 | 267 / 239 | 48.9 / 40.6 |
| 8, air | 1 | 0.300 / 0.274 | 300 / 273 | 106.9 / 99.2 |
| 10, ground | 1 | 0.366 / 0.337 | 367 / 335 | 86.1 / 73.5 |

Left out: a tap that began on the ground and left it, two that ran into something, and two that reached the 358 cap in the air.

## Fix (`fixes/chargerelease.lua`, `FIX_CHARGE_RELEASE`)

A hook on `WaitForMinTimeElapsed` hands over the ability. Above 30 FPS the fix keeps `MinTimeElasped` false until the next frame is the one
that ends the charge at 30 FPS: 8/30 s after it began, or 1/30 s after the release if that is later. The game then ends it by itself.
Crashes, jumps into a glide and the super charge do not read the flag. If the fix stops midway it sets the flag, so a charge can always end.

The property (`mod_chargerelease_props.lua`) runs it on a model of the ability at 60 to 500 FPS and holds of 3 to 14 thirtieths. The model's
own 30 FPS charge gives the 8 and N + 1 frames above.

## In the game

`tools/tests/game/charge_release.ps1` in LS102's test room, 30 against 317-320 FPS, vsync off, 5 runs each, 2026-12-25
(fix on `20261225_114618_697_sync-l2`, off `20261225_114618_855_sync-l2`; off again `20261225_121500_975_sync-l2`,
the same within 1 unit, all six checks showing the bug):

| | 30 FPS | fast, fix off | fast, fix on |
|---|---|---|---|
| tap in the air, top speed | 266.7 | 206.5 | 265.6 |
| tap in the air, distance | 83.4 | 60.5 (-27%) | 85.1 (+2.1%) |
| tap on the ground, top speed | 266.7 | 206.6 | 265.9 |
| tap on the ground, distance | 48.9 | 31.6 (-35%) | 48.7 (-0.5%) |
| 0.3 s hold in the air, top speed | 333.3 | 303.2 | 334.5 |
| 0.3 s hold in the air, distance | 94.2 | 88.9 (-5.7%) | 95.7 (+1.6%) |

- **The first runs' "+10% and +12.5% in the air" was the test, not the fix.** Its clock counted the tick that sends the jump, so at 30 FPS
  the jump key was held for 2 frames instead of 3 and the charge began one frame earlier. The lower jump landed sooner, and in the
  air a charge keeps nearly all its speed, so each 1/30 s was worth 9-11 units. Times now count from the end of that tick; frame by frame
  the two games then follow one path.
- One 30 FPS airhold of the fix-off run went 79.00 and landed after 0.400 s; the other 14, in three runs of the test, went 94.2 and 0.433 s. The table leaves it
  out (the test's own mean, 91.2, does not, so its airhold distance check failed). Probably the jitter below.
- Distances are checked at 4%, between the fix's largest error (2.1%) and the bug's smallest (5.7%).
- What is left in the air (+1.5 to 1.8 units): while the button is held Spyro falls faster (1078 against 755 units/s2), and the frame after the
  release still does at 30 FPS. He lands about 0.01 s later at 320 after a tap. Not corrected.

Still to do: vsync on, a regression entry, a clip and the README line.

## The first version made long charges too long in pad play (2026-12-25, session `20261225_150626`)

With the fix on, all 14 full-speed ground charges both games let go of together went on for 0.20-0.27 s after the release in the
fast game, against 0.032-0.035 s at 30 FPS (also session `20261225_142625`). Taps lasted the hold plus 8/30 s and reached 358 in the air instead of 267.
14 of the session's 48 partings were this.

**Cause.** A press event during a charge calls `WaitForMinTimeElapsed` again: the flag goes back to false and one more 0.2 s delay
starts, but the delays already running are not cancelled, and each still sets the flag. With the event sent every frame, the flag is
true from 0.2 s after the first press on, so at 30 FPS the repeats change nothing. The fix took each call for a new charge and
waited 8/30 s from the last one. The room test sent one press per charge and could not show it.
That a held pad button repeats the event is inferred from the session's times; it was not logged with a pad.

**Now** the fix keeps the start of every delay still running, and the oldest one decides. The property sends the press once or every frame;
the game test has `airtaprep`, `groundrun` (0.8 s) and `groundrunrep`.

| 320 FPS, fix on, `20261225_154503_222` | 30 FPS | fast |
|---|---|---|
| tap in the air, press repeated: distance | 83.38 | 85.21 (+2.2%) |
| 0.8 s on the ground: distance | 300.69 | 301.15 (+0.2%) |
| the same, press repeated | 300.69 | 301.20 (+0.2%) |

At 144 FPS (`20261225_155427_656`) all twelve checks pass too: 0.0% and +0.1% for the 0.8 s charges, at most +3.5% for the others.
A second run at 320 (`20261225_154503_976`) failed `airtap-distance` by +4.6% against 4%, because of the 30 FPS side:

**The odd 30 FPS run is frame jitter** (73.28 instead of 83.38, also the 79.00 above). Its trace has one frame of 33.36 ms where the others
have 33.33; the jump's zero-gravity rise then ends one frame sooner (vertical speed 152.6 against 183.9 in that frame), he lands a frame earlier
and loses 10 units. It came in 2 of the 4 runs of 2026-12-25 afternoon, once each, and moves the 30 FPS mean by 2.4%.

**On the player's own inputs** (`mirror_case.ps1`, cases 13, 56, 70 and 91 of session `20261225_150626`, fix on, 30 and 320): after a
long ground charge the speed starts to drop 0.033 to 0.041 s after the release at 320 (two releases, case 56) and 0.033 at 30; the first
version held it 0.20 to 0.27 s. Cases 13, 56 and 91 do not part beyond timing noise. Case 70 parts by 25 units at 0.38 s, before any
release, and its runs ended before its releases, so it says nothing about them. The 320 runs reached 192 to 261 FPS on average.

## Not this: watcher cases 13 and 14 of `20261225_104706`

No sync was near: the last nudge was 12.6 s before case 13 and 4.3 s before case 14.

- **13** (358 against 181 in the air): the button is held in both games and stays held. The fast game drops from 358 to 162 in one frame
  (246.611 s, vertical speed unchanged at 190), then speeds up again: he brushed something upright. The 30 FPS game passed about 3 units
  beside that spot and 11 higher. The two were already ~29 units apart. What he touched is not known.
- **14** (269 against 94 on the ground): both games let go of a full charge at 253.12-253.18 s and hit the same place. The fast one hits it
  twice (370 to 212, 211 to 109), the 30 FPS one once, 8 units to the side. The frame that ends a charge carries the 30 FPS game about 14
  units further at 459 units/s, so this bug adds to the gap, but the speeds differ because of the contact.
