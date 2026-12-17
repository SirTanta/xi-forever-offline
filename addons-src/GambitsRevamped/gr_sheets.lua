-- squad_sheets.lua : the PC job sheets (config/addons/Gambits/jobs/<JOB>.lua) read and written 1:1.
-- Every field of every rule is kept. The file is written back in the same layout the sheets already have, so opening and
-- saving without a change leaves the file the same. Nothing here is hidden: the editor shows what this module holds.
local K = {}

-- ------------------------------------------------------------------ the fields (sheet names, grouped for the screen)
-- kind: str, num, bool, pick (list), list (of strings), tbl (nested table shown as lines)
K.FIELDS = {
    { 'Identity',   { { 'Enabled', 'bool' }, { 'Label', 'str' }, { 'Id', 'str' }, { 'Layer', 'pick', 'layer' }, { 'Job', 'str' }, { 'MainOnly', 'bool' }, { 'TwoHanded', 'bool' } } },
    { 'What',       { { 'Type', 'pick', 'type' }, { 'Target', 'pick', 'target' }, { 'Action', 'str' }, { 'Actions', 'list' }, { 'Mechanic', 'pick', 'mechanic' },
                      { 'Pet', 'pick', 'pet' }, { 'Status', 'list' }, { 'BlueMagic', 'bool' }, { 'Ranged', 'bool' }, { 'Range', 'num' },
                      { 'SongSlot', 'num' }, { 'RollSlot', 'num' }, { 'RequireProvider', 'str' } } },
    { 'When',       { { 'Combat', 'pick', 'combat' }, { 'Emergency', 'bool' }, { 'ManaTarget', 'bool' },
                      { 'SelfHPAbove', 'num' }, { 'SelfHPBelow', 'num' }, { 'SelfMPAbove', 'num' }, { 'SelfMPBelow', 'num' },
                      { 'SelfTPAbove', 'num' }, { 'SelfTPBelow', 'num' }, { 'TP', 'num' },
                      { 'TargetHPBelow', 'num' }, { 'TargetMPBelow', 'num' }, { 'PetHPBelow', 'num' }, { 'MinMissingHP', 'num' } } },
    { 'Buffs',      { { 'MissingBuff', 'multi' }, { 'MissingBuffByAction', 'map' }, { 'ForbidBuff', 'multi' } } },
    { 'Timing',     { { 'Cooldown', 'num' }, { 'PerTargetCooldown', 'num' } } },
}

K.CHOICES = {
    layer = { 'emergency_survival', 'emergency_healing', 'critical_job_mechanics', 'status_removal', 'raise', 'debuffs',
              'buff_maintenance', 'offensive_magic', 'job_specific_actions', 'weapon_skill' },
    type = { 'ability', 'spell', 'ws_auto', 'pet', 'cure', 'ranged' },
    target = { 'self', 'enemy', 'lowest', 'ally', 'status', 'dead', 'mp' },
    combat = { 'combat', 'any' },
    mechanic = { 'interrupt', 'maneuver', 'enemy_mp', 'dispel', 'trick_position', 'behind' },
    pet = { 'present', 'idle', 'engaged', 'none' },
}

-- every key the editor knows, so anything else found in a sheet is still shown (as extra fields) and never dropped
K.KNOWN = {}
for _, g in ipairs(K.FIELDS) do
    for _, f in ipairs(g[2]) do K.KNOWN[f[1]] = f[2] end
end

-- level bands (the tiers): the level a rule's action is learned decides the band
K.BANDS = {
    { name = 'Starter (1-29)', lo = 1, hi = 29 },
    { name = 'Standard (30-59)', lo = 30, hi = 59 },
    { name = 'Full (60-75)', lo = 60, hi = 99 },
}

-- ------------------------------------------------------------------ writing (same layout the sheets have)
local function q(s)
    return '"' .. tostring(s):gsub('\\', '\\\\'):gsub('"', '\\"'):gsub('\n', '\\n') .. '"'
end

local function keyless(a, b)
    local na, nb = type(a) == 'number', type(b) == 'number'
    if na and nb then return a < b end
    if na ~= nb then return na end
    return tostring(a) < tostring(b)
end

local function put(out, v, depth)
    local t = type(v)
    if t == 'string' then
        out[#out + 1] = q(v)
    elseif t == 'number' then
        out[#out + 1] = (v == math.floor(v) and math.abs(v) < 1e15) and string.format('%d', v) or tostring(v)
    elseif t == 'boolean' then
        out[#out + 1] = tostring(v)
    elseif t == 'table' then
        local keys = {}
        for k in pairs(v) do keys[#keys + 1] = k end
        table.sort(keys, keyless)
        out[#out + 1] = '{\n'
        local pad = string.rep('    ', depth + 1)
        for _, k in ipairs(keys) do
            out[#out + 1] = pad
            if type(k) == 'number' then
                out[#out + 1] = '[' .. k .. '] = '
            elseif tostring(k):match('^[%a_][%w_]*$') then
                out[#out + 1] = k .. ' = '
            else
                out[#out + 1] = '[' .. q(k) .. '] = '
            end
            put(out, v[k], depth + 1)
            out[#out + 1] = ',\n'
        end
        out[#out + 1] = string.rep('    ', depth) .. '}'
    else
        out[#out + 1] = 'nil'
    end
end

-- meta = { header = first comment line (no line end), crlf = true when the file uses Windows line ends } from K.parse
function K.dump(tbl, meta)
    meta = meta or {}
    local out = { (meta.header or '-- Ordered rules. Top-to-bottom priority; launcher Enabled is separate.') .. '\n', 'return ' }
    put(out, tbl, 0)
    out[#out + 1] = '\n'
    local text = table.concat(out)
    if meta.crlf then text = text:gsub('\n', '\r\n') end
    return text
end

-- ------------------------------------------------------------------ reading
function K.parse(text)
    local fn, err = (loadstring or load)(text, '=sheet')
    if not fn then return nil, err end
    local ok, t = pcall(fn)
    if not ok or type(t) ~= 'table' then return nil, tostring(t) end
    local first = text:match('^([^\r\n]*)') or ''
    return t, { header = first:match('^%-%-') and first or nil, crlf = text:find('\r\n', 1, true) ~= nil }
end

-- ordered rule list of a sheet table (the [1], [2], ... entries)
function K.rules(sheet)
    local list = {}
    local r = sheet and sheet.Rules or {}
    local keys = {}
    for k in pairs(r) do if type(k) == 'number' then keys[#keys + 1] = k end end
    table.sort(keys)
    for _, k in ipairs(keys) do list[#list + 1] = r[k] end
    return list
end

function K.set_rules(sheet, list)
    local r = {}
    for i, rule in ipairs(list) do r[i] = rule end
    sheet.Rules = r
end

-- fields on a rule that the screen has no box for (kept and shown as extras, never lost)
function K.extras(rule)
    local out = {}
    for k in pairs(rule) do
        if K.KNOWN[k] == nil then out[#out + 1] = k end
    end
    table.sort(out)
    return out
end

-- ------------------------------------------------------------------ level of a rule
-- res: optional function(kind, name) -> learned level or nil (the game's own tables, given by the editor)
function K.level_of(rule, job, res)
    local names = {}
    if rule.Action then names[#names + 1] = rule.Action end
    for _, a in ipairs(rule.Actions or {}) do names[#names + 1] = a end
    if rule.Type == 'ws_auto' then return 1 end
    local lowest
    for _, n in ipairs(names) do
        local lv = res and res(rule.Type, n, job) or nil
        if lv and (lowest == nil or lv < lowest) then lowest = lv end
    end
    return lowest
end

function K.band_of(level)
    if level == nil then return 0 end
    for i, b in ipairs(K.BANDS) do
        if level >= b.lo and level <= b.hi then return i end
    end
    return #K.BANDS
end

-- ------------------------------------------------------------------ the tree: General, then Job, then Level
-- sheets: { JOB = sheetTable }. A rule whose Id is on three or more sheets is a General rule (it is the same line for every job).
function K.tree(sheets, res)
    local count = {}
    for job, sh in pairs(sheets) do
        for _, r in ipairs(K.rules(sh)) do
            count[r.Id or ''] = (count[r.Id or ''] or 0) + 1
        end
    end

    local tree = { general = {}, jobs = {} }
    local jobs = {}
    for job in pairs(sheets) do jobs[#jobs + 1] = job end
    table.sort(jobs)
    for _, job in ipairs(jobs) do
        local node = { job = job, bands = { {}, {}, {}, {} } }   -- [1..3] the bands, [4] unknown level
        for i, r in ipairs(K.rules(sheets[job])) do
            local item = { job = job, index = i, rule = r }
            if (count[r.Id or ''] or 0) >= 3 then
                tree.general[#tree.general + 1] = item
            else
                local lv = K.level_of(r, job, res)
                item.level = lv
                local b = lv and K.band_of(lv) or 0
                local list = node.bands[b == 0 and 4 or b]
                list[#list + 1] = item
            end
        end
        tree.jobs[#tree.jobs + 1] = node
    end
    return tree
end

-- ------------------------------------------------------------------ the default words (Simple view): one plain sentence per rule
local WHO = { self = 'on yourself', enemy = 'on the foe', lowest = 'on whoever has the lowest HP', ally = 'on an ally',
              status = 'on whoever has the status', dead = 'on a fallen ally', mp = 'on the ally who is low on MP' }

-- a buff field can be a name, a status id, or a list of both: show the names, join with "or", never a raw table
local function buffnames(v)
    if type(v) == 'table' then
        local out = {}
        for _, x in ipairs(v) do
            if type(x) == 'string' then out[#out + 1] = x end
        end
        if #out == 0 then
            for _, x in ipairs(v) do out[#out + 1] = 'status ' .. tostring(x) end
        end
        return table.concat(out, ' or ')
    end
    return tostring(v)
end

function K.sentence(r, sheetJob)
    local what
    local list = r.Actions
    if r.Type == 'ws_auto' then
        what = 'Use the best weapon skill'
    elseif list and #list > 0 then
        local shown = {}
        for i = 1, math.min(3, #list) do shown[#shown + 1] = tostring(list[i]) end
        what = (r.Type == 'spell' and 'Cast' or 'Use') .. ' the first that works of ' .. table.concat(shown, ', ') .. (#list > 3 and (' and ' .. (#list - 3) .. ' more') or '')
    elseif r.Type == 'spell' then
        what = 'Cast ' .. tostring(r.Action or '?')
    elseif r.Type == 'pet' then
        what = 'Pet: ' .. tostring(r.Action or '?')
    elseif r.Type == 'cure' then
        what = 'Heal' .. (r.Action and (' with ' .. r.Action) or '')
    elseif r.Type == 'ranged' then
        what = 'Shoot'
    else
        what = 'Use ' .. tostring(r.Action or r.Label or '?')
    end

    local parts = { what }
    if r.Target and WHO[r.Target] and r.Type ~= 'ws_auto' then
        parts[#parts + 1] = (r.Type == 'cure') and (WHO[r.Target]:gsub('^on ', '')) or WHO[r.Target]
    end
    parts[#parts + 1] = r.Combat == 'any' and 'at any time' or 'while fighting'
    local when = {}
    local function add(v, text) if v ~= nil then when[#when + 1] = text:gsub('%%v', tostring(v)) end end
    add(r.SelfHPBelow, 'your HP is below %v%')
    add(r.SelfHPAbove, 'your HP is above %v%')
    add(r.SelfMPBelow, 'your MP is below %v%')
    add(r.SelfMPAbove, 'your MP is above %v%')
    add(r.SelfTPAbove, 'your TP is above %v')
    add(r.SelfTPBelow, 'your TP is below %v')
    add(r.TP, 'TP is at least %v')
    add(r.TargetHPBelow, 'the target HP is below %v%')
    add(r.TargetMPBelow, 'the target MP is below %v%')
    add(r.PetHPBelow, 'your pet HP is below %v%')
    add(r.MinMissingHP, 'at least %v HP is missing')
    if r.MissingBuff then when[#when + 1] = buffnames(r.MissingBuff) .. ' is not up' end
    if r.ForbidBuff then when[#when + 1] = buffnames(r.ForbidBuff) .. ' is not up' end
    if r.Job and sheetJob and r.Job ~= sheetJob then when[#when + 1] = r.Job .. ' is your main or sub job' end
    if r.Pet == 'present' then when[#when + 1] = 'the pet is out' elseif r.Pet == 'idle' then when[#when + 1] = 'the pet is idle' end
    local out = table.concat(parts, ' ')
    if #when > 0 then out = out .. ', when ' .. table.concat(when, ' and ') end
    if r.Emergency then out = out .. ' (emergency)' end
    return out .. '.'
end

return K
