--[[
xk_ask.lua (xikit): the "Ask the squad" mini window, ONE window shared by both addons. A small Ask button opens a small panel: no typing, press
Sneak, Invisible, Raise, Haste ... and the server hears the same words you could have said in party chat ("sneak me", "protect everyone").
ONE mate answers, says one line, does it.

What a press sends is exactly the line `!ask <words>`, for example `!ask sneak me` or `!ask sneak and invisible everyone`. The words are the
server's request words (core/server/party_requests_data.lua); tests/sr/test_sr_requests.py parses every line this file can build with the
server's own parser, so a changed word there cannot silently break a button here.

  Ask = require('xikit.xk_ask').new({
      name = 'Squads',                         who this addon is (the owner of the window is written to the shared file)
      path = '<install>/config/addons/xikit/ask.txt', read = function(path) -> text|nil, write = function(path, text) -> boolean,
      now = os.clock,                          one clock for the whole game process
      send = function(line) -> boolean,        the addon's own silent transport
      theme = function() -> theme,             the palette of the window look (xk_ui_theme), optional
      chrome = { push = function() -> token, pop = function(token) },   optional: the addon's whole window look (colours, spacing, font)
      scale = function() -> number, on_begin = function(imgui), report = function(name, err),
      reduce = function() -> boolean,          the player's Reduce motion: the buttons appear at once, a press only flashes
      gate = function() -> nil|string,         optional: a string (one plain line) = the addon is not ready to send for the squad: the panel draws only that line, no button,
                                               and nothing is sent (a press that still arrives is refused). nil or no gate = as always (the Squads add-on has none)
      layout = <xk_layout instance>,           optional: the windows of both addons, so the window snaps to them and remembers where it was left
      screen = function() -> { x, y, w, h },   optional: the usable screen (else ImGui's display size)
  })
  Ask.draw(imgui)   every frame        Ask.toggle()   the typed command of the addon        Ask.release()   on unload        Ask.is_open()

The two quick squad orders (Attack my target = `!squad attack`, Stop = `!squad stop`, the server's own squad commands) are drawn ONLY when the server has them:
`orders = function() -> boolean` in the environment (nil or false = no orders at all, nothing is sent). `has_target = function() -> boolean|nil` is optional:
false draws Attack my target in the muted colour, makes its tooltip say "Target a foe first.", and a press answers the same line without sending anything. `on_open = function()` is optional: called when the panel opens (the addon may
ask the server once whether it has the orders). An order has its own short wait: a Stop right after an Attack is never held back by the wait of a request.

The window: one content width (A.CONTENT_W) so every row ends on the same edge; three sections (Buffs and raise, Squad orders, Teleport) whose heading folds and
opens them. When the panel opens, and when a section opens, its buttons pop in one after another (xk_pop: about 0.2 s in all, ease-out with a slight
overshoot, instant with Reduce motion). A press flashes the button in the frame of the press. The small closed button and the panel snap to the screen edges
and to the other windows (xk_float), stay on the screen and remember where they were left (xk_layout). The panel also steps aside from any window of either
add-on it would cover (avoid_all), so it never sits on the main window of either add-on at any size. Section headings have the main windows' heading look (gold, a little air).

Both addons run their own Lua state, so the shared state is a tiny file: `v1|<owner>|<heartbeat>|<open 0/1>`. The first addon to draw owns the
window and refreshes the heartbeat; the other draws nothing, and its typed command only flips the open flag in the file (the owner picks it up
within half a second). An owner that stops (unload, crash) is replaced by the other addon once its heartbeat is 3.5 s old. With one addon loaded,
that addon is the owner. If the file cannot be written, the addon draws anyway (one window is better than none).
]]

local A = { VERSION = 2, ID = 'XikitAsk', COOLDOWN = 1.5, ORDER_COOLDOWN = 1.0, POLL = 0.5, STALE = 3.5, LAYOUT_KEY = 'ask' }

-- label shown, the words of the request, and whether the Me / Everyone choice applies to it
A.BUTTONS = {
    { label = 'Sneak', words = 'sneak', who = true, group = 'buffs' },
    { label = 'Invisible', words = 'invisible', who = true, group = 'buffs' },
    { label = 'Sneak + Invis', full = 'Sneak and Invisible', words = 'sneak and invisible', who = true, group = 'buffs' },
    { label = 'Deodorize', words = 'deodorize', who = true, group = 'buffs' },
    { label = 'Raise', words = 'raise', who = false, group = 'recovery' },
    { label = 'Haste', words = 'haste', who = true, group = 'buffs' },
    { label = 'Protect', words = 'protect', who = true, group = 'buffs' },
    { label = 'Shell', words = 'shell', who = true, group = 'buffs' },
    { label = 'Refresh', words = 'refresh', who = true, group = 'buffs' },
    { label = 'Cure', words = 'cure', who = true, group = 'recovery' },
    { label = 'Warp', words = 'warp', who = false, group = 'travel' },
    { label = 'Escape', words = 'escape', who = false, group = 'travel' },
    { label = 'Mazurka', words = 'mazurka', who = false, group = 'travel' },
}
-- the buttons of each group, in order (made once; the panel draws one section per group)
A.GROUPS = { buffs = {}, recovery = {}, travel = {} }
A.REQUEST_SECTIONS = { 'buffs', 'recovery', 'travel' }
local PREFIX = { buffs = 'b', recovery = 'r', travel = 'v' }
for _, b in ipairs(A.BUTTONS) do A.GROUPS[b.group][#A.GROUPS[b.group] + 1] = b end
-- the dev team's own squad orders (server `!squad attack` / `!squad stop`, the two buttons of the Squads menu): the line is sent as it is
A.ORDERS = {
    { label = 'Attack my target', raw = '!squad attack', shown = 'Attack my target', needs_target = true },
    { label = 'Stop', raw = '!squad stop', shown = 'Stop' },
}
-- the bot orders of Wayfarers (the server's `!wf order <word>`, handed to the dev team's own party orders): drawn ONLY while the Wayfarers add-on says it is
-- on and its server part has the orders (a small file of the shared folder, bots.txt, which that add-on keeps fresh; `env.bots` overrides it)
A.BOT_ORDERS = {
    { label = 'Follow', raw = '!wf order follow', shown = 'Bots follow' },
    { label = 'Stay', raw = '!wf order stay', shown = 'Bots stay' },
    { label = 'Attack', raw = '!wf order attack', shown = 'Bots attack my target', needs_target = true },
    { label = 'Stop', raw = '!wf order stop', shown = 'Bots stop' },
    { label = 'Release', raw = '!wf order release', shown = 'Bots released' },
}
A.BOTS_FILE = 'bots.txt'
A.TELEPORTS = {
    { label = 'Holla', words = 'teleport holla' },
    { label = 'Dem', words = 'teleport dem' },
    { label = 'Mea', words = 'teleport mea' },
    { label = 'Altep', words = 'teleport altep' },
    { label = 'Yhoat', words = 'teleport yhoat' },
    { label = 'Vahzl', words = 'teleport vahzl' },
}

-- the line a press sends; `target` is 'me' or 'all'
function A.line(button, target)
    if button.raw then
        return button.raw
    end
    local who = ''
    if button.who then
        who = target == 'all' and ' everyone' or ' me'
    end
    return '!ask ' .. button.words .. who
end

-- every line the panel can send (the test reads them)
function A.all_lines()
    local out = {}
    for _, b in ipairs(A.BUTTONS) do
        out[#out + 1] = A.line(b, 'me')
        if b.who then out[#out + 1] = A.line(b, 'all') end
    end
    for _, b in ipairs(A.TELEPORTS) do out[#out + 1] = A.line(b, 'me') end
    return out
end

-- what the hover tooltip of a button says
function A.tip(button, target, has_target)
    if button.needs_target and has_target == false then
        return 'Target a foe first.'
    end
    if button.raw == '!squad attack' then
        return 'Your squad attacks the monster you have targeted. You do not draw your weapon. Same as /say !squad attack.'
    end
    if button.raw == '!squad stop' then
        return 'Calls your squad back from that fight. Same as /say !squad stop.'
    end
    if button.raw and button.raw:match('^!wf order ') then
        if button.needs_target then return 'Every bot in your party attacks the monster you have targeted.' end
        return 'Order for every bot in your party: ' .. button.label .. '.'
    end
    if button.who then
        return 'Asks one squad mate for ' .. (button.full or button.label) .. ' on ' .. (target == 'all' and 'everyone in the party.' or 'you.')
    end
    if button.words == 'escape' then
        return 'Asks a squad mate to cast Escape. It only takes its caster, so the answer may point you to Warp or Teleport.'
    end
    if button.words == 'mazurka' then
        return 'Asks the Bard for the travel speed song (Raptor Mazurka, Chocobo Mazurka at 73) on the party.'
    end
    if button.words:match('^teleport ') then
        return 'Asks one squad mate to cast Teleport-' .. button.label .. '.'
    end
    return 'Asks one squad mate for ' .. button.label .. '.'
end

-- state: { open = false, target = 'me', lastAt = -100, shown = '', kind = nil, fold = { buffs, orders, tele: true = the section is folded } }
function A.new_state()
    return { open = false, target = 'me', lastAt = -100, shown = '', kind = nil, fold = { buffs = false, recovery = false, travel = false, orders = false, tele = false, bots = false } }
end

-- one press: sends at most one line per COOLDOWN seconds (a double click is one request, and the server holds a repeat anyway).
-- Every outcome is written to state.shown in this same call, so the line under the buttons is right in the frame of the click.
function A.press(state, send, button, now, has_target)
    local order = button.raw ~= nil
    if now - (order and (state.lastOrderAt or -100) or state.lastAt) < (order and A.ORDER_COOLDOWN or A.COOLDOWN) then
        state.shown, state.kind = order and 'One order at a time: wait a moment.' or 'One request at a time: wait a moment.', 'wait'
        return false
    end
    if button.needs_target and has_target == false then
        state.shown, state.kind = 'Target a foe first.', 'bad'
        return false
    end
    local line = A.line(button, state.target)
    local ok = send(line)
    if ok ~= false then
        if order then state.lastOrderAt = now else state.lastAt = now end
        state.shown, state.kind = button.raw and ('Sent: ' .. (button.shown or line)) or ('Asked: ' .. line:gsub('^!ask ', '')), 'ok'
        return true
    end
    state.shown, state.kind = 'Could not send that.', 'bad'
    return false
end

local function flag(name)
    return rawget(_G, name) or 0
end

local function parse(text)
    if type(text) ~= 'string' then return nil end
    local owner, beat, open = text:match('^v1|([^|]*)|([%d%.%-]+)|([01])')
    if not owner then return nil end
    return { owner = owner, beat = tonumber(beat) or 0, open = open == '1' }
end

local function theme_color(t, key)
    return t and (t[key] or t.text) or nil
end

-- the kit files this one uses (injected into each other, never required by them): through the add-on's package path, else from this file's folder.
-- A missing one only takes its feature away (no snapping, no animation): the window is still drawn.
local function sibling(name)
    local ok, mod = pcall(require, 'xikit.' .. name)
    if ok and type(mod) == 'table' then return mod end
    local src = debug and debug.getinfo and debug.getinfo(1, 'S').source or ''
    local dir = type(src) == 'string' and src:match('^@(.*[/\\])') or nil
    if dir then
        local f = loadfile(dir .. name .. '.lua')
        if f then
            local ok2, m = pcall(f)
            if ok2 and type(m) == 'table' then return m end
        end
    end
    return nil
end
local Snap, Pop, Float = sibling('xk_ui_snap'), sibling('xk_pop'), sibling('xk_float')

-- unscaled sizes in pixels: ONE content width, so every row ends on the same edge
A.CONTENT_W, A.GAP, A.ROW_H, A.HEAD_H, A.RISE, A.SLACK, A.HEAD_AIR = 292, 8, 26, 20, 5, 2, 4
A.SECTIONS = {
    buffs = { title = 'Buffs', tip = 'Click to fold or open the buffs.' },
    recovery = { title = 'Recovery', tip = 'Click to fold or open Raise and Cure.' },
    travel = { title = 'Travel', tip = 'Click to fold or open Warp, Escape and Mazurka.' },
    orders = { title = 'Squad orders', tip = 'Click to fold or open the squad orders.' },
    tele = { title = 'Teleport', tip = 'Click to fold or open the teleports.' },
    bots = { title = 'Bot orders', tip = 'Click to fold or open the bot orders.' },
}
A.DEFAULT_BUTTON = { 194, 240 }   -- the first place of the small button: in the row of the add-on buttons
A.ORDER_WEIGHTS = { 0.62, 0.38 }

-- ids and heading texts, made once
local IMID, HEAD = {}, {}
local function imid(b, prefix, i)
    local s = IMID[b]
    if not s then s = b.label .. '##' .. A.ID .. '_' .. prefix .. i IMID[b] = s end
    return s
end
for key, sec in pairs(A.SECTIONS) do
    HEAD[key] = { open = '[-] ' .. sec.title .. '###' .. A.ID .. '_h_' .. key, shut = '[+] ' .. sec.title .. '###' .. A.ID .. '_h_' .. key }
end
local ME_ID, ALL_ID = 'Me##' .. A.ID .. '_me', 'Everyone##' .. A.ID .. '_all'

function A.new(env)
    local O = { state = A.new_state() }
    local state = O.state
    local me = tostring(env.name or 'addon')
    local mine, lastWritten, lastPoll = false, nil, -100
    local fileOk = true

    local function now() return env.now() end
    local function sc(n) return math.floor(n * ((env.scale and env.scale()) or 1) + 0.5) end
    local function reduced() return env.reduce ~= nil and env.reduce() == true end

    local function put(owner, beat, open)
        if not (env.write and env.path) then fileOk = false return false end
        local ok = env.write(env.path, string.format('v1|%s|%.2f|%d', owner, beat, open and 1 or 0))
        fileOk = ok ~= false
        return fileOk
    end

    local function put_self()
        put(me, now(), state.open)
        lastWritten = state.open
    end

    local function stale(d, t)
        return d == nil or d.owner == '' or d.owner == '-' or t - d.beat > A.STALE or d.beat > t + 1
    end

    -- the owner check, at most every POLL seconds (or at once when `force`)
    local function poll(force)
        local t = now()
        if not force and t - lastPoll < A.POLL then return end
        lastPoll = t
        local d = parse(env.read and env.read(env.path))
        if d and d.owner == me then
            mine = true
            if d.open ~= lastWritten then state.open = d.open end -- the other addon's typed command flipped it
            put_self()
        elseif d and not stale(d, t) then
            mine = false
        else
            if d then state.open = d.open end -- the owner went away: its panel stays as it was
            mine = true
            put_self()
        end
        if not fileOk then mine = true end
    end

    function O.owner() poll(false) return mine end

    -- is the panel open now (whichever addon owns the window): the Squad tab's Ask button reads this to show itself selected
    function O.is_open()
        if mine then return state.open == true end
        local d = parse(env.read and env.read(env.path))
        return d ~= nil and d.open == true
    end

    -- the typed command: opens or closes the panel, whichever addon owns the window
    function O.toggle()
        poll(true)
        if mine then
            state.open = not state.open
            put_self()
            if state.open and env.on_open then pcall(env.on_open) end
            return state.open
        end
        local d = parse(env.read and env.read(env.path))
        local want = not (d and d.open)
        if d then put(d.owner, d.beat, want) end
        return want
    end

    function O.release()
        if mine then put('-', 0, state.open) end
        mine = false
        if env.layout then env.layout.clear(A.LAYOUT_KEY) end
    end

    local function set_open(v)
        state.open = v
        put_self()
        if v and env.on_open then pcall(env.on_open) end
    end

    -- ------------------------------------------------------------ the look
    -- scratch tables, handed to ImGui again and again: a frame allocates none of its own
    local POS, SIZE, PAD, PAD2, SPACE, FLASH, OVER = { 0, 0 }, { 0, 0 }, { 0, 0 }, { 0, 0 }, { 0, 0 }, { 0, 0, 0, 1 }, { 1, 1, 1, 0.3 }
    local chromeTok = { colors = 0, vars = 0, custom = false, token = nil }
    local btnTok = { colors = 0, vars = 0 }

    local function pcol(g, id, c)
        local idv = rawget(_G, id)
        if idv ~= nil and c and pcall(g.PushStyleColor, idv, c) then chromeTok.colors = chromeTok.colors + 1 end
    end
    local function pvar(g, id, v)
        local idv = rawget(_G, id)
        if idv ~= nil and v ~= nil and pcall(g.PushStyleVar, idv, v) then chromeTok.vars = chromeTok.vars + 1 end
    end

    -- the window look: the addon's own chrome when given, else the same look from the theme palette
    local function chrome_push(g)
        chromeTok.colors, chromeTok.vars, chromeTok.custom, chromeTok.token = 0, 0, false, nil
        if env.chrome and env.chrome.push then
            local ok, token = pcall(env.chrome.push)
            chromeTok.custom, chromeTok.token = true, ok and token or nil
            return chromeTok
        end
        local t = env.theme and env.theme()
        if not t or not g.PushStyleColor then return chromeTok end
        pcol(g, 'ImGuiCol_WindowBg', t.window) pcol(g, 'ImGuiCol_PopupBg', t.window) pcol(g, 'ImGuiCol_Text', t.text) pcol(g, 'ImGuiCol_Border', t.border)
        pcol(g, 'ImGuiCol_Separator', t.border) pcol(g, 'ImGuiCol_Button', t.button)
        pcol(g, 'ImGuiCol_TitleBg', t.title or t.header) pcol(g, 'ImGuiCol_TitleBgActive', t.titleActive or t.header)
        pcol(g, 'ImGuiCol_TitleBgCollapsed', t.title or t.header)
        if g.PushStyleVar then
            PAD[1], PAD[2] = sc(12), sc(12)
            PAD2[1], PAD2[2] = sc(8), sc(5)
            SPACE[1], SPACE[2] = sc(A.GAP), sc(8)
            pvar(g, 'ImGuiStyleVar_WindowPadding', PAD) pvar(g, 'ImGuiStyleVar_FramePadding', PAD2)
            pvar(g, 'ImGuiStyleVar_ItemSpacing', SPACE)
            if t.rounding then
                pvar(g, 'ImGuiStyleVar_WindowRounding', sc(t.rounding.window or 0)) pvar(g, 'ImGuiStyleVar_FrameRounding', sc(t.rounding.frame or 0))
            end
            if t.frameBorder then pvar(g, 'ImGuiStyleVar_FrameBorderSize', t.frameBorder) end
            if t.windowBorder then pvar(g, 'ImGuiStyleVar_WindowBorderSize', t.windowBorder) end
        end
        return chromeTok
    end

    local function chrome_pop(g, token)
        if token.custom then
            if token.token ~= nil and env.chrome.pop then pcall(env.chrome.pop, token.token) end
            return
        end
        if token.vars > 0 and g.PopStyleVar then g.PopStyleVar(token.vars) end
        if token.colors > 0 and g.PopStyleColor then g.PopStyleColor(token.colors) end
    end

    -- ------------------------------------------------------------ the animation
    local openGroup = Pop and Pop.new_group() or nil
    local secGroup = { buffs = Pop and Pop.new_group() or nil, recovery = Pop and Pop.new_group() or nil, travel = Pop and Pop.new_group() or nil, orders = Pop and Pop.new_group() or nil, tele = Pop and Pop.new_group() or nil, bots = Pop and Pop.new_group() or nil }
    local pressAt = {}                      -- imid -> the clock of the last press of that button
    local wasOpen = false
    local frame = { x0 = 0, idx = 0, total = 0, tn = 0, reduce = false, t = nil, cw = 0, gp = 0, hasTarget = nil }
    local hot = {}                          -- section -> the pointer was over its heading last frame
    local function noTarget() return frame.hasTarget == false end   -- (one function, made once: a frame allocates none)

    -- the progress of the next control: the panel's own group (the whole panel pops in when it opens) and the group of the section it is in
    -- (a section pops in when it expands); the later one of the two rules
    local function progress(group, li, ln)
        if not Pop then return 1 end
        frame.idx = frame.idx + 1
        local v = Pop.value(openGroup, frame.idx, frame.total, frame.tn, frame.reduce)
        if group and group.at ~= nil then
            local v2 = Pop.value(group, li, ln, frame.tn, frame.reduce)
            if v2 < v then v = v2 end
        end
        return v
    end

    local function tip_text(kind, a)
        if kind == 'btn' then return A.tip(a, state.target, frame.hasTarget) end
        return a
    end

    local function overlay(g, t)
        local x1, y1, x2, y2
        local a, b = g.GetItemRectMin(), g.GetItemRectMax()
        if type(a) == 'table' then x1, y1 = tonumber(a[1] or a.x), tonumber(a[2] or a.y) end
        if type(b) == 'table' then x2, y2 = tonumber(b[1] or b.x), tonumber(b[2] or b.y) end
        if x1 and y1 and x2 and y2 then
            local c = t.gold or t.text
            OVER[1], OVER[2], OVER[3], OVER[4] = c[1], c[2], c[3], 0.35
            g.GetWindowDrawList():AddRectFilled({ x1, y1 }, { x2, y2 }, g.ColorConvertFloat4ToU32(OVER), sc(3))
        end
    end

    -- one button of the panel in its cell (x, y, w, h: the cell it rests in). The button itself is the cell less SLACK pixels on the left and the right: while it pops
    -- in it may grow past its resting size by a little (the overshoot) and stays inside the cell, so the window, which sizes itself to what is in it, never
    -- jumps. v = its pop progress, lit = the chosen one (Me / Everyone).
    -- Returns true in the frame of the press, and the press is already drawn in that frame (a flash over the button; the answer line is written by A.press).
    local function cell(g, id, x, y, w, h, v, lit, kind, tipa, dim)
        local t = frame.t
        local tn = frame.tn
        local k = Pop and Pop.press(pressAt[id], tn) or 0
        local s = Pop and Pop.scale(v) or 1
        if k > 0 and not frame.reduce then s = s * (1 - k * Pop.PRESS_SQUASH) end
        local slack = sc(A.SLACK)
        local vw = w - 2 * slack
        local bw, bh = math.floor(vw * s + 0.5), math.floor(h * s + 0.5)
        if bw > w then bw = w end
        if bh > h + 1 then bh = h + 1 end
        x = x + slack + math.floor((vw - bw) / 2)
        local rise = Pop and Pop.rise(v, sc(A.RISE)) or 0
        POS[1], POS[2] = x, y + math.floor((h - bh) / 2 + rise + 0.5)
        SIZE[1], SIZE[2] = bw, bh
        g.SetCursorPos(POS)
        local nc, nv = 0, 0
        if t and g.PushStyleColor then
            local b, hv = rawget(_G, 'ImGuiCol_Button'), rawget(_G, 'ImGuiCol_ButtonHovered')
            local base = lit and t.tabSel or t.button
            if k > 0 and base and t.gold then
                local m = k * 0.6
                for i = 1, 3 do FLASH[i] = base[i] + (t.gold[i] - base[i]) * m end
                if b ~= nil and pcall(g.PushStyleColor, b, FLASH) then nc = nc + 1 end
                if hv ~= nil and pcall(g.PushStyleColor, hv, FLASH) then nc = nc + 1 end
            elseif lit then
                if b ~= nil and pcall(g.PushStyleColor, b, t.tabSel) then nc = nc + 1 end
                if hv ~= nil and pcall(g.PushStyleColor, hv, t.rowSel) then nc = nc + 1 end
            end
        end
        -- a button that cannot do anything yet (Attack my target with no foe targeted) is drawn in the muted colour: still pressable, it answers why
        if dim and t and t.muted and g.PushStyleColor then
            local tx = rawget(_G, 'ImGuiCol_Text')
            if tx ~= nil and pcall(g.PushStyleColor, tx, t.muted) then nc = nc + 1 end
        end
        local a = Pop and Pop.alpha(v) or 1
        if a < 1 and g.PushStyleVar then
            local av = rawget(_G, 'ImGuiStyleVar_Alpha')
            if av ~= nil and pcall(g.PushStyleVar, av, a) then nv = 1 end
        end
        local okB, hit = pcall(g.Button, id, SIZE)
        if nv > 0 then g.PopStyleVar(nv) end
        if nc > 0 then g.PopStyleColor(nc) end   -- popped even when the button failed to draw
        if not okB then error(hit, 0) end
        if g.IsItemHovered and g.IsItemHovered() and g.SetTooltip then g.SetTooltip(tip_text(kind, tipa)) end
        if hit == true then
            pressAt[id] = tn
            if t and g.GetItemRectMin and g.GetItemRectMax and g.GetWindowDrawList and g.ColorConvertFloat4ToU32 then pcall(overlay, g, t) end
        end
        return hit == true
    end

    -- x offset and width of cell c of n in a row of width `total` (gap between): the cells fill the row exactly, weights optional
    local function span(c, n, total, gap, weights)
        local room = total - gap * (n - 1)
        local before = 0
        local mine_w
        if weights then
            for i = 1, c - 1 do before = before + weights[i] end
            mine_w = weights[c]
        else
            before, mine_w = (c - 1) / n, 1 / n
        end
        local x1 = math.floor(before * room + (c - 1) * gap + 0.5)
        local x2 = math.floor((before + mine_w) * room + (c - 1) * gap + 0.5)
        if c == n then x2 = total end
        return x1, x2 - x1
    end

    -- a grid of the buttons of `list` in `cols` columns, rows of equal cells; a last row of one button takes the whole width.
    -- Returns the index of the button pressed this frame, or nil.
    local function grid(g, list, cols, prefix, group, weights, dimmed)
        local n, hitIdx, i = #list, nil, 1
        local h = sc(A.ROW_H)
        while i <= n do
            local rowN = n - i + 1
            if rowN > cols then rowN = cols end
            local y = g.GetCursorPosY()
            for c = 1, rowN do
                local b = list[i + c - 1]
                local x, w = span(c, rowN, frame.cw, frame.gp, rowN == cols and weights or nil)
                local v = progress(group, i + c - 1, n)
                if cell(g, imid(b, prefix, i + c - 1), frame.x0 + x, y, w, h, v, false, 'btn', b, dimmed ~= nil and b.needs_target == true and dimmed()) then hitIdx = i + c - 1 end
            end
            POS[1], POS[2] = frame.x0, y
            g.SetCursorPos(POS)
            SIZE[1], SIZE[2] = frame.cw, h
            g.Dummy(SIZE)
            i = i + rowN
        end
        return hitIdx
    end

    -- a section heading: one full width row of text (gold, lit under the pointer); a press folds or opens the section
    local function section_head(g, key)
        local sec, h = A.SECTIONS[key], HEAD[key]
        local t = frame.t
        local open = not state.fold[key]
        -- the same heading look as the main windows: gold, with a little air above and below
        POS[1], POS[2] = 1, sc(A.HEAD_AIR)
        g.Dummy(POS)
        local nc = 0
        local idv = rawget(_G, 'ImGuiCol_Text')
        if t and idv ~= nil and g.PushStyleColor and pcall(g.PushStyleColor, idv, hot[key] and t.text or t.gold) then nc = 1 end
        SIZE[1], SIZE[2] = frame.cw, 0
        local okS, hit = pcall(g.Selectable, open and h.open or h.shut, false, 0, SIZE)
        if nc > 0 then g.PopStyleColor(nc) end   -- popped even when the row failed to draw
        if not okS then error(hit, 0) end
        hot[key] = g.IsItemHovered and g.IsItemHovered() or false
        if hot[key] and g.SetTooltip then g.SetTooltip(sec.tip) end
        if hit == true then
            state.fold[key] = open
            if open == false and Pop then Pop.start(secGroup[key], frame.tn) end   -- it was shut and is open now: its buttons pop in
        end
        POS[1], POS[2] = 1, sc(A.HEAD_AIR / 2)
        g.Dummy(POS)
        return not state.fold[key]
    end

    local function send(line)
        local blocked = env.gate and env.gate()
        if blocked then state.shown, state.kind = blocked, 'bad' return false end   -- the gate closed between the draw and the press: nothing is sent
        return env.send(line)
    end

    -- are the bot orders on offer: `env.bots()` when the addon gives one, else the small file the Wayfarers add-on keeps fresh (v1|<heartbeat>|<orders 0/1>)
    local botsPath = env.bots_path or (env.path and (tostring(env.path):gsub('[^/\\]*$', '') .. A.BOTS_FILE)) or nil
    local botsAt, botsOn = -100, false
    local function bots_on()
        if env.bots then return env.bots() == true end
        local t = now()
        if t - botsAt < A.POLL then return botsOn end
        botsAt = t
        botsOn = false
        local text = botsPath and env.read and env.read(botsPath) or nil
        local beat, ord = tostring(text or ''):match('^v1|([%d%.%-]+)|([01])')
        if beat and ord == '1' and (t - (tonumber(beat) or 0)) <= A.STALE and (tonumber(beat) or 0) <= t + 1 then botsOn = true end
        return botsOn
    end

    local function content(g)
        local t = env.theme and env.theme()
        frame.t, frame.tn, frame.reduce = t, now(), reduced()
        frame.cw, frame.gp, frame.idx = sc(A.CONTENT_W), sc(A.GAP) - 2 * sc(A.SLACK), 0
        frame.hasTarget = nil
        frame.x0 = g.GetCursorPosX and tonumber(g.GetCursorPosX()) or 0
        local fold = state.fold
        -- env.gate (optional): a string = the addon says the panel must not send anything now: one line, no button
        local blocked = env.gate and env.gate()
        if blocked then
            frame.total = 0
            local tc = t and t.muted
            if tc and g.TextColored then g.TextColored(tc, blocked) else g.Text(blocked) end
            return
        end
        local orders = env.orders and env.orders() == true
        -- env.requests (optional): false = the server has no party request router (the Ask buttons would send a dead command), nil = not known yet;
        -- no env.requests = they are there (the Squads add-on). Without them the panel keeps the squad orders and says so in one line.
        local reqState = nil
        if env.requests then reqState = env.requests() end
        local reqs = env.requests == nil or reqState == true
        local total = 0
        if reqs then
            total = total + 2
            for _, key in ipairs(A.REQUEST_SECTIONS) do
                if not fold[key] then total = total + #A.GROUPS[key] end
            end
        end
        if orders and not fold.orders then total = total + #A.ORDERS end
        local bots = bots_on()
        if bots and not fold.bots then total = total + #A.BOT_ORDERS end
        if reqs and not fold.tele then total = total + #A.TELEPORTS end
        frame.total = total
        if reqs then
            -- a small header and the one Me / Everyone choice for the whole panel
            if g.TextColored and t then g.TextColored(theme_color(t, 'muted'), 'Who gets it') else g.Text('Who gets it') end
            local y = g.GetCursorPosY()
            local x1, w1 = span(1, 2, frame.cw, frame.gp)
            local x2, w2 = span(2, 2, frame.cw, frame.gp)
            local h = sc(A.ROW_H)
            if cell(g, ME_ID, frame.x0 + x1, y, w1, h, progress(secGroup.buffs, 1, 2), state.target == 'me', 'text', 'The buffs and Cure below are for you.') then state.target = 'me' end
            if cell(g, ALL_ID, frame.x0 + x2, y, w2, h, progress(secGroup.buffs, 2, 2), state.target == 'all',
                'text', 'The buffs and Cure below go to everyone in the party. Raise, Warp, Escape, Mazurka and Teleport are not per person.') then
                state.target = 'all'
            end
            POS[1], POS[2] = frame.x0, y
            g.SetCursorPos(POS)
            SIZE[1], SIZE[2] = frame.cw, h
            g.Dummy(SIZE)
            -- Buffs / Recovery / Travel: one heading each, two columns (Travel three), the same width everywhere
            for _, key in ipairs(A.REQUEST_SECTIONS) do
                if section_head(g, key) then
                    local list = A.GROUPS[key]
                    local hit = grid(g, list, key == 'travel' and 3 or 2, PREFIX[key], secGroup[key])
                    if hit then A.press(state, send, list[hit], now()) end
                end
            end
        else
            local note = reqState == nil and 'Asking the server what it offers...' or 'Party requests are not on this server.'
            local tc = t and t.muted
            if tc and g.TextColored then g.TextColored(tc, note) else g.Text(note) end
        end
        g.Separator()
        -- the squad orders: only when the server has them
        if orders then
            if section_head(g, 'orders') then
                if env.has_target then frame.hasTarget = env.has_target() end
                local hit = grid(g, A.ORDERS, 2, 'o', secGroup.orders, A.ORDER_WEIGHTS, noTarget)
                if hit then A.press(state, send, A.ORDERS[hit], now(), frame.hasTarget) end
            end
            g.Separator()
        end
        if bots then
            if section_head(g, 'bots') then
                if env.has_target then frame.hasTarget = env.has_target() end
                local hit = grid(g, A.BOT_ORDERS, 3, 'k', secGroup.bots, nil, noTarget)
                if hit then A.press(state, send, A.BOT_ORDERS[hit], now(), frame.hasTarget) end
            end
            g.Separator()
        end
        if reqs then
            if section_head(g, 'tele') then
                local hit = grid(g, A.TELEPORTS, 3, 't', secGroup.tele)
                if hit then A.press(state, send, A.TELEPORTS[hit], now()) end
            end
            g.Separator()
        end
        -- drawn after the buttons, so a press shows its answer in the same frame
        local kind = state.kind
        local text = state.shown ~= '' and state.shown or (reqs and 'One mate answers and says so.' or '')
        if state.shown == '' then kind = nil end
        local c = t and ((kind == 'ok' and t.ok) or (kind == 'bad' and t.bad) or (kind == 'wait' and t.gold) or t.muted)
        if c and g.TextColored then g.TextColored(c, text) else g.Text(text) end
    end

    -- ------------------------------------------------------------ the two windows
    local BUTTON_WIN, BUTTON_ID, OPEN_ID = 'AskButton##' .. A.ID, 'Ask##' .. A.ID .. '_open', 'Ask the squad##' .. A.ID
    local buttonOpen, panelOpen = { true }, { true }
    local screenRect = { x = 0, y = 0, w = 1920, h = 1080 }
    local screenAt = -100
    local function screen(g)
        local t = now()
        if t - screenAt >= 1 then
            screenAt = t
            if env.screen then
                local s = env.screen()
                if type(s) == 'table' then screenRect.x, screenRect.y, screenRect.w, screenRect.h = s.x, s.y, s.w, s.h return screenRect end
            end
            if Float then Float.display(g, screenRect) end
        end
        return screenRect
    end

    local btnFloat, panelFloat
    local panelDefault = { 96, 60 }
    local function make_floats(g)
        if btnFloat or not (Float and Snap) then return end
        local lay = env.layout
        local function mk(key, avoid, default, delay, all)
            return Float.new({
                key = key, snap = Snap, now = now, screen = function() return screen(g) end, avoid = avoid, avoid_all = all, default = default, delay = delay,
                neighbors = lay and function(out) return lay.others(A.LAYOUT_KEY, out) end or nil,
                load = lay and function() return lay.pos(key) end or nil,
                save = lay and function(x, y) lay.save_pos(key, x, y) end or nil,
            })
        end
        btnFloat = mk('ask_button', true, A.DEFAULT_BUTTON, 1.0)
        panelFloat = mk('ask_panel', false, panelDefault, 1.0, true)
    end

    local function report(fl, kind)
        if env.layout and fl then
            local r = fl.rect
            if r.w > 0 then env.layout.set(A.LAYOUT_KEY, r.x, r.y, r.w, r.h, kind) end
        end
    end

    -- the closed state is only a small button, in the look of the small button of the other add-on: gold frame, themed colours, rounded
    local function button_body(g)
        if env.on_begin then env.on_begin(g) end
        if btnFloat then btnFloat.after(g) report(btnFloat, 'btn') end
        SIZE[1], SIZE[2] = sc(44), sc(30)
        local hit = g.Button(BUTTON_ID, SIZE)
        if btnFloat then hit = btnFloat.item(g, hit) end
        if g.IsItemHovered and g.IsItemHovered() and g.SetTooltip then g.SetTooltip('Ask a squad mate for a buff, a raise or a teleport. One mate answers.') end
        if hit == true then set_open(true) end
    end

    local function panel_body(g)
        if env.on_begin then env.on_begin(g) end
        if panelFloat then panelFloat.after(g) report(panelFloat, 'win') end
        content(g)
    end

    local function button_window(g)
        make_floats(g)
        if btnFloat then btnFloat.before(g) end
        local t = env.theme and env.theme()
        if Float then Float.push_button_look(g, t, env.scale and env.scale() or 1, 1, btnTok) else btnTok.colors, btnTok.vars = 0, 0 end
        buttonOpen[1] = true
        local flags = flag('ImGuiWindowFlags_NoTitleBar') + flag('ImGuiWindowFlags_AlwaysAutoResize') + flag('ImGuiWindowFlags_NoScrollbar')
            + flag('ImGuiWindowFlags_NoCollapse') + flag('ImGuiWindowFlags_NoSavedSettings')
        local okBegin, err = pcall(g.Begin, BUTTON_WIN, buttonOpen, flags)
        local ok = okBegin
        if okBegin then
            ok, err = pcall(button_body, g)
            g.End()
        end
        if Float then Float.pop_button_look(g, btnTok) end
        if not ok then error(err, 0) end
    end

    local function panel_window(g)
        make_floats(g)
        if panelFloat then
            if btnFloat and btnFloat.rect.w > 0 then panelDefault[1], panelDefault[2] = btnFloat.rect.x, btnFloat.rect.y + btnFloat.rect.h + sc(8) end
            panelFloat.before(g)
        end
        if g.SetNextWindowSize then SIZE[1], SIZE[2] = sc(A.CONTENT_W + 24), 0 g.SetNextWindowSize(SIZE, flag('ImGuiCond_FirstUseEver')) end
        panelOpen[1] = true
        local token = chrome_push(g)
        local okBegin, err = pcall(g.Begin, OPEN_ID, panelOpen, flag('ImGuiWindowFlags_NoCollapse') + flag('ImGuiWindowFlags_AlwaysAutoResize'))
        local ok = okBegin
        if okBegin then
            ok, err = pcall(panel_body, g)
            g.End()
        end
        chrome_pop(g, token)
        if okBegin and panelOpen[1] == false then set_open(false) end
        if not ok then error(err, 0) end
    end

    local function window(g)
        if state.open then
            if not wasOpen then
                wasOpen = true
                if Pop then Pop.start(openGroup, now()) end
            end
            panel_window(g)
        else
            wasOpen = false
            button_window(g)
        end
    end

    -- draws one frame, only when this addon owns the window
    function O.draw(g)
        poll(false)
        if not mine then
            if env.layout then env.layout.clear(A.LAYOUT_KEY) end
            return
        end
        local ok, err = pcall(window, g)
        if not ok and env.report then pcall(env.report, 'ask', err) end
    end

    return O
end

return A
