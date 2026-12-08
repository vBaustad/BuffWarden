local ADDON, BW = ...

-- The buffs BuffWarden watches. Matched by aura name (enUS), so every rank counts, and the
-- group version (Prayer of Fortitude, Gift of the Wild...) satisfies the single-target one.
--
--   key       saved-variable key (BuffWardenDB.disabled[key] turns it off)
--   class     the class that provides it
--   names     any of these auras on the unit satisfies the buff
--   cast      spells to cast, best first; the first one the player knows is used
--   scope     "group" = cast on everyone in the group, "self" = only on yourself,
--             "blessing" = one per paladin in the group, "food" = eaten, not cast (all special-cased
--             in Core)
--   who       nil = everyone, "mana" = only classes that use mana
--   choosesWho  the one who casts it chooses who is reminded about (BW.ThornsFor)
--   spellID   any rank of the spell; its texture is the icon (works even when you can't cast it)
--   icon      fallback icon path, only if the client doesn't know the spell ID
--   minLevel  level a groupmate needs before we suggest asking them for it (their spellbooks can't be read)
--   noAsk     a group buff we never suggest asking another player for: only its own class is reminded
--   talent    a talent spell: only suggest asking when someone in the group already carries the buff,
--             since that proves one of them has the talent
--   short     a short, cheap buff you recast often (Battle Shout). Its own rules, all optional:
--               warnPct = share of the aura's own duration (read from the aura) that counts as running
--               out, instead of the long-buff setting; warnMin = never less than this many seconds,
--               power/cost = only remind when you have this much of that power to cast it,
--               groupOnly = only remind while in a group
--   note      settings tooltip text, when the default "buff for you / for the group" isn't enough
--   tankOnly  only reminded about while you ARE the tank, which your own talents decide (see
--             SPEC_ROLES); before any points are spent, the group's role or a shield in the off
--             hand. The player's own tick always wins either way.
--   default   false = off until turned on in the settings (or /bwarden toggle <key>)

BW.MANA_CLASSES = {
    PRIEST = true, MAGE = true, WARLOCK = true, DRUID = true,
    PALADIN = true, SHAMAN = true, HUNTER = true,
}

-- There is no Blessing of Sanctuary in Forever, and no Salvation or Light since hotfix push 113139 on
-- build 70707, which deleted 1038, 19977-19979, 25890 and 25895 from the client's Spell and SpellName
-- tables. That leaves Might, Wisdom and Kings (plus Freedom, Protection and Sacrifice, which aren't
-- stat blessings). So a tank gets Kings, or Might - don't add any of the three back. A spell called
-- Blessing of Light still exists, 26650, but it has no skill line and no paladin trains it.
local BLESSINGS = {
    "Blessing of Might", "Blessing of Wisdom", "Blessing of Kings",
    "Greater Blessing of Might", "Greater Blessing of Wisdom", "Greater Blessing of Kings",
    -- These three take the slot as well, and they are here so we never offer to overwrite one.
    "Blessing of Sacrifice", "Blessing of Freedom", "Blessing of Protection",
}

-- Which blessings are cast for a moment rather than kept up. All of them occupy the same
-- one-per-paladin slot - the client says so itself, in the spell description it shows the player:
-- "Players may only have one Blessing on them per Paladin at any one time" appears verbatim on
-- Might, Wisdom, Kings, Freedom, Protection AND Sacrifice, on every player rank,
-- and on none of the 20-odd unrelated "Blessing of ..." spells in the game. But the durations split
-- them in two: the maintenance blessings all last 3600 seconds, while Protection is 6-10, Freedom is
-- 10 and Sacrifice is 30.
--
-- That difference is why they need their own list rather than just being added above. The ordinary
-- "running out soon" test warns at max(60, duration/10), so a 30-second aura is expiring from the
-- instant it lands - and HasMyBlessing skips anything expiring. Putting Sacrifice in the names list
-- alone would therefore have changed nothing at all, and BuffWarden would still have told a paladin
-- to re-bless over a Sacrifice they cast on purpose. While one of these is up, our blessing IS on
-- that person; when it falls off, the normal one is suggested again.
BW.BLESSING_SITUATIONAL = {
    ["Blessing of Sacrifice"] = true,
    ["Blessing of Freedom"] = true,
    ["Blessing of Protection"] = true,
}
BW.BLESSING_NAMES = BLESSINGS

-- Which blessing a paladin can pick for someone. Whether WE have it is asked of our spellbook. Another
-- paladin's can't be read, so `level` is when the client trains it (spelllevels.BaseLevel, build
-- 71037: 19740 at 4, 19742 at 14, 20217 at 20), and it only decides whether to suggest asking them.
-- It is also the order the fallbacks lean on.
-- Forever has only one "spec" per class and it is named after the class, so there is nothing to read
-- about anyone ELSE's talents: their choice comes from class, role and the player. Our own talents we
-- can read - see SPEC_ROLES.
BW.BLESSING_KINDS = {
    might  = { spell = "Blessing of Might", level = 4 },
    wisdom = { spell = "Blessing of Wisdom", level = 14 },
    kings  = { spell = "Blessing of Kings", level = 20 },
}
BW.BLESSING_LABEL = {
    auto = "Class default", might = "Blessing of Might", wisdom = "Blessing of Wisdom",
    kings = "Blessing of Kings",
}
-- Picks the game has since taken away, as an old saved table can still hold them. This is only the
-- words for the settings: nothing else reads it, so nothing can offer, queue or cast one, and
-- BlessingFor finds no spell for the kind and goes on to what anyone else of that class gets. The
-- saved value is left alone. The page says what happened, and one click on it clears it.
BW.BLESSING_GONE = {
    salvation = "Blessing of Salvation",
    light     = "Blessing of Light",
}

-- Who Thorns can be for: the druid's choice (a player's feedback, 2026-11-22: "not everyone needs
-- thorns in my group, just me and the tank in dungeons"). Each choice holds the one before it, and
-- the druid is in all of them. "everyone" is the default: what it was before there was a choice.
BW.THORNS_CHOICES = { "everyone", "melee", "tank", "self" }
BW.THORNS_LABEL = {
    everyone = "Everyone",
    melee = "Melee classes and the tank",
    tank = "You and the tank",
    self = "Only you",
}
-- The classes "melee" means, by class and never by spec, which we can't read for anyone else. So the
-- three that might be healing are in: Thorns on a resto shaman costs one cast, and leaving the class
-- out would drop every enhancement shaman, feral druid and paladin in melee. A hunter is out on the
-- same ground that keeps Might off one: they fight at range.
BW.MELEE_CLASSES = { WARRIOR = true, ROGUE = true, PALADIN = true, SHAMAN = true, DRUID = true }

-- What each of a class's three talent tabs means, in the client's own tab order. Only the classes
-- a rule actually asks about are here: the profile is class-general, so add one when something needs
-- it rather than guessing ahead for eight classes nothing reads.
BW.SPEC_ROLES = {
    PALADIN = { "healer", "tank", "melee" },   -- Holy, Protection, Retribution
}

-- The fallback for when talents can't be read: talents only a healing paladin spends points on, and
-- we can read our OWN spellbook. It misses a healer who hasn't reached them, which is exactly why
-- the talents themselves are the better signal.
BW.PALADIN_HEALER_SIGNS = { "Divine Favor", "Holy Shock" }
-- The order the blessing row shows its buttons in.
BW.BLESSING_ORDER = { "might", "wisdom", "kings" }

-- The default per class, aimed at dungeons and levelling (raids are PallyPower's job).
--
-- Both sources the player gave us agree that Kings is where a caster ends up: their own priority
-- list put Kings on the casters outright, and the Classic guide made it "the secondary when mana
-- regen isn't an issue". The first version of this table was written when Kings was out of reach, so
-- it read the guide's Wisdom line and stopped there. With Kings actually trainable, 10% of every
-- stat is the better half of that source for anyone who is not fighting their mana bar.
--
-- Who is still fighting it: whoever is HEALING. A healer's output is mana, full stop, and Kings
-- gives them nothing they can spend. Spec is not readable in Forever - one class, one "spec" - so
-- the four classes that might be the healer keep Wisdom, on the same rule that built this table in
-- the first place: take the CHEAPER mistake. Wisdom on a damage-dealer is still worth something;
-- Kings on a healer costs them the resource they actually run out of.
--
-- So the first question is "can this class be the healer", not "does it cast":
--   might be the healer    -> Wisdom  (priest, druid, shaman, paladin)
--   never heals, has mana  -> Kings   (mage, warlock, hunter)
--   never heals, no mana   -> a second question, below (warrior, rogue)
--
-- The healer rule alone would hand Might's classes Kings too, since they cannot heal either. It
-- doesn't, and the reason is its own rule rather than an unstated exception: for a class with no
-- mana bar, Might and Kings are weighed against each other on their own numbers. Every number below
-- is from this client, so the line is checkable rather than inherited:
--
--   Blessing of Might, from spelleffect, is flat attack power per rank:
--     +14 at level 4, +25 at 12, +40 at 22, +61 at 32, +83 at 42, +112 at 52, +133 at 60
--   Blessing of Kings is aura 137, 10% of every stat.
--   chrclasses carries the conversion PER CLASS, and it is not the same for everyone - reading one
--   class's number as everybody's would be wrong. From this build:
--       class    AP/str  AP/agi  rangedAP/agi
--       warrior    2       0        2
--       paladin    2       0        0
--       shaman     2       0        0
--       druid      2       0        0
--       hunter     1       1        2
--       rogue      1       1        2
--       priest     1       0        0
--       mage       1       0        0
--       warlock    1       0        0
--   So Kings buys a warrior 0.2 x strength in attack power, a rogue 0.1 x (strength + agility) -
--   about 30 at level 60 against Might's 133 - and a hunter almost nothing from strength, while
--   giving them 0.2 x agility of the RANGED attack power their shots actually use.
--
--   Careful with the rogue, though: agility is their primary stat and their gear is full of it, so
--   Kings applies its 10% to a much larger pool than strength, and each point also buys crit, dodge
--   and armour that attack power does not. That extra is NOT measurable from this database - there
--   is no agility-to-crit table in this build - so the only part we can compare honestly is the
--   attack power, and there Might's 133 against roughly 30 is not close. The rogue line rests on
--   that gap, not on a claim that Kings is worth less to a rogue than to a warrior. Per point it is
--   worth more; it is simply nowhere near Might on damage.
--
--   AttackPowerPerStrength is 2 for a warrior, and 0 per agility. MEASURED in game as
--   well, not just read from the table: a level 20 paladin with 83 strength hovers attack power and
--   the tooltip says "212 (206 +6)", "Increased by Strength" - and 83 x 2 + 20 x 3 - 20 is exactly
--   206, with the 6 a separate bonus outside the formula. The same tooltip gives the other end of
--   the conversion: "Every 14 Attack Power adds 1 damage per second".
--
-- So Kings is worth 0.2 x strength in attack power, and it would need 5 x the Might rank in
-- strength to draw level: 125 for rank 2, 305 for rank 4, 665 for rank 7. That bar climbs as fast
-- as the player does, because Might ranks up with them - which means there is no crossover in
-- practice at all, not merely a late one. A dungeon-geared 60 carries roughly 300-350 strength
-- against rank 7's 665. (A crossover at "125 strength" was calculated once during this work by
-- holding Might frozen at rank 2 while strength grew. It is wrong for that reason, and it is
-- recorded here so nobody re-derives it: the ranks move.)
--
-- That leaves one clean argument instead of two, one of which was false. For a melee class with no
-- mana, Kings is never about damage: Might simply wins there, at every level, in our gear. Kings is
-- about the 10% stamina and agility - health, armour, dodge - which is what the source's "Kings
-- when very well geared" really meant, and it is why a warrior the group has marked TANK gets Kings
-- from the role rule while everyone else gets Might. The same holds for a rogue, on the
-- attack-power comparison above rather than on any claim about what agility is worth.
--
-- We cannot tell a fury warrior from a protection warrior without an inspect, and guessing a spec
-- from a weapon is the mistake we already made once by reading a shield as "tank".
--
-- A tank is handled by the role rule, not here, and there is no Sanctuary in this game to give one.
-- The tooltip says "(class default)" wherever this is a guess, so a wrong one is visible and one
-- click from fixed - and a per-class value the player has chosen always wins over all of it.
--   kind     what to use once the paladin knows it
--   fallback what to use until then, best first (Kings is level 20, Wisdom 14, Might 4)
BW.BLESSING_BY_CLASS = {
    WARRIOR = { kind = "might",  fallback = { "might" }, why = "warriors swing, and have no mana" },
    ROGUE   = { kind = "might",  fallback = { "might" }, why = "no mana" },
    -- Hunters look like an attack-power class and are not, in this client. Blessing of Might is
    -- effect aura 99 (attack power), while Aspect of the Hawk and Trueshot Aura are aura 124
    -- (RANGED attack power) - two separate stats in 1.60 data, both in use. So Might does nothing
    -- for a hunter's shots, and chrclasses says why Kings does: RangedAttackPowerPerAgility is 2 for
    -- a hunter, so 10% agility is the only one of the two blessings that touches a shot at all.
    -- Not Might, ever.
    HUNTER  = { kind = "kings",  fallback = { "wisdom", "might" },
                why = "Might is melee only, so 10% of everything beats it" },
    MAGE    = { kind = "kings",  fallback = { "wisdom", "might" },
                why = "never healing, so 10% of every stat beats mana regen (class default)" },
    -- Life Tap turns health into mana, so mana regen was never a warlock's limit anyway.
    WARLOCK = { kind = "kings",  fallback = { "wisdom", "might" },
                why = "warlocks tap for mana, so Kings beats Wisdom" },
    -- The four that might be holding the group up. Kings gives a healer nothing to spend.
    -- A shadow priest and a boomkin lose out here, and they are the honest cost of not being able
    -- to read another player's spec: with an inspect we could tell them apart and give those two
    -- Kings as well. That is the argument for doing the inspect work, and this table is what makes
    -- it worth more than it was.
    PRIEST  = { kind = "wisdom", fallback = { "might" }, why = "priests heal on mana (class default)" },
    DRUID   = { kind = "wisdom", fallback = { "might" },
                why = "druids heal on mana, and feral ones pay to shift (class default)" },
    SHAMAN  = { kind = "wisdom", fallback = { "might" },
                why = "Kings gives a healer nothing to spend (class default)" },
    PALADIN = { kind = "wisdom", fallback = { "might" }, why = "paladins heal on mana (class default)" },
}

-- The order the settings list them in.
BW.BLESSING_CLASS_ORDER = {
    "WARRIOR", "PALADIN", "HUNTER", "ROGUE", "PRIEST", "SHAMAN", "MAGE", "WARLOCK", "DRUID",
}

BW.BUFFS = {
    -- Group buffs -------------------------------------------------------------
    { key = "fortitude", spellID = 1243, class = "PRIEST", scope = "group", minLevel = 1,
      names = { "Power Word: Fortitude", "Prayer of Fortitude" },
      cast = { "Power Word: Fortitude" },
      icon = "Interface\\Icons\\Spell_Holy_WordFortitude" },
    { key = "spirit", spellID = 14752, class = "PRIEST", scope = "group", who = "mana",
      minLevel = 30, talent = true,
      names = { "Divine Spirit", "Prayer of Spirit" },
      cast = { "Divine Spirit" },
      icon = "Interface\\Icons\\Spell_Holy_DivineSpirit" },
    { key = "shadowprot", spellID = 976, class = "PRIEST", scope = "group", default = false,
      minLevel = 30,
      names = { "Shadow Protection", "Prayer of Shadow Protection" },
      cast = { "Shadow Protection" },
      icon = "Interface\\Icons\\Spell_Shadow_AntiShadow" },
    { key = "intellect", spellID = 1459, class = "MAGE", scope = "group", who = "mana", minLevel = 1,
      names = { "Arcane Intellect", "Arcane Brilliance" },
      cast = { "Arcane Intellect" },
      icon = "Interface\\Icons\\Spell_Holy_MagicalSentry" },
    -- Dampen and Amplify Magic: a mage casts them on any party member ("the targeted party member"),
    -- ten minutes each (spellduration 600000 for every rank, build 70959), trained from 12 and 18.
    -- They pull opposite ways, so which one you want depends on the fight and both start off - a
    -- CurseForge comment asked for them (2026-11-20). Each counts the other as done: a person who
    -- carries either is left alone, so ticking both can never make the two fight over somebody, and
    -- another mage's choice is never cast over. `noAsk`, as with Thorns: nobody is told to ask.
    { key = "dampen", spellID = 604, class = "MAGE", scope = "group", default = false, noAsk = true,
      names = { "Dampen Magic", "Amplify Magic" }, cast = { "Dampen Magic" },
      note = "Less damage from spells, and less healing too. Off until you tick it. Someone who has "
          .. "Amplify Magic counts as done, so the two never fight over a person.",
      icon = "Interface\\Icons\\Spell_Nature_AbolishMagic" },
    { key = "amplify", spellID = 1008, class = "MAGE", scope = "group", default = false, noAsk = true,
      names = { "Amplify Magic", "Dampen Magic" }, cast = { "Amplify Magic" },
      note = "More healing taken, and more damage from spells too. Off until you tick it. Someone "
          .. "who has Dampen Magic counts as done, so the two never fight over a person.",
      icon = "Interface\\Icons\\Spell_Holy_FlashHeal" },
    { key = "wild", spellID = 1126, class = "DRUID", scope = "group", minLevel = 1,
      names = { "Mark of the Wild", "Gift of the Wild" },
      cast = { "Mark of the Wild" },
      icon = "Interface\\Icons\\Spell_Nature_Regeneration" },
    -- Thorns is cast on one target at a time, but any number of people can carry it: the spell says
    -- "the friendly target", lasts ten minutes (spellduration 600000 for 467 and 9910, build 70790),
    -- and has none of the "only one ... per Paladin" wording the blessings carry. It used to be kept
    -- on the druid alone because "one target" had been read as "one person" (the user, 2026-11-14:
    -- "man kan gi thorns til alle i gruppa"). `noAsk`: nobody else is told to ask the druid for it -
    -- a ten-minute buff would put that request on everyone's bar six times an hour. That everyone
    -- CAN carry it doesn't mean everyone needs it, so the druid chooses who (`choosesWho`).
    { key = "thorns", spellID = 467, class = "DRUID", scope = "group", noAsk = true, choosesWho = true,
      note = "Damages whoever hits the one wearing it. A druid can choose who it is for, below this list.",
      names = { "Thorns" }, cast = { "Thorns" },
      icon = "Interface\\Icons\\Spell_Nature_Thorns" },
    { key = "blessing", label = "Blessings", spellID = 19740, class = "PALADIN", scope = "blessing", minLevel = 4,
      names = BLESSINGS,
      -- Core picks the blessing per target (BLESSING_BY_CLASS and the player's overrides); this
      -- list is only asked "do you know any blessing at all", so its order means nothing.
      cast = { "Blessing of Wisdom", "Blessing of Might", "Blessing of Kings" },
      icon = "Interface\\Icons\\Spell_Holy_FistOfJustice" },

    -- Self buffs --------------------------------------------------------------
    { key = "innerfire", spellID = 588, class = "PRIEST", scope = "self",
      names = { "Inner Fire" }, cast = { "Inner Fire" },
      icon = "Interface\\Icons\\Spell_Holy_InnerFire" },
    -- The two racial priest buffs: trolls train Shadowguard from level 20, the undead Touch of Weakness
    -- from 10 (raceMask 128 and 16 in the trainer data). Ten minutes, gone sooner once hit,
    -- and nobody else can have them, so it is our own spellbook that decides who sees which.
    { key = "shadowguard", spellID = 18137, class = "PRIEST", scope = "self",
      names = { "Shadowguard" }, cast = { "Shadowguard" },
      icon = "Interface\\Icons\\Spell_Nature_LightningShield" },
    { key = "touchofweakness", spellID = 2652, class = "PRIEST", scope = "self",
      names = { "Touch of Weakness" }, cast = { "Touch of Weakness" },
      icon = "Interface\\Icons\\Spell_Shadow_DeadofNight" },
    { key = "magearmor", label = "Armor", spellID = 168, class = "MAGE", scope = "self",
      names = { "Frost Armor", "Ice Armor", "Mage Armor", "Molten Armor" },
      cast = { "Molten Armor", "Mage Armor", "Ice Armor", "Frost Armor" },
      icon = "Interface\\Icons\\Spell_Frost_FrostArmor02" },
    { key = "demonarmor", label = "Armor", spellID = 687, class = "WARLOCK", scope = "self",
      names = { "Demon Skin", "Demon Armor", "Fel Armor" },
      cast = { "Fel Armor", "Demon Armor", "Demon Skin" },
      icon = "Interface\\Icons\\Spell_Shadow_RagingScream" },
    -- `palette` means these are ALTERNATIVES, not a list: only one can be up, and which one you want
    -- depends on what you are doing right now, so the row shows every one you have trained and you
    -- pick. It used to offer Devotion and nothing else, so a retribution paladin who had trained
    -- Retribution Aura was told to cast the tanking one.
    --
    -- `names` is also the order they appear in, and it is the order they are trained in.
    --
    -- Hunter aspects, warlock armours and shaman shields are the same shape. They are deliberately
    -- NOT marked: the row is a paladin thing today, and marking them would put a palette on classes
    -- that have never had one without anybody having asked for it.
    { key = "aura", label = "Aura", spellID = 465, class = "PALADIN", scope = "self", palette = true,
      names = { "Devotion Aura", "Retribution Aura", "Concentration Aura", "Sanctity Aura",
                "Shadow Resistance Aura", "Frost Resistance Aura", "Fire Resistance Aura",
                "Crusader Aura" },
      cast = { "Devotion Aura" },
      icon = "Interface\\Icons\\Spell_Holy_DevotionAura" },
    { key = "aspect", label = "Aspect", spellID = 13165, class = "HUNTER", scope = "self",
      names = { "Aspect of the Hawk", "Aspect of the Monkey", "Aspect of the Cheetah",
                "Aspect of the Pack", "Aspect of the Wild", "Aspect of the Beast",
                "Aspect of the Viper", "Aspect of the Dragonhawk" },
      cast = { "Aspect of the Dragonhawk", "Aspect of the Hawk", "Aspect of the Monkey" },
      icon = "Interface\\Icons\\Spell_Nature_RavenForm" },
    { key = "trueshot", spellID = 19506, class = "HUNTER", scope = "self",
      names = { "Trueshot Aura" }, cast = { "Trueshot Aura" },
      icon = "Interface\\Icons\\Ability_TrueShot" },
    { key = "shield", label = "Shield", spellID = 324, class = "SHAMAN", scope = "self",
      names = { "Lightning Shield", "Water Shield" },
      cast = { "Water Shield", "Lightning Shield" },
      icon = "Interface\\Icons\\Spell_Nature_LightningShield" },
    -- Thorns is a group buff now (with Mark of the Wild above). There is no Omen of Clarity here: in
    -- Forever it is a passive (no duration, the passive flag set, in every build from 70009 to
    -- 70755), and a passive cannot be cast - the row could only ever have offered a button that did
    -- nothing.

    -- Righteous Fury is threat, so it belongs to a tanking paladin and nobody else - and to a holy
    -- paladin it is dangerous, which is why the shield alone can't decide this: holy paladins carry
    -- one too. Our own talents say which we are.
    { key = "righteousfury", spellID = 25780, class = "PALADIN", scope = "self",
      tankOnly = true, default = false,
      names = { "Righteous Fury" }, cast = { "Righteous Fury" },
      note = "Tanking only: more threat from your Holy attacks. Shown when your talents say you are "
          .. "the tank - before you have spent any, when the group marks you tank or you carry a "
          .. "shield. Tick to always show it, untick to never.",
      icon = "Interface\\Icons\\Spell_Holy_SealOfFury" },

    -- Food ---------------------------------------------------------------------
    -- Well Fed comes from eating, not from a spell, so there is nothing to cast: the click runs
    -- AutoFeed's food macro when you have AutoFeed, and otherwise the icon just tells you.
    -- spellID 19705 is a Well Fed aura, so the icon is the buff's own (Spell_Misc_Food), not a food item's.
    { key = "wellfed", spellID = 19705, scope = "food",
      names = { "Well Fed" },
      cast = {},
      note = "The buff from eating proper food. With AutoFeed installed, a click eats your best food.",
      icon = "Interface\\Icons\\Spell_Misc_Food" },

    -- A mage familiar: an hour of Intellect that happens to bring an animal with it. `cast` is empty
    -- on purpose - there is no spell to learn, the scroll in your bag does it - so this entry is found
    -- by its aura and fixed by an item, which is the same shape as Well Fed above.
    -- `label` because this one tick covers Cat, Frog and Rat: named from its spellID it read as
    -- "Cat Familiar", which is the icon's spell and not what the setting does.
    { key = "familiar", label = "Familiar", spellID = 1302303, class = "MAGE", scope = "familiar",
      names = { "Cat Familiar", "Frog Familiar", "Rat Familiar" },
      cast = {},
      note = "Needs a familiar scroll in your bags. Lasts an hour, and only one can be out.",
      icon = "Interface\\Icons\\Spell_Nature_Polymorph" },

    -- Short buffs -------------------------------------------------------------
    -- Battle Shout is short (its duration is read from the aura) and costs rage, which drains to nothing
    -- out of combat. Buffs can't be
    -- read in combat on Forever, so this only reminds out of combat, in a group, while you still have the
    -- rage to shout (typically right after a fight).
    { key = "battleshout", spellID = 6673, class = "WARRIOR", scope = "self",
      names = { "Battle Shout" }, cast = { "Battle Shout" },
      short = { warnPct = 0.1, warnMin = 10, power = "RAGE", cost = 10, groupOnly = true },
      note = "Only in a group and when you have the rage for it; warns when a tenth of it is left.",
      icon = "Interface\\Icons\\Ability_Warrior_BattleShout" },

    -- Minimap tracking ---------------------------------------------------------
    -- These are not buffs, and they are in this table for exactly one reason: the settings page and
    -- `/bwarden toggle <key>` both walk BW.BUFFS, so being here is what makes them switchable off like
    -- everything else. Everything else about them is different, which is why Compute skips them and
    -- they get their own row instead of a place on the bar:
    --
    --   * THEY NEVER EXPIRE. The choice lives in the `minimapTrackedInfov4` CVar and survives logging
    --     out, so this is a one-time setup rather than a buff that fell off. The icon can only ever
    --     show until you press it once, and then it is gone on that character for good.
    --   * THEY ARE NOT MUTUALLY EXCLUSIVE on this client. The client's own tracking menu builds
    --     independent checkboxes with an "uncheck all", and C_Minimap.SetTracking takes a boolean per
    --     type - minerals and herbs can both be on. So this is NOT a palette like the paladin auras
    --     above, where only one can be up and the row is therefore a choice. There is nothing to pick.
    --   * TURNING ONE ON IS A FUNCTION CALL, not a cast: C_Minimap.SetTracking. So the row needs no
    --     secure button, and that is what lets it hide itself in combat - a secure button cannot.
    --
    -- Not read as auras. All three carry a flag in Attributes[1] that a visible aura like Devotion Aura
    -- does not, which fits you never seeing "Find Minerals" among your buffs. The state comes from
    -- C_Minimap.GetTrackingInfo instead, whose `active` is documented non-nilable - a definite answer,
    -- which is rare enough in this addon to be worth saying out loud.
    --
    -- `cast` is what decides whether you have the profession, through the same Knows() every other
    -- entry uses. Two spellIDs share each name (2383/8387 Find Herbs, 2580/8388 Find Minerals) and a
    -- character is taught one or the other, so nothing here may depend on which ID it was.
    { key = "trackminerals", spellID = 2580, scope = "tracking",
      names = {}, cast = { "Find Minerals" },
      note = "Needs Mining. Ore stops showing on your minimap when this is off, and nothing says so.",
      icon = "Interface\\Icons\\Spell_Fire_FlameTounge" },
    { key = "trackherbs", spellID = 2383, scope = "tracking",
      names = {}, cast = { "Find Herbs" },
      note = "Needs Herbalism. Herbs stop showing on your minimap when this is off.",
      icon = "Interface\\Icons\\Spell_Nature_NatureTouchGrow" },
    { key = "tracktreasure", spellID = 2481, scope = "tracking",
      names = {}, cast = { "Find Treasure" },
      note = "Dwarves only - it comes with the race rather than a profession.",
      icon = "Interface\\Icons\\INV_Misc_Bag_10" },
}

-- ---------------------------------------------------------------------------
-- Weapon buffs: stones, weightstones and oils (temporary weapon enchants)
-- ---------------------------------------------------------------------------
-- Item ids and kinds come from the Forever client's own item data (item class 0/8, "Item Enhancement"),
-- not from item names, which are translated. rank orders them weakest to strongest.
BW.WEAPON_ENHANCERS = {
    [2862]  = { kind = "sharpening", rank = 1 },   -- Rough Sharpening Stone
    [2863]  = { kind = "sharpening", rank = 2 },   -- Coarse
    [2871]  = { kind = "sharpening", rank = 3 },   -- Heavy
    [7964]  = { kind = "sharpening", rank = 4 },   -- Solid
    [12404] = { kind = "sharpening", rank = 5 },   -- Dense
    [18262] = { kind = "sharpening", rank = 6 },   -- Elemental
    [23122] = { kind = "sharpening", rank = 7 },   -- Consecrated
    [3239]  = { kind = "weightstone", rank = 1 },  -- Rough Weightstone
    [3240]  = { kind = "weightstone", rank = 2 },  -- Coarse
    [3241]  = { kind = "weightstone", rank = 3 },  -- Heavy
    [7965]  = { kind = "weightstone", rank = 4 },  -- Solid
    [12643] = { kind = "weightstone", rank = 5 },  -- Dense
    [20744] = { kind = "oil", rank = 1 },          -- Minor Wizard Oil
    [20745] = { kind = "oil", rank = 2 },          -- Minor Mana Oil
    [20750] = { kind = "oil", rank = 3 },          -- Wizard Oil
    [20748] = { kind = "oil", rank = 4 },          -- Brilliant Mana Oil
    [20749] = { kind = "oil", rank = 5 },          -- Brilliant Wizard Oil
    [23123] = { kind = "oil", rank = 6 },          -- Blessed Wizard Oil
}

-- Which stone a weapon takes, by the weapon's own subclass: blades get sharpened, blunt weapons weighted.
-- Oils go on any of them, so they are allowed everywhere and chosen by preference instead.
BW.WEAPON_KIND_BY_SUBCLASS = {
    [0] = "sharpening", [1] = "sharpening",       -- axes
    [7] = "sharpening", [8] = "sharpening",       -- swords
    [15] = "sharpening", [6] = "sharpening",      -- daggers, polearms
    [4] = "weightstone", [5] = "weightstone",     -- maces
    [10] = "weightstone", [13] = "weightstone",   -- staves, fist weapons
}

BW.FISHING_POLE_SUBCLASS = 20

-- Shaman weapon imbues, best first for the automatic choice. The spell goes on the main hand.
BW.SHAMAN_IMBUES = { "Windfury Weapon", "Flametongue Weapon", "Frostbrand Weapon", "Rockbiter Weapon" }

-- Mage scrolls ---------------------------------------------------------------
-- Forever gives mages a scroll system of their own: 40 items with AllowableClass 128, which is mage
-- and nothing else. Two families of them are buffs, which is what a comment on the addon asked for,
-- and the rest are abilities - Cryoblast is a nuke, Polymorph is Polymorph. Those are deliberately
-- absent: a reminder about a nuke is not a reminder.
--
-- RANK IS THE SCROLL'S OWN REQUIRED LEVEL, which is the game saying which is stronger rather than us
-- deciding. That matters most for the imbues, where the sixteen are not ranks of one thing but
-- different effects at different levels - Flame and Manablade do unrelated jobs - so there is no way
-- to order them by goodness, and "auto" means the highest-level one you are carrying. Someone who
-- wants Manablade asks for Manablade.
--
-- These go on the weapon the way an oil does: used out of the bag, not cast. So they travel the ITEM
-- path, and the one thing nobody has confirmed in game is whether the imbue then shows up in the
-- temporary enchant slot that C_Item.GetWeaponEnchantInfo reports. The mage imbues apply their
-- enchantment through spell effect 360, while oils and the shaman's modern Flametongue use 54, which
-- IS the temporary-enchant effect. 360 is also what the shaman's older ranks use, so it is probably
-- the same thing - but probably is not knowledge, and `/bwarden debug` prints what the slot actually
-- says so the question takes one look rather than another round of reasoning.
BW.MAGE_IMBUES = {
    [274947] = { name = "Lesser Flame",  rank = 5 },
    [275067] = { name = "Chillknife",    rank = 5 },
    [277485] = { name = "Frost",         rank = 16 },
    [277486] = { name = "Striking",      rank = 16 },
    [277487] = { name = "Baleflame",     rank = 16 },
    [277488] = { name = "Iceknife",      rank = 16 },
    [277489] = { name = "Spark",         rank = 16 },
    [277494] = { name = "Accuracy",      rank = 25 },
    [277495] = { name = "Quickening",    rank = 25 },
    [277496] = { name = "Balefrost",     rank = 25 },
    [277497] = { name = "Flame",         rank = 25 },
    [277498] = { name = "Manablade",     rank = 25 },
    [277500] = { name = "Greater Flame", rank = 46 },
    [277501] = { name = "Greater Frost", rank = 46 },
    [277502] = { name = "Precision",     rank = 46 },
    [277503] = { name = "Spellbreak",    rank = 46 },
}

-- In the order the settings page offers them, which is the order they become available.
BW.MAGE_IMBUE_CHOICES = { "auto", "Lesser Flame", "Chillknife", "Frost", "Striking", "Baleflame",
    "Iceknife", "Spark", "Accuracy", "Quickening", "Balefrost", "Flame", "Manablade",
    "Greater Flame", "Greater Frost", "Precision", "Spellbreak", "none" }
BW.MAGE_IMBUE_LABEL = setmetatable({
    auto = "Automatic",
    none = "Don't remind me about imbues",
}, { __index = function(_, k) return "Imbue " .. tostring(k) end })

-- The familiars ARE strict tiers, unlike the imbues: all three apply the same aura to you - MOD_STAT
-- on Intellect - and only the amount changes, +2, +6, +12. So "the best one you can use" is a real
-- answer here, and the preference exists only for somebody hoarding the good scrolls.
--
-- They last an hour, so they expire like any other buff and the usual warning applies. And the aura
-- lands on the CASTER, not on the pet: the summon effect targets a summon point while the stat aura
-- targets unit 1, the caster. That is why this needs no pet API at all - it is an ordinary buff on you
-- that happens to bring an animal along.
BW.MAGE_FAMILIARS = {
    [275069] = { name = "Rat Familiar",  rank = 5 },
    [277483] = { name = "Frog Familiar", rank = 16 },
    [277493] = { name = "Cat Familiar",  rank = 25 },
}
BW.FAMILIAR_CHOICES = { "auto", "Cat Familiar", "Frog Familiar", "Rat Familiar", "none" }
BW.FAMILIAR_LABEL = {
    auto = "Automatic",
    ["Cat Familiar"] = "Cat (+12 Intellect)",
    ["Frog Familiar"] = "Frog (+6 Intellect)",
    ["Rat Familiar"] = "Rat (+2 Intellect)",
    none = "Don't remind me about familiars",
}
BW.IMBUE_LABEL = {
    auto = "Best one I know",
    ["Windfury Weapon"] = "Windfury Weapon",
    ["Flametongue Weapon"] = "Flametongue Weapon",
    ["Frostbrand Weapon"] = "Frostbrand Weapon",
    ["Rockbiter Weapon"] = "Rockbiter Weapon",
}

-- Rogue poisons: the items the Poisons recipes make (skill line 40, build 70755), with each item's
-- RequiredLevel from itemsparse. rank orders the ranks of one poison; level keeps a rank you cannot
-- use yet off the bar. Occult, Atrophic, Numbing and Sebacious are in the client's recipe list too,
-- at 54-60. Whether a trainer teaches them is not in the data - listing them costs nothing if nobody
-- ever carries one.
BW.POISONS = {
    [6947]   = { kind = "instant", rank = 1, level = 20 },   -- Instant Poison
    [6949]   = { kind = "instant", rank = 2, level = 28 },
    [6950]   = { kind = "instant", rank = 3, level = 36 },
    [8926]   = { kind = "instant", rank = 4, level = 44 },
    [8927]   = { kind = "instant", rank = 5, level = 52 },
    [8928]   = { kind = "instant", rank = 6, level = 60 },
    [2892]   = { kind = "deadly", rank = 1, level = 30 },    -- Deadly Poison
    [2893]   = { kind = "deadly", rank = 2, level = 38 },
    [8984]   = { kind = "deadly", rank = 3, level = 46 },
    [8985]   = { kind = "deadly", rank = 4, level = 54 },
    [20844]  = { kind = "deadly", rank = 5, level = 60 },
    [10918]  = { kind = "wound", rank = 1, level = 32 },     -- Wound Poison
    [10920]  = { kind = "wound", rank = 2, level = 40 },
    [10921]  = { kind = "wound", rank = 3, level = 48 },
    [10922]  = { kind = "wound", rank = 4, level = 56 },
    [226374] = { kind = "occult", rank = 1, level = 54 },    -- Occult Poison
    [234444] = { kind = "occult", rank = 2, level = 60 },
    [3775]   = { kind = "crippling", rank = 1, level = 20 }, -- Crippling Poison
    [3776]   = { kind = "crippling", rank = 2, level = 50 },
    [5237]   = { kind = "mindnumbing", rank = 1, level = 24 },  -- Mind-numbing Poison
    [6951]   = { kind = "mindnumbing", rank = 2, level = 38 },
    [9186]   = { kind = "mindnumbing", rank = 3, level = 52 },
    [217347] = { kind = "atrophic", rank = 1, level = 60 },  -- Atrophic Poison
    [217346] = { kind = "numbing", rank = 1, level = 60 },   -- Numbing Poison
    [217345] = { kind = "sebacious", rank = 1, level = 60 }, -- Sebacious Poison
}

-- The order of the poison row: the damage poisons first, then the ones that slow or weaken.
BW.POISON_ORDER = { "instant", "deadly", "wound", "occult", "crippling", "mindnumbing",
    "atrophic", "numbing", "sebacious" }

-- A WEAPON HAS TWO PLACES FOR A COAT, AND A ROGUE USES BOTH: a poison and a sharpening stone at once
-- (the user, 2026-11-14). The client data says why. The classic poisons enchant through spell effect
-- 360 - the same effect as the shaman's Rockbiter and Flametongue - while every stone and oil uses
-- effect 54, and the client's ItemEnchantType has Temporary (2) and Imbue (3) as separate types.
-- C_Item.GetWeaponEnchantInfo hands back one row per place, so a poisoned and sharpened blade is two
-- rows. BuffWarden read the first row that had anything on it, which made a stone count as a poison
-- and the other way round.
--
-- So a row is told apart by its ENCHANT ID, not by its enchantType or its position: the IDs below are
-- what each poison in BW.POISONS puts on the blade (the effect's MiscValue[0], build 1.60.1.70790),
-- and none of the 18 stones and oils in BW.WEAPON_ENHANCERS uses any of them. The value says which
-- place the poison takes. Four new poisons - Occult, Atrophic, Numbing, Sebacious - enchant through
-- effect 54 like a stone, so they take the stone's place and leave no room for one: "temp".
BW.POISON_ENCHANTS = {
    [323] = "imbue", [324] = "imbue", [325] = "imbue", [623] = "imbue", [624] = "imbue",
    [625] = "imbue",                                                      -- Instant Poison I-VI
    [7] = "imbue", [8] = "imbue", [626] = "imbue", [627] = "imbue", [2630] = "imbue",  -- Deadly I-V
    [703] = "imbue", [704] = "imbue", [705] = "imbue", [706] = "imbue",  -- Wound Poison I-IV
    [22] = "imbue", [603] = "imbue",                                      -- Crippling Poison I-II
    [35] = "imbue", [23] = "imbue", [643] = "imbue",                      -- Mind-numbing I-III
    [7542] = "temp", [7651] = "temp",                                     -- Occult Poison I-II
    [7256] = "temp", [7255] = "temp", [7254] = "temp",                    -- Atrophic, Numbing, Sebacious
}

-- Which poison each of those enchant IDs is (same IDs, same build), so the in-combat button for a hand
-- can coat it again with the poison that is on it now rather than the first one in the bags.
BW.POISON_KIND_BY_ENCHANT = {
    [323] = "instant", [324] = "instant", [325] = "instant", [623] = "instant", [624] = "instant",
    [625] = "instant",
    [7] = "deadly", [8] = "deadly", [626] = "deadly", [627] = "deadly", [2630] = "deadly",
    [703] = "wound", [704] = "wound", [705] = "wound", [706] = "wound",
    [22] = "crippling", [603] = "crippling",
    [35] = "mindnumbing", [23] = "mindnumbing", [643] = "mindnumbing",
    [7542] = "occult", [7651] = "occult",
    [7256] = "atrophic", [7255] = "numbing", [7254] = "sebacious",
}
