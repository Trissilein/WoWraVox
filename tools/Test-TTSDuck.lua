local function check(name, condition, detail)
    if not condition then error("FAIL " .. name .. (detail and (" " .. detail) or "")) end
    print("PASS " .. name)
end

-- Fakes: CVars, timers (run by hand), a frame that records its scripts.
local cvars = { Sound_SFXVolume = "1", Sound_AmbienceVolume = "0.6", Sound_MusicVolume = "0.4", Sound_DialogVolume = "1" }
_G.GetCVar = function(name) return cvars[name] end
_G.SetCVar = function(name, value) cvars[name] = tostring(value) end
local timers = {}
_G.C_Timer = { After = function(seconds, fn) timers[#timers + 1] = { seconds = seconds, fn = fn } end }
local function runTimers()
    local due = timers
    timers = {}
    for _, timer in ipairs(due) do timer.fn() end
end
local frames = {}
_G.CreateFrame = function()
    local frame = { events = {} }
    function frame:RegisterEvent(event) self.events[event] = true end
    function frame:SetScript(kind, fn) self[kind] = fn end
    frames[#frames + 1] = frame
    return frame
end

-- the module under test is loaded by the .js harness before this file; it needs the globals above first,
-- so the harness loads it through this hook
local Duck = ns.TTSDuck
local function num(name) return tonumber(cvars[name]) end

WoWraVoxDB = { settings = { duckGameSounds = false } }
WoWraVoxProfilesDB = {}

-- off by default: nothing changes
Duck.Begin(4)
check("option off: no volume is touched", cvars.Sound_SFXVolume == "1" and WoWraVoxProfilesDB.duckSaved == nil)

-- on: all four volumes drop to half, the originals are recorded
check("option off: no lead time is asked for", Duck.Begin(4) == 0)
WoWraVoxDB.settings.duckGameSounds = true
local lead = Duck.Begin(4)
check("default timing: lowered at once, no wait before speaking", lead == 0 and num("Sound_SFXVolume") == 0.5, tostring(lead))
check("option on: effects, ambience and music are halved, NPC dialog stays untouched",
    num("Sound_SFXVolume") == 0.5 and math.abs(num("Sound_AmbienceVolume") - 0.3) < 1e-9
    and math.abs(num("Sound_MusicVolume") - 0.2) < 1e-9 and num("Sound_DialogVolume") == 1
    and WoWraVoxProfilesDB.duckSaved.Sound_DialogVolume == nil)
check("the originals are recorded before lowering",
    WoWraVoxProfilesDB.duckSaved.Sound_SFXVolume == "1" and WoWraVoxProfilesDB.duckSaved.Sound_AmbienceVolume == "0.6")

-- a second utterance while ducked does not duck again (originals stay the true ones)
local secondLead = Duck.Begin(4)
check("a second utterance does not halve again and needs no lead time", num("Sound_SFXVolume") == 0.5 and secondLead == 0)

-- finished events: stays ducked until the last one, then the tail timer restores
local events = frames[1]
check("the module listens for end, failure, login and logout",
    events.events.VOICE_CHAT_TTS_PLAYBACK_FINISHED and events.events.VOICE_CHAT_TTS_PLAYBACK_FAILED
    and events.events.PLAYER_LOGIN and events.events.PLAYER_LOGOUT)
timers = {}
events.OnEvent(events, "VOICE_CHAT_TTS_PLAYBACK_FINISHED")
runTimers()
check("one of two utterances finished: still ducked", num("Sound_SFXVolume") == 0.5)
events.OnEvent(events, "VOICE_CHAT_TTS_PLAYBACK_FINISHED")
check("last utterance finished: restore waits for the tail timer", num("Sound_SFXVolume") == 0.5)
runTimers()
check("after the tail the original volumes are back",
    cvars.Sound_SFXVolume == "1" and cvars.Sound_AmbienceVolume == "0.6" and cvars.Sound_MusicVolume == "0.4"
    and cvars.Sound_DialogVolume == "1" and WoWraVoxProfilesDB.duckSaved == nil)

-- no finished event at all: the safety timer restores, and it is capped
timers = {}
Duck.Begin(100)
check("the safety timer is capped", timers[#timers].seconds == Duck.MAX_SECONDS, tostring(timers[#timers].seconds))
runTimers()
check("the safety timer restores without any event", cvars.Sound_SFXVolume == "1" and cvars.Sound_MusicVolume == "0.4")

-- a newer utterance replaces the old safety timer (the old one must not restore early)
timers = {}
Duck.Begin(4)
local firstTimer = timers[#timers]
Duck.Begin(4)
firstTimer.fn()
check("an older safety timer does not restore while a newer utterance runs", num("Sound_SFXVolume") == 0.5)
Duck.Restore()
check("Restore puts everything back", cvars.Sound_SFXVolume == "1")

-- crash recovery: leftovers from an earlier session are restored on login and never become the new originals
cvars.Sound_SFXVolume, cvars.Sound_MusicVolume = "0.5", "0.2"
WoWraVoxProfilesDB.duckSaved = { Sound_SFXVolume = "1", Sound_MusicVolume = "0.4" }
events.OnEvent(events, "PLAYER_LOGIN")
check("login restores the volumes of a crashed session", cvars.Sound_SFXVolume == "1" and cvars.Sound_MusicVolume == "0.4"
    and WoWraVoxProfilesDB.duckSaved == nil)

-- logout restores too (the CVars are saved to Config.wtf then)
Duck.Begin(4)
events.OnEvent(events, "PLAYER_LOGOUT")
check("logout restores the volumes", cvars.Sound_SFXVolume == "1" and WoWraVoxProfilesDB.duckSaved == nil)

-- a missing or non-numeric CVar is skipped, never an error
cvars.Sound_AmbienceVolume, cvars.Sound_MusicVolume = nil, "x"
Duck.Begin(4)
check("a missing or non-numeric CVar is skipped",
    WoWraVoxProfilesDB.duckSaved.Sound_AmbienceVolume == nil and WoWraVoxProfilesDB.duckSaved.Sound_MusicVolume == nil
    and num("Sound_SFXVolume") == 0.5)
Duck.Restore()
check("after skipping, everything else is restored", cvars.Sound_SFXVolume == "1")

-- the options slider: percent of the CURRENT volumes, clamped to 10 .. 90
WoWraVoxProfilesDB = {}
cvars.Sound_AmbienceVolume, cvars.Sound_MusicVolume = "0.6", "0.4" -- back to normal values after the skipped-CVar case
WoWraVoxDB.settings.duckPercent = 80
Duck.Begin(4)
check("lowered by 80 %: 20 % of each current volume remains",
    num("Sound_SFXVolume") == 0.2 and num("Sound_AmbienceVolume") == 0.12 and num("Sound_MusicVolume") == 0.08
    and num("Sound_DialogVolume") == 1, tostring(cvars.Sound_SFXVolume) .. "/" .. tostring(cvars.Sound_AmbienceVolume))
Duck.Restore()
check("after 80 %, the originals are back", cvars.Sound_SFXVolume == "1" and cvars.Sound_AmbienceVolume == "0.6")
WoWraVoxDB.settings.duckPercent = 5
Duck.Begin(4)
check("a value below the slider range is treated as 10 %", num("Sound_SFXVolume") == 0.9, tostring(cvars.Sound_SFXVolume))
Duck.Restore()
WoWraVoxDB.settings.duckPercent = 999
Duck.Begin(4)
check("a value above the slider range is treated as 90 %", num("Sound_SFXVolume") == 0.1, tostring(cvars.Sound_SFXVolume))
Duck.Restore()
WoWraVoxDB.settings.duckPercent = nil
Duck.Begin(4)
check("no setting: the default 50 % applies", num("Sound_SFXVolume") == 0.5)
Duck.Restore()

-- timing setting -0.20 .. 0: scheduled announcements lower the volumes that many seconds BEFORE they are spoken
WoWraVoxProfilesDB = {}
WoWraVoxDB.settings.duckPercent = 50
WoWraVoxDB.settings.duckLead = -0.1
check("timing -0.10: lead 0.10 s", Duck.PrepareLead() == 0.1, tostring(Duck.PrepareLead()))
WoWraVoxDB.settings.duckLead = -9
check("a timing below the range is treated as -0.20 s", Duck.PrepareLead() == 0.2)
WoWraVoxDB.settings.duckLead = 0.1
check("a positive timing is treated as 0 (lowering after the announcement makes no sense)", Duck.PrepareLead() == 0)
WoWraVoxDB.settings.duckLead = nil
check("no timing setting: lead 0", Duck.PrepareLead() == 0)
WoWraVoxDB.settings.duckGameSounds = false
WoWraVoxDB.settings.duckLead = -0.2
check("option off: no lead", Duck.PrepareLead() == 0)
WoWraVoxDB.settings.duckGameSounds = true

-- an event announcement (aura end) never waits: lowered and spoken in the same moment
WoWraVoxDB.settings.duckLead = -0.2
check("Begin never waits, whatever the timing", Duck.Begin(4) == 0 and num("Sound_SFXVolume") == 0.5)
Duck.Restore()

-- a scheduled announcement: Prepare lowers first, Begin then finds the volumes already down
timers = {}
Duck.Prepare()
check("Prepare lowers the volumes without a speech", num("Sound_SFXVolume") == 0.5 and WoWraVoxProfilesDB.duckSaved.Sound_SFXVolume == "1")
check("Begin after Prepare keeps the true originals and does not lower again",
    Duck.Begin(4) == 0 and num("Sound_SFXVolume") == 0.5 and WoWraVoxProfilesDB.duckSaved.Sound_SFXVolume == "1")
events.OnEvent(events, "VOICE_CHAT_TTS_PLAYBACK_FINISHED")
runTimers()
check("after the speech the originals are back", cvars.Sound_SFXVolume == "1")

-- someone else's speech ending during the prepared window does not restore early
timers = {}
Duck.Prepare()
events.OnEvent(events, "VOICE_CHAT_TTS_PLAYBACK_FINISHED")
check("another speech ending while only prepared starts no restore (only the safety timer is pending)",
    num("Sound_SFXVolume") == 0.5 and #timers == 1, tostring(#timers))
-- a cancelled announcement: the safety timer restores
timers = {}
Duck.Restore()
Duck.Prepare()
check("the prepared safety timer is 3 s plus the lead", timers[#timers].seconds == 3.2, tostring(timers[#timers].seconds))
runTimers()
check("a prepared announcement that never comes restores after the safety timer", cvars.Sound_SFXVolume == "1")
WoWraVoxDB.settings.duckLead = nil

-- without any saved-variables table nothing happens and nothing errors
WoWraVoxProfilesDB = nil
check("no profiles table: Begin does nothing", pcall(Duck.Begin, 4) and cvars.Sound_SFXVolume == "1")
