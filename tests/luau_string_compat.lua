-- WAR-64 Luau: towstring is tostring, so names and templates are plain strings.
-- Run: lua5.1 tests/luau_string_compat.lua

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

local function check(cond, msg)
    checks = checks + 1
    if cond ~= true then
        failures = failures + 1
        io.stderr:write("FAIL ", msg, "\n")
    end
end

function towstring(s)
    return tostring(s)
end

StockPiler = {
    Util = {
        T = function(key, tokens)
            if type(tokens) == "table" and tokens.name ~= nil then
                return tostring(key) .. ":" .. tostring(tokens.name)
            end
            return tostring(key)
        end,
        ToNarrow = function(value)
            return tostring(value or "")
        end,
    },
    Locale = {
        ResolveTemplate = function(key)
            if key == "effect.short.str" then
                return "STR-STRING"
            end
            if key == "effect.full.str" then
                return "Strength from a string template"
            end
            return nil
        end,
    },
}
StockPiler.T = StockPiler.Util.T

load_module("Source/Knowledge/Classify.lua")
eq(tostring(StockPiler.Classify.EffectShortLabel("str")), "STR-STRING",
    "EffectShortLabel uses a string template")
eq(tostring(StockPiler.Classify.EffectFullLabel("str")), "Strength from a string template",
    "EffectFullLabel uses a string template")

----------------------------------------------------------------
-- AutoBuy hover: a string job name wins over the numeric uid.
----------------------------------------------------------------
load_module("Source/View/StockPilerTabWatch.lua")
local tipped = nil
StockPilerTabWatch._priv.Tip = function(msg)
    tipped = tostring(msg)
end
load_module("Source/View/StockPilerTabWatchTips.lua")

local jobName = "Armor Scales"
StockPiler.Buy = {
    CollectBuyJobs = function()
        return { { uid = 11, name = jobName, deficit = 2 } }
    end,
}
StockPiler.VendorAdapter = {
    IsStoreOpen = function()
        return false
    end,
}
StockPiler.Inventory = {
    GetSample = function()
        return { name = "Bag Herb" }
    end,
}
StockPilerTabWatch.OnMouseOverAutoBuy()
check(tipped ~= nil and string.find(tipped, "Armor Scales", 1, true) ~= nil,
    "AutoBuy tip shows a string item name")
check(tipped ~= nil and string.find(tipped, ":11", 1, true) == nil,
    "AutoBuy tip does not fall back to the numeric uid")

jobName = ""
tipped = nil
StockPilerTabWatch.OnMouseOverAutoBuy()
check(tipped ~= nil and string.find(tipped, "Bag Herb", 1, true) ~= nil,
    "an empty string name falls through to the bag sample")

jobName = ""
StockPiler.Inventory.GetSample = function()
    return nil
end
StockPiler.Items = nil
tipped = nil
StockPilerTabWatch.OnMouseOverAutoBuy()
check(tipped ~= nil and string.find(tipped, "11", 1, true) ~= nil,
    "an empty string name with no sample uses the uid")

----------------------------------------------------------------
-- Potions row uses a non-empty string levelText.
----------------------------------------------------------------
local levelText = "Lv 42"
StockPiler.Settings = {
    potionNameFilter = "",
    potionEffectFilter = "",
    potionSortColumn = "name",
    potionSortAscending = true,
}
StockPiler.Persistence = {
    EnsureSettings = function()
        return StockPiler.Settings
    end,
}
StockPiler.ViewList = {
    EffectFilterSignature = function()
        return "sig"
    end,
    PaintClearButton = function() end,
    InitEffectCombo = function() end,
    SyncEffectCombo = function() end,
    UpdateSortArrows = function() end,
    ItemRarityNameColor = function()
        return 255, 255, 255
    end,
    FormatSignedStat = function()
        return ""
    end,
    FormatPercentStat = function()
        return ""
    end,
    EffectTextForRow = function(key)
        return tostring(key or "")
    end,
}
StockPiler.Knowledge = { GetGen = function() return 1 end }
StockPiler.Watch = { GetGen = function() return 1 end }
StockPiler.RecipeSpec = {
    GetRecipeStatsGen = function() return 1 end,
    GetRecipeDisplayGen = function() return 1 end,
}
StockPiler.Catalog = {
    ListPotionRecipeEntries = function()
        return {
            { potionKey = "heal", name = "Heal", effectKey = "heal", outputUid = 1 },
        }
    end,
    GetWatch = function()
        return { enabled = false }
    end,
    PotionHaveCombined = function()
        return 0
    end,
}
StockPiler.Classify.GetPotionStats = function()
    return {
        level = 10,
        rank = 10,
        levelText = levelText,
        effectKey = "heal",
    }
end
function DoesWindowExist(name)
    return name == "SPTabPotions"
end
load_module("Source/View/StockPilerTabPotions.lua")
StockPilerTabPotions.Refresh()
eq(tostring(StockPilerTabPotions.listData[1].levelText), "Lv 42",
    "a non-empty string levelText is shown")

levelText = ""
StockPilerTabPotions._builtKey = nil
StockPilerTabPotions._builtRows = nil
StockPilerTabPotions.Refresh()
eq(tostring(StockPilerTabPotions.listData[1].levelText), "10",
    "an empty string levelText falls back to the level number")

if failures > 0 then
    io.stderr:write(string.format("%d/%d checks failed\n", failures, checks))
    os.exit(1)
end
print(string.format("luau_string_compat: %d checks passed", checks))
