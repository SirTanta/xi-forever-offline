--[[
xk_float.lua (xikit): the place of a small floating window (the Ask window and its small button, the small buttons that open a window): it remembers where
The player left it, keeps it fully on the screen, and settles it on the edges of the screen and of its neighbours when a drag ends, the way the Gear
windows do (xk_ui_snap: observe, clamp, snap). A button also moves off a neighbouring button it would cover, so the small buttons end up side by side.

  Fl = require('xikit.xk_float').new({
      key = 'ask_button',
      snap = <xk_ui_snap>,                      the geometry (injected: kit files do not load each other)
      now = function() -> seconds,
      screen = function() -> { x, y, w, h },    the usable screen (a table that may be reused every call)
      neighbors = function(out) -> n,           fills out[1..n] with { x, y, w, h, small } of the other windows (xk_layout.others), optional
      avoid = false | true,                     true for a small button: it never sits on another small button
      avoid_all = false | true,                 true for a panel: it never sits on ANY other window or button (it steps aside, onto the nearest free side)
      load = function() -> x, y | nil,          where it was left, save = function(x, y)         both optional
      default = { x, y },                       the first place when nothing was left (ImGui keeps it from then on)
      thresh = 14, gap = 8, still = 0.6,        how near an edge snaps, the gap to a neighbour, how long a place must hold before it is remembered
      delay = 1.0,                              how long a button may sit on another one before it steps aside (the two buttons use different delays)
  })
  Fl.before(g)      just before Begin: the place chosen last frame (or the remembered one) is given to ImGui
  Fl.after(g)       just after Begin (inside it): reads the place and size, settles a finished drag, keeps the window on the screen, remembers it
  Fl.rect           { x, y, w, h } of the window as of the last Fl.after (reused: copy it to keep it)
  Fl.item(g, hit)   a window that is one button: right after the Button, with its result; dragging the button moves the window; returns the click
  Fl.settle(drag)   the decision itself (the tests call it): drag = true snaps to the neighbours too
Fl.place(x, y)    put the window there from the next frame (the add-on's own "reset position"); it is remembered once it holds
  Fl.push_button_look(g, theme, scale, alpha, token) / Fl.pop_button_look(g, token)    the look of a small button window, every push popped

Nothing is allocated in a frame where nothing moves.
]]

local F = { VERSION = 1 }

local function flag(name, default) return rawget(_G, name) or default end

local function pair(a, b)
    if type(a) == 'table' then return tonumber(a[1] or a.x), tonumber(a[2] or a.y) end
    return tonumber(a), tonumber(b)
end

-- the display size from ImGui; unknown = a huge rectangle (nothing is clamped)
local HUGE = 1000000
function F.display(g, into)
    into = into or {}
    local w, h
    if g and g.GetIO then
        local ok, io = pcall(g.GetIO)
        local ds = ok and type(io) == 'table' and (io.DisplaySize or io.display_size) or nil
        if type(ds) == 'table' then w, h = tonumber(ds[1] or ds.x), tonumber(ds[2] or ds.y) end
    end
    if w and h and w > 0 and h > 0 then into.x, into.y, into.w, into.h, into.known = 0, 0, w, h, true
    else into.x, into.y, into.w, into.h, into.known = -HUGE, -HUGE, 2 * HUGE, 2 * HUGE, false end
    return into
end

function F.new(env)
    local Snap = env.snap
    local O = { rect = { x = 0, y = 0, w = 0, h = 0 } }
    local rect = O.rect
    local pos = { 0, 0 }              -- handed to ImGui
    local want = false                -- a place to give ImGui next frame (Always)
    local started = false
    local mem = {}                    -- Snap.observe state
    local savedX, savedY
    local dragging, lastX, lastY = false, nil, nil
    local overlapSince, lastCover = nil, -100
    local buf, nbuf, avoidBuf = {}, 0, {}
    local thresh, gap, still = env.thresh or 14, env.gap or 8, env.still or 0.6

    local function screen() return env.screen() end

    local function neighbours()
        nbuf = 0
        if env.neighbors then nbuf = env.neighbors(buf) or 0 end
        return nbuf
    end

    -- where the window goes after a drag (drag = true: snapped to neighbours and screen edges) or without one (only kept on the screen)
    function O.settle(drag)
        local scr = screen()
        local r = Snap.rect(rect.x, rect.y, rect.w, rect.h)
        if drag then
            local n = neighbours()
            r = Snap.snap_many(r, buf, n, scr, thresh, gap)
        end
        if env.avoid or env.avoid_all then
            local n = neighbours()
            local m = 0
            for i = 1, n do
                if env.avoid_all or buf[i].small then m = m + 1 avoidBuf[m] = buf[i] end
            end
            r = Snap.avoid(r, avoidBuf, m, scr, gap)
        end
        r = Snap.clamp(r, scr)
        if math.abs(r.x - rect.x) > 0.5 or math.abs(r.y - rect.y) > 0.5 then
            pos[1], pos[2] = r.x, r.y
            want = true
            rect.x, rect.y = r.x, r.y
            return true
        end
        return false
    end

    function O.place(x, y)
        pos[1], pos[2] = x, y
        want = true
        started = true
    end

    function O.before(g)
        if not g.SetNextWindowPos then return end
        if not started then
            started = true
            local x, y
            if env.load then x, y = env.load() end
            if x and y then
                pos[1], pos[2] = x, y
                savedX, savedY = x, y
                want = true
            elseif env.default then
                pos[1], pos[2] = env.default[1], env.default[2]
                g.SetNextWindowPos(pos, flag('ImGuiCond_FirstUseEver', 4))
                return
            end
        end
        if want then
            want = false
            g.SetNextWindowPos(pos, flag('ImGuiCond_Always', 1))
        end
    end

    function O.after(g)
        local px, py, sw, sh
        if g.GetWindowPos then px, py = pair(g.GetWindowPos()) end
        if g.GetWindowSize then sw, sh = pair(g.GetWindowSize()) end
        if not (px and py and sw and sh) or sw <= 0 or sh <= 0 then return rect end
        rect.x, rect.y, rect.w, rect.h = px, py, sw, sh
        local down = g.IsMouseDown and g.IsMouseDown(0) == true or false
        if down then
            if lastX and (math.abs(px - lastX) > 0.5 or math.abs(py - lastY) > 0.5) then dragging = true end
        elseif dragging then
            dragging = false
            O.settle(true)
        elseif not want then
            local scr = screen()
            if px < scr.x - 0.5 or py < scr.y - 0.5 or px + sw > scr.x + scr.w + 0.5 or py + sh > scr.y + scr.h + 0.5 then O.settle(false) end
            -- a small button that stays on top of another one for a while (the other came later, or the screen changed) steps aside
            if (env.avoid or env.avoid_all) and not want and env.now() - lastCover >= 0.25 then
                lastCover = env.now()
                local covered = false
                local n = neighbours()
                for i = 1, n do
                    local o = buf[i]
                    if (env.avoid_all or o.small) and px < o.x + o.w - 0.01 and o.x < px + sw - 0.01 and py < o.y + o.h - 0.01 and o.y < py + sh - 0.01 then covered = true break end
                end
                if not covered then overlapSince = nil
                else
                    local t = env.now()
                    overlapSince = overlapSince or t
                    if t - overlapSince >= (env.delay or 1.0) then overlapSince = nil O.settle(false) end
                end
            end
        end
        lastX, lastY = rect.x, rect.y
        -- remember the place once it has held for a moment (never while the mouse is down)
        if env.save and not down and not dragging and not want then
            if savedX == nil or math.abs(rect.x - savedX) >= 1 or math.abs(rect.y - savedY) >= 1 then
                -- the rect already waiting is handed in again (a new table only when the window moved): a frame of waiting allocates nothing
                local wait = mem.pending and mem.pending.k
                local seen = (wait and Snap.same_rect(wait.rect, rect)) and wait.rect or Snap.rect(rect.x, rect.y, rect.w, rect.h)
                if Snap.observe(mem, 'k', seen, env.now(), still, false) then
                    savedX, savedY = mem.k.x, mem.k.y
                    env.save(savedX, savedY)
                end
            end
        end
        return rect
    end

    -- a window that is only one button: dragging the button moves the window (ImGui does not drag a window by a button). Call right after the Button
    -- with its result; returns the click (false when the press was a drag, which settles on the neighbours when it ends).
    local itemDrag, dragFromX, dragFromY = false, 0, 0
    function O.item(g, hit)
        if not (g.IsItemActive and g.IsMouseDragging and g.GetMouseDragDelta) then return hit == true end
        if g.IsItemActive() and g.IsMouseDragging(0, 3) then
            local dx, dy = pair(g.GetMouseDragDelta(0))
            if not itemDrag then itemDrag, dragFromX, dragFromY = true, rect.x, rect.y end
            pos[1], pos[2] = dragFromX + (dx or 0), dragFromY + (dy or 0)
            want = true
            dragging = false
            return false
        end
        if itemDrag then
            itemDrag, dragging = false, false
            O.settle(true)
            return false
        end
        return hit == true
    end

    return O
end

-- ---------------------------------------------------------------- the look of a small floating button
-- gold frame, the theme's button colours, a little rounding: the same for every small button that opens a window. The token is the caller's own table
-- (reused every frame); pop_button_look takes back exactly what was pushed, so a failing draw can never leave a style behind.
local PAD = { 3, 3 }
local WINBG = { 0.05, 0.06, 0.09, 0.70 }
local DERIVED = setmetatable({}, { __mode = 'k' })

local function derived(t)
    local d = DERIVED[t]
    local b, w = t.button, t.window
    if not d or d.src ~= b or d.win ~= w then
        local function times(c, k) return { math.min(1, c[1] * k), math.min(1, c[2] * k), math.min(1, c[3] * k), c[4] or 1 } end
        -- the theme's own window colour, see-through like the small button of the other add-on (0.70)
        local bg = type(w) == 'table' and { w[1], w[2], w[3], 0.70 } or WINBG
        d = { src = b, win = w, hov = times(b, 1.4), act = times(b, 1.7), bg = bg }
        DERIVED[t] = d
    end
    return d
end

local function look_col(g, token, id, c)
    local idv = rawget(_G, id)
    if idv ~= nil and c and pcall(g.PushStyleColor, idv, c) then token.colors = token.colors + 1 end
end

local function look_var(g, token, id, v)
    local idv = rawget(_G, id)
    if idv ~= nil and v ~= nil and pcall(g.PushStyleVar, idv, v) then token.vars = token.vars + 1 end
end

function F.push_button_look(g, t, scale, alpha, token)
    token.colors, token.vars = 0, 0
    if type(t) ~= 'table' or type(t.button) ~= 'table' then return token end
    scale = scale or 1
    if g.PushStyleColor then
        local d = derived(t)
        look_col(g, token, 'ImGuiCol_WindowBg', d.bg) look_col(g, token, 'ImGuiCol_Border', t.gold or t.border) look_col(g, token, 'ImGuiCol_Button', t.button)
        look_col(g, token, 'ImGuiCol_ButtonHovered', d.hov) look_col(g, token, 'ImGuiCol_ButtonActive', d.act) look_col(g, token, 'ImGuiCol_Text', t.gold or t.text)
    end
    if g.PushStyleVar then
        look_var(g, token, 'ImGuiStyleVar_WindowRounding', math.floor(7 * scale + 0.5)) look_var(g, token, 'ImGuiStyleVar_WindowPadding', PAD)
        look_var(g, token, 'ImGuiStyleVar_FrameRounding', math.floor(6 * scale + 0.5))
        if alpha and alpha < 1 then look_var(g, token, 'ImGuiStyleVar_Alpha', alpha) end
    end
    return token
end

function F.pop_button_look(g, token)
    if token.vars > 0 and g.PopStyleVar then g.PopStyleVar(token.vars) end
    if token.colors > 0 and g.PopStyleColor then g.PopStyleColor(token.colors) end
    token.colors, token.vars = 0, 0
end

return F
