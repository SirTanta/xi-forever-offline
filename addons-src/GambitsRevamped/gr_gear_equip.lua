--[[
gr_gear_equip.lua: the equip engine (Gear Gambits core). It turns a set into outgoing equip packets.

  * 0x050 for one slot, 0x051 (equipset) for two or more. Slot ids: main 0, sub 1, range 2, ammo 3, head 4, body 5, hands 6, legs 7,
    feet 8, neck 9, waist 10, ear1 11, ear2 12, ring1 13, ring2 14, back 15. An unequip is item index 0 with the slot id.
  * the bag and index of every item come from the live inventory (gr_gear_data.lua): wardrobes 1-8 and the inventory are equipped from;
    an item that sits in the satchel, sack, case, safe or locker is reported ("move it to a wardrobe"), never sent.
  * matching by name (long or short, any case), optional bag, optional augments; job, level, race and slot are checked against the item data.
  * pair slots (ear1/ear2, ring1/ring2, main/sub) never take one physical item twice; a worn item that already fits is kept (no packet).
  * disable('slot') locks a slot against every later equip until enable('slot').
  * re-equip after zoning: the last set asked for is sent again (reequip()).
  * a decision log (the last 20 decisions: asked, equipped, skipped and why) for the panel.

Packet layouts are kept in one table (LAYOUT) because they are verified live, not assumed (docs/design/GEARSWAP_COMPAT.md, open question 2).
Nothing here moves, faces, targets or engages.
]]

local E = { VERSION = 1 }

local Data, Sets
local deps = {}

-- header: byte 1 = packet id, byte 2 = size / 2 (the client fills the sync counter), same convention as gr_player.lua P.build_packet
E.LAYOUT = {
    equip = { id = 0x50, size = 0x08, index = 5, slot = 6, bag = 7 },                         -- 1-based byte positions
    equipset = { id = 0x51, size = 0x48, count = 5, first = 9, entry = 4, max = 16 },        -- entries: index, slot, bag, pad
}

-- runaway guard: at most RATE.max equip sends in RATE.window seconds. A normal cast is three (precast, midcast, aftercast); a bad rule or a
-- server that keeps answering the same slot can never flood the server. A send that is held back is logged and tried again later (the diff against
-- what is worn keeps the retry cheap).
E.RATE = { max = 12, window = 5 }
E.CONFIRM_WAIT = 3       -- seconds a sent change counts as worn while the server has not answered with 0x050
-- a swap can reach the server late: on 12/12 the swaps of one fight landed 40 to 70 s after they were sent, in the order they were
-- sent, and the Engaged set came on AFTER the Idle set had been judged "already worn". So:
--  * FLIGHT: every piece sent is remembered per slot until the server confirms it (0x050) or FLIGHT_MAX. A slot whose memory already shows the
--    piece asked for, while another piece for that slot is still on its way, is sent again: the newest packet is the last one the server runs.
--  * GIVE_UP: after GIVE_UP sends in a row that put nothing on (checked CHECK_AFTER s later, from memory), the automatic swaps stop and the chat
--    says so once. They start again when the status changes (engaged / idle / resting), after RETRY_AFTER s for one try, at a zone, or with a Wear.
--    Two equippers fighting over one slot end the same way: ours stops and says so.
E.FLIGHT_MAX = 120
E.GIVE_UP = 3
E.CHECK_AFTER = 1
E.RETRY_AFTER = 30
local ST = { locks = {}, desired = nil, log = {}, seen = {}, sent = 0, stamps = {}, pending = {}, flight = {}, fails = 0 }
E._ST = ST

function E.init(d, data, sets)
    deps = d or {}
    Data, Sets = data, sets
    ST.locks, ST.desired, ST.log, ST.seen, ST.sent, ST.stamps, ST.pending = {}, nil, {}, {}, 0, {}, {}
    ST.flight, ST.fails, ST.last, ST.pause, ST.told = {}, 0, nil, nil, nil
end

local function now() return deps.now and deps.now() or os.clock() end

local function note(kind, text)
    table.insert(ST.log, 1, { at = now(), kind = kind, text = text })
    while #ST.log > 20 do table.remove(ST.log) end
end

function E.log() return ST.log end

-- the TP guard (gap G13): main, sub and range are not swapped while the player holds TP (the server sets TP to 0 for each of them), and ammo is
-- kept too while a ranged item is worn (ammo that does not fit it makes the server take the ranged item off). plan() reads ctx.tp; equip() asks
-- guard_tp() itself, so no caller can forget it. guard_tp() gives the TP while the Gambits setting gear_tp_guard is on, and nil (never blocks)
-- when the setting is off or the TP is unknown.
E.TP_WHY = 'weapon kept: you hold TP'
E.CASTERS = { [3] = true, [4] = true, [15] = true, [20] = true, [21] = true }
function E.guard_tp()
    if not (deps.tp_guard and deps.tp_guard()) then return nil end
    local who = Data and Data.who()
    local tp = who and who.tp
    return type(tp) == 'number' and tp or nil
end
function E.sent_count() return ST.sent end

-- ---------------------------------------------------------------- slot locks (disable / enable)
local function slot_list(...)
    local out = {}
    for i = 1, select('#', ...) do
        local v = select(i, ...)
        if type(v) == 'table' then
            for _, x in ipairs(v) do out[#out + 1] = x end
        else
            out[#out + 1] = v
        end
    end
    return out
end

function E.disable(...)
    local n = 0
    for _, v in ipairs(slot_list(...)) do
        if v == 'all' then
            for _, s in ipairs(Sets.SLOTS) do ST.locks[s] = true n = n + 1 end
        else
            local s = Sets.slot_name(v)
            if s then ST.locks[s] = true n = n + 1 end
        end
    end
    if n > 0 then note('lock', 'locked ' .. E.locked_text()) end
    return n
end

function E.enable(...)
    local n = 0
    for _, v in ipairs(slot_list(...)) do
        if v == 'all' then
            for _, s in ipairs(Sets.SLOTS) do if ST.locks[s] then ST.locks[s] = nil n = n + 1 end end
        else
            local s = Sets.slot_name(v)
            if s and ST.locks[s] then ST.locks[s] = nil n = n + 1 end
        end
    end
    if n > 0 then note('lock', 'unlocked, now locked: ' .. E.locked_text()) end
    return n
end

function E.locked(slot)
    local s = Sets.slot_name(slot)
    return s ~= nil and ST.locks[s] == true
end

function E.locked_list()
    local out = {}
    for _, s in ipairs(Sets.SLOTS) do if ST.locks[s] then out[#out + 1] = s end end
    return out
end

function E.locked_text()
    local l = E.locked_list()
    return #l == 0 and 'none' or table.concat(l, ' ')
end

function E.clear_locks() ST.locks = {} end

-- ---------------------------------------------------------------- packets
local function new_packet(size)
    local b = {}
    for i = 1, size do b[i] = 0 end
    return b
end

-- one slot: item index in its bag (0 = take the slot off), slot id, bag id
function E.packet_equip(index, slot, bag)
    local L = E.LAYOUT.equip
    local b = new_packet(L.size)
    b[1], b[2] = L.id, L.size / 2
    b[L.index], b[L.slot], b[L.bag] = index % 256, slot % 256, bag % 256
    return b
end

-- up to 16 moves { index, slot, bag }
function E.packet_equipset(moves)
    local L = E.LAYOUT.equipset
    local b = new_packet(L.size)
    b[1], b[2] = L.id, L.size / 2
    local n = math.min(#moves, L.max)
    b[L.count] = n
    for i = 1, n do
        local m, o = moves[i], L.first + (i - 1) * L.entry
        b[o], b[o + 1], b[o + 2] = (m.index or 0) % 256, m.slot % 256, (m.bag or 0) % 256
    end
    return b
end

-- returns ok, and how it went (for the trace): 'AddOutgoingPacket(id, table)' or the error text of each try
local function raw_send(id, b)
    if (id == 0x050 or id == 0x051) and deps.on_send then pcall(deps.on_send, id) end -- No blink: a Gear Gambits swap is in flight
    if deps.send then return deps.send(id, b) end
    local how
    local ok = pcall(function()
        local pm = AshitaCore:GetPacketManager()
        local okA, errA = pcall(pm.AddOutgoingPacket, pm, id, b)
        if okA then how = 'AddOutgoingPacket(id, table)' return end
        local okB, errB = pcall(pm.AddOutgoingPacket, pm, id, #b, b)
        if okB then how = 'AddOutgoingPacket(id, len, table) after: ' .. tostring(errA) return end
        how = 'both calls failed: ' .. tostring(errA) .. ' / ' .. tostring(errB)
        error(how)
    end)
    return ok, how
end
E.raw_send = raw_send

-- ---------------------------------------------------------------- the swap trace (gr_gear_trace.lua): text only, never in the way
local function trace(text)
    if deps.trace then pcall(deps.trace, text) end
end

local function hex(b)
    local out = {}
    for i = 1, #b do out[i] = string.format('%02x', (tonumber(b[i]) or 0) % 256) end
    return table.concat(out, ' ')
end

local function item_name(id)
    local info = id and Data.item(id)
    return info and info.name or ('item ' .. tostring(id))
end

-- what is worn, slot by slot: "ear1=Assault Earring@8:5 ..." (bag:index), from game memory
local function worn_text(list)
    local bySlot = {}
    for _, w in ipairs(list or {}) do bySlot[w.slot] = w end
    local out = {}
    for slot = 0, 15 do
        local w = bySlot[slot]
        out[#out + 1] = (Sets.SLOT_NAME[slot] or tostring(slot)) .. '=' .. (w and (item_name(w.id) .. '@' .. w.bag .. ':' .. w.index) or '-')
    end
    return table.concat(out, ' ')
end
E.worn_text = worn_text

local function set_text(set)
    local out = {}
    for _, slot in ipairs(Sets.SLOTS) do
        local it = set[slot]
        if it then out[#out + 1] = slot .. '=' .. (it.empty and 'empty' or tostring(it.name)) .. (it.bag and ('[' .. tostring(it.bag) .. ']') or '') end
    end
    return #out == 0 and '(nothing)' or table.concat(out, ' ')
end

local function moves_text(moves)
    local out = {}
    for _, m in ipairs(moves) do
        out[#out + 1] = (m.slotName or Sets.SLOT_NAME[m.slot] or tostring(m.slot)) .. '<-' .. tostring(m.name) .. '@' .. tostring(m.bag) .. ':' .. tostring(m.index)
            .. (m.free and '(free)' or '')
    end
    return table.concat(out, ' ')
end

-- one second after a send: is it on? (from game memory, not from what we sent)
local function check_later(plan, head)
    if not deps.later then return end
    local want = {}
    for _, m in ipairs(plan.moves) do if not m.free then want[m.slot] = m end end
    deps.later(1, function()
        local mem = Data.worn() or {}
        local bySlot = {}
        for _, w in ipairs(mem) do bySlot[w.slot] = w end
        local good, bad = {}, {}
        for slot, m in pairs(want) do
            local w = bySlot[slot]
            local landed = (m.index == 0 and w == nil) or (w ~= nil and w.bag == m.bag and w.index == m.index)
            local name = Sets.SLOT_NAME[slot] or tostring(slot)
            if landed then good[#good + 1] = name else
                bad[#bad + 1] = name .. ' wanted ' .. tostring(m.name) .. '@' .. tostring(m.bag) .. ':' .. tostring(m.index) .. ' has '
                    .. (w and (item_name(w.id) .. '@' .. w.bag .. ':' .. w.index) or '-')
            end
        end
        table.sort(good)
        table.sort(bad)
        trace(head .. '1 s later: ' .. #good .. ' landed' .. (#good > 0 and (' (' .. table.concat(good, ' ') .. ')') or '') .. ', ' .. #bad
            .. ' NOT landed' .. (#bad > 0 and (': ' .. table.concat(bad, '; ')) or ''))
        trace(head .. 'worn now: ' .. worn_text(mem))
    end)
end

-- ---------------------------------------------------------------- what is worn, with what is still on its way
-- The client's memory changes only when the server answers. A precast and a midcast in the same moment would both read the old gear, and the
-- second would keep a slot the first is just changing. So a sent change counts as worn until 0x050 (or the memory) confirms it, or CONFIRM_WAIT.
function E.worn()
    local mem = Data.worn() or {}
    if next(ST.pending) == nil then return mem end
    local bySlot = {}
    for _, w in ipairs(mem) do bySlot[w.slot] = w end
    local t = now()
    for slot, p in pairs(ST.pending) do
        local w = bySlot[slot]
        local same
        if p.index == 0 then same = w == nil else same = w ~= nil and w.bag == p.bag and w.index == p.index end
        -- (a change sent over an unconfirmed one can look "already there" in memory before either has happened: only 0x050 or time ends it)
        if t - p.at >= E.CONFIRM_WAIT or t < p.at or (same and not p.stacked) then
            ST.pending[slot] = nil
        elseif p.index == 0 then
            bySlot[slot] = nil
        else
            bySlot[slot] = { slot = slot, bag = p.bag, index = p.index, id = p.id, extra = p.extra }
        end
    end
    local out = {}
    for slot = 0, 15 do if bySlot[slot] then out[#out + 1] = bySlot[slot] end end
    return out
end

-- a zone (the server sends the whole equipment again) or a new character: nothing is on its way any more, the count starts over
function E.clear_pending()
    ST.pending, ST.flight, ST.fails, ST.last, ST.pause, ST.told = {}, {}, 0, nil, nil, nil
end

-- the pieces still on their way, slot id -> { bag, index, at } (older than FLIGHT_MAX: forgotten)
local function flight_now()
    local t = now()
    for slot, f in pairs(ST.flight) do
        if t - f.at >= E.FLIGHT_MAX or t < f.at then ST.flight[slot] = nil end
    end
    return ST.flight
end
E.flight = flight_now

-- the last send, judged once CHECK_AFTER has passed: did any piece it changed come on? Only moves that differed from memory when sent count
-- (a move sent over a piece still on its way can name what memory already shows: it tells nothing). No verdict while it is too early.
local function judge_last()
    local L = ST.last
    if not L or now() - L.at < E.CHECK_AFTER then return end
    ST.last = nil
    if #L.moves == 0 then return end
    local bySlot = {}
    for _, w in ipairs(Data.worn() or {}) do bySlot[w.slot] = w end
    local landed = 0
    for _, m in ipairs(L.moves) do
        local w = bySlot[m.slot]
        if (m.index == 0 and w == nil) or (w ~= nil and w.bag == m.bag and w.index == m.index) then landed = landed + 1 end
    end
    if landed > 0 then
        ST.fails, ST.told = 0, nil
    else
        ST.fails = ST.fails + 1
    end
end
E._judge = judge_last

-- may an automatic swap go out now? false, why while the swaps are stopped
local STOP_WHY = 'swaps paused: the last ' .. E.GIVE_UP .. ' did not go on'
local function may_send(why, who)
    if why == 'manual' then ST.pause, ST.fails = nil, 0 return true end
    local st = who and who.status
    if ST.pause then
        if st ~= ST.pause.status then
            ST.pause, ST.fails = nil, 0                    -- a new status: dress for it
        elseif now() - ST.pause.at >= E.RETRY_AFTER then
            ST.pause, ST.fails = nil, E.GIVE_UP - 1        -- one more try; one more miss stops it again (no new chat line)
        else
            return false, STOP_WHY
        end
    end
    if ST.fails >= E.GIVE_UP then
        ST.pause = { at = now(), status = st }
        if not ST.told and deps.say then
            ST.told = true
            pcall(deps.say, 'Gear Gambits: your last ' .. E.GIVE_UP .. ' gear swaps did not go on (the server is late, or something else is'
                .. ' changing your gear). Swaps pause until your status changes.')
        end
        note('skip', STOP_WHY)
        return false, STOP_WHY
    end
    return true
end
function E.paused() return ST.pause ~= nil end

-- ---------------------------------------------------------------- resolving a set against the inventory
local function key(bag, index) return bag * 256 + index end

local function describe_bag(id)
    local b = Data.BAG_BY_ID[id]
    return b and b.name or ('bag ' .. tostring(id))
end

-- plan(set, ctx): ctx = { inv = scan, worn = list, who = who, tp = number or nil }. Returns { moves = {...}, kept = {...}, skipped = {...} }.
-- move = { slot, bag, index, id, name } (index 0 / bag 0 / id nil = take it off)
function E.plan(set, ctx)
    local plan = { moves = {}, kept = {}, skipped = {} }
    local inv, who = ctx.inv, ctx.who
    local wornBySlot, wornKeys = {}, {}
    for _, w in ipairs(ctx.worn or {}) do
        wornBySlot[w.slot] = w
        wornKeys[key(w.bag, w.index)] = w.slot
    end
    local used = {}
    local asked = {}
    for _, slot in ipairs(Sets.SLOTS) do
        if set[slot] then asked[#asked + 1] = slot end
    end

    local function skip(slot, name, why) plan.skipped[#plan.skipped + 1] = { slot = slot, name = name, why = why } end
    -- healers and casters change weapons for what they cast: their TP does not hold a weapon (WHM, BLM, SMN, SCH, GEO)
    local holdsTp = type(ctx.tp) == 'number' and ctx.tp > 0 and not (who and E.CASTERS[who.job])
    local rangeWorn = wornBySlot[Sets.SLOT_ID.range] ~= nil
    -- an instrument (string, wind, handbell) never costs TP on this server, so a Bard's song swaps always go through
    local function instrument(name)
        local cand = name and Data.find(inv, name, {})[1]
        local skill = cand and cand.info and cand.info.skill
        return skill == 41 or skill == 42 or skill == 45
    end
    local function costs_tp(slot, name)
        if slot == 'range' and instrument(name) then return false end
        return slot == 'main' or slot == 'sub' or slot == 'range' or (slot == 'ammo' and rangeWorn)
    end

    -- another piece for this slot is still on its way (sent, not confirmed): what memory shows will not last, so the slot is sent again
    local flight = ctx.flight or {}
    local function coming(sid, w)
        local f = flight[sid]
        if not f then return false end
        if w == nil then return f.index ~= 0 end
        return f.index == 0 or f.bag ~= w.bag or f.index ~= w.index
    end

    -- 1. the item already worn that fits the request stays (no packet), and is taken out of the pool
    local pending = {}
    for _, slot in ipairs(asked) do
        local it = set[slot]
        local sid = Sets.SLOT_ID[slot]
        local w = wornBySlot[sid]
        if ST.locks[slot] then
            skip(slot, it.empty and 'empty' or it.name, 'slot is locked')
        elseif it.empty then
            if w and holdsTp and costs_tp(slot) then
                skip(slot, 'empty', E.TP_WHY)
            elseif w or coming(sid, w) then
                plan.moves[#plan.moves + 1] = { slot = sid, bag = 0, index = 0, name = 'empty', slotName = slot }
            end
        else
            local keep = false
            if w then
                local rec = inv.bags[w.bag]
                local entry
                for _, e in ipairs(rec and rec.items or {}) do if e.index == w.index then entry = e break end end
                local info = entry and entry.info or Data.item(w.id)
                local bagOk = it.bag == nil or (Data.bag_of(it.bag) and Data.bag_of(it.bag).id == w.bag)
                if info and bagOk and (info.name:lower() == it.name:lower() or (info.short and info.short:lower() == it.name:lower()))
                    and Data.augments_match(Data.augments(w.extra), it.augments) and coming(sid, w)
                    and not (holdsTp and costs_tp(slot, it.name)) then
                    -- worn now, but another piece is on its way to this slot: the same piece again, sent after it, so it is the one that stays
                    used[key(w.bag, w.index)] = slot
                    plan.moves[#plan.moves + 1] = { slot = sid, bag = w.bag, index = w.index, id = w.id, extra = w.extra, name = info.name,
                        slotName = slot, again = true }
                    keep = 'again'
                elseif info and bagOk and (info.name:lower() == it.name:lower() or (info.short and info.short:lower() == it.name:lower()))
                    and Data.augments_match(Data.augments(w.extra), it.augments) then
                    keep = true
                    used[key(w.bag, w.index)] = slot
                    plan.kept[#plan.kept + 1] = { slot = slot, name = info.name }
                end
            end
            -- keep: the worn weapon already fits, nothing to guard
            if not keep and holdsTp and costs_tp(slot, it.name) then
                skip(slot, it.name, E.TP_WHY)
            elseif not keep then
                pending[#pending + 1] = slot
            end
        end
    end

    -- 2. everything else: find a physical item (equippable bag, wearable, not used, not worn in a slot this set leaves alone)
    for _, slot in ipairs(pending) do
        local it, sid = set[slot], Sets.SLOT_ID[slot]
        local cands = Data.find(inv, it.name, { bag = it.bag, augments = it.augments })
        local pick, why
        for _, e in ipairs(cands) do
            local bag = Data.BAG_BY_ID[e.bag]
            local k = key(e.bag, e.index)
            if not (bag and bag.equip) then
                why = why or ('it is in the ' .. describe_bag(e.bag) .. ': move it to a wardrobe or your inventory first')
            elseif used[k] then
                why = why or 'every copy is already used in another slot'
            else
                local ok, reason = Data.can_wear(e.info, sid, who)
                if not ok then
                    why = reason
                else
                    local wornIn = wornKeys[k] and Sets.SLOT_NAME[wornKeys[k]]
                    if wornIn and set[wornIn] == nil then
                        why = why or ('it is worn in the ' .. wornIn .. ' slot, which this set leaves alone')
                    else
                        pick = e
                        break
                    end
                end
            end
        end
        if pick then
            used[key(pick.bag, pick.index)] = slot
            plan.moves[#plan.moves + 1] = { slot = sid, bag = pick.bag, index = pick.index, id = pick.id, extra = pick.extra, name = pick.name,
                slotName = slot }
        else
            if #cands == 0 then
                why = (it.augments and 'no copy with those augments') or (it.bag and ('not in ' .. tostring(it.bag))) or 'not found in any bag'
            end
            skip(slot, it.name, why)
        end
    end

    table.sort(plan.moves, function(a, b) return a.slot < b.slot end)
    -- a piece worn in the partner slot of a pair (ear1 / ear2, ring1 / ring2, main / sub) is refused by the server: EquipItem
    -- (XI Forever v0.4.20 charutils.cpp) returns without a change when the item is the one in the other ear, ring or hand. Swapping two
    -- earrings or two rings between their slots moved nothing. The slot it comes from is taken off first, in the same packet (the server
    -- runs the entries of a 0x051 in order); that slot gets its own piece later in the packet.
    local free, first = {}, {}
    for _, m in ipairs(plan.moves) do
        local from = m.index ~= 0 and wornKeys[key(m.bag, m.index)]
        if from and from ~= m.slot and not free[from] then
            free[from] = true
            first[#first + 1] = { slot = from, bag = 0, index = 0, name = 'empty', slotName = Sets.SLOT_NAME[from], free = true }
        end
    end
    for i = #first, 1, -1 do table.insert(plan.moves, 1, first[i]) end
    return plan
end

-- ---------------------------------------------------------------- equipping
-- equip(set, why): resolve and send. Returns { sent = n packets, moves = n, skipped = {...}, kept = n } or nil, reason when it cannot try.
function E.equip(set, why, opts)
    if type(set) ~= 'table' then return nil, 'no set' end
    -- the one door to the equip packets: nothing is sent while Gear Gambits is OFF, whoever asks
    if deps.enabled and deps.enabled() ~= true then return nil, 'Gear Gambits is OFF' end
    local norm = Sets.norm_set(set)
    ST.desired = norm
    local who = Data.who()
    local head = (why and (why .. ': ') or '')
    local tagT = '[' .. tostring(why or 'equip') .. '] '
    -- the trace lines of this call: written when something was sent, or when the outcome differs from the last quiet one (the status
    -- re-check every few seconds would otherwise repeat the same five lines while nothing changes)
    local buf = {}
    local function tr(text) buf[#buf + 1] = text end
    local function flush(sentAny, quietKey)
        if not deps.trace then return end
        if not sentAny then
            if quietKey == ST.quietKey then return end
            ST.quietKey = quietKey
        else
            ST.quietKey = nil
        end
        for _, line in ipairs(buf) do trace(line) end
    end
    if deps.trace then
        tr(tagT .. string.format('trigger: status=%s job=%s lvl=%s sub=%s race=%s hp=%s tp=%s zone=%s locks=%s', tostring(who and who.status),
            tostring(who and who.job), tostring(who and who.lvl), tostring(who and who.sub), tostring(who and who.race), tostring(who and who.hp),
            tostring(who and who.tp), tostring(who and who.zone), E.locked_text()) .. (who and '' or ' (who = nil: the party / player read failed)'))
        tr(tagT .. 'set: ' .. set_text(norm))
        tr(tagT .. 'worn (memory): ' .. worn_text(Data.worn()))
    end
    if who and (who.status == 2 or who.status == 3 or (who.hp or 1) <= 0) then
        note('skip', 'not dressing: you are KO')
        tr(tagT .. 'nothing sent: you are KO (status ' .. tostring(who.status) .. ', hp ' .. tostring(who.hp) .. ')')
        flush(false, 'KO')
        return nil, 'KO'
    end
    judge_last()
    local ctx = { inv = Data.scan(), worn = E.worn(), who = who, tp = (opts and opts.tp) or E.guard_tp(), flight = flight_now() }
    local plan = E.plan(norm, ctx)
    local res = { sent = 0, moves = #plan.moves, skipped = plan.skipped, kept = #plan.kept, plan = plan }
    if deps.trace then
        local pend = {}
        for slot, p in pairs(ST.pending) do pend[#pend + 1] = (Sets.SLOT_NAME[slot] or slot) .. '@' .. tostring(p.bag) .. ':' .. tostring(p.index) end
        table.sort(pend)
        local kept, skipped = {}, {}
        for _, k in ipairs(plan.kept) do kept[#kept + 1] = k.slot end
        for _, s in ipairs(plan.skipped) do skipped[#skipped + 1] = s.slot .. ' ' .. tostring(s.name) .. ': ' .. tostring(s.why) end
        tr(tagT .. string.format('plan: %d move(s) %s | kept: %s | skipped: %s | tp guard: %s | items scanned: %s | pending: %s', #plan.moves,
            moves_text(plan.moves), #kept > 0 and table.concat(kept, ' ') or '-', #skipped > 0 and table.concat(skipped, '; ') or '-',
            tostring(ctx.tp), tostring(ctx.inv and ctx.inv.count), #pend > 0 and table.concat(pend, ' ') or '-'))
    end
    local limited, stopped = false, nil
    if #plan.moves > 0 then
        local okGo, whyNot = may_send(why, who)
        if not okGo then stopped = whyNot end
    end
    if stopped then
        res.paused = true
        tr(tagT .. 'nothing sent: ' .. stopped)
    elseif #plan.moves > 0 then
        local t = now()
        local keep = {}
        for _, at in ipairs(ST.stamps) do if t - at < E.RATE.window and t >= at then keep[#keep + 1] = at end end
        ST.stamps = keep
        if #keep >= E.RATE.max then limited = true else keep[#keep + 1] = t end
    end
    if stopped then
        res.paused = true -- (the trace line is written above; the panel's decision log got its line from may_send)
    elseif limited then
        res.limited = true
        note('skip', head .. 'rate limit: ' .. E.RATE.max .. ' equips in ' .. E.RATE.window .. ' s, holding ' .. #plan.moves .. ' change(s) back')
        tr(tagT .. 'nothing sent: rate limit (' .. E.RATE.max .. ' equips in ' .. E.RATE.window .. ' s)')
    elseif #plan.moves > 0 then
        local ok
        -- what memory shows before the send: the moves that change something are the ones the check after CHECK_AFTER can judge
        local before = {}
        for _, w in ipairs(Data.worn() or {}) do before[w.slot] = w end
        local function send(id, b)
            local good, how = raw_send(id, b)
            tr(tagT .. string.format('sent 0x%03X (%d bytes): %s -> %s, %s', id, #b, hex(b),good and 'ok' or 'FAILED',
                tostring(how or (deps.send and 'test send' or '?'))))
            return good
        end
        if #plan.moves == 1 then
            local m = plan.moves[1]
            ok = send(E.LAYOUT.equip.id, E.packet_equip(m.index, m.slot, m.bag))
            res.sent = ok and 1 or 0
        else
            local L, i = E.LAYOUT.equipset, 1
            while i <= #plan.moves do
                local chunk = {}
                for j = i, math.min(i + L.max - 1, #plan.moves) do chunk[#chunk + 1] = plan.moves[j] end
                local good = send(L.id, E.packet_equipset(chunk))
                if good then res.sent = res.sent + 1 end
                i = i + L.max
            end
            ok = res.sent > 0
        end
        if ok then check_later(plan, tagT) end
        ST.sent = ST.sent + res.sent
        if ok then
            local t = now()
            local judged = {}
            for _, m in ipairs(plan.moves) do
                -- (a slot taken off only to free its piece for the partner slot gets its own piece later in the packet: not tracked)
                if not m.free then
                    ST.pending[m.slot] = { index = m.index, bag = m.bag, id = m.id, extra = m.extra, at = t, stacked = ST.pending[m.slot] ~= nil }
                    ST.flight[m.slot] = { index = m.index, bag = m.bag, at = t }
                    local w = before[m.slot]
                    local same = (m.index == 0 and w == nil) or (w ~= nil and w.bag == m.bag and w.index == m.index)
                    if not same then judged[#judged + 1] = { slot = m.slot, bag = m.bag, index = m.index } end
                end
            end
            ST.last = { at = t, moves = judged }
        end
        local names = {}
        for _, m in ipairs(plan.moves) do if not m.free then names[#names + 1] = m.slotName .. '=' .. m.name end end
        note(ok and 'equip' or 'fail', head .. (ok and 'equip ' or 'send failed: ') .. table.concat(names, ' '))
    elseif #plan.kept > 0 then
        note('same', head .. 'already wearing it (' .. #plan.kept .. ' item' .. (#plan.kept == 1 and '' or 's') .. ')')
        tr(tagT .. 'nothing sent: already wearing every piece it can put on (' .. #plan.kept .. ' kept, ' .. #plan.skipped .. ' skipped)')
    else
        tr(tagT .. 'nothing sent: no slot to change (' .. #plan.skipped .. ' skipped, see the plan line)')
    end
    for _, s in ipairs(plan.skipped) do note('skip', head .. s.slot .. ' ' .. tostring(s.name) .. ': ' .. tostring(s.why)) end
    if deps.trace then flush(res.sent > 0, (why or '') .. '|' .. (buf[#buf] or '') .. '|' .. (buf[4] or '')) end
    return res
end

-- re-send the last set asked for (after a zone or a job change); the diff against what is worn keeps it cheap
function E.reequip(why)
    if not ST.desired then return nil, 'nothing asked yet' end
    ST.pending = {}          -- a re-send trusts what the client shows now
    return E.equip(ST.desired, why or 're-equip', { tp = E.guard_tp() })
end

function E.desired() return ST.desired end

-- incoming 0x050: the client confirms a slot (index, slot, bag). Kept for the decision log and the panel.
function E.packet_in(e)
    if e.id ~= 0x050 or type(e.data) ~= 'string' or #e.data < 7 then return end
    local index, slot, bag = e.data:byte(5), e.data:byte(6), e.data:byte(7)
    ST.seen[slot] = { index = index, bag = bag, at = now() }
    local p = ST.pending[slot]
    if p and p.index == index and (index == 0 or p.bag == bag) then ST.pending[slot] = nil end
    local f = ST.flight[slot]
    if f and f.index == index and (index == 0 or f.bag == bag) then ST.flight[slot] = nil end
    note('got', string.format('client: %s slot %s now bag %d index %d', index == 0 and 'empty' or 'worn', Sets.SLOT_NAME[slot] or slot, bag, index))
    trace(string.format('server 0x050: slot %s <- bag %d index %d%s', tostring(Sets.SLOT_NAME[slot] or slot), bag, index, index == 0 and ' (empty)' or ''))
end

return E
