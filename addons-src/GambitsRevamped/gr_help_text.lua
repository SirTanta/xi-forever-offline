--[[
gr_help_text.lua: every explanation the help bar (the '?' strip above the gambit area) shows, in ONE table. Pure Lua.

The help bar is FFXII's help window: whatever the mouse or the keyboard cursor is on is explained there, in short plain words.
Line 1 = what it is / what it does. Line 2 = the context (the list name, the character). A text with %s / %d is a format:
H.fmt('key', ...) fills it. gr_editor.lua's tooltip() also feeds the help bar (the tooltip text is shown there when nothing in
this table is more specific), so nothing hoverable is without a text.
]]

local H = {}

H.T = {
    -- toolbar
    save            = 'Save your changes to this Gambit List.',
    save_n          = 'Save your %d changes to this Gambit List.',
    save_none       = 'Nothing to save yet. Change a gambit first.',
    toggle          = 'Switch the selected gambit on or off.',
    move            = 'Pick up the selected gambit and carry it with Up and Down. Enter drops it, Esc puts it back.',
    move_on         = 'Carrying a gambit: Up and Down move it, Enter drops it here, Esc puts it back.',
    more            = 'More choices: Apply live, Show engine rows, Spacing, Animations, Refresh, References and BG Wiki.',
    more_apply      = 'On: Save also sends the changes to the engine. Off: Save only writes the file.',
    more_engine     = 'Also list the engine\'s shared gambits (camp, town, food, rest).',
    more_spacing    = 'How tightly the gambit bars are packed.',
    more_anim       = 'Lists and bars slide in from the side. Turn this off to show them at once.',
    more_refresh    = 'Ask the engine again for the gambits it runs now.',
    more_refs       = 'Open the References notes.',
    more_wiki       = 'Open the BG Wiki lookup.',
    discard         = 'Throw away the changes you have not saved.',
    keep_editing    = 'Go back to the gambits without saving or discarding.',
    guard           = 'You have unsaved changes. Save them, or Discard them.',
    state_chip      = 'The last saved copy of this Gambit List. "Not applied yet" means it is saved in your file but the engine is not running it: press Activate to send it.',
    state_chip_none = 'This Gambit List has not been saved by you yet.',
    -- list
    row             = '%s',
    on_off          = 'Switch this gambit on or off.',
    cond_half       = 'Change the target and condition.',
    act_half        = 'Change which action is performed.',
    arrow           = 'Change which action is performed.',
    up              = 'Move this gambit up one place.',
    down            = 'Move this gambit down one place.',
    tier_dot        = 'Starter, Standard or Full: the level of list this gambit belongs to.',
    tier_help       = 'What the coloured dot at the end of each gambit means: Starter, Standard or Full.',
    empty_slot      = 'Empty slot: choose a target and condition to add a gambit.',
    new_wait_action = 'Now choose the action for this new gambit.',
    new_wait_cond   = 'Now choose the target and condition for this new gambit.',
    clear           = 'Clear this gambit of your own. A shipped gambit can only be switched off.',
    restore         = 'Bring this shipped gambit back to its original words.',
    grey            = 'Your character cannot use this gambit: %s.',
    header          = 'Your gambit list: the gambits are read from the top down, the first that can act acts.',
    -- left / right lists
    list_cond       = 'Pick a target and condition. Esc closes the list.',
    list_act        = 'Pick an action. Esc closes the list.',
    group           = '%s',
    -- left column
    set_level       = 'Use the %s list: %s',
    set_live        = 'The list your character runs now.',
    set_copy        = 'A named copy of your list. It runs nothing until you press Use this copy.',
    new_copy        = 'Make a named copy of your current list.',
    -- player
    automation_on   = 'Automation is on for this job. Click to stop it at once.',
    automation_off  = 'Automation is off for this job. Click to start it.',
    automation_wait = 'Waiting for the engine to confirm the automation switch.',
    automate_check  = 'Let your own character act on this list. Off by default for every job. Only you switch it.',
    -- mates
    mate_card       = '%s: %s.',
}

-- generic wordings for the pieces of a condition line (the left list)
H.COND = {
    target_only = 'Target %s.',
    hp_below    = 'Target %s whose HP is under %d%%.',
    hp_above    = 'Target %s whose HP is over %d%%.',
    mp_below    = 'When your MP is under %d%%.',
    mp_above    = 'When your MP is over %d%%.',
    tp          = 'When your TP is %d or more.',
    has         = 'Target %s that has the %s effect.',
    lacks       = 'Target %s that does not have the %s effect.',
    plain       = '%s',
}

function H.get(key) return H.T[key] end

function H.fmt(key, ...)
    local t = H.T[key]
    if t == nil then return nil end
    if select('#', ...) == 0 then return t end
    local ok, out = pcall(string.format, t, ...)
    return ok and out or t
end

-- every key (for the test that nothing is empty)
function H.keys()
    local out = {}
    for k in pairs(H.T) do out[#out + 1] = k end
    table.sort(out)
    return out
end

return H
