-- What the probe measures. Every switch costs frame time on the game thread: turn on what the run needs, PROFILE shows
-- what each costs. Trackers that are off have their bug fixed or explained in the doc named beside them.
return {
    -- "full", "replay" (only what a level replay needs) or "off" (the command channel only): docs/probe.md, run modes.
    MODE = "full",

    TRACKERS = {
        movement = true,     -- seg / drift / rise      jump height, glide distance, braking slide
        charge = true,       -- charge / turn               docs/findings/charge-turn-camera.md
        camera = true,       -- camlock / camstuck / camtransition / camdump

        -- The most expensive tracker: a row per turtle per frame.
        turtle = false,      -- turtleslide / turtlerun / turtlestall / turtlestart

        glide = false,       -- glide / hover / glideair    docs/findings/jump-glide.md
        dragons = false,     -- dragon                      docs/findings/fire-dragon.md
        flames = false,      -- flame                       docs/findings/flame-breath.md
        walkin = false,      -- walkin                      docs/findings/freed-dragon-walkin.md
        hits = false,        -- chargestall                 docs/findings/charge-wall-stall.md
        buzz = false,        -- buzzrun                     docs/findings/buzz-charge-run.md
        lizard = false,      -- lizardstall / lizardstep     docs/findings/skelos-badlands.md
        gemthief = false,    -- gemthief                    docs/findings/gem-thief-anim.md
        nanspeed = false,    -- nanspeed                    the same fix, swept over every character

        supercharge = false, -- supercharge                 docs/findings/super-charge.md
        thieves = false,     -- thief                       docs/findings/thief-chase.md
        flight = false,      -- flight / flightramp         docs/findings/flight.md

        -- Looks at every NPC and enemy every frame: for survey runs only.
        stalls = false,      -- stall / stallsummary

        -- Costs nothing outside a race.
        skaterace = true,    -- skaterace
    },

    -- trace_<stamp>.csv: the biggest single cost after the per-actor trackers.
    TRACE = true,

    -- After a sublevel reload, re-send the level-start events (lib/playerready.lua), or no NPC can be talked to.
    REPLAY_PLAYER_READY = true,

    -- Every other character's position each frame, for tools/Compare-ReplayActors.ps1 (lib/actortrace.lua).
    REPLAY_ACTORS = true,

    -- Put the characters back where the recording found them, the dead ones removed (lib/actorstart.lua).
    REPLAY_ACTOR_START = true,

    -- Chests the take broke come back whole (lib/chestreset.lua).
    REPLAY_CHEST_RESET = true,

    -- Save what the player has opened with a take and give it to its replays (lib/levelstate.lua).
    REPLAY_LEVEL_STATE = true,

    -- Home puts the level back to its start before it records: "arenas" (only boss arenas), true (always) or false (never).
    REPLAY_RESET_BEFORE_RECORD = "arenas",

    -- Restore the take's spirit-particle count, which lights Spyro 2's power-up gates (lib/replaystate.lua).
    REPLAY_WORLD_STATE = true,

    -- These classes walk the take's wander moves instead of new random ones (lib/npcmoves.lua); {} turns it off.
    REPLAY_NPC_MOVES = { "BP_Cowlek_C" },

    -- Also record and feed back every character whose AI chooses at random (lib/randomstates.lua).
    REPLAY_RANDOM_AI = true,

    -- Stop a replay at the first point it parts from its recording (lib/divergence.lua): the run is only worth reading
    -- up to there. false plays the take out and only logs it.
    REPLAY_STOP_ON_DIVERGENCE = true,
    -- Close a take's text boxes when the recording closed them, with a real Enter (lib/replaytalk.lua).
    REPLAY_CLOSE_TALKS = true,

    -- Optional reads in lib/row.lua; one that is off leaves its fields NaN or nil.
    ROW_CAMERA = true,     -- camera rotation/location, FOV, FollowCamera yaw, m_radDefault,
                            -- Wanted by camera, charge, supercharge and the world tour.
    ROW_STICKS = true,     -- CharacterInputComponent_Spyro raw axes. Wanted by camera, charge, flight.
    ROW_CHARGE_TAG = true, -- IGetIsCharging. With it off, r.charging falls back to
                            -- The fallback: MaxWalkSpeed >= 450.
    ROW_DUST = false,       -- Charge_GroundEffects, for the charge line's dust counts. Wanted by charge.

    -- Applied on every level load. They write save data: back it up first (tools/Save-GameSnapshot.ps1).
    -- No table: the probe writes nothing. guidebook = false clears the flag again.
    DEBUG_UNLOCKS = {
        guidebook = true,   -- the guidebook lists and travels to every level, visited or not
        moves = true,       -- Spyro 2: climbing, head bash, swimming underwater; Spyro 3: Sparx's powers below
        sparxRange = false, -- Spyro 3: Sparx's wider gem pickup; false takes it away (pickup radius back to 100)
        sparxChests = false, -- Spyro 3: Sparx breaks baskets and jars as Spyro nears them; false takes it away
        superflame = false, -- Spyro 2/3: permanent super flame (replaces the normal flame, so off)
    },

    -- Logs each tracker's share every PROFILE_INTERVAL seconds. Must be false in commits.
    PROFILE = false,
    PROFILE_INTERVAL = 10,
}
