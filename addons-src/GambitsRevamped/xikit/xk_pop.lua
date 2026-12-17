--[[
xk_pop.lua (xikit): the "snap in" of a group of small controls (the request buttons of the Ask window): each one pops in a few milliseconds after
the one before it, with an ease-out and a slight overshoot. PURE and allocation free: the clock is given, every call returns numbers.

  G = Pop.new_group()               one per group of controls (the whole panel, one section)
  Pop.start(G, now)                 the group begins now (the panel opened, a section expanded)
  v = Pop.value(G, i, n, now, reduce)     progress of item i of n: 0 before its turn, rising to a little over 1, then exactly 1; always 1 for a
                                    group that never started, for a finished one, and with reduced motion (the player's setting: instant)
  Pop.running(G, n, now, reduce)    true while any item of the group still moves (a finished group is cleared)
  Pop.scale(v) / Pop.alpha(v) / Pop.rise(v, px)     what a progress value means for size, see through and a small slide up
  Pop.press(at, now, reduce)        the crisp press feedback: 1 in the frame of the press, back to 0 within PRESS_DUR seconds
  Pop.step(n) / Pop.total(n)        seconds between two items / seconds from the start to the last item at rest

The timing is the family of the slide panels and the wipe: all three take their numbers and curves from xk_motion (BASE 0.17 s, FAST 0.12 s): one item takes ITEM_DUR,
the items start at most MAX_SPREAD apart in all, so a whole panel is done within TOTAL_MAX (about 0.22 s) however many controls it has.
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

local P = { VERSION = 1 }

P.ITEM_DUR = Mo.BASE    -- one control, from nothing to rest
P.MAX_SPREAD = 0.06     -- from the first control's start to the last one's
P.MAX_STEP = 0.012      -- between two neighbours when there are few controls
P.TOTAL_MAX = P.ITEM_DUR + P.MAX_SPREAD
P.BACK = Mo.BACK        -- how far the ease overshoots 1 on the way (a few percent: a slight snap)
P.FROM = 0.72           -- the size a control starts at (a fraction of its full size)
P.RISE = 5              -- pixels a control slides up while it pops in (at scale 1)
P.PRESS_DUR = Mo.FAST
P.PRESS_SQUASH = 0.06   -- a press shrinks the control by this much for a moment

function P.back(t) return Mo.pop(t, P.BACK) end

function P.step(n)
    if n <= 1 then return 0 end
    local s = P.MAX_SPREAD / (n - 1)
    if s > P.MAX_STEP then return P.MAX_STEP end
    return s
end

function P.total(n)
    if n < 1 then n = 1 end
    return P.ITEM_DUR + P.step(n) * (n - 1)
end

function P.new_group() return { at = nil } end
function P.start(group, now) group.at = now end

function P.value(group, i, n, now, reduce)
    local at = group.at
    if at == nil or reduce then return 1 end
    local t = (now - at - P.step(n) * (i - 1)) / P.ITEM_DUR
    if t >= 1 then return 1 end
    if t <= 0 then return 0 end
    return P.back(t)
end

function P.running(group, n, now, reduce)
    local at = group.at
    if at == nil then return false end
    if reduce or now - at >= P.total(n) or now < at then group.at = nil return false end
    return true
end

function P.scale(v) return P.FROM + (1 - P.FROM) * v end
function P.alpha(v) v = v * 1.6 if v > 1 then return 1 elseif v < 0 then return 0 end return v end
function P.rise(v, px) return (1 - v) * px end

function P.press(at, now, reduce)
    if at == nil then return 0 end
    local k = 1 - (now - at) / P.PRESS_DUR
    if k <= 0 or k > 1 then return 0 end
    return k
end

return P
