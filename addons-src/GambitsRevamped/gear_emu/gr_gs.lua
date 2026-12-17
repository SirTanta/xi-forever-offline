--[[
gear_emu/gr_gs.lua: the full-Lua GearSwap emulation (Gear Gambits, experimental). Loads the player's own GearSwap Lua into a sandbox
(gr_gs_env.lua) and runs it on top of the Gear Gambits pipeline (gr_gear_flow.lua): the pipeline holds an outgoing action, this module
runs the Lua's pretarget / precast / midcast / aftercast and returns the gear, the equip engine puts it on.

TWO MODES (saved per character and job):
    gambits+lua   Gambits decides the actions (the PC rows run as before), the Lua swaps the gear. Gear Gambit lines are not used.
    lua-only      the Gambits PC automation is OFF (Gear.set_owner(char, 'lua', job)), the Lua's own self_command / prerender / buff_change
                  logic runs; every action it sends (send_command 'input /ma ...') goes through the same pipeline as any other action.
The mate gear system is never touched.

WHEN IT RUNS: only with the Gear Gambits flag ON and a Lua loaded (/gs load). Flag OFF: this file is never even loaded (gr_gear.lua loads it
on the first /gs command). A Lua that fails to load, errors three times in a row, or runs away (instruction budget) is switched off for that
job and the Gear Gambit List takes over again. The sandbox rules are in gr_gs_env.lua; the file rules in gr_gs_files.lua.

COMMANDS (/gs): c <text> | equip <set> | load [file] | reload | unload | trust | enable <slots|all> | disable <slots|all> | validate [set]
    | export [worn|sets|inventory] | showswaps | debugmode | mode <gambits+lua|lua-only> | status | help
Nothing here moves, faces, targets or engages: send_command refuses /attack /target /follow /assist /heal and friends.
]]

local GS = { VERSION = 1 }

local deps = {}
local M, Gear                      -- the core modules, the core facade
local Lib, Res, State, Files, Env  -- the emulation modules
local Data, Sets, Eq, Flow, J
local RT = {}                      -- what the sandbox (gr_gs_env.lua) talks to
local unpack_ = rawget(table, 'unpack') or unpack

GS.HOOK_COUNT = 10000              -- VM instructions between two looks at the budget
GS.EVENT_FIRES = 300               -- x HOOK_COUNT instructions per handler call (3 million)
GS.LOAD_FIRES = 5000               -- x HOOK_COUNT instructions while a file loads (50 million: Mote style libs build every set)
GS.POLL = 0.25                     -- seconds between two looks at status / buffs / job
GS.MAX_ERRORS = 3                  -- the same handler failing this many times in a row is disabled for the session

local ST = {
    loaded = false, env = nil, file = nil, hash = nil, tier = 1, status = 'no Lua loaded', char = nil, job = nil,
    events = {}, nextEvent = 1, sched = {}, flags = {}, stubs = {}, stubList = {}, included = {}, includeDirs = {}, published = {},
    base = {}, memo = nil, errors = {}, errCount = {}, off = {}, queue = {}, pending = nil,
    col = nil, depth = 0, counter = 0, limit = GS.EVENT_FIRES, aborted = false, lastStatus = nil, lastBuffs = nil, lastJob = nil,
    lastSub = nil, lastZone = nil, lastPet = nil, lastPoll = -100, lastTime = nil, lastSent = 0, autoTried = {}, modes = nil,
}
GS._ST = ST

local function now() return deps.now and deps.now() or os.clock() end
local function say(text) if deps.say then deps.say(text) end end
local function log(text) if deps.log then pcall(deps.log, text) end end

-- ---------------------------------------------------------------- init
function GS.init(d, modules, gear)
    deps = d or {}
    M, Gear = modules, gear
    Data, Sets, Eq, Flow, J = M.data, M.sets, M.equip, M.flow, M.json
    local load = deps.load or function(name) return dofile((deps.addon_path or '') .. name .. '.lua') end
    Lib = load('gear_emu/gr_gs_lib')
    Res = load('gear_emu/gr_gs_res')
    State = load('gear_emu/gr_gs_state')
    Files = load('gear_emu/gr_gs_files')
    Env = load('gear_emu/gr_gs_env')
    Lib.install_string_methods()
    Res.init({ data = Data, suspend = function(fn) return RT.suspend(fn) end }, Lib)
    State.init({ weather = deps.weather, vana_time = deps.vana_time, epoch = deps.epoch }, Data, Res, Lib)
    Files.init({ root = deps.root, read = deps.read, write = deps.write, mkdir = deps.mkdir, list_files = deps.list_files }, J)
    Files.reset()
    ST.modes = nil
    GS.reset_state()
    RT.Lib, RT.Res, RT.State, RT.Files, RT.Sets, RT.Data = Lib, Res, State, Files, Sets, Data
end

function GS.reset_state()
    ST.loaded, ST.env, ST.file, ST.hash, ST.tier, ST.status = false, nil, nil, nil, 1, 'no Lua loaded'
    ST.events, ST.sched, ST.flags, ST.stubs, ST.stubList, ST.included, ST.includeDirs = {}, {}, {}, {}, {}, {}, {}
    ST.published, ST.base, ST.memo, ST.errors, ST.errCount, ST.off, ST.queue, ST.pending = {}, {}, nil, {}, {}, {}, {}, nil
    ST.col, ST.depth, ST.counter, ST.aborted = nil, 0, 0, false
    ST.lastStatus, ST.lastBuffs, ST.lastSub, ST.lastZone, ST.lastPet, ST.lastTime = nil, nil, nil, nil, nil, nil
end

-- ---------------------------------------------------------------- the budget (C.3)
local ABORT = 'GearSwap: this Lua ran too long and was stopped (runaway code)'
GS.MAX_GROWTH_KB = 65536           -- a handler that grows the Lua heap by more than this (64 MB) is stopped
local function hook_fn()
    ST.counter = ST.counter + 1
    if ST.counter > ST.limit or collectgarbage('count') - (ST.heap or 0) > GS.MAX_GROWTH_KB then
        ST.aborted = true
        error(ABORT, 0)
    end
end

local function have_debug() return type(debug) == 'table' and type(debug.sethook) == 'function' end

function RT.hook_thread(t)
    if have_debug() and ST.depth > 0 then pcall(debug.sethook, t, hook_fn, '', GS.HOOK_COUNT) end
end

function RT.aborted() return ST.aborted end
function RT.abort_message() return ABORT end

-- call fn(...) under the event budget; returns ok, results...
function RT.call(fn, ...) return RT.callb(fn, GS.EVENT_FIRES, ...) end

-- run fn() with the budget hook taken off (a host side scan such as the res.items name index), then put it back
function RT.suspend(fn)
    local on = ST.depth > 0 and have_debug()
    if on then pcall(debug.sethook) end
    local ok, r = pcall(fn)
    if on then pcall(debug.sethook, hook_fn, '', GS.HOOK_COUNT) end
    if not ok then error(r, 0) end
    return r
end

-- the same with an explicit budget (fires x HOOK_COUNT instructions)
function RT.callb(fn, fires, ...)
    local outer = ST.depth == 0
    local jitWas = false
    if outer then
        ST.aborted, ST.counter, ST.limit = false, 0, fires
        ST.heap = collectgarbage('count')
        if have_debug() then
            -- LuaJIT does not call a count hook from compiled loops: the JIT is off while user code runs, then back on if it was on
            if type(jit) == 'table' and jit.status and jit.status() then
                jitWas = true
                pcall(jit.off)
            end
            pcall(debug.sethook, hook_fn, '', GS.HOOK_COUNT)
        end
    end
    ST.depth = ST.depth + 1
    local r = { pcall(fn, ...) }
    ST.depth = ST.depth - 1
    if outer and have_debug() then
        pcall(debug.sethook)
        if jitWas then pcall(jit.on) end
    end
    if ST.aborted then r[1] = false r[2] = ABORT end
    return unpack_(r)
end

-- ---------------------------------------------------------------- small helpers used by the sandbox
function RT.log(text) log(text) end

-- refresh the globals (player, pet, world, buffactive, party) of the loaded Lua. maxAge: reuse a refresh younger than that many seconds.
local function refresh(maxAge)
    local t = now()
    if maxAge and ST.refreshAt and t - ST.refreshAt < maxAge then return end
    ST.refreshAt = t
    RT.env_refresh()
end
function RT.char_name() return ST.char or (Data.who() and Data.who().name) or '' end
function RT.include_dirs() return ST.includeDirs end
function RT.add_include_dir(d) ST.includeDirs[#ST.includeDirs + 1] = d end
function RT.set_flag(name, on) if on == nil then on = not ST.flags[name] end ST.flags[name] = on == true end
function RT.publish(name, value)
    if type(value) == 'number' or type(value) == 'string' or type(value) == 'boolean' then ST.published[name] = value end
end

function RT.included(rel)
    ST.included[#ST.included + 1] = rel
    local l = rel:lower()
    if l:find('sel-', 1, true) or l:find('organizer', 1, true) then ST.tier = 3
    elseif l:find('mote', 1, true) and ST.tier < 2 then ST.tier = 2 end
end

function RT.stubbed(path)
    if not ST.stubs[path] then
        ST.stubs[path] = 0
        ST.stubList[#ST.stubList + 1] = path
        log('GearSwap compat: ' .. path .. ' is not supported (ignored)')
    end
    ST.stubs[path] = ST.stubs[path] + 1
end

function RT.add_chat(color, text)
    if deps.add_chat then deps.add_chat(color, text) else say(text) end
end

local function err_line(e)
    local s = tostring(e or '?'):gsub('\r', ''):match('^[^\n]*') or '?'
    return s:sub(1, 180)
end

local function note_error(where, e)
    local line = where .. ': ' .. err_line(e)
    table.insert(ST.errors, 1, line)
    while #ST.errors > 8 do table.remove(ST.errors) end
    say('GearSwap Lua error in ' .. line)
end

-- ---------------------------------------------------------------- sets from the Lua
-- the slots a Lua names, with canonical keys (an item value stays as the Lua wrote it until the equip engine reads it)
local function slot_items(t, out)
    out = out or {}
    if type(t) ~= 'table' then return out end
    for k, v in pairs(t) do
        local s = Sets.slot_name(k)
        if s and v ~= nil then out[s] = v end
    end
    return out
end

function RT.api_combine(...)
    local out = {}
    for i = 1, select('#', ...) do
        local t = select(i, ...)
        if type(t) == 'table' then
            for k, v in pairs(t) do
                local s = type(k) == 'string' and Sets.slot_name(k) or nil
                out[s or k] = v
            end
        end
    end
    return out
end

-- put a set on now (outside an action): keep it as the worn state of the Lua and send it when nothing is in flight
local function event_equip(set, why)
    if next(set) == nil then return end
    local norm = Sets.norm_set(set)
    ST.base = Sets.combine(ST.base, norm)
    if Flow.state() ~= 'idle' then return end
    local res = Eq.equip(norm, why)
    if res and ST.flags.showswaps then
        for _, m in ipairs(res.plan and res.plan.moves or {}) do RT.add_chat(0, 'equip ' .. m.slotName .. ': ' .. tostring(m.name)) end
    end
end

function RT.api_equip(...)
    local set = {}
    for i = 1, select('#', ...) do slot_items(select(i, ...), set) end
    if ST.col then
        for k, v in pairs(set) do ST.col.set[k] = v end
    else
        event_equip(set, ST.where or 'equip')
    end
end

function RT.api_disable(...) Eq.disable(...) end
function RT.api_enable(...) Eq.enable(...) end
function RT.api_cancel(quiet) if ST.col then ST.col.cancel = true ST.col.quiet = quiet end end
function RT.api_delay(n) if ST.col then ST.col.delay = tonumber(n) or 0 end end
function RT.api_target(name) if ST.col then ST.col.target = tostring(name or '') end end
function RT.midaction() return Flow.state() ~= 'idle' end

-- ---------------------------------------------------------------- events registered by the Lua
function RT.register_event(name, fn)
    if type(fn) ~= 'function' then return nil end
    local known = { prerender = true, ['zone change'] = true, ['job change'] = true, ['status change'] = true, ['gain buff'] = true, ['lose buff'] = true,
        ['incoming chunk'] = true, ['outgoing chunk'] = true, ['time change'] = true, logout = true, login = true, load = true, unload = true,
        ['target change'] = true, ['addon command'] = true }
    if not known[name] then RT.stubbed('windower.register_event(' .. tostring(name) .. ')') end
    local id = ST.nextEvent
    ST.nextEvent = id + 1
    ST.events[name] = ST.events[name] or {}
    ST.events[name][#ST.events[name] + 1] = { id = id, fn = fn, fails = 0 }
    return id
end

function RT.unregister_event(id)
    for _, list in pairs(ST.events) do
        for i, h in ipairs(list) do if h.id == id then table.remove(list, i) return true end end
    end
    return false
end

local function fire(name, ...)
    local list = ST.events[name]
    if not list or #list == 0 then return end
    local copy = {}
    for i, h in ipairs(list) do copy[i] = h end
    for _, h in ipairs(copy) do
        if h.fails < GS.MAX_ERRORS then
            refresh(name == 'prerender' and 0.25 or nil)
            ST.col = { set = {} }
            ST.where = name
            local ok, err = RT.call(h.fn, ...)
            local col = ST.col
            ST.col = nil
            if ok then
                h.fails = 0
                if next(col.set) then event_equip(col.set, name) end
            else
                h.fails = h.fails + 1
                note_error(name .. ' handler', err)
                if h.fails >= GS.MAX_ERRORS then say('GearSwap: the ' .. name .. ' handler failed ' .. GS.MAX_ERRORS .. ' times and is off for this session.') end
            end
        end
    end
end

-- ---------------------------------------------------------------- scheduler and commands the Lua sends
function RT.schedule(fn, delay, ...)
    local args = { ... }
    local co = coroutine.create(function() return fn(unpack_(args)) end)
    RT.hook_thread(co)
    ST.sched[#ST.sched + 1] = { at = now() + math.max(0, delay), co = co }
    return co
end

local run_sched

-- coroutine.resume inside RT.call returns (true, yielded value ...); handle sleep yields
local function resume_job(job)
    local ok, ra, rb = coroutine.resume(job.co)
    return ok, ra, rb
end

run_sched = function()
    if #ST.sched == 0 then return end
    local t = now()
    local due = {}
    for i = #ST.sched, 1, -1 do
        if ST.sched[i].at <= t then due[#due + 1] = table.remove(ST.sched, i) end
    end
    for i = #due, 1, -1 do
        local job = due[i]
        refresh()
        ST.col = { set = {} }
        ST.where = 'scheduled'
        local ok, rok, rval = RT.call(resume_job, job)
        local col = ST.col
        ST.col = nil
        if not ok or rok == false then
            note_error('scheduled function', not ok and rok or rval)
        else
            if next(col.set) then event_equip(col.set, 'scheduled') end
            if coroutine.status(job.co) == 'suspended' then
                local wait = type(rval) == 'table' and tonumber(rval.sleep) or 0
                ST.sched[#ST.sched + 1] = { at = now() + wait, co = job.co }
            end
        end
    end
end

-- commands the Lua may send (chat actions and equip class commands). Movement, facing, targeting and engaging are never allowed.
local ALLOWED_INPUT = { ma = true, magic = true, ja = true, jobability = true, ws = true, weaponskill = true, ra = true, range = true, item = true, pet = true,
    equip = true, lockstyle = true, lockstyleset = true, echo = true, p = true, party = true, l = true, l2 = true, linkshell = true, linkshell2 = true,
    s = true, say = true, t = true, tell = true, sh = true, shout = true, em = true, emote = true, macro = true, nextcastsong = true }

GS.CHAT_PER_SECOND = 6
local function queue_chat(text)
    local t = now()
    if not ST.chatWindow or t - ST.chatWindow >= 1 then ST.chatWindow, ST.chatCount = t, 0 end
    ST.chatCount = ST.chatCount + 1
    if ST.chatCount > GS.CHAT_PER_SECOND then
        log('GearSwap: command dropped (more than ' .. GS.CHAT_PER_SECOND .. ' a second from your Lua)')
        return false
    end
    if deps.queue_command then deps.queue_command(text) return true end
    local ok = pcall(function() AshitaCore:GetChatManager():QueueCommand(1, text) end)
    return ok
end

local function one_command(piece)
    local text = piece:gsub('^%s+', ''):gsub('%s+$', ''):gsub('^@', '')
    if text == '' then return end
    local lower = text:lower()
    local rest = lower:match('^input%s+(.*)$')
    if rest then
        text = text:sub(#text - #rest + 1)
        lower = rest
    end
    if lower:match('^gs%s') or lower == 'gs' or lower:match('^gearswap%s') then
        local words = {}
        for w in text:gmatch('%S+') do words[#words + 1] = w end
        table.remove(words, 1)
        ST.queue[#ST.queue + 1] = { words = words }
        return
    end
    local slash = lower:match('^//?(%a[%w_]*)')
    if slash then
        -- GearSwap tells Gambits what to do: /gg, /gambit gear and /gambit order only (never the window, load or stop commands)
        local second = lower:match('^//?%a[%w_]*%s+(%a+)')
        if slash == 'gg' or (slash == 'gambit' and (second == 'order' or second == 'gear')) then
            queue_chat('/' .. text:gsub('^//?', ''))
            return
        end
        if ALLOWED_INPUT[slash] then
            queue_chat((text:sub(1, 1) == '/' and '' or '/') .. text)
        else
            log('GearSwap: refused command "' .. text:sub(1, 60) .. '" (not allowed: the PC never moves, faces, targets or engages; no addon or system commands)')
        end
        return
    end
    log('GearSwap: refused command "' .. text:sub(1, 60) .. '" (not supported)')
end

function RT.send_command(cmd)
    local delay = 0
    for piece in (cmd .. ';'):gmatch('([^;]*);') do
        local wait = piece:lower():match('^%s*wait%s+([%d%.]+)%s*$')
        if wait then
            delay = delay + (tonumber(wait) or 0)
        elseif delay > 0 then
            ST.sched[#ST.sched + 1] = { at = now() + delay, co = coroutine.create(function() one_command(piece) end) }
        else
            one_command(piece)
        end
    end
    return true
end

-- ---------------------------------------------------------------- entry points
local function handler(name) return ST.env and type(ST.env[name]) == 'function' and not ST.off[name] and ST.env[name] or nil end

-- run a user entry point with a fresh collector. Returns ok, col.
local function run_entry(name, ...)
    local f = handler(name)
    if not f then return nil end
    refresh()
    local col = { set = {}, cancel = false, delay = nil, target = nil }
    ST.col = col
    ST.where = name
    local ok, err = RT.call(f, ...)
    ST.col = nil
    if ok then
        ST.errCount[name] = 0
    else
        ST.errCount[name] = (ST.errCount[name] or 0) + 1
        note_error(name, err)
        if ST.aborted or ST.errCount[name] >= GS.MAX_ERRORS then
            ST.off[name] = true
            say('GearSwap: "' .. name .. '" is off for this session (' .. (ST.aborted and 'it ran too long' or (GS.MAX_ERRORS .. ' errors in a row')) .. ').')
        end
    end
    return ok, col
end

local TARGET_BITS = { [1] = 'Self', [2] = 'Player', [4] = 'Party', [8] = 'Ally', [16] = 'NPC', [32] = 'Enemy', [64] = 'Corpse' }

local function skill_name(n) return n and Res.SKILLS[n] or nil end

-- GearSwap's `spell` table for an action of the pipeline
function GS.make_spell(action)
    local res = Res.new()
    local sp = Lib.T({ id = action.param, name = action.name, english = action.name, en = action.name })
    local r
    if action.type == 'spell' then
        r = res.spells[action.param]
        sp.action_type, sp.type, sp.prefix = 'Magic', 'WhiteMagic', '/magic'
    elseif action.type == 'ja' then
        r = res.job_abilities[action.param]
        sp.action_type, sp.type, sp.prefix = 'Ability', 'JobAbility', '/jobability'
    elseif action.type == 'ws' then
        r = res.weapon_skills[action.param]
        sp.action_type, sp.type, sp.prefix = 'Ability', 'WeaponSkill', '/weaponskill'
    elseif action.type == 'ranged' then
        sp.action_type, sp.type, sp.prefix, sp.name, sp.english, sp.en = 'Ranged Attack', 'Ranged Attack', '/range', 'Ranged', 'Ranged', 'Ranged'
    else
        sp.action_type, sp.type, sp.prefix = 'Item', 'Item', '/item'
    end
    if r then
        for k, v in pairs(r) do if k ~= 'skill' and k ~= 'element' then sp[k] = v end end
        sp.name = action.name or r.en
        sp.english, sp.en = sp.name, sp.name
        sp.skill = skill_name(r.skill) or action.skill
        sp.element = r.element and Res.ELEMENTS[r.element] or action.element
        sp.targets = Lib.S((function()
            local out = {}
            for bit_, n in pairs(TARGET_BITS) do if r.targets and math.floor(r.targets / bit_) % 2 == 1 then out[#out + 1] = n end end
            return out
        end)())
    else
        sp.skill, sp.element = action.skill, action.element
    end
    sp.element = sp.element or 'None'
    sp.interrupted = action.after == 'interrupted'
    local mob = State.mob_by_index(action.target_index)
    local me = Data.who()
    local tt = mob or Lib.T({ id = action.target_id, index = action.target_index, name = '?', type = 'NONE' })
    if me and (action.target_id == me.sid or action.target_index == me.idx) then tt.type = 'SELF' end
    tt.raw = tt.name
    sp.target = tt
    sp.target_id = action.target_id
    sp.target_index = action.target_index
    sp.category = action.category
    return sp
end

-- who the Lua wants as the new target: '<me>', '<t>', a name, or a player in the party
local function resolve_target(name)
    local n = tostring(name):lower()
    local mob
    if n == '<me>' or n == 'me' then mob = State.mob_by_target('me')
    elseif n == '<t>' or n == 't' then mob = State.mob_by_target('t')
    else mob = State.mob_by_name(name) end
    if mob then return { id = mob.id, index = mob.index } end
    return nil
end

local function result_of(col, extra)
    local set = Sets.norm_set(col.set)
    local res = { set = set, locks = {}, unlocks = {}, cancel = col.cancel or nil, delay = col.delay }
    if col.target then res.target = resolve_target(col.target) end
    if extra then for k, v in pairs(extra) do res[k] = v end end
    return res
end

local function table_copy(t) local o = {} for k, v in pairs(t) do o[k] = v end return o end

-- the compute handler of the pipeline (gr_gear_flow.lua set_handlers)
function GS.compute(phase, action)
    if not ST.loaded then return nil end
    if phase == 'precast' then
        local spell = GS.make_spell(action)
        ST.memo = nil
        local eventArgs = { cancel = false, handled = false }
        local okT, colT = run_entry('pretarget', spell, action, nil, eventArgs)
        if okT and colT and colT.cancel then return result_of(colT) end
        local _, col = run_entry('precast', spell, action, nil, eventArgs)
        if colT and okT then for k, v in pairs(colT.set) do col = col or { set = {} } col.set[k] = col.set[k] or v end end
        col = col or colT
        if not col then col = { set = {} } end
        if eventArgs.cancel == true and not col.cancel then col.cancel = true end
        -- the midcast of the same action runs now too, so the pipeline knows whether the action needs holding; it is kept for the release
        if not col.cancel then
            local _, colM = run_entry('midcast', spell, action, nil, eventArgs)
            ST.memo = { action = action, spell = spell, res = colM and result_of(colM) or nil }
        end
        local r = result_of(col)
        if col.cancel then
            if not col.quiet then say('GearSwap: ' .. tostring(spell.name) .. ' was cancelled by your Lua.') end
            r.cancel = true
        end
        return r
    elseif phase == 'midcast' then
        local m = ST.memo
        if m and m.action == action then
            ST.memo = nil
            return m.res
        end
        local spell = GS.make_spell(action)
        local _, col = run_entry('midcast', spell, action, nil, { cancel = false, handled = false })
        if not col then return nil end
        return result_of(col)
    elseif phase == 'aftercast' then
        ST.memo = nil
        local r = { set = {}, locks = {}, unlocks = {} }
        if action then
            local spell = GS.make_spell(action)
            local _, col = run_entry('aftercast', spell, action, nil, { cancel = false, handled = false })
            if col then
                r = result_of(col)
                ST.base = Sets.combine(ST.base, r.set)
            end
        end
        -- the Lua's worn state (aftercast and every event equip): the status poll puts it back on if a slot was missed
        return r
    end
    -- idle / engaged / resting: what the Lua last asked for
    if next(ST.base) == nil then return nil end
    return { set = table_copy(ST.base), locks = {}, unlocks = {} }
end

-- ---------------------------------------------------------------- load / unload
local function persist_modes()
    if not Files.root() or not deps.write then return end
    local text = J.encode(ST.modes or {})
    if text then
        if deps.mkdir then deps.mkdir(Files.root()) end
        deps.write(Files.root() .. 'modes.json', text)
    end
end

local function modes()
    if ST.modes then return ST.modes end
    ST.modes = {}
    local text = Files.read('modes.json')
    if text then
        local v = J.decode(text)
        if type(v) == 'table' then ST.modes = v end
    end
    return ST.modes
end

function GS.saved_mode(char, job)
    local m = modes()[tostring(char)]
    return m and m[tostring(job)] or nil
end

local function save_mode(char, job, mode)
    local m = modes()
    m[char] = m[char] or {}
    m[char][job] = mode
    persist_modes()
end

local function same_identity(char, job)
    local w = Data.who()
    return char ~= nil and job ~= nil and w ~= nil and w.name == char and Data.job_code(w.job) == job
end

function GS.mode()
    if not ST.loaded or not same_identity(ST.char, ST.job) then return 'off' end
    return Gear.owner(ST.char, ST.job) == 'lua' and 'lua-only' or 'gambits+lua'
end

function GS.set_mode(mode)
    mode = tostring(mode or ''):lower()
    if mode == 'lua-only' or mode == 'lua only' or mode == 'gearswap only' then
        mode = 'lua-only'
    elseif mode == 'gambits+lua' or mode == 'gambits + lua' or mode == 'gambits' or mode == 'both' then
        mode = 'gambits+lua'
    else
        return false, 'use gambits+lua or lua-only'
    end
    if GS.mode() == 'off' then return false, 'load a GearSwap Lua first (/gs load)' end
    if mode == 'lua-only' and Gear.owner_soon and Gear.owner_soon() then return false, 'lua-only is ' .. Gear.owner_soon() .. ' (it stays gambits+lua)' end
    if mode == 'lua-only' then
        Flow.flush('mode change')
        Gear.set_owner(ST.char, 'lua', ST.job)
        say('GearSwap Lua only: Gambits automation for you is OFF. Your Lua runs everything (mates are unchanged).')
    else
        Gear.set_owner(ST.char, 'gambits', ST.job)
        say('Gambits + GearSwap Lua: Gambits decides the actions, your Lua swaps the gear.')
    end
    save_mode(ST.char, ST.job, mode)
    return true
end

local function job_names(w)
    local short = Data.job_code(w.job)
    return short, Res.JOB_LONG[w.job]
end

local function clear_runtime()
    Gear.set_handlers({ compute = Gear.compute })
    Eq.enable('all')
    Flow.flush('lua unloaded')
    GS.reset_state()
end

function GS.unload(why)
    if not ST.loaded then return end
    local f = handler('file_unload')
    if f then
        refresh()
        ST.col = { set = {} }
        RT.call(f)
        ST.col = nil
    end
    fire('unload')
    local name, job = ST.char, ST.job
    clear_runtime()
    ST.status = 'unloaded' .. (why and (' (' .. why .. ')') or '')
    ST.char, ST.job = name, job
end

-- load the Lua of this character and job. explicit = a file name given to /gs load. Returns ok, text.
function GS.load(explicit, opts)
    local w = Data.who()
    if not w then ST.status = 'waiting for your character' return false, ST.status end
    local short, long = job_names(w)
    if not short then ST.status = 'unknown job' return false, ST.status end
    local rel, tried = Files.find_job_file(w.name, short, long, explicit)
    if not rel then
        ST.status = 'no GearSwap file found for ' .. w.name .. ' ' .. short
        return false, ST.status .. ' (looked for ' .. (tried[1] or '?') .. ' ...)'
    end
    local text = Files.read(rel)
    if text == nil then ST.status = 'could not read ' .. rel return false, ST.status end
    local hash = Files.hash(text)
    if not Files.is_trusted(hash) then
        ST.pending = { rel = rel, explicit = explicit, hash = hash }
        ST.status = rel .. ' needs your OK before it runs'
        say('This GearSwap file (' .. rel .. ') is a program. It runs inside Gambits with limited access: it can change your gear, read your '
            .. 'character data and send game commands for you. It cannot read other files, run programs or use the network. Only load files you trust. '
            .. 'Type /gs trust to allow this exact file, then /gs load.')
        return false, ST.status
    end
    if ST.loaded then GS.unload('reload') end
    GS.reset_state()
    ST.char, ST.job, ST.file, ST.hash = w.name, short, rel, hash
    RT.env_refresh = function() end
    local env = Env.build(RT)
    ST.env = env
    ST.tier = 1
    -- the main chunk (defines get_sets, precast, ... and includes the libs)
    local f, cerr = Env.compile(text, '@' .. rel)
    if not f then
        local msg = 'syntax error: ' .. err_line(cerr)
        note_error('load', cerr)
        GS.reset_state()
        ST.status = msg
        return false, msg
    end
    refresh()
    local ok, err = RT.callb(f, GS.LOAD_FIRES)
    if ok then
        local gs = env.get_sets
        if type(gs) == 'function' then
            refresh()
            ST.col = { set = {} }
            ok, err = RT.callb(gs, GS.LOAD_FIRES)
            ST.col = nil
        end
    end
    if not ok then
        local msg = err_line(err)
        if msg:lower():find('mote') or msg:lower():find('sel%-') then
            msg = msg .. ' (copy your own Mote / Selindrile libs into the gearswap/libs folder)'
        end
        note_error('load', err)
        GS.reset_state()
        ST.status = 'load failed: ' .. msg
        Gear.set_handlers({ compute = Gear.compute })
        return false, ST.status
    end
    ST.loaded = true
    ST.status = 'ok'
    Eq.enable('all')
    Gear.set_handlers({ compute = GS.compute })
    if opts and opts.mode then Gear.set_owner(w.name, opts.mode == 'lua-only' and 'lua' or 'gambits', short) end
    -- The saved mode opts this file into loading. The owner setting decides who runs actions.
    save_mode(w.name, short, GS.mode())
    -- baseline for the events, then the Lua's first look at the current state (like a reload on Windower)
    ST.lastStatus = State.status_name(w.status)
    ST.lastBuffs = nil
    ST.lastSub, ST.lastZone, ST.lastJob = w.sub, w.zone, w.job
    ST.lastPet = State.pet().isvalid == true
    say(string.format('GearSwap Lua loaded: %s (Tier %d), mode %s.', rel, ST.tier, GS.mode()))
    fire('load')
    local ok2, col = run_entry('status_change', ST.lastStatus, 'None')
    if ok2 and col and next(col.set) then event_equip(col.set, 'load') end
    return true, ST.status
end

-- ---------------------------------------------------------------- polling: status, buffs, job, pet, zone, prerender
local function diff_buffs(ids)
    local now_ = {}
    for _, id in ipairs(ids) do now_[id] = (now_[id] or 0) + 1 end
    local old = ST.lastBuffs
    ST.lastBuffs = now_
    if old == nil then return end
    for id, n in pairs(now_) do
        if (old[id] or 0) < n then
            local name = Res.buff_name(id) or ('buff ' .. id)
            local ok, col = run_entry('buff_change', name, true, { id = id })
            if ok and col and next(col.set) then event_equip(col.set, 'buff_change') end
            fire('gain buff', id)
        end
    end
    for id, n in pairs(old) do
        if (now_[id] or 0) < n then
            local name = Res.buff_name(id) or ('buff ' .. id)
            local ok, col = run_entry('buff_change', name, false, { id = id })
            if ok and col and next(col.set) then event_equip(col.set, 'buff_change') end
            fire('lose buff', id)
        end
    end
end

local function poll()
    local w = Data.who()
    if not w then return end
    local st = State.status_name(w.status)
    if ST.lastStatus ~= nil and st ~= ST.lastStatus then
        local old = ST.lastStatus
        ST.lastStatus = st
        local ok, col = run_entry('status_change', st, old)
        if ok and col and next(col.set) then event_equip(col.set, 'status_change') end
        fire('status change', w.status, old)
    else
        ST.lastStatus = st
    end
    diff_buffs(State.buff_ids())
    if ST.lastSub ~= nil and w.sub ~= ST.lastSub then
        local new, old = Res.JOBS[w.sub], Res.JOBS[ST.lastSub]
        ST.lastSub = w.sub
        local ok, col = run_entry('sub_job_change', new, old)
        if ok and col and next(col.set) then event_equip(col.set, 'sub_job_change') end
    end
    ST.lastSub = w.sub
    if ST.lastZone ~= nil and w.zone ~= ST.lastZone then
        local old = ST.lastZone
        ST.lastZone = w.zone
        fire('zone change', w.zone, old)
    end
    ST.lastZone = w.zone
    local pet = State.pet().isvalid == true
    if ST.lastPet ~= nil and pet ~= ST.lastPet then
        ST.lastPet = pet
        local ok, col = run_entry('pet_change', State.pet(), pet)
        if ok and col and next(col.set) then event_equip(col.set, 'pet_change') end
    end
    ST.lastPet = pet
    if ST.events['time change'] and #ST.events['time change'] > 0 then
        local m = State.vana().minutes
        if ST.lastTime and m ~= ST.lastTime then fire('time change', m, ST.lastTime) end
        ST.lastTime = m
    end
end

-- the host's per-frame tick (gr_gear.lua extension)
function GS.tick()
    local t = now()
    local w = Data.who()
    if w then
        local short = Data.job_code(w.job)
        if ST.loaded and (w.name ~= ST.char or short ~= ST.job) then
            ST.autoTried[ST.char .. ':' .. ST.job] = nil
            GS.unload('job changed')
        end
        if not ST.loaded and short and not ST.autoTried[w.name .. ':' .. short] and t - ST.lastPoll > 0 then
            ST.autoTried[w.name .. ':' .. short] = true
            local saved = GS.saved_mode(w.name, short)
            if saved and saved ~= 'off' then
                local ok, why = GS.load()
                if not ok then say('GearSwap Lua for ' .. short .. ' did not load: ' .. tostring(why)) end
            end
        end
    end
    if not ST.loaded then return end
    -- queued /gs commands from send_command
    if #ST.queue > 0 then
        local q = ST.queue
        ST.queue = {}
        for i, c in ipairs(q) do
            if i <= 8 then GS.command(c.words) else ST.queue[#ST.queue + 1] = c end      -- a Lua cannot flood: eight a frame at most
        end
    end
    run_sched()
    fire('prerender')
    if t - ST.lastPoll >= GS.POLL then
        ST.lastPoll = t
        poll()
    end
    if ST.flags.showswaps and Eq.sent_count() ~= ST.lastSent then
        ST.lastSent = Eq.sent_count()
        local e = Eq.log()[1]
        if e and e.kind == 'equip' then RT.add_chat(0, e.text) end
    end
end

-- ---------------------------------------------------------------- packets (events and pet actions)
local function bits(data, start, count) return Flow._bits(data, start, count) end

function GS.packet_in(e)
    if not ST.loaded or (type(e) ~= 'table' and type(e) ~= 'userdata') then return end
    if ST.events['incoming chunk'] and #ST.events['incoming chunk'] > 0 then fire('incoming chunk', e.id, e.data, e.data, false, false) end
    if e.id == 0x028 and (handler('pet_midcast') or handler('pet_aftercast')) then
        local actor = bits(e.data, 40, 32)
        local pet = State.pet()
        if pet.isvalid and actor == pet.id then
            local cat, param = bits(e.data, 82, 4), bits(e.data, 86, 16)
            local spell = Lib.T({ name = '?', english = '?', id = param, action_type = 'Monster Move', type = 'MonsterSkill', prefix = '/monsterskill', element = 'None' })
            local name = 'pet_midcast'
            if cat == 4 or cat == 6 or cat == 11 or cat == 13 or cat == 14 then name = 'pet_aftercast' end
            local ok, col = run_entry(name, spell)
            if ok and col and next(col.set) then event_equip(col.set, name) end
        end
    end
end

function GS.packet_out(e)
    if not ST.loaded or (type(e) ~= 'table' and type(e) ~= 'userdata') then return end
    if ST.events['outgoing chunk'] and #ST.events['outgoing chunk'] > 0 then fire('outgoing chunk', e.id, e.data, e.data, false, false) end
end

-- ---------------------------------------------------------------- /gs commands

-- find a set by a path like sets.idle.DT / idle.DT / sets['idle']['DT']
local function set_by_path(path)
    if not ST.env then return nil end
    local p = tostring(path or ''):gsub('%[%s*[\'"]([^\'"]+)[\'"]%s*%]', '.%1'):gsub('^sets%.', ''):gsub('^%.', '')
    local cur = ST.env.sets
    for piece in p:gmatch('[^%.]+') do
        if type(cur) ~= 'table' then return nil end
        cur = cur[piece]
    end
    if type(cur) ~= 'table' then return nil end
    return cur
end

local function set_is_gear(t)
    for k in pairs(t) do if Sets.slot_name(k) then return true end end
    return false
end

local function validate(path)
    local results = {}
    local inv, worn, who = Data.scan(true), Data.worn(), Data.who()
    local function check(name, set)
        local plan = Eq.plan(Sets.norm_set(set), { inv = inv, worn = worn, who = who })
        local bad = {}
        for _, s in ipairs(plan.skipped) do if s.why ~= 'slot is locked' then bad[#bad + 1] = s.slot .. ' ' .. tostring(s.name) .. ' (' .. tostring(s.why) .. ')' end end
        results[#results + 1] = { name = name, bad = bad }
    end
    if path and path ~= '' then
        local s = set_by_path(path)
        if not s then return nil, 'no set at ' .. path end
        check(path, s)
    else
        local function walk(t, prefix, depth)
            if depth > 6 then return end
            if set_is_gear(t) then check(prefix, t) end
            for k, v in pairs(t) do
                if type(v) == 'table' and not Sets.slot_name(k) then walk(v, prefix .. '.' .. tostring(k), depth + 1) end
            end
        end
        walk(ST.env.sets, 'sets', 0)
    end
    table.sort(results, function(a, b) return a.name < b.name end)
    return results
end

local function item_lua(info, entry)
    local aug = entry and Data.item_augments(entry) or {}
    if #aug > 0 then
        local texts = {}
        for _, a in ipairs(aug) do texts[#texts + 1] = string.format('%q', a.text) end
        return string.format('{ name=%q, augments={%s} }', info.name, table.concat(texts, ','))
    end
    return string.format('%q', info.name)
end

local function export(kind)
    local w = Data.who()
    if not w then return nil, 'waiting for your character' end
    local lines = { '-- exported by Gambits Revamped (/gs export ' .. kind .. ')', 'sets.exported = {' }
    if kind == 'inventory' then
        local inv = Data.scan(true)
        local bySlot = {}
        for _, id in ipairs({ 8, 10, 11, 12, 13, 14, 15, 16, 0 }) do
            local rec = inv.bags[id]
            for _, e in ipairs(rec and rec.items or {}) do
                local info = e.info
                if info and info.slots ~= 0 then
                    for slot = 0, 15 do
                        if Data.has_bit(info.slots, slot) then
                            bySlot[slot] = bySlot[slot] or {}
                            bySlot[slot][#bySlot[slot] + 1] = item_lua(info, e)
                        end
                    end
                end
            end
        end
        for slot = 0, 15 do
            if bySlot[slot] then lines[#lines + 1] = string.format('    -- %s\n    %s_options = { %s },', Sets.SLOT_NAME[slot], Sets.SLOT_NAME[slot], table.concat(bySlot[slot], ', ')) end
        end
    elseif kind == 'sets' then
        local function walk(t, prefix, depth)
            if depth > 6 then return end
            local keys = {}
            for k in pairs(t) do keys[#keys + 1] = k end
            table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
            for _, k in ipairs(keys) do
                local v = t[k]
                if type(v) == 'table' and not Sets.slot_name(k) then
                    if set_is_gear(v) then
                        local parts = {}
                        local n = Sets.norm_set(v)
                        for _, slot in ipairs(Sets.SLOTS) do
                            local it = n[slot]
                            if it then
                                if it.empty then parts[#parts + 1] = slot .. '="empty"'
                                elseif it.augments then
                                    local a = {}
                                    for _, x in ipairs(it.augments) do a[#a + 1] = string.format('%q', x) end
                                    parts[#parts + 1] = string.format('%s={ name=%q, augments={%s} }', slot, it.name, table.concat(a, ','))
                                else parts[#parts + 1] = string.format('%s=%q', slot, it.name) end
                            end
                        end
                        lines[#lines + 1] = string.format('    [%q] = { %s },', prefix .. tostring(k), table.concat(parts, ', '))
                    end
                    walk(v, prefix .. tostring(k) .. '.', depth + 1)
                end
            end
        end
        walk(ST.env and ST.env.sets or {}, '', 0)
    else
        for _, e in ipairs(Data.worn()) do
            local info = Data.item(e.id)
            if info then lines[#lines + 1] = string.format('    %s=%s,', Sets.SLOT_NAME[e.slot], item_lua(info, e)) end
        end
    end
    lines[#lines + 1] = '}'
    ST.exportSeq = (ST.exportSeq or 0) + 1
    local stamp = os.date('%Y%m%d_%H%M%S') .. '_' .. ST.exportSeq
    local rel = string.format('export/%s_%s_%s.lua', w.name, Data.job_code(w.job) or 'JOB', stamp)
    local ok, why = Files.write(rel, table.concat(lines, '\n') .. '\n')
    if not ok then return nil, tostring(why) end
    return rel
end

local HELP = '/gs c <text> | equip <set> | load [file] | reload | unload | trust | enable|disable <slots|all> | validate [set] | export [worn|sets|inventory] | showswaps | debugmode | mode <gambits+lua|lua-only> | status'

function GS.status_text()
    local s = ST.loaded and string.format('%s (Tier %d), mode %s', tostring(ST.file), ST.tier, GS.mode()) or ST.status
    return 'GearSwap Lua: ' .. s .. (#ST.stubList > 0 and (', ' .. #ST.stubList .. ' unsupported call(s)') or '')
end

-- returns true when the words were handled
function GS.command(words)
    local sub = tostring(words[1] or 'status'):lower()
    local rest = {}
    for i = 2, #words do rest[#rest + 1] = words[i] end
    if sub == 'c' or sub == 'command' then
        -- the Sets path: with no Lua of yours answering, `//gs c cycle <mode> [back]` steps a Gambits mode
        local word = tostring(rest[1] or ''):lower()
        if (word == 'cycle' or word == 'cycleback') and not (ST.loaded and handler('self_command')) and Gear and Gear.cycle_mode then
            local back = Gear.cycle_direction(rest[3], word == 'cycleback')
            if back == nil then say('Use //gs c cycle <mode> [back].') return true end
            local v, n = Gear.cycle_mode(rest[2], back)
            say(v and ('Mode ' .. n .. ' = ' .. v) or (tostring(n) .. '. Use //gs c cycle <mode> [back].'))
            return true
        end
        if not ST.loaded then say('GearSwap: no Lua loaded (use /gs load).') return true end
        local ok, col
        local f = handler('self_command')
        if not f then say('GearSwap: your Lua has no self_command.') return true end
        ok, col = run_entry('self_command', table.concat(rest, ' '))
        if ok and col and next(col.set) then event_equip(col.set, 'self_command') end
    elseif sub == 'load' then
        local ok, why = GS.load(rest[1])
        if not ok then say(tostring(why)) end
    elseif sub == 'reload' then
        local ok, why = GS.load()
        if not ok then say(tostring(why)) end
    elseif sub == 'unload' then
        local c, j = ST.char, ST.job
        -- Unload stale runtime state, but do not write its outgoing job's preferences.
        local current = ST.loaded and same_identity(c, j)
        GS.unload('by you')
        if current and same_identity(c, j) then
            if Gear.owner(c, j) == 'lua' then Gear.set_owner(c, 'gambits', j) end
            save_mode(c, j, 'off')
        end
        say('GearSwap Lua unloaded. Gambits runs as before.')
    elseif sub == 'trust' then
        if ST.pending then
            Files.trust(ST.pending.hash)
            say('Allowed: ' .. ST.pending.rel .. '. Now /gs load.')
            ST.pending = nil
        else
            say('Nothing waits for your OK. /gs load a file first.')
        end
    elseif sub == 'enable' or sub == 'disable' then
        if not ST.loaded then say('GearSwap: no Lua loaded.') return true end
        if #rest == 0 then say('use /gs ' .. sub .. ' <slot ...|all>') return true end
        local n = sub == 'enable' and Eq.enable(unpack_(rest)) or Eq.disable(unpack_(rest))
        say(string.format('%s %d slot(s). Locked now: %s', sub == 'enable' and 'Enabled' or 'Disabled', n or 0, Eq.locked_text()))
    elseif sub == 'equip' then
        if not ST.loaded then say('GearSwap: no Lua loaded.') return true end
        local s = set_by_path(table.concat(rest, ' '))
        if not s then say('GearSwap: no set at ' .. table.concat(rest, ' ')) return true end
        event_equip(slot_items(s), 'gs equip')
    elseif sub == 'validate' then
        if not ST.loaded then say('GearSwap: no Lua loaded.') return true end
        local res, why = validate(rest[1] and table.concat(rest, ' ') or nil)
        if not res then say(tostring(why)) return true end
        local problems = 0
        for _, r in ipairs(res) do problems = problems + #r.bad end
        say(string.format('GearSwap validate: %d set(s) checked, %d item problem(s).', #res, problems))
        local shown = 0
        for _, r in ipairs(res) do
            for _, b in ipairs(r.bad) do
                if shown < 12 then say('  ' .. r.name .. ': ' .. b) end
                shown = shown + 1
            end
        end
    elseif sub == 'export' then
        local rel, why = export(rest[1] or 'worn')
        say(rel and ('GearSwap export written: gearswap/' .. rel) or ('GearSwap export failed: ' .. tostring(why)))
    elseif sub == 'showswaps' then
        RT.set_flag('showswaps', nil)
        say('GearSwap showswaps: ' .. (ST.flags.showswaps and 'ON' or 'OFF'))
    elseif sub == 'debugmode' then
        RT.set_flag('debugmode', nil)
        say('GearSwap debugmode: ' .. (ST.flags.debugmode and 'ON' or 'OFF'))
    elseif sub == 'mode' then
        local ok, why = GS.set_mode(table.concat(rest, ' '))
        if not ok then say(tostring(why)) end
    elseif sub == 'status' then
        say(GS.status_text())
        for i, e in ipairs(ST.errors) do if i <= 3 then say('  last error: ' .. e) end end
    else
        say(HELP)
    end
    return true
end

-- ---------------------------------------------------------------- the host's extension (gr_gear.lua calls these)
function GS.unload_all() GS.unload('addon unload') end

function GS.info()
    return { loaded = ST.loaded, file = ST.file, tier = ST.tier, status = ST.status, mode = GS.mode(), errors = ST.errors, stubs = ST.stubList,
        char = ST.char, job = ST.job, pending = ST.pending ~= nil, flags = ST.flags, published = ST.published, included = ST.included }
end

function GS.published(name) return ST.published[name] end

-- the Lua panel inside the Gear tab. g = imgui, U = the editor's drawing helpers, t = the theme colors.
function GS.draw(g, Ed, U, t)
    U.colored(t.secondary, 'GearSwap Lua (emulation)')
    U.colored(ST.loaded and t.ok or t.muted, GS.status_text())
    if g.Button('Load##gr-gs-load') then GS.command({ 'load' }) end
    g.SameLine(0, U.s(6))
    if g.Button('Reload##gr-gs-reload') then GS.command({ 'reload' }) end
    g.SameLine(0, U.s(6))
    if g.Button('Unload##gr-gs-unload') then GS.command({ 'unload' }) end
    if ST.pending then
        g.SameLine(0, U.s(6))
        if g.Button('Trust this file##gr-gs-trust') then GS.command({ 'trust' }) end
    end
    if ST.loaded then
        if g.Button('Gambits + Lua##gr-gs-m1') then GS.set_mode('gambits+lua') end
        g.SameLine(0, U.s(6))
        if g.Button('Lua only##gr-gs-m2') then GS.set_mode('lua-only') end
        U.tooltip('Lua only: Gambits automation for you is OFF and your Lua runs everything. Mates are unchanged.')
    end
    for i, e in ipairs(ST.errors) do
        if i > 3 then break end
        U.colored(t.muted, e)
    end
    if #ST.stubList > 0 then U.wrapped(t.muted, 'Not supported (ignored): ' .. table.concat(ST.stubList, ', ')) end
end

return GS
