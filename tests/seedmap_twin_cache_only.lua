-- Cache-only growable twin hits/misses survive bag snap bumps (#117).
-- Run: lua5.1 tests/seedmap_twin_cache_only.lua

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

local snap = 1
local knowGen = 1
local matches = 0
local bagItems = {}
local accountItems = {}

StockPiler = {
    Util = {
        ToNarrow = function(v)
            return tostring(v or "")
        end,
    },
    Knowledge = {
        GetGen = function()
            return knowGen
        end,
        Grows = function()
            return {}
        end,
        Refines = function()
            return {}
        end,
        Items = function()
            return accountItems
        end,
    },
    Account = {
        items = accountItems,
    },
    Inventory = {
        GetSnapGen = function()
            return snap
        end,
        GetSample = function()
            return nil
        end,
        ForEachItem = function(fn)
            for i = 1, #bagItems do
                if fn(bagItems[i]) == false then
                    return
                end
            end
        end,
        CountByUid = function()
            return 0
        end,
    },
    Items = {
        AsItemData = function(uid)
            uid = tonumber(uid) or 0
            local row = accountItems[tostring(uid)] or accountItems[uid]
            if type(row) == "table" then
                return {
                    uniqueID = uid,
                    name = row.name or "Plant",
                    skillLevel = row.skillLevel or 25,
                }
            end
            return nil
        end,
        GetByUid = function(uid)
            return accountItems[tostring(uid)] or accountItems[uid]
        end,
    },
    MaterialSpec = {
        ProductKey = function(spec)
            if type(spec) ~= "table" then
                return ""
            end
            return "pk:" .. tostring(spec.effectId or 0) .. ":" .. tostring(spec.role or "")
        end,
        Key = function(spec)
            return StockPiler.MaterialSpec.ProductKey(spec)
        end,
        ProductMatches = function(itemData, spec)
            matches = matches + 1
            if type(itemData) ~= "table" or type(spec) ~= "table" then
                return false
            end
            local uid = tonumber(itemData.uniqueID) or tonumber(itemData.uid) or 0
            local want = tonumber(spec.matchUid) or 0
            return want > 0 and uid == want
        end,
        IsCultivationAdditive = function()
            return false
        end,
    },
}

load_module("Source/Knowledge/SeedMap.lua")
local SM = StockPiler.SeedMap

local function fingerprint(matchUid)
    return {
        role = "main",
        tradeSkill = 4,
        skillLevel = 25,
        effectId = 42,
        matchUid = matchUid,
    }
end

----------------------------------------------------------------
-- 1) Cache-only miss is stored and reused across a snap bump.
----------------------------------------------------------------
accountItems = {
    ["1"] = { uniqueID = 1, name = "Other Plant", kind = "plant", skillLevel = 25 },
}
StockPiler.Account.items = accountItems
matches = 0
local missSpec = fingerprint(999)
eq(SM.FindGrowableTwinUid(missSpec, { cacheOnly = true }), 0, "empty knowledge is a cache-only miss")
local missWalks = matches
check(missWalks > 0, "first cache-only miss walks Account.items")
matches = 0
snap = snap + 1
eq(SM.FindGrowableTwinUid(missSpec, { cacheOnly = true }), 0, "snap bump still returns the miss")
eq(matches, 0, "snap bump does not re-walk for a stored cache-only miss")
eq(tonumber(SM._growTwinCacheOnlyGen) or 0, knowGen, "cache-only map is keyed on knowledge gen")

----------------------------------------------------------------
-- 2) Knowledge gen bump forces a re-search.
----------------------------------------------------------------
accountItems["100"] = { uniqueID = 100, name = "Goldweed", kind = "plant", skillLevel = 25 }
StockPiler.Account.items = accountItems
knowGen = knowGen + 1
matches = 0
local hitSpec = fingerprint(100)
eq(SM.FindGrowableTwinUid(hitSpec, { cacheOnly = true }), 100, "knowledge bump finds the plant twin")
local hitWalks = matches
check(hitWalks > 0, "knowledge bump walks again")
matches = 0
snap = snap + 1
eq(SM.FindGrowableTwinUid(hitSpec, { cacheOnly = true }), 100, "cached hit survives snap bump")
eq(matches, 0, "cached hit does not re-walk after snap bump")

----------------------------------------------------------------
-- 3) Full search still finds a bag-only twin and is preferred.
----------------------------------------------------------------
accountItems = {}
StockPiler.Account.items = accountItems
knowGen = knowGen + 1
SM._growTwinCacheOnly = nil
SM._growTwinCacheOnlyGen = nil
SM._growTwinCache = nil
SM._growTwinCacheSnap = nil
bagItems = {
    { uniqueID = 200, name = "Bag Goldweed", skillLevel = 25 },
}
local bagSpec = fingerprint(200)
-- Cache-only first: miss (no Account.items), stores 0 in knowledge cache.
eq(SM.FindGrowableTwinUid(bagSpec, { cacheOnly = true }), 0, "cache-only cannot see a bag-only twin")
-- Full search walks bags and finds it.
eq(SM.FindGrowableTwinUid(bagSpec), 200, "full search finds the bag twin")
-- Snap map now has the hit; cache-only prefers it without another knowledge walk.
matches = 0
eq(SM.FindGrowableTwinUid(bagSpec, { cacheOnly = true }), 200, "cache-only prefers the snap-keyed bag twin")
eq(matches, 0, "snap-keyed twin hit skips SearchGrowProducerUid")

----------------------------------------------------------------
-- 4) Cache-only positive hit is reused.
----------------------------------------------------------------
accountItems["300"] = { uniqueID = 300, name = "Cult Plant", kind = "plant", skillLevel = 25 }
StockPiler.Account.items = accountItems
bagItems = {}
knowGen = knowGen + 1
SM._growTwinCacheOnly = nil
SM._growTwinCacheOnlyGen = nil
SM._growTwinCache = nil
SM._growTwinCacheSnap = nil
local reuseSpec = fingerprint(300)
eq(SM.FindGrowableTwinUid(reuseSpec, { cacheOnly = true }), 300, "cache-only hit stores the plant")
matches = 0
eq(SM.FindGrowableTwinUid(reuseSpec, { cacheOnly = true }), 300, "second cache-only call reuses the hit")
eq(matches, 0, "second cache-only hit does not walk")

io.write(string.format("seedmap_twin_cache_only: %d checks, %d failures\n", checks, failures))
if failures > 0 then
    os.exit(1)
end
