local _, ns = ...

local tracking = ns.SkillTracking or {}
ns.SkillTracking = tracking

tracking.states = tracking.states or {}
tracking.debugLog = tracking.debugLog or {}
tracking.debugDedupe = tracking.debugDedupe or {}
tracking.inactiveRules = tracking.inactiveRules or {}
tracking.durationFrames = tracking.durationFrames or {}
tracking.durationFramePool = tracking.durationFramePool or {}
tracking.debugEnabled = false
tracking.maxDebugLines = 180
tracking.maxLearningResults = 40
tracking.triggerTypes = {
    { value = "cooldown", label = "Cooldown", help = "The timeline follows this spell's cooldown without the global cooldown. If WoW hides the cooldown, a confirmed cast can start an estimate when a duration is configured or known.", kind = "cooldown" },
    { value = "chargeGained", label = "Gains a Charge", help = "Announce when this spell recovers a charge. WoW may hide charge data during combat, so this trigger can miss the event.", kind = "charge" },
    { value = "chargeSpent", label = "Spends a Charge", help = "Announce when this spell consumes a charge. WoW may hide charge data during combat, so this trigger can miss the event.", kind = "charge" },
    { value = "castSucceeded", label = "Cast succeeds", help = "Announce after you successfully cast this spell.", kind = "cast" },
}

local triggerTypeByValue = {}
for _, trigger in ipairs(tracking.triggerTypes) do triggerTypeByValue[trigger.value] = trigger end
-- Older single-ended cooldown triggers stay readable (saved rules, learning results); WoWraVox migrates them to "cooldown".
triggerTypeByValue.offCooldown = { value = "offCooldown", label = "Comes off Cooldown", help = tracking.triggerTypes[1].help, kind = "cooldown" }
triggerTypeByValue.onCooldown = { value = "onCooldown", label = "Goes on Cooldown", help = tracking.triggerTypes[1].help, kind = "cooldown" }

-- "cooldown" announces both ends; the older values only one each.
local function readyTrigger(rule) return rule.triggerType == "offCooldown" or rule.triggerType == "cooldown" end
local function startTrigger(rule) return rule.triggerType == "onCooldown" or rule.triggerType == "cooldown" end

local function safeNumber(value)
    return not (issecretvalue and issecretvalue(value)) and type(value) == "number"
        and value == value and value ~= math.huge and value ~= -math.huge
end

local function publicInteger(value)
    return safeNumber(value) and value > 0 and value == math.floor(value)
end

local function rawIndex(object, key) return object[key] end

local function safeField(object, key)
    if type(object) ~= "table" or (issecrettable and issecrettable(object)) then return nil, false end
    local ok, value = pcall(rawIndex, object, key)
    if not ok or (issecretvalue and issecretvalue(value)) then return nil, false end
    return value, true
end

function tracking.NormalizeRule(rule)
    if type(rule) ~= "table" or not triggerTypeByValue[rule.triggerType] then
        if type(rule) == "table" then rule.triggerType = "cooldown" end
    end
end

function tracking.GetTriggerLabel(value)
    local choice = triggerTypeByValue[value]
    return choice and choice.label or "Comes off Cooldown"
end

function tracking.GetTriggerDescription(value)
    local choice = triggerTypeByValue[value]
    return choice and choice.help or tracking.triggerTypes[1].help
end

function tracking.ResetRule(rule)
    local state = tracking.states[rule]
    if state then state.durationGeneration = (state.durationGeneration or 0) + 1 end
    local frame = tracking.durationFrames[rule]
    if frame then
        tracking.durationFrames[rule] = nil
        frame.watchState = nil
        frame.watchGeneration = nil
        frame.rule = nil
        frame:SetScript("OnCooldownDone", nil)
        pcall(frame.SetCooldown, frame, 0, 0)
        frame:Hide()
        table.insert(tracking.durationFramePool, frame)
    end
    tracking.states[rule] = nil
    tracking.inactiveRules[rule] = nil
    if tracking.cycle then tracking.cycle(rule, nil) end
end

function tracking.ResetAll()
    while true do
        local rule = next(tracking.durationFrames)
        if not rule then break end
        tracking.ResetRule(rule)
    end
    wipe(tracking.states)
    wipe(tracking.inactiveRules)
end

-- notify receives (rule, cause, sourceEvent); per-rule notification settings stay on rule.
function tracking.Configure(isRuleActive, notify, locale, addAuraRule, applyTrigger)
    tracking.isRuleActive = isRuleActive
    tracking.notify = notify
    tracking.locale = locale
    tracking.addAuraRule = addAuraRule
    tracking.applyTrigger = applyTrigger
end

local function text(key)
    return tracking.locale and tracking.locale(key) or key
end

local function addDebug(rule, event, reason, cooldown, charges)
    if not tracking.debugEnabled or not rule then return end
    local id = rule.id or "?"
    local reasonText = tostring(reason)
    if reasonText:find("unavailable", 1, true) then
        local key = table.concat({ tostring(id), tostring(event), reasonText }, ":")
        local now = GetTime()
        local previous = tracking.debugDedupe[key]
        if previous and now - previous < 2 then return end
        tracking.debugDedupe[key] = now
    end
    local timeText = date("%H:%M:%S")
    local function shown(value)
        if value == nil then return "?" end
        return tostring(value)
    end
    local cd = cooldown and string.format("cd=%s/%s enabled=%s gcd=%s",
        shown(cooldown.startTime), shown(cooldown.duration), shown(cooldown.isEnabled), shown(cooldown.isOnGCD)) or "cd=?"
    local charge = charges and string.format("charges=%s/%s", shown(charges.current), shown(charges.maximum)) or "charges=?"
    local line = string.format("%s rule=%s spell=%s trigger=%s event=%s reason=%s %s %s",
        timeText, tostring(id), tostring(rule.spellID), tostring(rule.triggerType or "offCooldown"), tostring(event), tostring(reason), cd, charge)
    table.insert(tracking.debugLog, line)
    if #tracking.debugLog > tracking.maxDebugLines then table.remove(tracking.debugLog, 1) end
    if ns.AuraSoundFallback then ns.AuraSoundFallback.Log("SPELL", line) end
end

local function readCooldown(spellID)
    if not (C_Spell and C_Spell.GetSpellCooldown) then return nil, false end
    local ok, info = pcall(C_Spell.GetSpellCooldown, spellID)
    if not ok or type(info) ~= "table" or (issecrettable and issecrettable(info)) then return nil, false end
    local startTime, startOK = safeField(info, "startTime")
    local duration, durationOK = safeField(info, "duration")
    local isEnabled, enabledOK = safeField(info, "isEnabled")
    local isOnGCD, gcdOK = safeField(info, "isOnGCD")
    local modRate, rateOK = safeField(info, "modRate")
    if enabledOK and isEnabled == false then
        return { startTime = 0, duration = 0, isEnabled = false }, true
    end
    if not (startOK and durationOK and enabledOK and safeNumber(startTime) and safeNumber(duration)
        and type(isEnabled) == "boolean") then return nil, false end
    if not gcdOK then isOnGCD = nil end
    return { startTime = startTime, duration = duration, isEnabled = isEnabled, isOnGCD = isOnGCD,
        variableRate = not rateOK or (modRate ~= nil and modRate ~= 1) }, true
end

local function readCharges(spellID)
    if not (C_Spell and C_Spell.GetSpellCharges) then return nil, false end
    local ok, info = pcall(C_Spell.GetSpellCharges, spellID)
    if not ok then return nil, false end
    if info == nil then return { available = false }, true, false end
    if type(info) ~= "table" or (issecrettable and issecrettable(info)) then return nil, false end
    local current, currentOK = safeField(info, "currentCharges")
    local maximum, maximumOK = safeField(info, "maxCharges")
    local usesCharges = maximumOK and safeNumber(maximum) and maximum > 0
    if not (currentOK and maximumOK and safeNumber(current) and safeNumber(maximum)) then
        if usesCharges then return nil, false, true end
        return nil, false
    end
    if maximum <= 0 then return { available = false }, true, false end
    if current < 0 or current > maximum then return nil, false, true end
    local cooldownStartTime, startOK = safeField(info, "cooldownStartTime")
    local cooldownDuration, durationOK = safeField(info, "cooldownDuration")
    return {
        available = true,
        current = current,
        maximum = maximum,
        cooldownStartTime = startOK and safeNumber(cooldownStartTime) and cooldownStartTime or nil,
        cooldownDuration = durationOK and safeNumber(cooldownDuration) and cooldownDuration or nil,
    }, true, true
end

function tracking.HasCharges(spellID)
    local charges, ok = readCharges(spellID)
    return ok and charges and charges.available == true or false
end

local function matchesGlobalCooldown(cooldown, event)
    if cooldown.duration <= 0 then return false end
    if event == "SPELL_UPDATE_COOLDOWN" and cooldown.isOnGCD ~= nil then return cooldown.isOnGCD end
    -- Outside the cooldown event the flag can be stale. Treat a positive hint as ambiguous
    -- and skip this reading until a fresh event can confirm that it is the spell's cooldown.
    if cooldown.isOnGCD == true then return true end
    local gcdInfo, ok = readCooldown(61304)
    if not ok or gcdInfo.duration <= 0 or gcdInfo.startTime <= 0 then return false end
    return math.abs(cooldown.startTime - gcdInfo.startTime) <= 0.05
        and math.abs(cooldown.duration - gcdInfo.duration) <= 0.05
end

local function fire(rule, event, cause, cooldown, charges)
    addDebug(rule, event, "announce:" .. cause, cooldown, charges)
    if tracking.notify then tracking.notify(rule, cause, event) end
end

-- Timeline nodes between "used" and "ready": the cooldown cycle of an offCooldown rule (start + duration), or nil
-- when it ended / was reset. Set by WoWraVox.lua (tracking.cycle).
local function cycle(rule, startTime, duration, estimated)
    if tracking.cycle and rule and readyTrigger(rule) then tracking.cycle(rule, startTime, duration, estimated) end
end

function tracking.GetCastCooldown(rule, spellID)
    return ns.SpellTiming.Cooldown(rule, spellID, ns.SpellTiming.UsesCharges(spellID))
end

local function invalidateReadyTimer(state)
    state.timerEnd = nil
    state.timerGeneration = (state.timerGeneration or 0) + 1
end

local function scheduleReady(rule, state)
    if not state.cooldownEnd then
        invalidateReadyTimer(state)
        return
    end
    if state.timerEnd == state.cooldownEnd then return end
    state.timerEnd = state.cooldownEnd
    state.timerGeneration = (state.timerGeneration or 0) + 1
    local expectedEnd = state.cooldownEnd
    local expectedGeneration = state.timerGeneration
    local grace = state.canEstimateReady and 0 or 0.08
    C_Timer.After(math.max(0.1, expectedEnd - GetTime() + grace), function()
        if tracking.states[rule] == state and state.cooldownEnd == expectedEnd
            and state.timerEnd == expectedEnd and state.timerGeneration == expectedGeneration then
            state.timerEnd = nil
            state.timerGeneration = state.timerGeneration + 1
            tracking.CheckRule(rule, "TIMER", state, expectedEnd)
        else
            addDebug(rule, "TIMER", "stale-timer-ignored", nil, nil)
        end
    end)
end

local function isActiveCooldown(cooldown, now)
    return cooldown.isEnabled ~= false and cooldown.startTime > 0 and cooldown.duration > 0
        and cooldown.startTime + cooldown.duration > now + 0.12
end

local function estimatedCooldownPending(state, now)
    return state.castEstimate and state.cooldownEnd and now < state.cooldownEnd
end

local function matchesOwnCooldown(state, cooldown)
    -- Shared and global cooldowns also appear in spell snapshots. Only a matching cast can start a run.
    local start = cooldown.startTime
    return (state.ownedCooldownStart and math.abs(start - state.ownedCooldownStart) <= 0.05)
        or (state.castAt and math.abs(start - state.castAt) <= 0.5)
        or state.cooldownHeldByCast
end

local function isActiveRule(rule)
    return rule and rule.enabled ~= false and publicInteger(rule.spellID)
        and tracking.isRuleActive and tracking.isRuleActive(rule)
end

local refreshDurationWatch
local processChargeSnapshot
local shouldScheduleReady

local function clearDurationWatch(rule, state)
    local frame = tracking.durationFrames[rule]
    if state then state.durationGeneration = (state.durationGeneration or 0) + 1 end
    if frame and (not state or frame.watchState == state) then
        frame.watchState = nil
        frame.watchGeneration = nil
        pcall(frame.SetCooldown, frame, 0, 0)
    end
end

local function finishCooldown(rule, event, state, cooldown, charges, superseded)
    local owned = state.ownedCooldownStart ~= nil
    state.ownedCooldownStart, state.castAt, state.cooldownHeldByCast = nil, nil, nil
    state.cooldownActive, state.cooldownEnd = false, nil
    state.castEstimate, state.canEstimateReady, state.fallbackPrediction = nil, nil, nil
    invalidateReadyTimer(state)
    cycle(rule, nil)
    if owned and not state.chargeTracking then clearDurationWatch(rule, state) end
    if owned and not superseded and not state.chargeTracking and readyTrigger(rule) and not state.notified then
        state.notified = true
        fire(rule, event, "offCooldown", cooldown, charges)
    else
        addDebug(rule, event, "cooldown-ended", cooldown, charges)
    end
end

function tracking.OnDurationCooldownDone(self)
    local rule = self.rule
    if not rule then return end
    local state = self.watchState
    if not state or tracking.states[rule] ~= state or state.durationGeneration ~= self.watchGeneration then
        addDebug(rule, "OnCooldownDone", "stale-duration-callback-ignored")
        return
    end
    self.watchState = nil
    self.watchGeneration = nil
    local observedSpellID = state.castSpellID or rule.spellID
    local cooldown, cooldownOK = readCooldown(observedSpellID)
    local charges, chargesOK, usesCharges = readCharges(observedSpellID)
    usesCharges = ns.SpellTiming.UsesCharges(observedSpellID, usesCharges)
    if isActiveRule(rule) and rule.triggerType == "chargeGained" then
        if chargesOK and charges and charges.available then
            -- Readable: fires only on a real increase, so a parallel SPELL_UPDATE_CHARGES cannot double it.
            processChargeSnapshot(rule, "OnCooldownDone", state, charges, cooldown, cooldownOK)
        else
            -- Hidden count: the finished recharge itself is the evidence. Forget the stale count so the
            -- next readable snapshot re-baselines silently instead of announcing the same gain again.
            state.charges = nil
            fire(rule, "OnCooldownDone", "chargeGained", cooldown, nil)
        end
        refreshDurationWatch(rule, state, "OnCooldownDone", cooldown, cooldownOK, charges, chargesOK)
        return
    end
    if not isActiveRule(rule) or not readyTrigger(rule) then
        addDebug(rule, "OnCooldownDone", "duration-callback-rule-inactive", cooldown, charges)
        return
    end
    if not (state.ownedCooldownStart or state.ownedChargeRecovery) then return end
    local now = GetTime()
    local active = cooldownOK and isActiveCooldown(cooldown, now)
    if (estimatedCooldownPending(state, now) and not active)
        or (state.ownedCooldownStart and not cooldownOK and state.cooldownEnd and now < state.cooldownEnd - 0.25) then
        addDebug(rule, "OnCooldownDone", "cast-watch-finished-before-expected-end")
        return
    end
    if cooldownOK and cooldown.isEnabled == false then
        addDebug(rule, "OnCooldownDone", "cooldown-held", cooldown, charges)
        return
    end
    local chargeRule = state.chargeTracking == true or usesCharges == true
    if chargesOK and charges and charges.available then
        processChargeSnapshot(rule, "OnCooldownDone", state, charges, cooldown, cooldownOK)
    end
    if cooldownOK and matchesGlobalCooldown(cooldown, "OnCooldownDone") then
        addDebug(rule, "OnCooldownDone", "global-cooldown-ignored", cooldown, charges)
        return
    end
    if active then
        if not chargeRule and not matchesOwnCooldown(state, cooldown) then
            finishCooldown(rule, "OnCooldownDone", state, cooldown, charges, true)
            return
        end
        state.castEstimate = nil
        state.cooldownActive = true
        state.cooldownEnd = cooldown.startTime + cooldown.duration
        if shouldScheduleReady(rule, state) then scheduleReady(rule, state) end
        refreshDurationWatch(rule, state, "OnCooldownDone", cooldown, cooldownOK, charges, chargesOK)
        addDebug(rule, "OnCooldownDone", "duration-callback-cooldown-still-active", cooldown, charges)
        return
    end
    if chargeRule then
        state.cooldownActive = false
        state.cooldownEnd = nil
        invalidateReadyTimer(state)
        if not chargesOK or not (charges and charges.available) then
            addDebug(rule, "OnCooldownDone", "duration-callback-charges-unavailable", cooldown, charges)
        elseif charges.current == 0 then
            addDebug(rule, "OnCooldownDone", "duration-callback-charge-still-empty", cooldown, charges)
        elseif not state.notified then
            addDebug(rule, "OnCooldownDone", "duration-callback-ready-unconfirmed", cooldown, charges)
        end
        return
    end
    finishCooldown(rule, "OnCooldownDone", state, cooldown, chargesOK and charges or nil)
end

local function getDurationFrame(rule)
    local frame = tracking.durationFrames[rule]
    if frame or not (CreateFrame and UIParent) then return frame end
    frame = table.remove(tracking.durationFramePool)
    if not frame then
        local ok, created = pcall(CreateFrame, "Cooldown", nil, UIParent)
        if not ok or not created then return nil end
        frame = created
        frame:SetSize(1, 1)
        frame:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
        frame:SetAlpha(0)
    end
    frame.rule = rule
    frame:SetScript("OnCooldownDone", tracking.OnDurationCooldownDone)
    frame:Show()
    tracking.durationFrames[rule] = frame
    return frame
end

local function shouldWatchCooldown(rule, state, event, cooldown, cooldownOK, charges, chargesOK)
    if rule.triggerType == "chargeGained" then
        -- A recharge is pending unless a readable snapshot shows full charges.
        local readable = chargesOK and charges and charges.available
        return (state.chargeTracking == true or readable == true)
            and not (readable and charges.current >= charges.maximum)
    end
    if not readyTrigger(rule) then return false end
    if not (state.ownedCooldownStart or state.ownedChargeRecovery) then return false end
    if cooldownOK and cooldown.isEnabled == false then return false end
    if cooldownOK and isActiveCooldown(cooldown, GetTime())
        and not matchesGlobalCooldown(cooldown, event) then
        return true
    end
    -- Charge recovery itself proves a pending first usable transition. It can
    -- remain readable while the spell cooldown snapshot is secret or global.
    return estimatedCooldownPending(state, GetTime())
        or chargesOK and charges and charges.available and charges.current == 0
end

refreshDurationWatch = function(rule, state, event, cooldown, cooldownOK, charges, chargesOK)
    if not readyTrigger(rule) and rule.triggerType ~= "chargeGained" then
        clearDurationWatch(rule, state)
        return
    end
    local currentFrame = tracking.durationFrames[rule]
    local wasArmed = currentFrame and currentFrame.watchState == state
    if not shouldWatchCooldown(rule, state, event, cooldown, cooldownOK, charges, chargesOK) then
        -- Keep a proven watcher through a secret snapshot. Later events or its
        -- callback can retry; an unknown read must not silently disarm it.
        if wasArmed and ((not cooldownOK and (not chargesOK or not (charges and charges.available)))
            or (state.chargeTracking and not chargesOK)
            or (cooldownOK and state.cooldownActive and matchesGlobalCooldown(cooldown, event))) then
            return
        end
        clearDurationWatch(rule, state)
        return
    end
    -- 12.0.0+, AllowedWhenTainted. Charge spells recover through GetSpellChargeDuration.
    local chargeRecovery = rule.triggerType == "chargeGained"
    local durationAPI = C_Spell and (chargeRecovery and C_Spell.GetSpellChargeDuration or C_Spell.GetSpellCooldownDuration)
    if not durationAPI then
        clearDurationWatch(rule, state)
        addDebug(rule, event, "duration-api-unavailable")
        return
    end
    local ok, duration = pcall(durationAPI, state.castSpellID or rule.spellID, not chargeRecovery)
    if not ok then
        clearDurationWatch(rule, state)
        addDebug(rule, event, "duration-query-unavailable")
        return
    end
    local frame = duration and (currentFrame or getDurationFrame(rule))
    if not duration or not frame then
        local wasArmed = frame and frame.watchState == state
        clearDurationWatch(rule, state)
        if wasArmed then addDebug(rule, event, "duration-cleared") end
        if duration and not frame then addDebug(rule, event, "duration-frame-unavailable") end
        return
    end
    wasArmed = frame.watchState == state
    state.durationGeneration = (state.durationGeneration or 0) + 1
    frame.watchState = state
    frame.watchGeneration = state.durationGeneration
    local setOK = pcall(frame.SetCooldownFromDurationObject, frame, duration, true)
    if not setOK then
        clearDurationWatch(rule, state)
        addDebug(rule, event, "duration-set-unavailable")
    elseif not wasArmed then
        addDebug(rule, event, "duration-armed")
    end
end

local function canAnnounceChargeReady(cooldown, cooldownOK)
    return not cooldownOK or cooldown.isEnabled ~= false
end

processChargeSnapshot = function(rule, event, state, charges, cooldown, cooldownOK)
    if not (charges and charges.available) then return end
    state.chargeTracking = true
    state.notified = state.notified == true
    local previous = state.charges
    local changed = state.initialized and previous ~= nil and previous ~= charges.current
    local current = charges.current

    if current == 0 then
        if readyTrigger(rule) and state.castAt and GetTime() - state.castAt <= 0.5 then
            state.ownedChargeRecovery = true
        end
        state.notified = false
        state.chargeReadyPending = false
    elseif readyTrigger(rule) and state.ownedChargeRecovery
        and (state.chargeReadyPending or (changed and previous == 0)) then
        clearDurationWatch(rule, state)
        invalidateReadyTimer(state)
        if canAnnounceChargeReady(cooldown, cooldownOK) then
            if not state.notified then
                state.notified = true
                state.chargeReadyPending = false
                state.ownedChargeRecovery, state.castAt = nil, nil
                fire(rule, event, "offCooldown", cooldown, charges)
            else
                state.chargeReadyPending = false
                addDebug(rule, event, "duplicate-charge-ready-ignored", cooldown, charges)
            end
        else
            state.chargeReadyPending = true
            addDebug(rule, event, "charge-ready-held", cooldown, charges)
        end
    end

    if changed and (event == "SPELL_UPDATE_CHARGES" or event == "OnCooldownDone") then
        local change = current > previous and "chargeGained" or "chargeSpent"
        if rule.triggerType == change then
            fire(rule, event, change, cooldown, charges)
        else
            addDebug(rule, event, change .. ":ignored", cooldown, charges)
        end
    end

    state.charges = current
    state.maxCharges = charges.maximum
    state.chargeRecoveryPending = current == 0
end

shouldScheduleReady = function(rule, state)
    return readyTrigger(rule)
        and (state.chargeTracking and state.charges == 0 and state.ownedChargeRecovery
            or not state.chargeTracking and state.ownedCooldownStart)
end

local function processCooldownSnapshot(rule, event, state, cooldown, cooldownOK, charges, now)
    if not cooldownOK or not (readyTrigger(rule) or startTrigger(rule)) then return end
    local globalCooldown = matchesGlobalCooldown(cooldown, event)
    if globalCooldown then
        if state.cooldownActive == nil then state.cooldownActive = false end
        addDebug(rule, event, "global-cooldown-ignored", cooldown, charges)
        return
    end
    if cooldown.isEnabled == false then
        if state.castAt and now - state.castAt <= 0.5 then state.cooldownHeldByCast = true end
        if state.cooldownActive == nil then state.cooldownActive = false end
        addDebug(rule, event, "cooldown-held", cooldown, charges)
        return
    end

    local active = isActiveCooldown(cooldown, now)
    if active then
        if not matchesOwnCooldown(state, cooldown) then
            if state.ownedCooldownStart then finishCooldown(rule, event, state, cooldown, charges, true) end
            return
        end
        local prediction = state.fallbackPrediction
        if prediction then
            if prediction.revision == ns.SpellTiming.revision
                and prediction.learningRevision == ns.SpellTiming.learningRevision
                and math.abs(cooldown.startTime - prediction.castAt) <= 0.5 then
                ns.SpellTiming.CompareFallbackPrediction(prediction.spellID, "cooldown", prediction.duration,
                    cooldown.duration)
            end
            state.fallbackPrediction = nil
        end
        state.ownedCooldownStart, state.cooldownHeldByCast = cooldown.startTime, nil
    elseif state.cooldownHeldByCast then
        state.cooldownHeldByCast, state.castAt = nil, nil
    end
    local spellID = state.castSpellID or rule.spellID
    if active and ns.SpellTiming.UsesCharges(spellID) == false then
        local variable = ns.SpellTiming.ObserveCooldown(spellID, cooldown.startTime, cooldown.duration, cooldown.variableRate)
        if cooldown.variableRate or variable then
            state.canEstimateReady, state.fallbackPrediction = nil, nil
        end
    end
    if not active and estimatedCooldownPending(state, now) then
        addDebug(rule, event, "inactive-before-estimated-end", cooldown, charges)
        return
    end
    state.castEstimate = nil
    local baseline = (event == "BASELINE" and not state.cooldownActive) or not state.initialized or state.cooldownActive == nil
    if baseline then
        state.cooldownActive = active
        state.cooldownEnd = active and cooldown.startTime + cooldown.duration or nil
        if not active then state.canEstimateReady = nil end
        if not state.chargeTracking then state.notified = false end
        if active and shouldScheduleReady(rule, state) then scheduleReady(rule, state) end
        if active and not state.chargeTracking then cycle(rule, cooldown.startTime, cooldown.duration) end
        addDebug(rule, event, state.initialized and "baseline-after-unavailable-data" or "baseline", cooldown, charges)
        return
    end

    if active then
        local newEnd = cooldown.startTime + cooldown.duration
        if not state.cooldownActive then
            state.cooldownActive = true
            if not state.chargeTracking then state.notified = false end
            if event ~= "TIMER" and startTrigger(rule) then
                fire(rule, event, "onCooldown", cooldown, charges)
            end
        elseif not state.cooldownEnd or math.abs(state.cooldownEnd - newEnd) > 0.25 then
            if not state.chargeTracking then state.notified = false end
            addDebug(rule, event, "cooldown-end-changed", cooldown, charges)
        end
        state.cooldownEnd = newEnd
        if not state.chargeTracking then cycle(rule, cooldown.startTime, cooldown.duration) end
        if shouldScheduleReady(rule, state) then
            scheduleReady(rule, state)
        else
            invalidateReadyTimer(state)
        end
    elseif state.cooldownActive then
        finishCooldown(rule, event, state, cooldown, charges)
    end
end

function tracking.CheckRule(rule, event, expectedState, expectedEnd)
    if not isActiveRule(rule) then
        if not tracking.inactiveRules[rule] then
            local reason = rule and rule.enabled == false and "rule-disabled" or "rule-outside-specialization-or-invalid"
            addDebug(rule, event or "BASELINE", reason, nil, nil)
            tracking.inactiveRules[rule] = true
        end
        tracking.ResetRule(rule)
        tracking.inactiveRules[rule] = true
        return
    end
    tracking.inactiveRules[rule] = nil
    local state = tracking.states[rule]
    if expectedState and (state ~= expectedState or state.cooldownEnd ~= expectedEnd) then
        addDebug(rule, event, "stale-timer-ignored", nil, nil)
        return
    end
    if not state then
        state = { initialized = false }
        tracking.states[rule] = state
    end

    local eventName = event or "BASELINE"
    local observedSpellID = state.castSpellID or rule.spellID
    local charges, chargesOK, usesCharges = readCharges(observedSpellID)
    usesCharges = ns.SpellTiming.UsesCharges(observedSpellID, usesCharges)
    local cooldown, cooldownOK = readCooldown(observedSpellID)
    if usesCharges == true then state.chargeTracking = true end
    if not cooldownOK or not chargesOK then
        local unavailable = {}
        if not cooldownOK then table.insert(unavailable, "cooldown") end
        if not chargesOK then table.insert(unavailable, "charges") end
        local reason = #unavailable == 2 and "cooldown-and-charges-unavailable" or (unavailable[1] .. "-unavailable")
        addDebug(rule, eventName, reason, cooldown, charges)
    elseif eventName == "SPELL_UPDATE_COOLDOWN" then
        addDebug(rule, eventName, "snapshot", cooldown, charges)
    end

    if chargesOK and charges and charges.available then
        processChargeSnapshot(rule, eventName, state, charges, cooldown, cooldownOK)
    end

    if usesCharges == true or state.estimateRevision ~= ns.SpellTiming.revision then state.canEstimateReady = nil end
    if eventName == "TIMER" and state.cooldownActive and state.canEstimateReady and not state.chargeTracking
        and (not cooldownOK or (cooldown.isEnabled and matchesGlobalCooldown(cooldown, eventName))) then
        finishCooldown(rule, "COOLDOWN_ESTIMATE", state, cooldown, charges)
    else
        processCooldownSnapshot(rule, eventName, state, cooldown, cooldownOK, charges, GetTime())
    end
    if eventName ~= "TIMER" then
        refreshDurationWatch(rule, state, eventName, cooldown, cooldownOK, charges, chargesOK)
    end
    state.initialized = true
end

function tracking.Scan(rules, event)
    if type(rules) ~= "table" then return end
    for _, rule in ipairs(rules) do tracking.CheckRule(rule, event) end
end

local pendingLearningCasts = {}

local function sampleLearningCast(spellID, cast)
    if pendingLearningCasts[spellID] ~= cast then return end
    if cast.revision ~= ns.SpellTiming.revision or cast.learningRevision ~= ns.SpellTiming.learningRevision
        or not ns.SpellTiming.IsLearning() then
        pendingLearningCasts[spellID] = nil
        return
    end
    local _, _, usesCharges = readCharges(spellID)
    usesCharges = ns.SpellTiming.UsesCharges(spellID, usesCharges)
    if usesCharges == nil then return end
    local cooldown, ok = readCooldown(spellID)
    if usesCharges == false and not ok then return end -- retry after combat
    pendingLearningCasts[spellID] = nil
    if usesCharges == false and isActiveCooldown(cooldown, GetTime())
        and math.abs(cooldown.startTime - cast.at) <= 0.25
        and not matchesGlobalCooldown(cooldown, "CAST_COOLDOWN") then
        ns.SpellTiming.ObserveCooldown(spellID, cooldown.startTime, cooldown.duration, cooldown.variableRate)
    end
end

function tracking.RefreshLearningCooldowns()
    for spellID, cast in pairs(pendingLearningCasts) do sampleLearningCast(spellID, cast) end
end

function tracking.OnCast(spellID, castGUID, rules)
    if castGUID ~= nil and issecretvalue and issecretvalue(castGUID) then castGUID = nil end
    if not publicInteger(spellID) then return end
    -- Sample even before a rule exists. A newer cast or an older running cooldown is not this observation.
    if ns.SpellTiming.IsLearning() then
        local cast = { at = GetTime(), revision = ns.SpellTiming.revision, learningRevision = ns.SpellTiming.learningRevision }
        pendingLearningCasts[spellID] = cast
        C_Timer.After(0.15, function() sampleLearningCast(spellID, cast) end)
    end
    if type(rules) ~= "table" then rules = {} end
    for _, rule in ipairs(rules) do
        if rule.spellID == spellID or (rule.allRanks and ns.SpellRanks and ns.SpellRanks.SameFamily(rule.spellID, spellID)) then
            if not isActiveRule(rule) then
                addDebug(rule, "UNIT_SPELLCAST_SUCCEEDED", "cast-ignored-rule-inactive", nil, nil)
            else
                local state = tracking.states[rule] or {}
                tracking.states[rule] = state
                if castGUID == nil or state.lastCastGUID ~= castGUID then
                    state.lastCastGUID = castGUID
                    state.castSpellID = spellID
                    local cooldown, cooldownOK = readCooldown(spellID)
                    local charges, chargesOK, usesCharges = readCharges(spellID)
                    usesCharges = ns.SpellTiming.UsesCharges(spellID, usesCharges)
                    if usesCharges == true then state.chargeTracking = true end
                    local now = GetTime()
                    if readyTrigger(rule) or startTrigger(rule) then
                        state.castAt = now
                        state.initialized = true
                        if state.cooldownActive == nil then state.cooldownActive = false end
                        if readyTrigger(rule) and chargesOK and charges.available and charges.current == 0 then
                            processChargeSnapshot(rule, "UNIT_SPELLCAST_SUCCEEDED", state, charges, cooldown, cooldownOK)
                        end
                    end
                    local castDuration, durationSource
                    if rule.triggerType == "cooldown" then
                        castDuration, durationSource = tracking.GetCastCooldown(rule, spellID)
                    end
                    local realCooldown = cooldownOK and isActiveCooldown(cooldown, now)
                        and not matchesGlobalCooldown(cooldown, "UNIT_SPELLCAST_SUCCEEDED")
                    local canEstimate = castDuration and not state.chargeTracking and usesCharges ~= true
                    if canEstimate then state.estimateRevision = ns.SpellTiming.revision end
                    if canEstimate
                        and (not state.cooldownActive or (state.cooldownEnd and now >= state.cooldownEnd)
                            or (state.castEstimate and now - state.castEstimate > 0.25))
                        and (not cooldownOK or (cooldown.isEnabled and not realCooldown)) then
                        state.canEstimateReady = true
                        state.cooldownActive, state.initialized, state.notified = true, true, false
                        state.cooldownEnd, state.castEstimate = now + castDuration, now
                        state.ownedCooldownStart, state.cooldownHeldByCast = now, nil
                        if durationSource == "observed" then
                            local cycleID = table.concat({ tostring(rule.id or rule.spellID), tostring(spellID),
                                tostring(castGUID or string.format("%.3f", now)) }, ":")
                            if ns.SpellTiming.RecordFallbackUse(cycleID, spellID, "cooldown", durationSource, castDuration) then
                                state.fallbackPrediction = { spellID = spellID, duration = castDuration, castAt = now,
                                    revision = ns.SpellTiming.revision,
                                    learningRevision = ns.SpellTiming.learningRevision }
                            else
                                state.fallbackPrediction = nil
                            end
                        else
                            state.fallbackPrediction = nil
                        end
                        cycle(rule, now, castDuration, true)
                        scheduleReady(rule, state)
                        addDebug(rule, "UNIT_SPELLCAST_SUCCEEDED", "cast-estimate:" .. durationSource, cooldown, charges)
                        fire(rule, "UNIT_SPELLCAST_SUCCEEDED", "onCooldown", cooldown, charges)
                        -- Spell cooldown data can lag behind the successful cast by a frame.
                        C_Timer.After(0.15, function()
                            if tracking.states[rule] == state and state.castEstimate == now then
                                tracking.CheckRule(rule, "CAST_COOLDOWN")
                            end
                        end)
                    elseif (readyTrigger(rule) or startTrigger(rule)) and (realCooldown or cooldownOK and not cooldown.isEnabled) then
                        state.canEstimateReady = canEstimate
                        processCooldownSnapshot(rule, "UNIT_SPELLCAST_SUCCEEDED", state, cooldown, true, charges, now)
                    end
                    if readyTrigger(rule) or rule.triggerType == "chargeGained" then
                        refreshDurationWatch(rule, state, "UNIT_SPELLCAST_SUCCEEDED",
                            cooldown, cooldownOK, charges, chargesOK)
                    end
                    addDebug(rule, "UNIT_SPELLCAST_SUCCEEDED", "cast-succeeded", cooldown, charges)
                    if rule.triggerType == "castSucceeded" then
                        fire(rule, "UNIT_SPELLCAST_SUCCEEDED", "castSucceeded", cooldown, charges)
                    else
                        addDebug(rule, "UNIT_SPELLCAST_SUCCEEDED", "cast-ignored-trigger-" .. tostring(rule.triggerType), cooldown, charges)
                    end
                else
                    addDebug(rule, "UNIT_SPELLCAST_SUCCEEDED", "duplicate-cast-ignored", nil, nil)
                end
            end
        end
    end
    tracking.ObserveLearningCast(spellID, castGUID)
end

function tracking.SetDebugEnabled(enabled, silent)
    tracking.debugEnabled = enabled == true
    if type(WoWraVoxProfilesDB) == "table" then
        WoWraVoxProfilesDB.debugEnabled = tracking.debugEnabled
    end
    if ns.AuraSoundFallback then ns.AuraSoundFallback.SetDebugEnabled(tracking.debugEnabled) end
    if tracking.debugEnabled then wipe(tracking.inactiveRules) end
    if not silent and DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage("|cffd8b65aWoWraVox:|r " .. text(tracking.debugEnabled and "Spell and aura debug enabled." or "Spell debug disabled."))
    end
end

function tracking.ClearDebug()
    wipe(tracking.debugLog)
    wipe(tracking.debugDedupe)
    wipe(tracking.inactiveRules)
    if ns.AuraSoundFallback then ns.AuraSoundFallback.ClearLog() end
    if DEFAULT_CHAT_FRAME then DEFAULT_CHAT_FRAME:AddMessage("|cffd8b65aWoWraVox:|r " .. text("Combat debug log cleared.")) end
end

function tracking.CreateDebugWindow()
    if tracking.debugWindow then return tracking.debugWindow end
    local frame = CreateFrame("Frame", "WoWraVoxDebugLogWindow", UIParent, "BackdropTemplate")
    frame:SetSize(760, 480)
    frame:SetPoint("CENTER")
    -- Above the options window (DIALOG): inside one strata only frame levels order the children, which
    -- interleaved the two windows' buttons, texts and scroll frames.
    frame:SetFrameStrata("FULLSCREEN_DIALOG")
    frame:SetToplevel(true)
    frame:SetFrameLevel(100)
    if type(UISpecialFrames) == "table" then table.insert(UISpecialFrames, "WoWraVoxDebugLogWindow") end
    frame:Hide()
    frame:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 2 })
    frame:SetBackdropColor(0.025, 0.03, 0.04, 0.98)
    frame:SetBackdropBorderColor(0.7, 0.55, 0.2, 1)
    frame.title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    frame.title:SetPoint("TOPLEFT", frame, "TOPLEFT", 16, -14)
    frame.title:SetText(text("Combat debug log"))
    local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -4, -4)
    frame.hint = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    frame.hint:SetPoint("TOPLEFT", frame.title, "BOTTOMLEFT", 0, -8)
    frame.hint:SetText(text("Click Select all, then press Ctrl+C to copy."))
    local scroll = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, -58)
    scroll:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -32, 48)
    local edit = CreateFrame("EditBox", nil, scroll)
    edit:SetMultiLine(true)
    edit:SetAutoFocus(false)
    edit:SetFontObject(GameFontHighlightSmall)
    edit:SetWidth(700)
    edit:SetHeight(360)
    edit:SetTextInsets(4, 4, 4, 4)
    scroll:SetScrollChild(edit)
    frame.edit = edit
    local select = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    select:SetSize(96, 26)
    select:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 14, 12)
    select:SetText(text("Select all"))
    select:SetScript("OnClick", function()
        edit:SetFocus()
        edit:HighlightText()
    end)
    tracking.debugWindow = frame
    return frame
end

function tracking.ShowDebug()
    local frame = tracking.CreateDebugWindow()
    frame.title:SetText(text("Combat debug log"))
    frame.hint:SetText(text("Click Select all, then press Ctrl+C to copy."))
    local source = ns.AuraSoundFallback and ns.AuraSoundFallback.GetLogLines() or tracking.debugLog
    local lines = {}
    for _, line in ipairs(source or {}) do lines[#lines + 1] = line end
    local fight = ns.SealEcho and ns.SealEcho.GetLastFightTrace and ns.SealEcho.GetLastFightTrace()
    if type(fight) == "table" and type(fight.lines) == "table" and #fight.lines > 0 then
        lines[#lines + 1] = ""
        lines[#lines + 1] = "Last Echo fight trace (" .. tostring(fight.time or "unknown time") .. "):"
        for _, line in ipairs(fight.lines) do lines[#lines + 1] = line end
    end
    frame.edit:SetText(#lines > 0 and table.concat(lines, "\n") or text("No combat debug entries yet. Enable logging, then reproduce the issue."))
    frame.edit:SetHeight(math.max(360, #lines * 16))
    frame.edit:SetCursorPosition(0)
    frame:Show()
end

function tracking.ShowText(title, content)
    local ok, frame = pcall(tracking.CreateDebugWindow)
    if not ok or not frame then return false end
    local shown = pcall(function()
        content = type(content) == "string" and content or ""
        frame.title:SetText(title or text("Diagnostic report"))
        frame.hint:SetText(text("Click Select all, then press Ctrl+C to copy."))
        frame.edit:SetText(content)
        frame.edit:SetHeight(math.max(360, (select(2, content:gsub("\n", "")) + 1) * 16))
        frame.edit:SetCursorPosition(0)
        frame:Show()
    end)
    return shown
end

function tracking.HandleDebugCommand(command)
    command = (command or ""):lower():match("^%s*(.-)%s*$")
    if command == "on" then tracking.SetDebugEnabled(true)
    elseif command == "off" then tracking.SetDebugEnabled(false)
    elseif command == "show" or command == "" then tracking.ShowDebug()
    elseif command == "clear" then tracking.ClearDebug()
    elseif command == "secrecy" then ns._Aura.printSecrecy()
    elseif command == "report" then
        if not ns.tryDebugReport("Run") and DEFAULT_CHAT_FRAME then
            DEFAULT_CHAT_FRAME:AddMessage(text("Diagnostic report unavailable."))
        end
    elseif command == "sim" then ns.Simulation.Start()
    elseif command == "sim stop" then ns.Simulation.Stop()
    else
        if DEFAULT_CHAT_FRAME then
            DEFAULT_CHAT_FRAME:AddMessage("|cffd8b65aWoWraVox:|r " .. text("Use /wvdebug report, on, off, show, clear, secrecy, or sim."))
        end
    end
end

local function getAuraSnapshot()
    if not (C_UnitAuras and C_UnitAuras.GetAuraDataByIndex) then return nil end
    local snapshot = { byInstance = {}, counts = {} }
    for _, filter in ipairs({ "HELPFUL", "HARMFUL" }) do
        for index = 1, 255 do
            local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, "player", index, filter)
            if not ok then return nil end
            if (issecretvalue and issecretvalue(aura)) or (type(aura) == "table" and issecrettable and issecrettable(aura)) then return nil end
            if not aura then break end
            local spellID, idOK = safeField(aura, "spellId")
            local instanceID, instanceOK = safeField(aura, "auraInstanceID")
            if not (idOK and instanceOK and publicInteger(spellID) and publicInteger(instanceID)) then return nil end
            snapshot.byInstance[instanceID] = spellID
            snapshot.counts[spellID] = (snapshot.counts[spellID] or 0) + 1
        end
    end
    return snapshot
end

local function spellName(spellID)
    if C_Spell and C_Spell.GetSpellInfo then
        local ok, info = pcall(C_Spell.GetSpellInfo, spellID)
        if ok and type(info) == "table" and not (issecrettable and issecrettable(info)) then
            local name, nameOK = safeField(info, "name")
            if nameOK and type(name) == "string" and name ~= "" then return name end
        end
    end
    return text("Spell ID") .. " " .. tostring(spellID)
end

local function addLearningResult(session, kind, triggerType, spellID, event, source, elapsed, relatedAuraID)
    if session.mode == "aura" then
        session.resultSeen = session.resultSeen or {}
        local key = table.concat({ tostring(kind), tostring(spellID), tostring(event), tostring(source) }, ":")
        if session.resultSeen[key] then return end
        session.resultSeen[key] = true
    end
    if #session.results >= tracking.maxLearningResults then return end
    local castSpellID
    if session.mode == "aura" and kind == "candidateAura" and event == "Aura gained"
        and publicInteger(session.lastCastSpellID) and session.lastCastAt then
        local sinceCast = GetTime() - session.lastCastAt
        if sinceCast >= 0 and sinceCast <= 5 then castSpellID = session.lastCastSpellID end
    end
    local result = {
        kind = kind,
        triggerType = triggerType,
        spellID = spellID,
        name = spellName(spellID),
        event = event,
        source = source,
        elapsed = elapsed or 0,
        relatedAuraID = relatedAuraID,
        castSpellID = castSpellID,
    }
    table.insert(session.results, result)
    session.selected = result
    tracking.RenderLearningResults(session)
end

local function currentSession()
    local session = tracking.learning
    if session and session.phase == "observing" and GetTime() <= session.deadline then return session end
end

local function updateLearningCooldown(session, event)
    local cooldown, cdOK = readCooldown(session.spellID)
    local charges, chargesOK = readCharges(session.spellID)
    if cdOK then
        local now = GetTime()
        local active = isActiveCooldown(cooldown, now) and not matchesGlobalCooldown(cooldown, event)
        if active ~= session.cooldownActive then
            local triggerType = active and "onCooldown" or "offCooldown"
            addLearningResult(session, "trigger", triggerType, session.spellID,
                active and "Cooldown started" or "Cooldown ended or reset", event, now - session.castAt)
        end
        session.cooldownActive = active
        session.cooldownEnd = active and (cooldown.startTime + cooldown.duration) or nil
    end
    if chargesOK and charges and charges.available then
        local previous = session.chargeCount
        if previous ~= nil and charges.current ~= previous then
            local gained = charges.current > previous
            addLearningResult(session, "trigger", gained and "chargeGained" or "chargeSpent", session.spellID,
                gained and "Charge gained" or "Charge spent", event, GetTime() - session.castAt)
        end
        session.chargeCount = charges.current
    end
end

function tracking.StartLearning(rule)
    if type(rule) ~= "table" or not publicInteger(rule.spellID) then return false end
    tracking.CancelLearning("restarted", false)
    if tracking.learningWindow then tracking.learningWindow:Hide() end
    tracking.learningSerial = (tracking.learningSerial or 0) + 1
    local session = {
        serial = tracking.learningSerial,
        rule = rule,
        spellID = rule.spellID,
        spellName = rule.name or spellName(rule.spellID),
        phase = "waiting",
        deadline = GetTime() + 20,
        results = {},
        auraSnapshot = getAuraSnapshot(),
    }
    local cooldown, cdOK = readCooldown(rule.spellID)
    local charges, chargesOK = readCharges(rule.spellID)
    session.cooldownActive = cdOK and isActiveCooldown(cooldown, GetTime())
        and not matchesGlobalCooldown(cooldown, "BASELINE") or false
    session.cooldownEnd = session.cooldownActive and (cooldown.startTime + cooldown.duration) or nil
    session.chargeCount = chargesOK and charges and charges.available and charges.current or nil
    tracking.learning = session
    tracking.RenderLearningResults(session)
    tracking.learningWindow:Show()
    if tracking.onLearningChanged then tracking.onLearningChanged(session) end
    tracking.ScheduleLearningTick(session)
    return true
end

function tracking.GetAuraLearningSummary(session)
    if type(session) ~= "table" or session.mode ~= "aura" then return "" end
    local secrecy = "Never hidden"
    local secrecyKnown = true
    local mayBeHidden = false
    for spellID in pairs(session.targetSpellIDs or {}) do
        local value = ns._Aura and ns._Aura.auraSecrecy and ns._Aura.auraSecrecy(spellID) or "unknown"
        if value == "always" or value == "contextual" then
            mayBeHidden = true
            break
        elseif value == "unknown" then
            secrecyKnown = false
        end
    end
    if mayBeHidden then secrecy = "May be hidden"
    elseif not secrecyKnown then secrecy = "Unknown" end

    local cdm = "Unknown"
    local hasCDM = false
    for spellID in pairs(session.targetSpellIDs or {}) do
        if session.cdmDetected and session.cdmDetected[spellID] then hasCDM = true; break end
    end
    if hasCDM then
        cdm = session.cdmTransitionSeen and "State change observed" or "Detected"
    elseif session.cdmScanKnown then
        cdm = "Not detected"
    end

    local auraData = "Not observed"
    if next(session.auraObserved or {}) then
        auraData = "Change observed"
    elseif session.auraAPIReadable then
        auraData = "Readable; no matching change"
    elseif session.auraAPIHidden then
        auraData = "Unreadable or unavailable"
    end

    local recommendation
    if secrecy == "Never hidden" then
        recommendation = text("CDM is optional for this aura.")
    elseif cdm == "Not detected" then
        recommendation = text("If combat hides this aura, add it to Tracked Buffs or Bars and select a category sound.")
    elseif cdm == "Detected" then
        recommendation = text("CDM row detected; verify an apply or removal in combat.")
    elseif cdm == "State change observed" then
        recommendation = text("CDM state change observed; verify it in combat.")
    else
        recommendation = text("CDM status unknown; open the Cooldown Manager and repeat the observation.")
    end
    return string.format(text("Secrecy: %s · CDM row: %s · player aura API: %s."),
        text(secrecy), text(cdm), text(auraData)) .. "\n" .. recommendation
end

function tracking.StartAuraLearning(rule)
    if type(rule) ~= "table" or type(rule.spellIDs) ~= "table" then return false end
    local targetSpellIDs, expectedCastIDs = {}, {}
    for _, spellID in ipairs(rule.spellIDs) do
        if publicInteger(spellID) then
            targetSpellIDs[spellID] = true
            expectedCastIDs[spellID] = spellID
            local castID = ns._Aura and ns._Aura.castIDFor and ns._Aura.castIDFor(rule, spellID)
            if publicInteger(castID) then expectedCastIDs[castID] = spellID end
        end
    end
    if not next(targetSpellIDs) then return false end

    tracking.CancelLearning("restarted", false)
    tracking.learningSerial = (tracking.learningSerial or 0) + 1
    local session = {
        serial = tracking.learningSerial,
        mode = "aura",
        rule = rule,
        spellName = rule.name or text("Aura"),
        targetSpellIDs = targetSpellIDs,
        expectedCastIDs = expectedCastIDs,
        cdmTargets = expectedCastIDs,
        phase = "observing",
        deadline = GetTime() + 20,
        remaining = 20,
        results = {},
        auraSnapshot = getAuraSnapshot(),
        auraAPIHidden = false,
        auraAPIReadable = false,
        auraObserved = {},
        candidateAuraIDs = {},
        cdmDetected = {},
        cdmStates = {},
    }
    session.auraAPIHidden = session.auraSnapshot == nil
    session.auraAPIReadable = session.auraSnapshot ~= nil
    if ns.AuraCDM and type(ns.AuraCDM.CheckTracked) == "function" then
        local ok, tracked, known = pcall(ns.AuraCDM.CheckTracked, expectedCastIDs)
        if ok and type(tracked) == "table" then
            session.cdmScanKnown = known == true
            for cdmSpellID in pairs(tracked) do
                local auraID = session.cdmTargets[cdmSpellID]
                if auraID then session.cdmDetected[auraID] = true end
            end
        end
    end
    tracking.learning = session
    if tracking.learningWindow then tracking.learningWindow:Hide() end
    tracking.RenderLearningResults(session)
    if tracking.learningWindow then tracking.learningWindow:Show() end
    if tracking.onLearningChanged then tracking.onLearningChanged(session) end
    tracking.ScheduleLearningTick(session)
    return true
end

function tracking.ScheduleLearningTick(session)
    local serial = session.serial
    C_Timer.After(1, function()
        local active = tracking.learning
        if not (active and active.serial == serial) then return end
        local remaining = math.max(0, math.ceil(active.deadline - GetTime()))
        if remaining == 0 then
            tracking.FinishLearning(active.phase == "waiting" and text("No matching cast was observed.")
                or text("Observation window ended."))
            return
        end
        active.remaining = remaining
        tracking.RenderLearningResults(active)
        if tracking.onLearningChanged then tracking.onLearningChanged(active, nil, remaining) end
        tracking.ScheduleLearningTick(active)
    end)
end

function tracking.StopLearning()
    if not tracking.learning then return end
    tracking.FinishLearning(text("Learning stopped."))
end

function tracking.CancelLearning(reason, hideResults)
    if not tracking.learning then
        if hideResults and tracking.learningWindow then tracking.learningWindow:Hide() end
        return
    end
    local session = tracking.learning
    session.phase = "cancelled"
    session.status = reason or "Learning cancelled."
    tracking.learning = nil
    if hideResults and tracking.learningWindow then tracking.learningWindow:Hide() end
    if tracking.onLearningChanged then tracking.onLearningChanged(nil, session.status) end
end

function tracking.FinishLearning(status)
    local session = tracking.learning
    if not session then return end
    session.phase = "complete"
    session.status = status or text("Learning complete.")
    session.deadline = GetTime()
    tracking.learning = nil
    tracking.RenderLearningResults(session)
    if tracking.onLearningChanged then tracking.onLearningChanged(session) end
    if tracking.learningWindow then tracking.learningWindow:Show() end
end

function tracking.ObserveLearningCast(spellID, castGUID)
    local session = tracking.learning
    if session and session.mode == "aura" and session.phase == "observing"
        and GetTime() <= session.deadline and publicInteger(spellID) then
        session.lastCastAt = GetTime()
        session.lastCastSpellID = spellID
        local auraID = session.expectedCastIDs[spellID]
        if auraID then
            addLearningResult(session, "cast", nil, spellID, "Configured cast observed",
                "UNIT_SPELLCAST_SUCCEEDED", 0, auraID)
        end
        if tracking.onLearningChanged then tracking.onLearningChanged(session) end
        return
    end
    if not (session and session.phase == "waiting" and session.spellID == spellID) then return end
    session.phase = "observing"
    session.castAt = GetTime()
    session.deadline = session.castAt + 8
    session.castGUID = castGUID
    session.auraSnapshot = getAuraSnapshot()
    addLearningResult(session, "trigger", "castSucceeded", spellID, "Cast succeeded", "UNIT_SPELLCAST_SUCCEEDED", 0)
    if tracking.onLearningChanged then tracking.onLearningChanged(session) end
    local serial = session.serial
    C_Timer.After(0.15, function()
        if tracking.learning and tracking.learning.serial == serial and tracking.learning.phase == "observing" then
            updateLearningCooldown(session, "POST_CAST_SAMPLE")
        end
    end)
    tracking.ScheduleLearningTick(session)
end

function tracking.ObserveLearningSpell(event)
    local session = currentSession()
    if session then updateLearningCooldown(session, event) end
end

local function replaceLearningAuraSnapshot(session)
    local current = getAuraSnapshot()
    if not current then
        session.auraSnapshot = nil
        session.auraAPIHidden = true
        return false
    end
    session.auraAPIReadable = true
    session.auraAPIHidden = false
    local old = session.auraSnapshot
    local function recordChange(spellID, event)
        local elapsed = session.lastCastAt and (GetTime() - session.lastCastAt)
            or session.castAt and (GetTime() - session.castAt) or 0
        if session.mode ~= "aura" then
            addLearningResult(session, "aura", nil, spellID, event, "UNIT_AURA:player", elapsed)
            return
        end
        if session.targetSpellIDs[spellID] then
            session.auraObserved[spellID] = true
            addLearningResult(session, "aura", nil, spellID, event, "UNIT_AURA:player", elapsed)
        elseif event == "Aura gained" then
            session.candidateAuraIDs[spellID] = true
            local source = text("Observed during this window")
            if session.lastCastAt and elapsed <= 5 then
                source = string.format(text("Aura after cast ID %d"), session.lastCastSpellID)
            end
            addLearningResult(session, "candidateAura", nil, spellID, event, source, elapsed)
        elseif event == "Aura lost" and session.candidateAuraIDs[spellID] then
            addLearningResult(session, "candidateAura", nil, spellID, event, "UNIT_AURA:player", elapsed)
        end
    end
    if old then
        for spellID, count in pairs(current.counts) do
            if count > 0 and not old.counts[spellID] then
                recordChange(spellID, "Aura gained")
            end
        end
        for spellID, count in pairs(old.counts) do
            if count > 0 and not current.counts[spellID] then
                recordChange(spellID, "Aura lost")
            end
        end
    end
    session.auraSnapshot = current
    return true
end

function tracking.ObserveLearningAuras(updateInfo)
    local session = currentSession()
    if not session then return end
    if not session.auraSnapshot then
        replaceLearningAuraSnapshot(session)
        if session.mode == "aura" then
            local added, addedOK = safeField(updateInfo, "addedAuras")
            if addedOK and type(added) == "table" then
                for _, aura in ipairs(added) do
                    local spellID, idOK = safeField(aura, "spellId")
                    if idOK and publicInteger(spellID) then
                        if session.targetSpellIDs[spellID] then
                            session.auraObserved[spellID] = true
                            addLearningResult(session, "aura", nil, spellID, "Aura gained", "UNIT_AURA:player", 0)
                        else
                            session.candidateAuraIDs[spellID] = true
                            local source = text("Observed during this window")
                            if session.lastCastAt and GetTime() - session.lastCastAt <= 5 then
                                source = string.format(text("Aura after cast ID %d"), session.lastCastSpellID)
                            end
                            addLearningResult(session, "candidateAura", nil, spellID, "Aura gained",
                                source, 0)
                        end
                    end
                end
            end
        end
        return
    end
    local old = session.auraSnapshot
    session.auraAPIReadable = true
    session.auraAPIHidden = false
    local function recordChange(spellID, event)
        local elapsed = session.lastCastAt and (GetTime() - session.lastCastAt)
            or session.castAt and (GetTime() - session.castAt) or 0
        if session.mode ~= "aura" then
            addLearningResult(session, "aura", nil, spellID, event, "UNIT_AURA:player", elapsed)
        elseif session.targetSpellIDs[spellID] then
            session.auraObserved[spellID] = true
            addLearningResult(session, "aura", nil, spellID, event, "UNIT_AURA:player", elapsed)
        elseif event == "Aura gained" then
            session.candidateAuraIDs[spellID] = true
            local source = text("Observed during this window")
            if session.lastCastAt and elapsed <= 5 then
                source = string.format(text("Aura after cast ID %d"), session.lastCastSpellID)
            end
            addLearningResult(session, "candidateAura", nil, spellID, event,
                source, elapsed)
        elseif event == "Aura lost" and session.candidateAuraIDs[spellID] then
            addLearningResult(session, "candidateAura", nil, spellID, event, "UNIT_AURA:player", elapsed)
        end
    end
    local fullUpdate, fullOK = safeField(updateInfo, "isFullUpdate")
    if not fullOK or fullUpdate then
        replaceLearningAuraSnapshot(session)
        return
    end

    local added, addedOK = safeField(updateInfo, "addedAuras")
    local removed, removedOK = safeField(updateInfo, "removedAuraInstanceIDs")
    if not (addedOK and removedOK and type(added) == "table" and type(removed) == "table") then
        replaceLearningAuraSnapshot(session)
        return
    end
    for _, instanceID in ipairs(removed) do
        if not publicInteger(instanceID) then session.auraSnapshot = nil; return end
        local spellID = old.byInstance[instanceID]
        if spellID then
            old.byInstance[instanceID] = nil
            old.counts[spellID] = math.max(0, (old.counts[spellID] or 1) - 1)
            if old.counts[spellID] == 0 then
                recordChange(spellID, "Aura lost")
            end
        else
            session.auraSnapshot = nil
            return
        end
    end
    for _, aura in ipairs(added) do
        local spellID, idOK = safeField(aura, "spellId")
        local instanceID, instanceOK = safeField(aura, "auraInstanceID")
        if not (idOK and instanceOK and publicInteger(spellID) and publicInteger(instanceID)) then
            session.auraSnapshot = nil
            return
        end
        local oldCount = old.counts[spellID] or 0
        old.byInstance[instanceID] = spellID
        old.counts[spellID] = oldCount + 1
        if oldCount == 0 then
            recordChange(spellID, "Aura gained")
        end
    end
end

function tracking.ObserveLearningCDM(spellIDs, active, source)
    local session = tracking.learning
    if not (session and session.mode == "aura" and session.phase == "observing"
        and type(spellIDs) == "table") then return end
    for _, spellID in ipairs(spellIDs) do
        local auraID = session.cdmTargets[spellID]
        if auraID then
            session.cdmDetected[auraID] = true
            local previous = session.cdmStates[auraID]
            if type(active) == "boolean" then
                if (previous ~= nil and previous ~= active)
                    or source == "TriggerAuraAppliedAlert" or source == "TriggerAuraRemovedAlert" then
                    session.cdmTransitionSeen = true
                    addLearningResult(session, "cdm", nil, spellID,
                        active and "CDM became active" or "CDM became inactive", "Cooldown Manager", 0)
                end
                session.cdmStates[auraID] = active
            end
        end
    end
end

function tracking.CreateLearningWindow()
    if tracking.learningWindow then return tracking.learningWindow end
    local frame = CreateFrame("Frame", "WoWraVoxLearningWindow", UIParent, "BackdropTemplate")
    frame:SetSize(620, 430)
    frame:SetPoint("CENTER")
    frame:SetFrameStrata("FULLSCREEN_DIALOG")
    frame:SetToplevel(true)
    frame:SetFrameLevel(100)
    frame:Hide()
    frame:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 2 })
    frame:SetBackdropColor(0.025, 0.03, 0.04, 0.98)
    frame:SetBackdropBorderColor(0.7, 0.55, 0.2, 1)
    frame.title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    frame.title:SetPoint("TOPLEFT", frame, "TOPLEFT", 16, -14)
    frame.status = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    frame.status:SetPoint("TOPLEFT", frame.title, "BOTTOMLEFT", 0, -8)
    frame.status:SetWidth(570)
    frame.status:SetJustifyH("LEFT")
    frame.status:SetHeight(76)
    frame.status:SetJustifyV("TOP")
    local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -4, -4)
    frame.scroll = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
    frame.scroll:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, -130)
    frame.scroll:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -30, 52)
    frame.child = CreateFrame("Frame", nil, frame.scroll)
    frame.child:SetSize(560, 1)
    frame.scroll:SetScrollChild(frame.child)
    frame.rows = {}
    frame.useButton = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    frame.useButton:SetSize(130, 28)
    frame.useButton:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 14, 12)
    frame.useButton:SetText(text("Use trigger"))
    frame.useButton:SetScript("OnClick", function()
        local session = frame.session
        local result = session and session.selected
        if result and result.triggerType and tracking.applyTrigger then
            if tracking.learning == session then tracking.FinishLearning(text("Learning complete.")) end
            tracking.applyTrigger(session.rule, result.triggerType)
        end
    end)
    frame.addAuraButton = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    frame.addAuraButton:SetSize(160, 28)
    frame.addAuraButton:SetPoint("LEFT", frame.useButton, "RIGHT", 8, 0)
    frame.addAuraButton:SetText(text("Create Aura Rule"))
    frame.addAuraButton:SetScript("OnClick", function()
        local session = frame.session
        local result = session and session.selected
        if session and session.mode == "aura" then
            if result and result.kind == "candidateAura" and tracking.addAuraID
                and tracking.addAuraID(session.rule, result.spellID, result.castSpellID, result.name) then
                if tracking.learning == session then tracking.FinishLearning(text("Learning complete.")) end
                frame:Hide()
            end
        elseif result and result.kind == "aura" and tracking.addAuraRule then
            tracking.CancelLearning(nil, true)
            tracking.addAuraRule(result.spellID, result.name)
        end
    end)
    frame.closeButton = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    frame.closeButton:SetSize(90, 28)
    frame.closeButton:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -14, 12)
    frame.closeButton:SetText(text("Close"))
    frame.closeButton:SetScript("OnClick", function() frame:Hide() end)
    for index = 1, tracking.maxLearningResults do
        local row = CreateFrame("Button", nil, frame.child)
        row:SetHeight(46)
        row.text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.text:SetPoint("TOPLEFT", row, "TOPLEFT", 8, -4)
        row.text:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -8, 4)
        row.text:SetJustifyH("LEFT")
        row.text:SetJustifyV("MIDDLE")
        row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
        row.selection = row:CreateTexture(nil, "BACKGROUND")
        row.selection:SetAllPoints()
        row.selection:SetColorTexture(0.72, 0.52, 0.12, 0.18)
        row.selection:Hide()
        row:SetScript("OnClick", function(self)
            frame.session.selected = self.result
            tracking.RenderLearningResults(frame.session)
        end)
        row:Hide()
        frame.rows[index] = row
    end
    tracking.learningWindow = frame
    return frame
end

function tracking.RenderLearningResults(session)
    if not session then return end
    local frame = tracking.CreateLearningWindow()
    frame.session = session
    frame.title:SetText(text("Learning results") .. " · " .. tostring(session.spellName or spellName(session.spellID)))
    local statusText
    if session.mode == "aura" then
        statusText = session.status or (session.phase == "observing"
            and string.format(text("Observing this aura for %d seconds. Cast it or receive it while the window is open."),
                session.remaining or math.max(1, math.ceil(session.deadline - GetTime())))
            or text("Choose an aura candidate to add to this rule."))
        statusText = statusText .. "\n" .. tracking.GetAuraLearningSummary(session)
            .. " " .. text("Aura timing shows correlation, not proof of cause.")
    else
        statusText = (session.status or (session.phase == "waiting" and text("Cast the selected spell within 20 seconds.")
            or session.phase == "observing" and text("Watching player cooldown, charges, buffs, and debuffs for 8 seconds.")
            or text("Choose a result, then apply it."))) .. "  " .. text("Aura timing shows correlation, not proof of cause.")
    end
    frame.status:SetText(statusText)
    frame.useButton:SetEnabled(session.selected ~= nil and session.selected.triggerType ~= nil)
    if session.mode == "aura" then
        frame.useButton:Hide()
        local sealFamily = tracking.isSealFamilyRule and tracking.isSealFamilyRule(session.rule) == true
        frame.addAuraButton:SetText(text(sealFamily and "Confirm seal mapping" or "Add to this aura"))
        frame.addAuraButton:ClearAllPoints()
        frame.addAuraButton:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 14, 12)
        frame.addAuraButton:SetEnabled(session.selected ~= nil and session.selected.kind == "candidateAura"
            and (not sealFamily or publicInteger(session.selected.castSpellID)))
    else
        frame.useButton:Show()
        frame.addAuraButton:SetText(text("Create Aura Rule"))
        frame.addAuraButton:ClearAllPoints()
        frame.addAuraButton:SetPoint("LEFT", frame.useButton, "RIGHT", 8, 0)
        frame.addAuraButton:SetEnabled(session.selected ~= nil and session.selected.kind == "aura")
    end
    for index, result in ipairs(session.results) do
        local row = frame.rows[index]
        row.result = result
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", frame.child, "TOPLEFT", 0, -(index - 1) * 46)
        row:SetPoint("TOPRIGHT", frame.child, "TOPRIGHT", 0, -(index - 1) * 46)
        local detail = string.format(text("%s · +%.2fs · %s"), text(result.event), result.elapsed, text(result.source))
        if result.relatedAuraID then detail = detail .. " · Aura ID " .. tostring(result.relatedAuraID) end
        if result.castSpellID then detail = detail .. " · Cast ID " .. tostring(result.castSpellID) end
        row.text:SetText(string.format(text("%s · ID %d\n%s"), result.name, result.spellID, detail))
        row.selection:SetShown(result == session.selected)
        row:Show()
    end
    for index = #session.results + 1, #frame.rows do frame.rows[index].result = nil; frame.rows[index]:Hide() end
    frame.child:SetHeight(math.max(1, #session.results * 46))
end

function tracking.HandleEvent(event, ...)
    if event == "SPELL_UPDATE_COOLDOWN" or event == "SPELL_UPDATE_CHARGES" then
        tracking.Scan(WoWraVoxDB and WoWraVoxDB.skills, event)
        tracking.ObserveLearningSpell(event)
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        local unit, castGUID, spellID = ...
        if unit == "player" then tracking.OnCast(spellID, castGUID, WoWraVoxDB and WoWraVoxDB.skills) end
    elseif event == "UNIT_AURA" then
        local unit, updateInfo = ...
        if unit == "player" then tracking.ObserveLearningAuras(updateInfo) end
    end
end
