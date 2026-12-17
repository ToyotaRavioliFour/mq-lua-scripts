# MacroQuest Lua scripts

## epicpet

Summons a Magician's epic pet using the Orb of Mastery.

1. Pauses the CWTN Mage plugin (MQ2Mage) if it is loaded and running.
2. Destroys the Orb of Mastery if it has 0 charges.
3. Casts Summon Orb if a new Orb is needed. Memorizes the spell first if necessary, and sits until there is enough mana.
4. Moves the new Orb from the cursor into inventory.
5. Clicks the Orb to summon the pet, then resumes CWTN.

### Install

Copy the `epicpet` folder into your MacroQuest `lua` folder.

### Usage

On the Magician:

```
/lua run epicpet
/lua run epicpet force
```

From another character, using DanNet:

```
/dex <MageName> /lua run epicpet
```

Without `force`, the script stops if a pet is already up. With `force`, it dismisses the current pet first.

If you stop the script early with `/lua stop epicpet`, CWTN stays paused. Resume it with `/mag pause off`.

### Settings

At the top of `epicpet/init.lua`:

| Setting | Default | Meaning |
|---|---|---|
| `SUMMON_GEM` | `nil` | Gem used to memorize Summon Orb. `nil` means the last gem. |
| `MANA_WAIT_MAX` | `900` | Most seconds to sit waiting for mana. |

## armorturnin

Hands planar armor set pieces to the matching guildmaster, 4 per give window. Worn items are never touched.

Copy the `armorturnin` folder into your MacroQuest `lua` folder. Moving to the guildmaster needs MQ2Nav and a mesh for the zone.

```
/lua run armorturnin
/lua run armorturnin <set name>
/lua run armorturnin <set name> dry
/lua run armorturnin auto
```

With no arguments it opens a window, scans your bags and offers to run to the guildmaster for the set you have most of. With arguments it doesn't move: stand next to the guildmaster first. `dry` only lists the matching items.

In the window, click any set in the table to turn in that one instead.

Only the primary character can hand armor in (see bulktrade below). `dry` works on any character.

`/armorturnin` toggles the window and `/armorturnin quit` stops the script.

## groupinvite

Invites DanNet peers to your group and has each one accept. Needs MQ2DanNet.

Copy the `groupinvite` folder into your MacroQuest `lua` folder.

```
/lua run groupinvite
/lua run groupinvite Name1 Name2
```

With no arguments it opens a window where you can invite or disband selected characters. With names it invites those characters (up to 5).

`/groupinvite` toggles the window and `/groupinvite quit` stops the script.

## bulktrade

Sorts class armor between 2 to 7 characters on the same PC, so each one holds the classes you assign to it.

Copy the `bulktrade` folder into your MacroQuest `lua` folder. It needs MQ2Nav. MQ2DanNet is optional (it lets the window start the workers), and MQ2EasyFind is needed to leave The Bazaar for a guildmaster run.

Run it on every character:

```
/lua run bulktrade
```

There is always exactly one primary character, and everyone else is a worker. The primary has the window and is the only one that can turn in armor. It is `Bowner` until you choose another one.

To change it, click **Make primary** next to a character in the primary's window, or type `/bulktrade primary` on the character that should take over. Both ask for confirmation. The session, class owners and mules carry over to the new primary. The choice is saved in `armor_primary.txt` in the MacroQuest config folder, which `armorturnin` also follows.

From the primary character's window you can:

- Gather everyone at the nearest banker and trade armor to its assigned owners.
- Send the other characters to the guildmaster of the class they hold most of.
- **Swap bags** with a character, or have it **Refill** its bags from the bank.
- Scan your own armor and turn it in. Only the primary can turn armor in; workers never do.

| Command | Effect |
|---|---|
| `/bulktrade` | Toggle the window |
| `/bulktrade primary` | Make this character the primary (asks first) |
| `/bulktrade gm` | Send the other characters to their guildmasters |
| `/bulktrade abort` | Abort the current job |
| `/bulktrade leave` | Leave the session (worker) |
| `/bulktrade quit` | Stop the script |

Settings are in the `CFG` table near the top of `bulktrade/init.lua`.

Swap bags, Refill, changing the primary and the built-in turn-in have not been confirmed in game yet, so try them with a few items first.

## gemtrade

Has everyone in your group trade their Blue Diamonds, Diamonds, Jacinths, Black Sapphires, Rubies, Sapphires and Fire Emeralds to one character. Needs MQ2DanNet and MQ2Nav, with all characters on the same PC.

Copy the `gemtrade` folder into your MacroQuest `lua` folder. Start it on the character that should receive the gems, or name that character from any other group member:

```
/lua run gemtrade
/lua run gemtrade <Name>
```

Characters trade one after the other. Each one runs next to the receiver if it is within 100 units, and is skipped if it is further away. Only bags are searched, never the bank or worn items.

`/gemtrade stop` on the receiver stops everyone. The gem list and distances are at the top of `gemtrade/init.lua`.

This script has not been confirmed in game yet, so try it with a few gems first.

## cointrade

You and everyone in your group hand all carried platinum, gold, silver and copper to one character. Needs MQ2DanNet and MQ2Nav, with all characters on the same PC.

Copy the `cointrade` folder into your MacroQuest `lua` folder. Target the character that should receive the coin, or name it:

```
/lua run cointrade
/lua run cointrade <Name>
```

The receiver must be one of your own characters on MQ2DanNet and in the same zone; it does not have to be in the group. Characters trade one after the other. Each one runs next to the receiver if it is within 100 units, and is skipped if it is further away. Coin in the bank is never touched.

`/cointrade stop` stops everyone.

This script has not been confirmed in game yet, so try it with a little coin first.
