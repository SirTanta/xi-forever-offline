--[[
xk_ui_banner.lua (xikit): the banner on top of the right pane of the product's main window: the job picture, an optional small badge beside the
title, the title in gold, a secondary line under it and a control at the right edge, then air. Moved from the main window's own code.

  B.draw(U, theme, { job = 'WHM', title = 'the healer', sub = 'WHM 37   |   Role: Healer', draw_icon = fn(job, size) | nil,
        icon = fn(x, y, size) | nil          (a picture of the caller's own instead of a job picture: the (ALL) mark)
        badge = { size = fn(px) -> px, light = fn(sx, sy, size) -> truthy when drawn } | nil,
        right = fn() | nil, right_w = px })
]]

local M = { VERSION = 1 }

function M.draw(U, t, o)
    local g = U.imgui()
    local s = U.s
    local x0, y0 = g.GetCursorPosX(), g.GetCursorPosY()
    local icon = s(28)
    if o.icon then
        local sp = U.screen_pos()
        pcall(o.icon, sp[1] or sp.x, sp[2] or sp.y, icon)
        g.Dummy({ icon, icon })
    else
        o.draw_icon(o.job, icon)
    end
    g.SetCursorPos({ x0 + icon + s(8), y0 + s(1) })
    -- a badge beside the name marks what the mate is running
    local bs = o.badge and o.badge.size(s(22)) or 0
    g.SetCursorPos({ x0 + icon + s(8), y0 })
    local gx = 0
    if o.badge then
        pcall(function()
            local sx, sy = g.GetCursorScreenPos()
            if type(sx) == 'table' then sx, sy = sx[1] or sx.x, sx[2] or sx.y end
            if sx and o.badge.light(sx, sy, bs) ~= nil then gx = bs + s(6) end
        end)
    end
    g.SetCursorPos({ x0 + icon + s(8) + gx, y0 + s(3) })
    U.colored(t.gold, o.title)
    g.SetCursorPos({ x0 + icon + s(8) + gx, y0 + s(3) + (g.GetTextLineHeight and g.GetTextLineHeight() or s(14)) })
    -- a control at the right of the banner (the mate's own Stop / Activate, the Call / Dismiss pair): the second line is cut short, with two dots, before it can
    -- run under that control (a narrow window, a large font)
    local rx = o.right and (x0 + math.max(icon + s(160), U.available() - (o.right_w or s(70)) - s(8))) or nil
    local sub = tostring(o.sub or '')
    if rx and g.CalcTextSize then
        local room = rx - (x0 + icon + s(8) + gx) - s(8)
        local function wide(str)
            local ok, a = pcall(g.CalcTextSize, str)
            if not ok then return 0 end
            return tonumber(type(a) == 'table' and (a[1] or a.x) or a) or 0
        end
        if wide(sub) > room then
            while #sub > 3 and wide(sub .. '..') > room do sub = sub:sub(1, -2) end
            sub = sub:gsub('%s+$', '') .. '..'
        end
    end
    U.colored(t.secondary, sub)
    if o.right then
        g.SetCursorPos({ rx, y0 + s(2) })
        pcall(o.right)
    end
    g.SetCursorPos({ x0, y0 + math.max(icon, bs + s(2)) })
    g.Dummy({ 1, s(14) })
end

return M
