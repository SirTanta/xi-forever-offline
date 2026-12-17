--[[
Gambits Revamped: engine-reply bridge (`[gown-*]` lines <-> UI state).

Pure Lua 5.1 / LuaJIT. No ImGui, no Ashita calls, no I/O. It never sends anything:
`Bridge.cmd.*` only builds the `!gown ...` strings, the transport module sends them.

Truth rule (docs/UI_ENGINE_CONTRACT.md): the UI trusts only engine replies, never its own
request. The G marker is lit ONLY by a `[gown-status]` that says so for that exact slot:
  - mate slot 1..8: owner=1 active=1 (and not paused)
  - the player ('player'): target=player active=1, switch not 0, not paused
Click, assign, prepare, load/stop/hold/row acks never light G. A load/stop/hold ack darkens
the slot until the next status line confirms it. A status older than `settings.stale_after`
seconds drops the slot to unknown (dark).

Usage:
    local Bridge = require('gambits_gown_bridge')
    Bridge.feed(line)            -- every chat/log line the addon receives
    local m = Bridge.marker(2)   -- { marker='G', lit=bool, pulse=bool } (pulse is consumed on read)
    local st = Bridge.state(2)   -- read-only table, see below
    local text = Bridge.cmd.load(2, 'advanced')   -- '!gown load 2 advanced', send it yourself
]]

local M = {}
M.VERSION = 1

local MAX_SLOT = 8
local MAX_LINE = 4096
local MAX_ROWS = 128
local TIERS = { beginner = true, intermediate = true, advanced = true, starter = true, standard = true, full = true }   -- data words and the new level words

-----------------------------------
-- small helpers (all total: bad input returns nil, never throws)
-----------------------------------
local function int(v, lo, hi)
    if type(v) ~= 'string' or #v > 9 or not v:match('^%d+$') then
        return nil
    end
    local n = tonumber(v)
    if (lo and n < lo) or (hi and n > hi) then
        return nil
    end
    return n
end

local function flag(v)
    if v == '1' then
        return true
    elseif v == '0' then
        return false
    end
    return nil
end

-- engine writes '-' for "none"
local function dash(v)
    if v == nil or v == '-' or v == '' then
        return nil
    end
    return v
end

local function ident(v)
    if type(v) == 'string' and #v >= 1 and #v <= 64 and v:match('^[%w_%.%-:]+$') then
        return v
    end
    return nil
end

-- slot key: 1..8, or 'player' (the engine uses slot=player in status/ack and slot=0 in row replies)
local function norm_slot(v)
    if v == 'player' then
        return 'player'
    end
    if type(v) == 'string' then
        v = int(v)
    end
    if type(v) ~= 'number' or v ~= math.floor(v) then
        return nil
    end
    if v == 0 then
        return 'player'
    end
    if v >= 1 and v <= MAX_SLOT then
        return v
    end
    return nil
end

-- chat decoration: ANSI, FFXI colour/auto-translate pairs (0x1E/0x1F + 1 byte), other control bytes
local function clean(s)
    s = s:gsub('\27%[[%d;]*[A-Za-z]', '')
    s = s:gsub('[\30\31][^%[]', '')
    s = s:gsub('[%z\1-\31\127]', ' ')
    return s
end

local function parse_kv(rest)
    local kv = {}
    for k, v in rest:gmatch('([%a_][%w_]*)=(%S*)') do
        if kv[k] == nil then
            kv[k] = v
        end
    end
    return kv
end

-----------------------------------
-- per-tag validators: strict about required keys, tolerant of extra keys.
-- return event table, or nil, reason
-----------------------------------
local V = {}

-- [gown-link] binds the same status's fields that would otherwise arrive
-- past the engine's 150-byte chat limit. A partial frame cannot stand alone.
function V.link(kv)
    local body = kv.b
    if not body or #body > 105 then return end
    local s,i,j,r,m,q,l,d,h,f,v,u,e = body:match(
        '^([1-8]):(%d+):(%u%u%u):(%d+):(%d+):(%d+):(%d+):(%d+):(%d+):([gs][ynu][01][01][01]):([%d%-]+):([%u%-]+):(%d+)$')
    if not (s and int(i,1) and int(r) and int(m,1) and int(q) and int(l) and int(d) and int(h) and int(e)) then return end
    local hash = 1
    for k = 1, #body do hash = (hash * 257 + body:byte(k)) % 999999937 end
    return { tag='link', nx=tostring(hash), slot=int(s), id=int(i), job=j, rev=int(r),
        mid=int(m), nseq=int(q), nlist=int(l), ndel=int(d), nsig=int(h), erev=int(e),
        squad_mode=f:sub(1,1)=='g' and 'gambits' or 'squads',
        squad_actions=({y='on',n='off'})[f:sub(2,2)],
        needs_call=f:sub(3,3)=='1', idle=f:sub(4,4)=='1', out=f:sub(5,5)=='1',
        level=int(v,1,99), sub=u:match('^%u%u%u$') and u or nil }
end

function V.status(kv)
    local slot
    if kv.target == 'player' then
        if kv.slot ~= nil and norm_slot(kv.slot) ~= 'player' then
            return nil, 'bad_slot'
        end
        slot = 'player'
    else
        slot = norm_slot(kv.slot)
        if slot == nil or slot == 'player' then
            return nil, 'bad_slot'
        end
    end

    local owner, active, rev, rows = int(kv.owner, 0, 2), flag(kv.active), int(kv.rev), int(kv.rows)
    if owner == nil or active == nil or rev == nil or rows == nil or kv.job == nil or kv.tier == nil then
        return nil, 'missing_key'
    end

    local ev = {
        tag = 'status', nx = kv.nx, slot = slot, job = dash(kv.job), tier = dash(kv.tier), owner = owner, active = active,
        rev = rev, rows = rows, last = dash(kv.last), target = kv.target == 'player' and 'player' or nil,
        paused = false, reason = dash(kv.reason), needs_call = kv.needs_call == '1', erev = int(kv.erev),
        -- idle=1: Gambits owns her but runs no row (stopped / no Rule Set yet); mode=gambits|squads (the Squad bar)
        idle = flag(kv.idle) == true, squad_mode = (kv.mode == 'gambits' or kv.mode == 'squads') and kv.mode or nil,
        -- the server's read only Buff range switch (set in the launcher): retail | extended; nil from an older engine
        aoe = (kv.aoe == 'retail' or kv.aoe == 'extended') and kv.aoe or nil,
        -- Squads' action switches of this mate as the engine read them: on | off (nil = unreadable or an older engine)
        squad_actions = (kv.squad_actions == 'on' or kv.squad_actions == 'off') and kv.squad_actions or nil,
        -- the roster keys (2026-11-22: the window builds its mate list from these and the party, not from !gsq): the mate's
        -- database id, name, level and sub job; nil when the engine did not send them (an older engine) or wrote '-'
        mid = int(kv.mid), nseq = int(kv.nseq), nlist = int(kv.nlist), ndel = int(kv.ndel), nsig = int(kv.nsig),
        id = int(kv.id), name = ident(dash(kv.name)), level = int(dash(kv.level) or '', 1, 99),
        sub = (dash(kv.sub) and kv.sub:match('^%u%u%u$')) and kv.sub or nil, out = flag(kv.out),
        -- (mate gear ON) gear=<slots that carry stats now> gear_src=squads|set|-: display only (the Gear Sets tab status line)
        gear = int(kv.gear), gear_src = dash(kv.gear_src),
    }
    local paused, switch = flag(kv.paused), flag(kv.switch)
    if slot == 'player' then
        if paused == nil then
            return nil, 'missing_key' -- the player's G needs an explicit paused value
        end
        ev.switch = switch
    end
    ev.paused = paused == true
    if not ev.paused then
        ev.reason = nil
    end
    return ev
end

function V.row(kv)
    local slot = norm_slot(kv.slot)
    local id, on, order, minl = ident(kv.row), flag(kv.on), int(kv.order), int(kv.minLevel)
    if slot == nil or id == nil or on == nil or order == nil or minl == nil then
        return nil, 'missing_key'
    end
    return {
        tag = 'row', slot = slot,
        row = { id = id, on = on, order = order, minLevel = minl, ready_in = int(kv.ready_in) or 0, shared = kv.shared == '1',
              group = ident(kv.group), needs = kv.needs and (kv.needs:gsub('_', ' ')) or nil },
    }
end

function V.ack(kv)
    -- the summary of a load all / stop all / hold all: no id, no owner; counts the window's Activate Gambits Revamped reads
    if kv.slot == 'all' then
        local cmd, ok = ident(kv.cmd), flag(kv.ok)
        if cmd == nil or ok == nil then
            return nil, 'missing_key'
        end
        return { tag = 'ack', slot = 'all', cmd = cmd, ok = ok, loaded = int(kv.loaded) or int(kv.done) or 0, skipped = int(kv.skipped) or 0,
            failed = int(kv.failed) or 0, tier = dash(kv.tier), out = int(kv.out), needs_call = int(kv.needs_call) or (kv.recall == 'needed' and 1 or 0) }
    end
    local slot = norm_slot(kv.slot)
    local cmd, ok, owner = ident(kv.cmd), flag(kv.ok), int(kv.owner, 0, 2)
    if slot == nil or cmd == nil or ok == nil or owner == nil then
        return nil, 'missing_key'
    end
    return { tag = 'ack', slot = slot, cmd = cmd, ok = ok, owner = owner, job = dash(kv.job), on = flag(kv.on),
        needs_call = kv.needs_call == '1' or kv.recall == 'needed',
        -- the live rule edits (`!gown rule ...`): op, row, the slot's rev and edit revision, the reason of a refusal
        op = ident(kv.op), row = dash(kv.row) and ident(kv.row) or nil, rev = int(kv.rev), erev = int(kv.erev), reason = dash(kv.reason) and ident(kv.reason) or nil,
        order = int(kv.order) }
end

-- [gown-rule] slot= row= custom=0|1 src= after= target= action= when= level=: what one stored edit makes the row (the engine's own words)
function V.rule(kv)
    local slot, id = norm_slot(kv.slot), ident(kv.row)
    if slot == nil or id == nil or kv.action == nil or kv.target == nil then
        return nil, 'missing_key'
    end
    return { tag = 'rule', slot = slot, rule = { id = id, custom = kv.custom == '1', src = dash(kv.src), after = dash(kv.after), target = kv.target,
        action = kv.action, when = kv.when or 'none', level = int(kv.level) or 1 } }
end

function V.error(kv)
    local cmd, reason = ident(kv.cmd), ident(kv.reason)
    if cmd == nil or reason == nil then
        return nil, 'missing_key'
    end
    local slot = norm_slot(kv.slot) -- nil for '-' (engine: no slot known)
    return { tag = 'error', slot = slot, cmd = cmd, reason = reason }
end

-- [gown-push] on=0|1: the engine's answer to !gown push. With the push on, a quiet slot is current (the engine sends a line when it changes)
function V.push(kv)
    local on = flag(kv.on)
    if on == nil then
        return nil, 'missing_key'
    end
    return { tag = 'push', on = on }
end

-- [gown-orders] on=0|1 [ask=0|1]: the engine's answer to !gown orders: the server has the squad orders (`!squad attack`, `!squad stop`) of the Ask window;
-- ask = the party request router is on the server (`!ask <words>`). An engine that predates ask sends none: the router was always there then.
function V.orders(kv)
    local on = flag(kv.on)
    if on == nil then
        return nil, 'missing_key'
    end
    return { tag = 'orders', on = on, ask = flag(kv.ask) }
end

-- [gown-switch] bard=0|1 raise=0|1 swap=0|1 gear=0|1: the engine's answer to !gown switch (the player's override switches, 1 = ON; Options > Revamped overrides)
function V.switch(kv)
    local out = { tag = 'switch' }
    local n = 0
    for _, k in ipairs({ 'bard', 'raise', 'swap', 'gear' }) do
        local v = flag(kv[k])
        if v ~= nil then out[k], n = v, n + 1 end
    end
    if n == 0 then
        return nil, 'missing_key'
    end
    return out
end

function V.suggest(kv)
    local job, row, action = ident(kv.job), dash(kv.row), kv.action
    if job == nil or action == nil or action == '' or (row ~= nil and ident(row) == nil) then
        return nil, 'missing_key'
    end
    return { tag = 'suggest', slot = 'player', job = job, row = row, action = action, text = (action:gsub('_', ' ')) }
end

function V.recast(kv)
    local slot, kind, name, left = norm_slot(kv.slot), dash(kv.kind), dash(kv.name), int(kv.left)
    if slot == nil or left == nil or kv.kind == nil or kv.name == nil then
        return nil, 'missing_key'
    end
    if kind ~= nil and ident(kind) == nil then
        return nil, 'bad_value'
    end
    return { tag = 'recast', slot = slot, kind = kind, name = name and name:sub(1, 64) or nil, left = left }
end

-- [gown-hate] slot=2 level=A|1|2|3: how close this member is to the foe's attention (A holds it). Display only.
function V.hate(kv)
    local slot, level = norm_slot(kv.slot), kv.level
    if slot == nil or not (level == 'A' or level == '1' or level == '2' or level == '3') then
        return nil, 'missing_key'
    end
    return { tag = 'hate', slot = slot, level = level }
end

-- [gown-facts] slot=<n|player> job= level= sub= sub_level= sub_set= sub_unlocked= gear_equipped= gear_owned= ...: the shared facts
-- (core/server/gown_facts.lua). Display only: it never lights G or changes a row.
function V.facts(kv)
    local slot = norm_slot(kv.slot)
    local unlocked = flag(kv.sub_unlocked)
    if slot == nil or kv.job == nil or unlocked == nil then
        return nil, 'missing_key'
    end
    return { tag = 'facts', slot = slot, facts = {
        job = dash(kv.job), level = int(kv.level), sub = dash(kv.sub), sub_level = int(kv.sub_level) or 0, sub_set = dash(kv.sub_set),
        sub_unlocked = unlocked, equipped = int(kv.gear_equipped) or 0, owned = int(kv.gear_owned) or 0, source = dash(kv.gear_source),
        unowned = dash(kv.unowned), hp = int(kv.hp), mp = int(kv.mp), tp = int(kv.tp) } }
end

-- [gown-battle] in=0|1 [id=<n> key=<encounter|-> name=<Words_with_underscores> boss=<name|-> hp=<pct|-> adds=<n> left=<seconds|-> phase=<n> form=0|1]:
-- the battlefield the player stands in (core/server/gown_battle.lua). Display only: it never lights G or changes a row. The window's Encounter
-- section appears only while `in` is 1.
function V.battle(kv)
    local inside = flag(kv['in'])
    if inside == nil then
        return nil, 'missing_key'
    end
    if not inside then
        return { tag = 'battle', battle = { inside = false } }
    end
    return { tag = 'battle', battle = {
        inside = true, id = int(kv.id), key = dash(kv.key), name = dash(kv.name) and kv.name:gsub('_', ' ') or nil, boss = dash(kv.boss) and kv.boss:gsub('_', ' ') or nil,
        hp = int(kv.hp), adds = int(kv.adds) or 0, left = int(kv.left), phase = int(kv.phase) or 1, form = flag(kv.form) == true } }
end

-- a line -> event or nil, reason
local function parse_line(line)
    if type(line) ~= 'string' or #line > MAX_LINE then
        return nil, 'not_a_line'
    end
    local s = clean(line)
    local tag, rest = s:match('%[gown%-(%a+)%]%s*(.*)$')
    if tag == nil then
        return nil, 'no_tag'
    end
    local check = V[tag]
    if check == nil then
        return nil, 'unknown_tag'
    end
    return check(parse_kv(rest))
end

-----------------------------------
-- outbound commands: exact `!gown` syntax from core/server/gambitsrevamped/gambitsrevamped.lua. Strings only.
-----------------------------------
local cmd = {}

local function cmd_slot(slot, allow_player)
    local k = norm_slot(slot)
    if k == 'player' then
        if slot == 'player' and allow_player then
            return 'player'
        end
        return nil, 'bad_slot'
    end
    if k == nil then
        return nil, 'bad_slot'
    end
    return tostring(k)
end

local function cmd_switch(on)
    if on == true or on == 1 or on == 'on' then
        return 'on'
    elseif on == false or on == 0 or on == 'off' then
        return 'off'
    end
    return nil, 'bad_switch'
end

-- !gown load <slot> [starter|standard|full] (beginner|intermediate|advanced still work)
function cmd.load(slot, tier)
    local s, err = cmd_slot(slot)
    if not s then
        return nil, err
    end
    if tier == nil or tier == '' then
        return '!gown load ' .. s
    end
    local t = type(tier) == 'string' and tier:lower() or nil
    if not (t and TIERS[t]) then
        return nil, 'bad_tier'
    end
    return '!gown load ' .. s .. ' ' .. t
end

-- !gown load all [tier] / !gown stop all: every squad mate at once (the engine answers per mate, then one slot=all summary)
function cmd.load_all(tier)
    local t = type(tier) == 'string' and tier:lower() or nil
    if t ~= nil and t ~= '' and not TIERS[t] then
        return nil, 'bad_tier'
    end
    return '!gown load all' .. ((t and t ~= '') and (' ' .. t) or '')
end

function cmd.stop_all()
    return '!gown stop all'
end

-- !gown squads off|on all: Squads' own action switches only (nothing of Gambits)
function cmd.squads_all(off)
    return off and '!gown squads off all' or '!gown squads on all'
end

-- !gown stop <slot>
function cmd.stop(slot)
    local s, err = cmd_slot(slot)
    if not s then
        return nil, err
    end
    return '!gown stop ' .. s
end

-- !gown release <slot>   (the ONLY command that gives a mate to Squads: owner 0)
function cmd.release(slot)
    local s, err = cmd_slot(slot)
    if not s then
        return nil, err
    end
    return '!gown release ' .. s
end

-- !gown hold <slot>   (owner 2: Gambits owns the mate and does nothing)
function cmd.hold(slot)
    local s, err = cmd_slot(slot)
    if not s then
        return nil, err
    end
    return '!gown hold ' .. s
end

-- !gown on <slot>: Gambits runs her again (after a stop; /gambit order <mate> resume)
function cmd.on(slot)
    local s, err = cmd_slot(slot)
    if not s then
        return nil, err
    end
    return '!gown on ' .. s
end

-- !gown songs <slot> <word> [word ...]: the Bard keeps the songs ordered (/gambit order <bard> songs ...). Words are letters, digits
-- and the member name after `on`; anything else is refused here.
function cmd.songs(slot, words)
    local s, err = cmd_slot(slot)
    if not s then
        return nil, err
    end
    if type(words) ~= 'table' or #words == 0 or #words > 8 then
        return nil, 'bad_songs'
    end
    for _, w in ipairs(words) do
        if type(w) ~= 'string' or not w:match('^[%w]+$') or #w > 20 then
            return nil, 'bad_songs'
        end
    end
    return '!gown songs ' .. s .. ' ' .. table.concat(words, ' ')
end

-- !gown gear <slot|party>: the engine reads the mate gear orders again (the add-on wrote them to the mates' set file), puts on what they change
-- and says what is in force (/gambit order <mate|party> gear ...; owner 12/10)
function cmd.gear(target)
    if target == 'party' then
        return '!gown gear party'
    end
    local s, err = cmd_slot(target)
    if not s then
        return nil, err
    end
    return '!gown gear ' .. s
end

-- !gown row <slot|player> <rowId> on|off
function cmd.row(slot, row_id, on)
    local s, err = cmd_slot(slot, true)
    if not s then
        return nil, err
    end
    local id = ident(row_id)
    if id == nil then
        return nil, 'bad_row'
    end
    local sw, e2 = cmd_switch(on)
    if not sw then
        return nil, e2
    end
    return '!gown row ' .. s .. ' ' .. id .. ' ' .. sw
end

-- !gown set <slot> <rowId> <key> <value|default>   (a row's setting key; the engine applies it at once)
function cmd.set(slot, row_id, key, value)
    local s, err = cmd_slot(slot, true)
    if not s then
        return nil, err
    end
    local id, k = ident(row_id), type(key) == 'string' and key:lower() or nil
    if id == nil then
        return nil, 'bad_row'
    end
    if not (k and k:match('^[%a_][%w_]*$') and #k <= 24) then
        return nil, 'bad_key'
    end
    local v
    if value == nil or value == 'default' then
        v = 'default'
    else
        local n = tonumber(value)
        if n == nil or n < 0 or n > 100000 then
            return nil, 'bad_value'
        end
        v = (n == math.floor(n)) and string.format('%d', n) or string.format('%.1f', n)
    end
    return '!gown set ' .. s .. ' ' .. id .. ' ' .. k .. ' ' .. v
end

-- !gown status [slot]   /   !gown player status
function cmd.status(slot)
    if slot == nil then
        return '!gown status'
    end
    if slot == 'player' then
        return '!gown player status'
    end
    local s, err = cmd_slot(slot)
    if not s then
        return nil, err
    end
    return '!gown status ' .. s
end

-- !gown player <JOB> on|off
function cmd.player(job, on)
    local j = type(job) == 'string' and job:upper() or nil
    if not (j and j:match('^%u%u%u$')) then
        return nil, 'bad_job'
    end
    local sw, err = cmd_switch(on)
    if not sw then
        return nil, err
    end
    return '!gown player ' .. j .. ' ' .. sw
end

function cmd.player_status()
    return '!gown player status'
end

-- !gown status [slot] machine: the menu's request. `machine` = the [gown-status] and [gown-row] lines only (no human lines), which the
-- addon hides from chat. slot nil = every mate.
function cmd.refresh(slot)
    if slot == nil then
        return '!gown status machine'
    end
    local s, err = cmd_slot(slot)
    if not s then
        return nil, err
    end
    return '!gown status ' .. s .. ' machine'
end

-- !gown orders: does the server have the squad orders of the Ask window? The engine answers one [gown-orders] on=0|1 line
function cmd.orders()
    return '!gown orders'
end

-- !gown debug report: the engine's read only view for the add-on's Debug report; it answers with [gown-debug] lines and changes nothing (only on the button press)
function cmd.debug_report()
    return '!gown debug report'
end

-- !gown why snap: the engine keeps the row by row reasons of its next decisions for 30 s (memory only), for the Debug report that follows
function cmd.why_snap()
    return '!gown why snap'
end

-- !gown push on|off: ask the engine to send one [gown-status] line when a slot changes (default off, per player)
function cmd.push(on)
    local sw, err = cmd_switch(on)
    if not sw then
        return nil, err
    end
    return '!gown push ' .. sw
end

-- !gown switch [bard|raise|swap|gear [on|off]]: the player's own override switches (stored on the server). No argument = report.
local SWITCH_NAMES = { bard = true, raise = true, swap = true, gear = true }
function cmd.switch(name, on)
    if name == nil then
        return '!gown switch'
    end
    if not SWITCH_NAMES[name] then
        return nil, 'bad_switch'
    end
    local sw, err = cmd_switch(on)
    if not sw then
        return nil, err
    end
    return '!gown switch ' .. name .. ' ' .. sw
end

function cmd.list()
    return '!gown list'
end

-- !gown mode gambits|squads (the Squad bar toggle)
function cmd.mode(word)
    if word ~= 'gambits' and word ~= 'squads' then
        return nil, 'bad_mode'
    end
    return '!gown mode ' .. word
end

-- !gown facts <slot|player> machine: the shared facts line only (hidden by the QUIET filter like every [gown-*] line)
function cmd.facts(slot)
    if slot == 'player' then
        return '!gown facts player machine'
    end
    local s, err = cmd_slot(slot)
    if not s then
        return nil, err
    end
    return '!gown facts ' .. s .. ' machine'
end

-- !gown battle machine: the battlefield line only ([gown-battle]); the window asks once when it opens, the push keeps it current
function cmd.battle()
    return '!gown battle machine'
end

-- !gown rule set|add|move|del|reset|order <slot|player> <row> [k=v ...]   (core/server/gown_rules.lua). pairs = { { key, value }, ... } or
-- words already formed ('up', 'to=3'). A value is one word: the caller encodes spaces (gown_rules: `_` in a label, %XX elsewhere).
local RULE_OPS = { set = true, add = true, move = true, del = true, reset = true, order = true }
function cmd.rule(op, slot, row, pairs_)
    if not RULE_OPS[op] then
        return nil, 'bad_op'
    end
    local s, err = cmd_slot(slot, true)
    if not s then
        return nil, err
    end
    if op ~= 'order' and ident(row) == nil then
        return nil, 'bad_row'
    end
    local parts = { '!gown rule', op, s, tostring(row) }
    for _, p in ipairs(pairs_ or {}) do
        local w = type(p) == 'table' and (tostring(p[1]) .. '=' .. tostring(p[2])) or tostring(p)
        if w:find('%s') then
            return nil, 'bad_value'
        end
        parts[#parts + 1] = w
    end
    return table.concat(parts, ' ')
end

-- !gown rules show|clear|load <slot|player> [file]
function cmd.rules(op, slot, file)
    if op ~= 'show' and op ~= 'clear' and op ~= 'load' then
        return nil, 'bad_op'
    end
    local s, err = cmd_slot(slot, true)
    if not s then
        return nil, err
    end
    if file ~= nil and not tostring(file):match('^[%w_%-%.]+$') then
        return nil, 'bad_file'
    end
    return '!gown rules ' .. op .. ' ' .. s .. (file and (' ' .. file) or '')
end

-----------------------------------
-- instance (the module is the default instance; Bridge.new() makes an isolated one, handy for tests)
-----------------------------------
local function new_instance()
    local B = { VERSION = M.VERSION, cmd = cmd, parse_line = parse_line }
    B.settings = {
        stale_after = 15, -- seconds without a [gown-status] before a slot is unknown/dark (off while the engine push is confirmed)
        stale_default = 15, -- what stale_after goes back to when [gown-push] on=0 arrives
        pulse_window = 2, -- seconds a confirmed-activation pulse may wait to be read
        pulse_from_unknown = true, -- pulse on the first confirmed active=1 after unknown/stale too
        now = nil, -- optional clock function; default os.time
    }
    B.last_error = nil -- an [gown-error] with no usable slot

    local slots = {}
    local aoe_range = nil -- 'retail' | 'extended' from the newest [gown-status] that carried aoe=
    local squad_mode = nil -- 'gambits' | 'squads' from the newest [gown-status] that carried mode=

    local function now_()
        local f = B.settings.now
        if type(f) == 'function' then
            local ok, t = pcall(f)
            if ok and type(t) == 'number' then
                return t
            end
        end
        return os.time()
    end

    local function fresh(k)
        return {
            slot = k, known = false, unknown = true, stale = false,
            job = nil, tier = nil, owner = nil, active = false, rev = nil,
            paused = false, pause_reason = nil, switch = nil, mode = k == 'player' and 'unknown' or nil,
            rows = {}, rows_count = 0, last = nil, error = nil, last_ack = nil, suggest = nil, recasts = {}, rules = {}, erev = nil, rule_acks = 0,
            lit = false, status_at = nil, pulse_count = 0, needs_call = false,
            _pulse = false, _pulse_at = 0, _collect = false, _expect = 0, _got = 0, _started = false, status_seq = 0,
        }
    end

    local function get(k)
        local st = slots[k]
        if st == nil then
            st = fresh(k)
            slots[k] = st
        end
        return st
    end

    local function set_mode(st)
        if st.slot ~= 'player' then
            return
        end
        local on = st.switch
        if on == nil then
            on = st.active or st.paused
        end
        if st.unknown then
            st.mode = 'unknown'
        elseif not on then
            st.mode = 'off'
        elseif st.paused then
            st.mode = 'paused'
        elseif st.active then
            st.mode = 'running'
        else
            st.mode = 'waiting'
        end
    end

    local function darken(st)
        st.lit = false
        st.active = false
        st._pulse = false
    end

    -- stale drop: no status line for stale_after seconds -> unknown and dark (rows stay as last seen)
    local function refresh(st, now)
        if st.status_at ~= nil and not st.unknown and now - st.status_at > B.settings.stale_after then
            st.unknown, st.stale = true, true
            darken(st)
            set_mode(st)
        end
    end

    local links = {}
    local function apply_link(ev, now)
        ev.at = now
        links[ev.slot] = ev
    end
    local function apply_status(ev, now)
        local link = links[ev.slot]
        links[ev.slot] = nil
        if ev.nx then
            ev.mid, ev.nseq, ev.nlist, ev.ndel, ev.nsig = nil, nil, nil, nil, nil
            if link and link.nx == ev.nx and link.id == ev.id and link.rev == ev.rev and link.job == ev.job
               and now >= link.at and now - link.at <= 3 then
                ev.mid, ev.nseq, ev.nlist, ev.ndel, ev.nsig = link.mid, link.nseq, link.nlist, link.ndel, link.nsig
                ev.squad_mode, ev.squad_actions = link.squad_mode, link.squad_actions
                ev.needs_call, ev.idle, ev.out = link.needs_call, link.idle, link.out
                ev.level, ev.sub, ev.erev = link.level, link.sub, link.erev
            end
        end
        local st = get(ev.slot)
        refresh(st, now)
        local was_unknown = st.unknown
        local was_lit = st.lit

        st.known, st.unknown, st.stale = true, false, false
        st.job, st.tier, st.owner, st.active, st.rev = ev.job, ev.tier, ev.owner, ev.active, ev.rev
        -- last = the row the engine says acted last (a row id, no time): the addon notes when it first saw a new one (display only)
        if ev.last ~= st.last then st.last_at = ev.last and now or nil end
        st.rows_count, st.last, st.target = ev.rows, ev.last, ev.target
        st.needs_call = ev.needs_call == true
        if ev.erev ~= nil then st.erev = ev.erev end
        st.paused, st.pause_reason = ev.paused, ev.reason
        if ev.slot ~= 'player' then
            -- roster: out = the mate is in the party (the engine writes job=- for a slot that is not out); a name, id, level or sub
            -- the engine did not send keeps the last one seen (an older engine never sends a name: the party supplies it)
            st.out = ev.out
            if st.out == nil then st.out = ev.job ~= nil end
            st.mid, st.nseq, st.nlist, st.ndel, st.nsig = ev.mid, ev.nseq, ev.nlist, ev.ndel, ev.nsig
            st.id = ev.id or st.id
            st.name = ev.name and (ev.name:gsub('_', ' ')) or st.name
            if st.out then st.level, st.sub = ev.level or st.level, ev.sub end
        end
        st.status_at = now
        st.status_seq = (st.status_seq or 0) + 1
        if ev.slot == 'player' then
            st.switch = ev.switch
        else
            st.idle = ev.idle
            st.squad_actions = ev.squad_actions
            st.gear, st.gear_src = ev.gear, ev.gear_src
        end
        if ev.squad_mode ~= nil then
            squad_mode = ev.squad_mode
        end
        if ev.aoe ~= nil then
            aoe_range = ev.aoe
        end

        local lit
        if ev.slot == 'player' then
            lit = ev.active and ev.target == 'player' and not ev.paused and ev.switch ~= false
        else
            lit = ev.owner == 1 and ev.active and not ev.paused
        end
        st.lit = lit and true or false

        if st.lit and not was_lit then
            if (not was_unknown) or B.settings.pulse_from_unknown then
                st._pulse, st._pulse_at = true, now
                st.pulse_count = st.pulse_count + 1
            end
        elseif not st.lit then
            st._pulse = false
        end

        -- the [gown-row] lines that follow this status replace the row list
        st._expect, st._got, st._started, st._collect = ev.rows, 0, false, ev.rows > 0
        if ev.rows == 0 then
            st.rows = {}
        end
        set_mode(st)
    end

    local function apply_row(ev, now)
        local st = get(ev.slot)
        refresh(st, now)
        local r = ev.row
        if st._collect then
            if not st._started then
                st.rows, st._started = {}, true
            end
            if #st.rows < MAX_ROWS then
                st.rows[#st.rows + 1] = r
            end
            st._got = st._got + 1
            if st._got >= st._expect then
                st._collect = false
            end
            return
        end
        for i = 1, #st.rows do
            if st.rows[i].id == r.id then
                st.rows[i] = r
                return
            end
        end
        if #st.rows < MAX_ROWS then
            st.rows[#st.rows + 1] = r
        end
    end

    local function apply_ack(ev, now)
        if ev.slot == 'all' then
            -- B.all_ack: the newest summary (cmd, ok, loaded, skipped, failed, out, needs_call, at); per-mate state comes from their own lines
            if ev.cmd == 'load' then B.load_seq = (B.load_seq or 0) + 1 end   -- the n-th answer to a bulk load: answers come in the order the loads went out
            B.all_ack = { cmd = ev.cmd, ok = ev.ok, loaded = ev.loaded, skipped = ev.skipped, failed = ev.failed, out = ev.out,
                needs_call = ev.needs_call, at = now, seq = B.load_seq }
            -- (the bard stayed Active after Stop all) the summary of a stop / hold covers EVERY roster mate: the engine sends no per-mate ack
            -- for one it skips (already idle, Squads' own), and a lost line must not leave the old active=1 on screen. Nobody is lit after it;
            -- the status that follows is the proof (a mate still active shows lit again).
            if (ev.cmd == 'stop' or ev.cmd == 'hold') and ev.ok and (ev.failed or 0) == 0 then
                for k, st in pairs(slots) do
                    if type(k) == 'number' and st.lit then
                        darken(st)
                        set_mode(st)
                    end
                end
            end
            return
        end
        local st = get(ev.slot)
        refresh(st, now)
        st._collect = false
        st.last_ack = { cmd = ev.cmd, ok = ev.ok, owner = ev.owner, at = now, needs_call = ev.needs_call }      -- needs_call: one mate's Activate recalls
        if ev.ok then
            st.error = nil
        end
        if ev.cmd == 'rule' then
            -- one answer per rule command: the window counts them to know a save was applied (rule_acks / rule_fails)
            st.rule_acks = (st.rule_acks or 0) + 1
            if not ev.ok then st.rule_fails = (st.rule_fails or 0) + 1 end
            st.last_rule = { op = ev.op, row = ev.row, ok = ev.ok, rev = ev.rev, erev = ev.erev, reason = ev.reason, order = ev.order, at = now }
            if ev.erev ~= nil then st.erev = ev.erev end
            if ev.rev ~= nil then st.rev = ev.rev end
            if ev.ok and (ev.op == 'del' or ev.op == 'reset') and ev.row then st.rules[ev.row] = nil end
            if ev.ok and (ev.op == 'rules_clear' or ev.op == 'rules_load') then st.rules = {} end
            st.rules_ver = (st.rules_ver or 0) + 1
            set_mode(st)
            return
        end

        if ev.slot ~= 'player' and (ev.cmd == 'load' or ev.cmd == 'stop' or ev.cmd == 'hold' or ev.cmd == 'release') then
            -- ownership changed (or failed); activity is unconfirmed until the next status line
            st.owner = ev.owner
            st.needs_call = ev.owner ~= 0 and ev.needs_call == true
            darken(st)
            st.unknown, st.stale, st.known = false, false, true
            st.status_at = now
        elseif ev.slot == 'player' and ev.cmd == 'player' and ev.ok and ev.on ~= nil then
            if ev.job == nil or st.job == nil or ev.job == st.job then
                st.switch = ev.on
                if not ev.on then
                    darken(st)
                    st.paused, st.pause_reason = false, nil
                end
            end
        end
        set_mode(st)
    end

    local function apply_error(ev, now)
        local rec = { cmd = ev.cmd, reason = ev.reason, at = now }
        if ev.slot == nil then
            if ev.cmd == 'load' then B.load_seq = (B.load_seq or 0) + 1 rec.seq = B.load_seq end
            B.last_error = rec
            return
        end
        -- an error never lights or darkens G by itself; only status/ack lines do
        get(ev.slot).error = rec
    end

    local function apply_suggest(ev, now)
        get('player').suggest = { job = ev.job, row = ev.row, action = ev.action, text = ev.text, at = now }
    end

    local function apply_facts(ev, now)
        local f = ev.facts
        f.at = now
        get(ev.slot).facts = f
    end

    local battle = nil
    local function apply_battle(ev, now)
        battle = ev.battle
        battle.at = now
    end

    local function apply_hate(ev, now)
        get(ev.slot).hate = { level = ev.level, at = now }
    end

    local function apply_recast(ev, now)
        local st = get(ev.slot)
        if ev.name == nil then
            st.recasts = {}
            return
        end
        st.recasts[ev.name] = { kind = ev.kind, left = ev.left, at = now }
    end

    -- push confirmed: a slot that stays quiet is not stale, so the 15 s silence rule is off while the push is on (no polling exists)
    local function apply_rule(ev, now)
        local st = get(ev.slot)
        st.rules = st.rules or {}
        ev.rule.at = now
        st.rules[ev.rule.id] = ev.rule
        st.rules_ver = (st.rules_ver or 0) + 1
    end

    local function apply_push(ev, now)
        B.push = ev.on == true
        B.settings.stale_after = B.push and math.huge or B.settings.stale_default
    end

    local function apply_orders(ev)
        B.orders = ev.on == true
        if ev.ask == nil then B.requests = true else B.requests = ev.ask == true end      -- no ask key = an engine from before the flag, which had the router
    end

    -- the override switches the engine reports (nil = not heard yet: the window shows the default, ON)
    local function apply_switch(ev)
        B.switch = B.switch or {}
        for _, k in ipairs({ 'bard', 'raise', 'swap', 'gear' }) do
            if ev[k] ~= nil then B.switch[k] = ev[k] end
        end
    end

    local APPLY = {
        orders = apply_orders, switch = apply_switch, link = apply_link, status = apply_status, row = apply_row, ack = apply_ack, error = apply_error,
        suggest = apply_suggest, recast = apply_recast, push = apply_push, hate = apply_hate, facts = apply_facts, rule = apply_rule,
        battle = apply_battle,
    }

    -- Feed one line (or several, split on newlines). Returns accepted_count, events.
    -- Never throws; lines that are not engine replies, or are malformed, are ignored.
    function B.feed(line, now)
        local accepted, events = 0, {}
        if type(line) ~= 'string' then
            return 0, events
        end
        local t = type(now) == 'number' and now or now_()
        if #line > MAX_LINE * 16 then
            return 0, events
        end
        for one in (line .. '\n'):gmatch('([^\r\n]*)[\r\n]') do
            if one ~= '' then
                local ok, ev = pcall(parse_line, one)
                if ok and ev ~= nil then
                    local ok2 = pcall(APPLY[ev.tag], ev, t)
                    if ok2 then
                        accepted = accepted + 1
                        events[#events + 1] = ev
                    end
                end
            end
        end
        return accepted, events
    end

    -- the battlefield the engine last reported ([gown-battle]): { inside = false } or { inside = true, key, name, boss, hp, adds, left, phase, form }; nil until a line came
    function B.battle()
        return battle
    end

    -- the squad mode the engine reported last ('gambits' | 'squads'), nil until a [gown-status] carried it
    function B.squad_mode()
        return squad_mode
    end

    -- the Buff range the engine reported last ('retail' | 'extended'), nil until a [gown-status] carried it. Read only (the launcher sets it)
    function B.aoe_range()
        return aoe_range
    end

    -- the mate slots (numbers, ascending) the engine has sent a [gown-status] line for: the window's roster
    function B.slots()
        local out = {}
        for k, st in pairs(slots) do
            if type(k) == 'number' and st.status_at ~= nil then out[#out + 1] = k end
        end
        table.sort(out)
        return out
    end

    -- true once any [gown-status] line for a mate (or the player) arrived: the engine has answered
    function B.answered()
        for _, st in pairs(slots) do
            if st.status_at ~= nil then return true end
        end
        return false
    end

    -- read-only state for a slot (1..8 or 'player'); nil for an invalid slot
    function B.state(slot, now)
        local k = norm_slot(slot)
        if k == nil then
            return nil
        end
        local st = get(k)
        refresh(st, type(now) == 'number' and now or now_())
        return st
    end

    -- { marker = 'G', lit = bool, pulse = bool }. pulse is true once per confirmed activation, then consumed.
    function B.marker(slot, now)
        local t = type(now) == 'number' and now or now_()
        local k = norm_slot(slot)
        if k == nil then
            return { marker = 'G', lit = false, pulse = false }
        end
        local st = get(k)
        refresh(st, t)
        local pulse = false
        if st.lit and st._pulse then
            pulse = (t - st._pulse_at) <= B.settings.pulse_window
        end
        st._pulse = false
        return { marker = 'G', lit = st.lit == true, pulse = pulse }
    end

    -- same as marker but does not consume the pulse
    function B.peek(slot, now)
        local t = type(now) == 'number' and now or now_()
        local k = norm_slot(slot)
        if k == nil then
            return { marker = 'G', lit = false, pulse = false }
        end
        local st = get(k)
        refresh(st, t)
        return { marker = 'G', lit = st.lit == true, pulse = st.lit and st._pulse and (t - st._pulse_at) <= B.settings.pulse_window or false }
    end

    -- the hate level of one member (nil when none was reported in the last 30 s); display only, it never lights G
    function B.hate(slot, now)
        local k = norm_slot(slot)
        local st = k ~= nil and slots[k] or nil
        local t = type(now) == 'number' and now or now_()
        if st and st.hate and (t - st.hate.at) <= 30 then
            return st.hate.level
        end
        return nil
    end

    -- apply the stale timeout to every slot (call once per frame/second if you want state() side-effect free)
    function B.tick(now)
        local t = type(now) == 'number' and now or now_()
        for _, st in pairs(slots) do
            refresh(st, t)
        end
    end

    function B.reset(slot)
        if slot == nil then
            slots = {}
            B.last_error = nil
            return
        end
        local k = norm_slot(slot)
        if k ~= nil then
            slots[k] = nil
        end
    end

    return B
end

local default = new_instance()
default.new = new_instance

return default
