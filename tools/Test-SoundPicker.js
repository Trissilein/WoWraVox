const h = require("./lib/harness");
const main = h.read("WoWraVox.lua");
function section(start, end) {
  const a = main.indexOf(start), b = main.indexOf(end, a);
  if (a < 0 || b < 0) throw Error(start);
  return main.slice(a, b);
}

h.run(`
local addonName, addonNamespace = "WoWraVox", { Log = { SetCap = function() end }, Skin = { Register = function() end } }
local ns = addonNamespace
function CreateFrame()
    return { RegisterEvent = function() end, SetScript = function(self, key, fn) self[key] = fn end,
        SetText = function(self, text) self.text = text end }
end
do
${h.load("AuraSoundFallback.lua")}
end
SOUNDKIT = { Z_ALIAS = 9999, EXTRA = 9999, RAID_WARNING = 8959 }
for i = 1, 5000 do SOUNDKIT["KIT_" .. i] = 100000 + i end
local function L(key) return key end
local plays, stopped, failed = 0
local function setStatus(_, err) failed = err end
local function play(channel)
    assert(channel == "SFX")
    plays = plays + 1
    return true, plays
end
local file, kit
function PlaySoundFile(v, c) file = v return play(c) end
function PlaySound(v, c) kit = v return play(c) end
function StopSound(handle) stopped = handle end
${section("local BLIZZARD_NOTIFICATION_SOUND_CHOICES", "local NOTIFICATION_CUE_ALIASES")}
${section("local SoundPicker = {}", "-- A ticked CheckButton")}
${section("function SoundPicker.save(", "local function saveNotificationPanel")}
local NOTIFICATION_SOUND_CHANNEL_SET = { SFX = true }
${section("function ns.playNotificationSound(rule, eventKey)", "-- ctx (optional)")}
local rule = {}
local function selectedRule() return rule end
${section("function SoundPicker.preview(panel)", "local function buildScreenRow")}
local frames, slider, switch, rows = 0, nil, nil, {}
local function noop() end
local widget = {}
function widget:SetScript(k, f) self[k] = f end
widget.HookScript = widget.SetScript
function widget:SetText(t) self.label = t end
function widget:SetValue(n) self.n = math.max(0, math.min(self.max, n)) self:OnValueChanged() end
function widget:GetValue() return self.n or 0 end
function widget:SetMinMaxValues(_, max) self.max = max end
function widget:IsShown() return self.shown end
function widget:Show() self.shown = true end
function widget:Hide() self.shown = false end
function widget:GetBottom() return 500 end
function widget:GetFrameLevel() return 1 end
function widget:GetHeight() return 350 end
function widget:GetThumbTexture() return self end
function widget:CreateTexture() return setmetatable({}, { __index = widget }) end
widget.CreateFontString = widget.CreateTexture
for k in ("SetFrameStrata SetClampedToScreen EnableMouse EnableMouseWheel SetSize SetAllPoints SetColorTexture SetOrientation SetPoint SetWidth SetValueStep SetObeyStepOnDrag SetThumbTexture SetNormalFontObject SetHighlightTexture SetTexture SetJustifyH SetWordWrap SetFrameLevel ClearAllPoints SetShown SetEnabled SetFontObject LockHighlight UnlockHighlight RegisterEvent UnregisterEvent SetPropagateKeyboardInput EnableKeyboard"):gmatch("%S+") do widget[k] = noop end
function InCombatLockdown() return false end
function CreateFrame(kind, _, parent, template)
    frames = frames + 1
    local obj = widget:CreateTexture()
    if kind == "Frame" and parent then assert(template == "UIDropDownMenuTemplate") end
    if kind == "Slider" then slider = obj end
    if kind == "Button" and slider then
        if not switch then switch = obj else rows[#rows + 1] = obj end
    end
    return obj
end
ns.Layout = { setDropdownWidth = noop, DD_INSET_L = 19, DD_INSET_R = 18 }
CloseDropDownMenus = noop
UIDropDownMenu_SetText = widget.SetText
local panel = { frame = {}, eventKey = "ready", soundChannel = { screenValue = "SFX" } }
local button = SoundPicker.create(panel)
panel.soundChoice = button
button.hit:OnClick()
local popup = SoundPicker.popup
local initial = frames
assert(#rows == 14 and #SoundPicker.catalog().extra == 5001 and plays == 0)
local function pick(text)
    for i, item in ipairs(popup.list) do
        if item.text == text then
            slider:SetValue(i - 1)
            rows[i-slider.n]:OnClick()
            return
        end
    end
    error(text)
end
pick("Defensive")
assert(file == ns.AuraSoundFallback.categorySoundFiles.defensive and popup:IsShown())
local sounds = { Bell = 123, Drum = "Drum.ogg", None = "None", Empty = "" }
LibStub = function() return {
    List = function() return { "Bell", "Bell", "Empty" } end,
    HashTable = function() return sounds end,
    Fetch = function(_, _, name, strict) assert(strict) return sounds[name] end
} end
button.hit:OnClick()
button.hit:OnClick()
for _, item in ipairs(popup.list) do assert(item.text ~= "None" and item.text ~= "Empty") end
pick("Bell")
assert(file == 123 and stopped == 1 and rule.readySoundMediaName == "Bell")
pick("Drum")
assert(file == "Drum.ogg" and button.screenValue == "media:Drum" and stopped == 2)
switch:OnClick()
pick("EXTRA")
assert(kit == 9999 and rule.readySoundKitID == kit and not rule.readySoundMediaName and plays == 4)
popup:OnMouseWheel(-100)
assert(slider.n == 300)
for i = 1, 100 do
    local row = rows[i % 14 + 1]
    row:OnClick()
    assert(popup:IsShown() and popup.extra and slider.n == 300 and kit == row.value and frames == initial)
end
SoundPicker.preview(panel)
assert(plays == 105 and not failed)
button.hit:OnClick()
button.hit:OnClick()
assert(popup.extra and slider.n > 0)
switch:OnClick()
pick("Bell")
sounds.Bell = nil
SoundPicker.preview(panel)
assert(plays == 106 and failed and SoundPicker.label(button.screenValue) == "Bell (missing)")
local alert = { readySoundEnabled = true, readySoundChannel = "SFX", readySoundMediaName = "Bell", readySoundKitID = 8959 }
assert(ns.playNotificationSound(alert, "ready") and kit == 8959)
sounds.Bell = 456
assert(ns.playNotificationSound(alert, "ready") and file == 456)
print("PASS SoundPicker")
`);
