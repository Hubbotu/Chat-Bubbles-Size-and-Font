local ADDON, ns = ...
local UI = ns.UI
local C = UI.C
local T = ns.T
local A = ns:NewModule("Avatars")

local DIR = "Interface\\AddOns\\" .. ADDON .. "\\avatars\\"
local MEDIA = "Interface\\AddOns\\" .. ADDON .. "\\media\\"
A.COUNT = 41

---------------------------------------------------------------------------
-- Who has which avatar (account-wide, so every character of yours sees the same picture
-- for the same person). One avatar belongs to one person only; "me" is you.
---------------------------------------------------------------------------
local function Store()
    ZamestoTVChatShared = ZamestoTVChatShared or {}
    local s = ZamestoTVChatShared
    s.avatars = s.avatars or {}          -- key -> avatar number
    return s.avatars
end

function A:Get(key)
    if not key then return nil end
    return Store()[key]
end

function A:Owner(id)
    for key, v in pairs(Store()) do
        if v == id then return key end
    end
end

-- id = nil releases the avatar. Returns false when somebody else already uses it.
function A:Set(key, id)
    local s = Store()
    if id == nil then s[key] = nil return true end
    local owner = self:Owner(id)
    if owner and owner ~= key then return false end
    s[key] = id
    return true
end

-- pictures chosen with an older version were kept per conversation: move them to the store
function A:Migrate()
    local db = ns.db.messenger
    if type(db.myAvatar) == "number" then
        self:Set("me", db.myAvatar)
        db.myAvatar = nil
    end
    for _, c in pairs(db.history) do
        if type(c.avatar) == "number" then
            self:Set(c.key, c.avatar)      -- refused when the picture is already taken: first one wins
            c.avatar = nil
        end
    end
end

---------------------------------------------------------------------------
-- Pictures
---------------------------------------------------------------------------
function A:Path(id)
    if type(id) == "number" and id >= 1 and id <= self.COUNT then
        return DIR .. string.format("avatar%02d", id)
    end
end

function A:Apply(tex, id)
    local path = self:Path(id)
    if not path then return false end
    tex:SetTexture(path)
    tex:SetTexCoord(0, 1, 0, 1)
    tex:SetVertexColor(1, 1, 1)
    return true
end

-- Default for Battle.net contacts: the Battle.net logo that the game client itself ships.
local BNET_ATLASES = { "Battlenet-ClientIcon-App", "Battlenet-ClientIcon-BSAp" }
function A:ApplyBattleNet(tex)
    tex:SetVertexColor(1, 1, 1)
    if C_Texture and C_Texture.GetAtlasInfo then
        for _, name in ipairs(BNET_ATLASES) do
            if C_Texture.GetAtlasInfo(name) then
                tex:SetAtlas(name)
                return true
            end
        end
    end
    tex:SetTexture("Interface\\FriendsFrame\\Battlenet-Portrait")
    tex:SetTexCoord(0, 1, 0, 1)
    return true
end

-- Default for people who write from the Blizzard mobile app
function A:ApplyMobile(tex)
    tex:SetTexture("Interface\\ChatFrame\\UI-ChatIcon-ArmoryChat")
    tex:SetTexCoord(0, 1, 0, 1)
    tex:SetVertexColor(1, 1, 1)
    return true
end

---------------------------------------------------------------------------
-- Picker: only avatars nobody else uses are offered
---------------------------------------------------------------------------
local COLS, CELL = 6, 64
local picker, catcher
local state = { key = nil, onDone = nil }

local function Fill()
    local ar, ag, ab = ns:GetAccent()
    local current = A:Get(state.key)
    local shown = 0
    for i, b in ipairs(picker.cells) do
        local owner = A:Owner(i)
        if owner and owner ~= state.key then
            b:Hide()
        else
            b:ClearAllPoints()
            b:SetPoint("TOPLEFT", picker.content, "TOPLEFT", 6 + (shown % COLS) * CELL, -6 - math.floor(shown / COLS) * CELL)
            b.ring:SetShown(current == i)
            b.ring:SetVertexColor(ar, ag, ab)
            b:Show()
            shown = shown + 1
        end
    end
    picker.content:SetHeight(math.max(1, math.ceil(shown / COLS) * CELL + 12))
    picker.scroll:SetVerticalScroll(0)
    picker.info:SetText(string.format(T("%d avatars available"), shown))
    picker.empty:SetShown(shown == 0)
end

local function Build()
    catcher = CreateFrame("Button", nil, UIParent)
    catcher:SetAllPoints(UIParent)
    catcher:SetFrameStrata("DIALOG")
    catcher:Hide()

    picker = CreateFrame("Frame", "ZamestoTVAvatarPicker", UIParent, "BackdropTemplate")
    picker:SetSize(COLS * CELL + 44, 440)
    picker:SetPoint("CENTER", 0, 20)
    picker:SetFrameStrata("FULLSCREEN_DIALOG")
    picker:SetClampedToScreen(true)
    picker:EnableMouse(true)
    UI.Flat(picker, C.bg, C.border)
    picker:Hide()
    tinsert(UISpecialFrames, "ZamestoTVAvatarPicker")
    catcher:SetScript("OnClick", function() picker:Hide() end)
    picker:SetScript("OnHide", function() catcher:Hide() end)

    picker.title = UI.Text(picker, 14)
    picker.title:SetPoint("TOPLEFT", 16, -14)
    picker.title:SetText(T("Choose an avatar"))
    ns:OnTheme(function() picker.title:SetTextColor(ns:GetAccent()) end)
    picker.info = UI.Text(picker, 11, C.muted)
    picker.info:SetPoint("TOPRIGHT", -16, -17)
    picker.info:SetJustifyH("RIGHT")

    picker.scroll = CreateFrame("ScrollFrame", nil, picker)
    picker.scroll:SetPoint("TOPLEFT", 10, -44)
    picker.scroll:SetPoint("BOTTOMRIGHT", -10, 56)
    picker.scroll:EnableMouseWheel(true)
    picker.scroll:SetScript("OnMouseWheel", function(self, d)
        self:SetVerticalScroll(math.max(0, math.min(self:GetVerticalScrollRange(), self:GetVerticalScroll() - d * 48)))
    end)
    picker.content = CreateFrame("Frame", nil, picker.scroll)
    picker.content:SetSize(COLS * CELL + 12, 1)
    picker.scroll:SetScrollChild(picker.content)

    picker.cells = {}
    for i = 1, A.COUNT do
        local b = CreateFrame("Button", nil, picker.content)
        b:SetSize(CELL - 8, CELL - 8)
        b.ring = b:CreateTexture(nil, "BACKGROUND")
        b.ring:SetTexture(MEDIA .. "circle")
        b.ring:SetPoint("TOPLEFT", -3, 3)
        b.ring:SetPoint("BOTTOMRIGHT", 3, -3)
        b.ring:Hide()
        b.tex = b:CreateTexture(nil, "ARTWORK")
        b.tex:SetAllPoints()
        A:Apply(b.tex, i)
        b.hl = b:CreateTexture(nil, "OVERLAY")
        b.hl:SetTexture(MEDIA .. "circle")
        b.hl:SetAllPoints()
        b.hl:SetVertexColor(1, 1, 1, 0.18)
        b.hl:Hide()
        b:SetScript("OnEnter", function(self) self.hl:Show() end)
        b:SetScript("OnLeave", function(self) self.hl:Hide() end)
        b:SetScript("OnClick", function()
            local key, fn = state.key, state.onDone
            if A:Set(key, i) then
                picker:Hide()
                if fn then fn() end
            else
                ns:Print(T("This avatar is already used by someone else."))
                Fill()
            end
        end)
        picker.cells[i] = b
    end

    picker.empty = UI.Text(picker, 12, C.muted)
    picker.empty:SetPoint("CENTER", 0, 0)
    picker.empty:SetText(T("Every avatar is in use. Release one first."))
    picker.empty:Hide()

    local none = UI.Button(picker, "Use the default icon", 170, 26, function()
        local key, fn = state.key, state.onDone
        A:Set(key, nil)
        picker:Hide()
        if fn then fn() end
    end)
    none:SetPoint("BOTTOMLEFT", 14, 14)
    local close = UI.Button(picker, "Close", 80, 26, function() picker:Hide() end)
    close:SetPoint("BOTTOMRIGHT", -14, 14)
end

-- key: "me" or the conversation key; onDone() runs after a choice was made
function A:Pick(key, onDone)
    if not picker then Build() end
    state.key, state.onDone = key, onDone
    catcher:Show()
    picker:Show()
    Fill()
end
