-- Phase 1 leftover: restoring a plant window skips names that were never created.
-- Run: lua5.1 tests/release_117_phase1.lua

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

StockPiler = {
    Util = {
        NowSec = function() return 1 end,
        TryCall = function(_, fn, ...)
            return fn(...)
        end,
    },
}
load_module("Source/Adapters/CultivatorAdapter.lua")
local CA = StockPiler.CultivatorAdapter

local restored = {}
local showing = { Exists = true }
function DoesWindowExist(name)
    return name == "Exists"
end
function WindowGetShowing(name)
    if name ~= "Exists" then
        error("WindowGetShowing on a missing window")
    end
    return showing[name] == true
end
function WindowSetShowing(name, on)
    showing[name] = on == true
    if on == true then
        restored[#restored + 1] = name
    end
end
function AddCraftingItem()
    return true
end
WindowUtils = {
    Cascade = {
        Resolve = function()
            showing.Exists = false
        end,
    },
}

eq(CA.PlantSeed(1, 2, 3), true, "planting installs the cascade guard")
CA._keepOpenAfterPlant = {
    untilSec = 100,
    shown = { Missing = true, Exists = true },
}
local ok = pcall(WindowUtils.Cascade.Resolve)
check(ok == true, "a missing window does not error the restore")
eq(#restored, 1, "only a real window is shown again")
eq(restored[1], "Exists", "the window the cascade hid is restored")

if failures > 0 then
    io.stderr:write(string.format("%d/%d checks failed\n", failures, checks))
    os.exit(1)
end
print(string.format("release_117_phase1: %d checks passed", checks))
