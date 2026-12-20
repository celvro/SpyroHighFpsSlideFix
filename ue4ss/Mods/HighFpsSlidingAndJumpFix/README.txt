High FPS Gameplay Fixes
=======================

Spyro Reignited Trilogy was made for 30 FPS. At higher framerates Spyro jumps lower, slides around,
charges and steers differently, and some things in the levels stop working. This mod makes the game
play the same at any framerate as it does at 30 FPS.

The mod changes nothing at 30 FPS, except for the camera lock fix below, which fixes a bug the game
has at every framerate.

Fixes, grouped by game. Numbers were measured in game: 30 FPS | high FPS before | after (with the mod).
High FPS is around 300 unless stated.

Spyro's movement (all three games)
- Sliding: above ~80 FPS Spyro keeps sliding slowly after you let go of the stick.
    Time to stop:  30 FPS under 0.2 s  |  before seconds, or until something stops him  |  after 0.1-0.2 s
- Stopping from full speed: Spyro (and Sheila) slide about 60% further.
    Stop distance at 320 FPS:  30 FPS 8.9  |  before 14.3  |  after 9.0
- Speeding up: Spyro gains speed unevenly, faster in some directions than others.
    Speed gained per second:  30 FPS 1000  |  before about 650 or 1300  |  after 1000
- Walking distance: walking covers up to ~2% more or less ground depending on which way the character faces.
    Bentley's ground speed at 320 FPS:  30 FPS 199.7  |  before 196.2-196.7  |  after 199.7-199.8
- Walking start: every character covers a little less ground getting up to speed (3-4 units each time).
    Sheila's 1 s walk and stop at 320 FPS:  30 FPS 254.1  |  before 249.7  |  after 254.2
- Letting go of the stick: Spyro's walks end about 8 units early (the frame after you let go is much shorter).
    Spyro's 1 s walk and stop at 320 FPS:  30 FPS 254.5  |  before 246.3-247.9  |  after 254.8-255.6
- Walking off: setting off from a standstill, Spyro turns differently, most of all when he turns right around.
    Furthest from the 30 FPS heading at ~300 FPS:  before 20 deg  |  after 2 deg
- Jump height: jumps and glide-end hovers don't go as high, so some ledges and glides are out of reach.
    Full jump:    30 FPS 84.6  |  before 79.7       |  after 84.7
    Charge jump:  30 FPS 74.5  |  before 68.7-70.4  |  after 74.6
    Glide hover:  30 FPS 48.9  |  before 42.5       |  after 49.0
- Glide distance: a glide goes up to 1% further or shorter depending on which way Spyro faces.
    Glide speed at 320 FPS:  30 FPS 367.4  |  before 364.0-370.7  |  after 366.8-366.9
- Glide start: a glide pressed early in a jump starts while Spyro is still rising, so it starts lower and ends shorter.
    Start height at 320 FPS:  30 FPS 68.0  |  before 62.9  |  after starts at the same moment as at 30 FPS
- Walls: Spyro can get stuck against a wall or pole he's running or charging along, until he turns away.
    Frames against a wall where he stops dead, 320 FPS:  30 FPS none  |  before 275 of 781  |  after 17 of 1213,
    each followed by a normal frame
- Small sloped ledges (e.g. Cloud Temples, the beam at the top of the first ramp): above ~180 FPS Spyro can't
  step up onto them and charges in place against the edge.
    At 320 FPS:  30 FPS steps up  |  before stuck 1.2-1.7 s every run  |  after steps up (6 of 6 runs)

Charging and the camera (all three games)
- Charge turning: Spyro's path swings wider in a charge turn.
    Path behind where he faces:  30 FPS 9.4 deg  |  before 12.1-12.5 deg  |  after 9.4-9.5 deg
- Mouse charge steering: the same mouse movement turns a charging Spyro much less.
    Turn speed:  30 FPS 181 deg/s  |  before about 42 deg/s  |  after 180 deg/s
- Camera in charges: the camera falls further behind Spyro in charge turns.
    Camera angle behind Spyro:  30 FPS 33.0 deg  |  before 36.5 deg  |  after 33.0 deg
- Camera lock in charges (fixed at every framerate): starting a charge with the camera a little to one side
  and turning away from it, the camera can get stuck swinging slowly beside Spyro. The game does this at
  30 FPS too, but at high FPS a much smaller angle is enough.
    Starting 12 deg off:  30 FPS locks on  |  before stuck  |  after locks on
    Starting 33 deg off:  30 and 144 FPS before stuck  |  after locks on at both
- Charge dust: the dust cloud behind a charge is gone at 60 FPS and above.
    Dust bursts per second:  30 FPS 30  |  before 0  |  after 29-31
- Flame breath: long, thin flame streaks stick out of Spyro's flame, pointing up or sideways.
    Stray streaks per breath at 320 FPS:  30 FPS none  |  before up to 2  |  after none

Characters and enemies (all three games)
- Slow to accelerate: characters that walk on their own can accelerate far more slowly, crawl or stand still.
  Fixed for every walking character; the cases where it broke something are listed under each game.
- Idle animation while running: a character that runs off from a standstill can keep its standing animation
  for the rest of the level (the Artisans gem thief, and any other character).

Spyro 1
- Freed dragons: at ~500 FPS Spyro's walk up to a freed dragon starts late and crawls.
    Arrives / turns to the dragon:  30 FPS 1.27 / 1.47 s  |  before late and slow  |  after 1.21 / 1.46 s
- Balloonist: after a balloon ride, the camera whirls around the balloon at the end of the loading screen.
    Camera turn speed at 320 FPS:  30 FPS 15 deg/s  |  before 160 deg/s  |  after 15 deg/s
- Stone Hill rams accelerate more slowly.
    Time to walking speed at ~250 FPS:  30 FPS 0.33 s  |  before 0.44-0.46 s  |  after 0.32 s
- Alpine Ridge wizards stop moving their stairs, doors and walkways after one spell at most.
    Spells that moved something:  30 FPS all  |  before at most the first  |  after all (78 of 78)
- Fireworks Factory fire dragons: the body sections bunch up behind the head, so they're much harder to hit.
    Gap between sections:  30 FPS 58-64  |  before 13  |  after 58-60

Spyro 2
- Sergeant Tub (Zephyr) never walks off his cannon after you first talk to him.
    Walk off at 220-300 FPS:  30 FPS ~300 units in 3 s  |  before ~10 units, then gives up  |  after the same spot
- Skelos Badlands lizards: in the orb mission, the lizard with the longest walk stops at two steps near the end.
    Time to walk its route:  30 FPS 6.9 s  |  160-210 FPS before 9.8 s, or stuck for good  |  after 6.8 s
- Gulp (boss) stands still instead of charging for most of the fight.
    First 45 s at ~400 FPS:  30 FPS 1493 units  |  before 212 units  |  after charges at 30 FPS speeds

Spyro 3: levels and bosses
- Buzz (boss) runs in place in his running attack, and can keep sliding after his rolling attack.
    Running attack distance at 320-550 FPS:  30 FPS 980-1100  |  before 0-930  |  after 970-1080
- Sheila in the Buzz fight stands still or crawls between her spots.
    Time to full walking speed at 380-550 FPS:  30 FPS 0.20 s  |  before 0.4-1.1 s or never  |  after 0.17-0.18 s
- Sunrise Spring head-bash egg: Spyro stands inside the hatched egg, then slides away instead of walking.
    Time to his spot at 240-320 FPS:  30 FPS 1.0 s  |  before ~5.5 s  |  after 1.25-1.5 s
- Moneybags' rocket (Evening Lake): the camera whirls around the rocket.
    Camera turn speed at 285 FPS:  30 FPS 15 deg/s  |  before 143 deg/s  |  after 15 deg/s
- Seashell Shore sand blocks (Sheila's turret section) drop into a stomped gap three times too fast.
    Drop time at 320 FPS:  30 FPS 0.87 s  |  before 0.27 s  |  after 0.87 s
- Bentley's Outpost push blocks move several times slower when Bentley pushes them.
    Time to push a block 200 units:  30 FPS 1.5-1.7 s  |  320 FPS before never (about 50 units in 4 s)  |  after 1.5-1.6 s
- Bamboo Terrace boulders and barrels (Bentley's section) spin ten times too fast.
    Spin at ~318 FPS:  30 FPS 300 deg/s  |  before 3184 deg/s  |  after 300 deg/s
- Frozen Altars roof lasers kill enemies far too fast.
    Burning a Clubber Rhynoc at ~300 FPS:  30 FPS 0.80-0.97 s  |  before 0.12 s  |  after 0.97 s
- Dino Mines tunnel rocks drop about ten times too fast.
    Fall speed at 300 FPS:  30 FPS 390  |  before 3930  |  after 396
- Lost Fleet: Hunter on his skateboard keeps sliding once nudged, e.g. while you talk to him after the race.
    After a small push at 320 FPS:  30 FPS stops within 0.5 s  |  before never stops  |  after stops within 0.5 s

Spyro 3: the other playable characters
- Held jump (Sheila, Bentley, Agent 9): with jump held they jump higher.
    At 320 FPS, Bentley:  30 FPS 34.5  |  before 37.4   |  after 34.5
                Sheila:   30 FPS 117.4 |  before 122.5  |  after 117.4
- Sheila's kick ends a little early, and she slows down less after it.
    Kick length at 120-320 FPS:  30 FPS 0.70 s  |  before 0.65 s  |  after 0.70 s
    Speed after a walking kick at 320 FPS:  30 FPS 106  |  before 196  |  after 107
- Sgt. Byrd: a quick tap of jump flaps him about 25% higher.
    Height of a tap at 290-306 FPS:  30 FPS 33.6  |  before 42.1-42.3  |  after 33.3-33.6
- Agent 9's blaster fires about 10% faster with fire held.
    Time between shots at 320 FPS:  30 FPS 0.367 s  |  before 0.335 s  |  after 0.367 s
- Sparx (Crawdad Farm and the other shooter levels): his shot fires a third faster, the Sweeper four times.
    Time between shots at ~300 FPS:  30 FPS 0.167 s  |  before 0.125 s  |  after 0.166 s
    Sweeper shots in 1.5 s at ~150 FPS:  30 FPS 44  |  before 176  |  after 45

How the fixes are tested
- Each fix was measured in game with a frame-by-frame logger, at 30 FPS and at a high framerate (usually
  320), with the fix off and on: those are the numbers above.
- About 40 in-game regression checks (recorded play replayed with the same inputs at 30 and 320 FPS, and
  scripted tests with real key presses) must match 30 FPS with the fix on and fail with it off. They run
  before every release.
- Over 200 automated tests check each fix against random framerates and inputs, and each one is also run
  with the original bug put back to prove it catches it.
- The tools and notes are on GitHub: https://github.com/celvro/SpyroHighFpsSlideFix

Requirements
- UE4SS experimental build (https://github.com/UE4SS-RE/RE-UE4SS/releases/tag/experimental-latest).
  Tested with v3.0.1-1133-gb4cefa18. The stable v3.0.1 release is too old and will not run this mod.

Install
1. Install UE4SS into  Spyro Reignited Trilogy\Falcon\Binaries\Win64
2. Extract this zip into the game folder  Spyro Reignited Trilogy\
   The mod ends up in  Falcon\Binaries\Win64\ue4ss\Mods\HighFpsSlidingAndJumpFix
   (the folder keeps the mod's original name, so a new version replaces an older one)
3. Start the game. Falcon\Binaries\Win64\ue4ss\UE4SS.log should contain "[HighFpsSlidingAndJumpFix] v... loaded".

Turning fixes off
- Every fix is on by default. To turn one off, copy settings.example.txt (in the mod folder) to
  settings.txt in the same folder, change that fix's "on" to "off", and restart the game.
- Updates never replace settings.txt, so your choices stay. UE4SS.log lists each setting it used.

Notes
- Restart the game after changing mods. UE4SS hot reload (Ctrl+R) can crash this game.
- Short hops: a tap of jump is rounded to the nearest 1/30 s, as 30 FPS does on average.
- After a charge turn the camera swings back behind Spyro 5-8% faster than at 30 FPS
  (it matches 30 FPS exactly while turning).
- Swimming and flying speed-up are not adjusted.
- The wizard fix also applies to the same wizard spell in the other Magic Crafters levels, but was only
  tested in Alpine Ridge.

Reporting a bug
- Post in the Bugs tab with: the game and level, what happens and how to make it happen, your FPS cap
  (and the FPS you actually get), whether vsync is on, controller or mouse and keyboard, and the mod
  version from UE4SS.log. Most framerate bugs only show at some settings, so these details matter.

Linux and Steam Deck
- Set the game's Steam launch options to  WINEDLLOVERRIDES="dwmapi.dll=n,b" %command%

Uninstall
- Delete the Falcon\Binaries\Win64\ue4ss\Mods\HighFpsSlidingAndJumpFix folder.
