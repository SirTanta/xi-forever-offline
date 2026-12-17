--[[
gr_vault_ui.lua: the "Vault changes" window (docs/design/VAULT.md section 2.2, 2.3).

A small window of its own (it never touches the main window's layout). It shows when the vault is ON: the status line, the switches (Vault, Write-back),
Sync now and Pull edits, and one card per PENDING change that the player made in Obsidian: what changes (before and after), the problems found in the note,
and the buttons. Accept is the ONLY thing that applies a change, and only a click on that button calls it (gr_vault_up.accept(key, true)).
Reject asks first ("Replace the note with the game version?"), keeps a copy of the player's version, and lets the note take the game's text.
A CONFLICT card (the game changed too) shows the game version and the note version and offers Keep game, Take note and Merge in Obsidian.

Read only for the game: drawing sends nothing. Every ImGui call is guarded; a failure here never reaches the main window.
]]

local U = require('gr_vault_up')
local C = require('gr_vault_core')
local D = require('gr_vault_down')

local UI = { open = { false }, V = nil, msg = nil, confirm = {}, scroll = false }

function UI.attach(V) UI.V = V end

local function col(theme, name, fallback)
    local c = theme and theme[name]
    return c or fallback or { 1, 1, 1, 1 }
end

local function line(g, c, text)
    if g.TextColored then g.TextColored(c, text) else g.Text(text) end
end

local function wrapped(g, c, text)
    if g.PushTextWrapPos then g.PushTextWrapPos(0) end
    line(g, c, text)
    if g.PopTextWrapPos then g.PopTextWrapPos() end
end

-- a checkbox: returns the new value when it changed, else nil
local function checkbox(g, label, value)
    if not g.Checkbox then return nil end
    local box = { value == true }
    local changed = g.Checkbox(label, box)
    if changed then return box[1] == true end
    return nil
end

local function change_text(ch)
    return U.describe(ch)
end

local function draw_item(g, theme, key, item)
    local gold, muted, bad, ok = col(theme, 'gold'), col(theme, 'muted'), col(theme, 'bad', { 1, 0.4, 0.3, 1 }), col(theme, 'ok', { 0.4, 0.9, 0.5, 1 })
    local tag = item.conflict and 'CONFLICT' or ((#item.errors > 0) and 'NEEDS FIXING' or 'PENDING')
    line(g, item.conflict and bad or gold, tag .. '  ' .. item.rel .. '  (' .. item.block .. ')')
    if item.history and item.history > 0 then line(g, muted, 'edited again ' .. item.history .. ' time(s); this is the newest version') end
    for _, e in ipairs(item.errors or {}) do
        wrapped(g, bad, (e.line and e.line > 0 and ('line ' .. e.line .. ': ') or '') .. tostring(e.text))
    end
    for _, ch in ipairs(item.changes or {}) do
        wrapped(g, ch.can and ok or muted, (ch.can and '  + ' or '  . ') .. change_text(ch) .. ((not ch.can) and ch.why and ('   [' .. tostring(ch.why) .. ']') or ''))
    end
    if item.conflict then
        wrapped(g, muted, 'The game changed since this note was written. Game version:')
        wrapped(g, col(theme, 'secondary'), tostring(item.gameText or ''):sub(1, 1200))
        wrapped(g, muted, 'Your version:')
        wrapped(g, col(theme, 'secondary'), tostring(item.noteText or ''):sub(1, 1200))
        if g.Button and g.Button('Keep game##vk' .. key) then
            local _, why = U.keep_game(key)
            UI.msg = tostring(why)
        end
        if g.SameLine then g.SameLine() end
        if g.Button and g.Button('Take note##vt' .. key) then local _, why = U.take_note(key) UI.msg = tostring(why) end
        if g.SameLine then g.SameLine() end
        if g.Button and g.Button('Merge in Obsidian##vm' .. key) then local _, why = U.merge(key) UI.msg = tostring(why) end
        return
    end
    local can, why = U.acceptable(item)
    if can then
        if g.Button and g.Button('Accept##va' .. key) then
            local _, msg = U.accept(key, true) -- the click: the only caller of accept with true
            UI.msg = tostring(msg)
        end
    else
        wrapped(g, muted, 'Accept is not possible: ' .. tostring(why))
    end
    if g.SameLine then g.SameLine() end
    if UI.confirm[key] then
        wrapped(g, gold, 'Replace the note with the game version? A copy of your version is kept.')
        if g.Button and g.Button('Yes, replace##vy' .. key) then
            local _, msg = U.reject(key, true)
            UI.msg, UI.confirm[key] = tostring(msg), nil
        end
        if g.SameLine then g.SameLine() end
        if g.Button and g.Button('Cancel##vc' .. key) then UI.confirm[key] = nil end
    elseif g.Button and g.Button('Reject##vr' .. key) then
        UI.confirm[key] = true
    end
    line(g, muted, 'file: ' .. item.rel)
end

local function draw_body(g, theme)
    local V = UI.V
    local gold, muted, bad = col(theme, 'gold'), col(theme, 'muted'), col(theme, 'bad', { 1, 0.4, 0.3, 1 })
    wrapped(g, gold, V.status())
    if V.found then line(g, muted, V.found.path) end
    local on = checkbox(g, 'Vault on (notes are written, read only for the game)##gr-vault-on', C.cfg.on)
    if on ~= nil then V.set_on(on) end
    local up = checkbox(g, 'Write-back (read my edits as pending changes)##gr-vault-up', C.cfg.up)
    if up ~= nil then V.set_up(up) end
    if g.Button and g.Button('Sync now##gr-vault-sync') then V.sync() end
    if g.SameLine then g.SameLine() end
    if g.Button and g.Button('Pull edits##gr-vault-pull') then V.pull() end
    if UI.msg then line(g, gold, UI.msg) end
    if g.Separator then g.Separator() end
    if U.count() == 0 then
        line(g, muted, 'No changes waiting. Edit a note in Obsidian; it shows here.')
    end
    for _, key in ipairs(U.order) do
        local item = U.items[key]
        if item then
            local okD, err = pcall(draw_item, g, theme, key, item)
            if not okD then line(g, bad, 'vault card: ' .. tostring(err):sub(1, 80)) end
            if g.Separator then g.Separator() end
        end
    end
    local shown = false
    for rel, n in pairs(U.notes) do
        if not shown then line(g, muted, 'Notes that could not be read:') shown = true end
        wrapped(g, bad, rel .. ': ' .. tostring(n.errors and n.errors[1] or '?'))
    end
    for rel, why in pairs(D.stale) do
        if not shown then line(g, muted, 'Notes that could not be read:') shown = true end
        wrapped(g, bad, rel .. ': ' .. tostring(why))
    end
    if D.stats.lastErr then line(g, muted, 'last write problem: ' .. tostring(D.stats.lastErr):sub(1, 90)) end
end

-- called after the main window every frame the vault is ON (or the panel was opened)
function UI.draw(g, theme)
    if not g or not g.Begin or not UI.V then return end
    -- the window shows when something waits, or when the player opened it (/gambit vault open); never otherwise
    if U.count() == 0 and not UI.open[1] and not (C.cfg.on and D.stats.lastErr) then return end
    if U.count() > 0 and not UI.open[1] and UI.autoShown ~= U.count() then UI.open[1], UI.autoShown = true, U.count() end
    if not UI.open[1] then return end
    local shown = false
    local began = pcall(function() shown = g.Begin('Vault changes##GambitsVault', UI.open) end)
    if began then
        if shown then
            local ok, err = pcall(draw_body, g, theme)
            if not ok and g.Text then g.Text('vault: ' .. tostring(err):sub(1, 90)) end
        end
        pcall(g.End)
    end
end

return UI
