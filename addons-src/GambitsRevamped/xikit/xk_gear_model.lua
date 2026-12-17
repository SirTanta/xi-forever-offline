--[[
xk_gear_model.lua (xikit): the data behind the Gear view of a mate. PURE: no ImGui, no file access of its own (the store gets its file functions).

  Wiring  1. the server answers a panel request with `gv|...` lines (core/server/sq_gearview.lua); the window gives each one to G.feed(payload)
          2. the window asks with the command lines of G.req (open, try, pick, apply, clear): one line each, carried by the silent transport

  G = require('xk_gear_model').new()
  G.feed(payload)                        one line without the tag; true when it was a gear line
  G.mate(slot)                           { name, main, mainLevel, sub, subLevel, out, job, live, vit = { HP = {now, max}, MP }, worn = { [e] = { id, name } },
                                           stats = { [key] = { base, bonus } }, items = { [e] = { list, done } }, result, rev }
  G.choose(slot, e, id, name)            put a piece (id 0 = take off) in the selection; a piece she already wears there is not a change
  G.outfit(slot)                         what the slots show: worn, with the selection laid over it
  G.changes(slot)                        the selection as a sorted list { { e, id, name } }
  G.revert(slot)                         drop the selection
  G.req.open(slot) / try(slot) -> lines / pick(slot, e, flags) / apply(slot) / clear(slot)     the command lines
  G.rows(slot)                           the stats block in order: { { key, label, group, base, bonus, total } }
  G.compare(a, b)                        the difference of two pieces in the game's words: { text, parts = { { label, delta } } }
  G.snapshot(slot)                       plain data for the notes folder: name, jobs, worn names, stats totals

  S = G.Sets.new({ read = fn(path), write = fn(path, text) }, path)          the saved sets per mate and job, and the gear history
  S.list(mate, job) / S.get(mate, job, name) / S.save(mate, job, name, outfit) / S.delete(mate, job, name) / S.history(mate, job) / S.note(mate, job, text, when)
]]

local G = { VERSION = 1 }

-- the slots of the game's equipment data (the numbers the server uses) and the 4 x 4 grid of the game's own equipment window
G.SLOT = { [0] = 'main', 'sub', 'range', 'ammo', 'head', 'body', 'hands', 'legs', 'feet', 'neck', 'waist', 'ear1', 'ear2', 'ring1', 'ring2', 'back' }
G.LABEL = { [0] = 'Main', 'Sub', 'Range', 'Ammo', 'Head', 'Body', 'Hands', 'Legs', 'Feet', 'Neck', 'Waist', 'Ear', 'Ear', 'Ring', 'Ring', 'Back' }
G.GRID = { { 0, 1, 2, 3 }, { 4, 9, 11, 12 }, { 5, 6, 13, 14 }, { 15, 10, 7, 8 } }
G.SLOT_ID = {}
for e = 0, 15 do G.SLOT_ID[G.SLOT[e]] = e end

-- the stats block, the game's order: the seven attributes, then the combat numbers, then the resists
G.ATTRS = { 'STR', 'DEX', 'VIT', 'AGI', 'INT', 'MND', 'CHR' }
G.COMBAT = { 'Attack', 'Defense', 'Accuracy', 'Evasion', 'Ranged attack', 'Ranged accuracy' }
G.RESISTS = { 'FIRE', 'ICE', 'WIND', 'EARTH', 'THUNDER', 'WATER', 'LIGHT', 'DARK' }
G.RESIST_LABEL = { FIRE = 'Fire', ICE = 'Ice', WIND = 'Wind', EARTH = 'Earth', THUNDER = 'Thunder', WATER = 'Water', LIGHT = 'Light', DARK = 'Dark' }
G.ORDER = {}
for _, k in ipairs(G.ATTRS) do G.ORDER[#G.ORDER + 1] = k end
for _, k in ipairs(G.COMBAT) do G.ORDER[#G.ORDER + 1] = k end
for _, k in ipairs({ 'HP', 'MP' }) do G.ORDER[#G.ORDER + 1] = k end
for _, k in ipairs(G.RESISTS) do G.ORDER[#G.ORDER + 1] = k end
local GROUP = {}
for _, k in ipairs(G.ATTRS) do GROUP[k] = 'attr' end
for _, k in ipairs(G.COMBAT) do GROUP[k] = 'combat' end
for _, k in ipairs({ 'HP', 'MP' }) do GROUP[k] = 'vital' end
for _, k in ipairs(G.RESISTS) do GROUP[k] = 'resist' end

-- the item stat each mod id stands for, in the words the game uses (the same ids as the server's modifier enum)
G.MOD_LABEL = { [1] = 'DEF', [2] = 'HP', [5] = 'MP', [8] = 'STR', [9] = 'DEX', [10] = 'VIT', [11] = 'AGI', [12] = 'INT', [13] = 'MND', [14] = 'CHR',
    [15] = 'Fire res', [16] = 'Ice res', [17] = 'Wind res', [18] = 'Earth res', [19] = 'Thunder res', [20] = 'Water res', [21] = 'Light res', [22] = 'Dark res',
    [23] = 'Attack', [24] = 'Ranged attack', [25] = 'Accuracy', [26] = 'Ranged accuracy', [68] = 'Evasion',
    [27] = 'Enmity', [28] = 'Magic attack', [30] = 'Magic accuracy', [48] = 'WS accuracy', [73] = 'Store TP', [112] = 'Healing skill', [113] = 'Enhancing skill',
    [114] = 'Enfeebling skill', [119] = 'Singing', [120] = 'String', [121] = 'Wind instrument', [165] = 'Crit rate', [170] = 'Fast cast', [288] = 'Double attack',
    [302] = 'Triple attack', [369] = 'Refresh', [370] = 'Regen', [374] = 'Cure potency', [384] = 'Haste', [433] = 'Minne', [434] = 'Minuet', [435] = 'Paeon',
    [436] = 'Requiem', [437] = 'Threnody', [438] = 'Madrigal', [439] = 'Mambo', [440] = 'Lullaby', [441] = 'Etude', [442] = 'Ballad', [443] = 'March',
    [444] = 'Finale', [445] = 'Carol', [446] = 'Mazurka', [447] = 'Elegy', [448] = 'Prelude', [449] = 'Hymnus', [450] = 'Virelai', [451] = 'Scherzo', [452] = 'All songs', [454] = 'Song duration', [455] = 'Song cast time',
    [29] = 'Magic defense', [31] = 'Magic evasion', [71] = 'MP while healing', [110] = 'Parrying', [289] = 'Subtle blow', [291] = 'Counter', [296] = 'Conserve MP', [365] = 'Snapshot', [453] = 'Max songs' }
-- every stat of a piece, in words (xk_gear_stats.lua): the ordered ones first, then all the rest the server sent
function G.stat_list(mods)
    local ok, S = pcall(require, 'xikit.xk_gear_stats')
    if not (ok and type(S) == 'table') then ok, S = pcall(require, 'xk_gear_stats') end
    if not (ok and type(S) == 'table') then return {} end
    return S.list(mods, G.MOD_ORDER, G.MOD_LABEL)
end
G.MOD_ORDER = { 1, 8, 9, 10, 11, 12, 13, 14, 23, 25, 26, 24, 68, 2, 5, 15, 16, 17, 18, 19, 20, 21, 22,
    28, 30, 48, 73, 165, 288, 302, 384, 170, 374, 369, 370, 27, 112, 113, 114, 119, 120, 121, 452, 442, 443, 434, 438, 433, 435, 436, 437, 439, 440, 441, 444, 445, 446, 447, 448, 449, 450, 451, 453, 454, 455, 29, 31, 289, 291, 296, 365, 110, 71 }

-- ---------------------------------------------------------------- text helpers
local function split(s, sep)
    local out = {}
    s = tostring(s or '')
    local from = 1
    while true do
        local at = s:find(sep, from, true)
        if not at then out[#out + 1] = s:sub(from) break end
        out[#out + 1] = s:sub(from, at - 1)
        from = at + #sep
    end
    return out
end
G.split = split

function G.pretty(name)
    name = tostring(name or ''):gsub('_', ' ')
    return (name:gsub('(%a)([%w\']*)', function(a, b) return a:upper() .. b end))
end

local function num(v) return tonumber(v) end

-- "8:2;15:5" -> { [8] = 2, [15] = 5 }
function G.parse_mods(text)
    local out = {}
    for m, v in tostring(text or ''):gmatch('(%d+):(%-?%d+)') do out[tonumber(m)] = tonumber(v) end
    return out
end

-- the difference of two pieces (b replaces a; either may be nil = nothing worn): the stats that change, in the game's words ("+3 STR, -2 DEF")
function G.compare(a, b)
    local ma = a and (a.mods or (a.packed and G.parse_mods(a.packed))) or {}
    local mb = b and (b.mods or (b.packed and G.parse_mods(b.packed))) or {}
    -- every stat that changes, not only the ordered ones; per-10000 stats print as percent (xk_gear_stats.lua)
    local diff = {}
    for m, v in pairs(ma) do diff[m] = (diff[m] or 0) - v end
    for m, v in pairs(mb) do diff[m] = (diff[m] or 0) + v end
    local ok, S = pcall(require, 'xikit.xk_gear_stats')
    if not (ok and type(S) == 'table') then S = select(2, pcall(require, 'xk_gear_stats')) end
    local parts, words = {}, {}
    for _, row in ipairs(G.stat_list(diff)) do
        parts[#parts + 1] = { label = row.label, delta = row.value, mod = row.id }
        words[#words + 1] = (S and S.value_text and S.value_text(row.id, row.value) or string.format('%+d', row.value)) .. ' ' .. row.label
    end
    return { text = table.concat(words, ', '), parts = parts }
end

-- the stats of everything she has on with this set: the set's piece in each slot it names, what she wears in the others.
function G.set_totals(outfit, worn, mods_of)
    local sum, unknown, pieces = {}, 0, 0
    for e = 0, 15 do
        local want, have = outfit and outfit[e], worn and worn[e]
        local mods
        if want and (want.id or 0) ~= (have and have.id or 0) then
            if (want.id or 0) ~= 0 then
                mods = mods_of(e, want.id)
                if mods then pieces = pieces + 1 else unknown = unknown + 1 end
            end
        elseif have then
            mods, pieces = have.mods, pieces + 1
        end
        for m, v in pairs(mods or {}) do sum[m] = (sum[m] or 0) + v end
    end
    local parts = {}
    for _, m in ipairs(G.MOD_ORDER) do
        if (sum[m] or 0) ~= 0 then parts[#parts + 1] = { label = G.MOD_LABEL[m], delta = sum[m], mod = m } end
    end
    return parts, unknown, pieces
end

-- every stat a whole set changes against what is worn (a slot the set does not name keeps its piece). mods_of(e, id) gives a piece's data.
-- Returns the parts in the game's order and how many pieces could not be read.
function G.set_changes(outfit, worn, mods_of)
    local sum, unknown = {}, 0
    for e = 2, 15 do
        local want, have = outfit and outfit[e], worn and worn[e]
        if want and (want.id or 0) ~= (have and have.id or 0) then
            local new = (want.id or 0) ~= 0 and mods_of(e, want.id) or nil
            if (want.id or 0) ~= 0 and not new then
                unknown = unknown + 1
            else
                for m, v in pairs(new or {}) do sum[m] = (sum[m] or 0) + v end
                for m, v in pairs(have and have.mods or {}) do sum[m] = (sum[m] or 0) - v end
            end
        end
    end
    local parts = {}
    for _, m in ipairs(G.MOD_ORDER) do
        if (sum[m] or 0) ~= 0 then parts[#parts + 1] = { label = G.MOD_LABEL[m], delta = sum[m], mod = m } end
    end
    return parts, unknown
end

-- ---------------------------------------------------------------- the model
function G.new()
    local self = { mates = {}, sel = {}, rev = 0, lines = 0 }

    local function mate(slot)
        slot = tonumber(slot)
        local m = self.mates[slot]
        if not m then
            m = { slot = slot, vit = {}, worn = {}, stats = {}, items = {}, rev = 0 }
            self.mates[slot] = m
        end
        return m
    end
    self.mate = mate

    local function sel(slot)
        slot = tonumber(slot)
        self.sel[slot] = self.sel[slot] or {}
        return self.sel[slot]
    end

    function self.feed(payload)
        payload = tostring(payload or '')
        if payload:sub(1, 3) ~= 'gv|' then return false end
        local f = split(payload, '|')
        local slot, kind = num(f[2]), f[3]
        if not slot or not kind then return false end
        self.lines = self.lines + 1
        local m = mate(slot)
        local inc = m.inc
        if kind == 'hdr' then
            inc = { full = true, vit = {}, worn = {}, pend = {}, stats = {}, head = {
                name = f[4], main = f[5], mainLevel = num(f[6]) or 0, sub = (f[7] ~= '-' and f[7]) or nil, subLevel = num(f[8]) or 0,
                out = f[9] == '1', job = num(f[10]), live = num(f[11]) or 0 } }
            m.inc = inc
            return true
        end
        if kind == 'it' then
            local e = num(f[4])
            local box = m.items[e]
            if not box or box.done then box = { list = {}, done = false } m.items[e] = box end
            box.list[#box.list + 1] = { id = num(f[5]), level = num(f[6]) or 0, ok = f[7] == '1', name = f[8], packed = f[9] or '', mods = G.parse_mods(f[9]) }
            return true
        end
        if kind == 'ite' then
            local e = num(f[4])
            if e and e >= 0 then
                local box = m.items[e] or { list = {} }
                box.done, box.total = true, num(f[5]) or #box.list
                m.items[e] = box
            end
            m.rev = m.rev + 1
            return true
        end
        if kind == 'applied' then
            -- the refusals arrive just before this line
            m.result = { changed = num(f[4]) or 0, refused = num(f[5]) or 0, live = num(f[6]) or 0, refuse = m.refuseIn or {}, at = self.lines }
            m.refuseIn = nil
            self.sel[slot] = {}
            return true
        end
        if kind == 'refuse' then
            m.refuseIn = m.refuseIn or {}
            m.refuseIn[num(f[4])] = f[5]
            return true
        end
        -- the rest build one answer: lines of an answer without a header (the answer of `try`) replace the selection and the stats only
        inc = inc or { full = false, pend = {}, stats = {}, vit = {}, worn = {} }
        m.inc = inc
        if kind == 'vit' then
            inc.vit[f[4]] = { now = num(f[5]) or 0, max = num(f[6]) or 0 }
        elseif kind == 'eq' then
            inc.worn[num(f[4])] = { id = num(f[5]), name = f[6], mods = G.parse_mods(f[7]) }
        elseif kind == 'pend' then
            inc.pend[num(f[4])] = { id = num(f[5]), name = f[6], mods = G.parse_mods(f[7]) }
        elseif kind == 'st' then
            inc.stats[f[4]] = { base = (f[5] ~= '-') and num(f[5]) or nil, bonus = num(f[6]) or 0 }
        elseif kind == 'end' then
            if inc.full then
                local h = inc.head
                for k, v in pairs(h) do m[k] = v end
                m.vit, m.worn = inc.vit, inc.worn
                -- an `open` answer starts from what she wears: the selection is gone on the server and here
                self.sel[slot] = {}
            end
            m.stats, m.pendNow = inc.stats, inc.pend
            m.inc = nil
            m.rev = m.rev + 1
            self.rev = self.rev + 1
            m.answered = true
        else
            return false
        end
        return true
    end

    -- ------------------------------------------------------------ the selection
    function self.choose(slot, e, id, name, mods)
        local s = sel(slot)
        local worn = mate(slot).worn[e]
        if (worn and worn.id or 0) == (id or 0) then s[e] = nil else s[e] = { id = id or 0, name = name or '', mods = mods or {} } end
        mate(slot).result = nil
        self.rev = self.rev + 1
    end
    function self.selected(slot, e) return self.sel[tonumber(slot)] and self.sel[tonumber(slot)][e] or nil end
    function self.outfit(slot)
        local out = {}
        for e, w in pairs(mate(slot).worn) do out[e] = w end
        for e, s in pairs(self.sel[tonumber(slot)] or {}) do
            if s.id == 0 then out[e] = nil else out[e] = s end
        end
        return out
    end
    function self.changes(slot)
        local list = {}
        for e, s in pairs(self.sel[tonumber(slot)] or {}) do list[#list + 1] = { e = e, id = s.id, name = s.name } end
        table.sort(list, function(a, b) return a.e < b.e end)
        return list
    end
    function self.dirty(slot) return next(self.sel[tonumber(slot)] or {}) ~= nil end
    function self.revert(slot) self.sel[tonumber(slot)] = {} self.rev = self.rev + 1 end
    -- take a whole set as the selection (a slot the set leaves out stays as she wears it)
    function self.load_outfit(slot, outfit)
        self.sel[tonumber(slot)] = {}
        for e = 0, 15 do
            local it = outfit[e]
            if it ~= nil then self.choose(slot, e, it.id, it.name) end
        end
    end

    -- ------------------------------------------------------------ the command lines (each at most the transport's 120 characters)
    local function head(slot) return string.format('!squad profile %d gv ', slot) end
    self.req = {}
    function self.req.open(slot) return head(slot) .. 'open' end
    function self.req.clear(slot) return head(slot) .. 'clear' end
    function self.req.apply(slot) return head(slot) .. 'apply' end
    function self.req.pick(slot, e, flags)
        flags = tostring(flags or '')
        return head(slot) .. 'pick ' .. e .. (flags ~= '' and (' ' .. flags) or '')
    end
    -- the selection as one or more lines: `try` (replaces) then `add` (extends), seven pieces to a line
    function self.req.try(slot)
        local list = self.changes(slot)
        if #list == 0 then return { head(slot) .. 'try -' } end
        local out, i = {}, 1
        while i <= #list do
            local parts = {}
            for j = i, math.min(i + 6, #list) do parts[#parts + 1] = list[j].e .. ':' .. list[j].id end
            out[#out + 1] = head(slot) .. (i == 1 and 'try ' or 'add ') .. table.concat(parts, ',')
            i = i + 7
        end
        return out
    end

    -- ------------------------------------------------------------ what the window shows
    function self.rows(slot)
        local m = mate(slot)
        local out = {}
        for _, key in ipairs(G.ORDER) do
            local s = m.stats[key]
            if s then
                out[#out + 1] = { key = key, label = G.RESIST_LABEL[key] or key, group = GROUP[key], base = s.base, bonus = s.bonus,
                    total = s.base ~= nil and (s.base + s.bonus) or nil }
            end
        end
        return out
    end

    -- plain data for the notes folder: the last answer with the gear she wears, no selection
    function self.snapshot(slot)
        local m = mate(slot)
        local out = { name = m.name, main = m.main, mainLevel = m.mainLevel, sub = m.sub, subLevel = m.subLevel, live = m.live, worn = {}, stats = {} }
        for e = 0, 15 do
            local w = m.worn[e]
            if w then out.worn[#out.worn + 1] = { slot = G.SLOT[e], id = w.id, name = G.pretty(w.name) } end
        end
        for _, r in ipairs(self.rows(slot)) do out.stats[#out.stats + 1] = { key = r.key, total = r.total, bonus = r.bonus } end
        out.hp, out.mp = m.vit.HP and m.vit.HP.max, m.vit.MP and m.vit.MP.max
        return out
    end

    return self
end

-- ---------------------------------------------------------------- the saved sets and the history of one mate (a small text file, one line each)
--   set|<mate>|<job>|<set>|<e>:<id>:<name>;<e>:<id>:<name>      hist|<mate>|<job>|<when>|<text>
--   (ord|... lines are mate gear orders of another window: never parsed here, kept as they are on every write)
G.Sets = {}
local function safe(s) return (tostring(s or ''):gsub('[|;\r\n]', ' '):gsub('^%s+', ''):gsub('%s+$', '')) end
G.Sets.MAX_HISTORY = 40
G.Sets.MAX_SETS = 40

function G.Sets.new(fs, path, sibling)
    local self = { sets = {}, hist = {}, baks = {}, loaded = false, path = path, sibling = sibling, failures = 0 }

    -- the sets saved by the OTHER window (two add-ons that share this kit each keep a file in their own folder): read, never written there, and
    -- only the sets this file does not have by that name; a set of this file always wins
    local function load_sibling()
        if not sibling or sibling == path then return end
        local text = fs and fs.read and fs.read(sibling) or nil
        if type(text) ~= 'string' then return end
        for line in text:gmatch('[^\r\n]+') do
            local f = split(line, '|')
            if f[1] == 'set' and f[2] and f[3] and f[4] and not self.sets[f[2] .. '|' .. f[3] .. '|' .. f[4]] then
                local box = {}
                for piece in tostring(f[5] or ''):gmatch('[^;]+') do
                    local e, id, name = piece:match('^(%d+):(%d+):(.*)$')
                    if e then box[tonumber(e)] = { id = tonumber(id), name = name } end
                end
                self.sets[f[2] .. '|' .. f[3] .. '|' .. f[4]] = { mate = f[2], job = f[3], name = f[4], outfit = box }
            end
        end
    end

    local function load()
        if self.loaded then return end
        self.loaded = true
        local text = fs and fs.read and fs.read(path) or nil
        if type(text) ~= 'string' then text = '' end
        for line in text:gmatch('[^\r\n]+') do
            local f = split(line, '|')
            if f[1] == 'set' and f[2] and f[3] and f[4] then
                local box = {}
                for piece in tostring(f[5] or ''):gmatch('[^;]+') do
                    local e, id, name = piece:match('^(%d+):(%d+):(.*)$')
                    if e then box[tonumber(e)] = { id = tonumber(id), name = name } end
                end
                self.sets[f[2] .. '|' .. f[3] .. '|' .. f[4]] = { mate = f[2], job = f[3], name = f[4], outfit = box }
            elseif f[1] == 'bak' and f[2] and f[3] and f[4] then
                local box = {}
                for piece in tostring(f[5] or ''):gmatch('[^;]+') do
                    local e, id, name = piece:match('^(%d+):(%d+):(.*)$')
                    if e then box[tonumber(e)] = { id = tonumber(id), name = name } end
                end
                local k = f[2] .. '|' .. f[3]
                self.baks[k] = self.baks[k] or { sets = {}, modes = {} }
                self.baks[k].sets[f[4]] = box
            elseif f[1] == 'hist' and f[2] and f[3] then
                local k = f[2] .. '|' .. f[3]
                self.hist[k] = self.hist[k] or {}
                table.insert(self.hist[k], { when = f[4], text = f[5] or '' })
            end
        end
        load_sibling()
    end

    local function persist()
        local lines = {}
        local keys = {}
        for k in pairs(self.sets) do keys[#keys + 1] = k end
        table.sort(keys)
        for _, k in ipairs(keys) do
            local s = self.sets[k]
            local pieces = {}
            for e = 0, 15 do
                local it = s.outfit[e]
                if it then pieces[#pieces + 1] = string.format('%d:%d:%s', e, it.id, (safe(it.name):gsub(':', ' '))) end
            end
            lines[#lines + 1] = string.format('set|%s|%s|%s|%s', safe(s.mate), safe(s.job), safe(s.name), table.concat(pieces, ';'))
        end
        local bk = {}
        for k in pairs(self.baks) do bk[#bk + 1] = k end
        table.sort(bk)
        for _, k in ipairs(bk) do
            local names = {}
            for n in pairs(self.baks[k].sets) do names[#names + 1] = n end
            table.sort(names)
            for _, n in ipairs(names) do
                local pieces = {}
                for e = 0, 15 do
                    local it = self.baks[k].sets[n][e]
                    if it then pieces[#pieces + 1] = string.format('%d:%d:%s', e, it.id, (safe(it.name):gsub(':', ' '))) end
                end
                lines[#lines + 1] = string.format('bak|%s|%s|%s', k, safe(n), table.concat(pieces, ';'))
            end
        end
        local hk = {}
        for k in pairs(self.hist) do hk[#hk + 1] = k end
        table.sort(hk)
        for _, k in ipairs(hk) do
            for _, h in ipairs(self.hist[k]) do lines[#lines + 1] = string.format('hist|%s|%s|%s', k, safe(h.when), safe(h.text)) end
        end
        -- (12/10) the mates' gear orders (`ord|` lines, written by a mate order command) are not this model's: kept as the file has them NOW
        local now = fs and fs.read and fs.read(path) or nil
        for line in (type(now) == 'string' and now or ''):gmatch('[^\r\n]+') do
            if line:sub(1, 4) == 'ord|' then lines[#lines + 1] = line end
        end
        local ok = fs and fs.write and fs.write(path, table.concat(lines, '\n') .. (#lines > 0 and '\n' or ''))
        if ok == false then self.failures = self.failures + 1 end
        return ok ~= false
    end

    function self.list(mate, job)
        load()
        local out = {}
        for _, s in pairs(self.sets) do if s.mate == mate and s.job == job then out[#out + 1] = s.name end end
        table.sort(out, function(a, b) return a:lower() < b:lower() end)
        return out
    end
    function self.get(mate, job, name)
        load()
        local s = self.sets[tostring(mate) .. '|' .. tostring(job) .. '|' .. tostring(name)]
        return s and s.outfit or nil
    end
    -- outfit = { [e] = { id, name } }; an empty set is not stored; returns true or false, why
    -- opts.empty = true keeps a set with no piece (NEW makes one the player then fills)
    function self.save(mate, job, name, outfit, opts)
        load()
        name = safe(name)
        if name == '' then return false, 'name' end
        local n = 0
        for _ in pairs(outfit or {}) do n = n + 1 end
        if n == 0 and not (opts and opts.empty) then return false, 'empty' end
        local count = #self.list(mate, job)
        if not self.sets[mate .. '|' .. job .. '|' .. name] and count >= G.Sets.MAX_SETS then return false, 'full' end
        local copy = {}
        for e, it in pairs(outfit) do copy[e] = { id = it.id, name = it.name } end
        self.sets[mate .. '|' .. job .. '|' .. name] = { mate = mate, job = job, name = name, outfit = copy }
        return persist()
    end
    function self.delete(mate, job, name)
        load()
        local k = tostring(mate) .. '|' .. tostring(job) .. '|' .. tostring(name)
        if not self.sets[k] then return false end
        self.sets[k] = nil
        persist()
        return true
    end
    -- another name for a saved set; returns true or false, why
    function self.rename(mate, job, old, new)
        load()
        new = safe(new)
        local from = tostring(mate) .. '|' .. tostring(job) .. '|' .. tostring(old)
        local to = tostring(mate) .. '|' .. tostring(job) .. '|' .. new
        local s = self.sets[from]
        if not s then return false, 'there is no set called ' .. tostring(old) end
        if new == '' then return false, 'a set needs a name' end
        if self.sets[to] then return false, 'there is a set called ' .. new .. ' already' end
        s.name = new
        self.sets[to], self.sets[from] = s, nil
        if not persist() then return false, 'the sets could not be written' end
        return true
    end
    -- replace every set of one mate and job at once (what NEW, Clear and Undo clear do); a set with no piece is kept
    function self.replace(mate, job, sets)
        load()
        for k, s in pairs(self.sets) do if s.mate == mate and s.job == job then self.sets[k] = nil end end
        for name, outfit in pairs(sets or {}) do
            local copy = {}
            for e, it in pairs(outfit) do copy[e] = { id = it.id, name = it.name } end
            self.sets[mate .. '|' .. job .. '|' .. safe(name)] = { mate = mate, job = job, name = safe(name), outfit = copy }
        end
        return persist()
    end
    -- the sets the last Clear wiped, for Undo clear: { sets = { [name] = outfit }, modes = {} } or nil (v nil = used up)
    function self.backup_get(mate, job)
        load()
        return self.baks[tostring(mate) .. '|' .. tostring(job)]
    end
    function self.backup_set(mate, job, v)
        load()
        local k = tostring(mate) .. '|' .. tostring(job)
        if v == nil then self.baks[k] = nil
        else
            local sets = {}
            for n, outfit in pairs(v.sets or {}) do
                local copy = {}
                for e, it in pairs(outfit) do copy[e] = { id = it.id, name = it.name } end
                sets[n] = copy
            end
            self.baks[k] = { sets = sets, modes = {}, at = v.at }
        end
        persist()
    end
    function self.note(mate, job, text, when)
        load()
        local k = tostring(mate) .. '|' .. tostring(job)
        self.hist[k] = self.hist[k] or {}
        table.insert(self.hist[k], { when = tostring(when or ''), text = safe(text) })
        while #self.hist[k] > G.Sets.MAX_HISTORY do table.remove(self.hist[k], 1) end
        persist()
    end
    function self.history(mate, job)
        load()
        local h = self.hist[tostring(mate) .. '|' .. tostring(job)] or {}
        local out = {}
        for i = #h, 1, -1 do out[#out + 1] = h[i] end
        return out
    end
    return self
end

return G
