# BuffWarden

**See which buffs you and your group are missing, and fix them in one click. For WoW: Forever.**

BuffWarden shows a small row of icons for the buffs you're missing: your own self-buffs, and the group buffs
someone in your party can give. When you can cast a buff yourself, a click casts it on the groupmate who needs
it. When someone else has it, a click whispers them to ask. When nothing is missing, the row is gone.

> Built for WoW: Forever. Please report what you find.

## What it does

- **Your own buffs.** Inner Fire (and Shadowguard or Touch of Weakness for troll and undead priests), Mage
  Armor, Demon Skin, Paladin auras, Aspects, Trueshot Aura and Lightning or Water Shield, for the class
  that uses them.
- **Group buffs.** Power Word: Fortitude, Divine Spirit, Arcane Intellect, Mark of the Wild, Thorns and
  Blessings. Shadow Protection, Dampen Magic and Amplify Magic can be turned on in the settings. Thorns,
  Dampen and Amplify remind only the class that casts them: nobody else is told to ask for them. Dampen
  and Amplify pull opposite ways, so someone who has either one counts as done for both. A druid chooses
  who Thorns is for: everyone, melee classes and the tank, the druid and the tank, or the druid alone.
  The tank is whoever is marked as one with Set Role.
- **Gold icon: you can cast it.** The number shows how many who need it don't have it. A click casts it on
  the nearest one.
- **Grey icon: a groupmate has it.** A click whispers them: *"Could I get Arcane Intellect, please? :)"*.
  BuffWarden only suggests groupmates who are high enough level to have the spell, and only asks for a talent
  buff like Divine Spirit once someone in the group is seen carrying it.
- **Orange icon: running out soon.** Under 5 minutes left by default (change it in the settings); short
  buffs warn at a tenth of their duration. The icon shows the time left.
- **Blessings.** You should carry one Blessing from each paladin in the group, each a different one. As a
  paladin you get a row
  with one button per Blessing you know, all lit and all aimed at the player named under the row: you
  pick which blessing they get, and the next name comes up. The tooltip suggests one, and the suggestions
  suit a dungeon or levelling group: Kings for anyone with a mana bar who never heals (mage, warlock,
  hunter), Wisdom for the classes that might be your healer (priest, druid, shaman, paladin), Might for
  pure melee. Hunters are never offered Might: in this client Blessing of Might is melee attack power,
  which does nothing for a shot, while Kings gives them 10% agility. Set the suggestion per class or per
  person in the settings. The row appears when somebody needs a blessing from you, and a blessing they
  already have from another paladin is framed red. Target a player who is not
  in your group, out in the world, and the row
  comes up for them even when nobody else needs anything: every blessing aimed at them, and the ones they
  already have framed red. A groupmate targeted, or anyone inside a dungeon, raid or battleground, changes
  nothing. Right-click is always you. With another paladin in the group, someone who
  already has your usual blessing from them is suggested the next one that helps instead.
- **Weapon buffs.** Sharpening stones, weightstones, oils and shaman imbues, with one click to apply the
  right one from your bags. A stone is matched to your weapon, and nothing is shown unless you carry one
  that fits (never for a fishing pole).
- **Poisons, for rogues.** Every poison you carry gets an icon, at the strongest rank your level
  allows. Left-click puts it on your main hand, right-click on your off hand, and the row stays until
  both hands are coated. In the settings you can leave a hand out. A weapon takes a poison and a
  sharpening stone at the same time, so a rogue who carries stones is reminded of those too, for each
  hand that has none.
- **It knows what you are.** BuffWarden reads your own class, level, talents, weapons and trained
  spells, so advice meant for a tank doesn't reach a healer. Other players stay private: their spec is
  not readable and BuffWarden never guesses at it.
- **Ready check.** Optionally lists what you can cast and what you're missing in chat.

**Weapon buffs work in combat.** The game doesn't hide a stone, oil, poison or imbue the way it hides
buffs, so BuffWarden keeps showing it during a fight. If it has less than ten minutes left when the fight
starts, its icon stays clickable: dim while there is time, bright when it is running out, and a click applies it
again. For a rogue, each hand gets the poison it already has. One with more time left shows if it runs out
in a long fight, but can only be applied after the fight.

Other buffs can't be read in combat on Forever; the bar keeps its pre-pull state and updates when combat ends.
It hides in combat by default (you can keep it shown in the settings; it then wears a small clock until
combat ends). In battlegrounds and during some encounters the game hides buffs outside combat too, and
BuffWarden then shows only your weapon buffs rather than guessing at the rest.

## Getting started

1. Install BuffWarden.
2. Left-click the BuffWarden icon on the minimap to unlock the bar (or type `/bwarden unlock`). If you
   use several YippYapp addons, the icon sits behind the YippYapp button there.
3. Drag the preview where you want it, then left-click the icon again to lock it.

### Commands

| Command | What it does |
|---|---|
| `/bwarden` | Open the settings |
| `/bwarden unlock` / `lock` | Show a preview to move the bar / lock it |
| `/bwarden reset` | Put the bar back in its default spot |
| `/bwarden scale <0.5-2>` | Resize the bar |
| `/bwarden time <seconds>` | Count a buff as missing when less than this is left |
| `/bwarden status` | List what's missing in chat |
| `/bwarden help` | All commands |

`/buffwarden` works too.

Settings are under **Options → AddOns → YippYapp → BuffWarden**: which buffs to watch, hiding in combat and
the ready-check list. Right-clicking the minimap icon opens them too.

## Part of YippYapp

BuffWarden is part of **YippYapp**, a set of addons for WoW: Forever that work even better together. Each one
works fully on its own. With more of them installed:

- **One minimap button.** They share a single YippYapp button on the minimap. Click it for a row with each
  addon's icon. BuffWarden's own settings decide whether it appears in that row.
- **One place for settings.** Each addon has its own page under **Options → AddOns → YippYapp**, and
  BuffWarden's carries its help text at the bottom.
- **One group in the AddOn list.** They appear together under **YippYapp** in the in-game AddOn list.
- **AutoFeed** keeps one-button macros for your best food, water, potions, scrolls and bandages. Together
  they cover your buffs: BuffWarden the class buffs from you and your group, AutoFeed the scroll and food
  buffs from your bags.

Other YippYapp addons:
- **Guildhall** is your guild's crafting directory: who can craft what, who has it and who wants it.
- **Skillwright** plans the cheapest or fastest route to max skill in a profession.

## Installing from source

Releases will come through CurseForge. To run the source directly:

1. Clone this repo into `Interface\AddOns\BuffWarden`.
2. Clone [LibForever-1.0](https://github.com/vBaustad/LibForever-1.0) into `BuffWarden\Libs\LibForever-1.0`.
   The packaged releases include it automatically.

## License

MIT. Bundles LibStub, CallbackHandler-1.0, LibDataBroker-1.1 and LibDBIcon-1.0 (see LICENSE).
