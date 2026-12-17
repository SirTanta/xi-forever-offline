--[[
xk_gear_modes.lua (xikit): the four gear modes (Offense, Defense, Idle, Casting) in plain words, what each means in a Mote-style GearSwap
file, and the set each value picks right now. PURE: no ImGui, no game.

  M.MODES                    { { name, values, short, play, gs, state, picks = { value -> set name } } ... }
  M.explain(name, value)     the plain-language sentence for one mode and value (the hover text, the help bar and the '?' help)
  M.gs_name(set)             'Engaged.Acc' -> 'sets.engaged.Acc'; 'FastCast' -> 'sets.precast.FC'
  M.resolve(name, value, has) -> { mode, value, set, gs, exists, text, warn }
        has(setName) -> bool says whether the player owns a set with that name; text is 'Offense: Acc -> sets.engaged.Acc', warn says plainly
        when the set does not exist yet
  M.active(modes, ctx, has)  which set is worn now and why: ctx = { engaged, resting, in_town, casting = 'precast'|'midcast'|nil, fired = 'text of a Wear row' }
  M.longest(name)            the longest value text of a mode (a dropdown is sized to it, nothing is cut: 'Normal' never shows as 'Norm')
  M.WIDEST                   the longest text of every dropdown
]]

local M = { VERSION = 1 }

-- the sets each mode value picks, by the names the templates make (gr_gear_lists.lua): Engaged, Engaged.DT, Idle, Idle.DT, Refresh, ...
M.MODES = {
    {
        name = 'Offense', values = { 'Normal', 'Acc', 'DT' }, state = 'state.OffenseMode',
        short = 'Which set you wear while you fight.',
        play = 'Offense picks the engaged set: Normal is your plain fighting set, Acc swaps in accuracy gear, DT swaps in damage taken down gear.',
        gs = 'In a Mote-style GearSwap file this is state.OffenseMode; it chooses between sets.engaged, sets.engaged.Acc and sets.engaged.DT.',
        picks = { Normal = 'Engaged', Acc = 'Engaged.Acc', DT = 'Engaged.DT' },
    },
    {
        name = 'Defense', values = { 'Normal', 'DT' }, state = 'state.DefenseMode',
        short = 'Puts your damage taken set over what you wear.',
        play = 'Defense Normal changes nothing. DT puts your damage taken down set on top while you fight and while you stand, for a hard fight.',
        gs = 'In a Mote-style GearSwap file this is state.DefenseMode (None, Physical, Magical); it adds sets.defense.PDT (here Engaged.DT while you fight, Idle.DT while you stand).',
        picks = { Normal = nil, DT = 'Engaged.DT' },
    },
    {
        name = 'Idle', values = { 'Normal', 'DT', 'Refresh' }, state = 'state.IdleMode',
        short = 'What you wear while you stand around.',
        play = 'Idle picks your standing set: Normal is your plain idle set, DT is a damage taken set for safety, Refresh gives back MP while you rest or wait.',
        gs = 'In a Mote-style GearSwap file this is state.IdleMode; it chooses between sets.idle, sets.idle.DT and sets.idle.Refresh.',
        picks = { Normal = 'Idle', DT = 'Idle.DT', Refresh = 'Refresh' },
    },
    {
        name = 'Casting', values = { 'Normal', 'Macc' }, state = 'state.CastingMode',
        short = 'Which midcast set a spell gets.',
        play = 'Casting picks what you wear while a spell lands: Normal is your usual midcast set, Macc swaps in magic accuracy gear for enfeebling and the like.',
        gs = 'In a Mote-style GearSwap file this is state.CastingMode; it chooses between sets.midcast.Skill and sets.midcast.Skill.Acc (Macc).',
        picks = { Normal = 'FastCast', Macc = 'Midcast.Macc' },
    },
}
M.BY_NAME = {}
for _, m in ipairs(M.MODES) do M.BY_NAME[m.name] = m end

-- the sets of the templates by their GearSwap path
local GS = {
    ['Idle'] = 'sets.idle', ['Idle.DT'] = 'sets.idle.DT', ['Refresh'] = 'sets.idle.Refresh', ['Town'] = 'sets.idle.Town',
    ['Engaged'] = 'sets.engaged', ['Resting'] = 'sets.resting', ['FastCast'] = 'sets.precast.FC', ['WS'] = 'sets.precast.WS',
    ['JA'] = 'sets.precast.JA', ['Preshot'] = 'sets.precast.RA', ['Midshot'] = 'sets.midshot', ['Item'] = 'sets.precast.Item',
    ['Emergency'] = 'sets.engaged.Emergency', ['Midcast.Macc'] = 'sets.midcast.Macc',
}

function M.gs_name(set)
    set = tostring(set or '')
    if GS[set] then return GS[set] end
    local parts = {}
    for seg in set:gmatch('[^%.]+') do parts[#parts + 1] = seg end
    if #parts == 0 then return 'sets' end
    parts[1] = parts[1]:sub(1, 1):lower() .. parts[1]:sub(2)
    return 'sets.' .. table.concat(parts, '.')
end

function M.explain(name, value)
    local m = M.BY_NAME[name]
    if not m then return string.format('%s: a mode from your import. Lines can test it ("Mode: %s = <value>").', tostring(name), tostring(name)) end
    local pick = value and m.picks[value]
    local tail = ''
    if value then
        tail = pick and string.format(' Now %s: it picks the set %s (%s).', value, pick, M.gs_name(pick)) or string.format(' Now %s: it changes no set.', value)
    end
    return m.play .. ' ' .. m.gs .. tail
end

function M.resolve(name, value, has)
    local m = M.BY_NAME[name]
    local out = { mode = name, value = value }
    if not m then
        out.text = string.format('%s: %s', tostring(name), tostring(value))
        return out
    end
    local set = m.picks[value]
    if not set and value ~= 'Normal' and has then      -- a value that comes from one of your own sets
        for _, base in ipairs(({ Offense = { 'Engaged' }, Defense = { 'Engaged', 'Idle', 'Defense' }, Idle = { 'Idle' }, Casting = { 'Midcast' } })[name]) do
            if has(base .. '.' .. tostring(value)) then set = base .. '.' .. tostring(value) break end
        end
    end
    if not set then
        out.text = string.format('%s: %s -> no set of its own', name, tostring(value))
        out.exists = true
        return out
    end
    out.set, out.gs = set, M.gs_name(set)
    out.exists = has == nil or has(set) == true
    out.text = string.format('%s: %s -> %s', name, tostring(value), out.set)
    if not out.exists then out.warn = string.format('You have no set named %s yet, so nothing changes. Make it in the Editor.', set) end
    return out
end

-- which set is worn now and why, from the modes and the moment
function M.active(modes, ctx, has)
    ctx = ctx or {}
    modes = modes or {}
    local function pick(name)
        return M.resolve(name, modes[name] or M.BY_NAME[name].values[1], has)
    end
    local out
    if ctx.casting then
        local r = pick('Casting')
        out = { phase = ctx.casting, set = r.set, gs = r.gs, exists = r.exists,
            why = string.format('%s -> Casting: %s -> %s', ctx.casting == 'precast' and 'Casting a spell (precast)' or 'Casting a spell (midcast)', r.value, r.set or 'no set') }
    elseif ctx.engaged then
        local r = pick('Offense')
        local d = modes.Defense
        out = { phase = 'engaged', set = r.set, gs = r.gs, exists = r.exists, why = string.format('Engaged -> Offense: %s -> %s', r.value, r.set or 'no set') }
        -- a Defense value dresses standing and fighting: it goes on top of the Offense set
        if d and d ~= 'Normal' then
            out.why = out.why .. ' (Defense: ' .. tostring(d) .. ' on top)'
        end
    elseif ctx.resting then
        out = { phase = 'resting', set = 'Resting', gs = M.gs_name('Resting'), exists = has == nil or has('Resting'), why = 'Resting -> Resting' }
    else
        local r = pick('Idle')
        out = { phase = 'idle', set = r.set, gs = r.gs, exists = r.exists, why = string.format('Standing -> Idle: %s -> %s', r.value, r.set or 'no set') }
        if ctx.in_town and (has == nil or has('Town')) then out.set, out.gs, out.why = 'Town', M.gs_name('Town'), 'In town -> Town' end
        local d = modes.Defense
        if d and d ~= 'Normal' then out.why = out.why .. ' (Defense: ' .. tostring(d) .. ' on top)' end
    end
    if ctx.fired and ctx.fired ~= '' then out.why = out.why .. '. The row that fired: ' .. tostring(ctx.fired) end
    return out
end

-- the longest text of a mode's values (a dropdown is as wide as this, never narrower)
function M.longest(name)
    local m = M.BY_NAME[name]
    local best = ''
    for _, v in ipairs(m and m.values or {}) do if #v > #best then best = v end end
    return best
end

M.WIDEST = 'Refresh'
for _, m in ipairs(M.MODES) do local l = M.longest(m.name) if #l > #M.WIDEST then M.WIDEST = l end end

return M
