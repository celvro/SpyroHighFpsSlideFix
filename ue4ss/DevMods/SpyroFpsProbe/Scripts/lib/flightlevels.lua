-- The flight levels and speedways, all flown (as in tools/Get-Coverage.ps1): nothing walks there, a travel never counts as
-- arrived, and a crash screen stops a run.
local levels = {}
for id in ("LS105 LS111 LS117 LS123 LS129 LS209 LS220 LS221 LS228 LS307 LS316 LS325 LS334"):gmatch("%S+") do levels[id] = true end
return levels
