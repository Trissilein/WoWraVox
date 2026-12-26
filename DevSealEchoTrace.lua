local _, ns = ...
local echo = ns.SealEcho
if not echo then return end

local maxLines = 600
local store, startedAt
local previous = {}

local function append(line)
    local lines = store.lines
    lines[#lines + 1] = line
    if #lines > maxLines then table.remove(lines, 1) end
end

function echo.IsProbing()
    local db = WoWraVoxProfilesDB
    if type(db) ~= "table" then return false end
    if store and db.sealEchoProbe == store then return true end
    store = type(db.sealEchoProbe) == "table" and db.sealEchoProbe or {}
    store.lines = type(store.lines) == "table" and store.lines or {}
    while #store.lines >= maxLines do table.remove(store.lines, 1) end
    store.time = date("%Y-%m-%d %H:%M:%S")
    db.sealEchoProbe = store
    startedAt, previous = GetTime(), {}
    append("Session " .. store.time)
    return true
end

function echo.Trace(key, detail)
    if not echo.IsProbing() or previous[key] == detail then return end
    previous[key] = detail
    append(("%.2f %s %s"):format(GetTime() - startedAt, key, detail))
end

function echo.TraceAuraUpdate(update)
    echo.Trace("UNIT_AURA", InCombatLockdown() and "combat" or "rest")
    if type(update) ~= "table" or (issecretvalue and issecretvalue(update))
        or (issecrettable and issecrettable(update)) then return end
    for _, key in ipairs({ "addedAuras", "updatedAuraInstanceIDs", "removedAuraInstanceIDs" }) do
        local list = update[key]
        if type(list) == "table" and not (issecretvalue and issecretvalue(list))
            and not (issecrettable and issecrettable(list)) then
            echo.Trace("UNIT_AURA " .. key, tostring(#list))
        end
    end
end
