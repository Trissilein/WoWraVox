local _, ns = ...

local _, class = UnitClass("player")
if class ~= "PALADIN" then return end

local echoes = {
    [1311701] = true, [1311703] = true, [1311704] = true,
    [1311705] = true, [1328198] = true, [1328206] = true,
}
local level
local presetID = "seal-echoes"
local defaultMessage = "Switch Seals!"
local talentID = 1310735 -- Unsealed Wrath
local Echo = {}
ns.SealEcho = Echo

function Echo.GetLevel()
    return level or UnitLevel("player")
end

function Echo.IsAvailable()
    local talents = ns.AuraPresets
    return Echo.GetLevel() >= 40 and talents and talents.IsTalentSelected(talentID) == true
end

function Echo.IsPreset(rule)
    return rule ~= nil and rule.presetID == presetID
end

function Echo.GetStartPosition(rule)
    if not Echo.IsPreset(rule) then return end
    local profiles = rule.screenProfiles
    local start = profiles and profiles.apply
    local stacks = profiles and profiles.stacksReached
    if not (start and stacks and start.enabled and start.anchor and stacks.anchor) then return end
    local position, current = ns.copyScreenAnchor(start.anchor), ns.copyScreenAnchor(stacks.anchor)
    if position.x ~= current.x or position.y ~= current.y
        or position.point ~= current.point or position.relativePoint ~= current.relativePoint then
        return position
    end
end

function Echo.UseStartPosition(rule)
    local position = Echo.GetStartPosition(rule)
    if not position then return false end
    rule.screenProfiles.stacksReached.anchor = position
    return true
end

local function copyScreenProfile(profile)
    local copy = {}
    for key, value in pairs(profile) do copy[key] = value end
    return ns.normalizeScreenProfile(copy)
end

function Echo.MigrateRule(rule)
    if not Echo.IsPreset(rule) then return false end
    if rule.stackThresholdEnabled == nil then rule.stackThresholdEnabled = true end
    if rule.stackThreshold == nil then rule.stackThreshold = 3 end
    if rule.stacksReachedMessage == "Switch seals!" then rule.stacksReachedMessage = defaultMessage end
    if rule.echoStacksMigration == 1 then
        local profiles = rule.screenProfiles
        if profiles and type(profiles.apply) == "table" and profiles.apply == profiles.stacksReached then
            profiles.stacksReached = copyScreenProfile(profiles.apply)
        end
        return true
    end
    for _, suffix in ipairs({ "Enabled", "Message", "SoundEnabled", "SoundMediaName", "SoundKitID", "SoundChannel",
        "ScreenEnabled", "ScreenText", "ScreenIconEnabled" }) do
        local oldKey, newKey = "apply" .. suffix, "stacksReached" .. suffix
        if rule[newKey] == nil then rule[newKey] = rule[oldKey] end
    end
    if rule.stacksReachedEnabled == nil then rule.stacksReachedEnabled = rule.applyEnabled ~= false end
    if rule.stacksReachedMessage == nil then
        local message = rule.applyMessage
        rule.stacksReachedMessage = type(message) == "string" and message ~= "Switch seals!" and message
            or defaultMessage
    end
    rule.screenProfiles = type(rule.screenProfiles) == "table" and rule.screenProfiles or {}
    if type(rule.screenProfiles.stacksReached) ~= "table" then
        rule.screenProfiles.stacksReached = type(rule.screenProfiles.apply) == "table" and copyScreenProfile(rule.screenProfiles.apply)
            or ns.newScreenProfile(rule.applyScreenEnabled, rule.applyScreenText)
    end
    rule.echoStacksMigration = 1
    return true
end

function Echo.GetRule()
    for _, rule in ipairs(WoWraVoxDB and WoWraVoxDB.auras or {}) do
        if Echo.IsPreset(rule) then return rule end
    end
end

function Echo.GetOrCreateRule()
    if not (Echo.IsAvailable() and WoWraVoxDB and WoWraVoxDB.auras) then return end
    local rule = Echo.GetRule()
    if rule then
        Echo.MigrateRule(rule)
        return rule
    end
    local german = GetLocale() == "deDE"
    rule = ns.newAuraRule()
    rule.name = german and "Alle Echos" or "All Echoes"
    rule.presetID = presetID
    rule.echoExperimental = true
    for spellID in pairs(echoes) do rule.spellIDs[#rule.spellIDs + 1] = spellID end
    table.sort(rule.spellIDs)
    rule.stackThresholdEnabled = true
    rule.stackThreshold = 3
    rule.stacksReachedEnabled = true
    rule.stacksReachedMessage = defaultMessage
    rule.screenProfiles.stacksReached = ns.newScreenProfile(false, defaultMessage)
    ns.registerNewRule(rule, "auras")
    table.insert(WoWraVoxDB.auras, rule)
    return rule
end

function Echo.IsEnabled()
    local rule = Echo.GetRule()
    return Echo.GetLevel() >= 40 and rule ~= nil and rule.enabled and rule.stackThresholdEnabled == true
        and ns.Profiles.RuleMatchesCurrentSpecialization(rule)
end

function Echo.Tracks(spellID)
    return echoes[spellID] == true
end

local lastTrace = {}
local fightTrace = {}
local fightActive = false

function Echo.IsProbing()
    return ns.AuraSoundFallback and ns.AuraSoundFallback.debugEnabled == true
end

function Echo.Trace(key, detail)
    if not Echo.IsProbing() or lastTrace[key] == detail then return end
    lastTrace[key] = detail
    local line = tostring(key) .. " " .. tostring(detail)
    if #line > 180 then line = line:sub(1, 180) end
    ns.AuraSoundFallback.Log("ECHO", line)
    if fightActive then
        fightTrace[#fightTrace + 1] = (date and date("%H:%M:%S") or "?") .. " " .. line
        if #fightTrace > 80 then table.remove(fightTrace, 1) end
    end
end

-- The newest frozen fight of ns.Log's "sealecho" stream (one entry per fight, lines joined by "\n").
function Echo.GetLastFightTrace()
    if not ns.Log then return nil end
    local list = ns.Log.List("sealecho")
    local newest = list[#list]
    if type(newest) ~= "table" or type(newest.s) ~= "string" then return nil end
    local lines = {}
    for line in (newest.s .. "\n"):gmatch("(.-)\n") do lines[#lines + 1] = line end
    return { time = date and date("%Y-%m-%d %H:%M:%S", newest.t) or "?", lines = lines }
end

local function freezeFightTrace()
    if not fightActive then return end
    fightActive = false
    if Echo.IsProbing() and #fightTrace > 0 and ns.Log then
        ns.Log.SetCap("sealecho", 20)
        ns.Log.Add("sealecho", table.concat(fightTrace, "\n"))
    end
    fightTrace = {}
end

function Echo.TraceAuraUpdate(update)
    if not Echo.IsProbing() then return end
    Echo.Trace("UNIT_AURA", InCombatLockdown() and "combat" or "rest")
    if type(update) ~= "table" or (issecretvalue and issecretvalue(update))
        or (issecrettable and issecrettable(update)) then return end
    for _, key in ipairs({ "addedAuras", "updatedAuraInstanceIDs", "removedAuraInstanceIDs" }) do
        local list = update[key]
        if type(list) == "table" and not (issecretvalue and issecretvalue(list))
            and not (issecrettable and issecrettable(list)) then
            Echo.Trace("UNIT_AURA " .. key, tostring(#list))
        end
    end
end

-- Map each seal rank to the Echo that its confirmed strikes can stack.
local sealRanks = {
    [1311701] = { 20163, 20418, 20419, 20420, 20421, 20422, 20423, 1311649, 1311656 },
    [1311703] = { 20375, 20915, 20918, 20919, 20920 },
    [1311704] = { 21084, 20154, 20287, 20288, 20289, 20290, 20291, 20292, 20293 },
    [1311705] = { 20164 },
    [1328198] = { 20165, 20347, 20348, 20349, 20350 },
    [1328206] = { 20166, 20356, 20357, 20358 },
}
local sealToEcho = {}
for echoID, ranks in pairs(sealRanks) do
    for _, id in ipairs(ranks) do sealToEcho[id] = echoID end
end
local crusaderSeal = { [21082] = true, [20162] = true, [20305] = true, [20306] = true, [20307] = true, [20308] = true }
local estimate = {}
local pending, earlyResult, awaitingSwing
local earlyWindow = 0.15
local fallbackHitWindow = 1.25
local echoDuration = 15
local maxEchoStacks = 3
local bubbles, nativeBubblesUnavailable

local function public(value)
    return not (issecretvalue and issecretvalue(value))
end

local function traceValue(value)
    return public(value) and tostring(value) or "hidden"
end

local function resetCount(count)
    estimate.count, estimate.expires, estimate.instanceID, estimate.alerted = count, nil, nil, nil
    estimate.gainedAt = nil
end

function Echo.CanEstimate()
    local rule = Echo.GetRule()
    return rule ~= nil and rule.echoExperimental == true and Echo.IsEnabled() and Echo.IsAvailable()
        and InCombatLockdown and InCombatLockdown() and IsInGroup and IsInGroup() == false
end

local function anchorBubbles(frame, position)
    frame:ClearAllPoints()
    if type(position) == "table" and type(position.x) == "number" and type(position.y) == "number" then
        frame:SetPoint("CENTER", UIParent, "CENTER", position.x, position.y)
    else
        frame:SetPoint("BOTTOM", PlayerFrame, "TOP", 0, 3)
    end
end

local function stopBubbleDrag(frame)
    if not frame.dragging then return end
    frame.dragging = nil
    frame:StopMovingOrSizing()
    local x, y = frame:GetCenter()
    local centerX, centerY = UIParent:GetCenter()
    if not (x and y and centerX and centerY) then return end
    local position = { x = x - centerX, y = y - centerY }
    frame.settings.echoBubblePosition = position
    anchorBubbles(frame, position)
end

local function applyBubbleLock(frame, locked)
    if locked then
        stopBubbleDrag(frame)
        if frame.resizeX then
            frame.resizeX = nil
            if frame.settings then frame.settings.echoBubbleSize = frame.bubbleSize end
        end
        frame:SetScript("OnUpdate", nil)
        frame:EnableMouse(false)
        frame.grip:EnableMouse(false)
        frame.grip:Hide()
        frame.outline:Hide()
    else
        frame:EnableMouse(true)
        frame.grip:EnableMouse(true)
        frame.outline:Show()
        frame.grip:Show()
        frame:SetScript("OnUpdate", frame.editOnUpdate)
    end
end

local function sizeBubbles(frame, size)
    size = math.max(12, math.min(48, size))
    if frame.bubbleSize == size then return end
    frame.bubbleSize = size
    local iconWidth = maxEchoStacks * size + (maxEchoStacks - 1) * 4
    frame:SetSize(iconWidth, size)
    for index, slot in ipairs(frame.slots) do
        slot:SetSize(size, size)
        slot:SetPoint("LEFT", frame, "LEFT", (index - 1) * (size + 4), 0)
    end
    for _, label in ipairs(frame.stackLabels) do
        label:SetFont("Fonts\\FRIZQT__.TTF", math.max(10, math.floor(size * 0.46 + 0.5)), "OUTLINE")
    end
end

local function createBubbleContainer(frame, spellIDs)
    local container = CreateFrame("AuraContainer", nil, frame, "CustomAuraContainerTemplate")
    container:SetAllPoints(frame)
    container:EnableMouse(false)
    container:SetEditModePreviewEnabled(false)
    container:SetUnit("player")
    for index, slot in ipairs(frame.slots) do
        local key = "Echo" .. index
        container:AddAuraSlot(key, "HELPFUL", {
            candidateFilters = { includeSpellIDs = spellIDs },
            initializeFrame = function(button)
                button:SetAllPoints(slot)
                button:EnableMouse(false)
                local bar = CreateFrame("StatusBar", nil, button)
                bar:SetAllPoints(slot)
                -- Keep the matched Echo's full artwork and original square border.
                bar:SetStatusBarTexture([[Interface\Buttons\WHITE8X8]])
                button:SetIcon(bar:GetStatusBarTexture())
                -- Bind the number to the same aura as the first icon. Never show swing estimates here.
                if index == 1 and button.SetApplicationCount then
                    local label = bar:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                    label:SetPoint("BOTTOMRIGHT", bar, "BOTTOMRIGHT", -1, 1)
                    label:SetTextColor(1, 1, 1)
                    if pcall(button.SetApplicationCount, button, label, {}) then
                        frame.stackLabels[#frame.stackLabels + 1] = label
                    end
                end
                button:SetApplicationBar(bar, { minApplications = index - 1, maxApplications = index })
            end,
        })
        container:SetAuraSlotEnabled(key, true)
    end
    container:SetEnabled(true)
    container:Hide()
    return container
end

local function createBubbles(frame)
    frame:SetClampedToScreen(true)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", function(self)
        self:StartMoving()
        self.dragging = true
    end)
    frame:SetScript("OnDragStop", stopBubbleDrag)
    frame.slots, frame.views, frame.stackLabels = {}, {}, {}
    for index = 1, maxEchoStacks do frame.slots[index] = CreateFrame("Frame", nil, frame) end

    local outline = CreateFrame("Frame", nil, frame, "BackdropTemplate")
    outline:SetPoint("TOPLEFT", frame, "TOPLEFT", -3, 3)
    outline:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 3, -3)
    outline:SetFrameLevel(frame:GetFrameLevel() + 10)
    outline:SetBackdrop({ edgeFile = [[Interface\Buttons\WHITE8X8]], edgeSize = 1 })
    outline:SetBackdropBorderColor(0.82, 0.68, 0.36, 0.9)
    outline:EnableMouse(false)
    frame.outline = outline
    local grip = CreateFrame("Button", nil, outline)
    grip:SetSize(12, 12)
    grip:SetPoint("BOTTOMRIGHT", outline, "BOTTOMRIGHT", 3, -3)
    grip:SetNormalTexture([[Interface\ChatFrame\UI-ChatIM-SizeGrabber-Up]])
    grip:SetHighlightTexture([[Interface\ChatFrame\UI-ChatIM-SizeGrabber-Highlight]])
    grip:SetPushedTexture([[Interface\ChatFrame\UI-ChatIM-SizeGrabber-Down]])
    frame.grip = grip
    grip:SetScript("OnMouseDown", function(_, button)
        if button == "LeftButton" then frame.resizeX, frame.resizeSize = GetCursorPosition(), frame.bubbleSize end
    end)
    local function finishResize()
        if not frame.resizeX then return end
        frame.resizeX = nil
        frame.settings.echoBubbleSize = frame.bubbleSize
    end
    grip:SetScript("OnMouseUp", finishResize)
    frame:SetScript("OnHide", function(self)
        stopBubbleDrag(self)
        finishResize()
        outline:Hide()
    end)
    frame.editOnUpdate = function(self)
        if self.resizeX then
            local delta = (GetCursorPosition() - self.resizeX) / self:GetEffectiveScale()
            local size = math.floor(self.resizeSize + 2 * delta / maxEchoStacks + 0.5)
            sizeBubbles(self, size)
        end
    end

    -- Static filters let a seal change swap views without modifying native filters in combat.
    for spellID in pairs(echoes) do
        frame.views[spellID] = createBubbleContainer(frame, { [spellID] = true })
    end
    frame.views[0] = createBubbleContainer(frame, echoes)

    sizeBubbles(frame, tonumber(frame.settings and frame.settings.echoBubbleSize) or 20)
end

function Echo.RefreshBubbles()
    local settings = WoWraVoxDB and WoWraVoxDB.settings
    if settings and settings.echoBubbleLocked == nil then settings.echoBubbleLocked = true end
    if not (Echo.IsEnabled() and Echo.IsAvailable()) then
        if bubbles then bubbles:Hide() end
        return
    end
    if not bubbles then
        if nativeBubblesUnavailable or InCombatLockdown() or not (PlayerFrame and UIParent) then return end
        local frame = CreateFrame("Frame", nil, UIParent)
        frame:Hide()
        local ok, err = pcall(createBubbles, frame)
        if not ok then
            nativeBubblesUnavailable = true
            Echo.Trace("native bubbles unavailable", tostring(err))
            return
        end
        bubbles = frame
    end
    if bubbles.settings ~= settings then
        bubbles:Hide()
        bubbles.settings = settings
        sizeBubbles(bubbles, tonumber(settings.echoBubbleSize) or 20)
        anchorBubbles(bubbles, settings.echoBubblePosition)
    end
    applyBubbleLock(bubbles, settings.echoBubbleLocked)
    local seal = estimate.seal
    local view = bubbles.views[seal or 0]
    if seal and not ns._Aura.stackRuleMatches(Echo.GetRule(), seal) then view = nil end
    if bubbles.view ~= view then
        if bubbles.view then bubbles.view:Hide() end
        bubbles.view = view
        if view then view:Show() end
    end
    bubbles:Show()
end

function Echo.IsBubbleLocked()
    local settings = WoWraVoxDB and WoWraVoxDB.settings
    return not (settings and settings.echoBubbleLocked == false)
end

function Echo.SetBubbleLocked(locked)
    local settings = WoWraVoxDB and WoWraVoxDB.settings
    if not settings then return Echo.IsBubbleLocked() end
    settings.echoBubbleLocked = locked ~= false
    if bubbles then applyBubbleLock(bubbles, settings.echoBubbleLocked) end
    return settings.echoBubbleLocked
end

function Echo.GetBubbleSize()
    local settings = WoWraVoxDB and WoWraVoxDB.settings
    return math.max(12, math.min(48, tonumber(settings and settings.echoBubbleSize) or 20))
end

function Echo.SetBubbleSize(size)
    size = math.max(12, math.min(48, tonumber(size) or 20))
    local settings = WoWraVoxDB and WoWraVoxDB.settings
    if settings then settings.echoBubbleSize = size end
    if bubbles then sizeBubbles(bubbles, size) end
    return size
end

function Echo.ResetBubblePosition()
    local settings = WoWraVoxDB and WoWraVoxDB.settings
    if settings then settings.echoBubblePosition = nil end
    if bubbles then anchorBubbles(bubbles, nil) end
end

local function expireCount(now)
    if estimate.expires and now >= estimate.expires then resetCount(0) end
end

local function updateCount(rule, count, source, baseline)
    local before = estimate.count
    estimate.count = count
    local threshold = ns._Aura.stackThreshold(rule)
    local sent = false
    if not baseline and not estimate.alerted and before and before < threshold and count >= threshold then
        estimate.alerted = true
        sent = ns._Aura.notifyStackThreshold(rule, estimate.seal)
        Echo.Trace("experimental output", ("%d %d->%d source=%s result=%s"):format(
            estimate.seal, before, count, source, sent and "sent" or "none"))
    end
    return sent
end

-- Returns whether the solo Echo state owns threshold evaluation for this observation.
function Echo.AcceptExact(rule, spellID, count, instanceID, source, baseline, now)
    if estimate.rule ~= rule then
        estimate.rule = rule
        pending, earlyResult, awaitingSwing = nil, nil, nil
        resetCount(nil)
    end
    if spellID ~= estimate.seal or not Echo.Tracks(spellID) then return false end

    local solo = Echo.CanEstimate()
    if source == "cdm-display-cache" then return solo or estimate.alerted == true end
    if instanceID and estimate.instanceID and instanceID ~= estimate.instanceID then resetCount(nil) end
    if count == 0 then
        resetCount(0)
        return solo
    end
    estimate.instanceID = instanceID or estimate.instanceID
    local before = estimate.count
    if count ~= before or (estimate.expires and now >= estimate.expires) then
        estimate.expires = now + echoDuration
    end
    if solo and (before == nil or count > before) then
        if pending and now - pending.at <= pending.window then
            pending.credited = true
        else
            estimate.gainedAt = now
        end
    end
    if solo then return true, updateCount(rule, count, source or "aura", baseline) end
    estimate.count = count
    return estimate.alerted == true
end

function Echo.ObserveRemoved(instanceID)
    if type(instanceID) ~= "number" or not public(instanceID) then return end
    if ns._Aura.clearStackInstance then ns._Aura.clearStackInstance(instanceID) end
    if estimate.instanceID == instanceID then resetCount(0) end
end

function Echo.Sample()
    local probing, enabled = Echo.IsProbing(), Echo.IsEnabled()
    if not (enabled or probing) then return end
    local activeSeal = estimate.seal
    local cdm = ns.AuraCDM
    local hasCDMBaseline, expires
    if enabled and activeSeal and ns._Aura.stackRuleMatches(estimate.rule, activeSeal)
        and cdm and cdm.SampleStacks then
        hasCDMBaseline, expires = cdm.SampleStacks(activeSeal)
        if hasCDMBaseline then
            if expires and expires > GetTime() then estimate.expires = expires end
            if probing then Echo.Trace("experimental CDM baseline", ("%d count=%s"):format(
                activeSeal, tostring(estimate.count))) end
        end
    end
    for spellID in pairs(echoes) do
        local count, instanceID, status = ns._Aura.readPlayerStacks(spellID)
        if probing then
            Echo.Trace("player " .. spellID, string.format("%s count=%s instance=%s",
                status, tostring(count), tostring(instanceID)))
        end
        if not hasCDMBaseline or spellID ~= activeSeal then
            ns._Aura.observeStacks(spellID, count, instanceID, "aura", true)
            if spellID == activeSeal and status == "absent" then resetCount(0) end
        end
    end
end

local function readActiveSeal()
    local read = C_UnitAuras and C_UnitAuras.GetPlayerAuraBySpellID
    if not read then return end
    local seal
    for sealID, echoID in pairs(sealToEcho) do
        local ok, aura = pcall(read, sealID)
        if ok and public(aura) and type(aura) == "table"
            and not (issecrettable and issecrettable(aura)) then
            if seal and seal ~= echoID then return end
            seal = echoID
        end
    end
    return seal
end

local function changeSeal(seal, count)
    estimate.rule, estimate.seal = Echo.GetRule(), seal
    resetCount(count)
    Echo.RefreshBubbles()
end

local function sampleRestingEchoes()
    if InCombatLockdown() then return end
    local rule = Echo.GetRule()
    local seal = rule and rule.echoExperimental and readActiveSeal() or nil
    if estimate.rule ~= rule or estimate.seal ~= seal then changeSeal(seal, nil) end
    Echo.Sample()
    Echo.RefreshBubbles()
end

local function targetGUID()
    if not UnitGUID then return nil end
    local ok, guid = pcall(UnitGUID, "target")
    if ok and public(guid) then return guid end
end

local function finishSwing(swing, action, now)
    pending = nil
    Echo.Trace("experimental hit", ("%s at %+.2fs"):format(action, now - swing.at))
    if action ~= "WOUND" or swing.credited then return end
    expireCount(now)
    if not estimate.seal or estimate.count == nil or estimate.rule ~= Echo.GetRule()
        or not ns._Aura.stackRuleMatches(estimate.rule, estimate.seal) then return end
    estimate.expires = now + echoDuration
    local before = estimate.count
    local count = before < maxEchoStacks and before + 1 or before
    Echo.Trace("experimental stacks", ("%d %d->%d"):format(estimate.seal, before, count))
    updateCount(estimate.rule, count, "experimental", false)
end

function Echo.HandleEvent(event, unitOrLevel, arg2, arg3, _, school)
    if event == "PLAYER_REGEN_DISABLED" then
        fightActive = true
        fightTrace = {}
        for key in pairs(lastTrace) do lastTrace[key] = nil end
        Echo.RefreshBubbles()
        if Echo.IsProbing() then
            Echo.Trace("experimental state", ("solo=%s seal=%s count=%s"):format(
                tostring(Echo.CanEstimate()), tostring(estimate.seal), tostring(estimate.count)))
        end
    end
    if event == "PLAYER_LEVEL_UP" then level = unitOrLevel end
    if event == "PLAYER_LEVEL_UP" or event == "PLAYER_TALENT_UPDATE" or event == "ACTIVE_TALENT_GROUP_CHANGED" then
        Echo.RefreshBubbles()
    end
    if event == "PLAYER_REGEN_DISABLED" or event == "PLAYER_REGEN_ENABLED" then
        Echo.Trace("combat", event == "PLAYER_REGEN_DISABLED" and "start" or "end")
    end
    if event == "PLAYER_ENTERING_WORLD" or event == "PLAYER_REGEN_ENABLED" then
        if event == "PLAYER_REGEN_ENABLED" then freezeFightTrace() end
        pending, earlyResult, awaitingSwing = nil, nil, nil
        if RunNextFrame then RunNextFrame(sampleRestingEchoes) else sampleRestingEchoes() end
        Echo.RefreshBubbles()
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" and public(unitOrLevel) and unitOrLevel == "player"
        and public(arg3) then
        local seal = sealToEcho[arg3]
        if Echo.IsProbing() then Echo.Trace("player cast", tostring(arg3)) end
        if (seal or crusaderSeal[arg3]) and seal ~= estimate.seal then
            -- A hit can resolve after the seal cast even when the swing began before it.
            earlyResult, awaitingSwing = nil, true
            changeSeal(seal, 0)
            Echo.Trace("experimental seal", ("%d -> %s"):format(arg3, tostring(seal)))
        end
    elseif event == "GROUP_ROSTER_UPDATE" then
        pending, earlyResult, awaitingSwing = nil, nil, nil
        if IsInGroup and IsInGroup() then estimate.count, estimate.gainedAt = nil, nil end
        Echo.RefreshBubbles()
    elseif event == "PLAYER_TARGET_CHANGED" then
        local guid = targetGUID()
        local keepSwing = pending and guid and pending.target == guid
        if Echo.IsProbing() then
            Echo.Trace("experimental target change", keepSwing and "kept swing" or "waiting for next swing")
        end
        if not keepSwing then
            pending, awaitingSwing = nil, true
            if not (guid and earlyResult and earlyResult.target == guid) then earlyResult = nil end
            estimate.gainedAt = nil
        end
    elseif event == "PLAYER_SWING" then
        local firstResult = earlyResult
        pending, earlyResult, awaitingSwing = nil, nil, nil
        local mainHand = Enum and Enum.PlayerSwingType and Enum.PlayerSwingType.MainHand
        local rule = Echo.GetRule()
        if not (rule and rule.echoExperimental and Echo.IsEnabled())
            or not public(arg2) or (arg2 ~= nil and arg2 ~= mainHand) then return end
        local now, guid = GetTime(), targetGUID()
        local window = fallbackHitWindow
        if public(unitOrLevel) and type(unitOrLevel) == "number" then
            window = math.max(window, unitOrLevel)
        end
        -- CDM can deliver this swing's exact count before PLAYER_SWING in the same frame.
        pending = { at = now, window = window, target = guid, credited = estimate.gainedAt == now }
        estimate.gainedAt = nil
        if Echo.IsProbing() then
            Echo.Trace("experimental swing", ("type=%s seal=%s count=%s window=%.2fs"):format(
                traceValue(arg2), tostring(estimate.seal), tostring(estimate.count), window))
        end
        if firstResult and now - firstResult.at <= earlyWindow and firstResult.target == guid
            and Echo.CanEstimate() then
            finishSwing(pending, firstResult.action, firstResult.at)
        end
    elseif event == "UNIT_COMBAT" and public(unitOrLevel) and unitOrLevel == "target" then
        local now = GetTime()
        if Echo.IsProbing() then
            Echo.Trace("experimental feedback", ("%s school=%s swing=%s"):format(
                traceValue(arg2), traceValue(school), pending and ("%+.2fs"):format(now - pending.at) or "none"))
        end
        if not ((pending or awaitingSwing) and Echo.CanEstimate() and public(arg2)) then return end
        local hit = arg2 == "WOUND" and public(school) and school == 1
        if not hit and arg2 ~= "MISS" and arg2 ~= "DODGE" and arg2 ~= "PARRY" then return end
        local guid = targetGUID()
        if pending then
            local swing = pending
            if swing.target and guid and swing.target ~= guid then
                awaitingSwing = true
            elseif now - swing.at <= swing.window then
                awaitingSwing = nil
                finishSwing(swing, arg2, now)
                return
            end
            pending = nil
        end
        -- Only buffer reversed delivery at the first swing after a target or seal change.
        if awaitingSwing and (not earlyResult or now - earlyResult.at > earlyWindow) then
            earlyResult = { at = now, target = guid, action = arg2 }
        end
    end
end

local swingEvents = CreateFrame("Frame")
local unavailableEvents = {}
for _, event in ipairs({ "PLAYER_SWING", "UNIT_COMBAT", "PLAYER_TARGET_CHANGED", "GROUP_ROSTER_UPDATE",
    "PLAYER_TALENT_UPDATE", "ACTIVE_TALENT_GROUP_CHANGED" }) do
    local ok, registered = pcall(swingEvents.RegisterEvent, swingEvents, event)
    if not ok or registered == false then unavailableEvents[#unavailableEvents + 1] = event end
end
swingEvents:SetScript("OnEvent", function(_, event, ...)
    if #unavailableEvents > 0 then Echo.Trace("experimental unavailable events", table.concat(unavailableEvents, ", ")) end
    Echo.HandleEvent(event, ...)
end)
