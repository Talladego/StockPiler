----------------------------------------------------------------
-- StockPiler Grow -- AutoGrow plant pick + IssuePlantOne + harvest
-- Policy and executor live here (no separate Executors folder).
-- Callees above callers (RoR Lua local-order).
----------------------------------------------------------------

StockPiler = StockPiler or {}
StockPiler.Grow = StockPiler.Grow or {}
local Grow = StockPiler.Grow

Grow.PENDING_TTL_SEC = 10
Grow.PENDING_EMPTY_GRACE_SEC = 5.0
Grow.UNCONFIRMED_PLANT_COOLDOWN_SEC = 6.0
Grow.UNCONFIRMED_GARDEN_QUIET_SEC = 8.0
Grow.UNCONFIRMED_PLANT_MAX_ATTEMPTS = 4
Grow.ADDITIVE_MAX_ATTEMPTS = 3
Grow.POST_HARVEST_PLANT_DELAY_SEC = 0.75
Grow.HARVEST_FORCE_DEBOUNCE_SEC = 1.5
Grow.HARVEST_OP_LOCK_SEC = 1.0

Grow._pendingPlant = Grow._pendingPlant or {}
Grow._pendingPlantAt = Grow._pendingPlantAt or {}
Grow._pendingSeedUid = Grow._pendingSeedUid or {}
-- True while _seedCommitted still counts this plot's in-flight plant.
Grow._pendingSeedHeld = Grow._pendingSeedHeld or {}
Grow._seedCommitted = Grow._seedCommitted or {}
Grow._plantFailCooldownUntil = Grow._plantFailCooldownUntil or {}
Grow._plantFailAttempts = Grow._plantFailAttempts or {}
Grow._plantStallReason = Grow._plantStallReason or {}
Grow._plotQuietUntil = Grow._plotQuietUntil or {}
Grow._plotReason = Grow._plotReason or {}
Grow._pendingAdditive = Grow._pendingAdditive or {}
Grow._pendingAdditiveAt = Grow._pendingAdditiveAt or {}
Grow._additiveAttempts = Grow._additiveAttempts or {}
Grow._additiveStall = Grow._additiveStall or {}
-- Stage when a plot was additive-stalled. A later stage (Soil->Water->Nutrient)
-- must get a fresh attempt budget; otherwise mid-session grows never get water.
Grow._additiveStallStage = Grow._additiveStallStage or {}
Grow._fillCursor = Grow._fillCursor or 1
Grow._additiveCursor = Grow._additiveCursor or 1
Grow._lastPlantedSeedUid = 0
Grow._plantQueueDirty = true
Grow._cachedPlantJob = nil
Grow._plantJobProbed = false
Grow._plantQuietUntil = 0
Grow._lastHarvestForceAt = 0
Grow._harvestOpLockUntil = 0
Grow._lastPreparedHarvestPlot = 0
Grow._autoGrowStallKeys = Grow._autoGrowStallKeys or {}
Grow._skillSkipByUid = Grow._skillSkipByUid or {}
Grow._skillSkipSnapGen = -1
Grow._lastSkipKey = nil
Grow._lastPickLogKey = nil
Grow._commitForceCleared = false
Grow._chatHarvestNeedsForce = false
Grow._additiveDirty = false

local ROLE_PICK_ORDER = {
    main = 1,
    stabilizer = 2,
    goldweed = 2,
    extender = 3,
    multiplier = 4,
    stimulant = 4,
    container = 5,
    ingredient = 6,
}

----------------------------------------------------------------
-- Helpers (callees first)
----------------------------------------------------------------

local function NowSec()
    return StockPiler.Util and StockPiler.Util.NowSec and StockPiler.Util.NowSec() or 0
end

local function LogGrow(msg)
    if StockPiler.Debug and StockPiler.Debug.LogOp then
        StockPiler.Debug.LogOp("grow", msg)
    end
end

local function LogOnce(key, msg)
    key = tostring(key or "")
    if Grow._lastSkipKey == key then
        return
    end
    Grow._lastSkipKey = key
    LogGrow(msg)
end

local function StageEmpty()
    local CA = StockPiler.CultivatorAdapter
    if CA and CA.StageEmpty then
        local stage = CA.StageEmpty()
        if stage ~= nil then
            return stage
        end
    end
    local stages = GameData and GameData.CultivationStage
    local empty = stages and stages.EMPTY
    if empty ~= nil then
        return empty
    end
    return 0
end

local function StageGrown()
    if GameData and GameData.CultivationStage then
        return GameData.CultivationStage.GROWN
            or GameData.CultivationStage.HARVESTABLE
            or 4
    end
    return 4
end

local function StageHarvesting()
    if GameData and GameData.CultivationStage then
        return GameData.CultivationStage.HARVESTING or 5
    end
    return 5
end

local function NormalizeStage(stage)
    return tonumber(stage) or 0
end

local function SpecRole(spec)
    if type(spec) ~= "table" then
        return "ingredient"
    end
    local role = tostring(spec.role or spec.materialRole or "")
    if role == "" then
        return "ingredient"
    end
    return role
end

local function RoleRank(role)
    return ROLE_PICK_ORDER[tostring(role or "")] or 99
end

local function IsPlotLocked(row, plotNum)
    if type(row) == "table" and row.locked == true then
        return true
    end
    local CA = StockPiler.CultivatorAdapter
    if CA and CA.IsPlotLocked then
        return CA.IsPlotLocked(plotNum, CA.GetCultSkill and CA.GetCultSkill()) == true
    end
    return false
end

local function IsPlotEmptyRow(row)
    if type(row) ~= "table" then
        return false
    end
    if row.locked == true then
        return false
    end
    return NormalizeStage(row.stage) == StageEmpty()
end

local function IsPlotGrownStage(stage)
    local s = NormalizeStage(stage)
    local grown = StageGrown()
    if grown ~= nil and s == grown then
        return true
    end
    -- Some clients use HARVESTABLE alias.
    if GameData and GameData.CultivationStage and GameData.CultivationStage.HARVESTABLE then
        return s == GameData.CultivationStage.HARVESTABLE
    end
    return false
end

local function CanUseSeedUid(seedUid)
    seedUid = tonumber(seedUid) or 0
    if seedUid <= 0 then
        return false
    end
    local Inv = StockPiler.Inventory
    local snapGen = Inv and Inv.GetSnapGen and Inv.GetSnapGen() or 0
    if Grow._skillSkipSnapGen ~= snapGen then
        Grow._skillSkipByUid = {}
        Grow._skillSkipSnapGen = snapGen
    end
    if Grow._skillSkipByUid[seedUid] == true then
        return false
    end
    local sample = Inv and Inv.GetSample and Inv.GetSample(seedUid)
    if type(sample) == "table" and Inv and Inv.CanUseCraftingItem then
        if Inv.CanUseCraftingItem(sample) ~= true then
            Grow._skillSkipByUid[seedUid] = true
            return false
        end
    end
    return true
end

local function CountInGroundSeeds(seedUid)
    seedUid = tonumber(seedUid) or 0
    if seedUid <= 0 then
        return 0
    end
    local n = 0
    local plots = StockPiler.Garden and StockPiler.Garden.GetPlots and StockPiler.Garden.GetPlots()
    if type(plots) ~= "table" then
        return 0
    end
    for _, row in pairs(plots) do
        if type(row) == "table" and (tonumber(row.seedUid) or 0) == seedUid then
            if not IsPlotEmptyRow(row) then
                n = n + 1
            end
        end
    end
    return n
end

--- Unique plots for this seed: in-flight pending and/or established garden rows.
--- Pending alone covers the gap after PlantSeed releases bag commit before Garden updates.
local function CountSeedPlotCredit(seedUid)
    seedUid = tonumber(seedUid) or 0
    if seedUid <= 0 then
        return 0
    end
    local seen = {}
    local n = 0
    for plotNum, flag in pairs(Grow._pendingPlant) do
        plotNum = tonumber(plotNum) or 0
        if plotNum > 0 and (tonumber(flag) or 0) > 0
            and (tonumber(Grow._pendingSeedUid[plotNum]) or 0) == seedUid
        then
            seen[plotNum] = true
            n = n + 1
        end
    end
    local plots = StockPiler.Garden and StockPiler.Garden.GetPlots and StockPiler.Garden.GetPlots()
    if type(plots) == "table" then
        for key, row in pairs(plots) do
            if type(row) == "table" and (tonumber(row.seedUid) or 0) == seedUid
                and not IsPlotEmptyRow(row)
            then
                local pn = tonumber(row.plotNum) or tonumber(key) or 0
                if pn > 0 then
                    if not seen[pn] then
                        seen[pn] = true
                        n = n + 1
                    end
                else
                    n = n + 1
                end
            end
        end
    end
    return n
end

--- Opaque Eternal/Exceptional credit: full unlocked plot wave while owned.
local function OpaqueSeedCredit(seedUid, bagCount)
    seedUid = tonumber(seedUid) or 0
    bagCount = tonumber(bagCount) or 0
    if seedUid <= 0 or bagCount <= 0 then
        return bagCount
    end
    local SM = StockPiler.SeedMap
    if SM and SM.EffectiveSeedCredit then
        return tonumber(SM.EffectiveSeedCredit(seedUid, bagCount)) or bagCount
    end
    local Inv = StockPiler.Inventory
    local sample = Inv and Inv.GetSample and Inv.GetSample(seedUid)
    local name = ""
    if type(sample) == "table" and sample.name ~= nil then
        if type(sample.name) == "wstring" and type(WStringToString) == "function" then
            local ok, text = pcall(WStringToString, sample.name)
            if ok then
                name = tostring(text or "")
            end
        else
            name = tostring(sample.name)
        end
    end
    local lower = string.lower(name)
    if string.find(lower, "eternal", 1, true) or string.find(lower, "exceptional", 1, true) then
        local plots = 1
        local CA = StockPiler.CultivatorAdapter
        if CA and CA.NumPlots then
            plots = math.max(1, tonumber(CA.NumPlots()) or 1)
        end
        if bagCount < plots then
            return plots
        end
    end
    return bagCount
end

local function LiveSeedBag(seedUid)
    seedUid = tonumber(seedUid) or 0
    if seedUid <= 0 then
        return 0
    end
    local Inv = StockPiler.Inventory
    if Inv and Inv.CountByUid then
        return tonumber(Inv.CountByUid(seedUid)) or 0
    end
    return 0
end

local function BufferCredit(seedUid)
    seedUid = tonumber(seedUid) or 0
    if seedUid <= 0 then
        return 0
    end
    local Refine = StockPiler.Refine
    if Refine and Refine.GetSeedBudget then
        local b = Refine.GetSeedBudget(seedUid)
        if type(b) == "table" and b.credit ~= nil then
            return tonumber(b.credit) or 0
        end
    end
    local bag = OpaqueSeedCredit(seedUid, LiveSeedBag(seedUid))
    local ground = CountSeedPlotCredit(seedUid)
    local outstanding = 0
    local RP = StockPiler.RefinePipeline
    if RP and RP.GetOutstanding then
        outstanding = tonumber(RP.GetOutstanding(seedUid)) or 0
    end
    return bag + ground + outstanding
end

local function PotionStockNeedsRefineFirst(demand, SM)
    if type(demand) ~= "table" or type(SM) ~= "table" then
        return false
    end
    local Refine = StockPiler.Refine
    for _, row in pairs(demand) do
        if type(row) == "table" and (tonumber(row.deficit) or 0) > 0 and type(row.spec) == "table" then
            if SM.IsGrowableSpec and SM.IsGrowableSpec(row.spec) == true then
                local seed = SM.ResolveSeedForSpec and SM.ResolveSeedForSpec(row.spec)
                local seedUid = type(seed) == "table" and (tonumber(seed.uniqueID) or 0) or 0
                local have = seedUid > 0 and LiveSeedBag(seedUid) or 0
                local committed = tonumber(Grow._seedCommitted[seedUid]) or 0
                if (have - committed) <= 0 then
                    local plantUid = tonumber(row.plantUid) or 0
                    local refinable = 0
                    if Refine and Refine.CountRefinablePlants then
                        refinable = tonumber(Refine.CountRefinablePlants(plantUid, row.spec)) or 0
                    end
                    if refinable > 0 then
                        return true
                    end
                end
            end
        end
    end
    return false
end

local function PickBufferGrowCandidate(lines, SM, focusKeys, demand, focusGap)
    if type(lines) ~= "table" then
        return nil
    end
    focusGap = tonumber(focusGap) or 0
    -- While focus still needs bottles, only buffer seeds for short demand mats
    -- (never covered main/extender from the same recipe).
    local restrictToShorts = focusGap > 0
    local shortDemandKeys = nil
    if restrictToShorts and type(demand) == "table" then
        shortDemandKeys = {}
        for specKey, row in pairs(demand) do
            if type(row) == "table" and (tonumber(row.craftsShort) or 0) > 0 then
                shortDemandKeys[tostring(specKey)] = true
                if row.specKey then
                    shortDemandKeys[tostring(row.specKey)] = true
                end
            end
        end
    end
    local function LineAllowedForFocus(line)
        if not restrictToShorts then
            return true
        end
        if type(shortDemandKeys) ~= "table" then
            return false
        end
        local sk = tostring(line.specKey or "")
        if sk ~= "" and shortDemandKeys[sk] == true then
            return true
        end
        if type(line.spec) == "table" then
            local MS = StockPiler.MaterialSpec
            local pk = ""
            if MS and MS.ProductKey then
                pk = tostring(MS.ProductKey(line.spec) or "")
            elseif MS and MS.Key then
                pk = tostring(MS.Key(line.spec) or "")
            end
            if pk ~= "" and shortDemandKeys[pk] == true then
                return true
            end
        end
        return false
    end
    local Watch = StockPiler.Watch
    local buffer = Watch and Watch.GetSeedBufferMin and Watch.GetSeedBufferMin() or 5
    local Refine = StockPiler.Refine
    local best, bestWant = nil, -1
    for i = 1, #lines do
        local line = lines[i]
        local seedUid = tonumber(line.seedUid) or 0
        if seedUid > 0 and CanUseSeedUid(seedUid) and LineAllowedForFocus(line) then
            -- Never buffer-plant a lower-tier seed for a higher plant (e.g. Dusty L1
            -- after Majestic L200 exists but is short of the buffer).
            local plantReq = 0
            if type(line.spec) == "table" then
                plantReq = tonumber(line.spec.skillLevel) or tonumber(line.spec.skillReq) or 0
            end
            if plantReq <= 0 and (tonumber(line.plantUid) or 0) > 0 then
                local Items = StockPiler.Items
                if Items and Items.ToSpec then
                    local pSpec = Items.ToSpec(line.plantUid)
                    plantReq = tonumber(pSpec and pSpec.skillLevel) or 0
                end
            end
            local seedReq = 0
            if plantReq > 0 then
                local SM = StockPiler.SeedMap
                local sample = StockPiler.Inventory and StockPiler.Inventory.GetSample
                    and StockPiler.Inventory.GetSample(seedUid)
                if SM and SM.ItemSkillReq then
                    if type(sample) == "table" then
                        seedReq = tonumber(SM.ItemSkillReq(sample)) or 0
                    end
                    if seedReq <= 0 and StockPiler.Items and StockPiler.Items.GetByUid then
                        local row = StockPiler.Items.GetByUid(seedUid)
                        if type(row) == "table" then
                            seedReq = tonumber(SM.ItemSkillReq(row)) or 0
                        end
                    end
                elseif type(sample) == "table" then
                    seedReq = tonumber(sample.craftingSkillRequirement) or tonumber(sample.skillReq) or 0
                    if seedReq <= 0 and type(sample.bonuses) == "table" then
                        seedReq = tonumber(sample.bonuses[9]) or 0
                    end
                end
            end
            if plantReq > 0 and seedReq > 0 and seedReq < plantReq then
                seedUid = 0
            end
        end
        if seedUid > 0 and CanUseSeedUid(seedUid) and LineAllowedForFocus(line) then
            -- Upgrade Seed owns short plant watches until the target tier exists;
            -- do not seed_buffer intermediate genus rungs into the craft bag.
            local US = StockPiler.UpgradeSeed
            local climbOwns = false
            if US and US.IsEnabled and US.IsEnabled() == true and US.StatusForPlant then
                local plantUid = tonumber(line.plantUid) or 0
                local climb = nil
                if plantUid > 0 then
                    climb = US.StatusForPlant(plantUid, line.spec)
                elseif line.plantStock == true and type(line.spec) == "table" then
                    climb = US.StatusForPlant(0, line.spec)
                end
                if type(climb) == "table" and tostring(climb.why or "") ~= "need_cult" then
                    climbOwns = true
                end
            end
            if not climbOwns then
                local credit = BufferCredit(seedUid)
                local committed = tonumber(Grow._seedCommitted[seedUid]) or 0
                local bag = OpaqueSeedCredit(seedUid, LiveSeedBag(seedUid))
                local avail = bag - committed
                if avail > 0 and credit < buffer then
                    local refinable = 0
                    if Refine and Refine.CountRefinablePlants then
                        refinable = tonumber(Refine.CountRefinablePlants(line.plantUid, line.spec)) or 0
                    end
                    -- Must not buffer-grow while refinable plants remain.
                    if refinable <= 0 then
                        local want = buffer - credit
                        if want > bestWant then
                            bestWant = want
                            best = {
                                spec = line.spec,
                                specKey = line.specKey,
                                seed = line.seed or { uniqueID = seedUid },
                                seedUid = seedUid,
                                plantUid = tonumber(line.plantUid) or 0,
                                seedHave = bag,
                                plantable = math.min(avail, want),
                                deficit = want,
                                craftsShort = want,
                                role = SpecRole(line.spec),
                                plantReason = "seed_buffer",
                            }
                        end
                    end
                end
            end
        end
    end
    return best
end

local function PickSurplusCandidate(lines)
    local Refine = StockPiler.Refine
    -- SHORT surplus block when buffer SHORT or buffer refine pending.
    if Refine then
        if Refine.HasAnyBufferShort and Refine.HasAnyBufferShort() == true then
            return nil
        end
        if Refine.HasPendingBufferRefine and Refine.HasPendingBufferRefine() == true then
            return nil
        end
    end
    local Watch = StockPiler.Watch
    local buffer = Watch and Watch.GetSeedBufferMin and Watch.GetSeedBufferMin() or 5
    local best, bestSurplus = nil, -1
    if type(lines) ~= "table" then
        return nil
    end
    for i = 1, #lines do
        local line = lines[i]
        local seedUid = tonumber(line.seedUid) or 0
        if seedUid > 0 and CanUseSeedUid(seedUid) then
            local live = OpaqueSeedCredit(seedUid, LiveSeedBag(seedUid))
            local committed = tonumber(Grow._seedCommitted[seedUid]) or 0
            if Refine and Refine.GetSeedBudget then
                local b = Refine.GetSeedBudget(seedUid)
                if type(b) == "table" then
                    if (tonumber(b.headroom) or 0) > 0 then
                        live = -1
                    else
                        live = tonumber(b.live) or live
                    end
                end
            end
            if live >= 0 then
                local surplus = live - buffer - committed
                if surplus > bestSurplus and surplus > 0 then
                    bestSurplus = surplus
                    best = {
                        spec = line.spec,
                        specKey = line.specKey,
                        seed = line.seed or { uniqueID = seedUid },
                        seedUid = seedUid,
                        plantUid = tonumber(line.plantUid) or 0,
                        seedHave = live,
                        plantable = surplus,
                        deficit = surplus,
                        craftsShort = surplus,
                        role = SpecRole(line.spec),
                        plantReason = "surplus",
                    }
                end
            end
        end
    end
    return best
end

--- Soft gate: plant floors while potions only need buy/brew; block while they need Cult grow.
local function PickPlantStockCandidate(SM)
    local Watch = StockPiler.Watch
    if Watch and Watch.EnabledPotionWatchesNeedCultGrow then
        if Watch.EnabledPotionWatchesNeedCultGrow() == true then
            return nil
        end
    elseif not (Watch and Watch.AllEnabledPotionWatchesStocked
        and Watch.AllEnabledPotionWatchesStocked() == true)
    then
        return nil
    end
    if Watch.IsAutoGrowEnabled and Watch.IsAutoGrowEnabled() ~= true then
        return nil
    end
    local plantWatches = ((Watch.ReadPlantWatches or Watch.GetPlantWatches) and (Watch.ReadPlantWatches or Watch.GetPlantWatches)()) or nil
    if type(plantWatches) ~= "table" or type(SM) ~= "table" then
        return nil
    end
    local Catalog = StockPiler.Catalog
    local Items = StockPiler.Items
    local MS = StockPiler.MaterialSpec
    local best, bestNeed = nil, -1
    for plantKey, watch in pairs(plantWatches) do
        if type(watch) == "table" and watch.enabled == true
            and (Watch.ShouldAutoGrowPlant == nil or Watch.ShouldAutoGrowPlant(plantKey) == true)
        then
            local plantUid = Watch.ParsePlantKey and Watch.ParsePlantKey(plantKey) or 0
            plantUid = tonumber(plantUid) or 0
            if plantUid > 0 then
                local have = 0
                if Catalog and Catalog.PlantHave then
                    have = tonumber(Catalog.PlantHave(plantUid)) or 0
                elseif StockPiler.Inventory and StockPiler.Inventory.CountByUid then
                    have = tonumber(StockPiler.Inventory.CountByUid(plantUid)) or 0
                end
                local target = tonumber(watch.targetStock) or 40
                local need = target - have
                if need > 0 then
                    local spec = Items and Items.ToSpec and Items.ToSpec(plantUid) or nil
                    if type(spec) ~= "table" and MS and MS.FromUid then
                        spec = MS.FromUid(plantUid)
                    end
                    if type(spec) == "table" and SM.IsGrowableSpec and SM.IsGrowableSpec(spec) == true then
                        -- Upgrade Seed owns the genus only after watched stock is met
                        -- (Phase B); plant_stock must not burn seeds mid-climb.
                        local US = StockPiler.UpgradeSeed
                        local climb = US and US.IsEnabled and US.IsEnabled() == true
                            and US.StatusForPlant and US.StatusForPlant(plantUid, spec) or nil
                        local climbOwns = type(climb) == "table"
                            and tostring(climb.why or "") ~= "need_cult"
                        if not climbOwns then
                            local seedUid = 0
                            local seed = nil
                            if SM.ResolveSeedUidForPlant then
                                seedUid = tonumber(SM.ResolveSeedUidForPlant(plantUid, spec)) or 0
                            end
                            if seedUid <= 0 and SM.ResolveSeedForSpec then
                                seed = SM.ResolveSeedForSpec(spec)
                                if type(seed) == "table" then
                                    seedUid = tonumber(seed.uniqueID) or 0
                                end
                            end
                            if seedUid <= 0 and SM.GetSeedUidsForPlant then
                                local seeds = SM.GetSeedUidsForPlant(plantUid)
                                if type(seeds) == "table" and #seeds > 0 then
                                    seedUid = tonumber(seeds[1]) or 0
                                end
                            end
                            if seedUid > 0 then
                                seed = seed or { uniqueID = seedUid }
                            end
                            if seedUid > 0 and CanUseSeedUid(seedUid) then
                                -- Optimistic off: inflate plantings by harvest success rate.
                                if SM.PlantingsForExpectedPlants then
                                    need = tonumber(SM.PlantingsForExpectedPlants(seedUid, need)) or need
                                end
                                -- Plant watches plant buffer seeds toward the plant
                                -- target, then Refine tops the seed buffer back up.
                                -- Do not hold the buffer cushion here (0.3.142 Upgrade
                                -- Seed "never plant into buffer" broke that cycle).
                                local bag = OpaqueSeedCredit(seedUid, LiveSeedBag(seedUid))
                                local committed = tonumber(Grow._seedCommitted[seedUid]) or 0
                                local avail = bag - committed
                                if avail >= 1 and need > bestNeed then
                                    bestNeed = need
                                    best = {
                                        spec = spec,
                                        specKey = (MS and MS.ProductKey and MS.ProductKey(spec))
                                            or ("plant:" .. tostring(plantUid)),
                                        seed = seed or { uniqueID = seedUid },
                                        seedUid = seedUid,
                                        plantUid = plantUid,
                                        seedHave = bag,
                                        plantable = math.min(avail, need),
                                        deficit = need,
                                        craftsShort = need,
                                        role = SpecRole(spec),
                                        plantReason = "plant_stock",
                                        watchKey = tostring(plantKey),
                                        pickMode = "plant_stock",
                                    }
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    return best
end

local function ClearPendingPlot(plotNum, opts)
    plotNum = tonumber(plotNum) or 0
    opts = type(opts) == "table" and opts or {}
    if plotNum <= 0 then
        return
    end
        if opts.rollbackCommit == true and Grow._pendingSeedHeld[plotNum] == true then
        local seedUid = tonumber(Grow._pendingSeedUid[plotNum]) or 0
        if seedUid > 0 then
            local n = (tonumber(Grow._seedCommitted[seedUid]) or 0) - 1
            Grow._seedCommitted[seedUid] = n > 0 and n or nil
        end
    end
    Grow._pendingSeedHeld[plotNum] = nil
    Grow._pendingPlant[plotNum] = nil
    Grow._pendingPlantAt[plotNum] = nil
    Grow._pendingSeedUid[plotNum] = nil
end

--- After PlantSeed succeeds: bag is truth - drop seed bag reservation but keep plot
--- reserved until soil confirms so FindNextEmptyPlot cannot double-plant.
local function ReleaseSeedReservation(plotNum)
    plotNum = tonumber(plotNum) or 0
    if plotNum <= 0 or Grow._pendingSeedHeld[plotNum] ~= true then
        return
    end
    local seedUid = tonumber(Grow._pendingSeedUid[plotNum]) or 0
    if seedUid > 0 then
        local n = (tonumber(Grow._seedCommitted[seedUid]) or 0) - 1
        Grow._seedCommitted[seedUid] = n > 0 and n or nil
    end
    Grow._pendingSeedHeld[plotNum] = false
end

local function ReleaseCommit(plotNum, ok)
    plotNum = tonumber(plotNum) or 0
    if plotNum <= 0 then
        return
    end
    -- ok==true: soil confirmed (seed commit already released after PlantSeed).
    -- ok==false: plant failed or pending expired - roll back commit only if still held.
    ClearPendingPlot(plotNum, { rollbackCommit = (ok ~= true) })
end

--- Drop stale seed reservations that exceed live bag (inventory caught up).
local function ClampSeedCommitsToBag()
    local Inv = StockPiler.Inventory
    if not (Inv and Inv.CountByUid) then
        return
    end
    for seedUid, committed in pairs(Grow._seedCommitted) do
        seedUid = tonumber(seedUid) or 0
        committed = tonumber(committed) or 0
        if seedUid > 0 and committed > 0 then
            local bag = tonumber(Inv.CountByUid(seedUid)) or 0
            if committed > bag then
                if bag <= 0 then
                    Grow._seedCommitted[seedUid] = nil
                else
                    Grow._seedCommitted[seedUid] = bag
                end
            end
        end
    end
end

local function GetReadyHarvestPlots()
    local ready = {}
    local plots = StockPiler.Garden and StockPiler.Garden.GetPlots and StockPiler.Garden.GetPlots()
    if type(plots) ~= "table" then
        return ready
    end
    for plotNum, row in pairs(plots) do
        plotNum = tonumber(plotNum) or 0
        if plotNum > 0 and type(row) == "table" and not IsPlotLocked(row, plotNum) then
            if IsPlotGrownStage(row.stage) then
                ready[#ready + 1] = plotNum
            end
        end
    end
    table.sort(ready)
    return ready
end

local function HasPlotGrowing()
    local plots = StockPiler.Garden and StockPiler.Garden.GetPlots and StockPiler.Garden.GetPlots()
    if type(plots) ~= "table" then
        return false
    end
    local empty = StageEmpty()
    local grown = StageGrown()
    local harvesting = StageHarvesting()
    for plotNum, row in pairs(plots) do
        if type(row) == "table" and not IsPlotLocked(row, tonumber(plotNum) or 0) then
            local s = NormalizeStage(row.stage)
            if s ~= empty and s ~= grown and s ~= harvesting then
                return true
            end
        end
    end
    return false
end

----------------------------------------------------------------
-- Public: buffer / fill / plots
----------------------------------------------------------------

function Grow.IsEnabled()
    local Watch = StockPiler.Watch
    if not Watch or not Watch.IsAutoGrowEnabled or Watch.IsAutoGrowEnabled() ~= true then
        return false
    end
    local Caps = StockPiler.TradeSkillCaps
    if Caps and Caps.CanAutoGrow and Caps.CanAutoGrow() ~= true then
        return false
    end
    return true
end

function Grow.HasEmptyPlot()
    local plots = StockPiler.Garden and StockPiler.Garden.GetPlots and StockPiler.Garden.GetPlots()
    if type(plots) ~= "table" then
        return false
    end
    -- StageEmpty falls back when CultivatorAdapter is missing.
    local emptyStage = StageEmpty()
    for plotNum, row in pairs(plots) do
        if type(row) == "table" and row.locked ~= true
            and not IsPlotLocked(row, tonumber(plotNum) or 0)
            and NormalizeStage(row.stage) == emptyStage
        then
            if (tonumber(Grow._pendingPlant[plotNum]) or 0) <= 0 then
                return true
            end
        end
    end
    return false
end

function Grow.CountEmptyPlots()
    local CA = StockPiler.CultivatorAdapter
    local maxPlots = CA and CA.NumPlots and tonumber(CA.NumPlots()) or 4
    if maxPlots < 1 then
        maxPlots = 4
    end
    local n = 0
    for plotNum = 1, maxPlots do
        local row = StockPiler.Garden and StockPiler.Garden.GetPlot and StockPiler.Garden.GetPlot(plotNum)
        if not IsPlotLocked(row, plotNum) and IsPlotEmptyRow(row) then
            if (tonumber(Grow._pendingPlant[plotNum]) or 0) <= 0 then
                n = n + 1
            end
        end
    end
    return n
end

function Grow.PlotPlantBlocked(plotNum)
    plotNum = tonumber(plotNum) or 0
    if plotNum <= 0 then
        return false
    end
    if Grow._plantStallReason[plotNum] ~= nil then
        return true
    end
    local now = NowSec()
    local untilT = tonumber(Grow._plantFailCooldownUntil[plotNum]) or 0
    if untilT > 0 and now > 0 and now < untilT then
        return true
    end
    local quiet = tonumber(Grow._plotQuietUntil[plotNum]) or 0
    if quiet > 0 and now > 0 and now < quiet then
        return true
    end
    return false
end

function Grow.FindNextEmptyPlot()
    local CA = StockPiler.CultivatorAdapter
    local maxPlots = CA and CA.NumPlots and CA.NumPlots() or 4
    local start = tonumber(Grow._fillCursor) or 1
    if start < 1 or start > maxPlots then
        start = 1
    end
    for i = 0, maxPlots - 1 do
        local plotNum = ((start - 1 + i) % maxPlots) + 1
        local row = StockPiler.Garden and StockPiler.Garden.GetPlot and StockPiler.Garden.GetPlot(plotNum)
        if not IsPlotLocked(row, plotNum) and IsPlotEmptyRow(row) then
            if (tonumber(Grow._pendingPlant[plotNum]) or 0) <= 0
                and Grow.PlotPlantBlocked(plotNum) ~= true
            then
                Grow._fillCursor = plotNum + 1
                return plotNum
            end
        end
    end
    return 0
end

function Grow.CountInGroundSeeds(seedUid)
    return CountInGroundSeeds(seedUid)
end

function Grow.CountSeedPlotCredit(seedUid)
    return CountSeedPlotCredit(seedUid)
end

function Grow.HasPendingBufferRefine()
    local Refine = StockPiler.Refine
    if Refine and Refine.HasPendingBufferRefine then
        return Refine.HasPendingBufferRefine() == true
    end
    return false
end

function Grow.HasAnyBufferShort()
    local Refine = StockPiler.Refine
    if Refine and Refine.HasAnyBufferShort then
        return Refine.HasAnyBufferShort() == true
    end
    return false
end

function Grow.IsSeedBufferSatisfied()
    local Refine = StockPiler.Refine
    if Refine and Refine.IsSeedBufferSatisfied then
        return Refine.IsSeedBufferSatisfied() == true
    end
    return true
end

function Grow.SetFillBlocked(blocked, waitTicks)
    local Orch = StockPiler.Orchestrator
    if not Orch then
        return
    end
    if blocked == true then
        local ticks = tonumber(waitTicks) or 0
        if ticks < 0 then
            ticks = 0
        end
        local interval = 1
        local Sch = StockPiler.Scheduler
        if Sch and Sch.CurrentAutoTickSec then
            interval = tonumber(Sch.CurrentAutoTickSec()) or 1
        end
        if interval <= 0 then
            interval = 1
        end
        if Orch.SetFillBlocked then
            Orch.SetFillBlocked(ticks * interval)
        end
    elseif Orch.ClearFillBlocked then
        Orch.ClearFillBlocked()
    end
end

function Grow.ClearFillBlocked()
    Grow.SetFillBlocked(false, 0)
end

function Grow.IsFillBlocked()
    local Orch = StockPiler.Orchestrator
    return Orch and Orch.IsFillBlocked and Orch.IsFillBlocked() == true
end

function Grow.OnTradeSkillsChanged(payload)
    if type(payload) == "table" and payload.reason == "trade-caps" then
        return
    end
    Grow.InvalidatePlantQueue({ reason = "trade-skill" })
end

function Grow.InvalidatePlantQueue(opts)
    opts = type(opts) == "table" and opts or {}
    Grow._plantQueueDirty = true
    Grow._cachedPlantJob = nil
    Grow._plantJobProbed = false
    -- Upgrade targets already key on snap, watch, and cult. Wiping that cache
    -- here forced CollectUpgradeTargets on the next empty pick (1s no-job hitch).
    if opts.force == true then
        Grow._seedCommitted = {}
        if opts.keepCommitForceCleared ~= true then
            Grow._commitForceCleared = false
        end
    end
end

function Grow.MarkPlantJobDirty(reason)
    Grow.InvalidatePlantQueue({ reason = reason })
end

--- Record a plant-queue probe result without re-running PickPlantCandidate.
--- Used by Orchestrator refine-first to clear plant-probe-pending cheaply.
local EstimateBackfillStateKey

function Grow.MarkPlantJobProbed(job)
    if type(job) == "table" then
        Grow._cachedPlantJob = job
        Grow._plantNilPlanGen = nil
        local reason = tostring(job.plantReason or "")
        if (reason == "estimate_backfill" or reason == "fill_all")
            and EstimateBackfillStateKey
        then
            Grow._estimateBackfillKey = EstimateBackfillStateKey()
        else
            Grow._estimateBackfillKey = nil
        end
    else
        Grow._cachedPlantJob = nil
        local plan = StockPiler.PlanSnapshot and StockPiler.PlanSnapshot.Get
            and StockPiler.PlanSnapshot.Get()
        Grow._plantNilPlanGen = type(plan) == "table" and tonumber(plan.planGen) or 0
        if EstimateBackfillStateKey then
            Grow._estimateBackfillKey = EstimateBackfillStateKey()
        end
    end
    Grow._plantJobProbed = true
    Grow._plantQueueDirty = false
end

--- Cached plant job only: no PickPlantCandidate, no _plantPickFrame update.
--- Orch uses this on the refine-run latch tick so cold CollectIntents does not
--- share a frame with a cold plant walk (#117 follow-up).
function Grow.PeekCachedPlantJob()
    if Grow._plantQueueDirty == true or Grow._plantJobProbed ~= true then
        return nil
    end
    local cached = Grow._cachedPlantJob
    if type(cached) == "table" and (tonumber(cached.seedUid) or 0) > 0 then
        return cached
    end
    return nil
end

----------------------------------------------------------------
-- Plant pick - watch deficit -> craftable-lift bottlenecks -> spare plots
----------------------------------------------------------------

--- AutoGrow watches with potion deficit (target - have), largest first.
--- opts.includeStocked: also keep a watched recipe whose deficit is already 0.
--- Fill-all uses that so a satisfied watch can still spend spare seeds.
local function CollectPlantWatchOrder(RS, opts)
    local list = {}
    local Watch = StockPiler.Watch
    local PS = StockPiler.PlanSnapshot
    local plan = PS and PS.Get and PS.Get() or nil
    local planRows = type(plan) == "table" and plan.rows or nil
    local BottleGap = StockPiler.Planner and StockPiler.Planner.BottleGap

    local includeStocked = type(opts) == "table" and opts.includeStocked == true
    local function push(potionKey, name, deficit, recipe, have, target, craftable, bottleGap, priorityTier)
        potionKey = tostring(potionKey or "")
        deficit = tonumber(deficit) or 0
        if potionKey == "" or type(recipe) ~= "table" then
            return
        end
        if deficit <= 0 and includeStocked ~= true then
            return
        end
        if deficit < 0 then
            deficit = 0
        end
        if RS.ShouldAutoGrowPotion and RS.ShouldAutoGrowPotion(potionKey, nil) ~= true then
            return
        end
        have = tonumber(have) or 0
        target = tonumber(target) or 0
        craftable = tonumber(craftable) or 0
        local gap = tonumber(bottleGap)
        if gap == nil and type(BottleGap) == "function" then
            gap = BottleGap(target, have, craftable)
        end
        gap = tonumber(gap) or math.max(0, target - have - craftable)
        local tier = tonumber(priorityTier)
        if tier == nil and Watch and Watch.GetPriorityTier then
            tier = Watch.GetPriorityTier(potionKey)
        end
        list[#list + 1] = {
            potionKey = potionKey,
            name = name,
            deficit = deficit,
            recipe = recipe,
            have = have,
            target = target,
            craftable = craftable,
            bottleGap = gap,
            priorityTier = tonumber(tier) or 1,
        }
    end

    if type(planRows) == "table" and #planRows > 0 then
        for i = 1, #planRows do
            local row = planRows[i]
            if type(row) == "table" and row.kind ~= "plant" and row.isPlantWatch ~= true then
                local key = tostring(row.potionKey or row.potionRecipeKey or row.id or "")
                local target = tonumber(row.potionMin) or tonumber(row.target) or 0
                local have = tonumber(row.potionHave) or 0
                local deficit = tonumber(row.potionDeficit)
                if deficit == nil then
                    deficit = math.max(0, target - have)
                end
                local recipe = row.recipe
                if type(recipe) ~= "table" and RS.RecipeSpecForPotion then
                    recipe = RS.RecipeSpecForPotion(key)
                end
                push(
                    key,
                    row.name,
                    deficit,
                    recipe,
                    have,
                    target,
                    row.craftable,
                    row.bottleGap,
                    row.priorityTier
                )
            end
        end
    else
        local watches = Watch and ((Watch.ReadWatches or Watch.GetWatches) and (Watch.ReadWatches or Watch.GetWatches)()) or {}
        if type(watches) == "table" then
            for watchKey, watch in pairs(watches) do
                if RS.ShouldAutoGrowPotion and RS.ShouldAutoGrowPotion(watchKey, watch) == true then
                    local resolved = RS.ResolveWatchPotion and RS.ResolveWatchPotion(watchKey)
                    local potion = resolved and resolved.potion
                    local recipe = RS.RecipeSpecForPotion and RS.RecipeSpecForPotion(watchKey)
                    if type(potion) == "table" and type(recipe) == "table" then
                        local target = tonumber(watch.targetStock) or 0
                        local have = 0
                        if RS.PotionHaveCombined then
                            have = tonumber(RS.PotionHaveCombined(potion)) or 0
                        end
                        local craftable = 0
                        local outUid = tonumber(potion.outputUid) or 0
                        local optimistic = true
                        if Watch and Watch.IsOptimisticOutcomeEstimate then
                            optimistic = Watch.IsOptimisticOutcomeEstimate() ~= false
                        end
                        if not optimistic and RS.ExpectedCraftableBottles then
                            local expected, _, best = RS.ExpectedCraftableBottles(recipe, outUid)
                            if expected ~= nil then
                                craftable = math.max(0, math.floor((tonumber(expected) or 0) + 0.5))
                            elseif best ~= nil then
                                craftable = math.max(0, math.floor((tonumber(best) or 0) + 0.5))
                            end
                        elseif RS.CountPotionsCraftable then
                            craftable = math.max(0, math.floor(
                                (tonumber(RS.CountPotionsCraftable(recipe, nil, outUid)) or 0) + 0.5
                            ))
                        elseif RS.CountCraftsPossible then
                            local n = tonumber(RS.CountCraftsPossible(recipe)) or 0
                            local yield = 1
                            if RS.StableCraftYield then
                                yield = tonumber(RS.StableCraftYield(recipe, outUid)) or 1
                            elseif RS.RecipeOutputYield then
                                yield = tonumber(RS.RecipeOutputYield(recipe, outUid)) or 1
                            else
                                yield = tonumber(recipe.recipeYield) or 1
                            end
                            if yield < 1 then
                                yield = 1
                            end
                            craftable = math.max(0, math.floor(n * yield + 0.5))
                        end
                        push(
                            watchKey,
                            potion.name,
                            math.max(0, target - have),
                            recipe,
                            have,
                            target,
                            craftable,
                            nil,
                            watch.priorityTier
                        )
                    end
                end
            end
        end
    end

    -- Match CollectFocus: best priority tier first, then max bottleGap, then lowest craftable.
    table.sort(list, function(a, b)
        local ta = tonumber(a.priorityTier) or 1
        local tb = tonumber(b.priorityTier) or 1
        if ta ~= tb then
            return ta < tb
        end
        local ga = tonumber(a.bottleGap) or 0
        local gb = tonumber(b.bottleGap) or 0
        if ga ~= gb then
            return ga > gb
        end
        local ca = tonumber(a.craftable) or 0
        local cb = tonumber(b.craftable) or 0
        if ca ~= cb then
            return ca < cb
        end
        local da = tonumber(a.deficit) or 0
        local db = tonumber(b.deficit) or 0
        if da ~= db then
            return da > db
        end
        return tostring(a.potionKey) < tostring(b.potionKey)
    end)
    return list
end

local function ResolveSeedForLiftSpec(spec, SM, demandRow)
    local plantUid = 0
    local seedUid = 0
    local seed = nil
    if type(demandRow) == "table" then
        plantUid = tonumber(demandRow.plantUid) or 0
        seedUid = tonumber(demandRow.seedUid) or 0
    end
    if SM.FindPlantUidForSpec and type(spec) == "table" then
        local found = tonumber(SM.FindPlantUidForSpec(spec)) or 0
        if found > 0 then
            plantUid = found
        end
    end
    -- Prefer skill-matched plant->seed; demand seedUid may be a stale L1 vendor id.
    if plantUid > 0 and SM.ResolveSeedUidForPlant then
        local matched = tonumber(SM.ResolveSeedUidForPlant(plantUid, spec)) or 0
        if matched > 0 then
            seedUid = matched
            seed = { uniqueID = matched, plantUid = plantUid }
        end
    end
    if seedUid <= 0 and SM.ResolveSeedForSpec and type(spec) == "table" then
        seed = SM.ResolveSeedForSpec(spec)
        if type(seed) == "table" then
            seedUid = tonumber(seed.uniqueID or seed.uid) or 0
            if plantUid <= 0 then
                plantUid = tonumber(seed.plantUid) or 0
            end
        end
    end
    -- Plant known but seed unmapped: still try PickBestSeedUid (learned grows / bag).
    if seedUid <= 0 and plantUid > 0 and SM.PickBestSeedUid then
        seedUid = tonumber(SM.PickBestSeedUid(plantUid, nil, spec)) or 0
        if seedUid > 0 then
            seed = { uniqueID = seedUid, plantUid = plantUid }
        end
    end
    if type(seed) ~= "table" and seedUid > 0 then
        seed = { uniqueID = seedUid, plantUid = plantUid }
    end
    return seed, seedUid, plantUid
end

--- Pick one seed that raises craftable for this watch, or why it cannot.
--- Returns job, why - why is nil on success; "refine-first" | "non-growable" | "no-seed" | "none".
local function PickCraftableLiftJobForWatch(watch, SM, RS, demand)
    if type(watch) ~= "table" or type(watch.recipe) ~= "table" then
        return nil, "none"
    end
    local recipe = watch.recipe
    if RS.HydrateRecipeSlots then
        RS.HydrateRecipeSlots(recipe)
    end
    local slots = recipe.slots
    if type(slots) ~= "table" or #slots == 0 then
        return nil, "none"
    end

    local snaps = {}
    local minCrafts = nil
    for i = 1, #slots do
        local slot = slots[i]
        if type(slot) == "table" then
            local spec = slot.spec
            if type(spec) ~= "table" and RS.ResolveSlotSpec then
                spec = RS.ResolveSlotSpec(slot)
            end
            if type(spec) == "table" then
                local perCraft = 1
                if RS.EffectiveSpecPerCraft then
                    perCraft = math.max(1, tonumber(RS.EffectiveSpecPerCraft(slot, slots)) or 1)
                else
                    perCraft = math.max(1, tonumber(slot.perCraft) or 1)
                end
                local specKey = nil
                local MS = StockPiler.MaterialSpec
                if MS and MS.Key then
                    local bound = nil
                    if spec.incomplete == true then
                        bound = tonumber(spec.boundUid) or tonumber(spec.uid) or nil
                    end
                    specKey = MS.Key(spec, bound)
                end
                if (specKey == nil or specKey == "") and MS and MS.ProductKey then
                    specKey = MS.ProductKey(spec)
                end
                local demandRow = nil
                if type(demand) == "table" and specKey ~= nil and tostring(specKey) ~= "" then
                    demandRow = demand[specKey] or demand[tostring(specKey)]
                end
                local seed, seedUid, plantUid = ResolveSeedForLiftSpec(spec, SM, demandRow)
                local bag = 0
                if RS.CountItemsMatchingSpec then
                    bag = tonumber(RS.CountItemsMatchingSpec(spec)) or 0
                end
                local ground = CountSeedPlotCredit(seedUid)
                -- Pending plots are not always in Garden yet; after ReleaseSeedReservation
                -- _seedCommitted is 0 - still count _pendingPlant or we overfill one role.
                -- Optimistic off: in-ground seeds count at harvest success rate.
                local have = bag + ground
                if SM.EffectivePlantCredit then
                    have = tonumber(SM.EffectivePlantCredit(seedUid, bag, ground)) or have
                end
                local craftsHave = math.floor(have / perCraft)
                if craftsHave < 0 then
                    craftsHave = 0
                end
                local growable = SM.IsGrowableSpec and SM.IsGrowableSpec(spec) == true
                local isByproduct = SM.IsHarvestByproduct and SM.IsHarvestByproduct(spec) == true
                -- Remaining item short vs absolute demand, using in-flight credit (not stale
                -- demandRow.craftsShort alone - that ignores plants just issued).
                local absNeed = 0
                if type(demandRow) == "table" then
                    absNeed = tonumber(demandRow.absolute) or tonumber(demandRow.brewAbsolute) or 0
                end
                local itemShort = math.max(0, absNeed - have)
                local demandShort = itemShort
                snaps[#snaps + 1] = {
                    spec = spec,
                    specKey = specKey,
                    role = tostring(slot.role or SpecRole(spec)),
                    perCraft = perCraft,
                    seed = seed,
                    seedUid = seedUid,
                    plantUid = plantUid,
                    have = have,
                    craftsHave = craftsHave,
                    growable = growable == true,
                    isByproduct = isByproduct == true,
                    demandShort = demandShort,
                    itemShort = itemShort,
                    demandRow = demandRow,
                }
                -- Only demand-short growables set the lift floor (ignore buy-only and stocked plants).
                if growable == true and itemShort > 0 then
                    if minCrafts == nil or craftsHave < minCrafts then
                        minCrafts = craftsHave
                    end
                end
            end
        end
    end
    -- No growable demand-short on this watch -> hand off (buy/convert-only or fully stocked plants).
    if minCrafts == nil then
        return nil, "non-growable"
    end
    minCrafts = tonumber(minCrafts) or 0

    local plantable = {}
    local needsRefine = false
    local Refine = StockPiler.Refine
    for i = 1, #snaps do
        local s = snaps[i]
        if s.growable == true and (tonumber(s.itemShort) or 0) > 0 and s.craftsHave <= minCrafts then
            local seedUid = tonumber(s.seedUid) or 0
            local bag = OpaqueSeedCredit(seedUid, LiveSeedBag(seedUid))
            local committed = tonumber(Grow._seedCommitted[seedUid]) or 0
            local avail = bag - committed
            if seedUid > 0 and CanUseSeedUid(seedUid) and avail >= 1 then
                -- Upgrade Seed owns mid-rung climbs: do not potion_stock-plant a seed
                -- that is not the skill-matched seed for this mat (L150 Spumepetal was
                -- filling plots for L200 demand; Items.skillReq is often 0 on bag shells).
                local US = StockPiler.UpgradeSeed
                local underTier = false
                if US and US.IsEnabled and US.IsEnabled() == true and SM then
                    local plantUid = tonumber(s.plantUid) or 0
                    local matched = 0
                    if plantUid > 0 and SM.ResolveSeedUidForPlant then
                        matched = tonumber(SM.ResolveSeedUidForPlant(plantUid, s.spec)) or 0
                    end
                    if matched > 0 and seedUid ~= matched then
                        underTier = true
                    else
                        local needReq = tonumber(s.spec and s.spec.skillLevel) or 0
                        local seedReq = 0
                        local Inv = StockPiler.Inventory
                        local sample = Inv and Inv.GetSample and Inv.GetSample(seedUid)
                        if SM and SM.ItemSkillReq then
                            if type(sample) == "table" then
                                seedReq = tonumber(SM.ItemSkillReq(sample)) or 0
                            end
                            if seedReq <= 0 and StockPiler.Items and StockPiler.Items.GetByUid then
                                local row = StockPiler.Items.GetByUid(seedUid)
                                if type(row) == "table" then
                                    seedReq = tonumber(SM.ItemSkillReq(row)) or 0
                                end
                            end
                        elseif type(sample) == "table" then
                            seedReq = tonumber(sample.craftingSkillRequirement)
                                or tonumber(sample.skillReq) or 0
                        end
                        if needReq > 0 and seedReq > 0 and seedReq < needReq then
                            underTier = true
                        end
                    end
                end
                if underTier ~= true then
                    plantable[#plantable + 1] = s
                end
            else
                local refinable = 0
                if Refine and Refine.CountRefinablePlants then
                    refinable = tonumber(Refine.CountRefinablePlants(s.plantUid, s.spec)) or 0
                end
                if refinable > 0 then
                    needsRefine = true
                end
            end
        end
    end

    if #plantable <= 0 then
        if needsRefine then
            return nil, "refine-first"
        end
        return nil, "no-seed"
    end

    -- Among growable bottlenecks: cover remaining item short first (largest remaining),
    -- then fewest plants to next craft, then role, then diversify seed.
    local best = nil
    local bestRemain = -1
    local bestNeed = 999
    local bestRole = 99
    for i = 1, #plantable do
        local s = plantable[i]
        local remain = tonumber(s.itemShort) or 0
        local rem = s.have % s.perCraft
        local needToNext = (rem == 0) and s.perCraft or (s.perCraft - rem)
        if needToNext > remain then
            needToNext = remain
        end
        local role = RoleRank(s.role)
        local better = false
        if best == nil then
            better = true
        elseif remain > bestRemain then
            better = true
        elseif remain == bestRemain then
            if needToNext < bestNeed then
                better = true
            elseif needToNext == bestNeed then
                if role < bestRole then
                    better = true
                elseif role == bestRole
                    and (tonumber(s.seedUid) or 0) ~= (tonumber(Grow._lastPlantedSeedUid) or 0)
                    and (tonumber(best.seedUid) or 0) == (tonumber(Grow._lastPlantedSeedUid) or 0)
                then
                    better = true
                end
            end
        end
        if better then
            best = s
            bestRemain = remain
            bestNeed = needToNext
            bestRole = role
        end
    end
    if best == nil then
        return nil, "none"
    end

    local craftsShort = math.max(1, bestNeed)
    -- Optimistic off: plant enough seeds that expected successes cover the short.
    if SM.PlantingsForExpectedPlants then
        craftsShort = tonumber(SM.PlantingsForExpectedPlants(best.seedUid, craftsShort))
            or craftsShort
    end
    return {
        spec = best.spec,
        specKey = best.specKey,
        seed = best.seed or { uniqueID = best.seedUid },
        seedUid = best.seedUid,
        plantUid = best.plantUid,
        seedHave = OpaqueSeedCredit(best.seedUid, LiveSeedBag(best.seedUid)),
        plantable = craftsShort,
        deficit = tonumber(watch.deficit) or 0,
        craftsShort = craftsShort,
        role = best.role,
        plantReason = "potion_stock",
        plotCount = CountInGroundSeeds(best.seedUid),
        pickMode = "watch-lift",
        watchKey = watch.potionKey,
        watchName = watch.name,
        potionDeficit = tonumber(watch.deficit) or 0,
    }, nil
end

local function LogPlantPick(job)
    if type(job) ~= "table" then
        return
    end
    local key = string.format(
        "%s:%s:%s",
        tostring(job.watchKey or ""),
        tostring(job.seedUid or 0),
        tostring(job.role or "")
    )
    if Grow._lastPickLogKey == key then
        return
    end
    Grow._lastPickLogKey = key
    LogGrow(string.format(
        "pick watch=%s deficit=%s role=%s seedUid=%s",
        tostring(job.watchKey or "?"),
        tostring(job.potionDeficit or job.deficit or 0),
        tostring(job.role or "?"),
        tostring(job.seedUid or 0)
    ))
end

--- Published plan has a climb that is not being served.
--- upgrading_seed / need_seeds, or a short row whose seed line has no plot.
--- Cached for this frame so one Orch tick does not walk the rows three times.
--- Live status patches and garden syncs land on a later frame and get a new answer.
local function StuckClimbPending()
    local PS = StockPiler.PlanSnapshot
    local plan = PS and PS.Get and PS.Get() or nil
    local frame = tonumber(StockPiler.FrameCounter) or 0
    if frame > 0 and Grow._stuckClimbFrame == frame
        and Grow._stuckClimbPlan == plan and Grow._stuckClimbAnswer ~= nil
    then
        return Grow._stuckClimbAnswer == true
    end
    local answer = false
    local rows = type(plan) == "table" and plan.rows or nil
    if type(rows) == "table" then
        for i = 1, #rows do
            local row = rows[i]
            if type(row) == "table" then
                local key = tostring(row.statusKey or "")
                if key == "upgrading_seed" or key == "need_seeds" then
                    answer = true
                    break
                end
                if row.skillUp ~= true and row.addonOwned ~= true then
                    local gap = tonumber(row.bottleGap)
                    if gap == nil then
                        local target = tonumber(row.potionMin) or tonumber(row.target) or 0
                        local have = tonumber(row.potionHave) or tonumber(row.have) or 0
                        local craftable = tonumber(row.craftable) or 0
                        gap = math.max(0, target - have - craftable)
                    end
                    if (tonumber(gap) or 0) > 0 then
                        local sawSeed = false
                        local unplanted = false
                        local function consider(uid)
                            uid = tonumber(uid) or 0
                            if uid <= 0 then
                                return
                            end
                            sawSeed = true
                            if CountInGroundSeeds(uid) < 1 then
                                unplanted = true
                            end
                        end
                        consider(row.seedUid)
                        local slots = row.statusTipSlots
                        if type(slots) == "table" then
                            for s = 1, #slots do
                                local entry = slots[s]
                                if type(entry) == "table" then
                                    consider(entry.seedUid)
                                end
                            end
                        end
                        if sawSeed == true and unplanted == true then
                            answer = true
                            break
                        end
                    end
                end
            end
        end
    end
    if frame > 0 then
        Grow._stuckClimbFrame = frame
        Grow._stuckClimbPlan = plan
        Grow._stuckClimbAnswer = answer
    else
        Grow._stuckClimbFrame = nil
        Grow._stuckClimbAnswer = nil
    end
    return answer
end

--- True when a climb is stuck. Orchestrator uses this so refine-first yields
--- only to a climb that is actually blocked, not to every short watch.
function Grow.ShortClimbPending()
    return StuckClimbPending() == true
end

--- Nil plant answers retry only for a stuck climb with an empty plot.
--- A garden that is already growing the short watch keeps the nil.
local function ShortClimbRetryDue()
    if StuckClimbPending() ~= true then
        return false
    end
    if Grow.HasEmptyPlot() ~= true then
        return false
    end
    local now = 0
    if StockPiler.Util and StockPiler.Util.NowSec then
        now = tonumber(StockPiler.Util.NowSec()) or 0
    end
    local last = tonumber(Grow._shortClimbRetryAt) or 0
    if now > 0 and last > 0 and (now - last) < 2 then
        return false
    end
    if now > 0 then
        Grow._shortClimbRetryAt = now
    end
    return true
end

--- Idle SkillUp plant job. Independent of watch-demand cache (no-watch skill-up).
--- Plan rows already say nothing needs a seed. Avoid the demand / seed-line walk.
--- nil when there is no snapshot (caller must do the full pick).
local function PlanRowsLackPlantDemand()
    local PS = StockPiler.PlanSnapshot
    local plan = PS and PS.Get and PS.Get() or nil
    local rows = type(plan) == "table" and plan.rows or nil
    if type(rows) ~= "table" or #rows < 1 then
        return nil
    end
    local Watch = StockPiler.Watch
    if Watch and Watch.CountEnabledPlantWatches
        and (tonumber(Watch.CountEnabledPlantWatches()) or 0) > 0
    then
        return false
    end
    for i = 1, #rows do
        local row = rows[i]
        if type(row) == "table" then
            local isPlant = row.kind == "plant" or row.isPlantWatch == true
            if isPlant then
                local target = tonumber(row.target) or tonumber(row.potionMin) or 0
                local have = tonumber(row.have) or tonumber(row.potionHave) or 0
                if target > have then
                    return false
                end
            else
                -- Shared craftable covers bottleGap but AutoBrew will not brew those
                -- rows, so Cult still needs to grow contested mats.
                if row.craftableShared == true
                    or tostring(row.statusKey or "") == "ready_to_craft_shared"
                then
                    return false
                end
                local gap = tonumber(row.bottleGap)
                if gap == nil then
                    local target = tonumber(row.potionMin) or tonumber(row.target) or 0
                    local have = tonumber(row.potionHave) or 0
                    local craftable = tonumber(row.craftable) or 0
                    gap = math.max(0, target - have - craftable)
                end
                if (tonumber(gap) or 0) > 0 then
                    return false
                end
                if tostring(row.statusKey or "") == "need_seeds" then
                    return false
                end
            end
        end
    end
    return true
end

local function TrySkillUpPlantJob()
    local SkillUp = StockPiler.SkillUp
    if not (SkillUp and SkillUp.ShouldCultPlant and SkillUp.ShouldCultPlant() == true) then
        return nil
    end
    local job = SkillUp.PickPlantJob and SkillUp.PickPlantJob()
    if type(job) == "table" and (tonumber(job.seedUid) or 0) > 0 then
        LogPlantPick(job)
        return job
    end
    if StockPiler.Refine and StockPiler.Refine.MarkRefineDue then
        StockPiler.Refine.MarkRefineDue("skill-up")
    end
    if SkillUp.MaybeNotifyStall then
        SkillUp.MaybeNotifyStall()
    end
    return nil
end

--- Extra crafts beyond optimistic when brew outcome rate is known (else 0).
--- Planting-only: does not change Watch craftable or AutoBuy.
function Grow.EstimateBackfillCraftsExtra(recipe, potionUid, bottleDeficit)
    local RS = StockPiler.RecipeSpec
    bottleDeficit = math.max(0, tonumber(bottleDeficit) or 0)
    if bottleDeficit <= 0 or type(recipe) ~= "table" or type(RS) ~= "table" then
        return 0, 0
    end
    potionUid = tonumber(potionUid) or tonumber(recipe.outputUid) or 0
    if not RS.OutcomeSuccessRate or RS.OutcomeSuccessRate(recipe, potionUid) == nil then
        return 0, 0
    end
    local expected = 0
    if RS.ExpectedCraftsForDeficit then
        -- Drop secondary rate return so tonumber does not treat it as a base.
        local n = RS.ExpectedCraftsForDeficit(bottleDeficit, recipe, potionUid)
        expected = tonumber(n) or 0
    end
    local optimistic = 0
    if RS.CraftsNeededForDeficit then
        local n = RS.CraftsNeededForDeficit(bottleDeficit, recipe, potionUid)
        optimistic = tonumber(n) or 0
    end
    return math.max(0, expected - optimistic), expected
end

--- Bag seeds available for measured backfill (same pool as potion_stock lift).
--- A short buffer blocks only that seed line. Other lines still backfill.
--- Requiring surplus-above-cushion here left empty plots idle after lift already
--- spent down to the buffer floor. Fill-all is the stage that stays above the buffer.
local function EstimateBackfillSeedPlantable(seedUid)
    seedUid = tonumber(seedUid) or 0
    if seedUid <= 0 or not CanUseSeedUid(seedUid) then
        return 0
    end
    local bag = OpaqueSeedCredit(seedUid, LiveSeedBag(seedUid))
    local committed = tonumber(Grow._seedCommitted[seedUid]) or 0
    local free = bag - committed
    if free < 1 then
        return 0
    end
    return free
end

--- Upgrade Seed refine-first / empty-plot hold. Shared by the stocked-plan
--- path and the late backfill stage.
local function UpgradeSeedHoldsBackfill()
    local US = StockPiler.UpgradeSeed
    if not (US and US.IsEnabled and US.IsEnabled() == true) then
        return false
    end
    if US.NeedsRefineFirst and US.NeedsRefineFirst() == true then
        return true
    end
    if US.ShouldHoldEmptyPlots then
        local climb = US.StatusForWatch and US.StatusForWatch() or nil
        if type(climb) ~= "table" and US.GetActiveStatus then
            climb = US.GetActiveStatus()
        end
        if type(climb) == "table" and US.ShouldHoldEmptyPlots(climb) == true then
            return true
        end
    end
    return false
end

local function SeedCommitKey()
    local parts = {}
    local committed = Grow._seedCommitted
    if type(committed) == "table" then
        for uid, n in pairs(committed) do
            local count = tonumber(n) or 0
            if count > 0 then
                parts[#parts + 1] = tostring(uid) .. ":" .. tostring(count)
            end
        end
    end
    if #parts > 1 then
        table.sort(parts)
    end
    return table.concat(parts, ",")
end

--- Inputs that can change an estimate-backfill answer. A cached nil is
--- re-probed only when this key moves.
EstimateBackfillStateKey = function()
    local Inv = StockPiler.Inventory
    local snap = Inv and Inv.GetSnapGen and tonumber(Inv.GetSnapGen()) or 0
    local PS = StockPiler.PlanSnapshot
    local plan = PS and PS.Get and PS.Get()
    local planGen = type(plan) == "table" and tonumber(plan.planGen) or 0
    local RS = StockPiler.RecipeSpec
    local stats = RS and RS.GetRecipeStatsGen and tonumber(RS.GetRecipeStatsGen()) or 0
    local SM = StockPiler.SeedMap
    local harvest = 0
    if SM and SM.GetHarvestStatsGen then
        harvest = tonumber(SM.GetHarvestStatsGen()) or 0
    elseif RS and RS.GetHarvestStatsGen then
        harvest = tonumber(RS.GetHarvestStatsGen()) or 0
    elseif SM and SM._harvestStatsGen ~= nil then
        harvest = tonumber(SM._harvestStatsGen) or 0
    end
    local Refine = StockPiler.Refine
    local bufferShort = Refine and Refine.HasAnyBufferShort and Refine.HasAnyBufferShort() == true
    local bufferPending = Refine and Refine.HasPendingBufferRefine
        and Refine.HasPendingBufferRefine() == true
    local empty = Grow.HasEmptyPlot and Grow.HasEmptyPlot() == true
    local hold = UpgradeSeedHoldsBackfill()
    local WatchOpt = StockPiler.Watch
    local optimistic = WatchOpt and WatchOpt.IsOptimisticOutcomeEstimate
        and WatchOpt.IsOptimisticOutcomeEstimate() == true
    return table.concat({
        tostring(snap),
        tostring(planGen),
        tostring(stats),
        tostring(harvest),
        tostring(tonumber(Grow._invalidateGen) or 0),
        tostring(tonumber(Grow._upgradeInvalidateGen) or 0),
        SeedCommitKey(),
        empty and "1" or "0",
        bufferShort and "1" or "0",
        bufferPending and "1" or "0",
        hold and "1" or "0",
        optimistic and "1" or "0",
    }, "|")
end

--- Nil plant-job cache: re-probe only when backfill inputs changed.
--- Fill-all runs with Optimistic off, so a toggle must move the key too.
--- The 2s guard rate-limits those re-probes.
local function EstimateBackfillRetryDue()
    if Grow.HasEmptyPlot and Grow.HasEmptyPlot() ~= true then
        return false
    end
    local key = EstimateBackfillStateKey()
    if key == Grow._estimateBackfillKey then
        return false
    end
    local now = NowSec()
    local last = tonumber(Grow._estimateBackfillRetryAt) or 0
    if now > 0 and last > 0 and (now - last) < 2 then
        return false
    end
    if now > 0 then
        Grow._estimateBackfillRetryAt = now
    end
    return true
end

--- Seed buffer size. Zero when the buffer is off, so fill-all may use the bag.
local function SeedBufferFloor()
    local Watch = StockPiler.Watch
    if not (Watch and Watch.IsSeedBufferEnabled and Watch.IsSeedBufferEnabled() == true) then
        return 0
    end
    local n = Watch.GetSeedBufferMin and tonumber(Watch.GetSeedBufferMin()) or 5
    if n < 0 then
        n = 0
    end
    return n
end

--- True only for this seed's buffer line. A different short line does not block it.
--- Refine.GetSeedBudget headroom is max(0, buffer - credit): seeds still missing
--- before the line reaches the buffer. headroom > 0 means this line is short.
local function BufferLineShort(seedUid)
    local floor = SeedBufferFloor()
    if floor <= 0 then
        return false
    end
    seedUid = tonumber(seedUid) or 0
    if seedUid <= 0 then
        return true
    end
    local Refine = StockPiler.Refine
    if Refine and Refine.GetSeedBudget then
        local budget = Refine.GetSeedBudget(seedUid)
        if type(budget) == "table" and budget.headroom ~= nil then
            return (tonumber(budget.headroom) or 0) > 0
        end
    end
    return BufferCredit(seedUid) < floor
end

--- Known harvest success strictly below 1. Unknown and perfect rates are nil.
--- Does not require brew samples. HarvestSuccessRate keeps its own sample floor.
local function HarvestRate(seedUid)
    local SM = StockPiler.SeedMap
    if not (SM and SM.HarvestSuccessRate) then
        return nil
    end
    -- Drop extras (successes, attempts, fails): tonumber(f()) would use
    -- successes as the base and throw "base out of range".
    local rate = SM.HarvestSuccessRate(seedUid)
    rate = tonumber(rate)
    if rate == nil or rate <= 0 or rate >= 1 then
        return nil
    end
    return rate
end

local function HarvestLossOnUids(uids)
    if type(uids) ~= "table" then
        return false
    end
    for i = 1, #uids do
        if HarvestRate(uids[i]) ~= nil then
            return true
        end
    end
    return false
end

--- Plots to expect `plants` harvested items. Uses SeedMap when it is present.
local function PlotsForPlants(seedUid, plants)
    plants = math.max(0, math.floor((tonumber(plants) or 0) + 0.5))
    if plants <= 0 then
        return 0
    end
    local SM = StockPiler.SeedMap
    if SM and SM.PlantingsForExpectedPlants then
        local n = tonumber(SM.PlantingsForExpectedPlants(seedUid, plants, { force = true }))
        if n ~= nil then
            return math.max(0, n)
        end
    end
    local rate = HarvestRate(seedUid)
    if rate == nil then
        return plants
    end
    return math.max(plants, math.ceil(plants / rate))
end

--- In-ground plots of every seed that grows this plant, discounted by harvest rate.
local function VariantGroundHave(uids)
    local have = 0
    if type(uids) ~= "table" then
        return 0
    end
    for i = 1, #uids do
        local uid = uids[i]
        local n = CountSeedPlotCredit(uid)
        if n > 0 then
            local rate = HarvestRate(uid)
            if rate ~= nil then
                have = have + (n * rate)
            else
                have = have + n
            end
        end
    end
    return have
end

local function CollectSeedUids(SM, plantUid, primaryUid)
    local list, seen = {}, {}
    local function add(uid)
        uid = tonumber(uid) or 0
        if uid <= 0 or seen[uid] then
            return
        end
        seen[uid] = true
        list[#list + 1] = uid
    end
    add(primaryUid)
    if plantUid > 0 and SM and SM.GetSeedUidsForPlant then
        local more = SM.GetSeedUidsForPlant(plantUid)
        if type(more) == "table" then
            for i = 1, #more do
                add(more[i])
            end
        end
    end
    return list
end

local function SpecKeyOf(spec)
    local MS = StockPiler.MaterialSpec
    if MS and MS.Key then
        local key = MS.Key(spec)
        if key ~= nil and tostring(key) ~= "" then
            return tostring(key)
        end
    end
    if MS and MS.ProductKey then
        local key = MS.ProductKey(spec)
        if key ~= nil and tostring(key) ~= "" then
            return tostring(key)
        end
    end
    return ""
end

--- Brew-rate crafts. Unknown brew rate uses the plain optimistic count and
--- reports no brew-loss extra. Harvest loss is applied later, without this.
local function MeasuredCraftCounts(RS, recipe, potionUid, deficit)
    local extra, expected = Grow.EstimateBackfillCraftsExtra(recipe, potionUid, deficit)
    extra = math.max(0, tonumber(extra) or 0)
    expected = math.max(0, tonumber(expected) or 0)
    local optimistic = 0
    if RS and RS.CraftsNeededForDeficit then
        optimistic = math.max(0, tonumber(RS.CraftsNeededForDeficit(deficit, recipe, potionUid)) or 0)
    else
        optimistic = math.max(0, tonumber(deficit) or 0)
    end
    if expected <= 0 then
        expected = optimistic
        extra = 0
    end
    return extra, expected, optimistic
end

local function UnionSeedUids(into, extra)
    local seen = {}
    for i = 1, #into do
        seen[into[i]] = true
    end
    for i = 1, #extra do
        if not seen[extra[i]] then
            seen[extra[i]] = true
            into[#into + 1] = extra[i]
        end
    end
end

--- Per-plant need summed across every watched recipe. Bag and ground are not
--- subtracted here. Cached for the rest of this PickPlantCandidate call.
local function AggregateBackfillPlants(SM, RS, watches)
    local watchArg = watches
    if Grow._bfScratch ~= nil and Grow._bfScratchWatch == watchArg then
        return Grow._bfScratch
    end
    local list, byKey = {}, {}
    if type(watches) ~= "table" then
        watches = CollectPlantWatchOrder(RS)
    end
    if type(watches) == "table" then
        for w = 1, #watches do
            local watch = watches[w]
            if type(watch) == "table" and type(watch.recipe) == "table" then
                local recipe = watch.recipe
                if RS.HydrateRecipeSlots then
                    RS.HydrateRecipeSlots(recipe)
                end
                local potionUid = tonumber(recipe.outputUid) or 0
                local deficit = tonumber(watch.deficit) or 0
                local extra, expected = MeasuredCraftCounts(
                    RS, recipe, potionUid, deficit
                )
                local slots = recipe.slots
                if type(slots) == "table" then
                    for i = 1, #slots do
                        local slot = slots[i]
                        if type(slot) == "table" then
                            local spec = slot.spec
                            if type(spec) ~= "table" and RS.ResolveSlotSpec then
                                spec = RS.ResolveSlotSpec(slot)
                            end
                            if type(spec) == "table"
                                and SM.IsGrowableSpec and SM.IsGrowableSpec(spec) == true
                                and not (SM.IsHarvestByproduct and SM.IsHarvestByproduct(spec) == true)
                            then
                                local perCraft = 1
                                if RS.EffectiveSpecPerCraft then
                                    perCraft = math.max(1, tonumber(RS.EffectiveSpecPerCraft(slot, slots)) or 1)
                                else
                                    perCraft = math.max(1, tonumber(slot.perCraft) or 1)
                                end
                                local seed, seedUid, plantUid = ResolveSeedForLiftSpec(spec, SM, nil)
                                seedUid = tonumber(seedUid) or 0
                                plantUid = tonumber(plantUid) or 0
                                local uids = CollectSeedUids(SM, plantUid, seedUid)
                                if #uids >= 1 then
                                    local key
                                    if plantUid > 0 then
                                        key = "p:" .. tostring(plantUid)
                                    else
                                        local specKey = SpecKeyOf(spec)
                                        if specKey ~= "" then
                                            key = "k:" .. specKey
                                        else
                                            key = "s:" .. tostring(uids[1])
                                        end
                                    end
                                    local row = byKey[key]
                                    if type(row) ~= "table" then
                                        row = {
                                            spec = spec,
                                            specKey = SpecKeyOf(spec),
                                            seed = seed,
                                            seedUid = uids[1],
                                            plantUid = plantUid,
                                            seedUids = uids,
                                            need = 0,
                                            brewLoss = false,
                                            watchKey = watch.potionKey,
                                            watchName = watch.name,
                                            potionDeficit = deficit,
                                        }
                                        byKey[key] = row
                                        list[#list + 1] = row
                                    else
                                        UnionSeedUids(row.seedUids, uids)
                                        if deficit > (tonumber(row.potionDeficit) or 0) then
                                            row.watchKey = watch.potionKey
                                            row.watchName = watch.name
                                            row.potionDeficit = deficit
                                        end
                                    end
                                    row.need = row.need + (expected * perCraft)
                                    if extra >= 1 then
                                        row.brewLoss = true
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    Grow._bfScratch = list
    Grow._bfScratchWatch = watchArg
    return list
end

--- Spare bag seeds above the buffer. Never buys and never spends the cushion.
local function FillAllSpare(seedUid)
    seedUid = tonumber(seedUid) or 0
    if seedUid <= 0 or BufferLineShort(seedUid) or not CanUseSeedUid(seedUid) then
        return 0
    end
    local bag = OpaqueSeedCredit(seedUid, LiveSeedBag(seedUid))
    local committed = tonumber(Grow._seedCommitted[seedUid]) or 0
    local spare = bag - committed - SeedBufferFloor()
    if spare < 1 then
        return 0
    end
    return spare
end

--- Prefer the resolved seed. Any other bag seed that grows the plant is accepted.
--- spareOnly: fill-all (above the buffer). Otherwise measured backfill.
local function ChooseBackfillSeed(uids, spareOnly)
    local function amount(uid)
        if BufferLineShort(uid) then
            return 0
        end
        if spareOnly == true then
            return FillAllSpare(uid)
        end
        return EstimateBackfillSeedPlantable(uid)
    end
    if type(uids) ~= "table" or #uids < 1 then
        return 0, 0
    end
    local primary = uids[1]
    local n = amount(primary)
    if n >= 1 then
        return primary, n
    end
    local bestUid, bestN = 0, 0
    for i = 2, #uids do
        local have = amount(uids[i])
        if have > bestN then
            bestN = have
            bestUid = uids[i]
        end
    end
    if bestN >= 1 then
        return bestUid, bestN
    end
    return 0, 0
end

local function RowHasMeasuredLoss(row)
    if type(row) ~= "table" then
        return false
    end
    if row.brewLoss == true then
        return true
    end
    return HarvestLossOnUids(row.seedUids)
end

local function BackfillStageOpen()
    local Watch = StockPiler.Watch
    if not (Watch and Watch.IsOptimisticOutcomeEstimate
        and Watch.IsOptimisticOutcomeEstimate() == true)
    then
        return false
    end
    if UpgradeSeedHoldsBackfill() then
        return false
    end
    if Grow.HasEmptyPlot and Grow.HasEmptyPlot() ~= true then
        return false
    end
    return true
end

--- Fill-all does not require Optimistic. Upgrade Seed hold and an empty plot
--- still apply. The stocked path also skips this while a climb or buffer
--- refill is pending, so that work keeps the plots.
local function FillAllStageOpen()
    if UpgradeSeedHoldsBackfill() then
        return false
    end
    if Grow.HasEmptyPlot and Grow.HasEmptyPlot() ~= true then
        return false
    end
    return true
end

--- Optimistic ON: plant the measured brew/harvest shortfall after primary
--- demand is met. Harvest loss counts even when the brew rate is unknown or
--- perfect. Need is summed per plant before bag and ground are subtracted.
--- Nil when Optimistic is off, nothing has a measured loss, or no seed is plantable.
local function PickEstimateBackfillCandidate(SM, RS, watches)
    if BackfillStageOpen() ~= true or type(RS) ~= "table" or type(SM) ~= "table" then
        return nil
    end
    local plants = AggregateBackfillPlants(SM, RS, watches)
    local best, bestPlots = nil, -1
    for i = 1, #plants do
        local row = plants[i]
        -- Plantable seed before any bag-plant scan. No free seed skips that count.
        local seedUid, plantable = ChooseBackfillSeed(row.seedUids, false)
        if plantable >= 1 and RowHasMeasuredLoss(row) then
            local bagPlants = 0
            if RS.CountItemsMatchingSpec then
                bagPlants = tonumber(RS.CountItemsMatchingSpec(row.spec)) or 0
            end
            local have = bagPlants + VariantGroundHave(row.seedUids)
            local raw = (tonumber(row.need) or 0) - have
            local itemShort = 0
            if raw > 0 then
                itemShort = math.ceil(raw - 1e-9)
            end
            if itemShort >= 1 then
                local plots = PlotsForPlants(seedUid, itemShort)
                if plots > bestPlots then
                    bestPlots = plots
                    local seed = row.seed
                    if type(seed) ~= "table" or (tonumber(seed.uniqueID) or 0) ~= seedUid then
                        seed = { uniqueID = seedUid, plantUid = row.plantUid }
                    end
                    best = {
                        spec = row.spec,
                        specKey = row.specKey or "",
                        seed = seed,
                        seedUid = seedUid,
                        plantUid = tonumber(row.plantUid) or 0,
                        seedHave = OpaqueSeedCredit(seedUid, LiveSeedBag(seedUid)),
                        plantable = math.min(plantable, plots),
                        deficit = plots,
                        craftsShort = math.min(plantable, plots),
                        role = SpecRole(row.spec),
                        plantReason = "estimate_backfill",
                        pickMode = "estimate_backfill",
                        watchKey = row.watchKey,
                        watchName = row.watchName,
                        potionDeficit = row.potionDeficit,
                    }
                end
            end
        end
    end
    return best
end

--- After measured backfill: keep planting spare bag seeds for watched recipes
--- until every free plot is full. Runs with Optimistic on or off.
--- A measured loss is not required. Need only steers the spread; a satisfied
--- watch (need 0) still gets weight 1. One plot per job so the round-robin
--- actually alternates. craftsShort stays 0 so this is not a buy.
local function PickFillAllCandidate(SM, RS, watches)
    if FillAllStageOpen() ~= true or type(RS) ~= "table" or type(SM) ~= "table" then
        return nil
    end
    -- Demand is still cold: lift has not run. Do not spend the plots first.
    if Grow._plantDemandCold == true then
        return nil
    end
    -- Include satisfied watches. The passed list is the deficit-only order.
    if type(watches) ~= "table" then
        watches = nil
    end
    local fillWatches = CollectPlantWatchOrder(RS, { includeStocked = true })
    if type(fillWatches) ~= "table" or #fillWatches < 1 then
        fillWatches = watches
    end
    local plants = AggregateBackfillPlants(SM, RS, fillWatches)
    local active, parts = {}, {}
    for i = 1, #plants do
        local row = plants[i]
        local weight = tonumber(row.need) or 0
        if weight < 1 then
            weight = 1
        end
        local seedUid, spare = ChooseBackfillSeed(row.seedUids, true)
        if spare >= 1 then
            active[#active + 1] = {
                row = row,
                seedUid = seedUid,
                spare = spare,
                weight = weight,
            }
            parts[#parts + 1] = tostring(seedUid) .. ":" .. tostring(weight)
        end
    end
    if #active < 1 then
        return nil
    end
    if #parts > 1 then
        table.sort(parts)
    end
    local fp = table.concat(parts, ",")
    if fp ~= Grow._fillAllFp then
        Grow._fillAllCredit = {}
        Grow._fillAllFp = fp
        Grow._fillAllArmed = nil
    end
    if #active > 1 then
        table.sort(active, function(a, b)
            return a.seedUid < b.seedUid
        end)
    end
    local credits = Grow._fillAllCredit
    if type(credits) ~= "table" then
        credits = {}
    end
    -- Preview the next step. CommitFillAllSpread copies it only after a plant.
    local preview = {}
    local total = 0
    for i = 1, #active do
        total = total + active[i].weight
        local uid = active[i].seedUid
        preview[uid] = (tonumber(credits[uid]) or 0) + active[i].weight
    end
    local best, bestCredit = nil, nil
    for i = 1, #active do
        local cand = active[i]
        local credit = preview[cand.seedUid]
        if best == nil or credit > bestCredit then
            best = cand
            bestCredit = credit
        end
    end
    preview[best.seedUid] = bestCredit - total
    Grow._fillAllArmed = {
        seedUid = best.seedUid,
        credits = preview,
        fp = fp,
    }
    local row = best.row
    local seedUid = best.seedUid
    return {
        spec = row.spec,
        specKey = row.specKey or "",
        seed = { uniqueID = seedUid, plantUid = row.plantUid },
        seedUid = seedUid,
        plantUid = tonumber(row.plantUid) or 0,
        seedHave = OpaqueSeedCredit(seedUid, LiveSeedBag(seedUid)),
        -- One plot. IssuePlantOne plants a single seed; a larger plantable
        -- would let one seed take every remaining plot before the cursor moves.
        plantable = 1,
        deficit = best.weight,
        craftsShort = 0,
        role = SpecRole(row.spec),
        plantReason = "fill_all",
        pickMode = "fill_all",
        watchKey = row.watchKey,
        watchName = row.watchName,
        potionDeficit = row.potionDeficit,
    }
end

--- Apply one weighted-round-robin step after a fill-all seed is actually planted.
--- Picks alone only arm the step, so a repeated pick does not skew the spread.
function Grow.CommitFillAllSpread(seedUid)
    seedUid = tonumber(seedUid) or 0
    local armed = Grow._fillAllArmed
    if type(armed) ~= "table" or (tonumber(armed.seedUid) or 0) ~= seedUid then
        return
    end
    if armed.fp ~= Grow._fillAllFp then
        return
    end
    if type(armed.credits) == "table" then
        Grow._fillAllCredit = armed.credits
    end
    Grow._fillAllArmed = nil
end

function Grow.PickPlantCandidate()
    -- One recipe walk per pick. Measured backfill and fill-all share it.
    -- The chosen job stays cached until the plant queue is invalidated, so
    -- idle frames do not walk watches again.
    Grow._bfScratch = nil
    Grow._bfScratchWatch = nil
    local Perf = StockPiler.Perf
    if Perf and Perf.Begin then
        Perf.Begin("PickPlantCandidate")
    end
    local function done(job)
        if Perf and Perf.End then
            Perf.End("PickPlantCandidate")
        end
        return job
    end
    -- Early nils (settling, idle plan, refine-first) are real "no job" answers.
    -- Only a cold potion-demand cache must stay uncached.
    Grow._plantDemandCold = false
    ClampSeedCommitsToBag()
    local Sch = StockPiler.Scheduler
    if Sch and Sch.IsSessionSettling and Sch.IsSessionSettling() == true then
        return done(nil)
    end
    local Inv = StockPiler.Inventory
    if Inv and Inv.IsReady and Inv.IsReady() ~= true then
        return done(nil)
    end
    local RS = StockPiler.RecipeSpec
    local SM = StockPiler.SeedMap
    if type(RS) ~= "table" or type(SM) ~= "table"
        or not SM.IsGrowableSpec or not SM.ResolveSeedForSpec
    then
        return done(nil)
    end

    -- Stocked plan: no bottle gap, no plant watch, no fresh upgrade target.
    -- Do not bag-walk demand or seed lines, and do not queue WarmHave.
    if Perf and Perf.Mark then
        Perf.Mark("PickPlant.lackDemand")
    end
    if PlanRowsLackPlantDemand() == true then
        -- Measured loss stays ahead of SkillUp. SkillUp then takes the plots
        -- it still wants. Fill-all uses only what is left.
        -- Upgrade Seed hold lives inside both pickers (late path too).
        local USIdle = StockPiler.UpgradeSeed
        local bf = PickEstimateBackfillCandidate(SM, RS, nil)
        if type(bf) == "table" and (tonumber(bf.seedUid) or 0) > 0 then
            LogPlantPick(bf)
            return done(bf)
        end
        local climbPending = USIdle and USIdle.FreshTargetsPending and USIdle.FreshTargetsPending() == true
        local RefineEarly = StockPiler.Refine
        local bufferPending = RefineEarly and RefineEarly.PeekFreshBufferPending
            and RefineEarly.PeekFreshBufferPending() == true
        if Grow.HasEmptyPlot and Grow.HasEmptyPlot() == true then
            local skillJob = TrySkillUpPlantJob()
            if type(skillJob) == "table" then
                return done(skillJob)
            end
        end
        -- A short buffer or a fresh climb still needs the full path. Fill-all
        -- would take the empty plots and starve that work.
        if climbPending ~= true and bufferPending ~= true then
            local fill = PickFillAllCandidate(SM, RS, nil)
            if type(fill) == "table" and (tonumber(fill.seedUid) or 0) > 0 then
                LogPlantPick(fill)
                return done(fill)
            end
            return done(nil)
        end
    end

    -- Upgrade Seed refine-first: skip BuildBalancedSpecDemand (WarmHave.miss) -
    -- orch trails showed PickPlantCandidate + CollectIntents on every refine tick.
    local US = StockPiler.UpgradeSeed
    if US and US.IsEnabled and US.IsEnabled() == true then
        if US.NeedsRefineFirst and US.NeedsRefineFirst() == true then
            if StockPiler.Refine and StockPiler.Refine.MarkRefineDue then
                StockPiler.Refine.MarkRefineDue("upgrade-seed")
            end
            return done(nil)
        end
    end

    -- Never sync WarmHave.miss on Orch frames - cacheOnly + FrameWork prewarm.
    if Perf and Perf.Mark then
        Perf.Mark("PickPlant.demand")
    end
    local demand = RS.BuildBalancedSpecDemand
        and RS.BuildBalancedSpecDemand({ cacheOnly = true })
        or nil
    if type(demand) ~= "table" then
        -- Cold _demandCache is not "nothing to plant". Skip only the potion
        -- lift loop and still run buffer, Upgrade Seed, plant_stock, SkillUp.
        Grow._plantDemandCold = true
        local SchHold = StockPiler.Scheduler
        if SchHold and SchHold.RequestCachePrewarm then
            SchHold.RequestCachePrewarm("pick-plant-cold")
        end
        demand = nil
    end
    if Perf and Perf.Mark then
        Perf.Mark("PickPlant.watchOrder")
    end
    local watches = CollectPlantWatchOrder(RS)
    local maxGap = 0
    for i = 1, #watches do
        local g = tonumber(watches[i].bottleGap) or 0
        if g > maxGap then
            maxGap = g
        end
    end
    local needsRefine = false
    if Grow._plantDemandCold ~= true then
        if Perf and Perf.Mark then
            Perf.Mark("PickPlant.liftLoop")
        end
        for i = 1, #watches do
            local watch = watches[i]
            local job, why = PickCraftableLiftJobForWatch(watch, SM, RS, demand)
            if type(job) == "table" then
                LogPlantPick(job)
                return done(job)
            end
            if why == "refine-first" then
                -- Focus watch has plants to convert - idle plots until refine, do not fill
                -- lower-gap watches while those seeds are pending.
                needsRefine = true
                break
            end
            -- no-seed / non-growable -> fall back to next watch (lower bottleGap OK).
            -- Bottle-gap order already preferred focus; empty plots should not idle when
            -- another watch has plantable seeds.
        end
        if needsRefine then
            return done(nil)
        end
    end

    -- Upgrade Seed: climb lower family rungs toward short watch mats (before buffer /
    -- SkillUp). Must run for plant-only watches too - gating on potion #watches
    -- skipped Taut Gobswort while SkillUp filled plots with spiderfrond (3010015).
    if US and US.IsEnabled and US.IsEnabled() == true then
        local uj = US.PickPlantJob and US.PickPlantJob() or nil
        if type(uj) == "table" and (tonumber(uj.seedUid) or 0) > 0 then
            LogPlantPick(uj)
            return done(uj)
        end
        -- Climb still progressing: hold only when no upgrade target has
        -- plantable seeds or refinable plants (climbing/need_buy must not
        -- starve another genus's refine or plant).
        local climb = US.StatusForWatch and US.StatusForWatch() or nil
        if type(climb) ~= "table" and US.GetActiveStatus then
            climb = US.GetActiveStatus()
        end
        if type(climb) == "table" then
            local why = tostring(climb.why or "")
            if why == "need_cult" then
                if US.MaybeNotifyStall then
                    US.MaybeNotifyStall()
                end
                -- fall through - cannot climb further until Cult rises
            elseif US.ShouldHoldEmptyPlots and US.ShouldHoldEmptyPlots(climb) == true then
                if US.MaybeNotifyStall then
                    US.MaybeNotifyStall()
                end
                return done(nil)
            elseif US.MaybeNotifyStall then
                US.MaybeNotifyStall()
            end
        elseif US.MaybeNotifyStall then
            US.MaybeNotifyStall()
        end
    end

    if type(demand) == "table" and PotionStockNeedsRefineFirst(demand, SM) then
        return done(nil)
    end

    local Watch = StockPiler.Watch
    local lines = {}
    local focusGap = maxGap
    if Watch and Watch.IsSeedBufferEnabled and Watch.IsSeedBufferEnabled() == true
        and RS.CollectAutoGrowSeedLines
    then
        lines = RS.CollectAutoGrowSeedLines() or {}
        if focusGap <= 0 then
            for i = 1, #watches do
                local d = tonumber(watches[i].deficit) or 0
                if d > focusGap then
                    focusGap = d
                end
            end
        end
        local best = PickBufferGrowCandidate(lines, SM, nil, demand, focusGap)
        if best ~= nil then
            best.pickMode = "buffer"
            LogPlantPick(best)
            return done(best)
        end
        -- focusGap > 0 with no buffer job: do NOT idle here. plant_stock is soft-gated
        -- (buy/brew shorts do not block); SkillUp remains gated by ShouldCultPlant.
    elseif #watches > 0 then
        -- Buffer off, watches still short: same fall-through to plant_stock / SkillUp.
    end

    local best = PickPlantStockCandidate(SM)
    if best ~= nil then
        best.pickMode = "plant_stock"
        LogPlantPick(best)
        return done(best)
    end
    best = PickSurplusCandidate(lines)
    if best ~= nil then
        best.pickMode = "surplus"
        LogPlantPick(best)
        return done(best)
    end

    -- Optimistic empty-plot backfill: measured brew/harvest shortfall only.
    -- Still ahead of SkillUp, same as the stocked-plan path.
    best = PickEstimateBackfillCandidate(SM, RS, watches)
    if best ~= nil then
        LogPlantPick(best)
        return done(best)
    end

    -- SkillUp seed jobs take free plots before spare-seed fill-all.
    local skillJob = TrySkillUpPlantJob()
    if type(skillJob) == "table" then
        return done(skillJob)
    end

    -- Spare seeds above the buffer fill every plot SkillUp did not use.
    -- This job is not demand and does not buy seeds.
    best = PickFillAllCandidate(SM, RS, watches)
    if best ~= nil then
        LogPlantPick(best)
        return done(best)
    end
    return done(nil)
end

function Grow.GetPlantJob()
    local Sch = StockPiler.Scheduler
    if Sch and Sch.IsSessionSettling and Sch.IsSessionSettling() == true then
        return nil
    end
    -- Cache hits for both a real job and a probed nil (no plantable work).
    -- Without nil-cache, idle AutoGrow ticks re-ran PickPlantCandidate every 5s.
    if Grow._plantQueueDirty ~= true and Grow._plantJobProbed == true then
        local cached = Grow._cachedPlantJob
        local backfillStale = false
        if type(cached) == "table" and (tonumber(cached.seedUid) or 0) > 0 then
            -- Real job: do not deep-copy demand just to confirm the cache.
            -- Measured backfill is Optimistic-only. Fill-all is not. Either
            -- answer goes stale when Optimistic toggles, so re-pick then.
            local reason = tostring(cached.plantReason or "")
            if reason == "estimate_backfill" or reason == "fill_all" then
                local key = EstimateBackfillStateKey and EstimateBackfillStateKey() or ""
                if key ~= Grow._estimateBackfillKey then
                    -- Same 2s guard as a cached nil. A chattering key must not
                    -- re-walk the watches on every frame. A full garden re-picks
                    -- once so the stale job does not stick.
                    local due = true
                    if Grow.HasEmptyPlot and Grow.HasEmptyPlot() == true then
                        due = EstimateBackfillRetryDue() == true
                    end
                    if due then
                        backfillStale = true
                    end
                end
            end
            if backfillStale ~= true then
                return cached
            end
        end
        -- Nil-cache must not hide SkillUp when plots are empty (no watch demand).
        local SkillUp = StockPiler.SkillUp
        local skillUpIdle = SkillUp and SkillUp.ShouldCultPlant and SkillUp.ShouldCultPlant() == true
            and Grow.HasEmptyPlot and Grow.HasEmptyPlot() == true
        -- A new published plan re-probes a nil once. The same plan keeps it.
        local nilPlan = StockPiler.PlanSnapshot and StockPiler.PlanSnapshot.Get
            and StockPiler.PlanSnapshot.Get()
        local nilGen = type(nilPlan) == "table" and tonumber(nilPlan.planGen) or 0
        -- A nil cached while demand was warm must not hide plant_stock once
        -- InvalidateFocusCaches drops _demandCache. Re-probe until it warms.
        local demandColdNow = false
        local RSNow = StockPiler.RecipeSpec
        if RSNow and RSNow.BuildBalancedSpecDemand then
            demandColdNow = type(RSNow.BuildBalancedSpecDemand({ cacheOnly = true })) ~= "table"
        end
        if demandColdNow ~= true and Grow._plantNilPlanGen == nilGen then
            -- A stuck climb with an empty plot retries even while fill-blocked.
            -- A garden already growing the short watch keeps the nil.
            local retryShort = ShortClimbRetryDue()
            local retryEstimate = EstimateBackfillRetryDue()
            if skillUpIdle ~= true and retryShort ~= true and retryEstimate ~= true then
                return cached
            end
            if retryShort == true and Grow._upgradeInvalidateGen ~= nilGen then
                Grow._upgradeInvalidateGen = nilGen
                local US = StockPiler.UpgradeSeed
                if US and US.FreshTargetsPending and US.FreshTargetsPending() ~= true
                    and US.InvalidateUpgradeTargetsCache
                then
                    US.InvalidateUpgradeTargetsCache()
                end
            end
        end
    end
    -- PickPlantCandidate already ends on SkillUp. Do not replay it here:
    -- refine-first and Upgrade Seed holds return nil on purpose.
    local job = Grow.PickPlantCandidate()
    Grow._plantPickFrame = tonumber(StockPiler.FrameCounter) or 0
    if job == nil and Grow._plantDemandCold == true then
        -- Do not pin this nil to planGen. Potion lift must be picked on the
        -- next call once _demandCache is a table, with no plan rebuild.
        Grow._cachedPlantJob = nil
        Grow._plantNilPlanGen = nil
        Grow._plantJobProbed = false
        Grow._plantQueueDirty = false
        return nil
    end
    Grow.MarkPlantJobProbed(job)
    return job
end

--- True when GetPlantJob ran PickPlantCandidate on this frame (not a nil/job cache hit).
function Grow.PickedThisFrame()
    local frame = tonumber(StockPiler.FrameCounter) or 0
    return frame > 0 and Grow._plantPickFrame == frame
end

function Grow.IssuedThisFrame()
    local frame = tonumber(StockPiler.FrameCounter) or 0
    return frame > 0 and Grow._engineIssueFrame == frame
end

--- Cold PickPlantCandidate and PlantSeed were one ~70ms frame. Defer the
--- engine call to a later frame. A cold pick on a later frame still issues,
--- so a garden invalidate cannot stall planting.
function Grow.ShouldDeferPlantIssue()
    if Grow.PickedThisFrame() ~= true then
        return false
    end
    local frame = tonumber(StockPiler.FrameCounter) or 0
    local deferred = tonumber(Grow._deferPlantFrame) or 0
    if deferred > 0 and deferred ~= frame then
        return false
    end
    Grow._deferPlantFrame = frame
    return true
end

function Grow.PeekSeedsForNextPlant()
    if Grow._plantQueueDirty == true then
        return false, "dirty"
    end
    local job = Grow._cachedPlantJob
    if type(job) == "table" and (tonumber(job.seedUid) or 0) > 0 then
        return true, job
    end
    if Grow._plantJobProbed == true and Grow._cachedPlantJob == nil then
        return false, "none"
    end
    if Grow._plantQueueDirty ~= true and Grow._cachedPlantJob == nil then
        return false, "none"
    end
    return false, "unprobed"
end

function Grow.HasSeedsForNextPlant()
    local job = Grow.GetPlantJob()
    return type(job) == "table" and (tonumber(job.seedUid) or 0) > 0
end

function Grow.HasPendingPlant()
    for _, n in pairs(Grow._pendingPlant) do
        if (tonumber(n) or 0) > 0 then
            return true
        end
    end
    return false
end

----------------------------------------------------------------
-- IssuePlantOne
----------------------------------------------------------------

function Grow.LogSkipPlant(reason)
    LogOnce("skip-" .. tostring(reason or "?"), "skip plant reason=" .. tostring(reason or "?"))
end

function Grow.IssuePlantOne(opId)
    if Grow._chatHarvestNeedsForce == true then
        local now = NowSec()
        local lastForce = tonumber(Grow._lastHarvestForceAt) or 0
        local debounce = tonumber(Grow.HARVEST_FORCE_DEBOUNCE_SEC) or 1.5
        Grow._chatHarvestNeedsForce = false
        if lastForce <= 0 or now <= 0 or (now - lastForce) >= debounce then
            Grow.WakeAfterHarvest(0)
        end
    end
    if StockPiler.Orchestrator and StockPiler.Orchestrator.IsBrewSessionActive
        and StockPiler.Orchestrator.IsBrewSessionActive() == true
    then
        return false
    end
    if not Grow.IsEnabled() then
        return false
    end
    local Sch = StockPiler.Scheduler
    if Sch and Sch.ShouldDeferAutoGrowPlant then
        local deferPlant, deferReason = Sch.ShouldDeferAutoGrowPlant()
        if deferPlant == true then
            Grow.LogSkipPlant(tostring(deferReason or "combat"))
            return false
        end
    end
    local quietUntil = tonumber(Grow._plantQuietUntil) or 0
    if quietUntil > 0 then
        local now = NowSec()
        if now > 0 and now < quietUntil then
            Grow.LogSkipPlant("grow-quiet")
            return false
        end
        Grow._plantQuietUntil = 0
    end
    if Grow.ShouldHoldPlantForReadyHarvest() == true then
        Grow.LogSkipPlant("hold-harvest-batch")
        return false
    end

    local Perf = StockPiler.Perf
    if Perf and Perf.Begin then
        Perf.Begin("Grow.IssuePlantOne")
    end
    local function done(ok)
        if Perf and Perf.End then
            Perf.End("Grow.IssuePlantOne")
        end
        return ok == true
    end

    local plotNum = Grow.FindNextEmptyPlot()
    if plotNum <= 0 then
        Grow.LogSkipPlant("no-empty-plot")
        return done(false)
    end
    local CA = StockPiler.CultivatorAdapter
    local BA = StockPiler.BagAdapter
    if not CA or not CA.PlantSeed then
        Grow.LogSkipPlant("no-cult-adapter")
        return done(false)
    end
    if CA.ReadPlot then
        local live = CA.ReadPlot(plotNum)
        if type(live) == "table" then
            if live.locked == true or NormalizeStage(live.stage) ~= StageEmpty() then
                Grow.LogSkipPlant("plot-not-empty-live P" .. tostring(plotNum))
                -- Garden row was empty; live disagrees - soft dirty garden, no fill-block.
                if StockPiler.Garden and StockPiler.Garden.MarkSyncAllDue then
                    StockPiler.Garden.MarkSyncAllDue()
                end
                return done(false)
            end
        end
    end

    local job = Grow.GetPlantJob()
    -- A probed nil is the decision. Forcing another PickPlantCandidate while
    -- plots were empty and the answer was no job was the 1s hitch.
    if type(job) ~= "table" then
        local Refine = StockPiler.Refine
        local pending = Refine and Refine.PeekFreshBufferPending and Refine.PeekFreshBufferPending()
        if pending == true then
            if Refine.MarkRefineDue then
                Refine.MarkRefineDue("seed-buffer")
            end
            Grow.ClearFillBlocked()
        else
            Grow.SetFillBlocked(true, 5)
            Grow.LogSkipPlant("no-plant-job")
        end
        return done(false)
    end
    -- Fresh pick already built demand. Plant on the next frame so this one
    -- does not also buy and rebuild the plan. An armed plant is that next
    -- frame: do not defer it again because the probe re-picked.
    local armedPlant = Sch and Sch._armedPlantDue == true
    if armedPlant ~= true and Grow.PickedThisFrame and Grow.PickedThisFrame() == true then
        local SchDefer = StockPiler.Scheduler
        if SchDefer and SchDefer.ArmPlantNextFrame then
            SchDefer.ArmPlantNextFrame()
            Grow.LogSkipPlant("plant-next-frame")
            return done(false)
        end
    end

    local seedUid = tonumber(job.seedUid) or 0
    local slot, item, backpackType = 0, nil, nil
    if BA and BA.FindSeedSlot then
        slot, item, backpackType = BA.FindSeedSlot(seedUid)
    end
    if slot <= 0 or type(item) ~= "table" then
        -- After refine, CountByUid can precede a usable slot (or CanUse gating).
        -- Soft-wait: keep fast ticks, do not latch a long fillBlocked idle.
        local Sch = StockPiler.Scheduler
        if Sch and Sch.SetAutoGrowIdle then
            Sch.SetAutoGrowIdle(false)
        end
        Grow.SetFillBlocked(true, 1)
        Grow.LogSkipPlant("no-seed-slot uid=" .. tostring(seedUid))
        return done(false)
    end

    -- Same-frame guard before any commit. A refused issue must not reserve
    -- the plot, stash soil, or arm quiet.
    if Grow.IssuedThisFrame() == true then
        return done(false)
    end

    Grow._pendingPlant[plotNum] = 1
    Grow._pendingPlantAt[plotNum] = NowSec()
    Grow._pendingSeedUid[plotNum] = seedUid
    Grow._pendingSeedHeld[plotNum] = true
    Grow._seedCommitted[seedUid] = (tonumber(Grow._seedCommitted[seedUid]) or 0) + 1
    Grow._plotReason[plotNum] = tostring(job.plantReason or "potion_stock")

    local CC = StockPiler.CraftChatAdapter
    if CC and CC.StashSoilPending then
        CC.StashSoilPending(plotNum, {
            reason = tostring(job.plantReason or "potion_stock"),
            name = item.name,
            seedUid = seedUid,
        })
    end

    local issueFrame = tonumber(StockPiler.FrameCounter) or 0
    Grow._engineIssueFrame = issueFrame
    CA.SetCurrentPlot(plotNum)
    local ok = CA.PlantSeed(plotNum, slot, backpackType)
    if ok ~= true then
        ReleaseCommit(plotNum, false)
        if CC and CC.ClearSoilPending then
            CC.ClearSoilPending(plotNum)
        end
        Grow.SetFillBlocked(true, 2)
        Grow.LogSkipPlant("plant-seed-api-fail P" .. tostring(plotNum))
        return done(false)
    end

    -- Seed left the bag; keep _pendingPlant until soil confirm so plots are not reused.
    if tostring(job.plantReason or "") == "fill_all" then
        Grow.CommitFillAllSpread(seedUid)
    end
    ReleaseSeedReservation(plotNum)
    Grow._deferPlantFrame = 0
    Grow._lastPlantedSeedUid = seedUid
    Grow._commitForceCleared = false
    Grow.InvalidatePlantQueue({})
    -- Refresh the quiet window through CultivationUpdated after the plant call.
    if Sch and Sch.ArmPlantQuiet then
        Sch.ArmPlantQuiet()
    end
    if Sch and Sch.SkipPlanThisFrame then
        Sch.SkipPlanThisFrame()
    end
    if Sch and Sch.SkipUiThisFrame then
        Sch.SkipUiThisFrame()
    end
    if Sch and Sch.SuppressInventorySideEffects then
        Sch.SuppressInventorySideEffects(2)
    end
    LogGrow(string.format(
        "plant P%d seedUid=%d role=%s watch=%s reason=%s opId=%s",
        plotNum,
        seedUid,
        tostring(job.role or "?"),
        tostring(job.watchKey or "?"),
        tostring(job.plantReason or ""),
        tostring(opId or "?")
    ))
    -- Skill-up attempts are counted when the plot confirms the seed, not on send.
    return done(true)
end

----------------------------------------------------------------
-- Additives
----------------------------------------------------------------

function Grow.ClearPendingAdditive(plotNum)
    plotNum = tonumber(plotNum) or 0
    if plotNum <= 0 then
        return
    end
    Grow._pendingAdditive[plotNum] = nil
    Grow._pendingAdditiveAt[plotNum] = nil
end

local function ClearAdditiveRetry(plotNum)
    plotNum = tonumber(plotNum) or 0
    if plotNum <= 0 then
        return
    end
    Grow._additiveAttempts[plotNum] = nil
    Grow._additiveStall[plotNum] = nil
    Grow._additiveStallStage[plotNum] = nil
end

--- Drop stall/attempt caps when the plot stage changed or the plot is empty.
--- Without this, 3 failed Soil applies permanently blocked Water for the session.
local function ClearStaleAdditiveStalls()
    local CA = StockPiler.CultivatorAdapter
    if not CA or not CA.ReadPlot then
        return
    end
    local seen = {}
    local function consider(plotNum)
        plotNum = tonumber(plotNum) or 0
        if plotNum <= 0 or seen[plotNum] then
            return
        end
        seen[plotNum] = true
        local stalled = Grow._additiveStall[plotNum] == true
        local attempts = tonumber(Grow._additiveAttempts[plotNum]) or 0
        if not stalled and attempts <= 0 then
            return
        end
        local live = CA.ReadPlot(plotNum)
        if type(live) ~= "table" or IsPlotEmptyRow(live) then
            ClearAdditiveRetry(plotNum)
            return
        end
        local stage = NormalizeStage(live.stage)
        local stallStage = Grow._additiveStallStage[plotNum]
        if stallStage ~= nil and stallStage ~= stage then
            ClearAdditiveRetry(plotNum)
            return
        end
        -- Attempts without a stall stage (older state): bind stage so a later
        -- advance still clears, or clear if stage moved since last attempt bind.
        if attempts > 0 and stallStage == nil then
            Grow._additiveStallStage[plotNum] = stage
        end
    end
    for plotNum in pairs(Grow._additiveStall) do
        consider(plotNum)
    end
    for plotNum in pairs(Grow._additiveAttempts) do
        consider(plotNum)
    end
end

function Grow.ClearPendingAdditiveIfFilled(plotNum, row)
    plotNum = tonumber(plotNum) or 0
    if plotNum <= 0 or (tonumber(Grow._pendingAdditive[plotNum]) or 0) < 1 then
        return
    end
    local AD = StockPiler.Additives
    if not AD or not AD.CultTypeForStage or not AD.PlotHasAdditive then
        return
    end
    local stage = NormalizeStage(type(row) == "table" and row.stage or 0)
    local cultType = AD.CultTypeForStage(stage)
    if cultType and AD.PlotHasAdditive(row, cultType) then
        Grow.ClearPendingAdditive(plotNum)
        ClearAdditiveRetry(plotNum)
    end
end

--- True when AutoGrow can apply an additive right now (need + bag stock).
--- Plot-need alone must not keep the 1s AutoGrow tick during grow-wait.
function Grow.NeedsCurrentStageAdditive()
    if Grow.IsEnabled() ~= true then
        return false
    end
    local AD = StockPiler.Additives
    if not AD or not AD.IsEnabled or AD.IsEnabled() ~= true then
        return false
    end
    ClearStaleAdditiveStalls()
    if AD.CanApplyCurrentStage then
        return AD.CanApplyCurrentStage({
            pendingAdditive = Grow._pendingAdditive,
            cursor = Grow._additiveCursor,
        }) == true
    end
    if AD.NeedsCurrentStage then
        return AD.NeedsCurrentStage() == true
    end
    return Grow._additiveDirty == true
end

local function ExpirePendingAdditives()
    local AD = StockPiler.Additives
    local CA = StockPiler.CultivatorAdapter
    local now = NowSec()
    local ttl = tonumber(Grow.PENDING_TTL_SEC) or 10
    local maxAdds = tonumber(Grow.ADDITIVE_MAX_ATTEMPTS) or 3
    for plotNum, at in pairs(Grow._pendingAdditiveAt) do
        at = tonumber(at) or 0
        if at > 0 and (now - at) >= ttl then
            local live = nil
            if CA and CA.ReadPlot then
                live = CA.ReadPlot(plotNum)
            end
            local filled = false
            local stage = 0
            if type(live) == "table" and AD and AD.PlotHasAdditive and AD.CultTypeForStage then
                stage = tonumber(live.stage) or 0
                local cultType = AD.CultTypeForStage(stage)
                filled = cultType and AD.PlotHasAdditive(live, cultType) == true
            end
            if filled then
                ClearAdditiveRetry(plotNum)
            elseif (tonumber(Grow._additiveAttempts[plotNum]) or 0) >= maxAdds then
                Grow._additiveStall[plotNum] = true
                Grow._additiveStallStage[plotNum] = stage
            end
            Grow.ClearPendingAdditive(plotNum)
        end
    end
end

function Grow.TryAdditive(opId)
    -- A hidden in-flight apply must expire even when no plot currently looks due.
    ExpirePendingAdditives()
    ClearStaleAdditiveStalls()
    if Grow.NeedsCurrentStageAdditive() ~= true then
        return false
    end
    local Sch = StockPiler.Scheduler
    if Sch and Sch.ShouldDeferAutoGrowPlant then
        local deferPlant = Sch.ShouldDeferAutoGrowPlant()
        if deferPlant == true then
            return false
        end
    end
    local AD = StockPiler.Additives
    local CA = StockPiler.CultivatorAdapter
    if not (AD and AD.PickNext and CA and CA.AddAdditive) then
        Grow._additiveDirty = false
        return false
    end
    local Perf = StockPiler.Perf
    if Perf and Perf.Begin then
        Perf.Begin("Grow.TryAdditive")
    end

    local now = NowSec()
    local maxAdds = tonumber(Grow.ADDITIVE_MAX_ATTEMPTS) or 3

    local pick = AD.PickNext({
        cursor = Grow._additiveCursor,
        pendingAdditive = Grow._pendingAdditive,
        stalled = Grow._additiveStall,
        plotReason = Grow._plotReason,
    })
    local ok = false
    if type(pick) == "table" and (tonumber(pick.plotNum) or 0) > 0 and (tonumber(pick.slot) or 0) > 0 then
        local plotNum = tonumber(pick.plotNum) or 0
        if (tonumber(Grow._additiveAttempts[plotNum]) or 0) >= maxAdds then
            Grow._additiveStall[plotNum] = true
            local stallStage = 0
            if CA.ReadPlot then
                local live = CA.ReadPlot(plotNum)
                if type(live) == "table" then
                    stallStage = NormalizeStage(live.stage)
                end
            end
            Grow._additiveStallStage[plotNum] = stallStage
            if Perf and Perf.End then
                Perf.End("Grow.TryAdditive")
            end
            return false
        end
        if CA.ReadPlot then
            local live = CA.ReadPlot(plotNum)
            if type(live) == "table" and AD.PlotHasAdditive
                and AD.PlotHasAdditive(live, pick.cultType) == true
            then
                Grow.ClearPendingAdditive(plotNum)
                ClearAdditiveRetry(plotNum)
                if Perf and Perf.End then
                    Perf.End("Grow.TryAdditive")
                end
                return false
            end
        end
        if CA.SetCurrentPlot then
            CA.SetCurrentPlot(plotNum)
        end
        Grow._pendingAdditive[plotNum] = (tonumber(Grow._pendingAdditive[plotNum]) or 0) + 1
        Grow._pendingAdditiveAt[plotNum] = now
        Grow._additiveAttempts[plotNum] = (tonumber(Grow._additiveAttempts[plotNum]) or 0) + 1
        ok = CA.AddAdditive(plotNum, pick.slot, pick.backpackType) == true
        if ok then
            local n = CA.NumPlots and CA.NumPlots() or 4
            Grow._additiveCursor = (plotNum % n) + 1
            Grow._additiveDirty = true
            LogGrow(string.format(
                "additive P%d role=%s uid=%s slot=%s opId=%s",
                plotNum,
                tostring(pick.role or "?"),
                tostring(pick.uniqueID or 0),
                tostring(pick.slot),
                tostring(opId or "?")
            ))
            if Sch and Sch.WakeAutoGrow then
                Sch.WakeAutoGrow()
            end
        else
            Grow.ClearPendingAdditive(plotNum)
            LogGrow("additive failed P" .. tostring(plotNum) .. " opId=" .. tostring(opId or "?"))
        end
    else
        Grow._additiveDirty = false
    end
    if Perf and Perf.End then
        Perf.End("Grow.TryAdditive")
    end
    return ok
end

----------------------------------------------------------------
-- Harvest
----------------------------------------------------------------

function Grow.GetReadyHarvestPlots()
    return GetReadyHarvestPlots()
end

function Grow.ShouldHoldPlantForReadyHarvest()
    local ready = GetReadyHarvestPlots()
    if #ready <= 0 then
        return false
    end
    if HasPlotGrowing() then
        return false
    end
    return true
end

--- forceImmediate=true: always SyncActionReadiness now (greying must not wait out
--- plant quiet / harvest storm - that left Harvest/Craft lit while clicks no-op).
local function NudgeHarvestReadiness(forceImmediate)
    forceImmediate = forceImmediate == true
    local Sch = StockPiler.Scheduler
    local hold = (Sch and Sch.SkipUiThisFrameActive and Sch.SkipUiThisFrameActive() == true)
        or (Sch and Sch.IsSuppressed and Sch.IsSuppressed() == true)
        or (Sch and Sch.IsSessionSettling and Sch.IsSessionSettling() == true)
    if hold and not forceImmediate then
        local Bus = StockPiler.EventBus
        if Bus and Bus.FireFooterDirty then
            Bus.FireFooterDirty({ reason = "harvest-hold" })
        end
        return
    end
    if StockPilerWindow and StockPilerWindow.SyncActionReadiness then
        StockPilerWindow.SyncActionReadiness({ immediate = true })
    else
        local Bus = StockPiler.EventBus
        if Bus and Bus.FireFooterDirty then
            Bus.FireFooterDirty({ immediate = true, syncMacro = true, reason = "harvest-ready" })
        end
    end
end

function Grow.ArmHarvestOpLock(seconds)
    seconds = tonumber(seconds) or Grow.HARVEST_OP_LOCK_SEC
    local untilT = NowSec() + seconds
    local cur = tonumber(Grow._harvestOpLockUntil) or 0
    local wasActive = cur > 0 and NowSec() < cur
    if untilT > cur then
        Grow._harvestOpLockUntil = untilT
    end
    -- Grey Harvest macro while op-lock is active (CanHarvestNow -> false).
    if not wasActive then
        NudgeHarvestReadiness(true)
    end
end

--- Clear expired op-lock and re-lit Harvest (Scheduler tick; avoid CanHarvestNow recursion).
function Grow.DecayHarvestOpLock()
    local untilT = tonumber(Grow._harvestOpLockUntil) or 0
    if untilT <= 0 then
        return
    end
    if NowSec() < untilT then
        return
    end
    Grow._harvestOpLockUntil = 0
    NudgeHarvestReadiness()
end

function Grow.IsHarvestOpActive()
    local untilT = tonumber(Grow._harvestOpLockUntil) or 0
    if untilT <= 0 then
        return false
    end
    if NowSec() < untilT then
        return true
    end
    Grow._harvestOpLockUntil = 0
    return false
end

function Grow.CanHarvestNow()
    -- Op-lock: button must grey; PrepareHarvest alone returned false while lit.
    if Grow.IsHarvestOpActive() then
        return false
    end
    if StockPiler.Brew and StockPiler.Brew.BlocksHarvest and StockPiler.Brew.BlocksHarvest() == true then
        return false
    end
    local Caps = StockPiler.TradeSkillCaps
    if Caps and Caps.CanAutoGrow and Caps.CanAutoGrow() ~= true then
        return false
    end
    local ready = GetReadyHarvestPlots()
    return #ready > 0
end

--- True when every planted plot is grown (empty ignored). Mid-batch stays lit without re-chime.
function Grow.AllPlantedPlotsHarvestReady()
    local plots = StockPiler.Garden and StockPiler.Garden.GetPlots and StockPiler.Garden.GetPlots()
    if type(plots) ~= "table" then
        return false, 0, 0
    end
    local planted = 0
    local ready = 0
    for _, row in pairs(plots) do
        if type(row) == "table" and not IsPlotEmptyRow(row) then
            planted = planted + 1
            if IsPlotGrownStage(row.stage) then
                ready = ready + 1
            end
        end
    end
    return planted > 0 and ready == planted, ready, planted
end

--- User chat for one plot harvest (main plant only).
function Grow.NotifyHarvestOutcome(plotNum, opts)
    opts = type(opts) == "table" and opts or {}
    plotNum = tonumber(plotNum) or 0
    local function NotifyChat(msg)
        if StockPiler.Debug and StockPiler.Debug.Notify then
            StockPiler.Debug.Notify(msg)
        elseif StockPiler.Debug and StockPiler.Debug.Print then
            StockPiler.Debug.Print(msg)
        end
    end
    local function T(key, tokens)
        return StockPiler.Util.T(key, tokens)
    end
    if opts.critFail == true then
        NotifyChat(T("grow.harvest_crit_fail", { plot = tostring(plotNum) }))
        return
    end
    local count = tonumber(opts.count) or 0
    local name = opts.name
    if name == nil or name == L"" or name == "" then
        return
    end
    local uid = tonumber(opts.uniqueID) or 0
    local CC = StockPiler.CraftChatAdapter
    if CC and CC.NamedItem and uid > 0 then
        name = CC.NamedItem(uid, name)
    elseif CC and CC.ItemLink and uid > 0 then
        name = CC.ItemLink(uid, name)
    elseif type(name) == "string" then
        name = towstring(name)
    end
    NotifyChat(T("grow.harvest_outcome", {
        plot = tostring(plotNum),
        count = tostring(math.max(1, count)),
        name = name,
    }))
    if opts.specialMoment == true then
        NotifyChat(T("grow.harvest_special_moment", {
            plot = tostring(plotNum),
            name = name,
        }))
    end
end

function Grow.ResetHarvestEnableAnnounced()
    Grow._harvestEnableAnnounced = false
end

function Grow.IsHarvestActionBound()
    return Grow._harvestActionBound == true
end

function Grow.SetHarvestActionBound(bound)
    Grow._harvestActionBound = bound == true
end

function Grow.GetFooterHarvestClickable()
    return Grow._footerHarvestClickable
end

function Grow.SetFooterHarvestClickable(enabled)
    if enabled == nil then
        Grow._footerHarvestClickable = nil
    else
        Grow._footerHarvestClickable = enabled == true
    end
end

--- Chat + sound on the rising edge of Harvest becoming usable (same boolean
--- as the footer and macros). Op-lock and brew-block greys do not clear the
--- latch, so a mid-harvest flicker does not chime again.
function Grow.AnnounceHarvestEnabled(canHarvest)
    local Sch = StockPiler.Scheduler
    if Sch and Sch.IsSessionSettling and Sch.IsSessionSettling() == true then
        return
    end
    if Grow.IsHarvestOpActive() then
        return
    end
    if StockPiler.Brew and StockPiler.Brew.BlocksHarvest
        and StockPiler.Brew.BlocksHarvest() == true
    then
        return
    end
    if canHarvest ~= true then
        Grow._harvestEnableAnnounced = false
        return
    end
    if Grow._harvestEnableAnnounced == true then
        return
    end
    Grow._harvestEnableAnnounced = true
    local ready = GetReadyHarvestPlots()
    local readyN = type(ready) == "table" and #ready or 0
    if readyN < 1 then
        readyN = 1
    end
    local msg = L"<icon02486> Ready - " .. towstring(tostring(readyN)) .. L" plot(s)."
    if StockPiler.T then
        msg = StockPiler.T("grow.harvest_ready", { count = tostring(readyN) })
    end
    if StockPiler.Debug and StockPiler.Debug.LogOp then
        StockPiler.Debug.LogOp("grow", "harvest-ready announce plots=" .. tostring(readyN))
    end
    local soundId = GameData and GameData.Sound and GameData.Sound.HELP_TIPS_NEW
    if StockPiler.Debug and StockPiler.Debug.AnnounceReady then
        StockPiler.Debug.AnnounceReady(msg, soundId)
    elseif StockPiler.Debug and StockPiler.Debug.Notify then
        StockPiler.Debug.Notify(msg)
        if soundId and Sound and Sound.Play then
            Sound.Play(soundId)
        end
    end
end

--- Footer nudge when any plot is harvestable. The ready chime lives in
--- AnnounceHarvestEnabled so it follows the button, not "every plot grown".
function Grow.MaybeNotifyHarvestReady()
    local allReady = Grow.AllPlantedPlotsHarvestReady()
    local canHarvest = Grow.CanHarvestNow() == true
    local ready = allReady == true and canHarvest == true
    local wasReady = Grow._harvestReadyLatched == true
    local Sch = StockPiler.Scheduler
    -- Never SyncActionReadiness (CanBrewNow + Macro.Appearance) during cult storms -
    -- that was the 10s Footer/Macro trail piled on CultivationUpdated x4.
    local holdFooter = (Sch and Sch.SkipUiThisFrameActive and Sch.SkipUiThisFrameActive() == true)
        or (Sch and Sch.IsSuppressed and Sch.IsSuppressed() == true)
        or (Sch and Sch.IsSessionSettling and Sch.IsSessionSettling() == true)
    local function NudgeFooter(forceImmediate)
        -- forceImmediate bypasses cult storm holds so enable/grey is not deferred
        -- while clicks already honor CanHarvestNow (lit-but-dead macros).
        local Bus = StockPiler.EventBus
        if holdFooter and forceImmediate ~= true then
            if Bus and Bus.FireFooterDirty then
                Bus.FireFooterDirty({ reason = "harvest-latch-hold" })
            end
            return
        end
        -- Window first. The bus is only the fallback when the window is missing.
        if StockPilerWindow and StockPilerWindow.SyncActionReadiness then
            StockPilerWindow.SyncActionReadiness({ immediate = true })
        elseif Bus and Bus.FireFooterDirty then
            Bus.FireFooterDirty({ immediate = true, syncMacro = true, reason = "harvest-latch" })
        end
    end
    -- Enable Harvest as soon as any plot is harvestable (not only all-planted latch).
    if canHarvest then
        if Grow._canHarvestLatched ~= true then
            NudgeFooter(true)
            Grow._canHarvestLatched = true
        else
            NudgeFooter(false)
        end
    elseif Grow._canHarvestLatched == true then
        Grow._canHarvestLatched = false
        -- Must grey immediately; deferred flush during plant quiet left Harvest lit.
        NudgeFooter(true)
    end
    if ready then
        if not wasReady then
            NudgeFooter(true)
        else
            NudgeFooter(false)
        end
        Grow._harvestReadyLatched = true
    else
        if wasReady then
            NudgeFooter(true)
        end
        Grow._harvestReadyLatched = false
    end
end

--- Red Status column keys that AutoGrow cannot clear without the player.
local AUTOGROW_STALL_STATUS = {
    buy_ingredients = true,
    no_recipe = true,
    need_skill = true,
    craft_bag_full = true,
}

local function AutoGrowStallBuyInProgress()
    local Buy = StockPiler.Buy
    if not (Buy and Buy.IsEnabled and Buy.IsEnabled() == true) then
        return false
    end
    local VA = StockPiler.VendorAdapter
    return VA and VA.IsStoreOpen and VA.IsStoreOpen() == true
end

local function RowArmedForAutoGrow(row)
    if type(row) ~= "table" then
        return false
    end
    local Watch = StockPiler.Watch
    if not Watch then
        return false
    end
    if row.kind == "plant" or row.isPlantWatch == true then
        return Watch.ShouldAutoGrowPlant
            and Watch.ShouldAutoGrowPlant(row.plantKey or row.id) == true
    end
    local pk = tostring(row.potionKey or row.potionRecipeKey or row.id or "")
    if pk == "" then
        return false
    end
    local RS = StockPiler.RecipeSpec
    if RS and RS.ShouldAutoGrowPotion then
        return RS.ShouldAutoGrowPotion(pk, nil) == true
    end
    local watchFn = Watch.ReadWatch or Watch.GetWatch
    local w = watchFn and watchFn(pk)
    return type(w) == "table" and w.enabled == true and w.autoGrow == true
end

--- One-shot chat when AutoGrow is on but a watch is red (buy / learn / skill).
--- Latches per watch; first observe seeds silently (same pattern as brew-ready).
function Grow.MaybeNotifyAutoGrowStall()
    local Watch = StockPiler.Watch
    if not (Watch and Watch.IsAutoGrowEnabled and Watch.IsAutoGrowEnabled() == true) then
        Grow._autoGrowStallKeys = nil
        return
    end
    local PS = StockPiler.PlanSnapshot
    local plan = PS and PS.Get and PS.Get()
    local rows = plan and plan.rows
    local nowKeys = {}
    local newly = {}
    local skipBuy = AutoGrowStallBuyInProgress()
    local prev = Grow._autoGrowStallKeys
    if type(rows) == "table" then
        for i = 1, #rows do
            local row = rows[i]
            if type(row) == "table" and RowArmedForAutoGrow(row) then
                local sk = tostring(row.statusKey or "")
                if AUTOGROW_STALL_STATUS[sk] == true then
                    local id = tostring(row.potionKey or row.plantKey or row.id or i)
                    if sk == "buy_ingredients" and skipBuy then
                        -- Vendor buying: keep an existing latch, do not arm a new silent one.
                        if type(prev) == "table" and prev[id] == true then
                            nowKeys[id] = true
                        end
                    else
                        nowKeys[id] = row
                    end
                end
            end
        end
    end

    -- First observe after load / AutoGrow on: seed without chat.
    if prev == nil then
        local seeded = {}
        for id, _ in pairs(nowKeys) do
            seeded[id] = true
        end
        Grow._autoGrowStallKeys = seeded
        return
    end

    for id, row in pairs(nowKeys) do
        if prev[id] ~= true and type(row) == "table" then
            newly[#newly + 1] = row
        end
    end
    local nextKeys = {}
    for id, _ in pairs(nowKeys) do
        nextKeys[id] = true
    end
    Grow._autoGrowStallKeys = nextKeys
    if #newly == 0 then
        return
    end
    local row = newly[1]
    local status = row.statusText
    if status == nil or status == L"" then
        local key = "plan.status." .. tostring(row.statusKey or "buy_ingredients")
        if StockPiler.T then
            status = StockPiler.T(key)
        else
            status = towstring(tostring(row.statusKey or "buy"))
        end
    elseif type(status) ~= "wstring" then
        status = towstring(tostring(status))
    end
    local name = row.name
    if name == nil or name == L"" then
        name = L"watch"
        if StockPiler.T then
            name = StockPiler.T("watch.fallback")
        end
    elseif type(name) ~= "wstring" then
        name = towstring(tostring(name))
    end
    local extra = #newly - 1
    local msg
    if StockPiler.T then
        if extra > 0 then
            msg = StockPiler.T("grow.autogrow_stalled_more", {
                status = status,
                name = name,
                count = tostring(extra),
            })
        else
            msg = StockPiler.T("grow.autogrow_stalled", {
                status = status,
                name = name,
            })
        end
    else
        msg = L"<icon02486> AutoGrow stalled - " .. status .. L" (" .. name .. L")."
    end
    if StockPiler.Debug and StockPiler.Debug.Print then
        StockPiler.Debug.Print(msg)
    end
    local soundId = GameData and GameData.Sound and GameData.Sound.RESPAWN
    if soundId == nil then
        soundId = 216
    end
    if soundId and Sound and Sound.Play then
        Sound.Play(soundId)
    end
end

function Grow.PrepareHarvest(manual)
    if Grow.IsHarvestOpActive() then
        return false
    end
    local ready = GetReadyHarvestPlots()
    if #ready <= 0 then
        return false
    end
    local plotNum = ready[1]
    local last = tonumber(Grow._lastPreparedHarvestPlot) or 0
    if last == plotNum and manual ~= true then
        return true
    end
    local CA = StockPiler.CultivatorAdapter
    if CA and CA.SetCurrentPlot then
        CA.SetCurrentPlot(plotNum)
    end
    Grow._lastPreparedHarvestPlot = plotNum
    return true
end

function Grow.PrepareHarvestPlot(manual)
    return Grow.PrepareHarvest(manual)
end

function Grow.HarvestClick()
    if not Grow.CanHarvestNow() then
        return false
    end
    local Perf = StockPiler.Perf
    if Perf and Perf.Begin then
        Perf.Begin("Grow.HarvestClick")
    end
    -- Prepare before the lock. Arming first makes PrepareHarvest refuse,
    -- so the macro-miss fallback never harvests. The macro path is unchanged.
    local ok = Grow.PrepareHarvest(true)
    if ok then
        Grow.ArmHarvestOpLock(Grow.HARVEST_OP_LOCK_SEC)
        local plotNum = tonumber(Grow._lastPreparedHarvestPlot) or 0
        local CA = StockPiler.CultivatorAdapter
        if CA and CA.HarvestPlot and plotNum > 0 then
            ok = CA.HarvestPlot(plotNum) == true
        end
    end
    if Perf and Perf.End then
        Perf.End("Grow.HarvestClick")
    end
    return ok == true
end

function Grow.HarvestNext(opId)
    return Grow.HarvestClick()
end

function Grow.WakeAfterHarvest(plotNum, opts)
    opts = type(opts) == "table" and opts or {}
    local now = NowSec()
    local plantDelay = tonumber(Grow.POST_HARVEST_PLANT_DELAY_SEC) or 0.75
    local Sch = StockPiler.Scheduler
    local stormFloor = (Sch and tonumber(Sch.HARVEST_STORM_MIN_SEC)) or 1.5
    local stormSec = math.max(plantDelay, stormFloor)
    -- Storm + skip first so any same-frame knowledge/UI path cannot Flatten.
    if Sch and Sch.ArmHarvestStorm then
        Sch.ArmHarvestStorm(stormSec)
    end
    if Sch and Sch.ArmPlantQuiet then
        Sch.ArmPlantQuiet(stormSec)
    end
    if Sch and Sch.SkipPlanThisFrame then
        Sch.SkipPlanThisFrame()
    end
    if Sch and Sch.SkipUiThisFrame then
        Sch.SkipUiThisFrame()
    end
    local quietUntil = now + stormSec
    if quietUntil > (tonumber(Grow._plantQuietUntil) or 0) then
        Grow._plantQuietUntil = quietUntil
    end
    Grow.ClearFillBlocked()
    if opts.soft == true then
        Grow._chatHarvestNeedsForce = true
        if Sch and Sch.WakeAutoGrow then
            Sch.WakeAutoGrow()
        end
        return
    end
    local debounce = tonumber(Grow.HARVEST_FORCE_DEBOUNCE_SEC) or 1.5
    local lastForce = tonumber(Grow._lastHarvestForceAt) or 0
    local doForce = lastForce <= 0 or now <= 0 or (now - lastForce) >= debounce
    if doForce then
        Grow._lastHarvestForceAt = now
        -- Single force plant-queue invalidate across multi-plot wake.
        Grow.InvalidatePlantQueue({ force = true, keepPlanCache = true })
        if Sch and Sch.EnqueuePlanRebuild then
            Sch.EnqueuePlanRebuild()
        end
        if StockPiler.Refine and StockPiler.Refine.MarkRefineDue then
            StockPiler.Refine.MarkRefineDue("harvest")
        end
    end
    Grow._chatHarvestNeedsForce = false
    if Sch and Sch.WakeAutoGrow then
        Sch.WakeAutoGrow()
    end
    -- Extend Cult skill-up pending window after harvest (skill may tick then).
    -- extendOnly: do not start a new attempt if plant-arm pending expired.
    local SkillUp = StockPiler.SkillUp
    if SkillUp and SkillUp.NoteCultAttempt and SkillUp.IsCultEnabled and SkillUp.IsCultEnabled() then
        local seedUid = 0
        local Garden = StockPiler.Garden
        if Garden and Garden.GetPlot then
            local plot = Garden.GetPlot(plotNum)
            if type(plot) == "table" then
                seedUid = tonumber(plot.seedUid) or 0
                if seedUid <= 0 and type(plot.seed) == "table" then
                    seedUid = tonumber(plot.seed.uniqueID) or 0
                end
            end
        end
        SkillUp.NoteCultAttempt({ seedUid = seedUid, extendOnly = true })
    end
    LogOnce(
        "harvest-wake-" .. tostring(plotNum or 0),
        string.format("harvest-wake P%s force=%s", tostring(plotNum or "?"), tostring(doForce))
    )
end

function Grow.WakeAfterHarvestChat()
    Grow.WakeAfterHarvest(0, { soft = true })
end

function Grow.OnCraftChat(payload)
    if type(payload) == "table" and payload.kind == "harvested" then
        Grow.WakeAfterHarvestChat()
    end
end

function Grow.ExpireStalePending()
    local now = NowSec()
    local ttl = tonumber(Grow.PENDING_TTL_SEC) or 10
    local grace = tonumber(Grow.PENDING_EMPTY_GRACE_SEC) or 5
    for plotNum, at in pairs(Grow._pendingPlantAt) do
        at = tonumber(at) or 0
        if at > 0 and now > 0 and (now - at) > (ttl + grace) then
            ReleaseCommit(plotNum, false)
            local attempts = (tonumber(Grow._plantFailAttempts[plotNum]) or 0) + 1
            Grow._plantFailAttempts[plotNum] = attempts
            local base = tonumber(Grow.UNCONFIRMED_PLANT_COOLDOWN_SEC) or 6
            local backoff = base * (2 ^ (attempts - 1))
            local maxAttempts = tonumber(Grow.UNCONFIRMED_PLANT_MAX_ATTEMPTS) or 4
            if attempts >= maxAttempts then
                Grow._plantStallReason[plotNum] = "unconfirmed"
                backoff = math.max(backoff, 3600)
                if Grow._plantStallAnnounced ~= true then
                    Grow._plantStallAnnounced = true
                    local msg = nil
                    if StockPiler.T then
                        msg = StockPiler.T("grow.plant_stalled", { plot = tostring(plotNum) })
                    end
                    if msg ~= nil and StockPiler.Ui and StockPiler.Ui.Print then
                        StockPiler.Ui.Print(msg)
                    elseif msg ~= nil and StockPiler.Debug and StockPiler.Debug.Print then
                        StockPiler.Debug.Print(msg)
                    end
                end
            end
            Grow._plantFailCooldownUntil[plotNum] = now + backoff
            -- Quiet this plot only. A rejected seed must not pause every plot.
            Grow._plotQuietUntil[plotNum] = now + (tonumber(Grow.UNCONFIRMED_GARDEN_QUIET_SEC) or 8)
        end
    end
    local CC = StockPiler.CraftChatAdapter
    if CC and CC.ExpireStaleChatMeta then
        CC.ExpireStaleChatMeta()
    end
end

function Grow.OnCultivationUpdated(plotNum)
    plotNum = tonumber(plotNum) or 0
    local row = StockPiler.Garden and StockPiler.Garden.GetPlot and StockPiler.Garden.GetPlot(plotNum)
    local CC = StockPiler.CraftChatAdapter
    if CC and CC.TryConfirmFromPlot then
        CC.TryConfirmFromPlot(plotNum, row)
    end
    if type(row) == "table" and not IsPlotEmptyRow(row) then
        if (tonumber(Grow._pendingPlant[plotNum]) or 0) > 0 then
            if tostring(Grow._plotReason[plotNum] or "") == "skill_up" then
                local SkillUp = StockPiler.SkillUp
                if SkillUp and SkillUp.NoteCultAttempt
                    and SkillUp.IsCultEnabled and SkillUp.IsCultEnabled() == true
                then
                    local seedUid = tonumber(Grow._pendingSeedUid[plotNum]) or 0
                    SkillUp.NoteCultAttempt({ seedUid = seedUid })
                end
            end
            Grow._plantFailAttempts[plotNum] = nil
            Grow._plantFailCooldownUntil[plotNum] = nil
            Grow._plantStallReason[plotNum] = nil
            Grow._plotQuietUntil[plotNum] = nil
            ReleaseCommit(plotNum, true)
        end
        Grow.ClearPendingAdditiveIfFilled(plotNum, row)
        local stallStage = Grow._additiveStallStage[plotNum]
        if stallStage ~= nil and NormalizeStage(row.stage) ~= stallStage then
            ClearAdditiveRetry(plotNum)
        end
    elseif type(row) == "table" and IsPlotEmptyRow(row) then
        ClearAdditiveRetry(plotNum)
        Grow.ClearPendingAdditive(plotNum)
        if CC and CC.OnSoilStillEmpty then
            CC.OnSoilStillEmpty(plotNum, {})
        end
    end
    Grow.MaybeNotifyHarvestReady()
end

----------------------------------------------------------------
-- Dump
----------------------------------------------------------------

function Grow.DumpDiagnostics(emit)
    emit = type(emit) == "function" and emit or function(msg)
        if StockPiler.Debug and StockPiler.Debug.Print then
            StockPiler.Debug.Print(msg)
        end
    end
    emit("=== grow plan ===")
    emit("enabled=" .. tostring(Grow.IsEnabled()))
    local wait = 0
    local Orch = StockPiler.Orchestrator
    if Orch then
        wait = tonumber(Orch._fillBlockedWait) or 0
    end
    emit("fillBlocked=" .. tostring(Grow.IsFillBlocked())
        .. " wait=" .. tostring(wait))
    emit("emptyPlot=" .. tostring(Grow.HasEmptyPlot())
        .. " seeds=" .. tostring(Grow.HasSeedsForNextPlant()))
    emit("bufferSatisfied=" .. tostring(Grow.IsSeedBufferSatisfied())
        .. " pendingRefine=" .. tostring(Grow.HasPendingBufferRefine())
        .. " bufferShort=" .. tostring(Grow.HasAnyBufferShort()))
    emit("holdHarvestBatch=" .. tostring(Grow.ShouldHoldPlantForReadyHarvest())
        .. " canHarvest=" .. tostring(Grow.CanHarvestNow()))
    emit("lastPlantedSeedUid=" .. tostring(Grow._lastPlantedSeedUid or 0))
    local job = Grow._cachedPlantJob
    if type(job) == "table" then
        emit(string.format(
            "job seedUid=%s role=%s watch=%s deficit=%s reason=%s mode=%s",
            tostring(job.seedUid),
            tostring(job.role),
            tostring(job.watchKey),
            tostring(job.potionDeficit or job.deficit),
            tostring(job.plantReason),
            tostring(job.pickMode)
        ))
    else
        emit("job=(none)")
    end
    local ready = GetReadyHarvestPlots()
    emit("readyPlots=" .. table.concat(ready, ","))
    emit("=== end grow plan ===")
end

function Grow.DumpGrowPlan(emit)
    Grow.DumpDiagnostics(emit)
end
