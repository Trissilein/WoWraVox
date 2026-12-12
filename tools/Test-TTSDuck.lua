local function check(name, condition, detail)
    if not condition then error("FAIL " .. name .. (detail and (" " .. detail) or "")) end
    print("PASS " .. name)
end

-- Fakes: CVars, timers (run by hand), a frame that records its scripts.
local cvars = { Sound_SFXVolume = "1", Sound_AmbienceVolume = "0.6", Sound_MusicVolume = "0.4", Sound_DialogVolume = "1" }
_G.GetCVar = function(name) return cvars[name] end
_G.SetCVar = function(name, value) cvars[name] = tostring(value) end
_G.debugstack = function() return "Interface\\AddOns\\FakeAddon\\X.lua:1: in function 'foo'" end
_G.hooksecurefunc = function(name, fn) -- global functions only, like the module uses it for SetCVar
    local original = _G[name]
    _G[name] = function(...) local r = original(...); fn(...); return r end
end
local optionsPanel = { shown = false, hooks = {} } -- the Blizzard options dialog
function optionsPanel:IsShown() return self.shown end
function optionsPanel:HookScript(event, fn) self.hooks[event] = fn end
function optionsPanel:Show() self.shown = true; if self.hooks.OnShow then self.hooks.OnShow(self) end end
_G.SettingsPanel = optionsPanel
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
local function close(a, b) return math.abs(a - b) < 1e-9 end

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

-- the options slider: percent of the CURRENT volumes, clamped to 5 .. 90
WoWraVoxProfilesDB = {}
cvars.Sound_AmbienceVolume, cvars.Sound_MusicVolume = "0.6", "0.4" -- back to normal values after the skipped-CVar case
WoWraVoxDB.settings.duckPercent = 80
Duck.Begin(4)
check("lowered by 80 %: 20 % of each current volume remains",
    close(num("Sound_SFXVolume"), 0.2) and close(num("Sound_AmbienceVolume"), 0.12)
    and close(num("Sound_MusicVolume"), 0.08)
    and num("Sound_DialogVolume") == 1, tostring(cvars.Sound_SFXVolume) .. "/" .. tostring(cvars.Sound_AmbienceVolume))
Duck.Restore()
check("after 80 %, the originals are back", cvars.Sound_SFXVolume == "1" and cvars.Sound_AmbienceVolume == "0.6")
WoWraVoxDB.settings.duckPercent = 1
Duck.Begin(4)
check("a value below the slider range is treated as 5 %", close(num("Sound_SFXVolume"), 0.95))
Duck.Restore()
WoWraVoxDB.settings.duckPercent = 17
Duck.Begin(4)
check("a value between five-percent steps is rounded to the closest step", close(num("Sound_SFXVolume"), 0.85))
Duck.Restore()
WoWraVoxDB.settings.duckPercent = 999
Duck.Begin(4)
check("a value above the slider range is treated as 90 %", close(num("Sound_SFXVolume"), 0.1))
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

-- Very low game volumes: channels below MIN_ORIGINAL stay untouched, the rest never drops below FLOOR, and every
-- cycle restores the exact originals.
local originalSFX, originalAmbience, originalMusic = "0.036", "0.008", "0.0045"
cvars.Sound_SFXVolume, cvars.Sound_AmbienceVolume, cvars.Sound_MusicVolume =
    originalSFX, originalAmbience, originalMusic
WoWraVoxDB.settings.duckPercent = 80
for _ = 1, 4 do
    Duck.Begin(4)
    check("80 % ducks a low channel only down to the floor, tiny channels are left alone",
        close(num("Sound_SFXVolume"), Duck.FLOOR) and cvars.Sound_AmbienceVolume == originalAmbience
        and cvars.Sound_MusicVolume == originalMusic)
    Duck.Restore()
    check("each cycle restores all original low volumes",
        cvars.Sound_SFXVolume == originalSFX and cvars.Sound_AmbienceVolume == originalAmbience
        and cvars.Sound_MusicVolume == originalMusic)
end

-- A rejected restore keeps its original even if another utterance starts before the retry.
cvars.Sound_SFXVolume, cvars.Sound_AmbienceVolume, cvars.Sound_MusicVolume = "1", "0.6", "0.4"
WoWraVoxDB.settings.duckPercent = 50
local writeVolume, blocked = SetCVar, true
SetCVar = function(name, value)
    if blocked and name == "Sound_SFXVolume" and tonumber(value) == 1 then return false end
    return writeVolume(name, value)
end
timers = {}
Duck.Begin(4)
Duck.Restore()
check("a rejected restore keeps only that channel's original",
    num("Sound_SFXVolume") == 0.5 and WoWraVoxProfilesDB.duckSaved.Sound_SFXVolume == "1"
    and WoWraVoxProfilesDB.duckSaved.Sound_AmbienceVolume == nil and num("Sound_AmbienceVolume") == 0.6)
local retry = timers[#timers]
Duck.Begin(4)
blocked = false
retry.fn()
check("a new utterance ducks from the retained original and invalidates the old retry",
    num("Sound_SFXVolume") == 0.5 and num("Sound_AmbienceVolume") == 0.3)
Duck.Restore()
check("a later successful restore clears the retained original",
    num("Sound_SFXVolume") == 1 and WoWraVoxProfilesDB.duckSaved == nil)

blocked = true
timers = {}
Duck.Begin(4)
Duck.Restore()
runTimers()
check("a failed timed retry still keeps the original", WoWraVoxProfilesDB.duckSaved.Sound_SFXVolume == "1")
blocked = false
events.OnEvent(events, "PLAYER_REGEN_ENABLED")
check("combat end retries an outstanding restore", num("Sound_SFXVolume") == 1 and WoWraVoxProfilesDB.duckSaved == nil)
SetCVar = writeVolume

local getVolume = GetCVar
Duck.Begin(4)
GetCVar = function(name)
    if name == "Sound_SFXVolume" then return nil end
    return getVolume(name)
end
check("an unreadable restore retains the original without throwing",
    pcall(Duck.Restore) and WoWraVoxProfilesDB.duckSaved.Sound_SFXVolume == "1")
GetCVar = getVolume
runTimers()
check("a timed retry clears the original after readback succeeds", WoWraVoxProfilesDB.duckSaved == nil)


-- ===== robustness (live report 2026-12-11: sliders drifted to 8 / 0 / 0) =====
local function reset(sfx, amb, mus)
    Duck.Restore()
    WoWraVoxProfilesDB = {}
    cvars.Sound_SFXVolume, cvars.Sound_AmbienceVolume, cvars.Sound_MusicVolume = sfx or "1", amb or "0.6", mus or "0.4"
    WoWraVoxDB.settings.duckPercent = 50
    timers = {}
end

-- many overlapping ducks never compound: the true originals come back every time
reset()
for _ = 1, 6 do Duck.Prepare(); Duck.Begin(4); Duck.Begin(4); Duck.Prepare() end
check("overlapping Prepare/Begin: lowered exactly once from the true originals",
    num("Sound_SFXVolume") == 0.5 and close(num("Sound_MusicVolume"), 0.2) and WoWraVoxProfilesDB.duckSaved.Sound_SFXVolume == "1")
events.OnEvent(events, "VOICE_CHAT_TTS_PLAYBACK_FINISHED")
check("one of the overlapping utterances ended: still ducked, counter not a flag", num("Sound_SFXVolume") == 0.5)
timers = {}
for _ = 1, 11 do events.OnEvent(events, "VOICE_CHAT_TTS_PLAYBACK_FINISHED") end -- 12 Begin calls in total
runTimers()
check("all utterances ended: true originals back", cvars.Sound_SFXVolume == "1" and cvars.Sound_AmbienceVolume == "0.6"
    and cvars.Sound_MusicVolume == "0.4" and WoWraVoxProfilesDB.duckSaved == nil and WoWraVoxProfilesDB.duckApplied == nil)

-- /reload between duck and restore with a rejected logout restore: the record survives, login finishes the job
reset()
Duck.Begin(4)
local realSet = SetCVar
SetCVar = function() return false end
events.OnEvent(events, "PLAYER_LOGOUT")
SetCVar = realSet
check("a failed logout restore keeps the originals in the saved variables",
    num("Sound_SFXVolume") == 0.5 and WoWraVoxProfilesDB.duckSaved.Sound_SFXVolume == "1"
    and WoWraVoxProfilesDB.duckApplied.Sound_SFXVolume ~= nil)
events.OnEvent(events, "PLAYER_LOGIN")
check("login after the reload restores from the saved record", cvars.Sound_SFXVolume == "1"
    and cvars.Sound_MusicVolume == "0.4" and WoWraVoxProfilesDB.duckSaved == nil)
Duck.Begin(4)
check("the next duck starts from the true originals", num("Sound_SFXVolume") == 0.5 and WoWraVoxProfilesDB.duckSaved.Sound_SFXVolume == "1")
Duck.Restore()

-- only restore what this addon changed: a change made during the duck stays
reset()
Duck.Begin(4)
cvars.Sound_SFXVolume = "0.7" -- the user drags the slider while ducked
Duck.Restore()
check("a channel changed by someone else during the duck keeps the new value", cvars.Sound_SFXVolume == "0.7"
    and cvars.Sound_AmbienceVolume == "0.6" and cvars.Sound_MusicVolume == "0.4" and WoWraVoxProfilesDB.duckSaved == nil)
check("the foreign change is written to the diagnostic log", string.find(table.concat(WoWraVoxProfilesDB.duckLog, "\n"), "kept foreign change", 1, true) ~= nil)

-- many cycles never drift, not even through a stale record
reset()
for _ = 1, 25 do Duck.Begin(4); Duck.Restore() end
check("25 duck/restore cycles leave the volumes exactly as they were",
    cvars.Sound_SFXVolume == "1" and cvars.Sound_AmbienceVolume == "0.6" and cvars.Sound_MusicVolume == "0.4")
check("the diagnostic log is capped", #WoWraVoxProfilesDB.duckLog <= Duck.LOG_MAX)

-- 90 % on a normal volume never reaches 0
reset("0.05", "0.03", "0.02")
WoWraVoxDB.settings.duckPercent = 90
Duck.Begin(4)
check("nothing is ever lowered to 0", num("Sound_SFXVolume") >= Duck.FLOOR and num("Sound_AmbienceVolume") >= Duck.FLOOR
    and num("Sound_MusicVolume") >= Duck.FLOOR)
Duck.Restore()
check("and the originals come back", cvars.Sound_SFXVolume == "0.05" and cvars.Sound_AmbienceVolume == "0.03" and cvars.Sound_MusicVolume == "0.02")

-- someone else changes the volume between two ducks: logged, and that value is the new original (not ours to restore)
reset()
Duck.Begin(4); Duck.Restore()
cvars.Sound_SFXVolume = "0.3"
Duck.Begin(4)
check("a changed volume between ducks is logged", string.find(table.concat(WoWraVoxProfilesDB.duckLog, "\n"), "outside ducking", 1, true) ~= nil)
Duck.Restore()
check("and kept", cvars.Sound_SFXVolume == "0.3")

-- the audio options dialog: its sliders write rounded values back while the CVars move (live log 2026-12-12), so we never
-- duck while it is open and restore the moment it opens
reset()
optionsPanel.shown = true
Duck.Prepare(); Duck.Begin(4)
check("options open: nothing is ducked", cvars.Sound_SFXVolume == "1" and WoWraVoxProfilesDB.duckSaved == nil)
optionsPanel.shown = false
Duck.Begin(4)
check("options closed: ducking works again", num("Sound_SFXVolume") == 0.5)
optionsPanel:Show()
check("the dialog opening in the middle of a duck restores at once",
    cvars.Sound_SFXVolume == "1" and cvars.Sound_AmbienceVolume == "0.6" and WoWraVoxProfilesDB.duckSaved == nil)
-- feedback loop: the open dialog echoes every CVar change as its own rounded write; 20 announcements must not drift
reset()
optionsPanel.shown = true
local realSet2 = SetCVar
SetCVar = function(name, value) realSet2(name, value); if name == "Sound_SFXVolume" then realSet2(name, string.format("%.1f", tonumber(value))) end end
for _ = 1, 20 do Duck.Begin(4); Duck.Restore() end
SetCVar = realSet2
optionsPanel.shown = false
check("with the dialog open 20 announcements leave every channel untouched",
    cvars.Sound_SFXVolume == "1" and cvars.Sound_AmbienceVolume == "0.6" and cvars.Sound_MusicVolume == "0.4")

-- the spy names another addon that writes a ducked CVar, and ignores our own writes
reset()
Duck.Begin(4)
Duck.Restore()
check("our own writes are not reported as foreign", string.find(table.concat(WoWraVoxProfilesDB.duckLog, "\n"), "foreign write", 1, true) == nil)
SetCVar("Sound_SFXVolume", "0.1")
local spyLog = table.concat(WoWraVoxProfilesDB.duckLog, "\n")
check("another addon writing a ducked CVar is named in the log",
    string.find(spyLog, "foreign write Sound_SFXVolume=0.1 by addon FakeAddon", 1, true) ~= nil)
local fakeStack = _G.debugstack
-- our own spy frame is part of every stack and must not count as the writer
_G.debugstack = function() return "Interface\\AddOns\\WoWraVox\\TTSDuck.lua:90: in function 'spy'\nInterface\\AddOns\\Blizzard_Settings\\X.lua:5: in function 'slider'" end
SetCVar("Sound_MusicVolume", "0.2")
check("the options dialog is classified as the user",
    string.find(table.concat(WoWraVoxProfilesDB.duckLog, "\n"), "Sound_MusicVolume=0.2 by user (options dialog)", 1, true) ~= nil)
_G.debugstack = function() return "" end
SetCVar("Sound_AmbienceVolume", "0.3")
check("no frame at all: unknown",
    string.find(table.concat(WoWraVoxProfilesDB.duckLog, "\n"), "Sound_AmbienceVolume=0.3 by unknown", 1, true) ~= nil)
_G.debugstack = fakeStack
SetCVar("Sound_DialogVolume", "0.5")
check("other CVars are ignored", select(2, string.gsub(table.concat(WoWraVoxProfilesDB.duckLog, "\n"), "foreign write", "")) == 3) -- SFX, Music, Ambience; the Dialog write is ignored
cvars.Sound_SFXVolume = "1"

-- without any saved-variables table nothing happens and nothing errors
cvars.Sound_SFXVolume = "1"
WoWraVoxProfilesDB = nil
check("no profiles table: Begin does nothing", pcall(Duck.Begin, 4) and cvars.Sound_SFXVolume == "1")
