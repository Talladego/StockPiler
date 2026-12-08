-- Phase 6: manifest check, warn-only boundaries, and view-module pins.
-- Run: lua5.1 tests/release_117_phase6.lua

local H = assert(loadfile("tests/helpers/harness.lua"))()
local check, eq, finish = H.suite("release_117_phase6")

function towstring(s)
    return tostring(s)
end
function WStringToString(s)
    return tostring(s)
end

local ci = H.read(".github/workflows/ci.yml")
check(ci:find("python3 scripts/verify-manifest.py", 1, true) ~= nil, "CI checks the manifest")
check(ci:find("python3 scripts/ror-response.py self-test", 1, true) ~= nil, "CI runs the release-response self-test")
check(ci:find("release-addon.yml", 1, true) == nil, "CI does not call the release workflow")
check(ci:find("workflow_dispatch", 1, true) == nil, "CI is not a manual publish")

local pack = H.read("scripts/pack.ps1")
check(pack:find("Copy-Item", 1, true) ~= nil, "the pack script still copies the addon")
check(pack:find("Source", 1, true) ~= nil, "the pack script still copies Source")
check(pack:find("verify-manifest", 1, true) == nil, "the pack script does not mention the manifest checker")
check(H.read("scripts/verify-manifest.py"):find("EventHandler", 1, true) ~= nil, "the manifest checker looks at event handlers")

local manifest = io.popen("python3 scripts/verify-manifest.py 2>&1")
local manifestOut = manifest:read("*a") or ""
local manifestOk = manifest:close()
check(manifestOk == true or manifestOk == 0, "the manifest checker passes")
check(manifestOut:find("verify-manifest:", 1, true) ~= nil, "the manifest checker reports a summary")

local selfTest = io.popen("python3 scripts/ror-response.py self-test 2>&1")
local selfOut = selfTest:read("*a") or ""
local selfOk = selfTest:close()
check(selfOk == true or selfOk == 0, "the release-response self-test passes")
check(selfOut:find("self-test ok", 1, true) ~= nil, "the release-response self-test says ok")

local boundary = io.popen("lua5.1 tests/domain_boundary.lua 2>&1")
local boundaryOut = boundary:read("*a") or ""
local boundaryOk = boundary:close()
check(boundaryOk == true or boundaryOk == 0, "domain checks still pass")
check(boundaryOut:find("domain_boundary scan:", 1, true) ~= nil, "domain scan reports warnings without failing")

----------------------------------------------------------------
-- Harvest footer tries the child window before the parent.
----------------------------------------------------------------

local actions = {}
function DoesWindowExist(name)
    return name == "StockPilerWindowHarvest"
        or name == "StockPilerWindowHarvestAction"
end
function WindowSetGameActionData()
    return true
end
function WindowGameAction(name)
    actions[#actions + 1] = name
    return name == "StockPilerWindowHarvestAction"
end
StockPiler = {
    Util = {
        T = function(k) return tostring(k) end,
        TryCall = function(_, fn, ...) return fn(...) end,
    },
    Grow = {
        IsHarvestActionBound = function() return false end,
        SetHarvestActionBound = function() end,
    },
}
H.load_module("Source/View/HarvestChrome.lua")
eq(StockPiler.HarvestChrome.FireFooterHarvestAction(), true, "the harvest footer fires")
eq(actions[1], "StockPilerWindowHarvestAction", "the harvest child is tried first")

----------------------------------------------------------------
-- Brew chrome stays quiet while brew UI is suppressed.
----------------------------------------------------------------

local footer = 0
StockPiler.Brew = { _suppressBrewUi = true, InvalidateCanBrewCache = function() end }
StockPiler.EventBus = {
    FireFooterDirty = function() footer = footer + 1 end,
    FireBrewSessionChanged = function() footer = footer + 1 end,
}
H.load_module("Source/View/BrewChrome.lua")
StockPiler.BrewChrome.RefreshBrewUi()
eq(footer, 0, "a suppressed brew refresh does not dirty the footer")
StockPiler.Brew._suppressBrewUi = false
StockPiler.BrewChrome.RefreshBrewUi()
eq(footer, 2, "a brew refresh dirties the footer and the session")

----------------------------------------------------------------
-- Brew row tip uses the current session key match.
----------------------------------------------------------------

local tipText = nil
Tooltips = {
    ANCHOR_WINDOW_TOP = 1,
    CreateTextOnlyTooltip = function(_, text) tipText = text end,
    AnchorTooltip = function() end,
}
StockPiler.Util = { T = function(key, tokens)
    if type(tokens) == "table" and tokens.name ~= nil then
        return tostring(key) .. ":" .. tostring(tokens.name)
    end
    return tostring(key)
end }
StockPiler.Brew = {
    GetSession = function()
        return { phase = "loaded", potionRecipeKey = "rk" }
    end,
    RowCraftableGreen = function() return false end,
}
StockPiler.ViewList = {}
H.load_module("Source/View/BrewTooltip.lua")
StockPiler.BrewTooltip.ShowRow("row", { name = "Heal", potionRecipeKey = "rk", craftable = 0 }, 1)
eq(tipText, "watch.tip_brew:Heal", "a loaded session names the matching row")
tipText = nil
StockPiler.BrewTooltip.ShowRow("row", { name = "Heal", potionRecipeKey = "other", craftable = 0 }, 1)
eq(tipText, "brew.nothing_craftable", "a different row stays idle")

----------------------------------------------------------------
-- Harvest tip names a ready plot.
----------------------------------------------------------------

local shown = nil
StockPiler.ViewList.LiveTipShow = function(_, build)
    shown = build()
end
StockPiler.Grow = {
    GetReadyHarvestPlots = function() return { {}, {} } end,
    CanHarvestNow = function() return true end,
}
H.load_module("Source/View/HarvestTooltip.lua")
StockPiler.HarvestTooltip.Show("win", 1)
eq(shown, "grow.harvest_ready", "a ready harvest tip uses the ready line")

----------------------------------------------------------------
-- Craft tip time row for a grown plot.
----------------------------------------------------------------

H.load_module("Source/View/CraftTooltip.lua")
StockPiler.CraftTooltip.Show("", 1)
eq(StockPiler.CraftTooltip._liveWindow, nil, "an empty craft tip target does not open")
StockPiler.CraftTooltip._liveWindow = "win"
StockPiler.CraftTooltip.ClearLive()
eq(StockPiler.CraftTooltip._liveWindow, nil, "clearing the craft tip drops the live window")

----------------------------------------------------------------
-- WarBoard click toggles the window and does nothing without WarBoard.
----------------------------------------------------------------

local toggles = 0
StockPiler.Ui = { ToggleWindow = function() toggles = toggles + 1 end }
StockPiler.T = function(k) return tostring(k) end
H.load_module("Source/View/WarBoardBridge.lua")
StockPiler.WarBoardBridge.OnClick()
eq(toggles, 1, "the warboard chip toggles the window")
eq(StockPiler.WarBoardBridge.Initialize(), false, "the chip stays unloaded without WarBoard")

finish()
