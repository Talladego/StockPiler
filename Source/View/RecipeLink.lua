----------------------------------------------------------------
-- StockPiler RecipeLink -- share and import
-- The codec lives in Source/Knowledge/RecipeLinkCodec.lua.
----------------------------------------------------------------

StockPiler = StockPiler or {}
StockPiler.RecipeLink = StockPiler.RecipeLink or {}
local RL = StockPiler.RecipeLink
local ID_MAX = RL._priv.ID_MAX
local T = RL._priv.T
local Print = RL._priv.Print
local ToNarrow = RL._priv.ToNarrow
local ToW = RL._priv.ToW
local ValidName = RL._priv.ValidName
local StrictInt = RL._priv.StrictInt
local ValidRk = RL._priv.ValidRk
local SlotsHaveMainAndContainer = RL._priv.SlotsHaveMainAndContainer
local AttachSlotsFromKnowledge = RL._priv.AttachSlotsFromKnowledge
local AttachCarriedSlotDetails = RL._priv.AttachCarriedSlotDetails

function RL.ResolvedRecipeKey(fields)
    if type(fields) ~= "table" then
        return ""
    end
    local slots = fields.slots
    if (type(slots) ~= "table" or #slots < 1) and type(fields.slotsEncoded) == "string" then
        slots = RL.DecodeSlots(fields.slotsEncoded)
    end
    if type(slots) ~= "table" or #slots < 1 then
        return ""
    end
    local RS = StockPiler.RecipeSpec
    if not (RS and RS.RecipeSpecKey) then
        return ""
    end
    return tostring(RS.RecipeSpecKey(slots) or "")
end

--- True when this potion already lists the recomputed fingerprint.
function RL.RecipeIsKnown(fields)
    local uid = tonumber(fields and fields.uid) or 0
    if uid <= 0 then
        return false
    end
    local rk = RL.ResolvedRecipeKey(fields)
    if rk == "" then
        return false
    end
    local RS = StockPiler.RecipeSpec
    if not (RS and RS.GetPotion) then
        return false
    end
    local potionKey = RS.PotionKeyFromUid and RS.PotionKeyFromUid(uid) or ("uid:" .. tostring(uid))
    local potion = RS.GetPotion(potionKey)
    if type(potion) ~= "table" then
        return false
    end
    if tostring(potion.activeRecipeKey or "") == rk
        or tostring(potion.activeRecipeSpecKey or "") == rk
        or tostring(potion.recipeSpecKey or "") == rk
    then
        return true
    end
    if type(potion.recipeKeys) == "table" then
        for i = 1, #potion.recipeKeys do
            if tostring(potion.recipeKeys[i]) == rk then
                return true
            end
        end
    end
    return false
end

--- Collect share fields from a Potions or Watch list row.
function RL.FieldsFromRow(data)
    if type(data) ~= "table" then
        return nil
    end
    if data.kind == "plant" or data.isPlantWatch == true then
        return nil
    end
    if data.skillUp == true or data.upgradeWatch == true or data.addonOwned == true then
        return nil
    end
    local uid = tonumber(data.uniqueID) or tonumber(data.outputUid) or 0
    local watchKey = tostring(data.potionRecipeKey or data.potionKey or data.id or "")
    local rk = tostring(data.recipeSpecKey or "")
    local RS = StockPiler.RecipeSpec
    if watchKey ~= "" and RS and RS.ParsePotionRecipeKey then
        local parsed = RS.ParsePotionRecipeKey(watchKey)
        if type(parsed) == "table" then
            if uid <= 0 then
                uid = tonumber(parsed.outputUid) or 0
            end
            if rk == "" and parsed.recipeSpecKey then
                rk = tostring(parsed.recipeSpecKey)
            end
        end
    end
    if uid <= 0 then
        return nil
    end

    local name = data.baseName or data.name
    local icon = tonumber(data.iconNum) or 0
    local rarity = tonumber(data.rarity)
    local iLevel = tonumber(data.iLevel) or tonumber(data.levelNum) or tonumber(data.level)
    -- GetPotion accepts a numeric uid or "uid:<n>", not a composite "uid:X|rk:Y" watch key.
    local potion = nil
    if RS and RS.GetPotion then
        potion = RS.GetPotion(uid)
    end
    if type(potion) == "table" then
        if (icon <= 0) then
            icon = tonumber(potion.iconNum) or icon
        end
        if name == nil or ToNarrow(name) == "" then
            name = potion.name
        end
        if rarity == nil then
            rarity = tonumber(potion.rarity)
        end
        if iLevel == nil or iLevel <= 0 then
            iLevel = tonumber(potion.iLevel)
        end
    end
    if (rarity == nil or (iLevel == nil or iLevel <= 0))
        and StockPiler.Inventory and StockPiler.Inventory.ResolvePotionItemData
    then
        local itemData = StockPiler.Inventory.ResolvePotionItemData(watchKey, uid, data.itemData)
        if type(itemData) == "table" then
            if rarity == nil then
                rarity = tonumber(itemData.rarity)
            end
            if iLevel == nil or iLevel <= 0 then
                iLevel = tonumber(itemData.iLevel) or tonumber(itemData.level)
            end
        end
    end
    if iLevel ~= nil and iLevel <= 0 then
        iLevel = nil
    end

    local fields = {
        uid = uid,
        rk = rk,
        name = name,
        icon = icon,
        rarity = rarity,
        iLevel = iLevel,
    }
    return AttachSlotsFromKnowledge(fields)
end

local function RaiseChatLimit()
    if type(TextEditBoxSetMaxChars) == "function" then
        TextEditBoxSetMaxChars(RL.CHAT_EDIT_BOX, RL.CHAT_MAX_CHARS)
    end
end

local function ExistingChatText()
    if type(TextEditBoxGetText) ~= "function" then
        return ""
    end
    return ToNarrow(TextEditBoxGetText(RL.CHAT_EDIT_BOX))
end

local function ChatTextFits(text)
    local combined = string.len(ExistingChatText()) + string.len(ToNarrow(text))
    if combined > RL.CHAT_MAX_CHARS then
        Print(T("link.too_long"))
        return false
    end
    return true
end

local function ResolvedShareSlots(fields)
    if type(fields) ~= "table" then
        return nil
    end
    if type(fields.slots) == "table" and #fields.slots > 0 then
        return fields.slots
    end
    if type(fields.slotsEncoded) == "string" and fields.slotsEncoded ~= "" then
        return RL.DecodeSlots(fields.slotsEncoded)
    end
    return nil
end

local function PlainForShare(fields)
    fields = AttachSlotsFromKnowledge(fields)
    local slots = ResolvedShareSlots(fields)
    if type(slots) ~= "table" or #slots < 1 then
        Print(T("link.share_no_slots"))
        return nil
    end
    -- Same gate as import. A learned main with no container must not become a link.
    if SlotsHaveMainAndContainer(slots) ~= true then
        Print(T("link.share_need_both"))
        return nil
    end
    -- Prefer cultivable twins in the payload when known; butcher/vendor only if alone.
    local Spec = StockPiler.RecipeSpec
    if Spec and Spec.PreferGrowableSlotExemplars then
        Spec.PreferGrowableSlotExemplars(slots)
        fields.slots = slots
    end
    local plain = RL.SerializePlain(fields)
    if plain == nil or string.find(plain, "slots=", 1, true) == nil then
        Print(T("link.share_no_slots"))
        return nil
    end
    if string.len("StockPiler:" .. plain) > RL.LINK_MAX_DATA then
        Print(T("link.too_long"))
        return nil
    end
    return plain
end

function RL.ShareFields(fields)
    fields = type(fields) == "table" and fields or nil
    if fields == nil then
        Print(T("link.empty"))
        return false
    end
    local plain = PlainForShare(fields)
    if plain == nil then
        return false
    end
    if type(CreateHyperLink) ~= "function" or type(EA_ChatWindow) ~= "table"
        or type(EA_ChatWindow.InsertText) ~= "function"
    then
        Print(T("link.no_chat"))
        return false
    end
    RaiseChatLimit()
    local linkText = T("link.chat_label_named", { name = RL.DisplayName(fields) })
    local linkData = ToW("StockPiler:" .. plain)
    local doneLink = CreateHyperLink(linkData, linkText, RL.LINK_COLOR, {})
    if doneLink == nil or not ChatTextFits(doneLink) then
        if doneLink == nil then
            Print(T("link.no_chat"))
        end
        return false
    end
    EA_ChatWindow.InsertText(doneLink)
    local key = RL.WatchKeyFromFields(fields)
    if key then
        RL._lastShareKey = key
    end
    return true
end

function RL.CopyFields(fields)
    fields = type(fields) == "table" and fields or nil
    if fields == nil then
        Print(T("link.empty"))
        return false
    end
    local plain = PlainForShare(fields)
    if plain == nil then
        return false
    end
    if type(EA_ChatWindow) ~= "table" or type(EA_ChatWindow.InsertText) ~= "function" then
        Print(T("link.no_chat"))
        return false
    end
    RaiseChatLimit()
    local line = ToW("/stp apply " .. plain)
    if not ChatTextFits(line) then
        return false
    end
    EA_ChatWindow.InsertText(line)
    Print(T("link.copied"))
    return true
end

function RL.ShareFromRow(data)
    local fields = RL.FieldsFromRow(data)
    if fields == nil then
        Print(T("link.empty"))
        return false
    end
    return RL.ShareFields(fields)
end

function RL.ShareWatchKey(watchKey)
    watchKey = tostring(watchKey or "")
    if watchKey == "" then
        Print(T("link.empty"))
        return false
    end
    local RS = StockPiler.RecipeSpec
    local parsed = RS and RS.ParsePotionRecipeKey and RS.ParsePotionRecipeKey(watchKey) or nil
    local uid = type(parsed) == "table" and tonumber(parsed.outputUid) or 0
    local rk = type(parsed) == "table" and tostring(parsed.recipeSpecKey or "") or ""
    if uid <= 0 then
        Print(T("link.empty"))
        return false
    end
    local name = nil
    local icon = 0
    local potion = nil
    if RS and RS.GetPotion then
        potion = RS.GetPotion(parsed.potionKey or watchKey)
        if type(potion) == "table" then
            name = potion.name
            icon = tonumber(potion.iconNum) or 0
        end
    end
    local fakeRow = {
        potionRecipeKey = watchKey,
        uniqueID = uid,
        recipeSpecKey = rk,
        name = name,
        iconNum = icon,
        rarity = potion and potion.rarity,
        iLevel = potion and potion.iLevel,
    }
    return RL.ShareFromRow(fakeRow)
end

local function AfterPotionImport()
    if StockPiler.Knowledge and StockPiler.Knowledge.Touch then
        pcall(StockPiler.Knowledge.Touch, "recipe-link")
    end
    if StockPiler.PlanSnapshot and StockPiler.PlanSnapshot.Invalidate then
        pcall(StockPiler.PlanSnapshot.Invalidate)
    end
    local Sch = StockPiler.Scheduler
    if Sch and Sch.EnqueuePlanRebuild then
        pcall(Sch.EnqueuePlanRebuild, { nudge = true })
    end
    if StockPiler.Ui and StockPiler.Ui.RefreshCatalogRows then
        pcall(StockPiler.Ui.RefreshCatalogRows)
    end
    if StockPilerTabPotions and StockPilerTabPotions.Refresh then
        pcall(StockPilerTabPotions.Refresh)
    end
    if StockPilerTabWatch and StockPilerTabWatch.Refresh then
        pcall(StockPilerTabWatch.Refresh)
    end
end

local function ShowPotionsTab()
    if StockPiler.Ui and StockPiler.Ui.ShowWindow then
        local tab = StockPilerWindow and StockPilerWindow.TABS_POTIONS or 1
        StockPiler.Ui.ShowWindow(tab)
    end
end

--- Import linked recipe into Known Potions when not already known.
--- Returns: "known" | "imported" | "noslots" | "failed"
function RL.ImportKnownPotion(fields)
    fields = type(fields) == "table" and fields or nil
    if fields == nil then
        return "failed"
    end
    local uid = StrictInt(fields.uid, 1, ID_MAX, false)
    if uid == nil then
        return "failed"
    end
    if fields.name ~= nil and tostring(fields.name) ~= "" then
        local name = ValidName(fields.name)
        if name == nil then
            return "failed"
        end
        fields.name = name
    end
    if fields.icon ~= nil and tostring(fields.icon) ~= "" then
        local icon = StrictInt(fields.icon, 0, ID_MAX, false)
        if icon == nil then
            return "failed"
        end
        fields.icon = icon
    end
    if fields.rk ~= nil and tostring(fields.rk) ~= "" then
        if ValidRk(fields.rk) == nil then
            return "failed"
        end
    end

    local slots = fields.slots
    if (type(slots) ~= "table" or #slots < 1) and type(fields.slotsEncoded) == "string" and fields.slotsEncoded ~= "" then
        slots = RL.DecodeSlots(fields.slotsEncoded)
        if slots == nil then
            return "failed"
        end
    end
    if type(slots) ~= "table" or #slots < 1 then
        return "noslots"
    end
    local enc = RL.EncodeSlots(slots)
    if enc == nil or enc == "" then
        return "failed"
    end
    slots = RL.DecodeSlots(enc)
    if type(slots) ~= "table" or SlotsHaveMainAndContainer(slots) ~= true then
        return "failed"
    end
    local details = fields.details
    if type(details) ~= "table" and type(fields.detailsEncoded) == "string" and fields.detailsEncoded ~= "" then
        details = RL.DecodeItemDetails(fields.detailsEncoded)
    end
    if type(details) == "table" then
        AttachCarriedSlotDetails(slots, details)
    end

    local RS = StockPiler.RecipeSpec
    if not (RS and RS.RegisterKnownPotion and RS.RecipeSpecKey) then
        return "failed"
    end
    local rk = tostring(RS.RecipeSpecKey(slots) or "")
    if rk == "" then
        return "failed"
    end

    local out = { uniqueID = uid }
    if fields.name ~= nil and ToNarrow(fields.name) ~= "" then
        out.name = ToW(fields.name)
    end
    local icon = tonumber(fields.icon) or 0
    local carriedOut = type(details) == "table" and details[uid] or nil
    if (out.name == nil or ToNarrow(out.name) == "") and type(carriedOut) == "table"
        and carriedOut.name ~= nil and ToNarrow(carriedOut.name) ~= ""
    then
        out.name = ToW(carriedOut.name)
    end
    if icon <= 0 and type(carriedOut) == "table" then
        icon = tonumber(carriedOut.icon) or 0
    end
    if icon > 0 then
        out.iconNum = icon
    end
    local rarity = tonumber(fields.rarity)
    local iLevel = tonumber(fields.iLevel) or tonumber(fields.lv) or tonumber(fields.level)
    if rarity ~= nil then
        out.rarity = rarity
    end
    if iLevel ~= nil and iLevel > 0 then
        out.iLevel = iLevel
    end
    local quality = "good"
    if RS.OutputQuality then
        quality = RS.OutputQuality(out) or "good"
    end
    if quality == "failed" then
        quality = "good"
    end
    -- Refresh link exemplars even when already known (old imports skipped slot
    -- updates when the fingerprint row already existed).
    local alreadyKnown = RL.RecipeIsKnown({ uid = uid, slots = slots }) == true
    if RS.ImportSharedRecipe then
        local imported = RS.ImportSharedRecipe(uid, slots, {
            out = out,
            quality = quality,
            skipRegister = alreadyKnown,
        })
        if imported ~= "imported" then
            return imported == "known" and "known" or "failed"
        end
        AfterPotionImport()
        return alreadyKnown and "known" or "imported"
    end

    local Know = StockPiler.Knowledge
    local recipes = Know and Know.Recipes and Know.Recipes() or nil
    if type(recipes) ~= "table" then
        return "failed"
    end
    if type(recipes[rk]) ~= "table" then
        recipes[rk] = {
            recipeSpecKey = rk,
            slots = slots,
            outcomes = {},
            brewAttempts = 0,
            brewSuccesses = 0,
            brewCrits = 0,
            brewSuperCrits = 0,
            brewFailures = 0,
            brewVolatiles = 0,
            yieldProductSum = 0,
            yieldSamples = 0,
            crafts = 0,
            outputUid = uid,
            activeOutcomeUid = uid,
            sharedImport = true,
            unverified = true,
        }
    else
        recipes[rk].slots = slots
    end
    if RS.SlimRecipeForStorage then
        pcall(RS.SlimRecipeForStorage, recipes[rk])
    end
    if alreadyKnown ~= true then
        RS.RegisterKnownPotion(uid, out, rk, quality, { linkImport = true })
    end
    AfterPotionImport()
    return alreadyKnown and "known" or "imported"
end

--- Import a chat link or pasted recipe into Known Potions (no watch).
function RL.OpenLinkedRecipe(fields)
    fields = type(fields) == "table" and fields or nil
    if fields == nil then
        Print(T("link.bad_payload"))
        return false
    end
    local name = RL.DisplayName(fields)
    local result = RL.ImportKnownPotion(fields)
    if result == "known" then
        ShowPotionsTab()
        Print(T("link.already_known", { name = name }))
        return true
    end
    if result == "imported" then
        ShowPotionsTab()
        Print(T("link.imported", { name = name }))
        return true
    end
    if result == "noslots" then
        Print(T("link.need_slots", { name = name }))
        return false
    end
    Print(T("link.import_failed", { name = name }))
    return false
end

function RL.ShowContextMenuForRow(data)
    data = type(data) == "table" and data or nil
    local fields = RL.FieldsFromRow(data)
    if fields == nil then
        return false
    end
    RL._contextFields = fields
    if type(EA_Window_ContextMenu) ~= "table"
        or type(EA_Window_ContextMenu.CreateContextMenu) ~= "function"
    then
        return RL.ShareFields(fields)
    end
    local anchor = SystemData and SystemData.ActiveWindow and SystemData.ActiveWindow.name
    EA_Window_ContextMenu.CreateContextMenu(anchor or "StockPilerWindow")
    EA_Window_ContextMenu.AddMenuItem(
        T("link.menu_link"),
        RL.OnContextLinkInChat,
        false,
        true
    )
    EA_Window_ContextMenu.AddMenuItem(
        T("link.menu_copy"),
        RL.OnContextCopyString,
        false,
        true
    )
    EA_Window_ContextMenu.Finalize()
    return true
end

function RL.OnContextLinkInChat()
    local fields = RL._contextFields
    RL._contextFields = nil
    if type(fields) ~= "table" then
        Print(T("link.empty"))
        return
    end
    RL.ShareFields(fields)
end

function RL.OnContextCopyString()
    local fields = RL._contextFields
    RL._contextFields = nil
    if type(fields) ~= "table" then
        Print(T("link.empty"))
        return
    end
    RL.CopyFields(fields)
end

function RL.IsShiftFlags(flags)
    local shift = SystemData and SystemData.ButtonFlags and SystemData.ButtonFlags.SHIFT
    if shift == nil then
        return false
    end
    if flags == shift then
        return true
    end
    if type(flags) == "number" and flags ~= 0 and bit and bit.band then
        return bit.band(flags, shift) ~= 0
    end
    return false
end

--- Shift+left-click inserts the chat link. An ordinary click does nothing here.
function RL.ShareRowIfShift(data, flags)
    if RL.IsShiftFlags(flags) ~= true then
        return false
    end
    if type(data) ~= "table" then
        return false
    end
    if data.kind == "plant" or data.isPlantWatch == true or data.skillUp == true
        or data.upgradeWatch == true or data.addonOwned == true
    then
        return false
    end
    local fields = RL.FieldsFromRow(data)
    if fields == nil then
        return false
    end
    return RL.ShareFields(fields) == true
end

--- Chat click and /stp apply open the preview. Learn is the import.
function RL.PresentLinkedRecipe(fields)
    local Share = StockPiler.RecipeShare
    if Share and Share.Show then
        return Share.Show(fields) == true
    end
    return RL.OpenLinkedRecipe(fields) == true
end

function RL.OpenApply(text)
    local Share = StockPiler.RecipeShare
    if Share and Share.ShowFromPlain then
        return Share.ShowFromPlain(text) == true
    end
    local fields = RL.ParsePlain(text)
    if fields then
        return RL.OpenLinkedRecipe(fields) == true
    end
    Print(T("link.bad_payload"))
    return false
end

-- Each install keeps its own previous handler and active flag. A later addon
-- can keep calling this wrapper after shutdown; clearing the saved handler
-- would swallow ordinary item and player links.
local hyperlinkInstall = nil

local function InstallHyperlinkWrapper(prev)
    local active = true
    local function wrapper(...)
        if active ~= true then
            if prev ~= nil then
                return prev(...)
            end
            return
        end
        local linkData = ...
        local parsed = RL.ParseLinkData(linkData)
        if parsed ~= nil then
            RL.PresentLinkedRecipe(parsed)
            return
        end
        if prev ~= nil then
            return prev(...)
        end
    end
    return wrapper, function()
        active = false
    end
end

function RL.InstallHyperlinkHook()
    if RL._hyperlinkHooked then
        return
    end
    if type(EA_ChatWindow) ~= "table" or type(EA_ChatWindow.OnHyperLinkLButtonUp) ~= "function" then
        return
    end
    local prev = EA_ChatWindow.OnHyperLinkLButtonUp
    local wrapper, deactivate = InstallHyperlinkWrapper(prev)
    hyperlinkInstall = {
        wrapper = wrapper,
        deactivate = deactivate,
        prev = prev,
    }
    RL._prevOnHyperLinkLButtonUp = prev
    EA_ChatWindow.OnHyperLinkLButtonUp = wrapper
    RL._hyperlinkHooked = true
end

function RL.UninstallHyperlinkHook()
    if not RL._hyperlinkHooked then
        return
    end
    local installed = hyperlinkInstall
    if installed and installed.deactivate then
        installed.deactivate()
    end
    if type(EA_ChatWindow) == "table"
        and installed
        and EA_ChatWindow.OnHyperLinkLButtonUp == installed.wrapper
        and installed.prev ~= nil
    then
        EA_ChatWindow.OnHyperLinkLButtonUp = installed.prev
    end
    RL._hyperlinkHooked = false
end

function RL.Initialize()
    RL.InstallHyperlinkHook()
end

function RL.Shutdown()
    RL.UninstallHyperlinkHook()
    RL._contextFields = nil
end
