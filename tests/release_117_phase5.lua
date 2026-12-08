-- Phase 5 layout pins, and family ladders stay lazy across a bag event.
-- Run: lua5.1 tests/release_117_phase5.lua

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

local function read_file(rel)
    local fh = assert(io.open(ROOT .. "/" .. rel, "rb"))
    local text = fh:read("*a")
    fh:close()
    return text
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

local mod = read_file("StockPiler.mod")
local invAt = mod:find("Source/Stores/InventoryStore.lua", 1, true) or 0
local tipAt = mod:find("Source/View/ItemTooltip.lua", 1, true) or 0
check(invAt > 0 and tipAt > invAt, "item tips load after the inventory store")
check(mod:find("Source/Knowledge/Catalog.lua", 1, true) ~= nil, "the catalog loads from Knowledge")
check(mod:find("Source/View/Catalog.lua", 1, true) == nil, "the catalog is not still listed under View")
local share = read_file("Source/View/RecipeShare.xml")
check(share:find('showing="false"', 1, true) ~= nil, "the share window uses showing")
check(share:find('show="false"', 1, true) == nil, "the share window does not use the old show attribute")
local pack = read_file("scripts/pack.ps1")
check(pack:find("Source", 1, true) ~= nil, "the pack script still copies Source")
check(pack:find("verify-manifest", 1, true) == nil, "the pack script does not pack the manifest checker")

----------------------------------------------------------------
-- A bag event marks slots pending. It does not rebuild ladders.
----------------------------------------------------------------

StockPiler = {
    Util = {
        T = function(k) return tostring(k) end,
        ToNarrow = function(v) return tostring(v or "") end,
    },
    Inventory = { GetSnapGen = function() return 1 end },
    Knowledge = { GetGen = function() return 1 end },
    VendorAdapter = { _matchIndexGen = 0 },
}
load_module("Source/Knowledge/SeedMap.lua")
load_module("Source/Knowledge/SeedMapLadders.lua")
local SM = StockPiler.SeedMap
local builds = 0
local realBuild = SM.BuildAllFamilyLadders
SM.BuildAllFamilyLadders = function(...)
    builds = builds + 1
    return realBuild(...)
end
SM._familyLadderCache = { sentinel = true }
SM._familyLadderCacheKey = "1:1:0"
load_module("Source/Core/EngineEventBridge.lua")
local Bridge = StockPiler.EngineEventBridge
Bridge.OnInventoryUpdated({ 3, 4 })
eq(builds, 0, "a bag change does not rebuild family ladders")
eq(SM._familyLadderCache.sentinel, true, "the ladder cache is left untouched")
eq(Bridge._pendingMainApply, true, "a bag change only marks the slots pending")
eq(Bridge._pendingMainSlots[1], 3, "the pending slots are the ones that changed")
StockPiler.Inventory.GetSnapGen = function() return 2 end
local rebuilt = SM.BuildAllFamilyLadders()
eq(builds, 1, "the next ladder read is what rebuilds")
check(rebuilt.sentinel ~= true, "that read drops the stale cache")

if failures > 0 then
    io.stderr:write(string.format("%d/%d checks failed\n", failures, checks))
    os.exit(1)
end
print(string.format("release_117_phase5: %d checks passed", checks))
