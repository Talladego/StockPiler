-- Sticky harvest refine reason must clear once bags settle (#116).
-- Run: lua5.1 tests/refine_harvest_reason.lua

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

local snap = 10
local bagDue = false
local pendingBag = false
local suppressed = false
local frame = 100

StockPiler = {
    FrameCounter = frame,
    Util = {
        NowSec = function()
            return 1000
        end,
    },
    Debug = {
        Print = function() end,
        LogOp = function() end,
    },
    Scheduler = {
        IsSuppressed = function()
            return suppressed == true
        end,
        _bagDue = false,
        _pendingBagFlushAfterSuppress = false,
    },
    Grow = {
        IsEnabled = function()
            return true
        end,
        -- Empty plot: after harvest consume, ShouldAllowRefineNow stays
        -- pre-plant so CollectIntents can exercise the empty-cache latch.
        HasEmptyPlot = function()
            return true
        end,
        HasPendingBufferRefine = function()
            return false
        end,
        IsFillBlocked = function()
            return false
        end,
        PickedThisFrame = function()
            return false
        end,
    },
    Watch = {
        IsAutoGrowEnabled = function()
            return true
        end,
        IsSeedBufferEnabled = function()
            return false
        end,
        GetGen = function()
            return 1
        end,
        GetSeedBufferMin = function()
            return 5
        end,
    },
    Inventory = {
        GetSnapGen = function()
            return snap
        end,
        CountByUid = function()
            return 0
        end,
        CanUseCraftingItem = function()
            return true
        end,
        ForEachItem = function()
        end,
    },
    SeedMap = {
        IsGrowableSpec = function()
            return true
        end,
        IsBagSeedOrSpore = function()
            return false
        end,
        IsHarvestByproduct = function()
            return false
        end,
    },
    MaterialSpec = {
        FromItemData = function()
            return nil
        end,
    },
    RecipeSpec = {},
    RefinePipeline = {
        GetGen = function()
            return 1
        end,
        GetOutstanding = function()
            return 0
        end,
        GetOutstandingSum = function()
            return 0
        end,
    },
    VendorAdapter = {
        IsStoreOpen = function()
            return false
        end,
        IsNonStoreInteractionOpen = function()
            return false
        end,
    },
    TradeSkillCaps = {
        GetCultSkill = function()
            return 0
        end,
        GetApoSkill = function()
            return 0
        end,
    },
}

local function syncSch()
    StockPiler.Scheduler._bagDue = bagDue == true
    StockPiler.Scheduler._pendingBagFlushAfterSuppress = pendingBag == true
end

local function bumpFrame()
    frame = frame + 1
    StockPiler.FrameCounter = frame
end

load_module("Source/Refine.lua")
local Refine = StockPiler.Refine

local function resetRefine()
    Refine.InvalidateIntentCache()
    Refine._refineDirty = false
    Refine._refineDirtyReason = nil
    Refine._refineWaitTicks = 0
    Refine._coldRebuildFrame = 0
    Refine._bagIndexGen = -1
    bagDue = false
    pendingBag = false
    suppressed = false
    syncSch()
end

----------------------------------------------------------------
-- 1) Settled bags: harvest reason clears; next collect is warm.
----------------------------------------------------------------
resetRefine()
Refine.MarkRefineDue("harvest")
eq(Refine._refineDirtyReason, "harvest", "mark arms harvest reason")
eq(Refine.RefineCheckDue(), true, "harvest dirty is due ignoring wait")

bumpFrame()
eq(Refine.TryTick("t1"), false, "empty intents miss")
eq(Refine._refineDirty, false, "settled bags clear dirty")
eq(Refine._refineDirtyReason, nil, "settled bags clear harvest reason")
check((tonumber(Refine._refineWaitTicks) or 0) >= 5, "empty miss arms wait ticks")
eq(Refine.RefineCheckDue(), false, "after consume, wait ticks gate RefineCheckDue")

local coldAfterMiss = tonumber(Refine._coldRebuildFrame) or 0
check(coldAfterMiss > 0, "first collect rebuilt cold")

bumpFrame()
local warm = Refine.CollectIntents()
check(type(warm) == "table" and #warm == 0, "second collect returns empty")
eq(tonumber(Refine._coldRebuildFrame) or 0, 0, "second collect is a warm hit")

----------------------------------------------------------------
-- 2) Bag flush still due: keep harvest reason.
----------------------------------------------------------------
resetRefine()
bagDue = true
syncSch()
Refine.MarkRefineDue("harvest")
bumpFrame()
eq(Refine.TryTick("t2"), false, "bag-due empty miss")
eq(Refine._refineDirty, true, "bag-due keeps dirty")
eq(Refine._refineDirtyReason, "harvest", "bag-due keeps harvest reason")
eq(Refine.RefineCheckDue(), true, "bag-due harvest still bypasses wait")

local coldWhileDue = tonumber(Refine._coldRebuildFrame) or 0
bumpFrame()
Refine.CollectIntents()
check((tonumber(Refine._coldRebuildFrame) or 0) == frame, "harvestDirty still forces cold rebuild while bag due")
check((tonumber(Refine._coldRebuildFrame) or 0) ~= coldWhileDue, "cold frame advances on harvestDirty bust")

----------------------------------------------------------------
-- 3) Pending bag flush after suppress: keep harvest reason.
----------------------------------------------------------------
resetRefine()
pendingBag = true
syncSch()
Refine.MarkRefineDue("harvest")
bumpFrame()
eq(Refine.TryTick("t3"), false, "pending-bag empty miss")
eq(Refine._refineDirtyReason, "harvest", "pending bag flush keeps harvest reason")

----------------------------------------------------------------
-- 4) Suppressed: keep harvest reason.
----------------------------------------------------------------
resetRefine()
suppressed = true
syncSch()
Refine.MarkRefineDue("harvest")
bumpFrame()
eq(Refine.TryTick("t4"), false, "suppressed empty miss")
eq(Refine._refineDirtyReason, "harvest", "suppressed keeps harvest reason")

----------------------------------------------------------------
-- 5) After consume, snapGen change still busts empty cache.
----------------------------------------------------------------
resetRefine()
Refine.MarkRefineDue("harvest")
bumpFrame()
Refine.TryTick("t5")
eq(Refine._refineDirtyReason, nil, "consume before snap test")
eq(tonumber(Refine._emptyIntentSnapGen) or 0, snap, "empty latch pinned to snap")

snap = snap + 1
bumpFrame()
Refine.CollectIntents()
eq(tonumber(Refine._coldRebuildFrame) or 0, frame, "snap move busts empty latch")
eq(tonumber(Refine._emptyIntentSnapGen) or 0, snap, "empty latch follows new snap")

----------------------------------------------------------------
-- 6) Next harvest re-arms the reason.
----------------------------------------------------------------
resetRefine()
Refine.MarkRefineDue("harvest")
bumpFrame()
Refine.TryTick("t6a")
eq(Refine._refineDirtyReason, nil, "first harvest consumed")
Refine.MarkRefineDue("harvest")
eq(Refine._refineDirty, true, "second harvest re-arms dirty")
eq(Refine._refineDirtyReason, "harvest", "second harvest re-arms reason")
eq(Refine.RefineCheckDue(), true, "re-armed harvest is due")

----------------------------------------------------------------
-- 7) Non-harvest dirty still clears on empty miss.
----------------------------------------------------------------
resetRefine()
Refine.MarkRefineDue("seed-buffer")
eq(Refine._refineDirtyReason, "seed-buffer", "seed-buffer mark reason")
bumpFrame()
eq(Refine.TryTick("t7"), false, "seed-buffer empty miss")
eq(Refine._refineDirty, false, "non-harvest dirty clears on empty miss")
eq(Refine._refineDirtyReason, nil, "non-harvest reason clears on empty miss")

----------------------------------------------------------------
-- 8) Orchestrator refine-miss gate skips re-pick when already picked.
----------------------------------------------------------------
local dirtyMarks = 0
local getPlantCalls = 0
StockPiler.Grow.PickedThisFrame = function()
    return true
end
StockPiler.Grow.MarkPlantJobDirty = function()
    dirtyMarks = dirtyMarks + 1
end
StockPiler.Grow.GetPlantJob = function()
    getPlantCalls = getPlantCalls + 1
    return nil
end

-- Mirror the #116 gate from Orchestrator._TickBody.
local canPlant = true
local Grow = StockPiler.Grow
local hasSeeds = false
if canPlant and Grow and Grow.MarkPlantJobDirty then
    local alreadyPicked = Grow.PickedThisFrame and Grow.PickedThisFrame() == true
    if alreadyPicked ~= true then
        Grow.MarkPlantJobDirty("refine-miss")
        if Grow.GetPlantJob then
            local job = Grow.GetPlantJob()
            hasSeeds = type(job) == "table" and (tonumber(job.seedUid) or 0) > 0
        end
    end
end
eq(dirtyMarks, 0, "already-picked skips MarkPlantJobDirty")
eq(getPlantCalls, 0, "already-picked skips second GetPlantJob")
eq(hasSeeds, false, "already-picked leaves hasSeeds unchanged")

dirtyMarks = 0
getPlantCalls = 0
StockPiler.Grow.PickedThisFrame = function()
    return false
end
hasSeeds = false
if canPlant and Grow and Grow.MarkPlantJobDirty then
    local alreadyPicked = Grow.PickedThisFrame and Grow.PickedThisFrame() == true
    if alreadyPicked ~= true then
        Grow.MarkPlantJobDirty("refine-miss")
        if Grow.GetPlantJob then
            local job = Grow.GetPlantJob()
            hasSeeds = type(job) == "table" and (tonumber(job.seedUid) or 0) > 0
        end
    end
end
eq(dirtyMarks, 1, "cache-hit path still marks dirty")
eq(getPlantCalls, 1, "cache-hit path still re-probes")

io.write(string.format("refine_harvest_reason: %d checks, %d failures\n", checks, failures))
if failures > 0 then
    os.exit(1)
end
