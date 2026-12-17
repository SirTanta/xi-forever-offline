--[[
gr_rowsview.lua: what the window shows for the rows the ENGINE runs. Pure Lua 5.1, no ImGui, no sending.

  * The rows are the engine's own: gr_engine_rows.lua is generated (tools/gen_engine_rows_ui.py) from
    core/server/gown_jobs/<JOB>_rows.lua, with each row's ids, tiers, a plain sentence (target, condition) and an action name.
    A tier button opens exactly the engine's tier list of the MATE'S job; live rows come from [gown-status] / [gown-row].
  * Shared engine rows (camp, town, food, rest, guard) are marked `plumbing`: the list hides them unless View > Show engine rows.
  * Choices for the Selected rule editor: actions of the job (the engine's rows, the server's per-mate
    list) by main and sub level, percents 10..90 step 5, targets with Self always first.
  * Live edits: `!gown set <slot> <row> <key> <value>` for a row key, and the rule commands of core/server/gown_rules.lua
    (`!gown rule set|add|move|del ...`) for the action, the target, a literal number, rows taken in or added, and the order.
    The plain text file (R.to_text / R.parse_text) is the saved copy the window reads back on reopen.
]]

local R = {}

R.PCT = {}
for v = 10, 90, 5 do R.PCT[#R.PCT + 1] = v end

-- the tier DATA keys (tiers.Beginner ..., tier=) never change; typed or old words and the new level words both map to them
local TIER_NAME = { beginner = 'Beginner', intermediate = 'Intermediate', advanced = 'Advanced', starter = 'Beginner', standard = 'Intermediate', full = 'Advanced' }
-- the ONE place the level words the player READS are named (Starter / Standard / Full)
R.DISPLAY = { Beginner = 'Starter', Intermediate = 'Standard', Advanced = 'Full' }
local PLUMBING = { camp = true, town = true, food = true, rest = true, guard = true }

local TARGET_LABEL = {
    self = 'Self', foe = 'Foe', foe_party_target = 'Foe', foe_pull_target = 'Foe to pull', foe_extra_aggro = 'Foe on an ally',
    foe_extra_unclaimed = 'Unclaimed foe', foe_any = 'Any foe', foe_nearest = 'Nearest foe', ally_lowest_hp = 'Ally with the lowest HP',
    ally_any = 'Ally', ally_tank = 'Ally tank', ally_healer = 'Ally healer', ally_caster = 'Ally mage', ally_melee = 'Ally melee',
    ally_lowest_mp = 'Ally with the lowest MP', ally_ko = 'Ally knocked out', party_area = 'Party', camp_spot = 'Camp spot', ally_leader = 'The master',
}
R.TARGETS = { 'self', 'ally_tank', 'ally_healer', 'ally_caster', 'ally_any', 'ally_lowest_hp', 'ally_melee', 'party_area', 'foe',
    'foe_extra_aggro', 'foe_extra_unclaimed', 'foe_pull_target', 'camp_spot' }

local function pretty(id)
    id = tostring(id or ''):gsub('_', ' '):lower()
    return (id:gsub('^%l', string.upper))
end
R.pretty = pretty

function R.target_label(id)
    return TARGET_LABEL[id] or pretty(id)
end

-- Self first and always there (it cannot be taken out of the list), then the row's own target, then the rest
function R.target_choices(current)
    local out, seen = { 'self' }, { self = true }
    if current and not seen[current] then out[#out + 1], seen[current] = current, true end
    for _, t in ipairs(R.TARGETS) do
        if not seen[t] then out[#out + 1], seen[t] = t, true end
    end
    return out
end

function R.tier_name(t)
    local k = tostring(t or ''):lower()
    return TIER_NAME[k] or (t and tostring(t)) or nil
end

-- the word the player reads for a tier (data key, lower case or new word in; Starter / Standard / Full out)
function R.tier_label(t)
    local n = R.tier_name(t)
    return n and (R.DISPLAY[n] or n) or nil
end

local S = { E = nil, levels = nil, trusts = nil }

-- deps: { engine = gr_engine_rows table, levels = gr_levels_data, trusts = gr_trust_spells }
function R.init(deps)
    deps = deps or {}
    S.E, S.levels, S.trusts = deps.engine, deps.levels, deps.trusts
    S.ready = deps.ready      -- the ready flags (gr_ready.lua, a copy of the server's xk_ready.lua; an earlier fix); nil = nothing is held back
    S.byId, S.byIdPc = {}, {}
    for job, j in pairs(S.E and S.E.jobs or {}) do
        local m = {}
        for _, r in ipairs(j.rows or {}) do m[r.id] = r end
        S.byId[job] = m
        if j.pc then
            local p = {}
            for _, r in ipairs(j.pc.rows or {}) do p[r.id] = r end
            S.byIdPc[job] = p
        end
    end
    S.shared = {}
    for _, r in ipairs(S.E and S.E.shared or {}) do S.shared[r.id] = r end
end

function R.ready()
    return S.E ~= nil
end

function R.jobs()
    local out = {}
    for job, j in pairs(S.E and S.E.jobs or {}) do if not j.pc_only then out[#out + 1] = job end end   -- pc_only: no squad mate list
    table.sort(out)
    return out
end

-- a row always has a sentence: the job's engine row, a shared engine row, or (an id the data does not know) its words
function R.def_of(job, id)
    job = tostring(job or ''):upper()
    local m = S.byId and S.byId[job]
    local d = (m and m[id]) or (S.shared and S.shared[id])
    if d then return d end
    return { id = id, label = pretty(id), on = true, minLevel = 1, group = 'job', target = 'self', targetText = 'Self',
             conditionSentence = 'Always', actionName = pretty(id), action = { type = id }, keys = {}, fields = {}, tiers = {} }
end

-- the engine's tier list of a job: { name, rows = { def, ... } } (rows in the engine's order); nil when the job has no data
function R.preset(job, _, tier)
    job = tostring(job or ''):upper()
    local j = S.E and S.E.jobs and S.E.jobs[job]
    if not j or j.pc_only then return nil end
    local tn = R.tier_name(tier) or 'Advanced'
    local rows = {}
    local over = j.over and j.over[tn] or {}
    for _, id in ipairs(j.tiers and j.tiers[tn] or {}) do rows[#rows + 1] = over[id] or R.def_of(job, id) end
    return { name = job .. ' ' .. (R.DISPLAY[tn] or tn), job = job, tier = tn, rows = rows }
end

-- the one sentence of what a Rule Set does (pc = your character's set)
function R.desc(job, tier, pc)
    local j = S.E and S.E.jobs and S.E.jobs[tostring(job or ''):upper()]
    local d = j and (pc and j.pc and j.pc.desc or j.desc)
    return d and d[R.tier_name(tier) or 'Advanced'] or nil
end

-- your character's set (the job's `pc` rows) when the job has one
function R.has_pc(job)
    return S.byIdPc ~= nil and S.byIdPc[tostring(job or ''):upper()] ~= nil
end

function R.pc_def(job, id, tier)
    job = tostring(job or ''):upper()
    local j = S.E and S.E.jobs and S.E.jobs[job]
    local over = j and j.pc and j.pc.over and j.pc.over[R.tier_name(tier) or ''] or nil
    local d = (over and over[id]) or (S.byIdPc and S.byIdPc[job] and S.byIdPc[job][id])
    return d or R.def_of(job, id)
end


-- ALL the job's gambits in one list: the union of the Beginner, Intermediate and Advanced ids in engine order (the Advanced order,
-- a lower tier's own row goes right after the row it follows in its tier), each with the lowest tier that holds it (tierOf) and
-- the set of every tier (sets.Beginner[id] = true). pc = your character's set. Cached per job; nil when the job has no data.
local UNION = {}
function R.union(job, pc)
    job = tostring(job or ''):upper()
    local key = (pc and 'pc:' or '') .. job
    if UNION[key] ~= nil then return UNION[key] or nil end
    local j = S.E and S.E.jobs and S.E.jobs[job]
    local src = j and (pc and j.pc or (not pc and not j.pc_only and j)) or nil
    if not src then UNION[key] = false return nil end
    local order, seen = {}, {}
    for _, id in ipairs(src.tiers.Advanced or {}) do if not seen[id] then order[#order + 1], seen[id] = id, true end end
    for _, tn in ipairs({ 'Intermediate', 'Beginner' }) do
        local prev
        for _, id in ipairs(src.tiers[tn] or {}) do
            if not seen[id] then
                local at = 0
                if prev then for i, x in ipairs(order) do if x == prev then at = i end end end
                table.insert(order, at + 1, id)
                seen[id] = true
            end
            prev = id
        end
    end
    local sets, tierOf = {}, {}
    for _, tn in ipairs({ 'Beginner', 'Intermediate', 'Advanced' }) do
        sets[tn] = {}
        for _, id in ipairs(src.tiers[tn] or {}) do
            sets[tn][id] = true
            tierOf[id] = tierOf[id] or tn
        end
    end
    local rows = {}
    for i, id in ipairs(order) do
        local d = pc and R.pc_def(job, id, tierOf[id]) or ((src.over and src.over[tierOf[id]] and src.over[tierOf[id]][id]) or R.def_of(job, id))
        rows[i] = d
    end
    local u = { job = job, ids = order, rows = rows, sets = sets, tierOf = tierOf }
    UNION[key] = u
    return u
end

function R.is_plumbing(def, shared)
    -- (movement is gambit lines) a movement row is a line of the list even where the engine files it under 'guard' (THF line-ups, the Bard's Minuet trip)
    if shared ~= true and def and def.shared ~= true and R.is_movement(def) then return false end
    if def and R.MOVE_SHARED[def.id] == true then return false end   -- the puller's walk to the camp is a movement gambit, not plumbing
    return shared == true or (def and (def.shared == true or PLUMBING[def.group or ''] == true)) or false
end

function R.is_movement(def)
    if type(def) ~= 'table' or type(def.action) ~= 'table' then return false end
    local t = def.action.type
    return t == 'stand' or t == 'move_to' or t == 'stand_at' or t == 'begin_trip' or t == 'end_trip' or t == 'face' or t == 'follow'
end

-- (movement group) EVERY gambit that moves a mate or holds her place: the walks above plus the engine's own `movement` category (engage, hold at camp,
-- the KO keep-fighting and back-off walks). This is what the Movement view of the mate's list shows and counts. It is a view tag only: nothing
-- about how a row runs changes. `shared` rows of the engine's camp group that walk (the puller's trip to the camp) count too.
R.MOVE_SHARED = { camp_pull = true }
function R.is_movement_row(def)
    if type(def) ~= 'table' then return false end
    if R.MOVE_SHARED[def.id] == true then return true end
    return def.cat == 'movement' or R.is_movement(def)
end

-- the movement rows of a job that the engine has but NO tier lists (the Bard's fighters' stand and Minuet trip): a row the ready flags keep off still
-- shows, greyed and OFF with its Coming soon word, so a gambit that exists is never invisible. Rows that are not held back are not offered (a tier
-- left them out on purpose).
function R.locked_movement(job)
    job = tostring(job or ''):upper()
    local j = S.E and S.E.jobs and S.E.jobs[job]
    if not j then return {} end
    local inTier = {}
    for _, tn in ipairs({ 'Beginner', 'Intermediate', 'Advanced' }) do
        for _, id in ipairs(j.tiers and j.tiers[tn] or {}) do inTier[id] = true end
    end
    local out = {}
    for _, r in ipairs(j.rows or {}) do
        if not inTier[r.id] and R.is_movement_row(r) and R.soon(job, r.id) then out[#out + 1] = r end
    end
    return out
end

-- ---------------------------------------------------------------- PLACEMENT (movement is gambit lines that say WHERE to stand)
-- One stand line = ANCHOR + SIDE + YALMS (+ NEXT TO + APART). The words and the numbers are the engine's (core/server/gown_stand.lua ST.describe,
-- ST.checkNumbers; tests/ui/test_movement_lines_ui.py keeps the two equal). Yalms is a numeric dropdown, 0.5 steps from 0.5 to 20, never past the weapon
-- reach of a melee spot or the song reach of a song spot; apart is 1 to 5 in 0.5 steps.
R.PLACE = {
    YALMS_MAX = 20, SONG_REACH = 10,
    ANCHORS = { 'foe', 'tank', 'healer', 'caster', 'sam', 'foe_target' },
    ANCHOR_LABEL = { foe = 'the foe', tank = 'the tank', healer = 'the healer', caster = 'the mages', sam = 'the SAM', foe_target = "the foe's target" },
    ANCHOR_RULE = { foe = 'foe', tank = 'ally_tank', healer = 'ally_healer', caster = 'ally_caster', foe_target = 'ally_foe_target', sam = 'ally_sam' },
    RULE_ANCHOR = { foe = 'foe', ally_tank = 'tank', ally_healer = 'healer', ally_caster = 'caster', ally_foe_target = 'foe_target', ally_sam = 'sam' },
    SIDES = { 'behind', 'front', 'rear_right', 'rear_left', 'flank_right', 'flank_left', 'any_side', 'backline', 'fighters' },
    SIDE_LABEL = { behind = 'Behind', front = 'In front of', rear_right = 'Rear right of', rear_left = 'Rear left of', flank_right = 'Right side of',
                   flank_left = 'Left side of', any_side = 'Beside', backline = "Behind, in the mages' line", fighters = 'Behind, between the fighters' },
    SIDE_WORDS = { behind = 'behind', front = 'in front of', rear_right = 'at the rear right of', rear_left = 'at the rear left of', flank_right = 'at the right side of',
                   flank_left = 'at the left side of', any_side = 'beside' },
    ANGLE_NAME = { [0] = 'front', [180] = 'behind', [90] = 'flank_right', [270] = 'flank_left', [135] = 'rear_right', [225] = 'rear_left' },
    NEXT_TO = { 'tank', 'healer', 'caster', 'melee', 'WHM', 'SCH', 'BLM', 'RDM', 'BRD', 'RNG', 'THF', 'SAM', 'NIN', 'PLD', 'WAR', 'MNK', 'DRK', 'DRG' },
}

local function fmtn(v)
    if v == math.floor(v) then return string.format('%d', v) end
    return (string.format('%.2f', v):gsub('0+$', ''):gsub('%.$', ''))
end

-- the farthest the yalms dropdown goes for these stand args
function R.place_cap(args)
    local cap = R.PLACE.YALMS_MAX
    if type(args) == 'table' then
        if type(args.reach) == 'number' and args.reach < cap then cap = args.reach end
        if args.spot == 'song' and R.PLACE.SONG_REACH < cap then cap = R.PLACE.SONG_REACH end
    end
    return cap
end

function R.place_yalms_choices(cap)
    local out, v = {}, 0.5
    cap = math.min(cap or R.PLACE.YALMS_MAX, R.PLACE.YALMS_MAX)
    while v <= cap + 1e-9 do out[#out + 1] = v v = v + 0.5 end
    return out
end

function R.place_apart_choices()
    local out, v = {}, 1
    while v <= 5 + 1e-9 do out[#out + 1] = v v = v + 0.5 end
    return out
end

-- the side name of a stand's angle (a number of degrees or a name)
function R.place_side(a)
    local ang = a and a.angle
    if type(ang) == 'string' then return ang end
    if type(ang) == 'number' then return R.PLACE.ANGLE_NAME[ang % 360] end
    return nil
end

-- the sentence of a stand line (the same words as ST.describe in gown_stand.lua)
function R.place_sentence(rule, a)
    a = a or {}
    local P = R.PLACE
    local anchor = a.anchor or P.RULE_ANCHOR[rule] or 'foe'
    local who = P.ANCHOR_LABEL[anchor] or 'the foe'
    local side = a.angle
    if side == 'backline' then
        return string.format("Stand %s yalms behind %s, in the mages' line, %s yalms apart", fmtn(a.yalms or a.depth or 9), who, fmtn(a.apart or a.spacing or 2.5))
    elseif side == 'behind_dds' then
        -- the healer and caster home: behind the damage dealers on one side
        return string.format("Stand %s yalms behind the damage dealers, in the mages' line, %s yalms apart", fmtn(a.yalms or 5.5), fmtn(a.apart or 2.5))
    elseif side == 'behind_mages' then
        return string.format('Stand %s yalms behind the mages', fmtn(a.yalms or 1.5))
    elseif side == 'fighters' then
        return string.format('Stand between the fighters, beside %s', who)
    elseif side == 'band' then
        return "Stand in the casters' band, at the healer"
    end
    local name = R.place_side(a)
    local words = name and P.SIDE_WORDS[name] or string.format('at %s degrees from', fmtn(tonumber(side) or 0))
    local out
    if a.yalms ~= nil then out = string.format('Stand %s yalms %s %s', fmtn(a.yalms), words, who) else out = string.format('Stand %s %s', words, who) end
    if a.next_to ~= nil then
        out = out .. ', next to the ' .. tostring(a.next_to)
        if a.apart ~= nil then out = out .. ', ' .. fmtn(a.apart) .. ' yalms apart' end
    end
    return out
end

-- the args after one dropdown changed: field = anchor | side | yalms | next_to | apart, value = the choice (nil next_to = nobody).
-- The numbers always land on the grid and under the cap, whatever the old value was.
function R.place_apply(args, field, value)
    local a = {}
    for k, v in pairs(args or {}) do a[k] = v end
    if field == 'anchor' then a.anchor = value
    elseif field == 'side' then
        a.angle = value
        if value == 'backline' then
            a.yalms = a.yalms or a.depth or 12 a.depth = nil
            a.apart = a.apart or a.spacing or 2.5 a.spacing = nil
        elseif value == 'fighters' then a.yalms = nil a.apart = nil
        end
    elseif field == 'yalms' then a.yalms = value a.depth = nil
    elseif field == 'next_to' then
        a.next_to = value
        if value == nil then a.apart = (a.angle == 'backline') and a.apart or nil elseif a.apart == nil then a.apart = 2 end
    elseif field == 'apart' then a.apart = value a.spacing = nil
    end
    -- onto the grid, under the cap
    local cap = R.place_cap(a)
    if type(a.yalms) == 'number' then
        local v = math.floor(a.yalms * 2 + 0.5) / 2
        if v < 0.5 then v = 0.5 end
        if v > cap then v = math.floor(cap * 2) / 2 end
        a.yalms = v
    end
    if type(a.apart) == 'number' then
        local v = math.floor(a.apart * 2 + 0.5) / 2
        if v < 1 then v = 1 elseif v > 5 then v = 5 end
        a.apart = v
    end
    return a
end

-- (migration) one saved Movement-tab line (S.moves: kind 'move', where, range, when, partner) as a line of the Gambit List: the left half (target,
-- condition) and the right half (a stand, follow or hold action). Returns { target, when, condText, action, actionName, on } or nil + why. The lines the
-- Gambit List has no placement for are not guessed: nil, and the window says how many were left.
local MOVE_WHEN = {
    fighting = { 'self', 'fight_on', 'Fight: in a fight' }, always = { 'self', 'none', 'Self' }, notfighting = { 'self', 'fight_off', 'Fight: not in a fight' },
    foeme = { 'foe', 'none', 'Foe: party target' }, foeother = { 'foe', 'none', 'Foe: party target' },
}
function R.move_line_to_gambit(mv, job)
    if type(mv) ~= 'table' or mv.kind ~= 'move' then return nil, 'not a movement line' end
    local w = MOVE_WHEN[mv.when or 'fighting']
    if w == nil then return nil, 'special conditions' end
    local range = tonumber(mv.range) or 0
    local function yal(v, default)
        v = (v and v > 0) and v or default
        v = math.floor(v * 2 + 0.5) / 2
        if v < 0.5 then v = 0.5 elseif v > 20 then v = 20 end
        return v
    end
    local where = mv.where
    local act
    if where == 'behind_target' then act = { type = 'stand', args = { anchor = 'foe', angle = 'behind', yalms = yal(range, 3), facing = 'toward_target', tolerance = 20 } }
    elseif where == 'behind_partner' then act = { type = 'stand', args = { anchor = 'sam', angle = 'behind', yalms = yal(range, 2), facing = 'from_foe', tolerance = 20 } }
    elseif where == 'flank' then act = { type = 'stand', args = { anchor = 'foe', angle = 'flank_right', yalms = yal(range, 3) } }
    elseif where == 'tank_front' then act = { type = 'stand', args = { anchor = 'foe', angle = 'front', yalms = yal(range, 3), facing = 'toward_target', tolerance = 20 } }
    elseif where == 'backline' then act = { type = 'stand', args = { anchor = 'tank', angle = 'backline', yalms = 12, apart = math.max(1, math.min(5, math.floor((range > 0 and range or 2.5) * 2 + 0.5) / 2)), tolerance = 1.5 } }
    elseif where == 'song_range' then act = { type = 'stand', args = { anchor = 'tank', angle = 'fighters', yalms = 6 } }
    elseif where == 'stay_near' then act = { type = 'follow', args = { yalms = yal(range, 6) } }
    elseif where == 'keep' then act = { type = 'hold', args = { scope = 'offense', away = yal(range, 8), reason = 'keep off the foe' } }
    else return nil, 'no placement for ' .. tostring(where) end
    local name = act.type == 'stand' and R.place_sentence(w[1], act.args)
        or (act.type == 'follow' and ('Follow the master, ' .. fmtn(act.args.yalms) .. ' yalms') or ('Back off the foe, ' .. fmtn(act.args.away) .. ' yalms'))
    return { target = w[1], when = w[2], condText = w[3], action = act, actionName = name, on = mv.on ~= false }
end

-- does a line's action carry a placement (a stand)?
function R.is_stand(action) return type(action) == 'table' and action.type == 'stand' end

-- the group a movement action is listed under in the right list of the Gambit List
local MOVE_TYPES = { stand = true, stand_at = true, move_to = true, follow = true, engage = true, pull_ranged = true, begin_trip = true, end_trip = true, face = true }
function R.is_move_action(a) return type(a) == 'table' and MOVE_TYPES[a.type] == true end

-- the ready-made placements every mate can pick from (a start: the dropdowns under the list change every part of it). Melee spots carry their reach.
function R.place_presets(job)
    job = tostring(job or ''):upper()
    local melee = { THF = 3.5, SAM = 3, NIN = 3, PLD = 3, WAR = 3, MNK = 3, DRK = 3, DRG = 3.5 }
    local out = {}
    local function add(args) out[#out + 1] = { label = R.place_sentence(R.PLACE.ANCHOR_RULE[args.anchor], args), action = { type = 'stand', args = args } } end
    if melee[job] then
        local reach = melee[job]
        add({ anchor = 'foe', angle = 'behind', yalms = 2.5, facing = 'toward_target', tolerance = 25, reach = reach, arrive = 1, axis = true })
        add({ anchor = 'foe', angle = 'rear_right', yalms = 2.5, facing = 'toward_target', tolerance = 25, reach = reach })
        add({ anchor = 'foe', angle = 'rear_left', yalms = 2.5, facing = 'toward_target', tolerance = 25, reach = reach })
        add({ anchor = 'foe', angle = 'front', yalms = 2.5, facing = 'toward_target', tolerance = 20, reach = reach })
        add({ anchor = 'tank', angle = 'behind', yalms = 1.5, facing = 'from_foe', tolerance = 20, reach = reach, arrive = 1, axis = true })
    else
        add({ anchor = 'tank', angle = 'backline', yalms = (job == 'BRD') and 6 or 11, apart = 2.5, tolerance = 1.5, spot = (job == 'BRD') and 'song' or nil })
        add({ anchor = 'tank', angle = 'behind', yalms = 10, next_to = 'healer', apart = 2, facing = 'from_foe', tolerance = 20 })
        add({ anchor = 'foe', angle = 'flank_right', yalms = 12 })
        add({ anchor = 'foe', angle = 'behind', yalms = 3, facing = 'toward_target', tolerance = 20 })
    end
    out[#out + 1] = { label = 'Follow the master, 6 yalms', action = { type = 'follow', args = { yalms = 6 } } }
    return out
end

-- what one row shows: { id, on, order, def, targetText, sentence, actionName, plumbing, movement }
-- the ready flags: the entry of the flag table that keeps this row of this job off ("Coming soon"), or nil. Never raises.
-- `lane` is 'mate' (the mate list, the default) or 'pc' (the player's own list): a flag narrowed to the mate lane (xk_ready.lua R.LANES) does not hold 'pc'
function R.soon(job, id, lane)
    local D = S.ready
    if type(D) ~= 'table' or type(D.row_soon) ~= 'function' then return nil end
    local ok, e = pcall(D.row_soon, job and tostring(job):upper() or nil, id, lane or 'mate')
    return ok and e or nil
end

-- the word shown on a greyed row and in its tip
function R.soon_word()
    return (type(S.ready) == 'table' and S.ready.WORD) or 'Coming soon'
end

function R.view(st, mate, edits)
    local out = {}
    if type(st) ~= 'table' then return out end
    edits = edits or {}
    local job = st.job or (mate and mate.job)
    for _, r in ipairs(st.rows or {}) do
        local def = r.def or R.def_of(job, r.id)   -- r.def: one of her own rows (R.custom_def)
        local e = edits[r.id] or {}
        local target = e.target or def.target or 'self'
        local act = e.action or def.action
        local soon = R.soon(job, r.src or r.id)      -- a copy of a not-ready row stays not ready
        out[#out + 1] = {
            soon = soon, id = r.id, on = r.on and not soon, order = r.order, minLevel = r.minLevel or def.minLevel, shared = r.shared, group = r.group or def.group,
            def = def, target = target, targetText = e.target and R.target_label(e.target) or def.targetText or R.target_label(target),
            sentence = def.conditionSentence or 'Always', action = act, actionName = e.actionName or def.actionName or pretty(r.id),
            label = def.label or pretty(r.id), pos = def.pos, plumbing = R.is_plumbing(def, r.shared), movement = R.is_movement_row(def),
        }
        local v = out[#out]
        v.line = (v.sentence == 'Always') and v.targetText or (v.targetText .. ': ' .. v.sentence)   -- the pill text, made once
    end
    return out
end

-- ---------------------------------------------------------------- the Selected rule editor's choices
local function norm(name) return (tostring(name or ''):lower():gsub('[^%w]', '')) end

-- validTargets from spell_list.sql (c138d1c6), group 1, same level filter as gr_spells.
-- Keys are normalized spell IDs, not translated labels. 4 = enemy, 3 and 129 are friendly.
-- sing_foe is also used for single friendly spells, so the action type alone is insufficient.
local SONG_TARGETS = {
    advancingmarch = 129, adventurersdirge = 129, archersprelude = 129, armyspaeon = 129, armyspaeonii = 129,
    armyspaeoniii = 129, armyspaeoniv = 129, armyspaeonv = 129, battlefieldelegy = 4, bewitchingetude = 3,
    blademadrigal = 129, carnageelegy = 4, chocobomazurka = 129, darkcarol = 129, darkthrenody = 4, dextrousetude = 3,
    dragonfoemambo = 129, earthcarol = 129, earththrenody = 4, enchantingetude = 3, firecarol = 129, firethrenody = 4,
    foelullaby = 4, foerequiem = 4, foerequiemii = 4, foerequiemiii = 4, foerequiemiv = 4, foerequiemv = 4,
    foerequiemvi = 4, foesirvente = 129, fowlaubade = 129, goblingavotte = 129, goddessshymnus = 129,
    goldcapriccio = 129, herbpastoral = 129, herculeanetude = 3, hordelullaby = 4, huntersprelude = 129,
    icecarol = 129, icethrenody = 4, knightsminne = 129, knightsminneii = 129, knightsminneiii = 129,
    knightsminneiv = 129, learnedetude = 3, lightningcarol = 129, lightningthrenody = 4, lightcarol = 129,
    lightthrenody = 4, logicaletude = 3, magesballad = 129, magesballadii = 129, magicfinale = 4, maidensvirelai = 4,
    puppetsoperetta = 129, quicketude = 3, raptormazurka = 129, sageetude = 3, scopsoperetta = 129,
    sheepfoemambo = 129, shiningfantasia = 129, sinewyetude = 3, spiritedetude = 3, swiftetude = 3,
    swordmadrigal = 129, uncannyetude = 3, valorminuet = 129, valorminuetii = 129, valorminuetiii = 129,
    valorminuetiv = 129, victorymarch = 129, vitaletude = 3, vivaciousetude = 3, wardinground = 129, watercarol = 129,
    waterthrenody = 4, windcarol = 129, windthrenody = 4,
}
function R.song_pair_reason(target, action)
    if not action or not tostring(target):match('^foe') then return nil end
    local a = action.args or {}
    local why = 'This song cannot target a foe. Choose a friendly target or an enemy song.'
    if action.type == 'song' or action.type == 'song_one' then return why end
    if action.type ~= 'sing_foe' and action.type ~= 'cast_spell' and action.type ~= 'sing_song' then return nil end
    for _, id in ipairs(a.spells or { a.spell or a.song }) do
        local mask = SONG_TARGETS[norm(id)]
        if mask and mask ~= 4 then return why end
    end
end

local function level_of(job, name)
    local L = S.levels and S.levels[tostring(job or ''):upper()]
    return L and L[norm(name)] or nil
end
R.level_of = level_of

local NAME_ARG = { song = 'song', cast_spell = 'spell', use_ability = 'ability', cast_family = 'family', weapon_skill = 'ws',
    sing_song = 'song', sing_foe = 'song' }

-- may the mate use it: by main level, or by the sub job and its level (a name the level data does not know passes)
local function usable(a, mate, rowSub)
    local arg = NAME_ARG[a.type]
    local nm = arg and a.args and a.args[arg]
    if type(nm) == 'table' then nm = nm[1] end
    if nm and S.trusts and S.trusts[tostring(nm):upper()] then return false end
    local lvl, slvl = tonumber(mate.level) or 99, tonumber(mate.subLevel) or 0
    if rowSub then
        return mate.sub ~= nil and tostring(mate.sub):upper() == tostring(rowSub):upper()
    end
    if not nm or a.type == 'cast_family' or a.type == 'weapon_skill' then return true end
    local need = level_of(mate.job, nm)
    if need == nil or need <= lvl then return true end
    local sneed = mate.sub and level_of(mate.sub, nm)
    return sneed ~= nil and sneed <= slvl
end

R.usable = usable

-- the items a mate can use from the player's inventory: { key, name } (mirror of gown_rows.lua R.ITEMS / R.ITEM_ORDER)
R.USE_ITEMS = { { 'POTION', 'Potion' }, { 'HI_POTION', 'Hi-Potion' }, { 'X_POTION', 'X-Potion' }, { 'ETHER', 'Ether' }, { 'HI_ETHER', 'Hi-Ether' },
    { 'ELIXIR', 'Elixir' }, { 'REMEDY', 'Remedy' }, { 'ECHO_DROPS', 'Echo Drops' }, { 'ANTIDOTE', 'Antidote' }, { 'EYE_DROPS', 'Eye Drops' },
    { 'HOLY_WATER', 'Holy Water' } }

local JOB_ID = {}
for i, j in ipairs({ 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG', 'SAM', 'NIN', 'DRG', 'SMN', 'BLU', 'COR', 'PUP', 'DNC', 'SCH', 'GEO', 'RUN' }) do JOB_ID[j] = i end
function R.spells()
    if S.spells == nil then
        local ok, list = pcall(require, 'gr_spells')
        S.spells = (ok and type(list) == 'table') and list or {}
    end
    return S.spells
end

-- every weapon skill by name (gr_ws_data.lua, generated from the server's own data): per job, by weapon type
function R.ws_data()
    if S.wsData == nil then
        local ok, d = pcall(require, 'gr_ws_data')
        S.wsData = (ok and type(d) == 'table') and d or false
    end
    return S.wsData or nil
end

-- every job ability and blood pact (gr_abilities.lua, tools/gen_ability_picker.py), with a job line or without
function R.abilities()
    if S.abilities == nil then
        local ok, list = pcall(require, 'gr_abilities')
        S.abilities = (ok and type(list) == 'table') and list or {}
    end
    return S.abilities
end

-- every action the mate's job can run: { key, label, action, level, sub } (key = the label). Engine rows of the job first,
-- then the server's per-mate list (cat: spells / jas) when it is loaded.
function R.action_choices(mate, cat)
    local out, seen = {}, {}
    local function add(label, a, level, sub)
        if not label or seen[label] then return end
        seen[label] = true
        out[#out + 1] = { key = label, label = label, action = a, level = level or 1, sub = sub }
    end
    local job = tostring(mate.job or ''):upper()
    local j = S.E and S.E.jobs and S.E.jobs[job]
    for _, r in ipairs(j and j.rows or {}) do
        local a = r.action or {}
        if a.type ~= 'wait' and a.type ~= 'publish_hate' and a.type ~= 'say' and usable(a, mate, r.sub)
            and (tonumber(r.minLevel) or 1) <= (tonumber(mate.level) or 99) then
            if R.is_movement(r) then
                -- (movement is gambit lines) the job's own movement actions are offered as they ship: a stand is a full placement sentence; the Bard's
                -- trip phase stays with its row
                local args = {}
                for k, v in pairs(a.args or {}) do if k ~= 'phase' then args[k] = v end end
                if a.type ~= 'begin_trip' and a.type ~= 'end_trip' then add(r.actionName, { type = a.type, args = args }, r.minLevel, r.sub) end
            elseif a.type ~= 'hold' then
                add(r.actionName, a, r.minLevel, r.sub)
            end
        end
    end
    for _, pr in ipairs(R.place_presets(job)) do add(pr.label, pr.action, 1, nil) end
    local function title(n) return (tostring(n):gsub('_', ' '):lower():gsub('(%a)([%w]*)', function(f, rest) return f:upper() .. rest end)) end
    -- (every spell must be in the Gambits) the add-on's own full list, so it never depends on the server's list arriving.
    -- A Bard's own songs come as her song rows above.
    local lvl = tonumber(mate.level) or 99
    local slvl = tonumber(mate.subLevel) or math.floor(lvl / 2)
    local main, sub = JOB_ID[job], JOB_ID[tostring(mate.sub or ''):upper()]
    for _, sp in ipairs(R.spells()) do
        local name, text, song, lv = sp[1], sp[2], sp[3], sp.lv
        local byMain = main and lv[main] and lv[main] <= lvl
        local bySub = sub and lv[sub] and lv[sub] <= slvl
        if (byMain or bySub) and not (song and job == 'BRD') and not seen[text] then
            add('Cast ' .. text, { type = 'cast_spell', args = { spell = name } }, byMain and lv[main] or lv[sub], (not byMain) and mate.sub or nil)
            seen['spell:' .. name] = true
        end
    end
    for _, sp in ipairs(cat and cat.spells or {}) do
        if sp.name and not (S.trusts and S.trusts[sp.name]) and not seen['spell:' .. sp.name] then
            add('Cast ' .. title(sp.name), { type = 'cast_spell', args = { spell = sp.name } }, sp.level, sp.sub and mate.sub or nil)
        end
    end
    -- every ability her main or sub job has at its level; a two-hour (level 0) on the main job only
    for _, ab in ipairs(R.abilities()) do
        local name, text, id, need = ab[1], ab[2], ab[3], ab[4]
        local byMain = main == id and need <= lvl
        local bySub = sub == id and need > 0 and need <= slvl
        if byMain or bySub then
            local a = ab.pact and { type = 'pet_blood_pact', args = { kind = ab.pact, pact = name } } or { type = 'use_ability', args = { ability = name } }
            add(text, a, need, (not byMain) and mate.sub or nil)
        end
    end
    for _, ja in ipairs(cat and cat.jas or {}) do
        if ja.name then add(title(ja.name), { type = 'use_ability', args = { ability = ja.name } }, ja.level, ja.sub and mate.sub or nil) end
    end
    -- items from the player's inventory (the engine's use_item, gown_rows.lua R.ITEMS): 'Use: Potion' ... (the same names; a test keeps them in step)
    for _, it in ipairs(R.USE_ITEMS) do add('Use: ' .. it[2], { type = 'use_item', args = { item = it[1] } }, 1) end
    table.sort(out, function(a, b) return a.label < b.label end)
    -- every weapon skill of every weapon type the job can use, after the sorted lines and in the data's order (weapon type, then skill
    -- level). The engine's `ws_use_<name>` fires one only when the weapon in her hand and her skill allow it.
    local W = R.ws_data()
    for _, e in ipairs(W and W.jobs[job] or {}) do
        local key, need = e[1], e[2]
        local before = #out
        add(W.label(key), { type = 'ws_use_' .. key, args = {} }, 1)
        if #out > before then out[#out].weapon, out[#out].need = W.ws[key].type, need end
    end
    return out
end

-- the numbers of a row the editor offers (generated: { key|arg, label, value, pct, live, step }), with edits applied
function R.fields(def, overKeys, literals)
    local out = {}
    for _, f in ipairs(def and def.fields or {}) do
        local c = {}
        for k, v in pairs(f) do c[k] = v end
        if c.key and overKeys and overKeys[c.key] ~= nil then c.value = overKeys[c.key] end
        for _, lit in ipairs(literals or {}) do if c.arg and lit.arg == c.arg then c.value = lit.value end end
        c.step = c.step or (c.pct and 5 or 1)
        out[#out + 1] = c
    end
    return out
end

-- ---------------------------------------------------------------- the plain text Rule Set file (docs/GAMBIT_TEXT_FORMAT.md, id form)
local function argtext(args, sep, enc)
    local ks = {}
    for k in pairs(args or {}) do ks[#ks + 1] = k end
    table.sort(ks)
    local parts = {}
    for _, k in ipairs(ks) do
        local v = args[k]
        if type(v) == 'table' then
            local p = {}
            for _, x in ipairs(v) do p[#p + 1] = enc and enc(x) or tostring(x) end
            v = table.concat(p, '|') .. (#p == 1 and '|' or '')      -- 'x|' stays a list of one (a bare word is not a list to the engine)
        elseif enc then
            v = enc(v)
        end
        parts[#parts + 1] = k .. '=' .. tostring(v)
    end
    return table.concat(parts, sep or ', ')
end

local function idform(id, args)
    local a = argtext(args)
    return a ~= '' and (id .. '(' .. a .. ')') or id
end
R.idform = idform

-- one value in a command word (no spaces: anything but letters, digits and _ @ . - : + is written %XX; gown_rules.lua decodes it)
local function enc(v)
    if type(v) == 'number' then
        if v == math.floor(v) then return string.format('%d', v) end
        return (string.format('%.4f', v):gsub('0+$', ''):gsub('%.$', ''))
    end
    if type(v) == 'boolean' then return v and 'true' or 'false' end
    return (tostring(v):gsub('[^%w_@%.%-:+]', function(c) return string.format('%%%02X', c:byte()) end))
end
R.enc = enc

-- the command form of an id with arguments: id(k=v,k=v), values encoded
function R.cmd_id(id, args)
    local a = argtext(args, ',', enc)
    return a ~= '' and (tostring(id) .. '(' .. a .. ')') or tostring(id)
end

-- the tier to name in `like(row=<id>)` for `def`: nil when every tier runs the same row; else a tier that runs exactly this def (its variant),
-- for the plain def a tier with no variant of it
function R.like_tier(job, id, def)
    local j = S.E and S.E.jobs and S.E.jobs[tostring(job or ''):upper()]
    if not j or not j.over then return nil end
    local differs, found = false, nil
    for _, tn in ipairs({ 'Advanced', 'Intermediate', 'Beginner' }) do
        local variant = j.over[tn] and j.over[tn][id]
        if variant then differs = true end
        for _, x in ipairs(j.tiers and j.tiers[tn] or {}) do
            if x == id and not found and ((variant and variant == def) or (not variant and def == R.def_of(job, id))) then found = tn end
        end
    end
    return differs and found or nil
end

-- the targets an action takes on that job, a set of rule names; nil = the engine's table has no such action
function R.reach(job, kind)
    local j = S.E and S.E.jobs and S.E.jobs[tostring(job or ''):upper()]
    local words = j and j.reach and j.reach[kind or '']
    if not words then return nil end
    local set = {}
    for w in words:gmatch('%S+') do set[w] = true end
    return set
end

function R.def_tier(job, id, tier)
    local j = S.E and S.E.jobs and S.E.jobs[tostring(job or ''):upper()]
    return (tier and j and j.over and j.over[tier] and j.over[tier][id]) or R.def_of(job, id)
end

-- `like` (the picker's lines of the job's own gambits): the command and the file carry `like(row=<id>)`, which the engine (gown_rules.lua) reads as
-- that shipped row's own action, whole. `over` = the numbers changed on top of it.
function R.like_args(a)
    local args = { row = a.like }
    for k, v in pairs(a.over or {}) do args[k] = v end
    return args
end
function R.act_cmd(a)
    if a.like then return R.cmd_id('like', R.like_args(a)) end
    return R.cmd_id(a.type, a.args)
end

-- the action table of `like(row=id, <numbers>)` and the row it names
function R.like_action(job, args)
    local d = R.def_tier(job, args and args.row, args and args.tier)
    local a = { type = d.action and d.action.type, args = {}, like = d.id, over = {} }
    for k, v in pairs(d.action and d.action.args or {}) do a.args[k] = v end
    for k, v in pairs(args or {}) do
        if k == 'tier' then a.over[k] = v elseif k ~= 'row' then a.args[k], a.over[k] = v, v end
    end
    return a, d
end

-- the words of a row's condition half, as the list shows them
function R.line_text(def)
    local sentence, target = def.conditionSentence or 'Always', def.targetText or R.target_label(def.target or 'self')
    return (sentence == 'Always' or sentence == '') and target or (target .. ': ' .. sentence)
end

-- an action with the editor's literal numbers folded into its arguments (the stand primitive's angle, yalms ...)
function R.with_literals(a, literals)
    if not literals or #literals == 0 then return a end
    local out = { type = a and a.type, args = {}, like = a and a.like, over = {} }
    for k, v in pairs(a and a.args or {}) do out.args[k] = v end
    for k, v in pairs(a and a.over or {}) do out.over[k] = v end
    for _, lit in ipairs(literals) do out.args[lit.arg], out.over[lit.arg] = lit.value, lit.value end
    return out
end

-- a short name for an action the generated data has no name for
-- the songs by name (the same words as tools/gen_engine_rows_ui.py SONG_TEXT)
R.SONG_TEXT = {
    MARCH = 'Victory March (Advancing before 60)', BALLAD = "Mage's Ballad II (Ballad before 55)", BALLAD1 = "Mage's Ballad",
    MINUET = 'Valor Minuet (best)', MADRIGAL = 'Blade Madrigal (Sword before 51)', PAEON = "Army's Paeon (best)", MINNE = "Knight's Minne (best)",
}
function R.action_name(a)
    if type(a) ~= 'table' then return '?' end
    local args = a.args or {}
    local function title(n)
        local name = tostring(n):gsub('_', ' '):lower():gsub('(%a)([%w]*)', function(f, rest) return f:upper() .. rest end)
        return (name:gsub(' [IiVvXx]+$', string.upper))
    end
    if a.type == 'sing_foe' and type(args.spells) == 'table' and #args.spells == 1 then
        local name = tostring(args.spells[1])
        local song = S.byId and S.byId.BRD and S.byId.BRD['song_' .. name:lower()]
        return (song and song.actionName) or ('Sing ' .. title(name))
    end
    if args.spell then return 'Cast ' .. title(args.spell) end
    if args.family then return 'Cast ' .. title(args.family) .. ' (best)' end
    if args.ability then return title(args.ability) end
    if args.song then
        local song = R.SONG_TEXT[args.song] or title(args.song)
        return (a.type == 'song_one' and 'Pianissimo: ' or 'Sing ') .. song
    end
    if args.ws then return 'Weapon skill ' .. title(args.ws) end
    local named = type(a.type) == 'string' and a.type:match('^ws_use_(.+)$')
    if named then
        local W = R.ws_data()
        return (W and W.label(named)) or ('WS: ' .. title(named))
    end
    return pretty(a.type)
end

-- id(k=v,...) -> id, args (tolerant: nil when it is not an id form). Values: numbers, true/false, a|b lists, words (%XX decoded)
local function value(raw)
    local function one(x)
        x = x:gsub('^%s+', ''):gsub('%s+$', ''):gsub('%%(%x%x)', function(h) return string.char(tonumber(h, 16)) end)
        if x == 'true' then return true elseif x == 'false' then return false end
        if x:find('^[%-%d%.]+$') and tonumber(x) then return tonumber(x) end
        return x
    end
    if raw:find('|', 1, true) then
        local t = {}
        for p in raw:gmatch('[^|]+') do t[#t + 1] = one(p) end
        return t
    end
    return one(raw)
end

function R.parse_id(text)
    text = tostring(text or ''):gsub('^%s+', ''):gsub('%s+$', '')
    local id, inner = text:match('^([%a_][%w_]*)%s*%((.*)%)$')
    if not id then
        id = text:match('^([%a_][%w_]*)$')
        return id, id and {} or nil
    end
    local args = {}
    for part in (inner .. ','):gmatch('([^,]*),') do
        local k, v = part:match('^%s*([%a_][%w_]*)%s*=%s*(.-)%s*$')
        if k then args[k] = value(v) end
    end
    return id, args
end

-- the row the engine reports for one of HER OWN rows ([gown-rule] custom=1): a copy of the row it came from, with her words
function R.custom_def(job, rule)
    local base = rule.src and R.def_of(job, rule.src) or nil
    local d = {}
    for k, v in pairs(base or {}) do d[k] = v end
    d.id = rule.id
    local tid = R.parse_id(rule.target)
    local aid, aargs = R.parse_id(rule.action)
    d.target = tid or d.target or 'self'
    d.targetText = R.target_label(d.target)
    if aid then d.action = { type = aid, args = aargs } end
    local same = base and base.action and aid == base.action.type
    if same and (aid == 'sing_foe' or aid == 'cast_spell') then
        same = R.act_cmd(base.action) == R.act_cmd(d.action)
    end
    d.actionName = (same and base.actionName) or R.action_name(d.action)
    if aid == 'like' then
        local a, src = R.like_action(job, aargs)
        d.action, d.actionName = a, src.actionName
    end
    local taken = rule.src ~= nil and rule.src == rule.id
    d.label = base and (tostring(base.label) .. (taken and '' or ' (your copy)')) or ('Your gambit: ' .. d.actionName)
    if not base then
        local w = tostring(rule.when or 'none')
        d.conditionSentence = w == 'none' and 'Always' or ('When ' .. (w:gsub(';', ' and '):gsub('_', ' ')))
    end
    d.custom, d.src, d.fields, d.keys, d.tiers = not taken, rule.src, base and base.fields or {}, base and base.keys or {}, {}
    d.minLevel = rule.level or d.minLevel or 1
    return d
end

-- the text of a whole Rule Set: header + one ## block per row. rows: { def, on, edit = { target, action, keys, literals }, from, when }
-- meta.revision / meta.saved / meta.applied: the engine's edit revision this file matches, when it was written (os.time), and whether the
-- engine confirmed it (the window reads these back on reopen). Literal numbers go into the do: line (the engine reads them there).
function R.to_text(meta, rows)
    local L = {
        '# Gambit file written by the /gambit window (GambitsRevamped). Plain text, docs/GAMBIT_TEXT_FORMAT.md (id form).',
        '# With Apply live on, Save sends the changes to the engine (!gown rule ...); revision = the edit revision the engine confirmed.',
    }
    local savedText = type(meta.saved) == 'number' and os.date('%Y-%m-%d %H:%M', meta.saved) or meta.saved
    if meta.revision then L[#L + 1] = '# revision: ' .. tostring(meta.revision) end
    if savedText then L[#L + 1] = '# saved: ' .. tostring(savedText) end
    if meta.notLive then L[#L + 1] = '# not-live-edits: ' .. tostring(meta.notLive) end
    for _, v in ipairs({
        '---', 'format: 1', 'kind: preset', 'job: ' .. tostring(meta.job), 'tier: ' .. tostring(meta.tier or 'Advanced'),
        'name: ' .. tostring(meta.name or ('My ' .. tostring(meta.job))), 'source: editor',
        'revision: ' .. tostring(meta.revision or 0), 'saved: ' .. tostring(meta.saved or 0), 'applied: ' .. (meta.applied and 'yes' or 'no'),
    }) do L[#L + 1] = v end
    if meta.base then L[#L + 1] = 'base: ' .. tostring(meta.base) end
    L[#L + 1] = '---'
    L[#L + 1] = ''
    for i, row in ipairs(rows) do
        local d, e = row.def or {}, row.edit or {}
        L[#L + 1] = string.format('## %d. %s  (row, source: editor, %s)', i, tostring(d.id), row.on == false and 'off' or 'on')
        L[#L + 1] = 'label: ' .. (tostring(d.label or d.id):gsub('[\r\n]', ' '))
        if row.from then L[#L + 1] = 'from: ' .. tostring(row.from) end
        local target = tostring(e.target or d.target or 'self')
        if target == 'never_use' then target = 'self' end      -- 'Never Use' is the window's word for a line on herself
        L[#L + 1] = 'target: ' .. target
        if row.when then
            local w = tostring(row.when)
            if w == 'none' then L[#L + 1] = 'when: none'
            else L[#L + 1] = 'when: ' .. (w:gsub('^!', 'not '):gsub(';!', ' and not '):gsub(';', ' and ')) end
        else
            L[#L + 1] = '# when: ' .. tostring(d.conditionSentence or 'Always')
        end
        local a = R.with_literals(e.action or d.action or { type = 'wait' }, e.literals)
        L[#L + 1] = 'do: ' .. (a.like and idform('like', R.like_args(a)) or idform(a.type, a.args))
        local keys = {}
        for k, v in pairs(d.keys or {}) do keys[k] = v end
        for k, v in pairs(e.keys or {}) do keys[k] = v end
        local ks = {}
        for k, v in pairs(keys) do ks[#ks + 1] = k .. ' ' .. tostring(v) end
        table.sort(ks)
        if #ks > 0 then L[#L + 1] = 'set: ' .. table.concat(ks, ', ') end
        if (d.minLevel or 1) > 1 then L[#L + 1] = 'level: ' .. tostring(d.minLevel) end
        L[#L + 1] = ''
    end
    return table.concat(L, '\r\n')
end

-- read back a file to_text wrote: { revision, saved, notLive, on = { [id] = bool }, ids = { id... } } (nil for no text)
function R.read_saved(text)
    if type(text) ~= 'string' or text == '' then return nil end
    local info = { revision = 0, on = {}, ids = {}, notLive = 0 }
    for line in (text .. '\n'):gmatch('([^\n]*)\n') do
        line = line:gsub('\r$', '')
        local rev = line:match('^# revision: (%d+)')
        if rev then info.revision = tonumber(rev) end
        local at = line:match('^# saved: (.+)$')
        if at then info.saved = at end
        local nl = line:match('^# not%-live%-edits: (%d+)')
        if nl then info.notLive = tonumber(nl) end
        local id, state = line:match('^## %d+%. (%S+)  %(row, source: editor, (%a+)%)')
        if id then
            info.ids[#info.ids + 1] = id
            info.on[id] = state ~= 'off'
        end
    end
    return info
end

-- does a saved file differ from what the engine runs? engOn = { [id] = bool } of the engine's rows (nil: the engine runs none)
function R.saved_differs(info, engOn)
    if not info then return false end
    if not engOn then return true end
    if (info.notLive or 0) > 0 then return true end
    for _, id in ipairs(info.ids) do
        if (engOn[id] == true) ~= (info.on[id] == true) then return true end
    end
    return false
end

-- a file written by R.to_text (or by hand, id form) -> { meta = { k = v }, rows = { { id, on, target, action, keys, from, label, when } } }
function R.parse_text(text)
    local out, cur, head = { meta = {}, rows = {} }, nil, false
    text = tostring(text or ''):gsub('^\239\187\191', '')
    for line in (text .. '\n'):gmatch('([^\n]*)\n') do
        local s = line:gsub('\r$', ''):gsub('^%s+', ''):gsub('%s+$', '')
        if s == '---' then
            head = not head
        elseif s:sub(1, 2) == '##' then
            local id = s:match('^##%s*%d*%.?%s*([%a][%w_]*)')
            local tail = (s:match('%((.-)%)%s*$') or ''):lower()
            cur = id and { id = id, on = not tail:find('%f[%a]off%f[%A]'), keys = {} } or nil
            if cur then out.rows[#out.rows + 1] = cur end
        elseif s ~= '' and s:sub(1, 1) ~= '#' then
            local k, v = s:match('^([%a][%w _]-)%s*:%s*(.-)%s*$')
            if k then
                k = k:lower()
                if not cur then out.meta[k] = v
                elseif k == 'target' then cur.target = R.parse_id(v)
                elseif k == 'do' then
                    local id, args = R.parse_id(v)
                    if id then cur.action = { type = id, args = args } end
                elseif k == 'set' then
                    for kk, vv in v:gmatch('([%a_][%w_]*)%s+([%-%d%.]+)') do cur.keys[kk] = tonumber(vv) end
                elseif k == 'from' then cur.from = v
                elseif k == 'label' then cur.label = v
                elseif k == 'when' then cur.when = v
                elseif k == 'on' then cur.on = v:lower() ~= 'no' and v:lower() ~= 'false' end
            end
        end
    end
    return out
end

return R
