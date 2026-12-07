----------------------------------------------------------------
-- StockPiler Planner -- plan dumps
----------------------------------------------------------------

StockPiler = StockPiler or {}
StockPiler.Planner = StockPiler.Planner or {}
local Planner = StockPiler.Planner
local ToNarrow = Planner._priv.ToNarrow
local MaterialSpec = Planner._priv.MaterialSpec
local RespectGrowReserve = Planner._priv.RespectGrowReserve
local MakeEmit = Planner._priv.MakeEmit
local ReadGens = Planner._priv.ReadGens
local IsHaveCacheWarmForSnap = Planner._priv.IsHaveCacheWarmForSnap
local BottleGap = Planner._priv.BottleGap
local WatchWantsAutoGrow = Planner._priv.WatchWantsAutoGrow
local BuildBalancedSpecDemand = Planner._priv.BuildBalancedSpecDemand
local CollectFocus = Planner._priv.CollectFocus
local RowIsReadyToCraft = Planner._priv.RowIsReadyToCraft

local function DumpWatchRows(emit, rows, planMeta)
    planMeta = type(planMeta) == "table" and planMeta or {}
    emit("=== StockPiler watchplan ===")
    emit(string.format(
        "  watches=%d planGen=%s",
        type(rows) == "table" and #rows or 0,
        tostring(planMeta.planGen or Planner._planGen or 0)
    ))
    if type(rows) ~= "table" then
        emit("=== end watchplan ===")
        return
    end
    for i = 1, #rows do
        local row = rows[i]
        if type(row) == "table" then
            local gap = tonumber(row.bottleGap)
            if gap == nil then
                gap = BottleGap(row.potionMin or row.target, row.potionHave, row.craftable)
            end
            emit(string.format(
                "  [%d] %s key=%s status=%s stock=%s/%s deficit=%s craftable=%s shared=%s bottleGap=%s autoGrow=%s",
                i,
                ToNarrow(row.name),
                tostring(row.potionKey or ""),
                tostring(row.statusKey or ""),
                tostring(row.potionHave or 0),
                tostring(row.potionMin or row.target or 0),
                tostring(row.potionDeficit or 0),
                tostring(row.craftable or 0),
                tostring(row.craftableShared == true),
                tostring(gap),
                tostring(row.autoGrow == true)
            ))
            if row.statusText ~= nil then
                emit("      statusText=" .. ToNarrow(row.statusText))
            end
            if row.kind == "plant" or row.isPlantWatch == true then
                emit(string.format(
                    "      plantUid=%s seedUid=%s",
                    tostring(row.plantUid or 0),
                    tostring(row.seedUid or 0)
                ))
            end
            local seedUids = row.seedBufferSeedUids
            if type(seedUids) == "table" and #seedUids > 0 then
                local parts = {}
                for u = 1, #seedUids do
                    local uid = tonumber(seedUids[u]) or 0
                    local credit = 0
                    local Refine = StockPiler.Refine
                    if uid > 0 and Refine and Refine.GetSeedBudget then
                        local b = Refine.GetSeedBudget(uid)
                        credit = tonumber(b and b.credit) or 0
                    end
                    parts[#parts + 1] = tostring(uid) .. "@" .. tostring(credit)
                end
                emit("      seedBufferUids=" .. table.concat(parts, ","))
            end
            local plantBuf = row.seedBufferPlantUids
            if type(plantBuf) == "table" and #plantBuf > 0 then
                local parts = {}
                local Inv = StockPiler.Inventory
                for u = 1, #plantBuf do
                    local uid = tonumber(plantBuf[u]) or 0
                    local credit = Inv and Inv.CountByUid and tonumber(Inv.CountByUid(uid)) or 0
                    parts[#parts + 1] = tostring(uid) .. "@" .. tostring(credit)
                end
                emit("      seedBufferPlantUids=" .. table.concat(parts, ","))
            end
            local tips = row.statusTipSlots
            if type(tips) == "table" then
                for t = 1, #tips do
                    local e = tips[t]
                    if type(e) == "table" then
                        emit(string.format(
                            "      slot role=%s kind=%s have=%s need=%s key=%s note=%s refine=%s",
                            tostring(e.role or "?"),
                            tostring(e.kind or "?"),
                            tostring(e.have or 0),
                            tostring(e.need or 0),
                            tostring(
                                (e.spec and StockPiler.MaterialSpec and StockPiler.MaterialSpec.Key
                                    and StockPiler.MaterialSpec.Key(e.spec))
                                    or e.specKey
                                    or ""
                            ),
                            tostring(e.note or ""),
                            tostring(e.needsRefine == true)
                        ))
                    end
                end
            end
        end
    end
    emit("=== end watchplan ===")
end

function Planner.DumpWatchPlan(emit)
    emit = MakeEmit(emit)
    local watches = StockPiler.Watch and StockPiler.Watch.GetWatches and StockPiler.Watch.GetWatches() or {}
    local enabledN = 0
    local stubN = 0
    if type(watches) == "table" then
        for _, w in pairs(watches) do
            if type(w) == "table" then
                if w.enabled == true then
                    enabledN = enabledN + 1
                else
                    stubN = stubN + 1
                end
            end
        end
    end
    emit(string.format("  enabledWatches=%d disabledStubs=%d", enabledN, stubN))
    local plan = nil
    if StockPiler.Planner and StockPiler.Planner.Build then
        plan = StockPiler.Planner.Build({ force = true })
    else
        local PS = StockPiler.PlanSnapshot
        plan = PS and PS.Get and PS.Get()
    end
    DumpWatchRows(emit, plan and plan.rows, plan)
end

function Planner.Dump(emit)
    emit = MakeEmit(emit)
    local g = ReadGens()
    emit("=== StockPiler plan ===")
    emit(string.format(
        "  key=%s warmHave=%s planGen=%s",
        Planner.CacheKeyFromGens(),
        tostring(IsHaveCacheWarmForSnap()),
        tostring(Planner._planGen or 0)
    ))
    emit(string.format(
        "  gens snap=%s garden=%s refine=%s watch=%s know=%s settings=%s",
        tostring(g.snapGen), tostring(g.gardenGen), tostring(g.refineGen),
        tostring(g.watchGen), tostring(g.knowledgeGen), tostring(g.settingsHash)
    ))
    emit(string.format("  hasReady=%s", tostring(Planner.HasReadyToCraft())))
    local PS = StockPiler.PlanSnapshot
    local plan = PS and PS.Get and PS.Get()
    DumpWatchRows(emit, plan and plan.rows, plan)
    emit("=== end plan ===")
end

function Planner.DumpGrowPlan(emit)
    emit = MakeEmit(emit)
    emit("=== StockPiler growplan ===")
    local focus = CollectFocus("grow")
    emit(string.format(
        "  maxBottleGap=%s focusWatches=%d autoGrowMaster=%s fromPlan=%s planGen=%s",
        tostring(focus.maxBottleGap),
        type(focus.watches) == "table" and #focus.watches or 0,
        tostring(StockPiler.Watch and StockPiler.Watch.IsAutoGrowEnabled
            and StockPiler.Watch.IsAutoGrowEnabled()),
        tostring(focus.fromPlan == true),
        tostring(focus.planGen or 0)
    ))
    local bad = 0
    if type(focus.watches) == "table" then
        for i = 1, #focus.watches do
            local w = focus.watches[i]
            emit(string.format(
                "  focus[%d] %s gap=%s stock=%s/%s craftable=%s shared=%s status=%s",
                i,
                ToNarrow(w.name),
                tostring(w.bottleGap),
                tostring(w.stock),
                tostring(w.target),
                tostring(w.craftable),
                tostring(w.craftableShared == true),
                tostring(w.statusKey or "")
            ))
            local key = tostring(w.potionKey or "")
            if not WatchWantsAutoGrow(key, nil) then
                bad = bad + 1
                emit("      ASSERT fail not-armed key=" .. key)
            else
                local gap = tonumber(w.bottleGap) or 0
                local okStill = gap > 0 or w.craftableShared == true
                    or tostring(w.statusKey or "") == "need_seeds"
                    or tostring(w.statusKey or "") == "buy_ingredients"
                if not okStill then
                    bad = bad + 1
                    emit("      ASSERT fail no-gap/shared/need_seeds key=" .. key)
                end
            end
        end
    end
    emit(string.format("  focusAssertFails=%d", bad))
    local demand = BuildBalancedSpecDemand()
    local n = 0
    local SM = StockPiler.SeedMap
    local Grow = StockPiler.Grow
    emit(string.format(
        "  resinFeedstock=%s",
        tostring(type(demand) == "table" and demand._resinFeedstock)
    ))
    for _, row in pairs(demand) do
        if type(row) == "table" and type(row.spec) == "table" then
            n = n + 1
            local isByproduct = row.isByproduct == true
                or (SM and SM.IsHarvestByproduct and SM.IsHarvestByproduct(row.spec) == true)
            local convertExtra = tonumber(row.byproductConvertExtra) or 0
            local show = (tonumber(row.deficit) or 0) > 0 or convertExtra > 0 or isByproduct
            if show then
                local plantUid = tonumber(row.plantUid) or 0
                local seedUid = tonumber(row.seedUid) or 0
                local resolveNote = ""
                if isByproduct then
                    resolveNote = " convert-byproduct"
                elseif plantUid <= 0 then
                    resolveNote = " no-plant-uid"
                elseif seedUid <= 0 then
                    resolveNote = " no-seed"
                end
                if convertExtra > 0 then
                    resolveNote = resolveNote .. " convertExtra=" .. tostring(convertExtra)
                end
                local brewAbs = tonumber(row.brewAbsolute)
                if brewAbs == nil then
                    brewAbs = tonumber(row.absolute) or 0
                end
                emit(string.format(
                    "  demand %s role=%s have=%s abs=%s brewAbs=%s short=%s plantUid=%s seedUid=%s%s",
                    tostring(row.specKey),
                    tostring(row.role),
                    tostring(row.have),
                    tostring(row.absolute),
                    tostring(brewAbs),
                    tostring(row.craftsShort),
                    tostring(plantUid),
                    tostring(seedUid),
                    resolveNote
                ))
            end
        end
    end
    emit(string.format("  demandSpecs=%d", n))
    if Grow and Grow.GetPlantJob then
        local job = Grow.GetPlantJob()
        if type(job) == "table" then
            emit(string.format(
                "  plantJob mode=%s role=%s seedUid=%s plantUid=%s reason=%s craftsShort=%s bottleneck=%s share=%s",
                tostring(job.pickMode),
                tostring(job.role),
                tostring(job.seedUid),
                tostring(job.plantUid),
                tostring(job.plantReason),
                tostring(job.craftsShort),
                tostring(job.bottleneckScore),
                tostring(job.focusShare)
            ))
        else
            local nilReason = "unplantable"
            if Grow.HasEmptyPlot and Grow.HasEmptyPlot() ~= true then
                nilReason = "plots-busy"
            else
                local anyShort = false
                local anyGrowableShort = false
                local anyBuyOnlyShort = false
                local anyPlantUid = false
                local anySeed = false
                local anyBagSeed = false
                local anyRefineFirst = false
                local Refine = StockPiler.Refine
                for _, row in pairs(demand) do
                    if type(row) == "table" and type(row.spec) == "table"
                        and (tonumber(row.craftsShort) or 0) > 0
                    then
                        anyShort = true
                        local growable = SM and SM.IsGrowableSpec and SM.IsGrowableSpec(row.spec) == true
                        local byproduct = row.isByproduct == true
                            or (SM and SM.IsHarvestByproduct and SM.IsHarvestByproduct(row.spec) == true)
                        if growable == true and byproduct ~= true then
                            anyGrowableShort = true
                            local pUid = tonumber(row.plantUid) or 0
                            if pUid <= 0 and SM.FindPlantUidForSpec then
                                pUid = tonumber(SM.FindPlantUidForSpec(row.spec)) or 0
                            end
                            if pUid > 0 then
                                anyPlantUid = true
                            end
                            local sUid = tonumber(row.seedUid) or 0
                            if sUid <= 0 and SM.ResolveSeedForSpec then
                                local seed = SM.ResolveSeedForSpec(row.spec)
                                sUid = type(seed) == "table" and (tonumber(seed.uniqueID or seed.uid) or 0) or 0
                            end
                            if sUid > 0 then
                                anySeed = true
                                local Inv = StockPiler.Inventory
                                local bag = Inv and Inv.CountByUid and tonumber(Inv.CountByUid(sUid)) or 0
                                if bag > 0 then
                                    anyBagSeed = true
                                elseif pUid > 0 and Refine and Refine.CountRefinablePlants then
                                    local refn = tonumber(Refine.CountRefinablePlants(pUid, row.spec)) or 0
                                    if refn > 0 then
                                        anyRefineFirst = true
                                    end
                                end
                            elseif pUid > 0 and Refine and Refine.CountRefinablePlants then
                                local refn = tonumber(Refine.CountRefinablePlants(pUid, row.spec)) or 0
                                if refn > 0 then
                                    anyRefineFirst = true
                                end
                            end
                        else
                            anyBuyOnlyShort = true
                        end
                    end
                end
                if not anyShort then
                    nilReason = "no-demand-short"
                elseif not anyGrowableShort then
                    -- Flasks / butcher / resin only - grow correctly handed off.
                    -- plant_stock may still run (soft gate); GetPlantJob above would
                    -- have returned a job if so - nil here means plant floors also idle.
                    nilReason = anyBuyOnlyShort and "buy-only-short" or "no-growable-short"
                elseif not anyPlantUid then
                    nilReason = "no-plant-uid"
                elseif anyRefineFirst and not anyBagSeed then
                    nilReason = "refine-first"
                elseif not anySeed then
                    nilReason = "no-seed"
                elseif not anyBagSeed then
                    nilReason = "no-bag-seed"
                elseif anyBuyOnlyShort then
                    -- Growables + bag seeds exist but picker still nil (buffer/fill gate etc.).
                    nilReason = "picker-nil-with-buy-short"
                end
            end
            local SkillUp = StockPiler.SkillUp
            local suNote = ""
            if SkillUp and SkillUp.PickPlantJob then
                local su = SkillUp.PickPlantJob()
                if type(su) == "table" and (tonumber(su.seedUid) or 0) > 0 then
                    suNote = string.format(
                        " skillupJob seedUid=%s (Grow cache missed SkillUp)",
                        tostring(su.seedUid)
                    )
                end
            end
            local Sch = StockPiler.Scheduler
            local settleNote = ""
            if Sch then
                settleNote = string.format(
                    " settling=%s awaiting=%s",
                    tostring(Sch.IsSessionSettling and Sch.IsSessionSettling() == true),
                    tostring(Sch._awaitingSessionLoad == true)
                )
            end
            emit("  plantJob=nil reason=" .. tostring(nilReason) .. suNote .. settleNote)
        end
    end
    local tip = nil
    local PS = StockPiler.PlanSnapshot
    local plan = PS and PS.Get and PS.Get()
    if type(plan) == "table" then
        tip = plan.seedBufferTipData
    end
    if type(tip) == "table" then
        emit(string.format(
            "  seedBuffer enabled=%s buffer=%s watched=%d intents=%d",
            tostring(tip.enabled),
            tostring(tip.buffer),
            type(tip.watched) == "table" and #tip.watched or 0,
            type(tip.intents) == "table" and #tip.intents or 0
        ))
        local watched = tip.watched
        if type(watched) == "table" then
            for i = 1, #watched do
                local rec = watched[i]
                if type(rec) == "table" then
                    if rec.plantOnly == true then
                        emit(string.format(
                            "    plant uid=%s live=%s total=%s shortBy=%s key=%s",
                            tostring(rec.plantUid or 0),
                            tostring(rec.live or 0),
                            tostring(rec.total or 0),
                            tostring(rec.shortBy or 0),
                            tostring(rec.key or "")
                        ))
                    else
                        emit(string.format(
                            "    seed uid=%s live=%s ground=%s planned=%s total=%s shortBy=%s key=%s",
                            tostring(rec.seedUid or 0),
                            tostring(rec.live or 0),
                            tostring(rec.ground or 0),
                            tostring(rec.planned or 0),
                            tostring(rec.total or 0),
                            tostring(rec.shortBy or 0),
                            tostring(rec.key or "")
                        ))
                    end
                end
            end
        end
    end
    if Grow and Grow.DumpPlantJob then
        Grow.DumpPlantJob(emit)
    end
    emit("=== end growplan ===")
end

function Planner.DumpBrewPlan(emit)
    emit = MakeEmit(emit)
    emit("=== StockPiler brewplan ===")
    local Brew = StockPiler.Brew
    local blockedWhy = Brew and Brew.AutoBrewBlockedReason and Brew.AutoBrewBlockedReason() or nil
    emit(string.format(
        "  hasReady=%s canBrew=%s openFail=%s autoBlocked=%s respectGrowReserve=%s",
        tostring(Planner.HasReadyToCraft()),
        tostring(Brew and Brew.CanBrewNow and Brew.CanBrewNow()),
        tostring(Brew and Brew._openFailLatched == true),
        tostring(blockedWhy or "no"),
        tostring(RespectGrowReserve())))
    local Grow = StockPiler.Grow
    emit(string.format(
        "  bufferSatisfied=%s bufferShort=%s pendingRefine=%s pendingPlant=%s refineOut=%s",
        tostring(Grow and Grow.IsSeedBufferSatisfied and Grow.IsSeedBufferSatisfied()),
        tostring(Grow and Grow.HasAnyBufferShort and Grow.HasAnyBufferShort()),
        tostring(Grow and Grow.HasPendingBufferRefine and Grow.HasPendingBufferRefine()),
        tostring(Grow and Grow.HasPendingPlant and Grow.HasPendingPlant()),
        tostring(StockPiler.RefinePipeline and StockPiler.RefinePipeline.HasOutstanding
            and StockPiler.RefinePipeline.HasOutstanding())
    ))
    local PS = StockPiler.PlanSnapshot
    local plan = PS and PS.Get and PS.Get()
    if type(plan) == "table" and type(plan.rows) == "table" then
        for i = 1, #plan.rows do
            local row = plan.rows[i]
            if type(row) == "table" and RowIsReadyToCraft(row) then
                emit(string.format(
                    "  ready %s deficit=%s craftable=%s",
                    ToNarrow(row.name),
                    tostring(row.potionDeficit),
                    tostring(row.craftable)
                ))
            end
        end
    end
    if Brew and Brew.DumpSession then
        Brew.DumpSession(emit)
    end
    emit("=== end brewplan ===")
end
