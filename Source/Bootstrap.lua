----------------------------------------------------------------
-- StockPiler Bootstrap -- init, shutdown, slash commands
----------------------------------------------------------------

StockPiler = StockPiler or {}
StockPiler.Version = L"1.1.8"

local function T(key, tokens)
    return StockPiler.Util.T(key, tokens)
end

local function EmitLog(msg)
    if StockPiler.Debug and StockPiler.Debug.LogAlways then
        StockPiler.Debug.LogAlways(msg)
    end
end

local function Print(msg)
    if StockPiler.Debug and StockPiler.Debug.Reply then
        StockPiler.Debug.Reply(msg)
    elseif StockPiler.Debug and StockPiler.Debug.Print then
        StockPiler.Debug.Print(msg, "user")
    end
end

local function OnOff(on)
    return on and T("boot.on") or T("boot.off")
end

local function SetDebugEnabled(on)
    local s = StockPiler.Persistence.EnsureSettings()
    s.debugEnabled = on == true
    StockPiler.Debug.Enabled = s.debugEnabled
    EmitLog("settings| debug=" .. (StockPiler.Debug.Enabled and "ON" or "OFF"))
    Print(T("boot.debug", { state = OnOff(StockPiler.Debug.Enabled) }))
end

local function ChatModeLabel(mode)
    if mode == "quiet" then
        return T("boot.chat_quiet")
    end
    if mode == "off" then
        return T("boot.chat_off")
    end
    return T("boot.chat_on")
end

local function SetChatMode(mode)
    local Dbg = StockPiler.Debug
    local normalized = "on"
    if Dbg and Dbg.NormalizeChatMode then
        normalized = Dbg.NormalizeChatMode(mode)
    end
    local s = StockPiler.Persistence.EnsureSettings()
    s.chatMode = normalized
    if Dbg then
        Dbg.ChatMode = normalized
    end
    EmitLog("settings| chat=" .. normalized)
    local msg = T("boot.chat", { state = ChatModeLabel(normalized) })
    if Dbg and Dbg.Print then
        Dbg.Print(msg, "force")
    end
end

local function SetEventTrace(on)
    local s = StockPiler.Persistence.EnsureSettings()
    s.eventTrace = on == true
    StockPiler.Debug.EventTrace = s.eventTrace
    Print(T("boot.event_trace", { state = OnOff(s.eventTrace) }))
end

local function PrintHelp()
    Print(T("boot.help.header"))
    Print(T("boot.help.open"))
    Print(T("boot.help.help"))
    Print(T("boot.help.chat"))
    Print(T("boot.help.button"))
    Print(T("boot.help.button_timer"))
    Print(T("boot.help.button_reset"))
    Print(T("boot.help.link"))
    Print(T("boot.help.apply"))
end

--- Settings only (prefs / watches / toggles). Leaves learned Account data alone.
local function ResetAllSettings()
    local P = StockPiler.Persistence
    if not (P and P.ResetSettingsToDefaults) then
        return
    end
    P.ResetSettingsToDefaults()
    local s = P.EnsureSettings and P.EnsureSettings() or StockPiler.Settings
    if StockPiler.Debug then
        StockPiler.Debug.Enabled = type(s) == "table" and s.debugEnabled == true
        StockPiler.Debug.EventTrace = type(s) == "table" and s.eventTrace == true
        StockPiler.Debug.ChatMode = (type(s) == "table" and s.chatMode) or "on"
    end
    local Macro = StockPiler.Macro
    if Macro and Macro.SetCraftMacroEnabled then
        local on = type(s) ~= "table" or s.craftMacroEnabled ~= false
        Macro.SetCraftMacroEnabled(on)
    end
    local CraftButton = StockPiler.CraftButton
    if CraftButton and CraftButton.ResetToDefaults then
        CraftButton.ResetToDefaults()
    end
    -- Same sync as Watch toggles: bump gen, clear plant queue, rebuild plan.
    if StockPilerTabWatch and StockPilerTabWatch.AfterWatchSettingsChanged then
        pcall(StockPilerTabWatch.AfterWatchSettingsChanged)
    else
        if StockPiler.Watch and StockPiler.Watch.BumpGen then
            pcall(StockPiler.Watch.BumpGen)
        end
        if StockPiler.PlanSnapshot and StockPiler.PlanSnapshot.Invalidate then
            pcall(StockPiler.PlanSnapshot.Invalidate)
        end
        if StockPiler.Grow and StockPiler.Grow.InvalidatePlantQueue then
            pcall(StockPiler.Grow.InvalidatePlantQueue, { reason = "settings-reset" })
        end
        local Sch = StockPiler.Scheduler
        if Sch and Sch.EnqueuePlanRebuild then
            pcall(Sch.EnqueuePlanRebuild, { urgent = true })
        end
        if StockPiler.Ui and StockPiler.Ui.MarkWatchUiDirty then
            pcall(StockPiler.Ui.MarkWatchUiDirty)
        end
    end
    if StockPiler.Ui and StockPiler.Ui.RequestFooterRefresh then
        pcall(StockPiler.Ui.RequestFooterRefresh)
    end
    if StockPilerTabWatch then
        StockPilerTabWatch._skillGatesKey = nil
        if StockPilerTabWatch.RefreshHudButtonUi then
            pcall(StockPilerTabWatch.RefreshHudButtonUi)
        elseif StockPilerTabWatch.RefreshSkillGates then
            pcall(StockPilerTabWatch.RefreshSkillGates)
        end
    end
    Print(T("boot.settings_reset"))
end

local function SetCraftButtonScale(raw)
    local CraftButton = StockPiler.CraftButton
    if not CraftButton or not CraftButton.SetScale then
        return
    end
    local function scaleToken(n)
        return towstring(string.format("%.2f", tonumber(n) or 1.0))
    end
    if raw == nil or raw == "" then
        local scale = CraftButton.GetScale and CraftButton.GetScale() or 1.0
        Print(T("boot.button", { scale = scaleToken(scale) }))
        Print(T("boot.button_usage"))
        return
    end
    local text = tostring(raw)
    local asPercent = string.find(text, "%", 1, true) ~= nil
    text = string.gsub(text, "%%", "")
    local ok, scale, clamped = CraftButton.SetScale(text, asPercent)
    if ok and clamped then
        Print(T("boot.button_clamped", { scale = scaleToken(scale) }))
    elseif ok then
        Print(T("boot.button", { scale = scaleToken(scale) }))
    else
        Print(T("boot.button_usage"))
    end
end

local function DumpMem(emit)
    emit = emit or EmitLog
    local function count(t)
        if StockPiler.Debug and StockPiler.Debug.SafeKeyCount then
            return StockPiler.Debug.SafeKeyCount(t, 0, {})
        end
        if type(t) ~= "table" then
            return 0
        end
        local n = 0
        for _ in pairs(t) do
            n = n + 1
        end
        return n
    end
    emit("mem| StockPiler top keys=" .. tostring(count(StockPiler)))
    if type(StockPiler.Account) == "table" then
        emit("mem| Account keys=" .. tostring(count(StockPiler.Account)))
        local tables = StockPiler.Persistence and StockPiler.Persistence.ACCOUNT_TABLES
            or { "items", "grows", "refines", "recipes", "potions", "skillUpRates" }
        for _, name in ipairs(tables) do
            emit("mem| Account." .. name .. "=" .. tostring(count(StockPiler.Account[name])))
        end
    end
    do
        local vi = StockPiler.Knowledge and StockPiler.Knowledge.VendorItems
            and StockPiler.Knowledge.VendorItems()
        emit("mem| session.vendorItems=" .. tostring(count(vi)))
    end
    if type(StockPiler.Settings) == "table" then
        emit("mem| Settings keys=" .. tostring(count(StockPiler.Settings)))
        emit("mem| Settings.characters=" .. tostring(count(StockPiler.Settings.characters)))
    end
end

local function DumpAudit(emit, applyFix)
    emit = emit or EmitLog
    local unexpected = {}
    if StockPiler.Persistence and StockPiler.Persistence.AuditAccountKeys then
        unexpected = StockPiler.Persistence.AuditAccountKeys() or {}
    end
    emit("audit| unexpected Account keys=" .. tostring(#unexpected))
    for i = 1, #unexpected do
        emit("audit|  " .. tostring(unexpected[i]))
    end
    -- Report-only unless the caller passes fix. ValidateAndRepair merges and
    -- deletes; a diagnostic dump must not do that (KNW-20). Load-time repair
    -- still runs from Knowledge.MigrateFingerprints.
    if applyFix == true then
        if StockPiler.Knowledge and StockPiler.Knowledge.ValidateAndRepairSavedData then
            local r = StockPiler.Knowledge.ValidateAndRepairSavedData() or {}
            emit(string.format(
                "audit| repair itemsStamped=%s recipesRemapped=%s merged=%s dropped=%s potionsDropped=%s watchesDropped=%s scrubbed=%s",
                tostring(r.itemsStamped),
                tostring(r.recipesRemapped),
                tostring(r.recipesMerged),
                tostring(r.recipesDropped),
                tostring(r.potionsDropped),
                tostring(r.watchesDropped),
                tostring(r.scrubbed)
            ))
        end
    else
        emit("audit| report-only (use /stp audit fix to apply repair)")
    end
    -- Session-only quarantine counts (#28 L3); nothing is restored from here.
    local RS = StockPiler.RecipeSpec
    local q = RS and RS._repairQuarantine
    if type(q) == "table" then
        local function countKeys(t)
            if type(t) ~= "table" then
                return 0
            end
            local n = 0
            for _ in pairs(t) do
                n = n + 1
            end
            return n
        end
        emit(string.format(
            "audit| quarantine recipes=%s potions=%s watches=%s (session RecipeSpec._repairQuarantine)",
            tostring(countKeys(q.recipes)),
            tostring(countKeys(q.potions)),
            tostring(countKeys(q.watches))
        ))
    else
        emit("audit| quarantine empty (no RecipeSpec._repairQuarantine this session)")
    end
end

--- One-shot dump of every plan / bag / diagnostic into uilog (/stp dumpall).
local function DumpAll()
    local emit = function(msg)
        EmitLog(msg)
    end
    local function section(name)
        emit("--- dumpall: " .. tostring(name) .. " ---")
    end

    emit("=== dumpall begin v" .. tostring(StockPiler.Version) .. " ===")

    section("state")
    if StockPiler.Orchestrator and StockPiler.Orchestrator.DumpState then
        StockPiler.Orchestrator.DumpState(emit)
    end

    section("bags")
    if StockPiler.BagAdapter and StockPiler.BagAdapter.Dump then
        StockPiler.BagAdapter.Dump(emit, { force = true })
    elseif StockPiler.Inventory and StockPiler.Inventory.RefreshAllIfNeeded then
        StockPiler.Inventory.RefreshAllIfNeeded({ force = true })
        emit("bags| refresh forced (BagAdapter.Dump unavailable)")
    end

    section("plan")
    if StockPiler.Planner and StockPiler.Planner.Dump then
        StockPiler.Planner.Dump(emit)
    end

    section("watchplan")
    if StockPiler.Planner and StockPiler.Planner.DumpWatchPlan then
        StockPiler.Planner.DumpWatchPlan(emit)
    end

    section("growplan")
    if StockPiler.Planner and StockPiler.Planner.DumpGrowPlan then
        StockPiler.Planner.DumpGrowPlan(emit)
    elseif StockPiler.Grow and StockPiler.Grow.DumpGrowPlan then
        StockPiler.Grow.DumpGrowPlan(emit)
    end

    section("brewplan")
    if StockPiler.Planner and StockPiler.Planner.DumpBrewPlan then
        StockPiler.Planner.DumpBrewPlan(emit)
    elseif StockPiler.Brew and StockPiler.Brew.DumpPlan then
        StockPiler.Brew.DumpPlan(emit)
    end

    section("buyplan")
    if StockPiler.Buy and StockPiler.Buy.DumpBuyPlan then
        StockPiler.Buy.DumpBuyPlan({ force = true })
    end

    section("skillplan")
    if StockPiler.SkillUp and StockPiler.SkillUp.DumpSkillPlan then
        StockPiler.SkillUp.DumpSkillPlan(emit)
    else
        emit("skillplan| dump unavailable")
    end

    section("families")
    if StockPiler.SeedMap and StockPiler.SeedMap.DumpFamilies then
        StockPiler.SeedMap.DumpFamilies(emit)
    else
        emit("families| dump unavailable")
    end

    section("upgradeplan")
    if StockPiler.UpgradeSeed and StockPiler.UpgradeSeed.Dump then
        StockPiler.UpgradeSeed.Dump(emit)
    else
        emit("upgradeplan| dump unavailable")
    end

    section("stats")
    if StockPiler.SeedMap and StockPiler.SeedMap.DumpCraftCycleStats then
        StockPiler.SeedMap.DumpCraftCycleStats(emit)
    else
        emit("stats| craft-cycle dump unavailable")
    end

    section("mem")
    DumpMem(emit)

    section("audit")
    DumpAudit(emit)

    section("events")
    if StockPiler.Debug and StockPiler.Debug.DumpEventRing then
        StockPiler.Debug.DumpEventRing(emit)
    end

    emit("=== dumpall end ===")
    Print(T("boot.dumpall_dumped"))
end

-- RoR idle frames are often about 140-155 ms. Keep hitch captures at or
-- above this floor so those frames are not logged as spikes.
local PERF_FLOOR_MS = 250

local function PerfThresholdSetter(perf)
    if type(perf) ~= "table" then
        return nil
    end
    local set = perf.SetFrameThreshold or perf.SetThreshold
    if type(set) ~= "function" then
        return nil
    end
    return set
end

local function PerfThresholdGetter(perf)
    if type(perf) ~= "table" then
        return nil
    end
    local get = perf.GetFrameThreshold or perf.GetThreshold
    if type(get) ~= "function" then
        return nil
    end
    return get
end

-- Returns the effective milliseconds, and whether the live value was raised.
local function RaiseLivePerfFloor(perf)
    local get = PerfThresholdGetter(perf)
    local set = PerfThresholdSetter(perf)
    if get == nil or set == nil then
        return nil, false
    end
    local thr = tonumber(get()) or 0
    if thr >= PERF_FLOOR_MS then
        return thr, false
    end
    local applied = tonumber(set(PERF_FLOOR_MS)) or PERF_FLOOR_MS
    return applied, true
end

local function StoredThresholdKey(saved)
    if type(saved) ~= "table" then
        return nil
    end
    if saved.thresholdMs ~= nil then
        return "thresholdMs"
    end
    if saved.threshold ~= nil then
        return "threshold"
    end
    return nil
end

-- A persisted value below the floor is raised once on load. Enable is untouched.
local function ClampStoredPerfThreshold(perf, saved)
    local key = StoredThresholdKey(saved)
    if key == nil then
        return
    end
    local thr = tonumber(saved[key])
    if thr == nil or thr >= PERF_FLOOR_MS then
        return
    end
    local set = PerfThresholdSetter(perf)
    if set ~= nil then
        set(PERF_FLOOR_MS)
    end
    saved[key] = PERF_FLOOR_MS
end

function StockPiler.OnSlash(input)
    local text = ""
    if input ~= nil then
        text = tostring(input)
    end
    text = string.gsub(text, "^%s+", "")
    text = string.gsub(text, "%s+$", "")
    local lower = string.lower(text)

    if lower == "" then
        if StockPiler.Ui and StockPiler.Ui.ToggleWindow then
            StockPiler.Ui.ToggleWindow()
        end
        return
    end
    -- Exact commands share one table. Argument forms use slashArgs below.
    local slashExact = {
        help = function()
            PrintHelp()
        end,
        reset = function()
            ResetAllSettings()
        end,
        dumpall = function()
            DumpAll()
        end,
        plan = function()
            if StockPiler.Planner and StockPiler.Planner.Dump then
                StockPiler.Planner.Dump(function(msg) EmitLog(msg) end)
                Print(T("boot.plan_dumped"))
            end
        end,
        mem = function()
            DumpMem(function(msg) EmitLog(msg) end)
            Print(T("boot.mem_dumped"))
        end,
        debug = function()
            local s = StockPiler.Persistence.EnsureSettings()
            Print(T("boot.debug", { state = OnOff(s.debugEnabled == true) }))
        end,
        ["debug on"] = function()
            SetDebugEnabled(true)
        end,
        ["debug off"] = function()
            SetDebugEnabled(false)
        end,
        chat = function()
            local s = StockPiler.Persistence.EnsureSettings()
            SetChatMode(s.chatMode or "on")
        end,
        ["chat on"] = function()
            SetChatMode("on")
        end,
        ["chat quiet"] = function()
            SetChatMode("quiet")
        end,
        ["chat off"] = function()
            SetChatMode("off")
        end,
        button = function()
            SetCraftButtonScale(nil)
        end,
        ["button reset"] = function()
            local CraftButton = StockPiler.CraftButton
            if CraftButton and CraftButton.ResetToDefaults then
                CraftButton.ResetToDefaults()
                Print(T("boot.button_reset"))
            end
        end,
        ["button timer"] = function()
            local CraftButton = StockPiler.CraftButton
            if CraftButton and CraftButton.ToggleShowTimer then
                local on = CraftButton.ToggleShowTimer()
                Print(T("boot.button_timer", {
                    state = on and T("boot.button_timer_on") or T("boot.button_timer_off"),
                }))
            end
        end,
        watchplan = function()
            if StockPiler.Planner and StockPiler.Planner.DumpWatchPlan then
                StockPiler.Planner.DumpWatchPlan(function(msg) EmitLog(msg) end)
                Print(T("boot.watchplan_dumped"))
            end
        end,
        state = function()
            if StockPiler.Orchestrator and StockPiler.Orchestrator.DumpState then
                StockPiler.Orchestrator.DumpState(function(msg) EmitLog(msg) end)
                Print(T("boot.state_dumped"))
            end
        end,
        growplan = function()
            if StockPiler.Planner and StockPiler.Planner.DumpGrowPlan then
                StockPiler.Planner.DumpGrowPlan(function(msg) EmitLog(msg) end)
                Print(T("boot.growplan_dumped"))
            elseif StockPiler.Grow and StockPiler.Grow.DumpGrowPlan then
                StockPiler.Grow.DumpGrowPlan(function(msg) EmitLog(msg) end)
                Print(T("boot.growplan_dumped"))
            end
        end,
        brewplan = function()
            if StockPiler.Planner and StockPiler.Planner.DumpBrewPlan then
                StockPiler.Planner.DumpBrewPlan(function(msg) EmitLog(msg) end)
                Print(T("boot.brewplan_dumped"))
            elseif StockPiler.Brew and StockPiler.Brew.DumpPlan then
                StockPiler.Brew.DumpPlan(function(msg) EmitLog(msg) end)
                Print(T("boot.brewplan_dumped"))
            end
        end,
        buyplan = function()
            if StockPiler.Buy and StockPiler.Buy.DumpBuyPlan then
                StockPiler.Buy.DumpBuyPlan({ force = true })
                Print(T("boot.buyplan_dumped"))
            end
        end,
        skillplan = function()
            local SkillUp = StockPiler.SkillUp
            if SkillUp and SkillUp.DumpSkillPlan then
                SkillUp.DumpSkillPlan(function(msg) EmitLog(msg) end)
                Print(T("boot.skillplan_dumped"))
            else
                EmitLog("skillplan| dump unavailable")
                Print(T("boot.skillplan_dumped"))
            end
        end,
        families = function()
            local SM = StockPiler.SeedMap
            if SM and SM.DumpFamilies then
                SM.DumpFamilies(function(msg) EmitLog(msg) end)
                Print(T("boot.families_dumped"))
            else
                EmitLog("families| dump unavailable")
                Print(T("boot.families_dumped"))
            end
        end,
        upgradeplan = function()
            local US = StockPiler.UpgradeSeed
            if US and US.Dump then
                US.Dump(function(msg) EmitLog(msg) end)
                Print(T("boot.upgrade_dumped"))
            else
                EmitLog("upgradeplan| dump unavailable")
                Print(T("boot.upgrade_dumped"))
            end
        end,
        stats = function()
            if StockPiler.SeedMap and StockPiler.SeedMap.DumpCraftCycleStats then
                StockPiler.SeedMap.DumpCraftCycleStats(function(msg) EmitLog(msg) end)
                Print(T("boot.stats_dumped"))
            else
                EmitLog("stats| craft-cycle dump unavailable")
                Print(T("boot.stats_dumped"))
            end
        end,
        ["stats clear"] = function()
            local SkillUp = StockPiler.SkillUp
            if SkillUp and SkillUp.ClearRates and SkillUp.ClearRates() then
                EmitLog("stats| skill-up rates cleared")
                Print(T("boot.stats_cleared"))
            else
                EmitLog("stats| clear unavailable")
                Print(T("boot.unknown_cmd"))
            end
        end,
        bags = function()
            if StockPiler.BagAdapter and StockPiler.BagAdapter.Dump then
                StockPiler.BagAdapter.Dump(function(msg) EmitLog(msg) end, { force = false })
                Print(T("boot.bags_dumped"))
            elseif StockPiler.Inventory and StockPiler.Inventory.RefreshAllIfNeeded then
                StockPiler.Inventory.RefreshAllIfNeeded({ force = true })
                Print(T("boot.bags_dumped"))
            end
        end,
        ["bags force"] = function()
            if StockPiler.BagAdapter and StockPiler.BagAdapter.Dump then
                StockPiler.BagAdapter.Dump(function(msg) EmitLog(msg) end, { force = true })
                Print(T("boot.bags_dumped"))
            elseif StockPiler.Inventory and StockPiler.Inventory.RefreshAllIfNeeded then
                StockPiler.Inventory.RefreshAllIfNeeded({ force = true })
                Print(T("boot.bags_dumped"))
            end
        end,
        ["events on"] = function()
            SetEventTrace(true)
        end,
        ["events off"] = function()
            SetEventTrace(false)
        end,
        ["events dump"] = function()
            if StockPiler.Debug and StockPiler.Debug.DumpEventRing then
                StockPiler.Debug.DumpEventRing(function(msg) EmitLog(msg) end)
                Print(T("boot.events_dumped"))
            end
        end,
        events = function()
            local s = StockPiler.Persistence.EnsureSettings()
            Print(T("boot.event_trace", { state = OnOff(s.eventTrace == true) }))
        end,
        audit = function()
            DumpAudit(function(msg) EmitLog(msg) end, false)
            Print(T("boot.audit_dumped"))
        end,
        ["audit fix"] = function()
            DumpAudit(function(msg) EmitLog(msg) end, true)
            Print(T("boot.audit_dumped"))
        end,
        ["perf on"] = function()
            local perf = StockPiler.Perf
            -- RoR idle floor is often about 140-155 ms; keep captures above that noise.
            local applied, raised = RaiseLivePerfFloor(perf)
            if perf and perf.SetEnabled then
                perf.SetEnabled(true)
            elseif perf and perf.Enable then
                perf.Enable()
            end
            if raised then
                Print(T("boot.perf.on_floor", {
                    ms = tostring(applied or PERF_FLOOR_MS),
                }))
            else
                Print(T("boot.perf.on"))
            end
        end,
        ["perf off"] = function()
            local perf = StockPiler.Perf
            if perf and perf.SetEnabled then
                perf.SetEnabled(false)
            elseif perf and perf.Disable then
                perf.Disable()
            end
            Print(T("boot.perf.off"))
        end,
        ["perf reset"] = function()
            local perf = StockPiler.Perf
            if perf and perf.ResetReasonTally then
                perf.ResetReasonTally()
            end
            if perf and type(perf._summary) == "table" then
                perf._summary.spikes = 0
                perf._summary.emptyTrail = 0
            end
            if perf and type(perf._trail) == "table" then
                perf._trail = {}
            end
            Print(T("boot.perf.reset"))
        end,
        perf = function()
            if StockPiler.Perf and StockPiler.Perf.PrintSummary then
                StockPiler.Perf.PrintSummary()
            else
                Print(T("boot.help.perf"))
            end
        end,
        link = function()
            local RL = StockPiler.RecipeLink
            if not RL then
                Print(T("link.empty"))
                return
            end
            local key = RL._lastShareKey
            if key and RL.ShareWatchKey then
                RL.ShareWatchKey(key)
            else
                Print(T("boot.link_usage"))
            end
        end,
    }
    if slashExact[lower] then
        slashExact[lower]()
        return
    end
    -- Argument commands, in the same order as the old if-chain.
    local slashArgs = {
        {
            test = function(value)
                return string.match(value, "^button%s+timer%s+(.+)$") ~= nil
            end,
            run = function(value)
                local timerArg = string.match(value, "^button%s+timer%s+(.+)$")
                timerArg = string.gsub(timerArg, "^%s+", "")
                timerArg = string.gsub(timerArg, "%s+$", "")
                local CraftButton = StockPiler.CraftButton
                if not (CraftButton and CraftButton.SetShowTimer) then
                    return
                end
                local on = nil
                if timerArg == "on" or timerArg == "center" or timerArg == "centred" then
                    on = true
                elseif timerArg == "off" then
                    on = false
                end
                if on == nil then
                    Print(T("boot.button_timer_usage"))
                    return
                end
                CraftButton.SetShowTimer(on)
                Print(T("boot.button_timer", {
                    state = on and T("boot.button_timer_on") or T("boot.button_timer_off"),
                }))
            end,
        },
        {
            test = function(value)
                return string.match(value, "^button%s+(.+)$") ~= nil
            end,
            run = function(value)
                local buttonArg = string.match(value, "^button%s+(.+)$")
                buttonArg = string.gsub(buttonArg, "^scale%s+", "")
                if buttonArg == "reset" or buttonArg == "timer"
                    or string.match(buttonArg, "^timer%s")
                then
                    return
                end
                SetCraftButtonScale(buttonArg)
            end,
        },
        {
            test = function(value)
                return string.match(value, "^fingerprint%s+(%d+)%s*(%d*)$") ~= nil
            end,
            run = function(value)
                local fpA, fpB = string.match(value, "^fingerprint%s+(%d+)%s*(%d*)$")
                if StockPiler.MaterialSpec and StockPiler.MaterialSpec.DumpFingerprintCompare then
                    StockPiler.MaterialSpec.DumpFingerprintCompare(
                        tonumber(fpA),
                        (fpB ~= nil and fpB ~= "") and tonumber(fpB) or nil,
                        function(msg) EmitLog(msg) end
                    )
                    Print(T("boot.fingerprint_dumped"))
                end
            end,
        },
        {
            -- #88: /stp perf <ms> sets the hitch threshold. Bare /stp perf stays above.
            test = function(value)
                return string.match(value, "^perf%s+(%d+)$") ~= nil
            end,
            run = function(value)
                local ms = tonumber(string.match(value, "^perf%s+(%d+)$"))
                local perf = StockPiler.Perf
                local applied = ms
                if perf and perf.SetFrameThreshold then
                    applied = perf.SetFrameThreshold(ms) or ms
                elseif perf and perf.SetThreshold then
                    applied = perf.SetThreshold(ms) or ms
                end
                Print(T("boot.perf.threshold", { ms = tostring(applied) }))
            end,
        },
        {
            test = function(value)
                return string.sub(value, 1, 5) == "perf "
            end,
            run = function()
                if StockPiler.Perf and StockPiler.Perf.PrintSummary then
                    StockPiler.Perf.PrintSummary()
                else
                    Print(T("boot.help.perf"))
                end
            end,
        },
        {
            test = function(_, raw)
                return string.match(raw, "^[Aa][Pp][Pp][Ll][Yy]%s+(.+)$") ~= nil
            end,
            run = function(_, raw)
                local applyArg = string.match(raw, "^[Aa][Pp][Pp][Ll][Yy]%s+(.+)$")
                local RL = StockPiler.RecipeLink
                if not (RL and RL.OpenApply) then
                    Print(T("link.bad_payload"))
                    return
                end
                RL.OpenApply(applyArg)
            end,
        },
    }
    for i = 1, #slashArgs do
        local cmd = slashArgs[i]
        if cmd.test(lower, text) then
            cmd.run(lower, text)
            return
        end
    end
    Print(T("boot.unknown_cmd"))
end

local function TrackBoot(token)
    if token == nil then
        return
    end
    StockPiler._bootBusTokens = StockPiler._bootBusTokens or {}
    StockPiler._bootBusTokens[#StockPiler._bootBusTokens + 1] = token
end

local function ClearBootBusTokens()
    local Bus = StockPiler.EventBus
    local tokens = StockPiler._bootBusTokens
    if Bus and Bus.Unsubscribe and type(tokens) == "table" then
        for i = 1, #tokens do
            Bus.Unsubscribe(tokens[i])
        end
    end
    StockPiler._bootBusTokens = nil
end

-- LibPerf 1.2.x persists a scope at Settings.scopes.<lowercase id>.
-- Older builds used the flat Settings.<ScopeName> key. There is no public
-- getter for that table; Scope() restores it onto the live scope object.
local function SavedLibPerfScope()
    if type(LibPerf) ~= "table" or type(LibPerf.Settings) ~= "table" then
        return nil
    end
    local settings = LibPerf.Settings
    local scopes = settings.scopes
    if type(scopes) == "table" then
        local saved = scopes.stockpiler
        if type(saved) ~= "table" then
            saved = scopes.StockPiler
        end
        if type(saved) == "table" then
            return saved
        end
    end
    if type(settings.StockPiler) == "table" then
        return settings.StockPiler
    end
    return nil
end

function StockPiler.Initialize()
    ClearBootBusTokens()
    StockPiler.Persistence.EnsureSettings()
    -- LibPerf owns enable/threshold and restores them before this runs.
    -- Only a player with no saved scope starts off. A saved opt-in or
    -- opt-out is left as LibPerf restored it (#114).
    local perf = StockPiler.Perf
    if perf then
        local savedScope = SavedLibPerfScope()
        if type(savedScope) ~= "table" then
            if perf.SetEnabled then
                perf.SetEnabled(false)
            elseif perf.Disable then
                perf.Disable()
            end
        else
            ClampStoredPerfThreshold(perf, savedScope)
        end
    end
    if StockPiler.Locale and StockPiler.Locale.Initialize then
        StockPiler.Locale.Initialize()
    end
    StockPiler.T = StockPiler.Locale and StockPiler.Locale.Format or StockPiler.T
    StockPiler.Persistence.EnsureAccount()
    if StockPiler.Knowledge and StockPiler.Knowledge.Ensure then
        StockPiler.Knowledge.Ensure()
    end
    -- After Account exists: fingerprint migrate (must not run inside EnsureAccount).
    if StockPiler.Knowledge and StockPiler.Knowledge.MigrateFingerprints then
        StockPiler.Knowledge.MigrateFingerprints()
    end
    if StockPiler.Watch and StockPiler.Watch.MigratePriorityTiersIfNeeded then
        StockPiler.Watch.MigratePriorityTiersIfNeeded()
    end
    local s = StockPiler.Settings
    if type(s) == "table" and StockPilerWindow then
        -- Plants is tab 2 and Watch is tab 3. Move a saved tab 2 selection once.
        if s.watchTabPlantsBump ~= true then
            if tonumber(s.selectedTab) == 2 then
                s.selectedTab = 3
            end
            s.watchTabPlantsBump = true
        end
        local tab = tonumber(s.selectedTab) or 1
        if tab < 1 or tab > 3 then
            tab = 1
        end
        StockPilerWindow.SelectedTab = tab
    end
    if StockPiler.Scheduler and StockPiler.Scheduler.Initialize then
        StockPiler.Scheduler.Initialize()
    end
    if StockPiler.Orchestrator and StockPiler.Orchestrator.Initialize then
        StockPiler.Orchestrator.Initialize()
    end
    if StockPiler.Macro and StockPiler.Macro.Initialize then
        StockPiler.Macro.Initialize()
    end
    if StockPiler.CraftButton and StockPiler.CraftButton.Initialize then
        StockPiler.CraftButton.Initialize()
    end
    -- Optional WarBoard board chip (no-op if WarBoard is not installed).
    if StockPiler.WarBoardBridge and StockPiler.WarBoardBridge.Initialize then
        pcall(StockPiler.WarBoardBridge.Initialize)
    end
    -- Pre-create DefaultTooltip extra rows so craft/macro tips are not clipped
    -- on first hover (LabelGetTextDimensions is 0 on brand-new rows).
    if StockPiler.RecipeTooltip and StockPiler.RecipeTooltip.WarmRows then
        StockPiler.RecipeTooltip.WarmRows()
    end
    if StockPiler.EngineEventBridge and StockPiler.EngineEventBridge.Register then
        StockPiler.EngineEventBridge.Register()
    end
    local Bus = StockPiler.EventBus
    local E = StockPiler.Events
    if Bus and Bus.Subscribe and E then
        if E.TRADE_SKILLS_CHANGED then
            if StockPiler.Ui and StockPiler.Ui.OnTradeSkillsChanged then
                TrackBoot(Bus.Subscribe(E.TRADE_SKILLS_CHANGED, StockPiler.Ui.OnTradeSkillsChanged))
            end
            if StockPiler.Grow and StockPiler.Grow.OnTradeSkillsChanged then
                TrackBoot(Bus.Subscribe(E.TRADE_SKILLS_CHANGED, StockPiler.Grow.OnTradeSkillsChanged))
            end
            if StockPiler.Scheduler and StockPiler.Scheduler.OnTradeSkillsChanged then
                TrackBoot(Bus.Subscribe(E.TRADE_SKILLS_CHANGED, StockPiler.Scheduler.OnTradeSkillsChanged))
            end
            if StockPiler.Planner and StockPiler.Planner.OnTradeSkillsChanged then
                TrackBoot(Bus.Subscribe(E.TRADE_SKILLS_CHANGED, StockPiler.Planner.OnTradeSkillsChanged))
            end
        end
        if E.CRAFT_CHAT then
            if StockPiler.SeedMap and StockPiler.SeedMap.OnCraftChat then
                TrackBoot(Bus.Subscribe(E.CRAFT_CHAT, StockPiler.SeedMap.OnCraftChat))
            end
            if StockPiler.Grow and StockPiler.Grow.OnCraftChat then
                TrackBoot(Bus.Subscribe(E.CRAFT_CHAT, StockPiler.Grow.OnCraftChat))
            end
            if StockPiler.BrewLearn and StockPiler.BrewLearn.OnCraftChat then
                TrackBoot(Bus.Subscribe(E.CRAFT_CHAT, StockPiler.BrewLearn.OnCraftChat))
            end
            if StockPiler.Brew and StockPiler.Brew.OnCraftChat then
                TrackBoot(Bus.Subscribe(E.CRAFT_CHAT, StockPiler.Brew.OnCraftChat))
            end
        end
        if E.SESSION_SETTLED then
            if StockPiler.Ui and StockPiler.Ui.OnSessionSettled then
                TrackBoot(Bus.Subscribe(E.SESSION_SETTLED, StockPiler.Ui.OnSessionSettled))
            end
            if StockPilerWindow and StockPilerWindow.OnSessionSettled then
                TrackBoot(Bus.Subscribe(E.SESSION_SETTLED, StockPilerWindow.OnSessionSettled))
            end
        end
    end
    if StockPiler.CraftChatAdapter and StockPiler.CraftChatAdapter.RegisterChat then
        StockPiler.CraftChatAdapter.RegisterChat()
    end
    if StockPiler.VendorAdapter and StockPiler.VendorAdapter.EnsureStoreHook then
        StockPiler.VendorAdapter.EnsureStoreHook()
    end
    if StockPiler.LearnBridge and StockPiler.LearnBridge.Initialize then
        StockPiler.LearnBridge.Initialize()
    end
    if StockPiler.Ui and StockPiler.Ui.InitializeWindow then
        StockPiler.Ui.InitializeWindow()
    end
    if StockPiler.Ui and StockPiler.Ui.RegisterEventRefresh then
        StockPiler.Ui.RegisterEventRefresh()
    end
    if Bus and Bus.Subscribe and E and E.VENDOR_UPDATED
        and StockPiler.Buy and StockPiler.Buy.OnStoreUpdated
    then
        TrackBoot(Bus.Subscribe(E.VENDOR_UPDATED, function(payload)
            StockPiler.Buy.OnStoreUpdated(type(payload) == "table" and payload or { refreshLists = true })
        end))
    end
    if StockPiler.Brew and StockPiler.Brew.RegisterEventHandlers then
        StockPiler.Brew.RegisterEventHandlers()
    end
    if StockPiler.Debug and StockPiler.Debug.InstallChatLinkHook then
        StockPiler.Debug.InstallChatLinkHook()
    end
    -- Chain after Debug so StockPiler: recipe links are handled first.
    if StockPiler.RecipeLink and StockPiler.RecipeLink.Initialize then
        StockPiler.RecipeLink.Initialize()
    end
    if LibSlash and LibSlash.RegisterWSlashCmd then
        LibSlash.RegisterWSlashCmd("stp", StockPiler.OnSlash)
        LibSlash.RegisterWSlashCmd("stockpiler", StockPiler.OnSlash)
    else
        EmitLog("init LibSlash missing - /stp may need manual binding; addon still loads")
    end
    EmitLog("init v" .. tostring(StockPiler.Version)
        .. " debug=" .. tostring(StockPiler.Debug and StockPiler.Debug.Enabled == true))
    if StockPiler.Debug and StockPiler.Debug.Print then
        StockPiler.Debug.Print(T("boot.loaded", { version = StockPiler.Version }))
    end
    if StockPiler.Scheduler and StockPiler.Scheduler.MarkAwaitingSessionLoad then
        StockPiler.Scheduler.MarkAwaitingSessionLoad()
    elseif StockPiler.Scheduler and StockPiler.Scheduler.BeginSessionSettle then
        StockPiler.Scheduler.BeginSessionSettle()
    end
    if StockPiler.Scheduler and StockPiler.Scheduler.SkipUiThisFrame then
        StockPiler.Scheduler.SkipUiThisFrame()
    end
    if StockPiler.Scheduler and StockPiler.Scheduler.EnqueueBagFlush then
        StockPiler.Scheduler.EnqueueBagFlush(true)
    end
    local Bridge = StockPiler.EngineEventBridge
    if Bridge and Bridge.MaybeCatchUpLoadingEnd then
        Bridge.MaybeCatchUpLoadingEnd()
    end
end

function StockPiler.Shutdown()
    ClearBootBusTokens()
    if StockPiler.RecipeTooltip and StockPiler.RecipeTooltip.Shutdown then
        StockPiler.RecipeTooltip.Shutdown()
    end
    if StockPiler.RecipeLink and StockPiler.RecipeLink.Shutdown then
        StockPiler.RecipeLink.Shutdown()
    end
    if StockPiler.Debug and StockPiler.Debug.UninstallChatLinkHook then
        StockPiler.Debug.UninstallChatLinkHook()
    end
    if StockPiler.CraftButton and StockPiler.CraftButton.Shutdown then
        StockPiler.CraftButton.Shutdown()
    end
    if StockPiler.Macro and StockPiler.Macro.Shutdown then
        StockPiler.Macro.Shutdown()
    end
    if StockPiler.Brew and StockPiler.Brew.UnregisterEventHandlers then
        StockPiler.Brew.UnregisterEventHandlers()
    end
    if StockPiler.Ui and StockPiler.Ui.UnregisterEventRefresh then
        StockPiler.Ui.UnregisterEventRefresh()
    end
    if StockPiler.Orchestrator and StockPiler.Orchestrator.Shutdown then
        StockPiler.Orchestrator.Shutdown()
    end
    if StockPiler.LearnBridge and StockPiler.LearnBridge.Shutdown then
        StockPiler.LearnBridge.Shutdown()
    end
    if StockPiler.EngineEventBridge and StockPiler.EngineEventBridge.Unregister then
        StockPiler.EngineEventBridge.Unregister()
    end
    if StockPiler.CraftChatAdapter and StockPiler.CraftChatAdapter.UnregisterChat then
        StockPiler.CraftChatAdapter.UnregisterChat()
    end
    if StockPiler.Scheduler and StockPiler.Scheduler.Shutdown then
        StockPiler.Scheduler.Shutdown()
    end
    if StockPiler.RecipeSpec and StockPiler.RecipeSpec.SlimAllRecipesForStorage then
        StockPiler.RecipeSpec.SlimAllRecipesForStorage()
    end
    if StockPiler.Persistence and StockPiler.Persistence.StripUnexpectedAccountKeys then
        StockPiler.Persistence.StripUnexpectedAccountKeys()
    end
    EmitLog("shutdown")
end
