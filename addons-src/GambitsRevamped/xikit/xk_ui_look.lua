--[[
xk_ui_look.lua (xikit): the look of the product's main window as ONE set of named values and the few drawing pieces built on them: the
colours of the portrait box, the header bar and the help strip, the status card of one mate (name, job, three bars, status tags), a bar,
the selection cursor and a soft eased value. The numbers are the ones xk_ui_party.lua, xk_ui_header.lua and xk_ui_strip.lua draw with today
(tests/ui/test_squads_look.py reads those files and fails when one of them drifts from this table), so a window that draws with this
module reads as the same family as the main window. The existing kit modules are NOT changed by this file.

  L.C                                  the named colours { r, g, b, a }
  L.ease(store, key, target, now, rate, snap) -> value   a value that glides to its target (exponential, no allocation after the first call);
                                                         snap = true jumps at once (reduce motion)
  L.fmt(cur, max) -> 'cur/max'         the readout string, built once per pair and cached
  L.bar(U, t, x, y, w, h, frac, fill, label, readout)    a flat bar: dark track, light outline, the fill, label at the left, readout at the right
  L.cursor(U, t, x, y, size)           the gold pointing triangle of the chosen entry
  L.card(U, t, o) -> { x, y, w, h }    the status card of one mate (see below); draws, then moves the cursor under it
      o = { id, name, tag (job and level line), job, chosen, out, roleLine (the ready made 'Role: x   Mode: y' text, cached by the caller), draw_icon = fn(job, size),
            vitals = { hp, hpmax, mp, mpmax, tp } | nil, anim = store, now = seconds, snap = bool,
            buffs = { 'Haste', ... } | nil, right = fn(x, y, w) | nil (controls drawn inside the card at the top right), right_w }
PURE apart from the `g` calls: nothing is allocated per frame once the strings and colours of a card have been seen.
]]

local M = { VERSION = 1 }

M.C = {
    box = { 0.07, 0.09, 0.13, 0.95 },          -- a portrait box
    box_chosen = { 0.20, 0.26, 0.40, 1 },      -- the chosen box
    silver = { 0.62, 0.66, 0.76, 0.80 },       -- the outline of a box that is not chosen
    diamond = { 0.45, 0.48, 0.56, 1 },         -- the small diamond under a box that is not chosen
    header = { 0.10, 0.12, 0.20, 0.96 },       -- the tall bar of your own character
    strip = { 0, 0, 0, 0.88 },                 -- the black help strip
    strip_line = { 0.80, 0.83, 0.90, 0.55 },
}
M.ROUND = 8        -- the rounding of a box and of a card
M.PAD = 10         -- the air inside a card
M.ICON = 34
M.BAR_H = 14

-- ---------------------------------------------------------------- cached colours and strings
local u32cache = setmetatable({}, { __mode = 'k' })
local function u32(U, c, a)
    if a == nil then
        local v = u32cache[c]
        if v == nil then v = U.u32(c) u32cache[c] = v end
        return v
    end
    return U.u32(c, a)
end
M.u32 = u32

local fmtCache, fmtCount = {}, 0
function M.fmt(cur, max)
    cur, max = math.floor(tonumber(cur) or 0), math.floor(tonumber(max) or 0)
    local row = fmtCache[cur]
    if not row then
        if fmtCount > 600 then fmtCache, fmtCount = {}, 0 end
        row = {}
        fmtCache[cur] = row
    end
    local s = row[max]
    if not s then s = cur .. '/' .. max row[max] = s fmtCount = fmtCount + 1 end
    return s
end

-- ---------------------------------------------------------------- a value that glides
function M.ease(store, key, target, now, rate, snap)
    local e = store[key]
    if e == nil then e = { v = target, at = now } store[key] = e return target end
    if snap then e.v, e.at = target, now return target end
    local dt = now - e.at
    e.at = now
    if dt <= 0 then return e.v end
    local d = target - e.v
    if d > -0.002 and d < 0.002 then e.v = target return target end
    e.v = target - d * math.exp(-dt * (rate or 9))
    return e.v
end

-- ---------------------------------------------------------------- pieces
function M.cursor(U, t, x, y, size)
    local g = U.imgui()
    pcall(function()
        local d = g.GetWindowDrawList()
        local col = u32(U, t.gold)
        d:AddTriangleFilled({ x, y }, { x, y + size }, { x + size * 0.8, y + size / 2 }, col)
    end)
end

-- label at the left inside the bar, readout at the right; frac 0..1 (nil = no reading: an empty track and two dashes)
function M.bar(U, t, x, y, w, h, frac, fill, label, readout)
    local g = U.imgui()
    local s = U.s
    pcall(function()
        local d = g.GetWindowDrawList()
        d:AddRectFilled({ x, y }, { x + w, y + h }, u32(U, M.C.box), s(4))
        if frac and frac > 0 then
            d:AddRectFilled({ x + 1, y + 1 }, { x + 1 + (w - 2) * math.min(frac, 1), y + h - 1 }, u32(U, fill), s(3))
        end
        d:AddRect({ x, y }, { x + w, y + h }, u32(U, M.C.silver), s(4), 0, 1)
    end)
    local lh = g.GetTextLineHeight and g.GetTextLineHeight() or s(16)
    local ty = y + (h - lh) / 2
    U.otext(x + s(6), ty, label, t.secondary)
    if readout then
        U.otext(x + w - U.text_w(readout) - s(6), ty, readout, t.text)
    end
end

-- the status card of one mate. Layout (unscaled px): one row of icon, name and job line with the controls at the right; one row of three
-- bars (HP, MP, TP); one row of status tags. Two levels at most: the card, and what is in it.
function M.card(U, t, o)
    local g = U.imgui()
    local s = U.s
    local lh = g.GetTextLineHeight and g.GetTextLineHeight() or s(16)
    local pad, icon, barH = s(M.PAD), s(M.ICON), s(M.BAR_H)
    local w = math.max(s(260), U.available())
    local head = math.max(icon, lh * 2) + s(2)
    local h = pad + head + s(8) + barH + s(8) + lh + s(4) + pad
    local pos = U.screen_pos()
    local sx, sy = pos[1] or pos.x, pos[2] or pos.y
    local C = M.C
    pcall(function()
        local d = g.GetWindowDrawList()
        local round = s(M.ROUND)
        d:AddRectFilled({ sx, sy }, { sx + w, sy + h }, u32(U, o.chosen and C.box_chosen or C.header), round)
        -- the flat gradient: a faint light at the top fading to nothing, inside the rounded corners
        if d.AddRectFilledMultiColor then
            local top, none = u32(U, t.text, 0.07), u32(U, t.text, 0)
            d:AddRectFilledMultiColor({ sx + round, sy + 1 }, { sx + w - round, sy + h * 0.55 }, top, top, none, none)
        end
        d:AddRect({ sx, sy }, { sx + w, sy + h }, o.chosen and u32(U, t.gold) or u32(U, C.silver), round, 0, o.chosen and 2 or 1)
    end)
    -- row 1
    local ix, iy = sx + pad, sy + pad
    if o.draw_icon then
        g.SetCursorScreenPos({ ix, iy + (head - icon) / 2 })
        o.draw_icon(o.job or '?', icon)
    end
    local tx = ix + icon + s(12)
    local rw = o.right and (o.right_w or s(120)) or 0
    U.otext(tx, iy, U.fit_px(o.name or '', w - (tx - sx) - pad - rw), o.out and t.text or t.muted)
    U.otext(tx, iy + lh, U.fit_px(o.tag or '', w - (tx - sx) - pad - rw), t.secondary)
    if o.right then
        g.SetCursorScreenPos({ sx + w - pad - rw, iy })
        o.right(sx + w - pad - rw, iy, rw)
    end
    -- row 2: the three bars
    local by = iy + head + s(8)
    local gap = s(8)
    local bw = (w - pad * 2 - gap * 2) / 3
    local v = o.vitals
    local function frac(cur, max, key, fill, label, withMax)
        if not (v and cur and max and max > 0) then return nil, '--' end
        local f = cur / max
        f = o.anim and M.ease(o.anim, (o.id or '') .. key, f, o.now or 0, 9, o.snap) or f
        return f, withMax and M.fmt(cur, max) or tostring(math.floor(cur))
    end
    local f1, r1 = frac(v and v.hp, v and v.hpmax, 'hp', t.ok, 'HP', true)
    local f2, r2 = frac(v and v.mp, v and v.mpmax, 'mp', t.secondary, 'MP', true)
    local f3, r3 = frac(v and v.tp, 3000, 'tp', t.gold, 'TP', false)
    M.bar(U, t, ix, by, bw, barH, f1, t.ok, 'HP', r1)
    M.bar(U, t, ix + bw + gap, by, bw, barH, f2, { 0.35, 0.55, 0.95, 1 }, 'MP', r2)
    M.bar(U, t, ix + (bw + gap) * 2, by, bw, barH, f3, t.gold, 'TP', r3)
    -- row 3: the role and mode, then the status tags (small rounded tags; none when the game gave none)
    local ty = by + barH + s(8)
    local x = ix
    if o.roleLine then
        U.otext(x, ty, U.fit_px(o.roleLine, w - pad * 2), t.secondary)
        x = x + U.text_w(o.roleLine) + s(14)
    end
    if o.buffs then
        for i = 1, #o.buffs do
            local name = o.buffs[i]
            local tw = U.text_w(name) + s(14)
            if x + tw > sx + w - pad then break end
            pcall(function()
                local d = g.GetWindowDrawList()
                d:AddRectFilled({ x, ty - 1 }, { x + tw, ty + lh + 1 }, u32(U, C.box), s(6))
                d:AddRect({ x, ty - 1 }, { x + tw, ty + lh + 1 }, u32(U, t.gold), s(6), 0, 1)
            end)
            U.otext(x + s(7), ty, name, t.text)
            x = x + tw + s(6)
        end
    end
    g.SetCursorScreenPos({ sx, sy })
    g.Dummy({ w, h + s(6) })
    return { x = sx, y = sy, w = w, h = h }
end

return M
