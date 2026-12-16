-- Orch refine defer after a cold plant pick counts ticks, not frames (#117).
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
local holdFast = 0
local picked = true
local intentsCached = false
local idleSet = nil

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
            -- Simulate a cold PickPlantCandidate walk this frame.
            StockPiler.Grow._plantPickFrame = tonumber(StockPiler.FrameCounter) or 0
            return nil
        end,
        PickedThisFrame = function()
            local f = tonumber(StockPiler.FrameCounter) or 0
            return picked == true and f > 0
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

-- HasAutoGrowWork needs empty plot or refine due; stub via Grow empty + refine dirty path.
-- Orch.HasAutoGrowWork reads Grow/Refine; keep empty plot true.

load_module("Source/Core/Orchestrator.lua")
local Orch = StockPiler.Orchestrator

-- Patch HoldFastTick effect: SetAutoGrowIdle(false) already counts via idleSet.
local function bump()
    frame = frame + 1
    StockPiler.FrameCounter = frame
    StockPiler.Grow._plantPickFrame = nil
end

----------------------------------------------------------------
-- Tick 1: cold pick + cold intents => defer, no TryTick.
----------------------------------------------------------------
tryTicks = 0
Orch._refineDeferSkipNext = false
picked = true
intentsCached = false
Orch._TickBody()
eq(tryTicks, 0, "first cold pick defers refine (no TryTick)")
eq(Orch._refineDeferSkipNext, true, "defer arms the following tick")
eq(idleSet, false, "deferred refine keeps AutoGrow awake")

----------------------------------------------------------------
-- Next tick, more than one frame later: latch still runs TryTick.
----------------------------------------------------------------
frame = frame + 3
StockPiler.FrameCounter = frame
StockPiler.Grow._plantPickFrame = frame
tryTicks = 0
Orch._TickBody()
eq(tryTicks, 1, "next tick runs TryTick even when frames are more than 1 apart")
eq(Orch._refineDeferSkipNext, false, "the skip flag clears when refine runs")

----------------------------------------------------------------
-- Tick 3: warm intents => never defer even with a cold pick.
----------------------------------------------------------------
bump()
Orch.ClearFillBlocked()
StockPiler.Grow._plantPickFrame = frame
intentsCached = true
tryTicks = 0
Orch._TickBody()
eq(tryTicks, 1, "warm intents skip the defer gate")

----------------------------------------------------------------
-- Every tick cold-picks: refine still runs every other tick.
----------------------------------------------------------------
Orch._refineDeferSkipNext = false
intentsCached = false
local ran = {}
for i = 1, 4 do
    bump()
    StockPiler.Grow._plantPickFrame = frame
    tryTicks = 0
    Orch._TickBody()
    ran[i] = tryTicks
end
eq(ran[1], 0, "cold streak tick 1 defers")
eq(ran[2], 1, "cold streak tick 2 runs TryTick")
eq(ran[3], 0, "cold streak tick 3 defers")
eq(ran[4], 1, "cold streak tick 4 runs TryTick")

io.write(string.format("orch_refine_defer_after_pick: %d checks, %d failures\n", checks, failures))
if failures > 0 then
    os.exit(1)
end
