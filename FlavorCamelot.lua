-- Loaded only by WoWraVox_Camelot.toc (WoW Forever). The retail TOC does not list it, so ns.isForever stays nil there.
local _, ns = ...
ns.isForever = true

-- Known timings for Forever spell ranks. Cooldowns and effect durations are independent.
local holyShield = { cooldown = 10 }
local consecration = { cooldown = 8, effect = 8 }
ns.fixedSpellTimings = {
    [20925] = holyShield, [20927] = holyShield, [20928] = holyShield, [1239570] = holyShield,
    [26573] = consecration, [20116] = consecration, [20922] = consecration, [20923] = consecration, [20924] = consecration,
}
