-- For frame_ceiling.ps1 -EvalFile (sent as one `eval` line: lines starting with -- are dropped, the rest
-- joined with spaces, so no comments after code). Needs the probe's PROFILE on: puts a profile bucket of
-- its own on each per-frame function a running replay calls through a module table, so the profile lines
-- split tools/replay.lua's share into them; what is left in "replay" is its own code and local helpers
-- (the trace row's inputDiagnostics calls, driveCamera, gameTurnedCamera). Done once per launch.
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
