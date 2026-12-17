--[[
xk_ui_snap.lua: window geometry of xikit: rectangles, docking, snapping, clamping and remembering a window position (the
shared copy of the Gear window logic). PURE Lua: no ImGui, no game. Rects are { x, y, w, h }.

  rect, overlaps, inside     small rectangle helpers
  dock(main, size, screen)   where a new window goes next to the main window (right, left, below, above, clamped)
  clamp(win, screen)         keeps a window on the screen, the title bar reachable
  snap(win, main, screen, thresh)   settles a moving window on the edges of the main window and the screen
  snap_many / avoid                 the same against several windows; moving off a window that is covered
  observe(state, key, rect, now, still, busy)   remembers where a window was left, only after it has been still
  problems(regions, container)      the checks the tests run
]]

local L = { VERSION = 1 }

function L.rect(x, y, w, h) return { x = x, y = y, w = w, h = h } end

function L.overlaps(a, b)
    return a.x < b.x + b.w - 0.01 and b.x < a.x + a.w - 0.01 and a.y < b.y + b.h - 0.01 and b.y < a.y + a.h - 0.01
end

function L.inside(inner, outer)
    return inner.x >= outer.x - 0.01 and inner.y >= outer.y - 0.01 and inner.x + inner.w <= outer.x + outer.w + 0.01
        and inner.y + inner.h <= outer.y + outer.h + 0.01
end

local function floor(v) return math.floor(v + 0.5) end

-- ---------------------------------------------------------------- docking and snapping
-- screen = { x, y, w, h } (the usable screen). main = the main window rect. size = { w, h } wanted. gap in pixels.
-- A new window goes to the RIGHT of the main window when it fits on the screen, else the LEFT, else BELOW, else it is clamped inside
-- the screen next to the main window's right edge (the only case where it can cover the main window, on a tiny screen).
function L.dock(main, size, screen, gap)
    gap = gap or 8
    local w, h = size.w, size.h
    local function fit(x, y) return L.rect(x, y, w, h) end
    local sx2, sy2 = screen.x + screen.w, screen.y + screen.h
    if main then
        local yy = math.min(math.max(main.y, screen.y), math.max(screen.y, sy2 - h))
        if main.x + main.w + gap + w <= sx2 then return fit(main.x + main.w + gap, yy), 'right' end
        if main.x - gap - w >= screen.x then return fit(main.x - gap - w, yy), 'left' end
        local xx = math.min(math.max(main.x, screen.x), math.max(screen.x, sx2 - w))
        if main.y + main.h + gap + h <= sy2 then return fit(xx, main.y + main.h + gap), 'below' end
        if main.y - gap - h >= screen.y then return fit(xx, main.y - gap - h), 'above' end
    end
    return L.clamp(fit(main and (main.x + main.w + gap) or screen.x + 40, main and main.y or screen.y + 40), screen), 'clamped'
end

-- keeps a window (at least partly) on the screen: the title bar always reachable
function L.clamp(win, screen)
    local x, y = win.x, win.y
    local maxX, maxY = screen.x + screen.w - math.min(win.w, screen.w), screen.y + screen.h - math.min(win.h, screen.h)
    x = math.min(math.max(x, screen.x), math.max(screen.x, maxX))
    y = math.min(math.max(y, screen.y), math.max(screen.y, maxY))
    return L.rect(x, y, math.min(win.w, screen.w), math.min(win.h, screen.h))
end

-- the edges a moving window settles on: the main window's edges (side by side, tops and bottoms aligned) and the screen's edges.
-- Within `thresh` pixels of an edge pair, the window moves exactly onto it. Returns the new rect and a list of what snapped.
function L.snap(win, main, screen, thresh, gap)
    gap = gap or 8
    local x, y, hit = win.x, win.y, {}
    local function near(a, b) return math.abs(a - b) <= thresh end
    if main then
        local verticalOverlap = win.y < main.y + main.h and main.y < win.y + win.h
        local horizontalOverlap = win.x < main.x + main.w and main.x < win.x + win.w
        if near(win.x, main.x + main.w + gap) and (verticalOverlap or near(win.y, main.y)) then x = main.x + main.w + gap hit[#hit + 1] = 'right of main' end
        if near(win.x + win.w, main.x - gap) and (verticalOverlap or near(win.y, main.y)) then x = main.x - gap - win.w hit[#hit + 1] = 'left of main' end
        if near(win.y, main.y) then y = main.y hit[#hit + 1] = 'top with main' end
        if near(win.y + win.h, main.y + main.h) then y = main.y + main.h - win.h hit[#hit + 1] = 'bottom with main' end
        if near(win.y, main.y + main.h + gap) and horizontalOverlap then y = main.y + main.h + gap hit[#hit + 1] = 'below main' end
        if near(win.y + win.h, main.y - gap) and horizontalOverlap then y = main.y - gap - win.h hit[#hit + 1] = 'above main' end
        if near(win.x, main.x) and not (win.x < main.x + main.w and main.x < win.x + win.w and win.y < main.y + main.h and main.y < win.y + win.h) then
            x = main.x hit[#hit + 1] = 'left edges' end
    end
    if near(win.x, screen.x) then x = screen.x hit[#hit + 1] = 'screen left' end
    if near(win.x + win.w, screen.x + screen.w) then x = screen.x + screen.w - win.w hit[#hit + 1] = 'screen right' end
    if near(win.y, screen.y) then y = screen.y hit[#hit + 1] = 'screen top' end
    if near(win.y + win.h, screen.y + screen.h) then y = screen.y + screen.h - win.h hit[#hit + 1] = 'screen bottom' end
    return L.rect(x, y, win.w, win.h), hit
end

-- snap against SEVERAL windows at once: the edges of `others[1..n]` (rects) and the screen. Per axis the smallest move wins, so a window
-- dropped between two neighbours settles on the nearer one. Allocates only the rects of the snap itself (called once, when a drag ends).
function L.snap_many(win, others, n, screen, thresh, gap)
    local bestX, bestY = nil, nil
    local function consider(r)
        local dx, dy = r.x - win.x, r.y - win.y
        if dx ~= 0 and (bestX == nil or math.abs(dx) < math.abs(bestX)) then bestX = dx end
        if dy ~= 0 and (bestY == nil or math.abs(dy) < math.abs(bestY)) then bestY = dy end
    end
    consider((L.snap(win, nil, screen, thresh, gap)))
    for i = 1, n do consider((L.snap(win, others[i], screen, thresh, gap))) end
    return L.rect(win.x + (bestX or 0), win.y + (bestY or 0), win.w, win.h)
end

-- moves a window off the rects of `others[1..n]` it overlaps: to the nearest free side of the one it covers (right, left, below, above), kept on
-- the screen. Used by the small floating buttons, which sit side by side and never on top of each other.
function L.avoid(win, others, n, screen, gap)
    gap = gap or 8
    for _ = 1, n + 1 do
        local hit
        for i = 1, n do
            if L.overlaps(win, others[i]) then hit = others[i] break end
        end
        if not hit then return win end
        local best, bestD
        local function try(x, y)
            local r = L.clamp(L.rect(x, y, win.w, win.h), screen)
            if L.overlaps(r, hit) then return end
            local d = math.abs(r.x - win.x) + math.abs(r.y - win.y)
            if bestD == nil or d < bestD then best, bestD = r, d end
        end
        try(hit.x + hit.w + gap, win.y)
        try(hit.x - gap - win.w, win.y)
        try(win.x, hit.y + hit.h + gap)
        try(win.x, hit.y - gap - win.h)
        if not best then return win end
        win = best
    end
    return win
end

-- ---------------------------------------------------------------- remembering a window
-- state[key] = { x, y, w, h } (the saved one) and a pending { rect, since }. observe() is called every frame with the rect the window
-- has now; it returns true when the settled rect differs from the saved one and must be written (once, after `still` seconds).
function L.same_rect(a, b)
    return a and b and math.abs(a.x - b.x) < 1 and math.abs(a.y - b.y) < 1 and math.abs(a.w - b.w) < 1 and math.abs(a.h - b.h) < 1
end

function L.observe(state, key, rect, now, still, busy)
    state.pending = state.pending or {}
    local p = state.pending[key]
    if busy then state.pending[key] = nil return false end                              -- the mouse is down: the player is dragging
    if L.same_rect(state[key], rect) then state.pending[key] = nil return false end
    if not p or not L.same_rect(p.rect, rect) then state.pending[key] = { rect = rect, since = now } return false end
    if now - p.since >= (still or 1.0) then
        state[key] = { x = floor(rect.x), y = floor(rect.y), w = floor(rect.w), h = floor(rect.h) }
        state.pending[key] = nil
        return true
    end
    return false
end

-- ---------------------------------------------------------------- checks (tests; also a debug aid)
-- regions = { name = rect }; container = rect. Returns a list of problem strings (empty = clean).
function L.problems(regions, container, ignoreOverlap)
    local out, names = {}, {}
    for n in pairs(regions) do names[#names + 1] = n end
    table.sort(names)
    for _, n in ipairs(names) do
        local r = regions[n]
        if r.w < 0 or r.h < 0 then out[#out + 1] = n .. ': negative size' end
        if container and not L.inside(r, container) then
            out[#out + 1] = string.format('%s: outside its area (%.0f,%.0f %.0fx%.0f)', n, r.x, r.y, r.w, r.h)
        end
    end
    for i = 1, #names do
        for j = i + 1, #names do
            local a, b = names[i], names[j]
            if not (ignoreOverlap and (ignoreOverlap[a .. '|' .. b] or ignoreOverlap[b .. '|' .. a])) and regions[a].w > 0 and regions[a].h > 0
                and regions[b].w > 0 and regions[b].h > 0 and L.overlaps(regions[a], regions[b]) then
                out[#out + 1] = a .. ' overlaps ' .. b
            end
        end
    end
    return out
end

return L
