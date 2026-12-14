# Replay world state: power-up gates and wandering NPCs (2026-12-13)

A level replay restores Spyro's input, the characters' start positions (`lib/actorstart.lua`) and broken
chests, but two things still made Zephyr takes play differently from their recordings even at 30 FPS:
the superflame gate stayed dark, and the cowleks wandered elsewhere. Both are now carried by the take.

## Power-up gates (Spyro 2): the spirit count

**Mechanism** (bytecode, `AbilityGate_Base`):
- A gate with `ActiveOnStart` false starts hidden, `AbilityState` 0.
- Its tick (0.1 s interval) runs `AbilityInactive`, which reads the game state's
  `get player inventory item count(WatchEnum)`; when the count reaches `WatchEnum_Value` it calls
  `Initialize_Ready` (state 1, lit). 2 = starting up, 3 = granted (lasts `AbilityTimer`).
- Every Spyro 2 gate watches `EIT_S2SpiritParticle` (24). Spirit particles (`BP_S2_SpiritParticle`) come
  from killed enemies (in Zephyr the Breezebuilder parrots 2–9) and call `add item to player inventory(24, 1)`
  → the game state's `Add Spirit Particle`.
- The count lives in the game state's `checkpoint save - s2 spirit particles`
  (`saveDataList[1].itemParamList.saveParams[1].paramValue`), is cleared on a level load and is outside the
  sublevels, so the replay's sublevel reload neither clears nor restores it.
- Spyro 3 gates are active on start; Spyro 1 has none. Nothing to restore there.

| Level | Gate | Count | Level | Gate | Count |
|---|---|---|---|---|---|
| LS202 | superfly | 10 | LS214 | superjump | 14 |
| LS203 | supercharge | 8 | LS215 | superflame | 20 |
| LS204 | superjump | 11 | LS216 | supercharge | 14 |
| LS205 | supercharge (ART_MASTER) | 18 | LS217 | superfly | 2 |
| LS206 | superflame | 11 | LS218 | invincible | 18 |
| LS207 | superflame | 14 | LS223 | superjump | 20 |
| LS211 | superfly (Enemy sublevel) | 15 | LS224 | ice breath | 21 |
| LS212 | invincible | 16 | LS225 | superfly-flame | 1 |
| LS213 | superflame (`AbilityGate_Superflame_2342`) | 2 | LS226 | supercharge | 15 |

**Why the replay left it dark:** the take starts with the parrots that were dead at recording time kept
dead, so a replay after a game restart (count 0) can never collect the particles the recording had.

**Fix (`lib/replaystate.lua`, config `REPLAY_WORLD_STATE`):** recording writes
`replay_<take>_state.txt` (`spirit=N`); a replay and a reset write that count back before and after the
sublevel reload (in-place write of the save param; fallback: clear + `Add Spirit Particle` N times), and
log the gates' states at play start. Measured (fact tests `20261213_000347_043`, `20261213_011833_381`):
count 0 → gate 0; write 2 → gate 1 within a gate tick; survives the reload; write 0 + reload → gate 0.
Replay of `LS213_20261119_151043` without the file: gate 0 at the end; with `spirit=2`: lit at play
start, granted (3) when the take walks through it.

Every gate uses the same count, so this covers superfly, supercharge, superjump, invincible and ice
breath too. A gate already used (granted and expired) is not a separate state to restore: it re-lights
from the same count.

## Wandering NPCs: requested moves fed back

**Where the randomness is:** cowleks (`BP_Cowlek_C`) wander through the `FalconEnemyState_Cowlek_Wander`
state (`MovementMode` 10, `EFalconMovementMode::Wander`). The steering is native in `FalconEnemyComponent`
(Wander turn/straight times, turn rate; offsets 0x170–0x1C0) and draws from the CRT `rand()`
(`api-ms-win-crt-utility`, per-thread state). There is no reflected seed, target or event to hook, and
`srand` would reseed every other `rand()` user on the game thread, so seeding was ruled out.

**What can be fed:** the wander writes the character movement component's `RequestedVelocity` and
`bHasRequestedVelocity` each frame (about 1650 units/s long, normalized by the CMC to walk speed), and the
CMC consumes them in the next frame's movement. Writing them after the AI and before the movement makes
the cowlek walk the recorded direction **with the game's own acceleration and walk speed**: the movement
under test is untouched, only the choice is replaced. Writing a request into a cowlek that is not in
Wander does nothing (it stays put), so only Wander frames are fed.

**`lib/npcmoves.lua` (config `REPLAY_NPC_MOVES`, a class list, `{ "BP_Cowlek_C" }`):**
- Recording writes `replay_<take>_npcmoves.csv`: per frame and character, its state, the flag and the request.
- A replay feeds each character in Wander the recorded request at the take's time. Takes recorded before
  this have no such file: the moves are derived from the recording's `_actors.csv` (velocity of the next
  frame × 30, fed only while walking below 80 units/s), which is what the proof below used.
- Log: `replay: npc moves: feeding N character(s) ... (recorded|derived)` and `frames fed: ...` at the end.

## Proof: `LS213_20261119_151043` (flame, superflame, charge cowleks)

`tools/tests/game/npcmoves_proof.ps1` (requests `20261213_013939_649`, `_776`, `_833`), `spirit=2` in all
runs. Gap = largest distance from the recording per cowlek (`Compare-ReplayActors.ps1 -Class Cowlek`).
The recording knocks cowleks back 5 times (c04 3, c05 2).

| Run | Feed | Gaps (units, 7 cowleks) | First > 5 units | Knockbacks | Gate at end |
|---|---|---|---|---|---|
| 30 FPS #1 | off | 575, 352, 317, 268, 265, 264, 238 | 0.07–1.93 s | 3 | granted |
| 30 FPS #2 | off | 553, 541, 526, 245, 238, 228, 137 | 0.07–1.93 s | 5 | granted |
| 30 FPS #1 | on | unhit 9–14 (c01 12.6, c02 10.0, c03 13.5, c06 9.1, c07 32); hit c04 41, c05 701 | unhit 1.8–3.5 s | 4 | granted |
| 30 FPS #2 | on | unhit about the same; c04 565 | | 1 | lit |
| uncapped | on | unhit 8–16, c07 27; hit c04 188, c05 226 | | 5 (c04 3, c05 2) | granted |

- **Unhit wanderers now repeat** to about 10–15 units (before: 137–575, parting within 2 s), at 30 FPS
  and uncapped. Their gaps still grow slowly after 2–3 s (the request is fed, not the position, so frame
  pacing noise accumulates); that is the replay's noise, not a wander choice.
- **Cowleks Spyro hits do not repeat reliably** (c04/c05): after a hit they leave Wander (knockback, flee,
  return), which is not fed, and a hit that lands a few units elsewhere sends them elsewhere. Knockbacks
  landed 5/5 uncapped, 4/5 and 1/5 in the two 30 FPS runs. c07 parts at 0.03 s in some runs (its first
  derived frame; probably the start placement).
- **The superflame happens** in every run with the state file (gate lit at play start; granted when the
  take passes it), and without it after a restart it never does.

## Random state choices, and every character with random AI (2026-12-13)

**The second kind of randomness.** The cowleks' randomness is their Wander steering. The Seashell Shore
diving duck (`BP_CFS3339_DivingDuck_C`) has another kind: its states' triggers set `bChooseRandomNextState`.
After 3.333 s of `State_FodderIdle` it draws Idle 25, Idle_Alt 25 or Wander 50 (an Idle draw re-enters
Idle). After 1.701 s of Wander it draws again from the same set. So whether and when it walks off is a draw
every 3.3 s. In the 13.1 s regression take, 30 FPS runs sent Duck_02 off at 1.9, 5.2 or 11.4 s, or not
at all, and the fixed `diving-duck` entry FAILed on such a run (`npc-stalls.md`). This is the same CRT
`rand()` as the wander, but feeding the moves cannot fix it: the draw decides whether there is a move at all.

**Every character with random AI** (`tools/Scan-RandomStates.ps1`, ~6.5 min over all 1438 Blueprints that
name `FalconEnemyStateComponent`; characters also live in level plugins, like the cowlek in
`Levels\LS213_Zephyr`). It writes `lib/randomstates.lua` (generated, committed) and
`build\scan\random-states.txt`:
- 141 classes with a random state choice (169 triggers). In 43 of them the draw chooses between moving and
  standing, or between routes: fodder Idle/Wander (duckling, slug, rabbit, kiwi, turtle, beetle, the diving
  duck, ...), Spyro 2's ladybug, snakes, pigs and peacocks, patrol-or-idle (ice-pick and Pyradama rhynocs,
  gardener, bomb tosser, scorpions, giant crab, mosquito, flying beaver), alternative routes (ninja rhynoc
  MoveTo/MoveToAlt, Scorch's MoveCW/CCW, vulture and shark patrols, the tractor and bear rides, Spyro 1's
  gnorc sentry). The other 98 only draw idle variants, which shift when the next move or attack starts.
- 25 classes with a Wander state, including every fodder class through `BP_Base_Fodder_C`.
- The list for the defeat matrix: `side-session-notes\...\random-ai-characters.md`.

**Fed back** (`lib/npcmoves.lua`, config `REPLAY_RANDOM_AI`, on by default): every character whose class
chain is in the table is recorded with the take, with one more column per row:
- `sn`: the state's own name (`GetStateName`, which the triggers choose by).
- `k`: an entry counter. In a state that holds a random trigger, a re-entry is seen as its
  `GetCurrentStateTime` going back, since an Idle-to-Idle draw changes no component.

In a replay, each state entry the character makes is paired in order with the recording's next entry from
the same state (time drift does not matter; a non-random change such as a hit, Alert or the player coming
close resyncs it within 1.5 s). When the pair drew different options of one random trigger, the character
is put into the recording's choice at once (`FalconEnemyComponent.BP_ChangeState_StateComponent`, forced).
The request the drawn state's AI already wrote for that frame is cleared. Otherwise a Wander draw moved
the duck for one frame, a counted start at 30 FPS. Only the outcome of the draw is fed, never when a
trigger fires, so the AI's timing at each framerate stays the game's own.

The wander moves are fed as before, with two changes:
- The request's length is rescaled to the frame time, as the AI's own is (walk speed over frame time:
  2,001 at 30 FPS, 13,700-20,100 at ~250), so it changes every frame at a high cap and npcwalk's
  live-request test still sees the move.
- The direction is interpolated between recorded frames.
- **Not above npcwalk's cap.** Both mods run once a frame from `LoopInGameThreadAfterFrames`, and the fix
  mod loads first (alphabetically; neither is in `mods.txt`). Above the framerate where `fixes/npcwalk.lua`
  corrects a class (`sqrt(16 * MaxAcceleration)` on the 1/32 grid: 40 FPS for the duck, 181 for a cowlek),
  npcwalk would correct the walk for the AI's own request, and the feed would then swap in another
  direction.
  - With the wander fed at ~200 FPS, the duck was at 20-51 units/s after 0.5 s and topped out at 49-67.
  - With it not fed, it was at 43-51 units/s and reached 67 every time; 30 FPS gives 43-54.
  - So above the cap the wander is not fed: `replay: npc moves: Duck_02's wander not fed above 40 FPS`.
    The choices are still fed, so moves still start at the recorded times; only the walk's direction is
    the AI's own.
  - Making the probe load before the fix mod would remove the conflict, but it would change what every
    probe tracker reads (Spyro's velocity before the fix mod's writes), so it was not done.

Log: `replay: npc moves: Duck_02 chose Idle_Alt at 5.18 s, fed the take's Idle` (the first 20 per run),
and the end-of-run summary gives the number of choices per character.

**Offline:** `lua tools\tests\npcmoves_test.lua` models the duck's AI (seeded draws, re-entries, Wander
requests), records it at 30 FPS and replays it at 30 and ~320 with other seeds:
- Every entry matches, including with the replay's timers 0.3 s apart.
- No request is left after a fed choice, and fed requests change from frame to frame at 320.
- An Alert is never forced or undone.
- With the feed switched off, it reports 34 failures.

**In game:** take `LS305_20261213_194518` (25.3 s, `npcwalk_take.ps1 LS305,DivingDuck_C,700,25,0`, Spyro
700 units from Duck_02). The recording sends Duck_02 off at 8.47, 13.60 and 22.10 s. Replays with the
fed choices (requests `20261213_193830_784`, `195010_291`):

| run | Duck_02 walks off at |
|---|---|
| 30 FPS (two runs) | 8.70 / 13.87 / 22.44 and 8.72 / 13.89 / 22.49 |
| ~200 FPS (six runs) | 8.53-8.57 / 13.60-13.64 / 21.99-22.02, every run |

The 30 FPS runs' AI timers run ~0.25 s behind the recording's from the start, and the pairing absorbs
that. In the same runs, about 20 other characters had choices fed: sailor, swimming and seashell rhynocs,
and the octopus (2-7 a run each). Five more runs since (smoothed steering, then the cap) also put Duck_02 off at 8.5 / 13.6 / 22.0 s, 16 of 16 in all. Regression `diving-duck` on this take: fixed PASS (Duck_02 at 8.54 / 13.62 / 21.98 s, t90 0.64 / 0.63 / 0.97; request `20261213_202428_642`), fix off FAIL (no walk; `202428_789`). Before the in-order pairing and the request clearing, two 30 FPS runs
still went their own way (Duck_02 at 1.92 / 5.32 / 8.72 / 13.88 / 19.02 and at 5.32 / 21.55).
## Open

- A take recorded with this code (real recorded requests rather than ones derived from velocity) has not
  been made; it should tighten the unhit gaps. Ask the user for one fresh Zephyr take at 30 FPS: kill two
  parrots (or have the gate lit), superflame, flame and charge cowleks, no deaths or menus.
- Feeding the flee/return states (`FleeFromPlayer` 3, `ReturnToOrigin` 8) would make hit cowleks repeat
  if their flee direction is random too; not measured.
- Other wanderers: done 2026-12-13, every class with a Wander state or a random state choice is fed (section above).
