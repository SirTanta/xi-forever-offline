--[[
gr_wspick.lua: the weapon skill PICK LIST of a mate ("a selection of weapon skills they can use based on their job").

Every mate's Weapon skill line has a list of the weapon skills she can use NOW (the server builds it from her job, her weapon, her weapon skill
and her level): Auto (the best damage weapon skill, the default) and each usable one by name. It is picked from a list, never typed, saved on the
server per mate and per job, and shown the same here and in the Squads mate card (both read and write the same server value).
A pick she cannot use now (weapon changed, skill too low) is kept; she uses Auto until she can, and a small note says so.

It only sends strings that start with '!gown ws ' through the quiet queue (gr_gown.lua send) and reads the engine's [gown-ws] line:
  [gown-ws] slot=<n> id=<key> job=<JOB> pick=<id, 0 = Auto> use=<id she uses now> usename=<Name_With_Underscores or -> auto=<1|0> note=<none|unusable|area>
            source=<server|skills> list=<id:Name,id:Name or ->   (an optional pickname=<Name> names a pick that is not in the list)
No timer, no polling: the engine is asked once per mate when the combo is first drawn, then it answers each command of its own.
]]

local WP = { VERSION = 1 }

local Ed, U, D = nil, nil, {}
local ST = {}      -- [slot] = { job, pick, use, usename, auto, note, source, list = { { id, name } }, names = { [id] = name }, at, asked, pending }

function WP.init(deps) D = deps or {} end
function WP.attach(editor) Ed, U = editor, editor and editor.ui end

local function clock() return D.clock and D.clock() or os.clock() end
local function t() return (Ed and Ed.theme) or {} end

local function spaced(text) return (tostring(text or ''):gsub('_', ' ')) end

local function kv_of(text)
    local out = {}
    for k, v in text:gmatch('([%w_]+)=(%S+)') do out[k] = v end
    return out
end

-- hand a chat line to the combo (the shell calls this next to the speech feed); true when it was a [gown-ws] line
function WP.feed(line, mode)
    if type(line) ~= 'string' or not line:find('[gown-ws]', 1, true) then return false end
    if mode ~= nil and (D.player_chat == nil or D.player_chat(mode)) and D.tag_first and not D.tag_first(line) then return false end
    local rest = line:match('%[gown%-ws%]%s*(.*)$')
    if not rest then return false end
    local kv = kv_of(rest)
    local slot = tonumber(kv.slot)
    if slot == nil then return false end
    local s = ST[slot] or { names = {} }
    s.job, s.at, s.pending = kv.job or '-', clock(), false
    s.pick, s.use = tonumber(kv.pick) or 0, tonumber(kv.use) or 0
    s.usename = (kv.usename and kv.usename ~= '-') and spaced(kv.usename) or nil
    s.auto = kv.auto == '1'
    s.note = (kv.note and kv.note ~= 'none') and kv.note or nil
    s.source = kv.source
    s.list = {}
    for id, name in (kv.list or ''):gmatch('(%d+):([^,]+)') do
        s.list[#s.list + 1] = { id = tonumber(id), name = spaced(name) }
        s.names[tonumber(id)] = spaced(name)
    end
    if kv.pickname and kv.pickname ~= '-' and s.pick > 0 then s.names[s.pick] = spaced(kv.pickname) end
    ST[slot] = s
    WP.version = (WP.version or 0) + 1
    return true
end

function WP.state(slot) return ST[slot] end
function WP.reset() ST = {} WP.version = (WP.version or 0) + 1 end

local function send(text)
    if not D.send then return false end
    return D.send(text .. ' machine') == true
end

function WP.ask(slot)
    local s = ST[slot] or { names = {} }
    s.asked = clock()
    ST[slot] = s
    return send('!gown ws ' .. tostring(slot) .. ' status')
end

-- the two commands the combo sends: exactly '!gown ws <slot> auto' and '!gown ws <slot> set <id>' (+ the quiet queue's machine word)
function WP.set_auto(slot)
    local s = ST[slot] or { names = {} }
    s.pick, s.pending, ST[slot] = 0, true, s
    WP.version = (WP.version or 0) + 1
    return send('!gown ws ' .. tostring(slot) .. ' auto')
end

function WP.set_pick(slot, id)
    local s = ST[slot] or { names = {} }
    s.pick, s.pending, ST[slot] = tonumber(id) or 0, true, s
    WP.version = (WP.version or 0) + 1
    return send('!gown ws ' .. tostring(slot) .. ' set ' .. tostring(id))
end

-- the name of the weapon skill a pick id stands for (from a list seen before; else 'weapon skill <id>')
function WP.name_of(s, id)
    if s == nil or id == nil or id == 0 then return nil end
    for _, e in ipairs(s.list or {}) do if e.id == id then return e.name end end
    return (s.names and s.names[id]) or ('weapon skill ' .. tostring(id))
end

-- the text of the choice as the combo shows it
function WP.choice_text(s)
    if s == nil or (s.pick or 0) == 0 then return 'Auto (best damage)' end
    return WP.name_of(s, s.pick)
end

-- the small note under the combo (nil = nothing to say)
function WP.note_text(s)
    if s == nil or s.note == nil or (s.pick or 0) == 0 then return nil end
    local using = s.usename or 'her best'
    if s.note == 'unusable' then
        return string.format('Her pick (%s) cannot be used now (weapon or skill), she uses Auto (%s) until it can.', WP.name_of(s, s.pick), using)
    elseif s.note == 'area' then
        return string.format('Her pick (%s) is an area weapon skill and the no-area line is on, she uses Auto (%s).', WP.name_of(s, s.pick), using)
    end
    return nil
end

-- the Weapon skill LINE's value in the Gambit List: what she will use. nil = not read yet (the list keeps its own words)
function WP.action_text(slot)
    local s = ST[slot]
    if s == nil or s.at == nil then return nil end
    if (s.pick or 0) ~= 0 and s.note == nil then return 'Weapon skill: ' .. tostring(WP.name_of(s, s.pick)) end
    return 'Weapon skill: ' .. tostring(s.usename or 'best') .. ' (Auto)'
end

-- true for a row whose action is the weapon skill (the pick applies to it)
function WP.is_ws_row(row)
    return type(row) == 'table' and type(row.action) == 'table' and row.action.type == 'weapon_skill'
end

-- the combo. mate = the selected entry (slot 0 = your character). Returns true when drawn.
function WP.draw(mate)
    if not U then return false end
    mate = type(mate) == 'table' and mate or { slot = 0 }
    local slot = mate.slot or 0
    if slot == 0 then return false end
    local g = U.imgui()
    local s = ST[slot]
    if s == nil or (s.at == nil and (s.asked == nil or clock() - s.asked > 30)) then
        WP.ask(slot)
        s = ST[slot]
    end
    local known = s ~= nil and s.at ~= nil
    s = s or {}
    U.colored(t().secondary, 'Weapon skill')
    g.SameLine(0, U.s(8))
    if not known then
        -- the engine answers a called, Gambits-owned mate within a second or two; no answer after 6 s means she is not out (or not ours): say so, the ask goes out again every 30 s
        if s.asked ~= nil and clock() - s.asked > 6 then
            U.wrapped(t().muted, 'no answer yet: call her out and make her Active (asked again every 30 s)')
        else
            U.colored(t().muted, 'asking the engine ...')
        end
        return true
    end
    if g.SetNextItemWidth then g.SetNextItemWidth(U.s(230)) end
    if g.BeginCombo('##gr-wspick-' .. tostring(slot), WP.choice_text(s)) then
        if g.Selectable('Auto (best damage)##gr-wsp-auto', (s.pick or 0) == 0) and (s.pick or 0) ~= 0 then WP.set_auto(slot) end
        for _, e in ipairs(s.list or {}) do
            if g.Selectable(e.name .. '##gr-wsp-' .. tostring(e.id), s.pick == e.id) and s.pick ~= e.id then WP.set_pick(slot, e.id) end
        end
        g.EndCombo()
    end
    U.tooltip('Pick the weapon skill ' .. tostring(mate.name or 'she') .. ' uses as a ' .. tostring(s.job or 'this job') .. '. Auto is the best damage one she can use now. It is kept per mate and per job, and the Squads window shows the same choice.')
    if s.list == nil or #s.list == 0 then
        g.SameLine(0, U.s(8))
        U.colored(t().muted, 'no list yet (call her first)')
    end
    local note = WP.note_text(s)
    if note then U.wrapped(t().gold, note) end
    return true
end

return WP
