--[[
xk_profiles.lua: the per mate profile of xikit: the closed lists of the dropdowns, the validator, the command lines each choice becomes,
the text form (`field=value;field=value`) and the saved profile store that keeps blocks it does not know.

A profile is a small table per mate. nil for a field means "the default behavior of the Squads underneath" (the dev team's own).

  F.FIELDS            the dropdown fields in window order: { id, label, values, labels, default, via = 'native' | 'profile', needs = 'hooks' | nil, tip }
  F.validate(profile)           -> clean, problems     refuses values outside the closed lists, keeps unknown fields (a newer schema)
  F.encode(profile)             -> 'role=healer;healat=60'   sorted, no unknown value escapes the list charset
  F.decode(text)                -> profile
  F.commands(slot, field, value, current) -> { '!squad ...', ... } the lines one dropdown change sends (never empty for a valid choice)
  F.does_from_mask(mask) / F.mask_of(does)    the Does presets against the switch mask (bit 1 melee, 2 ranged, 4 ja, 8 magic)
  F.store_new(fs, path)         the saved profile store: save(name, squad) / load(name) / list(); unknown top level blocks and unknown
                                fields of a saved profile survive a load and a save
]]

local F = { VERSION = 1, SCHEMA = 1 }

local function list(...) return { ... } end

-- the Does presets: which of melee (1) ranged (2) ja (4) magic (8) are on
F.DOES_MASK = { everything = 15, no_melee = 14, no_spells = 7, support = 12, nothing = 0 }
F.DOES_ORDER = { 'everything', 'no_melee', 'no_spells', 'support', 'nothing' }
F.DOES_LABEL = { everything = 'Everything', no_melee = 'No melee', no_spells = 'No spells', support = 'Support only', nothing = 'Nothing', custom = 'Custom' }

function F.does_from_mask(mask)
    mask = tonumber(mask)
    if mask == nil then return 'everything' end
    for id, m in pairs(F.DOES_MASK) do if m == mask then return id end end
    return 'custom'
end

function F.mask_of(does) return F.DOES_MASK[does] end

local function sw(slot, what, state) return string.format('!squad sw %d %s %s', slot, what, state) end

-- The fields. via = 'native': the Squads underneath already has the command. via = 'profile': `!squad profile <slot> <field> <value>`
-- (hook level 2 and the profile layer; without them the dropdown is shown but disabled, with the reason in its tip).
-- family = the row family of the server that gives the field its effect: the window enables the control only when the server lists that family
-- (the `fam` panel line). radio = a two state field the window draws as a pair of On / Off radio buttons (Buffs: Only when asked is still a
-- valid stored value; the window then shows it as a note).
F.FIELDS = {
    { id = 'role', label = 'Role', via = 'native', default = 'auto', note = true,
      values = list('auto', 'tank', 'damage', 'healer', 'support'),
      labels = { auto = 'Auto', tank = 'Tank', damage = 'Damage dealer', healer = 'Healer', support = 'Support' } },
    { id = 'mode', label = 'Mode', via = 'native', default = 'balanced', note = true,
      values = list('aggressive', 'balanced', 'conserve'),
      labels = { aggressive = 'Aggressive', balanced = 'Balanced', conserve = 'Conserve' } },
    { id = 'healat', label = 'Heal at', via = 'profile', family = 'heal', default = 'auto',
      values = list('auto', '40', '50', '60', '70', '80'),
      labels = { auto = 'Default', ['40'] = '40% HP', ['50'] = '50% HP', ['60'] = '60% HP', ['70'] = '70% HP', ['80'] = '80% HP' } },
    { id = 'buffs', label = 'Buffs', via = 'profile', family = 'buffs', default = 'on', radio = true,
      values = list('on', 'off', 'ask'), labels = { on = 'On', off = 'Off', ask = 'Only when asked' } },
    { id = 'engage', label = 'Engage', via = 'native', family = 'engage', default = 'normal',
      values = list('first', 'normal', 'tank', 'mine'),
      labels = { first = 'With me', normal = 'After my first swing', tank = 'After the tank', mine = 'Only my target' } },
    { id = 'range', label = 'Range', via = 'native', default = 'auto', note = true,
      values = list('auto', 'melee', 'mid', 'far'), labels = { auto = 'Auto', melee = 'Melee', mid = 'Mid', far = 'Far' } },
    { id = 'does', label = 'Does', via = 'native', default = 'everything',
      values = F.DOES_ORDER, labels = F.DOES_LABEL },
    { id = 'delay', label = 'Wait before a fight', via = 'native', default = '0', note = true,
      values = list('0', '1', '2', '3', '4', '5', '6', '8', '10'),
      labels = { ['0'] = 'No wait', ['1'] = '1 second', ['2'] = '2 seconds', ['3'] = '3 seconds', ['4'] = '4 seconds', ['5'] = '5 seconds', ['6'] = '6 seconds', ['8'] = '8 seconds', ['10'] = '10 seconds' } },
    { id = 'ws', label = 'Weapon skill at', via = 'native', default = 'chain',
      values = list('chain', '1000', '1500', '2000', '2500', '3000'),
      labels = { chain = 'Chain', ['1000'] = 'At TP 1000', ['1500'] = 'At TP 1500', ['2000'] = 'At TP 2000', ['2500'] = 'At TP 2500', ['3000'] = 'At TP 3000' } },
    { id = 'speech', label = 'Speech', via = 'profile', family = 'speech', default = 'on', radio = true,
      values = list('on', 'off'), labels = { on = 'On', off = 'Off' } },
    { id = 'gear', label = 'Gear', via = 'profile', family = 'gear', default = 'auto',
      values = list('auto', 'off', 'keep', 'sets'), labels = { auto = 'Auto', off = 'Off', keep = 'Keep gifts', sets = 'My sets' } },
    { id = 'flank', label = 'Thief positioning', via = 'profile', family = 'thief', default = 'off', radio = true, jobs = { THF = true },
      values = list('on', 'off'), labels = { on = 'On', off = 'Off' } },
    { id = 'job', label = 'Main job', via = 'native', default = nil, free = true,
      values = list('WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG', 'SAM', 'NIN', 'DRG', 'SMN', 'BLU', 'COR', 'PUP', 'DNC', 'SCH', 'GEO', 'RUN') },
    { id = 'sub', label = 'Support job', via = 'native', default = nil, free = true,
      values = list('none', 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG', 'SAM', 'NIN', 'DRG', 'SMN', 'BLU', 'COR', 'PUP', 'DNC', 'SCH', 'GEO', 'RUN') },
}
-- Gear: My sets. The five moments a mate can wear one of her saved sets for, in the order the window draws them, and the label of each. A pick is a
-- set NAME (or nothing); the choice is not a profile field because the name is free text, so it travels in its own command (F.wear_command).
F.WEAR_STATES = list('engaged', 'casting', 'idle', 'ws', 'resting')
F.WEAR_LABELS = { engaged = 'Engaged', casting = 'Casting', idle = 'Idle', ws = 'Weapon skill', resting = 'Resting' }
F.WEAR_SLOTS = { 4, 15 } -- the armor and accessory slots a swap changes while she is out; weapons, ammo and the look wait for the next call

F.BY_ID = {}
for _, f in ipairs(F.FIELDS) do
    F.BY_ID[f.id] = f
    f.set = {}
    for _, v in ipairs(f.values) do f.set[v] = true end
end

-- the label of a value (the id itself when the field has no label)
function F.label(field, value)
    local f = F.BY_ID[field]
    if not f then return tostring(value) end
    return f.labels and f.labels[value] or tostring(value)
end

-- clean copy: known fields with a value in their list, unknown fields kept as they are; problems = list of text
function F.validate(p)
    local clean, problems = {}, {}
    if type(p) ~= 'table' then return clean, { 'a profile is a table' } end
    for k, v in pairs(p) do
        local f = F.BY_ID[k]
        if f then
            -- nil = unset: the default
            if v ~= nil and f.set[tostring(v)] then
                clean[k] = tostring(v)
            elseif v ~= nil then
                problems[#problems + 1] = string.format('%s: "%s" is not one of the choices', k, tostring(v))
            end
        elseif k == 'v' then
            clean.v = tonumber(v) or F.SCHEMA
        else
            clean[k] = v -- a newer field: kept, never judged
        end
    end
    clean.v = clean.v or F.SCHEMA
    return clean, problems
end

local function safe(v) return tostring(v):gsub('[;=|%c]', '_') end

function F.encode(p)
    local keys = {}
    for k in pairs(p or {}) do if k ~= 'v' and type(p[k]) ~= 'table' then keys[#keys + 1] = k end end
    table.sort(keys)
    local parts = {}
    for _, k in ipairs(keys) do parts[#parts + 1] = safe(k) .. '=' .. safe(p[k]) end
    return table.concat(parts, ';')
end

function F.decode(text)
    local p = { v = F.SCHEMA }
    for k, v in tostring(text or ''):gmatch('([%w_]+)=([^;]*)') do p[k] = v end
    return p
end

-- ---------------------------------------------------------------- the command lines of one dropdown change
-- current = the profile as the server last said it (some presets need the part that is not changing)
-- the line that gives the server one pick of Gear: My sets. `outfit` = { [slot] = { id = n } } of the saved set, or nil when the set is gone (then the
-- server falls back to Auto and says so); name '' clears the pick. One word per argument: spaces of a name become '_'.
function F.wear_command(slot, state, name, outfit)
    local n = tonumber(slot)
    local ok = false
    for _, s in ipairs(F.WEAR_STATES) do if s == state then ok = true end end
    if not n or not ok then return nil end
    if name == nil or name == '' then return string.format('!squad profile %d wear %s clear', n, state) end
    local word = tostring(name):gsub('[%s|;:,]+', '_')
    local items = {}
    for e = 0, 15 do
        local it = outfit and outfit[e]
        if it and tonumber(it.id) then items[#items + 1] = string.format('%d:%d', e, it.id) end
    end
    return string.format('!squad profile %d wear %s %s %s', n, state, word, outfit and (#items > 0 and table.concat(items, ',') or 'empty') or 'missing')
end

function F.commands(slot, field, value, current)
    -- the weapon skill pick: Auto or a weapon skill id from the list the server sent for this mate (never typed); not a fixed list, so not in F.FIELDS
    if field == 'wspick' then
        local n = tonumber(slot)
        value = tostring(value)
        if not n or not (value == 'auto' or value:match('^%d+$')) then return {} end
        return { string.format('!squad profile %d wspick %s', n, value) }
    end
    local f = F.BY_ID[field]
    slot = tonumber(slot)
    if not f or not slot then return {} end
    value = tostring(value)
    if not f.free and not f.set[value] then return {} end
    if field == 'role' then return { string.format('!squad role %d %s', slot, value) } end
    if field == 'mode' then return { string.format('!squad mode %d %s', slot, value) } end
    if field == 'range' then return { string.format('!squad range %d %s', slot, value) } end
    if field == 'delay' then return { string.format('!squad delay %d %s', slot, value) } end
    if field == 'job' then return { string.format('!squad job %d %s', slot, value) } end
    if field == 'sub' then return { string.format('!squad sub %d %s', slot, value == 'none' and 'none' or value) } end
    if field == 'ws' then
        local which = current and current.wsname and current.wsname ~= '' and (current.wsname:gsub(' ', '_')) or 'best'
        return { string.format('!squad ws %d %s %s', slot, value, which) }
    end
    if field == 'engage' then
        if value == 'first' or value == 'normal' then return { '!squad engage ' .. value } end -- squad wide, the Squads underneath
        return { string.format('!squad profile %d engage %s', slot, value) }
    end
    if field == 'does' then
        if value == 'everything' then return { sw(slot, 'all', 'on') } end
        if value == 'nothing' then return { sw(slot, 'all', 'off') } end
        if value == 'no_melee' then return { sw(slot, 'all', 'on'), sw(slot, 'melee', 'off') } end
        if value == 'no_spells' then return { sw(slot, 'all', 'on'), sw(slot, 'magic', 'off') } end
        if value == 'support' then return { sw(slot, 'all', 'on'), sw(slot, 'melee', 'off'), sw(slot, 'ranged', 'off') } end
        return {}
    end
    -- everything else is a profile field
    return { string.format('!squad profile %d %s %s', slot, field, value) }
end

-- ---------------------------------------------------------------- the saved profile store
-- file format: a table of { schema = 1, squads = { [name] = { mates = { [slot or name] = profile }, ... } }, <unknown blocks...> }
-- written as plain Lua data so a newer file read by an older build keeps every block it does not know.
local function ser(v, indent)
    indent = indent or ''
    local t = type(v)
    if t == 'string' then return string.format('%q', v) end
    if t == 'number' or t == 'boolean' then return tostring(v) end
    if t ~= 'table' then return 'nil' end
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b)
        if type(a) == type(b) then return a < b end
        return type(a) == 'number'
    end)
    local out = {}
    for _, k in ipairs(keys) do
        local key = type(k) == 'string' and k:match('^[%a_][%w_]*$') and k or ('[' .. ser(k) .. ']')
        out[#out + 1] = indent .. '    ' .. key .. ' = ' .. ser(v[k], indent .. '    ') .. ','
    end
    if #out == 0 then return '{}' end
    return '{\n' .. table.concat(out, '\n') .. '\n' .. indent .. '}'
end
F.serialize = function(v) return 'return ' .. ser(v) .. '\n' end

-- fs = { read = function(path) -> text | nil, write = function(path, text) -> bool }
function F.store_new(fs, path)
    local S = { data = nil }

    local function load_all()
        if S.data then return S.data end
        local text = fs.read(path)
        local data
        if text then
            local chunk = loadstring and loadstring(text) or load(text)
            if chunk then
                if setfenv then setfenv(chunk, {}) end
                local ok, v = pcall(chunk)
                if ok and type(v) == 'table' then data = v end
            end
        end
        S.data = data or { schema = F.SCHEMA, squads = {} }
        S.data.squads = S.data.squads or {}
        return S.data
    end

    function S.list()
        local names = {}
        for n in pairs(load_all().squads) do names[#names + 1] = n end
        table.sort(names)
        return names
    end

    function S.load(name)
        local sq = load_all().squads[name]
        return sq and sq.mates or nil
    end

    function S.save(name, mates)
        local d = load_all()
        local clean = {}
        for k, p in pairs(mates or {}) do
            local c = F.validate(p)
            -- an older entry's unknown fields are kept
            local old = d.squads[name] and d.squads[name].mates and d.squads[name].mates[k]
            if type(old) == 'table' then for fk, fv in pairs(old) do if clean[fk] == nil and c[fk] == nil and not F.BY_ID[fk] then c[fk] = fv end end end
            clean[k] = c
        end
        local entry = d.squads[name] or {}
        entry.mates = clean
        d.squads[name] = entry
        d.schema = F.SCHEMA
        return fs.write(path, F.serialize(d))
    end

    function S.delete(name)
        local d = load_all()
        d.squads[name] = nil
        return fs.write(path, F.serialize(d))
    end

    return S
end

return F
