--[[
    cointrade - You and everyone in your group hand all carried coin to one character.

    Usage:
        /lua run cointrade          target the character that should receive the coin first
        /lua run cointrade <Name>   or name it
        /cointrade stop             stop everyone

    What happens:
        1. The receiver must be one of your own characters (connected through MQ2DanNet), in this
           zone. It does not have to be in the group. Anyone else is refused.
        2. This character and every group member in the zone hand over all platinum, gold, silver
           and copper they carry, one character at a time. Coin in the bank is never touched.
        3. A character runs next to the receiver if it is at most MAX_DISTANCE away; further away
           it is skipped.
        4. The receiver compares the amounts shown in the trade window with what was offered before
           it presses Trade.

    Needs MQ2DanNet (to start the others), MQ2Nav (to move) and the characters on one PC.

    Internal (sent through /dex):
        /lua run cointrade take <Starter> <Name,Name,...>    run the receiver
        /lua run cointrade give <Receiver>                   run a giver
]]

local mq     = require('mq')
local actors = require('actors')

---------------------------------------------------------------------------
-- SETTINGS
---------------------------------------------------------------------------
local MAX_DISTANCE = 100     -- a character further away than this does not move and is skipped
local NEXT_TO      = 10      -- "next to" the receiver: stop this close
local TRADE_RANGE  = 15      -- must be within this to trade
local MAX_TRADES   = 10      -- most trades with one character (normally one is enough)
local TRIES        = 2       -- failed trades before moving on to the next character
local READY_MS     = 12000   -- wait for the started characters to answer
local STEP_MS      = 3000    -- cursor / target / window changes
local PICKUP_MS      = 12000   -- keep trying to pick up the first coin of a trade
local PICKUP_MORE_MS = 6000    -- ... and the others, before trading without them
local OPEN_MS      = 8000    -- trade window opening
local NAV_MS       = 45000
local PLACE_MS     = 110000  -- receiver: wait for a character to run over and place its coin
local DONE_MS      = 20000   -- trade window closing after Trade was pressed
local ALIVE_MS     = 3000    -- receiver -> everyone: still here
local LOST_MS      = 30000   -- a giver stops after this long without word from the receiver
local PAUSE_MIN_MS = 750     -- random pause before pressing Trade
local PAUSE_MAX_MS = 1500

-- In the game's window files: IW_Money0..3 (inventory), TRDW_MyMoney0..3 and TRDW_HisMoney0..3.
local COINS = { 'Platinum', 'Gold', 'Silver', 'Copper' }

---------------------------------------------------------------------------
-- HELPERS
---------------------------------------------------------------------------
local SCRIPT = 'cointrade'
local PREFIX = '\at[CoinTrade]\ax '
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

local function tradeOpen() return mq.TLO.Window('TradeWnd').Open() == true end
local function quantityOpen() return mq.TLO.Window('QuantityWnd').Open() == true end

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
local onStop = function() running = false end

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

-- One of my own characters (connected through DanNet)?
local function dannetPeer(name)
    if mq.TLO.Plugin('MQ2DanNet').IsLoaded() ~= true then return false end
    for field in (mq.TLO.DanNet.Peers() or ''):gmatch('[^|]+') do
        if lower(field:match('([^_]+)$') or field) == lower(name) then return true end
    end
    return false
end

-- Carried coin only, never the bank. { [1] = platinum, ... [4] = copper }
local function purse()
    local p = {}
    for i, c in ipairs(COINS) do p[i] = tonumber(mq.TLO.Me[c]() or 0) or 0 end
    return p
end
local function cursorCoin(i) return tonumber(mq.TLO.Me['Cursor' .. COINS[i]]() or 0) or 0 end
local function cursorHasCoin()
    for i = 1, #COINS do if cursorCoin(i) > 0 then return true end end
    return false
end

local function total(p)
    local n = 0
    for i = 1, #COINS do n = n + (p[i] or 0) end
    return n
end

local function coinText(p)
    local parts = {}
    for i, c in ipairs(COINS) do
        if (p[i] or 0) > 0 then parts[#parts + 1] = string.format('%d %s', p[i], c:lower()) end
    end
    return #parts > 0 and table.concat(parts, ', ') or 'no coin'
end

-- Amount shown on a money button of the trade window, or nil when it cannot be read.
local function shown(side, i)
    local txt = mq.TLO.Window('TradeWnd').Child('TRDW_' .. side .. 'Money' .. (i - 1)).Text()
    local digits = txt and tostring(txt):gsub('%D', '') or ''
    return tonumber(digits)
end
-- First coin whose shown amount is readable and differs from what was agreed (text), or nil.
local function shownWrong(side, offered)
    for i, c in ipairs(COINS) do
        local n = shown(side, i)
        if n and n ~= (offered[i] or 0) then
            return string.format('the trade window shows %d %s instead of %d', n, c:lower(), offered[i] or 0)
        end
    end
    return nil
end

local function clickMoney(i)
    mq.cmdf('/nomodkey /notify InventoryWindow IW_Money%d leftmouseup', i - 1)
end

-- Put coin on the cursor back into the purse.
local function stowCoin()
    for i = 1, #COINS do
        if cursorCoin(i) > 0 then
            clickMoney(i)
            mq.delay(STEP_MS, function() return cursorCoin(i) == 0 end)
        end
    end
    if cursorHasCoin() then
        mq.cmd('/autoinventory')
        mq.delay(STEP_MS, function() return not cursorHasCoin() end)
    end
    return not cursorHasCoin()
end

local function cancelTrade()
    if tradeOpen() then
        mq.cmd('/notify TradeWnd TRDW_Cancel_Button leftmouseup')
        mq.delay(STEP_MS, function() return not tradeOpen() end)
        mq.delay(300)
    end
    if cursorHasCoin() and not stowCoin() then warn('Coin is still on the cursor - put it away by hand.') end
end

local function pressTrade()
    mq.cmd('/notify TradeWnd TRDW_Trade_Button leftmouseup')
    if not wait(DONE_MS, function() return not tradeOpen() end) then cancelTrade() end
    mq.delay(300)
end

-- Wait a moment for the purse to update. test(now, i) must hold for every coin that was offered.
local function purseShows(offered, test)
    local function all()
        local now = purse()
        for i = 1, #COINS do
            if (offered[i] or 0) > 0 and not test(now[i], i) then return false end
        end
        return true
    end
    local t = mq.gettime() + STEP_MS
    while mq.gettime() < t do
        if all() then return true end
        mq.delay(100)
    end
    return all()
end

---------------------------------------------------------------------------
-- GIVER
---------------------------------------------------------------------------
local function runGiver(receiver)
    local busy, order, press, cancelled = false, nil, false, false
    local lastWord = mq.gettime()
    receiver = lower(receiver)

    onTick = function()
        while #inbox > 0 do
            local m = table.remove(inbox, 1)
            local t = m.c.t
            -- Another receiver among my own characters may take over while I am idle.
            if t == 'hello' and not busy and m.from ~= receiver and dannetPeer(m.from) then receiver = m.from end
            if m.from == receiver then
                lastWord = mq.gettime()
                if t == 'hello' and not busy then send(receiver, 'ready', { coin = purse() })
                elseif t == 'go' then order, cancelled = m.c, false
                elseif t == 'press' then press = true
                elseif t == 'cancel' then cancelled, order = true, nil
                elseif t == 'bye' then
                    if m.c.text then ok('%s', m.c.text) end
                    running = false
                end
            end
        end
        if mq.gettime() - lastWord > LOST_MS then
            warn('No word from %s - stopping.', title(receiver))
            running = false
        end
    end
    stopWait = function() return not running or cancelled end
    onStop = function()
        send(receiver, 'stop')
        running = false
    end

    -- Stand next to the receiver. Returns its spawn id, or nil and the reason.
    local function goTo()
        if not dannetPeer(receiver) then return nil, title(receiver) .. ' is not one of your characters' end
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

    local function closeQuantity()
        if quantityOpen() then
            mq.TLO.Window('QuantityWnd').DoClose()
            mq.delay(STEP_MS, function() return not quantityOpen() end)
        end
    end

    -- All coin of one kind onto the cursor. The game sometimes ignores the click on the coin or on
    -- Accept (mostly while a trade is open), so both are repeated until the coin is there.
    -- Returns the amount picked up, or 0 and what went wrong.
    local function pickUp(i, amount, ms)
        local inv = mq.TLO.Window('InventoryWindow')
        local box = mq.TLO.Window('QuantityWnd').Child('QTYW_SliderInput')
        local function got() return cursorCoin(i) > 0 end
        local function full() return tonumber(box.Text()) == amount end
        local deadline, why = mq.gettime() + ms, 'stopped'
        while mq.gettime() < deadline and not got() and not stopWait() do
            if not quantityOpen() then
                if inv.Open() ~= true then
                    inv.DoOpen()
                    wait(1000, function() return inv.Open() == true end)
                    wait(200)
                end
                clickMoney(i)
                wait(1500, function() return quantityOpen() or got() end)
                why = 'the click on it was ignored'
            end
            if quantityOpen() and not got() then
                wait(250)                               -- pressing Accept at once can be ignored
                if not full() then
                    mq.cmdf('/notify QuantityWnd QTYW_Slider newvalue %d', amount)
                    if not wait(500, full) then
                        box.SetText(tostring(amount))
                        wait(500, full)
                    end
                end
                mq.cmd('/nomodkey /notify QuantityWnd QTYW_Accept_Button leftmouseup')
                wait(1500, got)
                why = quantityOpen() and 'Accept was ignored' or 'it did not reach the cursor'
            end
        end
        if got() then return cursorCoin(i) end
        closeQuantity()
        return 0, why
    end

    -- One trade. Returns the reason when it failed.
    local function tradeOnce()
        if (mq.TLO.Cursor.ID() or 0) > 0 then return (mq.TLO.Cursor.Name() or 'an item') .. ' is on the cursor' end
        cancelTrade()
        if cursorHasCoin() then return 'coin is stuck on the cursor' end
        local before = purse()
        if total(before) == 0 then send(receiver, 'empty') return nil end
        local id, why = goTo()
        if not id then return why end
        mq.TLO.Spawn(id).DoTarget()
        if not wait(STEP_MS, function() return mq.TLO.Target.ID() == id end) then return 'could not target ' .. title(receiver) end

        -- Coin that cannot be added to an open trade stays for the next one: what is already in the
        -- window is traded instead of cancelling everything.
        local placed, opened = { 0, 0, 0, 0 }, false
        for i, c in ipairs(COINS) do
            if before[i] > 0 then
                if opened then wait(500) end
                local n, whyP = pickUp(i, before[i], opened and PICKUP_MORE_MS or PICKUP_MS)
                if cancelled or not running then return 'stopped' end
                if n == 0 then
                    whyP = string.format('could not pick up the %s (%s)', c:lower(), whyP)
                    if not opened then return whyP end
                    warn('%s - it goes into the next trade.', whyP)
                    break
                end
                wait(300)
                -- Coin only ever goes to the receiver.
                if mq.TLO.Target.ID() ~= id or mq.TLO.Target.Type() ~= 'PC' then return 'lost target' end
                if opened and not tradeOpen() then return 'the trade window closed early' end
                mq.cmd('/click left target')
                local function gone() return not cursorHasCoin() end
                if not wait(STEP_MS, gone) then
                    if tradeOpen() then
                        mq.cmdf('/nomodkey /notify TradeWnd TRDW_MyMoney%d leftmouseup', i - 1)
                    end
                    if not wait(STEP_MS, gone) then
                        whyP = 'could not place the ' .. c:lower() .. ' in the trade window'
                        if not opened or not stowCoin() then return whyP end
                        warn('%s - it goes into the next trade.', whyP)
                        break
                    end
                end
                if not wait(opened and STEP_MS or OPEN_MS, tradeOpen) then return 'the trade window did not open' end
                opened = true
                placed[i] = n
            end
        end
        wait(300)
        local wrong = shownWrong('My', placed)
        if wrong then return wrong end
        msg('Offering %s to %s.', coinText(placed), title(receiver))
        press = false
        send(receiver, 'placed', { coin = placed })
        if not wait(STEP_MS * 5, function() return press end) then return 'no go-ahead from ' .. title(receiver) end
        if not tradeOpen() then return 'the trade window closed early' end
        pressTrade()
        if not purseShows(placed, function(now, i) return now < before[i] end) then return 'the trade did not go through' end
        send(receiver, 'given', { left = total(purse()) })
        return nil
    end

    msg('Ready to hand %s to %s.', coinText(purse()), title(receiver))
    while running do
        onTick()
        if order and running then
            order, busy = nil, true
            local invWasOpen = mq.TLO.Window('InventoryWindow').Open() == true
            local why = tradeOnce()
            if why then
                if mq.TLO.Navigation.Active() == true then mq.cmd('/nav stop') end
                closeQuantity()
                cancelTrade()
                warn('Trade failed: %s.', why)
                send(receiver, 'failed', { why = why })
            end
            if not invWasOpen and mq.TLO.Window('InventoryWindow').Open() == true then
                mq.TLO.Window('InventoryWindow').DoClose()
            end
            busy, cancelled = false, false
        end
        mq.delay(50)
    end
end

---------------------------------------------------------------------------
-- RECEIVER
---------------------------------------------------------------------------
-- starter: the character the script was started on (nil = this one); it is already running.
local function runReceiver(givers, starter)
    local ready, reply = {}, nil                 -- reply = last answer of the active giver
    local active, lastAlive = nil, 0
    local isGiver = {}
    for _, g in ipairs(givers) do isGiver[g] = true end

    onTick = function()
        while #inbox > 0 do
            local m = table.remove(inbox, 1)
            if isGiver[m.from] then
                if m.c.t == 'stop' then running = false
                elseif m.c.t == 'ready' then ready[m.from] = total(m.c.coin or {})
                elseif m.from == active then reply = m.c end
            end
        end
        if mq.gettime() - lastAlive > ALIVE_MS then
            lastAlive = mq.gettime()
            for _, g in ipairs(givers) do send(g, 'alive') end
        end
        -- Nobody is supposed to be trading right now: not one of ours.
        if not active and tradeOpen() then cancelTrade() end
    end

    local skipped = {}
    local function skip(name, why)
        skipped[#skipped + 1] = string.format('%s (%s)', title(name), why)
        warn('Skipping %s: %s.', title(name), why)
    end

    -- 1) start everyone
    for _, g in ipairs(givers) do
        if g ~= starter then mq.cmdf('/dex %s /lua run %s give %s', title(g), SCRIPT, MY_NAME) end
    end
    msg('Collecting coin from %d character(s)...', #givers)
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

    -- The window must be with the active giver and show exactly what it says it offers.
    local function checkWindow(g, offered)
        if not tradeOpen() then return 'the trade window is not open here' end
        local who = lower(mq.TLO.Window('TradeWnd').Child('TRDW_OtherName').Text())
        if who ~= '' and who ~= 'null' and not who:find(g, 1, true) then return 'the trade window is with ' .. title(who) end
        return shownWrong('His', offered)
    end

    -- 2) one character at a time
    local gained = { 0, 0, 0, 0 }
    for _, g in ipairs(givers) do
        if not running then break end
        if ready[g] == nil then
            skip(g, 'did not answer')
        elseif ready[g] == 0 then
            msg('%s has no coin.', title(g))
        else
            local done, tries, trades, why, got = false, 0, 0, nil, { 0, 0, 0, 0 }
            active = g
            while running and not done and tries < TRIES do
                cancelTrade()
                local before = purse()
                reply, why = nil, nil
                send(g, 'go')
                wait(PLACE_MS, function() return reply ~= nil end)
                local r = reply
                if r and r.t == 'placed' then
                    local offered = r.coin or {}
                    wait(500)                           -- let the last amount show up here too
                    why = checkWindow(g, offered)
                    if not why then
                        wait(math.random(PAUSE_MIN_MS, PAUSE_MAX_MS))
                        why = running and checkWindow(g, offered) or nil
                    end
                    if running and not why then
                        reply = nil
                        send(g, 'press')
                        pressTrade()
                        wait(STEP_MS * 3, function() return reply ~= nil end)
                        if purseShows(offered, function(now, i) return now >= before[i] + offered[i] end) then
                            for i = 1, #COINS do got[i] = got[i] + (offered[i] or 0) end
                            tries, trades = 0, trades + 1
                            done = not (reply and (reply.left or 0) > 0)
                            if not done and trades >= MAX_TRADES then
                                why, tries = 'still has coin after ' .. trades .. ' trades', TRIES
                            end
                        else
                            why = (reply and reply.why) or 'the trade did not go through'
                        end
                    end
                elseif r and r.t == 'empty' then
                    done = true
                else
                    why = r and (r.why or 'unexpected answer') or 'no answer'
                end
                if why then
                    tries = tries + 1
                    send(g, 'cancel')
                    cancelTrade()
                    warn('%s: %s.', title(g), why)
                    wait(1000)
                end
            end
            active = nil
            if total(got) > 0 then ok('Got %s from %s.', coinText(got), title(g)) end
            for i = 1, #COINS do gained[i] = gained[i] + got[i] end
            if not done and why then skip(g, why) end
        end
        if g ~= starter then send(g, 'bye') end     -- the starter stays to hear the result
    end

    -- 3) done
    local text = string.format('%s. %s received %s.', running and 'Done' or 'Stopped', MY_NAME, coinText(gained))
    if #skipped > 0 then text = text .. ' Skipped: ' .. table.concat(skipped, '; ') .. '.' end
    ok('%s', text)
    active = nil
    for _, g in ipairs(givers) do send(g, 'bye', { text = g == starter and text or nil }) end
    cancelTrade()
end

---------------------------------------------------------------------------
-- STARTER: check the receiver, work out who gives
---------------------------------------------------------------------------
local function start(name)
    if name == '' then
        if mq.TLO.Target.Type() ~= 'PC' then
            return warn('Target the character that should get the coin, or use /lua run %s <Name>.', SCRIPT)
        end
        name = lower(mq.TLO.Target.CleanName())
    end
    if mq.TLO.Plugin('MQ2DanNet').IsLoaded() ~= true then return warn('MQ2DanNet is not loaded.') end
    if name ~= ME then
        if not dannetPeer(name) then
            return warn('%s is not one of your characters on MQ2DanNet - no coin was handed over.', title(name))
        end
        if (mq.TLO.Spawn('pc =' .. title(name)).ID() or 0) == 0 then
            return warn('%s is not in this zone.', title(name))
        end
    end

    local givers = {}
    for i = 1, mq.TLO.Group.Members() or 0 do
        local m = mq.TLO.Group.Member(i)
        local n = lower(m.Name())
        if n ~= '' and n ~= ME and n ~= name and m.Mercenary() ~= true then
            local why = (m.Offline() == true and 'offline') or (m.OtherZone() == true and 'in another zone')
                or (not dannetPeer(n) and 'not one of your characters on MQ2DanNet') or nil
            if why then warn('Skipping %s: %s.', title(n), why) else givers[#givers + 1] = n end
        end
    end

    if name == ME then
        if #givers == 0 then return warn('There is nobody in your group to collect coin from.') end
        return runReceiver(givers, nil)
    end
    givers[#givers + 1] = ME
    mq.cmdf('/dex %s /lua run %s take %s %s', title(name), SCRIPT, MY_NAME, table.concat(givers, ','))
    runGiver(name)
end

mq.bind('/cointrade', function(arg)
    if lower(arg) == 'stop' or lower(arg) == 'quit' then onStop()
    else msg('/cointrade stop stops everyone.') end
end)

local args = { ... }
local first = lower(args[1])
if mq.TLO.MacroQuest.GameState() ~= 'INGAME' then
    warn('Not in game.')
elseif first == 'give' and args[2] then
    runGiver(args[2])
elseif first == 'take' and args[3] then
    local givers = {}
    for n in lower(args[3]):gmatch('%a+') do if n ~= ME then givers[#givers + 1] = n end end
    runReceiver(givers, lower(args[2]))
else
    start(first)
end

if cursorHasCoin() then cancelTrade() end
mq.delay(200)                  -- let the last messages go out
mq.unbind('/cointrade')
actor:unregister()
