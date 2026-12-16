-- The player controller kept between frames: UEHelpers.GetPlayerController() walks the whole object array.
local UEHelpers = require("UEHelpers")

local controller = {}

local RETRY = 0.25 -- seconds between searches while no valid controller is known

local cached = nil
local nextSearch = 0

function controller.get()
    if cached and cached:IsValid() then return cached end
    local now = os.clock()
    if cached and now < nextSearch then return cached end
    nextSearch = now + RETRY
    cached = UEHelpers.GetPlayerController()
    return cached
end

function controller.forget()
    cached, nextSearch = nil, 0
end

return controller
