--[[
xk_wipe.lua (xikit): the wipe transition between two views of one window (a mate card to its Gear view and back). PURE: the clock is given.

  Wp = require('xk_wipe').new({ now = function() return seconds end, reduce = function() return false end, duration = 0.17 })
  Wp.start()                the wipe begins now
  Wp.active()               true while it runs (false for a finished wipe and always false with reduced motion)
  Wp.progress()             0 .. 1, eased (smooth step); 1 when nothing runs
  Wp.reveal(width)          the width in pixels of the new view that is shown so far (the new view is revealed from the left edge, never reflowed:
                            the caller draws it at its full size inside a child of this width)

Reduce motion (the player's setting) makes the change instant: no time passes, no child is needed.
The length is clamped to 150 .. 200 ms (default xk_motion.BASE) (one place, one rule: every window of the kit feels the same).
]]

-- the motion numbers and curves are xk_motion's (loaded as a neighbour: through the add-on's package path, else from this file's folder; the
-- plain copies below only keep this file working alone)
local function sibling(name)
    for _, path in ipairs({ 'xikit.' .. name, name }) do
        local ok, mod = pcall(require, path)
        if ok and type(mod) == 'table' then return mod end
    end
    local src = debug and debug.getinfo and debug.getinfo(1, 'S').source or ''
    local dir = type(src) == 'string' and src:match('^@(.*[/\\])') or nil
    local f = dir and loadfile(dir .. name .. '.lua')
    if f then
        local ok, mod = pcall(f)
        if ok and type(mod) == 'table' then return mod end
    end
    return nil
end
local Mo = sibling('xk_motion') or {
    FAST = 0.12, BASE = 0.17, STAGGER = 0.02, LINE = 0.14, BACK = 1.3,
    out = function(t) if t <= 0 then return 0 elseif t >= 1 then return 1 end return 1 - (1 - t) ^ 3 end,
    pop = function(t, b) if t <= 0 then return 0 elseif t >= 1 then return 1 end b = b or 1.3 local u = t - 1 return 1 + (b + 1) * u * u * u + b * u * u end,
    reduced = function(env) return env ~= nil and env.reduce ~= nil and env.reduce() == true end,
}

local M = { VERSION = 1, MIN = 0.15, MAX = 0.20, DEFAULT = Mo.BASE }

function M.clamp(d)
    d = tonumber(d) or M.DEFAULT
    if d < M.MIN then return M.MIN end
    if d > M.MAX then return M.MAX end
    return d
end

function M.ease(t) return Mo.out(t) end

function M.new(opts)
    opts = opts or {}
    local self = { startedAt = nil, duration = M.clamp(opts.duration), runs = 0 }
    local function now() return opts.now and opts.now() or 0 end
    local function reduced() return Mo.reduced(opts) end

    function self.start()
        self.runs = self.runs + 1
        if reduced() then self.startedAt = nil return end
        self.startedAt = now()
    end
    function self.active()
        if self.startedAt == nil or reduced() then return false end
        if now() - self.startedAt >= self.duration then self.startedAt = nil return false end
        return true
    end
    function self.progress()
        if not self.active() then return 1 end
        return M.ease((now() - self.startedAt) / self.duration)
    end
    function self.reveal(width)
        return math.floor((tonumber(width) or 0) * self.progress() + 0.5)
    end
    return self
end

return M
