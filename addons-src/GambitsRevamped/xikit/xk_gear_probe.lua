--[[
xk_gear_probe.lua: the flicker probe of the Gear panel (xikit, shared). Off by default; costs one boolean test per frame while off.

The player saw the Gear tab flicker and jump live; it could not be reproduced offline. With the probe on, every frame in which something of the
panel changes WITHOUT a click, a key or the mouse wheel just before it is written as one line, so the next sighting leaves a trace:

  * a child size or the size of the area the panel gets (a jump of the whole panel)
  * a layout height (the grid, the set list, the stats block)
  * a scroll position (and the room to scroll)
  * the 'Asking the server...' state of the mate Gear view (answered or not), and the line the header shows
  * anything a host names (watch(name, ...))

  P.shared()                      the one probe of this add-on (the panel, the view and the command all use it)
  probe.set(on) / probe.on()      the switch (the add-on's /gear debug command)
  probe.sink(fn(line))            where lines go (chat); probe.file(fn(text)) where the last lines are kept (a file the player can send)
  probe.input(kind)               a cause the probe cannot see by itself (a key, a button): quiets the frames right after it
  probe.answer(kind)              the server answered (a line is not hidden by it; it says how long ago the last answer was)
  probe.begin(g, now)             once per frame, at the top of the outermost draw: reads the mouse and the frame clock
  probe.watch(key, a, b, c, d)    the numbers or words of one thing; a change since the last frame is logged unless an input just happened
  probe.request(text)             a line sent to the server: logged unless an input just happened
  probe.lines()                   the last lines (a ring of 200)

A line:  [gear-debug] f=1234 t=61.250 view.wipe_child 812x600 -> 812x588  (last input 4.2 s ago, last answer 0.1 s ago)
         ... FLIP  when the same thing returns to the value it had a moment ago (two states that toggle).
Lines are capped at 40 a second; the rest are counted ("... and 63 more changes in the last second").
]]

local M = { VERSION = 1 }

local QUIET = 0.35          -- seconds after a click, a key or a wheel turn: the change is the player's own
local FLIP = 1.0            -- seconds: back to a value it had this recently = a flip
local PER_SECOND = 40
local RING = 200

function M.new()
    local self = { enabled = false, frame = 0, t = 0, lastInput = -1000, lastAnswer = -1000, last = {}, prev = {}, reqs = {}, ring = {}, sinkFn = nil, fileFn = nil,
        sec = -1, secCount = 0, secDropped = 0, dirtyFile = false, fileAt = 0, g = nil }

    function self.set(on) self.enabled = on == true if not self.enabled then self.last, self.prev = {}, {} end end
    function self.on() return self.enabled end
    function self.sink(fn) self.sinkFn = fn end
    function self.file(fn) self.fileFn = fn end
    function self.lines() return self.ring end

    function self.input(kind) self.lastInput = self.t self.lastInputKind = kind end
    function self.answer(kind) self.lastAnswer = self.t self.lastAnswerKind = kind end

    -- the frame clock and the mouse: called once per frame by the outermost draw (a second call in the same frame is ignored)
    function self.begin(g, now)
        if not self.enabled then return end
        local t = now and now() or os.clock()
        if self.t == t and self.began then return end
        self.began = true
        self.frame = self.frame + 1
        self.t = t
        self.g = g
        if g then
            local function pressed(fn, ...)
                if not fn then return false end
                local ok, v = pcall(fn, ...)
                return ok and v == true
            end
            if pressed(g.IsMouseDown, 0) or pressed(g.IsMouseDown, 1) or pressed(g.IsMouseClicked, 0) or pressed(g.IsMouseClicked, 1)
                or pressed(g.IsMouseDragging, 0) then
                self.lastInput = t
                self.lastInputKind = 'mouse'
            end
            if g.GetIO then
                local ok, io = pcall(g.GetIO)
                local wheel = ok and type(io) == 'table' and tonumber(io.MouseWheel or io.mouse_wheel) or 0
                if wheel and wheel ~= 0 then self.lastInput, self.lastInputKind = t, 'wheel' end
            end
        end
    end

    local function emit(line)
        self.ring[#self.ring + 1] = line
        if #self.ring > RING then table.remove(self.ring, 1) end
        if self.sinkFn then pcall(self.sinkFn, line) end
        self.dirtyFile = true
    end

    local function say(line)
        local sec = math.floor(self.t)
        if sec ~= self.sec then
            if self.secDropped > 0 then emit(string.format('[gear-debug] f=%d ... and %d more changes in the last second', self.frame, self.secDropped)) end
            self.sec, self.secCount, self.secDropped = sec, 0, 0
        end
        self.secCount = self.secCount + 1
        if self.secCount > PER_SECOND then self.secDropped = self.secDropped + 1 return end
        emit(line)
    end

    local function ago(since)
        if since > 500 then return 'never' end
        return string.format('%.1f s ago', since)
    end

    local function fmt(a, b, c, d)
        local parts = {}
        for _, v in ipairs({ a, b, c, d }) do
            if type(v) == 'number' then parts[#parts + 1] = (v == math.floor(v)) and string.format('%d', v) or string.format('%.1f', v)
            elseif v ~= nil then parts[#parts + 1] = tostring(v) end
        end
        return table.concat(parts, 'x')
    end

    -- the numbers of one thing this frame
    function self.watch(key, a, b, c, d)
        if not self.enabled then return end
        local now = fmt(a, b, c, d)
        local was = self.last[key]
        self.last[key] = now
        if was == nil or was == now then return end
        -- a change: the player's own (a click, a key, the wheel just before) is not a finding
        if self.t - self.lastInput < QUIET then self.prev[key] = { value = was, at = self.t } return end
        local p = self.prev[key]
        local flip = p ~= nil and p.value == now and self.t - p.at < FLIP
        self.prev[key] = { value = was, at = self.t }
        say(string.format('[gear-debug] f=%d t=%.3f %s %s -> %s  (last input %s, last answer %s)%s', self.frame, self.t, key, was, now,
            ago(self.t - self.lastInput), ago(self.t - self.lastAnswer), flip and '  FLIP' or ''))
    end

    -- a line sent to the server: logged unless the player just did something (a press asks on purpose); a repeat of the same line is counted
    function self.request(text)
        if not self.enabled then return end
        local key = 'request:' .. tostring(text)
        local n = (self.reqs[key] and self.t - self.reqs[key].at < 1) and self.reqs[key].n + 1 or 1
        self.reqs[key] = { at = self.t, n = n }
        if self.t - self.lastInput < QUIET then return end
        say(string.format('[gear-debug] f=%d t=%.3f REQUEST %s  (last input %s, last answer %s, %d in the last second)', self.frame, self.t,
            tostring(text), ago(self.t - self.lastInput), ago(self.t - self.lastAnswer), n))
    end

    -- a text line on its own (a state with no numbers)
    function self.note(key, text) self.watch(key, text) end

    -- the file the lines are kept in: written at most every 2 seconds, and only when there is something new
    function self.flush(now)
        if not (self.fileFn and self.dirtyFile) then return end
        local t = now or self.t
        if t - self.fileAt < 2 then return end
        self.fileAt, self.dirtyFile = t, false
        pcall(self.fileFn, table.concat(self.ring, '\n') .. '\n')
    end

    return self
end

local shared
function M.shared()
    if not shared then shared = M.new() end
    return shared
end

return M
