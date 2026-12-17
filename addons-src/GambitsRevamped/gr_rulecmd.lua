--[[
gr_rulecmd.lua: the `!gown rule ...` command strings (the PROPOSED grammar of docs/UI_ENGINE_CONTRACT.md). Pure Lua.

The engine does not have these commands yet. The editor builds and sends them only when the engine reports it has them
(M.ruleCmds); until then every change goes through the existing Rule Set save path. One chat line per operation, at most 118
bytes (a longer add is an add plus one set); every write carries `rev=<n>`. Nothing here is sent: the editor queues the lines.
]]

local V = require('gr_menu')

local C = { MAX_LINE = 118, DEBOUNCE = 0.4 }

local ACTION_ID = { family = 'cast_family', spell = 'cast_spell', ja = 'use_ability' }

-- target, conditions and action of a rule in the engine's vocabulary. nil, why when the rule has a part the engine has no id for.
function C.canon(r)
    if r.canon then return r.canon.t, r.canon.c, r.canon.c2, r.canon.a end
    local t = V.entry_of('target', nil, r.target)
    if not t then return nil, 'unknown_target' end
    local function cond(id, arg)
        if id == nil then return nil end
        local e = V.entry_of('cond', nil, id)
        if not e then return false end
        if e.id == 'always' then return nil end
        local text = e.id
        if arg ~= nil and arg ~= '' then text = text .. ':' .. tostring(arg) end
        if e.neg then text = text .. '!' end
        return text
    end

    local c, c2 = cond(r.cond, r.arg), cond(r.cond2, r.arg2)
    if c == false or c2 == false then return nil, 'unknown_condition' end
    local aid = ACTION_ID[r.kind]
    if not aid then return nil, 'unknown_action' end
    local a = aid
    if r.name and r.name ~= '' then a = a .. ':' .. tostring(r.name) end
    return t.id, c, c2, a
end

local function slot_of(slot)
    return slot == 0 and 'player' or tostring(slot)
end

local function with_rev(parts, rev)
    parts[#parts + 1] = 'rev=' .. tostring(rev or 0)
    return table.concat(parts, ' ')
end

-- the add line(s) of a rule at pos (a number or 'end'). Returns a list of lines, or nil, why.
-- Order: t c c2 a on id rev. What does not fit in 118 bytes (c2, wait, level) goes in one `set` right after the add.
function C.add(slot, pos, r, rev)
    local t, c, c2, a = C.canon(r)
    if not t then return nil, c end
    local function line(with_c2, extras)
        local parts = { '!gown rule add', slot_of(slot), tostring(pos or 'end'), 't=' .. t }
        if c then parts[#parts + 1] = 'c=' .. c end
        if with_c2 and c2 then parts[#parts + 1] = 'c2=' .. c2 end
        parts[#parts + 1] = 'a=' .. a
        if r.on == false then parts[#parts + 1] = 'on=0' end
        if r.rid then parts[#parts + 1] = 'id=' .. r.rid end
        for _, e in ipairs(extras or {}) do parts[#parts + 1] = e end
        return with_rev(parts, rev)
    end

    local extra = {}
    if r.retry and r.retry ~= '' and tonumber(r.retry) and tonumber(r.retry) > 0 then extra[#extra + 1] = 'wait=' .. r.retry end
    if r.level ~= nil then extra[#extra + 1] = 'level=' .. tostring(r.level) end
    local keepC2 = c2 ~= nil and #line(true) <= C.MAX_LINE
    local keepExtra = #extra > 0 and #line(keepC2, extra) <= C.MAX_LINE
    local lines = { line(keepC2, keepExtra and extra or nil) }
    local rest = {}
    if c2 and not keepC2 then rest[#rest + 1] = 'c2=' .. c2 end
    if not keepExtra then
        for _, e in ipairs(extra) do rest[#rest + 1] = e end
    end

    if #rest > 0 and r.rid then
        lines[2] = with_rev({ '!gown rule set', slot_of(slot), r.rid, table.concat(rest, ' ') }, (rev or 0) + 1)
    end

    return lines
end

-- pairs: { { key, value }, ... } with key in t c c2 a on scope wait level
function C.set(slot, rid, pairs_, rev)
    local parts = { '!gown rule set', slot_of(slot), rid }
    for _, p in ipairs(pairs_) do parts[#parts + 1] = p[1] .. '=' .. tostring(p[2]) end
    return with_rev(parts, rev)
end

function C.move(slot, rid, pos, rev)
    return with_rev({ '!gown rule move', slot_of(slot), rid, tostring(pos) }, rev)
end

function C.del(slot, rid, rev)
    return with_rev({ '!gown rule del', slot_of(slot), rid }, rev)
end

function C.dup(slot, rid, rev)
    return with_rev({ '!gown rule dup', slot_of(slot), rid }, rev)
end

-- the keys that differ between two rules, as pairs for C.set (a changed target, condition or action is re-encoded)
function C.diff(old, new)
    local pairs_ = {}
    local ot, oc, oc2, oa = C.canon(old)
    local nt, nc, nc2, na = C.canon(new)
    if not nt then return nil, nc end
    if ot ~= nt then pairs_[#pairs_ + 1] = { 't', nt } end
    if oc ~= nc then pairs_[#pairs_ + 1] = { 'c', nc or '-' } end
    if oc2 ~= nc2 then pairs_[#pairs_ + 1] = { 'c2', nc2 or '-' } end
    if oa ~= na then pairs_[#pairs_ + 1] = { 'a', na } end
    if (old.on ~= false) ~= (new.on ~= false) then pairs_[#pairs_ + 1] = { 'on', new.on == false and 0 or 1 } end
    if (old.retry or '') ~= (new.retry or '') then pairs_[#pairs_ + 1] = { 'wait', (new.retry and new.retry ~= '') and new.retry or 'default' } end
    return pairs_
end

-- ---------------------------------------------------------------- debounce: a held stepper is sent once, 400 ms after the last change
-- pending: a list of { slot, rid, vals = { key = value }, order = { key... }, at }. Same row, same key: the newest value wins.
function C.hold(pending, slot, rid, pairs_, now)
    local e
    for _, p in ipairs(pending) do
        if p.slot == slot and p.rid == rid then e = p end
    end

    if not e then
        e = { slot = slot, rid = rid, vals = {}, order = {} }
        pending[#pending + 1] = e
    end

    for _, p in ipairs(pairs_) do
        if e.vals[p[1]] == nil then e.order[#e.order + 1] = p[1] end
        e.vals[p[1]] = p[2]
    end

    e.at = now
end

-- the lines of every pending edit that has been quiet for 400 ms (removed from `pending`)
function C.due(pending, now, rev)
    local lines, keep = {}, {}
    for _, e in ipairs(pending) do
        if now - e.at >= C.DEBOUNCE then
            local pairs_ = {}
            for _, k in ipairs(e.order) do pairs_[#pairs_ + 1] = { k, e.vals[k] } end
            lines[#lines + 1] = C.set(e.slot, e.rid, pairs_, rev)
        else
            keep[#keep + 1] = e
        end
    end

    for i = #pending, 1, -1 do pending[i] = nil end
    for _, e in ipairs(keep) do pending[#pending + 1] = e end
    return lines
end

return C
