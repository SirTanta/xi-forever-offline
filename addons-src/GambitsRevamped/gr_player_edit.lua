--[[
gr_player_edit.lua: editing the PLAYER gambit list (your own character). Pure Lua 5.1, no ImGui in the model half.

The player path is entirely client side: gr_player.lua evaluates the rows from your own memory. This file holds what you can change:

  list = { rev, at, order = {ids}, edits = { [id] = rec }, added = { [id] = row }, seq }
    * edits[id]  a shipped row you changed: rec = { target, when, action } (the '@key' numbers of the shipped row are written in as
                 plain numbers when the edit starts, so what you see is what runs). Restore deletes it: the shipped row is back.
    * added[id]  a gambit you made ('my_1'...): a full row. Only these can be removed; a shipped row is switched OFF instead.
    * order      the ids in the order you want (shipped and added rows together); ids it does not know follow their shipped place.
  It is saved per character and job in config/addons/GambitsRevamped/player_rules.lua (ST.saved[job].list) with a revision and a
  time, and gr_player.lua builds the running set from exactly this list: shipped rows + your edits + your rows + your order.

The closed vocabulary (conditions, targets, actions) is what gr_player.lua can read and do: movement, facing, targeting and engaging
are not in it, so they can never be made for the player.
]]

local E = { VERSION = 1 }

local function deep(t)
    if type(t) ~= 'table' then return t end
    local o = {}
    for k, v in pairs(t) do o[k] = deep(v) end
    return o
end
E.deep = deep

local function pretty(id)
    id = tostring(id or ''):gsub('_', ' '):lower()
    return (id:gsub('(%a)([%w]*)', function(a, b) return a:upper() .. b end))
end
E.pretty = pretty

E.game_name = function(id) return tostring(id or '') end   -- gr_player.lua sets the real one (CURE_III -> Cure III)

-- ---------------------------------------------------------------- targets
E.TARGETS = {
    { rule = 'self',           label = 'Self' },
    { rule = 'foe',            label = 'Foe (your target)' },
    { rule = 'ally_lowest_hp', label = 'Party member with the lowest HP', args = { range = 20 } },
    { rule = 'ally_tank',      label = 'Ally tank',                      args = { range = 20 } },
    { rule = 'ally_healer',    label = 'Ally healer',                    args = { range = 20 } },
    { rule = 'ally_caster',    label = 'Ally mage',                      args = { range = 20 } },
    { rule = 'ally_any',       label = 'Any ally',                       args = { range = 20 } },
    { rule = 'ally_ko',        label = 'Ally knocked out',               args = { range = 20 } },
    { rule = 'party_area',     label = 'Party (area)' },
}
local TLABEL = { foe_party_target = 'Foe (your target)', foe_any = 'Foe (your target)', ally_member = 'Ally' }
for _, t in ipairs(E.TARGETS) do TLABEL[t.rule] = t.label end

function E.target_label(rule) return TLABEL[rule] or pretty(rule) end
function E.target_text(row)
    local r = row and row.target and row.target.rule or 'self'
    return E.target_label(r)
end
local function is_foe(rule) return rule == 'foe' or rule == 'foe_party_target' or rule == 'foe_any' end
E.is_foe = is_foe

-- ---------------------------------------------------------------- conditions
E.PCT = {}
for v = 10, 90, 5 do E.PCT[#E.PCT + 1] = v end
E.TPS = {}
for v = 100, 3000, 100 do E.TPS[#E.TPS + 1] = v end
E.BUFFS = { 'PROTECT', 'SHELL', 'HASTE', 'REGEN', 'REFRESH', 'STONESKIN', 'BLINK', 'AQUAVEIL', 'PHALANX', 'SENTINEL', 'DEFENDER',
    'RAMPART', 'BERSERK', 'WARCRY', 'REPRISAL', 'COVER', 'COPY_IMAGE', 'THIRD_EYE', 'HASSO', 'SEIGAN' }

-- kind: nil (no value) | 'pct' | 'tp' | 'buff' | 'ability'. words: the sentence part ('%s' = the value).
E.CONDS = {
    { id = 'always',      label = 'Always',                 cond = 'always',        words = 'Always' },
    { id = 'fight_on',    label = 'In a fight',             cond = 'fight_on',      words = 'in a fight' },
    { id = 'fight_off',   label = 'Not in a fight',         cond = 'fight_off',     words = 'not in a fight' },
    { id = 'hp_below',    label = 'HP is below',            cond = 'hp_below',      kind = 'pct', arg = 'n', default = 50, words = 'HP below %s%%' },
    { id = 'hp_above',    label = 'HP is above',            cond = 'hp_above',      kind = 'pct', arg = 'n', default = 80, words = 'HP above %s%%' },
    { id = 'mp_below',    label = 'My MP is below',         cond = 'mp_below',      kind = 'pct', arg = 'n', default = 30, words = 'my MP below %s%%' },
    { id = 'mp_above',    label = 'My MP is above',         cond = 'mp_above',      kind = 'pct', arg = 'n', default = 80, words = 'my MP above %s%%' },
    { id = 'tp_at_least', label = 'My TP is at least',      cond = 'tp_at_least',   kind = 'tp',  arg = 'n', default = 1000, words = 'my TP at least %s' },
    { id = 'tp_below',    label = 'My TP is below',         cond = 'tp_below',      kind = 'tp',  arg = 'n', default = 1000, words = 'my TP below %s' },
    { id = 'lacks',       label = 'I lack the effect',      cond = 'missing_status', kind = 'buff', arg = 'effect', selfOnly = true, default = 'PROTECT', words = 'I lack %s' },
    { id = 'has',         label = 'I have the effect',      cond = 'has_status',    kind = 'buff', arg = 'effect', selfOnly = true, default = 'HASTE', words = 'I have %s' },
    { id = 'foe_on_me',   label = 'The foe is on me',       cond = 'holds_hate',    args = { who = 'self' }, words = 'the foe is on me' },
    { id = 'foe_off_me',  label = 'The foe is not on me',   cond = 'holds_hate',    args = { who = 'self' }, neg = true, words = 'the foe is not on me' },
    { id = 'ready',       label = 'Recast is ready for',    cond = 'ability_ready', kind = 'ability', arg = 'ability', words = '%s is ready' },
    { id = 'no_shadows',  label = 'I have no shadows',      cond = 'no_shadows',    words = 'I have no shadows' },
    { id = 'ally_down',   label = 'An ally is down',        cond = 'ally_down',     words = 'an ally is down' },
    { id = 'allies_low',  label = 'Two allies are below',   cond = 'allies_hp_below', kind = 'pct', arg = 'n', default = 60,
      fixed = { count = 2 }, words = 'two or more allies below %s%%' },
}
local CBY = {}
for _, c in ipairs(E.CONDS) do CBY[c.id] = c end
E.COND_BY_ID = CBY

function E.entry_of(c)
    for _, e in ipairs(E.CONDS) do
        if e.cond == c.cond and (e.neg == true) == (c.neg == true) then
            if e.cond ~= 'holds_hate' or (c.args == nil or c.args.who == nil or c.args.who == 'self') then return e end
        end
    end
    return nil
end

function E.cond_value(c)
    local e = E.entry_of(c)
    if e and e.arg and c.args then return c.args[e.arg] end
    return nil
end

function E.make_cond(entry, value)
    local c = { cond = entry.cond, args = deep(entry.args or {}) }
    if entry.fixed then for k, v in pairs(entry.fixed) do c.args[k] = v end end
    if entry.arg then
        if value == nil then value = entry.default end
        c.args[entry.arg] = value
    end
    if entry.neg then c.neg = true end
    return c
end

local function value_text(entry, v)
    if entry.kind == 'buff' then return pretty(v) end
    if entry.kind == 'ability' then return E.game_name(v) end
    return tostring(v)
end

-- the conditions of a Wear row (the gear vocabulary: moments, the action, the modes) in the words of the list
local PHASE_WORDS = { idle = 'standing', engaged = 'engaged', resting = 'resting', precast = 'precast', midcast = 'midcast', aftercast = 'aftercast' }
function E.gear_cond_text(c)
    local a = c.args or {}
    local k = c.cond
    local t
    if k == 'phase' then t = PHASE_WORDS[a.phase] or tostring(a.phase)
    elseif k == 'during_action' then t = 'casting'
    elseif k == 'in_town' then t = 'in town'
    elseif k == 'not_in_town' then t = 'not in town'
    elseif k == 'mode_is' then t = string.format('%s mode is %s', tostring(a.mode), tostring(a.value))
    elseif k == 'action_type' then t = 'the action is a ' .. tostring(a.type)
    elseif k == 'action_skill' then t = 'the skill is ' .. tostring(a.skill)
    elseif k == 'action_name' then t = 'the action is ' .. tostring(a.name) .. (a.contains and '...' or '')
    elseif k == 'action_element' then t = 'the element is ' .. tostring(a.element)
    elseif k == 'status' then t = 'status is ' .. tostring(a.status)
    end
    if t and c.neg then t = 'not ' .. t end
    return t
end

function E.cond_text(c)
    local gt = E.gear_cond_text(c)
    if gt then return gt end
    local e = E.entry_of(c)
    if not e then
        local n = c.args and c.args.n
        if c.cond == 'opening_step' then return 'opening step ' .. tostring(n or '?') .. (c.args and c.args.or_more and ' or later' or '') end
        if c.cond == 'hit_since_last' then return 'just hit' end
        if c.cond == 'level_under' then return 'level under ' .. tostring(n or '?') end
        if c.cond == 'holds_hate' then return 'the foe is ' .. (c.neg and 'not ' or '') .. 'on ' .. tostring(c.args and c.args.who or 'me') end
        if c.cond == 'missing_status' then return 'I lack ' .. pretty(c.args and c.args.effect) end
        if c.cond == 'has_status' then return 'I have ' .. pretty(c.args and c.args.effect) end
        if c.cond == 'hp_below' then return 'HP below ' .. tostring(n or '?') .. '%' end
        return (c.neg and 'not ' or '') .. pretty(c.cond):lower()
    end
    if e.kind then
        local v = c.args and c.args[e.arg]
        if type(v) == 'string' and v:sub(1, 1) == '@' then v = '?' end
        return string.format(e.words, value_text(e, v))
    end
    return e.words
end

function E.named(row)
    local V = E.vocab
    if not V or not row or (row.action and row.action.type == 'wear_set') then return nil end
    local rule = row.target and row.target.rule or 'self'
    return V.cond[E.cond_sig(rule, row.when, row.keys, row.ooc == true or row.ooc == 'both', row.action and row.action.type == 'ws_no_aoe')]
        or V.generic[E.cond_sig(rule, row.when, row.keys)]
end

-- ---------------------------------------------------------------- the words of the job's shipped gambits
-- E.vocab (gr_player.lua sets it to the current job's, E.job_vocab) names a record with the words the list shows: a condition set, ooc and
-- target by their shipped words, an action by its shipped name. Two records have one signature when the evaluator treats them alike.
local function ser(v)
    if type(v) ~= 'table' then return type(v) .. ':' .. tostring(v) end
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    local out = {}
    for _, k in ipairs(keys) do out[#out + 1] = tostring(k) .. '=' .. ser(v[k]) end
    return '{' .. table.concat(out, ',') .. '}'
end

-- plain numbers instead of '@key' references and of the setting an enmity spacing reads by name (a row of your own has no settings)
local function resolve(t, keys)
    if type(t) == 'string' then
        if t:sub(1, 1) == '@' and keys and keys[t:sub(2)] ~= nil then return tonumber(keys[t:sub(2)]) or keys[t:sub(2)] end
        return t
    end
    if type(t) ~= 'table' then return t end
    local o = {}
    for k, v in pairs(t) do o[k] = resolve(v, keys) end
    return o
end
function E.freeze(when, keys)
    local out = resolve(when or {}, keys)
    for _, c in ipairs(out) do
        if c.cond == 'hate_gap_over' then
            c.args = c.args or {}
            c.args.seconds = tonumber(c.args.seconds) or tonumber(keys and keys[c.args.key or 'gap']) or 8
        end
    end
    return out
end

-- ooc: true / false, or nil = do not compare it
function E.cond_sig(rule, when, keys, ooc, never)
    local parts = {}
    for _, c in ipairs(E.freeze(when, keys)) do
        if c.cond ~= 'always' then
            local a = deep(c.args or {})
            a.tool = nil                              -- the opening step's tool is the line's own action (E.fit)
            if c.cond == 'hate_gap_over' then a.key = nil end
            parts[#parts + 1] = c.cond .. (c.neg and '!' or '') .. ser(a)
        end
    end
    table.sort(parts)
    return tostring(rule) .. '|' .. table.concat(parts, '&') .. '|' .. tostring(ooc) .. (never and '|never' or '')
end

function E.act_sig(a)
    a = a or {}
    local args = deep(a.args or {})
    args.opening = nil                                -- belongs to the condition (E.fit)
    local gn = E.game_name
    if a.type == 'cast_spell' then
        local list = args.spells or { args.spell }
        args.spell, args.spells = nil, {}
        for i, n in ipairs(list) do args.spells[i] = gn(n) end
    elseif a.type == 'use_ability' then
        args.ability = gn(args.ability)
    elseif a.type == 'weapon_skill' then
        if type(args.ladder) == 'table' then
            local l = {}
            for i, e in ipairs(args.ladder) do l[i] = gn(type(e) == 'table' and e[1] or e) end
            args.ws, args.ladder = nil, l
        else
            args.ws = gn(args.ws)
        end
    end
    return tostring(a.type) .. ser(args)
end

local function is_ooc(row) return row.ooc == true or row.ooc == 'both' end
local function never_use(a) return a ~= nil and a.type == 'ws_no_aoe' end

-- the words of one list row as the window shows them (def = the generated row with targetText, conditionSentence, actionName)
function E.words(def)
    local c = def.conditionSentence
    if c == nil or c == 'Always' or c == '' then return tostring(def.targetText), tostring(def.actionName) end
    return tostring(def.targetText) .. ': ' .. tostring(c), tostring(def.actionName)
end

-- rows = the job's shipped machine rows; defs = id -> the generated row with its words.
-- -> { conds = picker lines, acts = picker entries, cond = sig -> text, act = sig -> name, generic = sig -> a plain picker line's text }
function E.job_vocab(rows, defs)
    local V = { conds = {}, acts = {}, cond = {}, act = {}, generic = {} }
    local seenC, seenA = {}, {}
    for _, r in ipairs(rows or {}) do
        local d = defs[r.id]
        if d then
            local text, name = E.words(d)
            local rule, never, ooc = r.target and r.target.rule or 'self', never_use(r.action), is_ooc(r)
            local sig = E.cond_sig(rule, r.when, r.keys, ooc, never)
            V.cond[sig] = V.cond[sig] or text
            if not seenC[text] then
                V.conds[#V.conds + 1] = { text = text, rule = rule, conds = E.freeze(r.when, r.keys), ooc = ooc, never = never or nil,
                    cat = d.cat, cats = {}, order = #V.conds + 1,
                    help = 'When: ' .. text .. '.' .. (ooc and '' or ' Only in a fight.') }
                seenC[text] = V.conds[#V.conds]
            end
            if d.cat then seenC[text].cats[d.cat] = true end
            local asig = E.act_sig(r.action)
            V.act[asig] = V.act[asig] or name
            if not seenA[name] then
                seenA[name] = true
                local action = deep(r.action)
                if action.args then action.args.opening = nil end
                local kind = E.kind_of(action) or (action.type == 'use_item' and 'item') or (action.type == 'pet_command' and 'pet') or 'rule'
                V.acts[#V.acts + 1] = { key = 'job:' .. name, kind = kind, name = name, action = action }
            end
        end
    end
    return V
end

function E.sentence(row)
    local parts = {}
    for _, c in ipairs(row.when or {}) do
        if c.cond ~= 'always' then parts[#parts + 1] = E.cond_text(c) end
    end
    if #parts == 0 then return 'Always' end
    local s = table.concat(parts, ' and ')
    return (s:gsub('^%l', string.upper))
end

function E.line(row)
    local named = E.named(row)
    if named then return named end
    local s = E.sentence(row)
    if s == 'Always' then return E.target_text(row) end
    return E.target_text(row) .. ': ' .. s
end

function E.action_name(a)
    a = a or {}
    local args = a.args or {}
    local gn = E.game_name
    local named = E.vocab and a.type ~= 'wear_set' and E.vocab.act[E.act_sig(a)]
    if named then return named end
    if a.type == 'cast_spell' then
        local n = args.spell or (args.spells and args.spells[1])
        return gn(n)
    elseif a.type == 'cast_family' then
        return pretty(args.family) .. ' (best fit)'
    elseif a.type == 'use_ability' then
        return gn(args.ability)
    elseif a.type == 'weapon_skill' then
        local n = args.ws
        if type(args.ladder) == 'table' then
            local f = args.ladder[1]
            n = type(f) == 'table' and f[1] or f
        end
        return gn(n)
    elseif a.type == 'ranged_attack' then
        return 'Ranged attack'
    elseif a.type == 'wear_set' then
        return 'Wear: ' .. tostring(E.wear_set(a) or '?') .. ' set'
    end
    return pretty(a.type)
end

-- the whole sentence of a gambit: 'Self: HP below 50%  ->  Cure III'
function E.full(row)
    return E.line(row) .. '  ->  ' .. E.action_name(row.action)
end

-- ---------------------------------------------------------------- actions
-- kinds: spell / ja / ws / ra. Never movement, facing, targeting or engaging.
E.GROUPS = { spell = 'Spells', ja = 'Job abilities', ws = 'Weapon skills', ra = 'Other', wear = 'Wear a set' }
E.KIND_ORDER = { spell = 1, ja = 2, ws = 3, ra = 4, wear = 5 }

function E.spec_of(kind, name)
    if kind == 'spell' then return { type = 'cast_spell', args = { spell = name } }
    elseif kind == 'ja' then return { type = 'use_ability', args = { ability = name } }
    elseif kind == 'ws' then return { type = 'weapon_skill', args = { ws = name } }
    elseif kind == 'wear' then return { type = 'wear_set', args = { set = name } }       -- Gear Gambits: dresses you, never an action
    end
    return { type = 'ranged_attack', args = {} }
end

function E.kind_of(a)
    local t = a and a.type
    if t == 'cast_spell' or t == 'cast_family' then return 'spell' end
    if t == 'use_ability' then return 'ja' end
    if t == 'weapon_skill' then return 'ws' end
    if t == 'ranged_attack' then return 'ra' end
    if t == 'wear_set' then return 'wear' end
    return nil
end

-- the name of the set a Wear row names (the row made by the editor keeps it in args.set; a line migrated from the old list may keep it in set)
function E.wear_set(a)
    if not (a and a.type == 'wear_set') then return nil end
    return (a.args and a.args.set) or a.set
end

-- every action the character can pick: { key, kind, name, group, level, sub, mp, recast, action }
--   env = { shipped = {raw rows}, scan = function() -> { {kind, name, level, sub, mp, recast, group, checked} } or nil }
--   (checked = the scan already compared the job's level)
function E.catalog(env)
    local out, seen = {}, {}
    local function add(kind, name, o)
        if not name or name == '' then return end
        local key = kind .. ':' .. name
        if seen[key] then return end
        seen[key] = true
        o = o or {}
        out[#out + 1] = { key = key, kind = kind, name = name, group = o.group or E.GROUPS[kind], level = o.level, sub = o.sub, mp = o.mp,
                          recast = o.recast, checked = o.checked, action = E.spec_of(kind, name) }
    end
    -- what the job can use first (its group wins), then what only the shipped rows name
    for _, e in ipairs(env.scan and env.scan() or {}) do add(e.kind, e.name, e) end
    for _, r in ipairs(env.shipped or {}) do
        local a, args = r.action or {}, (r.action or {}).args or {}
        if a.type == 'cast_spell' then
            for _, n in ipairs(args.spells or { args.spell }) do add('spell', E.game_name(n), { level = r.minLevel }) end
        elseif a.type == 'use_ability' then add('ja', E.game_name(args.ability), { level = r.minLevel })
        elseif a.type == 'weapon_skill' then
            if type(args.ladder) == 'table' then
                for _, e in ipairs(args.ladder) do add('ws', E.game_name(type(e) == 'table' and e[1] or e)) end
            elseif args.ws and tostring(args.ws):upper() ~= 'BEST' then add('ws', E.game_name(args.ws)) end
        end
    end
    add('ra', 'Ranged attack', {})
    for _, n in ipairs(env.sets or {}) do add('wear', n, { group = E.GROUPS.wear }) end    -- only when Gear Gambits is on (the caller gives the sets)
    table.sort(out, function(a, b)
        if a.kind ~= b.kind then return E.KIND_ORDER[a.kind] < E.KIND_ORDER[b.kind] end
        if (a.group or '') ~= (b.group or '') then return (a.group or '') < (b.group or '') end
        return a.name < b.name
    end)
    return out
end

-- ---------------------------------------------------------------- the list
function E.new_list()
    return { rev = 0, order = {}, edits = {}, added = {}, seq = 0 }
end

function E.norm(l)
    if type(l) ~= 'table' then return E.new_list() end
    l.rev, l.seq = tonumber(l.rev) or 0, tonumber(l.seq) or 0
    l.order, l.edits, l.added = l.order or {}, l.edits or {}, l.added or {}
    return l
end

function E.touch(list, id)
    list.changes = (list.changes or 0) + 1
    list.dirty = list.dirty or {}
    if id then list.dirty[id] = true end
end

-- the record to change for row `id`: an added row itself, or the edit of a shipped row (made now, from the shipped row)
function E.rec(list, id, shipped, keys)
    if list.added[id] then return list.added[id] end
    local rec = list.edits[id]
    if not rec then
        if not shipped then return nil end
        rec = { target = resolve(shipped.target or { rule = 'self' }, keys), when = E.freeze(shipped.when, keys), action = resolve(shipped.action or {}, keys) }
        list.edits[id] = rec
    end
    return rec
end

-- the row the evaluator and the list use: the shipped row with its edit on top (a new table; the shipped one is never changed)
function E.apply(shipped, rec)
    if not rec then return shipped end
    local r = {}
    for k, v in pairs(shipped) do r[k] = v end
    r.target, r.when, r.action = deep(rec.target), deep(rec.when), deep(rec.action)
    r.edited = true
    if rec.ooc ~= nil then r.ooc = rec.ooc end
    for _, c in ipairs(r.when or {}) do if c.cond == 'fight_off' then r.ooc = 'both' end end
    return r
end

function E.set_target(rec, rule)
    local want
    for _, t in ipairs(E.TARGETS) do if t.rule == rule then want = t end end
    rec.target = { rule = rule, args = deep(want and want.args or {}) }
    if rule ~= 'self' then   -- 'I lack / I have' read only your own effects
        local keep = {}
        for _, c in ipairs(rec.when or {}) do
            local e = E.entry_of(c)
            if not (e and e.selfOnly) then keep[#keep + 1] = c end
        end
        rec.when = keep
    end
end

function E.set_cond(rec, i, entry, value)
    rec.when = rec.when or {}
    rec.when[i] = E.make_cond(entry, value)
end
function E.add_cond(rec, entry, value)
    rec.when = rec.when or {}
    -- 'Always' goes away when a real condition is added
    local keep = {}
    for _, c in ipairs(rec.when) do if c.cond ~= 'always' then keep[#keep + 1] = c end end
    keep[#keep + 1] = E.make_cond(entry, value)
    rec.when = keep
end
function E.del_cond(rec, i) table.remove(rec.when or {}, i) end

-- the one target an action works on: 'foe' (weapon skill, ranged attack, Fight / Assault), 'self' (an item of your bag), or nil = any
function E.needs(a)
    local k = E.kind_of(a)
    if k == 'ws' or k == 'ra' then return 'foe' end
    if a and a.type == 'pet_command' then
        local c = a.args and a.args.command
        if c == 'FIGHT' or c == 'ASSAULT' then return 'foe' end
    end
    if a and a.type == 'use_item' then return 'self' end
    return nil
end

-- an opening line ('my first move on a new foe') moves the opening on when it fires, and skips itself when ITS action cannot be used:
-- both follow the record's own condition and action, so a line you build behaves like the shipped one
function E.fit(rec)
    local a = rec.action
    if not a then return end
    local step
    for _, c in ipairs(rec.when or {}) do
        if c.cond == 'opening_step' and c.args and c.args.next then step = c end
    end
    if a.args then a.args.opening = step and { to = step.args.next } or nil end
    if step then
        local g = a.args or {}
        if a.type == 'cast_spell' then step.args.tool = { spell = g.spell or (g.spells and g.spells[1]) }
        elseif a.type == 'use_ability' then step.args.tool = { ability = g.ability }
        else step.args.tool = nil end
    end
end

function E.set_action(rec, spec)
    rec.action = deep(spec)
    local need = E.needs(rec.action)
    if need == 'foe' and not is_foe(rec.target and rec.target.rule) then
        rec.target = { rule = 'foe', args = {} }
    elseif need == 'self' and (rec.target and rec.target.rule or 'self') ~= 'self' then
        rec.target = { rule = 'self', args = {} }
    end
    E.fit(rec)
end

-- may this target be chosen with this action (a weapon skill and a ranged attack need the foe)
function E.targets_for(action)
    local k = E.kind_of(action)
    local out = {}
    for _, t in ipairs(E.TARGETS) do
        if not ((k == 'ws' or k == 'ra') and not is_foe(t.rule)) then out[#out + 1] = t end
    end
    return out
end

function E.add_row(list, spec)
    list.seq = (list.seq or 0) + 1
    local id = 'my_' .. list.seq
    local row = { id = id, mine = true, seq = list.seq, minLevel = 1, ooc = 'both',
                  target = deep(spec.target or { rule = 'self' }), when = deep(spec.when or { { cond = 'always', args = {} } }),
                  action = deep(spec.action) }
    row.label = E.full(row)
    list.added[id] = row
    return id
end

function E.remove(list, id)
    if not list.added[id] then return false end
    list.added[id] = nil
    local keep = {}
    for _, x in ipairs(list.order) do if x ~= id then keep[#keep + 1] = x end end
    list.order = keep
    return true
end

function E.restore(list, id)
    if list.edits[id] == nil then return false end
    list.edits[id] = nil
    return true
end

-- the ids of a job's player set in the order the list shows and the evaluator runs: all tiers together (shipped order), then your order
function E.union_ids(pc)
    local tiers = pc and pc.tiers or {}
    local order, seen = {}, {}
    for _, id in ipairs(tiers.Advanced or {}) do if not seen[id] then order[#order + 1], seen[id] = id, true end end
    for _, tn in ipairs({ 'Intermediate', 'Beginner' }) do
        local prev
        for _, id in ipairs(tiers[tn] or {}) do
            if not seen[id] then
                local at = 0
                if prev then for i, x in ipairs(order) do if x == prev then at = i end end end
                table.insert(order, at + 1, id)
                seen[id] = true
            end
            prev = id
        end
    end
    return order
end

function E.order_ids(union, list)
    list = list or E.new_list()
    local inU = {}
    for _, id in ipairs(union) do inU[id] = true end
    local out, seen = {}, {}
    for _, id in ipairs(list.order or {}) do
        if (inU[id] or list.added[id]) and not seen[id] then out[#out + 1], seen[id] = id, true end
    end
    for i, id in ipairs(union) do
        if not seen[id] then
            local at = 0
            for j = i - 1, 1, -1 do
                for k, x in ipairs(out) do if x == union[j] then at = k break end end
                if at > 0 then break end
            end
            table.insert(out, at + 1, id)
            seen[id] = true
        end
    end
    local extra = {}
    for id, r in pairs(list.added) do if not seen[id] then extra[#extra + 1] = r end end
    table.sort(extra, function(a, b) return (a.seq or 0) < (b.seq or 0) end)
    for _, r in ipairs(extra) do out[#out + 1] = r.id end
    return out
end

-- move id one place up (dir -1) or down (+1) inside `order` (the ids as shown); stores list.order. Returns true when it moved.
function E.move(list, order, id, dir)
    local at
    for i, x in ipairs(order) do if x == id then at = i end end
    local to = at and at + dir
    if not at or to < 1 or to > #order then return false end
    local out = {}
    for i, x in ipairs(order) do out[i] = x end
    out[at], out[to] = out[to], out[at]
    list.order = out
    return true
end

-- is anything different from the shipped set (edits, added rows, an order of your own)?
function E.customized(list)
    return list ~= nil and (next(list.edits or {}) ~= nil or next(list.added or {}) ~= nil or #(list.order or {}) > 0)
end


-- ---------------------------------------------------------------- the FFXII lines (gr_gambit_edit.lua lists them)
-- rule -> { base line text, the short name used in front of a condition, the phrase in a help text }
E.SHORT = {
    self           = { 'Self',                 'Self',               'yourself' },
    foe            = { 'Foe',                  'Foe',                'the foe' },
    ally_any       = { 'Ally: any',            'Ally',               'any ally' },
    ally_tank      = { 'Ally: tank',           'Ally (tank)',        'the tank' },
    ally_healer    = { 'Ally: healer',         'Ally (healer)',      'a healer' },
    ally_caster    = { 'Ally: mage',           'Ally (mage)',        'a mage' },
    ally_lowest_hp = { 'Ally: lowest HP',      'Ally (lowest HP)',   'the ally with the lowest HP' },
    ally_ko        = { 'Ally: knocked out',    'Ally (knocked out)', 'a knocked out ally' },
    party_area     = { 'Party',                'Party',              'the party' },
}
E.SHORT_ORDER = { 'self', 'ally_any', 'ally_tank', 'ally_healer', 'ally_caster', 'ally_lowest_hp', 'ally_ko', 'foe', 'party_area' }
E.SHORT_GROUP = { self = 'Self', foe = 'Foe', party_area = 'Party' }

-- the short words of one condition ('HP < 70%', 'no Protect', 'targeting me')
function E.short_cond(c)
    local n = c.args and c.args.n
    local ef = c.args and c.args.effect and pretty(c.args.effect)
    local k = c.cond
    if k == 'hp_below' then return string.format('HP < %s%%', tostring(n))
    elseif k == 'hp_above' then return string.format('HP > %s%%', tostring(n))
    elseif k == 'mp_below' then return string.format('MP < %s%%', tostring(n))
    elseif k == 'mp_above' then return string.format('MP > %s%%', tostring(n))
    elseif k == 'tp_at_least' then return string.format('TP >= %s', tostring(n))
    elseif k == 'tp_below' then return string.format('TP < %s', tostring(n))
    elseif k == 'has_status' then return 'status = ' .. tostring(ef)
    elseif k == 'missing_status' then return 'no ' .. tostring(ef)
    elseif k == 'holds_hate' then return c.neg and 'not targeting me' or 'targeting me'
    elseif k == 'fight_on' then return 'in a fight'
    elseif k == 'fight_off' then return 'not in a fight'
    elseif k == 'no_shadows' then return 'no shadows'
    elseif k == 'ability_ready' then return tostring(E.game_name(c.args and c.args.ability)) .. ' ready'
    end
    return E.cond_text(c)
end

-- 'Self: HP < 50%' / 'Ally: tank' / 'Foe: targeting me' (the same words the left list has)
function E.short(row)
    local named = E.named(row)
    if named then return named end
    local rule = row.target and row.target.rule or 'self'
    local sh = E.SHORT[rule]
    local base = sh and sh[1] or E.target_label(rule)
    local pre = sh and sh[2] or base
    local parts = {}
    for _, c in ipairs(row.when or {}) do
        if c.cond ~= 'always' then parts[#parts + 1] = E.short_cond(c) end
    end
    if #parts == 0 then return base end
    return pre .. ': ' .. table.concat(parts, ', ')
end

-- the plain English sentence of a gambit of yours ('Cast Cure on an ally whose HP is under 70%.')
function E.plain(row)
    local rule = row.target and row.target.rule or 'self'
    local sh = E.SHORT[rule]
    local who = sh and sh[3] or E.target_label(rule)
    local a = row.action or {}
    if a.type == 'wear_set' then
        local when = {}
        for _, c in ipairs(row.when or {}) do if c.cond ~= 'always' then when[#when + 1] = E.cond_text(c) end end
        return string.format('Wear your %s set%s.', tostring(E.wear_set(a) or '?'), #when > 0 and (' when ' .. table.concat(when, ' and ')) or '')
    end
    local verb = (a.type == 'cast_spell' or a.type == 'cast_family') and 'Cast ' or 'Use '
    local name = E.action_name(a)
    local on = rule == 'self' and ' on yourself' or (' on ' .. who)
    local parts = {}
    for _, c in ipairs(row.when or {}) do
        local n = c.args and c.args.n
        if c.cond == 'hp_below' then parts[#parts + 1] = string.format('whose HP is under %s%%', tostring(n))
        elseif c.cond == 'hp_above' then parts[#parts + 1] = string.format('whose HP is over %s%%', tostring(n))
        elseif c.cond ~= 'always' then parts[#parts + 1] = 'when ' .. E.cond_text(c) end
    end
    if a.type == 'ranged_attack' then name, verb, on = 'a ranged attack', 'Make ', ' on the foe' end
    local out = verb .. name .. on
    if #parts > 0 then out = out .. ' ' .. table.concat(parts, ' and ') end
    return out .. '.'
end

E.DEFINED = { party_hurt = { counts = { 2, 3, 4 }, pcts = { 75, 50 } }, self_tp_under = { 1000, 2000, 3000 }, party_ko = { 1, 2 }, foe_count = { 2, 3 }, foe_near_camp = { 12, 15, 20 },
             foe_family = { 'AMORPH', 'AQUAN', 'ARCANA', 'ARCHAIC_MACHINE', 'BEAST', 'BEASTMEN', 'BIRD', 'DEMON', 'DRAGON', 'ELEMENTAL', 'EMPTY', 'HUMANOID', 'LIZARD', 'LUMINIAN', 'LUMINION', 'PLANTOID', 'SUPREME_BEINGS', 'UNDEAD', 'VERMIN', 'VORAGEAN', 'STRUCTURES', 'WEAPONS' } }
-- The defined-value conditions as left-list lines (every value its own line). The values mirror P.DEFINED in gr_player.lua and
-- R.DEFINED in core/server/gown_rows.lua (tests keep them equal). okT = the target rules a job offers (nil: all). scope 'player' leaves out
-- what only a mate can read (camp, hate table, pull target); 'mate' offers the camp and pull lines when the job has that target.
function E.defined_lines(okT, scope)
    local out = {}
    local function def(group, text, rule, id, help)
        if okT and not okT[rule] then return end
        out[#out + 1] = { group = group, text = text, rule = rule, cond = { cond = id, args = {} }, help = help }
    end
    def('Foe', 'Skillchain open', 'foe', 'skillchain_open', 'Target a foe while a skillchain window is open.')
    for _, n in ipairs(E.DEFINED.party_hurt.counts) do
        for _, pct in ipairs(E.DEFINED.party_hurt.pcts) do
            def('Ally', string.format('Party: %d+ allies HP < %d%%', n, pct), 'ally_lowest_hp', string.format('party_hurt_%d_%d', n, pct),
                string.format('Target an ally when %d or more party members are below %d%% HP.', n, pct))
        end
    end
    for _, tp in ipairs(E.DEFINED.self_tp_under) do
        def('Self', string.format('Self: TP < %d', tp), 'self', 'self_tp_under_' .. tp, string.format('Target yourself when TP is below %d.', tp))
    end
    def('Ally', 'Ally: status = Erasable', 'ally_any', 'status_erasable', 'Target an ally with an erasable effect (Slow, Weight, Elegy and so on).')
    def('Ally', 'Ally: status = Curable', 'ally_any', 'status_curable', 'Target an ally with a curable effect (Poison, Paralysis, Blind, Silence and so on).')
    def('Foe', 'Foe: readying a move', 'foe', 'foe_readying_move', 'Target a foe that is readying a move.')
    def('Foe', 'Foe: casting', 'foe', 'foe_casting', 'Target a foe that is casting a spell.')
    def('Foe', 'Foe: casting or readying', 'foe', 'foe_action', 'Target a foe that is casting a spell or readying a move.')
    def('Self', 'Self: in town', 'self', 'in_town', 'Target yourself while you are in a city.')
    def('Foe', 'Foe: unclaimed', 'foe', 'foe_unclaimed', 'Target when the foe is not claimed by anyone.')
    for _, n in ipairs(E.DEFINED.party_ko) do
        def('Ally', string.format('Party: %d+ allies KO', n), 'ally_ko', 'party_ko_' .. n, string.format('Target when %d or more party members are knocked out.', n))
    end
    for _, n in ipairs(E.DEFINED.foe_count) do
        def('Foe', string.format('Foe: %d+ foes', n), 'foe', 'foe_count_' .. n, string.format('Target when %d or more foes are fighting the party.', n))
    end
    -- `Foe: is <family>`: the player looks the target's name up in gr_mob_families.lua (an unknown foe never fires). The rule is 'self':
    -- the lines go with abilities that act on you (Holy Circle, Arcane Circle, Warding Circle, Ancient Circle), so the target stays you.
    for _, family in ipairs(E.DEFINED.foe_family) do
        local name = family:lower():gsub('_', ' '):gsub('(%a)(%a*)', function(a, b) return a:upper() .. b end)
        def('Foe', 'Foe: is ' .. name, 'self', 'foe_is_' .. family:lower(), string.format('When the foe is of the %s family.', name))
    end
    if scope == 'mate' then
        for _, n in ipairs(E.DEFINED.foe_near_camp) do
            def('Camp', string.format('Foe: near camp (%d yalms)', n), 'camp_spot', 'foe_near_camp_' .. n,
                string.format('Target when the foe is within %d yalms of the camp spot.', n))
        end
        def('Foe', 'Foe: pull target', 'foe_pull_target', 'pull_target_found', 'Target when a clean foe is there to pull around the camp spot.')
    end
    return out
end

-- the spec of the left list (targets with their conditions) for the player's closed vocabulary
-- opts.gear == false leaves the Gear lines (moments, action, modes) out: only a Wear row reads them, so the list of any other row omits them.
-- opts.keep (a set of cond ids) adds back only the Gear lines of those conditions, marked engine only: a saved row that already carries one keeps it
function E.left_spec(opts)
    local targets = {}
    for _, rule in ipairs(E.SHORT_ORDER) do
        local sh = E.SHORT[rule]
        targets[#targets + 1] = { rule = rule, label = sh[1], short = sh[2], phrase = sh[3], group = E.SHORT_GROUP[rule] or 'Ally',
                                  noHp = (rule == 'party_area') }
    end
    local extra = {
        { group = 'Foe', text = 'Foe: targeting me', rule = 'foe', cond = { cond = 'holds_hate', args = { who = 'self' } }, help = 'Target the foe when it is on you.' },
        { group = 'Foe', text = 'Foe: not targeting me', rule = 'foe', cond = { cond = 'holds_hate', args = { who = 'self' }, neg = true },
          help = 'Target the foe when it is on someone else.' },
        { group = 'Self', text = 'Self: in a fight', rule = 'self', cond = { cond = 'fight_on', args = {} }, help = 'When you are in a fight.' },
        { group = 'Self', text = 'Self: not in a fight', rule = 'self', cond = { cond = 'fight_off', args = {} }, help = 'When you are not in a fight.' },
        { group = 'Self', text = 'Self: no shadows', rule = 'self', cond = { cond = 'no_shadows', args = {} }, help = 'When you have no shadows left.' },
    }
    for _, l in ipairs(E.defined_lines(nil, 'player')) do extra[#extra + 1] = l end
    -- Gear Gambits (only when the Experimental switch is on): the moments, the action and the modes a Wear row can wait for
    if not (opts and opts.gear == false) then
        for _, l in ipairs(E.gear_left and E.gear_left() or {}) do extra[#extra + 1] = l end
    elseif opts.keep then
        for _, l in ipairs(E.gear_left and E.gear_left() or {}) do
            if l.cond and opts.keep[l.cond.cond] then
                local m = {}
                for k, v in pairs(l) do m[k] = v end
                m.engineOnly = true
                m.help = (l.help and (l.help .. ' ') or '') .. '(engine only: this row cannot use it on the PC path)'
                extra[#extra + 1] = m
            end
        end
    end
    return { targets = targets, effects = E.BUFFS, extra = extra }
end

-- is `id` one of the conditions only a Wear row reads (a Gear line of the left list)
function E.is_gear_cond(id)
    for _, l in ipairs(E.gear_left and E.gear_left() or {}) do
        if l.cond and l.cond.cond == id then return true end
    end
    return false
end

-- apply a line of the left list to a record (target + one condition; a weapon skill keeps the foe)
function E.apply_line(rec, line)
    local need = E.needs(rec.action)
    if line.never and not never_use(rec.action) then return false, 'Never Use goes only with Area of Effect Weapon Skills.' end
    if need == 'foe' and not is_foe(line.rule) then return false, 'A weapon skill or a ranged attack needs the foe as target.' end
    if need == 'self' and line.rule ~= 'self' then return false, 'An item goes only with Self.' end
    E.set_target(rec, line.rule)
    if line.conds and #line.conds > 0 then rec.when = deep(line.conds)
    else rec.when = line.cond and { deep(line.cond) } or { { cond = 'always', args = {} } } end
    -- a shipped gambit's line says whether it also runs out of a fight; a plain line leaves that as the gambit has it
    if line.ooc ~= nil then rec.ooc = line.ooc and 'both' or false
    elseif rec.mine then rec.ooc = 'both'
    else rec.ooc = nil end
    E.fit(rec)
    return true
end

function E.count(t) local n = 0 for _ in pairs(t or {}) do n = n + 1 end return n end

return E
