--[[
gio_text.lua: readers for everything that is "just sets": pasted tables, forum / FFXIAH style lists, JSON, CSV, and Gambits' own export.
All of them return the same result shape as the Lua readers (see gr_gear_io.lua). Sets only, except the Gambits export, which also carries the lines.
]]

local T = {}
local mods
function T.init(m) mods = m end

local function new_result(fmt, ctx)
    return { format = fmt, file = ctx.file, char = ctx.char, job = ctx.job, sets = {}, order = {}, dynamic = {}, modes = {}, lines = {}, unconverted = {},
        libs = {}, warnings = {}, stubbed = {}, functions = {}, converted_from = {} }
end

local function take_tree(res, tree)
    res.sets, res.order, res.dynamic = tree.sets, tree.order, tree.dynamic
    for _, d in ipairs(res.dynamic) do res.warnings[#res.warnings + 1] = 'set ' .. d.set .. ', slot ' .. d.slot .. ': ' .. d.why end
end

-- ---------------------------------------------------------------- a Lua table or set fragment (sets.idle = {...}, or a bare { head = ... })
function T.read_lua_table(text, ctx)
    ctx = ctx or {}
    local Sb, Tree = mods.sandbox, mods.tree
    local res = new_result('table', ctx)
    local body = text:gsub('^%s+', '')
    local box = Sb.new({ slot_name = mods.sets.slot_name, towns = mods.util.TOWNS })
    if body:sub(1, 1) == '{' or body:match('^return%s*{') then
        local src = body:match('^return') and body or ('return ' .. body)
        local ok, r = box.run(src, '=table')
        if ok and type(r) == 'table' then
            Sb.freeze(r)
            take_tree(res, Tree.walk(r, { root_name = 'Imported' }))
            res.method = 'run'
            return res
        end
        res.warnings[#res.warnings + 1] = 'the table did not run: ' .. tostring(r)
    else
        local ok, err = box.run(text, '=table')
        if not ok then res.warnings[#res.warnings + 1] = 'the text did not run cleanly: ' .. tostring(err) end
        local sets_root = rawget(box.env, 'sets')
        if type(sets_root) == 'table' then Sb.freeze(sets_root) end
        local tree = type(sets_root) == 'table' and Tree.walk(sets_root, { skip = { naked = true } }) or { sets = {}, order = {}, dynamic = {} }
        if next(tree.sets) then take_tree(res, tree) res.method = 'run' return res end
    end
    local st = mods.static.parse(text)
    Sb.freeze(st.sets)
    take_tree(res, Tree.walk(st.sets, { root_name = 'Imported' }))
    res.method = 'parsed'
    res.warnings[#res.warnings + 1] = 'the sets were read without running the text (static parse)'
    return res
end

-- ---------------------------------------------------------------- labelled lines:  Head: Walahra Turban   /   head="X",   /   Main - Excalibur
local LABEL_ALIAS = { lear = 'ear1', rear = 'ear2', lring = 'ring1', rring = 'ring2', leftear = 'ear1', rightear = 'ear2', leftring = 'ring1', rightring = 'ring2',
    ears = 'ear1', rings = 'ring1', ranged = 'range', ammunition = 'ammo' }
local function slot_of_label(label, seen)
    local key = label:lower():gsub('[%.%s_%-]', '')
    local nth = key:match('(%d)$')
    local base = key:gsub('%d$', '')
    local slot = LABEL_ALIAS[key] or mods.sets.slot_name(key) or mods.sets.slot_name(base)
    if not slot then return nil end
    if (slot == 'ear1' or slot == 'ring1') and (base == 'ear' or base == 'ring' or base == 'ears' or base == 'rings') then
        if nth == '2' then return base:sub(1, 4) == 'ring' and 'ring2' or 'ear2' end
        -- a plain "Ear" / "Ring": the first one is slot 1, the next one slot 2
        if seen and seen[slot] then return slot == 'ear1' and 'ear2' or 'ring2' end
    end
    return slot
end

function T.read_labelled(text, ctx)
    ctx = ctx or {}
    local res = new_result('paste', ctx)
    local cur, curname, seen = nil, nil, {}
    local function close()
        if cur and next(cur) then
            local name = curname or 'Imported'
            if res.sets[name] then name = name .. ' ' .. (#res.order + 1) end
            res.sets[name] = cur
            res.order[#res.order + 1] = name
        end
        cur, curname, seen = nil, nil, {}
    end
    for line in (text .. '\n'):gmatch('(.-)\r?\n') do
        local l = line:gsub('^%s+', ''):gsub('%s+$', ''):gsub('^[%-%*%d%.%)]+%s+', '')
        if not l:find('[:=]') then l = l:gsub('^(%a[%a%s%.]-)%s+%-%s+', '%1: ') end        -- "Main - Excalibur"
        if l ~= '' then
            local label, value = l:match('^"?([%a][%a%s%.%_%-]-)"?%s*[:=]%s*(.-)%s*,?%s*$')
            local slot = label and slot_of_label(label, seen)
            if slot and value and value ~= '' then
                value = value:gsub('^["\']', ''):gsub('["\'],?$', ''):gsub(',$', '')
                local it = mods.tree.item(value)
                if it then
                    cur = cur or {}
                    cur[slot] = it
                    seen[slot] = true
                end
            else
                -- a header line starts the next set:  "Idle:"  "== Idle =="  "sets.idle = {"  "Idle"
                local header = l:match('^=+%s*(.-)%s*=+$') or l:match('^sets%.([%w_%.]+)%s*=') or l:match('^#+%s*(.-)$') or l:match('^(.-):$')
                if not header and not l:find('[:=,"]') and #l < 40 then header = l end
                if header and header ~= '' then
                    close()
                    curname = header
                end
            end
        end
    end
    close()
    return res
end

-- ---------------------------------------------------------------- JSON
function T.read_json(text, ctx)
    ctx = ctx or {}
    local res = new_result('json', ctx)
    local v, why = mods.json.decode(text)
    if type(v) ~= 'table' then res.warnings[#res.warnings + 1] = 'not valid JSON: ' .. tostring(why) return res end
    local root = v
    if type(v.sets) == 'table' then root = v.sets end
    take_tree(res, mods.tree.walk(root, { root_name = 'Imported' }))
    if type(v.list) == 'table' and type(v.list.lines) == 'table' then
        res.lines = mods.util.copy(v.list.lines)
        res.format = 'json'
    end
    if type(v.char) == 'string' then res.char = res.char or v.char end
    if type(v.job) == 'string' then res.job = res.job or v.job end
    return res
end

-- ---------------------------------------------------------------- CSV: a header row of slot names, one set per row
local function csv_row(line)
    local out, i, n = {}, 1, #line
    while i <= n + 1 do
        local c = line:sub(i, i)
        if c == '"' then
            local j, buf = i + 1, {}
            while j <= n do
                local d = line:sub(j, j)
                if d == '"' then
                    if line:sub(j + 1, j + 1) == '"' then buf[#buf + 1] = '"' j = j + 2 else break end
                else buf[#buf + 1] = d j = j + 1 end
            end
            out[#out + 1] = table.concat(buf)
            i = j + 2
        else
            local j = line:find(',', i, true) or (n + 1)
            out[#out + 1] = line:sub(i, j - 1):gsub('^%s+', ''):gsub('%s+$', '')
            i = j + 1
        end
    end
    return out
end

function T.read_csv(text, ctx)
    ctx = ctx or {}
    local res = new_result('csv', ctx)
    local rows = {}
    for line in (text .. '\n'):gmatch('(.-)\r?\n') do
        if line:gsub('%s', '') ~= '' then rows[#rows + 1] = csv_row(line) end
    end
    if #rows < 2 then res.warnings[#res.warnings + 1] = 'a CSV needs a header row and at least one set' return res end
    local head = rows[1]
    local cols, namecol = {}, nil
    for i, h in ipairs(head) do
        local slot = slot_of_label(h, nil)
        if slot and not cols[i] then cols[i] = slot
        elseif not namecol and (h:lower() == 'set' or h:lower() == 'name' or h:lower() == 'set name') then namecol = i end
    end
    for r = 2, #rows do
        local set = {}
        for i, slot in pairs(cols) do
            local v = rows[r][i]
            if v and v ~= '' then
                local it = mods.tree.item(v)
                if it then set[slot] = it end
            end
        end
        if next(set) then
            local name = (namecol and rows[r][namecol] ~= '' and rows[r][namecol]) or ('Set ' .. (r - 1))
            res.sets[name] = set
            res.order[#res.order + 1] = name
        end
    end
    return res
end

-- ---------------------------------------------------------------- Gambits' own export (lossless: sets, lines, modes)
function T.read_gambits_export(text, ctx)
    ctx = ctx or {}
    local res = new_result('gambits-export', ctx)
    local _, body = text:match('%-%-%[(=*)%[%s*GAMBITS%-GEAR%-DATA[^\n]*\n(.-)\n?%]%1%]')
    if not body then res.warnings[#res.warnings + 1] = 'the GAMBITS-GEAR data block is missing' return res end
    local v, why = mods.json.decode(body)
    if type(v) ~= 'table' then res.warnings[#res.warnings + 1] = 'the data block is not valid: ' .. tostring(why) return res end
    res.char = res.char or v.char
    res.job = res.job or v.job
    local S = mods.sets
    for name, set in pairs(type(v.sets) == 'table' and v.sets or {}) do
        res.sets[name] = (S.norm_set(set))
        res.order[#res.order + 1] = name
    end
    table.sort(res.order, function(a, b) return a:lower() < b:lower() end)
    if type(v.lines) == 'table' then res.lines = mods.util.copy(v.lines) end
    if type(v.modes) == 'table' then
        for k, o in pairs(v.modes) do res.modes[k] = mods.util.copy(o) end
    end
    if type(v.values) == 'table' then res.mode_values = mods.util.copy(v.values) end
    res.converted_from[#res.converted_from + 1] = { fn = 'GAMBITS-GEAR block', lines = #res.lines }
    return res
end

return T
