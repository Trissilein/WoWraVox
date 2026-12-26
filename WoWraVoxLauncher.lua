local addonName, ns = ...
local launcher, compartmentEntry
local icons = {
    off = "Interface\\AddOns\\WoWraVox\\Assets\\WoWraVoxIcon.tga",
    active = "Interface\\AddOns\\WoWraVox\\Assets\\WoWraVoxLearningActive.tga",
    paused = "Interface\\AddOns\\WoWraVox\\Assets\\WoWraVoxLearningPaused.tga",
}

local function click(button)
    if button == "LeftButton" and IsShiftKeyDown and IsShiftKeyDown() then
        ns.SpellTiming.ToggleLearningPause()
    elseif (button == "LeftButton" or button == nil) and ns.ToggleOptions then
        ns.ToggleOptions()
    end
end

local function addTooltipLines(tooltip)
    local state = ns.SpellTiming.GetLearningState()
    tooltip:AddLine("WoWraVox", 1, 0.82, 0.2)
    if state == "active" then
        tooltip:AddLine(ns.L("Learning active"), 1, 0.4, 0.4)
        tooltip:AddLine(ns.L("Shift-click to pause learning"), 0.85, 0.88, 0.94)
    elseif state == "paused" then
        tooltip:AddLine(ns.L("Learning paused"), 1, 0.8, 0.5)
        tooltip:AddLine(ns.L("Shift-click to resume learning"), 0.85, 0.88, 0.94)
    else
        tooltip:AddLine(ns.L("Learning off"), 0.7, 0.72, 0.76)
    end
    tooltip:AddLine(ns.L("Click: open settings"), 0.85, 0.88, 0.94)
end

ns.SpellTiming.onLearningStateChanged = function()
    local icon = icons[ns.SpellTiming.GetLearningState()]
    if launcher then launcher.icon = icon end
    if compartmentEntry then compartmentEntry.icon = icon end
end

local function registerLaunchers()
    if not launcher and LibStub then
        local broker = LibStub("LibDataBroker-1.1", true)
        if broker then
            launcher = broker:NewDataObject(addonName, {
                type = "launcher",
                label = "WoWraVox",
                tocname = addonName,
                icon = icons[ns.SpellTiming.GetLearningState()],
                OnClick = function(_, button) click(button) end,
                OnTooltipShow = addTooltipLines,
            })
        end
    end
    if not compartmentEntry and AddonCompartmentFrame and AddonCompartmentFrame.RegisterAddon then
        -- Register our own row so its icon can reflect the current state when the menu opens.
        compartmentEntry = {
            text = "WoWraVox",
            icon = icons[ns.SpellTiming.GetLearningState()],
            func = function(_, input) click(input and input.buttonName) end,
            funcOnEnter = function(button)
                if not GameTooltip then return end
                GameTooltip:SetOwner(button, "ANCHOR_LEFT")
                addTooltipLines(GameTooltip)
                GameTooltip:Show()
            end,
            funcOnLeave = function() if GameTooltip then GameTooltip:Hide() end end,
        }
        AddonCompartmentFrame:RegisterAddon(compartmentEntry)
    end
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:SetScript("OnEvent", function()
    registerLaunchers()
    if launcher and compartmentEntry then frame:UnregisterAllEvents() end
end)

-- ponytail: temporary probe, /wvwf toggles. Records what the client reports around a Windfury proc; remove once
-- the Windfury trigger is built.
do
    local probe, start = CreateFrame("Frame"), 0
    local function text(value)
        if issecretvalue and issecretvalue(value) then return "secret" end
        return tostring(value)
    end
    local function add(...)
        local log = WoWraVoxProfilesDB and WoWraVoxProfilesDB.wfProbe
        if not log or #log >= 3000 then return end
        local parts = { ("%.3f"):format(GetTime() - start) }
        for i = 1, select("#", ...) do parts[#parts + 1] = text((select(i, ...))) end
        log[#log + 1] = table.concat(parts, " ")
    end
    probe:SetScript("OnEvent", function(_, event, ...)
        if event == "UNIT_AURA" then
            local _, info = ...
            for _, aura in ipairs(info and info.addedAuras or {}) do add("AURA+", aura.spellId, aura.name) end
        else
            add(event, ...)
        end
    end)
    SLASH_WOWRAVOXWF1 = "/wvwf"
    SlashCmdList.WOWRAVOXWF = function()
        if probe.active then
            probe.active = false
            probe:UnregisterAllEvents()
            print("WoWraVox Windfury probe OFF: " .. #WoWraVoxProfilesDB.wfProbe .. " lines. /reload to save.")
            return
        end
        probe.active, start, WoWraVoxProfilesDB.wfProbe = true, GetTime(), {}
        pcall(probe.RegisterEvent, probe, "PLAYER_SWING")
        probe:RegisterUnitEvent("UNIT_COMBAT", "target", "player")
        probe:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
        probe:RegisterUnitEvent("UNIT_AURA", "player")
        print("WoWraVox Windfury probe ON. Fight with Windfury, then /wvwf again.")
    end
end

-- Windfury: a group (created under Add Rule) that plays its "apply" sound on an extra attack.  Addons get no combat log, but
-- an extra attack shows up as a main-hand swing right after the previous one.
-- ponytail: any extra attack counts (Reckoning too).
do
    local presetID, media, icon = "windfury", "Oh Yeah", 136114 -- Windfury Totem icon
    local path = "Interface\\AddOns\\WoWraVox\\Assets\\OhYeah.mp3"
    local last
    local frame = CreateFrame("Frame")

    local function registerSound()
        local library = LibStub and LibStub("LibSharedMedia-3.0", true)
        if library then library:Register("sound", media, path) end
    end

    ns.Windfury = {}
    -- The "Windfury" card under Add Rule: returns the existing group or creates it.
    function ns.Windfury.GetOrCreateRule()
        if not (WoWraVoxDB and WoWraVoxDB.auras) then return end
        registerSound()
        for _, rule in ipairs(WoWraVoxDB.auras) do
            if rule.presetID == presetID then
                rule.icon = icon
                return rule
            end
        end
        local rule = ns.newAuraRule()
        rule.name, rule.presetID, rule.icon = "Windfury", presetID, icon
        rule.applyEnabled, rule.expireEnabled = false, false
        rule.applyMessage, rule.expireMessage = "", ""
        rule.applySoundEnabled, rule.applySoundMediaName = true, media
        ns.registerNewRule(rule, "auras")
        table.insert(WoWraVoxDB.auras, rule)
        return rule
    end

    local function play()
        for _, rule in ipairs(WoWraVoxDB and WoWraVoxDB.auras or {}) do
            if rule.presetID == presetID and rule.enabled and ns.Profiles.RuleMatchesCurrentSpecialization(rule) then
                ns.playNotificationSound(rule, "apply")
            end
        end
    end

    frame:SetScript("OnEvent", function(_, event, _, swingType)
        if event == "PLAYER_ENTERING_WORLD" then
            -- A group has no spell to take an icon from.
            for _, rule in ipairs(WoWraVoxDB and WoWraVoxDB.auras or {}) do
                if rule.presetID == presetID then rule.icon = icon end
            end
            return registerSound()
        end
        if issecretvalue and issecretvalue(swingType) then return end
        local mainHand = Enum and Enum.PlayerSwingType and Enum.PlayerSwingType.MainHand
        if swingType ~= nil and swingType ~= mainHand then return end
        local now = GetTime()
        if last and now - last < 0.5 then play() end
        last = now
    end)
    frame:RegisterEvent("PLAYER_ENTERING_WORLD")
    pcall(frame.RegisterEvent, frame, "PLAYER_SWING")
    SLASH_WOWRAVOXOH1 = "/wvoh"
    SlashCmdList.WOWRAVOXOH = play
end
