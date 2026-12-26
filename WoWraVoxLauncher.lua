local addonName, ns = ...

-- Windfury: a group (created under Add Rule) that says "Oh yeah" on an extra attack.  With an own
-- Assets\OhYeah.mp3 (not shipped) it plays that sample instead.  Addons get no combat log, but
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

    local function hasSample()
        local willPlay, handle = PlaySoundFile(path, "Master")
        if willPlay and handle then StopSound(handle) end
        return willPlay == true
    end

    ns.Windfury = {}
    -- The "Windfury" card under Add Rule: returns the existing group or creates it.
    function ns.Windfury.GetOrCreateRule()
        if not (WoWraVoxDB and WoWraVoxDB.auras) then return end
        for _, rule in ipairs(WoWraVoxDB.auras) do
            if rule.presetID == presetID then
                rule.icon = icon
                return rule
            end
        end
        local rule = ns.newAuraRule()
        rule.name, rule.presetID, rule.icon = "Windfury", presetID, icon
        rule.expireEnabled, rule.expireMessage = false, ""
        local sample = hasSample()
        if sample then registerSound() end
        rule.applyEnabled, rule.applyMessage = not sample, "Oh yeah"
        rule.applySoundEnabled, rule.applySoundMediaName = sample, sample and media or nil
        ns.registerNewRule(rule, "auras")
        table.insert(WoWraVoxDB.auras, rule)
        return rule
    end

    local function play()
        for _, rule in ipairs(WoWraVoxDB and WoWraVoxDB.auras or {}) do
            if rule.presetID == presetID and rule.enabled and ns.Profiles.RuleMatchesCurrentSpecialization(rule) then
                ns.playNotificationSound(rule, "apply")
                if rule.applyEnabled and rule.applyMessage ~= "" then
                    ns._Aura.queueTTS(rule.voiceID, rule.applyMessage, rule.volume, rule.speechSpeed)
                end
            end
        end
    end

    frame:SetScript("OnEvent", function(_, event, _, swingType)
        if event == "PLAYER_ENTERING_WORLD" then
            -- A group has no spell to take an icon from.
            for _, rule in ipairs(WoWraVoxDB and WoWraVoxDB.auras or {}) do
                if rule.presetID == presetID then
                    rule.icon = icon
                    if rule.applySoundMediaName == media then registerSound() end
                end
            end
            return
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
    if SlashCmdList then SlashCmdList.WOWRAVOXOH = play end
end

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
