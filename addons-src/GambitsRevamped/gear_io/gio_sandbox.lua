--[[
gio_sandbox.lua: the RECORDING sandbox that reads other people's gear files (Windower GearSwap, Mote, LuAshitacast, pasted tables).
A clean-room reimplementation: nothing here is copied from GearSwap, Mote or LuAshitacast. It only provides enough of the surface that a gear
file needs to build its sets, and it records what the file does.

Safety (the file is a program, so it runs restricted):
  * the file gets its OWN environment table (setfenv / load with env). No _G of the host, no debug, no io, no os.execute / remove / exit, no
    require / dofile / loadfile / package, no ashita or AshitaCore, no sockets. os has only time, date, clock, difftime.
  * a step budget: a count hook raises a sentinel error after Sb.MAX_TICKS * Sb.TICK instructions. The sandbox's own pcall / xpcall re-raise that
    sentinel, so a file cannot catch it and keep looping. JIT is switched off while a file runs so loops are counted.
  * a read of an unknown global gives a PROXY (callable, indexable, concatenable) so gear.X, res.items[...] or windower.ffxi.get_player() never
    crash the run. A proxy that ends up as a slot value is reported as a dynamic item.
  * every call is under pcall: a file that errors only gives a warning and the sets found so far.
]]

local Sb = { TICK = 1000, MAX_TICKS = 4000 }

local BUDGET = setmetatable({}, { __tostring = function() return 'step budget exceeded' end })
Sb.BUDGET = BUDGET

local unpack_ = rawget(table, 'unpack') or unpack

-- ---------------------------------------------------------------- proxies
local PROXY = setmetatable({}, { __mode = 'k' })     -- proxy -> path

local function path_of(v) return PROXY[v] end
function Sb.is_proxy(v) return type(v) == 'table' and PROXY[v] ~= nil end
Sb.proxy_path = path_of

local function new_proxy(path)
    local store, kids = {}, {}
    local p = {}
    PROXY[p] = path
    setmetatable(p, {
        __index = function(_, k)
            local v = store[k]
            if v ~= nil then return v end
            local kid = kids[k]
            if not kid then kid = new_proxy(path .. '.' .. tostring(k)) kids[k] = kid end
            return kid
        end,
        __newindex = function(_, k, v) store[k] = v end,
        __call = function() return new_proxy(path .. '()') end,
        __concat = function(a, b) return tostring(a) .. tostring(b) end,
        __tostring = function() return '?' end,
        __len = function() return 0 end,
        __unm = function() return 0 end,
        __add = function() return 0 end, __sub = function() return 0 end, __mul = function() return 0 end,
        __div = function() return 0 end, __mod = function() return 0 end, __pow = function() return 0 end,
        __lt = function() return false end, __le = function() return false end,
        __pairs = function() return next, store, nil end,
    })
    return p
end
Sb.new_proxy = new_proxy

-- ---------------------------------------------------------------- guarded execution
local ticks = 0
local function hook()
    ticks = ticks + 1
    if ticks > Sb.MAX_TICKS then error(BUDGET, 0) end
end

-- the helper methods some gear files expect on every string (Windower adds them); installed for the duration of a guarded call only
local STRING_HELPERS = {
    startswith = function(s, p) return s:sub(1, #p) == p end,
    endswith = function(s, p) return p == '' or s:sub(-#p) == p end,
    contains = function(s, p) return s:find(p, 1, true) ~= nil end,
    trim = function(s) return (s:gsub('^%s+', ''):gsub('%s+$', '')) end,
    capitalize = function(s) return (s:lower():gsub('^%l', string.upper)) end,
    ucfirst = function(s) return (s:gsub('^%l', string.upper)) end,
    split = function(s, sep)
        local out = {}
        for piece in (s .. sep):gmatch('(.-)' .. sep:gsub('%p', '%%%0')) do out[#out + 1] = piece end
        return out
    end,
}

function Sb.guard(fn, ...)
    local added = {}
    for k, v in pairs(STRING_HELPERS) do
        if string[k] == nil then rawset(string, k, v) added[#added + 1] = k end
    end
    local was_jit = jit and jit.status and jit.status()
    if was_jit and jit.off then pcall(jit.off) end
    ticks = 0
    local sethook = debug and debug.sethook
    if sethook then sethook(hook, '', Sb.TICK) end
    local res = { pcall(fn, ...) }
    if sethook then sethook() end
    if was_jit and jit.on then pcall(jit.on) end
    for _, k in ipairs(added) do rawset(string, k, nil) end
    local n = 0
    for i in pairs(res) do if i > n then n = i end end
    return unpack_(res, 1, n)
end

local function describe_error(e)
    if e == BUDGET then return 'the file ran too long (step budget)' end
    return tostring(e)
end
Sb.describe_error = describe_error

-- ---------------------------------------------------------------- the environment
local function copy_table(t)
    local c = {}
    for k, v in pairs(t) do c[k] = v end
    return c
end

-- a set of values with contains / add (Windower's S{})
local SETMT = {}
SETMT.__index = {
    contains = function(s, v) return rawget(s, v) == true end,
    add = function(s, v) s[v] = true return s end,
    remove = function(s, v) s[v] = nil return s end,
    union = function(s, o) local r = setmetatable({}, SETMT) for k in pairs(s) do r[k] = true end for k in pairs(o or {}) do r[k] = true end return r end,
}
local function make_set(t)
    local s = setmetatable({}, SETMT)
    for k, v in pairs(t or {}) do
        if type(k) == 'number' then s[v] = true else s[k] = v end
    end
    return s
end
Sb.make_set = make_set

-- Mote-style state objects: M{ 'Normal', 'Acc', description = ... }, M(false, 'name'), state.OffenseMode:options('Normal', 'Acc')
local MODEMT = {}
MODEMT.__index = {
    options = function(m, ...)
        local o = {}
        for _, v in ipairs({ ... }) do o[#o + 1] = v end
        m._options = o
        if m.value == nil or m._boolean then m.value = o[1] m.current = o[1] end
        m._boolean = nil
        return m
    end,
    set = function(m, v) m.value = v m.current = v return m end,
    unset = function(m) return m end,
    default = function(m) m.value = m._options and m._options[1] or m.value m.current = m.value return m end,
    reset = function(m) m.value = m._options and m._options[1] or m.value m.current = m.value return m end,
    cycle = function(m) return m end,
    cycleback = function(m) return m end,
    toggle = function(m) return m end,
    contains = function(m, v) for _, o in ipairs(m._options or {}) do if o == v then return true end end return false end,
    describe = function(m) return m.value end,
}
local function make_mode(...)
    local m = setmetatable({ _options = {}, _mode = true }, MODEMT)
    local first = ...
    if type(first) == 'table' then
        for _, v in ipairs(first) do m._options[#m._options + 1] = v end
        m.description = first.description or first['description']
    elseif first == false or first == true then
        m._boolean = true
        m.value = first
        m.current = first
        return m
    else
        for _, v in ipairs({ ... }) do if type(v) == 'string' then m._options[#m._options + 1] = v end end
    end
    m.value = m._options[1]
    m.current = m.value
    return m
end
Sb.make_mode = make_mode
function Sb.is_mode(v) return type(v) == 'table' and getmetatable(v) == MODEMT end

-- the state table: reading any name makes a mode object, so state.OffenseMode:options(...) always works
local function make_state()
    local st = {}
    setmetatable(st, { __index = function(t, k)
        if type(k) ~= 'string' then return nil end
        local m = make_mode()
        rawset(t, k, m)
        return m
    end })
    return st
end

-- sets: any missing name reads as a new empty table (sets.precast.JA['X'] = {} just works), cleaned up afterwards
local VIV = {}
VIV.__index = function(t, k)
    if type(k) ~= 'string' then return nil end
    local c = setmetatable({}, VIV)
    rawset(t, k, c)
    return c
end
Sb.VIV = VIV

-- remove the vivifying metatables and the empty tables they made (call after a run, before the tree is read)
function Sb.freeze(t, depth)
    depth = depth or 0
    if type(t) ~= 'table' or depth > 30 or PROXY[t] then return end
    if getmetatable(t) == VIV then setmetatable(t, nil) end
    for k, v in pairs(t) do
        if type(v) == 'table' and not PROXY[v] then
            Sb.freeze(v, depth + 1)
            if next(v) == nil then t[k] = nil end
        end
    end
end

-- Sb.new(opts): a sandbox box. opts = { slot_name = fn, resolve = fn(name) -> text, on_unknown = fn(name) }
function Sb.new(opts)
    opts = opts or {}
    local box = { warnings = {}, libs = {}, unknown = {}, defined = {}, origin = setmetatable({}, { __mode = 'k' }), depth = 0 }
    local slot_name = opts.slot_name or function(k) return type(k) == 'string' and k:lower() or nil end

    local env = {}
    local function guarded_pcall(f, ...)
        local r = { pcall(f, ...) }
        if r[1] == false and r[2] == BUDGET then error(BUDGET, 0) end
        return unpack_(r)
    end
    local function guarded_xpcall(f, h, ...)
        local r = { xpcall(f, h, ...) }
        if r[1] == false and r[2] == BUDGET then error(BUDGET, 0) end
        return unpack_(r)
    end
    for _, n in ipairs({ 'assert', 'error', 'ipairs', 'next', 'pairs', 'rawequal', 'rawget', 'rawset', 'select', 'tonumber', 'tostring', 'type', 'unpack' }) do
        env[n] = _G[n] or (n == 'unpack' and unpack_) or nil
    end
    env.pcall, env.xpcall = guarded_pcall, guarded_xpcall
    env.setmetatable = function(t, mt) if t == env then return t end return setmetatable(t, mt) end
    env.getmetatable = function(t) if type(t) == 'string' then return nil end return getmetatable(t) end
    env.collectgarbage = function() return 0 end
    env.print = function() end
    env.string = copy_table(string)
    env.string.rep = function(s, n, sep) if (#s + #(sep or '')) * (tonumber(n) or 0) > 100000 then error('string.rep: too large', 2) end return string.rep(s, n, sep) end
    env.table = copy_table(table)
    env.table.length = function(t) local n = 0 for _ in pairs(t or {}) do n = n + 1 end return n end
    env.table.contains = function(t, v) for _, x in pairs(t or {}) do if x == v then return true end end return false end
    env.table.copy = function(t) return copy_table(t or {}) end
    env.table.keyset = function(t) return make_set((function() local ks = {} for k in pairs(t or {}) do ks[#ks + 1] = k end return ks end)()) end
    env.table.update = function(t, o) for k, v in pairs(o or {}) do t[k] = v end return t end
    env.table.find = function(t, v) for k, x in pairs(t or {}) do if x == v then return k end end return nil end
    env.table.reverse = function(t) local r = {} for i = #t, 1, -1 do r[#r + 1] = t[i] end return r end
    env.math = copy_table(math)
    env.math.round = function(x, d) local m = 10 ^ (d or 0) return math.floor(x * m + 0.5) / m end
    env.os = { time = os.time, date = os.date, clock = os.clock, difftime = os.difftime }
    env.bit = bit
    env.coroutine = nil
    env._VERSION = _VERSION
    env._G = env
    env.T = function(t) return t or {} end
    env.L = function(t) return t or {} end
    env.Q = function(t) return t or {} end
    env.S = make_set
    env.M = make_mode
    env.empty = 'empty'
    env.state = make_state()
    env.sets = setmetatable({}, VIV)
    env.buffactive = {}
    env.player = setmetatable({ main_job = 'NON', sub_job = 'NON', main_job_level = 99, sub_job_level = 49, hp = 2000, mp = 1000, hpp = 100, mpp = 100, tp = 0,
        status = 'Idle', name = 'Tester', equipment = setmetatable({}, { __index = function() return 'empty' end }),
        job_points = {}, merits = {}, skills = {}, vitals = {} }, { __index = function(t, k) local p = new_proxy('player.' .. tostring(k)) rawset(t, k, p) return p end })
    env.world = setmetatable({ area = 'Nowhere', zone = 'Nowhere', day = 'Firesday', weather = 'Clear', weather_element = 'None', day_element = 'Fire',
        moon = 'Full Moon', moon_pct = 100, time = 720, in_mog_house = false }, { __index = function(t, k) local p = new_proxy('world.' .. tostring(k)) rawset(t, k, p) return p end })
    local town_set = make_set(opts.towns or {})
    env.areas = setmetatable({ Cities = town_set }, { __index = function() return make_set({}) end })
    env.pet = { isvalid = false }

    -- the equip / set_combine pair: the host picks where equip() goes (box.sink)
    local function combine(...)
        local out, parts, n = {}, {}, select('#', ...)
        for i = 1, n do
            local s = (select(i, ...))
            if type(s) == 'table' and not PROXY[s] then
                parts[#parts + 1] = s
                for k, v in pairs(s) do
                    local slot = slot_name(k)
                    if slot then out[slot] = v end
                end
            elseif s ~= nil then
                parts[#parts + 1] = s
            end
        end
        box.origin[out] = parts
        return out
    end
    env.set_combine = combine
    env.equip = function(...)
        if box.sink then box.sink(...) end
    end
    env.disable = function(...) if box.on_lock then box.on_lock('disable', ...) end end
    env.enable = function(...) if box.on_lock then box.on_lock('enable', ...) end end
    env.cancel_spell = function() box.cancelled = true end
    env.midaction = function() return false end
    env.add_to_chat = function() end
    env.send_command = function() end
    env.register_unhandled_command = function() end

    -- includes: the library families are stubbed (the user brings their own, nothing is run from them); a file the user wrote is run in the same env
    local STUB_LIB = { '^mote%-', '^sel%-', '^selindrile', '^organizer', '^arcon', '^sammeh', '^kinematics', '^aikar', '^user%-globals', '^globals' }
    local function is_stub(name)
        local low = tostring(name):lower():gsub('%.lua$', '')
        for _, pat in ipairs(STUB_LIB) do if low:find(pat) then return true end end
        return false
    end
    local function load_lib(name)
        name = tostring(name or '')
        box.libs[#box.libs + 1] = name
        if is_stub(name) then return nil end
        if opts.resolve and box.depth < 4 then
            local text = opts.resolve(name)
            if type(text) == 'string' then
                local fn, err = box.compile(text, '=' .. name)
                if not fn then box.warnings[#box.warnings + 1] = 'include ' .. name .. ': ' .. tostring(err) return nil end
                box.depth = box.depth + 1
                local ok, r = pcall(fn)
                box.depth = box.depth - 1
                if not ok then
                    if r == BUDGET then error(BUDGET, 0) end
                    box.warnings[#box.warnings + 1] = 'include ' .. name .. ': ' .. tostring(r)
                end
                return r
            end
        end
        box.warnings[#box.warnings + 1] = 'include ' .. name .. ' was not found (its sets are not read)'
        return nil
    end
    env.include = load_lib
    env.require = load_lib
    env.optional_include = load_lib
    env.include_path = function() end
    env.loadstring = function(src, name)
        if type(src) ~= 'string' or src:sub(1, 1) == '\27' then return nil, 'bytecode is not allowed' end
        return box.compile(src, name or '=chunk')
    end

    -- unknown globals are proxies (one per name, stable)
    local gproxies = {}
    setmetatable(env, { __index = function(_, k)
        if type(k) ~= 'string' then return nil end
        local p = gproxies[k]
        if not p then
            p = new_proxy(k)
            gproxies[k] = p
            box.unknown[#box.unknown + 1] = k
        end
        return p
    end, __newindex = function(t, k, v)
        rawset(t, k, v)
        if type(v) == 'function' then box.defined[k] = true end
    end })

    box.env = env
    box.slot_name = slot_name
    box.make_set = make_set

    -- compile source into a function bound to this environment
    function box.compile(src, chunkname)
        if type(src) ~= 'string' then return nil, 'no source' end
        if src:sub(1, 1) == '\27' then return nil, 'bytecode is not allowed' end
        src = src:gsub('^\239\187\191', ''):gsub('^#[^\n]*', '')
        local fn, err
        if setfenv then
            fn, err = loadstring(src, chunkname or '=gear')
            if fn then setfenv(fn, env) end
        else
            fn, err = load(src, chunkname or '=gear', 't', env)
        end
        return fn, err
    end

    -- run a chunk under the budget: ok, result_or_error
    function box.run(src, chunkname)
        local fn, err = box.compile(src, chunkname)
        if not fn then return false, 'syntax: ' .. tostring(err) end
        local ok, r = Sb.guard(fn)
        if not ok then return false, describe_error(r) end
        return true, r
    end

    -- call a function the file defined, under the budget
    function box.call(fn, ...)
        if type(fn) ~= 'function' then return false, 'not a function' end
        local ok, r = Sb.guard(fn, ...)
        if not ok then return false, describe_error(r) end
        return true, r
    end

    return box
end

return Sb
