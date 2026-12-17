--[[
gr_vault_down.lua: Gambits writes notes (docs/design/VAULT.md section 2.1, build step V4, with the Player and Gear areas of V6 and V7).

Live state goes into the managed blocks of the vault notes: squad mates (the Gambit List a Gambits-owned mate runs, her ON/OFF), the
PC's Gambit List and live state (automation, active list, why lines did not fire), GearSwap (worn now, sets, Gear Gambit lists,
mappings, modes, imports, the Gear Gambits flag: notes are still made when the flag is off and marked `status: disabled`) and links to
recent fights. Only the text between <!-- gambits:begin ... --> and <!-- gambits:end --> is ever rewritten; everything else in a note is
The player's. Writes are atomic, only on change, batched through the queue of gr_vault_core.lua and never in combat.

The data comes from ONE provider, deps.snapshot() (the shell builds it from what the addon already holds; every part optional):
  { mates = { { slot, name, job, level, sub, owner = 'gambits'|'squads'|'held', lit, tier, rows = ROWS } },
    player = { char, job, sub, level, switch = true|false|nil, tier, copy, rows = ROWS, why = { { id, state } }, fired = { { id, text } },
               settings = { { key, value, options } } },
    gear = { enabled, char, job, worn = { { slot, item } }, sets = { { name, slots = { { slot, item } }, missing = {..} } },
             lists = { { tier, rows = ROWS } }, mappings = { { key, value, options } }, modes = { { key, value, options } },
             imports = { { file, format, report } } },
    fights = { { name, rel } } }
  ROWS = { { id, on, level, cat, label, target, when, ['do'], ooc = 'fight'|'out of combat'|'both', why, set } } in priority order.
Nothing here sends a chat line, a packet or a command.
]]

local C = require('gr_vault_core')

local D = { VERSION = 1 }

D.stats = { written = 0, skipped = 0, conflicts = 0, errors = 0, created = 0, lastErr = nil, lastPass = nil, passes = 0 }
D.last = {}        -- rel -> the spec built last (the up reader diffs against it)
D.lastHash = {}    -- rel#block -> hash written this session (no file read when nothing changed)
D.settle = {}      -- rel#block -> time after which the note may be rewritten (an Accept is settling)
D.replaceOk = {}   -- rel#block -> true after Reject was confirmed (the note takes the game version)
D.conflicts = {}   -- rel#block -> { rel, id, gameText, noteText }
D.pending = {}     -- rel#block -> true while the up reader holds a pending change for it (set by gr_vault_up)
D.stale = {}       -- rel -> why (no markers, too big)
D.deps = {}

function D.init(deps) D.deps = deps or {} end

local function safe(s)
    s = tostring(s or '?'):gsub('[\\/:*?"<>|%c]', '_'):gsub('^%s+', ''):gsub('%s+$', '')
    if s == '' then s = '_' end
    return s
end
D.safe = safe

local TIER_NAME = { beginner = 'Beginner', intermediate = 'Intermediate', advanced = 'Advanced', starter = 'Beginner', standard = 'Intermediate',
    full = 'Advanced' }
local function tier_of(t)
    return TIER_NAME[tostring(t or ''):lower()] or (t and tostring(t)) or 'Custom'
end

local function oneline(s) return (tostring(s or ''):gsub('[\r\n]+', ' '):gsub('|', '/')) end
D.oneline = oneline

-- ---------------------------------------------------------------- the line format (docs/GAMBIT_TEXT_FORMAT.md)
-- a canonical fence for ROWS; the wording is the window's own display text, so a changed wording cannot be applied from here
function D.rows_fence(rows)
    local out = {}
    for i, r in ipairs(rows or {}) do
        out[#out + 1] = string.format('## %d. %s  (row, source: gambits, %s)', i, tostring(r.id), r.on and 'on' or 'off')
        local function put(k, v)
            if v ~= nil and tostring(v) ~= '' then out[#out + 1] = k .. ': ' .. oneline(v) end
        end
        put('label', r.label)
        put('target', r.target)
        put('when', r.when)
        put('do', r['do'])
        put('set', r.set)
        if r.level ~= nil then put('level', r.level) end
        put('ooc', r.ooc)
        put('why', r.why)
        out[#out + 1] = ''
    end
    return table.concat(out, '\n')
end

function D.rows_table(rows)
    local out = { '| # | id | on | level | category | line |', '| - | -- | -- | ----- | -------- | ---- |' }
    for i, r in ipairs(rows or {}) do
        out[#out + 1] = string.format('| %d | %s | %s | %s | %s | %s |', i, tostring(r.id), r.on and 'ON' or 'OFF', tostring(r.level or ''),
            oneline(r.cat or ''), oneline(r.label or ''))
    end
    return table.concat(out, '\n')
end

-- key: value lines (settings, modes, mappings, gear slots)
function D.kv_fence(items)
    local out = {}
    for _, it in ipairs(items or {}) do out[#out + 1] = tostring(it.key) .. ': ' .. oneline(it.value) end
    return table.concat(out, '\n')
end

function D.kv_table(items)
    local out = { '| key | value | options |', '| --- | ----- | ------- |' }
    for _, it in ipairs(items or {}) do
        out[#out + 1] = string.format('| %s | %s | %s |', tostring(it.key), oneline(it.value), it.options and oneline(table.concat(it.options, ', ')) or '')
    end
    return table.concat(out, '\n')
end

-- ---------------------------------------------------------------- block specs
-- a list block (fmt gambits, editable)
local function list_block(id, rows)
    local fence = D.rows_fence(rows)
    return { id = id, fmt = 'gambits', edit = true, fence = fence, rows = rows,
        body = D.rows_table(rows) .. '\n\n```gambits\n' .. fence .. '\n```', hash = C.hash_text(fence) }
end

local function kv_block(id, items, edit)
    local fence = D.kv_fence(items)
    local b = { id = id, fmt = 'kv', edit = edit == true, fence = fence, items = items,
        body = D.kv_table(items) .. '\n\n```kv\n' .. fence .. '\n```', hash = C.hash_text(fence) }
    return b
end

-- a read only block (the text is shown, never read back)
local function text_block(id, text)
    return { id = id, edit = false, body = text, hash = C.hash_text(text) }
end

local function note(rel, title, front, blocks, meta)
    return { rel = rel, title = title, front = front, blocks = blocks, meta = meta or {} }
end

local FRONT_ORDER = { 'type', 'id', 'scope', 'owner', 'job', 'tier', 'char', 'mate', 'status', 'updated', 'gb_schema', 'tags' }

local function front_for(spec, status)
    local f = {}
    for k, v in pairs(spec.front or {}) do f[k] = v end
    f.status = status or f.status or 'live'
    f.gb_schema = 1
    return f
end

-- ---------------------------------------------------------------- the notes of a snapshot
local function owner_text(m)
    if m.owner == 'gambits' then return m.lit and 'Gambits (Active)' or 'Gambits (Ready, not running)' end
    if m.owner == 'held' then return 'Gambits (Held: she does nothing)' end
    return 'Squads'
end

-- the remembered on/off state of a mate: Squads/Gambits, Active/Ready/Off, her level. The game keeps it (charvars) and restores it at
-- the next login; the note shows it and an edit comes back as a PENDING change (Accept applies Ready/Off only, never Active).
local STATE_WORD = { active = 'Active', ready = 'Ready', off = 'Off' }
local LEVEL_WORD = { beginner = 'Starter', intermediate = 'Standard', advanced = 'Full', starter = 'Starter', standard = 'Standard', full = 'Full' }
local function remembered_items(m)
    local items = { { key = 'owner', value = m.owner == 'squads' and 'Squads' or 'Gambits', options = { 'Gambits', 'Squads' } } }
    if m.owner ~= 'squads' then
        if STATE_WORD[m.state or ''] then items[#items + 1] = { key = 'state', value = STATE_WORD[m.state], options = { 'Active', 'Ready', 'Off' } } end
        local lv = LEVEL_WORD[tostring(m.tier or ''):lower()]
        if lv then items[#items + 1] = { key = 'level', value = lv, options = { 'Starter', 'Standard', 'Full' } } end
    end
    return items
end
D.remembered_items = remembered_items

function D.specs(snap)
    local specs = {}
    if type(snap) ~= 'table' then return specs end

    -- squad mates
    for _, m in ipairs(snap.mates or {}) do
        if m.name and m.name ~= '' then
            local name, job = safe(m.name), tostring(m.job or '?'):upper()
            local lines = { '- Owner: **' .. owner_text(m) .. '**' }
            lines[#lines + 1] = string.format('- Job: %s %s%s', job, tostring(m.level or ''), m.sub and (' / ' .. tostring(m.sub)) or '')
            local listRel
            if m.owner ~= 'squads' and m.rows and #m.rows > 0 then
                local tier = tier_of(m.tier)
                listRel = string.format('Gambits/Mates/%s/%s %s.md', job, name, tier)
                specs[#specs + 1] = note(listRel, string.format('%s: %s %s Gambit List', m.name, job, tier),
                    { type = 'gambit-list', id = string.format('mate.%s.%s.%s', name:lower(), job:lower(), tier:lower()), scope = 'mate', owner = 'gambits',
                      job = job, tier = tier, mate = m.name, tags = '[gambits/list, job/' .. job .. ', tier/' .. tier:lower() .. ', scope/mate, owner/gambits]' },
                    { list_block('list', m.rows) }, { kind = 'mate-list', slot = m.slot, name = m.name, job = job, tier = tier })
                lines[#lines + 1] = string.format('- Gambit List (Gambits view): [[Gambits/Mates/%s/%s %s|%s %s]]', job, name, tier, job, tier)
            else
                lines[#lines + 1] = '- Gambit List (Gambits view): none (Gambits does not own her right now)'
            end
            lines[#lines + 1] = string.format('- Squads view (rules, options, camp and pull): [[Squads/Mates/%s]] (written by Squads when it is running)', name)
            if #(snap.fights or {}) > 0 then
                lines[#lines + 1] = '- Recent fights:'
                for _, f in ipairs(snap.fights) do
                    lines[#lines + 1] = '  - [[' .. tostring(f.rel or ('Squads/Fights/' .. safe(f.name))) .. '|' .. oneline(f.name) .. ']]'
                end
            end
            specs[#specs + 1] = note('Mates/' .. name .. '.md', m.name,
                { type = 'mate', id = 'mate.' .. name:lower(), scope = 'mate', owner = (m.owner == 'squads') and 'squads' or 'gambits', job = job,
                  tags = '[gambits/mate, job/' .. job .. ']' },
                { text_block('view', table.concat(lines, '\n')), kv_block('remembered', remembered_items(m), true) },
                { kind = 'mate-state', slot = m.slot, name = m.name, job = job })
        end
    end

    -- the PC
    local p = snap.player
    if type(p) == 'table' and p.char and p.job then
        local char, job = safe(p.char), tostring(p.job):upper()
        local on = p.switch == true and 'ON' or (p.switch == false and 'OFF' or 'unknown')
        local st = { '- Automation: **' .. on .. '**', string.format('- Job: %s %s%s', job, tostring(p.level or ''), p.sub and (' / ' .. tostring(p.sub)) or '') }
        if p.tier then st[#st + 1] = '- Active list: ' .. tier_of(p.tier) .. (p.copy and (' (copy: ' .. oneline(p.copy) .. ')') or '') end
        if p.mode then st[#st + 1] = '- GearSwap mode: ' .. oneline(p.mode) end
        local tierName = tier_of(p.tier)
        if p.rows and #p.rows > 0 then
            st[#st + 1] = string.format('- Gambit List: [[Player/%s/%s %s|%s %s]]', char, job, tierName, job, tierName)
        end
        local blocks = { text_block('state', table.concat(st, '\n')) }
        local why = { '| line | why it did not fire |', '| ---- | ------------------- |' }
        for _, w in ipairs(p.why or {}) do why[#why + 1] = '| ' .. oneline(w.id) .. ' | ' .. oneline(w.state) .. ' |' end
        if #(p.why or {}) == 0 then why[#why + 1] = '| (none recorded) | |' end
        blocks[#blocks + 1] = text_block('why', table.concat(why, '\n'))
        local fired = {}
        for _, f in ipairs(p.fired or {}) do fired[#fired + 1] = '- ' .. oneline(f.id) .. (f.text and (': ' .. oneline(f.text)) or '') end
        if #fired == 0 then fired[1] = '- (no line has fired since the addon loaded)' end
        blocks[#blocks + 1] = text_block('fired', table.concat(fired, '\n'))
        if p.settings and #p.settings > 0 then blocks[#blocks + 1] = kv_block('settings', p.settings, true) end
        if p.switch ~= nil then
            blocks[#blocks + 1] = kv_block('remembered', { { key = 'automation', value = p.switch == true and 'on' or 'off', options = { 'on', 'off' } } }, true)
        end
        specs[#specs + 1] = note(string.format('Player/%s/%s.md', char, job), string.format('%s: %s (PC)', p.char, job),
            { type = 'player', id = string.format('player.%s.%s', char:lower(), job:lower()), scope = 'player', owner = 'gambits', job = job, char = p.char,
              tags = '[gambits/player, job/' .. job .. ', scope/player]' }, blocks, { kind = 'player-state', job = job, char = p.char })
        if p.rows and #p.rows > 0 then
            specs[#specs + 1] = note(string.format('Player/%s/%s %s.md', char, job, tierName), string.format('%s: %s %s (PC Gambit List)', p.char, job, tierName),
                { type = 'gambit-list', id = string.format('player.%s.%s.%s', char:lower(), job:lower(), tierName:lower()), scope = 'player', owner = 'gambits',
                  job = job, tier = tierName, char = p.char, tags = '[gambits/list, job/' .. job .. ', tier/' .. tierName:lower() .. ', scope/player]' },
                { list_block('list', p.rows) }, { kind = 'player-list', job = job, tier = p.tier, copy = p.copy, char = p.char })
        end
    end

    -- GearSwap: notes are made even when Gear Gambits is off (status: disabled)
    local g = snap.gear
    if type(g) == 'table' then
        local status = g.enabled and 'live' or 'disabled'
        local char = safe(g.char or (snap.player and snap.player.char) or 'You')
        local job = tostring(g.job or (snap.player and snap.player.job) or 'ALL'):upper()
        specs[#specs + 1] = note('Gear/Status.md', 'Gear status',
            { type = 'gear-flag', id = 'gear.flag', scope = 'gear', owner = 'gambits', status = status, tags = '[gambits/gear]' },
            { text_block('flag', string.format('- Gear Gambits: **%s**\n- Notes below are generated either way; with the flag off they are marked `status: disabled` and nothing is equipped.',
                g.enabled and 'ON' or 'OFF')) })
        local base = string.format('Gear/%s/%s/', char, job)
        if g.worn and #g.worn > 0 then
            local items = {}
            for _, w in ipairs(g.worn) do items[#items + 1] = { key = w.slot, value = w.item } end
            specs[#specs + 1] = note(base .. 'Worn now.md', char .. ': ' .. job .. ' worn now',
                { type = 'gear-set', id = string.format('gear.%s.%s.worn', char:lower(), job:lower()), scope = 'gear', owner = 'gambits', job = job, char = g.char,
                  status = status, tags = '[gambits/gear, job/' .. job .. ']' }, { kv_block('set', items, false) })
        end
        for _, s in ipairs(g.sets or {}) do
            local items = {}
            for _, sl in ipairs(s.slots or {}) do items[#items + 1] = { key = sl.slot, value = sl.item, options = sl.options } end
            local blocks = { kv_block('set', items, true) }
            if s.missing and #s.missing > 0 then blocks[#blocks + 1] = text_block('missing', '- Missing items: ' .. oneline(table.concat(s.missing, ', '))) end
            specs[#specs + 1] = note(base .. 'Sets/' .. safe(s.name) .. '.md', char .. ': ' .. job .. ' set ' .. tostring(s.name),
                { type = 'gear-set', id = string.format('gear.%s.%s.set.%s', char:lower(), job:lower(), safe(s.name):lower():gsub('%s+', '_')), scope = 'gear', owner = 'gambits',
                  job = job, char = g.char, status = status, tags = '[gambits/gear, job/' .. job .. ']' }, blocks, { kind = 'gear-set', name = s.name, job = job, char = g.char })
        end
        for _, l in ipairs(g.lists or {}) do
            local tier = tier_of(l.tier)
            specs[#specs + 1] = note(base .. 'Gear Gambits/' .. tier .. '.md', char .. ': ' .. job .. ' Gear Gambits ' .. tier,
                { type = 'gear-list', id = string.format('gear.%s.%s.list.%s', char:lower(), job:lower(), tier:lower()), scope = 'gear', owner = 'gambits', job = job,
                  tier = tier, char = g.char, status = status, tags = '[gambits/gear-list, job/' .. job .. ', scope/gear]' }, { list_block('list', l.rows) },
                { kind = 'gear-list', job = job, tier = tier, char = g.char })
        end
        if g.mappings and #g.mappings > 0 then
            specs[#specs + 1] = note(base .. 'Mappings.md', char .. ': ' .. job .. ' mappings (set to moment)',
                { type = 'gear-mapping', id = string.format('gear.%s.%s.mappings', char:lower(), job:lower()), scope = 'gear', owner = 'gambits', job = job, char = g.char,
                  status = status, tags = '[gambits/gear]' }, { kv_block('mappings', g.mappings, true) }, { kind = 'gear-mapping', job = job, char = g.char })
        end
        if g.modes and #g.modes > 0 then
            specs[#specs + 1] = note(base .. 'Modes.md', char .. ': ' .. job .. ' modes',
                { type = 'gear-mode', id = string.format('gear.%s.%s.modes', char:lower(), job:lower()), scope = 'gear', owner = 'gambits', job = job, char = g.char,
                  status = status, tags = '[gambits/gear]' }, { kv_block('modes', g.modes, true) }, { kind = 'gear-mode', job = job, char = g.char })
        end
        for _, im in ipairs(g.imports or {}) do
            specs[#specs + 1] = note('Gear/Imports/' .. safe(im.file) .. '.md', 'Import: ' .. tostring(im.file),
                { type = 'gear-import', id = 'gear.import.' .. safe(im.file):lower(), scope = 'gear', owner = 'gambits', status = status, tags = '[gambits/gear]' },
                { text_block('report', string.format('- File: %s\n- Format: %s\n\n%s', oneline(im.file), oneline(im.format or 'unknown'), tostring(im.report or '(no report)'))) })
        end
    end
    return specs
end

-- ---------------------------------------------------------------- one note
local function today() return os.date('%Y-%m-%dT%H:%M:%S') end

local function new_note_text(spec, status)
    local f = front_for(spec, status)
    f.updated = today()
    local text = C.set_front('', f, FRONT_ORDER)
    text = text .. '\n# ' .. spec.title .. '\n\n'
    for _, b in ipairs(spec.blocks) do
        local attrs = { fmt = b.fmt, gb_hash = b.hash, base_hash = b.hash, edit = b.edit and 1 or 0 }
        text = text .. C.render_block(b.id, b.body, attrs) .. '\n\n'
    end
    return text
end

-- decides and writes one note. Returns 'created' | 'written' | 'same' | 'held' | 'stale' | 'error'
function D.write_note(root, spec, nowT)
    local fs, path = C.fs, root .. spec.rel
    local text = fs.read(path, 512 * 1024)
    local statusWanted = spec.front and spec.front.status or 'live'
    if text == nil then
        local ok, err = C.write_atomic(path, new_note_text(spec, statusWanted))
        if not ok then D.stats.errors = D.stats.errors + 1 D.stats.lastErr = tostring(err) .. ': ' .. spec.rel return 'error' end
        for _, b in ipairs(spec.blocks) do D.lastHash[spec.rel .. '#' .. b.id] = b.hash end
        D.stats.created = D.stats.created + 1
        return 'created'
    end
    if #text > 480 * 1024 then D.stale[spec.rel] = 'too big' return 'stale' end
    do
        local head = C.split_front(text)
        if head and C.front_get(head, 'gambits') == 'skip' then return 'same' end -- the player: leave this note alone
    end
    local blocks = C.blocks(text)
    if #blocks == 0 then
        D.stale[spec.rel] = 'no markers'
        return 'stale'
    end
    D.stale[spec.rel] = nil
    local changed, status = false, statusWanted
    for _, b in ipairs(spec.blocks) do
        local key = spec.rel .. '#' .. b.id
        local cur = C.find_block(text, b.id)
        if not cur then
            -- the note has other blocks but not this one: add it at the end
            text = text:gsub('%s*$', '') .. '\n\n' .. C.render_block(b.id, b.body, { fmt = b.fmt, gb_hash = b.hash, base_hash = b.hash, edit = b.edit and 1 or 0 }) .. '\n'
            changed = true
        else
            local curHash = b.edit and C.hash_text(C.fence(cur.body, b.fmt) or '') or C.hash_text(cur.body)
            local gb, base = cur.attrs.gb_hash, cur.attrs.base_hash
            local edited = b.edit and curHash ~= gb
            local settling = D.settle[key]
            if settling and nowT < settling then
                status = 'pending'
            elseif edited and not D.replaceOk[key] and not settling then
                if b.hash ~= base then
                    status = 'conflict'
                    D.conflicts[key] = { rel = spec.rel, id = b.id, gameText = b.fence, noteText = C.fence(cur.body, b.fmt) or '' }
                    D.stats.conflicts = D.stats.conflicts + 1
                else
                    D.conflicts[key] = nil
                    status = 'pending'
                end
            else
                D.settle[key], D.replaceOk[key], D.conflicts[key] = nil, nil, nil
                if curHash ~= b.hash or gb ~= b.hash or base ~= b.hash then
                    local blockText = C.render_block(b.id, b.body, { fmt = b.fmt, gb_hash = b.hash, base_hash = b.hash, edit = b.edit and 1 or 0 })
                    local nt = C.replace_block(text, b.id, blockText)
                    if nt then text, changed = nt, true end
                end
            end
            if D.pending[key] and status ~= 'conflict' then status = 'pending' end
        end
        D.lastHash[key] = b.hash
    end
    local curStatus = C.front_get(select(1, C.split_front(text)) or '', 'status')
    if changed or curStatus ~= status then
        local f = { status = status }
        if changed then f.updated = today() end
        text = C.set_front(text, f, FRONT_ORDER)
        local ok, err = C.write_atomic(path, text)
        if not ok then D.stats.errors = D.stats.errors + 1 D.stats.lastErr = tostring(err) .. ': ' .. spec.rel return 'error' end
        D.stats.written = D.stats.written + 1
        return 'written'
    end
    return 'same'
end

-- ---------------------------------------------------------------- the pass
-- queue every note of the snapshot whose blocks changed since the last pass (hash compare, no file read for the unchanged)
function D.plan(snap, q, root, nowT)
    local specs = D.specs(snap)
    local queued = 0
    D.last = {}
    for _, spec in ipairs(specs) do
        D.last[spec.rel] = spec
        local dirty = false
        for _, b in ipairs(spec.blocks) do
            local key = spec.rel .. '#' .. b.id
            if D.lastHash[key] ~= b.hash or D.pending[key] or D.settle[key] or D.replaceOk[key] or D.conflicts[key] then dirty = true end
        end
        if dirty and queued < C.cfg.PER_PASS then
            queued = queued + 1
            C.queue_put(q, spec.rel, function()
                local ok, r = pcall(D.write_note, root, spec, nowT)
                if not ok then D.stats.errors = D.stats.errors + 1 D.stats.lastErr = tostring(r) end
            end)
        end
    end
    D.stats.passes = D.stats.passes + 1
    return queued, #specs
end

return D
