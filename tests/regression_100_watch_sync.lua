-- Watch paints must run, and an error in one must not leave the tab stuck.
-- Run: lua5.1 tests/regression_100_watch_sync.lua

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

local function check(cond, msg)
    checks = checks + 1
    if cond ~= true then
        failures = failures + 1
        io.stderr:write("FAIL ", msg, "\n")
    end
end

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

local windows = {
    SPTabWatch = true,
    SPTabWatchEnable = true,
    SPTabWatchAdditives = true,
    SPTabWatchAutoBuy = true,
    SPTabWatchAutoBrew = true,
    SPTabWatchOptimisticMode = true,
    SPTabWatchHudButton = true,
    SPTabWatchCraftMacro = true,
    SPTabWatchSkillUpSkills = true,
    SPTabWatchSeedBufferEnable = true,
    SPTabWatchUpgradeSeeds = true,
    SPTabWatchList = true,
    SPTabWatchListRow1 = true,
    SPTabWatchListRow1AutoGrow = true,
}
function DoesWindowExist(name)
    return windows[name] == true
end
function WindowSetShowing() end
function WindowSetTintColor() end
function WindowSetHandleInput() end
function LabelSetText() end
function LabelSetTextColor() end
function ButtonSetDisabledFlag() end
function ButtonGetDisabledFlag()
    return false
end
function ButtonGetPressedFlag()
    return true
end

local fields = {}
local checked = {}
local presses = 0
local pressBlows = false
local allowClickDuringPaint = false
SystemData = { ActiveWindow = { name = "SPTabWatchEnable" } }

function ButtonSetCheckButtonFlag(win)
    checked[win] = true
end
function ButtonSetPressedFlag()
    presses = presses + 1
    if pressBlows then
        error("paint failed")
    end
    if allowClickDuringPaint then
        StockPilerTabWatch.OnToggleEnabled()
    end
end

StockPiler = {
    Util = {
        T = function(k) return tostring(k) end,
        CharacterRow = function()
            return {
                autoGrowEnabled = false,
                autoGrowAdditives = false,
                autoBuyEnabled = false,
                autoBrewEnabled = false,
            }
        end,
    },
    TradeSkillCaps = {
        CanAutoGrow = function() return true end,
        CanApothecary = function() return true end,
        CanBrewPotions = function() return true end,
    },
    Watch = {
        GetSeedBufferMin = function() return 5 end,
        SetCharacterField = function(key, value)
            fields[key] = value
            return true
        end,
    },
    ViewList = {
        SetIconTexture = function() end,
        ApplyRowStripe = function() end,
        ItemRarityNameColor = function() return 255, 255, 255 end,
    },
    CraftButton = {
        IsVisible = function() return true end,
        IsShowTimer = function() return false end,
        GetScale = function() return 1 end,
    },
    Macro = { IsCraftMacroEnabled = function() return true end },
    UpgradeSeed = { IsEnabled = function() return false end },
}
load_module("Source/View/StockPilerTabWatch.lua")
load_module("Source/View/StockPilerTabWatchTips.lua")

local src = io.open(ROOT .. "/Source/View/StockPilerTabWatch.lua", "rb")
local watchText = src:read("*a")
src:close()
local helper = watchText:match("local function RunSyncingUi%b()%s*(.-)\nend")
check(type(helper) == "string", "RunSyncingUi is present")
check(helper:find("syncingUi = true", 1, true) ~= nil, "RunSyncingUi sets the flag")
check(helper:find("pcall(fn)", 1, true) ~= nil, "RunSyncingUi protects the paint")
check(helper:find("RunSyncingUi(", 1, true) == nil, "RunSyncingUi does not call itself")

allowClickDuringPaint = true
StockPilerTabWatch.RefreshSkillGates()
eq(fields.autoGrowEnabled, nil, "a click during checkbox paint is ignored")
allowClickDuringPaint = false
local gatePresses = presses
check(gatePresses >= 10, "skill-gate paint presses every checkbox")
local expect = {
    "SPTabWatchEnable",
    "SPTabWatchAdditives",
    "SPTabWatchAutoBuy",
    "SPTabWatchAutoBrew",
    "SPTabWatchOptimisticMode",
    "SPTabWatchHudButton",
    "SPTabWatchCraftMacro",
    "SPTabWatchSkillUpSkills",
    "SPTabWatchSeedBufferEnable",
    "SPTabWatchUpgradeSeeds",
}
for i = 1, #expect do
    check(checked[expect[i]] == true, "painted " .. expect[i])
end
StockPilerTabWatch.OnToggleEnabled()
eq(fields.autoGrowEnabled, true, "the enable checkbox accepts a click after a clean paint")

StockPilerTabWatch._skillGatesKey = nil
presses = 0
StockPilerTabWatch.RefreshHudButtonUi()
check(presses >= 2, "the HUD and craft-macro checkboxes paint")
eq(checked.SPTabWatchHudButton, true, "the HUD checkbox was painted again")
eq(checked.SPTabWatchCraftMacro, true, "the craft-macro checkbox was painted again")

SPTabWatchList = { numVisibleRows = 1, PopulatorIndices = { 1 } }
StockPilerTabWatch.listData = {
    { name = "Heal", autoGrow = true, hideAutoGrow = false, potionKey = "uid:9" },
}
presses = 0
StockPilerTabWatch.UpdateRows({ forceQuietPaint = true })
check(checked.SPTabWatchListRow1AutoGrow == true, "the row AutoGrow checkbox paints")
check(presses >= 1, "UpdateRows presses the AutoGrow checkbox")
fields.autoGrowEnabled = nil
StockPilerTabWatch.OnToggleEnabled()
eq(fields.autoGrowEnabled, true, "a click works after the row paint")

StockPilerTabWatch._skillGatesKey = nil
pressBlows = true
local okPaint, errPaint = pcall(function()
    StockPilerTabWatch.RefreshSkillGates()
end)
eq(okPaint, false, "a checkbox paint error is reported")
check(tostring(errPaint):find("paint failed", 1, true) ~= nil, "the error is the paint itself")
check(tostring(errPaint):find("stack overflow", 1, true) == nil, "the paint does not recurse")
pressBlows = false
fields.autoGrowEnabled = nil
StockPilerTabWatch.OnToggleEnabled()
eq(fields.autoGrowEnabled, true, "the flag is clear after a paint error")

if failures > 0 then
    io.stderr:write(string.format("%d/%d checks failed\n", failures, checks))
    os.exit(1)
end
print(string.format("regression_100_watch_sync: %d checks passed", checks))
