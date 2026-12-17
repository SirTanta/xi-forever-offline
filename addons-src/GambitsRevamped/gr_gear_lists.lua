--[[
gr_gear_lists.lua: the Gear Gambit List model (Gear Gambits core). Pure data and logic; nothing here reads the game or sends anything.

A Gear Gambit List is gear logic written as Gambit lines, the same shape as every other Gambit List:

    left condition  >  right action           e.g.   Self: engaged  >  Wear set: Engaged

A LINE:  { id = 'g3', on = true, when = { { cond = 'phase', args = { phase = 'engaged' }, neg = false }, ... },
           act = { type = 'wear_set', set = 'Engaged' }, stop = false }
ACTIONS: wear_set { set }, wear_item { slot, item }, lock_slot { slot }, unlock_slot { slot }.

Evaluation (eval): for a phase (idle, engaged, resting, precast, midcast, aftercast) every ON line whose conditions are all true fires, top to
bottom, and its action is appended to the result. Later lines layer over earlier ones (set_combine semantics: a later set wins the slots it
names), so "Wear set: Idle" at the top and "In town > Wear set: Town" below it works. A line with stop = true ends the pass. A condition that
cannot be read (nil) makes its line not fire; it is never guessed.

Conditions (CONDS) include the existing Gambits ids (hp_below, mp_below, tp_at_least, has_status, missing_status, ...) which the player
evaluator (gr_player.lua COND) answers when it is attached through set_cond_lib; the rest are answered here from the snapshot.

Templates: template(job, tier) builds the Starter / Standard / Full list of a job (data keys Beginner / Intermediate / Advanced).
They name sets the player fills in; a line that names a set that does not exist is skipped with a log line, never an error.
]]

local L = { VERSION = 1 }

L.TIERS = { 'Beginner', 'Intermediate', 'Advanced' }
L.TIER_WORD = { Beginner = 'Starter', Intermediate = 'Standard', Advanced = 'Full' }
L.PHASES = { 'idle', 'engaged', 'resting', 'precast', 'midcast', 'aftercast' }
L.ACTION_PHASES = { precast = true, midcast = true, aftercast = true }
L.ACTION_TYPES = { 'spell', 'ja', 'ws', 'item', 'ranged' }
L.ARROW = ' > '

local condLib
-- the player evaluator's COND table (gr_player.lua P.COND); optional
function L.set_cond_lib(c) condLib = c end
-- the player evaluator for one condition of a rule line, with its target rule (gr_player.lua P.rule_true); optional
local ruleLib
function L.set_rule_lib(f) ruleLib = f end

-- common effects by the engine's names (a fallback; the evaluator's own table answers first when attached)
local BUFF_IDS = { COVER = 114, SLEEP = 2, POISON = 3, PARALYSIS = 4, BLINDNESS = 5, SILENCE = 6, PETRIFICATION = 7, CURSE = 9, STUN = 10, BIND = 11,
    WEIGHT = 12, SLOW = 13, CHARM = 14, DOOM = 15, AMNESIA = 16, TERROR = 28, PLAGUE = 31, HASTE = 33, STONESKIN = 37, PROTECT = 40, SHELL = 41,
    REGEN = 42, REFRESH = 43, INVISIBLE = 69, SNEAK = 71, PHALANX = 116, SNEAK_ATTACK = 65, BARRAGE = 73, TRICK_ATTACK = 87,
    CHAIN_AFFINITY = 164, BURST_AFFINITY = 165, SUBLIMATION_ACTIVATED = 187, SEIGAN = 354 }

local COND = {}
L.COND = COND

local function num(v) return tonumber(v) end

COND.always = function() return true end
COND.phase = function(a, ctx) return ctx.phase == tostring(a.phase) end
COND.in_phase = COND.phase
-- any of precast / midcast / aftercast
COND.during_action = function(_, ctx) return L.ACTION_PHASES[ctx.phase] == true end
COND.status = function(a, ctx)
    if ctx.status == nil then return nil end
    return ctx.status == tostring(a.status)
end
COND.in_town = function(_, ctx) if ctx.in_town == nil then return nil end return ctx.in_town == true end
COND.not_in_town = function(_, ctx) if ctx.in_town == nil then return nil end return ctx.in_town ~= true end
COND.hp_below = function(a, ctx) local n = num(a.n) if n == nil or ctx.s.hpp == nil then return nil end return ctx.s.hpp < n end
COND.hp_above = function(a, ctx) local n = num(a.n) if n == nil or ctx.s.hpp == nil then return nil end return ctx.s.hpp > n end
COND.mp_below = function(a, ctx) local n = num(a.n) if n == nil or ctx.s.mpp == nil then return nil end return ctx.s.mpp < n end
COND.mp_above = function(a, ctx) local n = num(a.n) if n == nil or ctx.s.mpp == nil then return nil end return ctx.s.mpp > n end
COND.tp_at_least = function(a, ctx) local n = num(a.n) if n == nil or ctx.s.tp == nil then return nil end return ctx.s.tp >= n end
COND.tp_below = function(a, ctx) local n = num(a.n) if n == nil or ctx.s.tp == nil then return nil end return ctx.s.tp < n end

local function buff_state(a, ctx)
    if condLib and condLib.has_status then
        local ok, v = pcall(condLib.has_status, a, { s = ctx.s, tgt = { kind = 'self' }, keys = {} })
        if ok and v ~= nil then return v end
    end
    local id = BUFF_IDS[tostring(a.effect or ''):upper()]
    if not id or type(ctx.s.buffs) ~= 'table' then return nil end
    return ctx.s.buffs[id] == true
end
COND.has_status = function(a, ctx) return buff_state(a, ctx) end
COND.missing_status = function(a, ctx) local v = buff_state(a, ctx) if v == nil then return nil end return not v end

local function lower(v) return tostring(v or ''):lower() end
COND.action_type = function(a, ctx) if not ctx.action then return nil end return lower(ctx.action.type) == lower(a.type) end
COND.action_name = function(a, ctx)
    if not ctx.action or not ctx.action.name then return nil end
    -- the apostrophe is not compared: "Warrior's Charge" and "Warriors Charge" are one ability
    local have = lower(ctx.action.name):gsub("'", '')
    local want = lower(a.name):gsub("'", '')
    if a.contains then return have:find(want, 1, true) ~= nil end
    if a.prefix then return have:sub(1, #want) == want end
    return have == want
end
-- the action is aimed at you (a cure on yourself); unread when the target or your id is not known
COND.target_self = function(_, ctx)
    if not ctx.action or not ctx.action.target_id or not (ctx.s and ctx.s.sid) then return nil end
    return ctx.action.target_id == ctx.s.sid
end
COND.action_skill = function(a, ctx) if not ctx.action or not ctx.action.skill then return nil end return lower(ctx.action.skill) == lower(a.skill) end
COND.action_element = function(a, ctx) if not ctx.action or not ctx.action.element then return nil end return lower(ctx.action.element) == lower(a.element) end
COND.mode_is = function(a, ctx)
    local m = ctx.modes and ctx.modes[tostring(a.mode)]
    if m == nil then return nil end
    return lower(m) == lower(a.value)
end

-- a manual switch of the Gear tab or the mini window (supertank, hold, rr): false when it is off or unknown, never unread
COND.switch_on = function(a, ctx) return type(ctx.switches) == 'table' and ctx.switches[tostring(a.name or '')] == true end
-- automatic conditions: Vana'diel night (17:00 to 7:00), the action's element is the day's, you dual wield; unread when the host gives no data
COND.night = function(_, ctx) if ctx.vana_min == nil then return nil end return ctx.vana_min >= 1020 or ctx.vana_min < 420 end
COND.day_element = function(_, ctx)
    if not ctx.action or not ctx.action.element or not ctx.day_element then return nil end
    return lower(ctx.action.element) == lower(ctx.day_element)
end
COND.dual_wield = function(_, ctx) if ctx.dual == nil then return nil end return ctx.dual == true end

-- ---------------------------------------------------------------- evaluation
local function cond_fn(id)
    if COND[id] then return COND[id] end
    if condLib and condLib[id] then
        return function(a, ctx)
            local args = {}
            for k, v in pairs(a or {}) do args[k] = v end
            args.who = args.who or 'self'
            return condLib[id](args, { s = ctx.s, tgt = { kind = 'self' }, keys = {}, foe = ctx.foe })
        end
    end
    return nil
end

-- one line against a context: true, false, or nil + why (a condition that cannot be read)
function L.line_state(line, ctx)
    if type(line) ~= 'table' or line.on == false then return false, 'off' end
    for _, c in ipairs(line.when or {}) do
        local ok, v, why
        -- a condition of a rule (My rules) carries its target rule: the player's own evaluator reads it (an ally, the foe, the party), the gear
        -- moments and the self numbers stay here
        if c.rule and ruleLib and (c.rule ~= 'self' or not COND[c.cond]) then
            ok, v, why = pcall(ruleLib, c.rule, c)
            if ok and v == nil and why == 'unknown' then ok = false end
        end
        if not ok then
            local f = cond_fn(c.cond)
            if not f then return nil, 'unknown condition ' .. tostring(c.cond) end
            ok, v = pcall(f, c.args or {}, ctx)
        end
        if not ok or v == nil then return nil, 'cannot read ' .. tostring(c.cond) end
        if c.neg then v = not v end
        if not v then return false, 'waits: ' .. (c.neg and 'not ' or '') .. tostring(c.cond) end
    end
    return true
end

-- A line that waits for an action (type, name, skill or element) and names no moment of its own is the one-condition row the Gambit list makes
-- ("Action type: ws > Wear: Weapon skill set"). It means "for this action": the set goes on at precast and stays through midcast, and it is NOT
-- worn again at aftercast, so the idle / engaged set (or the gear worn before) comes back when the action is over.
local ACTION_CONDS = { action_type = true, action_name = true, action_skill = true, action_element = true }
local PHASE_CONDS = { phase = true, in_phase = true, during_action = true }
function L.action_only(line)
    local has, moment = false, false
    for _, c in ipairs(line and line.when or {}) do
        if ACTION_CONDS[c.cond] then has = true end
        if PHASE_CONDS[c.cond] then moment = true end
    end
    return has and not moment
end

-- eval(list, ctx): { ops = { act, ... }, fired = { id, ... } }
-- ctx = { s = { hpp, mpp, tp, buffs, status, lvl }, phase, status = 'idle' | 'engaged' | 'resting', in_town, action, modes }
function L.eval(list, ctx)
    local out = { ops = {}, fired = {}, states = {} }
    if type(list) ~= 'table' then return out end
    ctx.s = ctx.s or {}
    for _, line in ipairs(list.lines or {}) do
        local v, why = L.line_state(line, ctx)
        if v == true and ctx.after and L.action_only(line) then v, why = false, 'waits: the action is over' end
        out.states[line.id or (#out.states + 1)] = v == true and 'fires' or why
        if v == true and type(line.act) == 'table' then
            out.ops[#out.ops + 1] = line.act
            out.fired[#out.fired + 1] = line.id
            if line.stop then break end
        end
    end
    return out
end

-- ---------------------------------------------------------------- text (the left and right halves, as the editor shows them)
local function slot_text(s) return tostring(s or '?') end

function L.right_text(line)
    local a = line and line.act or {}
    if a.type == 'wear_set' then return 'Wear set: ' .. tostring(a.set or '?') end
    if a.type == 'wear_item' then return 'Wear ' .. tostring(type(a.item) == 'table' and a.item.name or a.item or '?') .. ' in ' .. slot_text(a.slot) end
    if a.type == 'lock_slot' then return 'Lock slot: ' .. slot_text(a.slot) end
    if a.type == 'unlock_slot' then return 'Unlock slot: ' .. slot_text(a.slot) end
    return tostring(a.type or '?')
end

local PHASE_TEXT = { idle = 'idle', engaged = 'engaged', resting = 'resting', precast = 'precast', midcast = 'midcast', aftercast = 'aftercast' }

function L.cond_text(c)
    local a = c.args or {}
    local id = c.cond
    local t
    if id == 'always' then t = 'Always'
    elseif id == 'phase' then t = 'Self: ' .. (PHASE_TEXT[a.phase] or tostring(a.phase))
        if L.ACTION_PHASES[a.phase] then t = 'Action: ' .. a.phase end
    elseif id == 'during_action' then t = 'Action: any phase'
    elseif id == 'target_self' then t = 'Action: on yourself'
    elseif id == 'status' then t = 'Self: ' .. tostring(a.status)
    elseif id == 'in_town' then t = 'Self: in town'
    elseif id == 'not_in_town' then t = 'Self: not in town'
    elseif id == 'hp_below' then t = 'Self: HP < ' .. tostring(a.n) .. '%'
    elseif id == 'hp_above' then t = 'Self: HP > ' .. tostring(a.n) .. '%'
    elseif id == 'mp_below' then t = 'Self: MP < ' .. tostring(a.n) .. '%'
    elseif id == 'mp_above' then t = 'Self: MP > ' .. tostring(a.n) .. '%'
    elseif id == 'tp_at_least' then t = 'Self: TP >= ' .. tostring(a.n)
    elseif id == 'tp_below' then t = 'Self: TP < ' .. tostring(a.n)
    elseif id == 'has_status' then t = 'Self: status = ' .. tostring(a.effect)
    elseif id == 'missing_status' then t = 'Self: no ' .. tostring(a.effect)
    elseif id == 'action_type' then t = 'Action type: ' .. tostring(a.type)
    elseif id == 'action_name' then t = 'Action: ' .. tostring(a.name) .. (a.contains and '*' or '')
    elseif id == 'action_skill' then t = 'Action skill: ' .. tostring(a.skill)
    elseif id == 'action_element' then t = 'Action element: ' .. tostring(a.element)
    elseif id == 'mode_is' then t = 'Mode ' .. tostring(a.mode) .. ' = ' .. tostring(a.value)
    elseif id == 'switch_on' then t = 'Switch ' .. tostring(a.name) .. ' on'
    elseif id == 'night' then t = 'Night (17:00 to 7:00)'
    elseif id == 'day_element' then t = "Action element = the day's"
    elseif id == 'dual_wield' then t = 'Self: dual wielding'
    else t = tostring(id) end
    if c.neg then t = 'not ' .. t end
    return t
end

function L.left_text(line)
    local parts = {}
    for _, c in ipairs(line and line.when or {}) do parts[#parts + 1] = L.cond_text(c) end
    if #parts == 0 then return 'Always' end
    return table.concat(parts, ' + ')
end

function L.line_text(line) return L.left_text(line) .. L.ARROW .. L.right_text(line) end

-- ---------------------------------------------------------------- building lines
function L.cond(id, args, neg) return { cond = id, args = args or {}, neg = neg and true or nil } end
function L.act_set(set) return { type = 'wear_set', set = set } end
function L.act_item(slot, item) return { type = 'wear_item', slot = slot, item = item } end
function L.act_lock(slot) return { type = 'lock_slot', slot = slot } end
function L.act_unlock(slot) return { type = 'unlock_slot', slot = slot } end

function L.new_list(job, tier)
    return { version = 1, job = job, tier = tier or 'Beginner', lines = {} }
end

function L.next_id(list)
    local n = 0
    for _, ln in ipairs(list.lines) do
        local k = tonumber(tostring(ln.id or ''):match('^g(%d+)$'))
        if k and k > n then n = k end
    end
    return 'g' .. (n + 1)
end

function L.add(list, when, act, extra)
    local line = { id = L.next_id(list), on = true, when = when or {}, act = act }
    for k, v in pairs(extra or {}) do line[k] = v end
    list.lines[#list.lines + 1] = line
    return line
end

local ACT_OK = { wear_set = 'set', wear_item = 'item', lock_slot = 'slot', unlock_slot = 'slot' }

-- problems of a list ({} = fine): unknown conditions, actions with missing fields
function L.validate(list)
    local bad = {}
    if type(list) ~= 'table' or type(list.lines) ~= 'table' then return { 'not a list' } end
    for i, line in ipairs(list.lines) do
        local tag = 'line ' .. i
        for _, c in ipairs(line.when or {}) do
            if cond_fn(c.cond) == nil then bad[#bad + 1] = tag .. ': unknown condition ' .. tostring(c.cond) end
        end
        local a = line.act
        if type(a) ~= 'table' or not ACT_OK[a.type] then
            bad[#bad + 1] = tag .. ': unknown action'
        elseif a.type == 'wear_item' then
            if not a.slot or not a.item then bad[#bad + 1] = tag .. ': needs a slot and an item' end
        elseif a[ACT_OK[a.type]] == nil then
            bad[#bad + 1] = tag .. ': needs a ' .. ACT_OK[a.type]
        end
    end
    return bad
end

-- ---------------------------------------------------------------- the vocabulary for the editor's left and right lists
-- left: { group, text, cond = { cond, args }, help }. One entry per usable condition.
function L.left_items()
    local out = {}
    local function add(group, text, cond, args, help) out[#out + 1] = { group = group, text = text, cond = { cond = cond, args = args or {} }, help = help } end
    add('Self', 'Self: idle', 'phase', { phase = 'idle' }, 'When you stand idle (not fighting, not resting).')
    add('Self', 'Self: engaged', 'phase', { phase = 'engaged' }, 'When you are engaged with a monster.')
    add('Self', 'Self: resting', 'phase', { phase = 'resting' }, 'When you are resting (healing).')
    add('Self', 'Self: in town', 'in_town', {}, 'When you are in a town or city.')
    add('Self', 'Self: not in town', 'not_in_town', {}, 'When you are not in a town or city.')
    for _, n in ipairs({ 75, 50, 30 }) do add('Self', 'Self: HP < ' .. n .. '%', 'hp_below', { n = n }, 'When your HP is under ' .. n .. '%.') end
    for _, n in ipairs({ 70, 50, 30 }) do add('Self', 'Self: MP < ' .. n .. '%', 'mp_below', { n = n }, 'When your MP is under ' .. n .. '%.') end
    for _, n in ipairs({ 1000, 2000, 3000 }) do add('Self', 'Self: TP >= ' .. n, 'tp_at_least', { n = n }, 'When your TP is ' .. n .. ' or more.') end
    for _, e in ipairs({ 'HASTE', 'REFRESH', 'REGEN', 'POISON', 'SLEEP', 'SILENCE', 'DOOM', 'CURSE' }) do
        add('Self', 'Self: status = ' .. e, 'has_status', { effect = e }, 'When you have the ' .. e .. ' effect.')
    end
    add('Action', 'Action: precast', 'phase', { phase = 'precast' }, 'While the action is held, before it starts.')
    add('Action', 'Action: midcast', 'phase', { phase = 'midcast' }, 'Just before the action is released, while it casts.')
    add('Action', 'Action: aftercast', 'phase', { phase = 'aftercast' }, 'When the action has finished or was interrupted.')
    for _, t in ipairs(L.ACTION_TYPES) do add('Action', 'Action type: ' .. t, 'action_type', { type = t }, 'The action is a ' .. t .. '.') end
    for _, sk in ipairs({ 'Healing Magic', 'Divine Magic', 'Enhancing Magic', 'Enfeebling Magic', 'Elemental Magic', 'Dark Magic', 'Ninjutsu',
        'Singing', 'Summoning Magic', 'Blue Magic', 'Geomancy' }) do
        add('Action', 'Action skill: ' .. sk, 'action_skill', { skill = sk }, 'The spell belongs to ' .. sk .. '.')
    end
    for _, el in ipairs({ 'Fire', 'Ice', 'Wind', 'Earth', 'Lightning', 'Water', 'Light', 'Dark' }) do
        add('Action', 'Action element: ' .. el, 'action_element', { element = el }, 'The action is ' .. el .. ' element.')
    end
    add('Mode', 'Mode: Defense = DT', 'mode_is', { mode = 'Defense', value = 'DT' }, 'When the Defense mode is DT (set with /gambit gear mode).')
    return out
end

-- right: the actions; set_names = the names of the sets of this job
function L.right_items(set_names)
    local out = {}
    for _, n in ipairs(set_names or {}) do out[#out + 1] = { text = 'Wear set: ' .. n, act = L.act_set(n), help = 'Put on the set ' .. n .. '.' } end
    out[#out + 1] = { text = 'Wear item in slot...', act = { type = 'wear_item' }, help = 'Put one item in one slot.' }
    out[#out + 1] = { text = 'Lock slot...', act = { type = 'lock_slot' }, help = 'Keep this slot as it is until it is unlocked.' }
    out[#out + 1] = { text = 'Unlock slot...', act = { type = 'unlock_slot' }, help = 'Let gear change in this slot again.' }
    return out
end

-- ---------------------------------------------------------------- templates (Starter / Standard / Full per job)
-- casts = the skills of the spells the job uses (each gets a Midcast set), melee = fights up close, ranged = shoots, mp = MP matters
local PROFILE = {
    WAR = { melee = true }, MNK = { melee = true }, THF = { melee = true }, BST = { melee = true }, SAM = { melee = true },
    DRG = { melee = true }, PUP = { melee = true }, DNC = { melee = true },
    WHM = { casts = { 'Healing Magic', 'Enhancing Magic', 'Enfeebling Magic' }, mp = true },
    BLM = { casts = { 'Elemental Magic', 'Dark Magic', 'Enfeebling Magic' }, mp = true },
    RDM = { casts = { 'Enhancing Magic', 'Enfeebling Magic', 'Healing Magic', 'Elemental Magic' }, melee = true, mp = true },
    PLD = { casts = { 'Healing Magic', 'Enhancing Magic', 'Divine Magic' }, melee = true, mp = true },
    DRK = { casts = { 'Dark Magic', 'Enfeebling Magic', 'Elemental Magic' }, melee = true, mp = true },
    BRD = { casts = { 'Singing' }, mp = true },
    RNG = { ranged = true, melee = true },
    NIN = { casts = { 'Ninjutsu' }, melee = true },
    SMN = { casts = { 'Summoning Magic' }, mp = true },
    BLU = { casts = { 'Blue Magic', 'Healing Magic' }, melee = true, mp = true },
    COR = { ranged = true, melee = true },
    SCH = { casts = { 'Healing Magic', 'Enhancing Magic', 'Elemental Magic', 'Dark Magic', 'Enfeebling Magic' }, mp = true },
    GEO = { casts = { 'Geomancy', 'Elemental Magic', 'Healing Magic' }, mp = true },
    RUN = { casts = { 'Enhancing Magic', 'Divine Magic' }, melee = true },
}
L.PROFILE = PROFILE

local function short(skill) return (skill:gsub(' Magic$', '')) end

-- the Starter / Standard / Full list of a job. tier is a data key (Beginner / Intermediate / Advanced) or a word (Starter / Standard / Full).
function L.template(job, tier)
    local WORD = { starter = 'Beginner', standard = 'Intermediate', full = 'Advanced', beginner = 'Beginner', intermediate = 'Intermediate', advanced = 'Advanced' }
    tier = WORD[tostring(tier or 'Beginner'):lower()] or 'Beginner'
    job = tostring(job or ''):upper()
    local p = PROFILE[job] or { melee = true }
    local list = L.new_list(job, tier)
    local rank = tier == 'Beginner' and 1 or (tier == 'Intermediate' and 2 or 3)
    local C, add = L.cond, function(w, a, extra) return L.add(list, w, a, extra) end

    -- the base layer: what you wear standing, fighting and resting
    add({ C('phase', { phase = 'idle' }) }, L.act_set('Idle'))
    if rank >= 3 then
        -- the Idle mode of the Live tab: sits right after the plain Idle row, so Town and the low MP Refresh row below still win over it
        add({ C('phase', { phase = 'idle' }), C('mode_is', { mode = 'Idle', value = 'DT' }) }, L.act_set('Idle.DT'))
        add({ C('phase', { phase = 'idle' }), C('mode_is', { mode = 'Idle', value = 'Refresh' }) }, L.act_set('Refresh'))
    end
    if rank >= 2 then add({ C('phase', { phase = 'idle' }), C('in_town') }, L.act_set('Town')) end
    if rank >= 3 and p.mp then add({ C('phase', { phase = 'idle' }), C('mp_below', { n = 50 }), C('in_town', {}, true) }, L.act_set('Refresh')) end
    add({ C('phase', { phase = 'engaged' }) }, L.act_set('Engaged'))
    if rank >= 3 then
        -- the Offense mode of the Live tab; the Defense DT rows below still go on top of these
        add({ C('phase', { phase = 'engaged' }), C('mode_is', { mode = 'Offense', value = 'Acc' }) }, L.act_set('Engaged.Acc'))
        add({ C('phase', { phase = 'engaged' }), C('mode_is', { mode = 'Offense', value = 'DT' }) }, L.act_set('Engaged.DT'))
        add({ C('phase', { phase = 'engaged' }), C('mode_is', { mode = 'Defense', value = 'DT' }) }, L.act_set('Engaged.DT'))
        add({ C('phase', { phase = 'idle' }), C('mode_is', { mode = 'Defense', value = 'DT' }) }, L.act_set('Idle.DT'))
        add({ C('hp_below', { n = 30 }), C('phase', { phase = 'engaged' }) }, L.act_set('Emergency'))
    end
    add({ C('phase', { phase = 'resting' }) }, L.act_set('Resting'))

    -- the action layer
    if rank >= 2 then
        if p.casts then
            add({ C('phase', { phase = 'precast' }), C('action_type', { type = 'spell' }) }, L.act_set('FastCast'))
            for _, sk in ipairs(p.casts) do
                add({ C('phase', { phase = 'midcast' }), C('action_skill', { skill = sk }) }, L.act_set('Midcast.' .. short(sk)))
            end
        end
        if p.melee then add({ C('phase', { phase = 'precast' }), C('action_type', { type = 'ws' }) }, L.act_set('WS')) end
        if p.ranged then
            add({ C('phase', { phase = 'precast' }), C('action_type', { type = 'ranged' }) }, L.act_set('Preshot'))
            add({ C('phase', { phase = 'midcast' }), C('action_type', { type = 'ranged' }) }, L.act_set('Midshot'))
        end
    end
    if rank >= 3 then
        add({ C('phase', { phase = 'precast' }), C('action_type', { type = 'ja' }) }, L.act_set('JA'))
        if p.melee then add({ C('phase', { phase = 'precast' }), C('action_type', { type = 'ws' }), C('tp_at_least', { n = 3000 }) }, L.act_set('WS.TP3000')) end
        if p.casts then
            add({ C('phase', { phase = 'midcast' }), C('action_name', { name = 'Cure', prefix = true }) }, L.act_set('Midcast.Cure'))
            add({ C('phase', { phase = 'midcast' }), C('action_skill', { skill = 'Enfeebling Magic' }), C('mode_is', { mode = 'Casting', value = 'Macc' }) },
                L.act_set('Midcast.Macc'))
        end
        add({ C('phase', { phase = 'precast' }), C('action_type', { type = 'item' }) }, L.act_set('Item'))
    end
    return list
end

-- ---------------------------------------------------------------- gear by action
-- "Gear Gambits should function just like gearswap, NOT LINKED to Gambits": the NAME of a set says when it is worn. Nothing is read from a
-- Gambit list. The lines are made from the sets you have, in layering order (a later set wins the slots it names); an empty set changes
-- nothing. After an action the idle / engaged set, or what you wore before, comes back (gr_gear_flow.lua).
local SONGS = { 'Ballad', 'Minuet', 'March', 'Madrigal', 'Mazurka', 'Paeon', 'Prelude', 'Minne', 'Mambo', 'Etude', 'Carol', 'Lullaby', 'Elegy',
    'Requiem', 'Threnody', 'Finale' }
local FAMILIES = { { 'Barspell', 'Bar' }, { 'Regen', 'Regen' }, { 'Curaga', 'Curaga' }, { 'Cursna', 'Cursna' }, { 'Stoneskin', 'Stoneskin' },
    { 'Aquaveil', 'Aquaveil' }, { 'Phalanx', 'Phalanx' }, { 'Enlight', 'Enlight' }, { 'Endark', 'Endark' }, { 'Drain', 'Drain' },
    { 'Stun', 'Stun' }, { 'Utsusemi', 'Utsusemi' } }
local SKILLS = { { 'Elemental', 'Elemental Magic' }, { 'Enfeebling', 'Enfeebling Magic' }, { 'Enhancing', 'Enhancing Magic' },
    { 'Divine', 'Divine Magic' }, { 'Dark', 'Dark Magic' }, { 'Geomancy', 'Geomancy' }, { 'Ninjutsu', 'Ninjutsu' }, { 'BlueMagic', 'Blue Magic' },
    { 'Singing', 'Singing' } }
local HATE = { 'Provoke', 'Sentinel', 'Rampart', 'Shield Bash', 'Holy Circle', 'Vallation', 'Valiance', 'Pflug' }
-- one set for a family of job abilities: { set name, a part of the ability's name }
local JA_FAMILIES = { { 'Jump', 'Jump' }, { 'Step', 'Step' }, { 'Samba', 'Samba' }, { 'Jig', 'Jig' }, { 'Flourish', 'Flourish' },
    { 'Maneuver', 'Maneuver' }, { 'Roll', ' Roll' }, { 'Roll', 'Double' } }
local SHOTS = { 'Fire Shot', 'Ice Shot', 'Wind Shot', 'Earth Shot', 'Thunder Shot', 'Water Shot', 'Light Shot', 'Dark Shot' }
-- the blood pacts (set BloodPact), from the ability table (gr_abilities.lua)
local PACTS
local function pacts()
    if PACTS then return PACTS end
    PACTS = {}
    local ok, list = pcall(require, 'gr_abilities')
    for _, a in ipairs(ok and type(list) == 'table' and list or {}) do
        if a.pact then PACTS[#PACTS + 1] = (a[2]:gsub('^Blood Pact: ', '')) end
    end
    return PACTS
end
-- worn while an effect is on you: { set, effect, the moments, the kind of action for an action moment }
local BUFF_SETS = {
    { 'Buff.Sneak Attack', 'SNEAK_ATTACK', { 'engaged', 'precast' }, 'ws' },
    { 'Buff.Trick Attack', 'TRICK_ATTACK', { 'engaged', 'precast' }, 'ws' },
    { 'Buff.Barrage', 'BARRAGE', { 'midcast' }, 'ranged' },
    { 'Buff.Chain Affinity', 'CHAIN_AFFINITY', { 'midcast' }, 'spell' },
    { 'Buff.Burst Affinity', 'BURST_AFFINITY', { 'midcast' }, 'spell' },
    { 'Buff.Seigan', 'SEIGAN', { 'engaged' } },
    { 'Buff.Sublimation', 'SUBLIMATION_ACTIVATED', { 'idle', 'engaged', 'resting' } },
}

-- the kinds of spell the moment a spell lands is dressed by, in layering order (a later kind wins): the Live view gives each kind
-- the job casts a set picker. key = the picker's name, label = the plain word, rows = the rows of L.auto (set, conditions after the phase);
-- skill / prefix / contains / names say which spells of the job belong to it (L.spell_types).
local SKILL_LABEL = { Elemental = 'Elemental nukes', Enfeebling = 'Enfeebling', Enhancing = 'Enhancing', Divine = 'Divine', Dark = 'Dark',
    Geomancy = 'Geomancy', Ninjutsu = 'Ninjutsu damage', BlueMagic = 'Blue magic', Singing = 'Other songs' }
local FAMILY_LABEL = { Barspell = 'Barspells', Cursna = 'Status removal (Cursna)' }
L.SPELL_TYPES = {}
do
    local T = L.SPELL_TYPES
    for _, s in ipairs(SKILLS) do
        local rows = {
            { set = s[1], when = function(C) return { C('action_skill', { skill = s[2] }) } end },
            { set = 'Midcast.' .. (s[2]:gsub(' Magic$', '')), when = function(C) return { C('action_skill', { skill = s[2] }) } end },
        }
        if s[1] == 'Enfeebling' then
            rows[3] = { set = 'Midcast.Macc', when = function(C, _, _, mode) return { C('action_skill', { skill = s[2] }), mode('Casting', 'Macc') } end }
        end
        T[#T + 1] = { key = s[1], label = SKILL_LABEL[s[1]] or s[1], skill = s[2], rows = rows }
    end
    for _, f in ipairs(FAMILIES) do
        T[#T + 1] = { key = f[1], label = FAMILY_LABEL[f[1]] or f[1], prefix = f[2],
            rows = { { set = f[1], when = function(C, kind, named) return { kind('spell'), named(f[2], 'prefix') } end } } }
    end
    for _, song in ipairs(SONGS) do
        T[#T + 1] = { key = song, label = song, contains = song,
            rows = { { set = song, when = function(C, kind, named) return { kind('spell'), named(song, 'contains') } end } } }
    end
    local cure = {}
    for _, set in ipairs({ 'Midcast.Cure', 'Healing' }) do
        for _, w in ipairs({ 'Cure', 'Cura' }) do
            cure[#cure + 1] = { set = set, when = function(C, kind, named) return { named(w, 'prefix') } end }
        end
    end
    T[#T + 1] = { key = 'Cure', label = 'Cure', prefix = 'Cure', rows = cure }
    -- with a plain Healing set, Healing.Self is for when you are hurt
    T[#T + 1] = { key = 'Healing.Self', label = 'Cure on myself', prefix = 'Cure', rows = { { set = 'Healing.Self', when = function(C, kind, named, mode, have)
        if have['healing'] then return { named('Cure', 'prefix'), C('target_self'), C('hp_below', { n = 75 }) } end
        return { named('Cure', 'prefix'), C('target_self') }
    end } } }
    T[#T + 1] = { key = 'Flash', label = 'Flash (hate)', names = { 'Flash' }, rows = { { set = 'Enmity', when = function(C, kind, named) return { named('Flash') } end } } }
end

-- the kinds a job casts: skills = the magic skills of the main and sub job (L.PROFILE plus CAST_EXTRA), spells = the names of the spells they
-- cast. A kind by skill shows when the job has the skill; a kind by name when one of the spells has the name.
local CAST_EXTRA = { WHM = { 'Divine Magic' } }
function L.spell_types(jobs, spells)
    local skills, out = {}, {}
    for _, j in ipairs(jobs or {}) do
        j = tostring(j or ''):upper()
        for _, sk in ipairs((PROFILE[j] or {}).casts or {}) do skills[sk] = true end
        for _, sk in ipairs(CAST_EXTRA[j] or {}) do skills[sk] = true end
    end
    local low = {}
    for _, n in ipairs(spells or {}) do low[#low + 1] = lower(n) end
    local function any(fn) for _, n in ipairs(low) do if fn(n) then return true end end return false end
    for _, t in ipairs(L.SPELL_TYPES) do
        local yes
        if t.skill then yes = skills[t.skill] == true
        elseif t.prefix then local w = lower(t.prefix) yes = any(function(n) return n:sub(1, #w) == w end)
        elseif t.contains then local w = lower(t.contains) yes = any(function(n) return n:find(w, 1, true) ~= nil end)
        elseif t.names then yes = any(function(n) for _, x in ipairs(t.names) do if n == lower(x) then return true end end return false end) end
        if yes then out[#out + 1] = t end
    end
    return out
end

-- the set a kind of spell wears now when nothing is picked: its closest set that exists, else the broad Midcast set; nil = none
function L.type_auto(t, has)
    local best
    for _, r in ipairs(t.rows) do if r.set ~= 'Midcast.Macc' and has(r.set) then best = r.set end end
    return best or (has('Midcast') and 'Midcast' or nil)
end

-- the last word of Engaged.High, Engaged.DW, WS.Mid: an Accuracy level or the dual wield set, never a dropdown value of its own
local LEVEL_WORDS = { mid = true, high = true, dw = true }

-- names = the sets of the job; empty = optional { [lower case name] = true } of the sets that hold no piece yet (the Job sets button makes them)
-- picks = optional the sets picked in the Live view for the dropdown values chosen now: { [slot] = { value, set = name | false } },
-- slot = Offense, Defense, Idle, WS, WSNamed (every weapon skill row: a weapon skill picked by name), CastStart, CastLand (every by-spell row: a spell picked by name) or 'Type.<key>' (one kind of spell of
-- L.SPELL_TYPES). The rows the value picks by name are left out; the picked set takes the place of the first of them (false = Nothing: no set).
-- A value with no row of its own gets its picked set at the end of its group. A spell type keeps its own conditions, only the set changes.
function L.auto(names, empty, picks)
    local list = L.new_list('', 'Advanced')
    local have = {}
    for _, n in ipairs(names or {}) do have[lower(n)] = n end
    empty = type(empty) == 'table' and empty or {}
    local function add(set, ...)
        local n = have[lower(set)]
        if n then L.add(list, { ... }, L.act_set(n)) end
    end
    local C = L.cond
    local function phase(p) return C('phase', { phase = p }) end
    local function kind(k) return C('action_type', { type = k }) end
    local function named(n, how) return C('action_name', { name = n, prefix = how == 'prefix' or nil, contains = how == 'contains' or nil }) end
    local function mode(m, v) return C('mode_is', { mode = m, value = v }) end
    picks = type(picks) == 'table' and picks or {}
    local placed = {}
    local function place(slot, ph)
        local p = picks[slot]
        if not p or placed[slot .. ':' .. ph] then return end
        placed[slot .. ':' .. ph] = true
        if not p.set then return end
        local w = { phase(ph) }
        if slot == 'CastStart' or slot == 'CastLand' then w[2] = kind('spell') end
        if slot == 'WS' or slot == 'WSNamed' then w[2] = kind('ws') end
        L.add(list, w, L.act_set(p.set), { pick = slot })
    end
    -- a row the value of a dropdown picks by name ('*' = whatever the value): your picked set goes there in its place
    local function addp(slot, value, set, ...)
        if slot == 'WS' and picks.WSNamed then place('WSNamed', 'precast') return end     -- the weapon skill picked by name wins
        local p = picks[slot]
        if p and (value == '*' or lower(p.value) == lower(value)) then
            place(slot, (({ ... })[1].args or {}).phase)
            return
        end
        add(set, ...)
    end
    -- a row of one kind of spell: a set picked by name for the spell (CastLand) replaces every by-spell row; a set picked for the kind keeps the
    -- row's conditions and wears that set (Nothing: the row is left out)
    local function addt(key, set, ...)
        if picks.CastLand then place('CastLand', 'midcast') return end
        local p = key and picks['Type.' .. key]
        if p then
            local w = { ... }
            -- the player chose a set for curing themself: every self cure wears it, at any HP (the HP line is only for Auto)
            if key == 'Healing.Self' then
                for i = #w, 1, -1 do if w[i].cond == 'hp_below' then table.remove(w, i) end end
            end
            if p.set then L.add(list, w, L.act_set(p.set), { pick = 'Type.' .. key }) end
            return
        end
        add(set, ...)
    end

    -- standing, fighting, resting
    addp('Idle', 'Normal', 'Idle', phase('idle'))
    addp('Idle', 'DT', 'Idle.DT', phase('idle'), mode('Idle', 'DT'))
    addp('Defense', 'DT', 'Idle.DT', phase('idle'), mode('Defense', 'DT'))
    addp('Idle', 'Refresh', 'Refresh', phase('idle'), mode('Idle', 'Refresh'))
    add('Town', phase('idle'), C('in_town'))
    add('Refresh', phase('idle'), C('mp_below', { n = 50 }), C('in_town', {}, true))
    addp('Offense', 'Normal', 'Engaged', phase('engaged'))
    -- a set named Defense.<Mode> (GearSwap's sets.defense.PDT): worn standing and fighting while Defense is that value, under the
    -- Engaged.<Mode> / Idle.<Mode> sets of the same value
    local dsets = {}
    for n, shown in pairs(have) do
        local v = n:match('^defense%.([^%.]+)$')
        if v then dsets[#dsets + 1] = { shown, v } end
    end
    table.sort(dsets, function(a, b) return a[1] < b[1] end)
    for _, x in ipairs(dsets) do
        addp('Defense', x[2], x[1], phase('idle'), mode('Defense', x[2]))
        addp('Defense', x[2], x[1], phase('engaged'), mode('Defense', x[2]))
    end
    addp('Offense', 'Acc', 'Engaged.Acc', phase('engaged'), mode('Offense', 'Acc'))
    -- any other "Engaged.<Mode>" follows the Offense or the Defense mode of that value
    local own = {}
    for n in pairs(have) do
        local m = n:match('^engaged%.(.+)$')
        if m and m ~= 'acc' and m ~= 'dt' and not LEVEL_WORDS[m:match('[^%.]+$')] then own[#own + 1] = m end
    end
    table.sort(own)
    for _, m in ipairs(own) do
        addp('Offense', m, 'Engaged.' .. m, phase('engaged'), mode('Offense', m))
        addp('Defense', m, 'Engaged.' .. m, phase('engaged'), mode('Defense', m))
    end
    addp('Offense', 'DT', 'Engaged.DT', phase('engaged'), mode('Offense', 'DT'))
    addp('Defense', 'DT', 'Engaged.DT', phase('engaged'), mode('Defense', 'DT'))
    place('Offense', 'engaged')
    place('Defense', 'engaged')
    -- your own "Idle.<Mode>" follows the Idle or Defense dropdown, your own "Midcast.<Mode>" the Casting dropdown
    local idleOwn, castOwn = {}, {}
    for n, shown in pairs(have) do
        local i, c = n:match('^idle%.([^%.]+)$'), n:match('^midcast%.([^%.]+)$')
        if i and i ~= 'dt' and i ~= 'town' and not LEVEL_WORDS[i] then idleOwn[#idleOwn + 1] = shown:match('%.(.+)$') end
        if c and c ~= 'macc' then castOwn[#castOwn + 1] = shown:match('%.(.+)$') end
    end
    table.sort(idleOwn) table.sort(castOwn)
    for _, m in ipairs(idleOwn) do
        addp('Idle', m, 'Idle.' .. m, phase('idle'), mode('Idle', m))
        addp('Defense', m, 'Idle.' .. m, phase('idle'), mode('Defense', m))
    end
    place('Idle', 'idle')
    for _, m in ipairs(castOwn) do addp('CastLand', '*', 'Midcast.' .. m, phase('midcast'), mode('Casting', m)) end
    -- a Defense value is one set for standing AND fighting, as an old GearSwap's TP set was: with no Idle.<Mode> of its own,
    -- Engaged.<Mode> is worn standing too (a set named Defense.<Mode> is worn in both, see above). An Idle.<Mode> with no piece in it yet (the
    -- Job sets button makes an empty Idle.DT) is not one of its own: it would leave you standing in plain Idle gear.
    local both = {}
    for n, shown in pairs(have) do
        local e = n:match('^engaged%.([^%.]+)$')
        if e and e ~= 'acc' and not LEVEL_WORDS[e] and (not have['idle.' .. e] or empty['idle.' .. e]) then both[#both + 1] = { shown, e } end
    end
    table.sort(both, function(a, b) return a[1] < b[1] end)
    for _, x in ipairs(both) do addp('Defense', x[2], x[1], phase('idle'), mode('Defense', x[2])) end
    place('Defense', 'idle')
    -- a set named Running (movement speed) goes over your standing gear, unless the Super tank switch is on
    add('Running', phase('idle'), C('switch_on', { name = 'supertank' }, true))
    add('Emergency', phase('engaged'), C('hp_below', { n = 30 }))
    add('Resting', phase('resting'))
    -- low on MP
    for _, p in ipairs({ 'idle', 'engaged', 'resting' }) do
        add('Refresh', phase(p), C('mp_below', { n = 30 }))
        add('MP', phase(p), C('mp_below', { n = 30 }))
    end

    -- before the action
    addp('CastStart', '*', 'FastCast', phase('precast'), kind('spell'))
    place('CastStart', 'precast')
    -- the cure cheat: lower your max HP before a Cure IV on yourself that would otherwise heal nothing
    add('CureCheat', phase('precast'), named('Cure IV'), C('target_self'), C('hp_above', { n = 75 }))
    add('JA', phase('precast'), kind('ja'))
    add('Waltz', phase('precast'), kind('ja'), named('Waltz', 'contains'))
    for _, f in ipairs(JA_FAMILIES) do add(f[1], phase('precast'), kind('ja'), named(f[2], 'contains')) end
    for _, shot in ipairs(SHOTS) do add('QuickDraw', phase('precast'), kind('ja'), named(shot)) end
    if have['bloodpact'] then
        for _, pact in ipairs(pacts()) do add('BloodPact', phase('precast'), kind('ja'), named(pact)) end
    end
    for _, ja in ipairs(HATE) do add('Enmity', phase('precast'), named(ja)) end
    addp('WS', '*', 'WS', phase('precast'), kind('ws'))
    addp('WS', '*', 'WS.TP3000', phase('precast'), kind('ws'), C('tp_at_least', { n = 3000 }))
    place('WS', 'precast')
    place('WSNamed', 'precast')
    add('Preshot', phase('precast'), kind('ranged'))
    add('Item', phase('precast'), kind('item'))

    -- while it goes off: broad first, the closest name last
    add('RA', phase('midcast'), kind('ranged'))
    add('Midshot', phase('midcast'), kind('ranged'))
    -- the by-spell sets of the moment the spell lands, broad first, the closest kind last (L.SPELL_TYPES)
    addt(nil, 'Midcast', phase('midcast'), kind('spell'))
    for _, t in ipairs(L.SPELL_TYPES) do
        for _, r in ipairs(t.rows) do
            local w = { phase('midcast') }
            for _, c in ipairs(r.when(C, kind, named, mode, have)) do w[#w + 1] = c end
            addt(t.key, r.set, (rawget(table, 'unpack') or unpack)(w))
        end
    end
    place('CastLand', 'midcast')

    -- a set named exactly after an action ("Flash", "Sentinel", "Savage Blade", or "WS.Savage Blade", "JA.Sentinel") wins
    local sorted = {}
    for _, n in ipairs(names or {}) do sorted[#sorted + 1] = n end
    table.sort(sorted)
    for _, n in ipairs(sorted) do
        local ws, ja = n:match('^WS%.(.+)$'), n:match('^JA%.(.+)$')
        if picks.WSNamed and (ws or not ja) then
            if not ws and not picks.CastLand then add(n, phase('midcast'), kind('spell'), named(n)) end
            if not ws then add(n, phase('precast'), kind('ja'), named(n)) end
        elseif ws then add(n, phase('precast'), kind('ws'), named(ws))
        elseif ja then add(n, phase('precast'), kind('ja'), named(ja))
        else
            add(n, phase('precast'), kind('ws'), named(n))
            add(n, phase('precast'), kind('ja'), named(n))
            if not picks.CastLand then add(n, phase('midcast'), kind('spell'), named(n)) end
        end
    end
    -- automatic, by the moment: a set named Night goes over your weapon skill gear from 17:00 to 7:00 (Vana'diel), a set named
    -- Obi over a spell whose element is the day's
    add('Night', phase('precast'), kind('ws'), C('night'))
    add('Obi', phase('midcast'), kind('spell'), C('day_element'))
    -- the Buff.<effect> sets: over the gear of the moment while the effect is on you
    for _, b in ipairs(BUFF_SETS) do
        for _, p in ipairs(b[3]) do
            local w = { phase(p), C('has_status', { effect = b[2] }) }
            if L.ACTION_PHASES[p] and b[4] then w[#w + 1] = kind(b[4]) end
            add(b[1], (rawget(table, 'unpack') or unpack)(w))
        end
    end
    -- worn over everything else while the effect is on you: Cover, and Doom last
    for _, worn in ipairs({ { 'Cover', 'COVER' }, { 'Doom', 'DOOM' } }) do
        for _, p in ipairs({ 'idle', 'engaged', 'resting', 'precast', 'midcast' }) do
            add(worn[1], phase(p), C('has_status', { effect = worn[2] }))
        end
    end
    return list
end

-- the names of every set a list refers to (for "sets you still need to make")
function L.set_refs(list)
    local out, seen = {}, {}
    for _, line in ipairs(list and list.lines or {}) do
        local a = line.act
        if a and a.type == 'wear_set' and a.set and not seen[a.set] then seen[a.set] = true out[#out + 1] = a.set end
    end
    return out
end

return L
