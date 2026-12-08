-- AutoBrew must load the recipe's Goldweed and Gobswort, not swap in Resin.
-- Run: lua5.1 tests/autobrew_reagents_90.lua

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

-- Same uids as tests/prefer_growable_share.lua, plus Pristine Arboreal Resin.
local VIAL = 2001
local MAIN = 1001
local GOLD = 3020048
local GOB = 3001
local RESIN = 3019

GameData = {
    CultivationTypes = { NONE = 0, SEED = 1, SPORE = 5 },
    ItemTypes = { CRAFTING = 34, POTION = 31 },
    TradeSkills = { APOTHECARY = 4, CULTIVATION = 7 },
    CraftingItemType = {
        STABILIZER = 1,
        MAIN_INGREDIENT = 2,
        EXTENDER = 3,
        MULTIPLIER = 4,
        CONTAINER = 5,
        CONTAINER_DYE = 6,
        GOLDWEED = 10,
        STIMULANT = 18,
    },
}

function GetGameTime()
    return 10000
end

StockPiler = {
    Persistence = {
        GetCharacterBucket = function()
            return {}
        end,
    },
    Settings = { characters = {} },
    Account = {
        items = {},
        grows = {},
        refines = {},
        recipes = {},
        potions = {},
        skillUpRates = {},
    },
    FrameCounter = 3,
}
StockPiler.T = function(key)
    return tostring(key)
end

load_module("Source/Core/Util.lua")
load_module("Source/Stores/KnowledgeStore.lua")
load_module("Source/Knowledge/MaterialSpec.lua")
load_module("Source/Knowledge/MaterialExceptions.lua")
load_module("Source/Knowledge/Items.lua")
load_module("Source/Knowledge/RecipeSpec.lua")
load_module("Source/Knowledge/RecipeSpecTail.lua")
load_module("Source/Knowledge/SeedMap.lua")
load_module("Source/Knowledge/SeedMapLadders.lua")
load_module("Source/Brew.lua")

local CIT = GameData.CraftingItemType
local B = StockPiler.MaterialSpec.CraftBonusRefs()

local function bonusList(map)
    local list = {}
    for ref, val in pairs(map) do
        list[#list + 1] = { bonusReference = ref, bonusValue = val }
    end
    return list
end

-- Recipe shape from tests/prefer_growable_share.lua (container, main,
-- Goldweed x2, Gobswort x1). Bonuses are the live item stats:
-- Goldweed +10 stability and +1 multiplier, Resin +10 stability and +1
-- duration, Gobswort +16 duration. Slot type and skill come from the item.
local function recipeSlot(role, uid, name, perCraft, typeRef, bonuses)
    local full = {}
    for ref, val in pairs(bonuses) do
        full[ref] = val
    end
    full[B.TYPE] = typeRef
    full[B.CRAFTING_LEVEL] = 200
    full[B.CRAFTING_FAMILY] = 4
    return {
        role = role,
        uid = uid,
        perCraft = perCraft,
        name = name,
        spec = {
            uid = uid,
            role = role,
            name = name,
            tradeSkill = 4,
            skillLevel = 200,
            cultivationType = 0,
            slotType = typeRef,
            bonuses = full,
        },
    }
end

local recipe = {
    slots = {
        recipeSlot("container", VIAL, "Artisan's Glass Vial", 1, CIT.CONTAINER, {
            [B.STABILITY] = 2,
            [B.POWER] = 1,
        }),
        recipeSlot("main", MAIN, "Bitter Grumpleaf", 1, CIT.MAIN_INGREDIENT, {
            [B.STABILITY] = -22,
            [B.POWER] = 17,
            [B.EFFECT] = 35,
        }),
        recipeSlot("stabilizer", GOLD, "Majestic Goldweed", 2, CIT.GOLDWEED, {
            [B.STABILITY] = 10,
            [B.MULTIPLIER] = 1,
        }),
        recipeSlot("extender", GOB, "Taut Gobswort", 1, CIT.EXTENDER, {
            [B.DURATION] = 16,
            [B.SPECIAL_CHANCE] = 1,
        }),
    },
}

local function bagItem(uid, name, typeRef, bonuses, stack)
    local full = {}
    for ref, val in pairs(bonuses) do
        full[ref] = val
    end
    full[B.TYPE] = typeRef
    full[B.CRAFTING_LEVEL] = 200
    full[B.CRAFTING_FAMILY] = 4
    return {
        uniqueID = uid,
        name = name,
        stackCount = stack or 5,
        cultivationType = 0,
        itemType = 34,
        craftingSkillRequirement = 200,
        craftingBonus = bonusList(full),
    }
end

local slots = {
    [11] = bagItem(GOLD, "Majestic Goldweed", CIT.GOLDWEED, {
        [B.STABILITY] = 10,
        [B.MULTIPLIER] = 1,
    }, 4),
    [12] = bagItem(GOB, "Taut Gobswort", CIT.EXTENDER, {
        [B.DURATION] = 16,
        [B.SPECIAL_CHANCE] = 1,
    }, 4),
    [13] = bagItem(RESIN, "Pristine Arboreal Resin", CIT.STABILIZER, {
        [B.STABILITY] = 10,
        [B.DURATION] = 1,
    }, 8),
    [1] = bagItem(VIAL, "Artisan's Glass Vial", CIT.CONTAINER, {
        [B.STABILITY] = 2,
        [B.POWER] = 1,
    }, 4),
    [2] = bagItem(MAIN, "Bitter Grumpleaf", CIT.MAIN_INGREDIENT, {
        [B.STABILITY] = -22,
        [B.POWER] = 17,
        [B.EFFECT] = 35,
    }, 4),
}

StockPiler.BagAdapter = {
    FetchLight = function()
        return { { bagType = "craft", slots = slots } }
    end,
    FetchForce = function()
        return { { bagType = "craft", slots = slots } }
    end,
    IterateSlots = function(bag, fn)
        if type(bag) ~= "table" or type(bag.slots) ~= "table" then
            return
        end
        for slotNum, item in pairs(bag.slots) do
            fn(bag.bagType, slotNum, item)
        end
    end,
    FindSeedSlot = function(uid)
        uid = tonumber(uid) or 0
        for slotNum, item in pairs(slots) do
            if tonumber(item.uniqueID) == uid then
                return slotNum, item, 4
            end
        end
        return nil
    end,
}
StockPiler.Inventory = {
    ForEachItem = function(fn)
        for _, item in pairs(slots) do
            fn(item, "craft")
        end
    end,
    GetSnapGen = function()
        return 1
    end,
}

local Brew = StockPiler.Brew
local steps, ok = Brew.BuildLoadSteps and nil, nil
-- BuildLoadSteps is local. Drive it through the public load entry by
-- exposing steps via a dry FindCraftingBagItemBySpec over a copied recipe.
-- The function is published.
if type(Brew.BuildLoadSteps) ~= "function" then
    -- Reached through BeginForRow only. Call the published finder per step
    -- after asking RecipeSpec to expand per-craft the same way the loader does.
end

-- Publish path: Brew.lua keeps BuildLoadSteps local. Tests call the
-- published FindCraftingBagItemBySpec. Steps are rebuilt here by invoking
-- the same public surface BeginForRow uses once we expose steps.
-- Use debug to call the local if the module returned it... it does not.
-- So drive Brew by reading steps from a one-shot load job.

local captured = nil
StockPiler.ApothecaryAdapter = {
    IsCraftingSessionActive = function() return false end,
    OpenWindow = function() return true end,
    ClearSlots = function() end,
    ServerHasItems = function() return false end,
    CraftingState = function()
        local cs = GameData.CraftingStates
        return cs and cs.ADDCONTAINER or 0
    end,
    SetSoftLocks = function() end,
    AddItemToCrafting = function() return true end,
    ItemIsAllowedInSlot = function(item, craftSlot)
        -- Stock rule: containers in 0, mains in 1, other crafting mats in 2-4.
        if type(item) ~= "table" or craftSlot == nil then
            return false
        end
        local slotType = 0
        local bonuses = item.craftingBonus
        if type(bonuses) == "table" then
            for i = 1, #bonuses do
                local b = bonuses[i]
                if type(b) == "table" and tonumber(b.bonusReference) == 8 then
                    slotType = tonumber(b.bonusValue) or 0
                end
            end
        end
        if slotType == CIT.CONTAINER then
            return craftSlot == 0
        end
        if slotType == CIT.MAIN_INGREDIENT then
            return craftSlot == 1
        end
        return craftSlot >= 2 and craftSlot <= 4
    end,
}
GameData.CraftingStates = { ADDCONTAINER = 0, ADDDETERMINENT = 1, ADDINGREDIENT = 2 }

local row = {
    id = "watch-discipline",
    potionKey = "uid:9001",
    potionRecipeKey = "uid:9001",
    name = "Lasting Potion of Discipline",
    recipe = recipe,
    craftable = 2,
    statusKey = "ready_to_craft",
    skillUp = false,
}
Brew._session = { phase = "idle" }
Brew._job = nil
local began = Brew.BeginForRow(row, { manual = true })
eq(began, true, "the watched recipe starts loading")
local job = Brew._job
check(type(job) == "table" and type(job.slots) == "table", "load steps were built")

local function countRole(role)
    local n = 0
    local uids = {}
    if type(job) ~= "table" or type(job.slots) ~= "table" then
        return 0, uids
    end
    for i = 1, #job.slots do
        local step = job.slots[i]
        if type(step) == "table" and tostring(step.role) == role then
            n = n + 1
            uids[#uids + 1] = tonumber(step.uniqueID) or tonumber(step.uid) or 0
        end
    end
    return n, uids
end

local stabN, stabUids = countRole("stabilizer")
local extN, extUids = countRole("extender")
eq(stabN, 2, "the recipe keeps two stabilizer steps")
eq(extN, 1, "the recipe keeps the extender step")
eq(stabUids[1], GOLD, "stabilizer steps name Majestic Goldweed")
eq(extUids[1], GOB, "the extender step names Taut Gobswort")

local function chosen(step)
    local want = step.spec
    local exemplar = tonumber(step.uniqueID) or tonumber(step.uid) or 0
    local _, _, _, matched = Brew.FindCraftingBagItemBySpec(want, exemplar, {})
    return tonumber(matched) or 0
end

if type(job) == "table" and type(job.slots) == "table" then
    for i = 1, #job.slots do
        local step = job.slots[i]
        if type(step) == "table" and tostring(step.role) == "stabilizer" then
            eq(chosen(step), GOLD, "stabilizer slot " .. i .. " uses Goldweed, not Resin")
        elseif type(step) == "table" and tostring(step.role) == "extender" then
            eq(chosen(step), GOB, "the extender slot uses Taut Gobswort")
        end
    end
end

-- The watched recipe itself keeps Gobswort and Goldweed. Practice brewing
-- waits only while that watch can be brewed now (craftable from the bags,
-- or the early-load rule). A short watch with nothing craftable does not.
local practice = {
    skillUp = true,
    uniqueID = 0,
    craftable = 3,
    statusKey = "ready_to_craft",
    potionKey = "skill_up_apo",
    recipe = {
        slots = {
            { role = "container", uid = VIAL, perCraft = 1, spec = { uid = VIAL, role = "container" } },
            { role = "main", uid = MAIN, perCraft = 1, spec = { uid = MAIN, role = "main" } },
            {
                role = "stabilizer",
                uid = RESIN,
                perCraft = 2,
                name = "Pristine Arboreal Resin",
                spec = { uid = RESIN, role = "stabilizer", name = "Pristine Arboreal Resin" },
            },
        },
    },
}
local function practiceHasExtender(board)
    local slots = board and board.recipe and board.recipe.slots
    if type(slots) ~= "table" then
        return false
    end
    for i = 1, #slots do
        if tostring(slots[i].role) == "extender" then
            return true
        end
    end
    return false
end
check(practiceHasExtender(practice) ~= true, "the practice board has no extender")
eq(practice.recipe.slots[3].uid, RESIN, "the practice board stabilizes with Resin")

StockPiler.TradeSkillCaps = {
    CanBrewPotions = function()
        return true
    end,
}
StockPiler.SkillUp = {
    ShouldApoBrew = function()
        return true
    end,
    BuildApoBrewRow = function()
        return practice
    end,
}
local function watchRow(have, statusKey, extra)
    local row = {
        id = "watch-discipline",
        potionKey = "uid:9001",
        potionRecipeKey = "uid:9001",
        name = "Lasting Potion of Discipline",
        skillUp = false,
        uniqueID = 9001,
        potionMin = 10,
        potionHave = have,
        potionDeficit = math.max(0, 10 - have),
        craftable = 0,
        statusKey = statusKey,
        recipe = recipe,
    }
    if type(extra) == "table" then
        for k, v in pairs(extra) do
            row[k] = v
        end
    end
    return row
end
StockPiler.Inventory.CountByUid = function(uid)
    if tonumber(uid) == 9001 then
        return StockPiler._potionHave or 0
    end
    return 0
end
StockPiler.Inventory.IsReady = function()
    return true
end
StockPiler._potionHave = 0
StockPiler.PlanSnapshot = {
    Get = function()
        return { rows = { watchRow(0, "restocking", { craftable = 2 }) } }
    end,
}
local picked = Brew.PickReadyWatch()
eq(picked, nil, "a short watch with mats in the bags is not replaced by the practice board")

StockPiler.PlanSnapshot = {
    Get = function()
        return { rows = { watchRow(0, "restocking", { craftable = 0 }) } }
    end,
}
eq(Brew.PickReadyWatch(), practice,
    "a short watch with nothing craftable still lets practice run")

StockPiler.PlanSnapshot = {
    Get = function()
        return { rows = { watchRow(0, "restocking", { craftable = 0, craftableSafe = true }) } }
    end,
}
eq(Brew.PickReadyWatch(), nil,
    "a short watch that can load early still blocks practice")

StockPiler._potionHave = 10
StockPiler.PlanSnapshot = {
    Get = function()
        return { rows = { watchRow(10, "potion_stocked") } }
    end,
}
local after = Brew.PickReadyWatch()
eq(after, practice, "practice brewing still runs once the watch is stocked")

-- Planner counts leftover Goldweed as Resin craftable. That row is brewable,
-- so practice waits.
StockPiler._potionHave = 0
StockPiler.PlanSnapshot = {
    Get = function()
        return {
            rows = {
                watchRow(0, "restocking", { craftable = 2, name = "Resin covered by Goldweed" }),
            },
        }
    end,
}
eq(Brew.PickReadyWatch(), nil,
    "a Resin watch covered by leftover Goldweed blocks practice")

-- #103 expected the recipe uid to beat a same-bonus resin item. Parsing a
-- resin name rewrites it to a different product (stabilizer slot, no
-- multiplier), so it never competes with Goldweed. The same-fingerprint
-- case is Brutal Zoic Gore, and 1.1.4 spends that non-growable stack first.
-- Brutal Zoic Gore fingerprints the same as Goldweed. Butcher stock goes first
-- even when the recipe exemplar is the plant and the plant stack is smaller.
local GORE = 3030238
slots[14] = bagItem(GORE, "Brutal Zoic Gore", CIT.GOLDWEED, {
    [B.STABILITY] = 10,
    [B.MULTIPLIER] = 1,
}, 8)
slots[11].stackCount = 1
local goreStab
if type(job) == "table" and type(job.slots) == "table" then
    for i = 1, #job.slots do
        local step = job.slots[i]
        if type(step) == "table" and tostring(step.role) == "stabilizer" then
            goreStab = chosen(step)
            break
        end
    end
end
eq(goreStab, GORE, "butcher stabilizer Brutal Zoic Gore is used before Majestic Goldweed")
slots[14] = nil
slots[11].stackCount = 4

-- No catalogued butcher extender twin of Gobswort. The classifier's butcher
-- signal (name) with Gobswort's bonuses is the same non-growable path.
local BUTCHER_EXT = 3030991
slots[15] = bagItem(BUTCHER_EXT, "Zoic Gore Extract", CIT.EXTENDER, {
    [B.DURATION] = 16,
    [B.SPECIAL_CHANCE] = 1,
}, 8)
slots[12].stackCount = 1
local goreExt
if type(job) == "table" and type(job.slots) == "table" then
    for i = 1, #job.slots do
        local step = job.slots[i]
        if type(step) == "table" and tostring(step.role) == "extender" then
            goreExt = chosen(step)
            break
        end
    end
end
eq(goreExt, BUTCHER_EXT,
    "a non-growable extender look-alike is used before Taut Gobswort")
slots[15] = nil
slots[12].stackCount = 4

local resinSpec = {
    uid = RESIN,
    role = "stabilizer",
    name = "Pristine Arboreal Resin",
    tradeSkill = 4,
    skillLevel = 200,
    cultivationType = 0,
    slotType = CIT.STABILIZER,
    bonuses = {
        [B.STABILITY] = 10,
        [B.DURATION] = 1,
    },
}
local _, _, _, resinBoth = Brew.FindCraftingBagItemBySpec(resinSpec, RESIN, {})
eq(tonumber(resinBoth), RESIN, "a Resin recipe spends Resin before Goldweed")
slots[11].boundToPlayer = true
local _, _, _, boundCover = Brew.FindCraftingBagItemBySpec(resinSpec, RESIN, {})
eq(tonumber(boundCover), RESIN, "bound Goldweed does not beat unbound Resin")
slots[11].boundToPlayer = nil
local savedResin = slots[13]
slots[13] = nil
local _, _, _, resinCover = Brew.FindCraftingBagItemBySpec(resinSpec, RESIN, {})
eq(tonumber(resinCover), GOLD, "a Resin recipe falls back to Goldweed when Resin is gone")
slots[13] = savedResin
local MS = StockPiler.MaterialSpec
local goldSpec
if type(job) == "table" and type(job.slots) == "table" then
    for i = 1, #job.slots do
        local step = job.slots[i]
        if type(step) == "table" and tostring(step.role) == "stabilizer" then
            goldSpec = step.spec
            break
        end
    end
end
eq(MS.ProductMatches(slots[13], goldSpec), false,
    "the planner does not count Resin as Goldweed")
eq(MS.ProductMatches(slots[11], resinSpec), true,
    "Goldweed can cover a Resin recipe when Resin is absent")
local savedGold = slots[11]
slots[11] = nil
local goldMiss = Brew.FindCraftingBagItemBySpec(goldSpec, GOLD, {})
eq(tonumber(goldMiss) or 0, 0, "Resin alone does not load a Goldweed recipe")
slots[11] = savedGold

local slotCalls = {}
local prevAllowed = StockPiler.ApothecaryAdapter.ItemIsAllowedInSlot
StockPiler.ApothecaryAdapter.ItemIsAllowedInSlot = function(item, craftSlot)
    slotCalls[#slotCalls + 1] = {
        uid = type(item) == "table" and tonumber(item.uniqueID) or 0,
        slot = craftSlot,
    }
    return prevAllowed(item, craftSlot)
end
local stabStep, extStep
if type(job) == "table" and type(job.slots) == "table" then
    for i = 1, #job.slots do
        local step = job.slots[i]
        if type(step) == "table" and tostring(step.role) == "stabilizer" and not stabStep then
            stabStep = step
        elseif type(step) == "table" and tostring(step.role) == "extender" and not extStep then
            extStep = step
        end
    end
end
Brew.FindCraftingBagItemBySpec(stabStep and stabStep.spec, GOLD, {}, 2)
Brew.FindCraftingBagItemBySpec(extStep and extStep.spec, GOB, {}, 3)
local sawStabSlot, sawExtSlot = false, false
for i = 1, #slotCalls do
    local call = slotCalls[i]
    if call.uid == GOLD and call.slot == 2 then
        sawStabSlot = true
    end
    if call.uid == GOB and call.slot == 3 then
        sawExtSlot = true
    end
end
eq(sawStabSlot, true, "stabilizer is checked against its own craft slot")
eq(sawExtSlot, true, "extender is checked against its own craft slot")
StockPiler.ApothecaryAdapter.ItemIsAllowedInSlot = prevAllowed

local notices = {}
DoesWindowExist = function()
    return false
end
StockPiler.T = function(key, tokens)
    if key == "brew.missing_ingredient" and type(tokens) == "table" then
        return "missing:" .. tostring(tokens.role)
    end
    if key == "material.role.stabilizer" then
        return "Stabilizer"
    end
    if key == "material.role.extender" then
        return "Extender"
    end
    return key
end
StockPiler.Debug = {
    LogOp = function() end,
    Notify = function(msg)
        notices[#notices + 1] = tostring(msg)
    end,
}
local function extenderJob(told, recipeKey)
    return {
        phase = "load",
        index = 1,
        recipe = recipe,
        recipeSpecKey = recipeKey or "rk-discipline",
        slots = {
            {
                role = "extender",
                uniqueID = GOB,
                spec = recipe.slots[4],
                craftingSlot = 3,
            },
        },
        reserved = {},
        _toldMissingIngredient = told,
    }
end
local savedSlots = slots
slots = {}
local now = 0
local snap = 1
StockPiler.Util = StockPiler.Util or {}
StockPiler.Util.NowSec = function()
    return now
end
local prevSnap = StockPiler.Inventory.GetSnapGen
StockPiler.Inventory.GetSnapGen = function()
    return snap
end
Brew._missingIngredientNote = nil
Brew._job = extenderJob(nil)
Brew.Tick()
eq(#notices, 1, "a missing extender prints one chat line")
eq(notices[1], "missing:Extender", "the chat line names the extender slot")
Brew._job = extenderJob(true)
Brew.Tick()
eq(#notices, 1, "the missing-ingredient line is not repeated in the same attempt")
Brew._job = extenderJob(nil)
Brew.Tick()
eq(#notices, 1, "the same recipe stays quiet within 60 seconds and the same bags")
Brew._job = extenderJob(nil, "rk-other")
Brew.Tick()
eq(#notices, 2, "a different recipe can say an ingredient is missing")
snap = 2
Brew._job = extenderJob(nil)
Brew.Tick()
eq(#notices, 3, "a bag change lets the same recipe speak again")
now = 60
snap = 2
Brew._job = extenderJob(nil, "rk-other")
Brew.Tick()
eq(#notices, 4, "60 seconds lets a recipe speak again")
StockPiler.Inventory.GetSnapGen = prevSnap
slots = savedSlots
slots[11] = nil
notices = {}
Brew._toldMissingIngredient = nil
Brew._job = {
    phase = "load",
    index = 1,
    recipe = recipe,
    slots = {
        {
            role = "stabilizer",
            uniqueID = GOLD,
            spec = goldSpec,
            craftingSlot = 2,
        },
    },
    reserved = {},
}
Brew.Tick()
eq(#notices, 1, "a missing stabilizer prints one chat line")
eq(notices[1], "missing:Stabilizer", "the chat line names the stabilizer slot")
Brew.Tick()
eq(#notices, 1, "the stabilizer line is not repeated in the same attempt")
slots[11] = savedGold

if failures > 0 then
    io.stderr:write(string.format("%d/%d checks failed\n", failures, checks))
    os.exit(1)
end
print(string.format("autobrew_reagents_90: %d checks passed", checks))
