--[[
xk_ui_list.lua (xikit): the pieces of a list the way the product's main window draws them: a bar row that lights up under the mouse and
gold when chosen, a job picture (the game's own icon when the host has one, else a small box with the job letters), a role colour.

  L.bar(g, theme, label, chosen, h, w, tint, clear)   a Selectable bar (header colours; hover x2.4; chosen = row colour; clear = no fill). Returns true when clicked.
  L.job_box(g, theme, job, size, icon_fn, tint)       the job picture of a row (size in pixels); icon_fn(job) -> texture pointer | nil
  L.ROLE_TINT                                         the colour behind a mate, by role
All of it pushes and pops its own colours; nothing is left pushed when a call fails.
]]

local M = { VERSION = 1 }

local function times(c, f) return { math.min(c[1] * f, 1.0), math.min(c[2] * f, 1.0), math.min(c[3] * f, 1.0), c[4] } end

M.ROLE_TINT = {
    tank = { 0.18, 0.38, 0.58, 1.00 }, healer = { 0.18, 0.44, 0.25, 1.00 }, support = { 0.55, 0.42, 0.12, 1.00 },
    damage = { 0.48, 0.19, 0.19, 1.00 }, auto = { 0.24, 0.24, 0.24, 1.00 },
}

local function u32(g, c, a)
    if not g.ColorConvertFloat4ToU32 then return nil end
    return g.ColorConvertFloat4ToU32({ c[1], c[2], c[3], a or c[4] or 1 })
end

function M.bar(g, theme, label, chosen, h, w, tint, clear)
    local base = tint or theme.header
    local lit = tint and times(tint, 1.35) or theme.rowSel
    local list = {
        { 'ImGuiCol_Header', chosen and lit or base },
        { 'ImGuiCol_HeaderHovered', times(chosen and lit or base, chosen and 1.15 or (tint and 1.25 or 2.4)) },
        { 'ImGuiCol_HeaderActive', times(lit, 1.2) },
    }
    if clear then
        -- no fill, a white veil under the mouse: the list entry of the main window (the hand and the outlined text are drawn over it)
        list = { { 'ImGuiCol_Header', { 0, 0, 0, 0 } }, { 'ImGuiCol_HeaderHovered', { 1, 1, 1, 0.10 } }, { 'ImGuiCol_HeaderActive', { 1, 1, 1, 0.18 } } }
    end
    local n = 0
    for _, item in ipairs(list) do
        local id = rawget(_G, item[1])
        if id ~= nil then
            local ok = pcall(g.PushStyleColor, id, item[2])
            if ok then n = n + 1 end
        end
    end
    local ok, hit = pcall(g.Selectable, label, true, 0, { w or 0, h })
    if not ok then ok, hit = pcall(g.Selectable, label, true) end
    if not ok then hit = false end
    if n > 0 then pcall(g.PopStyleColor, n) end
    return hit == true
end

function M.job_box(g, theme, job, size, icon_fn, tint)
    job = tostring(job or '?'):upper()
    if icon_fn then
        local ok, tex = pcall(icon_fn, job)
        if ok and tex and g.Image then
            local okI = pcall(g.Image, tex, { size, size })
            if okI then return true end
        end
    end
    -- no icon (the host has none): a small box in the role colour with the job letters
    local x, y
    if g.GetCursorScreenPos then
        local a, b = g.GetCursorScreenPos()
        if type(a) == 'table' then x, y = a[1] or a.x, a[2] or a.y else x, y = a, b end
    end
    if g.Dummy then g.Dummy({ size, size }) end
    local drew = false
    if x and y and g.GetWindowDrawList and g.ColorConvertFloat4ToU32 then
        drew = pcall(function()
            local d = g.GetWindowDrawList()
            local fill = tint or theme.button
            d:AddRectFilled({ x, y }, { x + size, y + size }, u32(g, fill), 4)
            d:AddRect({ x, y }, { x + size, y + size }, u32(g, theme.border), 4)
            d:AddText({ x + size * 0.14, y + size * 0.28 }, u32(g, theme.gold), job)
        end)
    end
    if not drew and g.Text then g.Text(job) end
    return false
end

return M
