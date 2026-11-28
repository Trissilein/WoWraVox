local _, ns = ...

local _, class = UnitClass("player")
if class ~= "PALADIN" then return end

local echoes = {
    [1311701] = true, [1311703] = true, [1311704] = true,
    [1311705] = true, [1328198] = true, [1328206] = true,
}
local level
local presetID = "seal-echoes"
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

function Echo.MigrateRule(rule)
    if not Echo.IsPreset(rule) then return false end
    if rule.stackThresholdEnabled == nil then rule.stackThresholdEnabled = true end
    if rule.stackThreshold == nil then rule.stackThreshold = 3 end
    if rule.echoStacksMigration == 1 then return true end
    for _, suffix in ipairs({ "Enabled", "Message", "SoundEnabled", "SoundMediaName", "SoundKitID", "SoundChannel",
        "ScreenEnabled", "ScreenText", "ScreenIconEnabled" }) do
        local oldKey, newKey = "apply" .. suffix, "stacksReached" .. suffix
        if rule[newKey] == nil then rule[newKey] = rule[oldKey] end
    end
    if rule.stacksReachedEnabled == nil then rule.stacksReachedEnabled = rule.applyEnabled ~= false end
    if rule.stacksReachedMessage == nil then
        rule.stacksReachedMessage = type(rule.applyMessage) == "string" and rule.applyMessage
            or (GetLocale() == "deDE" and "Siegel wechseln!" or "Switch seals!")
    end
    rule.screenProfiles = type(rule.screenProfiles) == "table" and rule.screenProfiles or {}
    if type(rule.screenProfiles.stacksReached) ~= "table" then
        rule.screenProfiles.stacksReached = type(rule.screenProfiles.apply) == "table" and rule.screenProfiles.apply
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
    local message = german and "Siegel wechseln!" or "Switch seals!"
    rule = ns.newAuraRule()
    rule.name = german and "Alle Echos" or "All Echoes"
    rule.presetID = presetID
    rule.echoExperimental = true
    for spellID in pairs(echoes) do rule.spellIDs[#rule.spellIDs + 1] = spellID end
    table.sort(rule.spellIDs)
    rule.stackThresholdEnabled = true
    rule.stackThreshold = 3
    rule.stacksReachedEnabled = true
    rule.stacksReachedMessage = message
    rule.screenProfiles.stacksReached = ns.newScreenProfile(false, message)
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

-- Only the experimental fallback uses this state. Exact aura counts still go straight to the preset rule.
local sealRanks = {
    [1311701] = { 20418, 20419, 20420, 20421, 20422, 20423 },
    [1311703] = { 20375, 20915, 20918, 20919, 20920 },
    [1311704] = { 20154, 20287, 20288, 20289, 20290, 20291, 20292, 20293 },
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
local pending
local hitWindow = 1.25
local function public(value)
    return not (issecretvalue and issecretvalue(value))
end

local function traceValue(value)
    return public(value) and tostring(value) or "hidden"
end

local function estimateStatus()
    local rule = Echo.GetRule()
    if not (rule and rule.echoExperimental and rule.stackThresholdEnabled and Echo.IsEnabled()) then return "rule disabled" end
    if not Echo.IsAvailable() then return "talent unavailable" end
    if not (IsInGroup and IsInGroup() == false) then return "requires solo" end
    if estimate.rule ~= rule or estimate.count == nil then return "baseline unknown" end
    if not estimate.seal then return "active seal unknown" end
    return "ready"
end

function Echo.CanEstimate()
    local rule = Echo.GetRule()
    return rule and estimate.rule == rule and rule.echoExperimental == true and rule.stackThresholdEnabled == true
        and Echo.IsEnabled() and Echo.IsAvailable()
        and InCombatLockdown and InCombatLockdown() and IsInGroup and IsInGroup() == false
end

local function discardEstimate(reason)
    pending = nil
    estimate.count = nil
    Echo.Trace("experimental reset", reason)
end

local function matchHit(now)
    local swing = pending
    if not swing or swing.done or not swing.hit or not swing.echo or now - swing.at > hitWindow then return end
    swing.done = true
    if swing.confirmed then return end
    if estimate.count == nil then return end
    if estimate.expires and now >= estimate.expires then
        discardEstimate("echo expiration uncertain")
        return
    end
    local before = estimate.echo == swing.seal and estimate.count or 0
    if estimate.echo ~= swing.seal then estimate.instanceID = nil end
    estimate.echo, estimate.count, estimate.expires = swing.seal, math.min(before + 1, 3), now + 15
    Echo.Trace("experimental stacks", ("%d %d->%d"):format(swing.seal, before, estimate.count))
    Echo.Observe(swing.seal, before, nil, true, "experimental")
    Echo.Observe(swing.seal, estimate.count, nil, true, "experimental")
end

-- A hidden CDM count update is evidence of aura activity, never a numeric count.
function Echo.ObserveHiddenCDM(ids, spellID)
    if not (pending and not pending.done and not pending.missed and Echo.CanEstimate()) then
        if Echo.IsProbing() then
            for _, id in ipairs(ids or {}) do
                if Echo.Tracks(id) then Echo.Trace("experimental CDM", "no pending swing"); break end
            end
        end
        return
    end
    local now = GetTime()
    if now - pending.at > hitWindow then return end
    if Echo.Tracks(spellID) and spellID ~= pending.seal then
        discardEstimate("different echo in CDM")
        return
    end
    for _, id in ipairs(ids or {}) do
        if id == pending.seal then
            pending.echo = true
            Echo.Trace("experimental CDM", ("%d at +%.2fs"):format(id, now - pending.at))
            matchHit(now)
            return
        end
    end
end

function Echo.Observe(spellID, count, instanceID, inferred, source, baseline, skipGeneric)
    if not Echo.IsEnabled() or not Echo.Tracks(spellID) or type(count) ~= "number"
        or (issecretvalue and issecretvalue(count)) then return end
    if not skipGeneric then
        return ns._Aura.observeStacks(spellID, count, instanceID, source or (inferred and "experimental" or "aura"),
            baseline == true, inferred == true)
    end
    local rule = Echo.GetRule()
    local included = false
    for _, id in ipairs(rule.spellIDs) do
        if id == spellID then included = true; break end
    end
    if not included then return end
    if not inferred then
        if estimate.rule ~= rule then
            estimate.rule, estimate.echo, estimate.count, estimate.expires = rule, nil, nil, nil
            pending = nil
        end
        if count == 0 and estimate.echo == spellID then
            estimate.echo, estimate.count, estimate.expires = nil, 0, nil
        elseif count > 0 then
            local changed = estimate.echo ~= spellID or estimate.count ~= count
            estimate.echo, estimate.count = spellID, count
            if changed then estimate.expires = GetTime() + 15 end
            if changed and pending and pending.seal == spellID then
                pending.confirmed = true
            end
        end
    end
    if count == 0 and estimate.echo == spellID then estimate.instanceID = nil
    elseif count > 0 then estimate.instanceID = instanceID or estimate.instanceID end
end

function Echo.ObserveRemoved(instanceID)
    if type(instanceID) ~= "number" or (issecretvalue and issecretvalue(instanceID)) then return end
    if ns._Aura.clearStackInstance then ns._Aura.clearStackInstance(instanceID) end
    if estimate.instanceID == instanceID then
        estimate.echo, estimate.count, estimate.expires, estimate.instanceID = nil, 0, nil, nil
    end
end

function Echo.Sample()
    local probing = Echo.IsProbing and Echo.IsProbing()
    if not (Echo.IsEnabled() or probing) then return end
    local empty = true
    for spellID in pairs(echoes) do
        local count, instanceID, status = ns._Aura.readPlayerStacks(spellID)
        if probing then
            Echo.Trace("player " .. spellID, string.format("%s count=%s instance=%s",
                status, tostring(count), tostring(instanceID)))
        end
        Echo.Observe(spellID, count, instanceID)
        if status ~= "absent" then empty = false end
    end
    if empty then estimate.rule, estimate.echo, estimate.count, estimate.expires = Echo.GetRule(), nil, 0, nil end
end

local function readActiveSeal()
    local read = C_UnitAuras and C_UnitAuras.GetPlayerAuraBySpellID
    if not read then return end
    estimate.seal = nil
    for sealID, echoID in pairs(sealToEcho) do
        local ok, aura = pcall(read, sealID)
        if ok and public(aura) and type(aura) == "table"
            and not (issecrettable and issecrettable(aura)) then
            if estimate.seal and estimate.seal ~= echoID then estimate.seal = nil; return end
            estimate.seal = echoID
        end
    end
end

function Echo.HandleEvent(event, unitOrLevel, arg2, arg3, _, school)
    if event == "PLAYER_REGEN_DISABLED" then
        fightActive = true
        fightTrace = {}
        for key in pairs(lastTrace) do lastTrace[key] = nil end
    end
    if event == "PLAYER_LEVEL_UP" then level = unitOrLevel end
    if Echo.Trace and (event == "PLAYER_REGEN_DISABLED" or event == "PLAYER_REGEN_ENABLED") then
        Echo.Trace("combat", event == "PLAYER_REGEN_DISABLED" and "start" or "end")
    end
    if event == "PLAYER_REGEN_DISABLED" and Echo.IsProbing() then
        Echo.Trace("experimental status", ("%s seal=%s count=%s"):format(
            estimateStatus(), tostring(estimate.seal), tostring(estimate.count)))
    end
    if event == "PLAYER_ENTERING_WORLD" or event == "PLAYER_REGEN_ENABLED" then
        if event == "PLAYER_REGEN_ENABLED" then freezeFightTrace() end
        pending = nil
        if Echo.GetRule() and Echo.GetRule().echoExperimental then readActiveSeal() end
        Echo.Sample()
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" and unitOrLevel == "player" and public(arg3) then
        local echoID = sealToEcho[arg3]
        if (echoID or crusaderSeal[arg3]) and echoID ~= estimate.seal then
            estimate.seal = echoID
            Echo.Trace("experimental seal", ("%d -> %s"):format(arg3, tostring(echoID)))
            if pending and not (pending.done or pending.confirmed or pending.missed) then
                discardEstimate("seal changed during an unresolved swing")
            else
                pending = nil
            end
        end
    elseif event == "PLAYER_TARGET_CHANGED" or event == "GROUP_ROSTER_UPDATE" then
        if pending then discardEstimate("target or group changed") end
    elseif event == "PLAYER_SWING" then
        local mainHand = Enum and Enum.PlayerSwingType and Enum.PlayerSwingType.MainHand
        if Echo.IsProbing() then
            Echo.Trace("experimental swing", ("%s type=%s seal=%s"):format(
                estimateStatus(), traceValue(arg2), tostring(estimate.seal)))
        end
        -- Forever can omit swingType for a main-hand swing.
        if not Echo.CanEstimate() or not public(arg2) or (arg2 ~= nil and arg2 ~= mainHand)
            or not estimate.seal then return end
        if pending and not (pending.done or pending.confirmed or pending.missed) then
            discardEstimate("previous swing unconfirmed")
        end
        pending = { at = GetTime(), seal = estimate.seal }
    elseif event == "UNIT_COMBAT" and pending and Echo.CanEstimate() and public(unitOrLevel)
        and unitOrLevel == "target" and public(arg2) then
        local now = GetTime()
        if now - pending.at > hitWindow or pending.done or pending.missed then return end
        if Echo.IsProbing() then
            Echo.Trace("experimental hit", ("%s school=%s at +%.2fs"):format(arg2, traceValue(school), now - pending.at))
        end
        if arg2 == "WOUND" and public(school) and school == 1 then
            pending.hit = true
            matchHit(now)
        elseif arg2 == "MISS" or arg2 == "DODGE" or arg2 == "PARRY" then
            pending.missed = true
            if pending.echo then discardEstimate("miss and echo update coincided") end
        end
    end
end

local swingEvents = CreateFrame("Frame")
local unavailableEvents = {}
for _, event in ipairs({ "PLAYER_SWING", "UNIT_COMBAT", "PLAYER_TARGET_CHANGED", "GROUP_ROSTER_UPDATE" }) do
    if not pcall(swingEvents.RegisterEvent, swingEvents, event) then unavailableEvents[#unavailableEvents + 1] = event end
end
swingEvents:SetScript("OnEvent", function(_, event, ...)
    if #unavailableEvents > 0 then Echo.Trace("experimental unavailable events", table.concat(unavailableEvents, ", ")) end
    Echo.HandleEvent(event, ...)
end)
