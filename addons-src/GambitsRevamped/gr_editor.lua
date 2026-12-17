--[[
GambitsRevamped Squad editor: an in-game editor for your squad mates' Rule Sets (Gambits v2, milestone 2).

Everything you change here stays in this window until you press Save: editing, ordering and switching rules never talks
to the server. The server (!gsq, gambits_squad.lua) is asked only to Load, Save, Check and Delete; choosing a Rule Set
for a mate uses the squad command you could type yourself (!squad ruleset <slot> <num>). (!squad reapply is never sent.)
The server checks every set (it decides what a mate may use) and writes squad_rulesets_data.lua; nothing is stored by the
game client except an unsaved draft (config/addons/GambitsRevamped/squad_draft.lua).

Nothing is reported as done because a line was queued:
  Save / Delete  only on the server's ok; when the outcome is unknown (no answer, zoning, a lost save), the editor reads
                 the set list back before it says anything, and never writes again on its own
  Assign         confirmed by reading the mate's chosen set back from the server
  Apply          confirmed by reading back that the mates left and came back; otherwise "not confirmed"
Transport: gr_gsq.lua (one line at a time, >= 1 s apart, refused lines detected and sent again).
Saves: up to 32 rules of any valid length (server version 2 streams a save in up to 48 chunks; version 1 servers take
what fits in 16 lines).
]]
-- build: fix1 2026-11-20 (redundancy audit fixes; see CHANGES.md)

local M = {}
M.VERSION      = '2.0.0'
M.MAX_LINE     = 120     -- bytes, the whole /say line
M.MAX_RULES    = 32      -- the server's limit (hello) - the only limit players see
M.MAX_PARTS    = 16      -- version 1 servers (w)
M.MAX_CHUNKS   = 64      -- version 3 servers (x): 32 of the most complex valid rules need about 49
M.MAX_STREAM   = 6144    -- bytes of one save (the server's limit)
M.ROWS_SHOWN   = 14
M.NAME_MAX     = 24
M.APPLY_RECALL = 4.0     -- squad.lua: RECALL_WAIT_MS 4000, then CALL_GAP_MS 1500 per further mate
M.APPLY_GAP    = 1.5

local api = {}          -- given by GambitsRevamped.lua: now, input_open, queue_command, log, root, writefile, imgui, s ...
local T                 -- gr_gsq.lua
local S = {
    nonce = 0, server = nil, pings = {}, mates = {}, sets = {}, cat = nil, catJob = nil,
    mateSlot = nil, draft = nil, message = nil, messageOk = true, messageWarn = false, progress = nil, checks = {},
    confirmDelete = nil, apply = nil, quickCheck = nil, quickCheckDetails = false,
}
M._S = S

function M.init(a)
    api = a or {}
    T = api.transport or T
    if T == nil then
        local ok, mod = pcall(require, 'gr_gsq')
        T = ok and mod or nil
    end

    assert(T, 'gr_gsq.lua is missing')
    -- the Trust-summoning spells (trust_spells.lua, generated): never offered as a Specific Spell
    M.TRUSTS = api.trust_spells
    if type(M.TRUSTS) ~= 'table' then
        local okT, mod = pcall(require, 'gr_trust_spells')
        M.TRUSTS = okT and type(mod) == 'table' and mod or {}
    end

    T.init({ now = api.now, queue_command = api.queue_command, input_open = api.input_open, log = api.log,
             config = api.transport_config })
    M.T = T
    M.gown = api.gown
    if M.gown then M.gown.named_root = api.root end -- gr_gown.lua (Phase 2, the Gambits engine); nil = the engine panel says so
    M.load_draft()
    pcall(M.load_theme_files)
end

local text_w   -- defined further down; the earlier card code calls it
local okShelf, MateShelf = pcall(require, 'gr_mate_shelf')
if not okShelf then MateShelf = nil end

local function now()
    return api.now and api.now() or os.clock()
end

-- ok: true (green), false (red, also logged), 'warn' (gold: not confirmed / wait)
-- the name of a Rule Set from its number: players see names, never ids
local function set_name_of(num)
    for _, set in ipairs(S.sets or {}) do
        if set.num == num then return tostring(set.name) end
    end
    return nil
end

local K = nil   -- squad_sheets.lua, loaded further down
local Vm, Hist, Cmd   -- gr_menu.lua (vocabulary menus, sentence, row checks), gr_history.lua (undo / redo), gr_rulecmd.lua (!gown rule lines)
for _, spec in ipairs({ { 'gr_menu', function(m) Vm = m end }, { 'gr_history', function(m) Hist = m end }, { 'gr_rulecmd', function(m) Cmd = m end } }) do
    local ok, mod = pcall(require, spec[1])
    if ok and type(mod) == 'table' then spec[2](mod) end
end
M.Menu, M.History, M.Cmd = Vm, Hist, Cmd
-- Which gambit set is active for you (slot 0): you have no squad slot, so it is read from your job sheet: the level whose rules are exactly the ones switched on.
local PC_LAYER_TIER = { critical_job_mechanics = 1, weapon_skill = 1, emergency_survival = 1, emergency_healing = 1,
    buff_maintenance = 2, status_removal = 2, raise = 2, job_specific_actions = 2, debuffs = 3, offensive_magic = 3 }
-- the level you pressed is remembered (config/addons/GambitsRevamped/active_level.txt, one "JOB=level" per line), because on a job sheet whose rules
-- all sit in the lowest layer (PLD today) Beginner, Intermediate and Advanced switch on the very same rules
local function pc_tier_path()
    local ok, p = pcall(function() return AshitaCore:GetInstallPath() end)
    if not ok or type(p) ~= 'string' then return nil end
    if not p:match('[/\\]$') then p = p .. '/' end
    return p .. 'config/addons/GambitsRevamped/active_level.txt'
end

local PC_PRESET_IDS   -- (filled in further down) the rule ids each You preset holds: the same ids the job sheet rules carry
local function pc_norm(x) return (tostring(x or ''):lower():gsub('[^%w]', '')) end
-- is this sheet rule (by its Id) one of the rules of that preset? A preset lists a sheet rule under its own id, or as id-1, id-2 ... (one per spell)
local function pc_in_preset(ids, id)
    if type(ids) ~= 'table' or id == '' then return false end
    for _, pid in ipairs(ids) do
        if pid == id then return true end
        if #pid > #id and pid:sub(1, #id + 1) == id .. '-' and pid:sub(#id + 2):match('^%d+$') then return true end
    end

    return false
end

-- does the You preset of this job and level want this sheet rule switched on? Returns nil for "leave it as it is".
--   the Attack rule: always on.   a rule the preset of this level lists: on.   a rule only a higher level lists: off.
--   a rule no level lists (weapon skills, pet commands, cures, songs past the preset's size): by its Layer, the same levels the presets use.
--   a rule of a Layer the levels do not know (your own additions): nil, it stays as you set it.
-- Used by Activate and by the check of which set is active, so the two always agree.
local function pc_wanted(job, tier, t, r)
    local ty = tostring(r.Type or ''):lower()
    if ty == 'attack' then return true end
    local layerTier = PC_LAYER_TIER[r.Layer or '']
    local byTier
    if layerTier then byTier = layerTier <= t end
    local sets = PC_PRESET_IDS and PC_PRESET_IDS[job]
    local id = tostring(r.Id or '')
    if sets then
        if pc_in_preset(sets[tier], id) then return true end
        for _, ids in pairs(sets) do
            if pc_in_preset(ids, id) then return false end
        end
    end

    -- a rule the You preset does not list (and that is not a weapon skill): OFF, so the sheet matches the preset exactly.
    -- Only a preset that fills the 32 rules of a set (BRD, COR, RDM...) leaves its unlisted rules to their Layer.
    local isWs = ty == 'ws' or ty == 'ws_auto' or tostring(r.Layer or '') == 'weapon_skill'
    if sets and not isWs and byTier ~= nil then
        local adv = sets.advanced or {}
        local count = 0
        for _ in pairs(adv) do count = count + 1 end
        if count < 30 then return false end
    end

    return byTier
end

local function pc_tier_get(job)
    local path = pc_tier_path()
    local f = path and io.open(path, 'rb')
    if not f then return nil end
    local text = f:read('*a') or ''
    f:close()
    return text:match(job .. '=(%a+)')
end

local function pc_tier_set(job, tier)
    local path = pc_tier_path()
    if not path then return end
    local keep = {}
    local f = io.open(path, 'rb')
    if f then
        for line in (f:read('*a') or ''):gmatch('[^\r\n]+') do
            local j = line:match('^(%u+)=')
            if j and j ~= job then keep[#keep + 1] = line end
        end

        f:close()
    end

    keep[#keep + 1] = job .. '=' .. tier
    local w = io.open(path, 'wb')
    if w then
        w:write(table.concat(keep, '\r\n') .. '\r\n')
        w:close()
    end
end

local function chosen_of(m)
    if not m then return 0 end
    if m.slot ~= 0 then return m.chosen or 0 end
    local job = tostring(m.job or ''):upper()
    -- after the addon restarts nothing has read the job sheets yet: read them once here, so the level you activated shows right away
    if not (S.sheet and S.sheet.loaded) and not S.sheetAutoTried then
        S.sheetAutoTried = true
        pcall(M.sheet_load)
    end
    local sh = S.sheet
    local sheet = sh and sh.loaded and sh.jobs and sh.jobs[job]
    if not (sheet and K and K.rules) then return 0 end
    local rules = K.rules(sheet)
    if sheet.Enabled == false or #rules == 0 then return 0 end
    local names = { 'beginner', 'intermediate', 'advanced' }
    local order = {}
    local saved = pc_tier_get(job)
    -- the level you pressed Activate on stays marked until you press another (switching one gambit on or off does not unmark it)
    if saved then
        for _, set in ipairs(S.sets or {}) do
            if tostring(set.id) == 'pc.' .. saved .. '.' .. job:lower() then return set.num end
        end
    end

    for t, name in ipairs(names) do if name == saved then order[#order + 1] = t end end
    for t = 1, 3 do if names[t] ~= saved then order[#order + 1] = t end end
    for _, t in ipairs(order) do
        local name = names[t]
        local ok, anyOn = true, false
        for _, r in ipairs(rules) do
            local on = r.Enabled ~= false
            if on then anyOn = true end
            -- on where the preset does not want it = a different set; off where it wants it can be a rule held back until it is learned
            if on and pc_wanted(job, name, t, r) == false then ok = false break end
        end

        ok = ok and anyOn

        if ok then
            for _, set in ipairs(S.sets or {}) do
                if tostring(set.id) == 'pc.' .. name .. '.' .. job:lower() then return set.num end
            end
        end
    end

    return 0
end

local function say(text, ok)
    S.message, S.messageOk, S.messageWarn = text, ok ~= false, ok == 'warn'
    if api.log then
        api.log(text, ok == false)
    end
end
M.say = say

-- ---------------------------------------------------------------- state chips (the same [Pending] / [Saved] / [Error] chips as Squads)
-- A press sets its chip in the same frame (pending); the answer turns it into saved (shown 2.5 s) or error (shown 6 s). An answer that never
-- comes turns a pending chip into an error after M.CHIP_WAIT seconds, so a chip never stays on Pending for good.
M.CHIP_WAIT = 8
M.CHIP_SHOW = { saved = 2.5, error = 6 }
S.chips = S.chips or {}
M.CHIP_WORD = { pending = 'Pending', saved = 'Saved', error = 'Error' }
M.CHIP_COLOR = { pending = 'gold', saved = 'ok', error = 'bad' }

-- start a chip; `want` (optional) is the value the thing must read when it took (a gambit's ON / OFF)
function M.chip_set(key, state, want)
    S.chips[key] = { state = state or 'pending', at = now(), want = want }
end

function M.chip_clear(key) S.chips[key] = nil end

-- the chip to draw now: 'pending' | 'saved' | 'error' | nil. `current` (optional) is what the thing reads now; a pending chip whose want matches is saved.
function M.chip_get(key, current)
    local c = S.chips[key]
    if not c then return nil end
    local t = now() - c.at
    if c.state == 'pending' then
        if c.want ~= nil and current ~= nil and current == c.want then
            c.state, c.at = 'saved', now()
            return 'saved'
        end
        if t > M.CHIP_WAIT then
            c.state, c.at = 'error', now()
            return 'error'
        end
        return 'pending'
    end
    if t > (M.CHIP_SHOW[c.state] or 3) then
        S.chips[key] = nil
        return nil
    end
    return c.state
end


-- ---------------------------------------------------------------- rule codec (the same as gambits_squad.lua)
local KIND_CODE = { family = 'f', ja = 'j', spell = 's', ranged = 'r', nuke = 'n', burst = 'b' }
local CODE_KIND = { f = 'family', j = 'ja', s = 'spell', r = 'ranged', n = 'nuke', b = 'burst' }
M.NAMED_KINDS   = { family = true, ja = true, spell = true }   -- kinds with a name (ranged, nuke, burst have none)
M.MIN_SERVER    = 3                                             -- the wire format this editor writes (gambits_squad.lua)

local function split(text, sep)
    local out, start = {}, 1
    while true do
        local at = string.find(text, sep, start, true)
        if not at then
            out[#out + 1] = string.sub(text, start)
            return out
        end

        out[#out + 1] = string.sub(text, start, at - 1)
        start = at + #sep
    end
end
M.split = split

-- an editor row { on, target, cond, arg, cond2, arg2, kind, name, retry, level, id } <->
-- "1,PARTY,HPP_LT,50,,,f,CURE,[,LEVEL[,ID]]" (the same as gambits_squad.lua version 3; LEVEL and ID only when set;
-- ID only for a rule whose id is not "r<position>")
function M.encode_rule(r)
    local function s(v)
        return v == nil and '' or tostring(v)
    end

    local fields = { r.on == false and '0' or '1', s(r.target), s(r.cond), s(r.arg), s(r.cond2), s(r.arg2),
        KIND_CODE[r.kind] or s(r.kind), s(r.name), s(r.retry) }
    if r.level ~= nil or r.id ~= nil then
        fields[#fields + 1] = s(r.level)
    end

    if r.id ~= nil then
        fields[#fields + 1] = s(r.id)
    end

    return table.concat(fields, ',')
end

-- nil for "?" (a rule the server could not send exactly) or anything malformed
function M.decode_rule(text)
    local f = split(text or '', ',')
    if #f < 8 or #f > 11 then
        return nil
    end

    for _, field in ipairs(f) do
        if not string.match(field, '^[%w_%-%.]*$') then
            return nil
        end
    end

    local function v(x)
        return x ~= nil and x ~= '' and x or nil
    end

    local kind = CODE_KIND[f[7]]
    if kind == nil or (f[1] ~= '1' and f[1] ~= '0') or f[3] == '' then
        return nil
    end

    if (M.NAMED_KINDS[kind] and f[8] == '') or (not M.NAMED_KINDS[kind] and f[8] ~= '') then
        return nil
    end

    return { on = f[1] ~= '0', target = v(f[2]), cond = v(f[3]), arg = v(f[4]), cond2 = v(f[5]), arg2 = v(f[6]),
             kind = kind, name = v(f[8]), retry = v(f[9]), level = v(f[10]), id = v(f[11]) }
end

function M.name_code(name)
    return (string.gsub(name or '', ' ', '_'))
end

-- conditions that describe what the ENEMY is doing: only meaningful with the target Enemy (the engine reads them on the
-- rule's target)
M.ENEMY_CONDS = { CASTING_MA = true, READYING_WS = true, READYING_MS = true, READYING_JA = true }

-- a row the editor may not change: "?" from the server (kept exactly as it is), or a condition the server's catalog
-- does not describe (its value cannot be checked here). Returns why, or nil.
function M.protected(r, cat)
    if r.opaque then
        return 'it uses options this editor cannot show'
    end

    if cat and cat.conds then
        if r.cond and cat.conds[r.cond] == nil then
            return 'the server did not describe the condition ' .. r.cond
        end

        if r.cond2 and cat.conds[r.cond2] == nil then
            return 'the server did not describe the condition ' .. r.cond2
        end
    end

    return nil
end

-- Local checks before a save (the server checks again and decides): nil, or why
function M.check_draft(d, cat)
    if d == nil then
        return 'nothing to save'
    end

    local name = d.name or ''
    if name == '' or #name > M.NAME_MAX or not string.match(name, '^[%w %-]+$') then
        return 'the name must be 1-' .. M.NAME_MAX .. ' letters, digits, spaces or -'
    end

    if #d.rules == 0 then
        return 'add at least one gambit'
    end

    if #d.rules > M.MAX_RULES then
        return 'at most ' .. M.MAX_RULES .. ' gambits'
    end

    local on = 0
    for i, r in ipairs(d.rules) do
        if r.opaque then
            return 'gambit ' .. i .. ' uses options this editor cannot show; saving here could lose them'
        end

        if r.on ~= false then
            on = on + 1
        end

        local broken = M.row_blocked(r)
        if broken then
            return 'gambit ' .. i .. ': ' .. broken.message
        end

        if not r.target or not r.cond or not r.kind then
            return 'gambit ' .. i .. ' needs a target, a condition and an action'
        end

        if KIND_CODE[r.kind] == nil then
            return 'gambit ' .. i .. ': unknown action ' .. tostring(r.kind)
        end

        if M.NAMED_KINDS[r.kind] and (r.name == nil or r.name == '') then
            return 'gambit ' .. i .. ': choose the ' .. (r.kind == 'spell' and 'spell' or r.kind == 'ja' and 'job ability' or 'spell family')
        end

        if not M.NAMED_KINDS[r.kind] and r.name ~= nil then
            return 'gambit ' .. i .. ': ' .. r.kind .. ' takes no name'
        end

        for _, pair in ipairs({ { r.cond, r.arg }, { r.cond2, r.arg2 } }) do
            local c = pair[1] and cat and cat.conds[pair[1]]
            if pair[1] and cat and c == nil then
                return 'gambit ' .. i .. ': unknown condition ' .. pair[1]
            end

            if c and c.kind == 'r' then
                local n = tonumber(pair[2] or '')
                if n == nil or n ~= math.floor(n) or n < c.lo or n > c.hi then
                    return string.format('gambit %d: %s needs a whole number %d-%d', i, M.cond_label(pair[1]), c.lo, c.hi)
                end
            elseif c and c.kind == 'e' then
                if not pair[2] or not string.match(pair[2], '^[A-Z][A-Z0-9_]*$') then
                    return string.format('gambit %d: %s needs a status effect', i, M.cond_label(pair[1]))
                end
            elseif c and c.kind == 'n' and pair[2] ~= nil and pair[2] ~= '' then
                return string.format('gambit %d: %s takes no value', i, M.cond_label(pair[1]))
            end

            if pair[1] and M.ENEMY_CONDS[pair[1]] and r.target ~= 'TARGET' then
                return string.format('gambit %d: "%s" needs the target Enemy', i, M.cond_label(pair[1]))
            end
        end

        if r.retry ~= nil and r.retry ~= '' then
            local n = tonumber(r.retry)
            if n == nil or n < 0 or n > 3600 or n ~= math.floor(n) then
                return 'gambit ' .. i .. ': the wait must be 0-3600 seconds'
            end
        end

        if r.level ~= nil then
            local n = tonumber(r.level)
            if n == nil or n < 0 or n > 75 or n ~= math.floor(n) then
                return 'gambit ' .. i .. ': the level must be 0-75'
            end
        end
    end

    if on == 0 then
        return 'switch on at least one gambit'
    end

    return nil
end
local function save_items(d)
    local items = { table.concat({ tostring(d.num or 0), d.rev or '-', d.job, tostring(#d.rules), M.name_code(d.name) }, ',') }
    for _, r in ipairs(d.rules) do
        items[#items + 1] = M.encode_rule(r)
    end

    return items
end

-- Version 1 servers: "/say !gsq w <token> <seq> <total> <items joined by ;>", each line ends on a rule boundary.
-- Item 1 is the header "num,rev,JOB,rules,name". Returns lines | nil, why
function M.pack_save(d, token)
    local items = save_items(d)
    for total = 1, M.MAX_PARTS do
        local lines, ok = {}, true
        local i = 1
        while i <= #items do
            local seq = #lines + 1
            local prefix = string.format('/say !gsq w %s %d %d ', token, seq, total)
            local data = items[i]
            if #prefix + #data > M.MAX_LINE then
                return nil, 'gambit ' .. (i - 1) .. ' is too long for this server version (it needs the server update)'
            end

            i = i + 1
            while i <= #items and #prefix + #data + 1 + #items[i] <= M.MAX_LINE do
                data = data .. ';' .. items[i]
                i = i + 1
            end

            lines[#lines + 1] = prefix .. data
            if #lines > total then
                ok = false
                break
            end
        end

        if ok and #lines == total then
            return lines
        end
    end

    return nil, 'the Gambit List is too large for this server version (it needs the server update for up to ' .. M.MAX_RULES .. ' gambits)'
end

-- Version 2 servers: the same text as one stream, cut into chunks at any byte:
-- "/say !gsq x <token> <seq> <total> <chunk>". 32 rules of the longest valid kind fit. Returns lines | nil, why
function M.pack_stream(d, token, maxChunks)
    maxChunks = maxChunks or M.MAX_CHUNKS
    local text = table.concat(save_items(d), ';')
    if not string.match(text, '^[%w_%-%.,;]+$') then
        return nil, 'a gambit has a character that cannot be sent'
    end

    if #text > M.MAX_STREAM then
        return nil, 'the Gambit List is larger than ' .. M.MAX_STREAM .. ' bytes'
    end

    local widest = string.format('/say !gsq x %s %d %d ', token, maxChunks, maxChunks)
    local size = M.MAX_LINE - #widest
    local chunks = {}
    for at = 1, #text, size do
        chunks[#chunks + 1] = string.sub(text, at, at + size - 1)
    end

    if #chunks > maxChunks then
        return nil, 'the Gambit List is too large to send'
    end

    local lines = {}
    for seq, chunk in ipairs(chunks) do
        lines[seq] = string.format('/say !gsq x %s %d %d %s', token, seq, #chunks, chunk)
    end

    return lines
end

-- the packing the connected server understands. This editor writes the version 3 rule format (spells, ranged, nuke,
-- burst, rule levels and ids), so an older server is refused here instead of misreading a rule.
function M.pack(d, token)
    local v = S.server and S.server.version or 1
    if v < M.MIN_SERVER then
        return nil, 'the server needs the update (gambits_squad.lua version ' .. M.MIN_SERVER .. ') to save from this editor'
    end

    return M.pack_stream(d, token, S.server.maxChunks)
end

-- ---------------------------------------------------------------- transport (transport.lua)
local function next_id()
    S.nonce = S.nonce + 1
    return tostring((os.time() % 100000) * 1000 + (S.nonce % 1000))
end
M.next_id = next_id

-- ---------------------------------------------------------------- the old Squad Rule Set editor (!gsq): OFF by default
-- the player switched gambits_squad.lua off (2026-11-22): every '!gsq' line then made the client answer "A command error occurred" and the
-- burst of them at load was rate-limited by the server. So no '!gsq' line ever leaves this editor unless the player turned
-- Options > Enable Squad Rule Sets on AND the server answered the one probe ('!gsq hello', sent once, never repeated) that the
-- switch sends. The code stays, dormant; the roster comes from the party and the engine (M.local_roster) instead.
function M.gsq_enabled()
    return api.gsq_enabled ~= nil and api.gsq_enabled() == true
end

-- Gear Gambits (gr_gear.lua), Options > Experimental: DISABLED in the first release. Off: no gear code runs at all.
function M.gear_enabled()
    return api.gear_enabled ~= nil and api.gear_enabled() == true
end

-- the small floating Gambits button (gr_button.lua): on / off, and whether it stays while the window is open
function M.button_on()
    return api.button_on == nil or api.button_on() == true
end

function M.button_stays()
    return api.button_stays ~= nil and api.button_stays() == true
end

function M.set_button(on, stays)
    if api.set_button then api.set_button(on == true, stays == true) end
end

function M.first_run_answer()
    -- A host with no stored answer (nothing to save it to) is never asked.
    if api.first_run_answer == nil then return 'no' end
    return api.first_run_answer() or ''
end

function M.set_first_run_answer(v)
    if api.set_first_run_answer then api.set_first_run_answer(v) end
end

function M.set_gear(on)
    if api.set_gear_enabled then api.set_gear_enabled(on == true) end
end

-- The KO behaviours. Options > Squad shows an "Add as a gambit" box for each: ticking it puts the matching rows into the Gambit List of the selected mate through the
-- engine's own rows (`!gown rule add` for a row of another tier, `!gown row <id> on` for one that is there and off); unticking takes out only what the tick put in
-- (`!gown rule del` for a row it added, `!gown row <id> off` for a row it only switched on, nothing for a row that was already there and on).
-- Once added the rows are normal gambits: the player switches each on or off on its own line, and a disabled line does nothing.
M.KO_SWITCHES = {
    { key = 'auto', label = 'Mates raise you', rows = { 'ko_raise' },
      addTip = 'Adds the Raise line (Party leader: KO\'d and safe > Raise) to this mate\'s Gambit List, switched on. Untick to take that line out again.' },
    { key = 'nobody', label = 'Say when nobody can raise', rows = { 'say_nobody_raise' },
      addTip = 'Adds the "nobody can raise" say line to this mate\'s Gambit List, switched on. She says it only with her Speech on. Untick to take it out again.' },
    { key = 'hold', label = 'Hold the foe while you are down', rows = { 'ko_hold', 'ko_back_off' },
      addTip = 'Adds the Keep fighting line and the Back off line to this mate\'s Gambit List, switched on. Untick to take them out again.' },
}
function M.ko_switch(key)
    for _, sw in ipairs(M.KO_SWITCHES) do
        if sw.key == key then return sw end
    end
    return nil
end
-- is the "Add as a gambit" box of this behaviour ticked for this mate: S.koAdded[slot][key] = { [rowId] = 'add' | 'on' | 'had' } is what the tick put in (nil: not ticked)
function M.ko_ticked(slot, key)
    return S.koAdded ~= nil and S.koAdded[slot] ~= nil and S.koAdded[slot][key] ~= nil
end
-- what the tick or the untick does to the Gambit List of a mate: a list of { op = 'add' | 'del' | 'on' | 'off', id = rowId } and the record to keep. Pure: nothing is sent.
-- ctx is the mate's engine view (M.eng_ctx): ctx.rows are the rows the list shows, each with .engine (the engine runs it) and .on.
function M.ko_plan(ctx, key, on, record)
    local sw = M.ko_switch(key)
    if sw == nil then return nil, 'unknown' end
    local ops, rec = {}, {}
    if on then
        if ctx == nil or not ctx.owned then return nil, 'not_owned' end
        local byId = {}
        for _, r in ipairs(ctx.rows or {}) do byId[r.id] = r end
        for _, id in ipairs(sw.rows) do
            local r = byId[id]
            if r ~= nil then
                if r.engine then
                    if r.on then
                        rec[id] = 'had'
                    else
                        rec[id] = 'on'
                        ops[#ops + 1] = { op = 'on', id = id }
                    end
                else
                    rec[id] = 'add'
                    ops[#ops + 1] = { op = 'add', id = id }
                    ops[#ops + 1] = { op = 'on', id = id }
                end
            end
        end
        if next(rec) == nil then return nil, 'no_row' end
    else
        for _, sid in ipairs(sw.rows) do
            local how = record ~= nil and record[sid] or nil
            if how == 'add' then
                ops[#ops + 1] = { op = 'del', id = sid }
            elseif how == 'on' then
                ops[#ops + 1] = { op = 'off', id = sid }
            end
        end
    end
    return ops, rec
end
-- tick or untick for one mate: the plan, the engine lines (the bridge's own command builders), the record. Returns true and the lines, or false and why.
function M.ko_gambit(mate, key, on)
    if mate == nil or (mate.slot or 0) == 0 then return false, 'no_mate' end
    local slot = mate.slot
    S.koAdded = S.koAdded or {}
    local ops, rec
    if on then
        ops, rec = M.ko_plan(M.eng_ctx(mate), key, true)
    else
        ops, rec = M.ko_plan(nil, key, false, S.koAdded[slot] and S.koAdded[slot][key])
    end
    if ops == nil then return false, rec end
    local B = M.gown and M.gown.bridge and M.gown.bridge()
    local lines = {}
    for _, o in ipairs(ops) do
        local l
        if o.op == 'add' then
            l = B and B.cmd.rule and B.cmd.rule('add', slot, o.id, { { 'after', 'end' } })
        elseif o.op == 'del' then
            l = B and B.cmd.rule and B.cmd.rule('del', slot, o.id)
        else
            l = B and B.cmd.row and B.cmd.row(slot, o.id, o.op == 'on')
        end
        if l then lines[#lines + 1] = l end
    end
    if #ops > 0 and (#lines ~= #ops or not (M.gown and M.gown.rule_lines)) then return false, 'cannot_send' end
    if #lines > 0 then M.gown.rule_lines(lines, slot) end
    S.koAdded[slot] = S.koAdded[slot] or {}
    S.koAdded[slot][key] = on and rec or nil
    if next(S.koAdded[slot]) == nil then S.koAdded[slot] = nil end
    return true, lines
end

-- true when '!gsq' lines may go out: switched on and the probe was answered
function M.gsq_on()
    return M.gsq_enabled() and S.gsqOk == true
end

-- Options > Enable Squad Rule Sets (and /gambit gsq on|off). On: one probe; off: the window goes back to the local roster.
function M.set_gsq(on)
    on = on == true
    if api.set_gsq_enabled then api.set_gsq_enabled(on) end
    S.gsqOk, S.refreshing, S.legacyRules = false, false, false
    S.server = nil -- the next frame: a probe (on) or the local roster (off)
    if on then say('Squad Gambit Lists: asking the server once...', 'warn') end
end

function M.is_gsq_job(job)
    for _, line in ipairs(job.lines or {}) do
        if string.find(line, '!gsq', 1, true) then return true end
    end
    return false
end

function M.enqueue(job)
    for _, line in ipairs(job.lines or {}) do
        if string.find(line, '!squad reapply', 1, true) then return false end -- never, from any path
    end
    if M.is_gsq_job(job) and not (M.gsq_on() or (job.probe and M.gsq_enabled())) then
        S.gsqDropped = (S.gsqDropped or 0) + 1 -- never sent; no error either (the window must not complain about a module that is off)
        return false
    end
    return T.enqueue(job)
end

function M.busy()
    return T.busy()
end

function M.owns_command(line)
    return T.owns(line)
end

function M.on_reply(fields)
    return T.on_reply(fields)
end

-- text_in: message = e.message_modified, original = e.message. true = hide this line
function M.text_in(message, original)
    if type(message) == 'string' and message:find("Failed to unload addon 'Gambits'", 1, true) and message:find('not loaded', 1, true) then S.theirsLoaded = false end   -- their add-on was never loaded this session
    return T.text_in(original, message)
end

local function busy_say()
    say('Wait a moment: the editor is still talking to the server.', 'warn')
    return false
end

-- ---------------------------------------------------------------- requests
-- a read request answered by item lines and an end line: GSQ|n|<kind>|...  GSQ|n|end|count
local function read_request(words, on_items, on_fail, what, opts)
    local id = next_id()
    local items = {}
    local job
    job = {
        probe = opts and opts.probe or nil,
        idempotent = opts and opts.idempotent,
        id = id,
        lines = { '/say !gsq ' .. words[1] .. ' ' .. id .. (words[2] and (' ' .. table.concat(words, ' ', 2)) or '') },
        on_retry = function() items = {} end,
        on_line = function(f)
            if f[3] == 'err' then
                job.error = (f[5] or f[4] or 'error')
                job.code = f[4] -- (the server's error code: callers can tell "not out" from a real problem)
                return 'fail'
            elseif f[3] == 'end' then
                -- the server counts the set / rule / mate / chk lines only (not hdr, nor prob notes; a rule sent in
                -- segments counts once). The catalog has its own, stricter check (M.parse_catalog).
                local counted = 0
                for _, it in ipairs(items) do
                    if it[3] ~= 'hdr' and it[3] ~= 'prob' and not (it[3] == 'rule' and string.match(it[5] or '', '^%d+/%d+$')
                        and not string.match(it[5], '^1/')) then
                        counted = counted + 1
                    end
                end

                if what ~= 'cat' and tonumber(f[4]) ~= counted then
                    job.error = 'the answer was incomplete'
                    return 'fail'
                end

                local okItems, why = on_items(items, f)
                if okItems == false then
                    job.error = why or 'the answer was not usable'
                    return 'fail'
                end

                return 'done'
            elseif f[3] == 'hello' or f[3] == 'pong' then
                on_items({ f })
                return 'done'
            end

            items[#items + 1] = f
            return nil
        end,
        on_fail = on_fail,
    }
    return M.enqueue(job)
end
M.read_request = read_request

function M.ping(count, gap)
    if not M.gsq_on() then
        say('Ping needs the server part of Gambits: turn on Options > Enable Squad Gambit Lists, then press Ping again.', 'warn')
        return false
    end
    if M.busy() then
        return busy_say()
    end

    count = math.max(1, math.min(100, math.floor(tonumber(count) or 10)))
    S.pings, S.pingBase, S.pingOldGap = {}, T.stats(), nil
    if gap then
        S.pingOldGap = T.get_interval()
        T.set_interval(gap)
    end

    local function one(i)
        local job
        job = {
            id = next_id(),
            on_line = function(f, cur)
                if f[3] == 'pong' then
                    local t = now()
                    S.pings[#S.pings + 1] = { rtt = t - cur.sentAt, wall = t - cur.firstSentAt }
                    return 'done'
                end
            end,
            on_done = function()
                if i < count then
                    one(i + 1)
                else
                    M.ping_summary(count)
                end
            end,
            on_fail = function(why)
                M.ping_summary(count, why)
            end,
        }
        job.lines = { '/say !gsq ping ' .. job.id .. ' ' .. i }
        M.enqueue(job)
    end

    say(string.format('Ping: measuring %d round trips at %.2f s between lines...', count, T.get_interval()), 'warn')
    one(1)
    return true
end

function M.ping_summary(count, why)
    local n, lo, hi, sum, wall = #S.pings, math.huge, 0, 0, 0
    for _, p in ipairs(S.pings) do
        lo, hi, sum, wall = math.min(lo, p.rtt), math.max(hi, p.rtt), sum + p.rtt, wall + p.wall
    end

    local st, base = T.stats(), S.pingBase or { rejected = 0, resent = 0 }
    local refusals, resends, interval = st.rejected - base.rejected, st.resent - base.resent, st.interval
    if S.pingOldGap then
        T.set_interval(S.pingOldGap)
        S.pingOldGap = nil
    end

    if n == 0 then
        say('Ping: no answers' .. (why and (' (' .. why .. ')') or ''), false)
        return nil
    end

    local text = string.format('Ping: %d/%d answered; round trip min %.0f, avg %.0f, max %.0f ms; per request avg %.0f ms '
        .. '(with resends); refused by the game %d, sent again %d; interval %.2f s', n, count or n, lo * 1000, sum / n * 1000,
        hi * 1000, wall / n * 1000, refusals, resends, interval)
    if why then
        text = text .. ' - stopped: ' .. why
    end

    say(text, (why == nil and refusals == 0) and true or 'warn')
    return text
end

-- a server table for the local roster (no !gsq): nothing in it is ever sent
M.LOCAL_SERVER = { version = 0, maxRules = 32, maxLine = 120, maxChunks = 64, localOnly = true }

function M.refresh()
    if not M.gsq_enabled() then
        S.server, S.serverWhy = M.LOCAL_SERVER, nil
        M.load_mates()
        return
    end
    read_request({ 'hello' }, function(items)
        local f = items[1]
        local version = tonumber(f[4]) or 1
        if version < M.MIN_SERVER then
            -- an older server sends the old catalog and cannot carry every rule form: nothing here would be safe
            -- (2026-11-22) no error page: Squad Rule Sets switch off again and the window keeps the local roster
            if api.set_gsq_enabled then api.set_gsq_enabled(false) end
            S.gsqOk, S.server = false, M.LOCAL_SERVER
            say(string.format('Squad Gambit Lists stay off: the server part of Gambits is out of date (version %d, needs %d). Update it from the launcher, then press Refresh in Options.', version,
                M.MIN_SERVER), 'warn')
            M.load_mates()
            return
        end

        S.server = { version = version, maxRules = tonumber(f[5]) or M.MAX_RULES, maxLine = tonumber(f[6]) or 120,
                     maxChunks = tonumber(f[7]) or M.MAX_CHUNKS }
        S.gsqOk = true -- the probe was answered: '!gsq' lines may go out from now on
        M.MAX_RULES = math.min(S.server.maxRules, 32)
        M.load_mates()
    end, function()
        -- no answer to the one probe: Squad Rule Sets switch themselves off again (no error page, nothing sent again)
        if api.set_gsq_enabled then api.set_gsq_enabled(false) end
        S.gsqOk, S.server = false, M.LOCAL_SERVER
        say('Squad Gambit Lists stay off: the server part of Gambits did not answer. Start the server from the launcher, then press Refresh in Options.', 'warn')
        M.load_mates()
    end, nil, { probe = true, idempotent = false })
end

local function parse_mates(items)
    local mates = {}
    for _, f in ipairs(items) do
        local e = { slot = tonumber(f[4]), id = tonumber(f[5]), name = f[6], job = f[7], level = tonumber(f[8]),
                    sub = f[9] ~= '-' and f[9] or nil, chosen = tonumber(f[10]) or 0, out = f[11] == '1',
                    subLevel = tonumber(f[12] or '') } -- (version 4: the sub job's level; nil = not known)
        if (e.slot or 0) == 0 or e.out then mates[#mates + 1] = e end   -- a mate nobody stands in is never a card
    end

    return mates
end

-- ---------------------------------------------------------------- the roster WITHOUT !gsq (2026-11-22)
-- Built from two sources the client already has, so nothing is sent for it:
--   1. the Gambits engine's [gown-status] lines (one per mate after `!gown status machine`, then the push): slot, id, job, level,
--      sub, out and (newer engines) name. The slot is what every engine command needs.
--   2. the client's party memory: the mates are party members (NPCs): name, main job / level, sub job / level, HP / MP / TP.
-- An engine slot is matched to a party member by name, else by job in party order. Before the engine answered (the window was not
-- opened yet), the party's NPC members are shown as they are (pending: not addressable, so Activate Gambits Revamped never sends a guessed slot).
-- The player is slot 0 (the job sheet), first in the list, as the old !gsq roster had it.
do
local ROSTER_JOBS = { 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG', 'SAM', 'NIN', 'DRG', 'SMN', 'BLU', 'COR',
                      'PUP', 'DNC', 'SCH', 'GEO', 'RUN' }
M.ROSTER_JOBS = ROSTER_JOBS

local function call_of(o, name, ...)
    if o == nil then return nil end
    local args = { ... }
    local ok, v = pcall(function() return o[name](o, unpack(args)) end)
    if ok then return v end
    return nil
end

local function positive(v)
    v = tonumber(v)
    return (v and v > 0) and v or nil
end

-- the party members in order (index 0 = you): name, server id, jobs and levels, HP / MP / TP; second value: the party was readable
function M.party_members()
    local out = {}
    local okM, mem = pcall(function() return AshitaCore:GetMemoryManager() end)
    local party = okM and mem and call_of(mem, 'GetParty') or nil
    if party == nil then return out, false end
    for i = 0, 5 do
        local active = call_of(party, 'GetMemberIsActive', i)
        if active == true or (tonumber(active) or 0) ~= 0 then
            local name = call_of(party, 'GetMemberName', i)
            if type(name) == 'string' and name ~= '' then
                local sub = ROSTER_JOBS[positive(call_of(party, 'GetMemberSubJob', i)) or 0]
                local subLevel = positive(call_of(party, 'GetMemberSubJobLevel', i))
                out[#out + 1] = {
                    index = i, name = name, sid = tonumber(call_of(party, 'GetMemberServerId', i)),
                    job = ROSTER_JOBS[positive(call_of(party, 'GetMemberMainJob', i)) or 0],
                    level = positive(call_of(party, 'GetMemberMainJobLevel', i)),
                    sub = subLevel and sub or nil, subLevel = sub and subLevel or nil,
                    hpp = tonumber(call_of(party, 'GetMemberHPPercent', i)), mpp = tonumber(call_of(party, 'GetMemberMPPercent', i)),
                    tp = tonumber(call_of(party, 'GetMemberTP', i)), zone = tonumber(call_of(party, 'GetMemberZone', i)),
                }
            end
        end
    end
    return out, true
end

local function same_name(a, b)
    if type(a) ~= 'string' or type(b) ~= 'string' then return false end
    return (a:gsub('[%s_]', ''):lower()) == (b:gsub('[%s_]', ''):lower())
end

function M.local_roster()
    local B = M.gown and M.gown.bridge and M.gown.bridge() or nil
    local members, partyRead = M.party_members()
    local roster = {}

    -- you (slot 0)
    local you
    for _, m in ipairs(members) do
        if m.index == 0 then you = m end
    end
    local okP, pl = pcall(function() return AshitaCore:GetMemoryManager():GetPlayer() end)
    pl = okP and pl or nil
    local pSub = ROSTER_JOBS[positive(call_of(pl, 'GetSubJob')) or 0]
    local pSubLevel = positive(call_of(pl, 'GetSubJobLevel'))
    roster[1] = { slot = 0, id = 0, name = (you and you.name) or 'You',
                  job = ROSTER_JOBS[positive(call_of(pl, 'GetMainJob')) or 0] or (you and you.job) or '?',
                  level = positive(call_of(pl, 'GetMainJobLevel')) or (you and you.level) or 1,
                  sub = (pSub and pSubLevel) and pSub or (you and you.sub), subLevel = pSubLevel or (you and you.subLevel),
                  chosen = 0, out = true, party = you }

    -- the party's NPC members (squad mates and trusts; players have small server ids)
    local cands, used = {}, {}
    for _, m in ipairs(members) do
        if m.index ~= 0 and (m.sid == nil or m.sid >= 0x01000000) then cands[#cands + 1] = m end
    end
    local function take(pred)
        for i, c in ipairs(cands) do
            if not used[i] and pred(c) then
                used[i] = true
                return c
            end
        end
        return nil
    end

    S.rosterSeen = S.rosterSeen or {}
    local slots = (B and B.slots) and B.slots() or {}
    -- first the engine slots that carry a name, then the rest by job (a name match is never taken by a job match)
    local matched = {}
    for pass = 1, 2 do
        for _, slot in ipairs(slots) do
            local st = B.state(slot)
            if st and st.out ~= false and matched[slot] == nil then
                if pass == 1 and st.name then
                    matched[slot] = take(function(c) return same_name(c.name, st.name) end)
                elseif pass == 2 and st.job then
                    matched[slot] = take(function(c) return c.job == st.job end)
                end
            end
        end
    end

    local reserved = 0
    for _, slot in ipairs(slots) do
        local st = B.state(slot)
        if st then
            local pm = matched[slot]
            local seen = S.rosterSeen[slot] or {}
            -- out: the engine says she is in the party; the party memory has the last word when it could be read
            local out = st.out == true or (st.out == nil and st.job ~= nil)
            if out and partyRead and #members > 0 and pm == nil then out = false end
            local e = {
                slot = slot, id = st.id or seen.id, name = st.name or (pm and pm.name) or seen.name or ('Mate ' .. tostring(slot)),
                job = st.job or (pm and pm.job) or seen.job or '?', level = st.level or (pm and pm.level) or seen.level or 1,
                sub = (out and (st.sub or (pm and pm.sub))) or seen.sub, subLevel = (pm and pm.subLevel) or seen.subLevel,
                chosen = 0, out = out, party = pm,
            }
            S.rosterSeen[slot] = { id = e.id, name = e.name, job = e.job, level = e.level, sub = e.sub, subLevel = e.subLevel }
            -- a slot the engine owns but nobody stands in is reserved for Gambits, never a card (no Loaded, no G)
            if out then roster[#roster + 1] = e else reserved = reserved + 1 end
        end
    end

    S.rosterReserved = reserved
    -- before the engine answered: the party's NPC members as they are, display only (no slot an engine command could use)
    if not (B and B.answered and B.answered()) then
        local n = 0
        for i, c in ipairs(cands) do
            if not used[i] then
                n = n + 1
                roster[#roster + 1] = { slot = 100 + n, pending = true, name = c.name, job = c.job or '?', level = c.level or 1,
                                        sub = c.sub, subLevel = c.subLevel, chosen = 0, out = true, party = c }
            end
        end
    end
    return roster
end
end -- (the roster helpers stay local to this block: the file is at Lua's 200 locals limit)

-- true when the squad has nobody: no mate in the party and none the engine reported ('No squad mates yet' only then)
function M.no_mates()
    for _, m in ipairs(S.mates or {}) do
        if (m.slot or 0) ~= 0 then return false end
    end
    return true
end

-- the roster again, at most once a second, while !gsq is off (party memory and bridge state only: nothing is sent)
-- the roster entry of one slot (nil when none)
function M.find_mate(mates, slot)
    for _, m in ipairs(mates or {}) do
        if m.slot == slot then return m end
    end
    return nil
end

-- the name of the mate in a slot, from the roster the window reads (nil when it has none): the one summary line of a Save names her
function M.mate_name(slot)
    local m = M.find_mate(S.mates, tonumber(slot))
    return m and type(m.name) == 'string' and m.name ~= '' and m.name or nil
end

function M.roster_tick()
    if M.gsq_on() or not S.server then return end
    local t = now()
    if S.rosterAt and t - S.rosterAt < 1 then return end
    S.rosterAt = t
    local okR, roster = pcall(M.local_roster)
    if not okR or type(roster) ~= 'table' then return end
    local old = M.find_mate(S.mates, S.mateSlot)
    S.mates = roster
    if S.mateSlot == nil then
        if roster[1] then S.mateSlot = roster[1].slot end
        return
    end
    if M.find_mate(roster, S.mateSlot) then return end
    -- the picked one left the list: a pending party member that the engine now names keeps the pick (same name); a picked engine
    -- slot (1..8) stays picked until the engine reports it (/gambit mate 3 before the window opened); anything else: you
    if old and old.pending then
        for _, m in ipairs(roster) do
            if not m.pending and m.name == old.name then return M.pick_mate(m.slot) end
        end
    elseif not old and S.mateSlot >= 1 and S.mateSlot <= 8 then
        return
    end
    if roster[1] then M.pick_mate(roster[1].slot) end
end

-- reads the squad back (no follow-up loads): on_mates(mates)
function M.read_mates(on_mates, on_fail)
    if not M.gsq_on() then
        S.mates = M.local_roster()
        S.rosterAt = now()
        on_mates(S.mates)
        return true
    end
    return read_request({ 'mates' }, function(items)
        S.mates = parse_mates(items)
        on_mates(S.mates)
    end, on_fail)
end

function M.load_mates()
    M.read_mates(function()
        if S.mateSlot == nil and S.mates[1] then
            S.mateSlot = S.mates[1].slot
        end

        local m = M.mate()
        if m then
            M.load_sets(m.job)
            if S.catJob ~= M.catalog_key(m) then
                M.load_catalog_for(m)
            end
        end
    end, function(why) say('Could not load your squad: ' .. why, false) end)
end

local function mate_by_slot(mates, slot)
    for _, m in ipairs(mates or {}) do
        if m.slot == slot then
            return m
        end
    end

    return nil
end

function M.mate()
    return mate_by_slot(S.mates, S.mateSlot)
end

local function parse_sets(items)
    local sets = {}
    for _, f in ipairs(items) do
        if f[3] == 'set' then
            sets[#sets + 1] = { num = tonumber(f[4]), job = f[5], rules = tonumber(f[6]), flags = f[7], rev = f[8], id = f[9],
                                name = f[10] or '' }
        end
    end

    return sets
end

function M.load_sets(job, done)
    if not M.gsq_on() then
        -- no server Rule Sets without !gsq: the mate's gambits are the local engine rows (gr_rowsview.lua)
        S.sets, S.setsJob, S.setsReady, S.progress = {}, job, true, nil
        if done then done(S.sets) end
        return
    end
    S.progress = 'Loading Gambit Lists...'
    S.setsJob = job
    S.setsReady = false
    S.loadStart = os.clock()
    read_request({ 'list', job }, function(items)
        if S.setsJob ~= job then   -- an older answer (another mate's job) that arrived late: the newer request owns the list
            return
        end

        S.sets = parse_sets(items)
        S.setsReady = true
        S.progress = nil
        if done then
            done(S.sets)
        end
    end, function(why)
        S.progress = nil
        S.setsReady = true
        say('Could not load the Gambit Lists: ' .. why, false)
    end)
end

-- The catalog check, the same as gambits_squad.lua G.check (Lua 5.1 and 5.4 give the same number)
function M.check(text, h)
    h = h or 7
    for i = 1, #text do
        h = (h * 31 + string.byte(text, i)) % 1000000007
    end

    return h
end

M.CAT_KINDS  = { 't', 'c', 'f', 'j', 's' }
M.CATM_KINDS = { 't', 'c', 'f', 'j', 's', 'u' } -- (version 4, one mate's catalog: u = allowed by job and level, not confirmed)
local CAT_ENTRY = {
    t = '^[A-Z][A-Z_]*$',
    c = '^[A-Z][A-Z0-9_]*:[nre][:%d]*$',
    f = '^[A-Z][A-Z0-9_]*$',
    j = '^[A-Z][A-Z0-9_]*:%d+s?$',
    s = '^[A-Z][A-Z0-9_]*:%d+s?$',
    u = '^[A-Z][A-Z0-9_]*:%d+s?$',
}

-- Builds the catalog from the answer lines "cat|seq|kind|entries" and the end line "end|lines|t.c.f.j.s|check".
-- Every line must be there exactly once, in order, kinds in order, every entry well formed and not repeated, the counts
-- and the check equal: else nil, why (the old catalog stays, nothing is guessed).
function M.parse_catalog(items, endFields)
    local total = tonumber(endFields and endFields[4] or '')
    local counts = split(endFields and endFields[5] or '', '.')
    local wantCheck = tonumber(endFields and endFields[6] or '')
    local kinds = #counts == #M.CATM_KINDS and M.CATM_KINDS or M.CAT_KINDS
    if total == nil or #counts ~= #kinds or wantCheck == nil then
        return nil, 'the end of the list was not readable'
    end

    local bySeq = {}
    for _, f in ipairs(items) do
        local seq = tonumber(f[4] or '')
        if f[3] ~= 'cat' or seq == nil or seq < 1 or seq > total or seq ~= math.floor(seq) or #f ~= 6 then
            return nil, 'a line of the list was not readable'
        end

        if bySeq[seq] then
            return nil, 'line ' .. seq .. ' of the list came twice'
        end

        bySeq[seq] = f
    end

    local order = {}
    for i, k in ipairs(kinds) do
        order[k] = i
    end

    local lists = { t = {}, c = {}, f = {}, j = {}, s = {}, u = {} }
    local seen = { t = {}, c = {}, f = {}, j = {}, s = {}, u = {} }
    local check, lastKind = 7, 0
    for seq = 1, total do
        local f = bySeq[seq]
        if f == nil then
            return nil, 'line ' .. seq .. ' of ' .. total .. ' of the list is missing'
        end

        local kind = f[5]
        if order[kind] == nil or order[kind] < lastKind then
            return nil, 'the list came in the wrong order'
        end

        lastKind = order[kind]
        for _, entry in ipairs(split(f[6], ',')) do
            if not string.match(entry, CAT_ENTRY[kind]) then
                return nil, 'an entry of the list was cut or changed (' .. entry .. ')'
            end

            if seen[kind][entry] then
                return nil, 'an entry of the list came twice (' .. entry .. ')'
            end

            seen[kind][entry] = true
            lists[kind][#lists[kind] + 1] = entry
            check = M.check(kind .. ':' .. entry .. '\n', check)
        end
    end

    for i, k in ipairs(kinds) do
        if #lists[k] ~= tonumber(counts[i]) then
            return nil, string.format('the list has %d %s entries, the server sent %s', #lists[k], k, tostring(counts[i]))
        end
    end

    if check ~= wantCheck then
        return nil, 'the list does not match what the server sent'
    end

    -- perMate: the server's own list for one mate (catm): its abilities and spells are already exactly the mate's
    local cat = { targets = lists.t, conds = {}, condNames = {}, families = lists.f, jas = {}, spells = {}, unconfirmed = {},
                  perMate = kinds == M.CATM_KINDS }
    for _, v in ipairs(lists.c) do
        local p = split(v, ':')
        local spec = { kind = p[2], lo = tonumber(p[3]), hi = tonumber(p[4]) }
        if (spec.kind == 'r' and (spec.lo == nil or spec.hi == nil or #p ~= 4)) or (spec.kind ~= 'r' and #p ~= 2) then
            return nil, 'a condition of the list was not readable (' .. v .. ')'
        end

        cat.conds[p[1]] = spec
        cat.condNames[#cat.condNames + 1] = p[1]
    end

    for _, pair in ipairs({ { lists.j, cat.jas }, { lists.s, cat.spells }, { lists.u, cat.unconfirmed } }) do
        for _, v in ipairs(pair[1]) do
            local name, lvl, sub = v:match('^([%w_]+):(%d+)(s?)$')
            pair[2][#pair[2] + 1] = { name = name, level = tonumber(lvl), sub = sub == 's' }
        end
    end

    return cat
end

-- what the loaded catalog was made for (a new key means it must be loaded again)
function M.catalog_key(m)
    if S.server and (S.server.version or 0) >= 4 then
        return string.format('m%d:%s%d/%s%s', m.slot or 0, m.job or '?', m.level or 0, m.sub or '-', tostring(m.subLevel or '-'))
    end

    return (m.job or '?') .. (m.sub or '')
end

-- (version 4) the catalog of ONE squad mate, made by the server with the same rules a call uses; older servers: the job's
function M.load_catalog_for(m)
    if not M.gsq_on() then S.catLoading = false return end
    S.catLoading = true
    if m.slot == 0 then   -- you: no squad mate to ask, so the job's own list of choices
        return M.load_catalog(m.job, m.sub)
    end

    if not (S.server and (S.server.version or 0) >= 4) then
        return M.load_catalog(m.job, m.sub)
    end

    local key = M.catalog_key(m)
    read_request({ 'catm', tostring(m.slot) }, function(items, endFields)
        local cat, why = M.parse_catalog(items, endFields)
        if cat == nil or not cat.perMate then
            why = why or 'the list was not made for this squad mate'
            S.catError = why
            S.catLoading = false
            say('The choices from the server were incomplete (' .. why .. '). Press Refresh.', false)
            return false, why
        end

        S.cat, S.catJob, S.catError = cat, key, nil
        S.catLoading = false
        return true
    end, function(why)
        S.catLoading = false
        S.catError = why
        say('Could not load the choices for ' .. tostring(m.name) .. ': ' .. why, false)
    end, 'cat')
end

function M.load_catalog(job, sub)
    if not M.gsq_on() then S.catLoading = false return end
    read_request({ 'cat', job, sub }, function(items, endFields)
        local cat, why = M.parse_catalog(items, endFields)
        if cat == nil then
            S.catError = why
            S.catLoading = false
            say('The choices from the server were incomplete (' .. why .. '). Press Refresh.', false)
            return false, why
        end

        S.cat, S.catJob, S.catError = cat, job .. (sub or ''), nil
        S.catLoading = false
        return true
    end, function(why)
        S.catLoading = false
        S.catError = why
        say('Could not load the choices for ' .. tostring(job) .. ': ' .. why, false)
    end, 'cat')
end

-- one set as the server has it: on_set(hdr, rule texts) - rules reassembled from their segments; every rule 1..count
-- exactly once, every segment in order ("?" stays "?")
local function fetch_set(num, on_set, on_fail)
    return read_request({ 'get', tostring(num) }, function(items, endFields)
        local hdr, parts = nil, {}
        for _, f in ipairs(items) do
            if f[3] == 'hdr' then
                hdr = { num = tonumber(f[4]), job = f[5], flags = f[6], rev = f[7], id = f[8], name = f[9] or '' }
            elseif f[3] == 'rule' then
                local i = tonumber(f[4] or '')
                local seg, segs = string.match(f[5] or '', '^(%d+)/(%d+)$')
                seg, segs = tonumber(seg), tonumber(segs)
                if i == nil or seg == nil or #f ~= 6 then
                    return false, 'a gambit line was not readable'
                end

                local p = parts[i] or { segs = segs, have = {} }
                if p.segs ~= segs or p.have[seg] or seg < 1 or seg > segs then
                    return false, 'gambit ' .. i .. ' came in broken pieces'
                end

                p.have[seg] = f[6]
                parts[i] = p
            end
        end

        local count, rules = tonumber(endFields and endFields[4] or ''), {}
        for i = 1, count or 0 do
            local p = parts[i]
            if p == nil then
                return false, 'gambit ' .. i .. ' is missing'
            end

            local pieces = {}
            for seg = 1, p.segs do
                if p.have[seg] == nil then
                    return false, 'a piece of gambit ' .. i .. ' is missing'
                end

                pieces[seg] = p.have[seg]
            end

            rules[i] = table.concat(pieces)
        end

        if hdr == nil or count == nil then
            return false, 'the Gambit List header is missing'
        end

        on_set(hdr, rules)
        return true
    end, on_fail)
end
M.fetch_set = fetch_set

-- Loads a set into the editor (as it is, or as a new copy). A rule the server could not send exactly ("?") is kept as
-- a visible, protected row: the set is then read-only, and a copy is refused (it would lose that rule).
-- the movement lines and call-outs that belong to a Rule Set (they run from the server beside its rules)
-- the id the shown movement gambits are saved under: the set's own, or the job's own ('move.<JOB>') when the set has none
local function mv_id(d)
    local own = d and (d.moveId or d.id)
    if S.movesFallback and own and S.movesFallback.owner == own then
        return S.movesFallback.id
    end

    return own
end
M.mv_id = mv_id

function M.load_moves(d, viaJob)
    S.moves, S.movesFallback, S.mvSel = nil, nil, nil
    if not d or not (d.moveId or d.id) then
        S.movesFor = nil
        return
    end

    local m = M.mate()
    local own = d.moveId or d.id
    local id = viaJob or own
    local job = tostring(d.job or (m and m.job) or ''):upper()
    S.movesFor = own
    read_request({ 'mvset', id, tostring(m and m.slot ~= 0 and m.id or 0), job }, function(items, endf)
        if S.movesFor ~= own then
            return
        end

        items.isUser = endf and endf[5] == '1'
        local list, lines = {}, 0
        for _, f in ipairs(items) do
            if f[3] == 'mv' then
                list[#list + 1] = { kind = f[5], on = f[6] == '1', where = f[7], range = tonumber(f[8]) or 0, hold = f[9] == '1', when = f[10] or 'fighting', id = f[11] or '', label = f[12] or '', partner = (f[13] and f[13] ~= '' and f[13] ~= 'foe') and f[13] or nil }
                if f[5] == 'move' or f[5] == 'call' then lines = lines + 1 end
            end
        end

        if lines == 0 and not viaJob and not own:match('^move%.') and job ~= '' then
            -- this set has no movement of its own: the mate uses its job's movement gambits, so show (and edit) those
            M.load_moves(d, 'move.' .. job)
            return
        end

        S.moves, S.movesDirty, S.movesEdited, S.callsDirty, S.movesCustom = list, false, false, false, items.isUser == true
        S.movesFallback = viaJob and { owner = own, id = viaJob } or nil
    end, function() end)
end


function M.open_set(num, copy)
    S.progress = 'Loading ' .. (set_name_of(num) or 'the set') .. '...'
    local forSlot = S.mateSlot
    fetch_set(num, function(hdr, texts)
        local mm = M.mate()
        if S.mateSlot ~= forSlot or (mm and hdr.job and tostring(mm.job or ''):upper() ~= tostring(hdr.job):upper()) then
            S.progress = nil   -- an answer for another mate or another job: never shown on this one
            return
        end
        local d = { num = 0, rev = nil, job = nil, name = '', rules = {}, flags = '', dirty = copy and true or false }
        d.num, d.job, d.flags, d.rev, d.id, d.name = hdr.num, hdr.job, hdr.flags, hdr.rev, hdr.id, hdr.name
        local opaque = {}
        for i, text in ipairs(texts) do
            local r = M.decode_rule(text)
            if r == nil then
                r = { opaque = true, text = text, on = true }
                d.uneditable = true
                opaque[#opaque + 1] = i
            end

            d.rules[i] = r
        end

        S.progress = nil
        if copy and #opaque > 0 then
            say(string.format('Not copied: gambit %s uses options this editor cannot show, and a copy would lose %s. '
                .. 'Open shows the set read-only.', table.concat(opaque, ', '), #opaque == 1 and 'it' or 'them'), false)
            return
        end

        local builtin = not copy and string.find(d.flags or '', 'r', 1, true) ~= nil and not d.uneditable
        if copy or not string.find(d.flags or '', 'o', 1, true) or string.find(d.flags or '', 'r', 1, true) or d.uneditable then
            d.readonly = not copy
        end

        if builtin then
            -- a built-in set is a starting point, not a lock: it opens as your own editable working copy (saved as a new set,
            -- the original stays as it is). Restore original puts the built-in lines back.
            d.origin, d.originName, d.moveId = num, d.name, d.id
            d.num, d.rev, d.id, d.flags, d.readonly = 0, nil, nil, 'o', false
            d.name = string.sub(d.name .. ' (mine)', 1, M.NAME_MAX)
            d.dirty = false
        end

        if copy then
            d.num, d.rev, d.id, d.flags, d.readonly = 0, nil, nil, 'o', false
            d.name = string.sub('Copy of ' .. d.name, 1, M.NAME_MAX)
        end

        S.draft, S.checks = d, {}
        M.load_moves(copy and nil or d)
        say(copy and 'Copied into a new, unsaved Gambit List.' or ('Opened ' .. (set_name_of(num) or 'the set') .. '.'
            .. (#opaque > 0 and (' Gambit ' .. table.concat(opaque, ', ') .. ' uses options this editor cannot show: read-only.') or '')))
    end, function(why)
        S.progress = nil
        say('Could not load the Gambit List: ' .. why, false)
    end)
end
function M.new_set(job)
    S.draft = { num = 0, rev = nil, job = job, name = 'New ' .. job .. ' set', flags = 'o', dirty = true,
                rules = { { on = true, target = 'PARTY', cond = 'HPP_LT', arg = '50', kind = 'family', name = 'CURE' } } }
    S.checks = {}
    say('New Gambit List (not saved yet).')
end

local function encodings(rules)
    local out = {}
    for i, r in ipairs(rules) do
        out[i] = M.encode_rule(r)
    end

    return out
end

local function same_list(a, b)
    if #a ~= #b then
        return false
    end

    for i = 1, #a do
        if a[i] ~= b[i] then
            return false
        end
    end

    return true
end

-- the server's rule texts in the editor's own encoding (so the comparison does not depend on spelling details)
local function normal(texts)
    local out = {}
    for i, text in ipairs(texts) do
        local r = M.decode_rule(text)
        out[i] = r and M.encode_rule(r) or ('?' .. tostring(text))
    end

    return out
end

-- the draft as it was when Save was pressed
local function snapshot(d)
    local known = {}
    for _, set in ipairs(S.sets) do
        known[set.num] = true
    end

    return { num = d.num or 0, job = d.job, name = d.name, rules = encodings(d.rules), known = known }
end

-- the server has (or wrote) the snapshot as set num: update the draft
local function saved(d, snap, num, rev, id)
    d.num, d.rev, d.id, d.flags = num, rev, id, 'o'
    d.dirty = not same_list(encodings(d.rules), snap.rules) or d.name ~= snap.name
    if not d.dirty then
        M.delete_draft_file()
    end

    local m = M.mate()
    if m then
        M.load_sets(m.job)
    end
end

-- The outcome of a save is not known (no answer, a zone change, the server lost the unfinished save, or "stale"):
-- read the set list back and decide from what the server has. Never writes.
function M.verify_save(d, snap, why)
    S.progress = 'Not sure the save went through (' .. why .. '): checking on the server...'
    local function unresolved(w)
        S.progress = nil
        M.save_draft_file()
        say('Save NOT confirmed: ' .. why .. '; the check failed too (' .. tostring(w) .. '). Your rows are kept. '
            .. 'Press Refresh and look at the list before you save again.', 'warn')
    end

    read_request({ 'list', snap.job }, function(items)
        local cands = {}
        for _, set in ipairs(parse_sets(items)) do
            if snap.num > 0 then
                if set.num == snap.num then
                    cands[#cands + 1] = set.num
                end
            elseif not snap.known[set.num] and set.name == snap.name and set.rules == #snap.rules
                and string.find(set.flags or '', 'o', 1, true) then
                cands[#cands + 1] = set.num
            end
        end

        table.sort(cands, function(a, b) return a > b end)
        local function try(i)
            if cands[i] == nil then
                S.progress = nil
                M.save_draft_file()
                say('Not saved (checked on the server: ' .. why .. '). Your rows are kept; press Save to try again.', false)
                return
            end

            fetch_set(cands[i], function(hdr, texts)
                if hdr and hdr.name == snap.name and same_list(normal(texts), snap.rules) then
                    S.progress = nil
                    saved(d, snap, hdr.num, hdr.rev, hdr.id)
                    say(string.format('Saved "%s" (confirmed by reading it back from the server).', tostring(hdr.name or d.name)))
                else
                    try(i + 1)
                end
            end, unresolved)
        end

        try(1)
    end, unresolved)
end

function M.save()
    if M.busy() then
        return busy_say()
    end

    local d = S.draft
    local why = M.check_draft(d, S.cat)
    if why then
        say('Not saved: ' .. why, false)
        return false
    end

    if d.readonly then
        say('This Gambit List cannot be changed here. Use Copy to make your own.', false)
        return false
    end

    local token = next_id()
    local lines, perr = M.pack(d, token)
    if not lines then
        say('Not saved: ' .. perr, false)
        return false
    end

    local snap = snapshot(d)
    local job
    job = {
        id = token, lines = lines,
        on_line = function(f, cur)
            if f[3] == 'ack' then
                if tonumber(f[4]) ~= cur.index then
                    return nil -- an answer to an earlier copy of another part: ignore it
                end

                if cur.index == #lines and #lines > 1 then
                    job.lost = true -- the last part, only acknowledged: the server lost the earlier parts
                    job.error = 'the server lost the unfinished save'
                    return 'fail'
                end

                S.progress = string.format('Saving... %s/%d', f[4], #lines)
                return 'next'
            elseif f[3] == 'ok' then
                job.result = { tonumber(f[4]), f[5], f[6] }
                return 'done'
            elseif f[3] == 'err' then
                job.code = f[4]
                job.error = f[5] or f[4] or 'error'
                return 'fail'
            end
        end,
        on_done = function()
            S.progress = nil
            saved(d, snap, job.result[1], job.result[2], job.result[3])
            say(string.format('Saved "%s" (server confirmed). Activate it for a mate, then press Activate Gambits Revamped.', tostring(d.name)))
            if d.moveId and d.id and S.moves then
                local fallback = S.movesFallback ~= nil
                d.moveId = nil
                if fallback then
                    M.load_moves(d)   -- the starting point had no movement: the job's movement gambits keep applying
                else
                    S.movesEdited, S.callsDirty = true, true
                    M.save_moves(d)   -- the movement lines of the starting point go with your copy
                end
            end
            if d.importMoves and d.id then
                local imp = d.importMoves
                d.importMoves = nil
                S.moves = {}
                for _, m in ipairs(imp.moves) do S.moves[#S.moves + 1] = m end
                for _, c in ipairs(imp.calls) do S.moves[#S.moves + 1] = c end
                S.movesEdited, S.callsDirty = #imp.moves > 0, #imp.calls > 0
                M.save_moves(d)
            end
        end,
        on_fail = function(failWhy, kind)
            if kind == 'unknown' or job.lost or job.code == 'stale' then
                M.verify_save(d, snap, failWhy) -- it may have been written: look before saying anything
                return
            end

            S.progress = nil
            M.save_draft_file()
            say('Not saved: ' .. failWhy .. '. Your rows are kept.', false)
        end,
    }
    S.progress = string.format('Saving... 0/%d', #lines)
    return M.enqueue(job)
end

function M.delete_set(num, rev)
    if M.busy() then
        return busy_say()
    end

    local token = next_id()
    local job
    local function deleted()
        say('Set deleted (server confirmed). A mate that used it goes back to its job Gambit List.')
        if S.draft and S.draft.num == num then
            S.draft = nil
        end

        local m = M.mate()
        if m then
            M.load_sets(m.job)
        end
    end

    job = {
        id = token, lines = { string.format('/say !gsq del %s %d %s', token, num, rev or '-') },
        on_line = function(f)
            if f[3] == 'ok' then
                return 'done'
            elseif f[3] == 'err' then
                job.error = f[5] or f[4]
                return 'fail'
            end
        end,
        on_done = deleted,
        on_fail = function(why, kind)
            if kind ~= 'unknown' then
                say('Not deleted: ' .. why, false)
                return
            end

            local job2 = S.sets[1] and S.sets[1].job or (M.mate() and M.mate().job)
            S.progress = 'Not sure the delete went through: checking on the server...'
            read_request({ 'list', job2 }, function(items)
                S.progress = nil
                for _, set in ipairs(parse_sets(items)) do
                    if set.num == num then
                        say('Not deleted (checked on the server: ' .. why .. ').', false)
                        return
                    end
                end

                deleted()
            end, function(w)
                S.progress = nil
                say('Delete NOT confirmed: ' .. why .. '; the check failed too (' .. tostring(w) .. '). Press Refresh.', 'warn')
            end)
        end,
    }
    return M.enqueue(job)
end

function M.check_set(slot, num)
    S.checks = {}
    read_request({ 'chk', tostring(slot), tostring(num) }, function(items, endFields)
        for _, f in ipairs(items) do
            if f[3] == 'chk' then
                S.checks[tonumber(f[4]) or 0] = f[5]
            end
        end

        local n = 0
        for _ in pairs(S.checks) do
            n = n + 1
        end

        -- (version 4) the levels it was checked at: the summoned mate's current ones, Level Sync included
        local m = M.mate()
        local at = ''
        local lvl, sub, subLvl = tonumber(endFields and endFields[5] or ''), endFields and endFields[6], tonumber(endFields and endFields[7] or '')
        if lvl then
            at = string.format(' (checked at %s\'s current level: %s %d%s%s)', m and m.name or 'the mate', m and m.job or '', lvl,
                (sub and sub ~= '-') and string.format(' / %s %d', sub, subLvl or 0) or '',
                (m and m.level and lvl < m.level) and ', Level Sync' or '')
        end

        say((n == 0 and 'Check: the mate can use every gambit now.' or ('Check: ' .. n .. ' gambit(s) left out for this mate now (see the rows).')) .. at)
    end, function(why, kind, job)
        if job and job.code == 'notout' then
            -- the server checks with the mate's current levels and sub job, so it must be summoned; the set was not judged
            local m = M.mate()
            local who = m and m.name or 'the squad mate'
            say(string.format('Summon %s before checking this Gambit List. (Check uses %s\'s current level and sub job; '
                .. 'this is not a problem in the set.)', who, who), 'warn')
            return
        end

        say('Check: ' .. why, false)
    end)
end

-- Assign: "!squad ruleset <slot> <num|off>" (no GSQ answer; setting a value twice is harmless), confirmed only by
-- reading the mate's chosen set back from the server.
function M.assign(slot, num)
    if M.busy() then
        return busy_say()
    end

    local want, rounds = num or 0, 0
    local what = num and (set_name_of(num) or 'that set') or 'its job Gambit List'
    local chipKey = 'assign:' .. tostring(slot)
    M.chip_set(chipKey, 'pending')   -- [Pending] next to the button in the frame of the press
    local assign_round
    local function readback()
        S.progress = 'Assigning: reading it back from the server...'
        M.read_mates(function(mates)
            local m = mate_by_slot(mates, slot)
            if m and m.chosen == want then
                S.progress = nil
                M.chip_set(chipKey, 'saved')
                say(string.format('%s now uses %s (server confirmed). Press Activate Gambits Revamped to call it again.', m.name, what))
            elseif rounds < 2 then
                assign_round()
            else
                S.progress = nil
                M.chip_set(chipKey, 'error')
                say(string.format('Not assigned: the server still shows %s for slot %d.', m and (m.chosen > 0 and (set_name_of(m.chosen) or 'another set')
                    or 'the job Gambit List') or 'no mate', slot), false)
            end
        end, function(why)
            S.progress = nil
            M.chip_set(chipKey, 'error')
            say('Assign NOT confirmed: ' .. why .. '. Press Refresh to see what the mate uses.', 'warn')
        end)
    end

    assign_round = function()
        rounds = rounds + 1
        S.progress = 'Assigning ' .. what .. '...'
        M.enqueue({
            id = 'assign', noreply = true, idempotent = true,
            lines = { string.format('/say !squad ruleset %d %s', slot, num and tostring(num) or 'off') },
            on_done = readback,
            on_fail = function(why, kind)
                if kind == 'unknown' then
                    readback() -- the server may have it anyway: look
                else
                    S.progress = nil
                    M.chip_set(chipKey, 'error')
                    say('Not assigned: ' .. why, false)
                end
            end,
        })
    end

    assign_round()
    return true
end

-- Apply ('!squad reapply') is gone (it must never be callable in Gambits mode; Squads then re-applies its own
-- Rule Set over the mate Gambits runs). Nothing in this addon sends it: M.enqueue refuses the line too. A new choice takes effect
-- with Activate Gambits Revamped (load, then dismiss and call when needed).
function M.apply()
    say('Apply is not available in Gambits. Press Activate Gambits Revamped instead.', 'warn')
    return false
end

local function names(list)
    local out = {}
    for _, m in ipairs(list) do
        out[#out + 1] = m.name
    end

    return table.concat(out, ', ')
end

-- the two Apply read-backs (sent off, then back); run from M.tick
local function apply_tick()
    local a = S.apply
    if a == nil or a.reading or now() < a.at or T.busy() then
        return
    end

    a.reading = true
    M.read_mates(function(mates)
        a.reading = false
        local still, missing = {}, {}
        for _, m in ipairs(a.out) do
            local cur = mate_by_slot(mates, m.slot)
            if cur and cur.out then
                still[#still + 1] = m
            else
                missing[#missing + 1] = m
            end
        end

        if a.phase == 1 then
            if #still == 0 then
                a.phase, a.at = 2, a.back
                S.progress = 'Applying: calling ' .. names(a.out) .. ' again...'
            else
                S.apply, S.progress = nil, nil
                say('Apply NOT confirmed: ' .. names(still) .. ' did not leave. Press Refresh before you try again.', 'warn')
            end
        elseif #missing == 0 then
            S.apply, S.progress = nil, nil
            say('Applied: ' .. names(a.out) .. ' called again with the chosen Gambit Lists (server confirmed).')
        elseif a.tries < 2 then
            a.tries, a.at = a.tries + 1, now() + 3.0
        else
            S.apply, S.progress = nil, nil
            say('Apply NOT confirmed: ' .. names(missing) .. ' sent off but not back yet. Press Refresh in a moment.', 'warn')
        end
    end, function(why)
        S.apply, S.progress = nil, nil
        say('Apply NOT confirmed: ' .. why .. '. Press Refresh.', 'warn')
    end)
end

-- Watches your job and your squad's jobs (every 15 seconds while the server is there). When you change job, the You row,
-- its presets and the job folder in the sheets follow it at once, with the squad's job folders next to it.
local function job_watch()
    if not S.server or S.mates == nil or T.busy() then return end
    local tNow = os.clock()
    if tNow - (S.jobWatchAt or 0) < 15 or S.setsReady == false then return end
    S.jobWatchAt = tNow
    local before = {}
    for _, m in ipairs(S.mates) do before[m.slot] = (m.job or '') .. '/' .. tostring(m.sub or '') end
    M.read_mates(function(mates)
        local changed, youChanged, pickedChanged = false, false, false
        for _, m in ipairs(mates) do
            if before[m.slot] ~= (m.job or '') .. '/' .. tostring(m.sub or '') then
                changed = true
                if m.slot == 0 then youChanged = true end
                if m.slot == S.mateSlot then pickedChanged = true end
                if S.sheet and S.sheet.open then
                    S.sheet.open['job-' .. tostring(m.job)] = true
                    if m.sub then S.sheet.open['job-' .. tostring(m.sub)] = true end
                end
            end
        end

        if not changed then return end
        -- a mate's job or sub job was changed in Squad: the picked mate's Rule Sets and choices are read again for the new job
        if pickedChanged and S.mateSlot ~= 0 then
            local mate = mate_by_slot(mates, S.mateSlot)
            if mate then
                S.selectedSet = nil
                if S.draft and not S.draft.dirty then S.draft = nil end
                M.load_sets(mate.job)
                M.load_catalog_for(mate)
                say(mate.name .. ' changed job: showing the ' .. tostring(mate.job) .. (mate.sub and ('/' .. mate.sub) or '') .. ' gambits.', true)
            end
        end

        if youChanged then
            local you = mate_by_slot(mates, 0)
            S.youJob = you and you.job
            if S.sheet and S.sheet.open and you then S.sheet.open['job-' .. you.job] = true end
            if S.mateSlot == 0 and you then
                S.selectedSet = nil
                M.load_sets(you.job)
                M.load_catalog_for(you)
                say('You changed job: showing your ' .. tostring(you.job) .. ' gambits.', true)
            elseif you then
                say('You changed job to ' .. tostring(you.job) .. '.', true)
            end
        end
    end, function() end)
end

function M.tick()
    T.tick()
    pcall(M.roster_tick)
    if M.gown and M.gown.tick then pcall(M.gown.tick) end
    apply_tick()
    if M.act_tick then pcall(M.act_tick) end
    if M.hold_tick then pcall(M.hold_tick) end
    pcall(job_watch)
    if M.flush_rules then pcall(M.flush_rules) end
end

-- ---------------------------------------------------------------- unsaved draft
local function draft_path()
    local root = api.root and api.root()
    return root and (root .. 'squad_draft.lua') or nil
end

function M.save_draft_file()
    local path = draft_path()
    if path and api.writefile and S.draft then
        api.writefile(path, S.draft, 'GambitsRevamped: a Squad Gambit List that was not saved on the server yet.')
    end
end

function M.load_draft()
    local path = draft_path()
    if not path then
        return
    end

    local chunk = loadfile(path)
    if chunk then
        local ok, d = pcall(chunk)
        if ok and type(d) == 'table' and type(d.rules) == 'table' then
            S.restorable = d
        end
    end
end

function M.delete_draft_file()
    local path = draft_path()
    if path then
        os.remove(path)
    end

    S.restorable = nil
end

-- unloading: keep unsaved edits for the next session
function M.on_unload()
    if S.draft and S.draft.dirty and not S.draft.readonly then
        M.save_draft_file()
    end
end

-- ---------------------------------------------------------------- readable names (what players see; the data keeps the ids)
-- Wording follows the Gambits v2 WHM prototype (dev/gambits-v2-prototype/rule_model.py) and the launcher's rule editor
-- (launcher_rules.py). Anything without an entry is shown as a tidied name ("SOME_NAME" -> "Some Name").
M.TARGET_LABELS = { SELF = 'Self', PARTY = 'Party member', TANK = 'Tank', CASTER = 'Mage', MELEE = 'Melee', RANGED = 'Ranged',
                    TOP_ENMITY = 'Ally with aggro', TARGET = 'Enemy (current target)', MASTER = 'Master (you)' }
-- what each target really means in the engine (gambits_container.cpp), shown as a tooltip
M.TARGET_HELP = {
    SELF = 'The squad mate itself.',
    PARTY = 'The first party member, in party order, that matches the conditions.',
    TANK = 'A party member whose main job is PLD or RUN.',
    CASTER = 'A party member whose main job is WHM, BLM, RDM, BRD, SMN, BLU, SCH, GEO or RUN.',
    MELEE = 'A party member whose main job is a melee job (WAR MNK THF PLD DRK BST SAM NIN DRG BLU PUP DNC RUN).',
    RANGED = 'A party member whose main job is RNG or COR.',
    TOP_ENMITY = 'The party member the enemy is attacking (highest enmity).',
    TARGET = 'The enemy the squad mate is fighting.',
    MASTER = 'You, the player.',
}
M.KIND_LABELS   = { family = 'Best of Family', spell = 'Specific Spell', ja = 'Job Ability', ranged = 'Ranged attack',
                    nuke = 'Best nuke (weakness)', burst = 'Magic burst' }
M.NEW_KINDS     = { 'family', 'spell', 'ja' }   -- offered for new rules (ranged/nuke/burst are kept in existing rules)

-- The condition builder (Target -> Conditions -> Action): a subject, a comparison and a value. Each pair is one engine
-- condition; nothing here is emulated. Conditions outside it (level, random, timer, ...) stay as they are in existing
-- rules and are shown with their own names.
M.SUBJECTS = {
    { key = 'ALWAYS',  label = 'Always',      ops = { { 'always', 'ALWAYS' } } },
    { key = 'HP',      label = 'HP',          ops = { { 'below', 'HPP_LT' }, { 'at least', 'HPP_GTE' } }, unit = '%', default = 50 },
    { key = 'MP',      label = 'MP',          ops = { { 'below', 'MPP_LT' }, { 'at least', 'MPP_GTE' } }, unit = '%', default = 50 },
    { key = 'TP',      label = 'TP',          ops = { { 'below', 'TP_LT' }, { 'at least', 'TP_GTE' } }, unit = 'TP', default = 1000 },
    { key = 'MISSING', label = 'Missing HP',  ops = { { 'at least', 'HP_MISSING' } }, unit = 'HP', default = 500 },
    { key = 'AGGRO',   label = 'Aggro',       ops = { { 'has it (the mate itself)', 'HAS_TOP_ENMITY' },
                                                      { 'does not have it', 'NOT_HAS_TOP_ENMITY' } } },
    { key = 'STATUS',  label = 'Status',      ops = { { 'has', 'STATUS' }, { 'is missing', 'NOT_STATUS' } } },
    { key = 'ENEMY',   label = 'Enemy',       ops = { { 'is casting a spell', 'CASTING_MA' }, { 'is readying a weapon skill', 'READYING_WS' },
                                                      { 'is readying a special move', 'READYING_MS' },
                                                      { 'is readying a job ability', 'READYING_JA' } }, enemyOnly = true },
}
M.SUBJECT_OF = {}   -- condition id -> subject, op index
for _, subj in ipairs(M.SUBJECTS) do
    for i, op in ipairs(subj.ops) do
        M.SUBJECT_OF[op[2]] = { subj = subj, op = i }
    end
end

-- Status effects offered first in the picker (any other effect can be typed; the server checks the name)
M.COMMON_EFFECTS = { 'PROTECT', 'SHELL', 'REGEN', 'HASTE', 'STONESKIN', 'BLINK', 'AQUAVEIL', 'REFRESH', 'RERAISE',
                     'POISON', 'PARALYSIS', 'BLINDNESS', 'SILENCE', 'PETRIFICATION', 'DISEASE', 'PLAGUE', 'CURSE_I',
                     'SLEEP_I', 'SLOW', 'WEIGHT', 'BIND', 'BIO', 'DIA', 'DOOM' }

-- condition id -> { label, unit } ; unit: '%', 'HP', 's' (seconds), '' (a plain number), 'effect', nil (no value)
M.COND_LABELS = {
    ALWAYS             = { 'Always' },
    HPP_LT             = { 'HP below', '%' },
    HPP_GTE            = { 'HP at least', '%' },
    MPP_LT             = { 'MP below', '%' },
    MPP_GTE            = { 'MP at least', '%' },
    TP_LT              = { 'TP below', '' },
    CASTING_DEBUFF     = { 'Casting a debuff' },
    CASTING_ELEMENT_MA = { 'Casting elemental magic' },
    CAST_ELE_MA_SELF   = { 'Casting elemental magic on itself' },
    CASTING_ELE_MA_AOE = { 'Casting area elemental magic' },
    NEED_ELE_BAREFFECT = { 'Needs an element bar-spell' },
    NO_SAMBA           = { 'No samba active' },
    NO_STORM           = { 'No storm active' },
    NO_MAX_RUNE        = { 'Runes not at maximum' },
    HAS_RUNES          = { 'Has runes' },
    TP_GTE             = { 'TP at least', '' },
    LVL_LT             = { 'Level below', '' },
    LVL_GTE            = { 'Level at least', '' },
    HP_MISSING         = { 'HP missing at least', 'HP' },
    RANDOM             = { 'Random chance', '%' },
    TIMER              = { 'Every', 's' },
    STATUS             = { 'Has effect', 'effect' },
    NOT_STATUS         = { 'Missing effect', 'effect' },
    HAS_TOP_ENMITY     = { 'Has the enemy\'s attention' },
    NOT_HAS_TOP_ENMITY = { 'Does not have the enemy\'s attention' },
    PT_HAS_TANK        = { 'Party has a tank' },
    NOT_PT_HAS_TANK    = { 'Party has no tank' },
    SC_AVAILABLE       = { 'A skillchain is open' },
    NOT_SC_AVAILABLE   = { 'No skillchain is open' },
    MB_AVAILABLE       = { 'A magic burst is possible' },
    LUNGE_MB_AVAILABLE = { 'A Lunge burst is possible' },
    READYING_WS        = { 'Readying a weapon skill' },
    READYING_MS        = { 'Readying a special move' },
    READYING_JA        = { 'Readying a job ability' },
    CASTING_MA         = { 'Casting a spell' },
}

local ROMAN = { I = true, II = true, III = true, IV = true, V = true, VI = true }

-- "CURE_II" -> "Cure II", "DIVINE_SEAL" -> "Divine Seal"
function M.pretty(name)
    if name == nil or name == '' then
        return ''
    end

    local words = {}
    for word in tostring(name):gmatch('[^_]+') do
        local upper = word:upper()
        words[#words + 1] = ROMAN[upper] and upper or (upper:sub(1, 1) .. upper:sub(2):lower())
    end

    return table.concat(words, ' ')
end

function M.target_label(id)
    return M.TARGET_LABELS[id or ''] or M.pretty(id)
end

function M.kind_label(id)
    return M.KIND_LABELS[id or ''] or M.pretty(id)
end

function M.cond_label(id)
    local l = M.COND_LABELS[id or '']
    return l and l[1] or M.pretty(id)
end

function M.cond_unit(id, cat)
    local l = M.COND_LABELS[id or '']
    if l then
        return l[2]
    end

    local c = cat and cat.conds and cat.conds[id or '']
    return c and (c.kind == 'e' and 'effect' or c.kind == 'r' and '' or nil) or nil
end

-- "HP below 50%", "Missing effect Protect", "Always"
function M.cond_text(id, arg, cat)
    if id == nil then
        return ''
    end

    local unit = M.cond_unit(id, cat)
    local label = M.cond_label(id)
    if unit == nil then
        return label
    elseif unit == 'effect' then
        return label .. ' ' .. (arg and arg ~= '' and M.pretty(arg) or '?')
    elseif unit == 's' then
        return label .. ' ' .. tostring(arg or '?') .. ' s'
    elseif unit == 'HP' then
        return label .. ' ' .. tostring(arg or '?') .. ' HP'
    end

    return label .. ' ' .. tostring(arg or '?') .. unit
end

function M.action_text(r)
    if r == nil or r.kind == nil then
        return '(no action)'
    end

    if not M.NAMED_KINDS[r.kind] then
        return M.kind_label(r.kind)
    end

    if r.name == nil or r.name == '' then
        return M.kind_label(r.kind) .. ': ?'
    end

    return r.kind == 'family' and ('Best of ' .. M.pretty(r.name)) or M.pretty(r.name)
end

-- One line for the rule list: "Party member: HP below 50% -> Best of Cure"
function M.rule_summary(r, cat)
    if r == nil then
        return ''
    end

    if r.opaque then
        return '(uses options this editor cannot show - kept unchanged, read-only)'
    end

    local when = M.cond_text(r.cond, r.arg, cat)
    if r.cond2 then
        when = when .. ' and ' .. M.cond_text(r.cond2, r.arg2, cat)
    end

    local text = string.format('%s: %s -> %s', M.target_label(r.target), when ~= '' and when or '(no condition)', M.action_text(r))
    if r.retry and r.retry ~= '' and tonumber(r.retry) and tonumber(r.retry) > 0 then
        text = text .. string.format(' (then waits %s s)', r.retry)
    end

    if r.level ~= nil then
        text = text .. string.format(' (from level %s)', r.level)
    end

    return text
end

-- A server reason with ids in it ("MARTYR needs level 75") as players read it ("Martyr needs level 75")
function M.readable(text)
    return (tostring(text or ''):gsub('%f[%w_]([A-Z][A-Z0-9_]+)%f[^%w_]', function(word)
        if #word >= 4 or word:find('_', 1, true) then
            return M.pretty(word)
        end
    end))
end

-- "Protect" / "protect" / "PROTECT" -> "PROTECT" (the id the server checks)
function M.effect_id(text)
    return (tostring(text or ''):upper():gsub('[^A-Z0-9]+', '_'):gsub('^_+', ''):gsub('_+$', ''))
end

-- ---------------------------------------------------------------- rule list operations (local, no server)
function M.new_rule()
    return { on = true, target = 'PARTY', cond = 'HPP_LT', arg = '50', kind = 'family', name = 'CURE' }
end

-- Each returns the new selected index
function M.add_rule(d, sel)
    if #d.rules >= M.MAX_RULES then
        return sel
    end

    local at = math.min((sel or #d.rules) + 1, #d.rules + 1)
    table.insert(d.rules, at, M.new_rule())
    d.dirty = true
    return at
end

function M.remove_rule(d, sel)
    if sel == nil or d.rules[sel] == nil then
        return sel
    end

    table.remove(d.rules, sel)
    d.dirty = true
    if #d.rules == 0 then
        return nil
    end

    return math.min(sel, #d.rules)
end

function M.move_rule(d, sel, delta)
    local to = (sel or 0) + delta
    if sel == nil or d.rules[sel] == nil or d.rules[to] == nil then
        return sel
    end

    d.rules[sel], d.rules[to] = d.rules[to], d.rules[sel]
    d.dirty = true
    return to
end

function M.toggle_rule(d, sel)
    local r = sel and d.rules[sel]
    if r then
        r.on = r.on == false
        d.dirty = true
    end

    return sel
end

-- ---------------------------------------------------------------- add / edit flow: history, row checks, snap-in, engine commands
-- Every change of the Rule Set goes through these (the buttons call them). The draft stays the truth for the Save path; when the
-- engine has the `!gown rule` commands (M.ruleCmds, /gambit rulecmds on) the same change is also queued as one command line.
M.ruleCmds = false   -- the older Squad Rule Set editor's own `!gown rule` lines (gr_rulecmd.lua grammar): off
-- Apply live (the engine rows panel, /gambit rulecmds on|off): Save sends the window's edits as the engine's rule commands
-- (core/server/gown_rules.lua) and the file; off = Save writes the file only. Default ON.
M.applyLive = true
local ridN = 0
local function ensure_rid(r)
    if r.rid == nil then
        ridN = ridN + 1
        r.rid = 'u' .. string.format('%x', ridN)
    end

    return r.rid
end

local function level_of(r)
    local m = M.mate()
    local list = r.kind == 'spell' and S.cat and S.cat.spells or r.kind == 'ja' and S.cat and S.cat.jas or nil
    for _, e in ipairs(list or {}) do
        if e.name == r.name then
            return e.level or 0, tonumber(e.sub and m and m.subLevel or m and m.level)
        end
    end

    return nil
end

-- what the row checks (gr_menu V.RULES: the human invariant and the level guard) need to know about the mate being edited
function M.rule_ctx()
    local m = M.mate() or {}
    local job = tostring(m.job or ''):upper()
    return { job = job, sub = m.sub and tostring(m.sub):upper() or nil, level = tonumber(m.level), scope = (m.slot or 0) == 0 and 'player' or 'mate',
             isTank = job == 'PLD' or job == 'RUN', levelOf = level_of }
end

-- the first blocking check this row fails (V3 the human invariant, V9 not learned at her level), or nil. No house rules.
function M.row_blocked(r)
    return Vm and Vm.blocked(r, M.rule_ctx()) or nil
end

local function hist_of(d)
    local m = M.mate()
    local key = tostring(m and m.slot) .. ':' .. tostring(d.num)
    if S.hist == nil or S.histKey ~= key then
        S.hist, S.histKey = Hist.new(), key
    end

    return S.hist
end

function M.history()
    return S.hist
end

local function mate_slot()
    local m = M.mate()
    return m and (m.slot or 0) or nil
end

local function rule_rev()
    local st = M.gown and M.gown.state and mate_slot() and M.gown.state(mate_slot())
    return st and st.rev or 0
end

local function send_lines(lines)
    if not (M.ruleCmds and M.gown and M.gown.send and lines) then
        return false
    end

    for _, line in ipairs(lines) do
        M.gown.send(line)
    end

    return #lines > 0
end

local function record(d, op, before, selBefore, selAfter, meta)
    if not Hist then return end
    S.ruleVer = (S.ruleVer or 0) + 1
    Hist.push(hist_of(d), { op = op, before = before, after = Hist.copy_rules(d.rules), selBefore = selBefore, selAfter = selAfter,
                            rid = meta and meta.rid, index = meta and meta.index, key = meta and meta.key }, now())
end

local function start_anim(kind, index)
    S.anim = { kind = kind, index = index, at = now() }
end

-- the slide of a row (pixels, time based) and the flash of a new row (0..1) for row i of the list
function M.anim_dy(i, rowH)
    local a = S.anim
    if not (a and Vm) then return 0, 0 end
    local elapsed = now() - a.at
    if (a.kind == 'add' and i > a.index) or (a.kind == 'del' and i >= a.index) then
        return Vm.slide(a.kind, elapsed, rowH, M.reduceMotion), 0
    end

    if a.kind == 'add' and i == a.index then return 0, Vm.flash(elapsed, M.reduceMotion) end
    return 0, 0
end

local function all_rids(d)
    for _, r in ipairs(d.rules) do ensure_rid(r) end
end

function M.op_add(d, sel)
    if Vm and Vm.full(#d.rules, M.MAX_RULES) then return sel end
    all_rids(d)
    local before, n, dirty = Hist and Hist.copy_rules(d.rules), #d.rules, d.dirty
    local at = M.add_rule(d, sel)
    if #d.rules == n then return sel end
    local r = d.rules[at]
    ensure_rid(r)
    if Hist then record(d, 'add', before, sel, at, { rid = r.rid, index = at }) end
    start_anim('add', at)
    if Cmd and send_lines(Cmd.add(mate_slot(), at >= #d.rules and 'end' or at, r, rule_rev())) then d.dirty = dirty end
    return at
end

function M.op_remove(d, sel)
    local r = sel and d.rules[sel]
    if not r then return sel end
    all_rids(d)
    local before, dirty = Hist and Hist.copy_rules(d.rules), d.dirty
    local at = M.remove_rule(d, sel)
    if Hist then record(d, 'del', before, sel, at, { rid = r.rid, index = sel }) end
    start_anim('del', sel)
    if Cmd and send_lines({ Cmd.del(mate_slot(), r.rid, rule_rev()) }) then d.dirty = dirty end
    return at
end

function M.op_move(d, sel, delta)
    local r = sel and d.rules[sel]
    if not r then return sel end
    all_rids(d)
    local before, dirty = Hist and Hist.copy_rules(d.rules), d.dirty
    local to = M.move_rule(d, sel, delta)
    if to == sel then return sel end
    if Hist then record(d, 'move', before, sel, to, { rid = r.rid, index = to }) end
    if Cmd and send_lines({ Cmd.move(mate_slot(), r.rid, delta < 0 and 'up' or 'down', rule_rev()) }) then d.dirty = dirty end
    return to
end

-- ON / OFF: only the human invariant or the level guard can stop a switch-on (the message says which); house rules never do
function M.op_toggle(d, sel)
    local r = sel and d.rules[sel]
    if not r then return sel end
    if r.on == false then
        local why = M.row_blocked({ on = true, target = r.target, cond = r.cond, cond2 = r.cond2, kind = r.kind, name = r.name, cid = r.cid })
        if why then
            say(why.message, false)
            return sel
        end
    end

    all_rids(d)
    local before, dirty = Hist and Hist.copy_rules(d.rules), d.dirty
    M.toggle_rule(d, sel)
    if Hist then record(d, 'toggle', before, sel, sel, { rid = r.rid, index = sel }) end
    if Cmd and send_lines({ Cmd.set(mate_slot(), r.rid, { { 'on', r.on == false and 0 or 1 } }, rule_rev()) }) then d.dirty = dirty end
    return sel
end

function M.op_dup(d, sel)
    local r = sel and d.rules[sel]
    if not (r and Hist) or #d.rules >= M.MAX_RULES then return sel end
    all_rids(d)
    local before, dirty = Hist.copy_rules(d.rules), d.dirty
    local copy = Hist.copy_rule(r)
    copy.rid = nil
    ensure_rid(copy)
    table.insert(d.rules, sel + 1, copy)
    d.dirty = true
    record(d, 'dup', before, sel, sel + 1, { rid = copy.rid, index = sel + 1 })
    start_anim('add', sel + 1)
    if Cmd and send_lines({ Cmd.dup(mate_slot(), r.rid, rule_rev()) }) then d.dirty = dirty end
    return sel + 1
end

-- a control changed the selected rule (called by the editor when its encoded form differs): one history entry, and the debounced set
function M.rule_changed(d, r, beforeText)
    if not Hist then return end
    all_rids(d)
    local old = M.decode_rule(beforeText)
    if not old then return end
    old.rid = r.rid
    local before = Hist.copy_rules(d.rules)
    for i, x in ipairs(d.rules) do
        if x == r then before[i] = old end
    end

    record(d, 'set', before, S.sel, S.sel, { rid = r.rid, index = S.sel, key = 'set:' .. tostring(r.rid) })
    if Cmd and M.ruleCmds then
        local pairs_ = Cmd.diff(old, r)
        if pairs_ and #pairs_ > 0 then
            S.rulePending = S.rulePending or {}
            Cmd.hold(S.rulePending, mate_slot(), r.rid, pairs_, now())
        end
    end
end

-- debounce: a held stepper is sent once, 400 ms after the last change (the tick calls this; with nothing pending it does nothing)
function M.flush_rules()
    if not (S.rulePending and #S.rulePending > 0 and Cmd) then return end
    send_lines(Cmd.due(S.rulePending, now(), rule_rev()))
end

local function restore(d, rules, sel)
    d.rules = Hist.copy_rules(rules)
    d.dirty = true
    S.sel, S.checks = sel, {}
    S.ruleVer = (S.ruleVer or 0) + 1
end

-- the lines of the inverse (undo) or the repeat (redo) of one entry, for the engine
local function entry_lines(e, undo)
    local slot, rev = mate_slot(), rule_rev()
    local from, to = undo and e.after or e.before, undo and e.before or e.after
    local function find(list, rid)
        for i, r in ipairs(list) do
            if r.rid == rid then return i, r end
        end
    end

    local _, fr = find(from, e.rid)
    local ti, tr = find(to, e.rid)
    if e.op == 'add' or e.op == 'dup' or e.op == 'del' then
        if fr and not tr then return { Cmd.del(slot, e.rid, rev) } end
        if tr and not fr then return Cmd.add(slot, ti, tr, rev) end
    elseif e.op == 'set' or e.op == 'toggle' then
        local pairs_ = fr and tr and Cmd.diff(fr, tr)
        if pairs_ and #pairs_ > 0 then return { Cmd.set(slot, e.rid, pairs_, rev) } end
    elseif e.op == 'move' and ti then
        return { Cmd.move(slot, e.rid, ti, rev) }
    end

    return nil
end

function M.undo(d)
    local h = Hist and d and hist_of(d)
    local e = h and Hist.undo(h)
    if not e then return false end
    restore(d, e.before, e.selBefore)
    if Cmd and M.ruleCmds then send_lines(entry_lines(e, true)) end
    return true
end

function M.redo(d)
    local h = Hist and d and hist_of(d)
    local e = h and Hist.redo(h)
    if not e then return false end
    restore(d, e.after, e.selAfter)
    if Cmd and M.ruleCmds then send_lines(entry_lines(e, false)) end
    return true
end

-- ---------------------------------------------------------------- theme
-- the shared drawing kit (core/shared/xikit): the helpers of this window are the kit's, one source for every window of the product
local function kit(name)
    local ok, mod = pcall(require, 'xikit.' .. name)
    if ok and type(mod) == 'table' then return mod end
    local base = (type(addon) == 'table' and type(addon.path) == 'string') and addon.path or ''
    local ok2, mod2 = pcall(dofile, base .. 'xikit/' .. name .. '.lua')
    if ok2 and type(mod2) == 'table' then return mod2 end
    error('GambitsRevamped: xikit/' .. name .. '.lua could not be loaded: ' .. tostring(ok2 and 'not a module' or mod2))
end

-- The palettes are the kit's (xikit/xk_ui_theme.lua, one table for Gambits and Squads, so a colour change cannot drift between the
-- two windows). GambitsRevamped owns its whole window, so the theme applies to all of it (GambitsRevamped.lua pushes the window
-- colours from M.theme). Classic is the default.
local KT = kit('xk_ui_theme')
local times = KT.times
M.THEMES, M.THEME_ORDER, M.THEME_NAMES = KT.THEMES, KT.THEME_ORDER, KT.THEME_NAMES
M.theme, M.themeName = M.THEMES.classic, 'classic'
M.times = times

-- selects a theme by name (anything unknown: Classic); returns the name used
function M.set_theme(name)
    if name and not M.THEMES[name] and tostring(name):match('^custom_') then
        M.pendingTheme = name -- an imported theme: applied once the theme files are read (M.load_theme_files)
    end

    name = M.THEMES[name or ''] and name or 'classic'
    M.theme, M.themeName = M.THEMES[name], name
    return name
end

-- ---------------------------------------------------------------- UI (ImGui, drawn inside the GambitsRevamped window)
local function imgui()
    return api.imgui
end

M.kit = {
    draw = kit('xk_ui_draw'), jobicon = kit('xk_ui_jobicon'), header = kit('xk_ui_header'), party = kit('xk_ui_party'), strip = kit('xk_ui_strip'),
    motion = kit('xk_motion'), panes = kit('xk_ui_panes'), banner = kit('xk_ui_banner'), widgets = kit('xk_ui_widgets'), rows = kit('xk_ui_rows'), toolbar = kit('xk_ui_toolbar'),
}
-- the row slide and the new-row flash of the list editor take their lengths from the one motion system
if Vm and Vm.DURATION then Vm.DURATION.add, Vm.DURATION.flash = M.kit.motion.FAST, M.kit.motion.LINE end
local U0 = M.kit.draw.new({
    imgui = imgui, theme = function() return M.theme end, s = function(px) return api.s and api.s(px) or px end,
    pc = function(text) return M.pc(text) end,
    hover = function(text) S.hoverHelp = { text = text, at = now() } end,   -- the help bar says it too (FFXII's '?' line)
    density = function() return M.density and M.density() end,
    available = function() return api.available and api.available() end,
})
local screen_pos, s, with_colors, scoped, child = U0.screen_pos, U0.s, U0.with_colors, U0.scoped, U0.child
local colored, heading, note, button, same, width = U0.colored, U0.heading, U0.note, U0.button, U0.same, U0.width
local available, tooltip, available_h, wrapped, same_if_fits = U0.available, U0.tooltip, U0.available_h, U0.wrapped, U0.same_if_fits
local label_text, combo, u32, pill, bar = U0.label_text, U0.combo, U0.u32, U0.pill, U0.bar
local otext, fit_px, hand, option_row = U0.otext, U0.fit_px, U0.hand, U0.option_row
text_w = U0.text_w
local JobIcon = M.kit.jobicon.new({
    install = function() return AshitaCore:GetInstallPath() end, self_dir = 'GambitsRevamped',
    exists = function(path) return ashita.fs.exists(path) end, imgui = imgui,
})
local job_icon, draw_icon = JobIcon.icon, JobIcon.draw
M.with_colors = with_colors

-- the chip of `key` right after the control just drawn (nothing when there is none); `below` puts it on its own line
function M.chip_after(key, below)
    local kind = M.chip_get(key)
    if not kind then return end
    if not below then same(s(8)) end
    M.kit.rows.chip(U0, M.theme, kind)
end

function M.pc(text)
    text = tostring(text or '')
    if M.noPercent then
        return (text:gsub('%%', ' pct'))
    end

    return text
end

-- the help bar (the '?' strip above the gambit area): the hovered thing first, else the default of the list on screen
function M.set_help(text)
    if text and text ~= '' then S.hoverHelp = { text = tostring(text), at = now() } end
end
function M.set_help_default(text, who)
    S.engHelp = S.engHelp or {}
    S.engHelp.text, S.engHelp.who, S.engHelp.at = text, who or S.engHelp.who, now()
end

M.available_h = available_h

M.same_if_fits = same_if_fits

local function text_field(id, value, size)
    local buf = { value or '' }
    imgui().InputText(id, buf, size or 32)
    return buf[1]
end

-- a whole number field that keeps exactly what the player typed: nothing is clamped or replaced; the value changes
-- only when the player changes it (a value out of range is shown in red and blocks Save, M.check_draft)
local function int_input(id, value)
    local g = imgui()
    if g.InputInt then
        local buf = { tonumber(value) or 0 }
        if g.InputInt(id, buf) then
            local n = tonumber(buf[1])
            if n ~= nil then
                return string.format('%d', math.floor(n))
            end
        end

        return value
    end

    local typed = text_field(id, value or '', 8)
    if typed ~= (value or '') and string.match(typed, '^%-?%d*$') then
        return typed
    end

    return value
end

-- ---------------------------------------------------------------- edits without ImGui (the window calls these; tests too)
local function cond_keys(slot)
    if slot == 2 then
        return 'cond2', 'arg2'
    end

    return 'cond', 'arg'
end

-- Sets condition slot 1 or 2 (cond nil clears slot 2). Changing only the comparison (HP below -> HP at least) keeps the
-- value exactly; another subject starts from its default value (a status effect is left to choose).
function M.set_condition(r, slot, cond, cat)
    local ck, ak = cond_keys(slot)
    if cond == nil then
        if slot == 2 then
            r.cond2, r.arg2 = nil, nil
        end

        return
    end

    local old = r[ck]
    if old == cond then
        return
    end

    r[ck] = cond
    local so, sn = old and M.SUBJECT_OF[old], M.SUBJECT_OF[cond]
    if so and sn and so.subj == sn.subj then
        return
    end

    local spec = cat and cat.conds and cat.conds[cond]
    if spec and spec.kind == 'r' then
        local v = sn and sn.subj.default or spec.lo
        r[ak] = string.format('%d', math.max(spec.lo, math.min(spec.hi, v)))
    else
        r[ak] = nil
    end
end

-- Sets the action kind (and name); another kind clears the name, a kind without a name has none
function M.set_action(r, kind, name)
    if kind ~= r.kind then
        r.kind, r.name = kind, nil
    end

    if M.NAMED_KINDS[kind] then
        r.name = name or r.name
    else
        r.name = nil
    end
end

-- the subjects the builder offers for a slot: only those whose engine conditions the server's catalog reports
function M.subjects_for(slot, target, cat)
    local out = {}
    for _, subj in ipairs(M.SUBJECTS) do
        local reported = true
        for _, op in ipairs(subj.ops) do
            reported = reported and cat and cat.conds and cat.conds[op[2]] ~= nil
        end

        if reported and not (subj.key == 'ALWAYS' and slot == 2) and not (subj.enemyOnly and target ~= 'TARGET') then
            out[#out + 1] = subj
        end
    end

    return out
end

-- a number is a stepper, never a text box: [-] 50 [+] (held buttons repeat; the step and the range come from the vocabulary entry)
local specCache = {}
local function cond_spec(cond, spec)
    local c = specCache[cond]
    if c and c.min == spec.lo and c.max == spec.hi then return c end
    local entry = Vm and Vm.entry_of('cond', nil, cond)
    local arg = entry and entry.args and entry.args[1]
    c = { min = spec.lo, max = spec.hi, step = arg and arg.step or 1, default = arg and arg.default or spec.lo }
    specCache[cond] = c
    return c
end

local function stepper(id, value, spec)
    local g = imgui()
    local out = value
    local repeating = g.PushButtonRepeat ~= nil and g.PopButtonRepeat ~= nil
    if repeating then g.PushButtonRepeat(true) end
    if button('-' .. id .. 'dn', s(26)) then out = Vm.step(spec, value, -1) end
    same(s(3))
    colored(M.theme.text, string.format('%5s', tostring(value or '?')))
    same(s(3))
    if button('+' .. id .. 'up', s(26)) then out = Vm.step(spec, value, 1) end
    if repeating then g.PopButtonRepeat() end
    return out
end

-- one condition slot: subject, comparison, value
local function condition_editor(r, slot, cat, labelW)
    local g = imgui()
    local ck, ak = cond_keys(slot)
    local cond = r[ck]
    local info = cond and M.SUBJECT_OF[cond]
    local subjects = M.subjects_for(slot, r.target, cat)
    local keys, byKey = {}, {}
    if slot == 2 then
        keys[1] = 'NONE'
    end

    for _, subj in ipairs(subjects) do
        keys[#keys + 1] = subj.key
        byKey[subj.key] = subj
    end

    local current = cond == nil and 'NONE' or (info and info.subj.key) or 'OTHER'
    if info and byKey[current] == nil then
        byKey[current] = info.subj -- (an Enemy condition with another target: shown, flagged by the check)
    end

    width(s(130))
    local picked = combo('##gr-subj' .. slot, current, keys, function(v)
        if v == 'NONE' then
            return '(nothing else)'
        elseif v == 'OTHER' then
            return M.cond_label(cond)
        end

        return byKey[v] and byKey[v].label or v
    end)
    if picked ~= current then
        if picked == 'NONE' then
            M.set_condition(r, 2, nil, cat)
        elseif byKey[picked] then
            M.set_condition(r, slot, byKey[picked].ops[1][2], cat)
        end

        cond = r[ck]
        info = cond and M.SUBJECT_OF[cond]
    end

    if cond == nil then
        return
    end

    if info and #info.subj.ops > 1 then
        same_if_fits(s(190), labelW)
        width(s(190))
        local idx = {}
        for i = 1, #info.subj.ops do
            idx[i] = i
        end

        local op = combo('##gr-op' .. slot, info.op, idx, function(i) return info.subj.ops[i][1] end)
        if op ~= info.op then
            M.set_condition(r, slot, info.subj.ops[op][2], cat)
            cond = r[ck]
        end
    end

    local spec = cat.conds[cond]
    if spec and spec.kind == 'r' then
        same_if_fits(s(150), labelW)
        if Vm then
            r[ak] = stepper('##gr-val' .. slot, r[ak], cond_spec(cond, spec))
            tooltip(string.format('%d to %d. Press - or + (hold to repeat).', spec.lo, spec.hi))
        else
            width(s(110))
            r[ak] = int_input('##gr-val' .. slot, r[ak])
            tooltip(string.format('A whole number, %d to %d. Kept exactly as you type it.', spec.lo, spec.hi))
        end
        local unit = M.cond_unit(cond, cat)
        if unit and unit ~= '' and unit ~= 'effect' then
            same(s(3))
            g.Text(unit)
        end

        local n = tonumber(r[ak] or '')
        if n == nil or n < spec.lo or n > spec.hi or n ~= math.floor(n) then
            same()
            colored(M.theme.bad, string.format('(%d-%d)', spec.lo, spec.hi))
        end
    elseif spec and spec.kind == 'e' then
        same_if_fits(s(170), labelW)
        width(s(170))
        local list = {}
        for _, e in ipairs(M.COMMON_EFFECTS) do
            list[#list + 1] = e
        end

        local chosen = combo('##gr-eff' .. slot, r[ak], list, function(v) return v and M.pretty(v) or '(choose)' end)
        if chosen ~= r[ak] then
            r[ak] = chosen
        end

        same_if_fits(s(130), labelW)
        width(s(130))
        local shown = r[ak] and M.pretty(r[ak]) or ''
        local typed = text_field('##gr-efftype' .. slot, shown, 32)
        if typed ~= shown then
            r[ak] = typed ~= '' and M.effect_id(typed) or nil
        end

        tooltip('Pick a common effect, or type any status effect (the server checks the name).')
    end

    if M.ENEMY_CONDS[cond] and r.target ~= 'TARGET' then
        same_if_fits(s(180), labelW)
        colored(M.theme.bad, '(needs the target Enemy)')
    end
end

-- A readable tooltip for a spell or job ability choice: its level, and whether it comes from the sub job
local function choice_tip(e, mate)
    if e == nil then
        return nil
    end

    local who = mate and mate.name or 'The mate'
    if e.sub then
        return string.format('%s: from the sub job%s, level %d.', M.pretty(e.name), mate and mate.sub and (' (' .. mate.sub .. ')') or '',
            e.level or 0)
    end

    return string.format('%s: %s level %d.%s', M.pretty(e.name), mate and mate.job or 'main job', e.level or 0,
        e.confirmed == false and (' Not confirmed for ' .. who .. ' (not learned yet, or blue magic).') or '')
end
M.choice_tip = choice_tip

-- The Specific Spell choices for a mate, one alphabetical list without duplicates, names only (levels in the tooltip).
-- Version 4 server (catm): exactly the spells the server says the mate has (its main and sub job at their levels, the
-- same rules a call uses), Trust spells left out once more. Older server (cat): the job's spells without Trust spells,
-- main-job ones up to the mate's level; the sub job's level is not known then, so its spells are kept up to the main
-- level and the server decides. Returns { { name, level, sub, label } ... }.
function M.spell_choices(cat, mate)
    local out, seen = {}, {}
    local exact = cat and cat.perMate == true
    local maxLevel = (not exact) and mate and tonumber(mate.level) or nil
    for _, sp in ipairs(cat and cat.spells or {}) do
        local name = sp.name
        if name and not (M.TRUSTS and M.TRUSTS[name]) and (maxLevel == nil or (sp.level or 0) <= maxLevel) then
            local prev = seen[name]
            if prev == nil or (prev.sub and not sp.sub) then
                local entry = { name = name, level = sp.level or 0, sub = sp.sub == true, label = M.pretty(name) }
                if prev then
                    for i, e in ipairs(out) do
                        if e == prev then
                            out[i] = entry
                        end
                    end
                else
                    out[#out + 1] = entry
                end

                seen[name] = entry
            end
        end
    end

    table.sort(out, function(a, b)
        if a.label ~= b.label then
            return a.label < b.label
        end

        return a.name < b.name
    end)
    return out
end

-- The Job Ability choices: version 4 (catm) = exactly the abilities the server's U13 rules allow the mate; older
-- servers = the job's list as it comes. Names only, one alphabetical list.
function M.ja_choices(cat, mate)
    local out, seen = {}, {}
    for _, ja in ipairs(cat and cat.jas or {}) do
        if ja.name and not seen[ja.name] then
            seen[ja.name] = true
            out[#out + 1] = { name = ja.name, level = ja.level or 0, sub = ja.sub == true, label = M.pretty(ja.name) }
        end
    end

    table.sort(out, function(a, b) return a.label < b.label end)
    return out
end

local function in_list(list, name)
    for _, e in ipairs(list) do
        if e.name == name then
            return e
        end
    end

    return nil
end

-- Why a saved spell or job ability is not among the mate's choices now (nil when it is): it is kept as it is, never
-- changed; the server decides when the mate is called
function M.action_note(r, cat, mate)
    if r.name == nil or (r.kind ~= 'spell' and r.kind ~= 'ja') then
        return nil
    end

    local who = mate and mate.name or 'the mate'
    local list = r.kind == 'spell' and M.spell_choices(cat, mate) or M.ja_choices(cat, mate)
    local e = in_list(list, r.name)
    if e then
        if e.sub and not (cat and cat.perMate) then
            return string.format('%s uses this with its sub job: the server checks the sub job\'s level.', who:gsub('^%l', string.upper))
        end

        return nil
    end

    if r.kind == 'spell' and M.TRUSTS and M.TRUSTS[r.name] then
        return M.pretty(r.name) .. ' is a Trust spell, not a squad action. It is kept as saved; the server decides.'
    end

    for _, u in ipairs(cat and cat.unconfirmed or {}) do
        if r.kind == 'spell' and u.name == r.name then
            return string.format('%s\'s jobs and levels allow %s, but it is not confirmed (not learned yet, or blue magic). '
                .. 'It is kept as saved; the server decides when %s is called.', who, M.pretty(r.name), who)
        end
    end

    return string.format('%s is not in %s\'s %s now (job, level%s). It is kept as saved; the server decides when %s is called.',
        M.pretty(r.name), who, r.kind == 'spell' and 'spell list' or 'job abilities',
        r.kind == 'ja' and ', main job only or merit' or '', who)
end

-- (kept for the earlier callers and tests)
function M.spell_note(r, cat, mate)
    if r.kind ~= 'spell' then
        return nil
    end

    return M.action_note(r, cat, mate)
end

-- the action's name: spell family, specific spell or job ability, from the server's catalog (names only; details in
-- the tooltip)
local function name_picker(r, cat)
    if not M.NAMED_KINDS[r.kind] then
        return
    end

    local mate = M.mate()
    same_if_fits(s(260), s(100))
    width(s(260))
    local choices, info = {}, {}
    if r.kind == 'family' then
        -- only the families this mate can cast, from its main job and its sub job at their levels (a family counts when one of the
        -- mate's spells is it or one of its tiers: CURE, CURE_II ...); the family already in the rule stays; if nothing matches, the whole list
        local mine = {}
        for _, e in ipairs(M.spell_choices(cat, mate)) do mine[#mine + 1] = e.name end
        local function castable(fam)
            for _, n in ipairs(mine) do
                if n == fam or n:sub(1, #fam + 1) == fam .. '_' then return true end
            end
            return false
        end
        for _, item in ipairs(cat.families or {}) do
            if item == r.name or castable(item) then choices[#choices + 1] = item end
        end
        if #choices <= 1 then
            choices = {}
            for _, item in ipairs(cat.families or {}) do choices[#choices + 1] = item end
        end
    else
        for _, e in ipairs(r.kind == 'spell' and M.spell_choices(cat, mate) or M.ja_choices(cat, mate)) do
            choices[#choices + 1] = e.name
            info[e.name] = e
        end
    end

    -- (a saved name that is not in the list stays selected and unchanged until the player picks another one)
    r.name = combo('##gr-name', r.name, choices, function(v)
        local it = info[v or '']
        return it and it.label or (v and M.pretty(v) or '(choose)')
    end, function(v) return choice_tip(info[v or ''], mate) end)
    tooltip(choice_tip(info[r.name or ''], mate) or (r.name and M.pretty(r.name)) or 'Choose one.')

    -- spells the mate's jobs allow but the server cannot confirm: shown, not offered
    if r.kind == 'spell' and cat.perMate and #(cat.unconfirmed or {}) > 0 then
        local listed = {}
        for _, u in ipairs(cat.unconfirmed) do
            listed[#listed + 1] = M.pretty(u.name)
        end

        same_if_fits(s(160), s(100))
        note(string.format('(%d more not confirmed)', #listed))
        tooltip('Allowed by ' .. (mate and mate.name or 'the mate') .. '\'s jobs and levels, but not confirmed - not learned yet '
            .. '(spells from scrolls), or blue magic set when called. Not offered:\n' .. table.concat(listed, ', '))
    end
end
-- ---------------------------------------------------------------- generated menus (gr_menu.lua) for the Selected rule strip
-- The menu of a stage is built when its list is opened, from the vocabulary data and the catalog the server sent, and kept until the
-- mate, level, catalog, target or the engine commands change. Nothing here is drawn from a table written by hand.
local menuCache = {}
M.menuBuilds = 0
local function menu_for(stage, r, cat)
    local m = M.mate() or {}
    local tl = r and r.target
    local c = menuCache[stage]
    if c and c.cat == cat and c.job == m.job and c.level == m.level and c.sub == m.sub and c.subLevel == m.subLevel and c.rc == M.ruleCmds
        and c.tl == tl and c.slot == m.slot then
        return c.menu
    end

    local ctx = { job = m.job and tostring(m.job):upper(), level = tonumber(m.level), sub = m.sub, subLevel = tonumber(m.subLevel), cat = cat,
                  scope = (m.slot or 0) == 0 and 'player' or 'mate', targetLegacy = tl, targetKind = tl and Vm.kind_of_legacy(tl),
                  ruleCmds = M.ruleCmds, showPlanned = M.showPlanned }
    if stage == 'action' then
        ctx.spells, ctx.jas = M.spell_choices(cat, m), M.ja_choices(cat, m)
    end

    M.menuBuilds = M.menuBuilds + 1
    menuCache[stage] = { cat = cat, job = m.job, level = m.level, sub = m.sub, subLevel = m.subLevel, rc = M.ruleCmds, tl = tl, slot = m.slot,
                         menu = Vm.build(stage, ctx) }
    return menuCache[stage].menu
end

local GROUP_COLOR = { foe = 'foe', ally = 'ally' }
local function group_color(id)
    local key = GROUP_COLOR[id]
    if key then return M.theme[key] or M.theme.text end
    return id == 'self' and M.theme.gold or M.theme.secondary
end

-- an engine-only entry (no form in the Rule Set save path) is kept on the row as its canonical text
local function apply_engine(r, stage, e)
    local t, c, c2, a = Cmd.canon(r)
    local canon = r.canon or { t = t, c = c, c2 = c2, a = a }
    if stage == 'target' then canon.t = e.id elseif stage == 'cond' then canon.c = e.id else canon.a = e.id end
    r.canon = canon
end

-- one menu: groups with their short list, `more (n)` opening the rest inline, LOCKED (n) at the end
local function draw_menu(menu, pick)
    local g = imgui()
    local flags = rawget(_G, 'ImGuiSelectableFlags_DontClosePopups') or 1
    S.menuMore = S.menuMore or {}
    local function entry(e, color)
        with_colors({ { 'ImGuiCol_Text', color } }, function()
            if g.Selectable(e.label .. '##m-' .. tostring(e.id) .. tostring(e.legacy or ''), false) then pick(e) end
        end)
        if e.hint then
            same(s(8))
            colored(M.theme.muted, e.hint)
        end
    end

    for _, grp in ipairs(menu.groups) do
        local color = grp.color and group_color(grp.color) or M.theme.secondary
        colored(color, grp.label)
        for _, e in ipairs(grp.entries) do entry(e, color == M.theme.secondary and M.theme.text or color) end
        if #grp.more > 0 then
            if g.Selectable(string.format('more (%d)##more-%s', #grp.more, grp.id), false, flags) then
                S.menuMore[grp.id] = not S.menuMore[grp.id]
            end

            if S.menuMore[grp.id] then
                for _, e in ipairs(grp.more) do entry(e, color == M.theme.secondary and M.theme.text or color) end
            end
        end
    end

    if menu.locked and #menu.locked > 0 then
        if g.Selectable(string.format('LOCKED (%d)##locked', #menu.locked), false, flags) then S.menuMore.locked = not S.menuMore.locked end
        if S.menuMore.locked then
            for _, e in ipairs(menu.locked) do colored(M.theme.muted, e.label .. '   ' .. tostring(e.hint)) end
        end
    end
end

-- Target: FOE (red), ALLY (blue), SELF (yellow). Returns the target id of the row.
local function target_menu(r, cat)
    local g = imgui()
    local current = r.target
    if not g.BeginCombo then return current end
    if g.BeginCombo('##gr-target', M.target_label(current)) then
        scoped(nil, function() g.EndCombo() end, function()
            draw_menu(menu_for('target', r, cat), function(e)
                if e.legacy then current = e.legacy else apply_engine(r, 'target', e) end
            end)
        end)
    end

    return current
end

-- Action: one list of what this mate can do to this target (job, level and learned spells from the server's catalog). false: not drawn.
local function action_menu(r, cat)
    local g = imgui()
    if not (Vm and g.BeginCombo) then return false end
    width(s(260))
    if g.BeginCombo('##gr-action', r.kind and M.action_text(r) or '(choose)') then
        scoped(nil, function() g.EndCombo() end, function()
            draw_menu(menu_for('action', r, cat), function(e)
                if e.engine then apply_engine(r, 'action', e) else M.set_action(r, e.kind, e.name) end
            end)
        end)
    end

    return true
end

-- under the strip: the sentence of the rule, the checks it fails (human invariant, level), Undo / Redo / Duplicate, the inline delete confirm
local NOTE_L = { target_label = function(id) return M.target_label(id) end, cond_text = function(id, arg) return M.cond_text(id, arg, S.cat) end,
                 action_text = function(r) return M.action_text(r) end }
local function rule_notes(d, r, readonly)
    if not Vm then return end
    local v = S.val
    if not v or v.rule ~= r or v.ver ~= S.ruleVer then
        v = { rule = r, ver = S.ruleVer, text = Vm.sentence(r, NOTE_L, M.mate()), msgs = Vm.validate(r, M.rule_ctx()) }
        S.val = v
    end

    wrapped(M.theme.secondary, v.text)
    for _, m in ipairs(v.msgs) do
        wrapped(m.severity == 'block' and M.theme.bad or M.theme.gold, m.message)
    end

    local full = Vm.full(#d.rules, M.MAX_RULES)
    if full then wrapped(M.theme.gold, full) end
    if readonly or not Hist then return end
    local h = hist_of(d)
    if button('Undo##gr-undo', s(64)) and Hist.can_undo(h) then M.undo(d) end
    tooltip(string.format('Take back the last change (%d to undo).', #h.undo))
    same()
    if button('Redo##gr-redo', s(64)) and Hist.can_redo(h) then M.redo(d) end
    tooltip(string.format('Put back what was taken back (%d to redo).', #h.redo))
    same()
    if button('Duplicate##gr-dup', s(90)) then S.sel = M.op_dup(d, S.sel) end
    tooltip('Copy this gambit just below it.')
    local c = S.confirmDel
    if c and (c.sel ~= S.sel or now() - c.at > 4) then
        S.confirmDel, c = nil, nil
    end

    if c then
        same()
        colored(M.theme.bad, 'Delete?')
        same(s(4))
        if button('Yes##gr-del-yes', s(44)) then
            S.sel, S.checks, S.confirmDel = M.op_remove(d, S.sel), {}, nil
        end

        same(s(4))
        if button('No##gr-del-no', s(44)) then S.confirmDel = nil end
    end
end

-- The selected rule: Target -> Conditions -> Action (edits go straight into the draft; nothing is sent)
local function rule_editor(d, r, cat, readonly)
    local g = imgui()
    local labelW = s(100)
    local function label(text)
        -- the label, vertically centred on its control, then the control at a fixed x position (one aligned column)
        label_text(text)
        g.SameLine(labelW)
    end

    local why = M.protected(r, cat)
    if why then
        colored(M.theme.bad, 'This gambit cannot be changed here: ' .. why .. '. It is kept exactly as it is.')
        note('You can still switch it on or off and move it.')
        return
    end

    local disabled = readonly and g.BeginDisabled ~= nil
    if disabled then
        g.BeginDisabled(true)
    end

    local before = M.encode_rule(r)
    scoped(nil, function() if disabled then g.EndDisabled() end end, function()

    label('Target')
    width(s(210))
    local targets = {}
    for _, t in ipairs(cat.targets) do
        targets[#targets + 1] = t
    end

    r.target = Vm and target_menu(r, cat) or combo('##gr-target', r.target, targets, M.target_label)
    tooltip(M.TARGET_HELP[r.target or ''] or 'Who the gambit is about.')

    label('Condition')
    condition_editor(r, 1, cat, labelW)
    if S.advanced or (r.cond2 ~= nil and r.cond2 ~= '') then
        label('And')
        condition_editor(r, 2, cat, labelW)
    end

    label('Action')
    local menuOk = action_menu(r, cat)
    if not menuOk then
    width(s(160))
    local kinds = {}
    for _, k in ipairs(M.NEW_KINDS) do
        kinds[#kinds + 1] = k
    end

    local kind = combo('##gr-kind', r.kind, kinds, M.kind_label)
    if kind ~= r.kind then
        M.set_action(r, kind)
    end

    name_picker(r, cat)
    end
    local spellNote = M.action_note(r, cat, M.mate())
    if spellNote then
        if g.SetCursorPosX then
            g.SetCursorPosX(labelW)
        end

        wrapped(M.theme.gold, spellNote)
    end

    -- Simple mode keeps the wait setting out of the way unless the rule already has one (Advanced always shows it)
    if S.advanced or (r.retry ~= nil and r.retry ~= '') then
    label('Then wait')
    local hasRetry = { r.retry ~= nil and r.retry ~= '' }
    if g.Checkbox('##gr-retry-on', hasRetry) then
        r.retry = hasRetry[1] and '30' or nil
    end

    tooltip('After the action, this gambit is skipped for this many seconds.')
    if r.retry ~= nil and r.retry ~= '' then
        same()
        width(s(110))
        r.retry = int_input('##gr-retry', r.retry)
        same(s(3))
        g.Text('seconds before repeating')
    else
        same()
        note('no wait')
    end

    end
    if S.advanced and r.level ~= nil then
        label('From level')
        note(tostring(r.level) .. ' (kept from the saved gambit)')
    end
    end)

    if readonly then
        -- (without BeginDisabled the controls still move; nothing may change)
        local back = M.decode_rule(before)
        for k in pairs(r) do
            r[k] = nil
        end

        for k, v in pairs(back) do
            r[k] = v
        end
    elseif M.encode_rule(r) ~= before then
        d.dirty, S.checks = true, {}
        pcall(M.rule_changed, d, r, before)
    end
end

-- ---------------------------------------------------------------- export / import (Lua files you can share)
-- A Rule Set leaves as a plain Lua file in the same shape Hurami's Rule Sets use ({ format = 'xifo-ruleset', name, job, rules }),
-- in config/addons/GambitsRevamped/exports/. Import reads such a file back as a new unsaved draft; nothing in a file is ever run:
-- it is loaded with an empty environment and every field is checked before it is used.
local function exports_dir()
    local root = api.root and api.root()
    if not root then
        return nil
    end

    local dir = root .. 'exports/'
    if not S.exportsMade then
        S.exportsMade = true
        pcall(function()
            if ashita and ashita.fs and ashita.fs.create_directory then
                ashita.fs.create_directory(dir)
            end
        end)
    end

    return dir
end

local function plain_rule(r)
    local out = { on = r.on ~= false, target = r.target }
    if r.id and r.id ~= '' then
        out.id = r.id
    end

    local function cond(name, arg)
        if name == nil or name == '' then
            return nil
        end

        local n = tonumber(arg)
        if n ~= nil then
            return { name, n }
        end

        return (arg ~= nil and arg ~= '') and { name, arg } or { name }
    end

    out.cond, out.cond2 = cond(r.cond, r.arg), cond(r.cond2, r.arg2)
    out.action = M.NAMED_KINDS[r.kind] and { r.kind, r.name } or { r.kind }
    out.retry = tonumber(r.retry)
    out.level = tonumber(r.level)
    return out
end

function M.export_draft(d, job)
    if d == nil or #d.rules == 0 then
        return nil, 'nothing to export'
    end

    local dir = exports_dir()
    if not dir or not api.writefile then
        return nil, 'the exports folder is not available'
    end

    local rules = {}
    for _, r in ipairs(d.rules) do
        if r.opaque then
            return nil, 'a gambit uses options this editor cannot show, so it cannot be exported'
        end

        rules[#rules + 1] = plain_rule(r)
    end

    local jobName = d.job or job or 'JOB'
    local file = (jobName .. '-' .. tostring(d.name or 'set')):gsub('[^%w%-]+', '_') .. '.lua'
    local mvOut, clOut = {}, {}
    for _, mv in ipairs(S.moves or {}) do
        if mv.kind == 'move' then
            mvOut[#mvOut + 1] = { move = mv.where, yalms = mv.range, when = mv.when ~= 'custom' and mv.when or 'fighting', hold = mv.hold, on = mv.on }
        elseif mv.kind == 'call' then
            clOut[#clOut + 1] = { say = mv.label, every = mv.range, when = mv.when ~= 'custom' and mv.when or 'fighting', tricker = mv.hold, on = mv.on }
        end
    end

    local ok, why = api.writefile(dir .. file, { format = 'xifo-ruleset', version = 1, name = d.name, job = jobName, rules = rules,
        moves = #mvOut > 0 and mvOut or nil, calls = #clOut > 0 and clOut or nil },
        'XI Forever Offline squad Gambit List, exported from Gambits. Use Import in Gambits to load it again.')
    if not ok then
        return nil, tostring(why)
    end

    return dir .. file, file
end

-- A simple template people can copy, edit and Import. Written once into the exports folder.
function M.write_template()
    local dir = exports_dir()
    if not dir then return end
    local f = io.open(dir .. 'TEMPLATE-my-rule-set.lua', 'r')
    if f then f:close() return end
    f = io.open(dir .. 'TEMPLATE-my-rule-set.lua', 'w')
    if not f then return end
    f:write([[-- TEMPLATE: copy this file, rename it, change it, then press Import in Gambits.
-- One block per rule. The first rule that fits is the one used. Only change the words in quotes.
--   target : PARTY  SELF  MASTER  TARGET  TOP_ENMITY
--   cond   : { 'HPP_LT', 50 } means HP below 50.  { 'HPP_GTE', 50 } means 50 or more.  Leave it out for no condition.
--   action : { 'family', 'CURE' }  a spell family     { 'spell', 'SNEAK' }  one spell     { 'ja', 'HIDE' }  a job ability
--            { 'ranged' }  { 'nuke' }  { 'burst' }
return {
    format = 'xifo-ruleset',
    version = 1,
    name = 'My Gambit List',
    job = 'WHM',
    rules = {
        { on = true, target = 'PARTY', cond = { 'HPP_LT', 50 }, action = { 'family', 'CURE' } },
        { on = true, target = 'SELF',  action = { 'spell', 'HASTE' } },
    },
    -- OPTIONAL: where the mate stands (delete these two parts if you do not want them)
    --   move  : behind_target behind_partner flank tank_front keep stay_near camp song_range roll_range behind_party indi_radius
    --   when  : fighting always notfighting foeother foeme
    --   hold  : true = stands there; yalms = how far
    moves = {
        { move = 'keep', yalms = 12, when = 'fighting', hold = false, on = true },
    },
    -- a line a mate says when the condition fits ('every' = seconds apart, tricker = also tell the Tricker)
    calls = {
        { say = 'Ready when you are!', every = 30, when = 'notfighting', tricker = false, on = true },
    },
}
]])
    f:close()
end

function M.list_exports()
    local dir = exports_dir()
    local found = {}
    if dir then
        local ok, list = pcall(function() return ashita.fs.get_directory(dir, '.*\\.lua') end)
        if ok and type(list) == 'table' then
            for _, n in pairs(list) do
                if type(n) == 'string' and n:match('%.lua$') then
                    found[#found + 1] = n
                end
            end
        end
    end

    table.sort(found)
    return found
end

local function text_of(v, max)
    return (type(v) == 'string' or type(v) == 'number') and tostring(v):sub(1, max or 60) or nil
end

local function plain_cond(c)
    if c == nil then
        return nil, nil
    end

    if type(c) ~= 'table' or type(c[1]) ~= 'string' or not c[1]:match('^[A-Z][A-Z0-9_]*$') then
        return false
    end

    return c[1], text_of(c[2])
end

-- A Rule Set table (from a file) as a draft for `job`; returns the draft or nil, reason
function M.draft_from_table(t, job)
    if type(t) ~= 'table' or type(t.rules) ~= 'table' then
        return nil, 'this file has no gambits'
    end

    if t.job ~= nil and job ~= nil and tostring(t.job):upper() ~= job then
        return nil, string.format('this Gambit List is for %s, but the chosen mate is a %s', tostring(t.job), job)
    end

    if #t.rules == 0 or #t.rules > M.MAX_RULES then
        return nil, 'a Gambit List has 1 to ' .. M.MAX_RULES .. ' gambits'
    end

    local rules = {}
    for i, r in ipairs(t.rules) do
        local a = type(r) == 'table' and r.action
        if type(r) ~= 'table' or type(a) ~= 'table' or not KIND_CODE[a[1]] or type(r.target) ~= 'string'
            or not r.target:match('^[A-Z][A-Z0-9_]*$') then
            return nil, 'gambit ' .. i .. ' is not in the Gambit List format'
        end

        local c1, a1 = plain_cond(r.cond)
        local c2, a2 = plain_cond(r.cond2)
        if c1 == false or c2 == false then
            return nil, 'gambit ' .. i .. ' has a condition in a format this editor does not know'
        end

        local nm = M.NAMED_KINDS[a[1]] and text_of(a[2]) or nil
        if M.NAMED_KINDS[a[1]] and (nm == nil or not nm:match('^[A-Z][A-Z0-9_]*$')) then
            return nil, 'gambit ' .. i .. ' has no usable action name'
        end

        rules[#rules + 1] = { on = r.on ~= false, target = r.target, cond = c1, arg = a1, cond2 = c2, arg2 = a2, kind = a[1],
                              name = nm, retry = text_of(r.retry, 6), level = text_of(r.level, 3), id = text_of(r.id, 24) }
    end

    local imp
    if type(t.moves) == 'table' or type(t.calls) == 'table' then
        imp = { moves = {}, calls = {} }
        local whenOk = {}
        for _, k in ipairs(M.MOVE_WHEN) do whenOk[k] = true end
        local whereOk = {}
        for _, k in ipairs(M.MOVE_WHERE) do whereOk[k] = true end
        for _, m in ipairs(type(t.moves) == 'table' and t.moves or {}) do
            if type(m) == 'table' and whereOk[m.move] and #imp.moves < 24 then
                local when = whenOk[m.when] and m.when ~= 'custom' and m.when or 'fighting'
                imp.moves[#imp.moves + 1] = { kind = 'move', on = m.on ~= false, where = m.move, range = math.max(0, math.min(60, tonumber(m.yalms) or 0)),
                    hold = m.hold == true, when = when, id = '', label = M.MOVE_WHERE_LABEL[m.move] }
            end
        end

        for _, c in ipairs(type(t.calls) == 'table' and t.calls or {}) do
            if type(c) == 'table' and type(c.say) == 'string' and #imp.calls < 12 then
                local when = whenOk[c.when] and c.when ~= 'custom' and c.when or 'fighting'
                imp.calls[#imp.calls + 1] = { kind = 'call', on = c.on ~= false, where = 'say', range = math.max(1, math.min(120, tonumber(c.every) or 8)),
                    hold = c.tricker == true, when = when, id = '', label = (tostring(c.say):gsub('[^%w %-%.,!%?]', ''):sub(1, 60)) }
            end
        end
    end

    local name = tostring(t.name or 'Imported'):gsub('[^%w %-]', ''):sub(1, M.NAME_MAX)
    return { importMoves = imp, num = 0, rev = nil, job = job, name = name ~= '' and name or 'Imported', flags = 'o', dirty = true, rules = rules }
end

function M.import_file(file, job)
    local dir = exports_dir()
    if not dir or type(file) ~= 'string' or file == '' or file:find('[/\\]') or file:find('..', 1, true) then
        return nil, 'choose a file from the list'
    end

    local chunk, err = loadfile(dir .. file)
    if not chunk then
        if M.report then pcall(M.report, 'import read', err) end
        return nil, 'the file could not be read'
    end

    if setfenv then
        setfenv(chunk, {})
    end

    local ok, t = pcall(chunk)
    if not ok then
        return nil, 'the file is not a plain Gambit List (it must only hold data)'
    end

    local d, why = M.draft_from_table(t, job)
    if not d then
        return nil, why
    end

    S.draft, S.checks, S.sel = d, {}, 1
    say('Imported "' .. d.name .. '" from ' .. file .. '. It is not saved yet: press Save to send it to the server, which checks it.')
    return d
end

-- ---------------------------------------------------------------- theme files (export / import)
-- A theme is plain data: { format = 'xifo-theme', version = 1, name = '...', colors = { window = {r,g,b,a}, ... }, rounding = {...} }.
local function themes_dir()
    local dir = exports_dir()
    if not dir then
        return nil
    end

    dir = dir .. 'themes/'
    if not S.themesMade then
        S.themesMade = true
        pcall(function()
            if ashita and ashita.fs and ashita.fs.create_directory then
                ashita.fs.create_directory(dir)
            end
        end)
    end

    return dir
end

function M.list_theme_files()
    local dir = themes_dir()
    local found = {}
    if dir then
        local ok, list = pcall(function() return ashita.fs.get_directory(dir, '.*\\.lua') end)
        if ok and type(list) == 'table' then
            for _, n in pairs(list) do
                if type(n) == 'string' and n:match('%.lua$') then
                    found[#found + 1] = n
                end
            end
        end
    end

    table.sort(found)
    return found
end

M.theme_from_table = KT.theme_from_table
M.register_theme = KT.register_theme

function M.export_theme()
    local dir = themes_dir()
    if not dir or not api.writefile then
        return nil, 'the exports folder is not available'
    end

    local t = M.theme
    local colors = {}
    for key, value in pairs(t) do
        if type(value) == 'table' and key ~= 'rounding' then
            colors[key] = { value[1], value[2], value[3], value[4] }
        end
    end

    local name = M.THEME_NAMES[M.themeName] or M.themeName
    local file = tostring(name):gsub('[^%w%-]+', '_') .. '.lua'
    local ok, why = api.writefile(dir .. file, { format = 'xifo-theme', version = 1, name = name, colors = colors,
        rounding = t.rounding, frameBorder = t.frameBorder, windowBorder = t.windowBorder, ffxii = t.ffxii == true },
        'Gambits theme, exported from Gambits. Use Import theme in Gambits to load it (also on another PC).')
    if not ok then
        return nil, tostring(why)
    end

    return dir .. file, file
end

local read_theme_file = KT.read_theme_file

function M.import_theme(file)
    local dir = themes_dir()
    if not dir or type(file) ~= 'string' or file == '' or file:find('[/\\]') or file:find('..', 1, true) then
        return nil, 'choose a file from the list'
    end

    local theme, name = read_theme_file(dir .. file)
    if not theme then
        return nil, name
    end

    local key = M.register_theme(name or file:gsub('%.lua$', ''), theme)
    M.set_theme(key)
    if api.on_theme then
        api.on_theme(key)
    end

    say('Theme "' .. (M.THEME_NAMES[key] or key) .. '" is on.')
    return key
end

-- loads every theme file at start so a chosen imported theme is still there after a restart
-- the themes that ship with the addon (themes/*.lua: Archades, Bhujerba, Nabudis, Rabanastre): registered first, in this order,
-- so the dropdown reads FFXII, Classic, Squad, Crimson, Archades, Bhujerba, Nabudis, Rabanastre. Files in your own
-- exports/themes/ folder come after and win when they carry the same name.
M.BUNDLED_THEMES = { 'Archades', 'Bhujerba', 'Nabudis', 'Rabanastre' }
function M.load_bundled_themes()
    local base = (type(addon) == 'table' and type(addon.path) == 'string') and addon.path or ''
    if base ~= '' and not base:match('[/\\]$') then base = base .. '/' end
    for _, name in ipairs(M.BUNDLED_THEMES) do
        local theme, label = read_theme_file(base .. 'themes/' .. name .. '-theme.lua')
        if theme then
            M.register_theme(label or name, theme)
        end
    end
end

function M.load_theme_files()
    pcall(M.load_bundled_themes)
    for _, file in ipairs(M.list_theme_files()) do
        local dir = themes_dir()
        local theme, name = read_theme_file(dir .. file)
        if theme then
            M.register_theme(name or file:gsub('%.lua$', ''), theme)
        end
    end

    if M.pendingTheme and M.THEMES[M.pendingTheme] then
        M.set_theme(M.pendingTheme)
    end
end

-- ---------------------------------------------------------------- FFXII look: job icons, the party column
-- The job icons are the 32x32 pictures XIUI ships (addons/xiui/assets/jobs/FFXI/<job>.png). Nothing here is needed for the
-- editor to work: when an icon cannot be loaded the name is shown without it.

-- The spell / ability picture of an action, read at runtime from where XIUI is installed (never copied into this addon). An own
-- picture (addons/GambitsRevamped/icons/actions/<name>.png) wins. Nothing found: nil, and the play glyph is drawn instead.
local actionIcons = {}
local function action_icon(r)
    local name = r and r.name and tostring(r.name):lower()
    if not name or name == '' or not (r.kind == 'spell' or r.kind == 'ja' or r.kind == 'family') then
        return nil
    end

    local key = (r.kind == 'ja' and 'ja:' or 'ma:') .. name
    local cached = actionIcons[key]
    if cached then
        return cached
    end

    if cached == false then
        return nil   -- (looked once: a missing picture is not searched for again every frame)
    end

    local ok, texture = pcall(function()
        local ffi, d3d8 = require('ffi'), require('d3d8')
        local device = d3d8.get_device()
        local install = AshitaCore:GetInstallPath()
        local folder = r.kind == 'ja' and 'abilities' or 'spells'
        local base = name:gsub('_', ' ')
        for _, cand in ipairs({ string.format('%saddons/GambitsRevamped/icons/actions/%s.png', install, name),
                                string.format('%saddons/xiui/assets/%s/%s.png', install, folder, name),
                                string.format('%saddons/xiui/assets/%s/%s.png', install, folder, base) }) do
            if device ~= nil and ashita.fs.exists(cand) then
                local raw = ffi.new('IDirect3DTexture8*[1]')
                if ffi.C.D3DXCreateTextureFromFileA(ffi.cast('IDirect3DDevice8*', device), cand, raw) == 0 and raw[0] ~= nil then
                    local image = d3d8.gc_safe_release(ffi.cast('IDirect3DTexture8*', raw[0]))
                    return { image = image, ptr = tonumber(ffi.cast('uint32_t', image)) }
                end
            end
        end

        return nil
    end)

    actionIcons[key] = ok and texture or false
    return actionIcons[key] or nil
end
M.action_icon = action_icon
M._actionIcons = actionIcons

-- a bar the way FFXII draws a list entry: every entry has its dark inset bar, the chosen one is lit
-- (Selectable(.., true) paints the Header colour, so the bar colour is chosen per row)

-- a rounded FFXII bar (dark body, lighter upper half, thin white outline, gold when chosen) drawn with ImGui's draw list at the
-- cursor; the Selectable that follows only handles the click. Returns false (and the plain bars are used) if the draw list fails.
-- the Player entry and panel (gr_player.lua, your own character) draw with these: the kit's helpers (xk_ui_draw) and the job picture
M.ui = U0
U0.draw_icon = draw_icon

function M.pick_mate(slot)
    if M.gambit_edit and slot ~= S.mateSlot and M.gambit_edit.guard(function() M.pick_mate(slot) end) then
        S.tab = 'gambits'   -- the Save / Discard prompt is drawn in the Gambits panel only: show it, never swallow the click
        return
    end   -- unsaved edits: Save / Discard first
    S.generalOpen, S.playerOpen = false, false
    if slot ~= S.mateSlot then
        S.mateSlot, S.selectedSet = slot, nil
        S.sets, S.setsReady, S.catLoading = {}, false, true
        -- the Rule Set open for the last mate is not this mate's (a THF preset stayed open on a BRD): an unsaved edit waits in the draft file
        if S.draft and S.draft.dirty and not S.draft.readonly then M.save_draft_file() S.restorable = S.draft end
        S.draft, S.sel, S.mvSel = nil, nil, nil
        S.engSel, S.engTouched = 1, false
        S.engFollowed = {}   -- the shown list follows the new mate's ACTIVE list again (M.follow_active_list, in eng_ctx)
        S.loadStart = os.clock()
        local m = M.mate()
        if m then
            M.load_sets(m.job)
            M.load_catalog_for(m)
        end
    end
end

-- a click on a squad mate's bar: she opens on her running list, also when she is the mate already picked (a list
-- picked by hand for her is let go; unsaved switches keep the view). pick_mate alone is also called every frame by the mate combo.
function M.click_mate(slot)
    local m = slot == S.mateSlot and M.mate() or nil
    if m and S.engFollowed then
        local ekey = tostring(m.slot) .. ':' .. tostring(m.job)
        local ed = S.engEdits and S.engEdits[ekey]
        if not (ed and ed._dirty) then S.engFollowed[ekey] = nil end
    end
    return M.pick_mate(slot)
end

local function mate_line(m)
    return string.format('%s %d%s', m.job, m.level, m.sub and (' / ' .. m.sub .. (m.subLevel and (' ' .. m.subLevel) or '')) or '')
end

-- The party column: one bar per squad mate with the job icon and the name (the Party window's look)
-- ---------------------------------------------------------------- GENERAL: the built-in squad AI, run from here
-- The built-in behaviors (wait for hate, light heals, rest, crowd control, Cover, ...) as rows with one master switch.
-- Server: aiget / aiset <key|all> <on|off>, the same switches as !squad behave and each job's Behaviors rows.
function M.gen_load()
    if not M.gsq_on() then S.gen = { items = {}, loaded = true, off = true } return end
    S.gen = { loading = true, items = {} }
    read_request({ 'aiget' }, function(items)
        local list = {}
        for _, it in ipairs(items) do
            if it[3] == 'ai' then list[#list + 1] = { key = it[4], state = it[5], label = it[6] or it[4] } end
        end

        S.gen = { items = list, loaded = true }
        -- fix1 2026-11-20 (B2): the 'all off, so send aiset all on' block was removed here. Nothing ever chosen already means ON on
        -- the server, so all off can only be the player's choice and it stays off until the player turns it on.
    end, function(why)
        S.gen = { items = {}, failed = why or 'the server did not answer' }
    end)
end

local function gen_send(key, value, label)
    if not M.gsq_on() then return end
    read_request({ 'aiset', key, value }, function()
        say('Saved: ' .. label .. ' ' .. value .. '. It applies the next time the mates are called.')
        M.gen_load()
    end, function(why)
        say('The server did not take that (' .. tostring(why or 'no answer') .. ').', false)
        M.gen_load()
    end)
end

local function general_sets_panel()
    local g = imgui()
    local t = M.theme
    heading('GENERAL GAMBIT LISTS')
    colored(t.secondary, 'General uses:')
    colored(t.gold, 'Gambit List: General Squad AI Gambits')
    g.Dummy({ 1, s(6) })
    wrapped(t.muted, 'The party-wide behaviors, one gambit each. Pick a mate in the strip above for that mate\'s own gambit lists.')
end

local function general_panel()
    local g = imgui()
    local t = M.theme
    if not S.gen then
        if M.busy() then return end
        M.gen_load()
    end

    heading('GENERAL GAMBITS')
    pcall(M.squad_bar, 'gr-general')
    if M.debug_on() then colored(t.muted, 'Gambits build 20261121-0602') end
    wrapped(t.secondary, 'Gambit List: General Squad AI Gambits. Every party-wide behavior is a gambit here. Click one to switch it on or off.')
    if S.gen.off then
        note('The General gambits are read from the Squad Gambit List server. Turn on Options > Enable Squad Gambit Lists to use them.')
        return
    end
    if S.gen.failed then
        colored(t.bad, 'Could not read the General gambits: ' .. tostring(S.gen.failed))
        if button('Try again##gr-gen-retry') then S.gen = nil end
        return
    end

    if not S.gen.loaded then
        colored(t.muted, 'Reading...')
        return
    end

    local list = S.gen.items
    -- master switch: every General gambit on or off at once (the server takes "all", the same as !squad behave all)
    do
        local anyOn = false
        for _, b in ipairs(list) do
            if b.state ~= 'off' then anyOn = true end
        end

        if button((anyOn and 'Turn off all General gambits' or 'Turn on all General gambits') .. '##gr-gen-master') and not M.busy() then
            gen_send('all', anyOn and 'off' or 'on', 'All General gambits')
        end

        tooltip(anyOn and 'Switches every General gambit off, so the built-in squad AI does nothing and Gambits Gambit Lists run alone. Click again to switch them all back on.'
            or 'Switches every General gambit back on (the built-in squad AI).')
    end

    local function gambit_rows(items, first)
        -- the rows are the shared kit's (xk_ui_rows.lua toggle_rows): the same setting rows every window of the product draws
        local rows = {}
        for i, b in ipairs(items) do
            rows[i] = { key = b.key, label = b.label, state = b.state,
                tip = b.label .. (b.state == 'mixed' and '\nOn for some jobs and off for others. Click to switch it on for every job.' or '\nClick to switch this gambit ' .. (b.state ~= 'off' and 'off' or 'on') .. ' for every job.') }
        end

        M.kit.rows.toggle_rows(U0, t, rows, {
            id_prefix = 'gr-gen-', bar_id = '##gambit', first = first, mixed_word = 'SOME JOBS',
            busy = function() return M.busy() end,
            on_click = function(b, isOn) gen_send(b.key, isOn and 'off' or 'on', b.label) end,
        })
    end

    local enabled, disabled = {}, {}
    for _, b in ipairs(list) do
        if b.state == 'off' then disabled[#disabled + 1] = b else enabled[#enabled + 1] = b end
    end

    g.Dummy({ 1, s(6) })
    g.Separator()
    if #enabled == 0 then
        note('No Squad AI gambit is enabled. The built-in squad AI is off.')
    else
        gambit_rows(enabled, 1)
    end

    if #disabled > 0 then
        g.Dummy({ 1, s(6) })
        if g.Selectable((S.genOffOpen and '[-] ' or '[+] ') .. 'Switched off (' .. #disabled .. ')##gr-gen-off', false) then S.genOffOpen = not S.genOffOpen end
        if S.genOffOpen then gambit_rows(disabled, #enabled + 1) end
    end
end

local function party_panel(height)
    local g = imgui()
    local t = M.theme
    colored(t.gold, 'Party')
    child('##gr-party', { 0, height }, function()
        local rowH, icon = s(46), s(30)
        local lastGroup
        for _, m in ipairs(S.mates) do
            local group = (m.slot == 0) and 'pc' or 'npc'
            if group ~= lastGroup then
                if lastGroup then
                    g.Separator()
                end
                colored(t.secondary, group == 'pc' and '(PC) PLAYER CHARACTER' or '(SQ) SQUADS')
                lastGroup = group
            end

            g.PushID('gr-mate-' .. tostring(m.slot))
            scoped(nil, function() g.PopID() end, function()
                local chosen = m.slot == S.mateSlot
                local x0, y0 = g.GetCursorPosX(), g.GetCursorPosY()
                if bar('##mate', chosen, rowH) then
                    M.click_mate(m.slot)
                end

                tooltip(string.format('%s: %s%s', m.name, mate_line(m), m.out and '' or '\nNot summoned: call her or him to check gambits.'))
                g.SetCursorPos({ x0 + s(8), y0 + (rowH - icon) / 2 })
                draw_icon(m.job, icon)
                g.SetCursorPos({ x0 + s(8) + icon + s(8), y0 + s(5) })
                colored(m.out and t.text or t.muted, m.name)
                g.SetCursorPos({ x0 + s(8) + icon + s(8), y0 + s(7) + (g.GetTextLineHeight and g.GetTextLineHeight() or s(16)) })
                colored(t.secondary, mate_line(m) .. (m.out and '' or '  (not summoned)'))
                g.SetCursorPos({ x0, y0 + rowH })
                g.Dummy({ 1, s(6) })
            end)
        end

    end)
end

-- the chosen mate on top of the gambit list: icon, name, job
-- the yellow G picture (addons/GambitsRevamped/gambit_g.png); when it is missing the drawn badge below is used
local gTex, gTry = nil, 0
local function g_icon()
    if gTex then return gTex end
    if gTex == false and (os.time() - gTry) < 10 then return nil end
    local ok, tex = pcall(function()
        local ffi, d3d8 = require('ffi'), require('d3d8')
        local device = d3d8.get_device()
        local path = ((type(addon) == 'table' and type(addon.path) == 'string' and addon.path ~= '') and (addon.path:gsub('[/\\]*$', '/')) or (AshitaCore:GetInstallPath() .. 'addons/GambitsRevamped/')) .. 'gambit_g.png'
        if device == nil or not ashita.fs.exists(path) then return nil end
        local raw = ffi.new('IDirect3DTexture8*[1]')
        if ffi.C.D3DXCreateTextureFromFileA(ffi.cast('IDirect3DDevice8*', device), path, raw) ~= 0 or raw[0] == nil then return nil end
        local image = d3d8.gc_safe_release(ffi.cast('IDirect3DTexture8*', raw[0]))
        return { image = image, ptr = tonumber(ffi.cast('uint32_t', image)) }
    end)
    gTex = ok and tex or false
    gTry = os.time()
    return gTex or nil
end

-- The G of a mate (and of you), from the engine's confirmed state only:
--   'active'   = the engine confirmed active=1 (you: automation on and confirmed): GOLD, big, a slow pulse (1.2 s, scale and alpha)
--   everything else is GREY (desaturated, about 40 % alpha): 'stopping' (Stop pressed, waiting for the engine), 'loaded' (Gambits owns
--   her but she is not active: Ready / Stopped / loaded), 'off' (Squads owns her / unknown / automation off).
-- A stop pressed here greys the G at once (S.stopping), then it follows the engine's confirmed state.
M.STOPPING_SECS = 8
function M.mark_stopping(slot)
    S.stopping = S.stopping or {}
    S.stopping[slot or 0] = now()
end

function M.is_stopping(slot)
    local at = S.stopping and S.stopping[slot or 0]
    if not at then return false end
    if now() - at > M.STOPPING_SECS then S.stopping[slot or 0] = nil return false end
    return true
end

function M.clear_stopping(slot)
    if S.stopping then S.stopping[slot or 0] = nil end
end

-- The ownership view of a mate, from the engine's own state only.
-- Returns { tag = <label>, owned = <bool>, badge = <g_state> }.
--   waiting  : nothing confirmed yet, or the last answer went stale: the label says Checking... and nothing is owned.
--              (an unconfirmed owner must never look authoritative.)
--   active   : the engine confirmed active=1: owned, and the G is gold.
--   stopped  : owned by Gambits but held (owner=2).
--   ready    : owned by Gambits but idle (owner=1, not active).
--   squads   : the engine confirmed owner=0: Squads owns her.
-- A missing bridge (no engine at all) is waiting, never squads.
function M.mate_ownership(m)
    local slot = (m and m.slot) or 0
    if slot == 0 then return { tag = '(PC)', owned = false, badge = 'off' } end
    local B = M.gown and M.gown.bridge and M.gown.bridge()
    if not (B and B.state) then return { tag = 'Checking...', owned = false, badge = 'checking' } end
    local ok, st = pcall(B.state, slot)
    if not (ok and type(st) == 'table') then return { tag = 'Checking...', owned = false, badge = 'checking' } end
    -- missing (never answered), unknown (never answered) or stale (the last answer went out of date): all of them wait
    if st.known ~= true or st.unknown == true or st.stale == true then
        return { tag = 'Checking...', owned = false, badge = 'checking' }
    end
    if st.lit == true then return { tag = 'Active', owned = true, badge = 'active' } end
    if st.owner == 2 then return { tag = 'Stopped', owned = true, badge = 'ready' } end
    if st.owner == 1 then return { tag = 'Ready', owned = true, badge = 'loaded' } end
    -- owner=0 confirmed by the engine: Squads owns her
    return { tag = 'Squads', owned = false, badge = 'off' }
end

function M.g_state(m)
    local B = M.gown and M.gown.bridge and M.gown.bridge()
    if not (B and B.state and m) then return 'off' end
    local you = (m.slot or 0) == 0
    local ok, st = pcall(B.state, you and 'player' or m.slot)
    if not (ok and type(st) == 'table') then return 'off' end
    -- nothing confirmed yet, or the last answer went out of date: the G waits, it never shows an old owner
    if st.known ~= true or st.unknown == true or st.stale == true then
        if you then return 'off' end
        return M.is_stopping(m.slot) and 'stopping' or 'checking'
    end
    if M.is_stopping(m.slot) then
        -- the engine's confirmation that she is not active ends the 'Stopping...' wait; until then it is grey and never gold
        if st.lit == true then return 'stopping' end
        M.clear_stopping(m.slot)
    end
    if st.lit then return 'active' end
    if you then return st.switch == true and 'loaded' or 'off' end
    -- a Ready mate (owned, idle: she comes out this way at every login and call) and a held one run nothing: grey G
    if st.idle or st.owner == 2 then return 'ready' end
    return st.owner == 1 and 'loaded' or 'off'
end

local GP = { A = { 0, 0 }, B = { 0, 0 }, U0 = { 0, 0 }, U1 = { 1, 1 }, C = { 0, 0 } }
local G_SCALE = { compact = 1.45, normal = 1.6, roomy = 1.7 }
-- (x, y, sz) is the badge's own box; the pulse grows it around its centre. Nothing is allocated per frame.
function M.g_draw(x, y, sz, state)
    local g = imgui()
    if not g.GetWindowDrawList then return end
    local f, a = 1, 1
    if state == 'active' and not M.reduceMotion then
        local tnow = (g.GetTime and g.GetTime()) or os.clock()
        local ph = (math.sin(tnow * 2 * math.pi / 1.2) + 1) / 2
        f, a = 1 + 0.10 * ph, 0.78 + 0.22 * ph
    end
    local grey = state ~= 'active'   -- gold ONLY when the engine confirmed active=1
    -- a waiting G (nothing confirmed yet, or a stale answer) is fainter than a settled one:
    -- "we do not know" must not look like a settled answer.
    local waiting = state == 'checking'
    local half = sz * f / 2
    local cx, cy = x + sz / 2, y + sz / 2
    GP.A[1], GP.A[2], GP.B[1], GP.B[2] = cx - half, cy - half, cx + half, cy + half
    local col = grey and u32({ 0.62, 0.62, 0.62, waiting and 0.20 or 0.40 }) or u32({ 1, 1, 1, a })
    local icon = g_icon()
    pcall(function()
        local draw = g.GetWindowDrawList()
        if icon then
            draw:AddImage(icon.ptr, GP.A, GP.B, GP.U0, GP.U1, col)
        else
            GP.C[1], GP.C[2] = cx, cy
            draw:AddCircleFilled(GP.C, half, grey and u32({ 0.45, 0.45, 0.48, waiting and 0.20 or 0.40 }) or u32(M.theme.gold or { 0.985, 0.86, 0.45, 1 }, a), 20)
            GP.C[1], GP.C[2] = cx - half * 0.40, cy - half * 0.78
            draw:AddText(GP.C, grey and u32({ 0.9, 0.9, 0.9, waiting and 0.20 or 0.40 }) or u32({ 0.05, 0.05, 0.07, 1 }), 'G')
        end
    end)
end

-- the badge size: about 1.6 x the old one, scaled with the spacing setting
function M.g_size(base)
    local d = M.density and M.density() or 'roomy'
    return math.floor(base * (G_SCALE[d] or 1.6) + 0.5)
end

local function g_light(x, y, sz, m)
    local state = M.g_state(m)
    M.g_draw(x, y, sz, state)
    return state == 'active'
end

local function mate_banner(m)
    local g = imgui()
    local t = M.theme
    local active = 'job Gambit List (built in)'
    if chosen_of(m) > 0 then
        active = set_name_of(chosen_of(m)) or 'a custom set'
    end
    if (m.slot or 0) ~= 0 and M.run_info then active = (M.run_info(m).head or active):gsub('^Running: ', '') end

    -- the banner is the shared kit's (xk_ui_banner.lua); (G) beside the name: the yellow G marks the Gambit setup the mate is running (FFXII's "G Name")
    local right
    if (m.slot or 0) ~= 0 and m.out ~= false and M.card_toggle then right = function() M.card_toggle(m) end end
    M.kit.banner.draw(U0, t, {
        job = m.job, title = 'Gambits - ' .. m.name, sub = mate_line(m) .. '   |   Active: ' .. active, draw_icon = draw_icon,
        badge = { size = function(px) return M.g_size(px) end, light = function(sx, sy, bs) return g_light(sx, sy, bs, m) end },
        right = right, right_w = math.max(s(70), math.ceil(text_w('Activate')) + s(24)),
    })
    if M.refs then pcall(M.refs.draw_mate, g, t, m) end -- Obsidian References for her job (gr_refs.lua, read only)
end

-- The rule list: order, on/off, a readable line per rule, the selected one highlighted
-- text with the dark outline FFXII draws around everything (screen position; falls back to nothing if the draw list lacks AddText)
-- the text cut (with ..) to fit `px` pixels
-- the white pointing hand FFXII uses as a cursor, drawn at a screen position
-- a plain option the way FFXII lists them: no box, outlined white text, the hand on the chosen/hovered one
local move_rows_plain   -- (defined with the movement gambits below)

-- ---------------------------------------------------------------- YOUR character (PC): the gambit list IS the job sheet
-- Your character plays from config/addons/Gambits/jobs/<JOB>.lua. Every rule of that file is one numbered gambit here, in the file's order:
-- ON / OFF switches it, the arrows move it, and each click is written to the file at once (the old file is kept as .bak).
local PC = {}
PC.MELEE = { WAR = true, MNK = true, THF = true, PLD = true, DRK = true, SAM = true, NIN = true, DRG = true, BLU = true, PUP = true,
             RUN = true, DNC = true, BST = true, RNG = true, COR = true }
PC.MAX = 14   -- the most rules a job sheet holds

function PC.read(path)
    local f = io.open(path, 'rb')
    if not f then return nil end
    local text = f:read('*a')
    f:close()
    return text
end

-- job, sheet, rules of your character's job sheet (nil when a squad mate is chosen, or the job has no sheet file)
function PC.now()
    local m = M.mate()
    if not m or (m.slot or 0) ~= 0 or not K then return nil end
    local job = tostring(m.job or ''):upper()
    if job == '' then return nil end
    if not (S.sheet and S.sheet.loaded) then pcall(M.sheet_load) end
    local sheet = S.sheet and S.sheet.loaded and S.sheet.jobs and S.sheet.jobs[job]
    if type(sheet) ~= 'table' then return nil end
    return job, sheet, K.rules(sheet)
end

function PC.is_attack(r) return tostring(r.Type or ''):lower() == 'attack' end
function PC.name(r) return PC.is_attack(r) and 'Auto attack' or PC.act(r) end

local function pc_join(v)
    if type(v) == 'table' then
        local out = {}
        for _, x in ipairs(v) do out[#out + 1] = tostring(x) end
        return table.concat(out, ' / ')
    end

    return tostring(v)
end

-- the action of a sheet rule, as a short text
function PC.act(r)
    local ty = tostring(r.Type or ''):lower()
    if ty == 'attack' then return 'Attack the foe' end
    if ty == 'ws_auto' then
        return tostring(r.Id or ''):find('ranged', 1, true) and 'Best ranged weapon skill' or 'Best weapon skill'
    end

    if type(r.Actions) == 'table' and #r.Actions > 0 then
        return tostring(r.Actions[1]) .. (#r.Actions > 1 and (' (+' .. (#r.Actions - 1) .. ' more)') or '')
    end

    if r.Action then return tostring(r.Action) end
    if ty == 'cure' then return 'Cure' .. (r.TargetHPBelow and (' (HP < ' .. tostring(r.TargetHPBelow) .. '%)') or ' (best tier)') end
    if ty == 'ranged' then return 'Ranged attack' end
    return tostring(r.Label or r.Id or 'rule')
end

-- who and when of a sheet rule, as a short text
function PC.cond(r, job)
    if PC.is_attack(r) then return 'Foe engaged: Auto attack' end
    local who = ({ self = 'Self', enemy = 'Foe', lowest = 'Party (lowest HP)', ally = 'Party member', status = 'Party (status)',
                   dead = 'Party (KO)', mp = 'Party (low MP)' })[tostring(r.Target or 'self'):lower()] or tostring(r.Target)
    local w = {}
    local function add(v, text) if v ~= nil then w[#w + 1] = (text:gsub('@', tostring(v))) end end
    add(r.TP, 'TP >= @')
    add(r.SelfTPAbove, 'TP >= @')
    add(r.SelfTPBelow, 'TP < @')
    add(r.SelfHPBelow, 'HP < @%')
    add(r.SelfHPAbove, 'HP >= @%')
    add(r.SelfMPBelow, 'MP < @%')
    add(r.SelfMPAbove, 'MP >= @%')
    add(r.TargetHPBelow, 'target HP < @%')
    add(r.TargetMPBelow, 'target MP < @%')
    add(r.PetHPBelow, 'pet HP < @%')
    add(r.MinMissingHP, 'missing @+ HP')
    if r.MissingBuff then w[#w + 1] = 'no ' .. pc_join(r.MissingBuff) end
    if r.ForbidBuff then w[#w + 1] = 'not with ' .. pc_join(r.ForbidBuff) end
    local mech = ({ behind = 'behind the foe', trick_position = 'in Trick Attack position', interrupt = 'foe is casting', dispel = 'foe has a buff',
                    enemy_mp = 'foe has MP' })[tostring(r.Mechanic or '')]
    if mech then w[#w + 1] = mech end
    if r.Job and r.Job ~= job then w[#w + 1] = r.Job .. ' main or sub' end
    return who .. ': ' .. (#w > 0 and table.concat(w, ', ') or 'Always')
end

-- false when the file on disk is newer than the copy held here: the file is read again and the click is not applied to an old copy
function PC.fresh(job)
    local sh = S.sheet
    if not (sh and sh.root and sh.raw) then return true end
    if sh.dirty and sh.dirty[job] then return true end
    local text = PC.read(sh.root .. 'jobs/' .. job .. '.lua')
    if text and sh.raw[job] and text ~= sh.raw[job] then
        pcall(M.sheet_load)
        say('Your ' .. job .. ' Gambit List was changed outside this window, so it was read again. Click once more.', 'warn')
        return false
    end

    return true
end

function PC.commit(job, sheet, text)
    sheet.Enabled = true
    if M.sheet_save(job) then
        say(text .. ' Saved: your character uses it at once.', true)
    end
end

function PC.toggle(job, i)
    if not PC.fresh(job) then return end
    local sheet = S.sheet.jobs[job]
    local r = K.rules(sheet)[i]
    if not r then return end
    r.Enabled = r.Enabled == false
    PC.commit(job, sheet, string.format('Gambit %d (%s) is %s.', i, PC.name(r), r.Enabled and 'ON' or 'OFF'))
end

function PC.move(job, i, delta)
    if not PC.fresh(job) then return end
    local sheet = S.sheet.jobs[job]
    local list = K.rules(sheet)
    local j = i + delta
    if not list[i] or not list[j] then return end
    list[i], list[j] = list[j], list[i]
    K.set_rules(sheet, list)
    if S.pcSel == i then S.pcSel = j elseif S.pcSel == j then S.pcSel = i end
    PC.commit(job, sheet, string.format('Gambit %d (%s) moved %s to place %d.', i, PC.name(list[j]), delta < 0 and 'up' or 'down', j))
end

function PC.attack_rule()
    return { Action = 'Attack', Combat = 'combat', Cooldown = 3, Enabled = true, Id = 'attack', Label = 'attack',
             Layer = 'critical_job_mechanics', PerTargetCooldown = 3, Range = 15, Target = 'enemy', Type = 'attack' }
end

function PC.add_attack(job)
    if not PC.fresh(job) then return end
    local sheet = S.sheet.jobs[job]
    local list = K.rules(sheet)
    for _, r in ipairs(list) do if PC.is_attack(r) then return end end
    if #list >= PC.MAX then
        say('Your ' .. job .. ' Gambit List already holds ' .. PC.MAX .. ' gambits, so Auto attack cannot be added.', false)
        return
    end

    list[#list + 1] = PC.attack_rule()
    K.set_rules(sheet, list)
    PC.commit(job, sheet, string.format('Gambit %d (Auto attack) was added and is ON.', #list))
end

-- true when a melee job's sheet has no Attack rule yet (it is then offered as one more row, OFF until you click it)
function PC.lacks_attack(job, list)
    if not PC.MELEE[job] then return false end
    for _, r in ipairs(list) do if PC.is_attack(r) then return false end end
    return true
end

function PC.tip(r, job, i)
    local ok, text = pcall(K.sentence, r, job)
    return string.format('Gambit %d of your %s Gambit List%s', i, job, (ok and text) and (':\n' .. tostring(text)) or '.')
end

-- the rows, drawn like the squad mates' gambits. G = the sizes rule_list_ffxii works out.
function PC.rows_ffxii(job, sheet, G)
    local g = imgui()
    local t = M.theme
    local list = K.rules(sheet)
    local h, handW, arrowW, barsW, w1, w2, gap, onW, lh = G.h, G.handW, G.arrowW, G.barsW, G.w1, G.w2, G.gap, G.onW, G.lh
    local todo   -- one click a frame, done after the rows are drawn
    if S.pcSel and not list[S.pcSel] then S.pcSel = nil end
    local function arrow(px, y0, id, up, enabled, tip)
        g.SetCursorPos({ px, y0 })
        local ap = screen_pos()
        local ax0, ay0 = ap[1] or ap.x, ap[2] or ap.y
        local hit = bar(id, false, h, arrowW - s(2), nil, true)
        tooltip(tip)
        pcall(function()
            local draw = g.GetWindowDrawList()
            local cx, cy, rr = ax0 + (arrowW - s(2)) / 2, ay0 + h / 2, h * 0.22
            local col = u32(enabled and { 1, 1, 1, 0.85 } or { 1, 1, 1, 0.2 })
            if up then
                draw:AddTriangleFilled({ cx, cy - rr }, { cx - rr, cy + rr * 0.8 }, { cx + rr, cy + rr * 0.8 }, col)
            else
                draw:AddTriangleFilled({ cx - rr, cy - rr * 0.8 }, { cx + rr, cy - rr * 0.8 }, { cx, cy + rr }, col)
            end
        end)
        return hit and enabled
    end

    local function row(i, r, ghost)
        local on = not ghost and r.Enabled ~= false
        local selected = not ghost and S.pcSel == i and not S.mvSel
        local x0, y0 = g.GetCursorPosX(), g.GetCursorPosY()
        local foe = tostring(r.Target or ''):lower() == 'enemy'
        local tint = on and (foe and t.foe or t.ally) or t.idle
        local bx = x0 + arrowW + handW
        g.SetCursorPos({ bx, y0 })
        local sp = screen_pos()
        local sx, sy = sp[1] or sp.x, sp[2] or sp.y
        pill(w1, h, tint, selected)
        g.SetCursorPos({ bx + w1 + gap, y0 })
        pill(w2, h, tint, selected)

        -- the ON / OFF word switches the gambit; the rest of the bar chooses it
        g.SetCursorPos({ bx, y0 })
        if bar('##on', false, h, onW, nil, true) then
            todo = ghost and function() PC.add_attack(job) end or function() PC.toggle(job, i) end
        end

        tooltip(ghost and 'Auto attack is not in your ' .. job .. ' Gambit List yet. Click: add it, switched ON (saved at once).'
            or 'Click: switch this gambit ON or OFF. It is saved to ' .. job .. '.lua at once.')
        g.SetCursorPos({ bx + onW, y0 })
        if bar('##cond', selected, h, w1 - onW, tint, true) and not ghost then S.pcSel, S.mvSel = i, nil end
        tooltip(ghost and 'Auto attack: when a foe is engaged, your character attacks it.' or PC.tip(r, job, i))
        g.SetCursorPos({ bx + w1 + gap, y0 })
        if bar('##act', selected, h, w2, tint, true) and not ghost then S.pcSel, S.mvSel = i, nil end
        tooltip(ghost and 'Auto attack: when a foe is engaged, your character attacks it.' or PC.tip(r, job, i))

        local ty = sy + (h - lh) / 2
        local txt = (not on) and t.muted or (selected and t.gold or t.text)
        local function put(x, text, color)
            if not otext(x, ty, text, color) then
                g.SetCursorScreenPos({ x, ty })
                colored(color, text)
            end
        end

        local numX = sx + s(70)
        local textX = math.max(sx + onW + s(34), numX + s(50))
        local numOk = pcall(function()
            local draw = g.GetWindowDrawList()
            local fs = (g.GetFontSize and g.GetFontSize() or lh) * 1.5
            draw:AddText(g.GetFont(), fs, { numX, sy + (h - fs) / 2 }, u32({ 1, 1, 1, on and 0.32 or 0.18 }), tostring(i))
        end)
        if not numOk then put(numX, tostring(i), t.muted) end
        put(sx + s(12), on and 'ON' or 'OFF', on and t.cursor or t.muted)
        put(textX, fit_px(PC.cond(r, job), w1 - (textX - sx) - s(10)), txt)
        local ax = sx + w1 + gap
        pcall(function()
            local draw = g.GetWindowDrawList()
            local cx, cy, rad = ax + h * 0.5, sy + h * 0.5, h * 0.30
            draw:AddCircleFilled({ cx, cy }, rad, u32({ 0.96, 0.97, 1, 0.95 }), 16)
            draw:AddTriangleFilled({ cx - rad * 0.35, cy - rad * 0.55 }, { cx - rad * 0.35, cy + rad * 0.55 },
                { cx + rad * 0.60, cy }, u32(times(tint, 0.55)))
        end)
        put(ax + h + s(4), fit_px(PC.act(r), w2 - h - s(14)), txt)
        if selected then
            hand(sx - handW + 2, sy + (h - handW * 0.9) / 2, handW * 0.9)
        end

        if not ghost then
            if arrow(x0, y0, '##up', true, i > 1, 'Move this gambit up: it is checked sooner. Saved at once.') then
                todo = function() PC.move(job, i, -1) end
            end

            if arrow(bx + barsW + s(4), y0, '##dn', false, i < #list, 'Move this gambit down: it is checked later. Saved at once.') then
                todo = function() PC.move(job, i, 1) end
            end
        end

        g.SetCursorPos({ x0, y0 + h })
        g.Dummy({ 1, s(6) })
    end

    if #list == 0 then note('Your ' .. job .. ' Gambit List has no gambits yet.') end
    for i, r in ipairs(list) do
        g.PushID('gr-pcrule-' .. i)
        scoped(nil, function() g.PopID() end, row, i, r, false)
    end

    if PC.lacks_attack(job, list) and #list < PC.MAX then
        g.PushID('gr-pcrule-attack')
        scoped(nil, function() g.PopID() end, row, #list + 1, PC.attack_rule(), true)
    end

    if todo then todo() end
end

-- the same rows without the FFXII drawing (check box, line, Up / Down)
function PC.rows_plain(job, sheet)
    local g = imgui()
    local list = K.rules(sheet)
    local todo
    if S.pcSel and not list[S.pcSel] then S.pcSel = nil end
    if #list == 0 then note('Your ' .. job .. ' Gambit List has no gambits yet.') end
    for i, r in ipairs(list) do
        g.PushID('gr-pcrule-' .. i)
        scoped(nil, function() g.PopID() end, function()
            local on = { r.Enabled ~= false }
            if g.Checkbox('##on', on) then todo = function() PC.toggle(job, i) end end
            tooltip('Switch this gambit ON or OFF. It is saved to ' .. job .. '.lua at once.')
            same()
            if button('Up##up') and i > 1 then todo = function() PC.move(job, i, -1) end end
            same()
            if button('Down##dn') and i < #list then todo = function() PC.move(job, i, 1) end end
            same()
            local text = string.format('%d. %s -> %s', i, PC.cond(r, job), PC.act(r))
            local selected = S.pcSel == i and not S.mvSel
            with_colors({ { 'ImGuiCol_Text', r.Enabled == false and M.theme.muted or nil } }, function()
                if g.Selectable(text .. '##sel', selected) then S.pcSel, S.mvSel = i, nil end
            end)
            tooltip(PC.tip(r, job, i))
        end)
    end

    if PC.lacks_attack(job, list) and #list < PC.MAX then
        if button('Add Auto attack##gr-pc-addatk') then todo = function() PC.add_attack(job) end end
        tooltip('Auto attack is not in your ' .. job .. ' Gambit List yet. Click: add it, switched ON (saved at once).')
    end

    if todo then todo() end
end

local function rule_list_plain(d, cat, readonly, height)
    local g = imgui()
    child('##gr-rules', { 0, height }, function()
        -- your character: the list is the job sheet itself (every rule it runs), not the rules of the chosen preset
        local pcJob, pcSheet = PC.now()
        if pcJob then
            PC.rows_plain(pcJob, pcSheet)
            move_rows_plain(d)
            return
        end

        if #d.rules == 0 and not d.jobOnly then
            note('No gambits yet. Press Add gambit.')
        end

        for i, r in ipairs(d.rules) do
            g.PushID('gr-rule-' .. i)
            scoped(nil, function() g.PopID() end, function()
            if r.opaque then
                colored(M.theme.bad, '[kept]')
                tooltip('This gambit uses options this editor cannot show. It is kept exactly as it is.')
            else
                local on = { r.on ~= false }
                if g.Checkbox('##on', on) and not readonly then
                    r.on = on[1]
                    d.dirty = true
                end

                tooltip(r.on ~= false and 'On: the mate uses this gambit.' or 'Off: skipped.')
            end

            same()
            local text = string.format('%d. %s', i, M.rule_summary(r, cat))
            local selected = S.sel == i and not S.mvSel
            local list = { { 'ImGuiCol_Text', r.on == false and M.theme.muted or nil } }
            if selected then
                list[#list + 1] = { 'ImGuiCol_Header', M.theme.rowSel }
                list[#list + 1] = { 'ImGuiCol_HeaderHovered', times(M.theme.rowSel, 1.25) }
            end

            with_colors(list, function()
                if g.Selectable(text .. '##sel', selected) then
                    S.sel, S.mvSel = i, nil
                end
            end)

            tooltip(text) -- (the whole line, also when the panel is too narrow for it)
            if S.checks[i] then
                wrapped(M.theme.bad, 'Gambit ' .. i .. ' is left out for this mate now: ' .. M.readable(S.checks[i]))
            end
            end)
        end

        move_rows_plain(d)
    end)
end

-- The same list drawn like FFXII's gambit menu: a numbered row per gambit, ON/OFF, then Target / Condition / Action in columns,
-- a ">" cursor on the chosen row. Pure drawing: the data and every click do exactly what the plain list does.
local function fit(text, chars)
    text = tostring(text or '')
    if chars < 4 or #text <= chars then
        return text
    end

    return text:sub(1, chars - 2) .. '..'
end
M.fit = fit

-- the three parts of a rule as short texts (the same words the plain list uses)
function M.rule_parts(r, cat)
    local when = M.cond_text(r.cond, r.arg, cat)
    if r.cond2 then
        when = when .. ' and ' .. M.cond_text(r.cond2, r.arg2, cat)
    end

    local act = M.action_text(r)
    if r.retry and r.retry ~= '' and tonumber(r.retry) and tonumber(r.retry) > 0 then
        act = act .. string.format(' (wait %s s)', r.retry)
    end

    return M.target_label(r.target), when ~= '' and when or 'Always', act
end

-- ---------------------------------------------------------------- movement gambits (rows in the same list as the rules)
M.MOVE_WHERE_SHORT = { behind_target = 'behind the foe', behind_partner = 'behind your partner', flank = 'flank the foe', tank_front = 'in front of the foe',
    keep = 'keep off the foe', stay_near = 'stay near you', camp = 'at camp', song_range = 'songs reach everyone',
    roll_range = 'rolls reach everyone', behind_party = 'behind the party', indi_radius = 'inside the party' }
-- the plain words of "when" on the condition side of a movement gambit
M.MOVE_WHEN_COND = { fighting = 'Foe: fighting', always = 'Always', notfighting = 'Not fighting', foeother = 'Foe not on me', foeme = 'Foe on me',
    custom = 'Special conditions (kept)' }
M.MOVE_TINT = { move = { 0.100, 0.430, 0.400, 1 }, call = { 0.140, 0.440, 0.240, 1 }, extra = { 0.160, 0.350, 0.330, 1 }, other = { 0.130, 0.320, 0.300, 1 } }

-- the two sides of a movement row: condition (when), action (what it does)
function M.move_parts(mv)
    local when = M.MOVE_WHEN_COND[mv.when or 'fighting'] or tostring(mv.when or 'Always')
    if mv.kind == 'extra' then
        return 'Squad behavior', 'Behavior: ' .. tostring(mv.label or mv.id or '')
    elseif mv.kind == 'call' then
        return when, string.format('Say: %s (every %d s)', tostring(mv.label or ''), math.floor(tonumber(mv.range) or 8))
    elseif mv.kind == 'order' then
        when = 'Called to position'
    elseif mv.kind == 'mine' then
        when = 'My line: ' .. when
    end

    local where = M.MOVE_WHERE_SHORT[mv.where] or tostring(mv.label ~= '' and mv.label or mv.where)
    local r = tonumber(mv.range) or 0
    return when, r > 0 and string.format('Move: %s, %g yalms', where, r) or ('Move: ' .. where)
end

-- movement rows the editor can change (the rest are shown as they are)
local function move_editable(d, mv)
    local id = mv_id(d)
    return id ~= nil and id:match('^[%w_%.%-]+$') ~= nil and (mv == nil or mv.kind == 'move' or mv.kind == 'call' or mv.kind == 'extra')
end
M.move_editable = move_editable

local function move_mark(mv)
    S.movesDirty = true
    if mv.kind == 'call' then S.callsDirty = true else S.movesEdited = true end
end

-- ON / OFF of a movement row (a behavior switch goes to the server at once, like before)
function M.toggle_move(d, idx)
    local mv = S.moves and S.moves[idx]
    if not mv or not move_editable(d, mv) then
        return
    end

    if mv.kind == 'extra' then
        if M.busy() then return busy_say() end
        mv.on = not mv.on
        local jobName = tostring(d.job or (M.mate() and M.mate().job) or ''):upper()
        read_request({ 'mvextra', jobName, mv.id, mv.on and '1' or '0' }, function()
            say((mv.on and 'On: ' or 'Off: ') .. tostring(mv.label))
        end, function()
            mv.on = not mv.on
            say('The server did not take that switch.', false)
        end)
        return
    end

    mv.on = not mv.on
    move_mark(mv)
end

-- moves a movement line or call-out up or down among the lines of its own kind (the first that fits is used)
function M.move_line(d, idx, delta)
    local mv = S.moves and S.moves[idx]
    if not mv or (mv.kind ~= 'move' and mv.kind ~= 'call') or not move_editable(d, mv) then
        return idx
    end

    local j = idx + delta
    local other = S.moves[j]
    if not other or other.kind ~= mv.kind then
        return idx
    end

    S.moves[idx], S.moves[j] = other, mv
    move_mark(mv)
    S.mvSel = j
    return j
end

function M.remove_move(d, idx)
    local mv = S.moves and S.moves[idx]
    if not mv or (mv.kind ~= 'move' and mv.kind ~= 'call') or not move_editable(d, mv) then
        return
    end

    table.remove(S.moves, idx)
    move_mark(mv)
    S.mvSel = nil
end

function M.add_move(d, kind)
    if not S.moves or not move_editable(d) then
        return
    end

    if kind == 'call' then
        S.moves[#S.moves + 1] = { kind = 'call', on = true, where = 'say', range = 8, hold = false, when = 'fighting', id = '', label = 'Ready!' }
        S.mvSel = #S.moves
    else
        local at = 1
        for i, mv in ipairs(S.moves) do
            if mv.kind == 'move' then at = i + 1 end
        end

        table.insert(S.moves, at, { kind = 'move', on = true, where = 'behind_target', range = 2, hold = true, when = 'fighting', id = '', label = M.MOVE_WHERE_LABEL.behind_target })
        S.mvSel = at
    end

    move_mark(S.moves[S.mvSel])
end

-- the one-line notice shown while the server's Buff range is Extended (read only, set in the launcher). Nothing in the movement,
-- placement or Bard logic branches on it: it is only this line.
M.EXTENDED_NOTICE = 'Buff range is Extended: positioning has no effect on buffs.'
M.UNKNOWN_NOTICE = 'Buff range: unknown (needs the server update)'
function M.buff_range()
    local ok, v = pcall(function() return M.gown and M.gown.aoe_range and M.gown.aoe_range() or nil end)
    return (ok and (v == 'retail' or v == 'extended')) and v or nil
end
function M.extended_buff_range()
    return M.buff_range() == 'extended'
end
-- the read only notice line: Extended says positioning has no effect on buffs; nothing reported yet (an older server) says unknown; Retail shows none
function M.buff_range_notice()
    local v = M.buff_range()
    if v == 'extended' then return M.EXTENDED_NOTICE end
    if v == nil then return M.UNKNOWN_NOTICE end
    return nil
end

-- the gold "Movement" sub header inside the gambit list
local function move_header(d)
    local fb = S.movesFallback and S.movesFallback.owner == (d.moveId or d.id)
    wrapped(M.theme.gold, 'Movement' .. ((fb or d.jobOnly) and ('   (' .. tostring(mv_id(d)):gsub('^move%.', '') .. ' job movement gambits)') or '')
        .. (S.movesDirty and '   *unsaved: press Save movement' or ''))
    local notice = M.buff_range_notice()
    if notice then
        wrapped(M.theme.muted or M.theme.gold, notice)
        tooltip('Gambits and Squads movement is designed for Retail range. Extended is supported for buffs only; positioning is not tuned for it. The launcher sets the Buff range.')
    end
    if fb then
        tooltip('This Gambit List has no movement lines of its own, so the mate uses its job movement gambits. Edits here change those.')
    end
end

move_rows_plain = function(d)
    local g = imgui()
    if not S.moves or (d.jobOnly and S.movesFor ~= d.moveId) then
        return
    end

    move_header(d)
    local n = 0
    for idx, mv in ipairs(S.moves) do
        n = n + 1
        g.PushID('gr-mvrow-' .. idx)
        scoped(nil, function() g.PopID() end, function()
            local on = { mv.on ~= false }
            if g.Checkbox('##on', on) and move_editable(d, mv) then
                M.toggle_move(d, idx)
            end

            tooltip(mv.on ~= false and 'On: the mate uses this movement gambit.' or 'Off: skipped.')
            same()
            local cond, act = M.move_parts(mv)
            local text = string.format('M%d. %s  ->  %s', n, cond, act)
            local selected = S.mvSel == idx
            local list = { { 'ImGuiCol_Text', mv.on == false and M.theme.muted or (M.MOVE_TINT[mv.kind] and times(M.MOVE_TINT[mv.kind], 1.6) or nil) } }
            if selected then
                list[#list + 1] = { 'ImGuiCol_Header', M.theme.rowSel }
            end

            with_colors(list, function()
                if g.Selectable(text .. '##sel', selected) then
                    S.mvSel = idx
                end
            end)

            tooltip(text)
        end)
    end
end

local function move_rows_ffxii(d, geo)
    local g = imgui()
    local t = M.theme
    if not S.moves or (d.jobOnly and S.movesFor ~= d.moveId) then
        return
    end

    g.Dummy({ 1, s(2) })
    move_header(d)
    local h, handW, w1, w2, gap, onW, lh = geo.h, geo.handW, geo.w1, geo.w2, geo.gap, geo.onW, geo.lh
    local n = 0
    for idx, mv in ipairs(S.moves) do
        if geo.kind and mv.kind ~= geo.kind then goto skip end
        n = n + 1
        g.PushID('gr-mvrow-' .. idx)
        scoped(nil, function() g.PopID() end, function()
            local selected = S.mvSel == idx
            local off = mv.on == false
            local x0, y0 = g.GetCursorPosX(), g.GetCursorPosY()
            local tint = off and t.idle or (M.MOVE_TINT[mv.kind] or M.MOVE_TINT.other)
            local bx = x0 + handW
            g.SetCursorPos({ bx, y0 })
            local sp = screen_pos()
            local sx, sy = sp[1] or sp.x, sp[2] or sp.y
            pill(w1, h, tint, selected)
            g.SetCursorPos({ bx + w1 + gap, y0 })
            pill(w2, h, tint, selected)

            g.SetCursorPos({ bx, y0 })
            if bar('##on', false, h, onW, nil, true) then
                M.toggle_move(d, idx)
            end

            tooltip(move_editable(d, mv) and 'Click: switch this movement gambit ON or OFF.' or 'Shown as it is (it comes from the squad, not this list).')
            g.SetCursorPos({ bx + onW, y0 })
            if bar('##cond', selected, h, w1 - onW, tint, true) then S.mvSel = idx end
            g.SetCursorPos({ bx + w1 + gap, y0 })
            if bar('##act', selected, h, w2, tint, true) then S.mvSel = idx end

            local ty = sy + (h - lh) / 2
            local txt = off and t.muted or (selected and t.gold or t.text)
            local function put(x, text, color)
                if not otext(x, ty, text, color) then
                    g.SetCursorScreenPos({ x, ty })
                    colored(color, text)
                end
            end

            local numX = sx + s(70)
            local textX = math.max(sx + onW + s(34), numX + s(50))
            put(numX, 'M' .. n, off and t.muted or t.secondary)
            put(sx + s(12), off and 'OFF' or 'ON', off and t.muted or t.cursor)
            local cond, act = M.move_parts(mv)
            put(textX, fit_px(cond, w1 - (textX - sx) - s(10)), txt)
            put(sx + w1 + gap + s(12), fit_px(act, w2 - s(24)), txt)
            if selected then
                hand(sx - handW + 2, sy + (h - handW * 0.9) / 2, handW * 0.9)
            end

            g.SetCursorPos({ x0, y0 + h })
            g.Dummy({ 1, s(6) })
        end)
        ::skip::
    end
end

local FOE_TARGETS = { TARGET = true, TOP_ENMITY = true }

-- where the sheet's Attack rule sits among the rules of the set being shown: after the last set rule whose action also comes before it in the sheet
local function pc_attack_info(d)
    local m = M.mate()
    if not m or (m.slot or 0) ~= 0 or not K then return end
    local job = tostring(m.job or ''):upper()
    if not S.sheet or not S.sheet.loaded then pcall(M.sheet_load) end
    local sheet = S.sheet and S.sheet.jobs and S.sheet.jobs[job]
    if not sheet then return end
    local list = K.rules(sheet)
    local atkIdx
    for i, r in ipairs(list) do
        if tostring(r.Type or ''):lower() == 'attack' then atkIdx = i end
    end

    local match = {}
    for i, r in ipairs(d.rules) do
        local _, _, act = M.rule_parts(r, S.cat or {})
        act = pc_norm(act)
        for si, sr in ipairs(list) do
            if si ~= atkIdx and not match[i] then
                local acts = sr.Actions or (sr.Action and { sr.Action }) or {}
                if type(acts) ~= 'table' then acts = { acts } end
                for _, nm in ipairs(acts) do
                    local k = pc_norm(nm)
                    if #k >= 4 and act:find(k, 1, true) then match[i] = si end
                end
            end
        end
    end

    local pos
    if atkIdx then
        pos = 1
        for i = 1, #d.rules do
            if match[i] and match[i] < atkIdx then pos = i + 1 end
        end
    end

    return job, sheet, list, atkIdx, pos, match
end

-- move the Attack rule one place up (-1) or down (+1) among the set's rules, and save the sheet
local function pc_attack_move(d, delta)
    local job, sheet, list, atkIdx, pos, match = pc_attack_info(d)
    if not job or not atkIdx then return end
    local newPos = pos + delta
    if newPos < 1 or newPos > #d.rules + 1 then return end
    local dest
    if newPos == 1 then
        local first
        for _, si in pairs(match) do if not first or si < first then first = si end end
        if not first then return end
        dest = (atkIdx < first) and (first - 1) or first
    else
        local p = newPos - 1
        while p >= 1 and not match[p] do p = p - 1 end
        if p < 1 then return end
        local si = match[p]
        if atkIdx < si then si = si - 1 end
        dest = si + 1
    end

    local atk = table.remove(list, atkIdx)
    table.insert(list, dest, atk)
    K.set_rules(sheet, list)
    sheet.Enabled = true
    M.sheet_save(job)
end

local function rule_list_ffxii(d, cat, readonly, height)
    local g = imgui()
    local t = M.theme
    child('##gr-rules', { 0, height }, function()
        local lh = g.GetTextLineHeight and g.GetTextLineHeight() or s(16)
        local h = math.max(s(32), lh + s(12))
        local handW = h
        local arrowW = s(30)   -- left column: move up. right column: move down.
        local rowW = math.max(s(300), available())
        local barsW = rowW - handW - arrowW * 2 - s(10)
        local w1 = math.floor(barsW * 0.58)
        local gap = s(8)
        local w2 = barsW - w1 - gap
        local onW = s(86)

        -- your character: the list is the job sheet itself (every rule it runs, Auto attack among them), not the rules of the chosen preset
        local pcJob, pcSheet = PC.now()
        if pcJob then
            PC.rows_ffxii(pcJob, pcSheet, { h = h, handW = handW, arrowW = arrowW, barsW = barsW, w1 = w1, w2 = w2, gap = gap, onW = onW, lh = lh })
            move_rows_ffxii(d, { h = h, handW = handW, w1 = w1, w2 = w2, gap = gap, onW = onW, lh = lh })
            return
        end

        -- AUTO ATTACK: the same built-in gambit for every character (it is not one of the numbered rules, so it never counts toward the limit).
        -- Your character: the Attack rule of the job sheet. A squad mate: its Melee switch.
        local function auto_row(wantPC, num)
          pcall(function()
            local m = M.mate()
            if not m then return end
            if ((m.slot or 0) == 0) ~= wantPC then return end
            local on, known, flip
            if (m.slot or 0) == 0 then
                local job = tostring(m.job or ''):upper()
                if not S.sheet or not S.sheet.loaded then pcall(M.sheet_load) end
                local sh = S.sheet
                local sheet = sh and sh.jobs and sh.jobs[job]
                if not sheet then return end
                local atk
                for _, r in ipairs(K.rules(sheet)) do
                    if tostring(r.Type or ''):lower() == 'attack' then atk = r end
                end

                if not atk then return end
                on, known = atk.Enabled == true, true
                flip = function()
                    atk.Enabled = atk.Enabled ~= true
                    sheet.Enabled = true
                    M.sheet_save(job)
                end
            else
                if not S.beh or S.beh.slot ~= m.slot then
                    if not M.busy() then M.beh_load(m.slot) end
                    return
                end

                if not S.beh.loaded then return end
                on, known = S.beh.vals.sw_melee ~= 'off', true
                flip = function()
                    if not M.busy() then M.beh_send(m.slot, 'sw_melee', on and 'off' or 'on', 'Auto attack ' .. (on and 'off' or 'on')) end
                end
            end

            if not known then return end
            g.PushID('gr-autoattack')
            local okId, errId = pcall(function()
                local x0, y0 = g.GetCursorPosX(), g.GetCursorPosY()
                local tint = on and t.ally or t.idle
                local bx = x0 + arrowW + handW
                g.SetCursorPos({ bx, y0 })
                local sp = screen_pos()
                local sx, sy = sp[1] or sp.x, sp[2] or sp.y
                pill(w1, h, tint, false)
                g.SetCursorPos({ bx + w1 + gap, y0 })
                pill(w2, h, tint, false)
                g.SetCursorPos({ bx, y0 })
                if bar('##aa-on', false, h, w1 + gap + w2, nil, true) then flip() end
                tooltip('Auto attack: when a foe is engaged, this character attacks it. Click to switch it ON or OFF. The same for every character.')
                local ty = sy + (h - lh) / 2
                local col = on and t.text or t.muted
                local function put(x, text, color)
                    if not otext(x, ty, text, color) then
                        g.SetCursorScreenPos({ x, ty })
                        colored(color, text)
                    end
                end

                put(sx + s(12), on and 'ON' or 'OFF', on and t.cursor or t.muted)
                if num then
                    local numOk = pcall(function()
                        local draw = g.GetWindowDrawList()
                        local fs = (g.GetFontSize and g.GetFontSize() or lh) * 1.5
                        draw:AddText(g.GetFont(), fs, { sx + s(70), sy + (h - fs) / 2 }, u32({ 1, 1, 1, on and 0.32 or 0.18 }), tostring(num))
                    end)
                    if not numOk then put(sx + s(70), tostring(num), t.muted) end
                end

                put(num and (sx + s(70) + s(50)) or (sx + onW + s(34)), fit_px('Foe engaged: Auto attack', w1 - onW - s(44)), col)
                put(sx + w1 + gap + h + s(4), fit_px('Attack the foe', w2 - h - s(14)), col)
                if wantPC and num then
                    local function arrow(px, id, up, enabled, tip)
                        g.SetCursorPos({ px, y0 })
                        local ap = screen_pos()
                        local ax0, ay0 = ap[1] or ap.x, ap[2] or ap.y
                        local hit = bar(id, false, h, arrowW - s(2), nil, true)
                        tooltip(tip)
                        pcall(function()
                            local draw = g.GetWindowDrawList()
                            local cx, cy, rr = ax0 + (arrowW - s(2)) / 2, ay0 + h / 2, h * 0.22
                            local col2 = u32(enabled and { 1, 1, 1, 0.85 } or { 1, 1, 1, 0.2 })
                            if up then
                                draw:AddTriangleFilled({ cx, cy - rr }, { cx - rr, cy + rr * 0.8 }, { cx + rr, cy + rr * 0.8 }, col2)
                            else
                                draw:AddTriangleFilled({ cx - rr, cy - rr * 0.8 }, { cx + rr, cy - rr * 0.8 }, { cx, cy + rr }, col2)
                            end
                        end)
                        return hit and enabled
                    end

                    if arrow(x0, '##aa-up', true, num > 1, 'Move Auto attack up: it is checked sooner.') then pc_attack_move(d, -1) end
                    if arrow(bx + barsW + s(4), '##aa-dn', false, num <= #d.rules, 'Move Auto attack down: it is checked later.') then pc_attack_move(d, 1) end
                end

                g.SetCursorPos({ x0, y0 + h })
                g.Dummy({ 1, s(6) })
            end)
            g.PopID()
            if not okId then error(errId, 0) end   -- the pop above ran either way
          end)
        end

        auto_row(false)   -- a squad mate: its Melee behavior, shown first

        if #d.rules == 0 and not d.jobOnly then
            note('No gambits yet. Press Add gambit.')
        end

        local _, _, _, _, pcPos = pc_attack_info(d)
        for i, r in ipairs(d.rules) do
            if pcPos == i then auto_row(true, pcPos) end
            g.PushID('gr-rule-' .. i)
            scoped(nil, function() g.PopID() end, function()
                local selected = S.sel == i and not S.mvSel
                local off = r.on == false
                local x0, y0 = g.GetCursorPosX(), g.GetCursorPosY()
                local dy, flash = M.anim_dy(i, h + s(6))   -- snap-in: rows below an insert slide, the new row flashes (time based)
                y0 = y0 + dy
                local tint = off and t.idle or (FOE_TARGETS[r.target or ''] and t.foe or t.ally)
                local bx = x0 + arrowW + handW

                g.SetCursorPos({ bx, y0 })
                local sp = screen_pos()
                local sx, sy = sp[1] or sp.x, sp[2] or sp.y
                pill(w1, h, tint, selected)
                g.SetCursorPos({ bx + w1 + gap, y0 })
                pill(w2, h, tint, selected)

                -- the ON / OFF label switches the gambit; the rest of the bar selects it
                g.SetCursorPos({ bx, y0 })
                if bar('##on', false, h, onW, nil, true) and not readonly and not r.opaque then
                    M.op_toggle(d, i)
                end

                tooltip(r.opaque and 'This gambit uses options this editor cannot show. It is kept exactly as it is.'
                    or 'Click: switch this gambit ON or OFF.')
                g.SetCursorPos({ bx + onW, y0 })
                if bar('##cond', selected, h, w1 - onW, tint, true) then S.sel, S.mvSel = i, nil end
                g.SetCursorPos({ bx + w1 + gap, y0 })
                if bar('##act', selected, h, w2, tint, true) then S.sel, S.mvSel = i, nil end

                local ty = sy + (h - lh) / 2
                local txt = off and t.muted or (selected and t.gold or t.text)
                local function put(x, text, color)
                    if not otext(x, ty, text, color) then
                        g.SetCursorScreenPos({ x, ty })
                        colored(color, text)
                    end
                end

                -- a big faded slot number in the bar, like the original
                local numCol = { 1, 1, 1, off and 0.18 or 0.32 }
                local numX = sx + s(70)   -- well right of the ON / OFF word
                local textX = math.max(sx + onW + s(34), numX + s(50))
                local numOk = pcall(function()
                    local draw = g.GetWindowDrawList()
                    local fs = (g.GetFontSize and g.GetFontSize() or lh) * 1.5
                    draw:AddText(g.GetFont(), fs, { numX, sy + (h - fs) / 2 }, u32(numCol), tostring(i + ((pcPos and i >= pcPos) and 1 or 0)))
                end)
                if not numOk then
                    put(numX, tostring(i + ((pcPos and i >= pcPos) and 1 or 0)), t.muted)
                end

                put(sx + s(12), off and 'OFF' or 'ON', off and t.muted or t.cursor)

                if r.opaque then
                    put(textX, fit_px('[kept]  ' .. M.rule_summary(r, cat), w1 - (textX - sx) - s(10)), t.bad)
                else
                    local who, when, act = M.rule_parts(r, cat)
                    local line = (when == 'Always') and who or (who .. ': ' .. when)
                    put(textX, fit_px(line, w1 - (textX - sx) - s(10)), txt)
                    -- the action bar starts with the round pointer bead
                    local ax = sx + w1 + gap
                    local pic = action_icon(r)
                    if pic then
                        pcall(function()
                            local isz = h * 0.62
                            g.GetWindowDrawList():AddImage(pic.ptr, { ax + (h - isz) / 2, sy + (h - isz) / 2 }, { ax + (h + isz) / 2, sy + (h + isz) / 2 })
                        end)
                    end

                    if not pic then pcall(function()
                        local draw = g.GetWindowDrawList()
                        local cx, cy, rad = ax + h * 0.5, sy + h * 0.5, h * 0.30
                        draw:AddCircleFilled({ cx, cy }, rad, u32({ 0.96, 0.97, 1, 0.95 }), 16)
                        draw:AddTriangleFilled({ cx - rad * 0.35, cy - rad * 0.55 }, { cx - rad * 0.35, cy + rad * 0.55 },
                            { cx + rad * 0.60, cy }, u32(times(tint, 0.55)))
                    end) end
                    put(ax + h + s(4), fit_px(act, w2 - h - s(14)), txt)
                end

                if selected then
                    hand(sx - handW + 2, sy + (h - handW * 0.9) / 2, handW * 0.9)
                    -- the gold outline of the chosen gambit (FFXII)
                    pcall(function()
                        g.GetWindowDrawList():AddRect({ sx - 1, sy - 1 }, { sx + w1 + gap + w2 + 1, sy + h + 1 }, u32(t.gold), h / 2, 0, 1.5)
                    end)
                end

                if flash > 0 then
                    pcall(function()
                        g.GetWindowDrawList():AddRect({ sx - 2, sy - 2 }, { sx + w1 + gap + w2 + 2, sy + h + 2 }, u32(t.gold, flash), h / 2, 0, 2)
                    end)
                end

                -- up arrow in the left column, down arrow in the right column (they move THIS gambit)
                if not readonly and not r.opaque then
                    local function arrow(px, id, up, enabled, tip)
                        g.SetCursorPos({ px, y0 })
                        local ap = screen_pos()
                        local ax0, ay0 = ap[1] or ap.x, ap[2] or ap.y
                        local hit = bar(id, false, h, arrowW - s(2), nil, true)
                        tooltip(tip)
                        pcall(function()
                            local draw = g.GetWindowDrawList()
                            local cx, cy, rr = ax0 + (arrowW - s(2)) / 2, ay0 + h / 2, h * 0.22
                            local col = u32(enabled and { 1, 1, 1, 0.85 } or { 1, 1, 1, 0.2 })
                            if up then
                                draw:AddTriangleFilled({ cx, cy - rr }, { cx - rr, cy + rr * 0.8 }, { cx + rr, cy + rr * 0.8 }, col)
                            else
                                draw:AddTriangleFilled({ cx - rr, cy - rr * 0.8 }, { cx + rr, cy - rr * 0.8 }, { cx, cy + rr }, col)
                            end
                        end)
                        return hit and enabled
                    end

                    if arrow(x0, '##up', true, i > 1, 'Move this gambit up: it is checked sooner.') then
                        S.sel, S.mvSel = M.op_move(d, i, -1), nil
                    end

                    if arrow(bx + barsW + s(4), '##dn', false, i < #d.rules, 'Move this gambit down: it is checked later.') then
                        S.sel, S.mvSel = M.op_move(d, i, 1), nil
                    end
                end

                g.SetCursorPos({ x0, y0 - dy + h })
                g.Dummy({ 1, s(6) })
                if S.checks[i] then
                    wrapped(t.bad, 'Gambit ' .. i .. ' is left out for this mate now: ' .. M.readable(S.checks[i]))
                end
            end)
        end

        if pcPos == nil or pcPos > #d.rules then auto_row(true, pcPos or (#d.rules + 1)) end   -- your character: the sheet's Attack rule, a numbered gambit you can move

        -- EVERY other rule of the job sheet (weapon skills, buffs, cures...) that the set does not hold: shown as numbered gambits after the set's rules, switchable and movable
        pcall(function()
            local job, sheet, list, atkIdx, _, match = pc_attack_info(d)
            if not job then return end
            local inSet = {}
            for _, si in pairs(match) do inSet[si] = true end
            local extras = {}
            for si, r in ipairs(list) do
                if si ~= atkIdx and not inSet[si] then extras[#extras + 1] = si end
            end

            local base = #d.rules + (atkIdx and 1 or 0)
            for k, si in ipairs(extras) do
                local r = list[si]
                local num = base + k
                g.PushID('gr-sheetrule-' .. si)
                local okId, errId = pcall(function()
                    local on = r.Enabled ~= false
                    local x0, y0 = g.GetCursorPosX(), g.GetCursorPosY()
                    local tint = on and (tostring(r.Target or ''):lower() == 'enemy' and t.foe or t.ally) or t.idle
                    local bx = x0 + arrowW + handW
                    g.SetCursorPos({ bx, y0 })
                    local sp = screen_pos()
                    local sx, sy = sp[1] or sp.x, sp[2] or sp.y
                    pill(w1, h, tint, false)
                    g.SetCursorPos({ bx + w1 + gap, y0 })
                    pill(w2, h, tint, false)
                    g.SetCursorPos({ bx, y0 })
                    if bar('##sr-on', false, h, w1 + gap + w2, nil, true) then
                        r.Enabled = not on
                        sheet.Enabled = true
                        M.sheet_save(job)
                    end

                    tooltip('A gambit of your Gambit List that this set does not list. Click: switch it ON or OFF (saved at once).')
                    local ty = sy + (h - lh) / 2
                    local col = on and t.text or t.muted
                    local function put(x, text, color)
                        if not otext(x, ty, text, color) then
                            g.SetCursorScreenPos({ x, ty })
                            colored(color, text)
                        end
                    end

                    local who = ({ self = 'Me', enemy = 'Foe', party = 'Party' })[tostring(r.Target or ''):lower()] or tostring(r.Target or 'Me')
                    local when = {}
                    if tostring(r.Type or ''):lower() == 'ws_auto' or tostring(r.Type or ''):lower() == 'ws' then when[#when + 1] = 'TP at ' .. tostring(r.TP or 1000) end
                    if r.SelfTPAbove then when[#when + 1] = 'TP above ' .. tostring(r.SelfTPAbove) end
                    if r.SelfHPAbove then when[#when + 1] = 'HP above ' .. tostring(r.SelfHPAbove) .. '%' end
                    if r.SelfHPBelow then when[#when + 1] = 'HP below ' .. tostring(r.SelfHPBelow) .. '%' end
                    if r.MissingBuff then when[#when + 1] = 'no ' .. tostring(r.MissingBuff) end
                    local act = r.Action or (r.Actions and r.Actions[1])
                    local ty2 = tostring(r.Type or ''):lower()
                    if ty2 == 'ws_auto' then act = 'Best weapon skill' end
                    act = tostring(act or r.Label or r.Id or 'rule')
                    put(sx + s(12), on and 'ON' or 'OFF', on and t.cursor or t.muted)
                    pcall(function()
                        local draw = g.GetWindowDrawList()
                        local fs = (g.GetFontSize and g.GetFontSize() or lh) * 1.5
                        draw:AddText(g.GetFont(), fs, { sx + s(70), sy + (h - fs) / 2 }, u32({ 1, 1, 1, on and 0.32 or 0.18 }), tostring(num))
                    end)
                    put(sx + s(120), fit_px(who .. ': ' .. (#when > 0 and table.concat(when, ', ') or 'Always'), w1 - s(130)), col)
                    put(sx + w1 + gap + h + s(4), fit_px(act, w2 - h - s(14)), col)
                    -- up / down: swap with the neighbouring extra rule in the sheet
                    local function arrow(px, id, up, enabled, tip)
                        g.SetCursorPos({ px, y0 })
                        local ap = screen_pos()
                        local ax0, ay0 = ap[1] or ap.x, ap[2] or ap.y
                        local hit = bar(id, false, h, arrowW - s(2), nil, true)
                        tooltip(tip)
                        pcall(function()
                            local draw = g.GetWindowDrawList()
                            local cx, cy, rr = ax0 + (arrowW - s(2)) / 2, ay0 + h / 2, h * 0.22
                            local col2 = u32(enabled and { 1, 1, 1, 0.85 } or { 1, 1, 1, 0.2 })
                            if up then
                                draw:AddTriangleFilled({ cx, cy - rr }, { cx - rr, cy + rr * 0.8 }, { cx + rr, cy + rr * 0.8 }, col2)
                            else
                                draw:AddTriangleFilled({ cx - rr, cy - rr * 0.8 }, { cx + rr, cy - rr * 0.8 }, { cx, cy + rr }, col2)
                            end
                        end)
                        return hit and enabled
                    end

                    local function swap(other)
                        list[si], list[other] = list[other], list[si]
                        K.set_rules(sheet, list)
                        sheet.Enabled = true
                        M.sheet_save(job)
                    end

                    if arrow(x0, '##sr-up', true, k > 1, 'Move this gambit up: it is checked sooner.') then swap(extras[k - 1]) end
                    if arrow(bx + barsW + s(4), '##sr-dn', false, k < #extras, 'Move this gambit down: it is checked later.') then swap(extras[k + 1]) end
                    g.SetCursorPos({ x0, y0 + h })
                    g.Dummy({ 1, s(6) })
                end)
                g.PopID()
                if not okId then error(errId, 0) end   -- the pop above ran either way
            end
        end)
        move_rows_ffxii(d, { h = h, handW = handW, w1 = w1, w2 = w2, gap = gap, onW = onW, lh = lh })
    end)
end

local function rule_list_main(d, cat, readonly, height)
    if M.theme.ffxii and not S.ffxiiFailed then
        local ok, err = pcall(rule_list_ffxii, d, cat, readonly, height)
        if ok then
            return
        end

        -- a missing ImGui call must never take the editor down: remember it, say why once, draw the plain list from now on
        S.ffxiiFailed = true
        if M.report then pcall(M.report, 'ffxii list', err) end -- the full error: /gambit errors, errors.log
        say('The FFXII list could not be drawn, so the plain list is shown. Press Copy at the bottom of the window to copy the details.', false)
    end

    rule_list_plain(d, cat, readonly, height)
end

-- choosing a set in the list opens it; unsaved edits are never thrown away silently
local function select_set(num)
    if S.selectedSet == num then
        return
    end

    local d = S.draft
    if d and d.dirty and not d.readonly and d.num ~= num then
        say('You have unsaved changes. Save first, or press Open to discard them and open ' .. (set_name_of(num) or 'the other set') .. '.', false)
        S.selectedSet = num
        return
    end

    S.selectedSet = num
    S.confirmDelete = nil
    M.open_set(num, false)
    S.sel = 1
end

-- true while the chosen mate's Rule Sets or choices are still on their way from the server
local function mate_loading()
    if os.clock() - (S.loadStart or 0) > 15 then   -- never stuck: after 15 s show whatever is there
        return false
    end

    return S.setsReady == false or S.catLoading == true
end

local function loading_note(what)
    local dots = string.rep('.', math.floor(os.clock() * 3) % 4)
    colored(M.theme.gold, 'Loading ' .. tostring(what) .. dots)
    note('Reading the Gambit Lists and choices from the server.')
end

-- the 'Alliance Gambits (coming soon)' line is gone from the window; nothing stands in its place. alliance_entry stays as the one
-- call both views make under the left Gambit Lists, and it now draws only the Encounter section (while inside a battlefield).
-- 'Encounter': a section under the left Gambit Lists that appears ONLY while the engine says the player stands in a battlefield ([gown-battle] in=1,
-- gambits_gown_bridge battle()). It names the fight, shows its numbers (boss HP, adds, time left, phase) and lists the encounter lines the engine runs
-- first for every mate in it (gr_encounters.lua, generated from core/server/gown_battle_data.lua). A battlefield without a list says so. Display only.
M.ENCOUNTER_HELP = "Encounter lines stack on top of every mate's job list while you are inside this battlefield, and run first. They go away when the fight ends."
M.clock_text = function(sec)
    sec = tonumber(sec)
    if sec == nil then return '-' end
    return string.format('%d:%02d', math.floor(sec / 60), sec % 60)
end

M.encounter_state = function()
    local B = M.gown and M.gown.bridge and M.gown.bridge() or nil
    local b = B and B.battle and B.battle() or nil
    if b == nil or not b.inside then return nil end
    local enc
    local E = Vm and Vm.ENCOUNTERS
    for _, e in ipairs(E and E.encounters or {}) do
        if e.key == b.key then enc = e end
    end

    return b, enc
end

M.encounter_entry = function()
    local b, enc = M.encounter_state()
    if b == nil then return end
    local g = imgui()
    if g.Dummy then g.Dummy({ 1, s(6) }) end
    heading('Encounter')
    tooltip(M.ENCOUNTER_HELP)
    colored(M.theme.gold, b.name or 'A battlefield')
    local bits = {}
    if b.boss then bits[#bits + 1] = string.format('%s %s', b.boss, b.hp and (b.hp .. '%') or '') end
    if (b.adds or 0) > 0 then bits[#bits + 1] = string.format('%d adds', b.adds) end
    if b.left then bits[#bits + 1] = 'time left ' .. M.clock_text(b.left) end
    if enc and #enc.phases > 0 then bits[#bits + 1] = 'phase ' .. tostring(b.phase or 1) end
    if b.form then bits[#bits + 1] = 'changed form' end
    if #bits > 0 then wrapped(M.theme.secondary, table.concat(bits, ', ')) end
    if enc == nil then
        wrapped(M.theme.muted, 'No encounter list for this battlefield yet. Your job lists run as usual.')
        return
    end

    for _, ln in ipairs(enc.lines) do
        local who = ln.jobs and (' (' .. table.concat(ln.jobs, ', ') .. ')') or ''
        wrapped(M.theme.secondary, '- ' .. ln.label .. who)
    end
end

M.alliance_entry = function()
    if M.encounter_entry then pcall(M.encounter_entry) end
end

-- ---------------------------------------------------------------- one ON / OFF switch on every Gambit List row
-- ON makes that list the one the character runs, OFF puts it back to the job default; one list per character. Your own lists: the job sheet (activate_pc_level
-- writes <job>.lua in the player rules folder and the player lane reads it), a squad mate's lists: `!squad ruleset <slot> <num|off>` (M.assign, read back from the
-- server) or, for the Starter / Standard / Full rows of the engine, `!gown load <slot> <tier>`. M.listPending shows the press at once, before the file or the server answers.
M.listPending = M.listPending or {}
M.LIST_SW_W = 46
function M.list_on(mate, num)
    local p = M.listPending[mate.slot or 0]
    if p and now() - p.at < 15 then return p.num == num end
    return num ~= nil and num > 0 and num == chosen_of(mate)
end

function M.list_pending(mate, num)
    M.listPending[mate.slot or 0] = { num = num, at = now() }
end

-- the switch itself, drawn like the ON / OFF of a gambit row (the same pill, the same ON / OFF word); returns true when pressed.
-- left = true: at the start of the row (the row's name follows it on the same line, see M.list_lead); otherwise on the same line as what was drawn before.
function M.list_switch(on, key, rowH, tip, left)
    local g = imgui()
    local t = M.theme
    if not left then g.SameLine(0, s(4)) end
    local w = s(M.LIST_SW_W)
    local cx, cy = g.GetCursorPosX(), g.GetCursorPosY()
    local sp = screen_pos()
    local sx, sy = sp[1] or sp.x, sp[2] or sp.y
    pill(w, rowH, on and t.ally or t.idle, false)
    g.SetCursorPos({ cx, cy })
    local pressed = bar('##gr-lsw-' .. tostring(key), false, rowH, w, nil, true)
    tooltip(tip or 'Use this list')
    local lh = (g.GetTextLineHeight and g.GetTextLineHeight()) or s(16)
    local word = on and 'ON' or 'OFF'
    local tx = sx + math.floor((w - text_w(word)) / 2)
    if not otext(tx, sy + (rowH - lh) / 2, word, on and t.cursor or t.muted) then
        g.SetCursorScreenPos({ tx, sy + (rowH - lh) / 2 })
        colored(on and t.cursor or t.muted, word)
        g.SetCursorPos({ cx + w, cy })
    end
    return pressed
end

-- the switch at the START of a list row, then the row's name on the same line: the row is `[ON] name ..... (G)`, never the other way round
function M.list_lead(on, key, rowH, tip)
    local pressed = M.list_switch(on, key, rowH, tip, true)
    imgui().SameLine(0, s(6))
    return pressed
end

-- the press on a row of the Gambit List box (sets_panel): your character or a squad mate
function M.list_toggle(mate, set)
    local slot = mate.slot or 0
    local job = tostring(mate.job or ''):upper()
    local active = M.list_on(mate, set.num)
    if slot == 0 then
        local tier = tostring(set.id or ''):match('^pc%.(%a+)%.') or ({ Beginner = 'beginner', Intermediate = 'intermediate', Advanced = 'advanced' })[tostring(set.name or ''):match(', (%a+)$') or '']
        if active then
            M.list_pending(mate, 0)
            M.deactivate_pc(job)
        elseif tier then
            M.list_pending(mate, set.num)
            M.activate_pc_level(job, tier)
        else
            -- the job list's own switch: switch the level that is ON off, and the job list runs again
            M.list_pending(mate, 0)
            M.deactivate_pc(job)
            say(string.format('%s now uses your %s job list.', mate.name, job), true)
        end
    else
        M.list_pending(mate, active and 0 or set.num)
        M.assign(slot, (not active) and set.num or nil)
    end
end

local function sets_panel(mate, listH)
    local g = imgui()
    -- a squad mate: the job's four sets from the local data (instant); the server's Rule Sets only in the Squad Rule Sets view
    if M.eng_sets_list and (mate.slot or 0) ~= 0 and M.Rv and not (S.legacyRules and M.gsq_on())
        and not (S.draft and tostring(S.draft.job or ''):upper() == tostring(mate.job or ''):upper()) then
        local ok, res = pcall(M.eng_sets_list, mate, listH)
        if ok and res then return end
    end
    heading(mate.job .. ' Gambit Lists')
    wrapped(M.theme.secondary, string.format('%s now uses: %s', mate.name, (M.listPending[mate.slot or 0] and now() - M.listPending[mate.slot or 0].at < 15 and M.listPending[mate.slot or 0].num ~= 0 and (set_name_of(M.listPending[mate.slot or 0].num) or 'a custom set')) or (chosen_of(mate) > 0 and (set_name_of(chosen_of(mate)) or 'a custom set'))
        or ((mate.slot or 0) ~= 0 and mate.sub and ('its ' .. tostring(mate.job) .. ' job Gambit List, then its ' .. tostring(mate.sub) .. ' sub job Gambit List') or 'its job Gambit List')))
    -- the selected set (needed for the button under the heading)
    local sel
    for _, set in ipairs(S.sets) do
        if set.num == S.selectedSet then
            sel = set
        end
    end

    -- Activate Rule Set / Deactivate Rule Set: one button under the heading, for the player and for every mate
    local activeNum = chosen_of(mate)
    local isActive = sel ~= nil and activeNum > 0 and sel.num == activeNum
    if mate.slot == 0 then
        local tierOf = sel and (tostring(sel.id or ''):match('^pc%.(%a+)%.') or ({ Beginner = 'beginner', Intermediate = 'intermediate', Advanced = 'advanced' })[tostring(sel.name or ''):match(', (%a+)$') or '']) or nil
        local jobOf = tostring(mate.job or ''):upper()
        if isActive and jobOf ~= '' then
            if button('Deactivate Gambit List##gr-pc-deactivate') then M.deactivate_pc(jobOf) end
            tooltip('Switches your ' .. jobOf .. ' gambits off (the Gambit List ' .. jobOf .. '.lua is saved as OFF). Pick a level and press Activate Gambit List to switch it on again.')
            M.chip_after('assign:0')
        elseif tierOf and jobOf ~= '' then
            if button('Activate Gambit List##gr-pc-activate') then M.activate_pc_level(jobOf, tierOf) end
            tooltip('Switches your ' .. jobOf .. ' gambits to this level and saves ' .. jobOf .. '.lua: the gambits of this level go ON (only what your job and sub job have learned), the rest OFF.')
            M.chip_after('assign:0')
        else
            wrapped(M.theme.secondary, 'Pick a Starter / Standard / Full gambit list for you, then Activate Gambit List.')
        end
    elseif sel then
        if isActive then
            if button('Deactivate Gambit List##gr-assign') then M.assign(mate.slot, nil) end
            tooltip(mate.name .. ' stops using ' .. tostring(sel.name) .. ' and runs her ' .. mate.job .. ' Gambit List again. Then press Activate Gambits Revamped.')
            M.chip_after('assign:' .. tostring(mate.slot))
        else
            if button('Activate Gambit List##gr-assign') then M.assign(mate.slot, sel.num) end
            tooltip('Make ' .. tostring(sel.name) .. ' the active gambits for ' .. mate.name .. ' (the yellow G marks the active one). Then press Activate Gambits Revamped.')
            M.chip_after('assign:' .. tostring(mate.slot))
        end
    else
        wrapped(M.theme.secondary, 'Pick a Gambit List below to activate it.')
    end

    child('##gr-sets', { 0, math.max(s(60), (listH or s(150)) - s(34)) }, function()
        if mate_loading() then
            loading_note(mate.name)
            return
        end

        if #S.sets == 0 then
            note('No ' .. mate.job .. ' Gambit Lists yet. Press New.')
        end

        -- the "You" presets (ids pc.<tier>.<job>) belong to the player only: the You row lists them, a squad mate never does
        local isYou = (mate.slot or 0) == 0
        local shown = 0
        for _, set in ipairs(S.sets) do
            local pcSet = string.sub(tostring(set.id or ''), 1, 3) == 'pc.'
            if pcSet ~= isYou then goto continue end
            if tostring(set.name or ''):match('%f[%a]Classic%f[%A]') then goto continue end   -- Classic is not in release 1
            shown = shown + 1
            local mine = string.find(set.flags, 'o', 1, true) ~= nil
            local ro = string.find(set.flags, 'r', 1, true) ~= nil
            local label = tostring(set.name)
            local selected = S.selectedSet == set.num
            local rowH = s(26)
            local swOn = M.list_on(mate, set.num)
            if M.list_lead(swOn, 'set' .. set.num, rowH, swOn and 'Using this list: press to switch it OFF (back to the job default)' or 'Use this list') then
                M.list_toggle(mate, set)
            end
            local rowPos = screen_pos()
            local rx, ry = rowPos[1] or rowPos.x, rowPos[2] or rowPos.y
            local rowW = math.max(s(120), available())      -- the ON / OFF switch is at the start of the row (list_lead)
            if M.theme.ffxii then
                if option_row(label, selected, rowW, rowH, 'set' .. set.num) then
                    select_set(set.num)
                end
            else
                local list = {}
                if selected then
                    list = { { 'ImGuiCol_Header', M.theme.rowSel }, { 'ImGuiCol_HeaderHovered', times(M.theme.rowSel, 1.25) } }
                end

                with_colors(list, function()
                    if g.Selectable(label .. '##gr-set-' .. set.num, selected, 0, { rowW, 0 }) then
                        select_set(set.num)
                    end
                end)
            end

            tooltip(string.format('%s\n%d gambits, %s%s%s', set.name, set.rules,
                mine and 'yours' or 'written by hand (copy it to change it)', ro and ', read-only' or '',
                M.list_on(mate, set.num) and ('\n(G) ' .. mate.name .. ' is using this set') or ''))
            do
                local bs = math.min(rowH + s(10), M.g_size(s(24)))          -- the G is bigger than a text line
                local st = M.list_on(mate, set.num) and M.g_state(mate) or 'off'
                if M.list_on(mate, set.num) and st == 'off' then st = 'loaded' end   -- the set she is assigned: gold, static
                M.g_draw(rx + rowW - bs - s(6), ry + (rowH - bs) / 2, bs, st)
            end
            ::continue::
        end

        if shown == 0 and #S.sets > 0 then
            note(isYou and 'No "You" gambit lists for this job yet.' or 'No Gambit Lists for this mate yet. Press New.')
        end
    end)

    if mate.slot ~= 0 and sel then
        local checkLabel = mate.out and 'Check' or ('Check (' .. mate.name .. ' not summoned)')
        same_if_fits(s(80))
        if button(checkLabel .. '##gr-check') then M.check_set(mate.slot, sel.num) end
        tooltip('Which gambits ' .. mate.name .. ' would leave out now, and why. The server checks with ' .. mate.name
            .. '\'s current level and sub job, so ' .. mate.name .. ' must be called (out).'
            .. (mate.out and '' or ('\nThe last Refresh showed ' .. mate.name .. ' not summoned: summon ' .. mate.name .. ', press Refresh, then Check.'))
            .. ' Check never summons anyone.')
    end

    g.Dummy({ 1, s(6) })
    if button('New##gr-new') then
        M.new_set(mate.job)
        S.sel = 1
    end

    tooltip('A new ' .. mate.job .. ' Gambit List (saved only when you press Save).')
    if sel then
        same_if_fits(s(60))
        if button('Open##gr-open') then
            M.open_set(sel.num, false)
            S.sel = 1
        end

        same_if_fits(s(60))
        if button('Copy##gr-copy') then
            M.open_set(sel.num, true)
            S.sel = 1
        end

        tooltip('A new set of your own with the same gambits.')
        if string.find(sel.flags, 'o', 1, true) and not string.find(sel.flags, 'r', 1, true) then
            same_if_fits(s(110))
            if S.confirmDelete == sel.num then
                with_colors({ { 'ImGuiCol_Button', M.theme.bad }, { 'ImGuiCol_ButtonHovered', times(M.theme.bad, 1.15) } }, function()
                    if button('Really delete?##gr-del2') then
                        S.confirmDelete = nil
                        M.delete_set(sel.num, sel.rev)
                    end
                end)
            elseif button('Delete##gr-del') then
                S.confirmDelete = sel.num
            end
        end
    end

    g.Dummy({ 1, s(10) })
    g.Separator()
    g.Separator()
    if not M.theme.ffxii or S.ffxiiScreenFailed then
    heading('Share')
    if button('Import...##gr-import') then
        S.importOpen = not S.importOpen
        pcall(M.write_template)
        S.exportFiles = M.list_exports()
    end

    tooltip('Load a Gambit List from a Lua file in config/addons/GambitsRevamped/exports/ as a new draft for ' .. mate.name .. '.')
    if S.importOpen then
        if #(S.exportFiles or {}) == 0 then
            note('No Gambit List files in the exports folder yet. Use Export, or copy a file in.')
        end

        for _, file in ipairs(S.exportFiles or {}) do
            if bar(file .. '##gr-imp-' .. file, false, s(22)) then
                local d, why = M.import_file(file, mate.job)
                if d then
                    S.importOpen = false
                else
                    say('Import failed: ' .. tostring(why) .. '. Pick another file from the list.', false)
                end
            end
        end
    end

    end

    if S.restorable and not S.draft then
        if button('Restore unsaved draft##gr-restore') then
            S.draft, S.restorable, S.sel = S.restorable, nil, 1
        end
    end
end

-- ---------------------------------------------------------------- editable movement lines (saved beside the Rule Set, live)
M.MOVE_WHERE = { 'backline', 'behind_target', 'behind_partner', 'flank', 'tank_front', 'keep', 'stay_near', 'camp', 'song_range', 'roll_range', 'behind_party', 'indi_radius' }
M.MOVE_WHERE_LABEL = { behind_target = 'Get behind the foe', behind_partner = 'Get behind my partner', flank = 'Flank the foe', tank_front = 'Stand in front of the foe',
    keep = 'Keep off the foe', stay_near = 'Stay near me', camp = 'Go to camp', song_range = 'Songs reach everyone', roll_range = 'Rolls reach everyone',
    behind_party = 'Stay behind the party', indi_radius = 'Stay inside the party', backline = 'Stand side by side with the back line' }
-- what the number in the box means for each kind of movement line (shown after the box and in its tooltip)
M.MOVE_UNIT = {
    backline = { 'yalms apart in the row', 'The back line (healers, nukers, ranged, summoner) stands in one row facing the foe, this many yalms apart, so buffs and cures reach everyone. The bard walks to where songs reach everyone.' },
    behind_target = { 'yalms behind the foe', 'How far behind the foe the mate stands (measured from the foe).' },
    behind_partner = { 'yalms behind your partner', 'How far behind the partner the mate stands.' },
    flank = { 'yalms from the foe, off to the side', 'How far from the foe, at its side.' },
    tank_front = { 'yalms in front of the foe', 'How far in front of the foe the tank stands.' },
    keep = { 'yalms away from the foe (at least)', 'The mate stays at least this far from the foe (casters and ranged).' },
    stay_near = { 'yalms from you (at most)', 'The mate stays within this distance of you.' },
    camp = { 'yalms around camp (at most)', 'The mate stays within this distance of the camp spot.' },
    song_range = { 'yalms from the party (songs reach)', 'The most distance from the party where a song still reaches everyone.' },
    roll_range = { 'yalms from the party (rolls reach)', 'The most distance from the party where a roll still reaches everyone.' },
    behind_party = { 'yalms behind the party', 'How far behind the party the mate stays.' },
    indi_radius = { 'yalms inside the party (radius)', 'The Indi spell radius: the mate stays this close so the party is covered.' },
}
M.MOVE_WHEN = { 'fighting', 'always', 'notfighting', 'foeother', 'foeme', 'custom' }
M.MOVE_WHEN_LABEL = { fighting = 'while fighting', always = 'always', notfighting = 'when not fighting', foeother = 'foe on someone else', foeme = 'foe on me',
    custom = 'special conditions (kept)' }

-- Partner choices for "Get behind my partner": fixed roles, then the mates by name
M.PARTNER_FIXED = { 'foe', 'tank', 'tricker', 'front' }
M.PARTNER_LABEL = { foe = 'Whoever the foe is fighting', tank = 'The tank', tricker = 'The Tricker (you are the tricker)', front = 'The front melee mate' }
local function partner_keys()
    local keys = {}
    for _, k in ipairs(M.PARTNER_FIXED) do keys[#keys + 1] = k end
    for _, m in ipairs(S.mates or {}) do
        if m.name and m.slot ~= 0 and tostring(m.name):match('^[%w_]+$') then keys[#keys + 1] = 'n:' .. m.name end
    end

    return keys
end

local function partner_label(k)
    k = k or 'foe'
    return M.PARTNER_LABEL[k] or (k:match('^n:(.+)$') and ('Mate: ' .. k:match('^n:(.+)$'))) or k
end

-- every request is one /say line of at most M.MAX_LINE bytes. The last word of mvput / mvcall is free text (a label), so it is cut to fit:
-- the server only needs the fixed words, and the window shows the label from the movement kind anyway.
local function fit_last(words)
    local fixed = '/say !gsq ' .. words[1] .. ' 000000000'
    for i = 2, #words - 1 do fixed = fixed .. ' ' .. tostring(words[i]) end
    local room = M.MAX_LINE - #fixed - 1
    local last = tostring(words[#words] or '')
    if #last > room then
        last = room >= 1 and last:sub(1, room):gsub('%s+$', '') or ''
    end
    if last == '' then words[#words] = nil else words[#words] = last end
    return words
end

-- sends the edited movement lines to the server one at a time (the last one saves), then reads them back
function M.save_moves(d)
    local moves, calls = {}, {}
    for _, mv in ipairs(S.moves or {}) do
        if mv.kind == 'move' then
            moves[#moves + 1] = mv
        elseif mv.kind == 'call' then
            calls[#calls + 1] = mv
        end
    end

    if #moves > 24 or #calls > 12 then
        say('Not saved: at most 24 movement lines and 12 call-outs.', false)
        return
    end

    local function finish()
        say('Saved. The mates use it right away.')
        M.load_moves(d)
    end

    local function fail(why)
        if why and why ~= '' and M.report then pcall(M.report, 'server refused the lines', why) end
        say('The server did not take the lines, so nothing is saved. Press Refresh in Options and try again.', false)
    end

    local function send_calls()
        if not S.callsDirty then
            return finish()
        end

        local function step(i)
            local c = calls[i]
            local words
            if #calls == 0 then
                words = { 'mvcall', mv_id(d), '1', '0', '-', '0', '5', 'party', 'fighting', 'none' }
            else
                words = { 'mvcall', mv_id(d), tostring(i), tostring(#calls), (c.id ~= '' and c.id or ('call' .. i)), c.on and '1' or '0',
                    string.format('%d', math.max(1, math.floor(c.range or 5))), c.hold and 'tricker' or 'party', c.when or 'fighting',
                    (tostring(c.label or 'Ready'):gsub('[^%w %-%.,!%?\']', ''):sub(1, 60)) }
            end

            read_request(fit_last(words), function()
                if i < #calls then step(i + 1) else finish() end
            end, fail)
        end

        step(1)
    end

    -- (movement is gambit lines) the window never writes Squads movement rules (mvput) any more: they would move her next to the Gambit
    -- List. Only the call-outs of the Speech tab are saved here.
    return send_calls()
end

function M.reset_moves(d)
    -- (movement is gambit lines) nothing is sent: the Squads movement lines are not run for a mate Gambits owns, and the window does not write them
    say('Movement is part of the Gambit List now: use Restore on a line there.')
end

-- ---------------------------------------------------------------- behavior rows (role, mode, range, wait, weapon skill timing, allowed actions)
-- The same settings the !squad role / mode / range / delay / ws / sw commands change, as rows here. Each change is
-- sent to the server at once (behset); they apply when the mate is called again.
M.BEH_ROWS = {
    { 'role', 'Role', { 'auto', 'tank', 'damage', 'healer', 'support' },
      { auto = 'Auto (from its job)', tank = 'Tank: holds the foe', damage = 'Damage: attacks', healer = 'Healer: cures and raises', support = 'Support: buffs and enfeebles' } },
    { 'mode', 'Mode', { 'balanced', 'aggressive', 'conserve' },
      { balanced = 'Balanced', aggressive = 'Aggressive: heals earlier, holds nothing back', conserve = 'Conserve: heals later, keeps 40% mana' } },
    { 'range', 'Range', { 'auto', 'melee', 'mid', 'far' },
      { auto = 'Its job\'s usual distance', melee = 'Up close', mid = 'Mid range (6 yalms)', far = 'Long range (12 yalms)' } },
    { 'delay', 'Wait before joining', { '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', '10' }, nil },
    { 'wstp', 'Weapon skill', { 'chain', '1000', '1500', '2000', '2500', '3000' },
      { chain = 'Skillchain with the party', ['1000'] = 'At 1000 TP (as soon as it can)', ['1500'] = 'At 1500 TP', ['2000'] = 'At 2000 TP', ['2500'] = 'At 2500 TP', ['3000'] = 'At 3000 TP' } },
}
M.BEH_SWITCHES = { { 'melee', 'Melee' }, { 'ranged', 'Ranged' }, { 'ja', 'Job abilities' }, { 'magic', 'Magic' } }

function M.beh_load(slot)
    if not M.gsq_on() then S.beh = { slot = slot, vals = {}, loaded = true, off = true } return end
    S.beh = { slot = slot, vals = {}, loading = true }
    read_request({ 'behget', tostring(slot) }, function(items)
        local vals = {}
        for _, it in ipairs(items) do
            if it[3] == 'beh' then vals[it[4]] = it[5] end
        end

        if S.beh and S.beh.slot == slot then S.beh.vals, S.beh.loading, S.beh.loaded = vals, false, true end
    end, function(why)
        if S.beh and S.beh.slot == slot then S.beh.loading, S.beh.failed = false, why or 'the server did not answer' end
    end)
end

local function beh_send(slot, key, value, label)
    if not M.gsq_on() then
        say('Behavior is changed through the Squad Gambit List server: Options > Enable Squad Gambit Lists.', 'warn')
        return
    end
    local old = S.beh.vals[key]
    S.beh.vals[key] = value
    read_request({ 'behset', tostring(slot), key, value }, function()
        say('Saved: ' .. label .. '. It applies when the mate is called again.')
    end, function(why)
        S.beh.vals[key] = old
        say('The server did not take that (' .. tostring(why or 'no answer') .. ').', false)
    end)
end

M.beh_send = beh_send

local function beh_rows(mate)
    local g = imgui()
    if not mate or mate.slot == 0 then return end
    if not S.beh or S.beh.slot ~= mate.slot then
        if M.busy() then return end
        M.beh_load(mate.slot)
    end

    colored(M.theme.gold, 'BEHAVIOR')
    same()
    colored(M.theme.muted, 'the same settings as the !squad commands')
    if S.beh.off then
        note('Behavior is read from the Squad Gambit List server: Options > Enable Squad Gambit Lists.')
        return
    end
    if S.beh.failed then
        colored(M.theme.bad, 'Behavior could not be read: ' .. tostring(S.beh.failed))
        if button('Try again##gr-beh-retry') then S.beh = nil end
        return
    end

    if not S.beh.loaded then
        colored(M.theme.muted, 'Reading...')
        return
    end

    local vals = S.beh.vals
    for _, row in ipairs(M.BEH_ROWS) do
        local key, label, list, labels = row[1], row[2], row[3], row[4]
        g.Text(label)
        same()
        width(s(260))
        local cur = vals[key] or list[1]
        local nv = combo('##gr-beh-' .. key, cur, list, function(v)
            if labels and labels[v] then return labels[v] end
            return key == 'delay' and (v == '0' and 'Right away' or (v .. (v == '1' and ' second' or ' seconds'))) or v
        end)
        if nv ~= cur and not M.busy() then beh_send(mate.slot, key, nv, label .. ': ' .. tostring(nv)) end
    end

    g.Text('Allowed actions')
    for _, sw in ipairs(M.BEH_SWITCHES) do
        same()
        local on = { vals['sw_' .. sw[1]] ~= 'off' }
        if g.Checkbox(sw[2] .. '##gr-beh-sw-' .. sw[1], on) and not M.busy() then
            beh_send(mate.slot, 'sw_' .. sw[1], on[1] and 'on' or 'off', sw[2] .. (on[1] and ' on' or ' off'))
        end
    end

    g.Separator()
end

local function moves_panel(d, readonly)
    local g = imgui()
    local WHERE = { behind_target = 'behind the foe', behind_partner = 'behind your partner', flank = 'flank the foe', tank_front = 'in front of the foe',
                    keep = 'keep off the foe', stay_near = 'stay near you', camp = 'at camp', song_range = 'songs reach everyone',
                    roll_range = 'rolls reach everyone', behind_party = 'behind the party', indi_radius = 'inside the party' }
    local TAG = { call = 'CALL', order = 'ORDER', mine = 'MINE', extra = 'ALSO' }
    pcall(beh_rows, M.mate())
    local mid = mv_id(d)
    local editable = mid ~= nil and mid:match('^[%w_%.%-]+$')   -- movement lines are saved beside the set, so a locked rule list does not lock them
    local dirtyNow = false

    local move = 0
    local remove, removedCall
    for idx, mv in ipairs(S.moves) do
        if mv.kind == 'move' and editable then
            move = move + 1
            local before = string.format('%s|%s|%s|%s|%s|%s', tostring(mv.on), mv.where, tostring(mv.range), tostring(mv.hold), mv.when, tostring(mv.partner))
            local on = { mv.on }
            if g.Checkbox('##gr-mv-on' .. idx, on) then
                mv.on = on[1]
            end

            same()
            if S.advanced then
                width(s(190))
                local nw = combo('##gr-mv-where' .. idx, mv.where, M.MOVE_WHERE, function(v) return M.MOVE_WHERE_LABEL[v] or v end)
                if nw ~= mv.where then
                    mv.where, mv.label = nw, M.MOVE_WHERE_LABEL[nw] or nw
                end
            else
                g.Text(M.MOVE_WHERE_LABEL[mv.where] or mv.label or mv.where)
            end

            if mv.where == 'behind_partner' and S.advanced then
                same()
                width(s(200))
                mv.partner = combo('##gr-mv-partner' .. idx, mv.partner or 'foe', partner_keys(), partner_label)
                if mv.partner == 'foe' then mv.partner = nil end
                tooltip('Partner: who this mate lines up behind. Pick a role or a mate by name.')
            elseif mv.where == 'behind_partner' then
                same()
                g.Text('(' .. partner_label(mv.partner) .. ')')
            end

            same()
            width(s(80))
            -- yalms keep their decimals (2.2 stays 2.2): a float box, not a whole-number box
            if g.InputFloat then
                local buf = { tonumber(mv.range) or 0 }
                if g.InputFloat('##gr-mv-y' .. idx, buf, 0, 0, '%.1f') then
                    mv.range = math.max(0, math.min(60, tonumber(buf[1]) or 0))
                end
            else
                local y = tonumber(int_input('##gr-mv-y' .. idx, string.format('%d', math.floor((mv.range or 0) + 0.5)))) or 0
                if math.floor((mv.range or 0) + 0.5) ~= y then
                    mv.range = math.max(0, math.min(60, y))
                end
            end

            same(s(3))
            local unit = M.MOVE_UNIT[mv.where]
            g.Text(unit and unit[1] or 'yalms')
            if unit then tooltip(unit[2]) end
            same()
            if S.advanced then
                width(s(170))
                mv.when = combo('##gr-mv-when' .. idx, mv.when, M.MOVE_WHEN, function(v) return M.MOVE_WHEN_LABEL[v] or v end)
            else
                g.Text('(' .. (M.MOVE_WHEN_LABEL[mv.when] or mv.when) .. ')')
            end

            if S.advanced then
                same()
                local hold = { mv.hold }
                if g.Checkbox('Hold##gr-mv-hold' .. idx, hold) then
                    mv.hold = hold[1]
                end

                tooltip('Hold: the mate stands still there instead of following.')
                same()
                if button('Up##gr-mv-up' .. idx) and idx > 1 and S.moves[idx - 1].kind == 'move' then
                    S.moves[idx], S.moves[idx - 1] = S.moves[idx - 1], S.moves[idx]
                    dirtyNow = true
                    S.movesEdited = true
                end

                same()
                if button('X##gr-mv-del' .. idx) then
                    remove = idx
                end

                tooltip('Remove this line. The first line that fits is used, top to bottom.')
            end

            local after = string.format('%s|%s|%s|%s|%s|%s', tostring(mv.on), mv.where, tostring(mv.range), tostring(mv.hold), mv.when, tostring(mv.partner))
            if before ~= after then
                dirtyNow = true
                S.movesEdited = true
            end
        elseif mv.kind == 'call' and editable then
            local on = { mv.on }
            if g.Checkbox('##gr-cl-on' .. idx, on) then
                mv.on = on[1]
                S.callsDirty, S.movesDirty = true, true
            end

            same()
            g.Text('Says')
            same()
            width(s(300))
            local txt = text_field('##gr-cl-text' .. idx, mv.label, 60)
            if txt ~= mv.label then
                mv.label = txt
                S.callsDirty, S.movesDirty = true, true
            end

            same()
            width(s(70))
            local cd = tonumber(int_input('##gr-cl-cd' .. idx, string.format('%d', math.floor(mv.range or 5)))) or 5
            if cd ~= math.floor(mv.range or 5) then
                mv.range = math.max(1, math.min(120, cd))
                S.callsDirty, S.movesDirty = true, true
            end

            same(s(3))
            g.Text('seconds between repeats')
            tooltip('The shortest time before the mate says this line again.')
            if S.advanced then
                same()
                width(s(150))
                local nw = combo('##gr-cl-when' .. idx, mv.when, M.MOVE_WHEN, function(v) return M.MOVE_WHEN_LABEL[v] or v end)
                if nw ~= mv.when then
                    mv.when = nw
                    S.callsDirty, S.movesDirty = true, true
                end

                same()
                local tr = { mv.hold }
                if g.Checkbox('Tell the Tricker##gr-cl-tr' .. idx, tr) then
                    mv.hold = tr[1]
                    S.callsDirty, S.movesDirty = true, true
                end

                same()
                if button('X##gr-cl-del' .. idx) then
                    remove, removedCall = idx, true
                end
            end
        elseif mv.kind == 'extra' and editable then
            local on = { mv.on }
            if g.Checkbox(mv.label .. '##gr-ex' .. idx, on) and not M.busy() then
                mv.on = on[1]
                local jobName = tostring(d.job or (M.mate() and M.mate().job) or ''):upper()
                read_request({ 'mvextra', jobName, mv.id, mv.on and '1' or '0' }, function()
                    say((mv.on and 'On: ' or 'Off: ') .. mv.label)
                end, function()
                    mv.on = not mv.on
                    say('The server did not take that switch.', false)
                end)
            end

            tooltip('A built-in behavior of the squad. Switching it off takes effect right away for this job.')
        else
            local unit = M.MOVE_UNIT[mv.where]
            local dist = (mv.range or 0) > 0 and string.format('%g %s', mv.range, unit and unit[1] or 'yalms') or ''
            local line
            if S.advanced then
                line = string.format('%s  %s%s%s%s', TAG[mv.kind] or 'MOVE', mv.label, mv.where ~= 'say' and ('  [' .. (WHERE[mv.where] or mv.where)) or '',
                    dist ~= '' and (', ' .. dist) or '', mv.where ~= 'say' and (mv.hold and ', hold]' or ']') or '')
            else
                line = string.format('%s  %s%s', TAG[mv.kind] or 'MOVE', mv.label, dist ~= '' and ('  (' .. dist .. ')') or '')
            end

            colored(mv.on and M.theme.text or M.theme.muted, line)
        end
    end

    if remove then
        table.remove(S.moves, remove)
        dirtyNow = true
        if removedCall then S.callsDirty = true else S.movesEdited = true end
    end

    if dirtyNow then
        S.movesDirty = true
    end

    if editable then
        if button('Add movement##gr-mv-add') then
            table.insert(S.moves, 1, { kind = 'move', on = true, where = 'behind_target', range = 2, hold = true, when = 'fighting', id = '', label = M.MOVE_WHERE_LABEL.behind_target })
            S.movesDirty, S.movesEdited = true, true
        end

        same()
        if button('Add call-out##gr-cl-add') then
            S.moves[#S.moves + 1] = { kind = 'call', on = true, where = 'say', range = 8, hold = false, when = 'fighting', id = '', label = 'Ready!' }
            S.callsDirty, S.movesDirty = true, true
        end

        same()
        with_colors({ { 'ImGuiCol_Button', M.theme.goGold }, { 'ImGuiCol_Text', M.theme.goText } }, function()
            if button((S.movesDirty and 'Save movement *' or 'Save movement') .. '##gr-mv-save') and not M.busy() then
                M.save_moves(d)
            end
        end)

        tooltip('Sends the movement lines to the server. The mates use them straight away; no restart.')
        if S.movesCustom then
            same()
            if button('Back to default##gr-mv-reset') and not M.busy() then
                M.reset_moves(d)
            end

            tooltip('Throw away your movement edits for this Gambit List and use the built-in lines again.')
        end
    end
end

M.moves_panel = moves_panel   -- (kept for other code; the editor shows movement as rows in the gambit list now)

-- the edit form of the chosen movement row, drawn where a chosen rule is edited
local function move_editor(d, idx)
    local g = imgui()
    local mv = S.moves and S.moves[idx]
    if not mv then
        S.mvSel = nil
        return
    end

    local n = idx
    local cond, act = M.move_parts(mv)
    heading(string.format('Selected movement gambit M%d: When -> Move', n))
    local editable = move_editable(d, mv)
    if mv.kind == 'move' and editable then
        local before = string.format('%s|%s|%s|%s|%s|%s', tostring(mv.on), mv.where, tostring(mv.range), tostring(mv.hold), mv.when, tostring(mv.partner))
        g.Text('Where')
        same(s(60))
        if S.advanced then
            width(s(220))
            local nw = combo('##gr-mv-where' .. idx, mv.where, M.MOVE_WHERE, function(v) return M.MOVE_WHERE_LABEL[v] or v end)
            if nw ~= mv.where then
                mv.where, mv.label = nw, M.MOVE_WHERE_LABEL[nw] or nw
            end
        else
            g.Text(M.MOVE_WHERE_LABEL[mv.where] or mv.label or mv.where)
        end

        if mv.where == 'behind_partner' then
            g.Text('Partner')
            same(s(60))
            if S.advanced then
                width(s(220))
                mv.partner = combo('##gr-mv-partner' .. idx, mv.partner or 'foe', partner_keys(), partner_label)
                if mv.partner == 'foe' then mv.partner = nil end
                tooltip('Partner: who this mate lines up behind. Pick a role or a mate by name.')
            else
                g.Text(partner_label(mv.partner))
            end
        end

        g.Text('Distance')
        same(s(60))
        width(s(80))
        -- yalms keep their decimals (2.2 stays 2.2): a float box, not a whole-number box
        if g.InputFloat then
            local buf = { tonumber(mv.range) or 0 }
            if g.InputFloat('##gr-mv-y' .. idx, buf, 0, 0, '%.1f') then
                mv.range = math.max(0, math.min(60, tonumber(buf[1]) or 0))
            end
        else
            local y = tonumber(int_input('##gr-mv-y' .. idx, string.format('%d', math.floor((mv.range or 0) + 0.5)))) or 0
            if math.floor((mv.range or 0) + 0.5) ~= y then
                mv.range = math.max(0, math.min(60, y))
            end
        end

        local unit = M.MOVE_UNIT[mv.where]
        tooltip(unit and unit[2] or 'Distance in yalms.')
        same(s(3))
        g.Text(unit and unit[1] or 'yalms')
        if unit then tooltip(unit[2]) end
        g.Text('When')
        same(s(60))
        if S.advanced then
            width(s(220))
            mv.when = combo('##gr-mv-when' .. idx, mv.when, M.MOVE_WHEN, function(v) return M.MOVE_WHEN_LABEL[v] or v end)
        else
            g.Text(M.MOVE_WHEN_LABEL[mv.when] or mv.when)
        end

        if S.advanced then
            local hold = { mv.hold }
            if g.Checkbox('Hold##gr-mv-hold' .. idx, hold) then
                mv.hold = hold[1]
            end

            tooltip('Hold: the mate stands still there instead of following.')
        end

        local after = string.format('%s|%s|%s|%s|%s|%s', tostring(mv.on), mv.where, tostring(mv.range), tostring(mv.hold), mv.when, tostring(mv.partner))
        if before ~= after then
            move_mark(mv)
        end
    elseif mv.kind == 'call' and editable then
        g.Text('Say')
        same(s(60))
        width(s(300))
        local txt = text_field('##gr-cl-text' .. idx, mv.label, 60)
        if txt ~= mv.label then
            mv.label = txt
            move_mark(mv)
        end

        g.Text('Repeat')
        same(s(60))
        width(s(70))
        local cd = tonumber(int_input('##gr-cl-cd' .. idx, string.format('%d', math.floor(mv.range or 5)))) or 5
        if cd ~= math.floor(mv.range or 5) then
            mv.range = math.max(1, math.min(120, cd))
            move_mark(mv)
        end

        same(s(3))
        g.Text('seconds between repeats')
        tooltip('The shortest time before the mate says this line again.')
        g.Text('When')
        same(s(60))
        if S.advanced then
            width(s(220))
            local nw = combo('##gr-cl-when' .. idx, mv.when, M.MOVE_WHEN, function(v) return M.MOVE_WHEN_LABEL[v] or v end)
            if nw ~= mv.when then
                mv.when = nw
                move_mark(mv)
            end

            local tr = { mv.hold }
            if g.Checkbox('Tell the Tricker##gr-cl-tr' .. idx, tr) then
                mv.hold = tr[1]
                move_mark(mv)
            end
        else
            g.Text(M.MOVE_WHEN_LABEL[mv.when] or mv.when)
        end
    elseif mv.kind == 'extra' and editable then
        note('A built-in behavior of the squad. Click ON / OFF on its row to switch it; it takes effect right away for this job.')
    else
        note('Shown as it is: this line comes from the squad (an order or your own line), not from this Gambit List.')
    end

    if editable and S.advanced and (mv.kind == 'move' or mv.kind == 'call') then
        if button('Up##gr-mv-up') then M.move_line(d, idx, -1) end
        same()
        if button('Down##gr-mv-down') then M.move_line(d, idx, 1) end
        same()
        if button('Remove##gr-mv-del') then M.remove_move(d, idx) end
        tooltip('Remove this line. The first line that fits is used, top to bottom.')
    end

    wrapped(M.theme.secondary, cond .. '  ->  ' .. act)
end

-- Add movement / Add call-out / Save movement / Back to default, beside the rule buttons
local function move_buttons(d, row_label)
    if not S.moves or not move_editable(d) or (d.jobOnly and S.movesFor ~= d.moveId) then
        return
    end

    if row_label then row_label('MOVEMENT') end
    if button('Add movement##gr-mv-add', s(134)) then M.add_move(d, 'move') end
    tooltip('A new movement gambit: where the mate stands, how many yalms, and when.')
    same()
    if button('Add call-out##gr-cl-add', s(124)) then M.add_move(d, 'call') end
    tooltip('A new call-out: a line the mate says during a fight.')
    if S.movesDirty then
        same()
        with_colors({ { 'ImGuiCol_Button', M.theme.goGold }, { 'ImGuiCol_Text', M.theme.goText } }, function()
            if button('Save movement *##gr-mv-save', s(140)) and not M.busy() then
                M.save_moves(d)
            end
        end)

        tooltip('Sends the movement gambits to the server. The mates use them straight away; no restart.')
    end

    if S.movesCustom then
        same()
        if button('Back to default##gr-mv-reset', s(144)) and not M.busy() then
            M.reset_moves(d)
        end

        tooltip('Throw away your movement edits and use the built-in movement gambits again.')
    end
end

-- ---------------------------------------------------------------- the selected mate: a 96 px portrait panel at the left of the list
-- Job icon (a 96 px tile; the three letter job code on a gradient tile when there is no picture), name, main / sub with levels,
-- the G light and the Activate button. Switching mate fades the panel in over 120 ms (time based; Reduce motion: at once).
local PORTRAIT_W = 112
local function portrait_activate(m)
    local sel
    for _, set in ipairs(S.sets) do
        if set.num == S.selectedSet then sel = set end
    end

    local active = chosen_of(m)
    local isActive = sel ~= nil and active > 0 and sel.num == active
    if (m.slot or 0) == 0 then
        local job = tostring(m.job or ''):upper()
        local tier = sel and (tostring(sel.id or ''):match('^pc%.(%a+)%.')
            or ({ Beginner = 'beginner', Intermediate = 'intermediate', Advanced = 'advanced' })[tostring(sel.name or ''):match(', (%a+)$') or ''])
        if isActive and job ~= '' then
            if button('Deactivate##gr-pt-act', s(PORTRAIT_W - 8)) then M.deactivate_pc(job) end
        elseif tier and job ~= '' then
            if button('Activate##gr-pt-act', s(PORTRAIT_W - 8)) then M.activate_pc_level(job, tier) end
        end
    elseif sel then
        if isActive then
            if button('Deactivate##gr-pt-act', s(PORTRAIT_W - 8)) then M.assign(m.slot, nil) end
        elseif button('Activate##gr-pt-act', s(PORTRAIT_W - 8)) then
            M.assign(m.slot, sel.num)
        end
    end
    M.chip_after('assign:' .. tostring(m.slot or 0), true)   -- [Pending] / [Saved] / [Error] under the button, in the frame of the press
end

local pt = { A = { 0, 0 }, B = { 0, 0 }, theme = nil, text = {} }
local function pt_tile(draw, x, y, sz, icon, fade, code, fs, tw)
    if pt.theme ~= M.theme or pt.fade ~= fade then
        local th = M.theme
        pt.theme, pt.fade = th, fade
        pt.top, pt.bot, pt.gold, pt.txt = u32(times(th.ally, 0.95), fade), u32(times(th.ally, 0.35), fade), u32(th.gold, fade), u32(th.text, fade)
    end

    local A, B = pt.A, pt.B
    A[1], A[2], B[1], B[2] = x, y, x + sz, y + sz
    if draw.AddRectFilledMultiColor then
        draw:AddRectFilledMultiColor(A, B, pt.top, pt.top, pt.bot, pt.bot)
    else
        draw:AddRectFilled(A, B, pt.bot, 6)
    end

    draw:AddRect(A, B, pt.gold, 6, 0, 2)
    if icon then
        local pad = sz * 0.10
        A[1], A[2], B[1], B[2] = x + pad, y + pad, x + sz - pad, y + sz - pad
        draw:AddImage(icon.ptr, A, B)
    else
        A[1], A[2] = x + (sz - tw * 2) / 2, y + (sz - fs) / 2
        draw:AddText(pt.font, fs, A, pt.txt, code)
    end
end

-- ("an individual stopper for them too") one mate: Stop while she is Active, Activate otherwise; right-click: Activate,
-- Stop, Release to Squads. Every press greys her G at once ('Stopping...') and then follows the engine's confirmed state.
function M.stop_mate(slot)
    if not (M.gown and M.gown.stop) then return false end
    M.mark_stopping(slot)
    S.stopOne = S.stopOne or {}
    S.stopOne[slot] = { at = now(), retried = false }
    local ok = M.gown.stop(slot)
    if ok then
        local st = M.gown.state(slot)
        -- (Ready is stock) what happens next: the window cannot know until the engine answers (rules built at once, or one call of her own), so it says so
        say(string.format('%s Stop sent. Squads takes her back; the engine reports whether she runs at once or needs one call of her own.', (st and st.name) or ('Slot ' .. tostring(slot))), 'warn')
    end
    return ok
end

-- (Ready is stock) one mate's Activate is one click too: a mate who is out and not Active was built by Squads at her call, and Gambits
-- takes her at her next call. When the engine's load answer says so (needs_call), the window recalls the squad once, as Activate Gambits Revamped does
-- (`!squad dismiss`, then `!squad call all`); an Active mate comes back Active, the others come back as Squads runs them.
M.ACT_ONE = { ACK_WAIT = 10, CALL_GAP = 2 }

-- The Activate level rule: a level word goes out only when the mate has no level yet or the level asked for differs from the one
-- the engine already reports for her. With a matching level no word is sent, and the engine keeps the switches of a mate that has a
-- saved Gambit List (a load with a level word, or a first load, resets to the level's shipped pattern).
function M.activate_tier_word(slot, wanted)
    if wanted == nil then return nil end
    local st = M.gown and M.gown.state and M.gown.state(slot)
    local have = st and st.known ~= false and type(st.tier) == 'string' and st.tier:lower() or nil
    if have == nil or have == wanted then return nil end   -- a mate whose level is not known yet is never reset by a word
    return wanted
end

function M.activate_mate(slot)
    if not (M.gown and M.gown.load) then return false end
    M.clear_stopping(slot)
    local st = M.gown.state(slot)
    local tier = st and type(st.tier) == 'string' and st.tier:lower() or nil
    if tier ~= 'beginner' and tier ~= 'intermediate' and tier ~= 'advanced' then tier = M.last_tier() end
    tier = M.activate_tier_word(slot, tier)
    S.stopOne = S.stopOne or {}
    S.stopOne[slot] = nil
    local ok = M.gown.load(slot, tier, true)
    if ok ~= false then S.actOne = { slot = slot, sentAt = now(), phase = 'ack' } end
    return ok
end

function M.act_one_tick()
    local a = S.actOne
    if a == nil or not M.gown then return end
    local t = now()
    if a.phase == 'ack' then
        local st = M.gown.state(a.slot)
        local la = st and st.last_ack
        if la and la.cmd == 'load' and (la.at or -1) >= a.sentAt then
            if la.ok and la.needs_call and M.gown.squad then
                M.gown.squad('!squad dismiss')
                a.phase = 'dismiss'
                say(string.format('Activating %s: calling the squad again so Gambits takes her...', (st and st.name) or ('slot ' .. tostring(a.slot))), 'warn')
            else
                S.actOne = nil
            end
        elseif t - a.sentAt > M.ACT_ONE.ACK_WAIT then
            S.actOne = nil
        end
    elseif a.phase == 'dismiss' then
        if M.gown.pending and M.gown.pending() > 0 then return end      -- the dismiss has left the queue: the call goes CALL_GAP seconds after it
        a.leftAt = a.leftAt or t
        if t - a.leftAt >= M.ACT_ONE.CALL_GAP then
            M.gown.squad('!squad call all')
            S.actOne = nil
        end
    end
end

function M.release_mate(slot)
    if not (M.gown and M.gown.release) then return false end
    M.mark_stopping(slot)
    return M.gown.release(slot)
end

function M.card_toggle(m)
    local g = imgui()
    local slot = m.slot
    local state = M.g_state(m)
    local active = state == 'active'
    local label = (active or state == 'stopping') and 'Stop' or 'Activate'
    local w = math.max(s(70), math.ceil(text_w('Activate')) + s(24))
    if button(label .. '##gr-card-toggle-' .. tostring(slot), w) then
        if label == 'Stop' then M.stop_mate(slot) else M.activate_mate(slot) end
    end
    tooltip(label == 'Stop' and ('Stop ' .. tostring(m.name) .. ' (!gown stop ' .. tostring(slot) .. '): she stays with Gambits and does nothing.')
        or ('Activate ' .. tostring(m.name) .. ' (!gown load ' .. tostring(slot) .. '): she runs her Gambit List again.'))
    if g.IsItemClicked and g.OpenPopup and g.IsItemClicked(1) then
        S.cardMenu = slot
        g.OpenPopup('##gr-card-menu')
    end
    if S.cardMenu == slot and g.BeginPopup and g.BeginPopup('##gr-card-menu') then
        if g.Selectable('Activate##gr-cm-act') then M.activate_mate(slot) S.cardMenu = nil end
        if g.Selectable('Stop##gr-cm-stop') then M.stop_mate(slot) S.cardMenu = nil end
        -- the player's rule: nothing rolls back to Squads on its own, so releasing a mate takes a second press
        local armed = S.confirmRel and S.confirmRel.slot == slot and now() - S.confirmRel.at < 6
        if g.Selectable((armed and 'Press again: her Gambit List stops, Squads runs her' or 'Release to Squads') .. '##gr-cm-rel') then
            if armed then M.release_mate(slot) S.confirmRel, S.cardMenu = nil, nil
            else S.confirmRel = { slot = slot, at = now() } end
        end
        if g.EndPopup then g.EndPopup() end
    end
end

local PT_SIZE = { 0, 0 }
local function portrait_panel(m, height)
    local g = imgui()
    local t = M.theme
    if S.portraitSlot ~= m.slot then
        S.portraitSlot, S.portraitAt = m.slot, now()
    end

    local fade = M.reduceMotion and 1 or math.min(1, (now() - (S.portraitAt or 0)) / M.kit.motion.FAST)
    -- the three text lines are made again only when the mate, its levels or the scale change
    local tx = pt.text
    if tx.m ~= m or tx.name ~= m.name or tx.job ~= m.job or tx.level ~= m.level or tx.sub ~= m.sub or tx.subLevel ~= m.subLevel or tx.scale ~= s(100) then
        local w = s(PORTRAIT_W - 8)
        tx.m, tx.name, tx.job, tx.level, tx.sub, tx.subLevel, tx.scale = m, m.name, m.job, m.level, m.sub, m.subLevel, s(100)
        tx.line1 = fit_px((m.slot or 0) == 0 and 'You' or tostring(m.name), w)
        tx.line2 = fit_px(string.format('%s %s', tostring(m.job or '?'), tostring(m.level or '')), w)
        tx.line3 = m.sub and fit_px(string.format('/ %s %s', tostring(m.sub), tostring(m.subLevel or '')), w) or nil
        tx.code = tostring(m.job or '?'):upper():sub(1, 3)
        tx.codeW = text_w(tx.code)
    end

    PT_SIZE[1], PT_SIZE[2] = s(PORTRAIT_W), height
    child('##gr-portrait', PT_SIZE, function()
        local sz = s(96)
        local sp = screen_pos()
        local fs = (g.GetFontSize and g.GetFontSize() or s(16)) * 2
        pt.font = g.GetFont and g.GetFont() or nil
        pcall(pt_tile, g.GetWindowDrawList(), sp[1] or sp.x, sp[2] or sp.y, sz, job_icon(m.job), fade, tx.code, fs, tx.codeW)
        g.Dummy({ sz, sz })
        colored(t.gold, tx.line1)
        colored(t.text, tx.line2)
        if tx.line3 then colored(t.secondary, tx.line3) end
        local gp = screen_pos()
        local gs = s(30)
        g_light(gp[1] or gp.x, (gp[2] or gp.y) + s(2), gs, m)
        g.Dummy({ gs, gs + s(4) })
        tooltip('The G light: gold only while the Gambits engine confirms she is Active. Grey = Ready, Stopped or Squads.')
        if not (S.engineOpen or S.generalOpen) then pcall(portrait_activate, m) end
    end)
    g.SameLine(0, s(4))
end

-- the gambit list with the portrait panel at its left (the list loses the panel's width; the list itself is unchanged)
local function rule_list(d, cat, readonly, height)
    local m = M.mate()
    -- Up / Down move the selected rule and stop at the first / last one (never wrap)
    if M.nav_delta and d and d.rules and #d.rules > 0 then
        local dl = M.nav_delta()
        if dl ~= 0 then S.sel, S.mvSel = M.nav_clamp(S.sel or 1, #d.rules, dl), nil end
    end
    if m and not S.portraitFailed then
        local ok = pcall(portrait_panel, m, height)
        if not ok then S.portraitFailed = true end
    end

    rule_list_main(d, cat, readonly, height)
end

local function editor_panel(height)
    local g = imgui()
    local d = S.draft
    local dm = M.mate()
    if d and d.job and dm and dm.job and tostring(d.job):upper() ~= tostring(dm.job):upper() then
        d = nil   -- a Rule Set of another job is never shown as this mate's
    end
    if mate_loading() then
        heading('Gambits')
        local m = M.mate()
        loading_note(m and m.name or 'the squad')
        return
    end

    local pcJob, pcSheet, pcList = PC.now()
    if pcJob then
        -- your character: the job sheet, whatever preset is picked on the left (a preset only says which rules Activate switches on)
        local m = M.mate()
        local dd = d
        if not dd then
            dd = S.jobMoves
            if not dd or dd.job ~= pcJob then
                dd = { jobOnly = true, job = pcJob, moveId = 'move.' .. pcJob, rules = {}, num = 0, name = pcJob .. ' job gambits', readonly = true }
                S.jobMoves = dd
            end

            if S.movesFor ~= dd.moveId and not M.busy() then pcall(M.load_moves, dd) end
        end

        local onCount = 0
        for _, r in ipairs(pcList) do if r.Enabled ~= false then onCount = onCount + 1 end end
        local level = pc_tier_get(pcJob)
        heading(string.format('(PC) %s: %s gambits', tostring(m.name), pcJob))
        same_if_fits(s(220))
        colored(M.theme.secondary, string.format('%d of %d ON%s', onCount, #pcList, level and ('   level: ' .. level:gsub('^%l', string.upper)) or ''))
        note('Every gambit your character runs (' .. pcJob .. '), in order. ON / OFF and the arrows are saved at once.'
            .. (pcSheet.Enabled == false and '  THE WHOLE SHEET IS OFF: switch any gambit to turn it on.' or ''))
        rule_list(dd, S.cat or {}, true, height)
        move_buttons(dd)
        g.Separator()
        if S.mvSel and S.moves and S.moves[S.mvSel] then
            move_editor(dd, S.mvSel)
        elseif PC.rule_editor then
            local ok, err = pcall(PC.rule_editor, pcJob, pcSheet)
            if not ok then
                if M.report then pcall(M.report, 'gambit detail', err) end
                note('This gambit cannot be shown in detail. Press Copy at the bottom of the window to copy the details.')
            end
        end

        return
    end

    if d == nil then
        local m = M.mate()
        local job = m and tostring(m.job or ''):upper() or ''
        if job == '' or (m.chosen or 0) > 0 then
            heading('Gambits')
            note('Open, Copy or New a Gambit List to edit it. Edits stay here until you press Save.')
            return
        end

        -- no Rule Set: the mate runs its job rules, and its job movement gambits ('move.<JOB>') are shown and edited here
        local jd = S.jobMoves
        if not jd or jd.job ~= job then
            jd = { jobOnly = true, job = job, moveId = 'move.' .. job, rules = {}, num = 0, name = job .. ' job gambits', readonly = true }
            S.jobMoves = jd
        end

        if S.movesFor ~= jd.moveId and not M.busy() then
            pcall(M.load_moves, jd)   -- (sets S.movesFor first, so it is asked once)
        end

        heading(tostring(m.name) .. ': ' .. job .. ' job gambits')
        -- wrapped, not one line: in the Classic, Squad and Crimson themes this sentence ran far past the window's right edge (UI QA 12-11)
        wrapped(M.theme.secondary, 'No Gambit List: ' .. tostring(m.name) .. ' uses the ' .. job .. ' job Gambit List'
            .. (m.sub and (', then the ' .. tostring(m.sub) .. ' sub job Gambit List' .. (m.subLevel and (' (level ' .. m.subLevel .. ')') or '')) or '')
            .. '. Its movement gambits are below; Open, Copy or New a Gambit List to edit gambits.')
        if m.sub then
            wrapped(M.theme.secondary, 'With a Gambit List active, only that set runs (' .. job .. ' and ' .. tostring(m.sub) .. ' actions come from its gambits).')
        end
        rule_list(jd, S.cat or {}, true, height)
        move_buttons(jd)
        if S.mvSel and S.moves and S.moves[S.mvSel] then
            g.Separator()
            move_editor(jd, S.mvSel)
        end

        return
    end

    if S.cat == nil then
        if S.catError then
            colored(M.theme.bad, 'The choices from the server were incomplete (' .. S.catError .. '). Press Refresh.')
        else
            note('Loading the choices from the server...')
        end

        return
    end

    local readonly = d.readonly == true
    if S.sel == nil or d.rules[S.sel] == nil then
        S.sel = #d.rules > 0 and 1 or nil
    end

    heading(readonly and (tostring(d.name) .. '  (gambit list: Copy it to change it)')
        or ((d.num > 0 and tostring(d.name) or 'New Gambit List') .. (d.dirty and '  - not saved' or '')))
    same_if_fits(s(100))
    colored(#d.rules >= M.MAX_RULES and M.theme.gold or M.theme.secondary, string.format('%d of %d gambits', #d.rules, M.MAX_RULES))
    if not readonly then
        same_if_fits(s(180))
        width(math.max(s(180), math.min(s(320), available() - s(4))))
        local name = text_field('##gr-setname', d.name, M.NAME_MAX + 1)
        if name ~= d.name then
            d.name, d.dirty = name, true
        end

        tooltip('The name of this Gambit List (letters, digits, spaces, -).')
    end

    if d.uneditable then
        wrapped(M.theme.bad, 'Gambits marked [kept] use options this editor cannot show. They are kept exactly as they are, '
            .. 'so this set is read-only here.')
    end

    if M.theme.ffxii and S.ffxiiScreenFailed and S.sel and d.rules[S.sel] then
        colored(M.theme.gold, '?  ' .. M.rule_summary(d.rules[S.sel], S.cat))
    end

    rule_list(d, S.cat, readonly, height)
    -- three tidy rows, each with its name in a fixed column: RULES, MOVEMENT, VIEW
    local LABEL_X = s(118)
    local function row_label(text)
        g.Separator()                                   -- a gold hairline between the rows, like the FFXII menu panels
        colored(M.theme.gold, '> ' .. text)             -- the menu pointer
        g.SameLine(LABEL_X, 0)
    end

    -- the main action of a row is drawn in the gold button style (the same as Save)
    local function gold_button(label, w)
        local pressed = false
        with_colors({ { 'ImGuiCol_Button', M.theme.goGold }, { 'ImGuiCol_Text', M.theme.goText } }, function()
            pressed = button(label, w)
        end)

        return pressed
    end

    if not readonly then
        local mvs = S.mvSel and S.moves and S.moves[S.mvSel] and S.mvSel
        row_label('GAMBITS')
        if gold_button('Add gambit##gr-add', s(100)) then S.sel, S.mvSel = M.op_add(d, S.sel), nil end
        if mvs then
            same()
            if button('Up##gr-up', s(48)) then M.move_line(d, mvs, -1) end
            same()
            if button('Down##gr-down', s(58)) then M.move_line(d, mvs, 1) end
        elseif not M.theme.ffxii or S.ffxiiScreenFailed then
            same()
            if button('Up##gr-up', s(48)) then S.sel = M.op_move(d, S.sel, -1) end
            same()
            if button('Down##gr-down', s(58)) then S.sel = M.op_move(d, S.sel, 1) end
        end
        same()
        if button('On / off##gr-toggle', s(76)) then
            if mvs then M.toggle_move(d, mvs) else M.op_toggle(d, S.sel) end
        end
        tooltip('Switch the selected line on or off. A line that is off stays in the list but is skipped.')
        same()
        if button('Remove##gr-remove', s(76)) then
            if mvs then M.remove_move(d, mvs)
            elseif Vm and S.sel then S.confirmDel = { sel = S.sel, at = now() }   -- asks inline, under the strip
            else S.sel, S.checks = M.remove_rule(d, S.sel), {} end
        end
    end

    move_buttons(d, row_label)

    do
        row_label('VIEW')
        if button((S.advanced and 'Detailed' or 'Simple') .. '##gr-mode', s(90)) then
            S.advanced = not S.advanced
        end

        tooltip(S.advanced and 'Detailed shows every setting. Click for Simple.' or 'Simple shows each gambit as one plain sentence. Click for Detailed.')
        same()
        if M.density_picker then pcall(M.density_picker, '##gr-view-density') same() end
        if button('Export##gr-export', s(76)) then
            local path, file = M.export_draft(d, M.mate() and M.mate().job)
            if path then
                say('Exported to ' .. path)
            else
                say('Export failed: ' .. tostring(file) .. '. Pick a Gambit List with gambits in it, then press Export again.', false)
            end
        end

        tooltip('Write this Gambit List as a Lua file (config/addons/GambitsRevamped/exports/) that you can share or Import again.')
        if d.origin then
            same()
            if button('Restore original##gr-restore-orig', s(150)) then
                M.open_set(d.origin, false)
            end

            tooltip('Put back the built-in lines of ' .. tostring(d.originName) .. ' (your unsaved changes here are dropped).')
        end
    end

    if d.origin then
        note('Built-in starting point. Your changes are saved as your own set.')
    end

    g.Separator()
    if S.mvSel and S.moves and S.moves[S.mvSel] then
        move_editor(d, S.mvSel)
    end

    local r = not (S.mvSel and S.moves and S.moves[S.mvSel]) and S.sel and d.rules[S.sel]
    if r then
        heading(string.format('Selected gambit %d: Target -> Conditions -> Action', S.sel))
        rule_editor(d, r, S.cat, readonly)
        pcall(rule_notes, d, r, readonly)
        if not M.theme.ffxii then
            wrapped(M.theme.secondary, M.rule_summary(r, S.cat))
        end
    end

    if not readonly and not d.uneditable then
        local busy = M.busy()
        with_colors({ { 'ImGuiCol_Button', M.theme.goGold }, { 'ImGuiCol_ButtonHovered', times(M.theme.goGold, 1.15) },
                      { 'ImGuiCol_Text', M.theme.goText } }, function()
            if button((busy and 'Wait...' or (d.dirty and 'Save *' or 'Save')) .. '##gr-save', s(110)) and not busy then
                M.save()
            end
        end)

        tooltip(busy and 'The editor is talking to the server; Save is possible again in a moment.'
            or 'Send this Gambit List to the server, which checks and stores it.')
    end
end

-- ---------------------------------------------------------------- the rows the ENGINE runs (gr_rowsview.lua + gr_engine_rows.lua)
-- Gambits tab of a squad mate: ALL the job's gambits in one list (Beginner, Intermediate and Advanced rows together, engine order),
-- one 0.2.2 pill per gambit, coloured by the lowest tier that holds it. Which pills are ON is the Rule Set she runs: the Preset
-- dropdown (Beginner set / Intermediate set / Advanced set / Custom) switches the ON pattern; Activate sends it (`!gown load`, and for
-- Custom the `!gown row` changes). The state line is the engine's answer. Everything is drawn from the local generated data at once;
-- the engine's status refreshes it when it arrives (never waited for). Dropdowns and steppers live in the Selected gambit editor.
do
local PRESET_CHOICES = { 'beginner', 'intermediate', 'advanced', 'custom' }
local PRESET_NAME = { beginner = 'Starter', intermediate = 'Standard', advanced = 'Full', custom = 'Custom' }
M.TIER_TINT = { Beginner = { 0.20, 0.52, 0.32, 1 }, Advanced = { 0.46, 0.30, 0.66, 1 } }   -- Intermediate = the theme's ally blue

local function tier_tint(tn)
    return M.TIER_TINT[tn] or M.theme.ally
end

local function eng_state_text(st, sending, label)
    if sending then return 'Sending to the engine...', M.theme.gold end
    if st and st.slot and M.is_stopping(st.slot) then return 'Stopping...', M.theme.muted end
    if not (st and st.known) then return 'Checking with the engine...', M.theme.muted end
    local set = label or (st.tier and (M.Rv and M.Rv.tier_label(st.tier) or tostring(st.tier))) or nil
    if st.owner == 1 and st.lit then return 'Active, running ' .. tostring(set or '?') .. ' (the engine confirmed it)', M.theme.ok end
    if st.owner == 1 and st.idle then
        return 'Ready: Gambits owns her, she follows and does nothing' .. (set and (' (last ran ' .. tostring(set) .. ')') or '')
            .. ': press Activate Gambits Revamped (or turn a Squad Action on)', M.theme.gold
    end
    if st.owner == 1 then return 'Ready (' .. tostring(set or '?') .. '): Gambits owns her, press Activate Gambits Revamped to run it', M.theme.gold end
    if st.owner == 2 then return 'Stopped (Gambits owns her, she does nothing)', M.theme.gold end
    return 'Squads runs her (Gambits is not running her)', M.theme.secondary
end
M.eng_state_text = eng_state_text

-- ---------------------------------------------------------------- which list RUNS, which list is EDITED (display only, nothing is sent)
-- What the switches and labels really mean (squad mate):
--   * the engine runs ONE tier per mate (st.tier: Starter / Standard / Full) once Gambits owns her; `!gown load <slot> <tier>` changes it.
--     Her G is gold only while the engine says active=1 (st.lit); owned but not lit = loaded, not running (Ready / Stopped).
--   * 'Custom' is NOT a list of the engine: it is this window's own ON / OFF pattern on top of a base tier (ctx.P.custom). Activate sends
--     `load <base tier>` plus one `row` change per differing pill. Custom counts as running only when a save of it was applied and the
--     engine's edit revision is the one saved (ctx.st.erev == S.engSave.rev) with nothing changed since.
--   * the switch at the start of a row is ON for the list the engine has loaded; it does not follow what is selected for editing.
--   * 'Saved ... not applied yet' = the file was written but the engine has not confirmed the rule changes (Apply live off, no answer, or a
--     file read back that was not marked applied). Activate sends them.
local function custom_applied(ctx)
    if not (ctx and ctx.P and ctx.P.custom and ctx.owned) then return false end
    local sv = S.engSave and S.engSave[ctx.slot]
    local erev = ctx.st and ctx.st.erev
    if not (sv and not sv.pending and sv.applied == true and sv.rev ~= nil and erev ~= nil and erev == sv.rev) then return false end
    if ctx.running ~= ctx.P.tier then return false end
    local ed = ctx.edits or {}
    return not ed._dirty and next(ed._ge or {}) == nil
end

-- { key = 'beginner'|'intermediate'|'advanced'|'custom'|nil (the list the engine has loaded), label, lit, text, color, short }
function M.custom_switch_matches(mate, st, tier)
    local mark = S.customSwitch and S.customSwitch[mate.slot]
    if not mark or mark.job ~= mate.job or mark.name ~= mate.name or mark.id ~= st.id or mark.tier ~= tier then return false end
    if not st.lit or not st.status_at or st.status_at == mark.stamp then return false end
    if not mark.confirmed and M.gown.pending and M.gown.pending() > 0 then return false end
    local seen = {}
    for _, r in ipairs(st.rows or {}) do seen[r.id] = r.on == true end
    for id, wanted in pairs(mark.rows) do if seen[id] ~= wanted then return false end end
    mark.confirmed = true
    return true
end

function M.run_info(mate, ctx)
    local slot = mate and mate.slot or 0
    local st = slot ~= 0 and M.gown and M.gown.state and M.gown.state(slot) or nil
    local name = tostring(mate and mate.name or 'She')
    local out = { key = nil, lit = false }
    if slot == 0 then return out end
    if not (st and st.known) or st.unknown == true or st.stale == true then
        out.text, out.color, out.short = 'Running: checking with the engine...', M.theme.muted, ''
        out.head = 'Running: checking...'
        return out
    end
    if st.owner ~= 1 and st.owner ~= 2 then
        out.text, out.color, out.short = 'Running: nothing from Gambits (Squads runs ' .. name .. ')', M.theme.secondary, ''
        out.head = 'Running: nothing (Squads runs her)'
        return out
    end
    ctx = ctx or (S.engCtx and S.engCtx[slot] and S.engCtx[slot].job == mate.job and S.engCtx[slot]) or nil
    local named = tonumber(st.nlist) or 0
    if named > 0 then
        local shelf = M.named_shelf and M.named_shelf(mate, st)
        local item = shelf and shelf.items[named]
        out.label = item and item.model and item.model.meta.name or ('Named list #' .. named)
        out.key, out.lit = 'named:' .. named, st.lit == true
        out.head = out.lit and ('Running: ' .. out.label) or ('Running: nothing (' .. out.label .. ' loaded)')
        out.text, out.color, out.short = out.head, out.lit and M.theme.ok or M.theme.gold, out.label
        return out
    end
    local tier = st.tier and tostring(st.tier):lower() or nil
    local base = tier and (M.Rv and M.Rv.tier_label(tier) or tier) or '?'
    out.base, out.lit = base, st.lit == true
    out.key = tier
    out.label = base
    if (ctx and tier == ctx.running and custom_applied(ctx)) or M.custom_switch_matches(mate, st, tier) then
        out.key, out.label = 'custom', 'Custom (' .. base .. ' plus your changes)'
    end
    if out.lit then
        out.text, out.color, out.short = 'Running: ' .. out.label, M.theme.ok, out.key == 'custom' and 'Custom' or base
        out.head = out.text
    elseif st.owner == 2 then
        out.text, out.color, out.short = 'Running: nothing (stopped). ' .. out.label .. ' is loaded.', M.theme.gold, 'Stopped'
    else
        out.text, out.color, out.short = 'Running: nothing yet. ' .. out.label .. ' is loaded: press Activate to run it.', M.theme.gold, 'Ready'
    end
    out.head = out.head or ('Running: nothing (' .. out.label .. ' loaded)')
    return out
end

-- 'Showing Custom. Poppelle is running Standard. Press Activate to run Custom.' (nil when nothing needs saying)
function M.edit_vs_run(mate, ctx)
    if not (mate and ctx and ctx.P) then return nil end
    local name = tostring(mate.name or 'She')
    local editKey = ctx.P.custom and 'custom' or ctx.P.tier
    local editLabel = ctx.presetName
    local info = M.run_info(mate, ctx)
    if not ctx.st or not ctx.st.known then return nil end
    if info.key == nil and not ctx.owned then
        return string.format('Showing %s. Gambits is not running %s yet. Press Activate to run %s.', editLabel, name, editLabel), M.theme.gold
    end
    if info.lit and info.key == editKey then
        return string.format('Showing %s. %s is running it.', editLabel, name), M.theme.ok
    end
    if info.key == editKey then
        return string.format('Showing %s. %s has it loaded but is not running it. Press Activate to run %s.', editLabel, name, editLabel), M.theme.gold
    end
    if info.lit then
        return string.format('Showing %s. %s is running %s. Press Activate to run %s.', editLabel, name, info.label, editLabel), M.theme.gold
    end
    return string.format('Showing %s. %s is not running a list (%s is loaded). Press Activate to run %s.', editLabel, name, info.label, editLabel), M.theme.gold
end

-- A save record left 'not applied' (made before the mate was Active, or read back from the file) counts as applied once the engine
-- confirms she runs the list being edited at the revision that was saved and nothing is unsaved. Not for a save the engine refused or
-- never confirmed, a file-only save, a save of another list, or a mate that is stopped.
function M.settle_saved(ctx, mate)
    local sv = ctx and S.engSave and S.engSave[ctx.slot]
    if not sv or sv.applied or sv.pending or sv.fileOnly or sv.other or sv.unconfirmed then return sv end
    local st, ed = ctx.st, ctx.edits or {}
    if not (st and st.known == true and st.unknown ~= true and st.stale ~= true and ctx.owned) then return sv end
    -- the record's own list and revision decide, not the list shown now: it must come from the list she runs, at the revision the engine reports
    -- (no revision reported means no confirmation), for the mate it was saved for
    if sv.rev == nil or st.erev == nil or st.erev ~= sv.rev or (sv.refused or 0) > 0 then return sv end
    if sv.mateId ~= nil and st.id ~= nil and sv.mateId ~= st.id then return sv end
    if ed._dirty or ed._writeFailed or next(ed._ge or {}) ~= nil or next(ed._del or {}) ~= nil or #(ed._added or {}) > 0 or ed._order ~= nil then return sv end
    local info = M.run_info(mate, ctx)
    if info.lit and sv.list ~= nil and info.key == sv.list and info.key == (ctx.P and (ctx.P.custom and 'custom' or ctx.P.tier)) then sv.applied = true end
    return sv
end

-- the row the engine reported last (a row id, with the time the addon first saw it): nil when it has not reported one
function M.last_fired(mate)
    local st = mate and (mate.slot or 0) ~= 0 and M.gown and M.gown.state and M.gown.state(mate.slot) or nil
    if not (st and st.known and st.last and st.last ~= '-') then return nil end
    return st.last, st.last_at and math.max(0, now() - st.last_at) or nil
end

local function ago_text(sec)
    if not sec then return nil end
    sec = math.floor(sec)
    if sec < 60 then return string.format('%d s ago', sec) end
    return string.format('%d min ago', math.floor(sec / 60))
end
M.ago_text = ago_text

-- the state text without the jargon: 'Active, running Full (the engine confirmed it)' reads 'Active, running Full'
function M.plain_state(text)
    return (tostring(text or ''):gsub(' %(the engine confirmed it%)', ''))
end

-- the row that acted last, in words: its action and who it was for ('Pianissimo, Victory March (Ally tank)'), plus how long ago while that is
-- still true. The engine sends the row id with no time; the addon only knows when it FIRST saw that id, so past a minute (the same row may
-- have acted again since) no time is shown rather than a stale one.
function M.last_acted_text(mate)
    local last, age = M.last_fired(mate)
    if not last then return nil end
    local Rv = M.Rv
    local def = Rv and Rv.def_of and Rv.def_of(mate.job, last) or nil
    local what = def and tostring(def.actionName or def.label or '') or ''
    if what == '' then what = Rv and Rv.pretty and Rv.pretty(last) or tostring(last) end
    local who = def and def.targetText
    if who and who ~= '' and who ~= 'Self' then what = what .. ' (' .. tostring(who) .. ')' end
    if age and age < 60 then what = what .. ', ' .. (age < 5 and 'just now' or ago_text(age)) end
    return what
end

-- a text shortened from the LEFT to fit `limit` px ('...gambits/Nuku_BRD_Advanced.gambit.txt'): the end of a path is the part that tells files apart
function M.elide_left(text, limit)
    text = tostring(text or '')
    if text_w(text) <= limit then return text end
    local keep = #text
    while keep > 1 and text_w('...' .. text:sub(#text - keep + 1)) > limit do keep = keep - 1 end
    return '...' .. text:sub(#text - keep + 1)
end

-- a status message whose long path (a word with a slash in it) would not fit the window: the path is shortened from the left
function M.fit_message(text, limit)
    text = tostring(text or '')
    return (text:gsub('[^%s]+', function(word)
        if (word:find('/', 1, true) or word:find('\\', 1, true)) and text_w(word) > limit then
            local tail = word:match('[%.,;:]+$') or ''
            return M.elide_left(word:sub(1, #word - #tail), limit - text_w(tail)) .. tail
        end
    end))
end

-- the spacing setting (Options / View): compact | normal | roomy (default). gap = room between rows, pill = the pill height
local DENS = { compact = { gap = 6, pill = 26, label = 70 }, normal = { gap = 8, pill = 28, label = 84 }, roomy = { gap = 10, pill = 28, label = 96 } }
function M.density()
    local d = api.get_density and api.get_density() or M.densityName or 'roomy'
    return DENS[d] and d or 'roomy', DENS[d] or DENS.roomy
end

-- Up / Down move the row cursor; they stop at the first and the last row, they never wrap.
-- The keys come from the addon's 'key' event (M.on_key: VK_UP / VK_DOWN while this window has focus and no text field is active,
-- blocked from the game then), and from ImGui's gamepad d-pad.
function M.nav_clamp(cur, count, delta)
    if count < 1 then return nil end
    return math.max(1, math.min(count, (tonumber(cur) or 1) + (delta or 0)))
end

local VK_UP, VK_DOWN = 0x26, 0x28
function M.on_key(e)
    local vk = tonumber(e and e.wparam)
    if M.gear_keys and M.gear_keys(e) then return true end   -- Esc closes the slide-in panels of the Gear tab first (gr_gear_ui.lua)
    local GE = M.gambit_edit
    if GE and vk and S.winFocused and not S.textActive then
        local lp = tonumber(e.lparam) or 0
        local took = GE.on_key(vk, lp < 0x80000000, nil)
        if took then e.blocked = true S.keyPathAt = now() return true end
    end
    if vk ~= VK_UP and vk ~= VK_DOWN then return false end
    if not S.winFocused or S.textActive then return false end
    S.keyPathAt = now()
    local lp = tonumber(e.lparam) or 0
    if lp < 0x80000000 then S.navKey = (S.navKey or 0) + (vk == VK_DOWN and 1 or -1) end
    e.blocked = true   -- the window has the keys: the character does not walk
    return true
end

function M.nav_delta()
    local q = S.navKey or 0
    if q ~= 0 then
        S.navKey = 0
        S.engScroll = true
        return q > 0 and 1 or -1
    end
    local g = imgui()
    if not (g.IsKeyPressed and S.winFocused) or S.textActive then return 0 end
    local keysToo = (now() - (S.keyPathAt or -100)) > 5   -- the key event path works: ImGui's arrows would count twice
    local function pressed(n)
        local k = rawget(_G, n)
        if k == nil then return false end
        local ok, p = pcall(g.IsKeyPressed, k, true)
        return ok and p == true
    end
    if pressed('ImGuiKey_GamepadDpadDown') or (keysToo and pressed('ImGuiKey_DownArrow')) then S.engScroll = true return 1 end
    if pressed('ImGuiKey_GamepadDpadUp') or (keysToo and pressed('ImGuiKey_UpArrow')) then S.engScroll = true return -1 end
    return 0
end

local DENS_ORDER = { 'compact', 'normal', 'roomy' }
local DENS_NAME = { compact = 'Compact', normal = 'Normal', roomy = 'Roomy' }
function M.density_picker(id)
    label_text('Spacing')
    same()
    width(s(110))
    local cur = M.density()
    local pick = combo(id, cur, DENS_ORDER, function(v) return DENS_NAME[v] or v end)
    if pick ~= cur then
        M.densityName = pick
        if api.set_density then api.set_density(pick) end
    end
    tooltip('Room between rows and buttons: Compact, Normal, Roomy.')
end

local function bump() S.engVer = (S.engVer or 0) + 1 end

-- (seen in a live test) the rows the user BUILT in this window and sent (`rule add ... id=my_...`), by slot:
-- { [id] = { from, after, target, when, action, actionName, condText, on } }. The engine reports them back in [gown-rule] chat lines, which
-- reach the window cut at the chat line limit (near 150 characters in a live test): 'when=foe_count_' (the 2 lost), and the window then showed (and wrote to the file) the cut words with the
-- template row's label and set values. These are the user's own words for the row; they stand in for a cut (or not yet arrived) echo.
-- eng_diff_lines puts them in .next; eng_save keeps them once the lines are really sent (a diff alone never makes a row appear).
function M.built_put(slot, id, b)
    S.engBuiltNext = S.engBuiltNext or {}
    S.engBuiltNext[slot] = S.engBuiltNext[slot] or {}
    S.engBuiltNext[slot][id] = b
end

function M.built_commit(slot)
    local n = S.engBuiltNext and S.engBuiltNext[slot]
    if not n then return end
    S.engBuilt = S.engBuilt or {}
    S.engBuilt[slot] = S.engBuilt[slot] or {}
    local sv = S.engSave and S.engSave[slot]
    for id, b in pairs(n) do b.save = sv S.engBuilt[slot][id] = b end
    S.engBuiltNext[slot] = nil
    bump()
end

function M.built_of(slot) return S.engBuilt and S.engBuilt[slot] or {} end

-- a row of her own that the user built (the picker's Add): not a copy of a shipped row with its own action. The engine copies a template row
-- (the first of her list) for every add, so its label, help and set values belong to that template, not to this row.
function M.built_by_user(job, row, b)
    if b and not b.fromFile then return true end
    local rule = row.rule
    if not rule then return false end
    local base = row.src and M.Rv.def_of(job, row.src)
    if not (base and base.action) then return true end
    local aid = M.Rv.parse_id(rule.action)
    return aid ~= nil and aid ~= base.action.type
end

-- { [action id form] = the picker's name } of the action lines the window lists for her
function M.mate_act_names(mate)
    local out = {}
    local ok, lines = pcall(M.mate_act_lines, mate)
    for _, l in ipairs(ok and lines or {}) do
        if l.entry and l.entry.action and l.entry.label then
            local okC, cmd = pcall(M.Rv.act_cmd, l.entry.action)
            if okC and cmd and out[cmd] == nil then out[cmd] = l.entry.label end
        end
    end
    return out
end

-- the engine's record of one of her own rows, with the user's words where the echo was cut (rule.cut, gr_gown) or has not come yet
local function rule_with_built(rule, b, id)
    if not b then return rule end
    if rule and not rule.cut then return rule end
    local r = {}
    for k, v in pairs(rule or {}) do r[k] = v end
    r.id, r.custom, r.cut = id, true, nil
    r.src = (rule and rule.src) or b.from
    r.after = (rule and rule.after) or b.after
    r.target, r.action, r.when = b.target, b.action, b.when
    r.level = (rule and rule.level) or 1
    r.built = true
    return r
end

-- the Preset (the ON pattern) of a mate: { tier = 'advanced', custom = false, on = { [id] = bool } }
local function preset_of(mate, running)
    S.engPreset = S.engPreset or {}
    local key = tostring(mate.slot) .. ':' .. tostring(mate.job)
    local P = S.engPreset[key]
    if not P then
        P = { tier = running or 'intermediate', custom = false, on = {}, guessed = running == nil }
        S.engPreset[key] = P
    elseif P.guessed and (running == 'beginner' or running == 'intermediate' or running == 'advanced') then
        P.tier, P.guessed = running, false   -- the engine's first word on her level replaces the guess
    end
    return P
end

-- what the Gambits tab shows for this mate. Built from local data, cached: rebuilt only when the job, the Preset, an edit or the
-- engine's status changes (never per frame, never waiting for the engine).
-- Clicking through the squad: the list panel shows THAT mate's ACTIVE list, not the list picked for the last mate. Once per
-- visit (pick_mate clears S.engFollowed), as soon as the engine has answered for her; a list picked by hand afterwards stays picked
-- (eng_pick_preset sets the mark). No confirmed active list (Squads runs her, no answer, nothing loaded): nothing changes, the shipped
-- default stays as it was. A Custom list the engine confirmed is kept as the shown list.
-- (live test 4.23: it landed on the running list only sometimes) the follow was done once, on the first status after the
-- click: a status a moment later with another answer (Gambits took her over, a load changed her level, the engine dropped the applied
-- Custom) left VIEWING on the old list. Now the shown list follows every change of what she runs until a list is picked by hand ('hand').
-- Browsing a level must not silently rebase the named mate's Custom pattern.
local function keep_pattern(P, mate, st)
    if not P.custom then return end
    P.stash = { on = P.on, tier = P.tier, name = mate.name, id = st and st.id }
end

function M.follow_active_list(mate, P, st, owned, running, ekey, edits)
    S.engFollowed = S.engFollowed or {}
    local mark = S.engFollowed[ekey]
    if mark == 'hand' then return end
    if not (st and st.known == true and st.unknown ~= true and st.stale ~= true) then return end   -- wait for the engine's word
    local sv = S.engSave and S.engSave[mate.slot]
    local runsCustom = sv ~= nil and not sv.pending and sv.applied == true and sv.rev ~= nil and st.erev ~= nil and st.erev == sv.rev
    local key = tostring(owned and running or '-') .. (runsCustom and '+custom' or '')
    if mark == key then return end   -- what she runs has not changed since the last follow
    if mark ~= nil and edits and edits._dirty then return end   -- a later change never pulls the view from under unsaved switches
    S.engFollowed[ekey] = key
    if not (owned and (running == 'beginner' or running == 'intermediate' or running == 'advanced')) then return end
    if P.custom and custom_applied({ P = P, owned = owned, slot = mate.slot, st = st, running = running, edits = edits }) then return end
    if P.custom or P.tier ~= running then
        keep_pattern(P, mate, st)
        P.tier, P.custom, P.on, P.guessed, P.handCustom = running, false, {}, false, nil
        bump()
    end
end

function M.eng_ctx(mate)
    local Rv = M.Rv
    if not (Rv and Rv.ready() and M.gown) or not mate or (mate.slot or 0) == 0 then return nil end
    local u = Rv.union(mate.job)
    if not u then return nil end
    local slot = mate.slot
    local st = M.gown.state(slot)
    local owned = st ~= nil and st.known == true and (st.owner == 1 or st.owner == 2)
    local namedLive = st and (tonumber(st.nlist) or 0) > 0
    local running = owned and not namedLive and st.tier and tostring(st.tier):lower() or nil
    local P = preset_of(mate, running)
    local stamp = st and st.status_at or -1
    S.engEdits = S.engEdits or {}
    local ekey = tostring(slot) .. ':' .. tostring(mate.job)
    S.engEdits[ekey] = S.engEdits[ekey] or {}
    local edits = S.engEdits[ekey]
    -- reopen: the file this window saved last for her is read back once (the edits, the ON pattern and the revision it was saved at)
    S.engRead = S.engRead or {}
    if not S.engRead[ekey] then
        S.engRead[ekey] = true
        pcall(M.eng_read_saved, mate, P, edits)
    end
    M.follow_active_list(mate, P, st, owned, running, ekey, edits)
    local rver = st and st.rules_ver or 0
    S.engCtx = S.engCtx or {}
    local c = S.engCtx[slot]
    if c and c.job == mate.job and c.stamp == stamp and c.ver == (S.engVer or 0) and c.P == P and c.nrows == (st and #(st.rows or {}) or 0)
        and c.rver == rver then
        return c
    end
    local engOn = {}
    if owned and not namedLive then for _, r in ipairs(st.rows or {}) do engOn[r.id] = r.on end end
    local liveView = owned and running == P.tier and not P.custom
    local haveEngRows = next(engOn) ~= nil
    local tierSet = u.sets[Rv.tier_name(P.tier) or 'Advanced'] or {}
    local inU = {}
    for _, id in ipairs(u.ids) do inU[id] = true end
    local rules = {}
    for id, r in pairs(st and not namedLive and st.rules or {}) do rules[id] = r end
    -- her own new rows as the user built them where the engine's echo is cut or not in yet (rule_with_built); a row the engine has
    -- not listed yet shows only while its Save is on the way (it stays in its place, last, instead of vanishing until the echo comes)
    local built, engHas, extra = M.built_of(slot), {}, {}
    for _, r in ipairs(owned and not namedLive and st.rows or {}) do engHas[r.id] = true end
    local svb = S.engSave and S.engSave[slot]
    for id, b in pairs(built) do
        if b.job == mate.job and not inU[id] then
            if rules[id] or engHas[id] then rules[id] = rule_with_built(rules[id], b, id)
            elseif owned and svb and svb.pending then rules[id] = rule_with_built(nil, b, id) extra[#extra + 1] = id end
        end
    end
    table.sort(extra)
    -- Only job rows carry the edited order. A shared row can have the same id as a job row
    -- (town_quiet), and rows outside this tier must keep their union slots, not follow a moved neighbour.
    local order, customIds = {}, {}
    if owned and not namedLive and ((st.erev or 0) > 0 or next(rules) ~= nil) then
        local used = {}
        for _, r in ipairs(st.rows or {}) do
            if not r.shared and not used[r.id] and (inU[r.id] or (rules[r.id] and rules[r.id].custom)) then
                order[#order + 1], used[r.id] = r.id, true
            end
        end
        for i, id in ipairs(u.ids) do
            if not used[id] then table.insert(order, i, id) end
        end
    else
        for _, id in ipairs(u.ids) do order[#order + 1] = id end
    end
    for _, id in ipairs(extra) do order[#order + 1] = id end
    for id, r in pairs(rules) do if r.custom and not inU[id] then customIds[id] = r end end
    local src = {}
    for i, id in ipairs(order) do
        local on
        if P.on[id] ~= nil then on = P.on[id]
        elseif customIds[id] and engOn[id] == nil and built[id] then on = built[id].on ~= false     -- sent, not listed by the engine yet
        elseif (liveView or customIds[id]) and (haveEngRows or customIds[id]) then on = engOn[id] == true
        else on = tierSet[id] == true end   -- the engine's rows have not arrived (empty list): show the running set's own ON pattern, never all OFF
        if on and Rv.soon(mate.job, (customIds[id] and customIds[id].src) or id) then on = false end   -- Coming soon: never ON, whatever the pattern says
        src[#src + 1] = { id = id, on = on, order = i, def = customIds[id] and Rv.custom_def(mate.job, customIds[id]) or nil }
    end
    -- (movement group) a movement gambit the engine has but no tier lists, held back by the ready flags (the Bard's fighters' stand and Minuet trip,
    --): it shows greyed and OFF with its Coming soon word, so a movement gambit that exists is never invisible
    local lockedIds = {}
    if Rv.locked_movement then
        for _, r in ipairs(Rv.locked_movement(mate.job)) do
            if not inU[r.id] and not customIds[r.id] then
                src[#src + 1] = { id = r.id, on = false }
                lockedIds[r.id] = true
            end
        end
    end
    if owned and not namedLive then   -- shared engine rows the engine runs for her (camp, town...): listed only with Show engine rows (the puller's walk to the camp is a movement gambit)
        for _, r in ipairs(st.rows or {}) do
            if not inU[r.id] and not customIds[r.id] and not lockedIds[r.id] then src[#src + 1] = { id = r.id, on = r.on, shared = true } end
        end
    end
    local rows = Rv.view({ job = mate.job, rows = src }, mate, edits)
    local actNames
    for _, row in ipairs(rows) do
        row.tier = u.tierOf[row.id]
        row.engine = engOn[row.id] ~= nil
        row.custom = customIds[row.id] ~= nil and customIds[row.id].src ~= row.id
        row.src = customIds[row.id] and customIds[row.id].src or nil
        row.rule = rules[row.id]
        if row.custom then row.plumbing = false end
        local mine = row.custom and M.built_by_user(mate.job, row, built[row.id])
        if mine then
            -- the words if the condition list has none for it: the picker's own, else the engine's condition id
            local b = built[row.id]
            row.line = (b and b.condText and b.when == row.rule.when and b.condText)
                or (row.targetText .. ': ' .. (tostring(row.rule.when or 'none') == 'none' and 'Always' or tostring(row.rule.when):gsub(';', ' and '):gsub('_', ' ')))
            row.sentence = row.line
        end
        pcall(M.mate_rule_words, mate.job, row)
        if mine then
            -- the action's name as the picker lists it (the engine's id form alone names a song list 'Sing foe')
            local b = built[row.id]
            if b and b.actionName and b.action == row.rule.action then row.actionName = b.actionName
            else
                actNames = actNames or M.mate_act_names(mate)
                row.actionName = actNames[tostring(row.rule.action)] or row.actionName
            end
            -- (seen in a live test) a row he built names what he built: never the label, help or set values of the row the engine copied it from
            local label = tostring(row.line) .. ' > ' .. tostring(row.actionName)
            local d = {}
            for k, v in pairs(row.def or {}) do d[k] = v end
            d.label, d.keys, d.fields, d.help, d.helpLeft, d.helpRight, d.conditionSentence = label, {}, {}, nil, nil, nil, row.line
            d.actionName = row.actionName
            row.def, row.label = d, label
        end
    end
    c = { slot = slot, st = st, job = mate.job, stamp = stamp, ver = S.engVer or 0, P = P, nrows = st and #(st.rows or {}) or 0, rver = rver,
          owned = owned, running = running, liveView = liveView, u = u, rows = rows, edits = edits, tierSet = tierSet, ekey = ekey,
          presetName = P.custom and 'Custom' or (PRESET_NAME[P.tier] or 'Full') }
    S.engCtx[slot] = c
    return c
end

-- ---------------------------------------------------------------- save, read back, apply live
-- the files this window writes for a mate: exports/gambits/<Mate>_<JOB>_<Set>.gambit.txt (Set = Custom or the tier name)
M.SAVE_SETS = { 'Custom', 'Beginner', 'Intermediate', 'Advanced' }
function M.eng_save_path(mate, setName)
    local dir = exports_dir()
    if not dir then return nil end
    local name = tostring(mate.name or 'mate'):gsub('[^%w]', '')
    return dir .. 'gambits/', string.format('%s_%s_%s.gambit.txt', name, tostring(mate.job):upper(), setName)
end

-- the last saved file of a mate back into the window: the edits (target, action, literal numbers, keys), the ON pattern and the
-- revision / time it was saved at (S.engSave[slot]). The newest of the four set files wins (its `saved:` time).
function M.eng_read_saved(mate, P, edits)
    local Rv = M.Rv
    local best
    for _, setName in ipairs(M.SAVE_SETS) do
        local dir, file = M.eng_save_path(mate, setName)
        local f = dir and io.open(dir .. file, 'rb')
        if f then
            local text = f:read('*a')
            f:close()
            local m = Rv.parse_text(text)
            local savedAt = tonumber(m.meta.saved) or 0
            if not best or savedAt > best.saved then best = { m = m, saved = savedAt, setName = setName, path = dir .. file } end
        end
    end
    if not best then return false end
    local m = best.m
    for _, r in ipairs(m.rows) do
        if r.from and r.when and r.action and r.target then
            -- a row of her own as this window wrote it: the user's full words when the engine's echo of it comes back cut
            local w = tostring(r.when):gsub(' and not ', ';!'):gsub('^not ', '!'):gsub(' and ', ';')
            S.engBuilt = S.engBuilt or {}
            S.engBuilt[mate.slot] = S.engBuilt[mate.slot] or {}
            S.engBuilt[mate.slot][r.id] = S.engBuilt[mate.slot][r.id] or { job = mate.job, from = r.from, target = r.target, when = w,
                action = Rv.cmd_id(r.action.type, r.action.args), on = r.on ~= false, fromFile = true }
        end
        local def = Rv.def_of(mate.job, r.id)
        local e = { keys = {}, literals = {} }   -- the file is the truth for the rows it lists
        if r.target and r.target ~= def.target and not (def.target == 'never_use' and r.target == 'self') then e.target = r.target end
        if r.action and r.action.type == 'like' then
            local a, src = Rv.like_action(mate.job, r.action.args)
            if a.like ~= r.id or next(a.over, nil) ~= nil and r.action.args.tier == nil then e.action, e.actionName = a, src.actionName end
        elseif r.action and def.action then
            local sameType = r.action.type == def.action.type
            local fieldArg = {}
            for _, f in ipairs(def.fields or {}) do if f.arg then fieldArg[f.arg] = f end end
            local other = not sameType
            for k, v in pairs(r.action.args or {}) do
                local dv = def.action.args and def.action.args[k]
                if sameType and fieldArg[k] and v ~= dv then e.literals[#e.literals + 1] = { arg = k, value = v }
                elseif tostring(v) ~= tostring(dv) and not (type(v) == 'table' and type(dv) == 'table') then other = true end
            end
            if other then e.action, e.actionName = r.action, Rv.action_name(r.action) end
        end
        for k, v in pairs(r.keys or {}) do if (def.keys or {})[k] ~= v then e.keys[k] = v end end
        if e.target or e.action or next(e.keys) or #e.literals > 0 then edits[r.id] = e else edits[r.id] = nil end
    end
    local tierWord = tostring(m.meta.base or m.meta.tier or ''):lower()
    if best.setName == 'Custom' then
        P.custom = true
        if tierWord ~= '' and tierWord ~= 'custom' then P.tier, P.guessed = tierWord, false end
        for _, r in ipairs(m.rows) do P.on[r.id] = r.on ~= false end
    elseif tierWord ~= '' then
        P.tier, P.guessed = tierWord, false
    end
    edits._saved = best.path
    S.engSave = S.engSave or {}
    S.engSave[mate.slot] = { at = best.saved, rev = tonumber(m.meta.revision) or 0, applied = m.meta.applied == 'yes', path = best.path, fromFile = true,
        list = P.custom and 'custom' or P.tier }
    return true
end

-- the state line of the last save: 'Saved revision N, HH:MM, applied' when the engine's edit revision is the one the file was saved at
function M.eng_save_text(ctx)
    local sv = S.engSave and S.engSave[ctx.slot]
    if not sv then return nil end
    local hhmm = os.date('%H:%M', sv.at or os.time())
    if sv.pending and sv.awaitStatus then return 'Saved ' .. hhmm .. ', asking the engine for her status...', M.theme.gold end
    if sv.pending then return 'Saved ' .. hhmm .. ', sending to the engine...', M.theme.gold end
    local erev = ctx.st and ctx.st.erev
    if sv.applied and sv.rev and erev ~= nil and erev == sv.rev then
        return string.format('Saved revision %d, %s, applied', sv.rev, hhmm), M.theme.ok
    end
    if sv.fileOnly then return 'Saved ' .. hhmm .. ', file only (Apply live is off)', M.theme.secondary end
    if sv.other then return 'Saved ' .. hhmm .. ', not the running list (Activate runs it)', M.theme.secondary end
    if sv.applied and erev ~= nil and erev ~= sv.rev then
        return string.format('Saved revision %d, %s; the engine is at revision %d now (changed since)', sv.rev, hhmm, erev), M.theme.gold
    end
    return 'Saved, not applied (engine did not confirm)', M.theme.warn or M.theme.gold
end

-- Move first as command words, one word each: pos=<spot> (none when pos is false) and pos.yalms / reach / tolerance / timeout.
-- One helper for an existing gambit's edit and a newly added gambit, so the two cannot drift apart.
function M.pos_pairs(pairs_, pos)
    pairs_[#pairs_ + 1] = { 'pos', pos and pos.spot or 'none' }
    for _, k in ipairs({ 'yalms', 'reach', 'tolerance', 'timeout' }) do
        if pos and pos[k] ~= nil then pairs_[#pairs_ + 1] = { 'pos.' .. k, tostring(pos[k]) } end
    end
    return pairs_
end

-- An action as command words: id(args) when it is short; a long one (a stand line of 100+ characters) as id(the args that fit) and the
-- rest as arg.<name>=<value> words, which the engine lays over the action (gown_rules arg.). Target and action travel on one line and a
-- line over RULE_LINE_MAX is never sent, so a long action was dropped whole and the engine kept the copied template's action.
M.ACTION_MAX = 50
function M.action_pairs(action)
    local Rv = M.Rv
    local whole = Rv.act_cmd(action)
    if #whole <= M.ACTION_MAX or action.like or type(action.args) ~= 'table' then return { { 'action', whole } } end
    local keys = {}
    for k in pairs(action.args) do keys[#keys + 1] = k end
    table.sort(keys)
    local head, rest = {}, {}
    for _, k in ipairs(keys) do
        local try = {}
        for kk, vv in pairs(head) do try[kk] = vv end
        try[k] = action.args[k]
        if #Rv.cmd_id(action.type, try) <= M.ACTION_MAX then head = try else rest[#rest + 1] = k end
    end
    local out = { { 'action', Rv.cmd_id(action.type, head) } }
    for _, k in ipairs(rest) do
        local v = Rv.cmd_id('x', { [k] = action.args[k] }):match('^x%([^=]+=(.*)%)$')
        if v then out[#out + 1] = { 'arg.' .. k, v } end
    end
    return out
end

-- A `rule set` / `rule add` that does not fit one say line goes as several: the add first (with its own id and place), then `set` lines. The target
-- and the action stay together (a line between them could be one the engine refuses).
-- 111: the server keeps 119 characters of a chat line, and gr_gown adds ' machine' (8) to each rule line (a 112 byte line lost its last
-- letter: `machin`, refused as bad_token)
M.RULE_LINE_MAX = 111
-- BG Wiki 'Look up' button: hidden for the 0.1.3 public test (no tester has the offline index, so it only showed a red 'helper not installed'); 0.1.5 decides its future.
M.WIKI_BUTTON = false
function M.rule_split(lines, B, op, slot, id, pairs_, newId)
    local whole = B.cmd.rule(op, slot, id, pairs_)
    if not whole then return end
    -- a new row always travels with its own id, on one line too: the engine named a short add '<template>_2', and the window
    -- could not tell its new row from the template it was copied from
    if op == 'add' and newId then
        local full, put = {}, false
        for _, p in ipairs(pairs_) do
            full[#full + 1] = p
            if p[1] == 'after' and not put then full[#full + 1], put = { 'id', newId }, true end
        end
        if not put then table.insert(full, 1, { 'id', newId }) end
        whole = B.cmd.rule(op, slot, id, full)
        if not whole then return end
    end
    -- every line too long for one say line is split, not only the like() form
    if #whole <= M.RULE_LINE_MAX then lines[#lines + 1] = whole return end
    local head, groups, pick = {}, {}, {}
    for _, p in ipairs(pairs_) do
        if p[1] == 'target' or p[1] == 'action' then pick[#pick + 1] = p
        elseif p[1] == 'after' and op == 'add' then head[#head + 1] = p
        else groups[#groups + 1] = { p } end
    end
    if #pick > 0 then table.insert(groups, 1, pick) end
    local target = id
    if op == 'add' then
        if newId then
            head[#head + 1] = { 'id', newId }
            target = newId
        end
        lines[#lines + 1] = B.cmd.rule('add', slot, id, head)
    end
    local cur = {}
    for _, g in ipairs(groups) do
        local try = {}
        for _, p in ipairs(cur) do try[#try + 1] = p end
        for _, p in ipairs(g) do try[#try + 1] = p end
        local l = B.cmd.rule('set', slot, target, try)
        if #cur > 0 and l and #l > M.RULE_LINE_MAX then
            lines[#lines + 1] = B.cmd.rule('set', slot, target, cur)
            cur = g
        else
            cur = try
        end
    end
    if #cur > 0 then lines[#lines + 1] = B.cmd.rule('set', slot, target, cur) end
end

-- true when her rows run by Gambits but the engine's row list is not (all) read: the status listed none, or its [gown-row] lines are still coming
-- (review S2, 12/12) the bridge's _collect alone is no sign of that: the engine's own push status (pushCheck: a status line, no row lines
-- after it) sets it and nothing clears it, while the previous complete list is kept. Every rule save bumps rev, so a push followed each Save
-- and the next Save was refused. Only a list really being replaced counts: _started (the first new row cleared the old list) and not all in.
function M.eng_rows_unread(ctx)
    local st = ctx.st
    if not (ctx.owned and st and st.known) then return false end
    local want = tonumber(st.rows_count) or 0
    local have = #(st.rows or {})
    return want == 0 or (st._collect == true and st._started == true) or have < math.min(want, 128)
end

-- the order `rule move` works on: the engine's own rows of her list (gown_rules currentOrder), never the shared rows (camp, town, rest), which the
-- status lists with order 0 and `rule move` does not know (unknown_row; they also shifted every later to=<n> by one)
function M.eng_move_order(stRows)
    local list = {}
    for i, r in ipairs(stRows or {}) do
        if not r.shared and (tonumber(r.order) or 0) > 0 then list[#list + 1] = { id = r.id, o = tonumber(r.order), i = i } end
    end
    table.sort(list, function(a, b) if a.o ~= b.o then return a.o < b.o end return a.i < b.i end)
    local out = {}
    for _, e in ipairs(list) do out[#out + 1] = e.id end
    return out
end

-- A live reorder is applied only after a fresh engine status gives this exact
-- non-shared order back.  The status rows retain stable IDs and switches.
function M.eng_order_matches(stRows, want)
    if not want then return true end
    local got = M.eng_move_order(stRows)
    if #got ~= #want then return false end
    for i, id in ipairs(want) do if got[i] ~= id then return false end end
    return true
end

-- the fewest `rule move <row> to=<n>` steps that turn cur into want (same ids): the longest run of rows already in order stays, every other row
-- goes right after the row it follows in want. Returns { { id, n }, ... } in the order to send (each n counted as the engine does: after the removal).
function M.eng_move_plan(cur, want)
    local at = {}
    for i, id in ipairs(cur) do at[id] = i end
    -- longest increasing run of cur positions along want (patience sort with back links)
    local tails, prev = {}, {}
    for n, id in ipairs(want) do
        local p = at[id] or 0
        local lo, hi = 1, #tails
        while lo <= hi do
            local mid = math.floor((lo + hi) / 2)
            if at[want[tails[mid]]] < p then lo = mid + 1 else hi = mid - 1 end
        end
        tails[lo] = n
        prev[n] = lo > 1 and tails[lo - 1] or nil
    end
    local keep = {}
    local n = tails[#tails]
    while n do keep[want[n]] = true n = prev[n] end
    local sim, plan = {}, {}
    for i, id in ipairs(cur) do sim[i] = id end
    for k, id in ipairs(want) do
        if not keep[id] then
            for j, x in ipairs(sim) do if x == id then table.remove(sim, j) break end end
            local to = 1
            if k > 1 then
                for j, x in ipairs(sim) do if x == want[k - 1] then to = j + 1 break end end
            end
            table.insert(sim, to, id)
            plan[#plan + 1] = { id, to }
        end
    end
    return plan
end

-- the rule commands that make the engine run what the window shows for this mate (only what differs from the shipped rows / the engine)
function M.eng_diff_lines(ctx, mate)
    local Rv, B = M.Rv, M.gown.bridge and M.gown.bridge()
    if not (B and B.cmd.rule) then return {} end
    local lines, slot = {}, ctx.slot
    -- what the Save changes, in the window's words (the one chat line names them): ctx._saveNotes
    local notes = {}
    ctx._saveNotes = notes
    local function nameOf(row)
        local n = row and row.actionName
        if type(n) == 'string' and n ~= '' then return n end
        return (tostring(row and row.id or '?'):gsub('_', ' '))
    end
    local function keyWord(k)
        k = tostring(k)
        if #k <= 3 then return k:upper() end
        return (k:gsub('_', ' '))
    end
    local byId = {}
    for _, r in ipairs(ctx.rows) do byId[r.id] = r end
    -- the diff needs the engine's row list. A status that lists no rows, or whose [gown-row] lines are not all in yet, made
    -- every ON row look new: Save sent a `rule add` for each (30 lines for an unchanged list). Then nothing is sent (eng_save: not applied).
    ctx._engBlind = M.eng_rows_unread(ctx)
    if ctx._engBlind then return {} end
    if S.engBuiltNext then S.engBuiltNext[slot] = nil end
    local engOn = {}
    for _, r in ipairs(ctx.st and ctx.st.rows or {}) do engOn[r.id] = r.on end
    local prevEngine = 'first'
    for _, row in ipairs(ctx.rows) do
        if not row.plumbing then
            local e = ctx.edits[row.id] or {}
            local pairs_ = {}
            if e.target then pairs_[#pairs_ + 1] = { 'target', e.target } end
            if e.action then
                -- a stand line of a shipped stand row: only the arguments that differ travel, as arg.<name>=<value> overlays (the engine lays them over the shipped action). The whole
                -- action (a healer spot carries side, sideSign, slot, apart, next_to, yalms ...) is longer than the 120 byte /say line and was cut in the middle of a word.
                local shipped, diffs, removed = (row.def and row.def.action) or row.action, {}, false

                if Rv.is_stand(e.action) and Rv.is_stand(shipped) then
                    local sa = shipped.args or {}
                    for k, v in pairs(e.action.args or {}) do if sa[k] ~= v and not (k == 'anchor' and sa[k] == nil) then diffs[#diffs + 1] = k end end
                    for k in pairs(sa) do if (e.action.args or {})[k] == nil then removed = true end end
                    table.sort(diffs)
                end
                if #diffs > 0 and not removed and not e.action.like then
                    for _, k in ipairs(diffs) do pairs_[#pairs_ + 1] = { 'arg.' .. k, Rv.enc(e.action.args[k]) } end
                else
                    for _, p in ipairs(M.action_pairs(e.action)) do pairs_[#pairs_ + 1] = p end
                end
            end
            if e.when then pairs_[#pairs_ + 1] = { 'when', e.when } end
            for _, lit in ipairs(e.literals or {}) do pairs_[#pairs_ + 1] = { lit.arg, Rv.enc(lit.value) } end
            if e.pos ~= nil then M.pos_pairs(pairs_, e.pos) end       -- Move first: pos=<spot> (none clears it) and its numbers
            local inEngine = engOn[row.id] ~= nil
            local want = row.on == true
            local sig = table.concat((function() local t = {} for _, p in ipairs(pairs_) do t[#t + 1] = p[1] .. '=' .. tostring(p[2]) end return t end)(), ' ')
            if ctx.owned and not inEngine and want then
                -- a gambit outside the running set that is ON here: the engine takes it into her set
                pairs_[#pairs_ + 1] = { 'after', prevEngine }
                M.rule_split(lines, B, 'add', slot, row.id, pairs_)
                notes[#notes + 1] = nameOf(row) .. ' added'
            elseif inEngine or not ctx.owned then
                if #pairs_ > 0 and e._sentSig ~= sig then
                    M.rule_split(lines, B, 'set', slot, row.id, pairs_)
                    notes[#notes + 1] = nameOf(row) .. ' changed'
                end
                if ctx.owned and inEngine and engOn[row.id] ~= want then
                    local l = B.cmd.row(slot, row.id, want)
                    if l then lines[#lines + 1] = l notes[#notes + 1] = nameOf(row) .. (want and ' on' or ' off') end
                end
            end
            e._pendingSig = sig
            for k, v in pairs(e.keys or {}) do
                local l = B.cmd.set and B.cmd.set(slot, row.id, k, v)
                if l and e._sentKeys ~= nil and e._sentKeys[k] == v then l = nil end
                if l then lines[#lines + 1] = l notes[#notes + 1] = nameOf(row) .. ' ' .. keyWord(k) .. ' ' .. tostring(v) end
            end
            if inEngine then prevEngine = row.id end
        end
    end
    -- the FFXII screen: new gambits (`rule add`), removed ones (`rule del`) and the order you set (`rule move ... to=n`)
    local ed = ctx.edits
    if ctx.owned and ctx.st and ctx.st.known then
        local from
        for _, r in ipairs(ctx.rows) do if not r.plumbing and engOn[r.id] ~= nil and not from then from = r.id end end
        for k, a in ipairs(ed._added or {}) do
            if from and a.action then
                local ps = { { 'after', prevEngine }, { 'target', a.target } }
                for _, p in ipairs(M.action_pairs(a.action)) do ps[#ps + 1] = p end
                ps[#ps + 1] = { 'when', a.when or 'none' }
                -- ON / OFF as the user set it, always said: without on=1 the engine's copy kept the template's switch (OFF)
                ps[#ps + 1] = { 'on', a.on == false and 0 or 1 }
                if a.pos then M.pos_pairs(ps, a.pos) end
                local newId = string.format('my_%d_%d', os.time() % 1000000, k)
                M.rule_split(lines, B, 'add', slot, from, ps, newId)
                notes[#notes + 1] = tostring(a.actionName or 'new gambit') .. ' added'
                -- what the user built, kept here: the engine's [gown-rule] echo of it can be cut at the chat line limit
                M.built_put(slot, newId, { job = ctx.job, from = from, after = prevEngine, target = a.target, when = a.when or 'none', action = Rv.act_cmd(a.action),
                    actionName = a.actionName, condText = a.condText, on = a.on ~= false })
                prevEngine = newId    -- the next new row follows this one: with the same after= each add landed before the one added before it
            end
        end
        for id in pairs(ed._del or {}) do
            local l = B.cmd.rule('del', slot, id)
            if l then lines[#lines + 1] = l notes[#notes + 1] = nameOf(byId[id] or { id = id }) .. ' removed' end
        end
        if ed._order then
            local cur, want, vis = M.eng_move_order(ctx.st.rows), {}, {}
            local inCur = {}
            for _, id in ipairs(cur) do inCur[id] = true end
            for _, id in ipairs(ed._order) do if inCur[id] and not (ed._del or {})[id] then vis[#vis + 1] = id end end
            local isVis = {}
            for _, id in ipairs(vis) do isVis[id] = true end
            local k = 0
            for i, id in ipairs(cur) do
                if isVis[id] then k = k + 1 want[i] = vis[k] else want[i] = id end
            end
            for _, mv in ipairs(M.eng_move_plan(cur, want)) do
                local l = B.cmd.rule('move', slot, mv[1], { 'to=' .. mv[2] })
                if l then
                    lines[#lines + 1] = l
                    if not notes.moved then notes.moved = true notes[#notes + 1] = 'order changed' end
                end
            end
        end
    end
    return lines
end

-- write the file (and, with Apply live, send the changes first; the file is written again with the revision the engine confirms)
function M.eng_write_file(ctx, mate, meta)
    local Rv = M.Rv
    local setName = ctx.P.custom and 'Custom' or tostring(Rv.tier_name(ctx.P.tier))
    local dir, file = M.eng_save_path(mate, setName)
    if not dir then return nil, 'no config folder' end
    pcall(function() if ashita and ashita.fs and ashita.fs.create_directory then ashita.fs.create_directory(dir) end end)
    local rows = {}
    for _, row in ipairs(ctx.rows) do
        if not row.plumbing then
            rows[#rows + 1] = { def = row.def, on = row.on, edit = ctx.edits[row.id], from = row.custom and row.src or nil,
                when = row.custom and row.rule and not row.rule.cut and row.rule.when or nil }   -- a cut echo is never written (rule_with_built)
        end
    end
    local text = Rv.to_text({ job = tostring(mate.job):upper(), tier = setName, base = ctx.P.custom and Rv.tier_name(ctx.P.tier) or nil,
        name = 'My ' .. tostring(mate.name) .. ' ' .. setName, revision = meta.revision, saved = meta.saved, applied = meta.applied }, rows)
    local path = dir .. file
    local tmp, bak = path .. '.tmp', path .. '.bak'
    local f, openErr = io.open(tmp, 'wb')
    if not f then return nil, openErr end
    local wrote, writeErr = f:write(text)
    local closed, closeErr = f:close()
    if not wrote or not closed then
        os.remove(tmp)
        return nil, writeErr or closeErr
    end

    -- Windows cannot rename over an existing file. Keep it beside the staged revision until replacement succeeds.
    local previous = io.open(path, 'rb')
    if previous then
        previous:close()
        os.remove(bak)
        local backedUp, backupErr = os.rename(path, bak)
        if not backedUp then os.remove(tmp) return nil, backupErr end
    end
    local moved, moveErr = os.rename(tmp, path)
    if not moved then
        os.remove(tmp)
        if previous then
            local restored, restoreErr = os.rename(bak, path)
            if not restored then return nil, 'previous revision kept at ' .. bak .. ': ' .. tostring(restoreErr) end
        end
        return nil, moveErr
    end
    if previous then os.remove(bak) end
    if S.savedInfo then S.savedInfo[path] = nil end
    return path
end

-- a Save made before the engine answered for her waits this long for her status (M.eng_save asked for it), then says not applied
M.STATUS_WAIT = 10

-- a save waiting for her status: when a status newer than the Save is in and her row list is read, Save again (the changes go out);
-- an edit or another list picked since, or no answer in time: not applied, and the line says so
local function eng_save_resume(ctx, mate, sv)
    local st = ctx.st or {}
    local job = mate and mate.job and tostring(mate.job):upper() or nil
    local changed = (ctx.edits and ctx.edits._dirty) or (sv.preset ~= nil and sv.preset ~= ctx.presetName) or (sv.job ~= nil and job ~= sv.job)
    local late = now() - (sv.sentAt or 0) > (sv.timeout or M.STATUS_WAIT)
    local answered = st.known == true and st.unknown ~= true and st.stale ~= true and (tonumber(st.status_seq) or 0) > (sv.statusSeq or 0)
        and not M.eng_rows_unread(ctx)
    if not (changed or late or answered) then return end
    sv.awaitStatus, sv.pending = nil, false
    if changed or late then sv.unconfirmed = true end
    if changed then
        say('Saved, not applied: the list changed after that Save. Press Save to apply it.', 'warn')
    elseif late then
        say('Saved, not applied: the engine did not answer for ' .. tostring(mate and mate.name or 'her') .. '. Press Save again in a moment.', 'warn')
    elseif M.eng_save(ctx, mate, true) and sv.clearStructural then
        local ed = ctx.edits
        ed._ge, ed._added, ed._del, ed._order = {}, {}, {}, nil   -- sent with this Save, as M.gambit_edit's Save does when she has answered
        bump()
    end
end

-- every frame: a save waiting for the engine's answers. Applied = one ok [gown-ack] cmd=rule per rule line and none refused.
function M.eng_save_tick(ctx, mate)
    local sv = S.engSave and S.engSave[ctx.slot]
    if not (sv and sv.pending) then return end
    if sv.awaitStatus then return eng_save_resume(ctx, mate, sv) end
    local st = ctx.st or {}
    local got = (st.rule_acks or 0) - (sv.acks0 or 0)
    local bad = (st.rule_fails or 0) - (sv.fails0 or 0)
    local done = got >= (sv.expect or 0)
    local reorderProof = true
    if sv.expectedOrder then
        reorderProof = st.known == true and st.unknown ~= true and st.stale ~= true
            and st.status_seq ~= nil and st.status_seq > (sv.statusSeq or -1)
            and not st._collect and (not sv.mateId or sv.mateId == st.id)
            and sv.slot == ctx.slot and (not mate or mate.slot == nil or mate.slot == sv.slot)
            and (not sv.job or st.job == sv.job) and M.eng_order_matches(st.rows, sv.expectedOrder)
        -- A rule ack says the command arrived, not that a later status has the
        -- requested order. Keep this save pending while that status can arrive.
        if done and bad == 0 and not reorderProof and now() - (sv.sentAt or 0) <= (sv.timeout or 10) then return end
    end
    if done and bad == 0 and now() - (sv.sentAt or 0) <= (sv.timeout or 10) then
        -- the new rows of this save are written once the engine lists them (its status follows the last answer): written at the last
        -- answer, the file lost them (the window shows a new row only while its save is on the way or once the engine lists it)
        local has = {}
        for _, r in ipairs(st.rows or {}) do has[r.id] = true end
        for id, b in pairs(M.built_of(ctx.slot)) do
            if b.save == sv and not has[id] then return end
        end
    end
    if done or now() - (sv.sentAt or 0) > (sv.timeout or 10) then
        sv.pending = false
        sv.applied = done and bad == 0 and st.erev ~= nil and reorderProof
        sv.rev = st.erev or 0
        sv.refused = bad
        sv.unconfirmed = not sv.applied or nil
        if sv.applied then
            for _, row in ipairs(ctx.rows) do
                local e = ctx.edits[row.id]
                if e then
                    e._sentSig = e._pendingSig
                    e._sentKeys = {}
                    for k, v in pairs(e.keys or {}) do e._sentKeys[k] = v end
                end
            end
        end
        local path = M.eng_write_file(ctx, mate, { revision = sv.rev, saved = sv.at, applied = sv.applied })
        if sv.applied then
            say(string.format('Saved revision %d and applied: %s', sv.rev, tostring(path)), true)
        else
            say(string.format('Saved, not applied (engine did not confirm%s): %s', bad > 0 and string.format('; %d change(s) refused, see the engine line', bad) or '',
                tostring(path)), 'warn')   -- the window line only: the chat has the echo's one summary / failure line
        end
    end
end

local function edit_of(ctx, id)
    local e = ctx.edits[id]
    if not e then e = { keys = {}, literals = {} } ctx.edits[id] = e end
    return e
end

local function changed(ctx, text)
    ctx.edits._dirty = true
    bump()
    say(text, 'warn')
end

-- ("When I clicked in a gambit when they were off, it automatically activated the entire rule set") the first edit that
-- turns the view Custom must not change what the other lines show: until then they follow the engine's own ON / OFF (or the tier's), and
-- Custom reads the tier set, so one click used to flip every line ON and Save sent a row switch for each. Freeze the pattern as shown first.
function M.freeze_pattern(ctx)
    if ctx.P.custom then return end
    for _, r in ipairs(ctx.rows or {}) do
        if ctx.P.on[r.id] == nil then ctx.P.on[r.id] = r.on == true end
    end
end

-- a shared engine row (camp_pull, town_quiet, rest): it is in no list's set and its ON / OFF is the engine's switch only (the window reads it
-- from the status), so a click goes to the engine at once (`!gown row`, the engine takes a shared row there). It marks no change and never
-- turns the list Custom; the bar shows the asked state, [Pending], until the engine's row line confirms it.
function M.shared_chip(slot, id) return 'row:' .. tostring(slot) .. ':' .. tostring(id) end
function M.eng_shared_switch(ctx, id, on, name)
    if not (M.gown and M.gown.row) then return false end
    M.gown.row(ctx.slot, id, on)
    M.chip_set(M.shared_chip(ctx.slot, id), 'pending', on)
    say(tostring(name or id) .. ': ' .. (on and 'on' or 'off') .. ' sent to the engine (a shared gambit: it switches at once, not with Save).', 'warn')
    bump()
    return true
end
-- what a shared bar shows: the asked state while its switch is on the way, else the engine's
function M.shared_shown(slot, id, engineOn)
    local c = S.chips[M.shared_chip(slot, id)]
    if c and c.want ~= nil and M.chip_get(M.shared_chip(slot, id), engineOn) == 'pending' then return c.want end
    return engineOn
end

-- a pill's ON / OFF: live (the engine's row, `!gown row`) when the shown pattern is the one she runs, else the Preset turns Custom
local function toggle(ctx, row)
    if row.soon then return end      -- Coming soon: nothing to switch
    if row.shared then M.eng_shared_switch(ctx, row.id, not row.on, row.actionName) return end
    if ctx.liveView and row.engine then
        M.gown.row(ctx.slot, row.id, not row.on)
        M.chip_set('row:' .. tostring(ctx.slot) .. ':' .. tostring(row.id), 'pending', not row.on)   -- [Pending] in this very frame
        say(row.actionName .. ': ' .. (row.on and 'off' or 'on') .. ' sent to the engine.', 'warn')
        return
    end
    M.freeze_pattern(ctx)
    ctx.P.on[row.id] = not row.on
    ctx.P.custom = true
    changed(ctx, row.actionName .. ': ' .. (row.on and 'off' or 'on') .. '. Custom set: Activate applies it.')
end

M.eng_toggle_row = toggle

-- Reset to preset: this list goes back to the ON / OFF pattern its level ships with (your hand switches and the Custom mark are dropped). Nothing is
-- sent until Activate / Save; the master switch (Activate Gambits Revamped, Active) is untouched.
function M.eng_reset_preset(mate)
    local ctx = M.eng_ctx(mate)
    if not ctx then return false end
    local tier = ctx.P.tier or S.lastTier or 'intermediate'
    ctx.P.tier, ctx.P.custom, ctx.P.on, ctx.P.guessed, ctx.P.handCustom = tier, false, {}, false, nil
    for k in pairs(ctx.edits or {}) do
        if type(k) == 'string' and k:sub(1, 1) ~= '_' then ctx.edits[k].on = nil end
    end
    bump()
    say('Back to the ' .. tostring(PRESET_NAME[tier] or tier) .. ' preset: its rows are ON or OFF as shipped. Activate applies it.', 'warn')
    return true
end

function M.eng_pick_preset(mate, choice)
    local ctx = M.eng_ctx(mate)
    if not ctx then return end
    S.engFollowed = S.engFollowed or {}
    S.engFollowed[tostring(mate.slot) .. ':' .. tostring(mate.job)] = 'hand'   -- a pick by hand ends the follow of the active list
    if choice == 'custom' then
        local stash = ctx.P.stash
        ctx.P.stash = nil
        if stash and stash.name == mate.name and stash.id == (ctx.st and ctx.st.id) and next(ctx.P.on) == nil then
            ctx.P.on, ctx.P.tier = stash.on, stash.tier
        else
            M.freeze_pattern(ctx)
        end
        ctx.P.custom, ctx.P.guessed, ctx.P.handCustom = true, false, true   -- the Custom row picked to view: Save keeps it in its file
    else
        keep_pattern(ctx.P, mate, ctx.st)
        ctx.P.tier, ctx.P.custom, ctx.P.on, ctx.P.guessed, ctx.P.handCustom = choice, false, {}, false, nil
        S.lastTier = choice   -- Activate Gambits Revamped uses it
    end
    bump()
end

-- The pill list (the 0.2.2 rows), shared by the squad mates and your character (gr_player.lua):
--   items[i] = { id, num, on, grey, line ('Target: sentence'), actionName, tint, foe, tip }; grey = the row cannot run here (40 % alpha)
--   opts = { sel = index, id = unique id, onToggle = fn(i), onSelect = fn(i), scrollTo = bool, tipOn = text }
-- Returns the hovered index (or nil). Draw-list vectors are reused; the cut text is kept on the item until the width changes.
local PV = { a = { 0, 0 }, b = { 0, 0 }, c = { 0, 0 } }
function M.draw_pills(items, height, opts)
    local g, t = imgui(), M.theme
    local _, D = M.density()
    local hovered
    child('##gr-pills-' .. tostring(opts.id or ''), { 0, height }, function()
        local lh = g.GetTextLineHeight and g.GetTextLineHeight() or s(16)
        local h = math.max(s(D.pill), lh + s(8))
        local handW, arrowW = h, s(26)
        local rowW = math.max(s(360), available())
        local barsW = rowW - handW - arrowW * 2 - s(10)
        local w1 = math.floor(barsW * 0.70)   -- the sentence pill gets the room, the action pill keeps a short name
        local gap = s(8)
        local w2 = barsW - w1 - gap
        local onW = s(64)
        local fs = (g.GetFontSize and g.GetFontSize() or lh) * 1.4
        local font = g.GetFont and g.GetFont() or nil
        for n, it in ipairs(items) do
            g.PushID(n)
            local okId, errId = pcall(function()
                local selected = opts.sel == n
                local off = not it.on
                local dim = it.grey and 0.40 or (off and 0.70 or 1)
                local x0, y0 = g.GetCursorPosX(), g.GetCursorPosY()
                local base = it.tint or t.ally
                local tint = it.grey and t.idle or (off and times(base, 0.55) or base)
                local bx = x0 + arrowW + handW
                g.SetCursorPos({ bx, y0 })
                local sp = screen_pos()
                local sx, sy = sp[1] or sp.x, sp[2] or sp.y
                pill(w1, h, tint, selected)
                g.SetCursorPos({ bx + w1 + gap, y0 })
                pill(w2, h, tint, selected)
                g.SetCursorPos({ bx, y0 })
                if bar('##on', false, h, onW, nil, true) then
                    if opts.onSelect then opts.onSelect(n) end
                    if opts.onToggle and not it.grey then opts.onToggle(n) end
                end
                if g.IsItemHovered and g.IsItemHovered() then hovered = n end
                tooltip(it.grey and it.tip or opts.tipOn)
                g.SetCursorPos({ bx + onW, y0 })
                if bar('##cond', selected, h, w1 - onW, tint, true) and opts.onSelect then opts.onSelect(n) end
                if g.IsItemHovered and g.IsItemHovered() then hovered = n end
                tooltip(it.tip or it.line)   -- the whole sentence (the pill cuts a long one)
                g.SetCursorPos({ bx + w1 + gap, y0 })
                if bar('##act', selected, h, w2, tint, true) and opts.onSelect then opts.onSelect(n) end
                if g.IsItemHovered and g.IsItemHovered() then hovered = n end
                tooltip(it.actionName)
                local ty = sy + (h - lh) / 2
                local txt = it.grey and t.muted or (off and t.secondary or (selected and t.gold or t.text))
                local numX = sx + s(54)
                local textX = numX + s(40)
                local chip = it.chipKey and not it.soon and M.chip_get(it.chipKey, it.row and (it.row.on == true))
                local chipTxt = it.soon and ('[' .. tostring(it.soon) .. ']') or (chip and ('[' .. M.CHIP_WORD[chip] .. ']'))
                local chipW = chipTxt and (text_w(chipTxt) + s(10)) or 0
                local wL, wA = w1 - (textX - sx) - s(10) - chipW, w2 - h - s(14)
                if it._wL ~= wL or it._wA ~= wA or it._line ~= it.line or it._act ~= it.actionName then
                    it._wL, it._wA, it._line, it._act = wL, wA, it.line, it.actionName
                    it._fitL, it._fitA, it._num = fit_px(it.line or '', wL), fit_px(it.actionName or '', wA), tostring(it.num or n)
                end
                pcall(function()
                    local draw = g.GetWindowDrawList()
                    PV.a[1], PV.a[2] = numX, sy + (h - fs) / 2
                    if font then draw:AddText(font, fs, PV.a, u32({ 1, 1, 1, (off and 0.18 or 0.32) * dim }), it._num) end
                    local ax = sx + w1 + gap
                    local cx, cy, rad = ax + h * 0.5, sy + h * 0.5, h * 0.30
                    PV.a[1], PV.a[2] = cx, cy
                    draw:AddCircleFilled(PV.a, rad, u32({ 0.96, 0.97, 1, 0.95 * dim }), 16)
                    PV.a[1], PV.a[2], PV.b[1], PV.b[2], PV.c[1], PV.c[2] = cx - rad * 0.35, cy - rad * 0.55, cx - rad * 0.35, cy + rad * 0.55, cx + rad * 0.60, cy
                    -- a foe row keeps its mark: the play bead is red
                    draw:AddTriangleFilled(PV.a, PV.b, PV.c, it.foe and u32(t.foe or { 0.85, 0.30, 0.28, 1 }) or u32(times(tint, 0.55)))
                    local ax2, rr = sx + w1 + gap + w2 + s(4) + (arrowW - s(2)) / 2, h * 0.20
                    PV.a[1], PV.a[2], PV.b[1], PV.b[2], PV.c[1], PV.c[2] = ax2 - rr, cy - rr * 0.8, ax2 + rr, cy - rr * 0.8, ax2, cy + rr
                    draw:AddTriangleFilled(PV.a, PV.b, PV.c, u32({ 1, 1, 1, 0.25 }))
                    if selected then
                        PV.a[1], PV.a[2], PV.b[1], PV.b[2] = sx - 1, sy - 1, sx + w1 + gap + w2 + 1, sy + h + 1
                        draw:AddRect(PV.a, PV.b, u32(t.gold), h / 2, 0, 1.5)
                    end
                end)
                otext(sx + s(12), ty, off and 'OFF' or 'ON', (off or it.grey) and t.muted or t.cursor)
                otext(textX, ty, it._fitL, txt)
                if chipTxt then otext(sx + w1 - chipW, ty, chipTxt, it.soon and t.muted or (t[M.CHIP_COLOR[chip]] or t.gold)) end
                otext(sx + w1 + gap + h + s(4), ty, it._fitA, txt)
                if selected then
                    hand(sx - handW + 2, sy + (h - handW * 0.9) / 2, handW * 0.9)
                    if opts.scrollTo and g.SetScrollHereY then pcall(g.SetScrollHereY, 0.5) end
                end
                g.SetCursorPos({ x0, y0 + h })
                g.Dummy({ 1, s(D.gap) })
            end)
            g.PopID()
            if not okId then error(errId, 0) end   -- the pop above ran either way
        end
    end)
    return hovered
end

-- the colour legend under a list: Beginner / Intermediate / Advanced
function M.tier_legend()
    local g, t = imgui(), M.theme
    for i, tn in ipairs({ 'Beginner', 'Intermediate', 'Advanced' }) do
        local p = screen_pos()
        local x, y = p[1] or p.x, p[2] or p.y
        local sz = s(12)
        pcall(function()
            PV.a[1], PV.a[2], PV.b[1], PV.b[2] = x, y + s(3), x + sz, y + s(3) + sz
            g.GetWindowDrawList():AddRectFilled(PV.a, PV.b, u32(tier_tint(tn)), s(3))
        end)
        g.Dummy({ sz + s(4), sz })
        same(s(4))
        colored(t.secondary, (M.Rv and M.Rv.tier_label and M.Rv.tier_label(tn)) or tn)
        if i < 3 then same(s(14)) end
    end
    same(s(14))
    colored(t.muted, 'Red play bead = acts on the foe.')
end

-- the engine rows as pill items (made when the rows change, not per frame)
local function items_of(ctx, list)
    if ctx.items and ctx.itemsFor == list and ctx.itemsWsp == (M.wspick and M.wspick.version) then return ctx.items end
    ctx.itemsWsp = M.wspick and M.wspick.version
    local items = {}
    for n, it in ipairs(list) do
        local row = it.row
        local wsText = not row.custom and M.wspick and M.wspick.is_ws_row(row) and M.wspick.action_text(ctx.slot) or nil
        items[n] = { id = row.id, num = it.i, line = row.line, actionName = wsText or row.actionName, foe = tostring(row.target or ''):sub(1, 3) == 'foe',
                     tint = row.plumbing and M.theme.idle or tier_tint(row.tier), on = row.on, row = row, chipKey = 'row:' .. tostring(ctx.slot) .. ':' .. tostring(row.id),
                     tip = row.line .. string.char(10) .. row.label .. (row.tier and (string.char(10) .. 'In ' .. tostring(M.Rv and M.Rv.tier_label(row.tier) or row.tier) .. ' and up.') or '') }
        if row.soon then      -- greyed out, cannot be switched on, says Coming soon
            local word = M.Rv.soon_word()
            items[n].grey, items[n].soon, items[n].on = true, word, false
            items[n].tip = word .. ': this gambit is switched off for now and cannot be turned on.' .. string.char(10) .. items[n].tip
        end
    end
    ctx.items, ctx.itemsFor = items, list
    return items
end

local function choices_for(mate)
    local k = table.concat({ tostring(mate.slot), tostring(mate.job), tostring(mate.level), tostring(mate.sub), tostring(mate.subLevel), tostring(S.cat ~= nil) }, '/')
    S.actChoices = S.actChoices or {}
    if not S.actChoices[k] then S.actChoices = { [k] = M.Rv.action_choices(mate, S.cat) } end
    return S.actChoices[k]
end

local function field_label(text, labelW)
    local g = imgui()
    colored(M.theme.muted, text)
    if g.SameLine then g.SameLine(labelW, 0) end
end

-- one number: a percent is a dropdown 10..90 step 5, any other number a [-] value [+] stepper. Returns the new value or nil.
function M.value_widget(id, cur, pct, step, choices)
    local new = cur
    if choices then
        -- (placement) a number with a fixed grid is a dropdown of exactly its values: yalms 0.5 to 20 in 0.5 steps (never past the reach), apart 1 to 5; nothing outside can be typed
        local vals, has = {}, false
        for _, v in ipairs(choices) do vals[#vals + 1] = v if v == cur then has = true end end
        if not has and cur then table.insert(vals, 1, cur) end
        width(s(90))
        new = combo(id, cur, vals, function(v) return tostring(v) end)
    elseif pct then
        local vals, has = {}, false
        for _, v in ipairs(M.Rv.PCT) do vals[#vals + 1] = v if v == cur then has = true end end
        if not has and cur then table.insert(vals, 1, cur) end
        width(s(90))
        new = combo(id, cur, vals, function(v) return tostring(v) .. '%' end)
    else
        if button('-' .. id .. 'm', s(30)) then new = math.max(0, (cur or 0) - (step or 1)) end
        same(s(8))
        colored(M.theme.text, tostring(cur))
        same(s(8))
        if button('+' .. id .. 'p', s(30)) then new = (cur or 0) + (step or 1) end
    end
    if new ~= cur then return new end
    return nil
end

local function value_picker(ctx, row, f)
    local e = edit_of(ctx, row.id)
    local new = M.value_widget('##gr-ev-' .. row.id .. '-' .. tostring(f.key or f.arg), f.value, f.pct, f.step, f.choices)
    tooltip(f.live and ((ctx.owned and row.engine) and 'Goes live at once (!gown set).' or 'Save sends it (Apply live) and writes the file.')
        or 'Written in the gambit line: Save sends it to the engine (Apply live, !gown rule set) and writes the file.')
    if new == nil then return end
    if f.key then
        e.keys[f.key] = new
        local B = M.gown.bridge and M.gown.bridge()
        local text = ctx.owned and row.engine and B and B.cmd.set and B.cmd.set(ctx.slot, row.id, f.key, new)
        if text and M.gown.send(text) then
            ctx.edits._dirty = true
            bump()
            say(string.format('%s: %s %s sent to the engine.', row.actionName, f.label or f.key, tostring(new)), true)
        else
            changed(ctx, string.format('%s: %s %s. Save applies it.', row.actionName, f.label or f.key, tostring(new)))
        end
    else
        local found
        for _, lit in ipairs(e.literals) do if lit.arg == f.arg then lit.value, found = new, true end end
        if not found then e.literals[#e.literals + 1] = { arg = f.arg, value = new } end
        changed(ctx, string.format('%s: %s %s. Save sends it to the engine (Apply live) and writes the file.', row.actionName, f.label or f.arg, tostring(new)))
    end
end

-- the Selected gambit editor under the list: target (Self first), the sentence, the numbers one per line, the action
local function selected_editor(ctx, row, mate, movement)
    local Rv, t, g = M.Rv, M.theme, imgui()
    local _, D = M.density()
    local labelW = s(D.label + 30)
    local e = ctx.edits[row.id]
    heading(string.format('Selected gambit %d: %s', S.engSel or 1, row.label))
    field_label('Set', labelW)
    colored(t.secondary, row.tier and ('In ' .. tostring(M.Rv and M.Rv.tier_label(row.tier) or row.tier) .. ' and up') or 'Engine row')
    field_label('Target', labelW)
    width(s(220))
    local tgt = combo('##gr-er-t-' .. row.id, row.target, Rv.target_choices(row.target), Rv.target_label)
    local target = row.target
    local when = (e and e.when) or (row.rule and row.rule.when)
    if tgt ~= target then
        local why = M.mate_pair_reason(tgt, when, row.action, mate.job)
        if why then say(why, false)
        else
            target = tgt
            edit_of(ctx, row.id).target = tgt
            changed(ctx, row.actionName .. ': target ' .. Rv.target_label(tgt) .. '. Save sends it to the engine (Apply live) and writes the file.')
        end
    end
    field_label('When', labelW)
    if g.PushTextWrapPos then g.PushTextWrapPos(0) end
    colored(t.secondary, row.sentence)
    if g.PopTextWrapPos then g.PopTextWrapPos() end
    for _, f in ipairs(Rv.fields(row.def, e and e.keys, e and e.literals)) do
        field_label(f.label or Rv.pretty(f.key or f.arg), labelW)
        value_picker(ctx, row, f)
    end
    if not movement then
        field_label('Action', labelW)
        local list = M.mate_choices(mate)
        local cur = row.actionName
        local keys, byKey = { cur }, { [cur] = { label = cur, action = row.action } }
        for _, c in ipairs(list) do if not byKey[c.key] then keys[#keys + 1], byKey[c.key] = c.key, c end end
        width(math.max(s(220), math.min(s(380), available() - s(8))))
        local pick = combo('##gr-er-a-' .. row.id, cur, keys, nil,
            function(k) local c = byKey[k] return c and c.level and c.level > 1 and ('Lv ' .. c.level .. (c.sub and (' (' .. c.sub .. ' sub)') or '')) or nil end)
        if pick ~= cur and byKey[pick] then
            local why = M.mate_pair_reason(target, when, byKey[pick].action, mate.job)
            if why then say(why, false)
            else
                local ed = edit_of(ctx, row.id)
                ed.action, ed.actionName = byKey[pick].action, pick
                changed(ctx, row.label .. ': ' .. pick .. '. Save sends it to the engine (Apply live) and writes the file.')
            end
        end
    end
    if M.refs then pcall(M.refs.draw_action, g, t, row.actionName, mate and mate.job) end -- Obsidian References (gr_refs.lua, read only)
    -- BG Wiki (gr_wiki.lua): advisory text from the player's local index; never an action, never sent
    local W = M.wiki
    if W and M.WIKI_BUTTON then
        field_label('BG Wiki', labelW)
        if button('Look up##gr-er-wiki', s(90)) then W.open(row) end
        tooltip('Show short BG Wiki excerpts for this action from your local index (read only; nothing is sent).')
        if W.state and W.state.open then W.draw_panel(g, t) end
    end
end

-- write the Rule Set (the ON pattern and the edits) as a plain text gambit file: exports/gambits/<Mate>_<JOB>_<Set>.gambit.txt
-- the saved file of this mate's shown set: exports/gambits/<Mate>_<JOB>_<Set>.gambit.txt (path, set name) or nil
function M.saved_path(ctx, mate)
    local dir = exports_dir()
    if not dir then return nil end
    local setName = ctx.P.custom and 'Custom' or tostring(M.Rv.tier_name(ctx.P.tier))
    local name = tostring(mate.name or 'mate'):gsub('[^%w]', '')
    return dir .. 'gambits/', string.format('%s_%s_%s.gambit.txt', name, tostring(mate.job):upper(), setName), setName
end

function M.read_file(path)
    local f = io.open(path, 'rb')
    if not f then return nil end
    local text = f:read('*a')
    f:close()
    return text
end

-- what the file on disk says (revision, time, ON pattern), read back from the file itself. Cached per path for 5 s, dropped on Save,
-- so reopening the window shows the file as it is now.
function M.saved_info(ctx, mate)
    local dir, file = M.saved_path(ctx, mate)
    if not dir then return nil end
    local path = dir .. file
    S.savedInfo = S.savedInfo or {}
    local c = S.savedInfo[path]
    if c and now() - c.at < 5 then return c.info, path end
    local ok, info = pcall(function() return M.Rv.read_saved and M.Rv.read_saved(M.read_file(path)) end)
    info = ok and info or nil
    S.savedInfo[path] = { info = info, at = now() }
    return info, path
end

-- the targets the engine takes any spell or ability on (gown_rows.lua R.ANY_TARGET); every other pair is the job's reach table
-- (gr_engine_rows.lua). tests/ui/test_mate_picker_matches_lists.py builds the picker's pairs through gown_rules and keeps this equal
M.ANY_TARGET = { self = true, ally_tank = true, ally_healer = true, ally_caster = true, ally_any = true, ally_lowest_hp = true, ally_ko = true,
    ally_melee = true, party_area = true, foe = true, foe_party_target = true, foe_pull_target = true, foe_extra_aggro = true,
    foe_extra_unclaimed = true }

function M.mate_target_reason(job, target, action)
    local kind = action and action.type
    if not job or not target or not kind or (action.args or {}).anchor ~= nil then return nil end
    if kind:match('^ws_%a') then
        local own = (kind:match('^ws_use_') or kind:match('^ws_open_') or kind == 'ws_close_chain') and 'foe' or 'self'
        if target == own then return nil end      -- the engine takes the plain foe only
        return 'This action cannot be used on ' .. tostring(M.Rv.target_label(target)) .. ': choose another target or action.'
    end
    local set = M.Rv.reach(job, kind)
    if not set or set[target] then return nil end
    local named = (kind == 'cast_spell' and (action.args or {}).spell ~= nil) or kind == 'use_ability'      -- a list of spells has its own targets only
    if named and M.ANY_TARGET[target] and not (kind == 'use_ability' and target == 'ally_ko') then return nil end
    return 'This action cannot be used on ' .. tostring(M.Rv.target_label(target)) .. ': choose another target or action.'
end

-- a condition of the job's own gambits (`like(row=...)`) that only makes sense with its own action, and what is not ready yet
function M.mate_like_reason(job, target, when, action)
    local Rv = M.Rv
    local id, tier
    if type(when) == 'table' then
        if when.cond == 'like' then id, tier = when.args.row, when.args.tier end
    elseif type(when) == 'string' then
        local body = when:match('like%(([^%)]*)%)')
        if body then id, tier = body:match('row=([%w_]+)'), body:match('tier=(%a+)') end
    end
    if action and action.like and Rv.soon(job, action.like) then return Rv.soon_word() .. ': that gambit is switched off for now.' end
    if not id then return nil end
    if Rv.soon(job, id) then return Rv.soon_word() .. ': that gambit is switched off for now.' end
    local d = Rv.def_tier(job, id, tier)
    local own = d.action or {}
    if not action then return nil end
    if d.target == 'never_use' and action.type ~= own.type then return 'Never Use goes with ' .. tostring(d.actionName) .. ' only.' end
    if (own.type == 'song' or own.type == 'song_one') and not (action.type == own.type and (action.args or {}).song == (own.args or {}).song) then
        return 'This condition is part of its song gambit: choose ' .. tostring(d.actionName) .. '.'
    end
    return nil
end

-- Small mate-only guard for retained editor pairs, not a vocabulary or readiness verdict.
-- GAMBITS_MATRIX.md 4.2: these actions take the canonical foe only, not the distinct foe_party_target rule.
-- 4.3 C1/C2: the editor's target-relative HP/effect choices do not fit a camp spot or a KO'd ally.
function M.mate_pair_reason(target, when, action, job)
    local song = M.Rv.song_pair_reason(target, action)
    if song then return song end
    if job then
        local why = M.mate_like_reason(job, target, when, action) or M.mate_plain_reason(target, when, action) or M.mate_target_reason(job, target, action)
        if why then return why end
    end
    return M.mate_plain_reason(target, when, action)
end

function M.mate_plain_reason(target, when, action)
    local kind = action and action.type
    -- a Magic Burst also takes the party's target (the engine's burst action allows it, and the shipped Black Mage line uses it)
    if kind == 'burst' and target == M.Menu.PAIR_FOE_PARTY_TARGET then return nil end
    if target and target ~= 'foe' and type(kind) == 'string' and
        (kind == 'weapon_skill' or kind == 'ranged_attack' or kind == 'burst' or kind == 'ws_close_chain' or
         kind:match('^ws_open_for_.+$') or kind:match('^ws_use_.+$'))
    then
        if target == M.Menu.PAIR_FOE_PARTY_TARGET then return 'Choose Foe for this action, not Foe: party target.' end
        return 'This action needs the target Foe.'
    end
    if target ~= 'camp_spot' and target ~= 'ally_ko' then return nil end

    local function reason(id, args)
        if not M.Menu.PAIR_TARGET_RELATIVE_CONDS[id] then return nil end
        if args and args.who ~= nil and args.who ~= 'target' then return nil end
        if target == 'camp_spot' then return 'A camp spot has no HP or effects.' end
        return 'Choose Ally: knocked out without an HP or effect condition.'
    end

    if type(when) == 'table' then return reason(when.cond, when.args) end
    if type(when) == 'string' then
        for part in when:gmatch('[^;]+') do
            local id, args = M.Rv.parse_id((part:gsub('^%s*!', ''):gsub('!%s*$', '')))
            local why = reason(id, args)
            if why then return why end
        end
    end
    return nil
end

-- With Apply live on (and her rows known to the engine) the changes go out first as rule commands; the file is written at once and again
-- with the engine's edit revision once every command was answered (M.eng_save_tick). Apply live off: the file only.
-- The engine has not answered for her yet (no status, or her row list not read): the file is saved, her status is asked for at once and
-- M.eng_save_tick saves again when the answer is in (resumed = that second call: it never asks again).
function M.eng_save(ctx, mate, resumed)
    if ctx.st and (tonumber(ctx.st.nlist) or 0) > 0 then
        say('Turn the running named list OFF before changing a preset.', 'warn')
        return false
    end
    for _, row in ipairs(ctx.rows) do
        local e = ctx.edits[row.id]
        if not row.plumbing and e and (e.target or e.when or e.action) then
            local why = M.mate_pair_reason(e.target or row.target, e.when or (row.rule and row.rule.when), e.action or row.action, ctx.job)
            if why then say('Not saved: ' .. why, false) return false end
        end
    end
    for _, a in ipairs(ctx.edits._added or {}) do
        local why = M.mate_pair_reason(a.target, a.when, a.action, ctx.job)
        if why then say('Not saved: ' .. why, false) return false end
    end
    local t = os.time()
    S.engSave = S.engSave or {}
    local st = ctx.st or {}
    -- (live test: Save on a BRD Custom row picked to view while she ran Full sent a rule set line into her RUNNING Full
    -- list, then showed an Error chip and not applied) the list shown is not the one she runs (another level, or a Custom the engine is not running): the file
    -- is saved and nothing goes to the engine; Activate runs it. A Custom she runs (an applied save, the engine at its revision), a Custom
    -- made by switching a line of her running list (not picked from the list rows: Save sends that line, test_edit_no_activate_ui) and
    -- her running level save as before.
    local sv0 = S.engSave[ctx.slot]
    local runsCustom = sv0 ~= nil and not sv0.pending and sv0.applied == true and sv0.rev ~= nil and st.erev ~= nil and st.erev == sv0.rev
    local other = M.applyLive and ctx.owned and st.known == true and st.unknown ~= true and st.stale ~= true and ctx.P ~= nil
        and (ctx.running == 'beginner' or ctx.running == 'intermediate' or ctx.running == 'advanced')
        and (ctx.P.tier ~= ctx.running or (ctx.P.custom and ctx.P.handCustom == true and not runsCustom))
    local lines = {}
    if M.applyLive and st.known and not other then lines = M.eng_diff_lines(ctx, mate) end
    local blind = M.applyLive and st.known and not other and ctx._engBlind == true   -- her row list is not read: nothing sent, not applied
    if blind then st = { erev = st.erev } end
    local expectedOrder
    if ctx.edits._order and not next(ctx.edits._del or {}) then
        local cur, want, vis = M.eng_move_order(st.rows), {}, {}
        local inCur = {}
        for _, id in ipairs(cur) do inCur[id] = true end
        for _, id in ipairs(ctx.edits._order) do if inCur[id] then vis[#vis + 1] = id end end
        local isVis = {}
        for _, id in ipairs(vis) do isVis[id] = true end
        local k = 0
        for i, id in ipairs(cur) do
            if isVis[id] then k = k + 1 want[i] = vis[k] else want[i] = id end
        end
        expectedOrder = want
    end
    local expect = 0
    for _, l in ipairs(lines) do if l:find('^!gown rules? ') then expect = expect + 1 end end
    local live = M.applyLive and st.known and #lines > 0 and M.gown.rule_lines ~= nil
    local sv = { at = t, rev = st.erev or 0, applied = false, pending = live, expect = expect, acks0 = st.rule_acks or 0, fails0 = st.rule_fails or 0,
                 sentAt = now(), timeout = 8 + #lines * 1.5, fileOnly = not M.applyLive, other = other or nil,
                 slot = ctx.slot, list = ctx.P and (ctx.P.custom and 'custom' or ctx.P.tier) or nil,
                 job = mate and tostring(mate.job):upper() or nil, statusSeq = st.status_seq or 0, mateId = st.id, expectedOrder = expectedOrder }
    if M.applyLive and st.known and #lines == 0 and not other then
        -- nothing differs from what the engine runs: the save is what she runs now
        sv.applied, sv.rev = true, st.erev or 0
    end
    if blind or (live == false and not sv.applied and not sv.fileOnly and not other and st.known and #lines > 0) then sv.unconfirmed = true end   -- nothing was sent: the engine never confirmed it
    local path, err = M.eng_write_file(ctx, mate, { revision = sv.rev, saved = t, applied = sv.applied })
    if not path then
        if M.report then pcall(M.report, 'save', err) end
        say('Not saved: the Gambits folder could not be written. Check that the game folder is not read-only, then press Save again.', false)
        ctx.edits._writeFailed = true
        return false
    end
    ctx.edits._writeFailed = nil
    local prev = S.engSave[ctx.slot]
    if not (other and prev and prev.applied == true) then S.engSave[ctx.slot] = sv end   -- the applied save of what she runs stays hers
    ctx.edits._dirty, ctx.edits._saved = false, path
    sv.path = path
    if other then
        say(string.format('Saved. %s is running %s. Press Activate to run %s.', tostring(mate.name), tostring(M.run_info(mate, ctx).label),
            tostring(ctx.presetName)), 'warn')
    elseif live then
        local n = M.gown.rule_lines(lines, ctx.slot, { name = mate and mate.name, notes = ctx._saveNotes })
        M.built_commit(ctx.slot)
        say(string.format('Saved %s. Sending %d change(s) to the engine...', path, n), 'warn')
    elseif not M.applyLive then
        say('Saved to file only (Apply live is off): ' .. path, 'warn')
    elseif not st.known then
        -- (0.1.5 retest) the mate window has no Refresh button to press: ask for her status here, apply when it answers
        local asked = not resumed and M.gown.refresh ~= nil and M.gown.refresh(ctx.slot) ~= false
        if asked and S.engSave[ctx.slot] == sv then
            sv.pending, sv.awaitStatus, sv.timeout, sv.preset = true, true, M.STATUS_WAIT, ctx.presetName
            sv.statusSeq = ctx.st and ctx.st.status_seq or 0   -- only a status after this one is her answer
            say('Saved. Asking the engine for ' .. tostring(mate.name) .. '\'s status; the changes apply when it answers.', 'warn')
        else
            sv.unconfirmed = true
            say('Saved, not applied: the engine did not answer for ' .. tostring(mate.name) .. '. Press Save again in a moment.', 'warn')
        end
    else
        say('Saved revision ' .. tostring(sv.rev) .. ': ' .. path .. ' (nothing to change in the engine).', true)
    end
    return true
end

-- Up / Down / Add rule / Remove: one rule command at once (structural changes need the engine's row ids), then her status
function M.eng_rule_now(ctx, op, row, words)
    local B = M.gown.bridge and M.gown.bridge()
    if not (M.applyLive and B and B.cmd.rule and M.gown.rule_lines) then
        say('Apply live is off: turn it on to add, remove or move gambits (the engine keeps them).', false)
        return false
    end
    local line = B.cmd.rule(op, ctx.slot, row.id, words or {})
    if not line then say('That change cannot be sent (' .. tostring(row.id) .. ').', false) return false end
    M.gown.rule_lines({ line }, ctx.slot)
    S.engSending = S.engSending or {}
    S.engSending[ctx.slot] = now()
    say(string.format('%s: %s sent to the engine.', row.actionName or row.id, op), 'warn')
    return true
end

-- the saved line under State: 'Saved revision N, HH:MM' read back from the file, plus whether the engine runs it
function M.saved_line(ctx, mate)
    -- a save of this session says it itself (M.eng_save_text: the engine's confirmed revision); this line is the file on disk
    if S.engSave and S.engSave[ctx.slot] then return end
    local info = M.saved_info(ctx, mate)
    local t = M.theme
    if not info then
        colored(t.muted, 'Saved:')
        same(s(8))
        colored(t.secondary, 'not saved yet (' .. tostring(ctx.presetName) .. ')')
        return
    end
    local engOn
    if ctx.owned and not (ctx.st and ctx.st.idle) then   -- stopped (idle) or Squads' = the engine runs none of it
        engOn = {}
        for _, r in ipairs((ctx.st and ctx.st.rows) or {}) do engOn[r.id] = r.on == true end
    end
    local hhmm = tostring(info.saved or ''):match('(%d%d:%d%d)$') or '?'
    colored(t.muted, 'Saved:')
    same(s(8))
    colored(t.secondary, string.format('Saved revision %d, %s', info.revision or 0, hhmm))
    same(s(8))
    if M.Rv.saved_differs(info, engOn) then
        colored(t.gold, 'Saved, not applied to the engine yet')
    else
        colored(t.ok, 'Matches what the engine runs')
    end
end

-- Activate: the tier's set with `!gown load`; a Custom set = its base tier plus one `!gown row` per pill that differs
function M.eng_activate(ctx, mate)
    local current = M.gown.state(ctx.slot)
    if current and (tonumber(current.nlist) or 0) > 0 then
        say('Turn the named list OFF before starting a preset.', 'warn')
        return false
    end
    local tier = ctx.P.tier or 'intermediate'
    if M.gown.load(ctx.slot, tier) == false then
        say('Could not queue this list. Wait for the current changes to finish and try again.', 'warn')
        return false
    end
    S.engSending = S.engSending or {}
    S.engSending[ctx.slot] = now()
    local sent, outside = 0, 0
    local B = M.gown.bridge and M.gown.bridge()
    local adds, switches, expected, seen = {}, 0, {}, {}
    S.customSwitch = S.customSwitch or {}
    S.customSwitch[ctx.slot] = nil
    for _, r in ipairs(ctx.st and ctx.st.rows or {}) do seen[r.id] = r.on == true end
    local prev = 'first'
    for _, row in ipairs(ctx.rows) do
        if not row.plumbing then
            local inTier = ctx.tierSet[row.id] == true
            local rule = row.rule
            local taken = rule and rule.custom and rule.src == row.id
            if ctx.P.custom then
                if inTier then expected[row.id] = row.on == true end
                if inTier and (row.on ~= true or seen[row.id] == false or ctx.running ~= tier) then
                    -- The direct transport holds only three lines. Send all switches through
                    -- the same ordered overflow queue and status read-back as a rule Save.
                    if B and B.cmd.row and M.gown.rule_lines then
                        local cmd = B.cmd.row(ctx.slot, row.id, row.on == true)
                        if cmd then adds[#adds + 1] = cmd switches = switches + 1 sent = sent + 1 end
                    elseif M.gown.row(ctx.slot, row.id, row.on == true) then sent = sent + 1 end
                elseif row.on == true and not inTier and not row.custom then
                    -- (live rule edits) a gambit of another tier taken into her set
                    if taken then outside = outside + 0
                    elseif M.applyLive and B and B.cmd.rule then adds[#adds + 1] = B.cmd.rule('add', ctx.slot, row.id, { { 'after', prev } })
                    else outside = outside + 1 end
                end
            elseif taken and not inTier and M.applyLive and B and B.cmd.rule then
                -- a plain tier set: the gambits taken in for a Custom set go again
                adds[#adds + 1] = B.cmd.rule('del', ctx.slot, row.id)
            end
            if inTier or taken then prev = row.id end
        end
    end
    if #adds > 0 and M.gown.rule_lines then M.gown.rule_lines(adds, ctx.slot) end
    -- A switch-only pattern is not a confirmed Save. Track it separately, and only
    -- display it as running after a fresh, complete echo for this exact mate.
    if ctx.P.custom and #adds == switches and outside == 0 and next(expected) and ctx.st then
        S.customSwitch[ctx.slot] = { job = mate.job, name = mate.name, tier = tier,
            id = ctx.st.id, stamp = ctx.st.status_at, rows = expected }
    end
    say(string.format('Loading mate %d at the %s level%s%s%s. Active shows when the engine confirms.', ctx.slot, tier,
        sent > 0 and string.format(' and %d row change(s)', sent) or '',
        #adds > switches and string.format(', %d gambit(s) taken in or out of her set', #adds - switches) or '',
        outside > 0 and string.format('; %d ON gambit(s) outside %s stay off (Apply live is off)', outside, M.Rv.tier_label(tier)) or ''), 'warn')
end

local function sending(ctx)
    local at = S.engSending and S.engSending[ctx.slot]
    if not at then return false end
    if (ctx.st and ctx.st.status_at and ctx.st.status_at >= at) or now() - at > 10 then
        S.engSending[ctx.slot] = nil
        return false
    end
    return true
end

local function eng_controls(ctx, mate)
    local t, g = M.theme, imgui()
    local text, col = eng_state_text(ctx.st, sending(ctx))
    colored(t.muted, 'State:')
    same(s(8))
    colored(col, text)
    pcall(M.eng_save_tick, ctx, mate)
    local svText, svCol = M.eng_save_text(ctx)
    if svText then
        same(s(12))
        colored(svCol or t.secondary, svText)
    end
    colored(t.muted, 'Showing:')
    same(s(8))
    colored(t.secondary, string.format('all %d %s gambits; ON = %s%s', #ctx.u.ids, tostring(mate.job), ctx.presetName,
        ctx.liveView and ' (what she runs now)' or ''))
    pcall(M.saved_line, ctx, mate)
    with_colors({ { 'ImGuiCol_Button', t.goGold }, { 'ImGuiCol_Text', t.goText } }, function()
        if button('Activate##gr-er-activate', s(100)) then M.eng_activate(ctx, mate) end
    end)
    tooltip('Hand ' .. tostring(mate.name) .. ' to Gambits with the ' .. ctx.presetName .. ' Gambit List.')
    same(s(6))
    if button('Stop##gr-er-stop', s(70)) then
        M.gown.stop(ctx.slot)
        S.engSending = S.engSending or {}
        S.engSending[ctx.slot] = now()
    end
    tooltip('Gambits lets go of ' .. tostring(mate.name) .. ': she follows you and does nothing else until you turn a Squad Action on.')
    if g.Dummy then g.Dummy({ 1, s(4) }) end
end

function M.preset_picker(id, cur, onPick)
    label_text('Gambit List')
    same()
    width(math.max(s(150), math.ceil(text_w('Standard')) + s(40)))
    local pick = combo(id, cur, PRESET_CHOICES, function(v) return PRESET_NAME[v] or v end)
    if pick ~= cur then onPick(pick) end
    tooltip('Which pills are ON: a level\'s own Gambit List, or Custom (any pill you switched). Activate sends it.')
end

-- the help bar line of this panel (desc_strip shows it; FFXII's help window)
local function help_for(ctx, mate, row)
    local Rv = M.Rv
    local text
    if row then
        text = row.line .. '  ->  ' .. row.actionName
    else
        local tn = Rv.tier_name(ctx.P.tier)
        text = ctx.P.custom and ('Custom ' .. tostring(mate.job) .. ' set: the ' .. tostring(tn) .. ' set with your own ON / OFF changes.')
            or (tostring(mate.job) .. ' ' .. tostring(tn) .. ': ' .. tostring(Rv.desc(mate.job, ctx.P.tier) or 'the engine\'s own rows for this job.'))
    end
    local st = eng_state_text(ctx.st, false)
    S.engHelp = S.engHelp or {}
    S.engHelp.text, S.engHelp.who, S.engHelp.at = text, mate.name .. '  ' .. mate_line(mate) .. ', ' .. st, now()
end

-- ---------------------------------------------------------------- the mates' gambit list on the FFXII screen (gr_gambit_edit.lua)
-- The adapter the screen draws: the engine rows of the mate (ctx.rows) plus what you changed and have not saved (ctx.edits: target, when,
-- action, ON pattern; ctx.edits._added, _del, _order, _ge). Save = M.eng_save: the file and the `!gown rule ...` lines through the queue.
-- Statuses the left list offers, by the engine's own status id (xi.effect name): Sleep is SLEEP_I in the engine (there is no SLEEP),
-- and the id is what `has_status(effect=...)` carries.
M.MATE_EFFECTS = { 'PROTECT', 'SHELL', 'HASTE', 'REGEN', 'REFRESH', 'STONESKIN', 'PHALANX', 'POISON', 'PARALYSIS', 'SLOW', 'SILENCE',
    'BLINDNESS', { id = 'SLEEP_I', label = 'Sleep' }, 'PETRIFICATION' }

-- a stored edit read back from the engine ([gown-rule]) in the words it was picked with
function M.mate_rule_words(job, row)
    local Rv, rule = M.Rv, row.rule
    if not rule then return end
    local when = tostring(rule.when or 'none')
    local target = Rv.parse_id(rule.target)
    local act, aargs = Rv.parse_id(rule.action)
    if act == 'like' then
        local a, d = Rv.like_action(job, aargs)
        row.action, row.actionName = a, d.actionName
    end
    local cid, cargs = Rv.parse_id(when)
    local words
    if cid == 'like' and cargs then
        words = Rv.line_text(Rv.def_tier(job, cargs.row, cargs.tier))
    elseif row.custom then
        for _, line in ipairs(M.mate_cond_lines(job)) do
            if not line.header and not line.own and line.rule == target
               and (line.cond and Rv.cmd_id(line.cond.cond, line.cond.args) or 'none') == (when:gsub('^!', '')) and (line.cond and line.cond.neg or false) == (when:sub(1, 1) == '!') then
                words = line.text
                break
            end
        end
    end
    if words then
        row.target, row.line, row.sentence = target or row.target, words, words
    end
end

-- every gambit of the job, all tiers (the ones the list can show)
local function job_defs(job)
    local Rv, out = M.Rv, {}
    local u = Rv.union and Rv.union(job)
    for _, d in ipairs(u and u.rows or {}) do out[#out + 1] = d end
    for _, tier in ipairs({ 'Beginner', 'Intermediate', 'Advanced' }) do
        local p = Rv.preset(job, nil, tier)
        for _, d in ipairs(p and p.rows or {}) do out[#out + 1] = d end
    end
    return out
end

-- the job's own condition halves, worded as the list words them: its own picker group. Each is sent as `like(row=<id>)`
function M.mate_gambit_lines(job)
    local Rv, out, seen, count = M.Rv, {}, {}, {}
    local byText = {}
    for _, d in ipairs(job_defs(job)) do
        local text = Rv.line_text(d)
        local key = text .. '|' .. tostring(d.condSig)
        if d.condSig and not seen[key] then
            seen[key] = true
            count[text] = (count[text] or 0) + 1
            local tier = Rv.like_tier(job, d.id, d)
            out[#out + 1] = { text = text, group = job .. ' gambits', own = true, rule = d.target == 'never_use' and 'self' or d.target,
                              cond = { cond = 'like', args = { row = d.id, tier = tier } }, of = d.actionName,
                              cat = d.cat, cats = {}, order = #out + 1,
                              help = 'The condition of the ' .. tostring(d.actionName) .. ' gambit.' }
            byText[text] = byText[text] or out[#out]
        end
        if d.condSig and d.cat and byText[text] then byText[text].cats[d.cat] = true end
    end
    for _, line in ipairs(out) do
        if count[line.text] > 1 then line.note = line.of end     -- the same words on several gambits: say whose
    end
    return out
end

function M.mate_cond_lines(job)
    job = tostring(job or ''):upper()
    M._mateLines = M._mateLines or {}
    if M._mateLines[job] then return M._mateLines[job] end
    local Rv = M.Rv
    local V = M.gambit_edit.MATE_VOCAB[job]   -- what each job's engine pack can run (gr_gambit_edit.lua)
    local okT, okC
    if V then
        okT, okC = { self = true }, {}
        for _, id in ipairs(V.targets) do okT[id] = true end
        for _, id in ipairs(V.conds) do okC[id] = true end
    end
    local targets = {}
    local function group_of(rule)
        if rule == 'self' then return 'Self' end
        if rule:sub(1, 3) == 'foe' then return 'Foe' end
        if rule == 'party_area' then return 'Party' end
        if rule == 'camp_spot' then return 'Camp' end
        return 'Ally'
    end
    local order = { Self = 1, Ally = 2, Foe = 3, Party = 4, Camp = 5 }
    for _, rule in ipairs(Rv.TARGETS) do
      if not okT or okT[rule] then
        local lbl = Rv.target_label(rule)
        targets[#targets + 1] = { rule = rule, label = lbl:gsub('^(Ally) (%l)', '%1: %2'):gsub('^Foe (%l)', 'Foe: %1'), short = lbl, phrase = lbl:lower(),
                                  group = group_of(rule), noHp = (rule == 'camp_spot' or rule == 'party_area') }
      end
    end
    table.sort(targets, function(a, b) return (order[a.group] or 9) < (order[b.group] or 9) end)
    -- (no 'Foe: targeting me' / 'Foe: casting': foe_on_self and foe_casting are in the closed vocabulary but no job pack implements them)
    local extra = {}
    if not okT or okT.ally_ko then
        extra[#extra + 1] = { group = 'Ally', text = 'Ally: knocked out', rule = 'ally_ko', help = 'Target any ally that is knocked out.' }
    end
    local pe = M.player and M.player.edit and M.player.edit()
    if pe and pe.defined_lines then
        for _, l in ipairs(pe.defined_lines(okT, 'mate')) do
            local family = l.cond and tostring(l.cond.cond):match('^foe_is_') and l.text:match('^Foe: is (.+)$')
            if family then
                -- a mate's "Foe: is Undead" aims at the foe (Banish, Holy); "Self: foe is Undead" is for what she uses on herself (Holy Circle)
                if not okT or okT.foe then
                    extra[#extra + 1] = { group = 'Foe', text = l.text, rule = 'foe', cond = l.cond, help = 'Target the foe when it is of the ' .. family .. ' family.' }
                end
                extra[#extra + 1] = { group = 'Self', text = 'Self: foe is ' .. family, rule = 'self', cond = l.cond, help = l.help }
            else
                extra[#extra + 1] = l
            end
        end
    end
    local own, ownText = M.mate_gambit_lines(job), {}
    for _, line in ipairs(own) do extra[#extra + 1] = line ownText[line.text] = true end
    local lines = M.gambit_edit.cond_lines({ targets = targets, effects = M.MATE_EFFECTS, conds = okC, mates = true, extra = extra })
    -- one line per wording: a plain line the job's own gambits already word the same is left out (the own line runs the same condition)
    local kept = {}
    for _, l in ipairs(lines) do
        if l.header or l.own or not ownText[l.text] then kept[#kept + 1] = l end
    end
    M._mateLines[job] = kept
    return kept
end

local function when_cmd(c)
    if not c then return 'none' end
    local text = M.Rv.cmd_id(c.cond, c.args)
    return (c.neg and '!' or '') .. text
end

-- the actions a mate is offered: the job's own gambits first-class (each carries `like(row=<id>)`, so it runs as the shipped line does), with
-- every one of them under the words the list shows, then everything else her job can do
function M.mate_choices(mate)
    local Rv = M.Rv
    local job = tostring(mate.job or ''):upper()
    local byName, ordered = {}, {}
    for _, d in ipairs(job_defs(job)) do
        local had = d.actionName and byName[d.actionName]
        if d.action and d.actionName and not Rv.soon(job, d.id) and (not had or (tonumber(d.minLevel) or 1) < (tonumber(had.minLevel) or 1)) then
            if not had then ordered[#ordered + 1] = d.actionName end
            byName[d.actionName] = d
        end
    end
    local out, have = {}, {}
    local function liked(label, d, from)
        local c = {}
        for k, v in pairs(from or {}) do c[k] = v end
        c.key, c.label, c.action = label, label, (Rv.like_action(job, { row = d.id, tier = Rv.like_tier(job, d.id, d) }))
        c.action.over.tier = Rv.like_tier(job, d.id, d)
        c.level, c.sub = c.level or d.minLevel, c.sub or d.sub
        return c
    end
    for _, c in ipairs(choices_for(mate)) do
        -- an action the job's engine does not have at all is refused by the server: not offered
        local kind = c.action and c.action.type
        if kind and not kind:match('^ws_%a') and Rv.reach(job, 'hold') and not Rv.reach(job, kind) then c = { label = false } end
        local d = byName[c.label]
        have[c.label] = true
        if c.label then out[#out + 1] = (d and not c.weapon and c.action and d.action.type == c.action.type) and liked(c.label, d, c) or c end
    end
    local lvl = tonumber(mate.level) or 99
    local function mine(d) return (tonumber(d.minLevel) or 1) <= lvl and Rv.usable(d.action, mate, d.sub) end
    for _, name in ipairs(ordered) do
        local d = byName[name]
        if not have[name] and mine(d) then out[#out + 1] = liked(name, d) have[name] = true end
        -- a weapon skill gambit shows your pick of weapon skill: offered under those words too
        local text = M.wspick and M.wspick.is_ws_row(d) and M.wspick.action_text(mate.slot) or nil
        if text and not have[text] and mine(d) then out[#out + 1] = liked(text, d) have[text] = true end
    end
    return out
end

function M.mate_act_lines(mate)
    local out, last = {}, nil
    local group_of = { use_ability = 'Abilities', cast_spell = 'Magic', cast_family = 'Magic', weapon_skill = 'Weapon skills', sing_song = 'Songs', use_item = 'Use',
                       stand = 'Movement', follow = 'Movement', engage = 'Movement', move_to = 'Movement', stand_at = 'Movement', pull_ranged = 'Movement',
                       face = 'Movement' }
    local list = M.mate_choices(mate)
    local sorted, named = {}, {}
    for _, c in ipairs(list) do
        if c.weapon then named[#named + 1] = c else sorted[#sorted + 1] = c end
    end
    local function group(c) return c.weapon and ('Weapon skills: ' .. c.weapon) or group_of[c.action and c.action.type or ''] or 'Other' end
    -- by kind: spells, abilities, songs, weapon skills, then items, movement, the rest; alphabetical inside each
    local KIND_RANK = { Magic = 1, Abilities = 2, Songs = 3, ['Weapon skills'] = 4, Use = 5, Movement = 6, Other = 7 }
    local function rank(c) return KIND_RANK[group(c)] or 8 end
    table.sort(sorted, function(a, b)
        local ra, rb = rank(a), rank(b)
        if ra ~= rb then return ra < rb end
        local ga, gb = group(a), group(b)
        if ga ~= gb then return ga < gb end
        return a.label < b.label
    end)
    -- the named weapon skills keep their own order (weapon type, then skill level) right after the 'Weapon skills' block
    local at = #sorted
    for i, c in ipairs(sorted) do
        if rank(c) > KIND_RANK['Weapon skills'] then at = i - 1 break end
    end
    for i, c in ipairs(named) do table.insert(sorted, at + i, c) end
    for _, c in ipairs(sorted) do
        local grp = group(c)
        if grp ~= last then
            local extra = ((grp == 'Movement' or grp == 'Songs') and M.extended_buff_range()) and ('   (' .. M.EXTENDED_NOTICE .. ')') or ''
            out[#out + 1] = { header = true, text = grp .. extra } last = grp
        end
        local why = c.need and (' (' .. c.need .. '; she uses it only with that weapon in hand)') or (c.level and c.level > 1) and (' (level ' .. c.level .. ')') or ''
        out[#out + 1] = { text = c.label, entry = c, help = string.format('%s%s.', c.label, why) }
    end
    return out
end

-- 'Move first: behind the foe' for a gambit's pos (the words live in gr_gambit_edit.lua)
local function move_text(pos)
    local GE = M.gambit_edit
    return GE and GE.move_short and GE.move_short(pos) or nil
end
local function move_full(pos)
    local GE = M.gambit_edit
    return GE and GE.move_text and GE.move_text(pos) or nil
end

-- the items the screen draws (the engine rows in the order you set, your pending new gambits at the end)
function M.mate_items(ctx, list, mate)
    local ed = ctx.edits
    local ge, del, ord = ed._ge or {}, ed._del or {}, ed._order
    local rows = {}
    for _, it in ipairs(list) do if not del[it.row.id] then rows[#rows + 1] = it.row end end
    if ord then
        local rank = {}
        for i, id in ipairs(ord) do rank[id] = i end
        for i, r in ipairs(rows) do r._n = i end
        table.sort(rows, function(a, b)
            local ra, rb = rank[a.id] or (100000 + a._n), rank[b.id] or (100000 + b._n)
            return ra < rb
        end)
    end
    local out = {}
    for n, row in ipairs(rows) do
        local e = ed[row.id]
        local cond = (e and e.condText) or row.line
        local act = (not row.custom and M.wspick and M.wspick.is_ws_row(row) and M.wspick.action_text(ctx.slot)) or row.actionName  -- only the stock line shows the slot pick
        local help = (row.def and row.def.help) or (cond .. '  ->  ' .. tostring(act))
        local hasWords = e ~= nil and (e.target or e.when or e.condText or e.action or e.actionName) ~= nil
        local place
        do
            -- (placement) a stand line: its args as they stand now (the shipped action, your edits folded in); the anchor shown is the row's own target when the line names none
            local action = row.action
            if e and e.literals and #e.literals > 0 and action then action = M.Rv.with_literals(action, e.literals) end
            -- the cover row (angle 'cover') has no anchor, side or yalms: its keys (Tank, Cover, Clear) are its place, so no placement strip
            if M.Rv.is_stand(action) and (action.args or {}).angle ~= 'cover' then
                local args = {}
                for k, v in pairs(action.args or {}) do args[k] = v end
                local rule = (e and e.target) or row.target
                args.anchor = args.anchor or M.Rv.PLACE.RULE_ANCHOR[rule] or 'foe'
                place = { args = args, rule = rule }
            end
        end
        local soonWord = row.soon and M.Rv.soon_word() or nil        -- Coming soon: greyed, OFF, cannot be switched on
        if soonWord then help = soonWord .. ': this gambit is switched off for now and cannot be turned on.  ' .. help end
        local mpos = row.pos
        if e and e.pos ~= nil then mpos = e.pos or nil end           -- an edit of the spot wins (false = none)
        out[n] = { pos = mpos, moveText = move_text(mpos), moveFull = move_full(mpos), movement = row.movement == true, place = place, canRestore = (row.custom ~= true) and (hasWords or row.rule ~= nil), id = row.id, on = (row.shared and M.shared_shown(ctx.slot, row.id, row.on == true) or (not row.shared and row.on == true)) and not soonWord, soon = soonWord, grey = soonWord ~= nil or nil, cond = cond, act = act, foe = tostring((e and e.target) or row.target or ''):sub(1, 3) == 'foe',
                   tier = row.tier, dirty = ge[row.id] == true, mine = row.custom == true, canClear = row.custom == true and ctx.owned == true,
                   help = help, sentence = help, row = row, helpLeft = (not (e and (e.condText or e.action))) and row.def and row.def.helpLeft or nil,
                   helpRight = (not (e and e.action)) and row.def and row.def.helpRight or nil }
    end
    for k, a in ipairs(ed._added or {}) do
        local cond = a.condText or '-'
        local place
        if a.action and M.Rv.is_stand(a.action) then
            local args = {}
            for k2, v in pairs(a.action.args or {}) do args[k2] = v end
            args.anchor = args.anchor or M.Rv.PLACE.RULE_ANCHOR[a.target] or 'foe'
            place = { args = args, rule = a.target }
        end
        out[#out + 1] = { pos = a.pos or nil, moveText = move_text(a.pos or nil), moveFull = move_full(a.pos or nil), place = place, id = 'new_' .. k, pending = k, on = a.on ~= false, cond = cond, act = a.actionName or '-', foe = tostring(a.target or ''):sub(1, 3) == 'foe',
                          dirty = true, mine = true, canClear = true, deleteRecord = a, help = cond .. '  ->  ' .. tostring(a.actionName or '-') }
    end
    -- a new row stands where it will stand once saved: after her own gambits, before the engine's shared ones (camp, town), which
    -- the list always shows last. It was listed after them and moved up one place on Save.
    local own, shared = {}, {}
    for _, it in ipairs(out) do
        if it.row and it.row.shared then shared[#shared + 1] = it else own[#own + 1] = it end
    end
    for _, it in ipairs(shared) do own[#own + 1] = it end
    return own
end

function M.mate_adapter(mate, ctx, list)
    S.engAds = S.engAds or {}
    local ad = S.engAds[mate.slot]
    local function items() return ad.items end
    if not ad then
        ad = { id = 'mate:' .. tostring(mate.slot), slots = 3, mates = true }
        S.engAds[mate.slot] = ad
        local function mark(id)
            ad.ctx.edits._ge = ad.ctx.edits._ge or {}
            ad.ctx.edits._ge[id] = true
            ad.ctx.edits._dirty = true
            bump()
        end
        function ad.cond_lines() return M.mate_cond_lines(ad.mate and ad.mate.job) end
        function ad.act_lines() return M.mate_act_lines(ad.mate) end
        function ad.reject(reason) say(reason, false) end
        function ad.pair_reason(side, i, line, staged)
            local it = i and items()[i]
            local target, when, action
            if it and it.pending then
                local a = ad.ctx.edits._added[it.pending]
                target, when, action = a.target, a.when, a.action
            elseif it and it.row then
                local row, e = it.row, ad.ctx.edits[it.id] or {}
                target, when, action = e.target or row.target, e.when or (row.rule and row.rule.when), e.action or row.action
            elseif staged then
                local c, a = staged.cond, staged.act
                target, when, action = c and c.rule, c and c.cond, a and a.entry.action
            end
            if side == 'cond' then target, when = line.rule, line.cond
            else action = line.entry.action end
            return M.mate_pair_reason(target, when, action, ad.mate and ad.mate.job)
        end
        function ad.pick_cond(i, line)
            local it = items()[i]
            if not it then return end
            local why = ad.pair_reason('cond', i, line)
            if why then ad.reject(why) return false end
            if it.pending then
                local a = ad.ctx.edits._added[it.pending]
                a.target, a.when, a.condText = line.rule, when_cmd(line.cond), line.text
            else
                local e = edit_of(ad.ctx, it.id)
                local cond = line.cond
                -- several gambits share these words: the gambit's own condition when it is one of them
                local own = M.Rv.def_of(ad.mate.job, it.id)
                if cond and cond.cond == 'like' and cond.args.row ~= it.id and M.Rv.line_text(own) == line.text then
                    cond = { cond = 'like', args = { row = it.id, tier = M.Rv.like_tier(ad.mate.job, it.id, own) } }
                end
                e.target, e.when, e.condText = line.rule, when_cmd(cond), line.text
                mark(it.id)
            end
            ad.ctx.edits._dirty = true
            bump()
        end
        function ad.pick_act(i, line)
            local it = items()[i]
            if not it then return end
            local why = ad.pair_reason('act', i, line)
            if why then ad.reject(why) return false end
            if it.pending then
                local a = ad.ctx.edits._added[it.pending]
                a.action, a.actionName = line.entry.action, line.entry.label
            else
                local e = edit_of(ad.ctx, it.id)
                local act = line.entry.action
                local own = M.Rv.def_of(ad.mate.job, it.id)
                if act.like and act.like ~= own.id and own.actionName == line.entry.label then
                    act = M.Rv.like_action(ad.mate.job, { row = own.id, tier = M.Rv.like_tier(ad.mate.job, own.id, own) })
                end
                e.action, e.actionName = act, line.entry.label
                mark(it.id)
            end
            ad.ctx.edits._dirty = true
            bump()
        end
        -- Move first: the spot of gambit i (a table, or nil for none) and the pick of the bottom list (a table, or false for none)
        function ad.move_pos(i)
            local it = items()[i]
            return it and it.pos or nil
        end
        function ad.pick_move(i, pos)
            local it = items()[i]
            if not it then return end
            if it.pending then
                ad.ctx.edits._added[it.pending].pos = pos
            else
                edit_of(ad.ctx, it.id).pos = pos
                mark(it.id)
            end
            ad.ctx.edits._dirty = true
            bump()
        end
        function ad.add(condLine, actLine)
            local why = M.mate_pair_reason(condLine.rule, condLine.cond, actLine.entry.action, ad.mate and ad.mate.job)
            if why then ad.reject(why) return false end
            local ed = ad.ctx.edits
            ed._added = ed._added or {}
            ed._added[#ed._added + 1] = { target = condLine.rule, when = when_cmd(condLine.cond), condText = condLine.text,
                                          action = actLine.entry.action, actionName = actLine.entry.label, on = true }
            ed._dirty = true
            bump()
        end
        function ad.toggle(i)
            local it = items()[i]
            if not it then return end
            if it.pending then
                local a = ad.ctx.edits._added[it.pending]
                a.on = a.on == false
                bump()
                return
            end
            if it.soon or it.grey then
                if it.soon then say(it.soon .. ': this gambit is switched off for now and cannot be turned on.', 'warn') end
                return
            end      -- Coming soon: nothing to switch
            if it.row and it.row.shared then M.eng_shared_switch(ad.ctx, it.id, not it.on, it.act) return end
            M.freeze_pattern(ad.ctx)
            ad.ctx.P.on[it.id] = not it.on
            ad.ctx.P.custom = true
            mark(it.id)
        end
        function ad.delete_scope()
            local m, c = ad.mate, ad.ctx
            local st = M.gown.state(m.slot)
            if not (st and st.known and not st.stale and not st.unknown and st.id and st.job==m.job) then return end
            return c.edits, table.concat({st.id,m.job,c.P.tier,c.P.custom and 'custom' or 'preset'},':')
        end
        function ad.clear(i)
            local it = items()[i]
            if not (it and it.canClear and ad.delete_scope()) then return end
            local ed = ad.ctx.edits
            if it.pending then
                table.remove(ed._added, it.pending)
            elseif it.canClear then
                ed._del = ed._del or {}
                ed._del[it.id] = true
            end
            ed._dirty = true
            bump()
        end
        -- Restore: this shipped gambit is back to its shipped words. Your edit in this window goes; the engine's stored edit goes with
        -- `!gown rule reset <slot> <row>` (the per-row form of rules clear), at once while Apply live is on and she has answered.
        function ad.restore(i)
            local it = items()[i]
            if not (it and it.canRestore) then return false end
            local ed = ad.ctx.edits
            local e = ed[it.id]
            if e then e.target, e.when, e.condText, e.action, e.actionName, e.pos = nil, nil, nil, nil, nil, nil end
            local name = tostring(it.act or it.id)
            local B = M.gown.bridge and M.gown.bridge()
            local sent = false
            if it.row and it.row.rule ~= nil then
                if M.applyLive and ad.ctx.st and ad.ctx.st.known and (tonumber(ad.ctx.st.nlist) or 0) == 0
                    and B and B.cmd.rule and M.gown.rule_lines then
                    local line = B.cmd.rule('reset', ad.ctx.slot, it.id)
                    if line then
                        M.gown.rule_lines({ line }, ad.ctx.slot)
                        S.engSending = S.engSending or {}
                        S.engSending[ad.ctx.slot] = now()
                        sent = true
                    end
                end
                if sent then
                    say(string.format('%s: back to the shipped gambit (sent gambit reset).', name), 'warn')
                else
                    say(string.format('%s: back to the shipped words here. The engine keeps your edit until Apply live is on and she has answered: Restore again then.', name), 'warn')
                end
            else
                say(string.format('%s: back to the shipped gambit.', name), 'warn')
            end
            mark(it.id)
            return true
        end
        -- (placement) one dropdown of the stand line under the list changed: the whole action is rewritten with the new part (the numbers land on the 0.5
        -- grid and under the weapon or song reach), the sentence on the bar follows, the engine gets it with Save like any edit
        function ad.place_set(i, field, value)
            local it = items()[i]
            if not (it and it.place) then return false end
            local args = M.Rv.place_apply(it.place.args, field, value)
            it.place.args = args       -- two changes in one frame compose
            local act = { type = 'stand', args = args }
            local name = M.Rv.place_sentence(it.place.rule, args)
            if it.pending then
                local a = ad.ctx.edits._added[it.pending]
                a.action, a.actionName = act, name
            else
                local e = edit_of(ad.ctx, it.id)
                e.action, e.actionName, e.literals = act, name, {}
                mark(it.id)
            end
            ad.ctx.edits._dirty = true
            bump()
            return true
        end
        function ad.placement_height(it)
            return (it and it.place) and s(58) or 0
        end
        -- the strip under the list: where she stands, in dropdowns (anchor, side, yalms, next to, apart)
        function ad.placement(it, i)
            if not (it and it.place) then return end
            local g, t, Rv = imgui(), M.theme, M.Rv
            local P, a = Rv.PLACE, it.place.args
            g.Separator()
            colored(t.gold, 'Where she stands')
            same(s(12))
            colored(t.muted, 'the condition on the left says when; these say where')
            local side = Rv.place_side(a) or 'behind'
            local function pick(field, cur, values, label, w)
                width(s(w))
                local new = combo('##gr-pl-' .. field .. '-' .. tostring(it.id), cur, values, label)
                if new ~= cur then ad.place_set(i, field, new) end
                same(s(8))
            end
            colored(t.secondary, 'Next to')
            same(s(6))
            local nexts = { false }
            for _, v in ipairs(P.NEXT_TO) do nexts[#nexts + 1] = v end
            width(s(110))
            local curN = a.next_to or false
            local newN = combo('##gr-pl-next-' .. tostring(it.id), curN, nexts, function(v) return v == false and 'nobody' or tostring(v) end)
            if newN ~= curN then ad.place_set(i, 'next_to', newN ~= false and newN or nil) end
            same(s(12))
            colored(t.secondary, 'Anchor')
            same(s(6))
            pick('anchor', a.anchor or 'foe', P.ANCHORS, function(v) return P.ANCHOR_LABEL[v] or v end, 120)
            colored(t.secondary, 'Side')
            same(s(6))
            pick('side', side, P.SIDES, function(v) return P.SIDE_LABEL[v] or v end, 190)
            if side ~= 'band' and side ~= 'fighters' then
                colored(t.secondary, 'Yalms')
                same(s(6))
                local cap = Rv.place_cap(a)
                pick('yalms', a.yalms or a.depth or 3, Rv.place_yalms_choices(cap), function(v) return tostring(v) end, 80)
                if g.IsItemHovered and g.IsItemHovered() then M.set_help(string.format('0.5 to %s yalms in half steps%s.', tostring(cap), cap < P.YALMS_MAX and ' (the weapon or song reach caps it)' or '')) end
            end
            if a.next_to ~= nil or side == 'backline' then
                colored(t.secondary, 'Apart')
                same(s(6))
                pick('apart', a.apart or a.spacing or 2.5, Rv.place_apart_choices(), function(v) return tostring(v) end, 80)
            end
        end
        function ad.snapshot()
            local ed = ad.ctx.edits
            local o = {}
            for k, v in ipairs(ed._order or {}) do o[k] = v end
            local d = {}
            for k, v in pairs(ed._ge or {}) do d[k] = v end
            return { order = ed._order and o or nil, ge = d }
        end
        function ad.restore_snapshot(sn)
            ad.ctx.edits._order, ad.ctx.edits._ge = sn.order, sn.ge
            bump()
        end
        function ad.drag_scope()
            local st = ad.ctx.st
            if M.move_only(ad.mate) or not ad.ctx.owned or (st and (st.stale or st.unknown)) then return nil end
            for _, it in ipairs(items()) do if it.pending then return nil end end
            local scope, lane = ad.delete_scope()
            if not scope then return nil end
            return scope, lane .. ':' .. tostring(ad.mate.id) .. ':' .. tostring(ad.mate.job) .. ':' .. tostring(ad.ctx.presetName)
        end
        function ad.move(i, dir, dest)
            local it, other = items()[i], items()[i + dir]
            if not (it and other) or it.pending or other.pending then return nil end
            if M.move_only(ad.mate) then
                say('Press Movement again to see every gambit, then move it: the order is changed with the whole list.', 'warn')
                return nil
            end
            local ed = ad.ctx.edits
            local ids = {}
            for k, x in ipairs(items()) do if not x.pending then ids[#ids + 1] = x.id end end
            if dest then
                -- Added rows have no server ID yet. Never index a filtered list as if it were the full order.
                if #ids ~= #items() then return nil end
                table.insert(ids, dest, table.remove(ids, i))
                ed._order = ids
                for n = i, dest, dir do mark(ids[n]) end
                return dest
            end
            ids[i], ids[i + dir] = ids[i + dir], ids[i]
            ed._order = ids
            mark(it.id)
            mark(other.id)
            return i + dir
        end
        function ad.changes()
            local ed = ad.ctx.edits
            local n = 0
            for _ in pairs(ed._ge or {}) do n = n + 1 end
            for _ in pairs(ed._del or {}) do n = n + 1 end
            return n + #(ed._added or {})
        end
        function ad.save()
            local ed = ad.ctx.edits
            if not M.eng_save(ad.ctx, ad.mate) then return false end
            -- the structural changes (new, removed, moved gambits) need the engine: they stay until Apply live is on and she answers
            local structural = #(ed._added or {}) > 0 or next(ed._del or {}) ~= nil or ed._order ~= nil
            local sv = S.engSave and S.engSave[ad.ctx.slot]
            local waiting = sv ~= nil and sv.awaitStatus == true   -- M.eng_save asked for her status: they go out when it answers
            if structural and (waiting or not (M.applyLive and ad.ctx.st and ad.ctx.st.known)) then
                if not M.applyLive then
                    say('Saved to file only (Apply live is off). New, removed or moved gambits reach the engine once Apply live is on.', 'warn')
                elseif waiting then
                    sv.clearStructural = true
                    say('Saved. Asking the engine for ' .. tostring(ad.mate.name) .. '\'s status; new, removed or moved gambits are sent when it answers.', 'warn')
                else
                    say('Saved the file. New, removed or moved gambits are not sent: the engine did not answer for ' .. tostring(ad.mate.name)
                        .. '. Press Save again in a moment.', 'warn')
                end
                ed._ge = {}
                return true
            end
            ed._ge, ed._added, ed._del, ed._order = {}, {}, {}, nil
            bump()
            return true
        end
        function ad.discard()
            local ed = ad.ctx.edits
            for k in pairs(ed) do ed[k] = nil end
            ad.ctx.P.on = {}
            S.engRead = S.engRead or {}
            S.engRead[ad.ctx.ekey] = nil
            bump()
        end
        function ad.saved_text()
            if ad.ctx.edits._writeFailed then return 'Not saved. Press Save to retry.' end
            local sv = M.settle_saved(ad.ctx, ad.mate)
            if sv then
                local base = string.format('Saved rev %d, %s', sv.rev or 0, os.date('%H:%M', sv.at or os.time()))
                if sv.fileOnly then return 'Saved to file only (Apply live is off), rev ' .. base:sub(11) end
                if sv.pending and sv.awaitStatus then return base .. ', asking the engine...' end
                if sv.pending then return base .. ', sending...' end
                if sv.other then return base .. ', not the running list' end
                if not sv.applied and not sv.fileOnly then return base .. ', not applied yet' end
                return base
            end
            local info = M.saved_info(ad.ctx, ad.mate)
            if info and info.revision then
                return string.format('Saved rev %d, %s', info.revision, tostring(info.saved or ''):match('(%d%d:%d%d)$') or '?')
            end
            return nil
        end
        -- the Save chip: [Pending] while the engine has not answered every change, then [Saved] (applied, or file only by choice) or [Error] (not applied)
        function ad.save_chip()
            if ad.ctx.edits._writeFailed then return 'error' end
            local sv = M.settle_saved(ad.ctx, ad.mate)
            if not sv then return nil end
            if sv.pending then return 'pending' end
            sv.doneAt = sv.doneAt or now()
            local took = sv.applied or sv.fileOnly or sv.other
            if now() - sv.doneAt > (took and M.CHIP_SHOW.saved or M.CHIP_SHOW.error) then return nil end
            return took and 'saved' or 'error'
        end
        function ad.state_text()
            -- the engine's answer in words: which list RUNS (the right side may show another list: status_lines says so)
            local info = M.run_info(ad.mate, ad.ctx)
            return { text = info.head or 'Running: ?', color = info.color or M.theme.muted }
        end
        -- lines under the header: edited vs running, what 'not applied yet' means, the row that acted last
        function ad.status_lines()
            local out = {}
            local evr, col = M.edit_vs_run(ad.mate, ad.ctx)
            if evr then out[#out + 1] = { text = evr, color = col } end
            local sv = M.settle_saved(ad.ctx, ad.mate)
            if sv and not sv.pending and not sv.applied and not sv.fileOnly and not ad.ctx.edits._writeFailed then
                out[#out + 1] = { text = 'Not applied yet: your changes are saved in the file, but the engine is not running them. Press Activate to send them.',
                                  color = M.theme.secondary }
            elseif sv and sv.fileOnly then
                out[#out + 1] = { text = 'Saved to the file only (Apply live is off): the engine is not running these changes. Turn Apply live on, then Save again.', color = M.theme.secondary }
            end
            local last, age = M.last_fired(ad.mate)
            if last then
                local label
                for _, it in ipairs(ad.items or {}) do if it.id == last then label = (it.cond or '') .. '  ->  ' .. tostring(it.act or '') break end end
                local seen = ago_text(age)
                out[#out + 1] = { text = 'Last acted: ' .. tostring(label or last) .. (seen and (' (first reported ' .. seen .. ')') or ''), color = M.theme.ok }
            end
            return out
        end
        -- the row the engine reported as the one that acted last (the bar gets a LAST mark)
        function ad.is_last(it)
            local last = M.last_fired(ad.mate)
            return last ~= nil and it.id == last
        end
        -- (movement group) the Movement button of the toolbar: narrows the list to the movement gambits and says how many are ON
        -- the Movement button is as wide as its own label (the whole word, counts included), never a fixed size
        function ad.view_chip_width()
            local total, on = M.movement_counts(ad.ctx)
            return math.ceil(text_w(string.format('Movement %d/%d', on, total))) + s(28)
        end
        function ad.view_chip(helpfn)
            local g = imgui()
            local total, on, locked = M.movement_counts(ad.ctx)
            local label = string.format('Movement %d/%d##gr-er-move', on, total)
            local lit = M.move_only(ad.mate)
            if not M.MOVEMENT_ENABLED then
                -- greyed, not clickable
                with_colors(M.movement_colors(), function() button(label, ad.view_chip_width()) end)
                if g.IsItemHovered and g.IsItemHovered() then helpfn(M.MOVEMENT_OFF_TEXT) end
                return
            end
            with_colors(lit and { { 'ImGuiCol_Button', M.theme.tabSel } } or {}, function()
                if button(label, ad.view_chip_width()) then M.set_move_only(ad.mate, not lit) end
            end)
            if g.IsItemHovered and g.IsItemHovered() then
                helpfn(string.format('Movement gambits of %s: %d lines, %d ON%s. Press to %s.', tostring(ad.mate.name), total, on,
                    locked > 0 and string.format(', %d held back (Coming soon)', locked) or '', lit and 'see every gambit again' or 'show only them'))
            end
        end
        function ad.toolbar_extra(helpfn)
            local g = imgui()
            same(s(6))
            if button('Activate##gr-er-activate', s(90)) then M.eng_activate(ad.ctx, ad.mate) end
            if g.IsItemHovered and g.IsItemHovered() then helpfn('Hand ' .. tostring(ad.mate.name) .. ' to Gambits with the ' .. tostring(ad.ctx.presetName) .. '.') end
            same(s(6))
            if button('Stop##gr-er-stop', s(60)) then
                M.gown.stop(ad.ctx.slot)
                S.engSending = S.engSending or {}
                S.engSending[ad.ctx.slot] = now()
            end
            if g.IsItemHovered and g.IsItemHovered() then helpfn(tostring(ad.mate.name) .. ' stops: she follows you and does nothing else until you turn a Squad Action on.') end
        end
        function ad.more(helpfn)
            local g = imgui()
            local live = { M.applyLive == true }
            if g.Checkbox and g.Checkbox('Apply live##gr-er-live', live) then M.applyLive = live[1] end
            if g.IsItemHovered and g.IsItemHovered() then helpfn('On: Save also sends the changes to the engine. Off: Save only writes the file.') end
            local box = { S.showEngineRows == true }
            if g.Checkbox and g.Checkbox('Show engine rows##gr-er-plumb', box) then S.showEngineRows = box[1] ad.ctx.lists = nil end
            if g.IsItemHovered and g.IsItemHovered() then helpfn('Also list the engine\'s shared gambits (camp, town, food, rest).') end
            if button('Reset to preset##gr-er-reset', math.ceil(text_w('Reset to preset')) + s(28)) then M.eng_reset_preset(ad.mate) end
            if g.IsItemHovered and g.IsItemHovered() then helpfn('Put every row of this list back to the ON / OFF pattern its level ships with. Your own switches on its rows are dropped; Activate applies it.') end
            if button('Refresh##gr-er-refresh', s(80)) then M.gown.refresh(ad.ctx.slot) end
            if g.IsItemHovered and g.IsItemHovered() then helpfn('Ask the engine again for the gambits this mate runs now.') end
            local sel = M.gambit_edit._S.sel
            local it = items()[sel]
            if it and it.row and M.refs then pcall(M.refs.draw_action, g, M.theme, it.act, ad.mate and ad.mate.job) end
            if it and it.row and M.wiki and M.WIKI_BUTTON then
                colored(M.theme.muted, 'BG Wiki')
                same(s(8))
                if button('Look up##gr-er-wiki', s(90)) then M.wiki.open(it.row) end
                if g.IsItemHovered and g.IsItemHovered() then helpfn('Show short BG Wiki excerpts for this action from your local index (nothing is sent).') end
                if M.wiki.state and M.wiki.state.open then M.wiki.draw_panel(g, M.theme) end
            end
        end
    end
    ad.ctx, ad.mate = ctx, mate
    pcall(M.eng_save_tick, ctx, mate)
    local key = tostring(S.engVer or 0) .. ':' .. tostring(M.wspick and M.wspick.version or 0) .. ':' .. tostring(ctx.stamp) .. ':' .. tostring(#list) .. ':' .. tostring(ctx.edits._added and #ctx.edits._added or 0)
    if ad.itemsKey ~= key or ad.itemsList ~= list then
        ad.items, ad.itemsKey, ad.itemsList = M.mate_items(ctx, list, mate), key, list
    end
    -- the header names the list that RUNS (a saved Custom the engine confirmed is Custom, not the base list it grew from)
    local runInfo = M.run_info(mate, ctx)
    local st = eng_state_text(ctx.st, sending(ctx), runInfo and runInfo.label)
    ad.name = tostring(mate.name)
    ad.who = tostring(mate.name) .. '  ' .. mate_line(mate) .. ', ' .. tostring(st)
    ad.whoName = tostring(mate.name)
    return ad
end

-- (migration) the lines saved on the old Movement tab become lines of the Gambit List, once per mate: each saved line that has a placement is
-- added as a new line of your own at the end of the list (unsaved until you press Save), the same words are never added twice, and the lines the list has
-- no placement for are counted in one note. Nothing is sent and nothing is deleted from the server.
function M.migrate_movement(mate)
    local Rv = M.Rv
    if not (Rv and Rv.move_line_to_gambit and S.moves and S.movesCustom and mate and (mate.slot or 0) ~= 0) then return end
    local key = tostring(mate.slot) .. ':' .. tostring(mate.job) .. ':' .. tostring(S.movesFor)
    S.migrated = S.migrated or {}
    if S.migrated[key] then return end
    local ctx = M.eng_ctx(mate)
    if not ctx then return end
    S.migrated[key] = true
    local have = {}
    for _, row in ipairs(ctx.rows or {}) do have[tostring(row.target) .. '|' .. tostring(row.actionName)] = true end
    local ed = ctx.edits
    ed._added = ed._added or {}
    for _, a in ipairs(ed._added) do have[tostring(a.target) .. '|' .. tostring(a.actionName)] = true end
    local added, left = 0, 0
    for _, mv in ipairs(S.moves) do
        if mv.kind == 'move' then
            local line = Rv.move_line_to_gambit(mv, mate.job)
            if line == nil then
                left = left + 1
            elseif not have[line.target .. '|' .. line.actionName] then
                have[line.target .. '|' .. line.actionName] = true
                ed._added[#ed._added + 1] = { target = line.target, when = line.when, condText = line.condText, action = line.action, actionName = line.actionName, on = line.on }
                added = added + 1
            end
        end
    end
    if added > 0 then
        ed._dirty = true
        ctx.lists = nil
        say(string.format('%s: %d saved movement line(s) moved into the Gambit List (Save to keep them)%s.', tostring(mate.name), added,
            left > 0 and string.format('; %d had no placement and were left', left) or ''), 'warn')
    end
end

-- ---------------------------------------------------------------- the Movement view of a mate's list
-- Every gambit that moves a mate or holds her place (stand, follow, engage, camp, the KO walks, the Bard's and the Thief's lines) is tagged `movement`
-- (gr_rowsview.lua R.is_movement_row). The Movement button above the list narrows the list to those lines: the same lines, the same ON / OFF, the
-- same Save (the order is only changed with the full list, so Move is off in this view). Per mate, kept for the session.
-- (movement is built into the rows for now) the user-editable movement menus are drawn greyed and do nothing: the rows' own positions keep working, saved
-- movement data is left alone. One switch (M.MOVEMENT_ENABLED) and one text for every entry point: the Movement toolbar button, the player's Squad movement
-- gambits button and the per-gambit Move first picker. The reorder button (Move / Drop) only changes the order of rows and stays on.
M.MOVEMENT_ENABLED = false
M.MOVEMENT_OFF_TEXT = 'Movement: disabled (built into the rows for now)'
function M.movement_colors()
    local t = M.theme
    local dim = t.idle or t.muted
    return { { 'ImGuiCol_Button', dim }, { 'ImGuiCol_ButtonHovered', dim }, { 'ImGuiCol_ButtonActive', dim }, { 'ImGuiCol_Text', t.muted } }
end

function M.move_only(mate)
    return mate ~= nil and S.moveOnly ~= nil and S.moveOnly[mate.slot] == true
end

function M.set_move_only(mate, on)
    if not mate then return end
    S.moveOnly = S.moveOnly or {}
    S.moveOnly[mate.slot] = on == true or nil
    local c = S.engCtx and S.engCtx[mate.slot]
    if c then c.lists, c.items = nil, nil end
end

-- the PC's list has no movement (your character is never moved by a gambit): this opens the first squad mate with the Movement view on
function M.show_squad_movement()
    if not M.MOVEMENT_ENABLED then say(M.MOVEMENT_OFF_TEXT, 'warn') return false end
    local pick
    for _, m in ipairs(S.mates or {}) do
        if (m.slot or 0) ~= 0 and (pick == nil or (pick.out == false and m.out ~= false)) then pick = m end
    end
    if not pick then
        say('No squad mate yet: call your squad in Squads, then press Options and Refresh. Their movement gambits are listed here.', 'warn')
        return false
    end
    S.tab = 'gambits'
    S.engineOpen = false
    M.pick_mate(pick.slot)
    M.set_move_only(pick, true)
    return true
end

-- { total, on, locked } over the movement gambits of the list as it stands (what the Movement button says)
function M.movement_counts(ctx)
    local total, on, locked = 0, 0, 0
    for _, row in ipairs(ctx and ctx.rows or {}) do
        if row.movement and not row.plumbing then
            total = total + 1
            if row.soon then locked = locked + 1 elseif row.on then on = on + 1 end
        end
    end
    return total, on, locked
end

-- what Squads runs for her that is not a line of this list (Squads switches them): shown under the Movement view so nothing is missing
M.SQUADS_MOVEMENT = {
    { 'Follow', 'close, normal or far: how near she walks to you (Squads > Follow, the stock trust follow distance)' },
    { 'Camp', 'hold the camp spot, fight what comes, go back to camp (Squads > Camp)' },
    { 'Pull', 'the puller runs out to a foe and brings it to camp (Squads > Camp)' },
    { 'Thief positioning', 'the Thief gets behind the foe or the tank (Squads > Thief positioning)' },
    { 'Orders', 'attack, stay, stop (Squads > Orders)' },
}

function M.squads_movement_note(mate)
    local t = M.theme
    colored(t.gold, 'Also moves ' .. tostring(mate and mate.name or 'her') .. ' (run by Squads, switched in Squads)')
    for _, e in ipairs(M.SQUADS_MOVEMENT) do
        colored(t.muted, e[1] .. ': ' .. e[2])
    end
end

-- Named drafts are inert snapshots. They never borrow the live Mate editor's mutable state.
function M.named_gui_pick(current,scope,id)
    S.namedView=id and {slot=current.slot,key=scope,id=id} or nil
    S.namedAsk,S.namedTool=nil,nil
end

function M.named_shelf(mate, st)
    local key = MateShelf and MateShelf.identity(st, mate.job)
    if not key then return end
    S.namedShelves = S.namedShelves or {}
    if not S.namedShelves[key] then
        local root = exports_dir()
        if not root then return end
        local dir = root .. 'mate-lists/'
        pcall(function() ashita.fs.create_directory(dir) end)
        S.namedShelves[key] = MateShelf.open(M.Rv, dir, key, mate.job)
    end
    return S.namedShelves[key], key
end

function M.named_text(mate, name, tier, list)
    local rows = {}
    for _, x in ipairs(list) do
        if not x.target or not x.action then return nil end
        rows[#rows+1] = { def={id=x.id,label=x.label,target=x.target,action=x.action,keys=x.keys}, on=x.on,
            from=x.from, when=x.when or 'none' }
    end
    local body = M.Rv.to_text({job=mate.job,tier=tier,name=name}, rows)
    return MateShelf.model(M.Rv,body,mate.job) and body or nil
end

function M.named_from_preset(mate,ctx)
    local list, out = {}, {}
    local tier = M.Rv.tier_name(ctx.P.tier) or 'Advanced'
    for _, row in ipairs(ctx.rows) do
        if not (row.shared or row.plumbing or row.soon) then list[#list+1]={row=row} end
    end
    for _, it in ipairs(M.mate_items(ctx,list,mate)) do
        local row, e = it.row, ctx.edits[it.id] or {}
        if it.pending then
            local a = ctx.edits._added[it.pending]
            out[#out+1]={id='named_'..it.pending,target=a.target,action=a.action,when=a.when,on=it.on}
        elseif row then
            local target = e.target or row.target
            local when = e.when or (row.rule and not row.rule.cut and row.rule.when)
            local action = e.action or row.action
            if not when then when=string.format('like(row=%s,tier=%s)',row.id,tier:lower()) end
            if not row.custom and not e.action and not row.rule then
                action=M.Rv.like_action(mate.job,{row=row.id,tier=tier:lower()})
            end
            if row.rule and row.rule.cut and not e.when then return nil end
            out[#out+1]={id=row.id,target=target,action=M.Rv.with_literals(action,e.literals),
                keys=e.keys,label=row.label,from=row.src,when=when,on=it.on}
        end
    end
    return out,tier
end

function M.named_adapter(mate,st,shelf,key,id)
    local item=shelf.items[id]
    if not item or not item.model then return end
    S.namedAds = S.namedAds or {}
    local ad = S.namedAds[key .. ':' .. id]
    if not ad then
        local tier = item.model.meta.tier
        local savedItem, draft, dirty, serial
        local function reload()
            savedItem = shelf.items[id]
            draft = M.Rv.parse_text(savedItem.text).rows
            for _, r in ipairs(draft) do
                if r.when then r.when=r.when:gsub(' and not ', ';!'):gsub('^not ', '!'):gsub(' and ', ';') end
                if r.action.type=='like' then r.action=M.Rv.like_action(mate.job,r.action.args) end
            end
            dirty, serial = false, #draft + 1
        end
        reload()
        ad={id='named-mate:'..key..':'..id,slots=3,mates=true}
        S.namedAds[key .. ':' .. id]=ad
        function ad.rows() return draft end
        function ad.changes() return dirty and 1 or 0 end
        function ad.cond_lines() return M.mate_cond_lines(mate.job) end
        function ad.act_lines() return M.mate_act_lines(ad.mate) end
        function ad.reject(why) say(why,false) end
        function ad.pair_reason(side,i,line,staged)
            local it=draft[i or 0]
            local c,a=staged and staged.cond,staged and staged.act
            local target,when,act
            if it then target,when,act=it.target,it.when,it.action
            else target,when,act=c and c.rule,c and c.cond,a and a.entry.action end
            if side=='cond' then target,when=line.rule,line.cond else act=line.entry.action end
            return M.mate_pair_reason(target,when,act,mate.job)
        end
        function ad.pick_cond(i,ln)
            local why=ad.pair_reason('cond',i,ln)
            if why then ad.reject(why) return false end
            local r=draft[i]
            if not r then return false end
            r.target,r.when,r.condText=ln.rule,when_cmd(ln.cond),ln.text
            dirty=true
            return true
        end
        function ad.pick_act(i,ln)
            local why=ad.pair_reason('act',i,ln)
            if why then ad.reject(why) return false end
            local r=draft[i]
            if not r then return false end
            r.action,r.actionName=ln.entry.action,ln.entry.label
            dirty=true
            return true
        end
        function ad.add(c,a)
            local why=M.mate_pair_reason(c.rule,c.cond,a.entry.action,mate.job)
            if why or #draft>=100 then ad.reject(why or 'This list has reached 100 gambits.') return false end
            local used={} for _, r in ipairs(draft) do used[r.id]=true end
            while used['named_'..serial] do serial=serial+1 end
            local rid='named_'..serial
            serial=serial+1
            draft[#draft+1]={id=rid,target=c.rule,when=when_cmd(c.cond),condText=c.text,action=a.entry.action,actionName=a.entry.label,on=true}
            dirty=true
            return rid
        end
        function ad.toggle(i)
            local r=draft[i]
            if not r then return end
            if M.Rv.soon(mate.job,r.from or (r.action.like or r.id)) then return end
            r.on=r.on==false
            dirty=true
        end
        function ad.delete_scope()
            local fresh = M.gown.state(ad.mate.slot)
            if MateShelf.identity(fresh,mate.job)==key and shelf.items[id]==savedItem then
                -- A running named list can be inspected. Only the exact OFF view can delete.
                return savedItem, ad.id .. ':' .. fresh.nseq .. ':' .. fresh.nlist, tonumber(fresh.nlist)~=id
            end
        end
        function ad.clear(i)
            local _,_,writable=ad.delete_scope()
            if draft[i] and writable then table.remove(draft,i) dirty=true end
        end
        function ad.drag_scope()
            local scope,lane,writable=ad.delete_scope()
            if writable then return scope,lane end
        end
        function ad.move(i,dir,dest)
            if not ad.drag_scope() or not (draft[i] and draft[i+dir]) then return end
            if dest then
                if not draft[dest] then return end
                table.insert(draft,dest,table.remove(draft,i))
                dirty=true
                return dest
            end
            draft[i],draft[i+dir]=draft[i+dir],draft[i]
            dirty=true
            return i+dir
        end
        function ad.save()
            local fresh=M.gown.state(ad.mate.slot)
            if MateShelf.identity(fresh,mate.job)~=key or tonumber(fresh.nlist)==id then
                say('Turn this list OFF and confirm the Mate is still present before saving.', 'warn')
                return false
            end
            if shelf.items[id]~=savedItem then say('List changed. Reopen before saving.', 'warn') return false end
            local body=M.named_text(mate,savedItem.model.meta.name,tier,draft)
            if not body or not shelf.save(id,body) then say('Could not save this list.', 'warn') return false end
            reload()
            return true
        end
        function ad.discard() if shelf.items[id].model then reload() end end
        function ad.saved_item() return savedItem end
        function ad.saved_text() return dirty and nil or 'Saved locally. List switch applies it.' end
        function ad.state_text()
            local info=M.run_info(ad.mate)
            return {text=info.head or 'Running: ?',color=info.color or M.theme.muted}
        end
        function ad.status_lines()
            local _,_,writable=ad.delete_scope()
            local tip=writable and '. Saving does not switch lists.' or '. Turn this list OFF to save or delete a row.'
            return {{text='Editing: ' .. savedItem.model.meta.name .. tip,color=M.theme.gold}}
        end
    end
    ad.mate=mate
    ad.who,ad.whoName=tostring(mate.name),tostring(mate.name)
    ad.items={}
    local _,_,writable=ad.delete_scope()
    for i,r in ipairs(ad.rows()) do
        local held=M.Rv.soon(mate.job,r.from or r.action.like or r.id)
        ad.items[i]={id=r.id,on=r.on and not held,soon=held and M.Rv.soon_word() or nil,canClear=writable==true,mine=true,
            cond=r.condText or (r.target..': '..tostring(r.when or 'Always')),act=r.actionName or M.Rv.action_name(r.action),
            foe=r.target:sub(1,3)=='foe'}
    end
    return ad
end

-- the Gambits tab (filter nil) or Speech ('speech')
function M.eng_rows_panel(mate, height, filter)
    local ctx = M.eng_ctx(mate)
    if not ctx then return false end
    if filter == nil and S.namedView and S.namedView.slot == mate.slot then
        local shelf,key=M.named_shelf(mate,ctx.st)
        if key~=S.namedView.key then
            note('Waiting for this Mate\'s list identity. No gambits changed.')
            return true
        end
        local ad=shelf and M.named_adapter(mate,ctx.st,shelf,key,S.namedView.id)
        if ad and M.gambit_edit then
            M.gambit_edit.draw(ad,height or s(300))
            return true
        end
    end
    local g = imgui()
    local _, D = M.density()
    if filter == nil and not M.gambit_edit then eng_controls(ctx, mate) end
    if filter == nil and M.wspick then pcall(M.wspick.draw, mate) end      -- the weapon skill pick list (Auto + what she can use now)
    local list = ctx.lists and ctx.lists[filter or 'all']
    if not list then
        list = {}
        for i, row in ipairs(ctx.rows) do
            local want = (filter == nil and (S.showEngineRows or not row.plumbing) and (not M.move_only(mate) or row.movement == true)) or (filter == 'speech' and false)
            if want then list[#list + 1] = { i = i, row = row } end
        end
        ctx.lists = ctx.lists or {}
        ctx.lists[filter or 'all'] = list
    end
    if #list == 0 then
        if filter == 'speech' then
            note('No speech gambits: the ' .. tostring(mate.job) .. ' Gambit Lists have no speech lines yet.')
        elseif mate.job == 'PUP' then
            -- a Puppetmaster mate has no list: the server has no job file for her and the automaton needs the squad mate engine patch (feature pup_automaton)
            note('The PUP Gambit List is Coming soon: the Puppetmaster automaton is not ready yet.')
        elseif M.move_only(mate) then
            note('No movement gambits for ' .. tostring(mate.job) .. '. Press Movement above to see every gambit again.')
        else
            note('The ' .. tostring(mate.job) .. ' Gambit List has no gambits yet.')
        end
        return true
    end
    if filter == nil and M.gambit_edit then
        local ok, ad = pcall(M.mate_adapter, mate, ctx, list)
        if ok and ad then
            local moveView = M.move_only(mate)
            M.gambit_edit.draw(ad, (height or s(300)) - (moveView and s(96) or 0))
            if moveView then pcall(M.squads_movement_note, mate) end
            return true
        end
        if not ok and M.report then pcall(M.report, 'mate gambit list', ad) end
    end
    local dl = M.nav_delta()
    if dl ~= 0 then S.engTouched = true end
    S.engSel = M.nav_clamp(S.engSel or 1, #list, dl)
    local lh = g.GetTextLineHeight and g.GetTextLineHeight() or s(16)
    local rowH = math.max(s(D.pill), lh + s(8)) + s(D.gap)
    local editorH = s(240)
    local listH = math.max(rowH * 3, math.min(#list * rowH + s(8), (height or s(300)) - editorH))
    local items = items_of(ctx, list)
    local hov = M.draw_pills(items, listH, { id = filter or 'eng', sel = S.engSel, scrollTo = S.engScroll,
        tipOn = (ctx.liveView and 'Click: switch this gambit ON or OFF (the engine confirms).') or 'Click: ON or OFF in this set (Custom; Activate applies it).',
        onSelect = function(n) S.engSel, S.engTouched = n, true end,
        onToggle = function(n) toggle(ctx, items[n].row) end })
    S.engScroll = false
    local sel = list[S.engSel] and list[S.engSel].row
    pcall(help_for, ctx, mate, (hov and list[hov] and list[hov].row) or (S.engTouched and sel) or nil)
    if filter == nil then
        pcall(M.tier_legend)
        if sel and button('On / off##gr-er-toggle', s(90)) then toggle(ctx, sel) end
        same(s(6))
        M.preset_picker('##gr-er-preset', ctx.P.custom and 'custom' or ctx.P.tier, function(p) M.eng_pick_preset(mate, p) end)
        same(s(6))
        if button(((ctx.edits._dirty and 'Save *') or 'Save') .. '##gr-er-save', s(80)) then M.eng_save(ctx, mate) end
        tooltip(M.applyLive and 'Send your changes to the engine (live at her next tick) and write this Gambit List to exports/gambits/ (plain text).'
            or 'Write this Gambit List with your changes to exports/gambits/ (plain text). Apply live is off: nothing is sent.')
        same(s(6))
        local live = { M.applyLive == true }
        if g.Checkbox and g.Checkbox('Apply live##gr-er-live', live) then M.applyLive = live[1] end
        tooltip('On: Save sends the changes as !gown rule commands and the engine confirms the revision. Off: Save writes the file only. (/gambit rulecmds on|off)')
        -- the gambit rows themselves: move, copy, remove (one rule command each, at once)
        if sel and ctx.owned then
            if button('Up##gr-er-up', s(46)) then M.eng_rule_now(ctx, 'move', sel, { 'up' }) end
            tooltip('Move this gambit up one place (the engine keeps the order).')
            same(s(4))
            if button('Down##gr-er-down', s(56)) then M.eng_rule_now(ctx, 'move', sel, { 'down' }) end
            tooltip('Move this gambit down one place.')
            same(s(6))
        end
        if sel and ctx.st and ctx.st.known then
            if button('Add gambit##gr-er-add', s(98)) then M.eng_rule_now(ctx, 'add', { id = sel.src or sel.id, actionName = sel.actionName }, { { 'after', sel.id } }) end
            tooltip('Add a copy of this gambit right under it: a row of your own you can change and remove.')
            if sel.custom then
                same(s(6))
                if button('Remove##gr-er-del', s(76)) then M.eng_rule_now(ctx, 'del', sel) end
                tooltip('Remove this gambit of your own. A shipped gambit cannot be removed: switch it OFF.')
            end
            same(s(6))
        end
        if button('Refresh##gr-er-refresh', s(80)) then M.gown.refresh(ctx.slot) end
        if M.gsq_on() then
            same(s(6))
            if button('Squad Gambit Lists##gr-er-legacy', s(150)) then S.legacyRules = true end
            tooltip('The older Squad Gambit List editor (!gsq).')
        end
        local box = { S.showEngineRows == true }
        same(s(12))
        if g.Checkbox and g.Checkbox('Show engine rows##gr-er-plumb', box) then S.showEngineRows = box[1] ctx.lists = nil end
        tooltip('Also list the engine\'s shared rows (camp, town, food, rest).')
        same(s(12))
        pcall(M.density_picker, '##gr-er-density')
        if ctx.edits._saved then note('Last saved: ' .. ctx.edits._saved) end
    end
    if sel then
        g.Separator()
        local ok, err = pcall(selected_editor, ctx, sel, mate, false)
        if not ok then
            if M.report then pcall(M.report, 'gambit editor', err) end
            note('This gambit cannot be edited here. Press Copy at the bottom of the window to copy the details.')
        end
    end
    return true
end

-- the left list of a mate: the four sets (instant, local data), the G on the one she runs
-- the level list of a mate: '<Mate>: <JOB> Starter / Standard / Full' (the glossary; Custom is her own ON / OFF pattern)
function M.mate_level_label(mate, choice)
    return string.format('%s: %s %s', tostring(mate.name or '?'), tostring(mate.job or '?'), PRESET_NAME[choice] or tostring(choice))
end

-- Both actors share the same overview. Each supplies its own confirmed run state and edit target.
function M.list_overview(job, running, color, editing)
    heading(tostring(job) .. ' Gambit Lists')
    wrapped(color or M.theme.secondary, running or 'Running: checking...')
    wrapped(M.theme.gold, 'Editing: ' .. tostring(editing or '?'))
end

function M.list_columns()
    local g = imgui()
    colored(M.theme.gold, 'ON/OFF')
    g.SameLine(0, math.max(s(4), s(M.LIST_SW_W + 6) - text_w('ON/OFF')))
    colored(M.theme.gold, 'Gambit List')
    if g.Separator then g.Separator() end
end

function M.eng_sets_list(mate, listH)
    local ctx = M.eng_ctx(mate)
    if not ctx then return false end
    local info = M.run_info(mate, ctx)
    local line, col = info.head, info.color
    if sending(ctx) or M.is_stopping(ctx.slot) then line, col = eng_state_text(ctx.st, sending(ctx)) end
    local shelf,key=M.named_shelf(mate,ctx.st)
    local view=S.namedView
    local picked=shelf and view and view.key==key and shelf.items[view.id]
    if picked and not picked.model then picked=nil end
    M.list_overview(mate.job, line, col, picked and picked.model.meta.name or ctx.presetName)
    local function guarded(fn)
        local ge = M.gambit_edit
        local function apply()
            local current = M.mate()
            if S.playerOpen or not current or current.slot ~= mate.slot or current.job ~= mate.job then return end
            local fresh = M.eng_ctx(current)
            if fresh then fn(fresh, current) end
        end
        if not (ge and ge.guard and ge.guard(apply)) then apply() end
    end
    local function with_scope(fn)
        guarded(function(fresh,current)
            local stock,scope=M.named_shelf(current,fresh.st)
            if stock and scope==key then fn(fresh,current,stock,fresh.st) end
        end)
    end
    local function raw_view(fresh,current,liveShelf)
        local select_=S.namedView
        if select_ and select_.key==key then
            local choice=liveShelf.items[select_.id]
            if not choice or not choice.model then return end
            return choice.text,choice.model.meta.tier
        end
        local rows,tier=M.named_from_preset(current,fresh)
        if rows then return M.named_text(current,'My '..current.job..' list',tier,rows),tier end
    end
    local function import_dir()
        local root=exports_dir()
        if not root then return end
        local dir=root..'mate-exports/'
        pcall(function() ashita.fs.create_directory(dir) end)
        return dir
    end
    local function show_tools()
        local function tool(label, id, first)
            local w = text_w(label) + s(24)
            if not first then same_if_fits(w) end
            return button(label .. '##' .. id, w)
        end
        local st=ctx.st
        local pending=S.namedPending
        if pending and pending.key==key and tonumber(st.nseq)>pending.seq then
            -- Only an exact receipt for this deletion is permission to tombstone.
            S.namedPending=nil
            if tonumber(st.nseq)==pending.seq+1 and tonumber(st.ndel)==pending.id and tonumber(st.nlist)==pending.running then
                if shelf.delete(pending.id,pending.gen) then
                    if picked and picked.id==pending.id then M.named_gui_pick(mate,key,nil) end
                    say('Deleted the named list. The running list did not change.',true)
                else say('Delete was confirmed, but the local tombstone could not be written.', 'warn') end
            else say('Delete not confirmed. The list was kept.', 'warn') end
        elseif pending and now()-pending.at>30 then S.namedPending=nil end
        if tool('New List','gr-mate-new',true) then
            S.namedAsk=nil
            S.namedTool={key=key,mode='new',name='My '..mate.job..' list'}
        end
        if tool('Copy This List','gr-mate-copy') then
            S.namedAsk=nil
            S.namedTool={key=key,mode='copy',name=(picked and picked.model.meta.name:sub(1,50) or mate.job)..' Copy'}
        end
        if tool('Export List','gr-mate-export') then
            with_scope(function(fresh,current,liveShelf)
                local body,dir=raw_view(fresh,current,liveShelf),import_dir()
                local path=dir and (dir..key..'_'..os.time()..'.gambit.txt')
                if body and path and MateShelf.write(path,body) then say('Exported to '..path,true)
                else say('Could not export this list. No file was replaced.', 'warn') end
            end)
        end
        if tool('Import List','gr-mate-import') then
            S.namedAsk=nil
            S.namedTool={key=key,mode='import'}
        end
        if picked then
            if tool('Delete List','gr-mate-delete') then
                local ad=M.named_adapter(mate,st,shelf,key,picked.id)
                if tonumber(st.nlist)==picked.id or not ad or ad.changes()>0 or S.namedPending then
                    say('Turn this list OFF and finish editing before deleting.', 'warn')
                else
                    S.namedTool=nil
                    S.namedAsk={key=key,id=picked.id,gen=picked.gen,seq=tonumber(st.nseq),rev=tonumber(st.rev),running=tonumber(st.nlist)}
                end
            end
        end
        local ask=S.namedAsk
        if ask and ask.key==key and picked and ask.id==picked.id then
            wrapped(M.theme.gold,'Delete '..picked.model.meta.name..'?')
            if button('Cancel##gr-mate-delete-cancel',s(86)) then S.namedAsk=nil end
            same_if_fits(s(145))
            if button('Confirm Delete##gr-mate-delete-confirm',s(136)) then
                S.namedAsk=nil
                local ad=M.named_adapter(mate,st,shelf,key,picked.id)
                if not S.namedPending and tonumber(st.nseq)==ask.seq and tonumber(st.rev)==ask.rev and tonumber(st.nlist)==ask.running
                   and tonumber(st.nlist)~=ask.id and ad and ad.changes()==0 and picked.gen==ask.gen
                   and M.gown.named_action(mate,st,'delete',ask.id) then
                    ask.at=now()
                    S.namedPending=ask
                    say('Waiting for the engine to confirm deletion.', 'warn')
                else say('The list or Mate state changed. Nothing deleted.', 'warn') end
            end
        end
        local ntool=S.namedTool
        if not ntool or ntool.key~=key then return end
        if ntool.mode=='import' then
            local dir=import_dir()
            local ok,files=pcall(function() return ashita.fs.get_directory(dir,'.*') end)
            local empty=true
            if ok then
                for _,f in ipairs(files or {}) do
                    if type(f)=='string' and f:match('^[%w_%-]+%.gambit%.txt$') then
                        empty=false
                        if button(f..'##gr-mate-import-file',s(230)) then
                            with_scope(function(fresh,current,liveShelf)
                                local body=MateShelf.read(dir..f)
                                local id=body and liveShelf.save(nil,body)
                                if id then M.named_gui_pick(current,key,id)
                                else say('Import refused. Check the file format and Mate job.', 'warn') end
                            end)
                        end
                    end
                end
            end
            if empty then wrapped(M.theme.secondary,'No list files in exports/mate-exports/.') end
        else
            local buf={ntool.name}
            local g=imgui()
            if g.InputText then g.InputText('##gr-mate-name',buf,61) end
            ntool.name=buf[1]
            if button('Make##gr-mate-make',s(84)) then
                with_scope(function(fresh,current,liveShelf)
                    local name=ntool.name
                    if type(name)~='string' or #name>60 or not name:match('%S') or name:find('[%c#]') then
                        say('Enter a valid list name.', 'warn')
                        return
                    end
                    local body,tier
                    if ntool.mode=='copy' then
                        body=raw_view(fresh,current,liveShelf)
                        if body then body=body:gsub('\nname: [^\r\n]*',function() return '\nname: '..name end,1) end
                    else
                        tier=M.Rv.tier_name(fresh.P.tier) or 'Advanced'
                        body=M.named_text(current,name,tier,{})
                    end
                    local id=body and liveShelf.save(nil,body)
                    if id then M.named_gui_pick(current,key,id)
                    else say('Could not create the list. Nothing was overwritten.', 'warn') end
                end)
            end
        end
        same_if_fits(s(96))
        if button('Cancel##gr-mate-tool-cancel',s(84)) then S.namedTool=nil end
    end
    if shelf and M.gown.named_action then show_tools() end
    M.list_columns()
    child('##gr-eng-sets', { 0, math.max(s(60), (listH or s(150)) - s(82)) }, function()
        local rowW, rowH = math.max(s(120), available()), s(26)
        for _, choice in ipairs(PRESET_CHOICES) do
            local selected = not picked and ((ctx.P.custom and choice == 'custom') or (not ctx.P.custom and ctx.P.tier == choice))
            -- ON = the list the ENGINE has loaded for her (not the list you are editing)
            local isRun = info.key == choice
            local on = isRun and info.lit
            if M.list_lead(on, 'eng-' .. choice, rowH, on and 'Stop this list for this mate.' or 'Activate this list for this mate.') then
                guarded(function(fresh, current)
                    if on then
                        local state = M.run_info(current, fresh)
                        if state.key == choice and state.lit then
                            if S.customSwitch then S.customSwitch[current.slot] = nil end
                            M.stop_mate(current.slot)
                        end
                        return
                    end
                    M.clear_stopping(current.slot)
                    if S.stopOne then S.stopOne[current.slot] = nil end
                    if choice == 'custom' then
                        -- Custom overlays a tier. Resolve the pattern first; never send the old tier's rows.
                        if not fresh.P.custom then M.eng_pick_preset(current, 'custom') end
                        fresh = M.eng_ctx(current)
                        if fresh and fresh.P.custom then M.eng_activate(fresh, current) end
                    else
                        -- A tier can run without replacing the editor's hand-picked pattern.
                        local u = M.Rv.union(current.job)
                        local target = u.sets[M.Rv.tier_name(choice)]
                        if target then
                            S.lastTier = choice
                            M.eng_activate({ slot = current.slot, P = { tier = choice }, tierSet = target, rows = fresh.rows }, current)
                        end
                    end
                end)
            end
            local p = screen_pos()
            local rx, ry = p[1] or p.x, p[2] or p.y
            local rowWs = rowW - s(M.LIST_SW_W) - s(6)
            if option_row(M.mate_level_label(mate, choice), selected, rowWs, rowH, 'eng-' .. choice, nil, true) then
                guarded(function(_, current)
                    M.named_gui_pick(current,key,nil)
                    M.eng_pick_preset(current, choice)
                end)
            end
            local st = 'off'
            if isRun then st = M.g_state and M.g_state(mate) or 'loaded' end
            local bs = math.min(rowH + s(10), M.g_size and M.g_size(s(24)) or s(28))
            if on and M.g_draw then pcall(M.g_draw, rx + rowWs - bs - s(6), ry + (rowH - bs) / 2, bs, st) end
            if isRun then   -- the running list is bright: a green wash over the row (gold while loaded but not running)
                pcall(function()
                    local draw = imgui().GetWindowDrawList()
                    local c = info.lit and M.theme.ok or M.theme.gold
                    draw:AddRectFilled({ rx, ry }, { rx + rowWs, ry + rowH }, u32({ c[1], c[2], c[3], 0.20 }), 4)
                end)
            end
            tooltip(choice == 'custom' and ('Your own ON / OFF pattern on top of ' .. tostring(PRESET_NAME[ctx.P.tier] or 'a list') .. '. Its switch sends the base list plus your changes. ON requires engine confirmation.')
                or tostring(M.Rv.desc(mate.job, choice) or ''))
        end
        if shelf and M.gown.named_action then
            local ids={}
            for id,item in pairs(shelf.items) do if item.model then ids[#ids+1]=id end end
            table.sort(ids)
            for _,id in ipairs(ids) do
                local item=shelf.items[id]
                local owns=tonumber(ctx.st.nlist)==id
                local seq,rev=tonumber(ctx.st.nseq),tonumber(ctx.st.rev)
                if M.list_lead(owns,'eng-named-'..id,rowH,owns and 'Stop this named list.' or 'Activate this saved named list.') then
                    local editing = picked and picked.id == id and M.named_adapter(mate,ctx.st,shelf,key,id)
                    local wasDirty = editing and editing.changes() > 0
                    with_scope(function(_,current,liveShelf,state)
                        local liveItem = liveShelf.items[id]
                        local sameItem = liveItem and (liveItem==item or (wasDirty and editing.saved_item()==liveItem and editing.changes()==0 and liveItem.gen==item.gen+1))
                        local same_ = sameItem and tonumber(state.nseq)==seq and tonumber(state.rev)==rev
                        local ad=M.named_adapter(current,state,liveShelf,key,id)
                        if same_ and ad and ad.changes()==0 then
                            local op=tonumber(state.nlist)==id and 'off' or 'on'
                            if not M.gown.named_action(current,state,op,id,liveItem.text,liveItem.model.meta.tier) then
                                say('Engine state changed or is unavailable. Nothing switched.','warn')
                            end
                        else say('Save your edits and confirm the current list before switching.', 'warn') end
                    end)
                end
                local p=screen_pos()
                local rowWs=rowW-s(M.LIST_SW_W)-s(6)
                if option_row(item.model.meta.name,picked and picked.id==id,rowWs,rowH,'eng-named-'..id,nil,true) then
                    with_scope(function(_,current) M.named_gui_pick(current,key,id) end)
                end
                if owns and info.lit and M.g_draw then
                    local bs=math.min(rowH+s(10),M.g_size and M.g_size(s(24)) or s(28))
                    local rx,ry=p[1] or p.x,p[2] or p.y
                    pcall(M.g_draw,rx+rowWs-bs-s(6),ry+(rowH-bs)/2,bs,'active')
                end
            end
        end
    end)
    return true
end
end

-- ---------------------------------------------------------------- the panels under the selected mate (tabs)
-- Gambits (the editor above, unchanged), Movement (the movement lines of the Rule Set), Speech (call-outs and the two toggles), Status
-- (Rule Set, G, and for you the automation switch) and, for you only, Gear. A panel that is not live yet is there and says so in one
-- chip; it never sends anything the engine owner has not verified.
local tabbed_panel   -- (the panels live in a block of their own: a Lua function holds at most 200 locals)
do
-- ("We have movement in its own window when it needs to be with gambits.") there is no Movement tab: every movement line is a line of the
-- Gambit List, with the dropdowns under the list that say where she stands
-- no Speech tab: mate chat belongs to Squads. The Classic, Squad and Crimson themes still drew it, empty but for
-- 'The Squad Speaker did not load' (UI QA 12-11)
local TABS = { { 'gambits', 'Gambits' }, { 'gear', 'Gear Gambits' }, { 'status', 'Status' } }   -- Status on the far side of Gear Gambits
local TAB_TIPS = {
    gambits = 'The gambits she follows, in the order she checks them.',
    status = 'What the engine reports for her right now.',
    gear = 'Her gear sets: what she wears for each situation.',
}

local function panel_head(title, chip)
    heading(title)
    if chip then
        same_if_fits(s(160))
        colored(M.theme.muted, '[' .. chip .. ']')
    end
end

local function moves_owner(mate)
    local d = S.draft
    if d then return d end
    local job = tostring(mate.job or ''):upper()
    local jd = S.jobMoves
    if not jd or jd.job ~= job then
        jd = { jobOnly = true, job = job, moveId = 'move.' .. job, rules = {}, num = 0, name = job .. ' job gambits', readonly = true }
        S.jobMoves = jd
    end

    if S.movesFor ~= jd.moveId and not M.busy() then pcall(M.load_moves, jd) end
    return jd
end

local PLAYER_WORD = { off = 'Stopped', waiting = 'Ready', on = 'Active', held = 'Stopped' }
local function status_panel(mate)
    local g = imgui()
    local t = M.theme
    local you = (mate.slot or 0) == 0
    local B = M.gown and M.gown.bridge and M.gown.bridge()
    local key = you and 'player' or mate.slot
    local st = B and B.state and B.state(key)
    panel_head('Status')
    local setName = chosen_of(mate) > 0 and (set_name_of(chosen_of(mate)) or 'a custom set') or 'job Gambit List (built in)'
    local lit = st and st.lit == true
    if not you then
        -- ONE state line in plain words (it used to be three lines saying the same thing, with 'the engine confirmed it' on two of them)
        local info = M.run_info(mate)
        local text, col = M.eng_state_text(st, false, info and info.label)
        colored(col or t.secondary, 'State       ' .. M.plain_state(text))
        local acted = M.last_acted_text(mate)
        if acted then colored(t.ok, 'Last acted  ' .. acted) end
    else
        colored(t.secondary, 'Gambit List    ' .. setName)
        colored(t.secondary, 'Gambits     ' .. (lit and 'On' or 'Off'))
    end
    -- (shared facts) job / effective sub / support job / gear equipped vs verified owned, from [gown-facts]; asked at most every 30 s
    local f = st and st.facts
    local wall = os.time()
    S.factsAsked = S.factsAsked or {}
    if B and B.cmd and B.cmd.facts and M.gown and M.gown.send and (f == nil or wall - (f.at or 0) > 30)
        and wall - (S.factsAsked[key] or 0) > 30 then
        S.factsAsked[key] = wall
        local text = B.cmd.facts(key)
        if text then M.gown.send(text) end
    end
    if f then
        -- the gear counts are your character's own (verified in your bags). For a mate they are the Squads record, not what Gear Gambits
        -- wears, so '0 equipped, 0 owned' was untrue while her gear swaps worked: no gear numbers for a mate, none when both are 0
        local gear = (you and ((f.equipped or 0) > 0 or (f.owned or 0) > 0)) and string.format(', gear %d equipped, %d owned', f.equipped or 0, f.owned or 0) or ''
        colored(t.secondary, string.format('Job         %s%s, sub %s (carries %s, support job %s)%s',
            tostring(f.job or '?'), tostring(f.level or ''), f.sub and (f.sub .. tostring(f.sub_level or '')) or 'none',
            tostring(f.sub_set or 'none'), f.sub_unlocked and 'unlocked' or 'locked', gear))
    else
        colored(t.muted, 'Job         waiting for the engine')
    end
    if not you then
        -- the named place for the row-by-row reasons a gambit did not act (the Debug button of fix015/debug-button fills M.status_why)
        colored(t.muted, 'Why she did not act')
        if M.status_why then
            local ok, err = pcall(M.status_why, mate)
            if not ok then note('The reasons cannot be shown (' .. tostring(err):sub(1, 60) .. ').') end
        else
            note('Reasons for skipped gambits show here.')
        end
        -- developer detail behind a fold
        if button((S.statusDetails and 'Hide details' or 'Details') .. '##gr-status-details', s(110)) then S.statusDetails = not S.statusDetails end
        tooltip('Revision, row count and the id of the row that acted last: for bug reports.')
        if S.statusDetails and st and st.known then
            colored(t.secondary, string.format('Engine runs %s %s, %d rows, rev %s', tostring(st.job or mate.job), tostring(M.Rv and M.Rv.tier_label(st.tier) or st.tier or '-'),
                #(st.rows or {}), tostring(st.rev or '-')))
            local last = M.last_fired(mate)
            if last then colored(t.secondary, 'Last row id  ' .. tostring(last)) end
        end
    end
    if not you then return end

    -- your character: the automation switch of this job. OFF until you turn it on; it says On only when the engine says active=1.
    g.Separator()
    local job = tostring(mate.job or ''):upper()
    local word = 'off'
    if st and st.switch == true then
        word = lit and 'on' or ((st.paused and 'held') or 'waiting')
    end

    colored(t.gold, 'Automate ' .. job)
    colored(word == 'on' and t.ok or t.muted, PLAYER_WORD[word])
    local want = word == 'off'
    if button((want and 'Turn on' or 'Turn off') .. '##gr-pc-auto', s(110)) and B and B.cmd and B.cmd.player and M.gown then
        local text = B.cmd.player(job, want)
        if text then M.gown.send(text) end
    end

    tooltip('Sends !gown player ' .. job .. ' ' .. (want and 'on' or 'off') .. '. Off until you turn it on; manual input and cutscenes only pause it.')
    note('Your addon acts for this job (spells, abilities, weapon skills); never movement or targeting.')
end

local function gear_panel(mate)
    if M.gearsets then   -- gr_gearsets.lua: the GearSwap tab (scaffolding, off by default, never equips)
        local ok, drawn = pcall(M.gearsets.draw, mate)
        if ok and drawn then return end
    end
    panel_head('Gear Gambits', M.gearsets and 'No gear data yet' or 'Gear module not loaded')
    note('Now: ' .. tostring(mate.job or '?'))
    note('Precast, Midcast and Aftercast sets are chosen here when gear is on.')
    note('Gear does not change yet.')
end

local function tab_strip(mate)
    -- her own Stop / Activate toggle (right-click: Activate, Stop, Release to Squads)
    local tail
    if (mate.slot or 0) ~= 0 and mate.out ~= false and M.card_toggle then tail = function() M.card_toggle(mate) end end
    local pick = M.kit.widgets.tab_strip(U0, M.theme, TABS, S.tab or 'gambits', TAB_TIPS, { prefix = 'gr-tab-', tail = tail, tail_w = 150 })
    if pick and pick ~= S.tab then
        local function go() S.tab = pick end
        if not (M.gambit_edit and M.gambit_edit.guard(go)) then go() end
    end
end

tabbed_panel = function(mate, rulesH)
    if S.tab == 'movement' or S.tab == 'speech' then S.tab = 'gambits' end   -- a window left on the old Movement or Speech tab opens on Gambits
    heading(S.tab == 'gear' and 'Gear Gambits' or S.tab == 'status' and 'Status' or 'Gambits')   -- the panel title follows the tab
    pcall(tab_strip, mate)
    local tab = S.tab or 'gambits'   -- a tab pressed just now shows its content in this same frame
    local h = math.max(s(120), available_h() - s(8))
    if tab == 'status' then
        status_panel(mate)
    elseif tab == 'gear' then
        gear_panel(mate)
    elseif not (S.legacyRules and M.gsq_on()) and M.eng_rows_panel and (mate.slot or 0) ~= 0 and M.Rv
        and not (S.draft and tostring(S.draft.job or ''):upper() == tostring(mate.job or ''):upper()) then
        pcall(moves_owner, mate)   -- the saved Movement-tab lines are read once so M.migrate_movement can move them into the list
        pcall(M.migrate_movement, mate)
        if not M.busy() and (not S.beh or S.beh.slot ~= mate.slot) and M.beh_load then pcall(M.beh_load, mate.slot) end
        local ok, res = pcall(M.eng_rows_panel, mate, h - s(90))
        if not ok then
            if M.report then pcall(M.report, 'engine rows', res) end
            note('The engine rows cannot be shown (' .. tostring(res):sub(1, 80) .. ').')
            editor_panel(rulesH)
        elseif not res then
            editor_panel(rulesH)
        end
    else
        if (mate.slot or 0) ~= 0 and M.Rv and M.eng_rows_panel then
            if button('Gambit rows##gr-er-back') then
                S.legacyRules = false
                if S.draft and not S.draft.dirty then S.draft = nil end
            end
            tooltip('Back to the rows the Gambits engine runs for ' .. tostring(mate.name) .. '.')
        end
        editor_panel(rulesH)
    end
end
end

-- ---------------------------------------------------------------- the FFXII Gambits screen
-- the black description strip: a gold "?" badge, the sentence for the chosen gambit, and the title under it
-- the help bar's line while your Gear tab is up and the mouse is on nothing (each control of the page says what it does)
M.GEAR_HELP_PAGE = 'Live picks what you wear for each moment. Editor builds your sets. Point at anything for help.'

-- the Gear tab of your own Player view is on screen: the help bar then explains the Gear page only, never a gambit
function M.gear_help_up(mate)
    if not (M.player and M.player.gear_tab_up) then return false end
    if not (S.playerOpen or (mate and (mate.slot or 0) == 0)) then return false end
    local ok, up = pcall(M.player.gear_tab_up)
    return ok and up == true
end

-- the Gear help text in the bar's two lines: the words that fit the first line, and the rest (nil when it all fits; cut with '...' only
-- when even two lines are too short)
function M.gear_help_lines(text)
    text = tostring(text or ''):gsub('%s+', ' ')
    local g = imgui()
    local lh = g.GetTextLineHeight and tonumber(g.GetTextLineHeight()) or s(16)
    local room = math.max(s(200), available()) - (s(8) + lh * 1.1 + s(18)) - s(10)
    if text_w(text) <= room then return text, nil end
    local first = ''
    for word in text:gmatch('%S+') do
        local try = first == '' and word or (first .. ' ' .. word)
        if text_w(try) > room then break end
        first = try
    end
    if first == '' then return fit_px(text, room), nil end
    local rest = text:sub(#first + 1):gsub('^%s+', '')
    return first, fit_px(rest, room)
end

local function desc_strip(mate)
    local t = M.theme
    if M.gear_help_up(mate) then
        -- only Gear words here: the hovered control, else how to use the page; no gambit sentence, no Gambit List name beside it
        local text = (S.hoverHelp and now() - S.hoverHelp.at < 0.25) and S.hoverHelp.text or M.GEAR_HELP_PAGE
        local who
        for _, m in ipairs(S.mates or {}) do if (m.slot or 0) == 0 then who = m.name .. '  ' .. mate_line(m) break end end
        -- an explanation too long for one line goes on in the title's place (the bar's second line), so it is read whole, never cut
        local first, rest = M.gear_help_lines(text)
        if rest then
            M.kit.strip.desc(U0, t, { text = first, title = rest, density = M.density and M.density() or 'roomy' })
        else
            M.kit.strip.desc(U0, t, { text = text, title = 'Gear Gambits', who = who, density = M.density and M.density() or 'roomy' })
        end
        return
    end
    local d = S.draft
    local r = d and S.sel and d.rules[S.sel]
    local mvr = S.mvSel and S.moves and S.moves[S.mvSel]
    local text
    local pcJob, _, pcList = PC.now()
    if S.hoverHelp and now() - S.hoverHelp.at < 0.25 then
        text = S.hoverHelp.text   -- whatever the mouse is on explains itself here
    elseif mvr then
        local c, a = M.move_parts(mvr)
        text = c .. '  ->  ' .. a
    elseif pcJob then
        local pr = S.pcSel and pcList[S.pcSel]
        local okS, sentence = false, nil
        if pr then okS, sentence = pcall(K.sentence, pr, pcJob) end
        text = (okS and sentence) and tostring(sentence) or ('Your ' .. pcJob .. ' gambits: every gambit your character runs. Click ON / OFF to switch one.')
    elseif r then
        text = M.rule_summary(r, S.cat)
    elseif S.engHelp and S.engHelp.at and now() - S.engHelp.at < 0.5 then
        text = S.engHelp.text   -- the engine rows panel: the Gambit List's description, or the hovered / selected gambit
    elseif mate then
        text = 'Choose a Gambit List for ' .. mate.name .. ', or press New.'
    else
        text = 'Gambits'
    end

    -- the strip itself is the shared kit's (xk_ui_strip.lua desc): the same black help strip every window of the product draws
    local who
    -- the heading names what the body shows: while your own character's view is open (S.playerOpen) that is you, not the mate picked before it
    local shown = mate
    if S.playerOpen then
        for _, m in ipairs(S.mates) do if (m.slot or 0) == 0 then shown = m break end end
    end
    if shown then
        -- only the selected mate's own line: a help line left by another mate (or by your character) is never put beside her name
        local mine = tostring(shown.name) .. '  '
        local eh = S.engHelp and S.engHelp.at and now() - S.engHelp.at < 0.5 and S.engHelp.who or nil
        who = (eh and tostring(eh):sub(1, #mine) == mine and eh) or (shown.name .. '  ' .. mate_line(shown))
    end

    M.kit.strip.desc(U0, t, { text = text, title = 'Gambits', who = who, density = M.density and M.density() or 'roomy' })
end

-- the hate level pill of a member card (A holds the foe's attention; 3 is about to take it, 1 is far from it). Display only.
local HATE_TINT = { A = { 0.95, 0.80, 0.30, 1 }, ['3'] = { 0.85, 0.30, 0.28, 1 }, ['2'] = { 0.85, 0.55, 0.25, 1 }, ['1'] = { 0.50, 0.55, 0.65, 1 } }
function M.hate_pill(x, y, level)
    local g = imgui()
    local draw = g.GetWindowDrawList()
    local w, h = s(16), s(14)
    draw:AddRectFilled({ x, y }, { x + w, y + h }, u32(HATE_TINT[level] or HATE_TINT['1']), s(7))
    draw:AddText({ x + (w - text_w(level)) / 2, y + (h - 16) / 2 }, u32({ 0.05, 0.05, 0.07, 1 }), level)
end

-- the squad along the top: one badge per mate (job icon), press one to choose; arrows step through them
-- the squad, counted from what the server and the engine said: mates out (summoned) and mates the engine confirms Active
function M.squad_counts()
    local out, active, loaded, total, idle = 0, 0, 0, 0, 0
    for _, m in ipairs(S.mates or {}) do
        if (m.slot or 0) ~= 0 and m.out then   -- only mates really in the party count: an owned slot with nobody in it is not 'loaded'
            total = total + 1
            out = out + 1
            local st = M.gown and M.gown.state(m.slot)
            if st and st.known and M.is_stopping(m.slot) then
                idle = idle + 1   -- Stop pressed: she counts as stopped at once, the engine confirms behind it
            elseif st and st.known then
                if st.lit then active = active + 1
                elseif st.owner == 1 and st.idle then idle = idle + 1
                elseif (st.owner == 1 or st.owner == 2) and not st.idle then loaded = loaded + 1 end
            end
        end
    end
    return out, active, loaded, total, idle
end

-- the Preset dropdown's last tier choice (default Standard); Activate Gambits Revamped sends S.lastTier alone, so with no choice the server keeps each mate's own
function M.last_tier()
    return S.lastTier or 'intermediate'
end

-- Activate Gambits Revamped: ONE click, whatever the squad's state. Ownership is spawn-only: the Squads seam marks a mate Gambits
-- owned only when she is CALLED while her owner switch is set, and a load never recalls (no !squad reapply: Squads then applied its own
-- Rule Set). So the flow is a small state machine run from M.tick, every line through the quiet queue (gr_transport.lua), no chat line:
--   1. load:   `!gown load all <tier> machine` (owner set, no recall). Wait for the [gown-ack] slot=all summary (one retry, then
--               'The engine did not answer').
--   2. recall: the summary says needs_call > 0 (mates out that were called before the load): `!squad dismiss`, then 2 s later
--               `!squad call all`. Never `!squad reapply`.
--      nobody out (out=0): `!gown load <slot> <tier> machine` for every roster slot (a load sets the owner of a mate who is not out),
--               then `!squad call all`: the seam marks each one owned as she comes out.
--   3. confirm: wait for a [gown-status] active=1 for every loaded mate (the push sends it; one retry: recall once more if a mate
--               still has needs_call=1, else one status request).
-- The squad bar shows the state: 'Activating...', then 'Active: 5 of 5' next to 'Squad: 5 out, 5 active', or what went wrong.
-- Every step also has a HARD deadline that lines waiting in the queue cannot push back: its own wait plus room for a full
-- queue to drain. A queue that is held (chat input open, the chat quiet gap, not in game) used to leave the flow on 'Activating...' for
-- good, and every later press said '(already running)'. Past the hard deadline with lines still waiting, the flow fails with one line
-- that names the stuck line and why it is held; a press of Activate Gambits Revamped past it starts over.
local ACT = { LOAD_WAIT = 8, CALL_GAP = 2, SLOT_WAIT = 8, CONFIRM_WAIT = 15, DONE_SHOW = 6, DRAIN = 10, HOLD_SHOW = 10 }
M.ACT = ACT

-- the step's own wait (seconds) behind the hard deadline of each phase
ACT.PHASE_WAIT = { load = 'LOAD_WAIT', slots = 'SLOT_WAIT', dismiss = 'CALL_GAP', confirm = 'CONFIRM_WAIT' }

-- room for the queue to drain before a step's own wait counts: DRAIN seconds, or more when the send interval is longer
function ACT.drain()
    local iv = M.gown and M.gown.interval and tonumber(M.gown.interval()) or 1.5
    return math.max(ACT.DRAIN, (iv or 1.5) * 6)
end

-- a step starts (or makes progress: a line went into the queue because the one before it was sent): its hard deadline from now
function ACT.arm(a)
    a.hardAt = now() + (ACT[ACT.PHASE_WAIT[a.phase] or 'CONFIRM_WAIT'] or 15) + ACT.drain()
end

-- the queued line that holds everything up and why, as words: "'!squad dismiss' is held in the send queue (chat input open)"
function ACT.stuck_words()
    local text, _, why = nil, nil, nil
    if M.gown and M.gown.held then text, _, why = M.gown.held() end
    if text then
        return string.format("'%s' is held in the send queue (%s)", tostring(text), tostring(why))
    end
    local n = M.gown and M.gown.pending and M.gown.pending() or 0
    return string.format('%d %s still waiting in the send queue', n, n == 1 and 'line is' or 'lines are')
end

function ACT.note(a, text, kind)
    a.text, a.kind = text, kind or 'busy' -- busy (gold), ok (green), fail (red)
    S.message, S.messageOk, S.messageWarn = text, kind ~= 'fail', kind ~= 'ok' and kind ~= 'fail'
end

-- drop the unsent lines of a run; a bulk load that never left the queue gets no answer, so it leaves the answer-order log too
function ACT.cancel_unsent(a)
    if not (M.gown and M.gown.cancel_activate) then return end
    local ok, _, bulk = pcall(M.gown.cancel_activate)
    if ok and (bulk or 0) > 0 and a and a.logEntry and M.loadLog then
        for i = #M.loadLog, 1, -1 do
            if M.loadLog[i] == a.logEntry then table.remove(M.loadLog, i) break end
        end
    end
end

function ACT.fail(a, text)
    a.phase, a.doneAt = 'failed', now()
    a.extra, a.pendingExtra = nil, nil   -- no per-mate load of a mixed Activate survives a failure
    ACT.cancel_unsent(a)   -- unsent lines of this run never drain after the failure
    ACT.note(a, text, 'fail')
    if M.gown and M.gown.flow_summary then pcall(M.gown.flow_summary, text) end   -- the flow's ONE chat line
    if api.log then pcall(api.log, 'Activate Gambits Revamped: ' .. text, true) end -- the addon log only (never the game chat)
end

-- the deadline only starts once the queue is empty: lines waiting behind the 1 s gap are not the engine being slow
-- (it never runs past the step's hard deadline, see ACT.arm)
function ACT.waiting(a, secs)
    local t = now()
    if M.gown.pending() > 0 or a.deadline == nil then a.deadline = t + secs end
    if a.hardAt and a.deadline > a.hardAt then a.deadline = a.hardAt end
    return t <= a.deadline
end

-- the roster slots (1..8) the window knows, out or not
function ACT.slots()
    local out = {}
    for _, m in ipairs(S.mates or {}) do
        if (m.slot or 0) ~= 0 and not m.pending then out[#out + 1] = m.slot end
    end
    return out
end

-- lit (owner=1 active=1), owned (owner=1) and needs_call=1 counts over the roster, from the engine's own lines
function ACT.lit()
    local lit, owned, needs = 0, 0, 0
    for _, slot in ipairs(ACT.slots()) do
        local st = M.gown.state(slot)
        if st and st.known then
            if st.lit then lit = lit + 1 end
            if st.owner == 1 then owned = owned + 1 end
            if st.needs_call then needs = needs + 1 end
        end
    end
    return lit, owned, needs
end

-- the per-slot loads, one at a time while the queue has room (gr_transport.lua holds at most 3 lines)
function ACT.feed(a)
    local fed = false
    while a.toLoad and #a.toLoad > 0 and M.gown.pending() < 2 do
        local slot = table.remove(a.toLoad, 1)
        if M.gown.load(slot, M.activate_tier_word(slot, a.tier), true) == false then table.insert(a.toLoad, 1, slot) break end   -- refused: stays pending
        fed = true
    end
    if fed then ACT.arm(a) end -- room only frees when a line was sent: progress, not lines waiting
end

-- XI Forever Gambits and Squad actions go OFF (and S.preAct is saved) once per run, and only after the engine answered load all
-- without refusing it: a refusal, a timeout, a Stop or a failed run leaves the stock controls and S.preAct untouched.
function ACT.alone_once(a)
    if a.aloneWanted and not a.aloneDone and S.act == a and a.phase ~= 'failed' then
        a.aloneDone = true
        M.activate_alone()
    end
end

function ACT.mine(a, seq)
    return seq ~= nil and a.seqFirst ~= nil and seq >= a.seqFirst and seq <= a.seqWanted
end

function ACT.send_load(a)
    a.phase, a.sentAt, a.deadline = 'load', now(), nil
    -- The engine's answer carries no attempt id, so answers are matched by order: the n-th answer (ack or refusal) to a bulk load belongs
    -- to the n-th bulk load sent. Earlier loads still unanswered (a timed out attempt) are answered first, so this attempt waits for the
    -- answer after theirs. Timestamps are when the client RECEIVED a line and are never used to pair them.
    local seq = (M.gown and M.gown.load_seq and M.gown.load_seq()) or 0
    local t0 = now()
    M.loadLog = M.loadLog or {}
    while M.loadLog[1] and t0 - M.loadLog[1].at > 40 do table.remove(M.loadLog, 1) end
    local unanswered = 0
    if M.loadLog[1] then unanswered = math.max(0, #M.loadLog - (seq - M.loadLog[1].seq)) end
    a.logEntry = { at = t0, seq = seq }
    M.loadLog[#M.loadLog + 1] = a.logEntry
    a.seqWanted = seq + unanswered + 1
    a.seqFirst = a.seqFirst or a.seqWanted   -- (a resend inside one run: the answer to either send is this run's)
    ACT.arm(a)
    -- `load all <level>` resets the saved switches of every mate it names. It carries the word only when EVERY mate needs it (or there
    -- is no roster to ask); with a mix it goes out with no word and the mates that need one get their own `load <slot> <level>` after.
    local slots, need = ACT.slots(), {}
    for _, slot in ipairs(slots) do
        if M.activate_tier_word(slot, a.tier) ~= nil then need[#need + 1] = slot end
    end
    local word = nil
    a.extra, a.pendingExtra = nil, nil
    if #slots > 0 and #need == #slots then word = a.tier elseif #need > 0 then a.pendingExtra = need end   -- no roster known: tierless, nobody unseen is reset   -- they go out only after the engine accepts load all (ACT.tick)
    if not M.gown.load_all(word) and M.gown.pending() == 0 then
        ACT.fail(a, 'Activate Gambits Revamped could not be sent (the engine queue refused it).')
    end -- (refused while the identical line still waits in the queue: that one is the request)
end

function ACT.recall(a)
    a.phase, a.deadline, a.dismissAt = 'dismiss', nil, nil
    ACT.arm(a)
    a.recalls = (a.recalls or 0) + 1
    M.gown.squad('!squad dismiss')
    ACT.note(a, 'Activating... recalling the squad so Gambits takes them')
end

function ACT.confirm(a)
    a.phase, a.deadline, a.confirmTries = 'confirm', nil, 0
    ACT.arm(a)
    S.jobWatchAt = 0
    pcall(M.load_mates) -- who is out now (the squad bar counts)
end

-- the plain words about your own character, for the Activate echo, tooltip and status line (never starts the switch)
function M.pc_note()
    local sw = M.player and M.player.switch_state and M.player.switch_state() or nil
    if sw == true then return 'Automate my character is ON (you started it).' end
    return (M.player and M.player.NOT_AUTOMATED) or 'Your own character is not automated: Automate my character is OFF (click to start).'
end

-- Activate Gambits Revamped also turns XI Forever Gambits and Squad actions OFF, so Revamped runs alone. The state they had
-- is kept for Deactivate (S.preAct, only the first press of a run keeps it). The same switches and calls as the two buttons: nothing is sent
-- to a mate here, and Squad actions is left alone (and said so) when no mate is run by Squads.
function M.activate_alone()
    local none = M.all_active()
    if not S.preAct then
        S.preAct = { theirsPaused = M.theirs_paused(), sqaOff = M.squad_actions_off(), sqaNone = none }
    end
    local parts = {}
    if not M.theirs_paused() then
        if M.toggle_theirs() then parts[#parts + 1] = 'XI Forever Gambits OFF' end
    else
        parts[#parts + 1] = 'XI Forever Gambits already OFF'
    end
    if none then
        parts[#parts + 1] = 'Squad actions: no mate is run by Squads, nothing to change'
    elseif M.gown and M.gown.squads_actions then
        if not M.squad_actions_off() then
            if M.toggle_squad_actions() then parts[#parts + 1] = 'Squad actions OFF sent' end
        else
            parts[#parts + 1] = 'Squad actions already OFF'
        end
    end
    say('Activate Gambits Revamped: ' .. table.concat(parts, '; ') .. '. ' .. M.pc_note(), 'warn')
end

-- Deactivate puts XI Forever Gambits and Squad actions back to the state they had before Activate (ON when that is unknown)
function M.restore_after_activate()
    local pre = S.preAct
    if not pre then return true end   -- no snapshot: nothing was changed by Activate, so nothing is put back (never a default ON)
    local ok = true
    local wasPaused = pre.theirsPaused == true
    if M.theirs_paused() and not wasPaused then ok = (M.toggle_theirs() ~= false) and ok end
    if pre.sqaNone ~= true and M.gown and M.gown.squads_actions then
        local wasOff = pre.sqaOff == true
        if M.squad_actions_off() and not wasOff then ok = (M.toggle_squad_actions() ~= false) and ok end
    end
    if ok then S.preAct, S.stockAt = nil, now() end   -- a refused restore keeps the snapshot for the next try
    return ok
end

function M.activate_all(tier)
    tier = tier or S.lastTier
    if not (M.gown and M.gown.load_all and M.gown.squad) then say('The Gambits engine module is not loaded.', false) return false end
    local a = S.act
    if a and a.phase ~= 'done' and a.phase ~= 'failed' and not (a.hardAt and now() > a.hardAt) then
        ACT.note(a, 'Activating... (already running)')
        return true
    end -- (a run stuck past its hard deadline starts over)
    a = { tier = tier, tries = 1, recalls = 0, startedAt = now() }
    S.act = a
    -- Activate Gambits Revamped NEVER starts 'Automate my character': your own character stays as it is until you start it
    if M.gown.flow_begin then M.gown.flow_begin(15) end   -- hide the recall's noise, one summary at the end
    ACT.note(a, 'Activating...')
    ACT.send_load(a)
    a.aloneWanted = true   -- the stock controls change only once the engine accepted load all (ACT.alone_once)
    return a.phase ~= 'failed'
end

-- once a frame (M.tick): one step of the Activate Gambits Revamped flow
function M.ACT.tick()
    pcall(M.stop_tick)
    pcall(M.call_tick)
    pcall(M.watch_last_active)
    local a = S.act
    if not a or not M.gown then return end
    -- the per-mate loads of a mixed Activate (see ACT.send_load): only while this flow is the live one and still running
    if a.phase == 'done' or a.phase == 'failed' or S.act ~= a then
        a.extra, a.pendingExtra = nil, nil
    else
        while a.extra and #a.extra > 0 and M.gown.pending() < 2 do
            local slot = table.remove(a.extra, 1)
            if M.gown.load(slot, a.tier, true) == false then table.insert(a.extra, 1, slot) break end   -- refused: stays pending
        end
    end
    local t = now()
    if a.phase ~= 'done' and a.phase ~= 'failed' and t - (S.flowKeep or -10) >= 1 and M.gown.flow_begin then
        S.flowKeep = t
        M.gown.flow_begin(15)   -- the flow is running: the noise stays hidden until 15 s after its last step
    end
    if a.phase == 'done' or a.phase == 'failed' then
        if a.phase == 'done' and t - (a.doneAt or t) > ACT.DONE_SHOW then S.act = nil end
        return
    end
    -- the hard deadline: lines still waiting past it are a held queue, not a slow engine. Fail with the stuck line and why.
    -- (with the queue empty, ACT.waiting has already cut the step's own wait at the hard deadline: the step's usual retry / failure runs)
    if a.hardAt and t > a.hardAt and M.gown.pending() > 0 then
        return ACT.fail(a, 'Not activated: ' .. ACT.stuck_words() .. '. Press Activate Gambits Revamped again.')
    end

    if a.phase == 'load' then
        local ack, err = M.gown.all_ack(), M.gown.last_error()
        if err and err.cmd == 'load' and (err.at or -1) >= a.sentAt and ACT.mine(a, err.seq) then
            local why = err.reason == 'seam_missing_or_mismatch' and 'the Squads seam is not installed, so Gambits takes nobody'
                or tostring(err.reason)
            return ACT.fail(a, 'Not activated: ' .. why .. '.')
        end
        if ack and ack.cmd == 'load' and (ack.at or -1) >= a.sentAt and ACT.mine(a, ack.seq) then   -- the answer to THIS attempt's bulk load, not a late one of an earlier attempt
            a.ack = ack
            if not ((ack.loaded or 0) == 0 and (ack.out or 0) > 0) then ACT.alone_once(a) end   -- accepted (or the no-mates-out fallback): not a refusal or a nothing-to-load answer
            a.extra, a.pendingExtra = a.pendingExtra, nil   -- the engine accepted load all: now the mates that need a level word
            if ack.out == 0 then
                if a.precalled then return ACT.fail(a, 'Nobody came out: press Call squad, then Activate Gambits Revamped.') end
                -- nobody out: set every roster slot to Gambits, then call them (the seam marks each one as she comes out)
                a.phase, a.deadline, a.slotFrom, a.precalled = 'slots', nil, t, true
                a.toLoad = ACT.slots()
                ACT.feed(a)
                return ACT.note(a, 'Activating... nobody is out: loading, then calling the squad')
            end
            if (ack.loaded or 0) == 0 then
                if (ack.failed or 0) > 0 then return ACT.fail(a, 'Not activated: the engine refused the load (/gambit echo debug shows why).') end
                return ACT.fail(a, 'Nothing to activate: no mate out has Gambits rows for her job.')
            end
            a.target = ack.loaded
            if (ack.needs_call or 0) > 0 then return ACT.recall(a) end
            ACT.note(a, 'Activating... waiting for the engine')
            return ACT.confirm(a)
        end
        if not ACT.waiting(a, ACT.LOAD_WAIT) then
            if a.tries < 2 then
                a.tries = a.tries + 1
                ACT.note(a, 'Activating... (no answer yet, asking again)')
                return ACT.send_load(a)
            end
            return ACT.fail(a, 'The engine did not answer. Nothing was recalled; press Activate Gambits Revamped again.')
        end
        return
    end

    if a.phase == 'slots' then
        ACT.feed(a)
        if a.toLoad and #a.toLoad > 0 then a.deadline = nil return end -- still feeding the loads in
        -- every slot's load ack (or the time is up), then one call
        local all = true
        for _, slot in ipairs(ACT.slots()) do
            local st = M.gown.state(slot)
            local la = st and st.last_ack
            if not (la and la.cmd == 'load' and (la.at or -1) >= a.slotFrom) then all = false end
        end
        if all or not ACT.waiting(a, ACT.SLOT_WAIT) then
            local _, owned = ACT.lit()
            if owned == 0 then return ACT.fail(a, 'The engine did not answer the loads. Press Activate Gambits Revamped again.') end
            a.target = owned
            M.gown.squad('!squad call all')
            ACT.note(a, 'Activating... calling the squad')
            return ACT.confirm(a)
        end
        return
    end

    if a.phase == 'dismiss' then
        -- the dismiss has left the queue: the call goes CALL_GAP seconds after it
        if M.gown.pending() > 0 then return end
        a.dismissAt = a.dismissAt or t
        if t - a.dismissAt >= ACT.CALL_GAP then
            M.gown.squad('!squad call all')
            ACT.note(a, 'Activating... calling the squad')
            return ACT.confirm(a)
        end
        return
    end

    if a.phase == 'confirm' then
        local lit, owned, needs = ACT.lit()
        local want = a.target or owned
        if want > 0 and lit >= want then
            a.phase, a.doneAt = 'done', t
            if M.gown and M.gown.flow_summary then
                local t_ = (a.ack and a.ack.tier ~= 'tier_by_level' and a.ack.tier) or nil   -- only the engine's own word: never a tier that was merely asked for
                local word = t_ and (M.Rv and M.Rv.tier_label and M.Rv.tier_label(t_) or t_)
                pcall(M.gown.flow_summary, string.format('%d %s active%s.', lit, lit == 1 and 'mate' or 'mates', word and (' (' .. tostring(word) .. ')') or ''))
            end
            return ACT.note(a, string.format('Active: %d of %d. ', lit, want) .. M.pc_note(), 'ok')
        end
        if not ACT.waiting(a, ACT.CONFIRM_WAIT) then
            if a.confirmTries == 0 then
                -- one retry: a mate still on Squads (needs_call=1) is recalled once more; otherwise the state is asked once
                if needs > 0 and (a.recalls or 0) < 2 then
                    ACT.recall(a)
                    a.retried = true
                    return
                end
                a.confirmTries, a.deadline = 1, nil
                ACT.arm(a)
                M.gown.refresh()
                return ACT.note(a, string.format('Activating... %d of %d active, asking the engine', lit, want))
            end
            if lit == 0 then return ACT.fail(a, 'The engine did not answer: no mate shows Active. Press Activate Gambits Revamped again.') end
            return ACT.fail(a, string.format('%d of %d active%s. Press Activate Gambits Revamped again.', lit, want,
                needs > 0 and string.format(', %d still with Squads', needs) or ''))
        end
        return
    end
end

M.act_tick = M.ACT.tick -- (M.tick runs it once a frame; it was never wired, so Activate Gambits Revamped stopped at 'Activating...')

-- once a frame (M.tick): a line held in the send queue for more than ACT.HOLD_SHOW seconds shows in the window's red error line, with the
-- reason (: a held queue sent nothing and said nothing). The line goes when the hold clears, unless something else was said since.
function M.hold_tick()
    local text, secs, why = nil, nil, nil
    if M.gown and M.gown.held then text, secs, why = M.gown.held() end
    if text and (secs or 0) > ACT.HOLD_SHOW then
        local msg = string.format("Not sent yet: '%s' is held in the send queue (%s).", tostring(text), tostring(why))
        if S.holdMsg ~= msg then
            -- (an Activate Gambits Revamped failure that already names the stuck line keeps the error line; this only says it when nothing failed yet)
            local a = S.act
            if not (a and a.phase == 'failed' and S.message == a.text) then
                S.message, S.messageOk, S.messageWarn = msg, false, false
            end
            S.holdMsg = msg
        end
    elseif S.holdMsg then
        if S.message == S.holdMsg then S.message = nil end
        S.holdMsg = nil
    end
end

-- the mate slots (1..8) the window knows: what Stop all and the per-mate toggles act on
function M.stop_slots()
    local out = {}
    for _, slot in ipairs(ACT.slots()) do out[#out + 1] = slot end
    return out
end

-- Stop all: every mate's G goes GREY at once (local 'Stopping...'), then follows the engine. The flow: send
-- `!gown stop all machine` (and your own automation off), wait for the [gown-ack] slot=all summary, then one status round; a mate that
-- the engine STILL reports active=1 gets one `!gown stop <slot>` (and, when Squads still runs her from the call, the one recall).
-- Why the bard stayed Active (live bug 2026-11-22): the window only darkened a mate on her own per-mate ack; the engine sends none for a mate
-- it skips (already idle, or Squads' own at that moment), and a missed line left the old active=1 on screen for good. Now the slot=all
-- summary darkens every lit mate (gambits_gown_bridge.lua), the status that follows is the proof, and a mate still lit is stopped again.
M.STOPF = { ACK_WAIT = 8, STATUS_WAIT = 6 }

-- every mate shows Active (the toolbar then offers Deactivate Gambits Revamped in the place of Activate Gambits Revamped)
function M.all_active()
    local out, active = M.squad_counts()
    return (out or 0) > 0 and (active or 0) >= out
end

-- Deactivate Gambits Revamped: the mates' Gambits stop exactly as Stop all does them (same flow); your own Automate my character is left alone
function M.deactivate_all()
    local ok = M.stop_all({ keepPlayer = true })
    if ok and S.preAct then S.restoreAfterStop = true end   -- the two switches go back once the engine CONFIRMED the handback (M.stop_tick)
    return ok
end

function M.stop_all(opts)
    if not (M.gown and M.gown.stop_all) then return false end
    local runBefore = S.act
    S.act = nil -- Stop all ends a running Activate Gambits Revamped
    ACT.cancel_unsent(runBefore)   -- its unsent lines never drain after the Stop
    for _, slot in ipairs(M.stop_slots()) do M.mark_stopping(slot) end
    if M.gown.flow_begin then M.gown.flow_begin(15) end
    local ok = M.gown.stop_all()
    -- Stop all also stops your own character's automation (local kill switch at once, then !gown player <JOB> off)
    -- Deactivate Gambits Revamped (keepPlayer): the player's own automation is not touched
    if not (opts and opts.keepPlayer) then
        if M.player and M.player.stop_switch then pcall(M.player.stop_switch)
        elseif M.player and M.player.press_switch then pcall(M.player.press_switch, false) end
        M.mark_stopping(0)
    end
    if ok then
        S.allSending = now()
        S.stopFlow = { at = now(), phase = 'ack', retries = 0 }
        if opts and opts.keepPlayer then
            -- (Ready is stock) what happens next, in plain words: a stopped mate is Squads' again
            say('Deactivate Gambits Revamped sent: Squads takes every mate back and runs her now, or after her next call if she was not out. Your own character is not changed.', 'warn')
        else
            say('Stop all sent: Squads takes every mate back and runs her now, or after her next call if she was not out. Your own character is stopped too.', 'warn')
        end
    elseif M.gown.flow_summary then
        M.gown.flow_summary('Stop all could not be sent (the engine queue refused it).')
    end
    return ok
end

-- the mates the engine still reports active (owner 1 active=1) after Stop all
function M.stop_lit()
    local out = {}
    for _, slot in ipairs(M.stop_slots()) do
        local st = M.gown.state(slot)
        if st and st.known and st.lit then out[#out + 1] = slot end
    end
    return out
end

function M.stop_tick()
    local t0 = now()
    for slot, o in pairs(S.stopOne or {}) do
        local st = M.gown and M.gown.state(slot)
        if st and not st.lit then
            S.stopOne[slot] = nil
        elseif t0 - o.at > M.STOPF.STATUS_WAIT and st then
            if o.retried then S.stopOne[slot] = nil M.clear_stopping(slot)   -- the engine still says Active: the G shows it
            else o.retried, o.at = true, t0 M.gown.stop(slot) end
        end
    end
    local f = S.stopFlow
    if not f or not M.gown then return end
    local t = now()
    local function finish(text, handedBack)
        S.stopFlow = nil
        if handedBack and S.restoreAfterStop then S.restoreAfterStop = nil M.restore_after_activate() end   -- confirmed: put the two switches back
        if not handedBack then S.restoreAfterStop = nil end   -- unresolved: S.preAct stays, so a retry keeps the original baseline
        if M.gown.flow_summary then M.gown.flow_summary(text) end
    end
    if f.phase == 'ack' then
        local ack = M.gown.all_ack()
        if ack and (ack.cmd == 'stop' or ack.cmd == 'hold') and (ack.at or -1) >= f.at then
            f.ack, f.phase, f.ackAt = ack, 'status', t
            return
        end
        if t - f.at > M.STOPF.ACK_WAIT then
            -- no summary: ask the engine what is true now
            f.phase, f.ackAt = 'status', t
            M.gown.refresh()
        end
        return
    end
    if f.phase == 'status' then
        -- wait for the status round behind the stop (every mate's status newer than the summary), at most STATUS_WAIT seconds
        local waiting = false
        for _, slot in ipairs(M.stop_slots()) do
            local st = M.gown.state(slot)
            if st and (st.status_at == nil or st.status_at <= f.ackAt) then waiting = true end
        end
        if waiting and t - f.ackAt < M.STOPF.STATUS_WAIT then return end
        local lit = M.stop_lit()
        if #lit == 0 then
            local n = f.ack and (f.ack.loaded or 0) or 0
            if f.ack and f.ack.ok == false then
                return finish('Stop: the engine refused part of it (/gambit echo debug shows why).')
            end
            -- no Stop answer and no fresh status (an empty or unknown roster counts for nothing): the handback is UNRESOLVED, the snapshot stays
            local fresh = false
            for _, slot in ipairs(M.stop_slots()) do
                local st = M.gown.state(slot)
                if st and st.known and st.status_at and st.status_at > f.ackAt then fresh = true end
            end
            if not f.ack and not fresh then
                return finish('Stop: the engine did not answer, so nothing is confirmed stopped. Gambits and the XI Forever switches stay as they are; press Deactivate again.')
            end
            return finish(n > 0 and string.format('%d %s stopped.', n, n == 1 and 'mate' or 'mates') or 'Nobody to stop.', true)
        end
        do
            if f.retries >= 1 then
                local stuck = {}
                for _, slot in ipairs(lit) do
                    local st = M.gown.state(slot)
                    stuck[#stuck + 1] = (st and st.name) or ('slot ' .. slot)
                    M.clear_stopping(slot)
                end
                return finish(string.format('%s still active after the stop: press Stop on her card again.', table.concat(stuck, ', ')))
            end
            -- the engine still says active: stop each of them once more; one recall when Squads still runs her from the call
            f.retries, f.ackAt = f.retries + 1, t
            local recall = false
            for _, slot in ipairs(lit) do
                M.mark_stopping(slot)
                M.gown.stop(slot)
                local st = M.gown.state(slot)
                if st and st.needs_call then recall = true end
            end
            if recall and M.gown.squad then M.gown.squad('!squad dismiss') end
        end
    end
end

-- Call squad (the quiet recall): the same noise rules, one line at the end
-- Dismiss all: sends every squad mate away (the Squads window's own button: `!squad dismiss`, no slot). Only offered while a mate is out.
-- ("The Dismiss All delay") the forget and the dismiss go together at the front of the send queue (G.dismiss, T:urgent): the old order
-- queued them behind waiting lines one every 1.5 s, and a full queue refused the dismiss without a word (three presses). The window then says when
-- nobody is out (M.dismiss_tick), or how many are still out after M.DISMISS_WAIT seconds.
M.DISMISS_WAIT = 12
function M.dismiss_squad()
    S.dismissAt = now()   -- an explicit sending away: the restore may count a mate that left the squad as deactivated
    if M.gown and M.gown.dismiss then       -- (with Squad Rule Sets on too: the same `!squad dismiss`, without the Squads job queue's wait)
        if M.gown.dismiss() then
            S.rosterAt = nil
            S.dismissFlow = { at = now() }
            say('Sending your squad away...', 'warn')
        else
            say('Dismiss all could not be queued: try again.', false)
        end
        return
    end
    if M.gown and M.gown.forget then pcall(M.gown.forget) end      -- the Active note goes first (a zone change or a recall keeps it, a dismiss does not)
    if M.gown and M.gown.squad and not M.gsq_on() then
        if M.gown.squad('!squad dismiss') then
            S.rosterAt = nil
            say('Sending your squad away...', 'warn')
        end
        return
    end
    M.enqueue({ id = 'dismiss', noreply = true, idempotent = true, lines = { '/say !squad dismiss' },
        on_done = function() S.jobWatchAt = 0 pcall(M.load_mates) end,
        on_fail = function(why) say('Dismiss all not confirmed: ' .. tostring(why), 'warn') end })
    say('Sending your squad away...', 'warn')
end

-- Gear up: best given gear on every mate right now (`!squad autoequip now`), without opening the Squads window
function M.gear_squad()
    if M.gown and M.gown.squad and not M.gsq_on() then
        if M.gown.squad('!squad autoequip now') then
            say('Putting the best gear on your squad, then calling them back to show it...', 'warn')
            S.gearRecallAt = now() + 3
        end
        return
    end
    M.enqueue({ id = 'gearup', noreply = true, idempotent = true, lines = { '/say !squad autoequip now' },
        on_fail = function(why) say('Gear up not confirmed: ' .. tostring(why), 'warn') end })
    say('Putting the best gear on your squad, then calling them back to show it...', 'warn')
    S.gearRecallAt = now() + 3
end

function M.call_squad()
    if M.gown and M.gown.flow_begin then M.gown.flow_begin(15) end
    S.callFlow = { at = now() }
    if M.gown and M.gown.squad and not M.gsq_on() then
        if M.gown.squad('!squad call all') then
            S.rosterAt = nil -- the party fills as they come out; the push brings the engine's lines
            say('Calling your squad...', 'warn')
        end
        return
    end
    M.enqueue({ id = 'call', noreply = true, idempotent = true, lines = { '/say !squad call all' },
        on_done = function() S.jobWatchAt = 0 pcall(M.load_mates) end,
        on_fail = function(why) say('Call squad not confirmed: ' .. tostring(why), 'warn') end })
    say('Calling your squad...', 'warn')
end

-- Dismiss all: 'Squad dismissed.' once nobody is out, or how many are still out after M.DISMISS_WAIT seconds
function M.dismiss_tick()
    local f = S.dismissFlow
    if f == nil then
        return
    end
    local out = M.squad_counts()
    if out == 0 then
        S.dismissFlow = nil
        say('Squad dismissed. When you call them, Squads runs them until you Activate.', true)
    elseif now() - f.at >= M.DISMISS_WAIT then
        S.dismissFlow = nil
        say(string.format('Dismiss all: %d still out. Press Dismiss all again.', out), 'warn')
    end
end

function M.call_tick()
    pcall(M.dismiss_tick)
    pcall(M.act_one_tick)
    -- Gear up stage 2: the new gear shows only when a mate is called again (Squads skips Apply now for mates an add-on owns,
    -- but a plain dismiss + call is not skipped): send them away, then call them back
    if S.gearRecallAt and now() >= S.gearRecallAt then
        if S.gearRecallStage == nil then
            S.gearRecallStage = 'called'
            S.gearRecallAt = now() + 3
            -- a plain dismiss, not Dismiss all: Dismiss all also sends `!gown forget all`, which hands every Active mate back to Squads
            if M.gown and M.gown.squad and not M.gsq_on() then
                pcall(M.gown.squad, '!squad dismiss')
            else
                M.enqueue({ id = 'dismiss', noreply = true, idempotent = true, lines = { '/say !squad dismiss' } })
            end
        else
            S.gearRecallAt, S.gearRecallStage = nil, nil
            pcall(M.call_squad)
        end
    end
    local f = S.callFlow
    if not f then return end
    if now() - f.at < 4 then return end
    S.callFlow = nil
    local out = M.squad_counts()
    if M.gown and M.gown.flow_summary then M.gown.flow_summary(string.format('squad called, %d out.', out)) end
end

-- true while an Activate Gambits Revamped, Stop all or Call squad flow runs (the transport keeps the recall noise hidden meanwhile)
function M.flow_running()
    local a = S.act
    return (a ~= nil and a.phase ~= 'done' and a.phase ~= 'failed') or S.stopFlow ~= nil or S.callFlow ~= nil
end

-- the header's small Ask button: opens or closes the shared Ask the squad window (core/shared/xikit/xk_ask.lua), the same as /gambit ask.
-- Open shows in gold text in the frame of the press (the xikit window flips its own open flag in the same call).
-- Ask the squad works only while Gambits Revamped is Activated (all-or-nothing: every mate out shows Active). One plain line says so; nil = it works.
M.ASK_NEEDS_REVAMPED = 'Ask the squad works while Gambits Revamped is on. Press Activate Gambits Revamped first.'
function M.ask_gate()
    if M.all_active() then return nil end
    return M.ASK_NEEDS_REVAMPED
end

function M.ask_button(id)
    if not (api.ask_toggle and api.ask_is_open) then return end
    local t = M.theme
    same(s(6))
    local open = api.ask_is_open() == true
    -- not Activated and the window closed: the button is greyed and says why (an open window can still be closed from here)
    local off = not open and M.ask_gate() ~= nil
    local g = imgui()
    local grey = off and g ~= nil and g.BeginDisabled ~= nil and g.EndDisabled ~= nil
    if grey then g.BeginDisabled(true) end
    local pressed
    with_colors({ { 'ImGuiCol_Text', open and t.gold or t.text } }, function()
        pressed = button('Ask##' .. id .. '-ask', math.max(s(56), math.ceil(text_w('Ask')) + s(28)))
    end)
    if grey then g.EndDisabled() end
    if pressed and not off then pcall(api.ask_toggle) end
    tooltip(off and M.ASK_NEEDS_REVAMPED
        or 'Open or close the Ask the squad window: type a command or a question for the squad (the same as /gambit ask).')
end

-- Squad actions stop / restore: Squads' own switches only (!gown squads off|on all); nothing of Gambits stops or starts
-- the button's state: what the engine read from Squads' switches (the status lines), else the last press
function M.squad_actions_off()
    -- right after a press the engine's status lines still show the old state: the button trusts the press for 8 s, then the engine again
    if S.sqaPressAt and S.squadsOff ~= nil and now() - S.sqaPressAt < 8 then return S.squadsOff == true end
    local real = M.gown and M.gown.squads_actions_state and M.gown.squads_actions_state() or nil
    if real ~= nil then return real == 'off' end
    if S.squadsOff ~= nil then return S.squadsOff == true end
    return api.sqa_off ~= nil and api.sqa_off() == true   -- the engine has not reported yet: what was saved
end

-- the settings table was swapped (the character profile arrived after the add-on started): both buttons forget what they read from the old one
function M.reset_switch_cache()
    S.pausedTheirs, S.theirsPressAt = nil, nil
    S.squadsOff, S.sqaPressAt = nil, nil
end

function M.toggle_squad_actions()
    if not (M.gown and M.gown.squads_actions) then return false end
    local off = not M.squad_actions_off()
    if M.gown.squads_actions(off) then
        S.squadsOff = off
        S.sqaPressAt = now()
        if api.set_sqa_off then api.set_sqa_off(off) end   -- kept across restarts
        if M.gown.refresh then pcall(M.gown.refresh) end   -- fresh status lines, so the button matches the engine
        say(off and 'Squad actions OFF sent: Squads mates follow but use no Squads actions (Gambits is untouched). The chat line says how many mates changed.'
            or 'Squad actions ON sent: melee, ranged, job abilities and magic come back on. The chat line says how many mates changed; the button follows what the engine reports.', 'warn')
        return true
    end
    return false
end

-- Pause XI Forever Gambits: one switch that quiets everything XI Forever ships for its own squad mates, so Revamped runs alone, and
-- brings it all back. Nothing of theirs is edited and nothing is switched off in a file:
--   pause : `!idle on` (their squad_idle.lua: every mate they run stops engaging, following and keeping range) and
--           `/addon unload Gambits` (their Gambits window and client side)
--   resume: `/addon load Gambits` and `!idle off`
-- The add-on sends their own commands through the same chat queue as every other line. The state is kept for this session; XI Forever
-- loads its add-on again at start-up, so after a restart the button reads Pause again (press it again if you want theirs paused).
M.PAUSE_LABEL = 'XI Forever Gambits: ON'
M.RESUME_LABEL = 'XI Forever Gambits: OFF'
function M.theirs_paused()
    if S.pausedTheirs ~= nil then return S.pausedTheirs == true end
    local saved_flag = api.theirs_paused ~= nil and api.theirs_paused() == true   -- kept across restarts
    -- while the settings are still the nobody's table (the character profile not loaded yet) the answer is not cached: it would be the wrong one
    if api.profile_ready == nil or api.profile_ready() == true then S.pausedTheirs = saved_flag end
    return saved_flag
end

-- the two halves of the button, one place, so Activate, Deactivate, the button and the last-mate restore all leave the label, the saved flag and
-- what was sent the same. S.theirsLoaded: what this add-on last did to their Gambits (nil = unknown, so the load line is sent).
function M.pause_theirs()
    if type(api.queue_command) ~= 'function' then return false end
    api.queue_command('!idle on')
    api.queue_command('/addon unload Gambits')
    S.theirsLoaded = false
    S.pausedTheirs, S.theirsPressAt = true, now()
    if api.set_theirs_paused then api.set_theirs_paused(true) end   -- saved, and it ends the pulse for good
    return true
end

-- `!idle off` is ALWAYS sent (it is what wakes the mates Squads runs); the load line only when their add-on is not known to be loaded already
function M.resume_theirs()
    if type(api.queue_command) ~= 'function' then return false end
    if S.theirsLoaded ~= true then api.queue_command('/addon load Gambits') end
    api.queue_command('!idle off')
    S.theirsLoaded = true
    S.pausedTheirs, S.theirsPressAt, S.stockAt = false, now(), now()
    if api.set_theirs_paused then api.set_theirs_paused(false) end
    return true
end

function M.toggle_theirs()
    if type(api.queue_command) ~= 'function' then return false end
    local pause = not M.theirs_paused()
    if pause then M.pause_theirs() else M.resume_theirs() end
    say(pause and 'XI Forever Gambits paused: its squad actions and Gambits are stopped and its window is unloaded. Revamped keeps running.'
        or 'XI Forever Gambits resumed: its squad actions and Gambits are on again and its window is loaded.', 'warn')
    return true
end

-- Back to stock when the LAST Active mate is deactivated (Dismiss all, Stop, Release, Deactivate): Squad actions ON, XI Forever Gambits loaded
-- and `!idle off`. Only on the edge from at least one Active mate to none in this session (never at login or load, never twice for one run).
function M.restore_stock()
    S.stockAt = now()
    M.resume_theirs()
    -- always sent (one idempotent line): the engine's report can lag behind, and a stale flag must not leave Squads' switches off
    if M.gown and M.gown.squads_actions and M.gown.squads_actions(false) then
        S.squadsOff, S.sqaPressAt = false, now()
        if api.set_sqa_off then api.set_sqa_off(false) end
        if M.gown.refresh then pcall(M.gown.refresh) end
    end
end

-- The restore only ever follows a POSITIVE report, never missing data. Per mate that was seen Active (a fresh, known status with lit = true):
--   * the engine then sent a NEWER status for her that says not lit (known, not stale, not unknown), or
--   * she left the squad after Dismiss all pressed in this session (M.dismiss_squad sets S.dismissAt).
-- A stale or unknown status (a gap in the status lines, a zone change, a slow save), a mate that merely left the party, or a status
-- that is no newer than the one that showed her lit all count as "no news": nothing is restored.
local function fresh_state(slot)
    local st = M.gown and M.gown.state and M.gown.state(slot)
    if st and st.known and not st.unknown and not st.stale then return st end
    return nil
end

function M.watch_last_active()
    local a = S.act
    if a and a.phase ~= 'done' and a.phase ~= 'failed' then S.zeroAt = nil return end   -- Activate is still running: counts are moving
    S.litSeen = S.litSeen or {}
    local anyLit, present = false, {}
    for _, m in ipairs(S.mates or {}) do
        local slot = m.slot or 0
        if slot ~= 0 then
            present[slot] = m.out and true or false
            local st = m.out and fresh_state(slot) or nil
            if st and st.lit then anyLit, S.litSeen[slot] = true, st.status_at or 0 end
        end
    end
    if anyLit then
        if not S.hadActive then S.activeSince = now() end
        S.hadActive, S.zeroAt = true, nil
        return
    end
    if not S.hadActive then return end
    for slot, seenAt in pairs(S.litSeen) do
        local ok = false
        local st = present[slot] and fresh_state(slot) or nil
        if st and not st.lit and (tonumber(st.status_at) or 0) > (tonumber(seenAt) or 0) then ok = true end   -- the engine says: not Active any more
        if not ok and not present[slot] and S.dismissAt and S.dismissAt >= (S.activeSince or 0) then ok = true end   -- sent away by Dismiss all
        if not ok then S.zeroAt = nil return end   -- no positive word for this mate yet: wait, never fire on silence
    end
    S.zeroAt = S.zeroAt or now()
    if now() - S.zeroAt < 3 then return end   -- the confirmations must hold for 3 s
    S.hadActive, S.zeroAt, S.litSeen, S.dismissAt = false, nil, {}, nil
    if S.stockAt and now() - S.stockAt < 30 then return end   -- Deactivate (or the button) just did it
    if S.preAct then M.restore_after_activate() return end   -- Activate changed the two switches: they go back to what they were, never forced ON
    M.restore_stock()
end

-- The Squad actions switch of the toolbar (also in Options): the four Squads switches (melee, ranged, job abilities, magic) for the mates
-- SQUADS runs, so it sits right under Pause XI Forever Gambits. Shown whether or not the engine has reported the switches yet.
-- when every mate out is Active, no mate is run by Squads: the switch has nothing to change, so the button says that instead of ON / OFF
-- (a press that read "OFF for 0 mates" looked like it had failed)
function M.squad_actions_none()
    local out = M.squad_counts()
    if M.all_active() then return true, out end
    return false, out
end
function M.squad_actions_label()
    local none, out = M.squad_actions_none()
    if none then return string.format('Squad actions: none (Revamped runs all %d)', out or 0), true end
    return nil, false
end
M.SQA_NONE_NOTE = 'Squad actions only affect mates Squads runs, and Revamped runs every mate now, so there is nothing to switch. Following is unchanged.'

function M.squad_actions_button(id)
    if not (M.gown and M.gown.squads_actions) then return end
    local t = M.theme
    local noneLabel = M.squad_actions_label()
    if noneLabel then
        -- neutral: greyed, harmless (a press sends nothing and says why)
        local nw = math.ceil(text_w(noneLabel)) + s(28)
        with_colors({ { 'ImGuiCol_Text', t.muted } }, function()
            if button(noneLabel .. '##' .. id .. '-sqa', nw) then say(M.SQA_NONE_NOTE, 'warn') end
        end)
        tooltip(M.SQA_NONE_NOTE .. ' The switch comes back as ON / OFF when a mate is run by Squads (after Deactivate, Dismiss all or a mate you release).')
        return
    end
    local sqOff = M.squad_actions_off()
    local sqW = math.ceil(math.max(text_w('Squad actions: ON'), text_w('Squad actions: OFF'))) + s(28)   -- one width for both states: the toolbar does not shift
    local sqCols = sqOff and {} or { { 'ImGuiCol_Button', t.goGold }, { 'ImGuiCol_Text', t.goText } }
    -- until the player has pressed it once, it pulses like Pause XI Forever Gambits: both are on by default and the player should know
    if not (api.sqa_ack and api.sqa_ack()) then
        local g = imgui()
        local ph = 0.5
        if not M.reduceMotion then
            local tnow = (g.GetTime and g.GetTime()) or os.clock()
            ph = (math.sin(tnow * 2 * math.pi / 1.2) + 1) / 2
        end
        local gold = t.goGold or { 0.8, 0.6, 0.2, 1 }
        sqCols = { { 'ImGuiCol_Button', { gold[1], gold[2], gold[3], 0.35 + 0.55 * ph } }, { 'ImGuiCol_Text', t.goText } }
    end
    with_colors(sqCols, function()
        if button((sqOff and 'Squad actions: OFF##' or 'Squad actions: ON##') .. id .. '-sqa', sqW) then
            if api.set_sqa_ack then api.set_sqa_ack() end
            M.toggle_squad_actions()
        end
    end)
    tooltip('The Squads own four action switches (melee, ranged, job abilities, magic) for the mates SQUADS runs, as the engine reads them now. ON: press to turn them all off (!gown squads off all). OFF: press to turn all four back on (!gown squads on all). Gambits is not touched.')
end

function M.pause_theirs_button(id)
    if type(api.queue_command) ~= 'function' then return end
    local t = M.theme
    local paused = M.theirs_paused()
    local w = math.ceil(math.max(text_w(M.PAUSE_LABEL), text_w(M.RESUME_LABEL))) + s(28)   -- one width for both words: the bar does not shift
    same_if_fits(w + s(6))
    -- until the player has decided once, the button pulses: their Gambits and Revamped can both be running, and the player should know
    -- the same colours as Squad actions: ON is gold (lit), OFF is the plain button colour
    local cols = (not paused) and { { 'ImGuiCol_Button', t.goGold }, { 'ImGuiCol_Text', t.goText } } or {}
    if not paused and not (api.theirs_ack and api.theirs_ack()) then
        local g = imgui()
        local ph = 0.5
        if not M.reduceMotion then
            local tnow = (g.GetTime and g.GetTime()) or os.clock()
            ph = (math.sin(tnow * 2 * math.pi / 1.2) + 1) / 2   -- the same 1.2 s beat as the G badge
        end
        local gold = t.goGold or { 0.8, 0.6, 0.2, 1 }
        cols = { { 'ImGuiCol_Button', { gold[1], gold[2], gold[3], 0.35 + 0.55 * ph } }, { 'ImGuiCol_Text', t.goText } }
    end
    with_colors(cols, function()
        if button((paused and M.RESUME_LABEL or M.PAUSE_LABEL) .. '##' .. id .. '-theirs', w) then M.toggle_theirs() end
    end)
    tooltip(paused
        and 'XI Forever\'s squad actions, Gambits and Gambits window are paused. Press to turn them back on.'
        or 'Stops XI Forever\'s own squad actions and Gambits for every mate it runs, and unloads its Gambits window. Revamped keeps running. Press again to bring them back.')
end

-- the widths of the header's two controls (Activate Gambits Revamped / Ask) and the gaps between them: the squad bar needs them to know
-- whether the two still fit on the line the counts are on (an earlier fix: they stay reachable at the minimum width)
-- the Stop all button is gone from the toolbar: Deactivate Gambits Revamped stops the mates, /gambit stop runs the old Stop all
function M.header_control_widths()
    local act = math.max(s(110), math.ceil(math.max(text_w('Activate Gambits Revamped'), text_w('Deactivate Gambits Revamped'))) + s(28))   -- one width for both words: the toolbar does not shift
    local ask = math.max(s(56), math.ceil(text_w('Ask')) + s(28))
    local dismiss = math.max(s(96), math.ceil(text_w('Dismiss all')) + s(28))      -- the 3rd width: Dismiss all (only drawn while a mate is out)
    return act, ask, dismiss
end

-- the squad bar: 'Squad: 5 out, 5 active' and Activate Gambits Revamped / Deactivate Gambits Revamped (and Call squad when nobody is out)
-- the controls stay together on one line and the long status text (the Ready hint, the Activate Gambits Revamped flow) goes
-- BELOW them when it does not fit: at the 720 px minimum width the text used to push the buttons past the edge, out of reach.
function M.squad_bar(id)
    local t = M.theme
    local out, active, loaded, total, idle = M.squad_counts()
    if total == 0 then
        colored(t.muted, 'Squad:')
        same(s(8))
        colored(t.secondary, 'nobody out')
        if (S.rosterReserved or 0) > 0 then
            same(s(8))
            colored(t.muted, 'Gambits will run mates you call')
        end
        same(s(14))
        if button('Call squad##' .. id .. '-call', math.max(s(100), math.ceil(text_w('Call squad')) + s(28))) then M.call_squad() end
        tooltip('Summon the squad (!squad call all).')
        M.ask_button(id)
        return
    end
    local sendingAll = S.allSending and now() - S.allSending < 6
    local a = S.act
    colored(t.muted, 'Squad:')
    same(s(8))
    colored(active > 0 and t.ok or t.secondary, string.format('%d out, %d active%s', out, active, loaded > 0 and string.format(', %d Ready', loaded) or ''))
    -- the status text of the bar: the Activate Gambits Revamped flow ('Activating...', then 'Active: ...' or what went wrong), the sending hint, or the Ready
    -- hint of a squad that is owned but idle. It is drawn AFTER the controls, so a long one sits below them instead of pushing them off the edge.
    local statusText, statusColor
    local allActiveNow = M.all_active()
    if a and a.text then
        -- the Activate Gambits Revamped flow: 'Activating...' (gold), then 'Active: ...' (green) or what went wrong (red)
        statusText = a.text
        statusColor = a.kind == 'fail' and (t.bad or t.gold) or a.kind == 'ok' and t.ok or t.gold
    elseif sendingAll then
        statusText, statusColor = 'sending...', t.gold
    elseif active == 0 and (idle or 0) > 0 then
        -- every login starts the owned mates idle: nothing runs until Activate Gambits Revamped (or !gown load) this session
        statusText = 'Ready: press Activate Gambits Revamped (it never starts Automate my character)'
        statusColor = t.gold
    elseif allActiveNow and M.gown and M.gown.squads_actions then
        statusText, statusColor = M.SQA_NONE_NOTE, t.secondary
    end
    -- the controls as one block: when the counts on this line leave too little room, the whole block moves to the next line, so the
    -- controls are never split and never reach past the edge
    local actW, askW, dismissW = M.header_control_widths()
    local groupW = s(14) + actW + s(6) + askW
    same_if_fits(groupW)
    local allOn = M.all_active()
    with_colors({ { 'ImGuiCol_Button', t.goGold }, { 'ImGuiCol_Text', t.goText } }, function()
        if allOn then
            if button('Deactivate Gambits Revamped##' .. id .. '-act', actW) then M.deactivate_all() end
        else
            if button('Activate Gambits Revamped##' .. id .. '-act', actW) then M.activate_all() end
        end
    end)
    if allOn then tooltip('Every squad mate is Active: this stops their Gambits (the same flow as /gambit stop, !gown stop all). Squads runs them now and they keep fighting what they are on. Deactivate is not Dismiss. Your own Automate my character is not changed. XI Forever Gambits and Squad actions go back to what they were before Activate.') else
    local pick = S.lastTier
    tooltip('Every squad mate to Gambits with ' .. (pick and ('the ' .. tostring(M.Rv and M.Rv.tier_label(pick) or pick) .. ' Gambit List') or 'her own saved Gambit List (Standard unless you chose one)')
        .. ', in one click: !gown load all' .. (pick and (' ' .. pick) or '')
        .. ', then (when a mate was called while Squads ran her) !squad dismiss and !squad call all, until every mate shows Active. It also turns XI Forever Gambits and Squad actions OFF so Revamped runs alone (Deactivate puts them back). '
        .. M.pc_note() .. ' This button never starts it.') end
    M.ask_button(id)
    -- Dismiss all sits after Ask on the same line, only while a mate is out and only when it fits there: at the 720 px minimum window a second toolbar line would push the page past
    -- the bottom edge, so it is left out there (the window is about 760 px wide by default)
    if out > 0 then
        local g = imgui()
        g.SameLine(0, s(6))
        if available() >= dismissW then
            if button('Dismiss all##' .. id .. '-dismiss', dismissW) then M.dismiss_squad() end
            tooltip('Sends every squad mate away (!squad dismiss), like the old Squads window. Call squad brings them back.')
        elseif g.NewLine then
            g.NewLine()      -- no room on this line: leave it out (undoes the SameLine; a second toolbar line would push the page past the bottom edge at 720 px)
        end
    end
    if out > 0 then
        local g2 = imgui()
        g2.SameLine(0, s(6))
        local gearW = math.ceil(text_w('Gear up')) + s(28)
        if available() >= gearW then
            if button('Gear up##' .. id .. '-gear', gearW) then M.gear_squad() end
            tooltip('Puts the best gear you gave the squad on every mate right now (!squad autoequip now). Then the squad is sent away and called back so the gear shows.')
        elseif g2.NewLine then
            g2.NewLine()
        end
    end
    M.pause_theirs_button(id)
    -- Squad actions right beside it: XI Forever Gambits: ON/OFF and Squad actions: ON/OFF, the two switches of XI Forever's side
    -- (only when it fits on the line: the button used to be forced onto the line and ran past the right edge at narrow widths)
    if M.gown and M.gown.squads_actions then
        local nl = M.squad_actions_label()
        same_if_fits(math.ceil(nl and text_w(nl) or math.max(text_w('Squad actions: ON'), text_w('Squad actions: OFF'))) + s(28) + s(6))
    end
    M.squad_actions_button(id .. '-bar')
    if out == 0 then
        same_if_fits(math.max(s(100), math.ceil(text_w('Call squad')) + s(28)) + s(6))
        if button('Call squad##' .. id .. '-call', math.max(s(100), math.ceil(text_w('Call squad')) + s(28))) then M.call_squad() end
        tooltip('Nobody is out: summon the squad (!squad call all).')
    end
    -- the status text goes below the controls when it does not fit on their line (the width-aware helper of the kit)
    if statusText then same_if_fits(math.ceil(text_w(statusText)) + s(8)) colored(statusColor, statusText) end
end

-- the options of the strip are made once (the closures read the live state when they run): nothing is allocated per frame for them
local partyOpts
local function party_strip()
    if #S.mates == 0 then
        return
    end

    -- the portrait strip is the shared kit's (xk_ui_party.lua): the same strip every window of the product draws
    if not partyOpts then partyOpts = {
        id = 'gr-strip', badge_prefix = 'gr-badge-', no_all = true,   -- no General (ALL) entry
        all_name = 'General', lines = 3,
        all_tip = 'General gambits: the party-wide gambits (what the old Squads controls did). Open it to see and switch each one.',
        mate_tip = function(m)
            local run = (m.slot or 0) ~= 0 and M.run_info(m) or nil
            return string.format('%s: %s%s%s', m.name, mate_line(m), run and run.text and ('\n' .. run.text) or '', m.out and '' or '\nNot summoned: call her or him to check gambits.')
        end,
        -- the third line: the list she runs, by name (Starter / Standard / Full / Custom), or why none
        line3 = function(m)
            if (m.slot or 0) == 0 then return nil end
            local run = M.run_info(m)
            if not run.short then return nil end
            if run.lit then return run.short, 'ok' end
            return run.short, 'secondary'
        end,
        -- (PC) for the player character, (SQ) for every squad mate
        -- a mate whose owner the engine never confirmed (missing, unknown or stale) says Checking...:
        -- Squads is shown only when the engine confirmed owner=0, so an unconfirmed owner never looks authoritative.
        tag = function(m)
            local own = M.mate_ownership(m)
            return own.tag, own.owned
        end,
        hate = function(sx, sy, box, m)
            local hateLevel = M.gown and M.gown.hate and M.gown.hate(m.slot)
            if hateLevel then pcall(M.hate_pill, sx + box - s(18), sy + s(2), hateLevel) end
        end,
        badge = function(sx, sy, m)
            local gs = M.g_size(s(14))
            pcall(M.g_draw, sx - s(4), sy - s(4), gs, M.g_state(m))
        end,
        top_bar = function() M.squad_bar('gr-strip') end,
        on_pick = function(slot) M.click_mate(slot) end,
        on_all = function()
            local function go() S.generalOpen, S.playerOpen = true, false; S.gen = nil end
            if not (M.gambit_edit and M.gambit_edit.guard(go)) then go() end
        end,
        draw_icon = draw_icon,
    } end
    partyOpts.mates, partyOpts.chosen_slot, partyOpts.all_chosen = S.mates, S.playerOpen and 0 or S.mateSlot, S.generalOpen == true
    -- the strip reserves its third text line only while some mate has a third line to show (a list name): no empty line before Options
    local anyThird = false
    for _, m in ipairs(S.mates) do
        local okL, txt = pcall(partyOpts.line3, m)
        if okL and txt then anyThird = true break end
    end
    partyOpts.lines = anyThird and 3 or 2
    M.kit.party.draw(U0, M.theme, partyOpts)
end

-- ---------------------------------------------------------------- YOUR job sheets, 1:1 (squad_sheets.lua)
-- The real files config/addons/Gambits/jobs/<JOB>.lua, every field of every rule on screen, grouped General, then Job,
-- then Level. Save writes the sheet back in its own layout (a backup of the old file is kept the first time).
do
    local ok, mod = pcall(require, 'gr_sheets')
    if ok and type(mod) == 'table' then K = mod end
end

local JOB_CODES = { 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG', 'SAM', 'NIN', 'DRG', 'SMN', 'BLU', 'COR', 'PUP', 'DNC', 'SCH', 'GEO', 'RUN' }

local function sheet_root()
    local ok, p = pcall(function() return AshitaCore:GetInstallPath() end)
    if not ok or type(p) ~= 'string' then return nil end
    if not p:match('[/\\]$') then p = p .. '/' end
    return p .. 'config/addons/Gambits/'
end

local function read_all(path)
    local f = io.open(path, 'rb')
    if not f then return nil end
    local t = f:read('*a')
    f:close()
    return t
end

local function norm_name(n)
    return (tostring(n or ''):lower():gsub('[^a-z0-9]', ''))
end

local function level_lookup(kind, name, job)
    local L = S.sheet and S.sheet.levels
    local t = L and L[job]
    return t and t[norm_name(name)] or nil
end

function M.sheet_load()
    S.sheet = S.sheet or { jobs = {}, meta = {}, dirty = {}, open = { general = true }, view = 'sheet' }
    local sh = S.sheet
    sh.jobs, sh.meta, sh.dirty, sh.errors = {}, {}, {}, {}
    if not K then
        sh.errors.module = 'squad_sheets.lua is not next to squad_editor.lua'
        return
    end

    local ok, lv = pcall(require, 'gr_levels_data')
    sh.levels = ok and type(lv) == 'table' and lv or {}
    local root = sheet_root()
    if not root then
        sh.errors.path = 'the Ashita folder is not available'
        return
    end

    sh.root = root
    for _, job in ipairs(JOB_CODES) do
        local text = read_all(root .. 'jobs/' .. job .. '.lua')
        sh.raw = sh.raw or {}
        sh.raw[job] = text
        if text then
            local t, meta = K.parse(text)
            if t then
                sh.jobs[job], sh.meta[job] = t, meta
            else
                sh.errors[job] = tostring(meta)
            end
        end
    end

    local st = read_all(root .. 'settings.lua')
    if st then
        local t, meta = K.parse(st)
        if t then sh.settings, sh.settingsMeta = t, meta end
    end

    sh.loaded = true
end

local function sheet_backup(path)
    local text = read_all(path)
    if not text then return true end
    local stamp = os.date('%Y%m%d')
    local bak = path .. '.bak-' .. stamp .. '-gambits'
    if read_all(bak) then return true end   -- the first backup of the day is the one kept
    local f = io.open(bak, 'wb')
    if not f then return false end
    f:write(text)
    f:close()
    return true
end

local function sheet_write(path, tbl, meta)
    local text = K.dump(tbl, meta)
    local again = K.parse(text)
    if not again then return false, 'the new text did not load back' end
    if not sheet_backup(path) then return false, 'could not make the backup' end
    local f, err = io.open(path, 'wb')
    if not f then return false, tostring(err) end
    f:write(text)
    f:close()
    return true
end

function M.sheet_save(job)
    local sh = S.sheet
    local root = sh and sh.root
    if not root then return end
    local ok, why
    if job == '*settings' then
        ok, why = sheet_write(root .. 'settings.lua', sh.settings, sh.settingsMeta)
    else
        ok, why = sheet_write(root .. 'jobs/' .. job .. '.lua', sh.jobs[job], sh.meta[job])
    end

    if ok then
        sh.dirty[job] = nil
        if job ~= '*settings' then
            sh.raw = sh.raw or {}
            sh.raw[job] = read_all(root .. 'jobs/' .. job .. '.lua')   -- what is on disk now, so the live check does not see our own save as a change
        end

        say((job == '*settings' and 'Shared options' or (job .. ' Gambit List')) .. ' saved. The old file is kept as .bak next to it.', true)
    else
        say('Not saved: ' .. tostring(why), false)
    end

    return ok == true
end

-- Activate a level for your own character: switch the sheet's rules on by their Layer (the rest off) and save the job sheet.
-- what each You preset (pc.<tier>.<job>) really holds, by rule id (made from squad_rulesets_data.lua): Activate switches on these rules
PC_PRESET_IDS = {
    BLM = { beginner = { 'drain', 'stun' }, intermediate = { 'drain', 'stun', 'blink', 'stoneskin' }, advanced = { 'drain', 'stun', 'blink', 'stoneskin', 'aspir', 'elemental-nuke-1', 'elemental-nuke-2', 'elemental-nuke-3', 'elemental-nuke-4', 'elemental-nuke-5', 'elemental-nuke-6', 'elemental-nuke-7', 'elemental-nuke-8', 'elemental-nuke-9', 'elemental-nuke-10', 'elemental-nuke-11', 'elemental-nuke-12', 'elemental-nuke-13', 'elemental-nuke-14', 'elemental-nuke-15', 'elemental-nuke-16', 'elemental-nuke-17', 'elemental-nuke-18', 'elemental-nuke-19', 'elemental-nuke-20', 'elemental-nuke-21', 'elemental-nuke-22', 'elemental-nuke-23', 'elemental-nuke-24' } },
    BLU = { beginner = { 'blue-heal-1', 'blue-heal-2', 'blue-heal-3', 'blue-heal-4', 'head-butt' }, intermediate = { 'blue-heal-1', 'blue-heal-2', 'blue-heal-3', 'blue-heal-4', 'head-butt', 'cocoon', 'metallic-body', 'refueling' }, advanced = { 'blue-heal-1', 'blue-heal-2', 'blue-heal-3', 'blue-heal-4', 'head-butt', 'cocoon', 'metallic-body', 'refueling', 'blue-physical-1', 'blue-physical-2', 'blue-physical-3', 'blue-physical-4', 'blue-physical-5', 'blue-physical-6', 'blue-physical-7', 'blue-physical-8', 'blue-physical-9', 'blue-physical-10', 'blue-physical-11', 'blue-physical-12' } },
    BRD = { intermediate = { 'song-slot-1-1', 'song-slot-1-2', 'song-slot-1-3', 'song-slot-1-4', 'song-slot-1-5', 'song-slot-1-6', 'song-slot-1-7', 'song-slot-1-8', 'song-slot-1-9', 'song-slot-1-10', 'song-slot-1-11', 'song-slot-1-12', 'song-slot-1-13', 'song-slot-1-14', 'song-slot-1-15', 'song-slot-1-16', 'song-slot-1-17', 'song-slot-1-18', 'song-slot-1-19', 'song-slot-1-20', 'song-slot-1-21', 'song-slot-1-22', 'song-slot-1-23', 'song-slot-1-24', 'song-slot-1-25', 'song-slot-1-26', 'song-slot-1-27', 'song-slot-1-28', 'song-slot-1-29', 'song-slot-1-30', 'song-slot-1-31', 'song-slot-1-32' }, advanced = { 'song-slot-1-1', 'song-slot-1-2', 'song-slot-1-3', 'song-slot-1-4', 'song-slot-1-5', 'song-slot-1-6', 'song-slot-1-7', 'song-slot-1-8', 'song-slot-1-9', 'song-slot-1-10', 'song-slot-1-11', 'song-slot-1-12', 'song-slot-1-13', 'song-slot-1-14', 'song-slot-1-15', 'song-slot-1-16', 'song-slot-1-17', 'song-slot-1-18', 'song-slot-1-19', 'song-slot-1-20', 'song-slot-1-21', 'song-slot-1-22', 'song-slot-1-23', 'song-slot-1-24', 'song-slot-1-25', 'song-slot-1-26', 'song-slot-1-27', 'song-slot-1-28', 'song-slot-1-29', 'song-slot-1-30', 'song-slot-1-31', 'song-slot-1-32' } },
    BST = { intermediate = { 'sub-berserk' }, advanced = { 'sub-berserk' } },
    COR = { beginner = { 'fold' }, intermediate = { 'fold', 'sub-berserk', 'roll-slot-1-1', 'roll-slot-1-2', 'roll-slot-1-3', 'roll-slot-1-4', 'roll-slot-1-5', 'roll-slot-1-6', 'roll-slot-1-7', 'roll-slot-1-8', 'roll-slot-1-9', 'roll-slot-1-10', 'roll-slot-1-11', 'roll-slot-1-12', 'roll-slot-1-13', 'roll-slot-1-14', 'roll-slot-1-15', 'roll-slot-1-16', 'roll-slot-1-17', 'roll-slot-1-18', 'roll-slot-1-19', 'roll-slot-1-20', 'roll-slot-1-21', 'roll-slot-1-22', 'roll-slot-1-23', 'roll-slot-1-24', 'roll-slot-1-25', 'roll-slot-1-26', 'roll-slot-1-27', 'roll-slot-1-28', 'roll-slot-1-29', 'roll-slot-1-30' }, advanced = { 'fold', 'sub-berserk', 'roll-slot-1-1', 'roll-slot-1-2', 'roll-slot-1-3', 'roll-slot-1-4', 'roll-slot-1-5', 'roll-slot-1-6', 'roll-slot-1-7', 'roll-slot-1-8', 'roll-slot-1-9', 'roll-slot-1-10', 'roll-slot-1-11', 'roll-slot-1-12', 'roll-slot-1-13', 'roll-slot-1-14', 'roll-slot-1-15', 'roll-slot-1-16', 'roll-slot-1-17', 'roll-slot-1-18', 'roll-slot-1-19', 'roll-slot-1-20', 'roll-slot-1-21', 'roll-slot-1-22', 'roll-slot-1-23', 'roll-slot-1-24', 'roll-slot-1-25', 'roll-slot-1-26', 'roll-slot-1-27', 'roll-slot-1-28', 'roll-slot-1-29', 'roll-slot-1-30' } },
    DRG = { beginner = { 'spirit-link', 'call-wyvern' }, intermediate = { 'spirit-link', 'call-wyvern', 'sub-berserk', 'jump', 'high-jump' }, advanced = { 'spirit-link', 'call-wyvern', 'sub-berserk', 'jump', 'high-jump' } },
    DRK = { beginner = { 'drain-1', 'drain-2', 'stun', 'weapon-bash' }, intermediate = { 'drain-1', 'drain-2', 'stun', 'weapon-bash', 'sub-berserk', 'last-resort' }, advanced = { 'drain-1', 'drain-2', 'stun', 'weapon-bash', 'sub-berserk', 'last-resort', 'aspir' } },
    MNK = { beginner = { 'mantra' }, intermediate = { 'mantra', 'sub-berserk', 'dodge', 'focus', 'boost', 'chi-blast' }, advanced = { 'mantra', 'sub-berserk', 'dodge', 'focus', 'boost', 'chi-blast' } },
    NIN = { intermediate = { 'sub-berserk' }, advanced = { 'sub-berserk', 'kurayami-1', 'kurayami-2', 'hojo-1', 'hojo-2', 'jubaku' } },
    PLD = { beginner = { 'sentinel', 'rampart', 'flash', 'provoke', 'shield-bash', 'chivalry' }, intermediate = { 'sentinel', 'rampart', 'flash', 'provoke', 'shield-bash', 'chivalry' }, advanced = { 'sentinel', 'rampart', 'flash', 'provoke', 'shield-bash', 'chivalry' } },
    PUP = { beginner = { 'activate' }, intermediate = { 'activate', 'sub-berserk' }, advanced = { 'activate', 'sub-berserk' } },
    RDM = { beginner = { 'emergency-cure', 'maintenance-cure' }, intermediate = { 'raise', 'emergency-cure', 'maintenance-cure', 'erase', 'refresh-party', 'haste-party', 'phalanx' }, advanced = { 'raise', 'emergency-cure', 'maintenance-cure', 'erase', 'refresh-party', 'haste-party', 'phalanx', 'dia', 'poison-blind-1', 'poison-blind-2', 'poison-blind-3', 'poison-blind-4', 'slow', 'paralyze', 'dispel', 'rdm-nuke-1', 'rdm-nuke-2', 'rdm-nuke-3', 'rdm-nuke-4', 'rdm-nuke-5', 'rdm-nuke-6', 'rdm-nuke-7', 'rdm-nuke-8', 'rdm-nuke-9', 'rdm-nuke-10', 'rdm-nuke-11', 'rdm-nuke-12', 'rdm-nuke-13', 'rdm-nuke-14', 'rdm-nuke-15', 'rdm-nuke-16', 'rdm-nuke-17' } },
    RNG = { intermediate = { 'sub-berserk', 'sharpshot', 'barrage', 'ranged-attack' }, advanced = { 'sub-berserk', 'sharpshot', 'barrage', 'ranged-attack' } },
    SAM = { beginner = { 'blade-bash' }, intermediate = { 'blade-bash', 'sub-berserk', 'hasso', 'third-eye', 'sekkanoki' }, advanced = { 'blade-bash', 'sub-berserk', 'hasso', 'third-eye', 'sekkanoki' } },
    SMN = { beginner = { 'summon-avatar-1', 'summon-avatar-2', 'summon-avatar-3', 'summon-avatar-4', 'summon-avatar-5', 'summon-avatar-6', 'summon-avatar-7', 'summon-avatar-8', 'summon-avatar-9' }, intermediate = { 'summon-avatar-1', 'summon-avatar-2', 'summon-avatar-3', 'summon-avatar-4', 'summon-avatar-5', 'summon-avatar-6', 'summon-avatar-7', 'summon-avatar-8', 'summon-avatar-9' }, advanced = { 'summon-avatar-1', 'summon-avatar-2', 'summon-avatar-3', 'summon-avatar-4', 'summon-avatar-5', 'summon-avatar-6', 'summon-avatar-7', 'summon-avatar-8', 'summon-avatar-9' } },
    THF = { beginner = { 'sneak-attack', 'trick-attack' }, intermediate = { 'sneak-attack', 'trick-attack', 'sub-berserk', 'feint', 'assassins-charge' }, advanced = { 'sneak-attack', 'trick-attack', 'sub-berserk', 'feint', 'assassins-charge' } },
    WAR = { beginner = { 'defender-emergency' }, intermediate = { 'defender-emergency', 'sub-berserk', 'aggressor', 'warcry', 'warriors-charge' }, advanced = { 'defender-emergency', 'sub-berserk', 'aggressor', 'warcry', 'warriors-charge' } },
    WHM = { beginner = { 'emergency-cursna', 'emergency-cure', 'maintenance-cure' }, intermediate = { 'emergency-cursna', 'raise', 'emergency-cure', 'maintenance-cure', 'remove-petrification', 'remove-silence', 'erase', 'divine-seal', 'haste-party', 'regen-party' }, advanced = { 'emergency-cursna', 'raise', 'emergency-cure', 'maintenance-cure', 'remove-petrification', 'remove-silence', 'erase', 'divine-seal', 'haste-party', 'regen-party' } },
}

-- Deactivate: the player's own job sheet goes off as a whole (sheet.Enabled = false, the same switch chosen_of reads), saved to <JOB>.lua
local function deactivate_pc(job)
    if not K then
        say('Deactivate is not available: part of the Gambits files is missing. Reinstall Gambits from the launcher. Nothing was changed.', false)
        return
    end

    M.sheet_load()
    local sh = S.sheet
    local sheet = sh and sh.jobs and sh.jobs[job]
    if not sheet then
        say('No ' .. tostring(job) .. ' Gambit List was found, so nothing was changed.', false)
        return
    end

    sheet.Enabled = false
    if not M.sheet_save(job) then return end   -- (the reason is already on screen)
    local root = S.sheet and S.sheet.root
    local text = root and read_all(root .. 'jobs/' .. job .. '.lua')
    local back = text and K.parse(text)
    if not back or back.Enabled ~= false then
        say('Could not confirm that your ' .. job .. ' Gambit List is off. Press Deactivate again.', false)
        return
    end

    S.pcSel = nil
    say(string.format('%s gambits are deactivated. Saved and read back: the Gambit List is OFF. Press Activate Gambit List to switch a level back on.', job), true)
end

local function activate_pc_level(job, tier)
    local t = ({ beginner = 1, intermediate = 2, advanced = 3 })[tier]
    if not t then
        say('Pick a Starter, Standard or Full gambit list first.', false)
        return
    end

    if not K then
        say('Activate is not available: part of the Gambits files is missing. Reinstall Gambits from the launcher. Nothing was changed.', false)
        return
    end

    -- read the sheet from disk again first: the copy held in memory can be older than the file, and saving the old copy would put old rules back
    M.sheet_load()
    local sh = S.sheet
    local sheet = sh and sh.jobs and sh.jobs[job]
    if not sheet then
        if sh and sh.errors and sh.errors[job] and M.report then pcall(M.report, 'gambit list read', sh.errors[job]) end
        say('No ' .. tostring(job) .. ' Gambit List was found, so nothing was changed. Press Refresh in Options and try again; if it keeps failing, reinstall Gambits from the launcher.', false)
        return
    end

    -- the character's own job levels: a rule only goes on when the spell or ability is already learned at this level (main job, then sub job)
    local mainJob, mainLv, subJob, subLv
    pcall(function()
        local p = AshitaCore:GetMemoryManager():GetPlayer()
        mainJob, mainLv = JOB_CODES[p:GetMainJob()], p:GetMainJobLevel()
        subJob, subLv = JOB_CODES[p:GetSubJob()], p:GetSubJobLevel()
    end)
    local otherJob = mainJob and mainJob ~= job   -- the game says your main job is another one: no level check then, and say so
    local checkLevels = mainJob ~= nil and not otherJob and (mainLv or 0) > 0
    local levels = S.sheet and S.sheet.levels or {}
    local function learned(r)
        if not checkLevels then return true end
        local ty = tostring(r.Type or ''):lower()
        if ty ~= 'spell' and ty ~= 'ability' then return true end
        if type(r.Job) == 'string' and r.Job ~= mainJob and r.Job ~= subJob then return false end   -- a rule of a job you are not (sub Berserk without /WAR)
        local acts = r.Actions or (r.Action and { r.Action }) or {}
        if type(acts) ~= 'table' then acts = { acts } end
        local known = false
        for _, nm in ipairs(acts) do
            local key = pc_norm(nm)
            local at = type(levels[mainJob]) == 'table' and levels[mainJob][key]
            if at then
                known = true
                if at <= mainLv then return true end
            end

            local atSub = subJob and subLv and subLv > 0 and type(levels[subJob]) == 'table' and levels[subJob][key]
            if atSub then
                known = true
                if atSub <= subLv then return true end
            end

            if not known then
                for _, tbl in pairs(levels) do
                    if type(tbl) == 'table' and tbl[key] then known = true break end   -- another job's spell or ability: not yours
                end
            end
        end

        return not known   -- a name no level table lists is left on
    end

    local why = {}
    for i, r in ipairs(K.rules(sheet)) do
        local want = pc_wanted(job, tier, t, r)
        if want ~= nil then
            local ok = want and learned(r)
            if want and not ok then why[r] = 'not learned yet' end
            r.Enabled = ok
        else
            why[r] = 'left as you set it'
        end
    end

    -- every melee-capable sheet carries the Attack rule: your character engages a claimed monster and swings (kept from now on, last in priority)
    do
        local list = K.rules(sheet)
        local has = false
        for _, r in ipairs(list) do if PC.is_attack(r) then has = true end end
        if PC.MELEE[job] and not has and #list < PC.MAX then
            list[#list + 1] = PC.attack_rule()
            K.set_rules(sheet, list)
        end
    end

    sheet.Enabled = true
    local expected = {}
    for i, r in ipairs(K.rules(sheet)) do expected[i] = r.Enabled ~= false end
    if not M.sheet_save(job) then return end   -- (the reason is already on screen)
    pc_tier_set(job, tier)

    -- read the file back from disk, compare it with what was just switched on, then name every rule by its number: ON and OFF.
    -- What this message lists is what autobox runs.
    local root = S.sheet and S.sheet.root
    local text = root and read_all(root .. 'jobs/' .. job .. '.lua')
    local back = text and K.parse(text)
    if not back then
        say('Could not read your ' .. job .. ' Gambit List back to check it. Press Activate again.', false)
        return
    end

    local live = K.rules(sheet)
    local onNames, offNames, bad = {}, {}, 0
    for i, r in ipairs(K.rules(back)) do
        local on = r.Enabled ~= false
        if on ~= (expected[i] == true) then bad = bad + 1 end
        local name = PC.name(r)
        if on then
            onNames[#onNames + 1] = i .. ' ' .. name
        else
            local reason = live[i] and why[live[i]]
            offNames[#offNames + 1] = i .. ' ' .. name .. (reason and (' (' .. reason .. ')') or '')
        end
    end

    if bad > 0 then
        say(string.format('%d gambit(s) in %s.lua on disk do not match what was switched on. Press Activate again.', bad, job), false)
        return
    end

    local who = ''
    if otherJob then
        who = string.format(' NOTE: the game says your main job is %s, so your character runs the %s Gambit List now, not this one.', tostring(mainJob), tostring(mainJob))
    elseif checkLevels then
        who = string.format(' (%s %d%s)', mainJob, mainLv, (subJob and subLv and subLv > 0) and ('/' .. subJob .. ' ' .. subLv) or '')
    end

    S.pcSel = nil
    say(string.format('%s %s is active%s. ON: %s. OFF: %s. Saved and read back: it matches.', job, tostring(M.Rv and M.Rv.tier_label(tier) or tier), who,
        #onNames > 0 and table.concat(onNames, ', ') or 'none', #offNames > 0 and table.concat(offNames, ', ') or 'none'), otherJob and 'warn' or true)
end

-- the player's own Activate / Deactivate finish inside the press: the chip is [Pending] first and [Saved] or [Error] as the last line said
local function with_chip(fn)
    return function(...)
        M.chip_set('assign:0', 'pending')
        fn(...)
        M.chip_set('assign:0', S.messageOk == false and 'error' or 'saved')
    end
end
M.deactivate_pc, M.activate_pc_level = with_chip(deactivate_pc), with_chip(activate_pc_level)

local function sheet_rule_title(r, i)
    local what = r.Action or (r.Actions and (r.Actions[1] and (r.Actions[1] .. (#r.Actions > 1 and (' +' .. (#r.Actions - 1)) or '')))) or r.Type or '?'
    return string.format('%d  %s%s', i, what, r.Enabled == false and '  (off)' or '')
end

-- one field, drawn by its kind. Returns true when the player changed it.
local function sheet_field(rule, f, tag)
    local g = imgui()
    local key, kind, choice = f[1], f[2], f[3]
    local v = rule[key]
    local id = '##sh-' .. tag .. key
    local changed = false
    g.Text(key)
    same(s(6))
    if kind == 'bool' then
        local on = { v == true }
        if g.Checkbox(id, on) then
            if on[1] then rule[key] = true elseif key == 'Enabled' then rule[key] = false else rule[key] = nil end
            changed = true
        end
    elseif kind == 'pick' then
        local values = { '' }
        for _, c in ipairs(K.CHOICES[choice] or {}) do values[#values + 1] = c end
        local found = false
        for _, c in ipairs(values) do if c == v then found = true end end
        if v ~= nil and not found then values[#values + 1] = v end
        width(s(200))
        local nv = combo(id, v or '', values, function(x) return x == '' and '(not set)' or x end)
        if nv ~= (v or '') then
            rule[key] = nv ~= '' and nv or nil
            changed = true
        end
    elseif kind == 'num' then
        width(s(90))
        local shown = v ~= nil and tostring(v) or ''
        local typed = text_field(id, shown, 12)
        if typed ~= shown then
            local n = tonumber(typed)
            if typed == '' then rule[key] = nil; changed = true
            elseif n then rule[key] = n; changed = true end
        end
    elseif kind == 'list' or kind == 'multi' then
        -- a list of words or numbers (a number stays a number). 'multi': one word, or a list when there is more than one
        local list = type(v) == 'table' and v or nil
        if kind == 'multi' and list == nil then
            width(s(260))
            local shown = v ~= nil and tostring(v) or ''
            local typed = text_field(id, shown, 120)
            if typed ~= shown then
                rule[key] = typed ~= '' and typed or nil
                changed = true
            end

            same(s(4))
            if v ~= nil and button('+ more' .. id .. 'more') then
                rule[key] = { v, '' }
                changed = true
            end
        else
            if list == nil and v ~= nil then list = { v } end
            g.NewLine()
            for i = 1, (list and #list or 0) do
                width(s(220))
                local was = list[i]
                local typed = text_field(id .. i, tostring(was), 48)
                if typed ~= tostring(was) then
                    list[i] = (type(was) == 'number' and tonumber(typed)) or typed
                    rule[key] = list
                    changed = true
                end

                same(s(4))
                if button('X' .. id .. 'x' .. i) then
                    table.remove(list, i)
                    rule[key] = #list > 0 and list or nil
                    changed = true
                    break
                end
            end

            if button('+ ' .. key .. id .. 'add') then
                list = list or {}
                list[#list + 1] = ''
                rule[key] = list
                changed = true
            end
        end
    elseif kind == 'map' then
        -- name -> name pairs (for MissingBuffByAction: the buff each action gives), every pair editable
        local map = type(v) == 'table' and v or nil
        g.NewLine()
        local keys = {}
        for a in pairs(map or {}) do keys[#keys + 1] = a end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        for i, a in ipairs(keys) do
            g.Text(tostring(a))
            same(s(6))
            width(s(200))
            local was = map[a]
            local typed = text_field(id .. i, tostring(was), 48)
            if typed ~= tostring(was) then
                map[a] = (type(was) == 'number' and tonumber(typed)) or typed
                changed = true
            end

            same(s(4))
            if button('X' .. id .. 'x' .. i) then
                map[a] = nil
                if next(map) == nil then rule[key] = nil end
                changed = true
                break
            end
        end

        local add = S.sheet.addKey or { '', '' }
        S.sheet.addKey = add
        width(s(160))
        add[1] = text_field(id .. 'newk', add[1], 48)
        same(s(4))
        width(s(160))
        add[2] = text_field(id .. 'newv', add[2], 48)
        same(s(4))
        if button('+ add' .. id .. 'addpair') and add[1] ~= '' then
            map = map or {}
            map[add[1]] = add[2]
            rule[key] = map
            S.sheet.addKey = nil
            changed = true
        end
    else
        width(s(260))
        local shown = type(v) == 'table' and '(table)' or (v ~= nil and tostring(v) or '')
        local typed = text_field(id, shown, 120)
        if typed ~= shown and type(v) ~= 'table' then
            rule[key] = typed ~= '' and typed or nil
            changed = true
        end
    end

    return changed
end

local SIMPLE = { Enabled = true, Label = true, Action = true, Actions = true, Target = true, Combat = true }

-- the parts of a sheet that are not rules: on/off, version, Blue Magic set, weapon skills (every other key is shown as it is)
-- the chosen gambit of your character, with its settings (the same fields the job sheet holds). Field edits wait for Save changes;
-- ON / OFF and the arrows in the list save at once.
PC.rule_editor = function(job, sheet)
    local sh = S.sheet
    local list = K.rules(sheet)
    local i = S.pcSel
    local rule = i and list[i]
    if not rule then
        note('Click a gambit to see its settings. Activate Gambit List (above the list) switches the gambits of a level on; Deactivate Gambit List switches them off.')
        return
    end

    heading(string.format('Gambit %d: %s -> %s', i, PC.cond(rule, job), PC.act(rule)))
    local okS, sentence = pcall(K.sentence, rule, job)
    if okS and sentence then wrapped(M.theme.text, sentence) end
    if button((S.advanced and 'Detailed' or 'Simple') .. '##gr-pc-mode', s(90)) then S.advanced = not S.advanced end
    tooltip(S.advanced and 'Detailed shows every setting of this gambit. Click for Simple.' or 'Simple shows the main settings. Click for Detailed.')
    if sh.dirty[job] then
        same()
        local save = false
        with_colors({ { 'ImGuiCol_Button', M.theme.goGold }, { 'ImGuiCol_Text', M.theme.goText } }, function()
            save = button('Save changes *##gr-pc-save', s(130))
        end)
        if save then
            sheet.Enabled = true
            if M.sheet_save(job) then say(string.format('Gambit %d saved: your character uses it at once.', i), true) end
        end

        same()
        if button('Undo##gr-pc-undo', s(60)) then
            M.sheet_load()
            say('Changes dropped: your ' .. job .. ' Gambit List was read again from disk.', true)
            return
        end
    end

    local changed = false
    for _, grp in ipairs(K.FIELDS) do
        local shownHeader = false
        for _, f in ipairs(grp[2]) do
            if f[1] ~= 'Enabled' and (S.advanced or SIMPLE[f[1]]) then
                if not shownHeader then
                    shownHeader = true
                    colored(M.theme.secondary, grp[1])
                end

                if sheet_field(rule, f, 'pc' .. job .. i) then changed = true end
            end
        end
    end

    if changed then sh.dirty[job] = true end
end

local function sheet_top_panel(job)
    local sh = S.sheet
    local sheet = sh.jobs[job]
    local g = imgui()
    heading(job .. ' Gambit List settings')
    wrapped(M.theme.text, 'The whole ' .. job .. ' Gambit List is ' .. (sheet.Enabled == false and 'OFF' or 'ON') .. '. These lines sit beside the gambits.')
    local changed = false
    local on = { sheet.Enabled ~= false }
    if g.Checkbox('Gambit List on##sh-top-on-' .. job, on) then
        sheet.Enabled = on[1]
        changed = true
    end

    -- Your gambit level: the Beginner / Intermediate / Advanced presets for you are these same rules switched on by their Layer.
    -- Pressing a level turns the matching rules ON and the rest OFF in this sheet; Save writes it, and that is what you play with.
    do
        local TIER_OF = { critical_job_mechanics = 1, weapon_skill = 1, emergency_survival = 1, emergency_healing = 1,
            buff_maintenance = 2, status_removal = 2, raise = 2, job_specific_actions = 2, debuffs = 3, offensive_magic = 3 }
        local rules = K.rules(sheet)
        local function matches(t)
            for _, r in ipairs(rules) do
                if (r.Enabled ~= false) ~= ((TIER_OF[r.Layer or ''] or 3) <= t) then return false end
            end
            return true
        end

        local active = 'Custom (your own mix of gambits)'
        for t, name in ipairs({ 'Starter', 'Standard', 'Full' }) do
            if matches(t) then active = name break end
        end

        local onCount = 0
        for _, r in ipairs(rules) do if r.Enabled ~= false then onCount = onCount + 1 end end
        g.Dummy({ 1, s(6) })
        heading('Your gambit level')
        wrapped(M.theme.text, string.format('Active now: %s  (%d of %d gambits on). Pick a level, then press Save.', active, onCount, #rules))
        for t, name in ipairs({ 'Starter', 'Standard', 'Full' }) do
            if t > 1 then same() end
            if button(name .. '##sh-lvl-' .. job .. t) then
                for _, r in ipairs(rules) do r.Enabled = (TIER_OF[r.Layer or ''] or 3) <= t end
                changed = true
            end
        end

        tooltip('Starter: core, emergency and weapon skills. Standard: adds buffs, status removal, raise, job actions. Full: adds debuffs and attack magic.')
        g.Dummy({ 1, s(6) })
    end

    note('Job: ' .. tostring(sheet.Job) .. '    Version: ' .. tostring(sheet.Version) .. '   (set by the addon, not edited here)')
    local fake = { BlueSet = sheet.BlueSet, WeaponSkills = sheet.WeaponSkills }
    for _, f in ipairs({ { 'BlueSet', 'list' }, { 'WeaponSkills', 'list' } }) do
        if sheet_field(fake, f, 'top' .. job) then
            sheet[f[1]] = fake[f[1]] or {}
            changed = true
        end
    end

    if S.advanced then
        local shown = { Rules = true, Enabled = true, Version = true, Job = true, BlueSet = true, WeaponSkills = true }
        for k, v in pairs(sheet) do
            if not shown[k] then note(tostring(k) .. ' = ' .. (type(v) == 'table' and '(table)' or tostring(v)) .. '   (kept as it is)') end
        end
    end

    if changed then sh.dirty[job] = true end
end

local function sheet_rule_panel(job, index)
    local sh = S.sheet
    local sheet = sh.jobs[job]
    if index == 0 then
        return sheet_top_panel(job)
    end

    local rules = K.rules(sheet)
    local rule = rules[index]
    if not rule then
        note('Pick a gambit on the left.')
        return
    end

    heading(string.format('%s gambit %d: %s', job, index, rule.Label or rule.Id or ''))
    wrapped(M.theme.text, K.sentence(rule, job))
    if not S.advanced then
        note('Simple view: the main choices only. Press Detailed (next to Export) to open every setting of this gambit.')
    end

    local changed = false
    if button('Up##sh-up') and index > 1 then
        rules[index], rules[index - 1] = rules[index - 1], rules[index]
        K.set_rules(sheet, rules)
        sh.sel = { job = job, index = index - 1 }
        changed = true
    end

    same()
    if button('Down##sh-down') and index < #rules then
        rules[index], rules[index + 1] = rules[index + 1], rules[index]
        K.set_rules(sheet, rules)
        sh.sel = { job = job, index = index + 1 }
        changed = true
    end

    same()
    if button('Copy##sh-copy') then
        local c = {}
        for k, v in pairs(rule) do
            if type(v) == 'table' then
                local t = {}
                for a, b in pairs(v) do t[a] = b end
                c[k] = t
            else
                c[k] = v
            end
        end

        c.Id = (rule.Id or 'rule') .. '-copy'
        table.insert(rules, index + 1, c)
        K.set_rules(sheet, rules)
        sh.sel = { job = job, index = index + 1 }
        changed = true
    end

    same()
    if button('Delete##sh-del') then
        table.remove(rules, index)
        K.set_rules(sheet, rules)
        sh.sel = { job = job, index = math.max(1, index - 1) }
        changed = true
    end

    for _, grp in ipairs(K.FIELDS) do
        local shownHeader = false
        for _, f in ipairs(grp[2]) do
            if S.advanced or SIMPLE[f[1]] then
                if not shownHeader then
                    shownHeader = true
                    colored(M.theme.secondary, grp[1])
                end

                if sheet_field(rule, f, job .. index) then changed = true end
            end
        end
    end

    if S.advanced then
        local extra = K.extras(rule)
        if #extra > 0 then
            colored(M.theme.secondary, 'Other fields in this gambit (kept as they are)')
            for _, k in ipairs(extra) do
                local v = rule[k]
                note(k .. ' = ' .. (type(v) == 'table' and ('{' .. #v .. ' entries}') or tostring(v)))
            end
        end
    end

    if changed then sh.dirty[job] = true end
end

local function sheet_left(height)
    local g = imgui()
    local sh = S.sheet
    local tree = K.tree(sh.jobs, level_lookup)
    child('##sh-tree', { 0, height }, function()
        local function header(key, text)
            local open = sh.open[key]
            if g.Selectable((open and '[-] ' or '[+] ') .. text .. '##sh-h-' .. key, false) then
                sh.open[key] = not open
            end

            return sh.open[key]
        end

        local function rule_row(item, suffix)
            local sel = sh.sel and sh.sel.job == item.job and sh.sel.index == item.index
            local title = sheet_rule_title(item.rule, item.index) .. (suffix or '')
            if g.Selectable('    ' .. title .. '##sh-r-' .. item.job .. item.index, sel) then
                sh.sel = { job = item.job, index = item.index }
            end
        end

        if header('general', 'GENERAL  (shared options and gambits every job has)') then
            if sh.settings then
                if g.Selectable('    Shared options (settings.lua)##sh-settings', sh.sel and sh.sel.job == '*settings') then
                    sh.sel = { job = '*settings', index = 0 }
                end
            end

            for _, item in ipairs(tree.general) do rule_row(item, '   [' .. item.job .. ']') end
        end

        g.Separator()
        -- your job first, then the jobs in your squad, then every other job
        local youJob, squadJobs = nil, {}
        local youSub
        for _, m in ipairs(S.mates or {}) do
            if m.slot == 0 then youJob, youSub = m.job, m.sub else
                squadJobs[m.job] = true
                if m.sub then squadJobs[m.sub] = true end
            end
        end

        local ordered, seen = {}, {}
        local function add(node, tag)
            if node and not seen[node.job] then
                seen[node.job] = true
                ordered[#ordered + 1] = { node = node, tag = tag }
            end
        end

        for _, node in ipairs(tree.jobs) do if node.job == youJob then add(node, '(PC) YOU') end end
        for _, node in ipairs(tree.jobs) do if node.job == youSub then add(node, '(PC) YOUR SUB') end end
        for _, node in ipairs(tree.jobs) do if squadJobs[node.job] then add(node, '(SQ) SQUAD') end end
        for _, node in ipairs(tree.jobs) do add(node, nil) end
        if youJob and S.openedYouJob ~= youJob then
            S.openedYouJob = youJob
            sh.open['job-' .. youJob] = true
        end

        for _, entry in ipairs(ordered) do
            local node = entry.node
            local count = 0
            for b = 1, 4 do count = count + #node.bands[b] end
            local mark = sh.dirty[node.job] and ' *' or ''
            local who = entry.tag and ('[' .. entry.tag .. ']  ') or ''
            if header('job-' .. node.job, who .. node.job .. '  (' .. count .. ' job Gambit List)' .. mark) then
                if g.Selectable('    Gambit List settings: on/off, Blue Magic set, weapon skills##sh-top-' .. node.job, sh.sel and sh.sel.job == node.job and sh.sel.index == 0) then
                    sh.sel = { job = node.job, index = 0 }
                end

                local bandNames = { K.BANDS[1].name, K.BANDS[2].name, K.BANDS[3].name, 'Level not listed' }
                for b = 1, 4 do
                    if #node.bands[b] > 0 then
                        colored(M.theme.secondary, '    ' .. bandNames[b])
                        for _, item in ipairs(node.bands[b]) do
                            rule_row(item, item.level and ('   lv ' .. item.level) or '')
                        end
                    end
                end
            end
        end
    end)
end

local function sheet_settings_panel()
    local sh = S.sheet
    local g = imgui()
    heading('Shared options (settings.lua)')
    note('Used by every Gambit List. Numbers and on/off only.')
    local keys = {}
    for k in pairs(sh.settings) do keys[#keys + 1] = k end
    table.sort(keys)
    for _, k in ipairs(keys) do
        local v = sh.settings[k]
        if type(v) == 'boolean' then
            local on = { v }
            if g.Checkbox(k .. '##sh-set-' .. k, on) then
                sh.settings[k] = on[1]
                sh.dirty['*settings'] = true
            end
        elseif type(v) == 'number' then
            g.Text(k)
            same(s(6))
            width(s(100))
            local typed = text_field('##sh-set-' .. k, tostring(v), 12)
            if typed ~= tostring(v) and tonumber(typed) then
                sh.settings[k] = tonumber(typed)
                sh.dirty['*settings'] = true
            end
        else
            note(k .. ' = ' .. tostring(v))
        end
    end
end

-- the whole view of YOUR sheets (left tree, right rule); returns false when it cannot be drawn
function M.sheet_view(panelH)
    if not S.sheet or not S.sheet.loaded then
        M.sheet_load()
    end

    local sh = S.sheet
    if not K or not sh.loaded then
        wrapped(M.theme.bad, 'The Gambit Lists could not be read. Press Try again; if it keeps failing, reinstall Gambits from the launcher.')
        if button('Try again##sh-retry') then S.sheet = nil end
        return
    end

    if button('Reload from disk##sh-reload') then
        M.sheet_load()
        say('Gambit Lists read again from disk.', true)
    end

    same()
    local cur = sh.sel and sh.sel.job
    if cur and sh.dirty[cur] then
        if button('Save ' .. (cur == '*settings' and 'options' or (cur .. ' Gambit List')) .. '##sh-save') then
            M.sheet_save(cur)
        end

        tooltip('Writes the real file in config/addons/Gambits. The old one is kept as .bak.')
    else
        note(cur and 'No changes to save.' or 'Pick a gambit.')
    end

    for _, job in ipairs(JOB_CODES) do
        if sh.dirty[job] and job ~= cur then
            same()
            if button('Save ' .. job .. '##sh-save-' .. job) then M.sheet_save(job) end
        end
    end

    local h = math.max(s(120), panelH - s(40))
    local leftW = math.floor(math.max(s(240), math.min(available() * 0.40, available() - s(300))))
    child('##sh-left', { leftW, h }, function() sheet_left(h - s(8)) end)
    same()
    child('##sh-right', { 0, h }, function()
        if sh.sel and sh.sel.job == '*settings' then
            sheet_settings_panel()
        elseif sh.sel then
            sheet_rule_panel(sh.sel.job, sh.sel.index)
        else
            note('Pick a gambit on the left to see every field of it.')
        end
    end)
end


-- Export / Import / theme buttons: always on screen
-- the window was just opened: ask the engine once (no polling; Refresh and the window's own commands ask again)
function M.on_open()
    S.rosterAt = nil -- the local roster is built again at once (party memory, nothing sent)
    if M.gown then pcall(M.gown.on_open) end
    -- reopen: each mate's saved file is read back again (unless it has changes not saved yet), so the window shows what was saved and
    -- the state line compares the file's revision with the engine's
    for k in pairs(S.engRead or {}) do
        local e = S.engEdits and S.engEdits[k]
        if not (e and e._dirty) then S.engRead[k] = nil end
    end
    S.engCtx = nil
end

local OWNER_TEXT = { [0] = 'Squads (the built-in squad AI)', [1] = 'Gambits', [2] = 'Gambits, Stopped' }
local ENGINE_TIERS = { { 'beginner', 'Starter' }, { 'intermediate', 'Standard' }, { 'advanced', 'Full' } }   -- [2] = what the player reads; the data keys stay

-- Phase 2: the engine's rows for one mate (fed by [gown-status] / [gown-row]); every click sends one '!gown ' string
local function engine_panel(mate)
    local g = imgui()
    local t = M.theme
    local Gw = M.gown
    heading('Gambits engine: ' .. tostring(mate.name))
    if not Gw then
        note('The engine module is not loaded.')
        return
    end

    if (mate.slot or 0) == 0 then
        wrapped(t.secondary, 'Your own character plays from the Gambit List (the Gambit Lists list). Pick a squad mate to see the engine rows.')
        return
    end

    local slot = mate.slot
    local st = Gw.state(slot)
    local known = st ~= nil and st.known == true
    local owner = known and st.owner or nil
    if owner == 1 or owner == 2 then
        colored(t.gold, '[GambitsRevamped]  ' .. tostring(st.job or mate.job) .. '  ' .. tostring(M.Rv and M.Rv.tier_label(st.tier) or st.tier or '-') .. '  ' .. (OWNER_TEXT[owner] or '')
            .. (st.lit and '  (Active)' or '  (Ready)'))
    elseif known then
        wrapped(t.secondary, mate.name .. ' belongs to ' .. (OWNER_TEXT[owner] or 'Squads') .. ' right now. Pick a level to hand ' .. mate.name .. ' to Gambits.')
    else
        wrapped(t.secondary, 'No answer from the engine yet. Press Refresh engine, or pick a level (needs the Gambits engine on the server).')
    end

    local age = Gw.age(slot)
    if age then note(string.format('status %d s ago (asked when the window opened, on Refresh, and after your own clicks)', math.floor(age))) end
    if st and st.error then
        colored(t.bad, 'engine: ' .. tostring(st.error.reason or st.error.cmd or 'error'))
    end

    local current = st and tostring(st.tier or ''):lower() or ''
    for i, tier in ipairs(ENGINE_TIERS) do
        local label = tier[2] .. '##gr-eng-tier-' .. tier[1]
        local lit = known and owner == 1 and current == tier[1]
        with_colors(lit and { { 'ImGuiCol_Button', t.tabSel } } or {}, function()
            if button(label) then Gw.load(slot, tier[1]) end
        end)
        tooltip('Hand ' .. mate.name .. ' to Gambits with the ' .. tier[2] .. ' rows.')
        if i < #ENGINE_TIERS then same_if_fits(s(120)) end
    end

    if button('Stop##gr-eng-stop') then Gw.stop(slot) end
    tooltip('Gambits lets go of ' .. mate.name .. ': back to the built-in squad AI.')
    same_if_fits(s(70))
    if button('Hold##gr-eng-hold') then Gw.hold(slot) end
    tooltip(mate.name .. ' stays with Gambits but does nothing.')
    same_if_fits(s(150))
    if button('Refresh engine##gr-eng-refresh') then Gw.refresh() end
    tooltip('Ask the engine for the rows now.')
    g.Separator()

    if owner ~= 1 and owner ~= 2 then return end
    local rows = st.rows or {}
    if #rows == 0 then
        note('The engine has not sent rows for ' .. mate.name .. ' yet.')
        return
    end

    child('##gr-eng-rows', { 0, math.max(s(80), available_h() - s(8)) }, function()
        for _, r in ipairs(rows) do
            local on = r.on == true
            with_colors({ { 'ImGuiCol_Button', on and t.ally or t.idle } }, function()
                if button((on and 'ON' or 'OFF') .. '##gr-eng-row-' .. tostring(r.id), s(46)) then Gw.row(slot, r.id, not on) end
            end)
            tooltip('Send: !gown row ' .. slot .. ' ' .. tostring(r.id) .. ' ' .. (on and 'off' or 'on'))
            same()
            local label = tostring(r.id):gsub('_', ' ')
            local extra = {}
            if r.shared then extra[#extra + 1] = 'shared' end
            if (r.minLevel or 1) > 1 then extra[#extra + 1] = 'lv ' .. r.minLevel end
            if (r.ready_in or 0) > 0 then extra[#extra + 1] = 'ready in ' .. r.ready_in .. ' s' end
            if r.needs then extra[#extra + 1] = 'needs: ' .. r.needs .. ' in your inventory' end
            colored(on and t.text or t.muted, (r.order and r.order > 0 and (r.order .. '  ') or '') .. label
                .. (#extra > 0 and ('   (' .. table.concat(extra, ', ') .. ')') or ''))
        end
    end)
end

-- a short labelled section of the Options menu: a rule, then the name in the muted colour
function M.opt_section(title)
    M.kit.toolbar.section(U0, M.theme, title)
end

-- The server's Mate owner and Squads action switches are distinct. Neither
-- reads the original client add-on, and neither changes a list by browsing.
-- (Mate control is gone: mates go to Revamped on Activate and back with Stop all / Dismiss all; Squad actions is under Pause)
function M.squad_options() end

-- Options > Revamped overrides: one row per switch (Bard song radius, Raise grace and safe spot, Mate gear swap, Gear wrappers). The engine keeps the choice per
-- player; this only draws what it answered (api.gown.override_on) and sends a change (api.gown.set_override). ON by default; each one does nothing for a mate
-- until she is Active, so the state line says which of the three cases it is.
function M.opt_overrides()
    local g, gown = imgui(), M.gown
    if g == nil or gown == nil or gown.OVERRIDES == nil then return end
    M.opt_section('Revamped overrides')
    for _, ov in ipairs(gown.OVERRIDES) do
        local on = { gown.override_on(ov.key) }
        if g.Checkbox(ov.label, on) and gown.set_override then gown.set_override(ov.key, on[1] == true) end
        tooltip(ov.text)
        if g.PushTextWrapPos then g.PushTextWrapPos(0) end
        colored(M.theme.secondary, ov.text)
        colored(M.theme.muted or M.theme.secondary, gown.override_state(ov.key))
        if g.PopTextWrapPos then g.PopTextWrapPos() end
    end
end

local function toolbar_items(mate)
    local g = imgui()
    heading('Options')   -- every screen has a title; the sections below keep their own rules
    local function file_list(files, empty, pick)
        if #files == 0 then
            note(empty)
        end

        for _, file in ipairs(files) do
            if option_row(file, false, math.max(s(160), available()), s(24), 'f' .. file) then
                pick(file)
            end
        end
    end

    -- Squad: ask again
    M.opt_section('Squad')
    if button('Refresh##gr-refresh') then
        M.load_mates()
        if M.gown then pcall(M.gown.refresh) end
    end
    tooltip(M.gsq_on() and 'Ask the server again for your squad and its Gambit Lists.'
        or 'Ask the Gambits engine again for every mate (one !gown status line, and one for you).')
    M.squad_options()
    -- KO (under Squad): "Add as a gambit" for the selected mate
    local koMate = M.find_mate(S.mates, S.mateSlot)
    local koSt = koMate ~= nil and M.gown ~= nil and M.gown.state(koMate.slot) or nil
    local koOwned = koSt ~= nil and koSt.known == true and (koSt.owner == 1 or koSt.owner == 2)
    for _, sw in ipairs(M.KO_SWITCHES) do
        local ticked = { koMate ~= nil and M.ko_ticked(koMate.slot, sw.key) or false }
        local usable = koMate ~= nil and koOwned
        local grey = not usable and not ticked[1] and g.BeginDisabled ~= nil and g.EndDisabled ~= nil
        if grey then g.BeginDisabled(true) end
        if g.Checkbox(sw.label .. '##gr-ko-add-' .. sw.key, ticked) and koMate ~= nil then
            local ok, why = M.ko_gambit(koMate, sw.key, ticked[1] == true)
            if not ok then say('KO: nothing changed (' .. tostring(why) .. ')', false) end
        end
        if grey then g.EndDisabled() end
        tooltip(usable and sw.addTip or 'Select a mate that Gambits runs: the line goes into her Gambit List.')
    end
    -- Look: theme, text size, row density, motion
    M.opt_section('Look')
    label_text('Theme')
    same()
    width(s(130))
    local theme = combo('##gr-theme', M.themeName, M.THEME_ORDER, function(v) return M.THEME_NAMES[v] or v end)
    if theme ~= M.themeName then
        M.set_theme(theme)
        if api.on_theme then
            api.on_theme(theme)
        end
    end

    same_if_fits(s(120))
    if button('Import theme##gr-theme-import') then
        S.themeImportOpen, S.importOpen = not S.themeImportOpen, false
        S.themeFiles = M.list_theme_files()
    end

    tooltip('Pick a theme file from config/addons/GambitsRevamped/exports/themes/ and switch to it.')
    if api.get_scale and api.set_scale then
        local scale = api.get_scale()
        same_if_fits(s(150))
        label_text('Size')
        same()
        if button('-##gr-scale-down') and scale > 70 then api.set_scale(scale - 10) end
        tooltip('Smaller text and controls (70-200 %).')
        same(s(4))
        if button(string.format('%d%%##gr-scale-reset', scale)) then api.set_scale(100) end
        tooltip('Back to 100 %.')
        same(s(4))
        if button('+##gr-scale-up') and scale < 200 then api.set_scale(scale + 10) end
        tooltip('Larger text and controls (70-200 %).')
    end

    if M.density_picker then pcall(M.density_picker, '##gr-opt-density') end
    local box = { M.reduceMotion == true }
    if g.Checkbox('Reduce motion##gr-reduce', box) then
        M.reduceMotion = box[1] == true
        if api.set_reduce_motion then api.set_reduce_motion(box[1] == true) end   -- saved: it is still on after a reload
    end
    tooltip('Everything moves at once, without sliding or fading. Saved.')
    local atc = { api.at_chat == nil or api.at_chat() == true }
    if g.Checkbox('Auto-translate in bot chat##gr-at-chat', atc) then
        if api.set_at_chat then api.set_at_chat(atc[1] == true) end
    end
    tooltip('Spell, ability, weapon skill, item and place names in the chat lines of other characters show as auto-translate phrases, while a mate is Active. Only changes what you see; the server sends plain text. Saved.')
    local btn = { M.button_on() }
    if g.Checkbox('Gambits button##gr-button', btn) then M.set_button(btn[1] == true, M.button_stays()) end
    tooltip('A small Gambits button on the screen that opens this window (drag it; it snaps to the screen edges and the other small buttons). Also /gambit button on|off.')
    if M.button_on() then
        local stay = { M.button_stays() }
        if g.Checkbox('Keep it while this window is open##gr-button-stay', stay) then M.set_button(true, stay[1] == true) end
        tooltip('Off: the button hides while this window is open and comes back when you close it.')
    end
    if S.themeImportOpen then
        child('##gr-theme-list', { 0, math.min(s(150), s(30) + #(S.themeFiles or {}) * s(26)) }, function()
            file_list(S.themeFiles or {}, 'No theme files in exports/themes/ yet. Use Export theme, or copy a file in.', function(file)
                local key, why = M.import_theme(file)
                if key then
                    S.themeImportOpen = false
                else
                    say('Theme import failed: ' .. tostring(why) .. '. Pick another file from the list.', false)
                end
            end)
        end)
    end
    pcall(M.opt_overrides)
    -- Lists: share them, and the older server editor
    M.opt_section('Lists')
    if button('Export gambits##gr-export-top') then
        local path, file = M.export_draft(S.draft, mate and mate.job)
        if path then
            say('Exported to ' .. path)
        else
            say('Export failed: ' .. tostring(file) .. '. ' .. (S.draft == nil and 'Open or create a Gambit List first, then press Export again.' or 'Pick a Gambit List with gambits in it, then press Export again.'), false)
        end
    end

    tooltip('Write the open Gambit List as a Lua file (config/addons/GambitsRevamped/exports/) to share or Import again.')
    same_if_fits(s(130))
    if button('Import gambits##gr-import-top') then
        S.importOpen, S.themeImportOpen = not S.importOpen, false
        pcall(M.write_template)
        S.exportFiles = M.list_exports()
    end

    tooltip('Load a Gambit List from a Lua file in the exports folder as a new draft' .. (mate and (' for ' .. mate.name) or '') .. '.')
    -- the old Squad Rule Set editor: off by default; on = one '!gsq hello' probe, and !gsq only if the server answers it
    local gsq = { M.gsq_enabled() }
    if g.Checkbox('Enable Squad Gambit Lists##gr-gsq', gsq) then M.set_gsq(gsq[1] == true) end
    tooltip('The older Squad Gambit List editor (needs gambits_squad.lua on the server). Off: nothing is sent to !gsq.')
    if S.importOpen then
        child('##gr-imp-list', { 0, math.min(s(150), s(30) + #(S.exportFiles or {}) * s(26)) }, function()
            file_list(S.exportFiles or {}, 'No Gambit List files in the exports folder yet. Use Export gambits, or copy a file in.', function(file)
                local d, why = M.import_file(file, mate and mate.job)
                if d then
                    S.importOpen = false
                else
                    say('Import failed: ' .. tostring(why) .. '. Pick another file from the list.', false)
                end
            end)
        end)
    end

    -- Experimental: off in this release
    M.opt_section('Experimental')
    local gear = { M.gear_enabled() }
    if g.Checkbox('Gear Gambits##gr-gear-flag', gear) then M.set_gear(gear[1] == true) end
    tooltip('Gear Gambits: your gear as Gambit lines (precast, midcast, aftercast, idle, engaged). Off until you turn it on, for each character. When on, your actions are held for a moment so the right gear goes on first.')

    -- Debug: only with the server part on
    if M.gsq_on() then
        M.opt_section('Debug')
        if button('Ping##gr-ping') then M.ping(10) end
        tooltip('Measure 10 round trips to the server (and whether the game refused any line).')
    end

    -- Quick Check is local and opt-in: a concise no-write probe, never an action
    -- or a success/landing claim. Failure details stay in memory until this UI closes.
    M.opt_section('Quick Check')
    if type(M.quick_check) == 'function' then
        if button('Run local Quick Check##gr-quick-check') then
            local ok, report = pcall(M.quick_check)
            if ok and type(report) == 'table' then
                S.quickCheck, S.quickCheckDetails = report, false
            else
                S.quickCheck = { feature = 'Quick Check', target = 'local client', owner = 'Gambits Revamped client',
                    evaluated = 'FAILED', dispatched = 'NOT_DISPATCHED', observed_landed = 'UNKNOWN',
                    reason = 'Quick Check could not start locally; no command was sent.', detail = 'checker_failed' }
                S.quickCheckDetails = false
            end
        end
        tooltip('Evaluate one local preview boundary and its direct dependency facts. It never saves, activates, sends a command, uploads, or reports telemetry.')
        local q = S.quickCheck
        if q then
            note('Feature: ' .. tostring(q.feature) .. ' | Target: ' .. tostring(q.target) .. ' | Owner: ' .. tostring(q.owner))
            note('Evaluated: ' .. tostring(q.evaluated) .. ' | Dispatched: ' .. tostring(q.dispatched) .. ' | Observed landed: ' .. tostring(q.observed_landed))
            note(tostring(q.reason))
            if q.evaluated == 'FAILED' or q.evaluated == 'BLOCKED' or q.evaluated == 'UNKNOWN' then
                if button((S.quickCheckDetails and 'Hide local detail' or 'Show local detail') .. '##gr-quick-check-detail') then
                    S.quickCheckDetails = not S.quickCheckDetails
                end
                tooltip('Shows the sanitized local result code. No file, ticket, or network export is made.')
                if S.quickCheckDetails then note('Detail: ' .. tostring(q.detail or 'local_result')) end
            end
        end
    else
        note('Quick Check is unavailable in this build.')
    end

    -- Debug report: one text file for when a gambit did not fire; read only, nothing is sent
    if M.debug_report then
        M.opt_section('Debug report')
        if button('Debug report##gr-debug-report') then pcall(M.debug_report) end
        tooltip('Writes ONE text file, debug_report_<date>-<time>.txt, in config/addons/GambitsRevamped/ and prints its path in chat: the add-on version and files, each mate\'s gate state and why a gambit may not have fired, the last server lines and the add-on log. Character names only, no account name or sign-in details. Nothing is sent from the game: you choose whether to send the file. Same as /gambit debug.')
        note('Use it when a gambit did not fire. The file stays on your PC until you send it.')
        local st = M.debug_report_state and M.debug_report_state() or nil
        if st then note(st) end
    end
    M.opt_section('About')
    if M.ticket_open then
        if button('Report a problem##gr-ticket') then pcall(M.ticket_open) end
        tooltip('Opens a pre-filled GitHub page in your browser (add-on version, your job and level, the zone). Nothing is sent from the game: you press Submit on GitHub yourself.')
    end
    note(string.format('About: GambitsRevamped %s, editor %s', tostring(addon and addon.version or '?'), tostring(M.VERSION)))
    if type(M.about_info) == 'function' then
        if button((S.aboutOpen and 'Hide About' or 'About Gambits Revamped') .. '##gr-about') then S.aboutOpen = not S.aboutOpen end
        tooltip('Version, credits, license and official links. Opening it reads nothing from the network and changes nothing.')
        if S.aboutOpen then
            local okI, a = pcall(M.about_info)
            if not okI or type(a) ~= 'table' then a = { installed_version = 'Unknown', installed_build = 'Unknown', credits = {}, links = {} } end
            note('Installed: ' .. tostring(a.installed_version) .. ' | Build: ' .. tostring(a.installed_build))
            if a.latest_published then note('Latest published test: ' .. tostring(a.latest_published)) end
            if a.author then note('Author: ' .. tostring(a.author)) end
            if a.license then note('License: ' .. tostring(a.license)) end
            for _, line in ipairs(a.credits or {}) do note(tostring(line)) end
            if a.support then note(tostring(a.support)) end
            if type(M.about_open) == 'function' then
                for _, link in ipairs(M.about_links or {}) do
                    if button(tostring(link.label) .. '##gr-about-' .. tostring(link.id)) then pcall(M.about_open, link.id) end
                    tooltip('Opens ' .. tostring(link.url) .. ' in your browser. Only when you press this.')
                end
            end
        end
    end
end

-- One small Options menu button holds everything that is not a daily control (FFXII keeps the screen clean), in short labelled sections:
-- Squad (Refresh), Look (Theme, Size, density, Reduce motion, the button), Lists (Export, Import, the older server editor), Experimental, Debug (Ping) and About; the same names and order as Squads (xk_ui_toolbar.ORDER).
local function toolbar(mate)
    -- the Options button and its popup are the shared kit's (xk_ui_toolbar.lua)
    M.kit.toolbar.draw(U0, {
        id = 'gr', tip = 'Mate control, Squad actions, Refresh, Theme, Size, Density, Reduce motion, Export and Import, Experimental, Ping. Grouped under Squad, Look, Lists, Experimental, Debug and About.',
        -- Only a mate can show engine_panel. Player and General have no alternate Rows view.
        extra = M.gown and mate and (mate.slot or 0) ~= 0 and not S.playerOpen and not S.generalOpen and function()
            same_if_fits(s(80))
            if button((S.engineOpen and 'Gambit Lists' or 'Gambit rows') .. '##gr-engine-toggle') then S.engineOpen = not S.engineOpen end
            tooltip(S.engineOpen and 'Back to the Gambit List editor.' or 'The Gambits engine: rows of the selected mate, levels, Stop.')
        end or nil,
        content = function() toolbar_items(mate) end,
    })
end

-- The job sheets are live: while the window is open, every few seconds the sheet of your character's main job is read again, and if the file changed
-- (a launcher edit, autobox, Activate from another window) the editor takes the new file at once, so what you see and what gets saved is the file on disk.
function M.sheet_poll()
    local tNow = os.clock()
    if S.sheetPollAt and tNow - S.sheetPollAt < 3 then return end
    S.sheetPollAt = tNow
    local sh = S.sheet
    if not (sh and sh.loaded and sh.root and sh.raw) then return end
    local job
    pcall(function()
        local p = AshitaCore:GetMemoryManager():GetPlayer()
        job = JOB_CODES[p:GetMainJob()]
    end)
    if not job or sh.dirty and sh.dirty[job] then return end
    local text = read_all(sh.root .. 'jobs/' .. job .. '.lua')
    if text and text ~= sh.raw[job] then pcall(M.sheet_load) end
end

-- the debug lines (build and font status under the window) show only while a debug setting is on: /gambit echo debug (this session only)
function M.debug_on()
    local ok, on = pcall(function() return M.debugFlag ~= nil and M.debugFlag() == true end)
    return ok and on == true
end

-- the height the footer needs below the two panels: the status message wrapped to the window (never cut), plus the debug lines when they show.
-- The panels take what is left, so nothing of this window is drawn past its own bottom edge.
-- the footer's message with a long file path shortened from the left (the file name is the part that matters)
function M.footer_message(text)
    local limit = math.max(s(120), ((U0.available and U0.available() or 0) - s(16)) * 0.9)
    return M.fit_message(M.readable(text), limit)
end

function M.footer_h()
    local text = S.progress or (S.message and M.footer_message(S.message))
    return M.kit.panes.footer_h(U0, text, M.debug_on() and 2 or 0)
end

-- the heights of the Gambit List column and the rule rows inside the two panes. The floors used to be fixed pixel numbers, taller than a short
-- window's panes (the rows and the list were cut at the bottom edge); now a floor never exceeds a share of the pane, so the content always fits
-- the room it has and the pane's own scroll bar covers the rest.
function M.pane_heights(panelH, sc)
    sc = sc or s
    local setsH = math.max(math.min(sc(80), math.floor(panelH * 0.4)), panelH - sc(210))
    local rulesH = math.max(math.min(sc(120), math.floor(panelH * 0.5)), math.floor((panelH - sc(120)) * 0.46))
    return math.min(setsH, panelH), math.min(rulesH, panelH)
end

local function draw_ffxii_screen()
    local g = imgui()
    if M.gambit_edit and M.gambit_edit.begin_frame then pcall(M.gambit_edit.begin_frame) end   -- window pos / focus for this frame (the lists are pinned to it)
    pcall(M.sheet_poll)
    if M.player then pcall(M.player.draw_entry) end   -- your own character, above the squad mates (gr_player.lua)
    pcall(party_strip)
    local mate = M.mate()   -- use the portrait picked this frame for both the toolbar and the editor
    toolbar(mate)
    g.Separator()
    desc_strip(mate)   -- the help bar sits right above the gambit area (the left list and the gambits it explains)

    local statusH = M.footer_h()
    if (S.playerOpen or (mate and (mate.slot or 0) == 0)) and M.player then   -- your character is always the Player view (one source of truth)
        pcall(M.player.draw_screen, math.max(s(24), available_h() - statusH))
        if M.gambit_edit then pcall(M.gambit_edit.panel_pass) end
    elseif mate == nil then
        wrapped(M.theme.secondary, M.no_mates() and 'No squad mates yet. Call your squad in Squads, then press Options and Refresh.' or 'Loading your squad...')
    else
        local total = available()
        local panelH = math.max(s(24), available_h() - statusH)   -- the panels give way before anything is drawn below the window
        local leftW = M.kit.panes.left_width(U0, total)
        local setsH, rulesH = M.pane_heights(panelH, s)
        -- the two panes are the shared kit's (xk_ui_panes.lua): the same split every window of the product draws
        M.kit.panes.split(U0, M.theme, {
            id = 'gr', height = panelH, left_w = leftW,
            before = function(x, y, w, h) if M.gambit_edit then M.gambit_edit.mark_left(x, y, w, h) end end,
            left = function()
                if M.gambit_edit and M.gambit_edit.left_hidden and M.gambit_edit.left_hidden() then
                    imgui().Dummy({ 1, 1 })   -- the condition list covers this column: nothing of it shows through
                elseif S.generalOpen then pcall(general_sets_panel) else sets_panel(mate, setsH) pcall(M.alliance_entry) end
            end,
            right = function()
                if S.generalOpen then general_panel() elseif S.engineOpen then engine_panel(mate) else tabbed_panel(mate, rulesH) end
            end,
        })
    end
    if M.gambit_edit then pcall(M.gambit_edit.panel_pass) end   -- the plain lists slide in over the left column / the right of the bars

    if S.progress then
        M.kit.panes.status(U0, M.theme, { kind = 'progress', text = S.progress })
    elseif S.message then
        M.kit.panes.status(U0, M.theme, { kind = S.messageWarn and 'warn' or (S.messageOk and 'ok' or 'bad'), text = M.footer_message(S.message) })
    end

    if M.debug_on() then
        note('Gambits build 20261121-0602 (PC gambits = Gambit List, level-aware Activate)')
        if M.fontStatus then
            local ok, text = pcall(M.fontStatus)
            if ok and text then
                note(text)
            end
        end
    end
end

-- The first-run question (gr_first_run.lua): drawn once, above the window, until the player answers. Yes picks the shipped default set and
-- activates nothing; No changes nothing. A missing module or an unreadable answer shows no card, so nothing is ever decided for the player.
function M.first_run_choose(choice)
    local fr = M.first_run
    if not fr then return false end
    local answer, effect = fr.decide(choice)
    if answer == '' then return false end
    if effect.tier then S.lastTier = effect.tier end   -- Activate Gambits Revamped uses it; nothing is sent here
    M.set_first_run_answer(answer)
    if effect.note then say(effect.note, 'warn') end
    return true
end

function M.first_run_card()
    local g = imgui()
    local fr = M.first_run
    if g == nil or not fr or not fr.should_ask(M.first_run_answer()) then return end
    heading(fr.TITLE)
    g.TextWrapped(fr.BODY)
    if button('Yes, choose the defaults##gr-firstrun-yes') then M.first_run_choose('yes') end
    tooltip('Chooses the shipped default gambits. Nothing is switched on until you press Activate Gambits Revamped.')
    same()
    if button('No thanks##gr-firstrun-no') then M.first_run_choose('no') end
    tooltip('Leaves everything as it is. You will not be asked again.')
end

function M.draw()
    local g = imgui()
    if g == nil then
        return
    end

    -- the keys (M.on_key) belong to this window only while it has the focus and no text field is being typed in
    local okF, foc = pcall(function() return g.IsWindowFocused and g.IsWindowFocused(rawget(_G, 'ImGuiFocusedFlags_RootAndChildWindows') or 3) end)
    S.winFocused = okF and foc == true
    local okT, typing = pcall(function() return g.GetIO and g.GetIO().WantTextInput end)
    S.textActive = okT and typing == true

    if S.server == nil and not S.refreshing then
        S.refreshing = true
        M.refresh()
    end

    if S.server == false and not M.gsq_enabled() then
        S.server, S.refreshing = nil, false -- never an error page for a module that is off
        return
    end

    if S.server == false then
        heading('Squad Gambit Lists')
        g.TextWrapped('The Squad editor needs the server update with !gsq (gambits_squad.lua version ' .. M.MIN_SERVER .. ')'
            .. (S.serverWhy and (': ' .. S.serverWhy) or '') .. '.')
        if button('Refresh##gr-refresh') then
            S.server = nil
            S.refreshing = false
            if M.gown then pcall(M.gown.refresh) end
        end

        tooltip('Ask the server again (and the Gambits engine for its status).')

        return
    end

    pcall(M.first_run_card)

    if M.theme.ffxii and not S.ffxiiScreenFailed then
        local ok, err = pcall(draw_ffxii_screen)
        if ok then
            return
        end

        S.ffxiiScreenFailed = true
        if M.report then pcall(M.report, 'ffxii screen', err) end
        say('The FFXII screen could not be drawn, so the plain layout is shown. Press Copy at the bottom of the window to copy the details.', false)
    end

    -- the header: squad mate, Refresh, Ping, theme and size (controls move to a new line when the window is narrow)
    local partyShown = M.theme.ffxii and not S.partyFailed
    if not partyShown then
    label_text('Squad mate')
    same()
    width(math.max(s(180), math.min(s(280), available() - s(10))))
    local labels, slots = {}, {}
    for _, m in ipairs(S.mates) do
        labels[m.slot] = string.format('%s  %s  %s %d%s%s', m.slot == 0 and 'PC ' or ('NPC ' .. m.slot), m.name, m.job, m.level,
            m.sub and (' / ' .. m.sub .. (m.subLevel and (' ' .. m.subLevel) or '')) or '', m.out and '' or '  (not summoned)')
        slots[#slots + 1] = m.slot
    end

    -- The player bar can open the PC while the previously chosen mate is still remembered.
    local current = S.playerOpen and 0 or S.mateSlot
    local picked = combo('##gr-mate', current, slots, function(v) return labels[v] or tostring(v) end)
    if picked ~= current then M.click_mate(picked) end
    end

    if partyShown then
        g.SameLine(0, s(6))
    else
        same_if_fits(s(70))
    end

    if button('Refresh##gr-refresh') then
        M.load_mates()
        if M.gown and not M.gsq_on() then pcall(M.gown.refresh) end
    end
    tooltip(M.gsq_on() and 'Ask the server again for your squad and its Gambit Lists.' or 'Ask the Gambits engine again for every mate.')
    same_if_fits(s(170))
    label_text('Theme')
    same()
    width(s(110))
    local theme = combo('##gr-theme', M.themeName, M.THEME_ORDER, function(v) return M.THEME_NAMES[v] or v end)
    if theme ~= M.themeName then
        M.set_theme(theme)
        if api.on_theme then
            api.on_theme(theme)
        end
    end

    if api.get_scale and api.set_scale then
        local scale = api.get_scale()
        same_if_fits(s(150))
        label_text('Size')
        same()
        if button('-##gr-scale-down') and scale > 70 then api.set_scale(scale - 10) end
        tooltip('Smaller text and controls (70-200 %).')
        same(s(4))
        if button(string.format('%d%%##gr-scale-reset', scale)) then api.set_scale(100) end
        tooltip('Back to 100 %.')
        same(s(4))
        if button('+##gr-scale-up') and scale < 200 then api.set_scale(scale + 10) end
        tooltip('Larger text and controls (70-200 %).')
    end


    -- the squad's icons along the top right, FFXII style: press one to switch mate (the chosen one is lit)
    if M.theme.ffxii and not S.partyFailed and #S.mates > 0 then
        pcall(function()
            local box, gap, icon = s(40), s(4), s(30)
            local stripW = #S.mates * (box + gap)
            local winW = g.GetWindowWidth and g.GetWindowWidth() or 0
            if type(winW) == 'table' then winW = winW[1] or winW.x end
            local x = (tonumber(winW) or 0) - stripW - s(14)
            if g.GetCursorPosX and x < g.GetCursorPosX() + s(10) then
                g.NewLine()
            else
                g.SameLine(x)
            end

            local x0, y0 = g.GetCursorPosX(), g.GetCursorPosY()
            for i, m in ipairs(S.mates) do
                g.PushID('gr-strip-' .. tostring(m.slot))
                scoped(nil, function() g.PopID() end, function()
                    local bx = x0 + (i - 1) * (box + gap)
                    g.SetCursorPos({ bx, y0 })
                    if bar('##strip', m.slot == S.mateSlot, box, box) then
                        M.click_mate(m.slot)
                    end

                    tooltip(string.format('%s: %s', m.name, mate_line(m)))
                    g.SetCursorPos({ bx + (box - icon) / 2, y0 + (box - icon) / 2 })
                    draw_icon(m.job, icon)
                end)
            end

            g.SetCursorPos({ x0, y0 + box })
            g.Dummy({ 1, s(4) })
        end)
    end

    if not S.ffxiiScreenFailed then
        same_if_fits(s(100))
        toolbar(M.mate())
    end

    -- Plain themes reuse the same mate editor and its picker overlay. Keep the legacy recovery
    -- screen if the FFXII renderer failed; do not retry a failing widget every frame.
    local shared = not S.ffxiiScreenFailed and M.gambit_edit
    if shared and shared.begin_frame then pcall(shared.begin_frame) end
    pcall(M.sheet_poll)
    local mate = M.mate()
    local statusH = s(58)
    if M.player then pcall(M.player.draw_entry) end   -- your own character, above the squad mates (gr_player.lua)
    if (S.playerOpen or (mate and (mate.slot or 0) == 0)) and M.player then   -- your character is always the Player view (one source of truth)
        pcall(M.player.draw_screen, math.max(s(260), available_h() - statusH))
    elseif mate == nil then
        wrapped(M.theme.secondary, M.no_mates() and 'No squad mates yet. Call your squad in Squads, then press Options and Refresh.' or 'Loading your squad...')
    else
        local total = available()
        local panelH = math.max(s(260), available_h() - statusH)
        local leftW = math.floor(math.max(s(240), math.min(total * 0.36, total - s(380))))
        local setsH = math.max(s(80), panelH - s(250))
        local rulesH = math.max(s(90), math.floor((panelH - s(120)) * 0.38))
        local useParty = M.theme.ffxii and not S.partyFailed
        local partyH = math.min(#S.mates * s(52) + s(16), math.floor(panelH * 0.62))
        if useParty then
            setsH = math.max(s(60), panelH - partyH - s(250))
            rulesH = math.max(s(90), math.floor((panelH - s(160)) * 0.38))
        end

        local function left()
            if shared and shared.left_hidden and shared.left_hidden() then
                g.Dummy({ 1, 1 })
                return
            end
            if S.generalOpen then
                pcall(party_panel, panelH - s(8))
                return
            end

            if useParty then
                local ok, err = pcall(party_panel, partyH)
                if not ok then
                    -- a missing ImGui call must not take the editor down: back to the drop-down from now on
                    S.partyFailed = true
                    if M.report then pcall(M.report, 'party column', err) end
                    say('The party column could not be drawn, so the drop-down is shown. Press Copy at the bottom of the window to copy the details.', false)
                    return
                end

                g.Separator()
            end

            sets_panel(mate, setsH)
            pcall(M.alliance_entry)
        end

        local function right()
            if S.generalOpen then
                general_panel()
                return
            end

            if useParty then
                pcall(mate_banner, mate)
            end

            if shared then tabbed_panel(mate, rulesH) else editor_panel(rulesH) end
        end

        if shared and shared.mark_left then
            local p = screen_pos()
            shared.mark_left(p[1] or p.x, p[2] or p.y, leftW, panelH)
        end
        -- (no separate job sheets view: your character's sheet rules are the gambits of the right panel)
        with_colors({ { 'ImGuiCol_Border', M.theme.border } }, function()
            child('##gr-left', { leftW, panelH }, left)
            same()
            child('##gr-right', { 0, panelH }, right)
        end)
    end
    if shared and shared.panel_pass then pcall(shared.panel_pass) end

    if S.progress then
        M.kit.panes.status(U0, M.theme, { kind = 'progress', text = S.progress })
    elseif S.message then
        M.kit.panes.status(U0, M.theme, { kind = S.messageWarn and 'warn' or (S.messageOk and 'ok' or 'bad'), text = M.footer_message(S.message) })
    end
end
return M
