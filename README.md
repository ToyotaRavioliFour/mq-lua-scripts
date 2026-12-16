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

On the main character, then on every other character:

```
/lua run bulktrade
/lua run bulktrade worker
```

From the main character's window you can:

- Gather everyone at the nearest banker and trade armor to its assigned owners.
- Send the other characters to the guildmaster of the class they hold most of.
- **Swap bags** with a character, or have it **Refill** its bags from the bank.
- Scan your own armor and turn it in. Only the character running this window can turn armor in; workers never do.

| Command | Effect |
|---|---|
| `/bulktrade` | Toggle the window |
| `/bulktrade gm` | Send the other characters to their guildmasters |
| `/bulktrade abort` | Abort the current job |
| `/bulktrade leave` | Leave the session (worker) |
| `/bulktrade quit` | Stop the script |

Settings are in the `CFG` table near the top of `bulktrade/init.lua`.

Swap bags, Refill and the built-in turn-in have not been confirmed in game yet, so try them with a few items first.
