--[[
xk_ui_help.lua: the help bar and tooltip registry of xikit. ONE text per control id, looked up, never typed inline in the drawing code.

  H = require('xk_ui_help').new(texts)     texts = { id = 'text or format with %s %d' }
  H.get(id [, ...])   the text (formatted when arguments follow); '' for an unknown id
  H.hover(id [, ...]) call when the mouse is over a control: the bar shows its text until the end of the frame
  H.bar()             the text the bar shows now ('' when nothing is hovered); H.end_frame() clears the hover
  H.missing(ids)      ids that have no text (the tests use it so no control is without one)
]]

local M = { VERSION = 1 }

function M.new(texts)
    local H = { T = texts or {}, cur = '' }
    function H.get(id, ...)
        local t = H.T[id]
        if t == nil then return '' end
        if select('#', ...) > 0 then
            local ok, s = pcall(string.format, t, ...)
            return ok and s or t
        end
        return t
    end
    function H.hover(id, ...) H.cur = H.get(id, ...) end
    function H.bar() return H.cur end
    function H.end_frame() H.cur = '' end
    function H.missing(ids)
        local out = {}
        for _, id in ipairs(ids or {}) do if H.T[id] == nil then out[#out + 1] = id end end
        return out
    end
    return H
end

return M
