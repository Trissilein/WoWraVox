// Shared loader of the Test-*.js suites: Fengari (set WOWRAVOX_FENGARI to .../node_modules/fengari when it is not
// installed locally), reading addon files with their `...` header bound to the harness namespace, running a program.
const fs = require("fs");
const path = require("path");
const fengari = require(process.env.WOWRAVOX_FENGARI || "fengari");

const { lua, lauxlib, lualib, to_luastring, to_jsstring } = fengari;

const toolsDir = path.resolve(__dirname, "..");
const root = path.resolve(toolsDir, "..");

// Raw text of an addon file (relative to the repo root, or an absolute path).
const read = (name) => fs.readFileSync(path.resolve(root, name), "utf8");

// Raw text of a file next to the suites (tools/Test-*.lua).
const readTool = (name) => fs.readFileSync(path.join(toolsDir, name), "utf8");

// An addon file whose `local _, ns = ...` / `local addonName, ns = ...` header is bound to the harness' locals.
const load = (name) => read(name).replace(
  /^local (_|addonName), ns = \.\.\.$/m, "local $1, ns = addonName, addonNamespace");

// Runs a Lua program in a fresh state; `globals` are string globals set before it runs. A Lua error prints and exits 1.
function run(program, globals) {
  const state = lauxlib.luaL_newstate();
  lualib.luaL_openlibs(state);
  for (const [name, value] of Object.entries(globals || {})) {
    lua.lua_pushstring(state, to_luastring(value));
    lua.lua_setglobal(state, to_luastring(name));
  }
  if (lauxlib.luaL_dostring(state, to_luastring(program)) !== lua.LUA_OK) {
    console.error(to_jsstring(lua.lua_tostring(state, -1)));
    process.exit(1);
  }
}

module.exports = { root, toolsDir, read, readTool, load, run };
