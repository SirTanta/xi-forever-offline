--[[
gr_speech.lua: the Speech tab, the SQUAD SPEAKER's window (docs/SQUAD_SPEAKER.md). OFF by default, per mate.

The MATES speak, in character, in party chat (the channel Squads uses for its mate lines), from gambit rows whose action is `say`. This tab
only shows and switches things; every word is chosen by the engine (core/server/gown_speak.lua) from hand-written templates. Nothing here
types in chat, and your own character never speaks.

  * a mate's speech switch (`!gown speak <slot> on|off`), default OFF
  * the speech gambits (Target + Condition + Action 'Say: <topic>'), each ON or OFF (`!gown row <slot> <id> on|off`), all OFF at the start
  * a switch per topic (`!gown speak <slot> mute <topic> on|off`), the seconds left on each topic's cooldown, and a Test line button
  * the optional Ollama refinement switch (`!gown speak refine on|off`); needs tools/speech/speak_refine.py running; nothing leaves the PC

It only sends strings that start with '!gown ' through the quiet queue (gr_gown.lua send), and reads the engine's [gown-speak] line.
No timer, no polling: the engine is asked once when the tab is first drawn for a mate, then it answers each command of its own.
]]

local SR = { VERSION = 1 }

local Ed, U, D = nil, nil, {}
local ST = {}   -- [slot] = { on, refine, muted = {topic=true}, said, last, ago, cd = {topic=secs}, at (clock when read), asked (clock) }

-- the topics: id, button text, what it is for (mirror of gown_speak.lua SP.TOPICS, same order)
SR.TOPICS = {
    { 'callout', 'Call-outs', 'Short call-outs of what I just did (Third Eye is up).' },
    { 'warning', 'Warnings', 'Warn the tank when the hate is slipping to me.' },
    { 'low_mp', 'Low MP', 'Say it when my MP runs low.' },
    { 'low_hp', 'Low HP', 'Ask for a cure when my HP runs low.' },
    { 'encounter', 'Encounters', 'A short briefing when a named foe starts (Fafnir).' },
    { 'finish', 'Finish calls', 'Call the finish when the foe is nearly dead.' },
    { 'restock', 'Restock', 'Say it once when the party enters a town and an item a Use line needs is running low.' },
}

-- the speech gambits, the same ids as gown_speak.lua SP.ROWS (the engine builds them; they are all OFF until you switch them on).
-- who = the target, cond = the condition in plain words, topic = the 'Say: <topic>' action
SR.ROWS = {
    { id = 'say_third_eye', who = 'Self', cond = 'Third Eye used', topic = 'callout', jobs = 'Samurai' },
    { id = 'say_hate_slip', who = 'Tank', cond = 'hate is slipping', topic = 'warning', jobs = 'everyone but tanks' },
    { id = 'say_low_mp', who = 'Self', cond = 'MP under 20%', topic = 'low_mp', jobs = 'mages' },
    { id = 'say_low_hp', who = 'Self', cond = 'HP under 30%', topic = 'low_hp' },
    { id = 'say_finish', who = 'Foe', cond = 'HP under 10%', topic = 'finish' },
    { id = 'say_restock', who = 'Self', cond = 'in town and an item I use is low', topic = 'restock' },
    { id = 'say_nobody_raise', who = 'Self', cond = 'you are down and nobody can cast Raise', topic = 'callout' },
    { id = 'say_fafnir', who = 'Foe', cond = 'is Fafnir', topic = 'encounter' },
}

local BAD = { 0.95, 0.45, 0.40, 1 }

local function t() return (Ed and Ed.theme) or {} end
local function clock() return D.clock and D.clock() or os.clock() end

function SR.init(deps) D = deps or {} end
function SR.attach(editor) Ed, U = editor, editor and editor.ui end

-- one plain sentence for a row (the same words the Gambits tab uses)
function SR.sentence(r)
    return string.format('%s: %s -> Say: %s', r.who, r.cond, (r.topic:gsub('_', ' ')))
end

-- ---------------------------------------------------------------- the engine's [gown-speak] line
local function kv_of(text)
    local out = {}
    for k, v in text:gmatch('([%w_]+)=(%S+)') do out[k] = v end
    return out
end

-- hand a chat line to the tab (the shell calls this next to the bridge's feed); true when it was a [gown-speak] line
function SR.feed(line, mode)
    if type(line) ~= 'string' or not line:find('[gown-speak]', 1, true) then return false end
    -- the engine's own line: it starts with the tag; someone's typing in a player chat mode never counts
    if mode ~= nil and (D.player_chat == nil or D.player_chat(mode)) and D.tag_first and not D.tag_first(line) then return false end
    local rest = line:match('%[gown%-speak%]%s*(.*)$')
    if not rest then return false end
    local kv = kv_of(rest)
    if kv.slot == nil or kv.slot == '-' then
        if kv.refine ~= nil then ST.refine = kv.refine == '1' end
        return true
    end
    local slot = tonumber(kv.slot)
    if slot == nil then return false end
    local s = ST[slot] or {}
    s.on, s.said, s.last, s.at = kv.on == '1', tonumber(kv.said) or 0, kv.last or '-', clock()
    s.ago = tonumber(kv.ago)
    if kv.refine ~= nil then ST.refine = kv.refine == '1' end
    s.muted = {}
    for topic in (kv.muted or ''):gmatch('[^,]+') do s.muted[topic] = true end
    s.cd = {}
    for topic, secs in (kv.cd or ''):gmatch('([%w_]+):(%d+)') do s.cd[topic] = tonumber(secs) end
    ST[slot] = s
    return true
end

-- seconds left on a topic's cooldown (the engine said it at s.at; it counts down here without asking again)
function SR.left(s, topic)
    local base = s and s.cd and s.cd[topic] or 0
    return math.max(0, math.floor(base - (clock() - (s.at or clock()))))
end

function SR.state(slot) return ST[slot] end
function SR.reset() ST = {} end

-- ---------------------------------------------------------------- commands (only '!gown speak ...' and '!gown row ...', quiet queue)
local function send(text)
    if not D.send then return false end
    return D.send(text .. ' machine') == true
end

function SR.ask(slot)
    local s = ST[slot] or {}
    s.asked = clock()
    ST[slot] = s
    return send('!gown speak ' .. tostring(slot) .. ' status')
end

function SR.set_on(slot, on) return send('!gown speak ' .. tostring(slot) .. (on and ' on' or ' off')) end
function SR.mute(slot, topic, on) return send('!gown speak ' .. tostring(slot) .. ' mute ' .. topic .. (on and ' on' or ' off')) end
function SR.test(slot) return send('!gown speak ' .. tostring(slot) .. ' test') end
function SR.set_refine(on) return send('!gown speak refine ' .. (on and 'on' or 'off')) end

-- the engine's row list of this mate: [id] = on (nil when she has not been read yet)
local function row_states(slot)
    local out = {}
    local st = D.state and D.state(slot) or nil
    for _, r in ipairs(st and st.rows or {}) do out[r.id] = r.on == 1 or r.on == true end
    return out
end

-- ---------------------------------------------------------------- the panel
-- a checkbox with its tooltip. A label that does not fit the panel (a long check line at a large text size, a narrow window) is not cut off at
-- the edge: the box is drawn alone and the words wrap beside it; a click on the words switches it too.
local function checkbox(g, label, on, tip)
    local buf = { on == true }
    local words, id = label:match('^(.-)(##.*)$')
    words = words or label
    local fh = g.GetFrameHeight and tonumber(g.GetFrameHeight()) or U.s(22)
    local fits = not (U.text_w and U.available) or U.text_w(words) + fh + U.s(12) <= U.available()
    if fits or words == '' then
        local changed = g.Checkbox(label, buf)
        if tip then U.tooltip(tip) end
        return changed and true or false, buf[1] == true
    end
    local changed = g.Checkbox(id, buf)
    if tip then U.tooltip(tip) end
    g.SameLine(0, U.s(4))
    U.wrapped(t().text or t().secondary, words)
    if tip then U.tooltip(tip) end
    if g.IsItemClicked and g.IsItemClicked(0) then
        buf[1] = not buf[1]
        changed = true
    end
    return changed and true or false, buf[1] == true
end

-- mate = the selected entry (slot 0 = your character). Returns true when drawn.
function SR.draw(mate)
    if not U then return false end
    local g = U.imgui()
    mate = type(mate) == 'table' and mate or { slot = 0 }
    local slot = mate.slot or 0
    U.colored(t().gold, 'Squad Speaker')
    g.SameLine(0, U.s(10))
    U.wrapped(t().muted, 'The mates speak in party chat. Off until you turn it on.')
    if slot == 0 then
        U.wrapped(t().muted, 'Your own character never speaks. Pick a squad mate to give her a voice.')
        return true
    end

    local s = ST[slot]
    if s == nil or (s.at == nil and (s.asked == nil or clock() - s.asked > 30)) then
        SR.ask(slot)
        s = ST[slot]
    end
    local known = s ~= nil and s.at ~= nil
    s = s or {}
    local name = tostring(mate.name or ('slot ' .. tostring(slot)))

    -- 1. her speech switch
    local changed, now_on = checkbox(g, name .. ' speaks##gr-spk-on', s.on == true,
        'Her voice. OFF by default. ON alone says nothing: a speech gambit below has to be ON as well.')
    if changed then
        s.on = now_on
        ST[slot] = s
        SR.set_on(slot, now_on)
    end
    g.SameLine(0, U.s(12))
    if not known then
        if s.asked ~= nil and clock() - s.asked > 6 then
            U.wrapped(t().muted, 'no answer yet: call her out and make her Active (asked again every 30 s)')
        else
            U.wrapped(t().muted, 'asking the engine ...')
        end
    elseif s.on then
        U.wrapped(t().ok, 'ON: speaks only through the gambits you switched on')
    else
        U.wrapped(t().muted, 'OFF: silent')
    end

    -- 2. the speech gambits
    g.Separator()
    U.wrapped(t().secondary, 'Speech gambits (each one is a line she follows; OFF until you switch it on)')
    local states = row_states(slot)
    local any = false
    for _, r in ipairs(SR.ROWS) do
        local known_row = states[r.id] ~= nil
        local ch, v = checkbox(g, SR.sentence(r) .. '##gr-spk-row-' .. r.id, states[r.id] == true,
            'Row ' .. r.id .. (r.jobs and ('  (' .. r.jobs .. ')') or '') .. '. The engine says each line at most once per situation.')
        if ch and D.row then D.row(slot, r.id, v) end
        if not known_row then g.SameLine(0, U.s(8)) U.wrapped(t().muted, '(not read yet or not for her job)') else any = true end
    end
    if not any and D.state and D.state(slot) == nil then
        U.wrapped(t().muted, 'Load her Gambit List first (the Gambits tab); then the switches here are read from the engine.')
    end

    -- 3. topics, cooldowns
    g.Separator()
    U.wrapped(t().secondary, 'Topics (switch one off to mute it for her; the number is the seconds until she may say it again)')
    for _, tp in ipairs(SR.TOPICS) do
        local muted = s.muted ~= nil and s.muted[tp[1]] == true
        local ch, v = checkbox(g, tp[2] .. '##gr-spk-t-' .. tp[1], not muted, tp[3])
        if ch then
            s.muted = s.muted or {}
            s.muted[tp[1]] = not v
            ST[slot] = s
            SR.mute(slot, tp[1], not v)
        end
        g.SameLine(0, U.s(10))
        local left = SR.left(s, tp[1])
        U.colored(left > 0 and t().gold or t().muted, left > 0 and (tostring(left) .. ' s') or 'ready')
    end

    -- 4. test, refine, last line
    g.Separator()
    if g.Button('Test line##gr-spk-test') then
        SR.test(slot)
        if Ed and Ed.say then Ed.say(name .. ' is asked for one test line in party chat.', 'warn') end
    end
    U.tooltip('She says one test line in party chat now (the one line you ask for by hand; the speed limits still apply).')
    g.SameLine(0, U.s(8))
    if g.Button('Refresh##gr-spk-refresh') then
        SR.ask(slot)
        if Ed and Ed.say then Ed.say('Asked the engine for ' .. name .. "'s speech state.", 'warn') end
    end
    U.tooltip('Reads her speech state from the engine once.')
    if known then
        U.colored(t().muted, string.format('Said %d line(s)%s', s.said or 0,
            (s.last and s.last ~= '-') and string.format('; last: %s%s', s.last, s.ago and string.format(', %d s ago', s.ago) or '') or ''))
    end
    local ch, v = checkbox(g, 'Ollama refinement (all mates)##gr-spk-refine', ST.refine == true,
        'OFF by default. A local Ollama model may reword a line the NEXT time that topic fires. Needs tools/speech/speak_refine.py running. No answer means the written line. Nothing leaves this PC.')
    if ch then
        ST.refine = v
        SR.set_refine(v)
    end
    U.wrapped(t().muted, 'Lines are written by hand per job and topic, at most 80 characters, one per 8 s per mate and 3 a minute for the squad.')
    if s.err then U.wrapped(BAD, tostring(s.err)) end
    return true
end

return SR
