-- Phase 4/5/6 leftovers: read-only watches, plants header, slash dispatch, view coverage.
-- Run: lua5.1 tests/release_117_phase456.lua

local function script_dir()
    local src = debug.getinfo(1, "S").source
    if type(src) == "string" and src:sub(1, 1) == "@" then
        src = src:sub(2)
    end
    return (src:match("^(.*)[/\\]") or ".")
end

local ROOT = script_dir() .. "/.."

local function load_module(rel)
    local path = ROOT .. "/" .. rel
    local fh = assert(io.open(path, "rb"))
    local text = fh:read("*a")
    fh:close()
    text = text:gsub('L"([^"]*)"', '"%1"')
    assert(loadstring(text, "@" .. path))()
end

local function read_file(rel)
    local fh = assert(io.open(ROOT .. "/" .. rel, "rb"))
    local text = fh:read("*a")
    fh:close()
    return text
end

local failures = 0
local checks = 0

local function eq(actual, expected, msg)
    checks = checks + 1
    if actual ~= expected then
        failures = failures + 1
        io.stderr:write(
            "FAIL ", msg,
            " expected=", tostring(expected),
            " got=", tostring(actual), "\n"
        )
    end
end

function towstring(s)
    return tostring(s)
end

local row = {
    watches = {
        ["uid:1"] = { enabled = true, targetStock = 4, autoGrow = false, priorityTier = 1 },
        ["uid:2"] = { enabled = false, targetStock = 4, autoGrow = false },
    },
    plantWatches = {
        ["plant:9"] = { enabled = true, targetStock = 3, autoGrow = true },
    },
}
StockPiler = {
    Watch = {},
    Util = {
        CharacterRow = function()
            return row
        end,
        T = function(key)
            return tostring(key)
        end,
    },
}
load_module("Source/Stores/WatchStore.lua")
local Watch = StockPiler.Watch
local copied = Watch.GetWatches()
copied["uid:1"].enabled = false
copied["uid:9"] = { enabled = true }
eq(row.watches["uid:1"].enabled, true, "GetWatches returns a copy of the saved watch")
eq(row.watches["uid:9"], nil, "adding a key on the copy does not create a saved watch")
local plantCopy = Watch.GetPlantWatches()
plantCopy["plant:9"].targetStock = 99
eq(row.plantWatches["plant:9"].targetStock, 3, "GetPlantWatches returns a copy")
eq(Watch.SetPriorityTier("uid:2", 1).enabled, false, "SetPriorityTier leaves a disabled watch disabled")
eq(row.watches["uid:2"].priorityTier, nil, "SetPriorityTier does not write a disabled watch")
eq(Watch.SetPriorityTier("uid:1", 3).priorityTier, 1, "SetPriorityTier clamps to the enabled count")
eq(row.watches["uid:1"].priorityTier, 1, "SetPriorityTier writes the live enabled watch")

local plants = read_file("Source/View/StockPilerTabPlants.xml")
local recipes = string.match(plants, 'name="$parentSortRecipes".-<AbsPoint x="(%d+)" y="132"')
local width = string.match(plants, 'name="$parentSortRecipes".-<AbsPoint x="(%d+)" y="28"')
eq(recipes, "856", "the Plants Recipes header starts where Stock ends")
eq(width, "76", "the Plants Recipes header closes the 4px gap before Forget")

local lines = {}
local threshold = nil
StockPiler.Util.T = function(key, tokens)
    if type(tokens) == "table" and tokens.ms ~= nil then
        return tostring(key) .. ":" .. tostring(tokens.ms)
    end
    return tostring(key)
end
StockPiler.T = StockPiler.Util.T
StockPiler.Persistence = {
    EnsureSettings = function()
        return { debugEnabled = false }
    end,
    EnsureAccount = function() end,
}
StockPiler.Debug = {
    Reply = function(msg)
        lines[#lines + 1] = tostring(msg)
    end,
}
StockPiler.Perf = {
    SetFrameThreshold = function(ms)
        threshold = ms
        return ms
    end,
    PrintSummary = function()
        lines[#lines + 1] = "summary"
    end,
    SetEnabled = function() end,
}
load_module("Source/Bootstrap.lua")
StockPiler.OnSlash("perf")
eq(lines[#lines], "summary", "bare /stp perf still prints the summary")
StockPiler.OnSlash("perf 80")
eq(threshold, 80, "/stp perf <ms> sets the hitch threshold")
eq(lines[#lines], "boot.perf.threshold:80", "/stp perf <ms> confirms the threshold")
StockPiler.OnSlash("debug")
eq(lines[#lines], "boot.debug", "exact slash commands still dispatch")

-- View modules named by #88 Phase 6.
local viewModules = {
    { "Source/View/HarvestChrome.lua", "HarvestChrome", "FireHarvestAction" },
    { "Source/View/BrewChrome.lua", "BrewChrome", "RefreshBrewUi" },
    { "Source/View/BrewTooltip.lua", "BrewTooltip", "Show" },
    { "Source/View/HarvestTooltip.lua", "HarvestTooltip", "Show" },
    { "Source/View/CraftTooltip.lua", "CraftTooltip", "Show" },
    { "Source/View/WarBoardBridge.lua", "WarBoardBridge", "OnClick" },
}
for i = 1, #viewModules do
    local rel, name, fn = viewModules[i][1], viewModules[i][2], viewModules[i][3]
    local ok = pcall(load_module, rel)
    eq(ok, true, name .. " loads")
    local mod = StockPiler[name]
    eq(type(mod) == "table" and type(mod[fn]) == "function", true, name .. "." .. fn .. " is covered")
end

if failures > 0 then
    io.stderr:write(string.format("%d/%d checks failed\n", failures, checks))
    os.exit(1)
end
print(string.format("release_117_phase456: %d checks passed", checks))
