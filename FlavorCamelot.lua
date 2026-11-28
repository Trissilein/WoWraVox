-- Loaded only by WoWraVox_Camelot.toc (WoW Forever). The retail TOC does not list it, so ns.isForever stays nil there.
local _, ns = ...
ns.isForever = true

-- Holy Shield has a fixed ten-second base cooldown; a confirmed cast can anchor its timeline.
ns.foreverCastCooldowns = { [20925] = 10, [20927] = 10, [20928] = 10, [1239570] = 10 }
