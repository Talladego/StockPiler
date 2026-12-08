-- Held Phase 1 behavior. Run: lua5.1 tests/release_117_phase1b.lua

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
-- A nil in the middle of a protected call does not drop the rest.
----------------------------------------------------------------

StockPiler = { T = function(k) return tostring(k) end }
load_module("Source/Core/Debug.lua")
local D = StockPiler.Debug
local ok, a, b, c = D.TryCall("gap", function()
    return 1, nil, 3
end)
eq(ok, true, "a protected call still reports success")
eq(a, 1, "the first result is kept")
eq(b, nil, "a nil result stays nil")
eq(c, 3, "a result after a nil is kept")
local qok, qa, qb = D.TryCallQuiet("gap", function()
    return "x", nil, "z"
end)
eq(qok, true, "a quiet protected call still reports success")
eq(qa, "x", "the quiet call keeps the first result")
eq(qb, nil, "the quiet call keeps the nil")
eq(select(4, D.TryCallQuiet("gap", function()
    return "x", nil, "z"
end)), "z", "the quiet call keeps the result after the nil")

----------------------------------------------------------------
-- Only a link that starts with SP: opens the window.
----------------------------------------------------------------

local toggles = 0
wstring = {
    sub = function(s, i, j)
        return tostring(s):sub(i, j)
    end,
    gsub = function(s, pat, rep)
        return tostring(s):gsub(tostring(pat), tostring(rep))
    end,
}
local prevClicks = 0
EA_ChatWindow = {
    OnHyperLinkLButtonUp = function()
        prevClicks = prevClicks + 1
    end,
}
StockPiler.Ui = {
    ToggleWindow = function()
        toggles = toggles + 1
    end,
}
D.InstallChatLinkHook()
EA_ChatWindow.OnHyperLinkLButtonUp("SP:")
eq(toggles, 1, "a StockPiler link opens the window")
EA_ChatWindow.OnHyperLinkLButtonUp("note SP: inside")
eq(toggles, 1, "a link that only contains SP: does not open the window")
eq(prevClicks, 1, "another link is left to the previous handler")

----------------------------------------------------------------
-- The Watch tab can be used again after an update error.
----------------------------------------------------------------

local fields = {}
SystemData = { ActiveWindow = { name = "SPTabWatchEnable" } }
function DoesWindowExist(name)
    return name == "SPTabWatch" or name == "SPTabWatchEnable"
end
function ButtonSetCheckButtonFlag() end
function ButtonSetDisabledFlag() end
local pressBlows = true
function ButtonSetPressedFlag()
    if pressBlows then
        error("checkbox paint failed")
    end
end
function ButtonGetPressedFlag()
    return true
end
StockPiler = {
    Util = {
        T = function(k) return tostring(k) end,
        CharacterRow = function()
            return { autoGrowEnabled = false }
        end,
    },
    TradeSkillCaps = { CanAutoGrow = function() return true end },
    Watch = {
        SetCharacterField = function(key, value)
            fields[key] = value
            return true
        end,
    },
}
load_module("Source/View/StockPilerTabWatch.lua")
load_module("Source/View/StockPilerTabWatchTips.lua")
local blew = false
local okRefresh, errRefresh = pcall(function()
    StockPilerTabWatch.RefreshSkillGates()
end)
eq(okRefresh, false, "an update error is still reported")
check(tostring(errRefresh):find("checkbox paint failed", 1, true) ~= nil,
    "the reported error is the checkbox paint")
check(tostring(errRefresh):find("stack overflow", 1, true) == nil,
    "checkbox paint does not recurse")
blew = true
pressBlows = false
StockPilerTabWatch.OnToggleEnabled()
eq(fields.autoGrowEnabled, true, "the Watch tab accepts a click after the error")
check(blew == true, "the update error happened before the click")

----------------------------------------------------------------
-- A stored recipe result counts, and the watch stays on that recipe.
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
local function outcome(uid, marker)
    return { [uid] = { marker = marker, yieldSamples = 1, productSum = 5 } }
end
recipes["rk-brewed"] = {
    slots = { { uid = 1, role = "main" } },
    outcomes = outcome(9, "brewed"),
    outputUid = 9,
}
recipes["rk-alt"] = {
    slots = { { uid = 2, role = "main" } },
    outcomes = outcome(9, "alt"),
    outputUid = 9,
}
recipes["rk-other"] = {
    slots = { { uid = 3, role = "main" } },
    outcomes = outcome(8, "other"),
    outputUid = 8,
}
recipes["rk-bool"] = {
    slots = { { uid = 4, role = "main" } },
    outcomes = { [9] = true },
    outputUid = 9,
}
local potionKey = RS.PotionKeyFromUid(9)
potions[potionKey] = {
    potionKey = potionKey,
    outputUid = 9,
    recipeKeys = { "rk-other", "rk-bool", "rk-alt" },
    activeRecipeKey = "",
}
local picked = RS.RecipeSpecForPotionRecipe("uid:9|rk:rk-brewed")
eq(type(picked), "table", "the brewed recipe is found")
eq(picked.outcomes[9].marker, "brewed", "a stored result counts as that potion")
local healed = RS.RecipeSpecForPotionRecipe("uid:9|rk:rk-gone")
eq(type(healed), "table", "a missing watch key can heal from another recipe")
eq(healed.outcomes[9].marker, "alt", "healing skips a different potion and a bare true flag")
check(healed.outcomes[9].marker ~= "other", "a recipe for another potion is not used")
check(recipes["rk-other"].outcomes[8].marker == "other", "the other potion's recipe stays put")

----------------------------------------------------------------
-- A scaled craft button tips to the side that has room.
----------------------------------------------------------------

function WindowGetScreenPosition()
    return 100, 50
end
function WindowGetDimensions(name)
    if name == "Root" then
        return 1000, 800
    end
    return 100, 20
end
function WindowGetScale()
    return 9
end
InterfaceCore = { GetScale = function() return 1 end }
StockPiler = {
    Persistence = { EnsureSettings = function() return { craftButtonScale = 1 } end },
    Util = { T = function(k) return tostring(k) end },
}
function DoesWindowExist(name)
    return name == "StockPilerCraftButton" or name == "Root"
end
load_module("Source/View/CraftButton.lua")
local anchor = StockPiler.CraftButton.TipAnchor("StockPilerCraftButton")
eq(anchor.Point, "topleft", "a large scaled button tips to the left")

----------------------------------------------------------------
-- Plants tab follows the filter that is actually set.
----------------------------------------------------------------

local catalogs = 0
local effectSig = "heal-known"
local effectCycle = { "", "heal" }
StockPiler = {
    Util = {
        T = function(k) return tostring(k) end,
        ToNarrow = function(v) return tostring(v or "") end,
    },
    Settings = {
        plantSortColumn = "name",
        plantSortAscending = true,
        plantNameFilter = "",
        plantEffectFilter = "heal",
        plantLevelFilter = 0,
    },
    ViewList = {
        EffectFilterSignature = function() return effectSig end,
        EffectFilterCycle = function() return effectCycle end,
        UpdateSortArrows = function() end,
        PaintClearButton = function() end,
        InitEffectCombo = function() end,
        SyncEffectCombo = function() end,
        ItemRarityNameColor = function() return 255, 255, 255 end,
        FormatSignedStat = function() return "" end,
        FormatPercentStat = function() return "" end,
        EffectTextForRow = function(key) return tostring(key or "") end,
    },
    Knowledge = { GetGen = function() return 1 end },
    Watch = { GetGen = function() return 1 end },
    Catalog = {
        ListPlantEntries = function()
            catalogs = catalogs + 1
            return {
                { plantKey = "heal", name = "Heal", effectKey = "heal", plantUid = 1, apoLevel = 1 },
                { plantKey = "str", name = "Strength", effectKey = "str", plantUid = 2, apoLevel = 1 },
            }
        end,
        PlantHave = function() return 0 end,
    },
}
function DoesWindowExist(name)
    return name == "SPTabPlants" or name == "SPTabPlantsList"
end
function ListBoxSetDisplayOrder() end
load_module("Source/View/StockPilerTabPlants.lua")
StockPilerTabPlants.Refresh()
eq(catalogs, 1, "the filtered plant list is built once")
eq(#StockPilerTabPlants.listData, 1, "effect X leaves one plant")
SPTabPlantsList = { PopulatorIndices = { 1 }, numVisibleRows = 0 }
effectSig = "heal-invalid"
effectCycle = { "" }
StockPilerTabPlants.PaintTabSwitch()
eq(StockPiler.Settings.plantEffectFilter, "", "an invalid plant effect filter is cleared")
eq(#StockPilerTabPlants.listData, 2, "a tab switch shows the unfiltered plant list")
eq(catalogs, 1, "clearing the plant filter reuses the cached rows")

----------------------------------------------------------------
-- The brew tip follows the loaded recipe, not a row that shares one key.
----------------------------------------------------------------

local tipText = nil
Tooltips = {
    ANCHOR_WINDOW_TOP = 1,
    CreateTextOnlyTooltip = function(_, text) tipText = text end,
    AnchorTooltip = function() end,
}
StockPiler.Util = {
    T = function(key, tokens)
        if type(tokens) == "table" and tokens.name ~= nil then
            return tostring(key) .. ":" .. tostring(tokens.name)
        end
        return tostring(key)
    end,
}
StockPiler.Brew = {
    GetSession = function()
        return {
            phase = "loaded",
            potionRecipeKey = "rk-brewed",
            potionKey = "uid:9",
            rowId = "watch-brewed",
        }
    end,
    RowCraftableGreen = function() return false end,
}
StockPiler.ViewList = {}
load_module("Source/View/BrewTooltip.lua")
local function show(row)
    tipText = nil
    StockPiler.BrewTooltip.ShowRow("row", row, 1)
    return tipText
end
eq(show({
    name = "Heal",
    potionRecipeKey = "rk-brewed",
    id = "watch-brewed",
    potionKey = "uid:9",
    craftable = 0,
}), "watch.tip_brew:Heal", "the loaded recipe row is the brew tip")
eq(show({
    name = "Heal alt",
    potionRecipeKey = "rk-alt",
    id = "watch-alt",
    potionKey = "uid:9",
    craftable = 0,
}), "brew.nothing_craftable", "a different recipe for the same potion is not the brew tip")
eq(show({
    name = "Same result",
    potionRecipeKey = "rk-other-board",
    id = "watch-other",
    potionKey = "uid:9",
    craftable = 0,
}), "brew.nothing_craftable", "another recipe with the same result is not the brew tip")
StockPiler.Brew.GetSession = function()
    return { phase = "loaded", rowId = "watch-only", potionKey = "", potionRecipeKey = "" }
end
eq(show({
    name = "By id",
    id = "watch-only",
    potionKey = "uid:1",
    craftable = 0,
}), "watch.tip_brew:By id", "a row matches the session row id")
eq(show({
    name = "Shared id only",
    id = "watch-other",
    potionKey = "uid:1",
    potionRecipeKey = "rk-different",
    craftable = 0,
}), "brew.nothing_craftable", "sharing one key is not enough when another key differs")

if failures > 0 then
    io.stderr:write(string.format("%d/%d checks failed\n", failures, checks))
    os.exit(1)
end
print(string.format("release_117_phase1b: %d checks passed", checks))
