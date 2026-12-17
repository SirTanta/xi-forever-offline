--[[
xk_ui_dens.lua: the three spacings of xikit (Compact, Normal, Roomy). PURE: numbers only, the caller scales them with its own scale.
UI  = what a window of one column uses: gap between rows, pill height, label width.
GEOM = the finer geometry of the Gear windows (row, gap, pad, cell, button, list row), shared with the layout tests.
]]

local D = { VERSION = 1 }

D.ORDER = { 'compact', 'normal', 'roomy' }
D.NAMES = { compact = 'Compact', normal = 'Normal', roomy = 'Roomy' }
D.UI = {
    compact = { gap = 6, pill = 26, label = 70 },
    normal = { gap = 8, pill = 28, label = 84 },
    roomy = { gap = 10, pill = 28, label = 96 },
}
D.GEOM = {
    compact = { row = 24, gap = 4, pad = 6, cell = 42, btn = 26, list = 22 },
    normal = { row = 28, gap = 6, pad = 8, cell = 48, btn = 30, list = 26 },
    roomy = { row = 32, gap = 8, pad = 10, cell = 56, btn = 32, list = 30 },
}

-- the name used (anything unknown: roomy) and its UI numbers
function D.get(name)
    local n = D.UI[name or ''] and name or 'roomy'
    return n, D.UI[n]
end

function D.geom(name)
    local n = D.GEOM[name or ''] and name or 'roomy'
    return D.GEOM[n], n
end

-- every number of a density times the window scale, rounded
function D.scaled(t, s)
    local out = {}
    for k, v in pairs(t) do out[k] = math.floor(v * (s or 1) + 0.5) end
    return out
end

return D
