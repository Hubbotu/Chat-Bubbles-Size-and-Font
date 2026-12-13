local ADDON, ns = ...
local UI = ns.UI
local C = UI.C
local M = ns:NewModule("Messenger")
local issecret = ns.IsSecret
local T = ns.T
local MEDIA = "Interface\\AddOns\\" .. ADDON .. "\\media\\"
local CIRCLE = "Interface\\AddOns\\" .. ADDON .. "\\media\\circle"

local WHITE = "Interface\\Buttons\\WHITE8X8"
local CLASS_TEX = "Interface\\GLUES\\CHARACTERCREATE\\UI-CHARACTERCREATE-CLASSES"
local SIDE_W = 210
local ROW_H = 50
local MAX_SHOWN = 150 -- bubbles drawn per conversation

local frame
local state = { key = nil }
local notified = {}   -- conversations that already produced a chat notice
local lastSound = 0

local function DB() return ns.db.messenger end

local function Short(name) return Ambiguate(name, "none") or name end

local function Plain(s)
    s = s:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    s = s:gsub("|H.-|h(.-)|h", "%1"):gsub("|T.-|t", ""):gsub("|A.-|a", "")
    return (s:gsub("||", "|"))
end

local function ChatLocked()
    local ci = C_ChatInfo
    if ci and ci.InChatMessagingLockdown then
        local ok, locked = pcall(ci.InChatMessagingLockdown)
        return ok and locked and true or false
    end
    return false
end

local function Contrast(r, g, b)
    if (0.299 * r + 0.587 * g + 0.114 * b) > 0.62 then return 0.08, 0.08, 0.10 end
    return 1, 1, 1
end

local refreshBar = ns.Debounce(function()
    if ns.Bar and ns.Bar.frame then ns.Bar:Refresh() end
end, 0.3)

---------------------------------------------------------------------------
-- Class / faction helpers
---------------------------------------------------------------------------
local classByLocalized
local function ClassFile(localized)
    if not classByLocalized then
        classByLocalized = {}
        for _, tbl in ipairs({ _G.LOCALIZED_CLASS_NAMES_MALE or {}, _G.LOCALIZED_CLASS_NAMES_FEMALE or {} }) do
            for file, name in pairs(tbl) do classByLocalized[name] = file end
        end
    end
    return classByLocalized[localized]
end

local function NormFaction(f)
    if f == "Alliance" or f == _G.FACTION_ALLIANCE then return "Alliance" end
    if f == "Horde" or f == _G.FACTION_HORDE then return "Horde" end
end

local function PlainName(s)
    return type(s) == "string" and not issecret(s) and s ~= "" and not s:find("|K", 1, true)
end

---------------------------------------------------------------------------
-- Conversations (stored per character in ns.db.messenger.history)
---------------------------------------------------------------------------
-- Battle.net conversations belong to the account, not to a character: they live in
-- an account-wide saved variable and are attached to whichever character is playing.
local function SharedBN()
    ZamestoTVChatShared = ZamestoTVChatShared or {}
    ZamestoTVChatShared.bn = ZamestoTVChatShared.bn or {}
    return ZamestoTVChatShared.bn
end

local function DropConv(key)
    DB().history[key] = nil
    SharedBN()[key] = nil
end

local function MergeConv(dst, src)
    local seen, all = {}, {}
    for _, list in ipairs({ dst.msgs or {}, src.msgs or {} }) do
        for _, msg in ipairs(list) do
            local id = msg.t .. (msg.o and "o" or "i") .. msg.m
            if not seen[id] then seen[id] = true; all[#all + 1] = msg end
        end
    end
    table.sort(all, function(a, b) return a.t < b.t end)
    dst.msgs = all
    dst.unread = math.max(dst.unread or 0, src.unread or 0)
    dst.fav = dst.fav or src.fav
    dst.last = math.max(dst.last or 0, src.last or 0)
    for _, f in ipairs({ "battletag", "char", "class", "faction", "name" }) do dst[f] = dst[f] or src[f] end
end

-- At login: move Battle.net conversations that an older version kept per character into
-- the shared store, then show the shared conversations in this character's list.
function M:AttachShared()
    local h, bn = DB().history, SharedBN()
    for k, c in pairs(h) do
        if c.kind == "BN" then
            if bn[k] and bn[k] ~= c then MergeConv(bn[k], c) else bn[k] = c end
            h[k] = nil
        end
    end
    for k, c in pairs(bn) do h[k] = c end
end

-- At logout: the character's own saved data keeps only its whispers.
function M:DetachShared()
    local h = DB().history
    for k, c in pairs(h) do if c.kind == "BN" then h[k] = nil end end
end

function M:GetConv(key, create, kind, name)
    local h = DB().history
    local c = h[key]
    if not c and create then
        c = { key = key, kind = kind, name = name, last = time(), unread = 0, msgs = {} }
        h[key] = c
        if kind == "BN" then SharedBN()[key] = c end
    end
    return c
end

function M:Current()
    return state.key and DB().history[state.key] or nil
end

function M:GetUnread()
    local n = 0
    local h = ns.db and ns.db.messenger and ns.db.messenger.history
    if h then for _, c in pairs(h) do n = n + (c.unread or 0) end end
    return n
end

function M:Add(conv, out, text)
    local msgs, now = conv.msgs, time()
    msgs[#msgs + 1] = { t = now, o = out and true or nil, m = text }
    local max = math.max(20, DB().maxPerChat)
    while #msgs > max do table.remove(msgs, 1) end
    conv.last = now
end

function M:Prune()
    local o = DB()
    if o.retention == 0 then
        for k, c in pairs(o.history) do if not c.fav then DropConv(k) end end
        return
    end
    local cutoff = time() - o.retention * 86400
    local max = math.max(20, o.maxPerChat)
    for key, c in pairs(o.history) do
        local keep = {}
        for _, m in ipairs(c.msgs) do
            if c.fav or m.t >= cutoff then keep[#keep + 1] = m end   -- favorites are never aged out
        end
        while #keep > max do table.remove(keep, 1) end
        if #keep == 0 and not c.fav then
            DropConv(key)
        else
            c.msgs = keep
        end
    end
end

function M:Delete(key)
    DropConv(key)
    if ns.Avatars then ns.Avatars:Set(key, nil) end     -- deleting a chat frees its avatar
    notified[key] = nil
    if state.key == key then state.key = nil end
    self:Refresh()
    refreshBar()
end

function M:ClearAll()
    local h = DB().history
    for k, c in pairs(h) do if not c.fav then DropConv(k) end end   -- favorites stay
    wipe(notified)
    state.key = nil
    self:Refresh()
    refreshBar()
end

---------------------------------------------------------------------------
-- Battle.net helpers
---------------------------------------------------------------------------
local function BNAccountByID(id)
    if id and not issecret(id) and C_BattleNet and C_BattleNet.GetAccountInfoByID then
        local ok, a = pcall(C_BattleNet.GetAccountInfoByID, id)
        if ok then return a end
    end
end

local function UpdateBNInfo(c, acct)
    local g = acct and acct.gameAccountInfo
    if not g then return end
    c.online = g.isOnline and true or false
    if PlainName(g.characterName) then c.char = g.characterName end
    if g.className and g.className ~= "" then c.class = ClassFile(g.className) or c.class end
    c.faction = NormFaction(g.factionName) or c.faction
    c.game = g.clientProgram
    c.presence = PlainName(g.richPresence) and g.richPresence or nil
end

-- Presence ids only live for one session, so find the friend again by BattleTag.
local function ResolveBN(conv)
    local id = conv.bnID
    if id then
        local a = BNAccountByID(id)
        if a and (not conv.battletag or a.battleTag == conv.battletag) then return id, a end
    end
    if conv.battletag and C_BattleNet and C_BattleNet.GetFriendAccountInfo and BNGetNumFriends then
        for i = 1, (BNGetNumFriends()) do
            local ok, a = pcall(C_BattleNet.GetFriendAccountInfo, i)
            if ok and a and a.battleTag == conv.battletag then
                conv.bnID = a.bnetAccountID
                return a.bnetAccountID, a
            end
        end
    end
end

local function FindBNByName(target)
    if not (C_BattleNet and C_BattleNet.GetFriendAccountInfo and BNGetNumFriends) then return end
    for i = 1, (BNGetNumFriends()) do
        local ok, a = pcall(C_BattleNet.GetFriendAccountInfo, i)
        if ok and a then
            if a.accountName == target or a.battleTag == target
                or (a.gameAccountInfo and a.gameAccountInfo.characterName == target) then
                return a.bnetAccountID
            end
        end
    end
end

function M:ConvForBN(bnID, author)
    local acct = BNAccountByID(bnID)
    local tag = acct and acct.battleTag
    if tag and (issecret(tag) or tag == "") then tag = nil end
    local key = tag and ("bn:" .. tag:lower()) or ("bn:id" .. tostring(bnID or author or "?"))
    local name = (tag and tag:match("^([^#]+)"))
        or (acct and PlainName(acct.accountName) and acct.accountName)
        or (PlainName(author) and author)
        or "Battle.net contact"
    local c = self:GetConv(key, true, "BN", name)
    c.name = name
    c.battletag = tag or c.battletag
    if bnID and not issecret(bnID) then c.bnID = bnID end
    UpdateBNInfo(c, acct)
    return c
end

function M:ConvForWhisper(author, guid, isMobile)
    local name = Short(author)
    local c = self:GetConv("w:" .. name:lower(), true, "W", name)
    c.name = name
    if isMobile ~= nil and not issecret(isMobile) then c.mobile = isMobile and true or nil end
    if guid and not issecret(guid) and type(guid) == "string" and guid ~= "" then
        local ok, _, class, _, race, _, gname = pcall(GetPlayerInfoByGUID, guid)
        local base = name:match("^[^-]+") or name
        -- the guid of an outgoing whisper may be ours: only accept a matching name
        if ok and class and gname and gname:lower() == base:lower() then
            c.class = class
            local rf = ns.Chatbox and ns.Chatbox.RaceFaction
            c.faction = (rf and rf[race]) or c.faction
        end
    end
    return c
end

---------------------------------------------------------------------------
-- Incoming / outgoing messages
---------------------------------------------------------------------------
---------------------------------------------------------------------------
-- Sound alerts for chosen people
---------------------------------------------------------------------------
local ALERT_SOUNDS = {
    { "SK:TELL_MESSAGE", "Whisper", 3081 }, { "SK:RAID_WARNING", "Raid warning", 8959 },
    { "SK:READY_CHECK", "Ready check", 8960 }, { "SK:ALARM_CLOCK_WARNING_3", "Alarm", 12889 },
    { "SK:UI_BNET_TOAST", "Battle.net toast", 18019 }, { "SK:IG_QUEST_LIST_COMPLETE", "Quest complete", 878 },
    { "SK:LEVELUP", "Level up", 888 }, { "SK:MAP_PING", "Map ping", 3175 },
    { "SK:AUCTION_WINDOW_OPEN", "Auction bell", 5274 },
}

local function LSM() return _G.LibStub and _G.LibStub("LibSharedMedia-3.0", true) end

function M:SoundList()
    if self.soundList then return self.soundList end
    local list = {}
    for _, s in ipairs(ALERT_SOUNDS) do list[#list + 1] = { text = s[2], value = s[1] } end
    local lib = LSM()
    if lib then
        local names = {}
        for name in pairs(lib:HashTable("sound")) do names[#names + 1] = name end
        table.sort(names)
        for _, name in ipairs(names) do list[#list + 1] = { text = name, value = "LSM:" .. name } end
    end
    self.soundList = list
    return list
end

function M:PlayAlert(key)
    if type(key) ~= "string" then key = "SK:TELL_MESSAGE" end
    local kind, name = key:match("^(%u+):(.+)$")
    if kind == "SK" then
        local id = _G.SOUNDKIT and SOUNDKIT[name]
        if not id then for _, s in ipairs(ALERT_SOUNDS) do if s[1] == key then id = s[3] end end end
        if id then pcall(PlaySound, id, "Master") end
    elseif kind == "LSM" then
        local lib = LSM()
        local path = lib and lib:Fetch("sound", name)
        if path then pcall(PlaySoundFile, path, "Master") end
    end
end

local alertCache = { text = nil, set = {} }
local function AlertSet()
    local text = DB().alert.names or ""
    if alertCache.text ~= text then
        alertCache.text, alertCache.set = text, {}
        for raw in text:gmatch("[^\n,;]+") do
            local n = raw:match("^%s*(.-)%s*$"):lower()
            if n ~= "" then
                alertCache.set[n] = true
                local base = n:match("^[^-#]+")
                if base then alertCache.set[base] = true end
            end
        end
    end
    return alertCache.set
end

function M:AlertMatches(conv)
    local a = DB().alert
    if not (a and a.enabled) then return false end
    local set = AlertSet()
    if not next(set) then return false end
    for _, nm in ipairs({ conv.name or "", conv.char or "", conv.battletag or "" }) do
        local l = nm:lower()
        if set[l] then return true end
        local base = l:match("^[^-#]+")
        if base and set[base] then return true end
    end
    return false
end

---------------------------------------------------------------------------
-- Auto-reply
---------------------------------------------------------------------------
local lastAuto = {}   -- conversation key -> time of the last automatic answer

local function CutUTF8(s, max)
    if #s <= max then return s end
    s = s:sub(1, max)
    while #s > 0 and s:byte(#s) >= 128 and s:byte(#s) < 192 do s = s:sub(1, #s - 1) end -- cut inside a character
    if #s > 0 and s:byte(#s) >= 192 then s = s:sub(1, #s - 1) end
    return s
end

function M:MaybeAutoReply(conv, msg)
    local a = DB().autoReply
    if not (a and a.enabled) then return end
    local text = CutUTF8((a.text or ""):match("^%s*(.-)%s*$"), 250)
    if text == "" then return end
    if conv.kind == "BN" and a.bnet == false then return end
    if a.onlyAway and not (UnitIsAFK("player") or UnitIsDND("player")) then return end
    if msg == text then return end                       -- the other side runs the same answer: no ping-pong
    local now = GetTime()
    local wait = math.max(1, a.cooldown or 10) * 60
    if lastAuto[conv.key] and now - lastAuto[conv.key] < wait then return end
    if ChatLocked() then return end

    local ok
    if conv.kind == "BN" then
        local id = ResolveBN(conv)
        if not id then return end
        local send = (C_BattleNet and C_BattleNet.SendWhisper) or _G.BNSendWhisper
        ok = send and pcall(send, id, text)
    else
        local send = (C_ChatInfo and C_ChatInfo.SendChatMessage) or SendChatMessage
        ok = pcall(send, text, "WHISPER", nil, conv.name)
    end
    if ok then lastAuto[conv.key] = now end
end

function M:Notify(conv, out)
    local o = DB()
    local visible = frame and frame:IsShown() and state.key == conv.key
    if out then
        self:Refresh()
        return
    end
    if not visible then conv.unread = (conv.unread or 0) + 1 end

    if self:AlertMatches(conv) then
        -- a person on the alert list: their own sound, always
        if GetTime() - lastSound > 1 then
            lastSound = GetTime()
            self:PlayAlert(o.alert.sound)
        end
    elseif o.sound and not o.inChat and GetTime() - lastSound > 1 then
        -- (in chat-window mode the game plays its own whisper sound)
        lastSound = GetTime()
        pcall(PlaySound, SOUNDKIT.TELL_MESSAGE)
    end

    if o.autoOpen and not visible then
        self:Open(conv.key)
    else
        if o.notify and not o.inChat and not visible and not notified[conv.key] then
            notified[conv.key] = true
            ns:Print(string.format(T("New message from %s") .. "  |cff%s|Hztvmsg:%s|h[%s]|h|r",
                conv.name, ns.Hex(ns:GetAccent()), conv.key, T("Open")))
        end
        self:Refresh()
    end
    refreshBar()
end

function M:OnMessage(event, msg, author, guid, bnID, isMobile)
    local o = DB()
    if not o.enabled then return end
    if type(msg) ~= "string" or issecret(msg) then return end
    if author ~= nil and issecret(author) then return end
    local out = event:find("INFORM", 1, true) ~= nil
    local conv

    if event:find("BN_", 1, true) then
        if not o.bnet then return end
        conv = self:ConvForBN(bnID, author)
        if not out and PlainName(author) then
            local setLast = ns.ChatFn("ChatEdit_SetLastTellTarget")
            if setLast then pcall(setLast, author, "BN_WHISPER") end
        end
    else
        if type(author) ~= "string" or author == "" then return end
        conv = self:ConvForWhisper(author, guid, (not out) and isMobile or nil)
        if not out then
            local setLast = ns.ChatFn("ChatEdit_SetLastTellTarget")
            if setLast then pcall(setLast, author, "WHISPER") end
        end
    end
    if not conv then return end

    self:Add(conv, out, msg)
    self:Notify(conv, out)
    if not out then self:MaybeAutoReply(conv, msg) end
end

---------------------------------------------------------------------------
-- Opening conversations
---------------------------------------------------------------------------
local function MostRecent()
    local best
    for _, c in pairs(DB().history) do
        if not best or (c.last or 0) > (best.last or 0) then best = c end
    end
    return best and best.key
end

function M:Select(key)
    local c = key and DB().history[key]
    state.key = c and key or nil
    if c then
        c.unread = 0
        notified[key] = nil
        if c.kind == "BN" then
            local _, a = ResolveBN(c)
            UpdateBNInfo(c, a)
        end
    end
    self:Refresh()
    refreshBar()
    if frame and c then frame.input:SetFocus() end
end

function M:Open(key)
    if not DB().enabled then
        ns:Print(T("The messenger is turned off in the settings."))
        return
    end
    if not frame then frame = self:Build() end
    frame:Show()
    local h = DB().history
    if key and h[key] then
        self:Select(key)
    elseif state.key and h[state.key] then
        self:Select(state.key)
    else
        self:Select(MostRecent())
    end
end

function M:Toggle()
    if frame and frame:IsShown() then frame:Hide() else self:Open() end
end

function M:OpenWhisper(name)
    if not name or name == "" then return end
    local short = Short(name)
    local c = self:GetConv("w:" .. short:lower(), true, "W", short)
    c.name = short
    self:Open(c.key)
end

function M:OpenBN(bnID)
    local c = self:ConvForBN(bnID, nil)
    self:Open(c.key)
end

---------------------------------------------------------------------------
-- Actions on the open conversation: invite, ignore, favorite
---------------------------------------------------------------------------
local function IsIgnoredName(name)
    local fn = (C_FriendList and C_FriendList.IsIgnored) or _G.IsIgnored
    if not fn or not name then return false end
    local ok, v = pcall(fn, name)
    return ok and v and true or false
end

-- name the game understands for invites: the character of a Battle.net friend
local function InviteName(conv)
    if conv.kind ~= "BN" then return conv.name end
    local _, a = ResolveBN(conv)
    UpdateBNInfo(conv, a)
    local g = a and a.gameAccountInfo
    if g and g.isOnline and PlainName(g.characterName) and (g.clientProgram == nil or g.clientProgram == "WoW") then
        local name, realm = g.characterName, g.realmName
        if PlainName(realm) and realm ~= GetRealmName() then name = name .. "-" .. realm:gsub("%s", "") end
        return name
    end
end

function M:Invite(conv)
    local name = InviteName(conv)
    if not name then
        ns:Print(T("This friend is not playing WoW right now."))
        return
    end
    local invite = (C_PartyInfo and C_PartyInfo.InviteUnit) or _G.InviteUnit
    if invite and pcall(invite, name) then
        ns:Print(string.format(T("Invited %s to the group."), name))
    else
        ns:Print(T("The invitation could not be sent."))
    end
end

function M:ToggleIgnore(conv)
    if conv.kind == "BN" then
        ns:Print(T("Ignoring is not available for Battle.net chats."))
        return
    end
    local was = IsIgnoredName(conv.name)
    local toggle = (C_FriendList and C_FriendList.AddOrDelIgnore) or _G.AddOrDelIgnore
    if toggle and pcall(toggle, conv.name) then
        ns:Print(string.format(was and T("%s is no longer ignored.") or T("%s is now ignored."), conv.name))
    end
    self:Refresh()
end

function M:ToggleFavorite(conv)
    conv.fav = (not conv.fav) or nil
    self:Refresh()
end

---------------------------------------------------------------------------
-- Sending
---------------------------------------------------------------------------
local function SendInput()
    local conv = M:Current()
    if not conv or not frame then return end
    local text = (frame.input:GetText() or ""):match("^%s*(.-)%s*$")
    if text == "" then return end
    if ChatLocked() then
        ns:Print(T("The game is blocking addon chat right now (boss fight, Mythic+ or PvP)."))
        return
    end
    local ok
    if conv.kind == "BN" then
        local id = ResolveBN(conv)
        if not id then
            ns:Print(T("This Battle.net friend was not found or is offline."))
            return
        end
        local send = (C_BattleNet and C_BattleNet.SendWhisper) or _G.BNSendWhisper
        ok = send and pcall(send, id, text)
    else
        local send = (C_ChatInfo and C_ChatInfo.SendChatMessage) or SendChatMessage
        ok = pcall(send, text, "WHISPER", nil, conv.name)
    end
    if ok then frame.input:SetText("") else ns:Print(T("The message could not be sent.")) end
    frame.input:SetFocus()
end

---------------------------------------------------------------------------
-- UI: folders | chat list | conversation  (laid out like a messaging app)
---------------------------------------------------------------------------
local RAIL_W, LIST_W, ROWH, HEAD_H, BAR_H = 62, 290, 64, 58, 60
state.folder = state.folder or "ALL"
state.search = state.search or ""

-- colour themes: a dark blue, a dark green and a light one
local THEMES = {
    NIGHT = {
        win = { 0.090, 0.129, 0.169 }, rail = { 0.063, 0.090, 0.118 }, list = { 0.090, 0.129, 0.169 },
        head = { 0.090, 0.129, 0.169 }, chat = { 0.055, 0.086, 0.129 }, doodle = { 0.65, 0.75, 0.90, 0.075 },
        inc = { 0.094, 0.145, 0.200 }, out = { 0.169, 0.322, 0.471 }, sel = { 0.169, 0.322, 0.471 },
        text = { 0.95, 0.96, 0.98 }, sub = { 0.50, 0.58, 0.66 }, accent = { 0.37, 0.71, 0.97 },
        field = { 0.063, 0.098, 0.133 }, line = { 1, 1, 1, 0.07 }, hover = { 1, 1, 1, 0.05 },
    },
    FOREST = {
        win = { 0.067, 0.106, 0.129 }, rail = { 0.043, 0.071, 0.086 }, list = { 0.067, 0.106, 0.129 },
        head = { 0.125, 0.173, 0.200 }, chat = { 0.043, 0.078, 0.102 }, doodle = { 0.70, 0.85, 0.80, 0.065 },
        inc = { 0.125, 0.173, 0.200 }, out = { 0.000, 0.361, 0.294 }, sel = { 0.125, 0.200, 0.231 },
        text = { 0.914, 0.929, 0.937 }, sub = { 0.525, 0.588, 0.627 }, accent = { 0.000, 0.659, 0.518 },
        field = { 0.125, 0.173, 0.200 }, line = { 1, 1, 1, 0.07 }, hover = { 1, 1, 1, 0.05 },
    },
    DAY = {
        win = { 1, 1, 1 }, rail = { 0.941, 0.949, 0.961 }, list = { 1, 1, 1 },
        head = { 0.941, 0.949, 0.961 }, chat = { 0.937, 0.918, 0.886 }, doodle = { 0.35, 0.30, 0.22, 0.10 },
        inc = { 1, 1, 1 }, out = { 0.851, 0.992, 0.827 }, sel = { 0.88, 0.93, 0.91 },
        text = { 0.067, 0.106, 0.129 }, sub = { 0.400, 0.467, 0.506 }, accent = { 0.000, 0.659, 0.518 },
        field = { 1, 1, 1 }, line = { 0, 0, 0, 0.09 }, hover = { 0, 0, 0, 0.05 },
    },
}
M.themes = { { "NIGHT", "Night blue" }, { "FOREST", "Forest green" }, { "DAY", "Daylight" } }

local function Th() return THEMES[DB().theme] or THEMES.NIGHT end
local function Col(tex, c, a) tex:SetColorTexture(c[1], c[2], c[3], a or c[4] or 1) end
local function Tint(tex, c, a) tex:SetVertexColor(c[1], c[2], c[3], a or c[4] or 1) end

local function Tiled(tex, path)
    if not pcall(tex.SetTexture, tex, path, "REPEAT", "REPEAT") then tex:SetTexture(path) end
    pcall(tex.SetHorizTile, tex, true)
    pcall(tex.SetVertTile, tex, true)
end

local function DayKey(t) return date("%Y%j", t) end

local function FormatListTime(t)
    local now = time()
    if DayKey(t) == DayKey(now) then return date("%H:%M", t) end
    if DayKey(t) == DayKey(now - 86400) then return T("Yesterday") end
    return date("%d.%m", t)
end

local function DayLabel(t)
    local now = time()
    if DayKey(t) == DayKey(now) then return T("Today") end
    if DayKey(t) == DayKey(now - 86400) then return T("Yesterday") end
    return date("%d.%m.%Y", t)
end

local function FontPath()
    local p = _G.ChatFrame1 and select(1, ChatFrame1:GetFont())
    return UI.FontFor(p)   -- the chat font, unless it cannot draw Cyrillic
end

local function NameColor(conv)
    local th = Th()
    local cc = conv.class and _G.RAID_CLASS_COLORS and RAID_CLASS_COLORS[conv.class]
    if cc and DB().theme ~= "DAY" then return cc.r, cc.g, cc.b end
    return th.text[1], th.text[2], th.text[3]
end

---------------------------------------------------------------------------
-- Round avatars
---------------------------------------------------------------------------
local PALETTE = {
    { 0.90, 0.45, 0.35 }, { 0.35, 0.65, 0.95 }, { 0.55, 0.80, 0.40 }, { 0.80, 0.55, 0.90 },
    { 0.95, 0.75, 0.30 }, { 0.35, 0.80, 0.75 }, { 0.95, 0.55, 0.70 }, { 0.60, 0.65, 0.95 },
}

local function NewAvatar(parent, size)
    local av = CreateFrame("Frame", nil, parent)
    av:SetSize(size, size)
    av.tex = av:CreateTexture(nil, "ARTWORK")
    av.tex:SetAllPoints()
    av.mask = av:CreateMaskTexture()
    av.mask:SetTexture(CIRCLE, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
    av.mask:SetAllPoints(av.tex)
    av.tex:AddMaskTexture(av.mask)
    av.letter = UI.Text(av, math.floor(size * 0.45), { 1, 1, 1 })
    av.letter:SetPoint("CENTER", 0, 0)
    av.letter:SetJustifyH("CENTER")
    return av
end

-- Picture the user chose > platform picture (Battle.net logo, mobile app) > class icon > letter.
local function PaintAvatar(av, conv)
    local A = ns.Avatars
    av.tex:SetVertexColor(1, 1, 1)
    av.tex:SetTexCoord(0, 1, 0, 1)
    if A:Apply(av.tex, A:Get(conv.key)) then av.letter:SetText("") return end
    if conv.kind == "BN" then
        A:ApplyBattleNet(av.tex)
        av.letter:SetText("")
        return
    end
    if conv.mobile and A:ApplyMobile(av.tex) then av.letter:SetText("") return end
    local path = ns.Chatbox:ClassIconPath(conv.class)
    if path then
        av.tex:SetTexture(path)
        av.tex:SetTexCoord(0.06, 0.94, 0.06, 0.94)
        av.letter:SetText("")
        return
    end
    local h = 0
    for i = 1, #conv.name do h = (h * 31 + conv.name:byte(i)) % 997 end
    local p = PALETTE[h % #PALETTE + 1]
    av.tex:SetTexture(WHITE)
    av.tex:SetVertexColor(p[1], p[2], p[3])
    av.letter:SetText((conv.name:match("[%z\1-\127\194-\244][\128-\191]*") or "?"):upper())
end

---------------------------------------------------------------------------
-- Small building blocks
---------------------------------------------------------------------------
local rows, bubbles, seps, railBtns = {}, {}, {}, {}

-- circular icon button; b.tip(b) may return a tooltip text
local function RoundButton(parent, size, icon, isize, onClick)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(size, size)
    b.bg = b:CreateTexture(nil, "BACKGROUND")
    b.bg:SetTexture(CIRCLE)
    b.bg:SetAllPoints()
    b.bg:SetVertexColor(1, 1, 1, 0)
    b.hl = b:CreateTexture(nil, "BORDER")
    b.hl:SetTexture(CIRCLE)
    b.hl:SetAllPoints()
    b.hl:SetVertexColor(1, 1, 1, 0.12)
    b.hl:Hide()
    b.icon = b:CreateTexture(nil, "ARTWORK")
    b.icon:SetTexture(MEDIA .. icon)
    b.icon:SetSize(isize, isize)
    b.icon:SetPoint("CENTER")
    b:SetScript("OnEnter", function(self)
        self.hl:Show()
        local txt = self.tip and self.tip(self)
        if txt then
            GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
            GameTooltip:SetText(txt, 1, 1, 1)
            GameTooltip:Show()
        end
    end)
    b:SetScript("OnLeave", function(self) self.hl:Hide(); GameTooltip:Hide() end)
    b:SetScript("OnClick", function(self) GameTooltip:Hide(); if onClick then onClick(self) end end)
    return b
end

local function Capsule(parent, level)      -- field / pill background: a stretchable capsule
    return ns.Chatbox.NewSlice(parent, MEDIA .. "cap_fill", "BACKGROUND", level or 0, 0.25)
end

local function ClickAway(menu)
    local catcher = CreateFrame("Button", nil, UIParent)
    catcher:SetAllPoints(UIParent)
    catcher:SetFrameStrata("DIALOG")
    catcher:Hide()
    catcher:SetScript("OnClick", function() menu:Hide() end)
    menu:HookScript("OnShow", function() catcher:Show() end)
    menu:HookScript("OnHide", function() catcher:Hide() end)
end

---------------------------------------------------------------------------
-- Folder bar (left edge)
---------------------------------------------------------------------------
local FOLDERS = {
    { "ALL", "ico_all", "All" }, { "W", "ico_person", "Whispers" }, { "BN", "ico_globe", "Battle.net" },
    { "FAV", "ico_star", "Favorites" }, { "UNREAD", "ico_bell", "Unread" },
}

local function FolderMatch(c, folder)
    if folder == "W" then return c.kind ~= "BN" end
    if folder == "BN" then return c.kind == "BN" end
    if folder == "FAV" then return c.fav and true or false end
    if folder == "UNREAD" then return (c.unread or 0) > 0 end
    return true
end

local function FolderUnread(folder)
    local n = 0
    for _, c in pairs(DB().history) do
        if FolderMatch(c, folder) then n = n + (c.unread or 0) end
    end
    return n
end

function M:RefreshRail()
    if not frame then return end
    local th = Th()
    for _, b in ipairs(railBtns) do
        local on = state.folder == b.folder
        local c = on and th.accent or th.sub
        Tint(b.icon, c)
        b.label:SetTextColor(c[1], c[2], c[3])
        b.bar:SetShown(on)
        Col(b.bar, th.accent)
        Col(b.bg, on and { th.accent[1], th.accent[2], th.accent[3], 0.12 } or { 0, 0, 0, 0 })
        local n = FolderUnread(b.folder)
        b.badge:SetShown(n > 0)
        b.count:SetShown(n > 0)
        b.count:SetText(n > 99 and "99+" or tostring(n))
        Tint(b.badge, th.accent)
    end
end

---------------------------------------------------------------------------
-- Chat list
---------------------------------------------------------------------------
local function PaintRow(r)
    local c = r.conv
    if not c then return end
    local th = Th()
    local sel = state.key == c.key
    if sel then Col(r.bg, th.sel) elseif r.hover then Col(r.bg, th.hover) else Col(r.bg, { 0, 0, 0, 0 }) end
    local tr, tg, tb = NameColor(c)
    local sub = th.sub
    if sel and DB().theme ~= "DAY" then
        tr, tg, tb = 1, 1, 1
        sub = { 0.9, 0.93, 0.97 }
    end
    r.name:SetTextColor(tr, tg, tb)
    r.prev:SetTextColor(sub[1], sub[2], sub[3])
    r.time:SetTextColor(sub[1], sub[2], sub[3])
    Tint(r.badge, th.accent)
    r.count:SetTextColor(1, 1, 1)
    Tint(r.pin, sub)
    Tint(r.tick, sub)
end

function M:RefreshList()
    if not frame then return end
    local needle = (state.search or ""):lower()
    local list = {}
    for _, c in pairs(DB().history) do
        if FolderMatch(c, state.folder) then
            local last = c.msgs[#c.msgs]
            if needle == "" or c.name:lower():find(needle, 1, true)
                or (last and Plain(last.m):lower():find(needle, 1, true)) then
                list[#list + 1] = c
            end
        end
    end
    table.sort(list, function(a, b)
        local fa, fb = a.fav and 1 or 0, b.fav and 1 or 0
        if fa ~= fb then return fa > fb end
        return (a.last or 0) > (b.last or 0)
    end)

    frame.listContent:SetHeight(math.max(1, #list * ROWH))
    frame.noList:SetShown(#list == 0)
    frame.noList:SetText(needle ~= "" and T("Nothing found.")
        or (state.folder == "ALL" and T("No conversations yet. Whispers and Battle.net messages will show up here.")
            or T("No conversations in this folder.")))

    for i, c in ipairs(list) do
        local r = rows[i]
        if not r then
            r = CreateFrame("Button", nil, frame.listContent)
            r:SetHeight(ROWH)
            r:SetPoint("TOPLEFT", 0, -(i - 1) * ROWH)
            r:SetPoint("TOPRIGHT", 0, -(i - 1) * ROWH)
            r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
            r.bg = r:CreateTexture(nil, "BACKGROUND")
            r.bg:SetAllPoints()
            r.av = NewAvatar(r, 46)
            r.av:SetPoint("LEFT", 10, 0)
            r.name = UI.Text(r, 13)
            r.name:SetPoint("TOPLEFT", r.av, "TOPRIGHT", 11, -2)
            r.name:SetWidth(LIST_W - 46 - 11 - 10 - 62)
            r.name:SetJustifyH("LEFT")
            r.name:SetWordWrap(false)
            r.time = UI.Text(r, 10)
            r.time:SetPoint("TOPRIGHT", -12, -12)
            r.time:SetJustifyH("RIGHT")
            r.tick = r:CreateTexture(nil, "ARTWORK")
            r.tick:SetTexture(MEDIA .. "ico_tick")
            r.tick:SetSize(15, 15)
            r.tick:SetPoint("BOTTOMLEFT", r.av, "BOTTOMRIGHT", 10, 1)
            r.prev = UI.Text(r, 12)
            r.prev:SetWidth(LIST_W - 46 - 11 - 10 - 44)
            r.prev:SetJustifyH("LEFT")
            r.prev:SetWordWrap(false)
            r.badge = r:CreateTexture(nil, "ARTWORK")
            r.badge:SetTexture(CIRCLE)
            r.badge:SetSize(22, 22)
            r.badge:SetPoint("BOTTOMRIGHT", -11, 9)
            r.count = UI.Text(r, 10, { 1, 1, 1 })
            r.count:SetPoint("CENTER", r.badge, "CENTER", 0, 0)
            r.count:SetJustifyH("CENTER")
            r.pin = r:CreateTexture(nil, "ARTWORK")
            r.pin:SetTexture(MEDIA .. "ico_pin")
            r.pin:SetSize(14, 14)
            r.pin:SetPoint("BOTTOMRIGHT", -13, 11)
            r:SetScript("OnEnter", function(self) self.hover = true; PaintRow(self) end)
            r:SetScript("OnLeave", function(self) self.hover = false; PaintRow(self) end)
            r:SetScript("OnClick", function(self, btn)
                if not self.conv then return end
                if btn == "RightButton" then M:ShowRowMenu(self) else M:Select(self.conv.key) end
            end)
            rows[i] = r
        end
        r.conv = c
        PaintAvatar(r.av, c)
        r.name:SetText(c.name)
        local last = c.msgs[#c.msgs]
        local mine = last and last.o   -- a tick in front of the preview when the last message is yours
        r.tick:SetShown(mine and true or false)
        r.prev:ClearAllPoints()
        r.prev:SetPoint("BOTTOMLEFT", r.av, "BOTTOMRIGHT", mine and 27 or 11, 4)
        local preview = last and Plain(last.m):gsub("[\r\n]+", " ") or ""
        r.prev:SetText(preview)
        r.time:SetText(last and FormatListTime(last.t) or "")
        local n = c.unread or 0
        r.badge:SetShown(n > 0)
        r.count:SetShown(n > 0)
        r.count:SetText(n > 99 and "99+" or tostring(n))
        r.pin:SetShown(c.fav and n == 0 and true or false)
        r.hover = r:IsMouseOver()
        PaintRow(r)
        r:Show()
    end
    for i = #list + 1, #rows do rows[i].conv = nil; rows[i]:Hide() end
end

-- context menu of a chat row: pin, mark as read, delete
function M:ShowRowMenu(row)
    local f = frame
    if not f.rowMenu then
        local m = CreateFrame("Frame", nil, f, "BackdropTemplate")
        m:SetSize(180, 3 * 30 + 12)
        m:SetFrameStrata("FULLSCREEN_DIALOG")
        m:Hide()
        m.items = {}
        for i = 1, 3 do
            local b = CreateFrame("Button", nil, m)
            b:SetHeight(30)
            b:SetPoint("TOPLEFT", 6, -6 - (i - 1) * 30)
            b:SetPoint("TOPRIGHT", -6, -6 - (i - 1) * 30)
            b.hl = b:CreateTexture(nil, "BACKGROUND")
            b.hl:SetAllPoints()
            b.hl:SetColorTexture(1, 1, 1, 0)
            b.text = UI.Text(b, 12)
            b.text:SetPoint("LEFT", 10, 0)
            b:SetScript("OnEnter", function(self) self.hl:SetColorTexture(1, 1, 1, 0.1) end)
            b:SetScript("OnLeave", function(self) self.hl:SetColorTexture(1, 1, 1, 0) end)
            m.items[i] = b
        end
        ClickAway(m)
        f.rowMenu = m
    end
    local m, c, th = f.rowMenu, row.conv, Th()
    UI.Flat(m, th.head, th.line)
    local acts = {
        { c.fav and T("Unpin") or T("Pin to the top"), function() self:ToggleFavorite(c) end },
        { T("Mark as read"), function() c.unread = 0; refreshBar(); self:Refresh() end },
        { T("Delete chat"), function() StaticPopup_Show("ZTVCHAT_DELCONV", c.name, nil, c.key) end },
    }
    for i, b in ipairs(m.items) do
        b.text:SetText(acts[i][1])
        b.text:SetTextColor(th.text[1], th.text[2], th.text[3])
        if i == 3 then b.text:SetTextColor(1, 0.4, 0.4) end
        b:SetScript("OnClick", function() m:Hide(); acts[i][2]() end)
    end
    local x, y = GetCursorPosition()
    local s = UIParent:GetEffectiveScale()
    m:ClearAllPoints()
    m:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x / s, y / s)
    m:Show()
end

---------------------------------------------------------------------------
-- Conversation header
---------------------------------------------------------------------------
function M:RenderHeader()
    if not frame then return end
    local c, th = self:Current(), Th()
    local h = frame.head
    h:SetShown(c ~= nil)
    frame.bar:SetShown(c ~= nil)
    if not c then ns.Chatbox:HidePicker() return end

    PaintAvatar(h.av, c)
    h.name:SetText(c.name)
    h.name:SetTextColor(NameColor(c))

    local parts = {}
    local className = c.class and _G.LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[c.class]
    if c.kind == "BN" then
        if c.online == false then
            parts[#parts + 1] = T("offline")
        else
            parts[#parts + 1] = T("online")
            if c.char then parts[#parts + 1] = c.char end
            if className then parts[#parts + 1] = className end
            if c.presence then parts[#parts + 1] = c.presence end
        end
    else
        if className then parts[#parts + 1] = className end
        if c.faction then parts[#parts + 1] = T(c.faction) end
        if c.mobile then parts[#parts + 1] = T("mobile app") end
        if #parts == 0 then parts[1] = T("Whisper") end
    end
    local ignored = c.kind ~= "BN" and IsIgnoredName(c.name)
    if ignored then parts[#parts + 1] = T("ignored") end
    h.sub:SetText(table.concat(parts, "  -  "))
    h.sub:SetTextColor(th.sub[1], th.sub[2], th.sub[3])

    h.fav.icon:SetTexture(MEDIA .. (c.fav and "ico_star" or "ico_star_line"))
    if c.fav then h.fav.icon:SetVertexColor(1, 0.82, 0.2) else Tint(h.fav.icon, th.sub) end
    if ignored then h.block.icon:SetVertexColor(1, 0.35, 0.35) else Tint(h.block.icon, th.sub) end
    h.block.icon:SetAlpha(c.kind == "BN" and 0.35 or 1)
    Tint(h.invite.icon, th.accent)
end

---------------------------------------------------------------------------
-- Messages
---------------------------------------------------------------------------
local function GetBubble(i)
    local b = bubbles[i]
    if b then return b end
    b = CreateFrame("Button", nil, frame.content)
    b:RegisterForClicks("LeftButtonUp")
    b.bg = ns.Chatbox.NewSlice(b, MEDIA .. "bub_in", "BACKGROUND", 0, 0.25)
    b.av = NewAvatar(frame.content, 30)
    b.av.btn = CreateFrame("Button", nil, b.av)
    b.av.btn:SetAllPoints()
    b.av.btn:SetScript("OnClick", function(self) if self.pick then self.pick() end end)
    b.av.btn:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(T("Click to choose an avatar"), 1, 1, 1)
        GameTooltip:Show()
    end)
    b.av.btn:SetScript("OnLeave", function() GameTooltip:Hide() end)
    b.text = b:CreateFontString(nil, "OVERLAY")
    b.text:SetJustifyH("LEFT")
    b.text:SetJustifyV("TOP")
    b.text:SetWordWrap(true)
    b.time = b:CreateFontString(nil, "OVERLAY")
    b.tick = b:CreateTexture(nil, "OVERLAY")
    b.tick:SetSize(15, 15)
    b:SetScript("OnClick", function(self)
        local raw = self.raw
        if not raw then return end
        local link = raw:match("|H([^|]+)|h")
        if link then
            pcall(SetItemRef, link, raw, "LeftButton")
            return
        end
        local url = raw:match("(https?://[^%s]+)") or raw:match("(www%.[^%s]+)")
        if url then ns:ShowURL(url) end
    end)
    b:SetScript("OnEnter", function(self)
        local link = self.raw and self.raw:match("|H([^|]+)|h")
        if link and (link:find("^item:") or link:find("^spell:") or link:find("^achievement:")
            or link:find("^currency:") or link:find("^enchant:")) then
            GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
            if pcall(GameTooltip.SetHyperlink, GameTooltip, link) then GameTooltip:Show() end
        end
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    bubbles[i] = b
    return b
end

local function GetSep(i)
    local s = seps[i]
    if s then return s end
    s = CreateFrame("Frame", nil, frame.content)
    s.bg = Capsule(s)
    s.text = UI.Text(s, 11)
    s.text:SetPoint("CENTER", 0, 0)
    seps[i] = s
    return s
end

function M:RenderMessages()
    if not frame then return end
    local conv, th = self:Current(), Th()
    local content = frame.content
    for _, b in ipairs(bubbles) do b:Hide(); b.av:Hide() end
    for _, s in ipairs(seps) do s:Hide() end
    frame.empty:SetShown(conv == nil)
    frame.emptyIcon:SetShown(conv == nil)
    if not conv then content:SetHeight(1) return end

    local o = DB()
    local width = frame.scroll:GetWidth()
    if not width or width < 120 then width = 420 end
    content:SetWidth(width)

    local path, size = FontPath(), o.fontSize
    local showAv = o.showAvatars ~= false
    local avW = showAv and 38 or 0
    local maxText = math.floor(width * 0.74) - 30 - avW
    local msgs = conv.msgs
    local first = math.max(1, #msgs - MAX_SHOWN + 1)
    local emoji = ns.db.chatbox.emoji and ns.Chatbox
    local me = { key = "me", name = UnitName("player") or "?", kind = "W", class = select(2, UnitClass("player")) }

    -- an outgoing message counts as read once the other person has written after it
    local lastIn = 0
    for k = #msgs, 1, -1 do if not msgs[k].o then lastIn = k break end end

    local y, lastDay, nb, nsep = 10, nil, 0, 0
    for i = first, #msgs do
        local m = msgs[i]
        local day = DayKey(m.t)
        if day ~= lastDay then
            lastDay = day
            nsep = nsep + 1
            local s = GetSep(nsep)
            s.text:SetText(DayLabel(m.t))
            s.text:SetTextColor(th.text[1], th.text[2], th.text[3], 0.85)
            s:SetSize(s.text:GetStringWidth() + 26, 22)
            s.bg:Layout(11, 0)
            s.bg:SetColor(th.field[1], th.field[2], th.field[3], 0.9)
            s:ClearAllPoints()
            s:SetPoint("TOP", content, "TOP", 0, -y)
            s:Show()
            y = y + 30
        end

        local out = m.o and true or false
        local nxt = msgs[i + 1]
        local lastOfRun = (not nxt) or (nxt.o and true or false) ~= out or DayKey(nxt.t) ~= day

        nb = nb + 1
        local b = GetBubble(nb)
        b.text:SetFont(path, size, "")
        b.text:ClearAllPoints()
        b.text:SetWidth(0)
        local shown = m.m
        if ns.db.chatbox.itemLevel then shown = ns.Chatbox.AddItemLevels(shown) end
        if emoji then shown = ns.Chatbox:Emojify(shown) end
        b.text:SetText(shown)
        local tw = math.min(b.text:GetStringWidth(), maxText)
        b.text:SetWidth(math.max(10, tw + 2))
        local textH = b.text:GetStringHeight()

        b.time:SetFont(UI.Font(), 10, "")
        b.time:SetText(date("%H:%M", m.t))
        local metaW = b.time:GetStringWidth() + (out and 19 or 0)
        local padL, padR = out and 11 or 16, out and 16 or 11
        local bw = math.max(tw + 2, metaW) + padL + padR
        local bh = textH + 7 + 16 + 4
        b:SetSize(bw, bh)
        b.raw = m.m

        b.bg:SetFile(MEDIA .. (out and "bub_out" or "bub_in") .. (lastOfRun and "_tail" or ""), 0.25)
        b.bg:Layout(12, 0)
        local c = out and th.out or th.inc
        b.bg:SetColor(c[1], c[2], c[3], 1)

        b.text:SetPoint("TOPLEFT", b, "TOPLEFT", padL, -7)
        b.text:SetTextColor(th.text[1], th.text[2], th.text[3])
        b.time:ClearAllPoints()
        b.tick:ClearAllPoints()
        if out then
            b.tick:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", -padR + 1, 8)
            b.time:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", -padR - 18, 9)
            local seen = i < lastIn
            b.tick:SetTexture(MEDIA .. (seen and "ico_ticks" or "ico_tick"))
            Tint(b.tick, seen and th.accent or th.sub)
            b.tick:Show()
        else
            b.time:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", -padR, 9)
            b.tick:Hide()
        end
        b.time:SetTextColor(th.sub[1], th.sub[2], th.sub[3])

        b:ClearAllPoints()
        if out then b:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10 - avW, -y)
        else b:SetPoint("TOPLEFT", content, "TOPLEFT", 10 + avW, -y) end
        b:Show()

        -- the avatar sits at the bottom of the last message of a run
        if showAv and lastOfRun then
            b.av:ClearAllPoints()
            if out then b.av:SetPoint("BOTTOMLEFT", b, "BOTTOMRIGHT", 6, 0)
            else b.av:SetPoint("BOTTOMRIGHT", b, "BOTTOMLEFT", -6, 0) end
            PaintAvatar(b.av, out and me or conv)
            b.av.btn.pick = function()
                ns.Avatars:Pick(out and "me" or conv.key, function() M:Refresh() end)
            end
            b.av:Show()
        end
        y = y + bh + (lastOfRun and 8 or 2)
    end
    content:SetHeight(y + 10)
    C_Timer.After(0, function()
        if frame and frame.scroll then
            frame.scroll:SetVerticalScroll(frame.scroll:GetVerticalScrollRange())
        end
    end)
end

function M:ApplyTheme()
    local f = frame
    if not f then return end
    local th = Th()
    UI.Flat(f, th.win, th.line)
    Col(f.railBg, th.rail)
    Col(f.listBg, th.list)
    Col(f.headBg, th.head)
    Col(f.barBg, th.head)
    Col(f.wallBg, th.chat)
    Tint(f.wall, th.doodle)
    Col(f.lineA, th.line); Col(f.lineB, th.line); Col(f.lineC, th.line)
    f.searchBg:SetColor(th.field[1], th.field[2], th.field[3], 1)
    f.fieldBg:SetColor(th.field[1], th.field[2], th.field[3], 1)
    f.searchHint:SetTextColor(th.sub[1], th.sub[2], th.sub[3])
    f.hint:SetTextColor(th.sub[1], th.sub[2], th.sub[3])
    f.search:SetTextColor(th.text[1], th.text[2], th.text[3])
    f.input:SetTextColor(th.text[1], th.text[2], th.text[3])
    Tint(f.searchIcon, th.sub)
    Tint(f.fab.bg, th.accent); Tint(f.send.bg, th.accent)
    f.fab.icon:SetVertexColor(1, 1, 1); f.send.icon:SetVertexColor(1, 1, 1)
    Tint(f.close.icon, th.sub)
    f.empty:SetTextColor(th.sub[1], th.sub[2], th.sub[3])
    Tint(f.emptyIcon, th.sub, 0.35)
    f.head.name:SetTextColor(th.text[1], th.text[2], th.text[3])
    if f.newPop then UI.Flat(f.newPop, th.head, th.line) end
    self:RefreshRail()
end

function M:Refresh()
    if not frame or not frame:IsShown() then return end
    local c = self:Current()
    if c and (c.unread or 0) > 0 then c.unread = 0; refreshBar() end
    self:RefreshRail()
    self:RefreshList()
    self:RenderHeader()
    self:RenderMessages()
    frame.send:SetAlpha((c ~= nil and (frame.input:GetText() or "") ~= "") and 1 or 0.5)
end

---------------------------------------------------------------------------
-- The window
---------------------------------------------------------------------------
function M:Build()
    local o = DB()
    local f = CreateFrame("Frame", "ZamestoTVMessenger", UIParent, "BackdropTemplate")
    f:SetSize(math.max(640, math.min(1200, o.ui.w)), math.max(400, math.min(860, o.ui.h)))
    f:SetPoint("CENTER", 0, 20)
    f:SetFrameStrata("DIALOG")
    f:SetToplevel(true)
    f:SetMovable(true)
    f:SetResizable(true)
    f:SetClampedToScreen(true)
    f:EnableMouse(true)
    if f.SetResizeBounds then f:SetResizeBounds(640, 400, 1200, 860)
    elseif f.SetMinResize then f:SetMinResize(640, 400) end
    UI.Flat(f, Th().win, Th().line)
    tinsert(UISpecialFrames, "ZamestoTVMessenger")

    local function Draggable(region)
        region:EnableMouse(true)
        region:RegisterForDrag("LeftButton")
        region:SetScript("OnDragStart", function() f:StartMoving() end)
        region:SetScript("OnDragStop", function() f:StopMovingOrSizing() end)
    end

    -- left edge: folders --------------------------------------------------------------
    local rail = CreateFrame("Frame", nil, f)
    rail:SetPoint("TOPLEFT", 1, -1)
    rail:SetPoint("BOTTOMLEFT", 1, 1)
    rail:SetWidth(RAIL_W)
    Draggable(rail)
    f.railBg = rail:CreateTexture(nil, "BACKGROUND")
    f.railBg:SetAllPoints()
    for i, fo in ipairs(FOLDERS) do
        local b = CreateFrame("Button", nil, rail)
        b:SetSize(RAIL_W, 58)
        b:SetPoint("TOP", rail, "TOP", 0, -8 - (i - 1) * 60)
        b.folder = fo[1]
        b.bg = b:CreateTexture(nil, "BACKGROUND")
        b.bg:SetAllPoints()
        b.bar = b:CreateTexture(nil, "OVERLAY")
        b.bar:SetWidth(3)
        b.bar:SetPoint("TOPLEFT", 0, -8)
        b.bar:SetPoint("BOTTOMLEFT", 0, 8)
        b.icon = b:CreateTexture(nil, "ARTWORK")
        b.icon:SetTexture(MEDIA .. fo[2])
        b.icon:SetSize(24, 24)
        b.icon:SetPoint("TOP", 0, -9)
        b.label = UI.Text(b, 10)
        b.label:SetPoint("BOTTOM", 0, 7)
        b.label:SetText(T(fo[3]))
        b.badge = b:CreateTexture(nil, "OVERLAY")
        b.badge:SetTexture(CIRCLE)
        b.badge:SetSize(18, 18)
        b.badge:SetPoint("TOPRIGHT", b.icon, "TOPRIGHT", 11, 5)
        b.count = UI.Text(b, 9, { 1, 1, 1 })
        b.count:SetPoint("CENTER", b.badge, "CENTER", 0, 0)
        b.count:SetJustifyH("CENTER")
        b:SetScript("OnClick", function(self)
            state.folder = self.folder
            M:Refresh()
        end)
        railBtns[#railBtns + 1] = b
    end
    local settings = CreateFrame("Button", nil, rail)
    settings:SetSize(34, 34)
    settings:SetPoint("BOTTOM", rail, "BOTTOM", 0, 14)
    settings.icon = settings:CreateTexture(nil, "ARTWORK")
    settings.icon:SetTexture("Interface\\Buttons\\UI-OptionsButton")
    settings.icon:SetSize(18, 18)
    settings.icon:SetPoint("CENTER")
    settings:SetScript("OnClick", function() ns.Config:Open("messenger") end)
    settings:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(T("Settings"), 1, 1, 1)
        GameTooltip:Show()
    end)
    settings:SetScript("OnLeave", function() GameTooltip:Hide() end)

    -- chat list ------------------------------------------------------------------------
    local list = CreateFrame("Frame", nil, f)
    list:SetPoint("TOPLEFT", rail, "TOPRIGHT", 0, 0)
    list:SetPoint("BOTTOMLEFT", rail, "BOTTOMRIGHT", 0, 0)
    list:SetWidth(LIST_W)
    f.listBg = list:CreateTexture(nil, "BACKGROUND")
    f.listBg:SetAllPoints()
    f.lineA = list:CreateTexture(nil, "ARTWORK")        -- divider between list and chat
    f.lineA:SetPoint("TOPRIGHT", 0, 0)
    f.lineA:SetPoint("BOTTOMRIGHT", 0, 0)
    f.lineA:SetWidth(1)

    local sbox = CreateFrame("Frame", nil, list)
    sbox:SetPoint("TOPLEFT", 10, -12)
    sbox:SetPoint("TOPRIGHT", -10, -12)
    sbox:SetHeight(34)
    f.searchBg = Capsule(sbox)
    f.searchBg:Layout(17, 0)
    f.searchIcon = sbox:CreateTexture(nil, "ARTWORK")
    f.searchIcon:SetTexture(MEDIA .. "ico_search")
    f.searchIcon:SetSize(16, 16)
    f.searchIcon:SetPoint("LEFT", 12, 0)
    f.search = CreateFrame("EditBox", nil, sbox)
    f.search:SetAutoFocus(false)
    f.search:SetFont(UI.Font(), 12, "")
    f.search:SetTextInsets(0, 8, 0, 0)
    f.search:SetPoint("TOPLEFT", 36, 0)
    f.search:SetPoint("BOTTOMRIGHT", -12, 0)
    f.search:SetMaxLetters(40)
    f.searchHint = UI.Text(sbox, 12)
    f.searchHint:SetPoint("LEFT", 36, 0)
    f.searchHint:SetText(T("Search"))
    f.search:SetScript("OnEscapePressed", function(self) self:SetText(""); self:ClearFocus() end)
    f.search:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    f.search:SetScript("OnTextChanged", function(self)
        state.search = self:GetText() or ""
        f.searchHint:SetShown(state.search == "")
        M:RefreshList()
    end)

    f.list = CreateFrame("ScrollFrame", nil, list)
    f.list:SetPoint("TOPLEFT", 0, -56)
    f.list:SetPoint("BOTTOMRIGHT", -1, 0)
    f.list:EnableMouseWheel(true)
    f.list:SetScript("OnMouseWheel", function(self, d)
        self:SetVerticalScroll(math.max(0, math.min(self:GetVerticalScrollRange(), self:GetVerticalScroll() - d * 48)))
    end)
    f.listContent = CreateFrame("Frame", nil, f.list)
    f.listContent:SetSize(LIST_W - 1, 1)
    f.list:SetScrollChild(f.listContent)

    f.noList = UI.Text(list, 12, C.muted)
    f.noList:SetPoint("TOPLEFT", 22, -80)
    f.noList:SetWidth(LIST_W - 44)
    f.noList:SetWordWrap(true)
    f.noList:SetJustifyV("TOP")
    f.noList:SetJustifyH("LEFT")

    -- new message button (round, bottom right of the list)
    f.fab = RoundButton(list, 46, "ico_plus", 22, function() M:ToggleNewMessage() end)
    f.fab:SetPoint("BOTTOMRIGHT", -16, 16)
    f.fab:SetFrameLevel(f.list:GetFrameLevel() + 5)
    f.fab.tip = function() return T("New message") end

    -- conversation ------------------------------------------------------------------------
    local chat = CreateFrame("Frame", nil, f)
    chat:SetPoint("TOPLEFT", list, "TOPRIGHT", 0, 0)
    chat:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -1, 1)

    local head = CreateFrame("Frame", nil, chat)
    head:SetPoint("TOPLEFT", 0, 0)
    head:SetPoint("TOPRIGHT", 0, 0)
    head:SetHeight(HEAD_H)
    Draggable(head)
    f.headBg = head:CreateTexture(nil, "BACKGROUND")
    f.headBg:SetAllPoints()
    f.lineB = head:CreateTexture(nil, "ARTWORK")
    f.lineB:SetPoint("BOTTOMLEFT", 0, 0)
    f.lineB:SetPoint("BOTTOMRIGHT", 0, 0)
    f.lineB:SetHeight(1)
    head.av = NewAvatar(head, 40)
    head.av:SetPoint("LEFT", 14, 0)
    head.avBtn = CreateFrame("Button", nil, head)
    head.avBtn:SetAllPoints(head.av)
    head.avBtn:SetScript("OnClick", function()
        local c = M:Current()
        if c then ns.Avatars:Pick(c.key, function() M:Refresh() end) end
    end)
    head.avBtn:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:SetText(T("Click to choose an avatar"), 1, 1, 1)
        GameTooltip:Show()
    end)
    head.avBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
    head.name = UI.Text(head, 15)
    head.name:SetPoint("TOPLEFT", head.av, "TOPRIGHT", 11, -2)
    head.name:SetWidth(240)
    head.name:SetJustifyH("LEFT")
    head.name:SetWordWrap(false)
    head.sub = UI.Text(head, 11)
    head.sub:SetPoint("BOTTOMLEFT", head.av, "BOTTOMRIGHT", 11, 2)
    head.sub:SetWidth(240)
    head.sub:SetJustifyH("LEFT")
    head.sub:SetWordWrap(false)
    f.head = head

    f.close = RoundButton(head, 32, "ico_close", 14, function() f:Hide() end)
    f.close:SetPoint("RIGHT", head, "RIGHT", -10, 0)
    f.close.tip = function() return T("Close") end
    head.fav = RoundButton(head, 34, "ico_star_line", 17, function() local c = M:Current(); if c then M:ToggleFavorite(c) end end)
    head.fav:SetPoint("RIGHT", f.close, "LEFT", -6, 0)
    head.fav.tip = function() local c = M:Current(); return c and (c.fav and T("Remove from favorites") or T("Add to favorites")) end
    head.block = RoundButton(head, 34, "ico_block", 17, function() local c = M:Current(); if c then M:ToggleIgnore(c) end end)
    head.block:SetPoint("RIGHT", head.fav, "LEFT", -4, 0)
    head.block.tip = function()
        local c = M:Current()
        if not c then return nil end
        if c.kind == "BN" then return T("Ignoring is not available for Battle.net chats.") end
        return IsIgnoredName(c.name) and T("Stop ignoring this player") or T("Ignore this player")
    end
    head.invite = RoundButton(head, 34, "ico_invite", 17, function() local c = M:Current(); if c then M:Invite(c) end end)
    head.invite:SetPoint("RIGHT", head.block, "LEFT", -4, 0)
    head.invite.tip = function() return T("Invite to group") end

    -- wallpaper + messages
    local area = CreateFrame("Frame", nil, chat)
    area:SetPoint("TOPLEFT", head, "BOTTOMLEFT", 0, 0)
    area:SetPoint("BOTTOMRIGHT", chat, "BOTTOMRIGHT", 0, BAR_H)
    f.wallBg = area:CreateTexture(nil, "BACKGROUND", nil, -2)
    f.wallBg:SetAllPoints()
    f.wall = area:CreateTexture(nil, "BACKGROUND", nil, -1)
    f.wall:SetAllPoints()
    Tiled(f.wall, MEDIA .. "chat_doodle")

    f.scroll = CreateFrame("ScrollFrame", nil, area)
    f.scroll:SetAllPoints()
    f.scroll:EnableMouseWheel(true)
    f.scroll:SetScript("OnMouseWheel", function(self, d)
        self:SetVerticalScroll(math.max(0, math.min(self:GetVerticalScrollRange(), self:GetVerticalScroll() - d * 56)))
    end)
    f.content = CreateFrame("Frame", nil, f.scroll)
    f.content:SetSize(400, 1)
    f.scroll:SetScrollChild(f.content)
    local relayout = ns.Debounce(function() M:RenderMessages() end, 0.05)
    f.scroll:SetScript("OnSizeChanged", relayout)

    f.emptyIcon = area:CreateTexture(nil, "ARTWORK")
    f.emptyIcon:SetTexture(MEDIA .. "ico_all")
    f.emptyIcon:SetSize(64, 64)
    f.emptyIcon:SetPoint("CENTER", area, "CENTER", 0, 24)
    f.empty = UI.Text(area, 13)
    f.empty:SetPoint("TOP", f.emptyIcon, "BOTTOM", 0, -12)
    f.empty:SetWidth(320)
    f.empty:SetJustifyH("CENTER")
    f.empty:SetWordWrap(true)
    f.empty:SetText(T("Select a chat to start messaging."))

    -- message bar ---------------------------------------------------------------------------
    local bar = CreateFrame("Frame", nil, chat)
    bar:SetPoint("BOTTOMLEFT", 0, 0)
    bar:SetPoint("BOTTOMRIGHT", 0, 0)
    bar:SetHeight(BAR_H)
    f.bar = bar
    f.barBg = bar:CreateTexture(nil, "BACKGROUND")
    f.barBg:SetAllPoints()
    f.lineC = bar:CreateTexture(nil, "ARTWORK")
    f.lineC:SetPoint("TOPLEFT", 0, 0)
    f.lineC:SetPoint("TOPRIGHT", 0, 0)
    f.lineC:SetHeight(1)

    f.emoji = RoundButton(bar, 38, "ico_all", 24, function(btn)
        ns.Chatbox:ShowPicker(btn, "BOTTOMLEFT", "TOPLEFT", 0, 8, function(code)
            f.input:Insert(code .. " ")
            f.input:SetFocus()
        end)
    end)
    f.emoji.icon:SetTexture("Interface\\AddOns\\" .. ADDON .. "\\emoji\\smile")
    f.emoji:SetPoint("LEFT", bar, "LEFT", 10, 0)
    f.emoji.tip = function() return T("Emoji") end

    f.send = RoundButton(bar, 42, "ico_send", 20, function() SendInput() end)
    f.send:SetPoint("RIGHT", bar, "RIGHT", -12, 0)
    f.send.tip = function() return T("Send") end

    local field = CreateFrame("Frame", nil, bar)
    field:SetPoint("LEFT", f.emoji, "RIGHT", 6, 0)
    field:SetPoint("RIGHT", f.send, "LEFT", -8, 0)
    field:SetHeight(40)
    f.fieldBg = Capsule(field)
    f.fieldBg:Layout(20, 0)
    f.input = CreateFrame("EditBox", nil, field)
    f.input:SetAutoFocus(false)
    f.input:SetFont(UI.Font(), 13, "")
    f.input:SetTextInsets(0, 6, 0, 0)
    f.input:SetPoint("TOPLEFT", 16, 0)
    f.input:SetPoint("BOTTOMRIGHT", -14, 0)
    f.input:SetMaxLetters(255)
    f.hint = UI.Text(field, 13)
    f.hint:SetPoint("LEFT", 16, 0)
    f.hint:SetText(T("Write a message..."))
    f.input:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    f.input:SetScript("OnEnterPressed", function() SendInput() end)
    f.input:SetScript("OnTextChanged", function(self)
        local has = (self:GetText() or "") ~= ""
        f.hint:SetShown(not has)
        f.send:SetAlpha((M:Current() and has) and 1 or 0.5)
    end)

    -- resize grip
    local grip = CreateFrame("Button", nil, f)
    grip:SetSize(16, 16)
    grip:SetPoint("BOTTOMRIGHT", -2, 2)
    grip:SetFrameLevel(f:GetFrameLevel() + 30)
    grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
    grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
    grip:SetScript("OnMouseDown", function() f:StartSizing("BOTTOMRIGHT") end)
    grip:SetScript("OnMouseUp", function()
        f:StopMovingOrSizing()
        o.ui.w, o.ui.h = math.floor(f:GetWidth() + 0.5), math.floor(f:GetHeight() + 0.5)
    end)

    f:SetScript("OnShow", function() M:Refresh() end)
    f:SetScript("OnHide", function()
        ns.Chatbox:HidePicker()
        if f.newPop then f.newPop:Hide() end
        if f.rowMenu then f.rowMenu:Hide() end
    end)

    frame = f
    self:ApplyTheme()
    ns:OnTheme(function() if frame then M:ApplyTheme(); M:Refresh() end end)
    return f
end

-- "new message" popup next to the round button: type a name and press Enter
function M:ToggleNewMessage()
    local f = frame
    if not f.newPop then
        local p = CreateFrame("Frame", nil, f, "BackdropTemplate")
        p:SetSize(250, 92)
        p:SetFrameStrata("FULLSCREEN_DIALOG")
        p:Hide()
        p.title = UI.Text(p, 13)
        p.title:SetPoint("TOPLEFT", 14, -12)
        p.title:SetText(T("New message"))
        local fld = CreateFrame("Frame", nil, p)
        fld:SetPoint("TOPLEFT", 12, -38)
        fld:SetPoint("TOPRIGHT", -12, -38)
        fld:SetHeight(36)
        p.box = Capsule(fld)
        p.box:Layout(18, 0)
        local e = CreateFrame("EditBox", nil, fld)
        e:SetAutoFocus(false)
        e:SetFont(UI.Font(), 13, "")
        e:SetMaxLetters(48)
        e:SetPoint("TOPLEFT", 16, 0)
        e:SetPoint("BOTTOMRIGHT", -14, 0)
        p.edit = e
        p.hint = UI.Text(fld, 12)
        p.hint:SetPoint("LEFT", 16, 0)
        p.hint:SetText(T("Character or Name-Realm, then Enter"))
        e:SetScript("OnTextChanged", function(self) p.hint:SetShown((self:GetText() or "") == "") end)
        e:SetScript("OnEscapePressed", function() p:Hide() end)
        e:SetScript("OnEnterPressed", function(self)
            local t = (self:GetText() or ""):match("^%s*(.-)%s*$")
            self:SetText("")
            p:Hide()
            if t ~= "" then M:OpenWhisper(t) end
        end)
        ClickAway(p)
        f.newPop = p
    end
    local p, th = f.newPop, Th()
    if p:IsShown() then p:Hide() return end
    UI.Flat(p, th.head, th.line)
    p.box:SetColor(th.field[1], th.field[2], th.field[3], 1)
    p.title:SetTextColor(th.text[1], th.text[2], th.text[3])
    p.hint:SetTextColor(th.sub[1], th.sub[2], th.sub[3])
    p.edit:SetTextColor(th.text[1], th.text[2], th.text[3])
    p:ClearAllPoints()
    p:SetPoint("BOTTOMLEFT", f.fab, "TOPRIGHT", -250 + 46, 10)
    p:Show()
    p.edit:SetFocus()
end


---------------------------------------------------------------------------
-- Module hooks
---------------------------------------------------------------------------
local EVENTS = {
    "CHAT_MSG_WHISPER", "CHAT_MSG_WHISPER_INFORM",
    "CHAT_MSG_BN_WHISPER", "CHAT_MSG_BN_WHISPER_INFORM",
}

-- Whispers that the messenger shows are removed from the chat window.
local function HideFilter(self, event, msg, author)
    local o = DB()
    if not (o.enabled and o.hideInChat) or o.inChat then return false end
    if type(msg) ~= "string" or issecret(msg) then return false end
    if author ~= nil and issecret(author) then return false end
    if event:find("BN_", 1, true) and not o.bnet then return false end
    return true
end

-- "Whisper" menu entries and the reply key open the chat box; swap it for the messenger.
local function Takeover()
    local o = DB()
    if not (o.enabled and o.takeover) then return end
    local get = ns.ChatFn("ChatEdit_GetActiveWindow")
    local eb = get and get()
    if not eb or not eb:IsShown() then return end
    local kind = eb:GetAttribute("chatType")
    local target = eb:GetAttribute("tellTarget")
    if type(target) ~= "string" or target == "" or issecret(target) then return end
    local off = ns.ChatFn("ChatEdit_DeactivateChat")
    if kind == "WHISPER" then
        if off then off(eb) end
        M:OpenWhisper(target)
    elseif kind == "BN_WHISPER" and o.bnet then
        local id = FindBNByName(target)
        if id then
            if off then off(eb) end
            M:OpenBN(id)
        end
    end
end

local function HookTell(short, fn)
    local util = _G.ChatFrameUtil
    if util and type(util[short]) == "function" then hooksecurefunc(util, short, fn) end
    local g = "ChatFrame_" .. short
    if type(_G[g]) == "function" then hooksecurefunc(g, fn) end
end

function M:OnInit()
    StaticPopupDialogs["ZTVCHAT_DELCONV"] = {
        text = T("Delete the conversation with %s?"),
        button1 = YES, button2 = NO,
        OnAccept = function(_, data) M:Delete(data) end,
        preferredIndex = 3, hideOnEscape = true, whileDead = true, timeout = 0,
    }
    StaticPopupDialogs["ZTVCHAT_CLEARALL"] = {
        text = T("Delete all saved conversations? Favorites are kept."),
        button1 = YES, button2 = NO,
        OnAccept = function() M:ClearAll() end,
        preferredIndex = 3, hideOnEscape = true, whileDead = true, timeout = 0,
    }

    local ev = CreateFrame("Frame")
    for _, e in ipairs(EVENTS) do ev:RegisterEvent(e) end
    ev:RegisterEvent("PLAYER_LOGOUT")
    ev:SetScript("OnEvent", function(_, event, ...)
        if event == "PLAYER_LOGOUT" then
            if DB().retention == 0 then
                local h = DB().history
                for k, c in pairs(h) do if not c.fav then DropConv(k) end end
            end
            M:DetachShared()
            return
        end
        local msg, author = ...
        local guid, bnID, isMobile = select(12, ...), select(13, ...), select(14, ...)
        xpcall(M.OnMessage, geterrorhandler(), M, event, msg, author, guid, bnID, isMobile)
    end)
    for _, e in ipairs(EVENTS) do ns.AddChatFilter(e, HideFilter) end

    local ign = CreateFrame("Frame")
    ign:RegisterEvent("IGNORELIST_UPDATE")
    local refresh = ns.Debounce(function() M:Refresh() end, 0.2)
    ign:SetScript("OnEvent", function() refresh() end)

    local take = ns.Debounce(Takeover, 0)
    for _, name in ipairs({ "SendTell", "ReplyTell", "ReplyTell2", "SendBNetTell" }) do HookTell(name, take) end

    SLASH_ZTVMSGR1 = "/messenger"
    SLASH_ZTVMSGR2 = "/msgr"
    SlashCmdList["ZTVMSGR"] = function(msg)
        msg = (msg or ""):match("^%s*(.-)%s*$")
        if msg == "" then M:Toggle() else M:OpenWhisper(msg) end
    end
end

function M:OnLogin()
    self:AttachShared()
    ns.Avatars:Migrate()
    self:Prune()
    refreshBar()
end
