# Frame spikes (cause found and fixed 2026-09-15)

Reported for 1.2.0: periodic hitches at high FPS, very visible even when idle and only turning the camera.

- **Cause: a `StaticFindObject` that finds nothing costs ~10–11 ms** (it scans the whole object array); one that finds its object costs ~0 ms. Measured 2026-09-15 12:38 (`UE4SS.log`, os.clock timing): druid montage and dragon `UpdatePrevActors` misses took 10–11 ms each; the mouse and dust hook lookups (hits) took 0.0 ms.
- 1.1.0 looked up the druid montage every 60 frames forever, on every level. 1.2.0 added the dragon function lookup on the same frame, so ~21 ms was lost every 0.4 s at 144 FPS. That was also the 12–27 ms profiler max spikes (present with or without the dragon fix, since the druid lookup always ran). GC and profiling overhead had been ruled out earlier that day (spikes unchanged with the collector fully stopped).
- First fix (at most 10 lookups after each new pawn) removed the hitches, but a slow Alpine Ridge load outlasted those lookups and the druids broke again.
- **Current fix, verified 2026-09-15 12:48–12:50:** nothing polls. `NotifyOnNewObject` on `/Script/Engine.BlueprintGeneratedClass` (`CharacterInputComponent_Spyro_C`, `BP_CPS1999_Playable_C`, `BP_CBS3012_FireDragon_C`) and `/Script/Engine.AnimMontage` (`AM_CES1035_GreenDruid_Casting_Up`) grants that fix 10 lookups (one per 60 frames), run from the tick; each also gets 1 lookup at startup. A found montage with no `Notifies` yet keeps retrying (found lookups are free), as does a found dragon function whose RegisterHook fails (capped at 200 failures).
- Verification log: no errors; druid notify patched at 12:48:31, 12:48:46 and 12:49:09 (the montage is recreated on each druid level load, and each load was caught); mouse and dust hooks registered 12:48:32; dragon hook registered 12:50:07 in Fireworks Factory. Druids and dragons worked, including Alpine Ridge after its slow load.
- Rule: never poll `StaticFindObject` for something that may not exist.

## Level hooks are registered once

**UE4SS keeps a Blueprint hook under the function's path, not its function object.** Its `ProcessInternal` callback matches every Blueprint call by name and outers. So a hook outlives a level load although the level's function object is replaced, and each further `RegisterHook` on the path adds another callback. UE4SS never drops the old one.

Until 2026-12-14 `lookup.hookLevelFunction`, `fixes/balloon.lua` and `fixes/dragon.lua` registered again on every load. After N loads the callback ran N times per call. The result was unchanged, because each callback acts once per frame and actor, but the cost grew with every visit.

Now `lookup.registerOnce` keeps the (path, callback) pairs registered this session. A load still changes the function's address, and the fixes still reset their per-level state on it, but `RegisterHook` runs only the first time it succeeds. The log says `hook registered` once and `hook kept` for each later load. `UnregisterHook` is not used.

`tools/tests/props/mod_lib_props.lua` checks all seven level fixes against a model of UE4SS's behaviour: exactly one callback per path after every load.

**In game** (`tools/tests/game/hook_once.ps1`, 2026-12-16, `PROFILE` on). One launch per fix: load the level, reload its sublevels, leave for the home world and return, then swap to another game and back. The function object had a new address after every step. The tick of every actor of the class is switched on, so the calls per 10 s window are steady.

| fix (level, actors) | first load | reload | leave and return | game swap | repeats | `hook registered` |
|---|---|---|---|---|---|---|
| barrel spin (LS314, 11) | 1100 | 1100 | 1100 | 1100 | 0 | 1 |
| lava lizard (LS212, 16) | 1600 | 1600 | 1602 | 1603 | 0 | 1 |
| sand block (LS305, 54) | 4300 | 4300 | 4300 | 4300 | 0 | 1 |
| barrel spin, registering every load as before | 1100 | – | **2222** | – | **1111** | 2 |

A repeat is a second call for one actor in one frame. Not run in game: the hooks of the balloon camera, fire dragon, Buzz and Sheila fixes. They register through the same function, and the property covers them.
