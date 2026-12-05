local _, ns = ...

local timing = { revision = 0 }
ns.SpellTiming = timing

local observations, chargeStates, baseCooldowns = {}, {}, {}

local function positiveTime(value)
    return type(value) == "number" and (not issecretvalue or not issecretvalue(value))
        and value > 0 and value <= 86400
end

function timing.ResetObservations()
    observations, chargeStates, baseCooldowns = {}, {}, {}
    timing.revision = timing.revision + 1
end

function timing.UsesCharges(spellID, readable)
    if readable ~= nil then chargeStates[spellID] = readable end
    return chargeStates[spellID]
end

function timing.ObserveCooldown(spellID, start, duration, variable)
    if not (positiveTime(duration) and start > 0) then return end
    local sample = observations[spellID]
    if variable or (sample and math.abs(sample.duration - duration) > 0.05) then
        observations[spellID] = { duration = duration, variable = true }
    elseif not sample then
        observations[spellID] = { start = start, duration = duration }
    elseif not sample.variable and start > sample.start + 0.05 then
        sample.start, sample.stable = start, true
    end
end

function timing.Cooldown(rule, spellID, usesCharges)
    if usesCharges == true then return nil end
    local override = rule.durationOverride
    if positiveTime(override) then return override, "override" end
    local sample = observations[spellID]
    if sample and sample.variable then return nil end
    if sample and sample.stable and usesCharges == false then return sample.duration, "observed" end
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
