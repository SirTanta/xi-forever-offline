--[[
gr_gear_items.lua: the item model behind the Gear tab (Gear Gambits UI). No ImGui in here: it reads the gear data layer
(gr_gear_data.lua), builds the lists the picker shows and validates a set. READ ONLY: it never equips or sends anything.

  owned(slot, who, opts)   the items you own that go in a slot (across every bag), grouped by item and augments, each with where it is,
                           whether it can be equipped from there, and whether this job / level can wear it
  sort(list, stat)         the picker's order: yours first, by one stat (best first) or by name
  validate(set, ctx)       the warnings of a set: missing, wrong bag, wrong job, over level, wrong race, one item in both slots of a
                           pair, a two-handed weapon with an off hand, an augment match nothing you own satisfies
  worn_set()               what you wear now as a set
]]

local I = { VERSION = 1 }

local Data, Sets
function I.init(data, sets) Data, Sets = data, sets I.reset() end

local PAIR = { ear1 = 'ear2', ear2 = 'ear1', ring1 = 'ring2', ring2 = 'ring1' }
-- weapon skills of two-handed weapons (the game's skill ids): Great Sword, Great Axe, Scythe, Polearm, Great Katana, Staff
local TWO_HAND = { [4] = true, [6] = true, [7] = true, [8] = true, [10] = true, [12] = true }
-- stats where a LOWER number is the better one
local LOWER_BETTER = { Delay = true, Weight = true, ['Casting time'] = true }
I.LOWER_BETTER = LOWER_BETTER

local ST = { skill = {} }
function I.reset() ST.skill = {} end

local function slot_id(name) return Sets.SLOT_ID[name] end

-- the weapon skill id of an item (the item data field Skill), cached; nil when the game gives none
local function skill_of(id)
    if ST.skill[id] ~= nil then return ST.skill[id] or nil end
    local ok, v = pcall(function() return AshitaCore:GetResourceManager():GetItemById(id).Skill end)
    v = ok and tonumber(v) or nil
    ST.skill[id] = v or false
    return v
end

function I.two_handed(info)
    if not info then return false end
    local sk = skill_of(info.id)
    return sk ~= nil and TWO_HAND[sk] == true
end

-- the augment texts of an owned entry
local function aug_texts(entry)
    local out = {}
    for _, a in ipairs(Data.item_augments(entry)) do out[#out + 1] = a.text end
    return out
end

local function bag_name(id) local b = Data.BAG_BY_ID[id] return b and b.name or ('bag ' .. tostring(id)) end

-- ---------------------------------------------------------------- owned items of a slot
-- opts = { job = true (only what your job can wear), level = true (only what your level can wear), search = 'text' or nil,
--          who = Data.who() result }. Returns a list of
--   { key, id, name, info, count, bags = { 'Wardrobe 2', ... }, equip = true when one copy is in a bag the client equips from,
--     aug = { texts }, ok = bool, why = text when not ok }
function I.owned(slot, opts)
    opts = opts or {}
    local sid = slot_id(slot)
    if not sid then return {} end
    local who = opts.who or Data.who() or {}
    local inv = Data.scan()
    local groups, order = {}, {}
    for _, b in ipairs(Data.BAGS) do
        local rec = inv.bags[b.id]
        for _, e in ipairs(rec and rec.items or {}) do
            local info = e.info
            if info and info.slots ~= 0 and Data.has_bit(info.slots, sid) then
                local aug = aug_texts(e)
                local key = tostring(e.id) .. '|' .. table.concat(aug, ',')
                local g = groups[key]
                if not g then
                    g = { key = key, id = e.id, name = info.name, info = info, count = 0, bags = {}, equip = false, aug = aug, entries = {} }
                    groups[key] = g
                    order[#order + 1] = g
                end
                g.count = g.count + (e.count or 1)
                g.entries[#g.entries + 1] = e
                local bn = bag_name(b.id)
                local seen = false
                for _, x in ipairs(g.bags) do if x == bn then seen = true break end end
                if not seen then g.bags[#g.bags + 1] = bn end
                if b.equip then g.equip = true end
            end
        end
    end
    local out = {}
    local needle = opts.search and tostring(opts.search):lower() or ''
    for _, g in ipairs(order) do
        local wear = { job = opts.job ~= false and who.job or nil, lvl = opts.level ~= false and who.lvl or nil, race = who.race }
        local ok, why = Data.can_wear(g.info, sid, wear)
        g.ok, g.why = ok, why
        local keep = true
        if not ok and (opts.job ~= false or opts.level ~= false) and not opts.show_unwearable then keep = false end
        if keep and needle ~= '' then
            local hay = (g.name .. ' ' .. table.concat(g.aug, ' ')):lower()
            if not hay:find(needle, 1, true) then keep = false end
        end
        if keep then out[#out + 1] = g end
    end
    return I.sort(out, nil)
end

-- ---------------------------------------------------------------- stats
local function stat_of(g, key) return g.info and g.info.stats and g.info.stats[key] or nil end

-- sort in place: by one stat (best first), ties by name; stat nil = by name. Items you own come before the rest.
function I.sort(list, stat)
    local lower = stat and LOWER_BETTER[stat]
    table.sort(list, function(a, b)
        if (a.all == true) ~= (b.all == true) then return not a.all end
        if stat then
            local x, y = stat_of(a, stat), stat_of(b, stat)
            if x ~= y then
                if x == nil then return false end
                if y == nil then return true end
                if lower then return x < y end
                return x > y
            end
        end
        local n1, n2 = a.name:lower(), b.name:lower()
        if n1 ~= n2 then return n1 < n2 end
        return table.concat(a.aug or {}, ',') < table.concat(b.aug or {}, ',')
    end)
    return list
end

-- ---------------------------------------------------------------- what you wear now
function I.worn_set()
    local set = {}
    for _, w in ipairs(Data.worn()) do
        local info = Data.item(w.id)
        local slot = Sets.SLOT_NAME[w.slot]
        if info and slot then
            local aug = Data.augments(w.extra)
            if #aug > 0 then
                local t = {}
                for _, a in ipairs(aug) do t[#t + 1] = a.text end
                set[slot] = { name = info.name, augments = t }
            else
                set[slot] = { name = info.name }
            end
        end
    end
    return set
end

-- the name of the first set whose slots are all worn now (an exact match), or nil
function I.matching_set(data, worn)
    worn = worn or I.worn_set()
    local best
    for _, n in ipairs(Sets.set_names(data)) do
        local s = data.sets[n]
        local same, any = true, false
        for slot, it in pairs(s) do
            any = true
            local w = worn[slot]
            if it.empty then
                if w ~= nil then same = false end
            elseif not w or w.name:lower() ~= (it.name or ''):lower() then
                same = false
            end
            if not same then break end
        end
        if same and any then best = best or n end
    end
    return best
end

-- ---------------------------------------------------------------- validation
-- set: a canonical set. ctx = { who = Data.who() result } optional. Returns a list of { slot, text, level = 'warn' | 'bad' }.
-- A slot with no item is never a warning (an empty slot "keeps what you wear").
function I.validate(set, ctx)
    ctx = ctx or {}
    local who = ctx.who or Data.who() or {}
    local inv = Data.scan()
    local out = {}
    local function add(slot, level, text) out[#out + 1] = { slot = slot, level = level, text = text } end
    local used = {}
    for _, slot in ipairs(Sets.SLOTS) do
        local it = set and set[slot]
        if it and not it.empty and it.name then
            local found = Data.find(inv, it.name, { augments = it.augments, bag = it.bag })
            if #found == 0 then
                local any = Data.find(inv, it.name, {})
                if #any > 0 and it.augments then
                    add(slot, 'bad', it.name .. ': no copy you own has those augments')
                else
                    add(slot, 'bad', it.name .. ': not in any of your bags')
                end
            else
                local inEquip = false
                for _, e in ipairs(found) do if Data.BAG_BY_ID[e.bag] and Data.BAG_BY_ID[e.bag].equip then inEquip = true end end
                if not inEquip then add(slot, 'warn', it.name .. ': only in ' .. bag_name(found[1].bag) .. ', which the game cannot equip from') end
                local info = found[1].info
                local ok, why = Data.can_wear(info, Sets.SLOT_ID[slot], who)
                if not ok then add(slot, 'bad', it.name .. ': ' .. tostring(why)) end
                -- one physical item in both slots of a pair
                local k = tostring(info.id) .. '|' .. table.concat(aug_texts(found[1]), ',')
                local pair = PAIR[slot]
                if pair and used[k] and used[k].slot == pair then
                    local have = 0
                    for _, e in ipairs(found) do have = have + (e.count or 1) end
                    if have < 2 then add(slot, 'bad', it.name .. ' is in both ' .. pair .. ' and ' .. slot .. ' but you own one') end
                end
                used[k] = { slot = slot, pair = pair }
                if slot == 'main' and set.sub and not set.sub.empty and I.two_handed(info) then
                    add(slot, 'warn', it.name .. ' uses both hands: the sub slot stays empty')
                end
            end
        end
    end
    return out
end

return I
