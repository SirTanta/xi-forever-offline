--[[
xk_ui_panes.lua (xikit): the two panes of the product's main window (a left list and a right panel, side by side, bordered) and the status line
under them, moved from the main window's own code.

  Pn.left_width(U, total)              floor(max(240, min(30 percent of the width, width - 380))) scaled
  Pn.footer_h(U, text, debug_lines)    the height the status line needs under the panes (the text wrapped to the window, never cut)
  Pn.split(U, t, { id = 'gr', height = h, left_w = w, before = fn(x, y, w, h) | nil, left = fn, right = fn })     the two child regions
  Pn.status(U, t, { kind = 'progress' | 'warn' | 'ok' | 'bad', text = '...' })                                      the status line
Every BeginChild gets its EndChild (also when it returned false); the third argument of BeginChild is the number of child flags.
]]

local M = { VERSION = 1 }

function M.left_width(U, total)
    local s = U.s
    return math.floor(math.max(s(240), math.min(total * 0.30, total - s(380))))
end

function M.footer_h(U, text, debug_lines)
    local g = U.imgui()
    local s = U.s
    local lineH = (g.GetTextLineHeight and tonumber(g.GetTextLineHeight()) or s(16)) + s(6)
    local lines = 0
    if text and text ~= '' then
        lines = math.max(1, math.min(6, math.ceil(U.text_w(text) / math.max(s(120), (U.available() - s(16)) * 0.9))))   -- words wrap early: a tenth of slack
    end
    lines = lines + (debug_lines or 0)
    return lines * lineH + s(12)
end

function M.split(U, t, o)
    U.with_colors({ { 'ImGuiCol_Border', t.border } }, function()
        local lp = U.screen_pos()
        if o.before then o.before(lp[1], lp[2], o.left_w, o.height) end
        U.child('##' .. o.id .. '-left', { o.left_w, o.height }, o.left)
        U.same()
        U.child('##' .. o.id .. '-right', { 0, o.height }, o.right)
    end)
end

function M.status(U, t, o)
    if not o or not o.text or o.text == '' then
        return
    end
    local color = o.kind == 'progress' and t.secondary or (o.kind == 'warn' and t.gold or (o.kind == 'ok' and t.ok or t.bad))
    U.wrapped(color, o.text)
end

return M
