# World-origin recentering (roadmap item 6)

**Verdict (2026-12-12): no-go as a fix for now.** Rebasing the world onto the current level does what it
promises for rounding: uncapped, Spyro and a Stone Hill ram move much closer to 30 FPS with the rounding fixes
switched off. But it breaks the game's own AI. A ram rebased at **30 FPS** starts a move and drops it every
~1.4 s, where the unrebased game walks it off normally. On top of that, every level streamed in after a
rebase lands 300,000 units away unless the origin is put back first. So the existing per-bug fixes stay. The
probe keeps the experiment (`tools/origin.lua`) for a second attempt that loads levels already rebased (end
of this doc).

## Why it should help

Levels stream into one persistent world on a 300,000-unit grid (`docs/probe.md`, level streaming). There,
float32 positions step by 1/32 unit, and every "position rounding" bug comes from a per-frame move that is
a fraction of that step (`sliding-walking.md`, `npc-stalls.md`, Buzz, Sheila, the charge wall stall, the
Skelos lizard). Near the origin the step is 32 to 256 times finer:

| distance from the world origin | float32 step | braking sticks above | ram (a = 512) stalls above |
|---|---|---|---|
| 262,144–524,288 (today's levels) | 1/32 | ~80 FPS | ~181 FPS |
| 8,192–16,384 | 1/1024 | ~450 FPS | ~1,020 FPS |
| 2,048–4,096 | 1/4096 | ~900 FPS | ~2,050 FPS |
| 1,024–2,048 | 1/8192 | ~1,280 FPS | ~2,900 FPS |

(Braking sticks where 100·dt² < step/2; a move from rest rounds to zero where a·dt² < step/2.) Half the tour's
stops are within 2,048 units of their level's `LevelTransform`. Recentered, everything below 16,384 units
is clear of the 320 FPS cap. Beyond that, braking can still stick at 320 (100·dt² < 1/1024 needs dt > 1/452).

## How the rebase was driven

`tools/origin.lua` in the probe (command channel, `docs/probe.md`):

- `origin level|set x y|reset` calls `UGameplayStatics::SetWorldOriginLocation`.
- `originreport` reports the origin, Spyro's mode, the camera distance, and every character's distance from
  Spyro plus the count falling.
- `origincheck` watches the level for 3 s, rebases, watches for 3 s, then walks forward 1.5 s and stops.
- `originfollow on|off`: the streaming workaround below.

`lib/levels.lua` now subtracts the world origin (`GetWorldOriginLocation`) from `LevelTransform`, so
level-relative positions, the replay's start spot and traces, the quicksave and the tour stay right in a
rebased world. `tools/replay.lua` re-reads the level placement while it places and settles Spyro, because
follow mode moves the origin during a replay's sublevel reload.

Game tests (coordinator, `docs/gametest.md`): `tools/tests/game/origin_step1.ps1` and `origin_step2.ps1`.

## Step 1: the rebase itself (Cloud Temples, LS224, 60 FPS; 2026-12-12)

The run landed in LS224 rather than Stone Hill (the coordinator's `-Level` cannot cross games; the scripts
now swap to Spyro 1 themselves). The origin moved by (−300,000, −300,000, 0).

- **Applied on the next tick** (0.016 s): the request is a `RequestNewWorldOrigin`, applied at the start of
  the world's tick.
- **Spyro, camera, characters:** all 45 characters were where they should be, minus the shift (median 0.00
  units, max 10.5: a rock spitter that was moving anyway). None falling. Spyro did not move. Camera
  distance stayed 149.8.
- **Walking and braking:** forward for 1.5 s covered 368.9 units at 268.5 (top speed), with z flat to the
  hundredth. Released, he stopped in 0.183 s. Spyro ended at (−3701.083, 2506.672): positions now carry
  finer fractions.
- **The broken part: streaming.** A probe reload (`LS224_design`, `_Enemy`, `_Loot` streamed out and back in)
  brought every character back at a median **422,723 units** from Spyro (√2·300,000 = 424,264), with 27 of
  45 falling. UE 4.19 offsets a newly added level by the world origin only through `WorldComposition`, which
  the game does not use. So a level added after a rebase is placed at its `LevelTransform` as if the origin
  were still zero. `origin reset` afterwards moved those characters a further 300,000 away. Any level load or
  replay reset after a plain rebase is therefore broken.
- Not checked: particles and a cutscene by eye. The test's screenshot came out as the UE4SS console, not the
  game, so that code was dropped.

## The streaming workaround: follow mode

`originfollow on` checks `World.StreamingLevels` every frame. While any level wants a visibility or load
state it does not have yet, it puts the origin back to (0, 0, 0). Once streaming has been quiet for 0.2 s, it
rebases onto the `LevelTransform` of the level Spyro is nearest. `SetNewWorldOrigin` refuses while a level is
mid-`AddToWorld` and retries on the next tick, so the two never overlap.

Verified in the step-2 run (Stone Hill):

| event under follow mode | origin after | characters within 30,000 of Spyro | Spyro |
|---|---|---|---|
| replay sublevel reload (3 replays) | (300000, −300000) again | 26/26 | walking |
| probe `reload` | (300000, −300000) | 26/26 | walking |
| `travel LS103` | (−300000, −300000), Town Square's | 25/25 | walking at the arrival spot |
| `travel LS102` back | (0, −300000), this load's Stone Hill | 28/28 | walking at the arrival spot |

That was 7 returns to zero and 8 rebases over the run, with no crash. Stone Hill came back at a different
`LevelTransform` (0, −300,000 instead of 300,000, −300,000), and follow mode tracked it. **Cost: 0.53–0.57 ms
per frame** for the Lua walk of `StreamingLevels`, too much to ship as it is (the whole fix mod costs
0.2–0.45 ms, `frame-rate-ceiling.md`).

## Step 2: rounding fixes off, uncapped, with and without the rebase (Stone Hill, LS102; 2026-12-12)

Take `LS102_20261116_233040` (the ram take of `npc-stalls.md`). The fix mod in the test checkout had
`fixes/walking.lua` (braking, acceleration, wall slide, step-up) and `FIX_NPC_WALK` switched off. The probe
was loaded, so "320" ran at 232–258 FPS.

**Spyro**, horizontal gap from the 30 FPS recording (units). "Creeping" counts seconds on the ground at
0 < speed < 20: the braking slide.

| run | FPS | gap at 2 / 3 / 4 / 5 / 6 s | max gap to 7 s | creeping (recording 0.20 s) |
|---|---|---|---|---|
| rebased, 30 FPS | 30 | 15.3 / 4.5 / 8.9 / 0.1 / 9.0 | 15.3 | 0.20 s |
| unshifted, uncapped | 254 | 9.7 / 19.7 / 34.7 / 34.4 / 43.7 | 47.1 | 1.06 s |
| unshifted, uncapped again | 258 | 22.2 / 13.4 / 19.6 / 2.7 / 9.5 | 23.5 | 0.68 s |
| **rebased, uncapped** | 232 | 5.8 / 6.0 / 1.4 / 7.3 / 26.5 | 30.4 | **0.35 s** |

- Rebased at 30 FPS the take replays like the recording (final gap 0.6). The ~15 units at 1.5–2.5 s is the
  replay's own noise floor (the walk-off turn snap, `sliding-walking.md`). So the shift does not change
  30 FPS play.
- Rebased uncapped, Spyro stays within the noise floor (≤ 8 units) up to 5.5 s, and creeps for a third as
  long as unshifted. After 6 s it misses a jump that the recording makes (the 7–8 s ledge: apex 398 against
  469), falls into the lower area and ends 1,905 units off. That is ordinary divergence on one run, not a
  collision fault: z and mode look normal around the fall.

**The ram** (`BP_CES1015_Ram_681`): speed after each start from rest, at +0 / 0.05 / 0.1 / 0.2 / 0.3 / 0.4 s:

| run | start | speeds |
|---|---|---|
| recording era, 30 FPS (2026-11-19) | 1.53 s | 17 / 51 / 68 / 119 / 169 / 180 |
| unshifted, 254 FPS | 1.55 s | 5 / 21 / 36 / 70 / 104 / 138 |
| unshifted, 258 FPS | 1.66 s | 4 / 16 / 30 / 88 / 136 / 176 |
| **rebased, 232 FPS** | 4.03 s | 2 / 29 / 56 / 105 / 158 / 208 |
| **rebased, 232 FPS** | 1.48, 2.76 s | 3 / 0 / 0 / 0 / 0 / 0, twice (move dropped) |
| **rebased, 30 FPS** | 1.53, 2.97, 4.40 s | 17 / 0 / 0 / 0 / 0 / 0, three times (move dropped) |

- **Precision works.** When the rebased ram does walk, it accelerates like 30 FPS (≈ 515 units/s² over
  the first 0.2 s, against 512 at 30 and 325–420 unshifted uncapped) with `npcwalk` off.
- **The AI breaks.** Rebased, at 30 as well as uncapped, the ram's first moves get one frame of speed and
  stop, again every ~1.4 s. Unshifted at 30 it walks off normally. The ram has no movement Blueprint of its
  own: it runs the native `FalconEnemyComponent` state machine, which wanders around a stored origin
  (`docs/probe.md`, "Random"). The likely cause is a world-space home or goal recorded when the level loaded
  (at origin zero) that the shift does not move, so every move asks for a point 424,000 units away and is
  dropped. **Not verified** (the component's vector members were not read). Any Blueprint or native state
  holding a world position is exposed the same way: patrol targets, `RespawnLocation`, quest walk targets,
  the transporter's `BaseLevelPosition`.

## What broke, in short

1. Levels streamed in after a rebase ignore it (fixed by follow mode, at 0.55 ms a frame in Lua).
2. World positions the game stored while the origin was zero are 300,000 off after the rebase: the ram's
   moves are dropped even at 30 FPS. This is the blocker.
3. Probe tools that took `LevelTransform` as the placement (fixed in `lib/levels.lua`; `tools/replay.lua`
   re-reads it while placing).

## Next attempt, if anyone takes it up

Rebase *before* the level's actors exist, so whatever they store is already in rebased coordinates:

- Keep the origin on the level being travelled to for the whole load, and adjust each new
  `LevelStreamingKismet`'s `LevelTransform` by −origin before it streams in.
- Or move the grid: the GlobalTransporter's `BaseLevelPosition` (−300,000, −300,000, 0) and `LevelOffset`
  300,000 decide where levels are placed. Placing the destination level at (0, 0) needs no rebase at all.
  Neighbours a homeworld keeps loaded would have to stay clear of it.

Either way, re-run `origin_step2.ps1`. Then check the ram moves at 30 FPS, a Spyro 3 quest walk, a respawn
at a checkpoint, and the transporter, all rebased, before trusting it.
