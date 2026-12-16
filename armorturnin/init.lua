--[[
    armorturnin - Hand planar armor set pieces to the matching guildmaster.

    UI mode (no arguments):
        /lua run armorturnin
            Opens the Armor Turn-In window and scans your bags/general inventory. The set with
            the most pieces is offered in a Yes/No prompt. Yes = navigate to that set's GM with
            MQ2Nav and hand the pieces in on arrival (the Yes click is the confirmation).
            No = back to idle; click "Scan Inventory" to be prompted again, or click any set in
            the table to be prompted for that one instead.
            If the chosen GM can't be reached (no mesh / no path / nav stopped short / timeout /
            despawned), another GM of the SAME set in this zone that is reachable is offered.
        /armorturnin         -- toggle (hide/show) the window
        /armorturnin quit     -- stop the script
        Closing the window with its X button stops the script.

    Headless mode (any arguments given - the original CLI behaviour, no movement):
        /lua run armorturnin <set name>         -- e.g. /lua run armorturnin Ethereal Mist
        /lua run armorturnin <set name> dry     -- list matching items only, give nothing
        /lua run armorturnin dry                -- auto-detect from target/nearby GM + list only
        /lua run armorturnin auto               -- auto-detect from target/nearby GM and give
        (dry / --dry-run / -n are all accepted, anywhere in the arguments)
        Headless mode does NOT move your character. Stand next to the guildmaster first.

    Primary character:
        Only the primary character can hand armor in. Its name is kept in
        <config folder>\armor_primary.txt (default: Bowner), shared with bulktrade. Change it
        there with "Make primary" or /bulktrade primary. "dry" works on any character.

    Notes:
        * Only items in general inventory (pack slots 23-34) and inside bags are given.
          Equipped (worn) items are never touched.
        * Items are given 4 at a time (NPC give window limit).
        * UI navigation needs MQ2Nav loaded and a nav mesh for the zone. Nav cannot cross
          zones: the guildmaster must be in your current zone.
]]

local mq = require('mq')
local ImGui = require('ImGui')

---------------------------------------------------------------------------
-- CONFIG: armor sets. Edit GM names here if your server differs.
-- gms: every guildmaster that accepts THIS set (first = primary). Alternates are only ever
--      chosen from the same set's list - never from another set of the same class.
-- Item names are matched case-insensitively and exactly (whole name).
---------------------------------------------------------------------------
local ARMOR_SETS = {
    { set = 'Imbrued',           gms = { 'Virtuoso Ciadus', 'Virtuoso Legilwan', 'Virtuoso Zoama' },
                                 class = 'Bard',
      items = { 'Imbrued Platemail Helm', 'Imbrued Platemail Breastplate', 'Imbrued Platemail Vambraces',
                'Imbrued Platemail Bracer', 'Imbrued Platemail Gauntlets', 'Imbrued Platemail Greaves',
                'Imbrued Platemail Boots' } },
    { set = 'Anthemion',         gms = { 'Savage Lord Cedrean', 'Savage Lord Dwev', 'Savage Lord Etherat' },
                                 class = 'Beastlord',
      items = { 'Anthemion Skullcap', 'Anthemion Jerkin', 'Anthemion Armbands', 'Anthemion Wristguard',
                'Anthemion Gloves', 'Anthemion Leggings', 'Anthemion Boots' } },
    { set = 'Shadow Rage',       gms = { 'Trelli Steelswinger' },
                                 class = 'Berserker',
      items = { 'Shadow Rage Helm', 'Shadow Rage Tunic', 'Shadow Rage Sleeves', 'Shadow Rage Wristguard',
                'Shadow Rage Gloves', 'Shadow Rage Leggings', 'Shadow Rage Boots' } },
    { set = 'Ethereal Mist',     gms = { 'High Priest Elikor', 'High Priest Eliwan', 'High Priest Vasil' },
                                 class = 'Cleric',
      items = { 'Ethereal Mist Helm', 'Ethereal Mist Chestplate', 'Ethereal Mist Vambraces', 'Ethereal Mist Bracers',
                'Ethereal Mist Gauntlets', 'Ethereal Mist Greaves', 'Ethereal Mist Boots' } },
    { set = 'Vermiculated',      gms = { 'Hierophant Trilawyth' },
                                 class = 'Druid',
      items = { 'Vermiculated Crown', 'Vermiculated Tunic', 'Vermiculated Armplates', 'Vermiculated Bracelet',
                'Vermiculated Gloves', 'Vermiculated Leggings', 'Vermiculated Boots' } },
    { set = 'Insidious',         gms = { 'Phantasmist Abaur', 'Phantasmist Salkith', 'Phantasmist Tairon' },
                                 class = 'Enchanter',
      items = { 'Insidious Halo', 'Insidious Robe', 'Insidious Sleeves', 'Insidious Manacle',
                'Insidious Gloves', 'Insidious Pantaloons', 'Insidious Slippers' } },
    { set = 'Apothic',           gms = { 'Arch Mage Deidus', 'Arch Mage Narik', 'Arch Mage Olera' },
                                 class = 'Magician',
      items = { 'Apothic Crown', 'Apothic Robe', 'Apothic Sleeves', 'Apothic Warband',
                'Apothic Gloves', 'Apothic Kilt', 'Apothic Boots' } },
    { set = 'Shiverback-Hide',   gms = { 'Grandmaster Chendra', 'Grandmaster Limsa', 'Grandmaster Vohar' },
                                 class = 'Monk',
      items = { 'Shiverback-Hide Jerkin', 'Shiverback-Hide Armbands', 'Shiverback-Hide Wristbands',
                'Shiverback-Hide Gloves', 'Shiverback-Hide Leggings', 'Shiverback-Hide Boots' } },
    { set = 'Blighted',          gms = { 'Warlock Vesthin' },
                                 class = 'Necromancer',
      items = { 'Blighted Skullcap', 'Blighted Robe', 'Blighted Sleeves', 'Blighted Armband',
                'Blighted Gloves', 'Blighted Trousers', 'Blighted Boots' } },
    { set = 'Valorium',          gms = { 'Crusader Difur', 'Crusader Gimil' },
                                 class = 'Paladin',
      items = { 'Valorium Helmet', 'Valorium Chestplate', 'Valorium Vambraces', 'Valorium Bracers',
                'Valorium Gauntlets', 'Valorium Greaves', 'Valorium Boots' } },
    { set = 'Thorny Vine',       gms = { 'Warder Elwysaie' },
                                 class = 'Ranger',
      items = { 'Thorny Vine Helm', 'Thorny Vine Chestplate', 'Thorny Vine Vambraces', 'Thorny Vine Bracer',
                'Thorny Vine Gauntlets', 'Thorny Vine Greaves', 'Thorny Vine Boots' } },
    { set = 'Woven Shadow',      gms = { 'Assassin Daran', 'Assassin Mirot', 'Assassin Rysarieul' },
                                 class = 'Rogue',
      items = { 'Woven Shadow Helm', 'Woven Shadow Chestplate', 'Woven Shadow Vambraces', 'Woven Shadow Bracer',
                'Woven Shadow Gauntlets', 'Woven Shadow Greaves', 'Woven Shadow Boots' } },
    { set = 'Umbral Platemail',  gms = { 'Grave Lord Dreavud' },
                                 class = 'Shadowknight',
      items = { 'Umbral Platemail Helm', 'Umbral Platemail Breastplate', 'Umbral Platemail Vambraces',
                'Umbral Platemail Bracer', 'Umbral Platemail Gauntlets', 'Umbral Platemail Greaves',
                'Umbral Platemail Boots' } },
    { set = 'Greenmist',         gms = { 'Grave Lord Vizurik' },
                                 class = 'Shadowknight (Iksar)',
      items = { 'Greenmist Helm', 'Greenmist Mask', 'Greenmist Breastplate', 'Greenmist Vambraces',
                'Greenmist Bracer', 'Greenmist Greaves', 'Greenmist Boots' } },
    { set = 'Scaled Hierophant', gms = { 'Oracle Balek' },
                                 class = 'Shaman (Iksar)',
      items = { 'Scaled Hierophant Helm', 'Scaled Hierophant Breastplate', 'Scaled Hierophant Cloak',
                'Scaled Hierophant Vambraces', 'Scaled Hierophant Bracers', 'Scaled Hierophant Gauntlets',
                'Scaled Hierophant Greaves', 'Scaled Hierophant Boots' } },
    { set = 'Rune Etched',       gms = { 'Oracle Cador', 'Oracle Guwan', 'Oracle Maeth' },
                                 class = 'Shaman',
      items = { 'Rune Etched Helm', 'Rune Etched Chestplate', 'Rune Etched Vambraces', 'Rune Etched Bracer',
                'Rune Etched Gauntlets', 'Rune Etched Greaves', 'Rune Etched Boots' } },
    { set = 'Indicolite',        gms = { 'Warlord Gligoth', 'Warlord Korehan', 'Warlord Welorf' },
                                 class = 'Warrior',
      items = { 'Indicolite Helm', 'Indicolite Breastplate', 'Indicolite Vambraces', 'Indicolite Bracer',
                'Indicolite Gauntlets', 'Indicolite Greaves', 'Indicolite Boots' } },
    { set = 'Legionnaire Scale', gms = { 'Warlord Skriek' },
                                 class = 'Warrior (Iksar)',
      items = { 'Legionnaire Scale Helm', 'Legionnaire Scale Breastplate', 'Legionnaire Scale Pauldron',
                'Legionnaire Scale Vambraces', 'Legionnaire Scale Bracers', 'Legionnaire Scale Gauntlets',
                'Legionnaire Scale Greaves', 'Legionnaire Scale Boots' } },
    { set = 'Carmine',           gms = { 'Sorcerer Dogan', 'Sorcerer Farin', 'Sorcerer Kerynth' },
                                 class = 'Wizard',
      items = { 'Carmine Turban', 'Carmine Robe', 'Carmine Sleeves', 'Carmine Trinket',
                'Carmine Gloves', 'Carmine Pants', 'Carmine Boots' } },
}

-- Tunables
local GIVE_RANGE        = 20      -- max distance to the GM for handing in
local SEARCH_RANGE      = 20      -- radius used when auto-searching for a GM with no target (headless)
local ITEMS_PER_GIVE    = 4       -- NPC give window slots
local FIRST_PACK_SLOT   = 23      -- pack1
local LAST_PACK_SLOT    = 34      -- pack12 (slots that don't exist just return nil)
local START_DELAY_MS    = 2000    -- headless: pause after the summary so you can /lua stop armorturnin
local STEP_TIMEOUT_MS   = 3000    -- timeout for cursor / window state changes
local GIVE_PAUSE_MIN_MS = 750     -- random pause before clicking Give: minimum
local GIVE_PAUSE_MAX_MS = 1500    -- random pause before clicking Give: maximum

-- Seed the RNG once from several changing sources, then discard the first few values
-- (the first outputs after seeding are the least random).
math.randomseed((os.time() * 1000 + math.floor((os.clock() * 1000000) % 1000000) + mq.gettime()) % 2147483647)
for _ = 1, 10 do math.random() end

-- Uniform random pause length in whole milliseconds, GIVE_PAUSE_MIN_MS..GIVE_PAUSE_MAX_MS inclusive.
local function randomGivePauseMs()
    return math.random(GIVE_PAUSE_MIN_MS, GIVE_PAUSE_MAX_MS)
end
local NAV_TIMEOUT_MS    = 120000  -- give up navigating after this long
local NAV_GRACE_MS      = 1500    -- time allowed for Navigation.Active to turn on after /nav
local SCAN_INTERVAL_MS  = 1500    -- UI: how often to refresh inventory counts / GM-in-zone markers
local LOG_MAX_LINES     = 200

---------------------------------------------------------------------------
-- Logging (chat + UI log)
---------------------------------------------------------------------------
local PREFIX = '\at[ArmorTurnIn]\ax '
local uiLog = {}   -- { text = string, kind = 'info'|'error'|'ok' }

local function stripColors(s)
    -- MQ color codes: \a followed by optional '-' and one letter (\ag, \ax, \a-r ...)
    return (s:gsub('\a%-?%a', ''))
end

local function pushLog(kind, text)
    table.insert(uiLog, { text = stripColors(text), kind = kind })
    while #uiLog > LOG_MAX_LINES do table.remove(uiLog, 1) end
end

local function msg(fmt, ...)
    local text = string.format(fmt, ...)
    printf('%s%s', PREFIX, text)
    pushLog('info', text)
end
local function err(fmt, ...)
    local text = string.format(fmt, ...)
    printf('%s\ar%s\ax', PREFIX, text)
    pushLog('error', text)
end
local function ok(fmt, ...)
    local text = string.format(fmt, ...)
    printf('%s\ag%s\ax', PREFIX, text)
    pushLog('ok', text)
end

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------
local function cursorEmpty() return (mq.TLO.Cursor.ID() or 0) == 0 end
local function cursorHasItem() return (mq.TLO.Cursor.ID() or 0) > 0 end
local function giveWndOpen() return mq.TLO.Window('GiveWnd').Open() == true end

local function lower(s) return s and s:lower() or '' end

-- The one primary character (same file and rules as ROLE in bulktrade - keep them in step).
-- Name in the file; the default when there is no file yet; nil when it cannot be read properly.
local DEFAULT_PRIMARY = 'Bowner'
local function readPrimary()
    local f, _, code = io.open(mq.configDir .. '\\armor_primary.txt', 'r')
    if not f then return code == 2 and DEFAULT_PRIMARY or nil end
    local txt = f:read('*a') or ''
    f:close()
    return txt:match('^(%a+)%s*\n')
end
-- nil when this character may hand armor in, otherwise the reason it may not.
local function notPrimary()
    local who = readPrimary()
    if who and lower(who) == lower(mq.TLO.Me.CleanName()) then return nil end
    return string.format('Only the primary character (%s) can turn in armor. Change it in bulktrade (/bulktrade primary).',
        who or 'unknown')
end

-- Build lowercase lookup sets for each armor set, plus a global item -> set index map.
local ITEM_TO_SET = {}
for idx, def in ipairs(ARMOR_SETS) do
    def.lookup = {}
    for _, name in ipairs(def.items) do
        def.lookup[name:lower()] = true
        ITEM_TO_SET[name:lower()] = idx
    end
end

local function primaryGM(def) return def.gms[1] end

-- "Primary GM (+N alt)"
local function gmListLabel(def, gmName)
    local s = gmName or primaryGM(def)
    if #def.gms > 1 then s = string.format('%s (+%d alt)', s, #def.gms - 1) end
    return s
end

local function setLabel(def)
    return string.format('%s - %s (%s)', table.concat(def.gms, ' / '), def.set, def.class)
end

local function findSetByName(text)
    local t = lower(text)
    if t == '' then return nil end
    -- exact set name, then exact GM name (any GM of the set), then prefix of set name
    for _, def in ipairs(ARMOR_SETS) do if def.set:lower() == t then return def end end
    for _, def in ipairs(ARMOR_SETS) do
        for _, gm in ipairs(def.gms) do if gm:lower() == t then return def end end
    end
    for _, def in ipairs(ARMOR_SETS) do if def.set:lower():sub(1, #t) == t then return def end end
    return nil
end

-- Returns def, matchedGMName for a spawn clean name (any GM in any set's list).
local function findSetByGM(cleanName)
    local n = lower(cleanName)
    if n == '' then return nil end
    for _, def in ipairs(ARMOR_SETS) do
        for _, gm in ipairs(def.gms) do if gm:lower() == n then return def, gm end end
    end
    -- tolerate surnames / suffixes in the clean name
    for _, def in ipairs(ARMOR_SETS) do
        for _, gm in ipairs(def.gms) do
            if n:find(gm:lower(), 1, true) then return def, gm end
        end
    end
    return nil
end

local function spawnSearchString(gmName, radius)
    local s = string.format('npc "%s"', gmName)
    if radius then s = s .. ' radius ' .. radius end
    return s
end

-- Spawn for one GM name (prefer current target if it already is that GM) or nil.
local function findGMSpawnByName(gmName, radius)
    local tid = mq.TLO.Target.ID() or 0
    if tid > 0 and mq.TLO.Target.Type() == 'NPC'
        and lower(mq.TLO.Target.CleanName()):find(gmName:lower(), 1, true)
        and (not radius or (mq.TLO.Target.Distance3D() or 9999) <= radius) then
        return mq.TLO.Spawn(tid)
    end
    local s = mq.TLO.Spawn(spawnSearchString(gmName, radius))
    if (s.ID() or 0) > 0 then return s end
    return nil
end

-- First GM of the set (list order) present in zone (optionally within radius): spawn, name.
local function findGMSpawn(def, radius)
    for _, gm in ipairs(def.gms) do
        local s = findGMSpawnByName(gm, radius)
        if s then return s, gm end
    end
    return nil, nil
end

-- Command that drops the cursor item into a free general-inventory slot that fits it, or nil.
local function freeSlotCmd()
    local size = mq.TLO.Cursor.Size() or 4
    local emptyTop
    local packs = tonumber(mq.TLO.Me.NumBagSlots() or 0) or 0
    if packs < 1 or packs > LAST_PACK_SLOT - FIRST_PACK_SLOT + 1 then packs = 10 end
    for slot = FIRST_PACK_SLOT, FIRST_PACK_SLOT + packs - 1 do
        local inv = mq.TLO.Me.Inventory(slot)
        if inv() then
            local n = inv.Container() or 0
            if n > 0 and (inv.SizeCapacity() or 0) >= size then
                for i = 1, n do
                    if not inv.Item(i)() then
                        return string.format('/itemnotify in pack%d %d leftmouseup', slot - 22, i)
                    end
                end
            end
        elseif not emptyTop then
            emptyTop = string.format('/itemnotify %d leftmouseup', slot)
        end
    end
    return emptyTop
end

-- Put everything on the cursor into the bags. Never /autoinventory: that can equip a piece into an
-- empty worn slot, where this script would not see it again. False if something is left over.
local function clearCursor()
    for _ = 1, 10 do
        if not cursorHasItem() then return true end
        mq.delay(300)                        -- let the pick-up / hand-back settle first
        local cmd = freeSlotCmd()
        if not cmd then break end
        msg('Putting %s into the bags.', mq.TLO.Cursor.Name() or 'item')
        mq.cmd('/nomodkey ' .. cmd)
        mq.delay(STEP_TIMEOUT_MS, cursorEmpty)
        mq.delay(200)                        -- a second returned item shows up on the cursor now
    end
    if cursorHasItem() then
        err('%s is still on the cursor (no free bag slot?).', mq.TLO.Cursor.Name() or 'An item')
        return false
    end
    return true
end

-- Cancel any open give window (returns its items) and put the cursor item(s) away.
local function cleanup()
    if giveWndOpen() then
        mq.cmd('/notify GiveWnd GVW_Cancel_Button leftmouseup')
        mq.delay(STEP_TIMEOUT_MS, function() return not giveWndOpen() end)
        mq.delay(300)
    end
    clearCursor()
end

---------------------------------------------------------------------------
-- Inventory scan: general inventory slots + bag contents only (no worn slots).
-- visit(name, entry) is called for each item; entry = { name, stack, cmd, where }
---------------------------------------------------------------------------
local function walkInventory(visit)
    for slot = FIRST_PACK_SLOT, LAST_PACK_SLOT do
        local inv = mq.TLO.Me.Inventory(slot)
        if inv() then
            local packNum = slot - 22
            local containerSize = inv.Container() or 0
            if containerSize > 0 then
                for i = 1, containerSize do
                    local item = inv.Item(i)
                    if item() then
                        local name = item.Name()
                        -- /itemnotify in packN M uses 1-based bag slots; ItemSlot2 is 0-based.
                        local bagSlot = item.ItemSlot() or slot
                        local subSlot = item.ItemSlot2()
                        local pNum = bagSlot - 22
                        local sNum = (subSlot and subSlot >= 0) and (subSlot + 1) or i
                        visit(name, function()
                            return {
                                name = name,
                                stack = item.Stack() or 1,
                                cmd = string.format('/itemnotify in pack%d %d leftmouseup', pNum, sNum),
                                where = string.format('pack%d slot %d', pNum, sNum),
                            }
                        end)
                    end
                end
            else
                local name = inv.Name()
                visit(name, function()
                    return {
                        name = name,
                        stack = inv.Stack() or 1,
                        cmd = string.format('/itemnotify %d leftmouseup', slot),
                        where = string.format('pack%d (top-level slot %d)', packNum, slot),
                    }
                end)
            end
        end
    end
end

-- Returns list of { name, stack, cmd, where } for one set.
local function scanInventory(def)
    local found = {}
    walkInventory(function(name, mkEntry)
        if def.lookup[lower(name)] then table.insert(found, mkEntry()) end
    end)
    return found
end

-- Chest and leg pieces are identified by the last word of the item name.
local CHEST_LEG_WORDS = {
    breastplate = true, chestplate = true, jerkin = true, tunic = true, robe = true,        -- chest
    greaves = true, leggings = true, pantaloons = true, kilt = true, trousers = true, pants = true, -- legs
}
local function isChestOrLeg(name)
    local last = lower(name):match('(%S+)$')
    return last ~= nil and CHEST_LEG_WORDS[last] == true
end

-- Returns { [setIndex] = itemCount }, { [setIndex] = chestAndLegCount } for all sets in one pass.
local function countAllSets()
    local counts, chestLeg = {}, {}
    walkInventory(function(name)
        local idx = ITEM_TO_SET[lower(name)]
        if idx then
            counts[idx] = (counts[idx] or 0) + 1
            if isChestOrLeg(name) then chestLeg[idx] = (chestLeg[idx] or 0) + 1 end
        end
    end)
    return counts, chestLeg
end

-- Same counts for the bank (Me.Bank slots and the bags inside them). Display only; never handed in.
local BANK_SLOTS = 24   -- slots that don't exist on this character just return nil
local function countBankSets()
    local counts, chestLeg = {}, {}
    local function tally(name)
        local idx = name and ITEM_TO_SET[lower(name)]
        if idx then
            counts[idx] = (counts[idx] or 0) + 1
            if isChestOrLeg(name) then chestLeg[idx] = (chestLeg[idx] or 0) + 1 end
        end
    end
    for slot = 1, BANK_SLOTS do
        local b = mq.TLO.Me.Bank(slot)
        if b() then
            local size = b.Container() or 0
            if size > 0 then
                for i = 1, size do
                    local item = b.Item(i)
                    if item() then tally(item.Name()) end
                end
            else
                tally(b.Name())
            end
        end
    end
    return counts, chestLeg
end

---------------------------------------------------------------------------
-- Give loop. Returns true, totalGiven, trades  or  false, errorMessage.
-- shouldAbort() (optional) is polled between steps; on abort/failure, cleanup() runs.
---------------------------------------------------------------------------
local function giveAll(def, gmId, gmName, shouldAbort)
    shouldAbort = shouldAbort or function() return false end
    local function fail(fmt, ...)
        local m = string.format(fmt, ...)
        cleanup()
        return false, m
    end

    -- Pieces only ever go to this guildmaster: same target, an NPC, in range. nil = all good.
    local function targetProblem()
        if mq.TLO.Target.ID() ~= gmId or mq.TLO.Target.Type() ~= 'NPC' then
            return string.format('Lost target on %s.', gmName)
        end
        if (mq.TLO.Target.Distance3D() or 9999) > GIVE_RANGE then
            return string.format('%s is out of range.', gmName)
        end
        return nil
    end

    local items = scanInventory(def)
    local totalGiven, trades = 0, 0
    local maxTrades = math.ceil(#items / ITEMS_PER_GIVE) + 3   -- loop guard

    while true do
        items = scanInventory(def)
        if #items == 0 then break end
        if shouldAbort() then return fail('Turn-in aborted by user.') end

        trades = trades + 1
        if trades > maxTrades then
            return fail('Too many trade attempts; items are not leaving inventory. Stopping.')
        end

        local problem = notPrimary() or targetProblem()
        if problem then return fail('%s', problem) end

        local placed = 0
        for i = 1, math.min(ITEMS_PER_GIVE, #items) do
            if shouldAbort() then return fail('Turn-in aborted by user.') end
            local it = items[i]

            -- Pick up (whole stack via shift if stacked; armor normally isn't)
            if it.stack > 1 then
                mq.cmd('/nomodkey /shiftkey ' .. it.cmd)
            else
                mq.cmd('/nomodkey ' .. it.cmd)
            end
            mq.delay(STEP_TIMEOUT_MS, cursorHasItem)
            if not cursorHasItem() then return fail('Failed to pick up %s from %s.', it.name, it.where) end

            if lower(mq.TLO.Cursor.Name()) ~= lower(it.name) then
                return fail('Picked up "%s" but expected "%s". Aborting.', mq.TLO.Cursor.Name() or '?', it.name)
            end

            -- Drop on the NPC -> goes into the give window
            problem = targetProblem()
            if problem then return fail('%s', problem) end
            mq.cmd('/click left target')
            mq.delay(STEP_TIMEOUT_MS, cursorEmpty)
            if not cursorEmpty() then return fail('Could not place %s in the give window.', it.name) end

            placed = placed + 1
            msg('  -> %s', it.name)
            mq.delay(100)
        end

        mq.delay(STEP_TIMEOUT_MS, giveWndOpen)
        if not giveWndOpen() then return fail('Give window did not open.') end

        -- Random pause before pressing Give (ends early only if the user aborts).
        local pauseMs = randomGivePauseMs()
        msg('  Pausing %.2f s before Give...', pauseMs / 1000)
        mq.delay(pauseMs, shouldAbort)
        if shouldAbort() then return fail('Turn-in aborted by user.') end
        if not giveWndOpen() then return fail('Give window closed before Give was pressed.') end
        problem = notPrimary()
        if problem then return fail('%s', problem) end

        mq.cmd('/notify GiveWnd GVW_Give_Button leftmouseup')
        mq.delay(STEP_TIMEOUT_MS * 2, function() return not giveWndOpen() end)
        if giveWndOpen() then return fail('Give window did not close after clicking Give.') end

        totalGiven = totalGiven + placed
        msg('Trade %d complete (%d item(s)).', trades, placed)

        -- NPC may hand back rewards/items to the cursor; put them away.
        mq.delay(500)
        if not clearCursor() then
            return fail('Stopped after %d item(s): make room in your bags first.', totalGiven)
        end
        mq.delay(250)
    end

    return true, totalGiven, trades
end

-- Pre-give sanity checks shared by headless and UI. Returns nil or an error string.
local function preGiveCheck()
    local no = notPrimary()
    if no then return no end
    if cursorHasItem() then
        return string.format('Your cursor is not empty (%s). Clear it first.', mq.TLO.Cursor.Name() or '?')
    end
    if giveWndOpen() then return 'Give window is already open. Close it first.' end
    return nil
end

local function targetGM(gmSpawn, gmId)
    if mq.TLO.Target.ID() ~= gmId then
        gmSpawn.DoTarget()
        mq.delay(STEP_TIMEOUT_MS, function() return mq.TLO.Target.ID() == gmId end)
    end
    return mq.TLO.Target.ID() == gmId
end

local function printItems(items)
    for _, it in ipairs(items) do
        if it.stack > 1 then
            msg('  %s x%d  [%s]', it.name, it.stack, it.where)
        else
            msg('  %s  [%s]', it.name, it.where)
        end
    end
end

---------------------------------------------------------------------------
-- HEADLESS MODE (original CLI flow; does not move the character)
---------------------------------------------------------------------------
local function runHeadless(setArg, dryRun)
    local def, gmSpawn

    if setArg ~= '' then
        def = findSetByName(setArg)
        if not def then
            err('Unknown armor set "%s". Known sets:', setArg)
            for _, d in ipairs(ARMOR_SETS) do msg('  %s', setLabel(d)) end
            return
        end
        -- Prefer a GM of this set already within give range, else the first one in zone.
        gmSpawn = findGMSpawn(def, GIVE_RANGE) or findGMSpawn(def)
    else
        -- Auto-detect from target
        if (mq.TLO.Target.ID() or 0) > 0 and mq.TLO.Target.Type() == 'NPC' then
            def = findSetByGM(mq.TLO.Target.CleanName())
            if def then gmSpawn = mq.TLO.Spawn(mq.TLO.Target.ID()) end
        end
        -- Otherwise search for any known GM nearby
        if not def then
            for _, d in ipairs(ARMOR_SETS) do
                local s = findGMSpawn(d, SEARCH_RANGE)
                if s then
                    def, gmSpawn = d, s
                    break
                end
            end
        end
        if not def then
            err('No set name given and no known guildmaster targeted or within %d units.', SEARCH_RANGE)
            msg('Usage: /lua run armorturnin [set name|auto] [dry]   (no args = UI)')
            return
        end
    end

    if not gmSpawn or (gmSpawn.ID() or 0) == 0 then
        err('Guildmaster "%s" (%s set) not found in zone.', table.concat(def.gms, ' / '), def.set)
        return
    end

    local gmId   = gmSpawn.ID()
    local gmName = gmSpawn.CleanName() or primaryGM(def)
    local dist   = gmSpawn.Distance3D() or 9999

    local items = scanInventory(def)
    msg('Set: \ag%s\ax  GM: \ag%s\ax (ID %d, %.1f away)', def.set, gmName, gmId, dist)
    if #items == 0 then
        err('No %s items found in bags/general inventory (worn items are ignored).', def.set)
        return
    end
    msg('Found \ay%d\ax item(s) to hand in:', #items)
    printItems(items)

    if dryRun then
        msg('Dry run - nothing given.')
        return
    end

    if dist > GIVE_RANGE then
        err('%s is %.1f away; must be within %d. Move closer and re-run (headless mode does not move you).',
            gmName, dist, GIVE_RANGE)
        return
    end

    local problem = preGiveCheck()
    if problem then err('%s', problem) return end

    if not targetGM(gmSpawn, gmId) then
        err('Could not target %s.', gmName)
        return
    end

    msg('Giving in %.1f seconds... (/lua stop armorturnin to cancel)', START_DELAY_MS / 1000)
    mq.delay(START_DELAY_MS)

    local success, a, b = giveAll(def, gmId, gmName)
    if success then
        ok('Done. Gave %d item(s) to %s in %d trade(s).', a, gmName, b)
    else
        err('%s', a)
    end
end

---------------------------------------------------------------------------
-- UI MODE: state + state machine (driven by main loop) + ImGui callback (flags only)
--   idle -> (scan) -> prompt -> (Yes) navigating -> giving -> done | error
--                            -> (No / OK) idle
--   navigating --(unreachable)--> prompt(kind='alt') -> (Yes) navigating to alternate GM
---------------------------------------------------------------------------
local ui = {
    running      = true,
    openGUI      = true,   -- false when user clicks the window's X -> script ends
    showGUI      = true,   -- toggled by /armorturnin
    selected     = 0,      -- chosen (most prominent) set index (0 = none)
    state        = 'idle', -- idle | prompt | navigating | giving | done | error
    status       = 'Scanning inventory...',
    lastError    = nil,
    gmId         = 0,
    gmName       = '',     -- configured GM name currently being used
    distance     = nil,
    navStart     = 0,
    tried        = {},     -- [lowercase GM name] = reason, GMs tried this attempt (reset on scan)
    prompt       = nil,    -- { kind='initial'|'alt', idx, count, gm, inZone, reason, failedGm, dist }
    openPrompt   = false,  -- UI must call OpenPopup next frame
    pending      = { kind = 'scan' }, -- UI -> main loop request; auto-scan once at start
    abortGive    = false,
    counts       = {},     -- [setIdx] = items in inventory
    chestLeg     = {},     -- [setIdx] = chest + leg pieces in inventory
    bankCounts   = {},     -- [setIdx] = items in bank (display only)
    bankChestLeg = {},     -- [setIdx] = chest + leg pieces in bank
    zoneGM       = {},     -- [setIdx] = name of first GM of that set present in zone (or nil)
    rows         = {},     -- sets with count > 0, sorted by count desc (for the table)
    lastScan     = 0,
    navLoaded    = false,
}

local PROMPT_POPUP = 'Armor Turn-In Target##armorturnin_prompt'

local function setError(fmt, ...)
    local m = string.format(fmt, ...)
    ui.state = 'error'
    ui.lastError = m
    ui.status = m
    err('%s', m)
end

local function navActive()
    return ui.navLoaded and mq.TLO.Navigation.Active() == true
end

local function stopNav()
    if navActive() then mq.cmd('/nav stop') end
end

-- Periodic cache refresh: counts, GM-in-zone, sorted table rows. Never prompts.
local function refreshCaches()
    ui.counts, ui.chestLeg = countAllSets()
    ui.bankCounts, ui.bankChestLeg = countBankSets()
    local zoneGM = {}
    for idx, def in ipairs(ARMOR_SETS) do
        for _, gm in ipairs(def.gms) do
            if (mq.TLO.Spawn(spawnSearchString(gm)).ID() or 0) > 0 then
                zoneGM[idx] = gm
                break
            end
        end
    end
    ui.zoneGM = zoneGM

    local rows = {}
    for idx in ipairs(ARMOR_SETS) do
        local n = ui.counts[idx] or 0
        local bn = ui.bankCounts[idx] or 0
        if n > 0 or bn > 0 then table.insert(rows, { idx = idx, count = n, bank = bn }) end
    end
    table.sort(rows, function(a, b)
        if a.count ~= b.count then return a.count > b.count end
        if a.bank ~= b.bank then return a.bank > b.bank end
        return a.idx < b.idx
    end)
    ui.rows = rows
    ui.lastScan = mq.gettime()
end

-- Most prominent set: highest count; tie -> a GM of the set in zone; then table order.
local function pickBestSet()
    local best, bestCount = nil, 0
    for idx in ipairs(ARMOR_SETS) do
        local n = ui.counts[idx] or 0
        if n > 0 then
            if n > bestCount or (n == bestCount and ui.zoneGM[idx] and not ui.zoneGM[best]) then
                best, bestCount = idx, n
            end
        end
    end
    return best, bestCount
end

-- Explicit scan (start-up / Scan button): refresh, pick set, open the prompt.
local function scanAndPrompt()
    refreshCaches()
    ui.tried = {}
    local idx, n = pickBestSet()
    if not idx then
        ui.selected = 0
        ui.prompt = nil
        ui.state = 'idle'
        ui.status = 'No planar armor set pieces found'
        msg('%s (bags/general inventory; worn items are ignored).', ui.status)
        return
    end
    local def = ARMOR_SETS[idx]
    local gm = ui.zoneGM[idx]   -- first GM of this set in zone (not necessarily the primary)
    ui.selected = idx
    ui.prompt = { kind = 'initial', idx = idx, count = n, gm = gm or primaryGM(def), inZone = gm ~= nil }
    ui.state = 'prompt'
    ui.openPrompt = true
    ui.status = string.format('Most pieces found: %s (%d pieces).', def.set, n)
    msg('%s GM: %s (%s).', ui.status, ui.prompt.gm, ui.prompt.inZone and 'in zone' or 'not in this zone')
end

-- A set clicked in the table: prompt for that one.
local function promptFor(idx)
    refreshCaches()
    local def, n = ARMOR_SETS[idx], ui.counts[idx] or 0
    if not def or n == 0 then return end
    ui.tried = {}
    local gm = ui.zoneGM[idx]
    ui.selected = idx
    ui.prompt = { kind = 'initial', picked = true, idx = idx, count = n, gm = gm or primaryGM(def), inZone = gm ~= nil }
    ui.state = 'prompt'
    ui.openPrompt = true
    ui.status = string.format('Selected: %s (%d pieces).', def.set, n)
end

local function runGive()
    local def = ARMOR_SETS[ui.selected]
    local gmSpawn = mq.TLO.Spawn(ui.gmId)
    if (gmSpawn.ID() or 0) == 0 then return setError('%s is no longer in the zone.', ui.gmName) end
    if (gmSpawn.Distance3D() or 9999) > GIVE_RANGE then
        return setError('%s is out of range (%.1f).', ui.gmName, gmSpawn.Distance3D() or 9999)
    end
    local problem = preGiveCheck()
    if problem then return setError('%s', problem) end
    if not targetGM(gmSpawn, ui.gmId) then return setError('Could not target %s.', ui.gmName) end

    -- Hand in exactly the pieces of this set present now.
    local items = scanInventory(def)
    if #items == 0 then
        ui.state = 'idle'
        ui.status = string.format('No %s pieces left in bags/general inventory.', def.set)
        msg('%s', ui.status)
        return
    end

    ui.state = 'giving'
    ui.abortGive = false
    ui.status = string.format('Handing %d %s item(s) to %s...', #items, def.set, ui.gmName)
    msg('%s', ui.status)
    printItems(items)

    local success, a, b = giveAll(def, ui.gmId, ui.gmName,
        function() return ui.abortGive or not ui.running end)
    if success then
        ui.state = 'done'
        ui.status = string.format('Done. Gave %d item(s) to %s in %d trade(s).', a, ui.gmName, b)
        ok('%s', ui.status)
    else
        setError('%s', a)
    end
    ui.lastScan = 0 -- force refresh of counts
end

-- Arrived within GIVE_RANGE: the Yes click was the confirmation, so turn in directly.
local function arrive()
    runGive()
end

-- Navigation to the chosen GM is impossible ("no way to get there"). Look for another GM of the
-- SAME set in this zone that is reachable and offer it; otherwise report what was tried.
-- noMesh = true when the failure was "no mesh loaded" (then only GMs already in range qualify).
local function navFailed(reason, noMesh)
    stopNav()
    local def = ARMOR_SETS[ui.selected]
    local failedGm = ui.gmName
    ui.tried[lower(failedGm)] = reason

    local notes = { string.format('%s (%s)', failedGm, reason) }
    local alt
    for _, gm in ipairs(def.gms) do
        local key = lower(gm)
        if ui.tried[key] then
            if key ~= lower(failedGm) then table.insert(notes, string.format('%s (%s)', gm, ui.tried[key])) end
        else
            local s = findGMSpawnByName(gm)
            if not s then
                table.insert(notes, string.format('%s (not in zone)', gm))
            else
                local dist = s.Distance3D() or 9999
                if dist <= GIVE_RANGE then
                    alt = { gm = gm, dist = dist }
                elseif noMesh then
                    table.insert(notes, string.format('%s (%.0f away, no mesh)', gm, dist))
                elseif mq.TLO.Navigation.MeshLoaded() == true
                    and mq.TLO.Navigation.PathExists('id ' .. s.ID())() == true then
                    alt = { gm = gm, dist = dist }
                else
                    table.insert(notes, string.format('%s (no path)', gm))
                end
                if alt then break end
            end
        end
    end

    if alt then
        ui.prompt = { kind = 'alt', idx = ui.selected, gm = alt.gm, dist = alt.dist,
                      reason = reason, failedGm = failedGm, inZone = true }
        ui.state = 'prompt'
        ui.openPrompt = true
        ui.status = string.format("Can't reach %s (%s). Alternate available: %s.", failedGm, reason, alt.gm)
        err('%s', ui.status)
        return
    end

    if noMesh then
        setError("Can't reach %s: no nav mesh loaded for this zone, so no other %s guildmaster here can be pathed either. Tried/unavailable: %s",
            failedGm, def.set, table.concat(notes, ', '))
    elseif #def.gms == 1 then
        setError("Can't reach %s (%s). %s has no alternate guildmaster.", failedGm, reason, def.set)
    else
        setError("Can't reach %s (%s) and no other %s guildmaster is reachable. Tried/unavailable: %s",
            failedGm, reason, def.set, table.concat(notes, ', '))
    end
end

-- Start navigating to gmName (a GM of set idx), with all checks per requirements.
local function startNav(idx, gmName)
    stopNav()
    ui.selected = idx
    ui.lastError = nil
    ui.distance = nil
    local def = ARMOR_SETS[idx]
    if not def then return end
    gmName = gmName or primaryGM(def)
    ui.gmName = gmName
    ui.gmId = 0

    if not mq.TLO.Plugin('MQ2Nav').IsLoaded() then
        ui.navLoaded = false
        return setError('MQ2Nav is not loaded (/plugin mq2nav).')
    end
    ui.navLoaded = true

    local gmSpawn = findGMSpawnByName(gmName)
    if not gmSpawn then return navFailed('not in zone') end

    ui.gmId = gmSpawn.ID()
    ui.distance = gmSpawn.Distance3D() or 9999

    if ui.distance <= GIVE_RANGE then
        msg('Already within %d of %s.', GIVE_RANGE, ui.gmName)
        return arrive()
    end

    if mq.TLO.Navigation.MeshLoaded() ~= true then
        return navFailed('no nav mesh loaded', true)
    end
    if mq.TLO.Navigation.PathExists('id ' .. ui.gmId)() ~= true then
        return navFailed('no nav path')
    end

    mq.cmdf('/nav id %d', ui.gmId)
    ui.navStart = mq.gettime()
    ui.state = 'navigating'
    ui.status = string.format('Navigating to %s...', ui.gmName)
    msg('%s (%.1f away)', ui.status, ui.distance)
end

local function tickNavigating()
    local gmSpawn = mq.TLO.Spawn(ui.gmId)
    if (gmSpawn.ID() or 0) == 0 then
        return navFailed('despawned / left zone')
    end
    ui.distance = gmSpawn.Distance3D() or 9999
    local elapsed = mq.gettime() - ui.navStart

    if ui.distance <= GIVE_RANGE then
        stopNav()
        mq.delay(STEP_TIMEOUT_MS, function() return not navActive() end)
        msg('Arrived at %s (%.1f away).', ui.gmName, ui.distance)
        return arrive()
    end
    if elapsed > NAV_TIMEOUT_MS then
        return navFailed(string.format('nav timed out after %d s, %.0f away', NAV_TIMEOUT_MS / 1000, ui.distance))
    end
    if not navActive() and elapsed > NAV_GRACE_MS then
        return navFailed(string.format('nav ended %.0f away, need <= %d', ui.distance, GIVE_RANGE))
    end
    ui.status = string.format('Navigating to %s - %.1f away (%ds)', ui.gmName, ui.distance, math.floor(elapsed / 1000))
end

local function processPending()
    local p = ui.pending
    if not p then return end
    ui.pending = nil
    if p.kind == 'scan' then
        if ui.state ~= 'navigating' and ui.state ~= 'giving' then scanAndPrompt() end
    elseif p.kind == 'pick' then
        if ui.state ~= 'navigating' and ui.state ~= 'giving' and ui.state ~= 'prompt' then promptFor(p.idx) end
    elseif p.kind == 'yes' then
        if ui.state == 'prompt' and ui.prompt and ui.prompt.inZone then
            local pr = ui.prompt
            ui.prompt = nil
            startNav(pr.idx, pr.gm)
        end
    elseif p.kind == 'no' then
        if ui.state == 'prompt' then
            ui.prompt = nil
            ui.state = 'idle'
            ui.status = 'Turn-in declined. Click "Scan Inventory" to be prompted again.'
            msg('%s', ui.status)
        end
    elseif p.kind == 'stop' then
        if ui.state == 'navigating' then
            stopNav()
            ui.state = 'idle'
            ui.status = 'Navigation stopped.'
            msg('%s', ui.status)
        end
    end
end

---------------------------------------------------------------------------
-- ImGui rendering (no delays, no commands - only reads state and sets ui.pending)
---------------------------------------------------------------------------
local COLORS = {
    info  = { 0.85, 0.85, 0.85, 1.0 },
    error = { 1.00, 0.40, 0.40, 1.0 },
    ok    = { 0.40, 1.00, 0.40, 1.0 },
    zone  = { 0.40, 0.85, 1.00, 1.0 },
    warn  = { 1.00, 0.85, 0.30, 1.0 },
}
local function colored(c, text) ImGui.TextColored(c[1], c[2], c[3], c[4], '%s', text) end

local TABLE_FLAGS = bit32.bor(ImGuiTableFlags.Borders, ImGuiTableFlags.RowBg, ImGuiTableFlags.SizingStretchProp)

local function yesNoButtons()
    if ImGui.Button('Yes', 120, 0) then
        ui.pending = { kind = 'yes' }
        ImGui.CloseCurrentPopup()
    end
    ImGui.SameLine()
    if ImGui.Button('No', 120, 0) then
        ui.pending = { kind = 'no' }
        ImGui.CloseCurrentPopup()
    end
end

local function drawPromptModal()
    -- OpenPopup is called here, in the same ID stack (inside the main window) as BeginPopupModal.
    if ui.openPrompt then
        ImGui.OpenPopup(PROMPT_POPUP)
        ui.openPrompt = false
    end

    local show = ImGui.BeginPopupModal(PROMPT_POPUP, nil, ImGuiWindowFlags.AlwaysAutoResize)
    if show then
        local p = ui.prompt
        if ui.state ~= 'prompt' or not p then
            ImGui.CloseCurrentPopup()
        elseif p.kind == 'alt' then
            local def = ARMOR_SETS[p.idx]
            colored(COLORS.warn, string.format("Can't reach %s (%s).", p.failedGm, p.reason))
            ImGui.Text(string.format('%s armor can also be turned in to %s (%s), %.0f away.',
                def.set, p.gm, def.class, p.dist or 0))
            ImGui.Separator()
            ImGui.Text('Navigate there instead?')
            yesNoButtons()
        else
            local def = ARMOR_SETS[p.idx]
            ImGui.Text(string.format('%s: %s (%d pieces).', p.picked and 'Selected' or 'Most pieces found', def.set, p.count))
            ImGui.Text(string.format('Guildmaster: %s  (%s)', p.gm, def.class))
            if p.inZone then
                colored(COLORS.zone, 'GM is in this zone.')
                ImGui.Separator()
                ImGui.Text(string.format('Navigate to %s and hand them in?', p.gm))
                yesNoButtons()
            else
                colored(COLORS.warn, string.format('None of the %s guildmasters (%s) are in this zone -',
                    def.set, table.concat(def.gms, ', ')))
                colored(COLORS.warn, 'navigation is not possible from here.')
                ImGui.Text('Travel to their zone, then click "Scan Inventory".')
                ImGui.Separator()
                if ImGui.Button('OK', 120, 0) then
                    ui.pending = { kind = 'no' }
                    ImGui.CloseCurrentPopup()
                end
            end
        end
        ImGui.EndPopup()
    end
end

local function drawSetTable()
    if #ui.rows == 0 then
        colored(COLORS.warn, 'No planar armor set pieces found')
        return
    end
    if ImGui.BeginTable('##armorturnin_sets', 6, TABLE_FLAGS) then
        ImGui.TableSetupColumn('Set')
        ImGui.TableSetupColumn('Class')
        ImGui.TableSetupColumn('Guildmaster')
        ImGui.TableSetupColumn('Pieces / Chest+Legs')
        ImGui.TableSetupColumn('Bank / Chest+Legs')
        ImGui.TableSetupColumn('GM in zone')
        ImGui.TableHeadersRow()
        local hl = ImGui.GetColorU32(0.20, 0.45, 0.80, 0.45)
        for _, row in ipairs(ui.rows) do
            local def = ARMOR_SETS[row.idx]
            ImGui.TableNextRow()
            if row.idx == ui.selected then
                ImGui.TableSetBgColor(ImGuiTableBgTarget.RowBg1, hl)
            end
            ImGui.TableNextColumn()
            ImGui.BeginDisabled(row.count == 0 or ui.state == 'giving' or ui.state == 'navigating' or ui.state == 'prompt')
            local a, b = ImGui.Selectable(def.set .. '##set' .. row.idx, row.idx == ui.selected)
            if b == nil then b = a end
            if b == true then ui.pending = { kind = 'pick', idx = row.idx } end
            ImGui.EndDisabled()
            ImGui.TableNextColumn(); ImGui.Text(def.class)
            ImGui.TableNextColumn(); ImGui.Text(gmListLabel(def, ui.zoneGM[row.idx]))
            ImGui.TableNextColumn(); ImGui.Text(string.format('%d / %d', row.count, (ui.chestLeg and ui.chestLeg[row.idx]) or 0))
            ImGui.TableNextColumn(); ImGui.Text(string.format('%d / %d', row.bank or 0, (ui.bankChestLeg and ui.bankChestLeg[row.idx]) or 0))
            ImGui.TableNextColumn()
            if ui.zoneGM[row.idx] then colored(COLORS.zone, 'yes') else ImGui.Text('no') end
        end
        ImGui.EndTable()
    end
end

local function drawUI()
    if not ui.showGUI then return end

    ImGui.SetNextWindowSize(600, 460, ImGuiCond.FirstUseEver)
    local shouldDraw
    ui.openGUI, shouldDraw = ImGui.Begin('Armor Turn-In##armorturnin', ui.openGUI)
    if shouldDraw then
        local busy = ui.state == 'giving' or ui.state == 'navigating'

        -- Inventory summary table
        ImGui.Text('Planar armor in bags/general inventory (worn items ignored). Click a set to turn it in:')
        drawSetTable()
        if ui.selected > 0 then
            local def = ARMOR_SETS[ui.selected]
            local gm = (ui.prompt and ui.prompt.gm)
                or (ui.gmName ~= '' and ui.gmName)
                or ui.zoneGM[ui.selected] or primaryGM(def)
            ImGui.Text(string.format('Target set: %s -> %s', def.set, gm))
        end

        -- Status + controls
        ImGui.Separator()
        local stColor = (ui.state == 'error' and COLORS.error) or (ui.state == 'done' and COLORS.ok) or COLORS.info
        colored(stColor, 'State: ' .. ui.state)
        ImGui.TextWrapped('%s', ui.status or '')
        if ui.state == 'navigating' and ui.distance then
            ImGui.Text(string.format('Distance: %.1f (need <= %d)', ui.distance, GIVE_RANGE))
        end

        ImGui.BeginDisabled(busy or ui.state == 'prompt')
        if ImGui.Button('Scan Inventory', 120, 0) then ui.pending = { kind = 'scan' } end
        ImGui.EndDisabled()
        ImGui.SameLine()
        ImGui.BeginDisabled(ui.state ~= 'navigating')
        if ImGui.Button('Stop', 90, 0) then ui.pending = { kind = 'stop' } end
        ImGui.EndDisabled()
        if ui.state == 'giving' then
            ImGui.SameLine()
            if ImGui.Button('Abort Turn-In', 110, 0) then ui.abortGive = true end
        end

        -- Log
        ImGui.Separator()
        ImGui.Text('Log')
        if ImGui.BeginChild('##armorturnin_log', 0, 0, ImGuiChildFlags.Borders) then
            for _, line in ipairs(uiLog) do
                colored(COLORS[line.kind] or COLORS.info, line.text)
            end
            if ImGui.GetScrollY() >= ImGui.GetScrollMaxY() then ImGui.SetScrollHereY(1.0) end
        end
        ImGui.EndChild()

        drawPromptModal()
    end
    ImGui.End()

    if not ui.openGUI then
        ui.running = false
        ui.abortGive = true
    end
end

local function runUI()
    ui.navLoaded = mq.TLO.Plugin('MQ2Nav').IsLoaded() == true
    if not ui.navLoaded then
        err('MQ2Nav is not loaded - navigation will not work until you /plugin mq2nav.')
    end

    mq.imgui.init('armorturnin', drawUI)
    mq.bind('/armorturnin', function(arg)
        if lower(arg) == 'quit' or lower(arg) == 'stop' then
            ui.running = false
            ui.abortGive = true
        else
            ui.showGUI = not ui.showGUI
        end
    end)

    msg('UI loaded. /armorturnin toggles the window, /armorturnin quit stops.')
    local lastZone = mq.TLO.Zone.ID()

    while ui.running do
        if mq.TLO.MacroQuest.GameState() == 'INGAME' then
            -- Zoned: any in-progress navigation / pending prompt is meaningless now.
            local z = mq.TLO.Zone.ID()
            if z ~= lastZone then
                lastZone = z
                if ui.state == 'navigating' then
                    setError('Zone changed - navigation cancelled.')
                elseif ui.state == 'prompt' then
                    ui.prompt = nil
                    ui.state = 'idle'
                    ui.status = 'Zone changed - click "Scan Inventory" to re-check.'
                end
                ui.lastScan = 0
            end

            processPending()
            if ui.state == 'navigating' then tickNavigating() end
            -- Periodic refresh updates the table only; it never opens the prompt.
            if ui.lastScan == 0 or mq.gettime() - ui.lastScan > SCAN_INTERVAL_MS then refreshCaches() end
        end
        mq.delay(100)
    end

    stopNav()
    mq.unbind('/armorturnin')
    msg('Exiting.')
end

---------------------------------------------------------------------------
-- Entry point
---------------------------------------------------------------------------
if mq.TLO.MacroQuest.GameState() ~= 'INGAME' then
    err('Not in game.')
    return
end

local args = { ... }
if #args > 0 then
    local dryRun = false
    local nameParts = {}
    for _, a in ipairs(args) do
        local la = lower(a)
        if la == 'dry' or la == '--dry-run' or la == 'dryrun' or la == '-n' then
            dryRun = true
        elseif la ~= 'auto' then
            table.insert(nameParts, a)
        end
    end
    local no = not dryRun and notPrimary()
    if no then err('%s', no) return end
    runHeadless(table.concat(nameParts, ' '), dryRun)
else
    local no = notPrimary()
    if no then err('%s', no) return end
    runUI()
end
