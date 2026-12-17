--[[
xk_ui_header.lua (xikit): the header strip of the product's main window, the tall bar of your own character: a gold accent at the left, an
optional badge, the job picture, a small tag, the name line in a larger size and a status chip right after the name. Moved from the main window's own
code; the words and the actions of the chip and the bar stay with the caller.

  r = H.draw(U, theme, { id = 'gr-player-entry', tag = '(PC) PLAYER', job = 'WHM', line = 'the player   WHM 37 / SCH 18', chosen = false,
        chip_text = 'MY AUTO OFF', chip_short = 'OFF' | nil, chip_color = {r,g,b,a}, chip_tip = text | nil, bar_tip = text | nil,
        badge = { size = fn(px) -> px, draw = fn(x, y, size) } | nil, draw_icon = fn(job, size) })
  r.bar   true when the bar was pressed OUTSIDE the chip      r.chip   true when the chip was pressed      r.rect = { x, y, w, h } of the chip
The chip has no item of its own (an item over the full width bar never gets the click in ImGui): the bar's click is checked against the chip's
rectangle. Nothing is acted on here.
]]

local M = { VERSION = 1 }

function M.draw(U, t, o)
    local gg = U.imgui()
    local rowH, icon = U.s(64), U.s(44)
    local res = { bar = false, chip = false }
    gg.PushID(o.id)
    local ok, err = pcall(function()
        local x0, y0 = gg.GetCursorPosX(), gg.GetCursorPosY()
        local p = { gg.GetCursorScreenPos() }
        local sx, sy = p[1], p[2]
        if type(sx) == 'table' then sx, sy = sx[1] or sx.x, sx[2] or sx.y end
        local w = U.s(400)
        pcall(function() local a = gg.GetContentRegionAvail() w = type(a) == 'table' and (a[1] or a.x) or a end)
        local chosen = o.chosen == true
        pcall(function()
            local draw = gg.GetWindowDrawList()
            local acc = t.gold or { 0.985, 0.86, 0.45, 1 }
            draw:AddRectFilled({ sx, sy }, { sx + w, sy + rowH }, U.u32({ 0.10, 0.12, 0.20, 0.96 }), U.s(10))
            draw:AddRectFilled({ sx, sy }, { sx + U.s(6), sy + rowH }, U.u32(acc), U.s(3))
            draw:AddRect({ sx, sy }, { sx + w, sy + rowH }, chosen and U.u32(acc) or U.u32({ acc[1], acc[2], acc[3], 0.45 }), U.s(10), 0, chosen and 3 or 1.25)
        end)
        local barClicked = U.bar('##player', false, rowH, w, nil, true) -- acted on below, once the chip's rectangle is known
        if o.bar_tip then U.tooltip(o.bar_tip) end
        local gs = 0
        if o.badge then
            gs = o.badge.size and o.badge.size(U.s(26)) or U.s(40)
            if o.badge.draw then pcall(o.badge.draw, sx + U.s(14), sy + (rowH - gs) / 2, gs) end
        end
        gg.SetCursorPos({ x0 + U.s(14) + gs + U.s(10), y0 + (rowH - icon) / 2 })
        o.draw_icon(o.job or '?', icon)
        local lh = gg.GetTextLineHeight and gg.GetTextLineHeight() or U.s(16)
        local tx = sx + U.s(14) + gs + U.s(10) + icon + U.s(12)
        U.otext(tx, sy + rowH / 2 - lh - U.s(1), o.tag, t.secondary)
        local line = o.line
        local fs = (gg.GetFontSize and gg.GetFontSize() or lh) * 1.25
        local okBig = pcall(function() gg.GetWindowDrawList():AddText(gg.GetFont(), fs, { tx, sy + rowH / 2 }, U.u32(chosen and t.gold or t.text), line) end)
        if not okBig then U.otext(tx, sy + rowH / 2 + U.s(1), line, chosen and t.gold or t.text) end
        -- the status chip: right after the name line, not at the far edge. When the full text does not fit there it shrinks to
        -- chip_short (the state without the click hint); when even that does not fit it sits at the right edge, never past it.
        local ctext, ccol = o.chip_text, o.chip_color
        local nameW = (U.text_w(line) or 0) * 1.25
        local edge = sx + w - U.s(14)
        local after = tx + nameW + U.s(16)
        local cw = U.text_w(ctext) + U.s(24)
        if after + cw > edge and o.chip_short then
            ctext = o.chip_short
            cw = U.text_w(ctext) + U.s(24)
        end
        local cx = after
        if cx + cw > edge then cx = math.max(tx, edge - cw) end
        local cy, ch = sy + (rowH - lh - U.s(10)) / 2, lh + U.s(10)
        pcall(function()
            local draw = gg.GetWindowDrawList()
            draw:AddRectFilled({ cx, cy }, { cx + cw, cy + ch }, U.u32({ ccol[1], ccol[2], ccol[3], 0.22 }), ch / 2)
            draw:AddRect({ cx, cy }, { cx + cw, cy + ch }, U.u32(ccol), ch / 2, 0, 1.25)
        end)
        U.otext(cx + U.s(12), cy + U.s(5), ctext, ccol)
        res.rect = { cx, cy, cw, ch }
        local mx, my
        if gg.GetMousePos then
            mx, my = gg.GetMousePos()
            if type(mx) == 'table' then mx, my = mx[1] or mx.x, mx[2] or mx.y end
        end
        local onChip = type(mx) == 'number' and type(my) == 'number' and mx >= cx and mx <= cx + cw and my >= cy and my <= cy + ch
        if onChip and o.chip_tip and gg.SetTooltip then pcall(gg.SetTooltip, (tostring(o.chip_tip):gsub('%%', '%%%%'))) end
        if barClicked and onChip then res.chip = true elseif barClicked then res.bar = true end
        gg.SetCursorPos({ x0, y0 + rowH + U.s(6) })
        gg.Separator()
    end)
    gg.PopID()
    if not ok then error(err, 0) end
    return res
end

return M
