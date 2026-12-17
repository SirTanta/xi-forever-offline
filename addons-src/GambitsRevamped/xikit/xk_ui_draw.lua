--[[
xk_ui_draw.lua (xikit): the drawing helpers of the product's main window, moved here from its editor so a second window can be drawn by the
SAME code: outlined text, the pointing hand, the FFXII pill, the row bar, an option row of a list, headings, notes, buttons, combos, wrapped
text, a child region, colour scopes, tooltips that also feed the help strip.

  U = require('xk_ui_draw').new({
        imgui = fn() -> the ImGui table,      theme = fn() -> the theme table,        s = fn(px) -> scaled px,
        pc = fn(text) -> text (optional: a font without the percent sign writes "pct"),
        hover = fn(text) (optional: where the help strip hears what the mouse is on),
        tip = fn(text) -> text (optional: the text SetTooltip is given),
        density = fn() -> 'compact' | 'normal' | 'roomy' (optional),   available = fn() -> width (optional) })

Every call is the code the main window always used; only the places it read its own state are parameters now. Every Push has its Pop, a
failing call inside a scope is re-raised after the pop. Nothing here sends anything.
]]

local M = { VERSION = 1 }

local function times(c, f)
    return { math.min(c[1] * f, 1.0), math.min(c[2] * f, 1.0), math.min(c[3] * f, 1.0), c[4] }
end
M.times = times

function M.new(env)
    local U = { state = {} }
    local S = U.state
    local function imgui() return env.imgui() end
    local function theme() return env.theme() end
    local function s(px) return env.s and env.s(px) or px end
    local function pc(text)
        text = tostring(text or '')
        if env.pc then return env.pc(text) end
        return text
    end
    U.imgui, U.s, U.times, U.pc = imgui, s, times, pc

    -- the screen position of the cursor as {x, y}: this ImGui binding may return two numbers or one table
    local function screen_pos()
        local a, b = imgui().GetCursorScreenPos()
        if type(a) == 'table' then
            return { a[1] or a.x or 0, a[2] or a.y or 0 }
        end
        return { a or 0, b or 0 }
    end
    U.screen_pos = screen_pos

    -- Pushes colours, runs fn, pops exactly what was pushed (also when fn fails), then re-raises the error
    local function with_colors(list, fn, ...)
        local g = imgui()
        local pushed = 0
        for _, item in ipairs(list) do
            local id = rawget(_G, item[1])
            if id ~= nil and item[2] ~= nil and g.PushStyleColor then
                -- counted only when the push worked, so the pop below takes back exactly what was pushed
                if pcall(g.PushStyleColor, id, item[2]) then pushed = pushed + 1 end
            end
        end
        local ok, err = pcall(fn, ...)
        if pushed > 0 and g.PopStyleColor then
            g.PopStyleColor(pushed)
        end
        if not ok then
            error(err, 0)
        end
    end
    U.with_colors = with_colors

    -- Runs fn, then close() always (an error must not leave ImGui's stacks unbalanced)
    local function scoped(open, close, fn, ...)
        local ok, err = pcall(fn, ...)
        close()
        if not ok then
            error(err, 0)
        end
    end
    U.scoped = scoped

    -- BeginChild takes child FLAGS (a number), never a boolean (Ashita v4 sol binding)
    local function child(id, size, fn)
        local g = imgui()
        local shown = g.BeginChild(id, size, rawget(_G, 'ImGuiChildFlags_Borders') or 1)
        scoped(nil, function() g.EndChild() end, function()
            if shown then
                fn()
            end
        end)
    end
    U.child = child

    local function colored(color, text)
        text = pc(text)
        local g = imgui()
        if g.TextColored then
            g.TextColored(color, text)
        else
            g.Text(text)
        end
    end
    U.colored = colored

    local function heading(text)
        local g = imgui()
        local air = not (env.density and env.density() == 'compact')   -- section headers get air above and below (Normal, Roomy)
        if air and g.Dummy then g.Dummy({ 1, s(4) }) end
        colored(theme().gold, text)
        if air and g.Dummy then g.Dummy({ 1, s(2) }) end
    end
    U.heading = heading

    local function note(text)
        colored(theme().secondary, text)
    end
    U.note = note

    local function button(label, w)
        return imgui().Button(pc(label), { w or 0, 0 })
    end
    U.button = button

    local function same(spacing)
        imgui().SameLine(0, spacing or s(6))
    end
    U.same = same

    local function width(w)
        local g = imgui()
        if g.SetNextItemWidth then
            g.SetNextItemWidth(w)
        end
    end
    U.width = width

    local function available()
        local g = imgui()
        if env.available then
            local w = env.available()
            if type(w) == 'number' and w > 0 then
                return w
            end
        end
        if g.GetContentRegionAvail then
            local a = g.GetContentRegionAvail()
            if type(a) == 'table' then
                return tonumber(a[1] or a.x) or s(600)
            elseif type(a) == 'number' then
                return a
            end
        end
        return s(600)
    end
    U.available = available

    local function tooltip(text)
        local g = imgui()
        if g.IsItemHovered and g.SetTooltip and g.IsItemHovered() then
            g.SetTooltip(env.tip and env.tip(text) or pc(text))   -- env.tip: a host whose SetTooltip formats its text doubles the percent signs here
            if text and text ~= '' and env.hover then env.hover(tostring(text)) end   -- the help bar says it too (FFXII's '?' line)
        end
    end
    U.tooltip = tooltip

    -- the height left in the current window or panel
    local function available_h()
        local g = imgui()
        if g.GetContentRegionAvail then
            local a, b = g.GetContentRegionAvail()
            if type(a) == 'table' then
                return tonumber(a[2] or a.y) or s(400)
            elseif type(b) == 'number' then
                return b
            end
        end
        return s(400)
    end
    U.available_h = available_h

    -- coloured text that wraps at the panel's edge (status lines, warnings: never cut off)
    local function wrapped(color, text)
        local g = imgui()
        if not g.TextWrapped then
            colored(color, text)
            return
        end
        with_colors({ { 'ImGuiCol_Text', color } }, function() g.TextWrapped(pc(text)) end)
    end
    U.wrapped = wrapped

    -- continue the line when `w` pixels still fit, else start a new one (narrow windows, large scales; FFXIPort's pattern)
    local function same_if_fits(w, indent)
        local g = imgui()
        g.SameLine(0, s(6))
        if g.NewLine and available() < w then
            g.NewLine()
            if indent and g.SetCursorPosX then
                g.SetCursorPosX(indent)
            end
        end
    end
    U.same_if_fits = same_if_fits

    -- a label for a control on the same line, vertically centred on it
    local function label_text(text)
        local g = imgui()
        if g.AlignTextToFramePadding then
            g.AlignTextToFramePadding()
        end
        g.Text(pc(text))
    end
    U.label_text = label_text

    -- a drop-down of ids shown by their readable names: returns the chosen id (tipOf: an optional tooltip per entry)
    local function combo(id, current, values, labelOf, tipOf)
        local g = imgui()
        local function label(v)
            if v == nil then
                return '(none)'
            end
            return labelOf and labelOf(v) or tostring(v)
        end
        if not g.BeginCombo then
            -- older ImGui bindings: a button that steps through the choices
            if g.Button(label(current) .. id, { 0, 0 }) and #values > 0 then
                local at = 0
                for i, v in ipairs(values) do
                    if v == current then
                        at = i
                    end
                end
                current = values[at % #values + 1]
            end
            return current
        end
        if g.BeginCombo(id, label(current)) then
            for i, v in ipairs(values) do
                if g.Selectable(label(v) .. '##' .. tostring(i), v == current) then
                    current = v
                end
                local tip = tipOf and tipOf(v)
                if tip then
                    tooltip(tip)
                end
            end
            g.EndCombo()
        end
        return current
    end
    U.combo = combo

    -- one scratch vector for every colour (the binding reads it at once; a new table per call was a large part of the per-frame garbage)
    local u32v = { 0, 0, 0, 1 }
    local function u32(c, a)
        u32v[1], u32v[2], u32v[3], u32v[4] = c[1], c[2], c[3], a or c[4] or 1
        return imgui().ColorConvertFloat4ToU32(u32v)
    end
    U.u32 = u32

    -- a rounded FFXII pill (dark body, lighter periwinkle top fading down, dark lower edge, outline; the cursor colour when chosen) drawn with
    -- ImGui's draw list at the cursor; the Selectable that follows only handles the click. Returns false if the draw list fails.
    local pillColors, pillA, pillB = {}, { 0, 0 }, { 0, 0 }
    local function pill(w, h, tint, chosen)
        local g = imgui()
        if S.pillFailed or not (g.GetWindowDrawList and g.GetCursorScreenPos and g.ColorConvertFloat4ToU32) then
            return false
        end
        local ok = pcall(function()
            local draw = g.GetWindowDrawList()
            local pos = screen_pos()
            local x, y = pos[1] or pos.x, pos[2] or pos.y
            local r = h / 2
            -- The colours are made once per tint and kept (numbers), the vectors are reused: nothing new is allocated per frame.
            local pcache = pillColors[tint]
            if pcache == nil then pcache = {} pillColors[tint] = pcache end
            local cc = pcache[chosen and 1 or 0]
            if cc == nil then
                local base = chosen and times(tint, 1.15) or tint
                local top = times({ base[1] * 0.70 + 0.62 * 0.30, base[2] * 0.70 + 0.66 * 0.30, base[3] * 0.70 + 0.95 * 0.30, base[4] }, 1.08)
                cc = { body = u32(times(base, 0.62)), white = u32({ 0.86, 0.90, 1.0, 0.75 }), top = u32(top), fadeTop = u32(top, 0.55), fadeBot = u32(base, 0), edge = u32({ 0.02, 0.03, 0.06, 0.85 }) }
                pcache[chosen and 1 or 0] = cc
            end
            draw:AddRectFilled({ x, y }, { x + w, y + h }, cc.body, r)
            draw:AddRectFilled({ x + 1, y + 1 }, { x + w - 1, y + h * 0.58 }, cc.top, r)
            if draw.AddRectFilledMultiColor then
                local inset = r * 0.8
                pillA[1], pillA[2], pillB[1], pillB[2] = x + inset, y + 1, x + w - inset, y + h * 0.58
                pcall(draw.AddRectFilledMultiColor, draw, pillA, pillB, cc.fadeTop, cc.fadeTop, cc.fadeBot, cc.fadeBot)
            end
            pillA[1], pillA[2], pillB[1], pillB[2] = x + r, y + h - 1, x + w - r, y + h - 1
            pcall(draw.AddLine, draw, pillA, pillB, cc.edge, 1.5)
            draw:AddRect({ x, y }, { x + w, y + h }, chosen and u32(theme().cursor) or cc.white, r, 0, chosen and 2 or 1)
        end)
        if not ok then
            S.pillFailed = true
        end
        return ok
    end
    U.pill = pill

    -- the colour lists a bar pushes, made once per (base colour, tint, chosen, clear) and kept: no tables per bar per frame
    local barCache = setmetatable({}, { __mode = 'k' })
    local clearList = { { 'ImGuiCol_Header', { 0, 0, 0, 0 } }, { 'ImGuiCol_HeaderHovered', { 1, 1, 1, 0.10 } },
                        { 'ImGuiCol_HeaderActive', { 1, 1, 1, 0.18 } } }
    local function barLists(base, tint, chosen, clear, rowSel)
        if clear then return clearList end
        local per = barCache[base]
        if per == nil then per = {} barCache[base] = per end
        local key = (tint and 2 or 0) + (chosen and 1 or 0)
        local list = per[key]
        if list == nil or per.rowSel ~= rowSel then
            if per.rowSel ~= rowSel then per = {} barCache[base] = per per.rowSel = rowSel end
            local lit = tint and times(tint, 1.35) or rowSel
            list = { { 'ImGuiCol_Header', chosen and lit or base },
                     { 'ImGuiCol_HeaderHovered', times(chosen and lit or base, chosen and 1.15 or (tint and 1.25 or 2.4)) },
                     { 'ImGuiCol_HeaderActive', times(lit, 1.2) } }
            per[key] = list
        end
        return list
    end
    local barClicked, barLabel, barW, barH = false, nil, nil, nil
    local function barSelect()
        local g = imgui()
        local ok, hit = pcall(g.Selectable, barLabel, true, 0, { barW or 0, barH })
        if not ok then
            hit = g.Selectable(barLabel, true)
        end
        barClicked = hit and true or false
    end

    -- a bar the way FFXII draws a list entry: every entry has its dark inset bar, the chosen one is lit; `clear` = no fill, white hover
    local function bar(label, chosen, h, w, tint, clear)
        local t = theme()
        local base = tint or t.header
        local list = barLists(base, tint, chosen, clear, t.rowSel)
        barClicked = false
        barLabel, barW, barH = label, w, h
        with_colors(list, barSelect)
        return barClicked
    end
    U.bar = bar

    -- the outline of otext: the offsets are constants, the positions are one scratch vector (read by the binding at once), the closure is made once
    local OUTLINE = { { -1, 0 }, { 1, 0 }, { 0, -1 }, { 0, 1 }, { 1, 1 } }
    local DARK = { 0, 0, 0, 0.95 }
    local otPos, otX, otY, otText, otColor = { 0, 0 }, 0, 0, '', nil
    local function otextDraw()
        local draw = imgui().GetWindowDrawList()
        local dark = u32(DARK)
        local col = u32(otColor)
        for i = 1, #OUTLINE do
            local o = OUTLINE[i]
            otPos[1], otPos[2] = otX + o[1], otY + o[2]
            draw:AddText(otPos, dark, otText)
        end
        otPos[1], otPos[2] = otX, otY
        draw:AddText(otPos, col, otText)
    end

    -- text with the dark outline FFXII draws around everything (screen position; false if the draw list lacks AddText)
    local function otext(x, y, text, color, size)
        local g = imgui()
        if S.textFailed or not (g.GetWindowDrawList and g.ColorConvertFloat4ToU32) then
            return false
        end
        otX, otY, otText, otColor = x, y, text, color
        local ok = pcall(otextDraw)
        if not ok then
            S.textFailed = true
        end
        return ok
    end
    U.otext = otext

    local function text_w(text)
        local g = imgui()
        local ok, w = pcall(g.CalcTextSize, text)
        if ok then
            if type(w) == 'table' then
                return w[1] or w.x or #text * 8
            end
            return tonumber(w) or #text * 8
        end
        return #text * 8
    end
    U.text_w = text_w

    -- the text cut (with ..) to fit `px` pixels
    local function fit_px(text, px)
        if text_w(text) <= px then
            return text
        end
        local n = #text
        while n > 1 and text_w(text:sub(1, n) .. '..') > px do
            n = n - 1
        end
        return text:sub(1, n) .. '..'
    end
    U.fit_px = fit_px

    -- the white pointing hand FFXII uses as a cursor, drawn at a screen position
    local function hand(x, y, sz)
        local g = imgui()
        pcall(function()
            local draw = g.GetWindowDrawList()
            local dark, white = u32({ 0.05, 0.05, 0.07, 1 }), u32({ 1, 1, 1, 1 })
            local parts = {
                { 0.12, 0.34, 0.60, 0.80 }, -- palm
                { 0.50, 0.38, 1.00, 0.55 }, -- pointing finger
                { 0.50, 0.55, 0.78, 0.72 }, -- curled fingers
                { 0.22, 0.14, 0.46, 0.38 }, -- thumb
            }
            for _, q in ipairs(parts) do
                draw:AddRectFilled({ x + sz * q[1] - 1.5, y + sz * q[2] - 1.5 }, { x + sz * q[3] + 1.5, y + sz * q[4] + 1.5 }, dark, 3)
            end
            for _, q in ipairs(parts) do
                draw:AddRectFilled({ x + sz * q[1], y + sz * q[2] }, { x + sz * q[3], y + sz * q[4] }, white, 3)
            end
        end)
    end
    U.hand = hand

    -- a plain option the way FFXII lists them: no box, outlined white text, the hand on the chosen/hovered one
    local function option_row(label, selected, w, rowH, id, tone)
        local g = imgui()
        local pos = screen_pos()
        local sx, sy = pos[1] or pos.x, pos[2] or pos.y
        local clicked = bar('##opt-' .. id, false, rowH, w, nil, true)
        local hovered = g.IsItemHovered and g.IsItemHovered()
        local lh = g.GetTextLineHeight and g.GetTextLineHeight() or s(16)
        local hs = rowH * 0.9
        if selected or hovered then
            hand(sx + 2, sy + (rowH - hs) / 2, hs)
        end
        local t = theme()
        local color = tone or (selected and t.gold or t.text)   -- `tone`: a colour of the caller's (a muted entry)
        local text = fit_px(label, w - hs - s(14))
        if not otext(sx + hs + s(8), sy + (rowH - lh) / 2, text, color) then
            g.SetCursorScreenPos({ sx + hs + s(8), sy + (rowH - lh) / 2 })
            colored(color, text)
        end
        return clicked
    end
    U.option_row = option_row

    return U
end

return M
