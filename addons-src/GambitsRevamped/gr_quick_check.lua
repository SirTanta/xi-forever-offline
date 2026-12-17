-- Local-only Quick Check result boundary.
-- It creates an in-memory report from a caller-supplied pure evaluation. It has
-- no file, network, game-command, dispatch, or activation dependency.
local M = { VERSION = 1, SCHEMA = 'gambits.quick_check.v1' }
local STATES = { PASSED = true, FAILED = true, BLOCKED = true, SKIPPED = true, UNKNOWN = true }

local function text(value, fallback)
    if type(value) ~= 'string' or value == '' then return fallback end
    return value:sub(1, 220)
end

local function detail(value, fallback)
    if type(value) ~= 'string' or value == '' then return fallback end
    local out = value:lower():gsub('[^%w_.%-]', '_'):sub(1, 80)
    return out ~= '' and out or fallback
end

local function result(spec)
    return {
        schema = M.SCHEMA,
        feature = text(spec and spec.feature, 'Unknown feature'),
        target = text(spec and spec.target, 'Unknown target'),
        owner = text(spec and spec.owner, 'Unknown owner'),
        evaluated = 'UNKNOWN',
        dispatched = 'NOT_DISPATCHED',
        observed_landed = 'UNKNOWN',
        reason = 'Quick Check has not evaluated this feature.',
        detail = 'not_evaluated',
    }
end

function M.run(spec)
    local out = result(spec)
    if type(spec) ~= 'table' or type(spec.evaluate) ~= 'function' then
        out.evaluated, out.reason, out.detail = 'BLOCKED', 'No local, no-write evaluator is available for this check.', 'evaluator_missing'
        return out
    end
    local ok, probe = pcall(spec.evaluate)
    if not ok or type(probe) ~= 'table' then
        out.evaluated, out.reason, out.detail = 'FAILED', 'Quick Check could not evaluate locally; no command was sent.', 'evaluator_failed'
        return out
    end
    local state = tostring(probe.state or 'UNKNOWN'):upper()
    if STATES[state] ~= true then
        out.evaluated, out.reason, out.detail = 'FAILED', 'Quick Check received an invalid local result; no command was sent.', 'invalid_result'
        return out
    end
    if probe.dispatched ~= nil and probe.dispatched ~= 'NOT_DISPATCHED' then
        out.evaluated, out.reason, out.detail = 'FAILED', 'Quick Check rejected a result that reported dispatch; no command was sent by this check.', 'dispatch_contract'
        return out
    end
    out.evaluated = state
    out.reason = text(probe.reason, 'No additional local detail is available.')
    out.detail = detail(probe.code, 'local_result')
    return out
end

return M
