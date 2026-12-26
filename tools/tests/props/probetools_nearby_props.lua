-- lib/nearby.lua: docs/findings/mirror-watcher.md.
local H = require("harness")

local FILE = "probe:lib/nearby.lua"

local function actor(name, x, address)
    local root = { IsValid = function() return true end, RelativeLocation = { X = x, Y = 0, Z = 0 } }
    local a = { alive = true, RootComponent = root }
    function a:IsValid() return self.alive end
    function a:GetAddress() return address end
    function a:GetFName() return { ToString = function() return name end } end
    function a:GetClass() return { GetFName = function() return { ToString = function() return name .. "_C" end } end } end
    return a
end

H.property {
    name = "only characters near the player are written, level relative, and a freed one is never read again",
    world = "probe", cases = 5,
    gen = function(r) return { near = r:int(1, 700), far = r:int(900, 5000), origin = r:int(-300000, 300000) } end,
    check = function(w, c)
        local written = {}
        w.stubs["lib.log"] = function() end
        w.env.io = { open = function() return { write = function(_, ...) written[#written + 1] = table.concat({ ... }) end,
            flush = function() end, close = function() end } end }
        local clock = 0
        w.env.os = { clock = function() clock = clock + 1 return clock end }
        local ram, duck = actor("Ram", c.origin + c.near, 2), actor("Duck", c.origin + c.far, 3)
        local me = actor("Spyro", c.origin, 1)
        me.K2_GetActorLocation = function() return { X = c.origin, Y = 0, Z = 0 } end
        w.env.FindAllOf = function() return { me, ram, duck } end
        local nearby = w.require("lib.nearby")
        local st = nearby.open("x")
        nearby.sample(st, 100, me, { X = c.origin, Y = 0, Z = -c.origin })
        ram.alive = false
        ram.RootComponent = setmetatable({}, { __index = function() error("read a freed actor") end })
        nearby.sample(st, 101, me, { X = c.origin, Y = 0, Z = -c.origin })
        assert(not st.failed, "sampling stopped on an error")
        assert(#written == 2, "rows: " .. table.concat(written, "|"))
        assert(written[2] == string.format("100.0000,Ram,Ram_C,%.1f,0.0,%.1f\n", c.near, c.origin), written[2])
    end,
    breaks = {
        { file = FILE, old = "<= RADIUS * RADIUS then", new = "then" },
        { file = FILE, old = "if e.actor:IsValid() and e.root:IsValid() then", new = "if true then" },
    },
}

H.property {
    name = "an error while sampling ends the samples and never reaches the pad recording",
    world = "probe", cases = 1,
    check = function(w)
        w.stubs["lib.log"] = function() end
        w.env.io = { open = function() return { write = function() end, flush = function() end, close = function() end } end }
        local clock = 0
        w.env.os = { clock = function() clock = clock + 1 return clock end }
        w.env.FindAllOf = function() return {} end
        local asked = 0
        local me = actor("Spyro", 0, 1)
        me.K2_GetActorLocation = function() asked = asked + 1 error("no location") end
        local nearby = w.require("lib.nearby")
        local st = nearby.open("x")
        nearby.sample(st, 100, me, { X = 0, Y = 0, Z = 0 })
        nearby.sample(st, 101, me, { X = 0, Y = 0, Z = 0 })
        assert(asked == 1, "asked " .. asked .. " times")
    end,
    breaks = {
        { file = FILE, old = "local ok, err = pcall(write, st, utc, pawn, origin, now)", new = "local ok, err = true, write(st, utc, pawn, origin, now)" },
        { file = FILE, old = "if not st or st.failed then return end", new = "if not st then return end" },
    },
}
