-- command channel: `eval return require('tools.cuttest').apply('<cut>')` and `.revert('<cut>')`, for
-- tools/tests/game/cut_test.ps1. Each cut is an upper bound on what a cosmetic-only change could save, measured
-- by switching it on and off in the running game; none of them is meant to ship as is:
--   skel       every skeletal mesh but the player's ticks its pose only while rendered (MeshComponentUpdateFlag 2)
--   particles  particle systems whose owner was not rendered in the last 0.2 s stop ticking
--   ak         Wwise components stop ticking (they move sounds with their owner)
-- apply() remembers each object's old value and revert() puts it back (objects freed in between are skipped).
local cuttest = {}
local saved = {}

local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end
local function valid(o) return o and try(function() return o:IsValid() end) end

local function pawnMesh()
    local pc = try(function() return require("UEHelpers").GetPlayerController() end)
    local pawn = valid(pc) and try(function() return pc.Pawn end)
    return valid(pawn) and try(function() return pawn.Mesh end) or nil
end

local cuts = {}
cuts.skel = {
    apply = function(list)
        local mine = pawnMesh()
        local mineAddr = valid(mine) and mine:GetAddress() or 0
        for _, c in ipairs(FindAllOf("SkeletalMeshComponent") or {}) do
            if valid(c) and c:GetAddress() ~= mineAddr then
                local old = try(function() return c.MeshComponentUpdateFlag end)
                if old and old < 2 then
                    c.MeshComponentUpdateFlag = 2
                    list[#list + 1] = { c, old }
                end
            end
        end
    end,
    revert = function(o, old) o.MeshComponentUpdateFlag = old end,
}
-- skel, but only meshes whose owner is not a pawn (props, pickups, scenery: no AI, no attack notifies).
cuts.skelprops = {
    apply = function(list)
        local pawnClass = StaticFindObject("/Script/Engine.Pawn")
        for _, c in ipairs(FindAllOf("SkeletalMeshComponent") or {}) do
            local owner = valid(c) and try(function() return c:GetOwner() end)
            if valid(owner) and try(function() return owner:IsA(pawnClass) end) == false then
                local old = try(function() return c.MeshComponentUpdateFlag end)
                if old and old < 2 then
                    c.MeshComponentUpdateFlag = 2
                    list[#list + 1] = { c, old }
                end
            end
        end
    end,
    revert = cuts.skel.revert,
}
-- Wwise occlusion traces only (OcclusionRefreshInterval 0 turns them off; the component keeps ticking).
cuts.akocclusion = {
    apply = function(list)
        for _, c in ipairs(FindAllOf("AkComponent") or {}) do
            local old = valid(c) and try(function() return c.OcclusionRefreshInterval end)
            if old and old > 0 then
                c.OcclusionRefreshInterval = 0
                list[#list + 1] = { c, old }
            end
        end
    end,
    revert = function(o, old) o.OcclusionRefreshInterval = old end,
}
cuts.particles = {
    apply = function(list)
        for _, c in ipairs(FindAllOf("ParticleSystemComponent") or {}) do
            if valid(c) and try(function() return c:IsComponentTickEnabled() end) then
                local owner = try(function() return c:GetOwner() end)
                if valid(owner) and try(function() return owner:WasRecentlyRendered(0.2) end) == false then
                    c:SetComponentTickEnabled(false)
                    list[#list + 1] = { c, true }
                end
            end
        end
    end,
    revert = function(o) o:SetComponentTickEnabled(true) end,
}
cuts.ak = {
    apply = function(list)
        for _, c in ipairs(FindAllOf("AkComponent") or {}) do
            if valid(c) and try(function() return c:IsComponentTickEnabled() end) then
                c:SetComponentTickEnabled(false)
                list[#list + 1] = { c, true }
            end
        end
    end,
    revert = function(o) o:SetComponentTickEnabled(true) end,
}

function cuttest.apply(name)
    local cut = cuts[name]
    if not cut then return "unknown cut " .. tostring(name) end
    if saved[name] then cuttest.revert(name) end
    local list = {}
    cut.apply(list)
    saved[name] = list
    return string.format("%s: %d changed", name, #list)
end

function cuttest.revert(name)
    local cut, list = cuts[name], saved[name]
    if not cut or not list then return tostring(name) .. ": nothing to revert" end
    local n = 0
    for _, e in ipairs(list) do
        if valid(e[1]) and pcall(cut.revert, e[1], e[2]) then n = n + 1 end
    end
    saved[name] = nil
    return string.format("%s: %d reverted", name, n)
end

return cuttest
