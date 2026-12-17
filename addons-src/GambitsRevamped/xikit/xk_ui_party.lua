--[[
xk_ui_party.lua (xikit): the portrait strip across the top of the product's main window: a line above it (the caller's), a triangle each side
that steps through the entries, one portrait box per mate (rounded box, gold border when chosen, a diamond under it, the job picture centred, the
name under the box, then one or two more text lines), and last the (ALL) entry: the box with the gold roman numerals XI. Moved from the main
window's own code; the words, the badges and what a press does stay with the caller.

  P.draw(U, theme, {
      id = 'gr-strip', badge_prefix = 'gr-badge-',
      mates = { { slot, name, job, out }, ... }, chosen_slot = n, all_chosen = bool,
      no_all = bool (leave the (ALL) entry out), all_name = 'General', all_tag = '(ALL)', all_tip = text, mate_tip = fn(m) -> text,
      lines = 2 | 3,                                  how many text lines sit under a box (the name, then these)
      tag = fn(m) -> text, gold(bool)                 the second line
      line3 = fn(m) -> text, colour key               the third line (when lines = 3)
      badge = fn(sx, sy, m) | nil     hate = fn(sx, sy, box, m) | nil      small pictures laid over the box
      top_bar = fn() | nil            the line of the caller above the strip
      always = bool                   draw the line and the (ALL) entry even when there is no mate
      on_pick = fn(slot)              on_all = fn()                          what a press does
      step = fn(delta) | nil          where a triangle goes (default: the next and the previous mate)
      draw_icon = fn(job, size) })
]]

local M = { VERSION = 1 }

-- the geometry of one strip, in unscaled pixels (the caller scales with U.s)
M.BOX, M.GAP, M.ICON, M.ARROW = 48, 34, 34, 18

-- the height of the strip under the top bar: a box, the diamond, `lines` text lines and a little air
function M.height(U, lines)
    local g = U.imgui()
    local lh = g.GetTextLineHeight and g.GetTextLineHeight() or U.s(16)
    return U.s(M.BOX) + U.s(14) + lh * (lines or 2) + U.s(6) + U.s(2)
end

function M.draw(U, t, o)
    local g = U.imgui()
    local mates = o.mates
    if #mates == 0 and not o.always then
        return
    end
    if o.top_bar then pcall(o.top_bar) end

    local lh = g.GetTextLineHeight and g.GetTextLineHeight() or U.s(16)
    local box, gap, icon, arrow = U.s(M.BOX), U.s(M.GAP), U.s(M.ICON), U.s(M.ARROW)
    local lines = o.lines or 2
    local x0, y0 = g.GetCursorPosX(), g.GetCursorPosY()
    local index = 1
    for i, m in ipairs(mates) do
        if m.slot == o.chosen_slot then
            index = i
        end
    end

    local function step(delta)
        if o.step then return o.step(delta) end
        local n = ((index - 1 + delta) % #mates) + 1
        o.on_pick(mates[n].slot)
    end

    local function triangle(x, y, dir)
        pcall(function()
            local draw = g.GetWindowDrawList()
            local cx, cy, r = x + arrow / 2, y + box / 2, U.s(7)
            local col = U.u32(t.gold)
            if dir < 0 then
                draw:AddTriangleFilled({ cx + r * 0.6, cy - r }, { cx + r * 0.6, cy + r }, { cx - r * 0.8, cy }, col)
            else
                draw:AddTriangleFilled({ cx - r * 0.6, cy - r }, { cx - r * 0.6, cy + r }, { cx + r * 0.8, cy }, col)
            end
        end)
    end

    g.PushID(o.id)
    U.scoped(nil, function() g.PopID() end, function()
        local sp0 = U.screen_pos()
        g.SetCursorPos({ x0, y0 })
        if U.bar('##prev', false, box, arrow, nil, true) then step(-1) end
        triangle((sp0[1] or sp0.x), (sp0[2] or sp0.y), -1)
        for i, m in ipairs(mates) do
            local bx = x0 + arrow + U.s(6) + (i - 1) * (box + gap)
            g.SetCursorPos({ bx, y0 })
            local sp = U.screen_pos()
            local sx, sy = sp[1] or sp.x, sp[2] or sp.y
            local chosen = m.slot == o.chosen_slot and not o.all_chosen
            pcall(function()
                local draw = g.GetWindowDrawList()
                draw:AddRectFilled({ sx, sy }, { sx + box, sy + box }, U.u32(chosen and { 0.20, 0.26, 0.40, 1 } or { 0.07, 0.09, 0.13, 0.95 }), 8)
                draw:AddRect({ sx, sy }, { sx + box, sy + box }, chosen and U.u32(t.gold) or U.u32({ 0.62, 0.66, 0.76, 0.80 }), 8, 0, chosen and 3 or 1)
                -- the little diamond under every badge, lit for the chosen one
                local cx, cy, r = sx + box / 2, sy + box + U.s(7), U.s(4)
                draw:AddTriangleFilled({ cx - r, cy }, { cx + r, cy }, { cx, cy - r }, U.u32(chosen and t.gold or { 0.45, 0.48, 0.56, 1 }))
                draw:AddTriangleFilled({ cx - r, cy }, { cx + r, cy }, { cx, cy + r }, U.u32(chosen and t.gold or { 0.45, 0.48, 0.56, 1 }))
            end)

            if o.hate then o.hate(sx, sy, box, m) end
            if o.badge then o.badge(sx, sy, m) end
            g.PushID(o.badge_prefix .. tostring(m.slot))
            U.scoped(nil, function() g.PopID() end, function()
                if U.bar('##badge', false, box, box, nil, true) then
                    o.on_pick(m.slot)
                end
                U.tooltip(o.mate_tip(m))
            end)

            g.SetCursorPos({ bx + (box - icon) / 2, y0 + (box - icon) / 2 })
            o.draw_icon(m.job, icon)
            local name = U.fit_px(m.name, box + gap - 2)
            local nw = U.text_w(name)
            U.otext(sx + (box - nw) / 2, sy + box + U.s(14), name, m.out and (chosen and t.gold or t.text) or t.muted)
            local tag, lit = o.tag(m)
            local tw = U.text_w(tag)
            U.otext(sx + (box - tw) / 2, sy + box + U.s(14) + lh, tag, (chosen or lit) and t.gold or t.secondary)
            if lines >= 3 and o.line3 then
                local text, key = o.line3(m)
                if text and text ~= '' then
                    text = U.fit_px(text, box + gap - 2)
                    U.otext(sx + (box - U.text_w(text)) / 2, sy + box + U.s(14) + lh * 2, text, t[key or 'secondary'] or t.secondary)
                end
            end
        end

        -- the (ALL) entry: the FFXI mark, last in the strip
        if not o.no_all then
            local bx = x0 + arrow + U.s(6) + #mates * (box + gap)
            g.SetCursorPos({ bx, y0 })
            local sp = U.screen_pos()
            local sx, sy = sp[1] or sp.x, sp[2] or sp.y
            local chosen = o.all_chosen == true
            local gold = U.u32(t.gold)
            pcall(function()
                local draw = g.GetWindowDrawList()
                draw:AddRectFilled({ sx, sy }, { sx + box, sy + box }, U.u32(chosen and { 0.20, 0.26, 0.40, 1 } or { 0.07, 0.09, 0.13, 0.95 }), 8)
                draw:AddRect({ sx, sy }, { sx + box, sy + box }, chosen and gold or U.u32({ 0.62, 0.66, 0.76, 0.80 }), 8, 0, chosen and 3 or 1)
                local cx, cy, r = sx + box / 2, sy + box + U.s(7), U.s(4)
                local dc = U.u32(chosen and t.gold or { 0.45, 0.48, 0.56, 1 })
                draw:AddTriangleFilled({ cx - r, cy }, { cx + r, cy }, { cx, cy - r }, dc)
                draw:AddTriangleFilled({ cx - r, cy }, { cx + r, cy }, { cx, cy + r }, dc)
                local tw = U.text_w('XI')
                draw:AddText({ sx + (box - tw) / 2, sy + (box - lh) / 2 }, gold, 'XI')
            end)
            g.PushID(o.badge_prefix .. 'general')
            U.scoped(nil, function() g.PopID() end, function()
                if U.bar('##badge', false, box, box, nil, true) then
                    o.on_all()
                end
                U.tooltip(o.all_tip)
            end)
            local name = o.all_name
            U.otext(sx + (box - U.text_w(name)) / 2, sy + box + U.s(14), name, chosen and t.gold or t.text)
            local tag = o.all_tag or '(ALL)'
            U.otext(sx + (box - U.text_w(tag)) / 2, sy + box + U.s(14) + lh, tag, chosen and t.gold or t.secondary)
        end

        local endX = x0 + arrow + U.s(6) + (#mates + (o.no_all and 0 or 1)) * (box + gap)
        g.SetCursorPos({ endX, y0 })
        local sp = U.screen_pos()
        if U.bar('##next', false, box, arrow, nil, true) then step(1) end
        triangle((sp[1] or sp.x), (sp[2] or sp.y), 1)
        g.SetCursorPos({ x0, y0 + box + U.s(14) + lh * lines + U.s(6) })
        g.Dummy({ 1, U.s(2) })
    end)
end

return M
