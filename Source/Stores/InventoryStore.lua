----------------------------------------------------------------
-- StockPiler Stores/InventoryStore - L0 counts + Flatten snapshot
----------------------------------------------------------------

StockPiler = StockPiler or {}
StockPiler.Inventory = StockPiler.Inventory or {}
local Inv = StockPiler.Inventory

Inv._snapGen = 0
Inv._ready = false
Inv._countByUid = {}
Inv._slotIndex = { main = {}, craft = {} }
Inv._itemBySlot = { main = {}, craft = {} }
Inv._sampleByUid = {}
-- MaterialSpec parse cache: cleared on snap bump.
Inv._specParseCache = {}
Inv._dirty = false
Inv._dirtyFull = false
Inv._needQueue = false
Inv._snapPending = false
Inv._snapPendingReason = nil

function Inv.IsSnapshotPending()
    return Inv._snapPending == true
end
Inv._pendingUidDelta = nil
Inv._lastNetUidDelta = nil
Inv._dirtyEngine = false

local function Bus()
    return StockPiler.EventBus
end

local function Events()
    return StockPiler.Events
end

local function SetSample(uid, item)
    uid = tonumber(uid) or 0
    if uid <= 0 then
        return
    end
    if type(item) == "table" then
        Inv._sampleByUid[uid] = item
    end
end

local function ClearSampleIfUnused(uid)
    uid = tonumber(uid) or 0
    if uid <= 0 then
        return
    end
    if (tonumber(Inv._countByUid[uid]) or 0) <= 0 then
        Inv._sampleByUid[uid] = nil
    end
end

local function BumpGenImmediate(reason, opts)
    opts = type(opts) == "table" and opts or {}
    Inv._snapGen = (tonumber(Inv._snapGen) or 0) + 1
    Inv._snapPending = false
    Inv._snapPendingReason = nil
    Inv._pendingUidDelta = nil
    if opts.keepLastNetDelta ~= true then
        Inv._lastNetUidDelta = nil
    end
    Inv._specParseCache = {}
    if StockPiler.BagAdapter and StockPiler.BagAdapter.InvalidateCache then
        StockPiler.BagAdapter.InvalidateCache()
    end
    local E = Events()
    local B = Bus()
    if B and E and E.INVENTORY_SNAPSHOT then
        B.Fire(E.INVENTORY_SNAPSHOT, { snapGen = Inv._snapGen, reason = reason })
    end
end

local function BumpGenDeferred(reason)
    Inv._snapPending = true
    if Inv._snapPendingReason == nil then
        Inv._snapPendingReason = reason
    end
end

local function RebuildFromBags(forceRefresh)
    local BA = StockPiler.BagAdapter
    if not BA then
        return false
    end
    local bags = forceRefresh and BA.FetchForce() or BA.FetchLight()
    local counts = {}
    local slotIndex = { main = {}, craft = {} }
    local itemBySlot = { main = {}, craft = {} }
    local sampleByUid = {}
    for i = 1, #bags do
        local entry = bags[i]
        BA.IterateSlots(entry, function(bagType, slot, item)
            local uid, qty = BA.SlotQty(item)
            if uid > 0 and qty > 0 then
                counts[uid] = (counts[uid] or 0) + qty
                local bagSlots = slotIndex[bagType]
                if type(bagSlots) ~= "table" then
                    bagSlots = {}
                    slotIndex[bagType] = bagSlots
                end
                bagSlots[slot] = { uid = uid, qty = qty }
                local items = itemBySlot[bagType]
                if type(items) ~= "table" then
                    items = {}
                    itemBySlot[bagType] = items
                end
                items[slot] = item
                if sampleByUid[uid] == nil then
                    sampleByUid[uid] = item
                end
            end
        end)
    end
    Inv._countByUid = counts
    Inv._slotIndex = slotIndex
    Inv._itemBySlot = itemBySlot
    Inv._sampleByUid = sampleByUid
    Inv._specParseCache = {}
    Inv._ready = true
    Inv._dirty = false
    Inv._dirtyFull = false
    BumpGenImmediate(forceRefresh and "L3-full" or "L2-light")
    return true
end

--- Publish one snapGen for all L0 AdjustUid since last flush.
--- Zero-net rearrange/swap skips snapGen + INVENTORY_SNAPSHOT.
function Inv.FlushPendingSnapGen()
    if Inv._snapPending ~= true then
        return false
    end
    local pend = Inv._pendingUidDelta
    Inv._pendingUidDelta = nil
    if type(pend) == "table" then
        local net = {}
        local anyNet = false
        for uid, d in pairs(pend) do
            uid = tonumber(uid) or 0
            d = tonumber(d) or 0
            if uid > 0 and d ~= 0 then
                net[uid] = d
                anyNet = true
            end
        end
        if not anyNet then
            Inv._snapPending = false
            Inv._snapPendingReason = nil
            Inv._lastNetUidDelta = nil
            return false
        end
        Inv._lastNetUidDelta = net
        BumpGenImmediate(Inv._snapPendingReason or "L0-batch", { keepLastNetDelta = true })
        return true
    end
    Inv._lastNetUidDelta = nil
    BumpGenImmediate(Inv._snapPendingReason or "L0-batch")
    return true
end

--- Net uid deltas from the last L0 snap flush (nil = unknown / full rebuild).
function Inv.GetLastNetUidDelta()
    return Inv._lastNetUidDelta
end

function Inv.GetSnapGen()
    return tonumber(Inv._snapGen) or 0
end

function Inv.IsReady()
    return Inv._ready == true
end

function Inv.CountByUid(uid)
    uid = tonumber(uid) or 0
    if uid <= 0 or Inv._ready ~= true then
        return 0
    end
    return tonumber(Inv._countByUid[uid]) or 0
end

function Inv.AdjustUid(uid, delta, reason)
    uid = tonumber(uid) or 0
    delta = tonumber(delta) or 0
    if uid <= 0 or delta == 0 or Inv._ready ~= true then
        return false
    end
    local nextCount = (tonumber(Inv._countByUid[uid]) or 0) + delta
    if nextCount < 0 then
        nextCount = 0
        -- Underflow means the slot index and the bag disagree. Queue a full
        -- flush; setting the flag alone left it until some later MarkDirty (PLN-9).
        Inv.MarkDirty({ full = true, reason = reason or "underflow" })
    end
    if nextCount == 0 then
        Inv._countByUid[uid] = nil
        Inv._sampleByUid[uid] = nil
    else
        Inv._countByUid[uid] = nextCount
    end
    local pend = Inv._pendingUidDelta
    if type(pend) ~= "table" then
        pend = {}
        Inv._pendingUidDelta = pend
    end
    pend[uid] = (tonumber(pend[uid]) or 0) + delta
    BumpGenDeferred(reason or "adjust")
    return true
end

function Inv.MarkDirty(opts)
    opts = type(opts) == "table" and opts or {}
    Inv._dirty = true
    if opts.full == true then
        Inv._dirtyFull = true
    end
    if opts.forceEngine == true then
        Inv._dirtyEngine = true
    end
    if opts.needQueue == true then
        Inv._needQueue = true
    end
    local E = Events()
    local B = Bus()
    if B and E and E.INVENTORY_DIRTY then
        B.Fire(E.INVENTORY_DIRTY, {
            reason = tostring(opts.reason or "unknown"),
            needQueue = Inv._needQueue == true,
        })
    end
    if StockPiler.Scheduler and StockPiler.Scheduler.EnqueueBagFlush then
        StockPiler.Scheduler.EnqueueBagFlush(opts.needQueue == true)
    end
end

function Inv.OnSlotUpdated(bagType, slot, bagTable)
    bagType = tostring(bagType or "main")
    slot = tonumber(slot) or 0
    if slot <= 0 then
        Inv.MarkDirty({ reason = "slot-unknown", full = true })
        return false
    end
    if Inv._ready ~= true or Inv._dirtyFull == true then
        Inv.MarkDirty({ reason = "slot-not-ready" })
        return false
    end
    local BA = StockPiler.BagAdapter
    if not BA then
        Inv.MarkDirty({ reason = "no-adapter", full = true })
        return false
    end
    local bagSlots = Inv._slotIndex[bagType]
    if type(bagSlots) ~= "table" then
        bagSlots = {}
        Inv._slotIndex[bagType] = bagSlots
    end
    local itemSlots = Inv._itemBySlot[bagType]
    if type(itemSlots) ~= "table" then
        itemSlots = {}
        Inv._itemBySlot[bagType] = itemSlots
    end
    local old = bagSlots[slot]
    if type(old) ~= "table" then
        old = { uid = 0, qty = 0 }
    end
    local newUid, newQty, item
    if type(bagTable) == "table" and BA.ApplySlot then
        newUid, newQty, item = BA.ApplySlot(bagType, slot, bagTable)
    elseif type(bagTable) == "table" and BA.ReadSlotFromTable then
        newUid, newQty, item = BA.ReadSlotFromTable(bagTable, slot)
    else
        newUid, newQty, item = BA.ReadSlot(bagType, slot)
    end
    newUid = tonumber(newUid) or 0
    newQty = tonumber(newQty) or 0
    local changed = false
    if old.uid == newUid then
        local delta = newQty - (tonumber(old.qty) or 0)
        if delta ~= 0 then
            changed = true
            Inv.AdjustUid(newUid, delta, "L0-slot")
        end
    else
        changed = true
        if (tonumber(old.uid) or 0) > 0 then
            Inv.AdjustUid(old.uid, -(tonumber(old.qty) or 0), "L0-slot-clear")
            ClearSampleIfUnused(old.uid)
        end
        if newUid > 0 then
            Inv.AdjustUid(newUid, newQty, "L0-slot-set")
        end
    end
    if newUid > 0 and newQty > 0 then
        bagSlots[slot] = { uid = newUid, qty = newQty }
        itemSlots[slot] = item
        SetSample(newUid, item)
    else
        bagSlots[slot] = nil
        itemSlots[slot] = nil
    end
    -- Leave Inv._dirty. Clearing it here dropped a rebuild that a different
    -- slot or caller had already requested (PLN-8).
    Inv._lastSlotChanged = changed == true
    return true
end

function Inv.ForceFullRefresh(opts)
    opts = type(opts) == "table" and opts or {}
    Inv._dirtyFull = true
    if opts.forceEngine == true then
        Inv._dirtyEngine = true
    end
    Inv.MarkDirty({
        full = true,
        reason = opts.reason or "force",
        needQueue = opts.needQueue == true,
    })
end

function Inv.ApplySlotUpdates(bagType, updatedSlots, reason)
    bagType = tostring(bagType or "main")
    reason = tostring(reason or "slot-updates")
    if type(updatedSlots) ~= "table" then
        Inv.MarkDirty({ reason = reason .. "-noslots", full = true })
        return false
    end
    local slots = {}
    local n = 0
    for i, v in ipairs(updatedSlots) do
        local slot = tonumber(v) or 0
        if slot > 0 then
            n = n + 1
            slots[n] = slot
        end
    end
    if n == 0 then
        for k, v in pairs(updatedSlots) do
            local slot = tonumber(k)
            if slot == nil or slot <= 0 then
                slot = tonumber(v) or 0
            end
            if slot > 0 then
                n = n + 1
                slots[n] = slot
            end
        end
    end
    if n == 0 then
        Inv.MarkDirty({ reason = reason .. "-empty", full = true })
        return false
    end
    local BA = StockPiler.BagAdapter
    -- Force engine reread: slot events are coalesced to UPDATE_PROCESSED, and a
    -- stale DataUtils table makes put-back look empty (no L0-slot-set / no snap).
    local bagTable = nil
    if BA and BA.FetchBag then
        local entry = BA.FetchBag(bagType, true)
        if type(entry) == "table" then
            bagTable = entry.data
        end
    elseif BA and BA.GetBagTable then
        if GameData and GameData.Player then
            if bagType == "craft" then
                GameData.Player.craftingItemsDirty = true
            else
                GameData.Player.itemsDirty = true
            end
        end
        bagTable = BA.GetBagTable(bagType)
    end
    if type(bagTable) ~= "table" and Inv._ready == true then
        Inv.MarkDirty({ reason = reason .. "-nobag" })
        return false
    end
    local pendingBefore = Inv._snapPending == true
    local any = false
    for i = 1, n do
        Inv._lastSlotChanged = false
        if Inv.OnSlotUpdated(bagType, slots[i], bagTable) ~= true then
            return false
        end
        if Inv._lastSlotChanged == true then
            any = true
        end
    end
    -- No net delta and no snap already queued: the slot read may be stale.
    -- Defer the engine reread to the bag flush instead of scanning on this event.
    -- A real delta sets _snapPending inside AdjustUid, so it does not reach here.
    if any ~= true and pendingBefore ~= true and Inv._snapPending ~= true then
        Inv._dirtyEngine = true
        Inv.MarkDirty({
            bagType = bagType,
            forceEngine = true,
            needQueue = true,
            reason = tostring(reason or "slot") .. "-stale",
        })
    end
    return true
end

function Inv.Flush(opts)
    opts = type(opts) == "table" and opts or {}
    local forceEngine = opts.forceEngine == true or Inv._dirtyEngine == true
    Inv._dirtyEngine = false
    local force = opts.force == true or Inv._dirtyFull == true or Inv._ready ~= true or forceEngine
    if force then
        RebuildFromBags(forceEngine)
    elseif Inv._dirty == true then
        RebuildFromBags(false)
    end
    local needQueue = Inv._needQueue == true
    Inv._needQueue = false
    return needQueue
end

function Inv.RefreshAllIfNeeded(opts)
    opts = type(opts) == "table" and opts or {}
    if opts.force == true or Inv._ready ~= true or Inv._dirtyFull == true then
        Inv.Flush({ force = true, forceEngine = opts.force == true })
        return true
    end
    if Inv._dirty == true then
        if StockPiler.Scheduler and StockPiler.Scheduler.EnqueueBagFlush then
            StockPiler.Scheduler.EnqueueBagFlush(false)
        else
            Inv.Flush({ force = false })
        end
        return true
    end
    return false
end

function Inv.GetSample(uid)
    uid = tonumber(uid) or 0
    if uid <= 0 then
        return nil
    end
    local sample = Inv._sampleByUid[uid]
    if type(sample) == "table" then
        return sample
    end
    if Inv._ready == true and (tonumber(Inv._countByUid[uid]) or 0) <= 0 then
        return nil
    end
    if type(Inv._itemBySlot) == "table" then
        for _, slots in pairs(Inv._itemBySlot) do
            if type(slots) == "table" then
                for _, item in pairs(slots) do
                    if type(item) == "table" and (tonumber(item.uniqueID) or 0) == uid then
                        Inv._sampleByUid[uid] = item
                        return item
                    end
                end
            end
        end
    end
    return nil
end

--- Visit up to maxCalls slots, resuming from state. fn returning false stops.
--- Does not resume a live pairs() iterator across calls. A removed cursor
--- key marks state.invalid so the caller can drop a partial walk.
function Inv.ForEachItemChunk(state, maxCalls, fn)
    if type(state) ~= "table" or type(fn) ~= "function" then
        return 0
    end
    if state.done == true then
        return 0
    end
    maxCalls = tonumber(maxCalls) or 1
    if maxCalls < 1 then
        maxCalls = 1
    end
    if state.mode == nil then
        if Inv._ready ~= true then
            Inv.Flush({ force = true, forceEngine = false })
        end
        if Inv._ready == true and type(Inv._itemBySlot) == "table" then
            state.mode = "slots"
        else
            state.mode = "scan"
        end
    end
    if state.mode == "scan" then
        -- One bag list for the walk. Each later slice resumes the slot cursor,
        -- so a cold bag is visited once instead of re-walking the prefix.
        if state.scanBags == nil then
            local BA = StockPiler.BagAdapter
            state.scanBags = (BA and BA.FetchLight and BA.FetchLight()) or {}
            state.scanBag = 1
            state.scanSlot = nil
        end
        local function Present(item)
            if type(item) ~= "table" then
                return false
            end
            if (tonumber(item.uniqueID) or 0) > 0 then
                return true
            end
            local qty = tonumber(item.stackCount) or tonumber(item.Count) or 0
            return qty > 0
        end
        local bags = state.scanBags
        local bi = tonumber(state.scanBag) or 1
        local slotKey = state.scanSlot
        local n = 0
        local examined = 0
        local stopped = false
        while bi <= #bags and n < maxCalls and stopped ~= true do
            local bag = bags[bi]
            local data = type(bag) == "table" and bag.data or nil
            local bagType = type(bag) == "table" and tostring(bag.bagType or bag.bagKey or "craft") or "craft"
            if type(data) ~= "table" then
                bi = bi + 1
                slotKey = nil
            elseif #data > 0 then
                local slot = tonumber(slotKey) or 0
                local bagDone = false
                while n < maxCalls and stopped ~= true and bagDone ~= true do
                    slot = slot + 1
                    if slot > #data then
                        bagDone = true
                    else
                        examined = examined + 1
                        local item = data[slot]
                        if Present(item) then
                            n = n + 1
                            if fn(item, bagType, slot) == false then
                                stopped = true
                            end
                        end
                        slotKey = slot
                    end
                end
                if bagDone then
                    bi = bi + 1
                    slotKey = nil
                end
            else
                local guard = 0
                local bagDone = false
                while n < maxCalls and stopped ~= true and bagDone ~= true and guard < 100000 do
                    guard = guard + 1
                    local nextSlot, item = next(data, slotKey)
                    if nextSlot == nil then
                        bagDone = true
                    else
                        slotKey = nextSlot
                        examined = examined + 1
                        if type(nextSlot) == "number" and Present(item) then
                            n = n + 1
                            if fn(item, bagType, tonumber(nextSlot) or 0) == false then
                                stopped = true
                            end
                        end
                    end
                end
                if bagDone then
                    bi = bi + 1
                    slotKey = nil
                end
            end
        end
        state.scanBag = bi
        state.scanSlot = slotKey
        if bi > #bags and stopped ~= true then
            state.done = true
            state.scanBags = nil
            state.scanBag = nil
            state.scanSlot = nil
        else
            state.done = false
        end
        return n, examined
    end
    local slotsByBag = Inv._itemBySlot
    local function NextKey(tbl, key)
        if key ~= nil and tbl[key] == nil then
            return nil, nil, false
        end
        local ok, nextKey, val = pcall(next, tbl, key)
        if not ok then
            return nil, nil, false
        end
        return nextKey, val, true
    end
    local visited = 0
    local bagKey = state.bag
    local slotKey = state.slot
    if state.resume ~= true then
        local firstBag, _, okBag = NextKey(slotsByBag, nil)
        if okBag ~= true then
            state.invalid = true
            state.done = true
            state.bag = nil
            state.slot = nil
            state.resume = false
            return 0
        end
        bagKey = firstBag
        slotKey = nil
    elseif bagKey == nil or slotsByBag[bagKey] == nil then
        state.invalid = true
        state.done = true
        state.bag = nil
        state.slot = nil
        state.resume = false
        return 0
    end
    while bagKey ~= nil and visited < maxCalls do
        local slots = slotsByBag[bagKey]
        if type(slots) ~= "table" then
            local nextBag, _, okBag = NextKey(slotsByBag, bagKey)
            if okBag ~= true then
                state.invalid = true
                state.done = true
                state.bag = nil
                state.slot = nil
                state.resume = false
                return visited
            end
            bagKey = nextBag
            slotKey = nil
        else
            if slotKey ~= nil and slots[slotKey] == nil then
                state.invalid = true
                state.done = true
                state.bag = nil
                state.slot = nil
                state.resume = false
                return visited
            end
            local guard = 0
            local bagDone = false
            while visited < maxCalls and guard < 100000 and bagDone ~= true do
                guard = guard + 1
                local nextSlot, item, okSlot = NextKey(slots, slotKey)
                if okSlot ~= true then
                    state.invalid = true
                    state.done = true
                    state.bag = nil
                    state.slot = nil
                    state.resume = false
                    return visited
                end
                if nextSlot == nil then
                    bagDone = true
                else
                    slotKey = nextSlot
                    visited = visited + 1
                    local keep = true
                    if type(item) == "table" then
                        keep = fn(item, bagKey, tonumber(nextSlot) or nextSlot)
                    end
                    if keep == false or visited >= maxCalls then
                        state.bag = bagKey
                        state.slot = slotKey
                        state.resume = true
                        state.done = false
                        state.invalid = nil
                        return visited
                    end
                end
            end
            local nextBag, _, okBag = NextKey(slotsByBag, bagKey)
            if okBag ~= true then
                state.invalid = true
                state.done = true
                state.bag = nil
                state.slot = nil
                state.resume = false
                return visited
            end
            bagKey = nextBag
            slotKey = nil
        end
    end
    state.bag = nil
    state.slot = nil
    state.resume = false
    state.done = true
    state.invalid = nil
    return visited
end

--- fn(item [, bagKey, slot]). Extra args are optional (Lua ignores unused params).
function Inv.ForEachItem(fn)
    if type(fn) ~= "function" then
        return
    end
    if Inv._ready ~= true then
        Inv.Flush({ force = true, forceEngine = false })
    end
    if Inv._ready == true and type(Inv._itemBySlot) == "table" then
        for bagKey, slots in pairs(Inv._itemBySlot) do
            if type(slots) == "table" then
                for slot, item in pairs(slots) do
                    if type(item) == "table" then
                        fn(item, bagKey, tonumber(slot) or 0)
                    end
                end
            end
        end
        return
    end
    local BA = StockPiler.BagAdapter
    if not BA then
        return
    end
    local bags = BA.FetchLight()
    for i = 1, #bags do
        local bag = bags[i]
        local defaultKey = type(bag) == "table" and tostring(bag.bagType or bag.bagKey or "craft") or "craft"
        BA.IterateSlots(bag, function(bagType, slot, item)
            if type(item) == "table" then
                fn(item, tostring(bagType or defaultKey), tonumber(slot) or 0)
            end
        end)
    end
end

function Inv.CanUseCraftingItem(item)
    if type(item) ~= "table" then
        return false
    end
    -- DataUtils indexes CultivationWindow / CraftingSystem; skip until those mods exist.
    if DataUtils and type(DataUtils.PlayerTradeSkillLevelIsEnoughForItem) == "function"
        and CultivationWindow ~= nil and CraftingSystem ~= nil
    then
        local ok, enough
        if StockPiler.Debug and StockPiler.Debug.TryCallQuiet then
            ok, enough = StockPiler.Debug.TryCallQuiet(
                "DataUtils.PlayerTradeSkillLevelIsEnoughForItem",
                DataUtils.PlayerTradeSkillLevelIsEnoughForItem,
                item
            )
        else
            ok, enough = pcall(DataUtils.PlayerTradeSkillLevelIsEnoughForItem, item)
        end
        if ok then
            return enough == true
        end
    end
    local req = tonumber(item.craftingSkillRequirement) or 0
    if req <= 0 then
        return true
    end
    local cultType = tonumber(item.cultivationType) or 0
    local Caps = StockPiler.TradeSkillCaps
    local level = 0
    if cultType ~= 0 then
        level = Caps and Caps.GetCultSkill and Caps.GetCultSkill() or 0
    else
        level = Caps and Caps.GetApoSkill and Caps.GetApoSkill() or 0
    end
    return level >= req
end

function Inv.IsDirty()
    return Inv._dirty == true or Inv._dirtyFull == true
end

