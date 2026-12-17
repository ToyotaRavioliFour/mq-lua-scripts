--[[
    gemtrade - Everyone in the group trades their gems to one character.

    Usage:
        /lua run gemtrade           on the character that should RECEIVE the gems
        /lua run gemtrade <Name>    on any group member: starts it on <Name> instead
        /gemtrade stop              stop (on the receiver: stops everyone)

    What happens:
        1. The receiver starts this script on every group member in its zone through MQ2DanNet
           (/dex <Name> /lua run gemtrade give <Receiver>).
        2. One character at a time: it runs next to the receiver if it is at most MAX_DISTANCE
           away (further away = skipped), then trades all its gems, up to 8 stacks per window.
        3. When it has none left, or fails twice, the next character starts.

    Only general inventory (pack slots and the bags in them) is searched. The bank and worn
    slots are never looked at. Only the exact item names in GEMS are ever picked up.

    Needs MQ2DanNet (to start the others), MQ2Nav (to move) and the characters on one PC.
]]

local mq     = require('mq')
local actors = require('actors')

---------------------------------------------------------------------------
-- SETTINGS
---------------------------------------------------------------------------
local GEMS = { 'Blue Diamond', 'Diamond', 'Jacinth', 'Black Sapphire', 'Ruby', 'Sapphire', 'Fire Emerald' }

local MAX_DISTANCE    = 100     -- a character further away than this does not move and is skipped
local NEXT_TO         = 10      -- "next to" the receiver: stop this close
local TRADE_RANGE     = 15      -- must be within this to trade
local MAX_SLOTS       = 8       -- trade window slots per side
local TRIES           = 2       -- failed trade windows before moving on to the next character
local READY_MS        = 10000   -- wait for the started characters to answer
local STEP_MS         = 3000    -- cursor / target / window changes
local OPEN_MS         = 8000    -- trade window opening
local NAV_MS          = 45000
local PLACE_MS        = 110000  -- receiver: wait for a character to run over and place its gems
local DONE_MS         = 20000   -- trade window closing after Trade was pressed
local ALIVE_MS        = 3000    -- receiver -> everyone: still here
local LOST_MS         = 30000   -- a giver stops after this long without word from the receiver
local PAUSE_MIN_MS    = 750     -- random pause before pressing Trade
local PAUSE_MAX_MS    = 1500

local FIRST_PACK_SLOT = 23      -- pack1 (slots 0-22 are worn)
local MAX_PACKS       = 12

---------------------------------------------------------------------------
-- HELPERS
---------------------------------------------------------------------------
local SCRIPT = 'gemtrade'
local PREFIX = '\at[GemTrade]\ax '
local function msg(f, ...)  print(PREFIX .. string.format(f, ...)) end
local function ok(f, ...)   print(PREFIX .. '\ag' .. string.format(f, ...) .. '\ax') end
local function warn(f, ...) print(PREFIX .. '\ay' .. string.format(f, ...) .. '\ax') end

local function lower(s) return s and tostring(s):lower() or '' end
local function title(s) return (lower(s):gsub('^%l', string.upper)) end

local MY_NAME = mq.TLO.Me.CleanName() or ''
local ME      = lower(MY_NAME)
local running = true

math.randomseed((os.time() * 1000 + mq.gettime()) % 2147483647)
for _ = 1, 10 do math.random() end

local IS_GEM = {}
for _, n in ipairs(GEMS) do IS_GEM[n:lower()] = n end

local function cursorEmpty() return (mq.TLO.Cursor.ID() or 0) == 0 end
local function cursorHasItem() return not cursorEmpty() end
local function tradeOpen() return mq.TLO.Window('TradeWnd').Open() == true end

-- Messages are queued by the actor and handled in wait() / the main loops.
local inbox = {}
local actor = actors.register(SCRIPT, function(message)
    local from = message.sender and message.sender.character
    if from and type(message.content) == 'table' then
        inbox[#inbox + 1] = { from = lower(from), c = message.content }
    end
end)
local function send(name, t, data)
    data = data or {}
    data.t = t
    actor:send({ character = title(name), script = SCRIPT, mailbox = SCRIPT }, data)
end

local onTick = function() end      -- set by each role: handles messages, keeps the others informed
local stopWait = function() return not running end

-- Wait up to ms for cond(). False on timeout or when the job has to stop.
local function wait(ms, cond)
    local deadline = mq.gettime() + ms
    while mq.gettime() < deadline do
        if cond and cond() then return true end
        if stopWait() then return false end
        mq.delay(50)
        onTick()
    end
    return cond ~= nil and cond() == true
end

-- Group member (not a mercenary) called name, or nil.
local function groupMember(name)
    for i = 1, mq.TLO.Group.Members() or 0 do
        local m = mq.TLO.Group.Member(i)
        if lower(m.Name()) == lower(name) and m.Mercenary() ~= true then return m end
    end
    return nil
end

local function dannetPeer(name)
    if mq.TLO.Plugin('MQ2DanNet').IsLoaded() ~= true then return false end
    for field in (mq.TLO.DanNet.Peers() or ''):gmatch('[^|]+') do
        if lower(field:match('([^_]+)$') or field) == lower(name) then return true end
    end
    return false
end

-- Pack slots only: never the bank, never worn slots.
local function packSlots()
    local n = tonumber(mq.TLO.Me.NumBagSlots() or 0) or 0
    if n < 1 or n > MAX_PACKS then n = 10 end
    return FIRST_PACK_SLOT, FIRST_PACK_SLOT + n - 1
end

-- stacks = { { name, count, cmd } }, counts[name] = total, free = empty slots
local function scan()
    local r = { stacks = {}, counts = {}, total = 0, free = 0 }
    local function add(item, cmd)
        local name = IS_GEM[lower(item.Name())]
        if not name or item.NoDrop() == true then return end
        local n = item.Stack() or 1
        r.stacks[#r.stacks + 1] = { name = name, count = n, cmd = cmd }
        r.counts[name] = (r.counts[name] or 0) + n
        r.total = r.total + n
    end
    local first, last = packSlots()
    for slot = first, last do
        local inv = mq.TLO.Me.Inventory(slot)
        if not inv() then
            r.free = r.free + 1
        elseif (inv.Container() or 0) > 0 then
            for i = 1, inv.Container() do
                local item = inv.Item(i)
                if item() then
                    add(item, string.format('/itemnotify in pack%d %d leftmouseup', slot - 22, i))
                else
                    r.free = r.free + 1
                end
            end
        else
            add(inv, string.format('/itemnotify %d leftmouseup', slot))
        end
    end
    return r
end

local function listText(counts)
    local parts = {}
    for _, n in ipairs(GEMS) do
        if (counts[n] or 0) > 0 then parts[#parts + 1] = string.format('%d %s', counts[n], n) end
    end
    return #parts > 0 and table.concat(parts, ', ') or 'nothing'
end

-- Put gems on the cursor away. Anything else on the cursor is left alone. Gems cannot be worn, so
-- /autoinventory is safe here, and it adds them to existing stacks.
local function stowGems()
    for _ = 1, MAX_SLOTS + 2 do
        if cursorEmpty() then return true end
        if not IS_GEM[lower(mq.TLO.Cursor.Name())] then return false end
        local before = mq.TLO.Cursor.ID()
        mq.cmd('/autoinventory')
        local t = mq.gettime() + STEP_MS
        while mq.gettime() < t and mq.TLO.Cursor.ID() == before do mq.delay(50) end
        mq.delay(200)
    end
    return cursorEmpty()
end

local function cancelTrade()
    if tradeOpen() then
        mq.cmd('/notify TradeWnd TRDW_Cancel_Button leftmouseup')
        mq.delay(STEP_MS, function() return not tradeOpen() end)
        mq.delay(300)
    end
    if cursorHasItem() then stowGems() end
end

local function pressTrade()
    mq.cmd('/notify TradeWnd TRDW_Trade_Button leftmouseup')
    local closed = wait(DONE_MS, function() return not tradeOpen() end)
    if not closed then cancelTrade() end
    mq.delay(500)
    stowGems()
    return closed
end

-- True when now = before + sign * moved for every gem (waits a moment for the bags to update).
local function countsMatch(before, moved, sign)
    local function same()
        local now = scan().counts
        for _, n in ipairs(GEMS) do
            if (now[n] or 0) ~= (before[n] or 0) + sign * (moved[n] or 0) then return false end
        end
        return true
    end
    local t = mq.gettime() + STEP_MS
    while mq.gettime() < t do
        if same() then return true end
        mq.delay(100)
    end
    return same()
end

---------------------------------------------------------------------------
-- GIVER (started by the receiver)
---------------------------------------------------------------------------
local function runGiver(receiver)
    local busy, order, press, cancelled = false, nil, false, false
    local lastWord = mq.gettime()
    receiver = lower(receiver)

    onTick = function()
        while #inbox > 0 do
            local m = table.remove(inbox, 1)
            local t = m.c.t
            if t == 'hello' then
                -- A new receiver from my own group may take over while I am idle.
                if not busy and m.from ~= receiver and groupMember(m.from) then receiver = m.from end
                if m.from == receiver then
                    lastWord = mq.gettime()
                    if not busy then send(receiver, 'ready', { total = scan().total }) end
                end
            elseif m.from == receiver then
                lastWord = mq.gettime()
                if t == 'go' then order, cancelled = m.c, false
                elseif t == 'press' then press = true
                elseif t == 'cancel' then cancelled, order = true, nil
                elseif t == 'bye' then running = false end
            end
        end
        if mq.gettime() - lastWord > LOST_MS then
            warn('No word from %s - stopping.', title(receiver))
            running = false
        end
    end
    stopWait = function() return not running or cancelled end

    -- Stand next to the receiver. Returns its spawn id, or nil and the reason.
    local function goTo()
        if not groupMember(receiver) then return nil, title(receiver) .. ' is not in my group' end
        local s = mq.TLO.Spawn('pc =' .. title(receiver))
        local id = s.ID() or 0
        if id == 0 then return nil, title(receiver) .. ' is not in my zone' end
        local function dist() return mq.TLO.Spawn(id).Distance3D() or 9999 end
        local d = dist()
        if d > MAX_DISTANCE then return nil, string.format('%.0f units away (limit %d)', d, MAX_DISTANCE) end
        if d > NEXT_TO then
            if mq.TLO.Plugin('MQ2Nav').IsLoaded() ~= true then return nil, 'MQ2Nav is not loaded' end
            if mq.TLO.Navigation.MeshLoaded() ~= true then return nil, 'no navigation mesh for this zone' end
            if mq.TLO.Navigation.PathExists('id ' .. id)() ~= true then return nil, 'no path to ' .. title(receiver) end
            mq.cmdf('/nav id %d', id)
            local start = mq.gettime()
            wait(NAV_MS, function()
                return dist() <= NEXT_TO
                    or (mq.gettime() - start > 1500 and mq.TLO.Navigation.Active() ~= true)
            end)
            if mq.TLO.Navigation.Active() == true then mq.cmd('/nav stop') end
            wait(STEP_MS, function() return mq.TLO.Me.Moving() ~= true end)
            if dist() > TRADE_RANGE then return nil, string.format('stopped %.0f units away', dist()) end
        end
        return id
    end

    -- Whole stack onto the cursor. Returns how many, or nil and the reason.
    local function pickUp(e)
        mq.cmd((e.count > 1 and '/nomodkey /shiftkey ' or '/nomodkey ') .. e.cmd)
        local function qty() return mq.TLO.Window('QuantityWnd').Open() == true end
        wait(STEP_MS, function() return cursorHasItem() or qty() end)
        if qty() then                                   -- asks how many: the default is all of them
            mq.cmd('/notify QuantityWnd QTYW_Accept_Button leftmouseup')
            wait(STEP_MS, cursorHasItem)
        end
        if cursorEmpty() then return nil, 'could not pick up ' .. e.name end
        if lower(mq.TLO.Cursor.Name()) ~= e.name:lower() then
            return nil, string.format('picked up %s instead of %s', mq.TLO.Cursor.Name() or '?', e.name)
        end
        return mq.TLO.Cursor.Stack() or 1
    end

    -- One trade window. Returns the reason when it failed.
    local function tradeOnce(maxStacks)
        if cursorHasItem() and not stowGems() then
            return (mq.TLO.Cursor.Name() or 'something') .. ' is on the cursor'
        end
        cancelTrade()
        local before = scan()
        if #before.stacks == 0 then send(receiver, 'empty') return nil end
        local id, why = goTo()
        if not id then return why end
        mq.TLO.Spawn(id).DoTarget()
        if not wait(STEP_MS, function() return mq.TLO.Target.ID() == id end) then return 'could not target ' .. title(receiver) end

        local placed, n = {}, 0
        for i = 1, math.min(maxStacks, MAX_SLOTS, #before.stacks) do
            local e = before.stacks[i]
            local count, whyP = pickUp(e)
            if not count then return whyP end
            -- Gems only ever go to the receiver.
            if mq.TLO.Target.ID() ~= id or mq.TLO.Target.Type() ~= 'PC' then return 'lost target' end
            wait(300)
            mq.cmd('/click left target')
            if not wait(STEP_MS, cursorEmpty) then return 'could not place ' .. e.name .. ' in the trade window' end
            if not wait(i == 1 and OPEN_MS or STEP_MS, tradeOpen) then return 'the trade window is not open' end
            placed[e.name] = (placed[e.name] or 0) + count
            n = n + 1
        end
        msg('Offering %s to %s.', listText(placed), title(receiver))
        press = false
        send(receiver, 'placed', { items = placed, n = n })
        if not wait(STEP_MS * 5, function() return press end) then return 'no go-ahead from ' .. title(receiver) end
        if not tradeOpen() then return 'the trade window closed early' end
        pressTrade()
        if not countsMatch(before.counts, placed, -1) then return 'the trade did not go through' end
        send(receiver, 'given', { left = scan().total })
        return nil
    end

    msg('Ready to trade gems to %s (%s).', title(receiver), listText(scan().counts))
    while running do
        onTick()
        if order and running then
            local o = order
            order, busy = nil, true
            local why = tradeOnce(o.max or MAX_SLOTS)
            if why then
                if mq.TLO.Navigation.Active() == true then mq.cmd('/nav stop') end
                cancelTrade()
                warn('Trade failed: %s.', why)
                send(receiver, 'failed', { why = why, left = scan().total })
            end
            busy, cancelled = false, false
        end
        mq.delay(50)
    end
end

---------------------------------------------------------------------------
-- RECEIVER
---------------------------------------------------------------------------
local function runReceiver()
    local givers, ready, reply = {}, {}, nil     -- reply = last answer of the active giver
    local active, lastAlive = nil, 0
    local start = scan()

    onTick = function()
        while #inbox > 0 do
            local m = table.remove(inbox, 1)
            if m.c.t == 'ready' then ready[m.from] = m.c.total or 0
            elseif m.from == active then reply = m.c end
        end
        if mq.gettime() - lastAlive > ALIVE_MS then
            lastAlive = mq.gettime()
            for _, g in ipairs(givers) do send(g, 'alive') end
        end
        -- Nobody is supposed to be trading right now: not one of ours.
        if not active and tradeOpen() then cancelTrade() end
    end

    if cursorHasItem() and not stowGems() then
        return warn('Put away what is on your cursor first (%s).', mq.TLO.Cursor.Name() or '?')
    end

    -- 1) start everyone
    local skipped = {}
    local function skip(name, why)
        skipped[#skipped + 1] = string.format('%s (%s)', title(name), why)
        warn('Skipping %s: %s.', title(name), why)
    end
    for i = 1, mq.TLO.Group.Members() or 0 do
        local m = mq.TLO.Group.Member(i)
        local name = m.Name()
        if name and lower(name) ~= ME and m.Mercenary() ~= true then
            if m.Offline() == true then skip(name, 'offline')
            elseif m.OtherZone() == true then skip(name, 'in another zone')
            elseif not dannetPeer(name) then skip(name, 'not reachable through MQ2DanNet')
            else
                givers[#givers + 1] = lower(name)
                mq.cmdf('/dex %s /lua run %s give %s', name, SCRIPT, MY_NAME)
            end
        end
    end
    if #givers == 0 then return warn('No group member here can be asked for gems.') end
    msg('Collecting gems from %d group member(s)...', #givers)
    local lastHello = 0
    wait(READY_MS, function()
        local all = true
        local hello = mq.gettime() - lastHello > 1000
        if hello then lastHello = mq.gettime() end
        for _, g in ipairs(givers) do
            if ready[g] == nil then
                all = false
                if hello then send(g, 'hello') end
            end
        end
        return all
    end)

    -- 2) one character at a time
    for _, g in ipairs(givers) do
        if not running then break end
        if ready[g] == nil then
            skip(g, 'did not answer')
        elseif ready[g] == 0 then
            msg('%s has no gems.', title(g))
        else
            msg('%s: %d gem(s) to trade.', title(g), ready[g])
            local left, tries, why, got = ready[g], 0, nil, {}
            active = g
            while running and left > 0 and tries < TRIES do
                cancelTrade()
                local before = scan()
                if before.free == 0 then why = 'no free bag slot on ' .. MY_NAME break end
                reply = nil
                send(g, 'go', { max = math.min(MAX_SLOTS, before.free) })
                wait(PLACE_MS, function() return reply ~= nil end)
                local r = reply
                if r and r.t == 'placed' and tradeOpen() then
                    wait(math.random(PAUSE_MIN_MS, PAUSE_MAX_MS))
                    reply = nil
                    if running and tradeOpen() then
                        send(g, 'press')
                        pressTrade()
                        wait(STEP_MS * 3, function() return reply ~= nil end)
                    end
                    if countsMatch(before.counts, r.items or {}, 1) then
                        for n, c in pairs(r.items) do got[n] = (got[n] or 0) + c end
                        tries, why = 0, nil
                        left = reply and reply.left or 0
                    else
                        tries, why = tries + 1, (reply and reply.why) or 'the trade did not go through'
                    end
                elseif r and r.t == 'empty' then
                    left = 0
                elseif r and r.t == 'failed' then
                    tries, why = tries + 1, r.why
                else
                    tries, why = tries + 1, r and 'the trade window is not open here' or 'no answer'
                end
                if why then
                    send(g, 'cancel')
                    cancelTrade()
                    warn('%s: %s.', title(g), why)
                    wait(1000)
                end
            end
            active = nil
            if next(got) then ok('Got %s from %s.', listText(got), title(g)) end
            if left > 0 and why then skip(g, string.format('%d gem(s) left: %s', left, why)) end
        end
        send(g, 'bye')
    end

    -- 3) done
    local now, gained = scan(), {}
    for _, n in ipairs(GEMS) do gained[n] = (now.counts[n] or 0) - (start.counts[n] or 0) end
    ok('%s. Received %s.', running and 'Done' or 'Stopped', listText(gained))
    if #skipped > 0 then warn('Not finished: %s.', table.concat(skipped, '; ')) end
    active = nil
    for _, g in ipairs(givers) do send(g, 'bye') end
    cancelTrade()
end

---------------------------------------------------------------------------
-- START
---------------------------------------------------------------------------
mq.bind('/gemtrade', function(arg)
    if lower(arg) == 'stop' or lower(arg) == 'quit' then running = false
    else msg('/gemtrade stop stops trading.') end
end)

local args = { ... }
local first = lower(args[1])
if mq.TLO.MacroQuest.GameState() ~= 'INGAME' then
    warn('Not in game.')
elseif first == 'give' and args[2] then
    runGiver(args[2])
    if tradeOpen() or cursorHasItem() then cancelTrade() end
elseif first ~= '' and first ~= ME then
    if not groupMember(first) then
        warn('%s is not in your group.', title(first))
    elseif not dannetPeer(first) then
        warn('%s cannot be reached through MQ2DanNet.', title(first))
    else
        mq.cmdf('/dex %s /lua run %s', title(first), SCRIPT)
        ok('Started on %s: the group trades its gems there.', title(first))
    end
elseif (mq.TLO.Group.Members() or 0) == 0 then
    warn('You are not in a group.')
else
    runReceiver()
end

mq.delay(200)                  -- let the last messages go out
mq.unbind('/gemtrade')
actor:unregister()
