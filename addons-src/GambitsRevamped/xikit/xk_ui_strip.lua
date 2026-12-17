--[[
xk_ui_strip.lua (xikit): the description strip at the foot of a window: a black bar with a gold "?" and the help of whatever the mouse is on.

  S.height(g, scale)                       the height the strip takes
  S.draw(g, theme, text, scale)            draws it at the cursor, the full width of the window; returns its rectangle { x, y, w, h }
  S.desc(U, theme, { text, title, who, density })   the main window's own help strip (see below): the one the product windows share
  S.fit(g, text, px)                       the text cut to fit px pixels (three dots at the end when cut)
]]

local M = { VERSION = 1 }

local function sc(n, scale) return math.floor(n * (scale or 1) + 0.5) end

local function pair(a, b)
    if type(a) == 'table' then return a[1] or a.x, a[2] or a.y end
    return a, b
end

function M.fit(g, text, px)
    text = tostring(text or '')
    if not g.CalcTextSize or px <= 0 then return text end
    local w = pair(g.CalcTextSize(text))
    if (tonumber(w) or 0) <= px then return text end
    local s = text
    while #s > 1 do
        s = s:sub(1, -2)
        local sw = pair(g.CalcTextSize(s .. '...'))
        if (tonumber(sw) or 0) <= px then return s .. '...' end
    end
    return s
end

function M.height(g, scale)
    local lh = g.GetTextLineHeight and tonumber(g.GetTextLineHeight()) or sc(16, scale)
    return lh * 2 + sc(14, scale)
end

function M.draw(g, theme, text, scale)
    local lh = g.GetTextLineHeight and tonumber(g.GetTextLineHeight()) or sc(16, scale)
    local availw = 0
    if g.GetContentRegionAvail then availw = tonumber((pair(g.GetContentRegionAvail()))) or 0 end
    local w = math.max(sc(200, scale), availw)
    local h = lh * 2 + sc(14, scale)
    local sx, sy = 0, 0
    if g.GetCursorScreenPos then sx, sy = pair(g.GetCursorScreenPos()) sx, sy = tonumber(sx) or 0, tonumber(sy) or 0 end
    local tx = sx + sc(8, scale) + lh * 1.1 + sc(14, scale)
    local drew = pcall(function()
        local d = g.GetWindowDrawList()
        local function col(c, a) return g.ColorConvertFloat4ToU32({ c[1], c[2], c[3], a or c[4] or 1 }) end
        d:AddRectFilled({ sx, sy }, { sx + w, sy + h }, col({ 0, 0, 0 }, 0.88), 0)
        d:AddLine({ sx, sy }, { sx + w, sy }, col({ 0.80, 0.83, 0.90 }, 0.55), 1)
        local b = lh * 1.1
        d:AddRectFilled({ sx + sc(8, scale), sy + sc(6, scale) }, { sx + sc(8, scale) + b, sy + sc(6, scale) + b }, col(theme.gold), 4)
        d:AddText({ sx + sc(8, scale) + b * 0.30, sy + sc(6, scale) + (b - lh) / 2 }, col({ 0.15, 0.10, 0.02 }), '?')
        d:AddText({ tx, sy + sc(6, scale) + (b - lh) / 2 }, col(theme.text), M.fit(g, text, w - (tx - sx) - sc(10, scale)))
    end)
    if g.Dummy then g.Dummy({ 1, h }) end
    if not drew and g.TextColored then g.TextColored(theme.muted, tostring(text or '')) end
    return { x = sx, y = sy, w = w, h = h }
end

-- the help strip of the product's main window, moved here from its own code: a black 88 percent bar two lines high with a gold square "?" at the
-- left, the help text on the first line, the title under it (outlined, secondary colour) and, at the right of the title line, who it is about.
-- o = { text = the sentence, title = 'Squads', who = 'the healer  WHM 37' | nil, density = 'compact' | 'normal' | 'roomy' }
local DENS_PAD = { compact = 8, normal = 9, roomy = 10 }
function M.desc(U, t, o)
    local g = U.imgui()
    local s = U.s
    local lh = g.GetTextLineHeight and g.GetTextLineHeight() or s(16)
    local w = math.max(s(200), U.available())
    local h = lh * 2 + s(14)
    local pos = U.screen_pos()
    local sx, sy = pos[1] or pos.x, pos[2] or pos.y
    pcall(function()
        local draw = g.GetWindowDrawList()
        draw:AddRectFilled({ sx, sy }, { sx + w, sy + h }, U.u32({ 0, 0, 0, 0.88 }), 0)
        draw:AddLine({ sx, sy + h }, { sx + w, sy + h }, U.u32({ 0.80, 0.83, 0.90, 0.55 }), 1)
        local b = lh * 1.1
        draw:AddRectFilled({ sx + s(8), sy + s(6) }, { sx + s(8) + b, sy + s(6) + b }, U.u32(t.gold), 4)
        draw:AddText({ sx + s(8) + b * 0.30, sy + s(6) + (b - lh) / 2 }, U.u32({ 0.15, 0.10, 0.02, 1 }), '?')
    end)
    -- both text lines start the same distance right of the ? badge, the title aligned with the first line, not under the icon
    local tx = sx + s(8) + lh * 1.1 + s(8 + (DENS_PAD[o.density or 'roomy'] or 10))
    local text = tostring(o.text or '')
    if not U.otext(tx, sy + s(6) + (lh * 1.1 - lh) / 2, U.fit_px(text, w - (tx - sx) - s(10)), t.text) then
        g.SetCursorScreenPos({ tx, sy + s(6) })
        U.colored(t.text, U.fit_px(text, w - (tx - sx) - s(10)))
    end
    local titleY = sy + s(8) + lh * 1.1
    U.otext(tx, titleY, tostring(o.title or ''), t.secondary)
    if o.who then
        -- who it is about sits at the right end of the title line; in a narrow window it is cut (with the ellipsis) so it never runs into the title
        local who = tostring(o.who)
        local room = w - (tx - sx) - U.text_w(tostring(o.title or '')) - s(28)
        if U.text_w(who) > room then who = U.fit_px(who, math.max(s(60), room)) end
        U.otext(sx + w - U.text_w(who) - s(12), titleY, who, t.secondary)
    end
    g.Dummy({ w, h + s(4) })
    return { x = sx, y = sy, w = w, h = h }
end

return M
