-- Switches for testing, all in one place. Each fix is on by default; turning one off compares the
-- fixed behaviour against the game's own. The tuning constants of a fix live with it in fixes/,
-- next to the findings that explain them.
return {
    FIX_WALKING_ACCELERATION = true,      -- false: only fix braking (the original sliding fix)
    FIX_WALL_SLIDE = true,                -- false: blocked frames against walls reset the velocity (charge stalls)
    FIX_STEP_UP = true,                   -- false: stuck at bevelled step edges above ~180 FPS (Cloud Temples ramp beam)
    FIX_BRAKING_30FPS = true,             -- false: stops from full speed slide ~60% further at high FPS (walking.lua)
    FIX_GLIDE_START = true,               -- false: early-pressed glides start ~5 units lower at high FPS
    FIX_GLIDE_DISTANCE = true,            -- false: glides drift up to 1% long or short at high FPS (position rounding)
    FIX_CHARGE_TURN_SLIP = true,          -- false: the unfixed charge turn
    FIX_MOUSE_CHARGE_STEERING = true,     -- false: the unfixed mouse charge steering
    FIX_CAMERA_CENTERING = true,          -- false: the unfixed camera centering
    FIX_CAMERA_CENTERING_SWITCH = true,   -- false: the per-frame centering switch threshold
    FIX_STUCK_CAMERA = true,              -- false: the camera getting stuck while centering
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
    FIX_READJUST_WALK = true,             -- false: Spyro 3 quest walks (the walk off the hatched head-bash egg) stop short at high FPS
    FIX_SAND_BLOCK_FALL = true,           -- false: Seashell Shore sand blocks dropping into a stomped gap three times faster at high FPS
    FIX_SP3_GUN_RATE = true,              -- false: Agent 9's blaster firing about 10% faster when held at high FPS
    FIX_SPARX_SHOT_RATE = true,           -- false: Sparx's shot (shooter levels) firing about a third faster at high FPS
    FIX_SUBCHAR_HELD_JUMP = true,         -- false: Bentley, Agent 9 and Sheila jump up to ~4% higher with the button held at high FPS
    FIX_SUBCHAR_MELEE = true,             -- false: Sheila's kick and Bentley's club ending up to a frame early per phase at high FPS (submelee.lua)
    FIX_BYRD_JUMP_RAMP = true,            -- false: Sgt. Byrd's tap jump going about 25% higher at high FPS (Spyro 3)

    PROFILE = false,                     -- log the fixes' per-frame cost to UE4SS.log
    PROFILE_INTERVAL = 10,                -- seconds between profile log lines
    -- GC spike investigation (see CLAUDE.md "Frame spikes"): only sampled while PROFILE is also on.
    -- GC_COLLECTION_KB is a per-frame collectgarbage("count") drop big enough to count as "a
    -- collection landed in this frame" rather than ordinary allocate/free noise. It also logs a
    -- `gc alloc:` line charging the KB/frame the mod allocates to the fix (or hook) that allocated
    -- it, which costs two collectgarbage("count") calls per fix per frame while it is on.
    GC_PROFILE = false,
    GC_COLLECTION_KB = 5,
    -- Forces a full collection at the end of every profile window and logs the heap before and
    -- after, to tell retention from churn: a heap that drops back to its startup size was only
    -- churn the collector hadn't got to yet, one that stays high is being held live by something.
    -- It hitches the frame it runs in (~1 ms per MB freed), so it is a measurement run only.
    GC_FULL_COLLECT = false,
    -- Switches the shared Lua state's collector at load, to A/B against the default incremental one.
    -- "generational" is the only other mode Lua 5.4 offers; nil/false leaves whatever UE4SS started with.
    GC_MODE = nil,
}
