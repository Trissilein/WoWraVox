-- Optional: lowers the game sounds (effects, ambience, music) while WoWraVox speaks, so the text-to-speech stands out.
-- The speech has its own fixed loudness (WoW gives no gain above 100), so lowering the rest is the only way to make it
-- louder in comparison. NPC dialog (Sound_DialogVolume) is deliberately NOT lowered: the speech very likely plays on
-- that channel, and lowering it made the speech itself and NPC voices quiet (live report 2026-11-29). Off by default
-- (settings.duckGameSounds). The original volumes are written to WoWraVoxProfilesDB.duckSaved before anything is
-- lowered and restored when the speech ends, after a safety timeout, on logout and on the next login, so a crash can
-- never leave the game quiet. Begin and Restore are logged (stream "debug", category TTS-DUCK) when debug logging is on,
-- and always into WoWraVoxProfilesDB.duckLog (last 30 entries).
-- Safeguards: originals are saved once per duck and never overwritten while a record exists; the value this addon wrote
-- is recorded (duckApplied) and a channel is only restored when it still holds that value (a user or another addon that
-- changed it meanwhile wins); channels below MIN_ORIGINAL are not touched and nothing is lowered below FLOOR.
-- Known outside risk: another addon that lowers the same CVars and saves the already ducked value as ITS "original"
-- (e.g. TrisThreat ManaGo) puts that value back later; this module cannot see or undo that, only log it (duckLog).
local _, ns = ...

local Duck = {}
ns.TTSDuck = Duck

Duck.AMOUNT = 0.5      -- default when the setting duckPercent (options slider, 5..90 in steps of 5) is missing
Duck.MAX_SECONDS = 12  -- the volumes always come back after this, whatever the engine reports
Duck.TAIL = 0.3        -- seconds to wait after the last utterance ends (back-to-back messages stay ducked)
Duck.LEAD = 0          -- default timing in seconds (setting duckLead, -0.2 .. 0): lower and speak in the same moment
Duck.CVARS = { "Sound_SFXVolume", "Sound_AmbienceVolume", "Sound_MusicVolume" }

Duck.MIN_ORIGINAL = 0.02 -- a channel quieter than this is left alone: nothing audible to lower, and it can never compound to 0
Duck.FLOOR = 0.01        -- a lowered channel never goes below this
Duck.LOG_MAX = 30        -- entries of the persistent diagnostic log (WoWraVoxProfilesDB.duckLog, survives /reload and logout)

local pending, ducked, token = 0, false, 0 -- pending = utterances still speaking (counter, not a flag)

local function store()
    return type(WoWraVoxProfilesDB) == "table" and WoWraVoxProfilesDB or nil
end

local function log(text)
    -- t= is GetTime() like the TTS-CALL lines, so the lead before a spoken node can be read off the log in milliseconds
    local line = (GetTime and string.format("t=%.3f ", GetTime()) or "") .. text
    if ns.AuraSoundFallback and ns.AuraSoundFallback.Log then
        ns.AuraSoundFallback.Log("TTS-DUCK", line)
    end
    -- always kept (debug logging or not): the last entries explain a drifting volume after the fact
    local root = store()
    if root then
        local list = type(root.duckLog) == "table" and root.duckLog or {}
        root.duckLog = list
        list[#list + 1] = line
        while #list > Duck.LOG_MAX do table.remove(list, 1) end
    end
end

-- Volume CVars are floats: equal within round-trip precision.
local function same(a, b)
    a, b = tonumber(a), tonumber(b)
    return a ~= nil and b ~= nil and math.abs(a - b) <= math.abs(b) * 1e-5 + 1e-9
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

local function readVolume(name)
    local ok, value = pcall(GetCVar, name)
    if ok and tonumber(value) then return value end
    return nil
end

-- Our own writes go through here so the spy below can tell them from other addons' writes.
local writing = false
local function writeVolume(name, value)
    writing = true
    pcall(SetCVar, name, value)
    writing = false
end

-- Diagnostic spy: any other addon that writes one of the ducked CVars is named in the log (WoWraVoxProfilesDB.duckLog).
local watched = {}
for _, cvar in ipairs(Duck.CVARS) do watched[cvar] = true end

-- Runs on EVERY SetCVar of every addon: one table lookup for everything else, the stack is only read for a watched CVar.
-- Writer: only Blizzard_* frames in the stack = the options dialog (the user); any other AddOns\<Name> = that addon.
local function spy(name, value)
    if writing or not watched[name] then return end
    local seen, addons, blizzard = {}, {}, {}
    local ok, stack = pcall(debugstack or function() return "" end, 1, 10, 0)
    for line in tostring(ok and stack or ""):gmatch("[^\n]+") do
        local addon = not line:find("TTSDuck%.lua") and line:match("AddOns[/\\]([^/\\:]+)") -- not our own spy frame
        if addon and not seen[addon] then
            seen[addon] = true
            if addon:find("^Blizzard_") then blizzard[#blizzard + 1] = addon else addons[#addons + 1] = addon end
        end
    end
    local who
    if #addons > 0 then who = "addon " .. table.concat(addons, ",")
    elseif #blizzard > 0 then who = "user (options dialog)"
    else who = "unknown (engine or console)" end
    log("foreign write " .. name .. "=" .. tostring(value) .. " by " .. who)
end
if hooksecurefunc then
    pcall(hooksecurefunc, "SetCVar", spy)
    if C_CVar and C_CVar.SetCVar then pcall(hooksecurefunc, C_CVar, "SetCVar", spy) end
end

-- Keep each original until the game reports it restored.
function Duck.Restore(reason, retry)
    pending, ducked = 0, false
    token = token + 1
    local root = store()
    local original = root and root.duckSaved
    if type(original) ~= "table" then return end

    local applied = type(root.duckApplied) == "table" and root.duckApplied or {}
    root.duckApplied = applied
    local lastRestored = type(root.duckRestored) == "table" and root.duckRestored or {}
    root.duckRestored = lastRestored

    local restored, outstanding, foreign = {}, {}, {}
    for name, value in pairs(original) do
        local label = name:gsub("^Sound_", ""):gsub("Volume$", "") .. "=" .. tostring(value)
        local now = readVolume(name)
        if applied[name] ~= nil and now ~= nil and not same(now, applied[name]) and not same(now, value) then
            -- Only restore what this addon changed: the user or another addon set the channel while it was ducked.
            original[name], applied[name] = nil, nil
            foreign[#foreign + 1] = label .. " (now " .. tostring(now) .. ")"
        else
            writeVolume(name, value)
            -- WoW stores volume CVars as floats, so accept their round-trip precision.
            if same(readVolume(name), value) then
                original[name], applied[name], lastRestored[name] = nil, nil, tostring(value)
                restored[#restored + 1] = label
            else
                outstanding[#outstanding + 1] = label
            end
        end
    end
    reason = tostring(reason or "manual")
    if #restored > 0 then
        table.sort(restored)
        log("restored (" .. reason .. ") " .. table.concat(restored, " "))
    end
    if #foreign > 0 then
        table.sort(foreign)
        log("kept foreign change (" .. reason .. ") " .. table.concat(foreign, " "))
    end
    if #outstanding == 0 then
        root.duckSaved, root.duckApplied = nil, nil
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
    local applied = type(root.duckApplied) == "table" and root.duckApplied or {}
    local lastRestored = type(root.duckRestored) == "table" and root.duckRestored or {}
    local external = {}
    for _, name in ipairs(Duck.CVARS) do
        if original[name] == nil then
            local current = readVolume(name)
            if tonumber(current) and tonumber(current) >= Duck.MIN_ORIGINAL then
                original[name] = current
                -- Diagnostic: the volume is not what this addon last left it at, so someone else changed it in between.
                if lastRestored[name] ~= nil and not same(current, lastRestored[name]) then
                    external[#external + 1] = name:gsub("^Sound_", ""):gsub("Volume$", "") .. " " ..
                        tostring(lastRestored[name]) .. "->" .. tostring(current)
                end
            end
        end
    end
    root.duckSaved, root.duckApplied = original, applied
    if #external > 0 then
        table.sort(external)
        log("volume changed outside ducking (user or another addon) " .. table.concat(external, ", "))
    end
    local fraction = amount()
    local parts = {}
    for _, name in ipairs(Duck.CVARS) do
        local value = tonumber(original[name])
        if value then
            local lowered = math.max(value * (1 - fraction), Duck.FLOOR)
            if lowered > value then lowered = value end
            applied[name] = tostring(lowered)
            writeVolume(name, lowered)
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

-- The audio options dialog must never see a ducked volume: its sliders follow the CVars and write rounded values back
-- (live log 2026-12-12, Blizzard_Settings_Shared), which then looked like the user's own change and were kept as the new
-- "original", so every duck ran lower until 0. So: no ducking while it is open, and a restore the moment it opens.
local function optionsOpen()
    local panel = _G.SettingsPanel
    if type(panel) ~= "table" or not panel.IsShown then return false end
    local ok, shown = pcall(panel.IsShown, panel)
    return ok and shown == true
end

local optionsHooked = false
local function hookOptions() -- also called at login: the panel may not exist yet when this file loads
    if optionsHooked then return end
    local panel = _G.SettingsPanel
    if type(panel) == "table" and panel.HookScript then
        optionsHooked = pcall(panel.HookScript, panel, "OnShow", function() Duck.Restore("options opened") end)
    end
end
hookOptions()

-- Lowers the volumes without speaking (called LEAD seconds before a scheduled announcement). The safety timer covers a
-- cancelled announcement; Begin refreshes it when the announcement comes.
function Duck.Prepare()
    if not enabled() or optionsOpen() then return end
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
    if not enabled() or optionsOpen() then return 0 end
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
        hookOptions()
        Duck.Restore(event == "PLAYER_LOGIN" and "login" or "logout")
    elseif event == "PLAYER_REGEN_ENABLED" then
        local root = store()
        if not ducked and root and root.duckSaved then Duck.Restore("combat ended") end
    else
        finished()
    end
end)
