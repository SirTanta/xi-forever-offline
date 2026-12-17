-- Gambits Revamped: THE SHARED BAG, the add-on side. Reads gear_bag.txt (written by gown_bag.lua) and turns it into the same
-- `gv|` lines the server would send, so a mate's Gear tab fills without asking. Pure: no ImGui, no chat.
local M = {}

local function split(s)
    local out = {}
    for f in (s .. '|'):gmatch('([^|]*)|') do out[#out + 1] = f end
    return out
end
local function has_bit(mask, n) return math.floor((tonumber(mask) or 0) / (2 ^ n)) % 2 == 1 end

function M.parse(text)
    local bag = { items = {}, byId = {}, mates = {} }
    for line in tostring(text or ''):gmatch('[^\r\n]+') do
        local f = split(line)
        if f[1] == 'item' then
            local it = { id = tonumber(f[2]), level = tonumber(f[3]) or 0, jobs = tonumber(f[4]) or 0, slots = tonumber(f[5]) or 0, name = f[6] or '', packed = f[7] or '' }
            if it.id then bag.items[#bag.items + 1] = it bag.byId[it.id] = it end
        elseif f[1] == 'mate' then
            bag.mates[f[2]] = { job = tonumber(f[3]) or 0, main = f[4], level = tonumber(f[5]) or 0, sub = f[6], subLevel = tonumber(f[7]) or 0, worn = {} }
        elseif f[1] == 'eq' and bag.mates[f[2]] then
            bag.mates[f[2]].worn[tonumber(f[3]) or -1] = tonumber(f[4])
        end
    end
    return bag
end

-- her card and worn gear as an answer, for a mate whose own gear file does not exist yet (not called this session)
function M.card_lines(bag, name, slot)
    local m = bag.mates[name]
    if not m then return {} end
    local out = { string.format('gv|%d|hdr|%s|%s|%d|%s|%d|0|%d|0', slot, name, m.main, m.level, m.sub or '-', m.subLevel, m.job) }
    for e = 0, 15 do
        local it = bag.byId[m.worn[e] or 0]
        if it then out[#out + 1] = string.format('gv|%d|eq|%d|%d|%s|%s', slot, e, it.id, it.name, it.packed) end
    end
    out[#out + 1] = string.format('gv|%d|end', slot)
    return out
end

-- the picker list of every slot: what her job and level can wear, best level first
function M.list_lines(bag, name, slot, level)
    local m = bag.mates[name]
    if not m or m.job == 0 then return {} end
    level = (level and level > 0) and level or m.level
    local out = {}
    for e = 0, 15 do
        local found = {}
        for _, it in ipairs(bag.items) do
            if has_bit(it.slots, e) and has_bit(it.jobs, m.job - 1) and it.level <= level then found[#found + 1] = it end
        end
        table.sort(found, function(a, b)
            if a.level ~= b.level then return a.level > b.level end
            return a.name < b.name
        end)
        for _, it in ipairs(found) do
            out[#out + 1] = string.format('gv|%d|it|%d|%d|%d|1|%s|%s', slot, e, it.id, it.level, it.name, it.packed)
        end
        out[#out + 1] = string.format('gv|%d|ite|%d|%d', slot, e, #found)
    end
    return out
end

return M
