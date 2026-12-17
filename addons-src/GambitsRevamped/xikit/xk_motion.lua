--[[
xk_motion.lua (xikit): the one motion system of every window of the product. PURE: no clock, no ImGui, no product words.

  M.FAST, M.BASE, M.STAGGER     the three durations in seconds: a press or a flash, a panel / wipe / pop item, the gap between two neighbours
  M.LINE                        one line of a list that slides in (FAST + STAGGER)
  M.out(t)                      ease-out cubic: for anything that moves (0 .. 1 in, 0 .. 1 out, clamped)
  M.pop(t, back)                ease-out with a small overshoot: only for things that appear (back defaults to M.BACK)
  M.reduced(env)                true when the player's Reduce motion is on: env.reduce() == true; read it once per frame, pass the answer on

xk_slide (panels, lines), xk_wipe (the wipe between two views), xk_pop (the snap in of small controls) and the list editor's row slide and
flash take their numbers and curves from here, so every motion feels like one family and one switch (Options > Look > Reduce motion) stops all of
them.
]]

local M = { VERSION = 1 }

M.FAST = 0.12
M.BASE = 0.17
M.STAGGER = 0.02
M.LINE = M.FAST + M.STAGGER
M.BACK = 1.3

function M.out(t)
    if t <= 0 then return 0 elseif t >= 1 then return 1 end
    local u = 1 - t
    return 1 - u * u * u
end

function M.pop(t, back)
    if t <= 0 then return 0 elseif t >= 1 then return 1 end
    back = back or M.BACK
    local u = t - 1
    return 1 + (back + 1) * u * u * u + back * u * u
end

function M.reduced(env)
    return env ~= nil and env.reduce ~= nil and env.reduce() == true
end

return M
