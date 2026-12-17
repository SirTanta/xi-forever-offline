--[[
gr_noblink.lua: "No blink". OFF by default (settings.gear_noblink, the Gear tab's Keep on row, /gambit blink on|off|now).

(in game) "Blinking should only happen when you are changing weapons, or you want to change your gearset appearance."
A gear swap still happens in full (equip, stats, inventory). Only the redraw of your own character is held, and only:
  * while you are engaged, or
  * within HOLD_AFTER_SEND seconds of a Gear Gambits equip send (casts, precast, midcast, aftercast, the idle re-dress), in or out of a fight.
A look whose main / sub / ranged differ from the look on screen passes at once, whole (a weapon change redraws, as it must). A look update
outside those windows (your own equip by hand from the menu) passes as always. The held look is shown once, and only when it differs from
the look on screen: after the fight ends (engaged -> anything else, also death) once no Gear Gambits swap is in flight, on zoning, when the
switch is turned off or on, on unload, and on "Update look" (/gambit blink now), which also redraws the look on screen when nothing is held.

What the server sends you on an equip change (LandSandBoat: CCharEntity::flushEquipChanges and charutils::EquipItem):
  * 0x050 EQUIP_LIST     the slot, the bag and the index. Never touched (inventory and equip state).
  * 0x051 GRAP_LIST      your model: GrapIDTbl[9] at 0x04 (face | race << 8, head + 0x1000, body, hands, legs, feet, main + 0x6000 at 0x10,
                         sub + 0x7000 at 0x12, ranged + 0x8000 at 0x14), 0x18 bytes, only to you. The redraw. Held = blocked.
  * 0x037 / 0x061 / 0x0DF  status, stats, HP. Never touched.
  * 0x00D CHAR_PC        a character as others see it; your own only reaches you while charmed. For your own id with the Model flag
                         (SendFlg 0x10 at 0x0A): held = that flag cleared (position, HP, status in the packet still apply), GrapIDTbl at 0x48.
                         Another character's 0x00D is never touched.

Ashita gives the event as userdata, and e.data is a 512-byte buffer: the packet is cut to the size in its header (byte 2 >> 1, in words of 4).
Fail open: a packet that is short, oddly sized, not ours, already blocked, injected (our own replay) or read with any doubt goes through unchanged.

API:
    NB.init(deps)   deps = { enabled = fn() -> bool, set_enabled = fn(on), my_id = fn() -> server id, status = fn() -> entity status,
                             inject = fn(id, bytes) -> bool (AddIncomingPacket), now = fn() -> seconds, log = fn(text),
                             trace = fn(text) (optional: a line in gear/trace.log) }
    NB.enabled() / NB.set_enabled(on)   the switch (turning it over shows a held look first)
    NB.note_send()                      a Gear Gambits equip packet just left (opens the hold window)
    NB.packet_in(e)                     the host's packet_in hook
    NB.tick()                           every frame: the held look after the fight
    NB.show_now()                       "Update look": the held look, else the look on screen again. true, or nil + why
    NB.zone() / NB.unload() / NB.flush(why)
    NB.state()                          { held, rewritten, passed_weapon, replayed, pending, why }

Diagnostic (on v0.4.23: he still blinks with the switch ON and the trace showed nothing of this module). While the switch is ON,
every Gear Gambits equip send writes one "[no blink] send" line to gear/trace.log (switch, engaged, look known), and every INCOMING packet
within DIAG_WINDOW seconds of it writes one "[no blink] in" line: id, length, first 16 bytes, what was done (held, rewritten, passed and why,
or untouched). The next in-game test shows which packet redraws you. Logging only: any error in it is swallowed, no packet changes for it.
]]

local NB = { GRAP = 0x051, PC = 0x00D, MODEL = 0x10, DESPAWN = 0x20, HOLD_AFTER_SEND = 3.0, DIAG_WINDOW = 2.0 }

local deps = {}
local ST = {}

local function reset()
    ST.held = nil           -- the held GrapIDTbl (18 bytes), not shown yet
    ST.shown = nil          -- the GrapIDTbl on screen (the last one that passed or that we showed); nil = not known yet
    ST.mine = nil           -- our own replay (a whole 0x051) on its way back through packet_in
    ST.sentAt = nil         -- the last Gear Gambits equip send
    ST.engaged = false
    ST.due = false          -- the fight ended: show the held look once no swap is in flight
    ST.n = { held = 0, rewritten = 0, passed_weapon = 0, replayed = 0 }
    ST.why = nil
    ST.did = nil            -- diagnostic: what packet_in did with the last packet
end
reset()

function NB.init(d)
    deps = d or {}
    reset()
end

local function call(f, ...)
    if type(f) ~= 'function' then return nil end
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

local function now() return tonumber(call(deps.now)) or os.clock() end

function NB.enabled() return call(deps.enabled) == true end

-- engaged (status 1) and nothing else: dead (2, 3), resting, an event, or a status we cannot read all count as "not in a fight"
local function engaged() return call(deps.status) == 1 end

local function in_window()
    return ST.sentAt ~= nil and now() - ST.sentAt <= NB.HOLD_AFTER_SEND
end

local function diag(text)
    if type(deps.trace) ~= 'function' then return end
    pcall(deps.trace, '[no blink] ' .. text)
end

function NB.note_send()
    ST.sentAt = now()
    if NB.enabled() then
        diag(string.format('send: switch on, engaged=%s, look on screen %s, held %s', tostring(engaged()),
            ST.shown and 'known' or 'NOT known (the next look passes)', ST.held and 'yes' or 'no'))
    end
end

local function le32(s, at)
    local a, b, c, d = s:byte(at, at + 3)
    if not d then return nil end
    return a + b * 256 + c * 65536 + d * 16777216
end

-- main, sub, ranged: the last three ids of GrapIDTbl (bytes 13..18 of the table)
local function weapons(tbl) return tbl:sub(13, 18) end

local function grap_of(tbl) return string.char(0x51, 0x0C, 0, 0) .. tbl .. string.char(0, 0) end

local function inject(tbl, why)
    local s = grap_of(tbl)
    local b = {}
    for i = 1, #s do b[i] = s:byte(i) end
    ST.mine = tbl
    local ok = call(deps.inject, NB.GRAP, b) ~= false
    ST.shown, ST.why = tbl, why
    ST.n.replayed = ST.n.replayed + 1
    if not ok and deps.log then call(deps.log, 'no blink: the look could not be shown (' .. tostring(why) .. ')') end
    return ok
end

function NB.pending() return ST.held ~= nil end

-- shows the held look when it differs from the look on screen (true when something was shown)
function NB.flush(why)
    local h = ST.held
    ST.held, ST.due = nil, false
    if not h or h == ST.shown then return false end
    inject(h, why)
    return true
end

-- "Update look": the held look, else the look on screen once more (a redraw on demand)
function NB.show_now()
    local t = ST.held or ST.shown
    ST.held, ST.due = nil, false
    if not t then return nil, 'no look seen yet (zone once, or change a piece by hand)' end
    inject(t, 'update look')
    return true
end

function NB.set_enabled(on)
    on = on == true
    NB.flush(on and 'switched on' or 'switched off')
    call(deps.set_enabled, on)
    return on
end

-- the event's fields (Ashita: userdata; tests: a table). Nil on any doubt.
local function get(e, k)
    local ok, v = pcall(function() return e[k] end)
    if ok then return v end
    return nil
end

local function set(e, k, v) return (pcall(function() e[k] = v end)) end

-- the packet cut to the size in its header (the buffer is 512 bytes). Returns the cut packet and the whole buffer, or nil.
local function packet_of(e)
    local d = get(e, 'data_modified')
    if type(d) ~= 'string' or #d < 4 then d = get(e, 'data') end
    if type(d) ~= 'string' or #d < 4 then return nil end
    local n = math.floor(d:byte(2) / 2) * 4
    if n < 4 or n > #d then return nil end
    return d:sub(1, n), d
end

-- the decision for one look table: 'hold', or nil (it passes and is what is on screen now)
local function decide(tbl)
    local eng = engaged()
    if eng then ST.engaged = true end                              -- the fight's end is seen by tick even when no frame ran in between
    if not (eng or in_window()) then ST.did = 'passed: not engaged, no swap in flight' return nil end
    if ST.shown == nil then ST.did = 'passed: no look known yet' return nil end                         -- nothing known to compare the weapons with: pass
    if weapons(tbl) ~= weapons(ST.shown) then
        ST.n.passed_weapon = ST.n.passed_weapon + 1
        ST.did = 'passed: weapon change'
        return nil                                                 -- a weapon change redraws, with the whole current look
    end
    return 'hold'
end

local function passed(tbl) ST.shown, ST.held = tbl, nil end

local function handle(e)
    if e == nil then return end
    local id = get(e, 'id')
    if id ~= NB.GRAP and id ~= NB.PC then return end
    if id == NB.GRAP and get(e, 'injected') == true then ST.mine = nil return end   -- our replay is back: forget it
    if not NB.enabled() or get(e, 'injected') == true or get(e, 'blocked') == true then return end
    local p, whole = packet_of(e)
    if not p then return end
    if id == NB.GRAP then
        if #p < 0x16 then return end
        local tbl = p:sub(5, 0x16)
        if ST.mine ~= nil and tbl == ST.mine then                  -- our own replay coming back (when Ashita does not mark it injected)
            ST.mine = nil
            return
        end
        if decide(tbl) == 'hold' and set(e, 'blocked', true) then
            ST.held = tbl
            ST.n.held = ST.n.held + 1
            ST.did = 'HELD'
            return
        end
        passed(tbl)
        return
    end
    -- 0x00D: only our own, only its Model part
    if #p < 0x0B then return end
    local me = call(deps.my_id)
    if type(me) ~= 'number' or me == 0 or le32(p, 5) ~= me then return end
    local flags = p:byte(0x0B)
    if math.floor(flags / NB.MODEL) % 2 == 0 or math.floor(flags / NB.DESPAWN) % 2 == 1 then return end
    if #p < 0x5A then return end                                   -- the Model part is not all there: doubt
    local tbl = p:sub(0x49, 0x5A)
    if decide(tbl) == 'hold' then
        local out = whole:sub(1, 0x0A) .. string.char(flags - NB.MODEL) .. whole:sub(0x0C)
        if set(e, 'data_modified', out) then
            ST.held = tbl
            ST.n.rewritten = ST.n.rewritten + 1
            ST.did = 'HELD (model flag cleared)'
            return
        end
    end
    passed(tbl)
end

-- the diagnostic line for one incoming packet (only while the switch is ON, within DIAG_WINDOW of our own send)
local function diag_in(e)
    if type(deps.trace) ~= 'function' or ST.sentAt == nil or now() - ST.sentAt > NB.DIAG_WINDOW or not NB.enabled() then return end
    local id = get(e, 'id')
    local d = get(e, 'data')
    local n, hex = -1, {}
    if type(d) == 'string' and #d >= 2 then
        n = math.floor(d:byte(2) / 2) * 4
        for i = 1, math.min(#d, 16) do hex[i] = string.format('%02x', d:byte(i)) end
    end
    diag(string.format('in 0x%03x len %d +%.2fs engaged=%s injected=%s blocked=%s: %s | %s', tonumber(id) or -1, n, now() - ST.sentAt,
        tostring(engaged()), tostring(get(e, 'injected')), tostring(get(e, 'blocked')), table.concat(hex, ' '), ST.did or 'untouched'))
end

function NB.packet_in(e)
    ST.did = nil
    handle(e)
    pcall(diag_in, e)
end

function NB.tick()
    local eng = engaged()
    if ST.engaged and not eng then ST.due = true end              -- the fight is over (or you died)
    ST.engaged = eng
    if not ST.held then
        ST.due = false
        return
    end
    if not NB.enabled() then NB.flush('switch off') return end
    if ST.due and not eng and not in_window() then NB.flush('fight over') end
end

function NB.zone()
    NB.flush('zone')
    ST.shown, ST.sentAt = nil, nil                                 -- the zone-in look comes fresh from the server
end
function NB.unload() NB.flush('unload') end

function NB.state()
    return { held = ST.n.held, rewritten = ST.n.rewritten, passed_weapon = ST.n.passed_weapon, replayed = ST.n.replayed,
        pending = NB.pending(), why = ST.why }
end

return NB
