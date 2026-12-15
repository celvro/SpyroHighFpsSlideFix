-- Offline test of fixes/sandblock.lua (Seashell Shore sand blocks, docs/findings/sheila-sand-blocks.md): runs the real
-- hook against a model of BP_LS305_SandBlock_C's ReceiveTick (Speed -= DeltaSeconds x 9.8; z += Speed; lands on its
-- Target), and checks how long the 117-unit drop takes against 30 FPS (0.866 s measured) at steady high framerates, at
-- a 30 FPS cap whose frames land either side of 1/30 s, and with a hitch mid-fall.
-- Run: lua tools\tests\sandblock_test.lua (exit 1 on a failure).
local root = (arg[0]:gsub("[^/\\]+$", "")) .. "../../ue4ss/Mods/HighFpsSlidingAndJumpFix/Scripts/"
package.path = root .. "?.lua;" .. package.path

local hooked = nil
package.preload["config"] = function() return { FIX_SAND_BLOCK_FALL = true } end
package.preload["lib.log"] = function() return function() end end
package.preload["profiler"] = function() return { wrapHook = function(_, fn) return fn end } end
package.preload["lib.lookup"] = function()
    return {
        watch = function() end,
        hookLevelFunction = function(_, cb) if hooked then return "ok" end hooked = cb return "hooked" end,
    }
end
local engine = { frame = 0 }
package.preload["lib.engine"] = function() return engine end
local fix = require("fixes.sandblock")
fix.update()
assert(hooked, "the hook was not registered")

local failures = 0
local function check(ok, fmt, ...)
    if not ok then failures = failures + 1 print("FAIL " .. string.format(fmt, ...)) end
end

local DROP = 117
-- One drop; dts(i) gives the i-th tick's DeltaSeconds. Returns the time it took.
local function drop(dts)
    local block = { Falling = true, On = true, Speed = 0, Target = { X = 0, Y = 0, Z = 0 }, z = DROP, tick = true }
    function block:GetAddress() return 42 end
    function block:K2_GetActorLocation() return { X = 0, Y = 0, Z = self.z } end
    function block:K2_SetActorLocation(at) self.z = at.Z end
    function block:SetActorTickEnabled(on) self.tick = on end
    local context = { get = function() return block end }
    local t = 0
    for i = 1, 100000 do
        local dt = dts(i)
        engine.frame = engine.frame + 1
        t = t + dt
        -- the Blueprint body
        if block.z + block.Speed <= block.Target.Z then
            block.z = block.Target.Z block.Falling = false block.Speed = 0 block.tick = false
        else
            block.Speed = block.Speed - dt * 9.8
            block.z = block.z + block.Speed
        end
        -- the hook (pre and post both call it after the body)
        hooked(context, { get = function() return dt end })
        hooked(context, { get = function() return dt end })
        if not block.Falling then return t end
    end
    error("never landed")
end

local ref = drop(function() return 1 / 30 end)
check(math.abs(ref - 0.866) < 0.04, "30 FPS drop %.3f s, measured 0.866", ref)
print(string.format("30 FPS: %.3f s", ref))
local cases = {
    { "120 FPS", function() return 1 / 120 end },
    { "320 FPS", function() return 1 / 320 end },
    { "30 cap, frames 1/31 and 1/29 alternating", function(i) return i % 2 == 0 and 1 / 31 or 1 / 29 end },
    { "30 cap, a short frame after 0.4 s", function(i) return i == 13 and 1 / 31 or 1 / 30 end },
    { "320 FPS, a 0.1 s hitch at 0.3 s", function(i) return i == 96 and 0.1 or 1 / 320 end },
    { "144 FPS, every 5th frame 1/25 s", function(i) return i % 5 == 0 and 1 / 25 or 1 / 144 end },
}
for _, c in ipairs(cases) do
    local t = drop(c[2])
    local slack = 0.05 -- about a frame at either end
    check(math.abs(t - ref) <= slack, "%s: %.3f s against %.3f at 30 FPS", c[1], t, ref)
    print(string.format("%-42s %.3f s", c[1], t))
end
if failures > 0 then print(failures .. " failure(s)") os.exit(1) end
print("sandblock: all passed")
