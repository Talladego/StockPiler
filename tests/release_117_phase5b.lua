-- Phase 5 remaining splits keep the public names and the load order.
-- Run: lua5.1 tests/release_117_phase5b.lua

local H = assert(loadfile("tests/helpers/harness.lua"))()
local check, eq, finish = H.suite("release_117_phase5b")

function towstring(s)
    return tostring(s)
end
function WStringToString(s)
    return tostring(s)
end

local mod = H.read("StockPiler.mod")
local function after(earlier, later, msg)
    local a = mod:find(earlier, 1, true) or 0
    local b = mod:find(later, 1, true) or 0
    check(a > 0 and b > a, msg)
end
after("Source/Knowledge/RecipeSpec.lua", "Source/Knowledge/RecipeSpecTail.lua",
    "the recipe spec tail loads after RecipeSpec")
after("Source/Knowledge/SeedMap.lua", "Source/Knowledge/SeedMapLadders.lua",
    "the ladder file loads after SeedMap")
after("Source/Planner/Planner.lua", "Source/Planner/PlannerDump.lua",
    "the planner dump file loads after Planner")
after("Source/Knowledge/RecipeLinkCodec.lua", "Source/View/RecipeLink.lua",
    "the recipe link codec loads before the share UI")
local xml = H.read("Source/View/StockPilerTabWatch.xml")
after_xml = xml:find("StockPilerTabWatch.lua", 1, true) or 0
local tipsAt = xml:find("StockPilerTabWatchTips.lua", 1, true) or 0
check(after_xml > 0 and tipsAt > after_xml, "the watch tips script follows the watch tab")
check(mod:find("Source/View/StockPilerTabWatchTips.lua", 1, true) == nil,
    "the watch tips file is not loaded again from the mod")

StockPiler = {
    Util = {
        T = function(k) return tostring(k) end,
        ToNarrow = function(v) return tostring(v or "") end,
        CharacterRow = function() return nil end,
    },
    Account = { recipes = {}, potions = {}, items = {} },
    Knowledge = {},
}
H.load_module("Source/Knowledge/RecipeSpec.lua")
check(type(StockPiler.RecipeSpec.RecipeSpecKey) == "function", "RecipeSpecKey is still public")
check(type(StockPiler.RecipeSpec.WatchHasSeedBufferShort) == "function",
    "WatchHasSeedBufferShort is still public")
check(type(StockPiler.RecipeSpec._priv) == "table", "RecipeSpec shares helpers on a private table")

H.load_module("Source/Knowledge/SeedMap.lua")
check(type(StockPiler.SeedMap.ItemLooksLikeRefinablePlant) == "function",
    "ItemLooksLikeRefinablePlant is still public")
check(type(StockPiler.SeedMap.BuildAllFamilyLadders) == "function",
    "BuildAllFamilyLadders is still public")

StockPiler.Planner = nil
H.load_module("Source/Planner/Planner.lua")
check(type(StockPiler.Planner.Build) == "function", "Planner.Build is still public")
check(type(StockPiler.Planner.Dump) == "function", "Planner.Dump is still public")

H.load_module("Source/Knowledge/RecipeLinkCodec.lua")
H.load_module("Source/View/RecipeLink.lua")
check(type(StockPiler.RecipeLink.EncodeSlots) == "function", "EncodeSlots is still public")
check(type(StockPiler.RecipeLink.ShareFields) == "function", "ShareFields is still public")

function DoesWindowExist()
    return false
end
StockPiler.Util.CharacterRow = function() return {} end
H.load_module("Source/View/StockPilerTabWatch.lua")
check(type(StockPilerTabWatch.RefreshSkillGates) == "function", "RefreshSkillGates is still public")
check(type(StockPilerTabWatch.OnMouseOverStatus) == "function", "OnMouseOverStatus is still public")
check(type(StockPilerTabWatch.PlantStockTipText) == "function", "PlantStockTipText is still public")

finish()
