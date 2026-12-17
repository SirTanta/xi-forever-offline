--[[
GambitsRevamped echo: every activation / stop / load / automation / mode / rule / speech message the player should see is a LOCAL
echo line in the chat window ("GambitsRevamped: the bard active (Full)."), written by this addon with the client's echo chat mode, never a
server SystemMessage. Pure Lua (no Ashita calls): the entry file gives it `add(text)`, which writes one line to the chat window.
Tested in tests/ui/test_echo.py (the mock host).

Where the words come from
  * [gown-ack] / [gown-error] / [gown-speak] machine lines (the engine answers every command this addon sends with them; the
    transport hides them and hands them to from_machine). One short sentence per outcome, see from_machine.
  * The engine's human reply lines to a command the player TYPED ("GambitsRevamped: 5 mates Active (Full)." and the like). The transport
    hides the server's version (it has a "----== SystemMessage ==----" header) and hands the text to from_server, which re-shows it
    as an echo line. Typed commands: the transport saw the client's own ">> /say !gown ..." echo of a line this addon did not send and
    calls typed(): for the next few seconds the lines are shown at once instead of waiting for the rate limit.
  * Local events (addon-side): E:say(text).

Rules
  * One "GambitsRevamped: " prefix per line; short sentences.
  * Rate limit: one line per E.INTERVAL (2) seconds. Messages that arrive inside the gap wait and leave as ONE merged line
    ("GambitsRevamped: the bard stopped. 4 mates active (Full)."); the same key replaces the waiting one, the same text is never shown twice
    inside E.REPEAT seconds. A reply to a typed command is shown at once (typed window), capped at E.REPLY_CAP lines per window.
  * The line this module writes comes back through the client's text hook: is_own() lets the transport recognise and pass it.
]]

local E = {}
E.__index = E

E.INTERVAL = 2 -- seconds between two echo lines (merge inside the gap)
E.REPEAT = 4 -- the same text is not shown twice inside this many seconds
E.TYPED_WINDOW = 6 -- seconds after a typed command in which lines leave at once
E.REPLY_CAP = 16 -- most lines shown at once for one typed command's reply
E.MODE = 206 -- the chat mode '/echo' uses (the client's echo line)
-- (no colour code: the line goes out in the plain echo colour, like the player's own /echo lines)
E.PREFIX = 'GambitsRevamped: '   -- every line this addon writes to the chat starts with the add-on's name

-- the bare text of a chat line (colour codes dropped), same cleaning as gr_transport plain()
local function plain(message)
    local t = tostring(message or '')
    t = t:gsub('%z', ''):gsub('[\30\31].', ''):gsub('\127.', ''):gsub('%c', ' ')
    t = t:gsub('^%s+', ''):gsub('^%[%d%d?:%d%d:%d%d%]%s*', '')
    return (t:gsub('%s+$', ''))
end

local function kv_of(rest)
    local kv = {}
    for k, v in tostring(rest or ''):gmatch('([%w_]+)=(%S+)') do
        kv[k] = v
    end
    return kv
end

-- the level the engine names in a machine field (tier=Beginner|Intermediate|Advanced) is shown as Starter / Standard / Full
local LEVEL_WORD = { beginner = 'Starter', intermediate = 'Standard', advanced = 'Full', starter = 'Starter', standard = 'Standard', full = 'Full' }
local function words(v)
    local s = tostring(v or '')
    return LEVEL_WORD[s:lower()] or (s:gsub('_', ' '))
end

local function sentence(s)
    s = s:gsub('^%s+', ''):gsub('%s+$', '')
    if s == '' then
        return s
    end
    if not s:match('[%.%!%?]$') then
        s = s .. '.'
    end
    return s
end

-- the body of a message: no tags, no prefix, a full stop
local function body(text)
    local s = plain(text)
    s = s:gsub('^%[gown[%w%-]*%]%s*', ''):gsub('^Gambits:%s*', ''):gsub('^GambitsRevamped:%s*', '')
    return sentence(s)
end
E.body = body

-- o: add(text) writes one line to the chat window, now() clock, name_of(slot) -> mate name or nil
function E.new(o)
    o = o or {}
    local self = setmetatable({}, E)
    self.add = o.add or function() end
    self.now = o.now or os.clock
    self.name_of = o.name_of or function()
        return nil
    end
    self.interval = tonumber(o.interval) or E.INTERVAL
    self.enabled = o.enabled ~= false
    self.pending = {} -- { key, text, n, fn } waiting for the gap to pass
    self.last = -1000 -- when the last throttled line left
    self.recent = {} -- [text] = when it was shown
    self.own = {} -- [plain text] = times this module wrote it and the chat hook has not seen it yet
    self.typed_until = -1000
    self.reply_n, self.reply_at = 0, -1000
    self.sent = {} -- pending speech switches this addon asked for: [slot] = true, refine = true
    self.stats = { shown = 0, merged = 0, dup = 0, dropped = 0, typed = 0 }
    return self
end

function E:set_enabled(on)
    self.enabled = on ~= false
end

-- write one finished line (already merged) to the chat window
function E:write(text)
    local line = E.PREFIX .. text
    local t = self.now()
    self.own[line] = (self.own[line] or 0) + 1
    self.recent[text] = t
    self.stats.shown = self.stats.shown + 1
    self.add(line)
end

-- the chat hook calls this for every line: true when the line is one this module just wrote (consumed once)
function E:is_own(text)
    local line = plain(text)
    local n = self.own[line]
    if n and n > 0 then
        self.own[line] = n > 1 and n - 1 or nil
        return true
    end
    return false
end

local function shown_lately(self, text, t)
    local at = self.recent[text]
    return at ~= nil and t - at < E.REPEAT
end

-- an Activate Gambits Revamped / Stop all / Call squad flow is running (the editor began it): every echo line except ONE summary and the errors waits
-- out the flow, so the chat shows a single "GambitsRevamped: 5 mates active (Full)."
function E:begin_flow(until_t)
    self.flow_until = math.max(self.flow_until or -1000, until_t or (self.now() + 15))
    self.pending = {}
end

function E:flow_open()
    return self.flow_until ~= nil and self.now() <= self.flow_until
end

-- the one summary line of a flow: shown at once, then the flow is over for the echo
function E:flow_summary(text)
    if not self.enabled then
        return
    end
    self.flow_until = -1000
    self.pending = {}
    local b = body(text)
    if b ~= '' then
        self:write(b)
    end
end

local function flow_keeps(key)
    return key ~= nil and tostring(key):sub(1, 4) == 'err:'
end

-- the throttled path: text (a message, with or without the prefix), key (same key = same message, the newest replaces the waiting
-- one), fn(n, text) -> the text when n messages of this key merged (optional)
function E:say(text, key, fn)
    if not self.enabled then
        return
    end
    local b = body(text)
    if b == '' then
        return
    end
    key = key or b
    if self:flow_open() and not flow_keeps(key) then
        self.stats.dropped = self.stats.dropped + 1
        return
    end
    for _, p in ipairs(self.pending) do
        if p.key == key then
            p.n, p.text, p.fn = p.n + 1, b, fn or p.fn
            self.stats.merged = self.stats.merged + 1
            self:tick()
            return
        end
    end
    self.pending[#self.pending + 1] = { key = key, text = b, n = 1, fn = fn }
    self:tick()
end

-- a reply to a command the player typed: shown at once (capped), never waits for the gap
function E:reply(text)
    if not self.enabled then
        return
    end
    local b = body(text)
    if b == '' then
        return
    end
    local t = self.now()
    if self:flow_open() then
        self.stats.dropped = self.stats.dropped + 1
        return
    end
    if shown_lately(self, b, t) then
        self.stats.dup = self.stats.dup + 1
        return
    end
    if t - self.reply_at > E.TYPED_WINDOW then
        self.reply_n = 0
    end
    self.reply_at = t
    self.reply_n = self.reply_n + 1
    if self.reply_n > E.REPLY_CAP then
        self.stats.dropped = self.stats.dropped + 1
        return
    end
    -- a waiting message that says the same thing is now redundant
    for i = #self.pending, 1, -1 do
        local p = self.pending[i]
        local pt = p.fn and p.fn(p.n, p.text) or p.text
        if pt == b then
            table.remove(self.pending, i)
        end
    end
    self:write(b)
end

-- the transport saw the client's echo of a command the player typed
function E:typed()
    self.typed_until = self.now() + E.TYPED_WINDOW
    self.stats.typed = self.stats.typed + 1
end

function E:typed_open()
    return self.now() <= self.typed_until
end

-- (quiet fast save) ONE Save of a list (gr_gown.rule_lines, two or more `!gown rule` lines): the engine answers every line with
-- [gown-ack] cmd=rule, and each answer used to be its own chat line ("added rule use hi potion for slot 4.", 3 s apart, 30 of them). While a
-- batch is open those answers are only counted; when the last one is in, ONE line says the outcome:
--   all confirmed:   "GambitsRevamped: Gambit row added." (a Save that only added rows: "3 gambit rows added.") or "GambitsRevamped: Poppelle's
--                    list saved (3 rows changed): Sing Mage's Ballad MP 35, ..." (the rows THIS Save changed, not the rows of the list)
--   one refused:     "GambitsRevamped: Poppelle's list not saved: rule cure_red refused (bad_target); 11 of 12 changes applied."
--   no answer:       "GambitsRevamped: Poppelle's list not confirmed: the engine answered 9 of 12 changes."
-- The window's own badge and 'Not applied yet' come from the bridge counters (gr_editor eng_save_tick), not from this line.
-- info (optional) = { name = the mate's name, notes = { 'Sing Mage's Ballad MP 35', ... } }: what the summary line names
function E:begin_batch(slot, expect, secs, additions, info)
    local n = tonumber(expect) or 0
    if n < 1 then
        return false
    end
    if self.batch then
        -- a second Save while the first still waits: both answers are counted together
        self.batch.expect = self.batch.expect + n
        for row in pairs(additions or {}) do self.batch.additions[row] = true end
        if type(info) == 'table' then
            self.batch.fallback = self.batch.fallback or info.name
            for _, note in ipairs(info.notes or {}) do self.batch.notes[#self.batch.notes + 1] = note end
        end
        self.batch.until_t = math.max(self.batch.until_t, self.now() + (tonumber(secs) or 30))
        return true
    end
    self.batch = { slot = slot, expect = n, ok = 0, fails = {}, rows = {}, nrows = 0, additions = additions or {}, added = {}, nadded = 0, name = nil, fallback = type(info) == 'table' and info.name or nil,
                   notes = {}, until_t = self.now() + (tonumber(secs) or 30) }
    if type(info) == 'table' then
        for _, note in ipairs(info.notes or {}) do self.batch.notes[#self.batch.notes + 1] = note end
    end
    return true
end

function E:batch_open()
    return self.batch ~= nil
end

-- E.GRACE seconds after a Save ended, the engine's per-field copies of it ("[gown] slot 2 row x: mp = 35 (takes effect at once)") can
-- still arrive: they belong to the Save as long as the slot is the same
E.GRACE = 20
function E:batch_covers(slot)
    local b = self.batch
    if b and tonumber(slot) == tonumber(b.slot) then
        return true
    end
    local last = self.last_batch
    return last ~= nil and tonumber(slot) == tonumber(last.slot) and self.now() - last.at <= E.GRACE
end

local function batch_name(self, b)
    if b.name and b.name ~= '' then
        return b.name
    end
    local slot = tonumber(b.slot)
    if slot then
        local ok, name = pcall(self.name_of, slot)
        if ok and type(name) == 'string' and name ~= '' then
            return name
        end
        if type(b.fallback) == 'string' and b.fallback ~= '' then
            return b.fallback   -- the name the window gave (the engine's status did not carry one)
        end
        return 'slot ' .. slot
    end
    if b.slot == 'player' or b.slot == 0 then
        return 'your'
    end
    return 'her'
end

local function possessive(name)
    if name == 'your' or name == 'her' then
        return name
    end
    return name .. "'s"
end

-- "Mate's list saved (3 rows changed): Sing Mage's Ballad MP 35, Hi-Potion HP 30, and 1 more." notes = what changed, in the words of the window
E.NOTES_SHOWN = 4
function E.saved_text(who_, nrows, notes)
    notes = notes or {}
    local n = math.max(tonumber(nrows) or 0, 0)
    local text = string.format('%s list saved', who_)
    if n > 0 then
        text = text .. string.format(' (%d %s changed)', n, n == 1 and 'row' or 'rows')
    end
    if #notes > 0 then
        local shown = {}
        for i = 1, math.min(#notes, E.NOTES_SHOWN) do shown[i] = notes[i] end
        text = text .. ': ' .. table.concat(shown, ', ')
        if #notes > E.NOTES_SHOWN then
            text = text .. string.format(', and %d more', #notes - E.NOTES_SHOWN)
        end
    end
    return text .. '.'
end

-- a Save that sent no rule line (only live `set` fields, no answer to wait for): the one summary line at once
function E:saved_line(slot, name, notes)
    if not self.enabled or type(notes) ~= 'table' or #notes == 0 then
        return nil
    end
    self.last_batch = { slot = slot, at = self.now() }
    local who_ = possessive(name and name ~= '' and name or batch_name(self, { slot = slot }))
    local text = E.saved_text(who_, 0, notes)
    text = text:sub(1, 1):upper() .. text:sub(2)
    self:write(body(text))
    self.last = self.now()
    return text
end

-- the batch is over (every answer in, or the time ran out): one line, said at once
function E:end_batch(timed_out)
    local b = self.batch
    if not b then
        return nil
    end
    self.batch = nil
    self.last_batch = { slot = b.slot, at = self.now() }
    if not self.enabled then
        return nil
    end
    local who_ = possessive(batch_name(self, b))
    local got = b.ok + #b.fails
    local text
    if #b.fails > 0 then
        local f = b.fails[1]
        text = string.format('%s list not saved: rule %s refused (%s); %d of %d changes applied.', who_, f.row, f.reason, b.ok, b.expect)
        if #b.fails > 1 then
            text = text .. string.format(' %d more refused.', #b.fails - 1)
        end
    elseif timed_out and got < b.expect then
        text = string.format('%s list not confirmed: the engine answered %d of %d changes.', who_, got, b.expect)
    elseif b.nadded == 1 then
        text = 'Gambit row added.'
    elseif b.nadded > 1 then
        text = string.format('%d gambit rows added.', b.nadded)
    else
        -- (0.1.5 test 12/15) the number is the rows THIS Save changed, never the rows of the whole list
        text = E.saved_text(who_, b.nrows, b.notes)
    end
    text = text:sub(1, 1):upper() .. text:sub(2)
    self:write(body(text))
    self.last = self.now()
    return text
end

-- one [gown-ack] / [gown-error] cmd=rule answer while a batch is open: counted, never shown
local function batch_take(self, kv, failed, reason)
    local b = self.batch
    if (kv.name and kv.name ~= '-') and not b.name then
        b.name = words(kv.name)
    end
    local row = kv.row and kv.row ~= '-' and words(kv.row) or '?'
    if failed then
        b.fails[#b.fails + 1] = { row = row, reason = words(reason or kv.reason or 'refused') }
    else
        b.ok = b.ok + 1
        if not b.rows[row] then
            b.rows[row] = true
            b.nrows = b.nrows + 1
        end
        local added_row = tostring(kv.slot or b.slot) .. ':' .. tostring(kv.row or '-')
        if kv.op == 'add' and b.additions[added_row] and not b.added[added_row] then
            b.added[added_row] = true
            b.nadded = b.nadded + 1
        end
    end
    if b.ok + #b.fails >= b.expect then
        self:end_batch(false)
    end
    return true
end

-- once a frame (and after every say): leave when the gap has passed, as one merged line
function E:tick()
    if self.batch and self.now() > self.batch.until_t then
        self:end_batch(true)
    end
    if #self.pending == 0 then
        return false
    end
    local t = self.now()
    if t - self.last < self.interval and t > self.typed_until then
        return false
    end
    local parts, seen = {}, {}
    for _, p in ipairs(self.pending) do
        local text = p.fn and p.fn(p.n, p.text) or p.text
        if not seen[text] and not shown_lately(self, text, t) then
            seen[text] = true
            parts[#parts + 1] = text
        else
            self.stats.dup = self.stats.dup + 1
        end
    end
    self.pending = {}
    if #parts == 0 then
        return false
    end
    self.last = t
    -- (one write per recent entry, so a text of a merged line is not shown again alone)
    local line = table.concat(parts, ' ')
    self:write(line)
    for _, text in ipairs(parts) do
        self.recent[text] = t
    end
    return true
end

-- the transport sent a command: remember the speech switches it asks for (the [gown-speak] answer carries no "this was a switch")
function E:on_sent(text)
    local slot, what = tostring(text):match('^!gown speak (%d+) (o[nf]+)')
    if slot and (what == 'on' or what == 'off') then
        self.sent[tonumber(slot)] = true
    elseif tostring(text):match('^!gown speak refine o[nf]+') then
        self.sent.refine = true
    end
end

local function who(self, kv)
    local n = kv.name and words(kv.name) or nil
    if n and n ~= '-' then
        return n
    end
    local slot = tonumber(kv.slot)
    if slot then
        local ok, name = pcall(self.name_of, slot)
        if ok and type(name) == 'string' and name ~= '' then
            return name
        end
        return 'slot ' .. slot
    end
    if kv.slot == 'player' then
        return 'you'
    end
    return 'she'
end

local function count(n, one, many)
    return string.format('%d %s', n, n == 1 and one or many)
end

local RULE_WORD = { set = 'saved', add = 'added', del = 'removed', reset = 'reset' }

-- one [gown-ack] / [gown-error] / [gown-speak] machine line (starting with its tag) -> echo lines
function E:from_machine(text)
    local tag, rest = tostring(text):match('^%[gown%-(%a+)%]%s*(.*)$')
    if not tag then
        return false
    end
    local kv = kv_of(rest)
    -- a Save batch is open: its rule answers are counted, not shown (E:begin_batch). The engine answers a refused rule line with a
    -- [gown-error] AND a [gown-ack] ok=0; only the ack counts, except the three refusals that come without an ack (no slot, the slot
    -- is not mapped, the rule module did not load), which count as the failure themselves.
    if self.batch and kv.cmd == 'rule' and not self:typed_open() then
        if tag == 'ack' then
            return batch_take(self, kv, kv.ok ~= '1', kv.reason)
        elseif tag == 'error' then
            if kv.slot == '-' or kv.slot == nil or kv.reason == 'slot_unmapped' or kv.reason == 'rules_unavailable' then
                return batch_take(self, kv, true, kv.reason)
            end
            return true
        end
    end
    if tag == 'error' then
        local what = words(kv.reason or 'refused')
        if #what > 60 then
            what = what:sub(1, 57) .. '...'
        end
        self:say(string.format('%s failed: %s.', words(kv.cmd or 'command'), what), 'err:' .. tostring(kv.cmd) .. tostring(kv.slot))
        return true
    end
    if tag == 'speak' then
        if kv.slot == '-' or kv.slot == nil then
            if self.sent.refine and kv.refine ~= nil then
                self.sent.refine = nil
                self:say('speech refinement is ' .. (kv.refine == '1' and 'ON.' or 'OFF.'), 'speak:refine')
                return true
            end
            return false
        end
        local slot = tonumber(kv.slot) -- the id after the slot: the line carries slot=<n> id=<key>
        if slot and self.sent[slot] and kv.on ~= nil then
            self.sent[slot] = nil
            self:say(string.format('%s speech is %s.', who(self, kv), kv.on == '1' and 'ON' or 'OFF'), 'speak:' .. slot)
            return true
        end
        return false
    end
    if tag ~= 'ack' then
        return false
    end
    local cmd, ok = kv.cmd, kv.ok == '1'
    if cmd == 'load' then
        if kv.recall == 'batch' then
            return true -- one mate of "load all": the summary line says it
        end
        if kv.slot == 'all' then
            local n = tonumber(kv.loaded) or 0
            if ok or n > 0 then
                local tier = kv.tier and kv.tier ~= '-' and (' (' .. words(kv.tier) .. ')') or ''
                local msg = count(n, 'mate', 'mates') .. ' active' .. tier .. '.'
                local calls = tonumber(kv.needs_call) or 0
                if calls > 0 then
                    msg = msg .. ' Call the squad once so Gambits takes them.'
                end
                self:say(msg, 'load:all')
            else
                self:say('no mates to load.', 'load:all')
            end
        elseif ok then
            local tier = kv.tier and kv.tier ~= '-' and (' (' .. words(kv.tier) .. ')') or ''
            self:say(who(self, kv) .. ' active' .. tier .. '.', 'load:' .. tostring(kv.slot))
        else
            self:say(who(self, kv) .. ' has nothing to load.', 'load:' .. tostring(kv.slot))
        end
        return true
    end
    if cmd == 'stop' or cmd == 'hold' then
        local verb = 'stopped'    -- hold is Stopped too (Active / Ready / Stopped)
        if kv.recall == 'batch' then
            return true
        end
        if kv.slot == 'all' then
            local n = tonumber(kv.done) or 0
            if n > 0 then
                -- Stop gives them back to Squads (owner 0); only Hold keeps them with Gambits, following you
                local tail = cmd == 'stop' and (kv.recall == 'needed' and '; Squads runs them again, some after one call of their own.' or '; Squads runs them again.') or '; they follow you.'
                self:say(count(n, 'mate', 'mates') .. ' ' .. verb .. tail, cmd .. ':all')
            else
                self:say('nobody to ' .. cmd .. '.', cmd .. ':all')
            end
        elseif not ok then
            self:say(who(self, kv) .. ' not ' .. verb .. '.', cmd .. ':' .. tostring(kv.slot))
        elseif kv.owner == '0' and kv.rules == 'built' then
            self:say(who(self, kv) .. ' stopped; Squads runs her now.', cmd .. ':' .. tostring(kv.slot))
        elseif kv.owner == '0' and kv.rules == 'norules' then
            self:say(who(self, kv) .. ' stopped; Squads has no rules for her job. Dismiss her and call her once.', cmd .. ':' .. tostring(kv.slot))
        elseif kv.owner == '0' and kv.rules == 'failed' then
            self:say(who(self, kv) .. ' stopped; call her once for Squads to run her.', cmd .. ':' .. tostring(kv.slot))
        elseif kv.owner == '0' then
            self:say(who(self, kv) .. ' is not run by Gambits.', cmd .. ':' .. tostring(kv.slot))
        else
            self:say(who(self, kv) .. ' ' .. verb .. '; she follows you.', cmd .. ':' .. tostring(kv.slot))
        end
        return true
    end
    if cmd == 'release' then
        self:say(who(self, kv) .. (ok and ' is back with Squads.' or ' not released.'), 'release:' .. tostring(kv.slot))
        return true
    end
    if cmd == 'player' then
        local job = words(kv.job or 'job')
        if ok then
            self:say(string.format('your %s automation is %s.', job, kv.on == '1' and 'ON' or 'OFF'), 'player:' .. job)
        else
            self:say(string.format('your %s automation did not change.', job), 'player:' .. job)
        end
        return true
    end
    if cmd == 'mode' then
        if kv.mode then
            self:say('mode ' .. words(kv.mode) .. '.', 'mode')
        end
        return true
    end
    if cmd == 'rule' then
        local name, row, op = who(self, kv), words(kv.row or '-'), kv.op or 'set'
        if not ok then
            self:say(string.format('could not %s rule %s for %s: %s.', op, row, name, words(kv.reason or 'refused')), 'rule:' .. name .. ':' .. row .. ':' .. op)
            return true
        end
        local verb = RULE_WORD[op]
        if verb then
            local one = string.format('%s rule %s for %s.', verb, row, name)
            self:say(one, 'rule:' .. name .. ':' .. op, function(n, last)
                if n <= 1 then
                    return last
                end
                return string.format('%s %d rules for %s.', verb, n, name)
            end)
        else
            self:say('rules reordered for ' .. name .. '.', 'rule:' .. name .. ':order')
        end
        return true
    end
    return false -- row switches, status polls and the rest are the window's business
end

-- the human reply line of the engine (hidden by the transport): re-shown as an echo line
local function translate(s)
    local n, tier, rest = s:match('^(%d+) mates? Active %(([^)]*)%)(.*)$')
    if not n then n, tier, rest = s:match('^loaded (%d+) mates? %(([^)]*)%)(.*)$') end   -- the old wording
    if n then
        local extra = rest:gsub('^[;,]%s*', ''):gsub('%.$', '')
        n = tonumber(n)
        return string.format('%d %s active (%s).%s', n, n == 1 and 'mate' or 'mates', tier, extra ~= '' and (' ' .. sentence(extra)) or '')
    end
    local name, t2, rest2 = s:match('^(.-) is Active, (%w+ %w+)(.*)$')
    if not name then name, t2, rest2 = s:match('^loaded (.-) %(([^)]*)%)(.*)$') end   -- the old wording
    if name then
        local extra = rest2:gsub('^[;,]%s*', ''):gsub('%.$', '')
        return string.format('%s active (%s).%s', name, t2, extra ~= '' and (' ' .. sentence(extra)) or '')
    end
    local who1 = s:match('^([^:]+): Stopped %(still Gambits%)') or s:match('^([^:]+): Gambits stopped %(still Gambits%)') or s:match('^([^:]+): Gambits off, follows you')
    if who1 then
        return who1 .. ' stopped; she follows you.'
    end
    local verb, n3, tail3 = s:match('^(%a+) (%d+) mates?(.*)$')
    -- only a bare reply is reworded: a line with a failure count or a recall note keeps its own words (verb and tail) as the engine said them
    local bare = n3 ~= nil and tail3:gsub('%s*Squads runs them again: now when they are out, otherwise after their next call%.', ''):match('^%.?%s*$') ~= nil
    if bare and (verb == 'Stopped' or verb == 'stopped' or verb == 'Held' or verb == 'held') then
        local back = verb == 'Stopped' or verb == 'stopped'      -- a Stop is Squads' again; a Hold keeps them following you
        verb = 'stopped'
        n3 = tonumber(n3)
        return string.format('%d %s %s; %s', n3, n3 == 1 and 'mate' or 'mates', verb, back and 'Squads runs them again.' or 'they follow you.')
    end
    local job, sw = s:match('^player (%S-):? automation (%u+)')
    if job then
        return string.format('your %s automation is %s.', job, sw)
    end
    return nil
end

-- one engine line that is a reply to a typed command (text = plain text, tag and "Gambits:" prefix still on)
function E:from_server(text)
    local s = plain(text):gsub('^%[gown%]%s*', ''):gsub('^Gambits:%s*', '')
    local out = translate(s)
    self:reply(out or s)
end

return E
