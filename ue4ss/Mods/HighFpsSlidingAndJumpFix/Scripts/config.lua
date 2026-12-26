-- Switches for testing: false gives the game's own behaviour.
return {
    FIX_WALKING_ACCELERATION = true,      -- false: only fix braking (the original sliding fix)
    FIX_WALL_SLIDE = true,                -- false: blocked frames against walls reset the velocity (charge stalls)
    FIX_STEP_UP = true,                   -- false: stuck at bevelled step edges above ~180 FPS (Cloud Temples ramp beam)
    FIX_BRAKING = true,                   -- false: stops from full speed slide ~60% further at high FPS (walking.lua)
    FIX_WALK_START = true,                -- false: a walk from rest covers ~3 units less at high FPS (a 30 FPS frame moves at the speed it ends with)
    FIX_STICK_RELEASE = true,             -- false: letting go of forward/back pushes Spyro 1/30 s at 30 FPS but only one frame at high FPS (~8 units shorter walks)
    FIX_WALK_LATTICE = true,              -- false: far from the origin, walking covers up to ~2% more or less ground at high FPS, by heading
    FIX_GLIDE_START = true,               -- false: early-pressed glides start ~5 units lower at high FPS
    FIX_GLIDE_DISTANCE = true,            -- false: glides drift up to 1% long or short at high FPS (position rounding)
    FIX_CHARGE_TURN_SLIP = true,          -- false: the unfixed charge turn
    FIX_MOUSE_CHARGE_STEERING = true,     -- false: the unfixed mouse charge steering
    FIX_CAMERA_CENTERING = true,          -- false: the unfixed camera centering
    FIX_CAMERA_CENTERING_SWITCH = true,   -- false: the per-frame centering switch threshold
    FIX_STUCK_CAMERA = true,              -- false: the camera getting stuck while centering
    FIX_CAMERA_FOLLOW_START = true,       -- false: the camera follows a walk's turns late at high FPS
    FIX_CAMERA_LEVELING = true,           -- false: the camera levels out 10 times slower at 320 FPS while Spyro stands
    FIX_CHARGE_DUST = true,               -- false: the missing charge dust
    FIX_DRUID_ENERGIZE = true,            -- false: druids that stop energizing
    FIX_DRAGON_SEGMENTS = true,           -- false: the bunched-up fire dragons
    FIX_FLAME_MUZZLE_LINES = true,        -- false: the stray lines in the flame breath
    FIX_BALLOON_CAMERA_SPIN = true,       -- false: the camera whirling around the balloonist's balloon
    FIX_BUZZ_CHARGE_RUN = true,           -- false: Buzz running in place, and sliding after his rolls
    FIX_SHEILA_BUZZ_WALK = true,          -- false: Sheila stalling and crawling around Buzz's arena
    FIX_NAN_ANIM_SPEED = true,            -- false: a character whose anim Blueprint Speed goes NaN keeps its idle pose
    FIX_LIZARD_STEPS = true,              -- false: the Skelos Badlands lava lizard stuck at the two steps on its route
    FIX_NPC_WALK = true,                  -- false: Tub on his cannon, slow Stone Hill rams, Gulp not charging
    FIX_ROOF_LASER = true,                -- false: Frozen Altars' roof lasers killing enemies about 8x too fast
    FIX_BARREL_SPIN = true,               -- false: Bamboo Terrace's rolling boulders and barrels spinning per frame
    FIX_READJUST_WALK = true, -- false: Spyro 3 quest walks stop short at high FPS
    FIX_SAND_BLOCK_FALL = true, -- false: Seashell Shore sand blocks drop into a stomped gap three times faster at high FPS
    FIX_FALLING_ROCKS = true,             -- false: Dino Mines tunnel rocks falling about ten times faster at high FPS
    FIX_SP3_GUN_RATE = true,              -- false: Agent 9's blaster firing about 10% faster when held at high FPS
    FIX_SPARX_SHOT_RATE = true,           -- false: Sparx's shot (shooter levels) firing about a third faster at high FPS
    FIX_SUBCHAR_HELD_JUMP = true, -- false: Bentley, Agent 9 and Sheila jump higher with the button held at high FPS
    FIX_SUBCHAR_MELEE = true, -- false: Sheila's kick and Bentley's club end early at high FPS
    FIX_PUSH_BLOCKS = true,               -- false: Bentley's push blocks moving several times slower at high FPS (Spyro 3)
    FIX_BYRD_JUMP_RAMP = true,            -- false: Sgt. Byrd's tap jump going about 25% higher at high FPS (Spyro 3)
    FIX_WALK_OFF_TURN = true, -- false: walking off from a standstill turns differently above 30 FPS
    FIX_WALK_TURN = true, -- false: a run trails a turning stick more above 30 FPS, so a held diagonal turns the camera less
    FIX_CHARGE_RELEASE = true, -- false: a tapped charge ends early above 30 FPS, so it carries less far
    FIX_ICE_LANDING = true, -- false: a charge that lands on ice slides on slower at high FPS
    FIX_SKATEBOARD_CRASH = true, -- false: a skateboard wipeout stops about 3.5 times sooner at high FPS (Spyro 3)

    PROFILE = false,                     -- log the fixes' per-frame cost to UE4SS.log
    PROFILE_INTERVAL = 10,                -- seconds between profile log lines
    -- Garbage collector figures in the profile (only with PROFILE); GC_COLLECTION_KB is the drop that counts as a collection.
    GC_PROFILE = false,
    GC_COLLECTION_KB = 5,
    -- Forces a full collection each profile window: a heap that stays high afterwards is held by something. Hitches.
    GC_FULL_COLLECT = false,
    -- "generational" switches the shared Lua state's collector; nil leaves it.
    GC_MODE = nil,
}
