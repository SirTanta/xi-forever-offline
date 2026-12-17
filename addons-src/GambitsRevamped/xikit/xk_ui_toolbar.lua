--[[
xk_ui_toolbar.lua (xikit): the toolbar of the product's main window: one small Options button that opens a popup holding everything that is not a
daily control, in short labelled sections (a rule, then the section's name in the muted colour). Moved from the main window's own code.

  T.draw(U, { id = 'gr', tip = text, extra = fn | nil, content = fn })    the button, the extra controls beside it, the popup (content draws inside)
  T.section(U, theme, title)                                              a labelled section of the popup
  T.ORDER                                                                 the section names both windows use, in the order both draw them (a window
                                                                          draws only the sections it has something for, never out of this order)
EndPopup runs only when BeginPopup returned true, and always then.
]]

local M = { VERSION = 1 }

-- one Options layout for every window that uses the kit: the same names in the same order (a window skips a section it has nothing for)
M.ORDER = { 'Squad', 'Bots', 'Look', 'Chat', 'Movement', 'Lists', 'Experimental', 'Debug', 'About' }

function M.section(U, t, title)
    local g = U.imgui()
    if g.Separator then g.Separator() end
    U.colored(t.muted, title)
end

function M.draw(U, o)
    local g = U.imgui()
    if U.button('Options##' .. o.id .. '-options') then
        if g.OpenPopup then g.OpenPopup('##' .. o.id .. '-optmenu') end
    end
    U.tooltip(o.tip)
    if o.extra then o.extra() end
    if g.BeginPopup and g.BeginPopup('##' .. o.id .. '-optmenu') then
        U.scoped(nil, function() g.EndPopup() end, o.content)
    end
end

return M
