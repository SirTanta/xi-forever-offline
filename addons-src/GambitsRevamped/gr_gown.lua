--[[
gr_gown.lua: the window's side of the Gambits engine (Phase 2). Pure Lua, no ImGui.

  * Sends only strings built by gambits_gown_bridge.lua (cmd.*), each one starting with '!gown ', through the rate limited
    queue in gr_transport.lua (one command per second at most, the chat input never interrupted).
  * NO POLLING, and NOTHING at addon load (the player's xi_map.log 2026-11-22: a burst of chat commands at load was rate-limited). The
    engine is first asked when the window opens for the first time (boot: `!gown push on`, one `!gown status machine` for every mate
    and the one player status request), then on Refresh (refresh), on a later open only while the push is not confirmed, and once
    behind a command of its own (followup). The server pushes later changes, so nothing is ever asked on a timer.
  * What is hidden from chat (the echo of our own commands, machine lines, the reply window) is decided by gr_transport.lua
    (tests/ui/test_chat_quiet.py). This module only reads: feed() hands a line to the bridge, never from player chat modes.
  * Never moves, faces, targets or engages your character: it sends nothing but the '!gown ' strings above.
]]

local G = {}
G.VERSION = 2

-- chat modes carrying other players' typing: never parsed (the bridge would accept a spoofed [gown-..] tag)
local PLAYER_CHAT = { [1] = true, [2] = true, [3] = true, [4] = true, [5] = true, [6] = true, [26] = true, [27] = true }

local S = {}

-- deps: { bridge = <module>, tp = <gr_transport instance>, say = fn(text, ok) }
function G.init(deps)
    deps = deps or {}
    S = { B = deps.bridge, tp = deps.tp, say = deps.say or function() end, sent = 0 }
end

function G.set_transport(tp)
    S.tp = tp
end

function G.bridge()
    return S.B
end

-- the status request that follows one of the menu's own change commands, so what the window shows is the engine's answer
function G.followup(text)
    if text:match('^!gown %a+ all') or text:match('^!gown mode ') then
        return '!gown status machine'
    end
    local slot = text:match('^!gown load (%d+)') or text:match('^!gown stop (%d+)') or text:match('^!gown release (%d+)') or text:match('^!gown hold (%d+)')
        or text:match('^!gown row (%d+) ') or text:match('^!gown set (%d+) ') or text:match('^!gown on (%d+)')
    if slot then
        return '!gown status ' .. slot .. ' machine'
    end
    return nil
end

-- queue one bridge built string (and the status request behind a change). false = refused.
local function send(text, front)
    if type(text) ~= 'string' or text:sub(1, 6) ~= '!gown ' or not S.tp then
        return false
    end
    -- your own character's switch and status: always `machine` (the engine answers with [gown-ack] / [gown-status] only, no chat line)
    if text:sub(1, 13) == '!gown player ' and not text:find(' machine$') then
        text = text .. ' machine'
    end
    if not S.tp:enqueue(text, front) then
        return false
    end
    S.sent = S.sent + 1
    local more = G.followup(text)
    if more then
        S.tp:enqueue(more)
    end
    return true
end
G.send = send

-- ask the engine for the rows of every mate (or one mate). One line; never repeated by itself.
function G.refresh(slot)
    if not S.B then return false end
    local text = S.B.cmd.status(slot)
    if not text then return false end
    if not text:find(' machine$') then text = text .. ' machine' end
    local ok = send(text)
    if ok and slot == nil then S.ka_retried = nil end      -- the whole roster was asked: the refill after a retried push is not needed
    if slot == nil and S.B.cmd.player_status then
        send(S.B.cmd.player_status()) -- the bridge keeps your own character's state too (one line, like the mates)
    end
    return ok
end

-- the window was just opened (closed -> open edge only): the first open boots (push on + one status request); a later open asks
-- again only while the engine has not confirmed the push (with the push on, every change arrives by itself)
function G.on_open()
    if not S.booted then
        return G.boot()
    end
    if S.B and S.B.push == true then
        return false
    end
    return G.refresh()
end

-- quiet = true: `... machine`, the engine answers with the ack only (no chat line)
function G.load(slot, tier, quiet)
    local text = S.B.cmd.load(slot, tier)
    if text and quiet then text = text .. ' machine' end
    return text and send(text) or false
end

-- `machine`: the engine answers with its [gown-ack] lines only (the window says the outcome; no chat line)
function G.load_all(tier)
    local text = S.B and S.B.cmd.load_all and S.B.cmd.load_all(tier)
    return text and send(text .. ' machine') or false
end

-- the recall Activate Gambits Revamped needs (a mate called before the load stays with Squads until she is called again): only '!squad dismiss'
-- and '!squad call all', through the same quiet queue (own echo hidden). Never '!squad reapply'.
local SQUAD_LINES = { ['!squad dismiss'] = true, ['!squad call all'] = true }
function G.squad(text)
    if not SQUAD_LINES[text] or not S.tp then
        return false
    end
    if not S.tp:enqueue(text) then
        return false
    end
    S.sent = S.sent + 1
    return true
end

-- the newest `slot=all` summary ack ({ cmd, ok, loaded, skipped, failed, out, needs_call, at }) and the newest slotless error
function G.all_ack()
    return S.B and S.B.all_ack or nil
end

-- how many answers (ack or refusal) to a bulk load have arrived; the n-th answer belongs to the n-th bulk load sent
function G.load_seq()
    return S.B and S.B.load_seq or 0
end

function G.last_error()
    return S.B and S.B.last_error or nil
end

-- drop the unsent lines of an Activate run (the loads, the recall and the call); lines already sent stay sent and are reconciled by status
function G.cancel_activate()
    if not (S.tp and S.tp.cancel) then return 0 end
    local bulk = 0
    local n = S.tp:cancel(function(t)
        if t:match('^!gown load all') then bulk = bulk + 1 end
        return t:match('^!gown load') ~= nil or t == '!squad dismiss' or t == '!squad call all'
    end)
    return n, bulk   -- bulk: how many bulk loads never left the queue (they will get no answer)
end

-- queued and not yet sent (the flow waits for an empty queue before it starts its timers)
function G.pending()
    return (S.tp and S.tp.pending and S.tp:pending() or 0) + (S.over and #S.over or 0)
end

-- the queued line that is due but held, how long and why (gr_transport.lua T:held), or nil
function G.held()
    if S.tp and S.tp.held then return S.tp:held() end
    return nil
end

-- seconds between two sent lines (the Activate Gambits Revamped deadlines leave room for a full queue to drain)
function G.interval()
    return S.tp and tonumber(S.tp.interval) or 1.5
end

-- an Activate Gambits Revamped / Stop all / Call squad flow starts: the transport hides the whole recall noise for 15 s and the echo keeps one summary
function G.flow_begin(secs)
    if S.tp and S.tp.begin_activation then S.tp:begin_activation(secs, true) end
end

-- the flow's ONE summary line (a local echo line: 'GambitsRevamped: 5 mates active (Full).')
function G.flow_summary(text)
    if S.tp and S.tp.echo and S.tp.echo.flow_summary then S.tp.echo:flow_summary(text) return true end
    if S.say then S.say(text) end
    return false
end

function G.stop_all()
    local text = S.B and S.B.cmd.stop_all and S.B.cmd.stop_all()
    return text and send(text .. ' machine') or false   -- `machine`: the engine answers with its [gown-ack] lines only
end

-- Dismiss all drops the durable Active note of every mate first (!gown forget all): the next Call all brings them out Ready, as a dismiss means
function G.forget()
    return send('!gown forget all machine')
end

-- ("The Dismiss All delay") Dismiss all in one go: the Active note is dropped, then the squad leaves, both at the front of the queue and
-- fast (T:urgent: no status request in between, never refused by a full queue). false when the queue is not there.
function G.dismiss()
    if not S.tp or not S.tp.urgent then
        return false
    end
    if not S.tp:urgent({ '!gown forget all machine', '!squad dismiss' }) then
        return false
    end
    S.sent = S.sent + 2
    return true
end

function G.squads_actions(off)
    local text = S.B and S.B.cmd.squads_all and S.B.cmd.squads_all(off)
    return text and send(text .. ' machine') or false
end

-- the real state of Squads' action switches, from the engine's status lines: 'off' when every mate Squads runs reads off, 'on' when any reads on,
-- nil when nothing counts yet. Only the mates Squads runs count, plus Active Gambits mates (a Ready or Stopped mate behaves as stock and never
-- makes the button read OFF). The button of the squad bar shows this, never only the last click.
function G.squads_actions_state()
    local list = {}
    for slot = 1, 8 do
        local st = S.B and S.B.state and S.B.state(slot)
        if st and st.known and st.out ~= false and st.squad_actions ~= nil then list[#list + 1] = st end
    end
    local pick = {}
    for _, st in ipairs(list) do
        if (st.owner or 0) == 0 or st.idle ~= true then pick[#pick + 1] = st end
    end
    if #pick == 0 then return nil end
    for _, st in ipairs(pick) do if st.squad_actions == 'on' then return 'on' end end
    return 'off'
end

-- the squad mode the engine reported ('gambits' | 'squads' | nil) and the toggle (!gown mode gambits|squads)
function G.squad_mode()
    return S.B and S.B.squad_mode and S.B.squad_mode() or nil
end

-- the server's Buff range the engine reported ('retail' | 'extended' | nil until a [gown-status] carried it). Read only
function G.aoe_range()
    return S.B and S.B.aoe_range and S.B.aoe_range() or nil
end

function G.set_mode(word)
    local text = S.B and S.B.cmd.mode and S.B.cmd.mode(word)
    return text and send(text) or false
end

function G.stop(slot)
    local text = S.B.cmd.stop(slot)
    return text and send(text .. ' machine') or false
end

function G.release(slot)
    local text = S.B.cmd.release and S.B.cmd.release(slot)
    return text and send(text .. ' machine') or false
end

function G.hold(slot)
    local text = S.B.cmd.hold(slot)
    return text and send(text) or false
end

-- /gambit order <mate> resume: Gambits runs her again
function G.resume(slot)
    local text = S.B.cmd.on and S.B.cmd.on(slot)
    return text and send(text .. ' machine') or false
end

-- /gambit order <bard> songs ...: the engine answers in chat (what she keeps singing)
function G.songs(slot, words)
    local text = S.B.cmd.songs and S.B.cmd.songs(slot, words)
    return text and send(text) or false
end

-- /gambit order <mate|party> gear ...: the engine reads the orders again and answers in chat (what is in force)
function G.gear(target)
    local text = S.B.cmd.gear and S.B.cmd.gear(target)
    return text and send(text) or false
end

function G.row(slot, row, on)
    local text = S.B.cmd.row(slot, row, on)
    return text and send(text) or false
end

-- the live rule edits (`!gown rule ...`, core/server/gown_rules.lua): a list of command lines sent in order through the quiet queue, each
-- with `machine` (the engine answers with [gown-ack] cmd=rule only), then ONE status request for the slot so the window shows what the
-- engine runs now. Returns how many lines were queued.
-- (quiet fast save) two or more `!gown rule` lines are ONE Save batch: they leave T.BATCH_INTERVAL apart (gr_transport.lua, the
-- server's own chat limit is 200 ms) instead of the full interval, and the echo (gr_echo.lua begin_batch) shows no line per row, only one
-- summary when the engine has answered every rule line (or a plain failure line that names the row). One line stays as it was.
G.WIRE_MAX = 119   -- characters of a chat line the server keeps
-- info (optional) = { name = the mate's name, notes = what the Save changes, in the window's words }: the one summary line names them
function G.rule_lines(lines, slot, info)
    if not S.tp or type(lines) ~= 'table' then return 0 end
    local n, rules, additions = 0, 0, {}
    local batch = {}
    for _, text in ipairs(lines) do
        if type(text) == 'string' and text:sub(1, 6) == '!gown ' then
            -- `!gown set` takes no `machine` word (its value is the last word); rule, rules and row do
            if not text:find(' machine$') and (text:find('^!gown rules? ') or text:find('^!gown row ')) then text = text .. ' machine' end
            if #text > G.WIRE_MAX then
                -- the server keeps only 119 characters: a cut line can change a row wrongly, so it is not sent at all
                if S.tp.echo and S.tp.echo.write then
                    pcall(S.tp.echo.write, S.tp.echo, 'line for rule ' .. tostring(text:match('^!gown %S+ %S+ %S+ (%S+)')) .. ' too long, not sent.')
                end
            else
                batch[#batch + 1] = text
                if text:find('^!gown rules? ') then rules = rules + 1 end   -- each is answered by one [gown-ack] cmd=rule
                local targetSlot, row, words = text:match('^!gown rules? add (%S+) (%S+)%s+(.*)$')
                -- Bare adds may just switch on a shipped row, so do not call those a new row.
                if targetSlot and words then
                    local id = words:match('%f[%w]id=(%S+)')
                    if id or words:match('%f[%w]action=') then additions[targetSlot .. ':' .. (id or row)] = true end
                end
            end
        end
    end
    local fast = rules >= 2
    S.over = S.over or {}
    S.overFast = S.overFast or {}
    for _, text in ipairs(batch) do
        -- the queue holds 3 lines: the rest wait here and G.tick() feeds them in as room frees up (a Save of more than 3 changes
        -- used to lose every line past the third, and the window then said 'not applied')
        S.over[#S.over + 1] = text
        if fast then S.overFast[text] = true end
        n = n + 1
    end
    if (fast or (rules == 1 and next(additions) ~= nil)) and S.tp.echo and S.tp.echo.begin_batch then
        pcall(S.tp.echo.begin_batch, S.tp.echo, slot, rules, 15 + rules * 3, additions, info)
    elseif rules == 0 and n > 0 and type(info) == 'table' and S.tp.echo and S.tp.echo.saved_line then
        -- only live `!gown set` fields went out (nothing to wait for): the one summary line now
        pcall(S.tp.echo.saved_line, S.tp.echo, slot, info.name, info.notes)
    end
    if n > 0 and S.B then
        local st = S.B.cmd.refresh and S.B.cmd.refresh(slot ~= 'player' and slot or nil)
        if slot == 'player' and S.B.cmd.player_status then st = S.B.cmd.player_status() .. ' machine' end
        if st then S.over[#S.over + 1] = st end
    end
    G.tick()
    return n
end

-- Offline-only named list transfer: stage inert bytes beside the existing local
-- config, then send exactly one compare-and-swap. The server checks every key
-- again and builds the whole data model before replacing the running snapshot.
function G.named_action(mate,st,op,id,text,tier)
    if not (S.B and S.tp and mate and st and st.known and st.out and not st.stale and not st.unknown and
        st.id and st.mid and st.job == mate.job and st.nseq and st.nlist and st.rev and
        S.B.state(mate.slot) == st and type(id) == 'number' and id >= 1 and id < 1000000000 and id % 1 == 0 and
        (op == 'on' or op == 'off' or op == 'delete')) then return false end
    if (op == 'off' and st.nlist ~= id) or (op == 'delete' and st.nlist == id) then return false end
    if op ~= 'delete' and (st.owner ~= 1 or st.needs_call or st.squad_mode == 'squads') then return false end
    local sig = 1
    if op == 'on' then
        if type(text) ~= 'string' or #text < 1 or #text > 262144 or not G.named_root then return false end
        local root = G.named_root()
        if not root then return false end
        local path = root .. string.format('grn_%d_%d_%s_%d.pending', st.mid, st.id, st.job, st.nseq % 2)
        local f = io.open(path,'wb')
        if not f then return false end
        local ok = f:write(text)
        if not f:close() or not ok then return false end
        for i=1,#text do sig = (sig * 257 + text:byte(i)) % 999999937 end
    end
    local cmd = string.format('!gown named %s %d %d %d %s %d %d %d %d machine',
        op,mate.slot,st.mid,st.id,st.job,st.nseq,st.rev,id,sig)
    if #cmd > G.WIRE_MAX then return false end
    return G.rule_lines({cmd},mate.slot)==1
end

-- once a frame: lines of a batch that did not fit the queue yet go in as room frees up (the status request behind them last)
function G.tick()
    if not S.tp or not S.over then return end
    while #S.over > 0 and S.tp:room() > 0 do
        local text = S.over[1]
        local fast = S.overFast ~= nil and S.overFast[text] == true
        if S.overFast then S.overFast[text] = nil end
        if S.tp:enqueue(text, nil, fast) then
            S.sent = S.sent + 1
            table.remove(S.over, 1)
        else
            table.remove(S.over, 1) -- refused with room left: an identical line already waits, that one is the request
        end
    end
end

-- once per session, on the first window open: ask the engine to push changes, and ask for the state once
function G.boot()
    if not S.B then return false end
    S.booted, S.booted_at = true, (S.B.settings and type(S.B.settings.now) == 'function' and S.B.settings.now()) or os.time()
    S.ka_at, S.ka_tries = S.booted_at, 0
    send(S.B.cmd.push(true), true)
    return G.refresh()
end

-- ---------------------------------------------------------------- Options > Revamped overrides
-- The four switches are the player's, stored by the SERVER (one charvar per player, read by the engine at the point of use; a stored OFF holds from login on,
-- before this add-on has said a word). The engine volunteers its [gown-switch] line when the push starts (the answer to the boot's `!gown push on`), so the add-on
-- asks for nothing extra; it shows what the engine said and sends a change. Default ON when nothing was heard.
G.OVERRIDES = {
    { key = 'bard', label = 'Bard song radius##gr-ov-bard',
      text = 'Your Gambits Bard sings at the retail song radius so her three songs can be split; Off leaves the wider reach XI Forever gives a squad Bard.' },
    { key = 'raise', label = 'Raise grace and safe spot##gr-ov-raise',
      text = 'After a Raise your mates get a few safe seconds, and a healer raises from a spot out of the foe\'s reach; Off leaves stock Raise behaviour.' },
    { key = 'swap', label = 'Mate gear swap##gr-ov-swap',
      text = 'Your mates put on cast, weapon skill and Engaged sets and take them off again; Off leaves them in what they were called in.' },
    { key = 'gear', label = 'Gear wrappers##gr-ov-gear',
      text = 'Your mates\' Gear tab choices (Off, My sets, Keep gifts) and the cast precast sets are applied through three XI Forever functions; Off leaves those untouched.' },
}

-- the switch as the engine reported it (true = ON); true while nothing has been heard
function G.override_on(key)
    local sw = S.B and S.B.switch
    return not (sw ~= nil and sw[key] == false)
end

-- is a mate Gambits runs Active right now (an owner 1 mate with active set)? The rows say "No mate is Active" otherwise.
function G.any_active()
    if not S.B or type(S.B.state) ~= 'function' then return false end
    for slot = 1, 8 do
        local ok, st = pcall(S.B.state, slot)
        if ok and type(st) == 'table' and st.active and st.owner == 1 then return true end
    end
    return false
end

-- the one-line state under a switch
function G.override_state(key)
    if not G.override_on(key) then return 'Off: stock behaviour' end
    if G.any_active() then return 'On: applies to mates once Active' end
    return 'No mate is Active'
end

-- send a change (true = ON). The engine answers [gown-switch]; the shown state follows that answer, not the click.
function G.set_override(key, on)
    if not S.B or not S.B.cmd.switch then return false end
    local text = S.B.cmd.switch(key, on == true)
    return text and send(text .. ' machine') or false
end

-- the push is a lease on the engine (it ends by itself 60 s after the last `!gown push on`, so a lost unload line cannot leave it flooding
-- chat): renew it every 20 s while loaded. While the engine has not confirmed it, ask again every 12 s (3 times), then fall back to the 20 s
-- renewal. It is the one line on a timer (hidden, one short line; never a status request); the roster the bridge already holds is kept as it is.
function G.keepalive(now)
    if not S.booted or not S.B or not S.tp or S.ka_at == nil then return false end
    local confirmed = S.B.push == true or S.tp.push_on == true
    -- the push was asked again and is confirmed now: one status request, so a roster that went blank after a reload refills by itself
    if confirmed and S.ka_retried then
        S.ka_retried = nil
        G.refresh()
    end
    -- never into a held or busy queue: a renewal is not urgent (60 s lease, 20 s renewal), and a waiting renewal would stand in front of
    -- the player's own lines (Activate Gambits Revamped's dismiss) and add a line between them; the timer starts again when the queue is free
    if (S.tp.held ~= nil and S.tp:held() ~= nil) or (type(S.tp.queue) == 'table' and #S.tp.queue > 0) then
        S.ka_at = now
        return false
    end
    local every = (confirmed or (S.ka_tries or 0) >= 3) and 20 or 8
    if now - S.ka_at < every then return false end
    S.ka_at = now
    if not confirmed and (S.ka_tries or 0) < 3 then
        S.ka_tries = (S.ka_tries or 0) + 1
        S.ka_retried = true
    end
    return send(S.B.cmd.push(true))
end

-- true once boot() sent `!gown push on` (the unload sends push off only then); the time it was sent
function G.booted()
    return S.booted == true, S.booted_at
end

-- the state of one mate slot (bridge table) or nil
function G.state(slot)
    return S.B and S.B.state(slot) or nil
end

-- the hate level A / 1 / 2 / 3 of a member from [gown-hate] lines (nil when none): display only
function G.hate(slot)
    return S.B and S.B.hate and S.B.hate(slot) or nil
end

-- true when the engine said this slot belongs to Gambits (owner=1)
function G.owned(slot)
    local st = G.state(slot)
    return st ~= nil and st.known == true and st.owner == 1
end

function G.age(slot)
    local st = G.state(slot)
    if not st or not st.status_at or not S.B.settings then return nil end
    local now = S.B.settings.now
    local t = type(now) == 'function' and now() or os.time()
    return math.max(0, t - st.status_at)
end

-- text_in: hand a line to the bridge (it ignores everything that is not a [gown-*] line); never from player chat
-- the tag is the first word of the line (colour codes, a timestamp and a few non-letters in front allowed): then it is the engine's
-- line whatever chat mode the client filed it under; someone's typing always starts with a name
local function tag_first(line)
    local t = line:gsub('%z', ''):gsub('[\30\31][^%[]', ''):gsub('\127[^%[]', ''):gsub('%c', ' ')
    t = t:gsub('^%s+', ''):gsub('^%[%d%d?:%d%d:%d%d%]%s*', '')
    local at = t:find('[gown', 1, true)
    return at ~= nil and at <= 12 and not t:sub(1, at - 1):find('[%w:]')
end
G.tag_first = tag_first

function G.feed(line, mode)
    if not S.B or type(line) ~= 'string' then return end
    if mode ~= nil and PLAYER_CHAT[mode % 256] and not tag_first(line) then return end
    if not line:find('[gown', 1, true) then return end
    -- (seen in a live test) an engine chat line reaches the window cut at the chat line limit (near 150 characters). A [gown-rule] line ends with level=: one without it was cut (its
    -- when= / action= words are partial: 'when=foe_count_'). The rule is marked cut, so the window never shows or writes those words as his.
    local cut = {}
    for one in (line .. '\n'):gmatch('([^\r\n]*)[\r\n]') do
        if one:find('[gown-rule]', 1, true) and not one:find(' level=%d') then
            local row = one:match(' row=([%w_]+)')
            if row then cut[row] = true end
        end
    end
    local ok, _, events = pcall(S.B.feed, line)
    if ok and next(cut) ~= nil then
        for _, ev in ipairs(events or {}) do
            if ev.tag == 'rule' and ev.rule and cut[ev.rule.id] then ev.rule.cut = true end
        end
    end
end

return G
