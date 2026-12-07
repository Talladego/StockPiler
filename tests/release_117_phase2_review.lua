-- Phase 2 review: clamp after a drag, and touch when only the saved price changed.
-- Run: lua5.1 tests/release_117_phase2_review.lua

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
-- A drag with no resize still clamps after the editor closes.
-- The scale write stays skipped when the scale did not change.
----------------------------------------------------------------

local scales = 0
local screenX, screenY = -80, 20
local anchored = nil
function DoesWindowExist(name)
    return name == "StockPilerCraftButton" or name == "Root"
end
function WindowSetScale()
    scales = scales + 1
end
function WindowSetDimensions() end
function WindowGetDimensions(name)
    if name == "Root" then
        return 1000, 800
    end
    return 92, 92
end
function WindowGetScale()
    return 1
end
function WindowGetScreenPosition()
    return screenX, screenY
end
function WindowClearAnchors() end
function WindowAddAnchor(_, _, _, _, x, y)
    anchored = { x = x, y = y }
    screenX = x
    screenY = y
end
LayoutEditor = { isActive = false }

local settings = { craftButtonScale = 1 }
StockPiler = {
    Persistence = {
        EnsureSettings = function()
            return settings
        end,
    },
    Util = { T = function(k) return tostring(k) end },
}
load_module("Source/View/CraftButton.lua")
local Button = StockPiler.CraftButton
Button.ApplyScale()
Button.ApplyScale()
eq(scales, 1, "an unchanged scale is written once")
local scalesBeforeDrag = scales
screenX, screenY = -80, 20
anchored = nil
LayoutEditor.isActive = true
eq(Button.ClampToScreen(), false, "clamp does nothing while the editor is open")
LayoutEditor.isActive = false
Button.OnLayoutEditingEnd()
eq(scales, scalesBeforeDrag, "closing the editor without a resize does not write scale again")
check(type(anchored) == "table", "a drag off-screen is clamped when editing ends")
check(anchored.x >= 0 and anchored.y >= 0, "the clamped corner is on screen")
Button.Shutdown()
Button.ApplyScale()
eq(scales, scalesBeforeDrag + 1, "shutdown clears the scale cache so the next apply writes")

----------------------------------------------------------------
-- Saved vendor cost can change while the session row stays put.
----------------------------------------------------------------

local touches = {}
StockPiler = {
    Account = { items = {}, vendorCosts = { ["11"] = 40 } },
    Persistence = {},
    EventBus = { Fire = function() end },
    Events = {},
    T = function(k) return tostring(k) end,
}
load_module("Source/Core/Util.lua")
load_module("Source/Stores/KnowledgeStore.lua")
local Know = StockPiler.Knowledge
Know.Touch = function(reason)
    touches[#touches + 1] = tostring(reason)
end
Know._sessionVendorItems = {
    ["11"] = { uniqueID = 11, name = "Vial", cost = 100, tradeSkill = 4 },
}
load_module("Source/Adapters/VendorAdapter.lua")
local VA = StockPiler.VendorAdapter
VA.RefreshMatchIndex = function()
    return { gen = 1 }
end
VA.InvalidateMatchIndex = function() end
EA_Window_InteractionStore = {
    displayData = {
        { uniqueID = 11, name = "Vial", cost = 100, tradeSkill = 4 },
    },
}
VA.OnStoreShow()
eq(#touches, 1, "a saved price change touches knowledge once")
eq(touches[1], "vendor", "that touch is the one vendor-list touch")
eq(Know.GetVendorCost(11), 100, "the saved price is updated to the store price")

touches = {}
VA.OnStoreShow()
eq(#touches, 0, "an unchanged saved price does not touch knowledge again")

----------------------------------------------------------------
-- A warm potions list must follow a filter InitEffectCombo cleared.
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
        potionSortColumn = "name",
        potionSortAscending = true,
        potionNameFilter = "",
        potionEffectFilter = "heal",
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
    RecipeSpec = {
        GetRecipeStatsGen = function() return 1 end,
        GetRecipeDisplayGen = function() return 1 end,
        RecipeFingerprintStats = function() return {} end,
    },
    Catalog = {
        ListPotionRecipeEntries = function()
            catalogs = catalogs + 1
            return {
                { potionKey = "heal", name = "Heal", effectKey = "heal", outputUid = 1 },
                { potionKey = "str", name = "Strength", effectKey = "str", outputUid = 2 },
            }
        end,
        GetWatch = function() return { enabled = false } end,
        PotionHaveCombined = function() return 0 end,
    },
}
function DoesWindowExist(name)
    return name == "SPTabPotions" or name == "SPTabPotionsList"
end
function ListBoxSetDisplayOrder() end
load_module("Source/View/StockPilerTabPotions.lua")
StockPilerTabPotions.Refresh()
eq(catalogs, 1, "the filtered potion list is built once")
eq(#StockPilerTabPotions.listData, 1, "effect X leaves one potion")
eq(tostring(StockPilerTabPotions.listData[1].potionKey), "heal", "the warm list is the heal potion")
SPTabPotionsList = { PopulatorIndices = { 1 }, numVisibleRows = 0 }
function ListBoxSetDisplayOrder() end
StockPilerTabPotions.PaintTabSwitch()
eq(catalogs, 1, "a tab switch with the same filter does not rebuild the catalog")
eq(#StockPilerTabPotions.listData, 1, "the same filter keeps the filtered list")
effectSig = "heal-invalid"
effectCycle = { "" }
SPTabPotionsList = { PopulatorIndices = { 1 }, numVisibleRows = 0 }
StockPilerTabPotions.PaintTabSwitch()
eq(StockPiler.Settings.potionEffectFilter, "", "an invalid effect filter is cleared")
eq(#StockPilerTabPotions.listData, 2, "a tab switch shows the unfiltered list")
eq(catalogs, 1, "clearing the filter reuses the cached rows")

if failures > 0 then
    io.stderr:write(string.format("%d/%d checks failed\n", failures, checks))
    os.exit(1)
end
print(string.format("release_117_phase2_review: %d checks passed", checks))
