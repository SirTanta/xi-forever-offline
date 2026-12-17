-- First-run question (0.1.5,): the first time Gambits Revamped opens, ask once whether to
-- choose the shipped default gambits. Pure decision logic: no file, network or game-command calls.
-- Yes only selects the shipped default set; it activates nothing. Press Activate to turn it on.
-- No leaves the shipped behaviour exactly as it is. Nothing changes without the player's answer.
local M = { VERSION = 1, DEFAULT_TIER = 'intermediate' }

M.TITLE = 'Turn on the default gambits?'
M.BODY = 'Gambits Revamped ships a ready set of gambits for every job. Yes chooses it for your mates; it is not switched on until you press Activate Gambits Revamped. Your own character is not automated: Automate my character stays OFF until you start it. No leaves everything as it is. You are asked once.'
M.YES_NOTE = 'Default gambits chosen. Press Activate Gambits Revamped to turn them on; nothing has been switched on yet. Automate my character stays OFF.'
M.NO_NOTE = 'Left as shipped. Nothing was changed.'

-- answer is the stored value: '' (never asked), 'yes' or 'no'. Anything else counts as not asked.
function M.should_ask(answer)
    return answer ~= 'yes' and answer ~= 'no'
end

-- Returns the answer to store and what to do. effect.tier is set only for 'yes'; effect.activate is always false.
function M.decide(choice)
    if choice == 'yes' then
        return 'yes', { tier = M.DEFAULT_TIER, activate = false, note = M.YES_NOTE }
    elseif choice == 'no' then
        return 'no', { tier = nil, activate = false, note = M.NO_NOTE }
    end
    return '', { tier = nil, activate = false, note = nil }
end

-- Settings value cleaner: only '', 'yes' or 'no' survive a load.
function M.clean(value)
    return (value == 'yes' or value == 'no') and value or ''
end

return M
