--[[
xk_speak_ui.lua: the speech switches of xikit: what a mate may talk about and the command lines of the switches. Model only (no ImGui):
the window draws the rows, this file knows the topics and builds the lines, so two addons show the same words and send the same lines.

  S.TOPICS                      { id, label, tip } in window order
  S.profile_line(slot, on)      the line of the per mate Speech dropdown
  S.topic_line(slot, topic, on) the line of one topic switch (the topic stays on or off for that mate)
  S.chat_line(state)            the squad wide chat switch: 'on' | 'off' | 'test'
  S.speaker_line(slot, on)      the Squad Speaker of one mate (the topics below), off until switched on
  S.at_line(on)                 auto-translate phrases in the mates' lines, squad wide (on until switched off)
  S.speaker_on(prof)            reads the profile table the server sent: is the Speaker on for that mate
  S.topic_on(prof, topic)       the topic is not muted for that mate
  S.uses_set(prof)              { item key = true } the items that mate may use from the player's bag
Nothing here types in chat for the player and nothing is sent on a timer.
]]

local S = { VERSION = 1 }

S.TOPICS = {
    { id = 'callout', label = 'Call-outs', tip = 'Short call-outs of what the mate just did.' },
    { id = 'warning', label = 'Warnings', tip = 'Warn the tank when the hate is slipping.' },
    { id = 'low_mp', label = 'Low MP', tip = 'Say it when the mate runs low on MP.' },
    { id = 'low_hp', label = 'Low HP', tip = 'Ask for a cure when the mate runs low on HP.' },
    { id = 'encounter', label = 'Encounters', tip = 'A short briefing when a named foe starts.' },
    { id = 'finish', label = 'Finish calls', tip = 'Call the finish when the foe is nearly dead.' },
    { id = 'restock', label = 'Restock', tip = 'Say it once when the party enters a town and an item is running low.' },
}
S.TOPIC_SET = {}
for _, t in ipairs(S.TOPICS) do S.TOPIC_SET[t.id] = true end

function S.profile_line(slot, on)
    return string.format('!squad profile %d speech %s', tonumber(slot) or 0, on and 'on' or 'off')
end

function S.topic_line(slot, topic, on)
    if not S.TOPIC_SET[topic] then return nil end
    return string.format('!squad profile %d say %s %s', tonumber(slot) or 0, topic, on and 'on' or 'off')
end

function S.chat_line(state)
    if state ~= 'on' and state ~= 'off' and state ~= 'test' then return nil end
    return '!squad chat ' .. state
end

function S.speaker_line(slot, on)
    return string.format('!squad profile %d say %s', tonumber(slot) or 0, on and 'on' or 'off')
end

function S.at_line(on) return '!squad profile at ' .. (on and 'on' or 'off') end

function S.speaker_on(prof) return type(prof) == 'table' and prof.speaker == 'on' end

local function set_of(text)
    local out = {}
    for w in tostring(text or ''):gmatch('[^,]+') do out[w] = true end
    return out
end

function S.topic_on(prof, topic)
    if not S.TOPIC_SET[topic] then return false end
    return not set_of(type(prof) == 'table' and prof.muted or nil)[topic]
end

function S.uses_set(prof) return set_of(type(prof) == 'table' and prof.uses or nil) end

return S
