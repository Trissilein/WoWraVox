const fs = require("fs");
const path = require("path");
const fengariPath = process.env.WOWRAVOX_FENGARI
  || "fengari"; // set WOWRAVOX_FENGARI to .../node_modules/fengari when it is not installed locally
const {
  lua,
  lauxlib,
  lualib,
  to_luastring,
  to_jsstring,
} = require(fengariPath);

const root = path.resolve(__dirname, "..");
const source = fs.readFileSync(path.join(root, "WoWraVox.lua"), "utf8").replace(
  /^local addonName, ns = \.\.\.$/m,
  "local addonName, ns = addonName, addonNamespace",
);
const simulation = fs.readFileSync(path.join(root, "Simulation.lua"), "utf8").replace(
  /^local _, ns = ...$/m,
  "local _, ns = addonName, addonNamespace",
);
const defaults = fs.readFileSync(path.join(root, "Defaults.lua"), "utf8").replace(
  /^local _, ns = ...$/m,
  "local _, ns = addonName, addonNamespace",
);
const ruleOutput = fs.readFileSync(path.join(root, "RuleOutput.lua"), "utf8").replace(
  /^local _, ns = \.\.\.$/m,
  "local _, ns = addonName, addonNamespace",
);
const logStore = fs.readFileSync(path.join(root, "LogStore.lua"), "utf8").replace(
  /^local addonName, ns = \.\.\.$/m,
  "local addonName, ns = addonName, addonNamespace",
);
const markers = fs.readFileSync(path.join(root, "Markers.lua"), "utf8").replace(
  /^local _, ns = \.\.\.$/m,
  "local _, ns = addonName, addonNamespace",
);
const markerTimers = fs.readFileSync(path.join(root, "MarkerTimers.lua"), "utf8").replace(
  /^local _, ns = \.\.\.$/m,
  "local _, ns = addonName, addonNamespace",
);
const spellTiming = fs.readFileSync(path.join(root, "SpellTiming.lua"), "utf8").replace(
  /^local _, ns = \.\.\.$/m,
  "local _, ns = addonName, addonNamespace",
);
const launcher = fs.readFileSync(path.join(root, "WoWraVoxLauncher.lua"), "utf8").replace(
  /^local addonName, ns = \.\.\.$/m,
  "local addonName, ns = addonName, addonNamespace",
);
const auraRun = fs.readFileSync(path.join(root, "AuraRun.lua"), "utf8").replace(
  /^local _, ns = \.\.\.$/m,
  "local _, ns = addonName, addonNamespace",
);
const spellRanks = fs.readFileSync(path.join(root, "SpellRanks.lua"), "utf8").replace(
  /^local _, ns = \.\.\.$/m,
  "local _, ns = addonName, addonNamespace",
);
const debugReport = fs.readFileSync(path.join(root, "DebugReport.lua"), "utf8").replace(
  /^local _, ns = ...$/m,
  "local _, ns = addonName, addonNamespace",
);
// Real Profiles.lua: only the spec-read tests use it; the harness swaps in its mock for everything else.
const profilesModule = fs.readFileSync(path.join(root, "Profiles.lua"), "utf8").replace(
  /^local _, ns = \.\.\.$/m,
  "local _, ns = addonName, addonNamespace",
);
// Real WoWraVoxTooltip.lua, wrapped so the harness can load it on demand (loadTooltipFile) after setting up its CDM mocks.
const tooltipModule = fs.readFileSync(path.join(root, "WoWraVoxTooltip.lua"), "utf8").replace(
  /^local _, ns = \.\.\.$/m,
  "local _, ns = addonName, addonNamespace",
);
const harness = fs.readFileSync(path.join(__dirname, "Test-TargetNotifications.lua"), "utf8");
const sealEcho = fs.readFileSync(path.join(root, "SealEcho.lua"), "utf8").replace(
  /^local _, ns = \.\.\.$/m, "local _, ns = addonName, addonNamespace",
);
const prelude = [
  "function wipe(value) for key in pairs(value) do value[key] = nil end end",
  "function GetLocale() return 'enUS' end",
  // LogStore reads the clock through GetServerTime (only the log tests replace it); the harness had no clock before ns.Log.
  "GetServerTime = GetServerTime or function() return os.time() end",
  "CreateFrame = function() local frame = {} function frame:RegisterEvent() end function frame:SetScript() end return frame end",
  "addonNamespace.Locales = { enUS = {} }",
  "StaticPopupDialogs = {}",
  "addonNamespace.Profiles = { RuleMatchesCurrentSpecialization = function() return true end }",
  "addonNamespace.SkillTracking = { Configure = function() end, Scan = function() end, ResetAll = function() end, RefreshLearningCooldowns = function() end }",
].join("\n");
const program = [
  "local addonName = 'WoWraVox'",
  "local addonNamespace = {}",
  prelude,
"do",
defaults,
"end",
"addonNamespace.RealDefaults = addonNamespace.Defaults",
"do",
markers,
"end",
"do",
markerTimers,
"end",
"do",
spellTiming,
"end",
"do",
auraRun,
"end",
"do",
spellRanks,
"end",
"do",
ruleOutput,
"end",
"do",
logStore,
"end",
"do",
source,
  "end",
  "do",
  profilesModule,
  "end",
  "do",
  simulation,
  "end",
  "do",
  debugReport,
  "end",
  "function loadTooltipFile()",
  tooltipModule,
  "end",
  "function loadLauncherFile()",
  launcher,
  "end",
  "function loadSealEcho()",
  sealEcho,
  "return estimate",
  "end",
  harness,
].join("\n");

const state = lauxlib.luaL_newstate();
lualib.luaL_openlibs(state);
const status = lauxlib.luaL_dostring(state, to_luastring(program));
if (status !== lua.LUA_OK) {
  console.error(to_jsstring(lua.lua_tostring(state, -1)));
  process.exit(1);
}
