----------------------------------------------------------------
-- StockPiler Buy -- AutoBuy at vendor (independent of AutoGrow)
-- Policy + IssueOne purchase. Callees above callers.
----------------------------------------------------------------

StockPiler = StockPiler or {}
StockPiler.Buy = StockPiler.Buy or {}
local Buy = StockPiler.Buy

Buy.BRASS_PER_GOLD = 10000
Buy.BRASS_PER_SILVER = 100
Buy.MAX_PURCHASES_PER_VISIT = 80
-- Must exceed Scheduler bag coalesce (~2s) or pending buys false no-spend before L0/snap.
Buy.PENDING_BUY_TIMEOUT_SEC = 3.5
Buy.NO_SPEND_COOLDOWN_SEC = 0.75
-- After a false no-spend, still accept bag/money confirm for chat/accounting.
Buy.LATE_CONFIRM_GRACE_SEC = 6.0
-- Brief settle after a confirmed buy before the next BuyItem (back-to-back can no-op).
Buy.POST_BUY_GAP_SEC = 0.35

Buy._jobsCache = nil
Buy._jobsCacheKey = nil
-- Last collected queue, kept after InvalidateJobsCache so the Budget chip
-- does not flip green on a bag snapshot before the plan collects again.
Buy._lastJobs = nil
Buy._storeWasOpen = false
Buy._visitPurchases = 0
Buy._visitSpentBrass = 0
Buy._visitMoneyBrass = 0
Buy._visitBought = 0
Buy._visitStopReason = nil
Buy._queueAnnounceKey = nil
Buy._queuePendingKey = nil
Buy._queueAnnounceDue = nil
Buy._queueHadItems = false
Buy._visitAcquired = Buy._visitAcquired or {}
-- Per confirmed buy: bag arrival clears that credit only (not every open credit).
Buy._visitCreditLedger = Buy._visitCreditLedger or {}
Buy._visitBagSeen = Buy._visitBagSeen or {}
Buy._fillChatPending = Buy._fillChatPending or {}
Buy._allowPlantBuys = false
Buy._planArmedAfterFill = false
Buy._pendingBuy = nil
Buy._issueSeq = 0
Buy._noSpendCooldownUntil = Buy._noSpendCooldownUntil or {}
Buy._lateBuyAttempts = Buy._lateBuyAttempts or {}
Buy._nextBuyAfter = 0
Buy._nextBuyIsCooldown = false
Buy._storeMatchCache = nil
Buy._storeMatchCacheToken = nil

----------------------------------------------------------------
-- Helpers
----------------------------------------------------------------

local function LogBuy(msg)
    if StockPiler.Debug and StockPiler.Debug.LogOp then
        StockPiler.Debug.LogOp("buy", msg)
    end
end

local function Emit(msg, force)
    local line = tostring(msg or "")
    if StockPiler.Debug and StockPiler.Debug.LogAlways then
        StockPiler.Debug.LogAlways(line)
    elseif StockPiler.Debug and StockPiler.Debug.LogOp then
        StockPiler.Debug.LogOp("buy", line)
    end
end

local function PlayerMoneyBrass()
    local VA = StockPiler.VendorAdapter
    if VA and VA.GetPlayerMoneyBrass then
        return tonumber(VA.GetPlayerMoneyBrass()) or 0
    end
    return 0
end

local function NowSec()
    return StockPiler.Util and StockPiler.Util.NowSec and StockPiler.Util.NowSec() or 0
end

local function BagCountUid(uid)
    uid = tonumber(uid) or 0
    if uid <= 0 then
        return 0
    end
    local Inv = StockPiler.Inventory
    if Inv and Inv.CountByUid then
        return tonumber(Inv.CountByUid(uid)) or 0
    end
    return 0
end

--- Crafting-bag destinations (vials, seeds, resin, ...). Main-bag buys skip the gate.
local function ItemGoesToCraftBag(item, job)
    local craftingType = 34
    if GameData and GameData.ItemTypes and GameData.ItemTypes.CRAFTING ~= nil then
        craftingType = tonumber(GameData.ItemTypes.CRAFTING) or craftingType
    end
    if type(item) == "table" and (tonumber(item.type) or 0) == craftingType then
        return true
    end
    local role = tostring(job and job.role or "")
    if role == "container" or role == "main" or role == "stabilizer"
        or role == "ingredient" or role == "stimulant" or role == "goldweed"
    then
        return true
    end
    return job and job.skillUp == true
end

--- Max stack for a buy: item.capacity, bag sample capacity, else 40 for vials / 1 other.
local function ResolveBuyStackCapacity(job, storeItem)
    local BA = StockPiler.BagAdapter
    local vialDefault = (BA and tonumber(BA.DEFAULT_VIAL_STACK)) or 40
    local function fromItem(it)
        if type(it) ~= "table" then
            return 0
        end
        if BA and BA.ItemStackCapacity then
            return tonumber(BA.ItemStackCapacity(it, 0)) or 0
        end
        return tonumber(it.capacity) or 0
    end
    local cap = fromItem(storeItem)
    if cap < 1 then
        local uid = tonumber(storeItem and storeItem.uniqueID)
            or tonumber(job and (job.uid or job.uniqueID))
            or 0
        local Inv = StockPiler.Inventory
        local sample = uid > 0 and Inv and Inv.GetSample and Inv.GetSample(uid)
        cap = fromItem(sample)
    end
    if cap >= 1 then
        return cap
    end
    if job and tostring(job.role or "") == "container" then
        return vialDefault
    end
    return 1
end

--- How many more units of this craft-bag buy fit without packing the bag full.
--- nil = occupancy unknown (do not gate).
local function CraftBagRoomForBuy(job, storeItem)
    if ItemGoesToCraftBag(storeItem, job) ~= true then
        return nil
    end
    local BA = StockPiler.BagAdapter
    if not (BA and BA.CraftBagBuyRoom) then
        return nil
    end
    local uid = tonumber(storeItem and storeItem.uniqueID)
        or tonumber(job and (job.uid or job.uniqueID))
        or 0
    local stackCap = ResolveBuyStackCapacity(job, storeItem)
    return BA.CraftBagBuyRoom(uid, stackCap)
end

local function IsUidOnCooldown(uid)
    uid = tonumber(uid) or 0
    if uid <= 0 then
        return false
    end
    local untilT = tonumber(Buy._noSpendCooldownUntil[uid]) or 0
    if untilT <= 0 then
        return false
    end
    local now = NowSec()
    if now <= 0 then
        return false
    end
    if now >= untilT then
        Buy._noSpendCooldownUntil[uid] = nil
        return false
    end
    return true
end

local function ArmNoSpendCooldown(uid, durationSec)
    uid = tonumber(uid) or 0
    if uid <= 0 then
        return
    end
    local now = NowSec()
    if now <= 0 then
        return
    end
    local dur = tonumber(durationSec)
    if dur == nil or dur <= 0 then
        dur = tonumber(Buy.NO_SPEND_COOLDOWN_SEC) or 2
    end
    Buy._noSpendCooldownUntil[uid] = now + dur
end

local function ClearNoSpendCooldown(uid)
    uid = tonumber(uid) or 0
    if uid > 0 then
        Buy._noSpendCooldownUntil[uid] = nil
    end
end

local function ClearLateAttemptsForUid(uid)
    uid = tonumber(uid) or 0
    if uid <= 0 then
        return
    end
    local list = Buy._lateBuyAttempts
    if type(list) ~= "table" or #list < 1 then
        return
    end
    local keep = {}
    for i = 1, #list do
        local pending = list[i]
        if type(pending) == "table" and (tonumber(pending.uid) or 0) ~= uid then
            keep[#keep + 1] = pending
        end
    end
    Buy._lateBuyAttempts = keep
end

--- Qty still open in late-confirm grace for this uid (0 if none / expired).
--- Blocks IssueOne from rebuying the same uid while bag/money may still catch up (#9).
local function OpenLateQtyForUid(uid)
    uid = tonumber(uid) or 0
    if uid <= 0 then
        return 0
    end
    local list = Buy._lateBuyAttempts
    if type(list) ~= "table" or #list < 1 then
        return 0
    end
    local now = NowSec()
    local total = 0
    for i = 1, #list do
        local pending = list[i]
        if type(pending) == "table" and (tonumber(pending.uid) or 0) == uid then
            local expires = tonumber(pending.expiresAt) or 0
            if expires <= 0 or now <= 0 or now < expires then
                total = total + math.max(1, tonumber(pending.qty) or 1)
            end
        end
    end
    return total
end

--- Brass reserved / budgeted by unexpired late attempts plus any in-flight pending buy.
--- Returns reserveLate, budgetLate (EXE-2).
--- budgetLate sums every unexpired late cost (plus pending) with no skip: GetSpentBrass
--- does not include these until confirm (#46).
--- reserveLate skips late attempts whose money drop already matches their cost so the
--- same brass is not reserved twice while waiting for bag evidence (#26 L2). The skip
--- is window-aware: before testing P, subtract costs of already-skipped attempts S whose
--- drop falls inside P's window (same gate as #45), so an equal-cost pair with one real
--- drop only skips one row (L11).
local function OpenLateCostBrass()
    local now = NowSec()
    local live = PlayerMoneyBrass()
    local reserveLate = 0
    local budgetLate = 0
    local skipped = {}
    local list = Buy._lateBuyAttempts
    if type(list) == "table" then
        for i = 1, #list do
            local pending = list[i]
            if type(pending) == "table" then
                local expires = tonumber(pending.expiresAt) or 0
                if expires <= 0 or now <= 0 or now < expires then
                    local cost = math.max(0, tonumber(pending.costTotal) or 0)
                    local before = tonumber(pending.beforeMoney) or 0
                    local foreign = tonumber(pending.foreignSpend) or 0
                    budgetLate = budgetLate + cost
                    local alreadyDropped = false
                    if live > 0 and before > 0 and cost > 0 then
                        local unexplained = (before - live) - foreign
                        for s = 1, #skipped do
                            local S = skipped[s]
                            local sBefore = tonumber(S.beforeMoney) or 0
                            local sForeign = tonumber(S.foreignSpend) or 0
                            local sCost = math.max(0, tonumber(S.costTotal) or 0)
                            -- S's drop is inside P's window when P.before still
                            -- included it (same threshold shape as #45).
                            if before > (sBefore - sForeign - sCost + 1) then
                                unexplained = unexplained - sCost
                            end
                        end
                        alreadyDropped = unexplained + 1 >= cost and unexplained <= cost + 1
                    end
                    if alreadyDropped == true then
                        skipped[#skipped + 1] = pending
                    else
                        reserveLate = reserveLate + cost
                    end
                end
            end
        end
    end
    local openPending = Buy._pendingBuy
    if type(openPending) == "table" then
        local pendingCost = math.max(0, tonumber(openPending.costTotal) or 0)
        reserveLate = reserveLate + pendingCost
        budgetLate = budgetLate + pendingCost
    end
    return reserveLate, budgetLate
end

--- Open late-confirm brass that still counts against the Budget cap.
local function OpenLateTotalBrass()
    local _, budgetLate = OpenLateCostBrass()
    return budgetLate or 0
end

--- Credit confirmed cost onto other open attempts whose wallet snapshot still
--- included that drop. Attempts issued after the money already left must not
--- get foreignSpend (#31). Visit spent clears on reopen, so the amount lives
--- on the attempt itself (EXE-1, EXE-3). Threshold subtracts the confirmed
--- attempt's own foreignSpend so equal-cost late buys stay credited (#45).
local function NoteForeignSpend(confirmed)
    if type(confirmed) ~= "table" then
        return
    end
    local costTotal = math.max(0, tonumber(confirmed.costTotal) or 0)
    if costTotal <= 0 then
        return
    end
    local exceptUid = tonumber(confirmed.uid) or 0
    local confirmedSeq = tonumber(confirmed.issueSeq) or 0
    local confirmedBefore = tonumber(confirmed.beforeMoney) or 0
    local confirmedForeign = math.max(0, tonumber(confirmed.foreignSpend) or 0)
    local function add(pending)
        if type(pending) ~= "table" then
            return
        end
        if exceptUid > 0 and (tonumber(pending.uid) or 0) == exceptUid then
            return
        end
        local pSeq = tonumber(pending.issueSeq) or 0
        local pBefore = tonumber(pending.beforeMoney) or 0
        if pSeq > confirmedSeq
            and confirmedBefore > 0
            and pBefore <= (confirmedBefore - confirmedForeign - costTotal + 1)
        then
            return
        end
        pending.foreignSpend = (tonumber(pending.foreignSpend) or 0) + costTotal
    end
    local list = Buy._lateBuyAttempts
    if type(list) == "table" then
        for i = 1, #list do
            add(list[i])
        end
    end
    add(Buy._pendingBuy)
end

local function ArmPostBuyGap()
    local now = NowSec()
    local gap = tonumber(Buy.POST_BUY_GAP_SEC) or 0.35
    if now > 0 and gap > 0 then
        Buy._nextBuyAfter = now + gap
    end
    Buy._nextBuyIsCooldown = false
end

local function ArmCooldownResume(soonest)
    if soonest ~= nil then
        local cur = tonumber(Buy._nextBuyAfter) or 0
        if soonest > cur then
            Buy._nextBuyAfter = soonest
        end
    end
    Buy._nextBuyIsCooldown = true
end

local function MaybeWakeForShortGap()
    local wait = (tonumber(Buy._nextBuyAfter) or 0) - NowSec()
    if wait <= (tonumber(Buy.POST_BUY_GAP_SEC) or 0.35) then
        if StockPiler.Scheduler and StockPiler.Scheduler.WakeAutoBuy then
            StockPiler.Scheduler.WakeAutoBuy()
        end
    end
end

--- Negative and positive FindStoreMatch results for one store generation + bag snap.
--- Unbuyable jobs must not walk every store row on every frame.
local function StoreMatchCacheToken()
    local VA = StockPiler.VendorAdapter
    local gen = VA and tonumber(VA._matchIndexGen) or 0
    local Inv = StockPiler.Inventory
    local snap = Inv and Inv.GetSnapGen and tonumber(Inv.GetSnapGen()) or 0
    return tostring(gen) .. ":" .. tostring(snap)
end

local function CachedFindStoreMatch(job, slot)
    local token = StoreMatchCacheToken()
    if Buy._storeMatchCacheToken ~= token or type(Buy._storeMatchCache) ~= "table" then
        Buy._storeMatchCacheToken = token
        Buy._storeMatchCache = {}
    end
    local uid = 0
    local specKey = ""
    if type(job) == "table" then
        uid = tonumber(job.uid) or tonumber(job.uniqueID) or 0
        specKey = tostring(job.specKey or job.acquireKey or "")
    end
    local id = tostring(slot or 0) .. ":" .. tostring(uid) .. ":" .. specKey
    local hit = Buy._storeMatchCache[id]
    if type(hit) == "table" then
        if hit.miss == true then
            return nil, 0
        end
        return hit.item, hit.cost
    end
    local item, cost = Buy.FindStoreMatch(job)
    cost = tonumber(cost) or 0
    if type(item) ~= "table" then
        Buy._storeMatchCache[id] = { miss = true }
        return nil, 0
    end
    Buy._storeMatchCache[id] = { item = item, cost = cost }
    return item, cost
end

local function IsGrowableStoreItem(item)
    if type(item) ~= "table" then
        return false
    end
    local cult = tonumber(item.cultivationType) or 0
    local seed = (GameData and GameData.CultivationTypes and GameData.CultivationTypes.SEED) or 1
    local spore = (GameData and GameData.CultivationTypes and GameData.CultivationTypes.SPORE) or 5
    return cult == seed or cult == spore
end

--- Soil / Water / Nutrient - never AutoBuy as recipe mats (same skill tier != match).
local function IsCultivationAdditiveStoreItem(item)
    if type(item) ~= "table" then
        return false
    end
    local MS = StockPiler.MaterialSpec
    if MS and MS.IsCultivationAdditive then
        return MS.IsCultivationAdditive(item) == true
    end
    local cult = tonumber(item.cultivationType) or 0
    local soil = (GameData and GameData.CultivationTypes and GameData.CultivationTypes.SOIL) or 2
    local water = (GameData and GameData.CultivationTypes and GameData.CultivationTypes.WATERCAN) or 3
    local nutrient = (GameData and GameData.CultivationTypes and GameData.CultivationTypes.NUTRIENT) or 4
    return cult == soil or cult == water or cult == nutrient
end

local function StoreItemRejectedForBuy(item, job)
    if IsCultivationAdditiveStoreItem(item) then
        return true
    end
    if type(job) == "table" and (job.skillUp == true or job.upgradeSeed == true) then
        return false
    end
    if Buy._allowPlantBuys ~= true and IsGrowableStoreItem(item) then
        return true
    end
    return false
end

local function HasAltCurrency(item)
    local alt = item and item.altCurrency
    if type(alt) ~= "table" then
        return false
    end
    if #alt > 0 then
        return true
    end
    for _ in pairs(alt) do
        return true
    end
    return false
end

local function VisitAcquired(key)
    if key == nil then
        return 0
    end
    return tonumber(Buy._visitAcquired[key]) or 0
end

local function AddVisitAcquired(key, n, uid, bagAt)
    if key == nil then
        return
    end
    n = tonumber(n) or 0
    if n == 0 then
        return
    end
    Buy._visitAcquired[key] = VisitAcquired(key) + n
    uid = tonumber(uid) or 0
    if uid <= 0 then
        return
    end
    bagAt = tonumber(bagAt)
    if bagAt == nil then
        bagAt = BagCountUid(uid)
    end
    if Buy._visitBagSeen[uid] == nil then
        Buy._visitBagSeen[uid] = bagAt
    end
    local ledger = Buy._visitCreditLedger
    ledger[#ledger + 1] = { key = key, uid = uid, qty = n }
end

--- Drop visit credit only for buys whose items have actually reached the bag.
local function SettleVisitAcquiredFromBags()
    local ledger = Buy._visitCreditLedger
    if type(ledger) ~= "table" or #ledger == 0 then
        return
    end
    local seen = Buy._visitBagSeen
    local byUid = {}
    local uidOrder = {}
    for i = 1, #ledger do
        local entry = ledger[i]
        local uid = tonumber(entry.uid) or 0
        if byUid[uid] == nil then
            byUid[uid] = {}
            uidOrder[#uidOrder + 1] = uid
        end
        local list = byUid[uid]
        list[#list + 1] = entry
    end
    local keep = {}
    for i = 1, #uidOrder do
        local uid = uidOrder[i]
        local entries = byUid[uid]
        local current = BagCountUid(uid)
        local cursor = tonumber(seen[uid])
        if cursor == nil then
            cursor = current
        end
        local gain = current - cursor
        if gain < 0 then
            gain = 0
            cursor = current
        end
        for j = 1, #entries do
            local entry = entries[j]
            local qty = tonumber(entry.qty) or 0
            if gain > 0 and qty > 0 then
                local take = gain
                if take > qty then
                    take = qty
                end
                gain = gain - take
                qty = qty - take
                local left = VisitAcquired(entry.key) - take
                if left > 0 then
                    Buy._visitAcquired[entry.key] = left
                else
                    Buy._visitAcquired[entry.key] = nil
                end
                entry.qty = qty
            end
            if (tonumber(entry.qty) or 0) > 0 then
                keep[#keep + 1] = entry
            end
        end
        seen[uid] = current
    end
    Buy._visitCreditLedger = keep
end

local function JobAcquireKey(job, item)
    if type(job) == "table" and job.acquireKey ~= nil then
        return tostring(job.acquireKey)
    end
    local uid = 0
    if type(item) == "table" then
        uid = tonumber(item.uniqueID) or tonumber(item.id) or 0
    end
    if uid <= 0 and type(job) == "table" then
        uid = tonumber(job.uid) or tonumber(job.uniqueID) or 0
    end
    if uid > 0 then
        return "uid:" .. tostring(uid)
    end
    if type(job) == "table" and job.specKey ~= nil then
        return "sk:" .. tostring(job.specKey)
    end
    return nil
end

--- Visit credit key for a buy job. Pass the store row when the uid lives there.
local function VisitJobKey(job, item)
    return JobAcquireKey(job, item)
end

local function ReconcileVisitAcquiredWithBags()
    SettleVisitAcquiredFromBags()
end

--- Brass -> backpack-style money string. Prefers MoneyFrame coin icons (gold /
--- silver / brass) for chat and tips; falls back to compact "Ng Ns Nb" text.
--- Always a wstring so callers can concatenate it with L"...".
function Buy.FormatMoneyBrass(brass)
    brass = math.max(0, math.floor((tonumber(brass) or 0) + 1e-9))
    if MoneyFrame and MoneyFrame.FormatMoneyString then
        local ok, text = pcall(MoneyFrame.FormatMoneyString, brass, true, true)
        if ok and text ~= nil and text ~= L"" and text ~= "" then
            return text
        end
    end
    local perGold = Buy.BRASS_PER_GOLD or 10000
    local perSilver = Buy.BRASS_PER_SILVER or 100
    local g = math.floor(brass / perGold)
    local rem = brass - (g * perGold)
    local s = math.floor(rem / perSilver)
    local b = rem - (s * perSilver)
    local text
    if g > 0 then
        if s > 0 and b > 0 then
            text = string.format("%dg %ds %db", g, s, b)
        elseif s > 0 then
            text = string.format("%dg %ds", g, s)
        elseif b > 0 then
            text = string.format("%dg %db", g, b)
        else
            text = string.format("%dg", g)
        end
    elseif s > 0 then
        if b > 0 then
            text = string.format("%ds %db", s, b)
        else
            text = string.format("%ds", s)
        end
    else
        text = string.format("%db", b)
    end
    return towstring(text)
end

--- Whole-gold amount (Reserve / Budget caps) as icon money.
function Buy.FormatGoldAmount(gold)
    gold = math.max(0, math.floor(tonumber(gold) or 0))
    return Buy.FormatMoneyBrass(gold * (Buy.BRASS_PER_GOLD or 10000))
end

local function FormatSpentLabel(brass)
    return Buy.FormatMoneyBrass(brass)
end

local function ChatMaterialFill(uid, name, count, spentBrass)
    local CC = StockPiler.CraftChatAdapter
    local spentLabel = FormatSpentLabel(spentBrass)
    if CC and CC.PrintParts and CC.ItemLink then
        CC.PrintParts(
            L"AutoBuy: " .. towstring(tostring(count)) .. L"x ",
            CC.ItemLink(uid, name),
            L" (spent ",
            spentLabel,
            L")"
        )
    elseif CC and CC.PrintWithItem then
        local spentNarrow = spentLabel
        if type(spentLabel) == "wstring" and StockPiler.Util and StockPiler.Util.ToNarrow then
            spentNarrow = StockPiler.Util.ToNarrow(spentLabel)
        end
        CC.PrintWithItem(
            "AutoBuy: " .. tostring(count) .. "x ",
            uid,
            name,
            " (spent " .. tostring(spentNarrow) .. ")"
        )
    elseif CC and CC.PrintParts then
        CC.PrintParts(
            L"AutoBuy: " .. towstring(tostring(count)) .. L"x "
                .. towstring(tostring(name or "?"))
                .. L" (spent ",
            spentLabel,
            L")"
        )
    end
end

local function NarrowChatName(name)
    if type(name) == "wstring" then
        if StockPiler.Util and StockPiler.Util.ToNarrow then
            name = StockPiler.Util.ToNarrow(name)
        elseif type(WStringToString) == "function" then
            name = WStringToString(name)
        else
            name = tostring(name)
        end
    end
    name = tostring(name or "")
    if name == "" then
        return ""
    end
    return name
end

--- Bag sample, learned catalog, then the item database. Empty when unknown.
local function CatalogNameForUid(uid)
    uid = tonumber(uid) or 0
    if uid <= 0 then
        return ""
    end
    local Inv = StockPiler.Inventory
    local sample = Inv and Inv.GetSample and Inv.GetSample(uid)
    if type(sample) == "table" then
        local fromBag = NarrowChatName(sample.name)
        if fromBag ~= "" then
            return fromBag
        end
    end
    local Items = StockPiler.Items
    if Items and Items.GetByUid then
        local row = Items.GetByUid(uid)
        if type(row) == "table" then
            local fromItems = NarrowChatName(row.name)
            if fromItems ~= "" then
                return fromItems
            end
        end
    end
    if type(GetDatabaseItemData) == "function" then
        local ok, data = pcall(GetDatabaseItemData, uid)
        if ok and type(data) == "table" then
            local fromDb = NarrowChatName(data.name)
            if fromDb ~= "" then
                return fromDb
            end
        end
    end
    return ""
end

local function JobChatName(job)
    if type(job) ~= "table" then
        return "?"
    end
    local name = NarrowChatName(job.name or job.label)
    if name ~= "" then
        return name
    end
    local uid = tonumber(job.uid) or tonumber(job.uniqueID) or 0
    if uid > 0 then
        local found = CatalogNameForUid(uid)
        if found ~= "" then
            return found
        end
        return tostring(uid)
    end
    return "?"
end

local function CoerceChat(value)
    if value == nil then
        return L""
    end
    if type(value) == "wstring" then
        return value
    end
    return towstring(tostring(value))
end

--- Item link when chat can make one, otherwise the resolved name.
local function QueueItemLabel(job)
    local uid = 0
    if type(job) == "table" then
        uid = tonumber(job.uid) or tonumber(job.uniqueID) or 0
    end
    local name = JobChatName(job)
    if uid > 0 and name == tostring(uid) then
        name = ""
    end
    local CC = StockPiler.CraftChatAdapter
    if uid > 0 and CC and CC.ItemLink then
        local fallback = nil
        if name ~= "" and name ~= "?" then
            fallback = name
        end
        local link = CC.ItemLink(uid, fallback)
        if link ~= nil and link ~= L"" and link ~= "" then
            return link
        end
    end
    if name ~= "" then
        return CoerceChat(name)
    end
    if uid > 0 then
        return CoerceChat(tostring(uid))
    end
    return CoerceChat("?")
end

--- Unit cost for a buy job: open store match, else last recorded vendor price.
function Buy.GetJobUnitCost(job)
    if type(job) ~= "table" then
        return 0, false
    end
    local VA = StockPiler.VendorAdapter
    local storeOpen = VA and VA.IsStoreOpen and VA.IsStoreOpen() == true
    if storeOpen == true and Buy.FindStoreMatch then
        local item, unitCost = Buy.FindStoreMatch(job)
        unitCost = tonumber(unitCost) or 0
        if type(item) == "table" and unitCost > 0 then
            return unitCost, true
        end
        local matchUid = type(item) == "table"
            and (tonumber(item.uniqueID) or tonumber(item.id) or 0) or 0
        if matchUid > 0 and StockPiler.Knowledge and StockPiler.Knowledge.GetVendorCost then
            local known = tonumber(StockPiler.Knowledge.GetVendorCost(matchUid)) or 0
            if known > 0 then
                return known, true
            end
        end
    end
    local Know = StockPiler.Knowledge
    if Know and Know.GetVendorCost then
        local uid = tonumber(job.uid) or tonumber(job.uniqueID) or 0
        local known = tonumber(Know.GetVendorCost(uid)) or 0
        if known > 0 then
            return known, true
        end
    end
    return 0, false
end

--- Sum known unit costs * deficit. Returns totalBrass, pricedCount, jobCount.
function Buy.EstimateJobsCostBrass(jobs)
    local total = 0
    local priced = 0
    local n = 0
    if type(jobs) ~= "table" then
        return 0, 0, 0
    end
    for i = 1, #jobs do
        local job = jobs[i]
        local deficit = tonumber(job and job.deficit) or 0
        if deficit > 0 then
            n = n + 1
            local unit = Buy.GetJobUnitCost(job)
            if unit > 0 then
                total = total + unit * deficit
                priced = priced + 1
            end
        end
    end
    return total, priced, n
end

local QUEUE_ANNOUNCE_DEBOUNCE_SEC = 0.85

local function PlanGenForBuyJobs()
    local Planner = StockPiler.Planner
    local gen = 0
    if Planner and type(Planner.GetPlanGen) == "function" then
        gen = tonumber(Planner.GetPlanGen()) or 0
    elseif Planner then
        gen = tonumber(Planner._planGen) or 0
    end
    local PS = StockPiler.PlanSnapshot
    if PS and type(PS.Get) == "function" then
        local plan = PS.Get()
        local snap = type(plan) == "table" and tonumber(plan.planGen) or 0
        if snap > gen then
            gen = snap
        end
    end
    return gen
end

local function JobsCacheKey()
    local Inv = StockPiler.Inventory
    local snapGen = Inv and Inv.GetSnapGen and Inv.GetSnapGen() or 0
    local Caps = StockPiler.TradeSkillCaps
    local skillHash = Caps and Caps.LevelsHash and Caps.LevelsHash() or ""
    local watchGen = StockPiler.Watch and StockPiler.Watch.GetGen and StockPiler.Watch.GetGen() or 0
    local skillUpHash = "0"
    local SkillUp = StockPiler.SkillUp
    if SkillUp then
        local parts = {}
        if SkillUp.IsCultEnabled and SkillUp.IsCultEnabled() == true then
            parts[#parts + 1] = "c:" .. tostring(SkillUp.TargetMaxSkill and SkillUp.TargetMaxSkill() or 0)
        end
        if SkillUp.IsApoEnabled and SkillUp.IsApoEnabled() == true then
            parts[#parts + 1] = "a:" .. tostring(SkillUp.ApoTargetTier and SkillUp.ApoTargetTier() or 0)
                .. "/" .. tostring(SkillUp.ApoContainerBuyTarget and SkillUp.ApoContainerBuyTarget() or 0)
                .. "/" .. tostring(SkillUp.CountApoContainers and SkillUp.CountApoContainers() or 0)
        end
        if #parts > 0 then
            skillUpHash = table.concat(parts, "|")
        end
    end
    local UpgradeSeed = StockPiler.UpgradeSeed
    local upgradeHash = "0"
    if UpgradeSeed and UpgradeSeed.IsEnabled and UpgradeSeed.IsEnabled() == true then
        upgradeHash = "1"
    end
    local Watch = StockPiler.Watch
    local opt = "1"
    if Watch and Watch.IsOptimisticOutcomeEstimate
        and Watch.IsOptimisticOutcomeEstimate() ~= true
    then
        opt = "0"
    end
    return tostring(snapGen) .. ":" .. tostring(watchGen) .. ":" .. tostring(skillHash)
        .. ":" .. tostring(Buy._allowPlantBuys and 1 or 0) .. ":" .. skillUpHash .. ":" .. upgradeHash
        .. ":" .. opt .. ":" .. tostring(PlanGenForBuyJobs())
end

local function QueueFingerprint(jobs)
    local parts = {}
    if type(jobs) ~= "table" then
        return ""
    end
    for i = 1, #jobs do
        local job = jobs[i]
        local deficit = tonumber(job and job.deficit) or 0
        if deficit > 0 then
            local id = tostring(job.acquireKey or job.specKey or job.uid or job.uniqueID or i)
            parts[#parts + 1] = id .. "=" .. tostring(deficit)
        end
    end
    table.sort(parts)
    return table.concat(parts, "|")
end

local function PrintQueueMessage(jobs)
    local list = nil
    local limit = 6
    local shown = 0
    for i = 1, #(jobs or {}) do
        local job = jobs[i]
        local deficit = tonumber(job and job.deficit) or 0
        if deficit > 0 then
            shown = shown + 1
            if shown <= limit then
                local piece = QueueItemLabel(job) .. CoerceChat(" x" .. tostring(deficit))
                -- {list} is substituted with gsub. A "%" in a link is a capture
                -- marker, so fall back to the plain name when one is present.
                if string.find(NarrowChatName(piece), "%%", 1) ~= nil then
                    local plain = JobChatName(job)
                    if plain == "" then
                        plain = "?"
                    end
                    piece = CoerceChat(plain .. " x" .. tostring(deficit))
                end
                if list == nil then
                    list = piece
                else
                    list = list .. CoerceChat(", ") .. piece
                end
            end
        end
    end
    local T = (StockPiler.Util and StockPiler.Util.T) or StockPiler.T
    local CC = StockPiler.CraftChatAdapter
    local function Chat(msg)
        if CC and CC.Print then
            CC.Print(msg)
        elseif StockPiler.Debug and StockPiler.Debug.Print then
            StockPiler.Debug.Print(msg)
        end
    end
    if shown <= 0 then
        if Buy._queueHadItems == true then
            local msg = T and T("buy.queue.cleared") or L"<icon02486> AutoBuy queue cleared."
            Chat(msg)
            Buy._queueHadItems = false
        end
        return
    end
    Buy._queueHadItems = true
    if list == nil then
        list = CoerceChat("")
    end
    if shown > limit then
        list = list .. CoerceChat(", +" .. tostring(shown - limit) .. " more")
    end
    local estBrass, pricedN, jobN = Buy.EstimateJobsCostBrass(jobs)
    local priced = pricedN > 0 and estBrass > 0
    local brassPerGold = Buy.BRASS_PER_GOLD or 10000
    local cap = Buy.GetBudgetGold and Buy.GetBudgetGold() or 0
    local spentBrass = Buy.GetSpentBrass and Buy.GetSpentBrass() or 0
    local remainBrass = math.max(0, (cap * brassPerGold) - spentBrass)
    local costKey = (pricedN >= jobN and jobN > 0)
        and "buy.queue.announce_cost"
        or "buy.queue.announce_cost_partial"
    local msg
    if priced then
        msg = T and T(costKey, {
            list = list,
            cost = FormatSpentLabel(estBrass),
            spent = FormatSpentLabel(spentBrass),
            gold = Buy.FormatGoldAmount(cap),
            remain = FormatSpentLabel(remainBrass),
        })
    else
        msg = T and T("buy.queue.announce", { list = list })
    end
    if msg == nil then
        if priced then
            msg = L"<icon02486> AutoBuy queue: " .. towstring(list)
                .. L". Cost " .. FormatSpentLabel(estBrass)
                .. L" (Budget " .. FormatSpentLabel(spentBrass) .. L" / "
                .. Buy.FormatGoldAmount(cap) .. L", "
                .. FormatSpentLabel(remainBrass) .. L" left)."
        else
            msg = L"<icon02486> AutoBuy queue: " .. towstring(list) .. L"."
        end
    end
    Chat(msg)
    LogBuy("queue-announce n=" .. tostring(shown)
        .. " priced=" .. tostring(pricedN) .. "/" .. tostring(jobN)
        .. " estBrass=" .. tostring(estBrass)
        .. " list=" .. NarrowChatName(list))
end

--- Debounced: one chat line whenever the shortage fingerprint changes.
local function ScheduleQueueAnnounce(jobs)
    if Buy.IsEnabled() ~= true then
        return
    end
    local key = QueueFingerprint(jobs)
    if key == (Buy._queueAnnounceKey or "") then
        Buy._queuePendingKey = nil
        Buy._queueAnnounceDue = nil
        return
    end
    if key == Buy._queuePendingKey and Buy._queueAnnounceDue ~= nil then
        -- Same pending change: keep the original due time.
        return
    end
    Buy._queuePendingKey = key
    Buy._queuePendingJobs = jobs
    Buy._queueAnnounceDue = NowSec() + QUEUE_ANNOUNCE_DEBOUNCE_SEC
end

--- One collect for a plan update. A matching jobs cache is not collected again.
local function ArmPlanQueueAnnounce()
    if Buy.IsEnabled() ~= true then
        Buy._planQueueAnnouncePending = nil
        return false
    end
    local key = JobsCacheKey()
    if type(Buy._jobsCache) == "table" and Buy._jobsCacheKey == key then
        local fp = QueueFingerprint(Buy._jobsCache)
        if fp == (Buy._queueAnnounceKey or "") and Buy._queueAnnounceDue == nil then
            return false
        end
        ScheduleQueueAnnounce(Buy._jobsCache)
    else
        Buy._suppressQueueSchedule = true
        local ok, jobs = pcall(Buy.CollectBuyJobs)
        Buy._suppressQueueSchedule = false
        if ok ~= true then
            return false
        end
        ScheduleQueueAnnounce(type(jobs) == "table" and jobs or {})
    end
    if Buy._queueAnnounceDue == nil then
        return false
    end
    -- Plan updates chat on this evaluation instead of waiting out the buy debounce.
    Buy._queueAnnounceDue = 0
    return true
end

function Buy.FlushQueueAnnounce()
    if Buy._planQueueAnnouncePending == true then
        Buy._planQueueAnnouncePending = nil
        local FW = StockPiler.FrameWork
        if FW and type(FW.Cancel) == "function" then
            FW.Cancel("Buy.PlanQueueAnnounce")
        end
        ArmPlanQueueAnnounce()
    end
    local due = tonumber(Buy._queueAnnounceDue)
    if due == nil then
        return false
    end
    local now = NowSec()
    if now > 0 and due > 0 and now < due then
        return false
    end
    local key = Buy._queuePendingKey
    Buy._queueAnnounceDue = nil
    Buy._queuePendingKey = nil
    local jobs = Buy._queuePendingJobs
    Buy._queuePendingJobs = nil
    if key == nil then
        return false
    end
    if key == (Buy._queueAnnounceKey or "") then
        return false
    end
    -- The plan-update pass already filled this cache. Do not collect again.
    local cacheFresh = type(jobs) == "table"
        and type(Buy._jobsCache) == "table"
        and Buy._jobsCacheKey ~= nil
        and Buy._jobsCacheKey == JobsCacheKey()
        and jobs == Buy._jobsCache
    if cacheFresh ~= true and Buy.CollectBuyJobs then
        Buy._suppressQueueSchedule = true
        local ok, fresh = pcall(Buy.CollectBuyJobs)
        Buy._suppressQueueSchedule = false
        if ok and type(fresh) == "table" then
            jobs = fresh
            key = QueueFingerprint(fresh)
            if key == (Buy._queueAnnounceKey or "") then
                return false
            end
        end
    end
    Buy._queueAnnounceKey = key
    PrintQueueMessage(type(jobs) == "table" and jobs or {})
    return true
end

--- Re-evaluate after Optimistic / watch settings (vendor need not be open).
function Buy.NotifyQueueMaybeChanged()
    Buy.InvalidateJobsCache()
    if Buy.IsEnabled() ~= true then
        Buy._queuePendingKey = nil
        Buy._queueAnnounceDue = nil
        Buy._queuePendingJobs = nil
        return
    end
    Buy._suppressQueueSchedule = true
    local ok, jobs = pcall(Buy.CollectBuyJobs)
    Buy._suppressQueueSchedule = false
    if not ok then
        jobs = {}
    end
    jobs = type(jobs) == "table" and jobs or {}
    local key = QueueFingerprint(jobs)
    if key == (Buy._queueAnnounceKey or "") then
        return
    end
    -- Settings toggles should chat immediately (no debounce wait).
    Buy._queueAnnounceDue = nil
    Buy._queuePendingKey = nil
    Buy._queuePendingJobs = nil
    Buy._queueAnnounceKey = key
    PrintQueueMessage(jobs)
end

local function FlushFillChat()
    for key, row in pairs(Buy._fillChatPending) do
        if type(row) == "table" and (tonumber(row.count) or 0) > 0 then
            ChatMaterialFill(row.uid, row.name, row.count, row.spent)
        end
        Buy._fillChatPending[key] = nil
    end
end

local function NoteFillProgress(job, item, bought, unitCost)
    local key = JobAcquireKey(job, item) or "?"
    local row = Buy._fillChatPending[key]
    if type(row) ~= "table" then
        row = {
            uid = tonumber(item and item.uniqueID) or tonumber(job and job.uid) or 0,
            name = (item and item.name) or (job and job.name),
            count = 0,
            spent = 0,
            need = tonumber(job and job.deficit) or 0,
        }
        Buy._fillChatPending[key] = row
    end
    bought = tonumber(bought) or 0
    unitCost = tonumber(unitCost) or 0
    row.count = (tonumber(row.count) or 0) + bought
    row.spent = (tonumber(row.spent) or 0) + unitCost * bought
    local need = tonumber(row.need) or 0
    local acquired = VisitAcquired(key)
    -- Print when this material's need is filled, or immediately if visit already stopped
    -- (pending buy confirmed after store close - FlushFillChat already ran).
    if (need > 0 and acquired >= need) or Buy._visitStopReason ~= nil then
        ChatMaterialFill(row.uid, row.name, row.count, row.spent)
        Buy._fillChatPending[key] = nil
    end
end

--- Apply confirmed spend only (money/bag moved).
local function AccountConfirmedBuy(pending, liveMoney)
    if type(pending) ~= "table" then
        return
    end
    local qty = math.max(1, tonumber(pending.qty) or 1)
    local unitCost = tonumber(pending.unitCost) or 0
    local costTotal = tonumber(pending.costTotal) or (unitCost * qty)
    -- Count this spend against other open attempts before dropping same-uid rows.
    NoteForeignSpend(pending)
    -- A live confirm owns this uid - do not also late-confirm the same bag gain.
    ClearLateAttemptsForUid(pending.uid)
    ClearNoSpendCooldown(pending.uid)
    local key = pending.key
    Buy._visitPurchases = (tonumber(Buy._visitPurchases) or 0) + 1
    Buy._visitSpentBrass = (tonumber(Buy._visitSpentBrass) or 0) + costTotal
    Buy._visitBought = (tonumber(Buy._visitBought) or 0) + qty
    Buy._visitMoneyBrass = tonumber(liveMoney) or PlayerMoneyBrass()
    ArmPostBuyGap()
    local Watch = StockPiler.Watch
    if Watch and Watch.AddAutoBuySpentBrass then
        Watch.AddAutoBuySpentBrass(costTotal)
    end
    -- Remember paid unit price for tip/queue when the vendor is closed later.
    if unitCost > 0 and StockPiler.Knowledge and StockPiler.Knowledge.RememberVendorCost then
        local payUid = tonumber(pending.uid) or 0
        if payUid > 0 then
            StockPiler.Knowledge.RememberVendorCost(payUid, unitCost)
        end
        local jobUid = type(pending.job) == "table"
            and (tonumber(pending.job.uid) or tonumber(pending.job.uniqueID) or 0) or 0
        if jobUid > 0 and jobUid ~= payUid then
            StockPiler.Knowledge.RememberVendorCost(jobUid, unitCost)
        end
    end
    local Bus = StockPiler.EventBus
    if Bus and Bus.FireWatchUiDirty then
        Bus.FireWatchUiDirty({ reason = "autobuy-spent" })
    end
    AddVisitAcquired(key, qty, pending.uid, pending.bagBefore)
    if type(pending.job) == "table" and type(pending.item) == "table" then
        NoteFillProgress(pending.job, pending.item, qty, unitCost)
    elseif (tonumber(pending.uid) or 0) > 0 then
        -- Still announce when job/item tables were dropped but uid is known.
        NoteFillProgress(
            { uid = pending.uid, deficit = qty, acquireKey = pending.key },
            { uniqueID = pending.uid, name = pending.name },
            qty,
            unitCost
        )
    end
    LogBuy(string.format(
        "purchase uid=%s qty=%d cost=%d spent=%d moneyLeft=%d remainingWas=%d",
        tostring(pending.uid or 0),
        qty,
        costTotal,
        tonumber(Buy._visitSpentBrass) or 0,
        tonumber(Buy._visitMoneyBrass) or 0,
        tonumber(pending.remainingWas) or 0
    ))
end

--- Money drop not already accounted to other confirmed purchases.
--- nil when the money read is missing (live/before 0), so a failed read
--- cannot confirm a buy.
local function UnexplainedMoneyDrop(pending, live)
    if type(pending) ~= "table" then
        return nil
    end
    local before = tonumber(pending.beforeMoney) or 0
    live = tonumber(live) or 0
    if live <= 0 or before <= 0 then
        return nil
    end
    return (before - live) - (tonumber(pending.foreignSpend) or 0)
end

--- 1 brass tolerance, same window as the old `before - cost + 1` bound.
--- The upper bound is required: a larger drop belongs to a different purchase.
local function CostsMatchDrop(sumCost, unexplained)
    sumCost = tonumber(sumCost) or 0
    if unexplained == nil or sumCost <= 0 then
        return false
    end
    return unexplained + 1 >= sumCost and unexplained <= sumCost + 1
end

local function BagEvidenceOk(pending, bagNow)
    if type(pending) ~= "table" then
        return false
    end
    local uid = tonumber(pending.uid) or 0
    local qty = math.max(1, tonumber(pending.qty) or 1)
    bagNow = tonumber(bagNow)
    if bagNow == nil then
        bagNow = BagCountUid(uid)
    end
    local bagBefore = tonumber(pending.bagBefore) or 0
    return uid > 0 and bagNow >= (bagBefore + qty)
end

local function MaskHasBit(mask, index)
    local bit = 2 ^ (index - 1)
    return math.floor(mask / bit) % 2 >= 1
end

--- Unique subset of attempts whose costs explain each member's money drop.
--- Two different subsets that both fit means the drop is ambiguous: return nil
--- and wait for a bag count instead of crediting the wrong item.
local function UniqueMoneySubset(attempts, live)
    local n = #attempts
    if n < 1 or n > 8 then
        return nil
    end
    local found = nil
    local limit = (2 ^ n) - 1
    for mask = 1, limit do
        local sumCost = 0
        local members = {}
        for i = 1, n do
            if MaskHasBit(mask, i) then
                local pending = attempts[i]
                sumCost = sumCost + math.max(0, tonumber(pending.costTotal) or 0)
                members[#members + 1] = pending
            end
        end
        local consistent = sumCost > 0
        for i = 1, #members do
            if not CostsMatchDrop(sumCost, UnexplainedMoneyDrop(members[i], live)) then
                consistent = false
                break
            end
        end
        if consistent then
            if found ~= nil then
                return nil
            end
            found = members
        end
    end
    return found
end

--- Late attempts plus the in-flight pending buy (one row per uid).
--- Equal-cost drops must see both so UniqueMoneySubset can stay ambiguous (#30).
local function MoneyCandidates()
    local open = {}
    local seen = {}
    local rows = Buy._lateBuyAttempts
    if type(rows) == "table" then
        for i = 1, #rows do
            local pending = rows[i]
            if type(pending) == "table" then
                local uid = tonumber(pending.uid) or 0
                if uid > 0 and seen[uid] ~= true then
                    seen[uid] = true
                    open[#open + 1] = pending
                end
            end
        end
    end
    local pending = Buy._pendingBuy
    if type(pending) == "table" then
        local uid = tonumber(pending.uid) or 0
        if uid > 0 and seen[uid] ~= true then
            open[#open + 1] = pending
        end
    end
    return open
end

--- Keep a timed-out pending buy so a late bag/money snap can still chat.
local function StashLateBuyAttempt(pending)
    if type(pending) ~= "table" then
        return
    end
    local now = NowSec()
    local grace = tonumber(Buy.LATE_CONFIRM_GRACE_SEC) or 6
    local list = Buy._lateBuyAttempts
    if type(list) ~= "table" then
        list = {}
        Buy._lateBuyAttempts = list
    end
    list[#list + 1] = {
        beforeMoney = tonumber(pending.beforeMoney) or 0,
        bagBefore = tonumber(pending.bagBefore) or 0,
        unitCost = tonumber(pending.unitCost) or 0,
        costTotal = tonumber(pending.costTotal) or 0,
        qty = math.max(1, tonumber(pending.qty) or 1),
        key = pending.key,
        uid = tonumber(pending.uid) or 0,
        name = pending.name,
        at = tonumber(pending.at) or now,
        expiresAt = now + grace,
        job = pending.job,
        item = pending.item,
        remainingWas = pending.remainingWas,
        foreignSpend = tonumber(pending.foreignSpend) or 0,
        issueSeq = tonumber(pending.issueSeq) or 0,
        late = true,
    }
end

--- Bag evidence, or money evidence when the pending buy is in the unique
--- money subset of MoneyCandidates (late + pending). Equal-cost ambiguity
--- falls through to bag (#30 / L12).
local function PendingConfirmable(pending, live, bagNow)
    if type(pending) ~= "table" then
        return false
    end
    live = tonumber(live) or PlayerMoneyBrass()
    if BagEvidenceOk(pending, bagNow) then
        return true
    end
    local costTotal = tonumber(pending.costTotal) or 0
    if not CostsMatchDrop(costTotal, UnexplainedMoneyDrop(pending, live)) then
        return false
    end
    local subset = UniqueMoneySubset(MoneyCandidates(), live)
    if type(subset) ~= "table" then
        return false
    end
    for i = 1, #subset do
        if subset[i] == pending then
            return true
        end
    end
    return false
end

--- Confirm buys that timed out as no-spend before inventory/money caught up.
--- Bag evidence is per uid. Money evidence must be a unique subset of late
--- attempts plus the in-flight pending buy, so one purchase cannot confirm a
--- different item (EXE-1 / #30). Only late members are confirmed here; the
--- pending buy is left to ResolvePendingBuy.
local function TryLateConfirmBuys()
    local list = Buy._lateBuyAttempts
    if type(list) ~= "table" or #list < 1 then
        return false
    end
    local now = NowSec()
    local any = false
    local live = PlayerMoneyBrass()

    local function activeLateAttempts()
        local open = {}
        local seen = {}
        local rows = Buy._lateBuyAttempts
        if type(rows) ~= "table" then
            return open
        end
        for i = 1, #rows do
            local pending = rows[i]
            if type(pending) == "table" then
                local uid = tonumber(pending.uid) or 0
                if uid > 0 and seen[uid] ~= true then
                    seen[uid] = true
                    open[#open + 1] = pending
                end
            end
        end
        return open
    end

    local function confirm(pending, how)
        local uid = tonumber(pending.uid) or 0
        if uid <= 0 then
            return false
        end
        ClearNoSpendCooldown(uid)
        AccountConfirmedBuy(pending, live)
        LogBuy(string.format(
            "late-confirm uid=%s qty=%d bag=%d->%d via=%s",
            tostring(uid),
            math.max(1, tonumber(pending.qty) or 1),
            tonumber(pending.bagBefore) or 0,
            BagCountUid(uid),
            tostring(how)
        ))
        any = true
        return true
    end

    local open = activeLateAttempts()
    for i = 1, #open do
        local pending = open[i]
        if BagEvidenceOk(pending) then
            confirm(pending, "bag")
            live = PlayerMoneyBrass()
        end
    end

    local guard = 0
    while guard < 8 do
        guard = guard + 1
        local beforeCount = type(Buy._lateBuyAttempts) == "table" and #Buy._lateBuyAttempts or 0
        local subset = UniqueMoneySubset(MoneyCandidates(), live)
        if type(subset) ~= "table" or #subset < 1 then
            break
        end
        local confirmedAny = false
        for i = 1, #subset do
            if subset[i].late == true then
                confirm(subset[i], "money")
                confirmedAny = true
            end
        end
        local afterCount = type(Buy._lateBuyAttempts) == "table" and #Buy._lateBuyAttempts or 0
        if confirmedAny ~= true or afterCount >= beforeCount then
            break
        end
        live = PlayerMoneyBrass()
    end

    local keep = {}
    local rows = Buy._lateBuyAttempts
    if type(rows) == "table" then
        for i = 1, #rows do
            local pending = rows[i]
            if type(pending) == "table" then
                local uid = tonumber(pending.uid) or 0
                local expires = tonumber(pending.expiresAt) or 0
                if expires > 0 and now > 0 and now >= expires then
                    LogBuy(string.format(
                        "late-confirm-expire uid=%s qty=%d",
                        tostring(uid),
                        math.max(1, tonumber(pending.qty) or 1)
                    ))
                    if uid > 0 then
                        ClearNoSpendCooldown(uid)
                    end
                else
                    keep[#keep + 1] = pending
                end
            end
        end
    end
    Buy._lateBuyAttempts = keep
    return any
end

--- Resolve open pending buy: confirm spend, timeout no-spend, or still waiting.
--- Money alone confirms only when the pending buy is in the unique money
--- subset of MoneyCandidates (late + pending). Equal-cost ambiguity falls
--- through to bag evidence (#30).
--- @return "confirmed"|"waiting"|"no-spend"|nil
local function ResolvePendingBuy()
    local pending = Buy._pendingBuy
    if type(pending) ~= "table" then
        return nil
    end
    local live = PlayerMoneyBrass()
    local before = tonumber(pending.beforeMoney) or 0
    local costTotal = tonumber(pending.costTotal) or 0
    local qty = math.max(1, tonumber(pending.qty) or 1)
    local uid = tonumber(pending.uid) or 0
    local bagNow = BagCountUid(uid)
    local bagBefore = tonumber(pending.bagBefore) or 0
    if PendingConfirmable(pending, live, bagNow) then
        AccountConfirmedBuy(pending, live > 0 and live or before)
        Buy._pendingBuy = nil
        return "confirmed"
    end
    local at = tonumber(pending.at) or 0
    local now = NowSec()
    local timeout = tonumber(Buy.PENDING_BUY_TIMEOUT_SEC) or 3.5
    if at > 0 and now > 0 and (now - at) >= timeout then
        if live <= 0 or live >= before then
            LogBuy(string.format(
                "buy-no-spend uid=%s qty=%d cost=%d before=%d live=%d bag=%d->%d",
                tostring(uid),
                qty,
                costTotal,
                before,
                live,
                bagBefore,
                bagNow
            ))
            StashLateBuyAttempt(pending)
            -- Hold the uid for the full late-confirm grace (not the short chill),
            -- so IssueOne cannot rebuy while bag/money may still land (#9).
            ArmNoSpendCooldown(uid, Buy.LATE_CONFIRM_GRACE_SEC)
            Buy._pendingBuy = nil
            return "no-spend"
        end
        -- Money dropped some but not full cost yet - keep waiting briefly.
        if (now - at) < (timeout + 1) then
            return "waiting"
        end
        LogBuy(string.format(
            "buy-no-spend uid=%s partial before=%d live=%d",
            tostring(uid),
            before,
            live
        ))
        StashLateBuyAttempt(pending)
        ArmNoSpendCooldown(uid, Buy.LATE_CONFIRM_GRACE_SEC)
        Buy._pendingBuy = nil
        return "no-spend"
    end
    return "waiting"
end

--- Confirm or drop open pending before visit-stop chat (store often closes mid-confirm).
--- After ResolvePendingBuy returns "waiting", inputs are unchanged this frame, so
--- re-evaluating cannot succeed; stash for late confirm instead (L12).
local function FinalizePendingBuyForStop()
    local pending = Buy._pendingBuy
    if type(pending) ~= "table" then
        return
    end
    local state = ResolvePendingBuy()
    if state == "confirmed" or state == "no-spend" then
        return
    end
    local uid = tonumber(pending.uid) or 0
    local live = PlayerMoneyBrass()
    local bagNow = BagCountUid(uid)
    local bagBefore = tonumber(pending.bagBefore) or 0
    local qty = math.max(1, tonumber(pending.qty) or 1)
    local before = tonumber(pending.beforeMoney) or 0
    LogBuy(string.format(
        "pending-drop-on-stop uid=%s qty=%d bag=%d->%d money=%d->%d",
        tostring(uid),
        qty,
        bagBefore,
        bagNow,
        before,
        live
    ))
    -- Store often closes before bag/money catch up - keep grace for chat.
    StashLateBuyAttempt(pending)
    Buy._pendingBuy = nil
end

local function ChatVisitStop(reason)
    if Buy._visitStopReason ~= nil then
        return
    end
    TryLateConfirmBuys()
    FinalizePendingBuyForStop()
    Buy._visitStopReason = tostring(reason or "stop")
    FlushFillChat()
    local bought = tonumber(Buy._visitBought) or 0
    local spent = tonumber(Buy._visitSpentBrass) or 0
    local CC = StockPiler.CraftChatAdapter
    -- Reserve/budget often stop before any purchase this visit; still tell the player
    -- once (same latch as other visit stops). Other reasons keep the bought>0 debug line.
    if Buy._visitStopReason == "reserve"
        or Buy._visitStopReason == "budget"
        or Buy._visitStopReason == "craft_bag"
    then
        local T = (StockPiler.Util and StockPiler.Util.T) or StockPiler.T
        local msg = nil
        if Buy._visitStopReason == "reserve" then
            local gold = Buy.GetReserveGold and Buy.GetReserveGold() or 0
            msg = T and T("buy.blocked.reserve", { gold = Buy.FormatGoldAmount(gold) })
                or (L"<icon02486> AutoBuy paused - gold is at or below your Reserve ("
                    .. Buy.FormatGoldAmount(gold) .. L").")
        elseif Buy._visitStopReason == "budget" then
            local totalSpent = math.max(
                spent,
                (tonumber(Buy.GetSpentBrass and Buy.GetSpentBrass()) or 0)
                    + (tonumber(OpenLateTotalBrass and OpenLateTotalBrass()) or 0)
            )
            local cap = Buy.GetBudgetGold and Buy.GetBudgetGold() or 0
            local detail = Buy._budgetBlockDetail
            Buy._budgetBlockDetail = nil
            local remainBrass = 0
            local needBrass = 0
            local itemName = ""
            if type(detail) == "table" then
                remainBrass = tonumber(detail.remain) or 0
                needBrass = tonumber(detail.need) or 0
                itemName = tostring(detail.name or "")
            else
                local brassPer = Buy.BRASS_PER_GOLD or 10000
                remainBrass = math.max(0, (cap * brassPer) - totalSpent)
            end
            -- Under the cap but the next unit does not fit: say so, with the item.
            if remainBrass > 0 and needBrass > 0 and itemName ~= "" then
                msg = T and T("buy.blocked.budget_short", {
                    item = itemName,
                    need = FormatSpentLabel(needBrass),
                    remain = FormatSpentLabel(remainBrass),
                    gold = Buy.FormatGoldAmount(cap),
                })
                    or (L"<icon02486> AutoBuy paused - not enough Budget left for "
                        .. towstring(itemName)
                        .. L" (need " .. FormatSpentLabel(needBrass)
                        .. L", " .. FormatSpentLabel(remainBrass)
                        .. L" of " .. Buy.FormatGoldAmount(cap) .. L" left).")
            else
                msg = T and T("buy.blocked.budget", {
                    spent = FormatSpentLabel(totalSpent),
                    gold = Buy.FormatGoldAmount(cap),
                })
                    or (L"<icon02486> AutoBuy paused - Budget spent ("
                        .. FormatSpentLabel(totalSpent) .. L" / "
                        .. Buy.FormatGoldAmount(cap) .. L").")
            end
        else
            msg = T and T("buy.blocked.craft_bag")
                or L"<icon02486> AutoBuy paused - craft bag full; bought what fit, rest waits for space."
        end
        if CC and CC.Print then
            CC.Print(msg)
        elseif StockPiler.Debug and StockPiler.Debug.Print then
            StockPiler.Debug.Print(msg)
        end
    elseif CC and CC.PrintParts and bought > 0 then
        CC.PrintParts(
            L"AutoBuy: visit stop (" .. towstring(tostring(Buy._visitStopReason))
                .. L") bought=" .. towstring(tostring(bought))
                .. L" spent=",
            FormatSpentLabel(spent)
        )
    elseif CC and CC.Print and bought > 0 then
        CC.Print(L"AutoBuy: visit stop (" .. towstring(tostring(Buy._visitStopReason))
            .. L") bought=" .. towstring(tostring(bought))
            .. L" spent=" .. FormatSpentLabel(spent))
    end
    LogBuy("visit-stop " .. Buy._visitStopReason
        .. " bought=" .. tostring(bought) .. " spent=" .. tostring(spent))
end

local function WakeBrewAfterBuyFill(reason)
    reason = tostring(reason or "buy-fill")
    local Planner = StockPiler.Planner
    local PS = StockPiler.PlanSnapshot
    local plan = PS and PS.Get and PS.Get()
    local planRows = type(plan) == "table" and plan.rows or nil
    if not (type(planRows) == "table" and #planRows > 0)
        and Planner and Planner.SyncLiveStatusClosedWindow
    then
        Planner.SyncLiveStatusClosedWindow()
    end
    if Planner and Planner.LiveRecount then
        -- Have warms on the inventory FrameWork slice. Do not bag-walk here.
        Planner.LiveRecount({
            clearClosedSnap = true,
            invalidateStamps = true,
            allowWarmHave = false,
            syncSnapshot = true,
        })
    end
    local Brew = StockPiler.Brew
    if Brew and Brew.InvalidateCanBrewCache then
        Brew.InvalidateCanBrewCache()
    end
    if Brew and Brew.MaybeNotifyBrewReady then
        Brew.MaybeNotifyBrewReady()
    end
    local Bus = StockPiler.EventBus
    if Bus and Bus.FireFooterDirty then
        Bus.FireFooterDirty({ reason = "buy-fill" })
    end
    if StockPiler.Ui and StockPiler.Ui.BypassWatchThrottle then
        StockPiler.Ui.BypassWatchThrottle()
    end
    if Bus and Bus.FireWatchUiDirty then
        Bus.FireWatchUiDirty({ immediate = true, recount = true, reason = "buy-fill" })
    end
    LogBuy("wake-brew-after-fill reason=" .. reason)
end

local function ArmPlanAfterBuyFill(reason)
    if Buy._planArmedAfterFill == true then
        return
    end
    if (tonumber(Buy._visitBought) or 0) <= 0 then
        return
    end
    Buy._planArmedAfterFill = true
    -- Batch invalidate after visit - no per-purchase Flatten.
    if StockPiler.PlanSnapshot and StockPiler.PlanSnapshot.Invalidate then
        StockPiler.PlanSnapshot.Invalidate()
    end
    if StockPiler.Scheduler and StockPiler.Scheduler.EnqueuePlanRebuild then
        StockPiler.Scheduler.EnqueuePlanRebuild({ reason = reason or "buy-fill" })
    end
    -- Do not wait for coalesced rebuild / vendor-open Watch defer - wake Brew now.
    WakeBrewAfterBuyFill(reason or "buy-fill")
end

local function ResetVisit()
    -- Vendor reopen used to drop unconfirmed buys before their bag/money
    -- evidence arrived (EXE-3). Confirm what we can, stash the in-flight
    -- broadcast, and let the rest expire by time only.
    local lateConfirmed = TryLateConfirmBuys() == true
    local pendingConfirmed = false
    if type(Buy._pendingBuy) == "table" then
        local state = ResolvePendingBuy()
        if state == "confirmed" then
            pendingConfirmed = true
        elseif type(Buy._pendingBuy) == "table" then
            StashLateBuyAttempt(Buy._pendingBuy)
            Buy._pendingBuy = nil
        end
    end
    -- Only re-arm when this reopen actually confirmed something. Store-close
    -- may have already armed; clearing the latch lets late confirms wake Brew
    -- without an extra rebuild on every reopen (L10 / #26 L3).
    if lateConfirmed or pendingConfirmed then
        Buy._planArmedAfterFill = false
        ArmPlanAfterBuyFill("visit-reset")
    end
    Buy._visitPurchases = 0
    Buy._visitSpentBrass = 0
    Buy._visitMoneyBrass = PlayerMoneyBrass()
    Buy._visitBought = 0
    Buy._visitStopReason = nil
    Buy._budgetBlockDetail = nil
    Buy._visitAcquired = {}
    Buy._visitCreditLedger = {}
    Buy._visitBagSeen = {}
    Buy._fillChatPending = {}
    Buy._planArmedAfterFill = false
    Buy._pendingBuy = nil
    Buy._noSpendCooldownUntil = {}
    Buy._nextBuyAfter = 0
    Buy.InvalidateJobsCache()
end

local function BeginVisitIfNeeded()
    local VA = StockPiler.VendorAdapter
    local open = VA and VA.IsStoreOpen and VA.IsStoreOpen() == true
    if open and Buy._storeWasOpen ~= true then
        ResetVisit()
        local Caps = StockPiler.TradeSkillCaps
        Buy._allowPlantBuys = not (Caps and Caps.CanAutoGrow and Caps.CanAutoGrow() == true)
        if VA.RefreshMatchIndex then
            VA.RefreshMatchIndex()
        end
        if StockPiler.Scheduler and StockPiler.Scheduler.WakeAutoBuy then
            StockPiler.Scheduler.WakeAutoBuy()
        end
        LogBuy("visit-open allowPlantBuys=" .. tostring(Buy._allowPlantBuys))
    elseif not open and Buy._storeWasOpen == true then
        ChatVisitStop("close")
        ArmPlanAfterBuyFill("store-close")
        -- idle-no-jobs may have armed already; still paint Watch now that the store is gone.
        if (tonumber(Buy._visitBought) or 0) > 0 then
            WakeBrewAfterBuyFill("store-close")
        end
        Buy.InvalidateJobsCache()
        -- Refine was deferred while the store was open (SendUseItem closes vendor).
        if StockPiler.Refine and StockPiler.Refine.MarkRefineDue then
            StockPiler.Refine.MarkRefineDue("store-close")
        end
        Buy.OnVendorClosed()
    end
    Buy._storeWasOpen = open == true
    return open == true
end

----------------------------------------------------------------
-- Public settings / cache
----------------------------------------------------------------

function Buy.IsEnabled()
    local Watch = StockPiler.Watch
    if not Watch or not Watch.IsAutoBuyEnabled or Watch.IsAutoBuyEnabled() ~= true then
        return false
    end
    local Caps = StockPiler.TradeSkillCaps
    if Caps and Caps.CanAutoBuy and Caps.CanAutoBuy() ~= true then
        return false
    end
    return true
end

--- Hold Watch rebind only while this visit is still purchasing. After fill/stop,
--- Watch must paint Buy flasks/materials -> Ready even if the store stays open.
function Buy.ShouldDeferWatchPaint()
    if Buy.IsEnabled() ~= true then
        return false
    end
    local VA = StockPiler.VendorAdapter
    if not VA or not VA.IsStoreOpen or VA.IsStoreOpen() ~= true then
        return false
    end
    return Buy._visitStopReason == nil
end

function Buy.GetReserveGold()
    local Watch = StockPiler.Watch
    if Watch and Watch.GetAutoBuyReserveGold then
        return Watch.GetAutoBuyReserveGold()
    end
    return 10
end

function Buy.GetBudgetGold()
    local Watch = StockPiler.Watch
    if Watch and Watch.GetAutoBuyBudgetGold then
        return Watch.GetAutoBuyBudgetGold()
    end
    return 50
end

--- Lifetime AutoBuy spend against the hard allowance (persisted).
function Buy.GetSpentBrass()
    local Watch = StockPiler.Watch
    if Watch and Watch.GetAutoBuySpentBrass then
        return Watch.GetAutoBuySpentBrass()
    end
    return 0
end

function Buy.GetAllowanceRemainingBrass()
    local budget = Buy.GetBudgetGold() * (Buy.BRASS_PER_GOLD or 10000)
    return math.max(0, budget - Buy.GetSpentBrass())
end

function Buy.IsAllowanceExhausted()
    return Buy.GetAllowanceRemainingBrass() <= 0
end

--- Store-match cache only. nil means unknown (do not walk the vendor).
--- false means this generation already recorded a miss. true means a hit.
local function CachedStoreSellsJob(job, index)
    local VA = StockPiler.VendorAdapter
    if not (VA and VA.IsStoreOpen and VA.IsStoreOpen() == true) then
        return nil
    end
    if Buy._storeMatchCacheToken ~= StoreMatchCacheToken()
        or type(Buy._storeMatchCache) ~= "table"
    then
        return nil
    end
    local uid = 0
    local specKey = ""
    if type(job) == "table" then
        uid = tonumber(job.uid) or tonumber(job.uniqueID) or 0
        specKey = tostring(job.specKey or job.acquireKey or "")
    end
    local id = tostring(index or 0) .. ":" .. tostring(uid) .. ":" .. specKey
    local hit = Buy._storeMatchCache[id]
    if type(hit) ~= "table" then
        return nil
    end
    if hit.miss == true then
        return false
    end
    return type(hit.item) == "table"
end

--- Unit price already known for a queued job. Table lookup only: no bag or vendor walk.
local function KnownQueuedUnitCost(job)
    if type(job) ~= "table" then
        return 0
    end
    local uid = tonumber(job.uid) or tonumber(job.uniqueID) or tonumber(job.seedUid) or 0
    local known = 0
    if uid > 0 and StockPiler.Knowledge and StockPiler.Knowledge.GetVendorCost then
        known = tonumber(StockPiler.Knowledge.GetVendorCost(uid)) or 0
    end
    if known <= 0 then
        known = tonumber(job.unitCost) or tonumber(job.vendorCost) or 0
    end
    return known
end

--- Budget chip: green when the next queued unit fits or has no known price,
--- amber when that unit costs more than Left, red when nothing is left.
--- Fresh jobs cache, else the last collected queue. No bag or vendor walk.
function Buy.GetBudgetChipState()
    local remain = Buy.GetAllowanceRemainingBrass()
    if remain <= 0 then
        return { state = "spent", remain = 0, need = 0, name = "" }
    end
    local jobs = nil
    if type(Buy._jobsCache) == "table" and Buy._jobsCacheKey == JobsCacheKey() then
        jobs = Buy._jobsCache
    elseif type(Buy._lastJobs) == "table" then
        jobs = Buy._lastJobs
    end
    if type(jobs) ~= "table" then
        return { state = "ok", remain = remain, need = 0, name = "" }
    end
    for i = 1, #jobs do
        local job = jobs[i]
        local deficit = tonumber(job and job.deficit) or 0
        if type(job) == "table" and deficit >= 1 then
            local sells = CachedStoreSellsJob(job, i)
            if sells ~= false then
                local cost = KnownQueuedUnitCost(job)
                if cost <= 0 then
                    return { state = "ok", remain = remain, need = 0, name = "" }
                end
                if cost > remain then
                    return {
                        state = "short",
                        remain = remain,
                        need = cost,
                        name = NarrowChatName(job.name or job.label),
                    }
                end
                return { state = "ok", remain = remain, need = cost, name = "" }
            end
        end
    end
    return { state = "ok", remain = remain, need = 0, name = "" }
end

function Buy.InvalidateJobsCache()
    Buy._jobsCache = nil
    Buy._jobsCacheKey = nil
end

--- Drop the display queue when the character changes or the UI shuts down.
--- A bag snapshot only invalidates the fresh cache; it keeps _lastJobs.
function Buy.ForgetQueuedJobs()
    Buy.InvalidateJobsCache()
    Buy._lastJobs = nil
end

--- Clear craft-bag stop when a craft-bound job again has room (partial stack or free slot).
--- Remaining deficit stays on the job (want - have); this visit just continues buying.
function Buy.TryResumeCraftBagStop(via)
    if Buy._visitStopReason ~= "craft_bag" then
        return false
    end
    if not Buy.IsEnabled() then
        return false
    end
    local VA = StockPiler.VendorAdapter
    if not VA or not VA.IsStoreOpen or VA.IsStoreOpen() ~= true then
        return false
    end
    Buy.InvalidateJobsCache()
    ReconcileVisitAcquiredWithBags()
    local jobs = Buy.CollectBuyJobs() or {}
    local hasRoom = false
    for i = 1, #jobs do
        local job = jobs[i]
        if type(job) == "table" and (tonumber(job.deficit) or 0) >= 1 then
            local item = Buy.FindStoreMatch and select(1, Buy.FindStoreMatch(job))
            if type(item) == "table" then
                local key = VisitJobKey(job, item)
                local uid = tonumber(item.uniqueID) or tonumber(job.seedUid) or tonumber(job.uid) or 0
                local lateQty = OpenLateQtyForUid(uid)
                local remaining = (tonumber(job.deficit) or 0) - VisitAcquired(key) - lateQty
                if remaining >= 1 then
                    -- Unknown occupancy (nil) must not block resume; only hard zero room does.
                    local room = CraftBagRoomForBuy(job, item)
                    if room == nil or (room - VisitAcquired(key) - lateQty) >= 1 then
                        hasRoom = true
                        break
                    end
                end
            end
        end
    end
    if hasRoom ~= true then
        return false
    end
    local was = Buy._visitStopReason
    Buy._visitStopReason = nil
    Buy.InvalidateJobsCache()
    LogBuy(string.format(
        "resume clear-stop was=%s via=%s",
        tostring(was),
        tostring(via or "?")
    ))
    if StockPiler.Scheduler and StockPiler.Scheduler.WakeAutoBuy then
        StockPiler.Scheduler.WakeAutoBuy()
    end
    return true
end

--- Clear visit money-gate stop when allowance/reserve again permits buying.
--- Does not wipe lifetime spent (use ResetAllowanceSpent for that).
function Buy.ClearMoneyGateStop(via)
    if Buy._visitStopReason ~= "reserve" and Buy._visitStopReason ~= "budget" then
        return false
    end
    local was = Buy._visitStopReason
    via = tostring(via or "?")
    if was == "budget" and via ~= "reset-spent" then
        if Buy.IsAllowanceExhausted() then
            return false
        end
    end
    Buy._visitStopReason = nil
    Buy._pendingBuy = nil
    Buy._noSpendCooldownUntil = {}
    Buy._visitMoneyBrass = PlayerMoneyBrass()
    Buy.InvalidateJobsCache()
    LogBuy(string.format(
        "resume clear-stop was=%s via=%s money=%d spentBrass=%d reserveGold=%d budgetGold=%d",
        tostring(was),
        via,
        tonumber(Buy._visitMoneyBrass) or 0,
        Buy.GetSpentBrass(),
        Buy.GetReserveGold(),
        Buy.GetBudgetGold()
    ))
    if StockPiler.Scheduler and StockPiler.Scheduler.WakeAutoBuy then
        StockPiler.Scheduler.WakeAutoBuy()
    end
    return true
end

function Buy.ResetAllowanceSpent()
    local Watch = StockPiler.Watch
    if Watch and Watch.ResetAutoBuySpentBrass then
        Watch.ResetAutoBuySpentBrass()
    end
    Buy.ClearMoneyGateStop("reset-spent")
    Buy.InvalidateJobsCache()
    LogBuy("allowance-spent-reset")
    local Bus = StockPiler.EventBus
    if Bus and Bus.FireWatchUiDirty then
        Bus.FireWatchUiDirty({ immediate = true, reason = "allowance-reset" })
    end
    local VA = StockPiler.VendorAdapter
    if VA and VA.IsStoreOpen and VA.IsStoreOpen() == true then
        if StockPiler.Scheduler and StockPiler.Scheduler.WakeAutoBuy then
            StockPiler.Scheduler.WakeAutoBuy()
        end
    end
    return true
end

function Buy.OnMoneySettingsChanged()
    -- Raising allowance (or lowering reserve) can unblock; never wipe spent here.
    Buy.ClearMoneyGateStop("money-chip")
    Buy.InvalidateJobsCache()
    local VA = StockPiler.VendorAdapter
    if VA and VA.IsStoreOpen and VA.IsStoreOpen() == true then
        if StockPiler.Scheduler and StockPiler.Scheduler.WakeAutoBuy then
            StockPiler.Scheduler.WakeAutoBuy()
        end
    end
end

--- Merchant window closed. Drop the one-shot refine stall tip and resume
--- planting/refine that was held while SendUseItem would have ended the visit.
function Buy.OnVendorClosed()
    if StockPiler.Refine and StockPiler.Refine.ClearBlockedNotify then
        StockPiler.Refine.ClearBlockedNotify()
    end
    if StockPiler.Scheduler and StockPiler.Scheduler.WakeAutoGrow then
        StockPiler.Scheduler.WakeAutoGrow()
    end
end

function Buy.OnStoreShow()
    local SU = StockPiler.SkillUp
    if SU then
        -- Last visit's empty vial shelf does not apply to this one.
        SU._apoNoVendorContainer = nil
    end
    local VA = StockPiler.VendorAdapter
    if VA and VA.EnsureStoreHook then
        VA.EnsureStoreHook()
    end
    if VA and VA.FlushPendingStoreRefresh then
        VA.FlushPendingStoreRefresh()
    end
    BeginVisitIfNeeded()
    if StockPiler.Scheduler and StockPiler.Scheduler.WakeAutoBuy then
        StockPiler.Scheduler.WakeAutoBuy()
    end
end

----------------------------------------------------------------
-- Jobs (fair max bottle-gap focus)
----------------------------------------------------------------

function Buy.CollectBuyJobs()
    local cacheKey = JobsCacheKey()
    if type(Buy._jobsCache) == "table" and Buy._jobsCacheKey == cacheKey then
        if Buy._suppressQueueSchedule ~= true then
            ScheduleQueueAnnounce(Buy._jobsCache)
        end
        return Buy._jobsCache
    end

    local jobs = {}
    local Planner = StockPiler.Planner
    if Planner and Planner.CollectVendorBuyJobs then
        jobs = Planner.CollectVendorBuyJobs({
            allowPlantBuys = Buy._allowPlantBuys == true,
        }) or {}
    end

    -- Reject growables when CanAutoGrow (allowPlantBuys false).
    if Buy._allowPlantBuys ~= true and type(jobs) == "table" then
        local filtered = {}
        for i = 1, #jobs do
            local job = jobs[i]
            local growable = job and (job.growable == true or job.isGrowable == true)
            if not growable or (job and (job.skillUp == true or job.upgradeSeed == true)) then
                filtered[#filtered + 1] = job
            end
        end
        jobs = filtered
    end

    -- SkillUp Cult: buy matching main seeds when idle and bags are empty.
    local SkillUp = StockPiler.SkillUp
    if SkillUp and SkillUp.CollectBuyJobs then
        local skillJobs = SkillUp.CollectBuyJobs() or {}
        for i = 1, #skillJobs do
            jobs[#jobs + 1] = skillJobs[i]
        end
    end

    -- Upgrade Seed: buy lowest family rung / top up climb seed.
    local UpgradeSeed = StockPiler.UpgradeSeed
    if UpgradeSeed and UpgradeSeed.CollectBuyJobs then
        local upJobs = UpgradeSeed.CollectBuyJobs() or {}
        for i = 1, #upJobs do
            jobs[#jobs + 1] = upJobs[i]
        end
    end

    Buy._jobsCache = jobs
    Buy._jobsCacheKey = cacheKey
    Buy._lastJobs = jobs
    if Buy._suppressQueueSchedule ~= true then
        ScheduleQueueAnnounce(jobs)
    end
    return jobs
end

function Buy.FindStoreMatch(job)
    if type(job) ~= "table" then
        return nil, 0
    end
    local VA = StockPiler.VendorAdapter
    if not VA then
        return nil, 0
    end
    local MS = StockPiler.MaterialSpec
    local uid = tonumber(job.uid) or tonumber(job.uniqueID) or 0
    local spec = job.spec

    local function RowCost(row, item)
        local cost = tonumber(row and row.cost) or tonumber(item and item.cost) or 0
        if cost <= 0 and type(item) == "table" then
            cost = tonumber(item.price) or tonumber(item.sellPrice) or 0
        end
        return cost
    end

    -- Prefer fingerprint match across store (Artisan's vs Fabricated vials,
    -- incomplete main stubs vs preserved butcher twins, etc.).
    local index = VA.GetMatchIndex and VA.GetMatchIndex()
    if type(spec) == "table" and type(index) == "table" and type(index.rows) == "table"
        and MS and MS.Matches
    then
        local bestItem, bestCost = nil, nil
        for i = 1, #index.rows do
            local row = index.rows[i]
            local item = row and row.item
            if type(item) == "table" and not HasAltCurrency(item) then
                if row.canbuy == false then
                    -- skip sold-out / gated rows
                elseif StoreItemRejectedForBuy(item, job) then
                    -- skip cult additives / growables
                elseif MS.Matches(item, spec) == true
                    or (MS.ProductMatches and MS.ProductMatches(item, spec) == true)
                then
                    local cost = RowCost(row, item)
                    if bestItem == nil or (cost > 0 and cost < (bestCost or math.huge))
                        or (bestCost == 0 and cost > 0)
                    then
                        bestItem = item
                        bestCost = cost
                    end
                    -- Exact uid hit wins immediately.
                    if uid > 0 and (tonumber(item.uniqueID) or 0) == uid then
                        return item, cost
                    end
                end
            end
        end
        if bestItem ~= nil then
            return bestItem, bestCost or 0
        end
    end

    -- Container fallback: bag twins share icon with vendor Artisan's/Fabricated vials
    -- when store rows lack craftingSkillRequirement / bonuses (fingerprint miss).
    if type(spec) == "table"
        and tostring(spec.role or job.role or "") == "container"
        and type(index) == "table"
        and type(index.rows) == "table"
    then
        local Inv = StockPiler.Inventory
        local iconSet = {}
        local bagUids = {}
        if Inv and Inv.ForEachItem and MS then
            Inv.ForEachItem(function(bagItem)
                if type(bagItem) ~= "table" then
                    return
                end
                local ok = false
                if MS.ProductMatches and MS.ProductMatches(bagItem, spec) == true then
                    ok = true
                elseif MS.Matches and MS.Matches(bagItem, spec) == true then
                    ok = true
                end
                if ok then
                    local icon = tonumber(bagItem.iconNum) or 0
                    if icon > 0 then
                        iconSet[icon] = true
                    end
                    local bUid = tonumber(bagItem.uniqueID) or tonumber(bagItem.id) or 0
                    if bUid > 0 then
                        bagUids[bUid] = true
                    end
                end
            end)
        end
        local bestItem, bestCost = nil, nil
        for i = 1, #index.rows do
            local row = index.rows[i]
            local item = row and row.item
            if type(item) == "table" and not HasAltCurrency(item) and row.canbuy ~= false then
                if StoreItemRejectedForBuy(item, job) then
                    -- skip
                else
                    local sUid = tonumber(item.uniqueID) or tonumber(item.id) or 0
                    local icon = tonumber(item.iconNum) or 0
                    local twin = (sUid > 0 and bagUids[sUid] == true)
                        or (icon > 0 and iconSet[icon] == true)
                    if twin then
                        local cost = RowCost(row, item)
                        if bestItem == nil or (cost > 0 and cost < (bestCost or math.huge))
                            or (bestCost == 0 and cost > 0)
                        then
                            bestItem = item
                            bestCost = cost
                        end
                    end
                end
            end
        end
        if bestItem ~= nil then
            return bestItem, bestCost or 0
        end
    end

    -- Fallback: exact uid rows when no spec match.
    if uid > 0 and VA.FindStoreRowsByUid then
        local rows = VA.FindStoreRowsByUid(uid)
        if type(rows) == "table" then
            for i = 1, #rows do
                local row = rows[i]
                local item = row and row.item or row
                if type(item) == "table" and not HasAltCurrency(item) then
                    if StoreItemRejectedForBuy(item, job) then
                        -- skip
                    else
                        return item, RowCost(row, item)
                    end
                end
            end
        end
    end
    return nil, 0
end

----------------------------------------------------------------
-- IssueOne / tick
----------------------------------------------------------------

function Buy.IssueOne(opId)
    if Buy._visitStopReason ~= nil then
        return false
    end
    if not Buy.IsEnabled() then
        return false
    end
    local VA = StockPiler.VendorAdapter
    if not VA or not VA.IsStoreOpen or VA.IsStoreOpen() ~= true then
        return false
    end
    if VA.IsBuybackView and VA.IsBuybackView() == true then
        return false
    end

    local Perf = StockPiler.Perf
    if Perf and Perf.Begin then
        Perf.Begin("Buy.IssueOne")
    end
    local function done(ok)
        if Perf and Perf.End then
            Perf.End("Buy.IssueOne")
        end
        return ok == true
    end

    -- Late bag/money after a false no-spend still counts + chats.
    if TryLateConfirmBuys() then
        if StockPiler.Scheduler and StockPiler.Scheduler.WakeAutoBuy then
            StockPiler.Scheduler.WakeAutoBuy()
        end
        return done(true)
    end

    -- Confirm or wait on in-flight broadcast before starting another buy.
    -- Waiting must return true so Orch keeps the buy tick (refine must not steal
    -- and refine SendUseItem that closes the vendor).
    local pendingState = ResolvePendingBuy()
    if pendingState == "waiting" then
        if StockPiler.Scheduler and StockPiler.Scheduler.WakeAutoBuy then
            StockPiler.Scheduler.WakeAutoBuy()
        end
        return done(true)
    end
    if pendingState == "confirmed" then
        if StockPiler.Scheduler and StockPiler.Scheduler.WakeAutoBuy then
            StockPiler.Scheduler.WakeAutoBuy()
        end
        return done(true)
    end
    -- "no-spend" or nil -> continue to next purchase attempt.

    local nowGate = NowSec()
    local nextBuyAfter = tonumber(Buy._nextBuyAfter) or 0
    if nextBuyAfter > 0 and nowGate > 0 and nowGate < nextBuyAfter then
        local wait = nextBuyAfter - nowGate
        if wait <= (tonumber(Buy.POST_BUY_GAP_SEC) or 0.35) then
            if StockPiler.Scheduler and StockPiler.Scheduler.WakeAutoBuy then
                StockPiler.Scheduler.WakeAutoBuy()
            end
        end
        -- A long no-spend cooldown must not keep the buying phase spinning.
        if Buy._nextBuyIsCooldown == true then
            return done(false)
        end
        return done(true)
    end
    Buy._nextBuyIsCooldown = false

    local purchases = tonumber(Buy._visitPurchases) or 0
    if purchases >= (Buy.MAX_PURCHASES_PER_VISIT or 80) then
        ChatVisitStop("cap")
        ArmPlanAfterBuyFill("cap")
        return done(false)
    end

    local jobs = Buy.CollectBuyJobs()
    if type(jobs) ~= "table" or #jobs == 0 then
        -- CollectBuyJobs already scheduled a debounced announce; force it now so
        -- "queue cleared" is not stranded after idle-no-jobs stops the visit.
        if Buy._queueAnnounceDue ~= nil then
            Buy._queueAnnounceDue = 0
            Buy.FlushQueueAnnounce()
        end
        -- After a successful fill, stop the visit so Orch does not re-IssueOne
        -- every tick (was spamming idle-no-jobs while the store stayed open).
        if (tonumber(Buy._visitBought) or 0) > 0 and Buy._visitStopReason == nil then
            local Planner = StockPiler.Planner
            local meta = Planner and Planner.GetVendorBuyMeta and Planner.GetVendorBuyMeta()
            if type(meta) ~= "table" and Planner then
                meta = Planner._vendorBuyJobsMeta
            end
            if type(meta) == "table" then
                LogBuy(string.format(
                    "idle-no-jobs source=%s maxBottleGap=%s focusWatches=%s",
                    tostring(meta.source),
                    tostring(meta.maxBottleGap),
                    tostring(meta.focusWatchCount)
                ))
            end
            -- Stop tick spam while store stays open; OnPlanUpdated resumes
            -- when brew/potent results create fresh flask/mat deficits.
            ChatVisitStop("idle-no-jobs")
            ArmPlanAfterBuyFill("idle-no-jobs")
        end
        return done(false)
    end
    ScheduleQueueAnnounce(jobs)
    Buy.FlushQueueAnnounce()

    -- Gate reserve on live gold; allowance on persisted lifetime spent.
    local money = PlayerMoneyBrass()
    Buy._visitMoneyBrass = money
    local reserve = Buy.GetReserveGold() * (Buy.BRASS_PER_GOLD or 10000)
    local budget = Buy.GetBudgetGold() * (Buy.BRASS_PER_GOLD or 10000)
    local spent = Buy.GetSpentBrass()
    local reserveBlock = false
    local budgetBlock = false
    local craftBagBlock = false

    -- Every remaining job is on a no-spend cooldown or an open late confirm.
    -- Skip the store walk until the soonest of those waits ends.
    local allCooling = #jobs > 0
    local soonestCool = nil
    local nowCool = NowSec()
    for i = 1, #jobs do
        local job = jobs[i]
        local uid = tonumber(job.uid) or tonumber(job.uniqueID) or 0
        if uid <= 0 then
            allCooling = false
            break
        end
        local untilT = tonumber(Buy._noSpendCooldownUntil[uid]) or 0
        local cooling = untilT > nowCool and nowCool > 0
        if IsUidOnCooldown(uid) then
            cooling = true
        end
        local late = OpenLateQtyForUid(uid) > 0
        if not cooling and not late then
            allCooling = false
            break
        end
        if cooling and untilT > nowCool and (soonestCool == nil or untilT < soonestCool) then
            soonestCool = untilT
        end
    end
    if allCooling then
        ArmCooldownResume(soonestCool)
        MaybeWakeForShortGap()
        return done(false)
    end

    local matched = 0
    local matchedBuy = nil
    local zeroCost = 0
    local noMatch = 0
    local cooldownBlocked = false
    local containerJob = false
    local containerMatched = false
    local containerSearched = false
    local resumeAt = nil
    local nowJobs = NowSec()
    for i = 1, #jobs do
        local job = jobs[i]
        local jobUid = tonumber(job.uid) or tonumber(job.uniqueID) or 0
        local jobUntil = tonumber(Buy._noSpendCooldownUntil[jobUid]) or 0
        local jobCooling = IsUidOnCooldown(jobUid)
        local jobLate = OpenLateQtyForUid(jobUid) > 0
        if jobCooling and jobUntil > nowJobs and (resumeAt == nil or jobUntil < resumeAt) then
            resumeAt = jobUntil
        end
        local item, unitCost
        if jobCooling or jobLate then
            -- Do not walk the store for a uid that cannot buy this frame.
            cooldownBlocked = true
            item, unitCost = nil, 0
        else
            item, unitCost = CachedFindStoreMatch(job, i)
            unitCost = tonumber(unitCost) or 0
        end
        if job.skillUp == true and tostring(job.role or "") == "container" then
            containerJob = true
            if not jobCooling and not jobLate then
                containerSearched = true
                if type(item) == "table" then
                    containerMatched = true
                end
                local SU = StockPiler.SkillUp
                if SU and SU.SetNoVendorContainer then
                    SU.SetNoVendorContainer(containerMatched ~= true)
                elseif SU then
                    SU._apoNoVendorContainer = (containerMatched ~= true) and true or nil
                end
            end
        end
        if type(item) ~= "table" then
            noMatch = noMatch + 1
        elseif unitCost <= 0 then
            zeroCost = zeroCost + 1
            LogBuy(string.format(
                "skip zero-cost uid=%s slot=%s key=%s",
                tostring(tonumber(item.uniqueID) or job.uid or 0),
                tostring(item.slotNum),
                tostring(job.specKey or job.uid or i)
            ))
        elseif type(item) == "table" and unitCost > 0 then
            matched = matched + 1
            local key = JobAcquireKey(job, item)
            local slotNum = tonumber(item.slotNum)
            local uid = tonumber(item.uniqueID) or tonumber(item.id) or tonumber(job.uid) or 0
            if key == nil or slotNum == nil then
                LogBuy("skip bad-slot-or-key job=" .. tostring(job.specKey or job.uid or i))
            elseif IsUidOnCooldown(uid) or OpenLateQtyForUid(uid) > 0 then
                -- Recent buy-no-spend / open late-confirm for this uid - stay armed (#9).
                cooldownBlocked = true
                local itemUntil = tonumber(Buy._noSpendCooldownUntil[uid]) or 0
                if itemUntil > nowJobs and (resumeAt == nil or itemUntil < resumeAt) then
                    resumeAt = itemUntil
                end
            else
                matchedBuy = item
                local deficit = tonumber(job.deficit) or 0
                local lateQty = OpenLateQtyForUid(uid)
                local remaining = math.max(0, deficit - VisitAcquired(key) - lateQty)
                if remaining >= 1 then
                    local vendorMax = 100
                    local stackCount = tonumber(item.stackCount) or 1
                    if stackCount > 1 then
                        vendorMax = stackCount
                    end
                    local reserveLate, budgetLate = OpenLateCostBrass()
                    local maxByReserve = math.floor((money - reserve - reserveLate) / unitCost)
                    local maxByBudget = math.floor((budget - spent - budgetLate) / unitCost)
                    -- Craft bag: buy only what fits (keep 1 free slot); leftover deficit stays for later.
                    -- Subtract visit credit not yet visible in bag occupancy so we do not double-fill.
                    local bagRoom = CraftBagRoomForBuy(job, item)
                    local maxByBag = remaining
                    if bagRoom ~= nil then
                        bagRoom = math.max(0, bagRoom - VisitAcquired(key) - lateQty)
                        maxByBag = bagRoom
                    end
                    local qty = math.min(remaining, vendorMax, maxByReserve, maxByBudget, maxByBag)
                    if qty < 1 then
                        if bagRoom ~= nil and bagRoom < 1 then
                            craftBagBlock = true
                        elseif maxByReserve < 1 then
                            reserveBlock = true
                        elseif maxByBudget < 1 then
                            budgetBlock = true
                            local remainBrass = math.max(0, budget - spent - budgetLate)
                            local blockName = NarrowChatName(item.name or job.name)
                            if blockName == "" then
                                blockName = NarrowChatName(job.label)
                            end
                            Buy._budgetBlockDetail = {
                                name = blockName,
                                need = tonumber(unitCost) or 0,
                                remain = remainBrass,
                            }
                        end
                    else
                        local costTotal = unitCost * qty
                        if money - reserveLate - costTotal < reserve then
                            reserveBlock = true
                        else
                            local beforeMoney = money
                            local bagBefore = BagCountUid(uid)
                            local ok, err = VA.BuyItem(item, qty)
                            if ok ~= true then
                                LogBuy(string.format(
                                    "fail BuyItem slot=%d qty=%d err=%s",
                                    slotNum,
                                    qty,
                                    tostring(err)
                                ))
                                -- This uid waits; the rest of the queue still buys.
                                ArmNoSpendCooldown(uid)
                                cooldownBlocked = true
                                local failUntil = tonumber(Buy._noSpendCooldownUntil[uid]) or 0
                                if failUntil > nowJobs and (resumeAt == nil or failUntil < resumeAt) then
                                    resumeAt = failUntil
                                end
                            else
                                -- No open late stash for this uid (blocked above); clear any stale.
                                ClearLateAttemptsForUid(uid)
                                -- Broadcast only - confirm on money/bag movement next tick.
                                Buy._issueSeq = (tonumber(Buy._issueSeq) or 0) + 1
                                Buy._pendingBuy = {
                                    beforeMoney = beforeMoney,
                                    bagBefore = bagBefore,
                                    unitCost = unitCost,
                                    costTotal = costTotal,
                                    qty = qty,
                                    key = key,
                                    uid = uid,
                                    name = item.name or job.name,
                                    at = NowSec(),
                                    job = job,
                                    item = item,
                                    remainingWas = remaining,
                                    foreignSpend = 0,
                                    issueSeq = Buy._issueSeq,
                                }
                                LogBuy(string.format(
                                    "buy-pending uid=%s slot=%d qty=%d cost=%d before=%d opId=%s",
                                    tostring(uid),
                                    slotNum,
                                    qty,
                                    costTotal,
                                    beforeMoney,
                                    tostring(opId or "?")
                                ))
                                if StockPiler.Scheduler and StockPiler.Scheduler.WakeAutoBuy then
                                    StockPiler.Scheduler.WakeAutoBuy()
                                end
                                -- Same-frame confirm if money already moved.
                                local immediate = ResolvePendingBuy()
                                if immediate == "confirmed" then
                                    return done(true)
                                end
                                if immediate == "no-spend" then
                                    return done(false)
                                end
                                return done(true)
                            end
                        end
                    end
                end
            end
        end
    end

    if containerJob and containerSearched then
        local SU = StockPiler.SkillUp
        if SU and SU.SetNoVendorContainer then
            SU.SetNoVendorContainer(containerMatched ~= true)
        elseif SU then
            if containerMatched == true then
                SU._apoNoVendorContainer = nil
            else
                SU._apoNoVendorContainer = true
            end
        end
    end

    if reserveBlock then
        ChatVisitStop("reserve")
        ArmPlanAfterBuyFill("reserve")
        return done(false)
    end
    if budgetBlock then
        ChatVisitStop("budget")
        ArmPlanAfterBuyFill("budget")
        return done(false)
    end
    if craftBagBlock then
        -- Stop this visit; remaining want-have deficit is the queue for later space.
        ChatVisitStop("craft_bag")
        ArmPlanAfterBuyFill("craft_bag")
        return done(false)
    end
    -- No free job can buy in this store. Sleep until the soonest cooldown
    -- instead of returning true every frame.
    if matchedBuy == nil and cooldownBlocked and Buy._visitStopReason == nil then
        ArmCooldownResume(resumeAt)
        MaybeWakeForShortGap()
        return done(false)
    end
    if #jobs > 0 and matched <= 0 then
        local indexRows = 0
        local index = VA.GetMatchIndex and VA.GetMatchIndex()
        if type(index) == "table" and type(index.rows) == "table" then
            indexRows = #index.rows
        end
        local now = NowSec()
        local last = tonumber(Buy._lastNoMatchLogAt) or 0
        if now <= 0 or (now - last) >= 3 then
            Buy._lastNoMatchLogAt = now
            LogBuy(string.format(
                "no-store-match jobs=%d noMatch=%d zeroCost=%d indexRows=%s buyback=%s",
                #jobs,
                noMatch,
                zeroCost,
                tostring(indexRows),
                tostring(VA.IsBuybackView and VA.IsBuybackView() == true)
            ))
        end
    end
    return done(false)
end

function Buy.NeedsTick()
    if not Buy.IsEnabled() then
        return false
    end
    local VA = StockPiler.VendorAdapter
    if not VA or not VA.IsStoreOpen or VA.IsStoreOpen() ~= true then
        return false
    end
    if Buy._visitStopReason ~= nil then
        return false
    end
    return true
end

function Buy.PollStorePresence()
    local VA = StockPiler.VendorAdapter
    if VA and VA.FlushPendingStoreRefresh then
        VA.FlushPendingStoreRefresh()
    end
    BeginVisitIfNeeded()
    local interactionOpen = VA and VA.IsNonStoreInteractionOpen and VA.IsNonStoreInteractionOpen() == true
    if Buy._lastInteractionOpen == true and interactionOpen ~= true then
        if StockPiler.Refine and StockPiler.Refine.MarkRefineDue then
            StockPiler.Refine.MarkRefineDue("interaction-closed")
        end
        if StockPiler.Scheduler and StockPiler.Scheduler.WakeAutoGrow then
            StockPiler.Scheduler.WakeAutoGrow()
        end
    end
    Buy._lastInteractionOpen = interactionOpen == true
end

function Buy.OnStoreUpdated(opts)
    opts = type(opts) == "table" and opts or {}
    Buy.InvalidateJobsCache()
    if StockPiler.Scheduler and StockPiler.Scheduler.WakeAutoBuy then
        StockPiler.Scheduler.WakeAutoBuy()
    end
end

--- After idle-no-jobs, resume the same open store when plan shows new deficits
--- (e.g. Potent brew missed stock target and flasks are short again).
local function TryResumeIdleStop(via)
    if Buy._visitStopReason ~= "idle-no-jobs" then
        return false
    end
    if not Buy.IsEnabled() then
        return false
    end
    local VA = StockPiler.VendorAdapter
    if not VA or not VA.IsStoreOpen or VA.IsStoreOpen() ~= true then
        return false
    end
    local jobs = Buy.CollectBuyJobs()
    if type(jobs) ~= "table" or #jobs == 0 then
        return false
    end
    local was = Buy._visitStopReason
    Buy._visitStopReason = nil
    -- Allow the next fill to re-arm plan/brew wake for this open visit.
    Buy._planArmedAfterFill = false
    Buy._pendingBuy = nil
    LogBuy(string.format(
        "resume clear-stop was=%s via=%s jobs=%d",
        tostring(was),
        tostring(via or "?"),
        #jobs
    ))
    if StockPiler.Scheduler and StockPiler.Scheduler.WakeAutoBuy then
        StockPiler.Scheduler.WakeAutoBuy()
    end
    return true
end

function Buy.OnPlanUpdated()
    if Buy.IsEnabled() == true then
        local VA = StockPiler.VendorAdapter
        local storeOpen = VA and VA.IsStoreOpen and VA.IsStoreOpen() == true
        local FW = StockPiler.FrameWork
        local live = FW and type(FW.Enqueue) == "function"
            and (type(_G.RegisterEventHandler) == "function" or FW._running == true)
        if storeOpen ~= true and live then
            Buy._planQueueAnnouncePending = true
            FW.Enqueue("Buy.PlanQueueAnnounce", function()
                if Buy._planQueueAnnouncePending ~= true then
                    return
                end
                Buy._planQueueAnnouncePending = nil
                if ArmPlanQueueAnnounce() then
                    Buy.FlushQueueAnnounce()
                end
            end)
        else
            Buy._planQueueAnnouncePending = nil
            if ArmPlanQueueAnnounce() then
                Buy.FlushQueueAnnounce()
            end
        end
    end
    local VA = StockPiler.VendorAdapter
    if not VA or not VA.IsStoreOpen or VA.IsStoreOpen() ~= true then
        return
    end
    if not Buy.IsEnabled() then
        return
    end
    if TryResumeIdleStop("plan-updated") then
        return
    end
    if Buy._visitStopReason == nil and StockPiler.Scheduler and StockPiler.Scheduler.WakeAutoBuy then
        StockPiler.Scheduler.WakeAutoBuy()
    end
end

function Buy.OnInventorySnapshot()
    -- Do not Flatten here; jobs rebuild on next Collect via snapGen key.
    Buy.InvalidateJobsCache()
    -- Clear a credit only once that item's bag count has caught the buy.
    if Buy._storeWasOpen == true then
        SettleVisitAcquiredFromBags()
    end
    local woke = false
    -- Inventory may confirm a pending buy via bag gain.
    if type(Buy._pendingBuy) == "table" then
        local state = ResolvePendingBuy()
        if state == "confirmed" then
            woke = true
        end
    end
    -- Bag often arrives after PENDING_BUY_TIMEOUT marked no-spend - still chat.
    local lateConfirmed = TryLateConfirmBuys() == true
    if lateConfirmed then
        woke = true
        -- After store close, plan rebuilds from the bag flush; still wake Brew
        -- so Watch/footer see the late fill (L10).
        if Buy._storeWasOpen ~= true then
            WakeBrewAfterBuyFill("late-confirm")
        end
    end
    -- Brew/sell freed craft-bag space: resume remaining vial (etc.) deficit.
    if Buy.TryResumeCraftBagStop and Buy.TryResumeCraftBagStop("inventory") == true then
        woke = true
    end
    if woke and StockPiler.Scheduler and StockPiler.Scheduler.WakeAutoBuy then
        StockPiler.Scheduler.WakeAutoBuy()
    end
end

function Buy.DumpBuyPlan(opts)
    opts = type(opts) == "table" and opts or {}
    local force = opts.force == true
    if force and StockPiler.Inventory and StockPiler.Inventory.RefreshAllIfNeeded then
        StockPiler.Inventory.RefreshAllIfNeeded({ force = true })
    end
    Buy.InvalidateJobsCache()
    BeginVisitIfNeeded()
    local jobs = Buy.CollectBuyJobs()
    Emit("=== buy plan ===", force)
    Emit(string.format(
        "enabled=%s reserveGold=%d budgetGold=%d spentBrass=%d remainBrass=%d storeOpen=%s allowPlantBuys=%s",
        tostring(Buy.IsEnabled()),
        Buy.GetReserveGold(),
        Buy.GetBudgetGold(),
        Buy.GetSpentBrass(),
        Buy.GetAllowanceRemainingBrass(),
        tostring(StockPiler.VendorAdapter and StockPiler.VendorAdapter.IsStoreOpen
            and StockPiler.VendorAdapter.IsStoreOpen()),
        tostring(Buy._allowPlantBuys)
    ), force)
    Emit(string.format(
        "visit purchases=%d bought=%d visitSpentBrass=%d stop=%s pending=%s money=%d",
        tonumber(Buy._visitPurchases) or 0,
        tonumber(Buy._visitBought) or 0,
        tonumber(Buy._visitSpentBrass) or 0,
        tostring(Buy._visitStopReason),
        tostring(type(Buy._pendingBuy) == "table"),
        PlayerMoneyBrass()
    ), force)
    Emit("--- jobs (" .. tostring(#jobs) .. ") ---", force)
    local meta = StockPiler.Planner and StockPiler.Planner._vendorBuyJobsMeta
    if type(meta) == "table" then
        Emit(string.format(
            "jobsMeta source=%s focusWatches=%s maxBottleGap=%s",
            tostring(meta.source),
            tostring(meta.focusWatchCount),
            tostring(meta.maxBottleGap)
        ), force)
    end
    for i = 1, math.min(#jobs, 40) do
        local j = jobs[i]
        local role = tostring(j.role or "")
        local incomplete = type(j.spec) == "table" and j.spec.incomplete == true
        local item, cost = Buy.FindStoreMatch(j)
        local matchUid = type(item) == "table" and (tonumber(item.uniqueID) or tonumber(item.id) or 0) or 0
        local matchSlot = type(item) == "table" and tonumber(item.slotNum) or nil
        Emit(string.format(
            "  [%d] uid=%s deficit=%s role=%s incomplete=%s key=%s match=%s cost=%s slot=%s",
            i,
            tostring(j.uid or j.uniqueID),
            tostring(j.deficit),
            role,
            tostring(incomplete),
            tostring(j.specKey or j.acquireKey),
            matchUid > 0 and tostring(matchUid) or "nil",
            tostring(cost),
            tostring(matchSlot)
        ), force)
    end
    local VA = StockPiler.VendorAdapter
    if VA and VA.RefreshMatchIndex then
        VA.RefreshMatchIndex()
    end
    local index = VA and VA.GetMatchIndex and VA.GetMatchIndex()
    local indexRows = type(index) == "table" and type(index.rows) == "table" and #index.rows or 0
    Emit(string.format(
        "store indexRows=%s buyback=%s",
        tostring(indexRows),
        tostring(VA and VA.IsBuybackView and VA.IsBuybackView() == true)
    ), force)
    -- Dump store rows so no-store-match is diagnosable without a second command.
    local MS = StockPiler.MaterialSpec
    local job0 = jobs[1]
    local spec0 = type(job0) == "table" and job0.spec or nil
    if type(index) == "table" and type(index.rows) == "table" then
        local maxLines = math.min(#index.rows, 25)
        Emit("--- store rows (" .. tostring(#index.rows) .. ") ---", force)
        for i = 1, maxLines do
            local row = index.rows[i]
            local item = row and row.item
            if type(item) == "table" then
                local parseItem = MS and (MS.FromItemDataCached or MS.FromItemData)
                local parsed = parseItem and parseItem(item, nil)
                local req = tonumber(item.craftingSkillRequirement) or 0
                local pSkill = tonumber(parsed and parsed.skillLevel) or 0
                local pSlot = tonumber(parsed and parsed.slotType) or 0
                local pRole = tostring(parsed and parsed.role or "")
                local cult = tonumber(item.cultivationType) or 0
                local why = "ok"
                if HasAltCurrency(item) then
                    why = "alt"
                elseif row.canbuy == false then
                    why = "canbuy"
                elseif StoreItemRejectedForBuy(item) then
                    if IsCultivationAdditiveStoreItem(item) then
                        why = "additive"
                    else
                        why = "growable"
                    end
                elseif type(spec0) == "table" and MS and MS.Matches then
                    if MS.Matches(item, spec0) == true
                        or (MS.ProductMatches and MS.ProductMatches(item, spec0) == true)
                    then
                        why = "MATCH"
                    else
                        why = "nomatch"
                        if pSkill ~= (tonumber(spec0.skillLevel) or 0) then
                            why = "skill"
                        elseif tonumber(parsed and parsed.tradeSkill) ~= tonumber(spec0.tradeSkill) then
                            why = "ts"
                        elseif IsCultivationAdditiveStoreItem(item) then
                            why = "additive"
                        end
                    end
                end
                local name = "?"
                if type(item.name) == "wstring" and type(WStringToString) == "function" then
                    name = WStringToString(item.name) or "?"
                elseif item.name ~= nil then
                    name = tostring(item.name)
                end
                Emit(string.format(
                    "  #%d slot=%s uid=%s cost=%s req=%s pSkill=%s pSlot=%s pRole=%s ct=%s why=%s name=%s",
                    i,
                    tostring(tonumber(item.slotNum) or 0),
                    tostring(tonumber(item.uniqueID) or tonumber(item.id) or 0),
                    tostring(tonumber(row.cost) or tonumber(item.cost) or 0),
                    tostring(req),
                    tostring(pSkill),
                    tostring(pSlot),
                    pRole,
                    tostring(cult),
                    why,
                    name
                ), force)
            end
        end
    end
    Emit("=== end buy plan ===", force)
end
