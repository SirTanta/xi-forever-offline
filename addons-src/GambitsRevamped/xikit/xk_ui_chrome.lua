--[[
xk_ui_chrome.lua (xikit): the look of a whole window, the same for every product that uses the kit: the colours and the style numbers pushed
around the window (theme, spacing, rounding, borders, opacity, scale), the window frame (first size, minimum size, no maximum) and the
size the player left, remembered after the window has been still for a second.

  token = C.push(g, theme, { opacity = 0.85, density = 'roomy', scale = 1 })    pushes colours, style vars and the scaled font
  C.pop(g, token)                                                               pops exactly what push managed to push (also after a failed push)
  C.after_begin(g, token, scale)                                                font scale for a host that cannot push a sized font
  C.frame(g, cfg, scale, state)                                                 SetNextWindowSizeConstraints and the first size; call before Begin
  C.observe_size(state, w, h, now, saved_w, saved_h)                            -> w, h once the size has been still for a second and differs from the saved one

Every Push has its Pop: push returns how many of each it really pushed and pop pops that many, whatever failed in between.
PURE apart from the `g` calls (the recording fake of the tests answers them).
]]

local M = { VERSION = 1 }

-- the spacing setting: compact is tight, roomy (the default) gives larger frames and more room between items
M.DENSITY = {
    compact = { win = { 8, 8 }, frame = { 4, 3 }, item = { 6, 4 }, inner = { 4, 4 } },
    normal = { win = { 10, 10 }, frame = { 6, 4 }, item = { 8, 6 }, inner = { 6, 4 } },
    roomy = { win = { 12, 12 }, frame = { 8, 5 }, item = { 10, 8 }, inner = { 6, 6 } },
}
M.FRAME = { first_w = 1100, first_h = 700, min_w = 720, min_h = 600, still = 1.0 }

local function times(c, f)
    return { math.min(c[1] * f, 1.0), math.min(c[2] * f, 1.0), math.min(c[3] * f, 1.0), c[4] }
end
M.times = times

local function sc(n, scale) return math.floor(n * (scale or 1) + 0.5) end
-- a style number is never scaled to nothing (the main window's own rule: a rounding of 0 stays 1 pixel)
local function sv(n, scale) return math.max(1, sc(n, scale)) end

-- the colour list: { { 'ImGuiCol_Name', {r, g, b, a} }, ... }. Window and panel backgrounds are scaled by the opacity.
function M.colors(c, opacity)
    local op = opacity or 0.85
    local function seethru(col) return { col[1], col[2], col[3], (col[4] or 1) * op } end
    return {
        { 'ImGuiCol_WindowBg', seethru(c.window) }, { 'ImGuiCol_ChildBg', seethru(c.panel) }, { 'ImGuiCol_PopupBg', c.window },
        { 'ImGuiCol_Text', c.text }, { 'ImGuiCol_TextDisabled', c.muted }, { 'ImGuiCol_Border', c.border },
        { 'ImGuiCol_Separator', c.border }, { 'ImGuiCol_FrameBg', c.header },
        { 'ImGuiCol_FrameBgHovered', times(c.header, 1.25) }, { 'ImGuiCol_FrameBgActive', times(c.header, 1.40) },
        { 'ImGuiCol_Button', c.button }, { 'ImGuiCol_ButtonHovered', times(c.button, 1.25) },
        { 'ImGuiCol_ButtonActive', times(c.button, 1.40) }, { 'ImGuiCol_Header', c.header },
        { 'ImGuiCol_HeaderHovered', times(c.header, 1.25) }, { 'ImGuiCol_HeaderActive', times(c.header, 1.40) },
        { 'ImGuiCol_CheckMark', c.gold }, { 'ImGuiCol_SliderGrab', c.gold }, { 'ImGuiCol_ScrollbarGrab', c.button },
        { 'ImGuiCol_TitleBg', c.title or c.header }, { 'ImGuiCol_TitleBgActive', c.titleActive or c.header },
        { 'ImGuiCol_TitleBgCollapsed', c.title or c.header },
    }
end

-- the style number list: { { 'ImGuiStyleVar_Name', number | {x, y} }, ... }
function M.vars(c, density, scale)
    local d = M.DENSITY[density or ''] or M.DENSITY.roomy
    local function pair(p) return { sv(p[1], scale), sv(p[2], scale) } end
    local list = {
        { 'ImGuiStyleVar_WindowPadding', pair(d.win) }, { 'ImGuiStyleVar_FramePadding', pair(d.frame) },
        { 'ImGuiStyleVar_ItemSpacing', pair(d.item) }, { 'ImGuiStyleVar_ItemInnerSpacing', pair(d.inner) },
    }
    if c.rounding then
        list[#list + 1] = { 'ImGuiStyleVar_WindowRounding', sv(c.rounding.window or 0, scale) }
        list[#list + 1] = { 'ImGuiStyleVar_ChildRounding', sv(c.rounding.child or 0, scale) }
        list[#list + 1] = { 'ImGuiStyleVar_FrameRounding', sv(c.rounding.frame or 0, scale) }
        list[#list + 1] = { 'ImGuiStyleVar_PopupRounding', sv(c.rounding.frame or 0, scale) }
    end
    if c.frameBorder then list[#list + 1] = { 'ImGuiStyleVar_FrameBorderSize', c.frameBorder } end
    if c.windowBorder then
        list[#list + 1] = { 'ImGuiStyleVar_WindowBorderSize', c.windowBorder }
        list[#list + 1] = { 'ImGuiStyleVar_ChildBorderSize', c.windowBorder }
    end
    return list
end

-- no text is drawn smaller than this many pixels at any scale (a 13 px host font at scale 70 would be 9 px: grey on dark and unreadable)
M.MIN_TEXT_PX = 11

-- the font size drawn for a base size and a window scale
function M.text_px(base, scale)
    return math.max((base or 13) * (scale or 1), M.MIN_TEXT_PX)
end

-- the zoom a window that cannot push a sized font applies: the scale, raised so the base font stays at the minimum size
function M.zoom(token, scale)
    scale = scale or 1
    local base = token and token.basePx or 13
    return math.max(scale, M.MIN_TEXT_PX / base)
end

-- pushes the whole window look; the token says what to pop. A failure part way leaves a token that matches what was pushed.
function M.push(g, theme, o)
    o = o or {}
    local token = { colors = 0, vars = 0, font = false, plain = false }
    pcall(function()
        for _, item in ipairs(M.colors(theme, o.opacity)) do
            local id = rawget(_G, item[1])
            if id ~= nil and item[2] ~= nil then
                g.PushStyleColor(id, item[2])
                token.colors = token.colors + 1
            end
        end
        if g.PushStyleVar then
            for _, item in ipairs(M.vars(theme, o.density, o.scale)) do
                local id = rawget(_G, item[1])
                if id ~= nil then
                    g.PushStyleVar(id, item[2])
                    token.vars = token.vars + 1
                end
            end
        end
    end)
    local scale = o.scale or 1
    token.basePx = (o.font and theme.ffxii) and (o.fontPx or 21) or 13
    if o.font and theme.ffxii and g.PushFont then
        -- the window's own font belongs to the FFXII look only (the other themes keep the host's font).
        -- Newer Ashita: PushFont(font, size); older builds only know PushFont(font) (the size is then baked and the window scale does the zoom).
        if o.fontMode ~= 'plain' and pcall(g.PushFont, o.font, M.text_px(o.fontPx or 21, scale)) then
            token.font, token.mode = true, 'sized'
        elseif pcall(g.PushFont, o.font) then
            token.font, token.plain, token.mode = true, true, 'plain'
        end
    elseif scale ~= 1 and g.PushFont and g.GetFont and g.GetFontSize then
        -- newer Ashita: PushFont(font, size); the window scale then needs no second zoom
        local ok = pcall(function()
            local size = g.GetFontSize()
            token.basePx = size
            g.PushFont(g.GetFont(), M.text_px(size, scale))
        end)
        token.font = ok
    end
    return token
end

function M.pop(g, token)
    if not token then return end
    if token.font then pcall(g.PopFont) end
    if token.vars > 0 and g.PopStyleVar then pcall(g.PopStyleVar, token.vars) end
    if token.colors > 0 then pcall(g.PopStyleColor, token.colors) end
end

-- a host that could not push a sized font zooms the window instead (call right after Begin)
function M.after_begin(g, token, scale)
    local zoom = M.zoom(token, scale)
    if token and not token.font and zoom ~= 1 and g.SetWindowFontScale then pcall(g.SetWindowFontScale, zoom) end
end

-- before Begin: the minimum size (grows with the scale, no maximum) and the first size (the remembered one when there is one)
function M.frame(g, cfg, scale, state)
    scale = scale or 1
    local F = M.FRAME
    if g.SetNextWindowSizeConstraints then
        local big = rawget(_G, 'FLT_MAX') or 3.0e38
        g.SetNextWindowSizeConstraints({ sc(F.min_w, scale), sc(F.min_h, scale) }, { big, big })
    end
    if g.SetNextWindowSize then
        -- a remembered size below the minimum (a smaller scale, an old file) is raised to it
        local w = (tonumber(cfg.win_w) or 0) > 0 and math.max(cfg.win_w, sc(F.min_w, scale)) or sc(F.first_w, scale)
        local h = (tonumber(cfg.win_h) or 0) > 0 and math.max(cfg.win_h, sc(F.min_h, scale)) or sc(F.first_h, scale)
        -- the first frame of a session sets the remembered size for sure; after that the player's resizing rules
        local first = state and not state.applied
        if state then state.applied = true end
        g.SetNextWindowSize({ w, h }, first and (rawget(_G, 'ImGuiCond_Always') or 1) or (rawget(_G, 'ImGuiCond_FirstUseEver') or 4))
    end
end

-- the size the player left: returns w, h once it has not changed for `still` seconds and differs from the saved one
function M.observe_size(state, w, h, now, saved_w, saved_h)
    w, h = math.floor(tonumber(w) or 0), math.floor(tonumber(h) or 0)
    if w <= 0 or h <= 0 then return nil end
    if math.abs(w - (saved_w or 0)) <= 1 and math.abs(h - (saved_h or 0)) <= 1 then state.pending = nil return nil end
    if state.pending == nil or state.pending.w ~= w or state.pending.h ~= h then
        state.pending = { w = w, h = h, at = now }
    elseif now - state.pending.at >= M.FRAME.still then
        state.pending = nil
        return w, h
    end
    return nil
end

return M
