-- Bounded diagnostic logs in their own global table "<AddonName>LogDB" (WoWraVoxLogDB, TrisThreatLogDB). The tiny
-- companion addon TrisLogs declares that table as SavedVariables, so it lands in a separate file; without the
-- companion the log lives only for the session. Each stream is a list of { t = epoch seconds, s = text }.
-- Two limits: entries older than MAX_AGE leave, and a stream never keeps more than its cap (oldest first).
local addonName, ns = ...

local Log = {}
ns.Log = Log

Log.dbName = (addonName or "") .. "LogDB"
Log.MAX_AGE = 72 * 3600 -- seconds; one place to change the window (24 h = 24 * 3600, 48 h = 48 * 3600)
Log.DEFAULT_CAP = 400   -- entries per stream when SetCap was not called
Log.PRUNE_EVERY = 64    -- the age check runs on every 64th Add (and on Prune)

local caps, adds = {}, 0

local function now()
    return (GetServerTime and GetServerTime()) or time()
end

local function streams()
    local db = _G[Log.dbName]
    if type(db) ~= "table" then db = {}; _G[Log.dbName] = db end
    if type(db.streams) ~= "table" then db.streams = {} end
    return db.streams
end

local function capOf(stream) return caps[stream] or Log.DEFAULT_CAP end

-- Drops the expired entries at the front and then anything over the cap. A list is oldest-first.
local function trim(list, cap, cutoff)
    local count, drop = #list, 0
    while drop < count do
        local entry = list[drop + 1]
        if type(entry) == "table" and type(entry.t) == "number" and entry.t >= cutoff then break end
        drop = drop + 1
    end
    if count - drop > cap then drop = count - cap end
    if drop <= 0 then return end
    local keep = count - drop
    for i = 1, keep do list[i] = list[i + drop] end
    for i = keep + 1, count do list[i] = nil end
end

function Log.SetCap(stream, cap) caps[stream] = cap end

-- Appends one line. Anything but a string is stored as its type name (a secret value must never be formatted here).
function Log.Add(stream, text)
    if type(text) ~= "string" then text = "<" .. type(text) .. ">" end
    local all = streams()
    local list = all[stream]
    if not list then list = {}; all[stream] = list end
    local t = now()
    list[#list + 1] = { t = t, s = text }
    adds = adds + 1
    local cap = capOf(stream)
    -- Trimming shifts the list, so it is batched: the size check only fires with 25 % slack over the cap.
    if #list > cap + math.floor(cap / 4) then trim(list, cap, t - Log.MAX_AGE)
    elseif adds % Log.PRUNE_EVERY == 0 then trim(list, cap, t - Log.MAX_AGE) end
end

-- Age and cap for every stream (login, before a report is read).
function Log.Prune()
    local cutoff = now() - Log.MAX_AGE
    for name, list in pairs(streams()) do
        if type(list) == "table" then trim(list, capOf(name), cutoff) else streams()[name] = nil end
    end
end

-- The stored entries of a stream, oldest first, already pruned.
function Log.List(stream)
    local list = streams()[stream]
    if type(list) ~= "table" then return {} end
    trim(list, capOf(stream), now() - Log.MAX_AGE)
    return list
end

-- "2026-11-28 15:07:12 text" lines, oldest first.
function Log.Lines(stream)
    local out = {}
    for _, entry in ipairs(Log.List(stream)) do
        out[#out + 1] = (date and date("%Y-%m-%d %H:%M:%S", entry.t) or tostring(entry.t)) .. " " .. entry.s
    end
    return out
end

function Log.Clear(stream)
    if stream then streams()[stream] = nil else _G[Log.dbName] = nil end
end
