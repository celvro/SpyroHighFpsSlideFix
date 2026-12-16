-- Frame state the trackers share: the last row and the measurement each has in progress (the trace's id columns).
return {
    fpsCap = nil,        -- last t.MaxFPS set with F5-F8, for the log lines
    level = nil,         -- level Spyro is in (LS101 = Spyro 1, LS2xx = 2, LS3xx = 3), refreshed once a
                         -- Set by trackers/camera.lua; nil while it is off.
    lastTime = nil,      -- game time of the last sample, to skip paused and repeated frames
    prevRow = nil,       -- the previous frame's row
    recent = {},         -- last RECENT_FRAMES rows, oldest first
    pawnAddress = nil,   -- to notice a new pawn (level load, respawn)
    simStepChecked = false,
    errorLogged = false,

    segment = nil, segmentCount = 0,           -- trackers/movement.lua
    drift = nil, driftCount = 0,
    rise = nil, riseCount = 0,
    charge = nil, chargeCount = 0,             -- trackers/charge.lua
    turn = nil,
    camLock = nil,                             -- trackers/camera.lua
    camTransition = nil, camTransitionCount = 0,
    superCharge = nil, superChargeCount = 0,   -- trackers/supercharge.lua
    glide = nil,                               -- trackers/glide.lua (the glide in progress, for the trace)
}
