--[[
gr_vault_snap.lua: builds the snapshot that gr_vault_down.lua writes, and the apply path of Accept, from what the addon already holds.

Read only on the way in (the engine state of each mate from [gown-status] / [gown-row], the generated engine rows for the wording, the PC's own
state, the gear sets module). The apply path is the SAME one a hand click uses:
  * a mate row ON/OFF: Gown.row(slot, id, on)  (`!gown row <slot> <id> on|off`). It never loads, holds, stops or activates a mate.
  * a PC row ON/OFF:   P.set_row(id, on)  (saved in player_rules.lua, the same as the pill in the window).
  * a mate list, everything else (deps: live, rule_lines, cmd, state, vocab, cmd_id): the SAME `!gown rule ...` lines the window's Save sends, through
    Gown.rule_lines. Reorder (`rule move ... to=n`), level, label, ooc, the target and action WORDING of the closed vocabulary of her job
    (gr_vault_words.lua turns the words back into engine ids; a wording that is not exactly one id of the vocabulary stays refused with the
    reason), the numbers of `set` (`!gown set`), an added line (`rule add` of an id of the job's vocabulary, with its own wording) and a removed
    custom line (`rule del`; a shipped line cannot be deleted, only turned OFF). Never load, hold, stop or activate. The lines of one item are
    collected and sent together, only when every change of the item was planned (all or nothing).
  * gear (sets, modes, mappings, Gear Gambit lists): only through an optional deps.gear.apply hook (the Gear Gambits workflow); without
    it the change is listed as "cannot be applied from the vault". (No G.Gear.vault_snapshot / apply hook exists yet: gear stays refused.)
  * the PC's list: ON/OFF only (everything else is changed in the window).
What the hook cannot turn into an id (condition sentences, wording outside the vocabulary, the explanation text) is shown as a pending diff and
refused with a plain reason: the vault never guesses.
]]

local W = require('gr_vault_words')

local S = { VERSION = 1 }

local function keys_text(keys)
    local out = {}
    for k, v in pairs(keys or {}) do out[#out + 1] = tostring(k) .. ' ' .. tostring(v) end
    table.sort(out)
    return table.concat(out, ', ')
end

-- the rows of one mate: the engine's live rows (id, on, order, minLevel) joined with the generated wording of her job
function S.mate_rows(st, job, engine)
    local meta = {}
    local jobRows = engine and engine.jobs and engine.jobs[job] and engine.jobs[job].rows
    for _, r in ipairs(jobRows or {}) do meta[r.id] = r end
    local rows = {}
    for _, r in ipairs(st.rows or {}) do
        local m = meta[r.id] or {}
        rows[#rows + 1] = { id = r.id, on = r.on == true, level = r.minLevel or m.minLevel, cat = m.cat, label = m.label or tostring(r.id):gsub('_', ' '),
            target = m.targetText, when = m.conditionSentence, ['do'] = m.actionName, ooc = (m.ooc == false) and 'fight' or 'both', why = m.help,
            set = keys_text(m.keys), order = r.order }
    end
    table.sort(rows, function(a, b)
        local oa, ob = tonumber(a.order) or 1e9, tonumber(b.order) or 1e9
        if oa ~= ob then return oa < ob end
        return false
    end)
    return rows
end

-- deps: { roster = fn -> mates, state = fn(slot) -> engine state, engine = gr_engine_rows table, player = fn -> P.vault_snapshot(), gear = fn -> snapshot|nil,
--         fights = fn -> list }
function S.build(deps)
    local snap = { mates = {}, fights = nil }
    local okR, roster = pcall(deps.roster or function() return {} end)
    for _, m in ipairs(okR and roster or {}) do
        if (m.slot or 0) ~= 0 and m.name then
            local okS, st = pcall(deps.state or function() return nil end, m.slot)
            st = okS and st or nil
            local owner = 'squads'
            if st and st.known then owner = (st.owner == 1 and 'gambits') or (st.owner == 2 and 'held') or 'squads' end
            local job = tostring((st and st.job) or m.job or '?'):upper()
            local entry = { slot = m.slot, name = m.name, job = job, level = m.level, sub = m.sub, owner = owner, lit = st and st.lit == true,
                tier = st and st.tier }
            -- the remembered state: Active | Ready | Off for a mate Gambits owns (owner 1 and not idle = Active, idle = Ready,
            -- held = Off). A mate Squads runs has no Gambits state: her Squad Actions are in the Squads note.
            if owner == 'gambits' and st and st.known then entry.state = st.idle and 'ready' or 'active'
            elseif owner == 'held' then entry.state = 'off' end
            if owner ~= 'squads' and st then entry.rows = S.mate_rows(st, job, deps.engine) end
            snap.mates[#snap.mates + 1] = entry
        end
    end
    if deps.player then
        local ok, p = pcall(deps.player)
        if ok and type(p) == 'table' then snap.player = p end
    end
    if deps.gear then
        local ok, g = pcall(deps.gear)
        if ok and type(g) == 'table' then snap.gear = g end
    end
    if deps.fights then
        local ok, f = pcall(deps.fights)
        if ok and type(f) == 'table' then snap.fights = f end
    end
    return snap
end

-- ---------------------------------------------------------------- the Accept hooks
-- deps: { row = fn(slot, id, on) -> bool (Gown.row), set_row = fn(id, on) (P.set_row), gear = { can = fn, apply = fn } optional,
--         live = fn -> bool (Apply live is on), rule_lines = fn(lines, slot) -> n (Gown.rule_lines), cmd = the bridge's cmd table,
--         state = fn(slot) -> engine state, vocab = fn(job) -> the job's engine rows, cmd_id = fn(type, args) (gr_rowsview R.cmd_id),
--         stop = fn(slot) (Gown.stop), hold = fn(slot) (Gown.hold), player_switch = fn(on) (P.press_switch),
--         refresh = fn(slot) (Gown.refresh: her status, asked for when the engine has not answered for her), now = fn -> seconds }
function S.hooks(deps)
    local H = {}
    local cur = nil      -- the item being applied: { meta, lines, sim, st, idx }
    local idxCache = setmetatable({}, { __mode = 'k' })

    -- (0.1.5 retest) the engine has not answered for her: ask for her status here (the window has no Refresh button to name), at most
    -- once per ASK_GAP seconds a mate, since every note scan asks again. The next scan sees the answer and Accept applies.
    local asked = {}
    local ASK_GAP = 10
    local function ask_status(slot)
        if not deps.refresh then return false end
        local okN, t = pcall(deps.now or os.time)
        t = okN and tonumber(t) or os.time()
        if asked[slot] and t - asked[slot] < ASK_GAP then return true end
        local okR, r = pcall(deps.refresh, slot)
        if not okR or r == false then return false end
        asked[slot] = t
        return true
    end

    local function structural()
        return deps.live ~= nil and deps.rule_lines ~= nil and deps.cmd ~= nil and deps.cmd.rule ~= nil and deps.state ~= nil and deps.vocab ~= nil
    end

    -- the engine state of a mate and the index of the vocabulary of her job; nil, why when the lines cannot be made now
    local function context(meta)
        if not structural() then return nil, 'wording, lines and order are changed in the window' end
        if not meta.slot then return nil, 'the engine link is not available' end
        local okL, live = pcall(deps.live)
        if not (okL and live == true) then return nil, 'Apply live is off: turn it on in the window to apply line changes from the vault' end
        local okS, st = pcall(deps.state, meta.slot)
        if not (okS and type(st) == 'table' and st.known) then
            if ask_status(meta.slot) then return nil, 'the engine has not answered for her yet: her status was asked for, Accept works once it answers' end
            return nil, 'the engine has not answered for her yet and her status could not be asked for: try again in a moment'
        end
        local okV, vocab = pcall(deps.vocab, meta.job)
        if not (okV and type(vocab) == 'table') then return nil, 'the vocabulary of her job is not available' end
        local idx = idxCache[vocab]
        if not idx then
            idx = W.index(vocab, deps.cmd_id)
            idxCache[vocab] = idx
        end
        return st, idx
    end

    local function new_sim(st)
        local sim = {}
        for _, r in ipairs(st.rows or {}) do sim[#sim + 1] = r.id end
        return sim
    end

    local function index_of(sim, id)
        for i, x in ipairs(sim) do if x == id then return i end end
        return nil
    end

    local function put(lines, line, why)
        if not line then return nil, 'that change cannot be sent (' .. tostring(why or 'bad value') .. ')' end
        if #line > W.MAX_LINE then return nil, 'too long to send as one line: change it in the window' end
        lines[#lines + 1] = line
        return true
    end

    local function field_lines(meta, ch, idx, lines)
        local slot, id, f, to = meta.slot, ch.id, ch.field, ch.to
        local row = idx.byId[id]
        if f == 'level' then
            local n, why = W.level(to)
            if not n then return nil, why end
            return put(lines, deps.cmd.rule('set', slot, id, { { 'level', n } }))
        elseif f == 'label' then
            local w, why = W.label(to)
            if not w then return nil, why end
            return put(lines, deps.cmd.rule('set', slot, id, { { 'label', w } }))
        elseif f == 'ooc' then
            local w, why = W.ooc(to)
            if not w then return nil, why end
            return put(lines, deps.cmd.rule('set', slot, id, { { 'ooc', w } }))
        elseif f == 'target' then
            local tid, why = W.target_id(idx, to)
            if not tid then return nil, why end
            return put(lines, deps.cmd.rule('set', slot, id, { { 'target', tid } }))
        elseif f == 'do' then
            local aid, why = W.action_id(idx, to)
            if not aid then return nil, why end
            return put(lines, deps.cmd.rule('set', slot, id, { { 'action', aid } }))
        elseif f == 'set' then
            if not row then return nil, 'this line is not in the vocabulary of her job: change its numbers in the window' end
            local want, why = W.set_pairs(to, row)
            if not want then return nil, why end
            local haveKey = {}
            for _, p in ipairs(want) do haveKey[p[1]] = true end
            for k in pairs(row.keys or {}) do
                if not haveKey[k] then return nil, '"' .. tostring(k) .. '" cannot be taken out of set: change it in the window' end
            end
            for _, p in ipairs(want) do
                if row.keys[p[1]] ~= p[2] then
                    local ok, why2 = put(lines, deps.cmd.set(slot, id, p[1], p[2]))
                    if not ok then return nil, why2 end
                end
            end
            return true
        elseif f == 'when' then
            return nil, 'a condition sentence cannot be turned back into engine conditions from the note: change it in the window'
        elseif f == 'why' then
            return nil, 'the explanation is the game\'s own text: it is not read back'
        end
        return nil, 'not supported yet'
    end

    local function move_lines(meta, ch, sim, lines)
        local want, isIn = {}, {}
        for _, id in ipairs(ch.final or {}) do
            if index_of(sim, id) and not isIn[id] then want[#want + 1] = id isIn[id] = true end
        end
        local target, k = {}, 0
        for i, id in ipairs(sim) do
            if isIn[id] then k = k + 1 target[i] = want[k] else target[i] = id end
        end
        for n = 1, #target do
            if sim[n] ~= target[n] then
                local ok, why = put(lines, deps.cmd.rule('move', meta.slot, target[n], { 'to=' .. n }))
                if not ok then return nil, why end
                table.remove(sim, index_of(sim, target[n]))
                table.insert(sim, n, target[n])
            end
        end
        return true
    end

    local function added_lines(meta, ch, idx, sim, lines, dry)
        local row = idx.byId[ch.id]
        if not row then return nil, 'a new line must be a line of the vocabulary of her job (' .. tostring(meta.job) .. '): "' .. tostring(ch.id) .. '" is not one' end
        if index_of(sim, ch.id) then return nil, 'she already runs this line' end
        local fields = ch.fields or {}
        local same, why = W.same_as_vocab(row, fields)
        if not same then return nil, why end
        local after = ch.after or 'first'
        if not dry and after ~= 'first' and not index_of(sim, after) then return nil, 'the line above it is not one she runs' end
        local ps = { { 'after', after } }
        if ch.on == false then ps[#ps + 1] = { 'on', 0 } end
        if fields.level ~= nil and fields.level ~= '' then
            local n, whyL = W.level(fields.level)
            if not n then return nil, whyL end
            if n ~= row.minLevel then ps[#ps + 1] = { 'level', n } end
        end
        if fields.ooc ~= nil and fields.ooc ~= '' then
            local w, whyO = W.ooc(fields.ooc)
            if not w then return nil, whyO end
            local vocabOoc = (row.ooc == false) and 'fight' or 'both'
            local given = W.norm(fields.ooc)
            if given == 'out of combat' then given = 'both' end
            if given ~= vocabOoc then ps[#ps + 1] = { 'ooc', w } end
        end
        local ok, whyP = put(lines, deps.cmd.rule('add', meta.slot, ch.id, ps))
        if not ok then return nil, whyP end
        if not dry then
            local pos = after == 'first' and 0 or index_of(sim, after)
            table.insert(sim, pos + 1, ch.id)
        end
        return true
    end

    -- the engine lines of ONE change. dry = a check at scan time (the engine order is not simulated)
    local function plan(meta, ch, st, idx, sim, lines, dry)
        if ch.kind == 'on' then
            if not index_of(sim, ch.id) then return nil, 'the engine does not run this line right now' end
            return put(lines, deps.cmd.row and deps.cmd.row(meta.slot, ch.id, ch.value == true))
        elseif ch.kind == 'field' then
            if not index_of(sim, ch.id) then return nil, 'the engine does not run this line right now' end
            return field_lines(meta, ch, idx, lines)
        elseif ch.kind == 'added' then
            return added_lines(meta, ch, idx, sim, lines, dry)
        elseif ch.kind == 'removed' then
            if not index_of(sim, ch.id) then return nil, 'the engine does not run this line right now' end
            local rule = type(st.rules) == 'table' and st.rules[ch.id] or nil
            if not (rule and rule.custom) then
                return nil, 'a shipped line cannot be deleted, only turned OFF: write "off" in its heading instead of removing it'
            end
            local ok, whyD = put(lines, deps.cmd.rule('del', meta.slot, ch.id))
            if not ok then return nil, whyD end
            if not dry then table.remove(sim, index_of(sim, ch.id)) end
            return true
        elseif ch.kind == 'order' then
            if dry then return true end
            return move_lines(meta, ch, sim, lines)
        end
        return nil, 'not supported yet'
    end

    -- the remembered state block: only what cannot start anything is applied from the vault. A mate goes to Ready (`!gown stop`)
    -- or Off (`!gown hold`); Active, the owner and the level are changed in the window (Activate, Release). The PC switch can be taken OFF
    -- (`!gown player <JOB> off`), never ON. Nothing here loads, activates, turns on or calls a mate.
    local function state_plan(meta, block, ch)
        if block ~= 'remembered' or ch.kind ~= 'kv' then return nil end
        if meta.kind == 'mate-state' then
            if ch.key == 'state' then
                local to = tostring(ch.to):lower()
                if to == 'active' then return false, 'Accept never activates a mate: press Activate in the window' end
                if not meta.slot then return false, 'the engine link is not available' end
                if to == 'ready' and deps.stop then return true, function() return deps.stop(meta.slot) end end
                if to == 'off' and deps.hold then return true, function() return deps.hold(meta.slot) end end
                return false, 'the engine link is not available'
            end
            return false, tostring(ch.key) .. ' is changed in the window (Activate, Release to Squads)'
        end
        if meta.kind == 'player-state' and ch.key == 'automation' then
            if not deps.player_switch then return false, 'your character is not ready' end
            if tostring(ch.to):lower() == 'on' then return false, 'Accept never turns anything on: switch Automate my character on in the window' end
            return true, function() return deps.player_switch(false) end
        end
        return nil
    end

    function H.can_apply(meta, block, ch)
        meta = meta or {}
        do
            local ok, why = state_plan(meta, block, ch)
            if ok ~= nil then return ok, (ok == false) and why or nil end
        end
        if meta.kind == 'mate-list' and ch.kind == 'on' then
            if not meta.slot or not deps.row then return false, 'the engine link is not available' end
            return true
        end
        if meta.kind == 'mate-list' and (ch.kind == 'field' or ch.kind == 'added' or ch.kind == 'removed' or ch.kind == 'order') then
            local st, idx = context(meta)
            if not st then return false, idx end
            local ok, why = plan(meta, ch, st, idx, new_sim(st), {}, true)
            if not ok then return false, why end
            return true
        end
        if meta.kind == 'player-list' and ch.kind == 'on' then
            if not deps.set_row then return false, 'your character is not ready' end
            return true
        end
        if tostring(meta.kind or ''):match('^gear') then
            if deps.gear and deps.gear.can then return deps.gear.can(meta, block, ch) end
            return false, 'gear is not available in the vault yet'
        end
        if meta.kind == 'player-list' then
            return false, 'your own list is changed in the window: only ON and OFF come from the vault'
        end
        if ch.kind == 'field' or ch.kind == 'added' or ch.kind == 'removed' or ch.kind == 'order' then
            return false, 'wording, lines and order are changed in the window'
        end
        return false, 'not supported yet'
    end

    -- one item: begin_item collects, apply plans every change against a simulated engine order, end_item sends the lines at once
    function H.begin_item(meta, block, changes)
        cur = nil
        meta = meta or {}
        if meta.kind ~= 'mate-list' then return true end
        local batch = false
        for _, ch in ipairs(changes or {}) do if ch.kind ~= 'on' then batch = true end end
        if not batch then return true end -- toggles only: the plain row command, as before
        local st, idx = context(meta)
        if not st then return false, idx end
        cur = { meta = meta, lines = {}, sim = new_sim(st), st = st, idx = idx }
        return true
    end

    function H.apply(meta, block, ch)
        meta = meta or {}
        do
            local ok, run = state_plan(meta, block, ch)
            if ok == true then
                local r = run()
                return r ~= false, r == false and 'the engine queue refused it' or nil
            elseif ok == false then
                return false, run
            end
        end
        if cur and cur.meta == meta then
            local ok, why = plan(meta, ch, cur.st, cur.idx, cur.sim, cur.lines, false)
            if not ok then return false, why end
            return true
        end
        if meta.kind == 'mate-list' and ch.kind == 'on' then
            local ok = deps.row(meta.slot, ch.id, ch.value == true)
            return ok ~= false, ok == false and 'the engine queue refused it' or nil
        end
        if meta.kind == 'player-list' and ch.kind == 'on' then
            deps.set_row(ch.id, ch.value == true)
            return true
        end
        if tostring(meta.kind or ''):match('^gear') and deps.gear and deps.gear.apply then return deps.gear.apply(meta, block, ch) end
        return false, 'not supported yet'
    end

    function H.end_item(meta, block, ok)
        local c = cur
        cur = nil
        if not c or ok ~= true or #c.lines == 0 then return true end
        local n = deps.rule_lines(c.lines, c.meta.slot)
        if (tonumber(n) or 0) == 0 then return false, 'the engine queue took no line' end
        return true
    end
    return H
end

return S
