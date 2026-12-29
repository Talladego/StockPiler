-- A bag gain whose effect disagrees with the pending board must not learn.
-- Run: lua tests/brew_learn_effect_mismatch.lua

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

GameData = {
    CultivationTypes = { NONE = 0, SEED = 1, SPORE = 5 },
    ItemTypes = { CRAFTING = 34, POTION = 31 },
    TradeSkills = { APOTHECARY = 4, CULTIVATION = 7 },
    CraftingItemType = {
        CONTAINER = 5, MAIN_INGREDIENT = 2, STABILIZER = 1, EXTENDER = 3,
        MULTIPLIER = 4, STIMULANT = 18, GOLDWEED = 10, PIGMENT = 8, CONTAINER_DYE = 6,
    },
    CraftingStates = {
        VALID_RECIPE = 1, PERFORMING = 2, SUCCESS = 3, FAIL = 4,
        DONE = 5, SUCCESS_REPEAT = 6, IDLE = 0,
    },
    CraftingSuccessChance = { HIGH = 3, MEDIUM = 2, LOW = 1 },
    Player = { name = "Hero^M" },
}

local now = 10000
function GetGameTime()
    return now
end

StockPiler = { Persistence = {}, Settings = { characters = {} }, FrameCounter = 10 }
StockPiler.Account = {
    items = {}, grows = {}, refines = {}, recipes = {}, potions = {}, skillUpRates = {},
}
StockPiler.T = function(k)
    return tostring(k)
end

load_module("Source/Core/Util.lua")
load_module("Source/Stores/KnowledgeStore.lua")
load_module("Source/Knowledge/MaterialSpec.lua")
load_module("Source/Knowledge/MaterialExceptions.lua")
load_module("Source/Knowledge/Items.lua")
load_module("Source/Knowledge/Classify.lua")
load_module("Source/Knowledge/RecipeSpec.lua")
load_module("Source/Knowledge/RecipeSpecTail.lua")
load_module("Source/Knowledge/BrewLearn.lua")

local BL = StockPiler.BrewLearn
local RS = StockPiler.RecipeSpec
local CIT = GameData.CraftingItemType

local function crafting(uid, name, slotType, extra)
    local b = {
        { bonusReference = 8, bonusValue = slotType },
        { bonusReference = 9, bonusValue = 200 },
        { bonusReference = 5, bonusValue = 4 },
    }
    for _, e in ipairs(extra or {}) do
        b[#b + 1] = e
    end
    return {
        uniqueID = uid, name = name, type = 34, itemType = 34,
        stackCount = 5, iconNum = 1, cultivationType = 0, craftingBonus = b,
        iLevel = 40, level = 40,
    }
end

local vial = crafting(1001, "Clear Vial", CIT.CONTAINER, {
    { bonusReference = 1, bonusValue = 2 },
    { bonusReference = 2, bonusValue = 1 },
    { bonusReference = 7, bonusValue = 4 },
})
local spume = crafting(2001, "Hurling Spumepetal", CIT.MAIN_INGREDIENT, {
    { bonusReference = 1, bonusValue = -22 },
    { bonusReference = 2, bonusValue = 17 },
    { bonusReference = 6, bonusValue = 1 },
})
local smed = crafting(2005, "Hightop Smedleycap", CIT.MAIN_INGREDIENT, {
    { bonusReference = 1, bonusValue = -22 },
    { bonusReference = 2, bonusValue = 17 },
    { bonusReference = 6, bonusValue = 5 },
})
local goldweed = crafting(3001, "Goldweed", CIT.STABILIZER, {
    { bonusReference = 1, bonusValue = 10 },
    { bonusReference = 4, bonusValue = 1 },
})
local marsh = crafting(4001, "Savage Marshroot", CIT.STIMULANT, {
    { bonusReference = 14, bonusValue = 9 },
})
local gob = crafting(4005, "Taut Gobswort", CIT.EXTENDER, {
    { bonusReference = 14, bonusValue = 1 },
    { bonusReference = 3, bonusValue = 16 },
})

local recoveryBoard = {
    [0] = vial, [1] = spume, [2] = goldweed, [3] = goldweed, [4] = marsh,
}
local brillianceBoard = {
    [0] = vial, [1] = smed, [2] = goldweed, [3] = goldweed, [4] = gob,
}

local board = recoveryBoard
local state = GameData.CraftingStates.VALID_RECIPE
StockPiler.ApothecaryAdapter = {
    ReadBoard = function() return board end,
    CraftingState = function() return state end,
    SuccessChance = function() return 3 end,
    TradeSkill = function() return 4 end,
    GetSlottedItem = function(slot) return board[slot] end,
}
CraftingSystem = {
    GetCraftingData = function(item)
        for _, b in ipairs(item.craftingBonus or {}) do
            if b.bonusReference == 8 then
                return nil, b.bonusValue
            end
        end
        return nil, 0
    end,
}

local bag = {}
StockPiler.Inventory = {
    IsReady = function() return true end,
    ForEachItem = function(fn)
        for _, it in pairs(bag) do
            fn(it)
        end
    end,
    GetSample = function(uid)
        for _, it in pairs(bag) do
            if it.uniqueID == uid then
                return it
            end
        end
        local pots = StockPiler.Account.potions
        local row = pots and pots["uid:" .. tostring(uid)]
        if type(row) == "table" then
            return row
        end
        return nil
    end,
}

local function potion(uid, name, effectKey)
    return {
        uniqueID = uid, name = name, nameNarrow = name,
        type = 31, itemType = 31, stackCount = 1, iconNum = 1,
        effectKey = effectKey, iLevel = 40, level = 40,
    }
end

local function mats_from_board(src)
    board = src
    local slots = BL.CaptureApothecaryMaterials()
    local list = {}
    local byKey = {}
    for i = 1, #(slots or {}) do
        local m = slots[i]
        local key = tostring(m.uniqueID) .. ":" .. tostring(m.role)
        local row = byKey[key]
        if row == nil then
            row = {
                uniqueID = m.uniqueID, role = m.role, perCraft = 0,
                itemData = m.itemData, name = m.name,
            }
            byKey[key] = row
            list[#list + 1] = row
        end
        row.perCraft = row.perCraft + 1
    end
    return list
end

local recoveryMats = mats_from_board(recoveryBoard)
local brillianceMats = mats_from_board(brillianceBoard)
local recoveryKey = RS.RecipeSpecKey(recoveryMats)
local brillianceKey = RS.RecipeSpecKey(brillianceMats)
check(recoveryKey ~= "" and brillianceKey ~= "" and recoveryKey ~= brillianceKey,
    "Recovery and Brilliance boards fingerprint apart")

local function recipe_count()
    local n = 0
    for _ in pairs(StockPiler.Account.recipes) do
        n = n + 1
    end
    return n
end

local function seed_potions()
    StockPiler.Account.potions["uid:3000904"] = {
        potionKey = "uid:3000904",
        outputUid = 3000904,
        uniqueID = 3000904,
        name = "Potent Lasting Potion of Brilliance",
        nameNarrow = "Potent Lasting Potion of Brilliance",
        effectKey = "int",
        recipeKeys = { brillianceKey },
        activeRecipeKey = brillianceKey,
        activeRecipeSpecKey = brillianceKey,
        recipeSpecKey = brillianceKey,
    }
    StockPiler.Account.potions["uid:3000209"] = {
        potionKey = "uid:3000209",
        outputUid = 3000209,
        uniqueID = 3000209,
        name = "Draught of Recovery",
        nameNarrow = "Draught of Recovery",
        effectKey = "heal",
        recipeKeys = { recoveryKey },
        activeRecipeKey = recoveryKey,
    }
end

local session = { phase = "loaded", recipe = nil, recipeSpecKey = "" }
StockPiler.Brew = {
    GetSession = function() return session end,
}

local function reset_learn()
    BL._pendingCraft = nil
    BL._lastBoardMaterials = nil
    BL._lastBoardFromPerform = nil
    BL._lastBoardPotionCounts = nil
    BL._inventoryCraftPollDue = nil
    bag = {}
    StockPiler.Account.recipes = {}
    session.recipe = nil
    session.recipeSpecKey = ""
    seed_potions()
end

----------------------------------------------------------------
-- Recovery pending + Brilliance bag gain stores nothing.
----------------------------------------------------------------
reset_learn()
board = recoveryBoard
BL.BeginPendingCraft()
check(type(BL._pendingCraft) == "table", "Recovery perform opens a pending learn")
bag[1] = potion(3000904, "Potent Lasting Potion of Brilliance", "int")
eq(BL.CompletePendingCraftLearn({}), false, "Brilliance gain does not complete a Recovery pending")
eq(BL._pendingCraft, nil, "mismatched bag gain drops the Recovery pending")
eq(recipe_count(), 0, "Recovery materials do not store a Brilliance uid")
eq(StockPiler.Account.potions["uid:3000904"].activeRecipeKey, brillianceKey,
    "Brilliance active recipe stays on the Intelligence board")

----------------------------------------------------------------
-- Matching Recovery gain still stores.
----------------------------------------------------------------
reset_learn()
board = recoveryBoard
BL.BeginPendingCraft()
bag[1] = potion(3000209, "Draught of Recovery", "heal")
eq(BL.CompletePendingCraftLearn({}), true, "matching Recovery gain stores")
check(StockPiler.Account.recipes[recoveryKey] ~= nil, "Recovery recipe is stored")
check(StockPiler.Account.recipes[recoveryKey].outcomes["3000209"] ~= nil,
    "Recovery outcome uid is recorded")
eq(StockPiler.Account.recipes[recoveryKey].outcomes["3000904"], nil,
    "Recovery recipe does not gain a Brilliance outcome")

----------------------------------------------------------------
-- Live bag samples classify via effectKey, not crafting bonus 6.
----------------------------------------------------------------
reset_learn()
board = recoveryBoard
BL.BeginPendingCraft()
bag[1] = potion(3000209, "Draught of Recovery", "heal")
bag[1].craftingBonus = nil
eq(BL.CompletePendingCraftLearn({}), true, "Recovery still stores without bag crafting bonus 6")
check(StockPiler.Account.recipes[recoveryKey] ~= nil, "effectKey classify stores Recovery")

----------------------------------------------------------------
-- Store gate: mismatched uid is not linked even if learn filter is bypassed.
----------------------------------------------------------------
reset_learn()
local stored = RS.StoreLearnedRecipeSpec(recoveryMats, {
    {
        uniqueID = 3000904,
        name = "Potent Lasting Potion of Brilliance",
        lastDelta = 1,
        itemData = potion(3000904, "Potent Lasting Potion of Brilliance", "int"),
    },
}, {})
eq(stored, false, "StoreLearnedRecipeSpec rejects a known effect mismatch")
eq(StockPiler.Account.potions["uid:3000904"].activeRecipeKey, brillianceKey,
    "store reject does not switch Brilliance active recipe")

reset_learn()
local registered = RS.RegisterKnownPotion(
    3000904,
    { uniqueID = 3000904, name = "Potent Lasting Potion of Brilliance" },
    recoveryKey,
    "potent",
    nil
)
eq(registered, StockPiler.Account.potions["uid:3000904"],
    "RegisterKnownPotion returns the existing potion on mismatch")
eq(StockPiler.Account.potions["uid:3000904"].activeRecipeKey, brillianceKey,
    "RegisterKnownPotion does not activate a mismatched recipe")

----------------------------------------------------------------
-- Session Recovery + live Brilliance board learns from the live board.
----------------------------------------------------------------
reset_learn()
session.recipe = {
    skillUpOrigin = false,
    slots = {
        { role = "container", uid = 1001, uniqueID = 1001, perCraft = 1, spec = vial },
        { role = "main", uid = 2001, uniqueID = 2001, perCraft = 1, spec = spume },
        { role = "stabilizer", uid = 3001, uniqueID = 3001, perCraft = 2, spec = goldweed },
        { role = "stimulant", uid = 4001, uniqueID = 4001, perCraft = 1, spec = marsh },
    },
}
session.recipeSpecKey = recoveryKey
board = brillianceBoard
BL.BeginPendingCraft()
check(type(BL._pendingCraft) == "table", "disagreeing session still opens a pending learn")
eq(tostring(BL._pendingCraft.recipeKey or ""), brillianceKey,
    "live Brilliance board wins over a Recovery session latch")
bag[1] = potion(3000904, "Potent Lasting Potion of Brilliance", "int")
eq(BL.CompletePendingCraftLearn({}), true, "Brilliance bag gain learns the live Brilliance board")
check(StockPiler.Account.recipes[brillianceKey] ~= nil, "Brilliance recipe is stored")
eq(StockPiler.Account.recipes[recoveryKey], nil, "Recovery session is not taught the Brilliance gain")
eq(StockPiler.Account.potions["uid:3000904"].activeRecipeKey, brillianceKey,
    "Brilliance stays on its matching recipe")

----------------------------------------------------------------
-- Complete-time session swap cannot rewrite pending mats.
----------------------------------------------------------------
reset_learn()
board = brillianceBoard
BL.BeginPendingCraft()
eq(tostring(BL._pendingCraft.recipeKey or ""), brillianceKey, "pending starts as Brilliance")
session.recipe = {
    slots = {
        { role = "container", uid = 1001, uniqueID = 1001, perCraft = 1, spec = vial },
        { role = "main", uid = 2001, uniqueID = 2001, perCraft = 1, spec = spume },
        { role = "stabilizer", uid = 3001, uniqueID = 3001, perCraft = 2, spec = goldweed },
        { role = "stimulant", uid = 4001, uniqueID = 4001, perCraft = 1, spec = marsh },
    },
}
session.recipeSpecKey = recoveryKey
bag[1] = potion(3000904, "Potent Lasting Potion of Brilliance", "int")
eq(BL.CompletePendingCraftLearn({}), true, "later Recovery session does not steal the Brilliance learn")
check(StockPiler.Account.recipes[brillianceKey] ~= nil, "complete keeps the Brilliance pending mats")
eq(StockPiler.Account.recipes[recoveryKey], nil, "complete-time Recovery session is not stored")

----------------------------------------------------------------
-- Kept pending does not absorb the next brew's different potion.
----------------------------------------------------------------
reset_learn()
board = recoveryBoard
BL.BeginPendingCraft()
-- A ready empty bag matches the before snapshot and is treated as stale.
-- Keep needs a before/after mismatch with no positive potion delta.
BL._pendingCraft.potionCountsBefore[9999] = 1
eq(BL.CompletePendingCraftLearn({}), false, "SUCCESS before the bag keeps a fresh pending")
check(type(BL._pendingCraft) == "table", "pending waits for the Recovery bag")
eq(BL._pendingCraft.awaitingBag, true, "kept pending is marked awaiting bag")
bag[1] = potion(3000904, "Potent Lasting Potion of Brilliance", "int")
eq(BL.CompletePendingCraftLearn({}), false, "later Brilliance gain does not finish the Recovery pending")
eq(recipe_count(), 0, "kept Recovery pending does not store Brilliance")
eq(StockPiler.Account.potions["uid:3000904"].activeRecipeKey, brillianceKey,
    "kept pending mismatch leaves Brilliance active recipe alone")

----------------------------------------------------------------
-- New Perform drops a waiting pending instead of inheriting it.
----------------------------------------------------------------
reset_learn()
board = recoveryBoard
StockPiler.FrameCounter = 20
BL.BeginPendingCraft()
BL._pendingCraft.potionCountsBefore[9999] = 1
eq(BL.CompletePendingCraftLearn({}), false, "first brew waits for its bag")
check(type(BL._pendingCraft) == "table", "first brew pending is kept")
board = brillianceBoard
StockPiler.FrameCounter = 21
BL.BeginPendingCraft()
check(type(BL._pendingCraft) == "table", "second Perform opens a new pending")
eq(tostring(BL._pendingCraft.recipeKey or ""), brillianceKey,
    "new Perform pending uses the current Brilliance board")
bag[1] = potion(3000904, "Potent Lasting Potion of Brilliance", "int")
eq(BL.CompletePendingCraftLearn({}), true, "second brew learns Brilliance, not the dropped Recovery pending")
eq(StockPiler.Account.recipes[recoveryKey], nil, "dropped Recovery pending does not claim the later Brilliance gain")

----------------------------------------------------------------
-- Created-chat still applies the effect gate, and prefers a matching bag name.
----------------------------------------------------------------
reset_learn()
board = recoveryBoard
BL.BeginPendingCraft()
bag[1] = potion(3000904, "Potent Lasting Potion of Brilliance", "int")
eq(BL.OnCreatedChat("Potent Lasting Potion of Brilliance"), false,
    "created-chat Brilliance does not teach Recovery mats")
eq(recipe_count(), 0, "created-chat mismatch stores no recipe")

reset_learn()
board = recoveryBoard
BL.BeginPendingCraft()
bag[1] = potion(3000209, "Draught of Recovery", "heal")
bag[2] = potion(3000904, "Potent Lasting Potion of Brilliance", "int")
eq(BL.OnCreatedChat("Draught of Recovery"), true,
    "created-chat Recovery stores the named matching gain")
check(StockPiler.Account.recipes[recoveryKey] ~= nil, "named Recovery gain stores Recovery")
eq(StockPiler.Account.recipes[recoveryKey].outcomes["3000904"], nil,
    "named Recovery learn does not attach the Brilliance loot uid")

----------------------------------------------------------------
-- Prune repairs inflated crafts after a mismatched outcome is dropped.
----------------------------------------------------------------
reset_learn()
StockPiler.Account.recipes[recoveryKey] = {
    recipeSpecKey = recoveryKey,
    slots = RS.MaterialsToSpecSlots(recoveryMats),
    outcomes = {
        ["3000209"] = { successes = 10, quality = "good" },
        ["3000904"] = { successes = 1, quality = "potent" },
    },
    crafts = 11,
    brewSuccesses = 11,
    brewAttempts = 11,
    outputUid = 3000904,
    activeOutcomeUid = 3000904,
}
RS.ValidateAndRepairSavedRecipes()
local repaired = StockPiler.Account.recipes[recoveryKey]
check(type(repaired) == "table", "Recovery recipe survives prune")
eq(repaired.outcomes["3000904"], nil, "prune drops the Brilliance outcome")
eq(tonumber(repaired.crafts) or 0, 10, "prune lowers crafts by the dropped outcome successes")
eq(tonumber(repaired.brewSuccesses) or 0, 10, "prune lowers brewSuccesses by the dropped outcome successes")
eq(tonumber(repaired.brewAttempts) or 0, 10, "prune lowers brewAttempts with brewSuccesses")
eq(tonumber(repaired.outputUid) or 0, 3000209, "prune restores Recovery outputUid")

reset_learn()
StockPiler.Account.recipes[recoveryKey] = {
    recipeSpecKey = recoveryKey,
    slots = RS.MaterialsToSpecSlots(recoveryMats),
    outcomes = {
        ["3000209"] = { successes = 10, quality = "good" },
    },
    crafts = 15,
    brewSuccesses = 15,
    brewAttempts = 15,
    outputUid = 3000209,
    activeOutcomeUid = 3000209,
}
RS.ValidateAndRepairSavedRecipes()
repaired = StockPiler.Account.recipes[recoveryKey]
eq(tonumber(repaired and repaired.crafts) or 0, 15, "validate does not clamp crafts when prune drops nothing")
eq(tonumber(repaired and repaired.brewSuccesses) or 0, 15,
    "validate does not clamp brewSuccesses when prune drops nothing")
eq(tonumber(repaired and repaired.brewAttempts) or 0, 15,
    "validate does not clamp brewAttempts when prune drops nothing")

----------------------------------------------------------------
-- Inflated crafts with no mismatched outcome stay put across load and store.
----------------------------------------------------------------
reset_learn()
StockPiler.Account.recipes[recoveryKey] = {
    recipeSpecKey = recoveryKey,
    slots = RS.MaterialsToSpecSlots(recoveryMats),
    outcomes = {
        ["3000209"] = { successes = 10, quality = "good" },
    },
    crafts = 15,
    brewSuccesses = 15,
    brewAttempts = 15,
    outputUid = 3000209,
    activeOutcomeUid = 3000209,
}
RS.ValidateAndRepairSavedRecipes()
repaired = StockPiler.Account.recipes[recoveryKey]
eq(tonumber(repaired and repaired.crafts) or 0, 15,
    "load/validate leaves crafts above outcome successes when nothing is pruned")
eq(tonumber(repaired and repaired.brewSuccesses) or 0, 15,
    "load/validate leaves brewSuccesses above outcome successes when nothing is pruned")
eq(tonumber(repaired and repaired.brewAttempts) or 0, 15,
    "load/validate leaves brewAttempts when nothing is pruned")
eq(RS.StoreLearnedRecipeSpec(recoveryMats, {
    {
        uniqueID = 3000209,
        name = "Draught of Recovery",
        lastDelta = 1,
        itemData = potion(3000209, "Draught of Recovery", "heal"),
    },
}, {}), true, "matching Recovery store succeeds on the inflated recipe")
repaired = StockPiler.Account.recipes[recoveryKey]
eq(tonumber(repaired and repaired.crafts) or 0, 16,
    "store increments crafts and does not clamp the older surplus")
eq(tonumber(repaired and repaired.brewSuccesses) or 0, 16,
    "store increments brewSuccesses and does not clamp the older surplus")
eq(tonumber(repaired and repaired.brewAttempts) or 0, 16,
    "store increments brewAttempts and does not clamp the older surplus")
eq(tonumber(repaired and repaired.outcomes["3000209"] and repaired.outcomes["3000209"].successes) or 0, 11,
    "matching store records one more Recovery success")

----------------------------------------------------------------
-- A success whose only uid was refused by the store gate does not bump crafts.
----------------------------------------------------------------
reset_learn()
StockPiler.Account.recipes[recoveryKey] = {
    recipeSpecKey = recoveryKey,
    slots = RS.MaterialsToSpecSlots(recoveryMats),
    outcomes = {
        ["3000209"] = { successes = 7, quality = "good" },
    },
    crafts = 7,
    brewSuccesses = 7,
    brewAttempts = 7,
    outputUid = 3000209,
    activeOutcomeUid = 3000209,
}
stored = RS.StoreLearnedRecipeSpec(recoveryMats, {
    {
        uniqueID = 3000904,
        name = "Potent Lasting Potion of Brilliance",
        lastDelta = 1,
        itemData = potion(3000904, "Potent Lasting Potion of Brilliance", "int"),
    },
}, {})
eq(stored, false, "refused-uid brew is not stored")
eq(recipe_count(), 1, "refused-uid brew does not create another recipe")
eq(tonumber(StockPiler.Account.recipes[recoveryKey].crafts) or 0, 7,
    "refused-uid brew does not increment crafts")
eq(tonumber(StockPiler.Account.recipes[recoveryKey].brewAttempts) or 0, 7,
    "refused-uid brew does not increment brewAttempts")
eq(tonumber(StockPiler.Account.recipes[recoveryKey].brewSuccesses) or 0, 7,
    "refused-uid brew does not increment brewSuccesses")
eq(StockPiler.Account.recipes[recoveryKey].outcomes["3000904"], nil,
    "refused-uid brew does not record the mismatched outcome")
eq(StockPiler.Account.potions["uid:3000904"].activeRecipeKey, brillianceKey,
    "refused-uid brew does not activate Recovery on Brilliance")

if failures > 0 then
    io.stderr:write(string.format("%d/%d checks failed\n", failures, checks))
    os.exit(1)
end
print(string.format("brew_learn_effect_mismatch: %d checks passed", checks))
