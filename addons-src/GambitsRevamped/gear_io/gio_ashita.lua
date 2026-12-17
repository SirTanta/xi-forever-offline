--[[
gio_ashita.lua: readers for the Ashita side and the old XML switchers.
  * LuAshitacast profiles (Ashita v4): <JOB>.lua with profile.Sets and profile.HandleDefault / HandlePrecast / HandleMidcast / HandleAbility /
    HandleWeaponskill / HandleItem / HandlePreshot / HandleMidshot. The profile is RUN in the recording sandbox (gFunc and gData are mocks that
    record what the handlers equip), then each handler is called with made-up actions and states and the result becomes Gear Gambit lines.
  * legacy Ashitacast XML (Ashita v3) and Spellcast XML (Windower, very old): <set name=...> with slot elements, <var>, and <rules> built of
    <if> / <elseif> / <else> with <equip when=... set=.../>. Plain branches become lines; variables that are cycled become mode toggles.
Schemas are written against hand-made sample files (tests/ui/fixtures/gear_io), not downloaded ones.
]]

local A = {}
local mods
function A.init(m) mods = m end

local function cap(st) return st:sub(1, 1):upper() .. st:sub(2) end

-- ================================================================ LuAshitacast
local HANDLERS = {
    HandlePrecast = { phase = 'precast', type = 'spell' },
    HandleMidcast = { phase = 'midcast', type = 'spell' },
    HandleAbility = { phase = 'precast', type = 'ja' },
    HandleWeaponskill = { phase = 'precast', type = 'ws' },
    HandleItem = { phase = 'precast', type = 'item' },
    HandlePreshot = { phase = 'precast', type = 'ranged' },
    HandleMidshot = { phase = 'midcast', type = 'ranged' },
}
local HANDLER_ORDER = { 'HandlePrecast', 'HandleMidcast', 'HandleAbility', 'HandleWeaponskill', 'HandleItem', 'HandlePreshot', 'HandleMidshot' }
local SKILL_TYPE = { ['Healing Magic'] = 'White Magic', ['Divine Magic'] = 'White Magic', ['Enhancing Magic'] = 'White Magic', ['Enfeebling Magic'] = 'White Magic',
    ['Elemental Magic'] = 'Black Magic', ['Dark Magic'] = 'Black Magic', Ninjutsu = 'Ninjutsu', Singing = 'Bard Song', ['Summoning Magic'] = 'Summoning',
    ['Blue Magic'] = 'Blue Magic', Geomancy = 'Geomancy' }

function A.read_luashitacast(text, ctx)
    ctx = ctx or {}
    local U, S, Sb, Tree, Cv, L = mods.util, mods.sets, mods.sandbox, mods.tree, mods.convert, mods.lists
    local res = { format = 'luashitacast', file = ctx.file, char = ctx.char, job = ctx.job, sets = {}, order = {}, dynamic = {}, modes = {}, lines = {},
        unconverted = {}, libs = {}, warnings = {}, stubbed = {}, functions = {}, converted_from = {} }
    local box = Sb.new({ slot_name = S.slot_name, resolve = ctx.resolve, towns = U.TOWNS })
    local env = box.env
    local state = { player = nil, action = nil, area = 'Nowhere', buffs = {} }
    local sink_parts

    local index = {}
    local pending, inline_sig, inline_n = {}, {}, 0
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
        if depth > 8 then return {} end
        if type(v) == 'string' then
            local low = v:lower()
            for k in pairs(res.sets) do if k:lower() == low then return { k } end end
            return {}
        end
        if type(v) ~= 'table' or Sb.is_proxy(v) then return {} end
        if index[v] then return { index[v] } end
        local org = box.origin[v]
        if org then
            local out = {}
            for _, p in ipairs(org) do for _, x in ipairs(parts_of(p, depth + 1)) do out[#out + 1] = x end end
            return out
        end
        local nm = inline(v)
        return nm and { nm } or {}
    end

    local function record(x)
        if sink_parts then for _, p in ipairs(parts_of(x)) do sink_parts[#sink_parts + 1] = p end end
    end
    local function lenient(name)
        return setmetatable({}, { __index = function(t, k) local p = Sb.new_proxy(name .. '.' .. tostring(k)) rawset(t, k, p) return p end })
    end
    local gFunc = lenient('gFunc')
    gFunc.EquipSet = function(x) record(x) end
    gFunc.InterimEquipSet = gFunc.EquipSet
    gFunc.ForceEquipSet = gFunc.EquipSet
    gFunc.Equip = function(slot, name) if type(slot) == 'string' and type(name) == 'string' then record({ [slot] = name }) end end
    gFunc.ForceEquip = gFunc.Equip
    gFunc.Combine = env.set_combine
    gFunc.Disable = function() end
    gFunc.Enable = function() end
    gFunc.LockSet = function() end
    gFunc.Message = function() end
    gFunc.Echo = function() end
    local gData = lenient('gData')
    gData.GetPlayer = function() return state.player end
    gData.GetAction = function() return state.action end
    gData.GetEnvironment = function()
        return setmetatable({ Area = state.area, Day = 'Firesday', Weather = 'Clear', RawWeather = 'Clear', Time = 12, Moon = 'Full Moon', MoonPhase = 'Full Moon' },
            { __index = function(_, k) return Sb.new_proxy('environment.' .. tostring(k)) end })
    end
    gData.GetBuffCount = function(n) return state.buffs[n] and 1 or 0 end
    gData.GetPet = function() return nil end
    env.gFunc, env.gData = gFunc, gData
    env.gSettings, env.gState = lenient('gSettings'), lenient('gState')

    local function set_player(st, status)
        state.player = setmetatable({ Status = cap(status or 'idle'), HPP = st and st.hpp or 100, MPP = st and st.mpp or 100, TP = st and st.tp or 0,
            HP = (st and st.hpp or 100) * 20, MP = (st and st.mpp or 100) * 10, MainJob = ctx.job or 'RDM', SubJob = 'NIN', MainJobLevel = 99, Name = 'Tester',
            IsMoving = false }, { __index = function(_, k) return Sb.new_proxy('player.' .. tostring(k)) end })
        state.area = (st and st.town) and 'Bastok Markets' or 'Nowhere'
        state.buffs = (st and st.buffs) or {}
    end
    local function set_action(a)
        local name = a.name == '\1none' and 'Zzz Probe' or a.name
        local skill = a.skill == '\1none' and 'None' or a.skill
        local typ = 'Ability'
        if a.type == 'spell' then typ = SKILL_TYPE[skill] or 'White Magic'
        elseif a.type == 'ws' then typ = 'Weaponskill'
        elseif a.type == 'item' then typ = 'Item'
        elseif a.type == 'ranged' then typ = 'Ranged' end
        state.action = setmetatable({ Name = name, Skill = skill, Type = typ, Element = 'None', MpCost = 0, CastTime = 1 },
            { __index = function(_, k) return Sb.new_proxy('action.' .. tostring(k)) end })
    end

    -- 1. run the profile
    local ok, profile = box.run(text, '=' .. tostring(ctx.file or 'luashitacast'))
    if not ok then res.warnings[#res.warnings + 1] = 'the profile did not run cleanly: ' .. tostring(profile) profile = nil end
    local ran = ok and type(profile) == 'table'
    local sets_root = ran and profile.Sets or nil
    if type(sets_root) ~= 'table' then
        ran = false
        sets_root = nil
    end
    local tree
    if sets_root then
        Sb.freeze(sets_root)
        tree = Tree.walk(sets_root, { root_name = 'Imported' })
        res.method = 'run'
    else
        local st = mods.static.parse(text)
        Sb.freeze(st.sets)
        tree = Tree.walk(st.sets, {})
        res.method = 'parsed'
        res.warnings[#res.warnings + 1] = 'the sets were read without running the profile (static parse)'
    end
    res.sets, res.order, res.dynamic = tree.sets, tree.order, tree.dynamic
    index = tree.index
    for _, d in ipairs(res.dynamic) do res.warnings[#res.warnings + 1] = 'set ' .. d.set .. ', slot ' .. d.slot .. ': ' .. d.why end

    -- 2. lines from the handlers
    local specs = {}
    local function source_of(f) return U.function_source(text, f) end
    if ran then
        local probe_ok = {}
        local def = profile.HandleDefault
        if type(def) == 'function' then
            local lits = U.literals(source_of(def) or '')
            local got, notes = Cv.probe_base(function(st)
                set_player(st, st.status)
                sink_parts = {}
                local ok2 = box.call(def)
                local out = sink_parts
                sink_parts = nil
                if not ok2 then return {} end
                return out
            end, { literals = lits, tag = 'HandleDefault' })
            for _, s in ipairs(got) do s.src = 'probe:HandleDefault' specs[#specs + 1] = s end
            for _, n in ipairs(notes or {}) do res.unconverted[#res.unconverted + 1] = { what = 'HandleDefault: ' .. n.what, why = n.why } end
            probe_ok.HandleDefault = #got
            local info = debug.getinfo(def, 'S')
            res.functions[#res.functions + 1] = { name = 'HandleDefault', from = info.linedefined, to = info.lastlinedefined }
        end
        for _, hname in ipairs(HANDLER_ORDER) do
            local f = profile[hname]
            if type(f) == 'function' then
                local h = HANDLERS[hname]
                local lits = U.literals(source_of(f) or '')
                local got = Cv.probe_actions(function(a)
                    set_player({ hpp = 100, mpp = 100, tp = 0, town = false, buffs = {} }, 'idle')
                    set_action(a)
                    sink_parts = {}
                    local ok2 = box.call(f)
                    local out = sink_parts
                    sink_parts = nil
                    if not ok2 then return {} end
                    return out
                end, { phase = h.phase, types = { [h.type] = true }, literals = lits, tag = hname, exclude = Cv.exclusions(res.sets) })
                for _, s in ipairs(got) do s.src = 'probe:' .. hname specs[#specs + 1] = s end
                probe_ok[hname] = #got
                local info = debug.getinfo(f, 'S')
                res.functions[#res.functions + 1] = { name = hname, from = info.linedefined, to = info.lastlinedefined }
                res.converted_from[#res.converted_from + 1] = { fn = hname, lines = #got }
                if #got == 0 then
                    res.unconverted[#res.unconverted + 1] = { what = 'function ' .. hname, why = 'no branch of it equips a set I can turn into a line', from = info.linedefined, to = info.lastlinedefined, kind = 'function' }
                end
            end
        end
        if probe_ok.HandleDefault ~= nil then res.converted_from[#res.converted_from + 1] = { fn = 'HandleDefault', lines = probe_ok.HandleDefault } end
        if probe_ok.HandleDefault == 0 then
            res.unconverted[#res.unconverted + 1] = { what = 'function HandleDefault', why = 'no branch of it equips a set I can turn into a line', kind = 'function' }
        end
        if type(profile.HandleCommand) == 'function' then
            local info = debug.getinfo(profile.HandleCommand, 'S')
            res.unconverted[#res.unconverted + 1] = { what = 'function HandleCommand', why = 'custom function (typed commands are not converted)', from = info.linedefined, to = info.lastlinedefined, kind = 'function' }
        end
        res.has_logic = true
    end
    -- the names Idle / TP / Resting are a fair guess when the handlers gave no base lines (static parse, or a handler that was too dynamic)
    local have_base = false
    for _, s in ipairs(specs) do if s.group == 'base' then have_base = true end end
    if not have_base then
        local ALIAS = { idle = 'idle', tp = 'engaged', engaged = 'engaged', melee = 'engaged', resting = 'resting', rest = 'resting' }
        for _, n in ipairs(res.order) do
            local ph = ALIAS[n:lower()]
            if ph then
                local sp = Cv.spec('base', { L.cond('phase', { phase = ph }) }, n, n)
                sp.src = 'name'
                specs[#specs + 1] = sp
            end
        end
    end
    for _, s in ipairs(specs) do
        for part in tostring(s.act.set):gmatch('[^+]+') do
            if pending[part] and not res.sets[part] then res.sets[part] = pending[part] res.order[#res.order + 1] = part end
        end
    end
    res.lines = Cv.finish(specs, res.job)
    res.can_run = ran
    return res
end

-- ================================================================ Spellcast / Ashitacast XML
local SLOT_TAGS = { main = true, sub = true, range = true, ranged = true, ammo = true, head = true, neck = true, lear = true, rear = true, ear1 = true, ear2 = true,
    body = true, hands = true, lring = true, rring = true, ring1 = true, ring2 = true, back = true, waist = true, legs = true, feet = true }

local STATUS_WORD = { engaged = 'engaged', idle = 'idle', resting = 'resting', rest = 'resting', fighting = 'engaged' }

function A.read_xml(text, ctx)
    ctx = ctx or {}
    local U, S, X, Cv, L = mods.util, mods.sets, mods.xml, mods.convert, mods.lists
    local root, why = X.parse(text)
    local res = { format = 'spellcast-xml', file = ctx.file, char = ctx.char, job = ctx.job, sets = {}, order = {}, dynamic = {}, modes = {}, lines = {},
        unconverted = {}, libs = {}, warnings = {}, stubbed = {}, functions = {}, converted_from = {}, has_logic = false }
    if not root then res.warnings[#res.warnings + 1] = 'not valid XML: ' .. tostring(why) return res end
    if root.name == 'ashitacast' then res.format = 'ashitacast-xml' end

    -- ---- sets
    local raw = {}            -- name -> { slots = {slot=value}, base = name, group = }
    local order = {}
    local function add_set(el, group)
        local name = el.attrs.name
        if not name or name == '' then return end
        local slots = {}
        for _, c in ipairs(el.children) do
            if SLOT_TAGS[c.name] then slots[c.name] = X.text(c) end
        end
        local key = U.safe_name(name)
        if raw[key] and group then key = group .. '.' .. name end
        raw[key] = { slots = slots, base = el.attrs.baseset, group = group, name = name }
        order[#order + 1] = key
    end
    local function scan_sets(el, group)
        for _, c in ipairs(el.children) do
            if c.name == 'set' then add_set(c, group)
            elseif c.name == 'group' then scan_sets(c, c.attrs.name or group) end
        end
    end
    for _, sets_el in ipairs(X.kids(root, 'sets')) do scan_sets(sets_el, nil) end
    -- a duplicate name in two groups: add_set gave the later one the key Group.Name
    local resolved = {}
    local function resolve(key, depth)
        if resolved[key] then return resolved[key] end
        depth = depth or 0
        local r = raw[key]
        if not r or depth > 8 then return {} end
        local out = {}
        if r.base then
            local bkey = r.base
            if not raw[bkey] then
                for k, v in pairs(raw) do if v.name == r.base and (v.group == r.group) then bkey = k end end
            end
            for slot, v in pairs(resolve(bkey, depth + 1)) do out[slot] = v end
        end
        for slot, v in pairs(r.slots) do out[slot] = v end
        resolved[key] = out
        return out
    end
    local setkey = {}          -- name used in a rule -> key
    for _, key in ipairs(order) do
        local r = raw[key]
        local flat = {}
        for slot, v in pairs(resolve(key)) do flat[slot] = v end
        local set = {}
        for slot, v in pairs(flat) do
            local sl = S.slot_name(slot)
            local it = mods.tree.item(v)
            if sl and it then set[sl] = it end
        end
        if next(set) then
            res.sets[key] = set
            res.order[#res.order + 1] = key
            setkey[key] = key
            if not setkey[r.name] then setkey[r.name] = key end
        end
    end

    -- ---- variables and modes
    local vars = {}
    for _, vs in ipairs(X.kids(root, 'variables')) do
        for _, v in ipairs(X.kids(vs, 'var')) do
            local nm = v.attrs.name
            if nm then vars[nm:lower()] = { name = nm, value = v.attrs.value or X.text(v) } end
        end
    end
    for _, v in ipairs(X.kids(root, 'var')) do
        local nm = v.attrs.name
        if nm then vars[nm:lower()] = { name = nm, value = v.attrs.value or X.text(v) } end
    end
    local cycles = {}
    local function scan_cycle(s)
        for var, rest in tostring(s):gmatch('[Cc]ycle%s+([%w_]+)%s+([^<>\n"]+)') do
            local opts = {}
            for w in rest:gmatch('%S+') do opts[#opts + 1] = w end
            if #opts >= 2 and not cycles[var:lower()] then cycles[var:lower()] = { name = var, options = opts } end
        end
    end
    local function scan_el(el)
        for _, v in pairs(el.attrs) do scan_cycle(v) end
        scan_cycle(el.text)
        for _, c in ipairs(el.children) do scan_el(c) end
    end
    scan_el(root)
    for low, c in pairs(cycles) do
        local opts = {}
        local cur = vars[low] and vars[low].value
        -- the variable's own value leads the list
        if cur and cur ~= '' then opts[1] = cur end
        for _, o in ipairs(c.options) do
            local have = false
            for _, x in ipairs(opts) do if x:lower() == o:lower() then have = true end end
            if not have then opts[#opts + 1] = o end
        end
        res.modes[(vars[low] and vars[low].name) or c.name] = opts
    end

    -- ---- rules
    local specs = {}
    local inline_n = 0
    local function unconv(what, why2) res.unconverted[#res.unconverted + 1] = { what = what, why = why2, kind = 'rule' } end

    local function atoms_of(el)
        -- returns a list of ALTERNATIVES; each alternative is a list of conds. nil + why when the branch cannot be converted.
        local attrs = el.attrs
        local combine_or = (attrs.mode or ''):lower() == 'or'
        local groups = {}          -- each a list of alternatives (one attribute can be an OR list)
        local function add_group(alts) groups[#groups + 1] = alts end
        -- the attributes in the same order every run (pairs order changes with the heap, and the conditions of a line would swap places)
        local attr_keys = {}
        for k in pairs(attrs) do attr_keys[#attr_keys + 1] = k end
        table.sort(attr_keys, function(a, b) return a:lower() < b:lower() end)
        for _, k in ipairs(attr_keys) do
            local v = attrs[k]
            local neg = false
            local key = k
            if key:sub(1, 3) == 'not' then neg = true key = key:sub(4) end
            local values = {}
            for piece in (v .. '|'):gmatch('(.-)|') do if piece ~= '' then values[#values + 1] = piece end end
            local alts = {}
            if key == 'spell' then
                for _, p in ipairs(values) do
                    local pre = p:match('^(.-)%*$')
                    local post = p:match('^%*(.-)$')
                    if pre and not pre:find('%*') then alts[#alts + 1] = { L.cond('action_name', { name = pre, prefix = true }, neg) }
                    elseif post and not post:find('%*') then alts[#alts + 1] = { L.cond('action_name', { name = post, contains = true }, neg) }
                    else alts[#alts + 1] = { L.cond('action_name', { name = p }, neg) } end
                end
            elseif key == 'skill' then
                for _, p in ipairs(values) do
                    local sk = U.skill_name(p)
                    if not sk then return nil, 'skill ' .. p .. ' is not one the list knows' end
                    alts[#alts + 1] = { L.cond('action_skill', { skill = sk }, neg) }
                end
            elseif key == 'type' then
                for _, p in ipairs(values) do
                    local low = p:lower()
                    local sk = ({ ninjutsu = 'Ninjutsu', bardsong = 'Singing', summonerpact = 'Summoning Magic', bluemagic = 'Blue Magic', geomancy = 'Geomancy' })[low]
                    if low == 'weaponskill' then alts[#alts + 1] = { L.cond('action_type', { type = 'ws' }, neg) }
                    elseif low == 'jobability' or low == 'waltz' or low == 'step' or low == 'flourish' or low == 'samba' or low == 'jig' then alts[#alts + 1] = { L.cond('action_type', { type = 'ja' }, neg) }
                    elseif low == 'item' then alts[#alts + 1] = { L.cond('action_type', { type = 'item' }, neg) }
                    elseif sk then alts[#alts + 1] = { L.cond('action_skill', { skill = sk }, neg) }
                    else return nil, 'type ' .. p .. ' needs the spell list (not converted)' end
                end
            elseif key == 'status' then
                for _, p in ipairs(values) do
                    local w = STATUS_WORD[p:lower()]
                    if not w then return nil, 'status ' .. p .. ' is not idle, engaged or resting' end
                    alts[#alts + 1] = { L.cond('status', { status = w }, neg) }
                end
            elseif key == 'buffactive' then
                for _, p in ipairs(values) do
                    local eff = U.effect_id(p)
                    if not eff then return nil, 'effect ' .. p .. ' is not one the list can read' end
                    alts[#alts + 1] = { L.cond('has_status', { effect = eff }, neg) }
                end
            elseif key == 'mpplt' or key == 'mppgt' or key == 'hpplt' or key == 'hppgt' or key == 'tpgt' or key == 'tplt' or key == 'mpplte' or key == 'mppgte' then
                local n = tonumber(values[1])
                if not n then return nil, key .. ' needs a number' end
                local id = ({ mpplt = 'mp_below', mppgt = 'mp_above', hpplt = 'hp_below', hppgt = 'hp_above', tpgt = 'tp_at_least', tplt = 'tp_below', mpplte = 'mp_below', mppgte = 'mp_above' })[key]
                if key == 'tpgt' then n = n + 1 end
                alts[#alts + 1] = { L.cond(id, { n = n }, neg) }
            elseif key == 'area' then
                for _, p in ipairs(values) do
                    local low = p:lower():gsub('%*', '')
                    local town = false
                    for _, t in ipairs(U.TOWNS) do if t:lower() == low then town = true end end
                    if low == 'town' or low == 'city' then town = true end
                    if not town then return nil, 'area ' .. p .. ' is not a town' end
                    alts[#alts + 1] = { L.cond(neg and 'not_in_town' or 'in_town') }
                end
            elseif key == 'element' then
                for _, p in ipairs(values) do alts[#alts + 1] = { L.cond('action_element', { element = p }, neg) } end
            elseif key == 'advanced' then
                local var, op, val = v:match('"%$([%w_]+)"%s*(!?=)%s*"([^"]*)"')
                if not var then return nil, 'an advanced test I do not read: ' .. v end
                local kind = (vars[var:lower()] and vars[var:lower()].name) or var
                alts[#alts + 1] = { L.cond('mode_is', { mode = kind, value = val }, op == '!=') }
                res.modes[kind] = res.modes[kind] or { (vars[var:lower()] and vars[var:lower()].value) or val }
                local have = false
                for _, o in ipairs(res.modes[kind]) do if o:lower() == val:lower() then have = true end end
                if not have then res.modes[kind][#res.modes[kind] + 1] = val end
            elseif key == 'equipmpp' or key == 'sub' or key == 'job' or key == 'subjob' or key == 'day' or key == 'weather' or key == 'time' or key == 'targettype' or key == 'pet' then
                return nil, 'a test on ' .. key .. ' (not converted)'
            elseif key ~= 'mode' then   -- 'mode' is the combiner, not a condition
                return nil, 'an attribute I do not know: ' .. k
            end
            if #alts > 0 then add_group(alts) end
        end
        if #groups == 0 then return { {} } end
        local result
        if combine_or then
            result = {}
            for _, g in ipairs(groups) do for _, a in ipairs(g) do result[#result + 1] = a end end
        else
            result = { {} }
            for _, g in ipairs(groups) do
                local nxt = {}
                for _, base in ipairs(result) do
                    for _, a in ipairs(g) do
                        local c = {}
                        for _, x in ipairs(base) do c[#c + 1] = x end
                        for _, x in ipairs(a) do c[#c + 1] = x end
                        nxt[#nxt + 1] = c
                        if #nxt > 12 then return nil, 'too many OR branches' end
                    end
                end
                result = nxt
            end
        end
        return result
    end

    local PHASE = { precast = 'precast', midcast = 'midcast', aftercast = 'aftercast', idle = 'idle', engaged = 'engaged', resting = 'resting', rest = 'resting' }
    local function emit_equip(el, alts)
        local setname = el.attrs.set
        local when = (el.attrs.when or ''):lower()
        local whens = {}
        for w in when:gmatch('[^|,&%s]+') do whens[#whens + 1] = w end
        if #whens == 0 then return end
        local status_when = false
        for _, w in ipairs(whens) do if w == 'idle' or w == 'engaged' or w == 'resting' or w == 'rest' then status_when = true end end
        -- inline set: slot children inside the <equip>
        local names = {}
        if setname and setname ~= '' then
            local _, var = setname:match('^(.-)%$([%w_]+)(.*)$')
            if var then
                local vr = vars[var:lower()]
                local kind = vr and vr.name
                local opts = kind and res.modes[kind]
                if not opts then
                    unconv('equip set="' .. setname .. '"', 'its variable is never cycled, so no mode was found')
                    return
                end
                for _, o in ipairs(opts) do
                    local nm = setname:gsub('%$' .. var, o)
                    if setkey[nm] then names[#names + 1] = { set = setkey[nm], cond = L.cond('mode_is', { mode = kind, value = o }) } end
                end
            else
                if setkey[setname] then names[1] = { set = setkey[setname] }
                else unconv('equip set="' .. setname .. '"', 'there is no set with that name in this file') return end
            end
        else
            local set, any = {}, false
            for _, c in ipairs(el.children) do
                if SLOT_TAGS[c.name] then
                    local it = mods.tree.item(X.text(c))
                    local sl = S.slot_name(c.name)
                    if it and sl then set[sl] = it any = true end
                end
            end
            if not any then return end
            inline_n = inline_n + 1
            local nm = 'inline' .. inline_n
            res.sets[nm] = set
            res.order[#res.order + 1] = nm
            names[1] = { set = nm }
        end
        for _, w in ipairs(whens) do
            local ph = PHASE[w]
            if ph == 'aftercast' and status_when then ph = nil end
            if ph then
                local group = (ph == 'precast' or ph == 'midcast' or ph == 'aftercast') and ph or 'base'
                for _, alt in ipairs(alts) do
                    for _, n in ipairs(names) do
                        local conds = { L.cond('phase', { phase = ph }) }
                        for _, c in ipairs(alt) do
                            -- "status = engaged" inside an engaged equip says nothing new
                            if not (c.cond == 'status' and not c.neg and c.args.status == ph) then conds[#conds + 1] = c end
                        end
                        if n.cond then conds[#conds + 1] = n.cond end
                        local sp = Cv.spec(group, conds, n.set, n.set)
                        sp.src = 'rule'
                        specs[#specs + 1] = sp
                    end
                end
            elseif w ~= 'aftercast' then
                unconv('equip when="' .. w .. '"', 'that moment is not one the list has')
            end
        end
    end

    local walk
    walk = function(children, outer)
        -- outer = list of alternatives (each a list of conds) that apply to everything in this block
        local chain = nil           -- the branches of the if / elseif / else being read
        local function branch_alts(alts)
            local out = {}
            for _, o in ipairs(outer) do
                for _, a in ipairs(alts) do
                    local c = {}
                    for _, x in ipairs(o) do c[#c + 1] = x end
                    for _, x in ipairs(a) do c[#c + 1] = x end
                    out[#out + 1] = c
                end
            end
            return out
        end
        for _, el in ipairs(children) do
            local nm = el.name
            if nm == 'if' or nm == 'elseif' or nm == 'else' then
                if nm == 'if' then chain = { prev = {} } end
                chain = chain or { prev = {} }
                local alts, why2
                if nm == 'else' then alts = { {} } else alts, why2 = atoms_of(el) end
                if not alts then
                    local desc = {}
                    for k, v in pairs(el.attrs) do desc[#desc + 1] = k .. '="' .. v .. '"' end
                    table.sort(desc)
                    unconv('<' .. nm .. (#desc > 0 and (' ' .. table.concat(desc, ' ')) or '') .. '>', why2)
                    chain.prev[#chain.prev + 1] = false
                else
                    -- the earlier branches of this chain must not have matched: single-atom branches negate exactly
                    local extra = {}
                    local approx = false
                    for _, p in ipairs(chain.prev) do
                        if p == false then approx = true
                        elseif #p == 1 and #p[1] == 1 then
                            local c = p[1][1]
                            extra[#extra + 1] = L.cond(c.cond, c.args, not c.neg)
                        else approx = true end
                    end
                    local full = {}
                    for _, a in ipairs(alts) do
                        local c = {}
                        for _, x in ipairs(a) do c[#c + 1] = x end
                        for _, x in ipairs(extra) do c[#c + 1] = x end
                        full[#full + 1] = c
                    end
                    if approx and nm ~= 'if' then
                        res.warnings[#res.warnings + 1] = 'an ' .. nm .. ' after a branch with several tests is read as its own branch (the earlier test is not excluded)'
                    end
                    chain.prev[#chain.prev + 1] = alts
                    walk(el.children, branch_alts(full))
                end
            elseif nm == 'equip' or nm == 'action' then
                chain = nil
                local typ = (el.attrs.type or 'equip'):lower()
                if nm == 'equip' or typ == 'equip' then emit_equip(el, outer) end
            else
                chain = nil
            end
        end
    end
    for _, rules in ipairs(X.kids(root, 'rules')) do walk(rules.children, { {} }) end
    res.lines = Cv.finish(specs, res.job)
    res.converted_from[#res.converted_from + 1] = { fn = 'rules', lines = #res.lines }
    return res
end

return A
