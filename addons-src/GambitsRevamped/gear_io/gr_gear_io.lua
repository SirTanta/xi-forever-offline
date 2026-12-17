--[[
gr_gear_io.lua: Gear Gambits IMPORT / EXPORT, the facade. Loaded by gr_gear.lua (Gear.io()) only when the Gear Gambits flag is ON.

  IO.init(deps)                         deps: load(name), root() (config folder with a trailing slash), read(path), write(path, text), mkdir(dir),
                                        list_files(dir) -> { basenames }, now(), gear (the gr_gear facade, optional), owned(name) -> true / false / nil,
                                        sets / lists / json (the core modules; loaded through deps.load when not given)
  IO.detect(text, filename)             -> kind
  IO.import_text(text, opts)            -> result (sets, lines, modes, report fields); nothing is stored
  IO.import_file(path, opts)            read and import a file
  IO.report(result)                     -> { 'line', ... } what converted, what needs full-Lua mode, missing items
  IO.apply(result, opts)                store the result for a character and job (never overwrites a set the player edited)
  IO.diff(result, char, job)            what a re-import would change
  IO.scan(char)                         the files in the character's drop folder, with new / changed / same
  IO.poll(now)                          every few seconds: new or changed files of the current character (and job); applies them when auto is on
  IO.export_gearswap / export_luashitacast / export_plain / export_json / export_csv    text
  IO.export_to_file(kind, char, job)    writes under <config>/gearswap/export/ and returns the path

A RESULT: { format, file, char, job, sets = { name = set }, order, modes = { Name = { options } }, lines = { line, ... }, unconverted = { { what, why, from, to } },
  libs, warnings, dynamic, stubbed, functions, converted_from, verdict, converted_all, stats, hash, missing }
]]

local IO = { VERSION = 1 }
IO.PATHS = { data = 'gearswap/data/', libs = 'gearswap/libs/', export = 'gearswap/export/' }

local deps = {}
local mods = {}
local ST = { pending = {}, lastPoll = 0, known = {} }
IO._ST = ST

-- the supported formats (the table the report and the docs show)
IO.FORMATS = {
    { id = 'gearswap', name = 'Windower GearSwap Lua (plain)', where = 'GearSwap/data/<Name>_<JOB>.lua', support = 'full logic; sets and lines',
      note = 'The file is run in a restricted sandbox to read the sets. precast, midcast, status_change, buff_change are called with made-up actions to find their lines.' },
    { id = 'gearswap-mote', name = 'GearSwap with Mote-Include', where = 'same, plus libs/Mote-*.lua', support = 'full logic; sets and lines',
      note = 'job_setup, user_setup and init_gear_sets run with a stub Mote-Include. Your own Mote libraries are never run or copied.' },
    { id = 'gearswap-sel', name = 'GearSwap with Selindrile (Sel-Include)', where = 'same, plus libs/Sel-*.lua', support = 'sets and lines (best effort)',
      note = 'Same reader as Mote. Auto-buff and HUD code is not converted.' },
    { id = 'gs-export', name = 'GearSwap //gs export output', where = 'GearSwap/data/export/*.lua', support = 'sets only', note = 'sets.exported becomes the set Exported.' },
    { id = 'luashitacast', name = 'LuAshitacast Lua (Ashita v4)', where = 'config/addons/luashitacast/<Char>_<Id>/<JOB>.lua', support = 'full logic; sets and lines',
      note = 'gFunc and gData are mocks; HandleDefault, HandlePrecast, HandleMidcast, HandleAbility, HandleWeaponskill, HandleItem, HandlePreshot, HandleMidshot are called to find lines.' },
    { id = 'ashitacast-xml', name = 'Ashitacast XML (Ashita v3)', where = 'config/ashitacast/<Name>_<Id>/<JOB>.xml', support = 'sets and lines',
      note = 'Plain if / elseif / else rules with equip; a <var> that a command cycles becomes a mode.' },
    { id = 'spellcast-xml', name = 'Spellcast XML (Windower)', where = 'Spellcast/data/<Name>_<JOB>.xml', support = 'sets and lines', note = 'Same reader as Ashitacast XML.' },
    { id = 'paste', name = 'Pasted lists (FFXIAH, forum)', where = 'clipboard or .txt', support = 'sets only', note = 'Lines like Head: X, or head="X",; a header line starts the next set.' },
    { id = 'table', name = 'Lua set tables', where = '.lua or pasted', support = 'sets only', note = 'sets.idle = { ... } or a bare { head = ... } table.' },
    { id = 'json', name = 'JSON', where = '.json', support = 'sets only (lines when present)', note = 'A set, a map of sets, or a Gambits gear file.' },
    { id = 'csv', name = 'CSV', where = '.csv', support = 'sets only', note = 'A header row of slot names; one set per row (optional set / name column).' },
    { id = 'gambits-export', name = 'Gambits own export', where = '.lua with a GAMBITS-GEAR header', support = 'sets and lines, lossless', note = 'The round trip: export, edit anywhere, import again.' },
}

-- ---------------------------------------------------------------- setup
function IO.init(d)
    deps = d or {}
    ST.pending, ST.known, ST.lastPoll = {}, {}, 0
    local ld = deps.load or function(name) return dofile((deps.addon_path or '') .. name .. '.lua') end
    local function gio(name) return ld('gear_io/' .. name) end
    local m = {}
    m.util = gio('gio_util')
    m.xml = gio('gio_xml')
    m.sandbox = gio('gio_sandbox')
    m.tree = gio('gio_tree')
    m.convert = gio('gio_convert')
    m.static = gio('gio_static')
    m.gearswap = gio('gio_gearswap')
    m.ashita = gio('gio_ashita')
    m.text = gio('gio_text')
    m.export = gio('gio_export')
    m.json = deps.json or ld('gr_gear_json')
    m.sets = deps.sets or ld('gr_gear_sets')
    m.lists = deps.lists or ld('gr_gear_lists')
    if not deps.sets then m.sets.init({ root = deps.root, read = deps.read, write = deps.write, mkdir = deps.mkdir, list_dir = deps.list_files }, m.json) end
    for _, name in ipairs({ 'tree', 'convert', 'static', 'gearswap', 'ashita', 'text', 'export' }) do
        if m[name].init then m[name].init(m) end
    end
    mods = m
    IO.mods = m
    return IO
end

local function now() return deps.now and deps.now() or os.clock() end
local function say(t) if deps.say then deps.say(t) end end

-- ---------------------------------------------------------------- detection
local function first_tag(text)
    local tag = text:match('<%s*([%a_][%w_%-]*)')
    return tag and tag:lower() or nil
end

local function count_labels(text)
    local n = 0
    for line in text:gmatch('[^\r\n]+') do
        if not line:find('[:=]') then line = line:gsub('^(%s*%a[%a%s%.]-)%s+%-%s+', '%1: ') end
        local label, value = line:match('^%s*[%-%*]?%s*"?([%a][%a%s%.%_%-]-)"?%s*[:=]%s*(.-)%s*,?%s*$')
        if label and value and value ~= '' then
            local key = label:lower():gsub('[%.%s_%-]', ''):gsub('%d$', '')
            if mods.sets.slot_name(key) or ({ lear = 1, rear = 1, lring = 1, rring = 1, ranged = 1, ammunition = 1 })[key] then n = n + 1 end
        end
    end
    return n
end

-- detect(text, filename) -> kind, label
function IO.detect(text, filename)
    text = tostring(text or '')
    local ext = tostring(filename or ''):match('%.(%w+)$')
    ext = ext and ext:lower() or ''
    local head = text:sub(1, 800)
    if head:find('GAMBITS%-GEAR v1') then return 'gambits-export' end
    local trimmed = text:gsub('^\239\187\191', ''):gsub('^%s+', '')
    if trimmed:sub(1, 1) == '<' then
        local tag = first_tag(trimmed:gsub('<%?.-%?>', ''):gsub('<!%-%-.-%-%->', ''))
        if tag == 'spellcast' then return 'spellcast-xml' end
        if tag == 'ashitacast' then return 'ashitacast-xml' end
        return 'unknown', 'XML that is not Spellcast or Ashitacast'
    end
    local c = trimmed:sub(1, 1)
    if (c == '{' or c == '[') and ext ~= 'lua' then
        local v = mods.json.decode(trimmed)
        if type(v) == 'table' then return 'json' end
    end
    if text:find('profile%.Sets') or text:find('gFunc%.') or text:find('gData%.') then return 'luashitacast' end
    if text:find('function%s+get_sets') or text:find('init_gear_sets') or text:find('Mote%-Include') or text:find('Sel%-Include')
        or (text:find('function%s+precast%s*%(') and text:find('sets%.')) then
        return 'gearswap'
    end
    if text:find('sets%.exported') then return 'gs-export' end
    if text:find('sets%s*[%.%[]') and text:find('=') then return 'table' end
    if c == '{' or trimmed:match('^return%s*{') then return 'table' end
    if ext == 'csv' then return 'csv' end
    local first = text:match('^[^\r\n]+') or ''
    if select(2, first:gsub(',', '')) >= 2 then
        local hits = 0
        for h in first:gmatch('[^,]+') do
            if mods.sets.slot_name((h:lower():gsub('[%.%s_%-]', ''))) then hits = hits + 1 end
        end
        if hits >= 2 then return 'csv' end
    end
    if count_labels(text) >= 2 then return 'paste' end
    return 'unknown'
end

-- ---------------------------------------------------------------- files
local function root() return deps.root and deps.root() or nil end

local function safe_rel(name)
    name = tostring(name or ''):gsub('\\', '/')
    if name:find('%.%.') or name:sub(1, 1) == '/' or name:find('^%a:') then return nil end
    return name
end

-- the folders an include / require is searched in (the character's folder first, then common, data, libs)
local function include_dirs(char)
    local r = root()
    if not r then return {} end
    local d = r .. IO.PATHS.data
    local out = {}
    if char then out[#out + 1] = d .. tostring(char) .. '/' end
    out[#out + 1] = d .. 'common/'
    out[#out + 1] = d
    out[#out + 1] = r .. IO.PATHS.libs
    return out
end

local function make_resolver(char)
    return function(name)
        name = safe_rel(name)
        if not name or not deps.read then return nil end
        for _, dir in ipairs(include_dirs(char)) do
            for _, n in ipairs({ name, name .. '.lua' }) do
                local t = deps.read(dir .. n)
                if t then return t end
            end
        end
        return nil
    end
end

-- ---------------------------------------------------------------- import
local function count(t) local n = 0 for _ in pairs(t or {}) do n = n + 1 end return n end

-- sets a handler wore inline (inline1, inline2...) get a name from the line that uses them: "Custom Cure IV"
function IO.name_inline_sets(res)
    local rename = {}
    local taken = {}
    for n in pairs(res.sets) do taken[n:lower()] = true end
    for _, ln in ipairs(res.lines) do
        if ln.act and ln.act.type == 'wear_set' then
            for part in tostring(ln.act.set):gmatch('[^+]+') do
                if part:match('^inline%d+$') and not rename[part] then
                    local label
                    for _, c in ipairs(ln.when or {}) do
                        if c.cond == 'action_name' then label = c.args.name
                        elseif c.cond == 'action_skill' and not label then label = c.args.skill
                        elseif c.cond == 'has_status' and not label then label = c.args.effect
                        elseif c.cond == 'phase' and not label then label = c.args.phase end
                    end
                    local base = 'Custom ' .. tostring(label or part)
                    local name, n = base, 1
                    while taken[name:lower()] do n = n + 1 name = base .. ' ' .. n end
                    taken[name:lower()] = true
                    rename[part] = name
                end
            end
        end
    end
    if next(rename) == nil then return end
    for old, new in pairs(rename) do
        res.sets[new], res.sets[old] = res.sets[old], nil
        for i, n in ipairs(res.order) do if n == old then res.order[i] = new end end
    end
    for _, ln in ipairs(res.lines) do
        if ln.act and ln.act.type == 'wear_set' then
            local parts = {}
            for part in tostring(ln.act.set):gmatch('[^+]+') do parts[#parts + 1] = rename[part] or part end
            ln.act.set = table.concat(parts, '+')
        end
    end
end

-- import_text(text, opts): opts = { file, char, job, format (force), resolve, owned }
function IO.import_text(text, opts)
    opts = opts or {}
    text = tostring(text or '')
    local U = mods.util
    local info = U.parse_path(opts.file or '')
    local ctx = { file = opts.file, char = opts.char or info.char, job = opts.job or info.job, resolve = opts.resolve or make_resolver(opts.char or info.char) }
    local kind = opts.format or IO.detect(text, opts.file)
    local res
    if kind == 'gearswap' then
        res = mods.gearswap.read(text, ctx)
    elseif kind == 'gs-export' then
        ctx.format, ctx.sets_only = 'gs-export', true
        res = mods.gearswap.read(text, ctx)
    elseif kind == 'luashitacast' then
        res = mods.ashita.read_luashitacast(text, ctx)
    elseif kind == 'spellcast-xml' or kind == 'ashitacast-xml' then
        res = mods.ashita.read_xml(text, ctx)
    elseif kind == 'table' then
        res = mods.text.read_lua_table(text, ctx)
    elseif kind == 'paste' then
        res = mods.text.read_labelled(text, ctx)
    elseif kind == 'json' then
        res = mods.text.read_json(text, ctx)
    elseif kind == 'csv' then
        res = mods.text.read_csv(text, ctx)
    elseif kind == 'gambits-export' then
        res = mods.text.read_gambits_export(text, ctx)
    else
        res = { format = 'unknown', file = opts.file, sets = {}, order = {}, dynamic = {}, modes = {}, lines = {}, unconverted = {}, libs = {}, warnings = {
            'I could not tell what kind of file this is. Supported: GearSwap Lua, GS export, LuAshitacast, Ashitacast / Spellcast XML, pasted lists, Lua tables, JSON, CSV.' },
            stubbed = {}, functions = {}, converted_from = {} }
    end
    -- the format id the report uses (Mote / Selindrile are shapes of GearSwap files)
    res.kind = kind
    if kind == 'gearswap' then
        if res.variant == 'mote' then res.format = 'gearswap-mote' elseif res.variant == 'selindrile' then res.format = 'gearswap-sel' end
    end
    res.char = res.char or ctx.char
    res.job = res.job or ctx.job
    local base = opts.file and (tostring(opts.file):gsub('^.*[/\\]', '')) or nil
    res.key = (base and base ~= '') and base or ('paste-' .. U.hash(text):sub(1, 6))
    res.hash = U.hash(text)
    res.size = #text

    IO.name_inline_sets(res)

    -- verdict
    local nl = #res.lines
    if kind == 'gearswap' or kind == 'luashitacast' then
        if res.can_run then res.verdict = 'full logic' elseif nl > 0 then res.verdict = 'sets + converted lines' else res.verdict = 'sets only' end
    elseif kind == 'spellcast-xml' or kind == 'ashitacast-xml' or kind == 'gambits-export' then
        res.verdict = nl > 0 and 'sets + converted lines' or 'sets only'
    elseif kind == 'json' then
        res.verdict = nl > 0 and 'sets + converted lines' or 'sets only'
    else
        res.verdict = 'sets only'
    end
    -- command entries (send_command / lockstyle) are named for the player but do not change the verdict
    local nunconv = 0
    for _, u in ipairs(res.unconverted) do if u.kind ~= 'command' then nunconv = nunconv + 1 end end
    res.converted_all = (nl > 0) and nunconv == 0
    res.needs_full_lua = (kind == 'gearswap' or kind == 'luashitacast') and nunconv > 0

    -- missing items (needs a way to ask what the character owns)
    res.missing = {}
    local owned = opts.owned or deps.owned
    if owned then
        for _, name in ipairs(res.order) do
            local set = res.sets[name]
            for _, slot in ipairs(mods.sets.SLOTS) do
                local it = set and set[slot]
                if it and it.name then
                    local ok, have = pcall(owned, it.name)
                    if ok and have == false then res.missing[#res.missing + 1] = { set = name, slot = slot, name = it.name } end
                end
            end
        end
    end
    -- sets no line wears (the player drags them onto a moment, or ignores them)
    local used = {}
    for _, ln in ipairs(res.lines) do
        if ln.act and ln.act.type == 'wear_set' then
            for part in tostring(ln.act.set):gmatch('[^+]+') do used[part] = true end
        end
    end
    res.unused = {}
    for _, name in ipairs(res.order) do if not used[name] then res.unused[#res.unused + 1] = name end end
    res.stats = { sets = count(res.sets), unused = #res.unused, lines = nl, unassigned = res.unassigned and #res.unassigned or 0, dynamic = #res.dynamic, unconverted = nunconv,
        missing = #res.missing, modes = count(res.modes) }
    return res
end

function IO.import_file(path, opts)
    opts = opts or {}
    local text = deps.read and deps.read(path)
    if not text then return nil, 'cannot read ' .. tostring(path) end
    opts.file = opts.file or path
    return IO.import_text(text, opts)
end

-- ---------------------------------------------------------------- the report
local function format_label(res)
    for _, f in ipairs(IO.FORMATS) do if f.id == res.format then return f.name end end
    return res.format
end

function IO.report(res)
    local out = {}
    local function add(t) out[#out + 1] = t end
    add(string.format('%s: %s', res.file or 'pasted text', format_label(res)))
    if res.char or res.job then add(string.format('Character %s, job %s.', tostring(res.char or '?'), tostring(res.job or '?'))) end
    add(string.format('Sets: %d%s.', res.stats.sets, res.stats.dynamic > 0 and (' (' .. res.stats.dynamic .. ' item(s) computed by the file, left out)') or ''))
    if res.stats.lines > 0 then
        add(string.format('Gear Gambit lines: %d converted.', res.stats.lines))
        if res.stats.unused > 0 then add(string.format('Sets no line wears yet: %d (%s).', res.stats.unused, table.concat(res.unused, ', '))) end
    end
    local modes = {}
    for k, opts in pairs(res.modes) do modes[#modes + 1] = k .. ' (' .. table.concat(opts, ', ') .. ')' end
    table.sort(modes)
    if #modes > 0 then add('Modes: ' .. table.concat(modes, '; ') .. '.') end
    add('Support: ' .. tostring(res.verdict) .. '.')
    local left, rest = {}, {}
    for _, u in ipairs(res.unconverted) do
        if u.kind == 'command' then left[#left + 1] = u.what .. (u.detail and (' (' .. u.detail .. ')') or '') else rest[#rest + 1] = u end
    end
    if res.converted_all then
        add('Converted 100 percent: every recognised branch became a line.')
    end
    if #left > 0 then add(string.format('%d left behind: %s.', #left, table.concat(left, ', '))) end
    if not res.converted_all and res.stats.unconverted > 0 then
        if #rest > 0 then add(string.format('Not converted: %d item(s).', #rest)) end
        local shown = 0
        for _, u in ipairs(rest) do
            shown = shown + 1
            if shown > 12 then add('  and ' .. (#rest - 12) .. ' more.') break end
            local where = u.from and (u.to and u.from ~= u.to and string.format(' (lines %d to %d)', u.from, u.to) or string.format(' (line %d)', u.from)) or ''
            add('  ' .. tostring(u.what) .. where .. ': ' .. tostring(u.why))
        end
        if res.needs_full_lua then add('The rest needs full-Lua mode (your file runs the logic), or you add the missing lines by hand in the editor.') end
    end
    if #res.libs > 0 then
        local names = {}
        for _, l in ipairs(res.libs) do names[#names + 1] = l.name .. (l.family ~= 'file' and (' [' .. l.family .. ']') or '') end
        add('Libraries: ' .. table.concat(names, ', ') .. '.')
    end
    if #res.missing > 0 then
        add(string.format('Missing items: %d.', #res.missing))
        for i, m in ipairs(res.missing) do
            if i > 8 then add('  and ' .. (#res.missing - 8) .. ' more.') break end
            add(string.format('  %s / %s: %s', m.set, m.slot, m.name))
        end
    end
    for i, w in ipairs(res.warnings) do
        if i > 8 then add('  and ' .. (#res.warnings - 8) .. ' more warnings.') break end
        add('Note: ' .. w)
    end
    return out
end

-- ---------------------------------------------------------------- applying a result
local function set_sig(set) return mods.sets.signature(set) end

-- load the data table of a character and job: the live one when it is the current job, else from disk
local function load_data(char, job)
    local g = deps.gear
    if g and g.data then
        local w = g._ST
        if w and w.char == char and w.job == job and w.data then return w.data, 'live' end
        local cur = g.data()
        if cur and w and w.char == char and w.job == job then return cur, 'live' end
    end
    local d, status = mods.sets.load(char, job)
    return d, status
end

local function save_data(char, job, data, mode)
    if mode == 'live' and deps.gear and deps.gear.save then return deps.gear.save() end
    return mods.sets.save(char, job, data)
end

-- the name a set of the file has in the player's data: the new one when the player renamed it (data.list.imports[key].renamed_from[file name] = new name)
local function followed(imp, name)
    return imp and imp.renamed_from and imp.renamed_from[name] or name
end

-- apply(res, opts): opts = { char, job, pick = { name = true } (default all), overwrite = false, data (use this table instead of loading) }
-- returns { added = {}, updated = {}, same = {}, kept = {}, lines = n, saved = bool, why }
function IO.apply(res, opts)
    opts = opts or {}
    local S, L = mods.sets, mods.lists
    local char, job = opts.char or res.char, opts.job or res.job
    local out = { added = {}, updated = {}, same = {}, kept = {}, lines = 0, saved = false }
    if not char or not job then out.why = 'the character and the job must be known' return out end
    local data, mode = opts.data, 'given'
    if not data then data, mode = load_data(char, job) end
    if not data then out.why = 'no data to write to' return out end
    local key = res.key
    data.list = data.list or L.new_list(job, 'Advanced')
    data.list.imports = data.list.imports or {}
    local imp = data.list.imports[key]
    imp = imp or { sets = {} }
    for _, name in ipairs(res.order) do
        if not opts.pick or opts.pick[name] then
            local new = res.sets[name]
            local at = followed(imp, name)         -- the player renamed this set: the file's set goes on updating it under its new name
            local cur = data.sets[at]
            if not cur then
                data.sets[at] = S.norm_set(S.plain(new))
                out.added[#out.added + 1] = at
                imp.sets[at] = set_sig(data.sets[at])
            elseif set_sig(cur) == set_sig(new) then
                out.same[#out.same + 1] = at
                imp.sets[at] = set_sig(cur)
            elseif opts.overwrite or (imp.sets[at] ~= nil and imp.sets[at] == set_sig(cur)) then
                -- the player did not touch it since the last import (or asked for it): take the new one
                data.sets[at] = S.norm_set(S.plain(new))
                out.updated[#out.updated + 1] = at
                imp.sets[at] = set_sig(data.sets[at])
            else
                out.kept[#out.kept + 1] = at          -- edited by the player, or a set of theirs with this name: never replaced silently
            end
        end
    end
    -- the lines: the ones from an earlier import of this file are replaced, the player's own lines stay
    if #res.lines > 0 then
        local keep = {}
        for _, ln in ipairs(data.list.lines or {}) do
            if ln.imp ~= key then keep[#keep + 1] = ln end
        end
        data.list.lines = keep
        for _, ln in ipairs(res.lines) do
            local copy = mods.util.copy(ln)
            copy.id = L.next_id(data.list)
            copy.imp = key
            if copy.act and copy.act.type == 'wear_set' and imp.renamed_from and imp.renamed_from[copy.act.set] then
                copy.act.set = imp.renamed_from[copy.act.set]
            end
            data.list.lines[#data.list.lines + 1] = copy
            out.lines = out.lines + 1
        end
    end
    -- modes
    data.modes = data.modes or {}
    data.list.mode_options = data.list.mode_options or {}
    for k, opts2 in pairs(res.modes) do
        data.list.mode_options[k] = mods.util.copy(opts2)
        local cur = res.mode_values and res.mode_values[k] or data.modes[k]
        if cur == nil then cur = opts2[1] end
        data.modes[k] = cur
    end
    imp.hash, imp.format, imp.at = res.hash, res.format, now()
    data.list.imports[key] = imp
    local ok, why = save_data(char, job, data, mode)
    out.saved = ok == true
    if not ok then out.why = tostring(why) end
    return out
end

-- diff(res, char, job): what applying this result now would do
function IO.diff(res, char, job)
    char, job = char or res.char, job or res.job
    local out = { added = {}, removed = {}, changed = {}, kept_edited = {}, same = {} }
    local data = load_data(char, job)
    if not data then return out end
    local imp = data.list and data.list.imports and data.list.imports[res.key]
    local mine = {}                                -- the names the file's sets have in the player's data
    for _, name in ipairs(res.order) do
        local at = followed(imp, name)
        mine[at] = true
        local cur = data.sets[at]
        if not cur then out.added[#out.added + 1] = at
        elseif set_sig(cur) == set_sig(res.sets[name]) then out.same[#out.same + 1] = at
        elseif imp and imp.sets[at] == set_sig(cur) then out.changed[#out.changed + 1] = at
        else out.kept_edited[#out.kept_edited + 1] = at end
    end
    if imp then
        for name in pairs(imp.sets) do
            if not mine[name] and not res.sets[name] then out.removed[#out.removed + 1] = name end
        end
        table.sort(out.removed)
    end
    out.lines_changed = true
    if data.list and #res.lines > 0 then
        local old = {}
        for _, ln in ipairs(data.list.lines or {}) do
            if ln.imp == res.key then old[#old + 1] = mods.lists.line_text(ln) end
        end
        local new = {}
        for _, ln in ipairs(res.lines) do new[#new + 1] = mods.lists.line_text(ln) end
        out.lines_changed = table.concat(old, '\n') ~= table.concat(new, '\n')
    end
    return out
end

-- ---------------------------------------------------------------- the drop folder
local SOURCE_EXT = { lua = true, xml = true, json = true, csv = true, txt = true }

function IO.folder(char)
    local r = root()
    if not r then return nil end
    return r .. IO.PATHS.data .. (mods.util.safe_name(tostring(char or '')):gsub('[^%w_%-]', '_')) .. '/'
end

local function list_dir_files(dir)
    if deps.list_files then
        local ok, list = pcall(deps.list_files, dir)
        if ok and type(list) == 'table' then return list end
    end
    return {}
end

-- candidate files for a character: <Name>_<JOB>.ext or <JOB>.ext in data/<Name>/, and <Name>_<JOB>.ext loose in data/
function IO.scan(char)
    local U = mods.util
    local r = root()
    if not r or not char then return {} end
    local out, seen = {}, {}
    local function consider(dir, loose)
        for _, name in ipairs(list_dir_files(dir)) do
            local info = U.parse_filename(name)
            if SOURCE_EXT[info.ext] and info.job and not seen[name:lower()] then
                local mine = (info.char == nil and not loose) or (info.char and info.char:lower() == tostring(char):lower())
                if mine then
                    local path = dir .. name
                    local text = deps.read and deps.read(path)
                    if text then
                        seen[name:lower()] = true
                        local h = U.hash(text)
                        local status = 'new'
                        local data = load_data(char, info.job)
                        local imp = data and data.list and data.list.imports and data.list.imports[name]
                        if imp then status = (imp.hash == h) and 'same' or 'changed' end
                        out[#out + 1] = { path = path, name = name, job = info.job, hash = h, status = status, ext = info.ext }
                    end
                end
            end
        end
    end
    consider(IO.folder(char), false)
    consider(r .. IO.PATHS.data, true)
    table.sort(out, function(a, b) return a.name:lower() < b.name:lower() end)
    return out
end

-- one pass: new or changed files of the current character. With opts.auto the ones for the CURRENT job are imported at once (nothing the player
-- edited is replaced); the others wait in IO.pending for the UI. Returns the list of what happened.
function IO.poll(t, opts)
    opts = opts or {}
    t = t or now()
    if not opts.force and ST.lastPoll and t - ST.lastPoll < (opts.every or 10) then return {} end
    ST.lastPoll = t
    local g = deps.gear
    if g and g.data then pcall(g.data) end            -- makes the facade load the current character and job
    local who = g and g._ST and { name = g._ST.char, job = g._ST.job }
    local char, job = opts.char or (who and who.name), opts.job or (who and who.job)
    if not char then return {} end
    local events = {}
    for _, c in ipairs(IO.scan(char)) do
        if c.status ~= 'same' then
            local res = IO.import_file(c.path, { file = c.name, char = char, job = c.job, owned = opts.owned })
            if res then
                local ev = { name = c.name, job = c.job, status = c.status, result = res }
                if opts.auto and c.job == job then
                    ev.applied = IO.apply(res, { char = char, job = c.job })
                else
                    ST.pending[c.name] = ev
                end
                events[#events + 1] = ev
            end
        else
            ST.pending[c.name] = nil
        end
    end
    return events
end

function IO.pending() return ST.pending end

-- ---------------------------------------------------------------- export
local function data_of(char, job, data)
    if data then return data end
    local d = load_data(char, job)
    -- the lines of an export are the Wear rows of the main Gambit list (the older list is only where an import first lands): a row you made is in the file
    local g = deps.gear
    if d and g and g.export_lines and g._ST and g._ST.job == job then
        local copy = {}
        for k, v in pairs(d) do copy[k] = v end
        local list = {}
        for k, v in pairs(d.list or {}) do list[k] = v end
        list.lines = g.export_lines(d)
        copy.list = list
        return copy
    end
    return d
end

function IO.export_gearswap(char, job, data) return mods.export.gearswap(char, job, data_of(char, job, data)) end
function IO.export_luashitacast(char, job, data) return mods.export.luashitacast(char, job, data_of(char, job, data)) end
function IO.export_plain(char, job, data) return mods.export.plain(char, job, data_of(char, job, data)) end
function IO.export_json(char, job, data) return mods.export.json(char, job, data_of(char, job, data)) end
function IO.export_csv(char, job, data) return mods.export.csv(char, job, data_of(char, job, data)) end

local EXPORT_FILE = { gearswap = { '%s_%s.lua', 'export_gearswap' }, luashitacast = { '%s.lua', 'export_luashitacast', true }, plain = { '%s_%s_sets.lua', 'export_plain' },
    json = { '%s_%s.json', 'export_json' }, csv = { '%s_%s.csv', 'export_csv' } }

-- writes under <config>/gearswap/export/ only. Returns the path, or nil + why.
function IO.export_to_file(kind, char, job, data)
    local spec = EXPORT_FILE[kind]
    if not spec then return nil, 'unknown export kind ' .. tostring(kind) end
    local r = root()
    if not r or not deps.write then return nil, 'no config folder' end
    local text, why = IO[spec[2]](char, job, data)
    if not text then return nil, why end
    local safe_char = tostring(char):gsub('[^%w_%-]', '_')
    local dir = r .. IO.PATHS.export
    if spec[3] then dir = dir .. 'luashitacast/' .. safe_char .. '/' end
    local file = spec[3] and string.format(spec[1], job) or string.format(spec[1], safe_char, job)
    local path = dir .. file
    if deps.mkdir then deps.mkdir(dir) end
    local ok, err = deps.write(path, text)
    if not ok then return nil, tostring(err) end
    return path
end

-- ---------------------------------------------------------------- commands: /gambit gear import|export|folder|report
function IO.command(words)
    local sub = tostring(words[1] or ''):lower()
    local g = deps.gear
    local who = g and g._ST
    local char, job = who and who.char, who and who.job
    if sub == 'folder' then
        say('Drop your GearSwap / LuAshitacast / Ashitacast files for ' .. tostring(char or 'your character') .. ' into ' .. tostring(IO.folder(char or '')) ..
            '  (name them <Name>_<JOB>.lua or .xml).')
    elseif sub == 'scan' or sub == 'import' then
        if not char then say('Not in game yet.') return end
        local found = IO.scan(char)
        if #found == 0 then say('No files for ' .. char .. ' in ' .. tostring(IO.folder(char)) .. '.') return end
        for _, c in ipairs(found) do
            if sub == 'scan' or c.status == 'same' then
                say(string.format('%s (%s): %s', c.name, c.job, c.status))
            else
                local res = IO.import_file(c.path, { file = c.name, char = char, job = c.job })
                local rep = res and IO.report(res) or { 'could not read ' .. c.name }
                for _, l in ipairs(rep) do say(l) end
                if res and (not words[2] or words[2]:lower() == c.job:lower() or words[2]:lower() == 'all') then
                    local ap = IO.apply(res, { char = char, job = c.job })
                    say(string.format('Applied %s: %d new set(s), %d updated, %d kept (you edited them), %d line(s)%s.', c.name, #ap.added, #ap.updated, #ap.kept, ap.lines,
                        ap.saved and '' or ('; NOT saved: ' .. tostring(ap.why))))
                end
            end
        end
    elseif sub == 'export' then
        local kind = tostring(words[2] or 'gearswap'):lower()
        if not char or not job then say('Not in game yet.') return end
        local path, why = IO.export_to_file(kind, char, job)
        say(path and ('Exported to ' .. path) or ('Export failed: ' .. tostring(why)))
    else
        say('use /gambit gear import [JOB|all] | scan | folder | export gearswap|luashitacast|plain|json|csv')
    end
end

return IO
