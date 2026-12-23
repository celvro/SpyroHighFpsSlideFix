# Measured fixes

What each fix in High FPS Gameplay Fixes changes, with the numbers measured in game. The player-facing summary is the Nexus description; the notes behind each fix are in `docs/findings/`.

Numbers read **30 FPS / high FPS without the mod / with it**, at around 300 FPS unless stated; units are the game's own.

## Spyro's movement (all three games)

- **Sliding** (above ~80 FPS, slow), time to stop: under 0.2 s / seconds, or until something stops him / 0.1–0.2 s
- **Stopping from full speed**, units slid at 320: 8.9 / 14.3 / 9.0 (about 60% further without the mod); covers Sheila too.
- **Speed gained per second** (varies by direction): 1000 / ~650 or 1300 / 1000
- **Walking** up to 2% off by facing; Bentley's speed at 320: 199.7 / 196.2–196.7 / 199.7–199.8
- **Walking start**, every character 3–4 units short; Sheila's 1 s walk at 320: 254.1 / 249.7 / 254.2
- **Letting go** ends walks ~8 units early (the next frame is much shorter); Spyro's 1 s walk at 320: 254.5 / 246.3–247.9 / 254.8–255.6
- **Setting off**, furthest from the 30 FPS heading (worst turning right around): without the mod 20°, with it 2°
- **Full jump:** 84.6 / 79.7 / 84.7. **Charge jump:** 74.5 / 68.7–70.4 / 74.6. **Glide hover:** 48.9 / 42.5 / 49.0
- **Glide speed** at 320 (up to 45 units on a long glide): 367.4 / 364.0–370.7 / 366.8–366.9
- **Early glide start height** at 320 (pressed while still rising): 68.0 / 62.9 / same moment as 30
- **Frames stopped dead on a wall or pole** at 320 (he crawls or stops until he turns away): none / 275 of 781 / 17 of 1213, each followed by a normal one
- **Small sloped ledges** above ~180 FPS (Cloud Temples' first ramp beam), at 320: steps up / stuck 1.2–1.7 s every run / steps up

## Charging and camera

- **Path lag in charge turns:** 9.4° / 12.1–12.5° / 9.4–9.5°
- **Mouse steering**, same slow movement, 181 / about 42 / 180°/s (fast flicks hit the 210°/s limit either way)
- **Camera angle behind:** 33.0° / 36.5° / 33.0°
- **Camera lock** (turning away from a camera a little to one side), from 12° off: locks / stuck / locks; from 33°: without the mod stuck at 30 and 144, with it locks at both; high FPS needs a much smaller angle to stick
- **Charge dust bursts per second** (gone from 60 FPS): 30 / 0 / 29–31
- **Stray flame streaks** per breath at 320, up or sideways, visual only: none / up to 2 / none

## All characters

- **Slow to accelerate, crawl or stand still:** fixed for every walking character.
- **Sliding in the idle pose** for the rest of the level after a standing start: any character, such as the Artisans gem thief.

## Spyro 1

- **Freed dragons** (~500 FPS; late, slow walk-up, there only near the end of the dragon's animation), arrives/turns: 30 FPS 1.27/1.47 s, with the mod 1.21/1.46 s
- **Balloonist camera** turn after the ride, at 320: 15 / 160 / 15°/s
- **Stone Hill rams** reaching walking speed at ~250: 0.33 / 0.44–0.46 / 0.32 s
- **Alpine Ridge wizard spells** moving stairs, doors, walkways: all / at most the first / all, 78 of 78
- **Fireworks Factory dragons** bunch up, hard to hit; section gap: 58–64 / 13 / 58–60

## Spyro 2

- **Sergeant Tub** (Zephyr; blocks later conversations), in 3 s at 220–300: ~300 units / ~10, gives up / same spot, ≤~0.3 s behind
- **Skelos Badlands orb-mission lizard** (longest walk, sticks near the end), route at 160–220: 6.9 / 9.8 s or stuck for good / 6.8 s
- **Gulp**, at ~400 FPS: without the mod he covered 212 units in 45 s of his fight instead of 1493, 35 s of those 45 standing still; with it he moves at 30 FPS speeds.

## Spyro 3 levels and bosses

- **Buzz** running-attack distance at 320–550: 980–1100 / 0–930 / 970–1080; stop after a roll: 0.13 / up to 1.3 / 0.09 s
- **Sheila in Buzz's fight** (late for the stomp), to full speed at 380–550: 0.20 / 0.4–1.1 s or never / 0.17–0.18 s
- **Sunrise Spring head-bash egg** (Spyro slides off), to his spot at 240–320: 1.0 / ~5.5 / 1.25–1.5 s
- **Moneybags' rocket camera** (Evening Lake) at 285: 15 / 143 / 15°/s
- **Seashell Shore sand block** drop (Sheila's turrets) at 320: 0.87 / 0.27 / 0.87 s
- **Bentley's Outpost block**, 200 units at 320: 1.5–1.7 s / never (~50 in 4 s) / 1.5–1.6 s
- **Bamboo Terrace boulder and barrel spin** (Bentley) at ~318: 300 / 3184 / 300°/s
- **Frozen Altars roof lasers** burning a Clubber Rhynoc: 0.8–1.0 / 0.12 / 0.97 s
- **Dino Mines tunnel rocks** at 300: 390 / 3930 / 396
- **Lost Fleet Hunter's skateboard** nudged at 320 (e.g. talking after the race): stops within 0.5 s / never / within 0.5 s

## Spyro 3 other characters

- **Held jump** at 320, Bentley: 34.5 / 37.4 / 34.5; Sheila: 117.4 / 122.5 / 117.4 (Agent 9 too)
- **Sheila's kick** at 120–320: 0.70 / 0.65 / 0.70 s; speed after a walking kick at 320: 106 / 196 / 107
- **Sgt. Byrd tap** (~25% higher) at 290–306: 33.6 / 42.1–42.3 / 33.3–33.6
- **Agent 9 blaster** (~10% faster), between shots at 320: 0.367 / 0.335 / 0.367 s
- **Sparx** (Crawdad Farm, other shooter levels; a third faster), between shots: 0.167 / 0.125 / 0.166 s; Sweeper shots in 1.5 s at ~150: 44 / 176 / 45
