local addonName, ns = ...
local DB_VERSION = 5

-- Readable window text: WoWraVox's own font objects, two points above Blizzard's GameFont(Normal|Highlight)(Small).
do
    local function makeFont(name, template, size)
        if _G[name] or not (CreateFont and _G[template]) then return end
        local font = CreateFont(name)
        font:CopyFontObject(_G[template])
        local file, _, flags = _G[template]:GetFont()
        if file then font:SetFont(file, size, flags or "") end
    end
    makeFont("WoWraVoxFontNormalSmall", "GameFontNormalSmall", 12)
    makeFont("WoWraVoxFontHighlightSmall", "GameFontHighlightSmall", 12)
    makeFont("WoWraVoxFontNormal", "GameFontNormal", 14)
    makeFont("WoWraVoxFontHighlight", "GameFontHighlight", 14)
end

-- Measurement only (/wvprof).  ns.Prof.on is a session flag, never saved; per-event timing runs only
-- while it is set.  Load timings (ns.Prof.load) are always taken: a handful of clock reads per login.
ns.Prof = { on = false, ev = {}, load = {}, clock = debugprofilestop or function() return 0 end }
ns.Prof.load.chunkStart = ns.Prof.clock()

ns._Aura = ns._Aura or {}
ns._Aura.EMPTY = {} -- shared read-only empty table for hot paths
-- pcall that keeps the caller running but hands the error to the client's handler (BugSack) instead of dropping it.
function ns.safeCall(callback, ...)
    return xpcall(callback, geterrorhandler and geterrorhandler() or tostring, ...)
end
-- Guard for debug lines that build a string: with debug logging off nothing is formatted.
function ns._Aura.debugOn()
    return ns.AuraSoundFallback ~= nil and ns.AuraSoundFallback.debugEnabled == true
end
function ns.tryDebugReport(method, ...)
    local report = ns.DebugReport
    local callback = type(report) == "table" and report[method]
    if type(callback) ~= "function" then return false end
    return ns.safeCall(callback, ...)
end
local activeAuras = {}
local auraByInstanceID = {}
local auraWatchBySpellID = {}
ns._Aura.eventStates = {}
ns._Aura.unreadableBaselines = {}
local spellInfoCache = {}
local spellLoadRequests = {}
local itemCooldownStates = {}
local itemDebugDedupe = {}
local auraTracker = { sealSyncPending = false }
function ns._Aura.clearActiveState()
    wipe(activeAuras)
    wipe(auraByInstanceID)
    if ns._Aura.resetStackStates then ns._Aura.resetStackStates() end
    if ns.markerTimers then ns.markerTimers:Reset() end
    if ns.auraRun then ns.auraRun:Reset() end
    ns._Aura.markerSources = setmetatable({}, { __mode = "k" })
    ns._Aura.lastTimelineCasts = setmetatable({}, { __mode = "k" })
end
local optionsFrame
local listScroll
local listChild
local listEmptyText
local listPanel
local detailPanel
local editorScroll
local auraEditor
local creationView
local selectedCategory = "auras"
local selectedAuraRule
local selectedMarkerKey = "apply" -- the timeline node whose output the editor shows
local selectedItemRule
local selectedSkillRule
local listRows = {}
local editorLoading = false
local itemScanPending = false
local pickerActive = false
local pickerRetries = 0
local pickerOverlays = {}
local characterFrameHooked = false
local pickerPrompt
local statusText
local ruleNameBox
local ruleEnabledCheck
local applyEnabledCheck
local applyMessageBox
local expireEnabledCheck
local expireMessageBox
local voiceDropdown
local volumeSlider
local volumeValue
local readyMessageBox
local testApplyButton
local testExpireButton
local testItemButton
local triggerInputBox
local triggerAddButton
local triggerStatus
local triggerLabel
local triggerHelpButton
local triggerLegendLine
local triggerPlaceholder
local triggerPanel
local triggerScroll
local triggerChild
local triggerRows = {}
local itemSourceText
local refreshList, saveDetails, updateDetails
local selectedAura
local readyLabel
local searchPopup
local searchRows = {}
local runTriggerSearch
ns.spellSearch = { serial = 0, maxID = 2000000, idsPerRequest = 50000, batchSize = 128, budgetMS = 1 }
local skillSearchBox
local skillSearchStatus
local skillSearchPopup
local skillSearchRows = {}
local skillSearchGeneration = 0
local settingsPanel
local observedSpellIDs = {}
local updatePreviewButtons
local auraBaselineComplete = false
local addRuleMode = false
local searchGeneration = 0
local lastRenderedRule
local lastRenderedCategory
local showAddRuleView
ns.Layout = ns.Layout or {}
-- One fixed window, no tiers and no resizing: the editor grid below is computed for exactly this size.
ns.Layout.maxWidth = 1408
ns.Layout.maxHeight = 800 -- default height; the window can be dragged taller or shorter (minHeight..screen)
ns.Layout.minHeight = 480
ns.Layout.minWidth = 1180 -- below this the editor columns get cramped
ns.Layout.statusHeight = 32
-- Horizontal grid of the editor. All COLn/visible values are VISIBLE edges (what the eye sees), x from the
-- left edge of the panel. Chrome facts and their sources: docs/UI-ALIGNMENT.md section 1.
ns.Layout.PAD = 22          -- left padding of headings/labels inside panels
ns.Layout.RIGHT = -22       -- right padding as SetPoint x offset
ns.Layout.FIELD_X = 225     -- EditBox frame x of the field column (TTS/screen text, fallback, trigger input)
ns.Layout.EDITBOX_INSET = 5 -- InputBoxTemplate border starts 5 px left of the frame (Blizzard InputBoxVisualTemplate)
ns.Layout.DD_INSET_L = 19   -- transparent art inside a UIDropDownMenuTemplate frame, left (measured on a screenshot 2026-11-13: 15 left the
                            -- dropdowns 3-5 px right of the text boxes and labels)
ns.Layout.DD_INSET_R = 18   -- same, right (17 left them 1-2 px short of the text boxes)
ns.Layout.DD_CHROME = 50    -- UIDropDownMenu_SetWidth(frame, w) sets frame width w + 2 * 25 (UIDROPDOWNMENU_DEFAULT_WIDTH_PADDING)
ns.Layout.COL1 = ns.Layout.FIELD_X - ns.Layout.EDITBOX_INSET -- 220: visible left edge of text boxes AND dropdown column 1
ns.Layout.COL_GAP = 8       -- visible gap between neighbouring dropdowns / swatch
ns.Layout.COL2 = 540        -- visible left edge of dropdown column 2 (Sound channel = Size, Voice panel: Volume)
ns.Layout.SIZE_W = 136      -- visible width of the Size dropdown; col3 = COL2 + SIZE_W + COL_GAP (Style, Speed)
ns.Layout.SWATCH_W = 26
ns.Layout.VALUE_W = 42      -- slider value label incl. its 8 px offset
ns.Layout.ROW_X = 24        -- left edge of the first control (checkbox) of a panel row
ns.Layout.BUTTON_W = 112    -- width of the right-hand test/preview/anchor buttons
ns.Layout.MARGIN = 16       -- outer window margin / add-rule view inset
-- Spacing scale (Skin.SPACE, 4/8/12/16): GAP_TIGHT inside a row of tabs/buttons or between a list header and its
-- first row, GAP between sibling panels. FACE_INSET = outline -> face padding of tabs; TAB_FILL_INSET = frame edge
-- -> tab fill (selected outline 2 px + FACE_INSET). MODE_BAR_H = height of the Timeline / At stacks button row.
-- (the fallbacks equal Skin.lua's values; they only matter when Skin.lua is not loaded, e.g. in test harnesses)
ns.Layout.SPACE = (ns.Skin and ns.Skin.SPACE) or { tight = 4, gap = 8, wide = 12, margin = 16 }
ns.Layout.GAP_TIGHT = ns.Layout.SPACE.tight
ns.Layout.GAP = ns.Layout.SPACE.gap
ns.Layout.FACE_INSET = (ns.Skin and ns.Skin.FACE_INSET) or 4
ns.Layout.TAB_FILL_INSET = ((ns.Skin and ns.Skin.OUTLINE_SELECTED) or 2) + ns.Layout.FACE_INSET
ns.Layout.MODE_BAR_H = 32
ns.Layout.MEMBER_ROW_H = 28 -- trigger / item member rows: 20 px icon + the 8 px edges of the skin row art
ns.Layout.refreshListPending = false

-- The window is always maxWidth x maxHeight; on small screens it is scaled down instead of resized.
-- The user's window scale (70..130 %, Display options) applies on top; it never exceeds what fits on the screen.
ns.Layout.getWindowScale = function()
    local availableWidth = math.max(1, (UIParent:GetWidth() or ns.Layout.maxWidth) - 24)
    local availableHeight = math.max(1, (UIParent:GetHeight() or ns.Layout.maxHeight) - 24)
    local fit = math.min(availableWidth / ns.Layout.minWidth, availableHeight / ns.Layout.minHeight)
    local wanted = type(WoWraVoxProfilesDB) == "table" and tonumber(WoWraVoxProfilesDB.uiScale) or 1
    return math.min(fit, math.max(0.7, math.min(1.3, wanted)))
end

-- Visible column edges / widths for an editor panel of the given width.
ns.Layout.getColumns = function(width)
    local c = ns.Layout
    local textRight = width + c.RIGHT - c.BUTTON_W - 8 -- right edge of the TTS/screen text boxes
    local col3 = c.COL2 + c.SIZE_W + c.COL_GAP
    if width < 966 then
        local right = width + c.RIGHT
        local half = math.max(1, math.floor((right - c.COL1 - c.COL_GAP) / 2))
        local col2 = c.COL1 + half + c.COL_GAP
        return {
            col1 = c.COL1, col2 = col2, col3 = c.COL1, right = textRight,
            col1Width = half, col2Width = math.max(1, right - col2),
            sizeWidth = half, styleWidth = half, swatch = c.COL1 - c.COL_GAP - c.SWATCH_W,
            compact = true,
        }
    end
    return {
        col1 = c.COL1, col2 = c.COL2, col3 = col3, right = textRight,
        col1Width = c.COL2 - c.COL_GAP - c.COL1,
        col2Width = textRight - c.COL2,
        sizeWidth = c.SIZE_W,
        styleWidth = textRight - col3,
        swatch = c.COL1 - c.COL_GAP - c.SWATCH_W,
    }
end

-- TTS controls share the available width so the speed slider stays usable on narrow screens.
ns.Layout.getVoiceColumns = function(width)
    local c = ns.Layout
    local left, gap = c.PAD, 16
    local right = width + c.RIGHT
    local available = math.max(480, right - left - 2 * gap)
    local voiceWidth = math.floor(available * 0.40)
    local volumeWidth = math.floor(available * 0.27)
    local volume = left + voiceWidth + gap
    local speed = volume + volumeWidth + gap
    return {
        voice = left, voiceWidth = voiceWidth,
        volume = volume, volumeWidth = volumeWidth,
        speed = speed, speedWidth = math.max(1, right - speed),
    }
end

-- UIDropDownMenu_SetWidth plus the text zone (SetWidth resets the Text width, so the zone is applied after every
-- call). Texture skins end the text before the arrow divider, cut off instead of wrapped; current keeps
-- the native zone, which already ends before the arrow button.
ns.Layout.setDropdownWidth = function(dropdown, width)
    UIDropDownMenu_SetWidth(dropdown, width)
    local right, textWidth = ns.Skin.DropdownTextZone(width + ns.Layout.DD_CHROME)
    local text = right and dropdown.Text
    if not text then return end
    text:ClearAllPoints()
    text:SetPoint("RIGHT", dropdown, "RIGHT", -right, 2)
    text:SetWidth(textWidth)
    text:SetJustifyH("RIGHT")
    text:SetWordWrap(false)
end

-- Places a UIDropDownMenuTemplate frame so that its VISIBLE box spans visLeft .. visLeft + visWidth.
ns.Layout.placeDropdown = function(dropdown, parent, visLeft, y, visWidth)
    dropdown:ClearAllPoints()
    dropdown:SetPoint("TOPLEFT", parent, "TOPLEFT", visLeft - ns.Layout.DD_INSET_L, y)
    ns.Layout.setDropdownWidth(dropdown, visWidth + ns.Layout.DD_INSET_L + ns.Layout.DD_INSET_R - ns.Layout.DD_CHROME)
end

ns.Layout.clampEditorScroll = function(offset)
    if not editorScroll then return end
    local range = math.max(0, editorScroll:GetVerticalScrollRange() or 0)
    editorScroll:SetVerticalScroll(math.max(0, math.min(tonumber(offset) or 0, range)))
end

ns.screenControls = {}
ns.screenFrames = {}
ns.screenFramePool = ns.screenFramePool or {}
ns.notificationPanels = {}
ns.Layout.panelState = setmetatable({}, { __mode = "k" }) -- rule -> { apply | expire | voice = expanded }; session only
ns.Layout.editorState = setmetatable({}, { __mode = "k" }) -- rule -> editor section, marker tab and source scroll; session only
ns.listSectionCollapsed = ns.listSectionCollapsed or { Active = false, Inactive = false }
ns.screenAnchorUnlocked = false
ns.screenAnchorTarget = nil
local SCREEN_FONT_FALLBACKS = {
    { key = "Friz Quadrata", path = "Fonts\\FRIZQT__.TTF" },
    { key = "Arial Narrow", path = "Fonts\\ARIALN.TTF" },
    { key = "Morpheus", path = "Fonts\\MORPHEUS.TTF" },
}
local SCREEN_FONT_CHOICES = {}
local SCREEN_SIZE_CHOICES = { 16, 32, 48, 64, 80, 96, 112, 128 }
local SCREEN_STYLE_CHOICES = {
    { key = "NONE", label = "None", flags = "", shadow = false },
    { key = "SOFT_SHADOW", label = "Soft shadow", flags = "", shadow = true, shadowAlpha = 0.85, shadowX = 1, shadowY = -1 },
    { key = "SHADOW", label = "Shadow", flags = "", shadow = true },
    { key = "OUTLINE", label = "Outline", flags = "OUTLINE", shadow = false },
    { key = "THICKOUTLINE", label = "Thick outline", flags = "THICKOUTLINE", shadow = false },
    { key = "OUTLINE_SHADOW", label = "Outline + shadow", flags = "OUTLINE", shadow = true },
}
local BLIZZARD_NOTIFICATION_SOUND_CHOICES = {
    { key = "Raid warning", soundKitID = SOUNDKIT and SOUNDKIT.RAID_WARNING or 8959 },
    { key = "Ready check", soundKitID = SOUNDKIT and SOUNDKIT.READY_CHECK or 8960 },
    { key = "Alarm clock 1", soundKitID = SOUNDKIT and SOUNDKIT.ALARM_CLOCK_WARNING_1 or 18871 },
    { key = "Alarm clock 2", soundKitID = SOUNDKIT and SOUNDKIT.ALARM_CLOCK_WARNING_2 or 12867 },
    { key = "Alarm clock 3", soundKitID = SOUNDKIT and SOUNDKIT.ALARM_CLOCK_WARNING_3 or 12889 },
    { key = "Battle.net notification", soundKitID = SOUNDKIT and SOUNDKIT.UI_BNET_TOAST or 18019 },
    { key = "Power aura", soundKitID = SOUNDKIT and SOUNDKIT.UI_POWER_AURA_GENERIC or 23287 },
    { key = "Quest complete", soundKitID = SOUNDKIT and SOUNDKIT.UI_AUTO_QUEST_COMPLETE or 23404 },
    { key = "Countdown finished", soundKitID = SOUNDKIT and SOUNDKIT.UI_BATTLEGROUND_COUNTDOWN_FINISHED or 25478 },
    { key = "Ping", soundKitID = SOUNDKIT and SOUNDKIT.MAP_PING or 3175 },
    { key = "Raid boss warning", soundKitID = SOUNDKIT and SOUNDKIT.RAID_BOSS_EMOTE_WARNING or 12197 },
    { key = "Raid boss whisper", soundKitID = SOUNDKIT and SOUNDKIT.UI_RAID_BOSS_WHISPER_WARNING or 37666 },
    { key = "GM warning", soundKitID = SOUNDKIT and SOUNDKIT.GM_CHAT_WARNING or 15273 },
    { key = "Whisper", soundKitID = SOUNDKIT and SOUNDKIT.TELL_MESSAGE or 3081 },
    { key = "Queue ready", soundKitID = SOUNDKIT and SOUNDKIT.PVP_THROUGH_QUEUE or 8459 },
    { key = "Role check", soundKitID = SOUNDKIT and SOUNDKIT.LFG_ROLE_CHECK or 17317 },
    { key = "Loss of control", soundKitID = SOUNDKIT and SOUNDKIT.UI_LOSS_OF_CONTROL_START or 34468 },
    { key = "Group invite", soundKitID = SOUNDKIT and SOUNDKIT.IG_PLAYER_INVITE or 880 },
    { key = "Tutorial popup", soundKitID = SOUNDKIT and SOUNDKIT.TUTORIAL_POPUP or 7355 },
}
local NOTIFICATION_MEDIA_PREFIX = "media:"

local function sharedMediaLibrary()
    if not (type(LibStub) == "function" or type(LibStub) == "table") then return nil end
    local ok, library = pcall(LibStub, "LibSharedMedia-3.0", true)
    if ok and type(library) == "table" then return library end
end

local function fetchSharedMediaSound(name)
    local fallback = ns.AuraSoundFallback
    if fallback and fallback.GetMediaSoundFile then return fallback.GetMediaSoundFile(name) end
end

local NOTIFICATION_CUE_CHOICES = {
    { value = "none", label = "No category cue" },
    { value = "defensive", label = "Defensive" },
    { value = "offensive", label = "Offensive" },
    { value = "somebody-loves-you", label = "Somebody loves you" },
    { value = "offensive-external", label = "Offensive · Somebody loves you" },
    { value = "defensive-external", label = "Defensive · Somebody loves you" },
    { value = "healing", label = "Healing" },
    { value = "bloodlust", label = "Bloodlust" },
}
local NOTIFICATION_CUE_ALIASES = {
    ["Defensive cooldown"] = "defensive",
    ["Offensive cooldown"] = "offensive",
    ["Healing cooldown"] = "healing",
    ["Bloodlust"] = "bloodlust",
    ["Somebody loves you"] = "somebody-loves-you",
    ["Offensive · Somebody loves you"] = "offensive-external",
    ["Defensive · Somebody loves you"] = "defensive-external",
    defensive = "defensive", offensive = "offensive", healing = "healing", bloodlust = "bloodlust",
    ["somebody-loves-you"] = "somebody-loves-you",
    ["offensive-external"] = "offensive-external", ["defensive-external"] = "defensive-external",
}
local NOTIFICATION_CUE_LABELS = {
    defensive = "Defensive", offensive = "Offensive", healing = "Healing", bloodlust = "Bloodlust",
    ["somebody-loves-you"] = "Somebody loves you",
    ["offensive-external"] = "Offensive · Somebody loves you",
    ["defensive-external"] = "Defensive · Somebody loves you",
}
ns.NOTIFICATION_CUE_LABELS = NOTIFICATION_CUE_LABELS
local NOTIFICATION_SOUND_CHANNELS = {
    { key = "Master", value = "Master" },
    { key = "Sound effects", value = "SFX" },
    { key = "Dialog", value = "Dialog" },
    { key = "Music", value = "Music" },
    { key = "Ambience", value = "Ambience" },
}
local NOTIFICATION_SOUND_CHANNEL_SET = { Master = true, SFX = true, Dialog = true, Music = true, Ambience = true }
ns.NOTIFICATION_SOUND_CHANNEL_SET = NOTIFICATION_SOUND_CHANNEL_SET
local DEFAULT_NOTIFICATION_SOUND_KIT = SOUNDKIT and SOUNDKIT.RAID_WARNING or 8959

function ns.refreshScreenFontChoices()
    for index = #SCREEN_FONT_CHOICES, 1, -1 do
        SCREEN_FONT_CHOICES[index] = nil
    end

    local known = {}
    for _, choice in ipairs(SCREEN_FONT_FALLBACKS) do
        table.insert(SCREEN_FONT_CHOICES, choice)
        known[choice.key] = true
    end

    local lsm = sharedMediaLibrary()
    if not (lsm and type(lsm.List) == "function" and type(lsm.Fetch) == "function") then return end

    local ok, names = pcall(lsm.List, lsm, "font")
    if not ok or type(names) ~= "table" then return end
    for _, name in ipairs(names) do
        local fetched, path = pcall(lsm.Fetch, lsm, "font", name, true)
        if fetched and type(name) == "string" and name ~= "" and type(path) == "string" and path ~= "" and not known[name] then
            table.insert(SCREEN_FONT_CHOICES, { key = name, path = path })
            known[name] = true
        end
    end
end

ns.refreshScreenFontChoices()
local DEFAULT_SCREEN_ANCHOR = { point = "CENTER", relativePoint = "CENTER", x = 0, y = 120 }
ns.DEFAULT_SCREEN_COLOR = { r = 1, g = 0.82, b = 0.2, a = 1 }
local locale = GetLocale and GetLocale() or "enUS"
local function L(text)
    local locales = ns.Locales or {}
    local messages = locales[locale] or locales.enUS
    return (messages and messages[text]) or text
end
ns.L = L

local SoundPicker = {}

function SoundPicker.catalog()
    if SoundPicker.cache then return SoundPicker.cache end
    local items, labels, extra, isExtra = {}, {}, {}, {}
    local function add(value, text)
        if labels[value] then return end
        labels[value] = text
        items[#items + 1] = { value = value, text = text }
    end
    items[1] = { text = "Blizzard" }
    for _, kit in ipairs(BLIZZARD_NOTIFICATION_SOUND_CHOICES) do
        add(kit.soundKitID, L(kit.key))
    end
    local clips = ns.AuraSoundFallback and ns.AuraSoundFallback.categorySoundFiles
    if clips then items[#items + 1] = { text = "WoWraVox" } end
    for _, cue in ipairs(NOTIFICATION_CUE_CHOICES) do
        if clips and clips[cue.value] then
            add(NOTIFICATION_MEDIA_PREFIX .. "WoWraVox:" .. cue.value, L(cue.label))
        end
    end
    -- Several Blizzard constants can refer to the same kit.
    local names = {}
    for key, id in pairs(SOUNDKIT or {}) do
        if type(key) == "string" and type(id) == "number" and id > 0 and not labels[id]
            and (not names[id] or key < names[id]) then names[id] = key end
    end
    for id, key in pairs(names) do
        labels[id] = key
        isExtra[id] = true
        extra[#extra + 1] = { text = key, value = id }
    end
    table.sort(extra, function(a, b) return a.text < b.text end)
    SoundPicker.cache = { items = items, labels = labels, extra = extra, isExtra = isExtra }
    return SoundPicker.cache
end

function SoundPicker.label(value)
    local text = SoundPicker.catalog().labels[value]
    if text then return text end
    if type(value) ~= "string" then return tostring(value) end
    local name = value:sub(#NOTIFICATION_MEDIA_PREFIX + 1)
    return name .. (fetchSharedMediaSound(name) and "" or L(" (missing)"))
end

-- Sound packs may register after the options panel was created.
function SoundPicker.choices()
    local items, seen, names = {}, {}, {}
    for i, item in ipairs(SoundPicker.catalog().items) do items[i] = item end
    local library = sharedMediaLibrary()
    if library then
        for _, method in ipairs({ "List", "HashTable" }) do
            local ok, entries = pcall(library[method], library, "sound")
            if ok and type(entries) == "table" then
                for k, v in pairs(entries) do
                    local name = method == "List" and v or k
                    if type(name) == "string" and name:lower() ~= "none" and not seen[name]
                        and fetchSharedMediaSound(name) then
                        seen[name] = true
                        names[#names + 1] = name
                    end
                end
            end
        end
    end
    if #names > 0 then
        table.sort(names, function(a, b) return a:lower() < b:lower() end)
        items[#items + 1] = { text = "SharedMedia" }
        for _, name in ipairs(names) do
            items[#items + 1] = { text = name, value = NOTIFICATION_MEDIA_PREFIX .. name }
        end
    end
    -- Alphabetical below each heading (headings have no value).
    local function key(item) return (item.text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")):lower() end
    local sorted, group = {}, {}
    local function flush()
        table.sort(group, function(a, b) return key(a) < key(b) end)
        for _, item in ipairs(group) do sorted[#sorted + 1] = item end
        group = {}
    end
    for _, item in ipairs(items) do
        if item.value then group[#group + 1] = item else flush(); sorted[#sorted + 1] = item end
    end
    flush()
    return sorted
end

-- A ticked CheckButton answers true or 1 from GetChecked().
function ns.isChecked(value) return value == true or value == 1 end

local function trim(value)
    return (tostring(value or ""):gsub("^%s*(.-)%s*$", "%1"))
end

function ns.Prof.add(name, ms)
    local entry = ns.Prof.ev[name]
    if not entry then
        entry = { calls = 0, total = 0, max = 0 }
        ns.Prof.ev[name] = entry
    end
    entry.calls = entry.calls + 1
    entry.total = entry.total + ms
    if ms > entry.max then entry.max = ms end
end

-- Swapping the OnEvent script keeps the flag-off path free of any per-event cost.
function ns.Prof.setOn(on)
    ns.Prof.on = on
    if ns.eventFrame then ns.eventFrame:SetScript("OnEvent", on and ns.Prof.onEvent or ns.onEvent) end
end

function ns.Prof.onEvent(self, event, ...)
    local started = ns.Prof.clock()
    ns.onEvent(self, event, ...)
    ns.Prof.add(event, ns.Prof.clock() - started)
end

-- Blizzard's C_AddOnProfiler metrics (all times in ms per tick; AllowedWhenUntainted, not secret).
function ns.Prof.metric(name)
    local id = Enum and Enum.AddOnProfilerMetric and Enum.AddOnProfilerMetric[name]
    if id == nil then return nil end
    local ok, value = pcall(C_AddOnProfiler.GetAddOnMetric, addonName, id)
    if ok and type(value) == "number" and not (issecretvalue and issecretvalue(value)) then return value end
    return nil
end

function ns.Prof.show()
    local prof = ns.Prof
    local function fmt(pattern, value) return value and string.format(pattern, value) or "-" end
    local out = {}
    out[#out + 1] = prof.on and L("Per-event timing is ON. Use /wvprof off or /wvprof reset.")
        or L("Per-event timing is OFF. Use /wvprof on, play, then /wvprof.")
    if C_AddOnProfiler and C_AddOnProfiler.GetAddOnMetric then
        out[#out + 1] = L("Blizzard add-on profiler, ms per tick:")
            .. " session " .. fmt("%.3f", prof.metric("SessionAverageTime"))
            .. ", recent " .. fmt("%.3f", prof.metric("RecentAverageTime"))
            .. ", encounter " .. fmt("%.3f", prof.metric("EncounterAverageTime"))
            .. ", peak " .. fmt("%.3f", prof.metric("PeakTime"))
        out[#out + 1] = L("Ticks over 1/5/10/50/100 ms:")
            .. " " .. fmt("%.0f", prof.metric("CountTimeOver1Ms")) .. "/" .. fmt("%.0f", prof.metric("CountTimeOver5Ms"))
            .. "/" .. fmt("%.0f", prof.metric("CountTimeOver10Ms")) .. "/" .. fmt("%.0f", prof.metric("CountTimeOver50Ms"))
            .. "/" .. fmt("%.0f", prof.metric("CountTimeOver100Ms"))
    else
        out[#out + 1] = L("Blizzard add-on profiler unavailable.")
    end
    local cvarOK, scriptProfile = pcall(GetCVar, "scriptProfile")
    if cvarOK and scriptProfile ~= "1" then
        out[#out + 1] = L("scriptProfile is off, so CPU usage reads 0. Enable: /console scriptProfile 1, then /reload.")
    elseif cvarOK then
        local getCPU = GetAddOnCPUUsage or (C_AddOns and C_AddOns.GetAddOnCPUUsage)
        local update = UpdateAddOnCPUUsage or (C_AddOns and C_AddOns.UpdateAddOnCPUUsage)
        if update then pcall(update) end
        local ok, cpu = false, nil
        if getCPU then ok, cpu = pcall(getCPU, addonName) end
        if ok and type(cpu) == "number" then
            out[#out + 1] = string.format(L("Script CPU (scriptProfile): %.1f ms total."), cpu)
        end
    end
    local load = prof.load
    out[#out + 1] = L("Load (ms):") .. " files " .. fmt("%.1f", load.files) .. ", db " .. fmt("%.1f", load.db)
        .. ", options " .. fmt("%.1f", load.options) .. ", refresh " .. fmt("%.1f", load.refresh)
        .. ", watches " .. fmt("%.1f", load.watches) .. ", total " .. fmt("%.1f", load.total)
    out[#out + 1] = L("Login (ms):") .. " PLAYER_ENTERING_WORLD " .. fmt("%.1f", load.pew)
        .. ", deferred sync " .. fmt("%.1f", load.pewSync)
    local rows = {}
    for name, entry in pairs(prof.ev) do rows[#rows + 1] = { name = name, entry = entry } end
    if #rows == 0 then
        out[#out + 1] = L("No per-event data yet.")
    else
        table.sort(rows, function(a, b) return a.entry.total > b.entry.total end)
        out[#out + 1] = L("name  calls  total ms  avg ms  max ms")
        for index = 1, math.min(#rows, 8) do
            local entry = rows[index].entry
            out[#out + 1] = string.format("%s  %d  %.2f  %.3f  %.2f", rows[index].name,
                entry.calls, entry.total, entry.total / entry.calls, entry.max)
        end
    end
    for _, line in ipairs(out) do print(line) end
end

function ns.Prof.Command(message)
    local arg = tostring(message or ""):lower():match("^%s*(%S*)")
    if arg == "on" then
        ns.Prof.setOn(true)
    elseif arg == "off" then
        ns.Prof.setOn(false)
    elseif arg == "reset" then
        wipe(ns.Prof.ev)
        print(L("Profiling counters reset."))
        return
    end
    ns.Prof.show()
end

local function copyIDs(ids)
    local result = {}
    for _, id in ipairs(ids or {}) do
        if type(id) == "number" and id > 0 and id <= 2147483647 and id == math.floor(id) then
            table.insert(result, id)
        end
    end
    return result
end

function ns._Aura.validIntegerID(value)
    local id = tonumber(value)
    return id and id > 0 and id <= 2147483647 and id == math.floor(id) and id or nil
end

local function parseSpellIDs(text)
    text = trim(text)
    if text == "" then return {}, true end
    if text:match("^,") or text:match(",$") or text:find(",,", 1, true) or text:find("[^%d,%s]") then return nil, false end

    local ids, seen = {}, {}
    for token in text:gmatch("[^,]+") do
        token = trim(token)
        if not token:match("^%d+$") then return nil, false end
        local id = tonumber(token)
        if not id or id <= 0 or id > 2147483647 then return nil, false end
        if not seen[id] then
            seen[id] = true
            table.insert(ids, id)
        end
    end
    return ids, true
end

local function getVoices()
    if C_VoiceChat and C_VoiceChat.GetTtsVoices then
        local ok, voices = pcall(C_VoiceChat.GetTtsVoices)
        if ok and type(voices) == "table" then return voices end
    end
    return {}
end

-- Voices carry no language field, only a name like "Microsoft Hedda - German (Germany)" (or the OS language's
-- spelling of it), so the game language is matched against words in that name.
local LOCALE_VOICE_WORDS = {
    deDE = { "german", "deutsch" }, enUS = { "english", "englisch" }, enGB = { "english", "englisch" },
    frFR = { "french", "fran" }, esES = { "spanish", "espa" }, esMX = { "spanish", "espa" },
    itIT = { "italian", "italiano" }, ptBR = { "portuguese", "portugu" }, ruRU = { "russian", "русск" },
    koKR = { "korean", "한국" }, zhCN = { "chinese", "中文" }, zhTW = { "chinese", "中文" },
}

local function voiceMatchesLocale(voice)
    local words = LOCALE_VOICE_WORDS[GetLocale and GetLocale() or "enUS"]
    local name = voice and type(voice.name) == "string" and voice.name:lower()
    if not (words and name) then return false end
    for _, word in ipairs(words) do
        if name:find(word, 1, true) then return true end
    end
    return false
end

-- Spoken's voicepack adds WoW voices to the Windows list; its human is the one that is easy to understand.
function ns.HumanVoice(voices)
    for _, word in ipairs({ "human male", "human female" }) do
        for _, voice in ipairs(voices or getVoices()) do
            local name = type(voice.name) == "string" and voice.name:lower()
            if name and name:find("spoken", 1, true) and name:find(word, 1, true) then return voice end
        end
    end
end

-- A voiceID is only a position in the Windows voice list, so installing voices moves it (that is how rules
-- ended up as a murloc).  Rules remember the voice's name and follow it; a murloc nobody picked becomes human.
function ns.RepairVoices(rules)
    local voices = getVoices()
    local byID, byName = {}, {}
    for _, voice in ipairs(voices) do
        if type(voice.name) == "string" then byID[voice.voiceID], byName[voice.name] = voice, voice end
    end
    local human = ns.HumanVoice(voices)
    for _, rule in ipairs(rules) do
        if type(rule) == "table" then
            local named = byName[rule.voiceName]
            local current = byID[tonumber(rule.voiceID)]
            if named then
                rule.voiceID = named.voiceID
            elseif current then
                if human and current.name:lower():find("murloc", 1, true) then
                    current, rule.voiceID = human, human.voiceID
                end
                -- A picked voice that is uninstalled for now keeps its name.
                rule.voiceName = rule.voiceName or current.name
            end
        end
    end
end

function ns.RepairAllVoices()
    if not (ns.Profiles and ns.Profiles.ForEachProfileData) then return end
    ns.Profiles.ForEachProfileData(function(data)
        for _, category in ipairs({ "auras", "items", "skills" }) do
            if type(data[category]) == "table" then ns.RepairVoices(data[category]) end
        end
    end)
end

-- English: Spoken's human, else Mark. Otherwise keep the system default when it fits the client language.
local function localeVoiceID()
    local voices = getVoices()
    local locale = GetLocale and GetLocale() or "enUS"
    if locale == "enUS" or locale == "enGB" then
        local human = ns.HumanVoice(voices)
        if human then return human.voiceID end
        for _, voice in ipairs(voices) do
            if type(voice.voiceID) == "number" and type(voice.name) == "string"
                and voice.name:lower():find("%f[%a]microsoft mark%f[%A]") then
                return voice.voiceID
            end
        end
    end
    local default
    if C_TTSSettings and C_TTSSettings.GetVoiceOptionID and Enum and Enum.TtsVoiceType then
        local ok, voiceID = pcall(C_TTSSettings.GetVoiceOptionID, Enum.TtsVoiceType.Standard)
        if ok and type(voiceID) == "number" then default = voiceID end
    end
    for _, voice in ipairs(voices) do
        if voice.voiceID == default and voiceMatchesLocale(voice) then return default end
    end
    for _, voice in ipairs(voices) do
        if voiceMatchesLocale(voice) then return voice.voiceID end
    end
    return nil
end

-- Once per game language: rules whose voice speaks another language move to a voice that fits the client.
function ns.MatchVoicesToLocale(rules)
    local store = type(WoWraVoxProfilesDB) == "table" and WoWraVoxProfilesDB or nil
    if not store or store.voiceLocale == GetLocale() then return false end
    local target = localeVoiceID()
    if not target then return false end
    local byID = {}
    for _, voice in ipairs(getVoices()) do byID[voice.voiceID] = voice end
    for _, rule in ipairs(rules) do
        if type(rule) == "table" then
            local current = byID[tonumber(rule.voiceID)]
            if not current or not voiceMatchesLocale(current) then rule.voiceID = target end
        end
    end
    return true
end

local function getDefaultVoiceID()
    local fitting = localeVoiceID()
    if fitting then return fitting end
    if C_TTSSettings and C_TTSSettings.GetVoiceOptionID and Enum and Enum.TtsVoiceType then
        local ok, voiceID = pcall(C_TTSSettings.GetVoiceOptionID, Enum.TtsVoiceType.Standard)
        if ok and type(voiceID) == "number" then return voiceID end
    end
    local voices = getVoices()
    return voices[1] and voices[1].voiceID or 0
end

ns.ANCHOR_POINTS = { TOPLEFT = true, TOP = true, TOPRIGHT = true, LEFT = true, CENTER = true,
    RIGHT = true, BOTTOMLEFT = true, BOTTOM = true, BOTTOMRIGHT = true }
function ns.copyScreenAnchor(anchor)
    anchor = type(anchor) == "table" and anchor or DEFAULT_SCREEN_ANCHOR
    return {
        point = ns.ANCHOR_POINTS[anchor.point] and anchor.point or DEFAULT_SCREEN_ANCHOR.point,
        relativePoint = ns.ANCHOR_POINTS[anchor.relativePoint] and anchor.relativePoint or DEFAULT_SCREEN_ANCHOR.relativePoint,
        x = math.max(-10000, math.min(10000, tonumber(anchor.x) or DEFAULT_SCREEN_ANCHOR.x)),
        y = math.max(-10000, math.min(10000, tonumber(anchor.y) or DEFAULT_SCREEN_ANCHOR.y)),
    }
end

function ns.copyScreenColor(color, fallback)
    fallback = fallback or ns.DEFAULT_SCREEN_COLOR
    color = type(color) == "table" and color or fallback
    return {
        r = math.max(0, math.min(1, tonumber(color.r) or fallback.r)),
        g = math.max(0, math.min(1, tonumber(color.g) or fallback.g)),
        b = math.max(0, math.min(1, tonumber(color.b) or fallback.b)),
        a = math.max(0, math.min(1, tonumber(color.a) or fallback.a)),
    }
end

ns.screenGlowControls = {
    { key = "width", label = "Glow width", min = 0, max = 96, default = 38, unit = " px" },
    { key = "height", label = "Glow height", min = 0, max = 72, default = 28, unit = " px" },
    { key = "brightness", label = "Glow brightness", min = 10, max = 100, default = 86, unit = "%" },
}

function ns.normalizeScreenGlow(raw)
    raw = type(raw) == "table" and raw or {}
    local glow = { color = ns.copyScreenColor(raw.color, { r = 1, g = 0.57, b = 0.19, a = 1 }) }
    for _, control in ipairs(ns.screenGlowControls) do
        local value = tonumber(raw[control.key])
        if not value or value ~= value then value = control.default end
        glow[control.key] = math.max(control.min, math.min(control.max, math.floor(value + 0.5)))
    end
    return glow
end

ns._ScreenIcon = ns._ScreenIcon or {}
function ns._ScreenIcon.isValid(value)
    if type(issecretvalue) == "function" then
        local ok, secret = pcall(issecretvalue, value)
        if not ok or secret then return false end
    end
    if type(value) == "number" then
        return value > 0 and value == math.floor(value) and value == value
            and value ~= math.huge and value ~= -math.huge
    end
    return type(value) == "string" and value ~= "" and #value <= 256 and not value:find("[%c|]")
end

function ns.newScreenProfile(enabled, text)
    return {
        enabled = enabled == true,
        text = type(text) == "string" and text or "",
        iconEnabled = false,
        iconMode = "spell",
        font = SCREEN_FONT_CHOICES[1].key,
        size = 32,
        style = "SOFT_SHADOW",
        animation = "popGlow",
        glow = ns.normalizeScreenGlow(),
        color = ns.copyScreenColor(),
        anchor = ns.copyScreenAnchor(),
    }
end

function ns.newAuraRule()
    return {
        name = L("New aura group"),
        spellIDs = {},
        enabled = true,
        alertCategory = "none",
        expireCategory = "none",
        applyEnabled = false,
        applyMessage = "",
        applySoundEnabled = false,
        applySoundKitID = DEFAULT_NOTIFICATION_SOUND_KIT,
        applySoundChannel = "Master",
        stackThresholdEnabled = false,
        stackThreshold = 3,
        stacksReachedEnabled = false,
        stacksReachedMessage = "",
        stacksReachedSoundEnabled = false,
        stacksReachedSoundKitID = DEFAULT_NOTIFICATION_SOUND_KIT,
        stacksReachedSoundChannel = "Master",
        expireEnabled = false,
        expireMessage = "",
        expireSoundEnabled = false,
        expireSoundKitID = DEFAULT_NOTIFICATION_SOUND_KIT,
        expireSoundChannel = "Master",
        beforeExpireEnabled = false,
        beforeExpirePercent = 5,
        beforeExpireMessage = "",
        beforeExpireSoundEnabled = false,
        beforeExpireSoundKitID = DEFAULT_NOTIFICATION_SOUND_KIT,
        beforeExpireSoundChannel = "Master",
        screenProfiles = {
            apply = ns.newScreenProfile(false, ""),
            expire = ns.newScreenProfile(false, ""),
            beforeExpire = ns.newScreenProfile(false, ""),
            stacksReached = ns.newScreenProfile(false, ""),
        },
        voiceID = getDefaultVoiceID(),
        volume = 100,
        speechSpeed = 130,
    }
end

local function newItemRule(itemID, name, icon, slotID)
    return {
        members = { { itemID = itemID, slotID = slotID } },
        name = name or ("Item " .. tostring(itemID or "")),
        icon = icon,
        enabled = true,
        alertCategory = "none",
        readyEnabled = true,
        message = (name or "Item") .. " " .. L("ready"),
        screenProfiles = { ready = ns.newScreenProfile(false, "") },
        voiceID = getDefaultVoiceID(),
        volume = 100,
        speechSpeed = 130,
        readySoundEnabled = false,
        readySoundKitID = DEFAULT_NOTIFICATION_SOUND_KIT,
        readySoundChannel = "Master",
    }
end

local function newSkillRule(spellID, name, icon)
    local ruleName = name or ("Spell " .. tostring(spellID or ""))
    return {
        spellID = tonumber(spellID) or 0,
        name = ruleName,
        icon = icon,
        enabled = true,
        alertCategory = "none",
        triggerType = "cooldown",
        readyEnabled = true,
        message = (name or "Spell") .. " " .. L("ready"),
        screenProfiles = { ready = ns.newScreenProfile(false, "") },
        voiceID = getDefaultVoiceID(),
        volume = 100,
        speechSpeed = 130,
        readySoundEnabled = false,
        readySoundKitID = DEFAULT_NOTIFICATION_SOUND_KIT,
        readySoundChannel = "Master",
    }
end

local function copyDefault(value)
    if type(value) ~= "table" then return value end
    local result = {}
    for key, child in pairs(value) do result[key] = copyDefault(child) end
    return result
end

function ns.CreateStarterDatabase()
    local defaults = ns.Defaults or {}
    local items = copyDefault(defaults.items or {})
    for _, rule in ipairs(items) do
        local slotID = rule.members and rule.members[1] and rule.members[1].slotID
        if slotID then
            rule.name = ns.slotName(slotID)
            rule.message = ns.slotDefaultMessage(slotID)
        end
    end
    return {
        version = DB_VERSION,
        starterPresetVersion = tonumber(defaults.version) or 1,
        auras = copyDefault(defaults.auras or {}),
        items = items,
        skills = {},
    }
end

function ns.getScreenFontChoiceByKey(key)
    for _, choice in ipairs(SCREEN_FONT_CHOICES) do
        if choice.key == key then return choice end
    end
    return SCREEN_FONT_CHOICES[1]
end

function ns.getScreenStyleChoice(key)
    for _, choice in ipairs(SCREEN_STYLE_CHOICES) do
        if choice.key == key then return choice end
    end
    return SCREEN_STYLE_CHOICES[2]
end

function ns.getScreenSizeValue(value)
    value = tonumber(value)
    for _, size in ipairs(SCREEN_SIZE_CHOICES) do
        if size == value then return size end
    end
    return 32
end

ns.screenAnimationChoices = {
    { key = "popGlow", label = "Pop & Glow", duration = 0.18, displayTime = 4 },
    { key = "pop", label = "Pop", duration = 0.18 },
    { key = "rise", label = "Rise in", duration = 0.20 },
    { key = "fade", label = "Fade in", duration = 0.18 },
    { key = "none", label = "No animation" },
}

function ns.getScreenAnimationChoice(key)
    for _, choice in ipairs(ns.screenAnimationChoices) do
        if choice.key == key then return choice end
    end
    return ns.screenAnimationChoices[1]
end

function ns.normalizeScreenProfile(raw, fallbackEnabled, fallbackText, settings)
    local profile = type(raw) == "table" and raw or {}
    settings = type(settings) == "table" and settings or (type(WoWraVoxDB) == "table" and WoWraVoxDB.settings) or {}
    if profile.enabled == nil then profile.enabled = fallbackEnabled == true end
    profile.enabled = profile.enabled == true
    if type(profile.text) ~= "string" then profile.text = type(fallbackText) == "string" and fallbackText or "" end
    profile.iconEnabled = profile.iconEnabled == true
    profile.iconMode = profile.iconMode == "fixed" and "fixed" or "spell"
    if not ns._ScreenIcon.isValid(profile.iconTexture) then profile.iconTexture = nil end
    if profile.iconMode == "fixed" and not profile.iconTexture then profile.iconMode = "spell" end
    profile.font = ns.getScreenFontChoiceByKey(profile.font or settings.screenFont).key
    profile.size = ns.getScreenSizeValue(profile.size or settings.screenSize)
    profile.style = ns.getScreenStyleChoice(profile.style).key
    profile.animation = ns.getScreenAnimationChoice(profile.animation).key
    profile.glow = ns.normalizeScreenGlow(profile.glow)
    profile.color = ns.copyScreenColor(profile.color)
    profile.anchor = ns.copyScreenAnchor(profile.anchor or settings.screenAnchor)
    return profile
end

function ns.ensureRuleID(rule, usedIDs, nextID)
    local id = type(rule.id) == "string" and trim(rule.id) or ""
    if id == "" or usedIDs[id] then
        repeat
            nextID = nextID + 1
            id = "rule-" .. tostring(nextID)
        until not usedIDs[id]
        rule.id = id
    else
        local numericID = tonumber(id:match("^rule%-(%d+)$"))
        if numericID and numericID > nextID then nextID = numericID end
    end
    usedIDs[id] = true
    return nextID
end

function ns.normalizeRuleScreenProfiles(rule, category, settings)
    rule.screenProfiles = type(rule.screenProfiles) == "table" and rule.screenProfiles or {}
    if category == "auras" then
        rule.screenProfiles.apply = ns.normalizeScreenProfile(
            rule.screenProfiles.apply, rule.applyScreenEnabled, rule.applyScreenText, settings)
        rule.screenProfiles.expire = ns.normalizeScreenProfile(
            rule.screenProfiles.expire, rule.expireScreenEnabled, rule.expireScreenText, settings)
        rule.screenProfiles.beforeExpire = ns.normalizeScreenProfile(
            rule.screenProfiles.beforeExpire, rule.beforeExpireScreenEnabled, rule.beforeExpireScreenText, settings)
        rule.screenProfiles.stacksReached = ns.normalizeScreenProfile(
            rule.screenProfiles.stacksReached, rule.stacksReachedScreenEnabled, rule.stacksReachedScreenText, settings)
        rule.applyScreenEnabled = nil
        rule.applyScreenText = nil
        rule.expireScreenEnabled = nil
        rule.expireScreenText = nil
        rule.beforeExpireScreenEnabled = nil
        rule.beforeExpireScreenText = nil
        rule.stacksReachedScreenEnabled = nil
        rule.stacksReachedScreenText = nil
        rule.stacksReachedScreenIconEnabled = nil
    else
        rule.screenProfiles.ready = ns.normalizeScreenProfile(
            rule.screenProfiles.ready, rule.screenEnabled, rule.screenText, settings)
        rule.screenProfiles.used = ns.normalizeScreenProfile(rule.screenProfiles.used, false, "", settings)
        rule.screenEnabled = nil
        rule.screenText = nil
    end
    -- Intermediate timeline markers (m1, m2, ...) keep their own screen profile under their key.
    for key, profile in pairs(rule.screenProfiles) do
        if type(key) == "string" and key:match("^m%d+$") then
            rule.screenProfiles[key] = ns.normalizeScreenProfile(profile, false, "", settings)
        end
    end
end

-- "Goes on Cooldown" and "Comes off Cooldown" became one "cooldown" trigger with two ends: Start (used) and Ready.
-- A former "Goes on Cooldown" rule moves its ready output to the Start end. Idempotent.
function ns.migrateCooldownTrigger(rule)
    if rule.triggerType == "onCooldown" then
        rule.usedEnabled = rule.readyEnabled ~= false
        rule.usedMessage = type(rule.message) == "string" and rule.message or ""
        for _, suffix in ipairs({ "SoundEnabled", "SoundMediaName", "SoundKitID", "SoundChannel" }) do
            rule["used" .. suffix] = rule["ready" .. suffix]
        end
        rule.screenProfiles = type(rule.screenProfiles) == "table" and rule.screenProfiles or {}
        rule.screenProfiles.used = rule.screenProfiles.ready or ns.newScreenProfile(rule.screenEnabled == true, rule.screenText or "")
        rule.screenProfiles.ready = nil
        rule.readyEnabled, rule.message, rule.readySoundEnabled = false, "", false
        rule.screenEnabled, rule.screenText = false, ""
    end
    if rule.triggerType == "onCooldown" or rule.triggerType == "offCooldown" then rule.triggerType = "cooldown" end
end

function ns.normalizeNotificationSettings(rule, category)
    if category == "auras" and ns.SealEcho and ns.SealEcho.MigrateRule then ns.SealEcho.MigrateRule(rule) end
    rule.alertCategory = NOTIFICATION_CUE_ALIASES[rule.alertCategory] or "none"
    if category == "auras" then rule.expireCategory = NOTIFICATION_CUE_ALIASES[rule.expireCategory] or "none" end
    local soundEvents = category == "auras" and { "apply", "expire", "beforeExpire", "stacksReached" } or { "ready", "used" }
    for _, eventKey in ipairs(soundEvents) do
        local mediaField = eventKey .. "SoundMediaName"
        local mediaName = rule[mediaField]
        rule[mediaField] = type(mediaName) == "string" and trim(mediaName) ~= "" and trim(mediaName) or nil
    end
    if category == "auras" then
        rule.stackThresholdEnabled = rule.stackThresholdEnabled == true
        rule.stackThreshold = ns._Aura.stackThreshold(rule)
        rule.stacksReachedEnabled = rule.stacksReachedEnabled == true
        rule.stacksReachedMessage = type(rule.stacksReachedMessage) == "string" and rule.stacksReachedMessage or ""
        rule.stacksReachedSoundEnabled = rule.stacksReachedSoundEnabled == true
        rule.stacksReachedSoundKitID = tonumber(rule.stacksReachedSoundKitID) or DEFAULT_NOTIFICATION_SOUND_KIT
        rule.stacksReachedSoundChannel = NOTIFICATION_SOUND_CHANNEL_SET[rule.stacksReachedSoundChannel]
            and rule.stacksReachedSoundChannel or "Master"
        rule.beforeExpireEnabled = rule.beforeExpireEnabled == true
        local warningPercent = tonumber(rule.beforeExpirePercent)
        if warningPercent ~= nil then
            rule.beforeExpirePercent = math.max(0, math.min(100, math.floor(warningPercent + 0.5)))
            rule.beforeExpireSeconds = nil
        elseif tonumber(rule.beforeExpireSeconds) ~= nil then
            rule.beforeExpirePercent = nil
            rule.beforeExpireSeconds = math.max(1, math.min(60,
                math.floor(tonumber(rule.beforeExpireSeconds) + 0.5)))
        else
            rule.beforeExpirePercent = 5
            rule.beforeExpireSeconds = nil
        end
        rule.beforeExpireMessage = type(rule.beforeExpireMessage) == "string" and rule.beforeExpireMessage or ""
        rule.beforeExpireSoundEnabled = rule.beforeExpireSoundEnabled == true
        rule.beforeExpireSoundKitID = tonumber(rule.beforeExpireSoundKitID) or DEFAULT_NOTIFICATION_SOUND_KIT
        rule.beforeExpireSoundChannel = NOTIFICATION_SOUND_CHANNEL_SET[rule.beforeExpireSoundChannel]
            and rule.beforeExpireSoundChannel or "Master"
    end
    if category ~= "auras" then
        rule.readyEnabled = rule.readyEnabled ~= false
        rule.readySoundEnabled = rule.readySoundEnabled == true
        rule.readySoundKitID = tonumber(rule.readySoundKitID) or DEFAULT_NOTIFICATION_SOUND_KIT
        rule.readySoundChannel = NOTIFICATION_SOUND_CHANNEL_SET[rule.readySoundChannel] and rule.readySoundChannel or "Master"
        -- Start of the cooldown (timeline 0 %): off unless switched on.
        rule.usedEnabled = rule.usedEnabled == true
        rule.usedMessage = type(rule.usedMessage) == "string" and rule.usedMessage or ""
        rule.usedSoundEnabled = rule.usedSoundEnabled == true
        rule.usedSoundKitID = tonumber(rule.usedSoundKitID) or DEFAULT_NOTIFICATION_SOUND_KIT
        rule.usedSoundChannel = NOTIFICATION_SOUND_CHANNEL_SET[rule.usedSoundChannel] and rule.usedSoundChannel or "Master"
    end
    -- Spell ranks (SpellRanks.lua): on by default in WoW Forever, where spells come in ranks.
    if category == "skills" then
        if rule.allRanks == nil then rule.allRanks = ns.isForever == true end
        rule.allRanks = rule.allRanks == true
    elseif category == "auras" then
        -- Per trigger: rankIDs[id] = true counts every rank of that spell. Missing entries take the flavor default
        -- (on in WoW Forever); an explicit false stays off. A former rule-wide allRanks seeds the entries once.
        local old = rule.allRanks
        rule.allRanks = nil
        local ranks = type(rule.rankIDs) == "table" and rule.rankIDs or {}
        local clean = {}
        for _, id in ipairs(rule.spellIDs or {}) do
            local flag = ranks[id]
            if flag == nil then
                if old ~= nil then flag = old == true else flag = ns.isForever == true end
            end
            clean[id] = flag == true
        end
        rule.rankIDs = clean
    end
    -- Timeline markers (Markers.lua). Their output fields stay flat on the rule under the marker key.
    if ns.Markers then
        ns.Markers.Normalize(rule, category)
        local hasBeforeExpire = false
        for _, marker in ipairs(rule.markers) do
            local key = marker.key
            if key == "beforeExpire" then
                hasBeforeExpire = true
                -- Keep the old percent fields in step with the marker (older saves and shared groups read them).
                rule.beforeExpireEnabled = true
                if marker.anchor == "end" and marker.offset then
                    rule.beforeExpirePercent, rule.beforeExpireSeconds = nil, math.max(1, math.min(60, math.floor(marker.offset + 0.5)))
                else
                    rule.beforeExpirePercent, rule.beforeExpireSeconds = math.max(0, math.min(100, math.floor(100 - marker.at + 0.5))), nil
                end
            elseif key:match("^m%d+$") then
                rule[key .. "Enabled"] = rule[key .. "Enabled"] == true
                rule[key .. "Message"] = type(rule[key .. "Message"]) == "string" and rule[key .. "Message"] or ""
                rule[key .. "SoundEnabled"] = rule[key .. "SoundEnabled"] == true
                local mediaName = rule[key .. "SoundMediaName"]
                rule[key .. "SoundMediaName"] = type(mediaName) == "string" and trim(mediaName) ~= "" and trim(mediaName) or nil
                rule[key .. "SoundKitID"] = tonumber(rule[key .. "SoundKitID"]) or DEFAULT_NOTIFICATION_SOUND_KIT
                rule[key .. "SoundChannel"] = NOTIFICATION_SOUND_CHANNEL_SET[rule[key .. "SoundChannel"]]
                    and rule[key .. "SoundChannel"] or "Master"
                rule[key .. "Category"] = NOTIFICATION_CUE_ALIASES[rule[key .. "Category"]] or "none"
            end
        end
        if category == "auras" and not hasBeforeExpire then rule.beforeExpireEnabled = false end
    end
end

-- Foreign-target announcements and the combat cast map were removed; silently drop their old saved fields.
-- Equipment slot IDs are integers 1..19; anything else (including a missing slot) means "track the item".
function ns.normalizeSlotID(value)
    local slotID = tonumber(value)
    if slotID and slotID >= 1 and slotID <= 19 and slotID == math.floor(slotID) then return slotID end
    return nil
end

-- An item rule watches a list of members: { itemID = n } (one fixed item) or { slotID = n, itemID = last
-- seen item } (whatever sits in that slot). Older saves kept one itemID/slotID pair on the rule itself;
-- it becomes the first member and the rule fields are dropped, so loading twice changes nothing more.
-- The unfilled starter trinket rule keeps an empty list until the picker fills it.
-- Key strings are cached per slot and per item ID: a scan asks for them several times per member, and the
-- concatenation would allocate each time. The cache only ever holds the same strings the concatenation gave.
ns.slotKeys, ns.itemKeys = {}, {}
function ns.memberKey(member)
    local slotID = member.slotID
    if slotID then
        local key = ns.slotKeys[slotID]
        if not key then key = "s" .. slotID; ns.slotKeys[slotID] = key end
        return key
    end
    local itemID = member.itemID
    if itemID == nil then return "i" .. tostring(itemID) end
    local key = ns.itemKeys[itemID]
    if not key then key = "i" .. tostring(itemID); ns.itemKeys[itemID] = key end
    return key
end

-- Shared empty list for rules without a members table. Read only: every writer (addItemMember, normalize)
-- creates rule.members first, and removeItemMember returns before touching the list when it is missing.
ns.noMembers = {}
function ns.itemMembers(rule)
    if type(rule.members) == "table" then return rule.members end
    return ns.noMembers
end

function ns.firstItemID(rule)
    local first = ns.itemMembers(rule)[1]
    return first and first.itemID or nil
end

-- The unfilled starter trinket rule: no member yet, the picker fills it.
function ns.isEmptyStarter(rule)
    return rule.starter == "trinket" and #ns.itemMembers(rule) == 0
end

function ns.normalizeItemRule(rule)
    if type(rule.members) ~= "table" then
        rule.members = {}
        if ns.normalizeSlotID(rule.slotID) or (tonumber(rule.itemID) or 0) > 0 then
            rule.members[1] = { itemID = rule.itemID, slotID = rule.slotID }
        end
    end
    rule.itemID, rule.slotID = nil, nil
    local members, seen = rule.members, {}
    for index = #members, 1, -1 do
        local member = members[index]
        local slotID = type(member) == "table" and ns.normalizeSlotID(member.slotID) or nil
        local itemID = type(member) == "table" and tonumber(member.itemID) or nil
        if itemID and itemID <= 0 then itemID = nil end
        if slotID or itemID then
            member.slotID, member.itemID = slotID, itemID
        else
            table.remove(members, index)
        end
    end
    for index = 1, #members do
        local key = ns.memberKey(members[index])
        if seen[key] then members[index] = false end
        seen[key] = true
    end
    for index = #members, 1, -1 do
        if members[index] == false then table.remove(members, index) end
    end
end

-- Built-in presets (Defaults.lua, builtin = true), currently the Bloodlust rule: always present, cannot be
-- deleted, and their default triggers cannot be removed.  Everything else (texts, voice, on/off) stays editable.
-- Idempotent: runs on every load for every profile.
function ns.ensureBuiltinRules(rules)
    if type(rules) ~= "table" then return end
    if ns.isForever then
        -- Forever ships no built-in aura rules (Defaults.lua); drop the Bloodlust rule an older copy or profile created.
        for index = #rules, 1, -1 do
            local rule = rules[index]
            if type(rule) == "table" and rule.builtin and rule.presetID == "heroism-bloodlust" then table.remove(rules, index) end
        end
    end
    for _, preset in ipairs(ns.Defaults and ns.Defaults.auras or {}) do
        if preset.builtin and preset.presetID then
            local found
            for _, rule in ipairs(rules) do
                if type(rule) == "table" and rule.presetID == preset.presetID then found = rule; break end
            end
            if not found then
                found = copyDefault(preset)
                found.id = "builtin-" .. preset.presetID
                table.insert(rules, found)
            end
            found.builtin = true
            found.oneEffect = preset.oneEffect == true
            -- The fallback cue is switched on once for rules created before it was part of the preset.
            if not found.builtinCategorySet then
                found.builtinCategorySet = true
                if preset.alertCategory and (found.alertCategory == nil or found.alertCategory == "none") then
                    found.alertCategory = preset.alertCategory
                end
            end
            found.spellIDs = type(found.spellIDs) == "table" and found.spellIDs or {}
            local have = {}
            for _, id in ipairs(found.spellIDs) do have[id] = true end
            for _, id in ipairs(preset.spellIDs or {}) do
                if not have[id] then table.insert(found.spellIDs, id) end
            end
        end
    end
end

-- True when spellID is a trigger the built-in rule must keep.
function ns.isBuiltinTrigger(rule, spellID)
    if not (rule and rule.builtin) then return false end
    for _, preset in ipairs(ns.Defaults and ns.Defaults.auras or {}) do
        if preset.presetID == rule.presetID then
            for _, id in ipairs(preset.spellIDs or {}) do
                if id == spellID then return true end
            end
        end
    end
    return false
end

function ns.registerNewRule(rule, category)
    local usedIDs = {}
    for _, rules in ipairs({ WoWraVoxDB.auras, WoWraVoxDB.items, WoWraVoxDB.skills }) do
        for _, existing in ipairs(rules or {}) do usedIDs[existing.id] = true end
    end
    local nextRuleID = ns.ensureRuleID(rule, usedIDs, tonumber(WoWraVoxDB.nextRuleID) or 0)
    WoWraVoxDB.nextRuleID = nextRuleID
    ns.normalizeRuleScreenProfiles(rule, category, WoWraVoxDB.settings)
    ns.normalizeNotificationSettings(rule, category)
end

function ns.migrateRemovedDefensiveDefaults(source)
    local defaults = ns.Defaults
    if not (defaults and type(defaults.migrateRemovedDefensives) == "function") then return 0 end
    return defaults.migrateRemovedDefensives(source)
end

local function validStoredSpellID(value)
    if type(value) ~= "number" or value <= 0 or value ~= math.floor(value) then return false end
    if value ~= value or value == math.huge or value == -math.huge then return false end
    if issecretvalue then
        local ok, secret = pcall(issecretvalue, value)
        return ok and not secret
    end
    return true
end

local function normalizeAuraTrackerData(data)
    if type(data) ~= "table" then return end
    local tracker = type(data.auraTracker) == "table" and data.auraTracker or {}
    tracker.sealNameFilter = type(tracker.sealNameFilter) == "string" and tracker.sealNameFilter or nil

    local families = type(tracker.families) == "table" and tracker.families or {}
    local source = families.seals
    if type(source) == "table" then
        local seals = {
            spells = {},
            excludedSpellIDs = {},
            ruleID = type(source.ruleID) == "string" and source.ruleID or nil,
        }
        for _, row in ipairs(type(source.spells) == "table" and source.spells or {}) do
            if type(row) == "table" and validStoredSpellID(row.spellID) then
                local castID = validStoredSpellID(row.castID) and row.castID or row.spellID
                local auraID = validStoredSpellID(row.auraID) and row.auraID or nil
                local evidence = type(row.mappingEvidence) == "table" and row.mappingEvidence or nil
                local verified = row.mappingVerified == true and auraID ~= nil and evidence ~= nil
                    and (evidence.source == "cdm" or evidence.source == "learning")
                    and evidence.confirmed == true and evidence.castID == castID and evidence.auraID == auraID
                table.insert(seals.spells, {
                    spellID = row.spellID,
                    name = type(row.name) == "string" and row.name or "",
                    castID = castID,
                    auraID = verified and auraID or nil,
                    mappingVerified = verified,
                    mappingEvidence = verified and { source = evidence.source, confirmed = true,
                        castID = castID, auraID = auraID } or nil,
                })
            end
        end
        for id, excluded in pairs(type(source.excludedSpellIDs) == "table" and source.excludedSpellIDs or {}) do
            local spellID = tonumber(id)
            if validStoredSpellID(spellID) and excluded == true then seals.excludedSpellIDs[spellID] = true end
        end
        families.seals = #seals.spells > 0 and seals or nil
    else
        families.seals = nil
    end
    tracker.families = families
    data.auraTracker = tracker
end

local function initializeDatabase()
    if type(WoWraVoxDB) ~= "table" then WoWraVoxDB = ns.CreateStarterDatabase() end

    if WoWraVoxDB.version ~= DB_VERSION
        or type(WoWraVoxDB.auras) ~= "table"
        or type(WoWraVoxDB.items) ~= "table" then
        print("|cffff4040WoWraVox:|r " .. L("Saved configuration not recognized; add-on paused."))
        return false
    end

    WoWraVoxDB.settings = type(WoWraVoxDB.settings) == "table" and WoWraVoxDB.settings or {}
    local settings = WoWraVoxDB.settings
    settings.tooltipIDs = settings.tooltipIDs ~= false
    settings.estimatedAuraWarnings = settings.estimatedAuraWarnings ~= false
    settings.duckGameSounds = settings.duckGameSounds == true
    settings.duckPercent = math.max(5, math.min(90, math.floor((tonumber(settings.duckPercent) or 50) / 5 + 0.5) * 5))
    settings.duckLead = math.max(-0.2, math.min(0, math.floor((tonumber(settings.duckLead) or 0) * 20 + 0.5) / 20))
    local validFont = false
    for _, choice in ipairs(SCREEN_FONT_CHOICES) do
        if settings.screenFont == choice.key then validFont = true; break end
    end
    if not validFont then settings.screenFont = SCREEN_FONT_CHOICES[1].key end
    settings.screenSize = ns.getScreenSizeValue(settings.screenSize)
    settings.screenAnchor = ns.copyScreenAnchor(settings.screenAnchor)
    normalizeAuraTrackerData(WoWraVoxDB)
    WoWraVoxDB.skills = type(WoWraVoxDB.skills) == "table" and WoWraVoxDB.skills or {}
    for _, category in ipairs({ "auras", "items", "skills" }) do
        local rules = WoWraVoxDB[category]
        for index = #rules, 1, -1 do
            if type(rules[index]) ~= "table" then table.remove(rules, index) end
        end
    end
    local usedRuleIDs = {}
    local nextRuleID = tonumber(WoWraVoxDB.nextRuleID) or 0

    ns.migrateRemovedDefensiveDefaults(WoWraVoxDB)
    ns.ensureBuiltinRules(WoWraVoxDB.auras)
    for _, rule in ipairs(WoWraVoxDB.auras) do
        nextRuleID = ns.ensureRuleID(rule, usedRuleIDs, nextRuleID)
        ns.Profiles.NormalizeRuleSpecializations(rule)
        rule.name = type(rule.name) == "string" and rule.name or "Aura"
        rule.spellIDs = copyIDs(rule.spellIDs or (rule.spellID and { tonumber(rule.spellID) } or {}))
        rule.enabled = rule.enabled ~= false
        rule.applyEnabled = rule.applyEnabled == true
        rule.applyMessage = type(rule.applyMessage) == "string" and rule.applyMessage or ""
        rule.oneEffect = rule.oneEffect == true
        ns._Aura.normalizeCastMap(rule)
        ns._Aura.normalizeCategoryMap(rule)
        rule.applySoundEnabled = rule.applySoundEnabled == true
        rule.applySoundKitID = tonumber(rule.applySoundKitID) or DEFAULT_NOTIFICATION_SOUND_KIT
        rule.applySoundChannel = NOTIFICATION_SOUND_CHANNEL_SET[rule.applySoundChannel] and rule.applySoundChannel or "Master"
        rule.applyScreenEnabled = rule.applyScreenEnabled == true
        rule.applyScreenText = type(rule.applyScreenText) == "string" and rule.applyScreenText or ""
        rule.expireEnabled = rule.expireEnabled == true
        rule.expireMessage = type(rule.expireMessage) == "string" and rule.expireMessage or ""
        rule.expireSoundEnabled = rule.expireSoundEnabled == true
        rule.expireSoundKitID = tonumber(rule.expireSoundKitID) or DEFAULT_NOTIFICATION_SOUND_KIT
        rule.expireSoundChannel = NOTIFICATION_SOUND_CHANNEL_SET[rule.expireSoundChannel] and rule.expireSoundChannel or "Master"
        rule.expireScreenEnabled = rule.expireScreenEnabled == true
        rule.expireScreenText = type(rule.expireScreenText) == "string" and rule.expireScreenText or ""
        rule.voiceID = tonumber(rule.voiceID) or getDefaultVoiceID()
        rule.volume = math.max(0, math.min(100, tonumber(rule.volume) or 100))
        rule.speechSpeed = math.max(100, math.min(200, 100 + math.floor(((tonumber(rule.speechSpeed) or 130) - 100) / 10 + 0.5) * 10))
        ns.normalizeNotificationSettings(rule, "auras")
        ns.normalizeRuleScreenProfiles(rule, "auras", settings)
    end

    for _, rule in ipairs(WoWraVoxDB.items) do
        nextRuleID = ns.ensureRuleID(rule, usedRuleIDs, nextRuleID)
        ns.Profiles.NormalizeRuleSpecializations(rule)
        ns.normalizeItemRule(rule)
        rule.name = type(rule.name) == "string" and rule.name or ("Item " .. tostring(ns.firstItemID(rule) or 0))
        rule.message = type(rule.message) == "string" and rule.message or ""
        rule.enabled = rule.enabled ~= false
        rule.screenEnabled = rule.screenEnabled == true
        rule.screenText = type(rule.screenText) == "string" and rule.screenText or ""
        rule.voiceID = tonumber(rule.voiceID) or getDefaultVoiceID()
        rule.volume = math.max(0, math.min(100, tonumber(rule.volume) or 100))
        rule.speechSpeed = math.max(100, math.min(200, 100 + math.floor(((tonumber(rule.speechSpeed) or 130) - 100) / 10 + 0.5) * 10))
        ns.normalizeNotificationSettings(rule, "items")
        ns.normalizeRuleScreenProfiles(rule, "items", settings)
    end

    for _, rule in ipairs(WoWraVoxDB.skills) do
        nextRuleID = ns.ensureRuleID(rule, usedRuleIDs, nextRuleID)
        ns.Profiles.NormalizeRuleSpecializations(rule)
        rule.spellID = tonumber(rule.spellID) or 0
        rule.name = type(rule.name) == "string" and rule.name or ("Spell " .. tostring(rule.spellID))
        ns.migrateCooldownTrigger(rule)
        ns.SkillTracking.NormalizeRule(rule)
        rule.message = type(rule.message) == "string" and rule.message or ""
        rule.enabled = rule.enabled ~= false
        rule.screenEnabled = rule.screenEnabled == true
        rule.screenText = type(rule.screenText) == "string" and rule.screenText or ""
        rule.voiceID = tonumber(rule.voiceID) or getDefaultVoiceID()
        rule.volume = math.max(0, math.min(100, tonumber(rule.volume) or 100))
        rule.speechSpeed = math.max(100, math.min(200, 100 + math.floor(((tonumber(rule.speechSpeed) or 130) - 100) / 10 + 0.5) * 10))
        ns.normalizeNotificationSettings(rule, "skills")
        ns.normalizeRuleScreenProfiles(rule, "skills", settings)
    end

    WoWraVoxDB.nextRuleID = nextRuleID

    return true
end

function ns.NormalizeAllProfiles()
    local voicesMatched = false
    -- Once: rules still on the former defaults (80 % volume, 100 % speed) move to 100 % and 130 %.
    local store = type(WoWraVoxProfilesDB) == "table" and WoWraVoxProfilesDB or nil
    local raiseDefaults = store and not store.loudFastDefaults
    if not ns.Profiles or not ns.Profiles.ForEachProfileData then return end
    ns.Profiles.ForEachProfileData(function(data)
        if data.version == DB_VERSION then
            data.settings = type(data.settings) == "table" and data.settings or {}
            normalizeAuraTrackerData(data)
            data.settings.showMinimap = nil -- minimap button was removed
            data.minimap = nil
            for _, category in ipairs({ "auras", "items", "skills" }) do
                local rules = type(data[category]) == "table" and data[category] or {}
                if category == "auras" and type(data.auras) == "table" then
                    ns.migrateRemovedDefensiveDefaults(data)
                    ns.ensureBuiltinRules(rules)
                end
                for _, rule in ipairs(rules) do
                    if type(rule) == "table" then
                        ns.Profiles.NormalizeRuleSpecializations(rule)
                        if category == "auras" then
                            rule.spellIDs = copyIDs(rule.spellIDs or (rule.spellID and { tonumber(rule.spellID) } or {}))
                            rule.oneEffect = rule.oneEffect == true
                            ns._Aura.normalizeCastMap(rule)
                            ns._Aura.normalizeCategoryMap(rule)
                        end
                        if category == "items" then ns.normalizeItemRule(rule) end
                        if category == "skills" then ns.migrateCooldownTrigger(rule) end
                        ns.normalizeNotificationSettings(rule, category)
                        ns.normalizeRuleScreenProfiles(rule, category, data.settings)
                        if category == "skills" then ns.SkillTracking.NormalizeRule(rule) end
                    end
                end
                if ns.MatchVoicesToLocale(rules) then voicesMatched = true end
                ns.RepairVoices(rules)
                for _, rule in ipairs(raiseDefaults and rules or {}) do
                    if type(rule) == "table" then
                        if tonumber(rule.volume) == 80 then rule.volume = 100 end
                        if tonumber(rule.speechSpeed) == 100 then rule.speechSpeed = 130 end
                    end
                end
            end
        end
    end)
    if raiseDefaults then store.loudFastDefaults = true end
    if voicesMatched and type(WoWraVoxProfilesDB) == "table" then WoWraVoxProfilesDB.voiceLocale = GetLocale() end
end

local function getSpellInfo(spellID)
    if type(spellID) ~= "number" or spellID <= 0 or spellID ~= math.floor(spellID) then
        return nil, "invalid"
    end
    if not (C_Spell and C_Spell.GetSpellInfo) then return nil, "unavailable" end

    local cached = spellInfoCache[spellID]
    if type(cached) == "table" then return cached, "valid" end
    if cached == "invalid" then return nil, "invalid" end

    local ok, info = pcall(C_Spell.GetSpellInfo, spellID)
    if ok and type(info) == "table" and (not issecrettable or not issecrettable(info)) then
        local nameOK, name = pcall(function() return info.name end)
        if nameOK and (not issecretvalue or not issecretvalue(name)) and type(name) == "string" and name ~= "" then
            spellInfoCache[spellID] = info
            return info, "valid"
        end
    end

    if C_Spell.IsSpellDataCached then
        local cacheOK, isCached = pcall(C_Spell.IsSpellDataCached, spellID)
        if cacheOK and isCached then
            spellInfoCache[spellID] = "invalid"
            return nil, "invalid"
        end
    end

    if C_Spell.RequestLoadSpellData and not spellLoadRequests[spellID] then
        spellInfoCache[spellID] = "pending"
        spellLoadRequests[spellID] = true
        local requestOK = pcall(C_Spell.RequestLoadSpellData, spellID)
        if not requestOK then
            spellLoadRequests[spellID] = nil
            spellInfoCache[spellID] = "unavailable"
            return nil, "unavailable"
        end
        return nil, "pending"
    end

    if spellInfoCache[spellID] == "pending" then return nil, "pending" end
    spellInfoCache[spellID] = "invalid"
    return nil, "invalid"
end

local function isPublicNumber(value)
    if type(value) ~= "number" then return false end
    if issecretvalue then
        local ok, secret = pcall(issecretvalue, value)
        if not ok or secret then return false end
    end
    return value > 0 and value == math.floor(value)
end

-- Timestamps and durations are not IDs: fractional seconds are valid and must not be discarded.
function ns._Aura.isPublicTime(value)
    if type(value) ~= "number" then return false end
    if issecretvalue then
        local ok, secret = pcall(issecretvalue, value)
        if not ok or secret then return false end
    end
    return value == value and value >= 0 and value < math.huge
end

-- Buffs the player receives are remembered across sessions (at most 2000 IDs). One name can belong to several
-- spell IDs, one per spec, so a name search finds every variant the player has actually met.
function ns.ObserveSpell(spellID, origin)
    if not isPublicNumber(spellID) then return end
    observedSpellIDs[spellID] = origin or "Seen"
    local db = WoWraVoxProfilesDB
    if origin ~= "Your aura" or type(db) ~= "table" then return end
    if type(db.learnedSpellIDs) ~= "table" then db.learnedSpellIDs = {} end
    local learned = db.learnedSpellIDs
    if learned[spellID] or (db.learnedSpellCount or 0) >= 2000 then return end
    learned[spellID] = true
    db.learnedSpellCount = (db.learnedSpellCount or 0) + 1
end

local function collectPlayerAuras(candidates)
    if not (C_UnitAuras and C_UnitAuras.GetAuraDataByIndex) then return end
    for _, filter in ipairs({ "HELPFUL", "HARMFUL" }) do
        for index = 1, 255 do
            local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, "player", index, filter)
            if not ok then break end
            if (issecretvalue and issecretvalue(aura))
                or (type(aura) == "table" and issecrettable and issecrettable(aura)) then break end
            if not aura then break end
            local idOK, spellID = pcall(function() return aura.spellId end)
            if idOK and isPublicNumber(spellID) then
                candidates[spellID] = candidates[spellID] or "Active aura"
            end
        end
    end
end

local function collectSpellbook(candidates, needle, spellNames)
    if not (C_SpellBook and C_SpellBook.GetNumSpellBookSkillLines
        and C_SpellBook.GetSpellBookSkillLineInfo and C_SpellBook.GetSpellBookItemType
        and C_SpellBook.GetSpellBookItemName
        and Enum and Enum.SpellBookSpellBank) then return end
    local ok, count = pcall(C_SpellBook.GetNumSpellBookSkillLines)
    if not ok or type(count) ~= "number" then return end
    for line = 1, count do
        local lineOK, info = pcall(C_SpellBook.GetSpellBookSkillLineInfo, line)
        local fieldsOK, offset, numberOfItems = pcall(function()
            return info.itemIndexOffset, info.numSpellBookItems
        end)
        if lineOK and fieldsOK and type(offset) == "number" and type(numberOfItems) == "number"
            and (not issecretvalue or (not issecretvalue(offset) and not issecretvalue(numberOfItems))) then
            for slot = offset + 1, offset + numberOfItems do
                local itemOK, _, _, spellID = pcall(C_SpellBook.GetSpellBookItemType, slot, Enum.SpellBookSpellBank.Player)
                if itemOK and isPublicNumber(spellID) then
                    local nameOK, name = pcall(C_SpellBook.GetSpellBookItemName, slot, Enum.SpellBookSpellBank.Player)
                    local namePublic = nameOK and type(name) == "string"
                    if namePublic and issecretvalue then
                        local secretOK, secret = pcall(issecretvalue, name)
                        namePublic = secretOK and not secret
                    end
                    local nameMatches = namePublic and name:lower():find(needle, 1, true)
                    if nameMatches then
                        candidates[spellID] = candidates[spellID] or "Spellbook"
                        if spellNames and namePublic then spellNames[spellID] = name end
                    end
                end
            end
        end
    end
end

function ns._Aura.searchAvailableSpells(query, exactNameID)
    query = trim(query)
    if query == "" then return {} end
    local needle = query:lower()
    local numericID = tonumber(query)
    local numericQuery = needle:match("^%d+$") ~= nil
    local candidates, partialInfo = {}, {}
    for id, origin in pairs(observedSpellIDs) do candidates[id] = origin end
    local learned = type(WoWraVoxProfilesDB) == "table" and WoWraVoxProfilesDB.learnedSpellIDs
    if type(learned) == "table" then
        for id in pairs(learned) do candidates[id] = candidates[id] or "Your aura" end
    end
    for _, rule in ipairs(WoWraVoxDB.auras) do
        for _, id in ipairs(rule.spellIDs) do candidates[id] = "WoWraVox rule" end
    end
    if numericID and numericID > 0 and numericID == math.floor(numericID) then
        candidates[numericID] = candidates[numericID] or "Spell ID"
    end
    if isPublicNumber(exactNameID) then candidates[exactNameID] = candidates[exactNameID] or "Spell ID" end
    collectPlayerAuras(candidates)
    if not numericQuery then collectSpellbook(candidates, needle) end
    local scan = ns.spellSearch.partial
    if not numericQuery and scan and scan.query:lower() == needle and scan.rule == selectedAuraRule then
        for id, info in pairs(scan.matches) do
            candidates[id] = candidates[id] or "Game search"
            partialInfo[id] = info
        end
    end
    local results, hasPending, exactNamePending = {}, false, false
    for id, origin in pairs(candidates) do
        local idMatches = numericQuery and id == numericID
        if not numericQuery or idMatches then
            local info, status = partialInfo[id], "valid"
            if not info then info, status = getSpellInfo(id) end
            if status == "pending" then hasPending = true end
            if id == exactNameID and status == "pending" then exactNamePending = true end
            if status == "valid" and (idMatches or (not numericQuery and info.name:lower():find(needle, 1, true))) then
                local nameLower = info.name:lower()
                local rank = numericQuery and 0
                    or (nameLower == needle and 0 or (nameLower:sub(1, #needle) == needle and 1 or 2))
                table.insert(results, { id = id, name = info.name, icon = info.iconID, origin = origin, rank = rank })
            end
        end
    end
    table.sort(results, function(a, b)
        local aGlobal = a.origin == "Game search"
        local bGlobal = b.origin == "Game search"
        if aGlobal ~= bGlobal then return not aGlobal end
        if a.rank ~= b.rank then return a.rank < b.rank end
        if a.name ~= b.name then return a.name < b.name end
        return a.id < b.id
    end)
    return results, hasPending, exactNamePending
end

ns.runPartialSpellSearch = function(query, rule, generation, resume)
    query = trim(query)
    if not (C_Spell and C_Spell.GetSpellName and C_Timer and C_Timer.After) then
        ns.spellSearch.partial = {
            query = query, rule = rule, generation = generation, matches = {},
            unavailable = true, hasMore = false,
        }
        runTriggerSearch(ns.spellSearch.partial.generation)
        return
    end
    local state = ns.spellSearch.partial
    if not (resume and state and state.query == query and state.rule == rule
        and state.generation == generation and state.hasMore) then
        state = { query = query, rule = rule, generation = generation, nextID = 1, matches = {}, hasMore = true }
        ns.spellSearch.partial = state
    else
        state.matches = {}
    end
    state.scanned = 0
    state.found = 0
    state.running = true
    ns.spellSearch.serial = ns.spellSearch.serial + 1
    state.serial = ns.spellSearch.serial
    local serial = state.serial
    local needle = query:lower()

    local function scanBatch()
        if ns.spellSearch.partial ~= state or state.serial ~= serial then return end
        if state.generation ~= searchGeneration or state.rule ~= selectedAuraRule
            or not triggerInputBox or not triggerInputBox:IsShown() or trim(triggerInputBox:GetText()) ~= query
            or not optionsFrame or not optionsFrame:IsShown()
            or not searchPopup or not searchPopup:IsShown() then
            state.running = false
            return
        end
        local exactResult = triggerAddButton and triggerAddButton.exactResult
        if exactResult and exactResult.query == query and exactResult.rule == rule then
            state.running = false
            return
        end
        local canProfile = type(debugprofilestop) == "function"
        local startedAt = canProfile and debugprofilestop() or nil
        local batchCount = 0
        while batchCount < ns.spellSearch.batchSize
            and state.scanned < ns.spellSearch.idsPerRequest
            and state.nextID <= ns.spellSearch.maxID do
            if batchCount > 0 and startedAt and debugprofilestop() - startedAt >= ns.spellSearch.budgetMS then
                break
            end
            local id = state.nextID
            state.nextID = id + 1
            state.scanned = state.scanned + 1
            batchCount = batchCount + 1
            local ok, name = pcall(C_Spell.GetSpellName, id)
            if ok and type(name) == "string" and name ~= ""
                and (not issecretvalue or not issecretvalue(name))
                and name:lower():find(needle, 1, true) then
                local icon
                if C_Spell.GetSpellTexture then
                    local iconOK, iconValue = pcall(C_Spell.GetSpellTexture, id)
                    if iconOK and isPublicNumber(iconValue) then icon = iconValue end
                end
                state.matches[id] = { name = name, iconID = icon }
                state.found = state.found + 1
                if state.found >= 6 then break end
            end
        end
        local complete = state.found >= 6 or state.scanned >= ns.spellSearch.idsPerRequest
            or state.nextID > ns.spellSearch.maxID
        if complete then
            state.running = false
            state.hasMore = state.nextID <= ns.spellSearch.maxID
        end
        local now = GetTime and GetTime() or 0
        if complete or now - (state.lastRefresh or 0) >= 0.3 then
            state.lastRefresh = now
            runTriggerSearch(state.generation)
        end
        if not complete then C_Timer.After(0, scanBatch) end
    end

    C_Timer.After(0, scanBatch)
end

function ns._Aura.cancelPartialSpellSearch()
    ns.spellSearch.serial = ns.spellSearch.serial + 1
    ns.spellSearch.partial = nil
end

function ns.spellSearch.linkID(link)
    if type(link) ~= "string" or (issecretvalue and issecretvalue(link)) then return nil end
    local query = trim(link)
    local payload = query:match("^|c%x%x%x%x%x%x%x%x(.+)|r$") or query
    local digits, suffix = payload:match("^|Hspell:(%d+)([^|]*)|h[^|\r\n]*|h$")
    if suffix == "" or (suffix and suffix:sub(1, 1) == ":") then
        return ns._Aura.validIntegerID(digits)
    end
end

function ns.spellSearch.exactNameID(query)
    if C_Spell and C_Spell.GetSpellIDForSpellIdentifier then
        local ok, id = pcall(C_Spell.GetSpellIDForSpellIdentifier, query)
        if ok and isPublicNumber(id) then return id end
    end
    if C_Spell and C_Spell.GetSpellInfo then
        local ok, id = pcall(function() return C_Spell.GetSpellInfo(query).spellID end)
        if ok and isPublicNumber(id) then return id end
    end
end

function ns.spellSearch.skillResults(query)
    query = trim(query)
    if query == "" then return {} end
    local needle = query:lower()
    local numericID = ns.spellSearch.linkID(query) or (query:match("^%d+$") and ns._Aura.validIntegerID(query))
    if numericID then
        local info, status = getSpellInfo(numericID)
        return info and {{ id = numericID, name = info.name, icon = info.iconID, origin = "Spell ID", rank = 0 }} or {},
            status == "pending"
    end
    if tonumber(query) or query:find("|H", 1, true) then return {} end

    local candidates = {}
    collectSpellbook(candidates, needle)
    local exactID = ns.spellSearch.exactNameID(query)
    if exactID then candidates[exactID] = candidates[exactID] or "Spell ID" end
    local results, pending = {}, false
    for id, origin in pairs(candidates) do
        local info, status = getSpellInfo(id)
        pending = pending or status == "pending"
        if info and info.name:lower():find(needle, 1, true) then
            local nameLower = info.name:lower()
            local rank = nameLower == needle and 0 or (nameLower:sub(1, #needle) == needle and 1 or 2)
            table.insert(results, { id = id, name = info.name, icon = info.iconID, origin = origin, rank = rank })
        end
    end
    table.sort(results, function(a, b)
        if a.rank ~= b.rank then return a.rank < b.rank end
        if a.name ~= b.name then return a.name < b.name end
        return a.id < b.id
    end)
    return results, pending
end

function ns.spellSearch.enterResult(results, pending)
    if pending or #results == 0 then return nil end
    if #results == 1 or (results[1].rank == 0 and results[2].rank ~= 0) then
        return results[1]
    end
end

function ns.spellSearch.acceptLink(link, armedInput, auraInput, skillInput)
    local id = ns.spellSearch.linkID(link)
    if not id then return nil end
    if ChatFrameUtil.GetActiveWindow and ChatFrameUtil.GetActiveWindow() then return nil end
    if MacroFrameText and MacroFrameText:HasFocus() then return nil end
    local focus = GetCurrentKeyBoardFocus and GetCurrentKeyBoardFocus()
    for _, input in ipairs({ auraInput, skillInput }) do
        if input:IsVisible() and (input:HasFocus() or (input == armedInput and not focus)) then
            input:SetFocus()
            input:SetText(tostring(id))
            return input
        end
    end
end

function ns.spellSearch.endBookSelection()
    local search = ns.spellSearch
    if not search.bookInput then return end
    search.bookInput = nil
    optionsFrame:SetFrameStrata(search.editorStrata)
end

function ns.spellSearch.openBook(input)
    PlayerSpellsUtil.OpenToSpellBookTab()
    if not (PlayerSpellsFrame and PlayerSpellsFrame:IsShown()) then return end
    local search = ns.spellSearch
    if search.bookFrame ~= PlayerSpellsFrame then
        search.bookFrame = PlayerSpellsFrame
        PlayerSpellsFrame:HookScript("OnHide", search.endBookSelection)
    end
    if not search.bookInput then search.editorStrata = optionsFrame:GetFrameStrata() end
    search.bookInput = input
    input:ClearFocus()
    searchPopup:Hide()
    skillSearchPopup:Hide()
    optionsFrame:SetFrameStrata("LOW")
end

local function rawIndex(object, key) return object[key] end -- named so pcall needs no closure (hot path)

local function safeAuraField(aura, key)
    if not aura then return nil, true end
    local ok, value = pcall(rawIndex, aura, key)
    if not ok or (issecretvalue and issecretvalue(value))
        or (type(value) == "table" and issecrettable and issecrettable(value)) then
        return nil, false
    end
    return value, true
end

local function getAura(spellID)
    if ns._Aura.sim then return ns._Aura.sim.getAura(spellID) end -- /wvdebug sim (Simulation.lua)
    if not (C_UnitAuras and C_UnitAuras.GetPlayerAuraBySpellID) then return nil, false end
    local ok, aura = pcall(C_UnitAuras.GetPlayerAuraBySpellID, spellID)
    if not ok or (issecretvalue and issecretvalue(aura))
        or (type(aura) == "table" and issecrettable and issecrettable(aura)) then
        return nil, false
    end
    return aura, true
end

function ns._Aura.readPlayerStacks(spellID)
    local aura, ok = getAura(spellID)
    if not ok then return nil, nil, "query unreadable" end
    if not aura then
        local secrecy = ns._Aura.auraSecrecy(spellID)
        if secrecy == "never" or (secrecy ~= "always" and not ns._Aura.aurasAreSecret()) then return 0, nil, "absent" end
        return nil, nil, "absent or hidden"
    end
    local count = safeAuraField(aura, "applications")
    local instanceID = safeAuraField(aura, "auraInstanceID")
    return count, instanceID, count == nil and "stacks unreadable" or "readable"
end

function ns._Aura.readableString(value)
    if type(value) ~= "string" or value == "" then return nil end
    if type(issecretvalue) == "function" then
        local ok, secret = pcall(issecretvalue, value)
        if not ok or secret == true then return nil end
    end
    return value
end

-- True while aura queries generally return secret values.  Asks both C_Secrets.ShouldAurasBeSecret and
-- ShouldCooldownsBeSecret: either says restricted, or an existing call that errors / returns no readable boolean
-- (fail closed), means restricted.  Falls back to combat lockdown only when neither API exists.
ns._Aura.RESTRICTION_APIS = { "ShouldAurasBeSecret", "ShouldCooldownsBeSecret" }
function ns._Aura.aurasAreSecret()
    if ns._Aura.sim then return ns._Aura.sim.secret end -- /wvdebug sim (Simulation.lua)
    local asked, restricted = false, false
    for _, name in ipairs(ns._Aura.RESTRICTION_APIS) do
        local call = C_Secrets and C_Secrets[name]
        if type(call) == "function" then
            asked = true
            local ok, secret = pcall(call)
            if not (ok and type(secret) == "boolean" and not (issecretvalue and issecretvalue(secret))) or secret then
                restricted = true
            end
        end
    end
    if asked then return restricted end
    return InCombatLockdown and InCombatLockdown() or false
end

-- Blizzard's base secrecy class for an aura ID (C_Secrets.GetSpellAuraSecrecy): "never" auras (e.g. the
-- Sated/Exhaustion family) stay readable in combat, "always"/"contextual" ones can be hidden.
-- Returns "never", "always", "contextual" or "unknown" (API missing or unreadable).
ns._Aura.secrecyCache = {}
function ns._Aura.auraSecrecy(spellID)
    local cache = ns._Aura.secrecyCache
    if cache[spellID] then return cache[spellID] end
    local result = "unknown"
    if C_Secrets and type(C_Secrets.GetSpellAuraSecrecy) == "function" and isPublicNumber(spellID) then
        local ok, level = pcall(C_Secrets.GetSpellAuraSecrecy, spellID)
        if ok and type(level) == "number" and not (issecretvalue and issecretvalue(level)) then
            local levels = Enum and Enum.SecrecyLevel
            if level == (levels and levels.NeverSecret or 0) then result = "never"
            elseif level == (levels and levels.AlwaysSecret or 1) then result = "always"
            elseif level == (levels and levels.ContextuallySecret or 2) then result = "contextual" end
        end
    end
    if result ~= "unknown" then cache[spellID] = result end
    return result
end

-- /wvdebug secrecy: Blizzard's secrecy class for every aura ID in the aura rules.
function ns._Aura.printSecrecy()
    local function say(line)
        if DEFAULT_CHAT_FRAME then DEFAULT_CHAT_FRAME:AddMessage("|cffd8b65aWoWraVox:|r " .. line) end
    end
    say("ShouldAurasBeSecret: " .. tostring(ns._Aura.aurasAreSecret()))
    local seen = {}
    for _, rule in ipairs(WoWraVoxDB and WoWraVoxDB.auras or {}) do
        for _, spellID in ipairs(type(rule.spellIDs) == "table" and rule.spellIDs or {}) do
            if not seen[spellID] then
                seen[spellID] = true
                local info = getSpellInfo(spellID)
                local known = "?"
                if type(IsPlayerSpell) == "function" then
                    local ok, result = pcall(IsPlayerSpell, spellID)
                    if ok and type(result) == "boolean" then known = tostring(result) end
                end
                say(string.format("%s · %s · %s · selfbuff=%s · castable=%s", info and info.name or "?", tostring(spellID),
                    ns._Aura.auraSecrecy(spellID), tostring(ns._Aura.getSelfBuffStatus(spellID)), known))
            end
        end
    end
end

function ns._Aura.getTTSRate(speedPercent)
    return math.floor((math.max(100, math.min(200, tonumber(speedPercent) or 100)) - 100) / 10 + 0.5)
end

local function playTTS(voiceID, message, volume, speedPercent)
    if not (C_VoiceChat and C_VoiceChat.SpeakText) then return false, "api-unavailable" end
    if type(message) ~= "string" or not message:match("%S") then return false, "empty-message" end
    local rate = ns._Aura.getTTSRate(speedPercent)
    ns._Aura.traceTTSCall(voiceID, message, rate, volume)
    -- Optional: lower the game sounds while the speech runs (TTSDuck.lua, setting duckGameSounds, off by default).
    if ns.TTSDuck then ns.TTSDuck.Begin(#message * 0.075 + 1.5) end
    local ok, err = pcall(C_VoiceChat.SpeakText, voiceID, message, rate, volume, false)
    if not ok then return false, "call-error: " .. tostring(err) end
    return true, "call-returned"
end

-- Debug only: SpeakText returns nothing, so the TTS playback events are the only proof that
-- speech actually started.  Events are registered lazily on the first call with debug on.
ns._Aura.TTS_EVENTS = {
    "VOICE_CHAT_TTS_PLAYBACK_STARTED", "VOICE_CHAT_TTS_PLAYBACK_FINISHED", "VOICE_CHAT_TTS_PLAYBACK_FAILED",
}

function ns._Aura.setTTSEvents(on)
    local frame = ns.eventFrame
    if not (frame and frame.RegisterEvent) then return end
    for _, name in ipairs(ns._Aura.TTS_EVENTS) do
        if on then frame:RegisterEvent(name) else frame:UnregisterEvent(name) end
    end
    ns._Aura.ttsEventsOn = on
end

function ns._Aura.traceTTSCall(voiceID, message, rate, volume)
    local debugOn = ns.AuraSoundFallback ~= nil and ns.AuraSoundFallback.debugEnabled == true
    if debugOn ~= (ns._Aura.ttsEventsOn == true) then ns._Aura.setTTSEvents(debugOn) end
    if not debugOn then return end
    local now = GetTime()
    ns._Aura.lastTTSCallAt = now
    ns.AuraSoundFallback.Log("TTS-CALL", string.format("t=%.3f voice=%s rate=%s volume=%s text=%s",
        now, tostring(voiceID), tostring(rate), tostring(volume), message:sub(1, 80)))
    -- Loudness chain of the speech (logged when it changes): the speech goes through the voice-chat output, not SFX.
    local function read(fn, ...)
        local callOK, value = pcall(fn, ...)
        return callOK and tostring(value) or "?"
    end
    local state = table.concat({
        "outputVolume=" .. (C_VoiceChat and C_VoiceChat.GetOutputVolume and read(C_VoiceChat.GetOutputVolume) or "n/a"),
        "speechVolume=" .. (C_TTSSettings and C_TTSSettings.GetSpeechVolume and read(C_TTSSettings.GetSpeechVolume) or "n/a"),
        "voiceScale=" .. (GetCVar and read(GetCVar, "VoiceChatMasterVolumeScale") or "n/a"),
        "master=" .. (GetCVar and read(GetCVar, "Sound_MasterVolume") or "n/a"),
        "sfx=" .. (GetCVar and read(GetCVar, "Sound_SFXVolume") or "n/a"),
        "dialog=" .. (GetCVar and read(GetCVar, "Sound_DialogVolume") or "n/a"),
    }, " ")
    if state ~= ns._Aura.lastTTSVolumeState then
        ns._Aura.lastTTSVolumeState = state
        ns.AuraSoundFallback.Log("TTS-VOL", state)
    end
end

function ns._Aura.onTTSEvent(event, utteranceID, status)
    if not (ns.AuraSoundFallback and ns.AuraSoundFallback.debugEnabled) then
        ns._Aura.setTTSEvents(false)
        return
    end
    local now = GetTime()
    local kind = event:match("PLAYBACK_(%a+)$")
    if kind == "STARTED" then
        ns._Aura.lastTTSStartAt = now
        ns.AuraSoundFallback.Log("TTS-START", string.format("+%d ms since last TTS-CALL utterance=%s",
            ns._Aura.lastTTSCallAt and (now - ns._Aura.lastTTSCallAt) * 1000 or -1, tostring(utteranceID)))
    elseif kind == "FINISHED" then
        ns.AuraSoundFallback.Log("TTS-FINISHED", string.format("spoke %d ms utterance=%s",
            ns._Aura.lastTTSStartAt and (now - ns._Aura.lastTTSStartAt) * 1000 or -1, tostring(utteranceID)))
    else
        ns.AuraSoundFallback.Log("TTS-FAILED", string.format("utterance=%s status=%s", tostring(utteranceID), tostring(status)))
    end
end

-- Notification path only: messages with the same voice/volume/rate raised in the same frame are
-- joined into ONE SpeakText call (the engine queue is neither FIFO nor LIFO for near-simultaneous
-- calls).  Returns like playTTS; "queued" counts as accepted.
ns._Aura.ttsQueue = {}

function ns._Aura.queueTTS(voiceID, message, volume, speedPercent)
    if not (C_VoiceChat and C_VoiceChat.SpeakText) then return false, "api-unavailable" end
    if type(message) ~= "string" or not message:match("%S") then return false, "empty-message" end
    local queue = ns._Aura.ttsQueue
    local rate = ns._Aura.getTTSRate(speedPercent)
    local batch
    for _, pending in ipairs(queue) do
        if pending.voiceID == voiceID and pending.volume == volume and pending.rate == rate then
            batch = pending
            break
        end
    end
    if not batch then
        batch = { voiceID = voiceID, volume = volume, rate = rate, speed = speedPercent, texts = {} }
        table.insert(queue, batch)
        if #queue == 1 then C_Timer.After(0, ns._Aura.flushTTS) end
    end
    table.insert(batch.texts, message)
    return true, "queued"
end

function ns._Aura.flushTTS()
    local queue = ns._Aura.ttsQueue
    ns._Aura.ttsQueue = {}
    for _, batch in ipairs(queue) do
        local text = batch.texts[1]
        for index = 2, #batch.texts do
            text = text .. (text:match("[%.!?:;,]%s*$") and " " or ". ") .. batch.texts[index]
        end
        if #batch.texts > 1 and ns._Aura.debugOn() then
            ns.AuraSoundFallback.Log("TTS-COALESCE", string.format("messages=%d voice=%s", #batch.texts, tostring(batch.voiceID)))
        end
        local ok, status = playTTS(batch.voiceID, text, batch.volume, batch.speed)
        if not ok and ns._Aura.debugOn() then
            ns.AuraSoundFallback.Log("TTS-FAILURE", "deferred status=" .. tostring(status))
        end
    end
end

function ns.getRuleScreenProfile(rule, eventKey)
    if not (rule and type(eventKey) == "string") then return nil end
    local profiles = type(rule.screenProfiles) == "table" and rule.screenProfiles or {}
    local profile = profiles[eventKey]
    if type(profile) ~= "table" then
        local fallbackEnabled, fallbackText = false, ""
        if eventKey == "apply" then
            fallbackEnabled, fallbackText = rule.applyScreenEnabled, rule.applyScreenText
        elseif eventKey == "expire" then
            fallbackEnabled, fallbackText = rule.expireScreenEnabled, rule.expireScreenText
        elseif eventKey == "beforeExpire" then
            fallbackEnabled, fallbackText = rule.beforeExpireScreenEnabled, rule.beforeExpireScreenText
        elseif eventKey == "stacksReached" then
            fallbackEnabled, fallbackText = rule.stacksReachedScreenEnabled, rule.stacksReachedScreenText
        elseif eventKey == "ready" then
            fallbackEnabled, fallbackText = rule.screenEnabled, rule.screenText
        end
        profile = ns.normalizeScreenProfile(nil, false, "", WoWraVoxDB and WoWraVoxDB.settings or {
            screenFont = SCREEN_FONT_CHOICES[1].key,
            screenSize = 32,
            screenAnchor = DEFAULT_SCREEN_ANCHOR,
        })
        profile.enabled = fallbackEnabled == true
        profile.text = type(fallbackText) == "string" and fallbackText or ""
        profiles[eventKey] = profile
        rule.screenProfiles = profiles
    elseif type(profile.glow) ~= "table" then
        ns.normalizeScreenProfile(profile)
    end
    return profile
end

ns._ScreenIcon.modeChoices = {
    { value = "spell", label = "Automatic spell icon" },
    { value = "fixed", label = "Fixed icon" },
}

function ns._ScreenIcon.texture(icon)
    if not ns._ScreenIcon.isValid(icon) then return 134400 end
    if type(icon) == "string" and not icon:find("\\", 1, true) then
        return "INTERFACE\\ICONS\\" .. icon
    end
    return icon
end

function ns.resolveScreenIcon(rule, eventKey, spellID)
    local profile = ns.getRuleScreenProfile(rule, eventKey)
    if profile and profile.iconMode == "fixed" and ns._ScreenIcon.isValid(profile.iconTexture) then
        return ns._ScreenIcon.texture(profile.iconTexture)
    end
    if rule and rule.members and ns._ScreenIcon.isValid(rule.icon) then return ns._ScreenIcon.texture(rule.icon) end
    local candidates = {}
    if spellID ~= nil then candidates[#candidates + 1] = spellID end
    if rule and rule.spellID ~= nil then candidates[#candidates + 1] = rule.spellID end
    if rule and type(rule.spellIDs) == "table" and rule.spellIDs[1] ~= nil then
        candidates[#candidates + 1] = rule.spellIDs[1]
    end
    for _, id in ipairs(candidates) do
        if type(id) == "number" and ns._ScreenIcon.isValid(id) and C_Spell and type(C_Spell.GetSpellTexture) == "function" then
            local ok, texture = pcall(C_Spell.GetSpellTexture, id)
            if ok and ns._ScreenIcon.isValid(texture) then return ns._ScreenIcon.texture(texture) end
        end
    end
    local member = rule and rule.members and rule.members[1]
    local itemID = member and member.itemID
    if member and member.slotID then itemID = ns.getEquippedItemID(member.slotID) or itemID end
    if itemID
        and C_Item and type(C_Item.GetItemIconByID) == "function" then
        local ok, texture = pcall(C_Item.GetItemIconByID, itemID)
        if ok and ns._ScreenIcon.isValid(texture) then return ns._ScreenIcon.texture(texture) end
    end
    if rule and ns._ScreenIcon.isValid(rule.icon) then return ns._ScreenIcon.texture(rule.icon) end
    return 134400
end

-- Font, colour and shadow without measuring. The font must exist before the first SetText: a FontString
-- without a font raises "Font not set". A font file that does not load falls back to the Blizzard font.
function ns.applyScreenFontStyle(frame, profile)
    if not (frame and frame.text and profile) then return end
    local font = ns.getScreenFontChoiceByKey(profile.font)
    local style = ns.getScreenStyleChoice(profile.style)
    local text = frame.text
    local size, flags = ns.getScreenSizeValue(profile.size), style.flags or ""
    if not (pcall(text.SetFont, text, font.path, size, flags) and text:GetFont()) then
        if not (pcall(text.SetFont, text, "Fonts\\FRIZQT__.TTF", size, flags) and text:GetFont()) then
            text:SetFontObject(GameFontNormal)
        end
    end
    local color = ns.copyScreenColor(profile.color)
    text:SetTextColor(color.r, color.g, color.b, color.a)
    if style.shadow then
        text:SetShadowColor(0, 0, 0, style.shadowAlpha or 1)
        text:SetShadowOffset(style.shadowX or 2, style.shadowY or -2)
    else
        text:SetShadowColor(0, 0, 0, 0)
        text:SetShadowOffset(0, 0)
    end
end

function ns.applyScreenFrameStyle(frame, profile)
    if not (frame and frame.text and profile) then return end
    ns.applyScreenFontStyle(frame, profile)
    ns.fitScreenFrame(frame) -- font / size changed: re-measure the current text
end

-- Frame size around a text of the given measured size: 16 px left/right and 4 px top/bottom padding. Wider than
-- maxWidth: the frame is maxWidth wide and the third result tells the caller to wrap and measure again.
function ns.screenTextSize(stringWidth, stringHeight, maxWidth)
    local width = (tonumber(stringWidth) or 0) + 32
    local height = (tonumber(stringHeight) or 0) + 8
    maxWidth = tonumber(maxWidth)
    if maxWidth and width > maxWidth then return maxWidth, height, true end
    return width, height, false
end

-- The text and optional icon stay centred on one anchor; long text wraps inside the remaining screen width.
function ns.fitScreenFrame(frame)
    local text = frame and frame.text
    local icon = frame and frame.icon
    if not text then return end
    local message = text:GetText()
    local hasText = type(message) == "string" and message ~= ""
    local hasIcon = icon and icon:IsShown()
    local maxWidth = (UIParent:GetWidth() or 1920) * 0.8
    local iconSize = hasIcon and icon:GetWidth() or 0
    local gap = hasText and hasIcon and 12 or 0
    local textWidth, textHeight = 0, 0
    if hasText then
        text:SetWordWrap(false)
        text:SetWidth(0)
        local maxTextWidth = math.max(32, maxWidth - iconSize - gap)
        local availableTextWidth = math.max(1, maxTextWidth - 32)
        local wrap
        textWidth, textHeight, wrap = ns.screenTextSize(text:GetStringWidth(), text:GetStringHeight(), maxTextWidth)
        if wrap then
            text:SetWidth(availableTextWidth)
            text:SetWordWrap(true)
            textWidth, textHeight = ns.screenTextSize(availableTextWidth, text:GetStringHeight(), maxTextWidth)
        end
    end
    local width = textWidth + iconSize + gap
    local height = math.max(textHeight, iconSize)
    frame:SetSize(math.max(1, width), math.max(1, height))
    text:ClearAllPoints()
    if hasText then
        text:SetPoint("CENTER", frame, "CENTER", hasIcon and (iconSize + gap) / 2 or 0, 0)
        text:Show()
    else
        text:Hide()
    end
    if icon then
        icon:ClearAllPoints()
        if hasIcon then
            icon:SetPoint("CENTER", frame, "CENTER", hasText and -(textWidth + gap) / 2 or 0, 0)
        end
    end
end

-- Snap an offset from the screen centre (x right, y up) to the guide grid: within 6 px of a grid line it lands
-- on the line, otherwise it stays where it is. The centre lines (line 0) win: within 6 px of the centre the
-- text always lands on it, even on a fine grid. free = no snapping. Whole pixels either way.
function ns.snapScreenOffset(x, y, grid, free)
    x, y = tonumber(x) or 0, tonumber(y) or 0
    if free then return math.floor(x + 0.5), math.floor(y + 0.5) end
    grid = tonumber(grid) or 10
    if grid < 1 then grid = 10 end
    local function snap(value)
        if math.abs(value) <= 6 then return 0 end
        local line = math.floor(value / grid + 0.5) * grid
        return math.abs(value - line) <= 6 and line or math.floor(value + 0.5)
    end
    return snap(x), snap(y)
end

-- Spacing of the guide lines: 10 px, doubled while the screen would need more than 400 lines.
function ns.screenGridStep(width, height)
    width, height = tonumber(width) or 1920, tonumber(height) or 1080
    local step = 10
    while width / step + height / step + 2 > 400 do step = step * 2 end
    return step
end

-- Offset of the frame CENTRE from the screen centre for a saved anchor. Anchors saved by older versions used any
-- point of an 800 x 80 frame; they are converted so the text stays where it was.
function ns.screenCenterOffset(anchor, screenWidth, screenHeight)
    anchor = ns.copyScreenAnchor(anchor)
    local function fraction(point)
        return point:find("LEFT") and -0.5 or point:find("RIGHT") and 0.5 or 0,
            point:find("BOTTOM") and -0.5 or point:find("TOP") and 0.5 or 0
    end
    local rx, ry = fraction(anchor.relativePoint)
    local px, py = fraction(anchor.point)
    return anchor.x + rx * (tonumber(screenWidth) or 0) - px * 800, anchor.y + ry * (tonumber(screenHeight) or 0) - py * 80
end

function ns.positionScreenFrame(frame, profile)
    if not (frame and profile) then return end
    frame:ClearAllPoints()
    local x, y = ns.screenCenterOffset(profile.anchor, UIParent:GetWidth(), UIParent:GetHeight())
    frame:SetPoint("CENTER", UIParent, "CENTER", x, y)
    if ns.screenAnchorTarget == frame then ns.updateScreenGuides(frame) end
end

function ns.updateScreenAnchorButtons()
    for _, row in pairs(ns.screenControls) do
        if row.anchor then
            row.anchor:SetText(ns.screenAnchorUnlocked and ns.screenAnchorTarget == row.frame
                and L("Lock") or L("Anchor"))
        end
    end
end

function ns.setScreenPreviewButtonState(row, enabled, hovered)
    if not (row and row.preview) then return end
    row.preview:SetEnabled(enabled)
    local label = row.preview:GetFontString()
    if label then
        if not enabled then
            label:SetTextColor(0.42, 0.42, 0.42)
        elseif hovered then
            label:SetTextColor(1, 0.9, 0.35)
        else
            label:SetTextColor(1, 0.82, 0.2)
        end
    end
end

function ns.saveScreenFrameAnchor(frame)
    if not (frame and frame.rule and frame.eventKey) then return end
    local profile = ns.getRuleScreenProfile(frame.rule, frame.eventKey)
    if not profile then return end
    local _, _, _, x, y = frame:GetPoint(1)
    profile.anchor = ns.copyScreenAnchor({
        point = "CENTER",
        relativePoint = "CENTER",
        x = math.floor((x or 0) + 0.5),
        y = math.floor((y or 0) + 0.5),
    })
end

-- Anchor-mode overlay (created once, under the text frames): a screen-filling grid (faint lines every 10 px, every
-- 5th line stronger, gold centre lines), the crosshair at the anchor point and a fixed coordinate field at the top.
function ns.getScreenGuides()
    if ns.screenGuides then return ns.screenGuides end
    local guides = CreateFrame("Frame", nil, UIParent)
    guides:SetAllPoints(UIParent)
    guides:SetFrameStrata("TOOLTIP")
    guides:SetFrameLevel(1)
    guides:EnableMouse(false)
    guides.lines = {} -- texture pool: created on demand, reused for every layout
    guides.step = 10
    guides.cross = CreateFrame("Frame", nil, guides)
    guides.cross:SetSize(1, 1)
    local function arm(width, height)
        local tex = guides:CreateTexture(nil, "OVERLAY")
        tex:SetColorTexture(0.95, 0.72, 0.25, 1)
        tex:SetPoint("CENTER", guides.cross, "CENTER", 0, 0)
        tex:SetSize(width, height)
    end
    arm(41, 1)
    arm(1, 41)
    -- above the text frames (level 5): the text can never cover the field
    guides.coords = CreateFrame("Frame", nil, guides, "BackdropTemplate")
    guides.coords:SetSize(150, 40)
    guides.coords:SetPoint("TOP", UIParent, "TOP", 0, -30)
    guides.coords:SetFrameLevel(10)
    guides.coords:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
    guides.coords:SetBackdropColor(0.03, 0.03, 0.04, 0.92)
    guides.coords:SetBackdropBorderColor(0.72, 0.55, 0.22, 1)
    guides.coords.text = guides.coords:CreateFontString(nil, "OVERLAY", "WoWraVoxFontHighlightSmall")
    guides.coords.text:SetPoint("CENTER", guides.coords, "CENTER", 0, 0)
    guides.coords.text:SetJustifyH("CENTER")
    guides:Hide()
    ns.screenGuides = guides
    return guides
end

-- (Re)build the grid for the current screen size; skipped while the size is unchanged.
function ns.layoutScreenGuides(guides)
    local width, height = UIParent:GetWidth() or 1920, UIParent:GetHeight() or 1080
    local key = width .. "x" .. height
    if guides.gridKey == key then return end
    guides.gridKey = key
    guides.step = ns.screenGridStep(width, height)
    local used = 0
    local function place(vertical, index)
        used = used + 1
        local tex = guides.lines[used]
        if not tex then
            tex = guides:CreateTexture(nil, "ARTWORK")
            guides.lines[used] = tex
        end
        if index == 0 then tex:SetColorTexture(0.95, 0.72, 0.25, 0.4)
        elseif index % 5 == 0 then tex:SetColorTexture(1, 1, 1, 0.12)
        else tex:SetColorTexture(1, 1, 1, 0.04) end
        local offset = index * guides.step
        tex:ClearAllPoints()
        if vertical then
            tex:SetPoint("TOP", UIParent, "TOP", offset, 0)
            tex:SetPoint("BOTTOM", UIParent, "BOTTOM", offset, 0)
            tex:SetWidth(1)
        else
            tex:SetPoint("LEFT", UIParent, "LEFT", 0, offset)
            tex:SetPoint("RIGHT", UIParent, "RIGHT", 0, offset)
            tex:SetHeight(1)
        end
        tex:Show()
    end
    local columns, rows = math.floor(width / 2 / guides.step), math.floor(height / 2 / guides.step)
    for index = -columns, columns do place(true, index) end
    for index = -rows, rows do place(false, index) end
    for index = used + 1, #guides.lines do guides.lines[index]:Hide() end
end

-- Put the crosshair on the frame's centre (= the anchor point) and refresh the coordinate field.
function ns.updateScreenGuides(frame)
    local guides = ns.screenGuides
    if not (guides and frame) then return end
    guides.cross:ClearAllPoints()
    guides.cross:SetPoint("CENTER", frame, "CENTER", 0, 0)
    local _, _, _, x, y = frame:GetPoint(1)
    x, y = math.floor((x or 0) + 0.5), math.floor((y or 0) + 0.5)
    if guides.shownX ~= x or guides.shownY ~= y then
        guides.shownX, guides.shownY = x, y
        guides.coords.text:SetText(string.format("x: %d  y: %d\n|cff8c929a%s|r", x, y, L("Shift = free")))
    end
end

-- Drag in anchor mode: the frame follows the cursor and snaps to the grid (Shift = free). OnUpdate only runs
-- while dragging.
function ns.dragScreenFrame(frame)
    local drag = frame.drag
    if not drag then return end
    local cursorX, cursorY = GetCursorPosition()
    local scale = UIParent:GetEffectiveScale()
    local x, y = ns.snapScreenOffset(drag.x + cursorX / scale - drag.cursorX, drag.y + cursorY / scale - drag.cursorY,
        ns.screenGuides and ns.screenGuides.step or 10, IsShiftKeyDown())
    frame:ClearAllPoints()
    frame:SetPoint("CENTER", UIParent, "CENTER", x, y)
    ns.updateScreenGuides(frame)
end

function ns.bindScreenFrame(frame, rule, eventKey)
    frame.rule = rule
    frame.eventKey = eventKey
    frame.pooled = false
    frame:SetScript("OnDragStart", function(self)
        if not (ns.screenAnchorUnlocked and ns.screenAnchorTarget == self) then return end
        local _, _, _, x, y = self:GetPoint(1)
        local cursorX, cursorY = GetCursorPosition()
        local scale = UIParent:GetEffectiveScale()
        self.drag = { cursorX = cursorX / scale, cursorY = cursorY / scale, x = x or 0, y = y or 0 }
        self:SetScript("OnUpdate", ns.dragScreenFrame)
    end)
    frame:SetScript("OnDragStop", function(self)
        self:SetScript("OnUpdate", nil)
        if self.drag and ns.screenAnchorUnlocked and ns.screenAnchorTarget == self then
            ns.saveScreenFrameAnchor(self)
        end
        self.drag = nil
    end)
end

function ns.createScreenFrame(rule, eventKey)
    local frame = CreateFrame("Frame", nil, UIParent)
    frame:SetSize(1, 1) -- fitted to its text and optional icon by ns.fitScreenFrame
    frame:SetFrameStrata("TOOLTIP")
    frame:SetFrameLevel(5)
    frame:SetClampedToScreen(true)
    frame:RegisterForDrag("LeftButton")
    frame.anchorBorder = CreateFrame("Frame", nil, frame, "BackdropTemplate")
    frame.anchorBorder:SetAllPoints()
    frame.anchorBorder:SetBackdrop({ edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
    frame.anchorBorder:SetBackdropColor(0, 0, 0, 0)
    frame.anchorBorder:SetBackdropBorderColor(0.95, 0.72, 0.25, 1)
    frame.anchorBorder:Hide()
    -- Template font: a FontString without a font raises "Font not set" on its first SetText.
    frame.text = frame:CreateFontString(nil, "OVERLAY", "WoWraVoxFontNormal")
    frame.text:SetPoint("CENTER", frame, "CENTER", 0, 0)
    frame.text:SetJustifyH("CENTER")
    frame.text:SetJustifyV("MIDDLE")
    frame.text:SetWordWrap(false)
    frame.icon = frame:CreateTexture(nil, "ARTWORK")
    frame.icon:SetSize(48, 48)
    frame.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    frame.icon:Hide()
    frame.active = false
    frame:EnableMouse(false)
    frame:Hide()
    ns.bindScreenFrame(frame, rule, eventKey)
    return frame
end

function ns.getScreenFrame(rule, eventKey)
    local ruleFrames = ns.screenFrames[rule]
    if not ruleFrames then
        ruleFrames = {}
        ns.screenFrames[rule] = ruleFrames
    end
    local frame = ruleFrames[eventKey]
    if not frame then
        frame = table.remove(ns.screenFramePool)
        if frame then
            ns.bindScreenFrame(frame, rule, eventKey)
        else
            frame = ns.createScreenFrame(rule, eventKey)
        end
        ruleFrames[eventKey] = frame
    end
    return frame
end

function ns.stopScreenEntrance(frame)
    frame.glowSettings = nil
    if frame.entrance then
        local entrance = frame.entrance
        frame.entrance = nil
        entrance:Stop()
    end
    if frame.glowPulse then
        frame.glowPulse:Stop()
        frame.alertGlow:Hide()
    end
end

function ns.startScreenGlow(frame)
    if not frame.glowPulse then
        local glow = frame:CreateTexture(nil, "BACKGROUND")
        glow:SetTexture("Interface\\AddOns\\WoWraVox\\Assets\\ScreenAlertGlow.tga")
        glow:SetBlendMode("ADD")
        local pulse = glow:CreateAnimationGroup()
        local alpha = pulse:CreateAnimation("Alpha")
        alpha:SetDuration(0.48)
        alpha:SetSmoothing("IN_OUT")
        pulse:SetLooping("BOUNCE")
        frame.alertGlow, frame.glowPulse, frame.glowAlpha = glow, pulse, alpha
    end
    local settings = frame.glowSettings or ns.normalizeScreenGlow()
    local glow = frame.alertGlow
    local anchor = frame.text:IsShown() and frame.text or frame.icon
    glow:ClearAllPoints()
    glow:SetPoint("TOPLEFT", anchor, "TOPLEFT", -settings.width, settings.height)
    glow:SetPoint("BOTTOMRIGHT", anchor, "BOTTOMRIGHT", settings.width, -settings.height)
    glow:SetVertexColor(settings.color.r, settings.color.g, settings.color.b)
    frame.glowAlpha:SetFromAlpha(settings.brightness * (0.18 / 86))
    frame.glowAlpha:SetToAlpha(settings.brightness / 100)
    glow:Show()
    frame.glowPulse:Play()
end

function ns.playScreenEntrance(frame, key, glowSettings)
    ns.stopScreenEntrance(frame)
    local choice = ns.getScreenAnimationChoice(key)
    if not choice.duration or not frame.CreateAnimationGroup then return end
    if choice.key == "popGlow" then frame.glowSettings = glowSettings end
    frame.entrances = frame.entrances or {}
    local group = frame.entrances[choice.key]
    local reverse = choice.key == "rise"
    if not group then
        group = frame:CreateAnimationGroup()
        local alpha = group:CreateAnimation("Alpha")
        -- Reverse the native translation to end at the saved anchor without changing its layout.
        alpha:SetFromAlpha(reverse and 1 or 0.55)
        alpha:SetToAlpha(reverse and 0.55 or 1)
        alpha:SetDuration(choice.duration)
        alpha:SetSmoothing(reverse and "IN" or "OUT")
        if reverse then
            local slide = group:CreateAnimation("Translation")
            slide:SetOffset(0, -14)
            slide:SetDuration(choice.duration)
            slide:SetSmoothing("IN")
        elseif choice.key == "pop" or choice.key == "popGlow" then
            local scale = group:CreateAnimation("Scale")
            scale:SetOrigin("CENTER", 0, 0)
            scale:SetScaleFrom(0.88, 0.88)
            scale:SetScaleTo(1, 1)
            scale:SetDuration(choice.duration)
            scale:SetSmoothing("OUT")
        end
        if choice.key == "popGlow" then
            group:SetScript("OnFinished", function()
                if frame.active and frame.entrance == group then ns.startScreenGlow(frame) end
            end)
        end
        frame.entrances[choice.key] = group
    end
    frame.entrance = group
    group:Play(reverse)
end

function ns.setScreenAnchorUnlocked(frame, unlocked)
    if unlocked then
        if ns.screenAnchorTarget and ns.screenAnchorTarget ~= frame then
            ns.screenAnchorTarget:SetScript("OnUpdate", nil)
            ns.screenAnchorTarget.drag = nil
            ns.screenAnchorTarget:EnableMouse(false)
            ns.screenAnchorTarget.anchorBorder:Hide()
            if not ns.screenAnchorTarget.active then ns.screenAnchorTarget:Hide() end
        end
        ns.screenAnchorTarget = frame
        ns.screenAnchorUnlocked = true
        ns.stopScreenEntrance(frame)
        frame:EnableMouse(true)
        frame.anchorBorder:Show()
        local profile = ns.getRuleScreenProfile(frame.rule, frame.eventKey)
        local text = profile and profile.enabled and trim(profile.text or "") ~= "" and profile.text or ""
        frame.text:SetText(text ~= "" and text or (profile and profile.iconEnabled and "" or "WoWraVox"))
        frame.icon:SetTexture(profile and profile.iconEnabled and ns.resolveScreenIcon(frame.rule, frame.eventKey) or nil)
        frame.icon:SetShown(profile and profile.iconEnabled == true or false)
        ns.applyScreenFrameStyle(frame, profile) -- also fits the frame to the text
        local guides = ns.getScreenGuides()
        ns.layoutScreenGuides(guides)
        guides:Show()
        ns.positionScreenFrame(frame, profile)
        frame:Show()
    elseif not frame or ns.screenAnchorTarget == frame then
        ns.screenAnchorUnlocked = false
        ns.screenAnchorTarget = nil
        if ns.screenGuides then ns.screenGuides:Hide() end
        if frame then
            frame:SetScript("OnUpdate", nil)
            frame.drag = nil
            frame:EnableMouse(false)
            frame.anchorBorder:Hide()
            if not frame.active then frame:Hide() end
        end
    end
    ns.updateScreenAnchorButtons()
end

-- Anchor mode belongs to the open options window: ends it for the current target (no-op when none).
function ns.endScreenAnchor()
    if ns.screenAnchorTarget then ns.setScreenAnchorUnlocked(ns.screenAnchorTarget, false) end
end

function ns.releaseScreenFrame(frame)
    if not frame or frame.pooled then return end
    frame.generation = (frame.generation or 0) + 1
    frame.active = false
    ns.stopScreenEntrance(frame)
    frame:SetScript("OnUpdate", nil)
    frame:SetScript("OnDragStart", nil)
    frame:SetScript("OnDragStop", nil)
    frame.drag = nil
    frame:EnableMouse(false)
    frame.anchorBorder:Hide()
    frame.text:SetText("")
    frame.icon:SetTexture(nil)
    frame.icon:Hide()
    frame.rule = nil
    frame.eventKey = nil
    frame:Hide()
    frame.pooled = true
    table.insert(ns.screenFramePool, frame)
end

function ns.clearScreenFrames()
    for _, eventFrames in pairs(ns.screenFrames) do
        for _, frame in pairs(eventFrames) do ns.releaseScreenFrame(frame) end
    end
    wipe(ns.screenFrames)
end

function ns.showScreenText(rule, eventKey, message, force, spellID)
    if not (rule and type(message) == "string") then return false end
    message = trim(message)
    local profile = ns.getRuleScreenProfile(rule, eventKey)
    if not profile then return false end
    local showText = message ~= "" and (force or profile.enabled)
    local showIcon = profile.iconEnabled == true
    if not (showText or showIcon) then return false end
    local frame = ns.getScreenFrame(rule, eventKey)
    frame.generation = (frame.generation or 0) + 1
    local generation = frame.generation
    frame.active = true
    ns.applyScreenFontStyle(frame, profile) -- the font must be set before the text is assigned
    frame.text:SetText(showText and message or "")
    frame.text:SetShown(showText)
    frame.icon:SetTexture(showIcon and ns.resolveScreenIcon(rule, eventKey, spellID) or nil)
    frame.icon:SetShown(showIcon)
    ns.fitScreenFrame(frame) -- fits the frame to the text
    ns.positionScreenFrame(frame, profile)
    frame:Show()
    if not (ns.screenAnchorUnlocked and ns.screenAnchorTarget == frame) then
        ns.playScreenEntrance(frame, profile.animation, profile.glow)
    end
    C_Timer.After(ns.getScreenAnimationChoice(profile.animation).displayTime or 3, function()
        if frame.generation == generation then
            frame.active = false
            ns.stopScreenEntrance(frame)
            if not (ns.screenAnchorUnlocked and ns.screenAnchorTarget == frame) then frame:Hide() end
        end
    end)
    return true
end

function ns.hideScreenTextPreview(rule, eventKey)
    if not (rule and eventKey) then return end
    local ruleFrames = ns.screenFrames[rule]
    local frame = ruleFrames and ruleFrames[eventKey]
    if not frame then return end
    frame.generation = (frame.generation or 0) + 1
    frame.active = false
    ns.stopScreenEntrance(frame)
    if not (ns.screenAnchorUnlocked and ns.screenAnchorTarget == frame) then frame:Hide() end
end

function ns.hideScreenFramesForRule(rule)
    if not rule then return end
    local ruleFrames = ns.screenFrames[rule]
    if not ruleFrames then return end
    for _, frame in pairs(ruleFrames) do
        if ns.screenAnchorTarget == frame then ns.setScreenAnchorUnlocked(frame, false) end
        ns.releaseScreenFrame(frame)
    end
    ns.screenFrames[rule] = nil
end

function ns.playNotificationSound(rule, eventKey)
    local isKey = ns.Markers and ns.Markers.IsKey(eventKey)
        or eventKey == "apply" or eventKey == "expire" or eventKey == "ready" or eventKey == "beforeExpire"
        or eventKey == "stacksReached"
    local prefix = isKey and eventKey or nil
    if not (rule and prefix and rule[prefix .. "SoundEnabled"]) then return false end
    local channel = NOTIFICATION_SOUND_CHANNEL_SET[rule[prefix .. "SoundChannel"]] and rule[prefix .. "SoundChannel"] or "Master"
    local mediaName = rule[prefix .. "SoundMediaName"]
    local mediaPath = fetchSharedMediaSound(mediaName)
    if mediaPath and type(PlaySoundFile) == "function" then
        local ok, played = pcall(PlaySoundFile, mediaPath, channel, true)
        if ok and played ~= false then return true end
    end
    local soundKitID = tonumber(rule[prefix .. "SoundKitID"])
    if soundKitID and soundKitID > 0 and type(PlaySound) == "function" then
        local ok, played = pcall(PlaySound, soundKitID, channel, true)
        if ok and played ~= false then return true end
    end
    -- Media and rule sound ID both unplayable (missing library, unknown ID): play the default kit instead of silence.
    if type(PlaySound) ~= "function" then return false end
    local ok, played = pcall(PlaySound, DEFAULT_NOTIFICATION_SOUND_KIT, channel, true)
    return ok and played ~= false
end

-- ctx (optional) maps lower-case wildcard names to text: { item = "Name", slot = "Trinket 1" } or, for aura
-- events, { spell = "Name" }. {item}, {slot} and {spell} (any letter case) are replaced; an unknown wildcard,
-- or one without a value, stays as typed.
function ns.formatRuleNotificationMessage(rule, message, ctx)
    if type(message) ~= "string" then message = "" end
    if ctx and message:find("{", 1, true) then
        message = message:gsub("{(%a+)}", function(word)
            local value = ctx[word:lower()]
            if type(value) == "string" then return value end
        end)
    end
    return message
end

local function notifyRule(rule, eventKey, message, spellID, sourceEvent, detectedEvent, ctx)
    if eventKey == "apply" and ns.SealEcho and ns.SealEcho.IsPreset(rule) then return false end
    ns.tryDebugReport("NoteNotify", rule, eventKey, message, spellID, sourceEvent, detectedEvent)
    local ttsCallReturned = false
    local ttsStatus = "disabled"
    local screenShown = false
    local native = ns.AuraSoundFallback
    -- Aura events can use {spell}: the name of the aura that fired.
    if not ctx and eventKey ~= "ready" and spellID then
        ctx = ns._Aura.spellContext(spellID)
    end
    local ttsMessage = ns.formatRuleNotificationMessage(rule, message, ctx)
    -- Timeline nodes of several spells of one group can land together: the same spoken text within 1 s counts once.
    if sourceEvent == "MARKER_TIMER" and type(ttsMessage) == "string" and ttsMessage ~= "" then
        local recent = ns._Aura.recentMarkerSpeech
        if not recent then recent = {}; ns._Aura.recentMarkerSpeech = recent end
        local key, now = tostring(rule.id) .. "|" .. ttsMessage, GetTime and GetTime() or 0
        if recent[key] and now - recent[key] < 1 then return false end
        recent[key] = now
    end
    local profile = ns.getRuleScreenProfile(rule, eventKey)
    local screenText = profile and ns.formatRuleNotificationMessage(rule, profile.text, ctx) or ""
    local decision = ns.RuleOutput and ns.RuleOutput.Decide and ns.RuleOutput.Decide(rule, eventKey, {
        spellID = spellID, values = rule, preview = false, message = ttsMessage, screenText = screenText,
    })
    if not decision then
        return false
    end
    if decision.shouldSpeak then
        ttsCallReturned, ttsStatus = ns._Aura.queueTTS(rule.voiceID, ttsMessage, rule.volume, rule.speechSpeed)
        if not ttsCallReturned and native then
            native.Log("TTS-FAILURE", string.format("rule=%s spell=%s event=%s status=%s native=%s",
                tostring(rule.id or "?"), tostring(spellID or ns.firstItemID(rule) or "?"), tostring(eventKey),
                tostring(ttsStatus), tostring(decision.native and decision.native.status or "?")))
        end
    end
    local soundPlayed = false
    if decision.shouldPlaySound then
        soundPlayed = ns.playNotificationSound(rule, eventKey)
    end
    if decision.shouldShowText or decision.shouldShowIcon then
        screenShown = ns.showScreenText(rule, eventKey, decision.shouldShowText and screenText or "", false, spellID)
    end
    if native then
        local nativeStatus = decision.native and decision.native.status or "unavailable"
        local reason = decision.native and decision.native.reason or decision.reason or "decision"
        native.Log("NOTIFY-OUTPUT", string.format(
            "rule=%s spell=%s event=%s trigger=%s source=%s reason=%s native=%s nativeStatus=%s sound=%s tts=%s screen=%s",
            tostring(rule.id or "?"), tostring(spellID or ns.firstItemID(rule) or "?"), tostring(eventKey),
            tostring(detectedEvent or eventKey), tostring(sourceEvent or "?"), tostring(reason),
            tostring(decision.native and decision.native.registered == true), tostring(nativeStatus),
            tostring(soundPlayed == true), tostring(ttsStatus), tostring(screenShown == true)))
    end
    return ttsCallReturned or screenShown or soundPlayed
end

function ns._Aura.notifyStackThreshold(rule, spellID)
    return notifyRule(rule, "stacksReached", rule.stacksReachedMessage, spellID, "STACK_THRESHOLD", "stacksReached")
end

ns._Aura.stackStates = ns._Aura.stackStates or setmetatable({}, { __mode = "k" })
function ns._Aura.resetStackStates()
    ns._Aura.stackStates = setmetatable({}, { __mode = "k" })
end

function ns._Aura.clearStackInstance(instanceID)
    if type(instanceID) ~= "number" or (issecretvalue and issecretvalue(instanceID)) then return end
    for _, bucket in pairs(ns._Aura.stackStates) do
        local state = bucket.byInstance[instanceID]
        if state then
            bucket.byInstance[instanceID] = nil
            for spellID, current in pairs(bucket.bySpell) do
                if current == state then bucket.bySpell[spellID] = nil end
            end
            state.aliases = nil
        end
    end
end

function ns._Aura.clearStackSpell(spellID)
    for _, bucket in pairs(ns._Aura.stackStates) do
        for instanceID, state in pairs(bucket.byInstance) do
            if state.aliases and state.aliases[spellID] then
                state.aliases[spellID] = nil
                if bucket.bySpell[spellID] == state then bucket.bySpell[spellID] = nil end
                if not next(state.aliases) then bucket.byInstance[instanceID] = nil end
            end
        end
        local state = bucket.bySpell[spellID]
        if state then
            bucket.bySpell[spellID] = nil
            if state.aliases then state.aliases[spellID] = nil end
            if state.instanceID and state.aliases and not next(state.aliases) then bucket.byInstance[state.instanceID] = nil end
        end
    end
end

function ns._Aura.hasStackRules()
    for _, rule in ipairs(WoWraVoxDB and WoWraVoxDB.auras or ns._Aura.EMPTY) do
        if rule.enabled and rule.stackThresholdEnabled == true
            and ns.Profiles.RuleMatchesCurrentSpecialization(rule) then return true end
    end
    return false
end

function ns._Aura.stackThreshold(rule)
    local maximum = rule.presetID == "seal-echoes" and 3 or 999
    return math.max(1, math.min(maximum, math.floor((tonumber(rule.stackThreshold) or 3) + 0.5)))
end

function ns._Aura.stackRuleMatches(rule, spellID)
    for _, configuredID in ipairs(rule.spellIDs or ns._Aura.EMPTY) do
        if ns.RuleSpellMatches(rule, configuredID, spellID) then return true end
    end
    return false
end

function ns._Aura.observeStacks(spellID, count, instanceID, source, baseline)
    if type(spellID) ~= "number" or (issecretvalue and issecretvalue(spellID))
        or spellID <= 0 or spellID ~= math.floor(spellID)
        or type(count) ~= "number" or (issecretvalue and issecretvalue(count))
        or count < 0 or count ~= math.floor(count) then return false end
    local hasInstance = type(instanceID) == "number" and not (issecretvalue and issecretvalue(instanceID))
        and instanceID > 0 and instanceID == math.floor(instanceID)
    local now = GetTime and GetTime() or 0
    local cdm = type(source) == "string" and source:lower():match("^cdm") ~= nil
    local notified = false
    for _, rule in ipairs(WoWraVoxDB and WoWraVoxDB.auras or ns._Aura.EMPTY) do
        if rule.enabled and rule.stackThresholdEnabled == true
            and ns.Profiles.RuleMatchesCurrentSpecialization(rule) then
            if ns._Aura.stackRuleMatches(rule, spellID) then
                local threshold = ns._Aura.stackThreshold(rule)
                if rule.presetID == "reckoning" and ns.AuraSoundFallback then
                    ns.AuraSoundFallback.Log("STACKS", string.format("reckoning count=%d/%d source=%s instance=%s",
                        count, threshold, tostring(source), tostring(hasInstance)))
                end
                local bucket = ns._Aura.stackStates[rule]
                local state = bucket and hasInstance and bucket.byInstance[instanceID] or nil
                if not state and bucket then state = bucket.bySpell[spellID] end
                if state and hasInstance and state.instanceID and state.instanceID ~= instanceID then state = nil end
                local stale = state and not cdm and state.cdmAt and now - state.cdmAt <= 1 and count ~= state.count
                local echo, managed = ns.SealEcho, false
                if echo and echo.IsPreset(rule) and not stale then
                    local sent
                    managed, sent = echo.AcceptExact(rule, spellID, count, hasInstance and instanceID or nil,
                        source, baseline, now)
                    notified = sent or notified
                end
                if hasInstance then
                    if not bucket then
                        bucket = { byInstance = {}, bySpell = {} }
                        ns._Aura.stackStates[rule] = bucket
                    end
                    if state and state.threshold ~= threshold then state = nil end
                    if not state then
                        state = {
                            spellID = spellID, instanceID = hasInstance and instanceID or nil,
                            threshold = threshold, count = count, armed = count < threshold,
                            alerted = count >= threshold, cdmAt = cdm and now or nil,
                        }
                        if hasInstance then bucket.byInstance[instanceID] = state end
                    elseif not stale then
                        state.instanceID = state.instanceID or (hasInstance and instanceID or nil)
                        if baseline == true or managed then
                            state.count = count
                            state.armed = count < threshold
                            state.alerted = count >= threshold
                        else
                            local crossed = count >= threshold and state.count < threshold and state.armed
                            if count < threshold then
                                state.armed = true
                                state.alerted = false
                            elseif crossed then
                                state.armed = false
                                state.alerted = true
                                local sent = ns._Aura.notifyStackThreshold(rule, spellID)
                                notified = sent or notified
                                local echo = ns.SealEcho
                                if echo and echo.IsPreset(rule) and echo.IsProbing() then
                                    echo.Trace("output " .. spellID .. " " .. tostring(now),
                                        string.format("attempt=stacksReached count=%d/%d remaining=unknown source=%s result=%s",
                                            count, threshold, tostring(source or "?"), sent and "sent" or "none"))
                                end
                            end
                            state.count = count
                        end
                        if cdm then state.cdmAt = now end
                    end
                    if not stale then
                        state.aliases = state.aliases or {}
                        state.aliases[spellID] = true
                        bucket.bySpell[spellID] = state
                        if hasInstance and not bucket.byInstance[instanceID] then bucket.byInstance[instanceID] = state end
                    end
                end
            end
        end
    end
    return notified
end

function ns._Aura.resetEventState()
    ns._Aura.eventStates = {}
    ns._Aura.unreadableBaselines = {}
    ns._Aura.resetStackStates()
    if ns.auraRun then ns.auraRun:Reset() end
    ns._Aura.markerSources = setmetatable({}, { __mode = "k" })
    ns._Aura.lastTimelineCasts = setmetatable({}, { __mode = "k" })
    if ns._Aura.oneEffectApplyAt then wipe(ns._Aura.oneEffectApplyAt) end
end

function ns._Aura.getEventState(rule, spellID)
    local states = ns._Aura.eventStates[rule]
    if not states then
        states = {}
        ns._Aura.eventStates[rule] = states
    end
    local state = states[spellID]
    if not state then
        state = {}
        states[spellID] = state
    end
    return state
end

function ns._Aura.clearEventState(spellID)
    for rule, states in pairs(ns._Aura.eventStates) do
        states[spellID] = nil
        if not next(states) then ns._Aura.eventStates[rule] = nil end
    end
    ns._Aura.unreadableBaselines[spellID] = nil
end

function ns._Aura.logDedupe(rule, spellID, sourceEvent, reason)
    if ns._Aura.debugOn() then
        ns.AuraSoundFallback.Log("AURA-DEDUPE", string.format("rule=%s aura=%s source=%s reason=%s combat=%s",
            tostring(rule and rule.id or "?"), tostring(spellID), tostring(sourceEvent or "?"), tostring(reason),
            tostring(InCombatLockdown and InCombatLockdown() or false)))
    end
end

function ns._Aura.consumeRead(spellID, sourceEvent)
    if not sourceEvent then return end
    for rule, states in pairs(ns._Aura.eventStates) do
        local state = states[spellID]
        if state and state.pendingAuraRead then
            state.pendingAuraRead = nil
            state.auraObserved = true
            ns._Aura.logDedupe(rule, spellID, sourceEvent, "cast-before-aura")
        end
    end
end

function ns._Aura.shouldAnnounceApply(rule, spellID, sourceEvent, castGUID)
    local state = ns._Aura.getEventState(rule, spellID)
    local now = GetTime and GetTime() or 0
    if sourceEvent == "UNIT_SPELLCAST_SUCCEEDED" then
        if castGUID and state.lastCastGUID == castGUID then
            ns._Aura.logDedupe(rule, spellID, sourceEvent, "duplicate-cast")
            return false
        end
        if not castGUID and state.lastCastAt and now - state.lastCastAt <= 0.1 then
            ns._Aura.logDedupe(rule, spellID, sourceEvent, "duplicate-cast-window")
            return false
        end
        if state.lastAuraAt and now - state.lastAuraAt <= 0.3 then
            state.lastCastGUID = castGUID
            state.lastCastAt = now
            ns._Aura.logDedupe(rule, spellID, sourceEvent, "aura-before-cast")
            return false
        end
        state.lastCastGUID = castGUID
        state.lastCastAt = now
        state.pendingAuraRead = true
        return true
    end

    if sourceEvent ~= "BASELINE_SYNC" then state.lastAuraAt = now end
    if state.pendingAuraRead then
        state.pendingAuraRead = nil
        state.auraObserved = true
        ns._Aura.logDedupe(rule, spellID, sourceEvent, "cast-before-aura")
        return false
    end
    if ns._Aura.unreadableBaselines[spellID] then
        state.auraObserved = true
        state.lastAuraAt = nil
        ns._Aura.logDedupe(rule, spellID, sourceEvent, "late-readable-baseline")
        return false
    end
    state.applyAnnounced = true
    state.auraObserved = true
    return true
end

-- Rules with oneEffect treat all their triggers as one effect: while another trigger of the rule is still active, the
-- start of this one is not announced, nor right after the rule announced one (own cast first, its readable debuff a
-- moment later). Ends of all rules are decided by the run state machine (AuraRun.lua, ns.auraRun).
ns._Aura.oneEffectApplyAt = setmetatable({}, { __mode = "k" })
function ns._Aura.otherTriggerActive(rule, spellID)
    if not rule.oneEffect then return false end
    for _, otherID in ipairs(rule.spellIDs) do
        if otherID ~= spellID and activeAuras[otherID] then return true end
    end
    local lastApply = ns._Aura.oneEffectApplyAt[rule]
    return lastApply ~= nil and GetTime() - lastApply < 3
end

-- Hands one event about spellID to ns.auraRun, once per enabled rule that tracks it. Returns "stale" when a rule
-- recognised an ended aura instance, else the last decision.
ns._Aura.runEvent = function(spellID, source, payload, onlyRule)
    local decision
    for _, rule in ipairs(ns.auraRun and WoWraVoxDB and WoWraVoxDB.auras or ns._Aura.EMPTY) do
        if (not onlyRule or onlyRule == rule) and rule.enabled and ns.Profiles.RuleMatchesCurrentSpecialization(rule) then
            for _, configuredID in ipairs(rule.spellIDs or ns._Aura.EMPTY) do
                if ns.RuleSpellMatches(rule, configuredID, spellID) then
                    payload.spellID = spellID
                    local result = ns.auraRun:Event(rule, ns.TrackID(rule, spellID), source, payload)
                    if decision ~= "stale" then decision = result end
                    break
                end
            end
        end
    end
    return decision
end

-- End/node decisions (ns.auraRun trace) in ns.Log stream "end" (cap 300, oldest first).
-- "<ms> <decision> <key> <spell>/<track> r<run> <source> d<=|~><ms after expected end> s=<ms after first end signal>"
ns._Aura.traceEnd = function(entry)
    if not ns.Log then return end
    local now = entry.t
    local function ms(from) return from and string.format("%+d", math.floor((now - from) * 1000 + 0.5)) or "-" end
    ns.Log.SetCap("end", 300)
    ns.Log.Add("end", string.format("%d %s %s %s/%s r%s %s d%s%s s=%s", math.floor(now * 1000 + 0.5), entry.decision,
        tostring(entry.key), tostring(entry.spellID), tostring(ns.TrackID(entry.rule, entry.spellID)),
        tostring(entry.runID or "-"), tostring(entry.source), entry.estimated and "~" or "=", ms(entry.expected),
        ms(entry.firstEnd)))
end

-- A configured ID matches a spell ID directly, or as another rank of the same spell when the rule tracks all ranks.
function ns.TriggerTracksRanks(rule, configuredID)
    local flag = rule and type(rule.rankIDs) == "table" and rule.rankIDs[configuredID]
    if flag == nil then flag = ns.isForever == true end
    return flag == true
end

function ns.RuleSpellMatches(rule, configuredID, spellID)
    if configuredID == spellID then return true end
    return ns.TriggerTracksRanks(rule, configuredID) and ns.SpellRanks ~= nil and ns.SpellRanks.SameFamily(configuredID, spellID)
end

-- The configured trigger a seen spell ID belongs to (it may be another rank / twin ID). Timers, learned durations
-- and per-spell overrides are all keyed by the configured ID, the one the editor shows.
function ns.TrackID(rule, spellID)
    local spells = rule and rule.spellIDs or {}
    for _, configuredID in ipairs(spells) do
        if configuredID == spellID then return configuredID end
    end
    for _, configuredID in ipairs(spells) do
        if ns.RuleSpellMatches(rule, configuredID, spellID) then return configuredID end
    end
    return spellID
end

-- What a timeline node says: spoken text, a sound, on-screen text. Used to colour the nodes.
function ns.markerContent(rule, key)
    local profile = ns.getRuleScreenProfile(rule, key)
    return rule[key .. "Enabled"] == true, rule[key .. "SoundEnabled"] == true, profile ~= nil and profile.enabled == true
end

-- Node colour by content: nothing = grey, text only = blue, sound only = green, on-screen only = orange,
-- two kinds = purple, all three = gold.
function ns.markerContentColor(rule, key)
    local tts, sound, screen = ns.markerContent(rule, key)
    local count = (tts and 1 or 0) + (sound and 1 or 0) + (screen and 1 or 0)
    if count == 0 then return 0.5, 0.5, 0.5 end
    if count == 3 then return 1, 0.82, 0.3 end
    if count == 2 then return 0.72, 0.5, 0.95 end
    if tts then return 0.4, 0.68, 1 end
    if sound then return 0.45, 0.85, 0.5 end
    return 1, 0.62, 0.28
end

-- True when an intermediate timeline node of the rule has some output switched on.
function ns.ruleHasMarkerOutput(rule)
    for _, marker in ipairs(rule.markers or {}) do
        local key = marker.key
        if not ns.Markers.IsEndpoint(key) then
            local profile = type(rule.screenProfiles) == "table" and rule.screenProfiles[key] or nil
            if rule[key .. "Enabled"] or rule[key .. "SoundEnabled"]
                or (profile and (profile.enabled or profile.iconEnabled)) then return true end
        end
    end
    return false
end

function ns._Aura.recordTimingUse(rule, spellID, startedAt, source, duration)
    if (source ~= "adaptive" and source ~= "legacy") or not ns.SpellTiming.IsLearning() then return end
    local cycleID = string.format("aura:%s:%s:%.2f", tostring(rule.id), tostring(ns.TrackID(rule, spellID)), startedAt)
    ns.SpellTiming.RecordFallbackUse(cycleID, spellID, "aura", source, duration)
end

local function sayAura(spellID, eventKind, sourceEvent, castGUID, targetRule)
    for _, rule in ipairs(WoWraVoxDB.auras) do
        if (not targetRule or targetRule == rule) and rule.enabled
            and ns.Profiles.RuleMatchesCurrentSpecialization(rule) then
            local matches = false
            for _, configuredID in ipairs(rule.spellIDs) do
                if ns.RuleSpellMatches(rule, configuredID, spellID) then matches = true; break end
            end
            -- Ends and nodes reach here only from ns.auraRun (at most once per run); starts pass the one-effect gate.
            if matches and not (eventKind == "apply" and ns._Aura.otherTriggerActive(rule, spellID)) then
                -- Any timeline marker key: apply, expire, beforeExpire, m1, m2, ...
                local enabled, message = rule[eventKind .. "Enabled"], rule[eventKind .. "Message"]
                local profile = ns.getRuleScreenProfile(rule, eventKind)
                local soundEnabled = rule[eventKind .. "SoundEnabled"]
                if enabled or soundEnabled or (profile and profile.enabled) then
                    if eventKind ~= "apply" or ns._Aura.shouldAnnounceApply(rule, spellID, sourceEvent, castGUID) then
                        if eventKind == "apply" and rule.oneEffect then ns._Aura.oneEffectApplyAt[rule] = GetTime() end
                        notifyRule(rule, eventKind, enabled and message or "", spellID, sourceEvent, eventKind)
                    end
                end
            end
        end
    end
end

do
local function auraTrackerConfig()
    local tracker = type(WoWraVoxDB) == "table" and WoWraVoxDB.auraTracker or nil
    return type(tracker) == "table" and tracker or {}
end


do
-- Intermediate timeline markers (MarkerTimers.lua). The duration is the readable one, else the rule's override, else
-- the last readable duration learned for this spell (WoWraVoxProfilesDB.auraDurations); the latter two are estimates.
ns.markerTimerApi = {
    now = function() return GetTime() end,
    schedule = function(delay, callback)
        local ok, timer = pcall(C_Timer.NewTimer, delay, callback)
        return ok and timer or nil
    end,
    cancel = function(timer)
        if timer and type(timer.Cancel) == "function" then pcall(timer.Cancel, timer) end
    end,
    -- Lowering of the game sounds shortly before a spoken node (TTSDuck.lua; only when the option is on).
    prepareLead = function() return ns.TTSDuck and ns.TTSDuck.PrepareLead() or 0 end,
    prepare = function(ruleID, markerKey)
        for _, rule in ipairs(WoWraVoxDB and WoWraVoxDB.auras or {}) do
            if rule.id == ruleID then
                local message = rule[markerKey .. "Message"]
                if ns.TTSDuck and rule[markerKey .. "Enabled"] and type(message) == "string" and message ~= "" then
                    ns.TTSDuck.Prepare()
                end
                return
            end
        end
    end,
    emit = function(ruleID, spellID, markerKey, info)
        for _, rule in ipairs(WoWraVoxDB and WoWraVoxDB.auras or {}) do
            if rule.id == ruleID then
                if ns._Aura.debugOn() then ns.AuraSoundFallback.Log("MARKER-FIRE", string.format(
                    "rule=%s spell=%s marker=%s estimated=%s start=%s duration=%s",
                    tostring(ruleID), tostring(spellID), tostring(markerKey), tostring(info and info.estimated),
                    tostring(info and info.start), tostring(info and info.duration))) end
                if ns.auraRun then
                    ns.auraRun:Event(rule, spellID, "MARKER", { kind = "marker", key = markerKey, spellID = spellID,
                        event = "MARKER_TIMER" })
                else
                    sayAura(spellID, markerKey, "MARKER_TIMER", nil, rule)
                end
                return
            end
        end
    end,
}
local markerTimers = ns.MarkerTimers and ns.MarkerTimers.Create(ns.markerTimerApi)
ns.markerTimers = markerTimers
ns.auraRun = ns.AuraRun and ns.AuraRun.Create({
    now = ns.markerTimerApi.now, schedule = ns.markerTimerApi.schedule, cancel = ns.markerTimerApi.cancel,
    emit = function(rule, spellID, key, info)
        if info.estimated then ns._Aura.recordTimingUse(rule, spellID, info.startedAt, info.durationSource, info.duration) end
        sayAura(spellID, key, info.event, nil, rule)
    end,
    trace = ns._Aura.traceEnd,
    -- Last in the chain: an end guessed from cast + learned duration, only with estimated warnings switched on.
    allowEstimates = function()
        return WoWraVoxDB and WoWraVoxDB.settings and WoWraVoxDB.settings.estimatedAuraWarnings ~= false
    end,
    -- A readable aura's exact end: read it once more then (UNIT_AURA normally reports the removal first).
    probe = function(_, spellID) ns._Aura.processAura(spellID, false, "AURA_TIMER") end,
})

local function learnedDurations()
    if type(WoWraVoxProfilesDB) ~= "table" then return nil end
    WoWraVoxProfilesDB.auraDurations = type(WoWraVoxProfilesDB.auraDurations) == "table" and WoWraVoxProfilesDB.auraDurations or {}
    return WoWraVoxProfilesDB.auraDurations
end
ns.learnedDurations = learnedDurations

ns._Aura.auraTimingKey = function(spellID)
    local guid = UnitGUID and UnitGUID("player")
    if type(guid) ~= "string" or guid == "" or not isPublicNumber(spellID) then return nil end
    local canonical
    for _, rule in ipairs(WoWraVoxDB and WoWraVoxDB.auras or {}) do
        for _, configuredID in ipairs(rule.spellIDs or {}) do
            if configuredID == spellID then return guid .. ":" .. tostring(configuredID) end
            if ns.RuleSpellMatches(rule, configuredID, spellID) then
                if canonical and canonical ~= configuredID then return nil end
                canonical = configuredID
            end
        end
    end
    return guid .. ":" .. tostring(canonical or spellID)
end

ns._Aura.auraTimingStore = function()
    if type(WoWraVoxProfilesDB) ~= "table" then return nil end
    WoWraVoxProfilesDB.auraTimings = type(WoWraVoxProfilesDB.auraTimings) == "table"
        and WoWraVoxProfilesDB.auraTimings or {}
    return WoWraVoxProfilesDB.auraTimings
end

ns._Aura.rememberAuraTiming = function(spellID, expiration, duration)
    local key = ns._Aura.auraTimingKey(spellID)
    local store = key and ns._Aura.auraTimingStore()
    if not store then return false end
    if not (ns._Aura.isPublicTime(expiration) and expiration > GetTime()
        and ns._Aura.isPublicTime(duration) and duration > 0) then
        store[key] = nil
        return false
    end
    local wallNow = type(GetServerTime) == "function" and GetServerTime()
        or type(time) == "function" and time() or nil
    if not isPublicNumber(wallNow) then return false end
    store[key] = { expiresAt = wallNow + expiration - GetTime(), duration = duration }
    return true
end

ns._Aura.restoreAuraTiming = function(spellID)
    local key = ns._Aura.auraTimingKey(spellID)
    local store = key and ns._Aura.auraTimingStore()
    local saved = store and store[key]
    if type(saved) ~= "table" then return nil end
    local wallNow = type(GetServerTime) == "function" and GetServerTime()
        or type(time) == "function" and time() or nil
    if not (isPublicNumber(wallNow) and ns._Aura.isPublicTime(saved.expiresAt)
        and ns._Aura.isPublicTime(saved.duration) and saved.duration > 0) then
        store[key] = nil
        return nil
    end
    local remaining = saved.expiresAt - wallNow
    if remaining <= 0 or remaining > saved.duration + 10 then
        store[key] = nil
        return nil
    end
    return GetTime() + remaining, saved.duration
end

ns._Aura.clearAuraTiming = function(spellID)
    local key = ns._Aura.auraTimingKey(spellID)
    local store = key and ns._Aura.auraTimingStore()
    if store then store[key] = nil end
end

function ns.markerSignature(rule, markers)
    local parts = {}
    for _, marker in ipairs(markers or rule.markers or {}) do parts[#parts + 1] = marker.key .. "@" .. tostring(marker.at) .. "/" .. tostring(marker.anchor) .. tostring(marker.offset) end
    return table.concat(parts, ",") .. "|" .. tostring(rule.durationOverride)
end

function ns.updateMarkerTimers(rule, spellID, presence, expiration, readableDuration, isBaseline, permanent, estimatedTiming, timingSource)
    if not (markerTimers and rule and rule.id) or presence == "unknown" then return end
    local seenID = spellID
    spellID = ns.TrackID(rule, seenID)
    ns._Aura.markerSources = ns._Aura.markerSources or setmetatable({}, { __mode = "k" })
    local sources = ns._Aura.markerSources[rule]
    if not sources then sources = {}; ns._Aura.markerSources[rule] = sources end
    -- Seen without a duration: remembered as 0 (never overwrites a real duration learned for this ID).
    if permanent and presence == "active" then
        local store = learnedDurations()
        for _, id in ipairs({ seenID, spellID }) do
            if store and not (tonumber(store[id]) and store[id] > 0) then store[id] = 0 end
        end
    end
    if presence ~= "active" then
        if sources[spellID] == seenID then
            sources[spellID] = nil
            markerTimers:Update(rule.id, spellID, { active = false })
            if ns._Aura.debugOn() then ns.AuraSoundFallback.Log("MARKER-STOP", string.format(
                "rule=%s spell=%s source=%s", tostring(rule.id), tostring(spellID), tostring(seenID))) end
        end
        return
    end
    local replaced = sources[spellID] and sources[spellID] ~= seenID
    sources[spellID] = seenID
    if rule.oneEffect then
        for otherID in pairs(sources) do if otherID ~= spellID then sources[otherID] = nil end end
        markerTimers:StopOthers(rule.id, spellID)
    end
    local store = learnedDurations()
    if ns._Aura.isPublicTime(readableDuration) and readableDuration > 0 then
        if ns.SpellTiming.IsLearning() then
            local _, blocked, pending = ns.SpellTiming.AuraDurationStatus(seenID, spellID)
            if not (blocked or pending) then ns.SpellTiming.LearnEffect(seenID, readableDuration, store) end
        else
            ns.MarkerTimers.Learn(store, seenID, readableDuration)
        end
        if spellID ~= seenID then
            local _, blocked, pending = ns.SpellTiming.AuraDurationStatus(seenID, spellID)
            if not (ns.SpellTiming.IsLearning() and (blocked or pending)) then
                ns.MarkerTimers.Learn(store, spellID, readableDuration)
            end
        end
    end
    local duration, estimated, durationSource = ns.SpellTiming.Effect(rule, seenID, readableDuration, store, spellID)
    if not duration and seenID ~= spellID then
        duration, estimated, durationSource = ns.SpellTiming.Effect(rule, spellID, nil, store, seenID)
    end
    estimated = estimated or estimatedTiming == true
    local estimatesDisabled = estimated
        and not (WoWraVoxDB.settings and WoWraVoxDB.settings.estimatedAuraWarnings ~= false)
    local start
    if ns._Aura.isPublicTime(expiration) and expiration > 0 and duration then
        start = expiration - duration
    else
        local current = markerTimers:Get(rule.id, spellID)
        start = current and not replaced and current.start or GetTime()
    end
    -- Snapshot scans can report group members in any order. Explicit casts handle oneEffect replacement below.
    -- Each spell of a group rule runs its own copy of the nodes (per-spell overrides applied).
    local markers = ns.Markers.ForSpell(rule, spellID)
    if estimatesDisabled then
        local exactEndMarkers = {}
        if ns._Aura.isPublicTime(expiration) and expiration > 0 then
            for _, marker in ipairs(markers) do
                if marker.anchor == "end" and marker.offset then exactEndMarkers[#exactEndMarkers + 1] = marker end
            end
        end
        markers = exactEndMarkers
    end
    local signature = ns.markerSignature(rule, markers)
    if estimatesDisabled then signature = signature .. "|estimated-disabled" end
    local previous = markerTimers:Get(rule.id, spellID)
    local run = markerTimers:Update(rule.id, spellID, {
        active = true, start = start, duration = duration, expiration = expiration, estimated = estimated,
        markers = markers, baseline = isBaseline == true, signature = signature,
    })
    if run and run.timers and (durationSource == "adaptive" or durationSource == "legacy") then
        for _, marker in ipairs(markers) do
            local exactEnd = ns._Aura.isPublicTime(expiration) and expiration > 0
                and marker.anchor == "end" and marker.offset
            if run.timers[marker.key] and not exactEnd then
                ns._Aura.recordTimingUse(rule, seenID, start, durationSource, duration)
                break
            end
        end
    end
    if run ~= previous and ns._Aura.debugOn() then ns.AuraSoundFallback.Log("MARKER-PLAN", string.format(
        "rule=%s spell=%s source=%s timingSource=%s start=%.2f duration=%s estimated=%s baseline=%s",
        tostring(rule.id), tostring(spellID), tostring(seenID), tostring(timingSource), start, tostring(duration),
        tostring(estimated), tostring(isBaseline == true))) end
end
end

-- Marker timers (timeline nodes between 0 and 100 %) follow every seen aura of every matching rule.
local function observeOwnedAuraDuration(spellID, aura)
    if not (aura and ns.SpellTiming.IsLearning()) then return end
    local sourceUnit, sourceOK = safeAuraField(aura, "sourceUnit")
    if not sourceOK or sourceUnit ~= "player" then return sourceUnit end
    local duration, durationOK = safeAuraField(aura, "duration")
    local expiration, expirationOK = safeAuraField(aura, "expirationTime")
    local instanceID, instanceOK = safeAuraField(aura, "auraInstanceID")
    if durationOK and expirationOK and instanceOK then
        ns.SpellTiming.ObserveAuraDuration(spellID, duration, expiration, instanceID, sourceUnit)
    end
    return sourceUnit, duration
end
ns._Aura.observeOwnedAuraDuration = observeOwnedAuraDuration

local function updateAuraTrackerState(spellID, presence, aura, state, sourceEvent, isBaseline)
    if aura then observeOwnedAuraDuration(spellID, aura) end
    local rawDuration, rawDurationOK, permanent, rawExpiration
    if aura then
        local value
        local durationEstimated, durationEstimateOK = safeAuraField(aura, "durationEstimated")
        value, rawDurationOK = safeAuraField(aura, "duration")
        if rawDurationOK and durationEstimateOK and durationEstimated ~= true
            and ns._Aura.isPublicTime(value) and value > 0 then rawDuration = value end
        permanent = rawDurationOK and durationEstimateOK and durationEstimated ~= true
            and ns._Aura.isPublicTime(value) and value == 0
        local expirationEstimated, expirationEstimateOK = safeAuraField(aura, "expirationEstimated")
        local expirationOK
        rawExpiration, expirationOK = safeAuraField(aura, "expirationTime")
        if not (expirationOK and expirationEstimateOK and expirationEstimated ~= true
            and ns._Aura.isPublicTime(rawExpiration) and rawExpiration > 0) then rawExpiration = nil end
    end
    for _, rule in ipairs(WoWraVoxDB and WoWraVoxDB.auras or {}) do
        local matches = false
        if rule.id and rule.enabled and ns.Profiles.RuleMatchesCurrentSpecialization(rule) then
            for _, configuredID in ipairs(rule.spellIDs or {}) do
                if ns.RuleSpellMatches(rule, configuredID, spellID) then matches = true; break end
            end
        end
        if matches then
            local duration, expiration = rawDuration, rawExpiration
            if not duration and state and (not state.timingEstimated or state.timingRestored)
                and ns._Aura.isPublicTime(state.auraDuration) and state.auraDuration > 0 then
                duration = state.auraDuration
            end
            if state and (not state.timingEstimated or state.timingRestored)
                and ns._Aura.isPublicTime(state.expirationTime) and state.expirationTime > 0 then
                expiration = state.expirationTime
            end
            if state and duration then state.auraDuration = duration end
            -- CDM-only timing can be an estimate from a cast; persist only an aura time we could read.
            if presence == "active" and expiration and duration and sourceEvent ~= "CDM_SIGNAL"
                and not (state and state.timingEstimated) then
                ns._Aura.rememberAuraTiming(spellID, expiration, duration)
            elseif presence == "active" and permanent then
                ns._Aura.clearAuraTiming(spellID)
            elseif presence == "inactive" then
                ns._Aura.clearAuraTiming(spellID)
            end
            local estimatedTiming = state and state.timingEstimated == true
                or duration ~= nil and not expiration
                or sourceEvent == "CDM_SIGNAL" and not expiration
            ns.updateMarkerTimers(rule, spellID, presence, expiration, duration, isBaseline, permanent,
                estimatedTiming, sourceEvent)
        end
    end
end

local function findAuraRuleByID(ruleID)
    for _, rule in ipairs(WoWraVoxDB and WoWraVoxDB.auras or {}) do
        if tostring(rule.id) == tostring(ruleID) then return rule end
    end
end

local function resolveAuraTrackerSignalSpellID(spellIDs)
    for _, candidateID in ipairs(spellIDs) do
        if isPublicNumber(candidateID) then
            for _, rule in ipairs(WoWraVoxDB and WoWraVoxDB.auras or {}) do
                if rule.enabled and ns.Profiles.RuleMatchesCurrentSpecialization(rule) then
                    for _, auraID in ipairs(rule.spellIDs or {}) do
                        if candidateID == auraID and auraWatchBySpellID[auraID] then return auraID end
                    end
                end
            end
            local resolved
            for _, rule in ipairs(WoWraVoxDB and WoWraVoxDB.auras or {}) do
                if rule.enabled and ns.Profiles.RuleMatchesCurrentSpecialization(rule) then
                    for _, auraID in ipairs(rule.spellIDs or {}) do
                        if auraWatchBySpellID[auraID]
                            and (ns.RuleSpellMatches(rule, auraID, candidateID)
                                or ns._Aura.castIDFor(rule, auraID) == candidateID) then
                            -- Several ranks match: the first configured one (an exact ID already returned above).
                            resolved = resolved or auraID
                        end
                    end
                end
            end
            if resolved then return resolved end
            if auraWatchBySpellID[candidateID] then return candidateID end
        end
    end
    return nil
end

local function syncAuraTrackerSealRule()
    local tracker = auraTrackerConfig()
    local families = type(tracker.families) == "table" and tracker.families or {}
    local family = families.seals
    if type(family) ~= "table" then return false end
    local auraIDs, castsByAura, seen = {}, {}, {}
    for _, row in ipairs(family.spells or {}) do
        if row.mappingVerified == true and validStoredSpellID(row.auraID) and validStoredSpellID(row.castID)
            and not seen[row.auraID] then
            seen[row.auraID] = true
            auraIDs[#auraIDs + 1] = row.auraID
            castsByAura[row.auraID] = row.castID
        end
    end
    table.sort(auraIDs)
    if #auraIDs == 0 then return false end

    local rule = family.ruleID and findAuraRuleByID(family.ruleID)
    if not rule then
        rule = ns.newAuraRule()
        rule.name = L("All Seals")
        rule.spellIDs = {}
        WoWraVoxDB.nextRuleID = ns.ensureRuleID(rule, {}, tonumber(WoWraVoxDB.nextRuleID) or 0)
        table.insert(WoWraVoxDB.auras, rule)
        family.ruleID = rule.id
    end
    rule.name = L("All Seals")
    rule.spellIDs = auraIDs
    rule.castByAuraID = castsByAura
    rule.oneEffect = true -- A character can have only one Seal active at a time.
    ns._Aura.normalizeCastMap(rule)

    tracker.families = families
    if ns._Aura.rebuildAuraWatches then ns._Aura.rebuildAuraWatches() end
    C_Timer.After(0, function()
        if ns._Aura.syncAllAuras then ns._Aura.syncAllAuras(true) end
        if optionsFrame and optionsFrame:IsShown() and refreshList then refreshList() end
    end)
    return true
end

local function scanAuraTrackerSeals(nameFilter)
    local familyAPI = ns.AuraTrackerFamily
    if not (familyAPI and WoWraVoxDB and not (InCombatLockdown and InCombatLockdown())) then return 0, "combat-or-unavailable" end
    local _, classFile = UnitClass("player")
    if classFile ~= "PALADIN" then return 0, "paladin-only" end
    local locale = GetLocale and GetLocale() or ""
    local filter = type(nameFilter) == "string" and trim(nameFilter) or ""
    local needle = locale == "enUS" and "seal of " or locale == "deDE" and "siegel " or filter:lower()
    if needle == "" then return 0, "manual-filter-required" end
    local spellbookIDs, spellNames = {}, {}
    collectSpellbook(spellbookIDs, needle, spellNames)
    local rows = {}
    for spellID in pairs(spellbookIDs) do
        local name = spellNames[spellID]
        if type(name) == "string" then rows[#rows + 1] = { spellID = spellID, name = name, learned = true } end
    end
    local candidates = familyAPI.ScanCandidates(rows, locale, filter ~= "" and filter or nil)
    if #candidates == 0 then return 0, "no-candidates" end

    local tracker = auraTrackerConfig()
    tracker.families = type(tracker.families) == "table" and tracker.families or {}
    local family, added = familyAPI.Sync(tracker.families.seals, candidates, false)
    if family then
        tracker.sealNameFilter = filter ~= "" and filter or tracker.sealNameFilter
        tracker.families.seals = family
        normalizeAuraTrackerData(WoWraVoxDB)
        syncAuraTrackerSealRule()
        if ns.AuraCDM and type(ns.AuraCDM.RefreshSignals) == "function" then
            ns.safeCall(ns.AuraCDM.RefreshSignals)
        end
    end
    local familyRule = family and family.ruleID and findAuraRuleByID(family.ruleID)
    local hasUnmapped = false
    for _, row in ipairs(family and family.spells or {}) do
        if row.mappingVerified ~= true then hasUnmapped = true; break end
    end
    local status = familyRule and (hasUnmapped and "partially-mapped" or "ready")
        or family and "unmapped-until-cdm" or "no-candidates"
    return added, status,
        familyRule and familyRule.id or nil
end
ns.syncAuraTrackerSeals = scanAuraTrackerSeals

local lastSealMappingScanAt = 0
local function observeSealMappingsFromCDM(spellIDs, active)
    if active ~= true or not (ns.AuraTrackerFamily and WoWraVoxDB)
        or (InCombatLockdown and InCombatLockdown())
        or not (C_UnitAuras and type(C_UnitAuras.GetAuraDataByIndex) == "function") then return false end
    local tracker = auraTrackerConfig()
    local family = tracker.families and tracker.families.seals
    if type(family) ~= "table" or type(family.spells) ~= "table" then return false end
    local now = GetTime()
    if now - lastSealMappingScanAt < 0.5 then return false end
    lastSealMappingScanAt = now
    local cdmIDs = {}
    for _, id in ipairs(type(spellIDs) == "table" and spellIDs or {}) do
        if isPublicNumber(id) then cdmIDs[id] = true end
    end
    if not next(cdmIDs) then return false end

    local changed = false
    for _, filter in ipairs({ "HELPFUL", "HARMFUL" }) do
        for index = 1, 255 do
            local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, "player", index, filter)
            if not ok then break end
            if issecretvalue then
                local secretOK, secret = pcall(issecretvalue, aura)
                if not secretOK or secret then break end
            end
            if issecrettable and type(aura) == "table" then
                local secretOK, secret = pcall(issecrettable, aura)
                if not secretOK or secret then break end
            end
            if not aura then break end
            local auraID, idOK = safeAuraField(aura, "spellId")
            if idOK and isPublicNumber(auraID) then
                local auraName, nameOK = safeAuraField(aura, "name")
                if nameOK and type(auraName) == "string" then
                    for _, row in ipairs(family.spells) do
                        if row.mappingVerified ~= true and cdmIDs[row.castID]
                            and type(row.name) == "string" and row.name == auraName then
                            local evidence = { source = "cdm", confirmed = true, castID = row.castID, auraID = auraID }
                            local confirmed = ns.AuraTrackerFamily.ConfirmMapping(family, row.spellID,
                                row.castID, auraID, evidence)
                            changed = changed or confirmed == true
                        end
                    end
                end
            end
        end
    end
    if changed then
        tracker.families.seals = family
        normalizeAuraTrackerData(WoWraVoxDB)
        syncAuraTrackerSealRule()
    end
    return changed
end

auraTracker.config = auraTrackerConfig
auraTracker.syncSealRule = syncAuraTrackerSealRule
auraTracker.findRule = findAuraRuleByID
auraTracker.resolveSignalSpellID = resolveAuraTrackerSignalSpellID
auraTracker.updateState = updateAuraTrackerState
auraTracker.observeSealMappings = observeSealMappingsFromCDM
auraTracker.scanSeals = scanAuraTrackerSeals
end

-- True when the rule is enabled for this spec and has any output that needs its spells watched.
function ns._Aura.ruleIsWatched(rule)
    return rule.enabled and ns.Profiles.RuleMatchesCurrentSpecialization(rule)
        and (rule.applyEnabled or rule.expireEnabled or rule.applySoundEnabled or rule.expireSoundEnabled
        or rule.beforeExpireEnabled or rule.beforeExpireSoundEnabled
        or ns._Aura.hasApplyCue(rule) or (rule.expireCategory or "none") ~= "none"
        or ns.getRuleScreenProfile(rule, "apply").enabled or ns.getRuleScreenProfile(rule, "expire").enabled
        or ns.getRuleScreenProfile(rule, "beforeExpire").enabled
        or ns.ruleHasMarkerOutput(rule) or rule.stackThresholdEnabled == true)
end

local rebuildAuraWatchesInner
local function rebuildAuraWatches()
    rebuildAuraWatchesInner()
    -- Families asked for during the rebuild that are not known yet: one background scan, then rebuild once more.
    if ns.SpellRanks then ns.SpellRanks.RunScan() end
end
function rebuildAuraWatchesInner()
    wipe(auraWatchBySpellID)
    for _, rule in ipairs(WoWraVoxDB.auras) do
        if ns._Aura.ruleIsWatched(rule) then
            local watchIDs = rule.spellIDs
            if ns.SpellRanks then
                watchIDs = {}
                for _, id in ipairs(rule.spellIDs) do
                    if ns.TriggerTracksRanks(rule, id) then
                        for _, member in ipairs(ns.SpellRanks.Expand({ id })) do watchIDs[#watchIDs + 1] = member end
                    else
                        watchIDs[#watchIDs + 1] = id
                    end
                end
            end
            for _, spellID in ipairs(watchIDs) do
                local _, status = getSpellInfo(spellID)
                if status == "valid" then auraWatchBySpellID[spellID] = true end
            end
        end
    end

    for spellID in pairs(activeAuras) do
        if not auraWatchBySpellID[spellID] then
            local state = activeAuras[spellID]
            if state and state.auraInstanceID then auraByInstanceID[state.auraInstanceID] = nil end
            activeAuras[spellID] = nil
        end
    end
    for rule, states in pairs(ns._Aura.eventStates) do
        if not ns._Aura.ruleIsWatched(rule) then
            ns._Aura.eventStates[rule] = nil
        else
            for spellID in pairs(states) do
                local configured = false
                for _, configuredID in ipairs(rule.spellIDs or {}) do
                    if ns.RuleSpellMatches(rule, configuredID, spellID) then configured = true; break end
                end
                if not configured or not auraWatchBySpellID[spellID] then states[spellID] = nil end
            end
            if not next(states) then ns._Aura.eventStates[rule] = nil end
        end
    end
    for spellID in pairs(ns._Aura.unreadableBaselines) do
        if not auraWatchBySpellID[spellID] then ns._Aura.unreadableBaselines[spellID] = nil end
    end
    for rule in pairs(ns._Aura.stackStates) do
        if not rule.enabled or rule.stackThresholdEnabled ~= true
            or not ns.Profiles.RuleMatchesCurrentSpecialization(rule) then ns._Aura.stackStates[rule] = nil end
    end
    if ns.AuraSoundFallback then ns.AuraSoundFallback.Refresh(WoWraVoxDB.auras) end
end
ns._Aura.rebuildAuraWatches = rebuildAuraWatches

function ns._Aura.getSelfBuffStatus(spellID)
    if not isPublicNumber(spellID) or not (C_Spell and type(C_Spell.IsSelfBuff) == "function") then
        return "unavailable"
    end
    local ok, isSelfBuff = pcall(C_Spell.IsSelfBuff, spellID)
    if not ok or (type(issecretvalue) == "function" and issecretvalue(isSelfBuff))
        or type(isSelfBuff) ~= "boolean" then
        return "unavailable"
    end
    return isSelfBuff and "true" or "false"
end

function ns._Aura.safeCastGUID(castGUID)
    if type(issecretvalue) == "function" then
        local ok, secret = pcall(issecretvalue, castGUID)
        if not ok or secret == true then return "unavailable" end
    end
    if type(castGUID) ~= "string" or castGUID == "" then return "unavailable" end
    return castGUID
end

function ns._Aura.formatCastDebugMatches(matches)
    return #matches > 0 and table.concat(matches, ",") or "none"
end

function ns._Aura.logCastDiagnostic(castGUID, castSpellID, selfBuffStatus, identityMatches)
    if not (ns.AuraSoundFallback and ns.AuraSoundFallback.debugEnabled == true) then return end
    ns.AuraSoundFallback.Log("AURA-CAST", string.format("cast=%s guid=%s identity=%s selfbuff=%s",
        tostring(castSpellID), ns._Aura.safeCastGUID(castGUID), ns._Aura.formatCastDebugMatches(identityMatches or ns._Aura.EMPTY),
        tostring(selfBuffStatus)))
end

-- The cast that stands for a trigger: a preset rule can bundle a cast ID with a different aura ID
-- (rule.castByAuraID[auraID] = castID); every other trigger is its own cast.
function ns._Aura.castIDFor(rule, auraID)
    local map = type(rule) == "table" and rule.castByAuraID
    return type(map) == "table" and ns._Aura.validIntegerID(map[auraID]) or auraID
end

-- Keeps only positive integer pairs; nil when nothing valid is left.
function ns._Aura.normalizeCastMap(rule)
    local map = rule.castByAuraID
    if type(map) ~= "table" then rule.castByAuraID = nil; return end
    local clean
    for auraID, castID in pairs(map) do
        if type(auraID) == "number" and ns._Aura.validIntegerID(auraID) == auraID
            and type(castID) == "number" and ns._Aura.validIntegerID(castID) == castID then
            clean = clean or {}
            clean[auraID] = castID
        end
    end
    rule.castByAuraID = clean
end

-- Keeps only positive integer aura IDs with a valid category cue (rule.categoryByAuraID[auraID] = cue);
-- nil when nothing valid is left.
function ns._Aura.normalizeCategoryMap(rule)
    local map = rule.categoryByAuraID
    if type(map) ~= "table" then rule.categoryByAuraID = nil; return end
    local clean
    for auraID, cue in pairs(map) do
        local canonical = type(cue) == "string" and NOTIFICATION_CUE_ALIASES[cue] or nil
        if type(auraID) == "number" and ns._Aura.validIntegerID(auraID) == auraID and canonical then
            clean = clean or {}
            clean[auraID] = canonical
        end
    end
    rule.categoryByAuraID = clean
end

-- The category cue of one trigger: an explicit group cue (alertCategory) wins for every effect; a group on
-- "none" falls back to the effect's own cue (rule.categoryByAuraID); otherwise "none". Applies to the
-- application only, the expiration cue stays a group value.
function ns._Aura.cueFor(rule, spellID)
    if type(rule) ~= "table" then return "none" end
    local group = rule.alertCategory
    if type(group) == "string" and group ~= "" and group ~= "none" then return group end
    local map = rule.categoryByAuraID
    local cue = type(map) == "table" and type(spellID) == "number" and map[spellID] or nil
    return type(cue) == "string" and cue or "none"
end

-- True when a rule has any application cue: a group cue or per-effect cues.
function ns._Aura.hasApplyCue(rule)
    return rule.alertCategory ~= "none" or (type(rule.categoryByAuraID) == "table" and next(rule.categoryByAuraID) ~= nil)
end

-- Text of the "none" entry of the Application-Fallback dropdown: "Per effect" while the group has no cue of its
-- own but its effects bring theirs.
function ns._Aura.noneCueLabel(rule, eventKey)
    local map = eventKey == "apply" and type(rule) == "table" and rule.categoryByAuraID
    return L(type(map) == "table" and next(map) ~= nil and "Per effect" or "No category cue")
end

-- Localized display text of one cue ("Offensive · Somebody loves you" and so on).
function ns._Aura.cueLabel(cue)
    return L(NOTIFICATION_CUE_LABELS[cue] or cue)
end

-- Wildcard context of an aura trigger for {spell}: the name WoW gives the spell, nil when it is unreadable.
function ns._Aura.spellContext(spellID)
    if type(spellID) ~= "number" or not (C_Spell and type(C_Spell.GetSpellName) == "function") then return nil end
    local ok, name = pcall(C_Spell.GetSpellName, spellID)
    if ok and type(name) == "string" and name ~= "" and not (issecretvalue and issecretvalue(name)) then
        return { spell = name }
    end
end

-- C_Spell.IsSelfBuff describes the effect, not the spell's class owner. Require the current character to know
-- the cast ID before treating it as an own-cast signal; otherwise external class buffs need their category cue.
function ns._Aura.addonCanSpeak(spellID, rule)
    local castID = ns._Aura.castIDFor(rule, spellID)
    if ns._Aura.getSelfBuffStatus(castID) ~= "true" then return false end
    local hasSpellbookAPI = false
    if type(IsPlayerSpell) == "function" then
        hasSpellbookAPI = true
        local ok, known = pcall(IsPlayerSpell, castID)
        if ok and known == true then return true end
    end
    if type(IsSpellKnownOrOverridesKnown) == "function" then
        hasSpellbookAPI = true
        local ok, known = pcall(IsSpellKnownOrOverridesKnown, castID)
        if ok and known == true then return true end
    end
    if type(IsSpellKnown) == "function" then
        hasSpellbookAPI = true
        local ok, known = pcall(IsSpellKnown, castID)
        if ok and known == true then return true end
    end
    -- Retail always provides spellbook APIs. Keep non-Retail harnesses on prior behavior when none exist.
    return not hasSpellbookAPI
end

function ns._Aura.combatInfo(spellID, rule)
    local secrecy = ns._Aura.auraSecrecy(spellID)
    if secrecy == "never" then
        return "spoken", L("Combat: custom text possible"), L("WoW exposes this effect in combat. Custom text requires TTS to be enabled.")
    elseif ns._Aura.addonCanSpeak(spellID, rule) then
        return "cast", L("Combat: own cast"), L("Your current character knows this self-buff spell, so WoWraVox can use custom text for your cast. An effect from another player may need the configured category sound.")
    elseif secrecy == "unknown" then
        return "unknown", L("Combat: availability unknown"), L("Combat detection cannot currently be determined. A configured category sound may announce this effect.")
    end
    return "sound", L("Combat: category may be needed"), L("WoW may hide this effect in combat. Custom text may be unavailable; the configured category sound can announce it instead.")
end

local AURA_TRACKING_STATUS = {
    direct = { key = "direct", label = "Direct", color = { 0.35, 0.86, 0.56 },
        help = "WoWraVox can read this aura in combat without a Cooldown Manager signal." },
    ownCast = { key = "ownCast", label = "Own cast", color = { 0.45, 0.76, 0.96 },
        help = "This self-buff spell is known to your current character, so WoWraVox can detect your own cast. An effect from another player may need the selected category cue." },
    tracked = { key = "tracked", label = "CDM tracked", color = { 0.35, 0.82, 0.58 },
        help = "This aura is already assigned to Cooldown Manager Tracked Buffs or Bars. Its active state can serve as a combat signal. Click this row to open Advanced Cooldown Settings." },
    available = { key = "available", label = "Available, not tracked", color = { 1, 0.68, 0.2 },
        help = "Your current class/spec exposes this learned aura in Cooldown Manager, but it is not assigned to Tracked Buffs or Bars yet. Click this row for a prompt, then open Advanced Cooldown Settings and assign it manually. The category cue remains available." },
    unavailable = { key = "unavailable", label = "Category cue", color = { 1, 0.48, 0.34 },
        help = "No matching trackable aura is exposed for this class/spec. If WoW hides the effect, WoWraVox can use the configured category cue; custom text may be unavailable." },
    unlearned = { key = "unlearned", label = "Not learned", color = { 0.68, 0.7, 0.74 },
        help = "Cooldown Manager lists this as an aura for your class/spec, but marks it as not learned. WoWraVox will not suggest tracking it." },
    unknown = { key = "unknown", label = "Status unknown", color = { 0.68, 0.7, 0.74 },
        help = "WoWraVox could not verify this aura's Cooldown Manager eligibility. Learning mode and the configured category cue remain available." },
}

local function auraTrackingPresentation(spellID, rule, statuses)
    local combatState = ns._Aura.combatInfo(spellID, rule)
    if combatState == "spoken" then return AURA_TRACKING_STATUS.direct end
    local status = type(statuses) == "table" and statuses[spellID]
    local key = type(status) == "table" and status.key or status
    return AURA_TRACKING_STATUS[key] or AURA_TRACKING_STATUS.unknown
end

function ns._Aura.addCombatTooltip(spellID, rule, statuses)
    local state, label, explanation = ns._Aura.combatInfo(spellID, rule)
    GameTooltip:AddLine(label, 0.88, 0.75, 0.4, true)
    GameTooltip:AddLine(explanation, 0.8, 0.8, 0.8, true)
    if not rule then return end
    local trackingStatus = auraTrackingPresentation(spellID, rule, statuses)
    local statusColor = trackingStatus.color
    GameTooltip:AddLine(L(trackingStatus.label), statusColor[1], statusColor[2], statusColor[3], true)
    GameTooltip:AddLine(L(trackingStatus.help), 0.8, 0.8, 0.8, true)
    local decision = ns.RuleOutput.Decide(rule, "apply", { spellID = spellID })
    if decision.native.selected then
        local category = decision.native.category
        for _, choice in ipairs(NOTIFICATION_CUE_CHOICES) do
            if choice.value == category then category = L(choice.label); break end
        end
        GameTooltip:AddLine(string.format(L("Application category: %s"), category), 0.9, 0.82, 0.5, true)
        local status = decision.native.status
        local text = status == "registered" and "Category sound registered: it plays instead of custom text, without a duplicate announcement."
            or status == "pending" and "Category sound registration pending. It is not ready yet."
            or status == "failed" and "Category sound registration failed. This effect may remain silent in combat."
            or "Category sound is not currently registered."
        GameTooltip:AddLine(L(text), 0.8, 0.8, 0.8, true)
    elseif trackingStatus.key == "ownCast" and decision.media.native.status ~= "registered" then
        GameTooltip:AddLine(L("No category sound configured for effects received from another player. They may be silent in combat."),
            0.95, 0.65, 0.3, true)
    elseif state ~= "spoken" and state ~= "cast" and decision.media.native.status ~= "registered" then
        GameTooltip:AddLine(L("No category sound configured. This effect may remain silent in combat."), 0.95, 0.65, 0.3, true)
    end
end

function ns._Aura.handleCast(unit, castGUID, castSpellID)
    if unit ~= "player" or not isPublicNumber(castSpellID) then return end
    local hidden = ns._Aura.aurasAreSecret()
    castGUID = ns._Aura.readableString(castGUID)
    local selfBuffStatus = ns._Aura.getSelfBuffStatus(castSpellID)
    -- Only collected for the debug log; every player cast passes here.
    local identityMatches = ns.AuraSoundFallback and ns.AuraSoundFallback.debugEnabled == true and {} or nil
    for _, rule in ipairs(WoWraVoxDB and WoWraVoxDB.auras or {}) do
        if rule.enabled and ns.Profiles.RuleMatchesCurrentSpecialization(rule) then
            local announced = false
            -- An exact cast ID wins over another rank of the same family (20375/20915 are both Seal of Command).
            local exactID
            for _, rawAuraID in ipairs(rule.spellIDs or {}) do
                local auraID = ns._Aura.validIntegerID(rawAuraID)
                if auraID and ns._Aura.castIDFor(rule, auraID) == castSpellID then exactID = auraID; break end
            end
            for _, rawAuraID in ipairs(rule.spellIDs or {}) do
                local auraID = ns._Aura.validIntegerID(rawAuraID)
                if auraID and (auraID == exactID or not exactID
                    and ns.RuleSpellMatches(rule, ns._Aura.castIDFor(rule, auraID), castSpellID)) and not announced then
                    announced = true
                    if identityMatches then identityMatches[#identityMatches + 1] = tostring(rule.id or "?") .. ":" .. tostring(auraID) end
                    if selfBuffStatus ~= "false" then
                        local trackID, now = ns.TrackID(rule, auraID), GetTime()
                        ns._Aura.lastTimelineCasts = ns._Aura.lastTimelineCasts or setmetatable({}, { __mode = "k" })
                        local last = ns._Aura.lastTimelineCasts[rule]
                        if not (last and last.id == trackID and ((castGUID and last.guid == castGUID)
                            or (not castGUID and now - last.at < 0.1))) then
                            ns._Aura.lastTimelineCasts[rule] = { id = trackID, guid = castGUID, at = now }
                            local store = ns.learnedDurations()
                            local duration, _, durationSource = ns.SpellTiming.Effect(rule, auraID, nil, store, trackID)
                            if not duration and auraID ~= trackID then
                                duration, _, durationSource = ns.SpellTiming.Effect(rule, trackID, nil, store, auraID)
                            end
                            ns._Aura.runEvent(auraID, "CAST", { kind = "cast", event = "UNIT_SPELLCAST_SUCCEEDED",
                                duration = duration, durationSource = durationSource }, rule)
                            -- A successful self-buff cast replaces the previous timing, even if the aura is secret.
                            for seenID, state in pairs(activeAuras) do
                                local matched
                                for _, configuredID in ipairs(rule.spellIDs or {}) do
                                    if ns.RuleSpellMatches(rule, configuredID, seenID) then
                                        matched = ns.TrackID(rule, seenID)
                                        break
                                    end
                                end
                                if matched == trackID then
                                    -- A successful cast confirms a new start, but its duration may be learned.
                                    -- Keep the estimate separate from a measured expiration.
                                    state.expirationTime = 0
                                    state.timingEstimated = duration ~= nil or ns._Aura.isPublicTime(state.auraDuration)
                                        and state.auraDuration > 0
                                    state.timingRestored = nil
                                    state.baselineUnknown = false
                                    ns._Aura.clearAuraTiming(seenID)
                                elseif matched and rule.oneEffect then
                                    activeAuras[seenID] = nil
                                    if state.auraInstanceID then auraByInstanceID[state.auraInstanceID] = nil end
                                    ns._Aura.clearEventState(seenID)
                                    ns._Aura.clearAuraTiming(seenID)
                                end
                            end
                            if ns.markerTimers and rule.id then
                                if rule.oneEffect then ns.markerTimers:StopOthers(rule.id, trackID) end
                                ns.markerTimers:Restart(rule.id, trackID, now, true)
                                ns.updateMarkerTimers(rule, auraID, "active", nil, nil, false, false, true, "SELF_CAST")
                            end
                            if ns._Aura.debugOn() then ns.AuraSoundFallback.Log("AURA-REFRESH", string.format(
                                "rule=%s spell=%s cast=%s", tostring(rule.id), tostring(trackID), tostring(castSpellID))) end
                            if hidden and ns._Aura.addonCanSpeak(auraID, rule) then
                                sayAura(auraID, "apply", "UNIT_SPELLCAST_SUCCEEDED", castGUID, rule)
                            end
                        end
                    end
                end
            end
        end
    end
    ns._Aura.logCastDiagnostic(castGUID, castSpellID, selfBuffStatus, identityMatches)
end

local processAura
processAura = function(spellID, isBaseline, sourceEvent)
    if not auraWatchBySpellID[spellID] then return end
    local aura, queryOK = getAura(spellID)
    local state = activeAuras[spellID]
    if not queryOK then
        -- Unreadable in a secret state: a later readable aura must not be spoken as new.
        if isBaseline or ns._Aura.aurasAreSecret() then ns._Aura.unreadableBaselines[spellID] = true end
        if ns.AuraSoundFallback then ns.AuraSoundFallback.LogAura(spellID, "aura-api-unavailable-or-secret", sourceEvent) end
        auraTracker.updateState(spellID, "unknown", nil, state, sourceEvent, isBaseline)
        return
    end

    if aura then
        if ns.AuraSoundFallback then ns.AuraSoundFallback.LogAura(spellID, "aura-readable-present", sourceEvent) end
        local expirationTime, expirationOK = safeAuraField(aura, "expirationTime")
        local auraInstanceID, instanceOK = safeAuraField(aura, "auraInstanceID")
        local stackCount, stackCountOK = safeAuraField(aura, "applications")
        if instanceOK and isPublicNumber(auraInstanceID) and stackCountOK then
            ns._Aura.observeStacks(spellID, stackCount, auraInstanceID, "aura",
                isBaseline or not auraBaselineComplete)
        end
        if not expirationOK or not instanceOK then
            if isBaseline or ns._Aura.aurasAreSecret() then ns._Aura.unreadableBaselines[spellID] = true end
            auraTracker.updateState(spellID, "active", aura, nil, sourceEvent, isBaseline)
            return
        end
        if type(expirationTime) ~= "number" then expirationTime = 0 end

        local lateReadable = ns._Aura.unreadableBaselines[spellID] == true
        ns._Aura.unreadableBaselines[spellID] = nil
        if state then ns._Aura.consumeRead(spellID, sourceEvent) end
        if not state then
            state = { expirationTime = expirationTime, auraInstanceID = auraInstanceID, timingEstimated = false }
            activeAuras[spellID] = state
            if auraInstanceID then auraByInstanceID[auraInstanceID] = spellID end
            if not isBaseline and auraBaselineComplete and not lateReadable then
                sayAura(spellID, "apply", sourceEvent)
            end
        else
            state.baselineUnknown = false
            if state.auraInstanceID and state.auraInstanceID ~= auraInstanceID then
                auraByInstanceID[state.auraInstanceID] = nil
                ns._Aura.clearStackInstance(state.auraInstanceID)
            end
            state.auraInstanceID = auraInstanceID
            state.expirationTime = expirationTime
            state.timingEstimated = false
            state.timingRestored = nil
            if auraInstanceID then auraByInstanceID[auraInstanceID] = spellID end
        end

        ns._Aura.runEvent(spellID, "AURA", { kind = "start", instanceID = auraInstanceID, event = sourceEvent,
            expiration = expirationTime > 0 and expirationTime or nil })
        auraTracker.updateState(spellID, "active", aura, state, sourceEvent, isBaseline)
        return
    end

    -- An empty secret query does not prove expiry, even at a previously known end time:
    -- the effect may have been refreshed while its new timing was hidden.
    if ns._Aura.aurasAreSecret() and ns._Aura.auraSecrecy(spellID) ~= "never" then
        -- Unknown, not absent: if the aura turns readable later (combat ended while it runs) it was applied
        -- while hidden and must not be announced as new then.
        ns._Aura.unreadableBaselines[spellID] = true
        if ns.AuraSoundFallback then ns.AuraSoundFallback.LogAura(spellID, "aura-absent-unknown-secret", sourceEvent) end
        auraTracker.updateState(spellID, "unknown", nil, state, sourceEvent, isBaseline)
        return
    end
    ns._Aura.clearStackSpell(spellID)
    ns._Aura.clearEventState(spellID)
    if state then
        if ns.AuraSoundFallback then ns.AuraSoundFallback.LogAura(spellID, "aura-readable-absent", sourceEvent) end
        activeAuras[spellID] = nil
        if state.auraInstanceID then
            auraByInstanceID[state.auraInstanceID] = nil
            ns._Aura.clearStackInstance(state.auraInstanceID)
        end
        ns._Aura.runEvent(spellID, "AURA", { kind = "remove", instanceID = state.auraInstanceID, event = sourceEvent })
    end
    auraTracker.updateState(spellID, "inactive", nil, nil, sourceEvent, isBaseline)
end

ns._Aura.processAura = processAura

-- Cooldown Manager signal for auras hidden in combat (WoWraVoxTooltip.lua reports the icon's linked spell IDs
-- and whether it is lit). It speaks only while the addon's own reading of the aura is hidden:
-- a readable aura belongs to processAura, so nothing is announced twice.  activeAuras[spellID] is the shared
-- active state, so a start runs once however many icons or hooks report it, with the cast dedupe of
-- shouldAnnounceApply. Every start and removal also goes to ns.auraRun, which decides the end (the first removal
-- counts; a removal long before the end waits ns.AuraRun.REPLACE_WINDOW for a refresh or switch).
-- Times come from the Cooldown Manager first (info = { instanceID, duration, remaining } read off its frames, see
-- WoWraVoxTooltip.lua); saved times and learned durations are only the fallback when it gives nothing.
-- The same spell under a new aura instance is a refresh: its nodes count from now.
function ns._Aura.cdmRestart(spellID)
    if not ns.markerTimers then return end
    for _, rule in ipairs(WoWraVoxDB and WoWraVoxDB.auras or {}) do
        if rule.id and rule.enabled then
            for _, configuredID in ipairs(rule.spellIDs or {}) do
                if ns.RuleSpellMatches(rule, configuredID, spellID) then
                    ns.markerTimers:Restart(rule.id, ns.TrackID(rule, spellID), GetTime())
                    break
                end
            end
        end
    end
end

function ns._Aura.cdmSignal(spellIDs, active, info)
    if type(active) ~= "boolean" then return end
    info = type(info) == "table" and info or {}
    local timing = info.duration and { duration = info.duration } or nil
    if type(spellIDs) ~= "table" then spellIDs = { spellIDs } end
    auraTracker.observeSealMappings(spellIDs, active)
    local spellID = auraTracker.resolveSignalSpellID(spellIDs)
    if not spellID then return end
    local aura, queryOK = getAura(spellID)
    local hidden = not queryOK
    if queryOK and aura == nil then
        -- processAura treats "absent" in a secret context as unknown too; Blizzard's never-secret auras are exempt
        hidden = ns._Aura.aurasAreSecret() and ns._Aura.auraSecrecy(spellID) ~= "never"
    elseif queryOK then
        local _, expirationOK = safeAuraField(aura, "expirationTime")
        local _, instanceOK = safeAuraField(aura, "auraInstanceID")
        hidden = not (expirationOK and instanceOK)
    end
    if not hidden then
        if aura then
            auraTracker.updateState(spellID, "active", aura, activeAuras[spellID], "CDM_SIGNAL",
                info.baseline == true)
        else
            if not active then
                local removedInstance = isPublicNumber(info.instanceID) and info.instanceID or nil
                if removedInstance then ns._Aura.clearStackInstance(removedInstance)
                else ns._Aura.clearStackSpell(spellID) end
            end
            auraTracker.updateState(spellID, "inactive", nil, nil, "CDM_SIGNAL", false)
        end
        return
    end

    local state = activeAuras[spellID]
    local instanceID = isPublicNumber(info.instanceID) and info.instanceID or nil
    if not active then
        ns._Aura.runEvent(spellID, "CDM", { kind = "remove", instanceID = instanceID, event = "CDM_SIGNAL" })
        if not state then
            if instanceID then ns._Aura.clearStackInstance(instanceID) end
            auraTracker.updateState(spellID, "inactive", nil, nil, "CDM_SIGNAL", false)
            return
        end
        if info.source and state.cdmSources then
            state.cdmSources[info.source] = nil
            for _ in pairs(state.cdmSources) do return end -- another CDM frame still reports this aura active
        end
        ns._Aura.clearEventState(spellID)
        activeAuras[spellID] = nil
        if state.auraInstanceID then
            auraByInstanceID[state.auraInstanceID] = nil
            ns._Aura.clearStackInstance(state.auraInstanceID)
        elseif instanceID then
            ns._Aura.clearStackInstance(instanceID)
        end
        if ns.AuraSoundFallback then ns.AuraSoundFallback.LogAura(spellID, "cdm-icon-inactive", "CDM_SIGNAL") end
        auraTracker.updateState(spellID, "inactive", nil, nil, "CDM_SIGNAL", false)
        return
    end
    local wasActive = state ~= nil
    local baseline = info.baseline == true or not auraBaselineComplete
    local duration = ns._Aura.isPublicTime(info.duration) and info.duration > 0 and info.duration or nil
    local remaining = ns._Aura.isPublicTime(info.remaining) and info.remaining >= 0 and info.remaining or nil
    if not duration and state and ns._Aura.isPublicTime(state.auraDuration) and state.auraDuration > 0 then
        local _, conflict, pending = ns.SpellTiming.AuraDurationStatus(spellID)
        if state.timingRestored or not (conflict or pending) then duration = state.auraDuration end
    end
    local saved, savedDuration
    if not state and WoWraVoxDB.settings and WoWraVoxDB.settings.estimatedAuraWarnings ~= false then
        saved, savedDuration = ns._Aura.restoreAuraTiming(spellID)
    end
    duration = duration or savedDuration
    -- A new state or aura instance starts (its start time is known only when seen being set live, not at login or
    -- reload); another report of a running state only adds timing.
    local fresh = not state or instanceID ~= nil and instanceID ~= (state.cdmInstance or state.auraInstanceID)
    local decision = ns._Aura.runEvent(spellID, "CDM", { kind = fresh and "start" or "timing", instanceID = instanceID,
        event = "CDM_SIGNAL", remaining = remaining, duration = duration, setAt = fresh and not baseline and GetTime() or nil,
        expiration = not remaining and saved or nil, quality = not remaining and saved and 3 or nil })
    -- A frame of an aura instance that just ended lights once more: no new application.
    if decision == "stale" and not state then return end
    if not state then
        local expiration = remaining and GetTime() + remaining or saved
        local sources = info.source and setmetatable({ [info.source] = info.instanceID or true }, { __mode = "k" }) or nil
        state = {
            expirationTime = expiration or 0, auraDuration = duration,
            timingEstimated = expiration ~= nil and remaining == nil or (duration ~= nil and remaining == nil),
            timingRestored = saved ~= nil or nil,
            cdmInstance = info.instanceID, cdmSources = sources,
            baselineUnknown = baseline and not expiration,
        }
        activeAuras[spellID] = state
    elseif info.source then
        state.cdmSources = state.cdmSources or setmetatable({}, { __mode = "k" })
        state.cdmSources[info.source] = info.instanceID or true
    end
    local refreshed = wasActive and (info.refresh == true
        or (info.instanceID and state.cdmInstance and state.cdmInstance ~= info.instanceID))
    if refreshed then
        state.cdmInstance = info.instanceID or state.cdmInstance
        state.expirationTime = 0
        state.timingEstimated = duration ~= nil
        state.timingRestored = nil
        state.baselineUnknown = false
        ns._Aura.cdmRestart(spellID)
        if ns._Aura.debugOn() then ns.AuraSoundFallback.Log("AURA-REFRESH", string.format(
            "spell=%s source=CDM instance=%s", tostring(spellID), tostring(info.instanceID))) end
    end
    if remaining then
        state.expirationTime = GetTime() + remaining
        state.timingEstimated = false
        state.timingRestored = nil
        state.baselineUnknown = false
    end
    if duration then state.auraDuration = duration end
    state.cdmInstance = state.cdmInstance or info.instanceID
    if state.baselineUnknown then
        auraTracker.updateState(spellID, "unknown", nil, state, "CDM_SIGNAL", true)
    else
        local currentTiming = timing
        local estimatedState = state.timingEstimated == true and not state.timingRestored
        if not currentTiming and state.auraDuration then
            currentTiming = { duration = state.auraDuration, durationEstimated = estimatedState }
        end
        if currentTiming and state.expirationTime > 0 then
            currentTiming.expirationTime = state.expirationTime
            currentTiming.expirationEstimated = estimatedState
        end
        auraTracker.updateState(spellID, "active", currentTiming, state, "CDM_SIGNAL", baseline)
    end
    -- Lit again right after going dark (ns.auraRun saw a refresh): no new application.
    if wasActive or decision == "refresh" then return end
    -- the icon is proof of a new application: a hidden read of the same moment must not suppress it
    ns._Aura.unreadableBaselines[spellID] = nil
    if ns.AuraSoundFallback then ns.AuraSoundFallback.LogAura(spellID, "cdm-icon-active", "CDM_SIGNAL") end
    if auraBaselineComplete and not info.baseline then sayAura(spellID, "apply", "CDM_SIGNAL") end
end

local function syncAllAuras(isBaseline)
    local profiling = ns.Prof.on
    local started = profiling and ns.Prof.clock()
    rebuildAuraWatches()
    for spellID in pairs(auraWatchBySpellID) do processAura(spellID, isBaseline, isBaseline and "BASELINE_SYNC" or "FULL_SYNC") end
    if isBaseline then auraBaselineComplete = true end
    if profiling then ns.Prof.add("syncAllAuras", ns.Prof.clock() - started) end
end
ns._Aura.syncAllAuras = syncAllAuras
ns._Aura.refreshMarkerSchedules = function()
    for spellID, state in pairs(activeAuras) do
        auraTracker.updateState(spellID, "active", nil, state, "TIMING_SETTING", false)
    end
end

local auraSyncPending = false
local function queueAuraSync()
    if auraSyncPending then return end
    auraSyncPending = true
    C_Timer.After(0.15, function()
        auraSyncPending = false
        syncAllAuras(not auraBaselineComplete)
    end)
end

local function onUnitAuraUpdate(unit, updateInfo)
    if unit ~= "player" then return end
    if type(updateInfo) ~= "table" or (issecrettable and issecrettable(updateInfo)) then
        ns.tryDebugReport("NoteAura", nil, "payload hidden")
        queueAuraSync()
        return
    end

    local isFullUpdate, fullOK = safeAuraField(updateInfo, "isFullUpdate")
    if not fullOK or isFullUpdate then
        ns.tryDebugReport("NoteAura", nil, fullOK and "full update" or "full update (unreadable)")
        queueAuraSync()
        return
    end
    local added, addedOK = safeAuraField(updateInfo, "addedAuras")
    local updated, updatedOK = safeAuraField(updateInfo, "updatedAuraInstanceIDs")
    local removed, removedOK = safeAuraField(updateInfo, "removedAuraInstanceIDs")
    if not (addedOK and updatedOK and removedOK) then
        ns.tryDebugReport("NoteAura", nil, "lists hidden")
        queueAuraSync()
        return
    end

    local affected = {}
    for _, aura in ipairs(type(added) == "table" and added or ns._Aura.EMPTY) do
        local spellID, ok = safeAuraField(aura, "spellId")
        ns.tryDebugReport("NoteAura", ok and isPublicNumber(spellID) and spellID or nil, "added, id hidden")
        if ok and isPublicNumber(spellID) then
            ns.ObserveSpell(spellID, "Your aura")
            if ns.SpellTiming.IsLearning() then
                local source, duration = ns._Aura.observeOwnedAuraDuration(spellID, aura)
                local learnedIDs = type(WoWraVoxProfilesDB) == "table" and WoWraVoxProfilesDB.learnedSpellIDs
                local _, blocked, pending = ns.SpellTiming.AuraDurationStatus(spellID)
                if source == "player" and learnedIDs and learnedIDs[spellID] and not (blocked or pending) then
                    ns.SpellTiming.LearnEffect(spellID, duration, ns.learnedDurations())
                end
            end
            if auraWatchBySpellID[spellID] then affected[spellID] = true end
        elseif not ok then
            queueAuraSync()
        end
    end
    for _, instanceID in ipairs(type(updated) == "table" and updated or ns._Aura.EMPTY) do
        local spellID = isPublicNumber(instanceID) and auraByInstanceID[instanceID]
        if spellID then affected[spellID] = true end
    end
    for _, instanceID in ipairs(type(removed) == "table" and removed or ns._Aura.EMPTY) do
        local spellID = isPublicNumber(instanceID) and auraByInstanceID[instanceID]
        if spellID then affected[spellID] = true end
    end

    local profiling = ns.Prof.on
    local started = profiling and ns.Prof.clock()
    for spellID in pairs(affected) do processAura(spellID, false, "UNIT_AURA") end
    if profiling then ns.Prof.add("processAura(UNIT_AURA)", ns.Prof.clock() - started) end
end

-- Direct read of one slot: one GetInventoryItemID call.
function ns.readEquippedItemID(slotID)
    if not GetInventoryItemID then return nil end
    local ok, itemID = pcall(GetInventoryItemID, "player", slotID)
    if ok and isPublicNumber(itemID) then return itemID end
    return nil
end

-- Scan-scoped equipment snapshot, slots 1..19, read once per ns.scanItemRules (19 reads however many members).
-- equipBySlot[slot] = itemID (nil = empty); equipSlotByItem[itemID] = lowest slot holding it, as the linear
-- search returned before. Both tables are reused (wiped, never reallocated). Only valid while
-- equipSnapshotActive is true: set by ns.readEquipSnapshot, cleared by ns.scanItemRules.
ns.equipBySlot = {}
ns.equipSlotByItem = {}
ns.equipSnapshotActive = false

function ns.readEquipSnapshot()
    local bySlot, slotByItem = ns.equipBySlot, ns.equipSlotByItem
    ns.equipSnapshotActive = false
    for key in pairs(bySlot) do bySlot[key] = nil end
    for key in pairs(slotByItem) do slotByItem[key] = nil end
    for slotID = 1, 19 do
        local itemID = ns.readEquippedItemID(slotID)
        bySlot[slotID] = itemID
        if itemID ~= nil and slotByItem[itemID] == nil then slotByItem[itemID] = slotID end
    end
    ns.equipSnapshotActive = true
end

-- Inside a scan: from the snapshot. Outside (timers, picker, UI): direct read, as before.
function ns.getEquippedItemID(slotID)
    if ns.equipSnapshotActive and type(slotID) == "number" and slotID >= 1 and slotID <= 19 and slotID % 1 == 0 then
        return ns.equipBySlot[slotID]
    end
    return ns.readEquippedItemID(slotID)
end

function ns.findEquippedItemSlot(itemID)
    if ns.equipSnapshotActive and itemID ~= nil then return ns.equipSlotByItem[itemID] end
    for slotID = 1, 19 do
        if ns.getEquippedItemID(slotID) == itemID then return slotID end
    end
    return nil
end

-- Equipment slot IDs 1..19 -> suffix of Blizzard's localized global string (HEADSLOT, TRINKET0SLOT, ...).
ns.SLOT_STRING_KEYS = {
    "HEAD", "NECK", "SHOULDER", "SHIRT", "CHEST", "WAIST", "LEGS", "FEET", "WRIST", "HANDS",
    "FINGER0", "FINGER1", "TRINKET0", "TRINKET1", "BACK", "MAINHAND", "SECONDARYHAND", "RANGED", "TABARD",
}

function ns.slotName(slotID)
    if slotID == 13 then return L("Trinket 1") end
    if slotID == 14 then return L("Trinket 2") end
    local key = ns.SLOT_STRING_KEYS[slotID]
    local name = key and _G[key .. "SLOT"]
    if type(name) == "string" and name ~= "" then return name end
    return string.format(L("Slot %d"), tonumber(slotID) or 0)
end

-- {slot} is resolved at announcement time (ns.itemContext), so the text follows the slot in any language.
function ns.slotDefaultMessage(slotID)
    return "{slot} " .. L("ready")
end

-- itemSwapAt[member] = time a slot member last saw a different item: the cooldown running then is the
-- equip lockout of the new item, not a use, so it never ends in a Ready.
ns.itemSwapAt = setmetatable({}, { __mode = "k" })

function ns.readableCooldownNumber(value)
    return (not issecretvalue or not issecretvalue(value))
        and type(value) == "number" and value == value
        and value ~= math.huge and value ~= -math.huge
end

-- One reused result table: the only caller (checkItemMember) reads it inside the same check and copies
-- the values it keeps (cycle start/end, source string), so no reading table outlives a check.
ns.itemReading = {}

function ns.readItemCooldownSource(source, callback, arg1, arg2)
    local ok, startTime, duration, enabled = pcall(callback, arg1, arg2)
    if not ok then return nil, "call-error" end
    if (issecretvalue and (issecretvalue(startTime) or issecretvalue(duration) or issecretvalue(enabled)))
        or not ns.readableCooldownNumber(startTime) or not ns.readableCooldownNumber(duration)
        or (type(enabled) ~= "boolean" and not ns.readableCooldownNumber(enabled)) then
        return nil, "unreadable"
    end
    local reading = ns.itemReading
    reading.source = source
    reading.startTime = startTime
    reading.duration = duration
    reading.enabled = enabled
    return reading, nil
end

function ns.readEquippedItemCooldown(slotID, itemID)
    local reason
    if GetInventoryItemCooldown then
        local reading, readReason = ns.readItemCooldownSource("inventory", GetInventoryItemCooldown, "player", slotID)
        if reading then return reading end
        reason = readReason
    else
        reason = "api-unavailable"
    end

    if C_Item and C_Item.GetItemCooldown then
        local reading, readReason = ns.readItemCooldownSource("item", C_Item.GetItemCooldown, itemID)
        if reading then return reading end
        reason = readReason or reason
    end
    return nil, reason or "api-unavailable"
end

function ns.logItemDecision(rule, event, reason, slotID, source, member)
    if not (ns.AuraSoundFallback and ns.AuraSoundFallback.debugEnabled == true) then return end
    local key = table.concat({ tostring(rule and rule.id or "?"), member and ns.memberKey(member) or "?",
        tostring(event), tostring(reason), tostring(slotID or "?"), tostring(source or "?") }, ":")
    local now = GetTime()
    if itemDebugDedupe[key] and now - itemDebugDedupe[key] < 1 then return end
    itemDebugDedupe[key] = now
    ns.AuraSoundFallback.Log("ITEM", string.format("rule=%s item=%s slot=%s event=%s source=%s reason=%s",
        tostring(rule and rule.id or "?"), tostring(member and member.itemID or "?"), tostring(slotID or "?"),
        tostring(event), tostring(source or "?"), tostring(reason)))
end

function ns.itemCooldownStateMatches(state, itemID, slotID, reading, cooldownEnd)
    return state and state.itemID == itemID and state.slotID == slotID
        and ns.readableCooldownNumber(state.cycleStart)
        and math.abs(state.cycleStart - reading.startTime) <= 0.25
        and ns.readableCooldownNumber(state.cooldownEnd)
        and math.abs(state.cooldownEnd - cooldownEnd) <= 0.25
end

-- itemCooldownStates[rule][memberKey] = the cooldown cycle of one member; members never share a cycle.
function ns.itemState(rule, key)
    local states = itemCooldownStates[rule]
    return states and states[key] or nil
end

-- state == nil drops that member's cycle (and the rule's table once it is empty).
function ns.setItemState(rule, key, state)
    local states = itemCooldownStates[rule]
    if state == nil and states and states[key] then ns.cooldownCycle(rule, states[key].itemID, nil) end
    if not states then
        if state == nil then return end
        states = {}
        itemCooldownStates[rule] = states
    end
    states[key] = state
    if next(states) == nil then itemCooldownStates[rule] = nil end
end

-- Timeline nodes of item and spell cooldown rules: 0 % = used, 100 % = ready (the existing ready event), inner nodes
-- at a percentage / seconds of the cooldown. The last observed duration is kept for the editor and for
-- explicitly supported cast-anchored cooldowns when the game hides the numeric cooldown snapshot.
do
local rulesByID = {}
local api = {}
for name, fn in pairs(ns.markerTimerApi or {}) do api[name] = fn end
api.emit = function(ruleID, key, markerKey)
    local rule = rulesByID[tostring(ruleID)]
    if not (rule and rule.enabled and ns.Profiles.RuleMatchesCurrentSpecialization(rule)) then return end
    local spellID, ctx = rule.spellID, nil
    if not spellID then ctx = ns.itemContext(key, ns.findEquippedItemSlot(key)) end
    notifyRule(rule, markerKey, rule[markerKey .. "Enabled"] and rule[markerKey .. "Message"] or "", spellID,
        "MARKER_TIMER", markerKey, ctx)
end
api.prepare = function(ruleID, markerKey)
    local rule = rulesByID[tostring(ruleID)]
    local message = rule and rule[markerKey .. "Message"]
    if ns.TTSDuck and rule and rule[markerKey .. "Enabled"] and type(message) == "string" and message ~= "" then
        ns.TTSDuck.Prepare()
    end
end
ns.cooldownTimers = ns.MarkerTimers and ns.MarkerTimers.Create(api)

function ns.learnedCooldowns()
    if type(WoWraVoxProfilesDB) ~= "table" then return nil end
    WoWraVoxProfilesDB.cooldownDurations = type(WoWraVoxProfilesDB.cooldownDurations) == "table"
        and WoWraVoxProfilesDB.cooldownDurations or {}
    return WoWraVoxProfilesDB.cooldownDurations
end

-- Store key of a cooldown: the spell ID of a spell rule, the negative item ID of an item rule.
function ns.cooldownKey(rule, key)
    return rule.spellID and key or -key
end

-- Duration the editor shows for a cooldown rule (override, else the last one seen), estimated flag.
function ns.cooldownDuration(rule)
    if not ns.MarkerTimers then return nil, true end
    local key
    if rule.spellID then
        key = rule.spellID
    else
        local member = ns.itemMembers(rule)[1]
        local itemID = member and (member.slotID and ns.getEquippedItemID(member.slotID) or member.itemID)
        key = itemID and -itemID
    end
    if not key then return nil, true end
    if rule.spellID then
        local fallback = ns.SkillTracking.GetCastCooldown(rule, rule.spellID)
        if fallback then return fallback, true end
    end
    return ns.MarkerTimers.DurationFor(rule, key, nil, ns.learnedCooldowns())
end

-- A cooldown of `key` (spell ID / item ID) runs from `start` for `duration`; start nil = it ended or was reset.
function ns.cooldownCycle(rule, key, start, duration, isEstimate)
    local timers = ns.cooldownTimers
    if not (timers and rule and rule.id and key) then return end
    if not start or #ns.Markers.Intermediate(rule) == 0 then
        timers:Stop(rule.id, key)
        return
    end
    rulesByID[tostring(rule.id)] = rule
    if not isEstimate and ns._Aura.isPublicTime(duration) and duration > 0 then
        ns.MarkerTimers.Learn(ns.learnedCooldowns(), ns.cooldownKey(rule, key), duration)
    end
    local length, estimated = ns.MarkerTimers.DurationFor(rule, ns.cooldownKey(rule, key), duration, ns.learnedCooldowns())
    timers:Update(rule.id, key, {
        active = true, start = start, duration = length, estimated = isEstimate == true or estimated,
        -- A cooldown found already running (login, reload) skips nodes that are in the past.
        baseline = GetTime() - start > 1, markers = rule.markers, signature = ns.markerSignature(rule, rule.markers),
    })
end

function ns.cooldownStopRule(rule)
    if ns.cooldownTimers and rule and rule.id then ns.cooldownTimers:StopOthers(rule.id, nil) end
end
end

function ns.scheduleItemReady(rule, member, state)
    if state.timerEnd == state.cooldownEnd then return end
    state.timerEnd = state.cooldownEnd
    local expectedEnd = state.cooldownEnd
    local key = ns.memberKey(member)
    C_Timer.After(math.max(0.1, expectedEnd - GetTime() + 0.1), function()
        if ns.itemState(rule, key) == state and state.cooldownEnd == expectedEnd then
            state.timerEnd = nil
            ns.checkItemRule(rule)
        end
    end)
end

function ns.checkItemMember(rule, member)
    local key = ns.memberKey(member)
    local slotID, itemID = member.slotID, member.itemID
    if slotID then
        -- Slot member: whatever is equipped there now is the item to watch.
        itemID = ns.getEquippedItemID(slotID)
        if not itemID then
            if ns.itemState(rule, key) then ns.logItemDecision(rule, "check", "slot-empty", slotID, nil, member) end
            ns.setItemState(rule, key, nil)
            return
        end
        if itemID ~= member.itemID then
            ns.followSlotItem(rule, member, itemID)
            ns.logItemDecision(rule, "check", "slot-item-changed", slotID, nil, member)
        end
    else
        if not itemID then return end
        slotID = ns.findEquippedItemSlot(itemID)
        if not slotID then
            if ns.itemState(rule, key) then ns.logItemDecision(rule, "check", "not-equipped", nil, nil, member) end
            ns.setItemState(rule, key, nil)
            return
        end
    end

    local reading, readReason = ns.readEquippedItemCooldown(slotID, itemID)
    local state = ns.itemState(rule, key)
    if not reading then
        -- Guarded: the concatenation would allocate on every scan while the cooldown is unreadable.
        if ns.AuraSoundFallback and ns.AuraSoundFallback.debugEnabled == true then
            ns.logItemDecision(rule, "check", "unreadable-" .. tostring(readReason), slotID, nil, member)
        end
        return
    end

    local now = GetTime()
    if reading.enabled ~= true and reading.enabled ~= 1 then
        ns.logItemDecision(rule, "check", "cooldown-disabled", slotID, reading.source, member)
        return
    end
    local cooldownEnd = reading.startTime + reading.duration
    local active = reading.duration > 0 and reading.startTime > 0 and cooldownEnd > now
    if active then
        if not ns.itemCooldownStateMatches(state, itemID, slotID, reading, cooldownEnd) then
            local swapAt = member.slotID and ns.itemSwapAt[member]
            state = {
                itemID = itemID,
                slotID = slotID,
                cycleStart = reading.startTime,
                cooldownEnd = cooldownEnd,
                source = reading.source,
                -- Equip lockout of a just-swapped item: watched, but never announced.
                notified = swapAt ~= nil and reading.startTime <= swapAt + 2,
            }
            ns.setItemState(rule, key, state)
            ns.logItemDecision(rule, "active", "cycle-start", slotID, reading.source, member)
            -- Start (timeline 0 %): only a use seen as it happened, not a cooldown found running or a swap lockout.
            if not state.notified and now - reading.startTime < 1.5 then
                notifyRule(rule, "used", rule.usedEnabled and rule.usedMessage or "", nil, "ITEM_COOLDOWN_START", "onCooldown",
                    ns.itemContext(itemID, slotID))
            end
        else
            state.source = reading.source
        end
        -- A swap lockout (notified, never announced) is not a real use: no nodes for it.
        if state.notified then ns.cooldownCycle(rule, itemID, nil)
        else ns.cooldownCycle(rule, itemID, state.cycleStart, reading.duration) end
        ns.scheduleItemReady(rule, member, state)
        return
    end

    if not state then
        ns.logItemDecision(rule, "ready", "baseline", slotID, reading.source, member)
        return
    end
    if state.itemID ~= itemID or state.slotID ~= slotID then
        ns.setItemState(rule, key, nil)
        ns.logItemDecision(rule, "ready", "identity-changed", slotID, reading.source, member)
        return
    end
    if state.notified then
        ns.logItemDecision(rule, "ready", "duplicate", slotID, reading.source, member)
        ns.setItemState(rule, key, nil)
        return
    end
    state.notified = true
    ns.logItemDecision(rule, "ready", "confirmed", slotID, reading.source, member)
    notifyRule(rule, "ready", rule.message, nil, "ITEM_COOLDOWN_DONE", "offCooldown", ns.itemContext(itemID, slotID))
    ns.setItemState(rule, key, nil)
end

ns.checkItemRule = function(rule)
    -- ns.itemScanSpecID is set only during ns.scanItemRules; nil (timer path, or spec unknown) makes the rule read it.
    if not rule.enabled or not ns.Profiles.RuleMatchesCurrentSpecialization(rule, ns.itemScanSpecID) then
        if itemCooldownStates[rule] then ns.logItemDecision(rule, "check", "inactive") end
        ns.cooldownStopRule(rule)
        itemCooldownStates[rule] = nil
        return
    end
    for _, member in ipairs(ns.itemMembers(rule)) do ns.checkItemMember(rule, member) end
end

function ns.scanItemRuleList()
    -- Empty item list: nothing to name or check.
    if #WoWraVoxDB.items > 0 then
        -- Once per loaded profile, when item names can be resolved: slot rules are named after their slot.
        if ns.slotNamesChecked ~= WoWraVoxDB then
            ns.slotNamesChecked = WoWraVoxDB
            for _, rule in ipairs(WoWraVoxDB.items) do ns.nameSlotRule(rule) end
            if optionsFrame and optionsFrame:IsShown() then refreshList() end
        end
        -- One spec read per scan instead of one per spec-bound rule. Nil (spec unknown) keeps the per-rule read.
        ns.itemScanSpecID = ns.Profiles and ns.Profiles.GetCurrentSpecialization and ns.Profiles.GetCurrentSpecialization()
        ns.readEquipSnapshot()
        for _, rule in ipairs(WoWraVoxDB.items) do ns.checkItemRule(rule) end
    end
end

function ns.scanItemRules()
    itemScanPending = false
    ns.itemScanLast = GetTime()
    local profiling = ns.Prof.on
    local started = profiling and ns.Prof.clock()
    -- pcall: the snapshot flag and the spec snapshot are cleared even when a rule throws; the error is then re-raised unchanged.
    local ok, err = pcall(ns.scanItemRuleList)
    ns.equipSnapshotActive = false
    ns.itemScanSpecID = nil
    if profiling then ns.Prof.add("scanItemRules", ns.Prof.clock() - started) end
    if not ok then error(err, 0) end
end

-- Event-driven scans run at most once per 0.3 s. A request inside that window waits for the window to
-- end (trailing), so the last request always gets a scan after it. Timers (scheduleItemReady) call
-- ns.checkItemRule directly and never pass through here.
ns.ITEM_SCAN_MIN_INTERVAL = 0.3
function ns.queueItemScan(delay)
    if itemScanPending then return end
    itemScanPending = true
    local wait = delay or 0.1
    if ns.itemScanLast then
        wait = math.max(wait, ns.itemScanLast + ns.ITEM_SCAN_MIN_INTERVAL - GetTime())
    end
    C_Timer.After(wait, ns.scanItemRules)
end

local function scanSkillRules(event)
    local profiling = ns.Prof.on
    local started = profiling and ns.Prof.clock()
    ns.SkillTracking.Scan(WoWraVoxDB and WoWraVoxDB.skills, event)
    if profiling then ns.Prof.add("scanSkillRules", ns.Prof.clock() - started) end
end

ns.SkillTracking.cycle = function(rule, start, duration, estimated)
    ns.cooldownCycle(rule, rule.spellID, start, duration, estimated)
end
ns.SkillTracking.Configure(
    function(rule) return ns.Profiles and ns.Profiles.RuleMatchesCurrentSpecialization(rule) end,
    function(rule, cause, sourceEvent)
        if cause == "onCooldown" then
            notifyRule(rule, "used", rule.usedEnabled and rule.usedMessage or "", rule.spellID, sourceEvent, cause)
        else
            notifyRule(rule, "ready", rule.message, rule.spellID, sourceEvent, cause)
        end
    end,
    L,
    function(spellID, name) if ns.AddLearnedAuraRule then ns.AddLearnedAuraRule(spellID, name) end end,
    function(rule, triggerType) if ns.ApplyLearnedTrigger then ns.ApplyLearnedTrigger(rule, triggerType) end end
)

function ns.RefreshRuleActivationState()
    if not WoWraVoxDB then return end
    ns._Aura.clearActiveState()
    ns._Aura.resetEventState()
    wipe(itemCooldownStates)
    if ns.cooldownTimers then ns.cooldownTimers:Reset() end
    ns.SkillTracking.ResetAll()
    auraBaselineComplete = false
    syncAllAuras(true)
    ns.queueItemScan(0.2)
    scanSkillRules()
    if optionsFrame and optionsFrame:IsShown() then
        refreshList()
        updateDetails()
    end
end

local function getItemInfo(itemID, slotID)
    local name, icon
    if slotID and GetInventoryItemTexture then
        local ok, texture = pcall(GetInventoryItemTexture, "player", slotID)
        if ok then icon = texture end
    end
    if GetItemInfo then
        local ok, itemName, _, _, _, _, _, _, _, _, itemIcon = pcall(GetItemInfo, itemID)
        if ok then
            name = itemName
            icon = icon or itemIcon
        end
    end
    if not name and C_Item and C_Item.GetItemNameByID then
        local ok, itemName = pcall(C_Item.GetItemNameByID, itemID)
        if ok then name = itemName end
    end
    if not icon and C_Item and C_Item.GetItemIconByID then
        local ok, itemIcon = pcall(C_Item.GetItemIconByID, itemID)
        if ok then icon = itemIcon end
    end
    if C_Item and C_Item.RequestLoadItemDataByID then
        pcall(C_Item.RequestLoadItemDataByID, itemID)
    end
    return name or ("Item " .. tostring(itemID)), icon
end

-- A rule whose first member tracks a slot is named after the slot ("Trinket 1"), not after the item that
-- happens to sit there.  Rules saved with the item's name (also the placeholder "Item <id>") are renamed;
-- a name the user typed is kept.  Idempotent.
function ns.nameSlotRule(rule)
    local first = ns.itemMembers(rule)[1]
    if not (first and first.slotID) then return end
    local slotName = ns.slotName(first.slotID)
    -- Older profiles carry the generated "<slot name> ready" text; switch it to the {slot} wildcard.
    -- Any other text is the user's and stays.
    if rule.message == slotName .. " " .. L("ready") then rule.message = ns.slotDefaultMessage(first.slotID) end
    if rule.name == slotName then return end
    local candidates = {}
    for _, itemID in ipairs({ first.itemID or 0, ns.getEquippedItemID(first.slotID) or 0 }) do
        if itemID > 0 then
            candidates[(getItemInfo(itemID, first.slotID))] = true
            candidates["Item " .. itemID] = true
        end
    end
    if rule.name == nil or candidates[rule.name] then rule.name = slotName end
end

-- A slot member saw another item in its slot: follow it (rule icon always, rule name while it was the old
-- item's name - both only for the first member, which stands for the rule), drop the cooldown cycle so the
-- next scan restarts silently, and remember the swap time. Custom messages are kept; the generated
-- "<slot> ready" default is slot-based and needs no change.
function ns.followSlotItem(rule, member, itemID)
    if ns.itemMembers(rule)[1] == member then
        local oldName = member.itemID and getItemInfo(member.itemID)
        local name, icon = getItemInfo(itemID, member.slotID)
        if rule.name == oldName or rule.name == nil then rule.name = name end
        rule.icon = icon or rule.icon
    end
    member.itemID = itemID
    ns.setItemState(rule, ns.memberKey(member), nil)
    ns.itemSwapAt[member] = GetTime()
end

-- Name and icon of the item a member carries right now (a slot member: whatever is equipped there).
-- Third result: the slot the item is worn in right now (nil = not equipped).
function ns.itemMemberInfo(member)
    local worn = member.slotID and ns.getEquippedItemID(member.slotID) or nil
    local itemID = worn or member.itemID
    if not itemID then return nil end
    local slotID = worn and member.slotID or ns.findEquippedItemSlot(itemID)
    local name, icon = getItemInfo(itemID, slotID)
    if not slotID and C_Item and C_Item.GetItemIconByID then
        local ok, texture = pcall(C_Item.GetItemIconByID, itemID)
        icon = ok and texture or nil
    end
    return name, icon, slotID
end

-- Wildcard values for a Ready of one item: its name and the slot it sits in (nil = unknown, wildcard stays).
function ns.itemContext(itemID, slotID)
    return {
        item = itemID and (getItemInfo(itemID, slotID)) or nil,
        slot = slotID and ns.slotName(slotID) or nil,
    }
end

-- Context of a member as it is equipped now; the first member when none is given (preview and Test button).
function ns.itemRuleContext(rule, member)
    member = member or ns.itemMembers(rule)[1]
    if not member then return nil end
    local itemID, slotID = member.itemID, member.slotID
    if slotID then
        itemID = ns.getEquippedItemID(slotID) or itemID
    elseif itemID then
        slotID = ns.findEquippedItemSlot(itemID)
    end
    return ns.itemContext(itemID, slotID)
end

-- Wildcard context for editor previews and tests: items resolve against their first member, aura rules against
-- their first trigger ({spell}), other rules have none.
function ns.previewContext(rule)
    if type(rule.members) == "table" then return ns.itemRuleContext(rule) end
    return type(rule.spellIDs) == "table" and ns._Aura.spellContext(rule.spellIDs[1]) or nil
end

-- A duplicate is the same slot (slot member) or the same fixed item (item member); a slot member's last
-- seen item does not count. skipIndex leaves the member being replaced out of the comparison.
function ns.itemRuleIsDuplicate(rule, itemID, slotID, trackSlot, skipIndex)
    local key = trackSlot and ("s" .. tostring(slotID)) or ("i" .. tostring(itemID))
    for index, member in ipairs(ns.itemMembers(rule)) do
        if index ~= skipIndex and ns.memberKey(member) == key then return true end
    end
    return false
end

-- True while the message is still one the addon generated itself ("<name> ready" or "<slot> ready").
function ns.itemMessageIsGenerated(rule)
    local first = ns.itemMembers(rule)[1]
    return rule.message == (rule.name or L("Item")) .. " " .. L("ready")
        or (first ~= nil and first.slotID ~= nil and rule.message == ns.slotDefaultMessage(first.slotID))
end

-- Points member `index` (default: the first; one past the end appends) at another equipped item.  Rule name
-- and icon follow the first member.  The message follows the item only for a one-member rule while it is
-- still the generated "<name> ready" default (or the rule is an unfilled starter); the member's cooldown cycle
-- is dropped so the next scan restarts silently for the new item.
-- slotID (optional) makes it a slot member (it then tracks whatever sits in that slot); nil = this exact item.
function ns.retargetItemRule(rule, index, itemID, name, icon, slotID)
    if type(rule.members) ~= "table" then rule.members = {} end
    local members = rule.members
    index = math.max(1, math.min(index or 1, #members + 1))
    local followsItem = #members <= 1 and (rule.starter ~= nil or ns.itemMessageIsGenerated(rule))
    if members[index] then ns.setItemState(rule, ns.memberKey(members[index]), nil) end
    members[index] = { itemID = itemID, slotID = slotID }
    if index == 1 then
        rule.name = slotID and ns.slotName(slotID) or name
        rule.icon = icon
    end
    rule.starter = nil
    if followsItem then
        rule.message = slotID and ns.slotDefaultMessage(slotID) or ((name or L("Item")) .. " " .. L("ready"))
    end
end

-- Adds a member ({ itemID } or { slotID, itemID }). Returns true, or false, "duplicate".  The generated default
-- message becomes "{item} ready" when the second member arrives, so every member announces its own name.
function ns.addItemMember(rule, member)
    if ns.itemRuleIsDuplicate(rule, member.itemID, member.slotID, member.slotID ~= nil) then return false, "duplicate" end
    if type(rule.members) ~= "table" then rule.members = {} end
    if #rule.members == 1 and ns.itemMessageIsGenerated(rule) then
        rule.message = "{item} " .. L("ready")
    end
    table.insert(rule.members, member)
    return true
end

-- Removes member `index`; the last one cannot go.  Returns true, or false, "last" | "missing".
function ns.removeItemMember(rule, index)
    local members = ns.itemMembers(rule)
    local member = members[index]
    if not member then return false, "missing" end
    if #members <= 1 then return false, "last" end
    ns.setItemState(rule, ns.memberKey(member), nil)
    table.remove(members, index)
    if index == 1 then
        -- The rule shows its first member: name (while it still was the old item's name) and icon move on.
        local oldName = ns.itemMemberInfo(member)
        local newName, newIcon = ns.itemMemberInfo(members[1])
        if newName and (rule.name == oldName or rule.name == nil) then rule.name = newName end
        rule.icon = newIcon or rule.icon
    end
    return true
end

-- Switches member `index` between "this item" (wantSlot false) and "whatever sits in its slot" (true).
-- Returns true, or false, "not-equipped" | "duplicate" | "missing".
function ns.setItemMemberMode(rule, index, wantSlot)
    local member = ns.itemMembers(rule)[index]
    if not member then return false, "missing" end
    if (member.slotID ~= nil) == wantSlot then return true end
    local itemID, slotID = member.itemID, nil
    if wantSlot then
        slotID = itemID and ns.findEquippedItemSlot(itemID)
        if not slotID then return false, "not-equipped" end
    else
        itemID = ns.getEquippedItemID(member.slotID) or itemID
        if not itemID then return false, "not-equipped" end
    end
    if ns.itemRuleIsDuplicate(rule, itemID, slotID, wantSlot, index) then return false, "duplicate" end
    local generated = #rule.members == 1 and ns.itemMessageIsGenerated(rule)
    ns.setItemState(rule, ns.memberKey(member), nil)
    rule.members[index] = { itemID = itemID, slotID = slotID }
    if generated then
        rule.message = slotID and ns.slotDefaultMessage(slotID) or ((rule.name or L("Item")) .. " " .. L("ready"))
    end
    return true
end

local function voiceName(voiceID)
    for _, voice in ipairs(getVoices()) do
        if voice.voiceID == voiceID then return voice.name end
    end
        return L("System voice")
end

local function setStatus(message, isError)
    if not statusText then return end
    statusText:SetText(L(message or ""))
    if isError then
        statusText:SetTextColor(1, 0.35, 0.25)
    else
        statusText:SetTextColor(0.55, 0.86, 0.62)
    end
end

updatePreviewButtons = function()
    if not testApplyButton then return end
    local canSpeak = C_VoiceChat ~= nil and C_VoiceChat.SpeakText ~= nil
    testApplyButton:SetEnabled(canSpeak == true and trim(ns.formatRuleNotificationMessage(selectedAuraRule, applyMessageBox:GetText())) ~= "")
    testExpireButton:SetEnabled(canSpeak == true and trim(ns.formatRuleNotificationMessage(selectedAuraRule, expireMessageBox:GetText())) ~= "")
    local choosingStarterItem = selectedCategory == "items" and selectedItemRule
        and ns.isEmptyStarter(selectedItemRule)
    local readyRule = selectedItemRule or selectedSkillRule
    testItemButton:SetEnabled(choosingStarterItem == true or (canSpeak == true and readyRule ~= nil
        and trim(ns.formatRuleNotificationMessage(readyRule, readyMessageBox:GetText())) ~= ""))
    if auraEditor.voiceTest then auraEditor.voiceTest:SetEnabled(canSpeak == true and ns.Layout.currentRule() ~= nil) end
    local stackPanel = ns.notificationPanels.stacksReached
    if stackPanel then
        local rule = selectedAura()
        stackPanel.ttsTest:SetEnabled(canSpeak == true and rule ~= nil
            and trim(ns.formatRuleNotificationMessage(rule, stackPanel.ttsMessage:GetText())) ~= "")
    end
    for _, row in pairs(ns.screenControls) do
        if row.preview and row.text then
            local iconChecked = row.iconEnabled and row.iconEnabled:GetChecked()
            local textChecked = row.enabled:GetChecked()
            local hasIcon = ns.isChecked(iconChecked)
            local hasText = (ns.isChecked(textChecked)) and trim(row.text:GetText()) ~= ""
            ns.setScreenPreviewButtonState(row, hasText or hasIcon)
        end
    end
end

local function createLabel(parent, text, template)
    local label = parent:CreateFontString(nil, "OVERLAY", template or "WoWraVoxFontHighlight")
    label:SetText(L(text or ""))
    return label
end

-- GameTooltip reuses its line FontStrings, so a font set on one line sticks to later tooltips: every overridden
-- line is remembered here and handed back to the default tooltip font.
function ns.resetTooltipFonts()
    local lines = ns.tooltipFontLines
    if not lines then return end
    ns.tooltipFontLines = nil
    for _, fontString in ipairs(lines) do
        pcall(fontString.SetFontObject, fontString, GameTooltipText)
    end
end

-- Title, optional wrapped explanation, then optional extra lines { text, r, g, b, font = { path, size, flags } }
-- (text goes through L()). A font override is for lines with characters the default tooltip font draws badly.
function ns.fillHelpTooltip(tooltip, title, explanation, lines)
    ns.resetTooltipFonts()
    tooltip:SetText(L(title), 1, 0.82, 0.2)
    if explanation then tooltip:AddLine(L(explanation), 0.85, 0.88, 0.94, true) end
    for _, entry in ipairs(lines or {}) do
        tooltip:AddLine(L(entry.text), entry.r or 0.85, entry.g or 0.88, entry.b or 0.94, true)
        if entry.font then
            local fontString = _G["GameTooltipTextLeft" .. tooltip:NumLines()]
            if fontString and pcall(fontString.SetFont, fontString, entry.font[1], entry.font[2], entry.font[3] or "") then
                ns.tooltipFontLines = ns.tooltipFontLines or {}
                ns.tooltipFontLines[#ns.tooltipFontLines + 1] = fontString
            end
        end
    end
end

local function addHelpTooltip(widget, title, explanation, lines)
    if not ns.tooltipHideHooked then
        ns.tooltipHideHooked = true
        GameTooltip:HookScript("OnHide", ns.resetTooltipFonts)
    end
    widget:HookScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        ns.fillHelpTooltip(GameTooltip, title, explanation, lines)
        GameTooltip:Show()
    end)
    widget:HookScript("OnLeave", function()
        GameTooltip:Hide()
        ns.resetTooltipFonts()
    end)
end

-- Skin helpers (no-ops unless a texture skin is active). A 1 px rule texture is replaced by an 8 px divider
-- strip centred on it; an icon texture gets a frame holder around it (the frame art has a clear centre).
function ns.skinDivider(line)
    if not ns.Skin.Data() then return end
    local holder = CreateFrame("Frame", nil, line:GetParent())
    holder:SetHeight(8)
    holder:SetPoint("LEFT", line, "LEFT", 0, 0)
    holder:SetPoint("RIGHT", line, "RIGHT", 0, 0)
    line:Hide()
    ns.Skin.Register(holder, "divider")
end

function ns.skinIconFrame(icon)
    if not ns.Skin.Data() then return end
    local holder = CreateFrame("Frame", nil, icon:GetParent())
    holder:SetPoint("TOPLEFT", icon, "TOPLEFT", -2, 2)
    holder:SetPoint("BOTTOMRIGHT", icon, "BOTTOMRIGHT", 2, -2)
    ns.Skin.Register(holder, "iconFrame", { scale = 0.5 })
end

-- kind: skin kind of the panel ("panel" by default); false = the caller registers it later.
local function stylePanel(panel, r, g, b, kind)
    if panel.SetBackdrop then
        panel:SetBackdrop({
            bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
            edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
            tile = true,
            tileSize = 32,
            edgeSize = 16,
            insets = { left = 4, right = 4, top = 4, bottom = 4 },
        })
        panel:SetBackdropColor(r, g, b, 0.97)
        panel:SetBackdropBorderColor(0.52, 0.41, 0.2, 1)
    end
    panel.bg = panel:CreateTexture(nil, "BACKGROUND")
    panel.bg:SetAllPoints()
    panel.bg:SetColorTexture(r, g, b, 1)
    if not panel.texture then
        panel.texture = panel:CreateTexture(nil, "BACKGROUND", nil, 1)
        panel.texture:SetAllPoints()
        panel.texture:SetTexture("Interface\\FrameGeneral\\UI-Background-Marble")
        panel.texture:SetAlpha(0.12)
    end
    panel.corners = panel.corners or {}
    local cornerSize = 6
    for index, point in ipairs({ "TOPLEFT", "TOPRIGHT", "BOTTOMLEFT", "BOTTOMRIGHT" }) do
        local corner = panel.corners[index]
        if not corner then
            corner = panel:CreateTexture(nil, "BORDER")
            panel.corners[index] = corner
        end
        corner:SetTexture("Interface\\Buttons\\WHITE8X8")
        corner:SetSize(cornerSize, cornerSize)
        corner:ClearAllPoints()
        corner:SetPoint(point, panel, point, 0, 0)
        corner:SetColorTexture(0.88, 0.68, 0.24, 0.95)
    end
    local borderColor = { 0.35, 0.29, 0.18, 0.78 }
    panel.lines = {}
    for _, edge in ipairs({ "TOP", "BOTTOM", "LEFT", "RIGHT" }) do
        local line = panel:CreateTexture(nil, "BORDER")
        panel.lines[#panel.lines + 1] = line
        if edge == "TOP" or edge == "BOTTOM" then
            line:SetTexture("Interface\\Buttons\\WHITE8X8")
            line:SetColorTexture(unpack(borderColor))
            line:SetPoint(edge .. "LEFT")
            line:SetPoint(edge .. "RIGHT")
            line:SetHeight(1)
        else
            line:SetColorTexture(0.35, 0.29, 0.18, 0.7)
            line:SetPoint("TOP" .. edge)
            line:SetPoint("BOTTOM" .. edge)
            line:SetWidth(1)
        end
    end
    if kind ~= false then ns.Skin.Register(panel, kind or "panel") end
end

function ns.spellSearch.createBookButton(parent, input)
    local button = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    button:SetSize(94, 30)
    button:SetText(L("Spellbook"))
    addHelpTooltip(button, "Spellbook", "Shift-click a spell in the spellbook to fill this field.")
    button:SetScript("OnClick", function() ns.spellSearch.openBook(input) end)
    ns.Skin.Register(button, "button")
    return button
end

local function createEditBox(parent, width, height)
    local box = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
    box:SetAutoFocus(false)
    box:SetSize(width, height or 24)
    box:SetTextInsets(6, 6, 0, 0)
    box:SetMaxLetters(240)
    box:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    box:SetScript("OnEditFocusLost", function()
        if not editorLoading then saveDetails() end
    end)
    ns.Skin.Register(box, "editbox")
    return box
end
ns.createEditBox = createEditBox

-- Grey hint inside an empty edit box (shows the syntax, e.g. "{spell} ended"); gone as soon as something is typed.
function ns.addPlaceholder(box, text)
    local hint = box:CreateFontString(nil, "OVERLAY", "WoWraVoxFontHighlight")
    hint:SetPoint("LEFT", box, "LEFT", 8, 0)
    hint:SetPoint("RIGHT", box, "RIGHT", -6, 0)
    hint:SetJustifyH("LEFT")
    hint:SetTextColor(0.5, 0.5, 0.5)
    hint:SetText(L(text))
    local function refresh() hint:SetShown((box:GetText() or "") == "") end
    box:HookScript("OnTextChanged", refresh)
    box.placeholder = hint
    refresh()
    return hint
end

local function createVoiceDropdown(parent, point, relativeTo, x, y, onChange)
    local dropdown = CreateFrame("Frame", nil, parent, "UIDropDownMenuTemplate")
    dropdown:SetPoint(point, relativeTo, point, x, y)
    ns.Layout.setDropdownWidth(dropdown, 145)
    UIDropDownMenu_Initialize(dropdown, function(menu, level)
        local voices = getVoices()
        if #voices == 0 then
            local info = UIDropDownMenu_CreateInfo()
            info.text = L("No voice available")
            info.disabled = true
            UIDropDownMenu_AddButton(info, level)
            return
        end
        for _, voice in ipairs(voices) do
            local chosen = voice
            local info = UIDropDownMenu_CreateInfo()
            info.text = chosen.name
            info.value = chosen.voiceID
            info.checked = (selectedCategory == "auras" and selectedAuraRule and selectedAuraRule.voiceID == chosen.voiceID)
                or (selectedCategory == "items" and selectedItemRule and selectedItemRule.voiceID == chosen.voiceID)
                or (selectedCategory == "skills" and selectedSkillRule and selectedSkillRule.voiceID == chosen.voiceID)
            info.func = function()
                onChange(chosen.voiceID, chosen.name)
                UIDropDownMenu_SetSelectedValue(dropdown, chosen.voiceID)
                UIDropDownMenu_SetText(dropdown, chosen.name)
                CloseDropDownMenus()
            end
            UIDropDownMenu_AddButton(info, level)
        end
    end)
    ns.Skin.Register(dropdown, "dropdown")
    return dropdown
end

-- lowText / highText (optional): replace the template's min / max captions ("" hides them).
local function makeVolumeSlider(parent, point, relativeTo, x, y, onChange, minValue, maxValue, valueStep, width, lowText, highText)
    local slider = CreateFrame("Slider", nil, parent, "OptionsSliderTemplate")
    slider:SetPoint(point, relativeTo, point, x, y)
    slider:SetSize(width or 150, 18)
    slider:SetMinMaxValues(minValue or 0, maxValue or 100)
    slider:SetValueStep(valueStep or 5)
    slider:SetObeyStepOnDrag(true)
    slider:SetScript("OnValueChanged", function(self, value)
        if editorLoading then return end
        local snappedValue = valueStep and (minValue or 0) + math.floor((value - (minValue or 0)) / valueStep + 0.5) * valueStep
            or math.floor(value + 0.5)
        onChange(math.max(minValue or 0, math.min(maxValue or 100, snappedValue)))
    end)
    ns.Skin.Register(slider, "sliderTrack")
    ns.Skin.Register(slider, "sliderThumb")
    -- Low/High captions: the template hangs them 3 px up into the track; leave air below it.
    if slider.Low then slider.Low:ClearAllPoints(); slider.Low:SetPoint("TOPLEFT", slider, "BOTTOMLEFT", 0, -6) end
    if slider.High then slider.High:ClearAllPoints(); slider.High:SetPoint("TOPRIGHT", slider, "BOTTOMRIGHT", 0, -6) end
    if lowText and slider.Low then slider.Low:SetText(lowText) end
    if highText and slider.High then slider.High:SetText(highText) end
    return slider
end

local function ruleDisplay(rule, category)
    if category == "items" then return rule.name or (L("Item") .. " " .. tostring(ns.firstItemID(rule))) end
    if category == "skills" then return rule.name or ("Spell " .. tostring(rule.spellID)) end
    if rule.name and rule.name ~= "" then return rule.name end
    local info = rule.spellIDs[1] and getSpellInfo(rule.spellIDs[1])
    local name = info and info.name or L("New aura")
    if #rule.spellIDs > 1 then name = name .. "  +" .. (#rule.spellIDs - 1) end
    return name
end

local function currentRules()
    if selectedCategory == "auras" then return WoWraVoxDB.auras end
    if selectedCategory == "items" then return WoWraVoxDB.items end
    return WoWraVoxDB.skills
end

local function selectRule(rule, category)
    if ns.AuraPresetUI and ns.AuraPresetUI.creationActive then
        ns.AuraPresetUI.finishCreation(true)
    end
    saveDetails()
    if ns.SkillTracking.learning and ns.SkillTracking.learning.rule ~= rule then
        ns.SkillTracking.CancelLearning(L("Rule selection changed."), true)
    end
    ns.Layout.clampEditorScroll(0)
    addRuleMode = false
    selectedCategory = category
    if category == "auras" then
        if selectedAuraRule ~= rule then selectedMarkerKey = "apply" end
        selectedAuraRule = rule
    elseif category == "items" then
        selectedItemRule = rule
    else
        selectedSkillRule = rule
    end
    refreshList()
    updateDetails()
end

local function removeSelectedRule()
    local rules = currentRules()
    local selected
    if selectedCategory == "auras" then selected = selectedAuraRule
    elseif selectedCategory == "items" then selected = selectedItemRule
    else selected = selectedSkillRule end
    if not selected or selected.builtin then return end
    if ns.SkillTracking.learning and ns.SkillTracking.learning.rule == selected then
        ns.SkillTracking.CancelLearning(L("The learned spell rule was removed."), true)
    end
    ns.hideScreenFramesForRule(selected)
    local removedIndex
    for index, rule in ipairs(rules) do
        if rule == selected then
            table.remove(rules, index)
            removedIndex = index
            break
        end
    end
    if selectedCategory == "auras" then
        local tracker = auraTracker.config()
        local sealFamily = tracker.families and tracker.families.seals
        if sealFamily and tostring(sealFamily.ruleID) == tostring(selected.id) then tracker.families.seals = nil end
        ns._Aura.clearActiveState()
        selectedAuraRule = rules[math.min(removedIndex or 1, #rules)]
        rebuildAuraWatches()
        syncAllAuras(true)
        if not selectedAuraRule and WoWraVoxDB.items[1] then
            selectedCategory = "items"
            selectedItemRule = WoWraVoxDB.items[1]
        elseif not selectedAuraRule and WoWraVoxDB.skills[1] then
            selectedCategory = "skills"
            selectedSkillRule = WoWraVoxDB.skills[1]
        end
    elseif selectedCategory == "items" then
        itemCooldownStates[selected] = nil
        selectedItemRule = rules[math.min(removedIndex or 1, #rules)]
        if not selectedItemRule and WoWraVoxDB.auras[1] then
            selectedCategory = "auras"
            selectedAuraRule = WoWraVoxDB.auras[1]
        elseif not selectedItemRule and WoWraVoxDB.skills[1] then
            selectedCategory = "skills"
            selectedSkillRule = WoWraVoxDB.skills[1]
        end
    else
        ns.SkillTracking.ResetRule(selected)
        selectedSkillRule = rules[math.min(removedIndex or 1, #rules)]
        if not selectedSkillRule then
            if WoWraVoxDB.auras[1] then
                selectedCategory = "auras"
                selectedAuraRule = WoWraVoxDB.auras[1]
            elseif WoWraVoxDB.items[1] then
                selectedCategory = "items"
                selectedItemRule = WoWraVoxDB.items[1]
            end
        end
    end
    refreshList()
    updateDetails()
end

function ns.printLearningSaveReminder()
    if DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage("|cffd8b65aWoWraVox:|r " ..
            L("New spell timings learned. Use /reload or log out to save them."))
    end
end

function ns.showLearningSavePrompt()
    if InCombatLockdown and InCombatLockdown() then
        ns.printLearningSaveReminder()
    elseif not (StaticPopup_Show and StaticPopup_Show("WOWRAVOX_SAVE_LEARNING")) then
        ns.printLearningSaveReminder()
    end
end

if StaticPopupDialogs then
    StaticPopupDialogs["WOWRAVOX_SAVE_LEARNING"] = {
        text = L("Reload the interface to save the newly learned spell timings?"),
        button1 = L("Reload UI"),
        button2 = L("Later"),
        OnAccept = function()
            if not ns.reloadUI() then ns.printLearningSaveReminder() end
        end,
        timeout = 0,
        hideOnEscape = true,
    }
    StaticPopupDialogs["WOWRAVOX_BACKGROUND_LEARNING"] = {
        text = L("Enable Self-Improvement? WoWraVox learns spell timings as you play and uses confirmed timings when live data is unavailable. WoW saves progress when you log out or use /reload. You can enable a reminder after dungeons."),
        button1 = L("Enable"),
        button2 = L("Off"),
        button3 = L("Save reminder"),
        OnAccept = function() ns.SpellTiming.SetLearningMode("on") end,
        OnCancel = function(_, _, reason)
            if reason == "clicked" then ns.SpellTiming.SetLearningMode("off") end
        end,
        OnAlt = function() ns.SpellTiming.SetLearningMode("checkpoint") end,
        timeout = 0,
    }
    StaticPopupDialogs["WOWRAVOX_CDM_TRACK_AURA"] = {
        text = "%s",
        button1 = L("Open Advanced Cooldown Settings"),
        button2 = L("Cancel"),
        OnAccept = function()
            local ok, reason = false, "unavailable"
            if ns.AuraCDM and ns.AuraCDM.OpenSettings then ok, reason = ns.AuraCDM.OpenSettings() end
            if not ok and DEFAULT_CHAT_FRAME then
                local message = reason == "combat" and L("Open Advanced Cooldown Settings after combat.")
                    or L("Open Advanced Cooldown Settings from Edit Mode.")
                DEFAULT_CHAT_FRAME:AddMessage("|cffd8b65aWoWraVox:|r " .. message)
            end
        end,
        timeout = 0,
        whileDead = true,
        hideOnEscape = true,
        preferredIndex = 3,
    }
    StaticPopupDialogs["WOWRAVOX_DELETE_RULE"] = {
        text = "%s",
        button1 = YES,
        button2 = NO,
        OnAccept = function(dialog, data)
            data = data or (dialog and dialog.data)
            if type(data) ~= "table" or not WoWraVoxDB then return end
            for _, rule in ipairs(WoWraVoxDB[data.category] or {}) do
                if rule == data.rule then
                    selectRule(data.rule, data.category)
                    removeSelectedRule()
                    return
                end
            end
        end,
        timeout = 0,
        whileDead = true,
        hideOnEscape = true,
        preferredIndex = 3,
    }
end

function ns.MaybeAskAboutSpellLearning()
    if ns.spellLearningAsked or ns.SpellTiming.GetLearningMode() or not StaticPopup_Show then return end
    if InCombatLockdown and InCombatLockdown() then return end
    ns.spellLearningAsked = StaticPopup_Show("WOWRAVOX_BACKGROUND_LEARNING") ~= nil
end

function ns.AddLearnedAuraRule(spellID, name)
    if not (WoWraVoxDB and type(WoWraVoxDB.auras) == "table" and tonumber(spellID)) then return end
    ns.SkillTracking.CancelLearning(nil, true)
    local rule = ns.newAuraRule()
    rule.name = type(name) == "string" and name ~= "" and name or ("Spell " .. tostring(spellID))
    rule.spellIDs = { tonumber(spellID) }
    ns.registerNewRule(rule, "auras")
    table.insert(WoWraVoxDB.auras, rule)
    selectedCategory, selectedAuraRule = "auras", rule
    addRuleMode = false
    rebuildAuraWatches()
    syncAllAuras(true)
    refreshList()
    updateDetails()
    if optionsFrame then optionsFrame:Show() end
    setStatus(L("Learned aura rule created."))
end

-- What the session recorder (Recorder.lua) may do with the rules: list them, add recorded spell IDs to a group,
-- or start a new group from them.
ns.RecorderHost = {
    Rules = function() return WoWraVoxDB and WoWraVoxDB.auras or {} end,
    AddToRule = function(rule, spellIDs)
        if not (type(rule) == "table" and type(rule.spellIDs) == "table" and type(spellIDs) == "table") or rule.builtin then
            return 0
        end
        local known, added = {}, 0
        for _, id in ipairs(rule.spellIDs) do known[id] = true end
        for _, id in ipairs(spellIDs) do
            id = tonumber(id)
            if id and id > 0 and id == math.floor(id) and not known[id] then
                known[id] = true
                table.insert(rule.spellIDs, id)
                added = added + 1
            end
        end
        if added > 0 then
            rebuildAuraWatches()
            syncAllAuras(true)
            refreshList()
            updateDetails()
        end
        return added
    end,
    NewRule = function(name, spellIDs)
        if not (WoWraVoxDB and type(WoWraVoxDB.auras) == "table" and type(spellIDs) == "table") then return nil end
        local ids, seen = {}, {}
        for _, id in ipairs(spellIDs) do
            id = tonumber(id)
            if id and id > 0 and id == math.floor(id) and not seen[id] then
                seen[id] = true
                table.insert(ids, id)
            end
        end
        if #ids == 0 then return nil end
        local rule = ns.newAuraRule()
        rule.name = type(name) == "string" and name ~= "" and name or ("Spell " .. tostring(ids[1]))
        rule.spellIDs = ids
        ns.registerNewRule(rule, "auras")
        table.insert(WoWraVoxDB.auras, rule)
        selectedCategory, selectedAuraRule = "auras", rule
        addRuleMode = false
        rebuildAuraWatches()
        syncAllAuras(true)
        refreshList()
        updateDetails()
        return rule
    end,
}

function ns.ApplyLearnedTrigger(rule, triggerType)
    if not (rule and triggerType) then return end
    -- Learning still reports the two ends separately; a learned start switches the Start output on.
    if triggerType == "onCooldown" then
        rule.usedEnabled = true
        if (rule.usedMessage or "") == "" then rule.usedMessage = rule.name or "" end
    end
    if triggerType == "onCooldown" or triggerType == "offCooldown" then triggerType = "cooldown" end
    local valid = false
    for _, choice in ipairs(ns.SkillTracking.triggerTypes) do
        if choice.value == triggerType then valid = true; break end
    end
    if not valid then return end
    rule.triggerType = triggerType
    ns.SkillTracking.ResetRule(rule)
    if selectedSkillRule == rule and selectedCategory == "skills" then
        local label = ns.SkillTracking.GetTriggerLabel and ns.SkillTracking.GetTriggerLabel(triggerType)
        if auraEditor and auraEditor.skillTriggerDropdown and label then
            UIDropDownMenu_SetSelectedValue(auraEditor.skillTriggerDropdown, triggerType)
            UIDropDownMenu_SetText(auraEditor.skillTriggerDropdown, L(label))
            if optionsFrame and optionsFrame:IsShown() then ns.Layout.layoutEditorFocus(false) end
        end
        scanSkillRules()
    end
    setStatus(L("Spell trigger updated from learning."))
end

function refreshList()
    if not (listScroll and listChild and WoWraVoxDB) then return end
    if ns.SealEcho then ns.SealEcho.RefreshBubbles() end
    local rules = {}
    for _, rule in ipairs(WoWraVoxDB.auras) do table.insert(rules, { rule = rule, category = "auras" }) end
    for _, rule in ipairs(WoWraVoxDB.items) do table.insert(rules, { rule = rule, category = "items" }) end
    for _, rule in ipairs(WoWraVoxDB.skills) do table.insert(rules, { rule = rule, category = "skills" }) end
    local width = math.max(180, listChild:GetWidth() - 6)
    local rowHeight = 72

    local activeRules, inactiveRules = {}, {}
    local currentSpecID = ns.Profiles.GetCurrentSpecialization()
    for _, entry in ipairs(rules) do
        entry.specMatches = ns.Profiles.RuleMatchesCurrentSpecialization(entry.rule, currentSpecID)
        if entry.rule.enabled and entry.specMatches then
            table.insert(activeRules, entry)
        else
            table.insert(inactiveRules, entry)
        end
    end

    ns.listSectionHeaders = ns.listSectionHeaders or {}
    local ordered = {}
    if #rules > 0 then
        table.insert(ordered, { section = "Active", count = #activeRules })
        if not ns.listSectionCollapsed.Active then
            for _, entry in ipairs(activeRules) do table.insert(ordered, entry) end
        end
        table.insert(ordered, { section = "Inactive", count = #inactiveRules })
        if not ns.listSectionCollapsed.Inactive then
            for _, entry in ipairs(inactiveRules) do table.insert(ordered, entry) end
        end
        for _, section in ipairs({ "Active", "Inactive" }) do
            if not ns.listSectionHeaders[section] then
                local header = CreateFrame("Button", nil, listChild)
                header:SetHeight(22)
                header:RegisterForClicks("LeftButtonUp")
                header.arrow = header:CreateFontString(nil, "OVERLAY", "WoWraVoxFontNormalSmall")
                header.arrow:SetSize(14, 18)
                header.arrow:SetPoint("RIGHT", header, "RIGHT", -2, 0)
                header.arrow:SetJustifyH("CENTER")
                header.arrow:SetTextColor(1, 0.82, 0.2)
                header.label = header:CreateFontString(nil, "OVERLAY", "WoWraVoxFontNormalSmall")
                header.label:SetPoint("LEFT", header, "LEFT", 0, 0)
                header.label:SetPoint("RIGHT", header.arrow, "LEFT", -4, 0)
                header.label:SetJustifyH("LEFT")
                header.label:SetTextColor(1, 0.82, 0.2)
                header:SetScript("OnClick", function(self)
                    local key = self.section
                    ns.listSectionCollapsed[key] = not ns.listSectionCollapsed[key]
                    refreshList()
                end)
                ns.listSectionHeaders[section] = header
            end
            ns.listSectionHeaders[section].section = section
        end
    else
        for _, header in pairs(ns.listSectionHeaders) do header:Hide() end
    end

    local position, rowIndex = 4, 0
    for _, entry in ipairs(ordered) do
        if entry.section then
            local header = ns.listSectionHeaders[entry.section]
            header:ClearAllPoints()
            header:SetPoint("TOPLEFT", listChild, "TOPLEFT", 9, -position)
            header:SetWidth(width - 12)
            header.label:SetText(string.format(L(entry.section .. " (%d)"), entry.count))
            header.arrow:SetText(ns.listSectionCollapsed[entry.section] and ">" or "^")
            header:Show()
            position = position + 22 + ns.Layout.GAP_TIGHT
        else
        rowIndex = rowIndex + 1
        local index = rowIndex
        local rule, category = entry.rule, entry.category
        local row = listRows[index]
        if not row then
            row = CreateFrame("Button", nil, listChild, "BackdropTemplate")
            row:SetHeight(rowHeight)
            row:RegisterForClicks("LeftButtonUp")
            row:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
            row:SetBackdropBorderColor(0.22, 0.24, 0.28, 1)
            row.bg = row:CreateTexture(nil, "BACKGROUND")
            row.bg:SetPoint("TOPLEFT", row, "TOPLEFT", 1, -1)
            row.bg:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -1, 1)
            row.bottomEdge = row:CreateTexture(nil, "BORDER")
            row.bottomEdge:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 1, 1)
            row.bottomEdge:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -1, 1)
            row.bottomEdge:SetHeight(1)
            -- Same explicit 1 px edge on top: the 1 px backdrop edge alone dropped the top line of the first row
            -- (bottomEdge was the earlier workaround for the bottom line).
            row.topEdge = row:CreateTexture(nil, "BORDER")
            row.topEdge:SetPoint("TOPLEFT", row, "TOPLEFT", 1, -1)
            row.topEdge:SetPoint("TOPRIGHT", row, "TOPRIGHT", -1, -1)
            row.topEdge:SetHeight(1)
            row.icon = row:CreateTexture(nil, "ARTWORK")
            row.icon:SetSize(36, 36)
            row.icon:SetPoint("LEFT", row, "LEFT", 12, 0)
            row.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
            row.title = row:CreateFontString(nil, "OVERLAY", "WoWraVoxFontHighlightSmall")
            row.title:SetPoint("TOPLEFT", row, "TOPLEFT", 58, -10)
            row.title:SetPoint("RIGHT", row, "RIGHT", -42, 0)
            row.title:SetHeight(30)
            row.title:SetJustifyH("LEFT")
            row.title:SetMaxLines(2)
            row.sub = row:CreateFontString(nil, "OVERLAY", "WoWraVoxFontNormalSmall")
            row.sub:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 58, 10)
            row.sub:SetPoint("RIGHT", row, "RIGHT", -42, 0)
            row.sub:SetJustifyH("LEFT")
            row.sub:SetMaxLines(1)
            row.toggle = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
            row.toggle:SetSize(25, 25)
            row.toggle:SetPoint("TOPRIGHT", row, "TOPRIGHT", -5, -6)
            row.remove = CreateFrame("Button", nil, row, "UIPanelCloseButton")
            row.remove:SetSize(24, 24)
            row.remove:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -5, 6)
            -- Extra tooltip lines for this row; the list loop sets row.tipLines[1] per row (hint or nil).
            row.tipLines = {}
            addHelpTooltip(row, "Edit rule", "Select this rule and show its settings.", row.tipLines)
            addHelpTooltip(row.toggle, "Enable or disable rule", "Toggle this rule without deleting it.")
            addHelpTooltip(row.remove, "Remove rule", "Delete this rule. Built-in rules can be switched off but not deleted.")
            -- Scripts read self.rule/self.category, so they are set once per row frame.
            row:SetScript("OnClick", function(self)
                -- Ctrl-click posts the aura group (or the item rule with its members) as a link into the chat box
                -- instead of selecting it. An item rule without a member (empty starter) is just selected.
                if IsControlKeyDown() and (self.category == "auras"
                    or (self.category == "items" and #ns.itemMembers(self.rule) > 0)) then
                    if self.rule.builtin then
                        setStatus(L("Built-in rules cannot be shared."), true)
                        return
                    end
                    ns.ShareUI.postToChat(self.rule)
                    return
                end
                selectRule(self.rule, self.category)
                if self.category == "items" and ns.isEmptyStarter(self.rule) and ns.BeginItemPicker then
                    ns.BeginItemPicker()
                end
            end)
            row.toggle:SetScript("OnClick", function(self)
                local target = self:GetParent().rule
                local checked = self:GetChecked()
                target.enabled = ns.isChecked(checked)
                if self:GetParent().category == "auras" then
                    rebuildAuraWatches()
                    syncAllAuras(true)
                elseif self:GetParent().category == "items" then
                    itemCooldownStates[target] = nil
                    ns.queueItemScan(0.1)
                else
                    ns.SkillTracking.ResetRule(target)
                    scanSkillRules()
                end
                refreshList()
                updateDetails()
            end)
            row.remove:SetScript("OnClick", function(self)
                local parent = self:GetParent()
                if parent.rule.builtin then return end
                selectRule(parent.rule, parent.category)
                StaticPopup_Show("WOWRAVOX_DELETE_RULE", string.format(L("Delete rule \"%s\"?"), ruleDisplay(parent.rule, parent.category)),
                    nil, { rule = parent.rule, category = parent.category })
            end)
            ns.Skin.Register(row, "listRow")
            ns.Skin.Register(row.toggle, "checkbox")
            ns.Skin.Register(row.remove, "dangerButton")
            ns.skinIconFrame(row.icon)
            listRows[index] = row
        end

        row.rule, row.category = rule, category
        row.tipLines[1] = ((category == "auras" or (category == "items" and #ns.itemMembers(rule) > 0)) and not rule.builtin)
            and { text = "Ctrl-click to post in chat." } or nil
        row:SetWidth(width)
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", listChild, "TOPLEFT", 6, -position)
        position = position + rowHeight + 8
        local selected = (selectedCategory == category)
            and ((category == "auras" and selectedAuraRule == rule)
                or (category == "items" and selectedItemRule == rule)
                or (category == "skills" and selectedSkillRule == rule))
        local active = rule.enabled and entry.specMatches
        local muted = not active
        ns.Skin.SetState(row, "selected", selected)
        if selected then
            row.bg:SetColorTexture(0.31, 0.23, 0.10, 0.95)
            row:SetBackdropColor(0.31, 0.23, 0.10, 0.95)
            row:SetBackdropBorderColor(0.72, 0.55, 0.22, 1)
            row.bottomEdge:SetColorTexture(0.72, 0.55, 0.22, 1)
            row.topEdge:SetColorTexture(0.72, 0.55, 0.22, 1)
        elseif muted then
            row.bg:SetColorTexture(0.075, 0.075, 0.08, 0.95)
            row:SetBackdropColor(0.075, 0.075, 0.08, 0.95)
            row:SetBackdropBorderColor(0.18, 0.19, 0.22, 1)
            row.bottomEdge:SetColorTexture(0.18, 0.19, 0.22, 1)
            row.topEdge:SetColorTexture(0.18, 0.19, 0.22, 1)
        else
            row.bg:SetColorTexture(0.125, 0.125, 0.13, 1)
            row:SetBackdropColor(0.125, 0.125, 0.13, 1)
            row:SetBackdropBorderColor(0.22, 0.24, 0.28, 1)
            row.bottomEdge:SetColorTexture(0.22, 0.24, 0.28, 1)
            row.topEdge:SetColorTexture(0.22, 0.24, 0.28, 1)
        end
        row.icon:SetDesaturated(muted)
        row.icon:SetAlpha(muted and 0.48 or 1)
        row.title:SetTextColor(muted and 0.43 or 1, muted and 0.43 or 1, muted and 0.43 or 1)
        row.sub:SetTextColor(muted and 0.55 or 1, muted and 0.55 or 0.82, muted and 0.55 or 0.2)
        row.toggle:SetAlpha(muted and 0.72 or 1)
        row.remove:SetAlpha(muted and 0.5 or 1)
        row.remove:SetEnabled(not rule.builtin)
        local inactiveReason = not rule.enabled and "Disabled"
            or (not entry.specMatches and (currentSpecID and "Other specialization" or "Specialization unavailable"))
        if category == "auras" then
            local info = rule.spellIDs[1] and getSpellInfo(rule.spellIDs[1])
            row.icon:SetTexture(ns.resolveScreenIcon(rule, "apply") or (info and info.iconID) or "Interface\\Icons\\INV_Misc_QuestionMark")
            local triggerText = rule.applyEnabled and L("Apply") or ""
            if rule.stackThresholdEnabled then
                local stackText = string.format(L("%d stacks"), ns._Aura.stackThreshold(rule))
                triggerText = triggerText .. (triggerText ~= "" and " · " or "") .. stackText
            end
            if rule.expireEnabled then triggerText = triggerText .. (triggerText ~= "" and " · " or "") .. L("Expire") end
            row.sub:SetText(#rule.spellIDs .. " " .. L("triggers") .. " · " .. (triggerText ~= "" and triggerText or L("No trigger"))
                .. (inactiveReason and (" · " .. L(inactiveReason)) or ""))
        elseif category == "items" then
            row.icon:SetTexture(ns.resolveScreenIcon(rule, "ready") or rule.icon or "Interface\\Icons\\INV_Misc_QuestionMark")
            if ns.isEmptyStarter(rule) then
                row.sub:SetText(L("Choose an equipped item") .. (inactiveReason and (" · " .. L(inactiveReason)) or ""))
            else
                local members = ns.itemMembers(rule)
                -- A slot rule is named after its slot, so the line below shows the item sitting there now.
                local slotItemName = #members == 1 and members[1].slotID and rule.name == ns.slotName(members[1].slotID)
                    and (ns.itemMemberInfo(members[1]))
                local sourceText = #members > 1 and string.format(L("%d items"), #members)
                    or slotItemName
                    or (members[1] and members[1].slotID and ns.slotName(members[1].slotID))
                    or ("Item " .. tostring(ns.firstItemID(rule) or 0))
                row.sub:SetText(sourceText .. " · " .. L("Ready") .. (inactiveReason and (" · " .. L(inactiveReason)) or ""))
            end
        else
            local info = rule.spellID and getSpellInfo(rule.spellID)
            row.icon:SetTexture(ns.resolveScreenIcon(rule, "ready") or rule.icon or (info and info.iconID) or "Interface\\Icons\\INV_Misc_QuestionMark")
            row.sub:SetText("Spell ID " .. tostring(rule.spellID) .. " · " .. L("Ready")
                .. (inactiveReason and (" · " .. L(inactiveReason)) or ""))
        end
        row.title:SetText(ruleDisplay(rule, category))
        row.toggle:SetChecked(rule.enabled)
        row:Show()
        end
    end

    for index = rowIndex + 1, #listRows do listRows[index]:Hide() end
    listChild:SetHeight(math.max(1, position + 4))
    if listEmptyText then
        listEmptyText:SetText(L("No rules yet. Use + to add an aura group or item."))
        listEmptyText:SetShown(#rules == 0)
    end
end

-- The list scroll frame's OnSizeChanged can fire several times while the window is laid out:
-- coalesce them into one refreshList per 0.05 s. All other callers keep the synchronous refreshList().
ns.Layout.requestRefreshList = function()
    if ns.Layout.refreshListPending then return end
    ns.Layout.refreshListPending = true
    C_Timer.After(0.05, function()
        ns.Layout.refreshListPending = false
        refreshList()
    end)
end

ns.Layout.notificationPanelHasEnabledChannel = function(panel)
    local ttsChecked = panel.ttsEnabled:GetChecked()
    local soundChecked = panel.soundEnabled:GetChecked()
    local screenChecked = panel.screen.enabled:GetChecked()
    local iconChecked = panel.screen.iconEnabled and panel.screen.iconEnabled:GetChecked()
    return (ns.isChecked(ttsChecked))
        or (ns.isChecked(soundChecked))
        or (ns.isChecked(screenChecked))
        or (ns.isChecked(iconChecked))
end

-- Heading affordance of a collapsible panel: minus/plus chevron on the left, grey hint on the right.
ns.Layout.refreshPanelHeader = function(panel)
    if not panel.headerIndicator then return end
    local expanded = panel.expanded ~= false
    panel.headerIndicator:SetTexture(expanded and "Interface\\Buttons\\UI-MinusButton-Up" or "Interface\\Buttons\\UI-PlusButton-Up")
    panel.headerHint:SetText(L(expanded and "Click to collapse" or "Click to expand"))
    ns.Skin.SetState(panel.headerIndicator, expanded and "expanded" or "collapsed")
    -- Expanded: the panel art alone frames the panel (the header art has its own bottom border); collapsed: header art.
    ns.Skin.SetArtShown(panel.headerButton, not expanded)
end

-- The rule being edited (any category), or nil.
ns.Layout.currentRule = function()
    return selectedCategory == "auras" and selectedAuraRule or selectedCategory == "items" and selectedItemRule
        or selectedCategory == "skills" and selectedSkillRule or nil
end

-- Collapsible panels (panel.collapsible): Application, Expiration and TTS. The state is kept per rule and panel
-- in ns.Layout.panelState; Expiration starts collapsed while no channel is on, the others start expanded.
ns.Layout.ensurePanelState = function(panel, rule)
    if not panel.collapsible then
        panel.expanded = true
        return true
    end
    local states = rule and ns.Layout.panelState[rule]
    if rule and not states then
        states = {}
        ns.Layout.panelState[rule] = states
    end
    if rule and states[panel.key] == nil then
        states[panel.key] = panel.key ~= "expire" or ns.Layout.notificationPanelHasEnabledChannel(panel)
    end
    panel.expanded = not rule or states[panel.key] ~= false
    ns.Layout.refreshPanelHeader(panel)
    return panel.expanded
end

ns.Layout.setPanelExpanded = function(panel, expanded)
    if not panel or not panel.collapsible then return end
    panel.expanded = expanded ~= false
    local rule = ns.Layout.currentRule()
    if rule then
        ns.Layout.panelState[rule] = ns.Layout.panelState[rule] or {}
        ns.Layout.panelState[rule][panel.key] = panel.expanded
    end
    ns.Layout.refreshPanelHeader(panel)
end

ns.Layout.isPanelExpanded = function(panel)
    return not panel.collapsible or panel.expanded ~= false
end

local function layoutScreenRow(row, parent, y, cols)
    if not row then return end
    cols = cols or ns.Layout.getColumns(math.max(1, parent:GetWidth()))
    row.enabled:ClearAllPoints()
    row.enabled:SetPoint("TOPLEFT", parent, "TOPLEFT", ns.Layout.ROW_X, y)
    row.iconEnabled:ClearAllPoints()
    row.iconEnabled:SetPoint("LEFT", row.label, "RIGHT", 8, 0)
    row.iconEnabled:SetSize(24, 24)
    row.iconLabel:ClearAllPoints()
    row.iconLabel:SetPoint("LEFT", row.iconEnabled, "RIGHT", 5, 0)
    row.iconLabel:SetWidth(42)
    row.iconLabel:SetJustifyH("LEFT")
    row.text:ClearAllPoints()
    row.text:SetHeight(30)
    row.text:SetPoint("TOPLEFT", parent, "TOPLEFT", ns.Layout.FIELD_X, y + 1)
    row.preview:ClearAllPoints()
    row.preview:SetPoint("TOPRIGHT", parent, "TOPRIGHT", ns.Layout.RIGHT, y + 1)
    row.preview:SetSize(ns.Layout.BUTTON_W, 30)
    row.text:SetPoint("RIGHT", row.preview, "LEFT", -8, 0)
    row.label:ClearAllPoints()
    -- Second line: swatch (left of column 1, moves no dropdown line) | Font | Size | Style | Anchor button.
    -- The 32 px high dropdown frames are centred on the 26 px swatch, hence y - 33.
    row.color:ClearAllPoints()
    row.color:SetPoint("TOPLEFT", parent, "TOPLEFT", cols.swatch, y - 36)
    ns.Layout.placeDropdown(row.font, parent, cols.col1, y - 33, cols.col1Width)
    ns.Layout.placeDropdown(row.size, parent, cols.col2, y - 33, cols.sizeWidth)
    ns.Layout.placeDropdown(row.style, parent, cols.compact and cols.col1 or cols.col3,
        y - (cols.compact and 68 or 33), cols.styleWidth)
    local textEnabled = row.enabled:GetChecked() == true or row.enabled:GetChecked() == 1
    local optionRow = cols.compact and (textEnabled and y - 68 or y - 36) or y - 36
    row.anchor:ClearAllPoints()
    row.anchor:SetPoint("TOPRIGHT", parent, "TOPRIGHT", ns.Layout.RIGHT, optionRow)
    row.anchor:SetSize(ns.Layout.BUTTON_W, 30)
    row.label:SetPoint("LEFT", row.enabled, "RIGHT", 6, 0)
    row.label:SetWidth(42)
    row.label:SetJustifyH("LEFT")
    local iconRow = cols.compact and (textEnabled and y - 104 or y - 36) or y - 68
    ns.Layout.placeDropdown(row.iconMode, parent, cols.col1, iconRow, 190)
    row.iconButton:ClearAllPoints()
    row.iconButton:SetPoint("TOPLEFT", parent, "TOPLEFT", cols.col1 + 198, iconRow - 2)
    row.iconButton:SetSize(132, 30)
    local iconEnabled = row.iconEnabled:GetChecked() == true or row.iconEnabled:GetChecked() == 1
    local bottom = textEnabled and (cols.compact and 102 or 69) or 30
    if iconEnabled then bottom = math.max(bottom, y - iconRow + 33) end
    local animationY = y - bottom - 4
    row.animationLabel:ClearAllPoints()
    row.animationLabel:SetPoint("TOPLEFT", parent, "TOPLEFT", ns.Layout.ROW_X, animationY - 9)
    ns.Layout.placeDropdown(row.animation, parent, cols.col1, animationY, math.min(200, cols.right - cols.col1))
    if not (textEnabled or iconEnabled) then return -y + 24 end
    if row.animation.screenValue == "popGlow" then
        local glowY = animationY - 38
        local startX = ns.Layout.ROW_X + 6
        local gap = math.min(156, math.floor((cols.right - startX) / #row.glowSliders))
        for index, slider in ipairs(row.glowSliders) do
            slider:ClearAllPoints()
            slider:SetPoint("TOPLEFT", parent, "TOPLEFT", startX + (index - 1) * gap, glowY - 17)
            slider:SetWidth(gap - 16)
        end
        row.glowColor:ClearAllPoints()
        row.glowColor:SetPoint("TOPLEFT", parent, "TOPLEFT", startX + #row.glowSliders * gap, glowY - 15)
        bottom = bottom + 46
    end
    return -y + bottom + 34
end

local function showScreenRow(row, shown)
    if not row then return end
    local textChecked, iconChecked = row.enabled:GetChecked(), row.iconEnabled:GetChecked()
    local textDetails = shown and (ns.isChecked(textChecked))
    local iconDetails = shown and (ns.isChecked(iconChecked))
    local outputDetails = textDetails or iconDetails
    row.enabled:SetShown(shown)
    row.label:SetShown(shown)
    row.iconEnabled:SetShown(shown)
    row.iconLabel:SetShown(shown)
    row.text:SetShown(textDetails)
    row.preview:SetShown(outputDetails)
    row.font:SetShown(textDetails)
    row.size:SetShown(textDetails)
    row.style:SetShown(textDetails)
    row.color:SetShown(textDetails)
    row.iconMode:SetShown(iconDetails)
    row.iconButton:SetShown(iconDetails)
    row.anchor:SetShown(outputDetails)
    row.animation:SetShown(outputDetails)
    row.animationLabel:SetShown(outputDetails)
    local glowDetails = outputDetails and row.animation.screenValue == "popGlow"
    for _, slider in ipairs(row.glowSliders) do slider:SetShown(glowDetails) end
    row.glowColor:SetShown(glowDetails)
end

local function layoutNotificationPanel(panel, y)
    local frame = panel.frame
    local frameWidth = math.max(1, auraEditor:GetWidth() - 16)
    local cols = ns.Layout.getColumns(frameWidth)
    local screenY = -112
    frame:ClearAllPoints()
    frame:SetPoint("TOPLEFT", auraEditor, "TOPLEFT", 8, y)
    frame:SetPoint("TOPRIGHT", auraEditor, "TOPRIGHT", -8, y)
    local lowestControl = layoutScreenRow(panel.screen, frame, screenY, cols)
    local expanded = ns.Layout.isPanelExpanded(panel)
    frame:SetHeight(expanded and lowestControl + 12 or 34)
    panel.heading:ClearAllPoints()
    panel.heading:SetPoint("TOPLEFT", frame, "TOPLEFT", ns.Layout.PAD + (panel.collapsible and 22 or 0), -10) -- 22 = room for the chevron
    if panel.categoryChoice then
        panel.categoryChoice:ClearAllPoints()
        panel.categoryChoice:SetPoint("TOPRIGHT", frame, "TOPRIGHT", ns.Layout.RIGHT, -4)
        ns.Layout.setDropdownWidth(panel.categoryChoice, 142)
        panel.categoryLabel:ClearAllPoints()
        panel.categoryLabel:SetPoint("RIGHT", panel.categoryChoice, "LEFT", -8, 0)
        -- expanded, the fallback dropdown holds the right end of the header row: the hint moves left of it
        panel.headerHint:ClearAllPoints()
        if expanded then
            panel.headerHint:SetPoint("RIGHT", panel.categoryLabel, "LEFT", -12, 0)
        else
            panel.headerHint:SetPoint("RIGHT", panel.headerButton, "RIGHT", ns.Layout.RIGHT, 0)
        end
    end
    panel.ttsEnabled:ClearAllPoints()
    panel.ttsEnabled:SetPoint("TOPLEFT", frame, "TOPLEFT", ns.Layout.ROW_X, -43)
    panel.ttsLabel:ClearAllPoints()
    panel.ttsLabel:SetPoint("LEFT", panel.ttsEnabled, "RIGHT", 6, 0)
    panel.ttsTest:ClearAllPoints()
    panel.ttsTest:SetPoint("TOPRIGHT", frame, "TOPRIGHT", ns.Layout.RIGHT, -42)
    panel.ttsTest:SetSize(ns.Layout.BUTTON_W, 30)
    panel.soundEnabled:ClearAllPoints()
    panel.soundEnabled:SetPoint("TOPLEFT", frame, "TOPLEFT", ns.Layout.ROW_X, -78)
    panel.soundLabel:ClearAllPoints()
    panel.soundLabel:SetPoint("LEFT", panel.soundEnabled, "RIGHT", 6, 0)
    panel.soundTest:ClearAllPoints()
    panel.soundTest:SetPoint("TOPRIGHT", frame, "TOPRIGHT", ns.Layout.RIGHT, -77)
    panel.soundTest:SetSize(ns.Layout.BUTTON_W, 30)
    panel.ttsMessage:ClearAllPoints()
    panel.ttsMessage:SetHeight(30)
    panel.ttsMessage:SetPoint("TOPLEFT", frame, "TOPLEFT", ns.Layout.FIELD_X, -42)
    panel.ttsMessage:SetPoint("RIGHT", panel.ttsTest, "LEFT", -8, 0)
    -- Sound row shares the dropdown columns of the screen row below (col1 = Font, col2 = Size); the last
    -- box (channel) ends at the right edge of the text boxes.
    ns.Layout.placeDropdown(panel.soundChoice, frame, cols.col1, -77, cols.col1Width)
    ns.Layout.placeDropdown(panel.soundChannel, frame, cols.col2, -77, cols.right - cols.col2)
end

function ns.setNotificationPanelShown(panel, shown)
    if not panel then return end
    local expanded = ns.Layout.isPanelExpanded(panel)
    panel.frame:SetShown(shown)
    if panel.categoryChoice then
        panel.categoryChoice:SetShown(shown and expanded)
        panel.categoryLabel:SetShown(shown and expanded)
    end
    if panel.headerButton then panel.headerButton:SetShown(shown and panel.collapsible) end
    local ttsChecked = panel.ttsEnabled:GetChecked()
    local ttsDetails = shown and expanded and (ns.isChecked(ttsChecked))
    panel.ttsEnabled:SetShown(shown and expanded)
    panel.ttsLabel:SetShown(shown and expanded)
    panel.ttsMessage:SetShown(ttsDetails)
    local choosingStarterItem = panel.eventKey == "ready" and selectedCategory == "items"
        and selectedItemRule and ns.isEmptyStarter(selectedItemRule)
    panel.ttsTest:SetShown(ttsDetails or (shown and expanded and choosingStarterItem))
    local soundChecked = panel.soundEnabled:GetChecked()
    local soundDetails = shown and expanded and (ns.isChecked(soundChecked))
    panel.soundEnabled:SetShown(shown and expanded)
    panel.soundLabel:SetShown(shown and expanded)
    panel.soundChoice:SetShown(soundDetails)
    panel.soundChannel:SetShown(soundDetails)
    panel.soundTest:SetShown(soundDetails)
    showScreenRow(panel.screen, shown and expanded)
end

ns.AuraPresetUI = ns.AuraPresetUI or {
    selected = {}, rule = nil, specID = nil, hover = nil, focus = nil, current = nil,
    cards = {}, tiles = {}, headings = {},
    creationActive = false, creationDraft = nil, previousSelection = nil,
}
-- Icon tile (frame incl. 2 px border around the 44 px icon) and the gap between tiles.
ns.AuraPresetUI.TILE_SIZE, ns.AuraPresetUI.TILE_GAP = 48, 6
-- Muted accent per category; the same dark palette as the rest of the window.
ns.AuraPresetUI.ACCENTS = {
    offensive = { 0.74, 0.34, 0.30 }, defensive = { 0.31, 0.47, 0.76 },
    healing = { 0.32, 0.64, 0.42 }, augmentation = { 0.58, 0.40, 0.76 },
}

ns.AuraPresetUI.categoryLabel = function(category)
    if category == "augmentation-offensive" then
        return L("Augmentation Support") .. " · " .. L("Offensive")
    elseif category == "augmentation-defensive" then
        return L("Augmentation Support") .. " · " .. L("Defensive")
    end
    return L(category:sub(1, 1):upper() .. category:sub(2))
end

ns.AuraPresetUI.displayName = function(entry)
    local spellID = tonumber(entry and (entry.auraID or entry.castID))
    if spellID and C_Spell and type(C_Spell.GetSpellName) == "function" then
        local ok, name = pcall(C_Spell.GetSpellName, spellID)
        if ok and (not issecretvalue or not issecretvalue(name)) and type(name) == "string" and name ~= "" then
            return name
        end
    end
    return entry and entry.name or "Preset"
end

-- The category word WoW plays for a catalog category (augmentation-defensive is defensive, the rest offensive).
ns.AuraPresetUI.cueFor = function(category)
    return category == "healing" and "healing"
        or (category == "defensive" or category == "augmentation-defensive") and "defensive"
        or "offensive"
end

-- The predefined cue of one preset effect: externals get a combined cue (offensive/defensive + "Somebody loves
-- you"), other externals "somebody-loves-you"; class effects by catalog category.
ns.AuraPresetUI.cueForEntry = function(entry, package)
    local category = entry and entry.category or package and package.category
    if (package and package.external) or (entry and entry.scope == "external") then
        if category == "offensive" or category == "augmentation-offensive" then return "offensive-external" end
        if category == "defensive" or category == "augmentation-defensive" then return "defensive-external" end
        return "somebody-loves-you"
    end
    return ns.AuraPresetUI.cueFor(category)
end

ns.AuraPresetUI.collectSelected = function(specID, selected)
    local catalog = ns.AuraPresets
    local packages, chosen, hasSelection = {}, {}, false
    if not (catalog and type(catalog.GetPackages) == "function") then return chosen, false end
    for _, package in ipairs(catalog.GetPackages(specID, true)) do
        local entries = {}
        for _, entry in ipairs(package.entries or {}) do
            local available = catalog.GetAvailability(entry)
            if selected and selected[entry.id] and available then
                entries[#entries + 1] = entry
                hasSelection = true
            end
        end
        if #entries > 0 then packages[#packages + 1] = { package = package, entries = entries } end
    end
    return packages, hasSelection
end

-- Pure data: the one group "Create aura" makes from the draft's manual triggers plus every ticked, available
-- effect. rows = manual triggers first, then preset effects (one row per aura ID). Every preset effect brings its
-- own category cue (categoryByAuraID: externals "somebody-loves-you", class effects by catalog category), so the
-- group itself carries none.
ns.AuraPresetUI.pendingGroup = function(specID)
    local ui = ns.AuraPresetUI
    local draft = ui.creationDraft
    local group = { rows = {}, spellIDs = {}, hasPresets = false }
    local seen = {}
    for _, spellID in ipairs(draft and draft.spellIDs or {}) do
        if not seen[spellID] then
            seen[spellID] = true
            local info, state = getSpellInfo(spellID)
            group.spellIDs[#group.spellIDs + 1] = spellID
            group.rows[#group.rows + 1] = {
                id = spellID, manual = true, hint = L("Manual"),
                name = info and info.name or (state == "pending" and L("Loading…") or L("Unknown ID")),
                icon = info and info.iconID or "Interface\\Icons\\INV_Misc_QuestionMark",
            }
        end
    end
    local packages = ui.collectSelected(specID, ui.selected)
    local cues, cueCount, categories, categoryCount, scopes, scopeCount = {}, 0, {}, 0, {}, 0
    local onlyCategory, onlyCue, onlyScope, anyExternal
    for _, selectedPackage in ipairs(packages) do
        local package = selectedPackage.package
        local nameCue, scope = ui.cueFor(package.category), package.external and "Externals" or "Class Specifics"
        if not cues[nameCue] then cues[nameCue], cueCount, onlyCue = true, cueCount + 1, nameCue end
        if not categories[package.category] then
            categories[package.category], categoryCount, onlyCategory = true, categoryCount + 1, package.category
        end
        if not scopes[scope] then scopes[scope], scopeCount, onlyScope = true, scopeCount + 1, scope end
        if package.external then anyExternal = true end
        for _, entry in ipairs(selectedPackage.entries) do
            group.hasPresets = true
            -- Cast and aura ID of one effect are one trigger: remember which cast stands for the aura.
            if type(entry.castID) == "number" and entry.castID ~= entry.auraID then
                group.castByAuraID = group.castByAuraID or {}
                group.castByAuraID[entry.auraID] = entry.castID
            end
            local cue = ui.cueForEntry(entry, package)
            group.categoryByAuraID = group.categoryByAuraID or {}
            group.categoryByAuraID[entry.auraID] = group.categoryByAuraID[entry.auraID] or cue
            if not seen[entry.auraID] then
                seen[entry.auraID] = true
                group.spellIDs[#group.spellIDs + 1] = entry.auraID
                group.rows[#group.rows + 1] = {
                    id = entry.auraID, entryID = entry.id, name = ui.displayName(entry), icon = ui.iconFor(entry),
                    hint = ns._Aura.cueLabel(cue), category = package.category, cue = cue,
                }
            end
        end
    end
    if #packages == 1 then group.presetID = "aura-preset:" .. packages[1].package.id end
    if #packages > 0 and not anyExternal and specID then group.specializationIDs = { specID } end

    local single = #group.rows == 1 and not group.rows[1].manual and group.rows[1] or nil
    local cueWord = cueCount == 1 and ns._Aura.cueLabel(onlyCue) or nil
    -- Preset groups say the name of whichever aura fired ({spell}); a manual-only group keeps its plain text.
    group.applyMessage = group.hasPresets and "{spell}" or L("Aura")
    local draftName = draft and draft.name
    if draftName and draftName ~= "" and draftName ~= L("New aura group") then
        group.name = draftName
    elseif not group.hasPresets then
        group.name = draftName or L("New aura group")
    elseif single then
        group.name = single.name
    elseif cueCount == 1 and scopeCount == 1 then
        group.name = L(onlyScope) .. " · "
            .. (categoryCount == 1 and ui.categoryLabel(onlyCategory) or cueWord)
    else
        group.name = L("Preset group")
    end
    return group
end

-- "Create aura": the draft becomes the one new rule (manual triggers plus all ticked preset effects).
ns.AuraPresetUI.createGroup = function()
    local ui = ns.AuraPresetUI
    local rule = ui.creationDraft
    if not (ui.creationActive and rule) then return end
    local specID = ns.Profiles and ns.Profiles.GetCurrentSpecialization and ns.Profiles.GetCurrentSpecialization()
    local group = ui.pendingGroup(specID)
    if group.hasPresets then
        rule.name = group.name
        rule.spellIDs = group.spellIDs
        rule.castByAuraID = group.castByAuraID
        rule.categoryByAuraID = group.categoryByAuraID
        rule.enabled = true
        rule.alertCategory = "none"
        rule.expireCategory = "none"
        rule.applyEnabled = true
        rule.applyMessage = group.applyMessage
        rule.expireEnabled = false
        rule.expireMessage = ""
        rule.expireSoundEnabled = false
        rule.expireSoundMediaName = nil
        rule.expireSoundKitID = DEFAULT_NOTIFICATION_SOUND_KIT
        rule.expireSoundChannel = "Master"
        if rule.screenProfiles then rule.screenProfiles.expire = ns.newScreenProfile(false, "") end
        rule.oneEffect = false
        rule.presetID = group.presetID
        rule.specializationIDs = group.specializationIDs
    end
    ns.registerNewRule(rule, "auras")
    table.insert(WoWraVoxDB.auras, rule)
    ns.Layout.editorState[rule] = { section = "sources", outputTab = "timeMarks", markerKey = "apply", sourceScroll = 0 }
    ui.finishCreation(false)
    addRuleMode = false
    selectedCategory, selectedAuraRule = "auras", rule
    rebuildAuraWatches()
    syncAllAuras(true)
    refreshList()
    updateDetails()
    setStatus(L("Aura group created."))
end

ns.AuraPresetUI.accentFor = function(category)
    local key = tostring(category):match("^augmentation") and "augmentation" or category
    return ns.AuraPresetUI.ACCENTS[key] or ns.AuraPresetUI.ACCENTS.offensive
end

ns.AuraPresetUI.iconFor = function(entry)
    local spellID = tonumber(entry and (entry.auraID or entry.castID))
    if spellID and C_Spell then
        if type(C_Spell.GetSpellTexture) == "function" then
            local ok, icon = pcall(C_Spell.GetSpellTexture, spellID)
            if ok and (type(icon) == "number" or type(icon) == "string")
                and (not issecretvalue or not issecretvalue(icon)) then
                return icon
            end
        end
        if type(C_Spell.GetSpellInfo) == "function" then
            local ok, info = pcall(C_Spell.GetSpellInfo, spellID)
            if ok and type(info) == "table" and (not issecrettable or not issecrettable(info)) then
                local iconID = info.iconID
                if (type(iconID) == "number" or type(iconID) == "string")
                    and (not issecretvalue or not issecretvalue(iconID)) then
                    return iconID
                end
            end
        end
    end
    return "Interface\\Icons\\INV_Misc_QuestionMark"
end

-- Pure data for the preset chooser (no widgets): sections -> packages -> entries, plus the flat items[id] lookup.
-- Nothing is selected until the player ticks it; an entry that is not available is never selected.
ns.AuraPresetUI.model = function(specID)
    local ui, catalog = ns.AuraPresetUI, ns.AuraPresets
    local model = { sections = {}, items = {}, selectedCount = 0 }
    if not (catalog and type(catalog.GetPackages) == "function") then return model end
    local categoryOrder = {
        offensive = 1, defensive = 2, healing = 3,
        ["augmentation-offensive"] = 4, ["augmentation-defensive"] = 5,
    }
    local packages = catalog.GetPackages(specID, true)
    table.sort(packages, function(a, b)
        if a.external ~= b.external then return not a.external end
        local ao = categoryOrder[a.category] or 99
        local bo = categoryOrder[b.category] or 99
        if ao ~= bo then return ao < bo end
        return a.id < b.id
    end)
    local sectionByKey = {}
    for _, package in ipairs(packages) do
        local key = package.external and "Externals" or "Class Specifics"
        local section = sectionByKey[key]
        if not section then
            section = { key = key, title = L(key), packages = {} }
            sectionByKey[key] = section
            model.sections[#model.sections + 1] = section
        end
        local label = ui.categoryLabel(package.category)
        local count = #(package.entries or {})
        local pkg = {
            id = package.id, package = package, category = package.category, external = package.external == true,
            label = label, count = count, blocked = 0, entries = {}, anyAvailable = false, allSelected = true,
            accent = ui.accentFor(package.category),
        }
        for _, entry in ipairs(package.entries or {}) do
            local available, reason = catalog.GetAvailability(entry)
            local selectable = catalog.IsSelectable(entry)
            if not selectable then pkg.blocked = pkg.blocked + 1 end
            local castMap
            if type(entry.castID) == "number" and entry.castID ~= entry.auraID then
                castMap = { castByAuraID = { [entry.auraID] = entry.castID } }
            end
            local item = {
                entry = entry, id = entry.id, name = ui.displayName(entry), icon = ui.iconFor(entry),
                category = package.category, categoryLabel = label,
                available = available == true, selectable = selectable == true,
                -- Blocked entries show a player-facing sentence, never the internal source-review note.
                reason = (not available) and L(selectable and reason or "Blocked pending source review.") or nil,
                strong = catalog.IsStrong and catalog.IsStrong(entry) == true or false,
                sourceCount = entry.sourceCount or 0,
                canSpeak = ns._Aura.addonCanSpeak(entry.auraID, castMap) == true,
                combatText = select(3, ns._Aura.combatInfo(entry.auraID, castMap)),
            }
            item.selected = item.available and ui.selected[entry.id] == true
            if item.available then
                pkg.anyAvailable = true
                if not item.selected then pkg.allSelected = false end
            end
            if item.selected then model.selectedCount = model.selectedCount + 1 end
            pkg.entries[#pkg.entries + 1] = item
            model.items[item.id] = item
        end
        if not pkg.anyAvailable then pkg.allSelected = false end
        pkg.title = label .. " · " .. string.format(L(count == 1 and "%d effect" or "%d effects"), count)
            .. (pkg.blocked > 0 and string.format(L(" (%d blocked)"), pkg.blocked) or "")
        section.packages[#section.packages + 1] = pkg
    end
    return model
end

-- Click on a tile: available effects toggle; any click makes it the effect the detail bar keeps showing.
ns.AuraPresetUI.toggleEntry = function(item)
    local ui = ns.AuraPresetUI
    if not item then return end
    ui.focus = item.id
    if item.available then ui.selected[item.id] = not (ui.selected[item.id] == true) end
end

-- Package switch: selects every available effect of the package, or clears them when all are selected.
ns.AuraPresetUI.togglePackage = function(pkg)
    local ui = ns.AuraPresetUI
    if not pkg then return end
    local value = not pkg.allSelected
    for _, item in ipairs(pkg.entries) do
        if item.available then ui.selected[item.id] = value end
    end
end

-- Texts of the detail bar for one model item (nil = nothing hovered or clicked yet).
ns.AuraPresetUI.describe = function(item)
    if not item then
        return { name = "", meta = "", output = "", hint = L("Hover or click an effect for details.") }
    end
    local parts = { item.categoryLabel }
    if item.selectable then
        parts[#parts + 1] = item.strong and L("Strong") or string.format(L("Basic (%d sources)"), item.sourceCount)
    end
    if item.available then
        local condition = item.entry.talentCondition or {}
        parts[#parts + 1] = condition.kind == "selected-talent" and L("Talent selected")
            or condition.kind == "spell-known" and L("Spell known") or L("No talent needed")
    else
        parts[#parts + 1] = item.reason
    end
    return {
        name = item.name, meta = table.concat(parts, " · "), hint = "",
        output = item.combatText,
    }
end

ns.AuraPresetUI.updateDetail = function()
    local ui = ns.AuraPresetUI
    local detail = ui.detail
    if not detail then return end
    local id = ui.hover or ui.focus
    local item = id and ui.current and ui.current.items[id] or nil
    local text = ui.describe(item)
    detail.icon:SetShown(item ~= nil)
    if item then detail.icon:SetTexture(item.icon) end
    detail.name:SetText(text.name)
    detail.meta:SetText(text.meta)
    detail.output:SetText(text.output)
    detail.hint:SetText(text.hint)
end

ns.AuraPresetUI.applyTile = function(tile)
    local item = tile.item
    if not item then return end
    local r, g, b = 0.22, 0.22, 0.25
    if item.selected then
        r, g, b = 1, 0.82, 0.2
    elseif not item.available then
        r, g, b = 0.15, 0.15, 0.17
        if tile.hovered then r, g, b = 0.3, 0.3, 0.33 end
    elseif tile.hovered then
        r, g, b = 0.88, 0.9, 0.96
    end
    tile.border:SetColorTexture(r, g, b, 1)
    local shade = item.available and 1 or 0.4
    tile.icon:SetDesaturated(not item.available)
    tile.icon:SetVertexColor(shade, shade, shade)
    tile.check:SetShown(item.selected)
    tile.checkBg:SetShown(item.selected)
    tile.lock:SetShown(not item.available)
end

ns.AuraPresetUI.makeTile = function()
    local ui = ns.AuraPresetUI
    local tile = CreateFrame("Button", nil, ui.child)
    tile:SetSize(ui.TILE_SIZE, ui.TILE_SIZE)
    tile.border = tile:CreateTexture(nil, "BACKGROUND")
    tile.border:SetAllPoints()
    tile.border:SetColorTexture(0.22, 0.22, 0.25, 1)
    tile.icon = tile:CreateTexture(nil, "ARTWORK")
    tile.icon:SetPoint("TOPLEFT", tile, "TOPLEFT", 2, -2)
    tile.icon:SetPoint("BOTTOMRIGHT", tile, "BOTTOMRIGHT", -2, 2)
    tile.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    tile.checkBg = tile:CreateTexture(nil, "OVERLAY")
    tile.checkBg:SetSize(16, 16)
    tile.checkBg:SetPoint("BOTTOMRIGHT", tile, "BOTTOMRIGHT", -2, 2)
    tile.checkBg:SetColorTexture(0, 0, 0, 0.7)
    tile.check = tile:CreateTexture(nil, "OVERLAY", nil, 1)
    tile.check:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
    tile.check:SetSize(22, 22)
    tile.check:SetPoint("CENTER", tile.checkBg, "CENTER", 0, 0)
    tile.lock = tile:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    tile.lock:SetPoint("CENTER", tile, "CENTER", 0, 0)
    tile.lock:SetText("×")
    tile.lock:SetTextColor(0.9, 0.35, 0.3)
    tile:SetScript("OnEnter", function(self)
        self.hovered = true
        if self.item then ui.hover = self.item.id end
        ui.applyTile(self)
        ui.updateDetail()
        if GameTooltip and self.item then
            local item = self.item
            local entry = item.entry or {}
            local spellID = tonumber(entry.auraID) or tonumber(entry.castID)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            -- Real spell tooltip; plain name only when the spell cannot be resolved.
            local shown = spellID and pcall(GameTooltip.SetSpellByID, GameTooltip, spellID)
            if not shown then GameTooltip:SetText(item.name) end
            if spellID then
                local castRule = { castByAuraID = { [spellID] = entry.castID or spellID } }
                local _, label, explanation = ns._Aura.combatInfo(spellID, castRule)
                GameTooltip:AddLine(label, 0.88, 0.75, 0.4, true)
                GameTooltip:AddLine(explanation, 0.8, 0.8, 0.8, true)
            end
            if not item.available and item.reason then
                GameTooltip:AddLine(item.reason, 0.9, 0.35, 0.3, true)
            end
            GameTooltip:Show()
        end
    end)
    tile:SetScript("OnLeave", function(self)
        self.hovered = false
        if self.item and ui.hover == self.item.id then ui.hover = nil end
        ui.applyTile(self)
        ui.updateDetail()
        if GameTooltip then GameTooltip:Hide() end
    end)
    tile:SetScript("OnClick", function(self)
        if not self.item then return end
        ui.toggleEntry(self.item)
        ui.refresh()
    end)
    ui.tiles[#ui.tiles + 1] = tile
    return tile
end

ns.AuraPresetUI.makeCard = function()
    local ui = ns.AuraPresetUI
    local card = CreateFrame("Frame", nil, ui.child, "BackdropTemplate")
    card:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
    card:SetBackdropColor(0.085, 0.09, 0.105, 1)
    card:SetBackdropBorderColor(0.24, 0.21, 0.15, 1)
    card.accent = card:CreateTexture(nil, "ARTWORK")
    card.accent:SetPoint("TOPLEFT", card, "TOPLEFT", 1, -1)
    card.accent:SetPoint("BOTTOMLEFT", card, "BOTTOMLEFT", 1, 1)
    card.accent:SetWidth(4)
    card.title = createLabel(card, "", "WoWraVoxFontNormal")
    card.title:SetPoint("LEFT", card, "TOPLEFT", 16, -19)
    card.title:SetJustifyH("LEFT")
    card.toggle = CreateFrame("Button", nil, card, "UIPanelButtonTemplate")
    card.toggle:SetSize(96, 22)
    card.toggle:SetPoint("TOPRIGHT", card, "TOPRIGHT", -8, -8)
    ns.Skin.Register(card.toggle, "button")
    ui.cards[#ui.cards + 1] = card
    return card
end

-- Draws the model: one wide card per package (accent bar, title, select switch) with a wrapping tile grid.
ns.AuraPresetUI.draw = function(model)
    local ui = ns.AuraPresetUI
    if not (ui.scroll and ui.child) then return end
    local width = ui.scroll:GetWidth() or 0
    ui.drawnWidth = width
    local cardWidth = math.max(320, width - 4)
    ui.child:SetWidth(cardWidth)
    for _, frame in ipairs(ui.cards) do frame:Hide() end
    for _, frame in ipairs(ui.tiles) do frame:Hide() end
    for _, frame in ipairs(ui.headings) do frame:Hide() end
    local pitch = ui.TILE_SIZE + ui.TILE_GAP
    local columns = math.max(1, math.floor((cardWidth - 16 - 12 + ui.TILE_GAP) / pitch))
    local y, cardIndex, tileIndex, headingIndex = -2, 0, 0, 0
    for _, section in ipairs(model.sections) do
        headingIndex = headingIndex + 1
        local heading = ui.headings[headingIndex]
        if not heading then
            heading = ui.child:CreateFontString(nil, "OVERLAY", "WoWraVoxFontNormal")
            heading:SetTextColor(1, 0.82, 0.2)
            heading:SetJustifyH("LEFT")
            ui.headings[headingIndex] = heading
        end
        heading:ClearAllPoints()
        heading:SetPoint("TOPLEFT", ui.child, "TOPLEFT", 2, y)
        heading:SetText(section.title)
        heading:Show()
        y = y - 24
        for _, pkg in ipairs(section.packages) do
            cardIndex = cardIndex + 1
            local card = ui.cards[cardIndex] or ui.makeCard()
            local rows = math.max(1, math.ceil(#pkg.entries / columns))
            local height = 40 + rows * pitch - ui.TILE_GAP + 10
            card:ClearAllPoints()
            card:SetPoint("TOPLEFT", ui.child, "TOPLEFT", 0, y)
            card:SetSize(cardWidth, height)
            card.accent:SetColorTexture(pkg.accent[1], pkg.accent[2], pkg.accent[3], 1)
            card.title:SetText(pkg.title)
            card.toggle:SetText(pkg.allSelected and L("Clear") or L("Select all"))
            card.toggle:SetEnabled(pkg.anyAvailable)
            card.toggle:SetScript("OnClick", function()
                ui.togglePackage(pkg)
                ui.refresh()
            end)
            card:Show()
            for index, item in ipairs(pkg.entries) do
                tileIndex = tileIndex + 1
                local tile = ui.tiles[tileIndex] or ui.makeTile()
                local column, row = (index - 1) % columns, math.floor((index - 1) / columns)
                tile:SetParent(card)
                tile:ClearAllPoints()
                tile:SetPoint("TOPLEFT", card, "TOPLEFT", 16 + column * pitch, -(40 + row * pitch))
                tile.item = item
                tile.hovered = ui.hover == item.id
                tile.icon:SetTexture(item.icon)
                ui.applyTile(tile)
                tile:Show()
            end
            y = y - height - 8
        end
        y = y - 4
    end
    ui.child:SetHeight(math.max(1, -y + 4))
end

-- Widgets of the chooser live in the creation view's preset panel (built once with it).
ns.AuraPresetUI.build = function(panel)
    local ui = ns.AuraPresetUI
    ui.label = createLabel(panel, "PRESETS", "GameFontNormalLarge")
    ui.label:SetPoint("TOPLEFT", panel, "TOPLEFT", ns.Layout.PAD, -14)
    ui.label:SetTextColor(1, 0.82, 0.2)
    ui.countLabel = createLabel(panel, "", "WoWraVoxFontNormal")
    ui.countLabel:SetPoint("TOPRIGHT", panel, "TOPRIGHT", ns.Layout.RIGHT, -17)
    ui.countLabel:SetJustifyH("RIGHT")

    ui.scroll = CreateFrame("ScrollFrame", nil, panel, "UIPanelScrollFrameTemplate")
    ui.scroll:SetPoint("TOPLEFT", panel, "TOPLEFT", 10, -44)
    ui.scroll:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -27, 90)
    ui.child = CreateFrame("Frame", nil, ui.scroll)
    ui.child:SetSize(1, 1)
    ui.scroll:SetScrollChild(ui.child)
    ui.scroll:HookScript("OnSizeChanged", function(self, width)
        ui.child:SetWidth(math.max(1, width - 4))
        if ui.creationActive and ui.drawnWidth ~= width then ui.refresh() end
    end)
    ns.Skin.Register(ui.scroll, "scrollTrack")
    ns.Skin.Register(ui.scroll, "scrollThumb")

    -- Fixed detail bar: hovered effect, else the last clicked one, else a hint.
    local detail = CreateFrame("Frame", nil, panel, "BackdropTemplate")
    detail:SetPoint("BOTTOMLEFT", panel, "BOTTOMLEFT", 10, 10)
    detail:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -10, 10)
    detail:SetHeight(72)
    detail:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
    detail:SetBackdropColor(0.045, 0.05, 0.065, 1)
    detail:SetBackdropBorderColor(0.3, 0.25, 0.15, 1)
    detail.icon = detail:CreateTexture(nil, "ARTWORK")
    detail.icon:SetSize(40, 40)
    detail.icon:SetPoint("LEFT", detail, "LEFT", 14, 0)
    detail.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    detail.name = createLabel(detail, "", "GameFontNormalLarge")
    detail.name:SetPoint("TOPLEFT", detail, "TOPLEFT", 66, -9)
    detail.name:SetPoint("RIGHT", detail, "RIGHT", -12, 0)
    detail.name:SetJustifyH("LEFT")
    detail.name:SetMaxLines(1)
    detail.meta = createLabel(detail, "", "WoWraVoxFontHighlightSmall")
    detail.meta:SetPoint("TOPLEFT", detail.name, "BOTTOMLEFT", 0, -5)
    detail.meta:SetPoint("RIGHT", detail, "RIGHT", -12, 0)
    detail.meta:SetJustifyH("LEFT")
    detail.meta:SetMaxLines(1)
    detail.output = createLabel(detail, "", "WoWraVoxFontHighlightSmall")
    detail.output:SetPoint("TOPLEFT", detail.meta, "BOTTOMLEFT", 0, -4)
    detail.output:SetPoint("RIGHT", detail, "RIGHT", -12, 0)
    detail.output:SetJustifyH("LEFT")
    detail.output:SetMaxLines(1)
    detail.output:SetTextColor(0.72, 0.78, 0.86)
    detail.hint = createLabel(detail, "", "GameFontDisable")
    detail.hint:SetPoint("LEFT", detail, "LEFT", 16, 0)
    ui.detail = detail
end

ns.AuraPresetUI.refresh = function()
    local ui = ns.AuraPresetUI
    if not ui.creationActive then return end
    local rule = selectedAura()
    local catalog = ns.AuraPresets
    if not (rule and catalog and type(catalog.GetPackages) == "function") then return end
    local specID = ns.Profiles and ns.Profiles.GetCurrentSpecialization and ns.Profiles.GetCurrentSpecialization()
    if ui.rule ~= rule or ui.specID ~= specID then
        ui.selected, ui.rule, ui.specID, ui.hover, ui.focus = {}, rule, specID, nil, nil
    end
    local model = ui.model(specID)
    ui.current = model
    ui.draw(model)
    ui.updateDetail()
    if ui.countLabel then ui.countLabel:SetText(string.format(L("%d selected"), model.selectedCount)) end
    ui.refreshOverview()
end

local function layoutSharedEditor(isAura)
    if ns.AuraPresetUI and ns.AuraPresetUI.creationActive then return end
    ns.Layout.layoutEditorFocus(isAura)
end

ns.Layout.EDITOR_HEADER_H = 102
ns.Layout.EDITOR_SECTION_H = 52 -- 2 x TAB_FILL_INSET (6) + 2 x FACE_INSET (4) + title 16 + summary 14 + slack
ns.Layout.EDITOR_SECTION_GAP = 4

ns.Layout.hidePanelOutline = function(panel)
    if not panel then return end
    if panel.SetBackdropBorderColor then panel:SetBackdropBorderColor(0, 0, 0, 0) end
    for _, edge in ipairs(panel.lines or {}) do edge:Hide() end
    for _, corner in ipairs(panel.corners or {}) do corner:Hide() end
end

ns.Layout.updateEditorSectionButton = function(button, selected)
    button.selected = selected == true
    button.bg:SetColorTexture(
        button.selected and 0.22 or button.hovered and 0.12 or 0.045,
        button.selected and 0.16 or button.hovered and 0.105 or 0.052,
        button.selected and 0.075 or button.hovered and 0.075 or 0.064, 1)
    button.title:SetTextColor(
        button.selected and 1 or button.hovered and 0.94 or 0.74,
        button.selected and 0.84 or button.hovered and 0.8 or 0.7,
        button.selected and 0.34 or button.hovered and 0.52 or 0.58)
    button.summary:SetTextColor(
        button.selected and 0.92 or button.hovered and 0.8 or 0.57,
        button.selected and 0.84 or button.hovered and 0.75 or 0.62,
        button.selected and 0.7 or button.hovered and 0.64 or 0.68)
    for _, edge in ipairs(button.edges) do
        edge:SetColorTexture(
            button.selected and 0.92 or button.hovered and 0.58 or 0.32,
            button.selected and 0.68 or button.hovered and 0.46 or 0.27,
            button.selected and 0.2 or button.hovered and 0.25 or 0.18, 1)
        if edge.horizontal then edge:SetHeight(button.selected and 2 or 1)
        else edge:SetWidth(button.selected and 2 or 1) end
    end
end

ns.Layout.captureEditorState = function(rule)
    if not auraEditor then return end
    rule = rule or ns.Layout.currentRule()
    if not rule then return end
    local state = ns.Layout.editorState[rule] or {}
    state.section = auraEditor.activeSection or state.section or "sources"
    state.outputTab = auraEditor.outputTab or state.outputTab or "timeMarks"
    state.markerKey = selectedMarkerKey
    state.sourceScroll = triggerScroll and triggerScroll:GetVerticalScroll() or state.sourceScroll or 0
    state.timelineSpellID = ns.timeline and ns.timeline.spellID or nil
    ns.Layout.editorState[rule] = state
end

ns.Layout.restoreEditorState = function(rule)
    if not (rule and auraEditor) then return end
    local state = ns.Layout.editorState[rule]
    auraEditor.activeSection = state and state.section or "output"
    local echo = ns.SealEcho and ns.SealEcho.IsPreset(rule)
    auraEditor.outputTab = state and state.outputTab or (echo and "stacks" or rule.spellIDs and "timeMarks" or "ready")
    if rule and rule.spellIDs and auraEditor.outputTab ~= "stacks" then auraEditor.outputTab = "timeMarks" end
    if rule and not rule.spellIDs and auraEditor.outputTab ~= "used" then auraEditor.outputTab = "ready" end
    selectedMarkerKey = state and state.markerKey or "apply"
    if ns.timeline then ns.timeline.spellID = state and state.timelineSpellID or nil end
    if ns.SelectedMarkerKey then ns.SelectedMarkerKey(rule) end
end

ns.Layout.selectEditorSection = function(section)
    if not auraEditor.sectionButtons or not auraEditor.sectionButtons[section] then return end
    saveDetails()
    auraEditor.activeSection = section
    ns.Layout.captureEditorState()
    ns.Layout.clampEditorScroll(0)
    layoutSharedEditor(selectedCategory == "auras")
end

ns.Layout.selectAuraOutputTab = function(tab)
    if not (selectedAura() and auraEditor.eventTabs and auraEditor.eventTabs[tab]) then return end
    saveDetails()
    auraEditor.activeSection, auraEditor.outputTab = "output", tab
    if tab == "timeMarks" and ns.SelectedMarkerKey then ns.SelectedMarkerKey(selectedAuraRule) end
    ns.Layout.captureEditorState(selectedAuraRule)
    ns.Layout.clampEditorScroll(0)
    layoutSharedEditor(true)
end

ns.Layout.layoutEditorFocus = function(isAura)
    if ns.AuraPresetUI and ns.AuraPresetUI.creationActive then return end
    local width = math.max(1, detailPanel:GetWidth())
    local viewportHeight = math.max(1, editorScroll:GetHeight())
    local rule = ns.Layout.currentRule()
    local echo = isAura and ns.SealEcho and ns.SealEcho.IsPreset(rule)
    local section = auraEditor.activeSection or "sources"
    local isItem = selectedCategory == "items"
    local isSkill = selectedCategory == "skills"
    local header = auraEditor.rulePanel
    header:ClearAllPoints()
    header:SetPoint("TOPLEFT", detailPanel, "TOPLEFT", 3, -3)
    header:SetPoint("TOPRIGHT", detailPanel, "TOPRIGHT", -3, -3)
    header:SetHeight(ns.Layout.EDITOR_HEADER_H)
    auraEditor.ruleIcon:ClearAllPoints()
    auraEditor.ruleIcon:SetSize(44, 44)
    auraEditor.ruleIcon:SetPoint("TOPLEFT", header, "TOPLEFT", ns.Layout.PAD, -39)
    ruleNameBox:ClearAllPoints()
    ruleNameBox:SetPoint("TOPLEFT", header, "TOPLEFT", 78, -42)
    local activeX = math.max(320, width - 244)
    ruleNameBox:SetWidth(math.max(160, activeX - 86))
    ruleEnabledCheck:ClearAllPoints()
    ruleEnabledCheck:SetPoint("TOPLEFT", header, "TOPLEFT", activeX, -38)
    auraEditor.enabledLabel:ClearAllPoints()
    auraEditor.enabledLabel:SetPoint("LEFT", ruleEnabledCheck, "RIGHT", 4, 0)
    auraEditor.exportButton:ClearAllPoints()
    auraEditor.exportButton:SetPoint("LEFT", auraEditor.enabledLabel, "RIGHT", 10, 0)
    auraEditor.exportButton:SetSize(74, 24)
    auraEditor.specFilter:ClearAllPoints()
    auraEditor.specFilter:SetPoint("TOPRIGHT", header, "TOPRIGHT", ns.Layout.RIGHT + ns.Layout.DD_INSET_R, -8)
    auraEditor.specFilterLabel:ClearAllPoints()
    auraEditor.specFilterLabel:SetPoint("RIGHT", auraEditor.specFilter, "LEFT", -6, 0)

    local rowTop = ns.Layout.EDITOR_HEADER_H + 3 + ns.Layout.GAP_TIGHT -- the header panel starts 3 px below the top
    local rowWidth = math.max(1, (width - 24 - 2 * ns.Layout.EDITOR_SECTION_GAP) / 3)
    for index, key in ipairs({ "sources", "output", "tts" }) do
        local button = auraEditor.sectionButtons[key]
        button:ClearAllPoints()
        button:SetPoint("TOPLEFT", detailPanel, "TOPLEFT", 8 + (index - 1) * (rowWidth + ns.Layout.EDITOR_SECTION_GAP), -rowTop)
        button:SetSize(rowWidth, ns.Layout.EDITOR_SECTION_H)
        ns.Layout.updateEditorSectionButton(button, section == key)
        button.title:SetText(L(key == "sources" and "Sources" or key == "output" and "Trigger & Output" or "TTS"))
    end
    local sourceCount = isAura and selectedAuraRule and #(selectedAuraRule.spellIDs or {})
        or isItem and selectedItemRule and #ns.itemMembers(selectedItemRule) or isSkill and selectedSkillRule and 1 or 0
    auraEditor.sectionButtons.sources.summary:SetText(isAura and string.format(L("%d triggers"), sourceCount)
        or isItem and string.format(L("%d items"), sourceCount)
        or isSkill and L("Spellbook trigger") or "")
    auraEditor.sectionButtons.output.summary:SetText(isAura
        and L(auraEditor.outputTab == "stacks" and "At stacks" or "Timeline")
        or (isItem or (isSkill and selectedSkillRule and selectedSkillRule.triggerType == "cooldown")) and L("Timeline")
        or isSkill and L(auraEditor.outputTab == "used" and "Used" or "Ready") or L("Ready"))
    auraEditor.sectionButtons.tts.summary:SetText(rule and (voiceName(rule.voiceID) .. " · " .. tostring(rule.volume) .. "%") or "")

    local navHeight = rowTop + ns.Layout.EDITOR_SECTION_H + ns.Layout.GAP
    editorScroll:ClearAllPoints()
    editorScroll:SetPoint("TOPLEFT", detailPanel, "TOPLEFT", 6, -navHeight)
    editorScroll:SetPoint("BOTTOMRIGHT", detailPanel, "BOTTOMRIGHT", -6, 6)
    auraEditor:SetWidth(math.max(1, editorScroll:GetWidth() - 4))
    auraEditor:SetHeight(viewportHeight)

    local showTrackingLegend = isAura and not addRuleMode
    local sourceTop = isAura and 100 or 70
    local sourceFooter = showTrackingLegend and 27 or 8
    local sourceRowsHeight = (isAura or isItem) and math.max(1, sourceCount * ns.Layout.MEMBER_ROW_H) or 1
    local sourceScrollHeight = math.min(sourceRowsHeight, math.max(1, viewportHeight - sourceTop - sourceFooter))
    local sourcePanelHeight = isSkill and 58 or sourceTop + sourceScrollHeight + sourceFooter
    triggerPanel:ClearAllPoints()
    triggerPanel:SetPoint("TOPLEFT", auraEditor, "TOPLEFT", 8, 0)
    triggerPanel:SetPoint("TOPRIGHT", auraEditor, "TOPRIGHT", -8, 0)
    triggerPanel:SetHeight(sourcePanelHeight)
    triggerPanel:SetShown(section == "sources")
    triggerLabel:ClearAllPoints()
    triggerLabel:SetPoint("TOPLEFT", triggerPanel, "TOPLEFT", ns.Layout.PAD, -10)
    triggerHelpButton:ClearAllPoints()
    triggerHelpButton:SetPoint("LEFT", triggerLabel, "RIGHT", 6, 0)
    triggerHelpButton:SetShown(isAura)
    triggerInputBox:ClearAllPoints()
    triggerInputBox:SetPoint("TOPLEFT", triggerPanel, "TOPLEFT", ns.Layout.FIELD_X, -13)
    triggerInputBox:SetPoint("RIGHT", isAura and triggerInputBox.bookButton or triggerAddButton, "LEFT", -8, 0)
    triggerInputBox.bookButton:ClearAllPoints()
    triggerInputBox.bookButton:SetPoint("RIGHT", auraEditor.skillLearnButton, "LEFT", -6, 0)
    triggerInputBox.bookButton:SetShown(isAura and section == "sources")
    triggerAddButton:ClearAllPoints()
    triggerAddButton:SetSize(ns.Layout.BUTTON_W, 30)
    triggerAddButton:SetPoint("TOPRIGHT", triggerPanel, "TOPRIGHT", ns.Layout.RIGHT, -13)
    auraEditor.skillLearnButton:ClearAllPoints()
    auraEditor.skillLearnButton:SetSize(isAura and 76 or ns.Layout.BUTTON_W, 30)
    if isAura then
        auraEditor.skillLearnButton:SetPoint("RIGHT", triggerAddButton, "LEFT", -6, 0)
    else
        auraEditor.skillLearnButton:SetPoint("TOPRIGHT", triggerPanel, "TOPRIGHT", ns.Layout.RIGHT, -13)
    end
    triggerStatus:ClearAllPoints()
    triggerStatus:SetPoint("TOPLEFT", triggerPanel, "TOPLEFT", ns.Layout.PAD, isAura and -76 or -51)
    triggerStatus:SetPoint("RIGHT", triggerPanel, "RIGHT", ns.Layout.RIGHT, 0)
    triggerInputBox:SetShown(isAura and section == "sources")
    triggerPlaceholder:SetShown(isAura and trim(triggerInputBox:GetText()) == "" and section == "sources")
    triggerAddButton:SetShown((isAura or isItem) and section == "sources")
    triggerStatus:SetShown((isAura or isItem) and section == "sources")
    triggerScroll:ClearAllPoints()
    triggerScroll:SetPoint("TOPLEFT", triggerPanel, "TOPLEFT", 10, -sourceTop)
    triggerScroll:SetPoint("TOPRIGHT", triggerPanel, "TOPRIGHT", -27, -sourceTop)
    triggerScroll:SetHeight(sourceScrollHeight)
    triggerLegendLine:SetShown(showTrackingLegend and section == "sources")
    triggerScroll:SetShown((isAura or isItem) and section == "sources")
    if triggerScroll.ScrollBar then
        triggerScroll.ScrollBar:SetShown(sourceRowsHeight > sourceScrollHeight)
    end
    triggerScroll.backdrop = triggerPanel
    if auraEditor.oneEffectCheck then
        auraEditor.oneEffectCheck:SetShown(isAura and selectedAuraRule and not selectedAuraRule.builtin and section == "sources")
        auraEditor.oneEffectLabel:SetShown(isAura and selectedAuraRule and not selectedAuraRule.builtin and section == "sources")
        auraEditor.oneEffectCheck:ClearAllPoints()
        auraEditor.oneEffectCheck:SetPoint("TOPLEFT", triggerPanel, "TOPLEFT", ns.Layout.PAD, -49)
        auraEditor.oneEffectLabel:ClearAllPoints()
        auraEditor.oneEffectLabel:SetPoint("LEFT", auraEditor.oneEffectCheck, "RIGHT", 2, 0)
    end
    local showSkill = isSkill and section == "sources"
    local showAuraLearn = isAura and section == "sources" and selectedAuraRule and not selectedAuraRule.builtin
    local learning = ns.SkillTracking.learning
    local showAuraProgress = showAuraLearn and learning and learning.rule == selectedAuraRule
        and (learning.phase == "waiting" or learning.phase == "observing")
    auraEditor.skillSpellLabel:SetShown(showSkill)
    auraEditor.skillSpellText:SetShown(showSkill)
    auraEditor.skillChangeSpell:SetShown(showSkill)
    auraEditor.skillLearnButton:SetShown(showAuraLearn == true)
    auraEditor.skillLearningStatus:SetShown(showAuraProgress == true)
    if showAuraProgress then triggerStatus:Hide() end
    auraEditor.skillLearningStatus:ClearAllPoints()
    auraEditor.skillLearningStatus:SetPoint("TOPLEFT", triggerPanel, "TOPLEFT", ns.Layout.PAD, -76)
    auraEditor.skillLearningStatus:SetPoint("RIGHT", triggerPanel, "RIGHT", -ns.Layout.PAD, 0)
    if isSkill then
        auraEditor.skillSpellLabel:SetPoint("TOPLEFT", triggerPanel, "TOPLEFT", ns.Layout.PAD, -22)
        auraEditor.skillChangeSpell:SetPoint("TOPRIGHT", triggerPanel, "TOPRIGHT", ns.Layout.RIGHT, -13)
        auraEditor.skillSpellText:SetPoint("LEFT", triggerPanel, "TOPLEFT", ns.Layout.FIELD_X, -22)
        auraEditor.skillSpellText:SetPoint("RIGHT", auraEditor.skillChangeSpell, "LEFT", -8, 0)
    end
    if isItem then
        triggerLabel:SetText(L("ITEMS"))
    else
        triggerLabel:SetText(L("TRIGGERS"))
        triggerLabel:SetShown(isAura and section == "sources")
    end

    local panels = ns.notificationPanels
    for _, panel in ipairs({ panels.apply, panels.expire, panels.beforeExpire, panels.ready, panels.used, panels.stacksReached }) do
        if panel then ns.setNotificationPanelShown(panel, false) end
    end
    if ns.timeline and ns.timeline.frame then ns.timeline.frame:Hide() end
    auraEditor.voicePanel:ClearAllPoints()
    auraEditor.voicePanel:SetPoint("TOPLEFT", auraEditor, "TOPLEFT", 8, 0)
    auraEditor.voicePanel:SetPoint("TOPRIGHT", auraEditor, "TOPRIGHT", -8, 0)
    auraEditor.voicePanel:SetShown(section == "tts")
    for _, control in ipairs(auraEditor.voice.controls or {}) do control:SetShown(section == "tts") end
    auraEditor.voiceHeading:ClearAllPoints()
    auraEditor.voiceHeading:SetPoint("TOPLEFT", auraEditor.voicePanel, "TOPLEFT", ns.Layout.PAD, -10)
    local voicePanelWidth = math.max(1, auraEditor:GetWidth() - 16)
    local voiceCols = ns.Layout.getVoiceColumns(voicePanelWidth)
    local narrowVoice = voicePanelWidth < 860
    if narrowVoice then
        local left, right, gap = ns.Layout.PAD, voicePanelWidth + ns.Layout.RIGHT, 16
        local available = math.max(1, right - left)
        voiceCols.voice, voiceCols.voiceWidth = left, available
        voiceCols.volume, voiceCols.volumeWidth = left, math.floor((available - gap) / 2)
        voiceCols.speed = left + voiceCols.volumeWidth + gap
        voiceCols.speedWidth = available - voiceCols.volumeWidth - gap
    end
    local voiceLabelY = narrowVoice and -78 or -32
    local voiceControlY = narrowVoice and -91 or -44
    auraEditor.voiceLabel:ClearAllPoints()
    auraEditor.voiceLabel:SetPoint("TOPLEFT", auraEditor.voicePanel, "TOPLEFT", voiceCols.voice, -32)
    auraEditor.volumeLabel:ClearAllPoints()
    auraEditor.volumeLabel:SetPoint("TOPLEFT", auraEditor.voicePanel, "TOPLEFT", voiceCols.volume, voiceLabelY)
    auraEditor.speedLabel:ClearAllPoints()
    auraEditor.speedLabel:SetPoint("TOPLEFT", auraEditor.voicePanel, "TOPLEFT", voiceCols.speed, voiceLabelY)
    ns.Layout.placeDropdown(voiceDropdown, auraEditor.voicePanel, voiceCols.voice, -44, voiceCols.voiceWidth)
    volumeSlider:ClearAllPoints()
    volumeSlider:SetPoint("TOPLEFT", auraEditor.voicePanel, "TOPLEFT", voiceCols.volume, voiceControlY)
    volumeSlider:SetWidth(math.max(48, voiceCols.volumeWidth - ns.Layout.VALUE_W - 8))
    volumeValue:ClearAllPoints()
    volumeValue:SetPoint("LEFT", volumeSlider, "RIGHT", 8, 0)
    auraEditor.speedSlider:ClearAllPoints()
    auraEditor.speedSlider:SetPoint("TOPLEFT", auraEditor.voicePanel, "TOPLEFT", voiceCols.speed, voiceControlY)
    auraEditor.speedSlider:SetWidth(math.max(48, voiceCols.speedWidth - ns.Layout.VALUE_W - 8))
    auraEditor.speedValue:ClearAllPoints()
    auraEditor.speedValue:SetPoint("LEFT", auraEditor.speedSlider, "RIGHT", 8, 0)
    auraEditor.voiceTest:ClearAllPoints()
    auraEditor.voiceTest:SetPoint("TOPLEFT", auraEditor.voicePanel, "TOPLEFT", ns.Layout.PAD, narrowVoice and -128 or -82)
    local voicePanelHeight = (narrowVoice and 128 or 82) + 24 + 12
    auraEditor.voicePanel:SetHeight(voicePanelHeight)

    auraEditor.eventTabBar:ClearAllPoints()
    local modeGap, modeH = ns.Layout.GAP_TIGHT, ns.Layout.MODE_BAR_H
    auraEditor.eventTabBar:SetPoint("TOPLEFT", auraEditor, "TOPLEFT", 0, 0)
    auraEditor.eventTabBar:SetPoint("TOPRIGHT", auraEditor, "TOPRIGHT", 0, 0)
    auraEditor.eventTabBar:SetShown(section == "output" and isAura)
    for index, key in ipairs({ "timeMarks", "stacks" }) do
        local button = auraEditor.eventTabs[key]
        button:ClearAllPoints()
        button:SetPoint("TOPLEFT", auraEditor.eventTabBar, "TOPLEFT", (index - 1) * ((auraEditor:GetWidth() - modeGap) / 2 + modeGap), 0)
        button:SetSize((auraEditor:GetWidth() - modeGap) / 2, modeH)
        button:SetEnabled(auraEditor.outputTab ~= key)
    end
    local skillTriggerPanel = auraEditor.skillTriggerPanel
    local showSkillTrigger = section == "output" and isSkill and rule ~= nil
    skillTriggerPanel:SetShown(showSkillTrigger)
    local skillOutputTop = 0
    if showSkillTrigger then
        local hint = skillTriggerPanel.hint
        hint:SetWidth(math.max(1, auraEditor:GetWidth() - 16 - 2 * ns.Layout.PAD))
        hint:SetText(L(ns.SkillTracking.GetTriggerDescription(rule.triggerType)))
        local height = 48 + math.ceil(hint:GetStringHeight()) + 12
        skillTriggerPanel:SetHeight(height)
        skillOutputTop = -height - ns.Layout.GAP
    end
    local simpleOutput = showSkillTrigger and rule.triggerType ~= "cooldown"
    auraEditor.simpleOutputTabBar:ClearAllPoints()
    auraEditor.simpleOutputTabBar:SetPoint("TOPLEFT", auraEditor, "TOPLEFT", 0, skillOutputTop)
    auraEditor.simpleOutputTabBar:SetPoint("TOPRIGHT", auraEditor, "TOPRIGHT", 0, skillOutputTop)
    auraEditor.simpleOutputTabBar:SetShown(simpleOutput == true)
    for index, key in ipairs({ "ready", "used" }) do
        local button = auraEditor.simpleOutputTabs[key]
        button:ClearAllPoints()
        button:SetPoint("TOPLEFT", auraEditor.simpleOutputTabBar, "TOPLEFT", (index - 1) * ((auraEditor:GetWidth() - modeGap) / 2 + modeGap), 0)
        button:SetSize((auraEditor:GetWidth() - modeGap) / 2, modeH)
        button:SetEnabled(auraEditor.outputTab ~= key)
    end
    auraEditor.stackThresholdCheck:SetShown(section == "output" and isAura and auraEditor.outputTab == "stacks")
    auraEditor.stackThresholdLabel:SetShown(section == "output" and isAura and auraEditor.outputTab == "stacks")
    auraEditor.stackThresholdBox:SetShown(section == "output" and isAura and auraEditor.outputTab == "stacks")
    auraEditor.stackCountLabel:SetShown(section == "output" and isAura and auraEditor.outputTab == "stacks")
    local showEchoBubbleControls = section == "output" and isAura and auraEditor.outputTab == "stacks" and echo == true
    auraEditor.echoBubbleLockButton:SetShown(showEchoBubbleControls)
    auraEditor.echoBubbleResetButton:SetShown(showEchoBubbleControls)
    auraEditor.echoBubbleSizeLabel:SetShown(showEchoBubbleControls)
    auraEditor.echoBubbleSizeSlider:SetShown(showEchoBubbleControls)
    auraEditor.echoBubbleSizeValue:SetShown(showEchoBubbleControls)
    local echoAPI = ns.SealEcho
    local bubbleLocked = echoAPI and echoAPI.IsBubbleLocked and echoAPI.IsBubbleLocked()
    auraEditor.echoBubbleLockButton:SetText(bubbleLocked and L("Unlock to move/resize") or L("Lock & click through"))
    local bubbleSize = echoAPI and echoAPI.GetBubbleSize and echoAPI.GetBubbleSize() or 24
    auraEditor.echoBubbleSizeValue:SetText(tostring(bubbleSize) .. " px")
    auraEditor.echoBubbleSizeSlider.suppressValueChange = true
    auraEditor.echoBubbleSizeSlider:SetValue(bubbleSize)
    auraEditor.echoBubbleSizeSlider.suppressValueChange = false
    auraEditor.echoStartPosition:SetShown(section == "output" and auraEditor.outputTab == "stacks"
        and echo == true and ns.SealEcho.GetStartPosition(rule) ~= nil)

    local contentHeight = 0
    if section == "output" then
        local panel, panelTop, timelineHeight = nil, -(modeH + ns.Layout.GAP), 0
        if isAura then
            if auraEditor.outputTab ~= "stacks" then
                local timelineTop = -(modeH + ns.Layout.GAP) -- GAP below the Timeline / At stacks row
                timelineHeight = ns.layoutTimeline(timelineTop)
                local key = ns.SelectedMarkerKey(rule)
                panel = key == "apply" and panels.apply or key == "expire" and panels.expire or panels.beforeExpire
                panelTop = timelineTop - timelineHeight - ns.Layout.GAP
                if echo and key == "apply" then
                    panel = nil
                    contentHeight = -panelTop
                end
            else
                auraEditor.stackThresholdCheck:ClearAllPoints()
                auraEditor.stackThresholdCheck:SetPoint("TOPLEFT", auraEditor, "TOPLEFT", ns.Layout.PAD, -43)
                auraEditor.stackThresholdLabel:ClearAllPoints()
                auraEditor.stackThresholdLabel:SetPoint("LEFT", auraEditor.stackThresholdCheck, "RIGHT", 3, 0)
                auraEditor.stackThresholdBox:ClearAllPoints()
                auraEditor.stackThresholdBox:SetPoint("LEFT", auraEditor.stackThresholdLabel, "RIGHT", 8, 0)
                auraEditor.stackCountLabel:ClearAllPoints()
                auraEditor.stackCountLabel:SetPoint("LEFT", auraEditor.stackThresholdBox, "RIGHT", 6, 0)
                auraEditor.echoBubbleLockButton:ClearAllPoints()
                auraEditor.echoBubbleLockButton:SetPoint("TOPLEFT", auraEditor, "TOPLEFT", ns.Layout.PAD, -76)
                auraEditor.echoBubbleResetButton:ClearAllPoints()
                auraEditor.echoBubbleResetButton:SetPoint("TOPRIGHT", auraEditor, "TOPRIGHT", ns.Layout.RIGHT, -76)
                auraEditor.echoBubbleSizeLabel:ClearAllPoints()
                auraEditor.echoBubbleSizeLabel:SetPoint("TOPLEFT", auraEditor, "TOPLEFT", ns.Layout.PAD, -111)
                auraEditor.echoBubbleSizeSlider:ClearAllPoints()
                auraEditor.echoBubbleSizeSlider:SetPoint("TOPLEFT", auraEditor, "TOPLEFT", ns.Layout.PAD + 78, -108)
                auraEditor.echoBubbleSizeSlider:SetWidth(math.max(120, auraEditor:GetWidth() - 2 * ns.Layout.PAD - 78 - 52))
                auraEditor.echoBubbleSizeValue:ClearAllPoints()
                auraEditor.echoBubbleSizeValue:SetPoint("LEFT", auraEditor.echoBubbleSizeSlider, "RIGHT", 8, 0)
                panel, panelTop = panels.stacksReached, echo and -150 or -76
            end
        elseif isItem or (isSkill and selectedSkillRule and selectedSkillRule.triggerType == "cooldown") then
            timelineHeight = ns.layoutTimeline(skillOutputTop)
            local key = ns.SelectedMarkerKey(rule)
            panel = key == "ready" and panels.ready or key == "used" and panels.used or panels.beforeExpire
            panelTop = skillOutputTop - timelineHeight - ns.Layout.GAP
        else
            panel = auraEditor.outputTab == "used" and panels.used or panels.ready
            panelTop = skillOutputTop - modeH - ns.Layout.GAP
        end
        if panel then
            ns.setNotificationPanelShown(panel, true)
            layoutNotificationPanel(panel, panelTop)
            contentHeight = -panelTop + panel.frame:GetHeight() + 12
        end
    elseif section == "sources" then
        contentHeight = sourcePanelHeight
    elseif section == "tts" then
        contentHeight = voicePanelHeight
    end
    auraEditor.minimumContentHeight = contentHeight
    auraEditor:SetHeight(math.max(contentHeight, viewportHeight))
    ns.Layout.hidePanelOutline(header)
end

-- Label centred in the button face. The template art has a heavier bottom border than top border, so the label
-- sits 1 px above the frame centre (the text looked pushed against the bottom edge).
ns.Layout.centerButtonText = function(button)
    local label = button.GetFontString and button:GetFontString()
    if not label then return end
    label:ClearAllPoints()
    label:SetPoint("CENTER", button, "CENTER", 0, 1)
end

ns.Layout.buildEditorSections = function()
    auraEditor.activeSection, auraEditor.outputTab = "sources", "timeMarks"
    auraEditor.sectionButtons = {}
    for _, section in ipairs({ { "sources", "Sources" }, { "output", "Trigger & Output" }, { "tts", "TTS" } }) do
        local button = CreateFrame("Button", nil, detailPanel)
        -- The fill sits TAB_FILL_INSET (2 px selected outline + FACE_INSET) inside the outline edges; the text
        -- another FACE_INSET inside the fill.
        local fillInset = ns.Layout.TAB_FILL_INSET
        local textInset = fillInset + ns.Layout.FACE_INSET
        button.bg = button:CreateTexture(nil, "BACKGROUND")
        button.bg:SetPoint("TOPLEFT", button, "TOPLEFT", fillInset, -fillInset)
        button.bg:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", -fillInset, fillInset)
        button.edges = {}
        for _, side in ipairs({ "TOP", "BOTTOM", "LEFT", "RIGHT" }) do
            local edge = button:CreateTexture(nil, "OVERLAY")
            edge.horizontal = side == "TOP" or side == "BOTTOM"
            if edge.horizontal then
                edge:SetPoint(side .. "LEFT")
                edge:SetPoint(side .. "RIGHT")
                edge:SetHeight(1)
            else
                edge:SetPoint("TOP" .. side)
                edge:SetPoint("BOTTOM" .. side)
                edge:SetWidth(1)
            end
            button.edges[#button.edges + 1] = edge
        end
        button.title = button:CreateFontString(nil, "OVERLAY", "WoWraVoxFontNormal")
        button.title:SetPoint("TOPLEFT", button, "TOPLEFT", textInset, -textInset)
        button.summary = button:CreateFontString(nil, "OVERLAY", "WoWraVoxFontHighlightSmall")
        button.summary:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", textInset, textInset)
        button.summary:SetPoint("RIGHT", button, "RIGHT", -textInset, 0)
        button.summary:SetJustifyH("LEFT")
        button.summary:SetWordWrap(false)
        button.summary:SetMaxLines(1)
        button.key = section[1]
        button:SetScript("OnEnter", function(self)
            self.hovered = true
            ns.Layout.updateEditorSectionButton(self, self.key == auraEditor.activeSection)
        end)
        button:SetScript("OnLeave", function(self)
            self.hovered = false
            ns.Layout.updateEditorSectionButton(self, self.key == auraEditor.activeSection)
        end)
        button:SetScript("OnClick", function(self) ns.Layout.selectEditorSection(self.key) end)
        auraEditor.sectionButtons[button.key] = button
    end
    auraEditor.eventTabBar = CreateFrame("Frame", nil, auraEditor)
    auraEditor.eventTabBar:SetHeight(ns.Layout.MODE_BAR_H)
    auraEditor.eventTabs = {}
    for _, tab in ipairs({ { "timeMarks", "Timeline" }, { "stacks", "At stacks" } }) do
        local button = CreateFrame("Button", nil, auraEditor.eventTabBar, "UIPanelButtonTemplate")
        button:SetText(L(tab[2]))
        ns.Layout.centerButtonText(button)
        button.key = tab[1]
        button:SetScript("OnClick", function(self) ns.Layout.selectAuraOutputTab(self.key) end)
        ns.Skin.Register(button, "button")
        auraEditor.eventTabs[button.key] = button
    end
    auraEditor.simpleOutputTabBar = CreateFrame("Frame", nil, auraEditor)
    auraEditor.simpleOutputTabBar:SetHeight(ns.Layout.MODE_BAR_H)
    auraEditor.simpleOutputTabs = {}
    for _, tab in ipairs({ { "ready", "Ready" }, { "used", "Used" } }) do
        local button = CreateFrame("Button", nil, auraEditor.simpleOutputTabBar, "UIPanelButtonTemplate")
        button:SetText(L(tab[2]))
        ns.Layout.centerButtonText(button)
        button.key = tab[1]
        button:SetScript("OnClick", function(self)
            saveDetails()
            auraEditor.activeSection, auraEditor.outputTab = "output", self.key
            ns.Layout.captureEditorState()
            ns.Layout.clampEditorScroll(0)
            layoutSharedEditor(false)
        end)
        ns.Skin.Register(button, "button")
        auraEditor.simpleOutputTabs[button.key] = button
    end
    auraEditor.stackThresholdCheck = CreateFrame("CheckButton", nil, auraEditor, "UICheckButtonTemplate")
    auraEditor.stackThresholdLabel = createLabel(auraEditor, "Enable stack threshold", "WoWraVoxFontNormalSmall")
    auraEditor.stackThresholdBox = createEditBox(auraEditor, 58, 24)
    auraEditor.stackThresholdBox:SetNumeric(true)
    auraEditor.stackThresholdBox:SetMaxLetters(3)
    auraEditor.stackThresholdBox:SetText("3")
    auraEditor.stackCountLabel = createLabel(auraEditor, "stacks", "WoWraVoxFontNormalSmall")
    auraEditor.stackThresholdCheck:SetScript("OnClick", function(self)
        local rule = selectedAura()
        if not (rule and not editorLoading) then return end
        local checked = self:GetChecked()
        rule.stackThresholdEnabled = ns.isChecked(checked)
        saveDetails()
        rebuildAuraWatches()
        syncAllAuras(true)
    end)
    auraEditor.stackThresholdBox:HookScript("OnEditFocusLost", function()
        if selectedAura() and not editorLoading then
            saveDetails()
            rebuildAuraWatches()
            syncAllAuras(true)
        end
    end)
    ns.Skin.Register(auraEditor.stackThresholdCheck, "checkbox")
    auraEditor.oneEffectCheck:SetParent(triggerPanel)
    auraEditor.oneEffectLabel:SetParent(triggerPanel)
    auraEditor.voice.collapsible = false
    auraEditor.voice.heading:SetParent(auraEditor.voicePanel)
    if auraEditor.voice.headerButton then auraEditor.voice.headerButton:Hide() end
    editorScroll:ClearAllPoints()
    editorScroll:SetPoint("TOPLEFT", detailPanel, "TOPLEFT", 6,
        -(ns.Layout.EDITOR_HEADER_H + 6 + 3 * ns.Layout.EDITOR_SECTION_H + 2 * ns.Layout.EDITOR_SECTION_GAP + 4))
    editorScroll:SetPoint("BOTTOMRIGHT", detailPanel, "BOTTOMRIGHT", -6, 6)
    ns.Layout.hidePanelOutline(auraEditor.rulePanel)
end

local function makeSectionLabel(parent, text, x, y, layoutLater)
    local label = createLabel(parent, text, "GameFontNormalLarge")
    if not layoutLater then label:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y) end
    label:SetTextColor(1, 0.82, 0.2)
    return label
end

selectedAura = function()
    return selectedCategory == "auras" and selectedAuraRule or nil
end

local function ruleIsCurrent(category, rule)
    if type(rule) ~= "table" or not WoWraVoxDB then return false end
    for _, candidate in ipairs(WoWraVoxDB[category] or {}) do
        if candidate == rule then return true end
    end
    return false
end

-- Keep an existing selection when it still belongs to active profile. Otherwise show the stable built-in
-- Bloodlust rule first, then the first available category. Add-rule view stays open while pointers are repaired.
function ns.SelectInitialRule()
    local aura = ruleIsCurrent("auras", selectedAuraRule) and selectedAuraRule or nil
    local item = ruleIsCurrent("items", selectedItemRule) and selectedItemRule or nil
    local skill = ruleIsCurrent("skills", selectedSkillRule) and selectedSkillRule or nil
    selectedAuraRule = aura or (WoWraVoxDB and WoWraVoxDB.auras and WoWraVoxDB.auras[1])
    selectedItemRule = item or (WoWraVoxDB and WoWraVoxDB.items and WoWraVoxDB.items[1])
    selectedSkillRule = skill or (WoWraVoxDB and WoWraVoxDB.skills and WoWraVoxDB.skills[1])

    local current = selectedCategory == "auras" and aura
        or selectedCategory == "items" and item
        or selectedCategory == "skills" and skill
    if current then
        return selectedCategory, selectedAuraRule, selectedItemRule, selectedSkillRule
    end

    local bloodlust
    for _, rule in ipairs(WoWraVoxDB and WoWraVoxDB.auras or {}) do
        if type(rule) == "table" and rule.builtin == true and rule.presetID == "heroism-bloodlust" then
            bloodlust = rule
            break
        end
    end
    if bloodlust then
        selectedCategory, selectedAuraRule = "auras", bloodlust
    elseif selectedAuraRule then
        selectedCategory = "auras"
    elseif selectedItemRule then
        selectedCategory = "items"
    elseif selectedSkillRule then
        selectedCategory = "skills"
    else
        selectedCategory = "auras"
    end
    return selectedCategory, selectedAuraRule, selectedItemRule, selectedSkillRule
end

local function selectedItem()
    return selectedCategory == "items" and selectedItemRule or nil
end

local function selectedSkill()
    return selectedCategory == "skills" and selectedSkillRule or nil
end

local function selectedRule()
    return selectedAura() or selectedItem() or selectedSkill()
end

function ns._ScreenIcon.getPicker()
    if ns.screenIconPicker then return ns.screenIconPicker end
    if not (IconSelectorPopupFrameTemplateMixin and IconDataProviderMixin and IconDataProviderExtraType
        and IconSelectorPopupFrameIconFilterTypes and CreateAndInitFromMixin) then return nil end
    local picker = CreateFrame("Frame", "WoWraVoxScreenIconPicker", UIParent, "IconSelectorPopupFrameTemplate")
    picker:SetFrameStrata("DIALOG")
    picker:SetClampedToScreen(true)
    picker:ClearAllPoints()
    picker:SetPoint("CENTER", UIParent, "CENTER")
    picker.BorderBox.EditBoxHeaderText:SetText(L("Choose icon"))
    picker.BorderBox.IconSelectionText:SetText(L("Select an icon"))
    picker.BorderBox.IconSelectorEditBox:Hide()
    picker.BorderBox.IconTypeDropdown:Show()
    picker.BorderBox.OkayButton:SetText(L("Select"))
    picker.BorderBox.CancelButton:SetText(L("Cancel"))
    picker:SetScript("OnEvent", IconSelectorPopupFrameTemplateMixin.OnEvent)
    picker.SetIconFilter = IconSelectorPopupFrameTemplateMixin.SetIconFilter
    picker.GetIconByIndex = IconSelectorPopupFrameTemplateMixin.GetIconByIndex
    picker.GetNumIcons = IconSelectorPopupFrameTemplateMixin.GetNumIcons
    picker.SetSelectedIconText = IconSelectorPopupFrameTemplateMixin.SetSelectedIconText
    picker.OkayButton_OnClick = function(self)
        local index = self.IconSelector:GetSelectedIndex()
        local icon = index and self.iconDataProvider and self.iconDataProvider:GetIconForSaving(index)
        if self.rule and self.row and ns._ScreenIcon.isValid(icon) then
            local profile = ns.getRuleScreenProfile(self.rule, self.row.eventKey)
            profile.iconMode, profile.iconTexture = "fixed", icon
            self.row.iconModeValue, self.row.iconTexture = "fixed", icon
            self.row.pendingIconPrevious = nil
            self.row.iconMode.screenValue = "fixed"
            UIDropDownMenu_SetSelectedValue(self.row.iconMode, "fixed")
            UIDropDownMenu_SetText(self.row.iconMode, L("Fixed icon"))
            self.row.iconButton.icon:SetTexture(ns._ScreenIcon.texture(icon))
            self.iconConfirmed = true
            if selectedRule() == self.rule then saveDetails() end
            if updatePreviewButtons then updatePreviewButtons() end
        end
        self:Hide()
    end
    picker.CancelButton_OnClick = function(self) self:Hide() end
    picker:SetScript("OnShow", function(self)
        IconSelectorPopupFrameTemplateMixin.OnShow(self)
        self.iconConfirmed = false
        self.iconDataProvider = CreateAndInitFromMixin(IconDataProviderMixin, IconDataProviderExtraType.Spellbook)
        self.iconFilter = nil -- force the default All filter onto the newly created provider
        self:SetIconFilter(IconSelectorPopupFrameIconFilterTypes.All)
        self.IconSelector:SetSelectionsDataProvider(
            function(index) return self:GetIconByIndex(index) end,
            function() return self:GetNumIcons() end)
        self.IconSelector:SetSelectedCallback(function(index, icon)
            self.BorderBox.SelectedIconArea.SelectedIconButton:SetIconTexture(icon)
            self:SetSelectedIconText()
        end)
        local icon = ns._ScreenIcon.texture(self.pendingIcon)
        self.BorderBox.SelectedIconArea.SelectedIconButton:SetIconTexture(icon)
        local index = self.iconDataProvider:GetIndexOfIcon(icon)
        self.IconSelector:SetSelectedIndex(index)
        if index then self.IconSelector:ScrollToSelectedIndex() end
        self:SetSelectedIconText()
        self.BorderBox.OkayButton:Enable()
    end)
    picker:SetScript("OnHide", function(self)
        IconSelectorPopupFrameTemplateMixin.OnHide(self)
        if not self.iconConfirmed and self.row and self.rule and self.previousMode then
            local profile = ns.getRuleScreenProfile(self.rule, self.row.eventKey)
            profile.iconMode, profile.iconTexture = self.previousMode, self.previousTexture
            self.row.iconModeValue, self.row.iconTexture = self.previousMode, self.previousTexture
            self.row.iconMode.screenValue = self.previousMode
            UIDropDownMenu_SetSelectedValue(self.row.iconMode, self.previousMode)
            UIDropDownMenu_SetText(self.row.iconMode,
                L(self.previousMode == "fixed" and "Fixed icon" or "Automatic spell icon"))
            self.row.iconButton.icon:SetTexture(self.previousMode == "fixed" and ns._ScreenIcon.texture(self.previousTexture)
                or ns.resolveScreenIcon(self.rule, self.row.eventKey))
            self.row.pendingIconPrevious = nil
        end
        if self.iconDataProvider then self.iconDataProvider:Release(); self.iconDataProvider = nil end
        self.rule, self.row, self.pendingIcon = nil, nil, nil
        self.previousMode, self.previousTexture = nil, nil
    end)
    ns.screenIconPicker = picker
    return picker
end

function ns.openScreenIconPicker(row)
    if not row then return false end
    saveDetails()
    local rule = selectedRule()
    if not rule then return false end
    local picker = ns._ScreenIcon.getPicker()
    if not picker then
        setStatus(L("Icon selector unavailable."), true)
        return false
    end
    picker.rule, picker.row = rule, row
    local previous = row.pendingIconPrevious
    local profile = ns.getRuleScreenProfile(rule, row.eventKey)
    picker.previousMode = previous and previous.mode or row.iconModeValue or profile.iconMode
    picker.previousTexture = previous and previous.texture or row.iconTexture or profile.iconTexture
    picker.pendingIcon = row.iconModeValue == "fixed" and row.iconTexture
        or ns.resolveScreenIcon(rule, row.eventKey)
    picker:Show()
    return true
end

local function findRuleByID(ruleID)
    ruleID = trim(ruleID)
    if ruleID == "" or not WoWraVoxDB then return nil end
    for _, rules in ipairs({ WoWraVoxDB.auras, WoWraVoxDB.items, WoWraVoxDB.skills }) do
        for _, rule in ipairs(rules or {}) do
            if tostring(rule.id or "") == ruleID then return rule end
        end
    end
    return nil
end

function ns.updateScreenColorSwatch(button, color)
    button.fill:SetColorTexture(color.r, color.g, color.b, color.a)
end

function ns.openScreenColorPicker(row, isGlow)
    local rule = selectedRule()
    if not (rule and row and row.eventKey and ColorPickerFrame and ColorPickerFrame.SetupColorPickerAndShow) then return end
    saveDetails()
    local profile = ns.getRuleScreenProfile(rule, row.eventKey)
    if not profile then return end
    local target = isGlow and profile.glow or profile
    local button = isGlow and row.glowColor or row.color
    local original = ns.copyScreenColor(target.color)
    local message = ""
    if profile.enabled then
        message = trim(row.text:GetText()) ~= ""
            and ns.formatRuleNotificationMessage(rule, row.text:GetText(), ns.previewContext(rule)) or "WoWraVox"
    end

    local function applyColor(r, g, b)
        target.color = ns.copyScreenColor({ r = r, g = g, b = b, a = original.a })
        ns.updateScreenColorSwatch(button, target.color)
        ns.applyScreenFrameStyle(row.frame, profile)
        ns.showScreenText(rule, row.eventKey, message, true)
    end
    local function closePreview()
        ns.hideScreenTextPreview(rule, row.eventKey)
    end

    if not ColorPickerFrame.wowraVoxColorHooked then
        ColorPickerFrame.wowraVoxColorHooked = true
        ColorPickerFrame:HookScript("OnHide", function(self)
            local onClose = self.wowraVoxColorClose
            self.wowraVoxColorClose = nil
            if onClose then onClose() end
        end)
    end
    if ColorPickerFrame:IsShown() then ColorPickerFrame:Hide() end
    ColorPickerFrame:SetupColorPickerAndShow({
        r = original.r,
        g = original.g,
        b = original.b,
        hasOpacity = false,
        swatchFunc = function()
            local r, g, b = ColorPickerFrame:GetColorRGB()
            applyColor(r, g, b)
        end,
        cancelFunc = function()
            applyColor(original.r, original.g, original.b)
        end,
    })
    ColorPickerFrame.wowraVoxColorClose = closePreview
end

local function saveScreenRowProfile(row, rule)
    if not (row and rule and row.eventKey) then return end
    local profile = ns.getRuleScreenProfile(rule, row.eventKey)
    if not profile then return end
    profile.enabled = row.enabled:GetChecked() == true or row.enabled:GetChecked() == 1
    profile.text = row.text:GetText()
    profile.iconEnabled = row.iconEnabled:GetChecked() == true or row.iconEnabled:GetChecked() == 1
    profile.iconMode = row.iconModeValue or profile.iconMode
    profile.iconTexture = row.iconTexture or profile.iconTexture
    profile.font = row.fontValue or profile.font
    profile.size = ns.getScreenSizeValue(row.sizeValue or profile.size)
    profile.style = ns.getScreenStyleChoice(row.styleValue or profile.style).key
    profile.animation = ns.getScreenAnimationChoice(row.animation.screenValue or profile.animation).key
end

local function loadScreenRowProfile(row, rule)
    if not (row and rule and row.eventKey) then return end
    local profile = ns.getRuleScreenProfile(rule, row.eventKey)
    row.fontValue = profile.font
    row.sizeValue = profile.size
    row.styleValue = profile.style
    row.font.screenValue = profile.font
    row.size.screenValue = tostring(profile.size)
    row.style.screenValue = profile.style
    local animation = ns.getScreenAnimationChoice(profile.animation)
    row.animation.screenValue = animation.key
    UIDropDownMenu_SetSelectedValue(row.animation, animation.key)
    UIDropDownMenu_SetText(row.animation, L(animation.label))
    row.frame = ns.getScreenFrame(rule, row.eventKey)
    UIDropDownMenu_SetSelectedValue(row.font, profile.font)
    UIDropDownMenu_SetText(row.font, L(ns.getScreenFontChoiceByKey(profile.font).key))
    UIDropDownMenu_SetSelectedValue(row.size, tostring(profile.size))
    UIDropDownMenu_SetText(row.size, tostring(profile.size))
    UIDropDownMenu_SetSelectedValue(row.style, profile.style)
    UIDropDownMenu_SetText(row.style, L(ns.getScreenStyleChoice(profile.style).label))
    ns.updateScreenColorSwatch(row.color, profile.color)
    ns.updateScreenColorSwatch(row.glowColor, profile.glow.color)
    for index, control in ipairs(ns.screenGlowControls) do
        local slider = row.glowSliders[index]
        local value = profile.glow[control.key]
        slider:SetValue(value)
        slider.caption:SetText(L(control.label) .. "  " .. value .. control.unit)
    end
    row.enabled:SetChecked(profile.enabled)
    row.iconEnabled:SetChecked(profile.iconEnabled)
    row.text:SetText(profile.text or "")
    row.iconModeValue = profile.iconMode
    row.iconTexture = profile.iconTexture
    row.iconMode.screenValue = profile.iconMode
    UIDropDownMenu_SetSelectedValue(row.iconMode, profile.iconMode)
    UIDropDownMenu_SetText(row.iconMode, L(profile.iconMode == "fixed" and "Fixed icon" or "Automatic spell icon"))
    row.iconButton.icon:SetTexture(profile.iconMode == "fixed" and ns._ScreenIcon.texture(profile.iconTexture)
        or ns.resolveScreenIcon(rule, row.eventKey))
    row.anchor:SetText(ns.screenAnchorUnlocked and ns.screenAnchorTarget == row.frame
        and L("Lock") or L("Anchor"))
    ns.applyScreenFrameStyle(row.frame, profile)
    ns.positionScreenFrame(row.frame, profile)
end

-- One-line member text: the name keeps the FontString colour, "- id" (and a note) is dimmed by a colour code.
function ns.memberRowText(name, id, note)
    local parts = {}
    if id ~= nil and tostring(id) ~= "" then parts[#parts + 1] = tostring(id) end
    if note ~= nil and note ~= "" then parts[#parts + 1] = tostring(note) end
    name = tostring(name or "")
    if #parts == 0 then return name end
    return name .. " |cff8c929a· " .. table.concat(parts, " · ") .. "|r"
end

function ns.setupMemberRow(row)
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(20, 20)
    row.icon:SetPoint("LEFT", row, "LEFT", 3, 0)
    row.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    row.title = row:CreateFontString(nil, "OVERLAY", "WoWraVoxFontHighlightSmall")
    row.title:SetPoint("LEFT", row.icon, "RIGHT", 7, 0)
    row.title:SetPoint("RIGHT", row, "RIGHT", -34, 0)
    row.title:SetJustifyH("LEFT")
    row.title:SetWordWrap(false)
    row.title:SetMaxLines(1)
    row.remove = CreateFrame("Button", nil, row)
    row.remove:SetSize(22, 22)
    row.remove:SetPoint("RIGHT", row, "RIGHT", -4, 0)
    row.remove.mark = row.remove:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    row.remove.mark:SetPoint("CENTER", row.remove, "CENTER", 0, 0)
    row.remove.mark:SetText("×")
    row.remove.mark:SetTextColor(0.92, 0.38, 0.32)
    row.remove:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square")
end

function ns.setupSpellSearchRow(row)
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(26, 26)
    row.icon:SetPoint("LEFT", row, "LEFT", 5, 0)
    row.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    row.title = createLabel(row, "", "WoWraVoxFontHighlightSmall")
    row.title:SetPoint("TOPLEFT", row.icon, "TOPRIGHT", 8, -2)
    row.title:SetPoint("RIGHT", row, "RIGHT", -4, 0)
    row.title:SetJustifyH("LEFT")
    row.title:SetMaxLines(1)
    row.idText = createLabel(row, "", "GameFontDisableSmall")
    row.idText:SetPoint("BOTTOMLEFT", row.icon, "BOTTOMRIGHT", 8, 1)
    row.idText:SetPoint("RIGHT", row, "RIGHT", -4, 0)
    row.idText:SetJustifyH("LEFT")
    row.idText:SetMaxLines(1)
end

local function updateSelectedTriggers()
    local rule = selectedAura()
    if not (triggerScroll and triggerChild and rule) then return end
    for _, itemRow in ipairs(ns.itemMemberRows) do itemRow:Hide() end

    local cdmStatuses = ns.AuraCDM and ns.AuraCDM.GetEffectStatuses
        and ns.AuraCDM.GetEffectStatuses(rule) or {}
    local validCount, pendingCount, invalidCount = 0, 0, 0
    for index, spellID in ipairs(rule.spellIDs or {}) do
        local info, state = getSpellInfo(spellID)
        if state == "valid" then validCount = validCount + 1
        elseif state == "pending" then pendingCount = pendingCount + 1
        else invalidCount = invalidCount + 1 end

        local row = triggerRows[index]
        if not row then
            row = CreateFrame("Frame", nil, triggerChild)
            row:SetHeight(ns.Layout.MEMBER_ROW_H)
            ns.setupMemberRow(row)
            -- Per trigger: count every rank of this spell (Lay on Hands rank 1, 2, 3 ...).
            row.ranks = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
            row.ranks:SetSize(22, 22)
            row.ranks:SetPoint("RIGHT", row.remove, "LEFT", -54, 0)
            row.ranksLabel = row:CreateFontString(nil, "OVERLAY", "WoWraVoxFontNormalSmall")
            row.ranksLabel:SetPoint("LEFT", row.ranks, "RIGHT", 0, 0)
            row.ranksLabel:SetText(L("Ranks"))
            row.ranks:SetScript("OnClick", function(self)
                local parent = self:GetParent()
                local auraRule = selectedAura()
                if not (auraRule and parent.spellID) then return end
                auraRule.rankIDs = type(auraRule.rankIDs) == "table" and auraRule.rankIDs or {}
                local checked = self:GetChecked()
                auraRule.rankIDs[parent.spellID] = ns.isChecked(checked)
                rebuildAuraWatches()
                syncAllAuras(true)
            end)
            addHelpTooltip(row.ranks, "All ranks", "Every rank of this spell counts (Lay on Hands rank 1, 2 and 3). The ranks are found once in the background and remembered.")
            ns.Skin.Register(row.ranks, "checkbox")
            row.actionButton = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
            row.actionButton:SetSize(82, 22)
            row.actionButton:SetPoint("RIGHT", row.ranks, "LEFT", -6, 0)
            row.actionButton:SetScript("OnClick", function(self)
                local parent = self:GetParent()
                if parent.openTrackingSettings then parent:openTrackingSettings() end
            end)
            row.actionButton:HookScript("OnEnter", function(self)
                local parent = self:GetParent()
                local status = AURA_TRACKING_STATUS[parent.cdmStatusKey]
                if not status then return end
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                local title = parent.cdmStatusKey == "tracked" and "Click to open CDM" or "Click to set up"
                ns.fillHelpTooltip(GameTooltip, title, status.help)
                GameTooltip:Show()
            end)
            row.actionButton:HookScript("OnLeave", function()
                GameTooltip:Hide()
                ns.resetTooltipFonts()
            end)
            ns.Skin.Register(row.actionButton, "button")
            row:EnableMouse(true)
            row.remove:SetScript("OnClick", function(self)
                local parent = self:GetParent()
                local auraRule = selectedAura()
                if not (auraRule and parent.spellID) or ns.isBuiltinTrigger(auraRule, parent.spellID) then return end
                for triggerIndex, existingID in ipairs(auraRule.spellIDs) do
                    if existingID == parent.spellID then
                        table.remove(auraRule.spellIDs, triggerIndex)
                        break
                    end
                end
                ns._Aura.clearEventState(parent.spellID)
                rebuildAuraWatches()
                syncAllAuras(true)
                updateSelectedTriggers()
                layoutSharedEditor(true)
                refreshList()
                ns.AuraPresetUI.refreshOverview()
            end)
            row:SetScript("OnEnter", function(self)
                if not self.spellID then return end
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                local ok = pcall(GameTooltip.SetSpellByID, GameTooltip, self.spellID)
                if not ok then GameTooltip:SetText(self.spellName or L("Unknown ID")) end
                GameTooltip:AddLine("ID: " .. self.spellID, 0.72, 0.78, 0.86)
                ns._Aura.addCombatTooltip(self.spellID, self.rule, self.cdmStatuses)
                GameTooltip:Show()
            end)
            row:SetScript("OnLeave", function() GameTooltip:Hide() end)
            row.openTrackingSettings = function(self)
                if self.cdmStatusKey == "tracked" then
                    local ok, reason = false, "unavailable"
                    if ns.AuraCDM and ns.AuraCDM.OpenSettings then ok, reason = ns.AuraCDM.OpenSettings() end
                    if not ok and DEFAULT_CHAT_FRAME then
                        local message = reason == "combat" and L("Open Advanced Cooldown Settings after combat.")
                            or L("Open Advanced Cooldown Settings from Edit Mode.")
                        DEFAULT_CHAT_FRAME:AddMessage("|cffd8b65aWoWraVox:|r " .. message)
                    end
                    return
                end
                if self.cdmStatusKey ~= "available" or not StaticPopup_Show then return end
                local prompt = string.format(L("%s (ID %d) is available for your class/spec but not assigned to Tracked Buffs or Bars. Open Advanced Cooldown Settings and assign it manually. WoWraVox cannot add it automatically. Your category cue remains available."),
                    self.spellName or L("Unknown ID"), self.spellID)
                StaticPopup_Show("WOWRAVOX_CDM_TRACK_AURA", prompt, nil, { spellID = self.spellID })
            end
            row:SetScript("OnMouseUp", function(self, button)
                if button == "LeftButton" and self.openTrackingSettings then
                    self:openTrackingSettings()
                end
            end)
            addHelpTooltip(row.remove, "Remove trigger", "Remove this spell ID from the aura rule. Triggers of built-in rules cannot be removed.")
            ns.Skin.Register(row, "memberRow")
            ns.Skin.Register(row.remove, "dangerButton")
            ns.skinIconFrame(row.icon)
            triggerRows[index] = row
        end

        row.spellID = spellID
        row.remove:SetEnabled(not ns.isBuiltinTrigger(rule, spellID))
        row.ranks:SetChecked(ns.TriggerTracksRanks(rule, spellID))
        row.spellName = info and info.name or (state == "pending" and L("Loading…") or L("Unknown ID"))
        row.icon:SetTexture(info and info.iconID or "Interface\\Icons\\INV_Misc_QuestionMark")
        row.rule = rule
        row.cdmStatuses = cdmStatuses
        if state == "valid" then
            local trackingStatus = auraTrackingPresentation(spellID, rule, cdmStatuses)
            local color = trackingStatus.color
            row.cdmStatusKey = trackingStatus.key
            local isClickable = trackingStatus.key == "tracked" or trackingStatus.key == "available"
            row.actionButton:SetShown(isClickable)
            row.actionButton:SetText(L(trackingStatus.key == "tracked" and "Open CDM" or "Set up"))
            row.actionButton:SetEnabled(isClickable)
            row.title:ClearAllPoints()
            row.title:SetPoint("LEFT", row.icon, "RIGHT", 7, 0)
            if isClickable then
                row.title:SetPoint("RIGHT", row.actionButton, "LEFT", -6, 0)
            else
                row.title:SetPoint("RIGHT", row.ranks, "LEFT", -6, 0)
            end
            local hex = string.format("%02x%02x%02x", math.floor(color[1] * 255 + 0.5),
                math.floor(color[2] * 255 + 0.5), math.floor(color[3] * 255 + 0.5))
            row.title:SetText("|cff" .. hex .. row.spellName .. "|r |cff8c929a· " .. spellID .. "|r"
                .. " |cff" .. hex .. "· " .. L(trackingStatus.label) .. "|r")
            row.title:SetTextColor(0.93, 0.93, 0.96)
        else
            row.cdmStatusKey = nil
            row.actionButton:Hide()
            row.title:ClearAllPoints()
            row.title:SetPoint("LEFT", row.icon, "RIGHT", 7, 0)
            row.title:SetPoint("RIGHT", row.ranks, "LEFT", -6, 0)
            local note = state == "pending" and L("loading") or L("invalid")
            row.title:SetText(ns.memberRowText(row.spellName, spellID, note))
            row.title:SetTextColor(state == "pending" and 0.75 or 1, state == "pending" and 0.78 or 0.65, state == "pending" and 0.84 or 0.38)
        end
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", triggerChild, "TOPLEFT", 2, -((index - 1) * ns.Layout.MEMBER_ROW_H))
        row:SetPoint("RIGHT", triggerChild, "RIGHT", -2, 0)
        row:Show()
    end
    for index = #(rule.spellIDs or {}) + 1, #triggerRows do triggerRows[index]:Hide() end
    triggerChild:SetHeight(math.max(1, #(rule.spellIDs or {}) * ns.Layout.MEMBER_ROW_H))
    triggerScroll:SetVerticalScroll(math.min(triggerScroll:GetVerticalScroll(), math.max(0, triggerChild:GetHeight() - triggerScroll:GetHeight())))

    local count = #(rule.spellIDs or {})
    local summary = count == 1 and L("1 trigger") or string.format(L("%d triggers"), count)
    if count > 0 then summary = summary .. " · " .. string.format(L("%d valid"), validCount) end
    if pendingCount > 0 then summary = summary .. " · " .. string.format(L("%d loading"), pendingCount) end
    if invalidCount > 0 then summary = summary .. " · " .. string.format(L("%d invalid"), invalidCount) end
    triggerStatus:SetText(summary)
    triggerStatus:SetTextColor(invalidCount > 0 and 1 or 0.72, invalidCount > 0 and 0.4 or 0.78, invalidCount > 0 and 0.3 or 0.86)
end

-- "NEW AURA GROUP" overview at the bottom of the Add Aura view: what Create aura will make, one compact row per
-- trigger (icon, name · id · category hint, x). The x removes a manual trigger or unticks a preset effect.
ns.AuraPresetUI.OVERVIEW_HEIGHT = 120
ns.AuraPresetUI.removeRow = function(data)
    local ui = ns.AuraPresetUI
    if not (data and ui.creationActive) then return end
    if data.manual then
        local draft = ui.creationDraft
        for index, spellID in ipairs(draft and draft.spellIDs or {}) do
            if spellID == data.id then
                table.remove(draft.spellIDs, index)
                break
            end
        end
        updateSelectedTriggers()
        ui.refreshOverview()
    elseif data.entryID then
        ui.selected[data.entryID] = false
        ui.refresh()
    end
end

ns.AuraPresetUI.buildOverview = function(panel)
    local ui = ns.AuraPresetUI
    ui.ovPanel = panel
    ui.ovHeading = createLabel(panel, "NEW AURA GROUP", "WoWraVoxFontNormal")
    ui.ovHeading:SetPoint("TOPLEFT", panel, "TOPLEFT", ns.Layout.PAD, -11)
    ui.ovHeading:SetTextColor(1, 0.82, 0.2)
    ui.ovCount = createLabel(panel, "", "WoWraVoxFontNormalSmall")
    ui.ovCount:SetPoint("TOPRIGHT", panel, "TOPRIGHT", ns.Layout.RIGHT, -13)
    ui.ovCount:SetJustifyH("RIGHT")
    ui.ovName = createLabel(panel, "", "WoWraVoxFontHighlight")
    ui.ovName:SetPoint("LEFT", ui.ovHeading, "RIGHT", 10, 0)
    ui.ovName:SetPoint("RIGHT", ui.ovCount, "LEFT", -10, 0)
    ui.ovName:SetJustifyH("LEFT")
    ui.ovName:SetWordWrap(false)
    ui.ovName:SetMaxLines(1)
    ui.ovEmpty = createLabel(panel, "Nothing selected yet.", "GameFontDisable")
    ui.ovEmpty:SetPoint("LEFT", panel, "LEFT", ns.Layout.PAD, -10)
    ui.ovScroll = CreateFrame("ScrollFrame", nil, panel, "UIPanelScrollFrameTemplate")
    ui.ovScroll:SetPoint("TOPLEFT", panel, "TOPLEFT", 10, -30)
    ui.ovScroll:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -27, 8)
    ui.ovChild = CreateFrame("Frame", nil, ui.ovScroll)
    ui.ovChild:SetSize(1, 1)
    ui.ovScroll:SetScrollChild(ui.ovChild)
    ui.ovScroll:HookScript("OnSizeChanged", function(self, width) ui.ovChild:SetWidth(math.max(1, width - 4)) end)
    ns.Skin.Register(ui.ovScroll, "scrollTrack")
    ns.Skin.Register(ui.ovScroll, "scrollThumb")
    ui.ovRows = {}
end

ns.AuraPresetUI.makeOverviewRow = function()
    local ui = ns.AuraPresetUI
    local row = CreateFrame("Frame", nil, ui.ovChild)
    row:SetHeight(ns.Layout.MEMBER_ROW_H)
    ns.setupMemberRow(row)
    row.remove:SetScript("OnClick", function() ui.removeRow(row.data) end)
    addHelpTooltip(row.remove, "Remove from group",
        "Remove this trigger from the new group. A preset effect is unticked in the list above.")
    ns.Skin.Register(row, "memberRow")
    ns.Skin.Register(row.remove, "dangerButton")
    ns.skinIconFrame(row.icon)
    ui.ovRows[#ui.ovRows + 1] = row
    return row
end

ns.AuraPresetUI.refreshOverview = function()
    local ui = ns.AuraPresetUI
    if not (ui.creationActive and ui.ovScroll) then return end
    local specID = ns.Profiles and ns.Profiles.GetCurrentSpecialization and ns.Profiles.GetCurrentSpecialization()
    local group = ui.pendingGroup(specID)
    ui.pending = group
    local count = #group.rows
    ui.ovName:SetText(group.name)
    ui.ovCount:SetText(string.format(L(count == 1 and "%d effect" or "%d effects"), count))
    ui.ovEmpty:SetShown(count == 0)
    for index, data in ipairs(group.rows) do
        local row = ui.ovRows[index] or ui.makeOverviewRow()
        row.data = data
        row.icon:SetTexture(data.icon)
        row.title:SetText(ns.memberRowText(data.name, data.id, data.hint))
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", ui.ovChild, "TOPLEFT", 2, -((index - 1) * ns.Layout.MEMBER_ROW_H))
        row:SetPoint("RIGHT", ui.ovChild, "RIGHT", -2, 0)
        row:Show()
    end
    for index = count + 1, #ui.ovRows do ui.ovRows[index]:Hide() end
    ui.ovChild:SetHeight(math.max(1, count * ns.Layout.MEMBER_ROW_H))
end

-- Item rules list their members in the trigger panel: icon (click = pick another item), name, a tag that
-- switches item <-> slot tracking, and x to remove. Rows are built once and refilled.
ns.itemMemberRows = {}

function ns.createItemMemberRow(index)
    local row = CreateFrame("Frame", nil, triggerChild)
    row:SetHeight(ns.Layout.MEMBER_ROW_H)
    row.iconButton = CreateFrame("Button", nil, row)
    row.iconButton:SetSize(20, 20)
    row.iconButton:SetPoint("LEFT", row, "LEFT", 3, 0)
    row.icon = row.iconButton:CreateTexture(nil, "ARTWORK")
    row.icon:SetAllPoints(row.iconButton)
    row.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    row.iconButton:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square")
    row.title = row:CreateFontString(nil, "OVERLAY", "WoWraVoxFontHighlightSmall")
    row.title:SetPoint("LEFT", row.iconButton, "RIGHT", 7, 0)
    row.title:SetJustifyH("LEFT")
    row.title:SetWordWrap(false)
    row.title:SetMaxLines(1)
    row.tag = CreateFrame("Button", nil, row)
    row.tag:SetHeight(12)
    row.tag.text = row.tag:CreateFontString(nil, "OVERLAY", "WoWraVoxFontNormalSmall")
    row.tag.pad = ns.Skin.Data() and 12 or 0 -- texture skins: the tag art has 8 px end caps
    row.tag.text:SetPoint("LEFT", row.tag, "LEFT", row.tag.pad / 2, 0)
    row.remove = CreateFrame("Button", nil, row)
    row.remove:SetSize(22, 22)
    row.remove:SetPoint("RIGHT", row, "RIGHT", -4, 0)
    row.remove.mark = row.remove:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    row.remove.mark:SetPoint("CENTER", row.remove, "CENTER", 0, 0)
    row.remove.mark:SetText("×")
    row.remove.mark:SetTextColor(0.92, 0.38, 0.32)
    row.remove:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square")
    -- one line: icon | name · id (cut off, never wrapped) | item/slot tag | x
    row.tag:SetPoint("RIGHT", row.remove, "LEFT", -6, 0)
    row.title:SetPoint("RIGHT", row.tag, "LEFT", -8, 0)

    row.iconButton:SetScript("OnClick", function()
        local rule = selectedItem()
        if not (rule and ns.BeginItemPicker) then return end
        saveDetails()
        ns.BeginItemPicker(rule, index)
    end)
    row.tag:SetScript("OnClick", function()
        local rule = selectedItem()
        local member = rule and ns.itemMembers(rule)[index]
        if not member then return end
        saveDetails()
        local ok, reason = ns.setItemMemberMode(rule, index, member.slotID == nil)
        if not ok then
            setStatus(reason == "duplicate" and "Item already tracked."
                or (member.slotID and "No item in this equipment slot." or "Equip the item to track its slot."), true)
            return
        end
        ns.queueItemScan(0.1)
        refreshList()
        updateDetails()
    end)
    row.remove:SetScript("OnClick", function()
        local rule = selectedItem()
        if not rule then return end
        saveDetails()
        local ok, reason = ns.removeItemMember(rule, index)
        if not ok then
            if reason == "last" then setStatus("A rule needs at least one item.", true) end
            return
        end
        refreshList()
        updateDetails()
    end)
    row:SetScript("OnEnter", function(self)
        if not self.itemID then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        if not pcall(GameTooltip.SetItemByID, GameTooltip, self.itemID) then GameTooltip:SetText(self.title:GetText() or "") end
        GameTooltip:Show()
    end)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    addHelpTooltip(row.iconButton, "Change item", "Click to pick another equipped item for this rule.")
    addHelpTooltip(row.tag, "Item or slot",
        "Click to switch between this exact item and whatever is equipped in its slot. A swapped-in item never announces its equip lockout.")
    addHelpTooltip(row.remove, "Remove item", "Remove this entry from the rule.")
    ns.Skin.Register(row, "memberRow")
    ns.Skin.Register(row.tag, "tag")
    ns.Skin.Register(row.remove, "dangerButton")
    ns.skinIconFrame(row.icon)
    ns.itemMemberRows[index] = row
    return row
end

function ns.updateItemMembers()
    local rule = selectedItem()
    if not (triggerScroll and triggerChild and rule) then return end
    for _, auraRow in ipairs(triggerRows) do auraRow:Hide() end
    local members = ns.itemMembers(rule)
    for index, member in ipairs(members) do
        local row = ns.itemMemberRows[index] or ns.createItemMemberRow(index)
        local name, icon, equippedSlot = ns.itemMemberInfo(member)
        row.itemID = member.slotID and ns.getEquippedItemID(member.slotID) or member.itemID
        row.icon:SetTexture(icon or "Interface\\Icons\\INV_Misc_QuestionMark")
        row.title:SetText(ns.memberRowText(name or L("Not equipped"), row.itemID))
        -- A member whose item is not worn right now cannot announce anything: shown in amber.
        row.title:SetTextColor(equippedSlot and 0.93 or 1, equippedSlot and 0.93 or 0.65, equippedSlot and 0.96 or 0.25)
        row.tag.text:SetText(member.slotID and (ns.slotName(member.slotID) .. " · " .. L("Slot")) or L("Item"))
        row.tag:SetWidth(math.max(1, row.tag.text:GetStringWidth() + 4 + row.tag.pad))
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", triggerChild, "TOPLEFT", 2, -((index - 1) * ns.Layout.MEMBER_ROW_H))
        row:SetPoint("RIGHT", triggerChild, "RIGHT", -2, 0)
        row:Show()
    end
    for index = #members + 1, #ns.itemMemberRows do ns.itemMemberRows[index]:Hide() end
    triggerChild:SetHeight(math.max(1, #members * ns.Layout.MEMBER_ROW_H))
    triggerScroll:SetVerticalScroll(math.min(triggerScroll:GetVerticalScroll(), math.max(0, triggerChild:GetHeight() - triggerScroll:GetHeight())))
    triggerStatus:SetText(#members == 0 and L("Choose an equipped item")
        or #members == 1 and L("1 item") or string.format(L("%d items"), #members))
    triggerStatus:SetTextColor(0.72, 0.78, 0.86)
end

local function addTriggerIDs(ids)
    local rule = selectedAura()
    if not rule then return false end
    if type(ids) ~= "table" or #ids == 0 then
        setStatus("Enter one or more spell IDs.", true)
        return false
    end

    local known = {}
    for _, id in ipairs(rule.spellIDs) do known[id] = true end
    local additions = {}
    for _, id in ipairs(ids) do
        if not known[id] then
            known[id] = true
            table.insert(additions, id)
        end
    end
    if #additions == 0 then
        setStatus("All entered spell IDs are already in this rule.")
        return false
    end

    for _, id in ipairs(additions) do table.insert(rule.spellIDs, id) end
    triggerInputBox:SetText("")
    triggerInputBox:ClearFocus()
    if searchPopup then searchPopup:Hide() end
    rebuildAuraWatches()
    syncAllAuras(true)
    updateSelectedTriggers()
    layoutSharedEditor(true)
    refreshList()
    ns.AuraPresetUI.refreshOverview()
    setStatus(#additions == 1 and L("1 trigger added") or string.format(L("%d triggers added"), #additions))
    return true
end

ns.SkillTracking.isSealFamilyRule = function(rule)
    local families = auraTracker.config().families
    local family = families and families.seals
    return type(family) == "table" and rule and tostring(family.ruleID) == tostring(rule.id)
end

ns.SkillTracking.addAuraID = function(rule, spellID, castSpellID, auraName)
    if selectedAura() ~= rule or type(spellID) ~= "number" or spellID <= 0 or spellID ~= math.floor(spellID) then
        return false
    end
    if rule.builtin then return false end
    if ns.SkillTracking.isSealFamilyRule(rule) then
        if not validStoredSpellID(castSpellID) or type(auraName) ~= "string" then return false end
        local family = auraTracker.config().families.seals
        local match
        for _, row in ipairs(family.spells or {}) do
            if row.mappingVerified ~= true and (row.spellID == castSpellID or row.castID == castSpellID)
                and row.name == auraName then
                if match then return false end
                match = row
            end
        end
        if not match then return false end
        local evidence = { source = "learning", confirmed = true, castID = match.castID, auraID = spellID }
        if not ns.AuraTrackerFamily.ConfirmMapping(family, match.spellID, match.castID, spellID, evidence) then
            return false
        end
        normalizeAuraTrackerData(WoWraVoxDB)
        auraTracker.syncSealRule()
        if ns.AuraCDM and type(ns.AuraCDM.RefreshSignals) == "function" then
            ns.safeCall(ns.AuraCDM.RefreshSignals)
        end
        if ns._Aura.rebuildAuraWatches then ns._Aura.rebuildAuraWatches() end
        if ns._Aura.syncAllAuras then ns._Aura.syncAllAuras(true) end
        if optionsFrame and optionsFrame:IsShown() and refreshList then refreshList() end
        return true
    end
    return addTriggerIDs({ spellID })
end

runTriggerSearch = function(expectedGeneration)
    if not (triggerInputBox and triggerAddButton and searchPopup and selectedAuraRule) then return end
    if ns.spellSearch.bookInput then return end
    if expectedGeneration and expectedGeneration ~= searchGeneration then return end
    local query = trim(triggerInputBox:GetText())
    if query == "" then searchPopup:Hide(); return end
    local ids, isIDList = parseSpellIDs(query)
    local results, emptyText = {}, L("No matching spells.")
    local hasPending, exactNamePending = false, false
    local nameSearch = triggerAddButton.nameSearch
    local exactSearch = nameSearch and nameSearch.query == query and nameSearch.rule == selectedAuraRule
        and nameSearch.generation == searchGeneration
    local scan = ns.spellSearch.partial
    if not (scan and scan.query == query and scan.rule == selectedAuraRule
        and scan.generation == searchGeneration) then scan = nil end

    if isIDList and #ids > 0 then
        triggerAddButton:SetText(L("Add"))
        triggerAddButton:SetEnabled(true)
        if #ids > 1 then
            searchPopup:Hide()
            triggerStatus:SetText(L("Press Enter or Add to include these IDs."))
            triggerStatus:SetTextColor(0.72, 0.78, 0.86)
            return
        end
        results, hasPending = ns._Aura.searchAvailableSpells(query, nil, selectedAuraRule)
        if hasPending then emptyText = L("Checking spell data…") end
        triggerStatus:SetText(L("Press Enter or Add to include these IDs."))
        triggerStatus:SetTextColor(0.72, 0.78, 0.86)
    elseif query:find(",", 1, true) or tonumber(query) then
        searchPopup:Hide()
        triggerAddButton:SetText(L("Add"))
        triggerAddButton:SetEnabled(false)
        triggerStatus:SetText(L("Invalid ID list"))
        triggerStatus:SetTextColor(1, 0.35, 0.25)
        return
    else
        if not exactSearch then
            nameSearch = {
                query = query, rule = selectedAuraRule, generation = searchGeneration,
                id = ns.spellSearch.exactNameID(query),
            }
            triggerAddButton.nameSearch = nameSearch
            exactSearch = true
        end
        results, hasPending, exactNamePending = ns._Aura.searchAvailableSpells(
            query, exactSearch and nameSearch.id, selectedAuraRule)
        if exactSearch then nameSearch.pending = exactNamePending end
        local exactHit
        for _, result in ipairs(results) do
            if result.name:lower() == query:lower() then exactHit = exactHit or result end
        end
        if exactHit and nameSearch.explicit and nameSearch.id then
            exactHit.confirmOnly = true
        end
        for _, result in ipairs(results) do
            if result.origin == "Game search" then result.confirmOnly = true end
        end
        local selectedResult = triggerAddButton.selectedSearchResult
        local selectedReady = selectedResult and selectedResult.query == query
            and selectedResult.rule == selectedAuraRule and selectedResult.generation == searchGeneration
        if not selectedReady then
            triggerAddButton.selectedSearchResult = nil
            selectedResult = nil
        end
        if exactHit then
            -- Every ID with this exact name is added together: one name can belong to several spells (one per spec).
            local exactIDs = {}
            for _, result in ipairs(results) do
                if result.name:lower() == query:lower() then exactIDs[#exactIDs + 1] = result.id end
            end
            table.sort(exactIDs)
            triggerAddButton.exactResult = {
                query = query, rule = selectedAuraRule, generation = searchGeneration, id = exactIDs[1], ids = exactIDs,
            }
            triggerAddButton:SetText(L("Add"))
            triggerAddButton:SetEnabled(true)
            if scan and scan.running then scan.running = false end
        else
            triggerAddButton.exactResult = nil
            if scan and scan.running then
                triggerAddButton:SetText(L("Searching"))
                triggerAddButton:SetEnabled(false)
            elseif scan and scan.hasMore then
                triggerAddButton:SetText(L("Search more"))
                triggerAddButton:SetEnabled(true)
            else
                triggerAddButton:SetText(L("Search"))
                triggerAddButton:SetEnabled(#query >= 3 and not (scan and scan.unavailable))
            end
        end
        if selectedResult then
            triggerAddButton:SetText(L("Add"))
            triggerAddButton:SetEnabled(true)
        end
        if exactSearch and exactNamePending then
            emptyText = L("Checking spell data…")
        elseif scan and scan.unavailable then
            emptyText = L("Global spell search is unavailable. Try a Spell ID.")
        elseif scan and scan.running and #results == 0 then
            emptyText = string.format(L("Searching spell IDs… %d/%d"), scan.scanned or 0, ns.spellSearch.idsPerRequest)
        elseif scan and not scan.running and scan.hasMore and #results == 0 then
            emptyText = L("No matches in this range. Press Search more.")
        elseif hasPending then
            emptyText = L("Checking spell data…")
        end
    end

    local visible = math.min(#results, #searchRows, 6)
    for index, row in ipairs(searchRows) do
        local result = results[index]
        row.result = result
        if result and index <= 6 then
            if not result.icon and C_Spell and C_Spell.GetSpellTexture then
                local iconOK, iconValue = pcall(C_Spell.GetSpellTexture, result.id)
                if iconOK and (not issecretvalue or not issecretvalue(iconValue)) and type(iconValue) == "number" then
                    result.icon = iconValue
                end
            end
            row.icon:SetTexture(result.icon or "Interface\\Icons\\INV_Misc_QuestionMark")
            row.title:SetText(result.name)
            row.idText:SetText(tostring(result.id) .. " · " .. L(result.origin))
            local selected = triggerAddButton.selectedSearchResult
            row.selection:SetShown(selected and selected.id == result.id
                and selected.query == query and selected.rule == selectedAuraRule
                and selected.generation == searchGeneration or false)
            row:Show()
        else
            row.selection:Hide()
            row:Hide()
        end
    end
    searchPopup.empty:SetText(emptyText)
    searchPopup.empty:SetShown(visible == 0)
    searchPopup:SetHeight(math.max(36, visible * 36 + 8))
    searchPopup:Show()

    if isIDList and #ids == 1 then
        triggerStatus:SetText(L("Press Enter or Add to include these IDs."))
        triggerStatus:SetTextColor(0.72, 0.78, 0.86)
    elseif triggerAddButton.selectedSearchResult and triggerAddButton.selectedSearchResult.query == query
        and triggerAddButton.selectedSearchResult.rule == selectedAuraRule
        and triggerAddButton.selectedSearchResult.generation == searchGeneration then
        triggerStatus:SetText(L("Spell found. Press Add to include it."))
        triggerStatus:SetTextColor(0.72, 0.78, 0.86)
    elseif triggerAddButton.exactResult and triggerAddButton.exactResult.query == query
        and triggerAddButton.exactResult.rule == selectedAuraRule
        and triggerAddButton.exactResult.generation == searchGeneration then
        triggerStatus:SetText(L("Spell found. Press Add to include it."))
        triggerStatus:SetTextColor(0.72, 0.78, 0.86)
    elseif scan and scan.running then
        triggerStatus:SetText(string.format(L("Searching spell IDs… %d/%d"), scan.scanned or 0, ns.spellSearch.idsPerRequest))
        triggerStatus:SetTextColor(0.72, 0.78, 0.86)
    elseif scan and scan.hasMore then
        triggerStatus:SetText(string.format(L("%d matches. Press Search more."), #results))
        triggerStatus:SetTextColor(0.72, 0.78, 0.86)
    elseif exactSearch and exactNamePending then
        triggerStatus:SetText(L("Checking spell data…"))
        triggerStatus:SetTextColor(0.72, 0.78, 0.86)
    elseif hasPending then
        triggerStatus:SetText(L("Checking spell data…"))
        triggerStatus:SetTextColor(0.72, 0.78, 0.86)
    elseif visible > 0 then
        triggerStatus:SetText(string.format(L("%d matches"), #results))
        triggerStatus:SetTextColor(0.72, 0.78, 0.86)
    elseif scan and scan.unavailable then
        triggerStatus:SetText(L("Global spell search is unavailable. Try a Spell ID."))
        triggerStatus:SetTextColor(1, 0.72, 0.3)
    else
        triggerStatus:SetText(L("No matches. Try a spell ID."))
        triggerStatus:SetTextColor(0.72, 0.78, 0.86)
    end
end

local function createTriggerSearchPopup()
    searchPopup = CreateFrame("Frame", nil, detailPanel, "BackdropTemplate")
    searchPopup:SetPoint("TOPLEFT", triggerInputBox, "BOTTOMLEFT", -3, -3)
    searchPopup:SetPoint("TOPRIGHT", triggerAddButton, "BOTTOMRIGHT", 3, -3)
    searchPopup:SetSize(400, 36)
    searchPopup:SetFrameStrata("DIALOG")
    searchPopup:SetFrameLevel(detailPanel:GetFrameLevel() + 20)
    searchPopup:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        edgeSize = 1,
    })
    searchPopup:SetBackdropColor(0.045, 0.05, 0.065, 0.99)
    searchPopup:SetBackdropBorderColor(0.57, 0.45, 0.22, 1)
    searchPopup.empty = createLabel(searchPopup, "No matching spells.", "WoWraVoxFontHighlightSmall")
    searchPopup.empty:SetPoint("CENTER")
    for index = 1, 6 do
        local row = CreateFrame("Button", nil, searchPopup)
        row:SetPoint("TOPLEFT", searchPopup, "TOPLEFT", 5, -4 - (index - 1) * 36)
        row:SetPoint("TOPRIGHT", searchPopup, "TOPRIGHT", -5, -4 - (index - 1) * 36)
        row:SetHeight(34)
        row.selection = row:CreateTexture(nil, "BACKGROUND")
        row.selection:SetAllPoints(row)
        row.selection:SetColorTexture(0.68, 0.43, 0.08, 0.28)
        row.selection:Hide()
        ns.setupSpellSearchRow(row)
        row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
        addHelpTooltip(row, "Add trigger", "Click local spell suggestions to add. Select game-search results, then press Add.")
        row:SetScript("OnClick", function(self)
            if not (self.result and selectedAura()) then return end
            if self.result.confirmOnly then
                triggerAddButton.selectedSearchResult = {
                    id = self.result.id, query = trim(triggerInputBox:GetText()),
                    rule = selectedAura(), generation = searchGeneration,
                }
                runTriggerSearch(searchGeneration)
                return
            end
            addTriggerIDs({ self.result.id })
        end)
        searchRows[index] = row
    end
    searchPopup:Hide()
end

function SoundPicker.save(rule, eventKey, soundSelection)
    local mediaField = eventKey .. "SoundMediaName"
    if type(soundSelection) == "string" and soundSelection:sub(1, #NOTIFICATION_MEDIA_PREFIX) == NOTIFICATION_MEDIA_PREFIX then
        rule[mediaField] = soundSelection:sub(#NOTIFICATION_MEDIA_PREFIX + 1)
    else
        rule[mediaField] = nil
        rule[eventKey .. "SoundKitID"] = tonumber(soundSelection) or DEFAULT_NOTIFICATION_SOUND_KIT
    end
end

local function saveNotificationPanel(panel, rule, eventKey)
    local checked = panel.ttsEnabled:GetChecked()
    if eventKey == "ready" then
        rule.readyEnabled = ns.isChecked(checked)
        rule.message = panel.ttsMessage:GetText()
    else
        rule[eventKey .. "Enabled"] = ns.isChecked(checked)
        rule[eventKey .. "Message"] = panel.ttsMessage:GetText()
    end
    checked = panel.soundEnabled:GetChecked()
    rule[eventKey .. "SoundEnabled"] = ns.isChecked(checked)
    SoundPicker.save(rule, eventKey, panel.soundChoice.screenValue)
    local channel = panel.soundChannel.screenValue
    rule[eventKey .. "SoundChannel"] = NOTIFICATION_SOUND_CHANNEL_SET[channel] and channel or "Master"
    if panel.categoryChoice then
        rule[eventKey == "expire" and "expireCategory" or "alertCategory"] = panel.categoryChoice.screenValue or "none"
    end
    saveScreenRowProfile(panel.screen, rule)
end

local function loadNotificationPanel(panel, rule, eventKey)
    panel.ttsEnabled:SetChecked(eventKey == "ready" and rule.readyEnabled ~= false or rule[eventKey .. "Enabled"])
    panel.ttsMessage:SetText(eventKey == "ready" and rule.message or rule[eventKey .. "Message"] or "")
    panel.soundEnabled:SetChecked(rule[eventKey .. "SoundEnabled"])
    local mediaName = rule[eventKey .. "SoundMediaName"]
    local soundKitID = tonumber(rule[eventKey .. "SoundKitID"]) or DEFAULT_NOTIFICATION_SOUND_KIT
    local soundValue = mediaName and NOTIFICATION_MEDIA_PREFIX .. mediaName or soundKitID
    panel.soundChoice.screenValue = soundValue
    UIDropDownMenu_SetText(panel.soundChoice, SoundPicker.label(soundValue))
    local channel = NOTIFICATION_SOUND_CHANNEL_SET[rule[eventKey .. "SoundChannel"]]
        and rule[eventKey .. "SoundChannel"] or "Master"
    panel.soundChannel.screenValue = channel
    UIDropDownMenu_SetSelectedValue(panel.soundChannel, channel)
    UIDropDownMenu_SetText(panel.soundChannel, L(channel == "SFX" and "Sound effects" or channel))
    if panel.categoryChoice then
        local category = NOTIFICATION_CUE_ALIASES[rule[eventKey == "expire" and "expireCategory" or "alertCategory"]] or "none"
        panel.categoryChoice.screenValue = category
        UIDropDownMenu_SetSelectedValue(panel.categoryChoice, category)
        local categoryLabel = category == "none" and ns._Aura.noneCueLabel(rule, eventKey)
            or ns._Aura.cueLabel(category)
        UIDropDownMenu_SetText(panel.categoryChoice, categoryLabel)
    end
    loadScreenRowProfile(panel.screen, rule)
    ns.Layout.ensurePanelState(panel, rule)
    ns.setNotificationPanelShown(panel, true)
end

function saveDetails()
    if editorLoading or addRuleMode then return end
    ns.Layout.captureEditorState()
    local auraRule = selectedAura()
    if auraRule and ruleNameBox then
        auraRule.name = trim(ruleNameBox:GetText())
        saveNotificationPanel(ns.notificationPanels.apply, auraRule, "apply")
        saveNotificationPanel(ns.notificationPanels.expire, auraRule, "expire")
        if ns.notificationPanels.stacksReached then
            saveNotificationPanel(ns.notificationPanels.stacksReached, auraRule, "stacksReached")
        end
        if auraEditor.stackThresholdCheck and auraEditor.stackThresholdBox then
            local checked = auraEditor.stackThresholdCheck:GetChecked()
            auraRule.stackThresholdEnabled = ns.isChecked(checked)
            auraRule.stackThreshold = tonumber(auraEditor.stackThresholdBox:GetText())
                or tonumber(auraRule.stackThreshold) or 3
            auraRule.stackThreshold = ns._Aura.stackThreshold(auraRule)
            auraEditor.stackThresholdBox:SetText(tostring(auraRule.stackThreshold))
            if ns.SealEcho and ns.SealEcho.IsPreset(auraRule) then ns.SealEcho.RefreshBubbles() end
        end
        local nodePanel = ns.notificationPanels.beforeExpire
        if nodePanel.loadedKey and not ns.Markers.IsEndpoint(nodePanel.loadedKey) and ns.findMarker(auraRule, nodePanel.loadedKey) then
            saveNotificationPanel(nodePanel, auraRule, nodePanel.loadedKey)
        end
    else
        local readyRule = selectedItem() or selectedSkill()
        if readyRule and ruleNameBox then
            readyRule.name = trim(ruleNameBox:GetText())
            saveNotificationPanel(ns.notificationPanels.ready, readyRule, "ready")
            saveNotificationPanel(ns.notificationPanels.used, readyRule, "used")
            local nodePanel = ns.notificationPanels.beforeExpire
            if nodePanel.loadedKey and not ns.Markers.IsEndpoint(nodePanel.loadedKey) and ns.findMarker(readyRule, nodePanel.loadedKey) then
                saveNotificationPanel(nodePanel, readyRule, nodePanel.loadedKey)
            end
        end
    end
    refreshList()
end

function updateDetails()
    if not detailPanel then return end
    local previousPartialSearch = ns.spellSearch.partial
    searchGeneration = searchGeneration + 1
    if previousPartialSearch and selectedCategory == "auras"
        and previousPartialSearch.rule == selectedAuraRule
        and triggerInputBox and previousPartialSearch.query == trim(triggerInputBox:GetText()) then
        previousPartialSearch.generation = searchGeneration
    else
        ns._Aura.cancelPartialSpellSearch()
    end
    if searchPopup then searchPopup:Hide() end

    local auraRule = selectedAura()
    local itemRule = selectedItem()
    local skillRule = selectedSkill()
    local rule = auraRule or itemRule or skillRule
    local ruleChanged = lastRenderedRule ~= rule or lastRenderedCategory ~= selectedCategory
    if ruleChanged then
        ns.Layout.clampEditorScroll(0)
        if rule then ns.Layout.restoreEditorState(rule) end
    end
    if ns.screenAnchorTarget and ns.screenAnchorTarget.rule ~= rule then ns.setScreenAnchorUnlocked(ns.screenAnchorTarget, false) end
    detailPanel.emptyText:SetShown(not rule and not addRuleMode)
    local emptyText = selectedCategory == "auras" and "Select an aura group or add a new one."
        or selectedCategory == "items" and "Select an item rule or add an equipped item."
        or "Select a spell cooldown rule or add a spell from your spellbook."
    detailPanel.emptyText:SetText(L(emptyText))
    creationView:SetShown(addRuleMode)
    auraEditor.rulePanel:SetShown(not addRuleMode and rule ~= nil)
    for _, button in pairs(auraEditor.sectionButtons or {}) do button:SetShown(not addRuleMode and rule ~= nil) end
    auraEditor:SetShown(not addRuleMode and rule ~= nil)
    if editorScroll then editorScroll:SetShown(not addRuleMode and rule ~= nil) end
    if addRuleMode or not rule then
        if triggerAddButton then
            triggerAddButton.nameSearch = nil
            triggerAddButton.exactResult = nil
            triggerAddButton.selectedSearchResult = nil
            triggerAddButton:SetText(L("Add"))
            triggerAddButton:SetEnabled(false)
        end
    end
    if addRuleMode then return end
    if not rule then
        lastRenderedRule = nil
        lastRenderedCategory = nil
        return
    end

    if auraEditor.UpdateSpecializationFilter then auraEditor.UpdateSpecializationFilter(rule) end
    ns.Layout.ensurePanelState(auraEditor.voice, rule)

    local unchangedRule = lastRenderedRule == rule and lastRenderedCategory == selectedCategory
    local savedSearch = triggerAddButton and (triggerAddButton.nameSearch or triggerAddButton.exactResult)
    local preserveSearchQuery = savedSearch and triggerInputBox and savedSearch.rule == rule
        and savedSearch.query == trim(triggerInputBox:GetText())
    if not unchangedRule and ns.spellSearch.bookInput == triggerInputBox then ns.spellSearch.endBookSelection() end
    local keepTriggerQuery = unchangedRule and (triggerInputBox:HasFocus() or preserveSearchQuery
        or ns.spellSearch.bookInput == triggerInputBox)
    local query = keepTriggerQuery and triggerInputBox:GetText() or ""
    if not keepTriggerQuery then
        if triggerAddButton then
            triggerAddButton.nameSearch = nil
            triggerAddButton.exactResult = nil
            triggerAddButton.selectedSearchResult = nil
            triggerAddButton:SetText(L("Add"))
            triggerAddButton:SetEnabled(false)
        end
    else
        local nameSearch = triggerAddButton and triggerAddButton.nameSearch
        if nameSearch then
            if nameSearch.rule == rule and nameSearch.query == trim(query) then
                nameSearch.generation = searchGeneration
            elseif triggerAddButton then
                triggerAddButton.nameSearch = nil
            end
        end
        local exactResult = triggerAddButton and triggerAddButton.exactResult
        if exactResult then
            if exactResult.rule == rule and exactResult.query == trim(query) then
                exactResult.generation = searchGeneration
            elseif triggerAddButton then
                triggerAddButton.exactResult = nil
            end
        end
        local selectedResult = triggerAddButton and triggerAddButton.selectedSearchResult
        if selectedResult then
            if selectedResult.rule == rule and selectedResult.query == trim(query) then
                selectedResult.generation = searchGeneration
            elseif triggerAddButton then
                triggerAddButton.selectedSearchResult = nil
            end
        end
    end
    editorLoading = true
    ruleNameBox:SetText(rule.name or "")
    ruleEnabledCheck:SetChecked(rule.enabled)
    auraEditor.exportButton:SetShown(auraRule ~= nil and not auraRule.builtin)
    if auraRule then
        local firstID = auraRule.spellIDs[1]
        local info = firstID and getSpellInfo(firstID)
        auraEditor.ruleIcon:SetTexture(ns.resolveScreenIcon(auraRule, "apply") or (info and info.iconID) or "Interface\\Icons\\Spell_Nature_Rejuvenation")
        auraEditor.heading:SetText(L("AURA RULE"))
        auraEditor.oneEffectCheck:Show()
        auraEditor.oneEffectLabel:Show()
        auraEditor.oneEffectCheck:SetChecked(auraRule.oneEffect == true)
        auraEditor.oneEffectCheck:SetEnabled(not auraRule.builtin)
        auraEditor.iconButton:Hide()
        itemSourceText:Hide()
        triggerLabel:SetText(L("TRIGGERS"))
        triggerLabel:Show()
        triggerInputBox:Show()
        triggerPlaceholder:SetShown(not keepTriggerQuery or trim(query) == "")
        triggerAddButton:Show()
        triggerStatus:Show()
        triggerScroll.backdrop:Show()
        triggerScroll:Show()
        ns.setNotificationPanelShown(ns.notificationPanels.ready, false)
        auraEditor.skillLearnButton:Hide()
        auraEditor.skillLearningStatus:Hide()
        readyLabel:Hide()
        readyMessageBox:Hide()
        testItemButton:Hide()
        loadNotificationPanel(ns.notificationPanels.apply, auraRule, "apply")
        loadNotificationPanel(ns.notificationPanels.expire, auraRule, "expire")
        loadNotificationPanel(ns.notificationPanels.stacksReached, auraRule, "stacksReached")
        auraEditor.stackThresholdCheck:SetChecked(auraRule.stackThresholdEnabled == true)
        auraEditor.stackThresholdBox:SetText(tostring(ns._Aura.stackThreshold(auraRule)))
        local nodeKey = ns.SelectedMarkerKey(auraRule)
        local nodePanel = ns.notificationPanels.beforeExpire
        nodePanel.loadedKey = nil
        if not ns.Markers.IsEndpoint(nodeKey) then
            nodePanel.eventKey, nodePanel.key, nodePanel.screen.eventKey = nodeKey, nodeKey, nodeKey
            loadNotificationPanel(nodePanel, auraRule, nodeKey)
            nodePanel.loadedKey = nodeKey
            nodePanel.heading:SetText(ns.markerTitle(ns.findMarker(auraRule, nodeKey), auraRule))
        end
        layoutSharedEditor(true)
        if not keepTriggerQuery then triggerInputBox:SetText("") end
        updateSelectedTriggers()
        if ruleChanged then
            local state = ns.Layout.editorState[auraRule]
            triggerScroll:SetVerticalScroll(state and state.sourceScroll or 0)
        end
        ns.AuraPresetUI.refresh()
    elseif itemRule or skillRule then
        local readyRule = itemRule or skillRule
        local skillInfo = skillRule and getSpellInfo(skillRule.spellID)
        auraEditor.ruleIcon:SetTexture(ns.resolveScreenIcon(readyRule, "ready") or readyRule.icon
            or (skillInfo and skillInfo.iconID) or "Interface\\Icons\\INV_Misc_QuestionMark")
        auraEditor.heading:SetText(L(itemRule and "ITEM RULE" or "SPELL COOLDOWN"))
        auraEditor.oneEffectCheck:Hide()
        auraEditor.oneEffectLabel:Hide()
        auraEditor.iconButton:SetShown(itemRule ~= nil)
        -- Items list their members here. Cooldown rules show the selected spell.
        triggerLabel:SetShown(itemRule ~= nil)
        if itemRule then triggerLabel:SetText(L("ITEMS")) end
        triggerInputBox:Hide()
        triggerPlaceholder:Hide()
        triggerAddButton:SetShown(itemRule ~= nil)
        if itemRule then
            triggerAddButton:SetText(L("Add item"))
            triggerAddButton:SetEnabled(true)
        end
        triggerStatus:SetShown(itemRule ~= nil)
        triggerScroll.backdrop:Show()
        triggerScroll:SetShown(itemRule ~= nil)
        for _, auraRow in ipairs(triggerRows) do auraRow:Hide() end
        itemSourceText:Show()
        ns.setNotificationPanelShown(ns.notificationPanels.apply, false)
        ns.setNotificationPanelShown(ns.notificationPanels.expire, false)
        if skillRule then
            auraEditor.skillSpellText:SetText(("%s  ·  ID %d"):format(
                (skillInfo and skillInfo.name) or skillRule.name or L("Spell"), skillRule.spellID))
            ns.SkillTracking.NormalizeRule(skillRule)
            UIDropDownMenu_SetSelectedValue(auraEditor.skillTriggerDropdown, skillRule.triggerType)
            UIDropDownMenu_SetText(auraEditor.skillTriggerDropdown, L(ns.SkillTracking.GetTriggerLabel(skillRule.triggerType)))
        end
        loadNotificationPanel(ns.notificationPanels.ready, readyRule, "ready")
        loadNotificationPanel(ns.notificationPanels.used, readyRule, "used")
        local nodeKey = ns.SelectedMarkerKey(readyRule)
        local nodePanel = ns.notificationPanels.beforeExpire
        nodePanel.loadedKey = nil
        if not ns.Markers.IsEndpoint(nodeKey) and ns.findMarker(readyRule, nodeKey) then
            nodePanel.eventKey, nodePanel.key, nodePanel.screen.eventKey = nodeKey, nodeKey, nodeKey
            loadNotificationPanel(nodePanel, readyRule, nodeKey)
            nodePanel.loadedKey = nodeKey
            nodePanel.heading:SetText(ns.markerTitle(ns.findMarker(readyRule, nodeKey), readyRule))
        end
        layoutSharedEditor(false)
        itemSourceText:Show()
        ns.itemHelpButton:SetShown(itemRule ~= nil)
        if itemRule then
            local choosingStarter = ns.isEmptyStarter(itemRule)
            ns.updateItemMembers()
            if choosingStarter then
                itemSourceText:SetText(L("Choose an equipped item"))
                itemSourceText:SetTextColor(1, 0.82, 0.2)
                testItemButton:SetText(L("Choose item"))
                testItemButton:SetEnabled(true)
                testItemButton:SetScript("OnClick", function() if ns.BeginItemPicker then ns.BeginItemPicker() end end)
            else
                itemSourceText:SetText("")
                testItemButton:SetText(L("Test"))
                if ns.TestCurrentReady then testItemButton:SetScript("OnClick", ns.TestCurrentReady) end
            end
        else
            itemSourceText:SetText(string.format(L("Spellbook · ID %d"), skillRule.spellID))
            itemSourceText:SetTextColor(0.55, 0.86, 0.62)
            testItemButton:SetText(L("Test"))
            testItemButton:SetScript("OnClick", ns.TestCurrentReady)
        end
    end

    UIDropDownMenu_SetSelectedValue(voiceDropdown, rule.voiceID)
    UIDropDownMenu_SetText(voiceDropdown, voiceName(rule.voiceID))
    volumeSlider:SetValue(rule.volume)
    volumeValue:SetText(tostring(rule.volume))
    auraEditor.speedSlider:SetValue(rule.speechSpeed)
    auraEditor.speedValue:SetText(tostring(rule.speechSpeed) .. "%")
    if keepTriggerQuery then
        triggerInputBox:SetText(query)
    end
    editorLoading = false
    lastRenderedRule = rule
    lastRenderedCategory = selectedCategory
    ns.Layout.captureEditorState(rule)
    if keepTriggerQuery then
        searchGeneration = searchGeneration + 1
        local generation = searchGeneration
        if triggerAddButton and triggerAddButton.nameSearch then triggerAddButton.nameSearch.generation = generation end
        if triggerAddButton and triggerAddButton.exactResult then triggerAddButton.exactResult.generation = generation end
        C_Timer.After(0.18, function()
            if optionsFrame and optionsFrame:IsShown() and selectedAura() == rule
                and triggerInputBox:HasFocus() and trim(triggerInputBox:GetText()) == trim(query) then
                runTriggerSearch(generation)
            end
        end)
    end
    updatePreviewButtons()
end

local function showCreationOptions()
    if not creationView then return end
    creationView.auraButton:Show()
    creationView.itemButton:Show()
    creationView.skillButton:Show()
    creationView.windfuryButton:Show()
    creationView.importButton:Show()
    if creationView.classPresetPanel then
        local className, playerClass = UnitClass("player")
        local hasClassPreset = playerClass == "PALADIN"
        creationView.classPresetPanel:SetShown(hasClassPreset)
        creationView.classDivider:SetShown(hasClassPreset)
        creationView.classPresetPanel.heading:SetText(string.format(L("Class Detected: %s"), className or L("Paladin")))
        if creationView.echoesButton then
            local available = hasClassPreset and ns.SealEcho.IsAvailable()
            creationView.echoesButton:SetShown(available)
            if available then
                creationView.classPresetPanel.heading:SetText(string.format(L("Class Detected: %s (Level %d)"),
                    className or L("Paladin"), ns.SealEcho.GetLevel()))
                creationView.echoesButton.description:SetText(L("Unsealed Wrath detected. Experimental solo audio at 3 stacks."))
            end
            creationView:layoutOptions()
        end
    end
end

local function resetSkillCreationSearch()
    skillSearchGeneration = skillSearchGeneration + 1
    if skillSearchPopup then skillSearchPopup:Hide() end
    if skillSearchBox then
        skillSearchBox.bookButton:Hide()
        skillSearchBox:SetText("")
        skillSearchBox:ClearFocus()
        skillSearchBox:Hide()
    end
    if skillSearchStatus then skillSearchStatus:Hide() end
    if creationView then
        creationView.replaceSkill = nil
        creationView.heading:SetText(L("ADD RULE"))
    end
    showCreationOptions()
end

function ns.ReplaceSkillSource(rule, result, oldSpellName)
    for _, existing in ipairs(WoWraVoxDB.skills) do
        if existing ~= rule and existing.spellID == result.id then return false end
    end
    if rule.spellID == result.id then return true end
    ns.SkillTracking.ResetRule(rule)
    ns.cooldownStopRule(rule)
    if rule.name == oldSpellName then rule.name = result.name end
    rule.spellID, rule.icon = result.id, result.icon
    if (rule.triggerType == "chargeGained" or rule.triggerType == "chargeSpent")
        and not ns.SkillTracking.HasCharges(result.id) then
        rule.triggerType = "cooldown"
    end
    return true
end

local function selectSkillSearchResult(result)
    if not result then return end
    local replacement = creationView.replaceSkill
    if replacement then
        if selectedSkill() ~= replacement or not ruleIsCurrent("skills", replacement) then
            ns.CancelAddRuleView()
            return
        end
        local oldSpell = getSpellInfo(replacement.spellID)
        if not ns.ReplaceSkillSource(replacement, result, oldSpell and oldSpell.name) then
            setStatus(L("That spell already has a rule."), true)
            return
        end
        ns.CancelAddRuleView()
        refreshList()
        scanSkillRules()
        return
    end
    for _, rule in ipairs(WoWraVoxDB.skills) do
        if rule.spellID == result.id then
            addRuleMode = false
            resetSkillCreationSearch()
            selectedCategory, selectedSkillRule = "skills", rule
            refreshList()
            updateDetails()
            return
        end
    end
    local rule = newSkillRule(result.id, result.name, result.icon)
    ns.registerNewRule(rule, "skills")
    table.insert(WoWraVoxDB.skills, rule)
    addRuleMode = false
    resetSkillCreationSearch()
    selectedCategory, selectedSkillRule = "skills", rule
    refreshList()
    updateDetails()
    scanSkillRules()
end

local function runSkillSearch(expectedGeneration)
    if not (skillSearchBox and skillSearchPopup and skillSearchBox:IsVisible()) then return end
    if ns.spellSearch.bookInput then return end
    if expectedGeneration and expectedGeneration ~= skillSearchGeneration then return end
    local query = trim(skillSearchBox:GetText())
    if query == "" then
        skillSearchPopup:Hide()
        skillSearchStatus:SetText(L("Enter a spell name or ID, or Shift-click in the spellbook."))
        return
    end
    local results, pending = ns.spellSearch.skillResults(query)
    local visible = math.min(#results, #skillSearchRows)
    for index, row in ipairs(skillSearchRows) do
        local result = results[index]
        row.result = result
        if result then
            row.icon:SetTexture(result.icon or "Interface\\Icons\\INV_Misc_QuestionMark")
            row.title:SetText(result.name)
            row.idText:SetText(tostring(result.id) .. " · " .. L(result.origin))
            row:Show()
        else
            row:Hide()
        end
    end
    local emptyText = L(pending and "Checking spell data…" or "No matching spells.")
    skillSearchPopup.empty:SetText(emptyText)
    skillSearchPopup.empty:SetShown(visible == 0)
    skillSearchPopup:SetHeight(math.max(36, visible * 36 + 8))
    skillSearchPopup:Show()
    skillSearchStatus:SetText(visible > 0 and string.format(L("%d matches"), #results) or emptyText)
    return results, pending
end

showAddRuleView = function()
    addRuleMode = true
    searchGeneration = searchGeneration + 1
    if searchPopup then searchPopup:Hide() end
    resetSkillCreationSearch()
    updateDetails()
end

ns.ShowAddRuleView = showAddRuleView
ns.AuraPresetUI.beginCreation = function()
    local ui = ns.AuraPresetUI
    if ui.creationActive or not (creationView.manualPanel and creationView.presetPanel) then return end
    ui.previousSelection = {
        category = selectedCategory, aura = selectedAuraRule, item = selectedItemRule, skill = selectedSkillRule,
    }
    ui.creationDraft = ns.newAuraRule()
    ui.creationActive = true
    selectedCategory, selectedAuraRule = "auras", ui.creationDraft
    ui.selected, ui.rule, ui.specID, ui.hover, ui.focus = {}, nil, nil, nil, nil

    creationView.heading:SetText(L("ADD AURA"))
    creationView.auraButton:Hide()
    creationView.itemButton:Hide()
    creationView.skillButton:Hide()
    creationView.windfuryButton:Hide()
    creationView.importButton:Hide()
    creationView.classPresetPanel:Hide()
    creationView.classDivider:Hide()
    skillSearchBox:Hide()
    skillSearchStatus:Hide()
    creationView.manualPanel:ClearAllPoints()
    creationView.manualPanel:SetPoint("TOPLEFT", creationView, "TOPLEFT", 12, -52)
    creationView.manualPanel:SetPoint("TOPRIGHT", creationView, "TOPRIGHT", -12, -52)
    creationView.manualPanel:SetHeight(190)
    creationView.presetPanel:ClearAllPoints()
    creationView.presetPanel:SetPoint("TOPLEFT", creationView.manualPanel, "BOTTOMLEFT", 0, -6)
    -- Fixed window: 799 px view = 52 top + manual 190 + gap + presets (~380) + gap + overview 120 + 46 buttons.
    creationView.overviewPanel:ClearAllPoints()
    creationView.overviewPanel:SetPoint("BOTTOMLEFT", creationView, "BOTTOMLEFT", 12, 46)
    creationView.overviewPanel:SetPoint("BOTTOMRIGHT", creationView, "BOTTOMRIGHT", -12, 46)
    creationView.overviewPanel:SetHeight(ns.AuraPresetUI.OVERVIEW_HEIGHT)
    creationView.presetPanel:SetPoint("BOTTOMRIGHT", creationView.overviewPanel, "TOPRIGHT", 0, 6)
    creationView.manualPanel:Show()
    creationView.presetPanel:Show()
    creationView.overviewPanel:Show()
    creationView.backButton:Show()
    creationView.createAuraButton:Show()

    for _, control in ipairs({ triggerLabel, triggerHelpButton, triggerInputBox, triggerInputBox.bookButton, triggerPlaceholder, triggerAddButton, triggerStatus, triggerLegendLine, triggerScroll }) do
        control:SetParent(creationView.manualPanel)
        control:ClearAllPoints()
        control:Show()
    end
    triggerScroll.backdrop = creationView.manualPanel
    triggerLabel:SetText(L("TRIGGERS"))
    triggerLabel:SetPoint("TOPLEFT", creationView.manualPanel, "TOPLEFT", ns.Layout.PAD, -10)
    triggerLegendLine:SetPoint("BOTTOMLEFT", creationView.manualPanel, "BOTTOMLEFT", ns.Layout.PAD, 7)
    triggerLegendLine:SetPoint("RIGHT", creationView.manualPanel, "RIGHT", ns.Layout.RIGHT, 0)
    triggerHelpButton:SetPoint("LEFT", triggerLabel, "RIGHT", 6, 0)
    triggerHelpButton:Show()
    triggerInputBox:SetPoint("TOPLEFT", creationView.manualPanel, "TOPLEFT", ns.Layout.FIELD_X, -13)
    triggerInputBox:SetPoint("RIGHT", triggerInputBox.bookButton, "LEFT", -8, 0)
    triggerInputBox.bookButton:SetPoint("RIGHT", triggerAddButton, "LEFT", -6, 0)
    triggerInputBox:SetHeight(30)
    triggerPlaceholder:SetPoint("LEFT", triggerInputBox, "LEFT", 23, 0)
    triggerPlaceholder:SetPoint("RIGHT", triggerInputBox, "RIGHT", -8, 0)
    triggerAddButton:SetSize(ns.Layout.BUTTON_W, 30)
    triggerAddButton:SetPoint("TOPRIGHT", creationView.manualPanel, "TOPRIGHT", ns.Layout.RIGHT, -13)
    triggerAddButton:SetText(L("Add"))
    triggerAddButton:SetEnabled(false)
    triggerStatus:SetPoint("TOPLEFT", creationView.manualPanel, "TOPLEFT", ns.Layout.PAD, -51)
    triggerStatus:SetPoint("RIGHT", creationView.manualPanel, "RIGHT", ns.Layout.RIGHT, 0)
    triggerScroll:SetPoint("TOPLEFT", creationView.manualPanel, "TOPLEFT", 10, -70)
    triggerScroll:SetPoint("BOTTOMRIGHT", creationView.manualPanel, "BOTTOMRIGHT", -27, 27)

    triggerInputBox:SetText("")
    triggerPlaceholder:Show()
    updateSelectedTriggers()
    ui.refresh()
end

ns.AuraPresetUI.finishCreation = function(restoreSelection)
    local ui = ns.AuraPresetUI
    if not ui.creationActive then return end
    searchGeneration = searchGeneration + 1
    ns._Aura.cancelPartialSpellSearch()
    if searchPopup then searchPopup:Hide() end
    for _, control in ipairs({ triggerLabel, triggerHelpButton, triggerInputBox, triggerInputBox.bookButton, triggerPlaceholder, triggerAddButton, triggerStatus, triggerLegendLine, triggerScroll }) do
        control:SetParent(triggerPanel)
        control:ClearAllPoints()
    end
    triggerScroll.backdrop = triggerPanel
    triggerLegendLine:SetPoint("BOTTOMLEFT", triggerPanel, "BOTTOMLEFT", ns.Layout.PAD, 7)
    triggerLegendLine:SetPoint("RIGHT", triggerPanel, "RIGHT", ns.Layout.RIGHT, 0)
    triggerPlaceholder:SetPoint("LEFT", triggerInputBox, "LEFT", 23, 0)
    triggerPlaceholder:SetPoint("RIGHT", triggerInputBox, "RIGHT", -8, 0)
    triggerInputBox:SetText("")
    ui.creationActive = false
    ui.creationDraft = nil
    ui.selected, ui.rule, ui.specID, ui.hover, ui.focus = {}, nil, nil, nil, nil
    creationView.manualPanel:Hide()
    creationView.presetPanel:Hide()
    creationView.overviewPanel:Hide()
    creationView.backButton:Hide()
    creationView.createAuraButton:Hide()
    creationView.heading:SetText(L("ADD RULE"))
    showCreationOptions()
    local previous = ui.previousSelection
    ui.previousSelection = nil
    if restoreSelection and previous then
        selectedCategory = previous.category
        selectedAuraRule = ruleIsCurrent("auras", previous.aura) and previous.aura or nil
        selectedItemRule = ruleIsCurrent("items", previous.item) and previous.item or nil
        selectedSkillRule = ruleIsCurrent("skills", previous.skill) and previous.skill or nil
        local selected = selectedCategory == "auras" and selectedAuraRule
            or selectedCategory == "items" and selectedItemRule
            or selectedCategory == "skills" and selectedSkillRule
        if not selected then ns.SelectInitialRule() end
    end
    updateSelectedTriggers()
    ui.refresh()
end

ns.CancelAddRuleView = function()
    ns.AuraPresetUI.finishCreation(true)
    addRuleMode = false
    resetSkillCreationSearch()
    updateDetails()
end

local function buildEditorShell()
detailPanel = CreateFrame("Frame", nil, optionsFrame)
detailPanel:SetPoint("TOPLEFT", optionsFrame, "TOPLEFT", 394, -64)
detailPanel:SetPoint("BOTTOMRIGHT", optionsFrame, "BOTTOMRIGHT", -ns.Layout.MARGIN, ns.Layout.MARGIN + ns.Layout.statusHeight)

detailPanel.emptyText = createLabel(detailPanel, "Select a rule or add an aura group or item.", "WoWraVoxFontHighlight")
detailPanel.emptyText:SetPoint("CENTER")
detailPanel.emptyText:SetWidth(360)
detailPanel.emptyText:SetJustifyH("CENTER")

editorScroll = CreateFrame("ScrollFrame", nil, detailPanel, "UIPanelScrollFrameTemplate")
editorScroll:SetPoint("TOPLEFT", detailPanel, "TOPLEFT", 0, -2)
editorScroll:SetPoint("BOTTOMRIGHT", detailPanel, "BOTTOMRIGHT", -8, 0)
if editorScroll.ScrollBar then editorScroll.ScrollBar:Hide() end
editorScroll:EnableMouseWheel(true)
editorScroll:SetScript("OnMouseWheel", function(self, delta)
    self:SetVerticalScroll(math.max(0, math.min(self:GetVerticalScrollRange(), self:GetVerticalScroll() - delta * 48)))
end)
auraEditor = CreateFrame("Frame", nil, editorScroll)
auraEditor:SetSize(1, 620)
editorScroll:SetScrollChild(auraEditor)
local function resizeEditorChild()
    local scrollOffset = editorScroll:GetVerticalScroll()
    auraEditor:SetWidth(math.max(1, editorScroll:GetWidth() - 4))
    auraEditor:SetHeight(math.max(auraEditor.minimumContentHeight or 620, editorScroll:GetHeight()))
    if ns.screenControls.ready and auraEditor.voicePanel then
        layoutSharedEditor(selectedCategory == "auras")
    end
    ns.Layout.clampEditorScroll(scrollOffset)
end
editorScroll:HookScript("OnSizeChanged", resizeEditorChild)
C_Timer.After(0, resizeEditorChild)
    stylePanel(detailPanel, 0.09, 0.095, 0.105, false)
    auraEditor.rulePanel = CreateFrame("Frame", nil, detailPanel, "BackdropTemplate")
    auraEditor.rulePanel:SetPoint("TOPLEFT", detailPanel, "TOPLEFT", 3, -3)
    auraEditor.rulePanel:SetPoint("TOPRIGHT", detailPanel, "TOPRIGHT", -3, -3)
auraEditor.rulePanel:SetHeight(116)
stylePanel(auraEditor.rulePanel, 0.09, 0.095, 0.105, false)
auraEditor.heading = makeSectionLabel(auraEditor.rulePanel, "RULE", ns.Layout.PAD, -16)
auraEditor.ruleIcon = auraEditor.rulePanel:CreateTexture(nil, "ARTWORK")
auraEditor.ruleIcon:SetSize(38, 38)
auraEditor.ruleIcon:SetPoint("TOPLEFT", auraEditor.rulePanel, "TOPLEFT", 12, -34)
auraEditor.ruleIcon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
ns.skinIconFrame(auraEditor.ruleIcon)
-- Item rules only: clicking the icon re-opens the item picker for this rule.  Anchored to the
-- icon texture, so it follows every layoutSharedEditor placement.
auraEditor.iconButton = CreateFrame("Button", nil, auraEditor.rulePanel)
auraEditor.iconButton:SetAllPoints(auraEditor.ruleIcon)
auraEditor.iconButton:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square")
auraEditor.iconButton:SetScript("OnClick", function()
    if selectedCategory == "items" and selectedItemRule and ns.BeginItemPicker then
        ns.BeginItemPicker(selectedItemRule)
    end
end)
addHelpTooltip(auraEditor.iconButton, "Change item", "Click to pick another equipped item for this rule.")
auraEditor.iconButton:Hide()

ruleNameBox = createEditBox(auraEditor.rulePanel, 444, 30)
ruleNameBox:SetPoint("TOPLEFT", auraEditor.rulePanel, "TOPLEFT", 94, -58)
ruleEnabledCheck = CreateFrame("CheckButton", nil, auraEditor.rulePanel, "UICheckButtonTemplate")
ruleEnabledCheck:SetPoint("TOPLEFT", auraEditor.rulePanel, "TOPLEFT", 550, -48)
ruleEnabledCheck:SetSize(30, 30)
auraEditor.enabledLabel = createLabel(auraEditor.rulePanel, "Active", "WoWraVoxFontNormalSmall")
auraEditor.enabledLabel:SetPoint("LEFT", ruleEnabledCheck, "RIGHT", 4, 0)
-- Aura groups only; updateDetails shows it for user groups and hides it for built-in ones.
auraEditor.exportButton = CreateFrame("Button", nil, auraEditor.rulePanel, "UIPanelButtonTemplate")
auraEditor.exportButton:SetSize(90, 24)
auraEditor.exportButton:SetPoint("LEFT", auraEditor.enabledLabel, "RIGHT", 18, 0)
auraEditor.exportButton:SetText(L("Export"))
auraEditor.exportButton:SetScript("OnClick", function()
    local rule = selectedAura()
    if rule then ns.ShareUI.openExport(rule) end
end)
ns.Skin.Register(auraEditor.exportButton, "button")
auraEditor.exportButton:Hide()

-- Aura rules only: all triggers count as one effect (announce the first start and the last end).
auraEditor.oneEffectCheck = CreateFrame("CheckButton", nil, auraEditor.rulePanel, "UICheckButtonTemplate")
auraEditor.oneEffectCheck:SetSize(24, 24)
auraEditor.oneEffectCheck:SetPoint("TOPLEFT", auraEditor.rulePanel, "TOPLEFT", 90, -87)
auraEditor.oneEffectLabel = createLabel(auraEditor.rulePanel, "Treat triggers as one effect", "WoWraVoxFontNormalSmall")
auraEditor.oneEffectLabel:SetPoint("LEFT", auraEditor.oneEffectCheck, "RIGHT", 4, 0)

    auraEditor.specFilter = CreateFrame("Frame", nil, auraEditor.rulePanel, "UIDropDownMenuTemplate")
    ns.Layout.setDropdownWidth(auraEditor.specFilter, 138)
    auraEditor.specFilterLabel = createLabel(auraEditor.rulePanel, "Specs", "WoWraVoxFontNormalSmall")
    auraEditor.UpdateSpecializationFilter = function(rule)
        local filter = auraEditor.specFilter
    filter.rule = rule
    local selected = {}
    for _, specID in ipairs(type(rule) == "table" and rule.specializationIDs or {}) do selected[specID] = true end
    UIDropDownMenu_SetText(filter, next(selected) and string.format(L("%d selected"), #rule.specializationIDs) or L("All specs"))
end
UIDropDownMenu_Initialize(auraEditor.specFilter, function(menu, level)
    local rule = auraEditor.specFilter.rule
    if not rule then return end
    local selected = {}
    for _, specID in ipairs(rule.specializationIDs or {}) do selected[specID] = true end
    local allInfo = UIDropDownMenu_CreateInfo()
    allInfo.text = L("All specializations")
    allInfo.isNotRadio = true
    allInfo.checked = function() return not rule.specializationIDs or #rule.specializationIDs == 0 end
    allInfo.func = function()
        if selectedRule() ~= rule then CloseDropDownMenus(); return end
        saveDetails()
        rule.specializationIDs = nil
        ns.RefreshRuleActivationState()
        CloseDropDownMenus()
    end
    UIDropDownMenu_AddButton(allInfo, level)

    local specs = ns.Profiles.GetCurrentClassSpecializations()
    local currentIDs = {}
    for _, spec in ipairs(specs) do currentIDs[spec.id] = true end
    local function addSpecChoice(specID, text)
        local info = UIDropDownMenu_CreateInfo()
        info.text = text
        info.value = specID
        info.isNotRadio = true
        info.checked = function() return selected[specID] == true end
        info.keepShownOnClick = true
        info.func = function()
            if selectedRule() ~= rule then CloseDropDownMenus(); return end
            saveDetails()
            local ids = {}
            local wasSelected = selected[specID] == true
            for _, id in ipairs(rule.specializationIDs or {}) do
                if id ~= specID then table.insert(ids, id) end
            end
            if not wasSelected then table.insert(ids, specID) end
            selected[specID] = not wasSelected
            rule.specializationIDs = ids
            ns.Profiles.NormalizeRuleSpecializations(rule)
            ns.RefreshRuleActivationState()
        end
        UIDropDownMenu_AddButton(info, level)
    end

    for _, spec in ipairs(specs) do addSpecChoice(spec.id, spec.name) end
    local otherIDs = {}
    for specID in pairs(selected) do
        if not currentIDs[specID] then table.insert(otherIDs, specID) end
    end
    table.sort(otherIDs)
    if #otherIDs > 0 then
        local titleInfo = UIDropDownMenu_CreateInfo()
        titleInfo.text = L("Other classes")
        titleInfo.isTitle = true
        titleInfo.notCheckable = true
        UIDropDownMenu_AddButton(titleInfo, level)
        for _, specID in ipairs(otherIDs) do addSpecChoice(specID, ns.Profiles.GetSpecializationLabel(specID)) end
    end
end)
addHelpTooltip(auraEditor.specFilter, "Specializations", "Choose the specializations for which this rule is active.")
ns.Skin.Register(auraEditor.specFilter, "dropdown")

end

local function buildTriggerControls()
    triggerPanel = CreateFrame("Frame", nil, auraEditor, "BackdropTemplate")
    stylePanel(triggerPanel, 0.07, 0.075, 0.085)
    triggerLabel = makeSectionLabel(triggerPanel, "TRIGGERS", 12, -8, true)
    triggerHelpButton = CreateFrame("Button", nil, triggerPanel)
    triggerHelpButton:SetSize(18, 18)
    triggerHelpButton.label = triggerHelpButton:CreateFontString(nil, "OVERLAY", "WoWraVoxFontNormalSmall")
    triggerHelpButton.label:SetAllPoints()
    triggerHelpButton.label:SetText("?")
    triggerHelpButton.label:SetTextColor(0.75, 0.78, 0.84)
    triggerHelpButton:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square")
    local trackingLegend = {}
    local trackingLegendText = {}
    for _, key in ipairs({ "direct", "ownCast", "tracked", "available", "unavailable", "unlearned", "unknown" }) do
        local status = AURA_TRACKING_STATUS[key]
        local label = L(status.label)
        trackingLegend[#trackingLegend + 1] = { text = label, r = status.color[1], g = status.color[2], b = status.color[3] }
        local hex = string.format("%02x%02x%02x", math.floor(status.color[1] * 255 + 0.5),
            math.floor(status.color[2] * 255 + 0.5), math.floor(status.color[3] * 255 + 0.5))
        trackingLegendText[#trackingLegendText + 1] = "|cff" .. hex .. label .. "|r"
    end
    addHelpTooltip(triggerHelpButton, "Effect status colors",
        "Each trigger row shows its combat tracking status. The legend at the bottom maps colors to statuses. The action button on CDM rows opens settings or a setup prompt.",
        trackingLegend)
    triggerLegendLine = triggerPanel:CreateFontString(nil, "OVERLAY", "WoWraVoxFontHighlightSmall")
    triggerLegendLine:SetPoint("BOTTOMLEFT", triggerPanel, "BOTTOMLEFT", ns.Layout.PAD, 7)
    triggerLegendLine:SetPoint("RIGHT", triggerPanel, "RIGHT", ns.Layout.RIGHT, 0)
    triggerLegendLine:SetHeight(14)
    triggerLegendLine:SetJustifyH("LEFT")
    triggerLegendLine:SetWordWrap(false)
    triggerLegendLine:SetMaxLines(1)
    triggerLegendLine:SetText(L("Tracking colors:") .. " " .. table.concat(trackingLegendText, " |cff8c929a·|r "))
    triggerLegendLine:Hide()
    triggerInputBox = createEditBox(triggerPanel, 300, 24)
    triggerInputBox.searchIcon = triggerInputBox:CreateTexture(nil, "ARTWORK")
    triggerInputBox.searchIcon:SetSize(14, 14)
    triggerInputBox.searchIcon:SetTexture("Interface\\Common\\UI-Searchbox-Icon")
    triggerInputBox:SetMaxLetters(180)
    triggerInputBox.bookButton = ns.spellSearch.createBookButton(triggerPanel, triggerInputBox)
    triggerPlaceholder = createLabel(triggerPanel, "Spell name, ID, or spellbook link", "GameFontDisableSmall")
    triggerPlaceholder:SetPoint("LEFT", triggerInputBox, "LEFT", 23, 0)
    triggerPlaceholder:SetPoint("RIGHT", triggerInputBox, "RIGHT", -8, 0)
 triggerPlaceholder:SetJustifyH("LEFT")
 triggerPlaceholder:SetTextColor(0.46, 0.5, 0.58)
triggerInputBox:SetScript("OnTextChanged", function(self)
    if editorLoading then return end
    local linkID = ns.spellSearch.linkID(self:GetText())
    if linkID then self:SetText(tostring(linkID)); return end
    searchGeneration = searchGeneration + 1
    ns._Aura.cancelPartialSpellSearch()
    triggerAddButton.nameSearch = nil
    triggerAddButton.exactResult = nil
    triggerAddButton.selectedSearchResult = nil
    local generation = searchGeneration
    local query = trim(self:GetText())
    searchPopup:Hide()
    triggerPlaceholder:SetShown(query == "")
    local ids, valid = parseSpellIDs(query)
    triggerAddButton:SetText(L(valid and #ids > 0 and "Add" or "Search"))
    triggerAddButton:SetEnabled(valid and #ids > 0)
    if query == "" then
        searchPopup:Hide()
        return
    end
    if valid and #ids > 0 then
        triggerStatus:SetText(L("Press Enter or Add to include these IDs."))
        triggerStatus:SetTextColor(0.72, 0.78, 0.86)
        if #ids == 1 then
            searchPopup:Hide()
            local ownerRule = selectedAura()
            C_Timer.After(0.18, function()
                if generation == searchGeneration and selectedAura() == ownerRule
                    and triggerInputBox:HasFocus() and trim(triggerInputBox:GetText()) == query
                    and optionsFrame:IsShown() then
                    runTriggerSearch(generation)
                end
            end)
        else
            searchPopup:Hide()
        end
        return
    end
    if tonumber(query) or query:find(",", 1, true) then
        triggerAddButton:SetText(L("Add"))
        searchPopup:Hide()
        triggerStatus:SetText(L("Invalid ID list"))
        triggerStatus:SetTextColor(1, 0.35, 0.25)
        return
    end
    if #query < 3 then
        searchPopup:Hide()
        return
    end
    triggerAddButton:SetText(L("Search"))
    triggerAddButton:SetEnabled(true)
    local ownerRule = selectedAura()
    C_Timer.After(0.18, function()
        if generation == searchGeneration and selectedAura() == ownerRule
            and triggerInputBox:HasFocus() and trim(triggerInputBox:GetText()) == query
            and optionsFrame:IsShown() then
            runTriggerSearch(generation)
        end
    end)
end)
triggerInputBox:SetScript("OnEnterPressed", function(self)
    local ids, valid = parseSpellIDs(self:GetText())
    if valid and #ids > 0 then addTriggerIDs(ids); return end
    -- An exact name with several IDs goes through Add, which adds all of them.
    local exactResult = triggerAddButton.exactResult
    if exactResult and exactResult.query == trim(self:GetText()) and exactResult.rule == selectedAura()
        and exactResult.generation == searchGeneration then
        triggerAddButton:Click()
        return
    end
    if triggerAddButton:IsEnabled() then triggerAddButton:Click() end
end)
triggerInputBox:SetScript("OnEscapePressed", function(self)
    self:ClearFocus()
    searchGeneration = searchGeneration + 1
    ns._Aura.cancelPartialSpellSearch()
    triggerAddButton.nameSearch = nil
    triggerAddButton.exactResult = nil
    triggerAddButton.selectedSearchResult = nil
    triggerAddButton:SetText(L("Add"))
    triggerAddButton:SetEnabled(false)
    searchPopup:Hide()
    if selectedAura() and not ns.AuraPresetUI.creationActive then layoutSharedEditor(true) end
end)
triggerAddButton = CreateFrame("Button", nil, triggerPanel, "UIPanelButtonTemplate")
triggerAddButton:SetSize(80, 24)
triggerAddButton:SetText(L("Add"))
triggerAddButton:SetEnabled(false)
triggerAddButton:SetScript("OnClick", function()
    if selectedItem() then
        -- Item rules: "Add item" opens the picker for one more member (or fills the starter rule).
        saveDetails()
        if ns.BeginItemPicker then
            ns.BeginItemPicker(nil, nil, not ns.isEmptyStarter(selectedItemRule) and selectedItemRule or nil)
        end
        return
    end
    local query = trim(triggerInputBox:GetText())
    local ids, valid = parseSpellIDs(query)
    if valid and #ids > 0 then
        addTriggerIDs(ids)
        return
    end
    local selectedResult = triggerAddButton.selectedSearchResult
    if selectedResult and selectedResult.query == query and selectedResult.rule == selectedAura()
        and selectedResult.generation == searchGeneration then
        addTriggerIDs({ selectedResult.id })
        return
    end
    local exactResult = triggerAddButton.exactResult
    if exactResult and exactResult.query == query and exactResult.rule == selectedAura()
        and exactResult.generation == searchGeneration then
        addTriggerIDs(exactResult.ids or { exactResult.id })
        return
    end
    local scan = ns.spellSearch.partial
    if scan and scan.query == query and scan.rule == selectedAura()
        and scan.generation == searchGeneration and scan.hasMore and not scan.running then
        ns.runPartialSpellSearch(query, scan.rule, searchGeneration, true)
        return
    end
    if #query < 3 or query:find(",", 1, true) or tonumber(query) then
        triggerAddButton:SetEnabled(false)
        triggerStatus:SetText(L("Enter valid spell IDs separated by commas."))
        triggerStatus:SetTextColor(1, 0.35, 0.25)
        return
    end
    runTriggerSearch(searchGeneration)
    local nameSearch = triggerAddButton.nameSearch
    if not nameSearch then return end
    nameSearch.explicit = true
    if not triggerAddButton.exactResult and not nameSearch.pending then
        ns.runPartialSpellSearch(query, nameSearch.rule, searchGeneration, false)
    end
end)
ns.Skin.Register(triggerAddButton, "button")
triggerStatus = createLabel(triggerPanel, "", "WoWraVoxFontNormalSmall")
triggerScroll =CreateFrame("ScrollFrame", nil, triggerPanel, "UIPanelScrollFrameTemplate")
triggerScroll.backdrop = triggerPanel
triggerChild = CreateFrame("Frame", nil, triggerScroll)
triggerChild:SetSize(1, 1)
triggerScroll:SetScrollChild(triggerChild)
triggerScroll:HookScript("OnSizeChanged", function(self, width)
    triggerChild:SetWidth(math.max(1, width - 4))
    updateSelectedTriggers()
    ns.updateItemMembers()
end)
ns.Skin.Register(triggerScroll, "scrollTrack")
ns.Skin.Register(triggerScroll, "scrollThumb")
itemSourceText = createLabel(auraEditor, "", "WoWraVoxFontNormalSmall")

end

local function createScreenChoiceDropdown(parent, width, choices, valueOf, textOf, onChange)
    local dropdown = CreateFrame("Frame", nil, parent, "UIDropDownMenuTemplate")
    ns.Layout.setDropdownWidth(dropdown, width)
    UIDropDownMenu_Initialize(dropdown, function(menu, level)
        for _, choice in ipairs(choices) do
            local chosen = choice
            local value = valueOf(chosen)
            local info = UIDropDownMenu_CreateInfo()
            info.text = textOf(chosen)
            info.value = value
            info.checked = dropdown.screenValue == value
            info.func = function()
                dropdown.screenValue = value
                onChange(value)
                UIDropDownMenu_SetSelectedValue(dropdown, value)
                UIDropDownMenu_SetText(dropdown, textOf(chosen))
                CloseDropDownMenus()
            end
            UIDropDownMenu_AddButton(info, level)
        end
    end)
    ns.Skin.Register(dropdown, "dropdown")
    return dropdown
end

function SoundPicker.preview(panel)
    if SoundPicker.handle and StopSound then pcall(StopSound, SoundPicker.handle) end
    SoundPicker.handle = nil
    local value = panel.soundChoice.screenValue
    local channel = panel.soundChannel.screenValue or "Master"
    local play = PlaySound
    if type(value) == "string" then
        play = PlaySoundFile
        value = fetchSharedMediaSound(value:sub(#NOTIFICATION_MEDIA_PREFIX + 1))
    end
    if value and play then
        local ok, played, handle = pcall(play, value, channel, true)
        if ok and played then
            SoundPicker.handle = handle
            setStatus("Sound test sent to WoW. Check audio in game.")
            return
        end
    end
    setStatus("Sound test could not be sent to WoW.", true)
end

-- One reusable list for all panels. Only visible rows own frames or click handlers.
function SoundPicker.build()
    local popup = CreateFrame("Frame", nil, UIParent)
    popup:Hide()
    popup:SetFrameStrata("FULLSCREEN_DIALOG")
    popup:SetClampedToScreen(true)
    popup:EnableMouse(true)
    popup:EnableMouseWheel(true)
    local count, height = 14, 22
    popup:SetSize(390, count * height + 42)
    local bg = popup:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0.045, 0.035, 0.025, 0.99)
    local slider = CreateFrame("Slider", nil, popup)
    slider:SetOrientation("VERTICAL")
    slider:SetPoint("TOPRIGHT", -5, -34)
    slider:SetPoint("BOTTOMRIGHT", -5, 8)
    slider:SetWidth(14)
    slider:SetValueStep(1)
    slider:SetObeyStepOnDrag(true)
    slider:SetThumbTexture("Interface\\Buttons\\UI-ScrollBar-Knob")
    slider:GetThumbTexture():SetSize(20, 32)
    local switch = CreateFrame("Button", nil, popup)
    switch:SetPoint("TOPLEFT", 8, -4)
    switch:SetSize(370, 26)
    switch:SetNormalFontObject(GameFontNormal)
    switch:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
    local rows = {}
    local function draw()
        local offset = math.floor(slider:GetValue() + 0.5)
        for i, row in ipairs(rows) do
            local item = popup.list[offset + i]
            row:SetShown(item ~= nil)
            if item then
                row.value = item.value
                row:SetEnabled(item.value ~= nil)
                row.text:SetText(item.text)
                row.text:SetFontObject(item.value and GameFontHighlight or GameFontNormal)
                row.check:SetShown(item.value ~= nil and popup.owner.screenValue == item.value)
                if offset + i == popup.cursor then row:LockHighlight() else row:UnlockHighlight() end
            end
        end
    end
    local function choose(row)
        local panel = popup.panel
        local rule = selectedRule()
        local key = panel.loadedKey or panel.eventKey
        if not rule or not key or not row.value then return end
        popup.owner.screenValue = row.value
        UIDropDownMenu_SetText(popup.owner, SoundPicker.label(row.value))
        SoundPicker.save(rule, key, row.value)
        SoundPicker.preview(panel)
        draw()
    end
    for i = 1, count do
        local row = CreateFrame("Button", nil, popup)
        rows[i] = row
        row:SetSize(360, height)
        row:SetPoint("TOPLEFT", 6, -34 - (i - 1) * height)
        row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
        row.check = row:CreateTexture(nil, "ARTWORK")
        row.check:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
        row.check:SetSize(20, 20)
        row.check:SetPoint("LEFT")
        row.text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        row.text:SetPoint("LEFT", 23, 0)
        row.text:SetPoint("RIGHT", -2, 0)
        row.text:SetJustifyH("LEFT")
        row.text:SetWordWrap(false)
        row:SetScript("OnClick", choose)
    end
    slider:SetScript("OnValueChanged", draw)
    popup:SetScript("OnMouseWheel", function(_, delta) slider:SetValue(slider:GetValue() - delta * 3) end)
    function popup:showList(extra)
        self.extra = extra
        self.list = extra and SoundPicker.catalog().extra or self.standard
        switch:SetShown(#SoundPicker.catalog().extra > 0)
        switch:SetText(extra and ("< " .. L("Sound")) or (L("More Blizzard sounds") .. " >"))
        local max = math.max(0, #self.list - count)
        slider:SetMinMaxValues(0, max)
        slider:SetShown(max > 0)
        local offset = 0
        for i, item in ipairs(self.list) do
            if item.value and item.value == self.owner.screenValue then offset = math.max(0, i - 5) break end
        end
        self.cursor = nil
        slider:SetValue(math.min(offset, max))
        draw()
    end
    -- A letter or digit moves to the next entry starting with it.
    function popup:jumpTo(letter)
        local total = #self.list
        local from = self.cursor or math.floor(slider:GetValue() + 0.5)
        for step = 1, total do
            local index = (from + step - 1) % total + 1
            local item = self.list[index]
            local text = item.value and item.text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|[rTt][^|]*", "")
            if text and text:sub(1, 1):upper() == letter then
                self.cursor = index
                slider:SetValue(math.min(math.max(0, index - 5), math.max(0, total - count)))
                draw()
                return
            end
        end
    end
    -- Keyboard only out of combat: passing other keys through is not allowed during combat.
    popup:SetScript("OnKeyDown", function(self, key)
        if InCombatLockdown() then return end
        local own = #key == 1 and key:match("%w") ~= nil
        self:SetPropagateKeyboardInput(not own)
        if own then self:jumpTo(key) end
    end)
    switch:SetScript("OnClick", function() popup:showList(not popup.extra) end)
    popup:SetScript("OnShow", function(self)
        self:RegisterEvent("GLOBAL_MOUSE_DOWN")
        self:RegisterEvent("PLAYER_REGEN_DISABLED")
        local free = not InCombatLockdown()
        if free then self:SetPropagateKeyboardInput(true) end
        self:EnableKeyboard(free)
    end)
    popup:SetScript("OnHide", function(self)
        self:UnregisterEvent("GLOBAL_MOUSE_DOWN")
        self:UnregisterEvent("PLAYER_REGEN_DISABLED")
    end)
    popup:SetScript("OnEvent", function(self, event)
        if event == "PLAYER_REGEN_DISABLED" then self:EnableKeyboard(false) return end
        if not self:IsMouseOver() and not self.owner.hit:IsMouseOver() then self:Hide() end
    end)
    return popup
end

function SoundPicker.create(panel)
    local dropdown = CreateFrame("Frame", nil, panel.frame, "UIDropDownMenuTemplate")
    ns.Layout.setDropdownWidth(dropdown, 140)
    ns.Skin.Register(dropdown, "dropdown")
    local hit = CreateFrame("Button", nil, dropdown)
    dropdown.hit = hit
    hit:SetFrameLevel(dropdown:GetFrameLevel() + 5)
    hit:SetPoint("TOPLEFT", ns.Layout.DD_INSET_L, 0)
    hit:SetPoint("BOTTOMRIGHT", -ns.Layout.DD_INSET_R, 0)
    hit:SetScript("OnClick", function()
        local popup = SoundPicker.popup or SoundPicker.build()
        SoundPicker.popup = popup
        if popup:IsShown() and popup.owner == dropdown then popup:Hide() return end
        CloseDropDownMenus()
        popup.owner, popup.panel = dropdown, panel
        popup.standard = SoundPicker.choices()
        popup:ClearAllPoints()
        if hit:GetBottom() < popup:GetHeight() then
            popup:SetPoint("BOTTOMLEFT", hit, "TOPLEFT")
        else
            popup:SetPoint("TOPLEFT", hit, "BOTTOMLEFT")
        end
        popup:showList(SoundPicker.catalog().isExtra[dropdown.screenValue] == true)
        popup:Show()
    end)
    dropdown:HookScript("OnHide", function()
        local popup = SoundPicker.popup
        if popup and popup.owner == dropdown then popup:Hide() end
    end)
    return dropdown
end

local function buildScreenRow(parent, eventKey)
    local row = {}
    row.eventKey = eventKey
    row.enabled = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    row.label = createLabel(parent, "Text", "WoWraVoxFontNormalSmall")
    row.label:SetMaxLines(1)
    row.iconEnabled = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    row.iconLabel = createLabel(parent, "Icon", "WoWraVoxFontNormalSmall")
    row.iconLabel:SetMaxLines(1)
    row.text = createEditBox(parent, 280, 24)
    row.preview = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    row.preview:SetSize(72, 24)
    row.preview:SetText(L("Preview"))
    row.iconMode = createScreenChoiceDropdown(parent, 190, ns._ScreenIcon.modeChoices,
        function(choice) return choice.value end,
        function(choice) return L(choice.label) end,
        function(value)
            local oldMode = row.iconModeValue or "spell"
            row.iconModeValue = value
            if value == "fixed" and not ns._ScreenIcon.isValid(row.iconTexture) then
                row.pendingIconPrevious = { mode = oldMode, texture = row.iconTexture }
                if ns.openScreenIconPicker(row) then return end
                row.iconModeValue = oldMode
                row.pendingIconPrevious = nil
                row.iconMode.screenValue = oldMode
                UIDropDownMenu_SetSelectedValue(row.iconMode, oldMode)
                UIDropDownMenu_SetText(row.iconMode, L(oldMode == "fixed" and "Fixed icon" or "Automatic spell icon"))
            end
            saveDetails()
            local rule = selectedRule()
            if rule then
                local profile = ns.getRuleScreenProfile(rule, row.eventKey)
                if profile then profile.iconMode = row.iconModeValue end
                if row.iconModeValue == value then
                    row.iconButton.icon:SetTexture(value == "fixed" and ns._ScreenIcon.texture(row.iconTexture)
                        or ns.resolveScreenIcon(rule, row.eventKey))
                end
            end
        end)
    row.iconMode.screenValue = "spell"
    row.iconButton = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    row.iconButton.icon = row.iconButton:CreateTexture(nil, "ARTWORK")
    row.iconButton.icon:SetSize(20, 20)
    row.iconButton.icon:SetPoint("LEFT", row.iconButton, "LEFT", 6, 0)
    row.iconButton.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    row.iconButton.icon:SetTexture(134400)
    row.iconButton.label = createLabel(row.iconButton, "Choose icon", "WoWraVoxFontNormalSmall")
    row.iconButton.label:SetPoint("LEFT", row.iconButton.icon, "RIGHT", 5, 0)
    row.iconButton.label:SetPoint("RIGHT", row.iconButton, "RIGHT", -4, 0)
    row.iconButton.label:SetJustifyH("CENTER")
    row.iconButton:SetScript("OnClick", function() ns.openScreenIconPicker(row) end)
    row.font = createScreenChoiceDropdown(parent, 116, SCREEN_FONT_CHOICES,
        function(choice) return choice.key end,
        function(choice) return L(choice.key) end,
        function(value)
            row.fontValue = value
            saveDetails()
            local profile = selectedRule() and ns.getRuleScreenProfile(selectedRule(), row.eventKey)
            if profile then profile.font = value; ns.applyScreenFrameStyle(row.frame, profile) end
        end)
    row.size = createScreenChoiceDropdown(parent, 72, SCREEN_SIZE_CHOICES,
        function(size) return tostring(size) end,
        function(size) return tostring(size) end,
        function(value)
            row.sizeValue = tonumber(value)
            saveDetails()
            local profile = selectedRule() and ns.getRuleScreenProfile(selectedRule(), row.eventKey)
            if profile then profile.size = ns.getScreenSizeValue(row.sizeValue); ns.applyScreenFrameStyle(row.frame, profile) end
        end)
    row.style = createScreenChoiceDropdown(parent, 150, SCREEN_STYLE_CHOICES,
        function(choice) return choice.key end,
        function(choice) return L(choice.label) end,
        function(value)
            row.styleValue = value
            saveDetails()
            local profile = selectedRule() and ns.getRuleScreenProfile(selectedRule(), row.eventKey)
            if profile then profile.style = value; ns.applyScreenFrameStyle(row.frame, profile) end
        end)
    row.animationLabel = createLabel(parent, "Animation", "WoWraVoxFontNormalSmall")
    row.animation = createScreenChoiceDropdown(parent, 170, ns.screenAnimationChoices,
        function(choice) return choice.key end,
        function(choice) return L(choice.label) end,
        function()
            saveDetails()
            showScreenRow(row, true)
            layoutSharedEditor(selectedCategory == "auras")
        end)
    row.glowSliders = {}
    for index, control in ipairs(ns.screenGlowControls) do
        local slider = makeVolumeSlider(parent, "TOPLEFT", parent, 0, 0, function(value)
            local rule = selectedRule()
            if not rule then return end
            local profile = ns.getRuleScreenProfile(rule, row.eventKey)
            profile.glow[control.key] = value
            row.glowSliders[index].caption:SetText(L(control.label) .. "  " .. value .. control.unit)
        end, control.min, control.max, 1)
        slider.caption = createLabel(slider, control.label, "WoWraVoxFontNormalSmall")
        slider.caption:SetPoint("BOTTOMLEFT", slider, "TOPLEFT", 0, 2)
        row.glowSliders[index] = slider
    end
    for _, key in ipairs({ "color", "glowColor" }) do
        local button = CreateFrame("Button", nil, parent, "BackdropTemplate")
        button:SetSize(26, 26)
        button:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
        button:SetBackdropColor(0.05, 0.05, 0.06, 1)
        button:SetBackdropBorderColor(0.72, 0.55, 0.22, 1)
        button.fill = button:CreateTexture(nil, "ARTWORK")
        button.fill:SetPoint("TOPLEFT", button, "TOPLEFT", 3, -3)
        button.fill:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", -3, 3)
        button:SetScript("OnClick", function() ns.openScreenColorPicker(row, key == "glowColor") end)
        ns.Skin.Register(button, "swatchFrame")
        row[key] = button
    end
    local glowColorLabel = createLabel(row.glowColor, "Glow color", "WoWraVoxFontNormalSmall")
    glowColorLabel:SetPoint("BOTTOMLEFT", row.glowColor, "TOPLEFT", 0, 0)
    row.anchor = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    row.anchor:SetSize(72, 24)
    row.anchor:SetText(L("Anchor"))
    row.anchor:SetScript("OnClick", function()
        saveDetails()
        local rule = selectedRule()
        if not rule then return end
        local frame = ns.getScreenFrame(rule, row.eventKey)
        if ns.screenAnchorUnlocked and ns.screenAnchorTarget == frame then
            ns.setScreenAnchorUnlocked(frame, false)
        else
            ns.setScreenAnchorUnlocked(frame, true)
        end
    end)
    ns.Skin.Register(row.preview, "button")
    ns.Skin.Register(row.anchor, "button")
    ns.Skin.Register(row.iconButton, "button")
    return row
end

-- Heading row of a panel (needs panel.frame, .heading, .key, .collapsible): the whole 34 px row is the click
-- target, chevron at PAD, grey hint on the right. Only collapsible panels (Application, Expiration, TTS) show it
-- and get the skin header art; the Ready panel builds it hidden. Create it before the panel's controls so they
-- stay on top of the row.
ns.Layout.buildPanelHeader = function(panel, title)
    panel.headerButton = CreateFrame("Button", nil, panel.frame)
    panel.headerButton:SetPoint("TOPLEFT", panel.frame, "TOPLEFT", 0, 0)
    panel.headerButton:SetPoint("TOPRIGHT", panel.frame, "TOPRIGHT", 0, 0)
    panel.headerButton:SetHeight(34)
    panel.headerButton:SetFrameLevel(panel.frame:GetFrameLevel() + 1)
    panel.headerButton:SetHighlightTexture("Interface\\Buttons\\WHITE8X8", "ADD")
    panel.headerButton:GetHighlightTexture():SetAlpha(0.07)
    panel.headerIndicator = panel.headerButton:CreateTexture(nil, "ARTWORK")
    panel.headerIndicator:SetSize(16, 16)
    panel.headerIndicator:SetPoint("LEFT", panel.headerButton, "LEFT", ns.Layout.PAD, 0)
    panel.headerHint = panel.headerButton:CreateFontString(nil, "OVERLAY", "WoWraVoxFontHighlightSmall")
    panel.headerHint:SetPoint("RIGHT", panel.headerButton, "RIGHT", ns.Layout.RIGHT, 0)
    panel.headerHint:SetTextColor(0.6, 0.6, 0.62)
    if panel.collapsible and ns.Skin.Data() then
        -- the header art (child frame) would cover a heading that belongs to panel.frame
        panel.heading:SetParent(panel.headerButton)
    end
    if panel.collapsible then
        ns.Skin.Register(panel.headerButton, "panelHeader")
        ns.Skin.Register(panel.headerIndicator, "chevron")
    end
    ns.Layout.refreshPanelHeader(panel)
    panel.headerButton:SetScript("OnClick", function()
        if not panel.collapsible then return end
        ns.Layout.setPanelExpanded(panel, not ns.Layout.isPanelExpanded(panel))
        if panel.ttsEnabled then ns.setNotificationPanelShown(panel, true) end
        layoutSharedEditor(selectedCategory == "auras")
    end)
    addHelpTooltip(panel.headerButton, title, "Click to expand or collapse this panel.")
end

-- A finished rank scan (SpellRanks.lua) can add IDs to watch: rebuild and re-read the current auras.
if ns.SpellRanks then
    ns.SpellRanks.OnScanned(function()
        rebuildAuraWatches()
        syncAllAuras(true)
        if updateDetails and selectedCategory == "auras" then ns.safeCall(updateDetails) end
    end)
end

local function buildAuraNotificationPanel(eventKey, title)
    local panel = {}
    panel.eventKey = eventKey
    panel.key = eventKey
    panel.collapsible = false
    panel.expanded = true
    panel.frame = CreateFrame("Frame", nil, auraEditor, "BackdropTemplate")
    panel.frame:SetHeight(162)
    stylePanel(panel.frame, 0.09, 0.095, 0.105)
    panel.heading = makeSectionLabel(panel.frame, title, 12, -8)
    ns.Layout.buildPanelHeader(panel, title)
    panel.ttsEnabled = CreateFrame("CheckButton", nil, panel.frame, "UICheckButtonTemplate")
    panel.ttsLabel = createLabel(panel.frame, "TTS", "WoWraVoxFontNormal")
    panel.ttsMessage = createEditBox(panel.frame, 300, 24)
    panel.ttsTest = CreateFrame("Button", nil, panel.frame, "UIPanelButtonTemplate")
    panel.ttsTest:SetSize(72, 24)
    panel.ttsTest:SetText(L("Test"))

    panel.soundEnabled = CreateFrame("CheckButton", nil, panel.frame, "UICheckButtonTemplate")
    panel.soundLabel = createLabel(panel.frame, "Sound", "WoWraVoxFontNormal")
    panel.soundChoice = SoundPicker.create(panel)
    panel.soundChannel = createScreenChoiceDropdown(panel.frame, 108, NOTIFICATION_SOUND_CHANNELS,
        function(choice) return choice.value end,
        function(choice) return L(choice.key) end,
        function(value)
            panel.soundChannel.screenValue = value
            saveDetails()
        end)
    panel.soundTest = CreateFrame("Button", nil, panel.frame, "UIPanelButtonTemplate")
    panel.soundTest:SetSize(56, 24)
    panel.soundTest:SetText(L("Preview"))
    panel.soundTest:SetScript("OnClick", function() SoundPicker.preview(panel) end)
    ns.Skin.Register(panel.ttsTest, "button")
    ns.Skin.Register(panel.soundTest, "button")
    if eventKey == "apply" or eventKey == "expire" then
        panel.categoryLabel = createLabel(panel.frame,
            eventKey == "apply" and L("Application category") or L("Expiration category"), "WoWraVoxFontNormalSmall")
        panel.categoryChoice = createScreenChoiceDropdown(panel.frame, 142, NOTIFICATION_CUE_CHOICES,
            function(choice) return choice.value end,
            function(choice)
                if choice.value == "none" then return ns._Aura.noneCueLabel(selectedRule(), eventKey) end
                return L(choice.label)
            end,
            function(value)
                panel.categoryChoice.screenValue = value
                saveDetails()
                rebuildAuraWatches()
                syncAllAuras(true)
            end)
        if eventKey == "apply" then
            addHelpTooltip(panel.categoryChoice, "Application category", "Choose a category sound for this effect. It can announce effects hidden in combat, when custom text is unavailable. A registered category sound replaces custom text without a duplicate announcement. Per effect uses each preset effect's own category.")
        else
            addHelpTooltip(panel.categoryChoice, "Expiration category", "Choose the category sound for expiration independently of application. Native category sounds require successful registration. Not used by rules that treat their triggers as one effect.")
        end
    end
    if eventKey == "apply" or eventKey == "expire" then
        addHelpTooltip(panel.ttsMessage, "Spoken text", nil, {
            { text = "Type {spell} to say the name of the aura that triggered.", font = { "Fonts\\ARIALN.TTF", 13, "" } },
        })
    end
    panel.screen = buildScreenRow(panel.frame, eventKey)
    ns.screenControls[eventKey] = panel.screen
    ns.notificationPanels[eventKey] = panel
    return panel
end

do
-- Timeline of an aura rule (Markers.lua): one line 0..100 % with a draggable diamond per node.
-- Click a node to edit its output below; drag it to move it; set timing in seconds from either end.
local timeline = {}
ns.timeline = timeline

-- The rule the timeline edits: an aura group, or an item / spell cooldown rule.
function ns.timelineRule() return selectedRule() end

function ns.SelectedMarkerKey(rule)
    rule = rule or ns.timelineRule()
    if rule and type(rule.markers) == "table" then
        for _, marker in ipairs(rule.markers) do
            if marker.key == selectedMarkerKey then return selectedMarkerKey end
        end
    end
    selectedMarkerKey = (rule and not rule.spellIDs) and "ready" or "apply"
    return selectedMarkerKey
end

-- spellID: select the node as seen by one spell of a group rule (its own track); nil = the group node itself.
function ns.SelectMarker(key, spellID)
    if key == selectedMarkerKey and spellID == timeline.spellID then return end
    saveDetails()
    selectedMarkerKey = key
    timeline.spellID = spellID
    timeline.inputRule, timeline.inputKey, timeline.inputSpellID, timeline.inputAnchor = nil, nil, nil, nil
    updateDetails()
end

-- Duration of one spell (readable is unknown out of combat here: override, else learned).
function ns.spellDuration(rule, spellID)
    if not (rule and ns.MarkerTimers and spellID) then return nil, true end
    return ns.SpellTiming.Effect(rule, spellID, nil, ns.learnedDurations())
end

-- Reference duration of the group line: the longest known one (a single spell: its own).
local function timelineDuration(rule)
    if not (rule and ns.MarkerTimers) then return nil, true end
    if not rule.spellIDs then return ns.cooldownDuration(rule) end
    local best, bestEstimated
    for _, spellID in ipairs(rule.spellIDs or {}) do
        local duration, estimated = ns.spellDuration(rule, spellID)
        if duration and (not best or duration > best) then best, bestEstimated = duration, estimated end
    end
    if best then return best, bestEstimated end
    return nil, true
end

function ns.spellDisplayName(spellID)
    local info = getSpellInfo(spellID)
    return info and info.name or ("#" .. tostring(spellID))
end

local function formatNumber(value)
    if not value then return "" end
    local text = string.format("%.2f", value):gsub("0+$", ""):gsub("%.$", "")
    return text
end

-- Inner nodes are numbered 1, 2, 3 ... from left to right; the number is shown on the line, the tab and the title.
local function markerNumber(rule, key)
    local n = 0
    for _, marker in ipairs(rule and rule.markers or {}) do
        if not ns.Markers.IsEndpoint(marker.key) then
            n = n + 1
            if marker.key == key then return n end
        end
    end
end

local function timingText(marker)
    return ns.Markers.TimingText(marker, formatNumber)
end

local function positionText(marker, duration, showTotal)
    if marker.anchor and marker.anchor ~= "percent" then
        if not (duration and duration > 0) or (marker.offset and (marker.offset <= 0 or marker.offset >= duration)) then
            return timingText(marker)
        end
    end
    local at = ns.Markers.Percent(marker, duration)
    local seconds = ns.Markers.Seconds(marker, duration)
    local text = formatNumber(at) .. "%"
    if seconds and duration and duration > 0 then
        text = text .. "  ·  " .. formatNumber(seconds)
        if showTotal then text = text .. " / " .. formatNumber(duration) end
        text = text .. " s"
    end
    return text
end

-- Preview follows the dragged point without changing the saved timing.
function timeline.showMode(anchor, chosen)
    timeline.modeStart:SetText((chosen and anchor == "start" and "|cffffd100" or "|cffffffff") .. L("After start") .. "|r")
    timeline.modeEnd:SetText((chosen and anchor == "end" and "|cffffd100" or "|cffffffff") .. L("Before end") .. "|r")
    if chosen and anchor == "start" then timeline.modeStart:LockHighlight() else timeline.modeStart:UnlockHighlight() end
    if chosen and anchor == "end" then timeline.modeEnd:LockHighlight() else timeline.modeEnd:UnlockHighlight() end
    timeline.valueUnit:SetText(not chosen and L("s after start") or "s")
end

function timeline.previewPosition(at, duration)
    if not at then
        ns.refreshTimeline(ns.timelineRule())
        return
    end
    if timeline.inputAnchor ~= "start" or timeline.modeChosen then
        timeline.inputAnchor, timeline.modeChosen = "start", false
        timeline.showMode("start", false)
    end
    timeline.validationText, timeline.valueEdited = nil, false
    timeline.positionLabel:SetTextColor(1, 1, 1)
    timeline.positionLabel:SetText(positionText({ anchor = "percent", at = at }, duration, true) .. "  ·  " .. L("relative"))
    if duration and duration > 0 then
        timeline.valueBox:SetText(formatNumber(duration * at / 100))
    else
        timeline.valueBox:SetText("")
    end
end

local function markerTitle(marker, rule)
    if marker.key == "apply" then
        return L("Start")
    end
    if marker.key == "expire" then return L("End") end
    if marker.key == "ready" then return L("Ready") end
    if marker.key == "used" then return L("Start") end
    local number = markerNumber(rule or ns.timelineRule(), marker.key)
    local title = L("Node") .. " " .. tostring(number or "?")
    if rule == ns.timelineRule() and marker.key == selectedMarkerKey and timeline.spellID then
        title = title .. "  ·  " .. ns.spellDisplayName(timeline.spellID)
    end
    return title
end
ns.markerTitle = markerTitle

local function findMarker(rule, key)
    for _, marker in ipairs(rule and rule.markers or {}) do
        if marker.key == key then return marker end
    end
end
ns.findMarker = findMarker

local function applyTiming(anchor)
    local rule = ns.timelineRule()
    if not rule or editorLoading then return end
    local key = ns.SelectedMarkerKey(rule)
    if ns.Markers.IsEndpoint(key) then return end
    local value = tonumber((timeline.valueBox:GetText():gsub(",", ".")))
    local spellID = timeline.spellID
    local selectedNode = spellID and ns.Markers.Effective(rule, spellID, key) or findMarker(rule, key)
    local duration
    if spellID then duration = ns.spellDuration(rule, spellID) else duration = timelineDuration(rule) end
    local current = selectedNode and selectedNode.anchor or "percent"
    local target = anchor or timeline.inputAnchor or (current == "end" and "end" or "start")
    if target ~= "start" and target ~= "end" then target = "start" end
    timeline.inputAnchor = target
    if anchor then timeline.modeChosen = true end
    timeline.showMode(target, timeline.modeChosen)
    timeline.valueEdited = false
    timeline.validationText = nil
    -- A deliberate mode selection converts the current position, including percent nodes.
    if anchor then
        value = nil
        if selectedNode and duration and duration > 0 then
            local seconds = ns.Markers.Seconds(selectedNode, duration)
            if seconds then value = target == "start" and seconds or duration - seconds end
        elseif current == target and selectedNode then
            value = selectedNode.offset
        end
        timeline.valueBox:SetText(value and formatNumber(value) or "")
    end
    -- Unknown duration cannot convert the point between anchors. Wait for the user to enter seconds.
    if not value then
        if not anchor then
            timeline.validationText = L("Enter seconds greater than zero.")
            timeline.positionLabel:SetText(timeline.validationText)
            timeline.positionLabel:SetTextColor(1, 0.4, 0.3)
            return
        end
        updateDetails()
        return
    end
    if value <= 0 or value >= math.huge then
        timeline.validationText = L("Enter seconds greater than zero.")
        timeline.positionLabel:SetText(timeline.validationText)
        timeline.positionLabel:SetTextColor(1, 0.4, 0.3)
        return
    end
    if duration and duration > 0 and value >= duration then
        timeline.validationText = L("Seconds must be less than the reference duration.")
        timeline.positionLabel:SetText(timeline.validationText)
        timeline.positionLabel:SetTextColor(1, 0.4, 0.3)
        return
    end
    if spellID then
        -- One spell of a group: only this spell's override changes; the group node stays.
        ns.Markers.SetOverrideTiming(rule, spellID, key, target, value, duration)
    else
        ns.Markers.SetTiming(rule, key, target, value, duration)
    end
    updateDetails()
end

local function applyDurationOverride()
    local rule = ns.timelineRule()
    if not rule or editorLoading then return end
    local raw = trim(timeline.durationBox:GetText())
    local value = tonumber((raw:gsub(",", ".")))
    if raw ~= "" and (not value or value <= 0 or value >= math.huge) then
        timeline.durationHint:SetText(L("Enter a positive duration or leave it empty."))
        timeline.durationHint:SetTextColor(1, 0.4, 0.3)
        return
    end
    rule.durationOverride = value
    updateDetails()
end

local function addNodeAt(rule, at)
    saveDetails()
    local key = ns.Markers.Add(rule, at)
    rule[key .. "Enabled"] = true
    rule[key .. "Message"] = ""
    ns.normalizeNotificationSettings(rule, selectedCategory)
    selectedMarkerKey, timeline.spellID = key, nil
    timeline.inputRule, timeline.inputKey, timeline.inputSpellID, timeline.inputAnchor = nil, nil, nil, nil
    updateDetails()
end

local function buildTimelinePanel()
    local frame = CreateFrame("Frame", nil, auraEditor, "BackdropTemplate")
    frame:SetHeight(166)
    stylePanel(frame, 0.09, 0.095, 0.105)
    timeline.frame = frame
    timeline.heading = makeSectionLabel(frame, L("Timeline"), 12, -8)

    local track = CreateFrame("Frame", nil, frame)
    track:SetHeight(34)
    timeline.track = track
    -- The line is display only; inner nodes can be dragged along it.
    track:EnableMouse(true)
    addHelpTooltip(track, "Timeline", "Drag to set a percentage. Enter seconds for a fixed time.")
    StaticPopupDialogs["WOWRAVOX_REMOVE_NODE"] = StaticPopupDialogs["WOWRAVOX_REMOVE_NODE"] or {
        text = L("Remove %s?"),
        button1 = YES or "Yes",
        button2 = NO or "No",
        OnAccept = function(_, data)
            if not (data and data.rule) then return end
            if ns.Markers.Remove(data.rule, data.key) then
                ns.normalizeNotificationSettings(data.rule, selectedCategory)
                if selectedMarkerKey == data.key then selectedMarkerKey = "apply" end
                updateDetails()
            end
        end,
        timeout = 0,
        whileDead = true,
        hideOnEscape = true,
        preferredIndex = 3,
    }
    local line = track:CreateTexture(nil, "BACKGROUND")
    line:SetColorTexture(0.35, 0.29, 0.18, 0.95)
    line:SetHeight(6)
    line:SetPoint("LEFT", track, "LEFT", 0, 0)
    line:SetPoint("RIGHT", track, "RIGHT", 0, 0)
    timeline.handles = {}
    timeline.addButton = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    timeline.addButton:SetSize(120, 24)
    timeline.addButton:SetText("+ " .. L("New node"))
    timeline.addButton:SetScript("OnClick", function()
        local rule = ns.timelineRule()
        if rule then addNodeAt(rule, 90) end
    end)
    timeline.removeButton = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    timeline.removeButton:SetSize(120, 24)
    timeline.removeButton:SetText(L("Remove node"))
    timeline.removeButton:SetScript("OnClick", function()
        local rule = ns.timelineRule()
        if not rule then return end
        local key = ns.SelectedMarkerKey(rule)
        StaticPopup_Show("WOWRAVOX_REMOVE_NODE", markerTitle(findMarker(rule, key) or { key = key, at = 0 }, rule),
            nil, { rule = rule, key = key })
    end)
    ns.Skin.Register(timeline.addButton, "button")
    ns.Skin.Register(timeline.removeButton, "button")
    -- Group rules (several spells): the heading shows the group name; its arrow shows one track per spell.
    timeline.toggle = CreateFrame("Button", nil, frame)
    timeline.toggle:SetSize(18, 18)
    timeline.toggle:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, -9)
    timeline.toggle:SetScript("OnClick", function()
        timeline.showSpells = not timeline.showSpells
        updateDetails()
    end)
    addHelpTooltip(timeline.toggle, "Spells", "Shows one track per spell. The group line sets a node for every spell; selecting a node on a spell's track and typing a value sets it for that spell only (marked blue). Seconds always belong to that spell's own duration.")
    timeline.toggle:Hide()
    timeline.relinkButton = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    timeline.relinkButton:SetSize(120, 24)
    timeline.relinkButton:SetText(L("Link to group"))
    timeline.relinkButton:SetScript("OnClick", function()
        local rule = ns.timelineRule()
        if rule and timeline.spellID and ns.Markers.ClearOverride(rule, timeline.spellID, ns.SelectedMarkerKey(rule)) then
            updateDetails()
        end
    end)
    ns.Skin.Register(timeline.relinkButton, "button")
    timeline.offButton = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    timeline.offButton:SetSize(180, 24)
    timeline.offButton:SetText(L("Remove from this spell"))
    timeline.offButton:SetScript("OnClick", function()
        local rule = ns.timelineRule()
        if rule and timeline.spellID and ns.Markers.DisableOverride(rule, timeline.spellID, ns.SelectedMarkerKey(rule)) then
            updateDetails()
        end
    end)
    ns.Skin.Register(timeline.offButton, "button")
    addHelpTooltip(timeline.offButton, "Remove from this spell", "This spell no longer uses the node; the group and the other spells keep it. It stays visible as a faint copy on this track, where you can link it back.")
    addHelpTooltip(timeline.relinkButton, "Link to group", "This spell has its own timing for the node. Linking it again makes it follow the group node.")
    timeline.spellRows = {}

    timeline.timingLabel = createLabel(frame, "Timing", "WoWraVoxFontNormal")
    timeline.modeStart = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    timeline.modeEnd = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    timeline.modeStart:SetSize(112, 24)
    timeline.modeEnd:SetSize(112, 24)
    timeline.modeStart:SetScript("OnClick", function() applyTiming("start") end)
    timeline.modeEnd:SetScript("OnClick", function() applyTiming("end") end)
    ns.Skin.Register(timeline.modeStart, "button")
    ns.Skin.Register(timeline.modeEnd, "button")
    timeline.valueBox = createEditBox(frame, 70, 28)
    timeline.valueUnit = createLabel(frame, "s", "WoWraVoxFontHighlight")
    timeline.positionLabel = createLabel(frame, "", "WoWraVoxFontHighlight")
    timeline.durationToggle = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    timeline.durationToggle:SetSize(145, 24)
    timeline.durationToggle:SetScript("OnClick", function()
        timeline.showDuration = not timeline.showDuration
        updateDetails()
    end)
    ns.Skin.Register(timeline.durationToggle, "button")
    timeline.durationLabel = createLabel(frame, "Manual duration", "WoWraVoxFontNormal")
    timeline.durationBox = createEditBox(frame, 70, 28)
    timeline.durationHint = createLabel(frame, "", "WoWraVoxFontHighlight")
    timeline.durationHint:SetTextColor(0.72, 0.72, 0.72)
    for _, box in ipairs({ timeline.valueBox, timeline.durationBox }) do box:SetMaxLetters(10) end
    timeline.valueBox:HookScript("OnTextChanged", function(_, userInput)
        if userInput then timeline.valueEdited = true end
    end)
    timeline.valueBox:HookScript("OnEditFocusLost", function()
        if timeline.valueEdited then applyTiming(nil) end
    end)
    timeline.durationBox:HookScript("OnTextChanged", function(_, userInput)
        if userInput then timeline.durationEdited = true end
    end)
    timeline.durationBox:HookScript("OnEditFocusLost", function()
        if timeline.durationEdited then
            timeline.durationEdited = false
            applyDurationOverride()
        end
    end)
    addHelpTooltip(timeline.addButton, "New node", "Adds a notification moment between start and end (at 90 %). Drag it or set seconds after the start / before the end below.")
    addHelpTooltip(timeline.removeButton, "Remove node", "Removes the selected node. Start and end stay; switch their outputs off instead.")
    addHelpTooltip(timeline.modeStart, "Timing", "Choose seconds after the start or before the end. The group line uses the longest known duration as a reference; each spell uses its own duration.")
    addHelpTooltip(timeline.modeEnd, "Timing", "Choose seconds after the start or before the end. The group line uses the longest known duration as a reference; each spell uses its own duration.")
    addHelpTooltip(timeline.valueBox, "Timing", "Seconds after the start or before the end, depending on the choice. Decimals allowed.")
    addHelpTooltip(timeline.durationBox, "Duration", "Duration in seconds. Empty uses the last readable duration of this effect. In combat a hidden duration is estimated from it; the end (100 %) always waits for the real end of the effect.")
    addHelpTooltip(timeline.durationToggle, "Duration", "Duration in seconds. Empty uses the last readable duration of this effect. In combat a hidden duration is estimated from it; the end (100 %) always waits for the real end of the effect.")
end

function timeline.cursorPercent(track)
    local width = track:GetWidth()
    local scale = track:GetEffectiveScale()
    if not width or width <= 0 or not scale or scale <= 0 then return nil end
    local left = track:GetLeft()
    if not left then return nil end
    local cursorX = GetCursorPosition() / scale
    return (cursorX - left) / width * 100
end

function timeline.handlePercent(handle, track)
    track = track or handle:GetParent()
    local width, left = track:GetWidth(), track:GetLeft()
    local center = handle:GetCenter()
    if not width or width <= 0 or not left or not center then return nil end
    return (center - left) / width * 100
end

function timeline.rememberNodePress(handle, button)
    if button ~= "LeftButton" then return end
    handle.dragSuppressClick = false
    handle.pressRule, handle.pressKey, handle.pressSpellID = ns.timelineRule(), handle.key, handle.spellID
    local track = handle:GetParent()
    handle.pressX = timeline.cursorPercent(track)
    handle.pressAt = timeline.handlePercent(handle, track)
end

function timeline.nodeClickTarget(handle)
    if handle.dragSuppressClick then
        handle.dragSuppressClick = false
        return ns.SelectedMarkerKey(), timeline.spellID
    end
    if handle.pressRule == ns.timelineRule() and handle.pressKey == handle.key and handle.pressSpellID == handle.spellID then
        return handle.key, handle.spellID
    end
    return ns.SelectedMarkerKey(), timeline.spellID
end

function timeline.nodeDragValid(handle, rule, key, spellID, selected)
    if not (rule and key and not ns.Markers.IsEndpoint(key)) then return false end
    if ns.timelineRule() ~= rule or handle.key ~= key or handle.spellID ~= spellID or not handle:IsVisible() then return false end
    if spellID then
        if not (handle.row and handle.row.spellID == spellID and handle:GetParent() == handle.row.track) then return false end
        local found = false
        for _, id in ipairs(rule.spellIDs or {}) do
            if id == spellID then found = true; break end
        end
        if not found then return false end
        local marker, _, off = ns.Markers.Effective(rule, spellID, key)
        if not marker or off then return false end
    elseif handle:GetParent() ~= timeline.track or not findMarker(rule, key) then
        return false
    end
    return not selected or (ns.SelectedMarkerKey(rule) == key and timeline.spellID == spellID)
end

function timeline.cancelNodeDrag(handle)
    local active = handle.dragRule ~= nil
    if active then
        handle.dragSuppressClick = true
        timeline.inputStoredAnchor = nil
    end
    handle:SetScript("OnUpdate", nil)
    handle.dragRule, handle.dragKey, handle.dragSpellID = nil, nil, nil
    handle.dragTrack, handle.dragDuration, handle.dragAt = nil, nil, nil
    handle.dragStartAt, handle.dragGrabOffset, handle.dragPreviewed = nil, nil, nil
end

function timeline.updateNodeDrag(handle)
    local rule, key, spellID = handle.dragRule, handle.dragKey, handle.dragSpellID
    if not timeline.nodeDragValid(handle, rule, key, spellID, true) then
        timeline.cancelNodeDrag(handle)
        return
    end
    local track = handle.dragTrack
    local cursor = track and timeline.cursorPercent(track)
    if not cursor then return end
    local at = math.max(ns.Markers.INNER_MIN, math.min(ns.Markers.INNER_MAX, cursor + handle.dragGrabOffset))
    if math.abs(at - handle.dragAt) <= 0.001 then return end
    handle.dragAt = at
    handle:ClearAllPoints()
    handle:SetPoint("CENTER", track, "LEFT", track:GetWidth() * at / 100, 0)
    if handle.label then handle.label:SetText(formatNumber(at) .. "%") end
    handle.dragPreviewed = true
    if timeline.previewPosition then timeline.previewPosition(at, handle.dragDuration) end
end

function timeline.beginNodeDrag(handle)
    local rule = ns.timelineRule()
    local key, spellID = handle.key, handle.spellID
    if not timeline.nodeDragValid(handle, rule, key, spellID)
        or handle.pressRule ~= rule or handle.pressKey ~= key or handle.pressSpellID ~= spellID then return end
    local track = handle:GetParent()
    local pressX, pressAt = handle.pressX or timeline.cursorPercent(track), handle.pressAt or timeline.handlePercent(handle, track)
    if not (pressX and pressAt) then return end
    local duration
    if spellID then duration = ns.spellDuration(rule, spellID) else duration = timelineDuration(rule) end
    ns.SelectMarker(key, spellID)
    if not timeline.nodeDragValid(handle, rule, key, spellID, true) then return end
    handle.dragRule, handle.dragKey, handle.dragSpellID = rule, key, spellID
    handle.dragTrack, handle.dragDuration = track, duration
    handle.dragAt, handle.dragStartAt, handle.dragGrabOffset = pressAt, pressAt, pressAt - pressX
    handle.dragPreviewed, handle.dragSuppressClick = false, true
    handle:SetScript("OnUpdate", function(self)
        if not IsMouseButtonDown("LeftButton") then timeline.stopNodeDrag(self); return end
        timeline.updateNodeDrag(self)
    end)
end

function timeline.stopNodeDrag(handle)
    if not handle.dragRule then return end
    local rule, key, spellID = handle.dragRule, handle.dragKey, handle.dragSpellID
    local valid = timeline.nodeDragValid(handle, rule, key, spellID, true)
    if valid then timeline.updateNodeDrag(handle) end
    if not handle.dragRule then return end
    local at, startAt, duration, previewed = handle.dragAt, handle.dragStartAt, handle.dragDuration, handle.dragPreviewed
    local moved = at and math.abs(at - startAt) > 0.001
    timeline.cancelNodeDrag(handle)
    if valid and moved and at then
        if spellID then
            ns.Markers.SetOverrideTiming(rule, spellID, key, "percent", at, duration)
        else
            ns.Markers.SetTiming(rule, key, "percent", at, duration)
        end
        updateDetails()
    else
        if previewed and handle:IsVisible() and timeline.previewPosition then
            timeline.inputStoredAnchor = nil
            timeline.previewPosition(nil, nil)
        end
    end
end

function timeline.makeDraggableNode(handle)
    handle:SetMovable(true)
    handle:RegisterForDrag("LeftButton")
    handle:SetScript("OnMouseDown", function(self, button) timeline.rememberNodePress(self, button) end)
    handle:SetScript("OnDragStart", function(self) timeline.beginNodeDrag(self) end)
    handle:SetScript("OnDragStop", function(self) timeline.stopNodeDrag(self) end)
    handle:SetScript("OnHide", function(self) timeline.cancelNodeDrag(self) end)
    addHelpTooltip(handle, "Timeline", "Drag to set a percentage. Enter seconds for a fixed time.")
end

local function handleFor(index)
    local handle = timeline.handles[index]
    if handle then return handle end
    handle = CreateFrame("Button", nil, timeline.track)
    handle:SetSize(28, 28)
    handle.border = handle:CreateTexture(nil, "ARTWORK", nil, 1)
    handle.border:SetTexture("Interface\\Buttons\\WHITE8X8")
    handle.border:SetSize(20, 20)
    handle.border:SetPoint("CENTER")
    handle.border:SetRotation(math.rad(45))
    handle.tex = handle:CreateTexture(nil, "ARTWORK", nil, 2)
    handle.tex:SetTexture("Interface\\Buttons\\WHITE8X8")
    handle.tex:SetSize(16, 16)
    handle.tex:SetPoint("CENTER")
    handle.tex:SetRotation(math.rad(45))
    handle.number = handle:CreateFontString(nil, "OVERLAY", "WoWraVoxFontNormal")
    handle.number:SetPoint("CENTER", 0, 0)
    handle.number:SetTextColor(0.05, 0.05, 0.05)
    handle.label = handle:CreateFontString(nil, "OVERLAY", "WoWraVoxFontHighlight")
    handle.label:SetPoint("TOP", handle, "BOTTOM", 0, -2)
    handle:RegisterForClicks("LeftButtonUp")
    timeline.makeDraggableNode(handle)
    -- Clicking the label selects; exact timing is edited in the row below.
    handle.labelHit = CreateFrame("Button", nil, handle)
    handle.labelHit:SetPoint("TOPLEFT", handle.label, "TOPLEFT", -4, 3)
    handle.labelHit:SetPoint("BOTTOMRIGHT", handle.label, "BOTTOMRIGHT", 4, -3)
    handle.labelHit:SetScript("OnMouseDown", function(_, button) timeline.rememberNodePress(handle, button) end)
    handle.labelHit:SetScript("OnClick", function()
        if handle.dragSuppressClick then handle.dragSuppressClick = false; return end
        if not handle.key or handle.pressRule ~= ns.timelineRule() or handle.pressKey ~= handle.key or handle.pressSpellID ~= handle.spellID then return end
        ns.SelectMarker(handle.key, handle.spellID)
    end)
    addHelpTooltip(handle.labelHit, "Node value", "Click to select this node. Drag its diamond to move it.")
    -- Click selects; drag the diamond to move it or use the fields below for an exact time.
    handle:SetScript("OnClick", function(self) ns.SelectMarker(timeline.nodeClickTarget(self)) end)
    timeline.handles[index] = handle
    return handle
end

-- One track per spell of a group rule: the group's nodes as this spell sees them (blue = own timing), seconds
-- from this spell's own duration. Dragging a node moves it for this spell only.
timeline.ROW_HEIGHT, timeline.ROW_TOP = 50, 104

function timeline.spellRowFor(index)
    local row = timeline.spellRows[index]
    if row then return row end
    row = CreateFrame("Frame", nil, timeline.frame)
    row:SetHeight(timeline.ROW_HEIGHT)
    row.name = row:CreateFontString(nil, "OVERLAY", "WoWraVoxFontHighlight")
    row.name:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
    row.track = CreateFrame("Frame", nil, row)
    row.track:SetHeight(14)
    row.track:SetPoint("TOPLEFT", row, "TOPLEFT", 0, -26)
    row.track:SetPoint("TOPRIGHT", row, "TOPRIGHT", 0, -26)
    local line = row.track:CreateTexture(nil, "BACKGROUND")
    line:SetColorTexture(0.3, 0.26, 0.2, 0.95)
    line:SetHeight(3)
    line:SetPoint("LEFT", row.track, "LEFT", 0, 0)
    line:SetPoint("RIGHT", row.track, "RIGHT", 0, 0)
    row.handles = {}
    -- The button adds a node for this spell only (the other spells get it switched off), at 90 %.
    row.addButton = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
    row.addButton:SetSize(190, 22)
    row.addButton:SetPoint("TOPRIGHT", row, "TOPRIGHT", 0, 2)
    row.addButton:SetText("+ " .. L("New node for this spell"))
    ns.Skin.Register(row.addButton, "button")
    row.addButton:SetScript("OnClick", function()
        local rule = ns.timelineRule()
        if not (rule and row.spellID) then return end
        saveDetails()
        local key = ns.Markers.AddOnlyFor(rule, row.spellID, 90)
        rule[key .. "Enabled"] = true
        rule[key .. "Message"] = ""
        ns.normalizeNotificationSettings(rule, selectedCategory)
        selectedMarkerKey = key
        timeline.spellID = row.spellID
        updateDetails()
    end)
    addHelpTooltip(row.addButton, "Spell track", "Adds a node for this spell only. Drag it to move it, or set seconds after the start / before the end below.")
    timeline.spellRows[index] = row
    return row
end

function timeline.spellHandleFor(row, index)
    local handle = row.handles[index]
    if handle then return handle end
    handle = CreateFrame("Button", nil, row.track)
    handle:SetSize(22, 22)
    handle.border = handle:CreateTexture(nil, "ARTWORK", nil, 1)
    handle.border:SetTexture("Interface\\Buttons\\WHITE8X8")
    handle.border:SetPoint("CENTER")
    handle.border:SetRotation(math.rad(45))
    handle.tex = handle:CreateTexture(nil, "ARTWORK", nil, 2)
    handle.tex:SetTexture("Interface\\Buttons\\WHITE8X8")
    handle.tex:SetPoint("CENTER")
    handle.tex:SetRotation(math.rad(45))
    handle.label = handle:CreateFontString(nil, "OVERLAY", "WoWraVoxFontHighlight")
    handle.label:SetPoint("TOP", handle, "BOTTOM", 0, 0)
    handle:RegisterForClicks("LeftButtonUp")
    timeline.makeDraggableNode(handle)
    -- Click selects; drag moves this spell's override and the timing row sets exact seconds.
    handle:SetScript("OnClick", function(self) ns.SelectMarker(timeline.nodeClickTarget(self)) end)
    handle.row = row
    row.handles[index] = handle
    return handle
end

-- Returns the height the spell tracks take (0 when hidden).
function timeline.refreshSpellRows(rule)
    local spells = rule and rule.spellIDs or {}
    local multi = #spells > 1
    timeline.toggle:SetShown(multi)
    timeline.heading:ClearAllPoints()
    if multi then
        local count = ns.Markers.OverrideCount(rule)
        local texture = timeline.showSpells and "Interface\\Buttons\\UI-MinusButton-Up" or "Interface\\Buttons\\UI-PlusButton-Up"
        timeline.toggle:SetNormalTexture(texture)
        timeline.toggle:SetHighlightTexture("Interface\\Buttons\\UI-PlusButton-Hilight", "ADD")
        timeline.heading:SetPoint("LEFT", timeline.toggle, "RIGHT", 6, 0)
        timeline.heading:SetText((rule.name and rule.name ~= "" and rule.name or L("Timeline"))
            .. (count > 0 and ("  ·  " .. count .. " " .. (count == 1 and L("override") or L("overrides"))) or ""))
    else
        timeline.heading:SetPoint("TOPLEFT", timeline.frame, "TOPLEFT", 12, -8)
        timeline.heading:SetText(L("Timeline"))
    end
    local open = multi and timeline.showSpells == true
    local inGroup = false
    for _, id in ipairs(spells) do if id == timeline.spellID then inGroup = true end end
    if not (open and inGroup) then timeline.spellID = nil end
    local inner = ns.Markers.Intermediate(rule or {})
    local width = math.max(1, timeline.track:GetWidth())
    local selectedKey = ns.SelectedMarkerKey(rule)
    for index, spellID in ipairs(open and spells or {}) do
        local row = timeline.spellRowFor(index)
        row.spellID = spellID
        local y = -(timeline.ROW_TOP + (index - 1) * timeline.ROW_HEIGHT)
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", timeline.frame, "TOPLEFT", ns.Layout.PAD + 28, y)
        row:SetPoint("TOPRIGHT", timeline.frame, "TOPRIGHT", ns.Layout.RIGHT - 28, y)
        local duration, estimated = ns.spellDuration(rule, spellID)
        row.name:SetText(ns.spellDisplayName(spellID) .. "  ·  " ..
            (duration and ((estimated and "~" or "") .. formatNumber(duration) .. " s") or L("duration unknown")))
        local shownCount = 0
        for _, marker in ipairs(inner) do
            local effective, overridden, off = ns.Markers.Effective(rule, spellID, marker.key)
            -- A node removed for this spell stays visible as a faint copy of the group node (to link it back).
            if off then effective = marker end
            -- Without a duration, keep the node selectable at its stored position.
            if effective then
                shownCount = shownCount + 1
                local handle = timeline.spellHandleFor(row, shownCount)
                local at = ns.Markers.Percent(effective, duration)
                local selected = timeline.spellID == spellID and marker.key == selectedKey
                handle.key, handle.spellID = marker.key, spellID
                handle:ClearAllPoints()
                handle:SetPoint("CENTER", row.track, "LEFT", width * at / 100, 0)
                handle.tex:SetVertexColor(selected and 1 or (overridden and 0.35 or 0.85),
                    selected and 0.82 or (overridden and 0.75 or 0.7), selected and 0.2 or (overridden and 0.95 or 0.35))
                handle.border:SetVertexColor(0.05, 0.04, 0.02, 1)
                local size = selected and 14 or 12
                handle.tex:SetSize(size, size)
                handle.border:SetSize(size + 4, size + 4)
                handle.label:SetText("")
                handle:SetAlpha(off and 0.4 or 1)
                handle:SetFrameLevel(row.track:GetFrameLevel() + (selected and 4 or 2))
                handle:Show()
            end
        end
        for h = shownCount + 1, #row.handles do row.handles[h]:Hide() end
        row:Show()
    end
    for index = (open and #spells or 0) + 1, #timeline.spellRows do timeline.spellRows[index]:Hide() end
    return open and (#spells * timeline.ROW_HEIGHT + 6) or 0
end

function ns.refreshTimeline(rule)
    if not timeline.frame then return end
    local duration, estimated = timelineDuration(rule)
    if rule and rule.markers then ns.Markers.Resolve(rule, duration) end
    local markers = rule and rule.markers or {}
    local selected = ns.SelectedMarkerKey(rule)
    local width = math.max(1, timeline.track:GetWidth())
    local spellsExtra = timeline.refreshSpellRows(rule)
    for index, marker in ipairs(markers) do
        local endpoint = ns.Markers.IsEndpoint(marker.key)
        local number = not endpoint and markerNumber(rule, marker.key) or nil
        local isSelected = marker.key == selected and timeline.spellID == nil

        local handle = handleFor(index)
        handle.key, handle.spellID = marker.key, nil
        handle:ClearAllPoints()
        handle:SetPoint("CENTER", timeline.track, "LEFT", width * marker.at / 100, 0)
        handle.number:SetText(number and tostring(number) or "")
        handle.label:SetText(endpoint and markerTitle(marker, rule) or "")
        handle.tex:SetVertexColor(ns.markerContentColor(rule, marker.key))
        -- The selected node gets a white rim (its fill shows what it says, so the fill cannot mark the selection).
        if isSelected then handle.border:SetVertexColor(1, 1, 1, 1) else handle.border:SetVertexColor(0.05, 0.04, 0.02, 1) end
        -- Start/End labels sit under the line, node labels above it: a node next to an end never covers its label.
        handle.label:ClearAllPoints()
        if endpoint then
            handle.label:SetPoint("TOP", handle, "BOTTOM", 0, -2)
        else
            handle.label:SetPoint("BOTTOM", handle, "TOP", 0, 2)
        end
        local size = endpoint and 12 or 16
        handle.tex:SetSize(size, size)
        handle.border:SetSize(size + 4, size + 4)
        -- Inner nodes always lie above Start/End, so a node next to an end stays clickable.
        handle:SetFrameLevel(timeline.track:GetFrameLevel() + (isSelected and 4 or endpoint and 1 or 2))
        -- Start/End can also be picked by their label under the line (a node may sit on top of their diamond).
        handle:SetHitRectInsets(0, 0, 0, endpoint and -18 or 0)
        handle:Show()

    end
    for index = #markers + 1, #timeline.handles do timeline.handles[index]:Hide() end

    local spellID = timeline.spellID
    local marker = spellID and ns.Markers.Effective(rule, spellID, selected) or findMarker(rule, selected)
    local nodeSelected = marker ~= nil and not ns.Markers.IsEndpoint(selected)
    local off = spellID ~= nil and ns.Markers.IsOff(rule, spellID, selected)
    local nodePanel = ns.notificationPanels and ns.notificationPanels.beforeExpire
    if nodeSelected and nodePanel and nodePanel.loadedKey == selected then
        nodePanel.heading:SetText(markerTitle(marker, rule))
    end
    local storedAnchor = marker and marker.anchor or "percent"
    if timeline.inputRule ~= rule or timeline.inputKey ~= selected or timeline.inputSpellID ~= spellID
        or timeline.inputStoredAnchor ~= storedAnchor then
        timeline.inputRule, timeline.inputKey, timeline.inputSpellID, timeline.inputAnchor = rule, selected, spellID, nil
        timeline.inputStoredAnchor = storedAnchor
        timeline.modeChosen = storedAnchor == "start" or storedAnchor == "end"
        timeline.validationText, timeline.valueEdited = nil, false
    end
    timeline.timingLabel:SetText(spellID and (ns.spellDisplayName(spellID) .. (off and ("  ·  " .. L("removed for this spell")) or "")) or L("Timing"))
    timeline.timingLabel:ClearAllPoints()
    timeline.timingLabel:SetPoint("TOPLEFT", timeline.frame, "TOPLEFT", ns.Layout.PAD, -(114 + spellsExtra))
    timeline.positionLabel:ClearAllPoints()
    timeline.positionLabel:SetPoint("TOPLEFT", timeline.frame, "TOPLEFT", ns.Layout.PAD, -(110 + spellsExtra))
    timeline.positionLabel:SetPoint("TOPRIGHT", timeline.frame, "TOPRIGHT", ns.Layout.RIGHT, -(110 + spellsExtra))
    timeline.durationToggle:ClearAllPoints()
    timeline.durationToggle:SetPoint("TOPRIGHT", timeline.frame, "TOPRIGHT", ns.Layout.RIGHT, -(133 + spellsExtra))
    local hintDuration, hintEstimated = duration, estimated
    if spellID then hintDuration, hintEstimated = ns.spellDuration(rule, spellID) end
    local warning
    if nodeSelected then
        local anchor = timeline.inputAnchor or (marker.anchor == "end" and "end" or "start")
        timeline.inputAnchor = anchor
        timeline.showMode(anchor, timeline.modeChosen)
        local value
        if marker.anchor == anchor then
            value = marker.offset
        elseif hintDuration and hintDuration > 0 then
            local seconds = ns.Markers.Seconds(marker, hintDuration)
            if seconds then value = anchor == "start" and seconds or hintDuration - seconds end
        end
        timeline.valueBox:SetText(value and formatNumber(value) or "")
        local position = positionText(marker, hintDuration, true)
        if marker.anchor == "percent" or not marker.anchor then position = position .. "  ·  " .. L("relative") end
        if not hintDuration and timeline.modeChosen and marker.anchor ~= anchor then
            position = L("Duration unknown; enter seconds to set timing.") .. "  ·  " .. position
        elseif not hintDuration and marker.anchor and marker.anchor ~= "percent" then
            position = position .. "  ·  " .. L("duration unknown")
        end
        if marker.anchor ~= "percent" and marker.offset then
            if marker.offset <= 0 or (hintDuration and marker.offset == hintDuration) then
                warning = L("At the timeline boundary; may not fire.")
            elseif hintDuration and marker.offset > hintDuration then
                warning = L("Unreachable at this duration.")
            end
            if hintDuration and marker.anchor == "start" and marker.offset == hintDuration then
                warning = L("Unreachable at this duration.")
            end
        end
        if not spellID and rule and rule.spellIDs and #rule.spellIDs > 1 then
            position = position .. "  ·  " .. L("group reference")
            local someUnknown = false
            for _, id in ipairs(rule.spellIDs) do
                local effective = ns.Markers.Effective(rule, id, selected)
                local spellDuration = ns.spellDuration(rule, id)
                if effective and not spellDuration then someUnknown = true end
                if effective and effective.anchor ~= "percent" and effective.offset and spellDuration
                    and effective.offset >= spellDuration then
                    warning = L("Some spells cannot reach this timing.")
                end
            end
            if someUnknown then position = position .. "  ·  " .. L("some durations unknown") end
        end
        timeline.positionLabel:SetText(timeline.validationText or (warning and (warning .. "  ·  " .. position) or position))
        if timeline.validationText or warning then timeline.positionLabel:SetTextColor(1, 0.4, 0.3)
        else timeline.positionLabel:SetTextColor(1, 1, 1) end
    else
        timeline.positionLabel:SetText("")
    end
    timeline.durationBox:SetText(rule and rule.durationOverride and formatNumber(rule.durationOverride) or "")
    local learnedText
    if rule and rule.durationOverride then
        learnedText = L("set by you")
    elseif hintDuration then
        learnedText = string.format(L("learned: %s s"), formatNumber(hintDuration))
    else
        learnedText = L("unknown until the effect was seen once")
    end
    if hintDuration and hintEstimated then learnedText = learnedText .. " · " .. L("estimated in combat") end
    if not spellID and rule and rule.spellIDs and #rule.spellIDs > 1 then
        learnedText = L("Group reference: longest known duration; each spell uses its own.")
    elseif nodeSelected and timeline.modeChosen and not hintDuration and marker.anchor ~= timeline.inputAnchor then
        learnedText = L("Duration unknown; enter seconds to set timing.")
    end
    timeline.durationToggle:SetText((timeline.showDuration and "− " or "+ ") .. L(rule and rule.durationOverride and "Duration: manual" or "Duration: auto"))
    timeline.durationHint:SetText(learnedText)
    timeline.durationHint:SetTextColor(0.72, 0.72, 0.72)
    -- The property row belongs to the selected node: shown only for an inner node, never as empty fields.
    timeline.timingLabel:SetShown(nodeSelected and off)
    for _, region in ipairs({ timeline.modeStart, timeline.modeEnd, timeline.valueBox, timeline.valueUnit,
        timeline.positionLabel, timeline.durationToggle }) do
        region:SetShown(nodeSelected and not off)
    end
    timeline.durationLabel:SetShown(nodeSelected and not off and timeline.showDuration == true)
    timeline.durationBox:SetShown(nodeSelected and not off and timeline.showDuration == true)
    timeline.durationHint:SetShown(nodeSelected and not off and timeline.showDuration == true)
    -- A group node can be removed on the group line; on a spell's track it is removed for that spell only.
    timeline.removeButton:SetShown(nodeSelected and not spellID)
    timeline.offButton:SetShown(nodeSelected and spellID ~= nil and not off)
    timeline.relinkButton:SetShown(nodeSelected and spellID ~= nil and ns.Markers.GetOverride(rule, spellID, selected) ~= nil)
    timeline.frame:SetHeight((nodeSelected and (off and 145 or (timeline.showDuration and 210 or 178)) or 108) + spellsExtra)
end

function ns.layoutTimeline(y)
    local frame = timeline.frame
    if not frame then return 0 end
    frame:ClearAllPoints()
    frame:SetPoint("TOPLEFT", auraEditor, "TOPLEFT", 8, y)
    frame:SetPoint("TOPRIGHT", auraEditor, "TOPRIGHT", -8, y)
    timeline.addButton:ClearAllPoints()
    timeline.addButton:SetPoint("TOPRIGHT", frame, "TOPRIGHT", ns.Layout.RIGHT, -6)
    timeline.removeButton:ClearAllPoints()
    timeline.removeButton:SetPoint("RIGHT", timeline.addButton, "LEFT", -8, 0)
    timeline.relinkButton:ClearAllPoints()
    timeline.relinkButton:SetPoint("RIGHT", timeline.addButton, "LEFT", -8, 0)
    timeline.offButton:ClearAllPoints()
    timeline.offButton:SetPoint("RIGHT", timeline.relinkButton, "LEFT", -8, 0)
    timeline.track:ClearAllPoints()
    timeline.track:SetPoint("TOPLEFT", frame, "TOPLEFT", ns.Layout.PAD + 28, -48)
    timeline.track:SetPoint("TOPRIGHT", frame, "TOPRIGHT", ns.Layout.RIGHT - 28, -48)
    timeline.timingLabel:ClearAllPoints()
    timeline.timingLabel:SetPoint("TOPLEFT", frame, "TOPLEFT", ns.Layout.PAD, -114)
    timeline.modeStart:ClearAllPoints()
    timeline.modeStart:SetPoint("TOPLEFT", timeline.positionLabel, "BOTTOMLEFT", 0, -7)
    timeline.modeEnd:ClearAllPoints()
    timeline.modeEnd:SetPoint("LEFT", timeline.modeStart, "RIGHT", 4, 0)
    timeline.valueBox:ClearAllPoints()
    timeline.valueBox:SetPoint("LEFT", timeline.modeEnd, "RIGHT", 12, 0)
    timeline.valueUnit:ClearAllPoints()
    timeline.valueUnit:SetPoint("LEFT", timeline.valueBox, "RIGHT", 6, 0)
    timeline.positionLabel:ClearAllPoints()
    timeline.positionLabel:SetPoint("TOPLEFT", frame, "TOPLEFT", ns.Layout.PAD, -110)
    timeline.positionLabel:SetPoint("TOPRIGHT", frame, "TOPRIGHT", ns.Layout.RIGHT, -110)
    timeline.positionLabel:SetHeight(16)
    timeline.positionLabel:SetJustifyH("LEFT")
    timeline.positionLabel:SetWordWrap(false)
    timeline.durationToggle:ClearAllPoints()
    timeline.durationToggle:SetPoint("TOPRIGHT", frame, "TOPRIGHT", ns.Layout.RIGHT, -133)
    timeline.durationLabel:ClearAllPoints()
    timeline.durationLabel:SetPoint("TOPLEFT", timeline.modeStart, "BOTTOMLEFT", 0, -9)
    timeline.durationBox:ClearAllPoints()
    timeline.durationBox:SetPoint("LEFT", timeline.durationLabel, "RIGHT", 10, -2)
    timeline.durationHint:ClearAllPoints()
    timeline.durationHint:SetPoint("LEFT", timeline.durationBox, "RIGHT", 8, 0)
    timeline.durationHint:SetWidth(300)
    timeline.durationHint:SetJustifyH("LEFT")
    frame:Show()
    ns.refreshTimeline(ns.timelineRule())
    return frame:GetHeight()
end
ns.buildTimelinePanel = buildTimelinePanel
end

local function buildMessageControls()
    ns.buildTimelinePanel()
    local applyPanel = buildAuraNotificationPanel("apply", L("Start"))
    local expirePanel = buildAuraNotificationPanel("expire", L("End"))
    buildAuraNotificationPanel("beforeExpire", L("Node"))
    local stacksReachedPanel = buildAuraNotificationPanel("stacksReached", L("At stacks"))
    local echoStartPosition = CreateFrame("Button", nil, auraEditor, "UIPanelButtonTemplate")
    echoStartPosition:SetSize(170, 24)
    echoStartPosition:SetPoint("TOPRIGHT", auraEditor, "TOPRIGHT", ns.Layout.RIGHT, -43)
    echoStartPosition:SetText(L("Use Start position"))
    echoStartPosition:Hide()
    echoStartPosition:SetScript("OnClick", function(self)
        local rule = selectedAura()
        if ns.SealEcho and ns.SealEcho.UseStartPosition(rule) then
            ns.positionScreenFrame(ns.getScreenFrame(rule, "stacksReached"), rule.screenProfiles.stacksReached)
            self:Hide()
        end
    end)
    ns.Skin.Register(echoStartPosition, "button")
    auraEditor.echoStartPosition = echoStartPosition
    local echoBubbleLockButton = CreateFrame("Button", nil, auraEditor, "UIPanelButtonTemplate")
    echoBubbleLockButton:SetSize(190, 24)
    echoBubbleLockButton:SetPoint("TOPLEFT", auraEditor, "TOPLEFT", ns.Layout.PAD, -76)
    echoBubbleLockButton:SetScript("OnClick", function()
        local echo = ns.SealEcho
        if not (echo and echo.IsBubbleLocked and echo.SetBubbleLocked) then return end
        echo.SetBubbleLocked(not echo.IsBubbleLocked())
        ns.Layout.layoutEditorFocus(true)
    end)
    addHelpTooltip(echoBubbleLockButton, "Bubble position and click-through",
        "Unlocked: drag the bubble to move it. Drag the lower-right corner to resize it. Locked: clicks pass through the bubble.")
    ns.Skin.Register(echoBubbleLockButton, "button")
    auraEditor.echoBubbleLockButton = echoBubbleLockButton
    local echoBubbleResetButton = CreateFrame("Button", nil, auraEditor, "UIPanelButtonTemplate")
    echoBubbleResetButton:SetSize(128, 24)
    echoBubbleResetButton:SetPoint("TOPRIGHT", auraEditor, "TOPRIGHT", ns.Layout.RIGHT, -76)
    echoBubbleResetButton:SetText(L("Reset position"))
    echoBubbleResetButton:SetScript("OnClick", function()
        local echo = ns.SealEcho
        if echo and echo.ResetBubblePosition then echo.ResetBubblePosition() end
    end)
    addHelpTooltip(echoBubbleResetButton, "Reset position", "Reset bubble position to its default.")
    ns.Skin.Register(echoBubbleResetButton, "button")
    auraEditor.echoBubbleResetButton = echoBubbleResetButton
    local echoBubbleSizeLabel = createLabel(auraEditor, "Bubble size", "WoWraVoxFontNormalSmall")
    echoBubbleSizeLabel:SetPoint("TOPLEFT", auraEditor, "TOPLEFT", ns.Layout.PAD, -111)
    auraEditor.echoBubbleSizeLabel = echoBubbleSizeLabel
    local echoBubbleSizeValue = createLabel(auraEditor, "24 px", "WoWraVoxFontNormalSmall")
    auraEditor.echoBubbleSizeValue = echoBubbleSizeValue
    local echoBubbleSizeSlider = makeVolumeSlider(auraEditor, "TOPLEFT", auraEditor, ns.Layout.PAD + 78, -108,
        function(size)
            if auraEditor.echoBubbleSizeSlider and auraEditor.echoBubbleSizeSlider.suppressValueChange then return end
            local echo = ns.SealEcho
            if echo and echo.SetBubbleSize then echo.SetBubbleSize(size) end
            local actualSize = echo and echo.GetBubbleSize and echo.GetBubbleSize() or size
            echoBubbleSizeValue:SetText(tostring(actualSize) .. " px")
        end, 12, 48, 1, 200, "12 px", "48 px")
    echoBubbleSizeSlider:SetPoint("TOPLEFT", auraEditor, "TOPLEFT", ns.Layout.PAD + 78, -108)
    addHelpTooltip(echoBubbleSizeSlider, "Bubble size",
        "Unlocked: drag the bubble to move it. Drag the lower-right corner to resize it. Locked: clicks pass through the bubble.")
    auraEditor.echoBubbleSizeSlider = echoBubbleSizeSlider
    local readyPanel = buildAuraNotificationPanel("ready", "Ready")
    local usedPanel = buildAuraNotificationPanel("used", L("Start"))
    -- TTS test buttons: speak the rule's message field with its own voice, volume and speed. No rule = failure.
    function ns.testSpeak(rule, messageField)
        local message = rule and ns.formatRuleNotificationMessage(rule, rule[messageField], ns.previewContext(rule)) or ""
        if rule and playTTS(rule.voiceID, message, rule.volume, rule.speechSpeed) then
            setStatus("TTS test sent to WoW. Check audio in game.")
        else
            setStatus("TTS test could not be sent to WoW.", true)
        end
    end
    stacksReachedPanel.ttsTest:SetScript("OnClick", function()
        saveDetails()
        ns.testSpeak(selectedAura(), "stacksReachedMessage")
    end)
    applyEnabledCheck, applyMessageBox, testApplyButton = applyPanel.ttsEnabled, applyPanel.ttsMessage, applyPanel.ttsTest
    expireEnabledCheck, expireMessageBox, testExpireButton = expirePanel.ttsEnabled, expirePanel.ttsMessage, expirePanel.ttsTest
    readyLabel, readyMessageBox, testItemButton = readyPanel.ttsLabel, readyPanel.ttsMessage, readyPanel.ttsTest
    -- Round "?" next to a panel heading: explains the wildcards. The Ready panel (item rules only) keeps its own.
    -- The default tooltip font draws { } almost like [ ]: lines with braces use Arial Narrow. WoW's standard fonts
    -- have no italics, so the example is set apart by its light-blue colour instead.
    local function wildcardHelp(panel, lines, hidden)
        local help = CreateFrame("Button", nil, panel.frame)
        help:SetSize(18, 18)
        help:SetPoint("LEFT", panel.heading, "RIGHT", 8, 0)
        help:SetFrameLevel(panel.headerButton:GetFrameLevel() + 2)
        help.bg = help:CreateTexture(nil, "BACKGROUND")
        help.bg:SetAllPoints(help)
        help.bg:SetColorTexture(0.2, 0.21, 0.25, 1)
        help.mask = help:CreateMaskTexture()
        help.mask:SetTexture("Interface\\CHARACTERFRAME\\TempPortraitAlphaMask","CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
        help.mask:SetAllPoints(help)
        help.bg:AddMaskTexture(help.mask)
        help.mark = help:CreateFontString(nil, "OVERLAY", "WoWraVoxFontNormalSmall")
        help.mark:SetPoint("CENTER", help, "CENTER", 0, 0)
        help.mark:SetText("?")
        if hidden then help:Hide() end
        addHelpTooltip(help, "Wildcards", nil, lines)
        ns.Skin.Register(help, "helpButton", { hide = { help.bg, help.mark } })
        return help
    end
    local braceFont = { "Fonts\\ARIALN.TTF", 13, "" }
    local exampleColor = { r = 0.624, g = 0.878, b = 1 }
    ns.itemHelpButton = wildcardHelp(readyPanel, {
        { text = "Type them with curly braces: {item} and {slot}.", font = braceFont },
        { text = "{item} - name of the item that became ready", font = braceFont },
        { text = "{slot} - its slot, for example Trinket 1", font = braceFont },
        { text = "Example:", r = 1, g = 0.82, b = 0.2 },
        { text = "{item} ready  =>  Blazebinder's Hoof ready", r = 0.624, g = 0.878, b = 1, font = braceFont },
        { text = "Trinket ready  =>  stays the same", r = 0.624, g = 0.878, b = 1 },
        { text = "Works in the spoken text and the on-screen text." },
    }, true)
    -- Aura nodes: {spell} is the name of the spell that fired (in a group, the spell of that track).
    local auraWildcardLines = {
        { text = "Type it with curly braces: {spell}.", font = braceFont },
        { text = "{spell} - name of the spell that triggered the node", font = braceFont },
        { text = "Example:", r = 1, g = 0.82, b = 0.2 },
        { text = "{spell} ended  =>  Seal of Wisdom ended", r = exampleColor.r, g = exampleColor.g, b = exampleColor.b, font = braceFont },
        { text = "Without {spell} the text stays as you typed it. In a group, {spell} makes one text fit every spell." },
        { text = "Works in the spoken text and the on-screen text." },
    }
    for _, key in ipairs({ "apply", "expire", "beforeExpire" }) do
        wildcardHelp(ns.notificationPanels[key], auraWildcardLines, false)
    end
    ns.addPlaceholder(applyPanel.ttsMessage, "e.g. {spell} gained")
    ns.addPlaceholder(expirePanel.ttsMessage, "e.g. {spell} ended")
    ns.addPlaceholder(ns.notificationPanels.beforeExpire.ttsMessage, "e.g. {spell} ending soon")
    ns.addPlaceholder(readyPanel.ttsMessage, "e.g. {item} ready")
    ns.addPlaceholder(usedPanel.ttsMessage, "e.g. {item} used")
    for _, key in ipairs({ "apply", "expire", "beforeExpire", "ready", "used" }) do
        local screenBox = ns.notificationPanels[key].screen and ns.notificationPanels[key].screen.text
        local hints = { apply = "e.g. {spell} gained", expire = "e.g. {spell} ended", ready = "e.g. {item} ready", used = "e.g. {item} used" }
        if screenBox then ns.addPlaceholder(screenBox, hints[key] or "e.g. {spell} ending soon") end
    end
    -- Source hint ("Choose an equipped item" / "Spellbook · ID n") sits in the Ready heading row, right-aligned.
    itemSourceText:SetParent(readyPanel.frame)
    itemSourceText:SetJustifyH("RIGHT")
    itemSourceText:SetPoint("TOPRIGHT", readyPanel.frame, "TOPRIGHT", ns.Layout.RIGHT, -12)
    itemSourceText:SetWidth(300)
    auraEditor.skillSpellLabel = createLabel(triggerPanel, "Spell", "WoWraVoxFontNormalSmall")
    auraEditor.skillSpellText = createLabel(triggerPanel, "", "WoWraVoxFontHighlightSmall")
    auraEditor.skillSpellText:SetJustifyH("LEFT")
    auraEditor.skillSpellText:SetWordWrap(false)
    auraEditor.skillChangeSpell = CreateFrame("Button", nil, triggerPanel, "UIPanelButtonTemplate")
    auraEditor.skillChangeSpell:SetSize(136, 30)
    auraEditor.skillChangeSpell:SetText(L("Change spell"))
    auraEditor.skillChangeSpell:SetScript("OnClick", function()
        local rule = selectedSkill()
        if not rule then return end
        saveDetails()
        addRuleMode = true
        updateDetails()
        ns.BeginSkillSelection(rule)
    end)
    ns.Skin.Register(auraEditor.skillChangeSpell, "button")
    local skillTriggerPanel = CreateFrame("Frame", nil, auraEditor, "BackdropTemplate")
    auraEditor.skillTriggerPanel = skillTriggerPanel
    stylePanel(skillTriggerPanel, 0.07, 0.075, 0.085)
    skillTriggerPanel:SetPoint("TOPLEFT", auraEditor, "TOPLEFT", 8, 0)
    skillTriggerPanel:SetPoint("TOPRIGHT", auraEditor, "TOPRIGHT", -8, 0)
    skillTriggerPanel:Hide()
    local skillTriggerLabel = createLabel(skillTriggerPanel, "Trigger", "WoWraVoxFontNormalSmall")
    skillTriggerLabel:SetPoint("TOPLEFT", skillTriggerPanel, "TOPLEFT", ns.Layout.PAD, -22)
    auraEditor.skillTriggerDropdown = CreateFrame("Frame", nil, skillTriggerPanel, "UIDropDownMenuTemplate")
    ns.Layout.placeDropdown(auraEditor.skillTriggerDropdown, skillTriggerPanel, ns.Layout.FIELD_X, -13, 220)
    skillTriggerPanel.hint = createLabel(skillTriggerPanel, "", "WoWraVoxFontHighlightSmall")
    skillTriggerPanel.hint:SetPoint("TOPLEFT", skillTriggerPanel, "TOPLEFT", ns.Layout.PAD, -48)
    skillTriggerPanel.hint:SetJustifyH("LEFT")
    skillTriggerPanel.hint:SetWordWrap(true)
    UIDropDownMenu_Initialize(auraEditor.skillTriggerDropdown, function(menu, level)
        local hasCharges = selectedSkillRule and ns.SkillTracking.HasCharges(selectedSkillRule.spellID)
        for _, choice in ipairs(ns.SkillTracking.triggerTypes) do
            local selectedChoice = choice
            local info = UIDropDownMenu_CreateInfo()
            info.text = L(selectedChoice.label)
            info.value = selectedChoice.value
            info.checked = selectedSkillRule and selectedSkillRule.triggerType == selectedChoice.value
            info.disabled = selectedChoice.kind == "charge" and not hasCharges
            if info.disabled then
                info.tooltipTitle = L("Charge trigger unavailable")
                info.tooltipText = L("This spell has no charge data.")
                info.tooltipOnButton = true
            end
            info.func = function()
                if not selectedSkill() then CloseDropDownMenus(); return end
                saveDetails()
                selectedSkillRule.triggerType = selectedChoice.value
                ns.SkillTracking.ResetRule(selectedSkillRule)
                UIDropDownMenu_SetSelectedValue(auraEditor.skillTriggerDropdown, selectedChoice.value)
                UIDropDownMenu_SetText(auraEditor.skillTriggerDropdown, L(selectedChoice.label))
                scanSkillRules()
                CloseDropDownMenus()
                layoutSharedEditor(false)
            end
            UIDropDownMenu_AddButton(info, level)
        end
    end)
    ns.Skin.Register(auraEditor.skillTriggerDropdown, "dropdown")
    auraEditor.skillLearnButton = CreateFrame("Button", nil, triggerPanel, "UIPanelButtonTemplate")
    auraEditor.skillLearnButton:SetSize(ns.Layout.BUTTON_W, 30)
    auraEditor.skillLearnButton:SetText(L("Learn"))
    auraEditor.skillLearnButton:SetScript("OnClick", function()
        local rule = selectedAura()
        if not rule then return end
        if ns.SkillTracking.learning then
            ns.SkillTracking.StopLearning()
        elseif not ns.SkillTracking.StartAuraLearning(rule) then
            setStatus(L("Select an aura rule with at least one spell ID before learning."), true)
        end
    end)
    ns.Skin.Register(auraEditor.skillLearnButton, "button")
    auraEditor.skillLearningStatus = createLabel(triggerPanel, "", "WoWraVoxFontHighlightSmall")
    auraEditor.skillLearningStatus:SetTextColor(0.75, 0.82, 0.92)
    ns.SkillTracking.onLearningChanged = function(session, status, remaining)
        if not auraEditor.skillLearnButton then return end
        local active = session and (session.phase == "waiting" or session.phase == "observing")
        auraEditor.skillLearnButton:SetText(L(active and "Stop" or "Learn"))
        if selectedAura() and not addRuleMode and auraEditor.activeSection == "sources" then
            local showProgress = active and session.rule == selectedAura()
            auraEditor.skillLearningStatus:SetShown(showProgress == true)
            triggerStatus:SetShown(not showProgress)
        end
        if session and session.phase == "waiting" then
            auraEditor.skillLearningStatus:SetText(string.format(L("Cast %s within %d seconds."), session.spellName, remaining or math.max(1, math.ceil(session.deadline - GetTime()))))
        elseif session and session.phase == "observing" then
            auraEditor.skillLearningStatus:SetText(string.format(L("Observing auras and cooldowns: %d seconds."), remaining or math.max(1, math.ceil(session.deadline - GetTime()))))
        else
            auraEditor.skillLearningStatus:SetText(status or (session and session.status) or "")
        end
        if status or (session and session.phase == "complete") then
            setStatus(status or session.status or L("Learning complete."))
        end
    end
    ns.SkillTracking.CreateDebugWindow()
    ns.SkillTracking.CreateLearningWindow()
    ns.screenControls.ready = readyPanel.screen

    auraEditor.voicePanel = CreateFrame("Frame", nil, auraEditor, "BackdropTemplate")
    stylePanel(auraEditor.voicePanel, 0.09, 0.095, 0.105)
    auraEditor.voiceHeading = makeSectionLabel(auraEditor.voicePanel, "TTS", ns.Layout.PAD, -8)
    auraEditor.voice = { key = "voice", collapsible = true, expanded = true, frame = auraEditor.voicePanel, heading = auraEditor.voiceHeading }
    ns.Layout.buildPanelHeader(auraEditor.voice, "TTS")
    auraEditor.voiceLabel = createLabel(auraEditor.voicePanel, "Voice", "WoWraVoxFontNormalSmall")
    voiceDropdown = createVoiceDropdown(auraEditor.voicePanel, "TOPLEFT", auraEditor.voicePanel, 12, -43, function(voiceID, name)
    local rule = selectedRule()
    if rule then rule.voiceID, rule.voiceName = voiceID, name end
    end)
    auraEditor.volumeLabel = createLabel(auraEditor.voicePanel, "Volume", "WoWraVoxFontNormalSmall")
    volumeSlider = makeVolumeSlider(auraEditor.voicePanel, "TOPLEFT", auraEditor.voicePanel, 0, -43, function(value)
    local rule = selectedRule()
    if rule then rule.volume = value; volumeValue:SetText(tostring(value)) end
end)
volumeValue = createLabel(auraEditor.voicePanel, "80", "WoWraVoxFontHighlight")
volumeValue:SetPoint("LEFT", volumeSlider, "RIGHT", 8, 0)
auraEditor.speedLabel = createLabel(auraEditor.voicePanel, "Speech speed", "WoWraVoxFontNormalSmall")
auraEditor.speedSlider = makeVolumeSlider(auraEditor.voicePanel, "TOPLEFT", auraEditor.voicePanel, 0, -43, function(value)
    local rule = selectedRule()
    if rule then rule.speechSpeed = value; auraEditor.speedValue:SetText(tostring(value) .. "%") end
end, 100, 200, 10, 90, "100%", "200%")
auraEditor.speedValue = createLabel(auraEditor.voicePanel, "100%", "WoWraVoxFontHighlight")
auraEditor.speedValue:SetPoint("LEFT", auraEditor.speedSlider, "RIGHT", 8, 0)
    auraEditor.voiceTest = CreateFrame("Button", nil, auraEditor.voicePanel, "UIPanelButtonTemplate")
    auraEditor.voiceTest:SetSize(92, 24)
    auraEditor.voiceTest:SetText(L("Test TTS"))
    auraEditor.voiceTest:SetScript("OnClick", function()
        saveDetails()
        local rule = ns.Layout.currentRule()
        if rule and playTTS(rule.voiceID, L("WoWraVox combat voice test."), rule.volume, rule.speechSpeed) then
            setStatus("TTS test sent to WoW. Check audio in game.")
        else
            setStatus("TTS test could not be sent to WoW.", true)
        end
    end)
    ns.Skin.Register(auraEditor.voiceTest, "button")
auraEditor.voice.controls = { auraEditor.voiceLabel, voiceDropdown, auraEditor.volumeLabel, volumeSlider, volumeValue,
        auraEditor.speedLabel, auraEditor.speedSlider, auraEditor.speedValue, auraEditor.voiceTest }

end

local function buildCreationView()
creationView = CreateFrame("Frame", nil, detailPanel, "BackdropTemplate")
creationView:SetPoint("TOPLEFT", detailPanel, "TOPLEFT", ns.Layout.MARGIN, -ns.Layout.MARGIN)
creationView:SetPoint("BOTTOMRIGHT", detailPanel, "BOTTOMRIGHT", -ns.Layout.MARGIN, ns.Layout.MARGIN)
    stylePanel(creationView, 0.105, 0.115, 0.13)
    creationView.heading = makeSectionLabel(creationView, "ADD RULE", ns.Layout.PAD, -15)
    creationView.manualPanel = CreateFrame("Frame", nil, creationView, "BackdropTemplate")
    stylePanel(creationView.manualPanel, 0.07, 0.075, 0.085)
    creationView.presetPanel = CreateFrame("Frame", nil, creationView, "BackdropTemplate")
    stylePanel(creationView.presetPanel, 0.07, 0.075, 0.085)
    ns.AuraPresetUI.build(creationView.presetPanel)
    creationView.overviewPanel = CreateFrame("Frame", nil, creationView, "BackdropTemplate")
    stylePanel(creationView.overviewPanel, 0.07, 0.075, 0.085)
    ns.AuraPresetUI.buildOverview(creationView.overviewPanel)
    creationView.manualPanel:Hide()
    creationView.presetPanel:Hide()
    creationView.overviewPanel:Hide()
    creationView.auraButton = CreateFrame("Button", nil, creationView, "BackdropTemplate")
    creationView.itemButton = CreateFrame("Button", nil, creationView, "BackdropTemplate")
    creationView.skillButton = CreateFrame("Button", nil, creationView, "BackdropTemplate")
local function styleCreationOption(button, iconPath, title, description, y, parent)
    parent = parent or creationView
    button:SetSize(360, 76)
    button:SetPoint("TOP", parent, "TOP", 0, y)
    button:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
    button:SetBackdropColor(0.14, 0.155, 0.18, 1)
    button:SetBackdropBorderColor(0.42, 0.37, 0.25, 1)
    button.icon = button:CreateTexture(nil, "ARTWORK")
    button.icon:SetTexture(iconPath)
    button.icon:SetSize(36, 36)
    button.icon:SetPoint("LEFT", button, "LEFT", 12, 0)
    button.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    button.title = createLabel(button, title, "WoWraVoxFontNormal")
    -- Text block anchored to the card top (not to the vertically centred icon): a two-line description must end
    -- with air above the bottom edge (title 14 + gap 4 + two small lines 24 + top inset 14 = 56 of 76 px).
    button.title:SetPoint("TOPLEFT", button, "TOPLEFT", 60, -14)
    button.description = createLabel(button, description, "WoWraVoxFontHighlightSmall")
    button.description:SetPoint("TOPLEFT", button.title, "BOTTOMLEFT", 0, -4)
    button.description:SetPoint("RIGHT", button, "RIGHT", -12, 0)
    button.description:SetJustifyH("LEFT")
    button:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square")
    button:SetScript("OnEnter", function(self) self:SetBackdropColor(0.2, 0.19, 0.14, 1) end)
    button:SetScript("OnLeave", function(self) self:SetBackdropColor(0.14, 0.155, 0.18, 1) end)
    end
    styleCreationOption(creationView.auraButton, "Interface\\Icons\\Spell_Nature_Rejuvenation", "Aura", "Track buff, debuff, or item-effect auras.", -64)
    styleCreationOption(creationView.itemButton, "Interface\\Icons\\INV_Misc_Bag_10", "Equipped item", "Announce when this item's cooldown is ready.", -64)
    styleCreationOption(creationView.skillButton, "Interface\\Icons\\Spell_Holy_MindVision", "Spell cooldown", "Announce when this spell's cooldown is ready.", -154)
    creationView.windfuryButton = CreateFrame("Button", nil, creationView, "BackdropTemplate")
    styleCreationOption(creationView.windfuryButton, "Interface\\Icons\\Spell_Nature_Windfury",
        L("Windfury"), L("Say Oh yeah on every extra attack."), -154)
    creationView.windfuryButton:SetScript("OnClick", function()
        local rule = ns.Windfury and ns.Windfury.GetOrCreateRule()
        if rule then selectRule(rule, "auras") end
    end)
    creationView.importButton = CreateFrame("Button", nil, creationView, "UIPanelButtonTemplate")
    creationView.importButton:SetSize(96, 26)
    creationView.importButton:SetPoint("BOTTOMLEFT", creationView, "BOTTOMLEFT", 18, 10)
    creationView.importButton:SetText(L("Import"))
    creationView.importButton:SetScript("OnClick", function() ns.ShareUI.openImport() end)
    ns.Skin.Register(creationView.importButton, "button")
    creationView.classDivider = creationView:CreateTexture(nil, "ARTWORK")
    creationView.classDivider:SetColorTexture(0.57, 0.45, 0.22, 1)
    creationView.classDivider:SetHeight(1)
    -- Class presets live in a separate section beneath the generic rule types.
    creationView.classPresetPanel = CreateFrame("Frame", nil, creationView, "BackdropTemplate")
    creationView.classPresetPanel:SetSize(396, 128)
    stylePanel(creationView.classPresetPanel, 0.07, 0.075, 0.085)
    creationView.classPresetPanel.heading = makeSectionLabel(creationView.classPresetPanel, "Class Detected: Paladin", 14, -10)
    creationView.sealsButton = CreateFrame("Button", nil, creationView.classPresetPanel, "BackdropTemplate")
    styleCreationOption(creationView.sealsButton, "Interface\\Icons\\Spell_Holy_RighteousnessAura",
        L("All Seals"), L("Create one aura rule with every Seal you know."), -42, creationView.classPresetPanel)
    creationView.sealsButton:SetScript("OnClick", function()
        local added, status, familyRuleID = ns.syncAuraTrackerSeals(nil, true)
        for _, candidate in ipairs(WoWraVoxDB and WoWraVoxDB.auras or {}) do
            if familyRuleID and tostring(candidate.id) == tostring(familyRuleID) then
                selectRule(candidate, "auras")
                break
            end
        end
        if status ~= "ready" and status ~= "partially-mapped" then
            setStatus(status == "combat-or-unavailable" and "Add all Seals after combat."
                or status == "no-candidates" and "No matching learned Seals found."
                or status == "manual-filter-required" and "Enter a localized name filter first."
                or "Seals could not be added.", true)
        end
    end)
    if ns.SealEcho then
        creationView.echoesButton = CreateFrame("Button", nil, creationView.classPresetPanel, "BackdropTemplate")
        styleCreationOption(creationView.echoesButton, "Interface\\Icons\\Spell_Holy_SealOfMight",
            L("All Echoes (experimental)"), "", -42, creationView.classPresetPanel)
        creationView.echoesButton:SetScript("OnClick", function()
            local rule = ns.SealEcho.GetOrCreateRule()
            if not rule then return end
            if not InCombatLockdown() then ns.SealEcho.HandleEvent("PLAYER_ENTERING_WORLD") end
            rebuildAuraWatches()
            syncAllAuras(true)
            selectRule(rule, "auras")
        end)
        creationView.echoesButton:Hide()
    end
    creationView.reckoningButton = CreateFrame("Button", nil, creationView.classPresetPanel, "BackdropTemplate")
    styleCreationOption(creationView.reckoningButton, "Interface\\Icons\\Spell_Holy_BlessingOfStrength",
        L("Reckoning"), L("Say Finish him at 4 stacks."), -42, creationView.classPresetPanel)
    creationView.reckoningButton:SetScript("OnClick", function()
        local rule = ns.Reckoning and ns.Reckoning.GetOrCreateRule()
        if not rule then return end
        rebuildAuraWatches()
        syncAllAuras(true)
        selectRule(rule, "auras")
    end)
    creationView.classPresetPanel:Hide()
    creationView.classDivider:Hide()

    creationView.layoutOptions = function(self)
        local width = self:GetWidth()
        if not width or width <= 0 then return end
        local inset, gap = 18, 14
        local cardWidth = math.max(1, (width - inset * 2 - gap) / 2)
        self.auraButton:ClearAllPoints()
        self.auraButton:SetSize(cardWidth, 76)
        self.auraButton:SetPoint("TOPLEFT", self, "TOPLEFT", inset, -64)
        self.itemButton:ClearAllPoints()
        self.itemButton:SetSize(cardWidth, 76)
        self.itemButton:SetPoint("TOPRIGHT", self, "TOPRIGHT", -inset, -64)
        self.skillButton:ClearAllPoints()
        self.skillButton:SetSize(cardWidth, 76)
        self.skillButton:SetPoint("TOPLEFT", self, "TOPLEFT", inset, -154)
        self.windfuryButton:ClearAllPoints()
        self.windfuryButton:SetSize(cardWidth, 76)
        self.windfuryButton:SetPoint("TOPRIGHT", self, "TOPRIGHT", -inset, -154)
        self.classDivider:ClearAllPoints()
        self.classDivider:SetPoint("TOPLEFT", self, "TOPLEFT", inset, -244)
        self.classDivider:SetPoint("TOPRIGHT", self, "TOPRIGHT", -inset, -244)
        self.classPresetPanel:ClearAllPoints()
        -- 14 px (gap) under the divider, like every other gap here; bottom padding 14 = the side padding.
        self.classPresetPanel:SetPoint("TOPLEFT", self, "TOPLEFT", inset, -258)
        self.classPresetPanel:SetPoint("TOPRIGHT", self, "TOPRIGHT", -inset, -258)
        self.classPresetPanel:SetHeight(132)
        local panelWidth = width - inset * 2 - 28
        local cards = { self.sealsButton }
        if self.echoesButton and self.echoesButton:IsShown() then cards[#cards + 1] = self.echoesButton end
        cards[#cards + 1] = self.reckoningButton
        local presetWidth = math.max(1, (panelWidth - gap * (#cards - 1)) / #cards)
        for index, card in ipairs(cards) do
            card:ClearAllPoints()
            card:SetSize(presetWidth, 76)
            card:SetPoint("TOPLEFT", self.classPresetPanel, "TOPLEFT", 14 + (index - 1) * (presetWidth + gap), -42)
        end
        self.importButton:ClearAllPoints()
        self.importButton:SetPoint("BOTTOMLEFT", self, "BOTTOMLEFT", inset, 10)
    end
    creationView:HookScript("OnSizeChanged", creationView.layoutOptions)
    creationView:HookScript("OnShow", creationView.layoutOptions)
    creationView:layoutOptions()

    skillSearchBox = createEditBox(creationView, 330, 24)
    skillSearchBox:SetPoint("TOPLEFT", creationView, "TOPLEFT", ns.Layout.PAD, -68)
    skillSearchBox:SetMaxLetters(240)
    skillSearchBox:Hide()
    skillSearchBox.bookButton = ns.spellSearch.createBookButton(creationView, skillSearchBox)
    skillSearchBox.bookButton:SetPoint("LEFT", skillSearchBox, "RIGHT", 8, 0)
    skillSearchBox.bookButton:Hide()
    skillSearchStatus = createLabel(creationView, "Enter a spell name or ID, or Shift-click in the spellbook.", "WoWraVoxFontNormalSmall")
    skillSearchStatus:SetPoint("TOPLEFT", creationView, "TOPLEFT", ns.Layout.PAD, -46)
    skillSearchStatus:SetPoint("RIGHT", creationView, "RIGHT", ns.Layout.RIGHT, 0)
    skillSearchStatus:SetJustifyH("LEFT")
    skillSearchStatus:SetTextColor(0.72, 0.78, 0.86)
    skillSearchStatus:Hide()
    skillSearchPopup = CreateFrame("Frame", nil, creationView, "BackdropTemplate")
    skillSearchPopup:SetPoint("TOPLEFT", skillSearchBox, "BOTTOMLEFT", -4, -4)
    skillSearchPopup:SetPoint("TOPRIGHT", skillSearchBox, "BOTTOMRIGHT", 4, -4)
    skillSearchPopup:SetHeight(36)
    skillSearchPopup:SetFrameStrata("DIALOG")
    skillSearchPopup:SetFrameLevel(creationView:GetFrameLevel() + 20)
    skillSearchPopup:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
    skillSearchPopup:SetBackdropColor(0.045, 0.05, 0.065, 0.99)
    skillSearchPopup:SetBackdropBorderColor(0.57, 0.45, 0.22, 1)
    skillSearchPopup.empty = createLabel(skillSearchPopup, "No matching spells.", "WoWraVoxFontHighlightSmall")
    skillSearchPopup.empty:SetPoint("CENTER")
    for index = 1, 6 do
        local row = CreateFrame("Button", nil, skillSearchPopup)
        row:SetPoint("TOPLEFT", skillSearchPopup, "TOPLEFT", 5, -4 - (index - 1) * 36)
        row:SetPoint("TOPRIGHT", skillSearchPopup, "TOPRIGHT", -5, -4 - (index - 1) * 36)
        row:SetHeight(34)
        ns.setupSpellSearchRow(row)
        row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
        row:SetScript("OnClick", function(self) selectSkillSearchResult(self.result) end)
        skillSearchRows[index] = row
    end
    skillSearchPopup:Hide()

    skillSearchBox:SetScript("OnTextChanged", function(self)
        local linkID = ns.spellSearch.linkID(self:GetText())
        if linkID then self:SetText(tostring(linkID)); return end
        local query = trim(self:GetText())
        skillSearchGeneration = skillSearchGeneration + 1
        local generation = skillSearchGeneration
        skillSearchPopup:Hide()
        if query == "" then
            skillSearchStatus:SetText(L("Enter a spell name or ID, or Shift-click in the spellbook."))
            return
        end
        C_Timer.After(0.15, function()
            runSkillSearch(generation)
        end)
    end)
    skillSearchBox:SetScript("OnEnterPressed", function()
        local results, pending = runSkillSearch()
        if results then
            local result = ns.spellSearch.enterResult(results, pending)
            if result then
                selectSkillSearchResult(result)
            elseif #results > 1 then
                skillSearchStatus:SetText(L("Several spells match. Choose a result."))
            end
        end
    end)
    skillSearchBox:SetScript("OnEscapePressed", function()
        if creationView.replaceSkill then ns.CancelAddRuleView() else resetSkillCreationSearch() end
    end)
    function ns.BeginSkillSelection(replacement)
        resetSkillCreationSearch()
        creationView.replaceSkill = replacement
        if replacement then creationView.heading:SetText(L("Change spell")) end
        creationView.auraButton:Hide()
        creationView.itemButton:Hide()
        creationView.skillButton:Hide()
        creationView.windfuryButton:Hide()
        creationView.importButton:Hide()
        creationView.classPresetPanel:Hide()
        creationView.classDivider:Hide()
        skillSearchBox:Show()
        skillSearchBox.bookButton:Show()
        skillSearchStatus:Show()
        skillSearchBox:SetFocus()
    end
    for _, input in ipairs({ triggerInputBox, skillSearchBox }) do
        input:HookScript("OnHide", function(self)
            if ns.spellSearch.bookInput == self then ns.spellSearch.endBookSelection() end
        end)
    end
    if ChatFrameUtil and ChatFrameUtil.InsertLink and hooksecurefunc then
        hooksecurefunc(ChatFrameUtil, "InsertLink", function(link)
            local accepted = ns.spellSearch.acceptLink(link, ns.spellSearch.bookInput, triggerInputBox, skillSearchBox)
            if not accepted then return end
            ns.spellSearch.endBookSelection()
            if accepted == triggerInputBox then runTriggerSearch() else runSkillSearch() end
        end)
    end
    creationView.skillButton:SetScript("OnClick", function() ns.BeginSkillSelection() end)
    creationView.cancelButton = CreateFrame("Button", nil, creationView, "UIPanelButtonTemplate")
creationView.cancelButton:SetSize(100, 26)
creationView.cancelButton:SetPoint("BOTTOMRIGHT", creationView, "BOTTOMRIGHT", -12, 10)
    creationView.cancelButton:SetText(L("Cancel"))
    creationView.cancelButton:SetScript("OnClick", function()
        ns.CancelAddRuleView()
end)
    ns.Skin.Register(creationView.cancelButton, "button")
    creationView.backButton = CreateFrame("Button", nil, creationView, "UIPanelButtonTemplate")
    creationView.backButton:SetSize(92, 26)
    creationView.backButton:SetPoint("BOTTOMLEFT", creationView, "BOTTOMLEFT", 12, 10)
    creationView.backButton:SetText(L("Back"))
    creationView.backButton:SetScript("OnClick", function()
        ns.AuraPresetUI.finishCreation(true)
        updateDetails()
    end)
    creationView.backButton:Hide()
    ns.Skin.Register(creationView.backButton, "button")
    creationView.createAuraButton = CreateFrame("Button", nil, creationView, "UIPanelButtonTemplate")
    creationView.createAuraButton:SetSize(ns.Layout.BUTTON_W, 26)
    creationView.createAuraButton:SetPoint("RIGHT", creationView.cancelButton, "LEFT", -8, 0)
    creationView.createAuraButton:SetText(L("Create aura"))
    creationView.createAuraButton:SetScript("OnClick", ns.AuraPresetUI.createGroup)
    creationView.createAuraButton:Hide()
    ns.Skin.Register(creationView.createAuraButton, "button")
    creationView:HookScript("OnHide", function()
        if ns.AuraPresetUI.creationActive then ns.AuraPresetUI.finishCreation(true) end
        if creationView.replaceSkill then resetSkillCreationSearch() end
    end)
creationView:Hide()

end

-- Export and import windows for aura groups. The rules live in ShareGroups.lua; this part only draws them.
-- Wrapped in an immediately called function: its helpers are not top-level locals of this chunk (200 limit).
(function()
ns.ShareUI = ns.ShareUI or {}
local shareUI = ns.ShareUI
local IMPORT_ROWS = 12
local TEXT_LINES = 9 -- application and expiration outputs plus stack-event summary
local TEXT_AREA_HEIGHT = 128
local UNKNOWN_SPELL_ICON = "Interface\\Icons\\INV_Misc_QuestionMark"

local function shareWindow(name, title, width, height)
    local frame = CreateFrame("Frame", name, UIParent, "BackdropTemplate")
    frame:SetSize(width, height)
    frame:SetPoint("CENTER")
    frame:SetFrameStrata("DIALOG")
    frame:SetToplevel(true)
    frame:SetFrameLevel(50)
    frame:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 2 })
    frame:SetBackdropColor(0.025, 0.03, 0.04, 0.98)
    frame:SetBackdropBorderColor(0.7, 0.55, 0.2, 1)
    frame:Hide()
    if type(UISpecialFrames) == "table" then table.insert(UISpecialFrames, name) end
    frame.title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    frame.title:SetPoint("TOPLEFT", frame, "TOPLEFT", 16, -14)
    frame.title:SetText(title)
    local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -4, -4)
    return frame
end

local function scrollEditBox(parent, width, height)
    local scroll = CreateFrame("ScrollFrame", nil, parent, "UIPanelScrollFrameTemplate")
    local edit = CreateFrame("EditBox", nil, scroll)
    edit:SetMultiLine(true)
    edit:SetAutoFocus(false)
    edit:SetFontObject(GameFontHighlightSmall)
    edit:SetWidth(width)
    edit:SetHeight(height)
    edit:SetTextInsets(4, 4, 4, 4)
    edit:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    scroll:SetScrollChild(edit)
    return scroll, edit
end

local function buildExportFrame()
    local frame = shareWindow("WoWraVoxExportWindow", L("EXPORT GROUP"), 560, 330)
    frame.hint = frame:CreateFontString(nil, "OVERLAY", "WoWraVoxFontHighlightSmall")
    frame.hint:SetPoint("TOPLEFT", frame.title, "BOTTOMLEFT", 0, -8)
    frame.hint:SetText(L("Copy this text (Ctrl+C) and send it to a friend.") .. "\n"
        .. L("Seal-family settings stay local and are not included in shared rules."))
    local scroll, edit = scrollEditBox(frame, 500, 200)
    scroll:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, -58)
    scroll:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -32, 48)
    frame.edit = edit
    local selectAll = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    selectAll:SetSize(110, 26)
    selectAll:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 14, 12)
    selectAll:SetText(L("Select all"))
    selectAll:SetScript("OnClick", function()
        edit:SetFocus()
        edit:HighlightText()
    end)
    ns.Skin.Register(selectAll, "button")
    shareUI.exportFrame = frame
    return frame
end

function shareUI.openExport(rule)
    local ok, text = ns.ShareGroups.Export(rule)
    if not ok then
        setStatus(text, true)
        return
    end
    local frame = shareUI.exportFrame or buildExportFrame()
    frame.edit:SetText(text)
    frame.edit:SetHeight(math.max(200, math.ceil(#text / 60) * 14))
    frame.edit:SetCursorPosition(0)
    frame:Show()
    frame.edit:SetFocus()
    frame.edit:HighlightText()
end

-- The item rule constructor, for ShareGroups.ToItemRules (newItemRule is a local of this file).
ns.newItemRule = newItemRule

-- A trinket rule: its first member tracks a trinket slot (13 or 14).
local function isTrinketRule(rule)
    local first = type(rule) == "table" and ns.itemMembers(rule)[1] or nil
    return type(first) == "table" and (first.slotID == 13 or first.slotID == 14)
end

-- What Ctrl-click on an item rule shares: every trinket rule (WoWraVoxDB.items, at most MAX_SHARED_ITEMS, the clicked
-- one always among them) when the clicked rule is a trinket rule, otherwise only the clicked rule.
local MAX_SHARED_ITEMS = 8
function shareUI.groupForRule(rule)
    if not isTrinketRule(rule) then return { rule } end
    local group, included = {}, false
    local items = type(WoWraVoxDB) == "table" and type(WoWraVoxDB.items) == "table" and WoWraVoxDB.items or {}
    for _, other in ipairs(items) do
        if #group < MAX_SHARED_ITEMS and isTrinketRule(other) then
            group[#group + 1] = other
            if other == rule then included = true end
        end
    end
    if not included then group[math.min(#group + 1, MAX_SHARED_ITEMS)] = rule end
    return group
end

-- Ctrl-click on an aura group or item rule row. The export text stays in memory; only the short marker goes into
-- the chat box.
function shareUI.postToChat(rule)
    local ok, text, name
    if type(rule.members) == "table" then
        local group = shareUI.groupForRule(rule)
        ok, text = ns.ShareGroups.ExportItems(group)
        name = #group > 1 and L("Trinkets") or rule.name
    else
        ok, text = ns.ShareGroups.Export(rule)
        name = rule.name
    end
    if not ok then
        setStatus(text == "builtin" and "Built-in rules cannot be shared." or text, true)
        return
    end
    if not ns.ShareChat then return end
    ns.ShareChat.SendToChat(text, name)
end

local function importRow(parent, index)
    local row = CreateFrame("Frame", nil, parent)
    row:SetSize(520, 18)
    row:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -((index - 1) * 18))
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(16, 16)
    row.icon:SetPoint("LEFT", row, "LEFT", 0, 0)
    row.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    row.text = row:CreateFontString(nil, "OVERLAY", "WoWraVoxFontHighlightSmall")
    row.text:SetPoint("LEFT", row.icon, "RIGHT", 6, 0)
    row.text:SetWidth(490) -- a long item rule name is cut ("...") instead of running out of the window
    row.text:SetWordWrap(false)
    row.text:SetJustifyH("LEFT")
    row:Hide()
    return row
end

local function clearPreview(frame)
    frame.summary:SetText("")
    frame.effects:SetText("")
    for _, line in ipairs(frame.notes) do line:SetText("") end
    for _, row in ipairs(frame.rows) do row:Hide() end
    frame.more:SetText("")
    for _, line in ipairs(frame.textLines) do line:SetText("") end
end

-- Texts the group speaks or shows. Label grey, text white; "||" is stored and shown as one "|" by the font.
-- Each text wraps to the window width. The scroll area keeps the window layout fixed and shows long texts in full.
local function showTexts(frame, texts)
    local total = 0
    for index, line in ipairs(frame.textLines) do
        local entry = texts[index]
        if entry then
            line:SetText("|cff9a9a9a" .. entry.label .. ":|r |cffffffff" .. entry.text .. "|r")
            total = total + line:GetStringHeight() + (index > 1 and 4 or 0)
        else
            line:SetText("")
        end
    end
    frame.textChild:SetHeight(math.max(TEXT_AREA_HEIGHT, total + 4))
end

local function showPreview(frame, preview)
    frame.summary:SetText(L("Name") .. ": " .. (preview.name ~= "" and preview.name or L("New aura group")))
    frame.effects:SetText(string.format(L("%d effects"), preview.effects))
    for index, line in ipairs(frame.notes) do line:SetText(preview.notes[index] or "") end
    for index, row in ipairs(frame.rows) do
        local data = preview.rows[index]
        if data then
            row.icon:SetTexture(data.icon or UNKNOWN_SPELL_ICON)
            if data.known then
                row.text:SetText(string.format("%s · %d", data.name, data.spellID))
                row.text:SetTextColor(0.9, 0.9, 0.9)
            else
                row.text:SetText(string.format("%s · %s", string.format(L("Spell ID %d"), data.spellID), L("Unknown spell")))
                row.text:SetTextColor(1, 0.35, 0.25)
            end
            row:Show()
        else
            row:Hide()
        end
    end
    local hidden = #preview.rows - IMPORT_ROWS
    frame.more:SetText(hidden > 0 and string.format(L("+ %d more"), hidden) or "")
    showTexts(frame, preview.texts or {})
end

-- One row per member, entry by entry (the entry name in front unless the row already says it), then what each
-- rule will say. An item the client has no name for yet is shown as "Item <id>" in yellow, not as an error.
local function showItemPreview(frame, preview)
    local lines, members = {}, 0
    for _, entry in ipairs(preview.entries) do
        for _, member in ipairs(entry.members) do
            members = members + 1
            local text = member.itemName or member.slotName or ""
            if member.slotName and member.itemName then text = member.slotName .. " · " .. member.itemName end
            if not text:find(entry.name, 1, true) then text = entry.name .. " · " .. text end
            lines[#lines + 1] = { text = text, icon = member.icon, known = member.known }
        end
    end
    frame.summary:SetText(L("Item rules") .. ": " .. #preview.entries)
    frame.effects:SetText(members == 1 and L("1 item") or string.format(L("%d items"), members))
    for index, line in ipairs(frame.notes) do line:SetText(preview.notes[index] or "") end
    for index, row in ipairs(frame.rows) do
        local data = lines[index]
        if data then
            row.icon:SetTexture(data.icon or UNKNOWN_SPELL_ICON)
            row.text:SetText(data.text)
            if data.known then row.text:SetTextColor(0.9, 0.9, 0.9) else row.text:SetTextColor(1, 0.82, 0.2) end
            row:Show()
        else
            row:Hide()
        end
    end
    frame.more:SetText(#lines > IMPORT_ROWS and string.format(L("+ %d more"), #lines - IMPORT_ROWS) or "")
    local texts = {}
    for _, entry in ipairs(preview.entries) do
        if entry.message ~= "" then texts[#texts + 1] = { label = entry.name, text = entry.message } end
    end
    showTexts(frame, texts)
end

local function refreshImportButtons(frame)
    frame.importButton:SetEnabled(ns.ShareGroups.CanImport(frame.preview, frame.edit:GetText()))
end

local function runCheck(frame)
    local preview, errorKey = ns.ShareGroups.Check(frame.edit:GetText())
    frame.preview = preview
    if preview then
        frame.error:SetText(L("Check passed. Click Import to add the group."))
        frame.error:SetTextColor(0.55, 0.86, 0.62)
        if preview.kind == "item-group" then showItemPreview(frame, preview) else showPreview(frame, preview) end
    else
        frame.error:SetText(L(errorKey))
        frame.error:SetTextColor(1, 0.35, 0.25)
        clearPreview(frame)
    end
    refreshImportButtons(frame)
end

local function runImport(frame)
    local preview = frame.preview
    if not ns.ShareGroups.CanImport(preview, frame.edit:GetText()) then
        refreshImportButtons(frame)
        return
    end
    if preview.kind == "item-group" then
        -- Every entry becomes its own new item rule; nothing existing is touched.
        local rules = ns.ShareGroups.ToItemRules(preview.group)
        if #rules == 0 then
            refreshImportButtons(frame)
            return
        end
        if ns.AuraPresetUI and ns.AuraPresetUI.creationActive then ns.AuraPresetUI.finishCreation(true) end
        for _, newRule in ipairs(rules) do
            ns.registerNewRule(newRule, "items")
            table.insert(WoWraVoxDB.items, newRule)
        end
        frame:Hide()
        ns.queueItemScan(0.1)
        refreshList()
        updateDetails()
        selectRule(rules[1], "items")
        setStatus("Items imported.")
        return
    end
    local rule = ns.ShareGroups.ToRule(preview.group, preview.meta)
    if ns.AuraPresetUI and ns.AuraPresetUI.creationActive then ns.AuraPresetUI.finishCreation(true) end
    ns.registerNewRule(rule, "auras")
    table.insert(WoWraVoxDB.auras, rule)
    frame:Hide()
    rebuildAuraWatches()
    syncAllAuras(true)
    selectRule(rule, "auras")
    setStatus("Group imported.")
end

local function buildImportFrame()
    local frame = shareWindow("WoWraVoxImportWindow", L("IMPORT GROUP"), 560, 702)
    frame.hint = frame:CreateFontString(nil, "OVERLAY", "WoWraVoxFontHighlightSmall")
    frame.hint:SetPoint("TOPLEFT", frame.title, "BOTTOMLEFT", 0, -8)
    frame.hint:SetText(L("Paste a group text here, then click Check. Import always creates a new group."))
    local scroll, edit = scrollEditBox(frame, 500, 90)
    scroll:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, -58)
    scroll:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -32, -58)
    scroll:SetHeight(90)
    frame.edit = edit
    frame.error = frame:CreateFontString(nil, "OVERLAY", "WoWraVoxFontNormalSmall")
    frame.error:SetPoint("TOPLEFT", scroll, "BOTTOMLEFT", 2, -6)
    frame.error:SetPoint("RIGHT", frame, "RIGHT", -16, 0)
    frame.error:SetJustifyH("LEFT")
    frame.summary = frame:CreateFontString(nil, "OVERLAY", "WoWraVoxFontNormal")
    frame.summary:SetPoint("TOPLEFT", frame.error, "BOTTOMLEFT", 0, -14)
    frame.effects = frame:CreateFontString(nil, "OVERLAY", "WoWraVoxFontHighlightSmall")
    frame.effects:SetPoint("TOPLEFT", frame.summary, "BOTTOMLEFT", 0, -4)
    frame.notes = {}
    local anchor = frame.effects
    for index = 1, 3 do
        local line = frame:CreateFontString(nil, "OVERLAY", "WoWraVoxFontHighlightSmall")
        line:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -3)
        line:SetTextColor(1, 0.35, 0.25)
        frame.notes[index] = line
        anchor = line
    end
    local rowsHolder = CreateFrame("Frame", nil, frame)
    rowsHolder:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -8)
    rowsHolder:SetSize(520, IMPORT_ROWS * 18)
    frame.rows = {}
    for index = 1, IMPORT_ROWS do frame.rows[index] = importRow(rowsHolder, index) end
    frame.more = frame:CreateFontString(nil, "OVERLAY", "WoWraVoxFontHighlightSmall")
    frame.more:SetPoint("TOPLEFT", rowsHolder, "BOTTOMLEFT", 0, -4)
    frame.textScroll = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
    frame.textScroll:SetPoint("TOPLEFT", frame.more, "BOTTOMLEFT", 0, -6)
    frame.textScroll:SetSize(500, TEXT_AREA_HEIGHT)
    frame.textChild = CreateFrame("Frame", nil, frame.textScroll)
    frame.textChild:SetSize(500, TEXT_AREA_HEIGHT)
    frame.textScroll:SetScrollChild(frame.textChild)
    frame.textLines = {}
    for index = 1, TEXT_LINES do
        local line = frame.textChild:CreateFontString(nil, "OVERLAY", "WoWraVoxFontHighlightSmall")
        line:SetWidth(480)
        line:SetWordWrap(true)
        line:SetJustifyH("LEFT")
        if index == 1 then
            line:SetPoint("TOPLEFT", frame.textChild, "TOPLEFT", 2, 0)
        else
            line:SetPoint("TOPLEFT", frame.textLines[index - 1], "BOTTOMLEFT", 0, -4)
        end
        frame.textLines[index] = line
    end
    frame.checkButton = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    frame.checkButton:SetSize(110, 26)
    frame.checkButton:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 14, 12)
    frame.checkButton:SetText(L("Check"))
    frame.checkButton:SetScript("OnClick", function() runCheck(frame) end)
    frame.importButton = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    frame.importButton:SetSize(110, 26)
    frame.importButton:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -14, 12)
    frame.importButton:SetText(L("Import"))
    frame.importButton:SetScript("OnClick", function() runImport(frame) end)
    frame.importButton:Disable()
    ns.Skin.Register(frame.checkButton, "button")
    ns.Skin.Register(frame.importButton, "button")
    edit:SetScript("OnTextChanged", function(self)
        if frame.preview and frame.preview.text ~= self:GetText() then
            frame.preview = nil
            clearPreview(frame)
            frame.error:SetText(L("Text changed. Check it again before importing."))
            frame.error:SetTextColor(1, 0.82, 0.2)
        end
        refreshImportButtons(frame)
    end)
    shareUI.importFrame = frame
    return frame
end

-- text (optional): a group text received by chat link. It is put in the box and checked at once; Import stays manual.
-- An open window with the user's own text is never overwritten by a received text: it only says so.
function shareUI.openImport(text)
    local frame = shareUI.importFrame or buildImportFrame()
    local received = type(text) == "string" and text ~= ""
    local wasShown = frame:IsShown()
    local ownText = frame.edit:GetText()
    if received and wasShown and ownText ~= "" and ownText ~= text then
        setStatus("Import window already has text. Clear it first.", true)
        if not frame.preview then
            frame.error:SetText(L("Import window already has text. Clear it first."))
            frame.error:SetTextColor(1, 0.82, 0.2)
        end
        return
    end
    frame.edit:SetText("")
    frame.preview = nil
    clearPreview(frame)
    frame.error:SetText(L("Paste a group text, then click Check."))
    frame.error:SetTextColor(0.72, 0.78, 0.86)
    refreshImportButtons(frame)
    frame:Show()
    if not wasShown then frame.edit:SetFocus() end
    if received then
        frame.edit:SetText(text)
        frame.edit:SetCursorPosition(0)
        runCheck(frame)
    end
end

end)()

local function wireScreenRow(row, helpText)
    row.text:HookScript("OnTextChanged", updatePreviewButtons)
    local function onScreenOutputToggle()
        saveDetails()
        ns.Layout.setPanelExpanded(ns.notificationPanels[row.eventKey] or ns.notificationPanels.beforeExpire, true)
        showScreenRow(row, true)
        layoutSharedEditor(selectedCategory == "auras")
        if selectedAura() then
            rebuildAuraWatches()
            syncAllAuras(true)
        end
        updatePreviewButtons()
    end
    row.enabled:SetScript("OnClick", onScreenOutputToggle)
    row.iconEnabled:SetScript("OnClick", onScreenOutputToggle)
    row.preview:SetScript("OnClick", function()
        saveDetails()
        local rule = selectedRule()
        local checked = row.enabled:GetChecked()
        local message = rule and (ns.isChecked(checked))
            and ns.formatRuleNotificationMessage(rule, row.text:GetText(), ns.previewContext(rule)) or ""
        if rule and ns.showScreenText(rule, row.eventKey,
            message, true) then
            setStatus("On-screen preview shown.")
        end
    end)
    row.preview:HookScript("OnEnter", function()
        ns.setScreenPreviewButtonState(row, row.preview:IsEnabled(), true)
    end)
    row.preview:HookScript("OnLeave", function()
        ns.setScreenPreviewButtonState(row, row.preview:IsEnabled(), false)
    end)
    addHelpTooltip(row.enabled, "On-screen text", helpText)
    addHelpTooltip(row.iconEnabled, "Icon", "Show the selected spell icon, with or without on-screen text.")
    addHelpTooltip(row.text, "On-screen text", helpText)
    addHelpTooltip(row.preview, "Preview", helpText)
    addHelpTooltip(row.iconMode, "Icon", "Use the triggered spell icon automatically or select one fixed icon.")
    addHelpTooltip(row.iconButton, "Choose icon", "Browse Blizzard's full macro icon catalog.")
    addHelpTooltip(row.font, "Font", "Choose the font for this on-screen text.")
    addHelpTooltip(row.size, "Font size", "Choose the size for this on-screen text.")
    addHelpTooltip(row.style, "Style", "Choose the outline and shadow style for this on-screen text.")
    addHelpTooltip(row.animation, "Animation", "Choose how this on-screen alert appears. Preview shows the selected animation.")
    addHelpTooltip(row.color, "Text color", "Choose the color for this on-screen text.")
    addHelpTooltip(row.anchor, "Anchor", "Unlock the on-screen text and drag it where you want it. A grid fills the screen and the text snaps to its lines (grid every 10 px) and to the centre lines; hold Shift to place it freely. Click again to lock.")
end

local function wireEditorControls()
searchPopup = nil
createTriggerSearchPopup()
for _, box in ipairs({ ruleNameBox, applyMessageBox, expireMessageBox, readyMessageBox, triggerInputBox }) do
    box:HookScript("OnEditFocusLost", function()
        if not editorLoading then saveDetails() end
    end)
end
applyMessageBox:HookScript("OnTextChanged", updatePreviewButtons)
expireMessageBox:HookScript("OnTextChanged", updatePreviewButtons)
readyMessageBox:HookScript("OnTextChanged", updatePreviewButtons)
for _, row in pairs(ns.screenControls) do
    wireScreenRow(row, "Show this text on screen when the event fires.")
end

local function onAuraToggle()
    if editorLoading or not selectedAura() then return end
    saveDetails()
    local checked = ruleEnabledCheck:GetChecked()
    selectedAuraRule.enabled = ns.isChecked(checked)
    rebuildAuraWatches()
    syncAllAuras(true)
    refreshList()
end
ruleEnabledCheck:SetScript("OnClick", function()
    if selectedAura() then
        onAuraToggle()
    elseif selectedItem() and not editorLoading then
        local checked = ruleEnabledCheck:GetChecked()
        selectedItemRule.enabled = ns.isChecked(checked)
        itemCooldownStates[selectedItemRule] = nil
        ns.queueItemScan(0.1)
        refreshList()
    elseif selectedSkill() and not editorLoading then
        local checked = ruleEnabledCheck:GetChecked()
        selectedSkillRule.enabled = ns.isChecked(checked)
        ns.SkillTracking.ResetRule(selectedSkillRule)
        scanSkillRules()
        refreshList()
    end
end)
auraEditor.oneEffectCheck:SetScript("OnClick", function(self)
    if editorLoading or not selectedAura() or selectedAuraRule.builtin then return end
    saveDetails()
    local checked = self:GetChecked()
    selectedAuraRule.oneEffect = ns.isChecked(checked)
    rebuildAuraWatches()
    syncAllAuras(true)
end)
addHelpTooltip(auraEditor.oneEffectCheck, "Treat triggers as one effect",
    "Announces when the first trigger appears and when the last one is gone. Use it for an effect that applies several auras, such as Bloodlust and its Sated debuff.")
for _, panel in pairs(ns.notificationPanels) do
    local notificationPanel = panel
    local function onToggleClick()
        if selectedAura() then onAuraToggle() else saveDetails() end
        ns.Layout.setPanelExpanded(notificationPanel, true)
        ns.setNotificationPanelShown(notificationPanel, true)
        layoutSharedEditor(selectedCategory == "auras")
    end
    panel.ttsEnabled:SetScript("OnClick", onToggleClick)
    panel.soundEnabled:SetScript("OnClick", onToggleClick)
    addHelpTooltip(panel.ttsEnabled, "TTS", "Speak a message when this event occurs.")
    addHelpTooltip(panel.soundEnabled, "Sound", "Play a Blizzard sound when this event occurs.")
    addHelpTooltip(panel.soundChoice.hit, "Sound", "Select a sound to preview it. Click outside to close.")
    addHelpTooltip(panel.soundChannel, "Audio channel", "Choose the WoW playback channel for this sound.")
    addHelpTooltip(panel.soundTest, "Test notification", "Play the selected sound on the selected channel.")
end

ns.notificationPanels.beforeExpire.ttsTest:SetScript("OnClick", function()
    saveDetails()
    ns.testSpeak(selectedAuraRule, ns.notificationPanels.beforeExpire.eventKey .. "Message")
end)
testApplyButton:SetScript("OnClick", function()
    saveDetails()
    ns.testSpeak(selectedAuraRule, "applyMessage")
end)
testExpireButton:SetScript("OnClick", function()
    saveDetails()
    ns.testSpeak(selectedAuraRule, "expireMessage")
end)
function ns.TestCurrentReady()
    saveDetails()
    ns.testSpeak(selectedItem() or selectedSkill(), "message")
end
testItemButton:SetScript("OnClick", ns.TestCurrentReady)

addHelpTooltip(ruleNameBox, "Rule name", "Display name for this rule.")
addHelpTooltip(ruleEnabledCheck, "Active", "Enable or disable this rule.")
addHelpTooltip(triggerAddButton, "Add triggers", "Spell IDs are the most reliable lookup. Name search depends on names available to the client and may be incomplete. Review the effect before adding.")
addHelpTooltip(triggerInputBox, "Spell lookup", "Spell IDs are the most reliable lookup. Name search depends on names available to the client and may be incomplete. Review the effect before adding.")
addHelpTooltip(applyEnabledCheck, "TTS", "Speak a message when this aura event occurs.")
addHelpTooltip(applyMessageBox, "Notification message", "Message spoken when the aura appears.")
addHelpTooltip(testApplyButton, "Test notification", "Preview this message with the selected voice and volume.")
addHelpTooltip(expireEnabledCheck, "TTS", "Speak a message when this aura event occurs.")
addHelpTooltip(expireMessageBox, "Notification message", "Message spoken when the aura expires naturally.")
addHelpTooltip(testExpireButton, "Test notification", "Preview this message with the selected voice and volume.")
addHelpTooltip(readyMessageBox, "Ready notification", "Message spoken when the observed item cooldown is ready.")
addHelpTooltip(testItemButton, "Test notification", "Preview this message with the selected voice and volume.")
addHelpTooltip(auraEditor.skillTriggerDropdown, "Spell trigger", "Choose a spell cooldown, charge, or successful cast event to monitor.")
addHelpTooltip(auraEditor.skillLearnButton, "Learning Mode", "Observe aura IDs and Cooldown Manager visibility for 20 seconds.")
addHelpTooltip(voiceDropdown.Button or voiceDropdown, "Voice", "Select the voice for this rule.")
addHelpTooltip(volumeSlider, "Volume", "Set the speech volume from 0 to 100.")
addHelpTooltip(auraEditor.speedSlider, "Speech speed", "Set the speech speed from 100% to 200%.")
addHelpTooltip(auraEditor.voiceTest, "Test TTS", "Speak a short test using this rule's selected voice, volume, and speed.")
addHelpTooltip(creationView.auraButton, "Aura", "Track buff, debuff, or item-effect auras.")
addHelpTooltip(creationView.itemButton, "Equipped item", "Choose an equipped item and announce when its cooldown is ready.")
addHelpTooltip(creationView.skillButton, "Spell cooldown", "Choose a spell from your spellbook and announce when its cooldown is ready.")
    addHelpTooltip(creationView.importButton, "Import", "Paste a group someone shared with you.")
addHelpTooltip(creationView.cancelButton, "Cancel", "Return to the selected rule without creating a new one.")
updatePreviewButtons()
-- Checkboxes last: their OnClick scripts were set above and must not run after the skin's HookScript hooks.
ns.Skin.Register(ruleEnabledCheck, "checkbox")
ns.Skin.Register(auraEditor.oneEffectCheck, "checkbox")
for _, panel in pairs(ns.notificationPanels) do
    ns.Skin.Register(panel.ttsEnabled, "checkbox")
    ns.Skin.Register(panel.soundEnabled, "checkbox")
    ns.Skin.Register(panel.screen.enabled, "checkbox")
    ns.Skin.Register(panel.screen.iconEnabled, "checkbox")
end
end

local function createEditorWidgets()
    buildEditorShell()
    buildTriggerControls()
    buildMessageControls()
    ns.Layout.buildEditorSections()
    buildCreationView()
    wireEditorControls()
end

local SLOT_BUTTONS = {
    "CharacterHeadSlot", "CharacterNeckSlot", "CharacterShoulderSlot",
    "CharacterBackSlot", "CharacterChestSlot", "CharacterShirtSlot",
    "CharacterTabardSlot", "CharacterWristSlot", "CharacterHandsSlot",
    "CharacterWaistSlot", "CharacterLegsSlot", "CharacterFeetSlot",
    "CharacterFinger0Slot", "CharacterFinger1Slot",
    "CharacterTrinket0Slot", "CharacterTrinket1Slot",
    "CharacterMainHandSlot", "CharacterSecondaryHandSlot",
}

local function stopItemPicker()
    ns.itemPickerReplaceRule, ns.itemPickerReplaceIndex, ns.itemPickerAddRule = nil, nil, nil
    if not pickerActive then return end
    pickerActive = false
    for _, overlay in pairs(pickerOverlays) do overlay:Hide() end
    if pickerPrompt and pickerPrompt:IsShown() then pickerPrompt:Hide() end
    setStatus("Item selection ended.")
    if addRuleMode and optionsFrame then
        optionsFrame:Show()
        updateDetails()
    end
end

-- Slot mode for a pick: the user's checkbox choice once touched, otherwise on for the trinket slots.
function ns.pickerTracksSlot(slotID)
    local check = pickerPrompt and pickerPrompt.slotCheck
    if not check then return false end
    if check.userSet then return check:GetChecked() == true or check:GetChecked() == 1 end
    return slotID == 13 or slotID == 14
end

local function addPickedItem(slotID)
    local itemID = ns.getEquippedItemID(slotID)
    if not itemID then
        setStatus("No item in this equipment slot.", true)
        return
    end
    -- Picker modes: replace member `replaceIndex` of replaceRule, add a member to addRule, fill the starter
    -- rule, or (none of them) create a new rule.
    local replaceRule, replaceIndex, addRule = ns.itemPickerReplaceRule, ns.itemPickerReplaceIndex or 1, ns.itemPickerAddRule
    local starterRule = selectedItemRule and selectedItemRule.starter == "trinket" and selectedItemRule or nil
    local trackSlot = ns.pickerTracksSlot(slotID)
    local replaceValid, addValid = false, false
    for _, rule in ipairs(WoWraVoxDB.items) do
        if rule == replaceRule then replaceValid = true end
        if rule == addRule then addValid = true end
    end
    if not replaceValid then replaceRule = nil end
    if not addValid then addRule = nil end
    for _, rule in ipairs(WoWraVoxDB.items) do
        if ns.itemRuleIsDuplicate(rule, itemID, slotID, trackSlot) then
            -- Picking the member that is being replaced again is not worth a message.
            local sameMember = rule == replaceRule
                and not ns.itemRuleIsDuplicate(rule, itemID, slotID, trackSlot, replaceIndex)
            addRuleMode = false
            stopItemPicker()
            selectedCategory = "items"
            selectedItemRule = rule
            refreshList()
            updateDetails()
            optionsFrame:Show()
            if (replaceRule or addRule) and not sameMember then setStatus("Item already tracked.") end
            return
        end
    end

    local name, icon = getItemInfo(itemID, slotID)
    local rule = replaceRule or addRule or starterRule
    if rule and rule == addRule and not rule.starter then
        ns.addItemMember(rule, { itemID = itemID, slotID = trackSlot and slotID or nil })
    elseif rule then
        ns.retargetItemRule(rule, replaceRule and replaceIndex or 1, itemID, name, icon, trackSlot and slotID or nil)
    else
        rule = newItemRule(itemID, trackSlot and ns.slotName(slotID) or name, icon, trackSlot and slotID or nil)
        if trackSlot then rule.message = ns.slotDefaultMessage(slotID) end
        ns.registerNewRule(rule, "items")
        table.insert(WoWraVoxDB.items, rule)
    end
    addRuleMode = false
    stopItemPicker()
    selectedCategory = "items"
    selectedItemRule = rule
    refreshList()
    updateDetails()
    ns.queueItemScan(0.1)
    optionsFrame:Show()
end

local function refreshPickerOverlays()
    if not pickerActive then return end
    if InCombatLockdown and InCombatLockdown() then
        stopItemPicker()
        setStatus("Item selection is blocked in combat.", true)
        return
    end

    local found = 0
    for _, buttonName in ipairs(SLOT_BUTTONS) do
        local slotButton = _G[buttonName]
        if slotButton and slotButton.GetID and slotButton:IsShown() then
            found = found + 1
            local overlay = pickerOverlays[buttonName]
            if not overlay then
                overlay = CreateFrame("Button", nil, UIParent)
                overlay:RegisterForClicks("LeftButtonUp")
                overlay:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square")
                overlay:SetScript("OnClick", function(self)
                    addPickedItem(self.slotID)
                end)
                overlay:SetScript("OnEnter", function(self)
                    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                    GameTooltip:SetText(L("Select this item for WoWraVox"))
                    GameTooltip:Show()
                    -- Show the default this slot would get until the user decides themselves.
                    local check = pickerPrompt and pickerPrompt.slotCheck
                    if check and not check.userSet then check:SetChecked(ns.pickerTracksSlot(self.slotID)) end
                end)
                overlay:SetScript("OnLeave", function() GameTooltip:Hide() end)
                pickerOverlays[buttonName] = overlay
            end
            overlay.slotID = slotButton:GetID()
            overlay:ClearAllPoints()
            overlay:SetAllPoints(slotButton)
            overlay:SetFrameStrata("DIALOG")
            overlay:SetFrameLevel(slotButton:GetFrameLevel() + 10)
            overlay:Show()
        end
    end

    if found == 0 and pickerRetries < 8 then
        pickerRetries = pickerRetries + 1
        C_Timer.After(0.25, refreshPickerOverlays)
    elseif found == 0 then
        stopItemPicker()
        setStatus("No equipment slots found in the character window.", true)
    end
end

-- replaceRule + replaceIndex: pick a new item for that member (default the first); addRule: pick one more
-- member for that rule; neither: fill the starter rule or create a new rule.
local function beginItemPicker(replaceRule, replaceIndex, addRule)
    if InCombatLockdown and InCombatLockdown() then
        setStatus("Item selection is blocked in combat.", true)
        return
    end
    ns.itemPickerReplaceRule, ns.itemPickerReplaceIndex, ns.itemPickerAddRule = replaceRule, replaceIndex, addRule
    pickerActive = true
    pickerRetries = 0
    if pickerPrompt then
        local check = pickerPrompt.slotCheck
        -- Replacing a slot member keeps slot mode unless the user unticks it.
        local replaced = replaceRule and ns.itemMembers(replaceRule)[replaceIndex or 1]
        check.userSet = replaced ~= nil and replaced.slotID ~= nil
        check:SetChecked(check.userSet)
        pickerPrompt:Show()
    end

    if _G.CharacterFrame and not characterFrameHooked then
        characterFrameHooked = true
        CharacterFrame:HookScript("OnShow", function() C_Timer.After(0.1, refreshPickerOverlays) end)
        CharacterFrame:HookScript("OnHide", function()
            if pickerActive then stopItemPicker() end
        end)
    end

    local characterShown = _G.CharacterFrame and CharacterFrame:IsShown()
    if pickerPrompt and pickerPrompt.message then
        -- Forever: opening the character window from addon code would taint it, so the player opens it (C).
        pickerPrompt.message:SetText(L(ns.isForever and not characterShown
            and "Press C to open your character window, then click an equipped slot. Press Esc to cancel."
            or "Click an equipped slot in the character window. Press Esc to cancel."))
    end
    if ns.isForever then
        -- Opening the window from addon code taints Forever's CharacterFrame (it compares secret health values in
        -- OnShow and errors).  The OnShow hook above draws the overlays once the player opens it themself.
        if not characterShown then
            setStatus("Open your character window (C), then click an equipped item slot.")
        else
            setStatus("Click an equipped item slot.")
        end
        C_Timer.After(0.25, refreshPickerOverlays)
        return
    end
    if ToggleCharacter then
        local paperDollShown = _G.PaperDollFrame and PaperDollFrame:IsShown()
        if not (_G.CharacterFrame and CharacterFrame:IsShown() and paperDollShown) then
            pcall(ToggleCharacter, "PaperDollFrame")
        end
    elseif _G.CharacterFrame and ShowUIPanel then
        ShowUIPanel(CharacterFrame)
    end
    C_Timer.After(0.25, refreshPickerOverlays)
    setStatus("Click an equipped item slot.")
end
ns.BeginItemPicker = beginItemPicker

local function createPickerPrompt()
    pickerPrompt = CreateFrame("Frame", "WoWraVoxPickerPrompt", UIParent, "BackdropTemplate")
    pickerPrompt:SetSize(400, 118)
    pickerPrompt:SetPoint("TOP", UIParent, "TOP", 0, -140)
    pickerPrompt:SetFrameStrata("DIALOG")
    pickerPrompt:EnableMouse(true)
    pickerPrompt:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
    pickerPrompt:SetBackdropColor(0.055, 0.065, 0.08, 0.98)
    pickerPrompt:SetBackdropBorderColor(0.76, 0.58, 0.22, 1)
    local accent = pickerPrompt:CreateTexture(nil, "BORDER")
    accent:SetPoint("TOPLEFT", pickerPrompt, "TOPLEFT", 10, -30)
    accent:SetPoint("TOPRIGHT", pickerPrompt, "TOPRIGHT", -10, -30)
    accent:SetHeight(1)
    accent:SetColorTexture(0.83, 0.64, 0.2, 1)
    local title = createLabel(pickerPrompt, "WoWraVox  ·  " .. L("Item selection"), "WoWraVoxFontNormal")
    title:SetPoint("TOPLEFT", pickerPrompt, "TOPLEFT", 14, -10)
    title:SetTextColor(1, 0.82, 0.2)
    pickerPrompt:Hide()
    table.insert(UISpecialFrames, "WoWraVoxPickerPrompt")

    local message = createLabel(pickerPrompt, "Click an equipped slot in the character window. Press Esc to cancel.", "WoWraVoxFontHighlightSmall")
    message:SetPoint("TOPLEFT", pickerPrompt, "TOPLEFT", 15, -42)
    message:SetWidth(270)
    pickerPrompt.message = message
    message:SetJustifyH("LEFT")
    local cancel = CreateFrame("Button", nil, pickerPrompt, "UIPanelButtonTemplate")
    cancel:SetSize(65, 24)
    cancel:SetPoint("BOTTOMRIGHT", pickerPrompt, "BOTTOMRIGHT", -12, 12)
    cancel:SetText(L("Cancel"))
    cancel:SetScript("OnClick", stopItemPicker)
    addHelpTooltip(cancel, "Cancel item selection", "Cancel without creating an item rule.")
    pickerPrompt.slotCheck = CreateFrame("CheckButton", nil, pickerPrompt, "UICheckButtonTemplate")
    pickerPrompt.slotCheck:SetSize(24, 24)
    pickerPrompt.slotCheck:SetPoint("BOTTOMLEFT", pickerPrompt, "BOTTOMLEFT", 10, 10)
    pickerPrompt.slotCheck:SetScript("OnClick", function(self) self.userSet = true end)
    local slotLabel = createLabel(pickerPrompt, "Track the slot, not the item", "WoWraVoxFontHighlightSmall")
    slotLabel:SetPoint("LEFT", pickerPrompt.slotCheck, "RIGHT", 2, 0)
    addHelpTooltip(pickerPrompt.slotCheck, "Track the slot, not the item",
        "Follow whatever is equipped in this slot, so swapping trinkets keeps one rule. Preset for the trinket slots.")
    pickerPrompt:HookScript("OnHide", function()
        if pickerActive then stopItemPicker() end
    end)
    ns.Skin.Register(pickerPrompt, "panel", { hide = { accent } })
    ns.Skin.Register(cancel, "button")
    ns.Skin.Register(pickerPrompt.slotCheck, "checkbox")
end

-- Interface skin (see Skin.lua): the choice is stored per profile and applied by the next /reload.
ns.SKIN_LABELS = { current = "WoWraVox", clean = "Clean" }

function ns.skinChosen()
    local chosen = WoWraVoxDB and WoWraVoxDB.settings and WoWraVoxDB.settings.skin
    return ns.Skin.IsValid(chosen) and chosen or "current"
end

-- Reload the UI (never in combat). Returns false when blocked.
function ns.reloadUI()
    if InCombatLockdown and InCombatLockdown() then return false end
    if saveDetails then saveDetails() end
    if C_UI and C_UI.Reload then C_UI.Reload() else ReloadUI() end
    return true
end

function ns.SkinCommand(message)
    local function say(text)
        if DEFAULT_CHAT_FRAME then DEFAULT_CHAT_FRAME:AddMessage("|cffd8b65aWoWraVox:|r " .. text) end
    end
    local arg = trim(tostring(message or "")):lower()
    if arg == "wowravox" then arg = "current" end -- the UI name of the default skin
    local function display(name) return name == "current" and "WoWraVox (current)" or name end
    local function list(chosen, active)
        local names = {}
        for _, name in ipairs(ns.Skin.Names()) do names[#names + 1] = display(name) end
        say(string.format(L("Interface skin: %s (active: %s). Available: %s. Use /wvskin <name>."),
            display(chosen), display(active), table.concat(names, ", ")))
    end
    if arg == "errors" then
        local errors = ns.Skin.errors
        say(string.format("Skin errors: %d", #errors))
        for index = 1, math.min(5, #errors) do say(errors[index]) end
    elseif arg == "" then
        list(ns.skinChosen(), ns.Skin.Active())
    elseif not ns.Skin.IsValid(arg) then
        say(string.format(L("Unknown skin: %s"), arg))
    else
        ns.Skin.Set(arg)
        if arg == ns.Skin.Active() then
            list(arg, arg)
        elseif not ns.reloadUI() then
            say(L("Skin saved. Reload is blocked in combat; type /reload later."))
        end
    end
end

do
    local overview
    local function buildOverview()
        local window = CreateFrame("Frame", "WoWraVoxLearningOverview", optionsFrame, "BackdropTemplate")
        window:SetPoint("CENTER", UIParent, "CENTER")
        window:SetFrameStrata("FULLSCREEN_DIALOG")
        window:SetClampedToScreen(true)
        window:EnableMouse(true)
        stylePanel(window, 0.055, 0.06, 0.075)
        window:Hide()
        if type(UISpecialFrames) == "table" then table.insert(UISpecialFrames, "WoWraVoxLearningOverview") end
        local heading = createLabel(window, "Self-Improvement", "GameFontNormalLarge")
        heading:SetPoint("TOPLEFT", window, "TOPLEFT", 16, -14)
        local close = CreateFrame("Button", nil, window, "UIPanelCloseButton")
        close:SetPoint("TOPRIGHT", window, "TOPRIGHT", -4, -4)
        window:SetMovable(true)
        window:SetResizable(true)
        local dragBar = CreateFrame("Frame", nil, window)
        dragBar:SetPoint("TOPLEFT", window, "TOPLEFT", 9, -5)
        dragBar:SetPoint("TOPRIGHT", close, "TOPLEFT", -3, 0)
        dragBar:SetHeight(26)
        dragBar:EnableMouse(true)
        dragBar:RegisterForDrag("LeftButton")
        dragBar:SetScript("OnDragStart", function() window:StartMoving() end)
        dragBar:SetScript("OnDragStop", function() window:StopMovingOrSizing() end)
        local grip = CreateFrame("Button", nil, window)
        grip:SetSize(18, 18)
        grip:SetPoint("BOTTOMRIGHT", window, "BOTTOMRIGHT", -5, 5)
        grip:SetFrameLevel(window:GetFrameLevel() + 10)
        grip:SetNormalTexture([[Interface\ChatFrame\UI-ChatIM-SizeGrabber-Up]])
        grip:SetHighlightTexture([[Interface\ChatFrame\UI-ChatIM-SizeGrabber-Highlight]])
        grip:SetPushedTexture([[Interface\ChatFrame\UI-ChatIM-SizeGrabber-Down]])
        addHelpTooltip(grip, "Resize window", "Drag the corner to resize the learning overview.")

        local root = type(WoWraVoxProfilesDB) == "table" and WoWraVoxProfilesDB or nil
        local preferences = root and root.learningOverview
        if type(preferences) ~= "table" then
            preferences = {}
            if root then root.learningOverview = preferences end
        end
        local compact = preferences.compact == true
        local function finishResize()
            if not grip.sizing then return end
            grip.sizing = nil
            window:StopMovingOrSizing()
            preferences.width = math.floor(window:GetWidth() + 0.5)
            preferences.height = math.floor(window:GetHeight() + 0.5)
        end
        grip:SetScript("OnMouseDown", function(_, button)
            if button ~= "LeftButton" then return end
            local left, top = window:GetLeft(), window:GetTop()
            if left and top then
                window:ClearAllPoints()
                window:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
            end
            grip.sizing = true
            window:StartSizing("BOTTOMRIGHT")
        end)
        grip:SetScript("OnMouseUp", finishResize)
        local status = createLabel(window, "", "WoWraVoxFontHighlightSmall")
        status:SetPoint("TOPLEFT", window, "TOPLEFT", 16, -40)
        local checkpoint = CreateFrame("CheckButton", nil, window, "UICheckButtonTemplate")
        checkpoint:SetSize(24, 24)
        checkpoint:SetPoint("TOPLEFT", window, "TOPLEFT", 12, -57)
        local checkpointLabel = createLabel(window, "Save reminder", "WoWraVoxFontHighlightSmall")
        checkpointLabel:SetPoint("LEFT", checkpoint, "RIGHT", 4, 0)
        addHelpTooltip(checkpoint, "Save reminder",
            "After a dungeon with new learning progress, asks whether to reload the interface and save.")
        ns.Skin.Register(checkpoint, "checkbox")
        local refresh = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
        refresh:SetSize(126, 24)
        refresh:SetPoint("TOPRIGHT", window, "TOPRIGHT", -16, -57)
        refresh:SetText(L("Refresh overview"))
        ns.Skin.Register(refresh, "button")
        local density = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
        density:SetSize(125, 24)
        density:SetPoint("RIGHT", refresh, "LEFT", -7, 0)
        ns.Skin.Register(density, "button")

        local selectedSession = 1
        local tabs = {}
        for index, title in ipairs({ "Current session", "Previous session" }) do
            local button = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
            button:SetHeight(26)
            button:SetText(L(title))
            ns.Skin.Register(button, "button")
            button.selection = button:CreateTexture(nil, "OVERLAY")
            button.selection:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", 5, 1)
            button.selection:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", -5, 1)
            button.selection:SetHeight(2)
            button.selection:SetColorTexture(1, 0.78, 0.29, 1)
            tabs[index] = button
        end
        local sessionTime = createLabel(window, "", "WoWraVoxFontHighlightSmall")
        sessionTime:SetTextColor(0.7, 0.75, 0.83)

        local groups = {
            { "Corrections and variable timings", 1, 0.67, 0.46, "Corrections" },
            { "Confirmed timings", 0.58, 0.88, 0.67, "Confirmed" },
            { "New measurements", 0.62, 0.77, 1, "New measurements" },
            { "Fallback uses", 0.94, 0.79, 0.48, "Fallbacks" },
        }
        local cards = {}
        for index, group in ipairs(groups) do
            local card = CreateFrame("Button", nil, window)
            card:SetHeight(48)
            local bg = card:CreateTexture(nil, "BACKGROUND")
            bg:SetAllPoints()
            bg:SetColorTexture(0.15, 0.18, 0.23, 0.8)
            local hover = card:CreateTexture(nil, "HIGHLIGHT")
            hover:SetAllPoints()
            hover:SetColorTexture(group[2], group[3], group[4], 0.18)
            local number = createLabel(card, "", "GameFontNormalLarge")
            number:SetTextColor(group[2], group[3], group[4])
            local label = createLabel(card, group[5], "WoWraVoxFontHighlightSmall")
            label:SetJustifyH("LEFT")
            label:SetMaxLines(1)
            cards[index] = { frame = card, number = number, label = label }
            addHelpTooltip(card, group[1], "Jump to this category")
        end

        local statsDetail = createLabel(window, "", "WoWraVoxFontHighlightSmall")
        statsDetail:SetJustifyH("LEFT")
        statsDetail:SetTextColor(0.7, 0.75, 0.83)
        local scroll = CreateFrame("ScrollFrame", nil, window, "UIPanelScrollFrameTemplate")
        local body = CreateFrame("Frame", nil, scroll)
        scroll:SetScrollChild(body)
        local empty = createLabel(body, "", "WoWraVoxFontHighlight")
        empty:SetPoint("TOPLEFT", body, "TOPLEFT", 8, -10)
        local stateLabel = { active = "Learning active", paused = "Learning paused", off = "Learning off" }
        local details = { aura = "Aura duration", cooldown = "Cooldown" }
        local headers, order = {}, { 1, 2, 3, 4 }
        local grouped, sessionPanels, panelState = {}, {}, nil
        local sortMode = "priority"
        local rowStride = 49
        local syncSections, animateSections

        local sorts = {
            { key = "priority", label = "By priority" },
            { key = "count", label = "By number of entries" },
            { key = "name", label = "By category name" },
        }
        local sort = createScreenChoiceDropdown(window, 155, sorts, function(choice) return choice.key end,
            function(choice) return L(choice.label) end, function(key)
                sortMode = key
                syncSections(true)
            end)
        sort.screenValue = sortMode
        UIDropDownMenu_SetSelectedValue(sort, sortMode)
        UIDropDownMenu_SetText(sort, L(sorts[1].label))

        local collapseAll = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
        collapseAll:SetSize(107, 24)
        collapseAll:SetPoint("TOPRIGHT", window, "TOPRIGHT", -16, -235)
        collapseAll:SetText(L("Collapse all"))
        ns.Skin.Register(collapseAll, "button")
        local expandAll = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
        expandAll:SetSize(107, 24)
        expandAll:SetPoint("RIGHT", collapseAll, "LEFT", -6, 0)
        expandAll:SetText(L("Expand all"))
        ns.Skin.Register(expandAll, "button")
        for _, button in ipairs({ expandAll, collapseAll }) do
            button:SetScript("OnClick", function(self)
                for index in ipairs(groups) do panelState.open[index] = self == expandAll end
                animateSections()
            end)
        end

        local function formatDuration(seconds)
            if seconds < 60 then
                return ("%.2f"):format(seconds):gsub("0+$", ""):gsub("%.$", "") .. " s"
            end
            local total = math.floor(seconds + 0.5)
            local hours, minutes = math.floor(total / 3600), math.floor(total / 60) % 60
            local parts = {}
            if hours > 0 then parts[#parts + 1] = L("%d h"):format(hours) end
            if minutes > 0 then parts[#parts + 1] = L("%d min"):format(minutes) end
            if total % 60 > 0 then parts[#parts + 1] = ("%d s"):format(total % 60) end
            return table.concat(parts, " ")
        end

        local function makeRow(parent)
            local row = CreateFrame("Frame", nil, parent)
            local bg = row:CreateTexture(nil, "BACKGROUND")
            bg:SetAllPoints()
            bg:SetColorTexture(0.13, 0.15, 0.19, 0.76)
            row.icon = row:CreateTexture(nil, "ARTWORK")
            row.icon:SetPoint("LEFT", row, "LEFT", 8, 0)
            row.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
            row.value = createLabel(row, "", "WoWraVoxFontHighlight")
            row.value:SetPoint("RIGHT", row, "RIGHT", -9, 0)
            row.name = createLabel(row, "", "WoWraVoxFontHighlight")
            row.name:SetJustifyH("LEFT")
            row.name:SetMaxLines(1)
            row.detail = createLabel(row, "", "WoWraVoxFontHighlightSmall")
            row.detail:SetPoint("TOPLEFT", row.name, "BOTTOMLEFT", 0, -3)
            row.detail:SetJustifyH("LEFT")
            row.detail:SetMaxLines(1)
            row:EnableMouse(true)
            row:SetScript("OnEnter", function(self)
                if not GameTooltip then return end
                GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
                GameTooltip:SetText(self.name:GetText())
                GameTooltip:AddLine(("ID %d"):format(self.spellID))
                GameTooltip:AddLine(self.detail:GetText(), 0.85, 0.89, 0.95, true)
                if self.usage then GameTooltip:AddLine(self.usage, 0.85, 0.89, 0.95, true) end
                GameTooltip:Show()
            end)
            row:SetScript("OnLeave", function()
                if GameTooltip then GameTooltip:Hide() end
            end)
            return row
        end

        local function populateRow(row, entry, group, index)
            row:SetHeight(rowStride - 2)
            row.icon:SetSize(compact and 21 or 30, compact and 21 or 30)
            row.name:ClearAllPoints()
            row.name:SetPoint(compact and "LEFT" or "TOPLEFT", row, compact and "LEFT" or "TOPLEFT",
                compact and 36 or 46, compact and 0 or -7)
            row.spellID = entry.spellID
            local spell = getSpellInfo(entry.spellID)
            local icon = spell and spell.iconID
            row.icon:SetTexture(ns._ScreenIcon.isValid(icon) and icon or "Interface\\Icons\\INV_Misc_QuestionMark")
            row.name:SetText((spell and spell.name or entry.name or L("Spell")):gsub("|", "||"))
            local correction = entry.lastPrediction == "corrected" and entry.predictedDuration and entry.readableDuration
            local finding = entry.state == "variable" and "Variable timing"
                or (entry.corrected or 0) > 0 and "Corrected estimate"
                or entry.state == "confirmed" and "Confirmed timing"
                or (entry.verified or 0) > 0 and "Verified estimate"
                or index == 3 and "First measurement" or (entry.source == "legacy" and "Previous cache" or "Fallback used")
            local detail = L(finding) .. "  ·  " .. L(details[entry.kind] or "Spell")
            local useCount = (entry.uses or 0) > 0 and L("%d used"):format(entry.uses) or nil
            row.detail:SetText(useCount and body:GetWidth() >= 500 and detail .. "  ·  " .. useCount or detail)
            row.detail:SetTextColor(group[2], group[3], group[4])
            row.detail:SetShown(not compact)
            row.value:SetText(correction and (formatDuration(entry.predictedDuration) .. " → " ..
                formatDuration(entry.readableDuration)) or (entry.state ~= "variable" and entry.duration
                and formatDuration(entry.duration) or ""))
            local textWidth = math.max(1, body:GetWidth() - (compact and 59 or 69) - row.value:GetStringWidth())
            row.name:SetWidth(textWidth)
            row.detail:SetWidth(textWidth)
            local usage = {}
            if useCount and (compact or body:GetWidth() < 500 or entry.source == "legacy") then
                usage[#usage + 1] = useCount .. (entry.source == "legacy" and " (" .. L("Previous cache") .. ")" or "")
            end
            if (entry.verified or 0) > 0 or (entry.corrected or 0) > 0 then
                usage[#usage + 1] = L("%d verified / %d corrected"):format(entry.verified or 0, entry.corrected or 0)
            end
            row.usage = #usage > 0 and table.concat(usage, "  ·  ") or nil
            row:Show()
        end

        local function groupEntries(entries)
            local result = { {}, {}, {}, {} }
            for index = #entries, 1, -1 do
                local entry = entries[index]
                local group = (entry.state == "variable" or (entry.corrected or 0) > 0) and 1
                    or (entry.state == "confirmed" or (entry.verified or 0) > 0) and 2
                    or (entry.state == "new" or entry.state == "pending") and 3 or 4
                table.insert(result[group], entry)
            end
            return result
        end

        local function setHeaderExpanded(header, expanded)
            header.arrow:SetTexture(expanded and [[Interface\Buttons\UI-MinusButton-Up]]
                or [[Interface\Buttons\UI-PlusButton-Up]])
            ns.Skin.SetState(header.arrow, expanded and "expanded" or "collapsed")
        end

        local function makeHeader(index, group)
            local header = CreateFrame("Button", nil, body)
            header:SetHeight(31)
            local bg = header:CreateTexture(nil, "BACKGROUND")
            bg:SetAllPoints()
            bg:SetColorTexture(0.18, 0.21, 0.26, 0.94)
            local hover = header:CreateTexture(nil, "HIGHLIGHT")
            hover:SetAllPoints()
            hover:SetColorTexture(group[2], group[3], group[4], 0.15)
            header.arrow = header:CreateTexture(nil, "ARTWORK")
            header.arrow:SetSize(14, 14)
            header.arrow:SetPoint("LEFT", header, "LEFT", 9, 0)
            ns.Skin.Register(header.arrow, "chevron")
            local label = createLabel(header, group[1], "WoWraVoxFontNormal")
            label:SetPoint("LEFT", header, "LEFT", 29, 0)
            label:SetTextColor(group[2], group[3], group[4])
            header.count = createLabel(header, "", "WoWraVoxFontHighlightSmall")
            header.count:SetPoint("RIGHT", header, "RIGHT", -10, 0)
            header.clip = CreateFrame("Frame", nil, body)
            header.clip:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -2)
            header.clip:SetPoint("TOPRIGHT", header, "BOTTOMRIGHT", 0, -2)
            if header.clip.SetClipsChildren then header.clip:SetClipsChildren(true) end
            header.rows, header.reveal = {}, 0
            header:SetScript("OnClick", function()
                panelState.open[index] = not panelState.open[index]
                animateSections()
            end)
            return header
        end

        local function reflow()
            local y = 0
            for _, index in ipairs(order) do
                local header = headers[index]
                if header and header:IsShown() then
                    header.offset = y
                    header:ClearAllPoints()
                    header:SetPoint("TOPLEFT", body, "TOPLEFT", 0, -y)
                    header:SetPoint("TOPRIGHT", body, "TOPRIGHT", 0, -y)
                    header.clip:SetHeight(math.max(1, header.reveal))
                    header.clip:SetShown(header.reveal > 0)
                    local fullHeight = #grouped[index] * rowStride
                    header.clip:SetAlpha(fullHeight > 0 and math.min(1, header.reveal / fullHeight * 2) or 0)
                    y = y + header:GetHeight() + 8 + header.reveal
                end
            end
            body:SetHeight(math.max(36, y))
            if scroll.UpdateScrollChildRect then scroll:UpdateScrollChildRect() end
            return math.max(0, body:GetHeight() - scroll:GetHeight())
        end

        local function placeControls()
            body:SetWidth(window:GetWidth() - 50)
            density:SetText(L(compact and "Detailed view" or "Compact view"))
            sessionTime:ClearAllPoints()
            sessionTime:SetPoint("TOPLEFT", window, "TOPLEFT", 17, compact and -115 or -121)
            statsDetail:ClearAllPoints()
            statsDetail:SetPoint("TOPLEFT", window, "TOPLEFT", 17, compact and -171 or -199)
            statsDetail:SetPoint("TOPRIGHT", window, "TOPRIGHT", -17, compact and -171 or -199)
            ns.Layout.placeDropdown(sort, window, 16, compact and -198 or -232, 155)
            collapseAll:ClearAllPoints()
            collapseAll:SetPoint("TOPRIGHT", window, "TOPRIGHT", -16, compact and -201 or -235)
            scroll:ClearAllPoints()
            scroll:SetPoint("TOPLEFT", window, "TOPLEFT", 16, compact and -236 or -272)
            scroll:SetPoint("BOTTOMRIGHT", window, "BOTTOMRIGHT", -34, 26)
            local tabWidth = math.floor((window:GetWidth() - 40) / 2)
            for index, button in ipairs(tabs) do
                button:ClearAllPoints()
                button:SetPoint("TOPLEFT", window, "TOPLEFT", 16 + (index - 1) * (tabWidth + 8), compact and -82 or -88)
                button:SetWidth(tabWidth)
            end
        end

        syncSections = function(resetScroll)
            window:SetScript("OnUpdate", nil)
            order = { 1, 2, 3, 4 }
            if sortMode == "count" then
                table.sort(order, function(a, b)
                    if #grouped[a] == #grouped[b] then return a < b end
                    return #grouped[a] > #grouped[b]
                end)
            elseif sortMode == "name" then
                table.sort(order, function(a, b) return L(groups[a][5]):lower() < L(groups[b][5]):lower() end)
            end

            rowStride = compact and 30 or 49
            local cardWidth = math.floor((window:GetWidth() - 56) / #cards)
            local inlineCards = compact and cardWidth >= 124
            for position, index in ipairs(order) do
                local group, card = groups[index], cards[index]
                local entriesInGroup = grouped[index]
                card.frame:ClearAllPoints()
                card.frame:SetPoint("TOPLEFT", window, "TOPLEFT", 16 + (position - 1) * (cardWidth + 8), compact and -132 or -144)
                card.frame:SetWidth(cardWidth)
                card.frame:SetHeight(compact and (inlineCards and 27 or 33) or 48)
                card.frame:SetEnabled(#entriesInGroup > 0)
                card.frame:SetAlpha(#entriesInGroup > 0 and 1 or 0.45)
                card.number:SetText(tostring(#entriesInGroup))
                card.number:ClearAllPoints()
                card.label:ClearAllPoints()
                card.label:SetText(L(compact and index == 3 and "New" or group[5]))
                if inlineCards then
                    card.number:SetPoint("RIGHT", card.frame, "RIGHT", -8, 0)
                    card.label:SetPoint("LEFT", card.frame, "LEFT", 8, 0)
                    card.label:SetPoint("RIGHT", card.number, "LEFT", -6, 0)
                else
                    card.number:SetPoint("TOPLEFT", card.frame, "TOPLEFT", 8, compact and -2 or -6)
                    card.label:SetPoint("TOPLEFT", card.frame, "TOPLEFT", 8, compact and -18 or -27)
                    card.label:SetPoint("TOPRIGHT", card.frame, "TOPRIGHT", -5, compact and -18 or -27)
                end
                if #entriesInGroup > 0 then
                    local header = headers[index] or makeHeader(index, group)
                    headers[index] = header
                    header:SetHeight(compact and 25 or 31)
                    setHeaderExpanded(header, panelState.open[index])
                    header.count:SetText(tostring(#entriesInGroup))
                    header:Show()
                    header.reveal = panelState.open[index] and #entriesInGroup * rowStride or 0
                    for rowIndex, entry in ipairs(entriesInGroup) do
                        local row = header.rows[rowIndex] or makeRow(header.clip)
                        header.rows[rowIndex] = row
                        local y = -(rowIndex - 1) * rowStride
                        row:ClearAllPoints()
                        row:SetPoint("TOPLEFT", header.clip, "TOPLEFT", 0, y)
                        row:SetPoint("TOPRIGHT", header.clip, "TOPRIGHT", 0, y)
                        populateRow(row, entry, group, index)
                    end
                    for rowIndex = #entriesInGroup + 1, #header.rows do header.rows[rowIndex]:Hide() end
                elseif headers[index] then
                    headers[index]:Hide()
                    headers[index].clip:Hide()
                end
            end
            local scrollLimit = reflow()
            scroll:SetVerticalScroll(resetScroll and 0 or math.min(scroll:GetVerticalScroll(), scrollLimit))
        end

        animateSections = function(jumpIndex)
            local startScroll = scroll:GetVerticalScroll()
            local elapsed = 0
            for index, header in pairs(headers) do
                if header:IsShown() then
                    header.from = header.reveal
                    header.target = panelState.open[index] and #grouped[index] * rowStride or 0
                    setHeaderExpanded(header, panelState.open[index])
                end
            end
            local function tick(_, dt)
                elapsed = elapsed + dt
                local progress = math.min(1, elapsed / 0.22)
                local easing = progress * progress * (3 - 2 * progress)
                for _, header in pairs(headers) do
                    if header:IsShown() then
                        header.reveal = header.from + (header.target - header.from) * easing
                    end
                end
                local limit = reflow()
                local target = math.min(jumpIndex and headers[jumpIndex].offset or scroll:GetVerticalScroll(), limit)
                scroll:SetVerticalScroll(jumpIndex and math.min(limit, startScroll + (target - startScroll) * easing) or target)
                if progress == 1 then window:SetScript("OnUpdate", nil) end
            end
            local _, firstHeader = next(headers)
            if firstHeader and firstHeader.clip.SetClipsChildren then
                window:SetScript("OnUpdate", tick)
            else
                tick(window, 0.22)
            end
        end

        for index, card in ipairs(cards) do
            card.frame:SetScript("OnClick", function()
                panelState.open[index] = true
                animateSections(index)
            end)
        end

        local function updateOverview(resetScroll)
            local mode = ns.SpellTiming.GetLearningMode() or "off"
            checkpoint:SetChecked(mode == "checkpoint")
            checkpoint:SetEnabled(mode ~= "off")
            status:SetText(L(stateLabel[ns.SpellTiming.GetLearningState()]))
            local current, last = ns.SpellTiming.GetSessionStats()
            local session = selectedSession == 1 and current or last
            local startedAt = session and tonumber(session.startedAt)
            sessionTime:SetText(startedAt and startedAt > 0 and type(date) == "function"
                and date("%Y-%m-%d  %H:%M", startedAt) or "")
            for index, button in ipairs(tabs) do button.selection:SetShown(index == selectedSession) end
            local counts = session and session.counts or {}
            statsDetail:SetText(session and (L("%d new · %d confirmed · %d corrected"):format(
                counts.new or 0, counts.confirmed or 0, counts.corrected or 0) .. "\n" ..
                L("%d fallback uses · %d estimates verified · %d variable timings"):format(
                    counts.fallbackUses or 0, counts.verified or 0, counts.variable or 0)) or "")
            local entries = session and session.entries or {}
            grouped = groupEntries(entries)
            panelState = sessionPanels[selectedSession]
            local sessionID = session and session.id
            if not panelState or panelState.id ~= sessionID then
                panelState = { id = sessionID, open = {} }
                sessionPanels[selectedSession] = panelState
            end
            expandAll:SetEnabled(#entries > 0)
            collapseAll:SetEnabled(#entries > 0)
            empty:SetText(L(session and "No learning activity yet." or "No previous learning data."))
            empty:SetShown(#entries == 0)
            syncSections(resetScroll)
        end
        for index, button in ipairs(tabs) do
            button:SetScript("OnClick", function()
                if selectedSession == index then return end
                selectedSession = index
                updateOverview(true)
            end)
        end
        checkpoint:SetScript("OnClick", function(self)
            ns.SpellTiming.SetLearningMode(self:GetChecked() and "checkpoint" or "on")
            updateOverview()
        end)
        refresh:SetScript("OnClick", function() updateOverview(false) end)
        density:SetScript("OnClick", function()
            compact = not compact
            preferences.compact = compact
            placeControls()
            syncSections(false)
        end)
        window:SetScript("OnSizeChanged", function()
            if not panelState then return end
            placeControls()
            syncSections(false)
        end)
        window:SetScript("OnShow", function()
            local scale = window:GetEffectiveScale() / UIParent:GetEffectiveScale()
            local maxWidth = (UIParent:GetWidth() - 24) / scale
            local maxHeight = (UIParent:GetHeight() - 24) / scale
            local minWidth, minHeight = math.min(430, maxWidth), math.min(330, maxHeight)
            if window.SetResizeBounds then
                window:SetResizeBounds(minWidth, minHeight, maxWidth, maxHeight)
            elseif window.SetMinResize and window.SetMaxResize then
                window:SetMinResize(minWidth, minHeight)
                window:SetMaxResize(maxWidth, maxHeight)
            end
            window:SetSize(math.max(minWidth, math.min(tonumber(preferences.width) or 740, maxWidth)),
                math.max(minHeight, math.min(tonumber(preferences.height) or 540, maxHeight)))
            placeControls()
            updateOverview(true)
        end)
        window:SetScript("OnHide", function()
            window:SetScript("OnUpdate", nil)
            finishResize()
            window:StopMovingOrSizing()
        end)
        return window
    end

    function ns.ToggleLearningOverview()
        overview = overview or buildOverview()
        if overview:IsShown() then
            overview:Hide()
        else
            if settingsPanel then settingsPanel:Hide() end
            overview:Show()
        end
    end

    function ns.HideLearningOverview()
        if overview then overview:Hide() end
    end
end

function ns.createSettingsPanel()
    settingsPanel = CreateFrame("Frame", nil, optionsFrame, "BackdropTemplate")
    settingsPanel:SetPoint("TOPRIGHT", optionsFrame.settingsButton, "BOTTOMRIGHT", 0, -5)
    settingsPanel:SetSize(math.min(611, math.max(320, UIParent:GetWidth() - 24)), math.min(232, math.max(220, UIParent:GetHeight() - 24)))
    settingsPanel:SetFrameStrata("DIALOG")
    settingsPanel:SetFrameLevel(optionsFrame:GetFrameLevel() + 100)
    settingsPanel:SetClampedToScreen(true)
    stylePanel(settingsPanel, 0.19, 0.19, 0.18)
    local title = createLabel(settingsPanel, "DISPLAY OPTIONS", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", ns.Layout.PAD, -16)
    title:SetTextColor(1, 0.82, 0.2)
    local titleRule = settingsPanel:CreateTexture(nil, "ARTWORK")
    titleRule:SetTexture("Interface\\Buttons\\WHITE8X8")
    titleRule:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", ns.Layout.PAD, -43)
    titleRule:SetPoint("TOPRIGHT", settingsPanel, "TOPRIGHT", ns.Layout.RIGHT, -43)
    titleRule:SetHeight(1)
    titleRule:SetColorTexture(0.72, 0.55, 0.22, 0.9)
    ns.skinDivider(titleRule)
    local definitions = {
        { key = "tooltipIDs", text = "IDs in game tooltips", help = "Shows spell IDs for auras and spells, plus item and available effect IDs for items." },
        { key = "estimatedAuraWarnings", text = "Estimated aura warnings", help = "Track auras in Blizzard's Cooldown Manager (Essential Cooldowns) to expose Blizzard timing data. Learned durations are estimates and serve as fallback." },
        { key = "duckGameSounds", text = "Lower game sounds while speaking", help = "Lowers effects, ambience and music while an announcement is spoken. Off by default." },
    }
    local displayChecks = {}
    for index, definition in ipairs(definitions) do
        local check = CreateFrame("CheckButton", nil, settingsPanel, "UICheckButtonTemplate")
        check:SetSize(30, 30)
        check:SetChecked(WoWraVoxDB.settings[definition.key])
        local label = createLabel(settingsPanel, definition.text, "WoWraVoxFontHighlightSmall")
        label:SetPoint("LEFT", check, "RIGHT", 8, 0)
        check.label = label
        check:SetScript("OnClick", function(self)
            local checked = self:GetChecked()
            local enabled = ns.isChecked(checked)
            WoWraVoxDB.settings[definition.key] = enabled
            if definition.key == "estimatedAuraWarnings" then
                syncAllAuras(false)
                if ns._Aura.refreshMarkerSchedules then ns._Aura.refreshMarkerSchedules() end
            end
        end)
        addHelpTooltip(check, definition.text, definition.help)
        settingsPanel[definition.key] = check
        displayChecks[index] = check
    end

    -- Amount of the lowering for "Lower game sounds while speaking": percent of the current volumes, steps of 5.
    do
        local duckLabel = createLabel(settingsPanel, "Lowered by", "WoWraVoxFontHighlightSmall")
        local duckValue = createLabel(settingsPanel, "50%", "WoWraVoxFontHighlightSmall")
        local duckSlider = makeVolumeSlider(settingsPanel, "TOPLEFT", settingsPanel, 0, 0, function(value)
            WoWraVoxDB.settings.duckPercent = value
            duckValue:SetText(tostring(value) .. "%")
        end, 5, 90, 5, 110, "", "")
        duckValue:SetPoint("LEFT", duckSlider, "RIGHT", 8, 0)
        local duckCurrent = tonumber(WoWraVoxDB.settings.duckPercent) or 50
        duckSlider:SetValue(duckCurrent)
        duckValue:SetText(tostring(duckCurrent) .. "%")
        settingsPanel.duckLabel, settingsPanel.duckSlider = duckLabel, duckSlider -- placed by layoutProfileControls
        addHelpTooltip(duckSlider, "Lowered by", "How far they are lowered, in % of the current volume.")

        -- Timing of the lowering before the announcement: -0.20 .. 0 s in steps of 0.05 (the slider works in 1/100 s).
        local leadLabel = createLabel(settingsPanel, "Timing", "WoWraVoxFontHighlightSmall")
        local leadValue = createLabel(settingsPanel, "0.00 s", "WoWraVoxFontHighlightSmall")
        local leadSlider = makeVolumeSlider(settingsPanel, "TOPLEFT", settingsPanel, 0, 0, function(value)
            WoWraVoxDB.settings.duckLead = value / 100
            leadValue:SetText(value == 0 and "0.00 s" or string.format("%.2f s", value / 100))
        end, -20, 0, 5, 110, "", "")
        leadValue:SetPoint("LEFT", leadSlider, "RIGHT", 8, 0)
        local leadCurrent = math.floor((tonumber(WoWraVoxDB.settings.duckLead) or 0) * 100 + 0.5)
        leadSlider:SetValue(leadCurrent)
        leadValue:SetText(leadCurrent == 0 and "0.00 s" or string.format("%.2f s", leadCurrent / 100))
        settingsPanel.leadLabel, settingsPanel.leadSlider = leadLabel, leadSlider -- placed by layoutProfileControls
        addHelpTooltip(leadSlider, "Timing", "Lowers the game sounds this many seconds before the announcement. 0: at the same moment.")
    end

    -- Window scale (shrinks or enlarges the whole window; applied when the slider is released).
    do
        local panelWidth = settingsPanel:GetWidth()
        local scaleX = math.min(330, math.max(ns.Layout.ROW_X, panelWidth - 270))
        local scaleLabel = createLabel(settingsPanel, "Window scale", "WoWraVoxFontHighlightSmall")
        scaleLabel:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", scaleX, -61)
        local scaleValue = createLabel(settingsPanel, "100%", "WoWraVoxFontHighlightSmall")
        local pending
        local slider = makeVolumeSlider(settingsPanel, "TOPLEFT", settingsPanel, scaleX + 96, -62, function(value)
            pending = value
            scaleValue:SetText(tostring(value) .. "%")
        end, 70, 130, 5, 110, "", "")
        scaleValue:SetPoint("LEFT", slider, "RIGHT", 8, 0)
        settingsPanel.scaleLabel, settingsPanel.scaleSlider = scaleLabel, slider -- placed by layoutProfileControls
        local current = math.floor((tonumber(WoWraVoxProfilesDB and WoWraVoxProfilesDB.uiScale) or 1) * 100 + 0.5)
        slider:SetValue(current)
        scaleValue:SetText(tostring(current) .. "%")
        slider:HookScript("OnMouseUp", function()
            if pending and type(WoWraVoxProfilesDB) == "table" then
                WoWraVoxProfilesDB.uiScale = pending / 100
                pending = nil
                ns.applyWindowScale()
            end
        end)
        addHelpTooltip(slider, "Window scale", "Makes the whole window smaller or larger (70 to 130 %). It never grows beyond what fits on your screen. Applied when you release the slider.")
    end

    local profileList = {}
    local function profileDropdown(width, choices, onSelect)
        local dropdown = CreateFrame("Frame", nil, settingsPanel, "UIDropDownMenuTemplate")
        ns.Layout.setDropdownWidth(dropdown, width)
        local function initialize(menu, level)
            for _, choice in ipairs(choices) do
                local selected = choice
                local info = UIDropDownMenu_CreateInfo()
                info.text = selected.text or L(selected.key)
                info.value = selected.value
                info.checked = dropdown.profileValue == selected.value
                info.func = function()
                    dropdown.profileValue = selected.value
                    onSelect(selected.value)
                    UIDropDownMenu_SetSelectedValue(dropdown, selected.value)
                    UIDropDownMenu_SetText(dropdown, selected.text or L(selected.key))
                    CloseDropDownMenus()
                end
                UIDropDownMenu_AddButton(info, level)
            end
        end
        UIDropDownMenu_Initialize(dropdown, initialize)
        dropdown.SetProfileValue = function(value, text)
            dropdown.profileValue = value
            UIDropDownMenu_SetSelectedValue(dropdown, value)
            UIDropDownMenu_SetText(dropdown, text or L("No profiles"))
            UIDropDownMenu_Initialize(dropdown, initialize)
        end
        ns.Skin.Register(dropdown, "dropdown")
        return dropdown
    end

    -- Interface skin row (between the display checkboxes and PROFILES).
    local skinChoices = {}
    for index, name in ipairs(ns.Skin.Names()) do
        skinChoices[index] = { value = name, key = ns.SKIN_LABELS[name] or name }
    end
    local skinLabel = createLabel(settingsPanel, "Interface skin", "WoWraVoxFontNormalSmall")
    local skinStatus = createLabel(settingsPanel, "Skin changes after /reload.", "WoWraVoxFontHighlightSmall")
    skinStatus:SetJustifyH("LEFT")
    skinStatus:SetWordWrap(false)
    local skinDropdown = profileDropdown(112, skinChoices, function(name) ns.Skin.Set(name) end)
    local skinReload = CreateFrame("Button", nil, settingsPanel, "UIPanelButtonTemplate")
    skinReload:SetSize(100, 26)
    skinReload:SetText(L("Reload UI"))
    skinReload:SetScript("OnClick", function()
        if not ns.reloadUI() then setStatus("Reload is blocked in combat.", true) end
    end)
    local function refreshSkinChoice()
        local chosen = ns.skinChosen()
        skinDropdown.SetProfileValue(chosen, L(ns.SKIN_LABELS[chosen] or chosen))
    end
    refreshSkinChoice()

    local profileHeading = makeSectionLabel(settingsPanel, "PROFILES", ns.Layout.PAD, -104)
    local profileRule = settingsPanel:CreateTexture(nil, "ARTWORK")
    profileRule:SetTexture("Interface\\Buttons\\WHITE8X8")
    profileRule:SetHeight(1)
    profileRule:SetColorTexture(0.72, 0.55, 0.22, 0.9)
    ns.skinDivider(profileRule)
    local characterProfileLabel = createLabel(settingsPanel, "Profile", "WoWraVoxFontNormalSmall")
    characterProfileLabel:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", ns.Layout.PAD, -132)
    local characterProfileDropdown = profileDropdown(330, profileList, function(profileID)
        if ns.Profiles.AssignCharacterProfile(profileID) then
            if settingsPanel.RefreshProfileControls then settingsPanel.RefreshProfileControls() end
        end
    end)

    local profileNameLabel = createLabel(settingsPanel, "Profile name", "WoWraVoxFontNormalSmall")
    profileNameLabel:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", ns.Layout.PAD, -177)
    local copyProfileName = createEditBox(settingsPanel, 246, 30)
    local newProfileButton = CreateFrame("Button", nil, settingsPanel, "UIPanelButtonTemplate")
    newProfileButton:SetSize(92, 30)
    newProfileButton:SetText(L("New"))
    local copyProfileButton = CreateFrame("Button", nil, settingsPanel, "UIPanelButtonTemplate")
    copyProfileButton:SetSize(88, 30)
    copyProfileButton:SetText(L("Copy"))

    local diagnosticsToggle = CreateFrame("Button", nil, settingsPanel, "UIPanelButtonTemplate")
    diagnosticsToggle:SetSize(190, 26)
    local diagnosticsControls = CreateFrame("Frame", nil, settingsPanel)
    local learningCheck = CreateFrame("CheckButton", nil, settingsPanel, "UICheckButtonTemplate")
    learningCheck:SetSize(28, 28)
    learningCheck:SetScript("OnClick", function(self)
        ns.SpellTiming.SetLearningMode(self:GetChecked() and "on" or "off")
    end)
    local learningLabel = createLabel(settingsPanel, "Self-Improvement", "WoWraVoxFontHighlightSmall")
    learningLabel:SetPoint("LEFT", learningCheck, "RIGHT", 4, 0)
    addHelpTooltip(learningCheck, "Self-Improvement",
        "Learns spell timings locally and uses confirmed timings when live data is unavailable.")
    ns.Skin.Register(learningCheck, "checkbox")
    local debugCheck = CreateFrame("CheckButton", nil, diagnosticsControls, "UICheckButtonTemplate")
    debugCheck:SetSize(28, 28)
    local debugLabel = createLabel(diagnosticsControls, L("Debug logging"), "WoWraVoxFontHighlightSmall")
    debugLabel:SetPoint("LEFT", debugCheck, "RIGHT", 4, 0)
    local testTTSButton = CreateFrame("Button", nil, diagnosticsControls, "UIPanelButtonTemplate")
    testTTSButton:SetSize(88, 24)
    testTTSButton:SetText(L("Test TTS"))
    local showLogButton = CreateFrame("Button", nil, diagnosticsControls, "UIPanelButtonTemplate")
    showLogButton:SetSize(88, 24)
    showLogButton:SetText(L("Show log"))
    local diagnosticsStatus = createLabel(diagnosticsControls, "", "WoWraVoxFontHighlightSmall")
    diagnosticsStatus:SetJustifyH("LEFT")
    diagnosticsStatus:SetWordWrap(true)

    local function refreshDiagnosticsStatus(status)
        status = status or (ns.AuraSoundFallback and ns.AuraSoundFallback.GetStatus()) or {}
        debugCheck:SetChecked(ns.SkillTracking.debugEnabled == true)
        if not status.available then
            diagnosticsStatus:SetText(L("Native aura sound API unavailable."))
        elseif status.queued then
            diagnosticsStatus:SetText(L("Sound changes pending until WoW restrictions end."))
        else
            diagnosticsStatus:SetText(string.format(L("Aura sounds: %d/%d registered, %d refused."),
                tonumber(status.registered) or 0, tonumber(status.wanted) or 0, tonumber(status.refused) or 0))
        end
    end
    debugCheck:SetChecked(ns.SkillTracking.debugEnabled == true)
    debugCheck:SetScript("OnClick", function(self)
        ns.SkillTracking.SetDebugEnabled(self:GetChecked() == true or self:GetChecked() == 1)
    end)
    testTTSButton:SetScript("OnClick", function()
        if selectedAuraRule and playTTS(selectedAuraRule.voiceID, L("WoWraVox combat voice test."), selectedAuraRule.volume, selectedAuraRule.speechSpeed) then
            diagnosticsStatus:SetText(L("TTS test sent."))
        else
            diagnosticsStatus:SetText(L("Select an aura rule with a voice before testing TTS."))
        end
    end)
    showLogButton:SetScript("OnClick", function() ns.SkillTracking.ShowDebug() end)
    addHelpTooltip(debugCheck, L("Debug logging"), L("Keep a rolling log across sessions until turned off. Use /wvdebug show to view it."))

    local function layoutProfileControls()
        local left = 132
        local rowWidth = math.max(150, settingsPanel:GetWidth() - left - 31)
        local stackedChecks = settingsPanel:GetWidth() < 520
        -- Rows of 37 px: wide panel = checks 1 + 2 on row 1, check 3 + window scale on row 2, lowering amount on row 3;
        -- narrow (stacked) panel = one control per row (check 1, 2, 3, amount, window scale). The window scale no longer
        -- shares a row with check 2.
        local addedRows = stackedChecks and 148 or 74 -- rows added on top of the original (check 1 [+ 2 stacked]) layout
        local skinShift = 40 + addedRows -- the Interface skin row plus those added rows
        local sectionShift = (stackedChecks and 37 or 0) + skinShift
        for index, check in ipairs(displayChecks) do
            check:ClearAllPoints()
            local x = (index == 1 or index == 3 or stackedChecks) and ns.Layout.ROW_X or 340
            local y = -54 - (index == 2 and stackedChecks and 37 or 0) - (index == 3 and (stackedChecks and 74 or 37) or 0)
            check:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", x, y)
        end
        -- Label + slider pairs (label baseline = check row + 7 px; the slider sits 96 px right of its label).
        local function placePair(label, slider, x, y)
            label:ClearAllPoints()
            label:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", x, y)
            slider:ClearAllPoints()
            slider:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", x + 96, y - 1)
        end
        if settingsPanel.duckLabel and settingsPanel.duckSlider then
            -- under the "Lower game sounds" check, indented by the check's width
            placePair(settingsPanel.duckLabel, settingsPanel.duckSlider, ns.Layout.ROW_X + 34,
                -61 - (stackedChecks and 111 or 74))
        end
        if settingsPanel.leadLabel and settingsPanel.leadSlider then
            -- wide: right of the amount slider (row 3); narrow: its own row
            placePair(settingsPanel.leadLabel, settingsPanel.leadSlider,
                stackedChecks and (ns.Layout.ROW_X + 34) or 340, -61 - (stackedChecks and 148 or 74))
        end
        if settingsPanel.scaleLabel and settingsPanel.scaleSlider then
            -- wide: right of check 3 (row 2); narrow: its own last row
            placePair(settingsPanel.scaleLabel, settingsPanel.scaleSlider, stackedChecks and ns.Layout.ROW_X or 340,
                -61 - (stackedChecks and 185 or 37))
        end
        -- Absolute y from the top, fixed at the collapsed panel height: a LEFT/RIGHT anchor is
        -- vertically centered and would drift when the diagnostics expander changes the height.
        local baseHeight = math.min((stackedChecks and 272 or (rowWidth >= 446 and 232 or 260)) + 36,
            math.max(220, UIParent:GetHeight() - 24))
        local collapsedHeight = baseHeight + skinShift + 38
        local ruleY = -(baseHeight / 2 + 95 + sectionShift) + 0.5
        local skinY = -96 - addedRows - (sectionShift - skinShift)
        skinLabel:ClearAllPoints()
        skinLabel:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", ns.Layout.PAD, skinY)
        skinDropdown:ClearAllPoints()
        skinDropdown:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", left - ns.Layout.EDITBOX_INSET - ns.Layout.DD_INSET_L, skinY + 3)
        skinReload:ClearAllPoints()
        skinReload:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", left + 142, skinY)
        skinStatus:ClearAllPoints()
        skinStatus:SetPoint("LEFT", skinReload, "RIGHT", 10, 0)
        skinStatus:SetPoint("RIGHT", settingsPanel, "RIGHT", ns.Layout.RIGHT, 0)
        skinStatus:SetShown(rowWidth >= 446)
        profileRule:ClearAllPoints()
        profileRule:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", ns.Layout.PAD, ruleY)
        profileRule:SetPoint("TOPRIGHT", settingsPanel, "TOPRIGHT", ns.Layout.RIGHT, ruleY)
        profileHeading:ClearAllPoints()
        profileHeading:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", ns.Layout.PAD, -104 - sectionShift)
        characterProfileLabel:ClearAllPoints()
        characterProfileLabel:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", ns.Layout.PAD, -132 - sectionShift)
        characterProfileDropdown:ClearAllPoints()
        characterProfileDropdown:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", left - ns.Layout.EDITBOX_INSET - ns.Layout.DD_INSET_L, -129 - sectionShift)
        ns.Layout.setDropdownWidth(characterProfileDropdown, math.min(429, rowWidth - 17))
        profileNameLabel:ClearAllPoints()
        profileNameLabel:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", ns.Layout.PAD, -177 - sectionShift)
        copyProfileName:ClearAllPoints()
        copyProfileName:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", left, -173 - sectionShift)
        newProfileButton:ClearAllPoints()
        copyProfileButton:ClearAllPoints()
        if rowWidth >= 446 then
            copyProfileName:SetWidth(246)
            newProfileButton:SetPoint("LEFT", copyProfileName, "RIGHT", 12, 0)
            copyProfileButton:SetPoint("LEFT", newProfileButton, "RIGHT", 10, 0)
        else
            copyProfileName:SetWidth(rowWidth)
            newProfileButton:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", left, -201 - sectionShift)
            copyProfileButton:SetPoint("TOPRIGHT", settingsPanel, "TOPRIGHT", ns.Layout.RIGHT, -201 - sectionShift)
        end
        learningCheck:ClearAllPoints()
        learningCheck:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", ns.Layout.PAD, -230 - sectionShift)
        diagnosticsToggle:ClearAllPoints()
        diagnosticsToggle:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", ns.Layout.PAD, -273 - sectionShift)
        diagnosticsToggle:SetText(L(settingsPanel.diagnosticsExpanded and "Hide diagnostics" or "Combat diagnostics"))
        diagnosticsControls:ClearAllPoints()
        diagnosticsControls:SetPoint("TOPLEFT", settingsPanel, "TOPLEFT", ns.Layout.PAD, -305 - sectionShift)
        local diagnosticsWidth = math.max(180, settingsPanel:GetWidth() - 64)
        diagnosticsControls:SetWidth(diagnosticsWidth)
        debugCheck:ClearAllPoints()
        testTTSButton:ClearAllPoints()
        showLogButton:ClearAllPoints()
        diagnosticsStatus:ClearAllPoints()
        debugCheck:SetPoint("TOPLEFT", diagnosticsControls, "TOPLEFT", 0, 0)
        testTTSButton:SetPoint("TOPLEFT", diagnosticsControls, "TOPLEFT", 0, -34)
        showLogButton:SetPoint("LEFT", testTTSButton, "RIGHT", 4, 0)
        diagnosticsStatus:SetPoint("TOPLEFT", diagnosticsControls, "TOPLEFT", 0, -66)
        diagnosticsStatus:SetWidth(diagnosticsWidth)
        diagnosticsControls:SetHeight(96)
        diagnosticsControls:SetShown(settingsPanel.diagnosticsExpanded == true)
        local wantedHeight = collapsedHeight
        if settingsPanel.diagnosticsExpanded then wantedHeight = wantedHeight + diagnosticsControls:GetHeight() + 40 end
        wantedHeight = math.min(wantedHeight, math.max(220, UIParent:GetHeight() - 24))
        if math.abs(settingsPanel:GetHeight() - wantedHeight) > 1 then
            settingsPanel:SetHeight(wantedHeight)
        end
    end
    diagnosticsToggle:SetScript("OnClick", function()
        settingsPanel.diagnosticsExpanded = not settingsPanel.diagnosticsExpanded
        layoutProfileControls()
        refreshDiagnosticsStatus()
    end)
    layoutProfileControls()
    settingsPanel:HookScript("OnSizeChanged", layoutProfileControls)
    if ns.AuraSoundFallback then ns.AuraSoundFallback.SetStatusCallback(refreshDiagnosticsStatus) end

    local function showProfileResult(profileID, reason, successText, failedText)
        if profileID then
            copyProfileName:SetText("")
            if settingsPanel.RefreshProfileControls then settingsPanel.RefreshProfileControls() end
            setStatus(successText)
        elseif reason == "empty" then
            setStatus("Enter a profile name.", true)
        elseif reason == "duplicate" then
            setStatus("A profile with this name already exists.", true)
        else
            setStatus(failedText, true)
        end
    end
    newProfileButton:SetScript("OnClick", function()
        local profileID, reason = ns.Profiles.CreateCharacterProfile(copyProfileName:GetText())
        showProfileResult(profileID, reason, "Profile created.", "Profile could not be created.")
    end)
    copyProfileButton:SetScript("OnClick", function()
        local profileID, reason = ns.Profiles.CopyProfile(copyProfileName:GetText())
        showProfileResult(profileID, reason, "Profile copied.", "Profile could not be copied.")
    end)

    settingsPanel.RefreshProfileControls = function()
        local mode = ns.SpellTiming.GetLearningMode() or "off"
        learningCheck:SetChecked(mode ~= "off")
        local profiles = ns.Profiles.GetProfiles()
        wipe(profileList)
        for _, profile in ipairs(profiles) do
            table.insert(profileList, { value = profile.id, text = profile.name })
        end
        local characterProfileID = ns.Profiles.GetCharacterProfileID()
        characterProfileDropdown.SetProfileValue(characterProfileID,
            ns.Profiles.GetProfileName(characterProfileID) or L("No profiles"))
        debugCheck:SetChecked(ns.SkillTracking.debugEnabled == true)
        refreshSkinChoice()
        refreshDiagnosticsStatus()
    end
    settingsPanel.RefreshProfileControls()
    addHelpTooltip(characterProfileDropdown, "Profile", "Choose the profile used by this character.")
    addHelpTooltip(newProfileButton, "New profile", "Create a profile with the three starter rules.")
    addHelpTooltip(copyProfileButton, "Copy profile", "Copy the selected profile for this character.")
    addHelpTooltip(diagnosticsToggle, L("Combat diagnostics"), L("Debug logging, a test announcement and the log window."))
    addHelpTooltip(skinDropdown, "Interface skin", "Choose the look of the WoWraVox window. The change applies after /reload.")
    for _, button in ipairs({ skinReload, newProfileButton, copyProfileButton, diagnosticsToggle, testTTSButton, showLogButton }) do
        ns.Skin.Register(button, "button")
    end
    ns.Skin.Register(debugCheck, "checkbox")
    for _, check in ipairs(displayChecks) do ns.Skin.Register(check, "checkbox") end
    settingsPanel:Hide()
end

ns.Layout.layoutOptionsColumns = function()
    if not (optionsFrame and listPanel and detailPanel) then return end
    local editorScrollOffset = editorScroll and editorScroll:GetVerticalScroll() or 0
    local listWidth = 362
    listPanel:SetWidth(listWidth)
    detailPanel:ClearAllPoints()
    detailPanel:SetPoint("TOPLEFT", optionsFrame, "TOPLEFT", ns.Layout.MARGIN + listWidth + ns.Layout.MARGIN, -64)
    detailPanel:SetPoint("BOTTOMRIGHT", optionsFrame, "BOTTOMRIGHT", -ns.Layout.MARGIN, ns.Layout.MARGIN + ns.Layout.statusHeight)
    editorScroll:ClearAllPoints()
    editorScroll:SetPoint("TOPLEFT", detailPanel, "TOPLEFT", 0, -2)
    editorScroll:SetPoint("BOTTOMRIGHT", detailPanel, "BOTTOMRIGHT", -8, 0)
    if statusText then
        statusText:ClearAllPoints()
        statusText:SetPoint("TOPLEFT", detailPanel, "BOTTOMLEFT", 0, -4)
        statusText:SetPoint("TOPRIGHT", detailPanel, "BOTTOMRIGHT", -8, -4)
        statusText:SetHeight(ns.Layout.statusHeight - 4)
        statusText:SetJustifyV("MIDDLE")
        statusText:SetWordWrap(true)
    end
    if listScroll then
        listChild:SetWidth(math.max(1, listScroll:GetWidth()))
        ns.Layout.requestRefreshList()
    end
    ns.Layout.clampEditorScroll(editorScrollOffset)
end

-- Applies a changed window scale: new scale, new size limits (the screen is measured in window units), size
-- clamped to them, top-left corner kept where it was on the screen.
function ns.applyWindowScale()
    if not optionsFrame then return end
    local oldScale = optionsFrame:GetScale()
    local left, top = optionsFrame:GetLeft(), optionsFrame:GetTop()
    local scale = ns.Layout.getWindowScale()
    optionsFrame:SetScale(scale)
    optionsFrame.maxW = math.max(ns.Layout.minWidth, ((UIParent:GetWidth() or ns.Layout.maxWidth) - 4) / scale)
    optionsFrame.maxH = math.max(ns.Layout.minHeight, ((UIParent:GetHeight() or ns.Layout.maxHeight) - 4) / scale)
    if optionsFrame.SetResizeBounds then
        optionsFrame:SetResizeBounds(ns.Layout.minWidth, ns.Layout.minHeight, optionsFrame.maxW, optionsFrame.maxH)
    end
    optionsFrame:SetSize(math.max(ns.Layout.minWidth, math.min(optionsFrame:GetWidth(), optionsFrame.maxW)),
        math.max(ns.Layout.minHeight, math.min(optionsFrame:GetHeight(), optionsFrame.maxH)))
    if left and top then
        optionsFrame:ClearAllPoints()
        optionsFrame:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left * oldScale / scale, top * oldScale / scale)
    end
end

function ns.createOptions()
    optionsFrame = CreateFrame("Frame", "WoWraVoxOptions", UIParent, "BackdropTemplate")
    stylePanel(optionsFrame, 0.035, 0.04, 0.05, false)
    optionsFrame:SetScale(ns.Layout.getWindowScale())
    -- Size is the user's: drag the grip bottom right (any direction); kept per account, between
    -- minWidth x minHeight and the screen.
    local scale = optionsFrame:GetScale()
    local screenW = ((UIParent:GetWidth() or ns.Layout.maxWidth) - 4) / scale
    local screenH = ((UIParent:GetHeight() or ns.Layout.maxHeight) - 4) / scale
    local db = type(WoWraVoxProfilesDB) == "table" and WoWraVoxProfilesDB or {}
    optionsFrame:SetSize(
        math.max(ns.Layout.minWidth, math.min(tonumber(db.windowWidth) or ns.Layout.maxWidth, screenW)),
        math.max(ns.Layout.minHeight, math.min(tonumber(db.windowHeight) or ns.Layout.maxHeight, screenH)))
    optionsFrame:SetPoint("CENTER")
    optionsFrame:SetResizable(true)
    optionsFrame.maxW, optionsFrame.maxH = math.max(ns.Layout.minWidth, screenW), math.max(ns.Layout.minHeight, screenH)
    if optionsFrame.SetResizeBounds then
        optionsFrame:SetResizeBounds(ns.Layout.minWidth, ns.Layout.minHeight, optionsFrame.maxW, optionsFrame.maxH)
    end
    local grip = CreateFrame("Button", nil, optionsFrame)
    grip:SetSize(18, 18)
    grip:SetPoint("BOTTOMRIGHT", optionsFrame, "BOTTOMRIGHT", -4, 4)
    grip:SetFrameLevel(optionsFrame:GetFrameLevel() + 50)
    grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
    grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
    grip:SetScript("OnMouseDown", function(_, button)
        if button ~= "LeftButton" then return end
        -- A centred frame would grow on both sides at half the cursor speed: pin its top-left corner first.
        -- GetLeft/GetTop and SetPoint offsets both use the window's own scale: pass them through unchanged.
        local left, top = optionsFrame:GetLeft(), optionsFrame:GetTop()
        if left and top then
            optionsFrame:ClearAllPoints()
            optionsFrame:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
        end
        grip.sizing = true
        optionsFrame:StartSizing("BOTTOMRIGHT")
    end)
    -- The cursor cannot be held at the limits: show when the window sticks to its minimum or maximum size.
    grip.limit = grip:CreateFontString(nil, "OVERLAY", "WoWraVoxFontHighlight")
    grip.limit:SetPoint("BOTTOMRIGHT", grip, "TOPLEFT", 2, 2)
    grip.limit:SetTextColor(1, 0.35, 0.3)
    grip.limit:Hide()
    grip:SetScript("OnUpdate", function(self)
        if not self.sizing then return end
        local w, h = optionsFrame:GetWidth(), optionsFrame:GetHeight()
        local minW, minH, maxW, maxH = ns.Layout.minWidth, ns.Layout.minHeight, optionsFrame.maxW or 1e9, optionsFrame.maxH or 1e9
        local atMin = w <= minW + 0.5 or h <= minH + 0.5
        local atMax = w >= maxW - 0.5 or h >= maxH - 0.5
        self.limit:SetText(atMin and L("Minimum size") or atMax and L("Maximum size") or "")
        self.limit:SetShown(atMin or atMax)
        local hit = atMin or atMax
        self:GetNormalTexture():SetVertexColor(1, hit and 0.35 or 1, hit and 0.3 or 1)
    end)
    grip:SetScript("OnMouseUp", function()
        grip.sizing = false
        grip.limit:Hide()
        grip:GetNormalTexture():SetVertexColor(1, 1, 1)
        optionsFrame:StopMovingOrSizing()
        if type(WoWraVoxProfilesDB) == "table" then
            WoWraVoxProfilesDB.windowWidth = math.floor(optionsFrame:GetWidth() + 0.5)
            WoWraVoxProfilesDB.windowHeight = math.floor(optionsFrame:GetHeight() + 0.5)
        end
    end)
    addHelpTooltip(grip, "Window size", "Drag to resize the window. It stops at a minimum size so everything stays readable.")
    optionsFrame:SetFrameStrata("DIALOG")
    optionsFrame:SetToplevel(true) -- the window clicked last sits on top of other DIALOG windows (e.g. TrisThreat)
    optionsFrame:SetClampedToScreen(true)
    optionsFrame:EnableMouse(true)
    optionsFrame:SetMovable(true)
    optionsFrame:Hide()
    table.insert(UISpecialFrames, "WoWraVoxOptions")
    local header = CreateFrame("Frame", nil, optionsFrame)
    header:SetPoint("TOPLEFT", optionsFrame, "TOPLEFT", 1, -1)
    header:SetPoint("TOPRIGHT", optionsFrame, "TOPRIGHT", -1, -1)
    header:SetHeight(50)
    header:EnableMouse(true)
    header:RegisterForDrag("LeftButton")
    header:SetScript("OnDragStart", function() optionsFrame:StartMoving() end)
    header:SetScript("OnDragStop", function() optionsFrame:StopMovingOrSizing() end)

    local headerBackground = header:CreateTexture(nil, "BACKGROUND")
    headerBackground:SetAllPoints()
    headerBackground:SetTexture("Interface\\FrameGeneral\\UI-Background-Marble")
    headerBackground:SetVertexColor(0.35, 0.29, 0.16)
    headerBackground:SetAlpha(0.62)
    local headerShade = header:CreateTexture(nil, "BACKGROUND", nil, 1)
    headerShade:SetAllPoints()
    headerShade:SetColorTexture(0.025, 0.025, 0.03, 0.94)
    local headerAccent = header:CreateTexture(nil, "ARTWORK")
    headerAccent:SetPoint("BOTTOMLEFT", header, "BOTTOMLEFT", 0, 0)
    headerAccent:SetPoint("BOTTOMRIGHT", header, "BOTTOMRIGHT", 0, 0)
    headerAccent:SetHeight(1)
    headerAccent:SetTexture("Interface\\Buttons\\WHITE8X8")
    headerAccent:SetColorTexture(0.62, 0.48, 0.22, 1)
    -- the window art has its own header: hide the addon-made header fills (registered here, once they exist)
    ns.Skin.Register(optionsFrame, "window", { hide = { headerBackground, headerShade, headerAccent } })

    local brandIcon = header:CreateTexture(nil, "ARTWORK")
    brandIcon:SetSize(40, 40)
    brandIcon:SetPoint("LEFT", header, "LEFT", 20, 0)
    brandIcon:SetTexture("Interface\\AddOns\\WoWraVox\\Assets\\WoWraVoxIcon.tga")

    local title = header:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("CENTER", header, "CENTER", 0, 0)
    title:SetText("WoWraVox")
    title:SetTextColor(1, 0.82, 0.2)

    local closeButton = CreateFrame("Button", nil, header, "BackdropTemplate")
    closeButton:SetSize(36, 36)
    closeButton:SetPoint("RIGHT", header, "RIGHT", -20, 0)
    closeButton:SetBackdrop({
        bgFile = "Interface\\Buttons\\UI-Panel-Button-Up",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        edgeSize = 10,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    closeButton:SetBackdropColor(0.42, 0.34, 0.18, 1)
    closeButton:SetBackdropBorderColor(0.82, 0.62, 0.24, 1)
    local closeMarkA = closeButton:CreateTexture(nil, "ARTWORK")
    closeMarkA:SetColorTexture(0.82, 0.68, 0.42, 1)
    closeMarkA:SetSize(15, 2.5)
    closeMarkA:SetPoint("CENTER")
    closeMarkA:SetRotation(math.rad(45))
    local closeMarkB = closeButton:CreateTexture(nil, "ARTWORK")
    closeMarkB:SetColorTexture(0.82, 0.68, 0.42, 1)
    closeMarkB:SetSize(15, 2.5)
    closeMarkB:SetPoint("CENTER")
    closeMarkB:SetRotation(math.rad(-45))
    closeButton:SetScript("OnEnter", function(self)
        self:SetBackdropColor(0.58, 0.46, 0.2, 1)
        self:SetBackdropBorderColor(1, 0.72, 0.2, 1)
    end)
    closeButton:SetScript("OnLeave", function(self)
        self:SetBackdropColor(0.42, 0.34, 0.18, 1)
        self:SetBackdropBorderColor(0.82, 0.62, 0.24, 1)
    end)
    closeButton:SetScript("OnClick", function()
        saveDetails()
        optionsFrame:Hide()
    end)
    addHelpTooltip(closeButton, "Close", "Close the WoWraVox window.")
    ns.Skin.Register(closeButton, "button")
    if ns.Skin.Data() then closeButton:SetBackdrop(nil) end

    optionsFrame.settingsButton = CreateFrame("Button", nil, header, "BackdropTemplate")
    optionsFrame.settingsButton:SetSize(36, 36)
    optionsFrame.settingsButton:SetPoint("RIGHT", closeButton, "LEFT", -6, 0)
    optionsFrame.settingsButton:SetBackdrop({
        bgFile = "Interface\\Buttons\\UI-Panel-Button-Up",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        edgeSize = 10,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    optionsFrame.settingsButton:SetBackdropColor(0.42, 0.34, 0.18, 1)
    optionsFrame.settingsButton:SetBackdropBorderColor(0.82, 0.62, 0.24, 1)
    optionsFrame.settingsButton.icon = optionsFrame.settingsButton:CreateTexture(nil, "ARTWORK")
    optionsFrame.settingsButton.icon:SetTexture("Interface\\Buttons\\UI-OptionsButton")
    optionsFrame.settingsButton.icon:SetPoint("CENTER")
    optionsFrame.settingsButton.icon:SetSize(20, 20)
    optionsFrame.settingsButton.icon:SetVertexColor(0.82, 0.68, 0.42, 1)
    optionsFrame.settingsButton:SetScript("OnEnter", function(self)
        self:SetBackdropColor(0.58, 0.46, 0.2, 1)
        self:SetBackdropBorderColor(1, 0.82, 0.3, 1)
    end)
    optionsFrame.settingsButton:SetScript("OnLeave", function(self)
        self:SetBackdropColor(0.42, 0.34, 0.18, 1)
        self:SetBackdropBorderColor(0.82, 0.62, 0.24, 1)
    end)
    ns.createSettingsPanel()
    optionsFrame.settingsButton:SetScript("OnClick", function()
        if settingsPanel:IsShown() then settingsPanel:Hide() else settingsPanel:Show() end
    end)
    addHelpTooltip(optionsFrame.settingsButton, "Display options", "Tooltip IDs, game sound lowering, window scale, skin, profiles and diagnostics.")
    ns.Skin.Register(optionsFrame.settingsButton, "button")
    if ns.Skin.Data() then optionsFrame.settingsButton:SetBackdrop(nil) end -- the button art replaces the backdrop

    -- Session recorder (Recorder.lua): starts/stops a recording; the result window opens after the stop.
    optionsFrame.recordButton = CreateFrame("Button", nil, header, "BackdropTemplate")
    optionsFrame.recordButton:SetSize(36, 36)
    optionsFrame.recordButton:SetPoint("RIGHT", optionsFrame.settingsButton, "LEFT", -6, 0)
    optionsFrame.recordButton:SetBackdrop({
        bgFile = "Interface\\Buttons\\UI-Panel-Button-Up",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        edgeSize = 10,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    optionsFrame.recordButton:SetBackdropColor(0.42, 0.34, 0.18, 1)
    optionsFrame.recordButton:SetBackdropBorderColor(0.82, 0.62, 0.24, 1)
    optionsFrame.recordButton.recordIcon = optionsFrame.recordButton:CreateTexture(nil, "ARTWORK")
    optionsFrame.recordButton.recordIcon:SetColorTexture(0.82, 0.68, 0.42, 1)
    optionsFrame.recordButton.recordIcon:SetPoint("CENTER")
    optionsFrame.recordButton.recordIcon:SetSize(9, 9)
    optionsFrame.recordButton.recordIcon:SetRotation(math.rad(45))
    optionsFrame.recordButton.stopMark = optionsFrame.recordButton:CreateTexture(nil, "ARTWORK")
    optionsFrame.recordButton.stopMark:SetColorTexture(0.78, 0.25, 0.20, 1)
    optionsFrame.recordButton.stopMark:SetPoint("CENTER")
    optionsFrame.recordButton.stopMark:SetSize(11, 11)
    local function updateRecorderButton(recording)
        if recording then
            optionsFrame.recordButton.recordIcon:Hide()
            optionsFrame.recordButton.stopMark:Show()
        else
            optionsFrame.recordButton.recordIcon:Show()
            optionsFrame.recordButton.stopMark:Hide()
        end
    end
    if ns.Recorder then
        ns.Recorder.onStateChanged = updateRecorderButton
    end
    updateRecorderButton(ns.Recorder and ns.Recorder.IsRecording and ns.Recorder.IsRecording() or false)
    optionsFrame.recordButton:SetScript("OnEnter", function(self)
        self:SetBackdropColor(0.58, 0.46, 0.2, 1)
        self:SetBackdropBorderColor(1, 0.82, 0.3, 1)
    end)
    optionsFrame.recordButton:SetScript("OnLeave", function(self)
        self:SetBackdropColor(0.42, 0.34, 0.18, 1)
        self:SetBackdropBorderColor(0.82, 0.62, 0.24, 1)
    end)
    optionsFrame.recordButton:SetScript("OnClick", function()
        if ns.Recorder and ns.Recorder.Toggle then ns.Recorder.Toggle() end
    end)
    addHelpTooltip(optionsFrame.recordButton, "Record session",
        "Record your casts, new auras and cooldowns while you play. Stop it (same button or /wvrec) to build a group from what was recorded.")
    ns.Skin.Register(optionsFrame.recordButton, "button")
    if ns.Skin.Data() then optionsFrame.recordButton:SetBackdrop(nil) end


    listPanel = CreateFrame("Frame", nil, optionsFrame, "BackdropTemplate")
    listPanel:SetPoint("TOPLEFT", optionsFrame, "TOPLEFT", ns.Layout.MARGIN, -64)
    listPanel:SetPoint("BOTTOMLEFT", optionsFrame, "BOTTOMLEFT", ns.Layout.MARGIN, ns.Layout.MARGIN)
    listPanel:SetWidth(362)
    stylePanel(listPanel, 0.115, 0.115, 0.11)
    local listHeading = createLabel(listPanel, "RULES", "WoWraVoxFontNormalSmall")
    listHeading:SetPoint("TOPLEFT", listPanel, "TOPLEFT", 18, -12)
    listHeading:SetTextColor(1, 0.82, 0.2)
    local listSeparator = listPanel:CreateTexture(nil, "ARTWORK")
    listSeparator:SetColorTexture(0.46, 0.36, 0.16, 0.7)
    listSeparator:SetPoint("TOPLEFT", listPanel, "TOPLEFT", 9, -25)
    listSeparator:SetPoint("TOPRIGHT", listPanel, "TOPRIGHT", -25, -25)
    listSeparator:SetHeight(1)
    ns.skinDivider(listSeparator)
    listScroll = CreateFrame("ScrollFrame", nil, listPanel, "UIPanelScrollFrameTemplate")
    listScroll:SetPoint("TOPLEFT", listPanel, "TOPLEFT", 3, -30)
    listScroll:SetPoint("BOTTOMRIGHT", listPanel, "BOTTOMRIGHT", -25, 77)
    listChild = CreateFrame("Frame", nil, listScroll)
    listChild:SetSize(1, 1)
    listScroll:SetScrollChild(listChild)
    ns.Skin.Register(listScroll, "scrollTrack")
    ns.Skin.Register(listScroll, "scrollThumb")
    listEmptyText = createLabel(listPanel, "", "WoWraVoxFontHighlightSmall")
    listEmptyText:SetPoint("TOPLEFT", listPanel, "TOPLEFT", 14, -47)
    listEmptyText:SetPoint("RIGHT", listPanel, "RIGHT", -30, 0)
    listEmptyText:SetJustifyH("LEFT")
    listScroll:HookScript("OnSizeChanged", function(self, width)
        listChild:SetWidth(math.max(1, width))
        ns.Layout.requestRefreshList()
    end)

    createEditorWidgets()
    ns.Layout.layoutOptionsColumns()

    optionsFrame.addButton = CreateFrame("Button", nil, listPanel, "UIPanelButtonTemplate")
    optionsFrame.addButton:SetHeight(28)
    optionsFrame.addButton:SetPoint("BOTTOMLEFT", listPanel, "BOTTOMLEFT", 9, 44)
    optionsFrame.addButton:SetPoint("BOTTOMRIGHT", listPanel, "BOTTOMRIGHT", -9, 44)
    optionsFrame.addButton:SetText("+ " .. L("Add rule"))
    addHelpTooltip(optionsFrame.addButton, "Add rule", "Choose an aura group or an equipped item.")

    creationView.auraButton:SetScript("OnClick", function()
        ns.AuraPresetUI.beginCreation()
    end)
    creationView.itemButton:SetScript("OnClick", function()
        saveDetails()
        beginItemPicker()
    end)
    optionsFrame.addButton:SetScript("OnClick", function()
        saveDetails()
        showAddRuleView()
    end)
    ns.Skin.Register(optionsFrame.addButton, "button")

    local learningDivider = listPanel:CreateTexture(nil, "ARTWORK")
    learningDivider:SetColorTexture(0.52, 0.41, 0.2, 0.65)
    learningDivider:SetPoint("BOTTOMLEFT", listPanel, "BOTTOMLEFT", 10, 38)
    learningDivider:SetPoint("BOTTOMRIGHT", listPanel, "BOTTOMRIGHT", -10, 38)
    learningDivider:SetHeight(1)
    ns.skinDivider(learningDivider)
    local learningButton = CreateFrame("Button", nil, listPanel, "BackdropTemplate")
    learningButton:SetPoint("BOTTOMLEFT", listPanel, "BOTTOMLEFT", 9, 5)
    learningButton:SetPoint("BOTTOMRIGHT", listPanel, "BOTTOMRIGHT", -9, 5)
    learningButton:SetHeight(28)
    stylePanel(learningButton, 0.075, 0.085, 0.11)
    local hover = learningButton:CreateTexture(nil, "HIGHLIGHT")
    hover:SetPoint("TOPLEFT", learningButton, "TOPLEFT", 4, -4)
    hover:SetPoint("BOTTOMRIGHT", learningButton, "BOTTOMRIGHT", -4, 4)
    hover:SetColorTexture(1, 0.80, 0.35, 0.12)
    local book = learningButton:CreateTexture(nil, "ARTWORK")
    book:SetSize(18, 18)
    book:SetPoint("LEFT", learningButton, "LEFT", 9, 0)
    book:SetTexture([[Interface\Icons\INV_Misc_Book_09]])
    book:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    local learningTitle = createLabel(learningButton, "Learning overview", "WoWraVoxFontNormalSmall")
    learningTitle:SetPoint("LEFT", book, "RIGHT", 8, 0)
    learningButton:SetScript("OnClick", ns.ToggleLearningOverview)
    addHelpTooltip(learningButton, "Learning overview", "Review learned spell timings and fallback results from recent sessions.")

    statusText = createLabel(optionsFrame, "", "WoWraVoxFontNormalSmall")
    statusText:SetPoint("TOPLEFT", detailPanel, "BOTTOMLEFT", 0, -4)
    statusText:SetPoint("TOPRIGHT", detailPanel, "BOTTOMRIGHT", -8, -4)
    statusText:SetHeight(ns.Layout.statusHeight - 4)
    statusText:SetJustifyH("LEFT")
    statusText:SetJustifyV("MIDDLE")
    statusText:SetWordWrap(true)
    ns.Layout.layoutOptionsColumns()

    optionsFrame:HookScript("OnShow", function()
        refreshList()
        updateDetails()
    end)
    optionsFrame:HookScript("OnHide", function()
        ns.endScreenAnchor() -- close button, Esc, ToggleOptions: anchor mode ends with the window
        ns.HideLearningOverview()
        if settingsPanel then settingsPanel:Hide() end
        if searchPopup then searchPopup:Hide() end
        ns.AuraPresetUI.finishCreation(true)
        addRuleMode = false
        if creationView then creationView:Hide() end
    end)
    createPickerPrompt()
end

function ns.Profiles.ActivateUI()
    if not initializeDatabase() then return end
    if ns.SealEcho then ns.SealEcho.RefreshBubbles() end
    ns.SkillTracking.CancelLearning(L("Profile changed."), true)
    ns.endScreenAnchor()
    ns.clearScreenFrames()
    ns._Aura.clearActiveState()
    ns._Aura.resetEventState()
    wipe(itemCooldownStates)
    if ns.cooldownTimers then ns.cooldownTimers:Reset() end
    ns.SkillTracking.ResetAll()
    auraBaselineComplete = false
    if ns.AuraPresetUI and ns.AuraPresetUI.creationActive then
        selectedCategory, selectedAuraRule = "auras", ns.AuraPresetUI.creationDraft
    else
        ns.SelectInitialRule()
    end
    lastRenderedRule = nil
    lastRenderedCategory = nil
    rebuildAuraWatches()
    syncAllAuras(true)
    if optionsFrame and optionsFrame:IsShown() then
        refreshList()
        updateDetails()
        if ns.AuraPresetUI and ns.AuraPresetUI.creationActive then ns.AuraPresetUI.refresh() end
    end
    if settingsPanel then
        if settingsPanel.tooltipIDs then settingsPanel.tooltipIDs:SetChecked(WoWraVoxDB.settings.tooltipIDs) end
        if settingsPanel.RefreshProfileControls then settingsPanel.RefreshProfileControls() end
    end
    ns.queueItemScan(0.2)
    scanSkillRules()
end

function ns.ToggleOptions()
    if not optionsFrame then return end
    if optionsFrame:IsShown() then
        saveDetails()
        optionsFrame:Hide()
    else
        optionsFrame:Show()
    end
end

ns.eventFrame = CreateFrame("Frame")
ns.eventFrame:RegisterEvent("ADDON_LOADED")
function ns.onEvent(self, event, ...)
    if event == "ADDON_LOADED" then
        local loadedName = ...
        if loadedName ~= addonName then return end
        self:UnregisterEvent("ADDON_LOADED")
        -- Always-on load timing (ns.Prof.load, shown by /wvprof): a few clock reads, once per session.
        local load = ns.Prof.load
        local clock = ns.Prof.clock
        local loadStart = clock()
        load.files = loadStart - load.chunkStart
        ns.Profiles.onBeforeChange = function()
            ns.SkillTracking.CancelLearning(L("Profile changed."), true)
            saveDetails()
        end
        ns.Profiles.onChanged = ns.Profiles.ActivateUI
        ns.Profiles.Prepare()
        if not initializeDatabase() then return end
        -- Legacy diagnostic keys now live in ns.Log (TrisLogs file); the old copies are dropped, not migrated.
        if type(WoWraVoxProfilesDB) == "table" then
            for _, key in ipairs({ "debugLog", "endTrace", "cdmProbe", "sealEchoLastFight" }) do WoWraVoxProfilesDB[key] = nil end
        end
        ns.AuraSoundFallback.RestoreDebugLog()
        ns.SkillTracking.SetDebugEnabled(WoWraVoxProfilesDB and WoWraVoxProfilesDB.debugEnabled == true, true)
        ns.Profiles.CreateInitialProfile()
        ns.NormalizeAllProfiles()
        local stamp = clock()
        load.db = stamp - loadStart
        ns.createOptions()
        load.options = clock() - stamp
        stamp = clock()
        ns.SelectInitialRule()
        refreshList()
        updateDetails()
        load.refresh = clock() - stamp
        SLASH_WOWRAVOXPROF1 = "/wvprof"
        SlashCmdList.WOWRAVOXPROF = ns.Prof.Command
        SLASH_WOWRAVOXSKIN1 = "/wvskin"
        SlashCmdList.WOWRAVOXSKIN = ns.SkinCommand
        SLASH_WOWRAVOX1 = "/wowravox"
        SLASH_WOWRAVOX2 = "/wvr"
        SlashCmdList.WOWRAVOX = ns.ToggleOptions
        SLASH_WOWRAVOXDEBUG1 = "/wvdebug"
        SLASH_WOWRAVOXDEBUG2 = "/wvrdebug"
        SlashCmdList.WOWRAVOXDEBUG = ns.SkillTracking.HandleDebugCommand
        SLASH_WOWRAVOXIMPORT1 = "/wvimport"
        SlashCmdList.WOWRAVOXIMPORT = function() ns.ShareUI.openImport() end
        SLASH_WOWRAVOXTTS1 = "/wvttstest"
        SlashCmdList.WOWRAVOXTTS = function(message)
            local requestedID = trim(message)
            local rule = requestedID ~= "" and findRuleByID(requestedID) or selectedRule()
            if requestedID ~= "" and not rule then
                if DEFAULT_CHAT_FRAME then
                    DEFAULT_CHAT_FRAME:AddMessage("|cffd8b65aWoWraVox:|r " ..
                        string.format(L("Unknown rule ID: %s"), requestedID))
                end
                return
            end
            local ruleID = rule and tostring(rule.id or "selected") or "none"
            local voiceID = rule and tonumber(rule.voiceID) or getDefaultVoiceID()
            local volume = rule and tonumber(rule.volume) or 100
            local speedPercent = rule and tonumber(rule.speechSpeed) or 130
            local rate = ns._Aura.getTTSRate(speedPercent)
            local _, result = playTTS(voiceID, L("WoWraVox combat voice test."), volume, speedPercent)
            local inCombat = InCombatLockdown and InCombatLockdown() or false
            local probe = string.format("rule=%s source=manual combat=%s voice=%s volume=%s rate=%s result=%s",
                ruleID, tostring(inCombat), tostring(voiceID), tostring(volume), tostring(rate), tostring(result))
            if ns.AuraSoundFallback then
                ns.AuraSoundFallback.Log("TTS-PROBE", probe)
            end
            if DEFAULT_CHAT_FRAME then
                DEFAULT_CHAT_FRAME:AddMessage("|cffd8b65aWoWraVox:|r " ..
                    string.format(L("TTS probe: %s. Audible output must be checked."), probe))
            end
        end
        -- Flush the aliases before later chat/macro handlers can import them
        -- from a protected action-button execution path.
        if ChatFrameUtil and ChatFrameUtil.ImportAllListsToHash then
            ChatFrameUtil.ImportAllListsToHash()
        end
        self:RegisterEvent("PLAYER_ENTERING_WORLD")
        self:RegisterUnitEvent("PLAYER_SPECIALIZATION_CHANGED", "player")
        self:RegisterEvent("PLAYER_TALENT_UPDATE")
        self:RegisterEvent("ACTIVE_TALENT_GROUP_CHANGED")
        pcall(self.RegisterEvent, self, "TRAIT_CONFIG_UPDATED")
        pcall(self.RegisterEvent, self, "PLAYER_PVP_TALENT_UPDATE")
        self:RegisterUnitEvent("UNIT_AURA", "player")
        self:RegisterEvent("SPELLS_CHANGED")
        self:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
        self:RegisterEvent("SPELL_DATA_LOAD_RESULT")
        self:RegisterEvent("VOICE_CHAT_TTS_VOICES_UPDATE")
        self:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
        self:RegisterEvent("UNIT_INVENTORY_CHANGED")
        self:RegisterEvent("BAG_UPDATE_COOLDOWN")
        self:RegisterEvent("SPELL_UPDATE_COOLDOWN")
        self:RegisterEvent("SPELL_UPDATE_CHARGES")
        self:RegisterEvent("PLAYER_REGEN_DISABLED")
        self:RegisterEvent("PLAYER_REGEN_ENABLED")
        pcall(self.RegisterEvent, self, "ADDON_RESTRICTION_STATE_CHANGED") -- not on every client
        self:RegisterEvent("PLAYER_LOGOUT")
        stamp = clock()
        rebuildAuraWatches()
        load.watches = clock() - stamp
        ns.queueItemScan(0.5)
        scanSkillRules()
        load.total = clock() - loadStart
    elseif event == "PLAYER_ENTERING_WORLD" then
        local isInitialLogin, isReloadingUI = ...
        local instance = IsInInstance and select(2, IsInInstance())
        if ns.SpellTiming.WorldEntered(instance, isInitialLogin, isReloadingUI) then
            ns.showLearningSavePrompt()
        end
        ns.SpellTiming.RefreshContext()
        ns.MaybeAskAboutSpellLearning()
        local load = ns.Prof.load
        local started = not load.pew and ns.Prof.clock() or nil
        local profileOK, profileChanged = ns.Profiles.ActivateCurrent()
        if profileOK and profileChanged then ns.Profiles.ActivateUI() end
        if settingsPanel and settingsPanel.RefreshProfileControls then settingsPanel.RefreshProfileControls() end
        ns.RepairAllVoices()
        ns.refreshScreenFontChoices()
        if optionsFrame and optionsFrame:IsShown() then updateDetails() end
        if started then load.pew = ns.Prof.clock() - started end
        C_Timer.After(0.8, function()
            ns.SpellTiming.RefreshContext()
            ns.MaybeAskAboutSpellLearning()
            local syncStarted = not load.pewSync and ns.Prof.clock() or nil
            syncAllAuras(true)
            ns.queueItemScan(0.2)
            scanSkillRules()
            if syncStarted then load.pewSync = ns.Prof.clock() - syncStarted end
        end)
    elseif event == "PLAYER_SPECIALIZATION_CHANGED" then
        ns.SpellTiming.ResetObservations()
        ns.SpellTiming.RefreshContext()
        ns.SkillTracking.CancelLearning(L("Specialization changed."), true)
        C_Timer.After(0.1, function()
            ns.SpellTiming.RefreshContext()
            local profileOK, profileChanged = ns.Profiles.ActivateCurrent()
            if profileOK and profileChanged then ns.Profiles.ActivateUI() end
            if profileOK and not profileChanged then ns.RefreshRuleActivationState() end
            if settingsPanel and settingsPanel.RefreshProfileControls then settingsPanel.RefreshProfileControls() end
            if optionsFrame and optionsFrame:IsShown() then updateDetails() end
        end)
    elseif event == "TRAIT_CONFIG_UPDATED" then
        if C_ClassTalents and C_ClassTalents.GetActiveConfigID and (...) == C_ClassTalents.GetActiveConfigID() then
            ns.SpellTiming.InvalidateContext()
        end
    elseif event == "PLAYER_PVP_TALENT_UPDATE" then
        ns.SpellTiming.InvalidateContext()
    elseif event == "PLAYER_TALENT_UPDATE" or event == "ACTIVE_TALENT_GROUP_CHANGED" then
        ns.SpellTiming.InvalidateContext()
        -- Talent changes alter which presets are available.  Drop the talent cache and redraw the open preset
        -- list once per burst; the player's ticks stay (collectSelected skips entries that became unavailable).
        local presets, ui = ns.AuraPresets, ns.AuraPresetUI
        if presets and presets.InvalidateTalentCache then presets.InvalidateTalentCache() end
        if ui and not ui.talentRefreshPending then
            ui.talentRefreshPending = true
            C_Timer.After(0.5, function()
                ui.talentRefreshPending = false
                if presets and presets.InvalidateTalentCache then presets.InvalidateTalentCache() end
                if ui.creationActive then ui.refresh() end
            end)
        end
    elseif event == "UNIT_AURA" then
        local unit, updateInfo = ...
        ns.SkillTracking.HandleEvent(event, ...)
        onUnitAuraUpdate(unit, updateInfo)
    elseif event == "SPELLS_CHANGED" then
        local tracker = auraTracker.config()
        if tracker.families and tracker.families.seals then
            if InCombatLockdown and InCombatLockdown() then
                auraTracker.sealSyncPending = true
            else
                auraTracker.scanSeals(tracker.sealNameFilter)
            end
        end
    elseif event == "SPELL_DATA_LOAD_RESULT" then
        local spellID, success = ...
        if not spellLoadRequests[spellID] then return end
        spellLoadRequests[spellID] = nil
        if success and C_Spell and C_Spell.GetSpellInfo then
            local ok, info = pcall(C_Spell.GetSpellInfo, spellID)
            local nameOK, name = pcall(function() return info.name end)
            if ok and nameOK and (not issecretvalue or not issecretvalue(name))
                and type(name) == "string" and name ~= "" then
                spellInfoCache[spellID] = info
            else
                spellInfoCache[spellID] = "invalid"
            end
        else
            spellInfoCache[spellID] = "invalid"
        end
        rebuildAuraWatches()
        syncAllAuras(true)
        if optionsFrame:IsShown() then
            refreshList()
            updateDetails()
            runSkillSearch()
            if triggerInputBox and triggerInputBox:IsShown() then
                local query = trim(triggerInputBox:GetText())
                local nameSearch = triggerAddButton and triggerAddButton.nameSearch
                local exactResult = triggerAddButton and triggerAddButton.exactResult
                local searchStillCurrent = (nameSearch and nameSearch.rule == selectedAura() and nameSearch.query == query)
                    or (exactResult and exactResult.rule == selectedAura() and exactResult.query == query)
                if searchStillCurrent or (triggerInputBox:HasFocus() and (query:match("^%d+$") or #query >= 3)) then
                    runTriggerSearch()
                end
                if searchStillCurrent and nameSearch and nameSearch.explicit and nameSearch.id == spellID and not nameSearch.pending
                    and not (triggerAddButton and triggerAddButton.exactResult) and not ns.spellSearch.partial then
                    ns.runPartialSpellSearch(query, nameSearch.rule, searchGeneration, false)
                end
            end
        end
    elseif event == "VOICE_CHAT_TTS_VOICES_UPDATE" then
        ns.RepairAllVoices()
        if optionsFrame:IsShown() then updateDetails() end
    elseif event == "PLAYER_EQUIPMENT_CHANGED" then
        ns.queueItemScan(0.15)
        C_Timer.After(0.7, function() ns.queueItemScan(0.05) end)
        C_Timer.After(1.8, function() ns.queueItemScan(0.05) end)
    elseif event == "UNIT_INVENTORY_CHANGED" then
        local unit = ...
        if unit == "player" then ns.queueItemScan(0.15) end
    elseif event == "BAG_UPDATE_COOLDOWN" then
        ns.queueItemScan(0.05)
    elseif event == "SPELL_UPDATE_COOLDOWN" then
        scanSkillRules(event)
        ns.SkillTracking.ObserveLearningSpell(event)
    elseif event == "SPELL_UPDATE_CHARGES" then
        scanSkillRules(event)
        ns.SkillTracking.ObserveLearningSpell(event)
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        local unit, castGUID, castSpellID = ...
        ns.tryDebugReport("NoteCast", unit, castSpellID)
        ns._Aura.handleCast(unit, castGUID, castSpellID)
        ns.SkillTracking.HandleEvent(event, ...)
    elseif event == "PLAYER_LOGOUT" then
        ns.SkillTracking.CancelLearning(L("Player logged out."), true)
        if optionsFrame and optionsFrame:IsShown() then saveDetails() end
        ns.NormalizeAllProfiles()
        ns.Profiles.PrepareSavedVariables()
    elseif event == "PLAYER_REGEN_DISABLED" then
        ns.endScreenAnchor()
        if pickerActive then
            stopItemPicker()
            setStatus("Item selection was stopped when combat started.", true)
        end
    elseif event == "ADDON_RESTRICTION_STATE_CHANGED" then
        queueAuraSync()
    elseif event == "PLAYER_REGEN_ENABLED" then
        ns.MaybeAskAboutSpellLearning()
        ns.SpellTiming.RefreshContext()
        ns.SkillTracking.RefreshLearningCooldowns()
        queueAuraSync()
        scanSkillRules("PLAYER_REGEN_ENABLED")
        ns.queueItemScan(0.05)
        if auraTracker.sealSyncPending then
            auraTracker.sealSyncPending = false
            local tracker = auraTracker.config()
            if tracker.families and tracker.families.seals then auraTracker.scanSeals(tracker.sealNameFilter) end
        end
    elseif event:find("^VOICE_CHAT_TTS_PLAYBACK_") then
        ns._Aura.onTTSEvent(event, ...)
    end
end
ns.eventFrame:SetScript("OnEvent", ns.onEvent)
