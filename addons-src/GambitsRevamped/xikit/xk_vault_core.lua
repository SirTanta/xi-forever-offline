--[[
xk_vault_core.lua: the shared vault core of xikit (one source, copied byte for byte into both addons, tests/shared).
Settings, path discovery and the marker file, hashing, managed blocks, atomic writes, the small JSON state files, and the write
queue with its budget. The names a product shows (vault folder, marker file, state folder, block tag, fence language) come from
the product profile handed to new(); the reader also accepts the legacy names listed in the profile, so one vault serves both addons.

HARD RULES: nothing here sends a chat line, a packet or a command. It reads and writes plain files inside the vault folder only,
inside pcall, never in combat, never per frame beyond a 2 ms slice. Text outside a managed block is never touched. A folder without
the marker file is read only. OFF by default (cfg.on): with it off nothing reads, writes or polls.

new(profile) returns an independent core. profile = { folder, marker, state_dir, tag, fence, legacy = { {folder, marker, state_dir, tag}, ... } }
]]

local M = { VERSION = 1 }

function M.new(P)
P = P or {}
P.folder = P.folder or 'XIVault'
P.marker = P.marker or '.xi-vault'
P.state_dir = P.state_dir or '_xi'
P.tag = P.tag or 'xi'
P.fence = P.fence or 'xi'
P.legacy = P.legacy or {}

local C = { VERSION = 1, MARKER = P.marker, STATE_DIR = P.state_dir, FOLDER = P.folder, TAG = P.tag, FENCE = P.fence, PROFILE = P }

C.cfg = {
    on = false,        -- the product's vault switch (default OFF)
    up = true,         -- write-back: read the player's edits as PENDING changes (only matters when on)
    path = '',         -- an explicit vault folder; '' = find it
    MAX_BYTES = 64 * 1024,
    MAX_EDITABLE = 400,
    PASS_GAP = 10,     -- seconds between two down passes
    NOTE_GAP = 0.25,   -- seconds between two note writes
    PER_PASS = 20,     -- notes per pass
    FRAME_MS = 2,      -- budget of one tick slice
    POLL_GAP = 20,     -- seconds between two up polls (one note each)
    RETRY_GAP = 60,    -- seconds before a failed (unwritable) vault is tried again
}

-- ---------------------------------------------------------------- file layer (replaceable: the tests use a fake one)
local function default_fs()
    local fs = {}
    function fs.read(path, max)
        local ok, f = pcall(io.open, path, 'rb')
        if not ok or not f then return nil end
        local okR, text = pcall(f.read, f, max or C.cfg.MAX_BYTES)
        pcall(f.close, f)
        if not okR or type(text) ~= 'string' then return nil end
        return text
    end
    function fs.write(path, text)
        local ok, f = pcall(io.open, path, 'wb')
        if not ok or not f then return false end
        local okW = pcall(f.write, f, text)
        local okF = pcall(f.flush, f)
        local okC = pcall(f.close, f)
        return okW and okF and okC
    end
    function fs.rename(a, b) local ok, r = pcall(os.rename, a, b) return ok and r ~= nil and r ~= false end
    function fs.remove(p) local ok, r = pcall(os.remove, p) return ok and r ~= nil and r ~= false end
    function fs.exists(p)
        if ashita and ashita.fs and type(ashita.fs.exists) == 'function' then
            local ok, v = pcall(ashita.fs.exists, p)
            if ok then return v == true end
        end
        local ok, f = pcall(io.open, p, 'rb')
        if ok and f then pcall(f.close, f) return true end
        return false
    end
    function fs.mkdir(p)
        if ashita and ashita.fs and type(ashita.fs.create_dir) == 'function' then
            local ok = pcall(ashita.fs.create_dir, p)
            return ok
        end
        return false
    end
    function fs.list(dir, pattern, recursive)
        local a = ashita and ashita.fs
        if a and type(a.get_dir) == 'function' then
            local ok, t = pcall(a.get_dir, dir, pattern or '.*', recursive == true)
            if ok and type(t) == 'table' then return t end
        end
        return nil
    end
    return fs
end
C.fs = default_fs()

function C.set_fs(fs) C.fs = fs or default_fs() end

-- ---------------------------------------------------------------- small helpers
function C.sep(p)
    p = tostring(p or ''):gsub('\\', '/')
    if p ~= '' and not p:match('/$') then p = p .. '/' end
    return p
end

local function fnv_bit(s)
    local bit = bit
    local h = 0x811C9DC5
    for i = 1, #s do
        h = bit.bxor(h, s:byte(i))
        -- h * 16777619 mod 2^32 without overflow: 16777619 = 2^24 + 403
        h = (bit.lshift(h, 24) + h * 403) % 4294967296
    end
    return string.format('%08x', h % 4294967296)
end

local function fnv_plain(s)
    local h = 5381
    for i = 1, #s do h = (h * 33 + s:byte(i)) % 4294967296 end
    return string.format('%08x', h)
end

-- 32 bit FNV-1a of a string (a plain fallback hash when there is no bit library); 8 hex digits
function C.hash(s)
    s = tostring(s or '')
    if type(bit) == 'table' and bit.bxor and bit.lshift then
        local ok, h = pcall(fnv_bit, s)
        if ok then return h end
    end
    return fnv_plain(s)
end

-- the text of a block as it is hashed: LF line ends, no trailing blanks per line, no leading or trailing blank lines
function C.norm(s)
    s = tostring(s or ''):gsub('\r\n', '\n'):gsub('\r', '\n')
    local lines = {}
    for line in (s .. '\n'):gmatch('(.-)\n') do lines[#lines + 1] = (line:gsub('%s+$', '')) end
    while #lines > 0 and lines[1] == '' do table.remove(lines, 1) end
    while #lines > 0 and lines[#lines] == '' do lines[#lines] = nil end
    return table.concat(lines, '\n')
end

function C.hash_text(s) return C.hash(C.norm(s)) end

-- ---------------------------------------------------------------- minimal JSON (state.json, pending.json): tables, strings, numbers, booleans
local function esc(s)
    return (s:gsub('[%c"\\]', function(c)
        local map = { ['"'] = '\\"', ['\\'] = '\\\\', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t' }
        return map[c] or string.format('\\u%04x', c:byte())
    end))
end

local function is_array(t)
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    if n == 0 then return true end
    for i = 1, n do if t[i] == nil then return false end end
    return true
end

function C.json_encode(v, depth)
    depth = depth or 0
    local tv = type(v)
    if depth > 12 then return 'null' end
    if tv == 'string' then return '"' .. esc(v) .. '"' end
    if tv == 'number' then return (v ~= v or v == math.huge or v == -math.huge) and 'null' or string.format('%.14g', v) end
    if tv == 'boolean' then return v and 'true' or 'false' end
    if tv ~= 'table' then return 'null' end
    local out = {}
    if is_array(v) then
        for i = 1, #v do out[#out + 1] = C.json_encode(v[i], depth + 1) end
        return '[' .. table.concat(out, ',') .. ']'
    end
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = tostring(k) end
    table.sort(keys)
    for _, k in ipairs(keys) do
        local val = v[k]
        if val == nil then val = v[tonumber(k)] end
        out[#out + 1] = '"' .. esc(k) .. '":' .. C.json_encode(val, depth + 1)
    end
    return '{' .. table.concat(out, ',') .. '}'
end

function C.json_decode(text)
    local pos = 1
    local function ws() pos = text:find('[^ \t\r\n]', pos) or #text + 1 end
    local value
    local function str()
        local out = {}
        pos = pos + 1
        while pos <= #text do
            local c = text:sub(pos, pos)
            if c == '"' then pos = pos + 1 return table.concat(out) end
            if c == '\\' then
                local n = text:sub(pos + 1, pos + 1)
                local map = { n = '\n', r = '\r', t = '\t', b = '\b', f = '\f', ['"'] = '"', ['\\'] = '\\', ['/'] = '/' }
                if n == 'u' then
                    local code = tonumber(text:sub(pos + 2, pos + 5), 16) or 63
                    out[#out + 1] = code < 128 and string.char(code) or '?'
                    pos = pos + 6
                else
                    out[#out + 1] = map[n] or n
                    pos = pos + 2
                end
            else
                out[#out + 1] = c
                pos = pos + 1
            end
        end
        error('unterminated string')
    end
    function value()
        ws()
        local c = text:sub(pos, pos)
        if c == '{' then
            local t = {}
            pos = pos + 1
            ws()
            if text:sub(pos, pos) == '}' then pos = pos + 1 return t end
            while true do
                ws()
                local k = str()
                ws()
                if text:sub(pos, pos) ~= ':' then error('colon') end
                pos = pos + 1
                t[k] = value()
                ws()
                local d = text:sub(pos, pos)
                pos = pos + 1
                if d == '}' then return t end
                if d ~= ',' then error('comma') end
            end
        elseif c == '[' then
            local t = {}
            pos = pos + 1
            ws()
            if text:sub(pos, pos) == ']' then pos = pos + 1 return t end
            while true do
                t[#t + 1] = value()
                ws()
                local d = text:sub(pos, pos)
                pos = pos + 1
                if d == ']' then return t end
                if d ~= ',' then error('comma') end
            end
        elseif c == '"' then
            return str()
        elseif text:sub(pos, pos + 3) == 'true' then pos = pos + 4 return true
        elseif text:sub(pos, pos + 4) == 'false' then pos = pos + 5 return false
        elseif text:sub(pos, pos + 3) == 'null' then pos = pos + 4 return nil
        end
        local num = text:match('^-?%d+%.?%d*[eE]?[+-]?%d*', pos)
        if not num or num == '' then error('value') end
        pos = pos + #num
        return tonumber(num)
    end
    local ok, v = pcall(value)
    if not ok then return nil, tostring(v) end
    return v
end

-- ---------------------------------------------------------------- discovery
-- the vault: an explicit folder, else the sibling vault folder of the addon folder (product name first, then the legacy names), else a walk up at most 5 levels.
-- Returns { path = '<dir>/', marker = true|false } or nil. A folder without the marker is read only.
function C.find(addonPath, override)
    local fs = C.fs
    local function probe(p)
        p = C.sep(p)
        local marker = fs.read(p .. C.MARKER, 256) ~= nil
        if not marker then
            for _, L in ipairs(P.legacy) do
                if fs.read(p .. L.marker, 256) ~= nil then marker = true break end
            end
        end
        if marker or fs.exists(p) then return { path = p, marker = marker } end
        return nil
    end
    if override and override ~= '' then return probe(override) end
    local base = C.sep(addonPath)
    if base == '' then return nil end
    local names = { P.folder }
    for _, L in ipairs(P.legacy) do names[#names + 1] = L.folder end
    local parent = base:gsub('[^/]+/$', '')
    if parent ~= '' and parent ~= base then
        for _, n in ipairs(names) do
            local r = probe(parent .. n .. '/')
            if r then return r end
        end
    end
    local p = base
    for _ = 1, 5 do
        for _, n in ipairs(names) do
            local cand = p .. n .. '/'
            if fs.read(cand .. C.MARKER, 256) then return { path = cand, marker = true } end
            for _, L in ipairs(P.legacy) do
                if fs.read(cand .. L.marker, 256) then return { path = cand, marker = true } end
            end
        end
        local up = p:gsub('[^/]+/$', '')
        if up == p or up == '' then break end
        p = up
    end
    return nil
end

-- ---------------------------------------------------------------- managed blocks
-- <!-- <tag>:begin id=list gb_hash=3f9c1a07 base_hash=3f9c1a07 edit=1 --> ... <!-- <tag>:end -->
-- The reader accepts the product tag and every legacy tag; the writer uses the product tag only.
local BEGIN_PAT = '<!%-%- ([%w_]+):begin ([^>]-)%-%->'
local END_TAG = '<!-- ' .. P.tag .. ':end -->'
local TAGS = { [P.tag] = true }
for _, L in ipairs(P.legacy) do TAGS[L.tag] = true end

local function parse_attrs(s)
    local a = {}
    for k, v in s:gmatch('([%w_%-]+)=([^%s]+)') do a[k] = v end
    return a
end

-- every block of a note: { id, attrs, first, last (byte range of the markers and all between), body (between the markers) }
function C.blocks(text)
    local out, pos = {}, 1
    while true do
        local s, e, tag, attrText = text:find(BEGIN_PAT, pos)
        if not s then break end
        if not TAGS[tag] then pos = e + 1 goto continue end
        local es, ee = text:find('<!-- ' .. tag .. ':end -->', e + 1, true)
        if not es then break end
        local attrs = parse_attrs(attrText)
        out[#out + 1] = { id = attrs.id, attrs = attrs, first = s, last = ee, body = text:sub(e + 1, es - 1), tag = tag }
        pos = ee + 1
        ::continue::
    end
    return out
end

function C.find_block(text, id)
    for _, b in ipairs(C.blocks(text)) do if b.id == id then return b end end
    return nil
end

function C.marker(id, attrs)
    local keys = { 'fmt', 'gb_hash', 'base_hash', 'edit' }
    local parts = { 'id=' .. id }
    for _, k in ipairs(keys) do
        if attrs and attrs[k] ~= nil then parts[#parts + 1] = k .. '=' .. tostring(attrs[k]) end
    end
    return '<!-- ' .. P.tag .. ':begin ' .. table.concat(parts, ' ') .. ' -->'
end

-- the editable fence of a block body: the text between ```<fence> and the closing ``` (nil when there is none)
function C.fence(body, lang)
    local s, e = body:find('```' .. (lang or P.fence) .. '[^\n]*\n')
    if not s then return nil end
    local close = body:find('\n```', e, true)
    if not close then return nil end
    return body:sub(e + 1, close)
end

-- a complete block text: marker, body, end tag
function C.render_block(id, body, attrs)
    return C.marker(id, attrs) .. '\n' .. body:gsub('^\n+', ''):gsub('\n+$', '') .. '\n' .. END_TAG
end

-- replace one block in the note text; the rest is returned byte for byte. nil when the block is missing.
function C.replace_block(text, id, blockText)
    local b = C.find_block(text, id)
    if not b then return nil end
    return text:sub(1, b.first - 1) .. blockText .. text:sub(b.last + 1)
end

-- ---------------------------------------------------------------- front matter
function C.split_front(text)
    local head, rest = text:match('^%-%-%-\r?\n(.-)\r?\n%-%-%-[ \t]*\r?\n?(.*)$')
    if not head then return nil, text end
    return head, rest
end

local function front_get(head, key)
    for line in head:gmatch('[^\r\n]+') do
        local k, v = line:match('^([%w_%-]+):%s*(.-)%s*$')
        if k == key then return v end
    end
    return nil
end
C.front_get = front_get

local OWNED = { type = true, job = true, tier = true, id = true, status = true, updated = true, gb_schema = true, owner = true, scope = true,
    char = true, mate = true, category = true }

-- the keys the writer owns are set; every other line (keys and tags the player added) is kept as it is
function C.set_front(text, fields, order)
    local head, rest = C.split_front(text)
    local lines, seen = {}, {}
    if head then
        for line in head:gmatch('[^\r\n]+') do
            local k = line:match('^([%w_%-]+):')
            if k and fields[k] ~= nil and OWNED[k] then
                lines[#lines + 1] = k .. ': ' .. tostring(fields[k])
                seen[k] = true
            else
                lines[#lines + 1] = line
            end
        end
    end
    for _, k in ipairs(order or {}) do
        if fields[k] ~= nil and not seen[k] then lines[#lines + 1] = k .. ': ' .. tostring(fields[k]) seen[k] = true end
    end
    return '---\n' .. table.concat(lines, '\n') .. '\n---\n' .. rest
end

-- ---------------------------------------------------------------- atomic write
-- <name>.gbtmp, then the old one aside as .gbold, the new one in place, the old one deleted. A crash leaves the old or the new note.
function C.write_atomic(path, text)
    local fs = C.fs
    local tmp, old = path .. '.gbtmp', path .. '.gbold'
    local dir = path:match('^(.*)/[^/]+$')
    if dir and not fs.exists(dir) then
        -- create each missing level
        local built = ''
        for part in (dir .. '/'):gmatch('([^/]*)/') do
            built = built == '' and (part == '' and '/' or part) or (built:match('/$') and built .. part or built .. '/' .. part)
            if built ~= '' and built ~= '/' and not built:match('^%a:$') and not fs.exists(built) then fs.mkdir(built) end
        end
    end
    if not fs.write(tmp, text) then pcall(fs.remove, tmp) return false, 'cannot write' end
    local had = fs.exists(path)
    if had then
        pcall(fs.remove, old)
        if not fs.rename(path, old) then pcall(fs.remove, tmp) return false, 'cannot replace' end
    end
    if not fs.rename(tmp, path) then
        if had then fs.rename(old, path) end
        pcall(fs.remove, tmp)
        return false, 'cannot replace'
    end
    if had then pcall(fs.remove, old) end
    return true
end

-- startup: a leftover .gbold with no note is the old note (restore it), with a note it is garbage; .gbtmp is garbage
function C.repair(root)
    local fs = C.fs
    local list = fs.list(root, '.*%.gb[a-z]+$', true) or fs.list(root, '.*', true)
    local n = 0
    for _, name in ipairs(list or {}) do
        name = tostring(name):gsub('\\', '/')
        local full = name:match('^%a:/') and name or (root .. name)
        if full:match('%.gbold$') then
            local target = full:gsub('%.gbold$', '')
            if fs.exists(target) then fs.remove(full) else fs.rename(full, target) end
            n = n + 1
        elseif full:match('%.gbtmp$') then
            fs.remove(full)
            n = n + 1
        end
    end
    return n
end

-- ---------------------------------------------------------------- state files (<state dir>/state.json, pending.json)
C.S = { hashes = {}, skip = {}, notes = {} } -- hashes[rel#block] = { gb, base }; skip[rel] = true (no markers)

function C.state_path(root, name) return root .. C.STATE_DIR .. '/' .. name end

function C.load_json(root, name)
    local text = C.fs.read(C.state_path(root, name), 512 * 1024)
    if not text then return nil end
    local v = C.json_decode(text)
    return type(v) == 'table' and v or nil
end

function C.save_json(root, name, value)
    return C.write_atomic(C.state_path(root, name), C.json_encode(value) .. '\n')
end

-- ---------------------------------------------------------------- the write queue with its budget
-- items: { key, fn = function() -> true | false, why } ; the same key replaces the older item (the newest state wins)
function C.queue_new()
    return { list = {}, byKey = {}, last = -1000 }
end

function C.queue_put(q, key, fn)
    if q.byKey[key] then
        q.byKey[key].fn = fn
    else
        local item = { key = key, fn = fn }
        q.list[#q.list + 1] = item
        q.byKey[key] = item
    end
end

-- one slice: at most `perPass` items per pass, one per NOTE_GAP, stops when the frame budget is spent; nothing runs in combat
function C.queue_drain(q, nowT, inCombat, clock)
    if inCombat or #q.list == 0 then return 0 end
    clock = clock or os.clock
    local started, done = clock(), 0
    if #q.list > 0 and nowT - q.last >= C.cfg.NOTE_GAP and (clock() - started) * 1000 < C.cfg.FRAME_MS then
        local item = table.remove(q.list, 1)
        q.byKey[item.key] = nil
        q.last = nowT
        local ok = pcall(item.fn)
        done = done + 1
        if not ok then q.errors = (q.errors or 0) + 1 end
        -- one note per NOTE_GAP: the next one waits for the next tick that is far enough away
    end
    return done
end

return C
end

return M
