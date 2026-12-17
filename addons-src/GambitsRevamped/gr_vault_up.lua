--[[
gr_vault_up.lua: the player edits a note in Obsidian, Gambits reads it, the player accepts (docs/design/VAULT.md section 2.2 and 2.3, build step V5).

THE HARD RULE (docs/OBSIDIAN_AI_DESIGN.md): nothing read from the vault goes live by itself. An edit is read (window open, /gambit vault pull,
a slow poll of ONE note every 20 s, never in combat), parsed, checked, diffed against the live state and kept as a PENDING item. Only an
Accept click in the window applies it, through the hook the shell gives (the same path a hand edit uses: `!gown row` for a mate row,
P.set_row for the PC). Accept NEVER activates a Ready mate: the hook only toggles rows, it never calls load, hold or stop.
Accept is all or nothing: an item that holds a change the hook cannot apply (wording that is not in the closed vocabulary, a condition
sentence, ...) stays pending with a plain reason ("change it in the window") and can only be rejected or left. What the hook CAN apply
(gr_vault_snap.lua + gr_vault_words.lua): ON/OFF, reorder, level, label, ooc, target and action wording of the closed vocabulary, the
numbers of `set`, an added line of the job's vocabulary, a removed custom line: all as `!gown rule ...` lines through Gown.rule_lines.
If the game changed too (the note's base_hash is not the game's hash any more) the item is a CONFLICT: nothing is overwritten, the window
shows both versions and the player picks Keep game, Take note or Merge in Obsidian.
]]

local C = require('gr_vault_core')
local D = require('gr_vault_down')

local U = { VERSION = 1 }

U.items = {}      -- key (rel#block) -> item
U.order = {}      -- keys in the order they were found
U.deps = {}
U.stats = { scanned = 0, errors = 0, lastErr = nil, accepted = 0, rejected = 0 }
U.rr = 0          -- round robin cursor
U.lastPoll = -1000
U.queue = {}      -- rels waiting for a full read (window open, /gambit vault pull)
U.notes = {}      -- rel -> { errors = { text } } for notes that could not be read

-- deps: { now = fn, in_combat = fn, root = fn -> vault root with marker or nil, can_apply = fn(meta, blockId, change) -> bool, why,
--         apply = fn(meta, blockId, change) -> ok, why, phrase_ok = fn(kind, text) -> ok, why (optional wording check),
--         begin_item = fn(meta, blockId, changes) -> ok, why and end_item = fn(meta, blockId, ok) -> ok, why (optional, see U.accept) }
function U.init(deps) U.deps = deps or {} end

local function now() return U.deps.now and U.deps.now() or os.time() end

-- ---------------------------------------------------------------- parse: the gambit text format (docs/GAMBIT_TEXT_FORMAT.md)
local KEYS = { label = true, target = true, when = true, ['do'] = true, set = true, level = true, ooc = true, why = true, notes = true,
    sub = true, group = true, tier = true, history = true, on = true, off = true, ['next'] = true }
local OOC = { fight = true, ['out of combat'] = true, both = true }
local MOVE_WORDS = { 'move to', 'face ', 'engage', 'approach', 'follow', 'retreat', 'step ', 'run to', 'backline', 'walk', 'turn to' }

local function strip_note(v)
    v = v:gsub('%s+#.*$', ''):gsub('^%s+', ''):gsub('%s+$', '')
    return v
end

-- rows, errors ({ line, text }); `scope` is 'mate' | 'player' | 'gear'
function U.parse_gambits(fence, scope)
    local rows, errors, seen = {}, {}, {}
    local cur
    local n = 0
    local function err(line, text) errors[#errors + 1] = { line = line, text = text } end
    local function close()
        if not cur then return end
        if cur.fields['do'] == nil or cur.fields['do'] == '' then err(cur.line, 'gambit ' .. cur.id .. ' has no "do:" line') end
        if cur.fields.level then
            local lv = tonumber(cur.fields.level)
            if not lv or lv ~= math.floor(lv) or lv < 1 or lv > 99 then err(cur.line, 'level must be a whole number from 1 to 99 (gambit ' .. cur.id .. ')') end
        end
        if cur.fields.ooc and not OOC[cur.fields.ooc:lower()] then err(cur.line, 'ooc must be fight, out of combat or both (gambit ' .. cur.id .. ')') end
        if scope == 'player' then
            if cur.fields['next'] then err(cur.line, 'PC gambits have no "next" word (gambit ' .. cur.id .. ')') end
            local blob = ((cur.fields['do'] or '') .. ' ' .. (cur.fields.target or '')):lower()
            for _, w in ipairs(MOVE_WORDS) do
                if blob:find(w, 1, true) then err(cur.line, 'your own character never moves, faces or targets from a gambit (gambit ' .. cur.id .. ')') break end
            end
        end
        rows[#rows + 1] = cur
        cur = nil
    end
    local lineNo = 0
    for raw in (tostring(fence or '') .. '\n'):gmatch('(.-)\r?\n') do
        lineNo = lineNo + 1
        local line = raw:gsub('^%s+', ''):gsub('%s+$', '')
        -- blank lines and notes for people ('#', not '##') are skipped
        if line:sub(1, 2) == '##' then
            close()
            local name, rest = line:match('^##%s*%d*%.?%s*([%w_%-]+)%s*(.*)$')
            if not name then
                err(lineNo, 'a gambit heading looks like "## 1. name  (row, source: gambits, on)"')
            else
                if not name:match('^[a-z][a-z0-9_]*$') or #name > 32 then
                    err(lineNo, 'gambit name "' .. name .. '" must use a to z, 0 to 9 and _, start with a letter, up to 32 characters')
                end
                if seen[name] then err(lineNo, 'gambit name "' .. name .. '" is used twice') end
                seen[name] = true
                local flags = rest:lower()
                local on = true
                if flags:find('%f[%w]off%f[%W]') then on = false end
                n = n + 1
                cur = { id = name, on = on, fields = {}, line = lineNo, index = n }
            end
        elseif cur and line ~= '' and line:sub(1, 1) ~= '#' then
            local k, v = line:match('^([%a][%a ]-)%s*:%s*(.-)%s*$')
            if not k then
                err(lineNo, 'expected "key: value" but found "' .. line:sub(1, 40) .. '"')
            else
                k = k:lower():gsub('%s+$', '')
                v = strip_note(v)
                if k == 'on' then
                    cur.on = (v:lower() == 'yes' or v:lower() == 'on' or v:lower() == 'true')
                elseif k == 'off' then
                    cur.on = false
                elseif KEYS[k] then
                    cur.fields[k] = v
                end -- unknown keys are kept as data by the tools and never executed: ignored here
            end
            -- any other text before the first gambit is a note
        end
    end
    close()
    return rows, errors
end

-- key: value lines (settings, modes, mappings, gear slots). live = the items the game holds ({ key, value, options })
function U.parse_kv(fence, live)
    local items, errors, byKey = {}, {}, {}
    for _, it in ipairs(live or {}) do byKey[it.key] = it end
    local seen, lineNo = {}, 0
    for raw in (tostring(fence or '') .. '\n'):gmatch('(.-)\r?\n') do
        lineNo = lineNo + 1
        local line = raw:gsub('^%s+', ''):gsub('%s+$', '')
        if line ~= '' and line:sub(1, 1) ~= '#' then
            local k, v = line:match('^([^:]-)%s*:%s*(.-)%s*$')
            if not k or k == '' then
                errors[#errors + 1] = { line = lineNo, text = 'expected "key: value"' }
            elseif not byKey[k] then
                errors[#errors + 1] = { line = lineNo, text = '"' .. k .. '" is not one of the keys of this note' }
            elseif seen[k] then
                errors[#errors + 1] = { line = lineNo, text = '"' .. k .. '" appears twice' }
            else
                seen[k] = true
                local opts = byKey[k].options
                if opts and #opts > 0 then
                    local ok = false
                    for _, o in ipairs(opts) do if tostring(o):lower() == v:lower() then ok = true v = tostring(o) break end end
                    if not ok then errors[#errors + 1] = { line = lineNo, text = k .. ' accepts: ' .. table.concat(opts, ', ') } end
                end
                items[#items + 1] = { key = k, value = v }
            end
        end
    end
    return items, errors
end

-- ---------------------------------------------------------------- diff against the live state
local FIELDS = { 'label', 'target', 'when', 'do', 'set', 'level', 'ooc', 'why' }

local function live_field(r, f)
    local v = r[f]
    if v == nil then return '' end
    return D.oneline(v)
end

-- liveRows: ROWS of the down spec; newRows: parsed. Returns the list of changes.
function U.diff_rows(liveRows, newRows)
    local changes = {}
    local liveBy, newBy = {}, {}
    for i, r in ipairs(liveRows or {}) do liveBy[r.id] = { r = r, i = i } end
    for i, r in ipairs(newRows or {}) do newBy[r.id] = { r = r, i = i } end
    for _, r in ipairs(liveRows or {}) do
        if not newBy[r.id] then changes[#changes + 1] = { kind = 'removed', id = r.id } end
    end
    local prev = 'first'
    local finalIds = {}
    for _, r in ipairs(newRows or {}) do finalIds[#finalIds + 1] = r.id end
    for _, r in ipairs(newRows or {}) do
        local before = prev
        prev = r.id
        if not liveBy[r.id] then
            -- `after`: the line above it in the note ('first' when none); `fields`: its wording, for the vocabulary check
            changes[#changes + 1] = { kind = 'added', id = r.id, to = r.fields['do'] or '', after = before, fields = r.fields, on = r.on }
        else
            local lr = liveBy[r.id].r
            if (lr.on and true or false) ~= r.on then changes[#changes + 1] = { kind = 'on', id = r.id, from = lr.on and 'ON' or 'OFF', to = r.on and 'ON' or 'OFF', value = r.on } end
            for _, f in ipairs(FIELDS) do
                local a, b = live_field(lr, f), r.fields[f] or ''
                if f == 'ooc' then a, b = a:lower(), b:lower() end
                if a ~= b then changes[#changes + 1] = { kind = 'field', id = r.id, field = f, from = a, to = b } end
            end
        end
    end
    -- order of the lines both sides have
    local common_live, common_new = {}, {}
    for _, r in ipairs(liveRows or {}) do if newBy[r.id] then common_live[#common_live + 1] = r.id end end
    for _, r in ipairs(newRows or {}) do if liveBy[r.id] then common_new[#common_new + 1] = r.id end end
    for i, id in ipairs(common_new) do
        if common_live[i] ~= id then
            changes[#changes + 1] = { kind = 'order', id = id, from = i, to = i, note = 'the order of the lines changed', final = finalIds }
            break
        end
    end
    return changes
end

function U.diff_kv(liveItems, newItems)
    local changes, liveBy = {}, {}
    for _, it in ipairs(liveItems or {}) do liveBy[it.key] = it end
    for _, it in ipairs(newItems or {}) do
        local l = liveBy[it.key]
        if l and tostring(l.value) ~= it.value then changes[#changes + 1] = { kind = 'kv', key = it.key, from = tostring(l.value), to = it.value } end
    end
    return changes
end

-- ---------------------------------------------------------------- the items
local function put_item(key, item)
    if not U.items[key] then U.order[#U.order + 1] = key end
    local old = U.items[key]
    item.history = (old and old.history or 0) + (old and 1 or 0) -- the newest edit wins; the count shows it was edited again
    U.items[key] = item
    D.pending[key] = true
end

local function drop_item(key)
    if U.items[key] then
        U.items[key] = nil
        for i, k in ipairs(U.order) do if k == key then table.remove(U.order, i) break end end
    end
    D.pending[key] = nil
end

function U.count() return #U.order end

-- the editable rels of the last down pass (each with the blocks that can be edited)
function U.editable()
    local list = {}
    for rel, spec in pairs(D.last or {}) do
        for _, b in ipairs(spec.blocks) do
            if b.edit then list[#list + 1] = rel break end
        end
    end
    table.sort(list)
    return list
end

local function describe(change)
    if change.kind == 'on' then return string.format('%s: %s -> %s', change.id, change.from, change.to) end
    if change.kind == 'field' then return string.format('%s: %s "%s" -> "%s"', change.id, change.field, change.from, change.to) end
    if change.kind == 'added' then return 'new line ' .. change.id end
    if change.kind == 'removed' then return 'removed line ' .. change.id end
    if change.kind == 'order' then return 'the order of the lines changed' end
    if change.kind == 'kv' then return string.format('%s: "%s" -> "%s"', change.key, change.from, change.to) end
    return tostring(change.kind)
end
U.describe = describe

-- reads one note and makes, refreshes or drops the pending items of its editable blocks
function U.scan(rel, nowT)
    local root = U.deps.root and U.deps.root()
    local spec = D.last and D.last[rel]
    if not root or not spec then return 0 end
    local text = C.fs.read(root .. rel, C.cfg.MAX_BYTES)
    U.stats.scanned = U.stats.scanned + 1
    if not text then U.notes[rel] = { errors = { 'the note cannot be read' } } return 0 end
    if #text >= C.cfg.MAX_BYTES then U.notes[rel] = { errors = { 'the note is bigger than 64 KB: not read' } } return 0 end
    U.notes[rel] = nil
    local found = 0
    for _, b in ipairs(spec.blocks) do
        if b.edit then
            local key = rel .. '#' .. b.id
            local cur = C.find_block(text, b.id)
            if not cur then
                U.notes[rel] = { errors = { 'the markers of block "' .. b.id .. '" are gone: the note is not rewritten' } }
            else
                local fence = C.fence(cur.body, b.fmt)
                if fence == nil then
                    put_item(key, { key = key, rel = rel, block = b.id, meta = spec.meta, fmt = b.fmt, errors = { { line = 0, text = 'the ```' .. b.fmt .. ' fence is missing' } },
                        changes = {}, at = nowT, noteText = '', gameText = b.fence, conflict = false })
                    found = found + 1
                elseif C.hash_text(fence) == (cur.attrs.gb_hash or '') then
                    drop_item(key) -- the player's note equals what Gambits wrote: nothing waiting
                else
                    local scope = spec.front and spec.front.scope or 'mate'
                    local changes = {}
                    local errors
                    if b.fmt == 'gambits' then
                        local rows, errs = U.parse_gambits(fence, scope)
                        errors = errs
                        if #errs == 0 then changes = U.diff_rows(b.rows, rows) end
                        -- a wording that is not the window's own text must be checked by the vocabulary hook, if there is one
                        if #errs == 0 and U.deps.phrase_ok then
                            for _, ch in ipairs(changes) do
                                if ch.kind == 'field' and (ch.field == 'target' or ch.field == 'when' or ch.field == 'do') then
                                    local ok, why = U.deps.phrase_ok(ch.field, ch.to)
                                    if not ok then errors[#errors + 1] = { line = 0, text = tostring(why or ('"' .. ch.to .. '" is not in the vocabulary')) } end
                                end
                            end
                        end
                    else
                        local items, errs = U.parse_kv(fence, b.items)
                        errors = errs
                        if #errs == 0 then changes = U.diff_kv(b.items, items) end
                    end
                    if #errors == 0 and #changes == 0 then
                        -- only formatting differs: nothing to accept; the next down pass rewrites the block
                        drop_item(key)
                        D.replaceOk[key] = true
                        D.lastHash[key] = nil
                    else
                        for _, ch in ipairs(changes) do
                            local can, why = false, nil
                            if U.deps.can_apply then can, why = U.deps.can_apply(spec.meta, b.id, ch) end
                            ch.can, ch.why = can == true, why
                        end
                        put_item(key, { key = key, rel = rel, block = b.id, meta = spec.meta, fmt = b.fmt, errors = errors, changes = changes, at = nowT,
                            noteText = fence, gameText = b.fence, conflict = b.hash ~= (cur.attrs.base_hash or ''), liveHash = b.hash })
                    end
                    found = found + 1
                end
            end
        end
    end
    return found
end

-- one note per call: the round robin poll
function U.poll(nowT, inCombat)
    if inCombat or not C.cfg.on or not C.cfg.up then return false end
    if nowT - U.lastPoll < C.cfg.POLL_GAP then return false end
    U.lastPoll = nowT
    local list = U.editable()
    if #list == 0 then return false end
    U.rr = (U.rr % #list) + 1
    pcall(U.scan, list[U.rr], nowT)
    return true
end

-- window open / /gambit vault pull: every editable note, one per tick (U.tick)
function U.request_full()
    U.queue = U.editable()
    if #U.queue > C.cfg.MAX_EDITABLE then for i = #U.queue, C.cfg.MAX_EDITABLE + 1, -1 do U.queue[i] = nil end end
end

function U.tick(nowT, inCombat)
    if inCombat or not C.cfg.on or not C.cfg.up then return end
    if #U.queue > 0 and nowT - (U.lastQueued or -1000) >= C.cfg.NOTE_GAP then
        U.lastQueued = nowT
        local rel = table.remove(U.queue, 1)
        pcall(U.scan, rel, nowT)
    else
        U.poll(nowT, inCombat)
    end
end

-- ---------------------------------------------------------------- Accept / Reject / conflict choices
function U.acceptable(item)
    if not item then return false, 'nothing here' end
    if #item.errors > 0 then return false, 'the note has errors: fix them in Obsidian first' end
    if item.conflict then return false, 'the game changed too: choose Keep game or Take note first' end
    if #item.changes == 0 then return false, 'no change' end
    for _, ch in ipairs(item.changes) do
        if not ch.can then return false, 'cannot be applied from the vault: ' .. describe(ch) .. (ch.why and (' (' .. ch.why .. ')') or '') .. '. Change it in the window.' end
    end
    return true
end

-- the player's click. Applies through the hook, never anything else. Returns ok, message
function U.accept(key, byClick)
    local item = U.items[key]
    if byClick ~= true then return false, 'accept needs a click in the window' end -- nothing but the button passes true
    local ok, why = U.acceptable(item)
    if not ok then return false, why end
    if not U.deps.apply then return false, 'nothing is wired to apply this' end
    -- begin_item / end_item (optional): the hook collects the engine lines of the whole item and sends them only when every change was
    -- planned (all or nothing); a hook without them applies change by change
    if U.deps.begin_item then
        local okB, whyB = U.deps.begin_item(item.meta, item.block, item.changes)
        if okB == false then return false, tostring(whyB or 'cannot be applied right now') end
    end
    for _, ch in ipairs(item.changes) do
        local okA, whyA = U.deps.apply(item.meta, item.block, ch)
        if not okA then
            if U.deps.end_item then U.deps.end_item(item.meta, item.block, false) end
            return false, 'stopped at ' .. describe(ch) .. ': ' .. tostring(whyA or 'refused')
        end
    end
    if U.deps.end_item then
        local okE, whyE = U.deps.end_item(item.meta, item.block, true)
        if okE == false then return false, tostring(whyE or 'the engine link refused it') end
    end
    U.stats.accepted = U.stats.accepted + 1
    drop_item(key)
    D.settle[key] = now() + 8 -- the engine's answer takes a moment; the note is rewritten from the game afterwards
    D.lastHash[key] = nil
    return true, 'applied ' .. #item.changes .. ' change(s)'
end

local function save_rejected(item, why)
    local root = U.deps.root and U.deps.root()
    if not root then return false end
    local name = (item.rel:gsub('[/\\]', '__')) .. '-' .. item.block .. '.txt'
    local day = os.date('%Y-%m-%d')
    local text = '# ' .. why .. ' ' .. os.date('%Y-%m-%dT%H:%M:%S') .. '\n' .. tostring(item.noteText or '') .. '\n'
    return C.write_atomic(root .. C.STATE_DIR .. '/rejected/' .. day .. '/' .. name, text)
end

-- Reject: the first call asks (returns 'confirm'), the second (confirmed = true) keeps a copy of the player's version and lets the note take the game version
function U.reject(key, confirmed)
    local item = U.items[key]
    if not item then return false, 'nothing here' end
    if not confirmed then return 'confirm', 'Replace the note with the game version? A copy of your version is kept.' end
    if not save_rejected(item, 'rejected') then return false, 'could not keep a copy of your version: nothing was replaced' end
    U.stats.rejected = U.stats.rejected + 1
    drop_item(key)
    D.replaceOk[key] = true
    D.lastHash[key] = nil
    return true, 'the note takes the game version at the next write'
end

-- conflict: Keep game (a copy of the note version is kept), Take note (the diff is against the NEW game state), Merge in Obsidian
function U.keep_game(key)
    local item = U.items[key]
    if not item then return false, 'nothing here' end
    return U.reject(key, true)
end

function U.take_note(key)
    local item = U.items[key]
    if not item then return false, 'nothing here' end
    item.conflict = false -- the diff was made against the current game state already
    return true, 'now compared with the current game: review and accept'
end

function U.merge(key)
    local item = U.items[key]
    local root = U.deps.root and U.deps.root()
    if not item or not root then return false, 'nothing here' end
    local text = C.fs.read(root .. item.rel, 512 * 1024)
    if not text then return false, 'the note cannot be read' end
    local id = item.block .. '-game'
    if C.find_block(text, id) then return true, 'the game version is already in the note' end
    local block = C.render_block(id, '```' .. (item.fmt or 'gambits') .. '\n' .. tostring(item.gameText or '') .. '\n```', { fmt = item.fmt, edit = 0 })
    text = text:gsub('%s*$', '') .. '\n\n' .. block .. '\n'
    local ok = C.write_atomic(root .. item.rel, text)
    if not ok then return false, 'the note could not be written' end
    item.merged = true
    return true, 'the game version was added as block "' .. id .. '" in the note'
end

-- ---------------------------------------------------------------- persistence (survives a restart)
function U.save()
    local root = U.deps.root and U.deps.root()
    if not root then return false end
    local out = {}
    for _, key in ipairs(U.order) do
        local it = U.items[key]
        out[#out + 1] = { key = key, rel = it.rel, block = it.block, at = it.at, conflict = it.conflict, changes = #it.changes, errors = #it.errors }
    end
    return C.save_json(root, 'pending.json', { v = 1, items = out })
end

-- a restored list only tells the window "N changes were waiting"; the notes are scanned again, which rebuilds the real items
function U.restore_count()
    local root = U.deps.root and U.deps.root()
    if not root then return 0 end
    local data = C.load_json(root, 'pending.json')
    return data and type(data.items) == 'table' and #data.items or 0
end

return U
