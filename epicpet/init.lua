-- epicpet: summon a pet with the Magician epic (Orb of Mastery -> Manifest Elements)
--
-- Flow:
--   1. Destroy any Orb of Mastery in inventory that has 0 charges.
--   2. If no charged Orb is left, memorize (if needed) and cast Summon Orb.
--   3. Click the Orb to summon the pet.
--
-- Usage: /lua run epicpet          (only summons if no pet is up)
--        /lua run epicpet force    (dismisses the current pet first)
local mq = require('mq')

local EPIC        = 'Orb of Mastery'
local SUMMON_SPELL = 'Summon Orb'
local SUMMON_GEM  = nil   -- gem to mem Summon Orb into if not memmed; nil = last gem
local MANA_WAIT_MAX = 900 -- max seconds to sit waiting for mana before giving up

local args = { ... }
local force = args[1] and args[1]:lower() == 'force'
local me = mq.TLO.Me

local function say(msg, ...)
    printf('\at[epicpet]\ax ' .. msg, ...)
end

local function cursorEmpty()
    return mq.TLO.Cursor.ID() == nil
end

-- If the Orb is on the cursor, /autoinventory it (retrying) until the cursor is clear.
-- Returns true if the cursor holds no Orb afterwards.
local function stashOrb()
    for _ = 1, 5 do
        if mq.TLO.Cursor.Name() ~= EPIC then return true end
        say('Moving %s from cursor to inventory.', EPIC)
        mq.cmd('/autoinventory')
        mq.delay(2000, function() return mq.TLO.Cursor.Name() ~= EPIC end)
    end
    if mq.TLO.Cursor.Name() == EPIC then
        say('\arCould not autoinventory %s (inventory full?).', EPIC)
        return false
    end
    return true
end

-- Wait out a cast (start then finish). Returns true if a cast happened.
local function waitForCast(startTimeout)
    mq.delay(startTimeout or 2000, function() return me.Casting() ~= nil end)
    local started = me.Casting() ~= nil
    mq.delay(20000, function() return me.Casting() == nil end)
    return started
end

-- Return a list of every Orb of Mastery in top-level inventory slots and bags.
-- The Orb is LORE, so there is at most one. FindItem searches worn slots,
-- top-level inventory and bags. Returns nil if no Orb is found.
local function findOrb()
    local it = mq.TLO.FindItem('=' .. EPIC)
    if not it() then return nil end
    local slot, slot2 = it.ItemSlot(), it.ItemSlot2()
    local orb = { item = it, charges = it.Charges() or 0 }
    if slot2 ~= nil and slot2 >= 0 and slot >= 23 then
        orb.pack, orb.slot = slot - 22, slot2 + 1       -- inside a bag
        orb.where = string.format('pack%d slot %d', orb.pack, orb.slot)
    else
        orb.slot = slot                                 -- worn or top-level slot
        orb.where = string.format('inventory slot %d', slot)
    end
    return orb
end

-- Pick up the orb at the given location and destroy it, but only after
-- confirming the cursor really holds an empty Orb of Mastery.
local function destroyOrb(orb)
    if not cursorEmpty() then
        mq.cmd('/autoinventory')
        mq.delay(2000, cursorEmpty)
        if not cursorEmpty() then
            say('\arCursor is not empty, refusing to pick up the Orb.')
            return false
        end
    end

    if orb.pack then
        mq.cmdf('/itemnotify in pack%d %d leftmouseup', orb.pack, orb.slot)
    else
        mq.cmdf('/itemnotify %d leftmouseup', orb.slot)
    end
    mq.delay(2000, function() return not cursorEmpty() end)

    local cur = mq.TLO.Cursor
    if cur.Name() == EPIC and (cur.Charges() or -1) == 0 then
        mq.cmd('/destroy')
        mq.delay(2000, cursorEmpty)
        say('Destroyed an empty %s.', EPIC)
        return true
    end

    say('\arCursor holds "%s" (charges %s), not an empty Orb. Putting it back.',
        tostring(cur.Name()), tostring(cur.Charges()))
    mq.cmd('/autoinventory')
    mq.delay(2000, cursorEmpty)
    return false
end

-- Sit until current mana reaches `needed`. Returns false on timeout.
local function waitForMana(needed)
    if (me.CurrentMana() or 0) >= needed then return true end

    say('Need %d mana for %s, have %d. Sitting to meditate.', needed, SUMMON_SPELL, me.CurrentMana())
    local deadline = os.time() + MANA_WAIT_MAX
    local lastReport = os.time()
    while (me.CurrentMana() or 0) < needed do
        if os.time() >= deadline then
            say('\arStill short on mana after %d seconds, giving up.', MANA_WAIT_MAX)
            return false
        end
        -- Stay seated (something may stand us up, e.g. getting hit)
        if not me.Sitting() and not me.Casting() and not me.Moving() then
            mq.cmd('/sit')
        end
        if os.time() - lastReport >= 30 then
            say('Meditating: %d / %d mana.', me.CurrentMana(), needed)
            lastReport = os.time()
        end
        mq.delay(1000)
    end
    say('Mana ready (%d).', me.CurrentMana())
    return true
end

-- Cast Summon Orb, memorizing it first if needed (and restoring the old spell after).
local function summonOrb()
    if not me.Book(SUMMON_SPELL)() then
        say('\ar%s is not in your spellbook.', SUMMON_SPELL)
        return false
    end

    local gem = me.Gem(SUMMON_SPELL)()
    local restoreSpell, memGem
    if not gem then
        memGem = SUMMON_GEM or me.NumGems()
        restoreSpell = me.Gem(memGem).Name()
        say('Memorizing %s in gem %d.', SUMMON_SPELL, memGem)
        mq.cmdf('/memspell %d "%s"', memGem, SUMMON_SPELL)
        mq.delay(30000, function() return me.Gem(SUMMON_SPELL)() ~= nil end)
        if not me.Gem(SUMMON_SPELL)() then
            say('\arFailed to memorize %s.', SUMMON_SPELL)
            return false
        end
    end

    mq.delay(30000, function() return me.SpellReady(SUMMON_SPELL)() end)

    for attempt = 1, 3 do
        if not waitForMana(mq.TLO.Spell(SUMMON_SPELL).Mana() or 0) then
            return false
        end
        if me.Sitting() then mq.cmd('/stand') end
        say('Casting %s (attempt %d).', SUMMON_SPELL, attempt)
        mq.cmdf('/cast "%s"', SUMMON_SPELL)
        waitForCast(3000)
        -- Summoned items land on the cursor; allow time for the cast to land
        mq.delay(12000, function()
            if mq.TLO.Cursor.Name() == EPIC then return true end
            local o = findOrb()
            return o ~= nil and o.charges > 0
        end)
        if mq.TLO.Cursor.Name() == EPIC then
            if not stashOrb() then return false end
            break
        end
        local o = findOrb()
        if o and o.charges > 0 then break end
        mq.delay(5000, function() return me.SpellReady(SUMMON_SPELL)() end)
    end

    if restoreSpell and restoreSpell ~= SUMMON_SPELL then
        say('Restoring %s to gem %d.', restoreSpell, memGem)
        mq.cmdf('/memspell %d "%s"', memGem, restoreSpell)
    end

    -- Only count it as a success if the Orb we now have actually has charges
    local newOrb = findOrb()
    return newOrb ~= nil and newOrb.charges > 0
end

---------------------------------------------------------------------------
-- CWTN plugin (MQ2Mage) pause/resume. Only resumes if we were the ones who paused it.

local CWTN_PLUGIN = 'MQ2Mage'
local CWTN_CMD    = '/mag'

local function cwtnLoaded()
    return mq.TLO.Plugin(CWTN_PLUGIN).IsLoaded() == true
end

local function cwtnPaused()
    return mq.TLO.CWTN.Paused() == true
end

local function pauseCwtn()
    if not cwtnLoaded() then return false end
    if cwtnPaused() then
        say('CWTN already paused, will leave it paused.')
        return false
    end
    say('Pausing CWTN.')
    mq.cmdf('/squelch %s pause on', CWTN_CMD)
    mq.delay(2000, cwtnPaused)
    -- Let anything CWTN had in progress (a cast, etc.) finish
    mq.delay(15000, function() return me.Casting() == nil end)
    return true
end

local function resumeCwtn()
    say('Resuming CWTN.')
    mq.cmdf('/squelch %s pause off', CWTN_CMD)
end

---------------------------------------------------------------------------

local function main()

if me.Class.ShortName() ~= 'MAG' then
    say('\arNot a Magician, exiting.')
    return
end

if me.Pet.ID() > 0 then
    if not force then
        say('Pet already up (%s). Use "force" to replace it.', me.Pet.CleanName())
        return
    end
    say('Dismissing current pet.')
    mq.cmd('/pet get lost')
    mq.delay(3000, function() return me.Pet.ID() == 0 end)
end

-- If a freshly summoned Orb is sitting on the cursor, put it away first
if not stashOrb() then return end

-- Destroy the Orb if it is empty (it is LORE, so a new one can't be summoned
-- while the old one exists)
local orb = findOrb()
if orb then
    say('Found %s in %s with %d charge(s).', EPIC, orb.where, orb.charges)
    if orb.charges == 0 then
        if not destroyOrb(orb) then return end
        if findOrb() then
            say('\arEmpty %s is still in inventory after destroy attempt, stopping.', EPIC)
            return
        end
        orb = nil
    end
else
    say('No %s in inventory.', EPIC)
end

if not orb then
    say('No charged %s found, summoning a new one.', EPIC)
    if not summonOrb() then
        say('\arCould not get a new %s.', EPIC)
        return
    end
end

local item = mq.TLO.FindItem('=' .. EPIC)
if (item.TimerReady() or 0) > 0 then
    say('\ay%s not ready (%ds left).', EPIC, item.TimerReady())
    return
end

if me.Sitting() then mq.cmd('/stand') end
mq.delay(5000, function() return not me.Moving() and me.Casting() == nil end)

-- The Orb must be in inventory (not on the cursor) before it can be clicked
if not stashOrb() then return end
if not cursorEmpty() then
    say('\arSomething else is on the cursor (%s), not clicking the Orb.', tostring(mq.TLO.Cursor.Name()))
    return
end

say('Clicking %s...', EPIC)
mq.cmdf('/useitem "%s"', EPIC)
waitForCast(2000)
mq.delay(5000, function() return me.Pet.ID() > 0 end)

if me.Pet.ID() > 0 then
    say('\agPet summoned: %s', me.Pet.CleanName())
else
    say('\arNo pet after clicking %s (interrupted? fizzled?).', EPIC)
end

end -- main

local wePaused = pauseCwtn()
local ok, err = pcall(main)
-- Never leave the Orb on the cursor before handing control back to CWTN
stashOrb()
if wePaused then resumeCwtn() end
if not ok then say('\arError: %s', tostring(err)) end
