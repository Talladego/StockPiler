-- Phase 2 chunk scan, /stp perf, and the deactivating hook.
-- Run: lua5.1 tests/release_117_88_final.lua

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

function towstring(s)
    return tostring(s)
end

StockPiler = StockPiler or {}
load_module("Source/Stores/InventoryStore.lua")
local Inv = StockPiler.Inventory
Inv._ready = false
Inv.Flush = function() end

local N = 400
local data = {}
for i = 1, N do
    if i % 17 == 0 then
        data[i] = { uniqueID = 0, stackCount = 0 }
    else
        data[i] = { uniqueID = 1000 + i, stackCount = 1 }
    end
end
StockPiler.BagAdapter = {
    FetchLight = function()
        return { { bagType = "craft", data = data } }
    end,
    IterateSlots = function(bagEntry, fn)
        local bag = bagEntry.data
        local bagType = bagEntry.bagType
        for slot = 1, #bag do
            local item = bag[slot]
            if type(item) == "table" and ((tonumber(item.uniqueID) or 0) > 0
                or (tonumber(item.stackCount) or 0) > 0)
            then
                fn(bagType, slot, item)
            end
        end
    end,
}

local function chunked(budget)
    local state = {}
    local out = {}
    local ops = 0
    local guard = 0
    while state.done ~= true and guard < 10000 do
        guard = guard + 1
        local _, examined = Inv.ForEachItemChunk(state, budget, function(item, bag, slot)
            out[#out + 1] = tostring(item.uniqueID) .. ":" .. tostring(bag) .. ":" .. tostring(slot)
        end)
        ops = ops + (tonumber(examined) or 0)
    end
    return out, ops
end

local full = {}
Inv.ForEachItem(function(item, bag, slot)
    full[#full + 1] = tostring(item.uniqueID) .. ":" .. tostring(bag) .. ":" .. tostring(slot)
end)
local sliced, ops = chunked(8)
eq(#sliced, #full, "a sliced cold walk visits the same number of items")
local same = true
for i = 1, #full do
    if sliced[i] ~= full[i] then
        same = false
        break
    end
end
eq(same, true, "a sliced cold walk matches a full ForEachItem")
eq(ops <= N, true, "a large cold bag is scanned once, not once per slice")
eq(ops < (N * N) / 8, true, "the cold walk is not quadratic in the bag size")

----------------------------------------------------------------
-- /stp perf on, off, reset. Bare /stp perf still prints the summary.
----------------------------------------------------------------

local lines = {}
StockPiler.Util = { T = function(key) return tostring(key) end }
StockPiler.T = StockPiler.Util.T
StockPiler.Persistence = {
    EnsureSettings = function() return {} end,
    EnsureAccount = function() end,
}
StockPiler.Debug = {
    Reply = function(msg) lines[#lines + 1] = tostring(msg) end,
}
StockPiler.Perf = {
    Enabled = false,
    SetEnabled = function(on)
        StockPiler.Perf.Enabled = on == true
    end,
    ResetReasonTally = function()
        StockPiler.Perf._reasonTally = {}
    end,
    _summary = { spikes = 4, emptyTrail = 2 },
    _trail = { "hitch" },
    _reasonTally = { prewarm = { hover = 1 } },
    PrintSummary = function()
        lines[#lines + 1] = "summary"
    end,
}
load_module("Source/Bootstrap.lua")
StockPiler.OnSlash("perf")
eq(lines[#lines], "summary", "bare /stp perf prints the summary")
StockPiler.OnSlash("perf on")
eq(StockPiler.Perf.Enabled, true, "/stp perf on enables profiling")
eq(lines[#lines], "boot.perf.on", "/stp perf on confirms in chat")
StockPiler.OnSlash("perf off")
eq(StockPiler.Perf.Enabled, false, "/stp perf off disables profiling")
StockPiler.OnSlash("perf reset")
eq(StockPiler.Perf._summary.spikes, 0, "/stp perf reset clears the spike count")
eq(#StockPiler.Perf._trail, 0, "/stp perf reset clears the trail")
eq(StockPiler.Perf._reasonTally.prewarm, nil, "/stp perf reset clears the reason tally")

----------------------------------------------------------------
-- Chat-link hook deactivates without dropping a later wrapper.
----------------------------------------------------------------

local prevCalls = 0
wstring = { sub = function(s, i, j) return tostring(s):sub(i, j) end }
EA_ChatWindow = {
    OnHyperLinkLButtonUp = function()
        prevCalls = prevCalls + 1
        return "orig"
    end,
}
load_module("Source/Core/Debug.lua")
local D = StockPiler.Debug
D.InstallChatLinkHook()
local wrapped = EA_ChatWindow.OnHyperLinkLButtonUp
EA_ChatWindow.OnHyperLinkLButtonUp = function(...)
    return "later:" .. tostring(wrapped(...))
end
D.UninstallChatLinkHook()
eq(EA_ChatWindow.OnHyperLinkLButtonUp(), "later:orig",
    "shutdown leaves a later chat hook and forwards through ours")

----------------------------------------------------------------
-- ViewList keeps the public crafting helpers.
----------------------------------------------------------------

load_module("Source/View/ViewList.lua")
load_module("Source/Knowledge/MaterialSpec.lua")
local VL = StockPiler.ViewList
local MS = StockPiler.MaterialSpec
eq(VL.SignedBonus(40000), 40000 - 65536, "ViewList.SignedBonus wraps unsigned bonus words")
eq(MS.CraftBonusRefs().STABILITY, 1, "MaterialSpec.CraftBonusRefs still returns stability")
eq(MS.CraftBonusRefs().MULTIPLIER, VL.CraftBonusRefs().MULTIPLIER,
    "the public bonus table matches ViewList")
_G.GameData = { Player = { itemsDirty = false } }
VL.RestorePendingItemsDirty(true)
eq(_G.GameData.Player.itemsDirty, true, "RestorePendingItemsDirty puts the backpack flag back")

if failures > 0 then
    io.stderr:write(string.format("%d/%d checks failed\n", failures, checks))
    os.exit(1)
end
print(string.format("release_117_88_final: %d checks passed", checks))
