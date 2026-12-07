----------------------------------------------------------------
-- StockPiler View/ItemTooltip -- bag-shaped item tips
-- Inv.ShowItemTooltip remains the caller-facing name.
----------------------------------------------------------------

StockPiler = StockPiler or {}
StockPiler.Inventory = StockPiler.Inventory or {}
StockPiler.ItemTooltip = StockPiler.ItemTooltip or {}
local Inv = StockPiler.Inventory

--- CreateItemTooltip assumes bag-shaped fields; pad thin shells (DB/learned) so stock UI does not nil-index.
local function TooltipWString(value)
    if type(value) == "wstring" then
        return value
    end
    if value == nil or type(towstring) ~= "function" then
        return L""
    end
    return towstring(tostring(value))
end

function Inv.NormalizeItemDataForTooltip(itemData)
    if type(itemData) ~= "table" then
        return nil
    end
    local data = {}
    for k, v in pairs(itemData) do
        data[k] = v
    end
    if data.timeLeftBeforeDecay == nil then
        data.timeLeftBeforeDecay = 0
    end
    if data.equipSlot == nil then
        data.equipSlot = 0
    end
    local stacks = tonumber(data.stackCount) or 0
    if stacks < 1 then
        data.stackCount = 1
    end
    if type(data.bonus) ~= "table" then
        data.bonus = {}
    end
    if type(data.flags) ~= "table" then
        data.flags = {}
    end
    if type(data.craftingBonus) ~= "table" then
        data.craftingBonus = {}
    end
    -- SetReqsWithLookup ipairses these; thin DB/learned shells often omit them.
    if type(data.careers) ~= "table" then
        data.careers = {}
    end
    if type(data.races) ~= "table" then
        data.races = {}
    end
    if type(data.slots) ~= "table" then
        data.slots = {}
    end
    if type(data.skills) ~= "table" then
        data.skills = {}
    end
    if data.broken == nil then
        data.broken = false
    end
    if data.sellPrice == nil then
        data.sellPrice = 0
    end
    if data.repairPrice == nil then
        data.repairPrice = 0
    end
    if data.armor == nil then
        data.armor = 0
    end
    if data.dps == nil then
        data.dps = 0
    end
    if data.speed == nil then
        data.speed = 0
    end
    if data.blockRating == nil then
        data.blockRating = 0
    end
    if data.maxEquip == nil then
        data.maxEquip = 0
    end
    if tonumber(data.iLevel) == nil then
        data.iLevel = 0
    end
    -- Character rank requirement for LABEL_MINIMUM_RANK_X. Never invent from iLevel
    -- (crafting mats use iLevel/skillReq = 200; bag tooltips keep level=0).
    if tonumber(data.level) == nil then
        data.level = 0
    end
    if tonumber(data.renown) == nil then
        data.renown = 0
    end
    if tonumber(data.itemSet) == nil then
        data.itemSet = 0
    end
    if data.name == nil or type(data.name) ~= "wstring" then
        data.name = TooltipWString(data.name)
    end
    -- LabelSetText(ItemTooltipDescription, ...) rejects nil and narrow strings.
    -- Learned rows keep the text in descriptionNarrow.
    if data.description == nil or type(data.description) ~= "wstring" then
        data.description = TooltipWString(data.description ~= nil and data.description or data.descriptionNarrow)
    end
    if data.iconNum == nil then
        data.iconNum = 0
    end
    if data.type == nil then
        data.type = tonumber(data.itemType) or 0
    end
    if data.craftingSkillRequirement == nil then
        data.craftingSkillRequirement = 0
    end
    if data.rarity == nil then
        data.rarity = 0
    end
    if data.dyeTintA == nil then
        data.dyeTintA = 0
    end
    if data.dyeTintB == nil then
        data.dyeTintB = 0
    end
    if data.tintA == nil then
        data.tintA = 0
    end
    if data.tintB == nil then
        data.tintB = 0
    end
    if data.isTwoHanded == nil then
        data.isTwoHanded = false
    end
    if data.numEnhancementSlots == nil then
        data.numEnhancementSlots = 0
    end
    if type(data.enhSlot) ~= "table" then
        data.enhSlot = {}
    end
    -- Engine: `customizedIconNum ~= 0` is true when the field is nil; then
    -- AppearanceName gets customizedIconName (also nil) and LabelSetText errors.
    if tonumber(data.customizedIconNum) == nil then
        data.customizedIconNum = 0
    end
    if data.customizedIconName == nil or type(data.customizedIconName) ~= "wstring" then
        data.customizedIconName = TooltipWString(data.customizedIconName)
    end
    return data
end

local function ItemDataHasUseBonus(itemData)
    if type(itemData) ~= "table" or type(itemData.bonus) ~= "table" then
        return false
    end
    local useType = 3
    if GameDefs and GameDefs.ITEMBONUS_USE then
        useType = GameDefs.ITEMBONUS_USE
    end
    for _, bonus in pairs(itemData.bonus) do
        if type(bonus) == "table" and tonumber(bonus.type) == useType and (tonumber(bonus.reference) or 0) > 0 then
            return true
        end
    end
    return false
end

local function PreferRicherItemData(a, b)
    if a == nil then
        return b
    end
    if b == nil then
        return a
    end
    local aUse = ItemDataHasUseBonus(a)
    local bUse = ItemDataHasUseBonus(b)
    if aUse and not bUse then
        return a
    end
    if bUse and not aUse then
        return b
    end
    local aR = tonumber(a.rarity) or 0
    local bR = tonumber(b.rarity) or 0
    if bR > aR then
        return b
    end
    return a
end

--- Overlay iLevel/rarity/skillReq/craftingBonus from Account.items when bag/DB shells omit them.
local function EnrichFromLearned(uid, item)
    if type(item) ~= "table" then
        return item
    end
    local Items = StockPiler.Items
    local learned = Items and Items.AsItemData and Items.AsItemData(uid) or nil
    if type(learned) ~= "table" then
        return item
    end
    local lvl = tonumber(item.iLevel) or 0
    local learnedLvl = tonumber(learned.iLevel) or 0
    if lvl <= 0 and learnedLvl > 0 then
        item.iLevel = learnedLvl
    end
    local req = tonumber(item.craftingSkillRequirement) or tonumber(item.skillReq) or 0
    local learnedReq = tonumber(learned.craftingSkillRequirement) or tonumber(learned.skillReq) or 0
    if req <= 0 and learnedReq > 0 then
        item.craftingSkillRequirement = learnedReq
        item.skillReq = learnedReq
        item.skillLevel = learnedReq
    end
    -- Potion Lvl column uses iLevel; do not write item.level (that is character rank
    -- for Minimum Rank on CreateItemTooltip - bag keeps level=0 on mats).
    if (tonumber(item.iLevel) or 0) <= 0 and learnedReq > 0 then
        item.iLevel = learnedReq
    end
    if (tonumber(item.rarity) or 0) <= 0 and (tonumber(learned.rarity) or 0) > 0 then
        item.rarity = learned.rarity
    end
    if (item.name == nil or item.name == L"") and learned.name ~= nil then
        item.name = learned.name
    end
    if (tonumber(item.iconNum) or 0) <= 0 and (tonumber(learned.iconNum) or 0) > 0 then
        item.iconNum = learned.iconNum
    end
    local function HasCraftBonus(data)
        if type(data) ~= "table" or type(data.craftingBonus) ~= "table" then
            return false
        end
        for _, bonus in pairs(data.craftingBonus) do
            if type(bonus) == "table" and (tonumber(bonus.bonusReference) or 0) > 0 then
                return true
            end
        end
        return false
    end
    if not HasCraftBonus(item) and HasCraftBonus(learned) then
        item.craftingBonus = learned.craftingBonus
    end
    return item
end

--- Overlay rarity/iLevel/name/icon from Account.potions when Items/bags are thin.
local function EnrichFromKnownPotion(uid, item)
    local RS = StockPiler.RecipeSpec
    local potion = nil
    if RS and RS.GetPotion then
        potion = RS.GetPotion(uid)
    end
    if type(potion) ~= "table" then
        return item
    end
    if type(item) ~= "table" then
        item = {
            uniqueID = uid,
            name = potion.name,
            iconNum = tonumber(potion.iconNum) or 0,
            rarity = tonumber(potion.rarity),
            iLevel = tonumber(potion.iLevel) or 0,
            itemSet = 0,
        }
        return item
    end
    if (tonumber(item.rarity) or 0) <= 0 and (tonumber(potion.rarity) or 0) > 0 then
        item.rarity = potion.rarity
    end
    if (tonumber(item.iLevel) or 0) <= 0 and (tonumber(potion.iLevel) or 0) > 0 then
        item.iLevel = potion.iLevel
    end
    if (item.name == nil or item.name == L"") and potion.name ~= nil then
        item.name = potion.name
    end
    if (tonumber(item.iconNum) or 0) <= 0 and (tonumber(potion.iconNum) or 0) > 0 then
        item.iconNum = potion.iconNum
    end
    if item.itemSet == nil and item.rarity ~= nil then
        item.itemSet = 0
    end
    return item
end

function Inv.ItemDataHasUseBonus(itemData)
    return ItemDataHasUseBonus(itemData)
end

--- Prefer bag/sample with Use-bonus; enrich rarity/iLevel from Items then Known Potions.
function Inv.ResolvePotionItemData(potionKey, uid, existing)
    uid = tonumber(uid) or 0
    if uid <= 0 and type(potionKey) == "string" then
        local fromKey = string.match(potionKey, "^uid:(%d+)")
        uid = tonumber(fromKey) or 0
    end
    if uid <= 0 then
        return existing
    end

    local best = type(existing) == "table" and existing or nil
    local sample = Inv.GetSample(uid)
    if type(sample) == "table" then
        best = PreferRicherItemData(best, sample)
    end
    if (not ItemDataHasUseBonus(best)) and type(GetDatabaseItemData) == "function" then
        local ok, data = pcall(GetDatabaseItemData, uid)
        if ok and type(data) == "table" then
            best = PreferRicherItemData(best, data)
        end
    end
    if type(best) ~= "table" and StockPiler.Items and StockPiler.Items.AsItemData then
        best = StockPiler.Items.AsItemData(uid)
    end
    if type(best) == "table" then
        best = EnrichFromLearned(uid, best)
        best = EnrichFromKnownPotion(uid, best)
        if (tonumber(best.uniqueID) or 0) <= 0 then
            best.uniqueID = uid
        end
    else
        best = EnrichFromKnownPotion(uid, nil)
    end
    return best or existing
end

--- Same screen-edge placement bags use (CreateItemTooltip -> ANCHOR_WINDOW_VARIABLE).
function Inv.AnchorLikeBagItemTooltip()
    if not (Tooltips and type(Tooltips.AnchorTooltip) == "function") then
        return
    end
    -- ignoreStaticPlacementOption=true matches CreateItemTooltip / backpack slots.
    Tooltips.AnchorTooltip(Tooltips.ANCHOR_WINDOW_VARIABLE, true)
end

--- Full stock item tooltip. opts.allowWithoutUse: materials/plants (no Use bonus).
--- Anchors like EA_Window_Backpack.MouseOverEquipmentSlot (CreateItemTooltip).
function StockPiler.ItemTooltip.Show(itemData, anchorWindow, opts)
    if type(itemData) ~= "table" or type(Tooltips) ~= "table"
        or type(Tooltips.CreateItemTooltip) ~= "function"
    then
        return false
    end
    opts = type(opts) == "table" and opts or {}
    if opts.allowWithoutUse ~= true and not ItemDataHasUseBonus(itemData) then
        return false
    end
    local data = Inv.NormalizeItemDataForTooltip(itemData)
    if type(data) ~= "table" then
        return false
    end
    local win = anchorWindow or (SystemData and SystemData.ActiveWindow and SystemData.ActiveWindow.name)
    -- Same args as backpackutils: RIGHT + ENABLE_COMPARISON; CreateItemTooltip then
    -- rewrites the anchor to ANCHOR_WINDOW_VARIABLE (quadrant-aware).
    local disableComparison = Tooltips.ENABLE_COMPARISON
    if disableComparison == nil then
        disableComparison = false
    end
    local ok
    if StockPiler.Debug and StockPiler.Debug.TryCallQuiet then
        ok = StockPiler.Debug.TryCallQuiet(
            "Tooltips.CreateItemTooltip",
            Tooltips.CreateItemTooltip,
            data,
            win,
            Tooltips.ANCHOR_WINDOW_RIGHT,
            disableComparison,
            nil,
            nil,
            false
        )
    else
        ok = pcall(
            Tooltips.CreateItemTooltip,
            data,
            win,
            Tooltips.ANCHOR_WINDOW_RIGHT,
            disableComparison,
            nil,
            nil,
            false
        )
    end
    return ok == true
end

function Inv.ShowItemTooltip(itemData, anchorWindow, opts)
    return StockPiler.ItemTooltip.Show(itemData, anchorWindow, opts)
end
