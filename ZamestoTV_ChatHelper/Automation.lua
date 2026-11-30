local ADDON, ns = ...
local issecret = ns.IsSecret
local T = ns.T
local Auto = ns:NewModule("Automation")

---------------------------------------------------------------------------
-- Who is a friend?
---------------------------------------------------------------------------
local function IsBNFriend(name, guid)
    if guid and C_BattleNet and C_BattleNet.GetAccountInfoByGUID then
        local ok, info = pcall(C_BattleNet.GetAccountInfoByGUID, guid)
        if ok and info then return true end
    end
    if name and C_BattleNet and C_BattleNet.GetFriendAccountInfo and BNGetNumFriends then
        local short = Ambiguate(name, "short"):lower()
        for i = 1, (BNGetNumFriends()) do
            local ok, a = pcall(C_BattleNet.GetFriendAccountInfo, i)
            local g = ok and a and a.gameAccountInfo
            if g and g.isOnline and type(g.characterName) == "string" and g.characterName:lower() == short then
                return true
            end
        end
    end
    return false
end

local function IsGameFriend(name, guid)
    local FL = C_FriendList
    if not FL then return false end
    if guid and FL.IsFriend then
        local ok, v = pcall(FL.IsFriend, guid)
        if ok and v then return true end
    end
    if name and FL.GetNumFriends and FL.GetFriendInfoByIndex then
        local short = Ambiguate(name, "short"):lower()
        for i = 1, FL.GetNumFriends() do
            local fi = FL.GetFriendInfoByIndex(i)
            if fi and fi.name and Ambiguate(fi.name, "short"):lower() == short then return true end
        end
    end
    return false
end

---------------------------------------------------------------------------
-- Names, the manual list and trusted players
---------------------------------------------------------------------------
-- Friends that appear offline on Battle.net cannot be recognized by the game, so a list of
-- characters is the way around it. Trusted players are learned: accept someone's invitation
-- yourself a few times and later ones are accepted automatically.
local function Shared()
    ZamestoTVChatShared = ZamestoTVChatShared or {}
    local s = ZamestoTVChatShared
    s.invites = s.invites or {}
    s.invites.count = s.invites.count or {}
    s.invites.trusted = s.invites.trusted or {}
    return s.invites
end

local function NormRealm(r)
    return (r:lower():gsub("[%s%-']", ""))
end

local function MyRealm()
    local r = (GetNormalizedRealmName and GetNormalizedRealmName()) or GetRealmName() or ""
    return NormRealm(r)
end

-- "Name-Realm" -> lower-case name, normalized realm (nil when there is none)
local function Norm(name)
    local n, r = name:match("^([^-]+)-(.+)$")
    n = (n or name):lower()
    return n, r and NormRealm(r) or nil
end

-- key used for the trusted store: a missing realm means the player's own realm
local function Key(name)
    local n, r = Norm(name)
    return n .. "-" .. (r or MyRealm())
end

local listCache = { text = nil, entries = {} }
function Auto:RebuildList()
    local text = ns.db.automation.list or ""
    listCache.text, listCache.entries = text, {}
    for raw in text:gmatch("[^\n,;]+") do
        local e = raw:match("^%s*(.-)%s*$")
        if e ~= "" then listCache.entries[#listCache.entries + 1] = e end
    end
end

local function IsListed(name)
    if listCache.text ~= (ns.db.automation.list or "") then Auto:RebuildList() end
    local nn, nr = Norm(name)
    nr = nr or MyRealm()
    for _, entry in ipairs(listCache.entries) do
        local en, er = Norm(entry)
        if en == nn and (er == nil or er == nr) then return true end   -- no realm in the entry: any realm
    end
    return false
end

local function IsTrusted(name)
    return Shared().trusted[Key(name)] == true
end

local function Learn(name)
    local o = ns.db.automation
    if not o.learn then return end
    local store, key = Shared(), Key(name)
    if store.trusted[key] then return end
    store.count[key] = (store.count[key] or 0) + 1
    if store.count[key] >= math.max(1, o.learnAfter or 3) then
        store.trusted[key] = true
        ns:Print(string.format(T("%s is now a trusted player: their invitations will be accepted automatically."), name))
    end
end

function Auto:TrustedCount()
    local n = 0
    for _ in pairs(Shared().trusted) do n = n + 1 end
    return n
end

function Auto:PrintTrusted()
    local names = {}
    for key in pairs(Shared().trusted) do names[#names + 1] = key end
    table.sort(names)
    if #names == 0 then ns:Print(T("There are no trusted players yet.")) return end
    ns:Print(string.format(T("Trusted players: %s"), table.concat(names, ", ")))
end

function Auto:ClearTrusted()
    local s = Shared()
    wipe(s.trusted)
    wipe(s.count)
end

local function ListAdd(name)
    local o = ns.db.automation
    for _, e in ipairs(listCache.text == (o.list or "") and listCache.entries or {}) do
        if e:lower() == name:lower() then return false end
    end
    o.list = ((o.list or "") ~= "" and (o.list .. "\n") or "") .. name
    Auto:RebuildList()
    return true
end

function Auto:AddTarget()
    if not UnitExists("target") or not UnitIsPlayer("target") then
        ns:Print(T("Target a player first."))
        return
    end
    local n, r = UnitName("target")
    local full = n .. "-" .. ((r and r ~= "") and r or (GetNormalizedRealmName and GetNormalizedRealmName()) or GetRealmName() or "")
    if ListAdd(full) then
        ns.db.automation.acceptListed = true
        ns:Print(string.format(T("%s added to the invitation list."), full))
    else
        ns:Print(string.format(T("%s is already on the invitation list."), full))
    end
end

---------------------------------------------------------------------------
-- Group invitations
---------------------------------------------------------------------------
local pending          -- the invitation currently waiting: { name, t }
local ours = false     -- true while this addon accepts (those do not count towards trust)

local function Accept(name)
    local accept = (C_PartyInfo and C_PartyInfo.AcceptInvite) or _G.AcceptGroup
    if not accept then return false end
    ours = true
    local ok = pcall(accept)
    ours = false
    pending = nil
    if not ok then return false end
    if StaticPopup_Hide then
        StaticPopup_Hide("PARTY_INVITE")
        StaticPopup_Hide("PARTY_INVITE_XREALM")
    end
    ns:Print(string.format(T("Accepted a group invitation from %s."), name))
    return true
end


local function OnInvite(name, _, _, _, _, _, guid)
    local o = ns.db.automation
    if not (o.acceptBN or o.acceptFriends or o.acceptListed or o.learn) then return end
    if type(name) ~= "string" or issecret(name) then return end
    if guid ~= nil and (issecret(guid) or type(guid) ~= "string") then
        guid = nil
    end

    pending = { name = name, t = GetTime() }

    if o.acceptBN and IsBNFriend(name, guid) then
        Accept(name)
        return
    end

    if o.acceptFriends and IsGameFriend(name, guid) then
        Accept(name)
        return
    end

    if o.acceptListed and IsListed(name) then
        Accept(name)
        return
    end

    if o.learn and IsTrusted(name) then
        Accept(name)
        return
    end
end

-- the player pressed "Accept" in the invitation window themselves
local function OnAcceptedByPlayer()
    if ours or not pending then return end
    if GetTime() - pending.t > 120 then pending = nil return end
    local name = pending.name
    pending = nil
    Learn(name)
end


function Auto:OnInit()
    local f = CreateFrame("Frame")
    f:RegisterEvent("PARTY_INVITE_REQUEST")
    f:RegisterEvent("PARTY_INVITE_CANCEL")
    f:SetScript("OnEvent", function(_, event, ...)
        if event == "PARTY_INVITE_CANCEL" then pending = nil return end
        OnInvite(...)
    end)

    -- learn from invitations the player accepts by hand
    if type(_G.AcceptGroup) == "function" then hooksecurefunc("AcceptGroup", OnAcceptedByPlayer) end
    if C_PartyInfo and type(C_PartyInfo.AcceptInvite) == "function" then
        hooksecurefunc(C_PartyInfo, "AcceptInvite", OnAcceptedByPlayer)
    end

    self:RebuildList()

    -- /ztvtrust add Name-Realm | remove Name-Realm | list | clear
    SLASH_ZTVTRUST1 = "/ztvtrust"
    SlashCmdList["ZTVTRUST"] = function(msg)
        local cmd, rest = (msg or ""):match("^(%S*)%s*(.-)$")
        cmd = cmd:lower()
        local o = ns.db.automation
        if cmd == "add" and rest ~= "" then
            if ListAdd(rest) then
                o.acceptListed = true
                ns:Print(string.format(T("%s added to the invitation list."), rest))
            else
                ns:Print(string.format(T("%s is already on the invitation list."), rest))
            end
        elseif cmd == "remove" and rest ~= "" then
            local keep, found = {}, false
            for raw in (o.list or ""):gmatch("[^\n,;]+") do
                local e = raw:match("^%s*(.-)%s*$")
                if e ~= "" then
                    if e:lower() == rest:lower() then found = true else keep[#keep + 1] = e end
                end
            end
            o.list = table.concat(keep, "\n")
            Auto:RebuildList()
            local store = Shared()
            local key = Key(rest)
            if store.trusted[key] then store.trusted[key] = nil; store.count[key] = nil; found = true end
            ns:Print(found and string.format(T("%s removed."), rest) or T("That name is not in the list."))
        elseif cmd == "list" then
            local t = (o.list or ""):gsub("\n", ", ")
            ns:Print(t ~= "" and string.format(T("Invitation list: %s"), t) or T("The invitation list is empty."))
            Auto:PrintTrusted()
        elseif cmd == "clear" then
            Auto:ClearTrusted()
            ns:Print(T("All trusted players were forgotten."))
        else
            ns.Config:Open("invites")
        end
    end
end