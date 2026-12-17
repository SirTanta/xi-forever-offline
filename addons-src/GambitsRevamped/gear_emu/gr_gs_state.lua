--[[
gear_emu/gr_gs_state.lua: READ ONLY snapshots of the game for the sandboxed GearSwap Lua: player, pet, world, party, alliance, buffactive,
mobs, items, bag info, recasts. Every read is guarded (a failed read is nil / an empty table, never an error).
The returned tables are plain copies: a Lua can never reach a live Ashita object through them.
]]

local S = {}
local Data, Res, Lib
local deps = {}

function S.init(d, data, res, lib)
    deps = d or {}
    Data, Res, Lib = data, res, lib
end

local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

local function mm() return AshitaCore:GetMemoryManager() end
local function T(t) return Lib.T(t) end

-- ---------------------------------------------------------------- names
local STATUS = { [0] = 'Idle', [1] = 'Engaged', [2] = 'Dead', [3] = 'Dead', [4] = 'Event', [5] = 'Chocobo', [33] = 'Resting', [47] = 'Crafting' }
S.STATUS = STATUS
function S.status_name(n)
    if n == nil then return 'Idle' end
    return STATUS[n] or 'Idle'
end

local SLOT_KEYS = { [0] = 'main', 'sub', 'range', 'ammo', 'head', 'body', 'hands', 'legs', 'feet', 'neck', 'waist', 'left_ear', 'right_ear', 'left_ring', 'right_ring', 'back' }
S.SLOT_KEYS = SLOT_KEYS

-- ---------------------------------------------------------------- buffs
-- the raw buff ids of the player (a list)
function S.buff_ids()
    local ids = {}
    local player = try(function() return mm():GetPlayer() end)
    local list = player and try(function() return player:GetBuffs() end)
    if list ~= nil then
        for i = 0, 31 do
            local b = tonumber(try(function() return list[i] end))
            if b and b > 0 and b ~= 255 and b ~= 0xFFFF then ids[#ids + 1] = b end
        end
    end
    return ids
end

-- buffactive: by name, by lower case name and by id, the value is how many copies are active
function S.buffactive(ids)
    local out = {}
    local res = Res.new()
    for _, id in ipairs(ids or S.buff_ids()) do
        local b = res.buffs[id]
        local name = b and b.en or ('buff ' .. id)
        out[name] = (out[name] or 0) + 1
        out[name:lower()] = out[name]
        out[id] = (out[id] or 0) + 1
    end
    return out
end

-- ---------------------------------------------------------------- vana'diel time (day, time of day): from the real clock
function S.vana()
    local t
    if deps.vana_time then t = deps.vana_time() end
    if not t then
        local now = (deps.epoch and deps.epoch()) or os.time()
        t = (now - 1009810800) * 25
    end
    local day = math.floor(t / 86400)
    local minutes = math.floor(t / 60) % 1440
    local moonCycle = day % 84
    local phase = moonCycle < 42 and (100 - moonCycle * 100 / 42) or ((moonCycle - 42) * 100 / 42)
    return { day = day % 8, minutes = minutes, moon_pct = math.floor(phase + 0.5) }
end

local DAYS = { [0] = { 'Firesday', 'Fire' }, { 'Earthsday', 'Earth' }, { 'Watersday', 'Water' }, { 'Windsday', 'Wind' }, { 'Iceday', 'Ice' },
    { 'Lightningday', 'Lightning' }, { 'Lightsday', 'Light' }, { 'Darksday', 'Dark' } }

-- ---------------------------------------------------------------- the player
local function entity_index()
    local w = Data.who()
    return w and w.idx or nil, w
end

function S.player_raw()
    local w = Data.who()
    if not w then return nil end
    local ids = S.buff_ids()
    local maxhp, maxmp
    local pl = try(function() return mm():GetPlayer() end)
    if pl then
        maxhp = tonumber(try(function() return pl:GetHPMax() end))
        maxmp = tonumber(try(function() return pl:GetMPMax() end))
    end
    if not maxhp and w.hpp and w.hpp > 0 then maxhp = math.floor((w.hp or 0) * 100 / w.hpp + 0.5) end
    if not maxmp and w.mpp and w.mpp > 0 then maxmp = math.floor((w.mp or 0) * 100 / w.mpp + 0.5) end
    return w, ids, maxhp or 0, maxmp or 0
end

-- GearSwap's global `player` (status is the NAME: 'Idle', 'Engaged', 'Resting', 'Dead' ...)
function S.player()
    local w, ids, maxhp, maxmp = S.player_raw()
    if not w then return T({ name = '', status = 'Idle', buffs = T({}), isvalid = false }) end
    local jobs = Res.JOBS
    local equipment = T({})
    for _, e in ipairs(Data.worn()) do
        local key = SLOT_KEYS[e.slot]
        local info = Data.item(e.id)
        if key and info then
            equipment[key] = info.name
            equipment[key .. '_bag'] = e.bag
        end
    end
    local p = T({
        isvalid = true, name = w.name, id = w.sid, index = w.idx, target_index = w.idx, race = w.race,
        main_job = jobs[w.job], main_job_id = w.job, main_job_level = w.lvl, main_job_full = Res.JOB_LONG[w.job],
        sub_job = jobs[w.sub], sub_job_id = w.sub, sub_job_level = w.slvl, sub_job_full = Res.JOB_LONG[w.sub],
        hp = w.hp, mp = w.mp, tp = w.tp, hpp = w.hpp, mpp = w.mpp, max_hp = maxhp, max_mp = maxmp,
        status = S.status_name(w.status), status_id = w.status, buffs = T(ids),
        vitals = T({ hp = w.hp, mp = w.mp, tp = w.tp, hpp = w.hpp, mpp = w.mpp, max_hp = maxhp, max_mp = maxmp }),
        equipment = equipment, skills = T({}), in_combat = w.status == 1,
    })
    return p
end

-- windower.ffxi.get_player(): status is a NUMBER there
function S.get_player()
    local p = S.player()
    if not p.isvalid then return nil end
    local o = T({})
    for k, v in pairs(p) do o[k] = v end
    o.status = p.status_id or 0
    o.isvalid = nil
    o.equipment = nil
    return o
end

-- ---------------------------------------------------------------- mobs
function S.mob_by_index(index)
    index = tonumber(index)
    if not index or index <= 0 then return nil end
    local ent = try(function() return mm():GetEntity() end)
    if not ent then return nil end
    local name = try(function() return ent:GetName(index) end)
    if type(name) ~= 'string' or name == '' then return nil end
    local sid = tonumber(try(function() return ent:GetServerId(index) end)) or 0
    local ty = tonumber(try(function() return ent:GetType(index) end)) or 0
    local dist = tonumber(try(function() return ent:GetDistance(index) end)) or 0
    local who = Data.who()
    local isPlayer = ty == 0
    local isMe = who and who.idx == index
    local m = T({
        id = sid, index = index, name = name, hpp = tonumber(try(function() return ent:GetHPPercent(index) end)) or 0,
        distance = dist, status = tonumber(try(function() return ent:GetStatus(index) end)) or 0,
        x = tonumber(try(function() return ent:GetLocalPositionX(index) end)), y = tonumber(try(function() return ent:GetLocalPositionY(index) end)),
        z = tonumber(try(function() return ent:GetLocalPositionZ(index) end)), race = tonumber(try(function() return ent:GetRace(index) end)),
        is_npc = not isPlayer, spawn_type = ty, claim_id = tonumber(try(function() return ent:GetClaimStatus(index) end)) or 0,
        valid_target = true, in_party = isMe == true, in_alliance = isMe == true, charmed = false, model_size = 1,
    })
    m.type = isMe and 'SELF' or (isPlayer and 'PLAYER' or ((m.claim_id ~= 0 or ty == 2) and 'MONSTER' or 'NPC'))
    return m
end

function S.mob_by_id(id)
    id = tonumber(id)
    if not id then return nil end
    local ent = try(function() return mm():GetEntity() end)
    if not ent then return nil end
    for idx = 1, 2303 do
        local sid = tonumber(try(function() return ent:GetServerId(idx) end)) or 0
        if sid == id then return S.mob_by_index(idx) end
    end
    return nil
end

function S.mob_by_name(name)
    local want = tostring(name or ''):lower()
    local ent = try(function() return mm():GetEntity() end)
    if not ent or want == '' then return nil end
    for idx = 1, 2303 do
        local n = try(function() return ent:GetName(idx) end)
        if type(n) == 'string' and n:lower() == want then return S.mob_by_index(idx) end
    end
    return nil
end

function S.target_index(which)
    local tg = try(function() return mm():GetTarget() end)
    if not tg then return nil end
    which = tostring(which or 't')
    if which == 'me' then local i = entity_index() return i end
    if which == 'st' then return tonumber(try(function() return tg:GetTargetIndex(1) end)) end
    if which == 'bt' then return tonumber(try(function() return tg:GetTargetIndex(0) end)) end    -- best effort: the engaged target
    local sub = try(function() return tg:GetIsSubTargetActive() end)
    local slot = (sub == 1 or sub == true) and 1 or 0
    return tonumber(try(function() return tg:GetTargetIndex(slot) end))
end

function S.mob_by_target(which)
    which = tostring(which or 't')
    if which == 'me' then local i = entity_index() return i and S.mob_by_index(i) or nil end
    local idx = S.target_index(which)
    return idx and idx > 0 and S.mob_by_index(idx) or nil
end

-- the pet (GearSwap's `pet`): { isvalid = false } without one
function S.pet()
    local w = Data.who()
    if not w then return T({ isvalid = false }) end
    local ent = try(function() return mm():GetEntity() end)
    local idx = ent and tonumber(try(function() return ent:GetPetTargetIndex(w.idx) end)) or 0
    if not idx or idx <= 0 then return T({ isvalid = false }) end
    local m = S.mob_by_index(idx)
    if not m then return T({ isvalid = false }) end
    m.isvalid = true
    m.tp = 0
    return m
end

-- ---------------------------------------------------------------- the world
function S.world()
    local w = Data.who()
    local zone = w and w.zone or 0
    local zname
    local z = Res.new().zones
    if z then zname = z[zone] and z[zone].en or nil end
    local v = S.vana()
    local d = DAYS[v.day] or DAYS[0]
    local wid = deps.weather and tonumber(deps.weather()) or 0
    local wt = Res.WEATHER[wid] or Res.WEATHER[0]
    return T({
        zone = zname, area = zname, zone_id = zone, in_mog_house = false, type = Data.in_town(zone) and 'Town' or 'Standard',
        weather = wt[1], weather_id = wid, weather_element = wt[2], real_weather = wt[1], real_weather_element = wt[2],
        day = d[1], day_element = d[2], time = v.minutes, moon_pct = v.moon_pct, moon = v.moon_pct > 50 and 'Full-ish' or 'New-ish',
        conquest = T({}), mog_house = false,
    })
end

-- ---------------------------------------------------------------- party
function S.party_raw()
    local out = {}
    local party = try(function() return mm():GetParty() end)
    if not party then return out end
    for i = 0, 17 do
        if try(function() return party:GetMemberIsActive(i) end) == 1 then
            local idx = tonumber(try(function() return party:GetMemberTargetIndex(i) end)) or 0
            out[#out + 1] = { slot = i, name = try(function() return party:GetMemberName(i) end), id = tonumber(try(function() return party:GetMemberServerId(i) end)),
                index = idx, hp = tonumber(try(function() return party:GetMemberHP(i) end)), hpp = tonumber(try(function() return party:GetMemberHPPercent(i) end)),
                mp = tonumber(try(function() return party:GetMemberMP(i) end)), mpp = tonumber(try(function() return party:GetMemberMPPercent(i) end)),
                tp = tonumber(try(function() return party:GetMemberTP(i) end)), zone = tonumber(try(function() return party:GetMemberZone(i) end)) }
        end
    end
    return out
end

local function member(m)
    local mob = m.index > 0 and S.mob_by_index(m.index) or nil
    return T({ name = m.name, id = m.id, hp = m.hp, hpp = m.hpp, mp = m.mp, mpp = m.mpp, tp = m.tp, zone = m.zone, mob = mob, index = m.index, isvalid = true })
end

-- windower.ffxi.get_party(): p0 .. p5 (party), a10 .. a15, a20 .. a25, and the counts
function S.get_party()
    local out = T({ party1_count = 0, party2_count = 0, party3_count = 0, alliance_count = 0 })
    for _, m in ipairs(S.party_raw()) do
        local s = m.slot
        local key
        if s < 6 then key = 'p' .. s elseif s < 12 then key = 'a1' .. (s - 6) else key = 'a2' .. (s - 12) end
        out[key] = member(m)
        if s < 6 then out.party1_count = out.party1_count + 1 elseif s < 12 then out.party2_count = out.party2_count + 1 else out.party3_count = out.party3_count + 1 end
    end
    out.alliance_count = out.party1_count + out.party2_count + out.party3_count
    return out
end

-- GearSwap's `party` and `alliance` globals
function S.party_globals()
    local list = S.party_raw()
    local party = T({ count = 0, alliance_count = #list })
    local alliance = T({ T({}), T({}), T({}), count = #list })
    for _, m in ipairs(list) do
        local p = member(m)
        if m.slot < 6 then
            party.count = party.count + 1
            party['p' .. m.slot] = p
            party[party.count] = p
            alliance[1][#alliance[1] + 1] = p
        elseif m.slot < 12 then
            alliance[2][#alliance[2] + 1] = p
        else
            alliance[3][#alliance[3] + 1] = p
        end
    end
    return party, alliance
end

-- ---------------------------------------------------------------- items and bags
function S.bag_info(bagId)
    local inv = Data.scan()
    local rec = inv.bags[tonumber(bagId) or -1]
    if not rec then return T({ max = 0, count = 0, enabled = false }) end
    return T({ max = rec.max, count = #rec.items, enabled = rec.max > 0 })
end

-- windower.ffxi.get_items(bag): a list of { id, count, slot, status, bag, extdata }; with no bag, a table of every bag plus `equipment`
function S.get_items(bagId)
    local inv = Data.scan()
    local function bag_list(id)
        local rec = inv.bags[id]
        local out = T({ max = rec and rec.max or 0, count = rec and #rec.items or 0, enabled = rec ~= nil and rec.max > 0 })
        if rec then
            for _, e in ipairs(rec.items) do
                out[e.index] = T({ id = e.id, count = e.count, slot = e.index, bag = id, status = 0, extdata = type(e.extra) == 'string' and e.extra or nil })
            end
        end
        return out
    end
    local function bag_id(v)
        if type(v) == 'number' then return v end
        local b = Data.bag_of(v)
        return b and b.id or nil
    end
    if bagId ~= nil then
        if tostring(bagId):lower() == 'equipment' then
            local eq = T({})
            for _, e in ipairs(Data.worn()) do
                local key = SLOT_KEYS[e.slot]
                if key then eq[key] = e.index eq[key .. '_bag'] = e.bag end
            end
            return eq
        end
        local id = bag_id(bagId)
        return id and bag_list(id) or T({})
    end
    local all = T({})
    for _, b in ipairs(Data.BAGS) do all[b.key] = bag_list(b.id) end
    all.equipment = S.get_items('equipment')
    return all
end

-- ---------------------------------------------------------------- recasts
function S.ability_recasts()
    local out = T({})
    local rc = try(function() return mm():GetRecast() end)
    if not rc then return out end
    for i = 0, 31 do
        local id = tonumber(try(function() return rc:GetAbilityTimerId(i) end))
        local t = tonumber(try(function() return rc:GetAbilityTimer(i) end))
        if id and t and (id ~= 0 or i == 0) then out[id] = t / 60 end
    end
    return out
end

function S.spell_recasts()
    local out = T({})
    local rc = try(function() return mm():GetRecast() end)
    if not rc then return out end
    for id = 1, 1023 do
        local t = tonumber(try(function() return rc:GetSpellTimer(id) end))
        if t and t > 0 then out[id] = t / 60 end
    end
    return out
end

function S.info()
    local w = Data.who()
    return T({ zone = w and w.zone or 0, mog_house = false, logged_in = w ~= nil, name = w and w.name or nil, language = 'english', language_log = 'english' })
end

return S
