--[[
GambitsRevamped chat transport: sends the menu's `!gown ...` commands through a rate limited queue and keeps the addon's own
traffic out of the chat window. Pure Lua (no Ashita calls): the entry file gives it a clock, a raw sender and the player's name,
and calls tick() once a frame and on_text() for every chat line. Tested in tests/ui/test_chat_quiet.py.

Why: the stock client echoes every typed or queued `!gown status` as "Name : !gown status", and the server answers with
printToPlayer lines, each one with a "----== SystemMessage ==----" header line before it. Polling every 5 s filled the chat.
The old addon (GambitsV2/transport.lua) solved the same thing by recognising only its own lines; this does the same.

Sending
  * The raw sender (entry file) is the xikit transport: a hidden chat packet or the channel packet, never a typed line (see
    core/shared/xikit/xk_transport.lua); only when no packet can be built does the typed /say line go, and its echo is hidden as below.
  * enqueue(text) puts one command in a FIFO queue; an identical command that is still waiting is not queued twice (a status
    request pressed three times is one request). tick() sends at most one command per `interval` seconds (default and minimum
    1.5: the server rate-limits GP_CLI_COMMAND_CHAT_STD, seen in xi_map.log) and only while in_game() is true and the chat
    input is not open. A due line that may not go yet is "held": held() names it, how long, and why.
  * At most T.QUEUE_MAX (3) commands wait. Status requests coalesce: `!gown status machine` (every mate) replaces any waiting
    `!gown status <slot> machine`, and a slot request is not queued while the all-mates one waits. A full queue first drops a waiting
    status request (it is asked again by the next one) to make room for a command; else the new line is refused.
  * Every sent command is remembered for 10 s so its echo can be recognised.

What is hidden (only when hide is on and debug is off; on_text returns true = set e.blocked)
  1. The client echo of OUR command: "<own name> : <exact command text>" within 10 s of sending it, once per send. A line the player
     types by hand is only hidden if it is the same text inside that window and a send is still waiting for its echo (one echo is
     consumed per send, so a second identical line the player typed stays visible).
  2. Machine lines: text starting with [gown-status] [gown-row] [gown-ack] [gown-camp] [gown-error] [gown-suggest] [gown-version]
     [gown-recast] [gown-push] (any [gown-<tag>]). They are the engine's reply format and carry no player text.
  3. Reply window: for 3 s after a send (each hidden line extends it by 1.5 s, at most 8 s after the last send) the plain "[gown] ..."
     human lines and the "----== SystemMessage ==----" header lines are hidden too. Outside a window a plain [gown] line or a header
     is never touched: it is not attributable to this addon.
  Chat modes that carry other players' typing (say, tell, party, linkshell, shout, yell, emote) are never hidden, except the exact
  echo of our own command in rule 1.
debug mode (/gambit echo debug) and hide off (/gambit echo off) show everything; debug also prints every command sent.

QUIET filter, default ON, its own switch: hides the engine and Squads system lines so the chat stays readable.
/gambit quiet on|off|list. It hides, at ANY time (not only in the reply window), the server's System lines whose text starts with one
of the T.QUIET entries below: the engine's [gown] / [gown-*] lines, the Squads tags and machine lines ([squad], [Squad], squadpanel:,
squadsheet:, GSQ|, TGST|), 'Gambits: ...', '<name>: Gambits off, follows you ...', Squads' call / dismiss replies, the
"----== SystemMessage ==----" header lines, the client's ">> /say !gown|!gsq|!squad panel|sheet" echo lines, and, within 3 s of a line
this addon sent, "...A command error occurred." and the ">> /ma|/ja|/ws|/ra" echo. It never touches player chat (say, tell, party,
linkshell, shout, yell, emote: the mates' own party-chat lines stay), battle messages or the game's own system messages (zone, items,
"You cannot ..."): none of those start with an entry. /gambit quiet off (or /gambit echo debug) shows everything. docs/CHAT_MESSAGES.md
lists every server-to-chat line and which entry hides it.
]]

local T = {}
T.__index = T

T.INTERVAL = 1.5 -- seconds between two sent commands (never lower: the server rate-limits chat commands)
T.ECHO_WINDOW = 10 -- seconds a sent command can still produce its echo
T.REPLY_WINDOW = 3 -- seconds after a send in which plain [gown] lines and headers are ours
T.REPLY_EXTEND = 1.5 -- every hidden line keeps the window open this long
T.REPLY_MAX = 8 -- the window never reaches past this many seconds after the last send
T.QUEUE_MAX = 3 -- never more than this many commands waiting
-- (quiet fast save) the lines of ONE Save batch (gr_gown.rule_lines with two or more `!gown rule` lines) leave this far apart,
-- not T.INTERVAL: a 30 row Save took over a minute. The server's own limit is GP_CLI_COMMAND_CHAT_STD = 200 ms in
-- network.PACKET_RATE_LIMITS (upstream settings/default/network.lua), so 0.5 s keeps 2.5 times that margin. A raised /gambit interval
-- raises it too (interval / 3, never below this).
T.BATCH_INTERVAL = 0.5

-- The only non-!gown lines this queue sends: the recall that Activate Gambits Revamped needs when a mate was called before the load
-- (ownership is spawn-only). Never `!squad reapply` (Squads then applies its own Rule Set).
T.SQUAD_LINES = { ['!squad dismiss'] = true, ['!squad call all'] = true }

-- true for a string this queue may send: a !gown command or one of T.SQUAD_LINES
function T.sendable(text)
    return type(text) == 'string' and (text:sub(1, 6) == '!gown ' or T.SQUAD_LINES[text] == true)
end

-- chat modes carrying other players' typing (low byte of e.mode)
T.PLAYER_CHAT = { [1] = true, [2] = true, [3] = true, [4] = true, [5] = true, [6] = true, [26] = true, [27] = true }

-- the bare text: colour codes (\30 or \31 plus one byte), a leading timestamp, surrounding blanks
-- (a live log: [gown-row] / [gown-status] / [gown-push] lines showed in chat and the push was never confirmed, so the
-- text this file was handed did not start with the tag after this cleanup. Any other control byte left over is dropped too, and a
-- short prefix without letters or digits in front of a [gown...] tag is skipped, see machine_text.)
local function plain(message)
    local t = tostring(message or '')
    t = t:gsub('%z', ''):gsub('[\30\31][^%[]', ''):gsub('\127[^%[]', ''):gsub('%c', ' ')
    t = t:gsub('^%s+', ''):gsub('^%[%d%d?:%d%d:%d%d%]%s*', '')
    return (t:gsub('%s+$', ''))
end
T.plain = plain

-- the same text with every control byte dropped and nothing else: a second reading of a line whose prefix confused plain()
local function plain_loose(message)
    local t = tostring(message or '')
    t = t:gsub('[%z\1-\31\127]', ' ')
    t = t:gsub('^%s+', ''):gsub('^%[%d%d?:%d%d:%d%d%]%s*', '')
    return (t:gsub('%s+$', ''))
end

-- the line from its [gown...] tag on, when the tag is the first word (at most 4 bytes of non-letters before it); nil otherwise.
-- "Bob : [gown-row] ..." keeps its name in front, so player typing never qualifies.
local function machine_text(text)
    local at = text:find('[gown', 1, true)
    if at == nil or at > 12 then
        return nil
    end
    if at > 1 and text:sub(1, at - 1):find('[%w:]') then
        return nil
    end
    return text:sub(at)
end
T.machine_text = machine_text

local function is_header(text)
    if #text > 48 then
        return false
    end
    -- "----== SystemMessage ==----" and "---- System Message ----" (nothing but dashes, equals signs, blanks and the two words)
    return text:lower():gsub('[^%a]', '') == 'systemmessage'
end
T.is_header = is_header

-- true when this chat line is the engine's machine reply ("[gown-status] ...", any [gown-<tag>]) or a SystemMessage header line:
-- those are never shown, in any chat mode, with quiet / hide on or off (the entry file also uses it before the transport exists).
-- Returns 'machine' | 'header' | nil, and the text of the line from its tag on.
-- one chat message can carry several lines: the server sends "----== SystemMessage ==----" and the [gown-*] line as ONE message
-- with a line break between them (seen in a live chat), and the timestamp addon stamps each part. Such a message is hidden
-- when every line in it is a header or a machine line.
local function each_line_hidden(src)
    local any, kind_seen, text_seen = false, nil, nil
    for part in (tostring(src) .. '\n'):gmatch('([^\r\n\7]*)[\r\n\7]') do
        local p1, p2 = plain(part), plain_loose(part)
        if p1 ~= '' or p2 ~= '' then
            any = true
            local hit = nil
            for _, text in ipairs({ p1, p2 }) do
                local tagged = machine_text(text)
                if tagged ~= nil and tagged:match('^%[gown%-%a+%]') then hit = 'machine' text_seen = tagged break end
                if is_header(text) then hit = hit or 'header' end
            end
            if hit == nil then return nil end
            if hit == 'machine' then kind_seen = 'machine' elseif kind_seen == nil then kind_seen = 'header' text_seen = text_seen or p1 end
        end
    end
    if not any then return nil end
    return kind_seen, text_seen
end
T.each_line_hidden = each_line_hidden

-- the lines of a chat message that holds two or more non-blank lines, or nil (a single line is judged as it is)
function T.split_message(...)
    for _, src in ipairs({ ... }) do
        if type(src) == 'string' and src:find('[\r\n\7]') then
            local parts = {}
            for part in (src .. '\n'):gmatch('([^\r\n\7]*)[\r\n\7]') do
                if plain(part) ~= '' then parts[#parts + 1] = part end
            end
            if #parts >= 2 then return parts end
        end
    end
    return nil
end

-- The client delivers the wrapped CONTINUATION of one long [gown-status] / [gown-row] line as separate text_in lines that do not
-- start with [gown-. gap = seconds since the last hidden machine line or tail (nil: none). Strict on purpose, human text stays:
--  * within T.CONT_WINDOW: the line starts with a machine key (key=value), and has no "Name : " / "(Name) " dialogue shape;
--  * within T.CONT_MID (a tail that starts mid-token): one token with no "=" (letters, digits, _ . , ; only) followed by tokens that
--    all contain "=", e.g. "uads mid=1 nseq=1".
T.CONT_WINDOW = 1.5
T.CONT_MID = 0.4
function T.is_continuation(text, gap)
    if gap == nil or gap < 0 or gap > T.CONT_WINDOW or type(text) ~= 'string' or text == '' then
        return false
    end
    if text:find('^%b()%s') or text:find('^[^=%s]+%s+:%s') or text:find('^%[') then
        return false
    end
    if text:find('^[%a_][%w_%.]*=') then
        return true
    end
    if gap <= T.CONT_MID then
        local first, rest = text:match('^([%w_%.%(%),;]+)%s+(.+)$')
        if first ~= nil and not first:find('=', 1, true) then
            for tok in rest:gmatch('%S+') do
                if not tok:find('^[%a_][%w_%.]*=') then
                    return false
                end
            end
            return true
        end
    end
    return false
end

function T.always_hidden(message, modified)
    for _, src in ipairs({ message, modified }) do
        if type(src) == 'string' and src:find('[\r\n\7]') then
            local kind, text = each_line_hidden(src)
            if kind then return kind, text end
        end
    end
    for _, src in ipairs({ message, modified }) do
        if type(src) == 'string' and src ~= '' then
            for _, text in ipairs({ plain(src), plain_loose(src) }) do
                local tagged = machine_text(text)
                if tagged ~= nil and tagged:match('^%[gown%-%a+%]') then
                    return 'machine', tagged
                end
                if is_header(text) then
                    return 'header', text
                end
            end
        end
    end
    return nil
end

-- the QUIET entries (docs/CHAT_MESSAGES.md). kind: 'prefix' = the line starts with p (plain text); 'pattern' = a Lua pattern;
-- fwd = true: an engine line, re-shown by gr_echo.lua as a local echo line (the reply to a typed command);
-- 'echo' = a client echo line (pattern), hidden in any chat mode since it is the client's own; 'recent' = a pattern that is hidden only
-- within T.QUIET_RECENT seconds of a line this addon sent. Every 'prefix' / 'pattern' entry needs a non-player chat mode.
T.QUIET_RECENT = 3
T.QUIET = {
    { kind = 'prefix', p = '[gown', fwd = true, what = 'Gambits engine: [gown] replies and [gown-*] machine lines' },
    { kind = 'prefix', p = 'Gambits:', fwd = true, what = 'Gambits engine: load / stop summaries' },
    { kind = 'prefix', p = 'GambitsRevamped:', fwd = true, what = 'GambitsRevamped engine: load / stop summaries (the server prints this prefix now)' },
    { kind = 'prefix', p = 'Gambits mode:', fwd = true, what = 'Gambits engine: Gambits mode: ... (!gown mode gambits)' },
    { kind = 'prefix', p = 'Squads mode:', fwd = true, what = 'Gambits engine: Squads mode: ... (!gown mode squads)' },
    { kind = 'pattern', p = '^[^:]+: Gambits off, follows you', fwd = true, what = 'Gambits engine: <name>: Gambits off, follows you ...' },
    { kind = 'pattern', p = '^[^:]+: Stopped %(still Gambits%)', fwd = true, what = 'Gambits engine: <name>: Stopped (still Gambits) ...' },
    { kind = 'pattern', p = '^[^:]+: Gambits stopped %(still Gambits%)', fwd = true, what = 'Gambits engine: <name>: Gambits stopped (still Gambits) ...' },
    { kind = 'pattern', p = '^[^:]+: Squad Action on, Squads runs her again', fwd = true, what = 'Gambits engine: <name>: Squad Action on ...' },
    { kind = 'prefix', p = '[squad]', what = 'Squads: [squad] lines' },
    { kind = 'prefix', p = '[Squad] ', what = 'Squads: [Squad] notes from the chat sidecar' },
    { kind = 'prefix', p = 'squadpanel:', what = 'Squads: squadpanel: machine lines (the Squads menu reads them)' },
    { kind = 'prefix', p = 'squadsheet:', what = 'Squads: squadsheet: machine lines' },
    { kind = 'prefix', p = 'GSQ|', what = 'Squads: GSQ| Gambit List editor answers' },
    { kind = 'prefix', p = 'TGST|', what = 'Squads: TGST| target status lines' },
    { kind = 'pattern', p = '^%S+ is already with you%.$', what = 'Squads: <name> is already with you.' },
    { kind = 'pattern', p = '^%S+ has been dismissed%.$', what = 'Squads: <name> has been dismissed.' },
    { kind = 'pattern', p = '^Your trusts and squad mates have been dismissed%.$', what = 'Squads: Your trusts and squad mates have been dismissed.' },
    { kind = 'pattern', p = '^[-=%s]*SystemMessage[-=%s]*$', what = 'the ----== SystemMessage ==---- header lines' },
    { kind = 'echo', p = '^>>%s*/say%s+!gown', what = 'echo: >> /say !gown ...' },
    { kind = 'echo', p = '^>>%s*!gown', what = 'echo: >> !gown ...' },
    { kind = 'echo', p = '^>>%s*/say%s+!', what = 'echo: >> /say !... (any bang command the addon or you typed)' },
    { kind = 'echo', p = '^>>%s*!', what = 'echo: >> !... (any bang command)' },
    { kind = 'echo', p = '^>>%s*/say%s+!gsq', what = 'echo: >> /say !gsq ...' },
    { kind = 'echo', p = '^>>%s*/say%s+!squad%s+panel', what = 'echo: >> /say !squad <panel> (the Squads menu poll)' },
    { kind = 'echo', p = '^>>%s*/say%s+!squad%s+sheet', what = 'echo: >> /say !squad <sheet> (the Squads menu)' },
    { kind = 'recent', p = '^%.%.%.%s*A command error occurred', what = '...A command error occurred. (3 s after a line of this addon)' },
    { kind = 'recent', p = '^>>%s*/ma%s', what = 'echo: >> /ma ... (3 s after a line of this addon)' },
    { kind = 'recent', p = '^>>%s*/ja%s', what = 'echo: >> /ja ... (3 s after a line of this addon)' },
    { kind = 'recent', p = '^>>%s*/ws%s', what = 'echo: >> /ws ... (3 s after a line of this addon)' },
    { kind = 'recent', p = '^>>%s*/ra%s', what = 'echo: >> /ra ... (3 s after a line of this addon)' },
}

-- ("when I pressed Activate Gambits Revamped that nasty background noise came back") the lines hidden only for T.ACT_WINDOW seconds
-- after this addon itself sent Activate Gambits Revamped / Call squad / Stop all / a load (or while the Activate Gambits Revamped flow runs): everything the
-- recall produces that is not an error. Strings from squad.lua (call / dismiss), squad_rulesets.lua (tell()), the client's party notices.
-- Errors (Your party is full., Could not call ...) and battle / player chat stay visible. kind = 'act' (pattern) or 'actecho' (client echo).
T.ACT_WINDOW = 15
T.ACT_QUIET = {
    { kind = 'act', p = '^Squad: the Rule Set chosen for your', what = 'Squads: Rule Set warning at call (the Rule Set chosen ... is no longer usable)' },
    { kind = 'act', p = '^Squad: Rule Set %d+ %(', what = 'Squads: Rule Set N (...) has no rule the mate can use' },
    { kind = 'act', p = 'left out this call', what = 'Squads: ... left out this call: <rule> needs level N' },
    { kind = 'act', p = '^%[?%a*%]?%s*Rule Sets?:', what = 'Squads: Rule Sets: ... lines' },
    { kind = 'act', p = '^Squad:%s', what = 'Squads: Squad: ... notes at call' },
    { kind = 'act', p = '^%S+ joins the party%.?$', what = 'party notice: <name> joins the party (the recall)' },
    { kind = 'act', p = '^%S+ has joined the party%.?$', what = 'party notice: <name> has joined the party (the recall)' },
    { kind = 'act', p = '^%S+ leaves the party%.?$', what = 'party notice: <name> leaves the party (the recall)' },
    { kind = 'act', p = '^%S+ has left the party%.?$', what = 'party notice: <name> has left the party (the recall)' },
    { kind = 'act', p = '^%S+ is no longer in the party%.?$', what = 'party notice: <name> is no longer in the party' },
    { kind = 'act', p = '^%S+ cannot use the chosen weapon skill now', what = 'Squads: <name> cannot use the chosen weapon skill now (once per call)' },
    { kind = 'actecho', p = '^>>%s*/say%s+!squad', what = 'echo: >> /say !squad ... (the recall of Activate Gambits Revamped / Call squad)' },
    { kind = 'actecho', p = '^>>%s*!squad', what = 'echo: >> !squad ... (the recall of Activate Gambits Revamped / Call squad)' },
    { kind = 'actecho', p = '^%.%.%.%s*A command error occurred', what = '...A command error occurred. (during Activate Gambits Revamped / Call squad)' },
}

-- the QUIET entry a line matches, or nil. text = plain(), player_chat = the line came in a player chat mode, recent = seconds since this
-- addon last sent a line.
local function quiet_match(text, player_chat, recent, act)
    local echo = text:sub(1, 2) == '>>'
    if player_chat and not echo then
        return nil
    end
    for _, q in ipairs(T.QUIET) do
        if q.kind == 'prefix' then
            if text:sub(1, #q.p) == q.p then
                return q
            end
        elseif q.kind == 'pattern' then
            if text:match(q.p) then
                return q
            end
        elseif q.kind == 'echo' then
            if echo and text:match(q.p) then
                return q
            end
        elseif q.kind == 'recent' then
            if recent ~= nil and recent <= T.QUIET_RECENT and text:match(q.p) then
                return q
            end
        end
    end
    if act then
        for _, q in ipairs(T.ACT_QUIET) do
            if q.kind == 'actecho' then
                if echo and text:match(q.p) or (q.p:sub(1, 5) == '^%.%.%.' and text:match(q.p)) then
                    return q
                end
            elseif not echo and text:match(q.p) then
                return q
            end
        end
    end
    return nil
end
T.quiet_match = quiet_match

-- (the pattern lists never keep up, new server lines keep appearing) STRATEGY CHANGE: hide by CHAT MODE.
-- The server's player:printToPlayer(msg) default is xi.msg.channel.SYSTEM_1 (6); Squads also uses SYSTEM_3 (29) for mate lines and
-- SYSTEM_2 (7) is login text. The client files them under its basic system message modes (T.SERVER_MODES). While quiet is ON, EVERY
-- line in those modes is hidden except a small allowlist of real game messages that share them (T.ALLOW) and the addon's own echo
-- lines (gr_echo.lua, checked before this runs). Tells, party chat and every other mode are never touched. docs/CHAT_MESSAGES.md has
-- the inventory. hideServerSystem(mode, text) returns the reason key ('mode 121') or nil; it is self-contained.
T.SERVER_MODES = { [121] = 'system (printToPlayer SYSTEM_1)', [7] = 'system 2 (login, announcements)', [29] = 'system 3 (printToPlayer SYSTEM_3)' }
T.ALLOW = {
    '^You obtain', '^You find', '^You cannot', '^You can%.?t', '^You are unable', '^You do not', '^You must', '^You have no',
    '^You learn', '^You receive', '^You gain', '^You lose', '^You are now', '^You are no longer', '^You can now', '^You were',
    '^Unable to', '^Cannot', '^Welcome', '^Level %d', '^Experience', '^Limit points', '^Merit', '^Capacity',
    '^[%w_]+ attains level', '^[%w_]+ reaches level', '^[%w_]+ learns', '^[%w_]+ gains', '^[%w_]+ obtains', '^[%w_]+ lots',
    '^[%w_]+ : ', -- a speaker line ("the bard: Cure incoming."): the mates' own words
    '^Your party', '^Could not call', '^Your inventory', '^Your .- is full', '^Your .- is now',
    -- battle lines the client may file under the same mode: never hidden
    ' casts ', ' dodges', ' hits ', ' misses', ' takes %d+ points', ' defeats ', ' is defeated', ' uses ', ' recovers ', ' readies ',
    ' starts casting', ' gains the effect', ' effect wears off', ' resists', ' evades', ' parries', ' is paralyzed', ' scores a',
}
-- OFF: hiding by chat mode swallowed purchase and EXP messages. Quiet hides only the lines it knows (T.QUIET).
T.HIDE_BY_MODE = false
local function hideServerSystem(mode, text)
    local m = tonumber(mode)
    if not T.HIDE_BY_MODE or m == nil or T.SERVER_MODES[m % 256] == nil then
        return nil
    end
    for _, a in ipairs(T.ALLOW) do
        if text:match(a) then
            return nil
        end
    end
    return 'mode ' .. (m % 256)
end
T.hideServerSystem = hideServerSystem

-- o: now() clock, send(text) raw sender, in_game(), player_name(), input_open() (-> held, why), say(text), hide, debug, interval
function T.new(o)
    o = o or {}
    local self = setmetatable({}, T)
    self.now = o.now or os.clock
    self.raw = o.send or function() end
    self.in_game = o.in_game or function()
        return true
    end
    self.player_name = o.player_name or function()
        return nil
    end
    self.input_open = o.input_open or function()
        return false
    end
    self.say = o.say or function() end
    self.echo = o.echo -- gr_echo.lua: the activation / stop / load / rule lines are shown as local echo lines
    self.hide = o.hide ~= false
    self.quiet = o.quiet ~= false -- the QUIET filter, default on
    self.recent_send = o.recent_send -- seconds since this addon last sent any chat line (default: this queue's last send)
    self.debug = o.debug == true
    self.interval = math.max(T.INTERVAL, tonumber(o.interval) or T.INTERVAL)
    self.queue = {}
    self.fast = {} -- [text] = true: a waiting line of a Save batch (T:enqueue fast)
    self.last_send = -1000
    self.held_at, self.held_why = nil, nil -- the head of the queue is due but held (T:held)
    self.echoes = {} -- { text, at }, one per send waiting for its echo
    self.window_until = -1000
    self.window_cap = -1000
    self.push_on = false -- the engine confirmed [gown-push] on=1
    self.hidden = {} -- /gambit quiet list: lines hidden this session per mode / pattern
    self.last_bang = -1000 -- when a ">> /say !..." echo was last hidden
    self.act_until = -1000
    self.flow_active = o.flow_active -- optional fn() -> true while the Activate Gambits Revamped flow runs
    self.stats = { sent = 0, echo = 0, machine = 0, reply = 0, header = 0, quiet = 0, passed = 0, dropped = 0, cont = 0 }
    return self
end

function T:set_hide(on)
    self.hide = on ~= false
end

-- { { what, n } ... } sorted by count, for /gambit quiet list
function T:hidden_counts()
    local out = {}
    for what, n in pairs(self.hidden) do
        out[#out + 1] = { what = what, n = n }
    end
    table.sort(out, function(a, b)
        if a.n ~= b.n then
            return a.n > b.n
        end
        return a.what < b.what
    end)
    return out
end

-- the activation window: this addon just sent Activate Gambits Revamped / Call squad / Stop all / a load (secs, default T.ACT_WINDOW)
function T:begin_activation(secs, with_echo)
    local t = self.now() + (tonumber(secs) or T.ACT_WINDOW)
    if t > self.act_until then
        self.act_until = t
    end
    if with_echo and self.echo and self.echo.begin_flow then
        self.echo:begin_flow(t)
    end
end

function T:activation_open()
    if self.now() <= self.act_until then
        return true
    end
    if self.flow_active then
        local ok, v = pcall(self.flow_active)
        return ok and v == true
    end
    return false
end

function T:set_quiet(on)
    self.quiet = on ~= false
end

-- seconds since this addon last sent a chat line (any of its senders)
function T:since_send()
    local t = self.now()
    local s = t - self.last_send
    if self.recent_send then
        local ok, v = pcall(self.recent_send)
        if ok and tonumber(v) then
            s = math.min(s, tonumber(v))
        end
    end
    return s
end

function T:set_debug(on)
    self.debug = on == true
end

-- true when lines are being hidden right now
function T:hiding()
    return self.hide and not self.debug
end

function T:pending()
    return #self.queue
end

-- drop the waiting (not yet sent) lines for which fn(text) is true; returns how many went
function T:cancel(fn)
    local n = 0
    for i = #self.queue, 1, -1 do
        if fn(self.queue[i]) then
            table.remove(self.queue, i)
            n = n + 1
        end
    end
    return n
end

local function is_status(text)
    return text:match('^!gown status') ~= nil
end
local function is_status_all(text)
    return text == '!gown status machine' or text == '!gown status'
end
T.is_status = is_status

-- queue one command (front = ahead of everything waiting). false = refused (not sendable, an identical one is already waiting, a
-- slot status request while the all-mates one waits, or the queue is full of commands that are not status requests).
-- fast = a line of a Save batch: it leaves T:batch_interval() after the line before it instead of the full interval
function T:enqueue(text, front, fast)
    if not T.sendable(text) then
        return false
    end
    local ok = self:enqueue_plain(text, front)
    if ok and fast then
        self.fast[text] = true
    end
    return ok
end

-- the spacing of the lines of a Save batch (T.BATCH_INTERVAL, or interval / 3 when the player raised the interval)
function T:batch_interval()
    return math.max(T.BATCH_INTERVAL, self.interval / 3)
end

function T:enqueue_plain(text, front)
    for i = 1, #self.queue do
        if self.queue[i] == text then
            return false
        end
    end
    if is_status(text) then
        if is_status_all(text) then
            -- one request for every mate: the waiting per-slot requests are part of it
            for i = #self.queue, 1, -1 do
                if is_status(self.queue[i]) and self.queue[i]:match('^!gown status %d') then
                    table.remove(self.queue, i)
                    self.stats.dropped = self.stats.dropped + 1
                end
            end
        else
            for i = 1, #self.queue do
                if is_status_all(self.queue[i]) and text:match('^!gown status %d') then
                    return false -- the waiting all-mates request answers this slot too
                end
            end
        end
    end
    if #self.queue >= T.QUEUE_MAX then
        -- make room: a waiting status request goes (the newest state is asked again later); a command never pushes out a command
        local evict = nil
        for i = 1, #self.queue do
            if is_status(self.queue[i]) and not is_status(text) then
                evict = i
                break
            end
        end
        if evict == nil then
            self.stats.dropped = self.stats.dropped + 1
            return false
        end
        table.remove(self.queue, evict)
        self.stats.dropped = self.stats.dropped + 1
    end
    if front then
        table.insert(self.queue, 1, text)
    else
        self.queue[#self.queue + 1] = text
    end
    return true
end

-- ("The Dismiss All delay") lines that must go first and fast (Dismiss all: `!gown forget all machine`, then `!squad dismiss`).
-- They go to the FRONT in the given order; the waiting status requests are dropped (the newest state is asked again after); a full queue never
-- refuses them (T.QUEUE_MAX does not count them); and each leaves T:batch_interval() after the line before it, the first one too (the server's
-- own limit is 200 ms, see T.BATCH_INTERVAL). A held queue (chat input open, not in game) still holds them. false when a line is not sendable.
function T:urgent(lines)
    for _, l in ipairs(lines or {}) do
        if not T.sendable(l) then
            return false
        end
    end
    for i = #self.queue, 1, -1 do
        local q = self.queue[i]
        local drop = is_status(q)
        for _, l in ipairs(lines) do
            if q == l then
                drop = true
            end
        end
        if drop then
            table.remove(self.queue, i)
            self.fast[q] = nil
            self.stats.dropped = self.stats.dropped + 1
        end
    end
    self.rush = self.rush or {}
    for i = #lines, 1, -1 do
        table.insert(self.queue, 1, lines[i])
        self.rush[lines[i]] = true
    end
    return true
end

-- room left in the queue (callers that send several lines feed them in as room frees up)
function T:room()
    return T.QUEUE_MAX - #self.queue
end

local function open_window(self, t)
    self.window_until = math.max(self.window_until, t + T.REPLY_WINDOW)
    self.window_cap = t + T.REPLY_MAX
end

local function extend_window(self, t)
    local want = math.min(t + T.REPLY_EXTEND, self.window_cap)
    if want > self.window_until then
        self.window_until = want
    end
end

local function window_open(self, t)
    return t <= self.window_until
end

-- hand one command to the raw sender now (also used for the unload line); remembers the echo and opens the reply window
function T:send_now(text)
    local t = self.now()
    self.last_send = t
    if text:match('^!gown load ') or text:match('^!gown stop ') or text:match('^!gown hold ') or text:match('^!gown release ') or T.SQUAD_LINES[text] then
        self:begin_activation() -- the recall's replies are ours for T.ACT_WINDOW seconds
    end
    self.echoes[#self.echoes + 1] = { text = text, at = t }
    open_window(self, t)
    self.stats.sent = self.stats.sent + 1
    if self.debug then
        self.say('send: ' .. text)
    end
    if self.echo then
        self.echo:on_sent(text)
    end
    -- the raw sender says how the line left: 'channel' / 'hidden' (a packet, nothing typed, so no echo ever comes back) or 'queued'
    -- (the typed /say fallback, its echo is hidden below). A packet needs no echo entry: a line the player types by hand stays theirs.
    local okR, how = pcall(self.raw, text)
    if okR and (how == 'channel' or how == 'hidden') then
        table.remove(self.echoes)
        self.via = how
    elseif okR then
        self.via = how or 'queued'
    end
end

-- once a frame
function T:tick()
    local t = self.now()
    local keep = {}
    for i = 1, #self.echoes do
        if t - self.echoes[i].at <= T.ECHO_WINDOW then
            keep[#keep + 1] = self.echoes[i]
        end
    end
    self.echoes = keep
    if #self.queue == 0 then
        self.held_at, self.held_why = nil, nil
        return false
    end
    -- a line of a Save batch after a line of the same batch leaves sooner (T.BATCH_INTERVAL); every other line keeps the full interval
    local gap = self.interval
    if (self.fast[self.queue[1]] and self.last_fast) or (self.rush and self.rush[self.queue[1]]) then
        gap = self:batch_interval()
    end
    if t - self.last_send < gap then
        return false
    end
    -- held: the line is due but may not go yet. Remembered (since when and why) so the window can say which line waits and why
    local why = nil
    if not self.in_game() then
        why = 'not in game'
    else
        local open, reason = self.input_open()
        if open then
            why = type(reason) == 'string' and reason or 'chat input open'
        end
    end
    if why then
        self.held_at = self.held_at or t
        self.held_why = why
        return false
    end
    self.held_at, self.held_why = nil, nil
    local text = table.remove(self.queue, 1)
    self.last_fast = self.fast[text] == true
    self.fast[text] = nil
    if self.rush then
        self.rush[text] = nil
    end
    self:send_now(text)
    return true
end

-- the line at the head of the queue while it is held (due, but in_game() is false or input_open() is true), how many seconds it has
-- been held, and why ('not in game', 'chat input open', 'chat quiet gap' or the reason input_open() gave); nil when nothing is held
function T:held()
    if self.held_at == nil or #self.queue == 0 then
        return nil
    end
    return self.queue[1], self.now() - self.held_at, self.held_why or 'held'
end

-- one chat line. message = the ORIGINAL text of the line, mode = e.mode. Returns true when the line is ours and must be hidden.
-- modified = e.message_modified (what the chat window shows, e.g. with a timestamp): a [gown...] tag is also recognised there when
-- the original text does not show it, so the two never disagree about a machine line.
function T:on_text(message, mode, modified)
    -- ONE chat message can carry several lines (the server sends the "----== SystemMessage ==----" header and its printToPlayer text as
    -- one message with a line break between them). Each line is judged on its own: header lines and the lines this addon hides are
    -- dropped; a line it cannot recognise stays, and the message is then shown without the dropped lines (second result).
    local multi = T.split_message(modified, message)
    if multi ~= nil then
        local kept, hid = {}, false
        for _, part in ipairs(multi) do
            if is_header(plain(part)) then
                self.stats.header = self.stats.header + 1
                hid = true
            elseif self:on_text(part, mode, part) then
                hid = true
            else
                kept[#kept + 1] = part
            end
        end
        if #kept == 0 then
            return true
        end
        if hid then
            return false, table.concat(kept, '\n')
        end
        return false
    end
    local text = plain(message)
    if text == '' then
        text = plain(modified)
        if text == '' then
            return false
        end
    end
    local t = self.now()
    local low = tonumber(mode)
    local player_chat = low ~= nil and T.PLAYER_CHAT[low % 256] == true
    local tagged = machine_text(text)
    if tagged == nil and modified ~= nil and modified ~= message then
        tagged = machine_text(plain(modified))
    end
    if tagged ~= nil then
        text = tagged -- (a line that starts with the tag cannot be someone's typing: say, tell and party lines start with a name)
    end
    -- the engine says the push is on or off: the menu reads this through the bridge too; here it only matters for the hint
    local push = text:match('^%[gown%-push%]%s+on=([01])')
    if push then
        self.push_on = push == '1'
    end
    -- a line gr_echo.lua just wrote (it starts with "Gambits:", which the QUIET filter would hide): never ours to hide
    if self.echo and self.echo:is_own(text) then
        return false
    end
    -- a command the player typed (the client's ">> /say !gown ..." echo of a line this addon did not send): its reply is shown at once
    if self.echo and text:sub(1, 2) == '>>' then
        local typed = text:match('^>>%s*/say%s+(!gown.*)$') or text:match('^>>%s*(!gown.*)$')
        if typed ~= nil then
            local mine = false
            for i = 1, #self.echoes do
                if self.echoes[i].text == typed then
                    mine = true
                    break
                end
            end
            if not mine then
                self.echo:typed()
            end
        end
    end
    -- the engine's machine answers become echo lines (the line itself is hidden below)
    if self.echo and tagged ~= nil and not player_chat and text:match('^%[gown%-%a+%]') then
        self.echo:from_machine(text)
    end
    -- machine lines and SystemMessage headers: always blocked, whatever the mode, quiet / hide / debug (state is parsed by the entry
    -- file from the same line before this returns)
    local always, atext = T.always_hidden(message, modified)
    if always ~= nil then
        if always == 'machine' then
            if tagged == nil and self.echo and not player_chat then
                self.echo:from_machine(atext)
            end
            self.stats.machine = self.stats.machine + 1
            self.cont_at = t
        else
            self.stats.header = self.stats.header + 1
        end
        extend_window(self, t)
        return true
    end
    -- the wrapped tail of a long machine line (live 12-17): hidden only right behind a hidden machine line / tail
    if not player_chat and T.is_continuation(text, self.cont_at and (t - self.cont_at) or nil) then
        self.stats.cont = (self.stats.cont or 0) + 1
        self.cont_at = t
        extend_window(self, t)
        return true
    end
    -- During a menu Save, consume only the engine's per-field success copies, even with Quiet off.
    -- Leave manual replies, errors, and normal player chat alone. Machine ACKs were parsed above.
    -- (0.1.5 test 12/15) the copies come a moment after the last answer too: the grace after the Save counts as the Save.
    if not self.debug and not player_chat and self.echo and self.echo.batch_covers and not self.echo:typed_open() then
        local slot = text:match('^%[gown%]%s+slot (%d+) row %S+: [%w_]+ = .+ %(takes effect at once%)$')
        if slot and self.echo:batch_covers(slot) then
            self.stats.reply = self.stats.reply + 1
            return true
        end
    end
    -- QUIET: known server / addon lines, at any time (its own switch; /gambit echo debug shows everything too)
    if self.quiet and not self.debug then
        -- "recent" = seconds since a line of this addon OR a hidden bang-command echo (the paired "A command error occurred.")
        local act = self:activation_open()
        local recent = math.min(self:since_send(), t - self.last_bang)
        local q = quiet_match(text, player_chat, recent, act)
        if q == nil and not player_chat and modified ~= nil and modified ~= message then
            local alt = plain(modified)
            if alt ~= '' and alt ~= text then
                q = quiet_match(alt, player_chat, recent, act)
            end
        end
        if q == nil and not player_chat then
            local mode_key = hideServerSystem(mode, text)
            if mode_key == nil and modified ~= nil and modified ~= message then
                local alt = plain(modified)
                if alt ~= '' and alt ~= text then
                    mode_key = hideServerSystem(mode, alt)
                end
            end
            if mode_key ~= nil then
                q = { what = mode_key }
            end
        end
        if q ~= nil then
            self.stats.quiet = self.stats.quiet + 1
            self.hidden[q.what] = (self.hidden[q.what] or 0) + 1
            if q.kind == 'echo' and (text:match('^>>%s*/say%s+!') or text:match('^>>%s*!')) then
                self.last_bang = t
            end
            if act and self.echo and self.echo.flow_open and self.echo:flow_open() then
                q = { what = q.what, kind = q.kind } -- (inside an activation the engine's own human lines are never re-shown: one summary line speaks)
            end
            -- an engine reply line: re-shown as an echo line when the player typed the command (or nothing of ours is waiting for
            -- an answer); the answers to this addon's own commands are the machine lines above
            if q.fwd and self.echo and not text:match('^%[gown%-%a+%]') and (self.echo:typed_open() or not window_open(self, t)) then
                self.echo:from_server(text)
            end
            return true
        end
    end
    if not self:hiding() then
        return false
    end
    -- 1. the echo of a command we sent
    local name, said = text:match('^(%S+) : (.+)$')
    if name then
        local own = self.player_name()
        if own == nil or own == name then
            for i = 1, #self.echoes do
                local e = self.echoes[i]
                if e.text == said and t - e.at <= T.ECHO_WINDOW then
                    table.remove(self.echoes, i)
                    self.stats.echo = self.stats.echo + 1
                    return true
                end
            end
        end
    end
    -- 2. machine lines (the tag is the first word, whatever chat mode the client filed the line under)
    if tagged ~= nil and text:match('^%[gown%-%a+%]') then
        self.stats.machine = self.stats.machine + 1
        extend_window(self, t)
        return true
    end
    -- 3a. inside the reply window: the human [gown] lines (the tag is the first word)
    if tagged ~= nil and window_open(self, t) and text:match('^%[gown%]') then
        self.stats.reply = self.stats.reply + 1
        extend_window(self, t)
        return true
    end
    -- other players' typing is never touched
    if player_chat then
        return false
    end
    -- 3b. inside the reply window: the SystemMessage header lines
    if window_open(self, t) then
        if is_header(text) then
            self.stats.header = self.stats.header + 1
            extend_window(self, t)
            return true
        end
    end
    self.stats.passed = self.stats.passed + 1
    return false
end

return T
