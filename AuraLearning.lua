local _, ns = ...

local Learner = {}
ns.AuraLearning = Learner

local MAX_SPELLS = 2048
local MAX_EVENTS = 600
local MAX_AURA_INDEX = 255
local instanceToSpell = {}
local snapshotQueued
local sessionStartedAt

local function isSecret(value)
    if type(issecretvalue) ~= "function" then return false end
    local ok, secret = pcall(issecretvalue, value)
    return not ok or secret == true
end

local function isSecretTable(value)
    if type(issecrettable) ~= "function" then return false end
    local ok, secret = pcall(issecrettable, value)
    return not ok or secret == true
end

local function publicID(value)
    return not isSecret(value) and type(value) == "number" and value > 0
        and value == value and value ~= math.huge and value ~= -math.huge
        and value == math.floor(value) and value or nil
end

local function publicScalar(value)
    if isSecret(value) then return nil end
    local kind = type(value)
    if kind == "string" or kind == "boolean" then return value end
    if kind == "number" and value == value and value ~= math.huge and value ~= -math.huge then return value end
end

local function rawIndex(object, key) return object[key] end

local function readField(object, key)
    if type(object) ~= "table" or isSecretTable(object) then return nil, "secret" end
    local ok, value = pcall(rawIndex, object, key)
    if not ok then return nil, "error" end
    if isSecret(value) then return nil, "secret" end
    if value == nil then return nil, "missing" end
    if type(value) == "table" then
        if isSecretTable(value) then return nil, "secret" end
        return value, "readable"
    end
    return publicScalar(value), "readable"
end

local function timestamp()
    return type(date) == "function" and date("%Y-%m-%d %H:%M:%S") or "?"
end

local function inCombat()
    if type(InCombatLockdown) ~= "function" then return false end
    local ok, value = pcall(InCombatLockdown)
    return ok and value == true
end

local function ensureDB()
    if type(WoWraVoxProfilesDB) ~= "table" then return nil end
    local db = WoWraVoxProfilesDB.auraLearning
    if type(db) ~= "table" or db.schema ~= 1 then
        db = {
            schema = 1,
            enabled = true,
            spells = {},
            events = {},
            totals = {},
            spellCount = 0,
            droppedSpellIDs = 0,
            startedAt = timestamp(),
        }
        WoWraVoxProfilesDB.auraLearning = db
    end
    if type(db.enabled) ~= "boolean" then db.enabled = true end
    if type(db.spells) ~= "table" then db.spells = {}; db.spellCount = 0 end
    if type(db.events) ~= "table" then db.events = {} end
    if type(db.totals) ~= "table" then db.totals = {} end
    db.spellCount = tonumber(db.spellCount) or 0
    db.droppedSpellIDs = tonumber(db.droppedSpellIDs) or 0
    return db
end

local function enabledDB()
    local db = ensureDB()
    return db and db.enabled and db or nil
end

local function bump(bucket, key)
    bucket[key] = (tonumber(bucket[key]) or 0) + 1
end

local function phase()
    return inCombat() and "combat" or "outOfCombat"
end

local function eventRow(event, spellID, state, source, details)
    local db = enabledDB()
    if not db then return end
    local now = type(GetTime) == "function" and GetTime() or 0
    local row = {
        at = timestamp(),
        session = db.session or 0,
        elapsed = sessionStartedAt and math.floor((now - sessionStartedAt) * 10 + 0.5) / 10 or 0,
        combat = inCombat(),
        event = event,
        state = state,
        source = source,
    }
    if publicID(spellID) then row.spellID = spellID end
    for key, value in pairs(type(details) == "table" and details or {}) do
        local safe = publicScalar(value)
        if safe ~= nil then row[key] = safe end
    end
    db.events[#db.events + 1] = row
    if #db.events > MAX_EVENTS then table.remove(db.events, 1) end
    db.lastUpdated = row.at
    bump(db.totals, event)
    return db
end

local function spellRecord(spellID, aura)
    local db = enabledDB()
    if not db or not publicID(spellID) then return nil end
    local record = db.spells[spellID]
    if record then return record end
    if db.spellCount >= MAX_SPELLS then
        local oldestID, oldestTime
        for id, candidate in pairs(db.spells) do
            local seen = type(candidate) == "table" and (candidate.lastSeen or candidate.firstSeen) or ""
            if type(seen) ~= "string" then seen = "" end
            if oldestTime == nil or seen < oldestTime then oldestID, oldestTime = id, seen end
        end
        if oldestID then
            db.spells[oldestID] = nil
            db.droppedSpellIDs = db.droppedSpellIDs + 1
            db.spellCount = db.spellCount - 1
        else
            db.droppedSpellIDs = db.droppedSpellIDs + 1
            return nil
        end
    end
    record = {
        spellID = spellID,
        firstSeen = timestamp(),
        byPhase = {},
        byEvent = {},
        fields = {},
        cdm = { active = 0, inactive = 0, candidates = 0, stacksReadable = 0, stacksUnknown = 0 },
    }
    local name = aura and readField(aura, "name")
    if type(name) ~= "string" and C_Spell and type(C_Spell.GetSpellInfo) == "function" then
        local ok, info = pcall(C_Spell.GetSpellInfo, spellID)
        if ok and type(info) == "table" and not isSecretTable(info) then name = readField(info, "name") end
    end
    if type(name) == "string" then record.name = name end
    local icon = aura and readField(aura, "icon")
    if type(icon) == "number" then record.icon = icon end
    if ns._Aura and type(ns._Aura.auraSecrecy) == "function" then
        local ok, secrecy = pcall(ns._Aura.auraSecrecy, spellID)
        if ok and type(secrecy) == "string" then record.secrecy = secrecy end
    end
    db.spells[spellID] = record
    db.spellCount = db.spellCount + 1
    return record
end

local function observe(spellID, event, source, state, aura, instanceID, details)
    spellID = publicID(spellID)
    if not spellID then
        eventRow(event .. "-unresolved", nil, state, source, details)
        return
    end
    local record = spellRecord(spellID, aura)
    if not record then
        eventRow(event, spellID, "spell-cap", source, details)
        return
    end
    local currentPhase = phase()
    record.lastSeen = timestamp()
    bump(record.byPhase, currentPhase .. ":" .. source)
    bump(record.byEvent, event)
    if aura then
        for _, key in ipairs({ "applications", "duration", "expirationTime", "isHelpful", "isHarmful" }) do
            local value, status = readField(aura, key)
            local field = record.fields[key] or { readable = 0, secret = 0, missing = 0, errors = 0 }
            record.fields[key] = field
            if status == "readable" and value ~= nil then
                field.readable = field.readable + 1
                if key == "expirationTime" and type(value) == "number" then
                    field.last = value > 0
                else
                    field.last = value
                end
                if key == "applications" and type(value) == "number" then
                    field.max = math.max(tonumber(field.max) or value, value)
                    details = details or {}
                    details.stacks = value
                end
                if key == "duration" and type(value) == "number" then
                    field.max = math.max(tonumber(field.max) or value, value)
                    details = details or {}
                    details.duration = value
                end
                if key == "expirationTime" and type(value) == "number" then
                    details = details or {}
                    details.expires = value > 0
                end
            elseif status == "secret" then
                field.secret = field.secret + 1
            elseif status == "error" then
                field.errors = field.errors + 1
            else
                field.missing = field.missing + 1
            end
        end
        instanceID = publicID(instanceID) or publicID(select(1, readField(aura, "auraInstanceID")))
        if instanceID then instanceToSpell[instanceID] = spellID end
    end
    eventRow(event, spellID, state, source, details)
end

function Learner.IsEnabled()
    local db = ensureDB()
    return db ~= nil and db.enabled == true
end

function Learner.ObserveAura(aura, event, source, instanceID)
    if not enabledDB() then return end
    if type(aura) ~= "table" or isSecretTable(aura) or isSecret(aura) then
        eventRow(event .. "-payload-unreadable", nil, "unknown", source)
        return
    end
    local spellID = publicID(select(1, readField(aura, "spellId")))
    observe(spellID, event, source or "UNIT_AURA", spellID and "api-present" or "spell-id-unreadable",
        aura, instanceID)
end

function Learner.ObserveRemoved(instanceID, source)
    if not enabledDB() then return end
    instanceID = publicID(instanceID)
    if not instanceID then
        eventRow("unit-aura-removed-unresolved", nil, "unknown", source or "UNIT_AURA")
        return
    end
    local spellID = instanceToSpell[instanceID]
    if spellID then
        observe(spellID, "unit-aura-removed", source or "UNIT_AURA", "removed")
        instanceToSpell[instanceID] = nil
    else
        eventRow("unit-aura-removed-unresolved", nil, "instance-unmapped", source or "UNIT_AURA")
    end
end

function Learner.ObserveUnknownUpdate(event, source)
    if not enabledDB() then return end
    eventRow(event, nil, "payload-unreadable", source or "UNIT_AURA")
end

function Learner.ObserveCast(spellID)
    if not enabledDB() then return end
    observe(publicID(spellID), "player-cast", "UNIT_SPELLCAST_SUCCEEDED", "cast")
end

function Learner.ObserveCooldownManager(spellIDs, active, source, auraSpellID, instanceID)
    if not enabledDB() then return end
    local exactID = publicID(auraSpellID)
    local unique, candidates = {}, {}
    if type(spellIDs) == "table" and not isSecretTable(spellIDs) then
        for _, value in ipairs(spellIDs) do
            local id = publicID(value)
            if id and not unique[id] then unique[id] = true; candidates[#candidates + 1] = id end
        end
    end
    if not exactID and #candidates == 1 then exactID = candidates[1] end
    local state = active == true and "active" or active == false and "inactive" or "unknown"
    if exactID then
        local record = spellRecord(exactID)
        if record then
            record.cdm[state] = (tonumber(record.cdm[state]) or 0) + 1
            record.lastSeen = timestamp()
        end
        eventRow("cooldown-manager-" .. state, exactID, state, source or "CDM",
            { instanceKnown = publicID(instanceID) ~= nil })
        return
    end
    for _, id in ipairs(candidates) do
        local record = spellRecord(id)
        if record then
            record.cdm.candidates = record.cdm.candidates + 1
            record.lastSeen = timestamp()
        end
    end
    local joined = #candidates > 0 and table.concat(candidates, "/") or "?"
    eventRow("cooldown-manager-candidate-" .. state, nil, joined, source or "CDM",
        { candidateCount = #candidates })
end

function Learner.ObserveCDMStacks(spellID, count, countSource, instanceID)
    if not enabledDB() then return end
    spellID = publicID(spellID)
    local record = spellID and spellRecord(spellID)
    local safeCount = publicScalar(count)
    local countStatus = type(safeCount) == "number" and "readable" or "unknown"
    if record then
        local key = countStatus == "readable" and "stacksReadable" or "stacksUnknown"
        record.cdm[key] = record.cdm[key] + 1
        if countStatus == "readable" then
            record.cdm.lastStacks = safeCount
            record.cdm.maxStacks = math.max(tonumber(record.cdm.maxStacks) or safeCount, safeCount)
            record.cdm.lastStackSource = countSource
        end
        record.lastSeen = timestamp()
    end
    eventRow("cooldown-manager-stacks", spellID, countStatus, "CDM-icon",
        { stacks = countStatus == "readable" and safeCount or nil, stackSource = countSource,
            instanceKnown = publicID(instanceID) ~= nil })
end

function Learner.BeginAuraUpdate(update)
    local db = enabledDB()
    if type(update) ~= "table" or isSecretTable(update) or isSecret(update) then
        if db then Learner.ObserveUnknownUpdate("unit-aura-payload-unreadable", "UNIT_AURA") end
        return false
    end
    local fullUpdate = select(1, readField(update, "isFullUpdate"))
    if fullUpdate == true then
        if db then
            eventRow("unit-aura-full-update", nil, "snapshot-requested", "UNIT_AURA")
            if not inCombat() then Learner.RequestSnapshot() end
        end
        return true
    end
    return false
end

local function scanAuras(filter)
    local api = C_UnitAuras
    if not (api and type(api.GetAuraDataByIndex) == "function") then
        eventRow("aura-snapshot-api-unavailable", nil, filter, "GetAuraDataByIndex")
        return
    end
    for index = 1, MAX_AURA_INDEX do
        local ok, aura = pcall(api.GetAuraDataByIndex, "player", index, filter)
        if not ok then
            eventRow("aura-snapshot-query-failed", nil, filter, "GetAuraDataByIndex", { index = index })
            return
        end
        if aura == nil then return end
        Learner.ObserveAura(aura, "unit-aura-snapshot", "GetAuraDataByIndex")
    end
    eventRow("aura-snapshot-limit-reached", nil, filter, "GetAuraDataByIndex", { limit = MAX_AURA_INDEX })
end

function Learner.RequestSnapshot()
    if not enabledDB() or snapshotQueued then return end
    snapshotQueued = true
    local function run()
        snapshotQueued = nil
        if not Learner.IsEnabled() then return end
        if inCombat() then return end
        scanAuras("HELPFUL")
        scanAuras("HARMFUL")
    end
    if C_Timer and type(C_Timer.After) == "function" then C_Timer.After(0.5, run) else run() end
end

function Learner.HandleEvent(event, ...)
    local db = ensureDB()
    if not db then return end
    if not db.enabled then return end
    if event == "PLAYER_LOGIN" then
        db.session = (tonumber(db.session) or 0) + 1
        db.sessionStartedAt = timestamp()
        sessionStartedAt = type(GetTime) == "function" and GetTime() or 0
        eventRow("session-start", nil, "passive-learning", "WoWraVox")
        Learner.RequestSnapshot()
    elseif event == "PLAYER_ENTERING_WORLD" then
        Learner.RequestSnapshot()
    elseif event == "PLAYER_REGEN_DISABLED" then
        eventRow("combat-start", nil, "in-combat", "PLAYER_REGEN_DISABLED")
    elseif event == "PLAYER_REGEN_ENABLED" then
        eventRow("combat-end", nil, "out-of-combat", "PLAYER_REGEN_ENABLED")
        Learner.RequestSnapshot()
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        local unit, _, spellID = ...
        if unit == "player" then Learner.ObserveCast(spellID) end
    end
end

SLASH_WOWRAVOXLEARN1 = "/wvlearn"
SlashCmdList.WOWRAVOXLEARN = function(message)
    local command = type(message) == "string" and message:match("^%s*(%S*)%s*$") or "status"
    local db = ensureDB()
    if not db then return end
    if command == "on" or command == "start" then
        db.enabled = true
        Learner.RequestSnapshot()
    elseif command == "off" or command == "stop" then
        db.enabled = false
    end
    local german = GetLocale and GetLocale() == "deDE"
    local verb = db.enabled and (german and "AN" or "ON") or (german and "AUS" or "OFF")
    local text = german
        and string.format("Aura-Lernsammler %s · %d Spell-IDs · %d letzte Ereignisse · WoWraVoxProfilesDB.auraLearning",
            verb, db.spellCount or 0, #db.events)
        or string.format("Aura learner %s · %d spell IDs · %d recent events · WoWraVoxProfilesDB.auraLearning",
            verb, db.spellCount or 0, #db.events)
    if DEFAULT_CHAT_FRAME then DEFAULT_CHAT_FRAME:AddMessage("WoWraVox: " .. text) end
end
