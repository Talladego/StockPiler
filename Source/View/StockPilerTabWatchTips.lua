----------------------------------------------------------------
-- StockPilerTabWatch -- row and setting tips
----------------------------------------------------------------

local StockPilerTabWatch = StockPilerTabWatch
local T = StockPilerTabWatch._priv.T
local CanAutoGrowUi = StockPilerTabWatch._priv.CanAutoGrowUi
local CanAutoBrewUi = StockPilerTabWatch._priv.CanAutoBrewUi
local IsPlantWatchRow = StockPilerTabWatch._priv.IsPlantWatchRow
local IsUpgradeWatchRow = StockPilerTabWatch._priv.IsUpgradeWatchRow
local IsSkillUpWatchRow = StockPilerTabWatch._priv.IsSkillUpWatchRow
local EnsureWatchNameRarityColors = StockPilerTabWatch._priv.EnsureWatchNameRarityColors
local HUD_SCALE_MIN = StockPilerTabWatch._priv.HUD_SCALE_MIN
local FormatHudScale = StockPilerTabWatch._priv.FormatHudScale
local SkillUpLevelKinds = StockPilerTabWatch._priv.SkillUpLevelKinds
local SkillUpWhyText = StockPilerTabWatch._priv.SkillUpWhyText
local RowDataFromActiveChild = StockPilerTabWatch._priv.RowDataFromActiveChild
local Tip = StockPilerTabWatch._priv.Tip
local TipTradeSkill = StockPilerTabWatch._priv.TipTradeSkill
local ToNarrow = StockPilerTabWatch._priv.ToNarrow
local PlanTipCacheKey = StockPilerTabWatch._priv.PlanTipCacheKey
local TrimStatusTooltipRows = StockPilerTabWatch._priv.TrimStatusTooltipRows
local BuildStatusTooltipRows = StockPilerTabWatch._priv.BuildStatusTooltipRows

function StockPilerTabWatch.OnMouseOverEnabled()
    Tip(T("tip.watch.autogrow_master"))
end

function StockPilerTabWatch.OnMouseOverAdditives()
    Tip(T("tip.watch.additives"))
end

-- WAR-64 Luau makes towstring an alias of tostring, so names arrive as "string".
local function IsNamedText(value)
    local kind = type(value)
    if kind ~= "wstring" and kind ~= "string" then
        return false
    end
    return value ~= "" and value ~= L""
end

local function BuyJobName(job)
    local name = type(job) == "table" and (job.name or job.label) or nil
    if IsNamedText(name) then
        return name
    end
    local uid = type(job) == "table" and (tonumber(job.uid) or tonumber(job.uniqueID) or 0) or 0
    local function FromRow(row)
        if type(row) == "table" and row.name ~= nil then
            if IsNamedText(row.name) then
                return row.name
            end
            if type(row.name) ~= "string" and type(row.name) ~= "wstring" then
                return towstring(tostring(row.name))
            end
        end
        return nil
    end
    if uid > 0 then
        local Inv = StockPiler.Inventory
        local named = Inv and Inv.GetSample and FromRow(Inv.GetSample(uid)) or nil
        if named == nil then
            local Items = StockPiler.Items
            named = Items and Items.GetByUid and FromRow(Items.GetByUid(uid)) or nil
        end
        if named == nil and type(GetDatabaseItemData) == "function" then
            local ok, data = pcall(GetDatabaseItemData, uid)
            if ok == true then
                named = FromRow(data)
            end
        end
        if IsNamedText(named) then
            return named
        end
        return towstring(tostring(uid))
    end
    if name == nil then
        return towstring("?")
    end
    return towstring(tostring(name))
end

function StockPilerTabWatch.OnMouseOverAutoBuy()
    local text = T("tip.watch.autobuy")
    local Watch = StockPiler.Watch
    if Watch and Watch.IsOptimisticOutcomeEstimate
        and Watch.IsOptimisticOutcomeEstimate() ~= true
    then
        text = text .. L"\n" .. T("tip.watch.autobuy_optimistic_off")
    end
    local Buy = StockPiler.Buy
    local jobs = Buy and Buy.CollectBuyJobs and Buy.CollectBuyJobs()
    if type(jobs) == "table" and #jobs > 0 then
        local VA = StockPiler.VendorAdapter
        local storeOpen = VA and VA.IsStoreOpen and VA.IsStoreOpen() == true
        local shown = {}
        for i = 1, #jobs do
            local job = jobs[i]
            local growable = type(job) == "table" and (job.growable == true or job.isGrowable == true)
            local special = type(job) == "table" and (job.skillUp == true or job.upgradeSeed == true)
            if storeOpen == true or growable ~= true or special == true then
                shown[#shown + 1] = job
            end
        end
        if #shown > 0 then
            local queueKey = storeOpen == true and "tip.watch.autobuy_queue" or "tip.watch.autobuy_queue_estimate"
            text = text .. L"\n" .. T(queueKey)
            local limit = math.min(#shown, 12)
            for i = 1, limit do
                local job = shown[i]
                local count = 0
                if type(job) == "table" then
                    count = tonumber(job.deficit) or tonumber(job.need) or 0
                end
                text = text .. L"\n" .. T("tip.watch.autobuy_line", { name = BuyJobName(job), count = count })
            end
            if #shown > limit then
                text = text .. L"\n" .. T("tip.watch.autobuy_more", { count = #shown - limit })
            end
            if Buy.EstimateJobsCostBrass then
                local costBrass, pricedN, jobN = Buy.EstimateJobsCostBrass(shown)
                if pricedN > 0 and costBrass > 0 then
                    local brassPerGold = Buy.BRASS_PER_GOLD or 10000
                    local cap = Buy.GetBudgetGold and Buy.GetBudgetGold() or 0
                    local spentBrass = Buy.GetSpentBrass and Buy.GetSpentBrass() or 0
                    local remainBrass = math.max(0, (cap * brassPerGold) - spentBrass)
                    local costLabel = Buy.FormatMoneyBrass and Buy.FormatMoneyBrass(costBrass)
                        or (tostring(costBrass) .. "b")
                    local spentLabel = Buy.FormatMoneyBrass and Buy.FormatMoneyBrass(spentBrass)
                        or tostring(spentBrass)
                    local remainLabel = Buy.FormatMoneyBrass and Buy.FormatMoneyBrass(remainBrass)
                        or (tostring(remainBrass) .. "b")
                    local goldLabel = Buy.FormatGoldAmount and Buy.FormatGoldAmount(cap)
                        or (tostring(cap) .. "g")
                    local costKey = (pricedN >= jobN)
                        and "tip.watch.autobuy_cost"
                        or "tip.watch.autobuy_cost_partial"
                    text = text .. L"\n" .. T(costKey, {
                        cost = costLabel,
                        spent = spentLabel,
                        gold = goldLabel,
                        remain = remainLabel,
                    })
                end
            end
        end
    end
    Tip(text)
end

function StockPilerTabWatch.OnMouseOverAutoBrew()
    if not CanAutoBrewUi() then
        Tip(T("tip.watch.autobrew_need_apo"))
        return
    end
    Tip(T("tip.watch.autobrew"))
end

function StockPilerTabWatch.OnMouseOverHudButton()
    Tip(T("tip.watch.hud_button"))
end

function StockPilerTabWatch.OnMouseOverHudScale()
    local CB = StockPiler.CraftButton
    if not (CB and CB.IsVisible and CB.IsVisible() == true) then
        Tip(T("tip.watch.hud_lock_need_hud"))
        return
    end
    local scale = CB.GetScale and CB.GetScale() or HUD_SCALE_MIN
    Tip(T("tip.watch.hud_scale", { scale = FormatHudScale(scale) }))
end

function StockPilerTabWatch.OnMouseOverCraftMacro()
    Tip(T("tip.watch.craft_macro"))
end

function StockPilerTabWatch.OnMouseOverOptimisticMode()
    Tip(T("tip.watch.optimistic_mode"))
end

function StockPilerTabWatch.OnMouseOverSkillUpSkills()
    local cultKind, apoKind = SkillUpLevelKinds()
    if cultKind == "ready" and apoKind == "ready" then
        Tip(T("tip.watch.skillup_skills"))
        return
    end
    local cultName = T("watch.skill_name_cult")
    local apoName = T("watch.skill_name_apo")
    Tip(T("tip.watch.skillup_why_pair", {
        cult = SkillUpWhyText(cultKind, cultName),
        apo = SkillUpWhyText(apoKind, apoName),
    }))
end

function StockPilerTabWatch.OnMouseOverSeedBufferEnable()
    if not CanAutoGrowUi() then
        Tip(T("tip.watch.cult_required"))
        return
    end
    Tip(T("tip.watch.seed_buffer"))
end

function StockPilerTabWatch.OnMouseOverUpgradeSeeds()
    if not CanAutoGrowUi() then
        Tip(T("tip.watch.cult_required"))
        return
    end
    Tip(T("tip.watch.upgrade_seeds"))
end

function StockPilerTabWatch.OnMouseOverSeedBuffer()
    if not CanAutoGrowUi() then
        Tip(T("tip.watch.cult_required"))
        return
    end
    Tip(T("tip.watch.seed_buffer"))
end

function StockPilerTabWatch.OnMouseOverReserve()
    Tip(T("tip.watch.reserve_chip"))
end

function StockPilerTabWatch.OnMouseOverBudget()
    local Buy = StockPiler.Buy
    local spent = Buy and Buy.GetSpentBrass and Buy.GetSpentBrass() or 0
    local allowance = Buy and Buy.GetBudgetGold and Buy.GetBudgetGold() or 50
    local spentLabel = (Buy and Buy.FormatMoneyBrass and Buy.FormatMoneyBrass(spent))
        or tostring(spent)
    local remain = Buy and Buy.GetAllowanceRemainingBrass and Buy.GetAllowanceRemainingBrass() or 0
    local remainLabel = (Buy and Buy.FormatMoneyBrass and Buy.FormatMoneyBrass(remain))
        or tostring(remain)
    local allowanceLabel = (Buy and Buy.FormatGoldAmount and Buy.FormatGoldAmount(allowance))
        or (tostring(allowance) .. "g")
    local text = T("tip.watch.budget_chip", {
        spent = spentLabel,
        allowance = allowanceLabel,
        remain = remainLabel,
    })
    local Watch = StockPiler.Watch
    local autoBuyOn = Watch and Watch.IsAutoBuyEnabled and Watch.IsAutoBuyEnabled() == true
    local chip = nil
    if autoBuyOn == true and Buy and Buy.GetBudgetChipState then
        chip = Buy.GetBudgetChipState()
    end
    if type(chip) == "table" and chip.state == "short" and tostring(chip.name or "") ~= "" then
        local need = chip.need
        local left = chip.remain
        if Buy.FormatMoneyBrass then
            need = Buy.FormatMoneyBrass(chip.need)
            left = Buy.FormatMoneyBrass(chip.remain)
        end
        text = text .. L"\n" .. T("tip.watch.budget_block", {
            item = chip.name,
            need = need,
            remain = left,
        })
    end
    Tip(text)
end

function StockPilerTabWatch.OnMouseOverBudgetReset()
    Tip(T("tip.watch.budget_reset"))
end

function StockPilerTabWatch.OnMouseOverIcon()
    StockPiler.ViewList.OnRowChildMouseOver()
    local data = RowDataFromActiveChild()
    if not data then
        return
    end
    if IsSkillUpWatchRow(data) then
        local Caps = StockPiler.TradeSkillCaps
        local skillId = 0
        if tostring(data.skillUpKind or "") == "apo" then
            skillId = Caps and Caps.ApothecaryId and Caps.ApothecaryId() or 4
        else
            skillId = Caps and Caps.CultivationId and Caps.CultivationId() or 3
        end
        TipTradeSkill(skillId)
        return
    end
    local uid = tonumber(data.uniqueID) or tonumber(data.plantUid) or 0
    local itemData = data.itemData
    local isPlant = IsPlantWatchRow(data)
    if StockPiler.Inventory then
        if StockPiler.Inventory.GetSample and uid > 0 and isPlant then
            local sample = StockPiler.Inventory.GetSample(uid)
            if type(sample) == "table" then
                itemData = sample
            end
        end
        if StockPiler.Inventory.ResolvePotionItemData then
            itemData = StockPiler.Inventory.ResolvePotionItemData(
                data.potionKey or data.potionBaseKey or data.plantKey,
                uid,
                itemData
            )
            if type(itemData) == "table" then
                data.itemData = itemData
                -- Refresh rarity tint if we just got a richer sample.
                data.nameR, data.nameG, data.nameB = nil, nil, nil
                EnsureWatchNameRarityColors(data)
            end
        end
    end
    local tipOpts = (isPlant or IsUpgradeWatchRow(data)) and { allowWithoutUse = true } or nil
    if StockPiler.Inventory and StockPiler.Inventory.ShowItemTooltip
        and StockPiler.Inventory.ShowItemTooltip(itemData, SystemData.ActiveWindow.name, tipOpts)
    then
        return
    end
    -- Name-only fallback: same variable anchor bags use for item tips (not settings TOP).
    Tooltips.CreateTextOnlyTooltip(
        SystemData.ActiveWindow.name,
        data.name or (isPlant and T("ui.item_fallback") or T("ui.potion_fallback"))
    )
    if StockPiler.Inventory and StockPiler.Inventory.AnchorLikeBagItemTooltip then
        StockPiler.Inventory.AnchorLikeBagItemTooltip()
    elseif Tooltips.AnchorTooltip then
        Tooltips.AnchorTooltip(Tooltips.ANCHOR_WINDOW_VARIABLE, true)
    end
end

function StockPilerTabWatch.OnMouseOverName()
    StockPilerTabWatch.OnMouseOverIcon()
end

function StockPilerTabWatch.OnMouseOverStatus()
    StockPiler.ViewList.OnRowChildMouseOver()
    local data = RowDataFromActiveChild()
    if not data then
        return
    end
    local Planner = StockPiler.Planner
    if Planner and Planner.EnsureWatchRowTip then
        Planner.EnsureWatchRowTip(data)
    end
    local RT = StockPiler.RecipeTooltip
    if not RT or not RT.ShowColoredRows then
        Tip(data.statusText or T("watch.col.status"))
        return
    end

    local engineMax = RT.EnsureRows and RT.EnsureRows(17) or 17
    local snapGen = 0
    if StockPiler.Inventory and StockPiler.Inventory.GetSnapGen then
        snapGen = tonumber(StockPiler.Inventory.GetSnapGen()) or 0
    end
    local genKey = PlanTipCacheKey() .. ":s" .. tostring(snapGen)
    local watchKey = tostring(data.potionKey or data.id or "")
        .. ":k" .. tostring(data.statusKey or "")
        .. ":t" .. ToNarrow(data.statusText or "")
    local cache = StockPilerTabWatch._statusTipCache
    if type(cache) ~= "table" or cache.genKey ~= genKey then
        cache = { genKey = genKey, byWatch = {} }
        StockPilerTabWatch._statusTipCache = cache
    end
    local tipRows = watchKey ~= "" and cache.byWatch[watchKey] or nil
    if type(tipRows) ~= "table" then
        tipRows = BuildStatusTooltipRows(data)
        TrimStatusTooltipRows(tipRows, engineMax)
        if watchKey ~= "" then
            cache.byWatch[watchKey] = tipRows
        end
    end

    -- Long status tip: below the cell so it does not cover the Watch list.
    RT.ShowColoredRows(
        SystemData.ActiveWindow.name,
        tipRows,
        Tooltips.ANCHOR_WINDOW_BOTTOM,
        engineMax
    )
end

--- Harvested plants and seeds in bags. Uses the row and cached counts only.
--- An empty seed link is unknown, not zero seeds.
function StockPilerTabWatch.PlantStockTipText(data)
    if type(data) ~= "table" then
        return L""
    end
    local have = tonumber(data.potionHave) or 0
    local target = data.target
    if target == nil then
        target = data.potionMin
    end
    target = tonumber(target)
    local harvested
    if target ~= nil then
        harvested = T("tip.watch.plants_harvested", {
            have = tostring(have),
            target = tostring(target),
        })
    else
        harvested = T("tip.watch.plants_harvested_plain", {
            have = tostring(have),
        })
    end
    local seedCount = nil
    if data.seedHave ~= nil then
        seedCount = tonumber(data.seedHave) or 0
    else
        local seeds = nil
        local seedUid = tonumber(data.seedUid) or 0
        if seedUid > 0 then
            seeds = { seedUid }
        else
            local plantUid = tonumber(data.plantUid) or tonumber(data.uniqueID) or 0
            local SM = StockPiler.SeedMap
            if plantUid > 0 and SM and SM.GetSeedUidsForPlant then
                local found = SM.GetSeedUidsForPlant(plantUid)
                if type(found) == "table" and #found > 0 then
                    seeds = found
                end
            end
        end
        if type(seeds) == "table" then
            seedCount = 0
            local Inv = StockPiler.Inventory
            for i = 1, #seeds do
                local n = 0
                if Inv and Inv.CountByUid then
                    n = tonumber(Inv.CountByUid(seeds[i])) or 0
                end
                seedCount = seedCount + n
            end
        end
    end
    local seedLine
    if seedCount ~= nil then
        seedLine = T("tip.watch.seeds_in_bags", { count = tostring(seedCount) })
    else
        seedLine = T("tip.watch.seed_link_unknown")
    end
    local function asText(v)
        if type(v) == "wstring" then
            return v
        end
        if v == nil then
            return L""
        end
        return towstring(tostring(v))
    end
    return asText(harvested) .. towstring("\n") .. asText(seedLine)
end

function StockPilerTabWatch.OnMouseOverStock()
    StockPiler.ViewList.OnRowChildMouseOver()
    local data = RowDataFromActiveChild()
    if not data then
        return
    end
    if IsUpgradeWatchRow(data) then
        Tip(T("upgrade.watch.tip"))
        return
    end
    if IsSkillUpWatchRow(data) then
        Tip(T("tip.watch.skillup_metrics"))
        return
    end
    if IsPlantWatchRow(data) then
        Tip(StockPilerTabWatch.PlantStockTipText(data))
        return
    end
    Tip(T("tip.watch.have_target", {
        have = tostring(data.potionHave or 0),
        target = tostring(data.target or 0),
    }))
end

function StockPilerTabWatch.OnMouseOverCraftable()
    StockPiler.ViewList.OnRowChildMouseOver()
    local data = RowDataFromActiveChild()
    if not data or IsPlantWatchRow(data) then
        return
    end
    if IsUpgradeWatchRow(data) then
        Tip(T("upgrade.watch.tip"))
        return
    end
    if IsSkillUpWatchRow(data) then
        Tip(T("tip.watch.skillup_metrics"))
        return
    end
    local craftable = tonumber(data.craftable) or 0
    if craftable <= 0 then
        Tip(T("tip.watch.craftable_none"))
        return
    end
    if data.craftableSafe == true then
        Tip(T("tip.watch.craftable_ready"))
        return
    end
    if data.seedBufferShort == true then
        Tip(T("tip.watch.craftable_seed_buffer"))
        return
    end
    if data.craftableShared == true or tostring(data.statusKey or "") == "ready_to_craft_shared" then
        Tip(T("tip.watch.craftable_shared"))
        return
    end
    Tip(T("tip.watch.craftable_not_ready"))
end

function StockPilerTabWatch.OnMouseOverTarget()
    StockPiler.ViewList.OnRowChildMouseOver()
    local data = RowDataFromActiveChild()
    if data and IsUpgradeWatchRow(data) then
        Tip(T("upgrade.watch.tip"))
        return
    end
    if data and IsSkillUpWatchRow(data) then
        Tip(T("tip.watch.skillup_metrics"))
        return
    end
    Tip(T("tip.watch.target_chip"))
end

function StockPilerTabWatch.OnMouseOverPrio()
    StockPiler.ViewList.OnRowChildMouseOver()
    Tip(T("tip.watch.prio_chip"))
end

function StockPilerTabWatch.OnMouseOverRowAutoGrow()
    StockPiler.ViewList.OnRowChildMouseOver()
    local data = RowDataFromActiveChild()
    if data and IsUpgradeWatchRow(data) then
        Tip(T("upgrade.watch.ag_tip"))
        return
    end
    if data and IsSkillUpWatchRow(data) and tostring(data.skillUpKind or "") == "cult" then
        Tip(T("tip.watch.skillup_cult_autogrow"))
        return
    end
    Tip(T("tip.watch.row_autogrow"))
end

function StockPilerTabWatch.OnMouseOverLoad()
    StockPiler.ViewList.OnRowChildMouseOver()
    local data = RowDataFromActiveChild()
    if StockPiler.BrewTooltip and StockPiler.BrewTooltip.ShowRow then
        StockPiler.BrewTooltip.ShowRow(SystemData.ActiveWindow.name, data)
        return
    end
    Tip(T("watch.col.brew"))
end

if StockPiler.Planner and StockPiler.Planner.SetWatchListSource then
    StockPiler.Planner.SetWatchListSource(function()
        return StockPilerTabWatch.listData, StockPilerTabWatch._boundPlanRows
    end)
end
