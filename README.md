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
