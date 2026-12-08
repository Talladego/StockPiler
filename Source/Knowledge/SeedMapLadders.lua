----------------------------------------------------------------
-- StockPiler SeedMap -- family ladders
----------------------------------------------------------------

StockPiler = StockPiler or {}
StockPiler.SeedMap = StockPiler.SeedMap or {}
local SM = StockPiler.SeedMap
local ItemSkillReq = SM._priv.ItemSkillReq
local GrowsTable = SM._priv.GrowsTable
local RefinesTable = SM._priv.RefinesTable
local BagSample = SM._priv.BagSample
local SeedReplantTier = SM._priv.SeedReplantTier
local IsBagSeedOrSporeItem = SM._priv.IsBagSeedOrSporeItem
local EnsureRung = SM._priv.EnsureRung
local SortRungs = SM._priv.SortRungs
local NoteSeedPlant = SM._priv.NoteSeedPlant
local HealFamilyRungSeeds = SM._priv.HealFamilyRungSeeds

function SM.BuildAllFamilyLadders()
    local Know = StockPiler.Knowledge
    local gen = Know and Know.GetGen and Know.GetGen() or 0
    local snapInv = StockPiler.Inventory
    local snap = snapInv and snapInv.GetSnapGen and tonumber(snapInv.GetSnapGen()) or 0
    local vendorGen = 0
    local VA = StockPiler.VendorAdapter
    if VA ~= nil then
        vendorGen = tonumber(VA._matchIndexGen) or 0
    end
    -- Bag and vendor events only change these generations. This read rebuilds
    -- when the key differs. Nothing in the bag handler calls this function.
    local cacheKey = tostring(gen) .. ":" .. tostring(snap) .. ":" .. tostring(vendorGen)
    if type(SM._familyLadderCache) == "table" and SM._familyLadderCacheKey == cacheKey then
        return SM._familyLadderCache
    end
    local families = {}
    local Items = StockPiler.Items
    local MS = StockPiler.MaterialSpec

    local function roleEffectForUid(uid)
        uid = tonumber(uid) or 0
        local role, effectId = "unknown", 0
        if uid > 0 and Items and Items.ToSpec then
            local spec = Items.ToSpec(uid)
            if type(spec) == "table" then
                role = tostring(spec.role or "unknown")
                effectId = tonumber(spec.effectId) or 0
            end
        end
        if (role == "" or role == "unknown") and uid > 0 and MS and MS.FromUid then
            local spec = MS.FromUid(uid)
            if type(spec) == "table" then
                if role == "unknown" or role == "" then
                    role = tostring(spec.role or "unknown")
                end
                if effectId <= 0 then
                    effectId = tonumber(spec.effectId) or 0
                end
            end
        end
        return role, effectId
    end

    local grows = GrowsTable()
    if type(grows) == "table" then
        for seedKey, bucket in pairs(grows) do
            local seedUid = tonumber(seedKey) or 0
            if seedUid > 0 and type(bucket) == "table" then
                local seedSample = BagSample(seedUid)
                local seedReq = ItemSkillReq(seedSample or {})
                if seedReq < 1 then
                    seedReq = ItemSkillReq(bucket)
                end
                if type(bucket.products) == "table" then
                    for plantKey, _ in pairs(bucket.products) do
                        local plantUid = tonumber(plantKey) or 0
                        local plantSample = BagSample(plantUid)
                        local plantReq = ItemSkillReq(plantSample or {})
                        local role, effectId = roleEffectForUid(plantUid > 0 and plantUid or seedUid)
                        local plantName = (plantSample and plantSample.name) or ""
                        local seedName = (seedSample and seedSample.name) or ""
                        -- Crit / special harvest can yield a higher-tier plant from a
                        -- lower seed. Do not pin that higher rung to the lower seedUid
                        -- (Fusk L100 spore must not own the L125 rung when L125 spore exists).
                        if plantReq > 0 and seedReq > 0 and plantReq > seedReq then
                            NoteSeedPlant(families, seedUid, 0, seedReq, seedName, role, effectId)
                            NoteSeedPlant(families, 0, plantUid, plantReq, plantName, role, effectId, {
                                healSeed = false,
                            })
                        else
                            local req = plantReq > 0 and plantReq or seedReq
                            local name = plantName ~= "" and plantName or seedName
                            NoteSeedPlant(families, seedUid, plantUid, req, name, role, effectId)
                        end
                    end
                elseif seedReq >= 1 then
                    local role, effectId = roleEffectForUid(seedUid)
                    NoteSeedPlant(families, seedUid, 0, seedReq, seedSample and seedSample.name, role, effectId)
                end
            end
        end
    end

    local refines = RefinesTable()
    if type(refines) == "table" then
        for plantKey, entry in pairs(refines) do
            if type(entry) == "table" then
                local plantUid = tonumber(plantKey) or 0
                local seedUid = tonumber(entry.seedUid) or 0
                local plantSample = BagSample(plantUid)
                local req = ItemSkillReq(plantSample or {})
                if req < 1 and seedUid > 0 then
                    req = ItemSkillReq(BagSample(seedUid) or {})
                end
                local role, effectId = roleEffectForUid(plantUid > 0 and plantUid or seedUid)
                NoteSeedPlant(families, seedUid, plantUid, req, plantSample and plantSample.name, role, effectId)
            end
        end
    end

    local function considerItem(item)
        if type(item) ~= "table" then
            return
        end
        local uid = tonumber(item.uniqueID) or tonumber(item.uid) or 0
        if uid <= 0 then
            return
        end
        if SM.IsSeedPacketUid and SM.IsSeedPacketUid(uid) then
            return
        end
        local req = ItemSkillReq(item)
        if req < 1 then
            return
        end
        if IsBagSeedOrSporeItem(item) then
            local plantUid = tonumber(SM.PrimaryPlantForSeed and SM.PrimaryPlantForSeed(uid)) or 0
            local role, effectId = roleEffectForUid(plantUid > 0 and plantUid or uid)
            NoteSeedPlant(families, uid, plantUid, req, item.name, role, effectId)
        elseif SM.ItemLooksLikeRefinablePlant and SM.ItemLooksLikeRefinablePlant(item) == true then
            local seedUid = 0
            if SM.ResolveSeedUidForPlant then
                seedUid = tonumber(SM.ResolveSeedUidForPlant(uid, nil)) or 0
            end
            local role, effectId = roleEffectForUid(uid)
            NoteSeedPlant(families, seedUid, uid, req, item.name, role, effectId)
        end
    end

    local Inv = StockPiler.Inventory
    if Inv and Inv.ForEachItem then
        Inv.ForEachItem(considerItem)
    end

    local items = StockPiler.Account and StockPiler.Account.items
    if type(items) == "table" then
        for key, row in pairs(items) do
            if type(row) == "table" then
                if row.uniqueID == nil and tonumber(key) then
                    row = { uniqueID = tonumber(key), name = row.name, craftingSkillRequirement = row.craftingSkillRequirement }
                end
                considerItem(row)
            end
        end
    end

    local VA = StockPiler.VendorAdapter
    if VA and VA.GetMatchIndex then
        local index = VA.GetMatchIndex()
        if type(index) == "table" and type(index.rows) == "table" then
            for i = 1, #index.rows do
                local row = index.rows[i]
                considerItem(row and row.item)
            end
        end
    end

    for _, bucket in pairs(families) do
        SortRungs(bucket.rungs)
    end
    HealFamilyRungSeeds(families)
    SM._familyLadderCache = families
    SM._familyLadderCacheGen = gen
    SM._familyLadderCacheKey = cacheKey
    return families
end

function SM.GetFamilyLadder(familyKey)
    familyKey = tostring(familyKey or "")
    if familyKey == "" then
        return nil
    end
    local all = SM.BuildAllFamilyLadders()
    return all[familyKey]
end

function SM.GetFamilyLadderForSpec(spec)
    local key = SM.FamilyKeyFromSpec(spec)
    if not key then
        return nil
    end
    return SM.GetFamilyLadder(key)
end

--- Merge all role/effect buckets that share a genus into one climb ladder.
--- Needed when L1 vendor seed is labeled ingredient and the watch plant is extender
--- (e.g. Gobswort Spore @1 vs Taut Gobswort @200).
function SM.GetGenusLadder(genus)
    genus = string.lower(tostring(genus or ""))
    if genus == "" then
        return nil
    end
    local Inv = StockPiler.Inventory
    local snap = Inv and Inv.GetSnapGen and tonumber(Inv.GetSnapGen()) or 0
    local know = StockPiler.Knowledge and StockPiler.Knowledge.GetGen and tonumber(StockPiler.Knowledge.GetGen()) or 0
    if SM._genusLadderKnow ~= know or SM._genusLadderSnap ~= snap then
        SM._genusLadderCache = {}
        SM._genusLadderKnow = know
        SM._genusLadderSnap = snap
    end
    local cache = SM._genusLadderCache or {}
    SM._genusLadderCache = cache
    local key = genus
    local hit = cache[key]
    if hit ~= nil then
        if hit == false then
            return nil
        end
        return hit
    end
    local all = SM.BuildAllFamilyLadders()
    local merged = nil
    local roles = {}
    for _, bucket in pairs(all) do
        if type(bucket) == "table" and tostring(bucket.genus or "") == genus then
            if type(merged) ~= "table" then
                merged = {
                    key = genus .. "|*|0",
                    genus = genus,
                    role = tostring(bucket.role or "unknown"),
                    effectId = tonumber(bucket.effectId) or 0,
                    rungs = {},
                    merged = true,
                }
            end
            local role = tostring(bucket.role or "")
            if role ~= "" and role ~= "unknown" then
                roles[role] = true
                -- Prefer a concrete cult role over "ingredient" for buy-path labeling.
                if merged.role == "unknown" or merged.role == "ingredient" then
                    merged.role = role
                end
            end
            if type(bucket.rungs) == "table" then
                local srcRole = tostring(bucket.role or "")
                local srcKnown = srcRole ~= "" and srcRole ~= "unknown"
                for i = 1, #bucket.rungs do
                    local src = bucket.rungs[i]
                    local rung = EnsureRung(merged, tonumber(src.skillReq) or 0)
                    if rung then
                        local seedUid = tonumber(src.seedUid) or 0
                        local plantUid = tonumber(src.plantUid) or 0
                        local curSeed = tonumber(rung.seedUid) or 0
                        local curPlant = tonumber(rung.plantUid) or 0
                        local wantReq = tonumber(rung.skillReq) or 0
                        local function uidReq(uid)
                            uid = tonumber(uid) or 0
                            if uid <= 0 then
                                return 0
                            end
                            local sample = BagSample(uid)
                            return ItemSkillReq(sample or {})
                        end
                        if seedUid > 0 then
                            if curSeed <= 0 then
                                rung.seedUid = seedUid
                                curSeed = seedUid
                            elseif curSeed ~= seedUid then
                                local curReq = uidReq(curSeed)
                                local newReq = uidReq(seedUid)
                                if newReq == wantReq and curReq ~= wantReq then
                                    rung.seedUid = seedUid
                                    curSeed = seedUid
                                elseif curReq ~= wantReq and newReq ~= wantReq and newReq > curReq then
                                    rung.seedUid = seedUid
                                    curSeed = seedUid
                                elseif srcKnown and curReq ~= wantReq and newReq == 0 then
                                    -- keep current
                                end
                            end
                        end
                        if plantUid > 0 then
                            -- Prefer plant from a seed-linked / known-role bucket over plant-only unknown.
                            if curPlant <= 0 or (seedUid > 0 and curSeed > 0 and srcKnown) then
                                rung.plantUid = plantUid
                            elseif curPlant <= 0 or (curSeed <= 0 and seedUid > 0) then
                                rung.plantUid = plantUid
                            end
                        end
                        if src.name and src.name ~= "" and (rung.name == nil or rung.name == "") then
                            rung.name = src.name
                        end
                    end
                end
            end
        end
    end
    if type(merged) ~= "table" then
        cache[key] = false
        return nil
    end
    SortRungs(merged.rungs)
    -- Final heal: invent missing seeds, and replace wrong lower-tier seeds on
    -- higher plant rungs (exact-name crit links used to pin L150 onto L175).
    for i = 1, #merged.rungs do
        local rung = merged.rungs[i]
        local plantUid = tonumber(rung.plantUid) or 0
        local seedUid = tonumber(rung.seedUid) or 0
        local wantReq = tonumber(rung.skillReq) or 0
        local function seedReqOf(uid)
            uid = tonumber(uid) or 0
            if uid <= 0 then
                return 0
            end
            local sample = BagSample(uid)
            return ItemSkillReq(sample or {})
        end
        local curReq = seedReqOf(seedUid)
        local needResolve = plantUid > 0 and (
            seedUid <= 0
            or (wantReq > 0 and curReq > 0 and curReq < wantReq)
        )
        if needResolve and SM.ResolveSeedUidForPlant then
            if wantReq > 0 and curReq > 0 and curReq < wantReq then
                seedUid = 0
                rung.seedUid = 0
            end
            local resolved = tonumber(SM.ResolveSeedUidForPlant(plantUid, nil)) or 0
            if resolved > 0 then
                local sReq = seedReqOf(resolved)
                -- Reject lower-tier guesses on higher rungs (no exact-name exception).
                if sReq > 0 and wantReq > 0 and sReq < wantReq then
                    resolved = 0
                end
            end
            if resolved > 0 then
                rung.seedUid = resolved
                seedUid = resolved
            end
        end
        -- Bag seed at this genus + skillReq (covers Resolve miss when grow link
        -- never recorded the same-tier seed as a product of this plant).
        seedUid = tonumber(rung.seedUid) or 0
        if seedUid <= 0 and wantReq > 0 and merged.genus and merged.genus ~= "" then
            local Inv = StockPiler.Inventory
            if Inv and Inv.ForEachItem then
                local found = 0
                Inv.ForEachItem(function(item)
                    if found > 0 or type(item) ~= "table" then
                        return
                    end
                    if not IsBagSeedOrSporeItem(item) then
                        return
                    end
                    local uid = tonumber(item.uniqueID) or 0
                    if uid <= 0 or SM.IsSeedPacketUid(uid) then
                        return
                    end
                    if SM.GenusKeyFromName(item.name) ~= merged.genus then
                        return
                    end
                    if ItemSkillReq(item) == wantReq then
                        found = uid
                    end
                end)
                if found > 0 then
                    rung.seedUid = found
                end
            end
        end
    end
    if next(roles) ~= nil then
        -- Keep a stable preferred role for dump/status (extender/main/etc. over ingredient).
        local prefer = { "extender", "stabilizer", "multiplier", "stimulant", "main", "goldweed" }
        for i = 1, #prefer do
            if roles[prefer[i]] == true then
                merged.role = prefer[i]
                break
            end
        end
    end
    cache[key] = merged or false
    return merged
end

function SM.GetGenusLadderForSpec(spec)
    if type(spec) ~= "table" then
        return nil
    end
    local _, genus = SM.FamilyKeyFromSpec(spec)
    if not genus or genus == "" then
        genus = SM.GenusKeyFromName(spec.name)
    end
    if (not genus or genus == "") then
        local uid = tonumber(spec.uid) or tonumber(spec.uniqueID) or tonumber(spec.boundUid) or 0
        if uid > 0 then
            local sample = BagSample(uid)
            genus = SM.GenusKeyFromName(sample and sample.name)
        end
    end
    return SM.GetGenusLadder(genus)
end

--- Best owned (bag) seed on the ladder with skillReq <= climbCap.
--- Skips infertile climb seeds. Prefers highest skillReq then Eternal tier.
--- A seed UID may only score at a rung it legitimately owns: its own skillReq,
--- or a contiguous same-seedUid band above it (Fusk L1+L25 share 3010030).
--- Prevents L1 spore attached to a bogus L150 plant rung from beating L125.
function SM.BestOwnedSeedOnLadder(ladder, climbCap, opts)
    opts = type(opts) == "table" and opts or {}
    if type(ladder) ~= "table" or type(ladder.rungs) ~= "table" then
        return nil
    end
    climbCap = tonumber(climbCap) or 0
    if climbCap < 1 then
        return nil
    end
    local Inv = StockPiler.Inventory
    local function seedItemReq(seedUid)
        seedUid = tonumber(seedUid) or 0
        if seedUid <= 0 then
            return 0
        end
        local sample = BagSample(seedUid)
        local req = ItemSkillReq(sample or {})
        if req <= 0 and StockPiler.Items and StockPiler.Items.GetByUid then
            req = ItemSkillReq(StockPiler.Items.GetByUid(seedUid) or {})
        end
        return req
    end
    local function seedOwnsRung(seedUid, seedReq, rungReq)
        seedUid = tonumber(seedUid) or 0
        seedReq = tonumber(seedReq) or 0
        rungReq = tonumber(rungReq) or 0
        if seedUid <= 0 or rungReq < 1 then
            return false
        end
        if seedReq <= 0 or seedReq == rungReq then
            return true
        end
        if rungReq < seedReq then
            return false
        end
        -- Contiguous same-seedUid band from seedReq to rungReq (no other seed in between).
        for i = 1, #ladder.rungs do
            local r = ladder.rungs[i]
            local req = tonumber(r.skillReq) or 0
            local s = tonumber(r.seedUid) or 0
            if req > seedReq and req <= rungReq and s > 0 and s ~= seedUid then
                return false
            end
        end
        return true
    end
    local best = nil
    local bestScore = -1
    for i = 1, #ladder.rungs do
        local rung = ladder.rungs[i]
        local req = tonumber(rung.skillReq) or 0
        if req >= 1 and req <= climbCap then
            local seedUid = tonumber(rung.seedUid) or 0
            if seedUid > 0 and not (SM.IsInfertileSeed and SM.IsInfertileSeed(seedUid)) then
                local seedReq = seedItemReq(seedUid)
                if not seedOwnsRung(seedUid, seedReq, req) then
                    seedUid = 0
                end
            end
            if seedUid > 0 and not (SM.IsInfertileSeed and SM.IsInfertileSeed(seedUid)) then
                local count = Inv and Inv.CountByUid and tonumber(Inv.CountByUid(seedUid)) or 0
                if count > 0 then
                    if opts.mainsOnly == true then
                        local role = tostring(ladder.role or "")
                        if role ~= "" and role ~= "main" and role ~= "unknown" then
                            count = 0
                        end
                    end
                end
                if count > 0 then
                    local tier = SeedReplantTier(seedUid)
                    -- Score by the seed's real tier when known, not a bogus higher rung.
                    local scoreReq = seedItemReq(seedUid)
                    if scoreReq < 1 then
                        scoreReq = req
                    end
                    local score = (scoreReq * 100000) + (tier * 1000) + count
                    if score > bestScore then
                        bestScore = score
                        best = {
                            seedUid = seedUid,
                            plantUid = tonumber(rung.plantUid) or 0,
                            skillReq = scoreReq,
                            count = count,
                            familyKey = ladder.key,
                            genus = ladder.genus,
                            role = ladder.role,
                        }
                    end
                end
            end
        end
    end
    -- Bag seeds of this genus whose skillReq matches a rung (or any owned skill <= cap)
    -- even when the ladder rung still has seedUid=0 (Wolfpaw Spore before grow link).
    local genus = string.lower(tostring(ladder.genus or ""))
    if genus ~= "" and Inv and Inv.ForEachItem then
        local rungPlantByReq = {}
        for i = 1, #ladder.rungs do
            local r = ladder.rungs[i]
            local req = tonumber(r.skillReq) or 0
            if req >= 1 then
                rungPlantByReq[req] = tonumber(r.plantUid) or 0
            end
        end
        Inv.ForEachItem(function(item)
            if type(item) ~= "table" or not IsBagSeedOrSporeItem(item) then
                return
            end
            local uid = tonumber(item.uniqueID) or tonumber(item.uid) or 0
            if uid <= 0 or (SM.IsSeedPacketUid and SM.IsSeedPacketUid(uid)) then
                return
            end
            if SM.IsInfertileSeed and SM.IsInfertileSeed(uid) then
                return
            end
            if SM.GenusKeyFromName(item.name) ~= genus then
                return
            end
            local sReq = ItemSkillReq(item)
            if sReq < 1 or sReq > climbCap then
                return
            end
            if opts.mainsOnly == true then
                local role = tostring(ladder.role or "")
                if role ~= "" and role ~= "main" and role ~= "unknown" then
                    return
                end
            end
            local count = Inv.CountByUid and tonumber(Inv.CountByUid(uid)) or 0
            if count < 1 then
                return
            end
            local tier = SeedReplantTier(uid)
            local score = (sReq * 100000) + (tier * 1000) + count
            if score > bestScore then
                bestScore = score
                best = {
                    seedUid = uid,
                    plantUid = rungPlantByReq[sReq] or 0,
                    skillReq = sReq,
                    count = count,
                    familyKey = ladder.key,
                    genus = ladder.genus,
                    role = ladder.role,
                }
            end
        end)
    end
    return best
end

--- One bag walk per inventory generation. Hot paths (status, climb picks)
--- reuse the genus lists instead of scanning again.
local function EnsureBagPlantIndex()
    local Inv = StockPiler.Inventory
    local snap = 0
    if Inv and Inv.GetSnapGen then
        snap = tonumber(Inv.GetSnapGen()) or 0
    end
    if SM._bagPlantSnap == snap and type(SM._bagPlantsByGenus) == "table" then
        return
    end
    local byGenus = {}
    SM._bagPlantScanCount = (tonumber(SM._bagPlantScanCount) or 0) + 1
    if Inv and Inv.ForEachItem then
        Inv.ForEachItem(function(item)
            if type(item) ~= "table" then
                return
            end
            if SM.ItemLooksLikeRefinablePlant(item) ~= true and item.isRefinable ~= true then
                return
            end
            local genus = SM.GenusKeyFromName(item.name)
            if genus == "" then
                return
            end
            local uid = tonumber(item.uniqueID) or tonumber(item.uid) or 0
            if uid <= 0 then
                return
            end
            local req = ItemSkillReq(item)
            local list = byGenus[genus]
            if list == nil then
                list = {}
                byGenus[genus] = list
            end
            list[#list + 1] = {
                uid = uid,
                req = req,
                name = item.name,
            }
        end)
    end
    SM._bagPlantsByGenus = byGenus
    SM._bagPlantSnap = snap
end

--- Refinable bag plants of this genus from the current inventory snapshot.
function SM.BagPlantsForGenus(genus)
    genus = string.lower(tostring(genus or ""))
    if genus == "" then
        return {}
    end
    EnsureBagPlantIndex()
    local list = SM._bagPlantsByGenus and SM._bagPlantsByGenus[genus]
    if type(list) ~= "table" then
        return {}
    end
    return list
end

--- Refinable plant on the ladder with skillReq > ownedSeedReq and <= climbCap.
function SM.BestUpgradePlantOnLadder(ladder, climbCap, ownedSeedReq, opts)
    opts = type(opts) == "table" and opts or {}
    if type(ladder) ~= "table" or type(ladder.rungs) ~= "table" then
        return nil
    end
    climbCap = tonumber(climbCap) or 0
    ownedSeedReq = tonumber(ownedSeedReq) or 0
    if climbCap < 1 then
        return nil
    end
    local Refine = StockPiler.Refine
    local Items = StockPiler.Items
    local best = nil
    local bestReq = -1
    for i = 1, #ladder.rungs do
        local rung = ladder.rungs[i]
        local req = tonumber(rung.skillReq) or 0
        local plantUid = tonumber(rung.plantUid) or 0
        if plantUid > 0 and req > ownedSeedReq and req <= climbCap then
            if opts.mainsOnly == true then
                local role = tostring(ladder.role or "")
                if role ~= "" and role ~= "main" and role ~= "unknown" then
                    plantUid = 0
                end
            end
            if plantUid > 0 and Refine and Refine.CountRefinablePlants then
                local spec = Items and Items.ToSpec and Items.ToSpec(plantUid) or nil
                local refinable = tonumber(Refine.CountRefinablePlants(plantUid, spec)) or 0
                if refinable > 0 and req > bestReq then
                    local seedUid = tonumber(rung.seedUid) or 0
                    if seedUid <= 0 and SM.ResolveSeedUidForPlant then
                        seedUid = tonumber(SM.ResolveSeedUidForPlant(plantUid, nil)) or 0
                    end
                    bestReq = req
                    best = {
                        seedUid = seedUid,
                        plantUid = plantUid,
                        skillReq = req,
                        refinable = refinable,
                        familyKey = ladder.key,
                        genus = ladder.genus,
                        role = ladder.role,
                        upgrade = true,
                    }
                end
            end
        end
    end
    -- Higher plants may sit in bags before a rung lists them (Cross while the
    -- ladder still ends at Fretting). The genus list is one shared bag walk.
    local genus = string.lower(tostring(ladder.genus or ""))
    local plants = SM.BagPlantsForGenus(genus)
    for i = 1, #plants do
        local row = plants[i]
        local req = tonumber(row.req) or 0
        local pUid = tonumber(row.uid) or 0
        if pUid > 0 and req >= 1 and req > ownedSeedReq and req <= climbCap and req > bestReq then
            local skip = false
            if opts.mainsOnly == true then
                local role = tostring(ladder.role or "")
                if role ~= "" and role ~= "main" and role ~= "unknown" then
                    skip = true
                end
            end
            if skip ~= true and Refine and Refine.CountRefinablePlants then
                local spec = Items and Items.ToSpec and Items.ToSpec(pUid) or nil
                local refinable = tonumber(Refine.CountRefinablePlants(pUid, spec)) or 0
                if refinable >= 1 then
                    local seedUid = 0
                    if SM.ResolveSeedUidForPlant then
                        seedUid = tonumber(SM.ResolveSeedUidForPlant(pUid, spec)) or 0
                    end
                    bestReq = req
                    best = {
                        seedUid = seedUid,
                        plantUid = pUid,
                        skillReq = req,
                        refinable = refinable,
                        familyKey = ladder.key,
                        genus = ladder.genus,
                        role = ladder.role,
                        upgrade = true,
                    }
                end
            end
        end
    end
    return best
end

--- Lowest buyable seed rung on ladder (usually skillReq 1), skipping infertile.
function SM.LowestBuySeedOnLadder(ladder)
    if type(ladder) ~= "table" or type(ladder.rungs) ~= "table" then
        return nil
    end
    for i = 1, #ladder.rungs do
        local rung = ladder.rungs[i]
        local seedUid = tonumber(rung.seedUid) or 0
        local req = tonumber(rung.skillReq) or 0
        if seedUid > 0 and req >= 1 and not (SM.IsInfertileSeed and SM.IsInfertileSeed(seedUid)) then
            return {
                seedUid = seedUid,
                plantUid = tonumber(rung.plantUid) or 0,
                skillReq = req,
                familyKey = ladder.key,
                genus = ladder.genus,
                role = ladder.role,
            }
        end
    end
    return nil
end

function SM.DumpFamilies(emit)
    emit = emit or print
    local all = SM.BuildAllFamilyLadders()
    local keys = {}
    for k in pairs(all) do
        keys[#keys + 1] = k
    end
    table.sort(keys)
    emit("--- seed families (" .. tostring(#keys) .. ") ---")
    for i = 1, #keys do
        local bucket = all[keys[i]]
        local parts = {}
        for r = 1, #bucket.rungs do
            local rung = bucket.rungs[r]
            parts[#parts + 1] = string.format(
                "%d:s%d/p%d",
                tonumber(rung.skillReq) or 0,
                tonumber(rung.seedUid) or 0,
                tonumber(rung.plantUid) or 0
            )
        end
        emit(string.format(
            "  %s [%s/%s/fx%s] %s",
            tostring(bucket.key),
            tostring(bucket.genus),
            tostring(bucket.role),
            tostring(bucket.effectId),
            table.concat(parts, " ")
        ))
    end
end
