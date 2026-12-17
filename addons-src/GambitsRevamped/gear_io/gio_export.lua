--[[
gio_export.lua: writes a character's sets and Gear Gambit lines as files other tools read.
  gearswap(char, job, data)       a Windower GearSwap Lua: get_sets with every set, precast / midcast / aftercast / status_change / buff_change /
                                  self_command generated from the lines (plain if chains), modes as //gs c handlers, and a lossless GAMBITS-GEAR block
                                  in a comment so Gambits can read the file back exactly.
  luashitacast(char, job, data)   a LuAshitacast profile: profile.Sets, HandleDefault / HandlePrecast / HandleMidcast / HandleAbility /
                                  HandleWeaponskill / HandleItem / HandlePreshot / HandleMidshot, HandleCommand for the modes.
  plain(char, job, data)          sets.X = { ... } only (reads back as a Lua table)
  json / csv                      the sets as data
data = { sets = { name = set }, list = { lines = {...}, mode_options = {...} }, modes = { name = value } } (the gr_gear_sets.lua data table)
Nothing is written here; the facade writes under <config>/gearswap/export/ only.
]]

local E = {}
local mods
function E.init(m) mods = m end

local LUA_KEYWORDS = { ['and'] = 1, ['break'] = 1, ['do'] = 1, ['else'] = 1, ['elseif'] = 1, ['end'] = 1, ['false'] = 1, ['for'] = 1, ['function'] = 1, ['if'] = 1,
    ['in'] = 1, ['local'] = 1, ['nil'] = 1, ['not'] = 1, ['or'] = 1, ['repeat'] = 1, ['return'] = 1, ['then'] = 1, ['true'] = 1, ['until'] = 1, ['while'] = 1 }

local function q(s) return (string.format('%q', tostring(s)):gsub('\\\n', '\\n')) end
local function sq(s) return "'" .. (tostring(s):gsub('\\', '\\\\'):gsub("'", "\\'")) .. "'" end
local function ident(s) return s:match('^[%a_][%w_]*$') ~= nil and not LUA_KEYWORDS[s] end

local function split_name(name)
    local out = {}
    for piece in (name .. '.'):gmatch('(.-)%.') do out[#out + 1] = piece end
    return out
end

local function accessor(root, name)
    local out = root
    for _, seg in ipairs(split_name(name)) do
        if ident(seg) then out = out .. '.' .. seg else out = out .. '[' .. q(seg) .. ']' end
    end
    return out
end

-- one item as GearSwap writes it
local GS_SLOT = { ear1 = 'left_ear', ear2 = 'right_ear', ring1 = 'left_ring', ring2 = 'right_ring' }
local LAC_SLOT = { main = 'Main', sub = 'Sub', range = 'Range', ammo = 'Ammo', head = 'Head', neck = 'Neck', ear1 = 'Ear1', ear2 = 'Ear2', body = 'Body',
    hands = 'Hands', ring1 = 'Ring1', ring2 = 'Ring2', back = 'Back', waist = 'Waist', legs = 'Legs', feet = 'Feet' }

local function gs_item(it)
    if it.empty then return 'empty' end
    if not it.augments and not it.bag then return q(it.name) end
    local parts = { 'name=' .. q(it.name) }
    if it.bag then parts[#parts + 1] = 'bag=' .. q(it.bag) end
    if it.augments then
        local a = {}
        for _, x in ipairs(it.augments) do a[#a + 1] = sq(x) end
        parts[#parts + 1] = 'augments={' .. table.concat(a, ',') .. '}'
    end
    return '{ ' .. table.concat(parts, ', ') .. ' }'
end

local function lac_item(it)
    if it.empty then return "'remove'" end
    if not it.augments and not it.bag then return sq(it.name) end
    local parts = { 'Name = ' .. sq(it.name) }
    if it.augments then
        local a = {}
        for _, x in ipairs(it.augments) do a[#a + 1] = sq(x) end
        parts[#parts + 1] = 'Augment = { ' .. table.concat(a, ', ') .. ' }'
    end
    return '{ ' .. table.concat(parts, ', ') .. ' }'
end

local function ordered_names(sets)
    local names = {}
    for n in pairs(sets or {}) do names[#names + 1] = n end
    table.sort(names, function(a, b)
        local da, db = select(2, a:gsub('%.', '')), select(2, b:gsub('%.', ''))
        if da ~= db then return da < db end
        return a:lower() < b:lower()
    end)
    return names
end

local function set_exists(data, name)
    return mods.sets.resolve(data, name) ~= nil
end

-- every set name a wear_set action wears: "A+B" -> { 'A', 'B' }
local function parts_of(setname)
    local out = {}
    for p in tostring(setname):gmatch('[^+]+') do out[#out + 1] = (p:gsub('^%s+', ''):gsub('%s+$', '')) end
    return out
end

local function json_block(char, job, data)
    local S, J = mods.sets, mods.json
    local sets = {}
    for name, set in pairs(data.sets or {}) do sets[name] = S.plain(set) end
    local list = data.list or {}
    local doc = { version = 1, char = char, job = job, sets = sets, lines = list.lines or {}, modes = list.mode_options or {}, values = data.modes or {} }
    local text = J.encode(doc)
    return text
end

local function header(char, job, data, what)
    local body = json_block(char, job, data)
    local eq = '=='
    while body:find(']' .. eq .. ']', 1, true) do eq = eq .. '=' end
    local out = {}
    out[#out + 1] = '-- GAMBITS-GEAR v1 (Gambits Revamped export: keep the block below to read this file back into Gambits without loss)'
    out[#out + 1] = '--[' .. eq .. '[GAMBITS-GEAR-DATA'
    out[#out + 1] = (body:gsub('\n$', ''))
    out[#out + 1] = ']' .. eq .. ']'
    out[#out + 1] = '-- ' .. what .. ' for ' .. tostring(char) .. ' ' .. tostring(job)
    out[#out + 1] = '-- Written by Gambits Revamped. Gear Gambit lines became plain if chains below; edit freely, the block above is only for reading it back.'
    out[#out + 1] = ''
    return out
end

local function mode_tables(data)
    local list = data.list or {}
    local opts = list.mode_options or {}
    local names = {}
    for k in pairs(opts) do names[#names + 1] = k end
    for k in pairs(data.modes or {}) do
        local have = false
        for _, n in ipairs(names) do if n == k then have = true end end
        if not have then names[#names + 1] = k end
    end
    table.sort(names)
    return names, opts
end

-- ================================================================ GearSwap
local TOWN_LIST = function()
    local out = {}
    for _, t in ipairs(mods.util.TOWNS) do out[#out + 1] = q(t) end
    return table.concat(out, ', ')
end

-- the Lua expression for one condition. spell = true when `spell` exists in the function being written
local function gs_cond(c, spell)
    local a = c.args or {}
    local id = c.cond
    local expr
    local function need_spell(e) if spell then return e end return 'false' end
    if id == 'always' then expr = 'true'
    elseif id == 'phase' then
        local p = a.phase
        if p == 'idle' then expr = "gb_status == 'idle'" elseif p == 'engaged' then expr = "gb_status == 'engaged'" elseif p == 'resting' then expr = "gb_status == 'resting'"
        else expr = 'true' end
    elseif id == 'during_action' then expr = need_spell('true')
    elseif id == 'status' then expr = 'gb_status == ' .. q(tostring(a.status))
    elseif id == 'in_town' then expr = 'gb_towns:contains(world.area)'
    elseif id == 'not_in_town' then expr = 'not gb_towns:contains(world.area)'
    elseif id == 'hp_below' then expr = 'player.hpp < ' .. tostring(a.n)
    elseif id == 'hp_above' then expr = 'player.hpp > ' .. tostring(a.n)
    elseif id == 'mp_below' then expr = 'player.mpp < ' .. tostring(a.n)
    elseif id == 'mp_above' then expr = 'player.mpp > ' .. tostring(a.n)
    elseif id == 'tp_at_least' then expr = 'player.tp >= ' .. tostring(a.n)
    elseif id == 'tp_below' then expr = 'player.tp < ' .. tostring(a.n)
    elseif id == 'has_status' or id == 'missing_status' then
        local nm = mods.util.BUFFS[tostring(a.effect or ''):upper()] or tostring(a.effect)
        expr = (id == 'missing_status' and 'not ' or '') .. 'buffactive[' .. q(nm) .. ']'
    elseif id == 'action_type' then
        local t = a.type
        if t == 'spell' then expr = need_spell("spell.action_type == 'Magic'")
        elseif t == 'ws' then expr = need_spell("spell.type == 'WeaponSkill'")
        elseif t == 'ja' then expr = need_spell("spell.action_type == 'Ability' and spell.type ~= 'WeaponSkill'")
        elseif t == 'item' then expr = need_spell("spell.action_type == 'Item'")
        elseif t == 'ranged' then expr = need_spell("spell.action_type == 'Ranged Attack'")
        else expr = 'false' end
    elseif id == 'action_name' then
        local n = tostring(a.name or '')
        if a.contains then expr = need_spell('spell.english:find(' .. q(n) .. ', 1, true) ~= nil')
        elseif a.prefix then expr = need_spell('spell.english:sub(1, ' .. #n .. ') == ' .. q(n))
        else expr = need_spell('spell.english == ' .. q(n)) end
    elseif id == 'action_skill' then expr = need_spell('spell.skill == ' .. q(tostring(a.skill)))
    elseif id == 'action_element' then expr = need_spell('spell.element == ' .. q(tostring(a.element)))
    elseif id == 'mode_is' then expr = 'gb_modes[' .. q(tostring(a.mode)) .. '] == ' .. q(tostring(a.value))
    else expr = 'false' end
    if c.neg then expr = 'not (' .. expr .. ')' end
    return expr
end

local function gs_wear(act, data, pad)
    local lines = {}
    local A = act or {}
    if A.type == 'wear_set' then
        local parts = parts_of(A.set)
        local ok = true
        for _, p in ipairs(parts) do if not set_exists(data, p) then ok = false end end
        if not ok then return { pad .. '-- skipped: the set "' .. tostring(A.set) .. '" does not exist' } end
        if #parts == 1 then lines[#lines + 1] = pad .. 'equip(' .. accessor('sets', parts[1]) .. ')'
        else
            local acc = {}
            for _, p in ipairs(parts) do acc[#acc + 1] = accessor('sets', p) end
            lines[#lines + 1] = pad .. 'equip(set_combine(' .. table.concat(acc, ', ') .. '))'
        end
    elseif A.type == 'wear_item' then
        local slot = mods.sets.slot_name(A.slot)
        local it = mods.sets.norm_item(A.item)
        if slot and it then lines[#lines + 1] = pad .. 'equip({ ' .. (GS_SLOT[slot] or slot) .. '=' .. gs_item(it) .. ' })' end
    elseif A.type == 'lock_slot' then
        local slot = mods.sets.slot_name(A.slot)
        if slot then lines[#lines + 1] = pad .. 'disable(' .. q(GS_SLOT[slot] or slot) .. ')' end
    elseif A.type == 'unlock_slot' then
        local slot = mods.sets.slot_name(A.slot)
        if slot then lines[#lines + 1] = pad .. 'enable(' .. q(GS_SLOT[slot] or slot) .. ')' end
    end
    return lines
end

local function line_phase(line)
    for _, c in ipairs(line.when or {}) do
        if c.cond == 'phase' and not c.neg then
            local p = c.args and c.args.phase
            if p == 'precast' or p == 'midcast' or p == 'aftercast' then return p end
        end
    end
    return 'base'
end

local function gs_function(out, name, params, lines, data, spell, pre, post)
    out[#out + 1] = 'function ' .. name .. '(' .. params .. ')'
    for _, l in ipairs(pre or {}) do out[#out + 1] = '    ' .. l end
    for _, line in ipairs(lines) do
        if line.on ~= false then
            local conds = {}
            for _, c in ipairs(line.when or {}) do
                local p = c.args and c.args.phase
                if not (c.cond == 'phase' and (p == 'precast' or p == 'midcast' or p == 'aftercast')) then conds[#conds + 1] = gs_cond(c, spell) end
            end
            local body = gs_wear(line.act, data, '        ')
            if #body > 0 then
                out[#out + 1] = '    -- ' .. mods.lists.line_text(line)
                out[#out + 1] = '    if ' .. (#conds > 0 and table.concat(conds, ' and ') or 'true') .. ' then'
                for _, b in ipairs(body) do out[#out + 1] = b end
                if line.stop then out[#out + 1] = '        return' end
                out[#out + 1] = '    end'
            end
        end
    end
    for _, l in ipairs(post or {}) do out[#out + 1] = '    ' .. l end
    out[#out + 1] = 'end'
    out[#out + 1] = ''
end

function E.gearswap(char, job, data)
    if type(data) ~= 'table' then return nil, 'no data' end
    local out = header(char, job, data, 'GearSwap file')
    local names = ordered_names(data.sets)
    -- the sets
    out[#out + 1] = 'function get_sets()'
    local made = {}
    for _, name in ipairs(names) do
        local segs = split_name(name)
        local path = ''
        for i = 1, #segs - 1 do
            path = path .. (i > 1 and '.' or '') .. segs[i]
            if not made[path] and not data.sets[path] then
                out[#out + 1] = '    ' .. accessor('sets', path) .. ' = ' .. accessor('sets', path) .. ' or {}'
                made[path] = true
            end
        end
        made[name] = true
        local set = data.sets[name]
        local parts = {}
        for _, slot in ipairs(mods.sets.SLOTS) do
            local it = set[slot]
            if it then parts[#parts + 1] = (GS_SLOT[slot] or slot) .. '=' .. gs_item(it) end
        end
        out[#out + 1] = '    ' .. accessor('sets', name) .. ' = {'
        for _, p in ipairs(parts) do out[#out + 1] = '        ' .. p .. ',' end
        out[#out + 1] = '    }'
    end
    out[#out + 1] = 'end'
    out[#out + 1] = ''

    -- the logic
    local list = data.list or { lines = {} }
    local groups = { base = {}, precast = {}, midcast = {}, aftercast = {} }
    for _, line in ipairs(list.lines or {}) do
        local g = line_phase(line)
        groups[g][#groups[g] + 1] = line
    end
    local mnames, mopts = mode_tables(data)
    out[#out + 1] = 'local gb_towns = S{' .. TOWN_LIST() .. '}'
    out[#out + 1] = 'local gb_modes = {'
    for _, k in ipairs(mnames) do
        local v = (data.modes and data.modes[k]) or (mopts[k] and mopts[k][1]) or 'Normal'
        out[#out + 1] = '    [' .. q(k) .. '] = ' .. q(v) .. ','
    end
    out[#out + 1] = '}'
    out[#out + 1] = 'local gb_options = {'
    for _, k in ipairs(mnames) do
        local o = {}
        for _, x in ipairs(mopts[k] or {}) do o[#o + 1] = q(x) end
        out[#out + 1] = '    [' .. q(k) .. '] = {' .. table.concat(o, ', ') .. '},'
    end
    out[#out + 1] = '}'
    out[#out + 1] = ''
    out[#out + 1] = '-- the idle / engaged / resting layer: what you wear when nothing is being cast'
    gs_function(out, 'gb_base', 'status', groups.base, data, false,
        { "local gb_status = string.lower(status or player.status or 'idle')" })
    local pre = { "local gb_status = string.lower(player.status or 'idle')" }
    gs_function(out, 'precast', 'spell', groups.precast, data, true, pre)
    gs_function(out, 'midcast', 'spell', groups.midcast, data, true, pre)
    -- aftercast: the base layer again, then any explicit aftercast lines
    gs_function(out, 'aftercast', 'spell', groups.aftercast, data, true, { pre[1], 'gb_base(player.status)' }, nil)
    out[#out + 1] = 'function status_change(new, old)'
    out[#out + 1] = '    gb_base(new)'
    out[#out + 1] = 'end'
    out[#out + 1] = ''
    out[#out + 1] = 'function buff_change(name, gain, details)'
    out[#out + 1] = '    gb_base(player.status)'
    out[#out + 1] = 'end'
    out[#out + 1] = ''
    out[#out + 1] = '-- //gs c mode <Name> <Value>      //gs c cycle <Name>'
    out[#out + 1] = 'function self_command(command)'
    out[#out + 1] = '    local words = {}'
    out[#out + 1] = "    for w in tostring(command):gmatch('%S+') do words[#words + 1] = w end"
    out[#out + 1] = "    if words[1] == 'mode' and words[2] and words[3] then"
    out[#out + 1] = '        gb_modes[words[2]] = words[3]'
    out[#out + 1] = "    elseif words[1] == 'cycle' and words[2] and gb_options[words[2]] then"
    out[#out + 1] = '        local opts, cur, nxt = gb_options[words[2]], gb_modes[words[2]], 1'
    out[#out + 1] = '        for i, o in ipairs(opts) do if o == cur then nxt = i % #opts + 1 end end'
    out[#out + 1] = '        gb_modes[words[2]] = opts[nxt]'
    out[#out + 1] = '    else'
    out[#out + 1] = '        return'
    out[#out + 1] = '    end'
    out[#out + 1] = "    add_to_chat(122, 'Mode ' .. tostring(words[2]) .. ' = ' .. tostring(gb_modes[words[2]]))"
    out[#out + 1] = '    gb_base(player.status)'
    out[#out + 1] = 'end'
    out[#out + 1] = ''
    return table.concat(out, '\n')
end

-- ================================================================ LuAshitacast
local function lac_cond(c, in_action)
    local a = c.args or {}
    local id = c.cond
    local expr
    local function act(e) if in_action then return e end return 'false' end
    if id == 'always' then expr = 'true'
    elseif id == 'phase' then
        local p = a.phase
        if p == 'idle' then expr = "player.Status == 'Idle'" elseif p == 'engaged' then expr = "player.Status == 'Engaged'" elseif p == 'resting' then expr = "player.Status == 'Resting'"
        else expr = 'true' end
    elseif id == 'during_action' then expr = act('true')
    elseif id == 'status' then expr = 'string.lower(player.Status) == ' .. q(tostring(a.status))
    elseif id == 'in_town' then expr = 'gb_towns[env.Area] == true'
    elseif id == 'not_in_town' then expr = 'gb_towns[env.Area] ~= true'
    elseif id == 'hp_below' then expr = 'player.HPP < ' .. tostring(a.n)
    elseif id == 'hp_above' then expr = 'player.HPP > ' .. tostring(a.n)
    elseif id == 'mp_below' then expr = 'player.MPP < ' .. tostring(a.n)
    elseif id == 'mp_above' then expr = 'player.MPP > ' .. tostring(a.n)
    elseif id == 'tp_at_least' then expr = 'player.TP >= ' .. tostring(a.n)
    elseif id == 'tp_below' then expr = 'player.TP < ' .. tostring(a.n)
    elseif id == 'has_status' or id == 'missing_status' then
        local nm = mods.util.BUFFS[tostring(a.effect or ''):upper()] or tostring(a.effect)
        expr = 'gData.GetBuffCount(' .. q(nm) .. ') ' .. (id == 'missing_status' and '== 0' or '> 0')
    elseif id == 'action_type' then expr = 'true'            -- the handler chosen already says what kind of action it is
    elseif id == 'action_name' then
        local n = tostring(a.name or '')
        if a.contains then expr = act('string.find(action.Name, ' .. q(n) .. ', 1, true) ~= nil')
        elseif a.prefix then expr = act('string.sub(action.Name, 1, ' .. #n .. ') == ' .. q(n))
        else expr = act('action.Name == ' .. q(n)) end
    elseif id == 'action_skill' then expr = act('action.Skill == ' .. q(tostring(a.skill)))
    elseif id == 'action_element' then expr = act('action.Element == ' .. q(tostring(a.element)))
    elseif id == 'mode_is' then expr = 'gb_modes[' .. q(tostring(a.mode)) .. '] == ' .. q(tostring(a.value))
    else expr = 'false' end
    if c.neg then expr = 'not (' .. expr .. ')' end
    return expr
end

local function lac_setref(name) return 'sets[' .. q(name) .. ']' end

local function lac_wear(act, data, pad)
    local A = act or {}
    if A.type == 'wear_set' then
        local parts = parts_of(A.set)
        for _, p in ipairs(parts) do if not set_exists(data, p) then return { pad .. '-- skipped: the set "' .. tostring(A.set) .. '" does not exist' } end end
        if #parts == 1 then return { pad .. 'gFunc.EquipSet(' .. lac_setref(parts[1]) .. ');' } end
        local acc = {}
        for _, p in ipairs(parts) do acc[#acc + 1] = lac_setref(p) end
        return { pad .. 'gFunc.EquipSet(gFunc.Combine(' .. table.concat(acc, ', ') .. '));' }
    elseif A.type == 'wear_item' then
        local slot = mods.sets.slot_name(A.slot)
        local it = mods.sets.norm_item(A.item)
        if slot and it and not it.empty then return { pad .. 'gFunc.Equip(' .. sq(LAC_SLOT[slot]) .. ', ' .. sq(it.name) .. ');' } end
        if slot and it then return { pad .. 'gFunc.Equip(' .. sq(LAC_SLOT[slot]) .. ", 'remove');" } end
    elseif A.type == 'lock_slot' then
        local slot = mods.sets.slot_name(A.slot)
        if slot then return { pad .. 'gFunc.Disable(' .. sq(LAC_SLOT[slot]) .. ');' } end
    elseif A.type == 'unlock_slot' then
        local slot = mods.sets.slot_name(A.slot)
        if slot then return { pad .. 'gFunc.Enable(' .. sq(LAC_SLOT[slot]) .. ');' } end
    end
    return {}
end

-- which handlers a line belongs to
local function lac_handlers(line)
    local phase, types = nil, {}
    for _, c in ipairs(line.when or {}) do
        if c.cond == 'phase' and not c.neg then
            local p = c.args and c.args.phase
            if p == 'precast' or p == 'midcast' or p == 'aftercast' then phase = p end
        elseif c.cond == 'action_type' and not c.neg then types[#types + 1] = c.args and c.args.type end
    end
    if not phase then return 'base', { 'HandleDefault' } end
    if phase == 'aftercast' then return 'aftercast', {} end
    local map = { spell = phase == 'precast' and 'HandlePrecast' or 'HandleMidcast', ja = 'HandleAbility', ws = 'HandleWeaponskill', item = 'HandleItem',
        ranged = phase == 'precast' and 'HandlePreshot' or 'HandleMidshot' }
    local hs = {}
    if #types > 0 then
        for _, t in ipairs(types) do if map[t] then hs[#hs + 1] = map[t] end end
    else
        if phase == 'precast' then hs = { 'HandlePrecast', 'HandleAbility', 'HandleWeaponskill', 'HandleItem', 'HandlePreshot' } else hs = { 'HandleMidcast', 'HandleMidshot' } end
    end
    return phase, hs
end

function E.luashitacast(char, job, data)
    if type(data) ~= 'table' then return nil, 'no data' end
    local out = header(char, job, data, 'LuAshitacast profile')
    out[#out + 1] = 'local profile = {};'
    out[#out + 1] = 'local sets = {'
    for _, name in ipairs(ordered_names(data.sets)) do
        local set = data.sets[name]
        out[#out + 1] = '    [' .. q(name) .. '] = {'
        for _, slot in ipairs(mods.sets.SLOTS) do
            local it = set[slot]
            if it then out[#out + 1] = '        ' .. LAC_SLOT[slot] .. ' = ' .. lac_item(it) .. ',' end
        end
        out[#out + 1] = '    },'
    end
    out[#out + 1] = '};'
    out[#out + 1] = 'profile.Sets = sets;'
    out[#out + 1] = 'profile.Packer = {};'
    out[#out + 1] = ''
    local mnames, mopts = mode_tables(data)
    out[#out + 1] = 'local gb_towns = {'
    for _, t in ipairs(mods.util.TOWNS) do out[#out + 1] = '    [' .. q(t) .. '] = true,' end
    out[#out + 1] = '};'
    out[#out + 1] = 'local gb_modes = {'
    for _, k in ipairs(mnames) do
        out[#out + 1] = '    [' .. q(k) .. '] = ' .. q((data.modes and data.modes[k]) or (mopts[k] and mopts[k][1]) or 'Normal') .. ','
    end
    out[#out + 1] = '};'
    out[#out + 1] = 'local gb_options = {'
    for _, k in ipairs(mnames) do
        local o = {}
        for _, x in ipairs(mopts[k] or {}) do o[#o + 1] = q(x) end
        out[#out + 1] = '    [' .. q(k) .. '] = { ' .. table.concat(o, ', ') .. ' },'
    end
    out[#out + 1] = '};'
    out[#out + 1] = ''
    out[#out + 1] = 'profile.OnLoad = function()'
    out[#out + 1] = 'end'
    out[#out + 1] = 'profile.OnUnload = function()'
    out[#out + 1] = 'end'
    out[#out + 1] = '-- /lac fwd mode <Name> <Value>     /lac fwd cycle <Name>'
    out[#out + 1] = 'profile.HandleCommand = function(args)'
    out[#out + 1] = "    if (args[1] == 'mode' and args[2] and args[3]) then"
    out[#out + 1] = '        gb_modes[args[2]] = args[3];'
    out[#out + 1] = "    elseif (args[1] == 'cycle' and args[2] and gb_options[args[2]]) then"
    out[#out + 1] = '        local opts, nxt = gb_options[args[2]], 1;'
    out[#out + 1] = '        for i, o in ipairs(opts) do if (o == gb_modes[args[2]]) then nxt = i % #opts + 1; end end'
    out[#out + 1] = '        gb_modes[args[2]] = opts[nxt];'
    out[#out + 1] = '    end'
    out[#out + 1] = 'end'
    out[#out + 1] = ''
    -- the handlers
    local per = { HandleDefault = {}, HandlePrecast = {}, HandleMidcast = {}, HandleAbility = {}, HandleWeaponskill = {}, HandleItem = {}, HandlePreshot = {}, HandleMidshot = {} }
    local skipped_after = 0
    for _, line in ipairs((data.list or {}).lines or {}) do
        local g, hs = lac_handlers(line)
        if g == 'aftercast' then skipped_after = skipped_after + 1 end
        for _, h in ipairs(hs) do per[h][#per[h] + 1] = line end
    end
    local order = { 'HandleDefault', 'HandlePrecast', 'HandleMidcast', 'HandleAbility', 'HandleWeaponskill', 'HandleItem', 'HandlePreshot', 'HandleMidshot' }
    for _, h in ipairs(order) do
        local lines = per[h]
        if h == 'HandleDefault' or #lines > 0 then
            local in_action = h ~= 'HandleDefault'
            out[#out + 1] = 'profile.' .. h .. ' = function()'
            out[#out + 1] = '    local player = gData.GetPlayer();'
            out[#out + 1] = '    local env = gData.GetEnvironment();'
            if in_action then out[#out + 1] = '    local action = gData.GetAction();' end
            for _, line in ipairs(lines) do
                if line.on ~= false then
                    local conds = {}
                    for _, c in ipairs(line.when or {}) do
                        local p = c.args and c.args.phase
                        if not (c.cond == 'phase' and (p == 'precast' or p == 'midcast' or p == 'aftercast')) and not (c.cond == 'action_type' and not c.neg) then
                            conds[#conds + 1] = lac_cond(c, in_action)
                        end
                    end
                    local body = lac_wear(line.act, data, '        ')
                    if #body > 0 then
                        out[#out + 1] = '    -- ' .. mods.lists.line_text(line)
                        out[#out + 1] = '    if (' .. (#conds > 0 and table.concat(conds, ' and ') or 'true') .. ') then'
                        for _, b in ipairs(body) do out[#out + 1] = b end
                        if line.stop then out[#out + 1] = '        return;' end
                        out[#out + 1] = '    end'
                    end
                end
            end
            out[#out + 1] = 'end'
            out[#out + 1] = ''
        end
    end
    if skipped_after > 0 then out[#out + 1] = '-- ' .. skipped_after .. ' aftercast line(s) are not written: LuAshitacast runs HandleDefault again after every action.' end
    out[#out + 1] = 'return profile;'
    out[#out + 1] = ''
    return table.concat(out, '\n')
end

-- ================================================================ plain
function E.plain(char, job, data)
    if type(data) ~= 'table' then return nil, 'no data' end
    local out = { '-- Gear sets of ' .. tostring(char) .. ' ' .. tostring(job) .. ' (Gambits Revamped export). Reads back into Gambits as a Lua set table.', '' }
    for _, name in ipairs(ordered_names(data.sets)) do
        local set = data.sets[name]
        local segs = split_name(name)
        local path = ''
        for i = 1, #segs - 1 do
            path = path .. (i > 1 and '.' or '') .. segs[i]
            if not data.sets[path] then
                -- an empty namespace the sets below hang from
                local seen = false
                for _, o in ipairs(out) do if o == accessor('sets', path) .. ' = ' .. accessor('sets', path) .. ' or {}' then seen = true end end
                if not seen then out[#out + 1] = accessor('sets', path) .. ' = ' .. accessor('sets', path) .. ' or {}' end
            end
        end
        out[#out + 1] = accessor('sets', name) .. ' = {'
        for _, slot in ipairs(mods.sets.SLOTS) do
            local it = set[slot]
            if it then out[#out + 1] = '    ' .. (GS_SLOT[slot] or slot) .. '=' .. gs_item(it) .. ',' end
        end
        out[#out + 1] = '}'
        out[#out + 1] = ''
    end
    return table.concat(out, '\n')
end

function E.json(char, job, data)
    if type(data) ~= 'table' then return nil, 'no data' end
    return json_block(char, job, data)
end

function E.csv(char, job, data)
    if type(data) ~= 'table' then return nil, 'no data' end
    local function cell(v)
        v = tostring(v or '')
        if v:find('[,"\n]') then v = '"' .. v:gsub('"', '""') .. '"' end
        return v
    end
    local head = { 'set' }
    for _, slot in ipairs(mods.sets.SLOTS) do head[#head + 1] = slot end
    local rows = { table.concat(head, ',') }
    for _, name in ipairs(ordered_names(data.sets)) do
        local row = { cell(name) }
        for _, slot in ipairs(mods.sets.SLOTS) do
            local it = data.sets[name][slot]
            row[#row + 1] = it and cell(it.empty and 'empty' or it.name) or ''
        end
        rows[#rows + 1] = table.concat(row, ',')
    end
    return table.concat(rows, '\n') .. '\n'
end

return E
