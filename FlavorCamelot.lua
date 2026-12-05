-- Loaded only by WoWraVox_Camelot.toc (WoW Forever). The retail TOC does not list it, so ns.isForever stays nil there.
local _, ns = ...
ns.isForever = true

-- Fixed cooldowns in Forever, used after a confirmed cast if the client hides the live cooldown.
ns.foreverCastCooldowns = {
    [20925] = 10, [20927] = 10, [20928] = 10, [1239570] = 10, -- Holy Shield
    [26573] = 8, [20116] = 8, [20922] = 8, [20923] = 8, [20924] = 8, -- Consecration
}
