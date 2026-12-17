--[[
xk_gear_view.lua (xikit): the Gear view of a MATE, drawn in the window of the product that owns it (Squads, and the mate tab of the main window).

It is the shared Gear panel (xk_gear_panel: a Live tab and an Editor tab, the FFXI 4 x 4 grid with item icons, the picker and the item details as
slide-in panels, NEW, Clear with Undo clear, Save, Undo, Wear) with a HOST made here from the Squads server's data. Nothing is faked on the client:

  * what she wears, her stats (STR DEX VIT AGI INT MND CHR with the bonus of the gear, Attack, Defense, Accuracy, Evasion, the ranged pair, the
    elemental resists), HP and MP are the SERVER's (sq_gearview.lua, `gv|` lines)
  * the pieces to pick are the server's: Given (the gear the player gave the squad, and what the squad owns) or Everything (what the squad gets
    when "Squad gets all gear" is on: every piece of the slot her job can wear, also those above her level, greyed)
  * a swap sends `try` (the server answers the new numbers, nothing is equipped); Wear sends `try` and `apply`, and the server equips through the
    dev team's own equip command, so every one of its checks stands (level, job, pairs, "not given yet")
  * her saved sets, their backups (for Undo clear) and the gear history are one small file of the owner's settings folder (xk_gear_model.Sets);
    every one is per mate and job, so Clear touches only that mate's job
  * Squads has no Offense / Defense / Idle / Casting modes: the Live tab says so instead of showing modes that do nothing

PLUG-IN NOTE (Squads as the same window as the main window, branch feat/sr-same-window): the view needs only a draw area. It draws nothing outside
the area the owner gives it (the wipe child), so the mate's Gear section of the new window calls `V.frame()` in the section body, `V.open(slot)` when
the mate's Gear section opens and `V.close()` when it closes, exactly as the mate card does today.

It is opened with a wipe (xk_wipe, 150 to 200 ms, off with "reduce motion") and closed with one. It draws no window of its own.

  V = require('xk_gear_view').new({
        Model = <xk_gear_model>, Wipe = <xk_wipe>, Dens = <xk_ui_dens>, K = { Panel, Grid, Pick, Slide, Modes, Clear }   the shared kit modules
        imgui = g, W = <xk_ui_widgets instance>, theme = fn, dens = fn -> name, ui, scale = fn -> 1,
        send = function(text) -> bool           one command line into the silent transport (the caller's queue)
        now = fn, reduce = fn -> bool, icon = fn(item id) -> { ptr } | nil, help = fn(text),
        fs = { read(path), write(path, text) }, path = '<settings folder>/gear_sets.txt',
        on_back = fn()                          a host with no list behind the view: what Back does besides closing the view
        on_event = fn(kind, slot)               kind: 'stats' (an answer came), 'applied', 'sets' (a set was saved or deleted)
        probe = <xk_gear_probe>                 the flicker probe (optional): sizes, scroll, the asking state and every request without input
        mate = fn(slot) -> { name, job }        the card's own facts, until the first answer
  })
  V.feed(payload)                the panel parser's hook for `gv|` lines
  V.open(slot) / V.close()       start the wipe and ask the server (open) / go back to the list
  V.shown()                      the Gear view is the one on screen (or being wiped in)
  V.frame(list_fn)               draws the Gear view, or list_fn (the mate list) when it is closed; wipes between them
  V.key(vk) -> bool              Esc closes the open slide panels (true when it took the key)
  V.layout(width, dens, scale)   the rectangles of the stats block (pure; the tests read them)
  V.host                         the adapter handed to the panel (the tests read it)
]]

local M = { VERSION = 1 }

M.SHORT = { ['Ranged attack'] = 'Rng Atk', ['Ranged accuracy'] = 'Rng Acc' }

local function round(x) return math.floor(x + 0.5) end

-- ---------------------------------------------------------------- the layout (pure)
-- width = the width of the content area, dens = 'compact' | 'normal' | 'roomy', scale = the window scale. Everything is in pixels from the
-- left edge and the top of the block it belongs to.
function M.layout(Dens, width, dens, scale)
    local geom = Dens.geom(dens)
    scale = scale or 1
    local pad, gap, row = round(geom.pad * scale), round(geom.gap * scale), round(geom.row * scale)
    width = width or round(360 * scale)
    local inner = math.max(width - 2 * pad, 120)
    local cell = round(geom.cell * scale)
    if 4 * cell + 3 * gap > inner then cell = math.floor((inner - 3 * gap) / 4) end
    cell = math.max(cell, 20)
    local L = { width = width, pad = pad, gap = gap, row = row, cell = cell, rects = {} }
    local GRID = { { 0, 1, 2, 3 }, { 4, 9, 11, 12 }, { 5, 6, 13, 14 }, { 15, 10, 7, 8 } }
    for r, line in ipairs(GRID) do
        for c, e in ipairs(line) do L.rects[e] = { x = pad + (c - 1) * (cell + gap), y = (r - 1) * (cell + gap), w = cell, h = cell } end
    end
    L.grid = { x = pad, y = 0, w = 4 * cell + 3 * gap, h = 4 * cell + 3 * gap }
    -- the stats block: two columns (attributes left, combat right), each with a label, the number and the bonus
    local colw = math.floor((inner - gap) / 2)
    L.stats = { rowh = row, colw = colw,
        left = { x = pad, w = colw }, right = { x = pad + colw + gap, w = colw },
        label = 0, value = math.floor(colw * 0.42), bonus = math.floor(colw * 0.72) }
    -- the resists: four to a line
    local rw = math.floor((inner - 3 * gap) / 4)
    L.resist = { w = rw, rowh = row, cells = {} }
    for i = 0, 7 do L.resist.cells[i + 1] = { x = pad + (i % 4) * (rw + gap), y = math.floor(i / 4) * row, w = rw, h = row } end
    return L
end

-- ---------------------------------------------------------------- the view
function M.new(env)
    local self = { slot = nil, wipe = nil, notice = nil, noted = {}, fullW = nil, shownAt = 0, asked = {}, lastTry = {} }
    local g, W = env.imgui, env.W
    local Model = env.Model
    local K = env.K or {}
    self.model = Model.new()
    self.sets = Model.Sets.new(env.fs, env.path or 'gear_sets.txt', env.sibling)
    self.wipe = env.Wipe.new({ now = env.now, reduce = env.reduce })
    local function scale() return env.scale and env.scale() or 1 end
    local function densname() local n = env.dens() return n end
    local function global(name) return rawget(_G, name) end
    local function event(kind, slot) if env.on_event then pcall(env.on_event, kind, slot) end end
    local probe = env.probe

    -- ------------------------------------------------------------ feeding and asking
    function self.feed(payload)
        local ok = self.model.feed(payload)
        if not ok then return false end
        if probe then probe.answer('gv') end
        local slot = tonumber(tostring(payload):match('^gv|(%d+)|'))
        local m = slot and self.model.mate(slot)
        if m and m.result and self.noted[slot] ~= m.result.at then
            self.noted[slot] = m.result.at
            local names = {}
            for _, c in ipairs(self.lastApply or {}) do names[#names + 1] = (c.id == 0 and 'Took off ' or 'Wore ') .. Model.pretty(c.name ~= '' and c.name or c.id) .. ' (' .. Model.LABEL[c.e] .. ')' end
            if m.result.changed > 0 and #names > 0 then
                self.sets.note(m.name or '?', m.main or '?', table.concat(names, ', '), env.stamp and env.stamp() or '')
            end
            event('applied', slot)
        elseif tostring(payload):find('|end', 1, true) then
            event('stats', slot)
        end
        return true
    end

    local function ask(text)
        if probe and probe.on() then probe.request(text) end
        if env.send then return env.send(text) end
        return false
    end

    function self.shown() return self.slot ~= nil end
    function self.open(slot)
        slot = tonumber(slot)
        if not slot then return false end
        if probe then probe.input('open') end
        self.slot, self.notice = slot, nil
        self.model.revert(slot)
        self.lastTry[slot] = ''
        self.wipe.start()
        ask(self.model.req.open(slot))
        return true
    end
    function self.close()
        if probe then probe.input('close') end
        if self.slot then self.model.revert(self.slot) end
        self.slot = nil
        if self.panel then self.panel.slide.close_now() end
        self.wipe.start()
    end
    function self.refresh() if self.slot then return ask(self.model.req.open(self.slot)) end return false end

    local function mate_facts(slot)
        local m = self.model.mate(slot)
        local card = env.mate and env.mate(slot) or {}
        return {
            name = m.name or card.name or ('Mate ' .. tostring(slot)),
            main = m.main or card.main or '?', mainLevel = m.mainLevel or card.mainLevel or 0,
            sub = m.sub or card.sub, subLevel = m.subLevel or card.subLevel or 0,
            out = m.out == true, answered = m.answered == true,
        }
    end

    -- ------------------------------------------------------------ small drawing helpers
    local function xy(a, b)
        if type(a) == 'table' then return tonumber(a[1] or a.x) or 0, tonumber(a[2] or a.y) or 0 end
        return tonumber(a) or 0, tonumber(b) or 0
    end
    local function cursor() if g.GetCursorPos then return xy(g.GetCursorPos()) end return 0, 0 end
    local function avail_xy() if g.GetContentRegionAvail then return xy(g.GetContentRegionAvail()) end return 360, 600 end
    local function at(x, y) if g.SetCursorPos then g.SetCursorPos({ x, y }) end end

    -- ------------------------------------------------------------ the header: one line of fixed height (no line comes and goes)
    local function header(slot)
        local f = mate_facts(slot)
        local m = self.model.mate(slot)
        if W.pill('Back', 'gear_back', 64, nil, 'Back') then
            self.close()
            if env.on_back then pcall(env.on_back) end
        end
        W.same(8)
        W.text(f.name, 'gold')
        W.same(8)
        W.text(string.format('%s %d / %s %d', f.main, f.mainLevel, f.sub or '-', f.subLevel or 0), 'text')
        W.same(8)
        W.text(f.out and 'out' or 'away', f.out and 'ok' or 'muted')
        local hp, mp = m.vit.HP, m.vit.MP
        if not f.answered then
            W.muted('Asking the server...')
        elseif hp or mp then
            W.text(string.format('HP %d / %d', hp and hp.now or 0, hp and hp.max or 0), 'ok')
            W.same(12)
            W.text(string.format('MP %d / %d', mp and mp.now or 0, mp and mp.max or 0), 'secondary')
        else
            W.muted('HP and MP show while she is out.')
        end
    end

    -- ------------------------------------------------------------ the stats block
    local function bonus_text(b)
        if not b or b == 0 then return '', 'muted' end
        return string.format('%+d', b), b > 0 and 'ok' or 'bad'
    end
    -- draws the numbers from (ox, oy), every cell placed by hand (it sits in a column of the page). Returns the height.
    local function stats(slot, L, ox, oy)
        local rows = self.model.rows(slot)
        if #rows == 0 then
            at(ox, oy)
            W.muted('The numbers come from the server in a moment.')
            return L.row
        end
        local by = {}
        for _, r in ipairs(rows) do by[r.key] = r end
        local left, right = {}, {}
        for _, k in ipairs(Model.ATTRS) do left[#left + 1] = by[k] end
        for _, k in ipairs(Model.COMBAT) do right[#right + 1] = by[k] end
        -- bordered tables: the numbers two stats to a row, then the resists
        local function tw(text)
            if g.CalcTextSize then
                local ok, a = pcall(g.CalcTextSize, text)
                local w = ok and (type(a) == 'table' and (a[1] or a.x) or a) or nil
                if tonumber(w) and tonumber(w) > 0 then return tonumber(w) end
            end
            return #text * math.floor(8 * scale() + 0.5)
        end
        local lw = tw('Stat')
        for _, side in ipairs({ left, right }) do for _, r in ipairs(side) do lw = math.max(lw, tw(M.SHORT[r.key] or r.label)) end end
        local nw, bw = tw('99999'), tw('+999')
        local cols = { lw, nw, bw, lw, nw, bw }
        local head = { { 'Stat', 'muted' }, { 'Now', 'muted' }, { 'Gear', 'muted' }, head = true }
        head[4], head[5], head[6] = head[1], head[2], head[3]
        local statRows = { head }
        local function fill(into, k, r, label)
            if not r then return end
            into[k] = { label, 'secondary' }
            into[k + 1] = { r.total ~= nil and tostring(r.total) or '-', 'text' }
            local bt, bk = bonus_text(r.bonus)
            if bt ~= '' then into[k + 2] = { bt, bk } end
        end
        for i = 1, math.max(#left, #right) do
            local row, a, c = {}, left[i], right[i]
            fill(row, 1, a, a and a.label)
            fill(row, 4, c, c and (M.SHORT[c.key] or c.label))
            statRows[#statRows + 1] = row
        end
        at(ox, oy)
        local _, h = W.boxed('##xkgv_stats', cols, statRows)
        h = h + L.gap
        -- the elemental resists, four to a line
        local rw, res = tw('Thunder -99 +99'), { { { 'Resists', 'muted' }, head = true } }
        local n = 0
        for _, k in ipairs(Model.RESISTS) do
            local r = by[k]
            if r then
                if n % 4 == 0 then res[#res + 1] = {} end
                n = n + 1
                local v = r.total ~= nil and r.total or nil
                local bt = bonus_text(r.bonus)
                res[#res][(n - 1) % 4 + 1] = { string.format('%s %s%s', Model.RESIST_LABEL[k]:sub(1, 5), v ~= nil and tostring(v) or '-', bt ~= '' and (' ' .. bt) or ''),
                    (r.bonus or 0) > 0 and 'ok' or (r.bonus or 0) < 0 and 'bad' or 'muted' }
            end
        end
        at(ox, oy + h)
        local _, rh = W.boxed('##xkgv_resists', { rw, rw, rw, rw }, res)
        return h + rh, math.max(W.boxed_w(cols), W.boxed_w({ rw, rw, rw, rw }))
    end

    -- the stats block of the panel (both tabs): the server's numbers for what she wears, or for the selection while the player swaps.
    -- max_w = the room it may use; returns the width and height it took.
    local function draw_stats(max_w)
        local slot = self.slot
        if not slot then return 0, 0 end
        local availW = avail_xy()
        -- a wide window does not spread the numbers apart: the block stays compact on the left
        local width = math.min(max_w or self.fullW or (availW > 0 and availW) or 360, math.floor(480 * scale()))
        local L = M.layout(env.Dens, width, densname(), scale())
        L.left_x, L.right_x = L.stats.left.x - L.pad, L.stats.right.x - L.pad
        self.last_layout = L
        local ox, oy = cursor()
        local h, used = stats(slot, L, ox, oy)
        width = used or width
        at(ox, oy + h)
        if g.Dummy then g.Dummy({ 1, 1 }) end
        return width, h
    end

    -- ------------------------------------------------------------ the host of the shared panel: her real data
    local H = {}
    self.host = H
    local function try_selection(slot)
        local empty = #self.model.changes(slot) == 0
        local lines = empty and { self.model.req.clear(slot) } or self.model.req.try(slot)
        local key = empty and '' or table.concat(lines, '\n')
        if self.lastTry[slot] == key then return end        -- the server already has this selection
        self.lastTry[slot] = key
        for _, line in ipairs(lines) do ask(line) end
    end
    local function job_bit(job) return job and (2 ^ job) or 0 end
    local function flags_of(all) return all and 'au' or '' end

    function H.ctx() local f = self.slot and mate_facts(self.slot) or {} return 'mate' .. tostring(self.slot) .. '/' .. tostring(f.main) end
    function H.title() return 'Gear' end
    H.no_modes = 'Squads has no Offense, Defense, Idle or Casting modes: her gear is what you put on her, and Wear puts it on through the Squads gear command.'
    H.empty_slots = true
    H.block_unwearable = true
    -- the words of the game for what a piece changes against what she wears in that slot
    function H.compare(entry, e)
        local worn = self.model.mate(self.slot).worn[e]
        return Model.compare(worn, { mods = entry.mods }).text
    end
    H.labels = { job = 'Given gear', all = 'Everything',
        jobTip = 'Given: the gear you gave your squad that she can wear now.',
        allTip = 'Everything: every piece of this slot her job can wear (what "Squad gets all gear" chooses from), also what is above her level, greyed.' }
    function H.who()
        local f = mate_facts(self.slot)
        local m = self.model.mate(self.slot)
        return { name = f.name, code = f.main, job = m.job, lvl = f.mainLevel, race = nil }
    end
    function H.worn()
        local out = {}
        for e, w in pairs(self.model.mate(self.slot).worn) do out[e] = { id = w.id, name = Model.pretty(w.name) } end
        return out
    end
    local function sets_key() local f = mate_facts(self.slot) return f.name, f.main end
    H.sets = {
        names = function() local n, j = sets_key() return self.sets.list(n, j) end,
        get = function(name)
            local n, j = sets_key()
            local o = self.sets.get(n, j, name)
            if not o then return nil end
            local out = {}
            for e, it in pairs(o) do out[e] = { id = it.id, name = (it.id == 0) and '' or Model.pretty(it.name) } end
            return out
        end,
        put = function(name, outfit)
            local n, j = sets_key()
            local ok, why = self.sets.save(n, j, name, outfit, { empty = true })
            if ok then event('sets', self.slot) return true end
            return false, why == 'full' and 'Too many sets: delete one first.' or 'The set could not be saved.'
        end,
        delete = function(name) local n, j = sets_key() self.sets.delete(n, j, name) event('sets', self.slot) end,
        rename = function(old, new)
            local n, j = sets_key()
            local ok, why = self.sets.rename(n, j, old, new)
            if ok then event('sets', self.slot) end
            return ok, why
        end,
    }
    -- the bucket of Clear: this mate's sets of this job, a copy; H.save writes it back (the other mates and jobs are never read or written)
    function H.bucket()
        local n, j = sets_key()
        local b = { sets = {}, modes = {} }
        for _, name in ipairs(self.sets.list(n, j)) do b.sets[name] = self.sets.get(n, j, name) end
        self.bucketObj = b
        return b
    end
    H.backups = setmetatable({}, {
        __index = function() local n, j = sets_key() return self.sets.backup_get(n, j) end,
        __newindex = function(_, _, v) local n, j = sets_key() self.sets.backup_set(n, j, v) end,
    })
    function H.save()
        local b = self.bucketObj
        self.bucketObj = nil
        if b then
            local n, j = sets_key()
            self.sets.replace(n, j, b.sets)
            event('sets', self.slot)
        end
    end
    function H.changed() end
    -- the pieces of one slot from the server (asked once per slot and filter; the answer fills the box)
    function H.items(e, all)
        local slot = self.slot
        local m = self.model.mate(slot)
        local flags = flags_of(all)
        local key = slot .. ':' .. e
        self.askedAt = self.askedAt or {}
        local have = m.items[e]
        if flags == '' and have and have.file and have.done then self.asked[key] = flags end
        -- a request can be lost (replaced while waiting, or dropped by the server's chat limit): ask again after 3 s with no list
        if self.asked[key] == flags and not (have and have.done) and env.now and env.now() - (self.askedAt[key] or 0) > 3 then self.asked[key] = nil end
        if self.asked[key] ~= flags then
            -- (a list loaded from the mate's gear file stays on screen until the live answer replaces it)
            if self.asked[key] ~= nil then m.items[e] = nil end
            self.asked[key] = flags
            self.askedAt[key] = env.now and env.now() or 0
            ask(self.model.req.pick(slot, e, flags))
        end
        local box = m.items[e]
        local out = {}
        for _, it in ipairs(box and box.list or {}) do
            local stats_list = Model.stat_list(it.mods)
            out[#out + 1] = { id = it.id, name = Model.pretty(it.name), slots = 2 ^ e, jobs = job_bit(m.job), level = it.level, races = 0,
                stats = stats_list, ok = it.ok, mods = it.mods, count = 1 }
        end
        -- sorted for choosing: what she can wear now first, then by category (what the piece is for), then the highest level, then the name
        local CAT = { { 'Defense', { 1, 10, 2, 68 } }, { 'Melee', { 8, 9, 23, 25 } }, { 'Ranged', { 11, 24, 26 } }, { 'Magic', { 12, 13, 14, 5 } }, { 'Resist', { 15, 16, 17, 18, 19, 20, 21, 22 } } }
        local function category(it)
            local best, bestSum = 'Other', 0
            for _, c in ipairs(CAT) do
                local sum = 0
                for _, mod in ipairs(c[2]) do sum = sum + math.abs((it.mods and it.mods[mod]) or 0) end
                if sum > bestSum then best, bestSum = c[1], sum end
            end
            return best
        end
        local ORDER = { Magic = 1, Melee = 2, Ranged = 3, Defense = 4, Resist = 5, Other = 6 }
        for _, it in ipairs(out) do it.cat = category(it) end
        table.sort(out, function(a, b)
            local au, bu = a.ok ~= false, b.ok ~= false
            if au ~= bu then return au end
            if a.cat ~= b.cat then return ORDER[a.cat] < ORDER[b.cat] end
            if (a.level or 0) ~= (b.level or 0) then return (a.level or 0) > (b.level or 0) end
            return tostring(a.name):lower() < tostring(b.name):lower()
        end)
        return out
    end
    -- the selection goes to the server while the player swaps (nothing is worn): the stats block comes back with the new numbers
    function H.preview(outfit)
        local slot = self.slot
        if not slot then return end
        if outfit then self.model.load_outfit(slot, outfit) else self.model.revert(slot) end
        try_selection(slot)
    end
    function H.wear_diff(outfit)
        local worn = self.model.mate(self.slot).worn
        local out = {}
        for e = 0, 15 do
            local want = outfit and outfit[e]
            if want then
                local w = worn[e]
                if (want.id or 0) ~= (w and w.id or 0) then
                    out[#out + 1] = { e = e, from = w and Model.pretty(w.name) or nil, to = (want.id or 0) ~= 0 and want.name or nil }
                end
            end
        end
        return out
    end
    function H.wear(outfit)
        local slot = self.slot
        self.model.load_outfit(slot, outfit)
        try_selection(slot)
        self.lastApply = self.model.changes(slot)
        if #self.lastApply == 0 then return 'Nothing is selected to put on: pick a piece in a slot first.' end
        local sent = ask(self.model.req.apply(slot))
        self.lastTry[slot] = nil
        if sent == false then return 'Could not send that.' end
        local text = string.format('Asked the server to put on %d piece%s.', #self.lastApply, #self.lastApply == 1 and '' or 's')
        for _, c in ipairs(self.lastApply) do
            if c.e <= 3 then return text .. ' Weapons and ammo change in her hands when she is called again.' end
        end
        return text
    end
    function H.warnings()
        local slot = self.slot
        local m = self.model.mate(slot)
        local out = {}
        if not m.answered then out[#out + 1] = { text = 'Asking the server...', level = 'warn' } end
        local r = m.result
        if r then
            for e, why in pairs(r.refuse) do out[#out + 1] = { text = string.format('%s: %s', Model.LABEL[e] or e, why), level = 'bad' } end
        end
        if m.answered and m.live == 0 then out[#out + 1] = { text = 'She is away: the numbers show what the gear gives.', level = 'warn' }
        elseif m.live == 2 then out[#out + 1] = { text = 'She is away: the numbers are from her last call.', level = 'warn' } end
        return out
    end
    function H.worn_note()
        local r = self.model.mate(self.slot).result
        if r and r.changed > 0 then return string.format('%d piece%s on.', r.changed, r.changed == 1 and '' or 's') end
        return nil
    end
    H.draw_stats = draw_stats
    -- the preview box: all the stats the shown set changes
    local function pieces_of(m)
        return function(e, id)
            local box = m.items[e]
            for _, it in ipairs(box and box.list or {}) do
                if it.id == id then return it.mods end
            end
            for _, w in pairs(m.worn) do
                if w.id == id then return w.mods end
            end
            return nil
        end
    end
    -- the panel redraws a list as soon as a new answer is in, not on its timer
    function H.items_rev() return self.model.mate(self.slot).rev end
    function H.set_changes(outfit)
        local m = self.model.mate(self.slot)
        return Model.set_changes(outfit, m.worn, pieces_of(m))
    end
    function H.set_totals(outfit)
        local m = self.model.mate(self.slot)
        return Model.set_totals(outfit, m.worn, pieces_of(m))
    end
    H.toolbar = { { id = 'refresh', label = 'Refresh', tip = 'Ask the server again for what she wears and her numbers.', run = function()
        local sent = self.refresh()
        return sent == false and 'Could not send that.' or 'Asked the server again: the numbers update when it answers.'
    end } }

    -- the shared panel, made on first use
    local function panel()
        if self.panel then return self.panel end
        local function req(name)
            local k = K[name]
            if k then return k end
            local ok, m = pcall(require, 'xikit.' .. name)
            if ok and type(m) == 'table' then return m end
            ok, m = pcall(require, name)
            if ok and type(m) == 'table' then return m end
            return nil
        end
        self.panel = req('xk_gear_panel').new({
            imgui = g, W = W, Grid = req('xk_gear_grid'), Pick = req('xk_gear_pick'), Slide = req('xk_slide'), Modes = req('xk_gear_modes'),
            Clear = req('xk_gear_clear'), theme = env.theme, scale = scale, dens = function() return densname() end, icon = env.icon,
            time = env.now, reduce = env.reduce, help = env.help, host = H, probe = probe,
        })
        return self.panel
    end
    function self.key(vk) return self.panel and self.panel.key(vk) or false end

    -- ------------------------------------------------------------ the whole view
    function self.draw_body()
        local slot = self.slot
        if not slot then return end
        local availW = avail_xy()
        self.fullW = self.fullW or (availW > 0 and availW) or 360
        header(slot)
        if not self.slot then return end          -- Back was pressed in the header: the view closed in this very frame, nothing more is drawn
        W.rule()
        panel().frame()
        if self.notice then W.muted(self.notice) end
    end

    -- the Gear view or the list, with the wipe between them
    function self.frame(list_fn)
        local availW, availH = avail_xy()
        self.fullW = availW
        if probe and probe.on() then
            probe.begin(g, env.now)
            probe.watch('view.avail', availW, availH)
            probe.watch('view.slot', self.slot or 'none')
            probe.watch('view.wipe', self.wipe.active() and 'wipe' or 'still')
            if self.slot then
                local m = self.model.mate(self.slot)
                -- the 'Asking the server...' state and the line the header shows for it
                probe.watch('view.asking', m.answered == true and 'answered' or 'Asking the server...')
                probe.watch('view.live', m.live or 'nil')
                probe.watch('view.stat_rows', #self.model.rows(self.slot))
                probe.watch('view.pending_changes', #self.model.changes(self.slot))
            end
        end
        local body = self.slot and self.draw_body or list_fn
        if self.wipe.active() then
            local w = self.wipe.reveal(availW)
            local h = availH > 0 and availH or 600
            local flags = (global('ImGuiWindowFlags_NoScrollbar') or 0)
            -- EndChild runs even when the body fails
            local ok, err = true, nil
            if probe and probe.on() then probe.watch('view.wipe_child', math.max(w, 1), h) end
            if g.BeginChild('##xk_wipe', { math.max(w, 1), h }, 0, flags) then ok, err = pcall(body) end
            g.EndChild()
            if not ok then error(err, 0) end
        else
            body()
        end
    end

    return self
end

return M
