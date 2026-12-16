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
local thresholdSets = 0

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
    thresholdSets = 0
    StockPiler.Perf = {
        Available = true,
        Enabled = false,
        FrameThresholdMs = 400,
        SetEnabled = function(on)
            toggles = toggles + 1
            StockPiler.Perf.Enabled = on == true
        end,
        Disable = function()
            toggles = toggles + 1
            StockPiler.Perf.Enabled = false
        end,
        GetFrameThreshold = function()
            return StockPiler.Perf.FrameThresholdMs
        end,
        SetFrameThreshold = function(ms)
            thresholdSets = thresholdSets + 1
            StockPiler.Perf.FrameThresholdMs = ms
            return ms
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
eq(thresholdSets, 0, "a fresh install does not rewrite the default threshold")
eq(StockPiler.Perf.FrameThresholdMs, 400, "the default threshold stays 400 ms")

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
eq(thresholdSets, 1, "a saved threshold below 250 ms is raised on load")
eq(StockPiler.Perf.FrameThresholdMs, 250, "the live threshold is 250 ms after load")
eq(LibPerf.Settings.scopes.stockpiler.thresholdMs, 250, "the saved threshold is stored as 250 ms")

-- Saved opt-out stays off. enabled=false is a real save, not a missing entry.
-- A stored threshold below 250 ms is still raised, without turning tracking on.
stub_boot()
StockPiler.Perf.Enabled = false
LibPerf.Settings.scopes.stockpiler.enabled = false
LibPerf.Settings.scopes.stockpiler.thresholdMs = 50
StockPiler.Initialize()
eq(toggles, 0, "a saved opt-out is not rewritten on reload")
eq(StockPiler.Perf.Enabled, false, "a saved enabled=false stays off")
eq(LibPerf.Settings.scopes.stockpiler.enabled, false, "the saved scope entry stays disabled")
eq(LibPerf.Settings.scopes.stockpiler.thresholdMs, 250, "an opt-out still stores the 250 ms floor")

-- Older LibPerf stored the scope on the flat key.
stub_boot()
StockPiler.Perf.Enabled = true
LibPerf = { Settings = { StockPiler = { enabled = true, threshold = 50 } } }
StockPiler.Initialize()
eq(toggles, 0, "an older flat settings key is left alone")
eq(StockPiler.Perf.Enabled, true, "a legacy saved opt-in survives reload")
eq(LibPerf.Settings.StockPiler.threshold, 250, "a legacy threshold below 250 ms is raised on load")

-- LibPerf is not installed. The in-addon shim defaults off and must not error.
stub_boot()
StockPiler.Perf.Available = false
StockPiler.Perf.Enabled = true
LibPerf = nil
local ok, err = pcall(StockPiler.Initialize)
eq(ok, true, "a missing LibPerf does not error (" .. tostring(err) .. ")")
eq(toggles, 1, "the in-addon shim is turned off when nothing is saved")
eq(StockPiler.Perf.Enabled, false, "performance tracking stays off without LibPerf")

-- A saved 250 ms or higher is left alone.
stub_boot()
StockPiler.Perf.Enabled = true
StockPiler.Perf.FrameThresholdMs = 250
LibPerf = {
    Settings = {
        scopes = {
            stockpiler = { enabled = true, thresholdMs = 250 },
        },
    },
}
StockPiler.Initialize()
eq(thresholdSets, 0, "a saved 250 ms threshold is not rewritten")
eq(LibPerf.Settings.scopes.stockpiler.thresholdMs, 250, "a saved 250 ms threshold stays 250")
StockPiler.Perf.FrameThresholdMs = 400
LibPerf.Settings.scopes.stockpiler.thresholdMs = 400
StockPiler.Initialize()
eq(thresholdSets, 0, "a saved threshold above 250 ms is not rewritten")
eq(LibPerf.Settings.scopes.stockpiler.thresholdMs, 400, "a saved 400 ms threshold stays 400")
eq(StockPiler.Perf.Enabled, true, "clamping the floor does not change enable")

-- /stp perf on raises a live threshold below 250 ms and says so.
local lines = {}
StockPiler.Util = {
    T = function(key, tokens)
        if type(tokens) == "table" and tokens.ms ~= nil then
            return tostring(key) .. ":" .. tostring(tokens.ms)
        end
        return tostring(key)
    end,
}
StockPiler.Debug = {
    Reply = function(msg)
        lines[#lines + 1] = tostring(msg)
    end,
}
StockPiler.Perf.FrameThresholdMs = 50
StockPiler.Perf.Enabled = false
StockPiler.OnSlash("perf on")
eq(StockPiler.Perf.Enabled, true, "/stp perf on enables tracking")
eq(StockPiler.Perf.FrameThresholdMs, 250, "/stp perf on raises a threshold below 250 ms")
eq(lines[#lines], "boot.perf.on_floor:250", "chat says the threshold was raised to 250 ms")

lines = {}
StockPiler.Perf.FrameThresholdMs = 250
StockPiler.OnSlash("perf on")
eq(StockPiler.Perf.FrameThresholdMs, 250, "/stp perf on leaves 250 ms unchanged")
eq(lines[#lines], "boot.perf.on", "a 250 ms threshold keeps the plain on message")

lines = {}
StockPiler.Perf.FrameThresholdMs = 400
StockPiler.OnSlash("perf on")
eq(StockPiler.Perf.FrameThresholdMs, 400, "/stp perf on leaves a higher threshold unchanged")
eq(lines[#lines], "boot.perf.on", "a threshold above 250 ms keeps the plain on message")

-- No threshold accessors: the on command still only enables tracking.
StockPiler.Perf.GetFrameThreshold = nil
StockPiler.Perf.SetFrameThreshold = nil
StockPiler.Perf.GetThreshold = nil
StockPiler.Perf.SetThreshold = nil
StockPiler.Perf.FrameThresholdMs = 400
StockPiler.Perf.Enabled = false
lines = {}
StockPiler.OnSlash("perf on")
eq(StockPiler.Perf.Enabled, true, "the default on path still enables tracking")
eq(StockPiler.Perf.FrameThresholdMs, 400, "the default on path does not invent a threshold")
eq(lines[#lines], "boot.perf.on", "the default on path keeps the plain on message")

-- An explicit /stp perf <ms> still applies that number.
StockPiler.Perf.SetFrameThreshold = function(ms)
    StockPiler.Perf.FrameThresholdMs = ms
    return ms
end
lines = {}
StockPiler.OnSlash("perf 80")
eq(StockPiler.Perf.FrameThresholdMs, 80, "/stp perf <ms> still sets the requested threshold")
eq(lines[#lines], "boot.perf.threshold:80", "/stp perf <ms> still confirms the requested value")
StockPiler.OnSlash("perf 250")
eq(StockPiler.Perf.FrameThresholdMs, 250, "/stp perf 250 sets 250 ms")
StockPiler.OnSlash("perf 400")
eq(StockPiler.Perf.FrameThresholdMs, 400, "/stp perf 400 sets 400 ms")

if failures > 0 then
    io.stderr:write(string.format("%d/%d checks failed\n", failures, checks))
    os.exit(1)
end
print(string.format("libperf_settings_114: %d checks passed", checks))
