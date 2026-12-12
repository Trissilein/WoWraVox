const fs = require("fs");
const path = require("path");
const fengariPath = process.env.WOWRAVOX_FENGARI || "fengari";
const { lua, lauxlib, lualib, to_luastring, to_jsstring } = require(fengariPath);

const root = path.resolve(__dirname, "..");
const load = (name) => fs.readFileSync(path.resolve(root, name), "utf8").replace(
  /^local _, ns = \.\.\.$/m, "local _, ns = addonName, addonNamespace");
const test = fs.readFileSync(path.join(__dirname, "Test-TTSDuck.lua"), "utf8");
// The test file defines the WoW fakes first (up to the marker), then the module is loaded, then the checks run.
const marker = "local Duck = ns.TTSDuck";
const split = test.indexOf(marker);
const program = [
  "local addonName = 'WoWraVox'",
  "local addonNamespace = {}",
  "local ns = addonNamespace",
  test.slice(0, split),
  "do", load(process.env.WOWRAVOX_TTSDUCK || "TTSDuck.lua"), "end", // the override lets the tests run against an older copy
  test.slice(split),
].join("\n");

const state = lauxlib.luaL_newstate();
lualib.luaL_openlibs(state);
if (lauxlib.luaL_dostring(state, to_luastring(program)) !== lua.LUA_OK) {
  console.error(to_jsstring(lua.lua_tostring(state, -1)));
  process.exit(1);
}
