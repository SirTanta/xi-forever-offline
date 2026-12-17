--[[
gr_gear.lua: Gear Gambits, the CORE facade. Every other part (editor lines, import / export, full-Lua GearSwap) talks to this module.

THE FEATURE FLAG. Gear Gambits ships DISABLED. settings.gear_gambits (default false; Options > Experimental > Gear Gambits) is the only switch.
  * OFF: nothing here runs. packet_out / packet_in / tick return at once without reading the game or touching the event, the PC engine's
    action path is unchanged, the Gear tab shows "Gear Gambits: coming soon (enable in Options > Experimental)".
  * ON : the action pipeline (gr_gear_flow.lua) holds the player's outgoing actions and dresses them, the Gear Gambit List
    (gr_gear_lists.lua) decides what to wear, the equip engine (gr_gear_equip.lua) sends 0x050 / 0x051.

THE OWNER SWITCH. Per character and job: 'gambits' (default) or 'lua' (a full-Lua GearSwap owns the actions). With the flag ON and owner = 'lua',
blocks_gambits() is true and the PC engine (gr_player.lua) sends nothing. The flag OFF never blocks anything.

CORE API (what the other parts use):
    Gear.enabled()                       the flag
    Gear.set_enabled(on)                 the flag (saved by the host)
    Gear.owner(char, [job]) / Gear.set_owner(char, 'gambits' | 'lua', [job])
    Gear.blocks_gambits()                true when the PC engine must not send actions (flag ON and the owner is 'lua')
    Gear.packet_out(e) / packet_in(e) / tick() / unload()     the host's hooks
    Gear.set_handlers({ compute = fn(phase, action) -> { set, locks, unlocks, cancel, delay } })   replace the Gear Gambit List (a Lua owner)
    Gear.data()                          { sets, list, modes } of the current character and job (loaded lazily)
    Gear.save()                          write that data (JSON)
    Gear.put_set(name, set) / Gear.delete_set(name) / Gear.set_names() / Gear.get_set(name)
    Gear.capture(name)                   store what you wear now as a set
    Gear.use_template(tier)              replace the list with the Starter / Standard / Full template of this job
    Gear.wear(name_or_set)               put a set on now (manual)
    Gear.disable(slots...) / Gear.enable(slots...)     slot locks
    Gear.set_mode(name, value) / Gear.mode(name)
    Gear.compute(phase, action)          the default handler (the list evaluated for a phase)
    Gear.modules()                       { json, data, sets, equip, flow, lists, items, ui } the loaded modules
    Gear.lua_loaded()                    true when a full-Lua dresser replaced the list (enables the two Lua paths of the Gear tab)
    Gear.draw_lua_panel(g, Ed, U, t)     the GearSwap Lua panel (the Gear tab's GearSwap button opens it in a popup)
    Gear.ui_state() / Gear.save_ui()     window positions and sizes (saved with the addon settings)
    Gear.open_sets(name)                 /gambit gear sets: opens the Gambits window on the Gear Sets tab, Editor sub-tab (the old Set Editor window is retired)
    Gear.draw_player(g)                  the Player Gear section (called by gr_gearsets.lua)
    Gear.command(words)                  /gambit gear ...
    Gear.gs_command(words)               /gs ... (the full-Lua GearSwap emulation, gear_emu/gr_gs.lua). Returns true when it handled the words;
                                         false with the flag OFF (the line then goes on as it always did)
    Gear.emu()                           the emulation module (loaded on first use, never with the flag OFF)
    Gear.add_extension(ext)              ext = { tick, packet_in, packet_out, unload, draw(g, Ed, U, t) }: called after the core's own hooks
    Gear.io()                            import / export (gear_io/gr_gear_io.lua), loaded on first use and only when the flag is ON
]]

local G = { VERSION = 1 }

local deps = {}
local M = nil               -- the loaded modules, only after the flag was turned on once
local EXT = {}           -- extensions (the full-Lua emulation): called after the core's own hooks, only with the flag ON
local EMU = nil         -- the emulation module, loaded on first use
local IOmod, ioTried = nil, false   -- the import / export module (gear_io/), loaded on first use with the flag ON
local ST = { char = nil, job = nil, dataStatus = nil, data = nil, owners = nil, lastNote = nil, ui = {} }
G._ST = ST

function G.init(d)
    if EMU and EMU.unload_all then pcall(EMU.unload_all) end
    deps = d or {}
    M = nil
    EMU, EXT = nil, {}
    IOmod, ioTried = nil, false
    ST.char, ST.job, ST.data, ST.dataStatus, ST.before = nil, nil, nil, nil, nil
    ST.init_pending = true
end

-- ---------------------------------------------------------------- the flag
function G.enabled()
    return deps.get_enabled ~= nil and deps.get_enabled() == true
end

local function say(text) if deps.say then deps.say(text) end end
local function now() return deps.now and deps.now() or os.clock() end

-- loads the modules once (only when the flag is ON, so a flag-off install never even reads these files)
local function ensure()
    if M then return M end
    local load = deps.load or function(name) return dofile((deps.addon_path or '') .. name .. '.lua') end
    local m = {}
    m.json = load('gr_gear_json')
    m.data = load('gr_gear_data')
    m.sets = load('gr_gear_sets')
    m.lists = load('gr_gear_lists')
    m.rows = load('gr_gear_rows')
    m.rows.init(m.lists)
    m.equip = load('gr_gear_equip')
    m.flow = load('gr_gear_flow')
    local dd = { now = now }
    m.data.init(dd)
    -- the swap trace (<config>/gear/trace.log): always on while Gear Gambits is ON; a missing file only means no trace
    local okT, tr = pcall(load, 'gr_gear_trace')
    if okT and type(tr) == 'table' then
        m.trace = tr
        tr.init({ now = now, root = deps.root, enabled = G.enabled, mkdir = deps.mkdir })
    end
    local trLine = m.trace and m.trace.line or nil
    local trLater = m.trace and m.trace.later or nil
    m.sets.init({ root = deps.root, read = deps.read, write = deps.write, mkdir = deps.mkdir, list_dir = deps.list_dir }, m.json)
    m.equip.init({ now = now, send = deps.send, on_send = deps.on_equip_send, enabled = G.enabled, tp_guard = function() return G.tp_guard() end, trace = trLine, later = trLater,
        say = say }, m.data, m.sets)
    m.flow.init({ now = now, log = deps.log, enabled = G.enabled, sets = m.sets, trace = trLine, compute_why = function() return G.compute_why end, sid = function()
        local w = m.data.who()
        return w and w.sid or nil
    end,
    -- a full-Lua GearSwap judges for itself (its precast cancels, uses an echo drop...): only our own gear logic skips impossible actions
    judges = function(h) return type(h) == 'table' and h.compute == G.compute end }, m.equip, m.data)
    m.flow.set_handlers({ compute = G.compute })
    if deps.cond_lib then m.lists.set_cond_lib(deps.cond_lib()) end
    if deps.rule_cond then m.lists.set_rule_lib(deps.rule_cond) end
    -- the Gear tab: a failure here leaves the core running and the tab on its plain panel
    local okUi, errUi = pcall(function()
        m.items = load('gr_gear_items')
        m.items.init(m.data, m.sets)
        m.ui = load('gr_gear_ui')
    end)
    if not okUi then
        m.ui = nil
        if deps.log then deps.log('the Gear windows did not load: ' .. tostring(errUi)) end
    end
    M = m
    return m
end

function G.modules() return M end
function G.clock() return now() end

-- the running Gambit list shows the shipped Wear rows only while the switch is ON (gr_player.lua reads gear_on), so a change of the switch rebuilds it
local function rebuild_list()
    if deps.player_reload then pcall(deps.player_reload) end
end

function G.set_enabled(on)
    on = on == true
    if deps.set_enabled then deps.set_enabled(on) end
    if on then
        local ok, err = pcall(ensure)
        if not ok then
            if deps.set_enabled then deps.set_enabled(false) end
            rebuild_list()
            say('Gear Gambits could not start: ' .. tostring(err))
            return false
        end
        local snap = G.snapshot()
        say('Gear Gambits: ON (experimental). Your actions now go through precast, midcast and aftercast gear.'
            .. (snap and ' What you wear now is saved: /gambit gear restore puts it back.' or ''))
        G.resume_lua()
    elseif M then
        pcall(M.flow.flush, 'feature off')       -- a held action is released, never lost
        if M.trace then pcall(M.trace.flush) end
        say('Gear Gambits: OFF.')
    end
    rebuild_list()
    return true
end

-- another character's settings were loaded (login, logout, character switch): drop what belongs to the one before. A held action is released;
-- the undo snapshot, the slot locks and the loaded sets go. The switch itself is read from the new character's settings (default OFF).
function G.character_changed()
    if M then
        pcall(M.flow.flush, 'character changed')
        M.equip.clear_locks()
        M.equip.clear_pending()
    end
    ST.char, ST.job, ST.data, ST.dataStatus, ST.before = nil, nil, nil, nil, nil
    ST.sw, ST.holdSet, ST.rrLocked, ST.weapons = {}, nil, nil, nil       -- the manual switches belong to the character before
    if not M then ST.init_pending = true end
end

-- the TP guard (gap G13): your weapons are not swapped while you hold TP. Setting gear_tp_guard, default ON.
function G.tp_guard()
    if deps.get_tp_guard then return deps.get_tp_guard() ~= false end
    return ST.tpGuard ~= false
end

function G.set_tp_guard(on)
    on = on ~= false and on ~= nil
    if deps.set_tp_guard then deps.set_tp_guard(on) else ST.tpGuard = on end
    return on
end

-- the owner switch keyed by character and job is Coming soon (gr_ready.lua, feature gear_owner_per_job): until it is ready the owner is always Gambits,
-- an old saved 'lua' owner is not read, and 'lua' cannot be chosen. G.owner_soon() answers the word for the screen (nil = ready).
local readyMod, readyTried = nil, false
function G.owner_soon()
    if not readyTried then
        readyTried = true
        local load = deps.load or function(name) return dofile((deps.addon_path or '') .. name .. '.lua') end
        local ok, R = pcall(load, 'gr_ready')
        if not (ok and type(R) == 'table' and R.feature_soon) then
            local ok2, R2 = pcall(require, 'gr_ready')
            R = ok2 and type(R2) == 'table' and R2 or nil
        end
        readyMod = R
    end
    if readyMod and readyMod.feature_soon('gear_owner_per_job') then return readyMod.WORD or 'Coming soon' end
    return nil
end

-- Gear Gambits is Coming soon until it was tested in game (feature player_gearswap in xk_ready.lua). Returns the word, or nil when ready.
-- Not ready: the switch stays in Options > Experimental (testers). Ready: the Gear tab shows a Turn on button of its own.
function G.feature_soon()
    G.owner_soon()                       -- loads the ready table once
    if not readyMod then return 'Coming soon' end
    if readyMod.feature_soon('player_gearswap') then return readyMod.WORD or 'Coming soon' end
    return nil
end

-- ---------------------------------------------------------------- the owner switch (per character and job)
local function current_identity()
    local w = M and M.data.who()
    if w then return w.name, M.data.job_code(w.job) end
end

function G.owner(char, job)
    local owners = deps.get_owners and deps.get_owners() or ST.owners or {}
    local entry = owners[tostring(char or '')]
    if type(entry) == 'table' then
        job = job or select(2, current_identity())
        entry = (type(entry.jobs) == 'table' and entry.jobs[job]) or entry.default
    end
    if entry == 'lua' and G.owner_soon() then return 'gambits' end
    return entry == 'lua' and 'lua' or 'gambits'
end

function G.set_owner(char, which, job)
    which = which == 'lua' and 'lua' or 'gambits'
    if which == 'lua' and G.owner_soon() then which = 'gambits' end
    local owners = deps.get_owners and deps.get_owners() or ST.owners
    if not owners then ST.owners = {} owners = ST.owners end
    local entry = owners[char]
    if type(entry) ~= 'table' then
        entry = { default = entry == 'lua' and 'lua' or 'gambits', jobs = {} }
        owners[char] = entry
    end
    if job then
        if type(entry.jobs) ~= 'table' then entry.jobs = {} end
        entry.jobs[job] = which
    else
        entry.default = which
    end
    if deps.save then deps.save() end
    if M and G.enabled() and which == 'lua' then
        local name, active_job = current_identity()
        if char == name and (not job or job == active_job) and G.owner(char, active_job) == 'lua' then M.flow.flush('owner changed') end
    end
    return which
end

-- true when the PC engine (gr_player.lua) must not send an action now. The flag OFF never blocks.
function G.blocks_gambits()
    if not G.enabled() or not M then return false end
    local char, job = current_identity()
    return char ~= nil and G.owner(char, job) == 'lua'
end

-- ---------------------------------------------------------------- host hooks (every one returns at once when the flag is OFF)
-- the flag was already ON when the addon started: the modules load on the first hook (never when it is OFF)
local function boot()
    if M or not ST.init_pending then return end
    ST.init_pending = nil
    if G.enabled() then
        pcall(ensure)
        G.resume_lua()
    end
end

-- a Lua that was loaded in an earlier session comes back (its saved mode is on disk): the emulation loads only then
function G.resume_lua()
    if not G.enabled() or EMU then return end
    local text = deps.read and deps.root and deps.root() and deps.read(deps.root() .. 'gearswap/modes.json') or nil
    if type(text) == 'string' and (text:find('gambits+lua', 1, true) or text:find('lua-only', 1, true)) then pcall(G.emu) end
end

local function each_ext(name, ...)
    for _, x in ipairs(EXT) do
        local f = x[name]
        if f then
            local ok, err = pcall(f, ...)
            if not ok and deps.log then deps.log('gear extension ' .. name .. ': ' .. tostring(err):sub(1, 140)) end
        end
    end
end

function G.packet_out(e)
    if not G.enabled() then return false end
    boot()
    if not M then return false end
    if #EXT > 0 then each_ext('packet_out', e) end
    return M.flow.packet_out(e)
end

function G.packet_in(e)
    if not G.enabled() then return end
    boot()
    if not M then return end
    M.flow.packet_in(e)
    if e.id == 0x00A and M.trace then pcall(M.trace.flush) end        -- the swap trace is written at a zone
    if #EXT > 0 then each_ext('packet_in', e) end
end

function G.tick()
    if not G.enabled() then return end
    boot()
    if not M then return end
    if not ST.before and M.flow.state() == 'idle' then G.snapshot() end     -- before the first dress of the session
    M.flow.tick()
    if M.trace then pcall(M.trace.tick) end
    if #EXT > 0 then each_ext('tick') end
    -- an older Gear Gambit List moves into the main list once (every row OFF); tried again every few seconds until the main list can take it
    if not ST.migrateAt or now() - ST.migrateAt > 5 then
        ST.migrateAt = now()
        local okM, n = pcall(G.migrate)
        if not okM and deps.log then deps.log('gear migrate: ' .. tostring(n)) end
    end
    -- the character's drop folder: a new or changed <Name>_<JOB>.lua / .xml is read and applied (never over a set you edited)
    if not IOmod and not ioTried then G.io() end
    if IOmod then
        local ok, events = pcall(IOmod.poll, now(), { auto = deps.auto_import ~= false })
        if ok and type(events) == 'table' then
            for _, ev in ipairs(events) do
                if ev.applied then
                    say(string.format('Gear import: %s (%s) %s: %d new set(s), %d updated, %d line(s).', ev.name, ev.job, ev.status, #ev.applied.added, #ev.applied.updated, ev.applied.lines))
                else
                    say(string.format('Gear import: %s (%s) is %s. /gambit gear import %s to apply it.', ev.name, ev.job, ev.status, ev.job))
                end
            end
        elseif not ok and deps.log then deps.log('import poll: ' .. tostring(events)) end
    end
end

function G.unload()
    if #EXT > 0 then each_ext('unload') end
    if M then
        pcall(M.flow.flush, 'unload')
        if M.trace then pcall(M.trace.flush) end
    end
end

function G.add_extension(x) EXT[#EXT + 1] = x end

-- the full-Lua GearSwap emulation: loaded on first use, only with the flag ON
function G.emu()
    if EMU then return EMU end
    if not G.enabled() then return nil, 'Gear Gambits is OFF' end
    local m = ensure()
    local load = deps.load or function(name) return dofile((deps.addon_path or '') .. name .. '.lua') end
    local mod = load('gear_emu/gr_gs')
    mod.init({
        now = now, say = say, log = deps.log, load = load, addon_path = deps.addon_path, root = deps.root, read = deps.read, write = deps.write,
        mkdir = deps.mkdir, list_files = deps.list_files, queue_command = deps.queue_command, add_chat = deps.add_chat,
        weather = deps.weather, vana_time = deps.vana_time, epoch = deps.epoch,
    }, m, G)
    EMU = mod
    G.add_extension({ tick = mod.tick, packet_in = mod.packet_in, packet_out = mod.packet_out, unload = mod.unload_all, draw = mod.draw })
    return mod
end

function G.gs_command(words)
    if not G.enabled() then return false end
    local mod = G.emu()
    if not mod then return false end
    mod.command(words)
    return true
end

-- the GearSwap Lua panel (gear_emu/gr_gs.lua: load, reload, unload, trust, the two modes) for a window the Gear tab opens. When the emulation
-- has not been started yet it offers the one button that starts it.
function G.draw_lua_panel(g, Ed, U, t)
    if EMU and EMU.draw then
        pcall(EMU.draw, g, Ed, U, t)
        return true
    end
    U.colored(t.secondary, 'GearSwap Lua (emulation)')
    U.wrapped(t.muted, 'Runs your own GearSwap Lua file, sandboxed. Nothing runs until you start it.')
    if g.Button('Start it##gr-gs-open') then pcall(G.emu) end
    return false
end

function G.set_handlers(h)
    local m = ensure()
    ST.luaHandlers = type(h) == 'table' and h.compute ~= G.compute
    m.flow.set_handlers(h)
end

-- true when a full-Lua dresser replaced the Gear Gambit List (the Gear tab enables the two Lua paths only then)
function G.lua_loaded() return ST.luaHandlers == true end

-- the window state the Gear windows keep (positions, sizes, the collapsed overview), saved with the addon's settings
function G.ui_state()
    local s = deps.get_ui and deps.get_ui() or nil
    if type(s) ~= 'table' then ST.uiLocal = ST.uiLocal or {} s = ST.uiLocal end
    return s
end
function G.save_ui() if deps.save then deps.save() end end

-- the tab attaches itself to the editor on first draw (only with the flag ON)
function G.ui(Ed, U)
    local m = M
    if not (m and m.ui and m.items) then return nil end
    if ST.attached ~= Ed or ST.attachedU ~= U then
        m.ui.attach(G, Ed, U)
        ST.attached, ST.attachedU = Ed, U
    end
    return m.ui
end

-- /gambit gear sets [name]: the old standalone Set Editor window is gone; the command opens the Gambits window on your Gear Sets tab, Editor
-- sub-tab, with the set selected when a name is given. Returns false until your character is in game and the feature is ON.
function G.open_sets(name)
    if not (G.enabled() and M and M.ui) then return false end
    if not M.data.who() then return false end
    if deps.open_gear_tab then pcall(deps.open_gear_tab) end
    M.ui.open_editor(name)
    return true
end

-- ---------------------------------------------------------------- import / export (gear_io/), loaded on first use, only with the flag ON
local function read_file(path)
    if deps.read then return deps.read(path) end
    local f = io.open(path, 'rb')
    if not f then return nil end
    local t = f:read('*a')
    f:close()
    return t
end

local function list_files(dir)
    if deps.list_files then return deps.list_files(dir) end
    local out = {}
    if ashita and ashita.fs and ashita.fs.get_dir then
        local ok, list = pcall(ashita.fs.get_dir, dir, '.*', true)
        if ok and type(list) == 'table' then
            for _, f in ipairs(list) do
                local base = tostring(f):match('([^/\\]+)$')
                if base and base:find('%.%w+$') then out[#out + 1] = base end
            end
        end
    end
    return out
end

function G.io()
    if not G.enabled() then return nil, 'Gear Gambits is off' end
    if IOmod then return IOmod end
    local m = ensure()
    local load = deps.load or function(name) return dofile((deps.addon_path or '') .. name .. '.lua') end
    local ok, mod = pcall(load, 'gear_io/gr_gear_io')
    ioTried = true
    if not ok then say('Gear import / export could not start: ' .. tostring(mod)) return nil, tostring(mod) end
    local ok2, err = pcall(mod.init, {
        load = load, root = deps.root, read = read_file, write = deps.write, mkdir = deps.mkdir, list_files = list_files, now = now, say = say, gear = G,
        sets = m.sets, lists = m.lists, json = m.json,
        owned = function(name)
            local inv = m.data.scan()
            if not inv or (inv.count or 0) == 0 then return nil end
            return #m.data.find(inv, name) > 0
        end,
    })
    if not ok2 then say('Gear import / export could not start: ' .. tostring(err)) return nil, tostring(err) end
    IOmod = mod
    return mod
end

-- ---------------------------------------------------------------- the data of the current character and job
local function load_current()
    local m = ensure()
    local w = m.data.who()
    if not w or not w.name or not w.job then return nil end
    local job = m.data.job_code(w.job)
    if ST.data and ST.char == w.name and ST.job == job then return ST.data, w end
    ST.char, ST.job = w.name, job
    ST.weapons = nil                 -- the weapons held last belong to the job before
    ST.data, ST.dataStatus = m.sets.load(w.name, job)
    if ST.dataStatus ~= 'ok' and ST.dataStatus ~= 'new' and ST.dataStatus ~= 'no config folder' then say('Gear sets for ' .. job .. ': ' .. ST.dataStatus) end
    ST.migrateAt = nil
    return ST.data, w
end

function G.data()
    local d = load_current()
    return d
end

function G.save()
    if not ST.data then return false, 'nothing loaded' end
    local m = ensure()
    return m.sets.save(ST.char, ST.job, ST.data)
end

function G.put_set(name, set)
    local d = load_current()
    if not d then return false, 'not in game' end
    local ok, why = ensure().sets.put(d, name, set)
    if ok then G.save() end
    return ok, why
end

function G.delete_set(name)
    local d = load_current()
    if not d then return false end
    local ok = ensure().sets.delete(d, name)
    if ok then G.drop_picks(name) G.save() end
    return ok
end

function G.set_names()
    local d = load_current()
    return d and ensure().sets.set_names(d) or {}
end

function G.get_set(name)
    local d = load_current()
    if not d then return nil, 'not in game' end
    return ensure().sets.resolve(d, name)
end

-- what you wear now, as a set table
local function worn_set()
    local m = ensure()
    local set = {}
    for _, w in ipairs(m.data.worn()) do
        local info = m.data.item(w.id)
        if info then
            local slot = m.sets.SLOT_NAME[w.slot]
            local aug = m.data.augments(w.extra)
            if #aug > 0 then
                local texts = {}
                for _, a in ipairs(aug) do texts[#texts + 1] = a.text end
                set[slot] = { name = info.name, augments = texts }
            else
                set[slot] = info.name
            end
        end
    end
    return set
end

-- what you wear now, stored as a set
function G.capture(name)
    return G.put_set(name, worn_set())
end

-- undo: what you wore before Gear Gambits first dressed you this session, kept in memory (not in your set list). Taken when the switch goes
-- ON, or at the first tick with the switch already ON, before any gear is sent. Needs your character in game (nil otherwise; the next tick tries again).
-- A slot that was empty is not recorded: restore leaves it as it is.
function G.snapshot()
    local ok, res = pcall(function()
        if not load_current() or #ensure().data.worn() == 0 then return nil end
        local set = worn_set()
        if next(set) == nil then return nil end
        ST.before = set
        return set
    end)
    return ok and res or nil
end

-- put the snapshot back on now. Returns the wear result, or nil, why. Works only while the switch is ON (the equip engine is loaded then).
function G.restore()
    if not G.enabled() or not M then return nil, 'Gear Gambits is OFF: turn it on first, or put your gear on by hand.' end
    if not ST.before then return nil, 'nothing saved yet: your gear is saved when Gear Gambits goes on, in game' end
    return G.wear(ST.before)
end

-- the line that says what a restore did (the command and the button share it)
function G.restore_text()
    local res, why = G.restore()
    if not res then return tostring(why) end
    return string.format('Restoring the gear you wore before: %d change(s), %d skipped.', res.moves, #res.skipped)
end

-- Templates: make the EMPTY sets a Starter / Standard / Full list wears, ready to fill in (an existing set is never touched). The Wear rows of the
-- tier come with the main list (gr_player.lua adds them while this switch is ON), so there is nothing else to replace.
function G.use_template(tier)
    local d, w = load_current()
    if not d then return false, 'not in game' end
    local m = ensure()
    local made = {}
    for _, name in ipairs(m.rows.template_sets(m.data.job_code(w.job), tier)) do
        local have = false
        for k in pairs(d.sets) do if k:lower() == name:lower() then have = true break end end
        if not have then d.sets[name] = {} made[#made + 1] = name end
    end
    G.save()
    return true, made
end

-- ---------------------------------------------------------------- My rules
-- "When <condition> [and <condition>] wear <set>": lines of the Gear Gambit List of the character and job (d.list.lines, the same line shape the
-- evaluator reads: { id, on, when = { conds }, act = { type = 'wear_set', set } }), marked mine = 'rule'. They are worn over the lines of the Live
-- view, top to bottom, a later rule winning, on the gear tick that runs anyway. A condition keeps the target rule of its line (c.rule) and the
-- text it was picked by (c.text). A rule with no condition or no set never fires.
function G.rules()
    local d = load_current()
    local out = {}
    for _, l in ipairs(d and d.list and d.list.lines or {}) do if l.mine == 'rule' then out[#out + 1] = l end end
    return out
end

-- the condition lines a rule can use: the Gambit list's own lines (deps.rule_lines, gr_player.lua) and the gear moments, the action and the modes
function G.rule_lines()
    local out, seen = {}, {}
    local function add(l)
        if l.cond and l.text and not seen[l.text] then seen[l.text] = true out[#out + 1] = l end
    end
    local okL, lines = pcall(function() return deps.rule_lines and deps.rule_lines() or {} end)
    for _, l in ipairs(okL and lines or {}) do add(l) end
    for _, l in ipairs(G.left_lines()) do add(l) end
    return out
end

local function rule_at(i)
    local d = load_current()
    if not (d and d.list) then return nil end
    local n = 0
    for k, l in ipairs(d.list.lines or {}) do
        if l.mine == 'rule' then
            n = n + 1
            if n == i then return l, k, d end
        end
    end
    return nil
end

function G.add_rule()
    local d = load_current()
    if not d then return nil, 'not in game yet' end
    d.list = d.list or { lines = {} }
    d.list.lines = d.list.lines or {}
    d.list.ruleSeq = (tonumber(d.list.ruleSeq) or 0) + 1
    local l = { id = 'rule_' .. d.list.ruleSeq, on = true, mine = 'rule', when = {}, act = { type = 'wear_set' } }
    d.list.lines[#d.list.lines + 1] = l
    G.save()
    return #G.rules()
end

-- what = 'c1' | 'c2' (a line of G.rule_lines, or nil to drop the second), 'set' (a set name), 'on' (true / false)
function G.set_rule(i, what, v)
    local l = rule_at(i)
    if not l then return false, 'no such rule' end
    if what == 'c1' or what == 'c2' then
        local k = what == 'c1' and 1 or 2
        local c
        if type(v) == 'table' and v.cond then
            c = { cond = v.cond.cond, args = {}, neg = v.cond.neg or nil, rule = v.rule or 'self', text = v.text }
            for a, x in pairs(v.cond.args or {}) do c.args[a] = x end
        end
        l.when = l.when or {}
        if k == 2 and #l.when < 1 then return false, 'pick the first condition first' end
        l.when[k] = c
        if k == 1 and c == nil then l.when = {} end
    elseif what == 'set' then
        l.act = { type = 'wear_set', set = v }
    elseif what == 'on' then
        l.on = v ~= false
    else
        return false, 'unknown field'
    end
    G.save()
    return true
end

function G.move_rule(i, dir)
    local a, ka, d = rule_at(i)
    local b, kb = rule_at(i + dir)
    if not (a and b) then return false end
    d.list.lines[ka], d.list.lines[kb] = b, a
    G.save()
    return true
end

function G.del_rule(i)
    local l, k, d = rule_at(i)
    if not l then return false end
    table.remove(d.list.lines, k)
    G.save()
    return true
end

-- ---------------------------------------------------------------- Wear rows (the main Gambit list)
function G.wear_rows()
    load_current()
    return deps.player_wear_rows and deps.player_wear_rows(ST.job) or {}
end

-- a cheap fingerprint of the set names of the loaded character and job: the list on screen rebuilds its "set missing" marks when it changes
function G.sets_sig()
    local d = ST.data
    if not (d and d.sets) then return '' end
    local n, h = 0, 0
    for name in pairs(d.sets) do
        n = n + 1
        local sum = #name
        for i = 1, #name do sum = sum + name:byte(i) end
        h = (h + sum * #name) % 1000003
    end
    return n .. ':' .. h
end

-- the lines an export writes: the Wear rows YOU have (imported or made, on or off: they follow a rename, they are the truth) plus the lines of the older
-- list that are not Wear lines (locks) or were never moved. The shipped template rows are not exported: every install makes them itself.
function G.export_lines(d)
    local out = {}
    for _, l in ipairs(d and d.list and d.list.lines or {}) do
        local a = l.act
        local wear = type(a) == 'table' and a.type == 'wear_set'
        if not (wear and l.moved) then out[#out + 1] = l end
    end
    for _, r in ipairs(G.wear_rows()) do
        if r.mine and r.set then out[#out + 1] = { id = r.id, on = r.on == true, when = r.when or {}, act = { type = 'wear_set', set = r.set } } end
    end
    return out
end

function G.has_set(name)
    local d = load_current()
    if not (d and M) then return false end
    return M.sets.resolve(d, name) ~= nil
end

function G.ready() return M ~= nil and ST.data ~= nil end

-- the set names, for the Wear: picker of the main list
function G.set_list()
    local d = load_current()
    return d and M and M.sets.set_names(d) or {}
end

-- the lines of the Starter / Standard / Full list of a job (gear lines: the main list turns them into Wear rows while the switch is ON)
function G.template_lines(job, tier)
    if not M then return {} end
    return M.lists.template(job, tier).lines
end

-- the moments, the action and the modes a Wear row can wait for, as lines of the main list's condition picker
local LEFT_KEEP = { phase = true, during_action = true, action_type = true, action_name = true, action_skill = true, action_element = true, mode_is = true, not_in_town = true }
function G.left_lines()
    if not M then return {} end
    local out = {}
    for _, it in ipairs(M.lists.left_items()) do
        if LEFT_KEEP[it.cond.cond] then
            out[#out + 1] = { group = 'Gear', text = it.text, rule = 'self', cond = it.cond, help = it.help }
        end
    end
    out[#out + 1] = { group = 'Gear', text = 'Self: casting', rule = 'self', cond = { cond = 'during_action', args = {} },
        help = 'While you cast or use an ability (precast, midcast and aftercast).' }
    -- one line per action your own rows use: the set is worn for that action only and the gear from before comes back after it
    local okN, names = pcall(function() return deps.player_action_names and deps.player_action_names(ST.job) or {} end)
    for _, a in ipairs(okN and names or {}) do
        out[#out + 1] = { group = 'Gear', text = 'Action: ' .. a.name, rule = 'self', cond = { cond = 'action_name', args = { name = a.name } },
            help = 'When you use ' .. a.name .. '. The set goes on for that action only; the gear you wore before comes back after it.' }
    end
    if M.ui and M.ui.mode_list and ST.data then
        for _, md in ipairs(M.ui.mode_list(ST.data)) do
            for _, v in ipairs(md.values) do
                out[#out + 1] = { group = 'Gear', text = string.format('Mode: %s = %s', md.name, v), rule = 'self', cond = { cond = 'mode_is', args = { mode = md.name, value = v } },
                    help = string.format('When your %s mode is %s (the Live tab of Gear).', md.name, v) }
            end
        end
    end
    return out
end

-- the Wear rows of the main list that wear a set (the Editor's Delete says how many follow a rename and how many a delete would orphan)
function G.wear_count(name)
    local n = 0
    for _, r in ipairs(G.wear_rows()) do if r.set == name then n = n + 1 end end
    return n
end
function G.rename_wear_refs(old, new)
    load_current()
    return deps.player_rename_set and deps.player_rename_set(ST.job, old, new) or 0
end

-- rename a set: its slots, every line of an older Gear Gambit List, the modes that pick it (base and own) and EVERY Wear row of the main Gambit list
-- that names it (the rows you made, the edits of shipped rows and the shipped template rows). Returns true, the number of Wear rows that followed it;
-- or false, why.
function G.rename_set(old, new)
    local d = load_current()
    if not (d and M) then return false, 'not in game yet' end
    old = tostring(old or ''):gsub('^%s+', ''):gsub('%s+$', '')
    new = tostring(new or ''):gsub('^%s+', ''):gsub('%s+$', '')
    if old == '' or not d.sets[old] then return false, 'there is no set called ' .. old end
    if new == '' or new == old then return false, 'give the set a new name' end
    if new:find('+', 1, true) then return false, 'a set name cannot hold a +' end
    if d.sets[new] then return false, 'there is a set called ' .. new .. ' already' end
    d.sets[new], d.sets[old] = d.sets[old], nil
    for _, line in ipairs(d.list and d.list.lines or {}) do
        if line.act and line.act.type == 'wear_set' and line.act.set == old then line.act.set = new end
    end
    -- the import records name sets too: follow the rename, and remember file name -> new name so the next import of the file does not bring the old name back
    for _, imp in pairs(d.list and d.list.imports or {}) do
        local from, chained = imp.renamed_from or {}, false
        for k, v in pairs(from) do
            if v == old then from[k], chained = new, true end
        end
        local hit = chained
        if imp.sets and imp.sets[old] ~= nil then imp.sets[new], imp.sets[old], hit = imp.sets[old], nil, true end
        if hit then
            if not chained then from[old] = new end
            for k, v in pairs(from) do if k == v then from[k] = nil end end       -- renamed back to the name the file uses
            imp.renamed_from = next(from) ~= nil and from or nil
        end
    end
    local rows = G.rename_wear_refs(old, new)
    for k, v in pairs(d.modes) do
        if k == '@base:' .. old then d.modes['@base:' .. new], d.modes[k] = v, nil end
        if k == '@own:' .. old then d.modes['@own:' .. new], d.modes[k] = v, nil end
        if (k:sub(1, 6) == '@base:' or k:sub(1, 5) == '@pick') and v == old then d.modes[k] = new end      -- a set picker follows the rename
    end
    G.save()
    return true, rows
end

-- move the lines of an older Gear Gambit List (and of every later import) into the main list, each line once: every row arrives OFF
function G.migrate()
    local d = load_current()
    if not (d and M and M.rows) then return nil, 'not ready' end
    if not d.list then return 0 end
    local n, extra = M.rows.migrate(d, ST.job, deps.player_add_rows)
    if n == nil then return nil, extra end
    G.save()
    if n > 0 then say(string.format('Gear Gambits: %d line%s of your old Gear Gambit List moved into your %s Gambit list. They are OFF: switch on the ones you want.', n, n == 1 and '' or 's', ST.job)) end
    if extra == nil then return n end
    return n, extra
end

function G.wear(what)
    local m = ensure()
    local set = what
    if type(what) == 'string' then
        local d = load_current()
        local why
        set, why = m.sets.resolve(d or m.sets.new_data(), what)
        if not set then return nil, why end
    end
    local res, why = m.flow.wear_manual(set)
    if not res then return nil, why end
    for _, s in ipairs(res.skipped) do
        if s.why == m.equip.TP_WHY then res.reply = 'Weapons kept while you hold TP (Gear options: TP guard).' break end
    end
    return res
end

function G.disable(...) return ensure().equip.disable(...) end
function G.enable(...) return ensure().equip.enable(...) end

function G.set_mode(name, value)
    local d = load_current()
    if not d then return false end
    d.modes[tostring(name)] = value
    G.save()
    if M and M.trace then M.trace.line(string.format('[mode] %s = %s, saved', tostring(name), tostring(value))) end
    return true
end

-- the next value of a mode (the one before it with back), wrapping; the name matches without case and without Mote's trailing "Mode"
-- (OffenseMode finds Offense). Returns the new value and the mode's name; or nil, why.
-- the direction word of a cycle command: false (forward), true (back) or nil when it is anything else. `cycleback` takes no direction word.
function G.cycle_direction(word, cycleback)
    local w = tostring(word or ''):lower()
    if cycleback then return w == '' and true or nil end
    if w == '' then return false end
    if w == 'back' then return true end
    return nil
end

function G.cycle_mode(name, back)
    local d = load_current()
    if not (d and M and M.ui and M.ui.mode_list) then return nil, 'not in game yet' end
    local want = tostring(name or ''):lower()
    local found
    for _, md in ipairs(M.ui.mode_list(d)) do
        local n = md.name:lower()
        if n == want or n .. 'mode' == want then found = md break end
    end
    if not found then return nil, 'there is no mode called ' .. tostring(name or '') end
    local values, cur, at = found.values, d.modes[found.name], 0
    if #values == 0 then return nil, 'mode ' .. found.name .. ' has no values' end
    for i, v in ipairs(values) do if v == cur then at = i break end end
    local to = back and (at <= 1 and #values or at - 1) or (at >= #values and 1 or at + 1)
    G.set_mode(found.name, values[to])
    return values[to], found.name
end

function G.mode(name)
    local d = load_current()
    return d and d.modes[tostring(name)] or nil
end

-- ---------------------------------------------------------------- the set pickers of the Live view
-- Each moment can name the set it wears instead of the set its name picks (Auto). Saved per character and job in the modes table as
-- '@pick:<slot>:<value>' = set name or '@nothing'; no key = Auto. A pick belongs to the value of the dropdown that rules its moment:
-- Idle (standing), Offense (fighting), Defense (worn standing and fighting while it is not Normal), Accuracy (weapon skills: slot WS) and
-- Casting (the cast start, each kind of spell 'Type.<key>' and each spell picked by name 'Spell.<name>').
G.PICK_MODE = { Offense = 'Offense', Defense = 'Defense', Idle = 'Idle', WS = 'Accuracy', CastStart = 'Casting' }
G.NOTHING = '@nothing'

-- a pick can be for this job only (any), or narrower: this sub job, this weapon type, this exact weapon. The most specific that
-- has a pick wins, then the next: weapon, weapon type, sub job, any. Key: '@pick:<slot>:<value>' (any) or '@pick@<scope>=<what>:<slot>:<value>'.
G.SCOPES = { 'weapon', 'wtype', 'sub', 'any' }
local WSKILL = { [1] = 'Hand-to-Hand', [2] = 'Dagger', [3] = 'Sword', [4] = 'Great Sword', [5] = 'Axe', [6] = 'Great Axe', [7] = 'Scythe',
    [8] = 'Polearm', [9] = 'Katana', [10] = 'Great Katana', [11] = 'Club', [12] = 'Staff', [25] = 'Archery', [26] = 'Marksmanship' }
G.WEAPON_SKILL_NAME = WSKILL

-- what you are now: { sub = 'WAR', wtype = 'Sword', weapon = 'Excalibur' } (each nil when unknown); a test may set ST.ctxTest
function G.pick_context()
    if ST.ctxTest then return ST.ctxTest end
    local out = {}
    if not M then return out end
    local w = M.data.who()
    if w and w.sub and tonumber(w.sub) and tonumber(w.sub) > 0 then out.sub = M.data.job_code(w.sub) end
    local ok, list = pcall(M.data.worn)
    for _, x in ipairs(ok and type(list) == 'table' and list or {}) do
        if x.slot == 0 then
            local info = M.data.item(x.id)
            if info then out.weapon = info.name out.wtype = WSKILL[tonumber(info.skill) or -1] end
        end
    end
    return out
end

local function scope_tag(scope, ctx)
    if scope == nil or scope == 'any' then return '' end
    local what = (ctx or G.pick_context())[scope]
    if not what then return nil end           -- nothing held / no sub job: that scope cannot be used now
    return '@' .. scope .. '=' .. tostring(what)
end

local function pick_key(slot, value, tag) return '@pick' .. (tag or '') .. ':' .. tostring(slot) .. ':' .. tostring(value) end

-- the dropdown whose value a picker follows
function G.pick_mode(slot)
    slot = tostring(slot or '')
    if G.PICK_MODE[slot] then return G.PICK_MODE[slot] end
    if slot:sub(1, 5) == 'Type.' or slot:sub(1, 6) == 'Spell.' then return 'Casting' end
    if slot:sub(1, 7) == 'WSName.' then return 'Accuracy' end
    return nil
end

-- nil = Auto, false = Nothing, else the real name of the set. A set that is gone is Auto again.
local function pick_at(d, slot, value, tag)
    local v = d and d.modes and d.modes[pick_key(slot, value, tag)]
    if v == nil then return nil end
    if v == G.NOTHING then return false end
    for _, n in ipairs(ensure().sets.set_names(d)) do if n:lower() == tostring(v):lower() then return n end end
    return nil
end

-- the pick that applies now: the most specific scope with one (from = the scope), only scopes less specific than `below` when given
local function pick_of(d, slot, value, below)
    local ctx = G.pick_context()
    local started = below == nil
    for _, sc in ipairs(G.SCOPES) do
        if started then
            local tag = scope_tag(sc, ctx)
            if tag then
                local p = pick_at(d, slot, value, tag)
                if p ~= nil then return p, sc end
            end
        end
        if sc == below then started = true end
    end
    return nil
end
G._pick_of = pick_of

-- the pick of a slot for a value (the value chosen now when none is given). scope nil = the one that applies now; a scope = only that one
function G.mode_pick(slot, value, scope)
    local d = load_current()
    if not (d and M) then return nil end
    if value == nil then value = d.modes[G.pick_mode(slot) or ''] or 'Normal' end
    if scope then
        local tag = scope_tag(scope)
        if not tag then return nil end
        return pick_at(d, slot, value, tag)
    end
    local p = pick_of(d, slot, value)
    return p
end

-- what a scope falls back to when it has no pick: the pick of a less specific scope (and that scope), or nil (the set its name picks)
function G.fallback_pick(slot, value, scope)
    local d = load_current()
    if not (d and M) or scope == nil or scope == 'any' then return nil end
    if value == nil then value = d.modes[G.pick_mode(slot) or ''] or 'Normal' end
    local p = pick_of(d, slot, value, scope)
    return p
end

-- choice: nil or '@auto' = Auto, '@nothing' = Nothing, else a set name; value nil = the value chosen now; scope nil = 'any'.
-- Returns true; or false, why.
function G.set_mode_pick(slot, value, choice, scope)
    local d = load_current()
    if not (d and M) then return false, 'not in game yet' end
    local mode = G.pick_mode(slot)
    if not mode then return false, 'there is no picker called ' .. tostring(slot) end
    if value == nil then value = d.modes[mode] or 'Normal' end
    local tag = scope_tag(scope)
    if not tag then return false, 'there is no ' .. (scope == 'sub' and 'sub job' or 'weapon') .. ' now' end
    local key = pick_key(slot, value, tag)
    if choice == nil or choice == '@auto' then
        d.modes[key] = nil
    elseif choice == G.NOTHING then
        d.modes[key] = G.NOTHING
    else
        local real
        for _, n in ipairs(ensure().sets.set_names(d)) do if n:lower() == tostring(choice):lower() then real = n break end end
        if not real then return false, 'there is no set called ' .. tostring(choice) end
        d.modes[key] = real
    end
    G.save()
    if M.trace then M.trace.line(string.format('[pick] %s (%s = %s) -> %s, saved', tostring(slot), tostring(mode), tostring(value), tostring(d.modes[key] or 'Auto'))) end
    return true
end

-- the picks of the values chosen now: { [slot] = { value = 'Acc', set = name | false } }; a slot left on Auto is not in it. The spells and
-- weapon skills picked by name are not in it (G.compute reads the one of the action).
function G.current_picks(d)
    d = d or load_current()
    local out = {}
    if not (d and M) then return out end
    for slot, mode in pairs(G.PICK_MODE) do
        local value = d.modes[mode] or 'Normal'
        local p = pick_of(d, slot, value)
        if p ~= nil then out[slot] = { value = value, set = p } end
    end
    local cv = tostring(d.modes.Casting or 'Normal')
    for k in pairs(d.modes) do
        local slot, value = tostring(k):match('^@pick[^:]*:(Type%.[^:]+):(.+)$')
        if slot and value == cv and out[slot] == nil then
            local p = pick_of(d, slot, value)
            if p ~= nil then out[slot] = { value = value, set = p } end
        end
    end
    return out
end

-- the spells given a line of their own ("Add a spell"): saved as '@spell:<name>'
function G.picked_spells()
    local d = load_current()
    local out = {}
    for k in pairs(d and d.modes or {}) do
        local n = tostring(k):match('^@spell:(.+)$')
        if n then out[#out + 1] = n end
    end
    table.sort(out)
    return out
end

function G.add_spell_line(name, on)
    local d = load_current()
    if not d or not name or name == '' then return false end
    d.modes['@spell:' .. name] = on ~= false and 'on' or nil
    if on == false then
        for k in pairs(d.modes) do if tostring(k):match('^@pick[^:]*:Spell%.(.+):[^:]+$') == name then d.modes[k] = nil end end
    end
    G.save()
    return true
end

-- the spells the job (main and sub) casts at its level, by name, from the spell list (gr_spells.lua)
function G.job_spells()
    local w = M and M.data.who()
    if not w then return {} end
    local ok, list = pcall(require, 'gr_spells')
    if not ok or type(list) ~= 'table' then return {} end
    local out = {}
    for _, s in ipairs(list) do
        local lv = s.lv or {}
        local main, sub = lv[tonumber(w.job) or -1], lv[tonumber(w.sub) or -1]
        if (main and main <= (tonumber(w.lvl) or 99)) or (sub and sub <= (tonumber(w.slvl) or 0)) then out[#out + 1] = s[2] end
    end
    table.sort(out)
    return out
end

-- the kinds of spell this job casts (gr_gear_lists.lua L.SPELL_TYPES), for the Live view
function G.job_spell_types()
    local w = M and M.data.who()
    if not w then return {} end
    return M.lists.spell_types({ M.data.job_code(w.job), M.data.job_code(w.sub) }, G.job_spells())
end

-- a deleted set: every pick that named it is Auto again
function G.drop_picks(name)
    local d = load_current()
    if not d then return 0 end
    local n = 0
    for k, v in pairs(d.modes) do
        if type(k) == 'string' and k:sub(1, 5) == '@pick' and type(v) == 'string' and v:lower() == tostring(name):lower() then d.modes[k] = nil n = n + 1 end
    end
    if n > 0 then G.save() end
    return n
end

-- ---------------------------------------------------------------- the mini menu: the modes and your filled sets, one click each
function G.mini()
    if deps.get_mini then return deps.get_mini() == true end
    return ST.mini == true
end

function G.set_mini(on)
    on = on == true
    if deps.set_mini then deps.set_mini(on) else ST.mini = on end
end

-- the sets that hold at least one piece (an empty set would change nothing)
function G.filled_sets()
    local d = load_current()
    local out = {}
    if not d then return out end
    local m = ensure()
    for _, n in ipairs(m.sets.set_names(d)) do
        local s = m.sets.resolve(d, n)
        if s and next(s) ~= nil then out[#out + 1] = n end
    end
    table.sort(out)
    return out
end

-- ---------------------------------------------------------------- the manual switches: on until you switch them off, this session only
-- hold       wears one set over everything (standing, fighting and every action) until you press End
-- rr         wears the set named RR and keeps your head and body as they are (locked); off unlocks them
-- supertank  no Running set over your standing gear
G.SWITCHES = { 'hold', 'rr', 'supertank' }
G.SWITCH_TEXT = { hold = 'Hold', rr = 'RR', supertank = 'Super tank' }
G.SWITCH_TIP = {
    hold = 'Hold freezes your gear on one set: it is worn over everything, standing, fighting and every action, until you press End.',
    rr = 'RR wears your set named RR while you stand, fight or rest, and locks your head and body so nothing swaps them. Off unlocks them.',
    supertank = 'Super tank: your set named Running is not put on while you stand, so your tank gear stays on.',
}
ST.sw = {}

function G.switch(name) return ST.sw[tostring(name or ''):lower()] == true end
function G.hold_set() return ST.holdSet end

-- the real name of a set (any case), or nil
local function set_named(d, name)
    if not name or not d then return nil end
    for _, n in ipairs(ensure().sets.set_names(d)) do if n:lower() == tostring(name):lower() then return n end end
    return nil
end

-- switch one on or off. Returns true, the line to show; or nil, why.
function G.set_switch(name, on, arg)
    name, on = tostring(name or ''):lower(), on == true
    if not G.SWITCH_TEXT[name] then return nil, 'there is no switch called ' .. name .. ' (hold, rr, supertank)' end
    if not G.enabled() or not M then return nil, 'Gear Gambits is OFF' end
    local d = load_current()
    if not d then return nil, 'not in game yet' end
    if name == 'hold' then
        if on then
            local set = set_named(d, arg) or (not arg and (set_named(d, ST.holdSet) or set_named(d, 'Hold') or G.filled_sets()[1])) or nil
            if not set then return nil, arg and ('there is no set called ' .. tostring(arg)) or 'make a set first (a set named Hold is picked by itself)' end
            ST.holdSet, ST.sw.hold = set, true
            local res, why = G.wear(set)
            return true, 'Hold: wearing ' .. set .. ' until you press End.' .. (res and res.reply and (' ' .. res.reply) or (not res and (' ' .. tostring(why)) or ''))
        end
        ST.sw.hold = false
        M.flow.unpin()          -- Hold's own Wear ends with it: the sets of the moment go back on at once, as GearSwap's handle_idle()
        return true, 'Hold ended: your gear follows your actions again.'
    elseif name == 'rr' then
        if on then
            local set = set_named(d, 'RR')
            if not set then return nil, 'you have no set named RR yet: make it with New in the Editor' end
            if ST.rrLocked then M.equip.enable(ST.rrLocked) end
            ST.sw.rr = true
            G.wear(set)
            local mine = {}
            for _, s in ipairs({ 'head', 'body' }) do if not M.equip.locked(s) then mine[#mine + 1] = s end end
            M.equip.disable(mine)
            ST.rrLocked = mine
            return true, 'RR on: wearing RR, head and body locked.'
        end
        ST.sw.rr = false
        if ST.rrLocked then M.equip.enable(ST.rrLocked) end
        ST.rrLocked = nil
        M.flow.unpin()
        return true, 'RR off: head and body unlocked.'
    end
    ST.sw[name] = on
    return true, G.SWITCH_TEXT[name] .. (on and ' on.' or ' off.')
end

function G.toggle_switch(name, arg)
    local ok, text = G.set_switch(name, not G.switch(name), arg)
    say(ok and text or tostring(text))
    return ok
end

-- a switch drawn like a pill (the knob on the right while it is on) when the ImGui draw list is there, else a checkbox. True when pressed.
function G.toggle(gg, label, on, id)
    if gg.InvisibleButton and gg.GetWindowDrawList and gg.GetCursorScreenPos then
        local ok, pressed = pcall(function()
            local p = gg.GetCursorScreenPos()
            local x, y = p[1] or p.x, p[2] or p.y
            local h = (gg.GetTextLineHeight and gg.GetTextLineHeight() or 16) + 4
            local w = math.floor(h * 1.9)
            local hit = gg.InvisibleButton(id, { w, h })
            local function col(r, g_, b)
                if gg.ColorConvertFloat4ToU32 then return gg.ColorConvertFloat4ToU32({ r, g_, b, 1 }) end
                return 0xFF000000 + math.floor(b * 255) * 65536 + math.floor(g_ * 255) * 256 + math.floor(r * 255)
            end
            local dl = gg.GetWindowDrawList()
            dl:AddRectFilled({ x, y }, { x + w, y + h }, on and col(0.30, 0.69, 0.31) or col(0.36, 0.36, 0.40), h / 2)
            dl:AddCircleFilled({ on and (x + w - h / 2) or (x + h / 2), y + h / 2 }, h / 2 - 2, col(1, 1, 1), 16)
            gg.SameLine(0, 6)
            gg.Text(label .. (on and ': ON' or ': OFF'))
            return hit
        end)
        if ok then return pressed == true end
    end
    if gg.Checkbox then return gg.Checkbox(label .. id, { on }) == true end
    return gg.Button(label .. (on and ': ON' or ': OFF') .. id) == true
end

-- a macro may quote a set name ("/gg \"Engaged.DT\"", '/gambit gear wear "JA.Shield Bash"'): the quotes are not part of the name
local function unquote(words)
    local out = {}
    for _, w in ipairs(words or {}) do
        w = tostring(w):gsub('^["\']+', ''):gsub('["\']+$', '')
        if w ~= '' then out[#out + 1] = w end
    end
    return out
end
G._unquote = unquote

-- the words from the n-th on, one name with its spaces ("JA.Shield Bash", "WS.Savage Blade"); nil when there are none
local function rest_name(words, n)
    local out = {}
    for i = n, #words do out[#out + 1] = words[i] end
    return #out > 0 and table.concat(out, ' ') or nil
end

-- /gg: the short form for macros. "/gg menu", "/gg <value>" (a dropdown value: pdt, dt, acc, refresh, macc, normal), "/gg <set>" wears a set,
-- "/gg hold [set]", "/gg end", "/gg rr", "/gg supertank" (the switches, each word turns its switch over)
function G.quick(words)
    words = unquote(words)
    local want = table.concat(words or {}, ' ')
    local low = want:lower()
    -- the mini window opens with Gear Gambits OFF too: its On switch is at the top
    if not G.enabled() and not ((low == '' or low == 'menu') and G.feature_soon() == nil) then say('Gear Gambits is OFF') return end
    if low == '' or low == 'menu' then
        G.set_mini(not G.mini())
        say(G.mini() and 'Gear mini menu on.' or 'Gear mini menu off.')
        return
    end
    local w1 = tostring((words or {})[1] or ''):lower()
    if w1 == 'end' then
        local ok, text = G.set_switch('hold', false)
        say(ok and text or tostring(text))
        return
    end
    if w1 == 'hold' and (words[2] ~= nil or not G.switch('hold')) then
        local rest = {}
        for i = 2, #words do rest[#rest + 1] = words[i] end
        local ok, text = G.set_switch('hold', true, #rest > 0 and table.concat(rest, ' ') or nil)
        say(ok and text or tostring(text))
        return
    end
    if G.SWITCH_TEXT[w1] and #words == 1 then G.toggle_switch(w1) return end
    local d = load_current()
    if not (d and M and M.ui and M.ui.mode_list) then say('Not in game yet.') return end
    local list = M.ui.mode_list(d)
    if low == 'normal' then                      -- back to your plain sets (the Accuracy level is its own dropdown and stays)
        for _, md in ipairs(list) do if md.name ~= 'Accuracy' then G.set_mode(md.name, md.values[1]) end end
        say('Gear: all Normal (your TP set).')
        return
    end
    -- a value of the Defense dropdown is looked up first: /gg pdt, dt, bdt, pdt_acc change what you wear standing AND
    -- fighting (Idle.<value> and Engaged.<value>), as the old GearSwap's TP set did. Offense keeps its own value.
    local order = {}
    for _, md in ipairs(list) do if md.name == 'Defense' then order[#order + 1] = md end end
    for _, md in ipairs(list) do if md.name ~= 'Defense' then order[#order + 1] = md end end
    for _, md in ipairs(order) do
        for _, v in ipairs(md.values) do
            if tostring(v):lower() == low then
                G.set_mode(md.name, v)
                say(md.name .. ' = ' .. tostring(v) .. (md.name == 'Defense' and ' (standing and fighting)' or ''))
                return
            end
        end
    end
    local names = ensure().sets.set_names(d)
    for _, n in ipairs(names) do
        if n:lower() == low then
            local res, why = G.wear(n)
            say(not res and tostring(why) or res.reply or ('Wearing ' .. n .. '.'))
            return
        end
    end
    -- a mode you have no set for yet: choose it anyway and say what to make
    G.set_mode('Defense', want:upper())
    say('Defense = ' .. want:upper() .. '. You have no set named Engaged.' .. want:upper() .. ' or Idle.' .. want:upper() .. ' yet: make them with New in the Editor.')
end

-- your own numbers from the server (gv|me lines), asked again while the Gear tab shows them
-- Asked only when what changes your numbers changes (gear, buffs, level, job); again after STATS_EVERY if no answer came.
G.STATS_EVERY = 3
local function stats_key()
    local ok, key = pcall(function()
        local m, parts = ensure(), {}
        for _, w in ipairs(m.data.worn()) do parts[#parts + 1] = w.slot .. '=' .. w.id end
        local who = m.data.who() or {}
        for id, on in pairs(who.buffs or {}) do if on then parts[#parts + 1] = 'b' .. tostring(id) end end
        table.sort(parts)
        return table.concat(parts, ',') .. '|' .. tostring(who.lvl) .. '|' .. tostring(who.job)
    end)
    return ok and key or ''
end

function G.ask_stats(t)
    if not deps.ask_stats then return end
    local key = stats_key()
    if ST.stats and key == ST.stats_key then return end
    if key == ST.stats_key and ST.stats_at and t - ST.stats_at < G.STATS_EVERY then return end
    if deps.ask_stats() then ST.stats_at, ST.stats_key = t, key end
end

function G.feed_stats(line)
    local key, base, bonus = tostring(line):match('gv|me|st|([^|]+)|([^|]+)|(%-?%d+)')
    -- the server has no gear view file: it says so, and the Gear tab says so instead of waiting for numbers forever
    if tostring(line):find('gear view is not installed', 1, true) then ST.stats_why = 'not installed' return end
    if key then
        ST.stats_why = nil
        ST.stats_in = ST.stats_in or {}
        ST.stats_in[key] = { base = tonumber(base), bonus = tonumber(bonus) or 0 }
    elseif tostring(line):find('gv|me|end', 1, true) and ST.stats_in then
        ST.stats, ST.stats_in = ST.stats_in, nil
    end
end

function G.stats() return ST.stats end
-- why there are no numbers: 'not installed' when the server answered that its gear view is missing, else nil (still asking)
function G.stats_why() return ST.stats_why end

-- ---------------------------------------------------------------- the mini window: its state at a glance, in step with the Gear tab
-- Lit (the theme's active colour): the set you wear now, the set Hold holds, a switch that is on, a dropdown away from its first value (Normal).
-- Dim: everything else. An empty set is dim and cannot be clicked. With Gear Gambits OFF only the On / Off control works; the rest is greyed.
G.MINI_EVERY = 0.5          -- what you wear is compared with your sets at most twice a second, as the Gear tab's "matches the set" line

-- every set of the job: { name, filled }, by name
function G.mini_sets()
    local out = {}
    local d = M and load_current()
    if not d then return out end
    for _, n in ipairs(M.sets.set_names(d)) do
        local s = M.sets.resolve(d, n)
        out[#out + 1] = { name = n, filled = s ~= nil and next(s) ~= nil }
    end
    return out
end

-- the names (lower case) of the sets whose every slot is worn now. Cached for G.MINI_EVERY seconds (the bags are read).
function G.worn_sets()
    local d = M and load_current()
    if not d then return {} end
    local t = now()
    if ST.miniWorn and ST.miniWornFor == d and t - (ST.miniWornAt or -100) < G.MINI_EVERY then return ST.miniWorn end
    local out = {}
    local ok = pcall(function()
        local worn = {}
        for _, w in ipairs(M.data.worn()) do
            local info, slot = M.data.item(w.id), M.sets.SLOT_NAME[w.slot]
            if info and slot then worn[slot] = tostring(info.name):lower() end
        end
        for _, n in ipairs(M.sets.set_names(d)) do
            local s = M.sets.resolve(d, n)
            local same, any = true, false
            for slot, it in pairs(s or {}) do
                any = true
                if it.empty then same = worn[slot] == nil else same = worn[slot] ~= nil and worn[slot] == tostring(it.name or ''):lower() end
                if not same then break end
            end
            if same and any then out[n:lower()] = true end
        end
    end)
    ST.miniWorn, ST.miniWornAt, ST.miniWornFor = ok and out or {}, t, d
    return ST.miniWorn
end

-- what the mini window shows lit: { on, sets = { name = 'worn' | 'held' }, switches = { name = true }, modes = { name = true } }
function G.mini_state()
    local st = { on = G.enabled() and M ~= nil, sets = {}, switches = {}, modes = {} }
    if not st.on then return st end
    for n in pairs(G.worn_sets()) do st.sets[n] = 'worn' end
    if ST.sw.hold and ST.holdSet then st.sets[ST.holdSet:lower()] = 'held' end
    for _, name in ipairs(G.SWITCHES) do st.switches[name] = G.switch(name) end
    local d = load_current()
    if d and M.ui and M.ui.mode_list then
        for _, md in ipairs(M.ui.mode_list(d)) do
            local v = d.modes[md.name] or md.values[1]
            st.modes[md.name] = v ~= nil and v ~= md.values[1]
        end
    end
    return st
end

-- why a set clicked by hand may come off again (shown under the sets after a click, and on every set button)
G.MINI_WHY = 'Worn until you stand up, fight or rest, and an action puts its own gear on over it for that action. Hold keeps it on over everything.'

-- ("massive: sort it and make it collapsable") the window folds into three sections, each under a header you click:
-- Switches (Hold, RR, Super tank), Modes (the dropdowns) and Sets. Sets starts open, the other two folded; a folded header says what is
-- away from its default ("Modes: Offense DT, Idle Refresh"), so nothing that is on hides. The fold state is kept with the settings.
G.MINI_FOLD_DEFAULT = { switches = false, modes = false, sets = true, empty = false }

function G.mini_open(name)
    local s = G.ui_state()
    local f = type(s.mini_fold) == 'table' and s.mini_fold or nil
    if f and f[name] ~= nil then return f[name] == true end
    return G.MINI_FOLD_DEFAULT[name] == true
end

function G.set_mini_open(name, on)
    local s = G.ui_state()
    if type(s.mini_fold) ~= 'table' then s.mini_fold = {} end
    s.mini_fold[name] = on == true
    G.save_ui()
end

-- the sets in groups, in this order; a set goes to the first rule (by `test`) its lower-case name matches. `strip`: the prefix dropped
-- from the button under its group's label (WS.Savage Blade shows as Savage Blade under Weapon skills).
G.MINI_GROUPS = {
    { key = 'idle', label = 'Idle', strip = 'idle' },
    { key = 'engaged', label = 'Engaged', strip = 'engaged' },
    { key = 'casting', label = 'Casting' },
    { key = 'healing', label = 'Healing', strip = 'healing' },
    { key = 'ws', label = 'Weapon skills', strip = 'ws' },
    { key = 'ja', label = 'Abilities', strip = 'ja' },
    { key = 'other', label = 'Other' },
}
local MINI_TESTS = {     -- checked in this order (Midcast.Cure is Healing, not Casting)
    { 'ws', { '^ws%.', '^ws$', '^weaponskill' } },
    { 'ja', { '^ja%.', '^ja$', '^ability' } },
    { 'healing', { '^healing', 'cure', 'curaga', 'waltz', 'regen', '^heal' } },
    { 'casting', { '^precast', '^midcast', '^fc$', '^fc%.', '^fastcast', '^fast cast', '^nuke', '^magic', '^enfeebl', '^enhanc', '^elemental', '^song', '^ninjutsu', '^cast' } },
    { 'idle', { '^idle', '^resting', '^rest$', '^running', '^town', '^kite' } },
    { 'engaged', { '^engaged', '^tp$', '^tp%.', '^melee' } },
}

function G.mini_group(name)
    local low = tostring(name or ''):lower()
    for _, rule in ipairs(MINI_TESTS) do
        for _, p in ipairs(rule[2]) do if low:find(p) then return rule[1] end end
    end
    return 'other'
end

-- { { key, label, sets = { { name, filled, text } } } } for the sets shown (empty ones only with `empty`); groups with no set are left out.
-- Inside a group: the plain set first (Idle before Idle.Refresh), then by name.
function G.mini_groups(sets, empty)
    local by = {}
    for _, s in ipairs(sets or {}) do
        if s.filled or empty then
            local k = G.mini_group(s.name)
            by[k] = by[k] or {}
            by[k][#by[k] + 1] = s
        end
    end
    local out = {}
    for _, g in ipairs(G.MINI_GROUPS) do
        local list = by[g.key]
        if list then
            table.sort(list, function(a, b)
                local al, bl = a.name:lower(), b.name:lower()
                local ab, bb = al == g.strip, bl == g.strip
                if ab ~= bb then return ab end
                return al < bl
            end)
            local shown = {}
            for i, s in ipairs(list) do
                local text = s.name
                if g.strip and s.name:lower():sub(1, #g.strip + 1) == g.strip .. '.' and #s.name > #g.strip + 1 then text = s.name:sub(#g.strip + 2) end
                shown[i] = { name = s.name, filled = s.filled, text = text }
            end
            out[#out + 1] = { key = g.key, label = g.label, sets = shown }
        end
    end
    return out
end

-- what a folded header says: the switches that are on, the dropdowns away from their first value, the set worn now
function G.mini_summary(section, st, d)
    st = st or G.mini_state()
    if section == 'switches' then
        local on = {}
        for _, name in ipairs(G.SWITCHES) do
            if st.switches[name] then on[#on + 1] = G.SWITCH_TEXT[name] .. (name == 'hold' and ST.holdSet and (' ' .. ST.holdSet) or '') end
        end
        return #on > 0 and table.concat(on, ', ') or 'all off', #on > 0
    elseif section == 'modes' then
        local away = {}
        if d and M and M.ui and M.ui.mode_list then
            for _, md in ipairs(M.ui.mode_list(d)) do
                if st.modes[md.name] then away[#away + 1] = md.name .. ' ' .. tostring(d.modes[md.name]) end
            end
        end
        return #away > 0 and table.concat(away, ', ') or 'all Normal', #away > 0
    end
    local worn = {}
    for _, s in ipairs(G.mini_sets()) do
        local l = st.sets[s.name:lower()]
        if l then worn[#worn + 1] = s.name .. (l == 'held' and ' (held)' or '') end
    end
    return #worn > 0 and table.concat(worn, ', ') or '', #worn > 0
end

-- the inside of the mini window; the caller opens and closes the window. Ed, U: the editor (its theme) and its drawing helpers.
function G.draw_mini(gg, Ed, U)
    local t = (Ed and Ed.theme) or {}
    local function S(px) return (U and U.s and U.s(px)) or px end
    local function paint(list, fn)
        if U and U.with_colors then U.with_colors(list, fn) else fn() end
    end
    local function tip(text)
        if U and U.tooltip then U.tooltip(text) elseif gg.IsItemHovered and gg.SetTooltip and gg.IsItemHovered() then gg.SetTooltip(text) end
    end
    local function same_line() if gg.SameLine then gg.SameLine() end end
    local function sep() if gg.Separator then gg.Separator() end end
    local function muted(text) paint({ { 'ImGuiCol_Text', t.muted } }, function() gg.Text(text) end) end
    -- the width of a text at the current font and scale, or nil when this ImGui cannot say
    local function textw(s)
        if not gg.CalcTextSize then return nil end
        local ok, a = pcall(gg.CalcTextSize, s)
        if not ok then return nil end
        return type(a) == 'table' and (a[1] or a.x) or tonumber(a)
    end
    -- one button: 'lit' (the active colour), 'dim' or 'off' (greyed, never pressed). True when pressed. w: a fixed width (the set grid).
    local function pill(label, id, look, w)
        local list = look == 'lit' and { { 'ImGuiCol_Button', t.tabSel }, { 'ImGuiCol_ButtonHovered', t.rowSel }, { 'ImGuiCol_Text', t.text } }
            or (look == 'off' and { { 'ImGuiCol_Button', t.idle or t.button }, { 'ImGuiCol_ButtonHovered', t.idle or t.button }, { 'ImGuiCol_ButtonActive', t.idle or t.button }, { 'ImGuiCol_Text', t.muted } }
            or { { 'ImGuiCol_Button', t.button }, { 'ImGuiCol_Text', t.muted } })
        local hit = false
        paint(list, function()
            if w then hit = gg.Button(label .. id, { w, 0 }) == true else hit = gg.Button(label .. id) == true end
        end)
        return hit and look ~= 'off'
    end
    -- a section header: "v Sets" open, "> Modes: Offense DT" folded. Lit while what it folds is away from its default.
    local function header(section, title, summary, away)
        local open = G.mini_open(section)
        local label = (open and 'v ' or '> ') .. title .. ((not open and summary ~= '') and (': ' .. summary) or '')
        local list = { { 'ImGuiCol_Button', away and t.tabSel or (t.idle or t.button) }, { 'ImGuiCol_ButtonHovered', t.rowSel }, { 'ImGuiCol_Text', away and t.text or t.muted } }
        local hit = false
        paint(list, function() hit = gg.Button(label .. '##gr-mini-fold-' .. section) == true end)
        if hit then G.set_mini_open(section, not open) open = not open end
        tip(open and ('Folds ' .. title .. ' away. The header still says what is on.') or ('Shows ' .. title .. '.'))
        return open
    end
    local st = G.mini_state()
    -- the On / Off control: the same switch as the Gear tab. Off is the tab's "Turn off and restore". Always shown, never folded.
    if G.toggle(gg, 'Gear Gambits', st.on, '##gr-mini-onoff') then
        if st.on then
            say(G.restore_text())
            G.set_enabled(false)
        else
            G.set_enabled(true)
        end
    end
    tip(st.on and 'Turn off and restore: puts back the gear you wore before, then switches Gear Gambits off (the same switch as the Gear tab).'
        or 'Turns Gear Gambits on (the same switch as the Gear tab). What you wear now is saved first, so Restore can put it back.')
    local d = M and load_current()
    if not (d and M.ui and M.ui.mode_list) then
        if not st.on then muted('Gear Gambits is OFF') else muted('Waiting for your character') end
        return
    end
    local offWhy = 'Gear Gambits is OFF: turn it on at the top first.'
    sep()
    -- the switches: on until you switch them off. Lit text while on, muted while off; greyed with the feature off.
    -- Hold's End stays on the header line while folded, so Hold can always be ended in one click.
    local swText, swAway = G.mini_summary('switches', st, d)
    local swOpen = header('switches', 'Switches', swText, st.on and swAway)
    if not swOpen and st.on and st.switches.hold then
        same_line()
        if pill('End', '##gr-mini-hold-end', 'lit') then G.toggle_switch('hold') end
        tip('Ends Hold: your gear follows your actions again.')
    end
    if swOpen then
        for _, name in ipairs(G.SWITCHES) do
            local on = st.switches[name] == true
            local label = G.SWITCH_TEXT[name] .. (name == 'hold' and ST.holdSet and (' ' .. ST.holdSet) or '')
            local pressed = false
            paint({ { 'ImGuiCol_Text', (st.on and on) and t.text or t.muted } }, function() pressed = G.toggle(gg, label, on, '##gr-mini-sw-' .. name) end)
            if pressed and st.on then G.toggle_switch(name) end
            tip(st.on and (G.SWITCH_TIP[name] .. (on and ' Click to switch it off.' or '')) or offWhy)
            if name == 'hold' and on and st.on then
                same_line()
                if pill('End', '##gr-mini-hold-end', 'lit') then G.toggle_switch('hold') end
                tip('Ends Hold: your gear follows your actions again.')
            end
        end
    end
    -- the dropdowns, one click steps each to its next value: Defense (standing and fighting) first, then Offense (your TP set), two a line.
    -- Lit away from Normal (the first value), dim at Normal.
    local mdText, mdAway = G.mini_summary('modes', st, d)
    if header('modes', 'Modes', mdText, st.on and mdAway) then
        local modes = {}
        for pass = 0, 2 do
            for _, md in ipairs(M.ui.mode_list(d)) do
                local rank = md.name == 'Defense' and 0 or (md.name == 'Offense' and 1 or 2)
                if rank == pass then modes[#modes + 1] = md end
            end
        end
        for i, md in ipairs(modes) do
            if i % 2 == 0 then same_line() end
            local value = d.modes[md.name] or md.values[1]
            local look = not st.on and 'off' or (st.modes[md.name] and 'lit' or 'dim')
            if pill(md.name .. ': ' .. tostring(value), '##gr-mini-mode-' .. md.name, look) then G.cycle_mode(md.name) end
            tip(st.on and ('Steps ' .. md.name .. ' to its next value.' .. (st.modes[md.name] and (' Back to ' .. tostring(md.values[1]) .. ' after the last one.') or '')) or offWhy)
        end
    end
    -- the sets, grouped (Idle, Engaged, Casting, Healing, Weapon skills, Abilities, Other) in a grid of two even columns:
    -- lit while worn (or held by Hold), dim otherwise. Empty sets wait behind one "Show empty (N)" line.
    local sets = G.mini_sets()
    if #sets == 0 then return end
    local stText, stAway = G.mini_summary('sets', st, d)
    if not header('sets', 'Sets', stText, st.on and stAway) then return end
    local empties = 0
    for _, s in ipairs(sets) do if not s.filled then empties = empties + 1 end end
    local showEmpty = empties > 0 and G.mini_open('empty')
    local groups = G.mini_groups(sets, showEmpty)
    local cell = nil
    for _, g in ipairs(groups) do
        for _, s in ipairs(g.sets) do
            local w = textw(s.text .. (s.filled and '' or ' (empty)'))
            if w then cell = math.max(cell or 0, w) end
        end
    end
    if cell then cell = math.max(cell + S(16), S(64)) end
    for _, g in ipairs(groups) do
        if #groups > 1 then muted(g.label) end
        for i, s in ipairs(g.sets) do
            if i % 2 == 0 then same_line() end
            local lit = st.sets[s.name:lower()]
            local look = (not st.on or not s.filled) and 'off' or (lit and 'lit' or 'dim')
            if pill(s.text .. (s.filled and '' or ' (empty)'), '##gr-mini-set-' .. s.name, look, cell) then
                if G.switch('hold') and lit == 'held' then                 -- the held set, clicked again: Hold ends
                    G.toggle_switch('hold')
                elseif G.switch('hold') then                              -- while Hold is on a set button picks the held set
                    local ok, text = G.set_switch('hold', true, s.name)
                    say(ok and text or tostring(text))
                else
                    local res, why = G.wear(s.name)
                    if not res then say(tostring(why)) else
                        ST.miniWornAt = nil                               -- the next look compares again
                        ST.miniClicked = s.name
                        say((res.reply and (res.reply .. ' ') or '') .. s.name .. ': ' .. G.MINI_WHY)
                    end
                end
            end
            local name = s.text ~= s.name and (s.name .. ': ') or ''
            if not st.on then tip(offWhy)
            elseif not s.filled then tip(s.name .. ' holds no gear yet, so it would change nothing: fill it in the Gear tab (Editor).')
            elseif lit == 'held' then tip(name .. 'Held by Hold: worn over everything. Click to end Hold.')
            elseif G.switch('hold') then tip(name .. 'Hold wears this set instead.')
            else tip(name .. (lit and 'Worn now. ' or 'Wears this set now. ') .. G.MINI_WHY) end
        end
    end
    if empties > 0 then
        local hit = false
        paint({ { 'ImGuiCol_Button', t.idle or t.button }, { 'ImGuiCol_Text', t.muted } }, function()
            hit = gg.Button((showEmpty and 'Hide empty (' or 'Show empty (') .. empties .. ')##gr-mini-empty') == true
        end)
        if hit then G.set_mini_open('empty', not showEmpty) end
        tip('Sets that hold no gear yet: they would change nothing. Fill them in the Gear tab (Editor).')
    end
    -- the last set clicked by hand: why it may be gone after your next action
    if st.on and ST.miniClicked and not G.switch('hold') then
        local lit = st.sets[ST.miniClicked:lower()]
        local text = ST.miniClicked .. (lit and ' is on. ' or ' was replaced. ') .. G.MINI_WHY
        paint({ { 'ImGuiCol_Text', t.muted } }, function()
            -- wrapped at the grid's width: the window sizes itself to its content, so a wrap at its own edge would never wrap
            local wrap = gg.PushTextWrapPos and gg.PopTextWrapPos and gg.TextWrapped
            if wrap then
                local x0 = 0
                if gg.GetCursorPosX then local ok, v = pcall(gg.GetCursorPosX) if ok and tonumber(v) then x0 = v end end
                gg.PushTextWrapPos(x0 + math.max(cell and (cell * 2 + S(8)) or 0, S(220)))
                local ok, err = pcall(gg.TextWrapped, text)
                gg.PopTextWrapPos()
                if not ok then error(err, 0) end
            else
                gg.Text(text)
            end
        end)
    end
end

-- ---------------------------------------------------------------- the default handler: the Gear Gambit List for a phase
local function snapshot_of(w)
    return { hpp = w.hpp, mpp = w.mpp, tp = w.tp, hp = w.hp, mp = w.mp, buffs = w.buffs or {}, lvl = w.lvl, job = w.job, zone = w.zone, status = w.status, sid = w.sid }
end

local H = {}

-- Vana'diel time from the real clock (the GearSwap emulation reads it the same way): { minutes of the day, day 0..7, the day's element }
local DAY_ELEMENTS = { [0] = 'Fire', 'Earth', 'Water', 'Wind', 'Ice', 'Lightning', 'Light', 'Dark' }
function G.vana()
    if ST.vanaTest then return ST.vanaTest end              -- a test sets the clock
    local t
    if deps.vana_time then
        local ok, v = pcall(deps.vana_time)
        t = ok and tonumber(v) or nil
    end
    if not t then t = (((deps.epoch and deps.epoch()) or os.time()) - 1009810800) * 25 end
    local day = math.floor(t / 86400) % 8
    return { minutes = math.floor(t / 60) % 1440, day = day, element = DAY_ELEMENTS[day] }
end

-- your main and sub hand now ({ main = item, sub = item, dual = true when the sub hand holds a weapon }); nil when nothing can be read
function H.worn_weapons(m)
    local ok, list = pcall(m.data.worn)
    if not ok or type(list) ~= 'table' then return nil end
    local out = {}
    for _, w in ipairs(list) do
        if w.slot == 0 then out.main = m.data.item(w.id) elseif w.slot == 1 then out.sub = m.data.item(w.id) end
    end
    local sk = out.sub and tonumber(out.sub.skill)
    out.dual = sk ~= nil and sk >= 1 and sk <= 12
    return out
end

-- the Accuracy dropdown and dual wield pick a closer set by its name: for "Engaged" the first that exists of Engaged.DW.High,
-- Engaged.High, Engaged.DW, Engaged. Only for fighting, weapon skills and actions (TP, WS, casts); never for standing or resting.
function H.variant(m, d, name, ph, acc, dual)
    if ph ~= 'engaged' and ph ~= 'precast' and ph ~= 'midcast' then return name end
    local tries = {}
    if acc and dual and ph == 'engaged' then tries[#tries + 1] = name .. '.DW.' .. acc end
    if acc then tries[#tries + 1] = name .. '.' .. acc end
    if dual and ph == 'engaged' then tries[#tries + 1] = name .. '.DW' end
    for _, n in ipairs(tries) do
        local s = m.sets.resolve(d, n)
        if s and next(s) ~= nil then return n end      -- an empty Engaged.High would take the place of Engaged and dress nothing
    end
    return name
end

-- a main or sub hand left empty (a weapon taken off by the game, a broken set) gets back the weapon you held last, while you
-- stand or fight. Remembered from what you wear; nothing is put on before a weapon was seen.
function H.restore_weapons(m, res, worn, ph)
    if not worn or (ph ~= 'idle' and ph ~= 'engaged') then return end
    ST.weapons = ST.weapons or {}
    for _, slot in ipairs({ 'main', 'sub' }) do
        local it = worn[slot]
        if it and it.name then
            ST.weapons[slot] = it.name
        elseif ST.weapons[slot] and res.set[slot] == nil then
            res.set[slot] = m.sets.norm_item(ST.weapons[slot])
        end
    end
end

-- the ids of the rows that fired for a phase at the last compute (tests and the debug view read it)
function G._fired(phase) return ST.fired and ST.fired[phase] or nil end

function G.compute(phase, action)
    local m = ensure()
    local d, w = load_current()
    G.compute_why = nil
    if not d then G.compute_why = 'no gear data for this character and job yet' return nil end
    -- the lines are the Wear rows of the main Gambit list of this job (there is no separate Gear Gambit List any more)
    -- (a host with no main list, like a test of the pipeline alone, still gives its lines in d.list)
    local list = deps.player_wear_rows and { lines = m.rows.lines_of(deps.player_wear_rows(ST.job) or {}) } or d.list
    -- the game: gear follows the ACTION, by the names of your sets (L.auto); no Gambit list is read. Lines of your own gear file
    -- (a GearSwap import) go on top.
    if deps.auto_gear then
        local empty = {}
        for n, s in pairs(d.sets or {}) do if type(s) == 'table' and next(s) == nil then empty[tostring(n):lower()] = true end end
        local picks = G.current_picks(d)          -- a set picked in the Live view takes the place of the one its name picks
        if phase == 'midcast' and action and action.type == 'spell' and action.name then
            local function norm(x) return tostring(x):lower():gsub('[^%w]', '') end
            local p
            for k in pairs(d.modes) do
                local n = tostring(k):match('^@spell:(.+)$')
                if n and norm(n) == norm(action.name) then p = pick_of(d, 'Spell.' .. n, d.modes.Casting or 'Normal') end
            end
            if p ~= nil then picks.CastLand = { value = '*', set = p } end      -- the spell picked by name wins over its kind
        end
        if phase == 'precast' and action and action.type == 'ws' and action.name then
            -- a weapon skill picked by name (its own line under Weapon skills) wins over Any weapon skill and a set named after it
            local p = pick_of(d, 'WSName.' .. tostring(action.name), d.modes.Accuracy or 'Normal')
            if p == nil then
                local function norm(x) return tostring(x):lower():gsub('[^%w]', '') end
                for k in pairs(d.modes) do
                    local n = tostring(k):match('^@pick[^:]*:WSName%.(.+):[^:]+$')
                    if n and norm(n) == norm(action.name) then p = pick_of(d, 'WSName.' .. n, d.modes.Accuracy or 'Normal') if p ~= nil then break end end
                end
            end
            if p ~= nil then picks.WSNamed = { value = '*', set = p } end
        end
        list = m.lists.auto(m.sets.set_names(d), empty, picks)
        for _, l in ipairs(d.list and d.list.lines or {}) do list.lines[#list.lines + 1] = l end
    end
    if not list or #(list.lines or {}) == 0 then G.compute_why = 'no lines: no set name fits this moment and no Wear row' return nil end
    -- a Wear row that names a set that does not exist never fires (the tab and the list show it as "set missing", greyed)
    local live = {}
    for _, line in ipairs(list.lines) do
        local a = line.act
        local dead = type(a) == 'table' and a.type == 'wear_set' and a.set and not m.sets.resolve(d, a.set)
        if line.mine == 'rule' and not (a and a.set and #(line.when or {}) > 0) then dead = true end      -- a rule not finished yet
        if not dead then live[#live + 1] = line end
    end
    if #live ~= #list.lines then
        local copy = {}
        for k, v in pairs(list) do copy[k] = v end
        copy.lines = live
        list = copy
    end
    if #live == 0 then G.compute_why = 'every line names a set that does not exist' return nil end
    local status = m.flow.status_word(w)
    local vana = G.vana()
    local worn = H.worn_weapons(m)
    local ctx = { s = snapshot_of(w), phase = phase, status = status, in_town = m.data.in_town(w.zone), action = action, modes = d.modes,
        switches = ST.sw, vana_min = vana and vana.minutes, day_element = vana and vana.element, dual = worn and worn.dual }
    local function ops_for(ph)
        ctx.phase = ph
        ctx.after = phase == 'aftercast'      -- the action is over: a row that waits only for the action does not dress again (gr_gear_lists.lua action_only)
        local ev = m.lists.eval(list, ctx)
        ST.fired = ST.fired or {}
        ST.fired[ph] = ev.fired
        ST.firedAt = now()
        return ev.ops
    end
    local ops
    if phase == 'aftercast' then
        ops = ops_for(status or 'idle')
        for _, o in ipairs(ops_for('aftercast')) do ops[#ops + 1] = o end
    else
        ops = ops_for(phase)
    end
    local res = { set = {}, locks = {}, unlocks = {}, chosen = {} }
    local missing = {}
    local acc = d.modes and d.modes.Accuracy
    if acc == nil or tostring(acc):lower() == 'normal' then acc = nil end
    local vph = phase == 'aftercast' and (status or 'idle') or phase
    for _, o in ipairs(ops) do
        if o.type == 'wear_set' then
            local vn = H.variant(m, d, o.set, vph, acc, ctx.dual)
            local s, why = m.sets.resolve(d, vn)
            if s then res.set = m.sets.combine(res.set, s) res.chosen[#res.chosen + 1] = tostring(vn) else missing[#missing + 1] = tostring(why) end
        elseif o.type == 'wear_item' then
            local slot = m.sets.slot_name(o.slot)
            local it = m.sets.norm_item(o.item)
            if slot and it then res.set[slot] = it end
        elseif o.type == 'lock_slot' then
            local s = m.sets.slot_name(o.slot)
            if s then res.locks[#res.locks + 1] = s end
        elseif o.type == 'unlock_slot' then
            local s = m.sets.slot_name(o.slot)
            if s then res.unlocks[#res.unlocks + 1] = s end
        end
    end
    if #missing > 0 then
        local key = table.concat(missing, ';')
        if ST.lastNote ~= key then ST.lastNote = key if deps.log then deps.log(key) end end
    end
    -- the manual switches go over everything the list picked: RR while you stand, fight or rest; Hold always, every action included
    if ST.sw.rr and (vph == 'idle' or vph == 'engaged' or vph == 'resting') then
        local s = m.sets.resolve(d, set_named(d, 'RR') or 'RR')
        if s then res.set = m.sets.combine(res.set, s) res.chosen[#res.chosen + 1] = 'RR (switch)' end
    end
    if ST.sw.hold and ST.holdSet then
        local s = m.sets.resolve(d, ST.holdSet)
        if s then res.set = m.sets.combine(res.set, s) res.chosen[#res.chosen + 1] = tostring(ST.holdSet) .. ' (Hold)' end
    end
    if #missing > 0 then res.chosen[#res.chosen + 1] = 'missing: ' .. table.concat(missing, ';') end
    H.restore_weapons(m, res, worn, vph)
    return res
end

-- ---------------------------------------------------------------- the Gear tab (Player section)
local function colors(Ed)
    return (Ed and Ed.theme) or {}
end

function G.restore_buttons(g, U)
    G._restoreDrawn = true
    if g.Button('Restore my gear##gr-gear-restore') then say(G.restore_text()) end
    U.tooltip('Puts back what you wore before Gear Gambits first dressed you.')
    U.same_if_fits(U.text_w('Turn off and restore') + U.s(24))
    if g.Button('Turn off and restore##gr-gear-off') then say(G.restore_text()) G.set_enabled(false) end
    U.tooltip('Restores your gear, then switches Gear Gambits off.')
end

-- g = imgui; Ed, U = the editor and its drawing helpers. Returns true when it drew the ON panel.
function G.draw_player(g, Ed, U)
    local t = colors(Ed)
    if not G.enabled() or not M then
        if G.feature_soon() == nil then
            -- Gear Gambits is ready (tested in game): its own switch, no trip to Options
            U.colored(t.gold, 'Gear Gambits is OFF')
            if g.Button('Turn on Gear Gambits##gr-gear-turn-on') then G.set_enabled(true) end
            U.tooltip('Your gear as Wear rows: idle, engaged, resting, weapon skills, spells, abilities. What you wear now is saved first, so Restore can put it back.')
            return false
        end
        U.colored(t.gold, 'Gear Gambits: coming soon (enable in Options > Experimental)')
        U.tooltip('Your gear as Wear rows, with precast, midcast and aftercast sets. Off until it is tested in game; testers switch it on in Options > Experimental.')
        return false
    end
    local m = M
    -- Live / Editor first, right under the Gambits / Gear tabs: they change the page, the rest acts inside it
    local ui0 = G.ui(Ed, U)
    if ui0 and ui0.draw_page_tabs then
        local okT, errT = pcall(ui0.draw_page_tabs, g, Ed, U)
        if not okT then U.wrapped(t.gold, 'The Gear page tabs stopped: ' .. tostring(errT):match('^[^\n]*')) end
    end
    local ui = G.ui(Ed, U)
    if ui then
        G._restoreDrawn = false
        local okTab, errTab = pcall(ui.draw_tab, g, Ed, U)
        -- the page draws Restore under its gear boxes; a page that could not (no character yet, an error) still gets them
        if not G._restoreDrawn then G.restore_buttons(g, U) end
        if okTab then return true end
        U.wrapped(t.gold, 'The Gear tab stopped: ' .. tostring(errTab):match('^[^\n]*'))
    else
        G.restore_buttons(g, U)
    end
    local d = load_current()
    if not d then
        U.wrapped(t.muted, 'Gear Gambits: waiting for your character.')
        return true
    end
    U.colored(t.gold, 'Gear Gambits: ' .. ST.job .. ' (' .. tostring(ST.char) .. ')')
    g.SameLine(0, U.s(10))
    U.colored(G.owner(ST.char, ST.job) == 'lua' and t.gold or t.ok, G.owner(ST.char, ST.job) == 'lua' and '[owner: GearSwap Lua]' or '[owner: Gambits]')
    local c = m.flow.counts()
    U.colored(t.muted, string.format('Pipeline: %s. Held %d, released %d, passed %d, aftercast %d.', m.flow.state(), c.held, c.released, c.passed, c.aftercast))
    g.Separator()
    if EMU and EMU.draw then
        pcall(EMU.draw, g, Ed, U, t)
        g.Separator()
    elseif g.Button('GearSwap Lua (full emulation)...##gr-gs-open') then
        pcall(G.emu)
    end
    -- the list
    local list = d.list
    U.colored(t.secondary, 'Gear Gambit List' .. (list and (' (' .. (m.lists.TIER_WORD[list.tier] or '?') .. ')') or ': none yet'))
    for _, tier in ipairs(m.lists.TIERS) do
        if g.Button(m.lists.TIER_WORD[tier] .. '##gr-gear-tier-' .. tier) then G.use_template(tier) end
        g.SameLine(0, U.s(6))
    end
    g.NewLine()
    U.tooltip('Replace the list with the Starter / Standard / Full template of your job. The sets it names are the ones you fill in below.')
    if list then
        for i, line in ipairs(list.lines) do
            local box = { line.on ~= false }
            if g.Checkbox('##gr-gear-on-' .. i, box) then line.on = box[1] G.save() end
            g.SameLine(0, U.s(6))
            U.colored(line.on ~= false and t.text or t.muted, m.lists.line_text(line))
        end
        local missing = {}
        for _, n in ipairs(m.lists.set_refs(list)) do
            if not m.sets.resolve(d, n) then missing[#missing + 1] = n end
        end
        if #missing > 0 then U.wrapped(t.muted, 'Sets still to make: ' .. table.concat(missing, ', ')) end
    end
    g.Separator()
    -- the sets
    U.colored(t.secondary, 'Sets: ' .. #m.sets.set_names(d))
    for _, n in ipairs(m.sets.set_names(d)) do
        U.colored(t.text, n .. '  (' .. m.sets.slot_count(d.sets[n]) .. ' slots)')
        g.SameLine(0, U.s(8))
        if g.Button('Wear##gr-gear-wear-' .. n) then G.wear(n) end
        g.SameLine(0, U.s(4))
        if g.Button('Capture##gr-gear-cap-' .. n) then G.capture(n) end
        U.tooltip('Capture: store what you wear now under this name.')
    end
    ST.ui.name = ST.ui.name or { 'Idle' }
    if g.InputText then pcall(g.InputText, '##gr-gear-newname', ST.ui.name, 32) end
    g.SameLine(0, U.s(6))
    if g.Button('Capture worn gear##gr-gear-capture') then G.capture(ST.ui.name[1] or 'Idle') end
    U.tooltip('Stores the gear you wear now as a set with this name.')
    g.Separator()
    local locked = m.equip.locked_list()
    U.colored(t.muted, 'Locked slots: ' .. (#locked == 0 and 'none' or table.concat(locked, ' ')))
    for i, e in ipairs(m.equip.log()) do
        if i > 8 then break end
        U.colored(e.kind == 'skip' and t.muted or t.text, e.text)
    end
    return true
end

-- ---------------------------------------------------------------- /gambit gear ...
function G.command(words)
    words = unquote(words)
    local sub = tostring(words[1] or 'status'):lower()
    if sub == 'on' or sub == 'off' then
        if sub == 'off' and tostring(words[2] or ''):lower() == 'restore' then say(G.restore_text()) end
        G.set_enabled(sub == 'on')
        return
    end
    if not G.enabled() or not M then
        say('Gear Gambits is OFF (coming soon). Turn it on in Options > Experimental, or /gambit gear on.')
        return
    end
    if sub == 'lua' or sub == 'gs' then
        local rest = {}
        for i = 2, #words do rest[#rest + 1] = words[i] end
        G.gs_command(rest)
        return
    end
    local m = M
    if sub == 'status' then
        local d = load_current()
        say(string.format('Gear Gambits: ON. %s %s, %d sets, list %s, owner %s, pipeline %s.', tostring(ST.char), tostring(ST.job),
            d and #m.sets.set_names(d) or 0, d and d.list and m.lists.TIER_WORD[d.list.tier] or 'none', G.owner(ST.char, ST.job), m.flow.state()))
    elseif sub == 'restore' then
        say(G.restore_text())
    elseif sub == 'template' then
        local ok, why = G.use_template(words[2] or 'starter')
        say(ok and ('Gear Gambit List: ' .. tostring(words[2] or 'starter') .. ' template loaded.') or tostring(why))
    elseif sub == 'capture' then
        local name = rest_name(words, 2) or 'Idle'
        local ok, why = G.capture(name)
        say(ok and ('Captured your gear as ' .. name .. '.') or tostring(why))
    elseif sub == 'wear' then
        -- a set name with a space ("JA.Shield Bash", "WS.Savage Blade") is every word after wear, not the first only
        local name = rest_name(words, 2) or ''
        local res, why = G.wear(name)
        say(res and (string.format('Wearing %s: %d change(s), %d skipped.', name, res.moves, #res.skipped) .. (res.reply and (' ' .. res.reply) or '')) or tostring(why))
    elseif sub == 'lock' then
        say('Locked ' .. tostring(G.disable(words[2] or '') or 0) .. ' slot(s).')
    elseif sub == 'unlock' then
        say('Unlocked ' .. tostring(G.enable(words[2] or '') or 0) .. ' slot(s).')
    elseif sub == 'mode' then
        if words[2] and words[3] then G.set_mode(words[2], words[3]) say('Mode ' .. words[2] .. ' = ' .. words[3]) else say('use /gambit gear mode <name> <value>') end
    elseif sub == 'cycle' then
        local back = G.cycle_direction(words[3])
        if back == nil then say('Use /gambit gear cycle <mode> [back].') return end
        local v, n = G.cycle_mode(words[2], back)
        say(v and ('Mode ' .. n .. ' = ' .. v) or (tostring(n) .. '. Use /gambit gear cycle <mode> [back].'))
    elseif sub == 'owner' then
        local char, job = current_identity()
        if not char or not job then say('Waiting for your character and job.') return end
        if words[2] == 'lua' and G.owner_soon() then say('Gear owner: Full Lua only is ' .. G.owner_soon() .. ' (it stays Gambits).')
        elseif words[2] == 'lua' or words[2] == 'gambits' then G.set_owner(char, words[2], job) end
        say('Gear owner for ' .. char .. ' ' .. job .. ': ' .. G.owner(char, job))
    elseif sub == 'rename' then
        local ok, res = G.rename_set(words[2], words[3])
        say(ok and string.format('Renamed %s to %s; %d Wear row%s follow it.', tostring(words[2]), tostring(words[3]), res, res == 1 and '' or 's')
            or ('Could not rename: ' .. tostring(res) .. '. Use /gambit gear rename <old name> <new name>, one word each.'))
    elseif sub == 'sets' then
        local ok = G.open_sets(words[2])
        say(ok and 'The Gear tab is open on its Editor.' or 'The Gear Editor needs your character in game.')
    elseif sub == 'menu' then
        G.set_mini(not G.mini())
        say(G.mini() and 'Gear mini menu on.' or 'Gear mini menu off.')
    elseif sub == 'log' then
        for i, e in ipairs(m.equip.log()) do if i <= 6 then say(e.text) end end
    elseif sub == 'import' or sub == 'scan' or sub == 'folder' or sub == 'export' then
        local mod, why = G.io()
        if mod then
            load_current()
            local rest = {}
            for i, w in ipairs(words) do rest[i] = w end
            mod.command(rest)
        else say(tostring(why)) end
    else
        say('use /gambit gear on|off [restore]|restore|status|sets [name]|rename <old> <new>|template <starter|standard|full>|capture <name>|menu|wear <set>|lock <slot>|unlock <slot>|mode <n> <v>|cycle <n> [back]|owner <gambits|lua>|log|import [JOB]|scan|folder|lua <gs words>|export <gearswap|luashitacast|plain|json|csv>')
    end
end

return G
