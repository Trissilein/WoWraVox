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

Duck.AMOUNT = 0.5      -- default when the setting duckPercent (options slider, 10..90 in steps of 5) is missing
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

-- How much quieter, 0.10 .. 0.90: the slider setting (steps of 5 %), else the default.
local function amount()
    local db = WoWraVoxDB
    local percent = type(db) == "table" and type(db.settings) == "table" and tonumber(db.settings.duckPercent)
    if not percent then return Duck.AMOUNT end
    return math.max(10, math.min(90, percent)) / 100
end

local function store()
    return type(WoWraVoxProfilesDB) == "table" and WoWraVoxProfilesDB or nil
end

-- Puts the saved original volumes back (also the leftovers of a crashed session).
function Duck.Restore(reason)
    local root = store()
    local original = root and root.duckSaved
    if type(original) == "table" then
        local parts = {}
        for name, value in pairs(original) do
            pcall(SetCVar, name, value)
            parts[#parts + 1] = name:gsub("^Sound_", ""):gsub("Volume$", "") .. "=" .. tostring(value)
        end
        root.duckSaved = nil
        table.sort(parts)
        log("restored (" .. tostring(reason or "manual") .. ") " .. table.concat(parts, " "))
    end
    pending, ducked = 0, false
    token = token + 1
end

-- Records the original volumes (once) and lowers them; the volumes are only ever lowered from the recorded originals.
local function lower(root)
    if type(root.duckSaved) ~= "table" then -- an existing record holds the true originals (earlier crash): keep it
        local original = {}
        for _, name in ipairs(Duck.CVARS) do
            local ok, value = pcall(GetCVar, name)
            if ok and tonumber(value) then original[name] = value end
        end
        root.duckSaved = original
    end
    local keep = 1 - amount() -- the current volume (the recorded original) times what stays
    local parts = {}
    for name, value in pairs(root.duckSaved) do
        local lowered = string.format("%.2f", tonumber(value) * keep)
        pcall(SetCVar, name, lowered)
        parts[#parts + 1] = name:gsub("^Sound_", ""):gsub("Volume$", "") .. " " .. tostring(value) .. "->" .. lowered
    end
    table.sort(parts)
    log("lowered by " .. math.floor(amount() * 100 + 0.5) .. "% " .. table.concat(parts, ", "))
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
for _, event in ipairs({ "PLAYER_LOGIN", "PLAYER_LOGOUT", "VOICE_CHAT_TTS_PLAYBACK_FINISHED",
    "VOICE_CHAT_TTS_PLAYBACK_FAILED" }) do
    pcall(Duck.frame.RegisterEvent, Duck.frame, event)
end
Duck.frame:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_LOGIN" or event == "PLAYER_LOGOUT" then Duck.Restore(event == "PLAYER_LOGIN" and "login" or "logout")
    else finished() end
end)
