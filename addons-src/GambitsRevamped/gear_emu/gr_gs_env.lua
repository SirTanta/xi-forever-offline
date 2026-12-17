--[[
gear_emu/gr_gs_env.lua: builds the SANDBOX a GearSwap Lua runs in, one environment per loaded file. Clean room: the names and behaviour
come from the documented Windower GearSwap API, no GearSwap / Mote / Selindrile source is used or copied.

The environment is a plain table filled from a whitelist (never the real globals):
  * basic Lua: assert error ipairs pairs next select tonumber tostring type unpack rawget rawset rawequal setmetatable getmetatable pcall xpcall
  * safe string / table / math copies (with the Windower extras), os (time date clock difftime only), io (this addon's gearswap/ folder only),
    bit, a coroutine with schedule / sleep, loadstring / load / dofile / loadfile / require / include through the sandbox file search
  * NOT there: os.execute os.remove os.rename os.exit os.getenv, io.popen, debug, ffi, jit, package.loadlib, the real _G, AshitaCore, ashita,
    getfenv / setfenv of host functions, bytecode loading
  * the GearSwap API: equip set_combine disable enable cancel_spell cast_delay change_target send_command add_to_chat midaction ...
  * the Windower API subset: windower.register_event, send_command, add_to_chat, windower.ffxi.* (get_player get_items get_bag_info get_info
    get_party get_ability_recasts get_spell_recasts get_mob_by_*), file / dir checks; anything else is a one-time logged stub returning nil
  * globals: sets player pet fellow world buffactive party alliance res T S L Q empty (refreshed before every call by gr_gs.lua)
  * require('tables' 'sets' 'lists' 'strings' 'functions' 'math' 'queues' 'resources' 'logger' 'chat' 'bit') map to the pieces above;
    require('texts' 'images' 'prim' 'packets' 'config' 'pack') give graceful shims (HUD objects do nothing, config.load returns your defaults).
Every function that leaves this table is a closure that validates its arguments; no live Ashita object is ever returned.
]]

local E = {}

local unpack_ = rawget(table, 'unpack') or unpack

function E.build(RT)
    local Lib, Files, State, Res = RT.Lib, RT.Files, RT.State, RT.Res
    local env = {}
    local ownFns = setmetatable({}, { __mode = 'k' })        -- functions made by the sandbox loaders (setfenv is allowed on these only)
    local loaded = {}                                         -- package.loaded
    local includeDepth = 0
    local MAX_INCLUDE_DEPTH, MAX_FILE = 8, 1024 * 1024

    local function note(text) RT.log(text) end

    -- an object that does nothing and says so once (used for every unsupported API)
    local function stub(path)
        RT.stubbed(path)
        return setmetatable({}, {
            __index = function(_, k) return stub(path .. '.' .. tostring(k)) end,
            __call = function() RT.stubbed(path) return nil end,
            __tostring = function() return 'stub:' .. path end,
        })
    end
    E.stub = stub

    -- ---------------------------------------------------------------- basic Lua
    for _, n in ipairs({ 'assert', 'error', 'ipairs', 'pairs', 'next', 'select', 'tonumber', 'tostring', 'type', 'rawget', 'rawset', 'rawequal', 'setmetatable' }) do
        env[n] = _G[n]
    end
    env.unpack = unpack_
    env._VERSION = _VERSION

    -- pcall / xpcall: a budget abort is never swallowed by the user's own pcall
    local function after(ok, ...)
        if RT.aborted() then error(RT.abort_message(), 0) end
        return ok, ...
    end
    env.pcall = function(f, ...) return after(pcall(f, ...)) end
    env.xpcall = function(f, handler, ...)
        local args = { ... }
        return after(xpcall(function() return f(unpack_(args)) end, handler))
    end

    -- getmetatable: a string's metatable is the real string library, so a frozen copy is returned instead
    env.getmetatable = function(o)
        if type(o) == 'string' then return { __index = env.string } end
        return getmetatable(o)
    end

    env.print = function(...)
        local parts = {}
        for i = 1, select('#', ...) do parts[i] = tostring((select(i, ...))) end
        RT.add_chat(0, table.concat(parts, ' '))
    end
    env.collectgarbage = function(opt)
        if opt == 'count' then return collectgarbage('count') end
        return 0
    end

    -- ---------------------------------------------------------------- libraries
    local str = Lib.extended(string, Lib.STRING_EXTRAS)
    str.dump = nil
    local realRep = string.rep
    str.rep = function(s, n, sep)
        if (#tostring(s) + #(sep or '')) * (tonumber(n) or 0) > 1000000 then error('string.rep: result too large', 2) end
        return realRep(s, n, sep)
    end
    env.string = str
    env.table = Lib.extended(table, Lib.TABLE_EXTRAS)
    env.math = Lib.extended(math, Lib.MATH_EXTRAS)
    env.os = { time = os.time, date = os.date, clock = os.clock, difftime = os.difftime }
    env.io = Files.make_io(note)
    env.bit = Lib.bit_lib()
    env.T, env.S, env.L, env.Q = Lib.T, Lib.S, Lib.L, Lib.Q

    -- coroutine: threads made here get the instruction budget hook; schedule / sleep run through the host scheduler
    local co = {}
    for k, v in pairs(coroutine) do co[k] = v end
    co.create = function(f)
        local t = coroutine.create(f)
        RT.hook_thread(t)
        return t
    end
    co.wrap = function(f)
        local t = coroutine.create(f)
        RT.hook_thread(t)
        return function(...)
            local r = { coroutine.resume(t, ...) }
            if not r[1] then error(r[2], 0) end
            return unpack_(r, 2)
        end
    end
    co.schedule = function(f, delay, ...) return RT.schedule(f, tonumber(delay) or 0, ...) end
    co.sleep = function(n) return coroutine.yield({ sleep = tonumber(n) or 0 }) end
    env.coroutine = co
    env.sleep = co.sleep

    -- ---------------------------------------------------------------- loading code (always inside this environment)
    local function compile(text, chunkname)
        if type(text) ~= 'string' then return nil, 'not a string' end
        if text:sub(1, 1) == '\27' then return nil, 'binary chunks are not allowed' end
        if #text > MAX_FILE then return nil, 'file is too large' end
        local f, err = loadstring(text, chunkname)
        if not f then return nil, err end
        setfenv(f, env)
        ownFns[f] = true
        return f
    end
    E.compile = compile

    env.loadstring = function(text, name) return compile(text, name and ('=' .. tostring(name)) or '=(loadstring)') end
    env.load = function(src, name)
        if type(src) == 'function' then
            local parts = {}
            while true do
                local piece = src()
                if piece == nil or piece == '' then break end
                parts[#parts + 1] = piece
            end
            src = table.concat(parts)
        end
        return compile(src, name and ('=' .. tostring(name)) or '=(load)')
    end
    env.getfenv = function() return env end
    env.setfenv = function(f, t)
        if type(f) == 'function' and ownFns[f] and type(t) == 'table' then setfenv(f, t) return f end
        error('setfenv is not available for this function', 2)
    end

    local function find_file(name)
        local rel, why = Files.find_include(tostring(name), RT.char_name(), RT.include_dirs())
        if not rel then return nil, why end
        return rel
    end

    local function run_file(rel)
        local text = Files.read(rel)
        if text == nil then error('could not read ' .. tostring(rel), 3) end
        local f, err = compile(text, '@' .. rel)
        if not f then error(tostring(err), 3) end
        includeDepth = includeDepth + 1
        if includeDepth > MAX_INCLUDE_DEPTH then includeDepth = includeDepth - 1 error('include is nested too deeply', 3) end
        local r = { pcall(f) }
        includeDepth = includeDepth - 1
        if not r[1] then error(r[2], 0) end
        return unpack_(r, 2)
    end

    env.include = function(name)
        local rel, why = find_file(name)
        if not rel then error('include: ' .. tostring(why), 2) end
        RT.included(rel)
        return run_file(rel)
    end
    env.optional_include = function(name)
        local rel = find_file(name)
        if not rel then return nil end
        RT.included(rel)
        return run_file(rel)
    end
    env.dofile = function(name) return env.include(name) end
    env.loadfile = function(name)
        local rel = find_file(name)
        if not rel then return nil, 'not found: ' .. tostring(name) end
        local text = Files.read(rel)
        return compile(text or '', '@' .. rel)
    end
    env.include_path = function(sub)
        local c = type(sub) == 'string' and Files.clean(sub) or nil
        if c then RT.add_include_dir(c) end
    end

    -- the shims for the Windower libraries a Lua requires by name
    local shims = {}
    shims.tables = function() return env.table end
    shims.sets = function() return Lib.S end
    shims.lists = function() return Lib.L end
    shims.queues = function() return Lib.Q end
    shims.strings = function() return env.string end
    shims['math'] = function() return env.math end
    shims.functions = function() return {} end
    shims.bit = function() return env.bit end
    shims.resources = function() return env.res end
    shims.res = shims.resources
    shims.logger = function()
        local out = {}
        local function say(...) RT.add_chat(0, table.concat((function(...) local t = {} for i = 1, select('#', ...) do t[i] = tostring((select(i, ...))) end return t end)(...), ' ')) end
        out.log, out.notice, out.warning = say, say, say
        out.error = function(...) say('error:', ...) end
        return out
    end
    shims.chat = function() return { colorize = function(_, s) return s end, color = function() return '' end } end
    shims.config = function()
        local c = {}
        function c.load(a, b)
            local defaults = type(a) == 'table' and a or b
            local t = Lib.T({})
            if type(defaults) == 'table' then for k, v in pairs(defaults) do t[k] = v end end
            t.save = function() return true end
            t.register = function() end
            return t
        end
        function c.save() return true end
        function c.register() end
        return c
    end
    local function hud() RT.stubbed('texts/images HUD') return stub('hud') end
    shims.texts = function() return { new = hud } end
    shims.images = function() return { new = hud } end
    shims.prim = function() return { new = hud } end
    shims.packets = function() return stub('packets') end
    shims.pack = function() return stub('pack') end
    shims.extdata = function() return stub('extdata') end

    local package = { loaded = loaded, path = '' }
    env.package = package
    env.require = function(name)
        name = tostring(name)
        if loaded[name] ~= nil then return loaded[name] end
        local short = name:gsub('%.lua$', '')
        if shims[short] then
            loaded[name] = shims[short]()
            return loaded[name]
        end
        local rel, why = find_file(name)
        if not rel then error('module \'' .. name .. '\' not found: ' .. tostring(why), 2) end
        RT.included(rel)
        local r = run_file(rel)
        if r == nil then r = true end
        loaded[name] = r
        return r
    end

    -- ---------------------------------------------------------------- windower
    local w = {}
    local winMeta = { __index = function(_, k) return stub('windower.' .. tostring(k)) end }
    w.addon_path = (Files.root() or '')
    w.windower_path = ''
    w.pc_name = nil
    w.get_windower_settings = function() return { ui_x_res = 1920, ui_y_res = 1080, x_res = 1920, y_res = 1080 } end
    w.send_command = function(cmd) return RT.send_command(tostring(cmd or '')) end
    w.add_to_chat = function(color, text)
        if text == nil then text, color = color, 0 end
        return RT.add_chat(tonumber(color) or 0, tostring(text))
    end
    w.chat = { input = function(text) return RT.send_command('input ' .. tostring(text)) end }
    w.register_event = function(name, fn) return RT.register_event(tostring(name), fn) end
    w.raw_register_event = w.register_event
    w.unregister_event = function(id) return RT.unregister_event(id) end
    w.convert_auto_trans = function(s) return s end
    w.wc_match = function(s, pat)
        local lp = '^' .. tostring(pat):gsub('[%^%$%(%)%%%.%[%]%+%-]', '%%%0'):gsub('%*', '.*'):gsub('%?', '.') .. '$'
        return tostring(s):lower():find(lp:lower()) ~= nil
    end
    w.file_exists = function(path)
        local c = Files.clean(path)
        return c ~= nil and Files.read(c) ~= nil
    end
    w.dir_exists = function(path)
        local c = Files.clean(path)
        return c ~= nil and #Files.list(c) > 0
    end
    w.create_dir = function(path)
        local c = Files.clean(path)
        if c and Files.writable(c .. '/x') then return true end
        return false
    end
    w.debug = function() end
    w.packets = stub('windower.packets')
    w.prim = stub('windower.prim')
    w.text = stub('windower.text')
    w.mouse = stub('windower.mouse')
    w.keyboard = stub('windower.keyboard')

    local f = {}
    f.get_player = function() return State.get_player() end
    f.get_items = function(bag) return State.get_items(bag) end
    f.get_bag_info = function(bag)
        local id = type(bag) == 'number' and bag or (Files and RT.Data.bag_of(bag) and RT.Data.bag_of(bag).id)
        return State.bag_info(id)
    end
    f.get_info = function() return State.info() end
    f.get_party = function() return State.get_party() end
    f.get_ability_recasts = function() return State.ability_recasts() end
    f.get_spell_recasts = function() return State.spell_recasts() end
    f.get_mob_by_target = function(which) return State.mob_by_target(which) end
    f.get_mob_by_id = function(id) return State.mob_by_id(id) end
    f.get_mob_by_index = function(i) return State.mob_by_index(i) end
    f.get_mob_by_name = function(n) return State.mob_by_name(n) end
    f.get_mob_array = function()
        local out = Lib.T({})
        for i = 1, 2303 do
            local m = State.mob_by_index(i)
            if m then out[i] = m end
        end
        return out
    end
    f.get_item_id = nil
    f.get_equipment = function() return State.get_items('equipment') end
    w.ffxi = setmetatable(f, { __index = function(_, k) return stub('windower.ffxi.' .. tostring(k)) end })
    env.windower = setmetatable(w, winMeta)

    -- ---------------------------------------------------------------- the GearSwap API
    env.sets = Lib.T({})
    local naked = {}
    for _, slot in ipairs(RT.Sets.SLOTS) do naked[slot] = 'empty' end
    env.sets.naked = naked
    env.empty = 'empty'
    env.equip = function(...) return RT.api_equip(...) end
    env.set_combine = function(...) return RT.api_combine(...) end
    env.disable = function(...) return RT.api_disable(...) end
    env.enable = function(...) return RT.api_enable(...) end
    env.cancel_spell = function(quiet) return RT.api_cancel(quiet) end
    env.cast_delay = function(n) return RT.api_delay(n) end
    env.change_target = function(name) return RT.api_target(name) end
    env.move_spell_target = function() RT.stubbed('move_spell_target') end
    env.send_command = w.send_command
    env.add_to_chat = w.add_to_chat
    env.midaction = function() return RT.midaction() end
    env.pet_midaction = function() return false end
    env.show_swaps = function(on) RT.set_flag('showswaps', on) end
    env.debug_mode = function(on) RT.set_flag('debugmode', on) end
    env.set_language = function() end
    env.print_set = function(set, name)
        local keys = {}
        for k in pairs(set or {}) do keys[#keys + 1] = tostring(k) end
        table.sort(keys)
        RT.add_chat(0, (name or 'set') .. ': ' .. table.concat(keys, ' '))
    end
    env.res = Res.new()
    env.gambits_publish = function(name, value) RT.publish(tostring(name), value) end
    env.fellow = Lib.T({ isvalid = false })

    -- refreshed by gr_gs.lua before every call into user code
    RT.env_refresh = function()
        env.player = State.player()
        env.pet = State.pet()
        env.world = State.world()
        env.buffactive = State.buffactive(env.player.buffs)
        env.party, env.alliance = State.party_globals()
    end
    RT.env_refresh()

    env._G = env
    return env
end

return E
