--[[
gear_emu/gr_gs_lib.lua: the small utility libraries a GearSwap Lua expects (T{} tables, S{} sets, L{} lists, extra string / table / math
functions). CLEAN ROOM: written from the documented behaviour of the Windower libs, not copied from them.

Everything here is pure Lua (no game access). The sandbox (gr_gs_env.lua) hands each loaded file its OWN copies of string / table / math
with the extras added, and the real string metatable gets the string extras once (a string method call like s:split(',') uses it).
]]

local Lib = {}

local unpack_ = rawget(table, 'unpack') or unpack

-- ---------------------------------------------------------------- table extras (plain functions, also the methods of T{})
local TX = {}

function TX.length(t)
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    return n
end

function TX.contains(t, v)
    for _, x in pairs(t) do if x == v then return true end end
    return false
end

function TX.containskey(t, k) return rawget(t, k) ~= nil end

function TX.find(t, f)
    if type(f) ~= 'function' then
        local want = f
        f = function(x) return x == want end
    end
    for k, v in pairs(t) do if f(v, k) then return k, v end end
    return nil
end

function TX.copy(t, deep)
    local out = {}
    for k, v in pairs(t) do
        if deep and type(v) == 'table' then out[k] = TX.copy(v, true) else out[k] = v end
    end
    return setmetatable(out, getmetatable(t))
end

function TX.append(t, v) t[#t + 1] = v return t end

function TX.extend(t, other)
    for _, v in ipairs(other) do t[#t + 1] = v end
    return t
end

function TX.reverse(t)
    local out, n = {}, #t
    for i = 1, n do out[i] = t[n - i + 1] end
    return setmetatable(out, getmetatable(t))
end

function TX.map(t, f)
    local out = {}
    for k, v in pairs(t) do out[k] = f(v, k) end
    return setmetatable(out, getmetatable(t))
end

function TX.filter(t, f)
    local out, arr = {}, #t > 0
    for k, v in pairs(t) do
        if f(v, k) then
            if arr then out[#out + 1] = v else out[k] = v end
        end
    end
    return setmetatable(out, getmetatable(t))
end

function TX.reduce(t, f, init)
    local acc = init
    for _, v in ipairs(t) do
        if acc == nil then acc = v else acc = f(acc, v) end
    end
    return acc
end

function TX.keyset(t)
    local out = {}
    for k in pairs(t) do out[k] = true end
    return setmetatable(out, Lib.SET_META)
end

function TX.keys(t)
    local out = {}
    for k in pairs(t) do out[#out + 1] = k end
    return out
end

function TX.with(t, key, value)
    for _, v in pairs(t) do
        if type(v) == 'table' and v[key] == value then return v end
    end
    return nil
end

function TX.reassign(t, other)
    for k in pairs(t) do t[k] = nil end
    for k, v in pairs(other) do t[k] = v end
    return t
end

function TX.clear(t) for k in pairs(t) do t[k] = nil end return t end

function TX.empty(t) return next(t) == nil end

function TX.sort(t, f) table.sort(t, f) return t end

function TX.slice(t, from, to)
    local out, n = {}, #t
    from, to = from or 1, to or n
    if from < 0 then from = n + from + 1 end
    if to < 0 then to = n + to + 1 end
    for i = from, to do out[#out + 1] = t[i] end
    return setmetatable(out, getmetatable(t))
end

function TX.flatten(t)
    local out = {}
    local function walk(x)
        for _, v in ipairs(x) do
            if type(v) == 'table' then walk(v) else out[#out + 1] = v end
        end
    end
    walk(t)
    return setmetatable(out, getmetatable(t))
end

function TX.update(t, other)
    for k, v in pairs(other) do t[k] = v end
    return t
end

function TX.sum(t)
    local n = 0
    for _, v in pairs(t) do n = n + (tonumber(v) or 0) end
    return n
end

function TX.concat(t, sep, i, j) return table.concat(t, sep, i, j) end
function TX.insert(t, ...) table.insert(t, ...) return t end
function TX.remove(t, i) return table.remove(t, i) end
function TX.unpack(t, i, j) return unpack_(t, i, j) end

Lib.TABLE_EXTRAS = TX

-- ---------------------------------------------------------------- T{}  (tables with the methods)
local TMETA = { __index = TX }
function Lib.T(t) return setmetatable(t or {}, TMETA) end
Lib.T_META = TMETA

-- ---------------------------------------------------------------- S{}  (sets: the items are the keys)
local SX = {}
local SMETA = {}
Lib.SET_META = SMETA

local function new_set(items)
    local s = setmetatable({}, SMETA)
    for _, v in ipairs(items or {}) do s[v] = true end
    return s
end
Lib.S = new_set

function SX.contains(s, v) return rawget(s, v) == true end
function SX.add(s, v) s[v] = true return s end
function SX.remove(s, v) s[v] = nil return s end
function SX.length(s) return TX.length(s) end
function SX.empty(s) return next(s) == nil end
function SX.copy(s) local o = setmetatable({}, SMETA) for k in pairs(s) do o[k] = true end return o end
function SX.union(a, b) local o = SX.copy(a) for k in pairs(b) do o[k] = true end return o end
function SX.intersection(a, b) local o = setmetatable({}, SMETA) for k in pairs(a) do if b[k] then o[k] = true end end return o end
function SX.difference(a, b) local o = setmetatable({}, SMETA) for k in pairs(a) do if not b[k] then o[k] = true end end return o end
function SX.map(s, f) local o = setmetatable({}, SMETA) for k in pairs(s) do local r = f(k) if r ~= nil then o[r] = true end end return o end
function SX.filter(s, f) local o = setmetatable({}, SMETA) for k in pairs(s) do if f(k) then o[k] = true end end return o end
function SX.equals(a, b)
    for k in pairs(a) do if not b[k] then return false end end
    for k in pairs(b) do if not a[k] then return false end end
    return true
end
function SX.keyset(s) return SX.copy(s) end
function SX.it(s)
    local keys = TX.keys(s)
    local i = 0
    return function() i = i + 1 return keys[i] end
end
function SX.concat(s, sep)
    local keys = TX.keys(s)
    for i, k in ipairs(keys) do keys[i] = tostring(k) end
    table.sort(keys)
    return table.concat(keys, sep or ' ')
end

SMETA.__index = SX
SMETA.__add = SX.union
SMETA.__sub = SX.difference
SMETA.__mul = SX.intersection
SMETA.__eq = SX.equals

-- ---------------------------------------------------------------- L{}  (lists)
local LX = setmetatable({}, { __index = TX })
local LMETA = { __index = LX }
Lib.LIST_META = LMETA
function Lib.L(t) return setmetatable(t or {}, LMETA) end
function LX.slice(l, i, j) return TX.slice(l, i, j) end
function LX.first(l) return l[1] end
function LX.last(l) return l[#l] end
function LX.it(l)
    local i = 0
    return function() i = i + 1 return l[i] end
end

-- ---------------------------------------------------------------- Q{}  (queues)
local QX = {}
local QMETA = { __index = QX }
function Lib.Q(t)
    local q = setmetatable({ first = 1, last = 0, items = {} }, QMETA)
    for _, v in ipairs(t or {}) do QX.push(q, v) end
    return q
end
function QX.push(q, v) q.last = q.last + 1 q.items[q.last] = v return q end
function QX.pop(q)
    if q.first > q.last then return nil end
    local v = q.items[q.first]
    q.items[q.first] = nil
    q.first = q.first + 1
    return v
end
function QX.length(q) return q.last - q.first + 1 end
function QX.empty(q) return q.first > q.last end
function QX.peek(q) return q.items[q.first] end

-- ---------------------------------------------------------------- string extras
local SS = {}

function SS.split(s, sep, max)
    local out = {}
    if sep == nil or sep == '' then
        for ch in s:gmatch('.') do out[#out + 1] = ch end
        return setmetatable(out, TMETA)
    end
    local pos, n = 1, 0
    while true do
        if max and n >= max - 1 then break end
        local a, b = s:find(sep, pos, true)
        if not a then break end
        out[#out + 1] = s:sub(pos, a - 1)
        pos, n = b + 1, n + 1
    end
    out[#out + 1] = s:sub(pos)
    return setmetatable(out, TMETA)
end

function SS.psplit(s, pat)
    local out, pos = {}, 1
    while true do
        local a, b = s:find(pat, pos)
        if not a or b < a then break end
        out[#out + 1] = s:sub(pos, a - 1)
        pos = b + 1
    end
    out[#out + 1] = s:sub(pos)
    return setmetatable(out, TMETA)
end

function SS.startswith(s, p) return s:sub(1, #p) == p end
function SS.endswith(s, p) return p == '' or s:sub(-#p) == p end
function SS.contains(s, p) return s:find(p, 1, true) ~= nil end
function SS.trim(s) return (s:gsub('^%s+', ''):gsub('%s+$', '')) end
function SS.capitalize(s) return (s:sub(1, 1):upper() .. s:sub(2):lower()) end
function SS.zfill(s, n) return (('0'):rep(math.max(0, n - #s)) .. s) end
function SS.ljust(s, n, c) return s .. (c or ' '):rep(math.max(0, n - #s)) end
function SS.rjust(s, n, c) return (c or ' '):rep(math.max(0, n - #s)) .. s end
function SS.slice(s, i, j)
    local n = #s
    i, j = i or 1, j or n
    if i < 0 then i = n + i + 1 end
    if j < 0 then j = n + j + 1 end
    return s:sub(i, j)
end
function SS.at(s, i) return s:sub(i, i) end
function SS.escape(s) return (s:gsub('[%^%$%(%)%%%.%[%]%*%+%-%?]', '%%%0')) end
function SS.length(s) return #s end

Lib.STRING_EXTRAS = SS

-- adds the string extras to the real string table (only names that are free), so s:split() works inside the sandbox
function Lib.install_string_methods()
    for k, f in pairs(SS) do
        if string[k] == nil then rawset(string, k, f) end
    end
    -- s:rep(n) reaches the real string table through the string metatable: cap its result so a Lua cannot ask for gigabytes
    if not Lib._rep_wrapped then
        Lib._rep_wrapped = true
        local real = string.rep
        rawset(string, 'rep', function(s, n, sep)
            if (#tostring(s) + #(sep or '')) * (tonumber(n) or 0) > 8000000 then error('string.rep: result too large', 2) end
            return real(s, n, sep)
        end)
    end
end

-- ---------------------------------------------------------------- math extras
local MX = {}
function MX.round(n, places)
    local m = 10 ^ (places or 0)
    return math.floor(n * m + 0.5) / m
end
function MX.sign(n) return n > 0 and 1 or (n < 0 and -1 or 0) end
function MX.clamp(n, lo, hi) return math.max(lo, math.min(hi, n)) end
Lib.MATH_EXTRAS = MX

-- a fresh copy of a library table with extras added (extras never overwrite an existing name)
function Lib.extended(base, extras)
    local out = {}
    for k, v in pairs(base) do out[k] = v end
    for k, v in pairs(extras) do if out[k] == nil then out[k] = v end end
    return out
end

-- ---------------------------------------------------------------- bit library fallback (LuaJIT has `bit`)
function Lib.bit_lib()
    if type(bit) == 'table' then
        local o = {}
        for k, v in pairs(bit) do o[k] = v end
        return o
    end
    return {}
end

return Lib
