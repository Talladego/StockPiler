-- Phase 4: boot subscriptions are cleared on shutdown, and CI stays out of the zip.
-- Run: lua5.1 tests/release_117_phase4.lua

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

local ci = read_file(".github/workflows/ci.yml")
check(string.find(ci, "pull_request", 1, true) ~= nil, "CI runs on pull requests")
check(string.find(ci, "lua5.1", 1, true) ~= nil, "CI runs the Lua 5.1 tests")
check(string.find(ci, "luac5.1 -p", 1, true) ~= nil, "CI checks Lua syntax")
check(string.find(ci, "tests/*.lua", 1, true) ~= nil, "CI runs every test file")
check(string.find(ci, "release-addon.yml", 1, true) == nil, "CI does not call the release workflow")
check(string.find(ci, "workflow_dispatch", 1, true) == nil, "CI is not a manual publish")

local pack = read_file("scripts/pack.ps1")
check(string.find(pack, ".github", 1, true) == nil, "the release zip pack does not copy CI files")
check(string.find(pack, "tests", 1, true) == nil, "the release zip pack does not copy tests")

local unsubscribed = {}
local nextToken = 0
StockPiler = {
    Version = "1.1.7",
    T = function(key) return tostring(key) end,
    Util = { T = function(key) return tostring(key) end },
    Settings = {},
    Persistence = {
        EnsureSettings = function() return {} end,
        EnsureAccount = function() end,
    },
    Events = {
        TRADE_SKILLS_CHANGED = "trade",
        CRAFT_CHAT = "craft",
        SESSION_SETTLED = "settled",
        VENDOR_UPDATED = "vendor",
    },
    EventBus = {
        Subscribe = function()
            nextToken = nextToken + 1
            return nextToken
        end,
        Unsubscribe = function(token)
            unsubscribed[#unsubscribed + 1] = token
        end,
    },
    Ui = {
        OnTradeSkillsChanged = function() end,
        OnSessionSettled = function() end,
    },
    Grow = {
        OnTradeSkillsChanged = function() end,
        OnCraftChat = function() end,
    },
    Scheduler = {
        OnTradeSkillsChanged = function() end,
    },
    Planner = { OnTradeSkillsChanged = function() end },
    SeedMap = { OnCraftChat = function() end },
    BrewLearn = { OnCraftChat = function() end },
    Brew = { OnCraftChat = function() end },
    Buy = { OnStoreUpdated = function() end },
    Debug = { Print = function() end },
}
StockPilerWindow = { OnSessionSettled = function() end }
load_module("Source/Bootstrap.lua")
StockPiler.Initialize()
eq(type(StockPiler._bootBusTokens), "table", "init keeps the boot subscriptions")
eq(#StockPiler._bootBusTokens, 11, "every boot subscription is tracked")
StockPiler.Shutdown()
eq(#unsubscribed, 11, "shutdown unsubscribes every boot subscription")
eq(StockPiler._bootBusTokens, nil, "shutdown drops the boot token list")

if failures > 0 then
    io.stderr:write(string.format("%d/%d checks failed\n", failures, checks))
    os.exit(1)
end
print(string.format("release_117_phase4: %d checks passed", checks))
