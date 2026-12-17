--[[
xk_ui_font.lua (xikit): the window font of the product's main window, loaded the same way by every addon that wants the same look: a readable font
with the FFXII feel, 21 px. The first file found of FFXII.ttf (in an addon folder), then Candara, Trebuchet MS, Segoe UI and Tahoma from the Windows fonts
folder. Ashita only allows loading fonts at start, so all of it happens once, in the load event.

  F.load(g, { exists = fn(path) -> bool, dirs = { 'C:/.../addons/MyAddon/', ... }, windir = 'C:\\Windows\\Fonts\\' (optional),
              extra = { 'full path of a runic font', ... } | nil (loaded only when `wanted_extra` is true), wanted_extra = bool }) -> fonts
        fonts = { readable = font, readableName = 'candara.ttf', extra = font | nil }
  F.choose(fonts, mode) -> font | nil, kind     mode 'auto' | 'default' | 'extra'; kind 'default' | 'extra' | 'readable' | 'no_extra' | 'none'
  F.PX = 21
The font is an object the binding returns from AddFontFromFileTTF; PushFont(font, px) takes it as it is.
]]

local M = { VERSION = 1, PX = 21 }

M.CANDIDATES = { 'candara.ttf', 'trebuc.ttf', 'segoeui.ttf', 'tahoma.ttf' }

local function try(g, exists, path)
    if not (g and g.AddFontFromFileTTF and exists and exists(path)) then
        return nil
    end
    local ok, font = pcall(g.AddFontFromFileTTF, path, M.PX)
    if ok and font then
        return font
    end
    return nil
end

function M.load(g, o)
    local fonts = {}
    local win = o.windir or ((os.getenv('SystemRoot') or 'C:\\Windows') .. '\\Fonts\\')
    local paths = {}
    for _, dir in ipairs(o.dirs or {}) do paths[#paths + 1] = dir .. 'FFXII.ttf' end
    for _, name in ipairs(M.CANDIDATES) do paths[#paths + 1] = win .. name end
    for _, path in ipairs(paths) do
        local font = try(g, o.exists, path)
        if font then
            fonts.readable, fonts.readableName = font, path:match('([^\\/]+)$')
            break
        end
    end
    -- the runic font is loaded only when it is chosen (every extra font makes ImGui's font atlas bigger)
    if o.wanted_extra then
        for _, path in ipairs(o.extra or {}) do
            fonts.extra = try(g, o.exists, path)
            if fonts.extra then break end
        end
    end
    return fonts
end

function M.choose(fonts, mode)
    mode = mode or 'auto'
    local font
    if mode == 'extra' and fonts.extra then
        font = fonts.extra
    elseif mode == 'auto' and fonts.readable then
        font = fonts.readable
    end
    local kind
    if mode == 'default' then
        kind = 'default'
    elseif font and mode == 'extra' then
        kind = 'extra'
    elseif font then
        kind = 'readable'
    elseif mode == 'extra' then
        kind = 'no_extra'
    else
        kind = 'none'
    end
    return font, kind
end

return M
