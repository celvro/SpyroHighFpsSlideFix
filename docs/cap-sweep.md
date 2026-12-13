# Cap sweep: at which framerate does a take start to differ? (`tools/Sweep-ReplayCaps.ps1`)

Roadmap tool 4. Replays one level replay take (`.claude/skills/level-replay`) at a range of `t.MaxFPS` caps
and reports, per cap, how far Spyro (and every other character) parts from the 30 FPS run, plus the first
cap past a threshold. A bug that only shows above some framerate (the Cloud Temples step edge above
~180 FPS, the 8-way walk snap) gets a number instead of "fine at 144, broken at 320".

```powershell
.\tools\Sweep-ReplayCaps.ps1 -Take LS224_20261212_210309 -Window 3.5 -Bisect
.\tools\Sweep-ReplayCaps.ps1 -Take LS224_20261212_210309 -Caps 30,120,0 -Analyze   # traces already on disk, game closed
```

- **Runs** go through the command channel (`Invoke-Probe.ps1 replay take=<id> cap=<fps>`), so the game has to be
  in the take's level with the probe loaded. Under the game test coordinator, queue a script that calls it
  (`tools/tests/game/capsweep_ls224.ps1` is one: `Request-GameTest.ps1 -Script tools\tests\game\capsweep_ls224.ps1 -Level LS224 -Timeout 1500`).
  Nothing in the probe changed for it: each run's trace already has `dt` per frame.
- **Caps** default to `30,60,90,120,144,180,240,320`; `0` is uncapped. The 30 FPS run goes first and is the
  reference (`-Reference Recording` compares with the take's own recorded trace instead).
- **What each run reached.** The machine may not make the cap (with the probe loaded it reaches ~186-280 FPS
  depending on the level). Every run's framerate is frames / sum of `dt`, and a cap it fell short of by more
  than 5% is labelled `320 (ran 248)`. The threshold line gives both, and `-Bisect` works in reached framerates.
- **Per run** (all time-aligned: the reference is interpolated at every frame of the run):
  `gap` the largest 3D distance from the reference and when, `>5`/`>25`/`>100` when it first passed those,
  `final` the gap at the end of the compared span, `stall` seconds Spyro stood (speed < 20) while the reference
  moved (> 150), `npc`/`parted` the largest gap of any other character (the replay's `_actors.csv`) and how many
  parted by > 5. `-Actors` also writes `tools/Compare-ReplayActors.ps1`'s full report per cap.
- **Pass/fail**: `-Metric Gap|Final|Stall|Npc` against `-Threshold` (25 units, or 0.2 s for Stall). A cap fails
  when any of its `-Repeat` runs fails. `THRESHOLD:` names the first failing cap and the highest passing cap
  below it; a cap above it that passes again is called out (flaky bug, or a band rather than a threshold).
- **`-Window <s>`** limits every number to the first seconds of the take. Replays are free-run, so after the
  first real difference everything is drift; a window just past the spot under test keeps a long take usable.
- **Noise floor**: the 30 FPS run against the recording (`Noise floor` line). Should be well under a unit; a cap
  whose gap is near it is not a finding.
- **`-Bisect`** then runs caps between the highest passing and the first failing one (`-BisectStep 10`,
  at most `-MaxBisect 4` more caps).
- Output: `build\capsweep\<take>_<stamp>\report.txt` (what it printed) and `runs.csv` (one row per run with the
  trace path).

## Validation: Cloud Temples ramp beam (`FIX_STEP_UP`, 2026-12-12)

Take `LS224_20261212_210309` (charge up the first ramp into the bevelled beam at t 1.6 s; see
`docs/findings/charge-wall-stall.md`, "Bevelled step edges"), `-Window 3.5 -Repeat 2 -Bisect -MaxBisect 3`, one sweep with the
fix mod as committed and one with `FIX_STEP_UP = false`.

Both sweeps ran through the game test coordinator (fix on: 318 s, 16 runs). Judged on **`-Metric Stall`**: how long
Spyro stood at the beam while the 30 FPS run kept charging. That is this bug's signature. The gap metric picks up
smooth drift as well (with the fix on, the 3.5 s gap grows 5 → 13 → 18-30 units from 60 to 144 FPS), so at 25
units it failed both sweeps from 144. `-FromRuns` judged the same traces again without replaying them.

| cap (median FPS reached) | fix on: stall s (2 runs) | fix off: stall s (2 runs) |
|---|---|---|
| 30, 60, 90, 120 | 0, 0 at each | 0, 0 at each |
| 126 (bisect, fix off only) | | 0, **0.56** (from t 1.92) |
| 132 (bisect, fix off only) | | 0, 0 |
| 144 (133-144) | 0, 0 | **0.63**, 0 |
| 180 (115-180) | 0, 0 | **1.05**, 0 |
| 240 (71-225) | 0, 0 | 0, 0 |
| 320 (186-229) | 0, 0 | **1.01, 1.16** |

- **Fix off**: `THRESHOLD: first failing cap 126 (1/2 runs, Stall 0.56s); highest passing cap below it 120`.
  Stalls in 6 of 12 runs above 120 FPS, none at or below it. Every stalled run passed 100 units of gap by
  t 1.78-1.79 s (the beam is at 1.6 s). The `passes again at 132, 240` note is real: the stall is intermittent
  above the threshold, because whether a step-down lands on the 2.5-unit chamfer depends on where the frames fall
  (458 units/s / 126 FPS = 3.6 units a frame). So the threshold is lower than the ~180 FPS in
  `charge-wall-stall.md`, where 144 and 180 happened to pass.
- **Fix on**: `THRESHOLD: none - every cap within 0.2s`. No run stalled, up to 198 FPS reached.
- **Framerates**: the probe-loaded game reached 186-229 FPS at cap 320. Other sessions' work loaded the machine
  during the fix-on sweep: one "240" run averaged 53 FPS with a 197 ms frame, one "180" averaged 79. The `ran`,
  `med` and `worst` columns show this; judge such a run by `med`/`worst` before believing its gap.
- The two 30 FPS runs differed from the recording by 0.10 and 0.19 units (noise floor).
