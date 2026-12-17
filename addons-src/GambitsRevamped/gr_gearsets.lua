--[[
gr_gearsets.lua: the Gear Sets tab (GearSwap, release 1 step 6). OFF by default. Most of it is SCAFFOLDING and says so on screen.

What it does in 1.0:
  * Mate gear is ON (default, not switchable in 1.0): every mate, Squads-run or Gambits-owned, idle or active, wears her saved
    Squads gear with its stats from the call (the Squads loader at SpawnSquadMate; measured in the real engine, see
    docs/GEARSWAP_DESIGN.md). Each mate's tab shows "Gear: N slots, source: Squads loader" from the engine's [gown-status] gear=.
  * the master switch "GearSwap" (settings.gearswap, default false) governs gear SETS (swaps). In 1.0 it only records the choice:
    no set is applied, nothing is sent, ON or OFF.
  * Gear Gambits (your own gear) is drawn by gr_gear.lua. While it is not ready (or not loaded) your Gear section shows "coming soon", the set
    slots layout and the read-only check below.
  * your character: a READ-ONLY check of what you wear now against your CURRENT job (job, level, slot and race from the game's
    item data). It lists warnings. It never equips: there is no equip command anywhere in this file.
  * a squad mate: the mate gear sets of its job, read from config/addons/GambitsRevamped/gearsets_mates.lua through the data model
    core/server/gown_gearsets.lua (stats only, owned gear only, never appearance). Shown read-only; never applied in 1.0.

HARD LIMITS: no /equip, /lockstyle, /gs or any other command; no packet; no file write; never moves, faces, targets or engages.
See docs/GEARSWAP_DESIGN.md.
]]

local GS = { VERSION = 1 }

local Ed, U, D = nil, nil, {}
local ST = { check = nil, model = nil, problems = {}, found = false, loadedAt = nil }

local JOBS = { 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG', 'SAM', 'NIN', 'DRG', 'SMN', 'BLU', 'COR', 'PUP',
    'DNC', 'SCH', 'GEO', 'RUN' }
local JOB_ID = {}
for i, j in ipairs(JOBS) do JOB_ID[j] = i end
GS.JOBS, GS.JOB_ID = JOBS, JOB_ID

local SLOT_NAMES = { 'Main', 'Sub', 'Range', 'Ammo', 'Head', 'Body', 'Hands', 'Legs', 'Feet', 'Neck', 'Waist', 'Ear1', 'Ear2', 'Ring1',
    'Ring2', 'Back' }
GS.SLOT_NAMES = SLOT_NAMES

-- bit n of a mask (no bit library needed)
local function has_bit(mask, n)
    mask = tonumber(mask) or 0
    return math.floor(mask / 2 ^ n) % 2 == 1
end
GS.has_bit = has_bit

-- ---------------------------------------------------------------- the check (pure: tests call it with fakes)
-- worn:   list of { slot = 0..15, id = item id }   (empty slots are left out)
-- who:    { job = job id (WAR = 1), lvl = main level, race = race id or nil }
-- lookup: function(id) -> { name, jobs = mask, level, slots = mask, races = mask } or nil
-- Masks are the game's item data (bit n = job id n, bit n = slot id n, bit n = race id n). Returns { warnings = {...}, ok = n }.
function GS.check(worn, who, lookup)
    local out = { warnings = {}, ok = 0 }
    local function warn(slot, name, text) out.warnings[#out.warnings + 1] = { slot = slot, name = name, text = text } end
    who = type(who) == 'table' and who or {}
    for _, w in ipairs(type(worn) == 'table' and worn or {}) do
        local slotName = SLOT_NAMES[(w.slot or -1) + 1] or ('slot ' .. tostring(w.slot))
        local okL, r = pcall(lookup, w.id)
        r = okL and type(r) == 'table' and r or nil
        if not r then
            warn(slotName, 'item ' .. tostring(w.id), 'not in the item data: cannot check it')
        else
            local name, before = tostring(r.name or ('item ' .. tostring(w.id))), #out.warnings
            local jobCode = JOBS[who.job or 0]
            if who.job and r.jobs and not has_bit(r.jobs, who.job) then
                warn(slotName, name, (jobCode or 'this job') .. ' cannot wear it')
            end
            if who.lvl and r.level and r.level > who.lvl then
                warn(slotName, name, 'needs level ' .. r.level .. ', you are ' .. (jobCode or '') .. ' ' .. who.lvl)
            end
            if r.slots and r.slots ~= 0 and not has_bit(r.slots, w.slot) then
                warn(slotName, name, 'does not go in the ' .. slotName .. ' slot')
            end
            if who.race and who.race >= 1 and who.race <= 8 and r.races and r.races ~= 0 and not has_bit(r.races, who.race) then
                warn(slotName, name, 'your race cannot wear it')
            end
            if #out.warnings == before then out.ok = out.ok + 1 end
        end
    end
    return out
end

-- ---------------------------------------------------------------- game reads (Ashita v4 memory, read only)
local function item_info(id)
    local ok, r = pcall(function() return AshitaCore:GetResourceManager():GetItemById(id) end)
    if not ok or r == nil then return nil end
    local name
    pcall(function() name = r.Name and (r.Name[1] or r.Name[0]) end)
    return { name = name, jobs = r.Jobs, level = r.Level, slots = r.Slots, races = r.Races }
end
GS.item_info = item_info

-- what you wear now: worn list and who, or nil + why
function GS.read_player()
    local worn, who = {}, {}
    local ok, err = pcall(function()
        local m = AshitaCore:GetMemoryManager()
        local inv, pl = m:GetInventory(), m:GetPlayer()
        who.job, who.lvl = pl:GetMainJob(), pl:GetMainJobLevel()
        pcall(function()
            local party, ent = m:GetParty(), m:GetEntity()
            who.race = ent:GetRace(party:GetMemberTargetIndex(0))
        end)
        for slot = 0, 15 do
            local e = inv:GetEquippedItem(slot)
            local index = e and tonumber(e.Index) or 0
            local cont, idx = math.floor(index / 256) % 256, index % 256
            if idx ~= 0 then
                local it = inv:GetContainerItem(cont, idx)
                local id = it and tonumber(it.Id) or 0
                if id > 0 and id ~= 65535 then worn[#worn + 1] = { slot = slot, id = id } end
            end
        end
    end)
    if not ok then return nil, nil, 'your equipment cannot be read (' .. tostring(err):sub(1, 60) .. ')' end
    if not who.job or who.job < 1 then return nil, nil, 'no job read yet' end
    return worn, who
end

-- ---------------------------------------------------------------- the mate gear set file (data model in core/server/gown_gearsets.lua)
local function model_lib()
    if GS.Model then return GS.Model end
    local ok, mod = pcall(require, 'gown_gearsets')
    if not (ok and type(mod) == 'table') then
        local dir = tostring(D.addon_path or '')
        for _, p in ipairs({ dir .. 'gown_gearsets.lua', dir .. '../../server/gown_gearsets.lua' }) do
            local ok2, m2 = pcall(dofile, p)
            if ok2 and type(m2) == 'table' then mod, ok = m2, true break end
        end
    end
    GS.Model = ok and type(mod) == 'table' and mod or nil
    return GS.Model
end

local function read_file(path)
    local f = io.open(path, 'rb')
    if not f then return nil end
    local t = f:read('*a')
    f:close()
    return t
end

function GS.mates_path()
    local root = D.root and D.root()
    return root and (root .. 'gearsets_mates.lua') or nil
end

function GS.reload()
    local Mo, path = model_lib(), GS.mates_path()
    ST.loadedAt = D.now and D.now() or os.time()
    if not Mo then ST.model, ST.problems, ST.found = nil, { 'the gear set data model (gown_gearsets.lua) is not found' }, false return end
    if not path then ST.model, ST.problems, ST.found = Mo.validate({}), { 'no config folder yet' }, false return end
    ST.model, ST.problems, ST.found = Mo.load(D.read or read_file, path)
end

-- ---------------------------------------------------------------- settings: the master switch (default OFF)
function GS.enabled()
    return D.get_enabled and D.get_enabled() == true or false
end

function GS.init(deps) D = deps or {} end
function GS.attach(editor) Ed, U = editor, editor and editor.ui end

-- ---------------------------------------------------------------- the panel
local function t() return (Ed and Ed.theme) or {} end
local BAD = { 0.95, 0.45, 0.40, 1 }

local function scaffold(text)
    U.colored(t().muted, '[Scaffolding] ' .. text)
end

-- the set slots layout (the 16 slots of the gear set data model, core/server/gown_gearsets.lua), empty: the home of Gear Gambits
local function slots_layout(g)
    local Mo = model_lib()
    local names = {}
    for _, n in ipairs((Mo and Mo.SLOTS) or SLOT_NAMES) do names[#names + 1] = n:lower() end
    U.colored(t().muted, 'Set slots (empty until Gear Gambits arrives):')
    for i, n in ipairs(names) do
        if (i - 1) % 4 ~= 0 then g.SameLine(0, U.s(10)) end
        U.colored(t().muted, string.format('%-6s --', n))
    end
end

local function player_part(g)
    -- Gear Gambits (gr_gear.lua): the experimental feature. Flag ON: its panel. Flag OFF: one line that says where to turn it on.
    local Gear = D.gear and D.gear()
    if Gear then
        local on = Gear.draw_player(g, Ed, U)
        g.Separator()
        if on then
            U.colored(t().secondary, 'Your gear: read-only check for your current job')
            U.same_if_fits(U.text_w('Check my gear') + U.s(24))
            if g.Button('Check my gear##gr-gs-check') then
                local worn, who, why = GS.read_player()
                ST.check = worn and GS.check(worn, who, item_info) or { why = why }
                if worn then ST.check.who, ST.check.n = who, #worn end
            end
            local c = ST.check
            if c and c.why then U.wrapped(t().muted, c.why)
            elseif c then
                for _, w in ipairs(c.warnings) do U.wrapped(BAD, string.format('  %s  %s: %s', w.slot, w.name, w.text)) end
            end
            return
        end
    end
    -- ready and OFF: gr_gear.lua has drawn its own Turn on button, so nothing here says "coming soon"
    if not (Gear and Gear.feature_soon and Gear.feature_soon() == nil) then
        U.colored(t().gold, 'Gear Gambits: coming soon')
        U.tooltip('Your own gear as Wear rows, from this menu. Nothing here equips anything while it is off.')
        slots_layout(g)
        g.Separator()
    end
    U.colored(t().secondary, 'Your gear: read-only check for your current job')
    if g.Button('Check my gear##gr-gs-check') then
        local worn, who, why = GS.read_player()
        if not worn then
            ST.check = { why = why }
        else
            ST.check = GS.check(worn, who, item_info)
            ST.check.who, ST.check.n = who, #worn
        end
    end
    U.tooltip('Reads what you wear now and the item data. It never equips or changes anything.')
    local c = ST.check
    if c then
        if c.why then
            U.wrapped(t().muted, c.why)
        else
            local jc = JOBS[c.who.job or 0] or '?'
            U.wrapped(#c.warnings == 0 and t().ok or t().gold,
                string.format('%s %d: %d item(s) worn, %d fit, %d warning(s).', jc, c.who.lvl or 0, c.n, c.ok, #c.warnings))
            for _, w in ipairs(c.warnings) do U.wrapped(BAD, string.format('  %s  %s: %s', w.slot, w.name, w.text)) end
        end
    end
end

-- the live gear line of one mate, from the engine's [gown-status] gear= / gear_src= (display only). Pure: tests call it.
-- st = the bridge state of the slot (or nil). Returns the text and whether the count is known.
GS.SOURCE_TEXT = { squads = 'Squads loader', set = 'Gear set' }
function GS.mate_gear_text(st)
    local n = type(st) == 'table' and tonumber(st.gear) or nil
    if n == nil then return 'Gear: waiting for the engine', false end
    local src = GS.SOURCE_TEXT[type(st) == 'table' and st.gear_src or ''] or 'unknown'
    return string.format('Gear: %d slot%s, source: %s', n, n == 1 and '' or 's', src), true
end

-- Mate gear is ON (default, always in release 1): every mate, Squads-run or Gambits-owned, idle or active, is dressed with her
-- saved Squads gear at each call, stats included. The GearSwap switch does not turn that off (it governs gear SETS only).
local function mate_gear_status(g, mate)
    local B = (D.bridge and D.bridge()) or (Ed and Ed.gown and Ed.gown.bridge and Ed.gown.bridge())
    local st = B and B.state and B.state(mate.slot)
    local text, known = GS.mate_gear_text(st)
    U.colored(known and t().ok or t().muted, text)
    U.tooltip('Mate gear is ON: at every call the Squads loader puts her saved gear on her with its stats (weapon damage, delay, '
        .. 'ATT, ACC, DEF, HP...), whether Squads or Gambits runs her. Counted from the engine; armour above her level does not count under a Level Sync.')
    g.Separator()
end

local function mate_part(g, mate)
    local job = tostring(mate.job or ''):upper()
    mate_gear_status(g, mate)
    U.colored(t().secondary, 'Mate gear sets: ' .. (job ~= '' and job or '?') .. ' (stats only, owned gear only, never appearance)')
    if ST.model == nil then GS.reload() end
    if g.Button('Reload##gr-gs-reload') then
        GS.reload()
        ST.reloadSaid = ST.found and 'Reloaded the mate gear sets file.' or 'Looked again: there is no mate gear sets file yet.'   -- drawn below, in the frame of the press
    end
    U.tooltip('Reads config/addons/GambitsRevamped/gearsets_mates.lua (data only). Nothing is applied.')
    if ST.reloadSaid then U.colored(t().muted, ST.reloadSaid) end
    for _, p in ipairs(ST.problems or {}) do U.wrapped(t().gold, 'File: ' .. tostring(p)) end
    if not ST.found then
        U.wrapped(t().muted, 'No mate gear set file yet. Put gearsets_mates.lua in the Gambits config folder, then press Reload.')
        return
    end
    local Mo = model_lib()
    local sets = Mo and Mo.sets_of(ST.model, job) or {}
    if #sets == 0 then U.wrapped(t().muted, 'No gear sets for ' .. job .. ' in the file. Add one, then press Reload.') return end
    local who = { job = JOB_ID[job], lvl = tonumber(mate.lvl or mate.level) }
    for _, set in ipairs(sets) do
        U.colored(t().text, string.format('[%s] %s   %s, %d item(s)', set.abbr, set.name, set.phase, set.count))
        local worn = {}
        for slot, id in pairs(set.slots) do worn[#worn + 1] = { slot = Mo.SLOT_ID[slot], id = id } end
        table.sort(worn, function(a, b) return a.slot < b.slot end)
        local c = GS.check(worn, who, item_info)
        for _, w in ipairs(c.warnings) do U.wrapped(BAD, string.format('  %s  %s: %s', w.slot, w.name, w.text)) end
    end
    scaffold('Owned gear is checked by the server when sets are applied; sets are not applied in this release.')
end

-- mate = the selected entry (slot 0 = your character). Returns true when drawn.
function GS.draw(mate)
    if not U then return false end
    local g = U.imgui()
    mate = type(mate) == 'table' and mate or { slot = 0 }
    U.colored(t().gold, 'Gear Gambits')
    g.SameLine(0, U.s(10))
    local Gear = D.gear and D.gear()
    local mine = (Gear and Gear.enabled and Gear.enabled()) and '[Player: ON]' or '[Player: OFF]'
    U.colored(t().muted, (mate.slot or 0) == 0 and mine or '[Mate gear: ON]')
    U.colored(t().secondary, 'Now: ' .. tostring(mate.job or '?'))
    g.Separator()
    if (mate.slot or 0) == 0 then
        player_part(g)
    elseif GS.mategear and GS.mategear.available and GS.mategear.available() then
        -- a Squads mate: the shared gear view (the numbers, the pieces and the equipping come from the Squads server)
        mate_gear_status(g, mate)
        local okM, drawn = pcall(GS.mategear.draw, mate)
        if not (okM and drawn) then mate_part(g, mate) end
    else
        mate_part(g, mate)
    end
    return true
end

return GS
