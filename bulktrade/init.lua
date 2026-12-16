--[[
    bulktrade - Automated bulk player-to-player trading of class armor between 2-7 characters
                running on the SAME PC (coordination through MacroQuest actors).

    Goal: every character ends up holding as few armor classes as possible - the classes the
    user assigned to it. Unassigned classes go to the dump mule, overflow to the overflow mule.

    Roles (one script, two roles). There is exactly ONE primary character; everyone else is a
    worker. The primary's name is kept in <config folder>\armor_primary.txt (default: Bowner),
    shared by every character on this PC and by armorturnin. Each character takes its role from
    that file, so there can never be two primaries:
        primary (controller)          has the window, plans, and is the only one that may turn
                                      armor in. It can also take part in trades (tick its row).
        worker                        no planning. Executes orders from the primary.
        /lua run bulktrade            start it on any character; the role is picked automatically
                                      ("/lua run bulktrade worker" still works and does the same).
    Changing the primary: "Make primary" in the primary's window, or /bulktrade primary on the
    character that should become it. Both ask for confirmation. The old primary becomes a worker
    and passes the session, class owners and mules on to the new one.
        The UI has a "Start worker on checked" button that sends
        `/dex <peer> /lua run bulktrade worker` (only if MQ2DanNet is loaded - optional).

    Commands (both roles):
        /bulktrade          toggle the window (controller)
        /bulktrade quit     stop the script on this character
        /bulktrade abort    controller: abort the run; worker: abort the current job
        /bulktrade leave    worker: leave the current session
        /bulktrade primary  make this character the primary (asks for confirmation)

    Transport: mq.actors, mailbox 'bulktrade' in script 'bulktrade'. Every payload is a table
    { to = 'ctl'|'wk', t = <type>, sid = <session id>, ... }. Messages addressed to this same
    character are delivered locally (never through actors).
        worker -> all     hello    (every HELLO_MS; lets controllers discover workers)
        ctl    -> all     ping     (asks workers to say hello now)
        ctl    -> worker  join {controller, members} | leave | quit | abort
                          scan {rid} | bank {rid} | meet {bankerId, bankerName, zone}
                          trade {tid, role, partner, give, recv} | tgo | tverify {partnerItems}
                          tpress | tcancel
        worker -> ctl     joined | refused | status {x,y,z,zone,bdist,job} | inv {rid, rep}
                          arrived {ok, err} | tprep {ok, items} | tplaced {ok} | tverified {ok}
                          tdone {ok, detail, rep} | log {kind, text} | aborted
    Safety: workers only act on messages whose actor sender is the controller they joined (and
    whose sid matches), only trade with session members, and cancel any trade window that was
    not opened as part of the trade the controller ordered.

    Inventory model: only the exact item names of the 18 armor sets below. Worn slots 0-22 are
    NEVER touched: only pack slots 23-34 (+ bag contents), bank and shared bank.

    UNVERIFIED (not found in DOCS_DIR / DEFINITIONS_DIR) - see the tunables marked [UNVERIFIED]:
        * bank window name 'BigBankWnd' and opening it with '/click right target' on the banker
        * '/itemnotify sharedbankN leftmouseup' for shared bank top-level slots (docs only say
          "in sharedbank" is unsupported); items inside shared-bank bags are treated as locked
        * number of shared bank slots (SHARED_BANK_SLOTS)
        * InvSlot(3000..3007).Item = my trade window slots (slot ids are documented, reading the
          item through InvSlot was not verified); partner-side slots are not read at all
        * TradeWnd child label 'TRDW_HisName' (partner name)
        * Me.NumBagSlots meaning (assumed = number of top-level pack slots)
        * that dropping an item on a PC opens TradeWnd on both clients
]]

local mq     = require('mq')
local ImGui  = require('ImGui')
local actors = require('actors')

local args = { ... }

---------------------------------------------------------------------------
-- DATA: armor sets (class / set / exact item names, copied from armorturnin)
---------------------------------------------------------------------------
local ARMOR_SETS = {
    { set = 'Imbrued',           class = 'Bard',
      items = { 'Imbrued Platemail Helm', 'Imbrued Platemail Breastplate', 'Imbrued Platemail Vambraces',
                'Imbrued Platemail Bracer', 'Imbrued Platemail Gauntlets', 'Imbrued Platemail Greaves',
                'Imbrued Platemail Boots' } },
    { set = 'Anthemion',         class = 'Beastlord',
      items = { 'Anthemion Skullcap', 'Anthemion Jerkin', 'Anthemion Armbands', 'Anthemion Wristguard',
                'Anthemion Gloves', 'Anthemion Leggings', 'Anthemion Boots' } },
    { set = 'Shadow Rage',       class = 'Berserker',
      items = { 'Shadow Rage Helm', 'Shadow Rage Tunic', 'Shadow Rage Sleeves', 'Shadow Rage Wristguard',
                'Shadow Rage Gloves', 'Shadow Rage Leggings', 'Shadow Rage Boots' } },
    { set = 'Ethereal Mist',     class = 'Cleric',
      items = { 'Ethereal Mist Helm', 'Ethereal Mist Chestplate', 'Ethereal Mist Vambraces', 'Ethereal Mist Bracers',
                'Ethereal Mist Gauntlets', 'Ethereal Mist Greaves', 'Ethereal Mist Boots' } },
    { set = 'Vermiculated',      class = 'Druid',
      items = { 'Vermiculated Crown', 'Vermiculated Tunic', 'Vermiculated Armplates', 'Vermiculated Bracelet',
                'Vermiculated Gloves', 'Vermiculated Leggings', 'Vermiculated Boots' } },
    { set = 'Insidious',         class = 'Enchanter',
      items = { 'Insidious Halo', 'Insidious Robe', 'Insidious Sleeves', 'Insidious Manacle',
                'Insidious Gloves', 'Insidious Pantaloons', 'Insidious Slippers' } },
    { set = 'Apothic',           class = 'Magician',
      items = { 'Apothic Crown', 'Apothic Robe', 'Apothic Sleeves', 'Apothic Warband',
                'Apothic Gloves', 'Apothic Kilt', 'Apothic Boots' } },
    { set = 'Shiverback-Hide',   class = 'Monk',
      items = { 'Shiverback-Hide Jerkin', 'Shiverback-Hide Armbands', 'Shiverback-Hide Wristbands',
                'Shiverback-Hide Gloves', 'Shiverback-Hide Leggings', 'Shiverback-Hide Boots' } },
    { set = 'Blighted',          class = 'Necromancer',
      items = { 'Blighted Skullcap', 'Blighted Robe', 'Blighted Sleeves', 'Blighted Armband',
                'Blighted Gloves', 'Blighted Trousers', 'Blighted Boots' } },
    { set = 'Valorium',          class = 'Paladin',
      items = { 'Valorium Helmet', 'Valorium Chestplate', 'Valorium Vambraces', 'Valorium Bracers',
                'Valorium Gauntlets', 'Valorium Greaves', 'Valorium Boots' } },
    { set = 'Thorny Vine',       class = 'Ranger',
      items = { 'Thorny Vine Helm', 'Thorny Vine Chestplate', 'Thorny Vine Vambraces', 'Thorny Vine Bracer',
                'Thorny Vine Gauntlets', 'Thorny Vine Greaves', 'Thorny Vine Boots' } },
    { set = 'Woven Shadow',      class = 'Rogue',
      items = { 'Woven Shadow Helm', 'Woven Shadow Chestplate', 'Woven Shadow Vambraces', 'Woven Shadow Bracer',
                'Woven Shadow Gauntlets', 'Woven Shadow Greaves', 'Woven Shadow Boots' } },
    { set = 'Umbral Platemail',  class = 'Shadowknight',
      items = { 'Umbral Platemail Helm', 'Umbral Platemail Breastplate', 'Umbral Platemail Vambraces',
                'Umbral Platemail Bracer', 'Umbral Platemail Gauntlets', 'Umbral Platemail Greaves',
                'Umbral Platemail Boots' } },
    { set = 'Greenmist',         class = 'Shadowknight (Iksar)',
      items = { 'Greenmist Helm', 'Greenmist Mask', 'Greenmist Breastplate', 'Greenmist Vambraces',
                'Greenmist Bracer', 'Greenmist Greaves', 'Greenmist Boots' } },
    { set = 'Scaled Hierophant', class = 'Shaman (Iksar)',
      items = { 'Scaled Hierophant Helm', 'Scaled Hierophant Breastplate', 'Scaled Hierophant Cloak',
                'Scaled Hierophant Vambraces', 'Scaled Hierophant Bracers', 'Scaled Hierophant Gauntlets',
                'Scaled Hierophant Greaves', 'Scaled Hierophant Boots' } },
    { set = 'Rune Etched',       class = 'Shaman',
      items = { 'Rune Etched Helm', 'Rune Etched Chestplate', 'Rune Etched Vambraces', 'Rune Etched Bracer',
                'Rune Etched Gauntlets', 'Rune Etched Greaves', 'Rune Etched Boots' } },
    { set = 'Indicolite',        class = 'Warrior',
      items = { 'Indicolite Helm', 'Indicolite Breastplate', 'Indicolite Vambraces', 'Indicolite Bracer',
                'Indicolite Gauntlets', 'Indicolite Greaves', 'Indicolite Boots' } },
    { set = 'Legionnaire Scale', class = 'Warrior (Iksar)',
      items = { 'Legionnaire Scale Helm', 'Legionnaire Scale Breastplate', 'Legionnaire Scale Pauldron',
                'Legionnaire Scale Vambraces', 'Legionnaire Scale Bracers', 'Legionnaire Scale Gauntlets',
                'Legionnaire Scale Greaves', 'Legionnaire Scale Boots' } },
    { set = 'Carmine',           class = 'Wizard',
      items = { 'Carmine Turban', 'Carmine Robe', 'Carmine Sleeves', 'Carmine Trinket',
                'Carmine Gloves', 'Carmine Pants', 'Carmine Boots' } },
}
local NSETS = #ARMOR_SETS

-- Guildmasters that take each class's armor (names copied from armorturnin; all in poknowledge).
-- An empty list means "no known name": any NPC in the zone whose class reads as that class's
-- guildmaster is used instead.
local GUILDMASTERS = {
    ['Bard']                 = { 'Virtuoso Ciadus', 'Virtuoso Legilwan', 'Virtuoso Zoama' },
    ['Beastlord']            = { 'Savage Lord Cedrean', 'Savage Lord Dwev', 'Savage Lord Etherat' },
    ['Berserker']            = { 'Trelli Steelswinger' },
    ['Cleric']               = { 'High Priest Elikor', 'High Priest Eliwan', 'High Priest Vasil' },
    ['Druid']                = { 'Hierophant Trilawyth' },
    ['Enchanter']            = { 'Phantasmist Abaur', 'Phantasmist Salkith', 'Phantasmist Tairon' },
    ['Magician']             = { 'Arch Mage Deidus', 'Arch Mage Narik', 'Arch Mage Olera' },
    ['Monk']                 = { 'Grandmaster Chendra', 'Grandmaster Limsa', 'Grandmaster Vohar' },
    ['Necromancer']          = { 'Warlock Vesthin' },
    ['Paladin']              = { 'Crusader Difur', 'Crusader Gimil' },
    ['Ranger']               = { 'Warder Elwysaie' },
    ['Rogue']                = { 'Assassin Daran', 'Assassin Mirot', 'Assassin Rysarieul' },
    ['Shadowknight']         = { 'Grave Lord Dreavud' },
    ['Shadowknight (Iksar)'] = { 'Grave Lord Vizurik' },
    ['Shaman (Iksar)']       = { 'Oracle Balek' },
    ['Shaman']               = { 'Oracle Cador', 'Oracle Guwan', 'Oracle Maeth' },
    ['Warrior']              = { 'Warlord Gligoth', 'Warlord Korehan', 'Warlord Welorf' },
    ['Warrior (Iksar)']      = { 'Warlord Skriek' },
    ['Wizard']               = { 'Sorcerer Dogan', 'Sorcerer Farin', 'Sorcerer Kerynth' },
}

---------------------------------------------------------------------------
-- TUNABLES
---------------------------------------------------------------------------
-- (one table, not separate locals: Lua allows at most 200 locals in the main chunk)
local CFG = {
    SCRIPT_NAME               = 'bulktrade',   -- folder name (actor address 'script')
    MAILBOX                   = 'bulktrade',
    MAX_PARTICIPANTS          = 7,
    MAX_TRADE_ITEMS           = 8,   -- TradeWnd slots per side
    TRADE_RANGE               = 15,   -- max distance to the trade partner
    PAIR_RANGE                = 15,   -- every participant within this of every other one
    BANKER_STOP_RANGE         = 7,   -- workers stop this close to the banker (2*7 < PAIR_RANGE)
    BANK_RANGE                = 20,   -- max distance to the banker for opening the bank
    STEP_TIMEOUT_MS           = 3000,   -- cursor / target state changes
    PLACE_TRY_MS              = 2000,   -- per method when putting an item into the trade window
    CURSOR_SETTLE_MS          = 300,   -- pause after a pick-up before dropping the item somewhere
    BANK_OPEN_TIMEOUT_MS      = 5000,
    TRADE_OPEN_TIMEOUT_MS     = 15000,   -- wait for TradeWnd to open
    TRADE_COMPLETE_TIMEOUT_MS = 20000,   -- wait for TradeWnd to close after pressing Trade
    TRADE_TOTAL_TIMEOUT_MS    = 150000,   -- controller: whole trade (prep .. done)
    JOIN_TIMEOUT_MS           = 10000,
    ROUND_BANK_TIMEOUT_MS     = 240000,   -- controller: wait for every worker's bank+scan report
    NAV_TIMEOUT_MS            = 120000,
    NAV_GRACE_MS              = 1500,
    NAV_RETRIES               = 3,
    TRADE_PAUSE_MIN_MS        = 750,   -- random pause before pressing Trade: minimum
    TRADE_PAUSE_MAX_MS        = 1500,   -- random pause before pressing Trade: maximum
    ROUND_GAP_MIN_MS          = 1500,   -- random gap between rounds
    ROUND_GAP_MAX_MS          = 4000,
    MAX_ROUNDS                = 80,
    MAX_PARK_ROUNDS           = 12,   -- rounds that only park armor on a mule
    PAIR_FAIL_LIMIT           = 2,   -- a pair that failed this often is not paired again
    MAX_FAILED_ROUNDS         = 3,   -- consecutive rounds where every trade failed -> stop
    HELLO_MS                  = 3000,
    KEEPALIVE_MS              = 5000,   -- controller -> members heartbeat
    CTL_TIMEOUT_MS            = 30000,   -- worker leaves a session after this long without its controller
    STATUS_MS                 = 1000,
    PEER_STALE_MS             = 10000,
    STATUS_STALE_MS           = 5000,
    LOG_MAX_LINES             = 300,
    GM_STOP_RANGE             = 15,   -- guildmaster run: stop this close to the guildmaster
    GM_ARRIVE_RANGE           = 20,      -- guildmaster counts as reached within this distance
    GM_HUB_ZONE             = 'poknowledge',
    GM_DETOUR_ZONES           = { thebazaar = true },   -- zones left for GM_HUB_ZONE first (/travelto)
    TRAVEL_TIMEOUT_MS         = 300000,   -- /travelto to GM_HUB_ZONE
    TRAVEL_STALL_MS           = 20000,   -- still in the old zone and not moving this long -> retry
    ZONE_SETTLE_MS            = 4000,   -- after zoning: let spawns and the nav mesh load
    BAGSWAP_STOP_RANGE        = 10,   -- bag swap: controller stops this close to the mule
    BAGSWAP_MAX_ROUNDS        = 6,   -- bag swap: trade windows (8 bags each) before giving up
    BAGSWAP_NAV_TIMEOUT_MS    = 180000,   -- bag swap: controller run to the mule

    FIRST_PACK_SLOT           = 23,   -- pack1  (slots 0-22 are worn: never touched)
    LAST_PACK_SLOT            = 34,   -- pack12
    DEFAULT_PACK_SLOTS        = 10,   -- used if Me.NumBagSlots looks wrong [UNVERIFIED meaning]
    BANK_SLOTS_MAX            = 24,   -- Me.Bank(1..24)
    ARMOR_SIZE                = 3,   -- bag slots counted as free must hold this size (3 = LARGE)
    SHARED_BANK_SLOTS         = 2,   -- [UNVERIFIED] set to your account's shared bank slot count
    TRY_SHARED_BAG_NOTIFY     = false,   -- docs: "/itemnotify in sharedbank" unsupported -> locked
    BANK_WND                  = 'BigBankWnd',   -- [UNVERIFIED] bank window name
    TRADE_WND                 = 'TradeWnd',   -- docs: TradeWnd / TRDW_Trade_Button / TRDW_Cancel_Button
    TRADE_PARTNER_LABEL       = 'TRDW_HisName',   -- [UNVERIFIED] partner-name label in TradeWnd
    CHECK_TRADE_PARTNER_LABEL = true,   -- only enforced when the label reads as another PC's name
    TRADE_SLOT_BASE           = 3000,   -- docs (slot names): trade1 = 3000 .. trade8 = 3007
}

---------------------------------------------------------------------------
-- RNG (same seeding as armorturnin)
---------------------------------------------------------------------------
math.randomseed((os.time() * 1000 + math.floor((os.clock() * 1000000) % 1000000) + mq.gettime()) % 2147483647)
for _ = 1, 10 do math.random() end

-- Uniform random pause length in whole milliseconds, CFG.TRADE_PAUSE_MIN_MS..TRADE_PAUSE_MAX_MS inclusive.
local function randomTradePauseMs()
    return math.random(CFG.TRADE_PAUSE_MIN_MS, CFG.TRADE_PAUSE_MAX_MS)
end
local function randomRange(a, b) return math.random(a, b) end

---------------------------------------------------------------------------
-- LOGGING (chat + UI log)
---------------------------------------------------------------------------
local PREFIX = '\at[bulktrade]\ax '
local uiLog = {}

local function stripColors(s) return (s:gsub('\a%-?%a', '')) end

-- Log file: <MacroQuest folder>\Logs\bulktrade_<Character>.log, appended, one line per message.
-- The controller's file also contains every worker's forwarded lines ([Name] prefix).
local LOG_KIND_TAG = { info = 'INFO ', ok = 'OK   ', warn = 'WARN ', error = 'ERROR' }
local logFile, logFilePath = nil, nil
do
    local logsDir = mq.TLO.MacroQuest.Path('logs')() or (mq.configDir .. '\\..\\logs')
    local who = mq.TLO.Me.CleanName() or 'unknown'
    logFilePath = string.format('%s\\bulktrade_%s.log', logsDir, who)
    local f = io.open(logFilePath, 'a')
    if f then
        logFile = f
        logFile:write(string.format('\n===== %s  bulktrade started on %s =====\n',
            os.date('%Y-%m-%d %H:%M:%S'), who))
        logFile:flush()
    else
        printf('\at[bulktrade]\ax \ayCould not open log file %s - logging to chat/UI only.\ax', logFilePath)
        logFilePath = nil
    end
end
local function writeLogFile(kind, text)
    if not logFile then return end
    local okW = pcall(function()
        logFile:write(string.format('%s %s %s\n', os.date('%Y-%m-%d %H:%M:%S'), LOG_KIND_TAG[kind] or 'INFO ', text))
        logFile:flush()
    end)
    if not okW then logFile = nil end
end
local function closeLogFile()
    if logFile then
        pcall(function()
            logFile:write(string.format('===== %s  bulktrade stopped =====\n', os.date('%Y-%m-%d %H:%M:%S')))
            logFile:close()
        end)
        logFile = nil
    end
end

local function pushLog(kind, text)
    local clean = stripColors(text)
    table.insert(uiLog, { text = clean, kind = kind })
    while #uiLog > CFG.LOG_MAX_LINES do table.remove(uiLog, 1) end
    writeLogFile(kind, clean)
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
local function warn(fmt, ...)
    local text = string.format(fmt, ...)
    printf('%s\ay%s\ax', PREFIX, text)
    pushLog('warn', text)
end

---------------------------------------------------------------------------
-- HELPERS
---------------------------------------------------------------------------
local function lower(s) return s and tostring(s):lower() or '' end
local function titleCase(s) return (tostring(s or ''):gsub('^%l', string.upper)) end

local MY_NAME = mq.TLO.Me.CleanName() or ''
local ME      = lower(MY_NAME)

local ITEM_TO_SET = {}
for idx, def in ipairs(ARMOR_SETS) do
    for _, name in ipairs(def.items) do ITEM_TO_SET[name:lower()] = idx end
end

local function cursorEmpty() return (mq.TLO.Cursor.ID() or 0) == 0 end
local function cursorHasItem() return (mq.TLO.Cursor.ID() or 0) > 0 end
local function tradeOpen() return mq.TLO.Window(CFG.TRADE_WND).Open() == true end
local function bankOpen() return mq.TLO.Window(CFG.BANK_WND).Open() == true end
local function navLoaded() return mq.TLO.Plugin('MQ2Nav').IsLoaded() == true end
local function navActive() return navLoaded() and mq.TLO.Navigation.Active() == true end
local function dannetLoaded() return mq.TLO.Plugin('MQ2DanNet').IsLoaded() == true end

local function dist3(a, b)
    local dx, dy, dz = (a.x or 0) - (b.x or 0), (a.y or 0) - (b.y or 0), (a.z or 0) - (b.z or 0)
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function giveTotal(list)
    local n = 0
    for _, e in ipairs(list or {}) do n = n + (e.n or 0) end
    return n
end

local function listText(list)
    local parts = {}
    for _, e in ipairs(list or {}) do
        parts[#parts + 1] = string.format('%d %s', e.n, ARMOR_SETS[e.k].class)
    end
    return #parts > 0 and table.concat(parts, ', ') or 'nothing'
end

-- The one primary character. The file is the only source of truth: a character is the primary
-- if and only if the file holds its name. armorturnin reads the same file (keep them in step).
local ROLE = {
    DEFAULT  = 'Bowner',                                   -- used until a primary has been chosen
    file     = mq.configDir .. '\\armor_primary.txt',
    cur      = nil,      -- display name of the primary (nil = file unreadable: nobody is)
    POLL_MS  = 1000,
    HANDOVER_DELAY_MS = 2000,    -- let everyone leave the old session first
    HANDOVER_WAIT_MS  = 12000,   -- wait this long for the old session's characters to report in
    lastPoll = 0,
    confirm  = nil,      -- UI: name waiting for a Yes/No
    req      = nil,      -- UI: confirmed name, handled by the pump
    handover = nil,      -- session passed on by the previous primary
}

-- Name in the file; DEFAULT when there is no file yet; nil when it cannot be read properly.
function ROLE.read()
    local f, _, code = io.open(ROLE.file, 'r')
    if not f then return code == 2 and ROLE.DEFAULT or nil end
    local txt = f:read('*a') or ''
    f:close()
    local n = txt:match('^(%a+)%s*\n')
    return n and titleCase(n:lower()) or nil
end

function ROLE.write(name)
    local f, e = io.open(ROLE.file, 'w')
    if not f then return false, e end
    f:write(titleCase(lower(name)), '\n')
    f:close()
    return lower(ROLE.read()) == lower(name), 'could not read it back'
end

-- Fresh read, used right before anything is handed to a guildmaster. Unreadable file = no.
function ROLE.isMe() return lower(ROLE.read()) == ME end

ROLE.cur = ROLE.read()

-- shared runtime flags
local state = {
    running      = true,
    isController = lower(ROLE.cur) == ME,
}

---------------------------------------------------------------------------
-- INVENTORY SCAN (pack slots 23..34 + bags, bank 1..24 + bags, shared bank)
---------------------------------------------------------------------------
local function packRange()
    local n = tonumber(mq.TLO.Me.NumBagSlots() or 0) or 0
    if n < 1 or n > (CFG.LAST_PACK_SLOT - CFG.FIRST_PACK_SLOT + 1) then n = CFG.DEFAULT_PACK_SLOTS end
    return CFG.FIRST_PACK_SLOT, CFG.FIRST_PACK_SLOT + n - 1
end

local function bankSlotCount()
    local n = tonumber(mq.TLO.Inventory.Bank.BagSlots() or 0) or 0
    if n < 1 or n > CFG.BANK_SLOTS_MAX then n = CFG.BANK_SLOTS_MAX end
    return n
end

local function newCounts()
    local t = {}
    for k = 1, NSETS do t[k] = { c = 0, b = 0, s = 0, lock = 0, cm = 0 } end
    return t
end

-- where: 'carried' | 'bank' | 'shared'; locked = cannot be moved by this script
-- cap = size capacity of the bag holding the piece (99 for a top-level slot); used for swaps.
local function addEntry(rep, where, k, item, cmd, locked, cap)
    local nd = item.NoDrop() == true
    local e = { k = k, name = item.Name(), cmd = cmd, size = item.Size() or 2, nodrop = nd,
                where = where, locked = locked or nd, cap = cap or 99 }
    local cnt = rep.counts[k]
    if where == 'carried' then
        cnt.c = cnt.c + 1
        if not e.locked then cnt.cm = cnt.cm + 1 end
    elseif where == 'bank' then
        cnt.b = cnt.b + 1
    else
        cnt.s = cnt.s + 1
    end
    if e.locked then cnt.lock = cnt.lock + 1 end
    table.insert(rep[where], e)
end

local function scanAll()
    local rep = { counts = newCounts(), carried = {}, bank = {}, shared = {},
                  bagFree = 0, bankFree = 0, sharedFree = 0, bankSpots = {}, sharedSpots = {} }

    -- carried: general inventory slots and bag contents (never worn slots 0-22)
    local first, last = packRange()
    for slot = first, last do
        local inv = mq.TLO.Me.Inventory(slot)
        if inv() then
            local size = inv.Container() or 0
            if size > 0 then
                local cap = inv.SizeCapacity() or 0
                for i = 1, size do
                    local item = inv.Item(i)
                    if item() then
                        local k = ITEM_TO_SET[lower(item.Name())]
                        if k then
                            -- /itemnotify in packN M uses 1-based bag slots; ItemSlot2 is 0-based.
                            local pNum = (item.ItemSlot() or slot) - 22
                            local sub = item.ItemSlot2()
                            local sNum = (sub and sub >= 0) and (sub + 1) or i
                            addEntry(rep, 'carried', k, item,
                                string.format('/itemnotify in pack%d %d leftmouseup', pNum, sNum), nil, cap)
                        end
                    elseif cap >= CFG.ARMOR_SIZE then
                        rep.bagFree = rep.bagFree + 1
                    end
                end
            else
                local k = ITEM_TO_SET[lower(inv.Name())]
                if k then addEntry(rep, 'carried', k, inv, string.format('/itemnotify %d leftmouseup', slot)) end
            end
        else
            rep.bagFree = rep.bagFree + 1   -- empty top-level pack slot
        end
    end

    -- bank
    for slot = 1, bankSlotCount() do
        local b = mq.TLO.Me.Bank(slot)
        if b() then
            local size = b.Container() or 0
            if size > 0 then
                local cap = b.SizeCapacity() or 0
                for i = 1, size do
                    local item = b.Item(i)
                    local cmd = string.format('/itemnotify in bank%d %d leftmouseup', slot, i)
                    if item() then
                        local k = ITEM_TO_SET[lower(item.Name())]
                        if k then addEntry(rep, 'bank', k, item, cmd, nil, cap) end
                    else
                        table.insert(rep.bankSpots, { cmd = cmd, cap = cap })
                    end
                end
            else
                local k = ITEM_TO_SET[lower(b.Name())]
                if k then addEntry(rep, 'bank', k, b, string.format('/itemnotify bank%d leftmouseup', slot)) end
            end
        else
            table.insert(rep.bankSpots, { cmd = string.format('/itemnotify bank%d leftmouseup', slot), cap = 99 })
        end
    end

    -- shared bank [UNVERIFIED slot count / itemnotify slot names]
    for slot = 1, CFG.SHARED_BANK_SLOTS do
        local b = mq.TLO.Me.SharedBank(slot)
        if b() then
            local size = b.Container() or 0
            if size > 0 then
                local cap = b.SizeCapacity() or 0
                for i = 1, size do
                    local item = b.Item(i)
                    local cmd = string.format('/itemnotify in sharedbank%d %d leftmouseup', slot, i)
                    if item() then
                        local k = ITEM_TO_SET[lower(item.Name())]
                        if k then addEntry(rep, 'shared', k, item, cmd, not CFG.TRY_SHARED_BAG_NOTIFY, cap) end
                    elseif CFG.TRY_SHARED_BAG_NOTIFY then
                        table.insert(rep.sharedSpots, { cmd = cmd, cap = cap })
                    end
                end
            else
                local k = ITEM_TO_SET[lower(b.Name())]
                if k then addEntry(rep, 'shared', k, b, string.format('/itemnotify sharedbank%d leftmouseup', slot)) end
            end
        else
            table.insert(rep.sharedSpots, { cmd = string.format('/itemnotify sharedbank%d leftmouseup', slot), cap = 99 })
        end
    end

    for _, s in ipairs(rep.bankSpots) do if s.cap >= CFG.ARMOR_SIZE then rep.bankFree = rep.bankFree + 1 end end
    for _, s in ipairs(rep.sharedSpots) do if s.cap >= CFG.ARMOR_SIZE then rep.sharedFree = rep.sharedFree + 1 end end
    return rep
end

local function totalsOf(rep)
    local t = {}
    for k = 1, NSETS do
        local c = rep.counts[k]
        t[k] = c.c + c.b + c.s
    end
    return t
end

-- Compact report sent to the controller.
local function makeReport(rep)
    return {
        counts = rep.counts, bagFree = rep.bagFree, bankFree = rep.bankFree, sharedFree = rep.sharedFree,
        zone = mq.TLO.Zone.ID() or 0,
        x = mq.TLO.Me.X() or 0, y = mq.TLO.Me.Y() or 0, z = mq.TLO.Me.Z() or 0,
    }
end

---------------------------------------------------------------------------
-- PROTOCOL (actors + local delivery)
---------------------------------------------------------------------------
local inbox = {}
local names = {}          -- lname -> display name (learned from actor senders)
names[ME] = MY_NAME

local function dn(lname) return names[lname] or titleCase(lname) end

local actor = actors.register(CFG.MAILBOX, function(message)
    -- No delays/commands here: just queue for the main loop.
    local c = message.content
    if type(c) ~= 'table' then return end
    local from = message.sender and message.sender.character
    if not from or from == '' then return end
    local lf = lower(from)
    if lf == ME then return end           -- own broadcasts; local mail is delivered directly
    names[lf] = from
    inbox[#inbox + 1] = { from = lf, c = c }
end)

local function sendTo(lname, payload)
    if lname == ME then
        inbox[#inbox + 1] = { from = ME, c = payload }
    else
        actor:send({ character = dn(lname), script = CFG.SCRIPT_NAME, mailbox = CFG.MAILBOX }, payload)
    end
end

local function broadcast(payload)
    actor:send(payload)   -- every actor with this mailbox (all clients running bulktrade)
end

local pump                -- forward declaration (defined after worker + controller)
local wk                  -- forward declaration (worker state)

-- Wait up to ms for cond(); keeps messages and the controller flowing. False on timeout/abort.
local function waitFor(ms, cond)
    local deadline = mq.gettime() + ms
    while mq.gettime() < deadline do
        if cond() then return true end
        if not state.running or wk.abortReq or wk.cancelReq then return false end
        mq.delay(50)
        pump()
    end
    return cond() == true
end
local function sleepMs(ms)
    waitFor(ms, function() return false end)
end

---------------------------------------------------------------------------
-- WORKER PRIMITIVES (main loop only; may delay)
---------------------------------------------------------------------------
-- Received / withdrawn armor must NEVER be equipped. /autoinventory equips an item into an
-- empty worn slot it fits, so items are placed into a specific free bag slot instead.

-- Command that drops the cursor item into the first free carried slot that fits it
-- (bag slots first, then an empty top-level pack slot). nil = no room in the bags.
local function freeBagSlotCmd(size)
    size = size or CFG.ARMOR_SIZE
    local first, last = packRange()
    local emptyTop
    for slot = first, last do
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

-- Put the cursor item into a free bag slot (never into a worn slot). True when the cursor is empty.
-- The game needs a moment after a pick-up before it accepts the drop; sending the drop too soon
-- left the item on the cursor and was reported as a failure even though it landed later.
-- So: settle, drop, wait; if it is still on the cursor, look up a slot again and retry, and only
-- report failure after a final check.
local function putCursorInBag()
    if cursorEmpty() then return true end
    mq.delay(CFG.CURSOR_SETTLE_MS)
    for _ = 1, 3 do
        if cursorEmpty() then return true end
        local cmd = freeBagSlotCmd(mq.TLO.Cursor.Size() or CFG.ARMOR_SIZE)
        if not cmd then return false end
        mq.cmd('/nomodkey ' .. cmd)
        local deadline = mq.gettime() + CFG.STEP_TIMEOUT_MS
        while cursorHasItem() and mq.gettime() < deadline do mq.delay(50) end
        if cursorEmpty() then return true end
        mq.delay(CFG.CURSOR_SETTLE_MS)
    end
    return cursorEmpty()
end

local function clearCursor()
    if cursorHasItem() then
        if not putCursorInBag() then
            -- Last resort (bags full): auto-inventory. Anything it equips is taken off again by
            -- the worn-slot guard that runs after every job (see unequipNew).
            mq.cmd('/autoinventory')
            local deadline = mq.gettime() + CFG.STEP_TIMEOUT_MS
            while cursorHasItem() and mq.gettime() < deadline do mq.delay(50) end
        end
    end
    return cursorEmpty()
end

-- Worn-slot guard. Snapshot worn slots 0-22 before a job; afterwards, any armor-set piece that
-- appeared in a slot that was EMPTY before (equipped by the game during a withdraw, trade or
-- auto-inventory) is taken off and put into the bags. Items that were already worn are never touched.
local function wornSnapshot()
    local snap = {}
    for slot = 0, 22 do snap[slot] = mq.TLO.Me.Inventory(slot).ID() or 0 end
    return snap
end

local function unequipNew(snap)
    if not snap then return 0 end
    local removed = 0
    for slot = 0, 22 do
        local it = mq.TLO.Me.Inventory(slot)
        local id = it.ID() or 0
        if snap[slot] == 0 and id > 0 and ITEM_TO_SET[lower(it.Name())] then
            local name = it.Name()
            if cursorHasItem() then putCursorInBag() end
            if cursorEmpty() then
                mq.cmd(string.format('/nomodkey /itemnotify %d leftmouseup', slot))
                local deadline = mq.gettime() + CFG.STEP_TIMEOUT_MS
                while cursorEmpty() and mq.gettime() < deadline do mq.delay(50) end
                if cursorHasItem() and lower(mq.TLO.Cursor.Name()) == lower(name) then
                    if putCursorInBag() then
                        removed = removed + 1
                        warn('Unequipped %s (received armor is never worn).', name)
                    else
                        -- no bag room: put it back on rather than leave it on the cursor
                        mq.cmd(string.format('/nomodkey /itemnotify %d leftmouseup', slot))
                        local d2 = mq.gettime() + CFG.STEP_TIMEOUT_MS
                        while cursorHasItem() and mq.gettime() < d2 do mq.delay(50) end
                        err('Could not unequip %s - no free bag slot.', name)
                    end
                end
            end
        end
    end
    return removed
end

local function cancelTradeWnd()
    if tradeOpen() then
        mq.cmdf('/notify %s TRDW_Cancel_Button leftmouseup', CFG.TRADE_WND)
        local deadline = mq.gettime() + CFG.STEP_TIMEOUT_MS
        while tradeOpen() and mq.gettime() < deadline do mq.delay(50) end
    end
end

local function closeBank()
    if bankOpen() then
        mq.TLO.Window(CFG.BANK_WND).DoClose()
        local deadline = mq.gettime() + CFG.STEP_TIMEOUT_MS
        while bankOpen() and mq.gettime() < deadline do mq.delay(50) end
    end
end

-- Pick an entry onto the cursor and verify it is the expected item.
local function pickUp(e)
    if cursorHasItem() and not clearCursor() then return false, 'cursor is not empty' end
    mq.cmd('/nomodkey ' .. e.cmd)
    if not waitFor(CFG.STEP_TIMEOUT_MS, cursorHasItem) then return false, 'could not pick up ' .. e.name end
    if lower(mq.TLO.Cursor.Name()) ~= lower(e.name) then
        local got = mq.TLO.Cursor.Name() or '?'
        clearCursor()
        return false, string.format('picked up "%s", expected "%s"', got, e.name)
    end
    -- Let the pick-up settle before the caller drops the item (bank, bag, trade or swap);
    -- dropping immediately is what produced the false "did not go into bags" warnings.
    sleepMs(CFG.CURSOR_SETTLE_MS)
    return true
end

local function navTo(spawnId, stopRange)
    local function dist()
        local s = mq.TLO.Spawn(spawnId)
        if (s.ID() or 0) == 0 then return nil end
        return s.Distance3D() or 9999
    end
    local d = dist()
    if not d then return false, 'spawn is gone' end
    if d <= stopRange then return true end
    if not navLoaded() then return false, 'MQ2Nav not loaded' end
    if mq.TLO.Navigation.MeshLoaded() ~= true then return false, 'no nav mesh loaded' end
    if mq.TLO.Navigation.PathExists('id ' .. spawnId)() ~= true then return false, 'no nav path' end
    for _ = 1, CFG.NAV_RETRIES do
        mq.cmdf('/nav id %d', spawnId)
        local start = mq.gettime()
        local done = waitFor(CFG.NAV_TIMEOUT_MS, function()
            local dd = dist()
            if not dd or dd <= stopRange then return true end
            return (not navActive()) and (mq.gettime() - start > CFG.NAV_GRACE_MS)
        end)
        if navActive() then mq.cmd('/nav stop') end
        d = dist()
        if not d then return false, 'spawn is gone' end
        if d <= stopRange then return true end
        if not done then break end   -- aborted / timed out
    end
    return false, string.format('nav stopped %.0f away (need <= %d)', d or 9999, stopRange)
end

local function findBanker()
    local s = mq.TLO.NearestSpawn('npc banker')          -- docs: 'banker' = NPC bankers
    if (s.ID() or 0) == 0 then s = mq.TLO.NearestSpawn('npc class banker') end
    if (s.ID() or 0) == 0 then s = mq.TLO.NearestSpawn('npc Banker') end   -- name contains Banker
    if (s.ID() or 0) == 0 then return nil end
    return s
end

local function openBank(bankerId)
    if bankOpen() then return true end
    local id = bankerId or 0
    if id == 0 or (mq.TLO.Spawn(id).ID() or 0) == 0 then
        local s = findBanker()
        if not s then return false, 'no banker in zone' end
        id = s.ID()
    end
    local d = mq.TLO.Spawn(id).Distance3D() or 9999
    if d > CFG.BANK_RANGE then
        local okNav, why = navTo(id, CFG.BANKER_STOP_RANGE)
        if not okNav then return false, 'cannot reach banker: ' .. (why or '?') end
    end
    if mq.TLO.Target.ID() ~= id then
        mq.TLO.Spawn(id).DoTarget()
        if not waitFor(CFG.STEP_TIMEOUT_MS, function() return mq.TLO.Target.ID() == id end) then
            return false, 'could not target banker'
        end
    end
    mq.cmd('/click right target')   -- [UNVERIFIED] opens the bank window on a banker
    if not waitFor(CFG.BANK_OPEN_TIMEOUT_MS, bankOpen) then return false, 'bank window did not open' end
    return true
end

-- Deposit carried armor pieces into bank, then shared bank (bank window must be open).
-- keep(e) -> true leaves that piece in the bags (nil keep = deposit everything).
local function depositCarried(rep, keep)
    local moved, failures = 0, 0
    local function takeSpot(list, size)
        for i, s in ipairs(list) do
            if s.cap >= size then return table.remove(list, i) end
        end
        return nil
    end
    local list = {}
    for _, e in ipairs(rep.carried) do
        if not (keep and keep(e)) then list[#list + 1] = e end
    end
    for _, e in ipairs(list) do
        if not state.running or wk.abortReq then break end
        local spot = takeSpot(rep.bankSpots, e.size)
        if not spot and not e.nodrop then spot = takeSpot(rep.sharedSpots, e.size) end
        if not spot then break end
        local okPick, why = pickUp(e)
        if not okPick then
            warn('Deposit: %s', why)
            failures = failures + 1
        else
            mq.cmd('/nomodkey ' .. spot.cmd)
            if waitFor(CFG.STEP_TIMEOUT_MS, cursorEmpty) then
                moved = moved + 1
            else
                clearCursor()
                failures = failures + 1
            end
        end
        if failures >= 3 then warn('Deposit: too many failures, stopping.') break end
    end
    return moved
end

-- Withdraw n pieces of class k from bank / shared bank into bags (bank window open).
local function withdrawClass(rep, k, n)
    local got = 0
    local free = rep.bagFree
    local function from(list)
        for _, e in ipairs(list) do
            if got >= n or free <= 0 then return end
            if not state.running or wk.abortReq or wk.cancelReq then return end
            if e.k == k and not e.locked and not e.taken then
                local okPick, why = pickUp(e)
                if okPick then
                    -- into a specific free bag slot (never /autoinventory, which can equip it)
                    if putCursorInBag() then
                        e.taken = true
                        got = got + 1
                        free = free - 1
                    else
                        warn('Withdraw: no free bag slot for %s - putting it back.', e.name)
                        mq.cmd('/nomodkey ' .. e.cmd)          -- its bank slot is empty again
                        waitFor(CFG.STEP_TIMEOUT_MS, cursorEmpty)
                        if cursorHasItem() then clearCursor() end
                        return
                    end
                else
                    warn('Withdraw: %s', why)
                end
            end
        end
    end
    from(rep.bank)
    from(rep.shared)
    return got
end

-- Swap one carried piece c (should go to the bank) with one banked piece b (should go to the bags).
-- Needs no free slot: c is clicked onto b's slot, b comes back on the cursor, and b is put into
-- the bag slot c just left. Bank window must be open.
-- [UNVERIFIED in docs: clicking an item onto an occupied slot swaps the two (standard EQ behaviour)]
local function swapOne(c, b)
    local okPick, why = pickUp(c)
    if not okPick then return false, why end
    mq.cmd('/nomodkey ' .. b.cmd)
    local function holdingB() return cursorHasItem() and lower(mq.TLO.Cursor.Name()) == lower(b.name) end
    if not waitFor(CFG.STEP_TIMEOUT_MS, holdingB) then
        -- The swap did not happen: put c back into its own bag slot.
        if cursorHasItem() and lower(mq.TLO.Cursor.Name()) == lower(c.name) then
            mq.cmd('/nomodkey ' .. c.cmd)
            waitFor(CFG.STEP_TIMEOUT_MS, cursorEmpty)
        end
        if cursorHasItem() then clearCursor() end
        return false, string.format('%s did not swap with %s', c.name, b.name)
    end
    mq.cmd('/nomodkey ' .. c.cmd)
    if not waitFor(CFG.STEP_TIMEOUT_MS, cursorEmpty) then
        clearCursor()
        if cursorHasItem() then return false, b.name .. ' is stuck on the cursor' end
    end
    return true
end

-- Bring n[k] banked pieces of class k into the bags by swapping them with carried pieces for
-- which canGo(e) is true (pieces that belong in the bank). Sizes are checked both ways.
-- Decrements n[k] for each piece swapped in. Bank window must be open. Returns swaps done.
local function swapIn(rep, n, canGo)
    local swapped, failures = 0, 0
    local carried = {}
    for _, e in ipairs(rep.carried) do
        if not e.locked and canGo(e) then carried[#carried + 1] = e end
    end
    if #carried == 0 then return 0 end
    for _, list in ipairs({ rep.bank, rep.shared }) do
        for _, b in ipairs(list) do
            if not state.running or wk.abortReq or wk.cancelReq or failures >= 3 then return swapped end
            if not b.locked and not b.taken and (n[b.k] or 0) > 0 then
                local pick
                for _, c in ipairs(carried) do
                    if not c.used and c.k ~= b.k and c.size <= b.cap and b.size <= c.cap
                        and not (b.where == 'shared' and c.nodrop) then
                        pick = c
                        break
                    end
                end
                if pick then
                    pick.used = true
                    local okS, why = swapOne(pick, b)
                    if okS then
                        b.taken = true
                        n[b.k] = n[b.k] - 1
                        swapped = swapped + 1
                    else
                        warn('Swap: %s', why)
                        failures = failures + 1
                    end
                end
            end
        end
    end
    return swapped
end

-- Names in my trade slots (empty list = not readable). [UNVERIFIED: InvSlot(3000+i).Item]
local function readMyTradeSlots()
    local list = {}
    for i = 0, CFG.MAX_TRADE_ITEMS - 1 do
        local n = mq.TLO.InvSlot(CFG.TRADE_SLOT_BASE + i).Item.Name()
        if n and n ~= '' and n ~= 'NULL' then list[#list + 1] = lower(n) end
    end
    return list
end

-- true, labelText when the trade window clearly belongs to another PC. [UNVERIFIED label name]
-- The label name is unverified. When that child window does not exist, Child() gives back an
-- object without a Text member, and calling it raised "attempt to call field 'Text' (a nil value)",
-- which killed the script after the first item. Read it inside pcall; if that fails, switch the
-- label check off for the rest of the run (the partner is still checked by target + session).
local partnerLabelUsable = CFG.CHECK_TRADE_PARTNER_LABEL
local function tradePartnerMismatch(partnerName)
    if not partnerLabelUsable or not tradeOpen() then return false end
    local okRead, txt = pcall(function()
        return mq.TLO.Window(CFG.TRADE_WND).Child(CFG.TRADE_PARTNER_LABEL).Text()
    end)
    if not okRead then
        partnerLabelUsable = false
        warn('Trade window label %s does not exist - partner-name check is off (partner is still checked by target and session).',
            CFG.TRADE_PARTNER_LABEL)
        return false
    end
    if not txt then return false end
    txt = tostring(txt)
    if txt == '' or txt == 'NULL' then return false end
    if lower(txt):find(lower(partnerName), 1, true) then return false end
    if not txt:match('^%a+$') then return false end
    local s = mq.TLO.Spawn('pc =' .. txt)
    if (s.ID() or 0) > 0 then return true, txt end
    return false
end

local function sortedCopy(list)
    local t = {}
    for i, v in ipairs(list) do t[i] = lower(v) end
    table.sort(t)
    return t
end

local function sameList(a, b)
    if #a ~= #b then return false end
    local sa, sb = sortedCopy(a), sortedCopy(b)
    for i = 1, #sa do if sa[i] ~= sb[i] then return false end end
    return true
end

---------------------------------------------------------------------------
-- WORKER (executes orders; no planning)
---------------------------------------------------------------------------
wk = {
    controller     = nil,   -- lname of the controller of my session
    sid            = nil,
    members        = {},    -- lname -> true
    orders         = {},
    trade          = nil,   -- current trade { tid, role, partner, give, recv, items, phase, pre }
    abortReq       = false,
    cancelReq      = false,
    bankerId       = 0,
    job            = nil,
    lastHello      = 0,
    lastStatus     = 0,
    lastGuard      = 0,
    lastIgnoreLog  = 0,
    lastCtl        = 0,     -- last message from my controller (it sends a keepalive every few s)
}

local function wkSend(payload)
    if not wk.controller then return end
    payload.to = 'ctl'
    payload.sid = wk.sid
    sendTo(wk.controller, payload)
end

-- Log locally and forward to the controller's log (if it is another character).
local function wlog(kind, fmt, ...)
    local text = string.format(fmt, ...)
    if kind == 'error' then err('%s', text) elseif kind == 'warn' then warn('%s', text)
    elseif kind == 'ok' then ok('%s', text) else msg('%s', text) end
    if wk.controller and wk.controller ~= ME then
        wkSend({ t = 'log', kind = kind, text = text })
    end
end

local function clearSession(why)
    if wk.controller then msg('Left session of %s (%s).', dn(wk.controller), why or 'leave') end
    wk.controller, wk.sid, wk.members, wk.orders, wk.trade = nil, nil, {}, {}, nil
    wk.bankerId = 0
    wk.bs = nil
end

function wk.onMessage(from, c)
    if c.t == 'ping' then
        wk.lastHello = 0
        return
    end
    if c.t == 'role' then                      -- someone changed the primary: re-read the file now
        ROLE.sync(true)
        return
    end
    if c.t == 'handover' then                  -- the previous primary passes its session on to me
        ROLE.sync(true)
        if state.isController and from ~= ME then
            ROLE.handover = { c = c, at = mq.gettime() + ROLE.HANDOVER_DELAY_MS,
                              deadline = mq.gettime() + ROLE.HANDOVER_WAIT_MS }
        end
        return
    end
    if c.t == 'join' then
        local refuse
        ROLE.sync(true)
        if from ~= lower(ROLE.cur) then
            refuse = (ROLE.cur or 'nobody') .. ' is the primary character'
        elseif wk.controller and wk.controller ~= from and not c.force then
            refuse = 'already in a session with ' .. dn(wk.controller)
        end
        if refuse then
            sendTo(from, { to = 'ctl', t = 'refused', sid = c.sid, reason = refuse })
            return
        end
        if wk.controller and wk.controller ~= from then
            -- Taken over by another controller (user picked this character there): drop the old
            -- session, cancel anything in progress, and tell the old controller.
            warn('Taken over by %s - leaving the session of %s.', dn(from), dn(wk.controller))
            sendTo(wk.controller, { to = 'ctl', t = 'refused', sid = wk.sid,
                                    reason = 'taken over by ' .. dn(from) })
            wk.abortReq = true
        end
        if wk.controller == from and wk.sid ~= c.sid then wk.abortReq = true end
        wk.lastCtl = mq.gettime()
        wk.controller, wk.sid, wk.members = from, c.sid, {}
        names[from] = c.controller or names[from]
        for _, n in ipairs(c.members or {}) do
            wk.members[lower(n)] = true
            names[lower(n)] = n
        end
        wk.orders = {}
        msg('Joined session of %s (%d participants).', dn(from), #(c.members or {}))
        wkSend({ t = 'joined' })
        wk.lastStatus = 0
        return
    end

    -- Everything else: only from my controller, for my session.
    if not wk.controller or from ~= wk.controller or c.sid ~= wk.sid then
        if c.t == 'keepalive' then return end      -- an old controller's heartbeat: ignore quietly
        if mq.gettime() - wk.lastIgnoreLog > 5000 then
            wk.lastIgnoreLog = mq.gettime()
            warn('Ignored "%s" from %s (not my session controller).', tostring(c.t), dn(from))
        end
        return
    end
    wk.lastCtl = mq.gettime()                     -- my controller is alive
    if c.t == 'keepalive' then return end

    if c.t == 'leave' then
        wk.abortReq = true
        clearSession('controller ended the session')
    elseif c.t == 'quit' then
        wk.abortReq = true
        state.running = false
    elseif c.t == 'abort' then
        wk.abortReq = true
        wk.orders = {}
    elseif c.t == 'tcancel' then
        if wk.trade and wk.trade.tid == c.tid then wk.cancelReq = true end
        local keep = {}
        for _, o in ipairs(wk.orders) do if o.tid ~= c.tid then keep[#keep + 1] = o end end
        wk.orders = keep
        table.insert(wk.orders, 1, c)
    else
        table.insert(wk.orders, c)
    end
end

-- Periodic hello / status (non-blocking).
local function wkHeartbeat()
    local now = mq.gettime()
    -- A controller that stopped (closed client, /lua stop, crash) never disbands its session;
    -- leave it on our own so this character can join a new one.
    -- (Not during a guildmaster run: zoning can hold up the controller's keepalives.)
    if wk.controller and wk.controller ~= ME and wk.lastCtl > 0 and now - wk.lastCtl > CFG.CTL_TIMEOUT_MS
        and wk.job ~= 'gmrun' and wk.job ~= 'refill' then
        warn('No word from controller %s for %d s - leaving its session.', dn(wk.controller),
            math.floor(CFG.CTL_TIMEOUT_MS / 1000))
        wk.abortReq = true
        clearSession('controller stopped responding')
        wk.lastHello = 0
    end
    if now - wk.lastHello >= CFG.HELLO_MS then
        wk.lastHello = now
        if not state.isController then
            broadcast({ to = 'ctl', t = 'hello', session = wk.controller and dn(wk.controller) or '' })
        end
    end
    if wk.controller and now - wk.lastStatus >= CFG.STATUS_MS then
        wk.lastStatus = now
        local bdist
        if wk.bankerId > 0 then
            local s = mq.TLO.Spawn(wk.bankerId)
            if (s.ID() or 0) > 0 then bdist = s.Distance3D() end
        end
        wkSend({ t = 'status', x = mq.TLO.Me.X() or 0, y = mq.TLO.Me.Y() or 0, z = mq.TLO.Me.Z() or 0,
                 zone = mq.TLO.Zone.ID() or 0, bdist = bdist, job = wk.job or 'idle' })
    end
end

-- Cancel any trade window that is not part of the ordered trade.
local function wkTradeGuard()
    if not tradeOpen() then return end
    local t = wk.trade
    local allowed = false
    if t then
        local p = t.phase
        if p == 'placing' or p == 'placed' or p == 'verified' or p == 'pressing' then allowed = true end
        if p == 'prepped' and t.role == 'recv' then allowed = true end   -- initiator's first item
        if allowed then
            local bad, who = tradePartnerMismatch(t.partnerName)
            if bad then
                allowed = false
                wlog('warn', 'Trade window is with %s, not %s - cancelling.', who, t.partnerName)
                if t.phase ~= 'prepped' then wk.cancelReq = true end
            end
        end
    end
    if not allowed and mq.gettime() - wk.lastGuard > 1000 then
        wk.lastGuard = mq.gettime()
        mq.cmdf('/notify %s TRDW_Cancel_Button leftmouseup', CFG.TRADE_WND)
        wlog('warn', 'Cancelled a trade that was not ordered by the session controller.')
    end
end

local function partnerSpawn(t)
    local s = mq.TLO.Spawn('pc =' .. t.partnerName)
    if (s.ID() or 0) == 0 then return nil end
    return s
end

local function wkAbortCleanup()
    if navActive() then mq.cmd('/nav stop') end
    cancelTradeWnd()
    clearCursor()
    closeBank()
    wk.trade = nil
    wk.orders = {}
end

-- ---- jobs -----------------------------------------------------------------
local function jobScan(o)
    wkSend({ t = 'inv', rid = o.rid, rep = makeReport(scanAll()) })
end

local function jobBank(o)
    local rep = scanAll()
    local note
    if #rep.carried > 0 and (rep.bankFree > 0 or rep.sharedFree > 0) then
        local opened, why = openBank(wk.bankerId)
        if opened then
            local n = depositCarried(rep)
            if n > 0 then msg('Deposited %d armor piece(s).', n) end
        else
            note = why
            wlog('warn', 'Banking skipped: %s', why or '?')
        end
        closeBank()
        clearCursor()
        rep = scanAll()
    end
    wkSend({ t = 'inv', rid = o.rid, rep = makeReport(rep), err = note })
end

-- Stage the inventory before trading: armor this character will GIVE AWAY goes into bags,
-- armor it KEEPS goes into the bank. o.out[k] = pieces of class k it still has to give away;
-- o.reserve = free bag slots to leave for receiving (only when it receives more than it gives).
local function jobStage(o)
    local out = {}
    for k = 1, NSETS do out[k] = 0 end
    for _, e in ipairs(o.out or {}) do out[e.k] = e.n end
    local reserve = o.reserve or 0
    local snap = wornSnapshot()
    local rep = scanAll()
    local note
    local deposited, withdrawn, swapped = 0, 0, 0

    -- carried pieces to keep in bags per class = min(carried, still to give away)
    local function plan(r)
        local depositNeeded, withdrawWanted = false, false
        for k = 1, NSETS do
            local cnt = r.counts[k]
            if cnt.c > out[k] then depositNeeded = true end
            if out[k] > cnt.cm and (cnt.b + cnt.s - cnt.lock) > 0 then withdrawWanted = true end
        end
        return depositNeeded, withdrawWanted
    end

    local depositNeeded, withdrawWanted = plan(rep)
    if (depositNeeded and (rep.bankFree > 0 or rep.sharedFree > 0)) or (withdrawWanted and rep.bagFree > reserve)
        or (depositNeeded and withdrawWanted) then   -- last case: everything full, swaps can still help
        local opened, why = openBank(wk.bankerId)
        if not opened then
            note = why
            wlog('warn', 'Staging skipped: %s', why or '?')
        else
            -- up to 3 passes: deposit kept armor (frees bag slots), withdraw outgoing armor
            -- (frees bank slots), repeat while something still moves.
            for _ = 1, 3 do
                if not state.running or wk.abortReq then break end
                local movedThisPass = 0

                local left = {}
                for k = 1, NSETS do left[k] = out[k] end
                local n = depositCarried(rep, function(e)
                    if left[e.k] > 0 and not e.locked then
                        left[e.k] = left[e.k] - 1
                        return true          -- outgoing piece: stays in bags
                    end
                    return false             -- kept piece (or extra): goes to the bank
                end)
                deposited = deposited + n
                movedThisPass = movedThisPass + n
                clearCursor()
                rep = scanAll()

                -- withdraw outgoing pieces, round-robin over classes (largest shortfall first)
                local free = rep.bagFree - reserve
                local want = {}
                for k = 1, NSETS do
                    local cnt = rep.counts[k]
                    local inBank = cnt.b + cnt.s - (cnt.lock - (cnt.c - cnt.cm))
                    want[k] = math.max(0, math.min(out[k] - cnt.cm, inBank))
                end
                local alloc = {}
                for k = 1, NSETS do alloc[k] = 0 end
                local progress = true
                while free > 0 and progress do
                    progress = false
                    local order = {}
                    for k = 1, NSETS do if want[k] - alloc[k] > 0 then order[#order + 1] = k end end
                    table.sort(order, function(x, y) return (want[x] - alloc[x]) > (want[y] - alloc[y]) end)
                    for _, k in ipairs(order) do
                        if free <= 0 then break end
                        alloc[k] = alloc[k] + 1
                        free = free - 1
                        progress = true
                    end
                end
                for k = 1, NSETS do
                    if alloc[k] > 0 and state.running and not wk.abortReq then
                        local got = withdrawClass(rep, k, alloc[k])
                        withdrawn = withdrawn + got
                        movedThisPass = movedThisPass + got
                    end
                end
                clearCursor()
                rep = scanAll()
                if movedThisPass == 0 then break end
                local dn2, ww2 = plan(rep)
                if not (dn2 and (rep.bankFree > 0 or rep.sharedFree > 0)) and not (ww2 and rep.bagFree > reserve) then break end
            end

            -- Bags or bank full: swap kept pieces in the bags with outgoing pieces in the bank.
            if state.running and not wk.abortReq then
                local need, any = {}, false
                for k = 1, NSETS do
                    local cnt = rep.counts[k]
                    need[k] = math.max(0, out[k] - cnt.cm)
                    if need[k] > 0 then any = true end
                end
                if any then
                    local seen = {}
                    for _, e in ipairs(rep.carried) do      -- first out[k] carried pieces stay in bags
                        if not e.locked and (seen[e.k] or 0) < out[e.k] then
                            seen[e.k] = (seen[e.k] or 0) + 1
                            e.outgoing = true
                        end
                    end
                    local n = swapIn(rep, need, function(e) return not e.outgoing end)
                    if n > 0 then
                        swapped = n
                        clearCursor()
                        rep = scanAll()
                    end
                end
            end
            closeBank()
            clearCursor()
            rep = scanAll()
        end
    end
    if unequipNew(snap) > 0 then rep = scanAll() end   -- never report (or keep) armor as worn
    local inBags = 0
    for k = 1, NSETS do inBags = inBags + math.min(rep.counts[k].cm, out[k]) end
    local toGive = 0
    for k = 1, NSETS do toGive = toGive + out[k] end
    wlog('info', 'Staged: %d piece(s) to bank, %d to bags, %d swapped; %d of %d outgoing piece(s) now in bags, %d bag slot(s) free.',
        deposited, withdrawn, swapped, inBags, toGive, rep.bagFree)
    wkSend({ t = 'inv', rid = o.rid, rep = makeReport(rep), err = note })
end

local function jobMeet(o)
    wk.bankerId = o.bankerId or 0
    if (mq.TLO.Zone.ID() or 0) ~= o.zone then
        wkSend({ t = 'arrived', ok = false, err = 'not in the controller\'s zone' })
        return
    end
    msg('Moving to %s (id %d)...', o.bankerName or 'banker', wk.bankerId)
    local okNav, why = navTo(wk.bankerId, CFG.BANKER_STOP_RANGE)
    if okNav then
        wkSend({ t = 'arrived', ok = true })
    else
        wlog('error', 'Could not reach the banker: %s', why or '?')
        wkSend({ t = 'arrived', ok = false, err = why })
    end
end

local function tradeFail(kind, t, fmt, ...)
    local why = string.format(fmt, ...)
    wlog('error', 'Trade %s with %s failed: %s', t and t.tid or '?', t and t.partnerName or '?', why)
    clearCursor()
    wkSend({ t = kind, tid = t and t.tid, ok = false, err = why })
end

local function jobTrade(o)
    local partner = lower(o.partner)
    local t = { tid = o.tid, role = o.role, partner = partner, partnerName = o.partner,
                give = o.give or {}, recv = o.recv or {}, items = {}, phase = 'prep' }
    if not wk.members[partner] or partner == ME then
        return tradeFail('tprep', t, 'partner %s is not in my session', tostring(o.partner))
    end
    wk.trade = t
    cancelTradeWnd()
    clearCursor()
    local ps = partnerSpawn(t)
    if not ps then return tradeFail('tprep', t, '%s not found in zone', t.partnerName) end
    if (ps.Distance3D() or 9999) > CFG.TRADE_RANGE then
        return tradeFail('tprep', t, '%s is %.0f away (max %d)', t.partnerName, ps.Distance3D() or 9999, CFG.TRADE_RANGE)
    end

    local rep = scanAll()
    t.pre = totalsOf(rep)

    -- Withdraw what is missing from bags.
    local deficit, totalDeficit = {}, 0
    for _, e in ipairs(t.give) do
        local have = rep.counts[e.k].cm
        if have < e.n then
            deficit[e.k] = e.n - have
            totalDeficit = totalDeficit + (e.n - have)
        end
    end
    if totalDeficit > 0 then
        local opened, why = openBank(wk.bankerId)
        if not opened then return tradeFail('tprep', t, '%s', why or 'bank not available') end
        -- withdraw into free bag slots first; swap for the rest when the bags are full
        local free = rep.bagFree
        local swapNeed, anySwap = {}, false
        for k, n in pairs(deficit) do
            local w = math.min(n, math.max(0, free))
            local got = (w > 0) and withdrawClass(rep, k, w) or 0
            free = free - got
            if got < n then
                swapNeed[k] = n - got
                anySwap = true
            end
        end
        if anySwap then
            clearCursor()
            rep = scanAll()
            local giveN, seen = {}, {}
            for _, e in ipairs(t.give) do giveN[e.k] = (giveN[e.k] or 0) + e.n end
            for _, e in ipairs(rep.carried) do      -- pieces for this trade stay in the bags
                if not e.locked and (seen[e.k] or 0) < (giveN[e.k] or 0) then
                    seen[e.k] = (seen[e.k] or 0) + 1
                    e.outgoing = true
                end
            end
            local n = swapIn(rep, swapNeed, function(e) return not e.outgoing end)
            if n > 0 then wlog('info', 'Trade %s: swapped %d piece(s) between bags and bank.', t.tid, n) end
            for k, left in pairs(swapNeed) do
                if left > 0 then
                    closeBank()
                    clearCursor()
                    return tradeFail('tprep', t, 'could not bring %d %s into bags (bags full, nothing left to swap)',
                        left, ARMOR_SETS[k].class)
                end
            end
        end
        closeBank()
        clearCursor()
        rep = scanAll()
    end

    -- Choose the exact pieces to give (carried, movable).
    local used = {}
    for _, e in ipairs(t.give) do
        local left = e.n
        for i, c in ipairs(rep.carried) do
            if left <= 0 then break end
            if c.k == e.k and not c.locked and not used[i] then
                used[i] = true
                t.items[#t.items + 1] = c.name
                left = left - 1
            end
        end
        if left > 0 then return tradeFail('tprep', t, 'missing %d %s piece(s) in bags', left, ARMOR_SETS[e.k].class) end
    end

    local recvN = giveTotal(t.recv)
    if rep.bagFree + #t.items < recvN then
        return tradeFail('tprep', t, 'not enough bag space to receive %d (free %d + giving %d)', recvN, rep.bagFree, #t.items)
    end
    t.phase = 'prepped'
    wlog('info', 'Trade %s: ready with %d item(s) to give to %s.', t.tid, #t.items, t.partnerName)
    wkSend({ t = 'tprep', tid = t.tid, ok = true, items = t.items })
end

local function currentTrade(o)
    local t = wk.trade
    if not t or t.tid ~= o.tid then return nil end
    return t
end

local function findCarried(name)
    local rep = scanAll()
    for _, c in ipairs(rep.carried) do
        if lower(c.name) == lower(name) and not c.locked then return c end
    end
    return nil
end

-- Bag swap helpers. Every bag in the general inventory pack slots is traded whole, contents
-- included. A bag that is No Drop, or holds a No Drop item, cannot be traded and stays.
-- The bag in a pack slot: { slot, name, blocked = reason or nil, fp = fingerprint of bag + contents }.
local function packBagInfo(slot)
    local inv = mq.TLO.Me.Inventory(slot)
    if not inv() then return nil end
    local size = inv.Container() or 0
    if size <= 0 then return nil end
    local blocked
    if inv.NoDrop() == true then blocked = 'the bag itself is No Drop' end
    local ids = { tostring(inv.ID() or 0) }
    for i = 1, size do
        local it = inv.Item(i)
        if it() then
            ids[#ids + 1] = tostring(it.ID() or 0)
            if not blocked and it.NoDrop() == true then blocked = (it.Name() or '?') .. ' inside is No Drop' end
        else
            ids[#ids + 1] = '-'
        end
    end
    return { slot = slot, name = inv.Name(), blocked = blocked, fp = table.concat(ids, ',') }
end

local function emptyPackSlots()
    local first, last = packRange()
    local n = 0
    for slot = first, last do if not mq.TLO.Me.Inventory(slot)() then n = n + 1 end end
    return n
end

local function countPackBags()
    local first, last = packRange()
    local n = 0
    for slot = first, last do if packBagInfo(slot) then n = n + 1 end end
    return n
end

-- Put the item on the cursor into the trade window.
-- 1st try: click the targeted partner (opens the window / adds to the next free slot).
-- If the cursor still holds the item and the window is open, drop it on the first free
-- slot of my side directly. [UNVERIFIED: /itemnotify tradeN and TRDW_TradeSlotN names]
local function firstFreeTradeSlot()
    for i = 0, CFG.MAX_TRADE_ITEMS - 1 do
        local n = mq.TLO.InvSlot(CFG.TRADE_SLOT_BASE + i).Item.Name()
        if not n or n == '' or n == 'NULL' then return i end
    end
    return nil
end
local function placeCursorInTrade()
    -- Hard rule: armor is only ever handed to another player character, never to an NPC
    -- (guildmasters included). bulktrade never turns armor in.
    if mq.TLO.Target.Type() ~= 'PC' then return false, nil end
    mq.cmd('/click left target')
    if waitFor(CFG.PLACE_TRY_MS, cursorEmpty) then return true, 'click on target' end
    if tradeOpen() then
        local s = firstFreeTradeSlot()
        if s then
            mq.cmdf('/itemnotify trade%d leftmouseup', s + 1)
            if waitFor(CFG.PLACE_TRY_MS, cursorEmpty) then return true, 'itemnotify trade' .. (s + 1) end
            mq.cmdf('/notify %s TRDW_TradeSlot%d leftmouseup', CFG.TRADE_WND, s)
            if waitFor(CFG.PLACE_TRY_MS, cursorEmpty) then return true, 'notify TRDW_TradeSlot' .. s end
        end
    end
    return false, nil
end

local function jobGo(o)
    local t = currentTrade(o)
    if not t then return wkSend({ t = 'tplaced', tid = o.tid, ok = false, err = 'no such trade' }) end
    local ps = partnerSpawn(t)
    if not ps then return tradeFail('tplaced', t, '%s not found', t.partnerName) end
    local pid = ps.ID()
    if mq.TLO.Target.ID() ~= pid then
        ps.DoTarget()
        if not waitFor(CFG.STEP_TIMEOUT_MS, function() return mq.TLO.Target.ID() == pid end) then
            return tradeFail('tplaced', t, 'could not target %s', t.partnerName)
        end
    end
    if (mq.TLO.Target.Distance3D() or 9999) > CFG.TRADE_RANGE then
        return tradeFail('tplaced', t, '%s is out of trade range', t.partnerName)
    end
    t.phase = 'placing'
    if t.role == 'recv' then
        if not waitFor(CFG.TRADE_OPEN_TIMEOUT_MS, tradeOpen) then
            return tradeFail('tplaced', t, 'trade window never opened')
        end
    end
    wlog('info', 'Trade %s: placing %d item(s) for %s.', t.tid, #t.items, t.partnerName)
    for i, name in ipairs(t.items) do
        if wk.cancelReq or wk.abortReq then return tradeFail('tplaced', t, 'cancelled') end
        if mq.TLO.Target.ID() ~= pid then return tradeFail('tplaced', t, 'lost target on %s', t.partnerName) end
        local e
        if t.bags then
            -- a whole bag from its pack slot (picked up with its contents)
            local slot = t.slots[i]
            local b = packBagInfo(slot)
            if not b or lower(b.name) ~= lower(name) or b.blocked then
                return tradeFail('tplaced', t, '%s is no longer in pack%d', name, slot - 22)
            end
            e = { name = name, cmd = string.format('/itemnotify %d leftmouseup', slot) }
        else
            e = findCarried(name)
            if not e then return tradeFail('tplaced', t, '%s is no longer in bags', name) end
        end
        local okPick, why = pickUp(e)
        if not okPick then return tradeFail('tplaced', t, '%s', why) end
        local placed, how = placeCursorInTrade()
        if not placed then
            return tradeFail('tplaced', t, 'could not place %s (item %d/%d) in the trade window', name, i, #t.items)
        end
        if i == 1 and t.role == 'init' and not waitFor(CFG.TRADE_OPEN_TIMEOUT_MS, tradeOpen) then
            return tradeFail('tplaced', t, 'trade window did not open')
        end
        if not tradeOpen() then return tradeFail('tplaced', t, 'trade window closed after item %d', i) end
        wlog('info', 'Trade %s: placed %d/%d %s (%s).', t.tid, i, #t.items, name, how)
    end
    local bad, who = tradePartnerMismatch(t.partnerName)
    if bad then return tradeFail('tplaced', t, 'trade window is with %s', who) end
    t.phase = 'placed'
    wkSend({ t = 'tplaced', tid = t.tid, ok = true })
end

local function jobVerify(o)
    local t = currentTrade(o)
    if not t then return wkSend({ t = 'tverified', tid = o.tid, ok = false, err = 'no such trade' }) end
    if not tradeOpen() then return tradeFail('tverified', t, 'trade window is not open') end
    -- My side.
    local mine = readMyTradeSlots()
    if #mine > 0 or #t.items == 0 then
        if not sameList(mine, t.items) then
            return tradeFail('tverified', t, 'my trade slots hold %s, expected %s',
                table.concat(mine, ', '), table.concat(t.items, ', '))
        end
    else
        warn('Trade slots not readable; relying on per-item cursor checks for my side.')
    end
    -- Partner side, as the partner reported it (via the controller) vs. my order.
    if t.bags then
        local n = #(o.partnerItems or {})
        if n ~= t.recvN then
            return tradeFail('tverified', t, 'partner offers %d bag(s), order says %d', n, t.recvN)
        end
    else
        local got = {}
        for _, n in ipairs(o.partnerItems or {}) do
            local k = ITEM_TO_SET[lower(n)]
            if not k then return tradeFail('tverified', t, 'partner offers non-armor item %s', tostring(n)) end
            got[k] = (got[k] or 0) + 1
        end
        local want = {}
        for _, e in ipairs(t.recv) do want[e.k] = (want[e.k] or 0) + e.n end
        for k = 1, NSETS do
            if (got[k] or 0) ~= (want[k] or 0) then
                return tradeFail('tverified', t, 'partner offers %d %s, order says %d',
                    got[k] or 0, ARMOR_SETS[k].class, want[k] or 0)
            end
        end
    end
    local bad, who = tradePartnerMismatch(t.partnerName)
    if bad then return tradeFail('tverified', t, 'trade window is with %s', who) end
    t.phase = 'verified'
    wkSend({ t = 'tverified', tid = t.tid, ok = true })
end

local function jobPress(o)
    local t = currentTrade(o)
    if not t then return wkSend({ t = 'tdone', tid = o.tid, ok = false, err = 'no such trade' }) end
    local snap = wornSnapshot()      -- to take off anything the game equips from this trade
    local pauseMs = randomTradePauseMs()
    msg('  Pausing %.2f s before Trade...', pauseMs / 1000)
    waitFor(pauseMs, function() return not tradeOpen() end)
    if wk.cancelReq or wk.abortReq then return tradeFail('tdone', t, 'cancelled') end
    if not tradeOpen() then return tradeFail('tdone', t, 'trade window closed before Trade was pressed') end
    t.phase = 'pressing'
    mq.cmdf('/notify %s TRDW_Trade_Button leftmouseup', CFG.TRADE_WND)
    local closed = waitFor(CFG.TRADE_COMPLETE_TIMEOUT_MS, function() return not tradeOpen() end)
    if not closed then cancelTradeWnd() end
    sleepMs(500)
    clearCursor()
    unequipNew(snap)                 -- received armor is never worn (before counting the result)
    if t.bags then
        -- Done when every bag I gave has left its slot (the slot is empty or holds a different
        -- bag/contents) and the bag count is what the order says.
        local left, stayed = 0, 0
        for i, slot in ipairs(t.slots) do
            local b = packBagInfo(slot)
            if b and b.fp == t.fps[i] then stayed = stayed + 1 else left = left + 1 end
        end
        local bagsNow = countPackBags()
        local expBags = t.preBags - #t.slots + t.recvN
        local good = left == #t.slots and bagsNow == expBags and cursorEmpty()
        local detail
        if good then
            detail = string.format('gave %d bag(s), received %d', #t.slots, t.recvN)
            ok('Bag trade with %s complete: %s.', t.partnerName, detail)
            if wk.bs then
                local gone = {}
                for _, slot in ipairs(t.slots) do gone[slot] = true end
                local keep = {}
                for _, slot in ipairs(wk.bs.slots) do if not gone[slot] then keep[#keep + 1] = slot end end
                wk.bs.slots = keep
            end
        elseif stayed == #t.slots and bagsNow == t.preBags then
            detail = 'trade did not complete (nothing changed)'
            wlog('error', 'Bag trade with %s: %s.', t.partnerName, detail)
        else
            detail = string.format('after the trade: %d of %d bag(s) gone, %d bags in packs (expected %d)%s',
                left, #t.slots, bagsNow, expBags, cursorEmpty() and '' or ', item on cursor')
            wlog('error', 'Bag trade with %s: %s.', t.partnerName, detail)
        end
        wk.trade = nil
        wkSend({ t = 'tdone', tid = o.tid, ok = good, err = (not good) and detail or nil, detail = detail,
                 rep = makeReport(scanAll()) })
        return
    end
    local rep = scanAll()
    local post = totalsOf(rep)
    local exp = {}
    for k = 1, NSETS do exp[k] = t.pre[k] end
    for _, e in ipairs(t.give) do exp[e.k] = exp[e.k] - e.n end
    for _, e in ipairs(t.recv) do exp[e.k] = exp[e.k] + e.n end
    local good, unchanged = true, true
    for k = 1, NSETS do
        if post[k] ~= exp[k] then good = false end
        if post[k] ~= t.pre[k] then unchanged = false end
    end
    local detail
    if good then
        detail = string.format('gave %s, received %s', listText(t.give), listText(t.recv))
        ok('Trade with %s complete: %s.', t.partnerName, detail)
    elseif unchanged then
        detail = 'trade did not complete (nothing changed)'
        wlog('error', 'Trade with %s: %s.', t.partnerName, detail)
    else
        detail = 'inventory after trade does not match the order'
        wlog('error', 'Trade with %s: %s.', t.partnerName, detail)
    end
    wk.trade = nil
    wkSend({ t = 'tdone', tid = o.tid, ok = good, err = (not good) and detail or nil, detail = detail,
             rep = makeReport(rep) })
end

local function jobCancel(o)
    cancelTradeWnd()
    clearCursor()
    closeBank()
    if wk.trade and wk.trade.tid == o.tid then wk.trade = nil end
    wk.cancelReq = false
end

-- ---- bag swap (controller character <-> one mule) -------------------------
-- Controller character only: run to the mule.
local function jobBsNav(o)
    local function finish(okv, why)
        if not okv then wlog('error', 'Bag swap: could not reach %s: %s', tostring(o.partner), why or '?') end
        wkSend({ t = 'bsnavres', sw = o.sw, ok = okv, err = why })
    end
    if not wk.members[lower(o.partner or '')] then return finish(false, 'not in my session') end
    local s = mq.TLO.Spawn('pc =' .. tostring(o.partner))
    if (s.ID() or 0) == 0 then return finish(false, 'not found in this zone') end
    msg('Bag swap: running to %s...', o.partner)
    local okNav, why = navTo(s.ID(), CFG.BAGSWAP_STOP_RANGE)
    finish(okNav, why)
end

-- Report how many of my original bags are still to go out and how many pack slots are empty.
-- The first call records which pack slots hold my original (tradeable) bags; bags received
-- later land in the slots that were emptied and are never sent back.
local function jobBsPrep(o)
    local partner = lower(o.partner or '')
    if not wk.members[partner] or partner == ME then
        return wkSend({ t = 'bsinfo', sw = o.sw, ok = false, err = 'partner is not in my session' })
    end
    cancelTradeWnd()
    clearCursor()
    local first, last = packRange()
    if o.first or not wk.bs or wk.bs.sw ~= o.sw then
        wk.bs = { sw = o.sw, slots = {} }
        for slot = first, last do
            local b = packBagInfo(slot)
            if b then
                if b.blocked then
                    wlog('warn', 'Bag swap: keeping %s (pack%d): %s.', b.name or '?', slot - 22, b.blocked)
                else
                    wk.bs.slots[#wk.bs.slots + 1] = slot
                end
            end
        end
    end
    local keep = {}
    for _, slot in ipairs(wk.bs.slots) do
        local b = packBagInfo(slot)
        if b and not b.blocked then keep[#keep + 1] = slot end
    end
    wk.bs.slots = keep
    wkSend({ t = 'bsinfo', sw = o.sw, ok = true, left = #keep, empty = emptyPackSlots() })
end

-- Prepare one bag trade window: the first o.n of my remaining original bags.
local function jobBsTrade(o)
    local partner = lower(o.partner or '')
    local t = { tid = o.tid, role = o.role, partner = partner, partnerName = o.partner, bags = true,
                give = {}, recv = {}, items = {}, slots = {}, fps = {}, recvN = o.recvN or 0, phase = 'prep' }
    if not wk.members[partner] or partner == ME then
        return tradeFail('tprep', t, 'partner %s is not in my session', tostring(o.partner))
    end
    if not wk.bs or wk.bs.sw ~= o.sw then return tradeFail('tprep', t, 'no bag swap in progress') end
    wk.trade = t
    cancelTradeWnd()
    clearCursor()
    local ps = partnerSpawn(t)
    if not ps then return tradeFail('tprep', t, '%s not found in zone', t.partnerName) end
    if (ps.Distance3D() or 9999) > CFG.TRADE_RANGE then
        return tradeFail('tprep', t, '%s is %.0f away (max %d)', t.partnerName, ps.Distance3D() or 9999, CFG.TRADE_RANGE)
    end
    local n = o.n or 0
    if n > #wk.bs.slots or n > CFG.MAX_TRADE_ITEMS then
        return tradeFail('tprep', t, 'asked for %d bag(s), %d left', n, #wk.bs.slots)
    end
    for i = 1, n do
        local slot = wk.bs.slots[i]
        local b = packBagInfo(slot)
        if not b or b.blocked then return tradeFail('tprep', t, 'pack%d no longer holds a tradeable bag', slot - 22) end
        t.slots[i], t.items[i], t.fps[i] = slot, b.name, b.fp
    end
    if emptyPackSlots() + n < t.recvN then
        return tradeFail('tprep', t, 'no room to receive %d bag(s) (%d empty pack slot(s) + %d going out)',
            t.recvN, emptyPackSlots(), n)
    end
    t.preBags = countPackBags()
    t.phase = 'prepped'
    wlog('info', 'Trade %s: ready to give %d bag(s) to %s and receive %d.', t.tid, n, t.partnerName, t.recvN)
    wkSend({ t = 'tprep', tid = t.tid, ok = true, items = t.items })
end

-- ---- guildmaster run --------------------------------------------------------
local function zoneShort() return lower(mq.TLO.Zone.ShortName() or '') end

-- Leave a detour zone (The Bazaar) for the Plane of Knowledge with MQ2EasyFind's /travelto.
local function travelToHub()
    local from = zoneShort()
    if not CFG.GM_DETOUR_ZONES[from] then return true end
    if mq.TLO.Plugin('MQ2EasyFind').IsLoaded() ~= true then
        return false, 'in ' .. from .. ' and MQ2EasyFind (/travelto) is not loaded'
    end
    wlog('info', 'In %s - travelling to %s first.', from, CFG.GM_HUB_ZONE)
    local deadline = mq.gettime() + CFG.TRAVEL_TIMEOUT_MS
    local tries = 0
    while zoneShort() ~= CFG.GM_HUB_ZONE do
        if not state.running or wk.abortReq then return false, 'aborted' end
        if mq.gettime() > deadline then
            mq.cmd('/travelto stop')
            return false, string.format('did not reach %s within %d s', CFG.GM_HUB_ZONE, CFG.TRAVEL_TIMEOUT_MS / 1000)
        end
        tries = tries + 1
        if tries > 3 then
            mq.cmd('/travelto stop')
            return false, '/travelto ' .. CFG.GM_HUB_ZONE .. ' keeps stalling'
        end
        mq.cmd('/travelto ' .. CFG.GM_HUB_ZONE)
        local idleSince = nil
        waitFor(CFG.TRAVEL_TIMEOUT_MS, function()
            local z = zoneShort()
            if z == CFG.GM_HUB_ZONE then return true end
            if z ~= from then idleSince = nil return false end          -- zoning / passing through
            if navActive() then idleSince = nil return false end
            idleSince = idleSince or mq.gettime()
            return mq.gettime() - idleSince > CFG.TRAVEL_STALL_MS           -- stopped in the old zone: retry
        end)
    end
    -- Arrived: wait until the character and the zone are ready.
    waitFor(30000, function() return (mq.TLO.Me.ID() or 0) > 0 and mq.TLO.MacroQuest.GameState() == 'INGAME' end)
    sleepMs(CFG.ZONE_SETTLE_MS)
    waitFor(10000, function() return not navLoaded() or mq.TLO.Navigation.MeshLoaded() == true end)
    wlog('ok', 'Arrived in %s.', CFG.GM_HUB_ZONE)
    return true
end

-- Guildmasters of class k in this zone, nearest first (by nav path length when known).
local function gmCandidates(k)
    local cls = ARMOR_SETS[k].class
    local gmNames = GUILDMASTERS[cls] or {}
    local list, seen = {}, {}
    local function add(s)
        local id = s.ID() or 0
        if id > 0 and not seen[id] then
            seen[id] = true
            list[#list + 1] = { id = id, name = s.CleanName() or '?' }
        end
    end
    local function each(search, fn)
        local n = mq.TLO.SpawnCount(search)() or 0
        for i = 1, n do
            local s = mq.TLO.NearestSpawn(string.format('%d, %s', i, search))
            if (s.ID() or 0) > 0 then fn(s) end
        end
    end
    for _, gm in ipairs(gmNames) do
        each(string.format('npc "%s"', gm), function(s)
            if lower(s.CleanName()):find(lower(gm), 1, true) then add(s) end
        end)
    end
    if #gmNames == 0 then
        -- No names known: an NPC whose class is "<Class> Guildmaster" / "<Class> GM".
        local word = lower(cls:match('^(%S+)'))
        each('npc', function(s)
            local cn = lower(s.Class.Name())
            if cn:find(word, 1, true) and (cn:find('guild', 1, true) or cn:find('gm', 1, true)) then add(s) end
        end)
    end
    for _, g in ipairs(list) do
        local pl = navLoaded() and mq.TLO.Navigation.PathLength('id ' .. g.id)() or nil
        g.path = (pl and pl > 0) and pl or nil
        g.dist = mq.TLO.Spawn(g.id).Distance3D() or 9999
    end
    table.sort(list, function(a, b)
        local x = a.path or (1e9 + a.dist)
        local y = b.path or (1e9 + b.dist)
        return x < y
    end)
    return list
end

-- Class with the most pieces (bags + bank + shared bank). Ties: the one with more in the bags.
local function bestClass(rep)
    local best, bestN, bestC = nil, 0, -1
    for k = 1, NSETS do
        local c = rep.counts[k]
        local n = c.c + c.b + c.s
        if n > bestN or (n == bestN and n > 0 and c.c > bestC) then best, bestN, bestC = k, n, c.c end
    end
    return best, bestN
end

-- Arrived at a guildmaster: within CFG.GM_ARRIVE_RANGE, even when nav stopped short of
-- CFG.GM_STOP_RANGE. Used by the guildmaster run and by Refill.
local function reachedGm(id)
    local s = mq.TLO.Spawn(id)
    return (s.ID() or 0) > 0 and (s.Distance3D() or 9999) <= CFG.GM_ARRIVE_RANGE
end

local function jobGmRun(o)
    local function finish(okRun, k, gm, why)
        local cls = k and ARMOR_SETS[k].class or '-'
        if okRun then
            wlog('ok', 'At %s (%s guildmaster).', gm or '?', cls)
        else
            wlog('error', 'Guildmaster run (%s) failed: %s', cls, why or '?')
        end
        wkSend({ t = 'gmres', ok = okRun, class = cls, gm = gm, err = why })
    end

    local rep = scanAll()
    local k, total = bestClass(rep)
    if not k then return finish(false, nil, nil, 'no armor in bags or bank') end
    local cnt = rep.counts[k]
    wlog('info', 'Most pieces: %s %d (bags %d, bank %d, shared %d).', ARMOR_SETS[k].class, total,
        cnt.c, cnt.b, cnt.s)

    -- 1) The Bazaar -> Plane of Knowledge
    local okT, whyT = travelToHub()
    if not okT then return finish(false, k, nil, whyT) end

    -- 2) Nothing of that class in the bags: fill them from the bank first, then check again.
    rep = scanAll()
    if rep.counts[k].c == 0 then
        wlog('info', 'No %s armor in the bags - fetching it from the bank.', ARMOR_SETS[k].class)
        local opened, whyB = openBank(0)       -- 0: find the nearest banker in this zone
        if not opened then return finish(false, k, nil, 'bank: ' .. (whyB or '?')) end
        local avail = rep.counts[k].b + rep.counts[k].s
        if rep.bagFree < avail then
            -- make room: other classes' armor goes into the bank (the target class stays)
            local d = depositCarried(rep, function(e) return e.k == k end)
            if d > 0 then
                wlog('info', 'Deposited %d other armor piece(s) to make room.', d)
                rep = scanAll()
            end
        end
        local got = withdrawClass(rep, k, avail)
        closeBank()
        clearCursor()
        rep = scanAll()
        wlog('info', 'Withdrew %d %s piece(s); %d now in the bags.', got, ARMOR_SETS[k].class, rep.counts[k].c)
        if rep.counts[k].c == 0 then
            return finish(false, k, nil, 'still no ' .. ARMOR_SETS[k].class .. ' armor in the bags (no bag room?)')
        end
    end

    -- 3) Nearest guildmaster of that class; if its path does not work, the next one.
    local gms = gmCandidates(k)
    if #gms == 0 then
        return finish(false, k, nil, string.format('no %s guildmaster found in %s', ARMOR_SETS[k].class, zoneShort()))
    end
    local tried = {}
    for _, g in ipairs(gms) do
        if not state.running or wk.abortReq then return finish(false, k, nil, 'aborted') end
        wlog('info', 'Going to %s%s...', g.name, g.path and string.format(' (path %.0f)', g.path) or '')
        local okNav, whyN = navTo(g.id, CFG.GM_STOP_RANGE)
        if okNav or reachedGm(g.id) then
            -- Only go there: no target, no hand-in. Satellites never turn armor in.
            wk.lastGm = { k = k, id = g.id, name = g.name, zone = mq.TLO.Zone.ID() or 0 }   -- for Refill
            return finish(true, k, g.name)
        end
        wlog('warn', 'Cannot reach %s: %s - trying another %s guildmaster.', g.name, whyN or '?',
            ARMOR_SETS[k].class)
        tried[#tried + 1] = string.format('%s (%s)', g.name, whyN or '?')
    end
    return finish(false, k, nil, 'no reachable guildmaster: ' .. table.concat(tried, ', '))
end

-- ---- refill (a satellite at a guildmaster) ----------------------------------------------
-- Run to the nearest banker, fill the bags with the guildmaster's class of armor, and run back
-- to the same guildmaster. Only moves things between bags and bank: no hand-in, no target.

-- Fingerprint of a top-level item (bag + contents), to tell same-named bags apart.
local function itemFp(it)
    if not it() then return '' end
    local ids = { tostring(it.ID() or 0) }
    for i = 1, (it.Container() or 0) do ids[#ids + 1] = tostring(it.Item(i).ID() or '-') end
    return table.concat(ids, ',')
end

local function countClassIn(it, k)
    local n = 0
    for i = 1, (it.Container() or 0) do
        local x = it.Item(i)
        if x() and ITEM_TO_SET[lower(x.Name())] == k then n = n + 1 end
    end
    return n
end

-- Whole-bag swaps (bank window open): every bank bag holding class-k armor is swapped with the
-- pack bag (or empty pack slot) holding the fewest class-k pieces, while that brings more in.
local function refillBagSwaps(k)
    local first, last = packRange()
    local packs, banks = {}, {}
    for slot = first, last do
        local it = mq.TLO.Me.Inventory(slot)
        local cmd = string.format('/itemnotify %d leftmouseup', slot)
        if not it() then
            packs[#packs + 1] = { slot = slot, cmd = cmd, empty = true, kc = -1 }
        elseif (it.Container() or 0) > 0 then
            packs[#packs + 1] = { slot = slot, cmd = cmd, name = it.Name(), kc = countClassIn(it, k) }
        end
    end
    for slot = 1, bankSlotCount() do
        local it = mq.TLO.Me.Bank(slot)
        if it() and (it.Container() or 0) > 0 then
            local kc = countClassIn(it, k)
            if kc > 0 then
                banks[#banks + 1] = { slot = slot, name = it.Name(), kc = kc, fp = itemFp(it),
                                      cmd = string.format('/itemnotify bank%d leftmouseup', slot) }
            end
        end
    end
    table.sort(packs, function(a, b) return a.kc < b.kc end)
    table.sort(banks, function(a, b) return a.kc > b.kc end)
    local swapped = 0
    for i, b in ipairs(banks) do
        local p = packs[i]
        if not p or p.kc >= b.kc then break end
        if not state.running or wk.abortReq then break end
        if cursorHasItem() and not clearCursor() then break end
        -- 1) pack bag onto the cursor (nothing to pick up for an empty pack slot)
        if not p.empty then
            mq.cmd('/nomodkey ' .. p.cmd)
            if not waitFor(CFG.STEP_TIMEOUT_MS, cursorHasItem) then
                wlog('warn', 'Refill: could not pick up %s.', p.name)
                break
            end
            sleepMs(CFG.CURSOR_SETTLE_MS)
        end
        -- 2) click it onto the bank bag: the bank bag comes back on the cursor
        mq.cmd('/nomodkey ' .. b.cmd)
        local function took()
            return cursorHasItem() and itemFp(mq.TLO.Me.Bank(b.slot)) ~= b.fp
        end
        if not waitFor(CFG.STEP_TIMEOUT_MS, took) then
            if cursorHasItem() and not p.empty then               -- put the pack bag back
                mq.cmd('/nomodkey ' .. p.cmd)
                waitFor(CFG.STEP_TIMEOUT_MS, cursorEmpty)
            end
            clearCursor()
            wlog('warn', 'Refill: %s did not swap with %s in the bank.', p.name or 'empty slot', b.name)
            break
        end
        sleepMs(CFG.CURSOR_SETTLE_MS)
        -- 3) bank bag into the pack slot just emptied
        mq.cmd('/nomodkey ' .. p.cmd)
        if not waitFor(CFG.STEP_TIMEOUT_MS, cursorEmpty) then
            clearCursor()
            wlog('warn', 'Refill: %s did not go into pack%d.', b.name, p.slot - 22)
            break
        end
        swapped = swapped + 1
        wlog('info', 'Refill: bank bag %s (%d %s) <-> pack%d %s.', b.name, b.kc, ARMOR_SETS[k].class,
            p.slot - 22, p.empty and '(empty)' or p.name)
    end
    return swapped
end

local function jobRefill(o)
    local function finish(okRun, k, gm, why)
        local cls = k and ARMOR_SETS[k].class or '-'
        if okRun then wlog('ok', 'Refilled; back at %s (%s guildmaster).', gm or '?', cls)
        else wlog('error', 'Refill (%s) failed: %s', cls, why or '?') end
        wkSend({ t = 'gmres', ok = okRun, class = cls, gm = gm, err = why, refill = true })
    end

    -- Which guildmaster / class: the last guildmaster run, else the nearest guildmaster of the
    -- class held most (that is where this character is standing).
    local rep = scanAll()
    local zoneId = mq.TLO.Zone.ID() or 0
    local last = wk.lastGm
    if last and last.zone ~= zoneId then last = nil end
    local k = last and last.k or bestClass(rep)
    if not k then return finish(false, nil, nil, 'no armor in bags or bank') end
    local back = last
    if not back then
        local g = gmCandidates(k)[1]
        if g and g.dist <= 60 then back = { k = k, id = g.id, name = g.name, zone = zoneId } end
    end
    if (rep.counts[k].b + rep.counts[k].s) == 0 then
        return finish(false, k, nil, 'no ' .. ARMOR_SETS[k].class .. ' armor left in the bank')
    end
    local before = rep.counts[k].c

    -- 1) nearest banker
    local s = findBanker()
    if not s then return finish(false, k, nil, 'no banker in this zone') end
    wlog('info', 'Refill: going to %s for %s armor.', s.CleanName() or 'banker', ARMOR_SETS[k].class)
    local opened, whyB = openBank(s.ID())
    if not opened then return finish(false, k, nil, 'bank: ' .. (whyB or '?')) end

    -- 2) whole bags first, then single pieces
    local nb = refillBagSwaps(k)
    if nb > 0 then wlog('info', 'Refill: swapped %d bag(s) with the bank.', nb) end
    clearCursor()
    rep = scanAll()
    local avail = rep.counts[k].b + rep.counts[k].s
    if avail > 0 and rep.bagFree < avail then
        local d = depositCarried(rep, function(e) return e.k == k end)   -- other classes -> bank
        if d > 0 then wlog('info', 'Refill: deposited %d other armor piece(s).', d) end
        rep = scanAll()
    end
    local got = (avail > 0) and withdrawClass(rep, k, avail) or 0
    clearCursor()
    rep = scanAll()
    local left = rep.counts[k].b + rep.counts[k].s
    if left > 0 then
        local need = { [k] = left }
        local sw = swapIn(rep, need, function(e) return e.k ~= k end)  -- bank full: piece-for-piece
        if sw > 0 then wlog('info', 'Refill: swapped %d piece(s) with the bank.', sw) end
    end
    closeBank()
    clearCursor()
    rep = scanAll()
    wlog('info', 'Refill: %s in bags %d -> %d (withdrew %d piece(s)).', ARMOR_SETS[k].class, before,
        rep.counts[k].c, got)
    if rep.counts[k].c <= before then
        return finish(false, k, nil, 'could not bring more ' .. ARMOR_SETS[k].class .. ' armor into the bags')
    end

    -- 3) back to the same guildmaster. Arrived = within CFG.GM_ARRIVE_RANGE of it, even when nav
    --    stopped short of CFG.GM_STOP_RANGE; only then is it done - no second guildmaster.
    --    Another guildmaster of the class is tried only when the first one could not be reached.
    local tried = {}
    if back and (mq.TLO.Spawn(back.id).ID() or 0) > 0 then
        wlog('info', 'Refill: back to %s...', back.name)
        local okNav, whyN = navTo(back.id, CFG.GM_STOP_RANGE)
        if okNav or reachedGm(back.id) then return finish(true, k, back.name) end
        if not state.running or wk.abortReq then return finish(false, k, nil, 'aborted') end
        tried[#tried + 1] = string.format('%s (%s)', back.name, whyN or '?')
    end
    for _, g in ipairs(gmCandidates(k)) do
        if not state.running or wk.abortReq then return finish(false, k, nil, 'aborted') end
        if not back or g.id ~= back.id then
            local okNav, whyN = navTo(g.id, CFG.GM_STOP_RANGE)
            if okNav or reachedGm(g.id) then
                wk.lastGm = { k = k, id = g.id, name = g.name, zone = zoneId }
                return finish(true, k, g.name)
            end
            tried[#tried + 1] = string.format('%s (%s)', g.name, whyN or '?')
        end
    end
    return finish(false, k, nil, 'no reachable guildmaster: ' .. table.concat(tried, ', '))
end

local JOBS = { scan = jobScan, bank = jobBank, stage = jobStage, meet = jobMeet, trade = jobTrade, tgo = jobGo,
               tverify = jobVerify, tpress = jobPress, tcancel = jobCancel, gmrun = jobGmRun,
               bsnav = jobBsNav, bsprep = jobBsPrep, bstrade = jobBsTrade, refill = jobRefill }
-- Reply type the controller waits for after each trade job (used when a job errors out).
local JOB_REPLY = { trade = 'tprep', tgo = 'tplaced', tverify = 'tverified', tpress = 'tdone',
                    bstrade = 'tprep', bsnav = 'bsnavres', bsprep = 'bsinfo' }

local function workerStep()
    if wk.abortReq then
        wk.abortReq = false
        wkAbortCleanup()
        wk.cancelReq = false
        if wk.controller then
            msg('Aborted.')
            wkSend({ t = 'aborted' })
        end
        return
    end
    local o = table.remove(wk.orders, 1)
    if not o then return end
    if o.t ~= 'tcancel' then wk.cancelReq = false end
    local fn = JOBS[o.t]
    if not fn then return end
    wk.job = o.t
    local snap = wornSnapshot()
    local okRun, e = xpcall(function() fn(o) end, debug and debug.traceback or tostring)
    wk.job = nil
    -- Received armor is never worn: take off anything the game equipped during this job.
    local okG, eG = pcall(unequipNew, snap)
    if not okG then wlog('error', 'Worn-slot check failed: %s', tostring(eG)) end
    if not okRun then
        -- A script error must not kill the script silently: log it (file too), clean up,
        -- and tell the controller this step failed so it can cancel the trade and move on.
        wlog('error', 'Script error in job "%s": %s', tostring(o.t), tostring(e))
        pcall(cancelTradeWnd)
        pcall(clearCursor)
        pcall(closeBank)
        local kind = JOB_REPLY[o.t]
        if kind then wkSend({ t = kind, tid = o.tid, rid = o.rid, sw = o.sw, ok = false, err = 'script error (see log)' }) end
        if o.t == 'bsnav' and navActive() then mq.cmd('/nav stop') end
        if o.t == 'scan' or o.t == 'bank' or o.t == 'stage' then
            -- the controller is waiting for an inventory report: send a fresh scan so the round goes on
            local okR, rep = pcall(scanAll)
            if okR and rep then
                wkSend({ t = 'inv', rid = o.rid, rep = makeReport(rep), err = 'script error while ' .. o.t .. ' (see log)' })
            end
        end
        if o.t == 'trade' or o.t == 'tgo' or o.t == 'tverify' or o.t == 'tpress' or o.t == 'bstrade' then
            wk.trade = nil
        end
        if o.t == 'gmrun' or o.t == 'refill' then
            if navActive() then mq.cmd('/nav stop') end
            wkSend({ t = 'gmres', ok = false, err = 'script error (see log)', refill = o.t == 'refill' })
        end
    end
end

---------------------------------------------------------------------------
-- PLANNER (controller only; pure Lua over worker reports)
---------------------------------------------------------------------------
-- Target allocation: every class to owner (or dump mule if unassigned) as space allows, then
-- overflow mule, then it stays where it is. Locked pieces never move.
local function computePlan(M, invs, owner, dump, overflow)
    local P = { tot = {}, mov = {}, cm = {}, target = {}, residual = {}, surplus = {}, need = {},
                bagFree = {}, notes = {}, moves = 0, overflowed = {} }
    local cap = {}
    for _, m in ipairs(M) do
        local r = invs[m]
        P.tot[m], P.mov[m], P.cm[m], P.target[m], P.residual[m] = {}, {}, {}, {}, {}
        P.overflowed[m] = {}
        local held = 0
        for k = 1, NSETS do
            local x = r.counts[k]
            local t = (x.c or 0) + (x.b or 0) + (x.s or 0)
            P.tot[m][k] = t
            P.mov[m][k] = math.max(0, t - (x.lock or 0))
            P.cm[m][k] = x.cm or 0
            P.target[m][k] = t - P.mov[m][k]          -- locked pieces stay
            P.residual[m][k] = 0
            P.overflowed[m][k] = 0
            held = held + t
        end
        P.bagFree[m] = r.bagFree or 0
        cap[m] = held + (r.bagFree or 0) + (r.bankFree or 0) + (r.sharedFree or 0)
        for k = 1, NSETS do cap[m] = cap[m] - P.target[m][k] end
    end

    local order = {}
    for k = 1, NSETS do if owner[k] then order[#order + 1] = k end end
    for k = 1, NSETS do if not owner[k] then order[#order + 1] = k end end

    for _, k in ipairs(order) do
        local R = 0
        for _, m in ipairs(M) do R = R + P.mov[m][k] end
        local primary = owner[k] or dump
        if R > 0 and primary and cap[primary] then
            -- the primary never has to give away pieces of its own class
            local x = math.min(R, math.max(cap[primary], P.mov[primary][k], 0))
            P.target[primary][k] = P.target[primary][k] + x
            cap[primary] = cap[primary] - x
            R = R - x
        end
        if R > 0 and overflow and overflow ~= primary and cap[overflow] then
            local y = math.min(R, math.max(cap[overflow], P.mov[overflow][k], 0))
            if y > 0 then
                P.target[overflow][k] = P.target[overflow][k] + y
                P.overflowed[overflow][k] = y
                cap[overflow] = cap[overflow] - y
                R = R - y
                P.notes[#P.notes + 1] = string.format('%s: %s is out of space - %d piece(s) planned for overflow mule %s.',
                    ARMOR_SETS[k].class, primary and dn(primary) or 'nobody', y, dn(overflow))
            end
        end
        if R > 0 then
            -- no room anywhere: the rest stays with its current holders
            for _, m in ipairs(M) do
                if R <= 0 then break end
                if m ~= primary and m ~= overflow and P.mov[m][k] > 0 then
                    local s = math.min(R, P.mov[m][k])
                    P.target[m][k] = P.target[m][k] + s
                    P.residual[m][k] = P.residual[m][k] + s
                    cap[m] = cap[m] - s
                    R = R - s
                end
            end
            for _, m in ipairs(M) do
                if R <= 0 then break end
                if (m == primary or m == overflow) and P.mov[m][k] > 0 then
                    local s = math.min(R, P.mov[m][k])
                    P.target[m][k] = P.target[m][k] + s
                    R = R - s
                end
            end
        end
    end

    for _, m in ipairs(M) do
        P.surplus[m], P.need[m] = {}, {}
        for k = 1, NSETS do
            local diff = P.tot[m][k] - P.target[m][k]
            P.surplus[m][k] = math.max(0, math.min(P.mov[m][k], diff))
            P.need[m][k] = math.max(0, -diff)
            P.moves = P.moves + P.surplus[m][k]
        end
    end
    return P
end

-- Best trade between a and b (both directions), respecting bag space:
--   withdrawals (non-carried gives) <= bagFree;  received <= bagFree + carried gives.
local function pairPlan(P, a, b)
    -- Everything x holds that y should end up with, up to one window (8 items).
    -- Pieces already in x's bags (staged) are taken first, then pieces still in the bank.
    local function gives(x, y)
        local byK, total = {}, 0
        for pass = 1, 2 do
            for k = 1, NSETS do
                if total >= CFG.MAX_TRADE_ITEMS then break end
                local avail = math.min(P.surplus[x][k], P.need[y][k]) - (byK[k] or 0)
                if pass == 1 then avail = math.min(avail, P.cm[x][k] - (byK[k] or 0)) end
                local n = math.min(avail, CFG.MAX_TRADE_ITEMS - total)
                if n > 0 then
                    byK[k] = (byK[k] or 0) + n
                    total = total + n
                end
            end
        end
        local list = {}
        for k = 1, NSETS do
            if (byK[k] or 0) > 0 then list[#list + 1] = { k = k, n = byK[k] } end
        end
        return list
    end
    local function stats(list, x)
        local g, gc = 0, 0
        for _, e in ipairs(list) do
            g = g + e.n
            gc = gc + math.min(e.n, P.cm[x][e.k])
        end
        return g, gc
    end
    local function dropOne(list, x)
        if #list == 0 then return end
        local idx = #list
        for i = #list, 1, -1 do
            if list[i].n > P.cm[x][list[i].k] then idx = i break end   -- prefer a non-carried piece
        end
        list[idx].n = list[idx].n - 1
        if list[idx].n <= 0 then table.remove(list, idx) end
    end
    -- Pieces in x's bags that are not part of this window can be swapped into the bank to make
    -- room for withdrawals, so bank pieces can be traded even when the bags are full.
    local function cmTotal(x)
        local n = 0
        for k = 1, NSETS do n = n + P.cm[x][k] end
        return n
    end
    local ga, gb = gives(a, b), gives(b, a)
    local cmA, cmB = cmTotal(a), cmTotal(b)
    for _ = 1, 64 do
        local na, ca = stats(ga, a)
        local nb, cb = stats(gb, b)
        local fa, fb = P.bagFree[a], P.bagFree[b]
        if na - ca > fa + math.max(0, cmA - ca) then dropOne(ga, a)
        elseif nb - cb > fb + math.max(0, cmB - cb) then dropOne(gb, b)
        elseif na > fb + cb then dropOne(ga, a)
        elseif nb > fa + ca then dropOne(gb, b)
        else break end
    end
    local na, nb = giveTotal(ga), giveTotal(gb)
    if na + nb == 0 then return nil end
    if na == 0 then a, b, ga, gb = b, a, gb, ga end   -- the initiator always gives something
    -- Score = pieces moved. Small bonuses: pieces already in bags (no bank trip) and two-way
    -- windows, so the same number of pieces is moved in fewer trade windows.
    local _, ca2 = stats(ga, a)
    local _, cb2 = stats(gb, b)
    local twoWay = (na > 0 and nb > 0) and 0.5 or 0
    return { a = a, b = b, giveA = ga, giveB = gb, gain = na + nb + 0.01 * (ca2 + cb2) + twoWay }
end

local function pairKey(a, b) if a < b then return a .. '|' .. b end return b .. '|' .. a end

-- Max-weight matching by brute force (<= 7 participants): each character in at most one trade.
local function bestMatching(M, plans)
    local n = #M
    local best = { score = 0, pairs = {} }
    local used, cur = {}, {}
    local function rec(i, score)
        while i <= n and used[i] do i = i + 1 end
        if i > n then
            if score > best.score then
                best.score = score
                best.pairs = {}
                for x = 1, #cur do best.pairs[x] = cur[x] end
            end
            return
        end
        used[i] = true
        rec(i + 1, score)
        for j = i + 1, n do
            local p = plans[i] and plans[i][j]
            if not used[j] and p then
                used[j] = true
                cur[#cur + 1] = p
                rec(i + 1, score + p.gain)
                cur[#cur] = nil
                used[j] = false
            end
        end
        used[i] = false
    end
    rec(1, 0)
    return best
end

-- Fallback when nothing useful fits: park carried surplus of a blocked receiver on a mule.
local function parkingMove(P, M, parkedFrom, dump, overflow)
    for _, a in ipairs(M) do
        local incoming = 0
        for _, b in ipairs(M) do
            if b ~= a then
                for k = 1, NSETS do incoming = incoming + math.min(P.surplus[b][k], P.need[a][k]) end
            end
        end
        if incoming > 0 and P.bagFree[a] < math.min(incoming, CFG.MAX_TRADE_ITEMS) then
            for k = 1, NSETS do
                local n = math.min(P.surplus[a][k], P.cm[a][k])
                if n > 0 then
                    local bestP, bestScore = nil, -1
                    for _, p in ipairs(M) do
                        if p ~= a and P.bagFree[p] > 0 and not (parkedFrom[k] and parkedFrom[k][p]) then
                            local score = P.bagFree[p]
                            if p == overflow then score = score + 1000 elseif p == dump then score = score + 500 end
                            if score > bestScore then bestP, bestScore = p, score end
                        end
                    end
                    if bestP then
                        n = math.min(n, CFG.MAX_TRADE_ITEMS, P.bagFree[bestP])
                        return { a = a, b = bestP, giveA = { { k = k, n = n } }, giveB = {}, gain = n, park = true }
                    end
                end
            end
        end
    end
    return nil
end

---------------------------------------------------------------------------
-- TURN-IN state (functions below the controller). Controller character ONLY: it is started from
-- this character's own window and runs from the main loop. No actor message can start it, so a
-- mule / satellite can never be made to turn armor in.
---------------------------------------------------------------------------
local TI = {
    state     = 'idle',     -- idle | navigating | giving
    status    = 'Not scanned yet.',
    req       = nil,        -- UI request { kind = 'scan' | 'go', k }
    abort     = false,
    rows      = {},         -- { k, bags, bagsCL, bank, bankCL, gm (name in zone or nil) }
    selected  = nil,        -- class index chosen for the turn-in
    lastScan  = 0,
    shown     = false,      -- turn-in section open in the UI (periodic rescans only then)
    PER_GIVE  = 4,          -- NPC give window slots
    GIVE_RANGE = 20,        -- max distance to the guildmaster for handing in
    SCAN_MS   = 5000,       -- periodic rescan while the section is open
    CHEST_LEG = {
        breastplate = true, chestplate = true, jerkin = true, tunic = true, robe = true,
        greaves = true, leggings = true, pantaloons = true, kilt = true, trousers = true, pants = true,
    },
}

---------------------------------------------------------------------------
-- CONTROLLER
---------------------------------------------------------------------------
local ctl = {
    phase      = 'setup',   -- setup | joining | session | gathering | ready | running
    sid        = nil,
    members    = {},        -- lnames, session order
    info       = {},        -- lname -> { joined, inv, invRid, status, arrived, arriveErr }
    peers      = {},        -- lname -> { last, session }
    owner      = {},        -- class idx -> lname
    dump       = nil,
    overflow   = nil,
    banker     = nil,       -- { id, name, zone }
    joinDeadline = 0,
    readyWhy   = '',
    rid        = 0,
    round      = 0,
    sub        = nil,       -- bank_wait | trading | gap
    subDeadline = 0,
    gapUntil   = 0,
    trades     = {},
    parkRounds = 0,
    failRounds = 0,
    pairFails  = {},
    parkedFrom = {},
    preview    = nil,
    previewDirty = true,
    req        = nil,       -- UI request
    lastPeerRefresh = 0,
    finished   = false,
}

local function ctlSend(m, payload)
    payload.to = 'wk'
    payload.sid = ctl.sid
    sendTo(m, payload)
end
local function ctlSendAll(payload)
    for _, m in ipairs(ctl.members) do
        local p = {}
        for kk, v in pairs(payload) do p[kk] = v end
        ctlSend(m, p)
    end
end
local function isMember(m) return ctl.info[m] ~= nil end

local function allInvs()
    local invs = {}
    for _, m in ipairs(ctl.members) do
        local inf = ctl.info[m]
        if not inf.inv then return nil end
        invs[m] = inf.inv
    end
    return invs
end

local function configError()
    local n = #ctl.members
    if n < 2 then return 'need at least 2 participants' end
    if not ctl.dump or not isMember(ctl.dump) then return 'choose a Dump mule' end
    if not ctl.overflow or not isMember(ctl.overflow) then return 'choose an Overflow mule' end
    return nil
end

local function updatePreview()
    ctl.previewDirty = false
    local invs = allInvs()
    if not invs or configError() then ctl.preview = nil return end
    local P = computePlan(ctl.members, invs, ctl.owner, ctl.dump, ctl.overflow)
    ctl.preview = { moves = P.moves, notes = P.notes }
end

local function summaryText()
    local p = ctl.preview
    return string.format('%d participants, %s planned piece move(s)', #ctl.members, p and tostring(p.moves) or '?')
end

local function printFinalSummary(reason)
    msg('==== bulktrade summary (%s) ====', reason)
    local invs = allInvs()
    if not invs then err('Missing inventory reports - no summary.') return end
    for _, m in ipairs(ctl.members) do
        local parts = {}
        for k = 1, NSETS do
            local c = invs[m].counts[k]
            local t = c.c + c.b + c.s
            if t > 0 then parts[#parts + 1] = string.format('%s %d', ARMOR_SETS[k].class, t) end
        end
        msg('%s holds: %s', dn(m), #parts > 0 and table.concat(parts, ', ') or 'no armor')
    end
    local P = computePlan(ctl.members, invs, ctl.owner, ctl.dump, ctl.overflow)
    local any = false
    for _, m in ipairs(ctl.members) do
        for k = 1, NSETS do
            local primary = ctl.owner[k] or ctl.dump
            if m ~= primary and P.tot[m][k] > 0 then
                local locked = P.tot[m][k] - P.mov[m][k]
                local cls = ARMOR_SETS[k].class
                if locked > 0 then
                    any = true
                    warn('  %d %s on %s: locked (No Drop or inside a shared-bank bag).', locked, cls, dn(m))
                end
                if P.overflowed[m][k] > 0 then
                    any = true
                    warn('  %d %s on %s: overflow (%s is out of space).', P.overflowed[m][k], cls, dn(m), dn(primary))
                end
                if P.residual[m][k] > 0 then
                    any = true
                    warn('  %d %s on %s: no space on %s or the overflow mule.', P.residual[m][k], cls, dn(m), dn(primary))
                end
                if P.surplus[m][k] > 0 then
                    any = true
                    warn('  %d %s on %s: still misplaced - no feasible trade (bag space or repeated failures).',
                        P.surplus[m][k], cls, dn(m))
                end
            end
        end
    end
    if not any then ok('Every piece is with its assigned owner / dump mule.') end
end

local function finishRun(reason)
    for _, t in pairs(ctl.trades) do
        if not t.closed then
            t.closed = true
            ctlSend(t.a, { t = 'tcancel', tid = t.tid })
            ctlSend(t.b, { t = 'tcancel', tid = t.tid })
        end
    end
    ctl.sub = nil
    ctl.phase = 'gathering'
    ctl.finished = true
    printFinalSummary(reason)
    ctl.previewDirty = true
end

local function startRound()
    ctl.round = ctl.round + 1
    if ctl.round > CFG.MAX_ROUNDS then return finishRun('round limit reached') end
    ctl.rid = ctl.rid + 1
    ctl.trades = {}
    msg('-- Round %d: scanning --', ctl.round)
    ctlSendAll({ t = 'scan', rid = ctl.rid })
    ctl.sub = 'scan_wait'
    ctl.subDeadline = mq.gettime() + CFG.ROUND_BANK_TIMEOUT_MS
end

-- After the scan: tell every character which armor it still has to give away, so it can move
-- those pieces into its bags and bank everything it keeps, before any trade window opens.
local function stageAll()
    local invs = allInvs()
    if not invs then return finishRun('missing inventory reports') end
    local P = computePlan(ctl.members, invs, ctl.owner, ctl.dump, ctl.overflow)
    if P.moves == 0 then return finishRun('nothing left to move') end
    ctl.rid = ctl.rid + 1
    msg('-- Round %d: staging (outgoing armor to bags, kept armor to bank) --', ctl.round)
    for _, m in ipairs(ctl.members) do
        local out, give, need = {}, 0, 0
        for k = 1, NSETS do
            if P.surplus[m][k] > 0 then out[#out + 1] = { k = k, n = P.surplus[m][k] } end
            give = give + P.surplus[m][k]
            need = need + P.need[m][k]
        end
        -- Free bag slots are only needed for what arrives beyond what goes out in the same window.
        local reserve = math.min(CFG.MAX_TRADE_ITEMS, math.max(0, need - give))
        ctlSend(m, { t = 'stage', rid = ctl.rid, out = out, reserve = reserve })
    end
    ctl.sub = 'bank_wait'
    ctl.subDeadline = mq.gettime() + CFG.ROUND_BANK_TIMEOUT_MS
end

local function dispatchTrades(chosen)
    local now = mq.gettime()
    for i, p in ipairs(chosen) do
        local tid = string.format('%d.%d', ctl.round, i)
        local t = { tid = tid, a = p.a, b = p.b, giveA = p.giveA, giveB = p.giveB, park = p.park,
                    state = 'prep', prep = {}, verified = {}, done = {},
                    deadline = now + CFG.TRADE_TOTAL_TIMEOUT_MS }
        ctl.trades[tid] = t
        msg('Trade %s: %s gives %s  <->  %s gives %s%s', tid, dn(p.a), listText(p.giveA), dn(p.b),
            listText(p.giveB), p.park and ' (parking)' or '')
        ctlSend(p.a, { t = 'trade', tid = tid, role = 'init', partner = dn(p.b), give = p.giveA, recv = p.giveB })
        ctlSend(p.b, { t = 'trade', tid = tid, role = 'recv', partner = dn(p.a), give = p.giveB, recv = p.giveA })
    end
end

local function planAndDispatch()
    local invs = allInvs()
    if not invs then return finishRun('missing inventory reports') end
    local M = ctl.members
    local P = computePlan(M, invs, ctl.owner, ctl.dump, ctl.overflow)
    ctl.preview = { moves = P.moves, notes = P.notes }
    if ctl.round == 1 then for _, n in ipairs(P.notes) do warn('%s', n) end end
    if P.moves == 0 then return finishRun('nothing left to move') end
    local plans = {}
    for i = 1, #M do
        plans[i] = {}
        for j = i + 1, #M do
            if (ctl.pairFails[pairKey(M[i], M[j])] or 0) < CFG.PAIR_FAIL_LIMIT then
                plans[i][j] = pairPlan(P, M[i], M[j])
            end
        end
    end
    local best = bestMatching(M, plans)
    local chosen = best.pairs
    if best.score == 0 then
        if ctl.parkRounds >= CFG.MAX_PARK_ROUNDS then return finishRun('no useful trade remains (parking limit)') end
        local pk = parkingMove(P, M, ctl.parkedFrom, ctl.dump, ctl.overflow)
        if not pk then return finishRun('no useful trade remains') end
        ctl.parkRounds = ctl.parkRounds + 1
        local k = pk.giveA[1].k
        ctl.parkedFrom[k] = ctl.parkedFrom[k] or {}
        ctl.parkedFrom[k][pk.a] = true
        msg('No direct trade fits; parking %d %s from %s on %s.', pk.gain, ARMOR_SETS[k].class, dn(pk.a), dn(pk.b))
        chosen = { pk }
    end
    msg('Round %d: %d trade(s), %d piece(s) still misplaced.', ctl.round, #chosen, P.moves)
    dispatchTrades(chosen)
    ctl.sub = 'trading'
end

local function failTrade(t, why)
    if t.closed then return end
    t.closed, t.ok = true, false
    t.state = 'failed'
    err('Trade %s (%s <-> %s) failed: %s', t.tid, dn(t.a), dn(t.b), why)
    ctlSend(t.a, { t = 'tcancel', tid = t.tid })
    ctlSend(t.b, { t = 'tcancel', tid = t.tid })
    local key = pairKey(t.a, t.b)
    ctl.pairFails[key] = (ctl.pairFails[key] or 0) + 1
end

local function onTradeMsg(from, c)
    local t = ctl.trades[c.tid or '']
    if not t or t.closed or (from ~= t.a and from ~= t.b) then return end
    local other = (from == t.a) and t.b or t.a
    if c.rep then ctl.info[from].inv = c.rep end
    if c.ok == false then return failTrade(t, string.format('%s: %s', dn(from), c.err or c.t)) end
    if c.t == 'tprep' and t.state == 'prep' then
        t.prep[from] = c.items or {}
        if t.prep[t.a] and t.prep[t.b] then
            t.state = 'place_a'
            ctlSend(t.a, { t = 'tgo', tid = t.tid })
        end
    elseif c.t == 'tplaced' then
        if from == t.a and t.state == 'place_a' then
            t.state = 'place_b'
            ctlSend(t.b, { t = 'tgo', tid = t.tid })
        elseif from == t.b and t.state == 'place_b' then
            t.state = 'verify'
            ctlSend(t.a, { t = 'tverify', tid = t.tid, partnerItems = t.prep[t.b] })
            ctlSend(t.b, { t = 'tverify', tid = t.tid, partnerItems = t.prep[t.a] })
        end
    elseif c.t == 'tverified' and t.state == 'verify' then
        t.verified[from] = true
        if t.verified[other] then
            t.state = 'press'
            ctlSend(t.a, { t = 'tpress', tid = t.tid })
            ctlSend(t.b, { t = 'tpress', tid = t.tid })
        end
    elseif c.t == 'tdone' and t.state == 'press' then
        t.done[from] = true
        if t.done[other] then
            t.closed, t.ok = true, true
            t.state = 'done'
            ok('Trade %s done: %s <-> %s.', t.tid, dn(t.a), dn(t.b))
        end
    end
end

-- ---- bag swap: controller character runs to one mule, then they trade all bags --------
-- ctl.bs = { m, sw, state = nav | prep | trade, round, info = {}, tid, deadline }
-- ctl.bsLast = { m, ok, text } for the UI after it ends.
local bagSwapSeq = 0

local function finishBagSwap(okv, text)
    local bs = ctl.bs
    if not bs then return end
    if okv then ok('Bag swap with %s: %s', dn(bs.m), text) else err('Bag swap with %s: %s', dn(bs.m), text) end
    ctl.bsLast = { m = bs.m, ok = okv, text = text }
    ctl.bs = nil
    ctl.previewDirty = true
end

local function abortBagSwap(why)
    local bs = ctl.bs
    if not bs then return end
    local t = bs.tid and ctl.trades[bs.tid]
    if t and not t.closed then failTrade(t, why) end
    ctlSend(ME, { t = 'abort' })
    ctlSend(bs.m, { t = 'abort' })
    finishBagSwap(false, why)
end

local function bagSwapPrep()
    local bs = ctl.bs
    bs.round = bs.round + 1
    if bs.round > CFG.BAGSWAP_MAX_ROUNDS then return finishBagSwap(false, 'stopped after ' .. CFG.BAGSWAP_MAX_ROUNDS .. ' trade windows') end
    bs.state, bs.info = 'prep', {}
    bs.deadline = mq.gettime() + 30000
    ctlSend(ME, { t = 'bsprep', sw = bs.sw, partner = dn(bs.m), first = bs.round == 1 })
    ctlSend(bs.m, { t = 'bsprep', sw = bs.sw, partner = MY_NAME, first = bs.round == 1 })
end

-- Both sides reported bags left + empty pack slots: plan the next window (up to 8 each way;
-- nobody receives more bags than it has empty pack slots after giving its own).
local function bagSwapPlan()
    local bs = ctl.bs
    local A, B = bs.info[ME], bs.info[bs.m]
    local gA, gB = math.min(CFG.MAX_TRADE_ITEMS, A.left), math.min(CFG.MAX_TRADE_ITEMS, B.left)
    if gB > A.empty + gA then gB = A.empty + gA end
    if gA > B.empty + gB then gA = B.empty + gB end
    if gB > A.empty + gA then gB = A.empty + gA end
    if gA == 0 and gB == 0 then
        if A.left == 0 and B.left == 0 then
            return finishBagSwap(true, string.format('all bags swapped (%d trade window(s)).', bs.round - 1))
        end
        return finishBagSwap(false, string.format('no room left: %s still has %d bag(s), %s has %d (no empty pack slots).',
            MY_NAME, A.left, dn(bs.m), B.left))
    end
    local tid = string.format('bs%d.%d', bs.sw, bs.round)
    local a, b, giveA, giveB = ME, bs.m, gA, gB
    if gA == 0 then a, b, giveA, giveB = bs.m, ME, gB, gA end      -- the opener must give something
    ctl.trades[tid] = { tid = tid, a = a, b = b, giveA = {}, giveB = {}, bags = true,
                        state = 'prep', prep = {}, verified = {}, done = {},
                        deadline = mq.gettime() + CFG.TRADE_TOTAL_TIMEOUT_MS }
    bs.tid, bs.state = tid, 'trade'
    msg('Bag trade %s: %s gives %d bag(s)  <->  %s gives %d bag(s)', tid, dn(a), giveA, dn(b), giveB)
    ctlSend(a, { t = 'bstrade', sw = bs.sw, tid = tid, role = 'init', partner = dn(b), n = giveA, recvN = giveB })
    ctlSend(b, { t = 'bstrade', sw = bs.sw, tid = tid, role = 'recv', partner = dn(a), n = giveB, recvN = giveA })
end

local function bagSwapTick(now)
    local bs = ctl.bs
    if not bs then return end
    if bs.state == 'trade' then
        local t = ctl.trades[bs.tid]
        if not t then return abortBagSwap('lost track of the trade') end
        if not t.closed and now > t.deadline then failTrade(t, 'timeout in state ' .. t.state) end
        if t.closed then
            ctl.trades[bs.tid] = nil
            if t.ok then bagSwapPrep() else finishBagSwap(false, 'trade ' .. t.tid .. ' failed (see log)') end
        end
    elseif now > bs.deadline then
        abortBagSwap('timed out (' .. bs.state .. ')')
    end
end

local function bagSwapMsg(from, c)
    local bs = ctl.bs
    if not bs or c.sw ~= bs.sw then return end
    if c.t == 'bsnavres' and bs.state == 'nav' and from == ME then
        if not c.ok then return finishBagSwap(false, 'could not reach ' .. dn(bs.m) .. ': ' .. (c.err or '?')) end
        msg('Reached %s - swapping bags.', dn(bs.m))
        bagSwapPrep()
    elseif c.t == 'bsinfo' and bs.state == 'prep' and (from == ME or from == bs.m) then
        if not c.ok then return abortBagSwap(dn(from) .. ': ' .. (c.err or '?')) end
        bs.info[from] = { left = c.left or 0, empty = c.empty or 0 }
        if bs.info[ME] and bs.info[bs.m] then bagSwapPlan() end
    end
end

function ctl.onMessage(from, c)
    local t = c.t
    if t == 'hello' then
        ctl.peers[from] = { last = mq.gettime(), session = c.session or '' }
        return
    end
    if c.sid ~= ctl.sid or not isMember(from) then return end
    local inf = ctl.info[from]
    if t == 'joined' then
        inf.joined = true
    elseif t == 'refused' then
        err('%s refused to join: %s', dn(from), c.reason or '?')
        inf.refused = c.reason or 'refused'
    elseif t == 'status' then
        inf.status = { x = c.x, y = c.y, z = c.z, zone = c.zone, bdist = c.bdist, job = c.job, t = mq.gettime() }
    elseif t == 'inv' then
        inf.inv, inf.invRid = c.rep, c.rid
        if c.err then warn('%s: %s', dn(from), c.err) end
        ctl.previewDirty = true
    elseif t == 'arrived' then
        inf.arrived, inf.arriveErr = c.ok == true, c.err
        if c.ok then msg('%s arrived at the banker.', dn(from)) else err('%s could not arrive: %s', dn(from), c.err or '?') end
    elseif t == 'log' then
        local text = string.format('[%s] %s', dn(from), tostring(c.text))
        if c.kind == 'error' then err('%s', text) elseif c.kind == 'warn' then warn('%s', text) else msg('%s', text) end
    elseif t == 'aborted' then
        msg('%s aborted its job.', dn(from))
    elseif t == 'gmres' then
        inf.gm = { ok = c.ok == true, class = c.class, gm = c.gm, err = c.err, refill = c.refill }
        local what = c.refill and 'refill' or 'guildmaster run'
        if c.ok then
            ok('%s is at %s (%s armor)%s.', dn(from), c.gm or '?', c.class or '?', c.refill and ', refilled' or '')
        else
            err('%s %s failed (%s): %s', dn(from), what, c.class or '?', c.err or '?')
        end
    elseif t == 'tprep' or t == 'tplaced' or t == 'tverified' or t == 'tdone' then
        if ctl.phase == 'running' or ctl.bs then onTradeMsg(from, c) end
    elseif t == 'bsnavres' or t == 'bsinfo' then
        bagSwapMsg(from, c)
    end
end

local function checkGathered()
    if not ctl.banker then return false, 'no meeting point' end
    local now = mq.gettime()
    for _, m in ipairs(ctl.members) do
        local inf = ctl.info[m]
        if inf.arrived == nil then return false, dn(m) .. ' is still moving' end
        if inf.arrived == false then return false, dn(m) .. ' could not arrive: ' .. (inf.arriveErr or '?') end
        local st = inf.status
        if not st or now - st.t > CFG.STATUS_STALE_MS then return false, 'no recent position from ' .. dn(m) end
        if st.zone ~= ctl.banker.zone then return false, dn(m) .. ' is in another zone' end
        if (st.bdist or 9999) > CFG.BANK_RANGE then
            return false, string.format('%s is %.0f from the banker (max %d)', dn(m), st.bdist or 9999, CFG.BANK_RANGE)
        end
    end
    for i = 1, #ctl.members do
        for j = i + 1, #ctl.members do
            local a, b = ctl.info[ctl.members[i]].status, ctl.info[ctl.members[j]].status
            local d = dist3(a, b)
            if d > CFG.PAIR_RANGE then
                return false, string.format('%s and %s are %.0f apart (max %d)', dn(ctl.members[i]),
                    dn(ctl.members[j]), d, CFG.PAIR_RANGE)
            end
        end
    end
    return true, 'everyone is at the banker'
end

local function abortRun(why)
    warn('ABORT: %s', why)
    for _, t in pairs(ctl.trades) do t.closed = true end
    ctl.trades = {}
    ctl.sub = nil
    ctlSendAll({ t = 'abort' })
    ctl.phase = ctl.banker and 'gathering' or (#ctl.members > 0 and 'session' or 'setup')
end

local function disband()
    if #ctl.members > 0 then ctlSendAll({ t = 'leave' }) end
    ctl.members, ctl.info, ctl.sid, ctl.banker = {}, {}, nil, nil
    ctl.phase = 'setup'
    ctl.preview = nil
end

-- UI-facing peer rows (refreshed here, read by the UI).
local ui = { open = true, show = true, sel = {}, launch = {}, autoSel = {}, rows = {} }

local function refreshPeerRows()
    local now = mq.gettime()
    local rows, seen = {}, {}
    rows[1] = { l = ME, name = MY_NAME, status = 'me (primary)', running = true, selectable = true }
    seen[ME] = true
    for l, p in pairs(ctl.peers) do
        if now - p.last <= CFG.PEER_STALE_MS and not seen[l] then
            seen[l] = true
            local busy = p.session ~= '' and lower(p.session) ~= ME
            -- A worker still in another controller's session (often an old one that was never
            -- disbanded) can be picked: forming the session takes it over.
            rows[#rows + 1] = { l = l, name = dn(l), running = true, selectable = true, busy = busy,
                                status = busy and ('in session of ' .. p.session .. ' - tick to take it over') or
                                         (p.session ~= '' and 'in my session' or 'worker ready') }
            if ui.autoSel[l] then            -- just started with the Start worker button: tick it
                ui.sel[l] = true
                ui.autoSel[l] = nil
            end
        end
    end
    if dannetLoaded() then
        local list = mq.TLO.DanNet.Peers() or ''
        for field in string.gmatch(list, '[^|]+') do
            local l = (field:match('([^_]+)$') or field):lower()
            if not seen[l] then
                seen[l] = true
                rows[#rows + 1] = { l = l, name = titleCase(l), peer = field, running = false,
                                    selectable = false, status = 'not running bulktrade' }
            end
        end
    end
    table.sort(rows, function(x, y)
        if x.l == y.l then return false end
        if x.l == ME then return true end
        if y.l == ME then return false end
        return x.l < y.l
    end)
    ui.rows = rows
end

local function handleRequest(r)
    local k = r.kind
    if ctl.bs and (k == 'start' or k == 'gather' or k == 'gmsend') then
        return err('Wait for the bag swap with %s to finish (or cancel it).', dn(ctl.bs.m))
    end
    if TI.state ~= 'idle' and (k == 'start' or k == 'gather' or k == 'bagswap') then
        return err('Wait for this character\'s turn-in to finish (or abort it).')
    end
    if k == 'form' then
        if ctl.phase ~= 'setup' then return end
        local list = {}
        for _, row in ipairs(ui.rows) do
            if ui.sel[row.l] and row.running and row.selectable then list[#list + 1] = row.l end
        end
        if #list < 2 or #list > CFG.MAX_PARTICIPANTS then
            return err('Select 2-%d participants (selected %d).', CFG.MAX_PARTICIPANTS, #list)
        end
        ctl.sid = string.format('%s-%d', ME, mq.gettime())
        ctl.members, ctl.info = list, {}
        local display = {}
        for _, m in ipairs(list) do
            ctl.info[m] = { joined = false }
            display[#display + 1] = dn(m)
        end
        for _, m in ipairs(list) do
            ctlSend(m, { t = 'join', controller = MY_NAME, members = display, force = true })
        end
        ctl.phase = 'joining'
        ctl.joinDeadline = mq.gettime() + CFG.JOIN_TIMEOUT_MS
        msg('Inviting %s to the session...', table.concat(display, ', '))
    elseif k == 'disband' then
        if ctl.phase == 'running' then abortRun('session disbanded') end
        abortBagSwap('session disbanded')
        disband()
        msg('Session disbanded.')
    elseif k == 'scan' then
        if ctl.phase == 'running' or #ctl.members == 0 then return end
        ctl.rid = ctl.rid + 1
        ctlSendAll({ t = 'scan', rid = ctl.rid })
    elseif k == 'gather' then
        if ctl.phase ~= 'session' and ctl.phase ~= 'gathering' and ctl.phase ~= 'ready' then return end
        local s = findBanker()
        if not s then return err('No banker found in this zone (spawn search "npc banker").') end
        ctl.banker = { id = s.ID(), name = s.CleanName() or 'banker', zone = mq.TLO.Zone.ID() or 0 }
        for _, m in ipairs(ctl.members) do ctl.info[m].arrived = nil end
        ctl.finished = false
        msg('Meeting point: %s (id %d, %.0f away).', ctl.banker.name, ctl.banker.id, s.Distance3D() or 0)
        ctlSendAll({ t = 'meet', bankerId = ctl.banker.id, bankerName = ctl.banker.name, zone = ctl.banker.zone })
        ctl.phase = 'gathering'
    elseif k == 'start' then
        if ctl.phase ~= 'ready' then return err('Not everyone is at the banker yet.') end
        local why = configError()
        if why then return err('Cannot start: %s.', why) end
        local okG, reason = checkGathered()
        if not okG then return err('Cannot start: %s.', reason) end
        ok('Starting: %s.', summaryText())
        ctl.phase = 'running'
        ctl.round, ctl.parkRounds, ctl.failRounds = 0, 0, 0
        ctl.pairFails, ctl.parkedFrom = {}, {}
        ctl.finished = false
        startRound()
    elseif k == 'gmsend' then
        if ctl.phase ~= 'session' and ctl.phase ~= 'gathering' and ctl.phase ~= 'ready' then
            return err('Form a session first (and not while trading).')
        end
        local sent = {}
        for _, m in ipairs(ctl.members) do
            if m ~= ME then
                ctl.info[m].gm = { pending = true }
                ctlSend(m, { t = 'gmrun' })
                sent[#sent + 1] = dn(m)
            end
        end
        if #sent == 0 then return err('No satellite characters in the session.') end
        msg('Sending to their guildmasters: %s.', table.concat(sent, ', '))
    elseif k == 'bagswap' then
        local m = r.m
        if ctl.phase ~= 'session' and ctl.phase ~= 'gathering' and ctl.phase ~= 'ready' then
            return err('Bag swap: form a session first (and not while trading).')
        end
        if ctl.bs then return err('Bag swap with %s is still in progress.', dn(ctl.bs.m)) end
        if not isMember(ME) then return err('Bag swap: tick %s into the session too (it does the running).', MY_NAME) end
        if not m or m == ME or not isMember(m) or not ctl.info[m].joined then
            return err('Bag swap: %s is not in the session.', dn(m or '?'))
        end
        local st = ctl.info[m].status
        if st and st.zone and st.zone ~= (mq.TLO.Zone.ID() or 0) then
            return err('Bag swap: %s is in another zone.', dn(m))
        end
        bagSwapSeq = bagSwapSeq + 1
        ctl.bs = { m = m, sw = bagSwapSeq, state = 'nav', round = 0, info = {},
                   deadline = mq.gettime() + CFG.BAGSWAP_NAV_TIMEOUT_MS }
        ctl.bsLast = nil
        msg('Bag swap: %s runs to %s, then they trade all their bags.', MY_NAME, dn(m))
        ctlSend(ME, { t = 'bsnav', sw = ctl.bs.sw, partner = dn(m) })
    elseif k == 'refill' then
        local m = r.m
        if ctl.phase ~= 'session' and ctl.phase ~= 'gathering' and ctl.phase ~= 'ready' then
            return err('Refill: form a session first (and not while trading).')
        end
        if not m or m == ME or not isMember(m) or not ctl.info[m].joined then
            return err('Refill: %s is not in the session.', dn(m or '?'))
        end
        local g = ctl.info[m].gm
        if g and g.pending then return err('Refill: %s is still busy with its last run.', dn(m)) end
        ctl.info[m].gm = { pending = true, refill = true }
        msg('Refill: %s goes to the nearest banker, refills its bags, and returns to its guildmaster.', dn(m))
        ctlSend(m, { t = 'refill' })
    elseif k == 'bscancel' then
        abortBagSwap('cancelled by user')
    elseif k == 'abort' then
        abortRun('aborted by user')
    elseif k == 'stopworkers' then
        if ctl.phase == 'running' then abortRun('workers stopped') end
        abortBagSwap('workers stopped')
        for _, m in ipairs(ctl.members) do
            if m ~= ME then ctlSend(m, { t = 'quit' }) end
        end
        msg('Told the workers to stop.')
        disband()
    elseif k == 'launch' then
        if not dannetLoaded() then return err('MQ2DanNet is not loaded; run /lua run bulktrade worker on each character.') end
        for _, row in ipairs(ui.rows) do
            if ui.launch[row.l] and row.peer then
                mq.cmdf('/dex %s /lua run %s worker', row.peer, CFG.SCRIPT_NAME)
                msg('Starting worker on %s.', row.name)
                ui.launch[row.l] = nil
                ui.autoSel[row.l] = true     -- tick it in the In column once it reports in
            end
        end
        broadcast({ to = 'wk', t = 'ping' })
    end
end

function ctl.tick()
    local now = mq.gettime()
    -- Heartbeat so workers can tell this controller is still alive (they leave after CFG.CTL_TIMEOUT_MS).
    if ctl.sid and #ctl.members > 0 and now - (ctl.lastKeep or 0) >= CFG.KEEPALIVE_MS then
        ctl.lastKeep = now
        ctlSendAll({ t = 'keepalive' })
    end
    if now - ctl.lastPeerRefresh > 1000 then
        ctl.lastPeerRefresh = now
        refreshPeerRows()
    end
    if ctl.req then
        local r = ctl.req
        ctl.req = nil
        handleRequest(r)
    end
    bagSwapTick(now)

    if ctl.phase == 'joining' then
        local all, missing = true, {}
        for _, m in ipairs(ctl.members) do
            if not ctl.info[m].joined then
                all = false
                missing[#missing + 1] = dn(m)
            end
        end
        if all then
            ok('Session formed with %d participants.', #ctl.members)
            ctl.phase = 'session'
            ctl.rid = ctl.rid + 1
            ctlSendAll({ t = 'scan', rid = ctl.rid })
        elseif now > ctl.joinDeadline then
            err('No join answer from: %s. Session cancelled.', table.concat(missing, ', '))
            disband()
        end
    elseif ctl.phase == 'gathering' or ctl.phase == 'ready' then
        local okG, why = checkGathered()
        ctl.readyWhy = why
        if okG and ctl.phase == 'gathering' then
            ctl.phase = 'ready'
            ok('Everyone is at the banker. Press Start when ready.')
        elseif not okG and ctl.phase == 'ready' then
            ctl.phase = 'gathering'
        end
    elseif ctl.phase == 'running' then
        if ctl.sub == 'scan_wait' then
            local all = true
            for _, m in ipairs(ctl.members) do
                if ctl.info[m].invRid ~= ctl.rid then
                    all = false
                    break
                end
            end
            if all then
                stageAll()
            elseif now > ctl.subDeadline then
                abortRun('timed out waiting for scan reports')
            end
        elseif ctl.sub == 'bank_wait' then
            local all = true
            for _, m in ipairs(ctl.members) do
                if ctl.info[m].invRid ~= ctl.rid then
                    all = false
                    break
                end
            end
            if all then
                planAndDispatch()
            elseif now > ctl.subDeadline then
                abortRun('timed out waiting for bank/scan reports')
            end
        elseif ctl.sub == 'trading' then
            local open, okCount, n = false, 0, 0
            for _, t in pairs(ctl.trades) do
                n = n + 1
                if not t.closed and now > t.deadline then failTrade(t, 'timeout in state ' .. t.state) end
                if not t.closed then open = true end
                if t.closed and t.ok then okCount = okCount + 1 end
            end
            if not open then
                if okCount == 0 and n > 0 then
                    ctl.failRounds = ctl.failRounds + 1
                else
                    ctl.failRounds = 0
                end
                if ctl.failRounds >= CFG.MAX_FAILED_ROUNDS then
                    finishRun(string.format('%d rounds in a row without a successful trade', ctl.failRounds))
                else
                    ctl.sub = 'gap'
                    ctl.gapUntil = now + randomRange(CFG.ROUND_GAP_MIN_MS, CFG.ROUND_GAP_MAX_MS)
                end
            end
        elseif ctl.sub == 'gap' then
            if now >= ctl.gapUntil then startRound() end
        end
    end

    if ctl.previewDirty and ctl.phase ~= 'running' then updatePreview() end
end

---------------------------------------------------------------------------
-- TURN-IN functions (ported from armorturnin; controller character only)
---------------------------------------------------------------------------
function TI.isChestOrLeg(name)
    local last = lower(name):match('(%S+)$')
    return last ~= nil and TI.CHEST_LEG[last] == true
end

function TI.giveOpen() return mq.TLO.Window('GiveWnd').Open() == true end

-- First guildmaster of the class present in this zone (name), cheap: no path lengths.
function TI.gmInZone(k)
    for _, gm in ipairs(GUILDMASTERS[ARMOR_SETS[k].class] or {}) do
        if (mq.TLO.SpawnCount(string.format('npc "%s"', gm))() or 0) > 0 then return gm end
    end
    return nil
end

-- Bags + general inventory (worn never) and bank counts per class, with chest+leg counts.
function TI.scan()
    local rep = scanAll()
    local by = {}
    local function add(e, field)
        local r = by[e.k]
        if not r then
            r = { k = e.k, bags = 0, bagsCL = 0, bank = 0, bankCL = 0 }
            by[e.k] = r
        end
        r[field] = r[field] + 1
        if TI.isChestOrLeg(e.name) then r[field .. 'CL'] = r[field .. 'CL'] + 1 end
    end
    for _, e in ipairs(rep.carried) do add(e, 'bags') end
    for _, e in ipairs(rep.bank) do add(e, 'bank') end
    for _, e in ipairs(rep.shared) do add(e, 'bank') end
    local rows = {}
    for _, r in pairs(by) do
        r.gm = TI.gmInZone(r.k)
        rows[#rows + 1] = r
    end
    table.sort(rows, function(a, b)
        if a.bags ~= b.bags then return a.bags > b.bags end
        if a.bank ~= b.bank then return a.bank > b.bank end
        return a.k < b.k
    end)
    TI.rows = rows
    TI.lastScan = mq.gettime()
    -- Keep the user's choice while it still has pieces in the bags; otherwise pick the class with
    -- the most pieces in the bags (tie: one whose guildmaster is in this zone).
    if not (TI.selected and by[TI.selected] and by[TI.selected].bags > 0) then
        local best
        for _, r in ipairs(rows) do
            if r.bags > 0 and (not best or r.bags > best.bags or (r.bags == best.bags and r.gm and not best.gm)) then
                best = r
            end
        end
        TI.selected = best and best.k or nil
    end
end

function TI.items(k)
    local list = {}
    for _, e in ipairs(scanAll().carried) do if e.k == k then list[#list + 1] = e end end
    return list
end

function TI.cleanup()
    if TI.giveOpen() then
        mq.cmd('/notify GiveWnd GVW_Cancel_Button leftmouseup')     -- items come back
        waitFor(CFG.STEP_TIMEOUT_MS, function() return not TI.giveOpen() end)
    end
    if cursorHasItem() then clearCursor() end
end

-- Run to the nearest reachable guildmaster of class k and hand in every piece of it in the bags.
function TI.run(k)
    local cls, set = ARMOR_SETS[k].class, ARMOR_SETS[k].set
    local function fail(fmt, ...)
        local m = string.format(fmt, ...)
        if navActive() then mq.cmd('/nav stop') end
        TI.cleanup()
        TI.status = m
        err('Turn-in: %s', m)
    end
    if not state.isController or not ROLE.isMe() then    -- never on anyone but the primary
        return fail('%s is not the primary character', MY_NAME)
    end
    if cursorHasItem() and not clearCursor() then return fail('the cursor is not empty') end
    if TI.giveOpen() then TI.cleanup() end
    local n = #TI.items(k)
    if n == 0 then return fail('no %s (%s) pieces in the bags', set, cls) end

    -- 1) nearest reachable guildmaster of the class (alternates if a path does not work)
    TI.state = 'navigating'
    local gms = gmCandidates(k)
    if #gms == 0 then return fail('no %s guildmaster in this zone', cls) end
    local g, tried = nil, {}
    for _, c in ipairs(gms) do
        if TI.abort then return fail('stopped') end
        TI.status = string.format('Going to %s...', c.name)
        msg('Turn-in: %s', TI.status)
        local okNav, why = navTo(c.id, TI.GIVE_RANGE - 5)
        if okNav then g = c break end
        tried[#tried + 1] = string.format('%s (%s)', c.name, why or '?')
        warn('Turn-in: cannot reach %s: %s - trying another %s guildmaster.', c.name, why or '?', cls)
    end
    if not g then return fail('no reachable guildmaster: %s', table.concat(tried, ', ')) end
    if TI.abort then return fail('stopped') end

    -- 2) target it: hand-ins only ever go to this guildmaster NPC
    local s = mq.TLO.Spawn(g.id)
    if (s.ID() or 0) == 0 then return fail('%s is gone', g.name) end
    s.DoTarget()
    if not waitFor(CFG.STEP_TIMEOUT_MS, function() return mq.TLO.Target.ID() == g.id end) then
        return fail('could not target %s', g.name)
    end
    local function onGm()
        return mq.TLO.Target.ID() == g.id and mq.TLO.Target.Type() == 'NPC'
            and (mq.TLO.Target.Distance3D() or 9999) <= TI.GIVE_RANGE
    end

    -- 3) give, 4 per window
    TI.state = 'giving'
    local given, windows = 0, 0
    local maxWindows = math.ceil(n / TI.PER_GIVE) + 3
    while true do
        local list = TI.items(k)
        if #list == 0 then break end
        if TI.abort then return fail('aborted after %d piece(s)', given) end
        windows = windows + 1
        if not ROLE.isMe() then return fail('%s is no longer the primary character', MY_NAME) end
        if windows > maxWindows then return fail('pieces are not leaving the bags; stopped after %d', given) end
        if not onGm() then return fail('lost target on %s or out of range', g.name) end
        TI.status = string.format('Handing %s pieces to %s (%d given, %d left)...', cls, g.name, given, #list)
        local placed = 0
        for i = 1, math.min(TI.PER_GIVE, #list) do
            if TI.abort then return fail('aborted after %d piece(s)', given) end
            local okP, why = pickUp(list[i])
            if not okP then return fail('%s', why or 'pick-up failed') end
            if not onGm() then return fail('lost target on %s', g.name) end
            mq.cmd('/click left target')
            if not waitFor(CFG.STEP_TIMEOUT_MS, cursorEmpty) then
                return fail('could not place %s in the give window', list[i].name)
            end
            placed = placed + 1
            msg('  -> %s', list[i].name)
        end
        if not waitFor(CFG.STEP_TIMEOUT_MS, TI.giveOpen) then return fail('give window did not open') end
        local pauseMs = randomTradePauseMs()
        msg('  Pausing %.2f s before Give...', pauseMs / 1000)
        waitFor(pauseMs, function() return TI.abort end)
        if TI.abort then return fail('aborted after %d piece(s)', given) end
        if not TI.giveOpen() then return fail('give window closed before Give was pressed') end
        if not ROLE.isMe() then return fail('%s is no longer the primary character', MY_NAME) end
        mq.cmd('/notify GiveWnd GVW_Give_Button leftmouseup')
        if not waitFor(CFG.STEP_TIMEOUT_MS * 2, function() return not TI.giveOpen() end) then
            return fail('give window did not close after Give')
        end
        given = given + placed
        msg('Turn-in window %d complete (%d piece(s)).', windows, placed)
        sleepMs(500)
        clearCursor()                     -- rewards handed back go into the bags (never worn)
    end
    TI.status = string.format('Done: gave %d %s piece(s) to %s in %d window(s).', given, cls, g.name, windows)
    ok('Turn-in: %s', TI.status)
end

-- Main loop only (never from pump / a message handler).
function TI.step()
    if not state.isController then return end
    local r = TI.req
    TI.req = nil
    if r and r.kind == 'scan' then
        TI.scan()
    elseif r and r.kind == 'go' then
        local busy = (ctl.phase == 'running' and 'a bulk trade is running') or (ctl.bs and 'a bag swap is running')
            or (wk.trade and 'this character is in a trade') or (#wk.orders > 0 and 'this character has session jobs queued')
        if busy then
            err('Turn-in: not now - %s.', busy)
        elseif not r.k then
            err('Turn-in: pick a class first.')
        else
            TI.abort = false
            local okR, e = xpcall(function() TI.run(r.k) end, debug and debug.traceback or tostring)
            if not okR then
                err('Turn-in script error: %s', tostring(e))
                pcall(TI.cleanup)
                if navActive() then mq.cmd('/nav stop') end
                TI.status = 'script error (see log)'
            end
            TI.state = 'idle'
            TI.abort = false
            TI.scan()
        end
    elseif TI.shown and TI.state == 'idle' and mq.gettime() - TI.lastScan > TI.SCAN_MS then
        TI.scan()
    end
end

---------------------------------------------------------------------------
-- ROLE SWITCH (never blocks: called from the pump and from message handlers)
---------------------------------------------------------------------------
-- Why the primary cannot change right now (nil = it can).
function ROLE.busy()
    if state.isController then
        if ctl.phase == 'running' then return 'a trade run is in progress' end
        if ctl.phase == 'joining' then return 'the session is still forming' end
        if ctl.bs then return 'a bag swap is in progress' end
        if TI.state ~= 'idle' then return 'a turn-in is in progress' end
    elseif wk.job or wk.trade then
        return 'this character is still busy with a job'
    end
    return nil
end

-- I was the primary and no longer am: stop everything, pass the session on, become a worker.
function ROLE.demote()
    local h = { to = 'wk', t = 'handover', members = {}, owners = {},
                dump = ctl.dump, overflow = ctl.overflow }
    for _, m in ipairs(ctl.members) do h.members[#h.members + 1] = dn(m) end
    for k = 1, NSETS do
        if ctl.owner[k] then h.owners[#h.owners + 1] = { class = ARMOR_SETS[k].class, m = ctl.owner[k] } end
    end
    if TI.state ~= 'idle' then
        TI.abort = true
        wk.abortReq = true
    end
    TI.req, ctl.req, ROLE.handover = nil, nil, nil
    if ctl.phase == 'running' then abortRun('the primary character changed') end
    abortBagSwap('the primary character changed')
    disband()
    state.isController = false
    wk.lastHello = 0
    if ROLE.cur then sendTo(lower(ROLE.cur), h) end
    warn('%s is now the primary character - %s is a worker.', ROLE.cur or 'Nobody', MY_NAME)
end

-- I am the primary now.
function ROLE.promote()
    if wk.controller then
        wk.abortReq = true
        clearSession(MY_NAME .. ' is now the primary')
    end
    ctl.members, ctl.info, ctl.sid, ctl.banker, ctl.preview = {}, {}, nil, nil, nil
    ctl.phase, ctl.req, ctl.lastPeerRefresh = 'setup', nil, 0
    TI.req, TI.lastScan = nil, 0
    state.isController = true
    ui.open, ui.show = true, true
    broadcast({ to = 'wk', t = 'ping' })
    ok('%s is now the primary character. Everyone else is a worker.', MY_NAME)
end

-- Follow the file. An unreadable file keeps the last known role (hand-ins re-check it themselves).
function ROLE.sync(force)
    local now = mq.gettime()
    if not force and now - ROLE.lastPoll < ROLE.POLL_MS then return end
    ROLE.lastPoll = now
    local n = ROLE.read()
    if not n then return end
    ROLE.cur = n
    local mine = lower(n) == ME
    if mine and not state.isController then ROLE.promote()
    elseif not mine and state.isController then ROLE.demote() end
end

-- Confirmed in the UI: write the file, then let everyone (me included) follow it.
function ROLE.change(name)
    ROLE.sync(true)
    if lower(name) == lower(ROLE.cur) then return msg('%s is already the primary character.', name) end
    local why = ROLE.busy()
    if why then return err('The primary character was not changed: %s.', why) end
    local okW, e = ROLE.write(name)
    if not okW then return err('Could not save the primary character to %s: %s', ROLE.file, tostring(e)) end
    ROLE.sync(true)
    broadcast({ to = 'wk', t = 'role' })
end

-- New primary: take over class owners and mules, then form the same session again once its
-- characters report in (whoever is missing is left out).
function ROLE.applyHandover()
    local h = ROLE.handover
    if not h or not state.isController then return end
    if ctl.phase ~= 'setup' then ROLE.handover = nil return end       -- the user was faster
    local now = mq.gettime()
    if now < h.at then return end
    if not h.assigned then
        h.assigned = true
        ctl.owner = {}
        for _, o in ipairs(h.c.owners or {}) do
            for k = 1, NSETS do if ARMOR_SETS[k].class == o.class then ctl.owner[k] = o.m end end
        end
        ctl.dump, ctl.overflow = h.c.dump, h.c.overflow
    end
    local ready, missing = {}, {}
    for _, n in ipairs(h.c.members or {}) do
        local l, row = lower(n), nil
        for _, r in ipairs(ui.rows) do if r.l == l and r.running and r.selectable then row = r end end
        if row then ready[#ready + 1] = l else missing[#missing + 1] = n end
    end
    if #missing > 0 and now < h.deadline then return end
    ROLE.handover = nil
    if #(h.c.members or {}) == 0 then return end
    if #missing > 0 then warn('Not in the new session (no answer): %s.', table.concat(missing, ', ')) end
    ui.sel = {}
    for _, l in ipairs(ready) do ui.sel[l] = true end
    if #ready >= 2 then ctl.req = { kind = 'form' } end
end

---------------------------------------------------------------------------
-- PUMP (messages + heartbeat + controller; never blocks)
---------------------------------------------------------------------------
pump = function()
    if ROLE.req then
        local n = ROLE.req
        ROLE.req = nil
        ROLE.change(n)
    end
    ROLE.sync()
    while #inbox > 0 do
        local m = table.remove(inbox, 1)
        local c = m.c
        if c.to == 'ctl' then
            if state.isController then ctl.onMessage(m.from, c) end
        elseif c.to == 'wk' then
            wk.onMessage(m.from, c)
        end
    end
    wkHeartbeat()
    wkTradeGuard()
    if state.isController then
        ROLE.applyHandover()
        ctl.tick()
    end
end

---------------------------------------------------------------------------
-- UI (controller only; draw + set flags - never commands or delays)
---------------------------------------------------------------------------
local COLORS = {
    info  = { 0.85, 0.85, 0.85, 1.0 },
    error = { 1.00, 0.40, 0.40, 1.0 },
    ok    = { 0.40, 1.00, 0.40, 1.0 },
    warn  = { 1.00, 0.85, 0.30, 1.0 },
}
local function colored(c, text) ImGui.TextColored(c[1], c[2], c[3], c[4], '%s', text) end

local function selectableClicked(label, selected)
    local a, b = ImGui.Selectable(label, selected)
    if b ~= nil then return b == true end
    return a == true
end

local function memberCombo(label, current, allowNone)
    local preview = current and dn(current) or 'Unassigned'
    local newv = current
    if ImGui.BeginCombo(label, preview) then
        if allowNone and selectableClicked('Unassigned', current == nil) then newv = nil end
        for _, m in ipairs(ctl.members) do
            if selectableClicked(dn(m), current == m) then newv = m end
        end
        ImGui.EndCombo()
    end
    return newv
end

local function request(kind) ctl.req = { kind = kind } end

local function drawParticipants(locked)
    local flags = bit32.bor(ImGuiTableFlags.Borders, ImGuiTableFlags.RowBg)
    if ImGui.BeginTable('##bt_peers', 5, flags) then
        ImGui.TableSetupColumn('In', ImGuiTableColumnFlags.WidthFixed, 28)
        ImGui.TableSetupColumn('Character', ImGuiTableColumnFlags.WidthStretch)
        ImGui.TableSetupColumn('Status', ImGuiTableColumnFlags.WidthStretch)
        ImGui.TableSetupColumn('Launch', ImGuiTableColumnFlags.WidthFixed, 50)
        ImGui.TableSetupColumn('Primary', ImGuiTableColumnFlags.WidthFixed, 100)
        ImGui.TableHeadersRow()
        local noSwitch = ROLE.busy()
        for _, r in ipairs(ui.rows) do
            ImGui.PushID(r.l)
            ImGui.TableNextRow()
            ImGui.TableNextColumn()
            ImGui.BeginDisabled(locked or not (r.running and r.selectable))
            local v, pressed = ImGui.Checkbox('##sel', ui.sel[r.l] == true)
            if pressed then ui.sel[r.l] = v or nil end
            ImGui.EndDisabled()
            ImGui.TableNextColumn()
            ImGui.Text('%s', r.name)
            if r.l ~= ME and isMember(r.l) then
                -- Bag swap: this (controller) character runs to the mule and they trade all bags.
                ImGui.SameLine()
                local ph = ctl.phase
                local can = (ph == 'session' or ph == 'gathering' or ph == 'ready') and not ctl.bs
                    and isMember(ME) and ctl.info[r.l].joined
                ImGui.BeginDisabled(not can)
                if ImGui.SmallButton('Swap bags') then ctl.req = { kind = 'bagswap', m = r.l } end
                ImGui.EndDisabled()
                if ImGui.IsItemHovered() then
                    ImGui.SetTooltip(string.format('%s runs to %s; then they trade every bag in their packs\n' ..
                        '(contents included, up to 8 per trade window). No Drop bags stay put.', MY_NAME, r.name))
                end
                -- Refill: the mule banks for more of its guildmaster's armor and runs back there.
                ImGui.SameLine()
                local busy = ctl.info[r.l].gm and ctl.info[r.l].gm.pending
                ImGui.BeginDisabled(not ((ph == 'session' or ph == 'gathering' or ph == 'ready')
                    and ctl.info[r.l].joined and not busy))
                if ImGui.SmallButton('Refill') then ctl.req = { kind = 'refill', m = r.l } end
                ImGui.EndDisabled()
                if ImGui.IsItemHovered() then
                    ImGui.SetTooltip(string.format('%s runs to the nearest banker, fills its bags with its\n' ..
                        'guildmaster\'s class of armor (whole bags from the bank first, then single pieces),\n' ..
                        'then runs back to the same guildmaster. Nothing is handed in.', r.name))
                end
            end
            ImGui.TableNextColumn()
            if isMember(r.l) then
                local inf = ctl.info[r.l]
                local st = inf.status
                local s = inf.joined and 'in session' or 'invited'
                if st and st.job then s = s .. ' - ' .. st.job end
                if st and st.bdist then s = s .. string.format(' - %.0f from banker', st.bdist) end
                colored(COLORS.ok, s)
            elseif r.running then
                colored(r.selectable and COLORS.info or COLORS.warn, r.status)
            else
                ImGui.TextDisabled('%s', r.status)
            end
            ImGui.TableNextColumn()
            if r.peer then
                local lv, lp = ImGui.Checkbox('##launch', ui.launch[r.l] == true)
                if lp then ui.launch[r.l] = lv or nil end
            end
            ImGui.TableNextColumn()
            if r.l == ME then
                colored(COLORS.ok, 'primary')
            elseif r.running then
                ImGui.BeginDisabled(noSwitch ~= nil)
                if ImGui.SmallButton('Make primary') then ROLE.confirm = r.name end
                ImGui.EndDisabled()
            end
            ImGui.PopID()
        end
        ImGui.EndTable()
    end
end

local function drawInventory(editable)
    local M = ctl.members
    if #M == 0 then return end
    local flags = bit32.bor(ImGuiTableFlags.Borders, ImGuiTableFlags.RowBg, ImGuiTableFlags.SizingFixedFit)
    if ImGui.BeginTable('##bt_inv', 2 + #M, flags) then
        ImGui.TableSetupColumn('Class')
        ImGui.TableSetupColumn('Owner')
        for _, m in ipairs(M) do ImGui.TableSetupColumn(dn(m)) end
        ImGui.TableHeadersRow()
        local hlOwner = ImGui.GetColorU32(0.20, 0.60, 0.25, 0.55)
        local hlDump  = ImGui.GetColorU32(0.20, 0.40, 0.70, 0.45)
        for k = 1, NSETS do
            ImGui.PushID(k)
            ImGui.TableNextRow()
            ImGui.TableNextColumn()
            ImGui.Text('%s', ARMOR_SETS[k].class)
            ImGui.TableNextColumn()
            ImGui.SetNextItemWidth(130)
            ImGui.BeginDisabled(not editable)
            local nv = memberCombo('##own', ctl.owner[k], true)
            ImGui.EndDisabled()
            if nv ~= ctl.owner[k] then
                ctl.owner[k] = nv
                ctl.previewDirty = true
            end
            local dest = ctl.owner[k] or ctl.dump
            for _, m in ipairs(M) do
                ImGui.TableNextColumn()
                local inv = ctl.info[m].inv
                if inv then
                    local c = inv.counts[k]
                    local t = c.c + c.b + c.s
                    if m == dest and t > 0 then
                        ImGui.TableSetBgColor(ImGuiTableBgTarget.CellBg, ctl.owner[k] and hlOwner or hlDump)
                    end
                    if t > 0 then
                        ImGui.Text('%d (%d/%d/%d)', t, c.c, c.b, c.s)
                    else
                        ImGui.TextDisabled('-')
                    end
                else
                    ImGui.TextDisabled('?')
                end
            end
            ImGui.PopID()
        end
        ImGui.TableNextRow()
        ImGui.TableNextColumn()
        ImGui.Text('Free bag/bank/shared')
        ImGui.TableNextColumn()
        for _, m in ipairs(M) do
            ImGui.TableNextColumn()
            local inv = ctl.info[m].inv
            if inv then ImGui.Text('%d / %d / %d', inv.bagFree, inv.bankFree, inv.sharedFree) else ImGui.TextDisabled('?') end
        end
        ImGui.EndTable()
    end
    ImGui.TextDisabled('Cells: total (carried/bank/shared). Green = assigned owner, blue = dump mule (unassigned class).')
end

local drawUIInner
local lastUIError = 0

-- Yes/No window for changing the primary (any character). On a worker it also shows its role.
local function drawRole()
    if not ROLE.confirm and (state.isController or not ROLE.show) then return end
    ImGui.SetNextWindowSize(440, 170, ImGuiCond.FirstUseEver)
    local open, draw = ImGui.Begin('Primary character##bulktrade_role', true)
    if draw then
        local okB, e = pcall(function()
            local to = ROLE.confirm
            if to then
                colored(COLORS.warn, string.format('Make %s the primary character?', to))
                ImGui.TextWrapped('%s', string.format('%s becomes a worker, and only %s can turn in armor.%s',
                    ROLE.cur or 'The current primary', to,
                    state.isController and '' or ' Anything the current primary is running is stopped.'))
                if ImGui.Button('Yes, make primary') then ROLE.req, ROLE.confirm = to, nil end
                ImGui.SameLine()
                if ImGui.Button('No') then ROLE.confirm = nil end
            else
                ImGui.Text('%s is a worker. Primary character: %s', MY_NAME, ROLE.cur or 'unknown')
                if ImGui.Button('Make ' .. MY_NAME .. ' primary') then ROLE.confirm = MY_NAME end
            end
        end)
        if not okB then
            ImGui.End()
            error(e, 0)
        end
    end
    ImGui.End()
    if not open then ROLE.confirm, ROLE.show = nil, false end
end

local function drawUI()
    local okD, e = pcall(function()
        if state.isController then drawUIInner() end
        drawRole()
    end)
    if not okD then
        -- Never let a drawing error end the script; log it at most every 5 s.
        if mq.gettime() - lastUIError > 5000 then
            lastUIError = mq.gettime()
            err('UI error: %s', tostring(e))
        end
    end
end
drawUIInner = function()
    if not ui.show then return end
    ImGui.SetNextWindowSize(900, 720, ImGuiCond.FirstUseEver)
    local shouldDraw
    ui.open, shouldDraw = ImGui.Begin('Bulk Trade##bulktrade', ui.open)
    local bodyErr
    if shouldDraw then
      local okBody, eBody = pcall(function()
        local phase = ctl.phase
        local running = phase == 'running'
        ImGui.Text('Primary character: %s', ROLE.cur or 'unknown')
        colored(running and COLORS.warn or COLORS.info, string.format('Phase: %s%s', phase,
            running and string.format('  (round %d, %s)', ctl.round, ctl.sub or '') or ''))
        if not navLoaded() then colored(COLORS.error, 'MQ2Nav is not loaded - navigation will not work.') end

        -- participants
        if ImGui.CollapsingHeader('Participants', ImGuiTreeNodeFlags.DefaultOpen) then
            drawParticipants(phase ~= 'setup')
            local nSel = 0
            for _, r in ipairs(ui.rows) do if ui.sel[r.l] and r.running and r.selectable then nSel = nSel + 1 end end
            if phase == 'setup' then
                local canForm = nSel >= 2 and nSel <= CFG.MAX_PARTICIPANTS
                ImGui.BeginDisabled(not canForm)
                if ImGui.Button(string.format('Form session (%d)###form', nSel)) then request('form') end
                ImGui.EndDisabled()
                if not canForm then
                    ImGui.SameLine()
                    colored(COLORS.warn, string.format('Trading needs 2-%d participants running bulktrade (selected %d).',
                        CFG.MAX_PARTICIPANTS, nSel))
                end
            else
                ImGui.BeginDisabled(running)
                if ImGui.Button('Disband session') then request('disband') end
                ImGui.EndDisabled()
                ImGui.SameLine()
                if ImGui.Button('Stop workers') then request('stopworkers') end
            end
            ImGui.BeginDisabled(not dannetLoaded())
            if ImGui.Button('Start worker on checked (/dex)') then request('launch') end
            ImGui.EndDisabled()
        end

        -- assignment + inventory
        if #ctl.members > 0 and ImGui.CollapsingHeader('Assignment and inventory', ImGuiTreeNodeFlags.DefaultOpen) then
            local editable = not running
            ImGui.BeginDisabled(not editable)
            ImGui.SetNextItemWidth(150)
            local d = memberCombo('Dump mule', ctl.dump, false)
            ImGui.SameLine()
            ImGui.SetNextItemWidth(150)
            local o = memberCombo('Overflow mule', ctl.overflow, false)
            ImGui.EndDisabled()
            if d ~= ctl.dump then
                ctl.dump = d
                ctl.previewDirty = true
            end
            if o ~= ctl.overflow then
                ctl.overflow = o
                ctl.previewDirty = true
            end
            ImGui.SameLine()
            ImGui.BeginDisabled(running)
            if ImGui.Button('Refresh inventory') then request('scan') end
            ImGui.EndDisabled()
            drawInventory(editable)
        end

        -- run controls
        if #ctl.members > 0 then
            ImGui.Separator()
            local cerr = configError()
            if cerr then colored(COLORS.warn, 'Config: ' .. cerr) end
            ImGui.BeginDisabled(running or (phase ~= 'session' and phase ~= 'gathering' and phase ~= 'ready'))
            if ImGui.Button('Gather at nearest banker') then request('gather') end
            ImGui.EndDisabled()
            ImGui.SameLine()
            ImGui.BeginDisabled(running or (phase ~= 'session' and phase ~= 'gathering' and phase ~= 'ready'))
            if ImGui.Button('Send satellites to guildmasters') then request('gmsend') end
            ImGui.EndDisabled()
            if ImGui.IsItemHovered() then
                ImGui.SetTooltip('Each session member except this character goes to the guildmaster of the class\n' ..
                    'it holds most of (bags + bank). The Bazaar -> Plane of Knowledge first; no pieces in the\n' ..
                    'bags -> bank refill first; an unreachable guildmaster -> another of the same class.')
            end
            for _, m in ipairs(ctl.members) do
                local g = ctl.info[m] and ctl.info[m].gm
                if g then
                    if g.pending then colored(COLORS.info, string.format('  %s: %s...', dn(m), g.refill and 'refilling' or 'on the way'))
                    elseif g.ok then colored(COLORS.ok, string.format('  %s: at %s (%s)', dn(m), g.gm or '?', g.class or '?'))
                    else colored(COLORS.error, string.format('  %s: failed (%s) - %s', dn(m), g.class or '?', g.err or '?')) end
                end
            end
            if ctl.bs then
                local bs = ctl.bs
                local s = bs.state == 'nav' and 'running there' or
                          (bs.state == 'prep' and 'checking bags' or
                           ('trade window ' .. bs.round .. (ctl.trades[bs.tid or ''] and (': ' .. ctl.trades[bs.tid].state) or '')))
                colored(COLORS.info, string.format('  Bag swap with %s: %s', dn(bs.m), s))
                ImGui.SameLine()
                if ImGui.SmallButton('Cancel bag swap') then request('bscancel') end
            elseif ctl.bsLast then
                colored(ctl.bsLast.ok and COLORS.ok or COLORS.error,
                    string.format('  Bag swap with %s: %s', dn(ctl.bsLast.m), ctl.bsLast.text))
            end
            if phase == 'gathering' then
                colored(COLORS.warn, 'Waiting: ' .. (ctl.readyWhy or ''))
            end
            if phase == 'ready' then
                colored(COLORS.ok, 'Ready: ' .. summaryText())
                ImGui.BeginDisabled(cerr ~= nil)
                if ImGui.Button('Start', 120, 0) then request('start') end
                ImGui.EndDisabled()
            end
            if running then
                if ImGui.Button('Abort', 120, 0) then request('abort') end
                local n = 0
                for _, t in pairs(ctl.trades) do
                    n = n + 1
                    ImGui.Text('Trade %s: %s <-> %s : %s', t.tid, dn(t.a), dn(t.b), t.state)
                end
                if n == 0 then ImGui.TextDisabled('(no trade in flight)') end
            end
            if ctl.preview and ctl.preview.notes then
                for _, n in ipairs(ctl.preview.notes) do colored(COLORS.warn, n) end
            end
        end

        -- turn-in (this character only; ported from armorturnin)
        TI.shown = ImGui.CollapsingHeader(string.format('Turn-in (%s only)###turnin', MY_NAME)) == true
        if TI.shown then
            local busyTI = TI.state ~= 'idle'
            ImGui.TextDisabled('Planar armor of this character: bags/general inventory (worn ignored) and bank.')
            if #TI.rows == 0 then
                colored(COLORS.warn, TI.lastScan > 0 and 'No planar armor set pieces found.' or 'Scanning...')
            elseif ImGui.BeginTable('##bt_turnin', 6, bit32.bor(ImGuiTableFlags.Borders, ImGuiTableFlags.RowBg,
                    ImGuiTableFlags.SizingStretchProp)) then
                ImGui.TableSetupColumn('Set')
                ImGui.TableSetupColumn('Class')
                ImGui.TableSetupColumn('Guildmaster')
                ImGui.TableSetupColumn('Bags / Chest+Legs')
                ImGui.TableSetupColumn('Bank / Chest+Legs')
                ImGui.TableSetupColumn('GM in zone')
                ImGui.TableHeadersRow()
                for _, row in ipairs(TI.rows) do
                    local def = ARMOR_SETS[row.k]
                    ImGui.PushID(row.k)
                    ImGui.TableNextRow()
                    ImGui.TableNextColumn()
                    ImGui.BeginDisabled(busyTI or row.bags == 0)
                    if selectableClicked(def.set, TI.selected == row.k) then TI.selected = row.k end
                    ImGui.EndDisabled()
                    ImGui.TableNextColumn(); ImGui.Text('%s', def.class)
                    ImGui.TableNextColumn()
                    local gms = GUILDMASTERS[def.class] or {}
                    ImGui.Text('%s', row.gm or gms[1] or '(any ' .. def.class .. ' GM)')
                    ImGui.TableNextColumn(); ImGui.Text('%d / %d', row.bags, row.bagsCL)
                    ImGui.TableNextColumn(); ImGui.Text('%d / %d', row.bank, row.bankCL)
                    ImGui.TableNextColumn()
                    if row.gm then colored(COLORS.ok, 'yes') else ImGui.TextDisabled('no') end
                    ImGui.PopID()
                end
                ImGui.EndTable()
            end
            ImGui.BeginDisabled(busyTI)
            if ImGui.Button('Scan inventory') then TI.req = { kind = 'scan' } end
            ImGui.EndDisabled()
            ImGui.SameLine()
            local selRow
            for _, row in ipairs(TI.rows) do if row.k == TI.selected then selRow = row end end
            local canGo = not busyTI and selRow and selRow.bags > 0 and ctl.phase ~= 'running' and not ctl.bs
            local label = selRow and string.format('Turn in %d %s piece(s)###tigo', selRow.bags, ARMOR_SETS[selRow.k].class)
                or 'Turn in###tigo'
            ImGui.BeginDisabled(not canGo)
            if ImGui.Button(label) then TI.req = { kind = 'go', k = TI.selected } end
            ImGui.EndDisabled()
            if ImGui.IsItemHovered() then
                ImGui.SetTooltip(string.format('%s runs to the nearest reachable guildmaster of the selected class\n' ..
                    'and hands in every piece of it from the bags, 4 per give window.\n' ..
                    'Only this character - never a mule.', MY_NAME))
            end
            if busyTI then
                ImGui.SameLine()
                if ImGui.Button('Abort turn-in') then TI.abort = true end
            end
            ImGui.TextWrapped('%s', TI.status or '')
        end

        -- log
        ImGui.Separator()
        ImGui.Text('Log')
        if ImGui.BeginChild('##bt_log', 0, 0, ImGuiChildFlags.Borders) then
            for _, line in ipairs(uiLog) do colored(COLORS[line.kind] or COLORS.info, line.text) end
            if ImGui.GetScrollY() >= ImGui.GetScrollMaxY() then ImGui.SetScrollHereY(1.0) end
        end
        ImGui.EndChild()
      end)
      if not okBody then bodyErr = eBody end
    end
    ImGui.End()
    if bodyErr then error(bodyErr, 0) end
    if not ui.open then state.running = false end
end

---------------------------------------------------------------------------
-- MAIN
---------------------------------------------------------------------------
if mq.TLO.MacroQuest.GameState() ~= 'INGAME' then
    err('Not in game.')
    actor:unregister()
    return
end

-- Plugins: MQ2Nav is required for moving to the banker (try to load it once).
if not navLoaded() then
    warn('MQ2Nav is not loaded - trying /plugin mq2nav ...')
    mq.cmd('/plugin mq2nav')
    mq.delay(1000)
    if not navLoaded() then err('MQ2Nav could not be loaded; navigation to the banker will fail.') end
end

mq.bind('/bulktrade', function(arg)
    local a = lower(arg)
    if a == 'quit' or a == 'stop' then
        state.running = false
        wk.abortReq = true
    elseif a == 'abort' then
        if state.isController and ctl.phase == 'running' then ctl.req = { kind = 'abort' } end
        wk.abortReq = true
        TI.abort = true
    elseif a == 'gm' then
        if state.isController then ctl.req = { kind = 'gmsend' } else err('/bulktrade gm works on the primary character.') end
    elseif a == 'primary' then
        if state.isController then msg('%s is already the primary character.', MY_NAME)
        else ROLE.confirm = MY_NAME end
    elseif a == 'leave' then
        if wk.controller then
            wk.abortReq = true
            local c = wk.controller
            wkSend({ t = 'log', kind = 'warn', text = 'left the session (/bulktrade leave)' })
            clearSession('/bulktrade leave')
            if c == ME then disband() end
        end
    elseif state.isController then
        ui.show = not ui.show
    else
        ROLE.show = not ROLE.show
    end
end)

-- Every character registers the UI (its role can change); drawUI shows what fits the role.
mq.imgui.init('bulktrade', drawUI)
if state.isController then
    broadcast({ to = 'wk', t = 'ping' })
    refreshPeerRows()
    msg('%s is the primary character. Run "/lua run bulktrade" on the other characters. /bulktrade toggles the window, /bulktrade quit stops.', MY_NAME)
else
    -- Started by hand (no "worker" argument): show who the primary is and how to change it.
    ROLE.show = not (args[1] and lower(args[1]) == 'worker')
    msg('Worker ready - the primary character is %s. /bulktrade primary makes %s the primary, /bulktrade quit stops.',
        ROLE.cur or 'unknown', MY_NAME)
end
if logFilePath then msg('Logging to %s', logFilePath) end

-- Errors in the loop are logged (chat, UI and log file) instead of silently ending the script.
local loopErrors = {}
local function loopError(where, e)
    err('Script error in %s: %s', where, tostring(e))
    local now = mq.gettime()
    loopErrors[#loopErrors + 1] = now
    while loopErrors[1] and now - loopErrors[1] > 60000 do table.remove(loopErrors, 1) end
    if #loopErrors >= 10 then
        err('Too many script errors in one minute - stopping.')
        state.running = false
    end
end
local TRACE = debug and debug.traceback or tostring
while state.running do
    local okP, eP = xpcall(pump, TRACE)
    if not okP then loopError('message handling', eP) end
    local okW, eW = xpcall(workerStep, TRACE)
    if not okW then loopError('worker step', eW) end
    local okT, eT = xpcall(TI.step, TRACE)
    if not okT then loopError('turn-in', eT) end
    mq.delay(50)
end

-- shutdown
if state.isController and #ctl.members > 0 then
    if ctl.phase == 'running' then ctlSendAll({ t = 'abort' }) end
    ctlSendAll({ t = 'leave' })
end
wkAbortCleanup()
mq.unbind('/bulktrade')
actor:unregister()
msg('Exiting.')
closeLogFile()
