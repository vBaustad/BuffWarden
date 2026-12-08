-- BuffWarden's settings page. LibForever hosts it in the YippYapp window, gives it the window's width
-- and scrolls it for us. There is no shared settings page any more and no launcher bar, so everything
-- that used to live over there and still has a reason to exist is on this page: whether BuffWarden
-- appears in the minimap row, and the help text that used to be its welcome page.
local ADDON, BW = ...

local LIB = LibStub and LibStub("LibForever-1.0", true)
local TAG = "|cff66ccffBuffWarden|r"
local refreshers = {}

-- One set of layout rules for the whole page, so a dropdown row and a checkbox row read as the
-- same kind of thing and no paragraph is ever cut off.
--
-- Width: nothing assumes the page's width. Paragraphs are anchored to BOTH edges, so they wrap to
-- whatever the window gives us, and the vertical space reserved for them is measured at MEASURE_W,
-- the narrowest page we plan for. A wider window therefore shows a little extra air rather than
-- clipped words: the failure direction is a gap, never lost text.
--
-- Rhythm, top to bottom: BEFORE_HEAD before a heading, AFTER_HEAD under it, a control row, then
-- TEXT_GAP to that control's own description, then BLOCK_GAP before whatever comes next.
local PAD = 8            -- left edge inside the page
local CONTROL_X = 200    -- every label's control starts here, so the rows line up with each other
-- The real page is 544 wide (LIB.OptionsWidth answers that). 468 is a deliberate FLOOR, not a stale
-- guess: paragraphs are anchored to both edges so they wrap to whatever width the window actually
-- gives, and only the vertical space reserved for them is measured here. Reserving for a narrower page
-- than we get costs a little air; reserving for a wider one would overlap the next control. The window
-- is resizable, so the floor stays until this page re-lays out from LIB.OnOptionsResize - which it does
-- not do today, and which is the honest reason this number is still here.
local MEASURE_W = 468    -- the narrowest page we plan for; the real one is 544
local COL_W = 234        -- one column of the buff grid: MEASURE_W / 2, so column two stays on the page
local BEFORE_HEAD = 16
local AFTER_HEAD = 18
local ROW_H = 26         -- a checkbox or a button row
local TEXT_GAP = 3       -- between a control and its own description
local BLOCK_GAP = 12     -- after a description, before the next control or heading

-- What used to be BuffWarden's page in the YippYapp welcome window, which has gone. It sits at the
-- bottom of this page with its headings always visible: somebody opening settings usually wants the
-- switches, and the help is what they scroll to.
--
-- Two things changed in the move rather than being copied across. The old text said the icon sits
-- "behind the YippYapp button if you use several YippYapp addons" - grouping is fixed on now, so there
-- is always one YippYapp button and the "if" was no longer true. And the page carried a "Place the bar
-- now" button, which is dropped: "Unlock the bar" at the top of this page is the same call.
local HELP = {
    { "What it shows",
      "A small row of icons for the buffs you're missing: your own (Inner Fire, Mage Armor, "
      .. "Aspects...), the group buffs your party can give (Fortitude, Arcane Intellect, Mark of the "
      .. "Wild, Blessings), food, and the buff on your weapon - stones, oils, imbues and poisons. When "
      .. "nothing is missing, nothing is shown." },
    { "One click to fix it",
      "|cffffd24dGold|r: you can cast it yourself. The number is how many who need it don't have "
      .. "it, and a click casts it on the nearest one.\n"
      .. "|cff8fa6c0Grey|r: a groupmate has it. A click whispers them to ask.\n"
      .. "|cffff7a1aOrange|r: it's running out soon." },
    { "Move, lock and settings",
      "Left-click the BuffWarden icon in the YippYapp minimap row to unlock the bar: you get a preview "
      .. "to drag into place, and a second click locks it again (/bwarden unlock and lock do the same). "
      .. "Right-click the icon, or type /bwarden, for these settings. The bar hides in combat." },
}

-- A paragraph that must never be cut off: anchored to BOTH edges so it wraps to whatever width the
-- page really has, with its height reserved for the narrow case.
local function Wrap(fs, parent, indent)
    fs:SetJustifyH("LEFT")
    fs:SetWidth(MEASURE_W - (indent or 0))
    local h = fs:GetStringHeight()
    fs:SetPoint("RIGHT", parent, "RIGHT", -PAD, 0)
    return h
end

-- A hoverable (i) beside a label, carrying the explanation that used to be a paragraph underneath it.
--
-- The page was a wall of prose: 22 controls, every one with two or three lines of grey text under it,
-- and the switches a player came for scrolled off the bottom. The buff grid had already been doing it
-- this way - 20-odd checkboxes whose only explanation is their tooltip - so this makes the rest of the
-- page agree with the part of it nobody complained about.
--
-- It is a Button rather than a FontString because it needs OnEnter, and it is drawn in the accent blue
-- so it reads as something to point at rather than as punctuation. Nothing is lost by hiding the text:
-- the long-form help is still at the bottom of the page, in full, through LIB.AddHelp.
local INFO_SIZE = 14
local function Info(parent, after, text, extra)
    if not text and not extra then return nil end
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(INFO_SIZE, INFO_SIZE)
    -- Clear of the label by more than the label is clear of the checkbox: L.Check extends the box's
    -- hit rect over its own label (width + 8), so an (i) sitting 6 pixels past the text would be
    -- inside it and a click meant for the tooltip would toggle the setting instead.
    b:SetPoint("LEFT", after, "RIGHT", 10, 0)
    local glyph = b:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    glyph:SetAllPoints()
    glyph:SetText("|cff66ccffi|r")
    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        if text then GameTooltip:AddLine(text, 1, 1, 1, true) end
        if extra then GameTooltip:AddLine(extra, 0.7, 0.7, 0.7, true) end
        GameTooltip:Show()
        glyph:SetText("|cffffffffi|r")
    end)
    b:SetScript("OnLeave", function()
        GameTooltip:Hide()
        glyph:SetText("|cff66ccffi|r")
    end)
    b.glyph = glyph
    b.infoText = text or extra
    return b
end

-- Everything is laid out top to bottom with a running y, so sections never overlap or leave holes.
local function Layout(parent)
    local L = { y = -6 }

    function L.Gap(h) L.y = L.y - h end

    -- A section heading, with its introduction on an (i) rather than as a paragraph beneath it.
    function L.Header(text, note)
        L.Gap(BEFORE_HEAD)
        local h = parent:CreateFontString(nil, "ARTWORK", "GameFontNormal")
        h:SetPoint("TOPLEFT", PAD, L.y)
        h:SetText(text)
        Info(parent, h, note)
        L.Gap(AFTER_HEAD)
    end

    -- A checkbox at (x, current y); note (optional) goes under the label. Returns the checkbox.
    function L.Check(label, note, get, set, x, tooltip)
        local cb = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
        cb:SetSize(26, 26)
        cb:SetPoint("TOPLEFT", (x or PAD) - 4, L.y)
        local l = parent:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
        l:SetPoint("LEFT", cb, "RIGHT", 4, 0)
        l:SetText(label)
        cb:SetHitRectInsets(0, -math.min(260, l:GetStringWidth() + 8), 0, 0)
        cb:SetScript("OnClick", function(self) set(self:GetChecked() and true or false) end)
        if tooltip then
            cb:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:AddLine(label, 1, 0.82, 0.3)
                GameTooltip:AddLine(tooltip, 1, 1, 1, true)
                GameTooltip:Show()
            end)
            cb:SetScript("OnLeave", function() GameTooltip:Hide() end)
        end
        refreshers[#refreshers + 1] = function() cb:SetChecked(get()) end
        -- One row per setting. Only `note` - the paragraph that used to sit underneath - becomes an
        -- (i); `tooltip` stays on the box itself, because the one caller that uses it is the buff grid,
        -- which was already hover-only and has no room for a glyph in its second column.
        Info(parent, l, note)
        L.Gap(ROW_H + BLOCK_GAP - TEXT_GAP)
        return cb
    end

    -- "label [ value ]" - a button that steps through a few named choices.
    function L.Cycle(label, note, values, labels, get, set)
        local l = parent:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
        l:SetPoint("TOPLEFT", PAD, L.y - 5)
        l:SetText(label)
        local btn = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
        -- Anchored to BOTH edges, which is the rule the paragraphs at the top of this file already
        -- follow and the one this button was breaking. A fixed MEASURE_W - CONTROL_X is 268 pixels
        -- wide on a page that is really 544, so it threw away 68 pixels it had and then printed text
        -- past its own border. Now it takes the width the window gives it.
        btn:SetHeight(22)
        btn:SetPoint("TOPLEFT", CONTROL_X, L.y)
        btn:SetPoint("RIGHT", parent, "RIGHT", -PAD, 0)
        -- ...and a value longer than even that is cut off rather than spilling out. Clipping is ugly;
        -- text outside the box reads as broken.
        local fs = btn.GetFontString and btn:GetFontString()
        if fs then fs:SetWordWrap(false) end
        local function show() btn:SetText(labels[get()] or tostring(get())) end
        btn:SetScript("OnClick", function()
            local cur, nextValue = get(), values[1]
            for i, v in ipairs(values) do
                if v == cur then nextValue = values[(i % #values) + 1] end
            end
            set(nextValue)
            show()
        end)
        refreshers[#refreshers + 1] = show
        Info(parent, l, note)
        L.Gap(ROW_H + BLOCK_GAP - TEXT_GAP)
    end

    -- "label [-] value [+]"; the explanation is on the (i) beside the label.
    function L.Stepper(label, note, get, set, step, lo, hi, fmt)
        local l = parent:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
        l:SetPoint("TOPLEFT", PAD, L.y - 5)
        l:SetText(label)
        local minus = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
        minus:SetSize(24, 22)
        minus:SetPoint("TOPLEFT", CONTROL_X, L.y)
        minus:SetText("-")
        local value = parent:CreateFontString(nil, "ARTWORK", "GameFontNormal")
        value:SetPoint("LEFT", minus, "RIGHT", 8, 0)
        value:SetWidth(90)
        local plus = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
        plus:SetSize(24, 22)
        plus:SetPoint("LEFT", value, "RIGHT", 8, 0)
        plus:SetText("+")
        local function show() value:SetText(fmt(get())) end
        minus:SetScript("OnClick", function() set(math.max(lo, get() - step)); show() end)
        plus:SetScript("OnClick", function() set(math.min(hi, get() + step)); show() end)
        refreshers[#refreshers + 1] = show
        Info(parent, l, note)
        L.Gap(ROW_H + BLOCK_GAP - TEXT_GAP)
    end

    -- The blessing pickers offer what this paladin has trained and nothing else: picking a blessing
    -- you cannot cast would quietly do nothing, which is worse than not offering it at all. A choice
    -- stored before it was trained still shows, marked, so the player can see why nothing happens.
    -- One the game has since removed says that instead: no trainer is going to fix it. The class
    -- buttons are 148 wide, so the tag is as long as "(not learned)" and no longer.
    local function BlessingText(kind)
        if BW.BLESSING_GONE[kind] then
            return BW.BLESSING_GONE[kind] .. " |cffff5555(not in game)|r"
        end
        local label = BW.BLESSING_LABEL[kind] or tostring(kind)
        local info = BW.BLESSING_KINDS[kind]
        if kind ~= "auto" and not (info and BW.Knows(info.spell)) then
            return label .. " |cffff5555(not learned)|r"
        end
        return label
    end

    local function NextBlessing(cur)
        local kinds = BW.KnownBlessingKinds()
        for i, v in ipairs(kinds) do
            if v == cur then return kinds[(i % #kinds) + 1] end
        end
        return kinds[1]      -- the current pick is untrained: step back to Class default
    end

    -- Which blessing each CLASS gets, in two columns so nine rows don't run off the page. The
    -- geometry is built from the narrow width, so the right-hand column stays on the page.
    local CLASS_ROW_H = 30
    local CLASS_BTN_W = 148
    local CLASS_LABEL_W = 64
    local CLASS_COL = math.floor(MEASURE_W / 2)   -- 234: label, button, and air before the next one
    function L.BlessingClasses()
        L.Header("Blessing by class",
            "The defaults: Kings for anyone with a mana bar who never heals, Wisdom for the classes "
            .. "that might be your healer, Might for pure melee. Set a class here and that is the one "
            .. "suggested for every one of them. One person can still be set below.")
        local rowY = L.y
        for i, class in ipairs(BW.BLESSING_CLASS_ORDER) do
            local col, row = (i - 1) % 2, math.floor((i - 1) / 2)
            local x = PAD + col * CLASS_COL
            local y = rowY - row * CLASS_ROW_H
            local c = RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
            local name = class:sub(1, 1) .. class:sub(2):lower()
            local label = parent:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
            label:SetPoint("TOPLEFT", x, y - 4)
            label:SetWidth(CLASS_LABEL_W)
            label:SetJustifyH("LEFT")
            label:SetText(c and ("|c%s%s|r"):format(c.colorStr, name) or name)
            local btn = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
            btn:SetSize(CLASS_BTN_W, 22)
            btn:SetPoint("TOPLEFT", x + CLASS_LABEL_W + 6, y)
            local function show()
                local pick = BW.db.blessForClass[class]
                btn:SetText(pick and (BlessingText(pick):gsub("Blessing of ", ""))
                    or BW.BLESSING_LABEL.auto)
            end
            btn:SetScript("OnClick", function()
                local nextKind = NextBlessing(BW.db.blessForClass[class] or "auto")
                BW.db.blessForClass[class] = (nextKind ~= "auto") and nextKind or nil
                show()
                BW:Refresh()
            end)
            refreshers[#refreshers + 1] = show
        end
        L.y = rowY - math.ceil(#BW.BLESSING_CLASS_ORDER / 2) * CLASS_ROW_H
        L.Gap(BLOCK_GAP)
    end

    -- Who gets which blessing: one row per groupmate, filled in from the live group whenever the page
    -- is shown. Five rows is a full party; a raid shows your own group.
    function L.Blessings()
        L.Header("Who gets which blessing",
            "Anyone left on \"Class default\" follows the list above. You are the exception: you get "
            .. "Might unless you have trained the healer talents, since you are the one meleeing. On the "
            .. "row this is a suggestion: hover the suggested blessing to see why.")
        local rows = {}
        for i = 1, 5 do
            local label = parent:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
            label:SetPoint("TOPLEFT", PAD, L.y - 4)
            -- 150 px holds "Firstname Surname" in this font with room to spare, which is the point:
            -- the page has space, so it prints the whole name, unlike the row under the icons. No
            -- wrapping, so a name longer than anything we can think of clips instead of growing a
            -- second line and sitting on top of the next groupmate.
            label:SetWidth(150)
            label:SetWordWrap(false)
            label:SetJustifyH("LEFT")
            local btn = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
            btn:SetSize(300, 22)
            btn:SetPoint("TOPLEFT", PAD + 156, L.y)
            btn:SetScript("OnClick", function(self)
                if not self.full then return end
                local nextKind = NextBlessing(BW.db.blessFor[self.full] or "auto")
                BW.db.blessFor[self.full] = (nextKind ~= "auto") and nextKind or nil
                self:SetText(BlessingText(nextKind))
                BW:Refresh()
            end)
            rows[i] = { label = label, btn = btn }
            L.Gap(ROW_H + 4)
        end
        refreshers[#refreshers + 1] = function()
            local units = { "player" }
            for i = 1, 4 do units[#units + 1] = "party" .. i end
            for i, row in ipairs(rows) do
                local u = units[i]
                local name = u and UnitExists(u) and GetUnitName(u, true)
                row.full = name or nil
                row.btn.full = row.full
                if name then
                    local _, class = UnitClass(u)
                    row.label:SetText(LIB and LIB.ColorName(name, class) or name)
                    row.btn:SetText(BlessingText(BW.db.blessFor[name] or "auto"))
                    row.label:Show()
                    row.btn:Show()
                else
                    row.label:SetText(i == 1 and "|cff888888(nobody in your group)|r" or "")
                    row.btn:Hide()
                end
            end
        end
    end

    return L
end

function BW:BuildOptions()
    if self.panel then return end
    local panel = CreateFrame("Frame")
    panel.name = "BuffWarden"
    self.panel = panel
    local db = self.db

    -- Content sits in a frame that follows the page width; the lib scrolls the page when we tell it how
    -- tall we are (the 4th argument to RegisterOptionsPage).
    local f = CreateFrame("Frame", nil, panel)
    f:SetPoint("TOPLEFT", 6, -6)
    f:SetPoint("TOPRIGHT", -6, -6)
    f:SetHeight(10)
    local L = Layout(f)

    -- Title ------------------------------------------------------------------
    local title = f:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", PAD, L.y)
    title:SetText("BuffWarden |cff888888v" .. BW.version .. "|r")
    L.Gap(ROW_H)
    local sub = f:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    sub:SetPoint("TOPLEFT", PAD, L.y)
    sub:SetText("Shows the buffs you and your group are missing. Click an icon to cast it, or to ask the "
        .. "groupmate who has it.")
    L.Gap(Wrap(sub, f) + 6)

    local _, myClass = UnitClass("player")

    -- Bar --------------------------------------------------------------------
    L.Header("Bar")
    L.Check("Unlock the bar",
        "Shows a preview of the icons so you can drag the bar into place. Untick to lock it again.",
        function() return not db.locked end,
        function(v) BW:SetLocked(not v) end)   -- in combat SetLocked waits for combat to end
    L.Check("Hide in combat",
        "The icons can't change during combat, so by default they're hidden until it ends.",
        function() return db.hideInCombat end,
        function(v) db.hideInCombat = v; BW:ApplyCombatSetting() end)
    -- "While you're resting" and not "in cities", because that is the question the game will answer.
    -- A city and an inn are the same thing to IsResting, and nothing else the client offers separates
    -- a city from a quiet questing zone, so promising "cities" would be promising precision we do not
    -- have. Off by default: a setting that hides things is not one to spring on anybody.
    L.Check("Hide while resting",
        "Nothing on screen while you're resting - that's any major city and any inn, which is the same "
        .. "thing as far as the game will tell an addon. Buffs still count: /bwarden still reports what "
        .. "you're missing, and a ready check still answers. The bar comes straight back when you leave.",
        function() return db.hideResting end,
        function(v) db.hideResting = v; BW:Refresh() end)

    L.Stepper("Warn when a buff has less than", "The icon turns orange and shows the time left. Short "
        .. "buffs warn at a tenth of their duration instead (at least a minute).",
        function() return math.floor(db.threshold / 60 + 0.5) end,
        function(v) db.threshold = v * 60; BW:Refresh() end,
        1, 1, 15, function(v) return v .. " min left" end)

    L.Stepper("Icons on one line", "Everything BuffWarden shows - buffs, weapon buffs and the blessing "
        .. "buttons - sits on one line until there are this many, then a second line starts.",
        function() return db.perRow end,
        function(v) db.perRow = v; BW:Refresh() end,
        1, 2, 16, function(v) return v .. " icons" end)

    L.Check("Ignore groupmates who are far away",
        "Someone in another part of the zone - over 200 yards off, or on another map - isn't counted "
        .. "as missing a buff. This is about who is worth listing, not about what you can reach: "
        .. "BuffWarden never decides that, it lets you click and lets the game answer.",
        function() return db.ignoreFar end,
        function(v) db.ignoreFar = v; BW:Refresh() end)

    -- Which buffs --------------------------------------------------------------
    L.Header("Which buffs",
        "Untick a buff to stop watching it. Your own class's buffs show as gold (you cast them); group "
        .. "buffs from other classes show as grey (you ask for them). The three marked Tracking are not "
        .. "buffs at all - they are the minimap's ore, herb and treasure tracking, which you only ever "
        .. "turn on once. Untick one and BuffWarden stops mentioning it.")
    local rowY = L.y
    for i, def in ipairs(BW.BUFFS) do
        local col, row = (i - 1) % 2, math.floor((i - 1) / 2)
        -- Not every buff comes from a class spell: Well Fed is eaten, so it has no class and nothing
        -- to look a name up from. Fall back through what the buff does have.
        local name = BW.DisplayName(def)
        local classText = ""
        if def.class then
            local c = RAID_CLASS_COLORS and RAID_CLASS_COLORS[def.class]
            local pretty = def.class:sub(1, 1) .. def.class:sub(2):lower()
            classText = c and ("|c%s%s|r"):format(c.colorStr, pretty) or pretty
        elseif def.scope == "food" then
            classText = "|cff888888Food|r"
        elseif def.scope == "tracking" then
            classText = "|cff888888Tracking|r"
        end
        L.y = rowY - row * ROW_H
        L.Check(("|T%s:16:16|t %s  %s"):format(tostring(BW.IconFor(def)), name, classText), nil,
            function() return BW.BuffEnabled(def) end,
            function(v) db.disabled[def.key] = not v; BW:Refresh() end,
            PAD + col * COL_W,
            def.note or (def.scope == "self" and "A buff you put on yourself." or "A buff for the whole group."))
    end
    L.y = rowY - math.ceil(#BW.BUFFS / 2) * ROW_H

    if myClass == "DRUID" then
        -- Looked up each time it is shown, so "the tank" admits it when that is nobody right now:
        -- otherwise that choice looks exactly like "Only you" and nothing on screen says why.
        local thornsLabels = setmetatable({}, { __index = function(_, k)
            local label = BW.THORNS_LABEL[k] or tostring(k)
            if k == "tank" and IsInGroup() and not BW.AnyTankMarked() then
                return label .. " |cffff5555(none marked)|r"
            end
            return label
        end })
        L.Gap(BLOCK_GAP)
        L.Cycle("Thorns for", "Who you are reminded to put Thorns on. You are always one of them. "
            .. "Melee classes are warriors, rogues, paladins, shamans and druids: BuffWarden can't see "
            .. "who is healing. The tank is whoever the group has marked: right-click a portrait > "
            .. "Set Role > Tank, which the leader can do for anyone and each player for themselves.",
            BW.THORNS_CHOICES, thornsLabels,
            BW.ThornsFor,
            function(v) db.thornsFor = v; BW:Refresh() end)
    end

    if myClass == "PALADIN" then
        L.Check("Show a row of blessing buttons",
            "One button per blessing you know, all aimed at the person named under the row: pick the "
            .. "one they get, and the next name comes up. The row appears when someone needs a blessing, "
            .. "or when you target a player outside your group (not in dungeons).",
            function() return db.blessRow end,
            function(v) db.blessRow = v; BW:Refresh() end)
        L.Check("Name the next person under the row",
            "One line under the blessing row: who every blessing button goes to. It used to "
            .. "be a name under every icon, but the space under a single icon fits about seven "
            .. "characters and no Forever name is that short. Turn it off for a smaller row - every "
            .. "button's tooltip still says who it would go to.",
            function() return db.blessNames end,
            function(v) db.blessNames = v; BW:Refresh() end)
        L.BlessingClasses()
        L.Blessings()
        L.Check("Kings to everyone I can",
            "Off: the list above decides. On: Blessing of Kings for everyone you know it for, "
            .. "whatever their class. On the row this is a suggestion; you still pick.",
            function() return db.blessKings end,
            function(v) db.blessKings = v; BW:Refresh() end)
    end

    -- Weapon buffs ---------------------------------------------------------------
    L.Header("Weapon buffs")
    L.Check("Watch the buff on my weapons",
        "Sharpening stones, weightstones, oils, shaman imbues and a mage's imbue scrolls. Nothing is "
        .. "shown unless you have a "
        .. "usable stone or oil in your bags (or the imbue spell), and never for a fishing pole. It also "
        .. "works in combat and in battlegrounds: if it has less than ten minutes left when a fight "
        .. "starts, you can click it during the fight to apply it again.",
        function() return db.weaponBuffs end,
        function(v) db.weaponBuffs = v; BW:Refresh() end)
    if myClass == "SHAMAN" then
        -- The whole list stays, since a trainer visit changes it, but one you have not trained says
        -- so instead of looking available.
        local imbueLabels = setmetatable({}, { __index = function(_, k)
            local label = BW.IMBUE_LABEL[k] or tostring(k)
            if k ~= "auto" and not BW.Knows(k) then return label .. " |cffff5555(not learned)|r" end
            return label
        end })
        L.Cycle("Weapon imbue", "Which imbue to remind you about. It goes on your main hand. Pick one "
            .. "you have not trained and BuffWarden uses the best one you know instead.",
            { "auto", "Windfury Weapon", "Flametongue Weapon", "Frostbrand Weapon", "Rockbiter Weapon" },
            imbueLabels,
            function() return db.imbuePref end,
            function(v) db.imbuePref = v; BW:Refresh() end)
    elseif myClass == "MAGE" then
        -- Forever's mage imbue scrolls. Bag items, like the poisons below rather than the shaman
        -- imbues above, so the list says which ones you are out of instead of which you have trained.
        -- It also marks the ones your level is too low for, because a scroll you cannot use yet is a
        -- different kind of "no" from one you have run out of.
        local level = UnitLevel("player") or 1
        local rankOf = {}
        for _, e in pairs(BW.MAGE_IMBUES) do rankOf[e.name] = e.rank end
        local imbueLabels = setmetatable({}, { __index = function(_, k)
            local label = BW.MAGE_IMBUE_LABEL[k]
            if k == "auto" or k == "none" then return label end
            if (rankOf[k] or 0) > level then
                return label .. (" |cffff5555(level %d)|r"):format(rankOf[k])
            end
            if not BW.CarryingImbue(k) then return label .. " |cffff5555(none left)|r" end
            return label
        end })
        L.Cycle("Weapon imbue scroll", "Which imbue to remind you about on your main hand. Nothing is "
            .. "shown unless you are carrying a scroll you can use. Pick one you have none of and "
            .. "BuffWarden offers the best you do have, rather than going quiet.",
            BW.MAGE_IMBUE_CHOICES, imbueLabels,
            function() return db.mageImbuePref end,
            function(v) db.mageImbuePref = v; BW.ForgetEnhancers(); BW:Refresh() end)

        local famLabels = setmetatable({}, { __index = function(_, k)
            local label = BW.FAMILIAR_LABEL[k] or tostring(k)
            if k == "auto" or k == "none" then return label end
            if not BW.CarryingFamiliar(k) then return label .. " |cffff5555(none left)|r" end
            return label
        end })
        L.Cycle("Familiar", "Which familiar scroll to remind you about. All three give Intellect for an "
            .. "hour and only the amount differs, so Automatic means the best one in your bags - pick a "
            .. "smaller one if you are saving the good scrolls.",
            BW.FAMILIAR_CHOICES, famLabels,
            function() return db.familiarPref end,
            function(v) db.familiarPref = v; BW.ForgetEnhancers(); BW:Refresh() end)
    elseif myClass == "ROGUE" then
        -- Which poison goes on which hand is chosen on the bar now, by the click: every poison you
        -- carry gets an icon, left-click for the main hand and right-click for the off hand. What is
        -- left to set here is whether a hand is watched at all. The stored values stay "auto" and
        -- "none", so a hand somebody switched off before this keeps being off.
        -- The same sentence on both, because an (i) has to stand on its own.
        local POISON_NOTE = "Shows every poison you carry until this hand has one: left-click puts "
            .. "it on your main hand, right-click on your off hand. BuffWarden uses the strongest "
            .. "rank your level allows. A stone goes on beside the poison and is shown on its own."
        L.Check("Poison on my main hand", POISON_NOTE,
            function() return db.poisonMain ~= "none" end,
            function(v) db.poisonMain = v and "auto" or "none"; BW:Refresh() end)
        L.Check("Poison on my off hand", POISON_NOTE,
            function() return db.poisonOff ~= "none" end,
            function(v) db.poisonOff = v and "auto" or "none"; BW:Refresh() end)
    end
    L.Cycle("Which stone or oil", "A stone is matched to your weapon: blades sharpened, blunt weapons "
        .. "weighted. Oils fit any of them, so this decides when you carry both.",
        { "auto", "stone", "oil" },
        { auto = "Automatic",
          stone = "Always a stone", oil = "Always an oil" },
        function() return db.weaponPref end,
        function(v) db.weaponPref = v; BW:Refresh() end)

    -- Chat ---------------------------------------------------------------------
    L.Header("Chat")
    L.Check("List what's missing on a ready check",
        "Prints the buffs you can cast and the ones you're missing when someone starts a ready check.",
        function() return db.readyCheck end,
        function(v) db.readyCheck = v end)

    -- Minimap -------------------------------------------------------------------
    -- This is the one thing that survives from the shared YippYapp page. Grouping is fixed on now -
    -- there is always one YippYapp button - so the only choice left is whether BuffWarden is in it.
    --
    -- `~= false` and a guard on the function itself, so a library without it, or an answer it will not
    -- give, both read as "shown" - which is the default and the safe way round: a tick that says hidden
    -- when the icon is on screen sends somebody hunting for a bug.
    L.Header("Minimap")
    L.Check("Show BuffWarden in the minimap row",
        "All the YippYapp addons share one minimap button; clicking it opens a row with an icon for "
        .. "each. Untick this to leave BuffWarden out of that row. /bwarden still works, and so does "
        .. "the addon compartment.",
        function()
            if not (LIB and LIB.IsMinimapButtonShown) then return true end
            return LIB.IsMinimapButtonShown("BuffWarden") ~= false
        end,
        function(v)
            if LIB and LIB.SetMinimapButtonShown then LIB.SetMinimapButtonShown("BuffWarden", v) end
        end)

    -- Footer -------------------------------------------------------------------
    L.Gap(BEFORE_HEAD + BLOCK_GAP)
    local footer = f:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    footer:SetPoint("TOPLEFT", PAD, L.y)
    footer:SetText("|cffffd100/bwarden|r opens this page.  |cffffd100/bwarden help|r lists the commands.\n"
        .. "Part of YippYapp - addons for WoW: Forever that work even better together.")
    L.Gap(Wrap(footer, f) + 12)
    local height = -L.y
    f:SetHeight(height)

    -- LIB.AddHelp draws on the PANEL, not on this scroll child, so the y has to be converted: `f` sits
    -- 6 pixels below the panel's top, so a y measured in here is 6 further up out there. Six pixels is
    -- invisible and still wrong, which is the only reason it is spelled out.
    --
    -- The page scrolls (we hand RegisterOptionsPage a height), so the PANEL has to be tall enough to
    -- scroll as far as the help - otherwise the text exists and cannot be reached. AddHelp re-wraps
    -- itself whenever the window is resized, and a narrower window means more lines, so the height is
    -- taken again from LIB.HelpBottom on every refresh and on every resize rather than once here.
    local function Fit()
        if not (LIB and LIB.HelpBottom) then panel:SetHeight(height) return height end
        local bottom = LIB.HelpBottom(panel)
        local want = math.max(height, (bottom and -bottom or 0) + 12)
        panel:SetHeight(want)
        return want
    end

    local height2 = height
    if LIB and LIB.AddHelp then
        LIB.AddHelp(panel, HELP, L.y - 6 - 24)
        height2 = Fit()
        if LIB.OnOptionsResize then
            -- Registered AFTER AddHelp's own hook, so the text has already re-wrapped by the time this
            -- asks how far down it now reaches.
            LIB.OnOptionsResize(panel, Fit)
        end
    else
        panel:SetHeight(height)
    end

    -- Fill in the current values whenever the page is shown. The panel itself may already count as
    -- "shown" when Settings adopts it (so its OnShow never fires): refresh from the scroll child's OnShow,
    -- from Settings' own OnRefresh, and once now.
    local function Refresh()
        for _, r in ipairs(refreshers) do r() end
        if LIB and LIB.HelpBottom then Fit() end
    end
    panel:HookScript("OnShow", Refresh)
    f:SetScript("OnShow", Refresh)
    panel.OnRefresh = Refresh
    Refresh()

    -- Hosted in the YippYapp window (LibForever); an older lib without it gets a Blizzard page instead.
    if LIB and LIB.RegisterOptionsPage then
        self.category = LIB.RegisterOptionsPage("BuffWarden", panel, "BuffWarden", height2)
        self.hosted = self.category ~= nil
    end
    if not self.category and Settings and Settings.RegisterCanvasLayoutCategory then
        local category = Settings.RegisterCanvasLayoutCategory(panel, "BuffWarden")
        Settings.RegisterAddOnCategory(category)
        self.category = category
    end
end

function BW:OpenOptions()
    if not self.category then print(TAG .. ": the settings page isn't available.") return end
    -- Opening a window is protected in combat (Blizzard's panel goes through the game menu).
    if InCombatLockdown() then
        print(TAG .. ": settings can't be opened during combat.")
        return
    end
    -- Our own window first: a hosted page has no Blizzard category ID to open. Every path that fails
    -- says so, so a click never just does nothing.
    local open = LIB and (LIB.OpenAddonSettings or LIB.OpenYippYappSettings)
    if self.hosted and open then
        local ok, err = pcall(open, "BuffWarden")
        if ok then return end
        print(TAG .. ": couldn't open the YippYapp settings (" .. tostring(err) .. ").")
        return
    end
    local id = not self.hosted and self.category.GetID and self.category:GetID() or self.category.ID
    if id and Settings and Settings.OpenToCategory then
        Settings.OpenToCategory(id)
        return
    end
    print(TAG .. ": couldn't open the settings - type /bwarden help for the commands.")
end
