--[[
gear_emu/gr_gs_files.lua: where a GearSwap Lua lives and what it may touch on disk.

Layout, under <addon config>/gearswap/ :
    data/<PlayerName>/     <Name>_<JOB>.lua and the helper files of that character
    data/common/           shared files
    data/                  loose files: <Name>.lua, <JOB>.lua, default.lua
    libs/                  the player's OWN Mote / Selindrile / other libs (copied in by the player, never shipped)
    export/                //gs export output (the only folder a Lua may WRITE, besides state/)
    state/                 a per-file scratch folder a Lua may write

Job file search (the first hit wins; directories are searched in this order, and inside one directory the names in this order):
    1. an explicit file given to /gs load
    2. <Name>_<JOB>.lua, <Name>-<JOB>.lua (short job code, then the long job name)
    3. <Name>.lua
    4. <JOB>.lua (short, then long)
    5. default.lua
include / require search: include_path(sub) first, then data/<PlayerName>/, data/common/, data/, libs/.

The sandboxed `io` works only through the host's read / write (deps), only inside this folder, never with `..` or an absolute path,
and only writes under export/ and state/. Nothing here ever reaches os.execute or a real file handle.
]]

local F = {}

local deps = {}
local J
function F.init(d, json)
    deps = d or {}
    J = json
end

local function lower(s) return tostring(s or ''):lower() end

function F.root()
    local r = deps.root and deps.root() or nil
    if not r then return nil end
    return (r:gsub('\\', '/')) .. 'gearswap/'
end

-- ---------------------------------------------------------------- path rules
-- a relative path inside the gearswap folder, normalised, or nil, why. Absolute paths, drive letters and `..` are refused.
function F.clean(rel)
    if type(rel) ~= 'string' or rel == '' then return nil, 'empty path' end
    rel = rel:gsub('\\', '/')
    if rel:sub(1, 1) == '/' or rel:match('^%a:') or rel:sub(1, 2) == '~/' then return nil, 'absolute path' end
    if rel:find('%z') then return nil, 'bad path' end
    local parts = {}
    for piece in rel:gmatch('[^/]+') do
        if piece == '..' then return nil, 'path goes up a folder' end
        if piece ~= '.' then parts[#parts + 1] = piece end
    end
    if #parts == 0 then return nil, 'empty path' end
    return table.concat(parts, '/')
end

local WRITABLE = { export = true, state = true }
function F.writable(rel)
    local top = rel:match('^([^/]+)/')
    return top ~= nil and WRITABLE[top] == true
end

function F.read(rel)
    local clean, why = F.clean(rel)
    if not clean then return nil, why end
    local root = F.root()
    if not root then return nil, 'no config folder' end
    local text = deps.read and deps.read(root .. clean) or nil
    if text == nil then return nil, 'not found' end
    return text, clean
end

function F.write(rel, text)
    local clean, why = F.clean(rel)
    if not clean then return false, why end
    if not F.writable(clean) then return false, 'a Lua may only write under export/ and state/' end
    local root = F.root()
    if not root or not deps.write then return false, 'no config folder' end
    local dir = clean:match('^(.*)/[^/]+$')
    if dir and deps.mkdir then deps.mkdir(root .. dir) end
    return deps.write(root .. clean, tostring(text))
end

-- the files of a folder (names only). Falls back to nothing when the host cannot list.
function F.list(rel)
    local root = F.root()
    if not root or not deps.list_files then return {} end
    local out = deps.list_files(root .. (rel or '')) or {}
    return out
end

-- a file name that exists in `dir` ignoring case, or nil. Without a host listing it tries the exact name.
function F.exists(dir, name)
    local want = lower(name)
    local rel = (dir ~= '' and (dir .. '/') or '') .. name
    for _, f in ipairs(F.list(dir)) do
        if lower(f) == want then return (dir ~= '' and (dir .. '/') or '') .. f end
    end
    if deps.list_files == nil and F.read(rel) ~= nil then return rel end
    return nil
end

-- ---------------------------------------------------------------- the job file
function F.job_candidates(name, short, long)
    local out = {}
    local function add(n) out[#out + 1] = n .. '.lua' end
    local longs = {}
    if long and long ~= '' then
        longs[#longs + 1] = long
        local nosp = long:gsub('%s+', '')
        if nosp ~= long then longs[#longs + 1] = nosp end
    end
    for _, sep in ipairs({ '_', '-' }) do
        add(name .. sep .. short)
        for _, l in ipairs(longs) do add(name .. sep .. l) end
    end
    add(name)
    add(short)
    for _, l in ipairs(longs) do add(l) end
    out[#out + 1] = 'default.lua'
    return out
end

function F.job_dirs(name)
    return { 'data/' .. name, 'data/common', 'data' }
end

-- find the Lua for this character and job. Returns the relative path or nil, the list of places looked at.
function F.find_job_file(name, short, long, explicit)
    local tried = {}
    if explicit and explicit ~= '' then
        local clean = F.clean(explicit)
        if clean then
            local cands = { clean, 'data/' .. name .. '/' .. clean, 'data/common/' .. clean, 'data/' .. clean }
            local withExt = clean:lower():match('%.lua$') and nil or (clean .. '.lua')
            if withExt then
                cands[#cands + 1] = withExt
                cands[#cands + 1] = 'data/' .. name .. '/' .. withExt
                cands[#cands + 1] = 'data/common/' .. withExt
                cands[#cands + 1] = 'data/' .. withExt
            end
            for _, c in ipairs(cands) do
                tried[#tried + 1] = c
                local dir, base = c:match('^(.*)/([^/]+)$')
                local hit = dir and F.exists(dir, base) or (F.read(c) ~= nil and c or nil)
                if hit then return hit, tried end
            end
        end
        return nil, tried
    end
    local names = F.job_candidates(name, short, long)
    for _, dir in ipairs(F.job_dirs(name)) do
        for _, n in ipairs(names) do
            tried[#tried + 1] = dir .. '/' .. n
            local hit = F.exists(dir, n)
            if hit then return hit, tried end
        end
    end
    return nil, tried
end

-- include / require search. `extra` = folders added first by include_path(). Returns the relative path or nil.
function F.find_include(file, name, extra)
    local base = file:gsub('\\', '/')
    if not base:lower():match('%.lua$') then base = base .. '.lua' end
    local clean = F.clean(base)
    if not clean then return nil, 'refused path' end
    local dirs = {}
    for _, x in ipairs(extra or {}) do
        local c = F.clean(x)
        if c then
            dirs[#dirs + 1] = 'data/' .. name .. '/' .. c
            dirs[#dirs + 1] = 'data/' .. c
            dirs[#dirs + 1] = c
        end
    end
    for _, d in ipairs({ 'data/' .. name, 'data/common', 'data', 'libs' }) do dirs[#dirs + 1] = d end
    for _, d in ipairs(dirs) do
        local sub, leaf = clean:match('^(.*)/([^/]+)$')
        local dir = sub and (d .. '/' .. sub) or d
        local hit = F.exists(dir, leaf or clean)
        if hit then return hit end
    end
    return nil, 'not found: ' .. clean
end

-- ---------------------------------------------------------------- content hash (consent per file hash, C.1)
function F.hash(text)
    local a, b = 5381, 52711
    for i = 1, #text do
        local c = text:byte(i)
        a = (a * 33 + c) % 4294967296
        b = (b * 31 + c + i) % 4294967296
    end
    return string.format('%08x%08x', a, b)
end

local trusted
local function trust_load()
    if trusted then return trusted end
    trusted = {}
    local text = F.read('trusted.json')
    if text and J then
        local v = J.decode(text)
        if type(v) == 'table' and type(v.hashes) == 'table' then
            for k, on in pairs(v.hashes) do if on == true then trusted[k] = true end end
        end
    end
    return trusted
end

function F.is_trusted(hash) return trust_load()[hash] == true end

function F.trust(hash)
    trust_load()[hash] = true
    local root = F.root()
    if root and deps.write and J then
        if deps.mkdir then deps.mkdir(root) end
        local text = J.encode({ hashes = trusted })
        if text then deps.write(root .. 'trusted.json', text) end
    end
end

function F.reset() trusted = nil end

-- ---------------------------------------------------------------- the sandboxed io library
-- Returns an `io` table for user code. Files are held in memory; a write goes out through deps.write on close / flush.
function F.make_io(note)
    local io_ = {}
    local function refuse(why) if note then note('io: ' .. tostring(why)) end return nil, tostring(why) end

    local function reader(text)
        local pos = 1
        local h = { _closed = false }
        local function read_one(fmt)
            if pos > #text and fmt ~= '*a' and fmt ~= 'a' then return nil end
            if fmt == '*a' or fmt == 'a' or fmt == '*all' then
                local out = text:sub(pos)
                pos = #text + 1
                return out
            elseif fmt == '*l' or fmt == 'l' or fmt == '*L' or fmt == 'L' or fmt == nil then
                if pos > #text then return nil end
                local e = text:find('\n', pos, true)
                local line
                if e then line = text:sub(pos, e - 1) pos = e + 1 else line = text:sub(pos) pos = #text + 1 end
                return (line:gsub('\r$', ''))
            elseif fmt == '*n' or fmt == 'n' then
                local s, e = text:find('^%s*[+-]?%d+%.?%d*', pos)
                if not s then return nil end
                local n = tonumber(text:sub(s, e))
                pos = e + 1
                return n
            elseif type(fmt) == 'number' then
                local out = text:sub(pos, pos + fmt - 1)
                pos = pos + fmt
                return out ~= '' and out or nil
            end
            return nil
        end
        function h.read(self, ...)
            local n = select('#', ...)
            if n == 0 then return read_one('*l') end
            local out = {}
            for i = 1, n do out[i] = read_one((select(i, ...))) end
            return (rawget(table, 'unpack') or unpack)(out, 1, n)
        end
        function h.lines(self) return function() return read_one('*l') end end
        function h.seek(self, whence, off)
            whence, off = whence or 'cur', off or 0
            if whence == 'set' then pos = off + 1 elseif whence == 'end' then pos = #text + 1 + off else pos = pos + off end
            return pos - 1
        end
        function h.close(self) self._closed = true return true end
        function h.write() return nil, 'file not open for writing' end
        function h.flush() return true end
        function h.setvbuf() return true end
        return h
    end

    local function writer(rel, initial)
        local buf = { initial or '' }
        local h = { _closed = false }
        local function flush()
            local text = table.concat(buf)
            if #text > 1048576 then
                if note then note('io: ' .. rel .. ' is larger than 1 MB, not written') end
                return false
            end
            local ok, why = F.write(rel, text)
            if not ok and note then note('io: could not write ' .. rel .. ': ' .. tostring(why)) end
            return ok
        end
        function h.write(self, ...)
            for i = 1, select('#', ...) do buf[#buf + 1] = tostring((select(i, ...))) end
            return self
        end
        function h.flush() return flush() end
        function h.close(self) self._closed = true flush() return true end
        function h.read() return nil, 'file not open for reading' end
        function h.lines() return function() return nil end end
        function h.seek() return 0 end
        function h.setvbuf() return true end
        return h
    end

    function io_.open(path, mode)
        local clean, why = F.clean(path)
        if not clean then return refuse(why) end
        mode = tostring(mode or 'r')
        if mode:find('[wa+]') then
            if not F.writable(clean) then return refuse('a Lua may only write under export/ and state/') end
            local initial = ''
            if mode:find('a', 1, true) then initial = F.read(clean) or '' end
            return writer(clean, initial)
        end
        local text = F.read(clean)
        if text == nil then return nil, clean .. ': No such file or directory' end
        return reader(text)
    end

    function io_.lines(path)
        local h, why = io_.open(path, 'r')
        if not h then error(why or 'cannot open file', 2) end
        return h:lines()
    end

    function io_.close(h) if h and h.close then return h:close() end return true end
    function io_.type(h) if type(h) == 'table' and h.close then return h._closed and 'closed file' or 'file' end return nil end
    function io_.popen() return refuse('popen is not available') end
    function io_.tmpfile() return refuse('tmpfile is not available') end
    function io_.write() return refuse('stdout is not available') end
    function io_.read() return refuse('stdin is not available') end
    io_.stdout, io_.stderr, io_.stdin = nil, nil, nil
    return io_
end

return F
