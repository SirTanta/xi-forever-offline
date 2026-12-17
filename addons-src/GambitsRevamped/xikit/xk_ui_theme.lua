--[[
xk_ui_theme.lua: the themes of xikit (shared by both addons): the four built in palettes, data-only theme files, set and register.
The colours of FFXIPort 1.2.0 (ffxiport/ui/theme.lua, Copyright (C) 2026 wildthing, GPL-3.0-only; the same author's palettes, reused here,
value for value, with its rounding and frame border). A theme is { window, panel, header, button, border, text, gold, tabSel, rowSel, muted,
secondary, goGold, goText, ok, bad, dot, title, titleActive, target, action, cursor, ally, foe, idle, rounding, frameBorder, windowBorder }.

  T.THEMES, T.THEME_ORDER, T.THEME_NAMES      the registry (built in names: ffxii, classic, squad, crimson; imported ones are custom_<name>)
  T.theme, T.themeName                         the current theme
  T.set_theme(name)  T.theme_from_table(t)  T.register_theme(name, theme)  T.read_theme_file(path)  T.load_dir(dir, names)
]]

local T = { VERSION = 1 }

local function rgba(r, g, b, a)
    return { r, g, b, a or 1.0 }
end

local function times(c, f)
    return { math.min(c[1] * f, 1.0), math.min(c[2] * f, 1.0), math.min(c[3] * f, 1.0), c[4] }
end

T.THEMES = {
    ffxii = {
        -- the look of the FFXII menu screens: near-black scene, black description strip, blue ally bars, salmon foe bars, silver rules,
        -- gold for the chosen entry
        window = rgba(0.035, 0.042, 0.055, 0.95), panel = rgba(0.020, 0.024, 0.032, 0.60), header = rgba(0.020, 0.024, 0.032),
        button = rgba(0.150, 0.190, 0.290), border = rgba(0.700, 0.730, 0.800, 0.70), text = rgba(0.975, 0.980, 1.000),
        gold = rgba(0.985, 0.860, 0.450), tabSel = rgba(0.240, 0.380, 0.640), rowSel = rgba(0.240, 0.420, 0.760, 0.70),
        muted = rgba(0.520, 0.540, 0.600), secondary = rgba(0.760, 0.800, 0.880), goGold = rgba(0.930, 0.780, 0.320),
        goText = rgba(0.050, 0.045, 0.040), ok = rgba(0.700, 0.900, 0.420), bad = rgba(1.000, 0.520, 0.480),
        dot = rgba(0.985, 0.860, 0.450), title = rgba(0.010, 0.012, 0.018), titleActive = rgba(0.020, 0.024, 0.034),
        target = rgba(0.640, 0.900, 1.000), action = rgba(0.985, 0.860, 0.450), cursor = rgba(1.000, 0.940, 0.640),
        ally = rgba(0.250, 0.470, 0.820), foe = rgba(0.700, 0.380, 0.360), idle = rgba(0.150, 0.150, 0.175),
        rounding = { window = 0, child = 3, frame = 3, tab = 3 }, frameBorder = 1, windowBorder = 1, ffxii = true,
    },
    classic = {
        window = rgba(0.105, 0.095, 0.082), panel = rgba(0.105, 0.095, 0.082), header = rgba(0.23, 0.18, 0.10),
        button = rgba(0.24, 0.19, 0.10), border = times(rgba(0.23, 0.18, 0.10), 1.25), text = rgba(0.91, 0.89, 0.80),
        gold = rgba(0.82, 0.63, 0.22), tabSel = rgba(0.53, 0.42, 0.09), rowSel = rgba(0.53, 0.42, 0.09),
        muted = rgba(0.541, 0.507, 0.419), secondary = rgba(0.64, 0.60, 0.50), goGold = rgba(0.82, 0.62, 0.10),
        goText = rgba(0.10, 0.08, 0.05), ok = rgba(0.55, 0.80, 0.45), bad = rgba(0.90, 0.35, 0.30), dot = rgba(0.86, 0.67, 0.22),
    },
    squad = {
        window = rgba(0.067, 0.075, 0.106), panel = rgba(0.110, 0.118, 0.161), header = rgba(0.150, 0.165, 0.220),
        button = rgba(0.169, 0.188, 0.255), border = rgba(0.300, 0.320, 0.400, 0.55), text = rgba(0.902, 0.922, 0.949),
        gold = rgba(0.890, 0.741, 0.400), tabSel = rgba(0.600, 0.470, 0.190), rowSel = rgba(0.215, 0.255, 0.360),
        muted = rgba(0.498, 0.529, 0.590), secondary = rgba(0.580, 0.612, 0.678), goGold = rgba(0.780, 0.620, 0.260),
        goText = rgba(0.075, 0.075, 0.095), ok = rgba(0.450, 0.780, 0.500), bad = rgba(0.900, 0.420, 0.400),
        dot = rgba(0.360, 0.560, 0.880), title = rgba(0.080, 0.090, 0.125), titleActive = rgba(0.110, 0.125, 0.175),
        rounding = { window = 6, child = 5, frame = 4, tab = 4 }, frameBorder = 1,
    },
    crimson = {
        window = rgba(0.090, 0.068, 0.074), panel = rgba(0.125, 0.090, 0.100), header = rgba(0.215, 0.110, 0.130),
        button = rgba(0.285, 0.130, 0.155), border = rgba(0.420, 0.220, 0.250, 0.60), text = rgba(0.930, 0.895, 0.885),
        gold = rgba(0.900, 0.620, 0.580), tabSel = rgba(0.500, 0.165, 0.205), rowSel = rgba(0.360, 0.140, 0.175),
        muted = rgba(0.580, 0.490, 0.498), secondary = rgba(0.700, 0.610, 0.610), goGold = rgba(0.640, 0.215, 0.255),
        goText = rgba(0.985, 0.935, 0.925), ok = rgba(0.560, 0.800, 0.520), bad = rgba(0.990, 0.520, 0.440),
        dot = rgba(0.820, 0.270, 0.370), title = rgba(0.250, 0.085, 0.105), titleActive = rgba(0.340, 0.115, 0.140),
        rounding = { window = 6, child = 5, frame = 4, tab = 4 }, frameBorder = 1,
    },
}
-- the FFXII-only colours (row bars, portrait, cursor) for the other themes, from each theme's own palette: a theme without them
-- made every times(t.ally) / u32(t.foe) call fail on Classic, Squad and Crimson
for _, th in pairs(T.THEMES) do
    th.ally, th.foe, th.idle = th.ally or th.tabSel, th.foe or th.bad, th.idle or th.header
    th.target, th.action, th.cursor = th.target or th.secondary, th.action or th.gold, th.cursor or th.gold
end
T.THEME_ORDER = { 'ffxii', 'classic', 'squad', 'crimson' }
T.THEME_NAMES = { ffxii = 'FFXII', classic = 'Classic', squad = 'Squad', crimson = 'Crimson' }
T.theme, T.themeName = T.THEMES.classic, 'classic'
T.THEME_NAME_MAX = 24
T.times = times

-- selects a theme by name (anything unknown: Classic); returns the name used
function T.set_theme(name)
    if name and not T.THEMES[name] and tostring(name):match('^custom_') then
        T.pendingTheme = name -- an imported theme: applied once the theme files are read
    end
    name = T.THEMES[name or ''] and name or 'classic'
    T.theme, T.themeName = T.THEMES[name], name
    return name
end

-- the theme table from plain data, or nil, reason. Every colour must be 3-4 numbers; unknown keys are ignored and missing ones come
-- from the FFXII theme, so a half-finished file still gives a usable theme.
function T.theme_from_table(t)
    if type(t) ~= 'table' or t.format ~= 'xifo-theme' or type(t.colors) ~= 'table' then
        return nil, 'this file is not a theme'
    end
    local base = T.THEMES.ffxii
    local out = {}
    for key, value in pairs(base) do
        if type(value) == 'table' and key ~= 'rounding' then
            local c = t.colors[key]
            if c ~= nil then
                if type(c) ~= 'table' or #c < 3 or #c > 4 then return nil, 'colour "' .. key .. '" must be 3 or 4 numbers' end
                local list = {}
                for i = 1, #c do
                    local n = tonumber(c[i])
                    if n == nil then return nil, 'colour "' .. key .. '" has a value that is not a number' end
                    list[i] = math.max(0, math.min(1, n))
                end
                list[4] = list[4] or 1.0
                out[key] = list
            else
                out[key] = { value[1], value[2], value[3], value[4] }
            end
        end
    end
    local r = type(t.rounding) == 'table' and t.rounding or {}
    out.rounding = {}
    for key, value in pairs(base.rounding) do out.rounding[key] = math.max(0, math.min(12, tonumber(r[key]) or value)) end
    out.frameBorder = math.max(0, math.min(3, tonumber(t.frameBorder) or base.frameBorder or 1))
    out.windowBorder = math.max(0, math.min(3, tonumber(t.windowBorder) or base.windowBorder or 1))
    out.ffxii = t.ffxii == true
    return out
end

-- registers an imported theme under "custom_<name>" and returns its key
function T.register_theme(name, theme)
    local clean = tostring(name or 'Imported'):gsub('[^%w %-]', ''):sub(1, T.THEME_NAME_MAX)
    if clean == '' then clean = 'Imported' end
    local key = 'custom_' .. clean:lower():gsub('[^%w]+', '_'):sub(1, T.THEME_NAME_MAX)
    if not T.THEMES[key] then T.THEME_ORDER[#T.THEME_ORDER + 1] = key end
    T.THEMES[key] = theme
    T.THEME_NAMES[key] = clean
    return key
end

function T.read_theme_file(path)
    local chunk, err = loadfile(path)
    if not chunk then return nil, 'the file could not be read: ' .. tostring(err):sub(1, 80) end
    if setfenv then setfenv(chunk, {}) end
    local ok, t = pcall(chunk)
    if not ok then return nil, 'the file is not plain data' end
    local theme, why = T.theme_from_table(t)
    if not theme then return nil, why end
    return theme, t.name
end

-- the themes that ship with the addon (<dir>/<Name>-theme.lua), registered in the order given
T.BUNDLED = { 'Archades', 'Bhujerba', 'Nabudis', 'Rabanastre' }
function T.load_bundled(dir, names)
    dir = tostring(dir or '')
    if dir ~= '' and not dir:match('[/\\]$') then dir = dir .. '/' end
    for _, name in ipairs(names or T.BUNDLED) do
        local theme, label = T.read_theme_file(dir .. name .. '-theme.lua')
        if theme then T.register_theme(label or name, theme) end
    end
    if T.pendingTheme and T.THEMES[T.pendingTheme] then T.set_theme(T.pendingTheme) end
end

return T
