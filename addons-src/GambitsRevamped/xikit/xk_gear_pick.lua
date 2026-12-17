--[[
xk_gear_pick.lua (xikit): the LIGHT version of the FFXI inventory screen for the Gear Editor, one component for the main window (player and mates) and
Squads.

  * the LIST: only GEAR that can go in the clicked slot (an item with equipment slots in the game's item data: no trash, consumables, crystals),
    filtered by the job and level of the one who will wear it, with a toggle to show every owned piece for that slot. Icon and name per row.
  * the DETAILS panel (the game's item panel): icon, name, (Skill) and races, DMG, Delay, the stats the game's own description gives, Lv and jobs,
    Rare / Ex badges, and the description text itself.

PURE half (the tests read it):
  P.is_gear(e) / P.fits(e, slot) / P.filter(entries, slot, who, opts) / P.details(e) / P.job_text(mask) / P.race_text(mask) / P.badges(flags)
  An ENTRY (what a host gives, from the game's item data): { id, name, slots, jobs, level, races, desc, skill, flags, stats = { DEF = 20, ... },
  count, bags, aug = { 'text' } }. slots / jobs / races are the game's bit masks; stats is a map or a list { { label, value } }.
  `who` = { job = job id (WAR 1 ... RUN 22), lvl = level, race = race id }.
DRAW half: Pk = require('xk_gear_pick').new({ imgui, theme, scale, icon, tip, absolute }); Pk.list(spec) / Pk.details(spec)
]]

local P = { VERSION = 1 }

P.JOBS = { 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG', 'SAM', 'NIN', 'DRG', 'SMN', 'BLU', 'COR', 'PUP', 'DNC', 'SCH', 'GEO', 'RUN' }
P.RACES = { [1] = 'Hume M', [2] = 'Hume F', [3] = 'Elvaan M', [4] = 'Elvaan F', [5] = 'Tarutaru M', [6] = 'Tarutaru F', [7] = 'Mithra', [8] = 'Galka' }
P.SKILL = { [1] = 'Hand-to-Hand', [2] = 'Dagger', [3] = 'Sword', [4] = 'Great Sword', [5] = 'Axe', [6] = 'Great Axe', [7] = 'Scythe', [8] = 'Polearm',
    [9] = 'Katana', [10] = 'Great Katana', [11] = 'Club', [12] = 'Staff', [25] = 'Archery', [26] = 'Marksmanship', [27] = 'Throwing' }
P.RARE, P.EX = 0x8000, 0x4000

local function has_bit(mask, n)
    mask = tonumber(mask) or 0
    return math.floor(mask / 2 ^ n) % 2 == 1
end
P.has_bit = has_bit

-- an item you can put on: the game's data gives it equipment slots
function P.is_gear(e) return type(e) == 'table' and (tonumber(e.slots) or 0) ~= 0 end

-- slot = the game's equipment number 0..15
function P.fits(e, slot) return P.is_gear(e) and has_bit(e.slots, slot) end

function P.job_text(mask)
    mask = tonumber(mask) or 0
    if mask == 0 then return 'All jobs' end
    local out = {}
    for id, name in ipairs(P.JOBS) do if has_bit(mask, id) then out[#out + 1] = name end end
    if #out == #P.JOBS then return 'All jobs' end
    return table.concat(out, '/')
end

function P.race_text(mask)
    mask = tonumber(mask) or 0
    local out = {}
    for id = 1, 8 do if has_bit(mask, id) then out[#out + 1] = P.RACES[id] end end
    if mask == 0 or #out == 8 then return 'All races' end
    return table.concat(out, '/')
end

function P.badges(flags)
    flags = tonumber(flags) or 0
    local out = {}
    if math.floor(flags / P.RARE) % 2 == 1 then out[#out + 1] = 'Rare' end
    if math.floor(flags / P.EX) % 2 == 1 then out[#out + 1] = 'Ex' end
    return out
end

-- the stats of an entry as an ordered list { { label, value } }: DEF first, DMG and Delay next, the rest by size
local function stat_pairs(e)
    local out = {}
    local s = e.stats
    if type(s) ~= 'table' then return out end
    if s[1] ~= nil then
        for _, p in ipairs(s) do out[#out + 1] = { label = p.label or p[1], value = p.value or p[2] } end
        return out
    end
    for k, v in pairs(s) do out[#out + 1] = { label = k, value = v } end
    local rank = { DEF = 1, DMG = 2, Delay = 3 }
    table.sort(out, function(a, b)
        local ra, rb = rank[a.label] or 9, rank[b.label] or 9
        if ra ~= rb then return ra < rb end
        local ma, mb = math.abs(tonumber(a.value) or 0), math.abs(tonumber(b.value) or 0)
        if ma ~= mb then return ma > mb end
        return tostring(a.label) < tostring(b.label)
    end)
    return out
end
P.stat_pairs = stat_pairs

-- the gear of one slot for one wearer. opts.all = true: every owned piece of the slot (what the job or level cannot wear is listed too,
-- marked not ok with the reason). Otherwise only what the job, level and race can wear. Returns a new list, highest level first; each element is
-- the entry itself plus ok / why.
function P.filter(entries, slot, who, opts)
    opts = opts or {}
    who = who or {}
    local out = {}
    local needle = opts.search and tostring(opts.search):lower() or ''
    for _, e in ipairs(entries or {}) do
        if P.fits(e, slot) then
            local ok, why = true, nil
            if who.job and (tonumber(e.jobs) or 0) ~= 0 and not has_bit(e.jobs, who.job) then ok, why = false, (P.JOBS[who.job] or 'this job') .. ' cannot wear it' end
            if ok and who.lvl and (tonumber(e.level) or 0) > who.lvl then ok, why = false, 'needs level ' .. tostring(e.level) end
            if ok and who.race and (tonumber(e.races) or 0) ~= 0 and not has_bit(e.races, who.race) then ok, why = false, 'her race cannot wear it' end
            e.ok, e.why = ok, why
            local keep = ok or opts.all == true
            if keep and needle ~= '' and not tostring(e.name or ''):lower():find(needle, 1, true) then keep = false end
            if keep then out[#out + 1] = e end
        end
    end
    table.sort(out, function(a, b)
        if (a.ok == true) ~= (b.ok == true) then return a.ok == true end
        local la, lb = tonumber(a.level) or 0, tonumber(b.level) or 0
        if la ~= lb then return la > lb end
        local x, y = tostring(a.name or ''):lower(), tostring(b.name or ''):lower()
        if x ~= y then return x < y end
        return (a.id or 0) < (b.id or 0)
    end)
    return out
end

-- the item panel as data: { name, badges, kind (the (Skill) line), races, dmg, delay, stats = { { label, value } }, req (Lv and jobs), desc }
function P.details(e)
    if type(e) ~= 'table' then return nil end
    local d = { name = tostring(e.name or ('item ' .. tostring(e.id or '?'))), id = e.id, badges = P.badges(e.flags), stats = {} }
    local skill = P.SKILL[tonumber(e.skill) or -1]
    d.skill = skill and ('(' .. skill .. ')') or nil
    d.races = P.race_text(e.races)
    d.level = tonumber(e.level) or 0
    d.jobs = P.job_text(e.jobs)
    d.req = string.format('Lv.%d %s', d.level, d.jobs)
    for _, p in ipairs(stat_pairs(e)) do
        if p.label == 'DMG' then d.dmg = p.value
        elseif p.label == 'Delay' then d.delay = p.value
        else d.stats[#d.stats + 1] = p end
    end
    d.desc = e.desc and tostring(e.desc) or nil
    -- what the piece does only under a condition (a latent effect), in words
    local okS, S = pcall(require, 'xikit.xk_gear_stats')
    if not (okS and type(S) == 'table') then okS, S = pcall(require, 'xk_gear_stats') end
    d.latent = (okS and type(S) == 'table' and e.id) and S.latent(e.id) or nil
    d.aug = e.aug
    d.count = e.count
    d.bags = e.bags
    d.ok, d.why = e.ok, e.why
    return d
end

-- one line of the stats: 'DEF:20  INT+5'
function P.stat_text(p)
    if p.text then return p.text end
    local v = tonumber(p.value)
    if p.label == 'DEF' or p.label == 'DMG' or p.label == 'Delay' then return string.format('%s:%s', p.label, tostring(p.value)) end
    if v then return string.format('%s%s%d', p.label, v >= 0 and '+' or '', v) end
    return string.format('%s %s', tostring(p.label), tostring(p.value))
end

-- ---------------------------------------------------------------- drawing
function P.new(env)
    local self = {}
    local g = env.imgui
    local function theme() return env.theme and env.theme() or {} end
    local function sc(n) return math.floor(n * (env.scale and env.scale() or 1) + 0.5) end
    local function colored(key, text)
        local t = theme()
        if g.TextColored then g.TextColored(t[key] or t.text or { 1, 1, 1, 1 }, tostring(text)) elseif g.Text then g.Text(tostring(text)) end
    end

    -- the rows: spec = { id, list = { entry }, selected = id | nil, w, h, empty = text, row = px, chosen = entry | nil, confirm = fn,
    -- confirm_w = px }. The row of the chosen piece ends right after its name and `confirm` draws its button there. Returns clicked, hovered.
    function self.list(spec)
        local rows = spec.list or {}
        local size = spec.row or sc(30)
        local clicked, hovered
        local confirmed = false
        local function key_of(e) return tostring(e.id) .. '|' .. table.concat(type(e.aug) == 'table' and e.aug or {}, ',') end
        local function text_w(s)
            if g.CalcTextSize then
                local ok, a = pcall(g.CalcTextSize, s)
                local w = ok and (type(a) == 'table' and (a[1] or a.x) or a)
                if tonumber(w) and tonumber(w) > 0 then return tonumber(w) end
            end
            return #s * 8
        end
        local flags = rawget(_G, 'ImGuiWindowFlags_None') or 0
        local began = g.BeginChild('##xkp_list_' .. tostring(spec.id or ''), { spec.w or 0, spec.h or 0 }, 0, flags)    -- child flags: a NUMBER
        local ok, err = true, nil
        if began ~= false then
            ok, err = pcall(function()
                if #rows == 0 then colored('muted', spec.empty or 'Nothing for this slot.') end
                for i, e in ipairs(rows) do
                    local icon = e.id and env.icon and env.icon(e.id) or nil
                    local drew = false
                    if icon and g.Image then drew = pcall(g.Image, icon.ptr, { size, size }) end
                    if not drew and g.Dummy then g.Dummy({ size, size }) end
                    if g.SameLine then g.SameLine() end
                    local t = theme()
                    local pushed = false
                    if e.ok == false and g.PushStyleColor then
                        local id = rawget(_G, 'ImGuiCol_Text')
                        if id ~= nil then pushed = pcall(g.PushStyleColor, id, t.muted or { 0.5, 0.5, 0.5, 1 }) end
                    end
                    local text = tostring(e.name or '?') .. ((e.count and e.count > 1) and (' x' .. e.count) or '')
                    local here = not confirmed and spec.confirm ~= nil and spec.chosen ~= nil and key_of(spec.chosen) == key_of(e)
                    local width = 0
                    if here and g.GetContentRegionAvail then
                        local a = g.GetContentRegionAvail()
                        local room = (type(a) == 'table' and (a[1] or a.x) or tonumber(a) or 0) - (spec.confirm_w or sc(90))
                        if room > 0 then
                            if text_w(text) > room then
                                while #text > 1 and text_w(text .. '...') > room do text = text:sub(1, -2) end
                                text = text .. '...'
                            end
                            width = math.min(room, text_w(text) + sc(8))
                        end
                    end
                    local label = string.format('%s##xkp_%s_%d', text, tostring(spec.id or ''), i)
                    local okSel, hit = pcall(g.Selectable, label, spec.selected ~= nil and spec.selected == e.id, 0, { width, size })
                    if pushed and g.PopStyleColor then g.PopStyleColor(1) end        -- popped even when the row failed to draw
                    if not okSel then error(hit, 0) end
                    if g.IsItemHovered and g.IsItemHovered() then
                        hovered = e
                        -- no hover box here: it covered the details panel, which shows the same name, level and jobs
                    end
                    if hit then clicked = e end
                    if here then
                        confirmed = true
                        if g.SameLine then g.SameLine() end
                        spec.confirm()
                    end
                end
            end)
        end
        g.EndChild()
        if not ok then error(err, 0) end
        return clicked, hovered
    end

    -- the item panel of one entry. spec = { entry, w, h, id }
    function self.details(spec)
        local d = P.details(spec.entry)
        local flags = rawget(_G, 'ImGuiWindowFlags_None') or 0
        local began = g.BeginChild('##xkp_det_' .. tostring(spec.id or ''), { spec.w or 0, spec.h or 0 }, 0, flags)
        local ok, err = true, nil
        if began ~= false then
            ok, err = pcall(function()
                if not d then colored('muted', 'Pick a piece.') return end
                local size = sc(40)
                local icon = d.id and env.icon and env.icon(d.id) or nil
                local drew = false
                if icon and g.Image then drew = pcall(g.Image, icon.ptr, { size, size }) end
                if not drew and g.Dummy then g.Dummy({ size, size }) end
                if g.SameLine then g.SameLine() end
                colored('gold', d.name)
                for _, b in ipairs(d.badges) do
                    if g.SameLine then g.SameLine() end
                    colored('foe', '[' .. b .. ']')
                end
                if d.skill then colored('secondary', d.skill .. '  ' .. d.races) else colored('secondary', d.races) end
                if d.dmg or d.delay then colored('text', string.format('DMG:%s  Delay:%s', tostring(d.dmg or '-'), tostring(d.delay or '-'))) end
                for _, p in ipairs(d.stats) do colored('text', P.stat_text(p)) end
                if d.latent and #d.latent > 0 then
                    colored('gold', 'Latent effects:')
                    for _, line in ipairs(d.latent) do
                        if g.TextWrapped then g.TextWrapped(line) else colored('secondary', line) end
                    end
                end
                colored('secondary', d.req)
                if d.desc and d.desc ~= '' then
                    if g.TextWrapped then g.TextWrapped(d.desc) else colored('muted', d.desc) end
                end
                if d.aug and #d.aug > 0 then colored('secondary', 'Augments: ' .. table.concat(d.aug, ', ')) end
                if d.count and d.count > 0 then colored('muted', string.format('You own %d%s.', d.count, d.bags and #d.bags > 0 and (' (' .. table.concat(d.bags, ', ') .. ')') or '')) end
                if d.ok == false then colored('bad', tostring(d.why or 'cannot be worn')) end
            end)
        end
        g.EndChild()
        if not ok then error(err, 0) end
        return d
    end

    return self
end

return P
