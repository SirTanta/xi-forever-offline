--[[
xk_ui_widgets.lua: the widgets of xikit, the clean window look shared by every addon that uses the kit: label, pill (button),
combo, radio pair (On / Off), chip (Pending, Saved, Error), card, tab bar, section fold, "coming soon" entry, confirm dialog, tooltip.

  W = require('xk_ui_widgets').new({ imgui = g, theme = function() return theme end, dens = function() return name, ui end,
                                     scale = function() return 1 end, hover = function(text) end })

Only a small ImGui subset is used (Text, TextColored, SameLine, Button, Selectable, BeginCombo/EndCombo, BeginChild/EndChild, PushStyleColor,
SetTooltip, IsItemHovered, SetNextItemWidth, Separator, Dummy), so the same code runs on the recording fake of the tests.
Every function that can change something returns the NEW value only when the player changed it, else nil.
A widget never sends anything: the caller does, so one place owns every command.
]]

local M = { VERSION = 1 }

local function col(g, name)
    local v = rawget(_G, name)
    return v
end

function M.new(env)
    local W = {}
    local g = env.imgui
    local function theme() return env.theme() end
    local function sc(n) return math.floor(n * (env.scale and env.scale() or 1) + 0.5) end
    local function ui() local _, t = env.dens() return t end

    local pushed = 0
    local function push(id, c)
        local idv = col(g, id)
        if idv ~= nil and c then
            -- a failed push counts for nothing, so what is popped is exactly what was pushed
            local ok = pcall(g.PushStyleColor, idv, c)
            if ok then pushed = pushed + 1 return 1 end
        end
        return 0
    end
    local function pop(n) if n > 0 then g.PopStyleColor(n) pushed = pushed - n end end

    -- the hover text goes to the tooltip and to the caller's help bar
    -- The tooltip is drawn as plain text, wrapped (Ashita hands SetTooltip's text to ImGui as a printf format, so a '%' in it must not reach it raw).
    local function tooltip(text)
        text = tostring(text)
        if g.BeginTooltip and g.EndTooltip and g.TextUnformatted then
            local ok, began = pcall(g.BeginTooltip)
            if ok and began ~= false then
                pcall(function()
                    local size = g.GetFontSize and tonumber(g.GetFontSize()) or nil
                    local wrapped = g.PushTextWrapPos ~= nil and g.PopTextWrapPos ~= nil
                    if wrapped then g.PushTextWrapPos((size and size > 0) and size * 27 or sc(350)) end
                    local okT = pcall(g.TextUnformatted, text)
                    if wrapped then g.PopTextWrapPos() end
                    if not okT then error('tooltip text') end
                end)
                g.EndTooltip()
                return
            end
        end
        if g.SetTooltip then g.SetTooltip((text:gsub('%%', '%%%%'))) end
    end

    function W.tip(text)
        if not text or text == '' then return end
        if g.IsItemHovered and g.IsItemHovered() then
            if env.hover then env.hover(text) end
            tooltip(text)
        end
    end

    function W.same(x) g.SameLine(0, x and sc(x) or sc(ui().gap)) end
    function W.gap(n) if g.Dummy then g.Dummy({ 0, sc(n or ui().gap) }) end end
    function W.rule() if g.Separator then g.Separator() end end

    function W.text(s, key)
        local t = theme()
        g.TextColored(t[key or 'text'] or t.text, tostring(s))
    end
    function W.muted(s) W.text(s, 'muted') end
    -- a long line that wraps at the right edge of the window instead of running past it
    function W.note(s, key)
        local t = theme()
        local n = push('ImGuiCol_Text', t[key or 'muted'] or t.muted)
        local ok, err = pcall(g.TextWrapped, tostring(s))
        pop(n)
        if not ok then error(err, 0) end
    end
    function W.gold(s) W.text(s, 'gold') end

    -- a bordered table with light shading on every other row, placed at the cursor. cols = the column widths in pixels; rows = a list of
    -- rows, each a list of cells: nil, { text, colour key } or a function that draws the cell; head = true marks a section header row.
    -- The widths are fixed and there is no scrolling box. Returns the width and height it took.
    local CELL = 9      -- the padding and the border of one cell
    function W.boxed(id, cols, rows)
        local total = 1
        for _, w in ipairs(cols) do total = total + w + CELL end
        local line = (g.GetTextLineHeight and tonumber(g.GetTextLineHeight()) or sc(16))
        local function cursor_y()
            if g.GetCursorPosY then local ok, y = pcall(g.GetCursorPosY) if ok then return tonumber(y) or 0 end end
            return 0
        end
        local function flag(name, v) return col(g, name) or v end
        -- borders, row shading, fixed widths, no wider than its columns, nothing remembered between sessions
        local flags = flag('ImGuiTableFlags_Borders', 1920) + flag('ImGuiTableFlags_RowBg', 64) + flag('ImGuiTableFlags_SizingFixedFit', 8192)
            + flag('ImGuiTableFlags_NoHostExtendX', 65536) + flag('ImGuiTableFlags_NoSavedSettings', 16)
        local t = theme()
        local y0 = cursor_y()
        local n = push('ImGuiCol_TableRowBgAlt', { 1, 1, 1, 0.06 }) + push('ImGuiCol_TableBorderStrong', { 0.62, 0.55, 0.36, 0.55 })
            + push('ImGuiCol_TableBorderLight', { 0.62, 0.55, 0.36, 0.30 })
        local okb, began = pcall(g.BeginTable, id .. '/' .. #cols, #cols, flags)
        local failure = not okb and began or nil
        if okb and began then
            local ok, err = pcall(function()
                local fixed = flag('ImGuiTableColumnFlags_WidthFixed', 16)
                for i, w in ipairs(cols) do g.TableSetupColumn('##c' .. i, fixed, w) end
                for _, r in ipairs(rows) do
                    g.TableNextRow()
                    if r.head and g.TableSetBgColor and g.ColorConvertFloat4ToU32 and t.tabSel then
                        pcall(function() g.TableSetBgColor(flag('ImGuiTableBgTarget_RowBg0', 1), g.ColorConvertFloat4ToU32(t.tabSel)) end)
                    end
                    for i = 1, #cols do
                        g.TableSetColumnIndex(i - 1)      -- a cell that draws a label and its box moves on by itself
                        local c = r[i]
                        if type(c) == 'function' then c() elseif c then W.text(c[1], c[2]) end
                    end
                end
            end)
            g.EndTable()
            if not ok then failure = err end
        end
        pop(n)
        if failure then error(failure, 0) end
        local h = cursor_y() - y0
        if h <= 0 then h = #rows * (line + CELL) + sc(6) end
        return total, h
    end
    -- how wide a table of these columns is
    function W.boxed_w(cols)
        local total = 1
        for _, w in ipairs(cols) do total = total + w + CELL end
        return total
    end

    -- a line label in a fixed column (the label width of the density), then the next widget on the same line
    function W.label(s)
        local t = theme()
        local x0 = g.GetCursorPosX and tonumber(g.GetCursorPosX()) or nil
        g.TextColored(t.secondary, tostring(s))
        if g.SameLine then
            local colX = sc(ui().label)
            -- a label longer than the column (a large font, a long word) pushes the widget right instead of being drawn over by it
            if x0 and g.CalcTextSize then
                local ok, a = pcall(g.CalcTextSize, tostring(s))
                local tw = ok and (type(a) == 'table' and (a[1] or a.x) or a) or nil
                if tonumber(tw) and x0 + tonumber(tw) + sc(10) > colX then colX = x0 + tonumber(tw) + sc(10) end
            end
            g.SameLine(colX)
        end
    end

    -- a pill: one button. state = 'on' (lit), 'selected', 'danger', 'go' (the gold go button) or nil. Returns true when pressed.
    function W.pill(label, id, w, state, tip)
        local t = theme()
        local n = 0
        if state == 'on' or state == 'selected' then
            n = n + push('ImGuiCol_Button', t.tabSel) + push('ImGuiCol_ButtonHovered', t.rowSel) + push('ImGuiCol_Text', t.text)
        elseif state == 'danger' then
            n = n + push('ImGuiCol_Button', t.bad) + push('ImGuiCol_Text', t.goText)
        elseif state == 'go' then
            n = n + push('ImGuiCol_Button', t.goGold) + push('ImGuiCol_Text', t.goText)
        else
            n = n + push('ImGuiCol_Button', t.button) + push('ImGuiCol_Text', t.text)
        end
        -- the colours are popped even when the button call fails
        local okb, hit = pcall(g.Button, tostring(label) .. '##' .. tostring(id or label), { w and sc(w) or 0, sc(ui().pill) })
        pop(n)
        if not okb then error(hit, 0) end
        W.tip(tip)
        return hit == true
    end

    -- a drop down. values = { v ... }; opts = { width, labelOf = fn(v), tipOf = fn(v), tip = text, disabled }. Returns the picked value or nil.
    function W.combo(id, current, values, opts)
        opts = opts or {}
        local function name(v)
            if v == nil then return '(none)' end
            return opts.labelOf and opts.labelOf(v) or tostring(v)
        end
        local t = theme()
        if opts.width and g.SetNextItemWidth then g.SetNextItemWidth(sc(opts.width)) end
        local n = push('ImGuiCol_FrameBg', t.button) + push('ImGuiCol_Text', opts.disabled and t.muted or t.text)
        local picked
        local okc, opened = pcall(g.BeginCombo, tostring(id), name(current))
        local failure
        if okc and opened then
            -- EndCombo and the pops run even when something inside the list fails
            local okl, err = pcall(function()
                for i, v in ipairs(values) do
                    if g.Selectable(name(v) .. '##' .. tostring(i), v == current) and not opts.disabled then picked = v end
                    if opts.tipOf then W.tip(opts.tipOf(v)) end
                end
            end)
            g.EndCombo()
            if not okl then failure = err end
        elseif not okc then
            failure = opened
        end
        pop(n)
        if failure then error(failure, 0) end
        W.tip(opts.tip)
        if picked ~= nil and picked ~= current then return picked end
        return nil
    end

    -- a pair (or more) of radio buttons on one row: the two state option of a card, `On` and `Off`, side by side. options = { { value, label }, ... };
    -- opts = { tip, disabled, gap }. The label of each button is `<label>##<id>_<value>`. Returns the picked value only when the player picked another
    -- one than the current. Real ImGui draws a RadioButton; a host without one gets a lit pill per option (the same two clicks).
    function W.radio(id, current, options, opts)
        opts = opts or {}
        local picked
        for i, o in ipairs(options) do
            if i > 1 then W.same(opts.gap or 8) end
            local active = (o.value == current)
            local hit
            if g.RadioButton then
                local t = theme()
                local n = push('ImGuiCol_Text', opts.disabled and t.muted or t.text)
                local okr, res = pcall(g.RadioButton, tostring(o.label) .. '##' .. tostring(id) .. '_' .. tostring(o.value), active)
                pop(n)
                if not okr then error(res, 0) end
                hit = res
                W.tip(opts.tip)
            else
                hit = W.pill(o.label, tostring(id) .. '_' .. tostring(o.value), opts.w or 56, active and 'on' or nil, opts.tip)
            end
            if hit == true and not active and not opts.disabled then picked = o.value end
        end
        return picked
    end

    -- the usual On / Off pair
    W.ON_OFF = { { value = 'on', label = 'On' }, { value = 'off', label = 'Off' } }

    -- a status chip: kind = 'pending' | 'saved' | 'error' | 'info'
    local CHIP = { pending = 'gold', saved = 'ok', error = 'bad', info = 'muted' }
    function W.chip(kind, text)
        local t = theme()
        g.TextColored(t[CHIP[kind] or 'muted'] or t.muted, '[' .. tostring(text) .. ']')
    end

    -- a card: a bordered child. Returns true when open; call card_end() after.
    function W.card_begin(id, h)
        local t = theme()
        local n = push('ImGuiCol_ChildBg', t.panel)
        W._cardPush = n
        return g.BeginChild(tostring(id), { 0, h and sc(h) or 0 }, rawget(_G, 'ImGuiChildFlags_Borders') or rawget(_G, 'ImGuiChildFlags_Border') or 1) ~= false
    end
    function W.card_end()
        g.EndChild()
        pop(W._cardPush or 0)
        W._cardPush = 0
    end

    -- a row of tabs. Returns the picked id or nil (the current one is drawn lit)
    function W.tabs(list, current)
        local picked
        for i, item in ipairs(list) do
            if i > 1 then W.same(4) end
            if W.pill(item.label or item.id, 'tab_' .. item.id, item.w, item.id == current and 'selected' or nil, item.tip) and item.id ~= current then
                picked = item.id
            end
        end
        return picked
    end

    -- ("Live and Editor change menus: a different kind of highlight") page tabs: they switch the whole page, so they look unlike
    -- an action button or a toggle. Wider and taller, a flat strip: the selected page filled in the accent colour with a bright bar under it,
    -- the others flat (the panel colour) with muted text, and one thin rule under the whole row. Same ids as W.tabs ('tab_<id>').
    -- Returns the picked id or nil.
    function W.page_tabs(list, current)
        local t = theme()
        local picked
        local h = sc(ui().pill) + sc(6)
        local x0, y0, x1 = nil, nil, nil
        local function u32(c)
            return g.ColorConvertFloat4ToU32({ c[1] or c.x or 1, c[2] or c.y or 1, c[3] or c.z or 1, 1 })
        end
        for i, item in ipairs(list) do
            if i > 1 then g.SameLine(0, sc(2)) end
            local sel = item.id == current
            local label = tostring(item.label or item.id)
            local w = sc(item.w or 120)
            if g.CalcTextSize then
                local ok, a = pcall(g.CalcTextSize, label)
                local tw = ok and (type(a) == 'table' and (a[1] or a.x) or tonumber(a)) or nil
                if tw and tw + sc(40) > w then w = math.ceil(tw + sc(40)) end
            end
            local n = sel and (push('ImGuiCol_Button', t.tabSel) + push('ImGuiCol_ButtonHovered', t.tabSel) + push('ImGuiCol_ButtonActive', t.tabSel) + push('ImGuiCol_Text', t.text))
                or (push('ImGuiCol_Button', t.panel or t.button) + push('ImGuiCol_ButtonHovered', t.rowSel or t.button) + push('ImGuiCol_Text', t.muted))
            local okb, hit = pcall(g.Button, label .. '##tab_' .. tostring(item.id), { w, h })
            pop(n)
            if not okb then error(hit, 0) end
            W.tip(item.tip)
            if hit == true and not sel then picked = item.id end
            -- the bar under the selected page (and the row's extent for the rule), where the draw list is there
            pcall(function()
                local a, b = g.GetItemRectMin(), g.GetItemRectMax()
                local ax, by, bx = a[1] or a.x, b[2] or b.y, b[1] or b.x
                x0, y0, x1 = x0 or ax, by, bx
                if sel then g.GetWindowDrawList():AddRectFilled({ ax, by - sc(3) }, { bx, by }, u32(t.gold or t.text)) end
            end)
        end
        -- the thin rule under the row ties the tabs to the page below them
        if x0 then
            pcall(function()
                local right = x1
                if g.GetContentRegionAvail then
                    local av = g.GetContentRegionAvail()
                    right = math.max(x1, x0 + (av[1] or av.x or 0))
                end
                g.GetWindowDrawList():AddRectFilled({ x0, y0 }, { right, y0 + math.max(1, sc(1)) }, u32(t.tabSel or t.muted))
            end)
        end
        if g.Dummy then g.Dummy({ 0, sc(2) }) end
        return picked
    end

    -- a fold: a header button that opens and closes a section. Returns the new open state (changed) or nil.
    function W.fold(id, label, open, tip)
        local mark = open and 'v ' or '> '
        if W.pill(mark .. label, 'fold_' .. id, nil, nil, tip) then return not open end
        return nil
    end

    -- an entry that is shown and does nothing: text only, no button, no Selectable
    function W.coming_soon(label, tip)
        local t = theme()
        g.TextColored(t.muted, tostring(label) .. ' (coming soon)')
        W.tip(tip)
    end

    -- a confirm dialog drawn inline: the question, then two pills. Returns 'yes', 'no' or nil.
    function W.confirm(id, question, yes, no)
        W.text(question, 'gold')
        local r
        if W.pill(yes or 'Yes', id .. '_yes', 80, 'danger') then r = 'yes' end
        W.same(6)
        if W.pill(no or 'No', id .. '_no', 80) then r = 'no' end
        return r
    end

    function W.pushed() return pushed end
    return W
end

-- the tab strip of the product's main window, moved from its own code: buttons `max(110, text width + 28)` wide (the chosen one lit), the next tab
-- on the same line while it fits and on a new line when it does not, an optional control at the end, then a new line and a little air.
--   tabs = { { id, label }, ... }   tips = { [id] = text }   o = { prefix = 'gr-tab-', tail = fn() | nil, tail_w = 150 (unscaled px) }
-- Returns the id pressed (or nil). The chosen tab's content is drawn by the caller in the same frame.
function M.tab_strip(U, t, tabs, current, tips, o)
    local g = U.imgui()
    o = o or {}
    local picked
    for i, tab in ipairs(tabs) do
        local on = current == tab[1]
        local list = on and { { 'ImGuiCol_Button', t.tabSel } } or {}
        local bw = math.max(U.s(110), math.ceil(U.text_w(tab[2])) + U.s(28))
        if i > 1 then U.same_if_fits(bw) end   -- a narrow window (the minimum size, a large scale) puts the next tab on its own line, never past the edge
        U.with_colors(list, function()
            if U.button(tab[2] .. '##' .. (o.prefix or 'tab-') .. tab[1], bw) then picked = tab[1] end
        end)
        U.tooltip(tips and tips[tab[1]])
    end
    if o.tail then
        U.same_if_fits(U.s(o.tail_w or 150))
        pcall(o.tail)
    end
    g.NewLine()
    if g.Dummy then g.Dummy({ 1, U.s(4) }) end
    return picked
end

return M
