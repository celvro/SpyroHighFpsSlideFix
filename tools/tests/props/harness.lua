-- Usage: property tests that carry the bug they guard against.
--   H.property {
--       name   = "what must always hold",
--       cases  = 100,
--       gen    = function(r) return { dt = 1 / r:int(31, 500) } end,
--       check  = function(w, c) ... assert(...) end,
--       breaks = { { file = "mod:fixes/x.lua", old = "exact source text", new = "the broken version" } },
--   }
--
-- `check` runs against the real source, where every case must pass, then once per entry in `breaks` with that
-- text replaced, where some case must fail. `w` is a fresh sandbox per case (H.world).
local H = { properties = {} }

H.root = (debug.getinfo(1, "S").source:sub(2):gsub("\\", "/"):gsub("/?tools/tests/props/harness%.lua$", ""))
if H.root == "" then H.root = "." end
H.roots = {
    mod = "ue4ss/Mods/HighFpsSlidingAndJumpFix/Scripts/",
    probe = "ue4ss/DevMods/SpyroFpsProbe/Scripts/",
    repo = "",
}

local sources = {}
local function readSource(file)
    if not sources[file] then
        local kind, path = file:match("^(%w+):(.+)$")
        local f = assert(io.open(H.root .. "/" .. H.roots[kind] .. path, "rb"), "cannot open " .. file)
        sources[file] = f:read("a"):gsub("^\239\187\191", ""):gsub("\r\n", "\n")
        f:close()
    end
    return sources[file]
end

local function patched(file, patch)
    local source = readSource(file)
    if not patch or patch.file ~= file then return source end
    local from, to = source:find(patch.old, 1, true)
    assert(from, "PATCH: text not found in " .. file .. ": " .. patch.old)
    assert(not source:find(patch.old, to + 1, true), "PATCH: text not unique in " .. file .. ": " .. patch.old)
    return source:sub(1, from - 1) .. patch.new .. source:sub(to + 1)
end

-- A sandbox: w.require("fixes.x") loads from `kind`'s folder ("mod" or "probe") with its own globals (w.env) and its
-- own module cache. Put stand-ins for modules in w.stubs and for UE4SS globals in w.env before requiring.
function H.world(kind, patch)
    local w = { stubs = {}, loaded = {}, env = nil }
    w.env = setmetatable({}, { __index = _G })
    w.env._G = w.env
    function w.require(name)
        if w.stubs[name] ~= nil then return w.stubs[name] end
        if w.loaded[name] == nil then
            local file = kind .. ":" .. name:gsub("%.", "/") .. ".lua"
            local chunk = assert(load(patched(file, patch), "@" .. file, "t", w.env))
            local result = chunk(name)
            w.loaded[name] = result == nil and true or result
        end
        return w.loaded[name]
    end
    w.env.require = w.require
    return w
end

-- A local of a loaded module, found through the functions that close over it: H.upvalue(fix.update, "walls").
function H.upvalue(fn, name)
    local seen = {}
    local function search(f)
        if seen[f] then return false end
        seen[f] = true
        local inner = {}
        for i = 1, math.huge do
            local n, v = debug.getupvalue(f, i)
            if not n then break end
            if n == name then return true, v, f, i end
            if type(v) == "function" then inner[#inner + 1] = v end
        end
        for _, v in ipairs(inner) do
            local found, value, owner, index = search(v)
            if found then return found, value, owner, index end
        end
        return false
    end
    local found, value, owner, index = search(fn)
    assert(found, "no upvalue " .. name)
    return value, owner, index
end

-- Deterministic random numbers (xorshift), so a failure repeats.
function H.rng(seed)
    local s = (seed * 2654435761 + 88172645463325252) & 0x7fffffffffffffff
    local r = {}
    function r:next()
        s = s ~ (s << 13)
        s = s ~ (s >> 7)
        s = s ~ (s << 17)
        return (s & 0xffffffff) / 0x100000000
    end
    function r:float(a, b) return a + (b - a) * self:next() end
    function r:int(a, b) return a + math.floor((b - a + 1) * self:next()) end
    function r:bool(p) return self:next() < (p or 0.5) end
    function r:pick(list) return list[self:int(1, #list)] end
    return r
end

-- Nearest float32, the precision the engine keeps positions and velocities in.
function H.f32(x) return (string.unpack("f", string.pack("f", x))) end

function H.near(a, b, tolerance, what)
    if not (math.abs(a - b) <= tolerance) then
        error(string.format("%s: %s, expected %s within %s", what or "value", a, b, tolerance), 2)
    end
end

function H.property(p)
    assert(p.name and p.check and p.world, "a property needs a name, a world and a check")
    assert(p.breaks and #p.breaks > 0, p.name .. ": a property needs a break that it catches")
    H.properties[#H.properties + 1] = p
end

-- Usage: a rule about the repo's own text, read once per file:
--   H.rule { name, files = function(path) return true end, find = function(text, report, path) report(line, why) end,
--            bad = { "text it must flag", ... }, good = { "text it must accept", ... } }
-- `path` is nil for the samples unless the sample is { path, text }.
H.rules = {}
function H.rule(r)
    assert(r.name and r.files and r.find, "a rule needs a name, files and find")
    assert(r.bad and #r.bad > 0 and r.good and #r.good > 0, r.name .. ": a rule needs a bad and a good sample")
    H.rules[#H.rules + 1] = r
end

-- Tracked and new files, as repo paths with forward slashes.
local repoFiles
function H.files()
    if not repoFiles then
        repoFiles = {}
        local listing = io.popen('git -C "' .. H.root .. '" ls-files -co --exclude-standard')
        for path in listing:lines() do
            local f = io.open(H.root .. "/" .. path, "rb")
            if f then f:close() repoFiles[#repoFiles + 1] = path end
        end
        listing:close()
        assert(#repoFiles > 0, "git lists no files")
    end
    return repoFiles
end

function H.read(path) return readSource("repo:" .. path) end

function H.eachLine(text)
    local n, at = 0, 1
    return function()
        if at > #text then return nil end
        local stop = text:find("\n", at, true) or #text + 1
        local line = text:sub(at, stop - 1)
        n, at = n + 1, stop + 1
        return n, line
    end
end

local function violations(r, text, path)
    local found = {}
    r.find(text, function(line, why) found[#found + 1] = { line = line, why = why } end, path)
    return found
end

local function show(v)
    if type(v) ~= "table" then return tostring(v) end
    local keys, out = {}, {}
    for k in pairs(v) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    for _, k in ipairs(keys) do out[#out + 1] = tostring(k) .. "=" .. show(v[k]) end
    return "{" .. table.concat(out, ", ") .. "}"
end

-- nil when every case passes, else the first failing case.
local function firstFailure(p, patch)
    for i = 1, p.cases or (p.gen and 100 or 1) do
        local case = p.gen and p.gen(H.rng(i)) or {}
        local ok, err = xpcall(function() p.check(H.world(p.world, patch), case) end, function(e)
            return type(e) == "string" and e or show(e)
        end)
        if not ok then return string.format("case %d %s: %s", i, show(case), err) end
    end
    return nil
end

local function checkRule(r, fail)
    for i, sample in ipairs(r.bad) do
        local path, text = nil, sample
        if type(sample) == "table" then path, text = sample[1], sample[2] end
        if #violations(r, text, path) == 0 then fail(r, "does not catch its bad sample " .. i) end
    end
    for i, sample in ipairs(r.good) do
        local path, text = nil, sample
        if type(sample) == "table" then path, text = sample[1], sample[2] end
        local found = violations(r, text, path)
        if #found > 0 then fail(r, "flags its good sample " .. i .. ": " .. found[1].why) end
    end
    local shown, total = {}, 0
    for _, path in ipairs(H.files()) do
        if r.files(path) then
            for _, v in ipairs(violations(r, H.read(path), path)) do
                total = total + 1
                if total <= 40 then shown[#shown + 1] = string.format("%s:%d %s", path, v.line, v.why) end
            end
        end
    end
    if total > 0 then fail(r, total .. " violation(s)\n     " .. table.concat(shown, "\n     ")) end
end

function H.run(filter)
    local ran, failed = 0, 0
    local function fail(p, text)
        failed = failed + 1
        print("FAIL " .. p.name .. "\n     " .. text)
    end
    for _, p in ipairs(H.properties) do
        if not filter or p.name:find(filter, 1, true) or p.source:find(filter, 1, true) then
            ran = ran + 1
            local failure = firstFailure(p, nil)
            if failure then
                fail(p, failure)
            else
                for _, b in ipairs(p.breaks) do
                    failure = firstFailure(p, b)
                    if not failure then
                        fail(p, string.format("passes even with the bug put back: %s  ->  %s", b.old, b.new))
                    elseif failure:find("PATCH:", 1, true) then
                        fail(p, failure)
                    end
                end
            end
        end
    end
    for _, rule in ipairs(H.rules) do
        if not filter or rule.name:find(filter, 1, true) or rule.source:find(filter, 1, true) then
            ran = ran + 1
            checkRule(rule, fail)
        end
    end
    print(string.format("%d properties and rules, %d failed", ran, failed))
    return failed == 0 and ran > 0
end

return H
