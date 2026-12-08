----------------------------------------------------------------
-- StockPiler RecipeSpec -- slot helpers and watch queries
----------------------------------------------------------------

StockPiler = StockPiler or {}
StockPiler.RecipeSpec = StockPiler.RecipeSpec or {}
local RS = StockPiler.RecipeSpec
local MS = RS._priv.MS
local SpecFingerprint = RS._priv.SpecFingerprint
local ResolveSlotSpec = RS._priv.ResolveSlotSpec
local HydrateRecipeSlots = RS._priv.HydrateRecipeSlots
local SlotsFingerprint = RS._priv.SlotsFingerprint
local MaterialsToSpecSlots = RS._priv.MaterialsToSpecSlots
local SpecStabilityTotal = RS._priv.SpecStabilityTotal
local EffectiveSpecPerCraft = RS._priv.EffectiveSpecPerCraft

function RS.HydrateRecipeSlots(recipe)
    HydrateRecipeSlots(recipe)
end

function RS.ResolveSlotSpec(slot)
    return ResolveSlotSpec(slot)
end

function RS.SpecStabilityTotal(slots)
    return SpecStabilityTotal(slots)
end

--- Tops up stabilizer/goldweed when learned perCraft leaves stability <= 0 (MEDIUM/fail).
function RS.EffectiveSpecPerCraft(slot, slots)
    return EffectiveSpecPerCraft(slot, slots)
end

--- Engine HIGH (safe succeed) needs stability total > 0; == 0 is MEDIUM/risky.
function RS.RecipeIsStable(recipe)
    if type(recipe) ~= "table" then
        return false
    end
    HydrateRecipeSlots(recipe)
    return SpecStabilityTotal(recipe.slots) > 0
end

function RS.MaterialsToSpecSlots(materials)
    return MaterialsToSpecSlots(materials)
end

function RS.SlotsFingerprint(slots)
    return SlotsFingerprint(slots)
end

----------------------------------------------------------------
-- Planner shims. Grow, Refine, UpgradeSeed, Planner, and Brew call these.
-- The work lives on Planner.
----------------------------------------------------------------

local function PlannerMod()
    return StockPiler.Planner
end

function RS.BuildBalancedSpecDemand(opts)
    local P = PlannerMod()
    if P and P.BuildBalancedSpecDemand then
        return P.BuildBalancedSpecDemand(opts)
    end
    return {}
end

function RS.WatchStillNeedsGrow(potion, recipe, target, watchKey)
    local P = PlannerMod()
    if P and P.WatchStillNeedsGrow then
        return P.WatchStillNeedsGrow(potion, recipe, target, watchKey) == true
    end
    return false
end

function RS.CollectAutoGrowSeedLines()
    local P = PlannerMod()
    if P and P.CollectAutoGrowSeedLines then
        return P.CollectAutoGrowSeedLines()
    end
    return {}
end

--- True when Seed Buffer is on and any growable refinable recipe line for this watch
--- is below the buffer (bag + in-ground + outstanding). Memoized per bag snap +
--- garden planGen + refine outstanding (planting must invalidate without a bag move).
--- opts.seedUids: known seed uniqueIDs from plan tip / statusTipSlots.
--- opts.plantUids: plants with no known seed (Savage Marshroot s0) - plant bag
--- count is the cushion so stimulant lines are not skipped by the seed-only hot path.
function RS.WatchHasSeedBufferShort(recipe, opts)
    if not (StockPiler.Watch and StockPiler.Watch.IsSeedBufferEnabled
        and StockPiler.Watch.IsSeedBufferEnabled() == true)
    then
        return false
    end
    if type(recipe) ~= "table" then
        return false
    end
    opts = type(opts) == "table" and opts or {}
    local Inv = StockPiler.Inventory
    local snapGen = Inv and Inv.GetSnapGen and tonumber(Inv.GetSnapGen()) or 0
    local gardenGen = 0
    local Garden = StockPiler.Garden
    if Garden then
        gardenGen = tonumber(Garden.GetPlanGen and Garden.GetPlanGen()
            or Garden.GetGen and Garden.GetGen()) or 0
    end
    local outstanding = 0
    local RP = StockPiler.RefinePipeline
    if RP and RP.GetOutstandingSum then
        outstanding = tonumber(RP.GetOutstandingSum()) or 0
    end
    local recipeId = tostring(
        recipe.specKey or recipe.recipeSpecKey or recipe.key or recipe
    )
    local bufferMin = StockPiler.Watch.GetSeedBufferMin and tonumber(StockPiler.Watch.GetSeedBufferMin()) or 5
    local optParts = {}
    for optKey, optVal in pairs(opts) do
        optParts[#optParts + 1] = tostring(optKey) .. "=" .. tostring(optVal)
    end
    table.sort(optParts)
    local optKey = table.concat(optParts, ",")
    local memo = RS._seedBufferShortMemo
    if type(memo) ~= "table"
        or tonumber(memo.snapGen) ~= snapGen
        or tonumber(memo.gardenGen) ~= gardenGen
        or tonumber(memo.outstanding) ~= outstanding
        or tonumber(memo.bufferMin) ~= bufferMin
        or memo.optKey ~= optKey
    then
        memo = {
            snapGen = snapGen,
            gardenGen = gardenGen,
            outstanding = outstanding,
            bufferMin = bufferMin,
            optKey = optKey,
            byRecipe = {},
        }
        RS._seedBufferShortMemo = memo
    end
    if memo.byRecipe[recipeId] ~= nil then
        return memo.byRecipe[recipeId] == true
    end

    local Refine = StockPiler.Refine
    local buffer = bufferMin

    local function CreditForSeed(seedUid)
        seedUid = tonumber(seedUid) or 0
        if seedUid <= 0 then
            return nil
        end
        if Refine and Refine.GetSeedBudget then
            local budget = Refine.GetSeedBudget(seedUid)
            return tonumber(budget and budget.credit) or 0
        end
        if Inv and Inv.CountByUid then
            return tonumber(Inv.CountByUid(seedUid)) or 0
        end
        return 0
    end

    local function CreditForPlant(plantUid)
        plantUid = tonumber(plantUid) or 0
        if plantUid <= 0 or not Inv or not Inv.CountByUid then
            return nil
        end
        return tonumber(Inv.CountByUid(plantUid)) or 0
    end

    local function AnyUidShort(uids, creditFn)
        if type(uids) ~= "table" or #uids == 0 then
            return nil
        end
        local any = false
        local checked = false
        for i = 1, #uids do
            local credit = creditFn(uids[i])
            if credit ~= nil then
                checked = true
                if credit < buffer then
                    any = true
                    break
                end
            end
        end
        if not checked then
            return nil
        end
        return any
    end

    -- Hot path: stamped seed + plant uids (do not skip plant-only stimulant lines).
    local seedShort = AnyUidShort(opts.seedUids, CreditForSeed)
    local plantShort = AnyUidShort(opts.plantUids, CreditForPlant)
    if seedShort == true or plantShort == true then
        memo.byRecipe[recipeId] = true
        return true
    end
    local hotChecked = (type(opts.seedUids) == "table" and #opts.seedUids > 0)
        or (type(opts.plantUids) == "table" and #opts.plantUids > 0)
    if hotChecked and seedShort ~= true and plantShort ~= true then
        memo.byRecipe[recipeId] = false
        return false
    end

    local SM = StockPiler.SeedMap
    if type(SM) ~= "table" or not SM.IsGrowableSpec then
        memo.byRecipe[recipeId] = false
        return false
    end
    if RS.HydrateRecipeSlots then
        RS.HydrateRecipeSlots(recipe)
    end

    -- Prefer snap-cached AutoGrow seed lines (one ResolveSeed storm per snap) over
    -- per-slot ResolveSeed inside this recipe walk.
    local lineByKey = nil
    local lines = RS.CollectAutoGrowSeedLines and RS.CollectAutoGrowSeedLines() or nil
    if type(lines) == "table" and #lines > 0 then
        lineByKey = {}
        for i = 1, #lines do
            local line = lines[i]
            local k = type(line) == "table" and tostring(line.specKey or "") or ""
            if k ~= "" then
                lineByKey[k] = line
            end
        end
    end

    local slots = recipe.slots or {}
    local seen = {}
    local short = false
    for i = 1, #slots do
        local slot = slots[i]
        local spec = slot and (slot.spec or (RS.ResolveSlotSpec and RS.ResolveSlotSpec(slot)))
        if type(spec) == "table" and SM.IsGrowableSpec(spec) then
            if SM.IsOneWayHarvestSpec and SM.IsOneWayHarvestSpec(spec) == true then
                -- One-way: ignore for buffer short.
            else
                local productKey = SpecFingerprint(spec)
                if type(productKey) ~= "string" or productKey == "" then
                    local M = MS()
                    productKey = (M and M.ProductKey and M.ProductKey(spec)) or tostring(i)
                end
                if seen[productKey] ~= true then
                    seen[productKey] = true
                    local seedUid = 0
                    local plantUid = 0
                    local line = lineByKey and lineByKey[productKey]
                    if type(line) ~= "table" then
                        local M = MS()
                        local pk = M and M.ProductKey and M.ProductKey(spec)
                        if type(pk) == "string" and pk ~= "" and lineByKey then
                            line = lineByKey[pk]
                        end
                    end
                    if type(line) == "table" then
                        seedUid = tonumber(line.seedUid) or 0
                        plantUid = tonumber(line.plantUid) or 0
                    end
                    -- Cold miss only: ResolveSeed when seed lines cache has no mapping.
                    if seedUid <= 0 then
                        local seed = SM.ResolveSeedForSpec and SM.ResolveSeedForSpec(spec)
                        if type(seed) == "table" then
                            seedUid = tonumber(seed.uniqueID) or 0
                        end
                    end
                    if seedUid > 0 then
                        local credit = CreditForSeed(seedUid) or 0
                        if credit < buffer then
                            short = true
                            break
                        end
                    else
                        -- Bound uid / tip plant only - FindPlantUidForSpec is a full
                        -- bag+Items ProductMatches walk (0.3.348 Watch hitch / crash).
                        if plantUid <= 0 then
                            plantUid = tonumber(spec.uid) or tonumber(spec.uniqueID)
                                or tonumber(spec.boundUid) or 0
                        end
                        local have = CreditForPlant(plantUid)
                        if have ~= nil and have < buffer then
                            short = true
                            break
                        end
                    end
                end
            end
        end
    end
    memo.byRecipe[recipeId] = short
    return short
end

function RS.ShouldAutoGrowPotion(potionKey, watch)
    local Caps = StockPiler.TradeSkillCaps
    if Caps and Caps.CanAutoGrow and Caps.CanAutoGrow() ~= true then
        return false
    end
    local Watch = StockPiler.Watch
    if Watch and Watch.IsAutoGrowEnabled and Watch.IsAutoGrowEnabled() ~= true then
        return false
    end
    if type(watch) ~= "table" then
        if Watch and Watch.ResolveWatchEntry then
            watch = select(1, Watch.ResolveWatchEntry(potionKey))
        else
            local watches = Watch and ((Watch.ReadWatches or Watch.GetWatches) and (Watch.ReadWatches or Watch.GetWatches)()) or {}
            watch = type(watches) == "table" and watches[tostring(potionKey or "")] or nil
        end
    end
    return type(watch) == "table" and watch.enabled == true and watch.autoGrow == true
end
