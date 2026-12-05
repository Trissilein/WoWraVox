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
