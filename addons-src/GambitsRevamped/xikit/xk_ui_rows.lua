--[[
xk_ui_rows.lua (xikit): the rows of the right pane of the product's main window. A setting row is a bar 32 px high you press: a number in the muted
colour, the label, and at the right the state word (ON in the ok colour, OFF muted, or a word for a mix). Moved from the main window's own code
(its General list), with three more row kinds built on the same bar for windows that have more than switches.

  R.toggle_rows(U, theme, items, o)      items = { { key, label, state = 'on' | 'off' | 'mixed', tip, word = text | nil, chip = 'pending' | 'saved' | 'error' | nil,
                                                    disabled = bool, refresh = fn() -> state, word, chip (called after a press, so this very frame shows the new value) }, ... }
                                         o = { id_prefix = 'gr-gen-', bar_id = '##row', fit = false (true: the label is cut to fit before the state word), first = 1, busy = fn() -> bool, mixed_word = 'SOME', on_click = fn(item, isOn) }
  R.combo_row(U, theme, o)               o = { number, label, tip, value, values, labelOf, tipOf, id, width = 170, chip, disabled, note = text | nil }
                                         -> the picked value or nil. The bar is a look only (nothing to press); the combo sits at the right.
                                         A disabled row has no picker: the current value is drawn muted where the combo was, and the tip (the reason) is on its hover.
  R.info_row(U, theme, o)                o = { number, label, value, tip }: the bar look, no press, the value in the secondary colour
  R.pill_flow(U, theme, o)               o = { label | nil, pills = { { id, label, chosen = bool, go = bool, tip, w = px | nil } } } -> the id pressed or nil. Pills wrap.
  R.chip(U, theme, kind)                 [Pending] / [Saved] / [Error] right after the last thing drawn
Every row is inside its own PushID with its PopID; a failing row is re-raised after the pop.
]]

local M = { VERSION = 1 }

local CHIP = { pending = { 'Pending', 'gold' }, saved = { 'Saved', 'ok' }, error = { 'Error', 'bad' } }

function M.chip(U, t, kind)
    local c = CHIP[kind]
    if not c then return end
    U.colored(t[c[2]] or t.gold, '[' .. c[1] .. ']')
end

-- the text cut to `px` in `color`; a cut text carries its full text in the tooltip of the line (nothing is hidden for good)
local function cut_text(U, color, full, px)
    full = tostring(full or '')
    local text = U.fit_px(full, px)
    U.colored(color, text)
    if text ~= full then U.tooltip(full) end
end

local function chip_text(kind)
    local c = CHIP[kind]
    return c and ('[' .. c[1] .. ']') or ''
end

function M.toggle_rows(U, t, items, o)
    local g = U.imgui()
    local s = U.s
    o = o or {}
    local rowH = s(32)
    for i, b in ipairs(items) do
        g.PushID((o.id_prefix or 'row-') .. tostring(b.key))
        U.scoped(nil, function() g.PopID() end, function()
            local x0, y0 = g.GetCursorPosX(), g.GetCursorPosY()
            local isOn = b.state ~= 'off'
            if U.bar(o.bar_id or '##row', isOn, rowH) and not (o.busy and o.busy()) and not b.disabled then
                if o.on_click then o.on_click(b, isOn) end
                -- the press changed the model: the state word and the chip drawn below in this same frame say so
                if b.refresh then
                    b.state, b.word, b.chip = b.refresh()
                    isOn = b.state ~= 'off'
                end
            end
            U.tooltip(b.tip)
            g.SetCursorPos({ x0 + s(10), y0 + s(8) })
            U.colored(t.muted, string.format('%d', (o.first or 1) + i - 1))
            g.SetCursorPos({ x0 + s(40), y0 + s(8) })
            local wordX
            local label = b.label
            -- a chip (Pending, Saved, Error) sits left of the state word, so nothing is ever drawn past the right edge
            local chipX
            if b.chip or o.fit then
                wordX = math.max(s(300), U.available() - s(110))
                local limit = wordX - s(12)
                if b.chip then
                    chipX = wordX - U.text_w(chip_text(b.chip)) - s(10)
                    limit = chipX - s(8)
                end
                if o.fit then
                    cut_text(U, isOn and t.text or t.muted, label, math.max(s(60), limit - s(40)))
                    label = nil
                end
            end
            if label then U.colored(isOn and t.text or t.muted, label) end
            if chipX then
                g.SetCursorPos({ x0 + chipX, y0 + s(8) })
                M.chip(U, t, b.chip)
            end
            g.SetCursorPos({ x0 + (wordX or math.max(s(300), U.available() - s(110))), y0 + s(8) })
            local word = b.word or (b.state == 'mixed' and (o.mixed_word or 'SOME') or (isOn and 'ON' or 'OFF'))
            U.colored(isOn and (t.ok or t.gold) or t.muted, word)
            g.SetCursorPos({ x0, y0 + rowH })
            g.Dummy({ 1, s(4) })
        end)
    end
end

function M.info_row(U, t, o)
    local g = U.imgui()
    local s = U.s
    local rowH = s(32)
    g.PushID('info-' .. tostring(o.label))
    U.scoped(nil, function() g.PopID() end, function()
        local x0, y0 = g.GetCursorPosX(), g.GetCursorPosY()
        U.bar('##info', false, rowH)
        U.tooltip(o.tip)
        g.SetCursorPos({ x0 + s(10), y0 + s(8) })
        U.colored(t.muted, string.format('%d', o.number or 0))
        g.SetCursorPos({ x0 + s(40), y0 + s(8) })
        local avail = U.available()
        local vw = U.text_w(tostring(o.value or ''))
        local valX = math.max(s(150), math.min(math.max(s(300), avail - s(180)), avail - vw - s(12)))
        cut_text(U, t.text, o.label, math.max(s(40), valX - s(52)))
        g.SetCursorPos({ x0 + valX, y0 + s(8) })
        cut_text(U, t.secondary, o.value, math.max(s(40), avail - valX - s(8)))
        g.SetCursorPos({ x0, y0 + rowH })
        g.Dummy({ 1, s(4) })
    end)
end

-- a row with a drop-down at the right: the bar is a look only (nothing to press), the combo sits on it.
-- o.on_pick(value) runs the moment a choice is made and o.refresh() -> chip answers what the chip says then, so the frame of the click already shows it.
-- a disabled row has no picker at all: the current value stands there as muted text and the reason (o.tip) is on its hover, so the player sees
-- what the setting is and why it cannot be changed (a picker that opens and then ignores the choice only says "something is wrong").
function M.combo_row(U, t, o)
    local g = U.imgui()
    local s = U.s
    local rowH = s(32)
    local picked
    g.PushID('combo-' .. tostring(o.id))
    U.scoped(nil, function() g.PopID() end, function()
        local x0, y0 = g.GetCursorPosX(), g.GetCursorPosY()
        local avail = U.available()
        U.bar('##combo', false, rowH)
        U.tooltip(o.tip)
        g.SetCursorPos({ x0 + s(10), y0 + s(8) })
        U.colored(t.muted, string.format('%d', o.number or 0))
        g.SetCursorPos({ x0 + s(40), y0 + s(8) })
        -- the control: as wide as asked, narrower when the pane is narrow, always inside the pane
        local cw = math.min(s(o.width or 170), math.max(s(90), avail - s(220)))
        local cx = math.max(s(150), math.min(math.max(s(300), avail - s(180)), avail - cw - s(6)))
        local chipW = U.text_w('[Pending]') + s(10)
        local after = cx + cw + chipW <= avail          -- the chip sits right behind the control when it fits, else in front of it
        local labelRoom = cx - ((o.chip and not after) and chipW or 0) - s(40) - s(10)
        local full = tostring(o.label)
        local label = U.fit_px(full, math.max(s(40), labelRoom))
        U.colored(o.disabled and t.muted or t.text, label)
        if label ~= full then U.tooltip(full) end
        if o.note and labelRoom - U.text_w(label) > s(60) then
            g.SameLine(0, s(8))
            cut_text(U, t.secondary, o.note, math.max(s(30), labelRoom - U.text_w(label) - s(8)))
        end
        g.SetCursorPos({ x0 + cx, y0 + s(3) })
        U.width(cw)
        local pick
        if o.disabled then
            -- no picker: the value stands where the control was, muted, with the reason on its hover
            local name
            if o.value == nil then
                name = '(none)'              -- no value at all: the picker showed '(none)' for it too
            else
                name = o.labelOf and o.labelOf(o.value) or tostring(o.value)
                if name == nil or name == '' then
                    -- a labelOf that holds nothing for this value: the raw value is shown, never a blank
                    name = tostring(o.value)
                end
            end
            name = tostring(name)
            g.SetCursorPos({ x0 + cx, y0 + s(8) })
            local text = U.fit_px(name, cw)
            U.colored(t.muted, text)
            if text ~= name then U.tooltip(name) end
            U.tooltip(o.tip)   -- the reason comes last: it is the one the player must read
        else
            pick = U.combo('##' .. tostring(o.id), o.value, o.values, o.labelOf, o.tipOf)
        end
        local chip = o.chip
        if pick ~= nil and pick ~= o.value and not o.disabled then
            picked = pick
            if o.on_pick then o.on_pick(pick) end
            if o.refresh then chip = o.refresh() end
        end
        if chip then
            g.SetCursorPos({ x0 + (after and (cx + cw + s(8)) or (cx - chipW)), y0 + s(8) })
            M.chip(U, t, chip)
        end
        g.SetCursorPos({ x0, y0 + rowH })
        g.Dummy({ 1, s(4) })
    end)
    return picked
end

-- pills in a flow: each as wide as its text plus 28 px (at least min_w), the chosen ones lit, the go ones gold; the next one wraps to a new line when it does not fit
function M.pill_flow(U, t, o)
    local s = U.s
    local picked
    if o.label then
        U.colored(t.secondary, o.label)
    end
    for i, p in ipairs(o.pills) do
        local bw = p.w and s(p.w) or math.max(s(o.min_w or 60), math.ceil(U.text_w(p.label)) + s(28))
        if i > 1 then U.same_if_fits(bw) end
        local list = {}
        if p.go then
            list = { { 'ImGuiCol_Button', t.goGold }, { 'ImGuiCol_Text', t.goText } }
        elseif p.chosen then
            list = { { 'ImGuiCol_Button', t.tabSel } }
        end
        U.with_colors(list, function()
            if U.button(p.label .. '##' .. tostring(p.id), bw) and not p.disabled then picked = p.id end
        end)
        U.tooltip(p.tip)
    end
    return picked
end

return M
