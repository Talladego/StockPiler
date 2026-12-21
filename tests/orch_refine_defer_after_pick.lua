-- Orch refine defer after a cold plant pick: refine-run tick skips cold pick (#117).
-- Run: lua5.1 tests/orch_refine_defer_after_pick.lua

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

local frame = 100
local tryTicks = 0
local getPlantCalls = 0
local peekPlantCalls = 0
local idleSet = nil
local intentsCached = false
local cachedJob = nil

StockPiler = {
    FrameCounter = frame,
    Util = {
        NowSec = function()
            return 1000
        end,
    },
    Debug = {
        LogOp = function() end,
        Print = function() end,
    },
    Perf = {
        Begin = function() end,
        End = function() end,
        Mark = function() end,
    },
    Watch = {
        IsAutoGrowEnabled = function()
            return true
        end,
        IsAutoBuyEnabled = function()
            return false
        end,
        IsSeedBufferEnabled = function()
            return false
        end,
    },
    Scheduler = {
        IsSessionSettling = function()
            return false
        end,
        SetAutoGrowIdle = function(v)
            idleSet = v
        end,
        ArmOrchDecisionHold = function() end,
        WakeAutoGrow = function() end,
        BuySkippedThisFrame = function()
            return false
        end,
    },
    Grow = {
        HasEmptyPlot = function()
            return true
        end,
        HasPendingBufferRefine = function()
            return false
        end,
        IsFillBlocked = function()
            return false
        end,
        GetPlantJob = function()
            getPlantCalls = getPlantCalls + 1
            -- Simulate a cold PickPlantCandidate walk this frame.
            StockPiler.Grow._plantPickFrame = tonumber(StockPiler.FrameCounter) or 0
            return nil
        end,
        PeekCachedPlantJob = function()
            peekPlantCalls = peekPlantCalls + 1
            return cachedJob
        end,
        PickedThisFrame = function()
            local f = tonumber(StockPiler.FrameCounter) or 0
            return f > 0
                and (tonumber(StockPiler.Grow._plantPickFrame) or 0) == f
        end,
        IssuePlantOne = function()
            return false
        end,
        NeedsCurrentStageAdditive = function()
            return false
        end,
        ShouldHoldPlantForReadyHarvest = function()
            return false
        end,
        MarkPlantJobDirty = function() end,
        ShortClimbPending = function()
            return false
        end,
        IsSeedBufferSatisfied = function()
            return true
        end,
        ClearFillBlocked = function() end,
    },
    Refine = {
        ShouldAllowRefineNow = function()
            return true
        end,
        RefineCheckDue = function()
            return true
        end,
        PeekCachedIntents = function()
            if intentsCached then
                return {}
            end
            return nil
        end,
        TryTick = function()
            tryTicks = tryTicks + 1
            return false
        end,
        TakeDeferredIssue = function()
            return false
        end,
        MaybeNotifyBlocked = function()
            return false
        end,
        MarkRefineDue = function() end,
    },
    Buy = {
        NeedsTick = function()
            return false
        end,
    },
}

load_module("Source/Core/Orchestrator.lua")
local Orch = StockPiler.Orchestrator

local function bump()
    frame = frame + 1
    StockPiler.FrameCounter = frame
    StockPiler.Grow._plantPickFrame = nil
end

----------------------------------------------------------------
-- Tick 1: cold pick + cold intents => defer, no TryTick.
----------------------------------------------------------------
tryTicks = 0
getPlantCalls = 0
peekPlantCalls = 0
Orch._refineDeferSkipNext = false
intentsCached = false
Orch._TickBody()
eq(tryTicks, 0, "first cold pick defers refine (no TryTick)")
eq(getPlantCalls, 1, "first tick cold-picks via GetPlantJob")
eq(peekPlantCalls, 0, "first tick does not peek cache")
eq(Orch._refineDeferSkipNext, true, "defer arms the following tick")
eq(idleSet, false, "deferred refine keeps AutoGrow awake")

----------------------------------------------------------------
-- Next tick: honor latch => TryTick, no cold GetPlantJob.
----------------------------------------------------------------
frame = frame + 3
StockPiler.FrameCounter = frame
StockPiler.Grow._plantPickFrame = nil
tryTicks = 0
getPlantCalls = 0
peekPlantCalls = 0
Orch._TickBody()
eq(tryTicks, 1, "next tick runs TryTick even when frames are more than 1 apart")
eq(getPlantCalls, 0, "refine-run tick does not cold GetPlantJob")
eq(peekPlantCalls, 1, "refine-run tick uses PeekCachedPlantJob")
eq(Orch._refineDeferSkipNext, false, "the skip flag clears when refine runs")
eq(StockPiler.Grow.PickedThisFrame(), false, "refine-run tick did not cold-pick")

----------------------------------------------------------------
-- Tick 3: warm intents => never defer even with a cold pick.
----------------------------------------------------------------
bump()
Orch.ClearFillBlocked()
intentsCached = true
tryTicks = 0
getPlantCalls = 0
peekPlantCalls = 0
Orch._TickBody()
eq(tryTicks, 1, "warm intents skip the defer gate")
eq(getPlantCalls, 1, "warm-intents tick still cold-picks")
eq(peekPlantCalls, 0, "warm-intents tick does not peek")

----------------------------------------------------------------
-- Every tick would cold-pick: odd ticks pick+defer, even refine-only.
----------------------------------------------------------------
Orch._refineDeferSkipNext = false
intentsCached = false
local ranTry = {}
local ranGet = {}
local ranPeek = {}
for i = 1, 4 do
    bump()
    tryTicks = 0
    getPlantCalls = 0
    peekPlantCalls = 0
    Orch._TickBody()
    ranTry[i] = tryTicks
    ranGet[i] = getPlantCalls
    ranPeek[i] = peekPlantCalls
end
eq(ranTry[1], 0, "cold streak tick 1 defers")
eq(ranGet[1], 1, "cold streak tick 1 cold-picks")
eq(ranPeek[1], 0, "cold streak tick 1 no peek")
eq(ranTry[2], 1, "cold streak tick 2 runs TryTick")
eq(ranGet[2], 0, "cold streak tick 2 no cold pick")
eq(ranPeek[2], 1, "cold streak tick 2 peeks cache")
eq(ranTry[3], 0, "cold streak tick 3 defers")
eq(ranGet[3], 1, "cold streak tick 3 cold-picks")
eq(ranTry[4], 1, "cold streak tick 4 runs TryTick")
eq(ranGet[4], 0, "cold streak tick 4 no cold pick")

----------------------------------------------------------------
-- Stale latch: refine not due => latch clears without TryTick.
----------------------------------------------------------------
Orch._refineDeferSkipNext = true
StockPiler.Refine.RefineCheckDue = function()
    return false
end
bump()
tryTicks = 0
getPlantCalls = 0
peekPlantCalls = 0
Orch._TickBody()
eq(tryTicks, 0, "stale latch does not TryTick when refine not due")
eq(Orch._refineDeferSkipNext, false, "stale latch clears")
eq(peekPlantCalls, 1, "stale latch still skipped cold pick that tick")

----------------------------------------------------------------
-- Refine-miss re-probe does not cold-pick on the latch tick.
----------------------------------------------------------------
local missMarks = 0
StockPiler.Grow.MarkPlantJobDirty = function(reason)
    if reason == "refine-miss" then
        missMarks = missMarks + 1
    end
end
StockPiler.Refine.RefineCheckDue = function()
    return true
end
Orch._refineDeferSkipNext = true
intentsCached = false
cachedJob = nil
bump()
StockPiler.Grow._plantPickFrame = nil
tryTicks = 0
getPlantCalls = 0
peekPlantCalls = 0
missMarks = 0
Orch._TickBody()
eq(tryTicks, 1, "latch tick still runs TryTick before a miss re-probe")
eq(getPlantCalls, 0, "latch tick does not re-probe with GetPlantJob")
eq(missMarks, 0, "latch tick does not mark a refine-miss plant probe")

----------------------------------------------------------------
-- Real PeekCachedPlantJob: cache only, no pick frame.
----------------------------------------------------------------
load_module("Source/Grow.lua")
local RealGrow = StockPiler.Grow
local beforeFrame = RealGrow._plantPickFrame
RealGrow._plantQueueDirty = true
RealGrow._plantJobProbed = true
RealGrow._cachedPlantJob = { seedUid = 9 }
eq(RealGrow.PeekCachedPlantJob(), nil, "a dirty plant queue does not peek")
RealGrow._plantQueueDirty = false
RealGrow._plantJobProbed = false
eq(RealGrow.PeekCachedPlantJob(), nil, "an unprobed cache does not peek")
RealGrow._plantJobProbed = true
RealGrow._cachedPlantJob = { seedUid = 0 }
eq(RealGrow.PeekCachedPlantJob(), nil, "a zero seed uid is not a cached plant job")
RealGrow._cachedPlantJob = { seedUid = 9 }
local peeked = RealGrow.PeekCachedPlantJob()
eq(type(peeked), "table", "a probed cache returns the job")
eq(peeked and peeked.seedUid, 9, "peek returns the cached seed")
eq(RealGrow._plantPickFrame, beforeFrame, "peek does not update the pick frame")

io.write(string.format("orch_refine_defer_after_pick: %d checks, %d failures\n", checks, failures))
if failures > 0 then
    os.exit(1)
end
