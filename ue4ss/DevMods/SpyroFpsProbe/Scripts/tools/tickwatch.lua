-- Per-frame watch of one actor's transform, for checking the static scanners' candidates
-- (docs/scanners.md, "In-game checks"). Command-channel verb only:
--
--   tickwatch class=<BP class> [comp=<component property>] [what=rot|loc|scale] [seconds=3]
--             [near=1] [goto=<units>] [forcetick=1] [index=<n>] [prop=<float property>]
--
-- Finds the actors of `class` (one FindAllOf: a one-shot command, never per frame), takes the one nearest Spyro
-- (or the `index`-th), and samples every frame for `seconds` of game time: the actor's transform, or the
-- component held in its `comp` property (world rotation/location, or relative with what=relrot/relloc), or
-- a float property `prop` on the actor. Answers with frames, game seconds, the summed change per axis
-- (angles unwrapped), the change per second, the mean change per frame that changed, how many frames
-- changed, and the actor's tick interval (the game gives far actors 0.1 s, which hides a per-tick step).
--   goto=<units>   first teleport Spyro this far from the actor (on +X, 150 up), so it ticks as a near actor
--   forcetick=1    SetActorTickInterval(0) on the actor every frame, for actors Spyro cannot stand next to
--   list=1         answer with every actor of the class and its distance instead of watching
--   start=<prop>   PlayFromStart on the timeline component in that property first (stopped at the end)
--   call=<fn>      call that no-argument function on the actor first (e.g. a Blueprint trigger event)
--   seconds=0      only the goto= teleport, no watch
--
-- Compare the per-second rate at cap 30 with the rate at a high cap: a fixed step per tick scales with the
-- framerate, a dt-scaled one does not.
local UEHelpers = require("UEHelpers")
local cmd = require("lib.cmd")

local tickwatch = {}

local function valid(o) return o ~= nil and o.IsValid ~= nil and o:IsValid() end

local function vec(v) return { v.X, v.Y, v.Z } end
local function rot(r) return { r.Pitch, r.Yaw, r.Roll } end

local function wrap180(a)
    a = a % 360
    if a > 180 then a = a - 360 end
    return a
end

-- One reading as three numbers.
local function read(target, what, actor, prop)
    if prop then return { actor[prop] or 0, 0, 0 } end
    local isActor = target == actor
    if what == "rot" then return rot(isActor and target:K2_GetActorRotation() or target:K2_GetComponentRotation()) end
    if what == "loc" then return vec(isActor and target:K2_GetActorLocation() or target:K2_GetComponentLocation()) end
    if what == "relrot" then return rot(target.RelativeRotation) end
    if what == "relloc" then return vec(target.RelativeLocation) end
    if what == "scale" then return vec(isActor and target:GetActorScale3D() or target.RelativeScale3D) end
    error("what=rot|loc|relrot|relloc|scale")
end

local function distance(a, b)
    local p, q = a:K2_GetActorLocation(), b:K2_GetActorLocation()
    return math.sqrt((p.X - q.X) ^ 2 + (p.Y - q.Y) ^ 2 + (p.Z - q.Z) ^ 2)
end

local function findActors(class, pawn)
    local found = FindAllOf(class)
    local list = {}
    if not found then return list end
    for _, a in ipairs(found) do
        if valid(a) then list[#list + 1] = { actor = a, dist = distance(a, pawn) } end
    end
    table.sort(list, function(x, y) return x.dist < y.dist end)
    return list
end

local function tickInterval(actor)
    local ok, v = pcall(function() return actor:GetActorTickInterval() end)
    return ok and v or -1
end

cmd.register("tickwatch", function(ctx, args)
    local class = args.class
    if not class then return "error", "tickwatch class=<BP class> [comp=] [what=rot|loc|relrot|relloc|scale] [seconds=3] [goto=] [forcetick=1] [prop=] [start=] [call=] [list=1]" end
    local list = findActors(class, ctx.pawn)
    if #list == 0 then return "error", "no " .. class .. " loaded" end
    if args.list then
        local parts = {}
        for i, e in ipairs(list) do
            local l = e.actor:K2_GetActorLocation()
            parts[#parts + 1] = string.format("%d %s dist=%.0f at %.0f,%.0f,%.0f tick=%.2f", i, e.actor:GetFName():ToString(), e.dist, l.X, l.Y, l.Z, tickInterval(e.actor))
        end
        return "ok", table.concat(parts, "\n")
    end
    local entry = list[tonumber(args.index) or 1]
    if not entry then return "error", "index out of range (" .. #list .. " loaded)" end
    local actor = entry.actor
    local target = actor
    if args.comp then
        target = actor[args.comp]
        if not valid(target) then return "error", "no component " .. args.comp .. " on " .. class end
    end
    local what = args.what or "rot"
    local seconds = tonumber(args.seconds) or 3
    local isAngle = what == "rot" or what == "relrot"
    if args["goto"] then
        local l = actor:K2_GetActorLocation()
        local off = tonumber(args["goto"]) or 300
        ctx.pawn:K2_TeleportTo({ X = l.X + off, Y = l.Y, Z = l.Z + 150 }, ctx.pawn:K2_GetActorRotation())
        if ctx.cmc then ctx.cmc.Velocity = { X = 0, Y = 0, Z = 0 } end
    end

    if seconds <= 0 then return "ok", string.format("moved Spyro to %s (%s)", actor:GetFName():ToString(), class) end

    -- Start what the scanner flagged, for candidates Spyro cannot trigger by walking in: a timeline
    -- component (PlayFromStart, stopped again at the end) or a no-argument function on the actor.
    local timeline
    if args.start then
        timeline = actor[args.start]
        if not valid(timeline) then return "error", "no timeline " .. args.start .. " on " .. class end
        timeline:PlayFromStart()
    end
    if args.call then actor[args.call](actor) end

    local prev = read(target, what, actor, args.prop)
    local first = { prev[1], prev[2], prev[3] }
    local sum, absSum = { 0, 0, 0 }, { 0, 0, 0 }
    local frames, changed, elapsed, maxStep, active = 0, 0, 0, 0, 0
    local intervals = {}
    local forced = args.forcetick ~= nil
    local name = actor:GetFName():ToString()

    local statics = UEHelpers.GetGameplayStatics()
    local lastTime = statics:GetTimeSeconds(actor)

    local function poll(c)
        if not valid(actor) or not valid(target) then return "error", "the actor went away after " .. frames .. " frames" end
        if forced then
            actor:SetActorTickInterval(0)
            if target ~= actor then target:SetComponentTickInterval(0) end
            if timeline then timeline:SetComponentTickInterval(0) end
        end
        local t = statics:GetTimeSeconds(actor)
        local dt = t - lastTime
        lastTime = t
        if dt <= 0 then return nil end -- paused or the same frame again
        local now = read(target, what, actor, args.prop)
        local step, any = 0, false
        for i = 1, 3 do
            local d = now[i] - prev[i]
            if isAngle then d = wrap180(d) end
            sum[i] = sum[i] + d
            absSum[i] = absSum[i] + math.abs(d)
            step = step + d * d
            if math.abs(d) > 1e-4 then any = true end
        end
        step = math.sqrt(step)
        if step > maxStep then maxStep = step end
        if any then changed = changed + 1; active = active + dt end
        frames = frames + 1
        elapsed = elapsed + dt
        local ti = string.format("%.2f", tickInterval(actor))
        intervals[ti] = (intervals[ti] or 0) + 1
        prev = now
        if elapsed < seconds then return nil end
        if timeline and valid(timeline) then timeline:Stop() end
        local tis = {}
        for k, n in pairs(intervals) do tis[#tis + 1] = k .. "x" .. n end
        local total = math.sqrt(absSum[1] ^ 2 + absSum[2] ^ 2 + absSum[3] ^ 2)
        return "done", string.format(
            "tickwatch %s %s%s %s cap=%s frames=%d seconds=%.3f fps=%.1f changed=%d sum=%.3f,%.3f,%.3f perSec=%.3f,%.3f,%.3f absPerSec=%.3f perChangedFrame=%.4f activeSeconds=%.3f activePerSec=%.3f maxStep=%.4f first=%.2f,%.2f,%.2f dist=%.0f tickInterval=%s",
            class, name, args.comp and ("." .. args.comp) or "", args.prop and ("prop=" .. args.prop) or what,
            tostring(require("lib.state").fpsCap), frames, elapsed, elapsed > 0 and frames / elapsed or 0, changed,
            sum[1], sum[2], sum[3], sum[1] / elapsed, sum[2] / elapsed, sum[3] / elapsed, total / elapsed,
            changed > 0 and total / changed or 0, active, active > 0 and total / active or 0, maxStep, first[1], first[2], first[3],
            distance(actor, c.pawn), table.concat(tis, " "))
    end
    return "started", string.format("watching %s (%s, %.0f from Spyro) for %.1f s", name, class, entry.dist, seconds), poll, seconds + 30
end, { pawn = true, help = "tickwatch class=<BP class> [comp=] [what=rot|loc|relrot|relloc|scale] [prop=] [seconds=3] [goto=<units>] [forcetick=1] [start=<timeline>] [call=<fn>] [list=1] - per-frame change of an actor's transform (scanner candidates)" })

return tickwatch
