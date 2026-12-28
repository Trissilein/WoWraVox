local addonName, ns = ...

-- Windfury: a group (created under Add Rule) that says "Oh yeah" on a Windfury proc.  With an own
-- Assets\\OhYeah.mp3 (not shipped) it plays that sample instead.  Addons get no combat log, but on Forever a proc
-- arrives as SPELL_UPDATE_COOLDOWN with the proc's spell ID (idea from other Windfury addons, e.g.
-- github.com/GuppitusMaximus/windfury).  With debug logging on, the raw combat events go to the "windfury" log stream.
do
    local presetID, media, icon = "windfury", "Oh Yeah", 136114 -- Windfury Totem icon
    local path = "Interface\\AddOns\\WoWraVox\\Assets\\OhYeah.mp3"
    -- Totem and weapon proc spells.
    local procIDs = {}
    for _, id in ipairs({ 8516, 10608, 10610, 439440, 439441, 8233, 8236, 10484, 16361, 16363 }) do procIDs[id] = true end
    local minGap, lastProc = 0.3, -10
    local frame = CreateFrame("Frame")

    local function public(value) return not (issecretvalue and issecretvalue(value)) end
    -- Automatic with WoWraVox's debug logging: which procs and buffs the client reports in combat while a Windfury
    -- group exists, each at most every 10 s.  The cap is set at load, or the login prune cuts the stream to 400.
    if ns.Log then ns.Log.SetCap("windfury", 3000) end
    local logged = {}
    local function log(...)
        if not (ns.Log and ns.AuraSoundFallback and ns.AuraSoundFallback.debugEnabled == true
            and InCombatLockdown()) then return end
        for _, rule in ipairs(WoWraVoxDB and WoWraVoxDB.auras or {}) do
            if rule.presetID == presetID then
                local parts = {}
                for i = 1, select("#", ...) do
                    local value = select(i, ...)
                    parts[#parts + 1] = public(value) and tostring(value) or "secret"
                end
                local line, now = table.concat(parts, " "), GetTime()
                if line ~= "PROC" and logged[line] and now - logged[line] < 10 then return end
                logged[line] = now
                ns.Log.Add("windfury", ("%.3f %s"):format(now, line))
                return
            end
        end
    end

    -- Reckoning: an ordinary stacks rule on the stored charges (max 4).
    local reckoningPreset, reckoningSpell = "reckoning", 1326084
    local finishMedia, finishPath = "Finish Him", "Interface\\AddOns\\WoWraVox\\Assets\\FinishHim.mp3"

    local function registerSound(name, file)
        local library = LibStub and LibStub("LibSharedMedia-3.0", true)
        if library then library:Register("sound", name or media, file or path) end
    end

    local function hasSample(file)
        local willPlay, handle = PlaySoundFile(file or path, "Master")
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

    ns.Reckoning = {}
    -- The "Reckoning" card under Add Rule: returns the existing group or creates it.
    function ns.Reckoning.GetOrCreateRule()
        if not (WoWraVoxDB and WoWraVoxDB.auras) then return end
        for _, rule in ipairs(WoWraVoxDB.auras) do
            if rule.presetID == reckoningPreset then return rule end
        end
        local rule = ns.newAuraRule()
        rule.name, rule.presetID = "Reckoning", reckoningPreset
        rule.spellIDs = { reckoningSpell }
        rule.applyEnabled, rule.expireEnabled = false, false
        rule.applyMessage, rule.expireMessage = "", ""
        rule.stackThresholdEnabled, rule.stackThreshold = true, 4
        local sample = hasSample(finishPath)
        if sample then registerSound(finishMedia, finishPath) end
        rule.stacksReachedEnabled, rule.stacksReachedMessage = not sample, "Finish him"
        rule.stacksReachedSoundEnabled, rule.stacksReachedSoundMediaName = sample, sample and finishMedia or nil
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

    -- A real cooldown (its own or the global one) carries a category; a proc does not.
    local function onCooldown(spellID, baseSpellID, category, startRecoveryCategory)
        if not (public(spellID) and public(baseSpellID) and public(category) and public(startRecoveryCategory)) then return end
        if not (procIDs[spellID] or procIDs[baseSpellID]) then return end
        if (category or 0) ~= 0 or (startRecoveryCategory or 0) ~= 0 then return end
        local now = GetTime()
        if now - lastProc < minGap then return end
        lastProc = now
        log("PROC")
        play()
    end

    frame:SetScript("OnEvent", function(_, event, ...)
        if event == "PLAYER_ENTERING_WORLD" then
            -- A group has no spell to take an icon from.
            for _, rule in ipairs(WoWraVoxDB and WoWraVoxDB.auras or {}) do
                if rule.presetID == presetID then
                    rule.icon = icon
                    if rule.applySoundMediaName == media then registerSound() end
                end
                if rule.stacksReachedSoundMediaName == finishMedia then registerSound(finishMedia, finishPath) end
            end
            -- Own samples show up in the sound list as soon as the file is there (played and stopped at once).
            if hasSample() then registerSound() end
            if hasSample(finishPath) then registerSound(finishMedia, finishPath) end
            return
        end
        if event == "UNIT_AURA" then
            local _, info = ...
            local added = info and info.addedAuras
            if public(added) then -- in combat the client makes the list secret, ipairs would error
                for _, aura in ipairs(added or {}) do log("AURA", aura.spellId, aura.name) end
            end
            return
        end
        if event == "SPELL_UPDATE_COOLDOWN" then
            -- Procs carry no category; real cooldowns would only flood the log.
            local spellID, baseSpellID, category, startRecoveryCategory = ...
            if public(category) and public(startRecoveryCategory) and category == nil and startRecoveryCategory == nil then
                log("CD", spellID, baseSpellID)
            end
            onCooldown(spellID, baseSpellID, category, startRecoveryCategory)
        end
    end)
    frame:RegisterEvent("PLAYER_ENTERING_WORLD")
    pcall(frame.RegisterEvent, frame, "SPELL_UPDATE_COOLDOWN")
    pcall(frame.RegisterUnitEvent, frame, "UNIT_AURA", "player")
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
