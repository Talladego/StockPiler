-- #108 review: plant forget writes the live watch, hot reads do not copy, tooltip restore.
-- Run: lua5.1 tests/release_117_review108.lua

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
    autoGrowEnabled = true,
    watches = {
        ["uid:1"] = { enabled = true, targetStock = 40, autoGrow = true, priorityTier = 1 },
    },
    plantWatches = {
        ["plant:9"] = { enabled = true, targetStock = 3, autoGrow = true },
    },
}
StockPiler = {
    Util = {
        CharacterRow = function()
            return row
        end,
        T = function(key)
            return tostring(key)
        end,
        ToNarrow = function(value)
            return tostring(value or "")
        end,
    },
    TradeSkillCaps = {
        CanAutoGrow = function()
            return true
        end,
    },
}
load_module("Source/Stores/WatchStore.lua")
local Watch = StockPiler.Watch
local getterCalls = 0
local origGetWatches = Watch.GetWatches
local origGetPlantWatches = Watch.GetPlantWatches
local origGetWatch = Watch.GetWatch
local origGetPlantWatch = Watch.GetPlantWatch
Watch.GetWatches = function(...)
    getterCalls = getterCalls + 1
    return origGetWatches(...)
end
Watch.GetPlantWatches = function(...)
    getterCalls = getterCalls + 1
    return origGetPlantWatches(...)
end
Watch.GetWatch = function(...)
    getterCalls = getterCalls + 1
    return origGetWatch(...)
end
Watch.GetPlantWatch = function(...)
    getterCalls = getterCalls + 1
    return origGetPlantWatch(...)
end

getterCalls = 0
for _ = 1, 4 do
    Watch.CountEnabled()
    Watch.NextPriorityTier("uid:1")
    Watch.GetPriorityTier("uid:1")
    Watch.HasAnyAutoGrow()
    Watch.CountEnabledPlantWatches()
    Watch.AllEnabledPotionWatchesStocked()
    Watch.CollectShortEnabledWatches()
    Watch.ShouldAutoGrowPlant("plant:9")
end
eq(getterCalls, 0, "watch helpers read the live tables and do not copy")

local gen = Watch.GetGen()
eq(Watch.RemovePlantWatch("plant:9"), true, "RemovePlantWatch reports the saved row")
eq(row.plantWatches["plant:9"], nil, "RemovePlantWatch clears the live plant watch")
eq(Watch.GetGen(), gen + 1, "RemovePlantWatch bumps the watch generation")

row.plantWatches["plant:9"] = { enabled = true, targetStock = 3, autoGrow = true }
load_module("Source/Knowledge/Catalog.lua")
gen = Watch.GetGen()
eq(StockPiler.Catalog.ForgetPlant(9), true, "ForgetPlant removes the plant watch")
eq(row.plantWatches["plant:9"], nil, "ForgetPlant clears the saved plant watch, not a copy")
eq(Watch.GetGen(), gen + 1, "ForgetPlant bumps the watch generation")

----------------------------------------------------------------
-- ClearTooltip restores NUM_ROWS when the stock clear throws.
----------------------------------------------------------------

Tooltips = {
    NUM_ROWS = 5,
    ClearTooltip = function()
        return "cleared"
    end,
}
function DoesWindowExist()
    return false
end
load_module("Source/View/RecipeTooltip.lua")
local RecipeTooltip = StockPiler.RecipeTooltip
RecipeTooltip.WarmRows(1)
RecipeTooltip._raisedRows = 20
RecipeTooltip._numRows = 20
eq(Tooltips.ClearTooltip(), "cleared", "ClearTooltip returns the stock result")
eq(Tooltips.NUM_ROWS, 5, "ClearTooltip restores NUM_ROWS after a normal clear")

RecipeTooltip.Shutdown()
RecipeTooltip._origClearTooltip = nil
RecipeTooltip._clearWrapper = nil
Tooltips.NUM_ROWS = 5
Tooltips.ClearTooltip = function()
    error("clear boom")
end
RecipeTooltip.WarmRows(1)
RecipeTooltip._raisedRows = 20
RecipeTooltip._numRows = 20
local ok, err = pcall(Tooltips.ClearTooltip)
eq(ok, false, "a throwing stock clear still fails the caller")
eq(string.find(tostring(err), "clear boom", 1, true) ~= nil, true,
    "the stock clear error message is preserved")
eq(Tooltips.NUM_ROWS, 5, "ClearTooltip restores NUM_ROWS when the stock clear throws")

if failures > 0 then
    io.stderr:write(string.format("%d/%d checks failed\n", failures, checks))
    os.exit(1)
end
print(string.format("release_117_review108: %d checks passed", checks))
