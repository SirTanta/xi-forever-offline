--[[
gr_gear_ui.lua: the Gear tab of the Player view (Gear Gambits UI). Loaded only when the feature flag is ON (Options > Experimental).

The tab is the SHARED xikit component (xikit/xk_gear_panel.lua) with this adapter over the player's gear data. Two sub-tabs:
  LIVE    what is worn now as the in-game 4 x 4 grid with icons, the four modes (Offense, Defense, Idle, Casting) with their plain explanation, the
          Mote / GearSwap word and the set each one picks, which set is active and why, warnings. A mode changed here takes effect at once.
  EDITOR  the set list and its toolbar (NEW, Clear, Undo clear, Templates, Import, Export, GearSwap), the grid of the selected set, the inventory
          picker and the item details as slide-in panels (the machinery of the Gambit editor, xikit/xk_slide.lua), Save, Undo and Wear.
There is no Gear Gambit List here any more: gear lines are `Wear: <set>` rows of the main Gambit list (gr_gear_rows.lua).

Nothing here equips unless you press Wear (or the pipeline does it for a real action). Never moves, faces, targets or engages.
]]

local UI = { VERSION = 1 }

local Gear, Ed, U, M, Items
local ST = { dr = nil, status = nil, confirm = nil, warnAt = -100, warn = {}, warnKey = nil, rects = {}, texts = {}, record = false, ui = {},
    imp = nil, fail = nil, lastTab = 0 }
UI._ST = ST

-- ---------------------------------------------------------------- setup
function UI.attach(gear, editor, ui)
    Gear, Ed, U = gear, editor, ui
    M = Gear.modules()
    Items = M and M.items
end

local function g() return U.imgui() end
local function now() return Gear and Gear.clock and Gear.clock() or os.clock() end
local function theme() return Ed.theme or {} end

local function say(text) ST.status = { text = text, at = now() } end

local function lh() local gg = g() return gg.GetTextLineHeight and gg.GetTextLineHeight() or U.s(16) end

-- ---------------------------------------------------------------- modes (the Mote-style switches)
-- name -> its values, first = the default. A mode somebody added (an import) keeps its values in modes['@values:<name>'].
UI.MODES = {
    { 'Offense', { 'Normal', 'Acc', 'DT' }, 'How you fight: Normal, Acc (accuracy) or DT (damage taken down).' },
    { 'Defense', { 'Normal', 'DT' }, 'DT puts on your damage taken set where the list asks for it.' },
    { 'Idle', { 'Normal', 'DT', 'Refresh' }, 'What you wear while you stand around.' },
    { 'Casting', { 'Normal', 'Macc' }, 'Macc puts on your magic accuracy gear for enfeebling and the like.' },
    -- the accuracy level: Mid or High tries "<set>.Mid" / "<set>.High" for fighting, weapon skills and casts (Engaged.High, WS.High,
    -- Midcast.High...) and falls back to the plain set when you have no such set
    { 'Accuracy', { 'Normal', 'Mid', 'High' }, 'Mid or High wears <set>.Mid or <set>.High (Engaged.High, WS.High...) for fighting, weapon skills and casts, when you made one; else the plain set.' },
}

local function mode_list(d)
    local out, seen = {}, {}
    local options = d.list and d.list.mode_options or {}           -- an import brings its own modes and their options
    local function values_of(name, default)
        local o = options[name]
        if type(o) == 'table' and #o > 0 then
            local v = {}
            for i, x in ipairs(o) do v[i] = tostring(x) end
            return v
        end
        return default
    end
    -- a set of your own named "<Group>.<Mode>" is one more value of that dropdown: Engaged.X (Offense, Defense), Idle.X (Idle,
    -- Defense), Midcast.X (Casting, when X is not a kind of magic)
    local GROUPS = { Offense = { 'engaged' }, Defense = { 'engaged', 'idle', 'defense' }, Idle = { 'idle' }, Casting = { 'midcast' } }
    local KINDS = { cure = true, healing = true, enhancing = true, enfeebling = true, elemental = true, dark = true, divine = true, singing = true,
        ninjutsu = true, blue = true, summoning = true, macc = true, town = true, acc = true, mid = true, high = true, dw = true }
    local LEVELS = { mid = true, high = true, dw = true }      -- Engaged.High, Engaged.DW: the Accuracy and dual wield sets, not values of their own
    local function with_sets(name, values)
        local groups = GROUPS[name]
        if not groups then return values end
        local v, have, own = {}, {}, {}
        for i, x in ipairs(values) do v[i] = x have[x:lower()] = true end
        for n in pairs(d.sets or {}) do
            local group, m = tostring(n):match('^([^%.]+)%.([^%.]+)$')
            group = group and group:lower()
            local skip = m and (name == 'Casting' and (KINDS[m:lower()] or m:find(' magic', 1, true))) or (m and (m:lower() == 'town' or LEVELS[m:lower()] or (name == 'Defense' and m:lower() == 'acc')))
            for _, grp in ipairs(groups) do
                if group == grp and not skip and not have[m:lower()] then own[#own + 1] = m have[m:lower()] = true end
            end
        end
        table.sort(own)
        for _, m in ipairs(own) do v[#v + 1] = m end
        return v
    end
    for _, m in ipairs(UI.MODES) do out[#out + 1] = { name = m[1], values = with_sets(m[1], values_of(m[1], m[2])), tip = m[3] } seen[m[1]] = true end
    local extra, queued = {}, {}
    for k in pairs(d.modes or {}) do
        if type(k) == 'string' and k:sub(1, 1) ~= '@' and not seen[k] and not queued[k] then queued[k] = true extra[#extra + 1] = k end
    end
    for k in pairs(options) do
        if type(k) == 'string' and not seen[k] and not queued[k] then queued[k] = true extra[#extra + 1] = k end
    end
    table.sort(extra)
    for _, k in ipairs(extra) do
        local values = values_of(k, nil)
        if not values then values = { tostring(d.modes[k] or 'Normal') } end
        out[#out + 1] = { name = k, values = values, tip = 'A mode from your import.' }
    end
    return out
end
UI.mode_list = mode_list

-- every mode gets its first value once, so a line "Mode: Offense = Normal" can fire (an unset mode cannot be read)
local function ensure_modes(d)
    local who = tostring(d)
    if ST.modesKey == who then return end
    ST.modesKey = who
    local changed = false
    for _, m in ipairs(mode_list(d)) do
        if d.modes[m.name] == nil then d.modes[m.name] = m.values[1] changed = true end
    end
    if changed then Gear.save() end
end

-- ---------------------------------------------------------------- warnings (cached for a second)
-- { { text, set = name | nil, level } }: every set of the job is checked against your bags, then the sets a Wear row names that you have not made
local function collect_warnings(d)
    local sig = 0
    for n, set in pairs(d.sets) do sig = sig + M.sets.slot_count(set) + #n end
    local refs = UI.wear_refs and UI.wear_refs(d) or {}
    local key = tostring(d) .. ':' .. sig .. ':' .. #refs
    if now() - ST.warnAt < 1.0 and ST.warnKey == key then return ST.warn end
    local out = {}
    local who = M.data.who()
    for _, n in ipairs(M.sets.set_names(d)) do
        local set = M.sets.resolve(d, n)
        if set then
            local first
            for _, w in ipairs(Items.validate(set, { who = who })) do
                if w.level == 'bad' then first = w break end
                first = first or w
            end
            if first then out[#out + 1] = { text = n .. ': ' .. first.text, set = n, level = first.level } end
        end
    end
    for _, n in ipairs(refs) do
        if not M.sets.resolve(d, n) then out[#out + 1] = { text = 'The set ' .. n .. ' is missing (a Wear row names it)', set = n, level = 'warn' } end
    end
    ST.warn, ST.warnAt, ST.warnKey = out, now(), key
    return out
end
UI.collect_warnings = collect_warnings

-- the sets the Wear rows of the main list name
function UI.wear_refs(d) return M.rows.refs(Gear.wear_rows()) end

-- ---------------------------------------------------------------- small widgets
local function at(x, y) g().SetCursorScreenPos({ x, y }) end

local function gold_btn(label, x, y, w, h, enabled)
    local t = theme()
    local gg = g()
    local list
    if enabled then
        list = { { 'ImGuiCol_Button', t.goGold or { 0.86, 0.68, 0.18, 1 } }, { 'ImGuiCol_ButtonHovered', { 0.98, 0.80, 0.30, 1 } },
                 { 'ImGuiCol_ButtonActive', { 0.80, 0.60, 0.12, 1 } }, { 'ImGuiCol_Text', t.goText or { 0.12, 0.08, 0.02, 1 } } }
    else
        list = { { 'ImGuiCol_Button', { 0.22, 0.22, 0.26, 1 } }, { 'ImGuiCol_ButtonHovered', { 0.22, 0.22, 0.26, 1 } },
                 { 'ImGuiCol_ButtonActive', { 0.22, 0.22, 0.26, 1 } }, { 'ImGuiCol_Text', { 0.55, 0.55, 0.60, 1 } } }
    end
    local hit = false
    at(x, y)
    Ed.with_colors(list, function() hit = gg.Button(label, { w, h }) end)
    return hit
end
UI.gold_btn = gold_btn

local function hover() local gg = g() return gg.IsItemHovered and gg.IsItemHovered() == true end

local function tip(text) U.tooltip(text) end

-- ---------------------------------------------------------------- the pieces of the tab
local PATHS = {
    { 'sets', 'Sets + Gambits', 'Your sets and a Gear Gambit List dress you. No Lua runs. The easy start.' },
    { 'lua+gambits', 'Full Lua + Gambits', 'Your own GearSwap Lua dresses you; Gambits keeps acting for your character.' },
    { 'lua', 'Full Lua only', 'Your GearSwap Lua owns your character: Gambits sends no actions for you.' },
}

local function lua_ready() return Gear.lua_loaded ~= nil and Gear.lua_loaded() == true end

-- the path is what the emulation and the owner say (the emulation keeps its own saved mode): no Lua loaded = Sets + Gambits
local function current_path(d)
    if Gear.owner(ST.char, ST.job) == 'lua' then return 'lua' end
    if lua_ready() then return 'lua+gambits' end
    return 'sets'
end

local function set_path(d, key)
    if key == 'sets' then
        if lua_ready() and Gear.gs_command then Gear.gs_command({ 'unload' }) else Gear.set_owner(ST.char, 'gambits', ST.job) end
    elseif Gear.gs_command then
        Gear.gs_command({ 'mode', key == 'lua' and 'lua-only' or 'gambits+lua' })
    end
    say('Path: ' .. PATHS[key == 'sets' and 1 or (key == 'lua' and 3 or 2)][2])
end

local function draw_popups(d)
    local gg, t = g(), theme()
    if gg.BeginPopup and gg.BeginPopup('##gr-gear-tpl') then
        local ok, err = pcall(function()
            U.colored(t.gold, 'Gear templates')
            for _, tier in ipairs(M.lists.TIERS) do
                local word = M.lists.TIER_WORD[tier]
                local n = #M.rows.template_sets(ST.job, tier)
                if gg.Selectable(string.format('%s: %d sets to fill in##gr-gear-tpl-%s', word, n, tier)) then
                    UI.use_template(tier)
                    if gg.CloseCurrentPopup then gg.CloseCurrentPopup() end
                end
                tip(({ Beginner = 'Makes the empty sets of the Starter list: idle, engaged and resting. A set is worn by its name, for the action it names.',
                    Intermediate = 'Starter plus fast cast, midcast by skill and a weapon skill set. Existing sets are never touched.',
                    Advanced = 'Standard plus per family sets, JA sets, a DT overlay and the mode sets. Existing sets are never touched.' })[tier])
            end
        end)
        gg.EndPopup()
        if not ok then error(err, 0) end
    end
    if gg.BeginPopup and gg.BeginPopup('##gr-gear-lua') then
        local ok, err = pcall(function() Gear.draw_lua_panel(gg, Ed, U, t) end)
        gg.EndPopup()
        if not ok then error(err, 0) end
    end
    -- Import and Export use the import / export module (gear_io/gr_gear_io.lua). It is loaded the first time one of these popups is open.
    if gg.BeginPopup and gg.BeginPopup('##gr-gear-import') then
        local ok, err = pcall(function()
            U.colored(t.gold, 'Import your gear')
            local io, why = Gear.io()
            if not io then
                U.wrapped(t.muted, 'Importing is not available: ' .. tostring(why or 'the import module did not load') .. '. Your sets can still be made in the set editor.')
                return
            end
            if not ST.imp then local okc, list = pcall(io.scan, ST.char) ST.imp = { at = now(), list = okc and list or {} } end
            local folder = io.folder and io.folder(ST.char) or nil
            if folder then U.wrapped(t.secondary, 'Put your files in: ' .. tostring(folder)) end
            if #ST.imp.list == 0 then U.wrapped(t.muted, 'No files found yet. Copy your GearSwap, LuAshitacast or sets files there (named <Name>_<JOB>.lua), then press Look again.') end
            for i, f in ipairs(ST.imp.list) do
                local label = string.format('%s  [%s]  %s##gr-gear-imp-%d', tostring(f.name), tostring(f.job), tostring(f.status), i)
                if gg.Selectable(label) then
                    UI.import_file(io, f)
                    if gg.CloseCurrentPopup then gg.CloseCurrentPopup() end
                end
                tip('Import ' .. tostring(f.name) .. ' (' .. tostring(f.status) .. '). Sets you edited are kept; imported ones are added. A report shows what was converted.')
            end
            if gg.Button('Look again##gr-gear-imp-refresh') then ST.imp = nil end
            tip('Read the import folder again.')
        end)
        gg.EndPopup()
        if not ok then error(err, 0) end
    end
    if gg.BeginPopup and gg.BeginPopup('##gr-gear-export') then
        local ok, err = pcall(function()
            U.colored(t.gold, 'Export your gear')
            local io, why = Gear.io()
            if not io then
                U.wrapped(t.muted, 'Exporting is not available: ' .. tostring(why or 'the export module did not load') .. '.')
                return
            end
            for _, k in ipairs(UI.EXPORTS) do
                if gg.Selectable(k[2] .. '##gr-gear-exp-' .. k[1]) then
                    local path, why2 = io.export_to_file(k[1], ST.char, ST.job)
                    say(path and ('Exported to ' .. (tostring(path):match('(gearswap/.*)$') or tostring(path))) or ('Export failed: ' .. tostring(why2)))
                    if gg.CloseCurrentPopup then gg.CloseCurrentPopup() end
                end
                tip(k[3])
            end
        end)
        gg.EndPopup()
        if not ok then error(err, 0) end
    end
    if ST.openReport then
        if gg.OpenPopup then gg.OpenPopup('##gr-gear-report') end
        ST.openReport = nil
    end
    if gg.BeginPopup and gg.BeginPopup('##gr-gear-report') then
        local ok, err = pcall(function()
            U.colored(t.gold, 'Import report')
            for i, line in ipairs(ST.report or {}) do
                if i > 16 then U.colored(t.muted, '...') break end
                U.wrapped(t.text, line)
            end
            if gg.Button('Close##gr-gear-report-close') and gg.CloseCurrentPopup then gg.CloseCurrentPopup() end
        end)
        gg.EndPopup()
        if not ok then error(err, 0) end
    end
end

UI.EXPORTS = {
    { 'gearswap', 'Windower GearSwap Lua', 'A GearSwap file: your sets, and your Gear Gambit lines as precast, midcast and aftercast code.' },
    { 'luashitacast', 'LuAshitacast profile', 'A LuAshitacast profile for your job built from your sets and lines.' },
    { 'plain', 'Plain sets (Lua)', 'Only your sets, as a Lua table.' },
    { 'json', 'Plain sets (JSON)', 'Only your sets, as JSON.' },
    { 'csv', 'Plain sets (CSV)', 'Only your sets, one row each.' },
}

-- read a file of the import folder and put it in: the sets are added, the ones you edited are kept, the lines of an earlier import of the file are replaced
function UI.import_file(io, f)
    local res, why = io.import_file(f.path, { file = f.name, char = ST.char, job = f.job })
    if not res then say('Could not read ' .. tostring(f.name) .. ': ' .. tostring(why)) return false end
    local ap = io.apply(res, { char = ST.char, job = f.job })
    local lines = io.report(res)
    lines[#lines + 1] = string.format('Applied: %d new set(s), %d updated, %d kept (you edited them), %d line(s)%s.', #ap.added, #ap.updated, #ap.kept, ap.lines,
        ap.saved and '' or ('; NOT saved: ' .. tostring(ap.why)))
    ST.report, ST.openReport = lines, true
    say(string.format('Imported %s: %d new set(s), %d updated, %d kept, %d line(s).', tostring(f.name), #ap.added, #ap.updated, #ap.kept, ap.lines))
    ST.warnAt, ST.imp = -100, nil
    pcall(Gear.migrate)                  -- imported lines become rows of the main list, OFF
    return true
end

function UI.use_template(tier)
    local ok, made = Gear.use_template(tier)
    ST.warnAt = -100
    if not ok then say(tostring(made)) return end
    say(#made > 0 and string.format('Made %d empty set%s for the %s list: %s. Fill them in the Editor.', #made, #made == 1 and '' or 's', tostring(M.lists.TIER_WORD[tier] or tier), table.concat(made, ', '))
        or string.format('Every set of the %s list already exists.', tostring(M.lists.TIER_WORD[tier] or tier)))
    if ST.panel and ST.panel.tab then ST.panel.tab('editor') end
end

-- one dropdown in the set editor: the set is worn at this moment (a line is added or its conditions changed)
-- ---------------------------------------------------------------- the whole tab
-- /gambit gear sets [name]: the Gear tab shows its Editor (and the set, when a name is given) at its next draw
function UI.open_editor(name)
    ST.want = { tab = 'editor', set = name ~= nil and tostring(name) ~= '' and tostring(name) or nil }
end

-- ---------------------------------------------------------------- the Gear panel: Live and Editor, the shared xikit component
-- The tab draws NO list of its own: it hands the shared component (xikit/xk_gear_panel.lua) this adapter over the player's gear data. The same
-- component draws a mate's gear in Gambits and in Squads, from the server's data.
local KIT = { 'xk_ui_widgets', 'xk_gear_grid', 'xk_gear_pick', 'xk_slide', 'xk_gear_modes', 'xk_gear_clear', 'xk_gear_panel', 'xk_item_icons' }

local function kit(name)
    local ok, m = pcall(require, 'xikit.' .. name)
    if ok and type(m) == 'table' then return m end
    return nil
end

-- the flicker probe (/gambit gear debug): one per add-on, shared with the mate Gear view; nil when the kit file is missing
local function probe()
    if ST.probe == nil then
        local m = kit('xk_gear_probe')
        ST.probe = m and m.shared() or false
    end
    return ST.probe or nil
end

-- the picture loader of the item icons (the real one reads the game's item bitmap; a test gives its own)
function UI.set_icon_loader(fn) ST.iconLoad = fn ST.panel, ST.icons = nil, nil end

local function slot_of(e) return M.sets.SLOT_NAME[e] end

local function worn_by_e()
    local out = {}
    for _, w in ipairs(M.data.worn()) do
        local info = M.data.item(w.id)
        if info then
            local texts = {}
            for _, a in ipairs(M.data.augments(w.extra)) do texts[#texts + 1] = a.text end
            out[w.slot] = { id = w.id, name = info.name, augments = #texts > 0 and texts or nil }
        end
    end
    return out
end

-- the id of an item by name (for its icon), from the bags; remembered for a few seconds
local function id_of(name)
    ST.nameId = ST.nameId or {}
    if now() - (ST.nameIdAt or -100) > 5 then ST.nameId, ST.nameIdAt = {}, now() end
    local k = tostring(name):lower()
    local v = ST.nameId[k]
    if v ~= nil then return v or nil end
    local ok, found = pcall(M.data.find, M.data.scan(), name, {})
    v = ok and found and found[1] and found[1].id or false
    ST.nameId[k] = v
    return v or nil
end

local function outfit_of(set)
    local out = {}
    for e = 0, 15 do
        local it = set and set[slot_of(e)]
        if it and not it.empty and it.name then out[e] = { id = id_of(it.name), name = it.name, augments = it.augments } end
    end
    return out
end

local function set_of(outfit)
    local set = {}
    for e = 0, 15 do
        local it = outfit and outfit[e]
        if it and it.name then set[slot_of(e)] = (it.augments and #it.augments > 0) and { name = it.name, augments = it.augments } or it.name end
    end
    return set
end

local function entry_of(g_)
    local i = g_.info or {}
    return { id = g_.id, name = g_.name, slots = i.slots, jobs = i.jobs, level = i.level, races = i.races, desc = i.desc, skill = i.skill, flags = i.flags,
        stats = i.stats, count = g_.count, bags = g_.bags, aug = g_.aug }
end

local function status_ctx()
    local w = M.data.who()
    local word = w and M.flow.status_word(w) or nil
    return { engaged = word == 'engaged', resting = word == 'resting', in_town = w and M.data.in_town(w.zone) or false }
end

-- every stat of what would be on with this set (the set's piece where it names one, the worn piece elsewhere)
local STAT_RANK = { DEF = 1, HP = 2, MP = 3, STR = 4, DEX = 5, VIT = 6, AGI = 7, INT = 8, MND = 9, CHR = 10 }
local function set_sums(outfit, worn)
    local sum, unknown, pieces = {}, 0, 0
    for e = 0, 15 do
        local it = (outfit and outfit[e]) or worn[e]
        if it and (it.id or it.name) then
            local info = it.id and M.data.item(it.id) or nil
            if not info then
                unknown = unknown + 1
            else
                pieces = pieces + 1
                local s = info.stats or {}
                if s[1] ~= nil then
                    for _, p in ipairs(s) do sum[p.label or p[1]] = (sum[p.label or p[1]] or 0) + (tonumber(p.value or p[2]) or 0) end
                else
                    for k, v in pairs(s) do sum[k] = (sum[k] or 0) + (tonumber(v) or 0) end
                end
            end
        end
    end
    sum.DMG, sum.Delay = nil, nil
    return sum, unknown, pieces
end
local function stat_parts(sum)
    local parts = {}
    for k, v in pairs(sum) do
        if v ~= 0 then parts[#parts + 1] = { label = k, delta = v } end
    end
    table.sort(parts, function(a, b)
        local ra, rb = STAT_RANK[a.label] or 99, STAT_RANK[b.label] or 99
        if ra ~= rb then return ra < rb end
        return tostring(a.label) < tostring(b.label)
    end)
    return parts
end

-- ---------------------------------------------------------------- the top of Live: the switches and "What I wear when"
-- As simple as possible: two switches, then one set picker per moment (Auto = the set its name picks, any set of the job, or Nothing). A pick
-- belongs to the value of the dropdown that rules the moment (Gear.pick_mode). Idle, Casting and Accuracy wait behind "More".
-- the real name of a set: the name itself (any case) or its GearSwap path, as an import names it (FastCast = precast.FC)
local function real(n)
    local d = Gear.data()
    if not d then return nil end
    local Modes = kit('xk_gear_modes')
    local alias = Modes and Modes.gs_name(n):gsub('^sets%.', ''):lower() or nil
    for _, x in ipairs(M.sets.set_names(d)) do
        if x:lower() == tostring(n):lower() then return x end
    end
    for _, x in ipairs(M.sets.set_names(d)) do
        if alias and x:lower() == alias then return x end
    end
    return nil
end
local function has(n) return real(n) ~= nil end

-- the first set of the list that exists (its real name), and the name the moment looks for first
local function first_set(list)
    for _, n in ipairs(list) do local r = real(n) if r then return r, list[1] end end
    return nil, list[1]
end

-- the set a moment wears now when nothing is picked (nil = none)
function UI.auto_set(slot, value, d)
    value = tostring(value or 'Normal')
    local own = value:lower() ~= 'normal'
    if slot == 'Idle' then
        return first_set(({ normal = { 'Idle' }, dt = { 'Idle.DT' }, refresh = { 'Refresh' } })[value:lower()] or { 'Idle.' .. value })
    elseif slot == 'Offense' then
        return first_set(own and { 'Engaged.' .. value } or { 'Engaged' })
    elseif slot == 'Defense' then
        if not own then return nil end
        local found = {}
        for _, n in ipairs({ 'Defense.' .. value, 'Idle.' .. value, 'Engaged.' .. value }) do if has(n) then found[#found + 1] = n end end
        return #found > 0 and table.concat(found, ' + ') or nil
    elseif slot == 'CastStart' then
        return first_set({ 'FastCast' })
    elseif slot == 'WS' then
        return first_set(own and { 'WS.' .. value, 'WS' } or { 'WS' })
    elseif tostring(slot):sub(1, 5) == 'Type.' then
        for _, t in ipairs(M.lists.SPELL_TYPES) do if 'Type.' .. t.key == slot then return M.lists.type_auto(t, has) end end
    elseif tostring(slot):sub(1, 7) == 'WSName.' then
        local n = slot:sub(8)
        local r = first_set({ 'WS.' .. n, n })
        if r then return r end
        local fb = Gear.mode_pick('WS', value)
        if fb ~= nil then return fb or nil end
        return (UI.auto_set('WS', value, d))
    elseif tostring(slot):sub(1, 6) == 'Spell.' then
        local n = slot:sub(7)
        if has(n) then return n end
        return nil
    end
    return nil
end

local function opt_w(texts, max)
    local w = 0
    for _, t in ipairs(texts) do w = math.max(w, U.text_w(t)) end
    return math.min(w / (U.s(100) / 100) + 44, max or 240)
end

-- ("SUPER SIMPLE") every control of the Gear tab says what it does in the black help bar, in one or two short sentences.
-- The words are here in one table (the shared panel's own words are in xikit/xk_gear_panel.lua).
UI.HELP = {
    now          = 'What you are doing right now, and the switches that are not Normal.',
    switches     = 'Switches choose which version of your sets you wear. A change works at once.',
    defense      = 'Defense goes on top of your gear, standing and fighting. Normal puts nothing on top; another value wears its set.',
    offense      = 'Offense only matters while you fight: it picks your fighting set (Normal, Acc, DT or your own Engaged.<name>).',
    idle         = 'Picks your standing set: Normal, DT, Refresh or your own Idle.<name>.',
    casting      = 'Normal, or Macc to wear your magic accuracy gear as spells land (Midcast.Macc).',
    accuracy     = 'Mid or High wears <set>.Mid or <set>.High for fighting, weapon skills and spells, when you made one; else the plain set.',
    import_mode  = 'A switch your imported gear file brought.',
    more         = 'More shows the Idle, Casting and Accuracy switches. Less hides them again.',
    sets_for     = 'Which picks you see and change below: the whole job, or only this sub job, weapon type or weapon. The most specific pick wins.',
    wear_when    = 'One box per moment: the set you wear then. Where a set names no piece, you keep what you were wearing.',
    spells       = 'Spell lines: gear put on over Casting as the spell lands, to make it stronger.',
    idle_box     = 'Standing: the set you wear while you are not fighting. Auto wears the set named Idle.',
    offense_box  = 'Fighting: the set you wear while you fight. Auto wears the set named Engaged.',
    cast_box     = 'Casting: gear put on as you start a spell, to shorten the cast time. The spell lines go on over it as the spell lands.',
    ws_box       = 'The set you wear for any weapon skill. Auto wears the set named WS.',
    defense_box  = 'Defense on: worn on top of your gear standing and fighting, while the Defense switch is not Normal.',
    kind_box     = '%s: gear put on over Casting as a %s spell lands, to make it stronger. Auto wears the set whose name matches.',
    spell_box    = '%s: gear put on as %s lands. It wins over its kind\'s line.',
    wsname_box   = '%s: the set you wear for this weapon skill. It wins over Any weapon skill.',
    spell_del    = 'Removes this spell\'s own line: the spell uses its kind\'s line again.',
    ws_fold      = 'Shows one line per weapon skill of the weapon you hold. Its own set wins over Any weapon skill.',
    add_spell    = 'Gives one spell its own line and set. It wins over its kind\'s line.',
    opt_auto     = 'Auto: wears the set whose name matches this line (in brackets). (empty) means that set has no gear yet, so nothing changes.',
    opt_nothing  = 'Nothing: this line puts no gear on, you keep what you are wearing.',
    opt_set      = 'Wear %s here. Where %s names no piece, you keep what you were wearing.',
    opt_empty    = '%s has no gear in it yet, so picking it changes nothing. Fill it in the Editor.',
    rules        = 'My rules: "When <condition> wear <set>". They go on over the lines above; a lower rule wins.',
    row_setup    = 'How your gear is run, and two helpers.',
    row_keep     = 'Switches that stay on until you switch them off.',
    row_quick    = 'One click steps a switch to its next value.',
    path         = 'Who dresses you. Sets + Gambits uses your sets here, no code; the two Lua paths run your own GearSwap file.',
    tp_guard     = 'TP guard: while you have TP your main, sub and ranged weapons stay on, so a swap never costs you TP. Armor still changes.',
    mini         = 'Opens a small window with your switches and sets, one click each. /gg opens and closes it too.',
    hold_set     = 'The set Hold freezes your gear on.',
    hold_end     = 'Ends Hold: your gear follows what you do again.',
    quick_def    = 'Steps Defense to its next value. Defense goes on top of your gear, standing and fighting.',
    quick_tp     = 'TP: steps Offense, your fighting set, to its next value. It only matters while you fight.',
}

local PICK_TIP = {
    Idle = UI.HELP.idle_box,
    Offense = UI.HELP.offense_box,
    CastStart = UI.HELP.cast_box,
    WS = UI.HELP.ws_box,
    Defense = UI.HELP.defense_box,
}

-- one picker: label, then the box. Returns nothing; a pick is saved at once.
-- the scope the pickers show and change now ('any', 'sub', 'wtype', 'weapon'); a scope that cannot be used now (no sub job, no weapon) is 'any'
local function scope_now()
    local sc = ST.scope or 'any'
    if sc ~= 'any' and not Gear.pick_context()[sc] then sc = 'any' end
    return sc
end

-- column = { g, x, w }: the table cell ("lined up"): every box of a column starts at the same place and has the same width
local function picker(W, label, slot, sets, tipText, column)
    local mode = Gear.pick_mode(slot)
    local d = Gear.data()
    local value = d.modes[mode] or 'Normal'
    local scope = scope_now()
    local cur = Gear.mode_pick(slot, value, scope)
    local auto = UI.auto_set(slot, value, d)
    local autoText = 'Auto (' .. (auto or (slot:sub(1, 6) == 'Spell.' and 'by kind' or 'none')) .. ')'
    local fb = Gear.fallback_pick(slot, value, scope)          -- a narrower scope on Auto wears the pick of a broader one
    if fb ~= nil then autoText = 'Auto (' .. (fb or 'Nothing') .. ')' end
    local options = { '@auto' }
    for _, n in ipairs(sets) do options[#options + 1] = n end
    options[#options + 1] = '@nothing'
    -- ("it doesn't seem to be working") a set with no gear in it changes nothing: say so in the box
    local function empty(n) local x = n and d.sets[real(n) or n] return type(x) == 'table' and next(x) == nil end
    if cur == nil and fb == nil and empty(auto) then autoText = 'Auto (' .. auto .. ', empty)' end
    local function label_of(v)
        if v == '@auto' then return autoText elseif v == '@nothing' then return 'Nothing' end
        return empty(v) and (tostring(v) .. ' (empty)') or tostring(v)
    end
    local texts = {}
    for i, v in ipairs(options) do texts[i] = label_of(v) end
    if ST.kit_g and ST.kit_g.AlignTextToFramePadding then ST.kit_g.AlignTextToFramePadding() end
    W.text(label, 'secondary')
    if tipText then W.tip(tipText) end
    if column then column.next() else W.same(6) end      -- a table: the box is the next cell
    -- each choice of the open box says what it does in the help bar
    local function tip_of(v)
        if v == '@auto' then return UI.HELP.opt_auto elseif v == '@nothing' then return UI.HELP.opt_nothing end
        if empty(v) then return string.format(UI.HELP.opt_empty, tostring(v)) end
        return string.format(UI.HELP.opt_set, tostring(v), tostring(v))
    end
    local choice = W.combo('##gr-pick-' .. slot, cur == nil and '@auto' or (cur == false and '@nothing' or cur), options,
        { width = column and column.w or opt_w(texts), labelOf = label_of, tip = tipText, tipOf = tip_of })
    if choice ~= nil then
        local ok, why = Gear.set_mode_pick(slot, value, choice, scope)
        say(ok and string.format('%s: %s.', label, label_of(choice)) or tostring(why))
        if ok then ST.savedPick = { slot = slot, at = Gear.clock() } end
    end
    -- a pick shows a short "Saved" next to its box
    local sp = ST.savedPick
    if sp and sp.slot == slot and Gear.clock() - sp.at < 2 then
        -- in a table the cell has no room beside its box: the status line above the page says what was picked
        if not column then W.same(6) W.text('Saved', 'secondary') end
    end
end

function UI.draw_live_top()
    local ig, W = ST.kit_g, ST.kit_w
    local d = Gear.data()
    if not (ig and W and d) then return end
    local byName = {}
    for _, m in ipairs(mode_list(d)) do byName[m.name] = m end
    local function val(n) return d.modes[n] or (byName[n] and byName[n].values[1]) or 'Normal' end
    -- Now: what you are doing and the switches that are not Normal
    local ctx = status_ctx()
    local parts = { ctx.resting and 'Resting' or (ctx.engaged and 'Fighting' or (ctx.in_town and 'In town' or 'Standing')) }
    if ctx.engaged and val('Offense') ~= 'Normal' then parts[#parts + 1] = val('Offense') end
    if val('Defense') ~= 'Normal' then parts[#parts + 1] = val('Defense') end
    -- one grid for the whole view ("everything needs to look clean with its layouts"): as many pairs of label and box to a row
    -- as the window takes, every label column and box column starting in the same place
    local sets = M.sets.set_names(d)
    table.sort(sets, function(a, b) return a:lower() < b:lower() end)
    local main = {
        { 'Standing', 'Idle', PICK_TIP.Idle }, { 'Fighting', 'Offense', PICK_TIP.Offense }, { 'Casting', 'CastStart', PICK_TIP.CastStart },
        { 'Any weapon skill', 'WS', PICK_TIP.WS },
    }
    if val('Defense') ~= 'Normal' then main[#main + 1] = { 'Defense on', 'Defense', PICK_TIP.Defense } end
    local spellLines = {}
    for _, t in ipairs(Gear.job_spell_types()) do
        spellLines[#spellLines + 1] = { t.label, 'Type.' .. t.key, string.format(UI.HELP.kind_box, t.label, t.label) }
    end
    for _, n in ipairs(Gear.picked_spells()) do
        spellLines[#spellLines + 1] = { n, 'Spell.' .. n, string.format(UI.HELP.spell_box, n, n), spell = n }
    end
    local wss = UI.weapon_skills()
    local labelW = 0
    for _, l in ipairs(main) do labelW = math.max(labelW, U.text_w(l[1])) end
    for _, l in ipairs(spellLines) do labelW = math.max(labelW, U.text_w(l[1])) end
    for _, ws in ipairs(wss) do labelW = math.max(labelW, U.text_w(ws)) end
    for _, n in ipairs({ 'Defense', 'Offense', 'Idle', 'Casting', 'Accuracy' }) do labelW = math.max(labelW, U.text_w(n)) end
    -- the box is as wide as the longest thing any of them can say, so no set name is cut off
    local widest = { 'Auto (by kind)', 'Nothing' }
    for _, n in ipairs(sets) do widest[#widest + 1] = 'Auto (' .. n .. ', empty)' end
    for _, list in ipairs({ main, spellLines }) do
        for _, l in ipairs(list) do
            widest[#widest + 1] = 'Auto (' .. tostring(UI.auto_set(l[2], d.modes[Gear.pick_mode(l[2])] or 'Normal', d) or 'none') .. ', empty)'
        end
    end
    local boxW = opt_w(widest, 360)
    local aw = U.available()
    -- the first column also holds a table's section heading and the More button
    labelW = math.max(labelW, U.text_w('Switches') + U.text_w('Less') + U.s(32), U.text_w('Moments'))
    -- a window too narrow for one column of this width gets a narrower box, never one past the edge
    local boxPx = math.max(U.s(80), math.min(U.s(boxW), aw - labelW - 24))
    boxW = boxPx / (U.s(100) / 100)
    local xW = 0
    for _, l in ipairs(spellLines) do if l.spell then xW = U.text_w('x') + U.s(24) end end
    local ncol = math.max(1, math.min(4, math.floor((aw - 1) / (labelW + boxPx + xW + 18))))
    local cols = {}
    for _ = 1, ncol do cols[#cols + 1], cols[#cols + 2] = labelW, boxPx + xW end
    local gridAt = { next = function() ig.TableNextColumn() end, w = boxW }
    -- rows of ncol cells, each cell a label column and its box column
    local function grid_rows(rows, items, draw)
        for i, it in ipairs(items) do
            local k = (i - 1) % ncol
            if k == 0 then rows[#rows + 1] = {} end
            -- the label cell draws the whole pair: it moves on to its box cell itself, which is then left alone
            local row = rows[#rows]
            row[2 * k + 1] = function() draw(it) end
            row[2 * k + 2] = nil
        end
    end
    local function heading(text, tipText)
        return { head = true, function() W.gold(text) if tipText then W.tip(tipText) end end }
    end
    local function dropdown(it)
        local n, m, tipText = it[1], byName[it[1]], it[2]
        if ig.AlignTextToFramePadding then ig.AlignTextToFramePadding() end
        W.text(n, 'secondary')
        W.tip(tipText)
        gridAt.next()
        local v = W.combo('##xkgp_mode_' .. n, val(n), m.values, { width = boxW, tip = tipText })
        if v then Gear.set_mode(n, v) say(string.format('%s is %s now.', n, v)) end
    end
    -- More: the other dropdowns, folded; a value that is not Normal is said in the heading so nothing is hidden
    local open = ST.more == true
    -- the modes an import brought (WeaponMode...) wait here too
    local extra = {}
    for _, m in ipairs(mode_list(d)) do
        if m.name ~= 'Defense' and m.name ~= 'Offense' and m.name ~= 'Idle' and m.name ~= 'Casting' and m.name ~= 'Accuracy' then extra[#extra + 1] = m end
    end
    local nowLine = 'Now: ' .. table.concat(parts, ' + ')
    local offText
    if not open then
        local off = {}
        for _, n in ipairs({ 'Idle', 'Casting', 'Accuracy' }) do if val(n) ~= 'Normal' then off[#off + 1] = n .. ' ' .. tostring(val(n)) end end
        for _, m in ipairs(extra) do if val(m.name) ~= m.values[1] then off[#off + 1] = m.name .. ' ' .. tostring(val(m.name)) end end
        if #off > 0 then offText = table.concat(off, ', ') end
    end
    local switches = {}
    local function add(n, tipText) if byName[n] then switches[#switches + 1] = { n, tipText } end end
    add('Defense', UI.HELP.defense)
    add('Offense', UI.HELP.offense)
    if open then
        add('Idle', UI.HELP.idle)
        add('Casting', UI.HELP.casting)
        add('Accuracy', UI.HELP.accuracy)
        for _, m in ipairs(extra) do add(m.name, m.tip or UI.HELP.import_mode) end
    end
    local rows = { { head = true,
        function()
            W.gold('Switches')
            W.tip(UI.HELP.switches)
            W.same(8)
            if ig.Button((open and 'Less' or 'More') .. '##gr-gear-more') then ST.more = not open end
            W.tip(UI.HELP.more)
        end,
        function()
            W.text(nowLine, 'text')
            W.tip(UI.HELP.now)
            if offText then
                if U.text_w(nowLine .. '  ' .. offText) <= boxPx then W.same(8) end
                W.text(offText, 'text')
                W.tip(UI.HELP.more)
            end
        end } }
    grid_rows(rows, switches, dropdown)
    W.boxed('##gr-switches', cols, rows)
    -- What I wear when
    -- Sets for: the picks below are for this job, or only this sub job, this weapon type, this weapon (the most specific wins, then the next)
    local pickCtx = Gear.pick_context()
    local head = string.format('Sets for: %s%s%s', tostring(ST.job), pickCtx.sub and ('/' .. pickCtx.sub) or '', pickCtx.wtype and (' with ' .. pickCtx.wtype) or '')
    W.gold('What I wear when')
    W.tip(UI.HELP.wear_when)
    U.same_if_fits(U.text_w(head))
    W.text(head, 'text')
    W.tip(UI.HELP.sets_for)
    local SCOPE_TEXT = { any = 'Any sub job or weapon', sub = 'This sub job (' .. tostring(pickCtx.sub) .. ')', wtype = 'This weapon type (' .. tostring(pickCtx.wtype) .. ')',
        weapon = 'This weapon (' .. tostring(pickCtx.weapon) .. ')' }
    local scopes = { 'any' }
    for _, sc in ipairs({ 'sub', 'wtype', 'weapon' }) do if pickCtx[sc] then scopes[#scopes + 1] = sc end end
    local stexts = {}
    for i, sc in ipairs(scopes) do stexts[i] = SCOPE_TEXT[sc] end
    local scopeW = math.min(opt_w(stexts, 340) + 20, aw / (U.s(100) / 100) - 8)
    U.same_if_fits(U.s(scopeW))
    local pickScope = W.combo('##gr-gear-scope', scope_now(), scopes, { width = scopeW, labelOf = function(v) return SCOPE_TEXT[v] or tostring(v) end,
        tip = UI.HELP.sets_for })
    if pickScope then ST.scope = pickScope say('Sets for: ' .. SCOPE_TEXT[pickScope] .. '.') end
    -- one table: the moments, then the spell lines, each under its own heading row
    local function line(l)
        picker(W, l[1], l[2], sets, l[3], gridAt)
        if l.spell then
            W.same(4)
            if ig.Button('x##gr-spell-del-' .. l.spell) then Gear.add_spell_line(l.spell, false) say(l.spell .. ': its own line is gone.') end
            W.tip(UI.HELP.spell_del)
        end
    end
    rows = { heading('Moments') }
    grid_rows(rows, main, line)
    if #spellLines > 0 then
        rows[#rows + 1] = heading('Spells', UI.HELP.spells)
        grid_rows(rows, spellLines, line)
    end
    W.boxed('##gr-wearwhen', cols, rows)
    -- one line of buttons: the weapon skills fold, a spell of its own, my rules; what they open comes under it
    local first = true
    local function on_line(w)
        if not first then U.same_if_fits(w) end
        first = false
    end
    if #wss > 0 then
        local n = 0
        for _, ws in ipairs(wss) do if Gear.mode_pick('WSName.' .. ws) ~= nil then n = n + 1 end end
        local text = string.format('Weapon skills%s', n > 0 and (' (' .. n .. ' picked)') or '')
        on_line(U.text_w(text) + U.s(24))
        if ig.Button(text .. '##gr-gear-wsmore') then ST.wsOpen = not ST.wsOpen end
        W.tip(UI.HELP.ws_fold)
    end
    local have = {}
    for _, n in ipairs(Gear.picked_spells()) do have[n] = true end
    local spells = {}
    for _, n in ipairs(Gear.job_spells()) do if not have[n] then spells[#spells + 1] = n end end
    if #spells > 0 then
        on_line(U.s(180))
        local added = W.combo('##gr-gear-addspell', '@add', spells, { width = 180, labelOf = function(v) return v == '@add' and 'Add a spell' or tostring(v) end,
            tip = UI.HELP.spells .. ' ' .. UI.HELP.add_spell })
        if added then Gear.add_spell_line(added) say(added .. ' has its own line now.') end
    end
    on_line(U.text_w('My rules (00, 00 on)') + U.s(24))
    UI.rules_button(ig, W)
    if #wss > 0 and ST.wsOpen == true then
        local list = {}
        for _, ws in ipairs(wss) do list[#list + 1] = { ws, 'WSName.' .. ws, string.format(UI.HELP.wsname_box, ws) } end
        local wsRows = { heading('Weapon skills') }
        grid_rows(wsRows, list, line)
        W.boxed('##gr-ws', cols, wsRows)
    end
    UI.draw_rules(ig, W, sets)
end

-- My rules: "When <condition> [and <condition>] wear <set>", over the lines above, top to bottom, a later rule winning. The
-- conditions are the lines of the Gambit list (the same words, the same evaluator). One folded line with a count while unused.
function UI.rules_button(ig, W)
    local rules = Gear.rules()
    local on = 0
    for _, r in ipairs(rules) do if r.on ~= false then on = on + 1 end end
    local count = #rules == 0 and 'none' or (on == #rules and tostring(#rules) or string.format('%d, %d on', #rules, on))
    if ig.Button(string.format('My rules (%s)##gr-gear-rules', count)) then ST.rulesOpen = not ST.rulesOpen end
    W.tip(UI.HELP.rules)
end

function UI.draw_rules(ig, W, sets)
    if ST.rulesOpen ~= true then return end
    local rules = Gear.rules()
    local function next_to(w) U.same_if_fits(w) end
    local lines = Gear.rule_lines()
    local byText, texts = {}, {}
    for _, l in ipairs(lines) do byText[l.text] = l texts[#texts + 1] = l.text end
    local function tipOf(v) return byText[v] and byText[v].help or nil end
    local w1 = math.min(opt_w(texts), 220)
    local setOpts, setTexts = {}, {}
    for _, n in ipairs(sets) do setOpts[#setOpts + 1] = n setTexts[#setTexts + 1] = n end
    for i, r in ipairs(rules) do
        local when = r.when or {}
        local onNow = r.on ~= false
        if ig.Button((onNow and 'On' or 'Off') .. '##gr-rule-on-' .. i) then Gear.set_rule(i, 'on', not onNow) end
        W.tip(onNow and 'This rule is on. Click to switch it off.' or 'This rule is off. Click to switch it on.')
        next_to(U.text_w('When'))
        W.text('When', 'secondary')
        next_to(U.s(w1))
        local c1 = W.combo('##gr-rule-c1-' .. i, when[1] and when[1].text or '@pick', texts, { width = w1, tipOf = tipOf,
            labelOf = function(v) return v == '@pick' and 'Pick a condition' or tostring(v) end, tip = 'The condition, in the words of the Gambit list.' })
        if c1 then Gear.set_rule(i, 'c1', byText[c1]) end
        if when[1] then
            next_to(U.text_w('and'))
            W.text('and', 'secondary')
            next_to(U.s(w1))
            local opts2 = { '@none' }
            for _, t in ipairs(texts) do opts2[#opts2 + 1] = t end
            local c2 = W.combo('##gr-rule-c2-' .. i, when[2] and when[2].text or '@none', opts2, { width = w1, tipOf = tipOf,
                labelOf = function(v) return v == '@none' and '(nothing more)' or tostring(v) end, tip = 'A second condition (optional): both must be true.' })
            if c2 then Gear.set_rule(i, 'c2', c2 ~= '@none' and byText[c2] or nil) end
        end
        next_to(U.text_w('wear'))
        W.text('wear', 'secondary')
        next_to(U.s(opt_w(setTexts)))
        local cur = r.act and r.act.set
        local sv = W.combo('##gr-rule-set-' .. i, cur or '@pick', setOpts, { width = opt_w(setTexts),
            labelOf = function(v) return v == '@pick' and 'Pick a set' or tostring(v) end, tip = 'The set this rule puts on.' })
        if sv then Gear.set_rule(i, 'set', sv) end
        if cur and not has(cur) then next_to(U.text_w('set missing')) W.text('set missing', 'muted') end
        next_to(U.text_w('Up') + U.s(24))
        if ig.Button('Up##gr-rule-up-' .. i) then Gear.move_rule(i, -1) end
        W.tip('Move up: a rule lower down wins.')
        next_to(U.text_w('Down') + U.s(24))
        if ig.Button('Down##gr-rule-dn-' .. i) then Gear.move_rule(i, 1) end
        W.tip('Move down: a rule lower down wins.')
        next_to(U.text_w('Delete') + U.s(24))
        if ig.Button('Delete##gr-rule-del-' .. i) then Gear.del_rule(i) say('Rule ' .. i .. ' deleted.') end
        W.tip('Delete this rule.')
    end
    if ig.Button('Add a rule##gr-rule-add') then Gear.add_rule() end
    W.tip('A new rule at the bottom: pick its condition and its set.')
end

-- the weapon skills of the weapon in your main hand (gr_sc_data.lua, by weapon skill)
function UI.weapon_skills()
    local wt = Gear.pick_context().wtype
    if not wt then return {} end
    local key = wt:lower():gsub('%-', '_'):gsub(' ', '_')
    local ok, S = pcall(require, 'gr_sc_data')
    local out = {}
    for _, ws in ipairs(ok and type(S) == 'table' and S.ws or {}) do if ws.skill == key then out[#out + 1] = ws.label end end
    return out
end

-- the host of the shared panel: everything it reads or changes goes through here
local function make_host()
    local H = {}
    H.tabs_outside = true          -- Live / Editor sit at the top of the Gear page: UI.draw_page_tabs draws them
    function H.ctx() return tostring(ST.char) .. '/' .. tostring(ST.job) end
    function H.title() return string.format('Gear: %s %s', tostring(ST.char), tostring(ST.job)) end
    function H.owner() return Gear.owner(ST.char, ST.job) == 'lua' and 'Owner: GearSwap Lua' or 'Owner: Gambits' end
    function H.who()
        local w = M.data.who() or {}
        return { name = ST.char, code = ST.job, job = w.job, lvl = w.lvl, race = w.race }
    end
    function H.worn() return worn_by_e() end
    -- ("buttons directly under the boxes") Restore and Turn off, under the gear boxes of both pages
    local RESTORE = { 'Restore my gear', 'Turn off and restore' }
    function H.gear_buttons_w() return U.text_w(RESTORE[1]) + U.text_w(RESTORE[2]) + U.s(48) end
    function H.gear_buttons(room)
        local gg = g()
        Gear.restore_buttons(gg, U)
        local wrapped = room ~= nil and room < H.gear_buttons_w()
        return (lh() + U.s(10)) * (wrapped and 2 or 1)
    end
    -- STR to CHR beside the combat numbers, HP and MP, then the resists; the green number is what your gear adds
    -- returns the width and height it took; max_w = the room it may use
    function H.draw_stats(max_w)
        local ig, W = ST.kit_g, ST.kit_w
        if not ig or not W or not Gear.stats then return 0, 0 end
        local function sc(v) return math.floor(v * ((ST.kit_scale and ST.kit_scale()) or 1) + 0.5) end
        local ox, oy = 0, 0
        if ig.GetCursorPos then
            local a, b = ig.GetCursorPos()
            if type(a) == 'table' then ox, oy = a[1] or a.x or 0, a[2] or a.y or 0 else ox, oy = a or 0, b or 0 end
        end
        local row = (ig.GetTextLineHeight and tonumber(ig.GetTextLineHeight()) or sc(16)) + sc(5)
        local function put(x, y, text, color)
            ig.SetCursorPos({ ox + x, oy + y })
            W.text(text, color)
        end
        local function done(w, h)
            ig.SetCursorPos({ ox, oy + h })
            if ig.Dummy then ig.Dummy({ 1, 1 }) end
            return w, h
        end
        local labelW = U.text_w('Accuracy')
        local numW, bonusW = U.text_w('99999'), math.max(U.text_w('+999'), U.text_w('Gear'))
        local pair = { labelW, numW, bonusW }
        local both = { labelW, numW, bonusW, labelW, numW, bonusW }
        local two = not max_w or max_w >= W.boxed_w(both)
        local width = W.boxed_w(two and both or pair)
        Gear.ask_stats(os.clock())
        local st = Gear.stats()
        if not st then
            local text, why = 'The numbers come from the server in a moment.', 'The numbers come from the server in a moment.'
            if Gear.stats_why and Gear.stats_why() == 'not installed' then
                text, why = 'No numbers: the server\'s gear view is not installed.', 'The server has no gear view file, so it cannot send your stats. Your gear still works.'
            end
            put(0, 0, text, 'muted')
            W.tip(why)
            return done(math.max(width, U.text_w(text)), row)
        end
        local function cell(into, col, key, label)
            local r = st[key]
            if not r then return end
            into[col] = { label or key, 'secondary' }
            into[col + 1] = { r.base and tostring(r.base + r.bonus) or '-', 'text' }
            if r.bonus ~= 0 then into[col + 2] = { string.format('%+d', r.bonus), r.bonus > 0 and 'ok' or 'bad' } end
        end
        local left = { 'STR', 'DEX', 'VIT', 'AGI', 'INT', 'MND', 'CHR' }
        local right = { 'HP', 'MP', 'Attack', 'Defense', 'Accuracy', 'Evasion', 'Ranged accuracy' }
        local head = { { 'Stat', 'muted' }, { 'Now', 'muted' }, { 'Gear', 'muted' }, head = true }
        if two then head[4], head[5], head[6] = head[1], head[2], head[3] end
        local rows = { head }
        for i = 1, two and #left or 2 * #left do
            local r = {}
            if two then
                cell(r, 1, left[i])
                cell(r, 4, right[i], right[i] == 'Ranged accuracy' and 'Rng Acc' or nil)
            elseif i <= #left then cell(r, 1, left[i])
            else cell(r, 1, right[i - #left], right[i - #left] == 'Ranged accuracy' and 'Rng Acc' or nil) end
            rows[#rows + 1] = r
        end
        ig.SetCursorPos({ ox, oy })
        local _, h = W.boxed('##gr-stats', two and both or pair, rows)
        h = h + sc(4)
        local names = { 'FIRE', 'ICE', 'WIND', 'EARTH', 'THUNDER', 'WATER', 'LIGHT', 'DARK' }
        local rw = U.text_w('Thunder -99')
        local per = math.max(1, math.min(4, math.floor(width / W.boxed_w({ rw }))))
        local cols, res = {}, { { { 'Resists', 'muted' }, head = true } }
        for i = 1, per do cols[i] = rw end
        for i, k in ipairs(names) do
            local r = st[k]
            local v = r and r.base and (r.base + r.bonus)
            if (i - 1) % per == 0 then res[#res + 1] = {} end
            res[#res][(i - 1) % per + 1] = { string.format('%s %s', k:sub(1, 1) .. k:sub(2):lower(), v and tostring(v) or '-'),
                (r and r.bonus > 0) and 'ok' or (r and r.bonus < 0) and 'bad' or 'muted' }
        end
        ig.SetCursorPos({ ox, oy + h })
        local ew, eh = W.boxed('##gr-resists', cols, res)
        return done(math.max(width, ew), h + eh)
    end
    function H.set_totals(outfit)
        local sum, unknown, pieces = set_sums(outfit, worn_by_e())
        return stat_parts(sum), unknown, pieces
    end
    function H.set_changes(outfit)
        local worn = worn_by_e()
        local sum, unknown = set_sums(outfit, worn)
        local have = set_sums(nil, worn)
        for k, v in pairs(have) do sum[k] = (sum[k] or 0) - v end
        return stat_parts(sum), unknown
    end
    H.sets = {
        has = function(name) return Gear.has_set(name) end,
        names = function() local d = Gear.data() return d and M.sets.set_names(d) or {} end,
        get = function(name) local d = Gear.data() return d and d.sets[name] and outfit_of(d.sets[name]) or nil end,
        put = function(name, outfit) local d = Gear.data() if d then M.sets.put(d, name, set_of(outfit)) end end,
        delete = function(name) local d = Gear.data() if d then M.sets.delete(d, name) if Gear.drop_picks then Gear.drop_picks(name) end end end,
        uses = function(n) return Gear.wear_count(n) end,
        rename = function(old, new) return Gear.rename_set(old, new) end,
    }
    function H.bucket() return Gear.data() end
    H.backups = setmetatable({}, {
        __index = function() local d = Gear.data() return d and d.backup or nil end,
        __newindex = function(_, _, v) local d = Gear.data() if d then d.backup = v end end,
    })
    function H.notice()
        local d = Gear.data()
        if d and current_path(d) ~= 'sets' then
            return 'Your GearSwap Lua dresses you on this path: your sets are kept but the Wear rows do not dress you. Choose Sets + Gambits to use them.'
        end
        return nil
    end
    function H.save() Gear.save() end
    function H.changed(kind)
        ST.modesKey, ST.warnAt = nil, -100
        if kind == 'clear' or kind == 'undo_clear' then ST.nameId = nil end
    end
    function H.items(e)
        local slot = slot_of(e)
        local out = {}
        for _, g_ in ipairs(Items.owned(slot, { job = false, level = false, who = M.data.who() })) do out[#out + 1] = entry_of(g_) end
        return out
    end
    function H.modes() local d = Gear.data() return d and d.modes or {} end
    function H.modes_list()
        local d = Gear.data()
        return d and mode_list(d) or nil
    end
    function H.set_mode(name, value) Gear.set_mode(name, value) end
    function H.draw_live_top() UI.draw_live_top() end
    function H.active() return status_ctx() end
    function H.warnings()
        local d = Gear.data()
        return d and UI.collect_warnings(d) or {}
    end
    function H.wear_diff(outfit)
        local worn = worn_by_e()
        local out = {}
        for e = 0, 15 do
            local want = outfit and outfit[e]
            local have = worn[e]
            if want and want.name and (not have or tostring(have.name):lower() ~= tostring(want.name):lower()) then
                out[#out + 1] = { e = e, from = have and have.name or nil, to = want.name }
            end
        end
        return out
    end
    function H.wear(outfit)
        local res, why = Gear.wear(set_of(outfit))
        if not res then return 'Could not wear it: ' .. tostring(why or 'not now') end
        return string.format('Wear changed %d slot%s.', res.sent or 0, (res.sent or 0) == 1 and '' or 's') .. (res.reply and (' ' .. res.reply) or '')
    end
    -- what you wear, compared with every set: the bags and the augments are read, so it is done twice a second, not every frame
    function H.worn_note()
        local t = now()
        if ST.wornNoteAt and t - ST.wornNoteAt < 0.5 and ST.wornNoteFor == Gear.data() then return ST.wornNote end
        local d = Gear.data()
        local match = d and Items.matching_set(d, Items.worn_set())
        ST.wornNote, ST.wornNoteAt, ST.wornNoteFor = match and ('matches the set ' .. match) or nil, t, d
        return ST.wornNote
    end
    local function pop(id) return function() local gg = g() if gg.OpenPopup then gg.OpenPopup(id) end end end
    H.toolbar = {
        { id = 'tpl', label = 'Templates', tip = 'Start from a Starter, Standard or Full set of lines for your job.', run = pop('##gr-gear-tpl') },
        { id = 'import', label = 'Import', tip = 'Bring in your gear from a GearSwap or LuAshitacast file, or a plain sets file.',
            run = function() ST.imp = nil pop('##gr-gear-import')() end },
        { id = 'export', label = 'Export', tip = 'Write your sets and lines as a Windower GearSwap or LuAshitacast file.', run = pop('##gr-gear-export') },
        { id = 'lua', label = 'GearSwap', tip = 'Run your own GearSwap Lua file instead of (or next to) the sets: load it, unload it, choose who runs the actions.', run = pop('##gr-gear-lua') },
    }
    -- the path switch, after the title
    function H.head_extra()
        local gg, t = g(), theme()
        local d = Gear.data()
        if not d then return end
        local cur = current_path(d)
        local curLabel = 'Path: ' .. PATHS[cur == 'sets' and 1 or (cur == 'lua' and 3 or 2)][2]
        -- ("lets save some space") the three named groups and their controls share lines: the next one goes down only when
        -- it does not fit
        local function fits(w) U.same_if_fits(w) end
        local function button_w(text) return U.text_w(text) + U.s(24) end
        -- an on/off switch is its pill, a gap and its words
        local function switch_w(text) return math.floor(((gg.GetTextLineHeight and gg.GetTextLineHeight() or 16) + 4) * 1.9) + 6 + U.text_w(text) end
        local ROW_TIP = { Setup = UI.HELP.row_setup, ['Keep on'] = UI.HELP.row_keep, Quick = UI.HELP.row_quick }
        local function row(name, first_w)
            fits(U.text_w(name) + first_w + U.s(24))
            if gg.AlignTextToFramePadding then gg.AlignTextToFramePadding() end
            U.colored(t.muted, name)
            if hover() then tip(ROW_TIP[name]) end
            gg.SameLine(0, U.s(8))
        end
        -- (0.1.5,) the order is: one status line, the primary controls that stay visible (Defense, TP, TP guard, No blink),
        -- the Keep on switches with Update look, then Setup (path, mini window). Only grouping and order changed: every control keeps its handler.
        do
            local note = H.worn_note()
            local setName = note and tostring(note):gsub('^matches the set ', '') or nil
            local text = '| Wearing: ' .. (setName or 'no named set')
            fits(U.text_w(text) + U.s(8))
            U.colored(t.muted, text)
            if hover() then tip('The set you wear now, when it matches one of your sets. The full list is on the Live view.') end
        end
        for i, mname in ipairs({ 'Defense', 'Offense' }) do
            local mval = d.modes[mname] or 'Normal'
            local qw = button_w((mname == 'Offense' and 'TP' or mname) .. ': ' .. tostring(mval))
            if i == 1 then row('Quick', qw) else fits(qw) end
            if gg.Button((mname == 'Offense' and 'TP' or mname) .. ': ' .. tostring(mval) .. '##gr-gear-cycle-' .. mname) then Gear.cycle_mode(mname) end
            if hover() then tip(mname == 'Defense' and UI.HELP.quick_def or UI.HELP.quick_tp) end
        end
        -- Gear options: the TP guard
        fits(button_w('TP guard') + U.s(12))
        local box = { Gear.tp_guard() }
        if gg.Checkbox('TP guard##gr-gear-tpguard', box) then Gear.set_tp_guard(box[1]) end
        if hover() then tip(UI.HELP.tp_guard) end
        -- No blink: the last switch of the Keep on row (saved, default OFF; /gambit blink on|off), and Update look beside it
        local NB = Gear.noblink and Gear.noblink()
        if NB then
            fits(switch_w('No blink: OFF'))
            if Gear.toggle(gg, 'No blink', NB.enabled(), '##gr-gear-sw-noblink') then
                local on = NB.set_enabled(not NB.enabled())
                say(on and 'No blink on: your gear still swaps; only a weapon change redraws you. Update look shows your gear.' or 'No blink off.')
            end
            if hover() then tip('Gear swaps in a fight and Gear Gambits swaps for casts do not redraw your character: gear and stats still change at once. A weapon change still shows at once; the rest shows after the fight or on Update look. For a fixed look, use the game\'s /lockstyle.') end
        end
        -- the manual switches (on until you switch them off) and the two dropdowns a macro steps most: Defense and Offense (your TP set)
        for i, name in ipairs(Gear.SWITCHES or {}) do
            local sw_w = switch_w(tostring(Gear.SWITCH_TEXT[name]) .. ': OFF')
            if i == 1 then row('Keep on', sw_w) else fits(sw_w) end
            local on = Gear.switch(name)
            if Gear.toggle(gg, Gear.SWITCH_TEXT[name], on, '##gr-gear-sw-' .. name) then Gear.toggle_switch(name) end
            if hover() then tip(Gear.SWITCH_TIP[name]) end
            if name == 'hold' then
                local names = Gear.filled_sets()
                fits(U.s(120))
                gg.SetNextItemWidth(U.s(120))
                if gg.BeginCombo('##gr-gear-hold-set', Gear.hold_set() or 'pick a set') then
                    for _, n in ipairs(names) do
                        if gg.Selectable(n .. '##gr-gear-hold-' .. n, n == Gear.hold_set()) then
                            if on then
                                local ok, text = Gear.set_switch('hold', true, n)
                                say(ok and text or tostring(text))
                            else
                                Gear._ST.holdSet = n
                            end
                        end
                    end
                    gg.EndCombo()
                end
                if hover() then tip(UI.HELP.hold_set) end
                if on then
                    gg.SameLine(0, U.s(6))
                    if gg.Button('End##gr-gear-hold-end') then Gear.toggle_switch('hold') end
                    if hover() then tip(UI.HELP.hold_end) end
                end
            end
        end
        if NB then
            fits(button_w('Update look'))
            if gg.Button('Update look##gr-gear-noblink-now') then
                local ok, why = NB.show_now()
                say(ok and 'Update look: your character now shows the gear you wear.' or ('Update look: ' .. tostring(why)))
            end
            if hover() then tip('Shows the gear you wear now on your character, once (/gambit blink now).') end
        end
        row('Setup', math.max(U.s(150), math.ceil(U.text_w('Path: Full Lua + Gambits')) + U.s(40)))
        gg.SetNextItemWidth(math.max(U.s(150), math.ceil(U.text_w('Path: Full Lua + Gambits')) + U.s(40)))
        if gg.BeginCombo('##gr-gear-path', curLabel) then
            for _, p in ipairs(PATHS) do
                if p[1] == 'lua' and Gear.owner_soon and Gear.owner_soon() then
                    U.colored(t.muted, p[2] .. '  (' .. Gear.owner_soon() .. ')')      -- greyed out, cannot be chosen
                elseif p[1] == 'sets' or lua_ready() then
                    if gg.Selectable(p[2] .. '##gr-gear-path-' .. p[1], p[1] == cur) then set_path(d, p[1]) end
                else
                    U.colored(t.muted, p[2] .. '  (load your Lua first: GearSwap)')
                end
                tip(p[3])
            end
            gg.EndCombo()
        end
        if hover() then tip(UI.HELP.path) end
        -- the mini window opens from here, on the Live and the Editor view alike
        fits(button_w('Close mini window'))
        if gg.Button((Gear.mini() and 'Close mini window' or 'Open mini window') .. '##gr-gear-mini') then Gear.set_mini(not Gear.mini()) end
        if hover() then tip(UI.HELP.mini) end
    end
    return H
end

local function ensure_panel()
    if ST.panel and ST.panelEd == Ed and ST.panelU == U then return ST.panel end
    local K = {}
    for _, n in ipairs(KIT) do
        K[n] = kit(n)
        if not K[n] then return nil, 'the shared kit file ' .. n .. ' is missing' end
    end
    local gg = g()
    local function scale() return U.s(100) / 100 end
    local W = K.xk_ui_widgets.new({ imgui = gg, theme = function() return Ed.theme end, dens = function() return Ed.density() end, scale = scale,
        hover = function(text) if Ed.set_help then Ed.set_help(text) end end })
    ST.icons = K.xk_item_icons.new({ load = ST.iconLoad })
    ST.kit_g, ST.kit_w, ST.kit_scale = gg, W, scale
    ST.panel = K.xk_gear_panel.new({
        imgui = gg, W = W, Grid = K.xk_gear_grid, Pick = K.xk_gear_pick, Slide = K.xk_slide, Modes = K.xk_gear_modes, Clear = K.xk_gear_clear,
        theme = function() return Ed.theme end, scale = function() return scale() * 1.25 end,      -- the same box size as a mate's Gear tab
        dens = function() return (Ed.density()) end,
        icon = function(id) return ST.icons.icon(id) end, time = function() return now() end, reduce = function() return Ed.reduceMotion == true end,
        help = function(text) if Ed.set_help then Ed.set_help(text) end end, host = make_host(), probe = probe(),
    })
    ST.panelEd, ST.panelU = Ed, U
    -- Esc reaches the open slide-in panels first (the key is blocked from the game then); every other key goes on to the game
    if UI._keyHook == nil or Ed.gear_keys ~= UI._keyHook then
        UI._keyHook = UI._keyHook or function(e)
            local vk = tonumber(e and e.wparam)
            local lp = tonumber(e and e.lparam) or 0
            local pr = probe()
            if pr and pr.on() then pr.input('key') end
            if vk and lp < 0x80000000 and ST.panel and ST.panel.slide.any() and now() - (ST.lastTab or -100) < 1 and ST.panel.key(vk) then
                e.blocked = true
                return true
            end
            return false
        end
        Ed.gear_keys = UI._keyHook
    end
    return ST.panel
end

-- Esc and the other keys of the Gambits window reach the open slide-in panels here (the host's key hook)
function UI.on_key(vk, down)
    if down and ST.panel and ST.panel.key then return ST.panel.key(vk) end
    return false
end

-- the Live / Editor page tabs, at the very top of the Gear page (above Restore and the switches): they change the whole page,
-- so they are drawn as page tabs, unlike the buttons below them. Their help goes to the black bar and the tooltip. False when not drawn.
function UI.draw_page_tabs(gg_, Ed_, U_)
    if Ed ~= Ed_ or U ~= U_ then UI.attach(Gear, Ed_, U_) end
    if not (Gear.data() and M.data.who()) then return false end
    local panel = ensure_panel()
    if not (panel and panel.draw_tabs) then return false end
    if ST.want and ST.want.tab then panel.tab(ST.want.tab) end
    local ok, err = pcall(panel.draw_tabs)
    if not ok then error(err, 0) end
    return true
end

function UI.draw_tab(gg_, Ed_, U_)
    if Ed ~= Ed_ or U ~= U_ then UI.attach(Gear, Ed_, U_) end
    ST.lastTab = now()
    local gg, t = g(), theme()
    local d = Gear.data()
    local w = M.data.who()
    if not (d and w) then
        U.wrapped(t.muted, 'Gear Gambits: waiting for your character.')
        return true
    end
    ST.char, ST.job = w.name, M.data.job_code(w.job)
    ensure_modes(d)
    ST.ui = Gear.ui_state()
    ST.rects, ST.texts = {}, {}
    local panel, why = ensure_panel()
    if not panel then
        U.wrapped(t.gold, 'The Gear tab could not start: ' .. tostring(why))
        return true
    end
    ST.icons.begin_frame()
    -- ("there are 3 different scroll down bars") the panel has no scrolling box of its own: it is part of the page, and the
    -- page's one scrollbar shows only when the window is too small for it. The status line (what the last button did) sits above the panel,
    -- where it is seen without scrolling, and always has its room.
    local W_, H_ = U.available(), U.available_h()
    local pr = probe()
    if pr and pr.on() then
        pr.begin(g(), now)
        pr.watch('tab.available', W_, H_)
        pr.watch('tab.status_line', (ST.status and now() - ST.status.at < 12) and 'text' or 'blank')
    end
    if ST.status and now() - ST.status.at < 12 then
        U.colored(t.text, U.fit_px(ST.status.text, W_))
    else
        gg.Dummy({ 1, lh() })
    end
    if ST.want then panel.tab(ST.want.tab) end
    local okd, err = pcall(panel.frame)
    if ST.want then
        -- the panel starts a character and job over when it first sees them: the set is chosen after that frame
        if ST.want.set then
            local have = false
            for _, n in ipairs(M.sets.set_names(d)) do if n == ST.want.set then have = true end end
            if have then panel.select(ST.want.set) else say('There is no set called ' .. ST.want.set .. ' for ' .. tostring(ST.job) .. '.') end
        end
        ST.want = nil
    end
    if not okd then U.wrapped(t.gold, 'The Gear panel stopped: ' .. tostring(err):match('^[^\n]*')) end
    draw_popups(d)
    ST.W = W_
    return true
end

-- the Player view shows another tab: nothing to do (the draft stays, the unsaved dot stays)
function UI.idle() end

return UI
