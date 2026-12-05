-- Fengari harness for SkillTracking.lua charge behavior: "Gains a Charge" (chargeGained) announces every
-- returning charge, with readable and with hidden charge counts, and never twice for one charge.

local now = 0
local chargeData = {}
local cooldownData = {}
local notices = {}
local chargeDurationAvailable = true
local durationCalls = { charge = 0, cooldown = 0 }
local frameSerial = 0

local function check(name, condition, detail)
    if not condition then
        error("FAIL " .. name .. (detail and (" " .. detail) or ""))
    end
    print("PASS " .. name)
end

local function setCharges(spellID, current, maximum)
    chargeData[spellID] = { currentCharges = current, maxCharges = maximum or 2 }
end

function GetTime() return now end
function date() return "00:00:00" end
function issecretvalue(value) return value == "SECRET" end
function issecrettable() return false end
function wipe(value)
    for key in pairs(value) do value[key] = nil end
end

C_Timer = { After = function() end }

local function newFrame()
    frameSerial = frameSerial + 1
    local frame = { scripts = {}, id = frameSerial }
    function frame:SetSize() end
    function frame:SetPoint() end
    function frame:SetAlpha() end
    function frame:Show() end
    function frame:Hide() end
    function frame:SetFrameStrata() end
    function frame:SetToplevel() end
    function frame:SetFrameLevel() end
    function frame:SetBackdrop() end
    function frame:SetBackdropColor() end
    function frame:SetBackdropBorderColor() end
    function frame:SetMultiLine() end
    function frame:SetAutoFocus() end
    function frame:SetFontObject() end
    function frame:SetWidth() end
    function frame:SetHeight(value) self.height = value end
    function frame:SetTextInsets() end
    function frame:SetText(value) self.value = value end
    function frame:SetCursorPosition() end
    function frame:SetFocus() end
    function frame:HighlightText() end
    function frame:SetScrollChild() end
    function frame:CreateFontString() return newFrame() end
    function frame:SetScript(name, callback) self.scripts[name] = callback end
    function frame:SetCooldownFromDurationObject(duration) self.durationObject = duration end
    function frame:SetCooldown() end
    function frame:Trigger(name)
        local callback = self.scripts[name]
        if callback then callback(self) end
    end
    return frame
end

UIParent = {}
function CreateFrame() return newFrame() end

C_Spell = {
    GetSpellCharges = function(spellID) return chargeData[spellID] end,
    GetSpellCooldown = function(spellID)
        return cooldownData[spellID] or { startTime = 0, duration = 0, isEnabled = true, isOnGCD = false }
    end,
    GetSpellChargeDuration = function()
        durationCalls.charge = durationCalls.charge + 1
        if not chargeDurationAvailable then return nil end
        return { kind = "charge-duration" }
    end,
    GetSpellCooldownDuration = function()
        durationCalls.cooldown = durationCalls.cooldown + 1
        return { kind = "cooldown-duration" }
    end,
}

DEFAULT_CHAT_FRAME = { AddMessage = function() end }
ns.AuraSoundFallback = { Log = function() end, SetDebugEnabled = function() end, ClearLog = function() end }

local tracking = ns.SkillTracking
tracking.Configure(function() return true end, function(rule, cause, event)
    table.insert(notices, { id = rule.id, cause = cause, event = event })
end, function(key) return key end)

local function reset()
    tracking.ResetAll()
    ns.SpellTiming.ResetObservations()
    now = 0
    notices = {}
    chargeData = {}
    chargeDurationAvailable = true
    durationCalls = { charge = 0, cooldown = 0 }
end

local function makeRule(id, spellID, triggerType)
    return { id = id, spellID = spellID, name = id, enabled = true, triggerType = triggerType }
end

local function scan(rules, event)
    tracking.Scan(rules, event or "SPELL_UPDATE_CHARGES")
end

-- Fires the duration-object watcher of a rule the way WoW does when the recharge timer ends.
local function finishRecharge(rule)
    local frame = tracking.durationFrames[rule]
    if frame and frame.watchState then
        frame:Trigger("OnCooldownDone")
        return true
    end
    return false
end

-- Readable charges: event path announces 0->1 and 1->2 once each; a watcher firing afterwards is a no-op.
reset()
local gain = makeRule("gain", 1001, "chargeGained")
local rules = { gain }
setCharges(1001, 0, 2)
scan(rules, "BASELINE")
check("baseline is silent", #notices == 0)
check("watcher uses the charge duration for chargeGained",
    durationCalls.charge > 0 and durationCalls.cooldown == 0
    and tracking.durationFrames[gain].durationObject.kind == "charge-duration")
setCharges(1001, 1, 2)
scan(rules)
check("readable 0->1 announces once", #notices == 1 and notices[1].cause == "chargeGained")
check("watcher after the event does not double", finishRecharge(gain) and #notices == 1)
setCharges(1001, 2, 2)
scan(rules)
check("readable 1->2 announces once", #notices == 2 and notices[2].cause == "chargeGained")
check("full charges disarm the watcher", finishRecharge(gain) == false and #notices == 2)
setCharges(1001, 1, 2)
scan(rules)
check("spending a charge announces nothing", #notices == 2)

-- Watcher first, event second: still exactly one announcement per charge.
reset()
gain = makeRule("gain", 1001, "chargeGained")
rules = { gain }
setCharges(1001, 0, 2)
scan(rules, "BASELINE")
setCharges(1001, 1, 2)
check("watcher announces a readable gain", finishRecharge(gain) and #notices == 1)
scan(rules)
check("event after the watcher does not double", #notices == 1)

-- Hidden charge count: the finished recharge announces each returning charge once.
reset()
gain = makeRule("gain", 1001, "chargeGained")
rules = { gain }
setCharges(1001, 0, 2)
scan(rules, "BASELINE")
chargeData[1001] = { currentCharges = "SECRET", maxCharges = 2 }
scan(rules)
check("hidden count: events stay silent", #notices == 0)
check("hidden count: watcher stays armed", tracking.durationFrames[gain].watchState ~= nil)
check("hidden count: first recharge announces once", finishRecharge(gain) and #notices == 1
    and notices[1].cause == "chargeGained" and notices[1].event == "OnCooldownDone")
check("hidden count: next charge is watched again", tracking.durationFrames[gain].watchState ~= nil)
check("hidden count: second recharge announces once more", finishRecharge(gain) and #notices == 2)
setCharges(1001, 2, 2)
scan(rules)
check("count readable again: no repeat for the same charges", #notices == 2)
setCharges(1001, 1, 2)
scan(rules)
setCharges(1001, 2, 2)
scan(rules)
check("readable tracking resumes after combat", #notices == 3)

-- No duration object available: no watcher, the event path still works, nothing errors.
reset()
chargeDurationAvailable = false
gain = makeRule("gain", 1001, "chargeGained")
rules = { gain }
setCharges(1001, 0, 2)
scan(rules, "BASELINE")
check("missing duration object: no watcher armed", finishRecharge(gain) == false)
setCharges(1001, 1, 2)
scan(rules)
check("missing duration object: event path announces", #notices == 1)

-- Casting re-arms the watcher for a chargeGained rule.
reset()
gain = makeRule("gain", 1001, "chargeGained")
rules = { gain }
setCharges(1001, 2, 2)
scan(rules, "BASELINE")
check("full charges: nothing to watch", finishRecharge(gain) == false)
setCharges(1001, 1, 2)
tracking.OnCast(1001, "guid-1", rules)
check("cast arms the recharge watcher", tracking.durationFrames[gain].watchState ~= nil)

-- Cooldown and Ready notifications require a matching cast, even when Blizzard shows a running cooldown.
reset()
local unused = makeRule("unused", 2901, "cooldown")
rules = { unused }
now = 5
cooldownData[2901] = { startTime = 5, duration = 8, isEnabled = true, isOnGCD = false }
scan(rules, "BASELINE")
check("an unused cooldown does not arm a native completion callback", not finishRecharge(unused))
now = 14
cooldownData[2901] = nil
scan(rules, "SPELL_UPDATE_COOLDOWN")
check("an unused spell that was already on cooldown stays silent when it becomes ready", #notices == 0)
local used = makeRule("used", 2902, "cooldown")
rules = { unused, used }
now = 20
tracking.OnCast(2902, "only-own-cast", rules)
cooldownData[2901] = { startTime = 20, duration = 8, isEnabled = true, isOnGCD = false }
cooldownData[2902] = cooldownData[2901]
scan(rules, "SPELL_UPDATE_COOLDOWN")
check("a shared cooldown arms only the spell that was cast", #notices == 1 and notices[1].id == "used"
    and not tracking.durationFrames[unused] and tracking.durationFrames[used].watchState ~= nil)
now = 29
cooldownData[2901], cooldownData[2902] = nil, nil
scan(rules, "SPELL_UPDATE_COOLDOWN")
check("identical snapshots yield exactly one Ready for the own spell", #notices == 2 and notices[2].id == "used"
    and notices[2].cause == "offCooldown" and not finishRecharge(used))
now = 30
tracking.OnCast(2902, "own-cast-before-shared", rules)
cooldownData[2902] = { startTime = 30, duration = 8, isEnabled = true, isOnGCD = false }
scan(rules, "SPELL_UPDATE_COOLDOWN")
now = 35
cooldownData[2902] = { startTime = 35, duration = 20, isEnabled = true, isOnGCD = false }
scan(rules, "SPELL_UPDATE_COOLDOWN")
now = 56
cooldownData[2902] = nil
scan(rules, "SPELL_UPDATE_COOLDOWN")
check("a later shared cooldown cannot inherit ownership from an earlier cast", #notices == 3 and not finishRecharge(used))

reset()
local delayed = makeRule("held", 2903, "cooldown")
rules = { delayed }
now = 65
cooldownData[2903] = { startTime = now, duration = 0, isEnabled = false }
tracking.OnCast(2903, "own-cast-before-hold", rules)
now = 78
cooldownData[2903] = { startTime = now, duration = 12, isEnabled = true, isOnGCD = false }
scan(rules, "SPELL_UPDATE_COOLDOWN")
now = 91
cooldownData[2903] = nil
scan(rules, "SPELL_UPDATE_COOLDOWN")
check("an own cast can start its cooldown later after a confirmed hold",
    #notices == 2 and notices[1].cause == "onCooldown" and notices[2].cause == "offCooldown")

reset()
local solo = makeRule("solo", 2001, "offCooldown")
rules = { solo }
setCharges(2001, 0, 2)
scan(rules, "BASELINE")
setCharges(2001, 1, 2)
scan(rules)
check("recharging an unowned spell does not announce Ready", #notices == 0 and not finishRecharge(solo))
setCharges(2001, 0, 2)
tracking.OnCast(2001, "own-last-charge", rules)
check("offCooldown keeps the cooldown duration", durationCalls.cooldown > 0 and durationCalls.charge == 0)
setCharges(2001, 1, 2)
scan(rules)
check("independent 0->1 announces own rule", #notices == 1 and notices[1].id == "solo" and notices[1].cause == "offCooldown")
setCharges(2001, 2, 2)
scan(rules)
check("independent 1->2 never cross announces", #notices == 1)

-- Copyable diagnostics reuse the existing lazily-created editbox and fail safely if UI creation fails.
local previousDebugWindow = tracking.debugWindow
tracking.debugWindow = nil
local creationsBeforeWindow = frameSerial
local firstShow = tracking.ShowText("Diagnostic report", "first line\nsecond line")
local reportWindow = tracking.debugWindow
local creationsWithWindow = frameSerial
local secondShow = tracking.ShowText("Diagnostic report", "updated report")
check("diagnostic report uses selectable reusable text UI",
    firstShow and secondShow and reportWindow ~= nil and tracking.debugWindow == reportWindow
    and reportWindow.edit.value == "updated report" and reportWindow.edit.height == 360
    and creationsWithWindow > creationsBeforeWindow and frameSerial == creationsWithWindow)
local realCreateFrame = CreateFrame
tracking.debugWindow = nil
CreateFrame = function() error("UI unavailable") end
check("diagnostic report UI creation failure is handled", tracking.ShowText("Diagnostic report", "text") == false)
CreateFrame = realCreateFrame
tracking.debugWindow = previousDebugWindow

-- A recycled cooldown frame owns no old rule; the generic callback always reads its current binding.
reset()
tracking.ResetAll()
local oldRule = makeRule("retired", 3001, "chargeGained")
setCharges(3001, 0, 2)
scan({ oldRule }, "BASELINE")
local reused = tracking.durationFrames[oldRule]
local lateCallback = reused and reused.scripts.OnCooldownDone
tracking.ResetRule(oldRule)
if lateCallback then lateCallback(reused) end
check("reset detaches cooldown frame and stale callback is ignored",
    reused ~= nil and tracking.durationFrames[oldRule] == nil and reused.rule == nil and #notices == 0)

local newRule = makeRule("current", 3002, "chargeGained")
setCharges(3002, 0, 2)
scan({ newRule }, "BASELINE")
local rebound = tracking.durationFrames[newRule]
setCharges(3002, 1, 2)
if lateCallback then lateCallback(rebound) end
check("rebound cooldown callback reports only the current rule",
    rebound == reused and reused.rule == newRule and #notices == 1 and notices[1].id == "current")

local allocationsAfterFirstBind = frameSerial
local cyclesStayedPooled = true
for index = 1, 100 do
    tracking.ResetRule(newRule)
    if lateCallback then lateCallback(reused) end
    if #notices ~= 1 then cyclesStayedPooled = false end
    local rule = makeRule("cycle-" .. index, 3100 + index, "chargeGained")
    setCharges(3100 + index, 0, 2)
    scan({ rule }, "BASELINE")
    local frame = tracking.durationFrames[rule]
    if frame ~= reused or frameSerial ~= allocationsAfterFirstBind then cyclesStayedPooled = false end
    newRule = rule
end
tracking.ResetAll()
local noticesBeforeStale = #notices
if lateCallback then lateCallback(reused) end
check("100 rule resets reuse one frame and stale callbacks stay silent",
    cyclesStayedPooled and frameSerial == allocationsAfterFirstBind and tracking.durationFrames[newRule] == nil
    and reused.rule == nil and #notices == noticesBeforeStale)

-- Aura learning exposes the recent cast ID only inside the five-second correlation window.
local previousAuraAPI = C_UnitAuras
local previousAuraWindow = tracking.learningWindow
local previousRenderLearningResults = tracking.RenderLearningResults
local auraRows = {
    HELPFUL = { { auraInstanceID = 1, spellId = 9001 } },
    HARMFUL = {},
}
C_UnitAuras = { GetAuraDataByIndex = function(_, index, filter) return auraRows[filter][index] end }
tracking.learningWindow = { Hide = function() end, Show = function() end }
tracking.RenderLearningResults = function() end
tracking.StartAuraLearning({ id = "seal-family", name = "All Seals", spellIDs = { 9001 } })
tracking.ObserveLearningCast(7002, "seal-cast-guid")
now = 1
auraRows.HELPFUL[2] = { auraInstanceID = 2, spellId = 9002 }
tracking.ObserveLearningAuras({ isFullUpdate = true })
local learnedAura
for _, result in ipairs(tracking.learning.results) do
    if result.kind == "candidateAura" and result.spellID == 9002 then learnedAura = result; break end
end
check("learning mode records candidate aura and matching recent cast ID",
    learnedAura ~= nil and learnedAura.castSpellID == 7002)
tracking.CancelLearning("test complete", true)
auraRows = { HELPFUL = { { auraInstanceID = 1, spellId = 9001 } }, HARMFUL = {} }
tracking.StartAuraLearning({ id = "seal-family", name = "All Seals", spellIDs = { 9001 } })
tracking.ObserveLearningCast(7002, "seal-cast-guid")
now = 7
auraRows.HELPFUL[2] = { auraInstanceID = 2, spellId = 9002 }
tracking.ObserveLearningAuras({ isFullUpdate = true })
local lateAura
for _, result in ipairs(tracking.learning.results) do
    if result.kind == "candidateAura" and result.spellID == 9002 then lateAura = result; break end
end
check("learning mode leaves late aura cast mapping unknown",
    lateAura ~= nil and lateAura.castSpellID == nil)
tracking.CancelLearning("test complete", true)
C_UnitAuras = previousAuraAPI
tracking.learningWindow = previousAuraWindow
tracking.RenderLearningResults = previousRenderLearningResults


-- Cooldown cycles feed the timeline nodes (tracking.cycle): start+duration while running, nil when it ended.
reset()
local cycles = {}
tracking.cycle = function(rule, startTime, duration) cycles[#cycles + 1] = { rule = rule.id, start = startTime, duration = duration } end
local cyc = makeRule("cyc", 3001, "offCooldown")
local onlyOn = makeRule("on", 3002, "onCooldown")
rules = { cyc, onlyOn }
scan(rules, "BASELINE")
check("idle spell: no cycle", #cycles == 0)
now = 10
tracking.OnCast(3001, "owned-timeline", rules)
cooldownData[3001] = { startTime = 10, duration = 30, isEnabled = true, isOnGCD = false }
cooldownData[3002] = { startTime = 10, duration = 30, isEnabled = true, isOnGCD = false }
scan(rules, "SPELL_UPDATE_COOLDOWN")
check("running offCooldown reports its cycle", #cycles == 1 and cycles[1].rule == "cyc" and cycles[1].start == 10 and cycles[1].duration == 30)
now = 41
cooldownData[3001] = nil
cooldownData[3002] = nil
scan(rules, "SPELL_UPDATE_COOLDOWN")
check("ended cooldown reports nil", #cycles == 2 and cycles[2].rule == "cyc" and cycles[2].start == nil)
tracking.cycle = nil


-- The merged Cooldown trigger announces both ends: Start (onCooldown) and Ready (offCooldown).
reset()
local both = makeRule("both", 4001, "cooldown")
rules = { both }
scan(rules, "BASELINE")
now = 5
tracking.OnCast(4001, "owned-cooldown", rules)
cooldownData[4001] = { startTime = 5, duration = 20, isEnabled = true, isOnGCD = false }
scan(rules, "SPELL_UPDATE_COOLDOWN")
check("Cooldown trigger announces the start", #notices == 1 and notices[1].cause == "onCooldown")
now = 26
cooldownData[4001] = nil
scan(rules, "SPELL_UPDATE_COOLDOWN")
check("Cooldown trigger announces ready", #notices == 2 and notices[2].cause == "offCooldown")

reset()
cycles = {}
tracking.cycle = function(rule, startTime, duration) cycles[#cycles + 1] = {start = startTime, duration = duration} end
local shield = makeRule("holy-shield", 20925, "cooldown")
cooldownData[20925] = "SECRET"
now = 100
tracking.OnCast(20925, "holy-shield-cast", {shield})
tracking.OnCast(20925, "holy-shield-cast", {shield})
check("a confirmed Holy Shield cast anchors the timeline when the cooldown is hidden",
    #cycles == 1 and cycles[1].start == 100 and cycles[1].duration == 10 and #notices == 1)
check("the exact native cooldown watcher is armed from that cast", durationCalls.cooldown == 1)
finishRecharge(shield)
check("an early callback with hidden cooldown does not say Ready", #notices == 1)
now = 100.15
scan({shield}, "CAST_COOLDOWN")
now = 110
finishRecharge(shield)
check("Holy Shield says Ready once on confirmed native completion",
    #notices == 2 and notices[2].cause == "offCooldown" and cycles[#cycles].start == nil)
scan({shield}, "SPELL_UPDATE_COOLDOWN")
check("a second cooldown event does not repeat the Holy Shield alert", #notices == 2)

do
    local timers = {}
    local function advance(target)
        while true do
            table.sort(timers, function(a, b) return a.at < b.at end)
            if not timers[1] or timers[1].at > target then break end
            local timer = table.remove(timers, 1)
            now = timer.at
            timer.callback()
        end
        now = target
    end
    C_Timer.After = function(delay, callback) timers[#timers + 1] = { at = now + delay, callback = callback } end

    local function beginConsecration()
        reset()
        timers, cycles = {}, {}
        tracking.cycle = function(_, startTime, duration, estimated)
            cycles[#cycles + 1] = { start = startTime, duration = duration, estimated = estimated }
        end
        ns.SpellRanks = { SameFamily = function(base, cast) return base == 20116 and cast == 20923 end }
        local rule = makeRule("consecration", 20116, "cooldown")
        rule.allRanks = true
        -- Native duration objects cannot drive a callback in this case.
        local durationAPI = C_Spell.GetSpellCooldownDuration
        C_Spell.GetSpellCooldownDuration = nil
        cooldownData[20923] = "SECRET"
        now = 100
        local previousDB = WoWraVoxDB
        WoWraVoxDB = { skills = { rule } }
        tracking.HandleEvent("UNIT_SPELLCAST_SUCCEEDED", "party1", "other-cast", 20923)
        WoWraVoxDB = previousDB
        tracking.OnCast(20923, "rank-4", { rule })
        tracking.OnCast(20923, "rank-4", { rule })
        return rule, durationAPI
    end

    local rule, durationAPI = beginConsecration()
    check("Consecration rank 4 anchors the configured rank-2 rule once at eight seconds",
        #cycles == 1 and cycles[1].start == 100 and cycles[1].duration == 8 and cycles[1].estimated
        and #notices == 1 and not finishRecharge(rule))
    advance(107.99)
    check("estimated cooldown never says Ready early", #notices == 1)
    advance(108.01)
    check("timer announces Ready without readable data or a native watcher",
        #notices == 2 and notices[2].cause == "offCooldown" and notices[2].event == "COOLDOWN_ESTIMATE")
    cooldownData[20923] = nil
    scan({ rule }, "SPELL_UPDATE_COOLDOWN")
    check("readable data after the estimate does not repeat Ready", #notices == 2)

    rule = beginConsecration()
    cooldownData[61304] = "SECRET"
    cooldownData[20923] = { startTime = 100, duration = 1, isEnabled = true, isOnGCD = true }
    advance(100.2)
    scan({ rule }, "PLAYER_REGEN_ENABLED")
    cooldownData[20923] = nil
    advance(101.2)
    check("a one-second global cooldown outside the spell event cannot shorten Consecration", #notices == 1)
    advance(108.01)
    check("after the global cooldown the owned estimate still announces Ready once", #notices == 2)
    cooldownData[61304] = nil

    rule = beginConsecration()
    C_Spell.GetSpellCooldownDuration = durationAPI
    advance(100.4)
    scan({ rule }, "CAST_COOLDOWN")
    cooldownData[20923] = nil
    advance(100.8)
    check("a premature native callback with a readable zero cannot end an unconfirmed estimate",
        finishRecharge(rule) and #notices == 1)
    scan({ rule }, "SPELL_UPDATE_COOLDOWN")
    check("a transient readable zero after casting leaves the estimate armed", #notices == 1)
    advance(108.01)
    check("the estimate announces once when it reaches the actual deadline", #notices == 2)

    rule = beginConsecration()
    cooldownData[20923] = { startTime = 100, duration = 10, isEnabled = true, isOnGCD = false }
    advance(100.2)
    scan({ rule }, "SPELL_UPDATE_COOLDOWN")
    check("readable cooldown corrects the timeline without a second Start",
        #notices == 1 and cycles[#cycles].duration == 10 and not cycles[#cycles].estimated)
    cooldownData[20923] = "SECRET"
    advance(109.99)
    check("old estimated deadline cannot override the readable correction", #notices == 1)
    advance(110.01)
    check("corrected timer still covers data becoming hidden again", #notices == 2 and notices[2].cause == "offCooldown")

    rule = beginConsecration()
    cooldownData[20923] = { startTime = 100, duration = 5, isEnabled = true, isOnGCD = false }
    advance(100.2)
    scan({ rule }, "SPELL_UPDATE_COOLDOWN")
    cooldownData[20923] = nil
    advance(104.99)
    check("a confirmed shorter cooldown is still tracked until its end", #notices == 1)
    advance(105.01)
    check("a verified cooldown can finish before the original estimate", #notices == 2 and notices[2].cause == "offCooldown")

    rule = beginConsecration()
    rule.enabled = false
    advance(109)
    check("disabling a rule cancels its pending estimated Ready", #notices == 1)

    reset()
    timers, cycles = {}, {}
    local oldBaseCooldown = GetSpellBaseCooldown
    GetSpellBaseCooldown = function(id) if id == 4007 then return 12000, 1500 end end
    local generic = makeRule("uncatalogued", 4007, "cooldown")
    cooldownData[4007] = "SECRET"
    now = 200
    tracking.OnCast(4007, "generic-cast", { generic })
    advance(212.1)
    check("an unlisted non-charge spell uses the client's base cooldown from the first confirmed cast",
        #notices == 2 and notices[2].event == "COOLDOWN_ESTIMATE" and cycles[1].duration == 12)

    reset()
    timers, cycles = {}, {}
    chargeData[4007] = { maxCharges = 2, currentCharges = "SECRET" }
    now = 300
    tracking.OnCast(4007, "charge-cast", { generic })
    advance(313)
    check("a known maximum excludes charged spells even when the remaining charges are secret", #notices == 0)

    reset()
    timers, cycles = {}, {}
    generic.spellID = 4008
    cooldownData[4008] = { startTime = 350, duration = 7, isEnabled = true, isOnGCD = false }
    now = 350
    tracking.OnCast(4008, "observed-first-own-cast", { generic })
    now = 351
    scan({ generic }, "SPELL_UPDATE_COOLDOWN")
    scan({ generic }, "SPELL_UPDATE_COOLDOWN")
    check("repeated scans of one cooldown do not count as separate observations", not tracking.GetCastCooldown(generic, 4008))
    cooldownData[4008] = { startTime = 359, duration = 1.5, isEnabled = true, isOnGCD = true }
    now = 359
    scan({ generic }, "SPELL_UPDATE_COOLDOWN")
    check("a global cooldown is ignored when learning a fixed duration", not tracking.GetCastCooldown(generic, 4008))
    cooldownData[4008] = { startTime = 360, duration = 7, isEnabled = true, isOnGCD = false }
    now = 360
    tracking.OnCast(4008, "observed-second-own-cast", { generic })
    now = 361
    scan({ generic }, "SPELL_UPDATE_COOLDOWN")
    check("two independent consistent cooldowns teach an unlisted spell", tracking.GetCastCooldown(generic, 4008) == 7)
    cooldownData[4008] = nil
    advance(368)
    local beforeHiddenCast = #notices
    cooldownData[4008] = "SECRET"
    tracking.OnCast(4008, "learned-cast", { generic })
    advance(375.1)
    check("the learned duration schedules Start and Ready on a later unreadable cast",
        #notices == beforeHiddenCast + 2 and notices[#notices].event == "COOLDOWN_ESTIMATE")
    cooldownData[4008] = { startTime = 376, duration = 9, isEnabled = true, isOnGCD = false }
    advance(376)
    tracking.OnCast(4008, "observed-variable-own-cast", { generic })
    scan({ generic }, "SPELL_UPDATE_COOLDOWN")
    check("a different readable duration disqualifies a learned fixed cooldown", not tracking.GetCastCooldown(generic, 4008))

    reset()
    timers, cycles = {}, {}
    generic.spellID = 4007
    now = 400
    tracking.OnCast(4007, "before-talent-change", { generic })
    ns.SpellTiming.ResetObservations()
    advance(413)
    check("a timing configuration change invalidates pending estimated Ready", #notices == 1)

    reset()
    timers, cycles = {}, {}
    generic.spellID = 4010
    local oldProfiles = WoWraVoxProfilesDB
    WoWraVoxProfilesDB = {}
    now = 500
    cooldownData[4010] = { startTime = now, duration = 6, isEnabled = true, isOnGCD = false }
    tracking.OnCast(4010, "before-consent", {})
    check("unconfigured casts do not schedule learning before consent", #timers == 0)
    ns.SpellTiming.SetLearningMode("on")
    tracking.OnCast(4010, "before-rule-first", {})
    advance(500.2)
    now = 507
    cooldownData[4010] = "SECRET"
    tracking.OnCast(4010, "before-rule-second", {})
    advance(507.2)
    check("a hidden cooldown does not become a sample", not tracking.GetCastCooldown(generic, 4010))
    cooldownData[4010] = { startTime = 507, duration = 6, isEnabled = true, isOnGCD = false }
    tracking.RefreshLearningCooldowns()
    check("a cooldown becomes an observation once it is readable after combat, even before a rule exists",
        #notices == 0 and tracking.GetCastCooldown(generic, 4010) == 6)
    ns.SpellTiming.SetLearningMode("off")
    tracking.OnCast(4010, "after-opt-out", {})
    check("turning background learning off stops sampling", #timers == 0)

    local timing = ns.SpellTiming
    local oldGUID, oldBuild, oldServerTime = UnitGUID, GetBuildInfo, GetServerTime
    local character = "Player-1"
    UnitGUID = function() return character end
    GetBuildInfo = function() return "12.0", "test-build" end
    GetServerTime = function() return 100000 + math.floor(now) end
    local oldClassTalents, oldTraits = C_ClassTalents, C_Traits
    local talentBuild = "loadout-one"
    C_ClassTalents = { GetActiveConfigID = function() return 1 end }
    C_Traits = { GenerateImportString = function() return talentBuild end }
    timing.SetLearningMode("on")
    timing.RefreshContext()
    now = 600
    timing.ObserveCooldown(4011, 600, 15, false)
    timing.ResetObservations()
    timing.ObserveCooldown(4011, 600, 15, false)
    check("reloading during the same cooldown does not promote one persisted sample", not timing.Cooldown({}, 4011, false))
    now = 620
    timing.ObserveCooldown(4011, 620, 15, false)
    timing.ResetObservations()
    check("two independent samples persist and are usable after loading without a readable charge query",
        timing.Cooldown({}, 4011) == 15)
    talentBuild = "loadout-two"
    timing.InvalidateContext()
    check("a changed build cannot use a previous cooldown sample", not timing.Cooldown({}, 4011))
    character = "Player-2"
    talentBuild = "loadout-one"
    timing.WorldEntered("none", function() return true end, function() end, true, false)
    timing.RefreshContext()
    check("another character does not inherit measurements", not timing.Cooldown({}, 4011))

    local oldMarkerTimers, oldFixed = ns.MarkerTimers, ns.fixedSpellTimings
    ns.MarkerTimers = { DurationFor = function(_, spellID, _, learned)
        local duration = learned and learned[spellID]
        return duration and duration > 0 and duration or nil, true
    end }
    ns.fixedSpellTimings = nil
    WoWraVoxProfilesDB.auraDurations = { [4012] = 18, [4013] = 29 }
    now = 650
    timing.SetLearningMode("off")
    local priorOffStats = timing.GetSessionStats()
    local priorOffNew = priorOffStats and priorOffStats.counts.new or 0
    local offState = timing.ObserveAuraDuration(4012, 10, 660, 7001, "player")
    local offCurrent = timing.GetSessionStats()
    check("aura opt-out preserves legacy duration and writes no adaptive sample",
        offState == false and WoWraVoxProfilesDB.auraDurations[4012] == 18
            and select(1, timing.AuraDurationStatus(4012)) == nil
            and timing.Effect({}, 4012, nil, WoWraVoxProfilesDB.auraDurations) == 18
            and (not offCurrent or (offCurrent.counts.new or 0) == priorOffNew))

    timing.SetLearningMode("on")
    timing.WorldEntered("none", function() return true end, function() end, true, false)
    local priorAuraStats = timing.GetSessionStats()
    local priorAuraNew = priorAuraStats.counts.new
    local firstAura = timing.ObserveAuraDuration(4012, 10, 660, 7001, "player")
    local _, _, pendingAura = timing.AuraDurationStatus(4012)
    local pendingEffect = timing.Effect({}, 4012, nil, WoWraVoxProfilesDB.auraDurations)
    timing.ObserveAuraDuration(4012, 10, 662, 7001, "player")
    local sameApplication = timing.AuraDurationStatus(4012)
    check("one distinct aura application stays pending and cannot reuse legacy cache",
        firstAura == "pending" and pendingAura and pendingEffect == nil and sameApplication == nil
            and select(3, timing.AuraDurationStatus(4012)) == true)
    timing.WorldEntered("none", function() return true end, function() end, false, true)
    local afterReload = timing.ObserveAuraDuration(4012, 10, 660, 7001, "player")
    local remappedInstance = timing.ObserveAuraDuration(4012, 10, 660, 7003, "player")
    check("same active aura after UI reload does not confirm second sample", afterReload == false and remappedInstance == false
        and select(1, timing.AuraDurationStatus(4012)) == nil)
    now = 670
    local secondAura = timing.ObserveAuraDuration(4012, 10, 680, 7002, "player")
    local learnedAura, auraConflict, auraPending = timing.AuraDurationStatus(4012)
    check("second distinct consistent own aura confirms context timing", secondAura == "confirmed"
        and learnedAura == 10 and not auraConflict and not auraPending
        and timing.Effect({}, 4012, nil, WoWraVoxProfilesDB.auraDurations) == 10)

    now = 690
    timing.ObserveAuraDuration(4013, 12, 702, 7101, "player")
    local wrongSource = timing.ObserveAuraDuration(4013, 12, 702, 7102, "party1")
    local unknownSource = timing.ObserveAuraDuration(4013, 12, 702, 7102, "SECRET")
    local different = timing.ObserveAuraDuration(4013, 15, 705, 7102, "player")
    local conflictEffect = timing.Effect({}, 4013, nil, WoWraVoxProfilesDB.auraDurations)
    local aliasEffect = timing.Effect({}, 4014, nil, WoWraVoxProfilesDB.auraDurations, 4013)
    local _, blockedAura = timing.AuraDurationStatus(4013)
    check("wrong sources are ignored and contradictory aura timing blocks learned aliases",
        wrongSource == false and unknownSource == false and different == "variable" and blockedAura
            and conflictEffect == nil and aliasEffect == nil)

    local beforeMetrics = timing.GetSessionStats()
    local beforeUses = beforeMetrics.counts.fallbackUses
    timing.RecordFallbackUse("aura-cycle", 4012, "aura", "adaptive", 10)
    timing.RecordFallbackUse("aura-cycle", 4012, "aura", "adaptive", 10)
    timing.RecordFallbackUse("aura-cycle-2", 4012, "aura", "adaptive", 10)
    timing.CompareFallbackPrediction(4012, "cooldown", 15, 15)
    timing.CompareFallbackPrediction(4012, "cooldown", 15, 16)
    local metrics = timing.GetSessionStats()
    check("learning metrics count transitions, distinct fallback cycles, and cooldown readback",
        metrics.counts.confirmed == 1 and metrics.counts.variable == 1 and metrics.counts.new == 2
            and metrics.counts.fallbackUses == beforeUses + 2 and metrics.counts.verified == 1
            and metrics.counts.corrected == 1)
    local priorSessionID = metrics.id
    local priorFallbackCount = metrics.counts.fallbackUses
    timing.WorldEntered("none", function() return true end, function() end, false, true)
    local reloadedStats = timing.GetSessionStats()
    check("a same-character UI reload preserves its current learning report",
        reloadedStats.id == priorSessionID and reloadedStats.counts.fallbackUses == priorFallbackCount)
    timing.WorldEntered("none", function() return true end, function() end, true, false)
    local loginStats, lastLoginStats = timing.GetSessionStats()
    check("a new game login rotates the previous report",
        loginStats.id ~= priorSessionID and loginStats.counts.fallbackUses == 0
            and lastLoginStats and lastLoginStats.id == priorSessionID
            and lastLoginStats.counts.new == priorAuraNew + 2
            and lastLoginStats.counts.fallbackUses == priorFallbackCount)
    ns.MarkerTimers, ns.fixedSpellTimings = oldMarkerTimers, oldFixed

    now = 620
    local reloads, safe = 0, false
    local function canReload() return safe end
    local function reload() reloads = reloads + 1 end
    timing.WorldEntered("party", canReload, reload)
    timing.WorldEntered("none", canReload, reload)
    check("silent learning alone never schedules a UI reload", #timers == 0)
    timing.SetLearningMode("checkpoint")
    timing.WorldEntered("party", canReload, reload)
    timing.WorldEntered("none", canReload, reload)
    advance(625)
    check("an opted-in checkpoint waits through an unsafe moment", reloads == 0 and #timers == 1)
    safe = true
    advance(630)
    check("the checkpoint runs once when it is safe", reloads == 1 and #timers == 0)
    timing.WorldEntered("party", canReload, reload)
    timing.WorldEntered("none", canReload, reload)
    timing.WorldEntered("party", canReload, reload)
    advance(638)
    check("another world transition cancels the queued reload", reloads == 1)
    timing.WorldEntered("none", canReload, reload)
    timing.ToggleLearningPause()
    advance(645)
    check("pause cancels a queued dungeon checkpoint", reloads == 1 and timing.GetLearningState() == "paused")
    local generation = timing.learningRevision
    timing.ToggleLearningPause()
    check("resume keeps the selected learning mode and invalidates pre-pause samples",
        timing.IsLearning() and timing.GetLearningMode() == "checkpoint" and timing.learningRevision > generation)
    WoWraVoxProfilesDB, UnitGUID, GetBuildInfo, GetServerTime = oldProfiles, oldGUID, oldBuild, oldServerTime
    C_ClassTalents, C_Traits = oldClassTalents, oldTraits
    GetSpellBaseCooldown = oldBaseCooldown
    C_Spell.GetSpellCooldownDuration = durationAPI
end
