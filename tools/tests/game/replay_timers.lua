-- For frame_ceiling.ps1 -EvalFile: joined into one `eval` line, so no comments after code. Needs the probe's PROFILE on.
-- Gives each per-frame function a replay calls through a module table a profile bucket of its own.
local profile = require("lib.profile")
local done = {}
local function time(modName, fnName)
  local m = require(modName)
  local bucket = modName:gsub("^%w+%.", "") .. "." .. fnName
  m[fnName] = profile.wrap(bucket, { f = m[fnName] }).f
  done[#done + 1] = bucket
end
time("lib.actortrace", "sample")
time("lib.anim", "state")
time("lib.input", "apply")
time("lib.input", "sendLeftStick")
time("lib.input", "hold")
time("tools.overlay", "set")
time("lib.realkeys", "down")
time("lib.realkeys", "up")
return table.concat(done, " ")
