-- Read-only, fail-closed level-aware template preview.
-- Callers must supply verified ruleset and level/sync facts. This module never
-- reads game state, chooses a ruleset, mutates a list, activates anything, or dispatches.
local M = { VERSION = 1, RETAIL = 'Retail', PHOENIX = 'Phoenix' }
local RULESET = { Retail = true, Phoenix = true }

local function level(v)
    v = tonumber(v)
    if v == nil or v % 1 ~= 0 or v < 1 or v > 99 then return nil end
    return v
end

local function refused(reason)
    return { status = 'REFUSED', reason = reason, rows = {} }
end

function M.context(facts)
    if type(facts) ~= 'table' then return nil, 'facts_missing' end
    local ruleset = facts.ruleset
    if RULESET[ruleset] ~= true or facts.ruleset_verified ~= true then return nil, 'ruleset_unverified' end
    local main = level(facts.main_level)
    if main == nil or facts.level_verified ~= true then return nil, 'level_unverified' end
    if facts.sync_verified ~= true then return nil, 'sync_unverified' end
    if facts.synced == false then
        return { ruleset = ruleset, main_level = main, effective_level = main, synced = false }
    end
    if facts.synced == true then
        local sync = level(facts.sync_level)
        if sync == nil then return nil, 'sync_level_unverified' end
        return { ruleset = ruleset, main_level = main, effective_level = math.min(main, sync), synced = true, sync_level = sync }
    end
    return nil, 'sync_state_unverified'
end

function M.preview(facts, catalog)
    local ctx, why = M.context(facts)
    if not ctx then return refused(why) end
    if type(catalog) ~= 'table' then return refused('catalog_missing') end
    local data = catalog[ctx.ruleset]
    if type(data) ~= 'table' or data.verified ~= true or type(data.rows) ~= 'table' then
        return refused('ruleset_data_unverified')
    end
    local rows = {}
    for i, candidate in ipairs(data.rows) do
        local unlock = type(candidate) == 'table' and level(candidate.unlock_level) or nil
        if type(candidate) ~= 'table' or type(candidate.id) ~= 'string' or unlock == nil then
            return refused('catalog_invalid')
        end
        local available = ctx.effective_level >= unlock
        rows[i] = {
            id = candidate.id,
            unlock_level = unlock,
            eligible = available,
            state = available and 'AVAILABLE' or 'FALLBACK',
            fallback = available and nil or (candidate.fallback or 'NO_FIRE'),
        }
    end
    return {
        status = 'PREVIEW',
        ruleset = ctx.ruleset,
        main_level = ctx.main_level,
        effective_level = ctx.effective_level,
        synced = ctx.synced,
        rows = rows,
    }
end

return M
