--[==[
gio_convert.lua: turns what a gear file contains into Gear Gambit lines (gr_gear_lists.lua shape).

Two ways, both conservative (a branch is recognised whole or left alone, and what is left alone is reported):
  1. names_to_lines: from the NAMES of the sets (the structure Mote-style files share): sets.idle[.Mode], sets.engaged[.Offense[.Hybrid]],
     sets.resting, sets.precast.FC[.skill|.spell], sets.midcast[skill|spell|map][.mode], sets.precast.WS[.name][.mode], sets.precast.JA[.name],
     sets.precast.Item / midcast.Item, sets.precast.RA / midcast.RA, sets.buff.<Effect>.
  2. probes: the file's own handler (precast, midcast, status_change, buff_change, customize_*, or LuAshitacast Handle*) is CALLED in the
     recording sandbox with made-up actions and states, and what it equips is turned into lines. A line is only made when a handler really
     equips a different thing for that input. Thresholds (HP, MP) are found by scanning 0..100 and are only used when the answer flips once.

A LINE SPEC: { when = { cond, ... }, act = { type = 'wear_set', set = 'A+B' }, group = 'base' | 'precast' | 'midcast' | 'aftercast', weight = n, name = 'set' }
]==]

local Cv = {}
local mods

function Cv.init(m) mods = m end

local function split(s, sep)
    local out = {}
    for piece in (s .. sep):gmatch('(.-)' .. sep:gsub('%p', '%%%0')) do out[#out + 1] = piece end
    return out
end

-- spell map names that stand for a whole family (Cure covers Cure II..VI): matched by prefix. Anything else is an exact spell name.
local FAMILY = {}
for _, n in ipairs({ 'cure', 'curaga', 'cura', 'regen', 'refresh', 'haste', 'protect', 'shell', 'banish', 'dia', 'bio', 'phalanx', 'stoneskin', 'raise',
    'reraise', 'utsusemi', 'sleep', 'barelement', 'barstatus', 'enspell', 'teleport', 'poison', 'paralyze', 'slow', 'silence', 'blind', 'bind', 'gravity',
    'stone', 'water', 'aero', 'fire', 'blizzard', 'thunder', 'drain', 'aspir', 'blink', 'aquaveil', 'raise', 'erase', 'cursna' }) do FAMILY[n] = true end
-- a spell name that ends in a numeral is one exact spell
local function is_family(seg)
    local low = seg:lower()
    if low:find('%s[ivx]+$') or low:find('%d$') then return false end
    return FAMILY[low] == true and not (low == 'stone' or low == 'water' or low == 'aero' or low == 'fire' or low == 'blizzard' or low == 'thunder')
end

local function C(id, args, neg) return mods.lists.cond(id, args, neg) end

-- words that are mode values, not spell / WS names
local MODE_WORDS = {}
for _, w in ipairs({ 'normal', 'acc', 'accuracy', 'att', 'attack', 'mod', 'dt', 'pdt', 'mdt', 'hybrid', 'resistant', 'macc', 'fodder', 'proc', 'standard',
    'refresh', 'regen', 'tp', 'evasion', 'enmity', 'sb', 'safe', 'burst', 'potency', 'duration', 'dw', 'sw' }) do MODE_WORDS[w] = true end

-- a mode value -> a mode_is condition. Declared modes are authority; an undeclared conventional word is declared on the spot when `loose` is true.
-- kinds = the mode names that fit here (in order); the word may be declared under any of them.
local function mode_cond(seg, kinds, modes, auto, loose, prefer)
    local low = seg:lower()
    for _, kind in ipairs(kinds) do
        for _, o in ipairs(modes[kind] or {}) do
            if tostring(o):lower() == low then return C('mode_is', { mode = kind, value = o }) end
        end
    end
    if loose and MODE_WORDS[low] then
        local kind = prefer or kinds[1]
        modes[kind] = modes[kind] or { 'Normal' }
        local have = false
        for _, o in ipairs(modes[kind]) do if tostring(o):lower() == low then have = true end end
        if not have then modes[kind][#modes[kind] + 1] = seg end
        if auto then auto[#auto + 1] = kind .. '=' .. seg end
        return C('mode_is', { mode = kind, value = seg })
    end
    return nil
end

local WEIGHT = { action_type = 1, action_skill = 2, action_name = 3, mode_is = 1, in_town = 1, not_in_town = 1, status = 1, has_status = 1, missing_status = 1,
    hp_below = 1, hp_above = 1, mp_below = 1, mp_above = 1, tp_at_least = 1, tp_below = 1, action_element = 1 }
local function weight_of(conds)
    local w = 0
    for _, c in ipairs(conds) do if c.cond ~= 'phase' then w = w + (WEIGHT[c.cond] or 1) end end
    return w
end
Cv.weight_of = weight_of

local function spec(group, conds, set, name)
    return { when = conds, act = mods.lists.act_set(set), group = group, weight = weight_of(conds), name = name or set }
end
Cv.spec = spec

-- ---------------------------------------------------------------- names -> lines
local function base_mods(segs, i, kinds, conds, modes, auto)
    local n = 0
    while i <= #segs do
        local s = segs[i]
        local low = s:lower()
        if low == 'town' or low == 'cities' or low == 'city' then
            conds[#conds + 1] = C('in_town')
        else
            n = n + 1
            local c = mode_cond(s, kinds, modes, auto, true, kinds[n] or kinds[#kinds])
            if not c then
                local eff = mods.util.effect_id(s)
                if eff then c = C('has_status', { effect = eff })
                else return nil, 'part "' .. s .. '" is not a mode, town or effect I know' end
            end
            conds[#conds + 1] = c
        end
        i = i + 1
    end
    return true
end

-- the part after precast.FC / midcast / WS: a skill, a spell or WS name, a mode value
local function action_parts(segs, i, conds, modes, auto, kinds, ws)
    while i <= #segs do
        local s = segs[i]
        local has_target = false
        for _, k in ipairs(conds) do if k.cond == 'action_skill' or k.cond == 'action_name' then has_target = true end end
        local c
        local sk = (not ws) and mods.util.skill_name(s) or nil
        if sk then c = C('action_skill', { skill = sk })
        else
            c = mode_cond(s, kinds, modes, auto, ws or has_target)
            if not c then
                if is_family(s) then c = C('action_name', { name = s, prefix = true }) else c = C('action_name', { name = s }) end
            end
        end
        conds[#conds + 1] = c
        i = i + 1
    end
    return true
end

local function map_name(segs, modes, auto)
    local low1 = segs[1]:lower()
    local conds = {}
    local U = mods.util
    if low1 == 'idle' then
        conds[1] = C('phase', { phase = 'idle' })
        local ok, why = base_mods(segs, 2, { 'Idle', 'Hybrid' }, conds, modes, auto)
        if not ok then return nil, why end
        return 'base', conds
    elseif low1 == 'engaged' or low1 == 'melee' then
        conds[1] = C('phase', { phase = 'engaged' })
        local ok, why = base_mods(segs, 2, { 'Offense', 'Hybrid' }, conds, modes, auto)
        if not ok then return nil, why end
        return 'base', conds
    elseif low1 == 'resting' or low1 == 'rest' then
        conds[1] = C('phase', { phase = 'resting' })
        local ok, why = base_mods(segs, 2, { 'Resting' }, conds, modes, auto)
        if not ok then return nil, why end
        return 'base', conds
    elseif low1 == 'town' and #segs == 1 then
        return 'base', { C('phase', { phase = 'idle' }), C('in_town') }
    elseif low1 == 'buff' and #segs == 2 then
        local eff = U.effect_id(segs[2])
        if not eff then return nil, 'effect "' .. segs[2] .. '" is not one the list can read' end
        return 'base', { C('has_status', { effect = eff }) }
    elseif low1 == 'precast' then
        local s2 = (segs[2] or ''):lower()
        if s2 == 'fc' or s2 == 'fastcast' then
            conds = { C('phase', { phase = 'precast' }), C('action_type', { type = 'spell' }) }
            action_parts(segs, 3, conds, modes, auto, { 'Casting' }, false)
            return 'precast', conds
        elseif s2 == 'ws' or s2 == 'weaponskill' then
            conds = { C('phase', { phase = 'precast' }), C('action_type', { type = 'ws' }) }
            action_parts(segs, 3, conds, modes, auto, { 'Weaponskill' }, true)
            return 'precast', conds
        elseif s2 == 'ja' or s2 == 'jobability' then
            conds = { C('phase', { phase = 'precast' }), C('action_type', { type = 'ja' }) }
            action_parts(segs, 3, conds, modes, auto, { 'Offense' }, true)
            return 'precast', conds
        elseif s2 == 'item' then
            return 'precast', { C('phase', { phase = 'precast' }), C('action_type', { type = 'item' }) }
        elseif s2 == 'ra' or s2 == 'preshot' then
            return 'precast', { C('phase', { phase = 'precast' }), C('action_type', { type = 'ranged' }) }
        elseif s2 == '' then
            return 'precast', { C('phase', { phase = 'precast' }), C('action_type', { type = 'spell' }) }
        end
        return nil, 'precast.' .. segs[2] .. ' is not a spell, weapon skill or ability group I know'
    elseif low1 == 'midcast' then
        local s2 = (segs[2] or ''):lower()
        if s2 == 'item' then return 'midcast', { C('phase', { phase = 'midcast' }), C('action_type', { type = 'item' }) } end
        if s2 == 'ra' or s2 == 'midshot' then
            conds = { C('phase', { phase = 'midcast' }), C('action_type', { type = 'ranged' }) }
            action_parts(segs, 3, conds, modes, auto, { 'Casting' }, true)
            return 'midcast', conds
        end
        if s2 == 'pet' or s2 == 'ws' then return nil, 'midcast.' .. segs[2] .. ' is not a player spell' end
        conds = { C('phase', { phase = 'midcast' }), C('action_type', { type = 'spell' }) }
        action_parts(segs, 2, conds, modes, auto, { 'Casting' }, false)
        return 'midcast', conds
    end
    return nil, 'no moment for "' .. segs[1] .. '"'
end

-- names_to_lines(order, modes) -> specs, unassigned ({ name, why }), auto (modes declared by habit)
-- modes: { Offense = { 'Normal', 'Acc' }, ... } (declared by the file; extended here when a conventional word is used)
function Cv.names_to_lines(order, modes)
    local specs, unassigned, auto = {}, {}, {}
    modes = modes or {}
    for _, name in ipairs(order) do
        local segs = split(name, '.')
        local group, conds_or_why = map_name(segs, modes, auto)
        if group then specs[#specs + 1] = spec(group, conds_or_why, name, name)
        else unassigned[#unassigned + 1] = { name = name, why = conds_or_why } end
    end
    return specs, unassigned, auto
end

-- ---------------------------------------------------------------- probes
-- parts: a list of set names. diff(parts, base): what the handler adds on top of the baseline
local function same_list(a, b)
    if #a ~= #b then return false end
    for i = 1, #a do if a[i] ~= b[i] then return false end end
    return true
end
Cv.same_list = same_list

local function diff(parts, base)
    if same_list(parts, base) then return {} end
    local n = #base
    if n > 0 and #parts > n then
        local prefix = true
        for i = 1, n do if parts[i] ~= base[i] then prefix = false break end end
        if prefix then
            local extra = {}
            for i = n + 1, #parts do extra[#extra + 1] = parts[i] end
            return extra
        end
    end
    return parts
end
Cv.diff = diff

local function wear(parts) return table.concat(parts, '+') end

local ACTION_TYPES = { 'spell', 'ja', 'ws', 'item', 'ranged' }

-- the strings a handler mentions that are NOT action names: item names (a literal item name is never a spell)
function Cv.exclusions(sets)
    local ex = {}
    for _, set in pairs(sets or {}) do
        for _, it in pairs(set) do if it.name then ex[it.name:lower()] = true end end
    end
    return ex
end

-- runner(action) -> parts (a list of set names) or nil. action = { type, name, skill }
-- opts = { phase = 'precast' | 'midcast', literals = { ... }, types = { spell = true, ... } (default all), tag = 'precast' }
function Cv.probe_actions(runner, opts)
    local U = mods.util
    local specs = {}
    local skills, names, lit_skills = {}, {}, {}
    for _, sk in ipairs(U.SKILLS) do skills[#skills + 1] = sk end
    for _, lit in ipairs(opts.literals or {}) do
        local sk = U.skill_name(lit)
        if sk then
            local have = false
            for _, x in ipairs(skills) do if x == sk then have = true end end
            if not have then skills[#skills + 1] = sk end
            U.push_unique(lit_skills, sk)
        elseif #names < 90 and not (opts.exclude and opts.exclude[lit:lower()]) then names[#names + 1] = lit end
    end
    for _, T in ipairs(ACTION_TYPES) do
        if not opts.types or opts.types[T] then
            local base = runner({ type = T, name = 'none', skill = 'none' }) or {}
            local conds0 = { C('phase', { phase = opts.phase }), C('action_type', { type = T }) }
            if #base > 0 then specs[#specs + 1] = spec(opts.phase, conds0, wear(base), opts.tag) end
            local by_skill = {}
            if T == 'spell' then
                for _, sk in ipairs(skills) do
                    local r = runner({ type = T, name = 'none', skill = sk }) or {}
                    by_skill[sk] = r
                    local extra = diff(r, base)
                    if #extra > 0 then
                        specs[#specs + 1] = spec(opts.phase, { C('phase', { phase = opts.phase }), C('action_type', { type = T }), C('action_skill', { skill = sk }) }, wear(extra), opts.tag)
                    end
                end
            end
            for _, nm in ipairs(names) do
                local r = runner({ type = T, name = nm, skill = 'none' }) or {}
                local extra = diff(r, base)
                local prefix = nil
                if #extra > 0 then
                    local r2 = runner({ type = T, name = nm .. ' II', skill = 'none' }) or {}
                    if same_list(r2, r) then prefix = true end
                    specs[#specs + 1] = spec(opts.phase, { C('phase', { phase = opts.phase }), C('action_type', { type = T }),
                        C('action_name', { name = nm, prefix = prefix }) }, wear(extra), opts.tag)
                end
                -- a name that only matters together with a skill the handler also tests (if skill == X and name == Y)
                if T == 'spell' then
                    for _, sk in ipairs(lit_skills) do
                        local rs = by_skill[sk] or base
                        local rn = runner({ type = T, name = nm, skill = sk }) or {}
                        local extra2 = diff(rn, rs)
                        if #extra2 > 0 and not (same_list(rn, r) and #extra > 0) then
                            local r3 = runner({ type = T, name = nm .. ' II', skill = sk }) or {}
                            local pf = same_list(r3, rn) or nil
                            specs[#specs + 1] = spec(opts.phase, { C('phase', { phase = opts.phase }), C('action_type', { type = T }), C('action_skill', { skill = sk }),
                                C('action_name', { name = nm, prefix = pf }) }, wear(extra2), opts.tag)
                        end
                    end
                end
            end
        end
    end
    -- an exact name that a prefix line already covers with the same sets is redundant (Cure and Cure II..VI, a set called CurePrecast)
    local keep = {}
    for _, sp in ipairs(specs) do
        local redundant = false
        local nm
        for _, c in ipairs(sp.when) do if c.cond == 'action_name' then nm = c end end
        if nm then
            for _, other in ipairs(specs) do
                local on
                for _, c in ipairs(other.when) do if c.cond == 'action_name' then on = c end end
                if other ~= sp and on and on.args.prefix and #on.args.name < #nm.args.name and nm.args.name:sub(1, #on.args.name) == on.args.name and other.act.set == sp.act.set
                    and #other.when == #sp.when and other.group == sp.group then
                    local same = true
                    for i, c in ipairs(sp.when) do
                        if c.cond ~= 'action_name' and (other.when[i].cond ~= c.cond or tostring(other.when[i].args.type or other.when[i].args.skill or other.when[i].args.phase)
                            ~= tostring(c.args.type or c.args.skill or c.args.phase)) then same = false end
                    end
                    if same then redundant = true end
                end
            end
        end
        if not redundant then keep[#keep + 1] = sp end
    end
    return keep
end

-- runner(state) -> parts. state = { status, hpp, mpp, tp, town, buffs = { Name = true } }
-- opts = { literals = {...}, tag }
function Cv.probe_base(runner, opts)
    local U = mods.util
    local specs, notes = {}, {}
    local function fresh(status) return { status = status, hpp = 100, mpp = 100, tp = 0, town = false, buffs = {} } end
    local function sig(parts) return table.concat(parts or {}, '+') end
    for _, st in ipairs({ 'idle', 'engaged', 'resting' }) do
        local base = runner(fresh(st)) or {}
        local pc = C('phase', { phase = st })
        if #base > 0 then specs[#specs + 1] = spec('base', { pc }, wear(base), opts.tag) end
        for _, f in ipairs({ { 'hpp', 'hp' }, { 'mpp', 'mp' } }) do
            local key, short = f[1], f[2]
            local seq, changes, first_change = {}, 0, nil
            for v = 0, 100 do
                local s = fresh(st)
                s[key] = v
                seq[v] = runner(s) or {}
                if v > 0 and sig(seq[v]) ~= sig(seq[v - 1]) then changes = changes + 1 first_change = first_change or v end
            end
            if changes == 1 then
                if same_list(seq[100], base) then
                    local extra = diff(seq[0], base)
                    if #extra > 0 then specs[#specs + 1] = spec('base', { pc, C(short .. '_below', { n = first_change }) }, wear(extra), opts.tag) end
                elseif same_list(seq[0], base) then
                    local extra = diff(seq[100], base)
                    if #extra > 0 then specs[#specs + 1] = spec('base', { pc, C(short .. '_above', { n = first_change - 1 }) }, wear(extra), opts.tag) end
                end
            elseif changes > 1 then
                notes[#notes + 1] = { what = st .. ' ' .. key .. ' changes more than once', why = 'more than one threshold is not turned into lines' }
            end
        end
        local s = fresh(st)
        s.town = true
        local extra = diff(runner(s) or {}, base)
        if #extra > 0 then specs[#specs + 1] = spec('base', { pc, C('in_town') }, wear(extra), opts.tag) end
        for _, lit in ipairs(opts.literals or {}) do
            local eff = U.effect_id(lit)
            if eff then
                local s2 = fresh(st)
                s2.buffs[U.BUFFS[eff]] = true
                local ex2 = diff(runner(s2) or {}, base)
                if #ex2 > 0 then specs[#specs + 1] = spec('base', { pc, C('has_status', { effect = eff }) }, wear(ex2), opts.tag) end
            end
        end
    end
    return specs, notes
end

-- ---------------------------------------------------------------- putting specs into a list
local GROUP_RANK = { base = 1, precast = 2, midcast = 3, aftercast = 4 }

local function cond_key(conds)
    local parts = {}
    for _, c in ipairs(conds or {}) do
        local a = {}
        for k, v in pairs(c.args or {}) do a[#a + 1] = k .. '=' .. tostring(v) end
        table.sort(a)
        parts[#parts + 1] = c.cond .. '(' .. table.concat(a, ',') .. ')' .. (c.neg and '!' or '')
    end
    return table.concat(parts, '&')
end
Cv.cond_key = cond_key

-- drop duplicates, order general -> specific (a later line layers over an earlier one), give ids. Returns the list of lines.
function Cv.finish(specs, job)
    local L = mods.lists
    local seen, keep = {}, {}
    for i, s in ipairs(specs) do
        local key = s.group .. '|' .. cond_key(s.when) .. '|' .. tostring(s.act.set or s.act.type)
        if not seen[key] then seen[key] = true s.i = i keep[#keep + 1] = s end
    end
    table.sort(keep, function(a, b)
        local ra, rb = GROUP_RANK[a.group] or 9, GROUP_RANK[b.group] or 9
        if ra ~= rb then return ra < rb end
        if a.weight ~= b.weight then return a.weight < b.weight end
        return a.i < b.i
    end)
    local list = L.new_list(job, 'Advanced')
    for _, s in ipairs(keep) do
        local line = L.add(list, s.when, s.act, { src = s.src })
        line.note = s.note
    end
    return list.lines
end

return Cv
