local _, ns = ...

local timing = { revision = 0, learningRevision = 0 }
ns.SpellTiming = timing

local observations, chargeStates, baseCooldowns = {}, {}, {}
local character, specialization, context, identifiedLoadout
local dirty, lastInstance, worldGeneration = false, nil, 0
local sessionID, sessionKind, sessionStartedAt, sessionSerial, sessionCharacter
local MAX_METRIC_ENTRIES, MAX_METRIC_CYCLES = 32, 128

local function database(create)
    if type(WoWraVoxProfilesDB) ~= "table" then return nil end
    local db = WoWraVoxProfilesDB.spellLearning
    if type(db) == "table" then return db end
    if not create then return nil end
    db = {}
    WoWraVoxProfilesDB.spellLearning = db
    return db
end

function timing.GetLearningMode()
    local db = database()
    local mode = db and db.mode
    if mode == "on" or mode == "checkpoint" or mode == "off" then return mode end
end

function timing.SetLearningMode(mode)
    if mode ~= "on" and mode ~= "checkpoint" and mode ~= "off" then return end
    local db = database(true)
    if db and db.mode ~= mode then
        db.mode = mode
        if mode == "off" then db.paused = nil end
        worldGeneration = worldGeneration + 1
        timing.learningRevision = timing.learningRevision + 1
        if timing.onLearningStateChanged then timing.onLearningStateChanged() end
    end
end

function timing.GetLearningState()
    local mode = timing.GetLearningMode()
    if mode ~= "on" and mode ~= "checkpoint" then return "off" end
    return database().paused == true and "paused" or "active"
end

function timing.IsLearning()
    return timing.GetLearningState() == "active"
end

function timing.ToggleLearningPause()
    local state = timing.GetLearningState()
    if state == "off" then return false end
    database().paused = state == "active" or nil
    worldGeneration = worldGeneration + 1
    timing.learningRevision = timing.learningRevision + 1
    if timing.onLearningStateChanged then timing.onLearningStateChanged() end
    return true
end

local function positiveTime(value)
    if type(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge then return false end
    if issecretvalue then
        local ok, secret = pcall(issecretvalue, value)
        if not ok or secret then return false end
    end
    return value > 0 and value <= 86400
end

local function publicValue(value)
    if not issecretvalue then return true end
    local ok, secret = pcall(issecretvalue, value)
    return ok and not secret
end

local function publicNumber(value)
    return type(value) == "number" and publicValue(value)
        and value == value and value ~= math.huge and value ~= -math.huge
end

local function publicID(value)
    return publicNumber(value) and value > 0 and value == math.floor(value)
end

function timing.ResetObservations()
    observations, chargeStates, baseCooldowns = {}, {}, {}
    timing.revision = timing.revision + 1
end

function timing.RefreshContext()
    local guid = UnitGUID and UnitGUID("player")
    local spec = ns.Profiles and ns.Profiles.GetCurrentSpecialization and ns.Profiles.GetCurrentSpecialization() or 0
    local build = GetBuildInfo and select(2, GetBuildInfo())
    local level = UnitLevel and UnitLevel("player") or 0
    local loadout
    if C_ClassTalents and C_ClassTalents.GetActiveConfigID then
        local configID = C_ClassTalents.GetActiveConfigID()
        if configID and C_Traits and C_Traits.GenerateImportString then
            local ok, value = pcall(C_Traits.GenerateImportString, configID)
            if ok and type(value) == "string" and value ~= "" then loadout = value end
        end
        -- Avoid sharing saved measurements across loadouts whose active ranks cannot be identified.
        if configID and not loadout then build = nil end
    end
    local group = GetActiveTalentGroup and GetActiveTalentGroup() or 0
    local environment = (lastInstance == "arena" or lastInstance == "pvp") and "pvp" or "pve"
    spec = spec .. ":" .. environment
    local key = build and table.concat({ build, level, loadout or group }, ":")
    if character == guid and specialization == spec and context == key then return end
    timing.ResetObservations()
    character, specialization, context = guid, spec, key
    identifiedLoadout = loadout ~= nil
end

local function savedContextBucket(create)
    if type(character) ~= "string" or not context then return nil end
    local db = database(create)
    if not db then return nil end
    if type(db.characters) ~= "table" then
        if not create then return nil end
        db.characters = {}
    end
    local specs = db.characters[character]
    if type(specs) ~= "table" then
        if not create then return nil end
        specs = {}
        db.characters[character] = specs
    end
    local bucket = specs[specialization]
    if type(bucket) ~= "table" or bucket.context ~= context then
        if not create then return nil end
        bucket = { context = context, cooldowns = {} }
        specs[specialization] = bucket
    end
    if type(bucket.cooldowns) ~= "table" then
        if not create then return bucket end
        bucket.cooldowns = {}
    end
    return bucket
end

local function savedCooldowns(create)
    local bucket = savedContextBucket(create)
    return bucket and bucket.cooldowns
end

local function savedAuraLearning(create)
    local bucket = savedContextBucket(create)
    if not bucket then return nil end
    if type(bucket.auraLearning) ~= "table" then
        if not create then return nil end
        bucket.auraLearning = {}
    end
    return bucket.auraLearning
end

local function safeStats(create)
    local db = database(create)
    if not db then return nil end
    if type(db.stats) ~= "table" then
        if not create then return nil end
        db.stats = {}
    end
    if type(sessionCharacter) ~= "string" or sessionCharacter == "" then return nil end
    local stats = db.stats
    if type(stats.characters) ~= "table" then
        if not create then return nil end
        stats.characters = {}
        stats.characterOrder = {}
    end
    local report = stats.characters[sessionCharacter]
    if type(report) ~= "table" then
        if not create then return nil end
        report = {}
        stats.characters[sessionCharacter] = report
        stats.characterOrder = type(stats.characterOrder) == "table" and stats.characterOrder or {}
        stats.characterOrder[#stats.characterOrder + 1] = sessionCharacter
        if #stats.characterOrder > 8 then
            stats.characters[table.remove(stats.characterOrder, 1)] = nil
        end
    end
    return report
end

local function sessionNow()
    if type(GetServerTime) == "function" then
        local ok, value = pcall(GetServerTime)
        if ok and publicNumber(value) then return value end
    end
    if type(time) == "function" then return time() end
    return type(GetTime) == "function" and GetTime() or 0
end

local function beginSession(isInitialLogin, isReloadingUI)
    local guid = UnitGUID and UnitGUID("player")
    if not (publicValue(guid) and type(guid) == "string" and guid ~= "") then guid = nil end
    local sameCharacter = guid == nil or guid == sessionCharacter
    if sessionID and sameCharacter and isInitialLogin ~= true then return end

    if guid then sessionCharacter = guid end
    if isReloadingUI == true and isInitialLogin ~= true then
        local stats = safeStats(false)
        local saved = stats and stats.current
        if saved and saved.character == sessionCharacter and type(saved.id) == "string" and saved.id ~= "" then
            sessionID, sessionKind = saved.id, saved.kind or "UI reload"
            sessionStartedAt = publicNumber(saved.startedAt) and saved.startedAt or sessionNow()
            return
        end
    end

    sessionSerial = (sessionSerial or 0) + 1
    sessionStartedAt = sessionNow()
    sessionKind = isInitialLogin == true and "Game login"
        or isReloadingUI == true and "UI reload" or "UI load"
    sessionID = table.concat({ tostring(sessionStartedAt), tostring(GetTime and GetTime() or 0), tostring(sessionSerial) }, ":")
    local stats = timing.IsLearning() and safeStats(true)
    if stats and type(stats.current) == "table" and stats.current.id ~= sessionID then
        stats.last, stats.current = stats.current, nil
    end
end

local function emptySession()
    return {
        id = sessionID, kind = sessionKind or "UI load", character = sessionCharacter,
        startedAt = sessionStartedAt or sessionNow(),
        counts = { new = 0, confirmed = 0, variable = 0, fallbackUses = 0, verified = 0, corrected = 0 },
        entries = {}, cycles = {}, cycleOrder = {},
    }
end

local function currentStats(create)
    if not timing.IsLearning() then return nil end
    beginSession()
    local stats = safeStats(create)
    if not stats then return nil end
    if type(stats.current) ~= "table" or stats.current.id ~= sessionID then
        if type(stats.current) == "table" then stats.last = stats.current end
        stats.current = emptySession()
    end
    local current = stats.current
    if type(current.counts) ~= "table" then current.counts = emptySession().counts end
    if type(current.entries) ~= "table" then current.entries = {} end
    if type(current.cycles) ~= "table" then current.cycles = {} end
    if type(current.cycleOrder) ~= "table" then current.cycleOrder = {} end
    return current
end

local function metricEntry(session, spellID, kind)
    local key = tostring(kind) .. ":" .. tostring(spellID)
    for _, entry in ipairs(session.entries) do
        if entry.key == key then return entry end
    end
    local name
    if C_Spell and type(C_Spell.GetSpellName) == "function" then
        local ok, value = pcall(C_Spell.GetSpellName, spellID)
        if ok and type(value) == "string" and publicValue(value) and value ~= "" then
            name = value
        end
    end
    local entry = {
        key = key, spellID = spellID, name = name or ("Spell " .. tostring(spellID)),
        kind = kind, state = "used", samples = 0, uses = 0, verified = 0, corrected = 0,
    }
    if #session.entries >= MAX_METRIC_ENTRIES then table.remove(session.entries, 1) end
    session.entries[#session.entries + 1] = entry
    return entry
end

function timing.RecordLearning(spellID, kind, state, duration, samples, isNew)
    if not timing.IsLearning() or not publicID(spellID) or not positiveTime(duration) then return false end
    if state ~= "new" and state ~= "confirmed" and state ~= "variable" then return false end
    local session = currentStats(true)
    if not session then return false end
    local entry = metricEntry(session, spellID, kind)
    if isNew == true and not entry.countedNew then
        entry.countedNew = true
        session.counts.new = session.counts.new + 1
    end
    if state == "confirmed" and not entry.countedConfirmed then
        entry.countedConfirmed = true
        session.counts.confirmed = session.counts.confirmed + 1
    elseif state == "variable" and not entry.countedVariable then
        entry.countedVariable = true
        session.counts.variable = session.counts.variable + 1
    end
    entry.state, entry.duration, entry.samples = state, duration, tonumber(samples) or entry.samples
    return true
end

function timing.RecordFallbackUse(cycleID, spellID, kind, source, duration)
    if not timing.IsLearning() or type(cycleID) ~= "string" or cycleID == "" or #cycleID > 160
        or not publicID(spellID) or not positiveTime(duration) then return false end
    local session = currentStats(true)
    if not session or session.cycles[cycleID] then return false end
    session.cycles[cycleID] = true
    session.cycleOrder[#session.cycleOrder + 1] = cycleID
    if #session.cycleOrder > MAX_METRIC_CYCLES then
        session.cycles[table.remove(session.cycleOrder, 1)] = nil
    end
    local entry = metricEntry(session, spellID, kind)
    entry.uses, entry.source, entry.duration = (entry.uses or 0) + 1, source, duration
    session.counts.fallbackUses = session.counts.fallbackUses + 1
    return true
end

function timing.CompareFallbackPrediction(spellID, kind, expected, actual)
    if not timing.IsLearning() or not (publicID(spellID) and positiveTime(expected) and positiveTime(actual)) then return nil end
    local session = currentStats(true)
    if not session then return nil end
    local entry = metricEntry(session, spellID, kind)
    local state = math.abs(expected - actual) <= 0.05 and "verified" or "corrected"
    if state == "verified" then
        session.counts.verified = session.counts.verified + 1
        entry.verified = (entry.verified or 0) + 1
    else
        session.counts.corrected = session.counts.corrected + 1
        entry.corrected = (entry.corrected or 0) + 1
    end
    entry.predictedDuration, entry.readableDuration, entry.lastPrediction = expected, actual, state
    return state
end

function timing.GetSessionStats()
    local stats = safeStats(false)
    local current = stats and stats.current
    local last = stats and stats.last
    if sessionID and current and current.id ~= sessionID then last = current; current = nil end
    if not current then
        current = emptySession()
        current.cycles, current.cycleOrder = nil, nil
    end
    return current, last
end

local function auraIDs(spellID, relatedID)
    local ids, seen = {}, {}
    local function add(id)
        if publicID(id) and not seen[id] then
            seen[id] = true
            ids[#ids + 1] = id
        else
            return
        end
        if ns.SpellRanks and ns.SpellRanks.FamilyOf then
            local family = ns.SpellRanks.FamilyOf(id)
            for _, member in ipairs(family or {}) do
                if publicID(member) and not seen[member] then
                    seen[member] = true
                    ids[#ids + 1] = member
                end
            end
        end
    end
    add(spellID)
    if relatedID ~= nil then add(relatedID) end
    return ids
end

function timing.AuraDurationStatus(spellID, relatedID)
    local learned = savedAuraLearning(false)
    if not learned then return nil, false, false end
    local duration, conflict, pending
    for _, id in ipairs(auraIDs(spellID, relatedID)) do
        local entry = learned[id]
        if type(entry) == "table" then
            if entry.state == "variable" then conflict = true end
            if entry.state == "pending" then pending = true end
            if entry.state == "confirmed" and positiveTime(entry.duration) then
                if duration and math.abs(duration - entry.duration) > 0.05 then conflict = true
                else duration = entry.duration end
            end
        end
    end
    if conflict then return nil, true, pending end
    return duration, false, pending
end

function timing.ObserveAuraDuration(spellID, duration, expiration, instanceID, sourceUnit)
    if not timing.IsLearning() or not publicValue(sourceUnit) or sourceUnit ~= "player"
        or not (publicID(spellID) and positiveTime(duration) and publicNumber(expiration) and publicID(instanceID)) then return false end
    local now = type(GetTime) == "function" and GetTime() or 0
    if expiration <= now or expiration - duration < 0 then return false end
    local learned = savedAuraLearning(true)
    if not learned then return false end
    local entry = learned[spellID]
    if type(entry) == "table" and entry.state == "variable" then return "variable" end
    if type(entry) ~= "table" or not positiveTime(entry.duration) then
        learned[spellID] = { state = "pending", duration = duration, instanceID = instanceID, expiration = expiration }
        timing.RecordLearning(spellID, "aura", "new", duration, 1, true)
        dirty = true
        return "pending"
    end
    if math.abs(entry.duration - duration) > 0.05 then
        local samples = entry.state == "confirmed" and 3 or 2
        learned[spellID] = { state = "variable" }
        timing.RecordLearning(spellID, "aura", "variable", duration, samples)
    elseif entry.state == "confirmed" then
        return "confirmed"
    elseif entry.instanceID == instanceID
        or (publicNumber(entry.expiration) and math.abs(entry.expiration - expiration) <= 0.05) then
        return false
    else
        learned[spellID] = { state = "confirmed", duration = duration }
        timing.RecordLearning(spellID, "aura", "confirmed", duration, 2)
    end
    dirty = true
    return learned[spellID].state
end

function timing.InvalidateContext()
    local previous = context
    timing.RefreshContext()
    if context ~= previous then return end
    timing.ResetObservations()
    if not context or identifiedLoadout then return end
    local bucket = savedContextBucket()
    if bucket then
        for id in pairs(bucket.cooldowns or {}) do bucket.cooldowns[id] = nil end
        bucket.auraLearning = nil
        if timing.IsLearning() then dirty = true end
    end
end

local function savedSample(spellID)
    local saved = savedCooldowns()
    local sample = saved and saved[spellID]
    if type(sample) ~= "table" or not positiveTime(sample.duration) then return nil end
    return sample
end

function timing.LearnEffect(spellID, duration, learned)
    if not timing.IsLearning() or type(learned) ~= "table" or not positiveTime(duration) then return end
    local before = learned[spellID]
    if ns.MarkerTimers.Learn(learned, spellID, duration) and learned[spellID] ~= before then dirty = true end
end

function timing.WorldEntered(instance, canReload, reload, isInitialLogin, isReloadingUI)
    beginSession(isInitialLogin, isReloadingUI)
    local exitedDungeon = lastInstance == "party" and instance == "none"
    lastInstance = instance
    worldGeneration = worldGeneration + 1
    if not exitedDungeon or not dirty or not timing.IsLearning() or timing.GetLearningMode() ~= "checkpoint" then return end
    local generation = worldGeneration
    local function checkpoint(attempt)
        if generation ~= worldGeneration or timing.GetLearningMode() ~= "checkpoint" then return end
        if not canReload() then
            if attempt < 6 then C_Timer.After(5, function() checkpoint(attempt + 1) end) end
            return
        end
        if reload then reload() end
    end
    C_Timer.After(5, function() checkpoint(1) end)
end

function timing.UsesCharges(spellID, readable)
    if readable ~= nil then chargeStates[spellID] = readable end
    return chargeStates[spellID]
end

function timing.ObserveCooldown(spellID, start, duration, variable)
    if not (positiveTime(duration) and publicNumber(start) and start > 0) then return end
    local previous = observations[spellID] or savedSample(spellID)
    if previous and previous.variable then return true end
    local observedAt = GetServerTime and math.floor(GetServerTime() - GetTime() + start + 0.5)
    local sample = previous
    if variable or (sample and math.abs(sample.duration - duration) > 0.05) then
        sample = { duration = duration, variable = true }
    elseif not sample then
        sample = { start = start, duration = duration, observedAt = observedAt }
    elseif not sample.stable and ((sample.start and start > sample.start + 0.05)
        or (not sample.start and observedAt and type(sample.observedAt) == "number" and observedAt > sample.observedAt + 1)) then
        sample = { start = start, duration = duration, observedAt = observedAt, stable = true }
    end
    observations[spellID] = sample
    if sample ~= previous then
        local state = sample.variable and "variable" or sample.stable and "confirmed" or "new"
        timing.RecordLearning(spellID, "cooldown", state, sample.duration, sample.stable and 2 or 1,
            previous == nil)
    end
    if sample ~= previous and timing.IsLearning() then
        local saved = savedCooldowns(true)
        if saved then
            saved[spellID] = { duration = sample.duration, observedAt = sample.observedAt,
                stable = sample.stable, variable = sample.variable }
            dirty = true
        end
    end
    return sample.variable == true
end

function timing.Cooldown(rule, spellID, usesCharges)
    if usesCharges == true then return nil end
    local override = rule.durationOverride
    if positiveTime(override) then return override, "override" end
    local persisted = savedSample(spellID)
    local sample = observations[spellID] or persisted
    if sample and sample.variable then return nil end
    if sample and sample.stable and (usesCharges == false or sample == persisted) then return sample.duration, "observed" end
    local entry = ns.fixedSpellTimings and ns.fixedSpellTimings[spellID]
    if entry and entry.cooldown and (not sample or math.abs(sample.duration - entry.cooldown) <= 0.05) then
        return entry.cooldown, "fixed"
    end
    if usesCharges ~= false then return nil end
    if baseCooldowns[spellID] == nil and type(GetSpellBaseCooldown) == "function" then
        local ok, milliseconds = pcall(GetSpellBaseCooldown, spellID)
        if ok and type(milliseconds) == "number" and (not issecretvalue or not issecretvalue(milliseconds)) then
            local seconds = milliseconds / 1000
            baseCooldowns[spellID] = positiveTime(seconds) and seconds or false
        end
    end
    local base = baseCooldowns[spellID]
    if base and (not sample or math.abs(sample.duration - base) <= 0.05) then return base, "base" end
end

function timing.Effect(rule, spellID, readable, learned, relatedID)
    if positiveTime(readable) then return readable, false, "readable" end
    local override = rule and tonumber(rule.durationOverride)
    if positiveTime(override) then return override, true, "override" end
    local adaptive, blocked, pending = timing.AuraDurationStatus(spellID, relatedID)
    if adaptive then return adaptive, true, "adaptive" end
    if blocked then return nil, true, "conflict" end
    if not pending and ns.MarkerTimers then
        local duration = ns.MarkerTimers.DurationFor(rule, spellID, nil, learned)
        if duration then return duration, true, "legacy" end
    end
    local entry = ns.fixedSpellTimings and ns.fixedSpellTimings[spellID]
    return entry and entry.effect or nil, true, entry and entry.effect and "fixed" or nil
end
