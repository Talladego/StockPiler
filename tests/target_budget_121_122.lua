-- #121 target chip max 999. #122 budget-short chat, chip, and row status.
-- Run: lua5.1 tests/target_budget_121_122.lua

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

local row = {
    watches = {},
    plantWatches = {},
    autoBuyEnabled = true,
    autoBuyBudgetGold = 50,
    autoBuySpentBrass = 0,
    autoBuyReserveGold = 10,
}
StockPiler = {
    Util = {
        CharacterRow = function()
            return row
        end,
        T = function(key, tokens)
            if type(tokens) ~= "table" then
                return tostring(key)
            end
            if key == "buy.blocked.budget_short" then
                return "short:" .. tostring(tokens.item)
                    .. ":" .. tostring(tokens.need)
                    .. ":" .. tostring(tokens.remain)
                    .. ":" .. tostring(tokens.gold)
            end
            if key == "buy.blocked.budget" then
                return "spent:" .. tostring(tokens.spent) .. ":" .. tostring(tokens.gold)
            end
            if key == "tip.watch.budget_chip" then
                return "chip:" .. tostring(tokens.remain)
            end
            if key == "tip.watch.budget_block" then
                return "block:" .. tostring(tokens.item)
                    .. ":" .. tostring(tokens.need)
                    .. ":" .. tostring(tokens.remain)
            end
            return tostring(key)
        end,
        NowSec = function()
            return 0
        end,
    },
    Watch = {},
    Debug = { LogOp = function() end, Print = function() end },
    Perf = { Begin = function() end, End = function() end, Mark = function() end },
}
StockPiler.T = StockPiler.Util.T

load_module("Source/Stores/WatchStore.lua")
local Watch = StockPiler.Watch
eq(Watch.SetTarget("uid:potion", 999).targetStock, 999, "a potion target of 999 is stored")
eq(Watch.SetPlantTarget("plant:weed", 999).targetStock, 999, "a plant target of 999 is stored")
eq(Watch.SetTarget("uid:potion", 200).targetStock, 200, "a potion target of 200 is stored")
eq(Watch.SetTarget("uid:potion", 1000).targetStock, 1000, "the store does not cap a target above 999")
eq(Watch.SetTarget("uid:potion", -4).targetStock, 0, "a negative potion target floors at 0")
eq(Watch.SetPlantTarget("plant:weed", -2).targetStock, 0, "a negative plant target floors at 0")

load_module("Source/View/StockPilerTabWatch.lua")
local tipped = nil
StockPilerTabWatch._priv.Tip = function(msg)
    tipped = tostring(msg)
end
load_module("Source/View/StockPilerTabWatchTips.lua")
eq(StockPilerTabWatch.ClampTarget(200), 200, "the target chip keeps 200")
eq(StockPilerTabWatch.ClampTarget(999), 999, "the target chip allows 999")
eq(StockPilerTabWatch.ClampTarget(1000), 999, "the target chip clamps 1000 to 999")
eq(StockPilerTabWatch.ClampTarget(990 + 10), 999, "shift-step from 990 stops at 999")
eq(StockPilerTabWatch.ClampTarget(-1), 0, "the target chip floors at 0")

local okC, warnC = StockPilerTabWatch.BudgetChipColors("ok"), nil
local spentC, spentBg = StockPilerTabWatch.BudgetChipColors("spent")
local shortC, shortBg = StockPilerTabWatch.BudgetChipColors("short")
okC = StockPilerTabWatch.BudgetChipColors("ok")
eq(okC[2], 200, "a fitting budget chip is green")
eq(shortC[1], 220, "a short budget chip is amber")
eq(shortC[2], 180, "amber uses the warning green channel")
eq(shortBg[1], 90, "amber chip background is tinted")
eq(spentC[1], 220, "a spent budget chip is red")
eq(spentBg[1], 90, "a spent budget chip background is red")
eq(spentBg[2], 30, "a spent budget chip background is not amber")

----------------------------------------------------------------
-- AutoBuy budget stop chat and chip state.
----------------------------------------------------------------

load_module("Source/Buy.lua")
local Buy = StockPiler.Buy
Watch.IsAutoBuyEnabled = function()
    return row.autoBuyEnabled == true
end
Watch.GetAutoBuyBudgetGold = function()
    return row.autoBuyBudgetGold
end
Watch.GetAutoBuySpentBrass = function()
    return row.autoBuySpentBrass
end
Watch.GetAutoBuyReserveGold = function()
    return row.autoBuyReserveGold
end
StockPiler.TradeSkillCaps = {
    CanAutoBuy = function()
        return true
    end,
}
StockPiler.VendorAdapter = {
    IsStoreOpen = function()
        return true
    end,
    IsBuybackView = function()
        return false
    end,
    GetPlayerMoneyBrass = function()
        return 1000000
    end,
}
StockPiler.Knowledge = {
    costs = {},
    GetVendorCost = function(uid)
        return StockPiler.Knowledge.costs[tonumber(uid) or 0] or 0
    end,
}
local chat = {}
StockPiler.CraftChatAdapter = {
    Print = function(msg)
        chat[#chat + 1] = tostring(msg)
    end,
}
StockPiler.Scheduler = { WakeAutoBuy = function() end, EnqueuePlanRebuild = function() end }
StockPiler.EventBus = { FireWatchUiDirty = function() end, FireFooterDirty = function() end }

local function lastChat()
    return chat[#chat]
end

local function armJobs(jobs)
    StockPiler.Planner = {
        CollectVendorBuyJobs = function()
            return jobs
        end,
    }
    Buy._suppressQueueSchedule = true
    Buy.InvalidateJobsCache()
    Buy.CollectBuyJobs()
    Buy._suppressQueueSchedule = false
end

-- Next unit fits: green. A later expensive job does not turn the chip amber.
row.autoBuySpentBrass = 0
StockPiler.Knowledge.costs[10] = 1000
StockPiler.Knowledge.costs[11] = 400000
armJobs({
    { uid = 10, name = "Vial", deficit = 2 },
    { uid = 11, name = "Scales", deficit = 1 },
})
local chip = Buy.GetBudgetChipState()
eq(chip.state, "ok", "the next known unit that fits stays green")
eq(chip.need, 1000, "green reports the next unit cost")

-- The first queued job has no known price: stay green. Do not skip ahead.
row.autoBuySpentBrass = 490000
StockPiler.Knowledge.costs[12] = 0
armJobs({
    { uid = 12, name = "Unknown", deficit = 3 },
    { uid = 11, name = "Armor Scales", deficit = 1 },
})
chip = Buy.GetBudgetChipState()
eq(chip.state, "ok", "an unpriced first job stays green")
eq(chip.need, 0, "an unpriced first job does not report a later cost")

-- The first queued job itself costs more than Left.
armJobs({
    { uid = 11, name = "Armor Scales", deficit = 1 },
})
chip = Buy.GetBudgetChipState()
eq(chip.state, "short", "the next queued unit that costs more than Left is amber")
eq(chip.name, "Armor Scales", "amber names the blocking item")
eq(chip.need, 400000, "amber reports that unit cost")
eq(chip.remain, 10000, "amber reports the brass still left")

-- No queued price: still green while Left is above 0. No vendor walk.
local walked = 0
Buy.FindStoreMatch = function()
    walked = walked + 1
    return nil, 0
end
armJobs({ { uid = 99, name = "Mystery", deficit = 1 } })
chip = Buy.GetBudgetChipState()
eq(chip.state, "ok", "an unpriced queue stays green")
eq(walked, 0, "the chip does not scan the vendor")

-- Left is 0: red, even if a cheap unit is queued.
row.autoBuySpentBrass = 500000
armJobs({ { uid = 10, name = "Vial", deficit = 1 } })
chip = Buy.GetBudgetChipState()
eq(chip.state, "spent", "a used-up Budget is red")
eq(chip.remain, 0, "spent reports no brass left")

-- Row overlay.
local text, key = StockPilerTabWatch.BudgetStatusDisplay("buy_ingredients", "Buy materials")
eq(text, "watch.status.budget_spent", "a buy-waiting row overlays Budget spent")
eq(key, "budget_spent", "the spent overlay uses the red status key")
row.autoBuySpentBrass = 490000
armJobs({ { uid = 11, name = "Armor Scales", deficit = 1 } })
text, key, chip = StockPilerTabWatch.BudgetStatusDisplay("need_vendor", "Open a vendor")
eq(text, "watch.status.budget_short", "a vendor-wait row overlays Budget short")
eq(key, "budget_short", "the short overlay uses the amber status key")
eq(chip.name, "Armor Scales", "the overlay keeps the blocking item")

-- A bag snapshot clears the fresh cache. The last queue still paints short.
Buy._storeWasOpen = false
Buy._pendingBuy = nil
Buy._visitStopReason = nil
Buy.OnInventorySnapshot()
eq(Buy._jobsCache, nil, "a bag snapshot drops the fresh jobs cache")
eq(type(Buy._lastJobs), "table", "a bag snapshot keeps the last collected queue")
chip = Buy.GetBudgetChipState()
eq(chip.state, "short", "a bag snapshot keeps Budget short")
text, key = StockPilerTabWatch.BudgetStatusDisplay("buy_ingredients", "Buy materials")
eq(text, "watch.status.budget_short", "a bag snapshot keeps the Budget short label")
eq(key, "budget_short", "a bag snapshot keeps the Budget short overlay")

-- Open store, cached miss on the first job: judge the next job the cache says is sold.
Buy._storeMatchCacheToken = "0:0"
Buy._storeMatchCache = {
    ["1:12:"] = { miss = true },
    ["2:11:"] = { item = { uniqueID = 11, name = "Armor Scales" }, cost = 400000 },
}
armJobs({
    { uid = 12, name = "Unknown", deficit = 1 },
    { uid = 11, name = "Armor Scales", deficit = 1 },
})
local finds = 0
local prevFind = Buy.FindStoreMatch
Buy.FindStoreMatch = function()
    finds = finds + 1
    return nil, 0
end
chip = Buy.GetBudgetChipState()
eq(chip.state, "short", "a cached store miss skips to the item the store sells")
eq(chip.name, "Armor Scales", "the sold item is the blocking one")
eq(finds, 0, "store filtering does not walk the vendor")
Buy.FindStoreMatch = prevFind
Buy._storeMatchCache = nil
armJobs({ { uid = 11, name = "Armor Scales", deficit = 1 } })

text, key = StockPilerTabWatch.BudgetStatusDisplay("ready_to_craft", "Ready to brew")
eq(text, "Ready to brew", "a brew-ready row is not a budget overlay")
eq(key, "ready_to_craft", "a brew-ready status key stays put")
row.autoBuyEnabled = false
text, key = StockPilerTabWatch.BudgetStatusDisplay("buy_ingredients", "Buy materials")
eq(text, "Buy materials", "AutoBuy off leaves the buy status alone")
row.autoBuyEnabled = true

local rows = StockPilerTabWatch._priv.BuildStatusTooltipRows({
    statusKey = "buy_ingredients",
    statusText = "Buy materials",
})
eq(rows[1].text, "watch.status.budget_short", "the status tip title is Budget short")
eq(rows[2].text, "Buy materials", "the status tip keeps the underlying buy reason")
eq(rows[3].text, "block:Armor Scales:40g:1g", "the status tip names the blocking item")

-- Chip tip line.
StockPilerTabWatch.OnMouseOverBudget()
check(string.find(tipped, "block:Armor Scales:40g:1g", 1, true) ~= nil,
    "the Budget chip tip names the blocking item when amber")
eq(StockPilerTabWatch.BudgetChipPaintState(), "short", "AutoBuy on paints the chip short")

row.autoBuyEnabled = false
eq(StockPilerTabWatch.BudgetChipPaintState(), "ok",
    "AutoBuy off stays green while brass remains")
tipped = nil
StockPilerTabWatch.OnMouseOverBudget()
check(tipped ~= nil and string.find(tipped, "block:", 1, true) == nil,
    "AutoBuy off leaves the blocking item out of the tip")
row.autoBuySpentBrass = 500000
eq(StockPilerTabWatch.BudgetChipPaintState(), "spent",
    "AutoBuy off is red only when the Budget is spent")
row.autoBuySpentBrass = 490000
row.autoBuyEnabled = true
eq(StockPilerTabWatch.BudgetChipPaintState(), "short", "turning AutoBuy on shows Budget short again")

-- Chat: next unit does not fit.
chat = {}
Buy._visitStopReason = nil
Buy._visitSpentBrass = 0
Buy._visitBought = 0
Buy._visitPurchases = 0
Buy._pendingBuy = nil
Buy._lateBuyAttempts = nil
Buy._nextBuyAfter = 0
Buy._noSpendCooldownUntil = {}
Buy._fillChatPending = {}
Buy._planArmedAfterFill = false
Buy._storeMatchCache = nil
row.autoBuySpentBrass = 490000
Buy.CollectBuyJobs = function()
    return {
        {
            uid = 11,
            name = "Armor Scales",
            deficit = 1,
            role = "stabilizer",
            acquireKey = "scales",
        },
    }
end
Buy.FindStoreMatch = function()
    return { uniqueID = 11, slotNum = 2, name = "Armor Scales" }, 20000
end
eq(Buy.IssueOne("short"), false, "a unit that does not fit stops the visit")
eq(Buy._visitStopReason, "budget", "the stop reason is budget")
eq(lastChat(), "short:Armor Scales:2g:1g:50g", "chat names the item and what is left")
eq(Buy._budgetBlockDetail, nil, "the stop consumes the budget detail")

-- Chat: allowance empty.
chat = {}
Buy._visitStopReason = nil
Buy._storeMatchCache = nil
row.autoBuySpentBrass = 500000
Buy.FindStoreMatch = function()
    return { uniqueID = 10, slotNum = 1, name = "Vial" }, 100
end
Buy.CollectBuyJobs = function()
    return {
        { uid = 10, name = "Vial", deficit = 1, role = "container", acquireKey = "vial" },
    }
end
eq(Buy.IssueOne("spent"), false, "an empty Budget stops the visit")
eq(lastChat(), "spent:50g:50g", "an empty Budget says Budget spent")

-- Opening the store again clears a stashed detail from the previous visit.
Buy._storeWasOpen = false
Buy._budgetBlockDetail = { name = "Armor Scales", need = 20000, remain = 10000 }
Buy._visitStopReason = "budget"
Buy.OnStoreShow()
eq(Buy._budgetBlockDetail, nil, "opening the store clears the budget detail")

if failures > 0 then
    io.stderr:write(string.format("%d/%d checks failed\n", failures, checks))
    os.exit(1)
end
print(string.format("target_budget_121_122: %d checks passed", checks))
