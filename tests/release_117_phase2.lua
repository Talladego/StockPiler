-- Phase 2: same results with less per-frame allocation.
-- Run: lua5.1 tests/release_117_phase2.lua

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
-- Update stages stay in order, and a heavy slot frame still skips
-- learn, the scheduler, and the list.
----------------------------------------------------------------

local log = {}
local heavy = false
StockPiler = {
    FrameCounter = 0,
    Util = { TryCallQuiet = function(_, fn) return pcall(fn) end },
    Garden = { FlushPendingSyncAll = function() log[#log + 1] = "garden" end },
    Inventory = { FlushPendingSnapGen = function() log[#log + 1] = "snap" end },
    LearnBridge = { OnUpdateProcessed = function() log[#log + 1] = "learn" end },
    Refine = { OnUpdateProcessed = function(dt) log[#log + 1] = "refine:" .. tostring(dt) end },
    Scheduler = { OnUpdate = function(dt) log[#log + 1] = "sched:" .. tostring(dt) end },
    Macro = {
        DrainEnabledSync = function() log[#log + 1] = "macro" end,
        DrainEnableReassert = function() end,
    },
    CraftHarvestTimer = { OnUpdate = function(dt) log[#log + 1] = "timer:" .. tostring(dt) end },
}
StockPilerWindow = {
    FlushOpenPaint = function() log[#log + 1] = "paint" end,
    FlushPendingFooterRefresh = function() log[#log + 1] = "footer" end,
    _repopulatePending = true,
    FlushPendingListRepopulate = function() log[#log + 1] = "list" end,
}
load_module("Source/Core/EngineEventBridge.lua")
local Bridge = StockPiler.EngineEventBridge
Bridge.FlushPendingMainSlots = function()
    log[#log + 1] = "slots"
    return heavy
end
Bridge.FlushPendingCraftSlots = function()
    return false
end

Bridge.OnUpdateProcessed(0.016)
local first = table.concat(log, ",")
Bridge.OnUpdateProcessed(0.016)
local second = table.concat(log, ",")
eq(first, "garden,slots,snap,learn,refine:0.016,sched:0.016,paint,macro,timer:0.016,footer,list",
    "a light frame runs every stage in order")
eq(second, first .. "," .. first, "the next frame repeats the same stage order")

log = {}
heavy = true
Bridge._pendingDt = 0
Bridge.OnUpdateProcessed(0.02)
eq(table.concat(log, ","),
    "garden,slots,snap,refine:0.02,paint,macro,timer:0.02,footer",
    "a heavy slot frame skips learn, the scheduler, and the list")
eq(Bridge._pendingDt, 0.02, "skipped scheduler time is carried")
log = {}
heavy = false
Bridge.OnUpdateProcessed(0.01)
check(string.find(table.concat(log, ","), "sched:0.03", 1, true) ~= nil,
    "the next light frame hands the carried time to the scheduler")

----------------------------------------------------------------
-- Store poll stays on its interval. Brew still sees the frame dt.
----------------------------------------------------------------

local now = 5000
local polls = 0
local expires = 0
local brewDts = {}
function GetGameTime()
    return now
end
StockPiler = {
    Util = { TryCallQuiet = function(_, fn) return pcall(fn) end, NowSec = function() return now end },
    Buy = { PollStorePresence = function() polls = polls + 1 end },
    Grow = { ExpireStalePending = function() expires = expires + 1 end },
    Brew = {
        IsLoadJobActive = function() return false end,
        OnUpdate = function(dt) brewDts[#brewDts + 1] = dt end,
    },
    FrameWork = { Pump = function() return false end },
    Ui = {},
}
load_module("Source/Core/Scheduler.lua")
local Sch = StockPiler.Scheduler
Sch.OnUpdate(0.016)
Sch.OnUpdate(0.016)
eq(polls, 1, "two frames inside the poll interval poll the store once")
eq(expires, 1, "grow expiry follows the same poll interval")
eq(#brewDts, 1, "a light brew update is not every frame")
eq(brewDts[1], 0.016, "the brew update sees that frame's elapsed time")
now = now + 1
Sch.OnUpdate(0.05)
eq(polls, 2, "the next poll interval polls the store again")
eq(brewDts[#brewDts], 0.05, "a later brew update sees the new elapsed time")

----------------------------------------------------------------
-- One vendor list stores every price and touches knowledge once.
----------------------------------------------------------------

local touches = {}
StockPiler = {
    Account = { items = {}, vendorCosts = {}, vendorItems = {} },
    Persistence = {},
    Knowledge = nil,
    EventBus = { Fire = function() end },
    Events = {},
}
StockPiler.T = function(k) return tostring(k) end
load_module("Source/Core/Util.lua")
load_module("Source/Stores/KnowledgeStore.lua")
local Know = StockPiler.Knowledge
Know.Touch = function(reason)
    touches[#touches + 1] = tostring(reason)
end
load_module("Source/Adapters/VendorAdapter.lua")
local VA = StockPiler.VendorAdapter
VA.RefreshMatchIndex = function()
    return { gen = 1 }
end
VA.InvalidateMatchIndex = function() end
EA_Window_InteractionStore = {
    displayData = {
        { uniqueID = 11, name = "Vial", cost = 100, tradeSkill = 4 },
        { uniqueID = 12, name = "Seed", cost = 250, tradeSkill = 4 },
    },
}
VA.OnStoreShow()
eq(#touches, 1, "a vendor list touches knowledge once")
eq(touches[1], "vendor", "the batch touch is the vendor reason")
eq(Know.GetVendorCost(11), 100, "the first vendor price is stored")
eq(Know.GetVendorCost(12), 250, "the second vendor price is stored")
touches = {}
eq(Know.RememberVendorCost(11, 150), true, "a single price change is stored")
eq(#touches, 1, "a direct price change still touches knowledge")
eq(touches[1], "vendor-cost", "a direct price change keeps its own reason")

----------------------------------------------------------------
-- Effect filter does not rebuild the potion catalog.
----------------------------------------------------------------

local catalogs = 0
StockPiler = {
    Util = {
        T = function(k) return tostring(k) end,
        ToNarrow = function(v) return tostring(v or "") end,
    },
    Settings = {
        potionSortColumn = "name",
        potionSortAscending = true,
        potionNameFilter = "",
        potionEffectFilter = "",
    },
    ViewList = {
        EffectFilterSignature = function() return "sig" end,
        EffectFilterCycle = function() return { "" } end,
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
    return name == "SPTabPotions" or name == "StockPilerCraftButton"
end
load_module("Source/View/StockPilerTabPotions.lua")
StockPilerTabPotions.Refresh()
eq(catalogs, 1, "the first potion refresh reads the catalog")
eq(#StockPilerTabPotions.listData, 2, "no effect filter shows both potions")
StockPiler.Settings.potionEffectFilter = "heal"
StockPilerTabPotions.Refresh()
eq(catalogs, 1, "changing only the effect filter does not rebuild the catalog")
eq(#StockPilerTabPotions.listData, 1, "the effect filter still hides the other potion")
eq(tostring(StockPilerTabPotions.listData[1].potionKey), "heal", "the remaining row is the heal potion")

----------------------------------------------------------------
-- Craft button scale is applied when the scale changes, not every paint.
----------------------------------------------------------------

local scales = 0
function WindowSetScale()
    scales = scales + 1
end
function WindowSetDimensions() end
StockPiler.Persistence = {
    EnsureSettings = function()
        return { craftButtonScale = 1 }
    end,
}
load_module("Source/View/CraftButton.lua")
StockPiler.CraftButton.ApplyScale()
StockPiler.CraftButton.ApplyScale()
eq(scales, 1, "the same craft button scale is applied once")
StockPiler.Persistence.EnsureSettings = function()
    return { craftButtonScale = 1.5 }
end
StockPiler.CraftButton.ApplyScale()
eq(scales, 2, "a new craft button scale is applied")

if failures > 0 then
    io.stderr:write(string.format("%d/%d checks failed\n", failures, checks))
    os.exit(1)
end
print(string.format("release_117_phase2: %d checks passed", checks))
