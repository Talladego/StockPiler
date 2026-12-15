-- #114: boot must honor LibPerf.Settings.scopes.stockpiler.
-- A fresh install (no saved scope) defaults off. A saved opt-in or
-- opt-out survives reload. A missing LibPerf does not error.
-- Run: lua5.1 tests/libperf_settings_114.lua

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

local function eq(got, expect, msg)
    checks = checks + 1
    if got ~= expect then
        failures = failures + 1
        io.stderr:write(string.format(
            "FAIL %s (got %s, expected %s)\n",
            msg, tostring(got), tostring(expect)))
    end
end

StockPiler = StockPiler or {}
load_module("Source/Bootstrap.lua")

local toggles = 0

local function stub_boot()
    StockPiler.Persistence = {
        EnsureSettings = function()
            StockPiler.Settings = StockPiler.Settings or {}
            return StockPiler.Settings
        end,
        EnsureAccount = function()
            return {}
        end,
        StripUnexpectedAccountKeys = function() end,
    }
    StockPiler.Settings = {}
    StockPiler.Locale = nil
    StockPiler.Knowledge = nil
    StockPiler.Watch = nil
    StockPiler.Scheduler = nil
    StockPiler.Orchestrator = nil
    StockPiler.Macro = nil
    StockPiler.CraftButton = nil
    StockPiler.WarBoardBridge = nil
    StockPiler.RecipeTooltip = nil
    StockPiler.EngineEventBridge = nil
    StockPiler.EventBus = nil
    StockPiler.CraftChatAdapter = nil
    StockPiler.VendorAdapter = nil
    toggles = 0
    StockPiler.Perf = {
        Available = true,
        Enabled = false,
        SetEnabled = function(on)
            toggles = toggles + 1
            StockPiler.Perf.Enabled = on == true
        end,
        Disable = function()
            toggles = toggles + 1
            StockPiler.Perf.Enabled = false
        end,
    }
end

-- Fresh install: LibPerf is present, but no scope has been saved.
stub_boot()
StockPiler.Perf.Enabled = true
LibPerf = { Settings = { scopes = {} } }
StockPiler.Initialize()
eq(toggles, 1, "a fresh install calls SetEnabled once")
eq(StockPiler.Perf.Enabled, false, "a fresh install defaults performance tracking off")

-- Saved opt-in survives reload. The live scope is already restored on.
stub_boot()
StockPiler.Perf.Enabled = true
LibPerf = {
    Settings = {
        scopes = {
            stockpiler = { enabled = true, thresholdMs = 50, excessMode = false },
        },
    },
}
StockPiler.Initialize()
eq(toggles, 0, "a saved opt-in is not rewritten on reload")
eq(StockPiler.Perf.Enabled, true, "a saved enabled=true survives reload")
eq(LibPerf.Settings.scopes.stockpiler.enabled, true, "the saved scope entry stays enabled")
eq(LibPerf.Settings.scopes.stockpiler.thresholdMs, 50, "the saved threshold is not touched")

-- Saved opt-out stays off. enabled=false is a real save, not a missing entry.
stub_boot()
StockPiler.Perf.Enabled = false
LibPerf.Settings.scopes.stockpiler.enabled = false
StockPiler.Initialize()
eq(toggles, 0, "a saved opt-out is not rewritten on reload")
eq(StockPiler.Perf.Enabled, false, "a saved enabled=false stays off")
eq(LibPerf.Settings.scopes.stockpiler.enabled, false, "the saved scope entry stays disabled")

-- Older LibPerf stored the scope on the flat key.
stub_boot()
StockPiler.Perf.Enabled = true
LibPerf = { Settings = { StockPiler = { enabled = true, threshold = 50 } } }
StockPiler.Initialize()
eq(toggles, 0, "an older flat settings key is left alone")
eq(StockPiler.Perf.Enabled, true, "a legacy saved opt-in survives reload")

-- LibPerf is not installed. The in-addon shim defaults off and must not error.
stub_boot()
StockPiler.Perf.Available = false
StockPiler.Perf.Enabled = true
LibPerf = nil
local ok, err = pcall(StockPiler.Initialize)
eq(ok, true, "a missing LibPerf does not error (" .. tostring(err) .. ")")
eq(toggles, 1, "the in-addon shim is turned off when nothing is saved")
eq(StockPiler.Perf.Enabled, false, "performance tracking stays off without LibPerf")

if failures > 0 then
    io.stderr:write(string.format("%d/%d checks failed\n", failures, checks))
    os.exit(1)
end
print(string.format("libperf_settings_114: %d checks passed", checks))
