local _, ns = ...

local function publicID(value)
    if issecretvalue and issecretvalue(value) then return nil end
    if type(value) == "number" and value > 0 and value == math.floor(value) then return value end
    return nil
end

local function field(data, key)
    local ok, value = pcall(function() return data[key] end)
    if not ok or (issecretvalue and issecretvalue(value)) then return nil end
    return value
end

local function hasOwnLine(tooltip, label)
    local ok, name = pcall(tooltip.GetName, tooltip)
    if not ok or not name then return true end
    local lineOK, count = pcall(tooltip.NumLines, tooltip)
    if not lineOK or type(count) ~= "number" then return true end
    for index = 1, count do
        local left = _G[name .. "TextLeft" .. index]
        if left then
            local textOK, text = pcall(left.GetText, left)
            if textOK and (not issecretvalue or not issecretvalue(text)) and text == label then
                return true
            end
        end
    end
    return false
end

local function addID(tooltip, label, id)
    id = publicID(id)
    if not id or hasOwnLine(tooltip, label) then return end
    local ok = pcall(tooltip.AddDoubleLine, tooltip, label, tostring(id), 0.83, 0.68, 0.35, 1, 1, 1)
    if ok then pcall(tooltip.Show, tooltip) end
end

local function decorateSpell(tooltip, data)
    local spellID = publicID(field(data, "id"))
    if not spellID then return end
    addID(tooltip, "WoWraVox Spell-ID", spellID)
end

local function observeSpell(data)
    local spellID = publicID(field(data, "id"))
    if spellID and ns.ObserveSpell then ns.ObserveSpell(spellID, "Seen aura/spell") end
end

local function decorateItem(tooltip, data)
    local itemID = publicID(field(data, "id"))
    if not itemID then return end
    addID(tooltip, "WoWraVox Item-ID", itemID)
    local associated = {}
    if C_Item and C_Item.GetItemSpell then
        local ok, _, spellID = pcall(C_Item.GetItemSpell, itemID)
        spellID = ok and publicID(spellID)
        if spellID then associated[spellID] = true end
    end
    if C_Item and C_Item.GetFirstTriggeredSpellForItem and C_Item.GetItemQualityByID then
        local qualityOK, quality = pcall(C_Item.GetItemQualityByID, itemID)
        if qualityOK and (not issecretvalue or not issecretvalue(quality)) and type(quality) == "number" then
            local spellOK, spellID = pcall(C_Item.GetFirstTriggeredSpellForItem, itemID, quality)
            spellID = spellOK and publicID(spellID)
            if spellID then associated[spellID] = true end
        end
    end
    local ids = {}
    for spellID in pairs(associated) do table.insert(ids, spellID) end
    table.sort(ids)
    if #ids == 0 or hasOwnLine(tooltip, "WoWraVox Item-Spell-ID") then return end
    local strings = {}
    for _, spellID in ipairs(ids) do table.insert(strings, tostring(spellID)) end
    local ok = pcall(tooltip.AddDoubleLine, tooltip, "WoWraVox Item-Spell-ID", table.concat(strings, ", "), 0.83, 0.68, 0.35, 1, 1, 1)
    if ok then pcall(tooltip.Show, tooltip) end
end

local function enabled()
    return type(WoWraVoxDB) == "table" and type(WoWraVoxDB.settings) == "table" and WoWraVoxDB.settings.tooltipIDs
end

local function addSpellID(tooltip, spellID)
    spellID = publicID(spellID)
    if not spellID then return end
    if ns.ObserveSpell then ns.ObserveSpell(spellID, "Seen aura/spell") end
    if enabled() then addID(tooltip, "WoWraVox Spell-ID", spellID) end
end

local function addAuraID(tooltip, aura)
    if aura then addSpellID(tooltip, field(aura, "spellId")) end
end

local function hookAuraByIndex(method)
    if not (GameTooltip[method] and C_UnitAuras and C_UnitAuras.GetAuraDataByIndex) then return end
    hooksecurefunc(GameTooltip, method, function(tooltip, unit, index, filter)
        local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, unit, index, filter)
        if ok then addAuraID(tooltip, aura) end
    end)
end

local function hookAuraByInstance(method)
    if not (GameTooltip[method] and C_UnitAuras and C_UnitAuras.GetAuraDataByAuraInstanceID) then return end
    hooksecurefunc(GameTooltip, method, function(tooltip, unit, auraInstanceID)
        local ok, aura = pcall(C_UnitAuras.GetAuraDataByAuraInstanceID, unit, auraInstanceID)
        if ok then addAuraID(tooltip, aura) end
    end)
end

if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.UnitAura, function(tooltip, data)
        if data then observeSpell(data) end
        if enabled() and tooltip and data then decorateSpell(tooltip, data) end
    end)
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Spell, function(tooltip, data)
        if data then observeSpell(data) end
        if enabled() and tooltip and data then decorateSpell(tooltip, data) end
    end)
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
        if enabled() and tooltip and data then decorateItem(tooltip, data) end
    end)
end

if hooksecurefunc and GameTooltip then
    hooksecurefunc(GameTooltip, "SetSpellByID", function(tooltip, spellID)
        addSpellID(tooltip, spellID)
    end)
    hooksecurefunc(GameTooltip, "SetSpellBookItem", function(tooltip, slotIndex, bookType)
        if not (C_SpellBook and C_SpellBook.GetSpellBookItemInfo) then return end
        local ok, info = pcall(C_SpellBook.GetSpellBookItemInfo, slotIndex, bookType)
        if ok and info then addSpellID(tooltip, field(info, "spellID")) end
    end)
    hooksecurefunc(GameTooltip, "SetAction", function(tooltip, actionSlot)
        local ok, actionType, actionID, subType = pcall(GetActionInfo, actionSlot)
        if not ok then return end
        if actionType == "spell" then
            addSpellID(tooltip, actionID)
        elseif actionType == "macro" then
            if subType == "spell" then
                addSpellID(tooltip, actionID)
            elseif not subType and GetMacroSpell then
                local macroOK, spellID, _, legacySpellID = pcall(GetMacroSpell, actionID)
                if macroOK then addSpellID(tooltip, publicID(spellID) or legacySpellID) end
            end
        end
    end)
    hooksecurefunc(GameTooltip, "SetItemByID", function(tooltip, itemID)
        if enabled() then decorateItem(tooltip, { id = itemID }) end
    end)
    hookAuraByIndex("SetUnitAura")
    hookAuraByIndex("SetUnitBuff")
    hookAuraByIndex("SetUnitDebuff")
    hookAuraByInstance("SetUnitAuraByAuraInstanceID")
    hookAuraByInstance("SetUnitBuffByAuraInstanceID")
    hookAuraByInstance("SetUnitDebuffByAuraInstanceID")
end

-- Cooldown Manager buff icons show Blizzard's own tooltip, which carries no spell ID, and the aura data behind it
-- is hidden in combat. The viewer's configuration still names the spell, so the ID comes from there.
local function cdmInfoSpellIDs(info)
    if type(info) ~= "table" then return nil end
    local ids, seen = {}, {}
    local function add(id)
        id = publicID(id)
        if id and not seen[id] then
            seen[id] = true
            table.insert(ids, id)
        end
    end
    add(field(info, "overrideSpellID"))
    add(field(info, "overrideTooltipSpellID"))
    add(field(info, "spellID"))
    local linked = field(info, "linkedSpellIDs")
    if type(linked) == "table" and not (issecrettable and issecrettable(linked)) then
        for _, spellID in ipairs(linked) do add(spellID) end
    end
    return #ids > 0 and ids or nil
end

local function cdmSpellIDs(frame)
    local cdID = frame and frame.cooldownID
    if not (C_CooldownViewer and C_CooldownViewer.GetCooldownViewerCooldownInfo) then return nil end
    if type(cdID) ~= "number" or (issecretvalue and issecretvalue(cdID)) then return nil end
    local ok, info = pcall(C_CooldownViewer.GetCooldownViewerCooldownInfo, cdID)
    if not ok then return nil end
    local ids, seen = {}, {}
    local function add(id)
        id = publicID(id)
        if id and not seen[id] then seen[id] = true; ids[#ids + 1] = id end
    end
    -- A shared seal entry lists every possible seal. The frame knows which aura is actually running.
    for _, method in ipairs({ "GetAuraSpellID", "GetSpellID" }) do
        if type(frame[method]) == "function" then
            local readOK, id = pcall(frame[method], frame)
            if readOK then add(id) end
        end
    end
    for _, id in ipairs(cdmInfoSpellIDs(info) or {}) do add(id) end
    return #ids > 0 and ids or nil
end

local function scanCDMViewer(name, targets, found)
    local viewer = _G[name]
    local pool = viewer and viewer.itemFramePool
    if not (pool and type(pool.EnumerateActive) == "function") then return false end
    local ok = pcall(function()
        for frame in pool:EnumerateActive() do
            local ids = cdmSpellIDs(frame)
            for _, spellID in ipairs(ids or {}) do
                if targets[spellID] then found[spellID] = true end
            end
        end
    end)
    return ok
end

ns.AuraCDM = ns.AuraCDM or {}
function ns.AuraCDM.CheckTracked(targets)
    local found = {}
    if type(targets) ~= "table" then return found, false end
    local iconsKnown = scanCDMViewer("BuffIconCooldownViewer", targets, found)
    local barsKnown = scanCDMViewer("BuffBarCooldownViewer", targets, found)
    return found, iconsKnown and barsKnown
end

function ns.AuraCDM.GetEffectStatuses(rule)
    local statuses, auraTargets, targetToAuras = {}, {}, {}
    if type(rule) ~= "table" or type(rule.spellIDs) ~= "table" then return statuses end
    local function addTarget(auraID, spellID)
        if not publicID(spellID) then return end
        auraTargets[spellID] = true
        targetToAuras[spellID] = targetToAuras[spellID] or {}
        targetToAuras[spellID][auraID] = true
    end
    for _, auraID in ipairs(rule.spellIDs) do
        auraID = publicID(auraID)
        if auraID then
            local secrecy = ns._Aura and ns._Aura.auraSecrecy and ns._Aura.auraSecrecy(auraID) or "unknown"
            local combatState = ns._Aura and ns._Aura.combatInfo and ns._Aura.combatInfo(auraID, rule)
            if combatState == "spoken" then
                statuses[auraID] = { key = "direct" }
            else
                addTarget(auraID, auraID)
                local castID = ns._Aura and ns._Aura.castIDFor and ns._Aura.castIDFor(rule, auraID)
                addTarget(auraID, castID)
                statuses[auraID] = { key = combatState == "cast" and "ownCast" or "unknown", secrecy = secrecy }
            end
        end
    end
    if not next(auraTargets) then return statuses end

    local priority = { unknown = 1, unavailable = 2, unlearned = 3, ownCast = 4, available = 5, tracked = 6, direct = 7 }
    local function setStatus(auraID, key)
        local current = statuses[auraID]
        if not current or (priority[key] or 0) > (priority[current.key] or 0) then
            statuses[auraID] = { key = key, secrecy = current and current.secrecy }
        end
    end
    local tracked = ns.AuraCDM.CheckTracked(auraTargets)
    for spellID in pairs(tracked or {}) do
        for auraID in pairs(targetToAuras[spellID] or {}) do setStatus(auraID, "tracked") end
    end

    local api = C_CooldownViewer
    local categories = Enum and Enum.CooldownViewerCategory
    if not (api and type(api.GetCooldownViewerCategorySet) == "function"
        and type(api.GetCooldownViewerCooldownInfo) == "function" and categories) then
        return statuses
    end
    if type(api.IsCooldownViewerAvailable) == "function" then
        local ok, available = pcall(api.IsCooldownViewerAvailable)
        if not ok or available ~= true then return statuses end
    end
    local complete = true
    local function scanCategory(category, isTracked)
        if category == nil then complete = false; return end
        local ok, cooldownIDs = pcall(api.GetCooldownViewerCategorySet, category, true)
        if not ok or type(cooldownIDs) ~= "table" or (issecretvalue and issecretvalue(cooldownIDs))
            or (issecrettable and issecrettable(cooldownIDs)) then
            complete = false
            return
        end
        for _, cdID in ipairs(cooldownIDs) do
            cdID = publicID(cdID)
            if cdID then
                local infoOK, info = pcall(api.GetCooldownViewerCooldownInfo, cdID)
                if not infoOK then
                    complete = false
                elseif type(info) == "table" then
                    local matches = {}
                    for _, spellID in ipairs(cdmInfoSpellIDs(info) or {}) do
                        for auraID in pairs(targetToAuras[spellID] or {}) do matches[auraID] = true end
                    end
                    if next(matches) then
                        local hasAuraValue, selfAuraValue = field(info, "hasAura"), field(info, "selfAura")
                        local isKnown = field(info, "isKnown")
                        if hasAuraValue == nil or selfAuraValue == nil or isKnown == nil then complete = false end
                        local hasAura = hasAuraValue == true or selfAuraValue == true
                        if hasAura and isKnown == true then
                            for auraID in pairs(matches) do setStatus(auraID, isTracked and "tracked" or "available") end
                        elseif hasAura and isKnown == false then
                            for auraID in pairs(matches) do setStatus(auraID, "unlearned") end
                        end
                    end
                else
                    complete = false
                end
            end
        end
    end
    scanCategory(categories.HiddenPassive, false)
    scanCategory(categories.TrackedBuff, true)
    scanCategory(categories.TrackedBar, true)

    for auraID, status in pairs(statuses) do
        if status.key == "unknown" and complete then
            if status.secrecy == "always" or status.secrecy == "contextual" then
                status.key = "unavailable"
            end
        end
    end
    return statuses
end

local loweredMainWindow
local settingsHideHook

local function restoreMainWindowStrata()
    local state = loweredMainWindow
    loweredMainWindow = nil
    if state and state.frame and type(state.frame.SetFrameStrata) == "function" then
        pcall(state.frame.SetFrameStrata, state.frame, state.strata)
    end
end

function ns.AuraCDM.OpenSettings()
    if InCombatLockdown and InCombatLockdown() then return false, "combat" end
    local settings = _G.CooldownViewerSettings
    if not (settings and type(settings.ShowUIPanel) == "function") then return false, "unavailable" end

    local main = _G.WoWraVoxOptions
    local canLower = main and type(main.GetFrameStrata) == "function" and type(main.SetFrameStrata) == "function"
    if canLower and settingsHideHook ~= settings and type(settings.HookScript) == "function" then
        local hookOK = pcall(settings.HookScript, settings, "OnHide", restoreMainWindowStrata)
        if hookOK then settingsHideHook = settings end
    end

    local ok = pcall(settings.ShowUIPanel, settings)
    if ok and canLower and settingsHideHook == settings and not loweredMainWindow then
        local readOK, originalStrata = pcall(main.GetFrameStrata, main)
        if readOK and type(originalStrata) == "string" and originalStrata ~= "MEDIUM" then
            local lowerOK = pcall(main.SetFrameStrata, main, "MEDIUM")
            if lowerOK then loweredMainWindow = { frame = main, strata = originalStrata } end
        end
    elseif not ok then
        restoreMainWindowStrata()
    end
    return ok, ok and nil or "unavailable"
end

-- Whether a buff icon is lit: isActive, else wasSetFromAura, else an attached aura instance. nil while the answer is
-- hidden (a secret isActive is never second-guessed) or missing: only positive readings count, never an absence.
local function cdmFrameActive(frame)
    local ok, active, setFromAura, instanceID = pcall(function()
        return frame.isActive, frame.wasSetFromAura, frame.auraInstanceID
    end)
    if not ok then return nil end
    if issecretvalue and issecretvalue(active) then return nil end
    if type(active) == "boolean" then return active end
    if type(setFromAura) == "boolean" and not (issecretvalue and issecretvalue(setFromAura)) then return setFromAura end
    if type(instanceID) == "number" and not (issecretvalue and issecretvalue(instanceID)) then return true end
    return nil
end

-- Times straight from the Cooldown Manager. In combat its start and remaining time are hidden, but the aura instance
-- and the full duration of an aura frame stay readable (measured with /wvcdm); a buff bar has no duration of its own,
-- so it is looked up on the Essential/Utility frame showing the same aura instance.
local function publicNumber(value)
    if type(value) ~= "number" or (issecretvalue and issecretvalue(value)) then return nil end
    return value
end

local CDM_TIMING_VIEWERS = { "EssentialCooldownViewer", "UtilityCooldownViewer" }
local CDM_BUFF_VIEWERS = { "BuffIconCooldownViewer", "BuffBarCooldownViewer" }
local displayedStacks = setmetatable({}, { __mode = "k" })

local function stackDisplayCount(value)
    if publicNumber(value) then return value end
    if (issecretvalue and issecretvalue(value)) or type(value) ~= "string" then return nil end
    local text = value:match("^%s*(.-)%s*$")
    if text == "" then return 0 end
    return tonumber(text:match("(%d+)"))
end

local function readStackLabel(frame)
    if type(frame.GetApplicationsFontString) ~= "function" then return nil end
    local ok, label = pcall(frame.GetApplicationsFontString, frame)
    if not (ok and label and type(label.GetText) == "function") then return nil end
    local read, value = pcall(label.GetText, label)
    local count = read and stackDisplayCount(value)
    -- An empty label can hide a single stack. Let the aura APIs resolve it.
    if count and count > 0 then return count end
end

local function sampleFrameStacks(frame, displayCount, displayStatus, baselineSpellID)
    local recorder = ns.Recorder
    local echo = ns.SealEcho
    local learner = ns.AuraLearning
    local probing = echo and echo.IsProbing and echo.IsProbing()
    local learning = learner and learner.IsEnabled and learner.IsEnabled()
    local stackTracking = ns._Aura and ns._Aura.hasStackRules and ns._Aura.hasStackRules()
    if not ((recorder and recorder.IsRecording()) or (echo and echo.IsEnabled()) or probing or learning or stackTracking) then return end
    if not (frame.GetAuraDataUnit and frame.GetAuraDataCached) then return end
    local unit = frame:GetAuraDataUnit()
    local candidates
    if probing then
        for _, id in ipairs(cdmSpellIDs(frame) or {}) do
            if echo.Tracks(id) then
                candidates = (candidates and candidates .. "/" or "") .. id
            end
        end
        if candidates then
            echo.Trace("CDM configured " .. candidates, (issecretvalue and issecretvalue(unit)) and "unit=hidden"
                or "unit=" .. tostring(unit))
            if displayStatus then echo.Trace("CDM counter " .. candidates, displayStatus) end
        end
    end
    if (issecretvalue and issecretvalue(unit)) or unit ~= "player" then return end
    local readOK, aura = pcall(frame.GetAuraDataCached, frame)
    if not readOK or (issecretvalue and issecretvalue(aura))
        or (type(aura) == "table" and issecrettable and issecrettable(aura)) then
        aura = nil
    end
    local spellID = publicID(field(aura, "spellId"))
    if not spellID and type(frame.GetAuraSpellID) == "function" then
        local ok, id = pcall(frame.GetAuraSpellID, frame)
        if ok then spellID = publicID(id) end
    end
    if not spellID and echo and type(frame.GetLinkedSpell) == "function" then
        -- A shared CDM row can expose its active linked echo even when the aura ID is hidden.
        local ok, id = pcall(frame.GetLinkedSpell, frame)
        id = ok and publicID(id)
        if id and echo.Tracks(id) then spellID = id end
    end
    if not spellID then
        if candidates then
            echo.Trace("CDM aura " .. candidates, "spell=unknown display=" .. tostring(displayCount))
        end
        return
    end
    if baselineSpellID and spellID ~= baselineSpellID then return end
    local auraInstanceID = publicID(field(aura, "auraInstanceID"))
    local frameInstanceID = publicID(field(frame, "auraInstanceID"))
    local instanceID = frameInstanceID or auraInstanceID
    local auraMatchesFrame = not (auraInstanceID and frameInstanceID and auraInstanceID ~= frameInstanceID)
    local auraCount = auraMatchesFrame and publicNumber(field(aura, "applications")) or nil
    if baselineSpellID then
        if not auraMatchesFrame then return end
        displayCount = readStackLabel(frame)
        if auraCount == 0 then auraCount = nil end
    end
    local count = displayCount or auraCount
    local countSource = displayCount ~= nil and "cdm-display" or auraCount ~= nil and "aura" or "unknown"
    if count == nil and instanceID and C_UnitAuras and C_UnitAuras.GetAuraApplicationDisplayCount then
        local ok, value = pcall(C_UnitAuras.GetAuraApplicationDisplayCount, "player", instanceID, 1)
        if ok and type(value) == "string" and not (issecretvalue and issecretvalue(value)) then
            count = value == "" and not baselineSpellID and 0 or tonumber(value)
            if count ~= nil then countSource = "cdm-api-display" end
        end
    end
    if count == nil and instanceID and type(frame.GetApplicationsText) == "function" then
        local ok, value = pcall(frame.GetApplicationsText, frame)
        if ok and not (issecretvalue and issecretvalue(value)) then
            count = publicNumber(value)
            if count == nil and type(value) == "string" then count = tonumber(value) end
            if count ~= nil then countSource = "cdm-icon" end
        end
    end
    if baselineSpellID then
        local expires = publicNumber(field(aura, "expirationTime"))
        if expires and expires > 0 and expires <= GetTime() then return end
        if count and count > 0 and count == math.floor(count) then
            ns._Aura.observeStacks(spellID, count, instanceID, "cdm-baseline", true)
            return true, expires
        end
        return
    end
    local isEcho = echo and echo.Tracks(spellID)
    local shown = displayedStacks[frame]
    local now = GetTime and GetTime() or 0
    if displayCount ~= nil then
        displayedStacks[frame] = { spellID = spellID, instanceID = instanceID, count = displayCount, at = now }
    elseif shown then
        local sameAura = shown.spellID == spellID and shown.instanceID ~= nil and instanceID == shown.instanceID
        if sameAura and now - shown.at <= 1 then
            -- Cached aura data can lag the rendered CDM stack label by one update cycle.
            count, countSource = shown.count, "cdm-display-cache"
        else
            displayedStacks[frame] = nil
        end
    end
    if learning then learner.ObserveCDMStacks(spellID, count, countSource, instanceID) end
    if probing and (isEcho or candidates) then
        echo.Trace("CDM aura " .. (candidates or spellID), string.format("spell=%d count=%s instance=%s source=%s",
            spellID, tostring(count), tostring(instanceID), countSource))
    end
    local observedCount, observedInstance = count, instanceID
    if displayCount == nil and countSource == "aura" and (stackTracking or (isEcho and echo.IsEnabled())) then
        local current, currentInstance, status = ns._Aura.readPlayerStacks(spellID)
        if status == "readable" and currentInstance and instanceID == currentInstance then
                observedCount, observedInstance = current, currentInstance
                countSource = "player-aura"
        end
    end
    if recorder and type(recorder.ObserveStacks) == "function" then
        recorder.ObserveStacks(spellID, observedCount, "cdm", isEcho and instanceID ~= nil, observedInstance, countSource)
    elseif ns._Aura and ns._Aura.observeStacks then
        ns._Aura.observeStacks(spellID, observedCount, observedInstance, countSource, false)
    end
end

function ns.AuraCDM.SampleStacks(baselineSpellID)
    for _, name in ipairs(CDM_BUFF_VIEWERS) do
        local viewer = _G[name]
        local pool = viewer and viewer.itemFramePool
        if pool and type(pool.EnumerateActive) == "function" then
            local ok, found, expires = pcall(function()
                for frame in pool:EnumerateActive() do
                    local sampled, matched, expirationTime = pcall(sampleFrameStacks, frame, nil, nil, baselineSpellID)
                    if sampled and matched then return true, expirationTime end
                end
            end)
            if ok and found then return true, expires end
        end
    end
end

local function frameAuraTiming(frame)
    local ok, instanceID, duration = pcall(function() return frame.auraInstanceID, frame.cooldownDuration end)
    if not ok then return nil end
    duration = publicNumber(duration)
    return publicNumber(instanceID), duration and duration > 0 and duration or nil
end

local function cdmFrameInfo(frame)
    local instanceID, duration = frameAuraTiming(frame)
    if instanceID and not duration then
        for _, name in ipairs(CDM_TIMING_VIEWERS) do
            local viewer = _G[name]
            local pool = viewer and viewer.itemFramePool
            if pool and type(pool.EnumerateActive) == "function" then
                pcall(function()
                    for other in pool:EnumerateActive() do
                        if other ~= frame then
                            local otherID, otherDuration = frameAuraTiming(other)
                            if otherID == instanceID and otherDuration then
                                duration = otherDuration
                                return
                            end
                        end
                    end
                end)
            end
            if duration then break end
        end
    end
    local remaining
    if instanceID and C_UnitAuras and type(C_UnitAuras.GetAuraDuration) == "function" then
        local ok, seconds = pcall(function()
            local value = C_UnitAuras.GetAuraDuration("player", instanceID)
            return value and value:GetRemainingDuration()
        end)
        if ok then remaining = publicNumber(seconds) end
    end
    return { instanceID = instanceID, duration = duration, remaining = remaining }
end

-- The icon of a buff lights up and goes dark even while the aura behind it is hidden in combat: hand that to the aura
-- rules (ns._Aura.cdmSignal decides whether it is needed). active = the icon's own alert, nil = read the icon. A removed
-- alert comes while the frame still shows the old aura (isActive true): the alert wins, with that old aura instance.
-- A frame going dark reports the spell and aura instance it last reported lit (Blizzard clears both before its hooks),
-- so its removal can never be taken for another viewer's newer instance.
local lastCDMSignal = setmetatable({}, { __mode = "k" })
local function signalCDMFrame(frame, active, source, refreshed)
    if active == nil then active = cdmFrameActive(frame) end
    local ids = cdmSpellIDs(frame)
    local previous = lastCDMSignal[frame]
    local auraSpellID
    if type(frame.GetAuraSpellID) == "function" then
        local ok, value = pcall(frame.GetAuraSpellID, frame)
        if ok then auraSpellID = publicID(value) end
    end
    if not active and previous then
        ids = previous.ids
        auraSpellID = auraSpellID or previous.auraSpellID
    end
    if ns.AuraLearning then
        local instanceID = frameAuraTiming(frame)
        if not active and previous and not instanceID then instanceID = previous.instanceID end
        pcall(ns.AuraLearning.ObserveCooldownManager, ids, active, source or "Cooldown Manager",
            auraSpellID, instanceID)
    end
    if ids and ns.SkillTracking and ns.SkillTracking.ObserveLearningCDM then
        pcall(ns.SkillTracking.ObserveLearningCDM, ids, active, source or "Cooldown Manager")
    end
    if active == nil then return end
    if ids and ns._Aura and ns._Aura.cdmSignal then
        local info = active and cdmFrameInfo(frame)
            or { instanceID = (frameAuraTiming(frame)) or previous and previous.instanceID }
        info.auraSpellID = auraSpellID
        lastCDMSignal[frame] = active and { ids = ids, instanceID = info.instanceID, auraSpellID = auraSpellID } or nil
        info.source = frame
        info.refresh = refreshed == true
        info.auraSignal = source == "aura-state" or source == "aura-baseline"
        info.baseline = source == "aura-baseline"
        pcall(ns._Aura.cdmSignal, ids, active, info)
    end
end

local CDM_STATE_HOOKS = {
    { "TriggerAuraAppliedAlert", true },
    { "TriggerAuraRemovedAlert", false },
    { "OnActiveStateChanged" },
}

local hookedCDMFrames = setmetatable({}, { __mode = "k" })
local hookedCDMPools = setmetatable({}, { __mode = "k" })
local hookedApplicationsText = setmetatable({}, { __mode = "k" })

local function hookApplicationsText(frame)
    if not (frame and type(frame.GetApplicationsFontString) == "function" and hooksecurefunc) then return end
    local ok, applications = pcall(frame.GetApplicationsFontString, frame)
    if not (ok and applications and not hookedApplicationsText[applications]) then return end
    hookedApplicationsText[applications] = true
    -- Blizzard's displayed stack counter can be fresher than the cached aura data on a CDM icon.
    pcall(hooksecurefunc, applications, "SetText", function(_, value)
        local echo = ns.SealEcho
        local probing = echo and echo.IsProbing and echo.IsProbing()
        if not (probing or (echo and echo.IsEnabled())
            or (ns.AuraLearning and ns.AuraLearning.IsEnabled and ns.AuraLearning.IsEnabled())) then return end
        local count = stackDisplayCount(value)
        local hidden = issecretvalue and issecretvalue(value)
        local status = hidden and "hidden" or (probing and (count ~= nil and tostring(count) or "unreadable"))
        if count ~= nil or probing or (hidden and echo and echo.CanEstimate and echo.CanEstimate()) then
            pcall(sampleFrameStacks, frame, count, status)
        end
    end)
end

local function hookCDMFrame(frame)
    if not frame or hookedCDMFrames[frame] then return end
    hookedCDMFrames[frame] = true
    local ids = cdmSpellIDs(frame)
    if ids and ns.SkillTracking and ns.SkillTracking.ObserveLearningCDM then
        pcall(ns.SkillTracking.ObserveLearningCDM, ids, cdmFrameActive(frame), "Cooldown Manager row")
    end
    -- Seed buffs already active when CDM loads or the UI reloads. Their later removal still needs an end.
    if cdmFrameActive(frame) == true then pcall(signalCDMFrame, frame, true, "aura-baseline") end
    hookApplicationsText(frame)
    if ns.AuraLearning then pcall(sampleFrameStacks, frame) end
    if type(frame.HookScript) == "function" then
        pcall(frame.HookScript, frame, "OnEnter", function(self)
            if not enabled() then return end
            local spellIDs = cdmSpellIDs(self)
            local spellID = spellIDs and spellIDs[1]
            if not spellID then return end
            if ns.ObserveSpell then ns.ObserveSpell(spellID, "Seen aura/spell") end
            addID(GameTooltip, "WoWraVox Spell-ID", spellID)
        end)
    end
    if not hooksecurefunc then return end
    if type(frame.RefreshApplications) == "function" then
        pcall(hooksecurefunc, frame, "RefreshApplications", function(self) pcall(sampleFrameStacks, self) end)
    end
    for _, hook in ipairs(CDM_STATE_HOOKS) do
        local method, active = hook[1], hook[2]
        local observedMethod = method
        if type(frame[method]) == "function" then
            pcall(hooksecurefunc, frame, method, function(self)
                pcall(sampleFrameStacks, self)
                pcall(signalCDMFrame, self, active, observedMethod)
            end)
        end
    end
end

local function hookActiveCDMFrames(pool)
    pcall(function()
        for frame in pool:EnumerateActive() do hookCDMFrame(frame) end
    end)
end

local function hookCDMViewer(name)
    local viewer = _G[name]
    local pool = viewer and viewer.itemFramePool
    if not (pool and type(pool.EnumerateActive) == "function") then return end
    hookActiveCDMFrames(pool)
    if hookedCDMPools[pool] or type(pool.Acquire) ~= "function" or not hooksecurefunc then return end
    hookedCDMPools[pool] = true
    hooksecurefunc(pool, "Acquire", function() hookActiveCDMFrames(pool) end)
end

-- Essential/Utility frames show an aura when their spell has one (the seals): they carry the aura instance and the
-- duration. Only frames that were lit by an aura signal; a plain cooldown frame never does.
local auraFrameLast = setmetatable({}, { __mode = "k" })
local hookedAuraFrames = setmetatable({}, { __mode = "k" })
local hookedAuraPools = setmetatable({}, { __mode = "k" })

local function auraFrameReading(frame)
    local ok, instanceID, setFromAura = pcall(function() return frame.auraInstanceID, frame.wasSetFromAura end)
    if not ok then return nil end
    instanceID = publicNumber(instanceID)
    local start
    if instanceID then
        local cooldown = frame.Cooldown or frame.cooldown
        if cooldown and type(cooldown.GetCooldownTimes) == "function" then
            local timeOK, value = pcall(cooldown.GetCooldownTimes, cooldown)
            if timeOK then start = publicNumber(value) end
        end
        return true, instanceID, start
    end
    if type(setFromAura) == "boolean" and not (issecretvalue and issecretvalue(setFromAura)) then return setFromAura end
    return nil
end

local function auraFrameChanged(frame)
    local active, instanceID, start = auraFrameReading(frame)
    if active == nil then return end
    local last = auraFrameLast[frame]
    -- Blizzard clears the aura instance (OnAuraInstanceInfoCleared) before RefreshData resets wasSetFromAura: lit
    -- without an instance after one was attached means the aura is gone (until wasSetFromAura is false again, however
    -- many hooks run meanwhile), not that another seal took over.
    local gone = active and not instanceID and last and (last.instanceID or last.gone) and true
    if gone then active = false end
    if not active and not (last and last.active) then
        if last and last.gone and not gone then auraFrameLast[frame] = nil end
        return
    end
    if last and last.active == active and last.instanceID == instanceID and last.start == start then return end
    local refreshed = last and last.active and active and last.instanceID == instanceID
        and last.start and start and last.start ~= start
    auraFrameLast[frame] = { active = active, instanceID = instanceID, start = start, gone = gone }
    pcall(signalCDMFrame, frame, active, "aura-state", refreshed)
end

-- OnAuraInstanceInfoCleared(auraSpellID, auraInstanceID) names the aura that just left the frame (its own fields are
-- already cleared): that aura ends; the frame state is read afterwards as for every other hook.
local function auraFrameCleared(frame, auraSpellID, auraInstanceID)
    if ns.SealEcho and ns.SealEcho.ObserveRemoved then
        pcall(ns.SealEcho.ObserveRemoved, publicNumber(auraInstanceID))
    end
    if publicNumber(auraSpellID) and ns._Aura and ns._Aura.cdmSignal then
        if ns.AuraLearning then
            pcall(ns.AuraLearning.ObserveCooldownManager, { auraSpellID }, false, "aura-instance-cleared",
                auraSpellID, auraInstanceID)
        end
        pcall(ns._Aura.cdmSignal, { auraSpellID }, false, { source = frame, instanceID = publicNumber(auraInstanceID) })
    end
    auraFrameChanged(frame)
end

local function hookAuraFrame(frame)
    if not frame or hookedAuraFrames[frame] or not hooksecurefunc then return end
    hookedAuraFrames[frame] = true
    local active, instanceID, start = auraFrameReading(frame)
    if active then
        auraFrameLast[frame] = { active = true, instanceID = instanceID, start = start }
        pcall(signalCDMFrame, frame, true, "aura-baseline")
    end
    -- Explicit hooks also cover inherited mixin methods; pairs(frame) with an arbitrary cap can miss removals.
    for _, key in ipairs({ "OnAuraInstanceInfoSet", "OnAuraInstanceInfoCleared", "RefreshData", "OnActiveStateChanged" }) do
        if type(frame[key]) == "function" then
            pcall(hooksecurefunc, frame, key, key == "OnAuraInstanceInfoCleared" and auraFrameCleared or auraFrameChanged)
        end
    end
end

local function hookAuraViewer(name)
    local viewer = _G[name]
    local pool = viewer and viewer.itemFramePool
    if not (pool and type(pool.EnumerateActive) == "function") then return end
    local function hookAll() pcall(function() for frame in pool:EnumerateActive() do hookAuraFrame(frame) end end) end
    hookAll()
    if hookedAuraPools[pool] or type(pool.Acquire) ~= "function" or not hooksecurefunc then return end
    hookedAuraPools[pool] = true
    hooksecurefunc(pool, "Acquire", hookAll)
end

local function hookCDMViewers()
    for _, name in ipairs(CDM_BUFF_VIEWERS) do hookCDMViewer(name) end
    for _, name in ipairs(CDM_TIMING_VIEWERS) do hookAuraViewer(name) end
end

function ns.AuraCDM.RefreshSignals()
    if InCombatLockdown and InCombatLockdown() then return 0 end
    local count = 0
    for _, name in ipairs({ "BuffIconCooldownViewer", "BuffBarCooldownViewer" }) do
        local viewer = _G[name]
        local pool = viewer and viewer.itemFramePool
        if pool and type(pool.EnumerateActive) == "function" then
            pcall(function()
                for frame in pool:EnumerateActive() do
                    if cdmFrameActive(frame) == true then
                        signalCDMFrame(frame, true, "manual-refresh")
                        count = count + 1
                    end
                end
            end)
        end
    end
    return count
end

-- /wvcdm: what the lit buff icons of the Cooldown Manager expose right now, readable or SECRET. Run it in and out of
-- combat to see whether times can be taken from the icons.
local function probeValue(value)
    if issecretvalue and issecretvalue(value) then return "SECRET" end
    return tostring(value)
end

function ns.AuraCDM.Probe()
    local lines = { "combat=" .. tostring(InCombatLockdown and InCombatLockdown()) }
    for _, name in ipairs({ "EssentialCooldownViewer", "UtilityCooldownViewer", "BuffIconCooldownViewer", "BuffBarCooldownViewer" }) do
        local viewer = _G[name]
        if not viewer then lines[#lines + 1] = name .. " missing" end
        -- every child of the viewer, shown or not: where do the lit buffs live?
        local childrenOK, childrenError = pcall(function()
            local children = { viewer:GetChildren() }
            local out = { name:sub(1, 8) .. " children=" .. #children .. " shown=" .. tostring(viewer:IsShown()) }
            for index, child in ipairs(children) do
                if index > 12 then break end
                local keys = {}
                for key, value in pairs(child) do
                    if type(key) == "string" and type(value) ~= "function" and type(value) ~= "table" and #keys < 14 then
                        keys[#keys + 1] = key .. "=" .. probeValue(value)
                    end
                end
                table.sort(keys)
                out[#out + 1] = "  #" .. index .. " shown=" .. tostring(child:IsShown()) .. " " .. table.concat(keys, " ")
            end
            for _, line in ipairs(out) do lines[#lines + 1] = line end
        end)
        if not childrenOK then lines[#lines + 1] = name:sub(1, 8) .. " children error: " .. tostring(childrenError) end
        local pool = viewer and viewer.itemFramePool
        if pool and type(pool.EnumerateActive) == "function" then
            pcall(function()
                for frame in pool:EnumerateActive() do
                    local ids = cdmSpellIDs(frame)
                    local parts = { name:sub(1, 8), "ids=" .. (ids and table.concat(ids, "/") or "?") }
                    local function add(label, fn)
                        local ok, value = pcall(fn)
                        parts[#parts + 1] = label .. "=" .. (ok and probeValue(value) or "error")
                    end
                    for _, method in ipairs({ "GetCooldownID", "GetSpellID", "GetAuraSpellID", "GetBaseSpellID" }) do
                        if type(frame[method]) == "function" then
                            add((method:gsub("^Get", "")), function() return frame[method](frame) end)
                        end
                    end
                    add("active", function() return frame.isActive end)
                    add("inst", function() return frame.auraInstanceID end)
                    local cd = frame.Cooldown or frame.cooldown
                    if cd and type(cd.GetCooldownTimes) == "function" then
                        add("cdStart", function() return (cd:GetCooldownTimes()) end)
                        add("cdDur", function() return select(2, cd:GetCooldownTimes()) end)
                    else
                        parts[#parts + 1] = "cooldown=" .. (cd and "noTimes" or "none")
                    end
                    add("durObj", function()
                        local obj = C_UnitAuras and C_UnitAuras.GetAuraDuration and C_UnitAuras.GetAuraDuration("player", frame.auraInstanceID)
                        return obj and "yes" or "nil"
                    end)
                    add("remain", function()
                        local obj = C_UnitAuras.GetAuraDuration("player", frame.auraInstanceID)
                        return obj:GetRemainingDuration()
                    end)
                    lines[#lines + 1] = table.concat(parts, " ")
                    -- field names of the icon (not functions), to find where this client keeps spell, aura and time
                    local keys = {}
                    for key, value in pairs(frame) do
                        if type(key) == "string" and type(value) ~= "function" and #keys < 40 then
                            keys[#keys + 1] = key .. ":" .. type(value):sub(1, 1)
                        end
                    end
                    table.sort(keys)
                    lines[#lines + 1] = "  fields " .. table.concat(keys, " ")
                end
            end)
        end
    end
    return lines
end

if SlashCmdList then
    SLASH_WOWRAVOXCDM1 = "/wvcdm"
    SlashCmdList.WOWRAVOXCDM = function()
        local lines = ns.AuraCDM.Probe()
        -- also kept in the saved variables (ns.Log stream "cdmprobe", written on /reload) so the full output can be read from the file
        if ns.Log then
            ns.Log.SetCap("cdmprobe", 200)
            ns.Log.Add("cdmprobe", "run " .. (date and date("%H:%M:%S") or "?"))
            for i = 1, math.min(#lines, 60) do ns.Log.Add("cdmprobe", lines[i]) end
        end
        print("|cff66ccffWVX CDM|r " .. #lines .. " lines saved; /reload writes them to the file")
    end
end

-- Blizzard_CooldownViewer can load after this file: without a viewer no CDM signal ever arrives. Hook again when it
-- loads; while a viewer is still missing, retry up to CDM_RETRY_MAX times and ask for the addon once (out of combat).
local CDM_VIEWER_ADDON, CDM_RETRY_MAX, CDM_RETRY_DELAY = "Blizzard_CooldownViewer", 10, 1.5
local CDM_ALL_VIEWERS = { "BuffIconCooldownViewer", "BuffBarCooldownViewer", "EssentialCooldownViewer", "UtilityCooldownViewer" }
local cdmRetries, cdmRetryPending, cdmLoadAsked = 0, false, false

local function cdmViewersMissing()
    for _, name in ipairs(CDM_ALL_VIEWERS) do
        local viewer = _G[name]
        if not (viewer and viewer.itemFramePool) then return true end
    end
    return false
end

local function askForCDMViewerAddon()
    if cdmLoadAsked or (InCombatLockdown and InCombatLockdown()) then return end
    local isLoaded = C_AddOns and C_AddOns.IsAddOnLoaded or IsAddOnLoaded
    local load = C_AddOns and C_AddOns.LoadAddOn
    if type(load) ~= "function" then return end
    if type(isLoaded) == "function" then
        local ok, loaded = pcall(isLoaded, CDM_VIEWER_ADDON)
        if ok and loaded then return end
    end
    cdmLoadAsked = true
    pcall(load, CDM_VIEWER_ADDON)
end

local function retryCDMViewers()
    cdmRetryPending = false
    hookCDMViewers()
    if not cdmViewersMissing() or cdmRetries >= CDM_RETRY_MAX then return end
    cdmRetries = cdmRetries + 1
    cdmRetryPending = true -- set before asking: the load fires ADDON_LOADED at once, which must not start a second chain
    askForCDMViewerAddon()
    if C_Timer and C_Timer.After then
        C_Timer.After(CDM_RETRY_DELAY, retryCDMViewers)
    else
        cdmRetryPending = false
    end
end

local function startCDMViewerRetry()
    cdmRetries = 0
    if cdmRetryPending then hookCDMViewers() return end
    retryCDMViewers()
end

hookCDMViewers()
local cdmLoader = CreateFrame("Frame")
cdmLoader:RegisterEvent("PLAYER_ENTERING_WORLD")
cdmLoader:RegisterEvent("ADDON_LOADED")
cdmLoader:SetScript("OnEvent", function(_, event, loadedName)
    if event == "ADDON_LOADED" then
        if loadedName == CDM_VIEWER_ADDON then startCDMViewerRetry() end
    elseif C_Timer and C_Timer.After then
        C_Timer.After(2, startCDMViewerRetry)
    end
end)
