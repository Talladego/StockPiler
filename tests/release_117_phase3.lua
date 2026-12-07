-- Phase 3 correctness. Run: lua5.1 tests/release_117_phase3.lua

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
function WStringToString(s)
    return tostring(s)
end

----------------------------------------------------------------
-- Harvest fallback prepares before it locks, then harvests the plot.
----------------------------------------------------------------

StockPiler = {
    Util = { NowSec = function() return 10 end, T = function(k) return tostring(k) end },
    Garden = { GetPlots = function() return { [1] = { stage = 4 } } end },
    TradeSkillCaps = { CanAutoGrow = function() return true end },
    CultivatorAdapter = {},
}
local harvested = 0
function StockPiler.CultivatorAdapter.HarvestPlot(plotNum)
    harvested = plotNum
    return true
end
load_module("Source/Grow.lua")
eq(StockPiler.Grow.HarvestClick(), true, "the harvest fallback runs")
eq(harvested, 1, "the harvest fallback harvests the ready plot")
check(StockPiler.Grow.IsHarvestOpActive() == true, "the harvest lock still greys the button")

----------------------------------------------------------------
-- keepOne does not refine the last plant needed for a brew.
----------------------------------------------------------------

StockPiler = {
    Util = { T = function(k) return tostring(k) end, ToNarrow = function(v) return tostring(v or "") end },
}
load_module("Source/SkillUp.lua")
local SU = StockPiler.SkillUp
SU.ShouldApoBrew = function() return true end
SU.BuildApoBrewRecipe = function() return nil, "need_resin" end
SU.ApoTargetTier = function() return 1 end
SU.PlantBrewSurplus = function() return 1 end
SU.ListApoBagMaterials = function()
    return { { uid = 7, seedUid = 8, spec = { role = "main" }, bagCount = 1 } }
end
StockPiler.SeedMap = { IsGrowableSpec = function() return true end }
StockPiler.Inventory = { CountByUid = function() return 1 end }
StockPiler.Refine = { CountRefinablePlants = function() return 5 end }
eq(SU.HasApoResinRefinePlant(), false, "the last brew plant is not refined for resin")

----------------------------------------------------------------
-- Pending learn is kept only while it is fresh and not a re-arm.
----------------------------------------------------------------

StockPiler = { Util = { NowSec = function() return 100 end } }
load_module("Source/Knowledge/BrewLearn.lua")
local BL = StockPiler.BrewLearn
BL._pendingCraft = {
    materials = { { role = "main", uid = 1 } },
    fromPerform = true,
    rearmed = false,
    at = 100,
    potionCountsBefore = { [9] = 1 },
}
eq(BL.CompletePendingCraftLearn({}), false, "a fresh pending learn waits for the bag")
check(type(BL._pendingCraft) == "table", "a fresh non-rearmed pending learn is kept")
BL._pendingCraft.at = 100 - 46
eq(BL.CompletePendingCraftLearn({}), false, "an old pending learn does not wait")
eq(BL._pendingCraft, nil, "an old pending learn is cleared")
BL._pendingCraft = {
    materials = { { role = "main", uid = 1 } },
    fromPerform = true,
    rearmed = true,
    at = 100,
    potionCountsBefore = { [9] = 1 },
}
eq(BL.CompletePendingCraftLearn({}), false, "a rearmed pending learn does not wait")
eq(BL._pendingCraft, nil, "a rearmed pending learn is cleared")

----------------------------------------------------------------
-- Expiry cooldown is only the seed that actually expired.
----------------------------------------------------------------

StockPiler = { Util = { NowSec = function() return 10 end } }
load_module("Source/Refine.lua")
local Refine = StockPiler.Refine
local outstanding = { [11] = 2, [22] = 3 }
StockPiler.RefinePipeline = {
    Snapshot = function()
        return { [11] = 2, [22] = 3 }
    end,
    ExpireStuck = function()
        outstanding[11] = 0
        return true
    end,
    GetOutstanding = function(uid)
        return outstanding[uid] or 0
    end,
}
Refine._pendingByPlant = { [1] = true, [2] = true, [3] = true }
Refine._pendingSeedByPlant = { [1] = 11, [2] = 22, [3] = 33 }
eq(Refine.ExpireStuckOutstanding(), true, "an expired refine is cleared")
check(tonumber(Refine._seedBufferCooldownUntil[11]) ~= nil, "the expired seed cools down")
eq(Refine._seedBufferCooldownUntil[22], nil, "a seed that is still outstanding does not cool down")
eq(Refine._seedBufferCooldownUntil[33], nil, "a seed that did not expire does not cool down")
eq(Refine._pendingSeedByPlant[1], nil, "the expired seed's pending row is cleared")
eq(Refine._pendingSeedByPlant[2], 22, "the other pending seed stays")

----------------------------------------------------------------
-- Learned item level is not the character rank.
----------------------------------------------------------------

StockPiler = {
    Account = { items = {} },
    Util = { T = function(k) return tostring(k) end },
}
load_module("Source/Knowledge/Items.lua")
StockPiler.Account.items["4"] = { uniqueID = 4, name = "Vial", iLevel = 200, skillReq = 200 }
local asItem = StockPiler.Items.AsItemData(4)
eq(asItem.iLevel, 200, "the learned item keeps its item level")
eq(asItem.level, 0, "item level is not copied into the rank requirement")

----------------------------------------------------------------
-- A brewed recipe keeps its slots. The import is an extra key.
----------------------------------------------------------------

local recipes = {}
local potions = {}
StockPiler = {
    Account = { recipes = recipes, potions = potions, items = {} },
    Knowledge = {
        Recipes = function() return recipes end,
        Potions = function() return potions end,
    },
    Util = {
        T = function(k) return tostring(k) end,
        ToNarrow = function(v) return tostring(v or "") end,
        CharacterRow = function() return nil end,
    },
}
load_module("Source/Knowledge/RecipeSpec.lua")
load_module("Source/Knowledge/RecipeSpecTail.lua")
local RS = StockPiler.RecipeSpec
RS.SlimRecipeForStorage = function() end
local keyMode = "same"
RS.RecipeSpecKey = function(slots)
    if keyMode == "same" then
        return "rk:same"
    end
    return "rk:" .. tostring(slots[1].uid)
end
local oldSlots = { { uid = 1, role = "main" } }
local rk = "rk:same"
recipes[rk] = {
    recipeSpecKey = rk,
    slots = oldSlots,
    brewSuccesses = 2,
    outputUid = 9,
}
eq(RS.ImportSharedRecipe(9, { { uid = 2, role = "main" } }, { out = { uniqueID = 9, name = "Heal" } }), "imported", "a shared recipe imports")
eq(recipes[rk].slots[1].uid, 1, "a brewed recipe keeps its slots")
keyMode = "alt"
eq(RS.ImportSharedRecipe(9, { { uid = 3, role = "main" } }, { out = { uniqueID = 9, name = "Heal" } }), "imported", "a different shared recipe imports")
eq(recipes[rk].slots[1].uid, 1, "the brewed recipe is still not replaced")
check(type(recipes["rk:3"]) == "table", "the other fingerprint is stored")
local potionKey = nil
for key, _ in pairs(potions) do
    potionKey = key
end
check(potionKey ~= nil, "the import is attached to the potion")
local keys = potions[potionKey].recipeKeys or {}
local linked = false
for i = 1, #keys do
    if keys[i] == "rk:3" then
        linked = true
    end
end
check(linked == true, "the import is kept as an alternative recipe key")

----------------------------------------------------------------
-- A vendor-shaped bonus item is not a plant. A plant role still is.
-- A stored skill requirement of 0 falls through to the real requirement.
----------------------------------------------------------------

StockPiler = {
    Util = { ToNarrow = function(v) return tostring(v or "") end, T = function(k) return tostring(k) end },
    Inventory = { GetSnapGen = function() return 1 end },
    VendorAdapter = { _matchIndexGen = 0 },
    Knowledge = { GetGen = function() return 1 end },
}
load_module("Source/Knowledge/SeedMap.lua")
load_module("Source/Knowledge/SeedMapLadders.lua")
local SM = StockPiler.SeedMap
eq(SM.ItemLooksLikeRefinablePlant({
    uniqueID = 50,
    cultivationType = 0,
    craftingBonus = { { bonusReference = 1, bonusValue = 1 } },
    name = "Vendor Gear",
}), false, "a bonus item without a plant role is not a plant")
eq(SM.ItemLooksLikeRefinablePlant({
    uniqueID = 51,
    cultivationType = 0,
    craftingRole = "main",
    craftingBonus = { { bonusReference = 1, bonusValue = 1 } },
    name = "Plain Plant",
}), true, "a main with a crafting bonus is still a plant")
eq(SM.ItemSkillReq({ skillReq = 0, skillLevel = 40 }), 40, "a stored skill requirement of 0 is unknown")

SM._familyLadderCache = { sentinel = true }
SM._familyLadderCacheKey = "1:1:0"
eq(SM.BuildAllFamilyLadders().sentinel, true, "an unchanged ladder cache is reused")
StockPiler.Inventory.GetSnapGen = function() return 2 end
check(SM.BuildAllFamilyLadders().sentinel ~= true, "a bag change rebuilds the family ladders")

local ladderBuilds = 0
SM.BuildAllFamilyLadders = function()
    ladderBuilds = ladderBuilds + 1
    return {}
end
SM._genusLadderCache = nil
SM.GetGenusLadder("missing-genus")
SM.GetGenusLadder("missing-genus")
eq(ladderBuilds, 1, "a missing genus ladder is cached")

SM._resolveSeedSnap = 2
SM._resolveSeedByPlant = { [5] = 99 }
local resolved = SM.ResolveSeedUidForPlant(5, { skillReq = 20 })
check(resolved ~= 99, "a different plant requirement does not reuse the old seed")

----------------------------------------------------------------
-- Seed-buffer short memo includes the buffer minimum and the options.
----------------------------------------------------------------

load_module("Source/Knowledge/RecipeSpec.lua")
load_module("Source/Knowledge/RecipeSpecTail.lua")
StockPiler.Watch = {
    IsSeedBufferEnabled = function() return true end,
    GetSeedBufferMin = function() return 9 end,
}
StockPiler.RecipeSpec.WatchHasSeedBufferShort({ recipeSpecKey = "rk" }, { side = "a" })
eq(StockPiler.RecipeSpec._seedBufferShortMemo.bufferMin, 9, "the seed-buffer memo stores the minimum")
eq(StockPiler.RecipeSpec._seedBufferShortMemo.optKey, "side=a", "the seed-buffer memo stores the options")

----------------------------------------------------------------
-- A published plan is skill-gated before it is stored.
----------------------------------------------------------------

local planner = io.open(ROOT .. "/Source/Planner/Planner.lua", "rb")
local plannerText = planner:read("*a")
planner:close()
local function slice(text, first, last)
    local a = text:find(first, 1, true)
    local b = text:find(last, 1, true)
    if a == nil or b == nil or b <= a then
        return ""
    end
    return text:sub(a, b)
end
local publish = slice(plannerText, "local function PublishPlan", "local function RefreshStaleCtx")
check(publish ~= "", "PublishPlan is present")
local gateAt = publish:find("RefreshRowSkillGate", 1, true) or 0
local stampAt = publish:find("StampPlanTipPresentation", 1, true) or 0
check(gateAt > 0 and stampAt > gateAt, "skill gates run before the plan is stored")
local cheap = slice(plannerText, "local function TryCheapRebuild", "local function TryGardenPatch")
check(cheap ~= "", "cheap rebuild is present")
check(cheap:find("RefreshSkillGateStatuses", 1, true) == nil, "cheap rebuild does not gate after publish")

if failures > 0 then
    io.stderr:write(string.format("%d/%d checks failed\n", failures, checks))
    os.exit(1)
end
print(string.format("release_117_phase3: %d checks passed", checks))
