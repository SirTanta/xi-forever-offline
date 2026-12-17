--[[
gear_emu/gr_gs_res.lua: the Windower-shaped `res` tables (res.spells, res.job_abilities, res.weapon_skills, res.items, res.buffs, res.jobs,
res.slots, res.bags, res.elements, res.skills, res.statuses, res.weather, res.zones, res.races), built lazily from Ashita's resource manager.

The field names follow the documented Windower resource shape (id, en, enl, prefix, type, skill, element, mp_cost, cast_time, recast_id,
targets, jobs, level, slots, ...). A field the game data does not carry stays nil (a Lua then reads nil, never an error).
Every game read is guarded. The tables are real tables (pairs() works) with the T{} methods (:with, :filter, :map, ...).
]]

local R = {}
local Lib

local deps = {}
function R.init(d, lib)
    deps = d or {}
    Lib = lib
    R.cache = {}
end

local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

local function rm() return AshitaCore:GetResourceManager() end

local function text_of(t)
    if type(t) == 'string' then return t end
    if t == nil then return nil end
    local v = try(function() return t[1] end)
    if type(v) ~= 'string' or v == '' then v = try(function() return t[0] end) end
    if type(v) == 'string' and v ~= '' then return v end
    return nil
end

local function T(t) return Lib.T(t) end

-- ---------------------------------------------------------------- fixed tables (data, not game reads)
R.ELEMENTS = { [0] = 'Fire', 'Ice', 'Wind', 'Earth', 'Lightning', 'Water', 'Light', 'Dark' }
R.SKILLS = { [1] = 'Hand-to-Hand', [2] = 'Dagger', [3] = 'Sword', [4] = 'Great Sword', [5] = 'Axe', [6] = 'Great Axe', [7] = 'Scythe', [8] = 'Polearm',
    [9] = 'Katana', [10] = 'Great Katana', [11] = 'Club', [12] = 'Staff', [25] = 'Archery', [26] = 'Marksmanship', [27] = 'Throwing', [28] = 'Guard',
    [29] = 'Evasion', [30] = 'Shield', [31] = 'Parrying', [32] = 'Divine Magic', [33] = 'Healing Magic', [34] = 'Enhancing Magic', [35] = 'Enfeebling Magic',
    [36] = 'Elemental Magic', [37] = 'Dark Magic', [38] = 'Summoning Magic', [39] = 'Ninjutsu', [40] = 'Singing', [41] = 'Stringed Instrument',
    [42] = 'Wind Instrument', [43] = 'Blue Magic', [44] = 'Geomancy', [45] = 'Handbell' }
-- skill ids follow the Windower resource numbering (Divine 32, Healing 33 ... Handbell 45); gr_gear_flow.lua's own table differs by one for
-- some entries (an open item in docs/design/GEARSWAP_COMPAT.md G.5): the spell table below uses THIS numbering
R.JOBS = { 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG', 'SAM', 'NIN', 'DRG', 'SMN', 'BLU', 'COR', 'PUP', 'DNC', 'SCH',
    'GEO', 'RUN' }
R.JOB_LONG = { 'Warrior', 'Monk', 'White Mage', 'Black Mage', 'Red Mage', 'Thief', 'Paladin', 'Dark Knight', 'Beastmaster', 'Bard', 'Ranger', 'Samurai',
    'Ninja', 'Dragoon', 'Summoner', 'Blue Mage', 'Corsair', 'Puppetmaster', 'Dancer', 'Scholar', 'Geomancer', 'Rune Fencer' }
R.SLOT_NAMES = { [0] = 'Main', 'Sub', 'Range', 'Ammo', 'Head', 'Body', 'Hands', 'Legs', 'Feet', 'Neck', 'Waist', 'Left Ear', 'Right Ear', 'Left Ring', 'Right Ring', 'Back' }
R.BAG_NAMES = { [0] = 'Inventory', 'Safe', 'Storage', 'Temporary', 'Locker', 'Satchel', 'Sack', 'Case', 'Wardrobe', 'Safe 2', 'Wardrobe 2', 'Wardrobe 3',
    'Wardrobe 4', 'Wardrobe 5', 'Wardrobe 6', 'Wardrobe 7', 'Wardrobe 8' }
R.EQUIP_BAGS = { [0] = true, [8] = true, [10] = true, [11] = true, [12] = true, [13] = true, [14] = true, [15] = true, [16] = true }
R.STATUSES = { [0] = 'Idle', [1] = 'Engaged', [2] = 'Dead', [3] = 'Engaged dead', [4] = 'Event', [5] = 'Chocobo', [33] = 'Resting', [47] = 'Crafting' }
R.WEATHER = { [0] = { 'Clear', 'None' }, { 'Sunshine', 'Light' }, { 'Clouds', 'Dark' }, { 'Fog', 'Dark' }, { 'Fire', 'Fire' }, { 'Fire x2', 'Fire' }, { 'Water', 'Water' },
    { 'Water x2', 'Water' }, { 'Earth', 'Earth' }, { 'Earth x2', 'Earth' }, { 'Wind', 'Wind' }, { 'Wind x2', 'Wind' }, { 'Ice', 'Ice' }, { 'Ice x2', 'Ice' },
    { 'Thunder', 'Lightning' }, { 'Thunder x2', 'Lightning' }, { 'Light', 'Light' }, { 'Light x2', 'Light' }, { 'Dark', 'Dark' }, { 'Dark x2', 'Dark' } }
R.RACES = { 'Hume M', 'Hume F', 'Elvaan M', 'Elvaan F', 'Tarutaru M', 'Tarutaru F', 'Mithra', 'Galka' }

-- a small fallback of common buff names for when the game string table is not readable (id -> name)
R.BUFF_FALLBACK = { [0] = 'KO', [1] = 'Weakness', [2] = 'Sleep', [3] = 'Poison', [4] = 'Paralysis', [5] = 'Blindness', [6] = 'Silence', [7] = 'Petrification',
    [8] = 'Disease', [9] = 'Curse', [10] = 'Stun', [11] = 'Bind', [12] = 'Weight', [13] = 'Slow', [14] = 'Charm', [15] = 'Doom', [16] = 'Amnesia', [17] = 'Charm',
    [18] = 'Gradual Petrification', [19] = 'Sleep', [20] = 'Curse', [21] = 'Addle', [22] = 'Intimidate', [23] = 'Kaustra', [28] = 'Terror', [29] = 'Mute',
    [30] = 'Bane', [31] = 'Plague', [33] = 'Haste', [34] = 'Blaze Spikes', [35] = 'Ice Spikes', [36] = 'Blink', [37] = 'Stoneskin', [38] = 'Shock Spikes',
    [39] = 'Aquaveil', [40] = 'Protect', [41] = 'Shell', [42] = 'Regen', [43] = 'Refresh', [44] = 'Mighty Strikes', [45] = 'Boost', [46] = 'Hundred Fists',
    [47] = 'Manafont', [48] = 'Chainspell', [49] = 'Perfect Dodge', [50] = 'Invincible', [51] = 'Blood Weapon', [52] = 'Soul Voice', [53] = 'Eagle Eye Shot',
    [54] = 'Meikyo Shisui', [55] = 'Astral Flow', [56] = 'Berserk', [57] = 'Defender', [58] = 'Aggressor', [59] = 'Focus', [60] = 'Dodge', [61] = 'Counterstance',
    [62] = 'Sentinel', [63] = 'Souleater', [64] = 'Last Resort', [65] = 'Sneak Attack', [66] = 'Copy Image', [67] = 'Third Eye', [68] = 'Warcry', [69] = 'Invisible',
    [70] = 'Deodorize', [71] = 'Sneak', [91] = 'Reraise', [93] = 'Flee', [94] = 'Utsusemi', [95] = 'Protect', [113] = 'Reive Mark', [143] = 'Medicine',
    [149] = 'Dia', [150] = 'Bio', [177] = 'Elvorseal', [178] = 'Signet', [183] = 'Sanction', [186] = 'Commitment', [187] = 'Food', [251] = 'Dedication',
    [256] = 'Utsusemi: Ichi', [444] = 'Copy Image' }
R.BUFF_FALLBACK[17] = 'Charm'

-- ---------------------------------------------------------------- builders (one per res.<name>)
local B = {}

local function spell_type(skill, tp)
    local byType = { [1] = 'WhiteMagic', [2] = 'BlackMagic', [3] = 'SummonerPact', [4] = 'Ninjutsu', [5] = 'BardSong', [6] = 'BlueMagic', [7] = 'Geomancy', [8] = 'Trust' }
    if byType[tp] then return byType[tp] end
    if skill == 32 or skill == 33 or skill == 34 then return 'WhiteMagic' end
    if skill == 35 or skill == 36 or skill == 37 then return 'BlackMagic' end
    if skill == 38 then return 'SummonerPact' end
    if skill == 39 then return 'Ninjutsu' end
    if skill == 40 or skill == 41 or skill == 42 then return 'BardSong' end
    if skill == 43 then return 'BlueMagic' end
    if skill == 44 then return 'Geomancy' end
    return 'WhiteMagic'
end

local PREFIX = { WhiteMagic = '/magic', BlackMagic = '/magic', SummonerPact = '/magic', Ninjutsu = '/ninjutsu', BardSong = '/song', BlueMagic = '/magic',
    Geomancy = '/magic', Trust = '/magic' }

function R.spell_entry(id, r)
    local name = text_of(try(function() return r.Name end))
    if not name or name == '' then return nil end
    local skill = tonumber(try(function() return r.Skill end))
    local tp = tonumber(try(function() return r.Type end))
    local ty = spell_type(skill, tp)
    local el = tonumber(try(function() return r.Element end))
    local ct = tonumber(try(function() return r.CastTime end))
    local rc = tonumber(try(function() return r.RecastDelay end))
    return {
        id = id, en = name, enl = name:lower(), english = name, name = name, prefix = PREFIX[ty] or '/magic', type = ty, skill = skill,
        element = el, mp_cost = tonumber(try(function() return r.ManaCost end)), cast_time = ct and ct / 4 or nil,
        recast = rc and rc / 4 or nil, recast_id = tonumber(try(function() return r.RecastId end)) or id,
        targets = tonumber(try(function() return r.Targets end)), range = tonumber(try(function() return r.Range end)),
        tp_cost = 0,
    }
end

function B.spells()
    local out = T({})
    for id = 1, 1023 do
        local r = try(function() return rm():GetSpellById(id) end)
        if r ~= nil then
            local e = R.spell_entry(id, r)
            if e then out[id] = T(e) end
        end
    end
    return out
end

function R.ability_entry(id, r, kind)
    local name = text_of(try(function() return r.Name end))
    if not name or name == '' then return nil end
    return { id = id, en = name, enl = name:lower(), english = name, name = name, prefix = kind == 'ws' and '/weaponskill' or '/jobability',
        type = kind == 'ws' and 'WeaponSkill' or 'JobAbility', skill = tonumber(try(function() return r.Skill end)),
        element = tonumber(try(function() return r.Element end)), targets = tonumber(try(function() return r.Targets end)),
        mp_cost = tonumber(try(function() return r.ManaCost end)), tp_cost = tonumber(try(function() return r.TPCost end)),
        recast_id = tonumber(try(function() return r.RecastTimerId end)) or tonumber(try(function() return r.RecastId end)) or id }
end

function B.weapon_skills()
    local out = T({})
    for id = 1, 255 do
        local r = try(function() return rm():GetAbilityById(id) end)
        if r ~= nil then
            local e = R.ability_entry(id, r, 'ws')
            if e then out[id] = T(e) end
        end
    end
    return out
end

function B.job_abilities()
    local out = T({})
    for id = 1, 700 do
        local r = try(function() return rm():GetAbilityById(0x200 + id) end)
        if r ~= nil then
            local e = R.ability_entry(id, r, 'ja')
            if e then out[id] = T(e) end
        end
    end
    return out
end

function B.buffs()
    local out = T({})
    for id = 0, 640 do
        local name = text_of(try(function() return rm():GetString('statusnames', id) end)) or R.BUFF_FALLBACK[id]
        if name and name ~= '' then out[id] = T({ id = id, en = name, enl = name:lower(), name = name }) end
    end
    return out
end

function B.jobs()
    local out = T({})
    for i, s in ipairs(R.JOBS) do out[i] = T({ id = i, ens = s, en = R.JOB_LONG[i], english = R.JOB_LONG[i], short = s }) end
    out[0] = T({ id = 0, ens = 'NON', en = 'None', english = 'None', short = 'NON' })
    return out
end

function B.slots()
    local out = T({})
    for i = 0, 15 do out[i] = T({ id = i, en = R.SLOT_NAMES[i], english = R.SLOT_NAMES[i] }) end
    return out
end

function B.bags()
    local out = T({})
    for i = 0, 16 do
        out[i] = T({ id = i, en = R.BAG_NAMES[i], english = R.BAG_NAMES[i], command = R.BAG_NAMES[i]:lower():gsub(' ', ''), equippable = R.EQUIP_BAGS[i] == true })
    end
    return out
end

function B.elements()
    local out = T({})
    for i = 0, 7 do out[i] = T({ id = i, en = R.ELEMENTS[i], english = R.ELEMENTS[i], name = R.ELEMENTS[i] }) end
    return out
end

function B.skills()
    local out = T({})
    for i, n in pairs(R.SKILLS) do out[i] = T({ id = i, en = n, english = n }) end
    return out
end

function B.statuses()
    local out = T({})
    for i, n in pairs(R.STATUSES) do out[i] = T({ id = i, en = n, english = n }) end
    return out
end

function B.weather()
    local out = T({})
    for i, w in pairs(R.WEATHER) do out[i] = T({ id = i, en = w[1], english = w[1], element = w[2] }) end
    return out
end

function B.races()
    local out = T({})
    for i, n in ipairs(R.RACES) do out[i] = T({ id = i, en = n, english = n }) end
    return out
end

-- zones: lazy by id (a full scan is never needed)
function B.zones()
    return setmetatable(T({}), { __index = function(t, id)
        if type(id) ~= 'number' then return Lib.TABLE_EXTRAS[id] end
        local name = text_of(try(function() return rm():GetString('zones.names', id) end))
        local e = T({ id = id, en = name or ('Zone ' .. id), english = name or ('Zone ' .. id), name = name or ('Zone ' .. id) })
        rawset(t, id, e)
        return e
    end })
end

-- items: lazy by id; a name search (res.items:with('en', name)) builds a name index once
function B.items()
    local Data = deps.data
    local byName
    local function entry(id)
        local info = Data and Data.item(id)
        if not info then return nil end
        local slots = info.slots
        local cat = 'Armor'
        if slots ~= 0 and (slots % 16) ~= 0 then cat = 'Weapon' end        -- main, sub, range, ammo bits
        return T({ id = id, en = info.name, enl = (info.short or info.name):lower(), english = info.name, name = info.name, jobs = info.jobs,
            level = info.level, slots = info.slots, races = info.races, description = info.desc, category = cat })
    end
    local tbl = T({})
    local meta = { __index = function(t, k)
        if type(k) == 'number' then
            local e = entry(k)
            if e then rawset(t, k, e) end
            return e
        end
        if k == 'with' then
            return function(self, key, value)
                if key == 'id' then return self[value] end
                if not byName then
                    local function build()
                        local idx = {}
                        for id = 1, 40000 do
                            local info = Data and Data.item(id)
                            if info and info.name then
                                local n = info.name:lower()
                                if not idx[n] then idx[n] = id end
                                if info.short and not idx[info.short:lower()] then idx[info.short:lower()] = id end
                            end
                        end
                        return idx
                    end
                    byName = deps.suspend and deps.suspend(build) or build()
                end
                if (key == 'en' or key == 'enl' or key == 'name' or key == 'english') and type(value) == 'string' then
                    local id = byName[value:lower()]
                    return id and self[id] or nil
                end
                return nil
            end
        end
        return Lib.TABLE_EXTRAS[k]
    end }
    return setmetatable(tbl, meta)
end

local ROOT_META = { __index = function(t, k)
    local b = B[k]
    if not b then return nil end
    local v = deps.suspend and deps.suspend(b) or b()
    rawset(t, k, v)
    return v
end }

-- a fresh res for one loaded file (the tables are shared: they are read only data)
function R.new()
    R.cache = R.cache or {}
    local shared = R.cache.root
    if not shared then
        shared = setmetatable({}, ROOT_META)
        R.cache.root = shared
    end
    return shared
end

-- name lookups used by the host (not the sandbox)
function R.find_spell(name)
    local sp = R.new().spells
    local want = tostring(name or ''):lower()
    for _, s in pairs(sp) do if s.enl == want then return s end end
    return nil
end

function R.buff_name(id)
    local b = R.new().buffs[id]
    return b and b.en or nil
end

return R
