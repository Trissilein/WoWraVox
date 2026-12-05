local _, ns = ...

local timing = { revision = 0, learningRevision = 0 }
ns.SpellTiming = timing

local observations, chargeStates, baseCooldowns = {}, {}, {}
local character, specialization, context, identifiedLoadout
local dirty, lastInstance, worldGeneration = false, nil, 0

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
    return type(value) == "number" and (not issecretvalue or not issecretvalue(value))
        and value > 0 and value <= 86400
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

local function savedCooldowns(create)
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
    if type(bucket) ~= "table" or bucket.context ~= context or type(bucket.cooldowns) ~= "table" then
        if not create then return nil end
        bucket = { context = context, cooldowns = {} }
        specs[specialization] = bucket
    end
    return bucket.cooldowns
end

function timing.InvalidateContext()
    local previous = context
    timing.RefreshContext()
    if context ~= previous then return end
    timing.ResetObservations()
    if not context or identifiedLoadout then return end
    local saved = savedCooldowns()
    if saved then
        for id in pairs(saved) do saved[id] = nil end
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

function timing.WorldEntered(instance, canReload, reload)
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
    if not (positiveTime(duration) and start > 0) then return end
    local previous = observations[spellID] or savedSample(spellID)
    if previous and previous.variable then return end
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
    if sample ~= previous and timing.IsLearning() then
        local saved = savedCooldowns(true)
        if saved then
            saved[spellID] = { duration = sample.duration, observedAt = sample.observedAt,
                stable = sample.stable, variable = sample.variable }
            dirty = true
        end
    end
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

function timing.Effect(rule, spellID, readable, learned)
    if ns.MarkerTimers then
        local duration, estimated = ns.MarkerTimers.DurationFor(rule, spellID, readable, learned)
        if duration then return duration, estimated end
    end
    local entry = ns.fixedSpellTimings and ns.fixedSpellTimings[spellID]
    return entry and entry.effect or nil, true
end
