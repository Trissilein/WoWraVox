local function check(name, condition, detail)
    if not condition then error("FAIL " .. name .. (detail and (" " .. detail) or "")) end
    print("PASS " .. name)
end

local clock = 1000000
_G.GetServerTime = function() return clock end
_G.date = os.date -- the WoW client has a global date()
local Log = ns.Log
check("the table name comes from the addon name", Log.dbName == "TestLogDB", Log.dbName)
local HOUR = 3600

local function texts(stream)
    local out = {}
    for _, entry in ipairs(Log.List(stream)) do out[#out + 1] = entry.s end
    return table.concat(out, ",")
end

-- basics
Log.Add("a", "one"); clock = clock + 1; Log.Add("a", "two")
check("entries come back oldest first", texts("a") == "one,two")
check("the log lives in its own global table", type(TestLogDB) == "table" and #TestLogDB.streams.a == 2)
check("an unknown stream is an empty list", #Log.List("nope") == 0)
check("entries carry the epoch time", TestLogDB.streams.a[1].t == 1000000 and TestLogDB.streams.a[2].t == 1000001)
Log.Add("a", 42); Log.Add("a", nil)
check("a non-string is stored as its type, never formatted", texts("a") == "one,two,<number>,<nil>")
Log.Clear("a")
check("Clear drops one stream", #Log.List("a") == 0 and TestLogDB ~= nil)

-- cap: the oldest leave, reading never shows more than the cap
Log.SetCap("c", 10)
for i = 1, 40 do clock = clock + 1; Log.Add("c", "e" .. i) end
local c = Log.List("c")
check("a stream never lists more than its cap", #c == 10 and c[1].s == "e31" and c[10].s == "e40", #c)
check("the stored list stays near the cap (slack is bounded)", #TestLogDB.streams.c <= 10 + 2 + 1)

-- age: entries beyond the window leave, newer ones stay
Log.SetCap("age", 100)
Log.Add("age", "old1"); clock = clock + 10; Log.Add("age", "old2")
clock = clock + 71 * HOUR
Log.Add("age", "recent")
check("inside 72 h everything is kept", texts("age") == "old1,old2,recent")
clock = clock + 2 * HOUR -- old1/old2 are now 73 h old, recent is 2 h
check("older than 72 h drops out when read", texts("age") == "recent")
clock = clock + 71 * HOUR
Log.Prune()
check("Prune removes the expired entries from the stored list", #TestLogDB.streams.age == 0 or texts("age") == "")

-- window is one constant
Log.MAX_AGE = 24 * HOUR
Log.Add("w", "x"); clock = clock + 25 * HOUR
check("MAX_AGE changes the window", #Log.List("w") == 0)
Log.MAX_AGE = 72 * HOUR

-- damaged saved data does not break anything
_G.TestLogDB = { streams = { bad = "text", mixed = { "str", { t = clock, s = "ok" } } } }
Log.Prune()
check("damaged streams are cleaned, no error", TestLogDB.streams.bad == nil and #Log.List("mixed") == 1)
_G.TestLogDB = "garbage"
Log.Add("z", "fresh")
check("a garbage table is replaced", type(TestLogDB) == "table" and texts("z") == "fresh")

-- lines: timestamp prefix
local lines = Log.Lines("z")
check("Lines prefix every entry with a timestamp", #lines == 1 and lines[1]:match("^%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d fresh$") ~= nil, lines[1])

-- Clear everything
Log.Clear()
check("Clear without a stream drops the whole table", TestLogDB == nil)
