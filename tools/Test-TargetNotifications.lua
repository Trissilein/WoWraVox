local now = 0
local timerCallbacks = {}
local ttsMessages = {}
local nativeRegistered = false

local function check(name, condition, detail)
    if not condition then error("FAIL " .. name .. (detail and (" " .. detail) or "")) end
    print("PASS " .. name)
end

function wipe(value)
    for key in pairs(value) do value[key] = nil end
end

function GetTime()
    return now
end

function date()
    return "00:00:00"
end

function GetLocale()
    return "enUS"
end

function issecretvalue()
    return false
end

function issecrettable()
    return false
end

function InCombatLockdown()
    return false
end

-- C_Spell.IsSelfBuff stub: spell IDs in selfBuffIDs report true, everything else false.
local selfBuffIDs = { [204018] = true }
C_Spell = {
    IsSelfBuff = function(spellID) return selfBuffIDs[spellID] == true end,
}

C_Timer = {}
function C_Timer.After(_, callback)
    table.insert(timerCallbacks, callback)
end

local function runTimers()
    local callbacks = timerCallbacks
    timerCallbacks = {}
    for _, callback in ipairs(callbacks) do callback() end
end

C_UnitAuras = {
    GetUnitAuraBySpellID = function()
        return nil
    end,
}

C_VoiceChat = {
    SpeakText = function(_, message)
        table.insert(ttsMessages, message)
    end,
}

Enum = {
    UnitAuraSoundTrigger = { Added = 1, Removed = 2 },
}

ns = addonNamespace
ns.Locales = { enUS = {} }
local realProfiles = ns.Profiles  -- real Profiles.lua (loaded by the JS runner); only the spec-read tests use it
ns.Profiles = {
    RuleMatchesCurrentSpecialization = function() return true end,
}
ns.AuraSoundFallback = {
    IsRegistered = function() return nativeRegistered end,
    GetCategorySoundFile = function(category)
        return category == "defensive" and "defensive.ogg" or nil
    end,
    Log = function() end,
}

do
    local played
    local oldPlaySoundFile, oldPlaySound = PlaySoundFile, PlaySound
    PlaySoundFile = function(path, channel)
        played = { kind = "file", value = path, channel = channel }
        return true
    end
    PlaySound = function(soundKitID, channel)
        played = { kind = "kit", value = soundKitID, channel = channel }
        return true
    end
    local testRule = {
        applySoundEnabled = true, applySoundKitID = 2468, applySoundChannel = "Dialog",
        alertCategory = "defensive",
    }
    check("sound test plays selected sound despite configured category",
        ns.playNotificationSound(testRule, "apply", true)
            and played.kind == "kit" and played.value == 2468 and played.channel == "Dialog",
        played and (played.kind .. ":" .. tostring(played.value)))
    PlaySoundFile, PlaySound = oldPlaySoundFile, oldPlaySound
end

-- Sound fallback: shared media -> the rule's sound ID -> default kit. SOUNDKIT is undefined in this harness, so the default is 8959.
do
    local DEFAULT_KIT = 8959
    local played, failFile, failKit = nil, false, {}
    local oldPlaySoundFile, oldPlaySound, oldLibStub = PlaySoundFile, PlaySound, LibStub
    PlaySoundFile = function(path, channel)
        if failFile then return false end
        played = { kind = "file", value = path, channel = channel }
        return true
    end
    PlaySound = function(soundKitID, channel)
        if failKit[soundKitID] == "error" then error("PlaySound rejected the kit") end
        if failKit[soundKitID] then return false end
        played = { kind = "kit", value = soundKitID, channel = channel }
        return true
    end
    -- Library present; Fetch returns fetchedPath (nil = the sound is not shared with this client).
    local function sharedMedia(fetchedPath)
        LibStub = function() return { Fetch = function() return fetchedPath end } end
    end
    local function soundRule(fields)
        local rule = { applySoundEnabled = true, applySoundChannel = "Dialog" }
        for key, value in pairs(fields) do rule[key] = value end
        return rule
    end
    local function play(rule)
        played = nil
        local result = ns.playNotificationSound(rule, "apply")
        return result, played
    end
    local function isKit(sound, value)
        return sound ~= nil and sound.kind == "kit" and sound.value == value and sound.channel == "Dialog"
    end

    -- (a) media name missing (library gone, or the sound is not shared): the rule's valid ID plays.
    LibStub = nil
    local ok, sound = play(soundRule({ applySoundMediaName = "Gone", applySoundKitID = 2468 }))
    check("sound fallback (a): no library, valid ID plays the ID", ok == true and isKit(sound, 2468), tostring(sound and sound.kind))
    sharedMedia(nil)
    ok, sound = play(soundRule({ applySoundMediaName = "Gone", applySoundKitID = 2468 }))
    check("sound fallback (a): library without the sound plays the ID", ok == true and isKit(sound, 2468))
    sharedMedia("shared.ogg")
    failFile = true
    ok, sound = play(soundRule({ applySoundMediaName = "Gone", applySoundKitID = 2468 }))
    failFile = false
    check("sound fallback (a): unplayable media file falls through to the ID", ok == true and isKit(sound, 2468))

    -- (b) no media and no usable ID: the default kit plays instead of silence.
    LibStub = nil
    for _, id in ipairs({ 0, -5, "abc" }) do
        ok, sound = play(soundRule({ applySoundKitID = id }))
        check("sound fallback (b): ID " .. tostring(id) .. " plays the default kit", ok == true and isKit(sound, DEFAULT_KIT))
    end
    ok, sound = play(soundRule({ applySoundMediaName = "Gone" }))
    check("sound fallback (b): missing media and no ID plays the default kit", ok == true and isKit(sound, DEFAULT_KIT))

    -- (c) PlaySound refuses the rule's ID (false or an error): the default kit plays; if that is refused too, nothing plays.
    failKit[2468] = true
    ok, sound = play(soundRule({ applySoundKitID = 2468 }))
    check("sound fallback (c): refused ID falls back to the default kit", ok == true and isKit(sound, DEFAULT_KIT))
    failKit[2468] = "error"
    ok, sound = play(soundRule({ applySoundKitID = 2468 }))
    check("sound fallback (c): ID that throws falls back to the default kit", ok == true and isKit(sound, DEFAULT_KIT))
    failKit[2468], failKit[DEFAULT_KIT] = true, true
    ok, sound = play(soundRule({ applySoundKitID = 2468 }))
    check("sound fallback (c): nothing playable returns false", ok == false and sound == nil)
    failKit[DEFAULT_KIT] = nil

    -- (d) sound switched off: nothing plays, even with a broken media name or ID.
    ok, sound = play(soundRule({ applySoundEnabled = false, applySoundMediaName = "Gone", applySoundKitID = 2468 }))
    check("sound fallback (d): sound off plays nothing", ok == false and sound == nil)

    PlaySound = nil
    ok, sound = play(soundRule({ applySoundKitID = 2468 }))
    check("sound fallback: no PlaySound API returns false", ok == false and sound == nil)

    PlaySoundFile, PlaySound, LibStub = oldPlaySoundFile, oldPlaySound, oldLibStub
end

do
    local oldFallback = ns.AuraSoundFallback
    ns.AuraSoundFallback = {
        GetMediaSoundFile = function() return "selected.ogg" end,
        GetNativeSignature = function() return "selected.ogg|Master" end,
        GetRegistrationStatus = function(_, _, signature)
            return { status = "registered", registered = true, signature = signature }
        end,
    }
    local mediaRule = {
        enabled = true, readyEnabled = true, message = "Ready",
        readySoundEnabled = true, readySoundMediaName = "Selected", readySoundChannel = "Master",
    }
    local decision = ns.RuleOutput.Decide(mediaRule, "ready", {
        spellID = 123, values = mediaRule, preview = true, message = "Ready",
    })
    check("preview native-registered media remains shown as playing",
        decision.media.reason == "native-media-registered" and decision.media.native.status == "registered")
    ns.AuraSoundFallback = oldFallback
end

do
    local oldFallback = ns.AuraSoundFallback
    ns.AuraSoundFallback = {
        GetCategorySoundFile = function() return "defensive.ogg" end,
        GetNativeSignature = function() return "defensive.ogg|Master" end,
        GetRegistrationStatus = function()
            return {
                status = "pending", registered = false, actualRegistered = true,
                actualSignature = "defensive.ogg|SFX", reason = "stale-registration",
            }
        end,
    }
    local pendingRule = {
        enabled = true, applyEnabled = true, applyMessage = "Shield",
        alertCategory = "defensive", spellIDs = { 124 },
    }
    local decision = ns.RuleOutput.Decide(pendingRule, "apply", {
        spellID = 124, values = pendingRule, preview = true, message = "Shield",
    })
    check("preview pending native change keeps old registration visible",
        decision.native.status == "pending" and decision.native.actualRegistered == true
        and decision.native.actualSignature == "defensive.ogg|SFX")
    ns.AuraSoundFallback = oldFallback
end

CreateFrame = function()
    local frame = {}
    function frame:RegisterEvent() end
    function frame:RegisterUnitEvent() end
    function frame:SetScript() end
    function frame:UnregisterAllEvents() end
    return frame
end

local aurasSecret = true
C_Secrets = {
    ShouldAurasBeSecret = function() return aurasSecret end,
}

local function clearOutput()
    now = 0
    timerCallbacks = {}
    ttsMessages = {}
    nativeRegistered = false
    aurasSecret = true
    ns._Aura.resetEventState()
end

-- Self-only rule: a successful cast whose ID equals the tracked aura ID and is a self buff announces the player's own effect.
local function makeRule(message)
    return {
        id = "own",
        enabled = true,
        applyEnabled = true,
        spellIDs = { 204018 },
        applyMessage = message or "Protected",
        alertCategory = "defensive",
        voiceID = 8,
        volume = 100,
        speechSpeed = 100,
        applySoundEnabled = false,
        applySoundChannel = "Master",
        screenProfiles = {},
    }
end

local function castSelf(rule, speak, guid)
    WoWraVoxDB = { auras = { rule } }
    C_VoiceChat = speak and {
        SpeakText = function(_, message)
            table.insert(ttsMessages, message)
        end,
    } or nil
    ns._Aura.handleCast("player", guid or "cast-guid", 204018)
    runTimers()
end

clearOutput()
castSelf(makeRule("Protected"), true)
check("own cast announces once", #ttsMessages == 1 and ttsMessages[1] == "Protected")

clearOutput()
castSelf(makeRule("Immune to Magic"), false)
check("missing TTS stays silent (category word is native only)", #ttsMessages == 0)

clearOutput()
aurasSecret = false
castSelf(makeRule("Protected"), true)
check("cast path is silent while auras are readable", #ttsMessages == 0)

-- Same-ID self-buff gate (replaces the removed combat cast map).
clearOutput()
selfBuffIDs[204018] = nil
castSelf(makeRule("Protected"), true)
check("cast of a non-self-buff ID stays silent", #ttsMessages == 0)
selfBuffIDs[204018] = true

-- addonCanSpeak is the single decision "can the addon speak this aura itself?" (WoW calls the ID a self buff).
-- The cast path (handleCast) and the native-category suppression both use it; no learned-spell or preset mapping.
do
    local oldSpellAPI = C_Spell
    check("addonCanSpeak is true for a self-buff ID", ns._Aura.addonCanSpeak(204018) == true)
    selfBuffIDs[204018] = nil
    check("addonCanSpeak is false for a non-self-buff ID", ns._Aura.addonCanSpeak(204018) == false)
    selfBuffIDs[204018] = true
    C_Spell = nil
    check("addonCanSpeak is false without C_Spell.IsSelfBuff", ns._Aura.addonCanSpeak(204018) == false)
    C_Spell = oldSpellAPI
    check("addonCanSpeak is false for an invalid ID", ns._Aura.addonCanSpeak(nil) == false
        and ns._Aura.addonCanSpeak("x") == false)
    check("the old own-cast-path function is gone", ns._Aura.hasUsableOwnCastPath == nil)
end

clearOutput()
local differentID = makeRule("Protected")
differentID.spellIDs = { 31850 }
castSelf(differentID, true)
check("tracked aura ID that differs from the cast ID stays silent", #ttsMessages == 0)

clearOutput()
local doubled = makeRule("Protected")
doubled.spellIDs = { 204018, 204018 }
castSelf(doubled, true)
check("duplicate aura ID in one rule announces once", #ttsMessages == 1)

-- Bundled cast: a preset rule tracks aura 389539 and knows it is started by cast 31884 (rule.castByAuraID).
do
    local function bundledRule()
        local rule = makeRule("Protected")
        rule.spellIDs = { 389539 }
        rule.castByAuraID = { [389539] = 31884 }
        return rule
    end
    local function castID(rule, castSpellID)
        clearOutput()
        WoWraVoxDB = { auras = { rule } }
        C_VoiceChat = { SpeakText = function(_, message) table.insert(ttsMessages, message) end }
        ns._Aura.handleCast("player", "bundle-guid", castSpellID)
        runTimers()
    end
    selfBuffIDs[31884] = true
    castID(bundledRule(), 31884)
    check("cast of the bundled cast ID announces the rule with the aura ID", #ttsMessages == 1 and ttsMessages[1] == "Protected")
    castID(bundledRule(), 389539)
    check("cast of the bare aura ID does not announce a bundled rule", #ttsMessages == 0)
    check("addonCanSpeak follows the cast ID of the bundle", ns._Aura.addonCanSpeak(389539, bundledRule()) == true
        and ns._Aura.addonCanSpeak(389539) == false)
    selfBuffIDs[31884] = nil
    castID(bundledRule(), 31884)
    check("bundled cast stays silent when WoW does not call the cast ID a self buff", #ttsMessages == 0
        and ns._Aura.addonCanSpeak(389539, bundledRule()) == false)
    selfBuffIDs[31884] = true
    local manual = makeRule("Protected")
    manual.spellIDs = { 31884 }
    castID(manual, 31884)
    check("manual rule without a cast map is unchanged: the cast announces its own ID", #ttsMessages == 1)
    selfBuffIDs[31884] = nil
    castID(manual, 31884)
    check("manual rule without a cast map stays silent for a non-self-buff", #ttsMessages == 0)
    clearOutput()
end

-- cueFor: the group cue wins, a group on "none" falls back to the effect's own cue, otherwise "none".
do
    check("cueFor: a set group cue wins over the effect map",
        ns._Aura.cueFor({ alertCategory = "offensive", categoryByAuraID = { [5] = "healing" } }, 5) == "offensive")
    check("cueFor: group none uses the effect's own cue",
        ns._Aura.cueFor({ alertCategory = "none", categoryByAuraID = { [5] = "healing" } }, 5) == "healing")
    check("cueFor: an unlisted effect or a missing map is none",
        ns._Aura.cueFor({ alertCategory = "none", categoryByAuraID = { [5] = "healing" } }, 6) == "none"
        and ns._Aura.cueFor({ alertCategory = "none" }, 5) == "none"
        and ns._Aura.cueFor({ alertCategory = "none", categoryByAuraID = {} }, nil) == "none"
        and ns._Aura.cueFor(nil, 5) == "none")
    check("hasApplyCue: group cue or any per-effect cue",
        ns._Aura.hasApplyCue({ alertCategory = "defensive" }) == true
        and ns._Aura.hasApplyCue({ alertCategory = "none", categoryByAuraID = { [5] = "healing" } }) == true
        and ns._Aura.hasApplyCue({ alertCategory = "none" }) == false
        and ns._Aura.hasApplyCue({ alertCategory = "none", categoryByAuraID = {} }) == false)
end

-- The decision follows the effect's cue: with the native word registered the TTS is suppressed, otherwise it speaks.
do
    local function perEffectRule(group, map)
        local rule = makeRule("Protected")
        rule.alertCategory = group
        rule.categoryByAuraID = map
        return rule
    end
    castSelf(perEffectRule("none", { [204018] = "defensive" }), true)
    check("per-effect cue, word not registered: the addon speaks", #ttsMessages == 1 and ttsMessages[1] == "Protected")
    clearOutput()
    nativeRegistered = true
    castSelf(perEffectRule("none", { [204018] = "defensive" }), true)
    check("per-effect cue, word registered: TTS stays silent", #ttsMessages == 0)
    clearOutput()
    nativeRegistered = true
    castSelf(perEffectRule("none", nil), true)
    check("no group cue and no effect cue: a registered word elsewhere does not mute the addon", #ttsMessages == 1)
    clearOutput()
    nativeRegistered = true
    castSelf(perEffectRule("none", { [999] = "defensive" }), true)
    check("another effect's cue does not mute this effect", #ttsMessages == 1)
    clearOutput()
    nativeRegistered = true
    castSelf(perEffectRule("defensive", { [204018] = "offensive" }), true)
    check("a set group cue still decides for every effect (native word is defensive)", #ttsMessages == 0)
    clearOutput()
end

-- {spell}: the name of the aura that fired; a placeholder without a name stays as typed.
do
    check("format keeps {spell} without a context and fills it from one",
        ns.formatRuleNotificationMessage({}, "{spell} up") == "{spell} up"
        and ns.formatRuleNotificationMessage({}, "{Spell} up", { spell = "Sentinel" }) == "Sentinel up"
        and ns.formatRuleNotificationMessage({}, "{spell} up", {}) == "{spell} up")
    C_Spell.GetSpellName = function(spellID) return spellID == 204018 and "Aura Mastery" or nil end
    clearOutput()
    castSelf((function() local rule = makeRule("{spell} ready"); rule.alertCategory = "none"; return rule end)(), true)
    check("an aura event speaks {spell} as the aura's name", #ttsMessages == 1 and ttsMessages[1] == "Aura Mastery ready",
        tostring(ttsMessages[1]))
    check("spellContext: name, or nil when the name is unreadable",
        ns._Aura.spellContext(204018).spell == "Aura Mastery" and ns._Aura.spellContext(5) == nil
        and ns._Aura.spellContext(nil) == nil)
    check("editor tests resolve {spell} against the first trigger",
        ns.previewContext({ spellIDs = { 204018 } }).spell == "Aura Mastery" and ns.previewContext({}) == nil)
    C_Spell.GetSpellName = nil
    clearOutput()
    castSelf((function() local rule = makeRule("{spell} ready"); rule.alertCategory = "none"; return rule end)(), true)
    check("without a spell name the placeholder stays", #ttsMessages == 1 and ttsMessages[1] == "{spell} ready",
        tostring(ttsMessages[1]))
    clearOutput()
end

clearOutput()
C_Spell = nil
castSelf(makeRule("Protected"), true)
check("missing C_Spell.IsSelfBuff stays silent", #ttsMessages == 0)
C_Spell = { IsSelfBuff = function(spellID) return selfBuffIDs[spellID] == true end }

-- DebugReport is optional: announcing, cast and aura events must work when it is not loaded.
do
    local realReport, realHandleEvent = ns.DebugReport, ns.SkillTracking.HandleEvent
    ns.DebugReport = nil
    ns.SkillTracking.HandleEvent = function() end
    clearOutput()
    local ok, err = pcall(castSelf, makeRule("Protected"), true)
    check("announcing works without DebugReport", ok and #ttsMessages == 1, tostring(err))
    WoWraVoxDB = { auras = { makeRule("Protected") } }
    ok, err = pcall(ns.onEvent, ns.eventFrame, "UNIT_SPELLCAST_SUCCEEDED", "player", "guard-guid", 204018)
    check("cast event works without DebugReport", ok, tostring(err))
    runTimers()
    clearOutput()
    ns.DebugReport = realReport
    ns.SkillTracking.HandleEvent = realHandleEvent
end

-- A report callback that throws must not block spell handling or its announcement.
do
    local realReport, realHandleEvent = ns.DebugReport, ns.SkillTracking.HandleEvent
    local calls = { cast = 0, notify = 0 }
    ns.DebugReport = {
        NoteCast = function() calls.cast = calls.cast + 1; error("injected cast diagnostic failure") end,
        NoteNotify = function() calls.notify = calls.notify + 1; error("injected notification diagnostic failure") end,
        NoteAura = function() error("injected aura diagnostic failure") end,
    }
    ns.SkillTracking.HandleEvent = function() end
    C_Secrets = { ShouldAurasBeSecret = function() return true end }
    selfBuffIDs[204018] = true
    clearOutput()
    WoWraVoxDB = { auras = { makeRule("Protected") } }
    local ok, err = pcall(ns.onEvent, ns.eventFrame, "UNIT_SPELLCAST_SUCCEEDED", "player", "throwing-report-guid", 204018)
    runTimers()
    check("throwing NoteCast and NoteNotify callbacks cannot block announcements",
        ok and calls.cast == 1 and calls.notify == 1 and #ttsMessages == 1 and ttsMessages[1] == "Protected", tostring(err))
    ns.DebugReport = realReport
    ns.SkillTracking.HandleEvent = realHandleEvent
    clearOutput()
end

-- Old combat cast map fields are dropped silently when a rule is normalized.
local legacyMap = { combatCastByAuraID = { [31850] = 31850 }, defensiveMappingVersion = 1 }
ns.normalizeTargetRule(legacyMap)
check("legacy combat cast map fields are discarded",
    legacyMap.combatCastByAuraID == nil and legacyMap.defensiveMappingVersion == nil)
check("combat cast map functions are gone", ns._Aura.parseCombatCastMap == nil
    and ns._Aura.formatCombatCastMap == nil and ns._Aura.auraCastMapsEqual == nil
    and ns._Aura.normalizeAuraCastMap == nil and ns._Aura.migrateDefensiveAuraRule == nil)

clearOutput()
C_Secrets = nil
InCombatLockdown = function() return true end
check("aurasAreSecret falls back to combat lockdown", ns._Aura.aurasAreSecret() == true)
InCombatLockdown = function() return false end
check("aurasAreSecret falls back to false outside combat", ns._Aura.aurasAreSecret() == false)

-- Restriction check: auras AND cooldowns; an API that exists but fails, answers a non-boolean or a secret value counts as
-- restricted (fail closed); only a missing API falls back to combat lockdown. MOCKED: C_Secrets, issecretvalue.
do
    local savedSecretCheck, secretToken = issecretvalue, {}
    issecretvalue = function(value) return value == secretToken end
    local function ask(auras, cooldowns, combat)
        C_Secrets = { ShouldAurasBeSecret = auras, ShouldCooldownsBeSecret = cooldowns }
        InCombatLockdown = function() return combat end
        return ns._Aura.aurasAreSecret()
    end
    local function answer(value) return function() return value end end
    local function failing() error("API error") end
    check("restriction: both readable and false is not restricted", ask(answer(false), answer(false), true) == false)
    check("restriction: restricted cooldowns alone restrict", ask(answer(false), answer(true), false) == true)
    check("restriction: restricted auras alone restrict", ask(answer(true), answer(false), false) == true)
    check("restriction: a failing cooldown API is restricted", ask(answer(false), failing, false) == true)
    check("restriction: a failing aura API is restricted", ask(failing, answer(false), false) == true)
    check("restriction: a non-boolean answer is restricted", ask(answer(false), answer(nil), false) == true
        and ask(answer("no"), answer(false), false) == true)
    check("restriction: a secret answer is restricted", ask(answer(false), answer(secretToken), false) == true)
    check("restriction: with the cooldown API missing, the aura answer decides",
        ask(answer(false), nil, true) == false and ask(answer(true), nil, false) == true)
    check("restriction: with the aura API missing, the cooldown answer decides", ask(nil, answer(false), true) == false)
    check("restriction: a missing API in the table falls back to combat lockdown",
        ask(nil, nil, true) == true and ask(nil, nil, false) == false)
    issecretvalue = savedSecretCheck

    runTimers()
    local realRefresh = ns.AuraSoundFallback.Refresh
    ns.AuraSoundFallback.Refresh = function() end -- the sync that the event queues ends in a sound refresh
    local before = #timerCallbacks
    local ok, err = pcall(ns.onEvent, ns.eventFrame, "ADDON_RESTRICTION_STATE_CHANGED")
    check("ADDON_RESTRICTION_STATE_CHANGED queues an aura sync", ok and #timerCallbacks == before + 1, tostring(err))
    runTimers()
    ns.AuraSoundFallback.Refresh = realRefresh
    C_Secrets = nil
    InCombatLockdown = function() return false end
end

-- Removed foreign-target feature: old saved fields are dropped and no target API remains.
local legacy = { autoAnnounceTarget = true, otherTargetMessage = "x {target}", targetMessage = "y" }
ns.normalizeTargetRule(legacy)
check("legacy target fields are discarded",
    legacy.autoAnnounceTarget == nil and legacy.otherTargetMessage == nil and legacy.targetMessage == nil)
check("target path is gone", ns._Aura.handleTargetCastSent == nil and ns._Aura.resetTargetState == nil)

-- TTS coalescer: same voice/volume/rate in one frame -> one SpeakText, other voices stay separate.
local ttsCalls = {}
local function useRecordingTTS()
    ttsCalls = {}
    C_VoiceChat = {
        SpeakText = function(voiceID, message, rate, volume, overlap)
            table.insert(ttsCalls, { voice = voiceID, text = message, rate = rate, volume = volume, overlap = overlap })
        end,
    }
end

clearOutput()
useRecordingTTS()
check("queueTTS reports accepted/queued", select(2, ns._Aura.queueTTS(8, "One", 100, 100)) == "queued")
ns._Aura.queueTTS(8, "Two", 100, 100)
ns._Aura.queueTTS(9, "Other voice", 100, 100)
ns._Aura.queueTTS(8, "Three!", 100, 100)
ns._Aura.queueTTS(8, "Four", 100, 100)
check("nothing speaks before the frame ends", #ttsCalls == 0)
runTimers()
check("same-frame messages become one call per voice", #ttsCalls == 2, "calls=" .. #ttsCalls)
check("joined in arrival order, no double punctuation",
    ttsCalls[1].text == "One. Two. Three! Four" and ttsCalls[1].voice == 8, ttsCalls[1].text)
check("other voice keeps its own call", ttsCalls[2].text == "Other voice" and ttsCalls[2].voice == 9)
check("coalesced call is not overlapping", ttsCalls[1].overlap == false and ttsCalls[1].volume == 100)
ns._Aura.queueTTS(8, "Later", 100, 100)
runTimers()
check("next frame starts a fresh batch", #ttsCalls == 3 and ttsCalls[3].text == "Later")
check("empty message is rejected synchronously", ns._Aura.queueTTS(8, "  ", 100, 100) == false)
C_VoiceChat = nil
check("missing API is rejected synchronously", ns._Aura.queueTTS(8, "x", 100, 100) == false)

-- Two rules answering the same cast in one frame -> one call.
C_Secrets = { ShouldAurasBeSecret = function() return aurasSecret end }
clearOutput()
useRecordingTTS()
local ruleA, ruleB = makeRule("Protected"), makeRule("Shielded")
ruleB.id = "own2"
WoWraVoxDB = { auras = { ruleA, ruleB } }
ns._Aura.handleCast("player", "guid-multi", 204018)
runTimers()
check("two rules, one frame: single joined call", #ttsCalls == 1 and ttsCalls[1].text == "Protected. Shielded",
    #ttsCalls .. " " .. tostring(ttsCalls[1] and ttsCalls[1].text))

-- A rejected deferred SpeakText is logged and nothing else happens (no addon-side category cue).
clearOutput()
C_VoiceChat = { SpeakText = function() error("rejected") end }
WoWraVoxDB = { auras = { makeRule("Protected") } }
ns._Aura.handleCast("player", "guid-fail", 204018)
runTimers()
check("deferred SpeakText failure is survived silently", #ttsMessages == 0)

-- Debug trace: events registered only with debug on; TTS-CALL / TTS-START delta / FAILED logged.
local logs, registered = {}, {}
ns.AuraSoundFallback.Log = function(category, message) table.insert(logs, category .. " " .. message) end
ns.eventFrame = {
    RegisterEvent = function(_, name) registered[name] = true end,
    UnregisterEvent = function(_, name) registered[name] = nil end,
}
local function countLogs(prefix)
    local n = 0
    for _, line in ipairs(logs) do if line:sub(1, #prefix) == prefix then n = n + 1 end end
    return n
end
clearOutput()
useRecordingTTS()
ns._Aura.queueTTS(8, "Quiet", 100, 100)
runTimers()
check("debug off: no events, no TTS-CALL", next(registered) == nil and countLogs("TTS-CALL") == 0)
ns.AuraSoundFallback.debugEnabled = true
now = 10
ns._Aura.queueTTS(8, "Traced", 100, 100)
runTimers()
check("debug on: playback events registered", registered.VOICE_CHAT_TTS_PLAYBACK_STARTED
    and registered.VOICE_CHAT_TTS_PLAYBACK_FINISHED and registered.VOICE_CHAT_TTS_PLAYBACK_FAILED)
check("debug on: TTS-CALL logged", countLogs("TTS-CALL t=10.000") == 1)
now = 10.25
ns._Aura.onTTSEvent("VOICE_CHAT_TTS_PLAYBACK_STARTED", 3)
check("TTS-START logs delta to the call", countLogs("TTS-START +250 ms") == 1, table.concat(logs, " | "))
now = 11
ns._Aura.onTTSEvent("VOICE_CHAT_TTS_PLAYBACK_FINISHED", 3)
ns._Aura.onTTSEvent("VOICE_CHAT_TTS_PLAYBACK_FAILED", 4, 2)
check("FINISHED and FAILED are logged", countLogs("TTS-FINISHED") == 1 and countLogs("TTS-FAILED utterance=4 status=2") == 1)
ns.AuraSoundFallback.debugEnabled = false
ns._Aura.onTTSEvent("VOICE_CHAT_TTS_PLAYBACK_STARTED", 5)
check("debug turned off: next event unregisters", next(registered) == nil and countLogs("TTS-START") == 1)

-- Item rule re-targeting: no false Ready, message follows only the generated default.
local equipped = { [13] = 111, [14] = 222 }
local itemCooldown = { [13] = { 90, 30 }, [14] = { 0, 0 } }
GetInventoryItemID = function(_, slot) return equipped[slot] end
GetInventoryItemCooldown = function(_, slot) return itemCooldown[slot][1], itemCooldown[slot][2], 1 end
local function makeItemRule()
    return {
        id = "item", enabled = true, members = { { itemID = 111 } }, name = "Alpha", message = "Alpha ready",
        readyEnabled = true, alertCategory = "none", voiceID = 8, volume = 100, speechSpeed = 100,
        readySoundEnabled = false, screenProfiles = {},
    }
end
local function itemCycle(retarget)
    clearOutput()
    useRecordingTTS()
    now = 100
    itemCooldown[13] = { 90, 30 }
    local rule = makeItemRule()
    ns.checkItemRule(rule)
    if retarget then ns.retargetItemRule(rule, 1, 222, "Beta", "icon") end
    now = 125
    itemCooldown[13] = { 0, 0 }
    ns.checkItemRule(rule)
    runTimers()
    return rule
end
itemCycle(false)
check("control: cooldown end announces Ready once", #ttsCalls == 1 and ttsCalls[1].text == "Alpha ready")
local retargeted = itemCycle(true)
check("re-targeted rule gets no Ready for the new item", #ttsCalls == 0, ttsCalls[1] and ttsCalls[1].text)
check("rule now points at the new item", retargeted.members[1].itemID == 222 and retargeted.name == "Beta" and retargeted.icon == "icon")
check("generated message follows the item", retargeted.message == "Beta ready")
local custom = makeItemRule()
custom.message = "Trinket up!"
ns.retargetItemRule(custom, 1, 222, "Beta")
check("custom message is kept", custom.message == "Trinket up!")
local starter = { starter = "trinket", members = {}, name = "Add a trinket", message = "" }
ns.retargetItemRule(starter, 1, 222, "Beta")
check("starter fill sets itemID, message and clears starter",
    starter.members[1].itemID == 222 and starter.message == "Beta ready" and starter.starter == nil)

-- Slot mode: a slot member watches whatever sits in its slotID.
local function makeSlotRule(message)
    local rule = makeItemRule()
    rule.members = { { itemID = 111, slotID = 13 } }
    rule.message = message or "{slot} ready"
    return rule
end
local function slotSetup()
    clearOutput()
    useRecordingTTS()
    equipped[13], equipped[14] = 111, 222
    itemCooldown[13], itemCooldown[14] = { 0, 0 }, { 0, 0 }
end
local function step(rule, at, cooldown, slotItem)
    now = at
    if slotItem ~= nil then equipped[13] = slotItem or nil end
    itemCooldown[13] = cooldown
    ns.checkItemRule(rule)
    runTimers()
end

slotSetup()
local slotRule = makeSlotRule()
step(slotRule, 100, { 90, 30 })
step(slotRule, 125, { 0, 0 })
check("slot rule announces Ready exactly once after the cooldown", #ttsCalls == 1 and ttsCalls[1].text == "Trinket 1 ready")
step(slotRule, 126, { 0, 0 })
check("slot rule does not repeat Ready", #ttsCalls == 1)

slotSetup()
slotRule = makeSlotRule()
step(slotRule, 100, { 90, 30 })
step(slotRule, 110, { 0, 0 }, 333)
step(slotRule, 125, { 0, 0 })
check("swap mid-cooldown: no Ready for the new item", #ttsCalls == 0, ttsCalls[1] and ttsCalls[1].text)
check("swap updates the last seen item", slotRule.members[1].itemID == 333 and slotRule.members[1].slotID == 13)
check("slot swap keeps a custom or slot-default message", slotRule.message == "{slot} ready")

slotSetup()
slotRule = makeSlotRule()
step(slotRule, 100, { 90, 30 })
step(slotRule, 110, { 109, 30 }, 333)  -- new item shows its equip lockout
step(slotRule, 141, { 0, 0 })
check("equip lockout of the swapped-in item is never announced", #ttsCalls == 0, ttsCalls[1] and ttsCalls[1].text)
step(slotRule, 150, { 148, 60 })
step(slotRule, 209, { 0, 0 })
check("a real use after the swap is announced once", #ttsCalls == 1 and ttsCalls[1].text == "Trinket 1 ready")

slotSetup()
slotRule = makeSlotRule()
step(slotRule, 100, { 90, 30 })
step(slotRule, 110, { 0, 0 }, 333)
step(slotRule, 125, { 0, 0 })
check("swap to an item without cooldown stays silent", #ttsCalls == 0)

slotSetup()
slotRule = makeSlotRule()
step(slotRule, 100, { 90, 30 })
step(slotRule, 110, { 90, 30 }, false)
step(slotRule, 125, { 0, 0 })
check("empty slot stays silent and drops the state", #ttsCalls == 0)
step(slotRule, 130, { 0, 0 }, 111)
check("refilled slot starts a fresh baseline without Ready", #ttsCalls == 0)

slotSetup()
local idRule = makeItemRule()
step(idRule, 100, { 90, 30 })
equipped[13] = 333
step(idRule, 125, { 0, 0 })
check("ID rule stays tied to its item (not equipped = silent)", #ttsCalls == 0 and idRule.members[1].itemID == 111 and idRule.members[1].slotID == nil)

slotSetup()
local disabledSlot = makeSlotRule()
disabledSlot.enabled = false
step(disabledSlot, 100, { 90, 30 })
step(disabledSlot, 125, { 0, 0 })
check("disabled slot rule is silent", #ttsCalls == 0)

-- Slot helpers: normalization, duplicates, retarget into / out of slot mode.
check("normalizeSlotID accepts 1..19 integers only",
    ns.normalizeSlotID(13) == 13 and ns.normalizeSlotID("14") == 14 and ns.normalizeSlotID(0) == nil
    and ns.normalizeSlotID(20) == nil and ns.normalizeSlotID(13.5) == nil and ns.normalizeSlotID(nil) == nil
    and ns.normalizeSlotID("x") == nil)
check("slot member duplicates by slot only", ns.itemRuleIsDuplicate({ members = { { slotID = 13, itemID = 5 } } }, 999, 13, true)
    and not ns.itemRuleIsDuplicate({ members = { { slotID = 14, itemID = 5 } } }, 5, 13, true)
    and not ns.itemRuleIsDuplicate({ members = { { itemID = 5 } } }, 5, 13, true))
check("item member duplicates by item, ignoring slot members",
    ns.itemRuleIsDuplicate({ members = { { itemID = 5 } } }, 5, 13, false)
    and not ns.itemRuleIsDuplicate({ members = { { slotID = 13, itemID = 5 } } }, 5, 13, false))
check("slot names for the trinket slots", ns.slotName(13) == "Trinket 1" and ns.slotName(14) == "Trinket 2"
    and ns.slotName(1) == "Slot 1")
local toSlot = makeItemRule()
ns.retargetItemRule(toSlot, 1, 222, "Beta", "icon", 14)
check("retarget into slot mode switches the generated message to the slot default",
    toSlot.members[1].slotID == 14 and toSlot.message == "{slot} ready" and toSlot.members[1].itemID == 222)
ns.retargetItemRule(toSlot, 1, 111, "Alpha", "icon", nil)
check("retarget out of slot mode restores the item default",
    toSlot.members[1].slotID == nil and toSlot.message == "Alpha ready")
check("pickerTracksSlot is off without a picker prompt", ns.pickerTracksSlot(13) == false)

-- Item groups: one rule, several members (fixed items or slots), one cooldown cycle per member.
do
    local itemNames = { [111] = "Alpha", [222] = "Beta", [333] = "Gamma" }
    GetItemInfo = function(id) return itemNames[id] end
    GetInventoryItemTexture = function(_, slot) return equipped[slot] and ("icon" .. equipped[slot]) or nil end
    local screenShown = {}
    local realShowScreenText = ns.showScreenText
    ns.showScreenText = function(_, eventKey, text) table.insert(screenShown, eventKey .. ":" .. text); return true end

    -- Migration of the old one-item/one-slot rule fields.
    local legacyItem = { itemID = 111, name = "Alpha" }
    ns.normalizeItemRule(legacyItem)
    check("migration: item rule becomes one fixed-item member",
        #legacyItem.members == 1 and legacyItem.members[1].itemID == 111 and legacyItem.members[1].slotID == nil
        and legacyItem.itemID == nil and legacyItem.slotID == nil)
    local legacySlot = { itemID = 111, slotID = 13 }
    ns.normalizeItemRule(legacySlot)
    check("migration: slot rule becomes one slot member keeping the last seen item",
        #legacySlot.members == 1 and legacySlot.members[1].slotID == 13 and legacySlot.members[1].itemID == 111
        and legacySlot.slotID == nil)
    local legacyStarter = { starter = "trinket", itemID = 0, name = "Add a trinket" }
    ns.normalizeItemRule(legacyStarter)
    check("migration: unfilled starter keeps an empty member list", #legacyStarter.members == 0
        and ns.isEmptyStarter(legacyStarter) and #ns.itemMembers({}) == 0)
    local again = { members = { { itemID = 111 }, { slotID = 13, itemID = 5 } }, name = "G" }
    ns.normalizeItemRule(again)
    local firstPass = again.members[1]
    ns.normalizeItemRule(again)
    check("migration is idempotent", #again.members == 2 and again.members[1] == firstPass
        and again.members[2].slotID == 13 and again.itemID == nil)
    local messy = { members = { { itemID = 1 }, { itemID = 1 }, { slotID = 13 }, { slotID = 13, itemID = 2 },
        { slotID = 99, itemID = 7 }, { itemID = 0 }, "x" } }
    ns.normalizeItemRule(messy)
    check("normalizing drops duplicates and invalid members, an out-of-range slot becomes a fixed item",
        #messy.members == 3 and messy.members[1].itemID == 1 and messy.members[2].slotID == 13
        and messy.members[3].itemID == 7 and messy.members[3].slotID == nil)

    -- Group of two trinket slots.
    local function makeGroup(message)
        local rule = makeItemRule()
        rule.members = { { itemID = 111, slotID = 13 }, { itemID = 222, slotID = 14 } }
        rule.message = message or "{item} ready"
        return rule
    end
    local function groupSetup()
        clearOutput()
        useRecordingTTS()
        screenShown = {}
        equipped[13], equipped[14] = 111, 222
        itemCooldown[13], itemCooldown[14] = { 0, 0 }, { 0, 0 }
    end
    local function gstep(rule, at, c13, c14, swap13)
        now = at
        if swap13 then equipped[13] = swap13 end
        itemCooldown[13], itemCooldown[14] = c13, c14
        ns.checkItemRule(rule)
        runTimers()
    end

    groupSetup()
    local group = makeGroup()
    gstep(group, 100, { 90, 30 }, { 95, 60 })
    gstep(group, 126, { 0, 0 }, { 95, 60 })
    check("group: first member announces with its own name", #ttsCalls == 1 and ttsCalls[1].text == "Alpha ready",
        ttsCalls[1] and ttsCalls[1].text)
    gstep(group, 127, { 0, 0 }, { 95, 60 })
    gstep(group, 156, { 0, 0 }, { 0, 0 })
    check("group: second member announces separately, once", #ttsCalls == 2 and ttsCalls[2].text == "Beta ready",
        ttsCalls[2] and ttsCalls[2].text)
    gstep(group, 157, { 0, 0 }, { 0, 0 })
    check("group: no repeat after both announced", #ttsCalls == 2)

    groupSetup()
    group = makeGroup()
    gstep(group, 100, { 90, 30 }, { 90, 30 })
    gstep(group, 125, { 0, 0 }, { 0, 0 })
    check("group: members ready in the same frame become one coalesced call",
        #ttsCalls == 1 and ttsCalls[1].text == "Alpha ready. Beta ready", ttsCalls[1] and ttsCalls[1].text)

    -- Wildcards in spoken and on-screen text.
    groupSetup()
    group = makeGroup("{slot} / {SLOT} / {Item} / {foo} / 100%d")
    group.screenProfiles = { ready = { enabled = true, text = "{item} up ({slot})" } }
    gstep(group, 100, { 90, 30 }, { 95, 60 })
    gstep(group, 126, { 0, 0 }, { 95, 60 })
    check("wildcards: case-insensitive, unknown and percent text stay literal",
        #ttsCalls == 1 and ttsCalls[1].text == "Trinket 1 / Trinket 1 / Alpha / {foo} / 100%d", ttsCalls[1] and ttsCalls[1].text)
    check("wildcards: on-screen text resolves with the member that became ready",
        #screenShown == 1 and screenShown[1] == "ready:Alpha up (Trinket 1)", screenShown[1])
    check("wildcards: nil context leaves the text alone",
        ns.formatRuleNotificationMessage(group, "{item} x") == "{item} x"
        and ns.formatRuleNotificationMessage(group, "{item} {slot}", { item = "A" }) == "A {slot}")

    groupSetup()
    group = makeGroup("Trinket ready")
    gstep(group, 100, { 90, 30 }, { 95, 60 })
    gstep(group, 126, { 0, 0 }, { 95, 60 })
    gstep(group, 156, { 0, 0 }, { 0, 0 })
    check("fixed text is spoken once per member without names",
        #ttsCalls == 2 and ttsCalls[1].text == "Trinket ready" and ttsCalls[2].text == "Trinket ready")

    -- A swap in one slot never touches the other member.
    groupSetup()
    group = makeGroup()
    gstep(group, 100, { 90, 30 }, { 95, 60 })
    gstep(group, 110, { 109, 30 }, { 95, 60 }, 333)
    gstep(group, 140, { 0, 0 }, { 95, 60 })
    check("swap in slot A: the new item's equip lockout stays silent", #ttsCalls == 0, ttsCalls[1] and ttsCalls[1].text)
    gstep(group, 156, { 0, 0 }, { 0, 0 })
    check("swap in slot A does not disturb slot B's announcement",
        #ttsCalls == 1 and ttsCalls[1].text == "Beta ready", ttsCalls[1] and ttsCalls[1].text)
    check("swap updates only member A's last seen item",
        group.members[1].itemID == 333 and group.members[2].itemID == 222 and group.name == "Gamma")

    -- Removing a member drops only its cycle.
    groupSetup()
    group = makeGroup()
    gstep(group, 100, { 90, 30 }, { 95, 60 })
    check("removing a member succeeds and keeps the other", ns.removeItemMember(group, 1) == true
        and #group.members == 1 and group.members[1].slotID == 14)
    check("the rule shows the remaining member after removing the first one",
        group.name == "Beta" and group.icon == "icon222", tostring(group.name) .. "/" .. tostring(group.icon))
    gstep(group, 126, { 0, 0 }, { 95, 60 })
    check("removed member is silent", #ttsCalls == 0)
    gstep(group, 156, { 0, 0 }, { 0, 0 })
    check("remaining member keeps its cycle and announces", #ttsCalls == 1 and ttsCalls[1].text == "Beta ready",
        ttsCalls[1] and ttsCalls[1].text)
    local removedLast, why = ns.removeItemMember(group, 1)
    check("the last member cannot be removed", removedLast == false and why == "last" and #group.members == 1)

    -- Add / duplicate / default text.
    local solo = makeItemRule()
    solo.members = { { itemID = 111, slotID = 13 } }
    solo.message = "{slot} ready"
    check("adding a duplicate slot is refused", ns.addItemMember(solo, { slotID = 13, itemID = 999 }) == false
        and #solo.members == 1 and solo.message == "{slot} ready")
    check("adding a second member switches the generated default to {item} ready",
        ns.addItemMember(solo, { slotID = 14, itemID = 222 }) == true and #solo.members == 2 and solo.message == "{item} ready")
    check("a fixed item twice is refused, a slot member's last seen item does not count",
        ns.addItemMember(solo, { itemID = 555 }) == true and ns.addItemMember(solo, { itemID = 555 }) == false
        and ns.addItemMember(solo, { itemID = 111 }) == true and #solo.members == 4)
    local named = makeItemRule()
    check("generated item default switches too", ns.addItemMember(named, { itemID = 222 }) == true and named.message == "{item} ready")
    local custom2 = makeItemRule()
    custom2.message = "Trinket up!"
    ns.addItemMember(custom2, { itemID = 222 })
    check("a custom text stays when a member is added", custom2.message == "Trinket up!")

    -- Item <-> slot per member.
    local modes = makeItemRule()
    modes.members = { { itemID = 111 } }
    equipped[13], equipped[14] = 111, 222
    check("item member to slot mode takes the slot it sits in",
        ns.setItemMemberMode(modes, 1, true) == true and modes.members[1].slotID == 13 and modes.message == "{slot} ready")
    check("slot member back to item mode keeps the carried item",
        ns.setItemMemberMode(modes, 1, false) == true and modes.members[1].slotID == nil
        and modes.members[1].itemID == 111 and modes.message == "Alpha ready")
    equipped[13] = 333
    local okMode, whyMode = ns.setItemMemberMode(modes, 1, true)
    check("item to slot mode needs the item equipped", okMode == false and whyMode == "not-equipped"
        and modes.members[1].slotID == nil)
    equipped[13] = 111

    -- Retarget: only the first member speaks for the rule.
    local multi = makeGroup()
    ns.retargetItemRule(multi, 2, 333, "Gamma", "iconG", 14)
    check("retargeting member 2 leaves rule name, icon and message alone",
        multi.members[2].itemID == 333 and multi.name == "Alpha" and multi.icon == nil and multi.message == "{item} ready")
    ns.retargetItemRule(multi, 1, 333, "Gamma", "iconG", 13)
    check("retargeting member 1 renames the rule after the slot", multi.name == "Trinket 1" and multi.icon == "iconG"
        and multi.members[1].itemID == 333 and multi.message == "{item} ready")

    -- Context helper for previews.
    equipped[13], equipped[14] = 111, 222
    local ctx = ns.itemRuleContext(makeGroup())
    check("preview context resolves the first member", ctx.item == "Alpha" and ctx.slot == "Trinket 1")
    check("rules without members have no preview context", ns.previewContext({ spellIDs = {} }) == nil)
    ns.showScreenText = realShowScreenText
end

-- Item scan throttle (queueItemScan: one scan per 0.3 s, trailing), timers stay unthrottled, and the reused
-- cooldown reading table. The harness runTimers above ignores delays, so this block uses its own queue that
-- honours them and walks the clock forward with runDue().
do
    local realDB, realScan, realAfter, realLast, realNow = WoWraVoxDB, ns.scanItemRules, C_Timer.After, ns.itemScanLast, now
    local queue, scanTimes = {}, {}
    local function runDue(to)
        while true do
            local pick
            for index, item in ipairs(queue) do
                -- 1e-9: 349.8 + 0.1 is 349.90000000000003 in doubles; a timer due at 349.9 must still run first.
                if item.at <= to + 1e-9 and (not pick or item.at < queue[pick].at) then pick = index end
            end
            if not pick then break end
            local item = table.remove(queue, pick)
            now = item.at
            item.fn()
        end
        now = to
    end
    C_Timer.After = function(delay, callback) table.insert(queue, { at = now + (delay or 0), fn = callback }) end
    WoWraVoxDB = { items = {}, auras = {}, skills = {} }
    ns.scanItemRules = function() table.insert(scanTimes, now); return realScan() end
    realScan()  -- clears an itemScanPending left over by earlier tests
    ns.itemScanLast = nil
    scanTimes = {}

    -- (a) A burst inside 0.1 s gives one scan; a request inside the 0.3 s window waits for the window end.
    now = 200
    ns.queueItemScan(0.05)
    now = 200.02; ns.queueItemScan(0.1)
    now = 200.04; ns.queueItemScan(0.05)
    runDue(200.06)
    check("throttle: a burst inside 0.1 s gives one scan at the first request's delay",
        #scanTimes == 1 and math.abs(scanTimes[1] - 200.05) < 1e-9, table.concat(scanTimes, ","))
    now = 200.07; ns.queueItemScan(0.1)
    now = 200.08; ns.queueItemScan(0.05)
    runDue(201)
    check("throttle: the last request inside the window runs at the window end (0.3 s after the last scan)",
        #scanTimes == 2 and math.abs(scanTimes[2] - 200.35) < 1e-9, table.concat(scanTimes, ","))
    now = 205; ns.queueItemScan(0.1)
    runDue(206)
    check("throttle: a request after the window keeps its own delay", #scanTimes == 3 and math.abs(scanTimes[3] - 205.1) < 1e-9,
        table.concat(scanTimes, ","))

    -- (b) A cooldown-end timer is not delayed by a scan that was just throttled.
    slotSetup()
    local rb = makeItemRule()
    WoWraVoxDB.items = { rb }
    scanTimes = {}
    now = 300
    itemCooldown[13] = { 320, 30 }
    ns.checkItemRule(rb)  -- cycle 320..350, ready timer due at 350.1
    now = 349.8; ns.queueItemScan(0.1)     -- scan at 349.9
    runDue(349.9)
    now = 349.95; ns.queueItemScan(0.05)   -- throttled: scan would wait until 350.2
    runDue(350.15)
    check("timer: cooldown-end Ready fires at 350.1 although a scan is throttled to 350.2",
        #ttsCalls == 1 and ttsCalls[1].text == "Alpha ready" and #scanTimes == 1, table.concat(scanTimes, ",") .. " tts=" .. #ttsCalls)
    runDue(351)
    check("timer: the throttled scan still runs afterwards at 350.2", #scanTimes == 2 and math.abs(scanTimes[2] - 350.2) < 1e-9,
        table.concat(scanTimes, ",") .. " queued=" .. #queue)

    -- (c) A cooldown storm (BAG_UPDATE_COOLDOWN every 0.05 s for 40 s): one cycle start, exactly one Ready.
    slotSetup()
    local rc = makeItemRule()
    WoWraVoxDB.items = { rc }
    local key = ns.memberKey(rc.members[1])
    itemCooldown[13] = { 400, 30 }
    scanTimes = {}
    local firstState, midState
    for i = 0, 800 do
        local t = 400 + i * 0.05
        runDue(t)
        now = t
        ns.queueItemScan(0.05)
        if i == 4 then firstState = ns.itemState(rc, key) end
        if i == 400 then midState = ns.itemState(rc, key) end
    end
    runDue(445)
    check("storm: exactly one Ready for the cooldown", #ttsCalls == 1 and ttsCalls[1].text == "Alpha ready",
        tostring(#ttsCalls))
    check("storm: the cycle starts once (same state object mid-cooldown, 400..430)",
        firstState ~= nil and midState == firstState and firstState.cycleStart == 400 and firstState.cooldownEnd == 430)
    check("storm: the cycle is cleared after Ready", ns.itemState(rc, key) == nil)
    local spacedOut = true
    for k = 2, #scanTimes do
        if scanTimes[k] - scanTimes[k - 1] < 0.3 - 1e-9 then spacedOut = false end
    end
    check("storm: scans are at least 0.3 s apart", spacedOut and #scanTimes >= 130 and #scanTimes <= 136,
        "scans=" .. #scanTimes)

    -- (d) The reused reading table: two consecutive reads, and per-member state for two trinkets.
    slotSetup()
    itemCooldown[13], itemCooldown[14] = { 90, 30 }, { 95, 60 }
    now = 100
    local r13 = ns.readEquippedItemCooldown(13, 111)
    local v13 = { r13.startTime, r13.duration, r13.source }
    local r14 = ns.readEquippedItemCooldown(14, 222)
    check("reading reuse: trinket 1 values copied before the next read are intact, trinket 2 reads its own",
        v13[1] == 90 and v13[2] == 30 and v13[3] == "inventory" and r14.startTime == 95 and r14.duration == 60
        and r14.source == "inventory")
    local realGetCooldown = GetInventoryItemCooldown
    GetInventoryItemCooldown = function() return nil end
    local unreadable = ns.readEquippedItemCooldown(13, 111)
    GetInventoryItemCooldown = realGetCooldown
    check("reading reuse: an unreadable read returns nil, not the previous values", unreadable == nil)
    local trinkets = makeItemRule()
    trinkets.members = { { itemID = 111, slotID = 13 }, { itemID = 222, slotID = 14 } }
    ns.checkItemRule(trinkets)
    local s13, s14 = ns.itemState(trinkets, "s13"), ns.itemState(trinkets, "s14")
    check("reading reuse: each trinket keeps its own cycle",
        s13 and s14 and s13.cycleStart == 90 and s13.cooldownEnd == 120 and s14.cycleStart == 95 and s14.cooldownEnd == 155)

    -- (e) Early exit: an empty item list checks nothing.
    local checked, realCheck = 0, ns.checkItemRule
    ns.checkItemRule = function() checked = checked + 1 end
    WoWraVoxDB.items = {}
    ns.scanItemRules()
    local emptyChecks = checked
    WoWraVoxDB.items = { rb }
    ns.scanItemRules()
    ns.checkItemRule = realCheck
    check("empty item list: scan checks nothing; one rule: scan checks it once", emptyChecks == 0 and checked == 1,
        emptyChecks .. "/" .. checked)

    -- (f) One rule with 16 members (a fixed item plus 15 slots): a scan raises no error, each member keeps its
    -- own cycle, and the member keys are the same strings as before the key cache.
    runDue(170)  -- drain the trinket timers of (d) first
    slotSetup()
    local realGetID, realGetCooldown = GetInventoryItemID, GetInventoryItemCooldown
    local slotItems, slotCooldown = {}, {}
    GetInventoryItemID = function(_, slot) return slotItems[slot] end
    GetInventoryItemCooldown = function(_, slot)
        local c = slotCooldown[slot]
        if c then return c[1], c[2], 1 end
        return 0, 0, 1
    end
    local big = makeItemRule()
    big.members = { { itemID = 9001 } }  -- fixed item that is not equipped: silent
    for slot = 1, 15 do
        slotItems[slot] = 5000 + slot
        slotCooldown[slot] = { 400 + slot, 20 + slot }  -- cycle 400+slot .. 420+2*slot
        table.insert(big.members, { slotID = slot, itemID = 5000 + slot })
    end
    WoWraVoxDB.items = { big }
    now = 410
    local scanned, scanError = pcall(ns.scanItemRules)
    check("16 members: a scan raises no error", scanned, tostring(scanError))
    local cyclesOk = true
    for slot = 1, 15 do
        local state = ns.itemState(big, ns.memberKey(big.members[slot + 1]))
        if not (state and state.cycleStart == 400 + slot and state.cooldownEnd == 420 + 2 * slot) then cyclesOk = false end
    end
    check("16 members: every slot member keeps its own cycle", cyclesOk)
    check("16 members: the fixed unequipped member has no cycle", ns.itemState(big, ns.memberKey(big.members[1])) == nil)
    check("member keys: same strings as before the cache",
        ns.memberKey({ slotID = 3 }) == "s3" and ns.memberKey({ slotID = 12, itemID = 5 }) == "s12"
        and ns.memberKey({ itemID = 9001 }) == "i9001" and ns.memberKey({ itemID = "7" }) == "i7"
        and ns.memberKey({ itemID = 9001 }) == ns.memberKey({ itemID = 9001 }) and ns.memberKey({}) == "inil")
    useRecordingTTS()
    runDue(460)
    check("16 members: each slot announces its Ready once", #ttsCalls == 15, tostring(#ttsCalls))
    GetInventoryItemID, GetInventoryItemCooldown = realGetID, realGetCooldown

    -- Restore: drain the queue (a pending scan would block every later queueItemScan), then put back the globals.
    runDue(now + 1000)
    WoWraVoxDB, ns.scanItemRules, C_Timer.After = realDB, realScan, realAfter
    ns.itemScanLast, now = realLast, realNow
    clearOutput()
    useRecordingTTS()
end

-- Equipment snapshot per scan: a scan reads slots 1..19 once, whatever the member count; the timer path (outside a
-- scan) reads the API directly; a throwing rule cannot leave the snapshot switched on.
do
    local realDB, realGetID, realCooldown, realCheck = WoWraVoxDB, GetInventoryItemID, GetInventoryItemCooldown, ns.checkItemRule
    local worn, cooldownBy, reads = {}, {}, 0
    GetInventoryItemID = function(_, slot) reads = reads + 1; return worn[slot] end
    GetInventoryItemCooldown = function(_, slot)
        local c = cooldownBy[slot]
        if c then return c[1], c[2], 1 end
        return 0, 0, 1
    end
    clearOutput()
    useRecordingTTS()
    for slot = 1, 16 do
        worn[slot] = 7000 + slot
        if slot % 2 == 0 then cooldownBy[slot] = { 100, 30 } end  -- even members: cooldown running at t=110
    end
    local big = makeItemRule()
    big.members = {}
    for slot = 1, 16 do table.insert(big.members, { itemID = 7000 + slot }) end  -- 16 fixed-item members
    WoWraVoxDB = { items = { big }, auras = {}, skills = {} }

    -- (a) One scan: 19 equipment reads for 16 members, same cycles as the per-member search gave.
    now = 110
    reads = 0
    ns.scanItemRules()
    check("16 fixed members: one scan reads the equipment 19 times", reads == 19, tostring(reads))
    local cyclesOk = true
    for slot = 1, 16 do
        local state = ns.itemState(big, "i" .. (7000 + slot))
        if slot % 2 == 0 then
            if not (state and state.slotID == slot and state.cycleStart == 100 and state.cooldownEnd == 130) then cyclesOk = false end
        elseif state ~= nil then
            cyclesOk = false
        end
    end
    check("16 fixed members: same cycles as before (even members cycle in their slot, odd ones none)", cyclesOk)

    -- (b) Equipment changes between two scans: item 7002 moves from slot 2 to slot 17; the second scan reads again.
    worn[2], worn[17] = nil, 7002
    reads = 0
    now = 111
    ns.scanItemRules()
    check("second scan re-reads the equipment (19 reads)", reads == 19, tostring(reads))
    check("second scan sees the moved item: its old cycle in slot 2 is dropped", ns.itemState(big, "i7002") == nil)

    -- (c) Timer path: outside a scan the flag is off and the slot is read live.
    check("outside a scan the snapshot is off", ns.equipSnapshotActive == false)
    local timerRule = makeItemRule()
    timerRule.members = { { slotID = 3, itemID = 7003 } }
    worn[3] = 8888
    reads = 0
    ns.checkItemRule(timerRule)
    check("timer path reads the slot directly and follows the new item",
        reads == 1 and timerRule.members[1].itemID == 8888, tostring(reads) .. " " .. tostring(timerRule.members[1].itemID))
    check("timer path leaves the snapshot off", ns.equipSnapshotActive == false)

    -- (d) A throwing rule: the error reaches the caller unchanged and the snapshot is switched off again.
    ns.checkItemRule = function() error("scan boom", 0) end
    local scanOk, scanErr = pcall(ns.scanItemRules)
    ns.checkItemRule = realCheck
    check("a throwing rule ends the scan with its own error", not scanOk and tostring(scanErr):find("scan boom", 1, true) ~= nil,
        tostring(scanErr))
    check("a throwing rule cannot leave the snapshot switched on", ns.equipSnapshotActive == false)
    reads = 0
    ns.getEquippedItemID(3)
    check("after the failed scan a lookup reads the API directly", reads == 1, tostring(reads))

    GetInventoryItemID, GetInventoryItemCooldown = realGetID, realCooldown
    WoWraVoxDB = realDB
    clearOutput()
    useRecordingTTS()
end

-- Spec snapshot per scan: one spec read per scan for all spec-bound rules; the timer path reads live; an unknown
-- spec keeps the per-rule read; a throwing rule clears the snapshot. Real Profiles.lua; the mocked API counts calls.
do
    local realDB, realCheckMember, realCheck, realGetID = WoWraVoxDB, ns.checkItemMember, ns.checkItemRule, GetInventoryItemID
    local realSpec, realSpecInfo, mockProfiles = GetSpecialization, GetSpecializationInfo, ns.Profiles
    local specIndex, specIDByIndex = 1, { 262, 263 }
    local specReads, infoReads, memberChecks, specInScan = 0, 0, 0, {}
    GetSpecialization = function() specReads = specReads + 1; return specIndex end
    GetSpecializationInfo = function(index) infoReads = infoReads + 1; return specIDByIndex[index], "Spec" .. index end
    GetInventoryItemID = function() return nil end
    ns.Profiles = realProfiles
    ns.checkItemMember = function()
        memberChecks = memberChecks + 1
        table.insert(specInScan, ns.itemScanSpecID)
    end
    local function specRule(specID)
        local rule = makeItemRule()
        rule.members = { { itemID = 9001 } }
        rule.specializationIDs = specID and { specID } or nil
        return rule
    end
    local function resetCounts()
        specReads, infoReads, memberChecks = 0, 0, 0
        specInScan = {}
    end

    -- (a) 16 spec-bound rules, one scan: GetSpecialization and GetSpecializationInfo run exactly once.
    WoWraVoxDB = { items = {}, auras = {}, skills = {} }
    for _ = 1, 16 do table.insert(WoWraVoxDB.items, specRule(262)) end
    now = 200
    resetCounts()
    ns.scanItemRules()
    check("16 spec-bound rules: one scan reads the spec once (GetSpecialization and GetSpecializationInfo)",
        specReads == 1 and infoReads == 1, specReads .. "/" .. infoReads)
    check("16 spec-bound rules: every rule matches the scanned spec and is checked", memberChecks == 16, tostring(memberChecks))
    check("the spec is published to the rules during the scan", #specInScan == 16 and specInScan[1] == 262
        and specInScan[16] == 262)
    check("after a scan the spec snapshot is cleared", ns.itemScanSpecID == nil)

    -- (b) Spec change between two scans: the second scan sees Spec 263 and matches only the 263 rule.
    table.insert(WoWraVoxDB.items, specRule(263))
    specIndex = 2
    now = 201
    resetCounts()
    ns.scanItemRules()
    check("spec change between scans is seen: second scan re-reads and checks only the 263 rule",
        specReads == 1 and memberChecks == 1 and specInScan[1] == 263, specReads .. "/" .. memberChecks)

    -- (c) Timer path (outside a scan): every call reads the spec live.
    resetCounts()
    specIndex = 1
    ns.checkItemRule(specRule(262))
    check("timer path reads the spec live and checks a matching rule",
        specReads == 1 and memberChecks == 1, specReads .. "/" .. memberChecks)
    specIndex = 2
    ns.checkItemRule(specRule(262))
    check("timer path follows a spec change: the 262 rule is skipped under 263",
        specReads == 2 and memberChecks == 1, specReads .. "/" .. memberChecks)
    check("the timer path leaves no spec snapshot behind", ns.itemScanSpecID == nil)

    -- (d) Spec unknown: the scan read gets nil, so every spec-bound rule reads itself (old behavior, no cache);
    -- an unrestricted rule still runs.
    GetSpecialization = function() specReads = specReads + 1; return nil end
    WoWraVoxDB.items = {}
    for _ = 1, 16 do table.insert(WoWraVoxDB.items, specRule(262)) end
    table.insert(WoWraVoxDB.items, specRule(nil))
    now = 202
    resetCounts()
    ns.scanItemRules()
    check("spec unknown: the scan read plus 16 per-rule reads (17), only the unrestricted rule is checked",
        specReads == 17 and infoReads == 0 and memberChecks == 1, specReads .. "/" .. infoReads .. "/" .. memberChecks)
    GetSpecialization = function() specReads = specReads + 1; return specIndex end

    -- (e) A throwing rule inside a scan: the error reaches the caller and the spec snapshot is cleared.
    ns.checkItemMember = function() error("scan boom", 0) end
    specIndex = 1
    now = 203
    local scanOk, scanErr = pcall(ns.scanItemRules)
    check("a throwing rule ends the scan with its own error", not scanOk and tostring(scanErr):find("scan boom", 1, true) ~= nil,
        tostring(scanErr))
    check("a throwing rule cannot leave the spec snapshot set", ns.itemScanSpecID == nil)
    ns.checkItemMember = function()
        memberChecks = memberChecks + 1
        table.insert(specInScan, ns.itemScanSpecID)
    end
    resetCounts()
    ns.checkItemRule(specRule(262))
    check("after the failed scan the timer path reads the spec live again", specReads == 1, tostring(specReads))

    GetSpecialization, GetSpecializationInfo = realSpec, realSpecInfo
    GetInventoryItemID = realGetID
    ns.checkItemMember, ns.checkItemRule = realCheckMember, realCheck
    ns.Profiles = mockProfiles
    WoWraVoxDB = realDB
    clearOutput()
    useRecordingTTS()
end

-- Holy Armaments migration: linked pair -> one active chargeGained rule, partner disabled, link fields dropped.
local function holyPair(name, message)
    local main = { id = "rule-1", spellID = 432459, name = name, message = message, enabled = true,
        triggerType = "offCooldown", sharedChargePartnerID = "rule-2", sharedChargeSourceSpellID = 432459,
        fallbackMessage = "x voraussichtlich bereit" }
    local partner = { id = "rule-2", spellID = 432472, name = "Holy Bulwark", message = "Holy Bulwark ready",
        enabled = true, triggerType = "offCooldown", sharedChargePartnerID = "rule-1",
        sharedChargeSourceSpellID = 432459, fallbackMessage = "y" }
    return main, partner, { partner, main }
end
local holyMain, holyPartner, holyRules = holyPair("Sacred Weapon", "Sacred Weapon ready")
ns.migrateSharedChargeRules(holyRules)
check("holy migration renames swapped defaults",
    holyMain.name == "Holy Armaments" and holyMain.message == "Holy Armaments ready")
check("holy migration sets chargeGained and keeps the main rule active",
    holyMain.triggerType == "chargeGained" and holyMain.enabled == true)
check("holy migration disables the partner, not deletes it", holyPartner.enabled == false and #holyRules == 2)
check("holy migration drops link fields and fallbackMessage",
    holyMain.sharedChargePartnerID == nil and holyMain.sharedChargeSourceSpellID == nil
    and holyMain.fallbackMessage == nil and holyPartner.sharedChargePartnerID == nil
    and holyPartner.fallbackMessage == nil)
holyPartner.enabled = true
holyMain.name = "Custom"
ns.migrateSharedChargeRules(holyRules)
check("holy migration is idempotent", holyPartner.enabled == true and holyMain.name == "Custom"
    and holyMain.triggerType == "chargeGained")
local customMain, _, customRules = holyPair("My Hammer", "Hammer time!")
ns.migrateSharedChargeRules(customRules)
check("holy migration keeps custom name and message",
    customMain.name == "My Hammer" and customMain.message == "Hammer time!" and customMain.triggerType == "chargeGained")
local loneMain = { id = "rule-9", spellID = 432459, name = "Holy Bulwark", message = "Holy Bulwark ready",
    enabled = true, triggerType = "offCooldown", sharedChargePartnerID = "gone", fallbackMessage = "z" }
ns.migrateSharedChargeRules({ loneMain })
check("holy migration leaves an unpaired rule alone but drops stale fields",
    loneMain.name == "Holy Bulwark" and loneMain.triggerType == "offCooldown"
    and loneMain.sharedChargePartnerID == nil and loneMain.fallbackMessage == nil)

-- /wvprof: the flag swaps the OnEvent script, counters only move while it is on, output stays compact.
local profScript, profLines = nil, {}
ns.eventFrame = { SetScript = function(_, _, fn) profScript = fn end }
WoWraVoxDB = { items = {}, auras = {}, skills = {} }
local realPrint = print
print = function(line) table.insert(profLines, line) end
ns.Prof.Command("on")
local scriptOn = profScript
profScript(nil, "PLAYER_REGEN_DISABLED")
ns.scanItemRules()
local countedOn = ns.Prof.ev.PLAYER_REGEN_DISABLED and ns.Prof.ev.PLAYER_REGEN_DISABLED.calls == 1
    and ns.Prof.ev.scanItemRules and ns.Prof.ev.scanItemRules.calls == 1
ns.Prof.Command("off")
local scriptOff = profScript
ns.scanItemRules()
local countedOffUnchanged = ns.Prof.ev.scanItemRules.calls == 1
profLines = {}
ns.Prof.Command("")
local shownLines = #profLines
ns.Prof.Command("reset")
local resetEmpty = next(ns.Prof.ev) == nil
print = realPrint
check("wvprof on installs the timing script, off restores the raw handler",
    scriptOn == ns.Prof.onEvent and scriptOff == ns.onEvent)
check("wvprof counts events and scans only while on", countedOn and countedOffUnchanged and resetEmpty)
check("wvprof output stays within 15 lines", shownLines > 0 and shownLines <= 15, tostring(shownLines))
check("wvprof load timings are empty before ADDON_LOADED", ns.Prof.load.total == nil)

-- One-line member rows: the name is plain (FontString colour), "· id" and a note are dimmed by a colour code.
check("member row text: name only", ns.memberRowText("Hoof") == "Hoof" and ns.memberRowText("Hoof", nil, "") == "Hoof")
check("member row text: name and id", ns.memberRowText("Hoof", 193762) == "Hoof |cff8c929a\194\183 193762|r")
check("member row text: name, id and note", ns.memberRowText("Unknown ID", 2825, "invalid") == "Unknown ID |cff8c929a\194\183 2825 \194\183 invalid|r")
check("member row text: nil name stays a string", ns.memberRowText(nil, 5) == " |cff8c929a\194\183 5|r")

-- On-screen text anchor: pure helpers.
do
    local function snapped(x, y, grid, free)
        local sx, sy = ns.snapScreenOffset(x, y, grid, free)
        return sx .. "," .. sy
    end
    check("snap: grid of 20, a line catches within 6 px", snapped(23, -47, 20) == "20,-47" and snapped(24, 26, 20) == "20,20")
    check("snap: farther than 6 px from every line stays where it is", snapped(7, -7, 20) == "7,-7" and snapped(27, 13, 20) == "27,13")
    check("snap: centre lines catch within 6 px", snapped(6, -6, 20) == "0,0" and snapped(-5, 5, 20) == "0,0")
    check("snap: each axis snaps on its own", snapped(5, 125, 20) == "0,120" and snapped(98, 3, 20) == "100,0")
    check("snap: exactly on the grid stays", snapped(120, -300, 20) == "120,-300")
    check("snap: free mode only rounds to whole pixels", snapped(23.4, -47.6, 20, true) == "23,-48" and snapped(2, 3, 20, true) == "2,3")
    check("snap: bad input is harmless (default grid 10)", snapped(nil, "x", 0) == "0,0" and snapped(13, 13, 0) == "10,10" and snapped(13, 13) == "10,10")
    check("snap: negative values mirror positive ones", snapped(-23, 47, 20) == "-20,47" and snapped(-5, -4, 20) == "0,0")
    check("snap: a wider grid (40) catches within 6 px of its lines", snapped(37, 50, 40) == "40,50" and snapped(46, 80, 40) == "40,80")
    check("snap: grid of 10 (the default), lines catch within 6 px, the centre wins",
        snapped(23, -47, 10) == "20,-50" and snapped(52, 3, 10) == "50,0" and snapped(6, -6, 10) == "0,0" and snapped(7, -7, 10) == "10,-10"
        and snapped(-14, 26, 10) == "-10,30" and snapped(120, -300, 10) == "120,-300")
    check("snap: grid of 10, Shift places freely", snapped(23.4, -47.6, 10, true) == "23,-48")
    check("grid step: 10 px (about 300 lines on 1920x1080), doubled above 400 lines",
        ns.screenGridStep(1920, 1080) == 10 and ns.screenGridStep(1280, 720) == 10 and ns.screenGridStep(nil, nil) == 10
        and ns.screenGridStep(2560, 1440) == 20 and ns.screenGridStep(3840, 2160) == 20 and ns.screenGridStep(7680, 4320) == 40)

    -- anchor mode ends with the window / combat: ns.endScreenAnchor locks the current target, nothing else
    local realUnlock, ended = ns.setScreenAnchorUnlocked, {}
    ns.setScreenAnchorUnlocked = function(frame, unlocked) ended[#ended + 1] = { frame, unlocked } end
    ns.screenAnchorTarget = nil
    ns.endScreenAnchor()
    check("endScreenAnchor: no target, no call", #ended == 0)
    local target = {}
    ns.screenAnchorTarget = target
    ns.endScreenAnchor()
    check("endScreenAnchor: locks the current target once", #ended == 1 and ended[1][1] == target and ended[1][2] == false)
    ns.setScreenAnchorUnlocked, ns.screenAnchorTarget = realUnlock, nil

    local w, h, wrap = ns.screenTextSize(100, 30, 1536)
    check("text size: padding 16 per side and 4 top/bottom", w == 132 and h == 38 and wrap == false)
    w, h, wrap = ns.screenTextSize(1504, 30, 1536)
    check("text size: exactly the maximum does not wrap", w == 1536 and wrap == false)
    w, h, wrap = ns.screenTextSize(1600, 30, 1536)
    check("text size: wider than 80 % of the screen is capped and wraps", w == 1536 and h == 38 and wrap == true)
    w, h, wrap = ns.screenTextSize(2000, 12, nil)
    check("text size: no maximum never wraps; empty text is just the padding", wrap == false and w == 2032 and select(1, ns.screenTextSize(0, 0, 100)) == 32)

    local cx, cy = ns.screenCenterOffset({ point = "CENTER", relativePoint = "CENTER", x = 12, y = -34 }, 1920, 1080)
    check("anchor CENTER/CENTER is already the frame centre", cx == 12 and cy == -34)
    cx, cy = ns.screenCenterOffset({ point = "TOPLEFT", relativePoint = "TOPLEFT", x = 10, y = -20 }, 1920, 1080)
    check("legacy TOPLEFT anchor of the 800x80 frame becomes a centre offset", cx == -550 and cy == 480, cx .. "," .. cy)
    cx, cy = ns.screenCenterOffset({ point = "BOTTOM", relativePoint = "BOTTOM", x = 0, y = 100 }, 1920, 1080)
    check("legacy BOTTOM anchor", cx == 0 and cy == -540 + 100 + 40, cx .. "," .. cy)
    cx, cy = ns.screenCenterOffset(nil, 1920, 1080)
    check("missing anchor falls back to the default (0, 120)", cx == 0 and cy == 120)
end

-- Screen notification frames are pooled by rule object and stale hide callbacks cannot affect a rebound frame.
do
    local realCreateFrame, realUIParent = CreateFrame, UIParent
    local realAfter = C_Timer.After
    local realGetProfile = ns.getRuleScreenProfile
    local realApplyStyle, realPosition = ns.applyScreenFrameStyle, ns.positionScreenFrame
local realFontStyle, realFit = ns.applyScreenFontStyle, ns.fitScreenFrame
    local realFrames, realPool = ns.screenFrames, ns.screenFramePool
    local callbacks, delays, created = {}, {}, 0
    local function newUIObject()
        local object = { scripts = {} }
        function object:SetSize() end
        function object:SetFrameStrata() end
        function object:SetFrameLevel() end
        function object:SetClampedToScreen() end
        function object:RegisterForDrag() end
        function object:SetAllPoints() end
        function object:SetBackdrop() end
        function object:SetBackdropColor() end
        function object:SetBackdropBorderColor() end
        function object:ClearAllPoints() self.points = nil end
        function object:SetPoint(point, relativeTo, _, x, y)
            self.points = self.points or {}
            self.points[point] = { x, y, relativeTo }
        end
        function object:SetTexture(value) self.texture = value end
        function object:SetVertexColor(r, g, b) self.vertexColor = { r, g, b } end
        function object:SetBlendMode() end
        function object:SetTexCoord() end
        function object:SetJustifyH() end
        function object:SetJustifyV() end
        function object:SetWordWrap() end
        function object:SetScript(name, callback) self.scripts[name] = callback end
        function object:EnableMouse(value) self.mouseEnabled = value end
        function object:Hide() self.shown = false end
        function object:Show() self.shown = true end
        function object:SetShown(value) self.shown = value end
        function object:IsShown() return self.shown end
        function object:SetText(value) self.value = value end
        function object:CreateTexture()
            return newUIObject()
        end
        function object:CreateFontString(_, _, template)
            local font = newUIObject()
            font.font = template
            return font
        end
        function object:CreateAnimationGroup()
            local group = { animations = {}, scripts = {} }
            function group:Play(reverse) self.playing, self.reverse = true, reverse end
            function group:Stop() self.playing = false end
            function group:SetScript(name, callback) self.scripts[name] = callback end
            function group:SetLooping(looping) self.looping = looping end
            function group:CreateAnimation(kind)
                local animation = {}
                for _, name in ipairs({ "SetFromAlpha", "SetToAlpha", "SetDuration", "SetSmoothing",
                    "SetOffset", "SetOrigin", "SetScaleFrom", "SetScaleTo" }) do
                    animation[name] = function(self, ...) self[name .. "Args"] = { ... } end
                end
                self.animations[kind] = animation
                return animation
            end
            return group
        end
        return object
    end
    CreateFrame = function()
        created = created + 1
        return newUIObject()
    end
    UIParent = {
        GetWidth = function() return 1920 end,
        GetHeight = function() return 1080 end,
    }
    C_Timer.After = function(delay, callback)
        callbacks[#callbacks + 1] = callback
        delays[#callbacks] = delay
    end
    ns.screenFrames, ns.screenFramePool = {}, {}
    ns.getRuleScreenProfile = function(rule, eventKey)
        rule.screenProfiles = rule.screenProfiles or {}
        rule.screenProfiles[eventKey] = rule.screenProfiles[eventKey] or { enabled = true, text = rule.id }
        return rule.screenProfiles[eventKey]
    end
    ns.applyScreenFrameStyle = function() end
    ns.applyScreenFontStyle = function() end
    ns.fitScreenFrame = function() end
    ns.positionScreenFrame = function() end

    local first, duplicate = { id = "same" }, { id = "same" }
    local firstFrame = ns.getScreenFrame(first, "apply")
    local duplicateFrame = ns.getScreenFrame(duplicate, "apply")
    check("screen frames: duplicate rule IDs keep distinct frames",
        firstFrame ~= duplicateFrame and ns.screenFrames[first].apply == firstFrame
        and ns.screenFrames[duplicate].apply == duplicateFrame)
    ns.hideScreenFramesForRule(first)
    check("screen frames: release clears rule and drag references",
        firstFrame.rule == nil and firstFrame.eventKey == nil and firstFrame.drag == nil
        and firstFrame.mouseEnabled == false and firstFrame.scripts.OnUpdate == nil
        and firstFrame.scripts.OnDragStart == nil and firstFrame.scripts.OnDragStop == nil)

    local rebound = { id = "rebound", screenProfiles = { apply = { enabled = true, text = "old" } } }
    local oldShown = ns.showScreenText(rebound, "apply", "old")
    local oldHide = callbacks[1]
    local reboundFrame = ns.screenFrames[rebound] and ns.screenFrames[rebound].apply
    local pop = reboundFrame.entrance
    check("old screen profiles default to Pop & Glow with native alpha and scale",
        pop.playing and pop.scripts.OnFinished and delays[1] == 4
        and pop.animations.Alpha and pop.animations.Scale.SetScaleFromArgs[1] == 0.88)
    ns.hideScreenFramesForRule(rebound)
    check("releasing an animating frame stops its entrance", not pop.playing and not reboundFrame.entrance)
    local current = { id = "current", screenProfiles = { apply = { enabled = true, text = "new", animation = "rise" } } }
    local newShown = ns.showScreenText(current, "apply", "new")
    local newHide = callbacks[2]
    local reusedFrame = ns.screenFrames[current] and ns.screenFrames[current].apply
    local rise = reusedFrame.entrance
    check("rise moves toward the anchor while fading", rise.playing and rise.reverse
        and rise.animations.Translation.SetOffsetArgs[2] == -14)
    if oldHide then oldHide() end
    check("screen frames: stale hide callback cannot hide a rebound rule",
        oldShown and newShown and oldHide ~= nil and reusedFrame ~= nil and reusedFrame == reboundFrame
        and reusedFrame.rule == current and reusedFrame.text.value == "new"
        and reusedFrame.active and reusedFrame.shown,
        table.concat({ tostring(oldShown), tostring(newShown), tostring(oldHide ~= nil), tostring(newHide ~= nil),
            tostring(reusedFrame ~= nil), tostring(reusedFrame == reboundFrame),
            tostring(reusedFrame and reusedFrame.rule == current), tostring(reusedFrame and reusedFrame.text.value),
            tostring(reusedFrame and reusedFrame.active), tostring(reusedFrame and reusedFrame.shown) }, ","))
    if newHide then newHide() end
    check("screen frames: current hide callback still hides its own text",
        newHide ~= nil and reusedFrame ~= nil and not reusedFrame.active and not reusedFrame.shown and not rise.playing)
    current.screenProfiles.apply.animation = "fade"
    ns.showScreenText(current, "apply", "fade", true)
    local fade = reusedFrame.entrance
    check("fade uses only alpha and preview uses the same path", fade.playing and fade.animations.Alpha and not fade.animations.Scale)
    current.screenProfiles.apply.animation = "none"
    ns.showScreenText(current, "apply", "still")
    check("no animation shows immediately and clears an earlier entrance",
        reusedFrame.shown and not reusedFrame.entrance and not fade.playing)
    current.screenProfiles.apply.animation = "pop"
    ns.screenAnchorUnlocked, ns.screenAnchorTarget = true, reusedFrame
    ns.showScreenText(current, "apply", "anchor", true)
    check("unlocked anchor remains steady during preview", reusedFrame.shown and not reusedFrame.entrance)
    ns.screenAnchorUnlocked, ns.screenAnchorTarget = false, nil
    current.screenProfiles.apply.animation = "popGlow"
    local glowSettings = ns.normalizeScreenGlow({ width = 64, height = 41, brightness = 50,
        color = { r = 0.2, g = 0.4, b = 0.8 } })
    current.screenProfiles.apply.glow = glowSettings
    ns.showScreenText(current, "apply", "pulse", true)
    local popGlow, glowHide = reusedFrame.entrance, callbacks[#callbacks]
    check("pop plus glow holds the prompt for four seconds and starts with the pop",
        delays[#callbacks] == 4 and popGlow.animations.Scale and not reusedFrame.alertGlow)
    popGlow.scripts.OnFinished()
    check("the glow pulses separately after the entrance",
        reusedFrame.alertGlow.shown and reusedFrame.glowPulse.playing and reusedFrame.glowPulse.looping == "BOUNCE")
    local glow = reusedFrame.alertGlow
    check("preview applies per-event glow dimensions, brightness and tint",
        glow.points.TOPLEFT[1] == -64 and glow.points.TOPLEFT[2] == 41
        and glow.points.BOTTOMRIGHT[1] == 64 and glow.points.BOTTOMRIGHT[2] == -41
        and glow.vertexColor[1] == 0.2 and glow.vertexColor[2] == 0.4 and glow.vertexColor[3] == 0.8
        and reusedFrame.glowPulse.animations.Alpha.SetToAlphaArgs[1] == 0.5)
    check("text-only alerts center the glow on the text",
        glow.points.TOPLEFT[3] == reusedFrame.text and glow.points.BOTTOMRIGHT[3] == reusedFrame.text)
    glowHide()
    popGlow.scripts.OnFinished()
    check("expiry stops the glow and a stale entrance cannot restart it",
        not reusedFrame.shown and not reusedFrame.alertGlow.shown and not reusedFrame.glowPulse.playing)
    current.screenProfiles.apply.glow = ns.normalizeScreenGlow()
    current.screenProfiles.apply.iconEnabled = true
    current.screenProfiles.apply.iconMode, current.screenProfiles.apply.iconTexture = "fixed", 134400
    ns.showScreenText(current, "apply", "pulse again")
    popGlow.scripts.OnFinished()
    check("a reused glow picks up the latest settings",
        reusedFrame.alertGlow == glow and glow.points.TOPLEFT[1] == -38 and glow.points.TOPLEFT[2] == 28
        and glow.vertexColor[2] == 0.57 and reusedFrame.glowPulse.animations.Alpha.SetToAlphaArgs[1] == 0.86)
    check("an icon beside the text does not shift the glow",
        reusedFrame.icon:IsShown() and glow.points.TOPLEFT[3] == reusedFrame.text
        and glow.points.BOTTOMRIGHT[3] == reusedFrame.text)
    ns.showScreenText(current, "apply", "")
    popGlow.scripts.OnFinished()
    check("icon-only alerts center the glow on the icon",
        not reusedFrame.text:IsShown() and glow.points.TOPLEFT[3] == reusedFrame.icon
        and glow.points.BOTTOMRIGHT[3] == reusedFrame.icon)
    current.screenProfiles.apply.animation = "none"
    ns.showScreenText(current, "apply", "plain")
    check("a new plain alert clears a running glow", reusedFrame.shown and not reusedFrame.alertGlow.shown
        and not reusedFrame.glowPulse.playing)
    check("screen frames: repeated rule/profile cycles allocate no replacement frames",
        created == 4 and #ns.screenFramePool == 0)

    ns.clearScreenFrames()
    CreateFrame, UIParent, C_Timer.After = realCreateFrame, realUIParent, realAfter
    ns.getRuleScreenProfile = realGetProfile
    ns.applyScreenFrameStyle, ns.positionScreenFrame = realApplyStyle, realPosition
    ns.applyScreenFontStyle, ns.fitScreenFrame = realFontStyle, realFit
    ns.screenFrames, ns.screenFramePool = realFrames, realPool
end

do
    local legacy = ns.normalizeScreenProfile({ animation = "pop" })
    local new = ns.newScreenProfile()
    check("old defaults migrate and new profiles start with Pop & Glow",
        legacy.animation == "popGlow" and new.animation == "popGlow" and new.glow.color ~= legacy.glow.color)
    legacy.animation = "pop"
    ns.normalizeScreenProfile(legacy)
    check("a subsequent Pop choice and other animations survive normalization",
        legacy.animation == "pop" and ns.normalizeScreenProfile({ animation = "none" }).animation == "none"
        and ns.normalizeScreenProfile({ animation = "rise" }).animation == "rise")
    local rule = { screenProfiles = { m1 = { enabled = true, text = "Imported" } } }
    local marker = ns.getRuleScreenProfile(rule, "m1")
    check("imported marker profiles get glow settings on first use",
        marker.animation == "popGlow" and marker.glow.width == 38 and marker.text == "Imported")
    local clamped = ns.normalizeScreenGlow({ width = "110", height = -1, brightness = 0 / 0, color = { b = 2 } })
    check("glow settings restore defaults and clamp persisted values",
        clamped.width == 96 and clamped.height == 0 and clamped.brightness == 86
        and clamped.color.g == 0.57 and clamped.color.b == 1)
end

-- Screen text: a FontString without a font raises "Font not set" on SetText. The font is set first, and a
-- font file that does not load falls back to the Blizzard font.
do
    local function fontString(template)
        local fs = { font = template }
        function fs:SetFont(path, size, flags)
            if path == "Fonts\\MISSING.TTF" then return end
            self.font = path
        end
        function fs:GetFont() return self.font end
        function fs:SetFontObject(object) self.font = object end
        function fs:SetShown(value) self.shown = value end
        function fs:SetText(value)
            if not self.font then error("Font not set") end
            self.value = value
        end
        function fs:SetTextColor() end
        function fs:SetShadowColor() end
        function fs:SetShadowOffset() end
        return fs
    end
    local realFrame, realFontChoice = ns.getScreenFrame, ns.getScreenFontChoiceByKey
    local realProfile, realFitNow = ns.getRuleScreenProfile, ns.fitScreenFrame
    local realPlace, realTimer = ns.positionScreenFrame, C_Timer.After
    ns.positionScreenFrame = function() end
    C_Timer.After = function() end
    ns.fitScreenFrame = function() end
    ns.getRuleScreenProfile = function() return { enabled = true, font = "Friz Quadrata", style = "NONE",
        size = 32, color = { r = 1, g = 1, b = 1, a = 1 } } end
    ns.getScreenFontChoiceByKey = function() return { key = "Friz Quadrata", path = "Fonts\\FRIZQT__.TTF" } end
    local function iconTexture()
        return { SetTexture = function(self, value) self.value = value end, SetShown = function(self, value) self.shown = value end }
    end
    local frame = { text = fontString(nil), icon = iconTexture(), Show = function() end }
    ns.getScreenFrame = function() return frame end

    -- Frames created from the template already have a font: SetText works.
    local templated = { text = fontString("GameFontNormal"), icon = iconTexture(), Show = function() end }
    ns.getScreenFrame = function() return templated end
    local okTemplate = pcall(ns.showScreenText, { id = "t" }, "apply", "Hello")
    check("screen text: a templated FontString accepts text", okTemplate and templated.text.value == "Hello")

    -- Bare FontString: the font is applied before SetText, so no error.
    ns.getScreenFrame = function() return frame end
    local okBare = pcall(ns.showScreenText, { id = "b" }, "apply", "Bare")
    check("screen text: a bare FontString gets its font before the text", okBare and frame.text.value == "Bare"
        and frame.text.font ~= nil)

    -- Font file that does not load: fall back to the Blizzard font, text still shows.
    frame.text = fontString(nil)
    ns.getScreenFontChoiceByKey = function() return { key = "Broken", path = "Fonts\\MISSING.TTF" } end
    local okFallback = pcall(ns.showScreenText, { id = "f" }, "apply", "Fallback")
    check("screen text: a font file that does not load falls back to Friz Quadrata",
        okFallback and frame.text.value == "Fallback" and frame.text.font == "Fonts\\FRIZQT__.TTF")

    local realResolveIcon, realSpellAPI = ns.resolveScreenIcon, C_Spell
    local iconProfile = { enabled = false, text = "", iconEnabled = true, iconMode = "spell", font = "Friz Quadrata",
        size = 32, style = "NONE", color = { r = 1, g = 1, b = 1, a = 1 } }
    ns.getRuleScreenProfile = function() return iconProfile end
    C_Spell = { GetSpellTexture = function(spellID) return spellID == 20473 and 135972 or nil end }
    local autoIcon = realResolveIcon({ spellID = 20473 }, "apply")
    iconProfile.iconMode, iconProfile.iconTexture = "fixed", "Spell_Holy_RighteousnessAura"
    local fixedIcon = realResolveIcon({ spellID = 20473 }, "apply")
    check("screen icon: spell icon is automatic and fixed icon overrides it",
        autoIcon == 135972 and fixedIcon == "INTERFACE\\ICONS\\Spell_Holy_RighteousnessAura",
        tostring(autoIcon) .. "/" .. tostring(fixedIcon))
    local iconOnly = { text = fontString("GameFontNormal"), icon = iconTexture(), Show = function() end }
    ns.getScreenFrame = function() return iconOnly end
    local okIconOnly = pcall(ns.showScreenText, { id = "icon-only", spellID = 20473 }, "apply", "", false)
    check("screen icon: can show alone when screen text is disabled",
        okIconOnly and iconOnly.icon.value == "INTERFACE\\ICONS\\Spell_Holy_RighteousnessAura"
        and iconOnly.icon.shown == true and iconOnly.text.shown == false)
    C_Spell = realSpellAPI
    ns.resolveScreenIcon = realResolveIcon

    ns.getScreenFrame, ns.getScreenFontChoiceByKey = realFrame, realFontChoice
    ns.getRuleScreenProfile, ns.fitScreenFrame = realProfile, realFitNow
    ns.positionScreenFrame, C_Timer.After = realPlace, realTimer
end

-- Help tooltips: extra lines in order, a font override only where asked, reset by ns.resetTooltipFonts.
do
    local function newFontString(n)
        local fs = { n = n }
        function fs:SetFont(path, size, flags) self.font = path .. "|" .. size .. "|" .. flags end
        function fs:SetFontObject(object) self.font = nil; self.object = object end
        return fs
    end
    GameTooltipText = "default-tooltip-font"
    for n = 1, 12 do _G["GameTooltipTextLeft" .. n] = newFontString(n) end
    local function newTooltip()
        local tooltip = { lines = {} }
        function tooltip:SetText(text) self.lines = { { text = text } } end
        function tooltip:AddLine(text, r, g, b, wrap) self.lines[#self.lines + 1] = { text = text, r = r, g = g, b = b, wrap = wrap } end
        function tooltip:NumLines() return #self.lines end
        return tooltip
    end
    local brace = { "Fonts\\ARIALN.TTF", 13, "" }
    local tooltip = newTooltip()
    ns.fillHelpTooltip(tooltip, "Title", "Explanation", {
        { text = "{item} - first", font = brace },
        { text = "plain" },
        { text = "{slot} ready", r = 0.624, g = 0.878, b = 1, font = brace },
    })
    check("help tooltip: title, explanation, then the extra lines in order",
        #tooltip.lines == 5 and tooltip.lines[1].text == "Title" and tooltip.lines[2].text == "Explanation"
        and tooltip.lines[3].text == "{item} - first" and tooltip.lines[4].text == "plain" and tooltip.lines[5].text == "{slot} ready")
    check("help tooltip: only lines with a font entry get the override (lines 3 and 5)",
        GameTooltipTextLeft3.font == "Fonts\\ARIALN.TTF|13|" and GameTooltipTextLeft5.font == "Fonts\\ARIALN.TTF|13|"
        and GameTooltipTextLeft1.font == nil and GameTooltipTextLeft2.font == nil and GameTooltipTextLeft4.font == nil)
    check("help tooltip: extra line colour is passed on", tooltip.lines[5].r == 0.624 and tooltip.lines[5].b == 1 and tooltip.lines[4].r == 0.85)
    ns.resetTooltipFonts()
    check("help tooltip: reset hands the overridden lines back to the default font object",
        GameTooltipTextLeft3.font == nil and GameTooltipTextLeft3.object == "default-tooltip-font"
        and GameTooltipTextLeft5.object == "default-tooltip-font" and GameTooltipTextLeft4.object == nil)
    ns.resetTooltipFonts()
    check("help tooltip: reset twice is harmless", ns.tooltipFontLines == nil)
    -- a second tooltip resets the first one's overrides before it adds its own lines
    tooltip = newTooltip()
    ns.fillHelpTooltip(tooltip, "A", nil, { { text = "{x}", font = brace } })
    local overridden = GameTooltipTextLeft2.font ~= nil
    ns.fillHelpTooltip(newTooltip(), "B", "plain only")
    check("help tooltip: the next tooltip clears stale overrides", overridden and GameTooltipTextLeft2.font == nil)
    -- a font that cannot be set is skipped without error
    GameTooltipTextLeft2.SetFont = function() error("bad font") end
    local ok = pcall(ns.fillHelpTooltip, newTooltip(), "C", nil, { { text = "{y}", font = brace } })
    check("help tooltip: a failing SetFont is swallowed", ok and ns.tooltipFontLines == nil)
    check("help tooltip: old three-argument callers still work", pcall(ns.fillHelpTooltip, newTooltip(), "D", "text"))
end

-- Never-secret auras (Sated family): readable in combat, nil is a reliable "absent".
do
    local secrecyLevel = { [57724] = 0, [2825] = 2, [999] = 1 }
    C_Secrets = {
        ShouldAurasBeSecret = function() return true end,
        GetSpellAuraSecrecy = function(spellID) return secrecyLevel[spellID] end,
    }
    C_Spell = {
        IsSelfBuff = function() return false end,
        GetSpellInfo = function(spellID) return { name = "Spell " .. spellID, iconID = 1 } end,
    }
    check("auraSecrecy: 0 is never, 2 contextual, 1 always",
        ns._Aura.auraSecrecy(57724) == "never" and ns._Aura.auraSecrecy(2825) == "contextual"
        and ns._Aura.auraSecrecy(999) == "always")
    check("auraSecrecy: unlisted ID is unknown", ns._Aura.auraSecrecy(12345) == "unknown")
    local savedSecrets = C_Secrets
    C_Secrets = { ShouldAurasBeSecret = savedSecrets.ShouldAurasBeSecret }
    ns._Aura.secrecyCache = {}
    check("auraSecrecy: missing API is unknown", ns._Aura.auraSecrecy(57724) == "unknown")
    C_Secrets = savedSecrets
    ns._Aura.secrecyCache = {}

    C_VoiceChat = { SpeakText = function(_, message) table.insert(ttsMessages, message) end }
    ns.AuraSoundFallback.Refresh = function() end
    ns.AuraSoundFallback.LogAura = function() end
    local present = {}
    C_UnitAuras = {
        GetPlayerAuraBySpellID = function(spellID) return present[spellID] end,
    }
    local function newAuraRule(spellID)
        return {
            id = "sated", enabled = true, applyEnabled = true, applyMessage = "Hammer Time",
            expireEnabled = true, expireMessage = "Bloodlust ready", spellIDs = { spellID },
            alertCategory = "none", voiceID = 8, volume = 100, speechSpeed = 100,
            applySoundEnabled = false, expireSoundEnabled = false,
            applySoundChannel = "Master", expireSoundChannel = "Master", screenProfiles = {},
        }
    end
    local function setup(spellID)
        clearOutput()
        present = {}
        WoWraVoxDB = { auras = { newAuraRule(spellID) } }
        ns._Aura.syncAllAuras(true) -- baseline: nothing active
        runTimers()
        ttsMessages = {}
    end

    -- never secret: apply and expire are spoken although auras are secret (combat)
    setup(57724)
    present[57724] = { spellId = 57724, auraInstanceID = 1, expirationTime = 600 }
    ns._Aura.processAura(57724, false, "UNIT_AURA")
    runTimers()
    check("never-secret aura applies in combat", ttsMessages[1] == "Hammer Time", tostring(ttsMessages[1]))
    ttsMessages = {}
    present[57724] = nil
    now = 100 -- removed long before its expiry moment: early removal stays silent, state is cleared
    ns._Aura.processAura(57724, false, "UNIT_AURA")
    runTimers()
    check("never-secret early removal clears state without Expire", #ttsMessages == 0)
    present[57724] = { spellId = 57724, auraInstanceID = 2, expirationTime = 600 }
    ns._Aura.processAura(57724, false, "UNIT_AURA")
    runTimers()
    check("never-secret aura applies again after clearing", ttsMessages[#ttsMessages] == "Hammer Time")
    ttsMessages = {}
    present[57724] = nil
    now = 600
    ns._Aura.processAura(57724, false, "AURA_TIMER")
    runTimers()
    check("never-secret aura expires in combat", ttsMessages[1] == "Bloodlust ready", tostring(ttsMessages[1]))

    -- contextual: nil in combat stays unknown, nothing is spoken or cleared
    setup(2825)
    present[2825] = { spellId = 2825, auraInstanceID = 3, expirationTime = 600 }
    ns._Aura.processAura(2825, false, "UNIT_AURA")
    runTimers()
    ttsMessages = {}
    present[2825] = nil
    now = 100
    ns._Aura.processAura(2825, false, "UNIT_AURA")
    runTimers()
    check("contextual aura: nil in combat is unknown, no output", #ttsMessages == 0)
end

-- One-effect rules (Bloodlust buffs + Sated debuffs), built-in rules and the /wvdebug sim playback.
do
    local queue = {}
    C_Timer = {
        After = function(delay, callback) table.insert(queue, { at = now + delay, cb = callback }) end,
        NewTimer = function(delay, callback)
            local timer = { at = now + delay, cb = callback, isExpiry = delay ~= ns.AuraRun.REPLACE_WINDOW }
            function timer:Cancel() self.cancelled = true end
            table.insert(queue, timer)
            return timer
        end,
    }
    local function advance(untilTime)
        while true do
            local bestIndex
            for index, item in ipairs(queue) do
                if not item.cancelled and item.at <= untilTime and (not bestIndex or item.at < queue[bestIndex].at) then bestIndex = index end
            end
            if not bestIndex then break end
            local item = table.remove(queue, bestIndex)
            if item.at > now then now = item.at end
            item.cb()
        end
        now = untilTime
    end
    local chat = {}
    DEFAULT_CHAT_FRAME = { AddMessage = function(_, line) table.insert(chat, line) end }
    InCombatLockdown = function() return false end
    C_Secrets = {
        ShouldAurasBeSecret = function() return true end,
        GetSpellAuraSecrecy = function(spellID) return spellID == 57724 and 0 or 2 end,
    }
    C_Spell = { IsSelfBuff = function(spellID) return selfBuffIDs[spellID] == true end,
        GetSpellInfo = function(spellID) return { name = "Spell " .. spellID, iconID = 1 } end }
    C_VoiceChat = { SpeakText = function(_, message) table.insert(ttsMessages, message) end }
    ns.AuraSoundFallback.Refresh = function() end
    ns.AuraSoundFallback.LogAura = function() end
    ns.Defaults = { auras = { {
        presetID = "heroism-bloodlust", builtin = true, oneEffect = true, enabled = true,
        spellIDs = { 2825, 57724 }, applyEnabled = true, applyMessage = "Bloodlust",
        expireEnabled = true, expireMessage = "Bloodlust ready",
    } } }

    local function bloodlustRule(oneEffect)
        return {
            id = "bl", presetID = "heroism-bloodlust", builtin = true, oneEffect = oneEffect, enabled = true,
            spellIDs = { 2825, 57724 }, applyEnabled = true, applyMessage = "Bloodlust",
            expireEnabled = true, expireMessage = "Bloodlust ready", alertCategory = "none",
            voiceID = 8, volume = 100, speechSpeed = 100, applySoundEnabled = false, expireSoundEnabled = false,
            applySoundChannel = "Master", expireSoundChannel = "Master", screenProfiles = {},
        }
    end
    local function reset(rule)
        clearOutput()
        queue = {}
        chat = {}
        ttsMessages = {}
        ns._Aura.sim = nil
        ns._Aura.clearActiveState()
        WoWraVoxDB = { auras = { rule } }
        ns._Aura.syncAllAuras(true)
        ttsMessages = {}
    end
    local function expiryTimers()
        local timers = {}
        for _, timer in ipairs(queue) do
            if timer.isExpiry and not timer.cancelled then timers[#timers + 1] = timer end
        end
        return timers
    end

    -- ensureBuiltinRules
    local list = {}
    ns.ensureBuiltinRules(list)
    check("builtin rule is created when missing",
        #list == 1 and list[1].presetID == "heroism-bloodlust" and list[1].builtin and list[1].oneEffect
        and list[1].enabled == true and list[1].id == "builtin-heroism-bloodlust")
    local old = { presetID = "heroism-bloodlust", enabled = false, spellIDs = { 2825 }, expireMessage = "mine" }
    local oldList = { old }
    ns.ensureBuiltinRules(oldList)
    ns.ensureBuiltinRules(oldList)
    check("existing preset rule gains the missing IDs, keeps the user's settings, stays one rule",
        #oldList == 1 and #old.spellIDs == 2 and old.spellIDs[2] == 57724 and old.expireMessage == "mine"
        and old.enabled == false and old.builtin and old.oneEffect)
    check("builtin trigger lookup", ns.isBuiltinTrigger(old, 57724) and not ns.isBuiltinTrigger(old, 1)
        and not ns.isBuiltinTrigger({ spellIDs = {} }, 57724))

    -- Forever: the built-in Bloodlust rule is removed from existing profiles and never recreated.
    local foreverKeep = { name = "Mine", spellIDs = { 1 } }
    local foreverList = { { presetID = "heroism-bloodlust", builtin = true, spellIDs = { 2825 } }, foreverKeep }
    ns.isForever = true
    local realDefaultAuras = ns.Defaults.auras
    ns.Defaults.auras = {}
    ns.ensureBuiltinRules(foreverList)
    ns.isForever, ns.Defaults.auras = nil, realDefaultAuras
    check("forever drops the builtin Bloodlust rule and keeps user rules", #foreverList == 1 and foreverList[1] == foreverKeep)

    -- Startup selection: keep a live selection, otherwise prefer stable Bloodlust identity and fall back by category.
    local bloodlust = { presetID = "heroism-bloodlust", builtin = true }
    local firstAura = { name = "First aura" }
    local firstItem = { name = "First item" }
    local firstSkill = { name = "First skill" }
    WoWraVoxDB = { auras = { bloodlust, firstAura }, items = { firstItem }, skills = { firstSkill } }
    local category, aura, item, skill = ns.SelectInitialRule()
    check("startup selects built-in Bloodlust by stable identity",
        category == "auras" and aura == bloodlust and item == firstItem and skill == firstSkill)
    local sameCategory, sameAura = ns.SelectInitialRule()
    check("startup preserves valid aura selection", sameCategory == "auras" and sameAura == bloodlust)

    WoWraVoxDB.auras = { firstAura }
    local fallbackCategory, fallbackAura = ns.SelectInitialRule()
    check("startup falls back to first aura when Bloodlust is missing",
        fallbackCategory == "auras" and fallbackAura == firstAura)

    WoWraVoxDB.auras = {}
    local itemCategory, _, selectedItem = ns.SelectInitialRule()
    check("startup falls back to first item when no aura exists",
        itemCategory == "items" and selectedItem == firstItem)

    WoWraVoxDB.auras = { bloodlust }
    local keptItemCategory, _, keptItem = ns.SelectInitialRule()
    check("startup preserves valid item selection when aura list changes",
        keptItemCategory == "items" and keptItem == firstItem)

    ns.ShowAddRuleView()
    local profileBloodlust = { presetID = "heroism-bloodlust", builtin = true }
    local profileItem = { name = "Profile item" }
    WoWraVoxDB = { auras = { profileBloodlust }, items = { profileItem }, skills = {} }
    local addCategory, addAura, addItem = ns.SelectInitialRule()
    check("profile switch repairs stale selection while add view stays open",
        addCategory == "auras" and addAura == profileBloodlust and addItem == profileItem)
    ns.CancelAddRuleView()
    local cancelCategory, cancelAura = ns.SelectInitialRule()
    check("cancel after add view opens repaired rule", cancelCategory == "auras" and cancelAura == profileBloodlust)

    local present = {}
    C_UnitAuras = { GetPlayerAuraBySpellID = function(spellID) return present[spellID] end }
    C_Secrets.ShouldAurasBeSecret = function() return false end

    -- A readable exact end is probed once at its time (ns.auraRun deadline): deduplicated, replaced when the end
    -- moves, dropped when the aura is removed or the rules are re-activated.
    do
        reset(bloodlustRule(false))
        now = 20
        present[2825] = { spellId = 2825, auraInstanceID = 50, expirationTime = 50 }
        ns._Aura.processAura(2825, true, "BASELINE_SYNC")
        local original = expiryTimers()[1]
        ns._Aura.processAura(2825, true, "BASELINE_SYNC")
        check("aura expiry: unchanged instance and expiration reuse one timer",
            original ~= nil and #expiryTimers() == 1 and original.cancelled ~= true)

        present[2825].expirationTime = 51
        ns._Aura.processAura(2825, true, "BASELINE_SYNC")
        local replacement = expiryTimers()[1]
        check("aura expiry: changed expiration cancels and replaces its timer",
            original.cancelled == true and replacement ~= original and #expiryTimers() == 1)

        present[2825] = nil
        ns._Aura.processAura(2825, true, "BASELINE_SYNC")
        check("aura expiry: removal cancels its timer", replacement.cancelled == true and #expiryTimers() == 0)

        present[2825] = { spellId = 2825, auraInstanceID = 51, expirationTime = 70 }
        ns._Aura.processAura(2825, true, "BASELINE_SYNC")
        local beforeRefresh = expiryTimers()[1]
        ns.RefreshRuleActivationState()
        local afterRefresh = expiryTimers()[1]
        check("aura expiry: spec activation cancels stale timer and schedules one current timer",
            beforeRefresh and beforeRefresh.cancelled == true and afterRefresh ~= beforeRefresh and #expiryTimers() == 1)
        present[2825] = nil
        ns._Aura.processAura(2825, true, "BASELINE_SYNC")
    end

    -- core: one effect, both readable
    now = 0
    reset(bloodlustRule(true))
    present[2825] = { spellId = 2825, auraInstanceID = 1, expirationTime = 40 }
    present[57724] = { spellId = 57724, auraInstanceID = 2, expirationTime = 600 }
    ns._Aura.processAura(2825, false, "UNIT_AURA")
    ns._Aura.processAura(57724, false, "UNIT_AURA")
    advance(0.5)
    check("one effect: buff and debuff together announce the start once",
        #ttsMessages == 1 and ttsMessages[1] == "Bloodlust", #ttsMessages)
    ttsMessages = {}
    present[2825] = nil
    advance(40.5)
    check("one effect: the buff ending is silent while the debuff runs", #ttsMessages == 0)
    present[57724] = nil
    advance(601)
    check("one effect: the debuff ending announces the end once",
        #ttsMessages == 1 and ttsMessages[1] == "Bloodlust ready", #ttsMessages)

    -- without the option every trigger announces on its own
    reset(bloodlustRule(false))
    now = 1000
    present = { [2825] = { spellId = 2825, auraInstanceID = 1, expirationTime = 1040 },
        [57724] = { spellId = 57724, auraInstanceID = 2, expirationTime = 1600 } }
    ns._Aura.processAura(2825, false, "UNIT_AURA")
    ns._Aura.processAura(57724, false, "UNIT_AURA")
    advance(1000.5)
    check("without the option both triggers announce (joined into one call)",
        #ttsMessages == 1 and ttsMessages[1] == "Bloodlust. Bloodlust", tostring(ttsMessages[1]))

    -- own cast first, readable debuff a moment later: one start
    present = {}
    reset(bloodlustRule(true))
    now = 2000
    C_Secrets.ShouldAurasBeSecret = function() return true end
    selfBuffIDs[2825] = true
    ns._Aura.handleCast("player", "guid-bl", 2825)
    advance(2000.2)
    present[57724] = { spellId = 57724, auraInstanceID = 2, expirationTime = 2600 }
    ns._Aura.processAura(57724, false, "UNIT_AURA")
    advance(2000.6)
    check("own cast then its Sated debuff: the start is spoken once", #ttsMessages == 1, #ttsMessages)
    selfBuffIDs[2825] = nil

    -- category word: one-effect rule with a readable trigger registers it for no ID (policy lives in AuraSoundFallback)
    -- /wvdebug sim
    present = {}
    reset(bloodlustRule(true))
    now = 3000
    ns.Simulation.Start()
    advance(3040)
    local verdict = chat[#chat] or ""
    check("sim: one-effect rule passes both scenarios", verdict:find("PASS", 1, true) ~= nil, table.concat(chat, " | "))
    check("sim: simulation hook is removed afterwards", ns._Aura.sim == nil)
    reset(bloodlustRule(false))
    now = 4000
    ns.Simulation.Start()
    advance(4040)
    print("INFO sim output: " .. table.concat(chat, " | "))
    check("sim: a rule without one-effect fails the check (double start)",
        (chat[#chat] or ""):find("FAIL", 1, true) ~= nil, table.concat(chat, " | "))
    reset(bloodlustRule(true))
    ns.Simulation.Start()
    ns.Simulation.Stop()
    check("sim: stop aborts and cleans up", ns._Aura.sim == nil)
end

-- Slot rules are named after the slot, not after the trinket that sits there.
do
    local itemNames = { [193762] = "Blazebinder's Hoof", [242395] = "Astral Antenna" }
    GetItemInfo = function(itemID) return itemNames[itemID] end
    GetInventoryItemTexture = function() return 1 end
    local worn = { [13] = 242395 }
    GetInventoryItemID = function(_, slotID) return worn[slotID] end

    local rule = { name = "Blazebinder's Hoof", members = { { itemID = 193762, slotID = 13 } } }
    ns.nameSlotRule(rule)
    check("slot rule saved with the item's name is renamed to the slot", rule.name == "Trinket 1", rule.name)
    ns.nameSlotRule(rule)
    check("renaming a slot rule twice changes nothing", rule.name == "Trinket 1")

    local rewritten = { name = "Astral Antenna", members = { { itemID = 193762, slotID = 13 } } }
    ns.nameSlotRule(rewritten)
    check("the name of the item sitting in the slot now is replaced too", rewritten.name == "Trinket 1")

    local custom = { name = "My trinket", members = { { itemID = 193762, slotID = 13 } } }
    ns.nameSlotRule(custom)
    check("a name the user typed is kept", custom.name == "My trinket")

    local exact = { name = "Blazebinder's Hoof", members = { { itemID = 193762 } } }
    ns.nameSlotRule(exact)
    check("a rule for one exact item keeps the item's name", exact.name == "Blazebinder's Hoof")

    local starter = { starter = "trinket", name = "Add a trinket", members = {} }
    ns.retargetItemRule(starter, 1, 242395, "Astral Antenna", 1, 13)
    check("picking a trinket for the starter names the rule after the slot",
        starter.name == "Trinket 1" and starter.message == "{slot} ready", starter.name .. " / " .. tostring(starter.message))
    local exactPick = { starter = "trinket", name = "Add a trinket", members = {} }
    ns.retargetItemRule(exactPick, 1, 242395, "Astral Antenna", 1, nil)
    check("picking one exact item keeps the item's name", exactPick.name == "Astral Antenna")
    local oldSlot = { name = "Trinket 1", message = "Trinket 1 ready", members = { { slotID = 13, itemID = 111 } } }
    ns.nameSlotRule(oldSlot)
    local ownSlot = { name = "Trinket 1", message = "Blink!", members = { { slotID = 13, itemID = 111 } } }
    ns.nameSlotRule(ownSlot)
    check("an older generated slot text switches to {slot}, a custom text stays",
        oldSlot.message == "{slot} ready" and ownSlot.message == "Blink!")
end

-- Shipped starter set: Bloodlust, one rule per trinket slot, nothing else.
do
    ns.Defaults = ns.RealDefaults
    local db = ns.CreateStarterDatabase()
    check("starter: exactly one aura rule (Bloodlust)", #db.auras == 1)
    local bl = db.auras[1]
    check("starter: Bloodlust is built in, one effect, with buffs and Sated debuffs",
        bl.presetID == "heroism-bloodlust" and bl.builtin and bl.oneEffect and bl.enabled and #bl.spellIDs == 13)
    check("starter: fallback category is on and no empty defensives rule remains",
        bl.alertCategory == "bloodlust")
    check("starter: no skill rules", #db.skills == 0)
    check("starter: exactly two item rules, one per trinket slot", #db.items == 2
        and db.items[1].members[1].slotID == 13 and db.items[2].members[1].slotID == 14
        and db.items[1].members[1].itemID == nil and #db.items[1].members == 1)
    check("starter: trinket rules are named and worded after the slot",
        db.items[1].name == "Trinket 1" and db.items[1].message == "{slot} ready"
        and db.items[2].name == "Trinket 2" and db.items[2].message == "{slot} ready")
    check("starter: the old 'Add a trinket' placeholder is gone",
        db.items[1].starter == nil and db.items[2].starter == nil)
    local item = db.items[1]
    ns.normalizeItemRule(item)
    check("starter: a slot member without an item survives normalizing",
        #item.members == 1 and item.members[1].slotID == 13 and ns.isEmptyStarter(item) == false)
    ns.nameSlotRule(item)
    check("starter: naming the slot rule keeps the slot name", item.name == "Trinket 1")
end

-- expireCategory normalizing and the one-time category switch for an existing built-in rule.
do
    local rule = { alertCategory = "Bloodlust", expireCategory = "Defensive cooldown" }
    ns.normalizeNotificationSettings(rule, "auras")
    check("expireCategory accepts the same values as alertCategory", rule.alertCategory == "bloodlust" and rule.expireCategory == "defensive")
    local bare = {}
    ns.normalizeNotificationSettings(bare, "auras")
    check("expireCategory defaults to none for aura rules", bare.expireCategory == "none")
    local item = {}
    ns.normalizeNotificationSettings(item, "items")
    check("item rules get no expireCategory", item.expireCategory == nil)
    ns.Defaults = ns.RealDefaults
    local old = { presetID = "heroism-bloodlust", alertCategory = "none", spellIDs = { 2825 } }
    local list = { old }
    ns.ensureBuiltinRules(list)
    check("existing built-in rule gets the fallback cue once", old.alertCategory == "bloodlust" and old.builtinCategorySet == true)
    old.alertCategory = "none" -- the user switched it off on purpose
    ns.ensureBuiltinRules(list)
    check("the user's later choice is kept", old.alertCategory == "none")
end

-- /wvdebug report: bounded copy text contains useful public facts while omitting identity and custom data.
do
    local names = { [264735] = "Survival of the Fittest", [281195] = "Survival of the Fittest", [186265] = "Aspect of the Turtle" }
    C_Spell = {
        IsSelfBuff = function(spellID) return spellID == 264735 or spellID == 186265 end,
        GetSpellName = function(spellID) return names[spellID] end,
        GetSpellInfo = function(spellID) return { name = names[spellID] or ("Spell " .. spellID), iconID = 1 } end,
    }
    C_Secrets = { ShouldAurasBeSecret = function() return true end, GetSpellAuraSecrecy = function() return 2 end }
    InCombatLockdown = function() return true end
    GetBuildInfo = function() return "12.0.5", "99999" end
    UnitClass = function() return "Hunter", "HUNTER" end
    UnitName = function() return "Tester" end
    GetSpecialization = function() return 1 end
    GetSpecializationInfo = function() return 253, "Beast Mastery" end
    IsPlayerSpell = function(spellID) return spellID == 264735 end
    C_UnitAuras = { GetAuraDataByIndex = function() return nil end }
    ns.AuraSoundFallback.IsRegistered = function() return false end
    ns.AuraSoundFallback.GetStatus = function() return { wanted = 2, registered = 1 } end
    ns.AuraSoundFallback.GetLogLines = function() return { "private debug entry" } end
    WoWraVoxDB = { auras = { { name = "Defensives", enabled = true, applyEnabled = true, expireEnabled = false,
        alertCategory = "defensive", spellIDs = { 281195, 186265 } } } }
    WoWraVoxProfilesDB = { privateProfileMarker = "other profile custom message" }

    ns.DebugReport.NoteCast("player", 264735)
    ns.DebugReport.NoteCast("player", 186265)
    ns.DebugReport.NoteCast("target", 777)
    ns.DebugReport.NoteAura(281195)
    ns.DebugReport.NoteNotify(WoWraVoxDB.auras[1], "apply", "custom SecretMessage", 281195,
        "UNIT_SPELLCAST_SUCCEEDED", "apply")
    local text = table.concat(ns.DebugReport.Build(), "\n")
    local lineCount = 1
    for _ in text:gmatch("\n") do lineCount = lineCount + 1 end
    check("report keeps useful aura facts with a pseudonymous rule label",
        text:find("rule%-%d+ · active=true") ~= nil
        and text:find("281195 Survival of the Fittest · secrecy=contextual · selfbuff=false · castable=false", 1, true) ~= nil, text)
    check("a cast with a different ID but the same name is found by name",
        text:find("264735 Survival of the Fittest · selfbuff=true", 1, true) ~= nil
        and text:find("byName=%[rule%-%d+:281195%]") ~= nil)
    check("a cast with the rule's own ID is found by ID", text:find("186265 Aspect of the Turtle · selfbuff=true", 1, true) ~= nil
        and text:find("byID=%[rule%-%d+%]") ~= nil)
    check("casts of other units are not recorded", text:find("777 ", 1, true) == nil)
    table.insert(WoWraVoxDB.auras, { name = "Bundled", enabled = true, spellIDs = { 389539 },
        castByAuraID = { [389539] = 31884 } })
    ns.DebugReport.NoteCast("player", 31884)
    local bundledText = table.concat(ns.DebugReport.Build(), "\n")
    check("a cast of a bundled cast ID is found by ID through the rule's cast map",
        bundledText:find("31884 ? · selfbuff=false · combat=true · secret=true · byID=[rule-", 1, true) ~= nil, bundledText)
    table.remove(WoWraVoxDB.auras)
    check("report anonymizes identity and omits names, messages, profiles, and raw log", text:find("PRIVACY:", 1, true) ~= nil
        and text:find("Tester", 1, true) == nil and text:find("Defensives", 1, true) == nil
        and text:find("SecretMessage", 1, true) == nil and text:find("other profile custom message", 1, true) == nil
        and text:find("private debug entry", 1, true) == nil and text:find("WoWraVox.lua", 1, true) == nil)
    check("report content is bounded", #text <= 14000 and lineCount <= 240, #text .. " chars / " .. lineCount .. " lines")
    local reloaded = false
    ReloadUI = function() reloaded = true end
    local profileDB = WoWraVoxProfilesDB
    local showCalls, realShowText = {}, ns.SkillTracking.ShowText
    ns.SkillTracking.ShowText = function(title, contents)
        showCalls[#showCalls + 1] = { title = title, contents = contents }
        return true
    end
    check("in combat report opens the copy window without saving profiles", ns.DebugReport.Run() == true
        and #showCalls == 1 and showCalls[1].title == "Diagnostic report" and not reloaded
        and WoWraVoxProfilesDB == profileDB and WoWraVoxProfilesDB.privateProfileMarker == "other profile custom message"
        and WoWraVoxProfilesDB.debugReport == nil)
    InCombatLockdown = function() return false end
    check("out of combat report also opens the copy window without reload or profile write", ns.DebugReport.Run() == true
        and #showCalls == 2 and not reloaded and WoWraVoxProfilesDB == profileDB and WoWraVoxProfilesDB.debugReport == nil)
    ns.SkillTracking.ShowText = function() error("UI unavailable") end
    check("report UI failure is contained", ns.DebugReport.Run() == false and not reloaded)
    ns.SkillTracking.ShowText = nil
    check("missing report UI is contained", ns.DebugReport.Run() == false and not reloaded)
    ns.SkillTracking.ShowText = realShowText
    ReloadUI = nil
end

-- report: announcements and hidden aura events are recorded too.
do
    local rule = { name = "Defensives" }
    ns.DebugReport.NoteNotify(rule, "apply", "Protected", 5384, "UNIT_SPELLCAST_SUCCEEDED", "apply")
    ns.DebugReport.NoteAura(nil, "payload hidden")
    ns.DebugReport.NoteAura(nil, "payload hidden")
    local text = table.concat(ns.DebugReport.Build(), "\n")
    check("report lists notification cause without custom rule names or messages",
        text:find("rule=rule%-%d+ event=apply spell=5384 source=UNIT_SPELLCAST_SUCCEEDED via=apply") ~= nil
        and text:find("Defensives", 1, true) == nil and text:find("Protected", 1, true) == nil)
    check("hidden aura events are listed once per burst",
        select(2, text:gsub("%(payload hidden%)", "")) == 1)
end

-- UNIT_AURA also works when DebugReport is not loaded.
do
    local realReport, realHandleEvent = ns.DebugReport, ns.SkillTracking.HandleEvent
    ns.DebugReport = nil
    ns.SkillTracking.HandleEvent = function() end
    local ok, err
    ok, err = pcall(ns.onEvent, ns.eventFrame, "UNIT_AURA", "player", { isFullUpdate = true })
    check("aura event works without DebugReport", ok, tostring(err))
    ok, err = pcall(ns.onEvent, ns.eventFrame, "UNIT_AURA", "player", { isFullUpdate = false, addedAuras = { { spellId = 204018 } },
        updatedAuraInstanceIDs = {}, removedAuraInstanceIDs = {} })
    check("aura delta event works without DebugReport", ok, tostring(err))
    runTimers()
    ns.DebugReport = realReport
    ns.SkillTracking.HandleEvent = realHandleEvent
end

-- An aura applied in combat (hidden: the query answers nil) must not be announced as new once it becomes
-- readable after combat; a genuinely new application later still is.
do
    C_Secrets = { ShouldAurasBeSecret = function() return true end, GetSpellAuraSecrecy = function() return 2 end }
    InCombatLockdown = function() return true end
    C_Spell = { IsSelfBuff = function() return false end,
        GetSpellInfo = function(spellID) return { name = "Spell " .. spellID, iconID = 1 } end }
    C_VoiceChat = { SpeakText = function(_, message) table.insert(ttsMessages, message) end }
    C_Timer = { After = function(_, callback) table.insert(timerCallbacks, callback) end }
    local live = {}
    C_UnitAuras = { GetPlayerAuraBySpellID = function(spellID) return live[spellID] end }
    local sotf = { name = "Defensives", id = "d", enabled = true, applyEnabled = true, applyMessage = "Def CD",
        expireEnabled = false, spellIDs = { 264735 }, alertCategory = "defensive", voiceID = 8, volume = 100,
        speechSpeed = 100, applySoundEnabled = false, expireSoundEnabled = false, applySoundChannel = "Master",
        expireSoundChannel = "Master", screenProfiles = {} }
    clearOutput()
    local spoken = {}
    local realNotify = ns.DebugReport.NoteNotify
    ns.DebugReport.NoteNotify = function(_, _, message, _, source) table.insert(spoken, message .. "@" .. tostring(source)) end
    WoWraVoxDB = { auras = { sotf } }
    ns._Aura.syncAllAuras(true)
    ttsMessages = {}
    now = 100
    -- cast in combat: the aura exists but the query answers nil
    ns._Aura.processAura(264735, false, "FULL_SYNC")
    -- combat ends while the aura is still active and becomes readable
    InCombatLockdown = function() return false end
    C_Secrets.ShouldAurasBeSecret = function() return false end
    live[264735] = { spellId = 264735, auraInstanceID = 7, expirationTime = now + 4 }
    ns._Aura.processAura(264735, false, "FULL_SYNC")
    runTimers(); runTimers(); runTimers()
    check("an aura applied in combat is not announced late when it turns readable", #spoken == 0, tostring(spoken[1]))
    -- it ends, then a new application is announced normally
    live[264735] = nil
    now = 105
    ns._Aura.processAura(264735, false, "AURA_TIMER")
    live[264735] = { spellId = 264735, auraInstanceID = 8, expirationTime = now + 6 }
    now = 120
    ns._Aura.processAura(264735, false, "UNIT_AURA")
    runTimers(); runTimers(); runTimers()
    check("a new application out of combat is announced", #spoken == 1 and spoken[1] == "Def CD@UNIT_AURA", tostring(spoken[1]))
    ns.DebugReport.NoteNotify = realNotify
end

-- WoW's native category word is the announcement: no TTS on top of it (it would come later and confuse).
do
    local spokenTTS = {}
    local realQueue = ns._Aura.queueTTS
    ns._Aura.queueTTS = function(_, message) table.insert(spokenTTS, message); return true, "queued" end
    local rule = { name = "Defensives", id = "d2", enabled = true, applyEnabled = true, applyMessage = "Def CD",
        expireEnabled = true, expireMessage = "Def over", spellIDs = { 264735 }, alertCategory = "defensive",
        expireCategory = "none", voiceID = 8, volume = 100, speechSpeed = 100, applySoundEnabled = false,
        expireSoundEnabled = false, applySoundChannel = "Master", expireSoundChannel = "Master", screenProfiles = {} }
    local registeredNative = { apply = true, expire = false }
    ns.AuraSoundFallback.IsRegistered = function(_, eventKey) return registeredNative[eventKey] == true end
    ns.AuraSoundFallback.GetCategorySoundFile = function(category) return category ~= "none" and "word.ogg" or nil end
    WoWraVoxDB = { auras = { rule } }
    ns._Aura.syncAllAuras(true)
    -- drive the apply through the real path: an aura appears while auras are readable
    C_Secrets = { ShouldAurasBeSecret = function() return false end, GetSpellAuraSecrecy = function() return 2 end }
    local live = { [264735] = { spellId = 264735, auraInstanceID = 31, expirationTime = 0 } }
    C_UnitAuras = { GetPlayerAuraBySpellID = function(spellID) return live[spellID] end }
    ns._Aura.processAura(264735, false, "UNIT_AURA")
    check("the native category word announces the application, no TTS on top", #spokenTTS == 0, tostring(spokenTTS[1]))
    registeredNative.apply = false
    live[264735] = nil
    ns._Aura.processAura(264735, false, "UNIT_AURA")
    live[264735] = { spellId = 264735, auraInstanceID = 32, expirationTime = 0 }
    now = now + 10
    ns._Aura.processAura(264735, false, "UNIT_AURA")
    check("without a registered native word the application is spoken", #spokenTTS == 1 and spokenTTS[1] == "Def CD", tostring(spokenTTS[1]))
    ns._Aura.queueTTS = realQueue
end

-- Detection evidence and native output are separate in player-facing combat information.
do
    local oldSecrecy, oldSpeak = ns._Aura.auraSecrecy, ns._Aura.addonCanSpeak
    local oldTooltip, oldOutput = GameTooltip, ns.RuleOutput.Decide
    local secrecy, own = "never", false
    ns._Aura.auraSecrecy = function() return secrecy end
    ns._Aura.addonCanSpeak = function(_, rule) return own and rule and rule.castByAuraID[42] == 7 end
    local rule = { castByAuraID = { [42] = 7 } }
    check("combat information identifies readable effects", ns._Aura.combatInfo(42, rule) == "spoken")
    secrecy, own = "contextual", true
    check("combat information uses rule cast mapping", ns._Aura.combatInfo(42, rule) == "cast")
    own = false
    check("combat information identifies restricted effects", ns._Aura.combatInfo(42, rule) == "sound")
    secrecy = "unknown"
    check("combat information does not promise unknown effects", ns._Aura.combatInfo(42, rule) == "unknown")
    local lines, status, selected, mediaRegistered = {}, "pending", true, false
    GameTooltip = { AddLine = function(_, text) lines[#lines + 1] = text end }
    ns.RuleOutput.Decide = function(_, _, options)
        check("tooltip output uses the exact effect ID", options.spellID == 42)
        return { native = { selected = selected, category = "defensive", status = status },
            media = { native = { status = mediaRegistered and "registered" or "suppressed" } } }
    end
    ns._Aura.addCombatTooltip(42, rule)
    check("tooltip reports pending category without claiming playback", table.concat(lines):find("registration pending", 1, true) ~= nil)
    lines, status = {}, "failed"
    ns._Aura.addCombatTooltip(42, rule)
    check("tooltip reports failed category registration", table.concat(lines):find("registration failed", 1, true) ~= nil)
    lines, status = {}, "registered"
    ns._Aura.addCombatTooltip(42, rule)
    check("tooltip explains registered category priority", table.concat(lines):find("instead of custom text", 1, true) ~= nil)
    lines, selected = {}, false
    ns._Aura.addCombatTooltip(42, rule)
    check("tooltip warns about missing combat category", table.concat(lines):find("may remain silent", 1, true) ~= nil)
    lines, mediaRegistered = {}, true
    ns._Aura.addCombatTooltip(42, rule)
    check("registered native media prevents a false no-output warning", table.concat(lines):find("may remain silent", 1, true) == nil)
    GameTooltip, ns.RuleOutput.Decide = oldTooltip, oldOutput
    ns._Aura.auraSecrecy, ns._Aura.addonCanSpeak = oldSecrecy, oldSpeak
end

-- Sharing item rules: what Ctrl-click on an item rule shares (ns.ShareUI.groupForRule). Logic only: the row handler
-- (Ctrl-click on a real list row) and the chat link are not testable here.
do
    local realDB = WoWraVoxDB
    local groupForRule = ns.ShareUI.groupForRule
    local function itemRule(name, members) return { name = name, members = members } end
    local t1 = itemRule("Trinket 1", { { slotID = 13 } })
    local t2 = itemRule("Trinket 2", { { slotID = 14, itemID = 193762 } })
    local head = itemRule("Head", { { slotID = 1 } })
    local hoof = itemRule("Hoof", { { itemID = 193762 } })
    local mixed = itemRule("Mixed", { { itemID = 5 }, { slotID = 13 } })
    local starter = { starter = "trinket", name = "Add a trinket", members = {} }
    local function same(group, ...)
        local expected = { ... }
        if #group ~= #expected then return false end
        for i = 1, #expected do
            if group[i] ~= expected[i] then return false end
        end
        return true
    end
    WoWraVoxDB = { items = { t1, head, t2, hoof, mixed, starter }, auras = {}, skills = {} }
    check("share group: trinket 1 shares both trinket rules, in list order", same(groupForRule(t1), t1, t2))
    check("share group: trinket 2 shares the same two", same(groupForRule(t2), t1, t2))
    check("share group: another slot rule shares only itself", same(groupForRule(head), head))
    check("share group: an exact-item rule shares only itself", same(groupForRule(hoof), hoof))
    check("share group: a trinket slot that is not the first member does not count", same(groupForRule(mixed), mixed))
    check("share group: an empty starter shares only itself", same(groupForRule(starter), starter))
    local aura = { name = "aura" }
    check("share group: a rule without members shares only itself", same(groupForRule(aura), aura))
    local outsider = itemRule("Outsider", { { slotID = 13 } })
    check("share group: a trinket rule missing from the list is still included", same(groupForRule(outsider), t1, t2, outsider))
    local many = {}
    for i = 1, 10 do many[i] = itemRule("T" .. i, { { slotID = i % 2 == 0 and 14 or 13 } }) end
    WoWraVoxDB = { items = many }
    local first, last = groupForRule(many[1]), groupForRule(many[10])
    check("share group: at most 8 rules, the clicked one always among them", #first == 8 and first[1] == many[1]
        and #last == 8 and last[8] == many[10] and last[1] == many[1])
    WoWraVoxDB = nil
    check("share group: no database gives only the clicked rule", same(groupForRule(t1), t1))
    WoWraVoxDB = { auras = {} }
    check("share group: no item list gives only the clicked rule", same(groupForRule(t2), t2))
    WoWraVoxDB = realDB
end

-- Cooldown Manager fallback (WoWraVoxTooltip.lua -> ns._Aura.cdmSignal): a buff icon lighting up or going dark speaks
-- for an aura the addon cannot read in combat. MOCKED here: secrecy (C_Secrets and the aura API's answers), the viewer
-- frames, their methods and hooksecurefunc. NOT covered: the real viewer, Blizzard's real call order and timing, and how
-- Divine Purpose really behaves in combat.
do
    local DP, DP_ALT = 223817, 408459
    local hiddenValue = {}
    local realPcall = pcall
    local saved = {
        issecretvalue = issecretvalue, hooksecurefunc = hooksecurefunc, CreateFrame = CreateFrame, GameTooltip = GameTooltip,
        cooldownViewer = C_CooldownViewer, icons = BuffIconCooldownViewer, bars = BuffBarCooldownViewer,
        notify = ns.DebugReport.NoteNotify, queue = ns._Aura.queueTTS, timer = C_Timer, db = WoWraVoxDB,
        secrets = C_Secrets, spell = C_Spell, auras = C_UnitAuras, combat = InCombatLockdown,
        profilesDB = WoWraVoxProfilesDB,
    }
    local combat, secrecyLevel, live, selfBuff, infos = true, 2, {}, {}, {}
    local spoken, tts = {}, {}
    local hookCalls, loaders = {}, {}
    local deferTimers = nil

    issecretvalue = function(value) return value == hiddenValue end
    C_Secrets = { ShouldAurasBeSecret = function() return combat end, GetSpellAuraSecrecy = function() return secrecyLevel end }
    InCombatLockdown = function() return combat end
    C_Spell = { IsSelfBuff = function(spellID) return selfBuff[spellID] == true end,
        GetSpellInfo = function(spellID) return { name = "Spell " .. spellID, iconID = 1 } end }
    C_UnitAuras = { GetPlayerAuraBySpellID = function(spellID) return live[spellID] end }
    C_Timer = { After = function(_, callback) table.insert(timerCallbacks, callback) end,
        NewTimer = function(delay, callback)
            -- Default: the grace delay of a deferred end passes at once; a test sets deferTimers to hold them back.
            if deferTimers then
                local timer = { callback = callback, delay = delay }
                function timer:Cancel() self.cancelled = true end
                table.insert(deferTimers, timer)
                return timer
            end
            callback()
            return { Cancel = function() end }
        end }
    ns.AuraSoundFallback.Refresh = function() end
    ns.AuraSoundFallback.LogAura = function() end
    ns.DebugReport.NoteNotify = function(_, eventKey, _, spellID, source)
        table.insert(spoken, eventKey .. ":" .. tostring(spellID) .. "@" .. tostring(source))
    end
    ns._Aura.queueTTS = function(_, message) table.insert(tts, message); return true, "queued" end

    hooksecurefunc = function(target, name, hook)
        local original = target[name]
        hookCalls[target] = hookCalls[target] or {}
        hookCalls[target][name] = (hookCalls[target][name] or 0) + 1
        target[name] = function(...)
            local result = original and original(...)
            hook(...)
            return result
        end
    end
    CreateFrame = function()
        local frame = {}
        function frame:RegisterEvent() end
        function frame:SetScript(name, handler) self[name] = handler end
        loaders[#loaders + 1] = frame
        return frame
    end

    -- An applied aura brings a new aura instance (unless a test set one); hidden values stay hidden.
    local lastInstance = 1000
    local function newIcon(cooldownID)
        local icon = { cooldownID = cooldownID, isActive = false }
        function icon:TriggerAuraAppliedAlert()
            if self.isActive ~= hiddenValue then self.isActive = true end
            if self.auraInstanceID == nil then lastInstance = lastInstance + 1; self.auraInstanceID = lastInstance end
        end
        -- Blizzard's removed alert leaves isActive and the old aura instance alone (CooldownViewer.lua)...
        function icon:TriggerAuraRemovedAlert() end
        function icon:OnActiveStateChanged() end
        function icon:HookScript() end
        return icon
    end
    -- ...the frame drops the instance and goes dark only in the RefreshData that follows (SetIsActive(false) ->
    -- OnActiveStateChanged).
    local function removeAura(icon)
        icon:TriggerAuraRemovedAlert()
        if icon.auraInstanceID ~= hiddenValue then icon.auraInstanceID = nil end
        if icon.isActive ~= hiddenValue then icon.isActive = false end
        icon:OnActiveStateChanged()
    end
    local function newViewer(icons)
        local pool = { icons = icons, acquired = 0 }
        function pool:EnumerateActive()
            local index = 0
            return function() index = index + 1; return self.icons[index] end
        end
        function pool:Acquire() self.acquired = self.acquired + 1 end
        return { itemFramePool = pool }
    end
    -- Loads the real WoWraVoxTooltip.lua against the mocked viewers (nil = viewer absent).
    local function loadTooltip(icons, bars)
        BuffIconCooldownViewer = icons and newViewer(icons) or nil
        BuffBarCooldownViewer = bars and newViewer(bars) or nil
        GameTooltip = nil
        hookCalls, loaders = {}, {}
        return realPcall(loadTooltipFile)
    end

    do
        local savedClass, savedLevel, savedSlash, savedScreen = UnitClass, UnitLevel, SlashCmdList, ns.showScreenText
        UnitClass = function() return "Paladin", "PALADIN" end
        UnitLevel = function() return 39 end
        SlashCmdList = {}
        local shown = 0
        ns.showScreenText = function(rule, eventKey, text)
            check("echo uses the stack threshold screen output", text == "Switch Seals!" and eventKey == "stacksReached")
            check("echo uses the restored stack anchor", ns.getRuleScreenProfile(rule, eventKey).anchor.x == 440
                and ns.getRuleScreenProfile(rule, eventKey).anchor.y == 28)
            shown = shown + 1
        end
        WoWraVoxDB = { settings = {}, auras = {}, items = {}, skills = {} }
        local icon = newIcon(123)
        local count, unit, echoID = 1, "player", 1311703
        icon.auraInstanceID = 302
        local applications = { value = "" }
        function applications:SetText(value) self.value = value end
        function applications:GetText() return self.value end
        function icon:GetApplicationsFontString() return applications end
        function icon:GetAuraDataUnit() return unit end
        function icon:GetAuraDataCached() return {spellId = echoID, auraInstanceID = self.auraInstanceID, applications = count} end
        function icon:RefreshApplications() end
        check("for echo testing, real CDM hooks load", loadTooltip({icon}))
        local frame
        local oldPresets = ns.AuraPresets
        local talentSelected = true
        ns.AuraPresets = { IsTalentSelected = function(id) return id == 1310735 and talentSelected end }
        local estimate = loadSealEcho()
        frame = { OnEvent = function(_, event, unitOrLevel, update)
            if event == "UNIT_AURA" and unitOrLevel == "player" then
                local updated = type(update) == "table" and update.updatedAuraInstanceIDs
                if type(updated) == "table" and C_UnitAuras.GetAuraDataByAuraInstanceID then
                    for _, instanceID in ipairs(updated) do
                        local aura = C_UnitAuras.GetAuraDataByAuraInstanceID("player", instanceID)
                        if aura then ns._Aura.observeStacks(aura.spellId, aura.applications, instanceID, "aura") end
                    end
                else
                    for spellID, aura in pairs(live) do
                        ns._Aura.observeStacks(spellID, aura.applications, aura.auraInstanceID, "aura")
                    end
                end
            end
            ns.SealEcho.HandleEvent(event, unitOrLevel, update)
        end }
        check("the seal echo preset cannot be added below level 40",
            not ns.SealEcho.IsAvailable() and ns.SealEcho.GetOrCreateRule() == nil)
        frame:OnEvent("PLAYER_LEVEL_UP", 40)
        talentSelected = false
        check("level 40 without Unsealed Wrath does not offer the preset", not ns.SealEcho.IsAvailable())
        talentSelected = true
        check("selected Unsealed Wrath makes the preset available without adding a rule",
            ns.SealEcho.IsAvailable() and not ns.SealEcho.IsEnabled() and #WoWraVoxDB.auras == 0)
        local preset = ns.SealEcho.GetOrCreateRule()
        check("the preset creates one regular aura rule with six triggers and audio on by default",
            ns.SealEcho.IsEnabled() and preset.id and #preset.spellIDs == 6
            and preset.stackThresholdEnabled and preset.stackThreshold == 3 and preset.stacksReachedEnabled
            and not preset.applyEnabled and not preset.screenProfiles.stacksReached.enabled
            and ns.SealEcho.GetOrCreateRule() == preset and #WoWraVoxDB.auras == 1)
        local legacyScreen = { enabled = true, text = "Legacy screen", iconEnabled = true,
            anchor = { point = "CENTER", relativePoint = "CENTER", x = 440, y = 28 } }
        local legacyEcho = { presetID = "seal-echoes", echoExperimental = false,
            applyEnabled = true, applyMessage = "Legacy output", applySoundEnabled = true,
            applySoundMediaName = "Legacy tone", applySoundKitID = 4321, applySoundChannel = "SFX",
            applyScreenEnabled = true, applyScreenText = "Legacy screen", applyScreenIconEnabled = true,
            screenProfiles = { apply = legacyScreen } }
        ns.SealEcho.MigrateRule(legacyEcho)
        check("legacy Echo migrates apply outputs to stacksReached and keeps experimental opt-in",
            legacyEcho.stackThresholdEnabled == true and legacyEcho.stackThreshold == 3
            and legacyEcho.stacksReachedEnabled == true and legacyEcho.stacksReachedMessage == "Legacy output"
            and legacyEcho.stacksReachedSoundEnabled == true and legacyEcho.stacksReachedSoundMediaName == "Legacy tone"
            and legacyEcho.stacksReachedSoundKitID == 4321 and legacyEcho.stacksReachedSoundChannel == "SFX"
            and legacyEcho.screenProfiles.stacksReached ~= legacyScreen
            and legacyEcho.screenProfiles.stacksReached.anchor ~= legacyScreen.anchor
            and legacyEcho.screenProfiles.stacksReached.anchor.x == 440 and legacyEcho.echoExperimental == false)
        legacyEcho.applyMessage = "Edited after migration"
        ns.SealEcho.MigrateRule(legacyEcho)
        check("legacy Echo output migration is idempotent", legacyEcho.stacksReachedMessage == "Legacy output")
        preset.screenProfiles.apply = legacyScreen
        preset.screenProfiles.stacksReached.anchor.y = 420
        check("legacy Start position can be restored explicitly without changing the Start profile",
            ns.SealEcho.UseStartPosition(preset) and preset.screenProfiles.stacksReached.anchor ~= legacyScreen.anchor
            and preset.screenProfiles.stacksReached.anchor.x == 440 and not ns.SealEcho.GetStartPosition(preset))
        preset.screenProfiles.stacksReached.enabled = true -- screen output stays opt-in for the preset
        icon:RefreshApplications()
        count = 2; icon:RefreshApplications()
        count = hiddenValue; icon:RefreshApplications()
        check("one, two and unknown stacks stay silent", shown == 0)
        unit = "target"; count = 3; icon:RefreshApplications()
        check("CDM target stacks stay silent", shown == 0)
        local readCached = icon.GetAuraDataCached
        function icon:GetAuraDataCached() return { spellId = hiddenValue, applications = count } end
        function icon:GetLinkedSpell() return echoID end
        unit = "player"; count = 2; applications:SetText("2")
        count = 2; applications:SetText("3")
        check("visible CDM counter announces immediately at the 2-to-3 stack change",
            shown == 1 and tts[#tts] == "Switch Seals!")
        unit = "player"; icon:RefreshApplications(); icon:RefreshApplications()
        check("CDM confirmation after the counter does not duplicate the alert", shown == 1 and tts[#tts] == "Switch Seals!")
        icon.GetAuraDataCached, icon.GetLinkedSpell = readCached, nil
        live[echoID] = { applications = 3, auraInstanceID = 302 }
        frame:OnEvent("UNIT_AURA", "player")
        check("the same instance from both sources stays deduplicated", shown == 1)
        live[echoID].applications = 1; frame:OnEvent("UNIT_AURA", "player")
        live[echoID].applications = 3; frame:OnEvent("UNIT_AURA", "player")
        check("stale direct snapshots cannot rearm or duplicate a fresh CDM threshold", shown == 1)
        now = now + 2
        live[echoID].applications = 1; frame:OnEvent("UNIT_AURA", "player")
        live[echoID].applications = 3; frame:OnEvent("UNIT_AURA", "player")
        check("a readable drop below three rearms after CDM freshness expires", shown == 2)
        echoID = 1328206; icon.auraInstanceID = 303; count = hiddenValue
        C_UnitAuras.GetAuraApplicationDisplayCount = function(unitToken, instanceID)
            if unitToken == "player" and instanceID == 303 then return tostring(count) end
        end
        count = 2; icon:RefreshApplications()
        count = 3
        icon:RefreshApplications()
        check("another seal echo can reach its own threshold via a public display count", shown == 3)
        C_UnitAuras.GetAuraApplicationDisplayCount = nil
        live[1311703] = nil
        local updatedCount = 2
        C_UnitAuras.GetAuraDataByAuraInstanceID = function(_, id)
            if id == 305 then return { spellId = 1311703, applications = updatedCount } end
        end
        frame:OnEvent("UNIT_AURA", "player", { updatedAuraInstanceIDs = { 305 } })
        updatedCount = 3
        frame:OnEvent("UNIT_AURA", "player", { updatedAuraInstanceIDs = { 305 } })
        check("Echo of Command can use its instance update without a spell query or CDM frame", shown == 4)
        C_UnitAuras.GetAuraDataByAuraInstanceID = nil
        combat = false
        local readPlayerAura = icon.GetAuraDataCached
        function icon:GetAuraDataCached()
            return { spellId = echoID, auraInstanceID = self.auraInstanceID, applications = hiddenValue }
        end
        local applicationText = "2"
        function icon:GetApplicationsText() return applicationText end
        icon.auraInstanceID = 306; icon:RefreshApplications()
        applicationText = "3"; icon:RefreshApplications()
        frame:OnEvent("UNIT_AURA", "player", {})
        icon:RefreshApplications()
        check("the CDM icon's public count works even when the direct player query returns no aura", shown == 5)
        icon.GetAuraDataCached = readPlayerAura
        icon.GetApplicationsText = nil
        combat = true
        live[1311703] = { applications = 3, auraInstanceID = 305 }
        preset.enabled = false
        icon.auraInstanceID = 304; icon:RefreshApplications()
        check("the player can disable echo warnings", shown == 5)
        local fallback = ns.AuraSoundFallback
        local oldLog, oldDebug = fallback.Log, fallback.debugEnabled
        local lines = {}
        check("echo debug is off by default", not ns.SealEcho.IsProbing())
        fallback.debugEnabled = true
        fallback.Log = function(category, line) if category == "ECHO" then lines[#lines + 1] = line end end
        combat = false
        ns.SealEcho.HandleEvent("PLAYER_REGEN_DISABLED")
        frame:OnEvent("PLAYER_ENTERING_WORLD")
        combat = true
        ns.AuraCDM.SampleStacks()
        ns.SealEcho.TraceAuraUpdate({ updatedAuraInstanceIDs = { 302 } })
        frame:OnEvent("UNIT_AURA", "player", { updatedAuraInstanceIDs = { 302 } })
        combat = false
        ns.SealEcho.HandleEvent("PLAYER_REGEN_ENABLED")
        local savedFight = ns.SealEcho.GetLastFightTrace()
        local trace = table.concat(savedFight and savedFight.lines or {}, "\n")
        check("probe separates player counts, UNIT_AURA updates, and CDM counts",
            trace:find("player 1311703 readable count=3", 1, true)
            and trace:find("UNIT_AURA updatedAuraInstanceIDs 1", 1, true)
            and trace:find("CDM aura 1328206 spell=1328206 count=3 instance=304 source=aura", 1, true))
        check("the diagnostic does not re-enable disabled audio", shown == 5)
        fallback.Log, fallback.debugEnabled = oldLog, oldDebug

        live[1311703] = nil
        local oldFrame, oldPlayer, oldCursor = CreateFrame, PlayerFrame, GetCursorPosition
        local oldUIParent, oldGUID = UIParent, UnitGUID
        local row, target, cursorX = nil, "Target-A", 100
        local nativeAuras = {}
        PlayerFrame = {}
        UIParent = { GetCenter = function() return 100, 100 end }
        UnitGUID = function(unit) if unit == "target" then return target end end
        GetCursorPosition = function() return cursorX, 100 end
        local function region()
            local frame = { shown = true }
            function frame:SetSize(width, height) self.width, self.height = width, height end
            function frame:SetAllPoints(target) self.anchor = target end
            function frame:SetTexture(texture) self.texture = texture end
            function frame:AddMaskTexture(mask) self.mask = mask end
            function frame:SetPoint(...) self.point = { ... } end
            function frame:Show() self.shown = true end
            function frame:Hide()
                local shown = self.shown
                self.shown = false
                if shown and self.OnHide then self:OnHide() end
            end
            function frame:SetShown(shown) if shown then self:Show() else self:Hide() end end
            function frame:IsShown() return self.shown end
            function frame:IsMouseOver() return self.hovered == true end
            function frame:SetScript(event, handler) self[event] = handler end
            function frame:EnableMouse(enabled) self.mouse = enabled end
            return frame
        end
        CreateFrame = function(kind, name, parent, template)
            local frame = region()
            if parent == UIParent then
                row = frame
                function row:ClearAllPoints() self.point = nil end
                function row:GetCenter() return 250, 180 end
                function row:GetEffectiveScale() return 1 end
                function row:GetFrameLevel() return 1 end
                function row:SetMovable(movable) self.movable = movable end
                function row:SetClampedToScreen(clamped) self.clamped = clamped end
                function row:RegisterForDrag(button) self.dragButton = button end
                function row:StartMoving() self.moving = true end
                function row:StopMovingOrSizing() self.moving = false end
            elseif kind == "AuraContainer" then
                frame.nativeSlots = {}
                function frame:SetEditModePreviewEnabled(enabled) self.preview = enabled end
                function frame:SetUnit(unit) self.unit = unit end
                function frame:SetEnabled(enabled) self.enabled = enabled end
                function frame:SetAuraSlotEnabled(key, enabled) self.nativeSlots[key].enabled = enabled end
                function frame:AddAuraSlot(key, filter, options)
                    local button = region()
                    function button:SetIcon(icon) self.icon = icon end
                    function button:SetApplicationBar(bar, range) self.bar, self.range = bar, range end
                    options.initializeFrame(button)
                    self.nativeSlots[key] = { button = button, filter = filter, options = options }
                end
            elseif kind == "StatusBar" then
                frame.CreateMaskTexture = region
                function frame:SetStatusBarTexture(texture)
                    self.barTexture = region()
                    self.barTexture:SetTexture(texture)
                end
                function frame:GetStatusBarTexture() return self.barTexture end
            elseif template == "BackdropTemplate" then
                row.outline = frame
                function frame:SetBackdrop() end
                function frame:SetBackdropBorderColor() end
                function frame:SetFrameLevel() end
            elseif kind == "Button" and parent == row.outline then
                row.grip = frame
                function frame:SetNormalTexture() end
                function frame:SetHighlightTexture() end
                function frame:SetPushedTexture() end
            elseif parent ~= row then
                return oldFrame(kind, name, parent, template)
            end
            return frame
        end
        -- Simulated native rendering. The real addon never reads this table.
        local function visibleBubbles()
            local count = 0
            if not (row and row.shown and row.view and row.view.shown) then return count end
            for _, slot in pairs(row.view.nativeSlots) do
                local filter = slot.options.candidateFilters.includeSpellIDs
                for spellID in pairs(filter) do
                    local stacks = nativeAuras[spellID]
                    if stacks and stacks >= slot.button.range.maxApplications then
                        count = count + 1
                        break
                    end
                end
            end
            return count
        end
        local function estimatedStacks()
            if estimate.expires and estimate.expires <= now then return 0 end
            return estimate.count or 0
        end
        local oldGroup, oldEnum = IsInGroup, Enum
        local grouped = false
        IsInGroup = function() return grouped end
        Enum = { PlayerSwingType = { MainHand = 0 } }
        preset.enabled = true
        combat = false
        ns.SealEcho.HandleEvent("PLAYER_REGEN_ENABLED")
        combat = true
        ns.SealEcho.HandleEvent("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 20918)
        local function feedback(action, school)
            ns.SealEcho.HandleEvent("UNIT_COMBAT", "target", action, "", 42, school or 1)
        end
        local function swingAt(at, result, hand)
            now = at
            ns.SealEcho.HandleEvent("PLAYER_SWING", 3, hand)
            if result then
                now = at + 0.45
                feedback(result)
            end
        end
        swingAt(100, "WOUND", 0)
        local firstPip = row.view.nativeSlots.Echo1
        check("native Echo slot displays the player's aura with a round, bound icon above PlayerFrame",
            row.point[2] == PlayerFrame and row.point[3] == "TOP" and row.view.unit == "player"
            and firstPip.enabled and firstPip.filter == "HELPFUL"
            and firstPip.options.candidateFilters.includeSpellIDs[1311703] == true
            and firstPip.button.bar.barTexture == firstPip.button.icon and firstPip.button.icon.mask ~= nil)
        check("a confirmed hit advances the estimate independently of the native bubbles",
            estimatedStacks() == 1 and visibleBubbles() == 0)
        nativeAuras[1311703] = 2
        check("native count fills two bubbles while the estimate is still one",
            visibleBubbles() == 2 and estimatedStacks() == 1 and shown == 5)
        check("bubble row supports clamped left-button dragging", row.mouse and row.movable and row.clamped
            and row.dragButton == "LeftButton")
        check("the anchor starts hidden", not row.outline.shown)
        row.hovered = true
        row:OnUpdate()
        check("the anchor appears on hover", row.outline.shown)
        row:OnDragStart()
        check("holding and dragging starts moving the bubble row", row.moving)
        row:OnDragStop()
        local position = WoWraVoxDB.settings.echoBubblePosition
        check("releasing the drag saves and reapplies an independent HUD position",
            not row.moving and position.x == 150 and position.y == 80
            and row.point[2] == UIParent and row.point[4] == position.x and row.point[5] == position.y)
        row.grip:OnMouseDown("LeftButton")
        row.hovered, cursorX = false, 115
        row:OnUpdate()
        check("dragging the hover grip resizes the native slots and keeps the anchor visible",
            row.height == 30 and row.slots[3].height == 30 and row.outline.shown)
        row.grip:OnMouseUp()
        row:OnUpdate()
        check("the resize grip saves the size and hides after leaving the anchor",
            WoWraVoxDB.settings.echoBubbleSize == 30 and not row.outline.shown)
        feedback("WOUND")
        swingAt(103, "MISS")
        feedback("WOUND")
        swingAt(106, "DODGE", 0)
        swingAt(109, "PARRY", 0)
        swingAt(110, "WOUND", 1)
        swingAt(111, "WOUND", 2)
        swingAt(112, "WOUND", 0)
        check("one result per own swing; miss, dodge, parry and other hands add no stacks", shown == 5 and estimatedStacks() == 2)

        swingAt(114, nil, 0)
        feedback("WOUND", 2)
        target = "Target-B"
        ns.SealEcho.HandleEvent("PLAYER_TARGET_CHANGED")
        feedback("WOUND")
        swingAt(115, nil, 0)
        now = 118.1
        feedback("WOUND")
        check("wrong school, target changes and expired feedback leave the count at two", shown == 5)

        swingAt(119, "WOUND", 0)
        check("the third confirmed hit speaks without a hidden CDM notification",
            shown == 6 and tts[#tts] == "Switch Seals!" and estimatedStacks() == 3)
        echoID, icon.auraInstanceID = 1311703, 400
        applications:SetText("3")
        applications:SetText("2")
        check("a readable CDM correction updates only the estimate",
            estimatedStacks() == 2 and visibleBubbles() == 2 and shown == 6)
        swingAt(120, "WOUND", 0)
        applications:SetText("3")
        check("readable CDM confirms and corrects an estimate without reannouncing", shown == 6)

        ns.SealEcho.HandleEvent("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 20287)
        check("switching seals hides the previous seal's native view immediately",
            estimatedStacks() == 0 and visibleBubbles() == 0 and not row.views[1311703].shown)
        nativeAuras[1311704] = 1
        echoID, icon.auraInstanceID = 1311704, 401
        now = 123
        applications:SetText("1")
        swingAt(123, "WOUND", 0)
        check("the new seal's native slot displays only matching Echo auras",
            visibleBubbles() == 1 and row.view.nativeSlots.Echo1.options.candidateFilters.includeSpellIDs[1311704])
        swingAt(126, nil, 0)
        applications:SetText("2")
        feedback("WOUND")
        check("CDM before the swing event or hit result credits each hit once", shown == 6)
        swingAt(129, "WOUND", 0)
        check("third hit for the new seal speaks", shown == 7)
        now = 130
        ns.SealEcho.ObserveRemoved(401)
        swingAt(131, "WOUND", 0)
        swingAt(134, "WOUND", 0)
        check("a removed echo starts the next cycle at one", shown == 7)
        swingAt(137, "WOUND", 0)
        check("a new echo cycle can speak again", shown == 8)

        now = 153
        nativeAuras[1311704] = nil
        check("the native view loses expired bubbles before another swing", visibleBubbles() == 0)
        applications:SetText("2")
        applications:SetText("3")
        check("a late report from the same instance keeps the threshold alert latched", shown == 8)

        ns.SealEcho.ObserveRemoved(401)
        icon.auraInstanceID = 402
        swingAt(156, "WOUND", 0)
        swingAt(159, "WOUND", 0)
        applications:SetText("1")
        swingAt(162, "WOUND", 0)
        check("a readable downward correction delays the threshold", shown == 8)
        swingAt(165, "WOUND", 0)
        check("the next confirmed hit crosses the corrected threshold", shown == 9)

        grouped = true
        ns.SealEcho.HandleEvent("GROUP_ROSTER_UPDATE")
        applications:SetText("2")
        applications:SetText("3")
        check("joining a group does not replay the same Echo alert", shown == 9)
        swingAt(180, "WOUND", 0)
        swingAt(183, "WOUND", 0)
        swingAt(186, "WOUND", 0)
        nativeAuras[1311704] = 3
        check("the native view tracks Echoes in groups while swing inference stays disabled",
            not ns.SealEcho.CanEstimate() and shown == 9 and visibleBubbles() == 3)
        nativeAuras[1311704] = nil
        grouped = false
        ns.SealEcho.HandleEvent("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 20918)
        now = 190
        target = "Target-C"
        ns.SealEcho.HandleEvent("PLAYER_TARGET_CHANGED")
        feedback("WOUND")
        swingAt(190.05, nil, 0)
        check("the first physical hit on a new target counts when feedback arrives before the swing event",
            estimatedStacks() == 1)

        target = "Target-D"
        swingAt(193, nil, 0)
        ns.SealEcho.HandleEvent("PLAYER_TARGET_CHANGED")
        feedback("WOUND")
        check("a delayed target-change event keeps a swing already aimed at the new target", estimatedStacks() == 2)

        swingAt(196, nil, 0)
        now = 196.1
        ns.SealEcho.HandleEvent("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 20287)
        now = 196.2
        feedback("WOUND")
        feedback("WOUND")
        check("switching seals between swing and impact counts the hit once for the new seal",
            estimatedStacks() == 1 and row.view == row.views[1311704] and shown == 9)

        now = 200
        ns.SealEcho.HandleEvent("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 20918)
        feedback("PARRY")
        swingAt(200.05, nil, 0)
        feedback("WOUND")
        check("a reordered parry consumes the swing without adding a stack", estimatedStacks() == 0)

        swingAt(201, nil, 0)
        target = "Target-E"
        feedback("WOUND")
        ns.SealEcho.HandleEvent("PLAYER_TARGET_CHANGED")
        check("new-target feedback leaves the old swing unresolved", estimatedStacks() == 0)
        swingAt(201.05, nil, 0)
        check("feedback for the new target cannot confirm a swing aimed at the old one", estimatedStacks() == 1)

        ns.SealEcho.HandleEvent("PLAYER_ENTERING_WORLD")
        combat = false
        estimate = loadSealEcho()
        ns.SealEcho.HandleEvent("PLAYER_LEVEL_UP", 40)
        ns.SealEcho.HandleEvent("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 20918)
        combat = true
        swingAt(203, "WOUND", 0)
        check("recreating the bubble row restores both the dragged position and size",
            estimatedStacks() == 1 and row.point[2] == UIParent and row.point[4] == 150
            and row.point[5] == 80 and row.height == 30)

        local function delayedHitAfterSeal(castID, at)
            swingAt(at, nil, 0)
            now = at + 0.1
            ns.SealEcho.HandleEvent("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", castID)
            feedback("WOUND", 2)
            check("holy damage does not count as the first hit of the new seal", estimatedStacks() == 0)
            now = at + 1.5
            feedback("WOUND")
            feedback("WOUND")
            check("delayed physical feedback uses the original swing window and counts once",
                estimatedStacks() == 1 and shown == 9)
        end

        delayedHitAfterSeal(21084, 206)
        delayedHitAfterSeal(1311649, 209)
        delayedHitAfterSeal(20292, 212)
        delayedHitAfterSeal(1311656, 215)

        local oldNextFrame, nextFrame = RunNextFrame, nil
        RunNextFrame = function(callback) nextFrame = callback end
        live[20919] = { spellId = 20919 }
        live[1311703] = nil
        echoID, icon.auraInstanceID = 1311703, 403
        local cdmExpires = 229
        function icon:GetAuraDataCached()
            return { spellId = echoID, auraInstanceID = self.auraInstanceID,
                applications = hiddenValue, expirationTime = cdmExpires }
        end
        combat, now = false, 220
        applications.value = "2"
        ns.SealEcho.HandleEvent("PLAYER_REGEN_ENABLED")
        check("the resting CDM sample waits for the next UI frame", nextFrame ~= nil and shown == 9)
        nextFrame()
        check("the resting CDM sample is silent even when the direct Echo aura is absent", shown == 9)

        combat = true
        ns.SealEcho.HandleEvent("PLAYER_REGEN_DISABLED")
        check("the next fight starts from the two stacks read directly off the CDM label", estimatedStacks() == 2)
        swingAt(222, "WOUND", 0)
        check("the next confirmed hit reaches three from the resting CDM baseline", estimatedStacks() == 3 and shown == 10)

        combat, now = false, 227
        applications.value = "3"
        ns.SealEcho.HandleEvent("PLAYER_REGEN_ENABLED")
        nextFrame()
        check("a three-stack snapshot never emits a second alert", shown == 10)
        combat, now = true, 229.1
        ns.SealEcho.HandleEvent("PLAYER_REGEN_DISABLED")
        check("a resting CDM snapshot expires at the reported aura expiration", estimatedStacks() == 0)
        swingAt(230, "WOUND", 0)
        check("the next hit after expiration starts a new cycle at one", estimatedStacks() == 1 and shown == 10)

        combat, now = false, 231
        applications.value = "3"
        cdmExpires = 240
        ns.SealEcho.HandleEvent("PLAYER_REGEN_ENABLED")
        combat = true
        nextFrame()
        check("a resting callback skips its CDM read if combat has already started", estimatedStacks() == 1)
        ns.SealEcho.HandleEvent("PLAYER_REGEN_DISABLED")
        check("skipping the delayed sample preserves the current one-stack estimate", estimatedStacks() == 1)
        ns.SealEcho.HandleEvent("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 20292)
        echoID, icon.auraInstanceID = 1311704, 404
        applications:SetText("2")
        nativeAuras[1311704] = 3
        check("native three-stack rendering alone does not fire TTS", visibleBubbles() == 3 and shown == 10)
        swingAt(234, nil, 0)
        applications:SetText("3")
        check("readable CDM crossing speaks once independently of the native bubbles", shown == 11)
        feedback("WOUND")
        applications:SetText("3")
        check("the later swing result and repeat CDM count stay silent", shown == 11)

        row.hovered = true
        row:OnUpdate()
        row.grip:OnMouseDown("LeftButton")
        preset.enabled = false
        ns.SealEcho.RefreshBubbles()
        check("disabling the rule hides the frame and finishes its active resize", not row.shown and not row.resizeX)
        preset.enabled = true
        ns.SealEcho.RefreshBubbles()
        check("reenabling the rule restores the same native view and anchor size", visibleBubbles() == 3 and row.height == 30)

        RunNextFrame, live[20919] = oldNextFrame, nil

        UIParent, UnitGUID = oldUIParent, oldGUID
        CreateFrame, PlayerFrame, GetCursorPosition = oldFrame, oldPlayer, oldCursor
        IsInGroup, Enum = oldGroup, oldEnum
        ns.AuraPresets = oldPresets
        ns.SealEcho = nil
        UnitClass, UnitLevel, SlashCmdList, ns.showScreenText = savedClass, savedLevel, savedSlash, savedScreen
        WoWraVoxDB = saved.db
    end

    do
        local oldDB, resetRule, hasCharges, stopRule = WoWraVoxDB, ns.SkillTracking.ResetRule,
            ns.SkillTracking.HasCharges, ns.cooldownStopRule
        local reset, stopped = 0, 0
        local oldSpell = { id = "spell-1", spellID = 10, name = "Custom name", triggerType = "chargeGained",
            readyMessage = "Ready", voiceID = 7, specIDs = { 66 } }
        local otherSpell = { id = "spell-2", spellID = 20 }
        WoWraVoxDB = { skills = { oldSpell, otherSpell } }
        ns.SkillTracking.ResetRule = function(rule) if rule == oldSpell then reset = reset + 1 end end
        ns.SkillTracking.HasCharges = function(id) return id == 30 end
        ns.cooldownStopRule = function(rule) if rule == oldSpell then stopped = stopped + 1 end end
        check("replacing a spell rejects a duplicate in the same profile",
            not ns.ReplaceSkillSource(oldSpell, { id = 20, name = "Other" }, "Original")
            and oldSpell.spellID == 10 and reset == 0)
        check("replacing a spell preserves rule identity, outputs, voice, spec and a compatible trigger",
            ns.ReplaceSkillSource(oldSpell, { id = 30, name = "Replacement", icon = 130 }, "Original")
            and #WoWraVoxDB.skills == 2 and oldSpell.id == "spell-1" and oldSpell.spellID == 30
            and oldSpell.icon == 130 and oldSpell.name == "Custom name" and oldSpell.readyMessage == "Ready"
            and oldSpell.voiceID == 7 and oldSpell.specIDs[1] == 66 and oldSpell.triggerType == "chargeGained"
            and reset == 1 and stopped == 1)
        oldSpell.name = "Replacement"
        check("replacing an auto-named spell updates its label and falls back when charges are unavailable",
            ns.ReplaceSkillSource(oldSpell, { id = 40, name = "Cooldown Spell" }, "Replacement")
            and oldSpell.name == "Cooldown Spell" and oldSpell.triggerType == "cooldown")
        WoWraVoxDB, ns.SkillTracking.ResetRule, ns.SkillTracking.HasCharges, ns.cooldownStopRule =
            oldDB, resetRule, hasCharges, stopRule
    end

    do
        local oldSpell, oldBook, oldEnum, oldChat = C_Spell, C_SpellBook, Enum, ChatFrameUtil
        local oldFocus = GetCurrentKeyBoardFocus
        local search = ns.spellSearch
        local link = "|cff71d5ff|Hspell:92001:0|h[Test Blessing]|h|r"
        local data = { [92001] = "Test Blessing", [920012] = "Test Blessing", [92002] = "Test Blessing II" }
        local requested, chatOpen = nil, false
        C_Spell = {
            GetSpellInfo = function(id)
                if data[id] then return { name = data[id], spellID = id } end
            end,
            GetSpellIDForSpellIdentifier = function(name)
                return name == "Test Blessing" and 92001 or nil
            end,
            RequestLoadSpellData = function(id) requested = id end,
        }
        Enum = { SpellBookSpellBank = { Player = 0 } }
        C_SpellBook = {
            GetNumSpellBookSkillLines = function() return 1 end,
            GetSpellBookSkillLineInfo = function() return { itemIndexOffset = 0, numSpellBookItems = 2 } end,
            GetSpellBookItemType = function(slot) return 1, nil, slot == 1 and 920012 or 92002 end,
            GetSpellBookItemName = function(slot) return slot == 1 and data[920012] or data[92002] end,
        }
        check("spell hyperlinks preserve the exact ID and reject item links, multiple links and invalid IDs",
            search.linkID(link) == 92001 and search.linkID("|Hspell:92002|h[Test Blessing II]|h") == 92002
            and not search.linkID(link .. link) and not search.linkID("|Hitem:92001|h[Item]|h")
            and not search.linkID("|Hspell:2147483648|h[Invalid]|h"))
        local results = search.skillResults("92001")
        check("a numeric cooldown lookup finds an ID outside the spellbook and ignores partial IDs",
            #results == 1 and search.enterResult(results).id == 92001)
        results = search.skillResults(link)
        check("a pasted link selects one exact cooldown spell", #results == 1 and results[1].id == 92001)
        results = search.skillResults("Test Blessing")
        check("same-name cooldown variants require a choice",
            #results == 3 and results[1].id == 92001 and results[2].id == 920012 and not search.enterResult(results))
        results = search.skillResults("Test Blessing II")
        check("Enter accepts an unambiguous exact match", search.enterResult(results).id == 92002)
        local pending
        results, pending = search.skillResults("92003")
        check("uncached spell waits for data", pending and requested == 92003 and not search.enterResult(results, pending))
        data[92003] = "Loaded Spell"
        results, pending = search.skillResults("92003")
        check("refreshing after data loads displays the requested spell", not pending and search.enterResult(results).id == 92003)

        ChatFrameUtil = { GetActiveWindow = function() return chatOpen end }
        local function input(visible, focused)
            return {
                IsVisible = function() return visible end,
                HasFocus = function() return focused end,
                SetFocus = function() focused = true end,
                SetText = function(self, value) self.value = value end,
            }
        end
        local aura, skill = input(true, true), input(false, false)
        GetCurrentKeyBoardFocus = function() return aura end
        check("shift-click routes to the focused visible aura field",
            search.acceptLink(link, nil, aura, skill) == aura and aura.value == "92001" and not skill.value)
        aura, skill = input(false, false), input(true, false)
        GetCurrentKeyBoardFocus = function() return nil end
        check("spellbook button keeps the visible cooldown field armed after focus moves to the book",
            search.acceptLink(link, skill, aura, skill) == skill and skill.value == "92001")
        chatOpen = true
        check("Blizzard chat keeps priority even while a spell field is armed", not search.acceptLink(link, skill, aura, skill))
        chatOpen = false
        check("a hidden spell field cannot receive an armed link",
            not search.acceptLink(link, aura, aura, input(false, false)))
        C_Spell, C_SpellBook, Enum, ChatFrameUtil = oldSpell, oldBook, oldEnum, oldChat
        GetCurrentKeyBoardFocus = oldFocus
    end

    do
        local oldFixed = ns.fixedSpellTimings
        ns.fixedSpellTimings = { [92005] = { cooldown = 24, effect = 8 }, [92006] = { cooldown = 18 } }
        local duration, estimated = ns.SpellTiming.Effect({}, 92005, nil, {})
        check("fixed effect duration and cooldown are independent", duration == 8 and estimated
            and ns.SpellTiming.Cooldown({}, 92005, false) == 24 and not ns.SpellTiming.Effect({}, 92006, nil, {}))
        duration, estimated = ns.SpellTiming.Effect({ durationOverride = 9 }, 92005, 10, { [92005] = 11 })
        check("readable aura duration wins over a saved observation, override and catalog", duration == 10 and not estimated)
        duration, estimated = ns.SpellTiming.Effect({}, 92007, nil, { [92007] = 11 })
        check("an unlisted effect reuses its previously observed duration", duration == 11 and estimated)
        local previousProfiles, previousHandleEvent = WoWraVoxProfilesDB, ns.SkillTracking.HandleEvent
        local previousShowPopup, previousCombat = StaticPopup_Show, InCombatLockdown
        WoWraVoxProfilesDB = {}
        ns.SkillTracking.HandleEvent = function() end
        local prompts = 0
        StaticPopup_Show = function(key)
            if key == "WOWRAVOX_BACKGROUND_LEARNING" then prompts = prompts + 1; return {} end
        end
        InCombatLockdown = function() return false end
        ns.MaybeAskAboutSpellLearning()
        ns.MaybeAskAboutSpellLearning()
        local consent = StaticPopupDialogs.WOWRAVOX_BACKGROUND_LEARNING
        consent.OnCancel(nil, nil, "timeout")
        check("background learning asks once and starts disabled until a choice", prompts == 1 and not ns.SpellTiming.GetLearningMode())
        local event = {
            addedAuras = {
                { spellId = 92008, sourceUnit = "player", duration = 22 },
                { spellId = 92009, sourceUnit = "party1", duration = 44 },
            },
        }
        ns.onEvent(ns.eventFrame, "UNIT_AURA", "player", event)
        check("an unconfigured effect is ignored without consent", not ns.learnedDurations()[92008])
        consent.OnAccept()
        ns.onEvent(ns.eventFrame, "UNIT_AURA", "player", event)
        local learned = ns.learnedDurations()
        check("a readable own effect is learned before it has a rule", ns.SpellTiming.Effect({}, 92008, nil, learned) == 22
            and learned[92009] == nil)
        consent.OnAlt()
        check("checkpoint mode is selected only through its explicit choice", ns.SpellTiming.GetLearningMode() == "checkpoint")
        consent.OnCancel(nil, nil, "clicked")
        check("declining disables background learning", not ns.SpellTiming.IsLearning())
        WoWraVoxProfilesDB, ns.SkillTracking.HandleEvent = previousProfiles, previousHandleEvent
        StaticPopup_Show, InCombatLockdown = previousShowPopup, previousCombat
        ns.spellLearningAsked = nil
        ns.fixedSpellTimings = oldFixed
    end

    do
        local oldShow, oldCombat, oldChat, oldReload = StaticPopup_Show, InCombatLockdown, DEFAULT_CHAT_FRAME, ns.reloadUI
        local shown, reloads, messages = 0, 0, 0
        local combat, popupAvailable = false, true
        StaticPopup_Show = function(key)
            if key == "WOWRAVOX_SAVE_LEARNING" and popupAvailable then shown = shown + 1; return {} end
        end
        InCombatLockdown = function() return combat end
        DEFAULT_CHAT_FRAME = { AddMessage = function(_, text)
            if text:find("/reload", 1, true) then messages = messages + 1 end
        end }
        ns.reloadUI = function()
            if combat then return false end
            reloads = reloads + 1
            return true
        end
        local dialog = StaticPopupDialogs.WOWRAVOX_SAVE_LEARNING
        ns.showLearningSavePrompt()
        check("showing the dungeon save dialog does not reload", shown == 1 and reloads == 0 and messages == 0)
        check("Later and Escape do not schedule a reload", not dialog.OnCancel and dialog.hideOnEscape)
        dialog.OnAccept()
        check("the confirmation requests a reload immediately", reloads == 1)
        combat = true
        dialog.OnAccept()
        ns.showLearningSavePrompt()
        check("combat at exit or on confirmation falls back to chat", shown == 1 and reloads == 1 and messages == 2)
        combat, popupAvailable = false, false
        ns.showLearningSavePrompt()
        check("an unavailable popup falls back to chat without reloading", reloads == 1 and messages == 3)
        StaticPopup_Show, InCombatLockdown, DEFAULT_CHAT_FRAME, ns.reloadUI = oldShow, oldCombat, oldChat, oldReload
    end

    do
        local oldProfiles, oldCreate, oldStub = WoWraVoxProfilesDB, CreateFrame, LibStub
        local oldCompartment, oldShift, oldToggle = AddonCompartmentFrame, IsShiftKeyDown, ns.ToggleOptions
        local oldChanged = ns.SpellTiming.onLearningStateChanged
        local frame, brokerEntry, compartmentEntry, settingsClicks, shift = nil, nil, nil, 0, false
        WoWraVoxProfilesDB = {}
        CreateFrame = function()
            frame = {
                RegisterEvent = function() end,
                UnregisterAllEvents = function() end,
                SetScript = function(self, _, handler) self.event = handler end,
            }
            return frame
        end
        LibStub = function()
            return { NewDataObject = function(_, _, entry) brokerEntry = entry; return entry end }
        end
        AddonCompartmentFrame = { RegisterAddon = function(_, entry) compartmentEntry = entry end }
        IsShiftKeyDown = function() return shift end
        ns.ToggleOptions = function() settingsClicks = settingsClicks + 1 end
        loadLauncherFile()
        frame.event()
        local plainIcon = brokerEntry.icon
        check("both launchers start with the regular logo before consent", plainIcon == compartmentEntry.icon)
        shift = true
        brokerEntry.OnClick(nil, "LeftButton")
        check("shift-click cannot enable learning before consent", ns.SpellTiming.GetLearningMode() == nil)
        ns.SpellTiming.SetLearningMode("checkpoint")
        local activeIcon = brokerEntry.icon
        check("both launchers show the active learning badge", activeIcon ~= plainIcon and activeIcon == compartmentEntry.icon)
        compartmentEntry.func(nil, { buttonName = "LeftButton" })
        local pausedIcon = brokerEntry.icon
        check("pausing from the minimap menu syncs Titan and keeps checkpoint preference",
            pausedIcon ~= plainIcon and pausedIcon ~= activeIcon and pausedIcon == compartmentEntry.icon
            and ns.SpellTiming.GetLearningMode() == "checkpoint" and not ns.SpellTiming.IsLearning())
        local lines = {}
        brokerEntry.OnTooltipShow({ AddLine = function(_, text) lines[#lines + 1] = text end })
        check("the paused tooltip explains how to resume", lines[2] == "Learning paused" and lines[3] == "Shift-click to resume learning")
        brokerEntry.OnClick(nil, "LeftButton")
        check("resuming from Titan updates the minimap without opening settings",
            ns.SpellTiming.IsLearning() and brokerEntry.icon == activeIcon and compartmentEntry.icon == activeIcon and settingsClicks == 0)
        shift = false
        brokerEntry.OnClick(nil, "LeftButton")
        compartmentEntry.func(nil, { buttonName = "LeftButton" })
        check("regular click still opens settings on both launchers", settingsClicks == 2)
        WoWraVoxProfilesDB, CreateFrame, LibStub = oldProfiles, oldCreate, oldStub
        AddonCompartmentFrame, IsShiftKeyDown, ns.ToggleOptions = oldCompartment, oldShift, oldToggle
        ns.SpellTiming.onLearningStateChanged = oldChanged
    end

    -- Generic stack thresholds are per aura instance, silent on baseline, and only accept fresh CDM counts.
    do
        local oldDB, oldQueue, oldNow = WoWraVoxDB, ns._Aura.queueTTS, now
        local messages = {}
        ns._Aura.queueTTS = function(_, message) messages[#messages + 1] = message; return true, "queued" end
        local rule = { id = "stack-threshold-test", name = "Stack threshold", enabled = true, spellIDs = { 90001 },
            stackThresholdEnabled = true, stackThreshold = 3, stacksReachedEnabled = true,
            stacksReachedMessage = "Three stacks", stacksReachedSoundEnabled = false,
            alertCategory = "none", voiceID = 8, volume = 100, speechSpeed = 100, screenProfiles = {} }
        WoWraVoxDB = { auras = { rule }, items = {}, skills = {}, settings = {} }
        ns._Aura.resetStackStates()
        now = 200
        ns._Aura.observeStacks(90001, 3, 500, "player-aura", true)
        ns._Aura.observeStacks(90001, nil, 500, "player-aura", false)
        check("generic stacks: baseline at threshold and unknown count are silent", #messages == 0)
        ns._Aura.observeStacks(90001, 2, 500, "player-aura", false)
        ns._Aura.observeStacks(90001, 3, 500, "player-aura", false)
        ns._Aura.observeStacks(90001, 3, 500, "cdm-display", false)
        check("generic stacks: same-instance 2-to-3 speaks once", #messages == 1 and messages[1] == "Three stacks")

        ns._Aura.resetStackStates()
        now = 300
        ns._Aura.observeStacks(90001, 2, 501, "cdm-display", true)
        ns._Aura.observeStacks(90001, 3, 501, "player-aura", false)
        check("generic stacks: a fresh CDM two ignores a newer raw three", #messages == 1)
        ns._Aura.observeStacks(90001, 3, 501, "cdm-display", false)
        ns._Aura.observeStacks(90001, 2, 501, "player-aura", false)
        ns._Aura.observeStacks(90001, 3, 501, "player-aura", false)
        check("generic stacks: CDM threshold speaks once and stale raw drop cannot rearm", #messages == 2)
        now = now + 2
        ns._Aura.observeStacks(90001, 2, 501, "player-aura", false)
        ns._Aura.observeStacks(90001, 3, 501, "player-aura", false)
        check("generic stacks: a readable drop rearms after CDM freshness expires", #messages == 3)

        ns._Aura.resetStackStates()
        ns._Aura.observeStacks(90001, 3, 502, "player-aura", true)
        ns._Aura.observeStacks(90001, 3, 503, "player-aura", true)
        ns._Aura.observeStacks(90001, 2, 503, "player-aura", false)
        ns._Aura.observeStacks(90001, 3, 503, "player-aura", false)
        check("generic stacks: replacement instance gets a silent baseline then rearms", #messages == 4)

        ns._Aura.resetStackStates()
        ns._Aura.observeStacks(90001, 3, 600, "cdm-display", true)
        ns._Aura.clearStackSpell(90001) -- a confirmed absence also clears a CDM latch
        ns._Aura.observeStacks(90001, 3, 600, "cdm-display", false)
        check("generic stacks: confirmed absence resets the old three-stack latch", #messages == 4)
        ns._Aura.observeStacks(90001, 2, 600, "cdm-display", false)
        ns._Aura.observeStacks(90001, 3, 600, "cdm-display", false)
        check("generic stacks: the next 2-to-3 after absence announces", #messages == 5)

        ns._Aura.resetStackStates()
        ns._Aura.observeStacks(90001, 2, 601, "cdm-display", true)
        ns._Aura.observeStacks(90001, 2, 602, "cdm-display", true)
        ns._Aura.clearStackSpell(90001)
        ns._Aura.observeStacks(90001, 3, 601, "cdm-display", false)
        check("generic stacks: spell removal clears every parallel instance", #messages == 5)
        ns._Aura.observeStacks(90001, 2, 601, "cdm-display", false)
        ns._Aura.observeStacks(90001, 3, 601, "cdm-display", false)
        check("generic stacks: cleared parallel instance can rearm normally", #messages == 6)
        ns._Aura.resetStackStates()
        WoWraVoxDB, ns._Aura.queueTTS, now = oldDB, oldQueue, oldNow
    end

    local function withIcon(cooldownID)
        local icon = newIcon(cooldownID)
        local ok, err = loadTooltip({ icon })
        if not ok then error("tooltip file did not load: " .. tostring(err)) end
        return icon
    end
    local function dpRule(ids)
        return { id = "dp", name = "Divine Purpose", enabled = true, applyEnabled = true, applyMessage = "Divine Purpose",
            expireEnabled = true, expireMessage = "Divine Purpose ended", spellIDs = ids or { DP, DP_ALT },
            alertCategory = "none", expireCategory = "none", voiceID = 8, volume = 100, speechSpeed = 100,
            applySoundEnabled = false, expireSoundEnabled = false, applySoundChannel = "Master",
            expireSoundChannel = "Master", screenProfiles = {} }
    end
    -- Default: in combat with the buff hidden (the aura API answers nil, the baseline marks both IDs unreadable).
    -- outOfCombat: auras are readable from the start.
    local function setup(rule, outOfCombat)
        clearOutput()
        combat, secrecyLevel, live, selfBuff = not outOfCombat, 2, {}, {}
        ns._Aura.secrecyCache = {}
        ns._Aura.clearActiveState()
        WoWraVoxProfilesDB = { auraDurations = {} }
        WoWraVoxDB = { auras = { rule } }
        ns._Aura.syncAllAuras(true)
        spoken, tts = {}, {}
    end
    local function list(values) return table.concat(values, "|") end
    -- Runs fn and returns the errors that pcall swallowed meanwhile (the hooks wrap everything in pcall).
    local function swallowedErrors(fn)
        local errors = {}
        pcall = function(...)
            local results = table.pack(realPcall(...))
            if not results[1] then errors[#errors + 1] = tostring(results[2]) end
            return table.unpack(results, 1, results.n)
        end
        local ok, err = realPcall(fn)
        pcall = realPcall
        if not ok then errors[#errors + 1] = tostring(err) end
        return errors
    end
    infos = { [101] = { spellID = DP_ALT }, [102] = { spellID = 5, overrideSpellID = DP }, [103] = { spellID = 999 },
        [104] = { spellID = 999, linkedSpellIDs = { DP_ALT } } }
    C_CooldownViewer = { GetCooldownViewerCooldownInfo = function(cooldownID) return infos[cooldownID] end }

    -- (a) a signal for 408459 activates the rule and announces exactly once, through the normal rule output.
    setup(dpRule())
    local icon = withIcon(101)
    local firstSignalErrors = swallowedErrors(function() icon:TriggerAuraAppliedAlert() end)
    check("CDM (a): a lit icon announces the rule once, spell ID from the icon",
        list(spoken) == "apply:408459@CDM_SIGNAL" and list(tts) == "Divine Purpose",
        list(spoken) .. " / " .. list(tts) .. " / " .. list(firstSignalErrors))
    setup(dpRule())
    icon = withIcon(102) -- overrideSpellID wins over spellID
    icon:TriggerAuraAppliedAlert()
    check("CDM (a): the override spell ID of the icon is the one announced", list(spoken) == "apply:223817@CDM_SIGNAL", list(spoken))
    setup(dpRule({ DP_ALT }))
    icon = withIcon(104) -- the matching configured aura is a later linked alias
    icon:TriggerAuraAppliedAlert()
    check("CDM (a): a later linked aura alias is matched", list(spoken) == "apply:408459@CDM_SIGNAL", list(spoken))
    setup(dpRule({ DP_ALT }))
    WoWraVoxDB.auras[1].castByAuraID = { [DP_ALT] = DP }
    icon = withIcon(102) -- the CDM exposes cast ID; the rule tracks its separately mapped aura ID
    icon:TriggerAuraAppliedAlert()
    check("CDM (a): verified cast mapping resolves the configured aura ID",
        list(spoken) == "apply:408459@CDM_SIGNAL", list(spoken))
    do
        -- Forever's shared seal entry lists every seal, while the frame identifies the one actually running.
        local rule = dpRule()
        rule.oneEffect = true
        setup(rule)
        infos[106] = { spellID = 1323522, linkedSpellIDs = { DP, DP_ALT } }
        local seal = newIcon(106)
        local currentAura = DP_ALT
        function seal:GetAuraSpellID() return currentAura end
        function seal:GetSpellID() return currentAura or 1323522 end
        loadTooltip({ seal })
        seal.isActive = true
        seal:OnActiveStateChanged()
        check("CDM shared seals: current frame aura wins over the first configured alias",
            list(spoken) == "apply:408459@CDM_SIGNAL", list(spoken))
        currentAura, seal.isActive = nil, false
        seal:OnActiveStateChanged()
        check("CDM shared seals: removal keeps the identity after Blizzard clears the frame",
            list(spoken) == "apply:408459@CDM_SIGNAL|expire:408459@CDM_SIGNAL", list(spoken))
    end
    do
        local rule = dpRule({ DP_ALT })
        rule.markers = { { key = "beforeExpire", anchor = "end", offset = 4, at = 90 } }
        rule.beforeExpireEnabled, rule.beforeExpireMessage = true, "Four seconds"
        rule.beforeExpireSoundEnabled, rule.beforeExpireSoundKitID = true, 1234
        rule.expireSoundEnabled, rule.expireSoundKitID = true, 1235
        local previousSound, soundCount = PlaySound, 0
        PlaySound = function() soundCount = soundCount + 1; return true, 1 end
        setup(rule)
        WoWraVoxDB.settings = { estimatedAuraWarnings = false }
        deferTimers, now = {}, 100.25
        ns._Aura.cdmSignal({ DP_ALT }, true, { instanceID = 17, duration = 30.25, remaining = 10.5 })
        local run = ns.markerTimers:Get("dp", DP_ALT)
        check("CDM fractional times retain the exact end with estimates disabled",
            run and run.expiration == 110.75 and run.duration == 30.25 and not run.estimated,
            run and (tostring(run.expiration) .. "/" .. tostring(run.duration) .. "/" .. tostring(run.estimated)))
        check("CDM exact end arms the four-second warning", #deferTimers == 1 and deferTimers[1].delay == 6.5)
        now = 106.75
        deferTimers[1].callback()
        check("CDM four-second warning reaches TTS in combat", tts[#tts] == "Four seconds", list(tts))
        check("CDM four-second warning reaches sound in combat", soundCount == 1)
        now = 110.75
        ns._Aura.cdmSignal({ DP_ALT }, false, { instanceID = 17 })
        -- The natural end is announced at once, before any timer runs (no grace delay).
        check("CDM fractional expiry reaches end TTS in combat", tts[#tts] == "Divine Purpose ended", list(tts))
        check("CDM fractional expiry reaches end sound in combat", soundCount == 2)
        PlaySound = previousSound
        deferTimers, now = nil, 0
    end
    do
        -- Mixin methods need not be own keys, and removing the aura clears its ID before the callback.
        local priorEssential = EssentialCooldownViewer
        local currentAura
        local methods = {
            GetAuraSpellID = function() return currentAura end,
            GetSpellID = function() return currentAura or 1323522 end,
            OnAuraInstanceInfoSet = function() end,
            OnAuraInstanceInfoCleared = function() end,
            RefreshData = function() end,
        }
        local frame = setmetatable({ cooldownID = 106, wasSetFromAura = false, cooldownDuration = 30 }, { __index = methods })
        EssentialCooldownViewer = newViewer({ frame })
        local rule = dpRule()
        rule.oneEffect = true
        setup(rule)
        deferTimers, now = {}, 500
        loadTooltip(nil, nil)
        currentAura, frame.auraInstanceID, frame.wasSetFromAura = DP_ALT, 77, true
        frame:OnAuraInstanceInfoSet()
        frame:RefreshData()
        check("CDM inherited aura hook observes the active seal", list(spoken) == "apply:408459@CDM_SIGNAL", list(spoken))
        now = 530
        -- Blizzard order (OnUnitAuraRemovedEvent): ClearAuraInstanceInfo fires the Cleared hook while wasSetFromAura is
        -- still true; only the RefreshData after it resets wasSetFromAura.
        currentAura, frame.auraInstanceID = nil, nil
        frame:OnAuraInstanceInfoCleared(DP_ALT, 77) -- Blizzard passes the spell and the old instance
        check("CDM Cleared hook starts no timer for another seal of the shared entry",
            ns.markerTimers:Get("dp", DP) == nil, list(spoken))
        frame.wasSetFromAura = false
        frame:RefreshData()
        check("CDM inherited removal hook ends the original seal once, no phantom seal",
            list(spoken) == "apply:408459@CDM_SIGNAL|expire:408459@CDM_SIGNAL", list(spoken))
        EssentialCooldownViewer, deferTimers, now = priorEssential, nil, 0
    end
    do
        -- Natural end seen by a buff icon and an Essential frame. Each viewer handles its own UNIT_AURA in Blizzard's
        -- order (CooldownViewer.lua): the icon's removed alert first (isActive still true, old aura instance), then it
        -- goes dark; the Essential frame: Cleared(spell, old instance) -> RefreshData. Which viewer runs first is not
        -- known (in-game only): both orders, every report twice, a stale applied alert in between; one-effect and plain
        -- rule. MOCKED frames.
        for variant = 1, 4 do
            local buffFirst, oneEffect = variant % 2 == 1, variant <= 2
            local priorEssential = EssentialCooldownViewer
            local currentAura
            local methods = {
                GetAuraSpellID = function() return currentAura end,
                GetSpellID = function() return currentAura or 1323522 end,
                OnAuraInstanceInfoSet = function() end,
                OnAuraInstanceInfoCleared = function() end,
                RefreshData = function() end,
            }
            local essential = setmetatable({ cooldownID = 106, wasSetFromAura = false, cooldownDuration = 30 },
                { __index = methods })
            EssentialCooldownViewer = newViewer({ essential })
            local rule = dpRule({ DP_ALT })
            rule.oneEffect = oneEffect
            setup(rule)
            deferTimers, now = {}, 500
            local buff = newIcon(101)
            loadTooltip({ buff }, nil)
            currentAura, essential.auraInstanceID, essential.wasSetFromAura = DP_ALT, 77, true
            essential:OnAuraInstanceInfoSet(DP_ALT, 77)
            essential:RefreshData()
            buff.auraInstanceID = 77
            buff:TriggerAuraAppliedAlert()
            now = 530
            local function buffViewer()
                for _ = 1, 2 do buff:TriggerAuraRemovedAlert() end
                buff:TriggerAuraAppliedAlert() -- a late applied alert of the same, ended instance
                buff.isActive, buff.auraInstanceID = false, nil
                for _ = 1, 2 do buff:OnActiveStateChanged() end
            end
            local function essentialViewer()
                currentAura, essential.auraInstanceID = nil, nil
                for _ = 1, 2 do essential:OnAuraInstanceInfoCleared(DP_ALT, 77) end
                essential.wasSetFromAura = false
                essential:RefreshData()
            end
            if buffFirst then buffViewer(); essentialViewer() else essentialViewer(); buffViewer() end
            local label = (buffFirst and "buff icon first" or "Essential frame first") .. (oneEffect and ", one effect" or "")
            check("natural end, " .. label .. ": one end at once, no new start",
                list(spoken) == "apply:408459@CDM_SIGNAL|expire:408459@CDM_SIGNAL", list(spoken))
            for _, timer in ipairs(deferTimers) do if not timer.cancelled then timer.callback() end end
            check("natural end, " .. label .. ": nothing more after every timer ran",
                list(spoken) == "apply:408459@CDM_SIGNAL|expire:408459@CDM_SIGNAL", list(spoken))
            EssentialCooldownViewer, deferTimers, now = priorEssential, nil, 0
        end
    end
    do
        -- Same seal recast with a new aura instance, seen by an Essential frame and a buff icon (review R1, finding 1):
        -- the viewer that goes dark after the other one already showed the new instance reports the OLD instance
        -- (the one it last showed), so the new seal is not taken as ended. Both viewer orders. MOCKED frames and order.
        for _, essentialFirst in ipairs({ true, false }) do
            local priorEssential = EssentialCooldownViewer
            local currentAura
            local methods = {
                GetAuraSpellID = function() return currentAura end,
                GetSpellID = function() return currentAura or 1323522 end,
                OnAuraInstanceInfoSet = function() end,
                OnAuraInstanceInfoCleared = function() end,
                RefreshData = function() end,
            }
            local essential = setmetatable({ cooldownID = 106, wasSetFromAura = false, cooldownDuration = 30 },
                { __index = methods })
            EssentialCooldownViewer = newViewer({ essential })
            local rule = dpRule({ DP_ALT })
            rule.oneEffect = true
            setup(rule)
            selfBuff[DP_ALT] = true
            deferTimers, now = {}, 500
            local buff = newIcon(101)
            loadTooltip({ buff }, nil)
            local function essentialSet(instance)
                currentAura, essential.auraInstanceID, essential.wasSetFromAura = DP_ALT, instance, true
                essential:OnAuraInstanceInfoSet(DP_ALT, instance)
                essential:RefreshData()
            end
            local function essentialCleared(instance, thenSet)
                currentAura, essential.auraInstanceID = nil, nil
                essential:OnAuraInstanceInfoCleared(DP_ALT, instance)
                if thenSet then essentialSet(thenSet) return end
                essential.wasSetFromAura = false
                essential:RefreshData()
            end
            local function buffSwap(newInstance)
                buff:TriggerAuraRemovedAlert()
                buff.isActive, buff.auraInstanceID = false, nil
                buff:OnActiveStateChanged()
                if newInstance then buff.auraInstanceID = newInstance; buff:TriggerAuraAppliedAlert() end
            end
            essentialSet(77)
            buff.auraInstanceID = 77
            buff:TriggerAuraAppliedAlert()
            now = 510
            ns._Aura.handleCast("player", "Recast", DP_ALT)
            if essentialFirst then essentialCleared(77, 78); buffSwap(78) else buffSwap(78); essentialCleared(77, 78) end
            for _, timer in ipairs(deferTimers) do
                if timer.delay == ns.AuraRun.REPLACE_WINDOW and not timer.cancelled then timer.callback() end
            end
            local label = essentialFirst and "Essential frame first" or "buff icon first"
            check("recast with a new instance, " .. label .. ": no end at the recast", not list(spoken):find("expire"),
                list(spoken))
            now = 540
            essentialCleared(78)
            buffSwap(nil)
            check("recast with a new instance, " .. label .. ": the new seal's natural end once, at once",
                select(2, list(spoken):gsub("expire:", "")) == 1, list(spoken))
            EssentialCooldownViewer, deferTimers, now = priorEssential, nil, 0
        end
    end
    do
        -- Seal rules ("All Seals": oneEffect). MOCKED CDM signals; Blizzard's real timing is not covered.
        local priorGUID, priorServerTime = UnitGUID, GetServerTime
        UnitGUID = function() return "Player-1" end
        GetServerTime = function() return 1000 + math.floor(now) end
        local srcA = {}
        local function runDeferred()
            for _, timer in ipairs(deferTimers) do if not timer.cancelled and not timer.ran then timer.ran = true; timer.callback() end end
        end
        local function countOf(values, wanted)
            local count = 0
            for _, value in ipairs(values) do if value == wanted then count = count + 1 end end
            return count
        end

        -- Applied out of combat (exact end readable), recast in combat, runs out: the end is still announced.
        local rule = dpRule({ DP_ALT })
        rule.oneEffect = true
        setup(rule, true)
        selfBuff[DP_ALT] = true
        now = 100
        live[DP_ALT] = { spellId = DP_ALT, expirationTime = 130, duration = 30, auraInstanceID = 5 }
        ns._Aura.processAura(DP_ALT, false, "UNIT_AURA")
        spoken, tts = {}, {}
        combat = true
        live[DP_ALT] = hiddenValue
        ns._Aura.cdmSignal({ DP_ALT }, true, { instanceID = 5, duration = 30, source = srcA })
        now = 110
        ns._Aura.handleCast("player", "Cast-1", DP_ALT)
        ns._Aura.cdmSignal({ DP_ALT }, true, { instanceID = 6, duration = 30, source = srcA })
        now = 140
        ns._Aura.cdmSignal({ DP_ALT }, false, { source = srcA })
        check("seal readable, recast in combat: the natural end is announced once",
            countOf(spoken, "expire:408459@CDM_SIGNAL") == 1, list(spoken))

        -- Applied in combat, used up after 10 of 30 s (Judgement): one end, and the 90 % node does not fire later.
        rule = dpRule({ DP_ALT })
        rule.oneEffect = true
        rule.markers = { { key = "apply", at = 0 }, { key = "m1", at = 90 }, { key = "expire", at = 100 } }
        rule.m1Enabled, rule.m1Message = true, "Ninety"
        setup(rule)
        WoWraVoxDB.settings = { estimatedAuraWarnings = true }
        deferTimers, now = {}, 200
        ns._Aura.cdmSignal({ DP_ALT }, true, { instanceID = 9, duration = 30, source = srcA })
        local armed = false
        for _, timer in ipairs(deferTimers) do if timer.delay == 27 then armed = true end end
        check("seal consumed early: the 90 % node was armed", armed)
        now = 210
        ns._Aura.cdmSignal({ DP_ALT }, false, { source = srcA })
        now = 230
        runDeferred()
        check("seal consumed early: the end is announced exactly once",
            countOf(spoken, "expire:408459@CDM_SIGNAL") == 1 and countOf(tts, "Divine Purpose ended") == 1,
            list(spoken) .. " / " .. list(tts))
        check("seal consumed early: the 90 % node stays silent", countOf(tts, "Ninety") == 0, list(tts))

        -- A readable one-effect seal used up early (Judgement, no trigger cast) also ends once, after the window.
        rule = dpRule({ DP_ALT })
        rule.oneEffect = true
        setup(rule, true)
        deferTimers, now = {}, 400
        live[DP_ALT] = { spellId = DP_ALT, expirationTime = 430, duration = 30, auraInstanceID = 31 }
        ns._Aura.processAura(DP_ALT, false, "UNIT_AURA")
        now, live[DP_ALT] = 410, nil
        ns._Aura.processAura(DP_ALT, false, "UNIT_AURA")
        check("readable one-effect seal used up early: nothing within the replacement window",
            countOf(spoken, "expire:408459@UNIT_AURA") == 0, list(spoken))
        now = 410 + ns.AuraRun.REPLACE_WINDOW
        runDeferred()
        check("readable one-effect seal used up early: one end", countOf(spoken, "expire:408459@UNIT_AURA") == 1, list(spoken))

        -- Switching seal A -> B (either signal order) is no end; B keeps running.
        for _, removeFirst in ipairs({ true, false }) do
            rule = dpRule({ DP, DP_ALT })
            rule.oneEffect = true
            setup(rule)
            deferTimers, now = {}, 300
            ns._Aura.cdmSignal({ DP }, true, { instanceID = 1, duration = 30, source = srcA })
            now = 310
            if removeFirst then ns._Aura.cdmSignal({ DP }, false, { source = srcA }) end
            ns._Aura.cdmSignal({ DP_ALT }, true, { instanceID = 2, duration = 30, source = srcA })
            if not removeFirst then ns._Aura.cdmSignal({ DP }, false, { source = srcA }) end
            for _, timer in ipairs(deferTimers) do
                if timer.delay == ns.AuraRun.REPLACE_WINDOW and not timer.cancelled then timer.callback() end
            end
            local expires = 0
            for _, entry in ipairs(spoken) do if entry:match("^expire") then expires = expires + 1 end end
            check("seal switch A -> B (" .. (removeFirst and "A ends first" or "B starts first") .. ") announces no end",
                expires == 0, list(spoken))
            check("seal switch A -> B keeps B running", ns.markerTimers:Get("dp", DP_ALT) ~= nil)
        end
        -- Last in the chain: only a cast and a learned duration (aura hidden, no Cooldown Manager frame) give an
        -- estimated end at cast + duration, and only while estimated warnings are on.
        for _, allowed in ipairs({ true, false }) do
            rule = dpRule({ DP_ALT })
            rule.oneEffect = true
            setup(rule)
            selfBuff[DP_ALT] = true
            WoWraVoxDB.settings = { estimatedAuraWarnings = allowed }
            WoWraVoxProfilesDB.auraDurations[DP_ALT] = 30
            deferTimers, now = {}, 600
            ns._Aura.handleCast("player", "Cast-E", DP_ALT)
            now = 630
            for _, timer in ipairs(deferTimers) do if timer.delay == 30 and not timer.cancelled then timer.callback() end end
            check("cast only + learned duration: the estimated end is " .. (allowed and "announced once" or "off"),
                countOf(spoken, "expire:408459@ESTIMATE") == (allowed and 1 or 0), list(spoken))
        end
        deferTimers = nil

        -- Run ledger: one end (and one of each node) per run, however many sources report it. MOCKED sources and
        -- order; Blizzard's real event timing and the audible output are only checkable in game.
        do
            ns.Log.Clear("end") -- the end trace is scoped to this block (it was a 60-entry ring before)
            local function countMatch(values, pattern)
                local count = 0
                for _, value in ipairs(values) do if value:match(pattern) then count = count + 1 end end
                return count
            end
            -- One natural end: the aura timer reads it, a node timer reports it, a stale CDM frame of the same aura
            -- instance lights once more and goes dark (deferred end), and a node timer reports it again 4.5 s later.
            rule = dpRule({ DP_ALT })
            rule.oneEffect = true
            setup(rule, true)
            deferTimers, now = {}, 100
            live[DP_ALT] = { spellId = DP_ALT, expirationTime = 130, duration = 30, auraInstanceID = 5 }
            ns._Aura.processAura(DP_ALT, false, "UNIT_AURA")
            now, live[DP_ALT] = 130.05, nil
            ns._Aura.processAura(DP_ALT, false, "AURA_TIMER")
            combat, live[DP_ALT] = true, hiddenValue
            now = 130.2
            ns.markerTimerApi.emit("dp", DP_ALT, "expire", {})
            now = 130.4
            ns._Aura.cdmSignal({ DP_ALT }, true, { instanceID = 5, duration = 30, source = srcA })
            now = 131
            ns._Aura.cdmSignal({ DP_ALT }, false, { source = srcA })
            now = 131.6
            runDeferred()
            now = 134.5
            ns.markerTimerApi.emit("dp", DP_ALT, "expire", {})
            check("run ledger: one end from AURA_TIMER, MARKER_TIMER and CDM_SIGNAL is announced once",
                countMatch(spoken, "^expire") == 1 and countOf(tts, "Divine Purpose ended") == 1,
                list(spoken) .. " / " .. list(tts))
            -- The end trace is ns.Log's "end" stream; its texts, oldest first, as plain strings.
            local function endTraceLines()
                local lines = {}
                for _, entry in ipairs(ns.Log.List("end")) do lines[#lines + 1] = entry.s end
                return lines
            end
            local trace = endTraceLines()
            check("end trace: the emitted end records time, source, run and lateness against the exact end",
                countMatch(trace, "^130050 emit expire 408459/408459 r%d+ AURA_TIMER d=%+50 s=%+0$") == 1, list(trace))
            check("end trace: each suppressed report names its source and reason",
                countMatch(trace, " suppressed:ended expire ") == 3 and countMatch(trace, "suppressed:ended expire .* CDM_SIGNAL d=%+1000 s=%+950$") == 1,
                list(trace))

            -- Two runs in a row: reseal, used up after 1 s, resealed and used up again within 3 s of the first end.
            rule = dpRule({ DP_ALT })
            rule.oneEffect = true
            setup(rule)
            selfBuff[DP_ALT] = true
            deferTimers, now = {}, 200
            ns._Aura.handleCast("player", "Cast-A", DP_ALT)
            ns._Aura.cdmSignal({ DP_ALT }, true, { instanceID = 11, duration = 30, source = srcA })
            now = 201
            ns._Aura.cdmSignal({ DP_ALT }, false, { source = srcA })
            runDeferred()
            now = 201.5
            ns._Aura.handleCast("player", "Cast-B", DP_ALT)
            ns._Aura.cdmSignal({ DP_ALT }, true, { instanceID = 12, duration = 30, source = srcA })
            now = 202.5
            ns._Aura.cdmSignal({ DP_ALT }, false, { source = srcA })
            runDeferred()
            ns.markerTimerApi.emit("dp", DP_ALT, "expire", {})
            check("run ledger: two runs in a row announce one end each, the second is not swallowed",
                countMatch(spoken, "^expire") == 2 and countOf(tts, "Divine Purpose ended") == 2,
                list(spoken) .. " / " .. list(tts))

            -- A node fires once per run (a corrected end time can schedule it again); a refresh opens a new run.
            rule = dpRule({ DP_ALT })
            rule.markers = { { key = "apply", at = 0 }, { key = "m1", at = 90 }, { key = "expire", at = 100 } }
            rule.m1Enabled, rule.m1Message = true, "Ninety"
            setup(rule)
            deferTimers, now = {}, 300
            ns._Aura.cdmSignal({ DP_ALT }, true, { instanceID = 21, duration = 30, source = srcA })
            now = 327
            ns.markerTimerApi.emit("dp", DP_ALT, "m1", {})
            now = 328.5
            ns.markerTimerApi.emit("dp", DP_ALT, "m1", {})
            check("run ledger: a node is announced once per run", countOf(tts, "Ninety") == 1, list(tts))
            now = 329
            ns._Aura.cdmSignal({ DP_ALT }, true, { instanceID = 22, duration = 30, source = srcA })
            now = 356
            ns.markerTimerApi.emit("dp", DP_ALT, "m1", {})
            check("run ledger: the node of the refreshed run is announced again", countOf(tts, "Ninety") == 2, list(tts))

            -- The trace is a list of at most 300 short entries, oldest first (the cap is 300).
            ns.Log.Clear("end")
            for _ = 1, 310 do ns.markerTimerApi.emit("dp", DP_ALT, "m1", {}) end
            trace = endTraceLines()
            local longest = 0
            for _, line in ipairs(trace) do longest = math.max(longest, #line) end
            local entries = ns.Log.List("end")
            check("end trace: list keeps the newest 300 entries, oldest first",
                #trace == 300 and entries[1].t <= entries[#entries].t and longest < 100,
                tostring(#trace) .. "/" .. tostring(longest))
            deferTimers = nil
        end

        -- Fractional saved aura timing survives a reload.
        setup(dpRule({ DP_ALT }), true)
        now = 300.25
        local remembered = ns._Aura.rememberAuraTiming(DP_ALT, 330.5, 30)
        local restoredEnd, restoredDuration = ns._Aura.restoreAuraTiming(DP_ALT)
        check("fractional saved aura timing is restored", remembered and restoredEnd == 330.5 and restoredDuration == 30,
            tostring(restoredEnd) .. "/" .. tostring(restoredDuration))

        -- Ranks of one family (20375/20915 are both Seal of Command): the exact ID wins, else the first configured one.
        local priorSame = ns.SpellRanks.SameFamily
        ns.SpellRanks.SameFamily = function(a, b) return a >= 20375 and a <= 20916 and b >= 20375 and b <= 20916 end
        rule = dpRule({ 20375, 20915 })
        rule.rankIDs = { [20375] = true, [20915] = true }
        rule.oneEffect = true
        setup(rule)
        selfBuff[20915] = true
        now = 400
        ns._Aura.handleCast("player", "Cast-2", 20915)
        check("rank family: a cast of the second rank tracks that rank, not the first family member",
            ns.markerTimers:Get("dp", 20915) ~= nil and ns.markerTimers:Get("dp", 20375) == nil)
        setup(rule)
        ns._Aura.cdmSignal({ 20916 }, true, { instanceID = 3, duration = 30, source = srcA })
        check("rank family: an ambiguous CDM rank resolves to the first configured trigger",
            list(spoken) == "apply:20375@CDM_SIGNAL", list(spoken))
        ns.SpellRanks.SameFamily = priorSame

        -- A throwing issecretvalue must not break the time check.
        local priorSecret = issecretvalue
        issecretvalue = function() error("secret check failed") end
        local timeOK, isTime = pcall(ns._Aura.isPublicTime, 5)
        issecretvalue = priorSecret
        check("isPublicTime survives a throwing issecretvalue", timeOK and isTime == false, tostring(isTime))

        -- A fractional cooldown (1.5 s) is learned.
        local cooldownRule = { id = "cd", spellID = 12345, markers = { { key = "used", at = 0 }, { key = "m1", at = 50 },
            { key = "ready", at = 100 } } }
        WoWraVoxProfilesDB = {}
        ns.cooldownCycle(cooldownRule, 12345, now, 1.5)
        check("a fractional cooldown duration is learned", ns.learnedCooldowns()[12345] == 1.5,
            tostring(ns.learnedCooldowns()[12345]))
        ns.cooldownStopRule(cooldownRule)

        UnitGUID, GetServerTime, now = priorGUID, priorServerTime, 0
    end
    Enum.CooldownViewerCategory = { HiddenPassive = 10, TrackedBuff = 11, TrackedBar = 12 }
    local cooldownSets = { [10] = { 105 }, [11] = {}, [12] = {} }
    infos[105] = { spellID = DP_ALT, hasAura = true, selfAura = true, isKnown = true }
    C_CooldownViewer = {
        GetCooldownViewerCooldownInfo = function(cooldownID) return infos[cooldownID] end,
        GetCooldownViewerCategorySet = function(category) return cooldownSets[category] or {} end,
    }
    loadTooltip(nil, nil)
    do
        local oldSettings, oldOptions = _G.CooldownViewerSettings, _G.WoWraVoxOptions
        local oldCombat = combat
        combat = false
        local mockSettings = { hooks = {}, hookCount = 0 }
        function mockSettings:ShowUIPanel() self.shown = true end
        function mockSettings:HookScript(script, callback)
            self.hookCount = self.hookCount + 1
            self.hooks[script] = callback
        end
        local mockOptions = { strata = "DIALOG" }
        function mockOptions:GetFrameStrata() return self.strata end
        function mockOptions:SetFrameStrata(strata) self.strata = strata end
        _G.CooldownViewerSettings, _G.WoWraVoxOptions = mockSettings, mockOptions
        local opened = ns.AuraCDM.OpenSettings()
        ns.AuraCDM.OpenSettings()
        check("CDM open lowers WoWraVox below the settings panel without duplicate hooks",
            opened and mockSettings.shown and mockOptions.strata == "MEDIUM" and mockSettings.hookCount == 1)
        mockSettings.hooks.OnHide()
        check("closing CDM restores WoWraVox strata", mockOptions.strata == "DIALOG")
        _G.CooldownViewerSettings, _G.WoWraVoxOptions = oldSettings, oldOptions
        combat = oldCombat
    end
    local effectStatuses = ns.AuraCDM.GetEffectStatuses(dpRule({ DP_ALT }))
    check("CDM status: learned aura in Hidden Passive is eligible for tracking",
        effectStatuses[DP_ALT] and effectStatuses[DP_ALT].key == "available", tostring(effectStatuses[DP_ALT] and effectStatuses[DP_ALT].key))
    cooldownSets[11] = { 106 }
    infos[106] = { spellID = DP_ALT, hasAura = true, selfAura = true, isKnown = true }
    effectStatuses = ns.AuraCDM.GetEffectStatuses(dpRule({ DP_ALT }))
    check("CDM status: aura in Tracked Buffs is recognized as tracked",
        effectStatuses[DP_ALT] and effectStatuses[DP_ALT].key == "tracked", tostring(effectStatuses[DP_ALT] and effectStatuses[DP_ALT].key))
    cooldownSets[11], cooldownSets[10] = {}, { 107 }
    infos[107] = { spellID = DP_ALT, hasAura = false, selfAura = false, isKnown = true }
    effectStatuses = ns.AuraCDM.GetEffectStatuses(dpRule({ DP_ALT }))
    check("CDM status: a non-aura cooldown is not offered for aura tracking",
        effectStatuses[DP_ALT] and effectStatuses[DP_ALT].key == "unavailable", tostring(effectStatuses[DP_ALT] and effectStatuses[DP_ALT].key))
    cooldownSets[10] = { 108 }
    infos[108] = { spellID = DP_ALT, hasAura = true, selfAura = true, isKnown = false }
    effectStatuses = ns.AuraCDM.GetEffectStatuses(dpRule({ DP_ALT }))
    check("CDM status: an unlearned aura does not prompt for tracking",
        effectStatuses[DP_ALT] and effectStatuses[DP_ALT].key == "unlearned", tostring(effectStatuses[DP_ALT] and effectStatuses[DP_ALT].key))
    cooldownSets[10], cooldownSets[11], cooldownSets[12] = {}, {}, {}
    effectStatuses = ns.AuraCDM.GetEffectStatuses(dpRule({ DP_ALT }))
    check("CDM status: a contextual aura absent from CDM is category cue only",
        effectStatuses[DP_ALT] and effectStatuses[DP_ALT].key == "unavailable", tostring(effectStatuses[DP_ALT] and effectStatuses[DP_ALT].key))
    C_CooldownViewer.GetCooldownViewerCategorySet = nil
    effectStatuses = ns.AuraCDM.GetEffectStatuses(dpRule({ DP_ALT }))
    check("CDM status: missing category data stays unknown",
        effectStatuses[DP_ALT] and effectStatuses[DP_ALT].key == "unknown", tostring(effectStatuses[DP_ALT] and effectStatuses[DP_ALT].key))
    selfBuff[DP_ALT] = true
    effectStatuses = ns.AuraCDM.GetEffectStatuses(dpRule({ DP_ALT }))
    check("CDM status: self-buff from another class is not an own-cast path",
        effectStatuses[DP_ALT] and effectStatuses[DP_ALT].key == "unknown", tostring(effectStatuses[DP_ALT] and effectStatuses[DP_ALT].key))
    local originalIsPlayerSpell = IsPlayerSpell
    IsPlayerSpell = function(spellID) return spellID == DP_ALT or originalIsPlayerSpell(spellID) end
    effectStatuses = ns.AuraCDM.GetEffectStatuses(dpRule({ DP_ALT }))
    check("CDM status: self-buff cast path is named separately from readable aura",
        effectStatuses[DP_ALT] and effectStatuses[DP_ALT].key == "ownCast", tostring(effectStatuses[DP_ALT] and effectStatuses[DP_ALT].key))
    Enum.CooldownViewerCategory = nil
    setup(dpRule())
    icon = withIcon(101)
    icon.isActive = true
    icon:OnActiveStateChanged() -- no alert, only the icon's own state
    check("CDM (a): OnActiveStateChanged alone announces the application", list(spoken) == "apply:408459@CDM_SIGNAL", list(spoken))

    -- (b) the same change twice, from any hook or icon, fires once; the end fires once; a new application again.
    setup(dpRule())
    icon = withIcon(101)
    icon:TriggerAuraAppliedAlert()
    icon:TriggerAuraAppliedAlert()
    icon.isActive = true
    icon:OnActiveStateChanged()
    check("CDM (b): the same change again announces nothing more", #spoken == 1 and #tts == 1, list(spoken))
    icon.isActive = false
    removeAura(icon)
    removeAura(icon)
    icon:OnActiveStateChanged()
    check("CDM (b): the end announces once", list(spoken) == "apply:408459@CDM_SIGNAL|expire:408459@CDM_SIGNAL"
        and tts[2] == "Divine Purpose ended", list(spoken))
    icon:TriggerAuraAppliedAlert()
    check("CDM (b): a new application after the end announces again", #spoken == 3, list(spoken))
    removeAura(icon)
    removeAura(icon)
    check("CDM (b): a repeated end announces nothing more", #spoken == 4, list(spoken))

    -- a refresh: the icon goes dark and lights up again within the grace delay -> neither end nor new start
    setup(dpRule())
    icon = withIcon(101)
    icon:TriggerAuraAppliedAlert()
    deferTimers = {}
    removeAura(icon)
    check("CDM (b): the end waits for the grace delay", list(spoken) == "apply:408459@CDM_SIGNAL", list(spoken))
    icon:TriggerAuraAppliedAlert()
    for _, timer in ipairs(deferTimers) do if not timer.cancelled then timer.callback() end end
    check("CDM (b): a refresh announces neither an end nor a new start", list(spoken) == "apply:408459@CDM_SIGNAL", list(spoken))
    removeAura(icon)
    for _, timer in ipairs(deferTimers) do if not timer.cancelled then timer.callback() end end
    check("CDM (b): an end that stays dark is announced after the delay", #spoken == 2 and spoken[2] == "expire:408459@CDM_SIGNAL", list(spoken))
    deferTimers = nil

    -- the same buff in both viewers: one announcement per transition
    setup(dpRule())
    local iconA, iconB = newIcon(101), newIcon(101)
    loadTooltip({ iconA }, { iconB })
    iconA:TriggerAuraAppliedAlert()
    iconB:TriggerAuraAppliedAlert()
    removeAura(iconA)
    removeAura(iconB)
    check("CDM (b): the buff in two viewers announces each transition once", #spoken == 2, list(spoken))

    -- (b2) times come from the Cooldown Manager first: its instance and duration drive the nodes, no estimate.
    do
        local rule = dpRule()
        rule.markers = { { key = "beforeExpire", at = 90, anchor = "end", offset = 10 } }
        setup(rule)
        deferTimers = {}
        now = 100
        ns._Aura.cdmSignal({ DP_ALT }, true, { instanceID = 7, duration = 30 })
        local run = ns.markerTimers:Get("dp", DP_ALT)
        check("CDM time: duration without a readable end starts an estimated timeline",
            run and run.duration == 30 and run.estimated == true and run.start == 100,
            run and (tostring(run.duration) .. "/" .. tostring(run.estimated) .. "/" .. tostring(run.start)))
        now = 110
        ns._Aura.cdmSignal({ DP_ALT }, true, { instanceID = 7, duration = 30 })
        check("CDM time: the same aura instance keeps its start", ns.markerTimers:Get("dp", DP_ALT).start == 100)
        ns._Aura.cdmSignal({ DP_ALT }, true, { instanceID = 8, duration = 30 })
        check("CDM time: a new aura instance of the same spell restarts the nodes",
            ns.markerTimers:Get("dp", DP_ALT).start == 110)
        -- replaced or cancelled long before the end: dark, but no end announcement
        now = 115
        spoken = {}
        ns._Aura.cdmSignal({ DP_ALT }, false, { instanceID = 8 })
        for _, timer in ipairs(deferTimers) do if not timer.cancelled then timer.callback() end end
        check("CDM time: dark long before the end is no expiry, no end announcement",
            list(spoken) == "", list(spoken))
        -- runs out: dark at the end of the duration
        setup(rule)
        deferTimers = {}
        now = 200
        ns._Aura.cdmSignal({ DP_ALT }, true, { instanceID = 9, duration = 30 })
        now = 230
        spoken = {}
        ns._Aura.cdmSignal({ DP_ALT }, false, { instanceID = 9 })
        for _, timer in ipairs(deferTimers) do if not timer.cancelled and not timer.fired then timer.callback() end end
        check("CDM time: dark at the end of the duration is the expiry", list(spoken) == "expire:408459@CDM_SIGNAL", list(spoken))
        -- no duration from the Cooldown Manager: the learned one is the fallback and stays marked as estimated
        setup(rule)
        deferTimers = {}
        now = 300
        ns._Aura.cdmSignal({ DP_ALT }, true, { instanceID = 10 })
        local fallback = ns.markerTimers:Get("dp", DP_ALT)
        check("CDM time: without a Cooldown Manager duration nothing is invented", fallback and fallback.duration == nil
            or (fallback and fallback.estimated == true), fallback and tostring(fallback.duration))
        -- the Cooldown Manager frames themselves: a buff bar has no duration, the Essential frame of the same aura does
        setup(rule)
        deferTimers = {}
        now = 400
        local bar = newIcon(101)
        local essential = { cooldownID = 101, cooldownDuration = 30, wasSetFromAura = false }
        function essential:RefreshData() end
        local plain = { cooldownID = 103, cooldownDuration = 1.5 }
        function plain:RefreshData() end
        EssentialCooldownViewer = newViewer({ essential, plain })
        loadTooltip(nil, { bar })
        bar.auraInstanceID, bar.isActive = 55, true -- lit after the hook (a bar lit before it sends a baseline instead)
        essential.auraInstanceID, essential.wasSetFromAura = 55, true
        essential:RefreshData()
        bar:TriggerAuraAppliedAlert()
        local barRun = ns.markerTimers:Get("dp", DP_ALT)
        check("CDM time: a buff bar takes the duration from the Essential frame of the same aura instance",
            barRun and barRun.duration == 30 and barRun.estimated == true, barRun and tostring(barRun.duration))
        setup(rule)
        deferTimers = {}
        essential.auraInstanceID = 56
        essential:RefreshData()
        local frameRun = ns.markerTimers:Get("dp", DP_ALT)
        check("CDM time: an Essential frame lit by an aura signals with its own duration",
            frameRun and frameRun.duration == 30 and frameRun.estimated == true, frameRun and tostring(frameRun.duration))
        setup(rule)
        deferTimers = {}
        ns.markerTimers:Reset()
        plain:RefreshData()
        check("CDM time: a plain cooldown frame never signals", ns.markerTimers:Get("dp", DP_ALT) == nil and #spoken == 0)
        EssentialCooldownViewer = nil
        deferTimers = nil
        now = 0
    end

    -- (c) nothing happens without a matching, enabled rule
    setup(dpRule({ 123 }))
    icon = withIcon(101)
    icon:TriggerAuraAppliedAlert()
    removeAura(icon)
    check("CDM (c): no rule with that ID, nothing happens", #spoken == 0 and #tts == 0, list(spoken))
    local disabled = dpRule()
    disabled.enabled = false
    setup(disabled)
    icon = withIcon(101)
    icon:TriggerAuraAppliedAlert()
    check("CDM (c): a disabled rule, nothing happens", #spoken == 0 and #tts == 0, list(spoken))
    setup(dpRule())
    icon = withIcon(103) -- an icon of an unrelated spell
    icon:TriggerAuraAppliedAlert()
    check("CDM (c): an unrelated icon, nothing happens", #spoken == 0 and #tts == 0, list(spoken))
    icon.cooldownID = 101 -- a recycled icon now showing Divine Purpose is read afresh
    icon:TriggerAuraAppliedAlert()
    check("CDM (c): a recycled icon resolves its new spell", list(spoken) == "apply:408459@CDM_SIGNAL", list(spoken))

    -- (d) hidden values are ignored, never second-guessed
    setup(dpRule())
    icon = withIcon(101)
    icon.isActive, icon.wasSetFromAura, icon.auraInstanceID = hiddenValue, hiddenValue, hiddenValue
    local errors = swallowedErrors(function() icon:OnActiveStateChanged() end)
    check("CDM (d): a hidden isActive is ignored", #spoken == 0 and #errors == 0, list(spoken) .. " / " .. list(errors))
    icon.wasSetFromAura = true
    icon:OnActiveStateChanged()
    check("CDM (d): a hidden isActive is not replaced by wasSetFromAura", #spoken == 0, list(spoken))
    icon:TriggerAuraAppliedAlert()
    icon.wasSetFromAura = false
    icon:OnActiveStateChanged()
    check("CDM (d): a hidden state read does not end a lit icon", list(spoken) == "apply:408459@CDM_SIGNAL", list(spoken))
    removeAura(icon)
    check("CDM (d): the real end still announces", #spoken == 2, list(spoken))
    setup(dpRule())
    icon = withIcon(101)
    icon.isActive, icon.wasSetFromAura = nil, true
    icon:OnActiveStateChanged()
    check("CDM (d): without isActive, wasSetFromAura is the fallback", list(spoken) == "apply:408459@CDM_SIGNAL", list(spoken))
    setup(dpRule())
    icon = withIcon(101)
    icon.isActive, icon.wasSetFromAura, icon.auraInstanceID = nil, nil, 42
    icon:OnActiveStateChanged()
    check("CDM (d): without both, an attached aura instance is the fallback", #spoken == 1, list(spoken))
    setup(dpRule())
    icon = withIcon(101)
    errors = swallowedErrors(function()
        icon.cooldownID = hiddenValue
        icon:TriggerAuraAppliedAlert()
        icon.cooldownID = 101
        infos[101] = { spellID = hiddenValue }
        icon:TriggerAuraAppliedAlert()
        infos[101] = { spellID = DP_ALT }
        icon.isActive, icon.wasSetFromAura, icon.auraInstanceID = nil, nil, nil
        icon:OnActiveStateChanged() -- nothing readable at all
    end)
    check("CDM (d): a hidden cooldown ID or spell ID is ignored", #spoken == 0 and #errors == 0, list(spoken) .. " / " .. list(errors))

    -- (e) missing or failing Cooldown Viewer API: no errors, no announcement
    local function silentUnder(label)
        setup(dpRule())
        icon = withIcon(101)
        local problems = swallowedErrors(function()
            icon:TriggerAuraAppliedAlert()
            icon.isActive = true
            icon:OnActiveStateChanged()
            removeAura(icon)
        end)
        check("CDM (e): " .. label, #spoken == 0 and #problems == 0, list(spoken) .. " / " .. list(problems))
    end
    C_CooldownViewer = nil
    silentUnder("no C_CooldownViewer at all")
    C_CooldownViewer = {}
    silentUnder("C_CooldownViewer without the cooldown info call")
    C_CooldownViewer = { GetCooldownViewerCooldownInfo = function() return nil end }
    silentUnder("an unknown cooldown ID")
    C_CooldownViewer = { GetCooldownViewerCooldownInfo = function() return "not a table" end }
    silentUnder("a cooldown info that is no table")
    C_CooldownViewer = { GetCooldownViewerCooldownInfo = function() error("API error") end }
    setup(dpRule())
    icon = withIcon(101)
    check("CDM (e): a throwing API call is contained",
        realPcall(function()
            icon:TriggerAuraAppliedAlert()
            icon.isActive = true
            icon:OnActiveStateChanged()
            removeAura(icon)
        end) and #spoken == 0, list(spoken))
    C_CooldownViewer = { GetCooldownViewerCooldownInfo = function(cooldownID) return infos[cooldownID] end }
    check("CDM (e): no viewer at all loads without errors", loadTooltip(nil, nil))
    BuffIconCooldownViewer = {}
    check("CDM (e): a viewer without a frame pool loads without errors", realPcall(loadTooltipFile))
    BuffIconCooldownViewer = { itemFramePool = {} }
    check("CDM (e): a pool without EnumerateActive loads without errors", realPcall(loadTooltipFile))
    local plain = { cooldownID = 101 } -- a frame with no methods at all
    local plainOK = loadTooltip({ plain })
    check("CDM (e): a frame without the alert methods loads and is left alone", plainOK and hookCalls[plain] == nil)
    local noHook = hooksecurefunc
    hooksecurefunc = nil
    check("CDM (e): no hooksecurefunc loads without errors", loadTooltip({ newIcon(101) }))
    hooksecurefunc = noHook
    local realSignal = ns._Aura.cdmSignal
    ns._Aura.cdmSignal = nil
    setup(dpRule())
    icon = withIcon(101)
    check("CDM (e): a missing ns._Aura.cdmSignal is contained", realPcall(icon.TriggerAuraAppliedAlert, icon) and #spoken == 0)
    ns._Aura.cdmSignal = realSignal

    -- hooks are installed once per frame method and once per pool, however often the viewers are scanned
    setup(dpRule())
    icon = newIcon(101)
    loadTooltip({ icon })
    local pool = BuffIconCooldownViewer.itemFramePool
    check("CDM hooks: each frame method and the pool's Acquire are hooked once",
        hookCalls[icon].TriggerAuraAppliedAlert == 1 and hookCalls[icon].TriggerAuraRemovedAlert == 1
        and hookCalls[icon].OnActiveStateChanged == 1 and hookCalls[pool].Acquire == 1)
    loaders[1].OnEvent() -- PLAYER_ENTERING_WORLD: scan again after two seconds
    runTimers()
    check("CDM hooks: a repeated scan hooks nothing twice",
        hookCalls[icon].TriggerAuraAppliedAlert == 1 and hookCalls[icon].TriggerAuraRemovedAlert == 1
        and hookCalls[icon].OnActiveStateChanged == 1 and hookCalls[pool].Acquire == 1)
    local late = newIcon(101)
    table.insert(pool.icons, late)
    pool:Acquire() -- Blizzard hands out a new frame
    check("CDM hooks: a frame acquired later is hooked once through the pool",
        hookCalls[late].TriggerAuraAppliedAlert == 1 and hookCalls[icon].TriggerAuraAppliedAlert == 1)
    late:TriggerAuraAppliedAlert()
    check("CDM hooks: the late frame signals", list(spoken) == "apply:408459@CDM_SIGNAL", list(spoken))

    -- Blizzard_CooldownViewer loads after this file: hook again on ADDON_LOADED, else retry (10 x 1.5 s) and ask for the
    -- addon once, out of combat. MOCKED: C_AddOns, the viewers (newViewer) and the event frame. NOT covered: the real load.
    do
        local priorEssential, priorUtility, priorAddOns = EssentialCooldownViewer, UtilityCooldownViewer, C_AddOns
        local function showViewers(lit)
            BuffIconCooldownViewer, BuffBarCooldownViewer = newViewer({ lit }), newViewer({})
            EssentialCooldownViewer, UtilityCooldownViewer = newViewer({}), newViewer({})
        end
        local function batches()
            local count = 0
            while #timerCallbacks > 0 and count < 40 do runTimers(); count = count + 1 end
            return count
        end
        local loadCalls, loaded, loadFn = 0, false, nil
        C_AddOns = { IsAddOnLoaded = function() return loaded end,
            LoadAddOn = function(name) loadCalls = loadCalls + 1; if loadFn then loadFn(name) end end }

        -- (1) ADDON_LOADED of Blizzard_CooldownViewer hooks the viewers; other addons change nothing; no double hooks
        setup(dpRule())
        timerCallbacks = {}
        local lateIcon = newIcon(101)
        loadTooltip(nil, nil)
        showViewers(lateIcon)
        loaders[1].OnEvent(loaders[1], "ADDON_LOADED", "SomeOtherAddon")
        check("CDM late load: another addon's ADDON_LOADED hooks nothing", hookCalls[lateIcon] == nil)
        loaders[1].OnEvent(loaders[1], "ADDON_LOADED", "Blizzard_CooldownViewer")
        check("CDM late load: ADDON_LOADED hooks a viewer that came after the file",
            hookCalls[lateIcon] and hookCalls[lateIcon].TriggerAuraAppliedAlert == 1)
        lateIcon:TriggerAuraAppliedAlert()
        check("CDM late load: the late viewer's icon signals", list(spoken) == "apply:408459@CDM_SIGNAL", list(spoken))
        loaders[1].OnEvent(loaders[1], "ADDON_LOADED", "Blizzard_CooldownViewer")
        batches()
        check("CDM late load: a second ADDON_LOADED hooks nothing twice", hookCalls[lateIcon].TriggerAuraAppliedAlert == 1
            and hookCalls[BuffIconCooldownViewer.itemFramePool].Acquire == 1)
        check("CDM late load: nothing is asked for when every viewer is there", loadCalls == 0)

        -- (2) viewers never appear: 10 retries, then stop; LoadAddOn at most once and never in combat
        setup(dpRule())
        timerCallbacks, loadCalls, loaded, combat = {}, 0, false, false
        EssentialCooldownViewer, UtilityCooldownViewer = nil, nil
        loadTooltip(nil, nil)
        combat = true
        loaders[1].OnEvent(loaders[1], "PLAYER_ENTERING_WORLD")
        local sawPending
        for _ = 1, 6 do runTimers(); sawPending = #timerCallbacks > 0 end
        check("CDM late load: no addon load request in combat", loadCalls == 0 and sawPending)
        combat = false
        local rest = batches()
        check("CDM late load: the addon is requested once out of combat", loadCalls == 1, tostring(loadCalls))
        check("CDM late load: the retry chain gives up after 10 retries", #timerCallbacks == 0 and rest + 6 == 11,
            tostring(rest + 6))
        loaders[1].OnEvent(loaders[1], "PLAYER_ENTERING_WORLD") -- a later zone change: a new retry budget, no new load request
        batches()
        check("CDM late load: the addon is never requested twice", loadCalls == 1, tostring(loadCalls))
        -- an addon that is already loaded is not requested
        setup(dpRule())
        timerCallbacks, loadCalls, loaded, combat = {}, 0, true, false
        loadTooltip(nil, nil)
        loaders[1].OnEvent(loaders[1], "PLAYER_ENTERING_WORLD")
        batches()
        check("CDM late load: an already loaded addon is not requested", loadCalls == 0, tostring(loadCalls))
        -- a failing LoadAddOn is contained
        timerCallbacks, loadCalls, loaded, combat = {}, 0, false, false
        loadFn = function() error("load failed") end
        loadTooltip(nil, nil)
        check("CDM late load: a throwing LoadAddOn is contained",
            realPcall(function() loaders[1].OnEvent(loaders[1], "PLAYER_ENTERING_WORLD"); batches() end) and loadCalls == 1)

        -- (3) the request itself brings the viewers (ADDON_LOADED fires inside LoadAddOn): hooked once, one chain only
        setup(dpRule())
        timerCallbacks, loadCalls, loaded, combat = {}, 0, false, false
        EssentialCooldownViewer, UtilityCooldownViewer = nil, nil
        local requested = newIcon(101)
        loadTooltip(nil, nil)
        loadFn = function()
            loaded = true
            showViewers(requested)
            loaders[1].OnEvent(loaders[1], "ADDON_LOADED", "Blizzard_CooldownViewer")
        end
        loaders[1].OnEvent(loaders[1], "PLAYER_ENTERING_WORLD")
        local count = batches()
        check("CDM late load: the requested viewer is hooked once and the retries stop",
            loadCalls == 1 and hookCalls[requested] and hookCalls[requested].TriggerAuraAppliedAlert == 1 and count <= 3,
            tostring(loadCalls) .. "/" .. tostring(count))

        loadFn, C_AddOns = nil, priorAddOns
        EssentialCooldownViewer, UtilityCooldownViewer = priorEssential, priorUtility
        timerCallbacks = {}
    end


    -- A reload can attach to an already-running buff in either tracked-buff viewer.
    for _, viewer in ipairs({ "icons", "bars" }) do
        setup(dpRule())
        deferTimers = {}
        local running = newIcon(101)
        running.isActive, running.auraInstanceID = true, 77
        if viewer == "icons" then loadTooltip({ running }) else loadTooltip(nil, { running }) end
        check("CDM " .. viewer .. ": a buff lit at hook time has a silent baseline", list(spoken) == "")
        removeAura(running)
        check("CDM " .. viewer .. ": the end waits for the replacement window", list(spoken) == "")
        for _, timer in ipairs(deferTimers) do if not timer.cancelled then timer.callback() end end
        check("CDM " .. viewer .. ": removing the buff that was active on reload announces once",
            list(spoken) == "expire:408459@CDM_SIGNAL", list(spoken))
    end
    setup(dpRule())
    deferTimers = {}
    local idle = newIcon(101)
    loadTooltip({ idle })
    removeAura(idle)
    for _, timer in ipairs(deferTimers) do if not timer.cancelled then timer.callback() end end
    check("CDM baseline: an idle buff's removal announces nothing", list(spoken) == "")
    deferTimers = nil

    -- readable aura: the normal path owns it, the icon adds nothing
    setup(dpRule(), true)
    icon = withIcon(101)
    live[DP_ALT] = { spellId = DP_ALT, auraInstanceID = 5, expirationTime = 0 }
    icon:TriggerAuraAppliedAlert()
    check("CDM dedupe: a readable aura ignores the icon signal", #spoken == 0, list(spoken))
    ns._Aura.processAura(DP_ALT, false, "UNIT_AURA")
    icon:TriggerAuraAppliedAlert()
    icon.isActive = true
    icon:OnActiveStateChanged()
    check("CDM dedupe: the normal path announces once, the icon adds nothing",
        list(spoken) == "apply:408459@UNIT_AURA", list(spoken))
    removeAura(icon)
    check("CDM dedupe: a readable aura's end is left to the normal path", #spoken == 1, list(spoken))
    -- readability is decided by the same rules as processAura: never-secret stays with it, hidden fields do not
    setup(dpRule())
    icon = withIcon(101)
    secrecyLevel = 0
    ns._Aura.secrecyCache = {}
    icon:TriggerAuraAppliedAlert()
    check("CDM dedupe: a never-secret aura stays with the normal path even in combat", #spoken == 0, list(spoken))
    secrecyLevel = 2
    ns._Aura.secrecyCache = {}
    live[DP_ALT] = { spellId = DP_ALT, auraInstanceID = hiddenValue, expirationTime = hiddenValue }
    icon:TriggerAuraAppliedAlert()
    check("CDM dedupe: an aura whose fields are hidden is spoken for by the icon", list(spoken) == "apply:408459@CDM_SIGNAL", list(spoken))
    live[DP_ALT] = nil

    -- the own-cast path (self buffs) and the icon announce the same application once, in either order
    setup(dpRule())
    icon = withIcon(101)
    selfBuff[DP_ALT] = true
    ns._Aura.handleCast("player", "guid-1", DP_ALT)
    icon:TriggerAuraAppliedAlert()
    check("CDM dedupe: own cast first, the icon adds no second application",
        list(spoken) == "apply:408459@UNIT_SPELLCAST_SUCCEEDED", list(spoken))
    removeAura(icon)
    check("CDM dedupe: the icon still announces the end", #spoken == 2 and spoken[2] == "expire:408459@CDM_SIGNAL", list(spoken))
    setup(dpRule())
    icon = withIcon(101)
    selfBuff[DP_ALT] = true
    icon:TriggerAuraAppliedAlert()
    ns._Aura.handleCast("player", "guid-2", DP_ALT)
    check("CDM dedupe: icon first, the own cast adds no second application",
        list(spoken) == "apply:408459@CDM_SIGNAL", list(spoken))

    -- an aura applied readable (out of combat), ended in combat: only its natural expiry is announced, like processAura
    setup(dpRule(), true)
    icon = withIcon(101)
    now = 10
    live[DP_ALT] = { spellId = DP_ALT, auraInstanceID = 5, expirationTime = 20 }
    ns._Aura.processAura(DP_ALT, false, "UNIT_AURA")
    combat, live[DP_ALT], now = true, nil, 12
    removeAura(icon)
    check("CDM expiry: an early end of a readable aura stays silent", list(spoken) == "apply:408459@UNIT_AURA", list(spoken))
    icon:TriggerAuraAppliedAlert()
    check("CDM expiry: the state was cleared, a new application announces", #spoken == 2, list(spoken))
    setup(dpRule(), true)
    icon = withIcon(101)
    now = 10
    live[DP_ALT] = { spellId = DP_ALT, auraInstanceID = 5, expirationTime = 20 }
    ns._Aura.processAura(DP_ALT, false, "UNIT_AURA")
    combat, live[DP_ALT], now = true, nil, 20
    removeAura(icon)
    removeAura(icon)
    check("CDM expiry: the natural end of a readable aura announces once",
        list(spoken) == "apply:408459@UNIT_AURA|expire:408459@CDM_SIGNAL", list(spoken))

    -- A CDM signal can start tracking while hidden, then become readable. Once readable, its real expiry must own removal.
    setup(dpRule())
    icon = withIcon(101)
    icon:TriggerAuraAppliedAlert()
    now = 10
    live[DP_ALT] = { spellId = DP_ALT, auraInstanceID = 5, expirationTime = 100 }
    ns._Aura.processAura(DP_ALT, false, "UNIT_AURA")
    live[DP_ALT], now = nil, 12
    removeAura(icon)
    check("CDM expiry: early removal after a readable refresh is not mistaken for natural expiry",
        list(spoken) == "apply:408459@CDM_SIGNAL", list(spoken))

    IsPlayerSpell = originalIsPlayerSpell
    issecretvalue, hooksecurefunc, CreateFrame, GameTooltip = saved.issecretvalue, saved.hooksecurefunc, saved.CreateFrame, saved.GameTooltip
    C_CooldownViewer, BuffIconCooldownViewer, BuffBarCooldownViewer = saved.cooldownViewer, saved.icons, saved.bars
    ns.DebugReport.NoteNotify, ns._Aura.queueTTS, C_Timer, WoWraVoxDB = saved.notify, saved.queue, saved.timer, saved.db
    C_Secrets, C_Spell, C_UnitAuras, InCombatLockdown = saved.secrets, saved.spell, saved.auras, saved.combat
    WoWraVoxProfilesDB = saved.profilesDB
    ns._Aura.secrecyCache = {}
    ns._Aura.clearActiveState()
end

-- Timeline markers: migration on normalize, and an intermediate marker announces through sayAura's generic path
do
    local rule = { spellIDs = { 1 }, beforeExpireEnabled = true, beforeExpirePercent = 20 }
    ns.normalizeNotificationSettings(rule, "auras")
    local keys = {}
    for _, m in ipairs(rule.markers) do keys[#keys + 1] = m.key end
    check("normalize builds markers apply/beforeExpire/expire", table.concat(keys, ",") == "apply,beforeExpire,expire"
        and rule.markers[2].at == 80 and rule.beforeExpirePercent == 20 and rule.beforeExpireEnabled == true)
    local key = ns.Markers.Add(rule, 50)
    rule[key .. "Enabled"] = true
    rule[key .. "Message"] = "half"
    ns.normalizeNotificationSettings(rule, "auras")
    check("intermediate marker fields normalized", rule[key .. "SoundEnabled"] == false and rule[key .. "Category"] == "none"
        and rule[key .. "SoundChannel"] == "Master")
    local fields = ns.RuleOutput.FieldsFor(key)
    check("RuleOutput knows marker keys", fields and fields.message == key .. "Message" and not ns.RuleOutput.FieldsFor("bogus"))
    local decision = ns.RuleOutput.Decide(rule, key, { values = rule, preview = true })
    check("marker output decision speaks the marker text", decision.valid ~= false and decision.tts and decision.tts.text == "half")
    ns.Markers.Remove(rule, "beforeExpire")
    ns.normalizeNotificationSettings(rule, "auras")
    check("removing the before-expiry marker switches the legacy warning off", rule.beforeExpireEnabled == false)
end

-- Intermediate markers fire from MarkerTimers through sayAura; the readable duration is learned for later estimates
do
    local timers, deferred = {}, {}
    C_Timer = {
        After = function(_, callback) deferred[#deferred + 1] = callback end,
        NewTimer = function(delay, callback)
            local t = { delay = delay, cb = callback }
            function t:Cancel() self.cancelled = true end
            timers[#timers + 1] = t
            return t
        end,
    }
    WoWraVoxProfilesDB = WoWraVoxProfilesDB or {}
    local rule = ns.newAuraRule()
    rule.id = "rule-marker"
    rule.enabled = true
    rule.spellIDs = { 4242 }
    ns.normalizeNotificationSettings(rule, "auras")
    local key = ns.Markers.Add(rule, 50)
    rule[key .. "Enabled"] = true
    rule[key .. "Message"] = "Halfway"
    WoWraVoxDB = WoWraVoxDB or {}
    local savedAuras = WoWraVoxDB.auras
    local savedSettings = WoWraVoxDB.settings
    WoWraVoxDB.settings = { estimatedAuraWarnings = true }
    WoWraVoxDB.auras = { rule }
    now = 100
    ns.updateMarkerTimers(rule, 4242, "active", 120, 20, false)
    check("50 % marker armed 10 s after the start", #timers == 1 and math.abs(timers[1].delay - 10) < 1e-6)
    check("readable duration learned", WoWraVoxProfilesDB.auraDurations[4242] == 20)
    -- A node is announced only inside a run the end state machine knows (ns.auraRun); the aura path opens it.
    ns._Aura.runEvent(4242, "AURA", { kind = "start", instanceID = 4242, expiration = 120, event = "UNIT_AURA" })
    for i = #ttsMessages, 1, -1 do ttsMessages[i] = nil end
    C_VoiceChat = { SpeakText = function(_, message) table.insert(ttsMessages, message) end }
    now = 110
    timers[1].cb()
    for _, callback in ipairs(deferred) do callback() end
    ns._Aura.flushTTS()
    check("marker speaks its own text", ttsMessages[#ttsMessages] == "Halfway", tostring(ttsMessages[#ttsMessages]))
    -- Secret duration: the learned one is used and the marker still arms
    timers = {}
    ns.updateMarkerTimers(rule, 4242, "inactive", nil, nil, false)
    now = 200
    ns.updateMarkerTimers(rule, 4242, "active", nil, nil, false)
    check("learned duration arms the marker when the duration is unreadable", #timers == 1 and math.abs(timers[1].delay - 10) < 1e-6)
    ns.updateMarkerTimers(rule, 4242, "inactive", nil, nil, false)
    check("aura gone cancels the marker", timers[1].cancelled == true)
    WoWraVoxDB.auras = savedAuras
    WoWraVoxDB.settings = savedSettings
end

-- Spell ranks: a rule that tracks all ranks matches another rank of its spell; without the flag only the ID itself
do
    local savedDB = WoWraVoxProfilesDB
    WoWraVoxProfilesDB = { spellRanks = { ["Lay on Hands|135928"] = { 633, 2800, 10310 } } }
    ns.SpellRanks.Reset()
    ns.SpellRanks.api.name = function(id) return (id == 633 or id == 2800 or id == 10310) and "Lay on Hands" or nil end
    ns.SpellRanks.api.icon = function() return 135928 end
    check("ranks on: rank 2 matches a trigger with rank 1", ns.RuleSpellMatches({ rankIDs = { [633] = true } }, 633, 2800))
    check("ranks off: only the exact ID matches", not ns.RuleSpellMatches({ rankIDs = { [633] = false } }, 633, 2800)
        and ns.RuleSpellMatches({ rankIDs = { [633] = false } }, 633, 633))
    local rule = { spellIDs = { 633, 498 }, rankIDs = { [498] = false } }
    ns.normalizeNotificationSettings(rule, "auras")
    check("new triggers follow the flavor, an explicit off stays off",
        rule.rankIDs[633] == (ns.isForever == true) and rule.rankIDs[498] == false and rule.allRanks == nil)
    local old = { spellIDs = { 633 }, allRanks = true }
    ns.normalizeNotificationSettings(old, "auras")
    check("a former rule-wide all ranks seeds every trigger", old.rankIDs[633] == true)
    WoWraVoxProfilesDB = savedDB
end


-- "Goes on Cooldown" / "Comes off Cooldown" merge into one Cooldown trigger with Start (used) and Ready
do
    local onRule = { triggerType = "onCooldown", readyEnabled = true, message = "Shield up", readySoundEnabled = true,
        readySoundKitID = 12345, screenProfiles = { ready = { enabled = true, text = "UP" } } }
    ns.migrateCooldownTrigger(onRule)
    check("on-cooldown rule becomes Cooldown with its output on Start",
        onRule.triggerType == "cooldown" and onRule.usedEnabled == true and onRule.usedMessage == "Shield up"
        and onRule.usedSoundEnabled == true and onRule.usedSoundKitID == 12345 and onRule.screenProfiles.used.text == "UP"
        and onRule.readyEnabled == false and onRule.message == "" and onRule.screenProfiles.ready == nil)
    ns.migrateCooldownTrigger(onRule)
    check("migration is idempotent", onRule.usedMessage == "Shield up" and onRule.triggerType == "cooldown")
    local offRule = { triggerType = "offCooldown", readyEnabled = true, message = "Ready" }
    ns.migrateCooldownTrigger(offRule)
    check("off-cooldown rule keeps Ready, Start stays off",
        offRule.triggerType == "cooldown" and offRule.message == "Ready" and offRule.usedEnabled == nil)
    local charge = { triggerType = "chargeGained" }
    ns.migrateCooldownTrigger(charge)
    check("charge triggers stay", charge.triggerType == "chargeGained")
end

-- Seal family rule check in the learning flow (ns.SkillTracking.isSealFamilyRule): it used to call the do-block local
-- auraTrackerConfig as a global (nil call).
do
    local savedDB = WoWraVoxDB
    WoWraVoxDB = { auras = {}, auraTracker = { families = { seals = { ruleID = "seals" } } } }
    local ok, result = pcall(ns.SkillTracking.isSealFamilyRule, { id = "seals" })
    local okOther, other = pcall(ns.SkillTracking.isSealFamilyRule, { id = "other" })
    check("seal family rule check runs and matches the family's rule", ok and result == true and okOther and other == false,
        tostring(result) .. " / " .. tostring(other))
    WoWraVoxDB = savedDB
end

-- End to end through the real WoWraVox.lua (review R1, E0-E6): the "All Seals" rule with its 90 % node, readable out
-- of combat, secret in combat, NO Cooldown Manager frame. MOCKED WoW API and fake clock; audible output and Blizzard's
-- real event timing are in-game only.
do
    local T = 0
    GetTime = function() return T end
    local queue = {}
    C_Timer = {
        After = function(d, cb) table.insert(queue, { at = T + d, cb = cb }) end,
        NewTimer = function(d, cb)
            local t = { at = T + d, cb = cb }
            function t:Cancel() self.cancelled = true end
            table.insert(queue, t)
            return t
        end,
    }
    local function advance(to)
        while true do
            local best
            for i, item in ipairs(queue) do
                if not item.cancelled and item.at <= to and (not best or item.at < queue[best].at) then best = i end
            end
            if not best then break end
            local item = table.remove(queue, best)
            if item.at > T then T = item.at end
            item.cb()
        end
        T = to
    end
    local out = {}
    C_VoiceChat = { SpeakText = function(_, msg) out[#out + 1] = string.format("%.2f TTS:%s", T, msg) end }
    PlaySound = function(kit) out[#out + 1] = string.format("%.2f SND:%s", T, tostring(kit)); return true end
    local combat = false
    local SECRET = {}
    issecretvalue = function(v) return v == SECRET end
    issecrettable = function(v) return v == SECRET end
    InCombatLockdown = function() return combat end
    C_Secrets = { ShouldAurasBeSecret = function() return combat end, GetSpellAuraSecrecy = function() return 2 end }
    local present = {}
    C_UnitAuras = { GetPlayerAuraBySpellID = function(id)
        if combat and present[id] then return SECRET end
        return present[id]
    end }
    C_Spell = { IsSelfBuff = function() return true end,
        GetSpellInfo = function(id) return { name = "Spell " .. id, iconID = 1 } end }
    UnitGUID = function() return "Player-1" end
    GetServerTime = function() return math.floor(T) + 1000000 end
    ns.AuraSoundFallback.Refresh = function() end
    ns.AuraSoundFallback.LogAura = function() end
    ns.AuraSoundFallback.Log = function() end
    local A, B = 20375, 20289
    local function setup()
        queue, out, present, combat, T = {}, {}, {}, false, 50
        ns._Aura.sim = nil
        ns._Aura.clearActiveState()
        ns._Aura.resetEventState()
        WoWraVoxDB = { auras = { {
            id = "seals", name = "All Seals", oneEffect = true, enabled = true, spellIDs = { 20289, 20305, 20375, 20915 },
            markers = { { key = "apply", at = 0 }, { key = "m1", at = 90 }, { key = "expire", at = 100 } },
            m1Enabled = false, m1SoundEnabled = true, m1SoundKitID = 1111, m1SoundChannel = "Master",
            expireEnabled = true, expireMessage = "Reseal", expireSoundEnabled = true, expireSoundKitID = 2222,
            expireSoundChannel = "Master", applyEnabled = false, applyMessage = "", alertCategory = "none",
            voiceID = 8, volume = 100, speechSpeed = 100, screenProfiles = {},
        } }, settings = { estimatedAuraWarnings = true } }
        WoWraVoxProfilesDB = { auraDurations = { [A] = 30, [B] = 30 } }
        ns._Aura.syncAllAuras(true)
        advance(60)
        out = {}
    end
    local function aura(id, inst, exp) present[id] = { spellId = id, auraInstanceID = inst, expirationTime = exp, duration = 30 } end
    local function ua(id) ns._Aura.processAura(id, false, "UNIT_AURA") end
    local function cast(id) ns._Aura.handleCast("player", "G" .. T, id) end
    local function reseals(at)
        local count, when = 0, nil
        for _, line in ipairs(out) do
            local t = line:match("^([%d%.]+) TTS:Reseal$")
            if t then count, when = count + 1, tonumber(t) end
        end
        return count == 1 and math.abs(when - at) < 0.001, table.concat(out, " | ")
    end

    setup()
    T = 100; aura(A, 501, 130); ua(A)
    advance(130); present[A] = nil; ua(A); advance(131)
    check("E2E E0 readable natural end out of combat: one Reseal at once", reseals(130))

    setup()
    T = 100; aura(A, 501, 130); ua(A)
    advance(105); combat = true
    advance(130); present[A] = nil; ua(A)
    advance(160)
    combat = false; T = 170; ns._Aura.syncAllAuras(false); advance(175)
    check("E2E E1 seal from before the pull ends in combat (no CDM): one Reseal 0.5 s after its exact end", reseals(130.5))

    setup()
    T = 100; aura(A, 501, 130); ua(A)
    advance(105); combat = true
    advance(110); aura(A, 502, 140); cast(A); ua(A)
    advance(140); present[A] = nil; ua(A)
    advance(165)
    check("E2E E2 same seal recast in combat (no CDM): one Reseal at cast + learned duration", reseals(140))

    setup()
    combat = true
    T = 100; aura(A, 601, 130); cast(A); ua(A)
    advance(130); present[A] = nil; ua(A)
    advance(135)
    check("E2E E3 cast only in combat: one Reseal at the estimated end", reseals(130))

    setup()
    T = 100; aura(A, 501, 130); ua(A)
    advance(105); combat = true
    advance(110); present[A] = nil; aura(B, 701, 140); cast(B); ua(A); ua(B)
    advance(140); present[B] = nil; ua(B)
    advance(150)
    check("E2E E4 switch to another seal in combat: no Reseal at the switch, one at its end", reseals(140))

    setup()
    T = 100; aura(A, 501, 130); ua(A)
    advance(110); present[A] = nil; ua(A)
    advance(112)
    check("E2E E5 Judgement on a readable seal: one Reseal after the replacement window", reseals(110.5))

    setup()
    T = 100; aura(A, 501, 130); ua(A)
    advance(110); present[A] = nil; aura(20915, 801, 140); ua(A); ua(20915); cast(20915)
    advance(140); present[20915] = nil; ua(20915)
    advance(142)
    check("E2E E6 readable switch, aura events ahead of the cast, rank twin: one Reseal at its end", reseals(140))
end
