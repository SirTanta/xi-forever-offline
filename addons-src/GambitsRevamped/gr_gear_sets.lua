--[[
gr_gear_sets.lua: the gear set store (Gear Gambits core). Pure data plus file I/O through injected functions (tests inject fakes).

A SET is { slot = item }. Slots: main sub range ammo head body hands legs feet neck waist ear1 ear2 ring1 ring2 back.
An ITEM is a name string, 'empty' (take the slot off), or { name = 'Name', augments = { 'text', ... }, bag = 'wardrobe 2' }.
Slot aliases (left_ear, lring, ranged, ...) are accepted on input and written back as the canonical slot.

set_combine(a, b, ...) returns a new set: every later set overwrites the slots it names (an 'empty' counts as naming the slot).

On disk, per character and job, JSON: <config>/gear/<Character>/<JOB>.json
  { "version": 1, "sets": { "Idle": { "main": "Name", ... }, "Engaged.DT": {...} }, "list": { "tier": "Standard", "lines": [...] },
    "modes": { "Defense": "Normal" } }
Set names are flat strings, a dot is only a naming habit ("Engaged.DT"). A name "A+B" is the combine of A then B.
]]

local S = { VERSION = 1 }
local J

local deps = {}
function S.init(d, json)
    deps = d or {}
    J = json or J
end

S.SLOTS = { 'main', 'sub', 'range', 'ammo', 'head', 'body', 'hands', 'legs', 'feet', 'neck', 'waist', 'ear1', 'ear2', 'ring1', 'ring2', 'back' }
S.SLOT_ID, S.SLOT_NAME = {}, {}
for i, n in ipairs(S.SLOTS) do S.SLOT_ID[n] = i - 1 S.SLOT_NAME[i - 1] = n end

local ALIAS = {
    main = 'main', mainhand = 'main', weapon = 'main', sub = 'sub', offhand = 'sub', shield = 'sub', grip = 'sub',
    range = 'range', ranged = 'range', ra = 'range', ammo = 'ammo', ammunition = 'ammo',
    head = 'head', helm = 'head', body = 'body', hands = 'hands', hand = 'hands', gloves = 'hands', legs = 'legs', leg = 'legs',
    feet = 'feet', foot = 'feet', boots = 'feet', neck = 'neck', waist = 'waist', belt = 'waist',
    ear1 = 'ear1', ear2 = 'ear2', left_ear = 'ear1', right_ear = 'ear2', lear = 'ear1', rear = 'ear2', learring = 'ear1', rearring = 'ear2',
    ear = 'ear1', earring = 'ear1', ring1 = 'ring1', ring2 = 'ring2', left_ring = 'ring1', right_ring = 'ring2', lring = 'ring1',
    rring = 'ring2', ring = 'ring1', back = 'back', cape = 'back',
}

-- a slot name (any alias, any case) or a slot id 0..15 -> the canonical slot name, or nil
function S.slot_name(v)
    if type(v) == 'number' then return S.SLOT_NAME[v] end
    if type(v) ~= 'string' then return nil end
    return ALIAS[v:lower():gsub('%s+', '_')]
end

-- one item value -> { name = , augments = , bag = } or { empty = true } or nil, why
function S.norm_item(v)
    if type(v) == 'string' then
        local t = v:gsub('^%s+', ''):gsub('%s+$', '')
        if t == '' then return nil, 'empty name' end
        if t:lower() == 'empty' then return { empty = true } end
        return { name = t }
    end
    if type(v) == 'table' then
        if v.empty == true then return { empty = true } end
        local name = v.name or v.Name or v[1]
        if type(name) ~= 'string' or name == '' then return nil, 'no name' end
        if name:lower() == 'empty' then return { empty = true } end
        local out = { name = name }
        local aug = v.augments or v.augment
        if type(aug) == 'string' then aug = { aug } end
        if type(aug) == 'table' and #aug > 0 then
            out.augments = {}
            for _, a in ipairs(aug) do out.augments[#out.augments + 1] = a end
        end
        if v.bag ~= nil then out.bag = v.bag end
        return out
    end
    return nil, 'not an item'
end

-- a loose set (aliases, strings or tables) -> a canonical set, plus a list of problems. Unknown slots are dropped and reported.
function S.norm_set(t)
    local out, problems = {}, {}
    if type(t) ~= 'table' then return out, { 'not a set' } end
    for k, v in pairs(t) do
        local slot = S.slot_name(k)
        if not slot then
            problems[#problems + 1] = 'unknown slot ' .. tostring(k)
        else
            local it, why = S.norm_item(v)
            if it then out[slot] = it else problems[#problems + 1] = slot .. ': ' .. tostring(why) end
        end
    end
    return out, problems
end

local function copy_item(it)
    local c = {}
    for k, v in pairs(it) do
        if type(v) == 'table' then
            local t = {}
            for i, x in ipairs(v) do t[i] = x end
            c[k] = t
        else
            c[k] = v
        end
    end
    return c
end

-- set_combine(a, b, ...): a new set; later sets win. Arguments may be loose sets.
function S.combine(...)
    local out = {}
    for i = 1, select('#', ...) do
        local s = select(i, ...)
        if type(s) == 'table' then
            local n = S.norm_set(s)
            for slot, it in pairs(n) do out[slot] = copy_item(it) end
        end
    end
    return out
end

function S.slot_count(set)
    local n = 0
    for _ in pairs(set or {}) do n = n + 1 end
    return n
end

-- a stable one-line text of a set (for the decision log and for comparing)
function S.signature(set)
    local parts = {}
    for _, slot in ipairs(S.SLOTS) do
        local it = set and set[slot]
        if it then
            parts[#parts + 1] = slot .. '=' .. (it.empty and 'empty' or it.name) .. (it.augments and ('[' .. table.concat(it.augments, ',') .. ']') or '')
        end
    end
    return table.concat(parts, ';')
end

-- ---------------------------------------------------------------- the store
-- data = { version, sets = { [name] = set }, list = {...}, modes = {} }
function S.new_data()
    return { version = 1, sets = {}, list = nil, modes = {} }
end

-- a set by name from a data table: the flat name, or "A+B" = combine(A, B). nil, why when a part is missing.
function S.resolve(data, name, depth)
    depth = depth or 0
    if type(name) ~= 'string' or name == '' then return nil, 'no set name' end
    if depth > 8 then return nil, 'sets refer to each other too deeply' end
    local sets = data and data.sets or {}
    local direct = sets[name]
    if direct == nil then
        -- case-insensitive name
        local low = name:lower()
        for k, v in pairs(sets) do
            if k:lower() == low then direct = v break end
        end
    end
    if direct ~= nil then return S.norm_set(direct) end
    if name:find('+', 1, true) then
        local parts = {}
        for piece in name:gmatch('[^+]+') do
            local p = piece:gsub('^%s+', ''):gsub('%s+$', '')
            local s, why = S.resolve(data, p, depth + 1)
            if not s then return nil, why end
            parts[#parts + 1] = s
        end
        local unp = rawget(table, 'unpack') or unpack
        return S.combine(unp(parts))
    end
    return nil, 'no set named ' .. name
end

function S.set_names(data)
    local out = {}
    for k in pairs(data and data.sets or {}) do out[#out + 1] = k end
    table.sort(out, function(a, b) return a:lower() < b:lower() end)
    return out
end

function S.put(data, name, set)
    if type(name) ~= 'string' or name:gsub('%s', '') == '' then return false, 'a set needs a name' end
    if name:find('+', 1, true) then return false, 'a set name cannot hold a +' end
    local n, problems = S.norm_set(set)
    data.sets[name] = n
    return true, problems
end

function S.delete(data, name)
    if data.sets[name] == nil then return false end
    data.sets[name] = nil
    return true
end

-- ---------------------------------------------------------------- disk
local function safe_part(s) return (tostring(s or ''):gsub('[^%w_%-]', '_')) end

function S.path(char, job)
    local root = deps.root and deps.root()
    if not root or char == nil or job == nil then return nil end
    return string.format('%sgear/%s/%s.json', root, safe_part(char), safe_part(job):upper())
end

local function read_all(path)
    if deps.read then return deps.read(path) end
    local f = io.open(path, 'rb')
    if not f then return nil end
    local t = f:read('*a')
    f:close()
    return t
end

local function write_all(path, text)
    if deps.write then return deps.write(path, text) end
    local dir = path:match('^(.*)[/\\][^/\\]+$')
    if dir and deps.mkdir then deps.mkdir(dir) end
    local tmp = path .. '.tmp'
    local f, err = io.open(tmp, 'wb')
    if not f then return false, err end
    f:write(text)
    f:close()
    os.remove(path)
    local ok, why = os.rename(tmp, path)
    if not ok then return false, why end
    return true
end

-- load(char, job): data, status. A missing file is a fresh empty data table ('new'); a bad file is kept untouched on disk
-- (renamed *.bad by the caller if it likes) and an empty table is returned with the reason.
function S.load(char, job)
    local path = S.path(char, job)
    if not path then return S.new_data(), 'no config folder' end
    local text = read_all(path)
    if text == nil then return S.new_data(), 'new' end
    local v, why = J.decode(text)
    if type(v) ~= 'table' then return S.new_data(), 'bad file: ' .. tostring(why) end
    local data = S.new_data()
    for name, set in pairs(type(v.sets) == 'table' and v.sets or {}) do data.sets[name] = S.norm_set(set) end
    if type(v.list) == 'table' then data.list = v.list end
    if type(v.modes) == 'table' then data.modes = v.modes end
    if type(v.backup) == 'table' then data.backup = v.backup end      -- the sets and modes the last Clear wiped (Undo clear brings them back)
    return data, 'ok'
end

-- a set as it is written to disk: a plain name stays a string, 'empty' stays a string, the rest stays a table
function S.plain(set)
    local out = {}
    for slot, it in pairs(set or {}) do
        if it.empty then out[slot] = 'empty'
        elseif it.augments == nil and it.bag == nil then out[slot] = it.name
        else out[slot] = it end
    end
    return out
end

function S.save(char, job, data)
    local path = S.path(char, job)
    if not path then return false, 'no config folder' end
    local sets = {}
    for name, set in pairs(data.sets or {}) do sets[name] = S.plain(set) end
    local text, why = J.encode({ version = 1, char = char, job = job, sets = sets, list = data.list, modes = data.modes, backup = data.backup })
    if not text then return false, why end
    return write_all(path, text)
end

-- the file names that exist for a character: { 'RDM', 'WHM', ... } (needs deps.list_dir)
function S.jobs_on_disk(char)
    local root = deps.root and deps.root()
    if not root or not deps.list_dir then return {} end
    local out = {}
    for _, f in ipairs(deps.list_dir(string.format('%sgear/%s/', root, safe_part(char))) or {}) do
        local job = f:match('^(%u%u%u)%.json$')
        if job then out[#out + 1] = job end
    end
    table.sort(out)
    return out
end

return S
