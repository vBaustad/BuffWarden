-- BuffWarden: keeps watch over your buffs. Shows what you (or your group) are missing, and lets you
-- cast it or ask for it in one click. WoW: Forever (modern 12.x client API).
local ADDON, BW = ...

BW.version = C_AddOns.GetAddOnMetadata(ADDON, "Version") or "?"
local LIB = LibStub and LibStub("LibForever-1.0", true)
local TAG = "|cff66ccffBuffWarden|r"

-- ---------------------------------------------------------------------------
-- Saved variables
-- ---------------------------------------------------------------------------
local defaults = {
    threshold    = 300,     -- warn (orange) when a buff has fewer seconds left than this
    hideInCombat = true,    -- the bar is secure; this hides it through a state driver
    hideResting  = false,   -- nothing on screen while you are resting (a city or an inn)
    locked       = true,
    scale        = 1,
    point        = nil,     -- { point, relPoint, x, y }
    disabled     = {},      -- [buffKey] = true / false (overrides the buff's default)
    readyCheck   = true,    -- print what's missing on a ready check
    ignoreFar    = true,    -- leave out groupmates in another part of the zone (>200 yards)
    -- Write-only since the welcome card went: set when you drag the bar, printed by /bwarden status,
    -- and nothing decides anything from it any more. Kept rather than dropped because removing a saved
    -- key is a data migration, and it belongs with the notch* keys whenever those are cleaned up.
    placed       = false,   -- has the bar been dragged into place?
    blessFor     = {},      -- ["Name-Realm"] = blessing kind the player picked for them
    blessForClass = {},     -- ["MAGE"] = blessing kind the player picked for every mage
    blessKings   = false,   -- Kings to everyone it is known for, even the Might classes
    thornsFor    = "everyone", -- druid: who is reminded about Thorns, one of BW.THORNS_CHOICES
    blessRow     = true,    -- paladins: the blessing buttons, on their own row above the reminders
    blessNames   = true,    -- one line under that row: who you would buff next, and which blessing
    perRow       = 12,      -- icons on one line before a second line starts
    weaponBuffs  = true,    -- watch the temporary enchant on your weapons (stones, oils, imbues)
    weaponPref   = "auto",  -- "auto" (oil for mana classes, stone for the rest), "stone" or "oil"
    imbuePref    = "auto",  -- shaman: "auto" (best known) or the name of one imbue
    mageImbuePref = "auto", -- mage: "auto" (best scroll you carry), one imbue's name, or "none"
    familiarPref = "auto",  -- mage: "auto" (best scroll you carry), one familiar's name, or "none"
    poisonMain   = "auto",  -- rogue: "none" leaves this hand unwatched; anything else watches it
    poisonOff    = "auto",  -- (older saves may hold a poison kind from when this picked one)
}

local ASK_TEXT = "Could I get %s, please? :)"
local ASK_COOLDOWN = 30   -- seconds before the same groupmate can be asked for the same buff again

local function MyClass()
    local _, class = UnitClass("player")
    return class
end

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------
local function Clean(v)
    if issecretvalue and issecretvalue(v) then return nil end
    return v
end

local knownCache = {}
local function Knows(name)
    local k = knownCache[name]
    if k ~= nil then return k end
    local info = C_Spell.GetSpellInfo(name)
    local id = info and info.spellID
    k = false
    if id then
        if IsPlayerSpell and IsPlayerSpell(id) then k = true
        elseif C_SpellBook and C_SpellBook.FindSpellBookSlotForSpell
            and C_SpellBook.FindSpellBookSlotForSpell(id) then k = true
        elseif not IsPlayerSpell then k = true end
    end
    knownCache[name] = k
    return k
end

local function FirstKnown(list)
    for _, name in ipairs(list) do
        if Knows(name) then return name end
    end
end
BW.Knows = Knows

-- ---------------------------------------------------------------------------
-- What we know about ourselves
--
-- We are blind about other players and always will be, but our own character we can read exactly:
-- class, level, where the talent points went, what is in our hands, which spells we have trained.
-- Forever gives each class one talent tree with the three old tabs inside it as node groups, and
-- the client will say how many points sit in each - none of it secret, unlike auras. So "am I
-- healing, tanking or swinging" is a question we answer rather than guess, and every rule that
-- leans on it says which signal decided, because the signals are not equally good.
-- ---------------------------------------------------------------------------
local ARMOR_CLASS, SHIELD_SUBCLASS = 4, 6
local selfProfile                    -- nil = work it out again (level or gear changed)
local specCache                      -- nil = unread, false = read and nothing spent, else the tabs

function BW.ForgetMe() selfProfile = nil end
-- Only the talent events clear this one: reading the tree is 52 calls, and a bag update is not a
-- reason to do it again.
function BW.ForgetTalents() selfProfile, specCache = nil, nil end

local function HasShield()
    local id = GetInventoryItemID("player", 17)      -- off hand
    if not id then return false end
    local _, _, _, _, _, classID, subClassID = C_Item.GetItemInfoInstant(id)
    return classID == ARMOR_CLASS and subClassID == SHIELD_SUBCLASS
end

-- Points per specialisation. The three display groups of our class's tree are the three old talent
-- tabs in tab order, and a node's groupIDs say which one it belongs to (a node is also in the group
-- for its row, which is why only the three we asked about are counted). Returns the tabs and the
-- one with the most points, or nil when nothing is spent or the client won't say.
-- Second return: did the client answer at all? A "no" there is worth asking again later; a "yes"
-- with nothing spent is an answer we can keep.
local function ReadSpecs()
    if not (C_Traits and C_ClassTalents and C_ClassTalents.GetActiveConfigID) then return nil, true end
    local configID = Clean(C_ClassTalents.GetActiveConfigID())
    if not configID then return nil, false end          -- not loaded yet: ask again
    local config = C_Traits.GetConfigInfo and C_Traits.GetConfigInfo(configID)
    local treeID = config and config.treeIDs and config.treeIDs[1]
    local groups = treeID and C_Traits.GetGroupDisplayInfoByTreeID
        and C_Traits.GetGroupDisplayInfoByTreeID(treeID)
    local nodes = treeID and C_Traits.GetTreeNodes and C_Traits.GetTreeNodes(treeID)
    if not (groups and nodes and #groups > 0 and C_Traits.GetNodeInfo) then return nil, false end

    local byGroup, tabs = {}, {}
    for _, g in ipairs(groups) do
        local spec = { name = Clean(g.displayName) or "?", tab = (Clean(g.orderIndex) or 0) + 1,
                       points = 0 }
        byGroup[g.groupID] = spec
        tabs[spec.tab] = spec
    end
    for _, nodeID in ipairs(nodes) do
        local info = C_Traits.GetNodeInfo(configID, nodeID)
        local ranks = info and Clean(info.ranksPurchased)
        if ranks and ranks > 0 and info.groupIDs then
            for _, id in ipairs(info.groupIDs) do
                local spec = byGroup[id]
                if spec then spec.points = spec.points + ranks end
            end
        end
    end
    local top
    for _, spec in pairs(tabs) do
        if spec.points > 0 and (not top or spec.points > top.points) then top = spec end
    end
    if not top then return nil, true end      -- no points spent yet: say nothing rather than "Holy 0"
    return { tabs = tabs, top = top }, true
end

-- Worked out once and kept until something about us changes.
local function Me()
    if selfProfile then return selfProfile end
    local p = { class = MyClass(), level = Clean(UnitLevel("player")) or 0, shield = HasShield() }
    if specCache == nil then
        local specs, answered = ReadSpecs()
        specCache = specs or (answered and false or nil)
    end
    local specs = specCache or nil
    p.tabs, p.spec = specs and specs.tabs, specs and specs.top
    local roles = BW.SPEC_ROLES[p.class]
    p.role = (roles and p.spec) and roles[p.spec.tab] or nil
    selfProfile = p
    return p
end
BW.Me = Me

-- Are we tanking, and what told us? The signal matters as much as the answer, so it is returned
-- alongside: talents are knowledge, a shield is a guess that is wrong for every holy paladin. Once
-- any points are spent the talents decide; until then the off hand is all there is, and at that
-- level a paladin with a shield is tanking or about to be. Telling a healer to keep Righteous Fury
-- up is how a healer dies, which is why the debug line says which of the two fired.
local function TankSignal()
    local me = Me()
    if me.role then return me.role == "tank", "talents" end
    if UnitGroupRolesAssigned then
        local ok, r = pcall(UnitGroupRolesAssigned, "player")
        if ok and Clean(r) == "TANK" then return true, "the group's roles" end
    end
    if me.shield then return true, "a shield" end
    return false, "nothing"
end

local function IAmTank()
    return (TankSignal())
end

local function BuffEnabled(def)
    local v = BW.db.disabled[def.key]
    if v ~= nil then return not v end          -- the player decided: that wins either way
    if def.tankOnly then return IAmTank() end  -- otherwise only while you are the tank
    return def.default ~= false
end
BW.BuffEnabled = BuffEnabled

-- Distance, and what we no longer do with it.
--
-- BuffWarden does not decide whether a spell will reach. It used to, three times over, and it was
-- wrong in the one direction that costs the player something: UnitInRange is documented with
-- SecretReturns on this client, so its answer comes back hidden more often than not, the fallback
-- measured a real distance and called it "not in casting range", and the button went dead. Blizzard's
-- own raid frames were drawing the same man at full alpha, in range, in the moment our row said he was
-- too far away to touch. The client's frames get a real answer; addons get it cleaned.
--
-- So the client decides, at click time, with information we do not have. That is cheap: a failed range
-- check does not start the cast - no global cooldown, no mana, just the red message - while guessing
-- wrong costs a button that does nothing at all. A button that might fail beats one greyed out for no
-- reason, which is what the comment on the old spell-range check said before we ignored it at every
-- site that used it.
--
-- Distance keeps two honest jobs, and neither of them is a refusal:
--   ORDER    nearest ten-yard band first, group order inside the band, so a paladin working down the
--            row starts with whoever he is standing next to. Bands rather than metres on purpose:
--            `order` exists so the queue doesn't jump about, and a sort by the metre would reshuffle
--            it every step anyone took.
--   THE LIST `ignoreFar` leaves out someone in another part of the zone. That is a statement about who
--            is worth listing, not about whether a spell would land, and the setting says so.
-- Both fail towards "they're here": an unreadable position means the nearest band, and never means far
-- away. That direction is the whole lesson of this file - nil is "we don't know", never "no".
local FAR_OUT, FAR_IN, FAR_DELAY = 200, 150, 10   -- yards out, yards back in, seconds before dropping
local BAND = 10                                    -- yards per ordering band
local ELSEWHERE = 999                              -- the band for another map: last, if listed at all
local farSince = {}                                -- [name] = when it first looked far

-- [name] = the blessing WE last put on them. The game does not always say who cast an aura -
-- Blizzard's own nameplate code guards against `sourceUnit` being nil - and without a caster the only
-- thing we could check was whether the blessing sitting there is the one our own rules would pick. So
-- a paladin who put Might on himself by hand while the rules wanted Wisdom was asked for Wisdom again
-- the moment the two-second "just did it" mark ran out: he had buffed himself and the row would not
-- let go. We know perfectly well what we cast, so remember it. Pruned with the group, in ScanGroup.
local myBlessing = {}

local function Yards(unit)
    if not (LIB and LIB.Distance and LIB.MyPosition and C_Map and C_Map.GetPlayerMapPosition) then return nil end
    local myMap, myX, myY = LIB.MyPosition()
    if not myMap then return nil end
    local theirMap = C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit(unit)
    if not theirMap then return nil end
    local pos = Clean(C_Map.GetPlayerMapPosition(theirMap, unit))
    if not pos then return nil end
    local x, y = pos:GetXY()
    if not x or (x == 0 and y == 0) then return nil end
    return LIB.Distance(myMap, myX, myY, theirMap, x, y), theirMap ~= myMap
end

-- Where a groupmate sits in the order, and whether they are far enough off to leave out of the list
-- altogether. Never whether a spell will reach them.
local function Reach(unit, name)
    if UnitIsUnit(unit, "player") then return 0, false end

    local yards, otherMap = Yards(unit)
    if not yards then
        -- A different map is the one thing that still means far without a distance. Anything else
        -- unreadable means we know nothing, and nothing is not "far away": that conflation is what
        -- put a paladin's own party out of reach while they stood on top of him.
        if otherMap then return ELSEWHERE, true end
        farSince[name] = nil
        return 0, false
    end

    local band = math.floor(yards / BAND)
    if yards <= (farSince[name] and FAR_IN or FAR_OUT) then farSince[name] = nil return band, false end
    -- Hysteresis on the LIST only: someone hovering at the edge shouldn't flicker in and out of it.
    local since = farSince[name]
    if not since then farSince[name] = GetTime() return band, false end
    return band, (GetTime() - since >= FAR_DELAY)
end

local FALLBACK_ICON = "Interface\\Icons\\INV_Misc_QuestionMark"

local function ShortName(full)
    if LIB and LIB.ShortName then return LIB.ShortName(full) end
    return (full or "?"):match("^[^-]+") or full
end

-- Who the row is about: "you" for yourself, the whole name for anyone else, class-coloured either
-- way. There is one of these under the row rather than one under every icon, so there is room for a
-- Forever name in full - every one of them is two words now, and the slot under a 36-pixel button was
-- about seven characters, so five icons each showed a clipped prefix. "Duplo Bonk" and "Duplo Lasse"
-- both clipped to "Duplo...", which threw away the surname the game had just started giving us.
--
-- The player is "you" and not the character name because the row used to name the same person two
-- different ways at once, which is what made a paladin read one row as three different people.
local function RowName(m)
    if m.isMe then
        local you = "you"
        if LIB and LIB.ClassColor then return "|c" .. LIB.ClassColor(m.class) .. you .. "|r" end
        return you
    end
    return (LIB and LIB.ColorName(m.name, m.class)) or ShortName(m.name)
end

-- What the next cast costs and how many of them your mana holds. Both halves are readable on this
-- client: the cost from C_Spell.GetSpellPowerCost, and your own mana from UnitPower - which is
-- documented secret while power is restricted, so it is cleaned and nil means we say nothing rather
-- than guess.
--
-- Information, never a gate. Refusing a click because our arithmetic says you are a little short is
-- the same mistake we just finished removing for range: the game refuses by itself, for free, at the
-- moment of the click, and it is never wrong about it. What the game will not tell a paladin is
-- whether he can get through the group in front of him, so that is the only thing this answers.
local function ManaFor(spell)
    if not (C_Spell and C_Spell.GetSpellPowerCost and Enum and Enum.PowerType) then return nil end
    local mana = Enum.PowerType.Mana
    local ok, costs = pcall(C_Spell.GetSpellPowerCost, spell)
    if not ok or type(costs) ~= "table" then return nil end
    local cost
    for _, c in ipairs(costs) do
        if Clean(c.type) == mana then cost = Clean(c.cost) end
    end
    if not cost or cost <= 0 then return nil end     -- free, or nothing we could read
    local have = Clean(UnitPower("player", mana))
    if not have then return nil end
    return math.floor(have / cost), cost
end

local function FmtTime(s)
    if s >= 60 then return ("%dm"):format(math.floor(s / 60 + 0.5)) end
    return ("%ds"):format(math.floor(s))
end

local function FmtLong(s)
    s = math.floor(s)
    if s >= 60 then return ("%dm %02ds"):format(math.floor(s / 60), s % 60) end
    return ("%ds"):format(s)
end

-- When does a buff count as running out? The setting (5 minutes by default), but for a short buff at
-- most a tenth of its duration (never under a minute), so a 10-minute self-buff isn't orange half the time.
local function Expiring(a, short)
    if a.left == math.huge then return false end
    if short then
        -- short buffs scale from their own duration (e.g. 3-minute Battle Shout -> 18 s); unknown -> warnMin
        local warn = (a.dur and a.dur > 0) and a.dur * (short.warnPct or 0.1) or 0
        return a.left <= math.max(short.warnMin or 10, warn)
    end
    local warn = BW.db.threshold
    if a.dur and a.dur > 0 then warn = math.min(warn, math.max(60, a.dur * 0.1)) end
    return a.left <= warn
end

-- Well Fed is eaten, not cast. AutoFeed keeps a macro pointed at the best food in your bags, so when
-- it is installed the icon can use it; without it the icon is a reminder and nothing more.
local function FoodMacro()
    local name = (type(AutoFeedDB) == "table" and AutoFeedDB.macroName) or "AutoFeed"
    if GetMacroIndexByName and GetMacroIndexByName(name) ~= 0 then return name end
    return nil
end

-- Food, from AutoFeed, which is the only addon that knows what is in the bags and what the player
-- has said about it. There are TWO questions and they are not the same one:
--
--   BuffFood()        what they OWN that would make them Well Fed
--   EatableBuffFood() what they are WILLING to use (it respects "don't touch buff food" and the
--                     exclude list)
--
-- Collapsing them is not a tidy-up, it is the bug: a player who was saving buff food for a raid was
-- told to eat it, because owning some was read as permission to spend it. Owning decides whether the
-- row is relevant at all; willingness decides whether we may suggest eating. See the three states
-- where the entry is built.
--
-- Both answer the same three ways: an itemID, false for "looked, and there is none", or nil for "no
-- opinion yet". Only an explicit false is an answer - nil means we don't know, never "there is
-- none", or Well Fed would blink away in the seconds before AutoFeed's first scan and vanish for
-- good if that scan never ran. Same rule as a secret value.
--
-- An older AutoFeed has no EatableBuffFood, and a missing function answers nil, so it behaves exactly
-- as it did before this existed. Without AutoFeed at all, both are nil for ever and so does
-- BuffWarden: we cannot see the bags ourselves, and guessing would be worse than asking.
local function AskFood(which)
    if not (LIB and LIB.GetData) then return nil end
    local data = LIB.GetData("AutoFeedConsumables")
    if type(data) ~= "table" or type(data[which]) ~= "function" then return nil end
    local ok, id = pcall(data[which])       -- another addon's code: its bug must not break our bar
    if not ok then return nil end
    return id
end

-- ---------------------------------------------------------------------------
-- Weapon buffs (temporary enchants)
-- ---------------------------------------------------------------------------
-- These are item state, not auras, so they have none of the secret-aura restrictions: they can be read
-- in combat, which makes them the one thing BuffWarden can still tell you mid-fight.
local LAST_BAG = NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_BAG_SLOTS or 4
local WEAPON_WARN = 180      -- seconds left that count as running out (a stone lasts 30 minutes)
local WEAPON_SLOTS = {
    { slot = 0, inv = 16, key = "weaponmain", label = "Main hand" },
    { slot = 1, inv = 17, key = "weaponoff",  label = "Off hand" },
}

-- What is on this weapon: { left = seconds, icon = fileID } - left 0 means nothing on it - plus the
-- two coats a rogue keeps apart: .poison and .other, each { left, icon, id, slot } or nil.
-- nil means the slot has nothing to say (no such weapon slot, or the call isn't there).
local function WeaponEnchant(slot)
    if not (C_Item and C_Item.GetWeaponEnchantInfo) then return nil end
    local ok, list = pcall(C_Item.GetWeaponEnchantInfo, slot)
    if not ok or type(list) ~= "table" then return nil end
    local state = { left = 0 }
    -- The call returns one row per enchant slot, so we look at every row that has something on it
    -- rather than taking the first. `left`, `icon` and `kind` stay the first such row, which is what
    -- every class but the rogue reads; `poison` and `other` sort each row by its enchant ID
    -- (BW.POISON_ENCHANTS says why the ID and not the type).
    for _, e in ipairs(list) do
        if Clean(e.hasEnchant) then
            local left = (Clean(e.timeLeft) or 0) / 1000
            local icon, id = Clean(e.enchantIconID), Clean(e.enchantID)
            if state.left <= 0 then
                state.left, state.icon, state.kind = left, icon, Clean(e.enchantType)
            end
            local place = id and BW.POISON_ENCHANTS[id]
            local part = { left = left, icon = icon, id = id, slot = place }
            if place then state.poison = state.poison or part else state.other = state.other or part end
        end
    end
    return state
end

-- The weapon in this slot, if it can take a buff at all: no shields, no held items, no fishing poles.
local function EquippedWeapon(inv)
    local id = GetInventoryItemID("player", inv)
    if not id then return nil end
    local _, _, _, _, _, classID, subClassID = C_Item.GetItemInfoInstant(id)
    if classID ~= 2 or subClassID == BW.FISHING_POLE_SUBCLASS then return nil end
    return id, subClassID
end

-- The best stone or oil in the bags for this weapon. Stones are matched to the weapon type (blades get
-- sharpened, blunt weapons weighted); oils fit anything, so the preference decides between them.
local enhancerCache = {}       -- [subclass|preference] = item or false; dropped when the bags change

local poisonCache = {}         -- .list = the poisons you can use; same reason, same lifetime

function BW.ForgetEnhancers()
    wipe(enhancerCache)
    wipe(poisonCache)
end

-- Every poison in the bags that you can put on a weapon: the strongest rank of each kind your level
-- allows, in the row's order (BW.POISON_ORDER). One bag walk answers every question about poisons.
-- The level check is the same one the mage scrolls have: a rank you cannot use yet is an icon you
-- cannot act on.
local function CarriedPoisons()
    local cached = poisonCache.list
    if cached then return cached end
    local level = UnitLevel("player") or 1
    local byKind = {}
    for bag = 0, LAST_BAG do
        for slot = 1, (C_Container.GetContainerNumSlots(bag) or 0) do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            local id = info and Clean(info.itemID)
            local e = id and BW.POISONS[id]
            if e and (e.level or 1) <= level then
                local have = byKind[e.kind]
                if not have or e.rank > have.rank then
                    byKind[e.kind] = { id = id, kind = e.kind, rank = e.rank }
                end
            end
        end
    end
    local list = {}
    for _, kind in ipairs(BW.POISON_ORDER) do
        if byKind[kind] then list[#list + 1] = byKind[kind] end
    end
    poisonCache.list = list
    return list
end

local function BestEnhancer(subClassID)
    local want = BW.WEAPON_KIND_BY_SUBCLASS[subClassID]
    local myClass = MyClass()
    local pref = BW.db.weaponPref
    -- Walking every bag slot is far too much work to repeat several times a second.
    local cacheKey = tostring(subClassID) .. "|" .. tostring(pref)
    local cached = enhancerCache[cacheKey]
    if cached ~= nil then return cached or nil end
    local wantOil = pref == "oil" or (pref ~= "stone" and BW.MANA_CLASSES[myClass] and true or false)
    local best, bestScore
    for bag = 0, LAST_BAG do
        for slot = 1, (C_Container.GetContainerNumSlots(bag) or 0) do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            local id = info and Clean(info.itemID)
            local e = id and BW.WEAPON_ENHANCERS[id]
            if e and (e.kind == want or e.kind == "oil") then
                local score = e.rank + (((e.kind == "oil") == wantOil) and 100 or 0)
                if not bestScore or score > bestScore then
                    bestScore = score
                    best = { id = id, kind = e.kind }
                end
            end
        end
    end
    enhancerCache[cacheKey] = best or false
    return best
end

-- The best scroll of one family in your bags, honouring the player's choice and their level.
--
-- Shares enhancerCache, which is wiped on every bag change, so one `ForgetEnhancers` still covers
-- everything that walks a bag. The key carries the family so the two cannot read each other's answer.
--
-- The LEVEL CHECK is not politeness: a scroll you cannot use yet is not an answer, and offering one
-- would be the same mistake as the old range gate - an icon you cannot act on. `pref` naming a scroll
-- you are not carrying falls back to the best you have rather than going silent, the way the poisons
-- already do, because "you asked for Manablade and have none" is still worth an icon.
local function BestScroll(family, tbl, pref)
    if pref == "none" then return nil end
    local key = "scroll:" .. family .. "|" .. tostring(pref)
    local cached = enhancerCache[key]
    if cached ~= nil then return cached or nil end
    local level = UnitLevel("player") or 1
    local best, bestRank, wanted
    for bag = 0, LAST_BAG do
        for slot = 1, (C_Container.GetContainerNumSlots(bag) or 0) do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            local id = info and Clean(info.itemID)
            local e = id and tbl[id]
            if e and e.rank <= level then
                if pref ~= "auto" and e.name == pref then
                    wanted = { id = id, name = e.name, rank = e.rank }
                elseif not bestRank or e.rank > bestRank then
                    bestRank = e.rank
                    best = { id = id, name = e.name, rank = e.rank }
                end
            end
        end
    end
    local answer = wanted or best
    enhancerCache[key] = answer or false
    return answer
end

-- Am I carrying a particular scroll? Only the settings page asks, to grey out a choice you have run
-- out of, so it walks the bags itself rather than going through the cache - which is keyed by
-- preference and would answer about a different scroll.
local function Carrying(tbl, name)
    for bag = 0, LAST_BAG do
        for slot = 1, (C_Container.GetContainerNumSlots(bag) or 0) do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            local id = info and Clean(info.itemID)
            local e = id and tbl[id]
            if e and e.name == name then return true end
        end
    end
    return false
end
function BW.CarryingImbue(name) return Carrying(BW.MAGE_IMBUES, name) end
function BW.CarryingFamiliar(name) return Carrying(BW.MAGE_FAMILIARS, name) end

-- The poison to coat a hand with again: the kind on it now (its enchant ID says which), the strongest
-- rank of that kind you carry; else the first poison in the row's order. The in-combat button is armed
-- before the pull and can't change in the fight, so it should keep the hand as the player set it up.
local function PoisonFor(enchantID)
    local list = CarriedPoisons()
    local kind = enchantID and BW.POISON_KIND_BY_ENCHANT[enchantID]
    if kind then
        for _, p in ipairs(list) do
            if p.kind == kind then return p end
        end
    end
    return list[1]
end

-- What we'd offer for this weapon slot, or nil when there is nothing to say.
-- `side` is for a rogue, whose hand has two coats: "poison" reads and offers the poison, "stone" the
-- stone or oil beside it. Every other class leaves it nil and reads whatever is on the weapon.
-- `window` is how much time left still counts as worth an entry: WEAPON_WARN for the bar and the
-- readout, longer for the in-combat buttons, which have to exist before the coat runs low.
local function WeaponEntry(w, side, window)
    local itemID, subClassID = EquippedWeapon(w.inv)
    if not itemID then return nil end
    local full = WeaponEnchant(w.slot)
    if not full then return nil end
    local myClass = MyClass()
    if myClass == "ROGUE" and side ~= "stone" then side = "poison" end
    local state = full
    if side == "poison" then
        state = full.poison or { left = 0 }
    elseif side == "stone" then
        -- Occult and the other effect-54 poisons sit in the stone's own place: no room for a stone.
        if not full.other and full.poison and full.poison.slot == "temp" then return nil end
        state = full.other or { left = 0 }
    end
    local missing = state.left <= 0
    local expiring = (not missing) and state.left <= WEAPON_WARN and state.left or nil
    if not missing and state.left > (window or WEAPON_WARN) then return nil end

    local imbue, item, none
    if myClass == "SHAMAN" and w.slot == 0 then
        -- A shaman imbues the weapon with a spell. The imbue goes on the main hand, so only that one.
        local pref = BW.db.imbuePref
        imbue = (pref ~= "auto" and Knows(pref) and pref) or FirstKnown(BW.SHAMAN_IMBUES)
    elseif myClass == "MAGE" and w.slot == 0 then
        -- Forever's mage imbue scrolls go on the main hand, like a shaman's imbue - but they come out
        -- of the bag rather than being cast, so they travel the item path and not the spell one.
        item = BestScroll("imbue", BW.MAGE_IMBUES, BW.db.mageImbuePref)
        if not item and BW.db.mageImbuePref == "none" then return nil end
    elseif side == "stone" then
        -- A rogue's stone, beside the poison rather than instead of it. Only one that fits the blade.
        item = BestEnhancer(subClassID)
        if not item then return nil end
        none = "no stone or oil"
    elseif side == "poison" then
        -- On the bar a rogue's poisons are a row of their own (PoisonEntries), and which one goes
        -- on which hand is the click's choice. What is left here is the in-combat readout's picture
        -- for a bare hand. No poison carried is no entry: the stone is its own side now, never a
        -- stand-in for the poison.
        local pref = (w.slot == 0) and BW.db.poisonMain or BW.db.poisonOff
        if pref == "none" then return nil end
        item = PoisonFor(state.id)
        if not item then return nil end
        none = "no poison"
    end
    if not imbue and not item then item = BestEnhancer(subClassID) end
    if not imbue and not item then return nil end   -- nothing usable: never nag

    -- One rule for the picture, used by the bar and by the in-combat readout alike, so it doesn't
    -- change when the fight starts: nothing on the weapon -> the icon of what we would put on;
    -- something on it and running out -> that enchant's own icon, since that is what's counting down.
    local icon
    if missing then
        icon = (imbue and C_Spell.GetSpellTexture(imbue))
            or (item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(item.id))
    else
        icon = state.icon
    end
    local itemName = item and (C_Item.GetItemNameByID and C_Item.GetItemNameByID(item.id))
    return {
        key = w.key, mode = "weapon", slot = w, side = side, expiring = expiring,
        spell = imbue or itemName or "Weapon buff",
        imbue = imbue, item = item, itemName = itemName,
        left = state.left, missing = missing,
        icon = icon or FALLBACK_ICON,
        label = w.label, none = none,
    }
end

-- A rogue's poisons on the bar: one icon per poison you carry, the same set on both hands, because
-- which poison goes where is a choice and the click is where it is made. Left-click coats the main
-- hand, right-click the off hand. The row stays until every hand you watch has a poison on it - a
-- hand running out still counts as wanting one. Only the POISON on a hand counts: a stone beside it
-- is the other coat (WeaponEnchant), and it has its own icon from WeaponEntry(w, "stone").
--
-- nil when you carry no poison you can use, an empty list when every watched hand is poisoned.
-- Neither says anything about stones any more.
local function PoisonEntries()
    local list = CarriedPoisons()
    if #list == 0 then return nil end
    local hands, wanted, bare, soonest = {}, false, false, nil
    for _, w in ipairs(WEAPON_SLOTS) do
        local full = EquippedWeapon(w.inv) and WeaponEnchant(w.slot)
        if full then
            local state = full.poison or { left = 0 }
            local pref = (w.slot == 0) and BW.db.poisonMain or BW.db.poisonOff
            local h = { label = w.label, left = state.left, missing = state.left <= 0 }
            h.expiring = (not h.missing) and state.left <= WEAPON_WARN and state.left or nil
            h.wanted = pref ~= "none" and (h.missing or h.expiring ~= nil)
            if h.wanted then
                wanted = true
                if h.missing then
                    bare = true
                elseif not soonest or h.expiring < soonest then
                    soonest = h.expiring
                end
            end
            hands[w.slot] = h
        end
    end
    if not wanted then return {} end
    local out = {}
    for _, p in ipairs(list) do
        local name = C_Item.GetItemNameByID and C_Item.GetItemNameByID(p.id)
        out[#out + 1] = {
            key = "poison:" .. p.kind, mode = "poison", item = p, itemName = name,
            spell = name or "Poison", hands = hands,
            -- A countdown only while no hand is bare: a clock over an icon whose other hand is
            -- empty would say "not urgent" about the urgent one.
            expiring = (not bare) and soonest or nil,
            icon = (C_Item.GetItemIconByID and C_Item.GetItemIconByID(p.id)) or FALLBACK_ICON,
        }
    end
    return out
end

-- The weapon icons on the bar. Item state, not auras, so Refresh asks for these alone while auras are
-- secret outside combat - in a battleground, all the time. Before, the whole bar went blank there and the
-- poisons and stones went with it, though nothing about them was hidden (the owner, 2026-12-08).
function BW.WeaponBarEntries()
    local entries = {}
    if not BW.db.weaponBuffs then return entries end
    if MyClass() == "ROGUE" then
        -- Both coats, side by side: the poison row, and a stone for each hand that has none. A
        -- rogue with no poison yet (below 20) gets the stones alone, as before.
        for _, e in ipairs(PoisonEntries() or {}) do entries[#entries + 1] = e end
        for _, w in ipairs(WEAPON_SLOTS) do
            local e = WeaponEntry(w, "stone")
            if e then entries[#entries + 1] = e end
        end
    else
        for _, w in ipairs(WEAPON_SLOTS) do
            local e = WeaponEntry(w)
            if e then entries[#entries + 1] = e end
        end
    end
    return entries
end

-- The weapon entries the in-combat readout shows and the self-test counts: one per hand, and for a
-- rogue two, because the poison and the stone are separate coats with separate clocks.
local function WeaponReadout()
    local out, rogue = {}, MyClass() == "ROGUE"
    for _, w in ipairs(WEAPON_SLOTS) do
        local e = WeaponEntry(w, rogue and "poison" or nil)
        if e then out[#out + 1] = e end
        if rogue then
            e = WeaponEntry(w, "stone")
            if e then out[#out + 1] = e end
        end
    end
    return out
end

-- Every aura name BuffWarden cares about, and the instance IDs of those auras as last seen, so an
-- aura event about anything else (debuffs, procs, trinkets) can be ignored without a rescan.
local watchedNames
local watchedIDs = {}
local function IsWatchedName(name)
    if not watchedNames then
        watchedNames = {}
        for _, def in ipairs(BW.BUFFS) do
            for _, n in ipairs(def.names) do watchedNames[n] = true end
        end
    end
    return watchedNames[name]
end

-- Addon restrictions (combat, encounters, restricted maps...) make aura data secret, and on this client
-- asking for a secret aura is a Lua error for addon code, not a secret value. So we ask first, and while
-- auras are secret BuffWarden doesn't look at all.
local function AurasSecret()
    return C_Secrets and C_Secrets.ShouldAurasBeSecret and C_Secrets.ShouldAurasBeSecret() or false
end

local function AuraIndexSecret(unit, i)
    return C_Secrets and C_Secrets.ShouldUnitAuraIndexBeSecret
        and C_Secrets.ShouldUnitAuraIndexBeSecret(unit, i, "HELPFUL") or false
end

-- All helpful auras on a unit, by name: { left = seconds or math.huge, source = unit or nil (unknown) }.
-- Second return: true when some aura couldn't be read (secret), so this unit's buffs are unknown.
local function ReadAuras(unit)
    local out, unreadable = {}, false
    if AurasSecret() then return out, true end
    local now = GetTime()
    for i = 1, 60 do
        local a
        if AuraIndexSecret(unit, i) then
            unreadable = true            -- skip it, but keep going: later indexes may be readable
        else
            a = C_UnitAuras.GetAuraDataByIndex(unit, i, "HELPFUL")
            if not a then break end
        end
        local name = a and Clean(a.name)
        if not a then
            -- secret index, already noted
        elseif not name then
            unreadable = true
        else
            local exp = Clean(a.expirationTime) or 0
            out[name] = {
                dur = Clean(a.duration),
                left = (exp > 0) and (exp - now) or math.huge,
                source = Clean(a.sourceUnit),
                icon = Clean(a.icon),
            }
            local id = Clean(a.auraInstanceID)
            if id and IsWatchedName(name) then watchedIDs[id] = true end
        end
    end
    return out, unreadable
end

-- The first matching aura that still has enough time left. Returns found, secondsLeftIfExpiring.
local function HasBuff(auras, names, short)
    local best
    for _, n in ipairs(names) do
        local a = auras[n]
        if a then
            if not Expiring(a, short) then return true end
            best = math.max(best or 0, a.left)
        end
    end
    return false, best
end

-- Your target, when a blessing's left click may go to it: a friendly player who is alive, is not you,
-- and is not in your group, out in the world. nil for nobody, for anybody else, and for a target we
-- cannot read, so then the buttons do what they always did.
--
-- Players only. A blessing that quietly went to the innkeeper you just spoke to is the accident the
-- explicit units were put in to stop.
--
-- Not a groupmate and not inside an instance (the owner, 2026-11-29: "burde ikke funke i dungeons osv
-- eller på party members, da har vi vanlige funksjonalitet"). In a group the row already has a queue
-- and a name under it, and a second paladin gets his other blessing by the second-choice rule, so a
-- target there only took the row away from its job. For a day a groupmate took every click.
local function BlessableTarget()
    if Clean(IsInInstance()) ~= false then return nil end   -- dungeon, raid, battleground, or unknown
    if not Clean(UnitExists("target")) then return nil end
    if not Clean(UnitIsPlayer("target")) or not Clean(UnitCanAssist("player", "target")) then return nil end
    if Clean(UnitIsDeadOrGhost("target")) ~= false or Clean(UnitIsUnit("target", "player")) ~= false then
        return nil
    end
    local party, raid = UnitInParty("target"), UnitInRaid("target")
    if issecretvalue and (issecretvalue(party) or issecretvalue(raid)) then return nil end
    if party or raid then return nil end   -- a groupmate: the ordinary row
    local name = Clean(GetUnitName("target", true))
    if not name then return nil end
    local _, class = UnitClass("target")
    return { name = name, class = Clean(class) }
end

-- Would the click's [@target,help,nodead] clause win right now? The same test the game makes when the
-- macro runs, asked again for the tooltip and the mark because in combat the target can change after
-- the button was set up.
local function TargetTakesIt()
    return Clean(UnitExists("target")) and Clean(UnitCanAssist("player", "target"))
        and Clean(UnitIsDeadOrGhost("target")) == false
end

-- The player you have targeted, with their buffs read, or nil. This is what brings the blessing row up
-- for somebody you pass on the road - the owner's "buffe folk når man løper forbi" - and the buffs are
-- read so the row can show which blessings they already carry (2026-11-28). Never a groupmate, and never
-- inside an instance: see BlessableTarget.
-- Through ReadAuras, so a secret aura makes them `unreadable` and nothing is marked, never "has none".
local function RowTarget()
    local t = BlessableTarget()
    if not t then return nil end
    t.unit = "target"
    t.auras, t.unreadable = ReadAuras("target")
    return t
end

-- ---------------------------------------------------------------------------
-- Group scan
-- ---------------------------------------------------------------------------
local function GroupUnits()
    local units = {}
    if IsInRaid() then
        for i = 1, GetNumGroupMembers() do units[#units + 1] = "raid" .. i end
    else
        units[1] = "player"
        for i = 1, GetNumSubgroupMembers() do units[#units + 1] = "party" .. i end
    end
    return units
end

-- Do we need anyone else's buffs, or only our own? Only two things look at a groupmate's auras: a group
-- buff (or blessing) WE can cast, and a talent buff we might ask for, which we only offer once someone
-- is seen carrying it. A rogue in a 40-man raid therefore reads one unit instead of forty.
local function NeedGroupAuras(providers, myClass)
    for _, def in ipairs(BW.BUFFS) do
        if BuffEnabled(def) then
            if (def.scope == "group" or def.scope == "blessing")
                and def.class == myClass and FirstKnown(def.cast) then return true end
            if def.talent and providers[def.class] then return true end
        end
    end
    return false
end

-- Everyone we can see: { unit, name, class, band, rank, auras }. Plus the online providers per class.
local function ScanGroup()
    local myClass = MyClass()
    local members, providers = {}, {}
    wipe(watchedIDs)
    local seen = {}

    -- First pass: who is here, which class, and how far away. No aura reads yet.
    for _, u in ipairs(GroupUnits()) do
        if UnitExists(u) and UnitIsConnected(u) then
            local _, class = UnitClass(u)
            local isMe = UnitIsUnit(u, "player")
            local name = GetUnitName(u, true) or u
            seen[name] = true
            local band, far = Reach(u, name)
            local skip = BW.db.ignoreFar and far
            if class and not isMe and not skip then
                providers[class] = providers[class] or {}
                table.insert(providers[class], u)
            end
            if not skip and not UnitIsDeadOrGhost(u) and (isMe or UnitIsVisible(u)) then
                members[#members + 1] = {
                    order = #members + 1,        -- group order, so the queue doesn't jump about
                    unit = isMe and "player" or u,
                    name = name,
                    class = class,
                    isMe = isMe,
                    band = band,   -- 0 = nearest, and 0 for anyone we cannot measure
                }
            end
        end
    end
    for name in pairs(farSince) do
        if not seen[name] then farSince[name] = nil end   -- left the group
    end
    for name in pairs(myBlessing) do
        if not seen[name] then myBlessing[name] = nil end
    end

    -- The one place distance decides anything: nearest band first, group order inside the band. Every
    -- queue in the addon is built by walking this list, so they all start with whoever is closest
    -- without any of them having to ask about distance again. `rank` is that final position, and it is
    -- what anything sorting a subset sorts by - sorting by `order` again would throw the bands away.
    table.sort(members, function(a, b)
        if a.band ~= b.band then return a.band < b.band end
        return a.order < b.order
    end)
    for i, m in ipairs(members) do m.rank = i end

    -- Second pass: auras, for ourselves always and for the others only when they matter.
    local others = NeedGroupAuras(providers, myClass)
    for _, m in ipairs(members) do
        if m.isMe or others then
            m.auras, m.unreadable = ReadAuras(m.unit)
        else
            -- not read, so never flagged as missing anything
            m.auras, m.unreadable = {}, true
        end
    end
    return members, providers
end

-- ---------------------------------------------------------------------------
-- Blessings: who gets which
-- ---------------------------------------------------------------------------
-- A paladin can keep one blessing on each person, so the question is never "is any blessing up" but
-- "is OURS up, and is it the one we would choose". BlessingFor answers the second half in order of
-- how much we trust the signal: what the player said, then what we know about ourselves, then the
-- group's roles, then the class default - and it returns the reason with the spell, so the tooltip
-- can always say why.
-- ---------------------------------------------------------------------------
local function Eligible(def, m)
    if def.who == "mana" then return BW.MANA_CLASSES[m.class] end
    return true
end

-- A tank is who the group has marked as one (right-click > Set Role, or the group finder), never who
-- we think looks like one: a warrior may be fury, and a shield has been wrong here before.
local function MarkedTank(unit)
    return UnitGroupRolesAssigned ~= nil and Clean(UnitGroupRolesAssigned(unit)) == "TANK"
end

-- For the settings, which say so when "the tank" is nobody at the moment.
function BW.AnyTankMarked()
    for _, u in ipairs(GroupUnits()) do
        if UnitExists(u) and MarkedTank(u) then return true end
    end
    return false
end

-- The saved choice is data: one of the choices, or everyone.
function BW.ThornsFor()
    local who = BW.db.thornsFor
    for _, choice in ipairs(BW.THORNS_CHOICES) do
        if who == choice then return who end
    end
    return "everyone"
end

-- Is this one of the people the caster wants the buff on? It narrows who WE remind ourselves to buff
-- and nothing else.
local function Wanted(def, m)
    if not def.choosesWho or m.isMe then return true end
    local who = BW.ThornsFor()
    if who == "everyone" then return true end
    if who == "self" then return false end
    if MarkedTank(m.unit) then return true end
    return who == "melee" and BW.MELEE_CLASSES[m.class] == true
end

-- The blessing this member should get from us, and why. Returns spell, reason - the reason goes in the
-- tooltip, so a choice you disagree with is visible and can be changed with /bwarden bless.
local function KindSpell(kind)
    local k = kind and BW.BLESSING_KINDS[kind]
    local spell = k and k.spell
    return (spell and Knows(spell)) and spell or nil
end

-- The blessings this paladin has actually trained, for the settings to offer. "auto" is always
-- there: it means "follow the rules", which works at any level.
function BW.KnownBlessingKinds()
    local out = { "auto" }
    for _, kind in ipairs(BW.BLESSING_ORDER) do
        if KindSpell(kind) then out[#out + 1] = kind end
    end
    return out
end

local function PrettyClass(class)
    return class and (class:sub(1, 1) .. class:sub(2):lower()) or "?"
end

local function BlessingFor(m)
    -- 1. What the player decided for this character, by full name.
    local spell = KindSpell(m.name and BW.db.blessFor[m.name])
    if spell then return spell, "you chose this for " .. ShortName(m.name) end

    -- 2. What the player decided for the whole class.
    spell = KindSpell(m.class and BW.db.blessForClass[m.class])
    if spell then return spell, "you chose this for every " .. PrettyClass(m.class) end

    -- 3. Kings to everyone, if that is what the player asked for.
    if BW.db.blessKings then
        spell = KindSpell("kings")
        if spell then return spell, "you asked for Kings for everyone" end
    end

    -- 4. Ourselves, where we are not guessing: we can read our own talents and our own spellbook.
    -- A paladin who has trained the healer talents wants Wisdom. Everyone else - tanking a dungeon
    -- or grinding alone - gets the same ladder a tank in the group gets: Kings, and Might until it
    -- is trained. There is no Sanctuary in this game, so 10% of every stat is the best a paladin can
    -- put on himself, and it would be odd to hand a groupmate's protection paladin Kings and
    -- ourselves Might for the same character.
    --
    -- Gear deliberately isn't used here: a shield would call a holy paladin a tank, and taking mana
    -- away from a healer is the one mistake with no upside.
    --
    -- Might is the better DAMAGE buff for a tanking paladin and we hand them Kings anyway, on
    -- purpose. Measured on a real level 20 protection paladin: 83 strength, attack power "212
    -- (206 +6)" with "Increased by Strength" in the tooltip, which is 83 x 2 exactly as
    -- chrclasses.AttackPowerPerStrength says for a PALADIN - the conversion differs by class, so
    -- this arithmetic is a paladin's and nobody else's (the per-class list is in Data.lua). Might rank 2 is +25 of that, about 12% more damage.
    -- Kings is +8 strength, so +16 attack power, about 7.5%, plus roughly 80 health and 45 mana.
    --
    -- So this rests on ONE argument, not two: not that Kings catches up on damage - it never does,
    -- for anyone, at any level - but that four percentage points of damage is a worse trade than
    -- 7-8% of a tank's health and the mana to keep Consecration up. Better one argument that holds
    -- than two where the second has to be true as well.
    if m.isMe then
        local me = BW.Me()
        -- Not healing: Kings if we have it, Might until then.
        local function NotHealing(why)
            local s = KindSpell("kings") or KindSpell("might")
            if s then return s, why end
        end
        if me.role == "healer" then
            spell = KindSpell("wisdom")
            if spell then
                return spell, ("%d points in %s, so you're healing"):format(me.spec.points, me.spec.name)
            end
        elseif me.role then
            local s, why = NotHealing(("%d points in %s, so mana isn't your first problem")
                :format(me.spec.points, me.spec.name))
            if s then return s, why end
        else
            -- No points spent yet, or the client won't say. The trained spells are the weaker
            -- signal, and the gear is no signal at all.
            local sign = FirstKnown(BW.PALADIN_HEALER_SIGNS)
            if sign then
                spell = KindSpell("wisdom")
                if spell then return spell, ("you trained %s, so you're healing"):format(sign) end
            end
            local s, why = NotHealing("nothing read about your talents, and you're the one swinging")
            if s then return s, why end
        end
    end

    -- 5. The role, when the group has given one (Forever has Set Role, and a groupmate's reads unhidden:
    -- measured in a city 2026-11-22). With none, the class defaults below carry the rule on their own.
    local role = m.unit and UnitGroupRolesAssigned and Clean(UnitGroupRolesAssigned(m.unit))
    if role == "TANK" then
        -- No Sanctuary in Forever, so a tank gets the next best thing.
        spell = KindSpell("kings") or KindSpell("might")
        if spell then return spell, "marked as tank in the group" end
    elseif role == "HEALER" then
        spell = KindSpell("wisdom")
        if spell then return spell, "marked as healer in the group" end
    end

    -- 6. The class default: what they want once we know it, otherwise what we can give them now.
    local byClass = m.class and BW.BLESSING_BY_CLASS[m.class]
    if byClass then
        spell = KindSpell(byClass.kind)
        if spell then return spell, byClass.why end
        -- Their blessing isn't trained yet, so work down the fallbacks. The reason is its own
        -- sentence rather than the class reason with a clause bolted on, which reads as nonsense
        -- ("hunters burn mana until you learn Wisdom"), and it says plainly that this is temporary.
        for _, kind in ipairs(byClass.fallback) do
            spell = KindSpell(kind)
            if spell then
                return spell, ("they want %s, which you haven't learned yet"):format(
                    (BW.BLESSING_KINDS[byClass.kind].spell):gsub("^Blessing of ", ""))
            end
        end
    end

    -- 7. Neither their blessing nor its fallback is trained yet: give them whatever we do have, and
    -- say so, rather than showing nothing and looking broken.
    for _, kind in ipairs(BW.BLESSING_ORDER) do
        spell = KindSpell(kind)
        if spell then return spell, "the only blessing you know that fits" end
    end
end

-- Blessings stack one per paladin, so another paladin's Kings never fills OUR slot on a target. This
-- asks only about our own blessing: is a blessing we cast on them, or - when the game won't say who cast
-- it - is the very spell we would cast already there? (Only then is ours there. Someone else's blessing
-- of the same kind is KindFromOther's question, below: ours would only replace it.)
-- Sacrifice, Freedom and Protection take the one-per-paladin slot too, so a target carrying one is
-- NOT missing our blessing, and we must never offer to overwrite it. See BLESSING_SITUATIONAL in
-- Data.lua for how that was settled and why their short durations need the exemption below: the
-- ordinary expiring test calls a 30-second aura expiring the moment it lands, so listing the names
-- without this would have changed nothing.
--
-- Worth remembering how long we failed to find this: the rule is written in plain words in the spell
-- description the game shows the player, and we spent two rounds looking for it in spellcategories,
-- spellclassoptions and spelllabel instead. Description text is data too.
--
-- Did we cast this blessing on them? The caster, when the game names one. When it doesn't: either it is
-- the blessing our rules would have picked, or it is the one we know we cast on this person - which is
-- the same evidence, one step older. Every rule below asks this one, so they cannot disagree.
local function CastByMe(m, n, a, mySpell)
    if a.source then return UnitIsUnit(a.source, "player") and true or false end
    return n == mySpell or myBlessing[m.name] == n
end

local function HasMyBlessing(m, mySpell)
    if m.unreadable then return true end
    for _, n in ipairs(BW.BLESSING_NAMES) do
        local a = m.auras[n]
        -- A situational blessing counts while it is simply there; only the ones we keep up get the
        -- "running out soon" test, or a Sacrifice would read as expiring from the moment it lands.
        if a and (BW.BLESSING_SITUATIONAL[n] or not Expiring(a)) and CastByMe(m, n, a, mySpell) then
            return true
        end
    end
    return false
end

-- One slot per paladin, but not one of each KIND per paladin: the same blessing from a second paladin
-- replaces the first rather than adding to it (Classic's rule; VERIFY.md asks it of Forever). So a
-- slot only helps with a kind the person does not already carry. The owner's screenshot, 2026-11-23:
-- two paladins at level 10, each with his own Might up, and each was told he was missing "a Blessing"
-- from the other - which at that level could only have been a second Might - while his own row
-- queued Might for the other one, which would only have replaced the other's own.
--
-- A Greater Blessing is its kind too. The names this is about:
local function KindNames(spell) return { spell, "Greater " .. spell } end

-- Someone else's blessing of this very kind on them, with time left: casting ours would only replace
-- it. Running out is the exception, because then renewing it is the job.
local function KindFromOther(m, spell)
    for _, n in ipairs(KindNames(spell)) do
        local a = m.auras[n]
        if a and not Expiring(a) and not CastByMe(m, n, a, spell) then return true end
    end
    return false
end

-- The kinds this person carries already, from anyone. Ours counts even while it runs out, since our
-- own row is already asking us to renew it; someone else's that is running out does not, because
-- renewing it is exactly what we would ask them for.
local function KindsCarried(m, mySpell)
    local carried = {}
    for kind, info in pairs(BW.BLESSING_KINDS) do
        for _, n in ipairs(KindNames(info.spell)) do
            local a = m.auras[n]
            if a and (not Expiring(a) or CastByMe(m, n, a, mySpell)) then carried[kind] = true end
        end
    end
    return carried
end

-- The blessing to give this person from US, now that another paladin may be blessing them too. Two
-- paladins means two different blessings (the owner, 2026-11-29: "to paladins betyr to forskjellige
-- blessings"), so when the kind our rules pick is already on them from someone else, ours would only
-- replace it - and the person used to be left out altogether. Now they get the next kind that does them
-- good: Kings for anyone, Wisdom only for a class with a mana bar, Might only for one that swings (never
-- a hunter: Might is melee attack power, see BLESSING_BY_CLASS). Nothing left to give: the first answer
-- stands, and the caller's KindFromOther keeps them out as before.
local SECOND_CHOICE = { "kings", "wisdom", "might" }
local function BlessingForUs(m)
    local spell, why = BlessingFor(m)
    if not spell or m.unreadable or not KindFromOther(m, spell) then return spell, why end
    local carried = KindsCarried(m, spell)
    for _, kind in ipairs(SECOND_CHOICE) do
        local s = KindSpell(kind)
        local fits = kind == "kings" or (kind == "wisdom" and BW.MANA_CLASSES[m.class])
            or (kind == "might" and BW.MELEE_CLASSES[m.class])
        if s and s ~= spell and fits and not carried[kind] then
            return s, ("%s is on them from another paladin, so %s"):format(
                (spell:gsub("^Blessing of ", "")), (s:gsub("^Blessing of ", "")))
        end
    end
    return spell, why
end

-- Could this paladin add a kind we don't carry yet? Their spellbook can't be read, so their level
-- stands in for it (BLESSING_KINDS.level). A level we can't read is "we don't know", which asks.
local function CanAddBlessing(unit, carried)
    local lvl = Clean(UnitLevel(unit))
    for kind, info in pairs(BW.BLESSING_KINDS) do
        if not carried[kind] and (not lvl or lvl <= 0 or lvl >= info.level) then return true end
    end
    return false
end

-- A blessing on us from someone else: another paladin's, or one of unknown caster that isn't the spell
-- we would cast ourselves. Returns count and the callers we could identify.
local function BlessingsFromOthers(m, mySpell)
    local count, from = 0, {}
    for _, n in ipairs(BW.BLESSING_NAMES) do
        local a = m.auras[n]
        -- Same rule as HasMyBlessing: another paladin's Sacrifice is their slot spent on us.
        if a and (BW.BLESSING_SITUATIONAL[n] or not Expiring(a)) then
            if not CastByMe(m, n, a, mySpell) then
                count = count + 1
                if a.source then from[#from + 1] = a.source end
            end
        end
    end
    return count, from
end

-- Groupmates of the buff's class who could plausibly cast it: high enough level, and for a talent,
-- only once someone in the group is seen carrying the buff.
local function Providers(def, list, members)
    if not list then return nil end
    if def.talent then
        local seen = false
        for _, m in ipairs(members) do
            for _, n in ipairs(def.names) do if m.auras[n] then seen = true end end
        end
        if not seen then return nil end
    end
    local out = {}
    for _, u in ipairs(list) do
        local lvl = Clean(UnitLevel(u))
        if not lvl or lvl <= 0 or lvl >= (def.minLevel or 1) then out[#out + 1] = u end
    end
    return #out > 0 and out or nil
end

-- Short buffs (Battle Shout) only when their own conditions hold: in a group, and enough of the power
-- they cost right now. Long buffs always pass.
local function ShortBuffAllowed(def)
    local sb = def.short
    if not sb then return true end
    if sb.groupOnly and not IsInGroup() then return false end
    if sb.power then
        local have = Clean(UnitPower("player", Enum.PowerType[sb.power == "RAGE" and "Rage" or sb.power]))
        if not have or have < (sb.cost or 0) then return false end
    end
    return true
end

local blessButtons = {}   -- declared here: SetStale below dims them too
local justBuffed = {}      -- [name] = when the optimistic "already done" mark expires
local retryFirst = {}      -- [name] = true: a cast that failed goes back to the FRONT of the queue

local function BuffedRecently(name)
    local until_ = justBuffed[name]
    if not until_ then return false end
    if GetTime() > until_ then justBuffed[name] = nil return false end
    return true
end

-- Nothing here while an aura is up. Only one can be, so with one running there is no job on this row
-- at all, and a button that sits there after the thing is done is precisely what gets read as "the
-- buff will not go away". Switching aura on purpose is what the spellbook is for.
--
-- With no aura up it is a real gap, and then you get one button per aura you have trained rather than
-- the one guess the addon used to make for you: which aura you want depends on what you are about to
-- do, and nothing we can read tells us that. They are all lit, because any of them is the fix.
--
-- Auras unreadable (in combat, or an encounter) means we cannot tell whether one is up - and that is
-- "we don't know", never "there is none", so the row stays out of it.
local function AuraPalette(def, me)
    if not me or me.unreadable then return {} end
    -- Any of them, trained or not: the buff is satisfied by whichever one is running.
    for _, name in ipairs(def.names) do
        if (HasBuff(me.auras, { name })) then return {} end
    end
    local out = {}
    for _, name in ipairs(def.names) do
        if FirstKnown({ name }) then
            out[#out + 1] = { aura = name, spell = name, def = def, targets = {} }
        end
    end
    return out
end

-- Does this person - your target outside the group, or the one named under the row - carry this kind of blessing already, from any paladin, with time
-- left? Then ours would only replace it, and the row frames that button red so you give another one.
-- Only what we could read is framed: a blessing hidden behind a secret aura is "we don't know", so it
-- is never framed - and one we did read is framed even if another one next to it was secret.
local function TargetHas(t, spell)
    if not t then return false end
    for _, n in ipairs(KindNames(spell)) do
        local a = t.auras[n]
        if a and not Expiring(a) then return true end
    end
    return false
end

-- { { kind, spell, targets = queue }, ... } in BLESSING_ORDER, one button per blessing you know.
-- `queue` is ONE list, the same table on every button: everyone waiting for a blessing from you,
-- nearest first, a failed cast at the front. Its head is the person named under the row, and every
-- button's click goes to them - which blessing is your choice (the owner, 2026-11-29: "under står
-- navnet på recipient og så velger man buff selv"). The rules still decide WHO is waiting; what they
-- would have given is kept on the member (`wants`, `why`) for the tooltip to suggest, nothing more.
-- `targeted` is the player outside your group you have targeted (RowTarget): they bring the row
-- up by themselves, because a click on it now goes to them.
local function BlessingPlan(members, targeted)
    local queue = {}
    for _, m in ipairs(members) do
        local spell, why = BlessingForUs(m)
        if spell and not HasMyBlessing(m, spell) and not KindFromOther(m, spell)
            and not BuffedRecently(m.name) then
            m.wants, m.why = spell, why
            queue[#queue + 1] = m
        end
    end
    -- Nobody needs anything: no blessing row at all.
    --
    -- Once somebody does, you get every blessing you know, all aimed at them, so the choice is yours.
    -- But when nobody is waiting it is not a palette, it
    -- is icons sitting on the bar after the job is done - and a solo paladin who had just blessed
    -- himself read exactly that as blessings that would not go away.
    -- He said so twice. Greying them was not enough; the honest answer is that there is nothing there.
    --
    -- This is a reversal: the row was made always-visible a few commits ago on the reasoning that a
    -- palette you cannot see is a palette you cannot use. That reasoning was mine and it was wrong
    -- about the common case, which is standing around with nothing to do.
    --
    -- Somebody you have targeted is the exception: choosing them is the
    -- job, and the row is how you do it.
    if #queue == 0 and not targeted then return {} end

    -- a cast that failed (out of range, immune, moving) is tried again first
    table.sort(queue, function(a, b)
        local ra, rb = retryFirst[a.name] and 1 or 0, retryFirst[b.name] and 1 or 0
        if ra ~= rb then return ra > rb end
        -- rank, not order: it already carries "nearest band first, group order inside it".
        return (a.rank or 0) < (b.rank or 0)
    end)

    -- Every blessing you know, all of them lit: none is "the right one" any more, so none is dimmed.
    -- The row used to split the group by what the rules picked - Kings for these, Wisdom for those -
    -- and grey out the blessings nobody was down for. The owner (2026-11-29): "i party når noen
    -- mangler buff så gjør vi ingen grå ... så velger man selv hvilke de skal få".
    local plan = {}
    for _, kind in ipairs(BW.BLESSING_ORDER) do
        local spell = KindSpell(kind)
        if spell then                      -- one button per blessing you actually know
            plan[#plan + 1] = {
                kind = kind, spell = spell, targets = queue,
                onTarget = TargetHas(targeted, spell) or nil,   -- the target has this kind already
            }
        end
    end
    return plan
end

-- ---------------------------------------------------------------------------
-- What is missing
-- ---------------------------------------------------------------------------
-- Builds the list of things to show. Each entry:
--   { key, def, mode = "cast"|"ask", spell, icon, targets = {member...}, target, providers = {unit...}, expiring }
function BW:Compute()
    local members, providers = ScanGroup()
    local myClass = MyClass()
    local me
    for _, m in ipairs(members) do if m.isMe then me = m end end
    local entries = {}
    -- Both halves of the row are built into locals and assigned at the end. BW.blessPlan used to be
    -- written straight from inside the loop, which meant that when the branch did not run - a paladin
    -- who knows no blessing yet, or a spell lookup that comes back empty while the client is still
    -- fetching it - the field kept its value from the previous pass and the aura buttons were appended
    -- to it AGAIN. Compute runs several times per refresh, so the row grew by one aura per call,
    -- without limit. The test that found it asked for one button and got three of the same aura.
    local blessPlan, auraPalette, blessTarget
    if not me then return entries end

    for _, def in ipairs(BW.BUFFS) do
        if BuffEnabled(def) then
            local mine = def.class == myClass and FirstKnown(def.cast)

            -- A DELIBERATE no-op, and it is worth saying that it is one: every branch below tests
            -- for a named scope and there is no trailing `else`, so a "tracking" def would fall out of
            -- this chain untouched with or without these three lines. Deleting them changes nothing,
            -- which a re-break proved - the suite noticed six other breaks and could not notice this.
            --
            -- It stays because this is where somebody looks to find out whether the bar handles
            -- tracking, and the answer has to be here rather than only in Data.lua: tracking is not a
            -- buff, it never expires so there is no "missing" to report, and turning it on is a
            -- function call rather than a cast, so it needs no secure button. UpdateTracking draws it.
            if def.scope == "tracking" then

            elseif def.scope == "food" then
                -- Three states, and the middle one is the whole point:
                --   owns nothing  -> no icon at all. An icon you cannot act on is just nagging.
                --   owns and will eat it -> the icon names the food, as before.
                --   owns but set it aside -> the icon STAYS and says so, without asking them to eat
                --      it. Hiding it would hide that the buff is missing; suggesting it would spend
                --      food they are saving. Showing that we know, and leaving the choice with them,
                --      is the only one of the three that is honest.
                local owned = AskFood("BuffFood")
                if not me.unreadable and owned ~= false then
                    local ok, left = HasBuff(me.auras, def.names)
                    if not ok then
                        local eatable = AskFood("EatableBuffFood")
                        entries[#entries + 1] = { key = def.key, def = def, mode = "food",
                            spell = "Well Fed", macro = FoodMacro(), expiring = left,
                            food = eatable or nil,
                            -- owns some, willing to use none: say so rather than nag
                            setAside = (eatable == false and owned and owned ~= false) or nil }
                    end
                end

            elseif def.scope == "familiar" then
                -- An ordinary self buff that is fixed from the bag rather than cast. The aura is on
                -- YOU - the summon targets a summon point, the stat aura targets the caster - so this
                -- needs no pet API; "is one out" is the same question as "is a buff up".
                -- `def.class == myClass`, NOT the `mine` above: that is class AND FirstKnown(cast),
                -- and cast is empty here on purpose - there is no spell to learn - so `mine` is nil for
                -- a mage too and this branch would never have run.
                if def.class == myClass and not me.unreadable and BW.db.familiarPref ~= "none" then
                    local up, left = HasBuff(me.auras, def.names)
                    local scroll = BestScroll("familiar", BW.MAGE_FAMILIARS, BW.db.familiarPref)
                    local expiring = up and left and left <= BW.db.threshold and left or nil
                    -- No scroll in the bag means no icon, exactly as with a weapon enhancer: an icon
                    -- you cannot act on is nagging, and these are consumables you run out of.
                    if scroll and (not up or expiring) then
                        entries[#entries + 1] = { key = def.key, def = def, mode = "item",
                            spell = scroll.name, item = scroll, expiring = expiring,
                            left = left, icon = (C_Item.GetItemIconByID
                                and C_Item.GetItemIconByID(scroll.id)) or BW.IconFor(def) }
                    end
                end

            elseif def.scope == "self" and def.palette and BW.db.blessRow
                and def.class == myClass then
                -- These go on the row instead of into the reminders, the same way blessings do when
                -- the row is on. Collected here and appended after the loop, so it does not matter
                -- which order BW.BUFFS happens to list them in.
                auraPalette = AuraPalette(def, me)

            elseif def.scope == "self" then
                if mine and not me.unreadable and ShortBuffAllowed(def) then
                    local ok, left = HasBuff(me.auras, def.names, def.short)
                    if not ok then
                        entries[#entries + 1] = { key = def.key, def = def, mode = "cast", spell = mine,
                            targets = { me }, target = me, expiring = left }
                    end
                end

            elseif def.scope == "group" then
                if mine then
                    local missing, expiring = {}, nil
                    for _, m in ipairs(members) do
                        if Eligible(def, m) and Wanted(def, m) and not m.unreadable then
                            local ok, left = HasBuff(m.auras, def.names)
                            if not ok then
                                missing[#missing + 1] = m
                                if m.isMe then expiring = left end
                            end
                        end
                    end
                    if #missing > 0 then
                        entries[#entries + 1] = { key = def.key, def = def, mode = "cast", spell = mine,
                            targets = missing, target = missing[1], expiring = expiring }
                    end
                elseif not def.noAsk and Eligible(def, me) and not me.unreadable then
                    local who = Providers(def, providers[def.class], members)
                    local ok, left = HasBuff(me.auras, def.names)
                    if who and not ok then
                        entries[#entries + 1] = { key = def.key, def = def, mode = "ask", spell = def.cast[1],
                            providers = who, expiring = left }
                    end
                end

            elseif def.scope == "blessing" then
                -- Three cases, and the third one is why the other two are written out separately.
                --
                -- The blessing row is a QUEUE, and a queue is only worth anything if the head of it
                -- is somebody you can actually reach. In a party that holds: five people, all of them
                -- normally within arm's length, and `C_Map.GetPlayerMapPosition` can order them by
                -- distance if it has to. In a raid it does not hold at all, and not because we got it
                -- wrong - the client's own documentation says GetPlayerMapPosition "only works for the
                -- player and party members". So in a forty-man there are no positions, every member
                -- lands in the nearest band, and the queue is raid order: raid1, raid2, raid3. Click
                -- Might and it casts at whoever is third on the roster, who is usually across the
                -- room. The user's words: "masse muligheter men bare halvparten funker".
                --
                -- So the ordering worked where it was not needed and failed where it was the only
                -- thing that mattered. Rather than pretend, a raid gets one icon that COUNTS. It
                -- carries no cast action at all, which is deliberate: a queue we cannot order is not
                -- something to hand a click to, and the tooltip says so instead of failing quietly.
                local mine = def.class == myClass and FirstKnown(def.cast)
                if mine and BW.db.blessRow and not IsInRaid() then
                    blessTarget = RowTarget()
                    blessPlan = BlessingPlan(members, blessTarget)
                elseif mine then
                    local missing = {}
                    for _, m in ipairs(members) do
                        local spell = BlessingForUs(m)
                        if not HasMyBlessing(m, spell) and not (spell and KindFromOther(m, spell)) then
                            missing[#missing + 1] = m
                        end
                    end
                    if #missing > 0 then
                        -- The nearest one who needs it, because the list is already in that order.
                        local target = missing[1]
                        local spell, why = BlessingForUs(target)
                        entries[#entries + 1] = { key = def.key, def = def,
                            mode = IsInRaid() and "count" or "cast",
                            spell = spell, why = why, targets = missing, target = target }
                    end
                end
                -- From the other paladins: one blessing from each of them, but only of a kind you don't
                -- carry yet, so a paladin is asked only when he could have trained one (KindsCarried).
                local pals = Providers(def, providers.PALADIN, members)
                if pals and not me.unreadable then
                    local mySpell = myClass == "PALADIN" and BlessingFor(me) or nil
                    local have, from = BlessingsFromOthers(me, mySpell)
                    if have < #pals and #from == have then
                        local carried = KindsCarried(me, mySpell)
                        local ask = {}
                        for _, p in ipairs(pals) do
                            local gave = false
                            for _, s in ipairs(from) do if UnitIsUnit(s, p) then gave = true end end
                            if not gave and CanAddBlessing(p, carried) then ask[#ask + 1] = p end
                        end
                        if #ask > 0 then
                            entries[#entries + 1] = { key = def.key .. ":ask", def = def, mode = "ask",
                                spell = "a Blessing", providers = ask }
                        end
                    end
                end
            end
        end
    end

    -- One assignment, every pass, whatever the loop did. The auras go after the blessings: one run
    -- of "things I cast on purpose", as against the reminders below them. They stand on their own,
    -- because having no aura up is a real gap whether or not anybody wants a blessing.
    -- Kept for UNIT_AURA: their buffs changing (yours landing on them) moves the red frame.
    BW.blessTarget = blessTarget
    if myClass == "PALADIN" and BW.db.blessRow then
        BW.blessPlan = blessPlan or {}
        for _, e in ipairs(auraPalette or {}) do BW.blessPlan[#BW.blessPlan + 1] = e end
    else
        BW.blessPlan = nil
    end

    for _, e in ipairs(BW.WeaponBarEntries()) do entries[#entries + 1] = e end

    -- Icons: the exact spell we'd cast, else the buff's own spell texture. Weapon entries brought theirs.
    -- A lookup can come back empty while the client is still fetching the spell, so fall back rather
    -- than showing an empty square.
    for _, e in ipairs(entries) do
        if e.mode == "food" then
            e.icon = BW.IconFor(e.def)
        elseif e.mode ~= "weapon" and e.mode ~= "poison" then
            e.icon = (e.mode == "cast" and C_Spell.GetSpellTexture(e.spell)) or BW.IconFor(e.def)
                or FALLBACK_ICON
        end
    end
    return entries
end

-- The buff's real spell icon, looked up by ID so it works for spells you can't cast yourself.
function BW.IconFor(def)
    return (def.spellID and C_Spell.GetSpellTexture(def.spellID)) or def.icon
end

-- Published, because Options.lua had the same four-step fallback written out again and two copies
-- of one rule drift apart the moment either is extended.
local function SpellName(def)
    -- `label` first, for an entry that is not any one spell. The familiar def carries the Cat's
    -- spellID so it has an icon, and the settings page was therefore calling the whole setting "Cat
    -- Familiar" - a tick that governs Cat, Frog and Rat alike.
    return def.label or (def.spellID and C_Spell.GetSpellName(def.spellID))
        or def.cast[1] or def.names[1] or def.key
end
BW.DisplayName = SpellName

-- What the bar shows while unlocked: your class's real buffs, plus group buffs you'd get from others,
-- in each of the looks the bar can have. Placeholders only; they don't click.
function BW:BuildPreview()
    local myClass = MyClass()
    local out, doneGroup, doneSelf = {}, false, false
    for _, def in ipairs(BW.BUFFS) do
        if def.class == myClass and BuffEnabled(def) then
            local e = { mode = "cast", spell = SpellName(def), icon = BW.IconFor(def), targets = { {} } }
            if def.scope ~= "self" and not doneGroup then
                doneGroup = true
                e.targets = { {}, {}, {} }
                e.preview = "A buff you can cast. The number is how many who need it don't have it; "
                    .. "click casts it on the nearest one."
            elseif def.scope == "self" and not doneSelf then
                doneSelf = true
                e.expiring = 45
                e.preview = "Running out soon (orange, with the time left). Click to recast."
            else
                e.preview = "You're missing this one. Click to cast it."
            end
            out[#out + 1] = e
        end
    end
    for _, def in ipairs(BW.BUFFS) do
        if #out >= 5 then break end
        if def.class and def.class ~= myClass and (def.scope == "group" or def.scope == "blessing")
            and not def.noAsk and BuffEnabled(def) then
            out[#out + 1] = { mode = "ask", spell = SpellName(def), icon = BW.IconFor(def),
                preview = "A groupmate has this buff (grey). Click whispers them to ask for it." }
        end
    end
    return out
end

-- ---------------------------------------------------------------------------
-- The blessing row (paladins)
-- ---------------------------------------------------------------------------
-- One button per blessing you know. Each shows how many people your rules say want it and don't have
-- it from you, and who the next click will buff. The rules (and /bwarden bless) still decide who wants
-- what; this row is only a fast way to do it.

-- ---------------------------------------------------------------------------
-- The bar
-- ---------------------------------------------------------------------------
-- Asking is a plain whisper we build ourselves: our own sentence, the spell name from our own data and
-- the groupmate's name from the client. Nothing here can be triggered from outside the game, and the
-- same person can't be asked for the same buff more often than ASK_COOLDOWN.
local askedAt = {}

local function AskFor(unit, spell)
    if not (unit and spell) or not UnitExists(unit) then return end
    local name = GetUnitName(unit, true)
    if not name or name == "" then return end
    local key = name .. "|" .. spell
    local now = GetTime()
    if askedAt[key] and now - askedAt[key] < ASK_COOLDOWN then
        local who = (LIB and LIB.ShortName and LIB.ShortName(name)) or name
        print(TAG .. ": already asked " .. who .. " for " .. spell .. " - give them a moment.")
        return
    end
    if C_ChatInfo and C_ChatInfo.InChatMessagingLockdown and C_ChatInfo.InChatMessagingLockdown() then
        print(TAG .. ": can't whisper right now (the game is holding chat back).")
        return
    end
    askedAt[key] = now
    -- audit: user-initiated (only the ask button's OnClick calls this) and rate-limited by askedAt
    SendChatMessage(ASK_TEXT:format(spell), "WHISPER", nil, name)
end
local SIZE, GAP = 36, 4
local ROW_H = SIZE + 14 + GAP   -- a row is an icon plus the line of text under it

local function PerRow()
    return math.max(2, BW.db and BW.db.perRow or 12)
end

-- The blessing palette and the missing-buff icons are two different kinds of thing, so they get two
-- different rows. They used to share one run and read as a single line, which put a palette you
-- mostly do not act on right next to the reminders you do: a paladin who had just blessed himself
-- read his own palette as five buffs that had failed to go away. Splitting them also means the
-- reminders stop sliding sideways when the palette changes width, which is the same stability the
-- row itself was asked for.
--
-- `rowOffset` is how many rows the group above this one took.
local function PlaceIcon(frame, index, anchor, rowOffset)
    local perRow = PerRow()
    local col = (index - 1) % perRow
    local row = math.floor((index - 1) / perRow) + (rowOffset or 0)
    frame:ClearAllPoints()
    frame:SetPoint("TOPLEFT", anchor, "TOPLEFT", col * (SIZE + GAP), -row * ROW_H)
end

local function RowsFor(count)
    return math.ceil(math.max(0, count) / PerRow())
end

-- Wide enough for whichever group is widest, tall enough for both stacked.
local function BarSize(blessSlots, n)
    local perRow = PerRow()
    local cols = math.max(1, math.min(perRow, math.max(blessSlots, n)))
    local rows = math.max(1, RowsFor(blessSlots) + RowsFor(n))
    return cols * (SIZE + GAP) - GAP, rows * ROW_H - GAP
end
local holder, bar, handle
local buttons = {}

-- Always pinned by its top-left corner, so the first icon stays put and the row grows to the right.
-- (StopMovingOrSizing re-anchors to whatever point is nearest, often CENTER or RIGHT; a bar anchored
-- like that shrinks toward the middle or the right when fewer icons are shown.)
local function SavePosition(byUser)
    if InCombatLockdown() then return end
    if byUser then BW.db.placed = true end
    local l, t = bar:GetLeft(), bar:GetTop()
    if not (l and t) then return end
    bar:ClearAllPoints()
    bar:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", l, t)
    BW.db.point = { "TOPLEFT", "BOTTOMLEFT", l, t }
end

local function ButtonOnEnter(self)
    local e = self.entry
    if not e then return end
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOMRIGHT")
    GameTooltip:AddLine(e.spell, 1, 0.82, 0.3)
    if BW.stale and not e.preview then
        GameTooltip:AddLine("As of the pull - buffs can't be read in combat. Updates when combat ends.",
            0.6, 0.6, 0.6, true)
    end
    if e.preview then
        GameTooltip:AddLine(e.preview, 1, 1, 1, true)
        GameTooltip:AddLine("Preview - drag to move, /bwarden lock when done.", 0.6, 0.6, 0.6, true)
        GameTooltip:Show()
        return
    end
    -- Before the generic "runs out" line: the clock on a poison icon is the clock of what is on the
    -- weapon, which need not be this poison at all.
    if e.mode == "poison" then
        local function Hand(slot, click)
            local h = e.hands and e.hands[slot]
            if not h then
                GameTooltip:AddLine(click .. ": nothing - no weapon in that hand.", 0.6, 0.6, 0.6)
                return
            end
            local now = h.missing and "no poison"
                or (h.expiring and ("running out, %s left"):format(FmtTime(h.expiring)))
                or ("coated, %s left"):format(FmtTime(h.left))
            local c = h.wanted and { 0.4, 1, 0.4 } or { 0.6, 0.6, 0.6 }
            GameTooltip:AddLine(("%s: %s (%s)"):format(click, h.label:lower(), now), c[1], c[2], c[3])
        end
        Hand(0, "Left-click")
        Hand(1, "Right-click")
        GameTooltip:AddLine("Readable in combat, unlike other buffs.", 0.6, 0.6, 0.6, true)
        GameTooltip:Show()
        return
    end
    if e.expiring then
        GameTooltip:AddLine(e.spell .. " runs out in " .. FmtLong(e.expiring), 1, 0.6, 0.2)
    end
    if e.mode == "food" then
        GameTooltip:AddLine(e.expiring and "Running out on you." or "You're not Well Fed.", 1, 1, 1)
        local foodName = e.food and C_Item.GetItemNameByID and C_Item.GetItemNameByID(e.food)
        if e.setAside then
            -- They own food that would do it and have told AutoFeed to leave it alone. Say both
            -- halves: the buff is available, and we are not going to spend their raid food for them.
            GameTooltip:AddLine("You have food for this, but it's set aside in AutoFeed.",
                0.6, 0.6, 0.6, true)
            if e.macro then
                GameTooltip:AddLine("Click: eat your best food (AutoFeed's " .. e.macro .. " macro)",
                    0.4, 1, 0.4)
            end
        elseif e.macro then
            GameTooltip:AddLine("Click: eat your best food (AutoFeed's " .. e.macro .. " macro)", 0.4, 1, 0.4)
        elseif foodName then
            GameTooltip:AddLine("Eat your " .. foodName .. ".", 0.6, 0.6, 0.6, true)
        else
            GameTooltip:AddLine("Eat something that gives Well Fed.", 0.6, 0.6, 0.6, true)
        end
        GameTooltip:Show()
        return
    end
    if e.mode == "item" then
        local label = (C_Item.GetItemNameByID and C_Item.GetItemNameByID(e.item.id)) or e.spell
        if e.expiring then
            GameTooltip:AddLine(("Running out: %s left."):format(FmtTime(e.left)), 1, 0.45, 0.1)
        else
            GameTooltip:AddLine("You have none of this up.", 1, 1, 1)
        end
        GameTooltip:AddLine(("Click to use %s."):format(label), 1, 1, 1)
        if e.def and e.def.note then GameTooltip:AddLine(e.def.note, 0.6, 0.6, 0.6, true) end
        GameTooltip:Show()
        return
    end
    if e.mode == "weapon" then
        GameTooltip:AddLine(e.label .. ": " .. (e.expiring and "running out" or e.none or "no weapon buff"),
            1, 1, 1)
        if e.imbue then
            GameTooltip:AddLine("Click: cast " .. e.imbue, 0.4, 1, 0.4)
        elseif e.itemName then
            GameTooltip:AddLine("Click: use " .. e.itemName .. " from your bags", 0.4, 1, 0.4)
        end
        GameTooltip:AddLine("Readable in combat, unlike other buffs.", 0.6, 0.6, 0.6, true)
        GameTooltip:Show()
        return
    end
    if e.mode == "count" then
        GameTooltip:AddLine(("%d in your raid are missing a blessing:"):format(#e.targets), 1, 1, 1)
        local shown = 0
        for _, m in ipairs(e.targets) do
            if shown >= 5 then break end
            shown = shown + 1
            GameTooltip:AddLine("  " .. (LIB and LIB.ColorName(m.name, m.class) or m.name))
        end
        if #e.targets > shown then
            GameTooltip:AddLine(("  and %d more"):format(#e.targets - shown), 0.6, 0.6, 0.6)
        end
        GameTooltip:AddLine("The blessing row is for parties. In a raid the game will not tell an "
            .. "addon where anyone is standing, so BuffWarden cannot put the person next to you at "
            .. "the front of a queue - it counts instead of guessing.", 0.6, 0.6, 0.6, true)
        GameTooltip:Show()
        return
    end
    if e.mode == "cast" then
        if #e.targets == 1 and e.targets[1].isMe then
            GameTooltip:AddLine("You're missing it.", 1, 1, 1)
        else
            GameTooltip:AddLine("Missing on " .. #e.targets .. ":", 1, 1, 1)
            -- No "(out of range)" marks. We cannot tell, the game can, and it says so at click time.
            for _, m in ipairs(e.targets) do
                GameTooltip:AddLine("  " .. (LIB and LIB.ColorName(m.name, m.class) or m.name))
            end
        end
        -- ShortName, not the stored name: what we store is "Name-Realm" and the realm belongs in a
        -- whisper, not in a sentence about who to click on.
        GameTooltip:AddLine("Click: cast on "
            .. (e.target.isMe and "yourself" or ShortName(e.target.name)), 0.4, 1, 0.4)
        if e.why then
            GameTooltip:AddLine(e.spell:gsub("^Blessing of ", "") .. " - " .. e.why, 0.7, 0.7, 0.8, true)
        end
    else
        GameTooltip:AddLine("You're missing it. Can be given by:", 1, 1, 1)
        for _, u in ipairs(e.providers) do
            local _, c = UnitClass(u)
            local n = GetUnitName(u, true) or "?"
            GameTooltip:AddLine("  " .. (LIB and LIB.ColorName(n, c) or n))
        end
        if e.providers[1] then
            GameTooltip:AddLine("Click: whisper "
                .. ShortName(GetUnitName(e.providers[1], true) or "?") .. " to ask",
                0.4, 1, 0.4)
        end
    end
    GameTooltip:Show()
end

local function MakeButton(i)
    local b = CreateFrame("Button", "BuffWardenButton" .. i, bar, "SecureActionButtonTemplate")
    b:SetSize(SIZE, SIZE)
    b:RegisterForClicks("AnyUp", "AnyDown")

    b.border = b:CreateTexture(nil, "BACKGROUND")
    b.border:SetAllPoints()
    b.border:SetColorTexture(1, 1, 1)
    b.icon = b:CreateTexture(nil, "ARTWORK")
    b.icon:SetPoint("TOPLEFT", 2, -2)
    b.icon:SetPoint("BOTTOMRIGHT", -2, 2)
    b.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")

    b.count = b:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
    b.count:SetPoint("BOTTOMRIGHT", -2, 2)
    b.timer = b:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    -- Under the icon, not across the artwork: the picture stays readable and the number has room.
    b.timer:SetPoint("TOP", b, "BOTTOM", 0, -1)
    b.timer:SetWidth(SIZE + GAP * 2)
    b.timer:SetWordWrap(false)
    -- In combat every aura is secret to addons, so the bar can't know what changed: it keeps the state
    -- from the pull and wears this clock until combat ends. Plain textures, so they may change in combat.
    b.stale = b:CreateTexture(nil, "OVERLAY", nil, 2)
    b.stale:SetSize(14, 14)
    b.stale:SetPoint("BOTTOMLEFT", 1, 1)
    b.stale:SetTexture("Interface\\Icons\\INV_Misc_PocketWatch_01")
    b.stale:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    b.stale:Hide()

    -- HookScript, never SetScript: SecureActionButtonTemplate installs its own OnClick, and replacing
    -- it stops every cast. The hook runs after it, and only asks when this button is an "ask" (a cast
    -- button has no self.ask and its secure attributes did the work).
    b:HookScript("OnClick", function(self, _, down)
        if down then return end          -- the buttons take both down and up: ask once, on the up
        local ask = self.ask
        if ask then AskFor(ask.unit, ask.spell) end
    end)
    b:SetScript("OnEnter", ButtonOnEnter)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    -- While unlocked the whole bar can be dragged by any of its (preview) buttons.
    b:RegisterForDrag("LeftButton")
    b:SetScript("OnDragStart", function() BW:StartDrag() end)
    b:SetScript("OnDragStop", function() bar:StopMovingOrSizing(); SavePosition(true) end)
    buttons[i] = b
    return b
end

function BW:CreateBar()
    -- The holder carries the combat state driver; the bar inside it is shown/hidden by us (out of combat).
    holder = CreateFrame("Frame", "BuffWardenHolder", UIParent, "SecureHandlerStateTemplate")
    holder:SetAllPoints(UIParent)

    bar = CreateFrame("Frame", "BuffWardenBar", holder)
    bar:SetSize(SIZE, SIZE)
    bar:SetMovable(true)
    -- One name for the whole blessing row, under it, wide enough for a real name. Anchored to the
    -- bar's bottom rather than to a button, so it stays put whether the icons wrap onto a second row
    -- or the row is a single button wide - and it is allowed to be wider than the bar itself, which is
    -- the entire reason it exists.
    bar.blessWho = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    bar.blessWho:SetWordWrap(false)
    bar.blessWho:SetJustifyH("CENTER")
    -- This line sits on the world, not on a panel, so it has to be readable over grass, stone, snow
    -- and a lit spell effect alike. An outline does most of that and a shadow catches the rest;
    -- plain text on a bright background is what the player could not read.
    --
    -- The font comes from the template rather than being named here, so the size and family stay
    -- whatever GameFontHighlight is, and only the outline is ours. Both values have to be there:
    -- SetFont with a nil size is an error in the client.
    local font, size = bar.blessWho:GetFont()
    if font and size then bar.blessWho:SetFont(font, size, "OUTLINE") end
    bar.blessWho:SetShadowColor(0, 0, 0, 1)
    bar.blessWho:SetShadowOffset(1, -1)
    bar.blessWho:Hide()
    bar:SetClampedToScreen(true)
    bar:SetScale(self.db.scale)
    local p = self.db.point
    if p then bar:SetPoint(p[1], UIParent, p[2], p[3], p[4])
    else bar:SetPoint("CENTER", UIParent, "CENTER", 0, -180) end
    SavePosition()   -- converts an older saved anchor (or the default) to top-left

    -- Unlocked marker: a blue outline drawn exactly on the icons (nothing sticks out past them, so the
    -- icons themselves meet the screen edge). Mouse goes straight through to the buttons, which drag.
    handle = CreateFrame("Frame", nil, bar)
    handle:SetAllPoints()
    handle:SetFrameLevel(bar:GetFrameLevel() + 10)
    local function Edge(p1, p2, w, h)
        local t = handle:CreateTexture(nil, "OVERLAY")
        t:SetColorTexture(0.3, 0.65, 1, 0.9)
        t:SetPoint(p1)
        t:SetPoint(p2)
        if w then t:SetWidth(w) else t:SetHeight(h) end
    end
    Edge("TOPLEFT", "TOPRIGHT", nil, 2)
    Edge("BOTTOMLEFT", "BOTTOMRIGHT", nil, 2)
    Edge("TOPLEFT", "BOTTOMLEFT", 2)
    Edge("TOPRIGHT", "BOTTOMRIGHT", 2)
    -- The gaps between icons drag too.
    bar:RegisterForDrag("LeftButton")
    bar:SetScript("OnDragStart", function() BW:StartDrag() end)
    bar:SetScript("OnDragStop", function() bar:StopMovingOrSizing(); SavePosition(true) end)

    self:ApplyCombatSetting()
end

-- The bar holds secure buttons, so it can't be moved in combat (only reachable when the bar is set
-- to stay visible in combat).
function BW:StartDrag()
    if self.db.locked then return end
    if InCombatLockdown() then
        print(TAG .. ": the bar can't be moved during combat.")
        return
    end
    bar:StartMoving()
end

function BW:ApplyCombatSetting()
    if InCombatLockdown() then self.combatDirty = true return end
    if self.db.hideInCombat then
        RegisterStateDriver(holder, "visibility", "[combat] hide; show")
    else
        UnregisterStateDriver(holder, "visibility")
        holder:Show()
    end
end

-- Marks the bar as "as of the pull" (in combat) or live again. Only non-protected visuals change here.
function BW:SetStale(stale)
    if blessButtons then
        for _, b in ipairs(blessButtons) do
            b.stale:SetShown(stale and b:IsShown())
            b:SetAlpha(stale and 0.55 or 1)
        end
    end
    self.stale = stale and true or nil
    for _, b in ipairs(buttons) do
        b.stale:SetShown(stale and b.entry ~= nil and not b.entry.preview)
        b.shownAlpha = stale and 0.55 or 1
        b:SetAlpha(b.shownAlpha)
        b.icon:SetAlpha(1)
    end
end

local COLORS = {
    cast     = { 1, 0.82, 0.3 },       -- gold: you can fix this yourself
    ask      = { 0.4, 0.55, 0.7 },     -- steel: someone else has it
    expiring = { 1, 0.45, 0.1 },       -- orange: running out
    weapon   = { 0.64, 0.24, 0.90 },   -- purple, the colour the game gives a weapon enchant
    food     = { 1, 0.82, 0.3 },       -- gold: eating is yours to fix too
}

-- "Nothing on screen right now": the player is resting and has asked for quiet there.
--
-- IsResting is true in a major city AND in an inn, and this client gives an addon no way to tell the
-- two apart. There is no sanctuary in this game, and C_PvP.GetZonePVPInfo answers "friendly" for every
-- piece of your own faction's territory - Dun Morogh exactly as much as Ironforge - so it cannot be
-- used to mean "city". So the setting is honestly about RESTING, and its line in the options says so
-- rather than implying a precision we do not have. IsResting itself is a plain bool with no secret
-- marking at all, which is rarer than it sounds in this file.
--
-- Only what is DRAWN goes quiet. /bwarden status and the ready-check report still answer, because a
-- question you went and asked deserves an answer wherever you happen to be standing - and a report
-- that said "all buffed up" in a city would be a lie rather than a kindness.
local function Quiet()
    if not (BW.db and BW.db.hideResting) then return false end
    return IsResting() and true or false
end
BW.Quiet = Quiet

function BW:Apply(entries)
    if InCombatLockdown() then self.dirty = true return end
    self.dirty = nil
    local unlocked = not self.db.locked
    if unlocked then entries = self:BuildPreview() end

    -- The blessing buttons go FIRST, at fixed slots, and the missing-buff icons follow them. It
    -- used to be the other way round, and that is why the row shifted under the cursor while a
    -- paladin worked through a group: every buff that got cast removed an icon from the front and
    -- dragged all the blessing buttons left. One blessing keeps one place for as long as you know
    -- it - what moves is the name under it and which one is lit.
    local blessSlots = (not unlocked and BW.blessPlan) and #BW.blessPlan or 0
    for i, e in ipairs(entries) do
        local b = buttons[i] or MakeButton(i)
        b.entry = e
        PlaceIcon(b, i, bar, RowsFor(blessSlots))
        -- Only push what actually differs: a refresh every few seconds otherwise churns textures
        -- and font strings for nothing.
        if b.shownIcon ~= e.icon then b.shownIcon = e.icon; b.icon:SetTexture(e.icon) end
        local desat = e.mode == "ask"
        if b.shownDesat ~= desat then b.shownDesat = desat; b.icon:SetDesaturated(desat) end
        -- Nothing here is dimmed for distance any more: the icon means "this is missing", which is
        -- true however far away the person is, and the only thing that greys the bar is combat.
        if b.shownAlpha ~= 1 then b.shownAlpha = 1; b:SetAlpha(1) end
        -- A weapon buff keeps its purple, the way the game shows it; the countdown turns orange instead.
        -- COLORS.cast as the last resort: a mode without its own colour must never break the bar.
        local c = ((e.mode == "weapon" or e.mode == "poison") and COLORS.weapon)
            or (e.expiring and COLORS.expiring)
            or COLORS[e.mode] or COLORS.cast
        if b.shownColor ~= c then b.shownColor = c; b.border:SetVertexColor(c[1], c[2], c[3]) end
        local count = (e.mode == "cast" and e.targets and #e.targets > 1) and tostring(#e.targets) or ""
        if b.shownCount ~= count then b.shownCount = count; b.count:SetText(count) end
        local timer = e.expiring and FmtTime(e.expiring) or ""
        if b.shownTimer ~= timer then
            b.shownTimer = timer
            b.timer:SetText(timer)
            local t = e.expiring and COLORS.expiring or COLORS.cast
            b.timer:SetTextColor(t[1], t[2], t[3])
        end

        -- Click action. Casting needs the secure attributes (only touched when they actually change);
        -- asking is our own throttled whisper, so it needs no attributes at all.
        local typ, spell, unit
        b.ask = nil
        local macro, macroName
        -- Per mouse button, for the poisons only: the secure template reads "type1" before "type"
        -- for a left-click and "type2" for a right-click. Every other icon leaves these nil, which
        -- matters because buttons are reused - a poison icon's right-click must not survive onto
        -- whatever the button shows next.
        local leftMacro, rightMacro
        if e.preview then
            -- placeholders get no click action at all: nothing pretend can reach a macro
        elseif e.mode == "food" then
            if e.macro then typ, macroName = "macro", e.macro end
        elseif e.mode == "item" then
            -- One line, no weapon slot: a familiar scroll acts on you. The two-step the oils use is
            -- for an enchant that needs pointing at a weapon, and there is nothing to point at here.
            typ, macro = "macro", ("/use item:%d"):format(e.item.id)
        elseif e.mode == "weapon" then
            if e.imbue then
                typ, spell = "spell", e.imbue          -- a shaman imbue goes on the weapon by itself
            elseif e.item then
                typ, macro = "macro", ("/use item:%d\n/use %d"):format(e.item.id, e.slot.inv)
            end
        elseif e.mode == "poison" then
            -- The same two-step the stones use, one hand per mouse button. A hand with no weapon in
            -- it gets no action, so that click does nothing rather than coating the wrong hand.
            if e.hands[0] then leftMacro = ("/use item:%d\n/use 16"):format(e.item.id) end
            if e.hands[1] then rightMacro = ("/use item:%d\n/use 17"):format(e.item.id) end
        elseif e.mode == "count" then
            -- Nothing. See the blessing branch in Compute: in a raid we cannot tell who is near you,
            -- so this icon reports and does not pretend to act.
        elseif e.mode == "cast" then
            typ, spell, unit = "spell", e.spell, e.target.unit
        elseif e.providers[1] then
            b.ask = { unit = e.providers[1], spell = e.spell }
        end
        local action = (typ or "") .. "|" .. (spell or "") .. "|" .. (unit or "") .. "|" .. (macro or "")
            .. "|" .. (macroName or "") .. "|" .. (leftMacro or "") .. "|" .. (rightMacro or "")
        if b.action ~= action then
            b.action = action
            b:SetAttribute("type", typ)
            b:SetAttribute("spell", spell)
            b:SetAttribute("unit", unit)
            b:SetAttribute("macrotext", macro)
            b:SetAttribute("macro", macroName)
            b:SetAttribute("type1", leftMacro and "macro" or nil)
            b:SetAttribute("macrotext1", leftMacro)
            b:SetAttribute("type2", rightMacro and "macro" or nil)
            b:SetAttribute("macrotext2", rightMacro)
        end
        b:Show()
    end
    for i = #entries + 1, #buttons do
        buttons[i].entry = nil
        buttons[i]:Hide()
    end

    local n = #entries
    local w, h = BarSize(blessSlots, n)
    bar:SetWidth(w)
    bar:SetHeight(h)
    handle:SetShown(unlocked)
    bar:EnableMouse(unlocked)
    -- The countdown sits under the icons, so keep that line on screen too (a negative bottom inset
    -- grows the area the bar is clamped inside).
    bar:SetClampRectInsets(0, 0, 0, -14)
    -- The blessing buttons live in the bar now, so the bar has to stay up for them even when there is
    -- nothing else to show - unless we are being quiet, and then the blessing row goes with it,
    -- because those buttons are children of this frame.
    bar:SetShown((n > 0 or blessSlots > 0) and not Quiet())
end

-- ---------------------------------------------------------------------------
-- The blessing row's buttons
-- ---------------------------------------------------------------------------

local function BlessTooltip(self)
    local p = self.plan
    if not p then return end
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOMRIGHT")
    GameTooltip:AddLine(p.spell, 1, 0.82, 0.3)
    if BW.stale then
        GameTooltip:AddLine("As of the pull - buffs can't be read in combat.", 0.6, 0.6, 0.6, true)
    end
    -- The three clicks, spelled out on every button: this is where the mechanism lives, which is why
    -- the label under the icon is free to answer one question and only that one.
    local function Clicks(leftLine)
        -- Aimed at your target: say so by name, as long as the game would still pick it. In combat the
        -- button keeps what it was given at the pull, so this asks the target as it is now.
        if self.aimed and TargetTakesIt() then
            local name = Clean(GetUnitName("target", true))
            local _, class = UnitClass("target")
            leftLine = name and ("Click: on %s, your target."):format(
                (LIB and LIB.ColorName(name, Clean(class))) or ShortName(name)) or "Click: on your target."
        end
        GameTooltip:AddLine(leftLine, 0.4, 1, 0.4)
        GameTooltip:AddLine("Right-click: on yourself.", 0.4, 1, 0.4)
        GameTooltip:AddLine("Shift-click: on whoever you point at, or your target.", 0.4, 1, 0.4)
        local casts, cost = ManaFor(p.spell)
        if casts then
            local waiting = #p.targets
            if waiting > 1 and casts < waiting then
                -- The one thing the game will not tell you: whether you can finish the group.
                GameTooltip:AddLine(("Mana: enough for %d of the %d waiting, %d each.")
                    :format(casts, waiting, cost), 1, 0.7, 0.3, true)
            else
                GameTooltip:AddLine(("Mana: enough for %d, %d each."):format(casts, cost),
                    0.6, 0.6, 0.6, true)
            end
        end
        GameTooltip:Show()
    end
    if p.aura then
        -- You have no aura up; these are the ones you could put up. Which one is not ours to say, so
        -- the tooltip does not recommend one.
        GameTooltip:AddLine("You have no aura up.", 1, 1, 1)
        GameTooltip:AddLine("Click: cast this one.", 0.4, 1, 0.4)
        local casts, cost = ManaFor(p.spell)
        if casts then GameTooltip:AddLine(("Costs %d mana."):format(cost), 0.6, 0.6, 0.6, true) end
        GameTooltip:Show()
        return
    end
    -- The red frame's reason, in words: whoever the click goes to - your target, or the person named
    -- under the row - carries this kind already. ApplyBlessRow decided it, so frame and words agree.
    local red = self.redFor
    if red then
        GameTooltip:AddLine(("%s already has this one - yours would replace it."):format(
            (LIB and LIB.ColorName(red.name, red.class)) or ShortName(red.name)),
            1, 0.35, 0.3, true)
    end
    -- Nobody waiting: the row is only up because you have a player targeted (Clicks names them).
    local first = p.targets[1]
    if not first then
        Clicks("Click: on yourself, or on the player you target.")
        return
    end
    local lvl = Clean(UnitLevel(first.unit))
    -- "you", not the character name, for the same reason the row says it: one person, one name.
    GameTooltip:AddLine(("Next: %s%s%s"):format(
        first.isMe and "you" or (LIB and LIB.ColorName(first.name, first.class) or first.name),
        lvl and lvl > 0 and (" - " .. lvl) or "", first.class and (" " .. first.class:lower()) or ""), 1, 1, 1)
    -- What the rules would have given them, on that one button only: a suggestion, never a choice.
    -- Every button casts on them; you pick which.
    if first.why and first.wants == p.spell then
        GameTooltip:AddLine("Suggested: " .. p.spell:gsub("^Blessing of ", "") .. " - " .. first.why,
            0.7, 0.7, 0.8, true)
    end
    -- A few names, not a whole raid: the count on the button already says how many there are.
    if #p.targets > 1 then
        local names, shown = {}, 0
        for i = 2, #p.targets do
            if shown >= 3 then break end
            shown = shown + 1
            local m = p.targets[i]
            names[#names + 1] = LIB and LIB.ColorName(m.name, m.class) or ShortName(m.name)
        end
        local rest = #p.targets - 1 - shown
        GameTooltip:AddLine("Then: " .. table.concat(names, ", ")
            .. (rest > 0 and (" and " .. rest .. " more") or ""), 1, 1, 1, true)
    end
    Clicks(("Click: on %s, then on to the next."):format(first.isMe and "yourself"
        or ((LIB and LIB.ColorName(first.name, first.class)) or ShortName(first.name))))
    -- Clicks shows the tooltip; filling it is not showing it
end

-- Can this spell be cast this instant? true, false, or nil for "we cannot tell".
--
-- Only `isActive` is read, and that is the point: the documentation marks it NeverSecret, so it is a
-- real boolean on a client where `startTime` and `duration` come back secret whenever cooldowns are
-- restricted. We never want the numbers - "is it on cooldown" is the entire question - so there is
-- nothing here to clean, and no arithmetic on a value that might be hidden.
--
-- GetSpellCooldown is documented MayReturnNothing, and nothing is nil, which is "we don't know" and
-- never "it is ready". `isOnGCD` exists too and is deliberately unused: the client's own documentation
-- says not to trust that field except while handling SPELL_UPDATE_COOLDOWN, and a click is not that.
local function Ready(spell)
    if not (C_Spell and C_Spell.GetSpellCooldown) then return nil end
    local cd = C_Spell.GetSpellCooldown(spell)
    if not cd or cd.isActive == nil then return nil end
    return not cd.isActive
end
BW.Ready = Ready

-- The cooldown sweep on one row button, so you can see the global cooldown turning over instead of
-- guessing when the next click will land.
--
-- THE OBJECT, NEVER THE NUMBERS, and that is not a style choice. C_Spell.GetSpellCooldown's startTime
-- and duration come back secret whenever cooldowns are restricted, and Cooldown:SetCooldown is marked
-- SecretArguments = "AllowedWhenUntainted" - every addon is tainted, so we may not hand it a secret.
-- GetSpellCooldownDuration is "AllowedWhenTainted" and returns an opaque LuaDurationObject instead,
-- which SetCooldownFromDurationObject takes directly. Nothing is read, so nothing needs permission to
-- be read. SetCooldown is therefore never called here, and a test says so.
--
-- ignoreGCD stays false on purpose: the global cooldown is the whole thing we are drawing.
--
-- Cosmetic only. If the client tells us nothing the sweep is cleared rather than invented - but note
-- that unlike everywhere else in this file, "we don't know" costing us a sweep is cheap, because the
-- decision that matters (whether a click counted) is made by Ready above and not by this.
local function PaintCooldown(b, spell)
    local cd = b.cd
    if not cd or not spell then return end
    if not (C_Spell.GetSpellCooldownDuration and cd.SetCooldownFromDurationObject) then return end
    local dur = C_Spell.GetSpellCooldownDuration(spell, false)
    if dur then cd:SetCooldownFromDurationObject(dur) else cd:Clear() end
end

-- Every button on the row at once, because the global cooldown is not per spell: click one blessing
-- and all of them are unavailable for the same second and a half, which is exactly the thing worth
-- seeing. Out of combat only - SetCooldownFromDurationObject is a protected function and these
-- buttons are protected frames, so a call in combat is the kind that gets refused; and in combat the
-- row is already wearing the stale clock and showing the plan from the pull.
function BW:PaintRowCooldowns()
    if InCombatLockdown() then return end
    for _, b in ipairs(blessButtons) do
        if b:IsShown() and b.plan then PaintCooldown(b, b.plan.spell) end
    end
end

local function BlessButton(i)
    if blessButtons[i] then return blessButtons[i] end
    local b = CreateFrame("Button", "BuffWardenBless" .. i, bar, "SecureActionButtonTemplate")
    b:SetSize(SIZE, SIZE)
    b:RegisterForClicks("AnyUp", "AnyDown")
    -- Spelled out rather than left to defaults and frame order: these sit in the same run as the
    -- bar's icons, and the tooltip is how you see who the click will buff.
    b:EnableMouse(true)
    b:SetMotionScriptsWhileDisabled(true)
    b:SetHitRectInsets(0, 0, 0, 0)

    -- Gold plate behind the icon: the two pixels that stick out are the button's border. Anything
    -- that dims this button has to dim the BUTTON (b:SetAlpha), never just b.icon, or the plate stays
    -- bright and the button reads as a solid gold square.
    b.border = b:CreateTexture(nil, "BACKGROUND")
    b.border:SetAllPoints()
    b.border:SetColorTexture(1, 1, 1)
    b.border:SetVertexColor(1, 0.82, 0.3)
    b.icon = b:CreateTexture(nil, "ARTWORK")
    b.icon:SetPoint("TOPLEFT", 2, -2)
    b.icon:SetPoint("BOTTOMRIGHT", -2, 2)
    b.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    b.count = b:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
    b.count:SetPoint("BOTTOMRIGHT", -2, 2)
    b.stale = b:CreateTexture(nil, "OVERLAY", nil, 2)
    b.stale:SetSize(14, 14)
    b.stale:SetPoint("BOTTOMLEFT", 1, 1)
    b.stale:SetTexture("Interface\\Icons\\INV_Misc_PocketWatch_01")
    b.stale:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    b.stale:Hide()
    b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    b:SetScript("OnEnter", BlessTooltip)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    -- The sweep sits over the icon, under the text. Same template the client's own action buttons
    -- use, and the same one RXPGuides drives from addon code on this build - which is the evidence
    -- that a protected cooldown setter is reachable from a tainted addon at all.
    b.cd = CreateFrame("Cooldown", "$parentCooldown", b, "CooldownFrameTemplate")
    b.cd:SetAllPoints()
    -- Sampled BEFORE the secure template casts, and that ordering is the whole reason this is a
    -- separate script rather than two lines in the hook below. The hook is a HookScript, so it runs
    -- AFTER the cast - and by then the global cooldown is running either way: because our click
    -- started it, or because it was already running and the click was dropped. After the fact those
    -- two are indistinguishable, so the question has to be asked before.
    b:HookScript("PreClick", function(self, _, down)
        if down then return end
        local plan = self.plan
        -- Not `plan and Ready(...) or nil`: Ready returns false for "on cooldown", and that collapses
        -- to nil through `or`, which is the opposite answer.
        if plan then self.wasReady = Ready(plan.spell) else self.wasReady = nil end
    end)
    -- HookScript, never SetScript: the secure template's own OnClick is what casts.
    b:HookScript("OnClick", function(self, button, down)
        if down then return end
        local plan = self.plan
        if not plan then return end
        -- A click the global cooldown swallowed cast nothing, so there is nothing to assume about it.
        -- Marking anyway is what let three quick clicks down the row take three people out of the
        -- queue for one blessing: the first one cast, the next two were dropped on the floor, and all
        -- three were reported done. Two seconds later they came back, by which time the paladin had
        -- moved on believing the group was buffed.
        --
        -- Only a definite false stops the mark. nil means we could not read the cooldown, and then the
        -- old behaviour is the right one: assume it worked, and let an error take the guess back.
        local ready = self.wasReady
        self.wasReady = nil
        if ready == false then return end
        -- Assume it worked and move on at once, so a paladin can click down the row. The guess is
        -- taken back by UNIT_SPELLCAST_FAILED if a cast started and failed, and by UI_ERROR_MESSAGE
        -- if the client refused before one started - see both, below.
        --
        -- Which person the guess is about depends on which click it was, and reading that off the
        -- queue instead of off the click is a bug we have already shipped twice: marking targets[1]
        -- when the button was aimed at somebody else, and now marking the queued person when you
        -- right-clicked yourself. The mark follows the cast.
        local who
        if IsShiftKeyDown() then
            who = nil                    -- you pointed at somebody; we do not know who, and a guess
                                         -- here would take the wrong person off the list
        elseif button ~= "RightButton" and self.aimed and TargetTakesIt() then
            -- The macro's [@target] clause won: whoever you have targeted got it. Only a groupmate is
            -- in a queue to mark; a stranger is nobody's turn, so there is nothing to take back either.
            if Clean(UnitIsUnit("target", "player")) then
                who = GetUnitName("player", true)
            elseif Clean(UnitInParty("target")) or Clean(UnitInRaid("target")) then
                who = Clean(GetUnitName("target", true))
            end
        elseif button == "RightButton" or not self.target then
            who = GetUnitName("player", true)   -- right-click lands on you, and so does a button
                                                -- with nobody to aim at
        else
            who = self.target.name
        end
        if who then
            justBuffed[who] = GetTime() + 2
            -- What we cast, so a blessing the game will not attribute is still recognisably ours
            -- after the two seconds are up. An aura is not a blessing and takes no slot.
            if not plan.aura then myBlessing[who] = plan.spell end
        end
        BW.lastBlessTarget = who
        BW.lastBlessAt = GetTime()
        if not InCombatLockdown() then BW:Refresh() end
    end)
    blessButtons[i] = b
    return b
end

-- Out of combat only: secure attributes can't be touched in combat, so in combat the row keeps the
-- plan from the pull and wears the same clock the bar does.
function BW:ApplyBlessRow()
    if not self.db then return end
    if InCombatLockdown() then
        for _, b in ipairs(blessButtons) do
            b.stale:SetShown(b:IsShown())
            b:SetAlpha(0.55)
        end
        if bar.blessWho then bar.blessWho:SetAlpha(0.55) end
        return
    end
    if bar.blessWho then bar.blessWho:SetAlpha(1) end

    local plan = self.blessPlan or {}
    -- A player you have targeted takes every blessing's left click: somebody outside your group, out
    -- in the world (BlessableTarget says who). The line under the row says "your target", the red
    -- frames say what they have, and clearing the target gives the queue back. A groupmate, or anyone
    -- inside an instance, changes nothing: the row is the ordinary one.
    local tgt = BlessableTarget()
    local targeted = tgt

    -- The one name under the row: whoever you would buff next, the head of the queue every blessing
    -- button shares. Only the name: every button goes to them, so which one to press is yours to say.
    local nextWho
    for _, p in ipairs(plan) do
        if not p.aura and p.targets[1] then nextWho = p.targets[1] break end
    end
    if bar.blessWho then
        if self.db.blessNames and (nextWho or targeted) then
            -- Directly under the palette's last row of icons, and centred on the PALETTE rather than
            -- on the bar, so it stays attached to the buttons it is talking about however many
            -- missing-buff icons are showing below.
            --
            -- Anchored by the line's own TOP - its centre - to a point half the palette's width in
            -- from the bar's left edge. A box pinned at TOPLEFT with a minimum width does not do
            -- this: text centred inside a 140-pixel box that starts at the bar's left edge sits at
            -- x=70 whatever the icons above it are doing, which is why it read as left-aligned.
            -- The BLESSING buttons, not the whole row. The auras sit after them in the same run,
            -- and this line only ever names who gets a blessing - so centring it on blessings plus
            -- auras drifted it to the right of everything it was talking about.
            local blessings = 0
            for _, q in ipairs(plan) do if not q.aura then blessings = blessings + 1 end end
            if blessings == 0 then blessings = #plan end
            local rows = math.max(1, RowsFor(blessings))
            local paletteW = math.min(PerRow(), blessings) * (SIZE + GAP) - GAP
            bar.blessWho:ClearAllPoints()
            bar.blessWho:SetWidth(math.max(160, paletteW))
            bar.blessWho:SetPoint("TOP", bar, "TOPLEFT", paletteW / 2,
                -((rows - 1) * ROW_H + SIZE) - 1)
            -- Lighter than the grey used inside tooltips: the same 888888 that reads as "secondary"
            -- on a dark tooltip background is nearly invisible on open ground.
            if targeted then
                -- Every left click goes to them now, so they are who the row is about.
                bar.blessWho:SetText(("%s |cffc8c8c8your target|r"):format(
                    RowName({ name = targeted.name, class = targeted.class })))
            else
                bar.blessWho:SetText(RowName(nextWho))
            end
            bar.blessWho:Show()
        else
            bar.blessWho:SetText("")
            bar.blessWho:Hide()
        end
    end

    for i, p in ipairs(plan) do
        local b = BlessButton(i)
        b.plan = p
        PlaceIcon(b, i, bar)          -- slot i, always: see the note in Apply about the row moving
        -- Who the click will buff: the head of the queue, the person named under the row, the same on
        -- every blessing button. Nearest first because ScanGroup sorted them that way. We do not look
        -- for one "in range" first - deciding that is how the row ended up full of buttons that did
        -- nothing. Nobody waiting (only with a player targeted) leaves it to the target, else you.
        local target = p.targets[1]
        b.target = target                     -- the click marks THIS person
        b.unit = target and target.unit or nil
        b.icon:SetTexture(C_Spell.GetSpellTexture(p.spell)
            or "Interface\\Icons\\Spell_Holy_FistOfJustice")
        -- Always lit. A blessing the rules did not pick for anyone used to be grey, and the owner read
        -- it as off-limits: "i party når noen mangler buff så gjør vi ingen grå" (2026-11-29). Every
        -- button now goes to the same person, so none is the wrong one. Distance is not a state either;
        -- it used to dim to 0.55 for "too far away", which was a claim we could not back up.
        b:SetAlpha(1)
        b.icon:SetDesaturated(false)
        -- The plan's reading has to be about THIS target: a new target arrives here a moment before
        -- the refresh that reads their buffs, and the last person's red frames must not carry over.
        local framed = targeted and p.onTarget and BW.blessTarget and BW.blessTarget.name == targeted.name
        -- No target: the click goes to the person named under the row, and if they carry this kind
        -- already - from another paladin - ours would only replace it. Same red, same reason: "så jeg
        -- kan gi en av de andre".
        local redFor = framed and targeted
            or (not targeted and not p.aura and TargetHas(target, p.spell) and target) or nil
        b.redFor = redFor
        if redFor then
            b.border:SetVertexColor(0.9, 0.12, 0.1)
        else
            b.border:SetVertexColor(1, 0.82, 0.3)
        end
        b.icon:SetAlpha(1)
        b.stale:Hide()
        -- No count: every blessing button shares one queue, so a number on each would be the same
        -- number five times. Who comes after is in the tooltip.
        b.count:SetText("")
        -- Three clicks, one button. The client picks between them when you press it, not when we set
        -- them, so all three keep working in combat - where an attribute cannot be changed and the
        -- name under the icon is frozen at the pull. The label can go stale; the clicks cannot.
        --
        --   left        the person named under the row, on every button. An explicit unit
        --               with no mouseover or target clause in front of it: the cursor is on this
        --               button when you click it, so a [@target] clause would quietly win and put the
        --               blessing on whoever you happened to have selected instead of who it names.
        --               The one exception is a PLAYER outside your group you have targeted
        --               - see `aimed` below - and then the name line and the tooltip say so,
        --               so it is never quiet.
        --   right       you, always, whatever the queue says. No waiting for your own turn.
        --   shift+left  whoever you are pointing at, else your target. The manual override, and a
        --               macro because only a macro is read at the moment of the click - which is also
        --               what makes it the one way to redirect a cast mid-fight.
        --
        -- With nobody waiting the row is only up for a player you have targeted, and the fallback in
        -- the macro is you, so no button in the row is ever a dead click.
        -- An aura only ever goes on you, so all three clicks are the same cast. Setting them anyway
        -- keeps one code path and means a right-click does not fall through to something surprising.
        local left = p.aura and "player" or (b.unit or "player")
        -- ...except when a player you have targeted takes it (see `tgt` above). Then left is a macro,
        -- read when you click: your target while the game would still accept it, else whoever the
        -- button would have had anyway - so a fight that swaps your target for a monster falls back to
        -- the queue (or to you) rather than to nothing.
        local aimed = not p.aura and tgt or nil
        b.aimed = aimed
        local leftMacro = aimed and ("/cast [@target,help,nodead][@%s] %s"):format(left, p.spell) or nil
        local action = p.spell .. "|" .. left .. "|" .. (leftMacro or "")
        if b.action ~= action then
            b.action = action
            b:SetAttribute("type1", leftMacro and "macro" or "spell")
            b:SetAttribute("macrotext1", leftMacro)
            b:SetAttribute("spell1", not leftMacro and p.spell or nil)
            b:SetAttribute("unit1", not leftMacro and left or nil)
            b:SetAttribute("type2", "spell")
            b:SetAttribute("spell2", p.spell)
            b:SetAttribute("unit2", "player")
            b:SetAttribute("shift-type1", "macro")
            b:SetAttribute("shift-macrotext1",
                ("/cast [@mouseover,help,nodead][@target,help,nodead] %s"):format(p.spell))
            -- The unsuffixed set is what a mouse with more buttons than we planned for falls back to,
            -- and it does the ordinary thing rather than nothing.
            b:SetAttribute("type", "spell")
            b:SetAttribute("spell", p.spell)
            b:SetAttribute("unit", left)
            b:SetAttribute("macrotext", nil)
        end
        b:Show()
    end
    for i = #plan + 1, #blessButtons do
        blessButtons[i].plan = nil
        blessButtons[i]:Hide()
    end
    if #plan == 0 and bar.blessWho then bar.blessWho:Hide() end
    -- After the buttons have their plans, so each sweep is for the spell that button now casts.
    self:PaintRowCooldowns()
end

-- ---------------------------------------------------------------------------
-- The in-combat weapon readout
-- ---------------------------------------------------------------------------
-- The bar is made of secure buttons, so it can't change during combat - and every aura is secret there
-- anyway. Weapon buffs are the exception: they can be read mid-fight, so they get their own plain
-- frame (no secure children), which we are free to update in combat. Display only: applying a stone
-- still needs the bar's button, out of combat.
local readout
local readoutRows = {}

-- One icon, built like a bar icon: coloured border, the enchant's icon inset, time left on top. The
-- tooltip explains it, since the bar's own buttons are gone in combat.
local function ReadoutIcon(i)
    if readoutRows[i] then return readoutRows[i] end
    local f = CreateFrame("Frame", nil, readout)
    f:SetSize(SIZE, SIZE)
    f.border = f:CreateTexture(nil, "BACKGROUND")
    f.border:SetAllPoints()
    f.border:SetColorTexture(1, 1, 1)
    f.icon = f:CreateTexture(nil, "ARTWORK")
    f.icon:SetPoint("TOPLEFT", 2, -2)
    f.icon:SetPoint("BOTTOMRIGHT", -2, 2)
    f.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    f.timer = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    f.timer:SetPoint("TOP", f, "BOTTOM", 0, -1)
    f.timer:SetWidth(SIZE + GAP * 2)
    f.timer:SetWordWrap(false)
    f:EnableMouse(true)
    f:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOMRIGHT")
        GameTooltip:AddLine(self.label or "Weapon buff", 1, 0.82, 0.3)
        GameTooltip:AddLine(self.status or "", 1, 1, 1)
        GameTooltip:AddLine("Apply it when the fight is over.", 0.6, 0.6, 0.6, true)
        GameTooltip:Show()
    end)
    f:SetScript("OnLeave", function() GameTooltip:Hide() end)
    readoutRows[i] = f
    return f
end

-- ---------------------------------------------------------------------------
-- The in-combat weapon buttons
-- ---------------------------------------------------------------------------
-- The readout tells you a coat ran out mid-fight, and a click on it did nothing: a button that uses an
-- item is a secure button, and the game lets addons neither make, show nor re-aim one in combat (the
-- owner, 2026-12-08: "addonen lar meg ikke ta det på i combat"). So these are armed out of combat, on
-- every Refresh: one per coat that is gone or has less than ARM_WINDOW left, aimed at the stone, oil,
-- poison or imbue that would go on it. Their holder is shown by a state driver in combat only, and in
-- the fight only what the game allows changes: the picture, the clock and how bright the button is. A
-- coat with plenty of time at the pull gets no button; should it run out in a long fight, the readout
-- shows it as before.
local ARM_WINDOW = 600         -- seconds left at the pull that still earn a button
local STRIP_DIM = 0.45         -- a button whose coat has more than WEAPON_WARN left
local strip
local stripButtons = {}
local armed = {}               -- [CoatKey] = true for every coat with a button; rebuilt out of combat

local function CoatKey(w, side) return w.key .. "|" .. tostring(side) end

-- Time left on one coat and its enchant's icon: the same coat WeaponEntry reads for that side.
local function CoatNow(w, side)
    local full = WeaponEnchant(w.slot)
    if not full then return 0 end
    local state = full
    if side == "poison" then
        state = full.poison or { left = 0 }
    elseif side == "stone" then
        state = full.other or { left = 0 }
    end
    return state.left or 0, state.icon
end

local function StripOnEnter(self)
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOMRIGHT")
    GameTooltip:AddLine(self.label or "Weapon buff", 1, 0.82, 0.3)
    GameTooltip:AddLine(self.status or "", 1, 1, 1)
    if self.applyName then
        GameTooltip:AddLine("Click to apply " .. self.applyName .. ".", 0.6, 0.6, 0.6, true)
    end
    GameTooltip:Show()
end

local function StripButton(i)
    if stripButtons[i] then return stripButtons[i] end
    local b = CreateFrame("Button", "BuffWardenWeaponButton" .. i, strip, "SecureActionButtonTemplate")
    b:SetSize(SIZE, SIZE)
    b:RegisterForClicks("AnyUp", "AnyDown")
    b.border = b:CreateTexture(nil, "BACKGROUND")
    b.border:SetAllPoints()
    b.border:SetColorTexture(1, 1, 1)
    local c = COLORS.weapon
    b.border:SetVertexColor(c[1], c[2], c[3])
    b.icon = b:CreateTexture(nil, "ARTWORK")
    b.icon:SetPoint("TOPLEFT", 2, -2)
    b.icon:SetPoint("BOTTOMRIGHT", -2, 2)
    b.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    b.timer = b:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    b.timer:SetPoint("TOP", b, "BOTTOM", 0, -1)
    b.timer:SetWidth(SIZE + GAP * 2)
    b.timer:SetWordWrap(false)
    b:SetScript("OnEnter", StripOnEnter)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    b:Hide()
    stripButtons[i] = b
    return b
end

-- The picture, the clock and the brightness: everything about the button that may change in a fight.
local function PaintStripButton(b)
    local left, icon = CoatNow(b.coat, b.side)
    local missing = left <= 0
    local low = not missing and left <= WEAPON_WARN
    b.icon:SetTexture((not missing and icon) or b.applyIcon)
    b:SetAlpha((missing or low) and 1 or STRIP_DIM)
    b.timer:SetText(missing and "" or FmtTime(left))
    local t = low and COLORS.expiring or COLORS.cast
    b.timer:SetTextColor(t[1], t[2], t[3])
    b.status = missing and ((b.none and (b.none:gsub("^%l", string.upper) .. ".")) or "No weapon buff.")
        or (FmtTime(left) .. " left.")
end

-- Out of combat only: what each button uses, where it sits, and which coats have one.
function BW:ArmWeaponStrip()
    if not self.db or not bar or InCombatLockdown() then return end
    if not strip then
        strip = CreateFrame("Frame", "BuffWardenWeaponStrip", UIParent)
        strip:SetSize(SIZE, SIZE)
        RegisterStateDriver(strip, "visibility", "[combat] show; hide")
    end
    strip:SetScale(self.db.scale or 1)
    strip:ClearAllPoints()
    if self.db.hideInCombat then
        strip:SetPoint("LEFT", bar, "LEFT", 0, 0)
    else
        strip:SetPoint("BOTTOMLEFT", bar, "TOPLEFT", 0, GAP)
    end
    wipe(armed)
    local list = {}
    if self.db.weaponBuffs and not Quiet() then
        local rogue = MyClass() == "ROGUE"
        for _, w in ipairs(WEAPON_SLOTS) do
            local e = WeaponEntry(w, rogue and "poison" or nil, ARM_WINDOW)
            if e then list[#list + 1] = e end
            if rogue then
                e = WeaponEntry(w, "stone", ARM_WINDOW)
                if e then list[#list + 1] = e end
            end
        end
    end
    for i, e in ipairs(list) do
        local b = StripButton(i)
        PlaceIcon(b, i, strip)
        -- The same click the bar's weapon icons have: an imbue is cast, an item is used and then
        -- pointed at the hand.
        local typ, spell, macro
        if e.imbue then
            typ, spell = "spell", e.imbue
        else
            typ, macro = "macro", ("/use item:%d\n/use %d"):format(e.item.id, e.slot.inv)
        end
        local action = typ .. "|" .. (spell or "") .. "|" .. (macro or "")
        if b.action ~= action then
            b.action = action
            b:SetAttribute("type", typ)
            b:SetAttribute("spell", spell)
            b:SetAttribute("macrotext", macro)
        end
        b.coat, b.side, b.label, b.none = e.slot, e.side, e.label, e.none
        b.applyName = e.imbue or e.itemName
        b.applyIcon = (e.imbue and C_Spell.GetSpellTexture(e.imbue))
            or (e.item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(e.item.id)) or FALLBACK_ICON
        armed[CoatKey(e.slot, e.side)] = true
        PaintStripButton(b)
        b:Show()
    end
    for i = #list + 1, #stripButtons do
        stripButtons[i].coat = nil
        stripButtons[i]:Hide()
    end
    strip:SetWidth((BarSize(0, math.max(1, #list))))
    self.armedCount = #list
end

-- Sits exactly where the bar sits, in the same row, so in combat it reads like the rest of BuffWarden.
function BW:UpdateWeaponReadout()
    if not self.db then return end
    if not readout then
        readout = CreateFrame("Frame", "BuffWardenWeaponReadout", UIParent)
        readout:SetPoint("LEFT", bar, "LEFT", 0, 0)
        readout:SetSize(SIZE, SIZE)
        readout:SetScale(self.db.scale or 1)
        readout:Hide()
    end
    if not (self.db.weaponBuffs and InCombatLockdown()) or Quiet() then
        readout:Hide()
        return
    end
    readout:SetScale(self.db.scale or 1)
    -- The armed buttons come first, where the bar would be; they repaint themselves here.
    local nArmed = self.armedCount or 0
    for i = 1, nArmed do
        local b = stripButtons[i]
        if b and b.coat then PaintStripButton(b) end
    end
    -- With the bar hidden in combat (the default) this takes its place, after the armed buttons; with
    -- the bar kept visible it sits just above, so the live weapon icon never covers the bar's frozen one.
    local x = nArmed * (SIZE + GAP)
    readout:ClearAllPoints()
    if self.db.hideInCombat then
        readout:SetPoint("LEFT", bar, "LEFT", x, 0)
    else
        readout:SetPoint("BOTTOMLEFT", bar, "TOPLEFT", x, GAP)
    end

    local shown = 0
    -- Same builder as the bar: same icon, same rules about when there is anything to say at all.
    -- For a rogue that is two per hand, the poison and the stone. A coat with a button is the button's.
    local loose = {}
    for _, e in ipairs(WeaponReadout()) do
        if not armed[CoatKey(e.slot, e.side)] then loose[#loose + 1] = e end
    end
    for _, e in ipairs(loose) do
        shown = shown + 1
        local f = ReadoutIcon(shown)
        PlaceIcon(f, shown, readout)
        f.icon:SetTexture(e.icon)
        f.icon:SetDesaturated(false)   -- the bar doesn't grey these out either
        local c = COLORS.weapon
        f.border:SetVertexColor(c[1], c[2], c[3])
        f.timer:SetText(e.missing and "" or FmtTime(e.left))
        local t = COLORS.expiring
        f.timer:SetTextColor(t[1], t[2], t[3])
        f.label = e.label
        f.status = e.missing and ((e.none and (e.none:gsub("^%l", string.upper) .. ".")) or "No weapon buff.")
            or (FmtTime(e.left) .. " left.")
        f:Show()
    end
    for i = shown + 1, #readoutRows do readoutRows[i]:Hide() end
    -- One group, one row: the same width the bar would give that many icons.
    readout:SetWidth((BarSize(0, shown)))
    readout:SetShown(shown > 0)
end

-- ---------------------------------------------------------------------------
-- Minimap tracking
-- ---------------------------------------------------------------------------
-- Plain frames, not secure buttons, and that is the load-bearing decision here. Turning tracking on is
-- C_Minimap.SetTracking, an ordinary function call rather than a cast, so nothing about this row needs
-- protecting - and an unprotected frame may be hidden during combat, which a secure button may not.
-- That is the only way to keep these out of a fight whether or not the player has the bar itself set to
-- hide. See the tracking entries in Data.lua for why they are not treated as buffs.
local trackRow
local trackIcons = {}
local trackPicked = {}   -- [key] = when it was clicked; the client's `active` lags behind the cast

-- Every tracking type the client offers, keyed by the name it reports.
--
-- Two things this deliberately does not conclude. GetNumTrackingTypes lists types this character cannot
-- use as well - the client's own menu filters those with a local function we cannot call - so a name
-- appearing here proves nothing about whether you have the profession; Knows() decides that, the same
-- as every other entry in BW.BUFFS. And GetTrackingInfo is documented Nilable, so a nil is "we could
-- not read it", never "it is off".
local function TrackingRows()
    if not C_Minimap or not C_Minimap.GetNumTrackingTypes then return nil end
    local n = C_Minimap.GetNumTrackingTypes()
    if not n or n < 1 then return nil end
    local out = {}
    for i = 1, n do
        local info = C_Minimap.GetTrackingInfo(i)
        if info and info.name then
            out[info.name] = { index = i, active = info.active, texture = info.texture }
        end
    end
    return out
end

-- One entry per tracking you have, have left switched on in the settings, and have not turned on yet.
--
-- This list empties itself for good rather than coming back. Tracking does not lapse: the moment it is
-- on it stays on across logins, so an icon that has done its job never returns. That is what makes a
-- reminder with no expiry acceptable here - it can only ever ask a character once.
local function TrackingPlan()
    local rows = TrackingRows()
    if not rows then return {} end
    local now = GetTime()
    local out = {}
    for _, def in ipairs(BW.BUFFS) do
        if def.scope == "tracking" and BuffEnabled(def) and FirstKnown(def.cast) then
            -- By name, not by ID: two spellIDs share each of these names and a character is taught one
            -- or the other, so the name is the only thing both halves agree on. GetSpellName gives it
            -- in the client's own language, which is what GetTrackingInfo reports as well.
            local name = C_Spell.GetSpellName(def.spellID) or def.cast[1]
            local row = name and rows[name]
            local picked = trackPicked[def.key]
            -- Two different unknowns, and neither may be read as "off". A type we could not read at
            -- all never reaches `rows`, so `row` is nil; and `active` is documented non-nilable, so
            -- `== false` rather than `not active` is what keeps a nil from becoming a claim if that
            -- ever slips. Only a definite false puts an icon on screen.
            if row and row.active == false and not (picked and now - picked < 2) then
                out[#out + 1] = { def = def, index = row.index, name = name, texture = row.texture }
            end
        end
    end
    return out
end

-- Published the same way BuffEnabled and Knows are, so the self-test and the suite can both count
-- the row without reaching into a file-local.
BW.TrackingPlan = TrackingPlan

local function TrackIcon(i)
    if trackIcons[i] then return trackIcons[i] end
    local f = CreateFrame("Button", nil, trackRow)
    f:SetSize(SIZE, SIZE)
    f.border = f:CreateTexture(nil, "BACKGROUND")
    f.border:SetAllPoints()
    f.border:SetColorTexture(1, 1, 1)
    f.icon = f:CreateTexture(nil, "ARTWORK")
    f.icon:SetPoint("TOPLEFT", 2, -2)
    f.icon:SetPoint("BOTTOMRIGHT", -2, 2)
    f.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    f:SetScript("OnEnter", function(self)
        local p = self.track
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOMRIGHT")
        GameTooltip:AddLine(p and p.name or "Tracking", 1, 0.82, 0.3)
        GameTooltip:AddLine("Switched off, so it is not showing on your minimap.", 1, 1, 1)
        if p and p.def.note then GameTooltip:AddLine(p.def.note, 0.6, 0.6, 0.6, true) end
        GameTooltip:AddLine("Click to turn it on. Once is enough - the game remembers it between "
            .. "sessions, and then this icon is gone.", 0.6, 0.6, 0.6, true)
        GameTooltip:Show()
    end)
    f:SetScript("OnLeave", function() GameTooltip:Hide() end)
    f:SetScript("OnClick", function(self)
        local p = self.track
        if not p then return end
        -- Marked BEFORE the call, because the state does not turn over at once: the client casts a
        -- spell to change tracking and `active` stays false until that lands. Blizzard's own tracking
        -- menu keeps a predicted state for the same reason. Without this the icon comes back for a
        -- moment and reads as a click that failed.
        trackPicked[p.def.key] = GetTime()
        C_Minimap.SetTracking(p.index, true)
        BW:UpdateTracking()
    end)
    trackIcons[i] = f
    return f
end

-- Above the bar, which is where the weapon readout sits too. They can never both be up: that one shows
-- only in combat, and this one never does.
function BW:UpdateTracking()
    if not self.db then return end
    if not trackRow then
        trackRow = CreateFrame("Frame", "BuffWardenTracking", UIParent)
        trackRow:SetSize(SIZE, SIZE)
        trackRow:Hide()
    end
    -- Never during a fight, and either reason alone would be enough. Changing tracking runs a cast
    -- underneath, so a click mid-fight is not reliably a click at all; and the row was asked to stay
    -- out of the way in combat however the bar itself is set.
    if InCombatLockdown() then trackRow:Hide() return end
    -- Resting too. Arguably a city is a fine place to go and switch your ore tracking on - but a
    -- setting called "hide while resting" that leaves something on screen is a worse surprise than
    -- waiting until you step outside, and this icon only ever appears once anyway.
    if Quiet() then trackRow:Hide() return end
    trackRow:SetScale(self.db.scale or 1)
    trackRow:ClearAllPoints()
    trackRow:SetPoint("BOTTOMLEFT", bar, "TOPLEFT", 0, GAP)
    local plan = TrackingPlan()
    for i, p in ipairs(plan) do
        local f = TrackIcon(i)
        f.track = p
        f.icon:SetTexture(p.texture or BW.IconFor(p.def))
        f.border:SetVertexColor(1, 0.82, 0.3)   -- gold: yours to fix, the same as the bar says it
        PlaceIcon(f, i, trackRow, 0)
        f:Show()
    end
    for i = #plan + 1, #trackIcons do
        trackIcons[i].track = nil
        trackIcons[i]:Hide()
    end
    trackRow:SetWidth((BarSize(0, #plan)))
    trackRow:SetShown(#plan > 0)
end

-- ---------------------------------------------------------------------------
-- Refresh
-- ---------------------------------------------------------------------------
-- In combat the bar can't change anyway, so nothing is read until it ends (PLAYER_REGEN_ENABLED
-- refreshes). While auras are secret outside combat (an instance encounter, a battleground) we can't
-- know what's missing, so the bar shows no buff rather than a guess, only the weapon icons, which are
-- item state; ADDON_RESTRICTION_STATE_CHANGED brings the rest back.
-- Above Refresh, not beside ScheduleRefresh where it is read: Refresh stamps it, and a local
-- declared below the line that writes it is not the same variable. It was below, so the stamp went to
-- a global, `lastRefresh` here stayed 0, and `lastRefresh + MIN_GAP - GetTime()` was always a large
-- negative number - the floor never applied and a 0.2s request stayed 0.2s.
local MIN_GAP = 0.3            -- never scan more often than this, however many events arrive
local lastRefresh = 0

function BW:Refresh()
    if not self.db then return end
    lastRefresh = GetTime()
    if InCombatLockdown() then
        self.dirty = true
        return
    end
    local entries
    self.restricted = AurasSecret()
    if self.restricted then
        entries = BW.WeaponBarEntries()   -- the buffs are unknown; the weapons never are
    else
        entries = self:Compute()
    end
    self.entries = entries
    self:Apply(entries)
    self:ApplyBlessRow()
    self:ArmWeaponStrip()
    self:UpdateWeaponReadout()
    self:UpdateTracking()
end

-- A pending refresh is rescheduled when something asks for a sooner one (buffing a party sends a burst
-- of aura events, and the old code made every one of them wait for the first timer).
function BW:ScheduleRefresh(delay)
    delay = delay or 1
    local soonest = math.max(delay, lastRefresh + MIN_GAP - GetTime())
    if self.timer then
        if (self.timerAt or 0) <= GetTime() + soonest then return end
        self.timer:Cancel()
    end
    self.timerAt = GetTime() + soonest
    self.timer = C_Timer.NewTimer(soonest, function()
        BW.timer, BW.timerAt = nil, nil
        BW:Refresh()
    end)
end

function BW:Report(prefix)
    if self.restricted or InCombatLockdown() then
        print(TAG .. ": " .. (prefix or "") .. "buffs can't be read right now (combat or an encounter).")
        return
    end
    local entries = self.entries or {}
    if #entries == 0 then print(TAG .. ": " .. (prefix or "") .. "all buffed up.") return end
    local cast, ask = {}, {}
    local poisonSaid = false
    for _, e in ipairs(entries) do
        if e.mode == "poison" then
            -- One line for the whole row: it is one gap (a hand without poison), however many
            -- poisons you carry to fill it with.
            if not poisonSaid then
                poisonSaid = true
                local wants = {}
                for _, slot in ipairs({ 0, 1 }) do
                    local h = e.hands[slot]
                    if h and h.wanted then
                        wants[#wants + 1] = h.label:lower() .. (h.expiring and " (running out)" or "")
                    end
                end
                cast[#cast + 1] = "a poison on your " .. table.concat(wants, " and ")
            end
        elseif e.mode == "food" then
            cast[#cast + 1] = "Well Fed"
        elseif e.mode == "item" then
            cast[#cast + 1] = e.spell .. (e.expiring and " (running out)" or "")
        elseif e.mode == "weapon" then
            cast[#cast + 1] = e.label .. ": " .. (e.expiring and "running out" or e.none or "no weapon buff")
        elseif e.mode == "count" then
            -- Not in "you can cast": in a raid we are reporting, not offering.
            ask[#ask + 1] = ("a Blessing for %d in the raid"):format(#e.targets)
        elseif e.mode == "cast" then
            cast[#cast + 1] = e.spell .. ((#e.targets > 1 or not e.targets[1].isMe) and (" (" .. #e.targets .. ")") or "")
        else
            ask[#ask + 1] = e.spell
        end
    end
    if #cast > 0 then print(TAG .. ": " .. (prefix or "") .. "you can cast: " .. table.concat(cast, ", ")) end
    if #ask > 0 then print(TAG .. ": " .. (prefix or "") .. "you're missing: " .. table.concat(ask, ", ")) end
end

-- ---------------------------------------------------------------------------
-- Minimap, compartment, slash
-- ---------------------------------------------------------------------------
-- Safe in combat: the bar itself only changes once combat ends (Apply waits), and we say so.
function BW:SetLocked(locked)
    self.db.locked = locked and true or false
    local msg = self.db.locked and "locked." or "unlocked - showing a preview, drag it into place."
    if InCombatLockdown() then msg = msg:gsub("%.$", "") .. " (once combat ends)." end
    print(TAG .. ": bar " .. msg)
    self:Refresh()
end

local function ToggleLock() BW:SetLocked(not BW.db.locked) end

local function MissingText()
    if BW.restricted then return "Buffs can't be read right now." end
    -- The poison row counts once: three poisons to choose from are one thing missing, not three.
    local n, poison = 0, false
    for _, e in ipairs(BW.entries or {}) do
        if e.mode == "poison" then poison = true else n = n + 1 end
    end
    if poison then n = n + 1 end
    return n == 0 and "All buffed up." or (n .. " buff" .. (n == 1 and "" or "s") .. " missing")
end

-- Family convention: left-click does the addon's main thing, right-click always opens its settings.
-- BuffWarden's main thing is the bar, so left-click locks or unlocks it (unlocked shows the preview to
-- drag). What's missing is listed by /bwarden status.
--
-- Named for the icon rather than the launcher: this serves the minimap button and the addon
-- compartment, and both of those stay. The launcher bar is gone, and a function still called
-- OnLauncherClick would be the last thing in here claiming otherwise.
local function OnIconClick(button)
    if button == "RightButton" then BW:OpenOptions() else ToggleLock() end
end

function BuffWarden_OnAddonCompartmentClick(_, button) OnIconClick(button) end
function BuffWarden_OnAddonCompartmentEnter(_, menuButton)
    GameTooltip:SetOwner(menuButton, "ANCHOR_LEFT")
    GameTooltip:AddLine(TAG)
    GameTooltip:AddLine("Left-click: unlock/lock the bar", 1, 1, 1)
    GameTooltip:AddLine("Right-click: settings", 1, 1, 1)
    GameTooltip:Show()
end
function BuffWarden_OnAddonCompartmentLeave() GameTooltip:Hide() end

-- What BuffWarden would use on your weapons right now, for the other YippYapp addons: BagWarden keeps
-- an item this answers true for instead of offering it for deletion. A function, not a list, so it
-- follows your weapon and your setting.
function BW:PublishWeaponEnhancers()
    if not (LIB and LIB.ProvideData) then return end
    LIB.ProvideData("BuffWardenWeaponEnhancers", {
        --- Is this item the stone or oil BuffWarden is currently offering? Returns a reason or nil.
        Keep = function(itemID)
            if not (BW.db and BW.db.weaponBuffs and itemID) then return nil end
            if BW.POISONS[itemID] then
                -- Every poison the row offers, which is the best rank of each kind you can use -
                -- as long as some hand is watched at all. A lower rank of the same poison is not
                -- offered, so it is not kept on our account.
                if BW.db.poisonMain == "none" and BW.db.poisonOff == "none" then return nil end
                for _, p in ipairs(CarriedPoisons()) do
                    if p.id == itemID then return "BuffWarden coats your weapons with this" end
                end
                return nil
            end
            if not BW.WEAPON_ENHANCERS[itemID] then return nil end
            for _, w in ipairs(WEAPON_SLOTS) do
                local _, subClassID = EquippedWeapon(w.inv)
                if subClassID then
                    local best = BestEnhancer(subClassID)
                    if best and best.id == itemID then return "BuffWarden uses this on your weapon" end
                end
            end
            return nil
        end,
    })
end

-- Minimap button (LibDBIcon through LibForever), and now the only button BuffWarden registers.
function BW:RegisterMinimap()
    if not (LIB and LIB.RegisterMinimapButton) then return end
    LIB.RegisterMinimapButton("BuffWarden", {
        icon = "Interface\\AddOns\\BuffWarden\\Media\\minimap",
        label = "BuffWarden",
        OnClick = function(_, button) OnIconClick(button) end,
        OnTooltipShow = function(tt)
            tt:AddLine("BuffWarden", 1, 0.82, 0.3)
            tt:AddLine(MissingText(), 1, 1, 1)
            tt:AddLine("Left-click: unlock/lock the bar", 0.8, 0.8, 0.8)
            tt:AddLine("Right-click: settings", 0.8, 0.8, 0.8)
        end,
    }, self.db)
end

-- Not /bw: BigWigs owns that one.
SLASH_BUFFWARDEN1 = "/bwarden"
SLASH_BUFFWARDEN2 = "/buffwarden"
SlashCmdList.BUFFWARDEN = function(msg)
    msg = (msg or ""):lower():gsub("^%s+", ""):gsub("%s+$", "")
    local cmd, arg = msg:match("^(%S+)%s*(.*)$")
    local db = BW.db
    if cmd == "lock" or cmd == "unlock" or cmd == "move" then
        BW:SetLocked(cmd == "lock")
        return
    elseif cmd == "reset" then
        if InCombatLockdown() then print(TAG .. ": not in combat.") return end
        db.point = nil
        bar:ClearAllPoints()
        bar:SetPoint("CENTER", UIParent, "CENTER", 0, -180)
        SavePosition()
        print(TAG .. ": position reset.")
    elseif cmd == "scale" and tonumber(arg) then
        if InCombatLockdown() then print(TAG .. ": not in combat.") return end
        local want = tonumber(arg)
        db.scale = math.min(2, math.max(0.5, want))
        bar:SetScale(db.scale)
        -- Say so, the way "time" does. The value is clamped, so typing 5 silently gave you 2 and no
        -- word about why.
        print(TAG .. ": scale " .. db.scale
            .. (db.scale ~= want and " (0.5 to 2 is as far as it goes)" or ""))
    elseif cmd == "time" and tonumber(arg) then
        db.threshold = math.max(30, tonumber(arg))
        print(TAG .. ": warns when a buff has less than " .. FmtLong(db.threshold) .. " left.")
    elseif cmd == "combat" then
        db.hideInCombat = not db.hideInCombat
        BW:ApplyCombatSetting()
        print(TAG .. ": " .. (db.hideInCombat and "hidden in combat" or "shown in combat")
            .. (InCombatLockdown() and " (from the next fight)." or "."))
    elseif cmd == "imbue" then
        -- The one thing nobody has confirmed: mage imbues apply their enchantment through spell effect
        -- 360, while oils and the shaman's modern Flametongue use 54, which is the documented
        -- temporary-enchant effect. If 360 lands in the same slot this reads it; if it does not, this
        -- prints "nothing on it" while your weapon is imbued, and we will know in one look instead of
        -- reasoning about it a fourth time.
        for _, w in ipairs(WEAPON_SLOTS) do
            local st = WeaponEnchant(w.slot)
            if not st then
                print(TAG .. ": " .. w.label .. " - the slot has nothing to say (nil).")
            else
                print((TAG .. ": %s - %s, %s left, icon=%s kind=%s"):format(w.label,
                    st.left > 0 and "something is on it" or "nothing on it",
                    FmtTime(st.left or 0), tostring(st.icon), tostring(st.kind)))
            end
        end
        local best = BestScroll("imbue", BW.MAGE_IMBUES, db.mageImbuePref)
        print(TAG .. ": best imbue scroll in your bags: " .. (best and best.name or "none"))
    elseif cmd == "resting" then
        db.hideResting = not db.hideResting
        BW:Refresh()
        print(TAG .. ": " .. (db.hideResting and "hidden while you are resting (a city or an inn)"
            or "shown while you are resting")
            .. (IsResting() and db.hideResting and " - which is right now." or "."))
    elseif cmd == "toggle" and arg ~= "" then
        for _, def in ipairs(BW.BUFFS) do
            if def.key == arg then
                db.disabled[arg] = BuffEnabled(def)
                print(TAG .. ": " .. arg .. " " .. (BuffEnabled(def) and "|cff66ff66on|r" or "|cffff6666off|r"))
                BW:Refresh()
                return
            end
        end
        print(TAG .. ": unknown buff '" .. arg .. "'. See /bwarden list.")
    elseif cmd == "list" then
        print(TAG .. ": watched buffs (/bwarden toggle <key>):")
        for _, def in ipairs(BW.BUFFS) do
            print(("  %s%s|r  %s - %s"):format(BuffEnabled(def) and "|cff66ff66" or "|cffff6666",
                def.key, def.class and def.class:lower() or def.scope, def.names[1]))
        end
    elseif cmd == "bless" then
        local who, kind = arg:match("^(%S*)%s*(%S*)$")
        if who == "" or who == "list" then
            print(TAG .. ": blessings you have chosen (by full name, so two Kjells don't collide):")
            local any = false
            for name, k in pairs(db.blessFor) do
                any = true
                print(("  %s -> %s%s"):format(name, tostring(k),
                    BW.BLESSING_GONE[k] and " (not in the game any more, so the class default)" or ""))
            end
            if not any then print("  none - everyone gets the class default") end
            print("  set one with: /bwarden bless <name> <kind>   (kinds: "
                .. table.concat(BW.KnownBlessingKinds(), ", ") .. ")")
            return
        end
        -- Match what they typed against the group, so the choice is stored under the full name.
        local full
        for _, u in ipairs({ "player", "party1", "party2", "party3", "party4" }) do
            local n = UnitExists(u) and GetUnitName(u, true)
            if n and (n:lower() == who:lower() or ShortName(n):lower() == who:lower()) then full = n end
        end
        if IsInRaid() then
            for i = 1, GetNumGroupMembers() do
                local n = GetUnitName("raid" .. i, true)
                if n and (n:lower() == who:lower() or ShortName(n):lower() == who:lower()) then full = n end
            end
        end
        if not full then
            print(TAG .. ": nobody in your group is called '" .. who .. "'.")
            return
        end
        if kind == "" or kind == "auto" then
            db.blessFor[full] = nil
            print(TAG .. ": " .. full .. " goes back to the class default.")
        elseif BW.BLESSING_KINDS[kind] and not Knows(BW.BLESSING_KINDS[kind].spell) then
            -- Same rule as the settings pickers: we don't let anyone choose a blessing that could
            -- never be cast, because nothing would happen and nothing would say why.
            print(TAG .. ": you haven't trained that one. Kinds you know: "
                .. table.concat(BW.KnownBlessingKinds(), ", "))
            return
        elseif BW.BLESSING_KINDS[kind] then
            db.blessFor[full] = kind
            print(TAG .. ": " .. full .. " gets " .. BW.BLESSING_KINDS[kind].spell
                .. " (stored by full name, so it follows that character only).")
        else
            print(TAG .. ": kinds are " .. table.concat(BW.KnownBlessingKinds(), ", "))
            return
        end
        BW:Refresh()
        return
    elseif cmd == "debug" then
        wipe(knownCache)
        BW.ForgetEnhancers()
        local _, c = UnitClass("player")
        print(TAG .. " debug (" .. tostring(c) .. "):")
        -- The settings as they are stored right now, so a wrong-looking bar can be traced to a setting.
        print(("  resting: %s, hideResting=%s -> %s")
            :format(tostring(IsResting()), tostring(db.hideResting),
                BW.Quiet() and "the bar is hidden on purpose" or "showing"))
        print(("  settings: warn=%ds hideInCombat=%s locked=%s placed=%s scale=%s ignoreFar=%s readyCheck=%s")
            :format(db.threshold, tostring(db.hideInCombat), tostring(db.locked), tostring(db.placed),
                tostring(db.scale), tostring(db.ignoreFar), tostring(db.readyCheck)))
        print(("  weapon: watch=%s stoneOrOil=%s imbue=%s poisonMain=%s poisonOff=%s"):format(
            tostring(db.weaponBuffs), tostring(db.weaponPref), tostring(db.imbuePref),
            tostring(db.poisonMain), tostring(db.poisonOff)))
        local off = {}
        for _, def in ipairs(BW.BUFFS) do
            if not BuffEnabled(def) then off[#off + 1] = def.key end
        end
        print("  buffs turned off: " .. (#off > 0 and table.concat(off, ", ") or "none"))
        print(("  food macro: %s"):format(FoodMacro() or "none (AutoFeed not installed?)"))
        local me = BW.Me()
        local spent = {}
        for i = 1, 3 do
            local t = me.tabs and me.tabs[i]
            if t then spent[#spent + 1] = ("%s %d"):format(t.name, t.points) end
        end
        local tank, signal = TankSignal()
        print(("  me: level %d, %s, shield=%s, role=%s"):format(me.level, tostring(me.class),
            tostring(me.shield), me.role or "unknown (no talents read)"))
        print(("  tanking: %s, decided by %s"):format(tostring(tank), signal))
        print("  talents: " .. (#spent > 0 and table.concat(spent, ", ")
            or "|cffff5555nothing read|r - C_ClassTalents.GetActiveConfigID() gave "
                .. tostring(C_ClassTalents and C_ClassTalents.GetActiveConfigID
                    and C_ClassTalents.GetActiveConfigID())))
        -- Distance, per groupmate. Nothing here gates a cast any more, so this prints the two
        -- things it does decide - the ordering band and whether ignoreFar would leave someone out -
        -- next to the raw numbers behind them. UnitInRange is shown because it is the answer we no
        -- longer trust and someone will ask: on this client it is documented with SecretReturns, so
        -- expect nil/nil, and a position needs GetBestMapForUnit to work for somebody else.
        for i = 0, 4 do
            local u = (i == 0) and "player" or ("party" .. i)
            if UnitExists(u) then
                local inRange, checked = UnitInRange(u)
                local yards, otherMap = Yards(u)
                local band, far = Reach(u, GetUnitName(u, true) or u)
                print(("  distance %s (%s): yards=%s%s  band=%s  ignoreFar would drop=%s"
                    .. "  (UnitInRange said %s/%s, unused)"):format(
                    u, GetUnitName(u, true) or "?",
                    yards and ("%.0f"):format(yards) or "|cffff5555no position|r",
                    otherMap and " (another map)" or "",
                    tostring(band), tostring(far),
                    tostring(Clean(inRange)), tostring(Clean(checked))))
            end
        end
        -- Every blessing on us, and what the game will say about who cast it. This is the question
        -- that has been guessed at instead of answered: `sourceUnit` on an aura may be nil (Blizzard's
        -- own nameplate code guards against it), and when it is, the only ways we can tell our own
        -- blessing from a stranger's are that it is the one our rules would pick, or that we remember
        -- casting it. If this prints a real unit for a blessing we cast on ourselves, none of that
        -- guessing is needed. If it prints nil, the fallbacks are load-bearing and this says which.
        local me = BW.Me and BW.Me()
        local auras = ReadAuras("player")
        local any = false
        for _, n in ipairs(BW.BLESSING_NAMES) do
            local a = auras and auras[n]
            if a then
                any = true
                local raw = a.source
                print(("  blessing on me: %s  source=%s  remembered=%s  counts as ours=%s"):format(
                    n, tostring(raw) .. (raw == nil and " |cffff5555(the game did not say)|r" or ""),
                    tostring(myBlessing[GetUnitName("player", true) or "?"]),
                    tostring(HasMyBlessing({ auras = auras, name = GetUnitName("player", true) },
                        (BlessingFor(me or { class = MyClass(), isMe = true }))))))
            end
        end
        if not any then print("  blessing on me: none") end
        local plan = BW.blessPlan
        print(("  blessing row: %s, %d button(s)"):format(tostring(db.blessRow),
            plan and #plan or 0))
        for i, b in ipairs(blessButtons) do
            if b:IsShown() then
                print(("    button %d: %s -> %s (mouse=%s level=%d)"):format(i,
                    b.plan and b.plan.spell or "?", tostring(b.unit),
                    tostring(b:IsMouseEnabled()), b:GetFrameLevel()))
            end
        end
        for _, w in ipairs(WEAPON_SLOTS) do
            local itemID, subClassID = EquippedWeapon(w.inv)
            if not itemID then
                print(("  %s: nothing that takes a weapon buff"):format(w.label))
            else
                local state = WeaponEnchant(w.slot)
                local stone = BestEnhancer(subClassID)
                local pref = (w.slot == 0) and db.poisonMain or db.poisonOff
                print(("  %s: weapon=%s subclass=%s buff=%s stone=%s watched=%s"):format(w.label,
                    tostring(itemID), tostring(subClassID),
                    state and (state.left > 0 and FmtTime(state.left) .. " left" or "none") or "unreadable",
                    stone and tostring(stone.id) or "-", tostring(pref ~= "none")))
                -- Every row the client gave, as it gave it: whether a poison and a stone really sit
                -- side by side, and which enchantType each one carries, is read here and not guessed.
                local ok, rows = pcall(C_Item.GetWeaponEnchantInfo, w.slot)
                for i, r in ipairs(ok and type(rows) == "table" and rows or {}) do
                    print(("    row %d: has=%s type=%s id=%s left=%s -> %s"):format(i,
                        tostring(Clean(r.hasEnchant)), tostring(Clean(r.enchantType)),
                        tostring(Clean(r.enchantID)), FmtTime((Clean(r.timeLeft) or 0) / 1000),
                        BW.POISON_ENCHANTS[Clean(r.enchantID) or 0] and "poison" or "stone/oil/other"))
                end
            end
        end
        if c == "ROGUE" then
            local ids = {}
            for _, p in ipairs(CarriedPoisons()) do ids[#ids + 1] = p.kind .. "=" .. p.id end
            print("  poisons you can use: " .. (#ids > 0 and table.concat(ids, " ") or "none"))
        end
        for _, def in ipairs(BW.BUFFS) do
            if def.class == c then
                for _, s in ipairs(def.cast) do print(("  %s: %s"):format(s, Knows(s) and "known" or "-")) end
            end
        end
        local auras, unreadable = ReadAuras("player")
        if unreadable then print("  (some auras are secret right now)") end
        for name, a in pairs(auras) do
            print(("  aura: %s (%s)"):format(name, a.left == math.huge and "no timer" or FmtTime(a.left)))
        end
    elseif cmd == "status" or cmd == "report" then
        BW:Report()
    elseif cmd == "help" then
        print(TAG .. " v" .. BW.version .. " commands:")
        print("  /bwarden  - open the settings")
        print("  /bwarden unlock | lock | reset | scale <0.5-2>")
        print("  /bwarden time <seconds>  - warn when a buff has less than this left (now " .. db.threshold .. ")")
        print("  /bwarden combat  - toggle hiding in combat")
        print("  /bwarden list | toggle <key>  - choose which buffs to watch")
        print("  /bwarden bless <name> <kind> | bless list  - which blessing someone gets")
        print("  /bwarden status | imbue")
    else
        if BW.OpenOptions then BW:OpenOptions() end
    end
    BW:Refresh()
end

-- ---------------------------------------------------------------------------
-- Self-test (/yippyapp test)
-- ---------------------------------------------------------------------------
-- The live equivalent of the offline smoke suite, for one purpose: after a cleanup round, prove that
-- nothing calls something that was deleted. So it runs everything that READS, BUILDS or DRAWS for the
-- real character - the profile, the weapon enchants, Compute, the bar, the blessing row, the preview
-- and every tooltip - and nothing that casts, whispers, saves a setting or touches another player.
-- LibForever calls it inside a pcall, so an error here is the report; the return is for the detail.
-- ---------------------------------------------------------------------------
function BW.SelfTest()
    if not BW.db then return false, "settings aren't loaded yet" end
    if InCombatLockdown() then
        -- Not a pass and not a failure: in combat the bar is frozen by design and auras are secret,
        -- so there is nothing here that could be exercised honestly.
        return true, "skipped in combat: the bar can't change and buffs can't be read there"
    end

    local said = {}
    local function note(...) said[#said + 1] = string.format(...) end

    local me = BW.Me()
    local tank, signal = TankSignal()
    if me.role then
        note("%s %d, role %s from talents", tostring(me.class), me.level, me.role)
    else
        -- No points spent, or the client wouldn't say: then the tank question is all we can answer,
        -- and the line says what answered it.
        note("%s %d, no talents read, tanking=%s from %s", tostring(me.class), me.level,
            tostring(tank), signal)
    end
    if me.spec then note("%s %d", me.spec.name, me.spec.points) end

    -- AutoFeed's two food answers have to come from one bag. EatableBuffFood is what the player will
    -- SPEND and BuffFood is what they OWN, so the first can never say yes where the second says no -
    -- that would mean the willing answer is looking at food the owning answer cannot see. It changes
    -- no behaviour here (a false "owns" hides the row before we ever ask the other), so this is a
    -- canary on the contract between the two addons, and it names AutoFeed because that is whose
    -- inventory disagreed with itself.
    local owns, willing = AskFood("BuffFood"), AskFood("EatableBuffFood")
    if owns == false and type(willing) == "number" then
        return false, ("AutoFeed says there is no buff food but offers item %d to eat"):format(willing)
    end
    note("food owns=%s willing=%s", tostring(owns), tostring(willing))

    -- Weapon enchants: item state, so this is the one read that works whatever else is restricted.
    local weapons = #WeaponReadout()
    note("%d weapon", weapons)

    local entries = BW:Compute()
    note("%d missing", #entries)
    note("%d blessing", BW.blessPlan and #BW.blessPlan or 0)

    -- Draw it all: the bar, the blessing row, the in-combat readout and the tracking row.
    BW:Refresh()
    BW:UpdateWeaponReadout()
    BW:UpdateTracking()
    note("%d tracking", #BW.TrackingPlan())

    -- The unlocked placeholders, which nothing else runs while the bar is locked.
    note("%d preview", #BW:BuildPreview())

    -- Every tooltip on every button that is showing, then the minimap's line. Hidden buttons have
    -- no entry to describe, so there is nothing to build for them.
    local tips = 0
    for _, b in ipairs(buttons) do
        if b:IsShown() and b.entry then
            tips = tips + 1
            ButtonOnEnter(b)
        end
    end
    for _, b in ipairs(blessButtons) do
        if b:IsShown() and b.plan then
            tips = tips + 1
            BlessTooltip(b)
            -- A visible blessing button with no click action is the bug the user actually reported,
            -- twice, from two different causes. There is no state that is allowed to be inert any
            -- more: every button casts on the person named under the row (or you), and the game refuses
            -- what it will.
            if not b:GetAttribute("type") then
                return false, ("the %s button is showing and does nothing when clicked"):format(
                    b.plan.kind)
            end
        end
    end
    GameTooltip:Hide()
    note("%d tooltips", tips)
    note("minimap says %q", MissingText())

    return true, table.concat(said, ", ")
end

-- ---------------------------------------------------------------------------
-- Events
-- ---------------------------------------------------------------------------
local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_LOGIN")
f:RegisterEvent("PLAYER_ENTERING_WORLD")
f:RegisterEvent("GROUP_ROSTER_UPDATE")
f:RegisterEvent("PLAYER_ROLES_ASSIGNED")       -- somebody marked tank: Thorns and Blessings follow it
f:RegisterEvent("UNIT_AURA")
f:RegisterEvent("UNIT_CONNECTION")
f:RegisterEvent("PLAYER_REGEN_ENABLED")
f:RegisterEvent("PLAYER_REGEN_DISABLED")
-- What the client's own tracking button listens to. Without it the row only agreed with the minimap
-- while BuffWarden was the one that changed it: turning ore tracking on from the game's own menu left
-- our icon sitting there telling the player to do what they had just done.
f:RegisterEvent("MINIMAP_UPDATE_TRACKING")
-- The one event the client's own documentation points at for cooldowns. Only the sweep is repainted:
-- no aura changed, and a full refresh on every cooldown tick would be absurd.
f:RegisterEvent("SPELL_UPDATE_COOLDOWN")
-- Walking in and out of an inn or a city gate. The same event the client's own PlayerFrame uses for
-- the resting icon, so we change over at the same moment it does.
f:RegisterEvent("PLAYER_UPDATE_RESTING")
f:RegisterEvent("SPELLS_CHANGED")
f:RegisterEvent("PLAYER_LEVEL_UP")
f:RegisterEvent("READY_CHECK")
f:RegisterUnitEvent("UNIT_POWER_UPDATE", "player")
f:RegisterEvent("WEAPON_ENCHANT_CHANGED")
f:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
f:RegisterUnitEvent("UNIT_SPELLCAST_FAILED", "player")
f:RegisterEvent("BAG_UPDATE_DELAYED")          -- a stone used up, or a new one picked up
f:RegisterUnitEvent("UNIT_INVENTORY_CHANGED", "player")   -- weapon swapped
f:RegisterEvent("ADDON_RESTRICTION_STATE_CHANGED")
f:RegisterEvent("PLAYER_TALENT_UPDATE")        -- a point spent changes what we think we are
f:RegisterEvent("TRAIT_CONFIG_UPDATED")
f:RegisterEvent("LEARNED_SPELL_IN_SKILL_LINE") -- trained something: it may be a blessing
f:RegisterEvent("UI_ERROR_MESSAGE")            -- the client refused: our optimistic mark was wrong
f:RegisterEvent("PLAYER_TARGET_CHANGED")       -- a player you target can take a blessing's left click
-- Is this aura update about a buff we watch? Full updates and unreadable ones count; otherwise only
-- added watched buffs, and removed or changed auras we saw as watched on the last scan.
local function AuraUpdateMatters(unit, info)
    if AurasSecret() then return false end   -- nothing to read; the restriction ending triggers a rescan
    if not info or info.isFullUpdate then return true end
    for _, a in ipairs(info.addedAuras or {}) do
        local id = Clean(a.auraInstanceID)
        if not id or (C_Secrets and C_Secrets.ShouldUnitAuraInstanceBeSecret
            and C_Secrets.ShouldUnitAuraInstanceBeSecret(unit, id)) then
            return true                      -- can't tell what it is: the rescan copes with secret ones
        end
        local name = Clean(a.name)
        if name == nil or (Clean(a.isHelpful) ~= false and IsWatchedName(name)) then return true end
    end
    for _, id in ipairs(info.removedAuraInstanceIDs or {}) do
        if watchedIDs[id] then return true end
    end
    for _, id in ipairs(info.updatedAuraInstanceIDs or {}) do
        if watchedIDs[id] then return true end
    end
    return false
end

f:SetScript("OnEvent", function(_, event, unit, info)
    if event == "PLAYER_LOGIN" then
        -- Settings from an earlier version mean the bar is already where this player wants it, so the
        -- welcome card only asks new installs to place it.
        local upgrade = BuffWardenDB ~= nil and next(BuffWardenDB) ~= nil
        BuffWardenDB = BuffWardenDB or {}
        if upgrade and BuffWardenDB.placed == nil then BuffWardenDB.placed = true end
        for k, v in pairs(defaults) do
            if BuffWardenDB[k] == nil then BuffWardenDB[k] = (type(v) == "table") and {} or v end
        end
        BuffWardenDB.askText = nil   -- saved by early dev builds; it's a constant now
        if not BuffWardenDB.warnV2 then
            -- 120 s was the old default, not a choice: move it to the new one
            if BuffWardenDB.threshold == 120 then BuffWardenDB.threshold = defaults.threshold end
            BuffWardenDB.warnV2 = true
        end
        BW.db = BuffWardenDB
        BW:CreateBar()
        -- Before BuildOptions, and that order is load-bearing now: the settings page has a "show me in
        -- the minimap row" tick that asks LIB.IsMinimapButtonShown, and that answers FALSE for a button
        -- which is not registered yet - not nil, so no guard can tell it apart from the player having
        -- hidden it. Built the other way round the box started unticked and quietly corrected itself on
        -- the next OnShow, which is the kind of wrong that nobody reports.
        BW:RegisterMinimap()
        if BW.BuildOptions then BW:BuildOptions() end
        if LIB and LIB.RegisterSelfTest then LIB.RegisterSelfTest("BuffWarden", BW.SelfTest) end
        BW:PublishWeaponEnhancers()
        -- Range and expiry change without events; a slow tick catches them.
        C_Timer.NewTicker(5, function() if not InCombatLockdown() then BW:Refresh() end end)
        -- in combat only the weapon readout can change, and it costs two reads
        C_Timer.NewTicker(2, function() if InCombatLockdown() then BW:UpdateWeaponReadout() end end)
        C_Timer.After(2, function() BW:Refresh() end)
        return
    end
    if not BW.db then return end
    if event == "UNIT_AURA" then
        -- ...and the target, while the row is about them: your blessing landing moves the red frame.
        if unit ~= "player" and not (unit and (unit:find("^party") or unit:find("^raid")))
            and not (unit == "target" and BW.blessTarget) then return end
        if InCombatLockdown() or not AuraUpdateMatters(unit, info) then return end
        BW:ScheduleRefresh(unit == "player" and 0.2 or 0.4)   -- your own cast first, a groupmate's next
    elseif event == "UNIT_POWER_UPDATE" then
        -- rage decides whether a short buff like Battle Shout is worth reminding about
        if unit == "player" and info == "RAGE" and not InCombatLockdown() then BW:ScheduleRefresh() end
    elseif event == "GROUP_ROSTER_UPDATE" then
        BW.ForgetMe()          -- roles come and go with the group
        wipe(askedAt)          -- keyed by name: never grows past one group
        wipe(justBuffed)
        wipe(retryFirst)
        BW:ScheduleRefresh()
    elseif event == "SPELLS_CHANGED" or event == "PLAYER_LEVEL_UP" then
        wipe(knownCache)
        BW.ForgetEnhancers()   -- a level can open a poison or scroll rank that was already in the bags
        BW.ForgetMe()          -- the profile holds our level, and a new rank can be a new signal
        BW:ScheduleRefresh()
    elseif event == "LEARNED_SPELL_IN_SKILL_LINE" then
        -- The one the player is watching for: they just trained Blessing of Kings and want it on the
        -- bar now, not whenever something else happens to fire SPELLS_CHANGED. Short delay so a
        -- trainer teaching several ranks at once still only refreshes the once.
        wipe(knownCache)
        BW.ForgetMe()
        BW:ScheduleRefresh(0.2)
    elseif event == "PLAYER_TALENT_UPDATE" or event == "TRAIT_CONFIG_UPDATED" then
        -- Both caches, not just the talents: a talent point can hand us a whole new SPELL, not only
        -- change who we think we are. Divine Favor is ours - it is one of the healer signals the
        -- profile reads - so a stale knownCache would keep calling a fresh healer a melee until
        -- something unrelated happened to fire SPELLS_CHANGED. The event's name does not say this,
        -- which is exactly why it was missed.
        wipe(knownCache)
        BW.ForgetTalents()     -- read the tree again: this is what decides healer from tank
        BW:ScheduleRefresh()
    elseif event == "PLAYER_UPDATE_RESTING" then
        if not InCombatLockdown() then BW:Refresh() end
    elseif event == "PLAYER_TARGET_CHANGED" then
        -- Who a click goes to changes at once, so a click straight after targeting already lands on
        -- them. Then a refresh shortly after reads the new target's buffs: a player from outside the
        -- group brings the row up and gets the red frames. In combat the buttons cannot change at all
        -- - their macro asks the target when clicked.
        if not InCombatLockdown() then
            BW:ApplyBlessRow()
            BW:ScheduleRefresh(0.1)
        end
    elseif event == "SPELL_UPDATE_COOLDOWN" then
        BW:PaintRowCooldowns()
    elseif event == "MINIMAP_UPDATE_TRACKING" then
        -- The row only. No aura changed, so there is nothing for a full refresh to find, and this
        -- fires for every tracking filter the player touches.
        if not InCombatLockdown() then BW:UpdateTracking() end
    elseif event == "PLAYER_REGEN_DISABLED" then
        BW:SetStale(true)
        BW:ArmWeaponStrip()   -- a last look, if the game still allows it; it does nothing once locked
        BW:UpdateWeaponReadout()
        BW:UpdateTracking()   -- hides it: Refresh does not run in combat, so nothing else would
    elseif event == "BAG_UPDATE_DELAYED" or event == "UNIT_INVENTORY_CHANGED" then
        BW.ForgetEnhancers()
        BW.ForgetMe()          -- a shield swap decides whether Righteous Fury is worth mentioning
        if not InCombatLockdown() then BW:ScheduleRefresh(0.5) end
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        -- it landed: keep the "done" mark until the aura itself shows up. The click is settled now,
        -- so forget it - this fires for every spell the player casts, and leaving it set meant the
        -- next Judgement could extend a blessing's "done" mark for somebody it had nothing to do with.
        if BW.lastBlessTarget then
            justBuffed[BW.lastBlessTarget] = GetTime() + 3
            retryFirst[BW.lastBlessTarget] = nil
            BW.lastBlessTarget = nil
        end
    elseif event == "UI_ERROR_MESSAGE" then
        -- The client refused something outright. If we had just guessed that a blessing landed, that
        -- guess is now unproven, so take it back.
        --
        -- This is the event that was missing. UNIT_SPELLCAST_FAILED was supposed to undo the mark,
        -- but a range refusal never starts a cast: the client rejects it locally, prints the red
        -- message and sends nothing, so that event never arrives. The mark stood for its full two
        -- seconds, the person left the queue, and with nobody left in it the whole blessing row
        -- disappeared and came back. Which is what a paladin trying to buff someone too far away saw.
        --
        -- Any error counts, rather than a list of the codes we can name (LE_GAME_ERR_SPELL_OUT_OF_RANGE
        -- being the one that started this). An error means we confirmed nothing, and "we don't know"
        -- has to leave the person in the queue - the same rule as everywhere else in this file. The
        -- one-second window is what ties the complaint to our click instead of to anything else the
        -- client is grumbling about.
        --
        -- No retryFirst here, unlike a failed cast: nothing was cast, so there is nothing to try again
        -- first, and promoting somebody the game has just said it cannot reach would only fail again.
        local name = BW.lastBlessTarget
        if name and GetTime() - (BW.lastBlessAt or 0) < 1 then
            justBuffed[name] = nil
            myBlessing[name] = nil
            BW.lastBlessTarget = nil
            -- Now, not scheduled: a scheduled refresh is a visible blink of the wrong row, which is
            -- the whole complaint.
            if not InCombatLockdown() then BW:Refresh() end
        end
    elseif event == "UNIT_SPELLCAST_FAILED" then
        -- a cast that started and failed (immune, moving, interrupted): back to the front of the queue
        local name = BW.lastBlessTarget
        if name then
            justBuffed[name] = nil
            myBlessing[name] = nil
            retryFirst[name] = true
            BW.lastBlessTarget = nil
            if not InCombatLockdown() then BW:ScheduleRefresh(0.2) end
        end
    elseif event == "WEAPON_ENCHANT_CHANGED" then
        -- item state, not an aura: safe to read in combat, and the readout is ours to update there
        BW:UpdateWeaponReadout()
        if not InCombatLockdown() then BW:ScheduleRefresh(0.2) end
    elseif event == "PLAYER_REGEN_ENABLED" then
        BW:SetStale(false)
        BW:UpdateWeaponReadout()
        if BW.combatDirty then BW.combatDirty = nil; BW:ApplyCombatSetting() end
        BW:Refresh()
    elseif event == "ADDON_RESTRICTION_STATE_CHANGED" then
        -- fired just before a restriction activates and after it lifts: look again once it has settled
        BW:ScheduleRefresh()
    elseif event == "READY_CHECK" then
        BW:Refresh()
        if BW.db.readyCheck then BW:Report("ready check - ") end
    else
        BW:ScheduleRefresh()
    end
end)
