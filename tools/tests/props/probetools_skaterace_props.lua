-- trackers/skaterace.lua: docs/findings/s3-reports-2026-11.md
local H = require("harness")
local M = require("engine_model")

H.property {
    name = "a skateboard wipeout is logged once, and nothing is logged for a Spyro who is not skating",
    world = "probe", cases = 20,
    gen = function(r) return { skates = r:bool(0.7), frames = r:int(2, 40) } end,
    check = function(w, c)
        local lines = {}
        w.stubs["lib.log"] = function(format, ...) lines[#lines + 1] = string.format(format, ...) end
        w.env.StaticFindObject = function() return nil end
        local crashing = false
        local pawn = M.object { CharacterMovement = M.object { Velocity = M.vec(300, 0, 0) } }
        function pawn.CharacterMovement:IsSkateboardCrashing() return crashing end
        function pawn:K2_GetActorLocation() return M.vec(1, 2, 3) end
        local tracker = w.require("trackers.skaterace")
        for i = 1, c.frames + 5 do
            crashing = i > 3
            tracker.update(pawn, { time = i / 30, dt = 1 / 30, mode = c.skates and 6 or 1, customMode = c.skates and 4 or 0 })
        end
        local crashes = 0
        for _, line in ipairs(lines) do if line:find("^skaterace crash:") then crashes = crashes + 1 end end
        assert(crashes == (c.skates and 1 or 0), crashes .. " wipeouts logged")
    end,
    breaks = { { file = "probe:trackers/skaterace.lua", old = "r.mode == MOVE_CUSTOM and", new = "r.mode == SKATE_MODE and" } },
}
