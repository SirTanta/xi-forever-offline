--[[
gr_gear_data.lua: the gear data layer (Gear Gambits core). READ ONLY: it never equips, moves or sends anything.

  * inventory across every bag the client exposes: Inventory, Safe, Storage, Locker, Satchel, Sack, Case, Safe 2 and Wardrobes 1-8
    (Ashita container ids 0, 1, 2, 4, 5, 6, 7, 9, 8, 10, 11, 12, 13, 14, 15, 16). Only some bags can be equipped from (EQUIP_BAGS).
  * item resource data through the Ashita resource manager: name, short name, slots, jobs, level, races, description, stats parsed
    from the description.
  * augments decoded from the item's extra data (ids and values; text through an optional lookup, see set_augment_text).
  * who you are now (job, level, race, name, zone, status) and the town test.

Every game read is guarded: a failed read is nil / an empty result, never an error. Tests call the pure parts with fakes.
]]

local D = { VERSION = 1 }

local deps = {}
function D.init(d) deps = d or {} D.reset() end

-- Ashita v4 container ids (the same ids the 0x050 / 0x051 packets carry in their bag byte)
D.BAGS = {
    { id = 0, key = 'inventory', name = 'Inventory', equip = true },
    { id = 1, key = 'safe', name = 'Mog Safe' },
    { id = 2, key = 'storage', name = 'Storage' },
    { id = 4, key = 'locker', name = 'Mog Locker' },
    { id = 5, key = 'satchel', name = 'Mog Satchel' },
    { id = 6, key = 'sack', name = 'Mog Sack' },
    { id = 7, key = 'case', name = 'Mog Case' },
    { id = 8, key = 'wardrobe', name = 'Wardrobe', equip = true },
    { id = 9, key = 'safe2', name = 'Mog Safe 2' },
    { id = 10, key = 'wardrobe2', name = 'Wardrobe 2', equip = true },
    { id = 11, key = 'wardrobe3', name = 'Wardrobe 3', equip = true },
    { id = 12, key = 'wardrobe4', name = 'Wardrobe 4', equip = true },
    { id = 13, key = 'wardrobe5', name = 'Wardrobe 5', equip = true },
    { id = 14, key = 'wardrobe6', name = 'Wardrobe 6', equip = true },
    { id = 15, key = 'wardrobe7', name = 'Wardrobe 7', equip = true },
    { id = 16, key = 'wardrobe8', name = 'Wardrobe 8', equip = true },
}
D.BAG_BY_ID, D.BAG_BY_NAME = {}, {}
for _, b in ipairs(D.BAGS) do
    D.BAG_BY_ID[b.id] = b
    D.BAG_BY_NAME[b.key] = b
    D.BAG_BY_NAME[b.name:lower()] = b
end
D.BAG_BY_NAME['bag'], D.BAG_BY_NAME['inv'] = D.BAG_BY_NAME.inventory, D.BAG_BY_NAME.inventory
D.BAG_BY_NAME['mog wardrobe'] = D.BAG_BY_NAME.wardrobe

-- a bag given as an id, a key or a display name -> its record, or nil
function D.bag_of(v)
    if type(v) == 'number' then return D.BAG_BY_ID[v] end
    if type(v) == 'string' then return D.BAG_BY_NAME[v:lower()] end
    return nil
end

D.SLOTS = { 'main', 'sub', 'range', 'ammo', 'head', 'body', 'hands', 'legs', 'feet', 'neck', 'waist', 'ear1', 'ear2', 'ring1', 'ring2', 'back' }
D.JOBS = { 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG', 'SAM', 'NIN', 'DRG', 'SMN', 'BLU', 'COR', 'PUP',
    'DNC', 'SCH', 'GEO', 'RUN' }

-- zone ids of the towns and cities (a data table: the in-town test reads it; replace with D.set_town_zones if the server differs)
local TOWN = {}
for _, z in ipairs({ 26, 48, 50, 53, 70, 80, 87, 94, 230, 231, 232, 233, 234, 235, 236, 238, 239, 240, 241, 242, 243, 244, 245, 246, 247, 248, 249,
    250, 252, 256, 257, 280, 281 }) do TOWN[z] = true end
function D.set_town_zones(list)
    TOWN = {}
    for _, z in ipairs(list or {}) do TOWN[z] = true end
end
function D.in_town(zone) return TOWN[tonumber(zone) or -1] == true end

local function has_bit(mask, n)
    mask = tonumber(mask) or 0
    return math.floor(mask / 2 ^ n) % 2 == 1
end
D.has_bit = has_bit

local function try(fn, ...)
    local ok, v = pcall(fn, ...)
    if ok then return v end
    return nil
end

local function mm() return AshitaCore:GetMemoryManager() end
local function field(t, k) return t[k] end

-- ---------------------------------------------------------------- item resources
local itemCache = {}

-- the lines of a description: Ashita gives a table indexed 0 or 1 for the language
local function text_of(t)
    if type(t) == 'string' then return t end
    if t == nil then return nil end
    local v = try(function() return t[1] end)
    if type(v) ~= 'string' or v == '' then v = try(function() return t[0] end) end
    if type(v) == 'string' and v ~= '' then return v end
    return nil
end

-- "DEF:12 STR+3 DEX+3 Accuracy+10" -> { DEF = 12, STR = 3, DEX = 3, ['Accuracy'] = 10 }. Plain text only; what the game wrote.
function D.stats_of(desc)
    local out = {}
    if type(desc) ~= 'string' then return out end
    for k, v in desc:gmatch('([%a%.\'%- ]-)%s*:%s*([+-]?%d+)') do
        k = k:gsub('^%s+', ''):gsub('%s+$', '')
        if k ~= '' and #k <= 24 and out[k] == nil then out[k] = tonumber(v) end
    end
    for k, v in desc:gmatch('(%a[%a%.\'%- ]-)([+-]%d+)%%?') do
        k = k:gsub('^%s+', ''):gsub('%s+$', '')
        if k ~= '' and #k <= 24 and out[k] == nil then out[k] = tonumber(v) end
    end
    return out
end

-- { id, name, short, slots, jobs, level, races, desc, stats } or nil. Cached (item data does not change in a session).
function D.item(id)
    id = tonumber(id)
    if not id or id <= 0 or id >= 65535 then return nil end
    local c = itemCache[id]
    if c ~= nil then return c or nil end
    local r = try(function() return AshitaCore:GetResourceManager():GetItemById(id) end)
    if r == nil then itemCache[id] = false return nil end
    local info = {
        id = id,
        name = text_of(try(function() return r.Name end)),
        short = text_of(try(function() return r.LogNameSingular end)) or text_of(try(function() return r.LogNamePlural end)),
        slots = tonumber(try(function() return r.Slots end)) or 0,
        jobs = tonumber(try(function() return r.Jobs end)) or 0,
        level = tonumber(try(function() return r.Level end)) or 0,
        races = tonumber(try(function() return r.Races end)) or 0,
        desc = text_of(try(function() return r.Description end)),
        skill = tonumber(try(function() return r.Skill end)),
        flags = tonumber(try(function() return r.Flags end)) or 0,     -- bit 0x8000 Rare, 0x4000 Ex (the item panel's badges)
    }
    if info.name == nil then itemCache[id] = false return nil end
    info.stats = D.stats_of(info.desc)
    itemCache[id] = info
    return info
end

function D.reset() itemCache = {}; D.invAt = nil; D.invCache = nil end

-- true when this item (an info table) can be worn in the slot (0..15) by who = { job, lvl, race }. false, why otherwise.
function D.can_wear(info, slot, who)
    if not info then return false, 'unknown item' end
    if info.slots ~= 0 and not has_bit(info.slots, slot) then return false, 'does not go in that slot' end
    who = who or {}
    if who.job and info.jobs ~= 0 and not has_bit(info.jobs, who.job) then return false, (D.JOBS[who.job] or 'this job') .. ' cannot wear it' end
    if who.lvl and info.level > who.lvl then return false, 'needs level ' .. info.level end
    if who.race and who.race >= 1 and who.race <= 8 and info.races ~= 0 and not has_bit(info.races, who.race) then return false, 'your race cannot wear it' end
    return true
end

-- ---------------------------------------------------------------- augments
-- the extra data of an item as a 0-based byte list (Ashita gives a string, a byte table or a cdata array)
local function bytes_of(extra)
    local out, n = {}, 0
    if type(extra) == 'string' then
        for i = 1, #extra do out[i - 1] = extra:byte(i) end
        return out, #extra
    end
    if extra ~= nil then
        for i = 0, 23 do
            local v = try(function() return extra[i] end)
            if type(v) ~= 'number' then break end
            out[i], n = v, i + 1
        end
    end
    return out, n
end
D.bytes_of = bytes_of

local augText
-- install a lookup function(id, value) -> text for augment ids (the addon has no augment name table of its own)
function D.set_augment_text(fn) augText = fn end

-- the augments of an item: { { id = n, val = n, text = 'aug#id:val' or the looked up text }, ... }. Generic augmented gear only
-- (extra byte 0 == 2, then 16 bit entries: the low 11 bits = augment id, the next 5 bits = value - 1, an id of 0 ends the list).
function D.augments(extra)
    local b, n = bytes_of(extra)
    if n < 4 or b[0] ~= 2 then return {} end
    local out = {}
    for i = 2, n - 1, 2 do
        local word = (b[i] or 0) + (b[i + 1] or 0) * 256
        local aid, val = word % 2048, math.floor(word / 2048) % 32
        if aid ~= 0 then
            local text = augText and try(augText, aid, val + 1) or nil
            out[#out + 1] = { id = aid, val = val + 1, text = text or string.format('aug#%d:%d', aid, val + 1) }
        end
    end
    return out
end

local function norm_text(s) return (tostring(s or ''):lower():gsub('%s+', ' '):gsub('^%s+', ''):gsub('%s+$', '')) end

-- does an item with these decoded augments carry every wanted augment? wanted entries: a text, or { id = n, val = n }.
function D.augments_match(have, want)
    if type(want) ~= 'table' or #want == 0 then return true end
    have = have or {}
    for _, w in ipairs(want) do
        local found = false
        for _, h in ipairs(have) do
            if type(w) == 'table' then
                if (w.id == nil or w.id == h.id) and (w.val == nil or w.val == h.val) then found = true break end
            else
                local a, t = norm_text(w), norm_text(h.text)
                if a == t or a == string.format('aug#%d', h.id) or t:find(a, 1, true) then found = true break end
            end
        end
        if not found then return false end
    end
    return true
end

-- ---------------------------------------------------------------- inventory
-- one scan of every bag: { bags = { [bagId] = { max = n, items = { { bag, index, id, count, extra, name } } } }, at = time }
function D.scan(force)
    local nowT = deps.now and deps.now() or os.clock()
    if not force and D.invCache and D.invAt and nowT - D.invAt < (D.CACHE_SECONDS or 0.5) then return D.invCache end
    local inv = try(function() return mm():GetInventory() end)
    local out = { bags = {}, at = nowT, count = 0 }
    if inv == nil then D.invCache, D.invAt = out, nowT return out end
    -- no closure per read in the loop: try(fn, ...) hands the arguments to pcall, field() reads one field
    local getMax, getMax2, getItem = try(field, inv, 'GetContainerCountMax'), try(field, inv, 'GetContainerMax'), try(field, inv, 'GetContainerItem')
    for _, b in ipairs(D.BAGS) do
        local max = getMax and try(getMax, inv, b.id) or getMax2 and try(getMax2, inv, b.id)
        max = tonumber(max) or 0
        local rec = { max = max, items = {}, bag = b }
        for idx = 1, max do                       -- index 0 is gil in the inventory: never an item
            local it = getItem and try(getItem, inv, b.id, idx)
            local id = it and tonumber(try(field, it, 'Id')) or 0
            if id > 0 and id < 65535 then
                local info = D.item(id)
                rec.items[#rec.items + 1] = { bag = b.id, index = idx, id = id, count = tonumber(try(field, it, 'Count')) or 1,
                    extra = try(field, it, 'Extra'), name = info and info.name or nil, info = info }
                out.count = out.count + 1
            end
        end
        out.bags[b.id] = rec
    end
    D.invCache, D.invAt = out, nowT
    return out
end

-- decoded augments of an inventory entry (cached on the entry)
function D.item_augments(entry)
    if entry.aug == nil then entry.aug = D.augments(entry.extra) end
    return entry.aug
end

-- every item named like `name` (case-insensitive, long or short name), optionally in one bag, with the wanted augments.
function D.find(inv, name, opts)
    opts = opts or {}
    local want = norm_text(name)
    local bag = opts.bag ~= nil and D.bag_of(opts.bag) or nil
    local out = {}
    for _, b in ipairs(D.BAGS) do
        local rec = inv.bags[b.id]
        if rec and (not bag or bag.id == b.id) and (not opts.equip_only or b.equip) then
            for _, e in ipairs(rec.items) do
                local info = e.info
                if info and (norm_text(info.name) == want or (info.short and norm_text(info.short) == want)) then
                    if D.augments_match(D.item_augments(e), opts.augments) then out[#out + 1] = e end
                end
            end
        end
    end
    return out
end

-- what you wear now: list of { slot = 0..15, bag, index, id } (empty slots left out)
function D.worn()
    local out = {}
    local inv = try(function() return mm():GetInventory() end)
    if inv == nil then return out end
    for slot = 0, 15 do
        local e = try(function() return inv:GetEquippedItem(slot) end)
        local index = e and tonumber(try(function() return e.Index end)) or 0
        local bag, idx = math.floor(index / 256) % 256, index % 256
        if idx ~= 0 then
            local it = try(function() return inv:GetContainerItem(bag, idx) end)
            local id = it and tonumber(try(function() return it.Id end)) or 0
            if id > 0 and id < 65535 then
                out[#out + 1] = { slot = slot, bag = bag, index = idx, id = id, extra = try(function() return it.Extra end) }
            end
        end
    end
    return out
end

-- who you are now: { name, job, lvl, sub, slvl, race, zone, status, hp, hpp, mp, mpp, tp, sid, idx } or nil
function D.who()
    local ok, out = pcall(function()
        local m = mm()
        local party, player, ent = m:GetParty(), m:GetPlayer(), m:GetEntity()
        if party:GetMemberIsActive(0) ~= 1 then return nil end
        local idx = party:GetMemberTargetIndex(0)
        local w = { name = party:GetMemberName(0), job = player:GetMainJob(), lvl = player:GetMainJobLevel(), sub = player:GetSubJob(),
            slvl = player:GetSubJobLevel(), zone = party:GetMemberZone(0), sid = party:GetMemberServerId(0), idx = idx,
            hp = party:GetMemberHP(0), hpp = party:GetMemberHPPercent(0), mp = party:GetMemberMP(0), mpp = party:GetMemberMPPercent(0),
            tp = party:GetMemberTP(0) }
        w.race = try(function() return ent:GetRace(idx) end)
        w.status = try(function() return ent:GetStatus(idx) end)
        w.buffs = {}
        local list = try(function() return player:GetBuffs() end)
        if list ~= nil then
            for i = 0, 31 do
                local b = tonumber(try(function() return list[i] end))
                if b and b > 0 and b ~= 255 and b ~= 0xFFFF then w.buffs[b] = true end
            end
        end
        return w
    end)
    if not ok then return nil end
    return out
end

function D.job_code(id) return D.JOBS[tonumber(id) or 0] end

return D
