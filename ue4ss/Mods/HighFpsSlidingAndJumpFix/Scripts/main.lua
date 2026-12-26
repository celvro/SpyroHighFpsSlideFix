-- Runs each fix once per frame. A fix module returns { name, enabled, update(ctx) [, reset()] [, disable(ctx, err)] }.
-- The folder and log prefix keep the mod's first name, so an update replaces older installs.

local config = require("config")
local log = require("lib.log")
-- Before the fixes load: they read their switches from config.
require("lib.settings").apply(config, log)
local engine = require("lib.engine")
local lookup = require("lib.lookup")
local profiler = require("profiler")

local VERSION = "1.7.0" -- tools/Package-Release.ps1 names the release zip from this

local camera = require("fixes.camera")

-- These also run while there is no pawn.
local levelFixes = {
    require("fixes.druid"),
    require("fixes.dragon"),
    require("fixes.balloon"),
    require("fixes.buzz"),
    require("fixes.sheila"),
    require("fixes.npcwalk"),
    require("fixes.barrelspin"),
    require("fixes.rooflaser"),
    require("fixes.sandblock"),
    require("fixes.rockfall"),
    require("fixes.animspeed"),
    require("fixes.lizard"),
}
-- Fixes that act on Spyro, in the order the tick runs them.
local pawnFixes = {
    require("fixes.flame"),
    require("fixes.walking"),
    require("fixes.pushblock"),
    require("fixes.walkoff"),
    require("fixes.stickrelease"),
    require("fixes.readjust"),
    require("fixes.jump"),
    require("fixes.subjump"),
    require("fixes.glide"),
    require("fixes.dust"),
    require("fixes.charge"),
    require("fixes.chargerelease"),
    require("fixes.sp3gun"),
    require("fixes.sparxshot"),
    require("fixes.submelee"),
    require("fixes.byrdjump"),
    require("fixes.skateboard"),
    require("fixes.icelanding"),
    camera.centering,
    camera.switch,
    camera.follow,
    camera.level,
}

-- Filled in once per frame and passed to every fix; reused so a tick allocates nothing.
local ctx = { pc = nil, pawn = nil, cmc = nil, dt = 0, mode = 0, vel = nil }

local function failed(fix, err)
    fix.failed = true
    if fix.disable then pcall(fix.disable, ctx, err) end
    log("%s disabled after error: %s", fix.name, tostring(err))
end

local function run(fix)
    if not fix.enabled or fix.failed then return end
    local ok, err = pcall(fix.update, ctx)
    if not ok then failed(fix, err) end
end

if config.PROFILE and config.GC_PROFILE then
    run = function(fix)
        if not fix.enabled or fix.failed then return end
        local alloc = profiler.startAlloc()
        local ok, err = pcall(fix.update, ctx)
        profiler.endAlloc(fix.name, alloc)
        if not ok then failed(fix, err) end
    end
end

-- No pawn to fix (level change, cutscene): drop the per-pawn state so nothing carries over.
local function resetPawnFixes()
    for _, fix in ipairs(pawnFixes) do
        if fix.reset then fix.reset() end
    end
end

local function tick()
    local pc = engine.getPlayerController()
    if not pc then return end
    ctx.pc = pc
    for _, fix in ipairs(levelFixes) do run(fix) end

    local pawn = pc.Pawn
    if not pawn:IsValid() then resetPawnFixes() return end
    local cmc = engine.characterMovement(pawn)
    if not cmc:IsValid() then resetPawnFixes() return end

    ctx.pawn, ctx.cmc = pawn, cmc
    ctx.dt = engine.worldDeltaSeconds(pawn)
    engine.dt = ctx.dt
    -- The frame that just finished; what a fix writes applies to the next one.
    ctx.mode = cmc.MovementMode
    ctx.vel = cmc.Velocity
    for _, fix in ipairs(pawnFixes) do run(fix) end
end

local errorLogged = false

local function runTick()
    engine.frame = engine.frame + 1
    local ok, err = pcall(tick)
    if not ok and not errorLogged then
        errorLogged = true
        log("error: %s", tostring(err))
    end
end

if not EngineTickAvailable then
    log("EngineTick hook unavailable; fixes disabled")
    return
end

if config.GC_MODE then
    local ok, err = pcall(collectgarbage, config.GC_MODE)
    if ok then log("collectgarbage(%q) applied to the shared Lua state", config.GC_MODE)
    else log("collectgarbage(%q) failed: %s", config.GC_MODE, tostring(err)) end
end

-- After the fix modules have registered what they watch for (they do that when required above).
lookup.start()

LoopInGameThreadAfterFrames(1, config.PROFILE and profiler.wrap(runTick) or runTick)

log("v%s loaded%s%s", VERSION, config.PROFILE and " (profiling on)" or "", config.GC_PROFILE and " (GC profiling on)" or "")
