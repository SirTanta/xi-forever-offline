--[[
gr_vault_words.lua: from the wording of a vault note back to engine ids (docs/design/VAULT.md section 2.4). Pure Lua, sends nothing.

The note shows the window's own display text (label, target, when, do, level, ooc, set). Only wording that maps to exactly one id of the CLOSED
vocabulary (the generated engine rows of the job, gr_engine_rows.lua) is turned back into an id. Anything else comes back as nil, "why" and
the line stays refused with that reason: the vault never guesses.

  vocab   = the job's engine rows: { id, label, minLevel, ooc, target (id), targetText, conditionSentence, actionName, action = { type, args },
            keys = { hp = 70 } }
  idx     = W.index(vocab, cmd_id)   cmd_id(type, args) -> the command form of an action (gr_rowsview R.cmd_id), optional
]]

local W = { VERSION = 1, MAX_LINE = 118 }

local function norm(s)
    s = tostring(s or ''):lower():gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', '')
    return s
end
W.norm = norm

local function add(map, key, value)
    if key == '' then return end
    map[key] = map[key] or {}
    map[key][value] = true
end

function W.index(vocab, cmd_id)
    local idx = { byId = {}, targets = {}, actions = {} }
    for _, r in ipairs(vocab or {}) do
        if r.id then
            idx.byId[r.id] = r
            if type(r.target) == 'string' and r.target:match('^[%w_]+$') then add(idx.targets, norm(r.targetText), r.target) end
            if cmd_id and type(r.action) == 'table' and r.action.type then
                local ok, cid = pcall(cmd_id, r.action.type, r.action.args or {})
                if ok and type(cid) == 'string' and not cid:find('%s') then add(idx.actions, norm(r.actionName), cid) end
            end
        end
    end
    return idx
end

local function only(set)
    local one
    for k in pairs(set or {}) do
        if one then return nil, 'ambiguous' end
        one = k
    end
    return one
end

-- the engine target id of a target wording
function W.target_id(idx, text)
    local id, why = only(idx.targets[norm(text)])
    if id then return id end
    if why == 'ambiguous' then return nil, 'the target "' .. tostring(text) .. '" matches more than one engine target' end
    return nil, 'the target "' .. tostring(text) .. '" is not a target of the vocabulary for this job'
end

-- the command form of an action (id or id(k=v,...)) of an action wording
function W.action_id(idx, text)
    local id, why = only(idx.actions[norm(text)])
    if id then return id end
    if why == 'ambiguous' then return nil, 'the action "' .. tostring(text) .. '" matches more than one engine action' end
    return nil, 'the action "' .. tostring(text) .. '" is not an action of the vocabulary for this job'
end

function W.level(text)
    local n = tonumber(text)
    if not n or n ~= math.floor(n) or n < 1 or n > 99 then return nil, 'level must be a whole number from 1 to 99' end
    return n
end

local OOC = { fight = 'fight', both = 'both', ['out of combat'] = 'ooc' }
function W.ooc(text)
    local w = OOC[norm(text)]
    if not w then return nil, 'ooc must be fight, out of combat or both' end
    return w
end

-- a label as one word of a command (`_` is a space, anything else outside the plain set is written %XX)
function W.label(text)
    text = tostring(text or ''):gsub('^%s+', ''):gsub('%s+$', '')
    if text == '' then return nil, 'a label cannot be empty' end
    if text:find('_', 1, true) or text:find('%', 1, true) then return nil, 'a label cannot hold _ or %' end
    if text:find('[%c]') then return nil, 'a label is one line of plain text' end
    local out = text:gsub(' ', '_'):gsub('[^%w_@%.%-:+]', function(c) return string.format('%%%02X', c:byte()) end)
    return out
end

-- "hp 70, mp 30" -> { { 'hp', 70 }, { 'mp', 30 } }; every key must be one the vocabulary row holds and every value a number
function W.set_pairs(text, row)
    local out = {}
    local seen = {}
    text = tostring(text or '')
    if text:gsub('%s', '') == '' then return out end
    for part in (text .. ','):gmatch('%s*(.-)%s*,') do
        if part ~= '' then
            local k, v = part:match('^([%a_][%w_]*)%s+(%-?[%d%.]+)$')
            if not k then return nil, 'a "set" item looks like "hp 70" (word, then a number)' end
            if seen[k] then return nil, '"' .. k .. '" appears twice in set' end
            seen[k] = true
            if not (row and type(row.keys) == 'table' and row.keys[k] ~= nil) then
                return nil, '"' .. k .. '" is not a number this line holds'
            end
            out[#out + 1] = { k, tonumber(v) }
        end
    end
    return out
end

-- the numbers a vocabulary row holds, as a comparable text: "hp 70, mp 30"
function W.keys_text(keys)
    local out = {}
    for k, v in pairs(keys or {}) do out[#out + 1] = tostring(k) .. ' ' .. tostring(v) end
    table.sort(out)
    return table.concat(out, ', ')
end

-- true when the wording of an added line is the vocabulary's own (label, target, when, do); returns false, why otherwise
function W.same_as_vocab(row, fields)
    local pairs_ = { { 'label', row.label }, { 'target', row.targetText }, { 'when', row.conditionSentence }, { 'do', row.actionName } }
    for _, p in ipairs(pairs_) do
        local got = fields[p[1]]
        if got ~= nil and got ~= '' and norm(got) ~= norm(p[2]) then
            return false, 'the ' .. p[1] .. ' of an added line must be the vocabulary\'s own words ("' .. tostring(p[2] or '') .. '"): add the line first, then change it'
        end
    end
    local set = fields.set
    if set ~= nil and set ~= '' and norm(set) ~= norm(W.keys_text(row.keys)) then
        return false, 'the numbers of an added line must be the vocabulary\'s own: add the line first, then change them'
    end
    return true
end

return W
