--[[
gio_gearswap.lua: the reader for Windower GearSwap Lua files (<Name>_<JOB>.lua), plain and Mote / Selindrile shaped, and `//gs export` output.

  1. RUN the file in the recording sandbox (gio_sandbox.lua): get_sets (and, for Mote shaped files, job_setup, user_setup, init_gear_sets in that
     order, with the Mote / Sel libraries stubbed: the user's own library files are never run). The `sets` table that results is walked into sets.
  2. Modes come from the state objects the file declared (state.OffenseMode:options('Normal', 'Acc') ...).
  3. LINES come from the set names (gio_convert.names_to_lines) and from CALLING the file's own handlers with made-up actions and states
     (precast, midcast, status_change, buff_change, job_precast, job_post_midcast, customize_idle_set, customize_melee_set ...).
  4. Whatever is not recognised is reported in `unconverted` with its line range; the sets are kept either way.
If the run fails (syntax error, budget) the static parse (gio_static.lua) still reads the set tables.
]]

local G = {}
local mods

function G.init(m) mods = m end

-- functions a GearSwap / Mote file defines that carry LOGIC (as opposed to setup)
local PROBED = { precast = 'precast', job_precast = 'precast', job_post_precast = 'precast', midcast = 'midcast', job_midcast = 'midcast',
    job_post_midcast = 'midcast', status_change = 'base', job_status_change = 'base', buff_change = 'buff', job_buff_change = 'buff',
    customize_idle_set = 'idle', customize_melee_set = 'engaged', customize_resting_set = 'resting' }
local LOGIC = { 'precast', 'midcast', 'aftercast', 'pretarget', 'filtered_action', 'status_change', 'buff_change', 'self_command', 'pet_midcast',
    'pet_aftercast', 'pet_change', 'pet_status_change', 'sub_job_change', 'job_precast', 'job_midcast', 'job_post_precast', 'job_post_midcast',
    'job_aftercast', 'job_post_aftercast', 'job_pet_midcast', 'job_pet_aftercast', 'job_status_change', 'job_buff_change', 'job_self_command',
    'job_state_change', 'job_update', 'job_handle_equipping_gear', 'job_filter_pretarget', 'job_pretarget', 'job_pet_status_change',
    'customize_idle_set', 'customize_melee_set', 'customize_resting_set', 'customize_defense_set', 'customize_kiting_set', 'customize_passive_set' }

local FAMILIES = { { pat = '^mote%-', name = 'Mote', tier = 2 }, { pat = '^sel%-', name = 'Selindrile', tier = 3 }, { pat = '^selindrile', name = 'Selindrile', tier = 3 },
    { pat = '^organizer', name = 'Organizer', tier = 0, note = 'moves items between bags: never run' }, { pat = '^arcon', name = 'Arcon', tier = 2 },
    { pat = '^sammeh', name = 'Sammeh', tier = 2 }, { pat = '^kinematics', name = 'Kinematics', tier = 2 }, { pat = '^aikar', name = 'Aikar', tier = 2 } }

function G.library_info(name)
    local low = tostring(name):lower():gsub('%.lua$', '')
    for _, f in ipairs(FAMILIES) do
        if low:find(f.pat) then return { name = name, family = f.name, tier = f.tier, note = f.note } end
    end
    return { name = name, family = 'file', tier = 1 }
end

local function cap(st) return st:sub(1, 1):upper() .. st:sub(2) end

local function make_spell(a)
    local U = mods.util
    local name = a.name
    if name == '\1none' then name = 'Zzz Probe' end
    local skill = a.skill
    if skill == '\1none' then skill = 'None' end
    local spell = { english = name, en = name, name = name, id = 1, skill = skill, element = 'None', mp_cost = 0, tp_cost = 0, cast_time = 1, recast_id = 0,
        interrupted = false, range = 20, targets = { Self = true }, targets_str = 'Self',
        target = { type = 'SELF', name = 'Tester', id = 1, hpp = 100, distance = 1, is_npc = false, in_party = true, raw = {} } }
    if a.type == 'spell' then
        spell.action_type, spell.prefix = 'Magic', '/magic'
        local sk = skill
        if sk == 'Elemental Magic' or sk == 'Dark Magic' then spell.type = 'BlackMagic'
        elseif sk == 'Singing' then spell.type, spell.prefix = 'BardSong', '/song'
        elseif sk == 'Ninjutsu' then spell.type, spell.prefix = 'Ninjutsu', '/ninjutsu'
        elseif sk == 'Summoning Magic' then spell.type = 'SummonerPact'
        elseif sk == 'Blue Magic' then spell.type = 'BlueMagic'
        elseif sk == 'Geomancy' then spell.type = 'Geomancy'
        else spell.type = 'WhiteMagic' end
    elseif a.type == 'ja' then spell.action_type, spell.prefix, spell.type = 'Ability', '/jobability', 'JobAbility'
    elseif a.type == 'ws' then spell.action_type, spell.prefix, spell.type, spell.skill = 'Ability', '/weaponskill', 'WeaponSkill', 'Sword'
    elseif a.type == 'item' then spell.action_type, spell.prefix, spell.type = 'Item', '/item', 'Item'
    elseif a.type == 'ranged' then spell.action_type, spell.prefix, spell.type = 'Ranged Attack', '/range', 'Ranged Attack'
    end
    if U.skill_name(skill) == nil and a.type == 'spell' then spell.skill = skill end
    return setmetatable(spell, { __index = function(_, k) return mods.sandbox.new_proxy('spell.' .. tostring(k)) end })
end

-- read(text, ctx) -> result
-- ctx = { file, char, job, resolve = fn(name) -> text, format = 'gearswap' | 'gs-export' }
function G.read(text, ctx)
    ctx = ctx or {}
    local U, S, Sb, Tree, Cv, L = mods.util, mods.sets, mods.sandbox, mods.tree, mods.convert, mods.lists
    local res = { format = ctx.format or 'gearswap', file = ctx.file, char = ctx.char, job = ctx.job, sets = {}, order = {}, dynamic = {}, modes = {}, lines = {},
        unconverted = {}, libs = {}, warnings = {}, stubbed = {}, functions = {}, converted_from = {} }

    local box = Sb.new({ slot_name = S.slot_name, resolve = ctx.resolve, towns = U.TOWNS })
    local env = box.env
    local function fn(name)
        local v = rawget(env, name)
        if type(v) == 'function' then return v end
        return nil
    end

    -- 1. run the file
    local ok, err = box.run(text, '=' .. tostring(ctx.file or 'gearswap'))
    if not ok then res.warnings[#res.warnings + 1] = 'the file did not run cleanly: ' .. tostring(err) end
    local ran = ok
    if fn('get_sets') then
        local ok2, e2 = box.call(fn('get_sets'))
        if not ok2 then res.warnings[#res.warnings + 1] = 'get_sets stopped: ' .. tostring(e2) else ran = true end
    end
    if fn('init_gear_sets') then
        for _, n in ipairs({ 'job_setup', 'user_setup', 'init_gear_sets' }) do
            if fn(n) then
                local ok3, e3 = box.call(fn(n))
                if not ok3 then res.warnings[#res.warnings + 1] = n .. ' stopped: ' .. tostring(e3) elseif n == 'init_gear_sets' then ran = true end
            end
        end
    end
    for _, w in ipairs(box.warnings) do res.warnings[#res.warnings + 1] = w end

    -- 2. the sets
    local sets_root = rawget(env, 'sets')
    if type(sets_root) == 'table' then Sb.freeze(sets_root) end
    local tree = { sets = {}, order = {}, dynamic = {}, index = {} }
    if type(sets_root) == 'table' then tree = Tree.walk(sets_root, { skip = { naked = true }, root_name = 'Imported' }) end
    if next(tree.sets) == nil then
        -- the recording run found nothing: read the set tables without running anything
        local st = mods.static.parse(text)
        if next(st.sets) ~= nil then
            Sb.freeze(st.sets)
            tree = Tree.walk(st.sets, { skip = { naked = true } })
            res.warnings[#res.warnings + 1] = 'the sets were read without running the file (static parse)'
            res.method = 'parsed'
        end
    else
        res.method = 'run'
    end
    res.sets, res.order, res.dynamic = tree.sets, tree.order, tree.dynamic
    if res.format == 'gs-export' and res.sets.exported then
        res.sets.Exported, res.sets.exported = res.sets.exported, nil
        for i, n in ipairs(res.order) do if n == 'exported' then res.order[i] = 'Exported' end end
    end

    -- 3. modes the file declared
    local state = rawget(env, 'state')
    if type(state) == 'table' then
        for k, v in pairs(state) do
            if type(k) == 'string' and Sb.is_mode(v) and v._options and #v._options >= 2 then
                local short = k:gsub('Mode$', '')
                local opts = {}
                for _, o in ipairs(v._options) do if type(o) == 'string' then opts[#opts + 1] = o end end
                if #opts >= 2 then res.modes[short] = opts end
            end
        end
    end

    -- libraries
    local seen = {}
    for _, name in ipairs(box.libs) do
        if not seen[name] then seen[name] = true res.libs[#res.libs + 1] = G.library_info(name) end
    end
    for name in tostring(text):gmatch('include%s*%(%s*[\'"]([^\'"]+)[\'"]') do
        if not seen[name] then seen[name] = true res.libs[#res.libs + 1] = G.library_info(name) end
    end
    if res.format == 'gearswap' then
        for _, l in ipairs(res.libs) do
            if l.family == 'Mote' then res.variant = 'mote' end
            if l.family == 'Selindrile' and res.variant ~= 'mote' then res.variant = 'selindrile' end
        end
    end

    if ctx.sets_only then
        res.can_run = ran
        return res
    end

    -- the functions the file defined (logic) with their line ranges
    local probed = {}
    for _, name in ipairs(LOGIC) do
        local f = fn(name)
        if f then
            local info = (debug and debug.getinfo) and debug.getinfo(f, 'S') or {}
            res.functions[#res.functions + 1] = { name = name, from = info.linedefined, to = info.lastlinedefined }
            probed[#probed + 1] = name
        end
    end
    res.has_logic = #probed > 0

    -- 4. lines from the set names
    local modes_decl = {}
    for k, v in pairs(res.modes) do modes_decl[k] = v end
    local specs, unassigned, auto = Cv.names_to_lines(res.order, modes_decl)
    res.unassigned = unassigned
    res.modes = modes_decl
    res.auto_modes = auto

    -- 5. lines from the file's own handlers
    local index = tree.index
    local pending, inline_sig, inline_n = {}, {}, 0
    local placeholder = {}
    local function inline(tbl)
        local set = {}
        for k, v in pairs(tbl) do
            local slot = S.slot_name(k)
            if slot then
                local it = Tree.item(v)
                if it then set[slot] = it end
            end
        end
        if next(set) == nil then return nil end
        local sig = S.signature(set)
        if inline_sig[sig] then return inline_sig[sig] end
        inline_n = inline_n + 1
        local name = 'inline' .. inline_n
        pending[name] = set
        inline_sig[sig] = name
        return name
    end
    local function parts_of(v, depth)
        depth = depth or 0
        if depth > 8 or type(v) ~= 'table' or Sb.is_proxy(v) then return {} end
        if v == placeholder then return { '\1base' } end
        local nm = index[v]
        if nm then return { nm } end
        local org = box.origin[v]
        if org then
            local out = {}
            for _, p in ipairs(org) do
                for _, x in ipairs(parts_of(p, depth + 1)) do out[#out + 1] = x end
            end
            return out
        end
        local nm2 = inline(v)
        return nm2 and { nm2 } or {}
    end

    local warned = {}
    local function call_collect(f, name, ...)
        local parts = {}
        box.sink = function(...)
            for i = 1, select('#', ...) do
                for _, x in ipairs(parts_of((select(i, ...)))) do parts[#parts + 1] = x end
            end
        end
        box.cancelled = false
        local ok4, r = box.call(f, ...)
        box.sink = nil
        if not ok4 then
            if not warned[name] then warned[name] = true res.warnings[#res.warnings + 1] = name .. ' could not be probed: ' .. tostring(r) end
            return nil, r
        end
        return parts, r
    end

    local function apply_state(st)
        local p = env.player
        rawset(p, 'status', cap(st.status))
        rawset(p, 'hpp', st.hpp)
        rawset(p, 'mpp', st.mpp)
        rawset(p, 'hp', st.hpp * 20)
        rawset(p, 'mp', st.mpp * 10)
        rawset(p, 'tp', st.tp or 0)
        local b = {}
        for k, v in pairs(st.buffs or {}) do b[k] = v and 1 or nil end
        rawset(env, 'buffactive', b)
        rawset(env.world, 'area', st.town and 'Bastok Markets' or 'Nowhere')
    end
    local function neutral() return { status = 'idle', hpp = 100, mpp = 100, tp = 0, town = false, buffs = {} } end

    local literal_cache = {}
    local function literals_of(f)
        if literal_cache[f] then return literal_cache[f] end
        local src = U.function_source(text, f)
        local lits = src and U.literals(src) or {}
        literal_cache[f] = lits
        return lits
    end
    local function merge_literals(fns)
        local out, seen2 = {}, {}
        for _, f in ipairs(fns) do
            for _, l in ipairs(literals_of(f)) do if not seen2[l] then seen2[l] = true out[#out + 1] = l end end
        end
        return out
    end

    local converted_by = {}
    local function note_conv(name, count)
        converted_by[name] = count
        res.converted_from[#res.converted_from + 1] = { fn = name, lines = count }
    end

    if ran and res.has_logic then
        apply_state(neutral())
        -- precast / midcast
        for _, phase in ipairs({ 'precast', 'midcast' }) do
            local fns, names = {}, {}
            for n, kind in pairs(PROBED) do
                if kind == phase and fn(n) then fns[#fns + 1] = fn(n) names[#names + 1] = n end
            end
            table.sort(names)
            fns = {}
            for _, n in ipairs(names) do fns[#fns + 1] = fn(n) end
            if #fns > 0 then
                local got = Cv.probe_actions(function(a)
                    apply_state(neutral())
                    local all = {}
                    for i, f in ipairs(fns) do
                        local ev = { handled = false, cancel = false }
                        local parts = call_collect(f, names[i], make_spell(a), {}, nil, ev)
                        for _, x in ipairs(parts or {}) do all[#all + 1] = x end
                    end
                    return all
                end, { phase = phase, literals = merge_literals(fns), tag = phase, exclude = Cv.exclusions(res.sets) })
                for _, s in ipairs(got) do s.src = 'probe:' .. table.concat(names, ',') specs[#specs + 1] = s end
                for _, n in ipairs(names) do note_conv(n, #got) end
            end
        end
        -- idle / engaged / resting from status_change and the customize hooks
        for _, n in ipairs({ 'status_change', 'job_status_change' }) do
            local f = fn(n)
            if f then
                local got = Cv.probe_base(function(st)
                    apply_state(st)
                    return (call_collect(f, n, cap(st.status), 'Idle', {}))
                end, { literals = literals_of(f), tag = n })
                for _, s in ipairs(got) do s.src = 'probe:' .. n specs[#specs + 1] = s end
                note_conv(n, #got)
            end
        end
        for _, n in ipairs({ 'customize_idle_set', 'customize_melee_set', 'customize_resting_set' }) do
            local f = fn(n)
            if f then
                local status = PROBED[n]
                local got = Cv.probe_base(function(st)
                    if st.status ~= status then return {} end
                    apply_state(st)
                    local parts, r = call_collect(f, n, placeholder)
                    if not parts then return {} end
                    local out = {}
                    for _, x in ipairs(parts_of(r)) do if x ~= '\1base' then out[#out + 1] = x end end
                    return out
                end, { literals = literals_of(f), tag = n })
                for _, s in ipairs(got) do s.src = 'probe:' .. n specs[#specs + 1] = s end
                note_conv(n, #got)
            end
        end
        -- buff_change
        for _, n in ipairs({ 'buff_change', 'job_buff_change' }) do
            local f = fn(n)
            if f then
                local base = call_collect(f, n, 'Zzz Probe', false, {}) or {}
                local count = 0
                for _, lit in ipairs(literals_of(f)) do
                    apply_state({ status = 'idle', hpp = 100, mpp = 100, tp = 0, town = false, buffs = { [lit] = true } })
                    local parts = call_collect(f, n, lit, true, {}) or {}
                    local extra = Cv.diff(parts, base)
                    if #extra > 0 then
                        local eff = U.effect_id(lit)
                        if eff then
                            local sp = Cv.spec('base', { L.cond('has_status', { effect = eff }) }, table.concat(extra, '+'), n)
                            sp.src = 'probe:' .. n
                            specs[#specs + 1] = sp
                            count = count + 1
                        else
                            res.unconverted[#res.unconverted + 1] = { what = n .. ' for "' .. lit .. '"', why = 'that effect is not one the list can read yet' }
                        end
                    end
                end
                apply_state(neutral())
                note_conv(n, count)
            end
        end
        apply_state(neutral())
    end

    -- keep only the inline sets a line uses
    local final_specs = {}
    for _, s in ipairs(specs) do
        final_specs[#final_specs + 1] = s
        for part in tostring(s.act.set):gmatch('[^+]+') do
            if pending[part] and not res.sets[part] then
                res.sets[part] = pending[part]
                res.order[#res.order + 1] = part
            end
        end
    end
    res.lines = Cv.finish(final_specs, res.job)

    -- what was not converted
    for _, u in ipairs(res.unassigned) do
        res.unconverted[#res.unconverted + 1] = { what = 'set ' .. u.name, why = u.why, kind = 'set' }
    end
    for _, f in ipairs(res.functions) do
        local conv = converted_by[f.name]
        if f.name == 'aftercast' or f.name == 'job_aftercast' or f.name == 'job_post_aftercast' then
            res.converted_from[#res.converted_from + 1] = { fn = f.name, lines = 0, note = 'not needed: after an action the idle / engaged / resting lines run again' }
        elseif conv == nil then
            res.unconverted[#res.unconverted + 1] = { what = 'function ' .. f.name, why = 'custom function', from = f.from, to = f.to, kind = 'function' }
        elseif conv == 0 then
            res.unconverted[#res.unconverted + 1] = { what = 'function ' .. f.name, why = 'no branch of it equips a set I can turn into a line', from = f.from, to = f.to, kind = 'function' }
        end
    end
    -- send_command / lockstyle calls: not run on the Sets path, so they are named, never run or stored
    local sc_ok, sc = pcall(function() return mods.static.parse(text).commands end)
    for _, c in ipairs(sc_ok and sc or {}) do
        local t = c.text and c.text:match('^%s*(.-)%s*$') or nil
        local low = t and t:lower() or ''
        local detail = low:match('^input%s+(/lockstyleset%s*%d*)') or low:match('^(gs%s+c%s+lockstyle[%w%s]*)')
        local what = detail and 'lockstyle' or 'send_command'
        if detail then detail = detail:gsub('%s+$', ''):gsub('%s+', ' ') end
        res.unconverted[#res.unconverted + 1] = { what = what, why = 'not run on the Sets path: ' .. (t or '(computed text)'), kind = 'command', detail = detail }
    end
    for _, d in ipairs(res.dynamic) do
        res.warnings[#res.warnings + 1] = 'set ' .. d.set .. ', slot ' .. d.slot .. ': ' .. d.why
    end
    -- stubbed globals the file read that are not part of the usual API
    local common = { windower = true, res = true, gear = true, info = true, options = true, classes = true, mote_vars = true, skill_ids = true }
    for _, k in ipairs(box.unknown) do
        if not common[k] and #res.stubbed < 20 then res.stubbed[#res.stubbed + 1] = k end
    end
    res.can_run = ran
    return res
end

return G
