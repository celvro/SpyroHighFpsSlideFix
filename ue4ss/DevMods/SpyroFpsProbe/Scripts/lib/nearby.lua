-- Columns of pad_<id>_near.csv: utc,name,class,x,y,z (level-origin relative), ten times a second, for every
-- character within RADIUS of the player: where a mirror-play game had what he can bump into.
local log = require("lib.log")

local nearby = {}

local RADIUS = 800
local EVERY = 0.1
local REFRESH = 10 -- s between searches: a sublevel that streams in brings characters

function nearby.open(path)
    local file = io.open(path, "w")
    if not file then
        log("nearby: could not open %s", path)
        return nil
    end
    file:write("utc,name,class,x,y,z\n")
    return { file = file, list = {}, at = 0, searchAt = 0 }
end

local function search(st, skip)
    local list = {}
    for _, actor in ipairs(FindAllOf("Character") or {}) do
        local ok, entry = pcall(function()
            if not actor:IsValid() or actor:GetAddress() == skip then return nil end
            local name, root = actor:GetFName():ToString(), actor.RootComponent
            if name:match("^Default__") or not (root and root:IsValid()) then return nil end
            return { actor = actor, root = root, name = name, class = actor:GetClass():GetFName():ToString() }
        end)
        if ok and entry then list[#list + 1] = entry end
    end
    st.list = list
end

local function write(st, utc, pawn, origin, now)
    local address = pawn:GetAddress()
    if now >= st.searchAt or address ~= st.pawn then
        st.searchAt, st.pawn = now + REFRESH, address
        search(st, address)
    end
    local me = pawn:K2_GetActorLocation()
    for _, e in ipairs(st.list) do
        if not e.gone then
            if e.actor:IsValid() and e.root:IsValid() then
                local l = e.root.RelativeLocation
                local x, y, z = l.X, l.Y, l.Z
                if (x - me.X) ^ 2 + (y - me.Y) ^ 2 + (z - me.Z) ^ 2 <= RADIUS * RADIUS then
                    st.file:write(string.format("%.4f,%s,%s,%.1f,%.1f,%.1f\n", utc, e.name, e.class, x - origin.X, y - origin.Y, z - origin.Z))
                end
            else
                e.gone = true -- freed: never touched again
            end
        end
    end
    if now >= (st.flushAt or 0) then st.flushAt = now + 1; st.file:flush() end
end

-- An error here ends the samples, not the pad recording that calls it.
function nearby.sample(st, utc, pawn, origin)
    if not st or st.failed then return end
    local now = os.clock()
    if now < st.at then return end
    st.at = now + EVERY
    local ok, err = pcall(write, st, utc, pawn, origin, now)
    if not ok then
        st.failed = true
        log("nearby: stopped: %s", tostring(err))
    end
end

function nearby.close(st)
    if st then st.file:close() end
end

return nearby
