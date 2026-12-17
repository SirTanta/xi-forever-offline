-- Pure selection state for cross-job Player-list editing. No game API, no UI and no persistence.
-- gr_player.lua injects its canonical JOBS predicate and PC-list eligibility predicate.
-- This module must reject unknown and unsupported targets before any caller changes state.
local M = { VERSION = 2, TIERS = { Beginner = true, Intermediate = true, Advanced = true } }

local function job(value)
    if type(value) ~= 'string' then return nil end
    local out = value:upper()
    if not out:match('^%u%u%u$') then return nil end
    return out
end

function M.select(live_job, target_job, tier, is_known_job, is_editable)
    local live, target = job(live_job), job(target_job)
    if target == nil or M.TIERS[tier] ~= true then return nil, 'invalid_scope' end
    if type(is_known_job) ~= 'function' or not is_known_job(target) then return nil, 'unknown_job' end
    if type(is_editable) ~= 'function' or not is_editable(target) then return nil, 'unsupported_job' end
    return { job = target, tier = tier, off_job = live ~= target }
end

return M
