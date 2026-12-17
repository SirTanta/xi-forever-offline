--[[
xk_slide.lua (xikit): the slide-in panels of the list editor ('Choose a target and condition' from the left, 'Choose an action' from the right),
pulled out of the old list file so the list editor, the Gear Editor and Squads move, close and look the same way.

PURE half (no ImGui; the tests read it):
  S.ease(t) / S.clamp(v, lo, hi)          the ease-out cubic and the clamp of the list editor
  S.geom(side, rl, rb, e, minLeft, minRight, minBottom) -> x, y, w, h      where a panel sits at progress e (0 = outside, 1 = in place)
                                          side 'left' | 'cond', 'right' | 'act', and 'bottom' | 'move' (the Move first list, from the BOTTOM edge)
  S.PANEL_DUR, S.LINE_STAGGER, S.LINE_FIRST, S.LINE_DUR, S.line_progress(k, since)
  S.title(text, tag)                      '#18  Choose an action' when a tag is given
  S.inside(rect, mx, my)

STATE half: one instance per window.
  P = S.new({ time = fn -> seconds, reduce = fn -> bool })
  P.begin_frame({ win = { x, y, w, h }, focused = bool, ctx = '<mate/tab key>' })
        once per frame, first: the panels close (at once) when the window is dragged or resized, another window took the focus, or ctx changed
        (another tab or mate)
  P.open(side, title, id)   side = 'left' | 'right' | 'bottom'; opening a side again with another id swaps its content without a new slide
  P.close(side)             one side (animated) | P.close() both | P.close_now() both, no animation
  P.key(vk) -> bool         Esc closes the panels; true when it was used (the caller blocks the key)
  P.click(mx, my)           a left click at this point: outside every open panel (after a short grace) closes them. Returns true when it closed.
  P.state(side) -> { e, closing, id, title, at } | nil          what to draw this frame
  P.any() -> bool           a panel is open or still sliding out
  P.draw(side, home, body)  draws the panel (opaque, clipped to its home rect while it slides, title, x) and calls body(w, h) inside; the
                            body draws with the ImGui cursor already inside the panel.
  env.float = true          ("a box within a box") each panel is its own borderless top-level window instead of a child of the
                            window it opens from: never clipped by a scrolling child, drawn above it, opaque, kept fully on the screen
                            (moved up / sideways when it would run off an edge); it fades in instead of sliding. A click inside it keeps the
                            panels open (the host window loses the focus to it).
]]

local S = { VERSION = 1 }
-- the motion numbers and curves are xk_motion's (loaded as a neighbour: through the add-on's package path, else from this file's folder; the
-- plain copies below only keep this file working alone)
local function sibling(name)
    for _, path in ipairs({ 'xikit.' .. name, name }) do
        local ok, mod = pcall(require, path)
        if ok and type(mod) == 'table' then return mod end
    end
    local src = debug and debug.getinfo and debug.getinfo(1, 'S').source or ''
    local dir = type(src) == 'string' and src:match('^@(.*[/\\])') or nil
    local f = dir and loadfile(dir .. name .. '.lua')
    if f then
        local ok, mod = pcall(f)
        if ok and type(mod) == 'table' then return mod end
    end
    return nil
end
local Mo = sibling('xk_motion') or {
    FAST = 0.12, BASE = 0.17, STAGGER = 0.02, LINE = 0.14, BACK = 1.3,
    out = function(t) if t <= 0 then return 0 elseif t >= 1 then return 1 end return 1 - (1 - t) ^ 3 end,
    pop = function(t, b) if t <= 0 then return 0 elseif t >= 1 then return 1 end b = b or 1.3 local u = t - 1 return 1 + (b + 1) * u * u * u + b * u * u end,
    reduced = function(env) return env ~= nil and env.reduce ~= nil and env.reduce() == true end,
}

function S.clamp(v, lo, hi) if v < lo then return lo elseif v > hi then return hi end return v end
function S.ease(t) return Mo.out(S.clamp(t, 0, 1)) end

S.PANEL_DUR = Mo.BASE
S.LINE_STAGGER, S.LINE_FIRST, S.LINE_DUR = Mo.STAGGER, 10, Mo.LINE
S.GRACE = 0.15
S.VK_ESC = 0x1B

function S.line_progress(k, since)
    if k > S.LINE_FIRST then return S.ease(S.clamp((since - S.LINE_STAGGER * S.LINE_FIRST) / S.LINE_DUR, 0, 1)) end
    return S.ease(S.clamp((since - S.LINE_STAGGER * (k - 1)) / S.LINE_DUR, 0, 1))
end

-- side 'cond' / 'left': over the left column, sliding in from the LEFT edge; anything else: over the right part, sliding in from the RIGHT edge.
-- rl = the rect of the left column, rb = the rect of the bars (the right part). e = 0 (fully outside) .. 1 (in place).
-- side 'bottom' / 'move': over the lower part of the window (the union of both areas), sliding up from the BOTTOM edge; it is a fraction of the window's
-- height (at least minBottom, never more than the window). While it slides its rect is clipped to the area it ends in (P.draw).
S.BOTTOM_FRACTION = 0.42
function S.geom(side, rl, rb, e, minLeft, minRight, minBottom)
    local x, y, w, h
    if side == 'bottom' or side == 'move' then
        local x0, y0 = math.min(rl.x, rb.x), math.min(rl.y, rb.y)
        local x1, y1 = math.max(rl.x + rl.w, rb.x + rb.w), math.max(rl.y + rl.h, rb.y + rb.h)
        local total = y1 - y0
        h = math.min(total, math.max(minBottom or 200, math.floor(total * S.BOTTOM_FRACTION)))
        x, w = x0, x1 - x0
        y = (y1 - h) + h * (1 - e)
        return x, y, w, h
    end
    if side == 'cond' or side == 'left' then
        x, y, w, h = rl.x, rl.y, math.max(rl.w, minLeft or 250), rl.h
        x = x - w * (1 - e)
    else
        w = math.min(rb.w, math.max(minRight or 300, math.floor(rb.w * 0.46)))
        x, y, h = rb.x + rb.w - w, rb.y, rb.h
        x = x + w * (1 - e)
    end
    return x, y, w, h
end

function S.title(text, tag)
    if tonumber(tag) then return '#' .. tostring(tag) .. '  ' .. text end
    if tag and tostring(tag) ~= '' then return tostring(tag) .. '  ' .. text end
    return text
end

function S.inside(r, mx, my) return mx >= r.x and mx <= r.x + r.w and my >= r.y and my <= r.y + r.h end

-- ---------------------------------------------------------------- the instance
function S.new(env)
    env = env or {}
    local P = { win = { x = 0, y = 0, w = 0, h = 0 }, ctx = nil, panels = {}, closing = {}, rects = {}, fid = 0 }
    local function now() return env.time and env.time() or os.clock() end
    local function reduce() return Mo.reduced(env) end

    function P.any() return next(P.panels) ~= nil or next(P.closing) ~= nil end

    function P.close_now()
        P.panels, P.closing, P.rects = {}, {}, {}
    end

    function P.close(side)
        if side == nil then
            for s in pairs({ left = true, right = true, bottom = true }) do P.close(s) end
            return
        end
        local p = P.panels[side]
        if not p then return end
        P.panels[side] = nil
        if reduce() then return end
        P.closing[side] = { id = p.id, title = p.title, at = now(), from = p.at }
    end

    function P.open(side, title, id)
        local p = P.panels[side]
        if p then
            p.title, p.id = title, id or p.id
            return p
        end
        P.closing[side] = nil
        p = { title = title, id = id, at = now() }
        P.panels[side] = p
        return p
    end

    function P.begin_frame(f)
        P.fid = P.fid + 1
        f = f or {}
        local prev = P.win
        local w = f.win or prev
        P.win = { x = w.x or 0, y = w.y or 0, w = w.w or 0, h = w.h or 0 }
        P.rects = {}
        if next(P.panels) == nil then
            P.ctx = f.ctx
            return
        end
        local oldest = now()
        for _, p in pairs(P.panels) do if p.at < oldest then oldest = p.at end end
        local grace = (now() - oldest) > S.GRACE
        local moved = math.abs(P.win.x - prev.x) > 0.5 or math.abs(P.win.y - prev.y) > 0.5
        local sized = prev.w > 0 and (math.abs(P.win.w - prev.w) > 0.5 or math.abs(P.win.h - prev.h) > 0.5)
        local switched = f.ctx ~= nil and P.ctx ~= nil and f.ctx ~= P.ctx
        P.ctx = f.ctx
        -- a floating panel took the focus (the player clicked into it): the host window is not really left
        if f.focused == false and P.selfFocus then f = { win = f.win, ctx = f.ctx, focused = true } end
        P.selfFocus = nil
        -- a click INTO a floating panel takes the focus from the host one frame before the panel can claim it: only a loss
        -- that lasts a second frame closes the panels (else the first click in the gear picker closed it before Confirm showed)
        P.lost = (f.focused == false) and (P.lost or 0) + 1 or 0
        if switched then
            P.close_now()
        elseif moved or sized or (P.lost >= 2 and grace) then
            P.close_now()
        end
    end

    function P.key(vk)
        if vk == S.VK_ESC and next(P.panels) ~= nil then P.close() return true end
        return false
    end

    function P.click(mx, my)
        if next(P.panels) == nil then return false end
        local oldest = now()
        for _, p in pairs(P.panels) do if p.at < oldest then oldest = p.at end end
        if (now() - oldest) <= S.GRACE then return false end
        for side in pairs(P.panels) do
            local r = P.rects[side]
            if r and S.inside(r, mx, my) then return false end
        end
        P.close()
        return true
    end

    -- the progress to draw: { e, closing, id, title, at } or nil
    function P.state(side)
        local p = P.panels[side]
        if p then
            local e = reduce() and 1 or S.ease((now() - p.at) / S.PANEL_DUR)
            return { e = e, closing = false, id = p.id, title = p.title, at = p.at }
        end
        local c = P.closing[side]
        if c then
            local k = (now() - c.at) / S.PANEL_DUR
            if k >= 1 then P.closing[side] = nil return nil end
            return { e = 1 - S.ease(k), closing = true, id = c.id, title = c.title, at = c.from }
        end
        return nil
    end

    -- ------------------------------------------------------------ drawing
    local function xy(a, b)
        if type(a) == 'table' then return tonumber(a[1] or a.x) or 0, tonumber(a[2] or a.y) or 0 end
        return tonumber(a) or 0, tonumber(b) or 0
    end

    -- the size of the screen (the game's display), or nil when this ImGui cannot say
    local function display(g)
        local ok, w, h = pcall(function()
            local io = g.GetIO and g.GetIO()
            local d = io and io.DisplaySize
            if d then return xy(d) end
            local vp = g.GetMainViewport and g.GetMainViewport()
            if vp and vp.Size then return xy(vp.Size) end
            return nil
        end)
        if ok and tonumber(w) and tonumber(h) and w > 0 and h > 0 then return w, h end
        return nil
    end

    -- where a floating panel goes: its home rect, moved up and sideways so all of it is on the screen (never off the top or left edge); a
    -- screen smaller than the panel shrinks it. Returns x, y, w, h.
    function P.place(x, y, w, h, dw, dh)
        if dw and dh then
            w, h = math.min(w, dw), math.min(h, dh)
            if x + w > dw then x = dw - w end
            if y + h > dh then y = dh - h end
        end
        if x < 0 then x = 0 end
        if y < 0 then y = 0 end
        return x, y, w, h
    end

    function P.draw_float(side, home, body, st, g, theme, s)
        local x, y, w, h = S.geom(side, home, home, 1, s(250), s(300))
        x, y, w, h = P.place(x, y, w, h, display(g))
        x, y = math.floor(x + 0.5), math.floor(y + 0.5)
        P.rects[side] = { x = x, y = y, w = w, h = h }
        -- where and how big, before anything is pushed (a failed call here leaves nothing to pop)
        if g.SetNextWindowPos then g.SetNextWindowPos({ x, y }, rawget(_G, 'ImGuiCond_Always') or 1) end
        if g.SetNextWindowSize then g.SetNextWindowSize({ w, h }, rawget(_G, 'ImGuiCond_Always') or 1) end
        local base = theme.window or theme.panel or { 0.04, 0.05, 0.07, 1 }
        local bg = { base[1], base[2], base[3], 1 }       -- OPAQUE: nothing underneath shows through
        local pushed, vars = 0, 0
        local function push(name, c)
            local id = rawget(_G, name)
            if id ~= nil and c and pcall(g.PushStyleColor, id, c) then pushed = pushed + 1 end
        end
        push('ImGuiCol_WindowBg', bg)
        push('ImGuiCol_ChildBg', bg)
        push('ImGuiCol_Border', theme.border)
        local alphaVar = rawget(_G, 'ImGuiStyleVar_Alpha')
        if alphaVar and g.PushStyleVar and st.e < 1 and pcall(g.PushStyleVar, alphaVar, math.max(0.05, st.e)) then vars = vars + 1 end
        local function flag(name, v) return rawget(_G, name) or v end
        local flags = flag('ImGuiWindowFlags_NoTitleBar', 1) + flag('ImGuiWindowFlags_NoResize', 2) + flag('ImGuiWindowFlags_NoMove', 4)
            + flag('ImGuiWindowFlags_NoScrollbar', 8) + flag('ImGuiWindowFlags_NoCollapse', 32) + flag('ImGuiWindowFlags_NoSavedSettings', 256)
        local okb, began = pcall(g.Begin, '##xk-slide-' .. side, { true }, flags)
        local ok, err = okb, (not okb) and began or nil
        if okb and began ~= false then
            ok, err = pcall(function()
                if g.IsWindowFocused then
                    local okF, f = pcall(g.IsWindowFocused, rawget(_G, 'ImGuiFocusedFlags_RootAndChildWindows') or 3)
                    if okF and f == true then P.selfFocus = true end
                end
                local hp = { xy(g.GetCursorScreenPos()) }
                if g.TextColored then g.TextColored(theme.gold or theme.text, st.title or '') end
                if g.SetCursorScreenPos then g.SetCursorScreenPos({ hp[1] + w - s(40), hp[2] - s(2) }) end
                if g.InvisibleButton and g.InvisibleButton('##xk-slide-close-' .. side, { s(26), s(24) }) and not st.closing then P.close(side) end
                if g.SetCursorScreenPos then g.SetCursorScreenPos({ hp[1] + w - s(32), hp[2] }) end
                if g.TextColored then g.TextColored(theme.secondary or theme.text, 'x') end
                if g.SetCursorScreenPos then g.SetCursorScreenPos({ hp[1], hp[2] + s(24) }) end
                if g.Separator then g.Separator() end
                if body then body(w, h - s(30), st) end
            end)
        end
        if okb then g.End() end                      -- paired with Begin, even when the body failed
        if vars > 0 and g.PopStyleVar then g.PopStyleVar(vars) end
        if pushed > 0 and g.PopStyleColor then g.PopStyleColor(pushed) end
        if not ok then error(err, 0) end
        return P.rects[side]
    end

    -- home = { x, y, w, h }: the area the panel ends in (a rect of THIS frame, pinned to its area by the caller). body(w, h) draws the content.
    function P.draw(side, home, body)
        local st = P.state(side)
        if not st or not home then return nil end
        local g = env.imgui
        local theme = env.theme and env.theme() or {}
        local sc = env.scale and env.scale() or 1
        local function s(n) return math.floor(n * sc + 0.5) end
        if env.float then return P.draw_float(side, home, body, st, g, theme, s) end
        local x, y, w, h = S.geom(side, home, home, st.e, s(250), s(300))
        P.rects[side] = { x = x, y = y, w = w, h = h }
        local sx, sy = 0, 0
        if g.GetCursorScreenPos then sx, sy = xy(g.GetCursorScreenPos()) end
        local clipped = false
        if st.e < 1 and g.PushClipRect and g.PopClipRect then
            clipped = pcall(g.PushClipRect, { home.x, home.y }, { home.x + home.w, home.y + home.h }, true)
        end
        g.SetCursorScreenPos({ x, y })
        local base = theme.window or theme.panel or { 0.04, 0.05, 0.07, 1 }
        local bg = { base[1], base[2], base[3], 1 }       -- OPAQUE: nothing underneath shows through
        local pushed = 0
        local function push(name, c)
            local id = rawget(_G, name)
            if id ~= nil and c and pcall(g.PushStyleColor, id, c) then pushed = pushed + 1 end
        end
        push('ImGuiCol_ChildBg', bg)
        push('ImGuiCol_Border', theme.border)
        local flags = rawget(_G, 'ImGuiWindowFlags_NoScrollbar') or 0
        -- the 3rd argument is CHILD FLAGS (a number), never a boolean
        local okb, began = pcall(g.BeginChild, '##xk-slide-' .. side, { w, h }, 1, flags)
        local ok, err = okb, (not okb) and began or nil
        if okb and began ~= false then
            ok, err = pcall(function()
                local hp = { xy(g.GetCursorScreenPos()) }
                local colT = theme.gold or theme.text
                local text = st.title or ''
                if g.SetCursorScreenPos then g.SetCursorScreenPos({ hp[1] + s(10), hp[2] + s(4) }) end
                if g.TextColored then g.TextColored(colT, text) end
                if g.SetCursorScreenPos then g.SetCursorScreenPos({ hp[1] + w - s(34), hp[2] }) end
                if g.InvisibleButton and g.InvisibleButton('##xk-slide-close-' .. side, { s(26), s(24) }) and not st.closing then P.close(side) end
                if g.SetCursorScreenPos then g.SetCursorScreenPos({ hp[1] + w - s(26), hp[2] + s(4) }) end
                if g.TextColored then g.TextColored(theme.secondary or theme.text, 'x') end
                if g.SetCursorScreenPos then g.SetCursorScreenPos({ hp[1], hp[2] + s(28) }) end
                if g.Separator then g.Separator() end
                if body then body(w, h - s(30), st) end
            end)
        end
        if okb then g.EndChild() end                  -- paired with BeginChild, even when the body failed (a Begin that never ran has no End)
        if pushed > 0 and g.PopStyleColor then g.PopStyleColor(pushed) end
        g.SetCursorScreenPos({ sx, sy })
        if g.Dummy then g.Dummy({ 0, 0 }) end      -- ImGui: a moved cursor must be followed by an item, or it reports an error
        if clipped then pcall(g.PopClipRect) end
        if not ok then error(err, 0) end
        return P.rects[side]
    end

    return P
end

return S
