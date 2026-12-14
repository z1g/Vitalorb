-- VitalOrb. MIT-style, do what you like with it.
--
-- Player health/mana orb for WoW Forever (Interface 16001), same visual family
-- as ShardOrb: masked discs, thin dark orbit buttons, macros set at CreateFrame.
-- Inner circle is health (red, drains top → bottom). Center is health %.
-- Outer ring is mana (empties from the right, going left). Eight orbit buttons
-- start empty; drop a spell, item, or macro onto them.
--
-- Forever will silently ignore later SetAttribute on a used SecureActionButton,
-- so a slot change hides the old button and creates a new named frame with
-- type/macrotext set once. That rewrite is out of combat only.

local ADDON = ...

local SPHERE_SIZE = 72
local BUTTON_SIZE = 30
local NUM_SLOTS = 8
local ORBIT_RADIUS = 58
local BORDER_THICKNESS = 3
local SPHERE_RING_THICKNESS = 8
local SPHERE_OUTER_THICKNESS = 3
local MANA_SEGS = 48
local TICK = 0.1
local TEST_SECONDS = 8

local CIRCLE_MASK = "Interface\\CharacterFrame\\TempPortraitAlphaMask"
local BORDER_COLOR = { 0.05, 0.03, 0.08, 1 }
local SPHERE_FILL = { 0, 0, 0, 1 }
local HEALTH_COLOR = { 0.52, 0.07, 0.08, 1 }
local EMPTY_SLOT = { 0.07, 0.07, 0.09, 1 }
local MANA_COLOR = { 0.08, 0.26, 0.52, 1 }

local POWER_COLORS = {
    MANA = MANA_COLOR,
    RAGE = { 0.77, 0.12, 0.23, 1 },
    ENERGY = { 1.00, 0.86, 0.10, 1 },
    FOCUS = { 1.00, 0.50, 0.25, 1 },
    RUNIC_POWER = { 0.00, 0.82, 1.00, 1 },
}

local PREFIX = "|cffff4040VitalOrb|r: "

local function IsSecret(v)
    return issecretvalue ~= nil and issecretvalue(v)
end

local function ReadableNumber(v)
    if v == nil or IsSecret(v) then return nil end
    return tonumber(v)
end

local function CombatLocked()
    return InCombatLockdown ~= nil and InCombatLockdown()
end

local function Print(msg)
    print(PREFIX .. tostring(msg))
end

local function UnpackColor(c)
    if not c then return 0, 0, 0, 1 end
    return c[1] or 0, c[2] or 0, c[3] or 0, c[4] or 1
end

local WHITE = "Interface\\Buttons\\WHITE8X8"
local sphere, healthBar, healthMask, pctText, BuildError, didInit
local RestorePosition, RefreshVitals, RefreshSlots, ApplyScale, SavePosition
local SpawnSlot, SpawnAllSlots, SetSlot, slotsDirty
local slotButtons = {}
local slotSerial = {}
local manaSegs = {}
local manaCurves = {}
local lastManaToken
local manaCurveWarned = false
local testUntil = 0
local testHealth, testPower = 0.40, 0.25
local elapsedAcc = 0

----------------------------------------------------------------------
-- Saved variables
----------------------------------------------------------------------

local function EnsureDB()
    if type(VitalOrbDB) ~= "table" then VitalOrbDB = {} end
    if VitalOrbDB.locked == nil then VitalOrbDB.locked = false end
    if type(VitalOrbDB.slots) ~= "table" then VitalOrbDB.slots = {} end
    local scale = ReadableNumber(VitalOrbDB.scale)
    if not scale then scale = 1 end
    if scale < 0.6 then scale = 0.6 end
    if scale > 2.0 then scale = 2.0 end
    VitalOrbDB.scale = scale
    return VitalOrbDB
end

local function SlotData(index)
    local db = EnsureDB()
    local data = db.slots[index]
    if type(data) ~= "table" or not data.kind then return nil end
    return data
end

----------------------------------------------------------------------
-- Circle art (MaskTexture objects; SetMask(path) is ignored here)
----------------------------------------------------------------------

local function MaskedDisc(parent, layer, inset, color, sub)
    local tex = parent:CreateTexture(nil, layer, nil, sub)
    tex:SetPoint("TOPLEFT", parent, "TOPLEFT", inset, -inset)
    tex:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -inset, inset)
    local mask = parent:CreateMaskTexture()
    mask:SetAllPoints(tex)
    mask:SetTexture(CIRCLE_MASK, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
    tex:AddMaskTexture(mask)
    if color then tex:SetColorTexture(UnpackColor(color)) end
    return tex
end

local function MakeBorderedCircle(parent, opts)
    opts = opts or {}
    local thickness = opts.thickness or BORDER_THICKNESS
    MaskedDisc(parent, "BACKGROUND", 0, opts.border or BORDER_COLOR)
    local fill = MaskedDisc(parent, "ARTWORK", thickness, opts.fill)
    return fill
end

-- Circular hover/press (square SetHighlightTexture looks wrong on these).
local function AttachClickFeel(b)
    if not b or b._clickFeel then return end
    b._clickFeel = true
    local function Glow(alpha)
        local tex = b:CreateTexture(nil, "OVERLAY", nil, 7)
        tex:SetPoint("TOPLEFT", 1, -1)
        tex:SetPoint("BOTTOMRIGHT", -1, 1)
        local mask = b:CreateMaskTexture()
        mask:SetAllPoints(tex)
        mask:SetTexture(CIRCLE_MASK, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
        tex:AddMaskTexture(mask)
        tex:SetColorTexture(1, 1, 1, alpha)
        if tex.SetBlendMode then tex:SetBlendMode("ADD") end
        tex:Hide()
        return tex
    end
    local hover, pushed = Glow(0.28), Glow(0.55)
    b:HookScript("OnEnter", function() hover:Show() end)
    b:HookScript("OnLeave", function() hover:Hide(); pushed:Hide() end)
    b:HookScript("OnMouseDown", function() pushed:Show() end)
    b:HookScript("OnMouseUp", function() pushed:Hide() end)
end

----------------------------------------------------------------------
-- Power / health
--
-- Forever UnitHealth / UnitPower are secret. Comparing, dividing, or
-- tostring'ing them is ADDON_ACTION_BLOCKED (pcall does not catch it).
-- Hand the raw values to StatusBar:SetMinMaxValues / SetValue, and read
-- percents through UnitHealthPercent / UnitPowerPercent + ScaleTo100
-- (EUI's declassifier). SetFormattedText may take a secret percent;
-- Lua arithmetic on one may not.
----------------------------------------------------------------------

local function PowerColor(token)
    if type(token) == "string" and POWER_COLORS[token] then
        return POWER_COLORS[token]
    end
    return MANA_COLOR
end

local function ScaleTo100()
    if CurveConstants and CurveConstants.ScaleTo100 then
        return CurveConstants.ScaleTo100
    end
    return nil
end

-- Plain 0-100, or nil. Never returns a secret: secrets cannot drive the
-- segment ring (Hide/Show is a Lua branch).
local function PlainPercent(v)
    return ReadableNumber(v)
end

local function PlayerPowerToken()
    local pnum, ptoken = UnitPowerType("player")
    local token = "MANA"
    if not IsSecret(ptoken) and type(ptoken) == "string" then
        token = ptoken
    end
    return pnum, token
end

----------------------------------------------------------------------
-- Cursor payload (spell / item / macro)
----------------------------------------------------------------------

local function SpellNameAndIcon(spellID, fallbackName)
    local name, icon = fallbackName, nil
    if spellID and C_Spell and C_Spell.GetSpellInfo then
        local info = C_Spell.GetSpellInfo(spellID)
        if type(info) == "table" then
            if info.name and not IsSecret(info.name) then name = info.name end
            if info.iconID and not IsSecret(info.iconID) then icon = info.iconID end
            if info.spellID and ReadableNumber(info.spellID) then spellID = info.spellID end
        elseif type(info) == "string" and not IsSecret(info) then
            name = info
        end
    end
    if (not name or not icon) and spellID and GetSpellInfo then
        local n, _, ic = GetSpellInfo(spellID)
        if n and not IsSecret(n) then name = name or n end
        if ic and not IsSecret(ic) then icon = icon or ic end
    end
    if not icon and name and C_Spell and C_Spell.GetSpellTexture then
        local tex = C_Spell.GetSpellTexture(name)
        if tex and not IsSecret(tex) then icon = tex end
    end
    return spellID, name, icon
end

local function ItemNameAndIcon(itemID, link)
    local name, icon
    if itemID and C_Item then
        if C_Item.GetItemNameByID then
            local n = C_Item.GetItemNameByID(itemID)
            if n and not IsSecret(n) then name = n end
        end
        if C_Item.GetItemIconByID then
            local ic = C_Item.GetItemIconByID(itemID)
            if ic and not IsSecret(ic) then icon = ic end
        end
    end
    if (not name or not icon) and GetItemInfo then
        local n, _, _, _, _, _, _, _, _, ic = GetItemInfo(itemID or link)
        if n and not IsSecret(n) then name = name or n end
        if ic and not IsSecret(ic) then icon = icon or ic end
    end
    if not name and type(link) == "string" then
        name = link:match("%[(.-)%]")
    end
    return name, icon
end

local function CursorPayload()
    if not GetCursorInfo then return nil end
    local ctype, a, b, c = GetCursorInfo()
    if not ctype or IsSecret(ctype) then return nil end
    if ctype == "spell" then
        local spellID = ReadableNumber(c) or ReadableNumber(a)
        if not spellID then return nil end
        spellID, a, b = SpellNameAndIcon(spellID)
        if not a then return nil end
        return { kind = "spell", id = spellID, name = a, icon = b }
    end
    if ctype == "item" or ctype == "merchant" then
        if ctype == "merchant" then
            Print("buy it first, then drop it from your bags.")
            return nil
        end
        local itemID = ReadableNumber(a)
        if not itemID then return nil end
        local name, icon = ItemNameAndIcon(itemID, b)
        return { kind = "item", id = itemID, name = name, icon = icon }
    end
    if ctype == "macro" then
        local idx = ReadableNumber(a)
        if not idx or not GetMacroInfo then return nil end
        local name, icon, body = GetMacroInfo(idx)
        if not name or IsSecret(name) then return nil end
        if body and IsSecret(body) then body = nil end
        if icon and IsSecret(icon) then icon = nil end
        return { kind = "macro", id = idx, name = name, body = body, icon = icon }
    end
    return nil
end

local function PickupPayload(data)
    if not data then return false end
    if data.kind == "spell" and data.id then
        if C_Spell and C_Spell.PickupSpell then
            local ok = pcall(C_Spell.PickupSpell, data.id)
            if ok and GetCursorInfo() then return true end
        end
        if PickupSpell then
            local ok = pcall(PickupSpell, data.id)
            if ok and GetCursorInfo() then return true end
        end
    elseif data.kind == "item" and data.id then
        if PickupItem then
            local ok = pcall(PickupItem, data.id)
            if ok and GetCursorInfo() then return true end
            ok = pcall(PickupItem, "item:" .. tostring(data.id))
            if ok and GetCursorInfo() then return true end
        end
    elseif data.kind == "macro" and data.name and PickupMacro then
        local ok = pcall(PickupMacro, data.name)
        if ok and GetCursorInfo() then return true end
        if data.id then
            ok = pcall(PickupMacro, data.id)
            if ok and GetCursorInfo() then return true end
        end
    end
    return false
end

local function SlotMacro(data)
    if not data or not data.kind then return "" end
    -- [nomod:alt] so Alt-click can clear the slot without also firing the action.
    if data.kind == "spell" and type(data.name) == "string" and data.name ~= "" then
        return "/cast [nomod:alt] " .. data.name
    end
    if data.kind == "item" and data.id then
        return "/use [nomod:alt] item:" .. tostring(data.id)
    end
    if data.kind == "macro" then
        if type(data.body) == "string" and data.body ~= "" then
            return data.body
        end
    end
    return ""
end

----------------------------------------------------------------------
-- Slot buttons (recreated when the drop changes, out of combat)
----------------------------------------------------------------------

local function PaintSlot(b)
    if not (b and b.icon) then return end
    local data = SlotData(b.index)
    if not data then
        b.icon:SetTexture(nil)
        b.icon:SetColorTexture(UnpackColor(EMPTY_SLOT))
        if b.countText then b.countText:SetText("") end
        if b.cd then b.cd:Hide() end
        return
    end
    local icon = data.icon
    if data.kind == "spell" then
        local id, name, ic = SpellNameAndIcon(data.id, data.name)
        if ic then icon = ic end
        if name then data.name = name end
        if id then data.id = id end
    elseif data.kind == "item" then
        local name, ic = ItemNameAndIcon(data.id)
        if ic then icon = ic end
        if name then data.name = name end
    end
    if icon then
        b.icon:SetTexture(icon)
    else
        b.icon:SetColorTexture(UnpackColor(EMPTY_SLOT))
    end
end

local function SlotCooldown(data)
    if not data then return nil, nil end
    if data.kind == "spell" and data.id then
        if C_Spell and C_Spell.GetSpellCooldown then
            local info, d2 = C_Spell.GetSpellCooldown(data.id)
            if type(info) == "table" then
                return ReadableNumber(info.startTime), ReadableNumber(info.duration)
            end
            return ReadableNumber(info), ReadableNumber(d2)
        end
        if GetSpellCooldown then
            local start, duration = GetSpellCooldown(data.id)
            return ReadableNumber(start), ReadableNumber(duration)
        end
    elseif data.kind == "item" and data.id then
        if C_Container and C_Container.GetItemCooldown then
            local start, duration = C_Container.GetItemCooldown(data.id)
            return ReadableNumber(start), ReadableNumber(duration)
        end
        if GetItemCooldown then
            local start, duration = GetItemCooldown(data.id)
            return ReadableNumber(start), ReadableNumber(duration)
        end
    end
    return nil, nil
end

local function SlotUsable(data)
    if not data then return false, nil end
    if data.kind == "item" and data.id then
        local n = 0
        if C_Item and C_Item.GetItemCount then
            n = ReadableNumber(C_Item.GetItemCount(data.id)) or 0
        elseif GetItemCount then
            n = ReadableNumber(GetItemCount(data.id)) or 0
        end
        local usable = n > 0
        if usable and C_Item and C_Item.IsUsableItem then
            local u = C_Item.IsUsableItem(data.id)
            if u == false then usable = false end
        elseif usable and IsUsableItem then
            local u = IsUsableItem(data.id)
            if u == false then usable = false end
        end
        return usable, n
    end
    if data.kind == "spell" then
        local usable = true
        local key = data.id or data.name
        if C_Spell and C_Spell.IsSpellUsable and key then
            local u = C_Spell.IsSpellUsable(key)
            if u == false then usable = false end
        elseif IsUsableSpell and key then
            local u = IsUsableSpell(key)
            if u == false then usable = false end
        end
        return usable, nil
    end
    return true, nil
end

local function UpdateSlotState(b)
    if not b then return end
    local data = SlotData(b.index)
    PaintSlot(b)
    if not data then
        if b.icon and b.icon.SetDesaturated then b.icon:SetDesaturated(false) end
        return
    end
    local usable, count = SlotUsable(data)
    if b.countText then
        if count and count > 0 then
            b.countText:SetText(tostring(count))
        else
            b.countText:SetText("")
        end
    end
    if b.icon and b.icon.SetDesaturated then
        b.icon:SetDesaturated(not usable)
    end
    local start, duration = SlotCooldown(data)
    if b.cd then
        if start and duration and duration > 1.4 then
            b.cd:SetCooldown(start, duration)
            b.cd:Show()
        else
            b.cd:Hide()
        end
    end
end

RefreshSlots = function()
    for i = 1, NUM_SLOTS do
        UpdateSlotState(slotButtons[i])
    end
end

local function SlotTooltip(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    local data = SlotData(self.index)
    if not data then
        GameTooltip:SetText("Empty slot")
        GameTooltip:AddLine("Drop a spell, consumable, or macro here.", 1, 1, 1)
        GameTooltip:AddLine("Drag off or Alt-click to clear.", 0.6, 0.6, 0.6)
        GameTooltip:Show()
        return
    end
    local shown = false
    if data.kind == "spell" and data.id then
        shown = pcall(GameTooltip.SetSpellByID, GameTooltip, data.id)
    elseif data.kind == "item" and data.id then
        shown = pcall(GameTooltip.SetItemByID, GameTooltip, data.id)
    end
    if not shown then
        GameTooltip:SetText(data.name or data.kind)
        if data.kind == "macro" then
            GameTooltip:AddLine("Macro", 0.7, 0.7, 0.7)
        end
    end
    GameTooltip:Show()
end

local function PlaceOnSlot(index)
    local payload = CursorPayload()
    if not payload then return end
    if CombatLocked() then
        EnsureDB().slots[index] = payload
        slotsDirty = true
        ClearCursor()
        Print("queued that drop until you leave combat.")
        return
    end
    ClearCursor()
    SetSlot(index, payload)
end

SetSlot = function(index, data)
    local db = EnsureDB()
    db.slots[index] = data
    if CombatLocked() then
        slotsDirty = true
        return
    end
    SpawnSlot(index)
end

SpawnSlot = function(index)
    if CombatLocked() then
        slotsDirty = true
        return
    end
    if not sphere then return end
    local old = slotButtons[index]
    if old then
        old:Hide()
        old:EnableMouse(false)
        old:SetParent(nil)
        old:ClearAllPoints()
        slotButtons[index] = nil
    end
    slotSerial[index] = (slotSerial[index] or 0) + 1
    local fname = "VitalOrbSlot" .. tostring(index) .. "n" .. tostring(slotSerial[index])
    local b = CreateFrame("Button", fname, sphere, "SecureActionButtonTemplate")
    b:SetSize(BUTTON_SIZE, BUTTON_SIZE)
    local angle = math.rad(270 + (index - 1) * (360 / NUM_SLOTS))
    b:SetPoint("CENTER", sphere, "CENTER", math.cos(angle) * ORBIT_RADIUS, math.sin(angle) * ORBIT_RADIUS)
    b:SetFrameLevel(sphere:GetFrameLevel() + 2)
    b:RegisterForClicks("AnyUp", "AnyDown")
    b:RegisterForDrag("LeftButton")
    b.index = index

    local data = SlotData(index)
    b:SetAttribute("type", "macro")
    b:SetAttribute("macrotext", SlotMacro(data))

    local fill = MakeBorderedCircle(b)
    b.icon = fill
    if data and (data.icon or data.name or data.id) then
        PaintSlot(b)
    else
        fill:SetColorTexture(UnpackColor(EMPTY_SLOT))
    end

    local cd = CreateFrame("Cooldown", nil, b, "CooldownFrameTemplate")
    cd:SetAllPoints(b)
    cd:SetDrawEdge(false)
    if cd.SetHideCountdownNumbers then pcall(cd.SetHideCountdownNumbers, cd, true) end
    if cd.SetUseCircularEdge then pcall(cd.SetUseCircularEdge, cd, true) end
    cd:Hide()
    b.cd = cd

    local count = b:CreateFontString(nil, "OVERLAY", "NumberFontNormalSmall")
    count:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", -2, 2)
    count:SetTextColor(1, 1, 1, 1)
    count:SetText("")
    b.countText = count

    b:SetScript("OnEnter", SlotTooltip)
    b:SetScript("OnLeave", GameTooltip_Hide)
    b:SetScript("OnReceiveDrag", function(self)
        PlaceOnSlot(self.index)
    end)
    b:SetScript("OnMouseUp", function(self, button)
        if GetCursorInfo() then
            PlaceOnSlot(self.index)
            return
        end
        if button == "LeftButton" and IsAltKeyDown and IsAltKeyDown() then
            if CombatLocked() then
                Print("can't clear a slot in combat.")
                return
            end
            SetSlot(self.index, nil)
        end
    end)
    b:SetScript("OnDragStart", function(self)
        if CombatLocked() then
            Print("can't rearrange slots in combat.")
            return
        end
        local held = SlotData(self.index)
        if not held then return end
        if not PickupPayload(held) then
            Print("could not pick that up.")
            return
        end
        SetSlot(self.index, nil)
    end)

    AttachClickFeel(b)
    slotButtons[index] = b
    UpdateSlotState(b)
end

SpawnAllSlots = function()
    if CombatLocked() then
        slotsDirty = true
        return
    end
    for i = 1, NUM_SLOTS do
        SpawnSlot(i)
    end
    slotsDirty = false
end

----------------------------------------------------------------------
-- Health fill + mana ring
----------------------------------------------------------------------

local function MaskHealthBar()
    if not (healthBar and healthMask) then return end
    local tex = healthBar:GetStatusBarTexture()
    if tex and tex.AddMaskTexture then
        tex:AddMaskTexture(healthMask)
    end
end

-- pct is a PLAIN 0-1. Secrets never come here.
local function SetHealthBarPlain(cur, maxv)
    if not healthBar then return end
    healthBar:SetMinMaxValues(0, maxv)
    healthBar:SetValue(cur)
    MaskHealthBar()
end

-- Pass UnitHealth / UnitHealthMax straight through. Do not inspect them.
local function SetHealthBarSecretSafe()
    if not healthBar then return end
    local dead = UnitIsDead and UnitIsDead("player")
    if type(dead) == "boolean" and dead then
        healthBar:SetMinMaxValues(0, 1)
        healthBar:SetValue(0)
        MaskHealthBar()
        return
    end
    healthBar:SetMinMaxValues(0, UnitHealthMax("player"))
    healthBar:SetValue(UnitHealth("player"))
    MaskHealthBar()
end

local function SetHealthPercentText()
    if not pctText then return end
    local dead = UnitIsDead and UnitIsDead("player")
    if type(dead) == "boolean" and dead then
        pctText:SetText("0%")
        return
    end
    if not UnitHealthPercent then
        pctText:SetText("?")
        return
    end
    local curve = ScaleTo100()
    local pct
    if curve then
        pct = UnitHealthPercent("player", true, curve)
    else
        pct = UnitHealthPercent("player", true)
    end
    -- issecretvalue BEFORE any ==/truthiness: comparing a secret is blocked.
    -- SetFormattedText renders a secret engine-side (EUI / ThreatBar).
    if IsSecret(pct) then
        pctText:SetFormattedText("%d%%", pct)
        return
    end
    if pct == nil then
        pctText:SetText("--")
        return
    end
    pctText:SetFormattedText("%d%%", pct)
end

-- Visible when power fraction > T. Evaluated ENGINE-side by UnitPowerPercent
-- so the result can be handed to SetAlpha without Lua ever reading it.
local function MakeManaCurve(i)
    if not (C_CurveUtil and C_CurveUtil.CreateCurve and Enum and Enum.LuaCurveType) then
        return nil
    end
    local T = (MANA_SEGS - i) / MANA_SEGS
    local T2 = (MANA_SEGS - i + 1) / MANA_SEGS
    if T2 > 1 then T2 = 1 end
    local c = C_CurveUtil.CreateCurve()
    local linear = Enum.LuaCurveType.Linear
    if not IsSecret(linear) then
        c:SetType(linear)
    end
    if T <= 0 then
        c:AddPoint(0, 0)
        c:AddPoint(1 / MANA_SEGS, 1)
        c:AddPoint(1, 1)
    else
        c:AddPoint(0, 0)
        c:AddPoint(T, 0)
        c:AddPoint(T2, 1)
        c:AddPoint(1, 1)
    end
    return c
end

local function EnsureManaSegs()
    if not sphere then return end
    if manaSegs[1] then
        if not manaCurves[1] then
            for i = 1, MANA_SEGS do
                manaCurves[i] = MakeManaCurve(i)
            end
        end
        return
    end
    local r = (SPHERE_SIZE / 2) - SPHERE_OUTER_THICKNESS - (SPHERE_RING_THICKNESS / 2)
    -- Overlap so a full ring looks solid instead of dashed.
    local width = math.max(3, (2 * math.pi * r / MANA_SEGS) * 1.12)
    for i = 1, MANA_SEGS do
        local tex = sphere:CreateTexture(nil, "ARTWORK", nil, 1)
        tex:SetColorTexture(UnpackColor(MANA_COLOR))
        -- i=1 sits at 3 o'clock (right). Increasing i is counterclockwise,
        -- so emptying from the right goes left across the top.
        local a = (i - 0.5) * (2 * math.pi / MANA_SEGS)
        tex:ClearAllPoints()
        tex:SetPoint("CENTER", sphere, "CENTER", math.cos(a) * r, math.sin(a) * r)
        tex:SetSize(width, SPHERE_RING_THICKNESS)
        if tex.SetRotation then
            pcall(tex.SetRotation, tex, a + math.pi / 2)
        end
        tex:SetAlpha(0)
        tex:Show()
        manaSegs[i] = tex
        manaCurves[i] = MakeManaCurve(i)
    end
end

local function RecolorMana(color)
    for i = 1, MANA_SEGS do
        local tex = manaSegs[i]
        if tex then tex:SetColorTexture(UnpackColor(color)) end
    end
end

-- Plain 0-1 only (/vo test). Never call this with a secret.
local function SetManaRingPlain(pct, token, color)
    EnsureManaSegs()
    if token ~= lastManaToken then
        lastManaToken = token
        RecolorMana(color or PowerColor(token))
    end
    if not pct or pct < 0 then pct = 0 end
    if pct > 1 then pct = 1 end
    for i = 1, MANA_SEGS do
        local tex = manaSegs[i]
        if tex then
            local T = (MANA_SEGS - i) / MANA_SEGS
            if pct > T then tex:SetAlpha(1) else tex:SetAlpha(0) end
        end
    end
end

-- Secret-safe: each slice's alpha is UnitPowerPercent(..., curve). Same
-- pattern EUI uses for "show when missing" (hand the result to SetAlpha,
-- never compare it). ScaleTo100 does not declassify power on this client.
local function PaintManaRing()
    EnsureManaSegs()
    local pnum, token = PlayerPowerToken()
    if token ~= lastManaToken then
        lastManaToken = token
        RecolorMana(PowerColor(token))
    end
    if not UnitPowerPercent then
        if not manaCurveWarned then
            manaCurveWarned = true
            Print("UnitPowerPercent missing; mana ring cannot paint.")
        end
        return
    end
    if not manaCurves[1] then
        if not manaCurveWarned then
            manaCurveWarned = true
            Print("C_CurveUtil curves missing; mana ring cannot paint.")
        end
        return
    end
    for i = 1, MANA_SEGS do
        local tex, curve = manaSegs[i], manaCurves[i]
        if tex and curve then
            -- 3rd arg false: predicted heals off, 4th is the alpha curve (EUI MissingPaint).
            tex:SetAlpha(UnitPowerPercent("player", pnum, false, curve))
        end
    end
end

RefreshVitals = function()
    if not sphere then return end
    if GetTime and testUntil > GetTime() then
        SetHealthBarPlain(testHealth * 100, 100)
        if pctText then pctText:SetFormattedText("%d%%", testHealth * 100) end
        SetManaRingPlain(testPower, "MANA", MANA_COLOR)
        return
    end

    SetHealthBarSecretSafe()
    SetHealthPercentText()
    PaintManaRing()
end

----------------------------------------------------------------------
-- Frames
----------------------------------------------------------------------

local function BuildFrames()
    sphere = CreateFrame("Button", "VitalOrbSphere", UIParent)
    sphere:SetSize(SPHERE_SIZE, SPHERE_SIZE)
    sphere:SetFrameStrata("MEDIUM")
    sphere:SetMovable(true)
    sphere:EnableMouse(true)
    sphere:RegisterForDrag("LeftButton")

    MaskedDisc(sphere, "BACKGROUND", 0, SPHERE_FILL)
    MaskedDisc(sphere, "ARTWORK", SPHERE_OUTER_THICKNESS + SPHERE_RING_THICKNESS, SPHERE_FILL, 0)

    local inset = SPHERE_OUTER_THICKNESS + SPHERE_RING_THICKNESS
    healthMask = sphere:CreateMaskTexture()
    healthMask:SetPoint("TOPLEFT", sphere, "TOPLEFT", inset, -inset)
    healthMask:SetPoint("BOTTOMRIGHT", sphere, "BOTTOMRIGHT", -inset, inset)
    healthMask:SetTexture(CIRCLE_MASK, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")

    -- Vertical StatusBar fills from the bottom. Secrets go to SetValue;
    -- the circular mask clips the bar to the inner disc.
    healthBar = CreateFrame("StatusBar", "VitalOrbHealth", sphere)
    healthBar:SetPoint("TOPLEFT", sphere, "TOPLEFT", inset, -inset)
    healthBar:SetPoint("BOTTOMRIGHT", sphere, "BOTTOMRIGHT", -inset, inset)
    healthBar:SetFrameLevel(sphere:GetFrameLevel() + 1)
    healthBar:EnableMouse(false)
    healthBar:SetOrientation("VERTICAL")
    healthBar:SetStatusBarTexture(WHITE)
    healthBar:SetStatusBarColor(UnpackColor(HEALTH_COLOR))
    healthBar:SetMinMaxValues(0, 1)
    healthBar:SetValue(0)
    MaskHealthBar()

    -- Sit above the StatusBar (child framelevel would otherwise cover this).
    local overlay = CreateFrame("Frame", nil, sphere)
    overlay:SetAllPoints(sphere)
    overlay:SetFrameLevel(healthBar:GetFrameLevel() + 2)
    overlay:EnableMouse(false)

    pctText = overlay:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    pctText:SetPoint("CENTER", sphere, "CENTER", 0, 0)
    pctText:SetTextColor(1, 1, 1, 1)
    local fontPath, fontSize = pctText:GetFont()
    if fontPath then
        pctText:SetFont(fontPath, 13, "OUTLINE")
    end
    pctText:SetText("--")
    sphere.pctText = pctText

    EnsureManaSegs()

    sphere:SetScript("OnDragStart", function(self)
        if EnsureDB().locked then return end
        self:StartMoving()
    end)
    sphere:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        if SavePosition then SavePosition() end
    end)
    sphere:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("VitalOrb")
        GameTooltip:AddLine("Red fill is health (drains from the top).", 1, 0.3, 0.3)
        GameTooltip:AddLine("Outer ring is mana (right to left).", 0.4, 0.7, 1)
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Drag to move. /vo lock toggles the anchor.", 0.6, 0.6, 0.6)
        GameTooltip:Show()
    end)
    sphere:SetScript("OnLeave", GameTooltip_Hide)
end

-- After a drag, Blizzard writes a real GetPoint. Save that and put it back.
-- Do not convert through GetCenter / UI scale — that is what walked the orb.
SavePosition = function()
    if not sphere then return end
    local point, _, relativePoint, x, y = sphere:GetPoint(1)
    x, y = ReadableNumber(x), ReadableNumber(y)
    if type(point) ~= "string" or x == nil or y == nil then return end
    if type(relativePoint) ~= "string" then relativePoint = point end
    local db = EnsureDB()
    db.point = point
    db.relPoint = relativePoint
    db.x = x
    db.y = y
    db.posKind = "point"
end

ApplyScale = function()
    if not sphere then return end
    local db = EnsureDB()
    sphere:SetScale(db.scale or 1)
end

RestorePosition = function()
    if not sphere then return end
    local db = EnsureDB()
    ApplyScale()
    sphere:ClearAllPoints()
    if db.posKind == "point" and type(db.point) == "string" then
        local x, y = ReadableNumber(db.x), ReadableNumber(db.y)
        if x ~= nil and y ~= nil then
            sphere:SetPoint(db.point, UIParent, db.relPoint or db.point, x, y)
            return
        end
    end
    -- Right of center so it does not sit on top of ShardOrb's default.
    sphere:SetPoint("CENTER", UIParent, "CENTER", 120, -150)
end

----------------------------------------------------------------------
-- Slash — registered before anything risky
----------------------------------------------------------------------

SLASH_VITALORB1 = "/vitalorb"
SLASH_VITALORB2 = "/vo"
SlashCmdList["VITALORB"] = function(msg)
    msg = (msg or ""):lower()
    msg = msg:match("^%s*(.-)%s*$") or ""
    local db = EnsureDB()
    local cmd, rest = msg:match("^(%S+)%s*(.-)$")
    cmd = cmd or msg
    if cmd == "lock" or cmd == "unlock" then
        db.locked = not db.locked
        if db.locked then
            Print("locked.")
        else
            Print("unlocked, drag it where you like.")
        end
    elseif cmd == "reset" then
        db.x, db.y = nil, nil
        db.point, db.relPoint, db.posKind = nil, nil, nil
        db.scale = 1
        if RestorePosition then RestorePosition() end
        Print("position and scale reset.")
    elseif cmd == "scale" then
        local n = tonumber(rest)
        if not n then
            Print("scale is " .. tostring(db.scale) .. " — try /vo scale 1.2")
            return
        end
        if n < 0.6 then n = 0.6 end
        if n > 2.0 then n = 2.0 end
        db.scale = n
        if ApplyScale then ApplyScale() end
        Print("scale " .. string.format("%.2f", n))
    elseif cmd == "test" then
        if GetTime then testUntil = GetTime() + TEST_SECONDS end
        if RefreshVitals then RefreshVitals() end
        Print("showing 40% health / 25% mana for a few seconds.")
    elseif cmd == "clear" then
        if CombatLocked() then
            Print("can't clear slots in combat.")
            return
        end
        db.slots = {}
        if SpawnAllSlots then SpawnAllSlots() end
        Print("orbit slots emptied.")
    elseif cmd == "status" then
        print("VitalOrb status:")
        print("  build error: " .. tostring(BuildError))
        print("  sphere built: " .. tostring(sphere ~= nil))
        if sphere then
            print("  shown: " .. tostring(sphere:IsShown()))
            print("  percent: " .. tostring(pctText and pctText:GetText()))
            print("  UnitHealthPercent: " .. tostring(UnitHealthPercent ~= nil))
            print("  UnitPowerPercent: " .. tostring(UnitPowerPercent ~= nil))
            print("  ScaleTo100: " .. tostring(CurveConstants ~= nil and CurveConstants.ScaleTo100 ~= nil))
            print("  health secret: " .. tostring(issecretvalue ~= nil and issecretvalue(UnitHealth("player"))))
            print("  power secret: " .. tostring(issecretvalue ~= nil and issecretvalue(UnitPower("player"))))
        end
        print("  locked: " .. tostring(db.locked) .. " scale=" .. tostring(db.scale))
        for i = 1, NUM_SLOTS do
            local s = SlotData(i)
            if s then
                print(string.format("  slot %d: %s %s id=%s", i, tostring(s.kind), tostring(s.name), tostring(s.id)))
            else
                print("  slot " .. i .. ": empty")
            end
        end
    else
        Print("/vo lock | reset | scale 1.2 | test | clear | status")
    end
end

----------------------------------------------------------------------
-- Init + events
----------------------------------------------------------------------

local function Init()
    if sphere == nil then return end
    EnsureDB()
    RestorePosition()
    sphere:Show()
    if not slotButtons[1] then
        SpawnAllSlots()
    end
    pcall(RefreshVitals)
    pcall(RefreshSlots)
end

local EVENTS = {
    "ADDON_LOADED",
    "PLAYER_LOGIN",
    "PLAYER_ENTERING_WORLD",
    "PLAYER_REGEN_ENABLED",
    "UNIT_HEALTH",
    "UNIT_HEALTH_FREQUENT",
    "UNIT_MAXHEALTH",
    "UNIT_POWER_UPDATE",
    "UNIT_MAXPOWER",
    "UNIT_DISPLAYPOWER",
    "SPELL_UPDATE_COOLDOWN",
    "SPELL_UPDATE_USABLE",
    "BAG_UPDATE",
    "BAG_UPDATE_DELAYED",
    "PLAYER_LOGOUT",
    "PLAYER_DEAD",
    "PLAYER_ALIVE",
    "PLAYER_UNGHOST",
}

local okBuild, errBuild = pcall(BuildFrames)
if not okBuild then
    BuildError = errBuild
    print("|cffff4040VitalOrb: failed to build frames:|r " .. tostring(errBuild))
end

local driver = CreateFrame("Frame")
for i = 1, #EVENTS do
    pcall(driver.RegisterEvent, driver, EVENTS[i])
end

local eventErrorPrinted = false
driver:SetScript("OnEvent", function(self, event, arg1)
    if event == "ADDON_LOADED" then
        if arg1 ~= ADDON then return end
        EnsureDB()
        return
    end
    if event == "PLAYER_LOGIN" or event == "PLAYER_ENTERING_WORLD" then
        for i = 1, #EVENTS do
            pcall(self.RegisterEvent, self, EVENTS[i])
        end
        if not didInit then
            didInit = true
            local ok, err = pcall(Init)
            if not ok and not eventErrorPrinted then
                eventErrorPrinted = true
                print("|cffff4040VitalOrb: init error:|r " .. tostring(err))
            end
            return
        end
    end
    if event == "PLAYER_LOGOUT" then
        pcall(SavePosition)
        return
    end
    if event == "PLAYER_REGEN_ENABLED" and slotsDirty then
        pcall(SpawnAllSlots)
    end
    local unitEvents = event == "UNIT_HEALTH" or event == "UNIT_HEALTH_FREQUENT" or event == "UNIT_MAXHEALTH"
        or event == "UNIT_POWER_UPDATE" or event == "UNIT_MAXPOWER"
        or event == "UNIT_DISPLAYPOWER"
    if unitEvents and arg1 ~= "player" then return end
    local ok, err = pcall(function()
        if event == "SPELL_UPDATE_COOLDOWN" or event == "SPELL_UPDATE_USABLE"
            or event == "BAG_UPDATE" or event == "BAG_UPDATE_DELAYED" then
            RefreshSlots()
        else
            RefreshVitals()
            if event == "PLAYER_ENTERING_WORLD" then
                RefreshSlots()
            end
        end
    end)
    if not ok and not eventErrorPrinted then
        eventErrorPrinted = true
        print("|cffff4040VitalOrb: event (" .. tostring(event) .. ") error:|r " .. tostring(err))
    end
end)

driver:SetScript("OnUpdate", function(self, elapsed)
    elapsedAcc = elapsedAcc + (elapsed or 0)
    if elapsedAcc < TICK then return end
    elapsedAcc = 0
    pcall(RefreshVitals)
    if testUntil > 0 and GetTime and GetTime() > testUntil then
        testUntil = 0
        pcall(RefreshVitals)
    end
end)
