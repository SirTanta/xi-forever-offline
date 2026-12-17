--[[
xk_gear_panel.lua (xikit): the Gear panel of the main window (the player and every mate) and the Squads window: ONE component, two sub-tabs.

  LIVE    what is happening now: the FFXI grid of what is worn (icons), the four modes (Offense, Defense, Idle, Casting) each with its plain
          explanation and the set it resolves to, which set is active and why, quick switching of the modes (takes effect at once), warnings.
  EDITOR  building sets: the set list with the toolbar (NEW, Clear, Undo clear, Templates, Import, Export, GearSwap), the FFXI grid of the SELECTED
          set, the inventory picker and the item details as slide-in panels (left and right, the machinery of the list editor: xk_slide),
          Save, Undo and Wear. NOTHING in the Editor changes what is worn until Wear is pressed; Wear shows what will change.

It reads and writes through a HOST (the adapter of the product that owns the data), so the main window's player sets, a mate's sets on the Squads server and a
test fake all use the same drawing and the same rules.

  P = require('xk_gear_panel').new({
        imgui = g, W = <xk_ui_widgets instance>, Grid = <xk_gear_grid>, Pick = <xk_gear_pick>, Slide = <xk_slide>, Modes = <xk_gear_modes>, Clear = <xk_gear_clear>,
        theme = fn, scale = fn -> 1, dens = fn -> name, icon = fn(item id) -> { ptr } | nil, time = fn -> seconds, reduce = fn -> bool,
        help = fn(text)                        the hover text goes to the host's help bar too
        host = {
          ctx()            -> text         changes when the player, mate or job changes (the slide panels close, the editor starts over)
          title()          -> text         'Gear: the player PLD'
          owner()          -> text | nil   'Owner: you'
          who()            -> { name, job = job id, code = 'PLD', lvl, race }
          worn()           -> { [slot e] = { id, name } }
          sets             = { names() -> list, get(name) -> { [e] = { id, name } } | nil, put(name, outfit), delete(name) }
                            optional sets.uses(name) -> number: how many Wear rows name the set (Delete says so when it is above 0)
          bucket()         -> { sets, modes }        the one job of the one player or mate (Clear works on it)
          backups          = { }                      where Clear keeps its backup (per bucket key)
          items(e)         -> entries                 the pieces she owns for slot e (xk_gear_pick entries)
          modes()          -> { Offense = 'Acc', ... } ; set_mode(name, value)
          modes_list()     -> optional list { { name, values, tip } } (an import's own modes)
          wear(outfit)     -> text | nil              puts the outfit on (the host does the real equipping)
          wear_diff(outfit)-> { { e, from, to } }     what Wear would change
          active()         -> { engaged, resting, in_town, casting, fired }
          draw_live_top()  -> optional: draws the top of Live itself (the player's switches and set pickers) in place of the modes
          warnings()       -> { { text, level } }
          toolbar          = { { id, label, tip, run } }    Templates / Import / Export / GearSwap: the host opens its own popup
          head_extra()     optional: draws more in the head line (the path switch)
          notice()         optional: a line under the tabs (for example which path dresses you)
          after()          optional: draws under the panel
          changed(kind)    a set was created, saved, deleted, cleared or restored
        }
  })
  P.frame()              draws the panel in the space the caller gave it (the cursor and the available region)
  P.state                the tab, the selected set, the working outfit, the open picker (the tests read it)
  P.layout()             the rectangles of the last frame (the tests check them)
]]

local M = { VERSION = 1 }

local function round(x) return math.floor(x + 0.5) end
local function deep(t)
    if type(t) ~= 'table' then return t end
    local o = {}
    for k, v in pairs(t) do o[k] = deep(v) end
    return o
end

function M.new(env)
    local g, W, host = env.imgui, env.W, env.host
    local Grid, Pick, Slide, Modes, Clear = env.Grid, env.Pick, env.Slide, env.Modes, env.Clear
    local self = {}
    local S = {
        tab = 'live', sel = nil, work = nil, saved = nil, dirty = false, pickE = nil, pickAll = false, search = { '' }, picked = nil, hoverItem = nil,
        confirm = false, notice = nil, noticeAt = -100, help = false, ctx = nil, rects = {}, frames = 0, drawn = {}, items = {}, itemsAt = {},
        newTick = 0,
    }
    self.state = S
    local function now() return env.time and env.time() or os.clock() end
    local function scale() return env.scale and env.scale() or 1 end
    local function sc(n) return round(n * scale()) end
    local function xy(a, b)
        if type(a) == 'table' then return tonumber(a[1] or a.x) or 0, tonumber(a[2] or a.y) or 0 end
        return tonumber(a) or 0, tonumber(b) or 0
    end
    local function say(text) S.notice, S.noticeAt = text, now() end
    local probe = env.probe        -- the flicker probe (xk_gear_probe): nil = none
    local function lineh() return g.GetTextLineHeight and tonumber(g.GetTextLineHeight()) or sc(16) end
    -- a block that comes and goes keeps its room, so nothing below it (and no scroll bar) jumps when it does
    local function reserve(drawn, total)
        if drawn >= total or not g.Dummy then return end
        local k, lh = total - drawn, lineh()
        local gap = (g.GetTextLineHeightWithSpacing and tonumber(g.GetTextLineHeightWithSpacing()) or lh + sc(4)) - lh
        g.Dummy({ 1, k * lh + (k - 1) * gap })
    end
    -- the line under the buttons that says what the last press did: shown for a while, its place kept after
    local function draw_notice()
        if S.notice and now() - S.noticeAt < 12 then W.note(S.notice, 'muted') else reserve(0, 1) end
    end
    local function hint(text) if env.help and text then env.help(text) end end

    -- ("make the boxes a little smaller", then the same on Live) both pages: the boxes at under three quarters of the size
    local small = Grid.new({ imgui = g, theme = env.theme, scale = function() return scale() * 0.72 end, dens = env.dens, icon = env.icon,
        absolute = false, tip = function(t) W.tip(t) end })
    local pick = Pick.new({ imgui = g, theme = env.theme, scale = env.scale, icon = env.icon, tip = function(t) W.tip(t) end })
    -- the slot picker and its details float above the page as their own windows: inside the page's scrolling child they were
    -- cut off at its top and showed leftovers of the page behind them
    local slide = Slide.new({ imgui = g, theme = env.theme, scale = env.scale, time = env.time, reduce = env.reduce, float = env.float_slides ~= false })
    self.slide = slide

    local function bucket_key()
        local w = host.who and host.who() or {}
        return tostring(host.ctx and host.ctx() or ((w.name or '?') .. '/' .. (w.code or '?')))
    end

    -- ------------------------------------------------------------ the sets
    local function names()
        local list = host.sets.names() or {}
        table.sort(list, function(a, b) return tostring(a):lower() < tostring(b):lower() end)
        return list
    end
    local function has_set(n)
        -- a host that finds a set the way its Wear rows do (case blind, "A + B") says so with sets.has
        if host.sets.has and host.sets.has(n) == true then return true end
        -- a mode names its set by the template name (FastCast); an import names it by its GearSwap path (precast.FC): both are the same set
        local alias = Modes.gs_name(n):gsub('^sets%.', ''):lower()
        for _, x in ipairs(host.sets.names() or {}) do
            if x == n or tostring(x):lower() == alias then return true end
        end
        return false
    end
    local function select_set(name)
        S.sel = name
        S.saved = name and deep(host.sets.get(name) or {}) or nil
        S.work = S.saved and deep(S.saved) or nil
        S.dirty = false
        S.pickE = nil
        slide.close_now()
        if host.preview then host.preview(S.work) end       -- a host with live numbers (a mate's stats) shows the selected set
    end
    local function count(outfit)
        local n = 0
        for _ in pairs(outfit or {}) do n = n + 1 end
        return n
    end
    local function changed_slots()
        local out = {}
        if not (S.work and S.saved) then return out end
        for e = 0, 15 do
            local a, b = S.work[e], S.saved[e]
            if (a and a.name) ~= (b and b.name) then out[e] = true end
        end
        return out
    end
    local function note_dirty()
        S.dirty = next(changed_slots()) ~= nil
        if host.preview then host.preview(S.work) end       -- the numbers follow every swap (nothing is worn)
    end

    -- ------------------------------------------------------------ the modes
    local function char_w() return sc(8) end
    local function text_w(s)
        if g.CalcTextSize then
            local ok, a, b = pcall(g.CalcTextSize, s)
            if ok then local w = xy(a, b) if w > 0 then return w end end
        end
        return #tostring(s) * char_w()
    end
    -- a dropdown as wide as its longest value plus the arrow: 'Normal' never shows as 'Norm'
    function self.dropdown_w(values)
        local best = 0
        for _, v in ipairs(values) do best = math.max(best, text_w(v)) end
        return best + sc(60)
    end

    local function mode_list()
        if host.modes_list then
            local l = host.modes_list()
            if l and #l > 0 then return l end
        end
        local out = {}
        for _, m in ipairs(Modes.MODES) do out[#out + 1] = { name = m.name, values = m.values } end
        return out
    end

    local function draw_modes()
        local current = host.modes and host.modes() or {}
        local lw = 0
        local list = mode_list()
        for _, m in ipairs(list) do lw = math.max(lw, text_w(m.name)) end
        lw = lw + sc(14)
        for _, m in ipairs(list) do
            local value = current[m.name] or m.values[1]
            W.text(m.name, 'secondary')
            if g.IsItemHovered and g.IsItemHovered() then hint(Modes.explain(m.name, value)) W.tip(Modes.explain(m.name, value)) end
            g.SameLine(lw)
            local pickv = W.combo('##xkgp_mode_' .. m.name, value, m.values, { width = self.dropdown_w(m.values) / scale(), tip = Modes.explain(m.name, value) })
            if pickv then
                host.set_mode(m.name, pickv)
                value = pickv
                say(string.format('%s is %s now.', m.name, pickv))
            end
            local r = Modes.resolve(m.name, value, has_set)
            W.same(10)
            W.text('-> ' .. (r.set or 'no set of its own'), r.warn and 'bad' or (r.set and 'ok' or 'muted'))
            if r.warn then W.tip(r.warn) end
            if r.warn then hint(r.warn) end
        end
    end

    -- ------------------------------------------------------------ the toolbar
    local function bw(label) return round(text_w(label) / scale()) + 26 end

    local function do_new()
        local b = host.bucket()
        local name = Clear.new_set(b, nil)
        if host.save then host.save() end
        select_set(name)
        S.tab = 'editor'
        if host.changed then host.changed('new', name) end
        say(string.format('Made the empty set %s. Click a slot to fill it.', name))
    end

    local function do_job_sets()
        local b = host.bucket()
        local made, first = Clear.job_sets(b, (host.who and host.who() or {}).code)
        if made == 0 then say('Every usual set for this job is already there.') return end
        if host.save then host.save() end
        select_set(first)
        S.tab = 'editor'
        if host.changed then host.changed('new', first) end
        say(string.format('Made %d empty example set%s for this job. Choose one in the list and fill it.', made, made == 1 and '' or 's'))
    end

    local function do_clear()
        local b = host.bucket()
        local key = bucket_key()
        Clear.clear(b, host.backups, key)
        S.confirm = false
        select_set(nil)
        if host.save then host.save() end
        if host.changed then host.changed('clear') end
        say('Cleared. A backup is kept: press Undo clear to bring the sets back. Next: Templates, Import or NEW.')
    end

    local function do_undo_clear()
        local b = host.bucket()
        if Clear.undo(b, host.backups, bucket_key()) then
            select_set(nil)
            if host.save then host.save() end
            if host.changed then host.changed('undo_clear') end
            say('Your sets and modes are back.')
        end
    end

    local function draw_toolbar()
        local w = host.who and host.who() or {}
        if W.pill('NEW', 'gp_new', bw('NEW'), 'go', 'Makes a new empty set with a name picked for you (Idle, Engaged...). Click its boxes to fill it.') then do_new() end
        W.same(6)
        if W.pill('Job sets', 'gp_jobsets', bw('Job sets'), nil, 'Make example sets for this job, empty, ready to fill. Sets you already have are left alone.') then do_job_sets() end
        W.same(6)
        if W.pill('Clear', 'gp_clear', bw('Clear'), nil, 'Start a fresh GearSwap: wipe the sets and modes of this job only. It asks first and keeps a backup.') then
            if Clear.is_empty(host.bucket()) then say('There are no sets to clear.') else S.confirm = true end
        end
        if Clear.can_undo(host.backups, bucket_key()) then
            W.same(6)
            if W.pill('Undo clear', 'gp_undoclear', bw('Undo clear'), 'go', 'Bring back the sets and modes you cleared.') then do_undo_clear() end
        end
        for _, t in ipairs(host.toolbar or {}) do
            W.same(6)
            if W.pill(t.label, 'gp_tb_' .. t.id, bw(t.label), nil, t.tip) then
                local answer = t.run()
                if type(answer) == 'string' then say(answer) end      -- what the press did, drawn in the frame of the press
            end
        end
        if S.confirm then
            -- in the window, never a modal OS prompt
            local ans = W.confirm('gp_clear_ask', Clear.ask_text(w.code, w.name), 'Yes', 'No')
            if ans == 'yes' then do_clear() elseif ans == 'no' then S.confirm = false end
        end
    end

    -- ------------------------------------------------------------ Live
    -- ------------------------------------------------------------ tables placed by hand
    -- ("too many scroll down bars") nothing in the panel has a scrolling box of its own: columns are placed on the page itself
    local function rowh() return lineh() + sc(5) end
    local function put(x, y, text, key)
        g.SetCursorPos({ x, y })
        W.text(text, key)
    end
    local function below(x, y)
        g.SetCursorPos({ x, y })
        if g.Dummy then g.Dummy({ 1, 1 }) end
    end

    local function wear_diff() return host.wear_diff and host.wear_diff(S.work or {}) or {} end

    local function fit(s, w)
        s = tostring(s)
        if text_w(s) <= w then return s, false end
        while #s > 1 and text_w(s .. '...') > w do s = s:sub(1, -2) end
        return s .. '...', true
    end

    -- stat and change, as many pairs side by side (up to three) as the room takes. Returns the height.
    local function stat_table(parts, x, y, room)
        local cells = {}
        for _, p in ipairs(parts) do
            -- the game keeps haste in hundredths of a percent
            local v = (p.label == 'Haste' and math.abs(p.delta) >= 100) and string.format('%+g%%', p.delta / 100) or string.format('%+d', p.delta)
            cells[#cells + 1] = { tostring(p.label), v, p.delta > 0 and 'ok' or 'bad' }
        end
        local n = math.max(1, math.min(3, #cells))
        local lw, vw
        while true do
            lw, vw = {}, {}
            for c = 1, n do lw[c], vw[c] = text_w('Stat'), text_w('Change') end
            for i, c in ipairs(cells) do
                local k = (i - 1) % n + 1
                lw[k], vw[k] = math.max(lw[k], text_w(c[1])), math.max(vw[k], text_w(c[2]))
            end
            local cols = {}
            for c = 1, n do cols[#cols + 1], cols[#cols + 2] = lw[c], vw[c] end
            if n == 1 or W.boxed_w(cols) <= room then break end
            n = n - 1
        end
        local cols, rows = {}, { { head = true } }
        for c = 1, n do
            cols[#cols + 1], cols[#cols + 2] = lw[c], vw[c]
            rows[1][2 * c - 1], rows[1][2 * c] = { 'Stat', 'muted' }, { 'Change', 'muted' }
        end
        for i, c in ipairs(cells) do
            local k = (i - 1) % n + 1
            if k == 1 then rows[#rows + 1] = {} end
            rows[#rows][2 * k - 1], rows[#rows][2 * k] = { c[1], 'secondary' }, { c[2], c[3] }
        end
        g.SetCursorPos({ x, y })
        local _, h = W.boxed('##xkgp_totals_t' .. (S.tab or '') .. tostring(#cells), cols, rows)
        return h + sc(4)
    end

    -- Slot | Now wearing | This set: every slot Wear changes. Returns the height.
    local function wear_table(diff, x, y, room)
        local sw, a, b = text_w('Slot'), text_w('Now wearing'), text_w('This set')
        for _, d in ipairs(diff) do
            sw = math.max(sw, text_w(Grid.NAME[d.e] or '?'))
            a, b = math.max(a, text_w(d.from or 'empty')), math.max(b, text_w(d.to or 'empty'))
        end
        local rest = math.max(sc(80), room - W.boxed_w({ sw, 0, 0 }))
        if a + b > rest then
            local half = math.floor(rest / 2)
            if a < half then b = rest - a elseif b < half then a = rest - b else a, b = half, half end
        end
        local function name(text, w, key)
            return function()
                local short, cut = fit(text, w)
                W.text(short, key)
                if cut then W.tip(text) end
            end
        end
        local rows = { { { 'Slot', 'muted' }, { 'Now wearing', 'muted' }, { 'This set', 'muted' }, head = true } }
        for _, d in ipairs(diff) do
            rows[#rows + 1] = { { Grid.NAME[d.e] or '?', 'secondary' }, name(d.from or 'empty', a, 'text'), name(d.to or 'empty', b, 'gold') }
        end
        g.SetCursorPos({ x, y })
        local _, h = W.boxed('##xkgp_wear_t', { sw, a, b }, rows)
        return h + sc(4)
    end

    -- ------------------------------------------------------------ one page layout for Live and Editor
    -- the Restore buttons (a host that has them) go under the boxes: returns their height
    local function gear_buttons(x, y, room)
        if not host.gear_buttons then return 0 end
        if g.SetCursorPos then g.SetCursorPos({ x, y }) end
        return host.gear_buttons(room) or 0
    end
    local function buttons_w() return host.gear_buttons_w and host.gear_buttons_w() or 0 end

    -- the first column (colW wide, down to `bottom`) is drawn; the numbers go beside it and third(x, y, room) beside those. A narrow window
    -- puts them under one another. Leaves the cursor under all of it.
    local function columns(x0, y0, aw, colW, bottom, third)
        local gap = sc(24)
        local beside = aw - colW - gap >= sc(300)
        local x, y = x0 + colW + gap, y0
        if not beside then x, y = x0, bottom + sc(6) end
        if host.draw_stats then
            if g.SetCursorPos then g.SetCursorPos({ x, y }) end
            local w, h = host.draw_stats(beside and (aw - colW - gap) or aw)
            w, h = w or sc(380), h or sc(300)
            bottom = math.max(bottom, y + h)
            if beside and aw - (x - x0) - w - gap >= sc(280) then
                x = x + w + gap                             -- the table in a column of its own
            else
                y = y + h + sc(10)                          -- the table under the numbers
            end
        end
        bottom = math.max(bottom, y + third(x, y, aw - (x - x0)))
        below(x0, bottom)
    end

    -- the small grid and what is under and beside it. grid_spec: the grid; under(x, y, room) draws under the boxes and returns its height
    local function grid_page(grid_spec, row_w, under, third)
        local x0, y0, aw = 0, 0, 0
        if g.GetCursorPos then x0, y0 = xy(g.GetCursorPos()) end
        if g.GetContentRegionAvail then aw = xy(g.GetContentRegionAvail()) end
        local clicked = small.draw(grid_spec)
        local gw, gh = 0, 0
        for _, r in pairs(small.last and small.last.rects or {}) do
            gw, gh = math.max(gw, r.x + r.w), math.max(gh, r.y + r.h)
        end
        local colW = math.min(math.max(gw, row_w), math.max(gw, aw))
        local by = y0 + gh + sc(6)
        local h = under(x0, by, aw)
        columns(x0, y0, aw, colW, by + h, third)
        return clicked
    end

    -- ------------------------------------------------------------ Live
    -- ("I need to be able to see the gear I'm wearing now") the worn boxes, Restore under them, the numbers and what the gear
    -- gives beside them; a host without numbers lists every slot's piece by name there
    local function draw_worn(worn)
        S.drawn.live = grid_page({ id = 'live', items = worn, more = 'What you have on there now.' }, buttons_w(),
            function(x, y, room) return gear_buttons(x, y, room) end,
            function(x, y, room)
                local cy = y
                local function line(text, key)
                    put(x, cy, text, key)
                    cy = cy + rowh()
                end
                if host.draw_stats and host.set_totals then
                    local total, _, pieces = host.set_totals({})
                    line(string.format('Your gear gives (%d piece%s)', pieces, pieces == 1 and '' or 's'), 'gold')
                    W.tip('Every stat of the pieces you wear now, added up.')
                    if #total == 0 then line('No stats on these pieces.', 'muted') else cy = cy + stat_table(total, x, cy, room) end
                else
                    line('Slot: piece', 'muted')
                    for _, row in ipairs(Grid.ORDER) do
                        for _, e in ipairs(row) do
                            local name = worn[e] and worn[e].name or ''
                            line(string.format('%s: %s', Grid.NAME[e], name ~= '' and name or '-'), name ~= '' and 'text' or 'muted')
                        end
                    end
                end
                return cy - y
            end)
    end

    local function draw_live()
        local list = host.warnings and host.warnings() or {}
        W.text('Wearing now', 'secondary')
        W.tip('What you have on right now. Point at a box to see the piece.')
        local note = host.worn_note and host.worn_note() or nil
        if note then W.same(8) W.text(note, 'ok') end
        draw_worn(host.worn and host.worn() or {})
        W.rule()
        if host.draw_live_top then
            -- a host that draws its own switches and set pickers here (the player's Gear tab); a mate's view keeps the modes below
            host.draw_live_top()
        elseif host.modes then
            local act = Modes.active(host.modes(), host.active and host.active() or {}, has_set)
            W.note('Active: ' .. act.why, act.exists == false and 'bad' or 'text')
            W.tip('Which set is worn now and why. The modes below pick the set.')
            draw_modes()
        elseif host.no_modes then
            W.note(host.no_modes, 'muted')
        end
        if #list == 0 then W.muted('No warnings.') else
            W.text(string.format('Warnings (%d)', #list), 'gold')
            for i, x in ipairs(list) do
                if i > 4 then W.muted(string.format('... and %d more', #list - 4)) break end
                W.text(x.text, x.level == 'bad' and 'bad' or 'secondary')
            end
        end
    end

    -- ------------------------------------------------------------ Editor
    local function draw_set_list()
        local list = names()
        if #list == 0 then
            W.muted('No sets yet for this job. Press NEW, Templates or Import.')
            return
        end
        local cur = S.sel
        local pickn = W.combo('##xkgp_sets', cur or '(choose a set)', list, { width = 190,
            tip = 'Your sets for this job. Choose one to edit it. Nothing is worn until you press Wear.' })
        if pickn then select_set(pickn) end
        if cur then
            W.same(8)
            W.muted(string.format('%d of 16 slots', count(S.work)))
            W.tip('How many pieces this set names. Where it names no piece, you keep what you were wearing.')
        end
        -- Rename (a host that can follow the name into its rows gives sets.rename): a name box with OK and Cancel
        if S.sel and host.sets.rename and g.InputText then
            W.same(6)
            if W.pill('Rename', 'gp_ren', bw('Rename'), nil, 'Give this set another name. Rows that use it follow.') then
                S.renaming, S.renameBuf = S.sel, { S.sel }
            end
            if S.sel and S.renaming == S.sel then      -- both nil with no set chosen: a name box with no buffer broke the whole tab (live 12/10)
                g.InputText('##xkgp_rename', S.renameBuf, 48)
                W.same(6)
                if W.pill('OK', 'gp_ren_ok', bw('OK'), 'go', 'Save the new name.') then
                    local name = tostring(S.renameBuf[1] or ''):gsub('%z.*', ''):gsub('^%s+', ''):gsub('%s+$', '')
                    local ok, why = true, nil
                    if name ~= '' and name ~= S.sel then ok, why = host.sets.rename(S.sel, name) end
                    if name == '' then
                        say('A set needs a name.')
                    elseif ok == false then
                        say(tostring(why or 'The set could not be renamed.'))
                    else
                        if host.changed then host.changed('rename', name) end
                        S.renaming = nil
                        select_set(name)
                        say('Renamed to ' .. name .. '.')
                        return
                    end
                end
                W.same(6)
                if W.pill('Cancel', 'gp_ren_no', bw('Cancel'), nil, 'Keep the old name.') then S.renaming = nil end
            end
        end
    end

    -- what the set gives (the total of everything on with it), then what Wear would change. Returns the height.
    local function draw_tables(x, y, room)
        local cy = y
        local function line(text, key)
            put(x, cy, text, key)
            cy = cy + rowh()
        end
        if host.set_totals then
            -- the total is the set laid over what is worn now: an empty set's total is simply what you wear, and says so
            local total, _, pieces = host.set_totals(S.work or {})
            line(string.format('With this set on (%d piece%s)', pieces, pieces == 1 and '' or 's'), 'gold')
            W.tip('Every stat you would have with this set on: its pieces, plus what you wear now where it names no piece.')
            if count(S.work) == 0 then line('Note: it is empty, so this is what you wear now.', 'muted') end
            if #total == 0 then line('No stats on these pieces.', 'muted') else cy = cy + stat_table(total, x, cy, room) end
            cy = cy + sc(10)
        end
        line('Swap changes', 'gold')
        W.tip('What would change from what you wear now if you put this set on.')
        local diff = wear_diff()
        if #diff == 0 then
            line('Wear changes nothing.', 'muted')
        else
            line(string.format('Wear changes %d slot%s:', #diff, #diff == 1 and '' or 's'), 'text')
            cy = cy + wear_table(diff, x, cy, room) + sc(10)
        end
        if host.set_changes then
            local parts, unknown = host.set_changes(S.work or {})
            if #parts > 0 then cy = cy + stat_table(parts, x, cy, room) end
            if (unknown or 0) > 0 then line(string.format('%d piece%s not read yet.', unknown, unknown == 1 and '' or 's'), 'muted') end
        end
        return cy - y
    end

    local HINT = 'Not saved yet. Press Save.'

    -- Save, Undo, Wear and Delete, directly under the grid
    local function draw_buttons(diff)
        if W.pill('Save', 'gp_save', bw('Save'), S.dirty and 'go' or nil, S.dirty and 'Keep this set as you see it.' or 'Nothing to save.') and S.dirty then
            local okPut, why = host.sets.put(S.sel, deep(S.work))
            if okPut == false then
                say(tostring(why or 'The set could not be saved.'))
            else
                S.saved = deep(S.work)
                S.dirty = false
                if host.save then host.save() end
                if host.changed then host.changed('save', S.sel) end
                say('Saved ' .. S.sel .. '.')
            end
        end
        W.same(6)
        if W.pill('Undo', 'gp_undo', bw('Undo'), nil, 'Drop the changes you have not saved.') then
            if S.dirty then
                S.work = deep(S.saved)
                S.dirty = false
                if host.preview then host.preview(S.work) end
                say('Selection dropped: the slots show the saved set.')
            else
                say('Nothing to undo: no piece is selected.')
            end
        end
        W.same(6)
        if W.pill('Wear', 'gp_wear', bw('Wear'), #diff > 0 and 'go' or nil, 'Puts this set on. Swap changes lists every slot it changes.') then
            if #diff == 0 then
                say('Nothing is selected to put on: pick a piece in a slot first.')
            else
                local result = host.wear and host.wear(S.work) or nil
                say(result or 'Wearing ' .. S.sel .. '.')
            end
        end
        W.same(6)
        if W.pill('Delete', 'gp_del', bw('Delete'), nil, 'Delete this set. It asks first. Delete keeps no backup (Clear does).') then S.confirmDel = S.sel end
    end

    -- the page of the chosen set: the grid with its buttons under it, then the shared layout
    local function draw_set_page()
        local chg = changed_slots()
        local row = 0                                       -- the width of the button row
        for _, label in ipairs({ 'Save', 'Undo', 'Wear', 'Delete' }) do row = row + sc(bw(label)) + sc(6) end
        local clicked = grid_page({ id = 'edit', items = S.work, selected = S.pickE, changed = chg,
            more = 'Click to choose a piece here. Where this set names no piece, you keep what you were wearing.' },
            math.max(row, text_w(HINT), buttons_w()),
            function(x, y, room)
                g.SetCursorPos({ x, y })
                draw_buttons(wear_diff())
                local hy = y + math.max(sc(30), rowh() + sc(8))
                if S.dirty then put(x, hy, HINT, 'gold') end
                local ry = hy + rowh()
                return ry - y + gear_buttons(x, ry, room)
            end, draw_tables)
        S.drawn.edit = clicked
        return clicked
    end

    local function draw_editor()
        draw_toolbar()
        -- the set picker sits on its own line under NEW, where it is easy to see, never at the far end of the button row
        draw_set_list()
        if not S.sel then
            draw_notice()
            if host.gear_buttons then host.gear_buttons() end
            return
        end
        -- the question and the answer to a press have their room above the page, and are drawn there after the buttons have run
        local nx, ny = 0, 0
        if g.GetCursorPos then nx, ny = xy(g.GetCursorPos()) end
        local asking = S.confirmDel == S.sel
        local room = rowh() + (asking and (rowh() + sc(34)) or 0)
        if g.Dummy then g.Dummy({ 1, room }) end
        local clicked = draw_set_page()
        local ex, ey = 0, 0
        if g.GetCursorPos then ex, ey = xy(g.GetCursorPos()) end
        if clicked ~= nil then
            if S.pickE == clicked and slide.any() then      -- a picker that closed by itself opens again at once
                S.pickE = nil
                slide.close()
            else
                S.pickE = clicked
                S.picked = S.work[clicked] and S.work[clicked].id or nil
                S.pending, S.justOpened, S.hoverItem = nil, true, nil
                slide.open('left', string.format('%s: choose %s', Grid.NAME[clicked], clicked <= 3 and 'a weapon' or 'a piece'), 'pick' .. clicked)
                slide.open('right', 'Item details', 'det')
            end
        end
        local drew = false
        if asking then
            g.SetCursorPos({ nx, ny })
            local used = host.sets.uses and host.sets.uses(S.sel) or 0
            local ask = 'Delete the set ' .. S.sel .. '?'
            if type(used) == 'number' and used > 0 then
                ask = ask .. ' ' .. used .. (used == 1 and ' Wear row uses' or ' Wear rows use') .. " this set and will show 'set missing'."
            end
            local ans = W.confirm('gp_del_ask', ask, 'Delete', 'Keep')
            drew = true
            if ans == 'yes' then
                host.sets.delete(S.sel)
                if host.save then host.save() end
                if host.changed then host.changed('delete', S.sel) end
                S.confirmDel = nil
                select_set(nil)
            elseif ans == 'no' then S.confirmDel = nil end
        end
        if S.notice and now() - S.noticeAt < 12 then
            g.SetCursorPos({ nx, ny + room - rowh() })
            W.note(S.notice, 'muted')
            drew = true
        end
        if drew then below(ex, ey) end
    end

    -- ------------------------------------------------------------ the slide-in panels
    local function entries_of(e)
        local at = S.itemsAt[e]
        local rev = host.items_rev and host.items_rev() or nil
        S.itemsRev = S.itemsRev or {}
        if not at or now() - at > 2 or S.itemsRev[e] ~= rev then
            S.items[e] = host.items(e, S.pickAll) or {}
            S.itemsAt[e], S.itemsRev[e] = now(), rev
        end
        return S.items[e]
    end

    local function choose(e, entry)
        if entry == nil then S.work[e] = host.empty_slots and { id = 0, name = '' } or nil     -- a mate's set can name a slot taken off
        else S.work[e] = { id = entry.id, name = entry.name, augments = entry.aug } end
        S.picked = entry and entry.id or nil
        note_dirty()
    end

    -- the picker and its details go away together
    local function close_picker()
        S.pickE, S.pending, S.hoverItem = nil, nil, nil
        slide.close()
    end

    local function draw_slides(area)
        local e = S.pickE
        if not (e and S.work) then
            if slide.any() then
                local l = { x = area.x, y = area.y, w = math.floor(area.w * 0.5), h = area.h }
                slide.draw('left', l, function() end)
                slide.draw('right', area, function() end)
            end
            return
        end
        local who = host.who and host.who() or {}
        local list = Pick.filter(entries_of(e), e, { job = who.job, lvl = who.lvl, race = who.race }, { all = S.pickAll, search = S.search[1] })
        -- a small box with the details beside it, so there is room to click away
        local boxW = math.min(sc(300), math.floor(area.w * 0.5))
        local boxH = math.min(sc(420), area.h)
        local lefthome = { x = area.x, y = area.y, w = boxW, h = boxH }
        local righthome = { x = area.x + boxW + sc(6), y = area.y, w = boxW, h = boxH }
        slide.draw('left', lefthome, function(w, h)
            local lb = host.labels or {}
            if W.pill(lb.job or 'Job and level', 'gp_f_job', bw(lb.job or 'Job and level'), not S.pickAll and 'on' or nil, lb.jobTip or 'Only what this job and level can wear.') then S.pickAll = false S.itemsAt[e] = nil end
            W.same(6)
            if W.pill(lb.all or 'All owned', 'gp_f_all', bw(lb.all or 'All owned'), S.pickAll and 'on' or nil, lb.allTip or 'Every piece you own for this slot, even what this job cannot wear yet.') then S.pickAll = true S.itemsAt[e] = nil end
            if W.pill('Take off', 'gp_f_off', bw('Take off'), nil, 'Leave this slot empty in the set.') then choose(e, nil) close_picker() return end
            if g.InputText then g.InputText('##xkgp_search', S.search, 24) W.tip('Type part of a name to shorten the list.') end
            local cur = S.work[e]
            W.muted('In this slot: ' .. (cur and cur.name or 'empty'))
            W.muted(S.pending and 'Press Confirm beside the name.' or 'Click a piece, then Confirm.')
            local confirmed = false
            local clicked, hovered = pick.list({ id = 'p' .. e, list = list, selected = S.pending and S.pending.id or S.picked, w = 0, h = math.max(sc(80), h - sc(140)),
                chosen = S.pending, confirm_w = sc(bw('Confirm')) + sc(8), confirm = function()
                    if W.pill('Confirm', 'gp_f_ok', bw('Confirm'), 'go', 'Put ' .. tostring(S.pending.name) .. ' in the slot and close.') then confirmed = true end
                end,
                empty = S.pickAll and 'You own nothing for this slot.' or 'Nothing this job can wear. Try All owned.', row = sc(30) })
            if confirmed and S.pending then
                choose(e, S.pending)
                close_picker()
                return
            end
            if hovered then
                S.hoverItem = hovered
                hint(tostring(hovered.name or '?') .. ': click it, then Confirm to put it in the set. Its details are on the right.')
            end
            if clicked and clicked.ok == false and host.block_unwearable then
                say(string.format('%s: %s.', tostring(clicked.name), tostring(clicked.why or 'it cannot be worn')))
                S.hoverItem = clicked
            elseif clicked then
                S.pending, S.hoverItem = clicked, clicked        -- chosen with Confirm, so a stray click changes nothing
            end
        end)
        local shown = S.hoverItem or S.pending
        if shown == nil and S.picked then for _, x in ipairs(list) do if x.id == S.picked then shown = x break end end end
        slide.draw('right', righthome, function(w, h)
            if shown then W.muted(S.work[e] and S.work[e].id == shown.id and 'In the set now' or 'Click it, then Confirm') end
            if shown and host.compare then
                local cmp = host.compare(shown, e)
                if cmp and cmp ~= '' then W.note('Against what is there now: ' .. cmp, 'secondary') end
            end
            pick.details({ id = 'd', entry = shown, w = 0, h = math.max(sc(80), h - sc(60)) })
        end)
    end

    -- ------------------------------------------------------------ the whole panel
    -- the Live / Editor page tabs: drawn as page tabs, unlike the action buttons. A host with tabs_outside draws them itself
    -- (at the very top of its page, above its own buttons) by calling this.
    function self.draw_tabs()
        local tab = W.page_tabs({
            { id = 'live', label = 'Live', w = 120, tip = 'Live: what you wear now and the set for each moment. A change here works at once.' },
            { id = 'editor', label = 'Editor', w = 120, tip = 'Editor: build and fill your sets. Nothing you wear changes until you press Wear.' },
        }, S.tab)
        if tab then S.tab = tab slide.close_now() S.pickE = nil if probe then probe.input('tab') end end
        return tab
    end
    function self.current_tab() return S.tab end

    local function draw_head()
        W.gold(host.title and host.title() or 'Gear')
        W.tip('Whose gear and which job this page shows.')
        if host.owner then
            W.same(10)
            W.text(host.owner() or '', 'secondary')
            W.tip('Who dresses this character: the sets here, or a GearSwap Lua file.')
        end
        W.same(10)
        if W.pill('?', 'gp_help', 30, S.help and 'on' or nil, 'Shows or hides a short guide to this tab.') then S.help = not S.help end
        if host.head_extra then host.head_extra() end
        if S.help then
            W.note('Live shows what you wear and what the modes pick. Editor builds sets: NEW makes one, click a slot to choose a piece, Save keeps it, Wear puts it on. Nothing is worn until you press Wear.', 'secondary')
            for _, m in ipairs(Modes.MODES) do W.note(Modes.explain(m.name), 'muted') end
        end
        if not host.tabs_outside then self.draw_tabs() end
    end

    function self.frame()
        S.frames = S.frames + 1
        local ctx = bucket_key()
        if S.ctx ~= ctx then S.ctx = ctx select_set(nil) S.confirm = false end
        local ax, ay = 0, 0
        if g.GetCursorScreenPos then ax, ay = xy(g.GetCursorScreenPos()) end
        local aw, ah = 600, 500
        if g.GetContentRegionAvail then aw, ah = xy(g.GetContentRegionAvail()) end
        local wx, wy, ww, wh = 0, 0, 0, 0
        if g.GetWindowPos then wx, wy = xy(g.GetWindowPos()) end
        if g.GetWindowSize then ww, wh = xy(g.GetWindowSize()) end
        local focused = true
        if g.IsWindowFocused then local ok, v = pcall(g.IsWindowFocused, rawget(_G, 'ImGuiFocusedFlags_RootAndChildWindows') or 3) if ok then focused = v == true end end
        slide.begin_frame({ win = { x = wx, y = wy, w = ww, h = wh }, focused = focused, ctx = ctx .. '|' .. S.tab })
        -- the page may be scrolled: the floating panels start at the window's top, not above it
        local area = { x = ax, y = math.max(ay, wy), w = aw, h = math.max(ah, sc(300)) }
        self.area = area
        local probing = probe ~= nil and probe.on()
        if probing then
            probe.begin(g, env.time)
            probe.watch('panel.area', aw, ah)
            probe.watch('panel.window', ww, wh)
            probe.watch('panel.context', ctx .. '|' .. S.tab)
            if g.GetScrollY then
                local okY, sy = pcall(g.GetScrollY)
                local okM, sm = pcall(g.GetScrollMaxY or function() return 0 end)
                probe.watch('panel.scroll', okY and tonumber(sy) or 0, okM and tonumber(sm) or 0)
            end
        end
        draw_head()
        W.rule()
        local notice = host.notice and host.notice() or nil
        if notice then W.note(notice, 'gold') end
        if S.tab == 'live' then draw_live() else draw_editor() end
        if host.after then host.after() end
        -- the click outside the open panels closes them (a click on a panel is theirs); Esc is the host's key hook (self.key). The panels are drawn
        -- FIRST: their rects are only known once drawn, and a press judged before that counted as outside and lost the pick
        if S.tab == 'editor' then draw_slides(area) end
        if slide.any() and g.IsMouseClicked and g.IsMouseClicked(0) and g.GetMousePos then
            local mx, my = xy(g.GetMousePos())
            if not S.justOpened and slide.click(mx, my) then S.pickE, S.pending = nil, nil end
        end
        S.justOpened = nil
        S.rects = { area = area, lastGrid = small.last }
        if probing then
            -- the height the panel really took (the cursor under it, from where it started) and the grid it drew
            local _, cy = 0, ay
            if g.GetCursorScreenPos then _, cy = xy(g.GetCursorScreenPos()) end
            probe.watch('panel.content_height', cy - ay)
            local gl = small.last
            if type(gl) == 'table' then probe.watch('panel.grid', gl.w, gl.h) end
            probe.watch('panel.panels_open', slide.any() and 1 or 0)
            if g.GetScrollY then
                local okY, sy = pcall(g.GetScrollY)
                local okM, sm = pcall(g.GetScrollMaxY or function() return 0 end)
                probe.watch('panel.scroll_after', okY and tonumber(sy) or 0, okM and tonumber(sm) or 0)
            end
            probe.flush(now())
        end
    end

    -- Esc: the host's key hook gives the key code; true when the panels took it
    function self.key(vk)
        if probe then probe.input('key') end
        if slide.key(vk) then S.pickE = nil return true end
        return false
    end

    function self.layout() return S.rects end
    function self.select(name) select_set(name) end
    function self.choose(e, entry) if S.work then choose(e, entry) end end
    function self.do_new() do_new() end
    function self.tab(t) S.tab = t end

    return self
end

return M
