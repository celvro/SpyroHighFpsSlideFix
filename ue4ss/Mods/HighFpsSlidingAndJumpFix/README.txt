High FPS Gameplay Fixes
=======================

Spyro Reignited Trilogy was made for 30 FPS. At higher framerates Spyro jumps lower, slides around,
charges and steers differently, and some things in the levels stop working. This mod makes the game
play the same at any framerate as it does at 30 FPS.

The mod changes nothing at 30 FPS, except for the camera lock fix below, which fixes a bug the game
has at every framerate.

Fixes (numbers were recorded in game at 30 FPS and at 144 FPS, before and after the fix)
- Sliding: above ~80 FPS Spyro keeps sliding slowly after you let go of the stick.
    Before: slides for seconds, or until something stops him.  After: stops in 0.1-0.2 seconds, as at 30 FPS.
- Stopping: letting go of the stick at full speed, Spyro (and Sheila) slid about 60% further at high FPS.
    Stop from full speed at 320 FPS:  before 14.3 units  |  after 9.0  |  30 FPS 8.9
- Jump height: jumps and glide-end hovers don't go as high, so some ledges and glides are out of reach.
    Full jump:    30 FPS 84.6   |  144 FPS before 79.7   |  after 84.7
    Charge jump:  30 FPS 74.5   |  144 FPS before 68.7-70.4  |  after 74.6
    Glide hover:  30 FPS 48.9   |  144 FPS before 42.5   |  after 49.0
- Glide distance: at high FPS a glide goes up to 1% further or shorter than at 30 FPS, depending on which way
  Spyro faces (up to about 45 units over a long glide).
    Glide speed over the ground:  30 FPS 367.4  |  320 FPS before 364.0-370.7  |  after 366.8-366.9
- Walking distance: like glides, walking at high FPS covered up to ~2% more or less ground than at 30 FPS,
  depending on which way the character faces.
    Bentley's ground speed:  30 FPS 199.7  |  320 FPS before 196.2-196.7  |  after 199.7-199.8
- Walking start: at high FPS every character covered a little less ground getting up to speed (about 3-4 units each
  time they start walking), so walks came up short.
    Sheila's 1 s walk and stop:  30 FPS 254.1  |  320 FPS before 249.7  |  after 254.2
- Letting go of the stick: at 30 FPS Spyro keeps walking for one frame after you let go of forward or back; at high
  FPS that frame is much shorter, so his walks ended about 8 units early.
    Spyro's 1 s walk and stop:  30 FPS 254.5  |  320 FPS before 246.3-247.9  |  after 254.8-255.6
- Glide start: a glide pressed early in a jump starts a little sooner at high FPS, while Spyro is still rising,
  so it starts lower and ends shorter.
    Glide start height after a full jump:  30 FPS 68.0  |  320 FPS before 62.9  |  after starts at the same moment as 30 FPS
- Speeding up: Spyro gains speed unevenly, faster in some directions and slower in others.
    Speed gained per second:  30 FPS 1000  |  144 FPS before about 650 or 1300  |  after 1000
    Charge from a standstill to speed 400:  30 FPS 0.40 s  |  144 FPS after 0.40 s
- Walking off: setting off from a standstill, Spyro turns differently, most of all when he turns right around.
    Furthest from the 30 FPS heading:  ~300 FPS before 20 deg  |  after 2 deg
- Charge turning: Spyro's path swings wider in a charge turn than at 30 FPS.
    How far his path lags behind where he faces:  30 FPS 9.4 deg  |  144 FPS before 12.1-12.5 deg  |  after 9.4-9.5 deg
- Mouse charge steering: moving the mouse at the same speed turns a charging Spyro much less.
    Mouse moved about 50 units per second:  30 FPS 181 deg/s  |  144 FPS before about 42 deg/s (calculated)  |  after 180 deg/s
- Camera during charges: the camera falls further behind Spyro in charge turns.
    Camera angle behind Spyro in a full turn:  30 FPS 33.0 deg  |  144 FPS before 36.5 deg  |  after 33.0 deg
- Camera lock in charges (also fixed at 30 FPS): if a charge starts with the camera a little to one side of
  Spyro and he then turns away from it, the camera can get stuck swinging slowly beside or behind him until he
  turns a full circle or the charge ends. The game does this at every framerate, but at high FPS a much smaller
  camera angle is enough to trigger it.
    Full turn after starting 12 deg off:  30 FPS locks on  |  144 FPS before stuck  |  after locks on (33 deg behind)
    Full turn after starting 33 deg off:  30 FPS before stuck  |  144 FPS before stuck  |  after locks on at both
- Charge dust: the dust cloud behind a charge doesn't appear at all at 60 FPS or more.
    Dust bursts per second:  30 FPS 30  |  144 FPS before 0  |  after 29-31
- Wizards (Alpine Ridge): the wizards stop moving their stairs, doors and walkways, after one spell at most.
    Spells that moved something:  30 FPS all  |  144 FPS before at most the first, then only the odd lucky one  |  after all (78 of 78)
- Fire dragons (Fireworks Factory): the dragons' body sections bunch up behind the head, which makes them
  much harder to hit.
    Average gap between body sections:  30 FPS 58-64  |  144 FPS before 13  |  after 58-60
- Flame breath: at high FPS one or two long, thin flame streaks can stick out of Spyro's flame, pointing
  straight up, sideways or diagonally (more often the higher the framerate). The mod keeps them pointing the
  way they move, as at 30 FPS.
    Stray streaks per flame:  30 FPS none  |  320 FPS before up to 2  |  after none
- Freed dragons (Spyro 1): after you touch a dragon statue, Spyro walks up to his spot in front of the dragon.
  At very high framerates (~500 FPS) that walk starts late and crawls, so he only gets there near the end of the
  dragon's animation.
    Arrives / turns to the dragon:  30 FPS 1.27 s / 1.47 s  |  ~500 FPS before late and slow  |  after (~365 FPS) 1.21 s / 1.46 s
- Walls: at high FPS Spyro can get stuck against a wall or pole he is charging or running along, crawling or
  stopping dead until he turns away from it. At 30 FPS he slides along it.
    Frames touching a wall where he stops dead:  30 FPS none  |  320 FPS before 275 of 781  |  after 17 of 1213,
    each followed by a normal frame, so he keeps his speed
- Small ledges with a sloped edge (Cloud Temples, Spyro 2: the beam at the top of the first ramp): above
  about 180 FPS Spyro can't step up onto them and charges in place against the edge.
    Charging up the ramp:  30 FPS steps up  |  320 FPS before stuck 1.2-1.7 s every run  |  after steps up (6 of 6 runs)
- Balloonist (Spyro 1): at the end of the loading screen after taking a balloon, the camera whirls
  around the balloon instead of drifting slowly.
    Camera turn speed:  30 FPS 15 deg/s  |  320 FPS before 160 deg/s  |  after 15 deg/s
- Buzz (Spyro 3 boss): at high FPS his running attack often plays the run animation without moving,
  or crawls along, until a frame hitch gets him going.
    Running attack distance in 2 s:  30 FPS 980-1100  |  320-550 FPS before 0-930  |  after 970-1080
  After his rolling attack he could keep sliding instead of stopping; he now stops in under 0.1 s, as at 30 FPS.
- Sheila (Buzz fight): at high FPS she often stands still or crawls between her patrol spots, so she can
  still be on the far side of the arena when Buzz catches fire and needs longer to reach him for the stomp.
    Time to reach full walking speed:  30 FPS 0.20 s  |  400-530 FPS before 0.4-1.1 s or never  |  after 0.17-0.18 s

- Skelos Badlands (Spyro 2) lava lizards: in the orb mission, the lizard that walks the long route
  stops at the two steps near the end at high FPS. It gets up on a frame hitch, or never, in which case
  the mission gives up on it.
    Time to walk its route:  30 FPS 6.9 s  |  160-210 FPS before 9.8 s, or 17.0 s and stuck for good
    |  after 6.8 s, with 0.15 s of standing still against 3.0-12.8 s

- Zephyr (Spyro 2) Sergeant Tub: at high FPS he never walks off his cannon after you first talk to him,
  so the rest of his conversations by the turret cannot happen.
    Walk off the cannon:  30 FPS ~300 units in 3 s  |  220-300 FPS before ~10 units, then gives up
    |  after reaches the same spot, at most ~0.3 s behind 30 FPS

- Rams (Spyro 1, Stone Hill): at high FPS they get going more slowly when they start walking.
    Time to reach walking speed:  30 FPS 0.33 s  |  ~250 FPS before 0.44-0.46 s  |  after 0.32 s

- Gulp (Spyro 2 boss): at high FPS he stands still instead of charging, for most of the fight.
    Walking and charging in the first 45 s:  30 FPS 1493 units  |  ~400 FPS before 212 units (35 s standing still)
    |  after his charges reach the same speeds as at 30 FPS (0.3-1.0 s to top speed)

- Bamboo Terrace (Spyro 3, Bentley's section): the rolling boulders and barrels spin ten times too fast.
    Spin:  30 FPS 300 deg/s  |  ~318 FPS before 3184 deg/s  |  after 300 deg/s

- Frozen Altars (Spyro 3): the roof lasers kill enemies far too fast.
    Time to burn a Clubber Rhynoc:  30 FPS 0.80-0.97 s  |  ~300 FPS before 0.12 s  |  after 0.97 s

- Sunrise Spring (Spyro 3) head-bash egg: after the egg under the rock hatches, Spyro stands inside it
  for about 4.5 s and then slides away, instead of walking to his spot.
    Time to reach his spot:  30 FPS 1.0 s  |  240-320 FPS before ~5.5 s  |  after 1.25-1.5 s

- Seashell Shore (Spyro 3), Sheila's turret section: after Sheila stomps a sand block, the block above it
  drops into the gap three times too fast.
    Time for a block to drop into the gap:  30 FPS 0.87 s  |  320 FPS before 0.27 s  |  after 0.87 s

- Dino Mines (Spyro 3), the tunnel with falling rocks: the rocks drop about ten times too fast.
    Rock fall speed:  30 FPS 390 units/s  |  300 FPS before 3930 units/s  |  after 396 units/s

- Moneybags' rocket (Spyro 3, Evening Lake): the camera whirls around the rocket instead of turning slowly.
    Camera turn speed:  30 FPS 15 deg/s  |  285 FPS before 143 deg/s  |  after 15 deg/s

- Bentley, Agent 9 and Sheila (Spyro 3): with the jump button held, they jump higher than at 30 FPS.
    Bentley's held jump:  30 FPS 34.5  |  320 FPS before 37.4  |  after 34.5
    Sheila's held jump:   30 FPS 117.4  |  320 FPS before 122.5  |  after 117.4

- Sheila's kick (Spyro 3): at high FPS the kick ended a little early, and she slowed down less after it.
    Length of Sheila's kick:  30 FPS 0.70 s  |  120-320 FPS before 0.65 s  |  after 0.70 s
    Speed right after a walking kick:  30 FPS 106  |  320 FPS before 196  |  after 107

- Lost Fleet (Spyro 3) Hunter on his skateboard: at high FPS, once something nudges him he keeps
  sliding slowly instead of stopping, for example while you talk to him after the race.
    Slide after a small push:  30 FPS stops within 0.5 s  |  320 FPS before never stops (10 units/s)  |  after stops within 0.5 s

- Agent 9 (Spyro 3): his blaster fires about 10% faster when the fire button is held.
    Time between shots:  30 FPS 0.367 s  |  320 FPS before 0.335 s  |  after 0.367 s

- Sparx's levels (Spyro 3, Crawdad Farm and the other top-down shooter levels): Sparx's shot fires a third
  faster at high FPS, and the Sweeper power-up four times as fast.
    Time between shots, fire held:  30 FPS 0.167 s  |  ~300 FPS before 0.125 s  |  after 0.166 s
    Sweeper shots in 1.5 s:  30 FPS 44  |  ~150 FPS before 176  |  after 45

- Sgt. Byrd (Spyro 3): at high FPS a short tap of jump flaps him about 25% higher than at 30 FPS.
    Height of a quick tap:  30 FPS 33.6  |  290-306 FPS before 42.1-42.3  |  after 33.3-33.6

- Idle animation while running (Artisans gem thief, and any other NPC or enemy): at high FPS a character
  can start running away in its idle animation and keep it for the rest of the level, because the speed
  its animation reads stops being a number. The fix puts the character's real speed back, which the game
  then carries on from; a character whose animation is fine is not touched.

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
- Short hops: tapping jump is matched to 30 FPS too, so a short hop can stay in the air up to 1/30 s longer.
- After a charge turn the camera swings back behind Spyro 5-8% faster than at 30 FPS
  (it matches 30 FPS exactly while turning).
- Swimming and flying speed-up are not adjusted.
- The wizard fix also applies to the same wizard spell in the other Magic Crafters levels, but was only
  tested in Alpine Ridge.

Reporting a bug
- Post in the Bugs tab with: the game and level, what happens and how to make it happen, your FPS cap
  (and the FPS you actually get), whether vsync is on, controller or mouse and keyboard, and the mod
  version from UE4SS.log. Most framerate bugs only show at some settings, so these details matter.

Uninstall
- Delete the Falcon\Binaries\Win64\ue4ss\Mods\HighFpsSlidingAndJumpFix folder.
