--[[
gr_gear_flow.lua: the action pipeline (Gear Gambits core). Only runs when the facade (gr_gear.lua) says the feature is ON.

For every outgoing action of the player, whoever started it (a Gambit row, a macro, a typed command, a menu pick):

    packet_out 0x01A / 0x037  ->  HOLD it (e.blocked = true), keep its bytes
    precast gear              ->  sent now (0x050 / 0x051)
    cast_delay (optional)     ->  wait, driven by tick() on d3d_present
    RELEASE                   ->  the held packet goes out unchanged (AddOutgoingPacket)
    midcast gear              ->  sent when the server starts the cast (incoming 0x028, param 24931), as GearSwap does; an item has no start
                                   packet, so its midcast gear is sent just before the release
    aftercast                 ->  on the completion / interruption of the action from incoming 0x028 / 0x029 (or a timeout), the status
                                   gear (idle, engaged or resting) plus the aftercast lines is put on

Rules that keep it safe:
  * an action is held only when gear would change (precast or midcast produce a set with something to put on). Otherwise it passes untouched.
  * one action at a time. A second action while one is held or in flight passes through untouched (the game refuses it anyway).
  * a held action is ALWAYS released: after its delay, on cancel(), on a handler error, when the feature is turned off, at unload.
  * a handler (the Gear Gambit List, or a full-Lua GearSwap) that raises an error never blocks the action: it goes out undressed.
  * the packets we release are recognised (flag plus their bytes) so they are never held twice.

The handlers are pluggable (set_handlers): compute(phase, action) -> { set, cancel, delay } or nil. The Gear Gambit List is the default.
Timing and category numbers are verified live, not assumed: see docs/design/GEARSWAP_COMPAT.md section G.
Nothing here moves, faces, targets or engages.
]]

local F = { VERSION = 1 }

local Eq, Data
local deps = {}
local handlers

-- packet layouts (1-based string positions of the held packet's fields); verified live
F.LAYOUT = {
    action = { id = 0x1A, target = 5, index = 9, category = 11, param = 13 },       -- u32 target id, u16 index, u16 category, u16 param
    item = { id = 0x37, target = 5, index = 15 },                                    -- u32 target id ... u8 inventory index (best effort)
}
-- 0x01A categories
F.CATEGORY = { [0x03] = 'spell', [0x07] = 'ws', [0x09] = 'ja', [0x10] = 'ranged' }

-- seconds we wait for the completion packet before dressing for aftercast anyway
F.TIMEOUT = { spell = 8, ws = 4, ja = 3, ranged = 5, item = 4 }
F.TIMEOUT_AFTER_START = 15      -- once the cast has started (24931) a long cast gets this much
F.STATUS_EVERY = 0.5            -- seconds between two looks at idle / engaged / resting
F.STATUS_PEEK = 0.05            -- seconds between two quick looks for a change of status
F.STATUS_RECHECK = 10           -- retry row-driven status gear after this long (a bag may have changed)
F.ZONE_SETTLE = 3               -- seconds after a zone before dressing again
F.MAX_DELAY = 5                 -- the longest cast_delay honoured

local function id_set(list)
    local out = {}
    for _, v in ipairs(list) do out[v] = true end
    return out
end

-- 0x029 message ids that mean "the action did not happen", for the ACTOR = me: GearSwap's unable_to_use (Windower/Lua, addons/GearSwap/statics.lua)
-- plus 4, 5 and 36 (out of range, unseen). The timeout covers anything missing here.
F.CANCEL_MESSAGES = id_set({ 4, 5, 36,
    17, 18, 55, 56, 87, 88, 89, 90, 104, 191, 308, 313, 325, 410, 428, 429, 561, 574, 579, 580, 581, 661, 665,
    12, 16, 34, 35, 40, 47, 48, 49, 71, 72, 76, 78, 84, 91, 92, 95, 96, 106, 111, 128, 154, 155, 190, 192, 193, 198,
    199, 215, 216, 217, 218, 219, 220, 233, 246, 247, 307, 315, 316, 328, 337, 338, 346, 347, 348, 349, 356, 411, 443, 444,
    445, 446, 514, 516, 517, 518, 523, 524, 525, 547, 568, 569, 575, 649, 660, 662, 666, 700, 701, 62, 717 })
-- death: these name the one who died as the TARGET (the actor is whoever killed them)
F.DEATH_MESSAGES = id_set({ 6, 20, 113, 406, 605, 646 })

-- status effects under which an action plainly cannot happen
F.STOPS_ALL = { 2, 7, 10, 19, 28, 193 }          -- sleep, petrification, stun, sleep II, terror, lullaby
F.STOPS_SPELL = { 6, 29 }                        -- silence, mute (only for the skills below)
F.STOPS_ABILITY = { 16 }                         -- amnesia (job abilities and weapon skills)
local SILENCEABLE = { ['Divine Magic'] = true, ['Healing Magic'] = true, ['Enhancing Magic'] = true, ['Enfeebling Magic'] = true,
    ['Elemental Magic'] = true, ['Dark Magic'] = true, ['Singing'] = true }
-- effects that change what a spell costs (Manafont, Manawell, the Arts and their stratagems, Tabula Rasa): the MP is not judged under them
local MP_CHANGERS = { 47, 229, 358, 359, 360, 361, 377, 401, 402 }
-- recast timers that hold charges (Ready / Sic, Quick Draw, Stratagems): a running timer does not mean "not ready"
local CHARGED = { [102] = true, [195] = true, [231] = true }
F.RECAST_SLACK = 60                              -- recast ticks (1/60 s) left that still count as ready

local ST = { state = 'idle', held = nil, flight = nil, released = {}, injecting = false, statusAt = -100, sig = nil, sigAt = -100, zoneAt = nil,
    last = nil, errors = 0, counts = { held = 0, released = 0, passed = 0, aftercast = 0 } }
F._ST = ST

function F.init(d, eq, data)
    deps = d or {}
    Eq, Data = eq, data
    handlers = nil
    ST.state, ST.held, ST.flight, ST.released, ST.injecting = 'idle', nil, nil, {}, false
    ST.statusAt, ST.sig, ST.sigAt, ST.zoneAt, ST.last, ST.errors = -100, nil, -100, nil, nil, 0
    ST.pin, ST.undo, ST.inAt = nil, nil, nil
    ST.counts = { held = 0, released = 0, passed = 0, aftercast = 0 }
end

-- the handlers: { compute = function(phase, action) -> { set, cancel, delay } | nil }
function F.set_handlers(h) handlers = h end
function F.get_handlers() return handlers end

local function now() return deps.now and deps.now() or os.clock() end
local function log(text) if deps.log then pcall(deps.log, text) end end
-- the swap trace (gr_gear_trace.lua): a line once per change, never every frame
local function trace(text) if deps.trace then pcall(deps.trace, text) end end
local function trace_once(key, text)
    if ST.traceKey == key then return end
    ST.traceKey = key
    trace(text)
end
local function enabled() return deps.enabled == nil or deps.enabled() == true end

function F.state() return ST.state end
function F.counts() return ST.counts end
function F.last_action() return ST.last end

-- ---------------------------------------------------------------- decoding
local function u16(s, pos) return s:byte(pos) + s:byte(pos + 1) * 256 end
local function u32(s, pos) return u16(s, pos) + u16(s, pos + 2) * 65536 end

local ELEMENTS = { [0] = 'Fire', 'Ice', 'Wind', 'Earth', 'Lightning', 'Water', 'Light', 'Dark' }
-- the game's skill ids (server enum skill, the same as the client's resources)
local SKILLS = { [32] = 'Divine Magic', [33] = 'Healing Magic', [34] = 'Enhancing Magic', [35] = 'Enfeebling Magic', [36] = 'Elemental Magic',
    [37] = 'Dark Magic', [38] = 'Summoning Magic', [39] = 'Ninjutsu', [40] = 'Singing', [41] = 'Stringed Instrument', [42] = 'Wind Instrument',
    [43] = 'Blue Magic', [44] = 'Geomancy', [45] = 'Handbell' }
F.ELEMENTS, F.SKILLS = ELEMENTS, SKILLS

-- the name, skill and element of an action from the game's resources (all guarded)
local function resource(kind, param)
    local info = {}
    pcall(function()
        local rm = AshitaCore:GetResourceManager()
        local r
        if kind == 'spell' then r = rm:GetSpellById(param)
        elseif kind == 'ja' then r = rm:GetAbilityById(param + 0x200)
        elseif kind == 'ws' or kind == 'ranged' then r = rm:GetAbilityById(param) end
        if r == nil then return end
        local n = r.Name
        info.name = type(n) == 'string' and n or (n and (n[1] or n[0])) or nil
        local el = tonumber(r.Element)
        if el and ELEMENTS[el] and kind == 'spell' then info.element = ELEMENTS[el] end
        local sk = tonumber(r.Skill)
        if sk and SKILLS[sk] then info.skill = SKILLS[sk] end
        if kind == 'spell' then info.mp = tonumber(r.ManaCost) end
        if kind == 'ja' then info.timer = tonumber(r.RecastTimerId) end
    end)
    return info
end

-- the action record of an outgoing packet (a string), or nil when it is not an action we dress for
function F.decode(id, data)
    if type(data) ~= 'string' then return nil end
    local A = F.LAYOUT.action
    if id == A.id and #data >= 14 then
        local cat = u16(data, A.category)
        local kind = F.CATEGORY[cat]
        if not kind then return nil end
        local param = u16(data, A.param)
        local act = { type = kind, category = cat, param = param, target_id = u32(data, A.target), target_index = u16(data, A.index) }
        local r = (deps.resource or resource)(kind, param) or {}
        act.name, act.skill, act.element, act.mp, act.timer = r.name, r.skill, r.element, r.mp, r.timer
        return act
    end
    local I = F.LAYOUT.item
    if id == I.id and #data >= I.index then
        local act = { type = 'item', category = 0x37, target_id = u32(data, I.target), inv_index = data:byte(I.index) }
        pcall(function()
            local inv = AshitaCore:GetMemoryManager():GetInventory()
            local it = inv:GetContainerItem(0, act.inv_index)
            local info = it and Data.item(tonumber(it.Id))
            if info then act.name, act.param = info.name, info.id end
        end)
        return act
    end
    return nil
end

-- 0x028 fields (the same bit layout gr_player.lua reads)
local function bits(data, start, count)
    if type(data) ~= 'string' or start + count > #data * 8 then return nil end
    local n = 0
    for i = 0, count - 1 do
        local b = start + i
        n = n + (math.floor(data:byte(math.floor(b / 8) + 1) / 2 ^ (b % 8)) % 2) * 2 ^ i
    end
    return n
end
F._bits = bits

-- ---------------------------------------------------------------- an action that plainly cannot happen
local function has_any(buffs, list)
    for _, id in ipairs(list) do if buffs[id] then return true end end
    return false
end

local function recast_left(action)
    local left = 0
    pcall(function()
        local rc = AshitaCore:GetMemoryManager():GetRecast()
        if action.type == 'spell' then
            left = tonumber(rc:GetSpellTimer(action.param)) or 0
        elseif action.type == 'ja' and action.timer and action.timer ~= 0 and not CHARGED[action.timer] then
            for i = 0, 31 do
                if rc:GetAbilityTimerId(i) == action.timer then left = math.max(left, tonumber(rc:GetAbilityTimer(i)) or 0) end
            end
        end
    end)
    return left
end

-- why the server is sure to refuse this action, or nil. Anything that cannot be read counts as ready.
local function cannot(action)
    local who = Data.who and Data.who() or nil
    local buffs = who and who.buffs or {}
    local kind = action.type
    if has_any(buffs, F.STOPS_ALL) then return 'you cannot act' end
    if kind == 'spell' then
        if SILENCEABLE[action.skill or ''] and has_any(buffs, F.STOPS_SPELL) then return 'silenced' end
        if who and who.mp and action.mp and action.mp > who.mp and not has_any(buffs, MP_CHANGERS) then return 'not enough MP' end
    elseif (kind == 'ja' or kind == 'ws') and has_any(buffs, F.STOPS_ABILITY) then
        return 'amnesia'
    end
    if recast_left(action) > F.RECAST_SLACK then return 'on recast' end
    return nil
end

-- ---------------------------------------------------------------- computing gear for a phase
local function compute(phase, action)
    if not handlers or not handlers.compute then return nil end
    local ok, res = pcall(handlers.compute, phase, action)
    if not ok then
        ST.errors = ST.errors + 1
        log('gear handler error (' .. tostring(phase) .. '): ' .. tostring(res):sub(1, 120))
        return nil
    end
    return type(res) == 'table' and res or nil
end

local function has_gear(res)
    if not res or res.cancel then return false end
    if type(res.set) ~= 'table' then return false end
    return next(res.set) ~= nil
end

-- something to do besides putting on a set (slot locks / unlocks)
local function has_work(res)
    if not res or res.cancel then return false end
    return has_gear(res) or (type(res.locks) == 'table' and #res.locks > 0) or (type(res.unlocks) == 'table' and #res.unlocks > 0)
end

-- What was worn in the slots an action's set is about to change (the "previous set" of Gear Gambits). The first look at a slot wins, so a midcast set
-- over a precast set still remembers the gear from before the action. aftercast() puts back every slot the status gear (idle / engaged / resting) does
-- not name itself; a slot that was empty goes back to empty.
local function remember(set)
    local Sets = deps.sets
    if type(set) ~= 'table' or not Sets or not Data.worn then return end
    ST.undo = ST.undo or {}
    local byId = {}
    for _, w in ipairs((Eq.worn and Eq.worn() or Data.worn()) or {}) do byId[w.slot] = w end
    for _, slot in ipairs(Sets.SLOTS) do
        if set[slot] ~= nil and ST.undo[slot] == nil then
            local w = byId[Sets.SLOT_ID[slot]]
            local info = w and Data.item(w.id)
            if not w then
                ST.undo[slot] = 'empty'
            elseif info then
                local aug = Data.augments and Data.augments(w.extra) or {}
                if #aug > 0 then
                    local texts = {}
                    for _, a in ipairs(aug) do texts[#texts + 1] = a.text end
                    ST.undo[slot] = { name = info.name, augments = texts }
                else
                    ST.undo[slot] = info.name
                end
            end
        end
    end
end
F._remember = remember

-- unlocks first, then the set, then the locks (a lock in the same pass holds the gear just put on)
local function apply(res, why, undoable)
    if type(res.unlocks) == 'table' and #res.unlocks > 0 then Eq.enable(res.unlocks) end
    local out
    if undoable and has_gear(res) then remember(res.set) end
    if has_gear(res) then out = Eq.equip(res.set, why, { tp = Eq.guard_tp() }) end
    if type(res.locks) == 'table' and #res.locks > 0 then Eq.disable(res.locks) end
    return out
end

local function bytes_of(data)
    local t = {}
    for i = 1, #data do t[i] = data:byte(i) end
    return t
end

-- a new target for a held 0x01A (a Lua's change_target): the u32 target id and the u16 target index, little endian
local function patch_target(data, tgt)
    local A = F.LAYOUT.action
    if type(tgt) ~= 'table' or not tgt.id or not tgt.index or #data < A.index + 1 then return data end
    local b = {}
    for i = 1, #data do b[i] = data:byte(i) end
    for i = 0, 3 do b[A.target + i] = math.floor(tgt.id / 256 ^ i) % 256 end
    b[A.index], b[A.index + 1] = tgt.index % 256, math.floor(tgt.index / 256) % 256
    local s = {}
    for i = 1, #b do s[i] = string.char(b[i]) end
    return table.concat(s)
end

local function release(why)
    local h = ST.held
    if not h then return end
    ST.held = nil
    ST.injecting = true
    if h.target and h.id == F.LAYOUT.action.id then
        h.data = patch_target(h.data, h.target)
        h.action.target_id, h.action.target_index = h.target.id, h.target.index
    end
    ST.released[#ST.released + 1] = { data = h.data, id = h.id, expire = now() + 1 }
    local ok = Eq.raw_send(h.id, bytes_of(h.data))
    ST.injecting = false
    ST.counts.released = ST.counts.released + 1
    local kind = h.action.type
    ST.flight = { action = h.action, at = now(), timeoutAt = now() + (F.TIMEOUT[kind] or 5), started = false, sent = ok }
    ST.state = ok and 'casting' or 'idle'
    if not ok then ST.flight, ST.undo = nil, nil end
    log('released ' .. tostring(h.action.name or h.action.type) .. ' (' .. tostring(why) .. ')')
end

-- ---------------------------------------------------------------- the hold
-- packet_out(e): returns true when it held (blocked) the packet; false, 'released' for a packet we released ourselves.
function F.packet_out(e)
    if not enabled() or (type(e) ~= 'table' and type(e) ~= 'userdata') then return false end
    local id = e.id
    if id ~= F.LAYOUT.action.id and id ~= F.LAYOUT.item.id then return false end
    local data = e.data
    if type(data) ~= 'string' then trace('[packet] ' .. string.format('0x%03x', id) .. ': no data (' .. type(data) .. ')') return false end
    -- the client hands over its whole send buffer (512 bytes); the packet itself is as long as its header says. Sent back padded it is ignored,
    -- and a held cast never happens, so cut it to size before anything keeps it
    if #data >= 4 then
        local size = math.floor((data:byte(1) + data:byte(2) * 256) / 512) * 4
        if size >= 4 and size < #data then data = data:sub(1, size) end
    end
    -- every action your client sends is written down before anything can drop it
    local hex = {}
    for i = 1, math.min(#data, 16) do hex[i] = string.format('%02x', data:byte(i)) end
    trace(string.format('[packet] 0x%03x len %d injected=%s blocked=%s releasing=%s state=%s: %s', id, #data, tostring(e.injected), tostring(e.blocked),
        tostring(ST.injecting == true), tostring(ST.state), table.concat(hex, ' ')))
    -- a packet we released ourselves goes straight through
    if ST.injecting then ST.counts.passed = ST.counts.passed + 1 return false, 'released' end
    local t = now()
    for i = #ST.released, 1, -1 do
        local r = ST.released[i]
        if t > r.expire then
            table.remove(ST.released, i)
        elseif r.id == id and r.data == data and (e.injected == nil or e.injected == true) then
            table.remove(ST.released, i)
            ST.counts.passed = ST.counts.passed + 1
            return false, 'released'
        end
    end
    local action = F.decode(id, data)
    if not action then return false end
    -- one at a time: a second action while one is held or in flight passes untouched
    if ST.state ~= 'idle' then
        if ST.flight then ST.flight.other = true end       -- its refusal must not be taken for the one in flight
        ST.counts.passed = ST.counts.passed + 1
        trace('[action] ' .. tostring(action.name or action.type) .. ': passed untouched (another action is ' .. tostring(ST.state) .. ')')
        return false
    end

    local pre = compute('precast', action)
    if pre and pre.cancel then
        e.blocked = true
        log('cancelled ' .. tostring(action.name or action.type) .. ' (by the gear logic)')
        return true
    end
    -- no swap and no hold for an action the server is sure to refuse: the packet goes as it is
    if (not deps.judges or deps.judges(handlers)) then
        local no = cannot(action)
        if no then
            ST.counts.passed = ST.counts.passed + 1
            trace('[action] ' .. tostring(action.name or action.type) .. ': passed, no swap (' .. no .. ')')
            return false
        end
    end
    -- the midcast set is only asked about when the precast set has nothing (same inputs, same action: it would not change the answer)
    if not (has_gear(pre) or has_gear(compute('midcast', action))) then
        ST.counts.passed = ST.counts.passed + 1
        trace('[action] ' .. tostring(action.name or action.type) .. ' (' .. tostring(action.type) .. '): passed, no precast or midcast gear'
            .. (deps.compute_why and deps.compute_why() and (' (' .. deps.compute_why() .. ')') or ''))
        return false
    end
    trace('[action] ' .. tostring(action.name or action.type) .. ' (' .. tostring(action.type) .. '): held for precast gear'
        .. (pre and pre.chosen and #pre.chosen > 0 and (', sets ' .. table.concat(pre.chosen, ' + ')) or ''))

    e.blocked = true
    ST.counts.held = ST.counts.held + 1
    local delay = math.max(0, math.min(F.MAX_DELAY, tonumber(pre and pre.delay) or 0))
    ST.held = { id = id, data = data, action = action, at = t, releaseAt = t + delay, target = pre and pre.target or nil }
    ST.state = 'held'
    ST.last = action
    if has_work(pre) then apply(pre, 'precast ' .. tostring(action.name or action.type), true) end
    -- no cast_delay: the action leaves in this same call, right after the precast packets (equip first, then the action), not at the next present
    -- frame. A cast_delay waits for the tick; an item waits too (its midcast gear goes on just before the release, in the tick).
    if delay == 0 and action.type ~= 'item' then release('same frame') end
    return true
end

-- A manual Wear supplies the status gear until the player leaves that status.
local function pinned_set(who)
    local pin = ST.pin
    if not pin or not who or who.status == nil then return nil end
    if who.status == pin.status and who.sid == pin.sid and who.job == pin.job then return pin.set end
    ST.pin, ST.sig = nil, nil
    return nil
end

-- ---------------------------------------------------------------- aftercast
local function aftercast(why)
    local fl = ST.flight
    ST.flight, ST.state = nil, 'idle'
    ST.counts.aftercast = ST.counts.aftercast + 1
    trace('[action] aftercast: ' .. tostring(why))
    -- an action nobody answered: say how long the server has been silent (12/15 19:10: the map server stopped, every swap "did not go on" and
    -- the trace could not tell that from a bug in the add-on)
    if why == 'timeout' and fl and fl.action and not fl.started then
        trace(string.format('[action] no answer from the server for %s after %.0f s; last packet from the server %s', tostring(fl.action.name or fl.action.type),
            now() - fl.at, ST.inAt and string.format('%.1f s ago', now() - ST.inAt) or 'never seen'))
    end
    if fl and fl.action then fl.action.after = tostring(why):match('^interrupted') and 'interrupted' or 'finished' end
    ST.sig = nil          -- the status gear is put on again even if it looks the same as before the action
    local action = fl and fl.action
    local res = compute('aftercast', action)
    local set = ST.pin and pinned_set(Data.who())
    if set then
        res = res or {}
        res.set = deps.sets.combine(res.set, set)
    end
    -- the gear from before the action comes back in every slot the action changed and the status gear leaves alone
    local undo = ST.undo
    ST.undo = nil
    if undo and next(undo) ~= nil then
        res = res or {}
        res.set = res.set or {}
        for slot, item in pairs(undo) do
            if res.set[slot] == nil then res.set[slot] = item end
        end
    end
    if has_work(res) then apply(res, 'aftercast (' .. tostring(why) .. ')') end
    ST.statusAt = now()
end

-- incoming packets: 0x028 (the action's start and end), 0x029 (a refusal), 0x00A (zone)
function F.packet_in(e)
    if not enabled() or (type(e) ~= 'table' and type(e) ~= 'userdata') then return end
    ST.inAt = now()
    if e.id == 0x00A then
        ST.zoneAt = now()
        ST.sig = nil
        if Eq.clear_pending then Eq.clear_pending() end
        -- the zone ends an action in flight: its end packet never comes. End it when the zone settles (the gear from before comes
        -- back then), not at the cast timeout, which held the status gear and left the cast gear on for up to 15 s in the new zone.
        if ST.flight then ST.flight.timeoutAt = math.min(ST.flight.timeoutAt, ST.zoneAt + F.ZONE_SETTLE) end
        return
    end
    if e.id == 0x050 then Eq.packet_in(e) return end
    local fl = ST.flight
    if not fl then return end
    local who = deps.sid and deps.sid() or nil
    if e.id == 0x028 then
        local actor = bits(e.data, 40, 32)
        if not who or actor ~= who then return end
        local cat, param = bits(e.data, 82, 4), bits(e.data, 86, 16)
        if cat == 8 or cat == 7 or cat == 9 or cat == 12 then
            if param == 24931 then
                local first = not fl.started
                fl.started = true
                fl.timeoutAt = now() + F.TIMEOUT_AFTER_START
                if first and fl.action then
                    local mid = compute('midcast', fl.action)
                    if has_work(mid) then apply(mid, 'midcast ' .. tostring(fl.action.name or fl.action.type), true) end
                end
            else
                aftercast('interrupted')
            end
        elseif cat == 2 or cat == 3 or cat == 4 or cat == 5 or cat == 6 or cat == 14 or cat == 15 then
            aftercast('finished')
        end
    elseif e.id == 0x029 then
        local actor, target, msg = bits(e.data, 32, 32), bits(e.data, 64, 32), bits(e.data, 192, 15)
        if not who or not msg then return end
        if F.DEATH_MESSAGES[msg] then
            if target == who then aftercast('interrupted by death') end
        elseif actor == who and F.CANCEL_MESSAGES[msg] and not (fl.started and fl.other) then
            aftercast('message ' .. msg)
        end
    end
end

-- ---------------------------------------------------------------- once a frame
local function status_word(who)
    local s = who and who.status
    if s == 1 then return 'engaged' end
    if s == 33 then return 'resting' end
    if s == 0 then return 'idle' end
    return nil          -- dead, in a cutscene, crafting, mounted...: nothing to dress
end
F.status_word = status_word

-- A manual Wear (the player picks a set by hand) is pinned: it stays on until the next status change.
-- The pin holds the status, the character and the job it was made in, plus the set that was put on.
function F.wear_manual(set)
    local res, why = Eq.equip(set, 'manual', { tp = Eq.guard_tp() })
    if not res then return nil, why end
    -- only a Wear that really put something on (or found it already on) is pinned
    if res.sent > 0 or res.kept > 0 then
        local who = Data.who()
        if status_word(who) then
            ST.pin = { status = who.status, sid = who.sid, job = who.job, set = Eq.desired() }
        end
    end
    return res
end

-- drop a manual Wear before the status changes (a switch that wore its set is turned off): the next look dresses for the moment again
function F.unpin()
    ST.pin, ST.sig = nil, nil
    ST.statusAt = -100
end

local function sig_of(set)
    local Sets = deps.sets
    return (Sets and Sets.signature(set) or '') .. '|' .. (Eq.locked_text and Eq.locked_text() or '')
end

function F.tick()
    if not enabled() then return end
    local t = now()
    if ST.held and t >= ST.held.releaseAt then
        local h = ST.held
        -- GearSwap order: the precast gear is on when the action leaves (the server fixes the cast time from it); the midcast gear goes on when the
        -- server answers with the start of the cast (packet_in, 0x028 param 24931). An item has no start packet, so its midcast gear goes on now.
        if h.action.type == 'item' then
            local mid = compute('midcast', h.action)
            if has_work(mid) then apply(mid, 'midcast ' .. tostring(h.action.name or h.action.type), true) end
        end
        release('after precast')
    end
    if ST.flight and t >= ST.flight.timeoutAt then aftercast('timeout') end
    if ST.state ~= 'idle' and not ST.pin then return end
    if t - ST.statusAt < F.STATUS_EVERY then
        -- engaging, resting or standing up is dressed at once: a quick look at the status between the full checks
        if t - (ST.peekAt or 0) < F.STATUS_PEEK then return end
        ST.peekAt = t
        local peek = Data.who()
        if not peek or ST.traceStatus == nil or peek.status == ST.traceStatus then return end
    end
    ST.statusAt = t
    if ST.zoneAt and t - ST.zoneAt < F.ZONE_SETTLE then return end
    ST.zoneAt = nil
    local who = Data.who()
    local raw = who and who.status
    if raw ~= ST.traceStatus then
        ST.traceStatus = raw
        trace(string.format('[status] now %s (%s), flow %s%s', tostring(raw), tostring(status_word(who) or 'nothing to dress'), tostring(ST.state),
            ST.pin and ', a manual Wear is pinned until the status changes' or ''))
    end
    if pinned_set(who) then trace_once('pin', '[status] not dressing: a manual Wear holds until the status changes') return end
    if ST.state ~= 'idle' then trace_once('busy', '[status] not dressing: an action is ' .. tostring(ST.state)) return end
    local phase = status_word(who)
    if not phase then trace_once('nophase|' .. tostring(raw), '[status] not dressing: status ' .. tostring(raw) .. ' has no gear moment') return end
    local res = compute(phase, nil)
    if not has_work(res) then
        local why = deps.compute_why and deps.compute_why() or 'the sets of this moment are empty'
        trace_once('nowork|' .. phase .. '|' .. tostring(why), '[' .. phase .. '] not dressing: ' .. tostring(why))
        return
    end
    local sig = phase .. '|' .. sig_of(res.set or {}) .. '|' .. table.concat(res.locks or {}, ',') .. '|' .. table.concat(res.unlocks or {}, ',')
    if sig == ST.sig and t - ST.sigAt < F.STATUS_RECHECK then return end
    if sig ~= ST.sig then
        ST.traceKey = nil
        trace('[' .. phase .. '] dressing: sets ' .. (res.chosen and #res.chosen > 0 and table.concat(res.chosen, ' + ') or '(rows)'))
    end
    ST.sig, ST.sigAt = sig, t
    apply(res, phase)
end

-- drop everything in flight; a held action is released first so it is never lost
function F.flush(why)
    if ST.held then release(why or 'flush') end
    ST.pin, ST.undo = nil, nil
    ST.flight, ST.state = nil, 'idle'
end

function F.held() return ST.held end

return F
