--[[
gr_mategear.lua: the Gear tab of a Squads mate in the Gambits window. A thin file: the view itself is the SHARED kit component
(xikit/xk_gear_view.lua, the same one the Squads window shows), here with this window's theme, spacing and scale.

  * the numbers, the pieces she can wear and the equipping come from the Squads server over the xikit transport (the hidden chat packet or the
    channel packet, never typed), one line at a time in a queue of its own, only while this tab is open and never faster than the transport allows
  * the saved sets and the gear history of a mate are a small file of this add-on's settings folder (gear_sets.txt)
  * the answers (`squadpanel:gv|...` machine lines) are handed here by the entry file before anything hides them
  * Squads writes the stats and the gear into the notes folder; Gambits reads them there and keeps the logic of which set to wear and when
    (Gear Gambits). This tab only equips what the player picked, and puts the mate's Squads Gear on Off so Auto does not undo it.

Nothing here moves, faces, targets or engages; nothing is sent on a timer.
]]

local M = { VERSION = 1 }

local D = {}
local ST = { view = nil, queue = nil, widgets = nil, icons = nil, sent = 0, card = {} }
M._ST = ST

-- every mate gear file lives in the Gear Gambits folder, gear/ (the server writes there too)
local function folder() return (D.root and D.root() or '') .. 'gear/' end

function M.init(deps)
    D = deps or {}
    ST.view, ST.queue, ST.widgets, ST.icons = nil, nil, nil, nil
    local root = D.root and D.root() or ''
    if root == '' then return end
    pcall(function()
        if ashita and ashita.fs and ashita.fs.create_directory then ashita.fs.create_directory(root .. 'gear') end
    end)
    -- saved sets from before the folder move are copied over once; the old file is left where it was
    pcall(function()
        local there = io.open(root .. 'gear/gear_sets.txt', 'rb')
        if there then there:close() return end
        local old = io.open(root .. 'gear_sets.txt', 'rb')
        if not old then return end
        local text = old:read('*a')
        old:close()
        local new = io.open(root .. 'gear/gear_sets.txt', 'wb')
        if new then new:write(text) new:close() end
    end)
end

local function req(name)
    local ok, mod = pcall(require, 'xikit.' .. name)
    if ok and type(mod) == 'table' then return mod end
    if D.addon_path then
        local ok2, mod2 = pcall(dofile, D.addon_path .. 'xikit/' .. name .. '.lua')
        if ok2 and type(mod2) == 'table' then return mod2 end
    end
    return nil
end

local function read(path)
    local f = io.open(path, 'rb')
    if not f then return nil end
    local text = f:read('*a')
    f:close()
    return text
end
local function write(path, text)
    local f = io.open(path, 'wb')
    if not f then return false end
    f:write(text)
    f:close()
    return true
end

local function settings() return D.settings and D.settings() or {} end

-- the controller, made on first use (the window exists then)
local function ensure()
    if ST.view then return ST.view end
    local Ed = D.editor
    local g = Ed and Ed.ui and Ed.ui.imgui and Ed.ui.imgui() or nil
    if not g then return nil end
    local Kit = { Wid = req('xk_ui_widgets'), Dens = req('xk_ui_dens'), Wipe = req('xk_wipe'), Model = req('xk_gear_model'), View = req('xk_gear_view'),
        Panel = req('xk_panel'), Icons = req('xk_item_icons') }
    for _, v in pairs(Kit) do if v == nil then return nil end end
    local function scale() return (settings().scale or 100) / 100 end
    -- the gear view geometry (slot boxes, rows, gaps) is drawn 25% larger than the window scale: the boxes were small to read
    local GEAR_BOX = 1.25
    local function gscale() return scale() * GEAR_BOX end
    ST.widgets = Kit.Wid.new({ imgui = g, theme = function() return Ed.theme end, dens = function() return Ed.density() end, scale = scale, hover = function() end })
    -- the server takes a chat line every 0.2 s (settings/network.lua): 0.4 s keeps clear of it. The menus keep their own slower pace
    ST.queue = Kit.Panel.queue(M.GAP)
    ST.icons = Kit.Icons.new({ load = D.item_icon })
    local root = D.root and D.root() or ''
    local PK = req('xk_gear_probe')      -- the flicker probe (/gambit gear debug): optional
    ST.view = Kit.View.new({
        probe = PK and PK.shared() or nil,
        Model = Kit.Model, Wipe = Kit.Wipe, Dens = Kit.Dens, imgui = g, W = ST.widgets,
        theme = function() return Ed.theme end,
        dens = function() return Ed.density() end,
        scale = gscale,
        send = function(text) return ST.queue.add(text) end,
        now = D.now,
        reduce = function() return settings().reduce_motion == true end,
        icon = function(id) return ST.icons.icon(id) end,
        fs = { read = read, write = write },
        path = root .. 'gear/gear_sets.txt',
        mate = function() return ST.card end,
        stamp = function() return os.date and os.date('%Y-%m-%d %H:%M') or '' end,
        on_back = function() if Ed._S then Ed._S.tab = 'gambits' end end,
    })
    return ST.view
end

function M.available() return ensure() ~= nil end

-- one line of the server: `squadpanel:gv|...` (colour codes and a time stamp are already gone when the entry file hands it over)
function M.feed(line)
    local payload = tostring(line or ''):match('^squadpanel:(gv|.*)$')
    if not payload then return false end
    local v = ensure()
    if not v then return true end
    v.feed(payload)
    -- a whole answer is in: the server has rewritten her file, so the picker lists are read from it (no request per slot)
    local slot = tonumber(payload:match('^gv|(%d+)|end'))
    if slot and ST.card.name then M.preload_lists(v, slot, ST.card.name) end
    return true
end

-- one queued line out, when the transport may carry one
function M.pump()
    if not ST.queue then return end
    local text = ST.queue.tick(D.now(), D.can_send == nil or D.can_send())
    if text and D.send_raw then
        if D.send_raw(text) then ST.sent = ST.sent + 1 end
    end
end

M.GAP = 0.4

-- the server writes each mate's whole answer to a file next to the settings (gown_gearview.lua): show it at once, the live
-- answer replaces it when it arrives. The slot number is the one she has now.
function M.preload_lists(v, slot, name) return M.preload(v, slot, name, true) end

-- the shared bag layer (gr_gearbag.lua): optional, the tab works without it
local function gearbag()
    if ST.bag ~= nil then return ST.bag or nil end
    local ok, mod = pcall(require, 'gr_gearbag')
    if (not ok or type(mod) ~= 'table') and D.addon_path then ok, mod = pcall(dofile, D.addon_path .. 'gr_gearbag.lua') end
    ST.bag = (ok and type(mod) == 'table') and mod or false
    return ST.bag or nil
end

-- lists (and, with no file of her own, her card and worn gear) from the shared bag. Returns true when the bag had her.
function M.from_bag(v, slot, name, need_card)
    local B = gearbag()
    local text = B and read(folder() .. 'gear_bag.txt') or nil
    if not text then return false end
    local bag = B.parse(text)
    if not bag.mates[name] then return false end
    if need_card then
        for _, line in ipairs(B.card_lines(bag, name, slot)) do v.feed(line) end
    end
    local m = v.model.mate(slot)
    local lines = B.list_lines(bag, name, slot, m.mainLevel)
    if #lines == 0 then return false end
    for e = 0, 15 do m.items[e] = nil end
    for _, line in ipairs(lines) do v.feed(line) end
    for _, box in pairs(m.items) do box.file = true end
    return true
end

function M.preload(v, slot, name, lists_only)
    local text = read(folder() .. 'gear_live_' .. tostring(name or ''):gsub('[^%w]', '_') .. '.txt')
    if not text then return M.from_bag(v, slot, name, not lists_only) end
    for line in text:gmatch('[^\r\n]+') do
        local payload = line:gsub('^gv|%d+|', 'gv|' .. slot .. '|')
        local kind = payload:match('^gv|%d+|(%a+)')
        if not lists_only or kind == 'it' or kind == 'ite' then v.feed(payload) end
    end
    -- the picker lists came from the file: the tab does not ask the server for them again
    local m = v.model and v.model.mate(slot)
    for _, box in pairs(m and m.items or {}) do box.file = true end
    M.from_bag(v, slot, name, false)      -- the bag is the fresher list
    return true
end

-- ---------------------------------------------------------------- gear orders: /gambit order <mate|party> gear ...
-- kept as `ord|` lines of gear/gear_sets.txt (gr_mateorders.lua; the server reads them with the sets). Separate from your own Gear Gambits.
function M.orders_mod()
    if ST.orders ~= nil then return ST.orders or nil end
    local ok, mod = pcall(require, 'gr_mateorders')
    if (not ok or type(mod) ~= 'table') and D.addon_path then ok, mod = pcall(dofile, D.addon_path .. 'gr_mateorders.lua') end
    ST.orders = (ok and type(mod) == 'table') and mod or false
    return ST.orders or nil
end
function M.orders_text() return read(folder() .. 'gear_sets.txt') or '' end
-- change the file: fn(text) -> new text. Returns true when written.
function M.orders_edit(fn)
    local text = M.orders_text()
    local new = fn(text)
    if type(new) ~= 'string' then return false end
    ST.stripAt = nil
    if new == text then return true end
    return write(folder() .. 'gear_sets.txt', new)
end

-- the Orders strip at the top of her tab: Her / Party (the winning order bright, one her own order overrides muted), Alliance not built yet
function M.draw_orders(mate)
    local Mo, W = M.orders_mod(), ST.widgets
    if not Mo or not W or not mate or not mate.name then return false end
    local t = D.now and D.now() or 0
    if not ST.stripAt or ST.stripFor ~= mate.name or t - ST.stripAt > 2 then
        ST.strip, ST.stripAt, ST.stripFor = Mo.strip(M.orders_text(), mate.name), t, mate.name
    end
    for _, row in ipairs(ST.strip or {}) do
        W.label(row.label)
        if W.tip and row.tip then W.tip(row.tip) end
        W.same()
        if #row.items == 0 then
            W.muted('none')
        else
            for i, it in ipairs(row.items) do
                if i > 1 then W.same() end
                if it.wins then W.text(it.text) else W.muted(it.text) end
            end
            W.same()
            local id = 'mg_ord_clear_' .. row.scope
            if W.pill('Clear', id, nil, nil, row.scope == 'mate' and ('Clears the gear orders of ' .. mate.name .. ' only.')
                    or 'Clears the party gear orders (every mate of yours).') then
                M.orders_edit(function(text) return (Mo.clear(text, row.scope, mate.name)) end)
                if D.gear_send then pcall(D.gear_send, row.scope == 'party' and 'party' or mate.slot) end
            end
        end
    end
    W.coming_soon('Alliance', 'Alliance gear orders come with alliances (not built yet).')
    W.note('Orders: /gambit order ' .. mate.name .. ' gear <moment|mode> <set|value> (or party). A set she does not have is skipped.')
    return true
end

-- the Gear tab of a mate (slot 0 is your own character: not here). Returns true when drawn.
function M.draw(mate)
    mate = type(mate) == 'table' and mate or {}
    local slot = tonumber(mate.slot)
    if not slot or slot == 0 then return false end
    local v = ensure()
    if not v then return false end
    ST.card = { name = mate.name, main = mate.job and tostring(mate.job):upper() or '?', mainLevel = tonumber(mate.lvl or mate.level) or 0 }
    ST.icons.begin_frame()
    if not v.shown() or v.slot ~= slot then
        v.open(slot)
        M.preload(v, slot, mate.name)
    end
    v.frame(function() end)
    M.pump()
    local W = ST.widgets
    local on = settings().reduce_motion == true
    W.label('Reduce motion')
    local pick = W.radio('mg_reduce', on and 'on' or 'off', W.ON_OFF, { tip = 'On: the gear view appears at once, without the short wipe.' })
    if pick and D.set_reduce then
        D.set_reduce(pick == 'on')
        -- the answer is drawn below the radio in the frame of the press (the radio itself was drawn before the press)
        ST.reduceSaid = pick == 'on' and 'Reduce motion is on: the gear view appears at once.' or 'Reduce motion is off: the gear view wipes in.'
    end
    if ST.reduceSaid then W.muted(ST.reduceSaid) end
    -- her gear orders and the party's, under the view (the shared view above is not changed)
    if W.rule then W.rule() end
    pcall(M.draw_orders, { name = mate.name, slot = slot })
    return true
end

return M
