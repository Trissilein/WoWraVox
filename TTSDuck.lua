-- Optional: lowers the game sounds (effects, ambience, music) while WoWraVox speaks, so the text-to-speech stands out.
-- The speech has its own fixed loudness (WoW gives no gain above 100), so lowering the rest is the only way to make it
-- louder in comparison. NPC dialog (Sound_DialogVolume) is deliberately NOT lowered: the speech very likely plays on
-- that channel, and lowering it made the speech itself and NPC voices quiet (live report 2026-11-29). Off by default
-- (settings.duckGameSounds). The original volumes are written to WoWraVoxProfilesDB.duckSaved before anything is
-- lowered and restored when the speech ends, after a safety timeout, on logout and on the next login, so a crash can
-- never leave the game quiet. Begin and Restore are logged (stream "debug", category TTS-DUCK) when debug logging is on.
local _, ns = ...

local Duck = {}
ns.TTSDuck = Duck

Duck.AMOUNT = 0.5      -- default when the setting duckPercent (options slider, 5..90 in steps of 5) is missing
Duck.MAX_SECONDS = 12  -- the volumes always come back after this, whatever the engine reports
Duck.TAIL = 0.3        -- seconds to wait after the last utterance ends (back-to-back messages stay ducked)
Duck.LEAD = 0          -- default timing in seconds (setting duckLead, -0.2 .. 0): lower and speak in the same moment
Duck.CVARS = { "Sound_SFXVolume", "Sound_AmbienceVolume", "Sound_MusicVolume" }

local pending, ducked, token = 0, false, 0

local function log(text)
    -- t= is GetTime() like the TTS-CALL lines, so the lead before a spoken node can be read off the log in milliseconds
    if ns.AuraSoundFallback and ns.AuraSoundFallback.Log then
        ns.AuraSoundFallback.Log("TTS-DUCK", (GetTime and string.format("t=%.3f ", GetTime()) or "") .. text)
    end
end

local function enabled()
    local db = WoWraVoxDB
    return type(db) == "table" and type(db.settings) == "table" and db.settings.duckGameSounds == true
end

-- How much quieter, 0.05 .. 0.90: the slider setting (steps of 5 %), else the default.
local function amount()
    local db = WoWraVoxDB
    local percent = type(db) == "table" and type(db.settings) == "table" and tonumber(db.settings.duckPercent)
    if not percent then return Duck.AMOUNT end
    return math.max(5, math.min(90, math.floor(percent / 5 + 0.5) * 5)) / 100
end

local function store()
    return type(WoWraVoxProfilesDB) == "table" and WoWraVoxProfilesDB or nil
end

local function readVolume(name)
    local ok, value = pcall(GetCVar, name)
    if ok and tonumber(value) then return value end
    return nil
end

-- Keep each original until the game reports it restored.
function Duck.Restore(reason, retry)
    pending, ducked = 0, false
    token = token + 1
    local root = store()
    local original = root and root.duckSaved
    if type(original) ~= "table" then return end

    local restored, outstanding = {}, {}
    for name, value in pairs(original) do
        pcall(SetCVar, name, value)
        local expected, current = tonumber(value), tonumber(readVolume(name))
        local label = name:gsub("^Sound_", ""):gsub("Volume$", "") .. "=" .. tostring(value)
        -- WoW stores volume CVars as floats, so accept their round-trip precision.
        if expected and current and math.abs(current - expected) <= math.abs(expected) * 1e-6 then
            original[name] = nil
            restored[#restored + 1] = label
        else
            outstanding[#outstanding + 1] = label
        end
    end
    reason = tostring(reason or "manual")
    if #restored > 0 then
        table.sort(restored)
        log("restored (" .. reason .. ") " .. table.concat(restored, " "))
    end
    if #outstanding == 0 then
        root.duckSaved = nil
        return
    end

    table.sort(outstanding)
    log("restore pending (" .. reason .. ") " .. table.concat(outstanding, " "))
    if reason ~= "logout" and not retry then
        local mine = token
        C_Timer.After(0.5, function()
            if mine == token then Duck.Restore(reason, true) end
        end)
    end
end

-- Save originals before lowering any channel. Keep any originals left by an interrupted restore.
local function lower(root)
    local original = type(root.duckSaved) == "table" and root.duckSaved or {}
    for _, name in ipairs(Duck.CVARS) do
        if original[name] == nil then original[name] = readVolume(name) end
    end
    root.duckSaved = original
    local fraction = amount()
    local parts = {}
    for _, name in ipairs(Duck.CVARS) do
        local value = tonumber(original[name])
        if value then
            local lowered = value * (1 - fraction)
            pcall(SetCVar, name, lowered)
            parts[#parts + 1] = name:gsub("^Sound_", ""):gsub("Volume$", "") .. " " .. tostring(value) .. "->" .. tostring(lowered)
        end
    end
    table.sort(parts)
    log("lowered by " .. math.floor(fraction * 100 + 0.5) .. "% " .. table.concat(parts, ", "))
end

-- How long before a scheduled announcement the volumes are lowered, in seconds, 0 .. 0.20 (options slider "Timing",
-- stored as -0.20 .. 0, steps of 0.05; 0 = default, same moment). Only announcements that are scheduled in advance
-- (timeline markers) can be prepared; an event such as the end of an aura is announced at once and lowers at the
-- same moment, never later.
function Duck.PrepareLead()
    if not enabled() then return 0 end
    local db = WoWraVoxDB
    local value = tonumber(db.settings.duckLead) or Duck.LEAD
    return -math.max(-0.2, math.min(0, value))
end

-- Lowers the volumes without speaking (called LEAD seconds before a scheduled announcement). The safety timer covers a
-- cancelled announcement; Begin refreshes it when the announcement comes.
function Duck.Prepare()
    if not enabled() then return end
    local root = store()
    if not root or ducked then return end
    ducked = true
    lower(root)
    token = token + 1
    local mine = token
    C_Timer.After(3 + Duck.PrepareLead(), function()
        if mine == token and ducked and pending == 0 then Duck.Restore("prepared, no announcement") end
    end)
end

-- Call right before a SpeakText call; `seconds` is a rough length estimate for the safety timeout. Never waits: when
-- the volumes are not down yet they are lowered now and the speech starts in the same moment.
function Duck.Begin(seconds)
    if not enabled() then return 0 end
    local root = store()
    if not root then return 0 end
    pending = pending + 1
    if not ducked then
        ducked = true
        lower(root)
    end
    token = token + 1
    local mine = token
    C_Timer.After(math.min(Duck.MAX_SECONDS, math.max(3, tonumber(seconds) or 4)), function()
        if mine == token and ducked then Duck.Restore("safety timeout") end
    end)
    return 0
end

local function finished()
    if not ducked or pending == 0 then return end -- nothing of ours speaks: another addon's or the game's speech
    pending = math.max(0, pending - 1)
    if pending > 0 then return end
    local mine = token
    C_Timer.After(Duck.TAIL, function()
        if mine == token and pending == 0 then Duck.Restore("speech ended") end
    end)
end

Duck.frame = CreateFrame("Frame")
for _, event in ipairs({ "PLAYER_LOGIN", "PLAYER_LOGOUT", "PLAYER_REGEN_ENABLED", "VOICE_CHAT_TTS_PLAYBACK_FINISHED",
    "VOICE_CHAT_TTS_PLAYBACK_FAILED" }) do
    pcall(Duck.frame.RegisterEvent, Duck.frame, event)
end
Duck.frame:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_LOGIN" or event == "PLAYER_LOGOUT" then
        Duck.Restore(event == "PLAYER_LOGIN" and "login" or "logout")
    elseif event == "PLAYER_REGEN_ENABLED" then
        local root = store()
        if not ducked and root and root.duckSaved then Duck.Restore("combat ended") end
    else
        finished()
    end
end)
