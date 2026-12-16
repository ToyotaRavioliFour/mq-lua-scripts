--[[
    groupinvite - Invite DanNet peers to your group and have each one accept
                  remotely via DanNet (only for invites this script sent).

    Usage:
      /lua run groupinvite                 open the UI (pick peers, click Invite)
      /lua run groupinvite Name1 Name2 ... headless: invite exactly those characters (max 5)

      /groupinvite        toggle the window
      /groupinvite quit   stop the script (closing the window also stops it)

    UI: select in-zone peers and click Invite Selected, or select group members and
    click Disband Selected (DanNet peers are told /dex <peer> /disband; non-DanNet
    members are targeted and removed with a leader /disband).

    How the accept works (per character, driven by a state machine in the main loop):
      1. We send `/invite <Name>`.
      2. We ask that peer over DanNet whether it now holds a pending invite
         (`/dquery <peer> -q Me.Invited`).
      3. Only when it answers TRUE do we send `/dex <peer> /invite` to that one
         character, which accepts the pending invite. If DanNet never answers
         (after one retry) the character is marked failed and nothing is sent,
         so a peer can never end up inviting its own target. Nothing is configured
         on the peers; no auto-accept is left behind.
]]

local mq    = require('mq')
local ImGui = require('ImGui')

local args = { ... }

local PREFIX          = '\at[GroupInvite]\ax '
local MAX_INVITES     = 5      -- EQ group is 6 including me
local JOIN_TIMEOUT    = 5000   -- ms to wait for the character to show up in my group
local INVITED_TIMEOUT = 3000   -- ms to keep asking the peer for a pending invite
local QUERY_TIMEOUT   = 1000   -- ms to wait for one /dquery answer
local QUERY_GAP       = 250    -- ms between /dquery attempts
local REFRESH_MS      = 2000   -- UI data refresh interval
local LOG_MAX         = 200

local headless = #args > 0

-- ── state ─────────────────────────────────────────────────────────────────────

local running    = true
local showUI     = not headless
local log        = {}           -- { text, r, g, b }
local rows       = {}           -- cached peer rows for the UI
local selected   = {}           -- lowercased name -> true
local jobStatus  = {}           -- lowercased name -> { text, r, g, b }
local env        = { ingame = false, dannet = false, leaderOk = true, leader = nil, slots = 0 }
local lastRefresh = 0

local queue      = {}           -- pending jobs
local job        = nil          -- active job
local gapUntil   = 0            -- random pause between characters
local busy       = false        -- a batch is running
local abortReq   = false
local inviteReq  = false        -- set by the UI, consumed by the main loop
local disbandReq = false        -- set by the UI, consumed by the main loop
local needRefresh = false       -- main loop should refresh rows now
local batch      = nil          -- { joined, failed, skippedNoSlot, ... }

-- ── output ────────────────────────────────────────────────────────────────────

local COLORS = {
    info = { 0.85, 0.85, 0.85 },
    good = { 0.30, 0.90, 0.30 },
    warn = { 0.95, 0.80, 0.20 },
    bad  = { 0.95, 0.30, 0.30 },
}
local CHAT = { info = '', good = '\ag', warn = '\ay', bad = '\ar' }

local function msg(kind, fmt, ...)
    local text = string.format(fmt, ...)
    printf('%s%s%s\ax', PREFIX, CHAT[kind] or '', text)
    local c = COLORS[kind] or COLORS.info
    log[#log + 1] = { text = text, r = c[1], g = c[2], b = c[3] }
    if #log > LOG_MAX then table.remove(log, 1) end
end

local function setStatus(name, kind, text)
    local c = COLORS[kind] or COLORS.info
    jobStatus[name:lower()] = { text = text, r = c[1], g = c[2], b = c[3] }
end

-- ── helpers ───────────────────────────────────────────────────────────────────

-- DanNet arrays are '|' joined; FrontDelim decides whether a leading '|' exists,
-- so split and drop empties.
local function split(list)
    local out = {}
    if type(list) ~= 'string' then return out end
    for field in string.gmatch(list, '[^|]+') do out[#out + 1] = field end
    return out
end

-- DanNet peer names are "char" (FullNames off) or "<server>_<char>" (FullNames on),
-- lowercased. EQ character names never contain '_', so the character is whatever
-- follows the last '_'.
local function charName(peer)
    return (peer:match('([^_]+)$') or peer):lower()
end

local function titleCase(s)
    return (s:gsub('^%l', string.upper))
end

local function myName()
    return (mq.TLO.Me.CleanName() or ''):lower()
end

-- Lowercased names currently in my group (excluding me).
local function groupNames()
    local names = {}
    local count = mq.TLO.Group.Members() or 0
    for i = 1, count do
        local n = mq.TLO.Group.Member(i).Name()
        if n then names[n:lower()] = true end
    end
    return names
end

local function inGroup(name)
    return groupNames()[name:lower()] == true
end

local function openSlots()
    return MAX_INVITES - (mq.TLO.Group.Members() or 0)
end

-- Returns the spawn of a PC in my zone, or nil.
local function zoneSpawn(name)
    local s = mq.TLO.Spawn('pc =' .. name)
    if s() and (s.ID() or 0) > 0 then return s end
    return nil
end

-- Ordered peer list: { char = lowercased name, peer = DanNet name }, excluding me.
local function dannetPeers()
    local out, seen, me = {}, {}, myName()
    for _, peer in ipairs(split(mq.TLO.DanNet.Peers())) do
        local c = charName(peer)
        if c ~= me and not seen[c] then
            seen[c] = true
            out[#out + 1] = { char = c, peer = peer }
        end
    end
    return out
end

-- Not grouped, or grouped and I am the leader.
local function leaderCheck()
    if not mq.TLO.Me.Grouped() then return true, nil end
    local leader = mq.TLO.Group.Leader.Name()
    return (leader or ''):lower() == myName(), leader
end

local function refreshEnv()
    env.ingame = mq.TLO.EverQuest.GameState() == 'INGAME'
    env.dannet = mq.TLO.Plugin('MQ2DanNet').IsLoaded() == true
    if env.ingame then
        env.leaderOk, env.leader = leaderCheck()
        env.slots = openSlots()
    end
end

-- ── DanNet query (non-blocking pieces) ────────────────────────────────────────

local QUERY = 'Me.Invited'

local function queryReceived(peer)
    local q = mq.TLO.DanNet(peer).Q(QUERY)
    return (q and q.Received and q.Received()) or 0
end

local function queryValue(peer)
    local v = tostring(mq.TLO.DanNet(peer).Q(QUERY)() or ''):upper()
    if v == 'TRUE' then return true end
    if v == 'FALSE' then return false end
    return nil
end

-- ── invite state machine ──────────────────────────────────────────────────────
-- job phases: start -> query_send -> query_wait (-> query_pause -> query_send ...)
--             -> wait_join -> done

local function finishJob(ok, reason)
    local t = job
    job = nil
    if ok and t.kind == 'disband' then
        batch.removed[#batch.removed + 1] = t.name
        batch.removedSet[t.name:lower()] = true
        setStatus(t.name, 'good', 'Removed')
        msg('good', '%s removed from the group.', t.name)
    elseif ok then
        batch.joined[#batch.joined + 1] = t.name
        setStatus(t.name, 'good', 'Joined')
        msg('good', '%s joined.', t.name)
    else
        batch.failed[#batch.failed + 1] = string.format('%s (%s)', t.name, reason)
        setStatus(t.name, 'bad', 'Failed: ' .. reason)
        msg('bad', '%s failed: %s', t.name, reason)
    end
    if #queue > 0 then gapUntil = mq.gettime() + math.random(250, 600) end
end

-- Disband job phases:
--   DanNet peer:     d_start -> (/dex <peer> /disband) -> wait_leave
--   non-DanNet (I lead): d_start -> (/target id) -> d_target_wait -> (/disband) -> wait_leave
local TARGET_TIMEOUT = 2000

local function stepDisband(t, now)
    if t.phase == 'd_start' then
        if t.name:lower() == myName() then
            return finishJob(false, 'that is you')
        end
        if not inGroup(t.name) then
            return finishJob(true)   -- already gone
        end
        if t.peer then
            -- The member leaves on its own; works whether or not I lead.
            setStatus(t.name, 'warn', 'Leaving...')
            msg('info', 'Telling %s to leave the group ...', t.name)
            mq.cmdf('/dex %s /disband', t.peer)
            t.leaveDeadline = now + JOIN_TIMEOUT
            t.phase = 'wait_leave'
            return
        end
        -- Not a DanNet peer: only the leader can remove them, by targeting them.
        local ok = leaderCheck()
        if not (ok and mq.TLO.Me.Grouped()) then
            return finishJob(false, 'not a DanNet peer and I am not the leader')
        end
        local s = zoneSpawn(t.name)
        if not s then
            return finishJob(false, 'not a DanNet peer and not in zone (cannot target)')
        end
        t.spawnId = s.ID()
        setStatus(t.name, 'warn', 'Targeting...')
        mq.cmdf('/target id %d', t.spawnId)
        t.targetDeadline = now + TARGET_TIMEOUT
        t.phase = 'd_target_wait'

    elseif t.phase == 'd_target_wait' then
        local tid = mq.TLO.Target.ID() or 0
        if tid == t.spawnId then
            -- Re-verify right before /disband: a leader /disband without a valid
            -- group-member target would make ME leave the group.
            local tname = (mq.TLO.Target.CleanName() or ''):lower()
            if tname ~= t.name:lower() or tname == myName() or not inGroup(t.name) then
                return finishJob(false, 'target check failed')
            end
            setStatus(t.name, 'warn', 'Removing...')
            msg('info', 'Removing %s from the group (leader /disband) ...', t.name)
            mq.cmd('/disband')
            t.leaveDeadline = now + JOIN_TIMEOUT
            t.phase = 'wait_leave'
        elseif now >= t.targetDeadline then
            return finishJob(false, 'could not target')
        end

    elseif t.phase == 'wait_leave' then
        if not inGroup(t.name) then return finishJob(true) end
        if now >= t.leaveDeadline then
            return finishJob(false, 'still in group after timeout')
        end
    end
end

local function stepJob()
    local now = mq.gettime()
    local t = job

    if abortReq then
        return finishJob(false, 'aborted')
    end

    if t.kind == 'disband' then return stepDisband(t, now) end

    if t.phase == 'start' then
        if openSlots() <= 0 then
            job = nil
            batch.noSlot[#batch.noSlot + 1] = t.name
            setStatus(t.name, 'warn', 'Skipped: no slot')
            return
        end
        if inGroup(t.name) then
            job = nil
            batch.alreadyGrouped[#batch.alreadyGrouped + 1] = t.name
            setStatus(t.name, 'info', 'Already grouped')
            return
        end
        setStatus(t.name, 'warn', 'Inviting...')
        msg('info', 'Inviting %s ...', t.name)
        mq.cmdf('/invite %s', t.name)
        if t.peer then
            t.inviteDeadline = now + INVITED_TIMEOUT
            t.phase = 'query_send'
        else
            msg('warn', '%s is not a DanNet peer; waiting for a manual accept.', t.name)
            t.joinDeadline = now + JOIN_TIMEOUT
            t.phase = 'wait_join'
        end

    elseif t.phase == 'query_send' then
        if inGroup(t.name) then return finishJob(true) end
        t.qBefore = queryReceived(t.peer)
        mq.cmdf('/squelch /dquery "%s" -q %s', t.peer, QUERY)
        t.qDeadline = now + QUERY_TIMEOUT
        t.phase = 'query_wait'

    elseif t.phase == 'query_wait' then
        local answered = queryReceived(t.peer) ~= t.qBefore
        if answered then
            local v = queryValue(t.peer)
            if v == true then
                -- Our invite is pending on that peer: tell only that peer to accept.
                setStatus(t.name, 'warn', 'Accepting...')
                mq.cmdf('/dex %s /invite', t.peer)
                t.joinDeadline = now + JOIN_TIMEOUT
                t.phase = 'wait_join'
                return
            end
            if v == false then t.anyAnswer = true end
        elseif now < t.qDeadline then
            return -- keep waiting for this answer
        end

        -- No TRUE yet: ask again until the window closes.
        if now < t.inviteDeadline then
            t.pauseUntil = now + QUERY_GAP
            t.phase = 'query_pause'
        elseif t.anyAnswer then
            return finishJob(false, 'invite never arrived (already in another group?)')
        elseif not t.retried then
            t.retried = true          -- one more attempt after the window
            t.phase = 'query_send'
        else
            return finishJob(false, 'no DanNet reply')
        end

    elseif t.phase == 'query_pause' then
        if now >= t.pauseUntil then t.phase = 'query_send' end

    elseif t.phase == 'wait_join' then
        if inGroup(t.name) then return finishJob(true) end
        if now >= t.joinDeadline then
            return finishJob(false, t.peer and 'did not join within timeout'
                or 'not a DanNet peer and did not accept')
        end
    end
end

local function list(t) return #t > 0 and table.concat(t, ', ') or 'none' end

local function printSummary()
    msg('info', '---- Summary ----')
    if batch.kind == 'disband' then
        msg('good', 'Removed: %s', list(batch.removed))
        msg('bad',  'Failed: %s', list(batch.failed))
        if #batch.other > 0 then msg('warn', 'Skipped: %s', list(batch.other)) end
        return
    end
    msg('good', 'Joined: %s', list(batch.joined))
    msg('bad',  'Failed: %s', list(batch.failed))
    msg('warn', 'Skipped (not in zone): %s', list(batch.notInZone))
    msg('warn', 'Skipped (already grouped): %s', list(batch.alreadyGrouped))
    msg('warn', 'Skipped (no slot): %s', list(batch.noSlot))
    if #batch.other > 0 then msg('warn', 'Skipped (other): %s', list(batch.other)) end
end

local function newBatch(kind)
    return { kind = kind or 'invite', joined = {}, failed = {}, notInZone = {}, alreadyGrouped = {},
        noSlot = {}, other = {}, removed = {}, removedSet = {} }
end

-- Build disband jobs from selected rows (only those currently in my group).
local function startDisband(selRows)
    batch = newBatch('disband')
    abortReq = false
    queue = {}
    local me = myName()
    for _, r in ipairs(selRows) do
        if r.char == me then
            batch.other[#batch.other + 1] = r.name .. ' (that is you)'
        elseif r.inGroup then
            queue[#queue + 1] = { kind = 'disband', name = r.name, peer = r.peer, phase = 'd_start' }
            setStatus(r.char, 'info', 'Queued')
        end
    end
    if #queue > 0 then
        msg('info', 'Removing %d member(s) from the group.', #queue)
        busy = true
    else
        printSummary()
    end
end

-- Build jobs from an ordered list of lowercased names. peerByChar maps to DanNet names.
local function startBatch(names, peerByChar)
    batch = newBatch()
    abortReq = false
    local current = groupNames()
    local slots = openSlots()
    local me = myName()
    queue = {}
    for _, c in ipairs(names) do
        if c == me then
            batch.other[#batch.other + 1] = c .. ' (that is you)'
        elseif current[c] then
            batch.alreadyGrouped[#batch.alreadyGrouped + 1] = c
        else
            local s = zoneSpawn(c)
            if not s then
                batch.notInZone[#batch.notInZone + 1] = c
                setStatus(c, 'warn', 'Skipped: not in zone')
            elseif #queue >= slots then
                batch.noSlot[#batch.noSlot + 1] = s.CleanName()
                setStatus(c, 'warn', 'Skipped: no slot')
            else
                queue[#queue + 1] = { name = s.CleanName(), peer = peerByChar[c], phase = 'start' }
                setStatus(c, 'info', 'Queued')
            end
        end
    end
    if #queue > 0 then
        msg('info', 'Inviting %d character(s), %d open slot(s).', #queue, slots)
        if #batch.noSlot > 0 then msg('warn', 'No slot for: %s', list(batch.noSlot)) end
        busy = true
    else
        printSummary()
    end
end

-- One tick of the batch runner. Called only from the main loop.
local function runBatch()
    if not busy then return end
    if job then return stepJob() end
    if abortReq then
        for _, t in ipairs(queue) do
            batch.failed[#batch.failed + 1] = t.name .. ' (aborted)'
            setStatus(t.name, 'bad', 'Failed: aborted')
        end
        queue = {}
        msg('warn', 'Aborted.')
    end
    if #queue == 0 then
        busy = false
        printSummary()
        if batch.kind == 'disband' then
            for c in pairs(batch.removedSet) do selected[c] = nil end
        end
        needRefresh = true
        return
    end
    if mq.gettime() < gapUntil then return end
    job = table.remove(queue, 1)
end

-- ── UI data refresh (main loop only) ──────────────────────────────────────────

local function refreshRows()
    refreshEnv()
    local newRows = {}
    if env.ingame and env.dannet then
        local grp = groupNames()
        local me = myName()
        local iLead = mq.TLO.Me.Grouped() and env.leaderOk
        local seen = {}
        for _, p in ipairs(dannetPeers()) do
            seen[p.char] = true
            local r = { char = p.char, peer = p.peer, name = titleCase(p.char) }
            local s = zoneSpawn(p.char)
            if s then
                r.name = s.CleanName() or r.name
                r.distance = s.Distance()
            end
            if grp[p.char] then
                r.status = 'In group'
                r.inGroup = true
                r.selectable = true     -- can be told to leave via DanNet
            elseif s then
                r.status = 'In zone'
                r.eligible = true
                r.selectable = true
            else
                r.status = 'Other zone'
            end
            newRows[#newRows + 1] = r
        end
        -- group members that are not DanNet peers (shown so the user can see them)
        for i = 1, (mq.TLO.Group.Members() or 0) do
            local m = mq.TLO.Group.Member(i)
            local n = m.Name()
            local c = n and n:lower()
            if c and c ~= me and not seen[c] then
                seen[c] = true
                local merc = m.Mercenary() == true
                local r = { char = c, name = n, inGroup = true }
                r.status = merc and 'In group (merc)' or 'In group (no DanNet)'
                local s = zoneSpawn(n)
                if s then r.distance = s.Distance() end
                -- removal needs me as leader and a targetable PC in zone
                r.selectable = (not merc) and iLead and s ~= nil
                newRows[#newRows + 1] = r
            end
        end
    end
    rows = newRows
    -- keep selections by name, drop the ones that are no longer selectable
    local keep = {}
    for _, r in ipairs(rows) do
        if r.selectable and selected[r.char] then keep[r.char] = true end
    end
    selected = keep
end

-- Selected rows in table order: all, invite-eligible, and in-group.
local function selection()
    local all, inv, dis = {}, {}, {}
    for _, r in ipairs(rows) do
        if selected[r.char] then
            all[#all + 1] = r
            if r.eligible then inv[#inv + 1] = r end
            if r.inGroup then dis[#dis + 1] = r end
        end
    end
    return all, inv, dis
end

local function beginDisbandFromUI()
    local _, _, dis = selection()
    jobStatus = {}
    startDisband(dis)
end

local function beginInviteFromUI()
    local _, sel = selection()
    local names, peers = {}, {}
    for _, r in ipairs(sel) do
        names[#names + 1] = r.char
        peers[r.char] = r.peer
    end
    jobStatus = {}
    startBatch(names, peers)
end

-- ── ImGui (draw only; no commands, no delays) ─────────────────────────────────

local function colored(c, text)
    ImGui.TextColored(c[1], c[2], c[3], 1.0, '%s', text)
end

local function drawUI()
    if not showUI then return end

    ImGui.SetNextWindowSize(620, 480, ImGuiCond.FirstUseEver)
    local open, draw = ImGui.Begin('Group Invite##groupinvite', true)
    if not open then
        running = false
        ImGui.End()
        return
    end
    if not draw then
        ImGui.End()
        return
    end

    -- pre-check messages
    local blocked = false          -- nothing works
    local inviteBlocked = false    -- invites only
    if not env.ingame then
        colored(COLORS.bad, 'Not in game.')
        blocked = true
    end
    if not env.dannet then
        colored(COLORS.bad, 'MQ2DanNet is not loaded. Load it with /plugin mq2dannet.')
        blocked = true
    end
    if env.ingame and not env.leaderOk then
        colored(COLORS.bad, string.format('You are grouped but not the leader (leader: %s). Invites disabled.',
            env.leader or 'unknown'))
        inviteBlocked = true
    end

    local slots = env.slots or 0
    ImGui.Text('Open slots: %d / %d', math.max(slots, 0), MAX_INVITES)

    local _, sel, dis = selection()
    if #sel > slots and slots >= 0 then
        local skip = {}
        for i = math.max(slots, 0) + 1, #sel do skip[#skip + 1] = sel[i].name end
        colored(COLORS.warn, string.format('%d selected but only %d slot(s): %s will be skipped.',
            #sel, math.max(slots, 0), table.concat(skip, ', ')))
    end

    -- buttons
    ImGui.BeginDisabled(busy or blocked)
    if ImGui.Button('Select all in zone') then
        for _, r in ipairs(rows) do
            if r.eligible then selected[r.char] = true end
        end
    end
    ImGui.SameLine()
    if ImGui.Button('Clear') then selected = {} end
    ImGui.SameLine()
    ImGui.EndDisabled()

    ImGui.BeginDisabled(busy or blocked or inviteBlocked or #sel == 0 or slots <= 0)
    if ImGui.Button(string.format('Invite Selected (%d)###invite', #sel)) then
        inviteReq = true
    end
    ImGui.EndDisabled()

    ImGui.SameLine()
    ImGui.BeginDisabled(busy or blocked or #dis == 0)
    if ImGui.Button(string.format('Disband Selected (%d)###disband', #dis)) then
        disbandReq = true
    end
    ImGui.EndDisabled()

    if busy then
        ImGui.SameLine()
        ImGui.BeginDisabled(abortReq)
        if ImGui.Button('Abort') then abortReq = true end
        ImGui.EndDisabled()
    end

    ImGui.Separator()

    -- peer table
    local flags = bit32.bor(ImGuiTableFlags.Borders, ImGuiTableFlags.RowBg, ImGuiTableFlags.ScrollY)
    if ImGui.BeginTable('##peers', 5, flags, 0, 200) then
        ImGui.TableSetupColumn('', ImGuiTableColumnFlags.WidthFixed, 24)
        ImGui.TableSetupColumn('Name', ImGuiTableColumnFlags.WidthStretch)
        ImGui.TableSetupColumn('Status', ImGuiTableColumnFlags.WidthFixed, 140)
        ImGui.TableSetupColumn('Dist', ImGuiTableColumnFlags.WidthFixed, 50)
        ImGui.TableSetupColumn('Progress', ImGuiTableColumnFlags.WidthStretch)
        ImGui.TableHeadersRow()
        for _, r in ipairs(rows) do
            ImGui.PushID(r.char)
            ImGui.TableNextRow()

            ImGui.TableNextColumn()
            ImGui.BeginDisabled(busy or not r.selectable)
            local v, pressed = ImGui.Checkbox('##sel', selected[r.char] == true)
            if pressed then selected[r.char] = v or nil end
            ImGui.EndDisabled()

            ImGui.TableNextColumn()
            ImGui.Text('%s', r.name)

            ImGui.TableNextColumn()
            if r.inGroup then
                colored(COLORS.good, r.status)
            elseif r.status == 'In zone' then
                colored(COLORS.info, r.status)
            else
                colored(COLORS.warn, r.status)
            end

            ImGui.TableNextColumn()
            if r.distance then ImGui.Text('%.0f', r.distance) end

            ImGui.TableNextColumn()
            local st = jobStatus[r.char]
            if st then ImGui.TextColored(st.r, st.g, st.b, 1.0, '%s', st.text) end

            ImGui.PopID()
        end
        ImGui.EndTable()
    end
    if #rows == 0 and env.dannet then
        ImGui.TextDisabled('No DanNet peers connected.')
    end

    -- log
    ImGui.Separator()
    ImGui.Text('Log')
    ImGui.BeginChild('##log', 0, 0, ImGuiChildFlags.Borders)
    local atBottom = ImGui.GetScrollY() >= ImGui.GetScrollMaxY()
    for _, l in ipairs(log) do
        ImGui.TextColored(l.r, l.g, l.b, 1.0, '%s', l.text)
    end
    if atBottom then ImGui.SetScrollHereY(1.0) end
    ImGui.EndChild()

    ImGui.End()
end

-- ── startup ───────────────────────────────────────────────────────────────────

math.randomseed(os.time())

mq.bind('/groupinvite', function(arg)
    if arg and arg:lower() == 'quit' then
        running = false
    else
        showUI = not showUI
    end
end)

if headless then
    -- Command-line mode: same pre-checks and flow, no window.
    refreshEnv()
    local err
    if not env.ingame then
        err = 'You must be in game.'
    elseif not env.dannet then
        err = 'MQ2DanNet plugin is required but not loaded.'
    elseif not env.leaderOk then
        err = string.format('You are grouped but not the group leader (leader: %s).', env.leader or 'unknown')
    end
    if err then
        msg('bad', '%s', err)
        mq.unbind('/groupinvite')
        return
    end

    local peerByChar = {}
    for _, p in ipairs(dannetPeers()) do peerByChar[p.char] = p.peer end
    local names, seen = {}, {}
    for _, a in ipairs(args) do
        local c = charName(a)
        if not seen[c] then
            seen[c] = true
            names[#names + 1] = c
        end
    end
    if openSlots() <= 0 then msg('warn', 'Your group is full; nothing to do.') end
    startBatch(names, peerByChar)
    while running and busy do
        runBatch()
        mq.delay(50)
    end
    mq.unbind('/groupinvite')
    return
end

-- UI mode
mq.imgui.init('groupinvite', drawUI)
refreshRows()
lastRefresh = mq.gettime()
msg('info', 'Window open. /groupinvite toggles it, /groupinvite quit stops the script.')

while running do
    if inviteReq then
        inviteReq = false
        refreshRows()       -- re-validate right before inviting
        if not busy and env.dannet and env.leaderOk and env.slots > 0 then
            beginInviteFromUI()
        end
    end

    if disbandReq then
        disbandReq = false
        refreshRows()       -- re-validate right before disbanding
        if not busy and env.dannet then
            beginDisbandFromUI()
        end
    end

    if needRefresh then
        needRefresh = false
        refreshRows()
        lastRefresh = mq.gettime()
    end

    runBatch()

    if mq.gettime() - lastRefresh >= REFRESH_MS then
        refreshRows()
        lastRefresh = mq.gettime()
    end

    mq.delay(50)
end

mq.unbind('/groupinvite')
msg('info', 'Stopped.')
