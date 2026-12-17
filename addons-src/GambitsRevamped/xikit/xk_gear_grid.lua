--[[
xk_gear_grid.lua (xikit): the FFXI equipment grid, one component for the Gear tab of the main window (the player and every mate) and the Gear view
of Squads. 4 x 4 in the game's own slot order, like its equipment screen:

      Main   Sub    Range  Ammo
      Head   Neck   Ear1   Ear2
      Body   Hands  Ring1  Ring2
      Back   Waist  Legs   Feet

  * every box shows the ICON of the item (never truncated text); the name, the slot and the stats go in the tooltip
  * an empty slot shows its slot name, dimmed
  * a box can be clicked (the host opens its picker), outlined as selected, as changed (the Editor's unsaved pieces) or as locked
  * icons come from `icon(id)` (xk_item_icons: the game's own item bitmap as a texture, made once and cached; at most two new ones a frame).
    This file never loads a picture itself and never asks for the same id twice in a frame.

PURE half (the tests read it): G.ORDER, G.NAME, G.layout(width, dens, scale), G.tip(e, item), G.short(item)
DRAW half:
  Gr = require('xk_gear_grid').new({ imgui = g, theme = fn, scale = fn -> 1, dens = fn -> name, icon = fn(id) -> { ptr } | nil, tip = fn(text),
                                     absolute = false })
  Gr.draw(spec) -> clickedSlot | nil, hoveredSlot | nil
      spec = { id = 'live', width = n, items = { [e] = { id, name, ... } }, selected = e, changed = { [e] = true }, locked = { [e] = true },
               more = 'one more sentence for the hover text of every box' }
  Slots are the game's equipment numbers 0..15 (main 0, sub 1, range 2, ammo 3, head 4, body 5, hands 6, legs 7, feet 8, neck 9, waist 10,
  ear1 11, ear2 12, ring1 13, ring2 14, back 15), the same numbers xk_gear_model uses.
]]

local G = { VERSION = 1 }

-- the game's equipment screen, row by row (the numbers of the game's equipment data)
G.ORDER = { { 0, 1, 2, 3 }, { 4, 9, 11, 12 }, { 5, 6, 13, 14 }, { 15, 10, 7, 8 } }
G.NAME = { [0] = 'Main', 'Sub', 'Range', 'Ammo', 'Head', 'Body', 'Hands', 'Legs', 'Feet', 'Neck', 'Waist', 'Ear1', 'Ear2', 'Ring1', 'Ring2', 'Back' }
G.SLOT = { [0] = 'main', 'sub', 'range', 'ammo', 'head', 'body', 'hands', 'legs', 'feet', 'neck', 'waist', 'ear1', 'ear2', 'ring1', 'ring2', 'back' }
G.ID = {}
for e = 0, 15 do G.ID[G.SLOT[e]] = e end

-- the spacing of the three densities (the same numbers as xk_ui_dens GEOM)
G.GEOM = {
    compact = { gap = 4, pad = 6, cell = 50 },
    normal = { gap = 6, pad = 8, cell = 58 },
    roomy = { gap = 8, pad = 10, cell = 66 },
}

local function round(x) return math.floor(x + 0.5) end

-- the rectangles of the 16 boxes inside a block `width` wide, from the block's own top left. The boxes never leave the block.
function G.layout(width, dens, scale)
    local geom = G.GEOM[dens or ''] or G.GEOM.roomy
    scale = scale or 1
    local gap = round(geom.gap * scale)
    local cell = round(geom.cell * scale)
    width = width or (4 * cell + 3 * gap)
    if 4 * cell + 3 * gap > width then cell = math.floor((width - 3 * gap) / 4) end
    cell = math.max(cell, 20)
    local L = { width = width, cell = cell, gap = gap, rects = {} }
    for r, line in ipairs(G.ORDER) do
        for c, e in ipairs(line) do L.rects[e] = { x = (c - 1) * (cell + gap), y = (r - 1) * (cell + gap), w = cell, h = cell } end
    end
    L.w, L.h = 4 * cell + 3 * gap, 4 * cell + 3 * gap
    return L
end

-- the tooltip of one box: the slot, the name, a line of the stats when the item has them
function G.tip(e, item)
    local slot = G.NAME[e] or '?'
    if not item or (item.id or 0) == 0 and (item.name or '') == '' then return slot .. ': empty' end
    local name = tostring(item.name or ('item ' .. tostring(item.id)))
    local out = slot .. ': ' .. name
    if item.augments and #item.augments > 0 then out = out .. ' (' .. table.concat(item.augments, ', ') .. ')' end
    if item.note then out = out .. '. ' .. tostring(item.note) end
    return out
end

-- the first letters of a name, for a box whose picture is not there
function G.short(item)
    local n = tostring(item and item.name or ''):gsub('[^%w]', '')
    return n:sub(1, 3)
end

-- ---------------------------------------------------------------- drawing
function G.new(env)
    local self = { drawn = 0, asked = {} }
    local g = env.imgui
    local function theme() return env.theme and env.theme() or {} end
    local function scale() return env.scale and env.scale() or 1 end
    local function dens() return env.dens and env.dens() or 'roomy' end
    local function sc(n) return round(n * scale()) end
    local function xy(a, b)
        if type(a) == 'table' then return tonumber(a[1] or a.x) or 0, tonumber(a[2] or a.y) or 0 end
        return tonumber(a) or 0, tonumber(b) or 0
    end
    local function color(c, a)
        if not c or not g.ColorConvertFloat4ToU32 then return 0xFFFFFFFF end
        return g.ColorConvertFloat4ToU32({ c[1], c[2], c[3], a or c[4] or 1 })
    end
    local function text_w(s)
        if g.CalcTextSize then
            local ok, a, b = pcall(g.CalcTextSize, s)
            if ok then local w = xy(a, b) if w > 0 then return w end end
        end
        return #s * 7
    end
    -- (0.1.5) a slot label never leaves its box: when the label is wider than the box less its padding (a narrow window, a large font), it is
    -- cut to the letters that fit, so an empty Ammo box keeps its name inside its border
    local function fit_label(label, boxw)
        local room = boxw - 4
        if text_w(label) <= room then return label end
        local cut = label
        while #cut > 1 and text_w(cut) > room do cut = cut:sub(1, #cut - 1) end
        return cut
    end

    -- where the block starts (screen coordinates) and how to put the cursor in it
    local function origin()
        if env.absolute and g.GetCursorScreenPos then return xy(g.GetCursorScreenPos()) end
        if g.GetCursorPos then return xy(g.GetCursorPos()) end
        return 0, 0
    end
    local function put(ox, oy, x, y)
        if env.absolute and g.SetCursorScreenPos then g.SetCursorScreenPos({ ox + x, oy + y })
        elseif g.SetCursorPos then g.SetCursorPos({ ox + x, oy + y }) end
    end

    local function paint(sx, sy, r, item, e, dim)
        local t = theme()
        pcall(function()
            local d = g.GetWindowDrawList()
            d:AddRectFilled({ sx, sy }, { sx + r.w, sy + r.h }, color(t.window or t.panel or { 0.10, 0.11, 0.15, 1 }, 1), sc(3))
            d:AddRect({ sx, sy }, { sx + r.w, sy + r.h }, color(t.border or { 0.55, 0.58, 0.66, 1 }, 0.55), sc(3))
        end)
        return t
    end

    function self.draw(spec)
        spec = spec or {}
        local width = spec.width or 0
        if width <= 0 and g.GetContentRegionAvail then width = xy(g.GetContentRegionAvail()) end
        local L = G.layout(width > 0 and width or nil, dens(), scale())
        self.last = L
        local ox, oy = origin()
        local sx0, sy0 = ox, oy
        if not env.absolute and g.GetCursorScreenPos then sx0, sy0 = xy(g.GetCursorScreenPos()) end
        local t = theme()
        local clicked, hovered
        for _, line in ipairs(G.ORDER) do
            for _, e in ipairs(line) do
                local r = L.rects[e]
                local item = spec.items and spec.items[e] or nil
                local filled = item ~= nil and ((item.id or 0) ~= 0 or (item.name or '') ~= '')
                local sx, sy = sx0 + r.x, sy0 + r.y
                paint(sx, sy, r, item, e)
                -- the picture, the first letters of the name, or the slot name dimmed
                local drewIcon = false
                if filled then
                    local icon = (item.id or 0) ~= 0 and env.icon and env.icon(item.id) or nil
                    self.asked[item.id or 0] = (self.asked[item.id or 0] or 0) + 1
                    if icon and g.Image then
                        local pad = math.max(2, math.floor(r.w * 0.06))
                        put(ox, oy, r.x + pad, r.y + pad)
                        drewIcon = pcall(g.Image, icon.ptr, { r.w - 2 * pad, r.h - 2 * pad })
                    end
                end
                pcall(function()
                    local d = g.GetWindowDrawList()
                    if not filled then
                        local label = fit_label(G.NAME[e], r.w)
                        d:AddText({ sx + math.max(2, (r.w - text_w(label)) / 2), sy + (r.h - sc(14)) / 2 }, color(t.muted or t.text, 0.55), label)
                    elseif not drewIcon then
                        local label = fit_label(G.short(item), r.w)
                        d:AddText({ sx + math.max(2, (r.w - text_w(label)) / 2), sy + (r.h - sc(14)) / 2 }, color(t.text), label)
                    end
                    if spec.changed and spec.changed[e] then d:AddRect({ sx, sy }, { sx + r.w, sy + r.h }, color(t.gold), sc(3), nil, 2) end
                    if spec.selected == e then d:AddRect({ sx + 1, sy + 1 }, { sx + r.w - 1, sy + r.h - 1 }, color(t.tabSel or t.gold), sc(3), nil, 2) end
                    if spec.locked and spec.locked[e] then d:AddRect({ sx + 2, sy + 2 }, { sx + r.w - 2, sy + r.h - 2 }, color({ 0.85, 0.55, 0.20, 0.9 }), sc(3), nil, 1) end
                end)
                put(ox, oy, r.x, r.y)
                local hit = g.InvisibleButton and g.InvisibleButton('##xkg_' .. tostring(spec.id or 'g') .. '_' .. e, { r.w, r.h })
                local over = g.IsItemHovered and g.IsItemHovered()
                if over then
                    hovered = e
                    -- spec.more: one more plain sentence after the piece (what a click on this box does)
                    if env.tip then env.tip(G.tip(e, filled and item or nil) .. (spec.more and ('. ' .. spec.more) or '')) end
                end
                if hit then clicked = e end
            end
        end
        put(ox, oy, 0, L.h)
        if g.Dummy then g.Dummy({ 1, 1 }) end
        self.drawn = self.drawn + 1
        return clicked, hovered
    end

    return self
end

return G
