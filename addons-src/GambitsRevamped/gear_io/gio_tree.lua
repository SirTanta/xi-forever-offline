--[[
gio_tree.lua: turns a nested Lua "sets" table (what a GearSwap / LuAshitacast / pasted file builds) into flat named sets.

A node is a SET when it has at least one slot key (head, body, left_ear, Ring1, ...) holding an item. The same node may also hold sub tables
(sets.precast.FC = { ..., Cure = {...} }), which are walked as sets of their own: name = the path joined with dots ("precast.FC.Cure").
An item is a string, a table with a name (and augments), or a PROXY (the file read something we cannot know: reported as dynamic).
]]

local Tree = {}

local mods

function Tree.init(m) mods = m end

local function lower_keys(t)
    local out = {}
    for k, v in pairs(t) do
        if type(k) == 'string' then out[k:lower()] = v else out[k] = v end
    end
    return out
end

-- one raw item value -> normalised item ({name=,augments=,bag=} / {empty=true}), or nil + 'skip' / 'dynamic' / 'bad'
function Tree.item(v)
    local S, Sb = mods.sets, mods.sandbox
    if v == nil then return nil, 'skip' end
    if Sb.is_proxy(v) then return nil, 'dynamic' end
    if type(v) == 'string' then
        local low = v:lower():gsub('^%s+', ''):gsub('%s+$', '')
        if low == 'displaced' or low == 'ignore' or low == '' then return nil, 'skip' end
        if low == 'remove' or low == 'empty' then return { empty = true } end
        return S.norm_item(v)
    end
    if type(v) == 'table' then
        local t = lower_keys(v)
        if Sb.is_proxy(t.name) then return nil, 'dynamic' end
        if type(t.name) ~= 'string' then
            if type(t[1]) == 'string' then return S.norm_item(t[1]) end
            return nil, 'bad'
        end
        local nm = t.name:lower()
        if nm == 'remove' or nm == 'empty' then return { empty = true } end
        local aug = t.augments or t.augment
        if type(aug) == 'table' then
            local list = {}
            for _, a in ipairs(aug) do
                if type(a) == 'string' then list[#list + 1] = a end
            end
            aug = list
        end
        return S.norm_item({ name = t.name, augments = aug, bag = t.bag })
    end
    return nil, 'bad'
end

local function is_item_like(v)
    local Sb = mods.sandbox
    if type(v) == 'string' then return true end
    if type(v) ~= 'table' then return false end
    if Sb.is_proxy(v) then return true end
    local t = lower_keys(v)
    return type(t.name) == 'string' or Sb.is_proxy(t.name)
end

local function join(path)
    local parts = {}
    for _, p in ipairs(path) do parts[#parts + 1] = mods.util.safe_name(p) end
    return table.concat(parts, '.')
end

-- walk(root, opts) -> { sets = { name = set }, order = { name... }, dynamic = { { set =, slot =, why = } }, index = { [table] = name } }
-- opts = { root_name = 'Imported' (name for a root that is itself a set), skip = { naked = true } }
function Tree.walk(root, opts)
    opts = opts or {}
    local S = mods.sets
    local out = { sets = {}, order = {}, dynamic = {}, index = {} }
    local seen = {}
    local function visit(tbl, path, depth)
        if type(tbl) ~= 'table' or depth > 14 or seen[tbl] or mods.sandbox.is_proxy(tbl) then return end
        seen[tbl] = true
        local slots, subs = {}, {}
        for k, v in pairs(tbl) do
            if type(k) == 'string' then
                local slot = S.slot_name(k)
                if slot and is_item_like(v) then slots[#slots + 1] = { slot = slot, key = k, value = v }
                elseif type(v) == 'table' and not mods.sandbox.is_proxy(v) then subs[#subs + 1] = { key = k, value = v } end
            end
        end
        if #slots > 0 then
            local name = join(path)
            if name == '' then name = opts.root_name or 'Imported' end
            local set = {}
            table.sort(slots, function(a, b) return a.key < b.key end)       -- aliases of one slot resolve the same way every run
            for _, s in ipairs(slots) do
                local it, why = Tree.item(s.value)
                if it then set[s.slot] = it
                elseif why == 'dynamic' then out.dynamic[#out.dynamic + 1] = { set = name, slot = s.slot, why = 'the file computes this item' } end
            end
            if next(set) then
                out.sets[name] = set
                out.order[#out.order + 1] = name
                out.index[tbl] = name
            end
        end
        table.sort(subs, function(a, b) return a.key < b.key end)
        for _, c in ipairs(subs) do
            if not (opts.skip and opts.skip[c.key]) then
                local p = {}
                for i, x in ipairs(path) do p[i] = x end
                p[#p + 1] = c.key
                visit(c.value, p, depth + 1)
            end
        end
    end
    visit(root, {}, 0)
    return out
end

return Tree
