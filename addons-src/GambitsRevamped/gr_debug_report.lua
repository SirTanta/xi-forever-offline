--[[
gr_debug_report.lua: the Debug report. One click (Options > Debug report, or /gambit debug) writes ONE text file,
config/addons/GambitsRevamped/debug_report_<yyyymmdd-hhmmss>.txt, with what is needed to see why something did not fire, and prints its path in chat.
The player reads it and decides whether to send it.

  * Read only: it changes no setting, no list and no mate. No network: nothing leaves the PC. The one line it may send is `!gown debug report`, to ask the
    engine for its own view; that happens only on the press, never by itself, and the engine answers with [gown-debug] lines and changes nothing.
  * What goes in: the add-on version and build, the files of the add-on folder with their SHA-256 (or the size when this Lua has no `bit` library: the file
    says which), the four override switches, one block per mate with the gate state in plain words ("Why nothing happened"), the engine's own answer when it
    came, the last 20 [gown-*] server lines, the add-on's captured errors with tracebacks, and the last 200 lines of a small in-memory log.
  * What never goes in: account names, sign-in details, tokens, e-mail addresses, IP addresses. A Windows user folder in a path is written %USER%, and the Windows
    user name itself too. Character names stay. Everything passes R.redact before it is written; the file is cut to R.FILE_MAX bytes.
  * Pure Lua, no ImGui. The window code calls R.begin() on the press and R.tick() once a frame; hashing is spread over frames (R.HASH_BUDGET bytes a frame).

  R.log(kind, text)          add one line to the ring buffer (R.RING_MAX lines, the oldest drop out). Never throws.
  R.ring()                   the kept lines, oldest first, as 'HH:MM:SS kind: text'
  R.feed(line, mode)         every line the client got: keeps the last R.REPLY_MAX [gown-*] lines, the [gown-version] line and the [gown-debug] answer
  R.redact(text, usernames)  the redaction on its own
  R.sha256(text)             SHA-256 of a string as lower case hex (nil when the `bit` library is missing)
  R.gather(env)              the facts as a table (read only)
  R.render(snap)             the text of the file, redacted and cut
  R.begin(env, opts)         start a report; R.tick() every frame; R.status() = 'idle' | 'working' | 'done'
]]

local R = { VERSION = 1 }

R.RING_MAX = 200
R.REPLY_MAX = 20
R.LINE_MAX = 300
R.FILE_MAX = 200 * 1024
R.ERRORS_MAX = 48 * 1024
R.HASH_BUDGET = 192 * 1024
R.WAIT_SECONDS = 10
R.SNAP_SECONDS = 3
R.PREFIX = 'debug_report_'

local function now_stamp(t) return os.date('%H:%M:%S', t) end

-- ---------------------------------------------------------------- the ring buffer
local ring = { items = {}, first = 1, count = 0 }

local function one_line(text, max)
    text = tostring(text == nil and '' or text)
    text = text:gsub('[%z\1-\8\11\12\14-\31\127]', ' '):gsub('[\r\n]+', ' | ')
    if #text > (max or R.LINE_MAX) then text = text:sub(1, (max or R.LINE_MAX) - 3) .. '...' end
    return text
end

function R.log(kind, text)
    pcall(function()
        local item = { t = os.time(), kind = tostring(kind or 'log'), text = one_line(text) }
        local n = R.RING_MAX
        if ring.count < n then
            ring.items[(ring.first + ring.count - 1) % n + 1] = item
            ring.count = ring.count + 1
        else
            ring.items[ring.first] = item
            ring.first = ring.first % n + 1
        end
    end)
end

function R.ring()
    local out = {}
    local n = R.RING_MAX
    for i = 0, ring.count - 1 do
        local it = ring.items[(ring.first + i - 1) % n + 1]
        if it then out[#out + 1] = now_stamp(it.t) .. ' ' .. it.kind .. ': ' .. it.text end
    end
    return out
end

function R.ring_reset()
    ring.items, ring.first, ring.count = {}, 1, 0
end

-- ---------------------------------------------------------------- the server lines the client saw
local replies = { list = {}, version = nil, debug = {}, debug_state = 'none', debug_at = nil, switch = nil }

function R.reply_reset()
    replies = { list = {}, version = nil, debug = {}, debug_state = 'none', debug_at = nil, switch = nil }
end

-- only the engine's debug answer starts again (a new request); the lines already seen stay
function R.debug_reset()
    replies.debug, replies.debug_state, replies.debug_at = {}, 'none', nil
end

-- line: one chat line; the caller has already checked it is an engine line and not somebody's typing (Gown.tag_first)
function R.feed(line, now)
    pcall(function()
        if type(line) ~= 'string' or not line:find('[gown-', 1, true) then return end
        for one in (line .. '\n'):gmatch('([^\r\n]*)[\r\n]') do
            local tag = one:match('%[gown%-(%a+)%]')
            if tag then
                local at = tonumber(now) or os.time()
                local text = one_line(one)
                if tag == 'debug' then
                    if replies.debug_state ~= 'collecting' then replies.debug, replies.debug_state = {}, 'collecting' end
                    if #replies.debug < 80 then replies.debug[#replies.debug + 1] = text end
                    if one:find('part=end', 1, true) then replies.debug_state = 'done' end
                    replies.debug_at = at
                else
                    if tag == 'version' then replies.version = text end
                    if tag == 'switch' then replies.switch = text end
                    replies.list[#replies.list + 1] = { at = at, wall = os.time(), text = text }
                    if #replies.list > R.REPLY_MAX then table.remove(replies.list, 1) end
                end
            end
        end
    end)
end

function R.replies() return replies end

-- ---------------------------------------------------------------- redaction
local function ci_pattern(word)
    return (word:gsub('%a', function(c) return '[' .. c:lower() .. c:upper() .. ']' end):gsub('[%-%.%+%*%?%(%)%^%$%%]', '%%%0'))
end

local SECRET_KEYS = { 'pass' .. 'word', 'passwd', 'passphrase', 'pwd', 'token', 'secret', 'api' .. 'key', 'api' .. '_key', 'api-key', 'account', 'username', 'login' }

function R.redact(text, usernames)
    text = tostring(text == nil and '' or text)
    -- a Windows user folder in a path, either slash
    text = text:gsub('([A-Za-z]:[\\/]+[Uu][Ss][Ee][Rr][Ss][\\/]+)([^\\/%s"\'<>|:*?]+)', '%1%%USER%%')
    text = text:gsub('([A-Za-z]:[\\/]+[Dd]ocuments and [Ss]ettings[\\/]+)([^\\/%s"\'<>|:*?]+)', '%1%%USER%%')
    text = text:gsub('([\\/][Uu][Ss][Ee][Rr][Ss][\\/]+)([^\\/%s"\'<>|:*?]+)', '%1%%USER%%')
    -- the user name of this PC wherever it stands (a whole word)
    for _, name in ipairs(usernames or {}) do
        name = tostring(name or '')
        if #name >= 3 and name ~= '%USER%' then
            text = text:gsub('%f[%w_]' .. ci_pattern(name) .. '%f[^%w_]', '%%USER%%')
        end
    end
    -- e-mail addresses
    text = text:gsub('[%w%._%%%+%-]+@[%w%-%.]+%.%a%a+', '<email>')
    -- IPv4 addresses (each part 0..255, up to three digits)
    text = text:gsub('(%d+)%.(%d+)%.(%d+)%.(%d+)', function(a, b, c, d)
        for _, p in ipairs({ a, b, c, d }) do
            if #p > 3 or tonumber(p) > 255 then return nil end
        end
        return '<ip>'
    end)
    -- key = value pairs that carry a secret
    for _, key in ipairs(SECRET_KEYS) do
        text = text:gsub('(%f[%w_]' .. ci_pattern(key) .. '%s*[=:]%s*)([^%s,;]+)', '%1<redacted>')
    end
    return text
end

-- ---------------------------------------------------------------- SHA-256 (pure Lua over the `bit` library)
local bit = rawget(_G, 'bit')
if bit == nil then
    local ok, mod = pcall(require, 'bit')
    if ok and type(mod) == 'table' then bit = mod end
end

local K = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
    0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
    0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
    0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}

function R.has_hash() return bit ~= nil end

local Sha = {}
Sha.__index = Sha

function R.sha_new()
    if not bit then return nil end
    return setmetatable({ h = { 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19 }, buf = '', len = 0 }, Sha)
end

local W = {}
local function block(h, s, pos)
    local band, bxor, bnot, ror, rshift, tobit = bit.band, bit.bxor, bit.bnot, bit.ror, bit.rshift, bit.tobit
    local w = W
    local b1, b2, b3, b4
    for i = 0, 15 do
        b1, b2, b3, b4 = s:byte(pos + i * 4, pos + i * 4 + 3)
        w[i] = tobit(b1 * 16777216 + b2 * 65536 + b3 * 256 + b4)
    end
    for i = 16, 63 do
        local x, y = w[i - 15], w[i - 2]
        local s0 = bxor(ror(x, 7), ror(x, 18), rshift(x, 3))
        local s1 = bxor(ror(y, 17), ror(y, 19), rshift(y, 10))
        w[i] = tobit(w[i - 16] + s0 + w[i - 7] + s1)
    end
    local a, b, c, d, e, f, g, hh = h[1], h[2], h[3], h[4], h[5], h[6], h[7], h[8]
    for i = 0, 63 do
        local S1 = bxor(ror(e, 6), ror(e, 11), ror(e, 25))
        local ch = bxor(band(e, f), band(bnot(e), g))
        local t1 = tobit(hh + S1 + ch + K[i + 1] + w[i])
        local S0 = bxor(ror(a, 2), ror(a, 13), ror(a, 22))
        local maj = bxor(band(a, b), band(a, c), band(b, c))
        local t2 = tobit(S0 + maj)
        hh, g, f, e, d, c, b, a = g, f, e, tobit(d + t1), c, b, a, tobit(t1 + t2)
    end
    h[1], h[2], h[3], h[4] = tobit(h[1] + a), tobit(h[2] + b), tobit(h[3] + c), tobit(h[4] + d)
    h[5], h[6], h[7], h[8] = tobit(h[5] + e), tobit(h[6] + f), tobit(h[7] + g), tobit(h[8] + hh)
end

function Sha:update(data)
    self.len = self.len + #data
    local s = self.buf .. data
    local n = #s - (#s % 64)
    for pos = 1, n, 64 do block(self.h, s, pos) end
    self.buf = s:sub(n + 1)
end

function Sha:final()
    local len = self.len
    local pad = '\128' .. string.rep('\0', (55 - len) % 64)
    local bits_hi, bits_lo = math.floor(len * 8 / 4294967296), (len * 8) % 4294967296
    local tail = pad .. string.char(
        math.floor(bits_hi / 16777216) % 256, math.floor(bits_hi / 65536) % 256, math.floor(bits_hi / 256) % 256, bits_hi % 256,
        math.floor(bits_lo / 16777216) % 256, math.floor(bits_lo / 65536) % 256, math.floor(bits_lo / 256) % 256, bits_lo % 256)
    self:update(tail)
    local out = {}
    for i = 1, 8 do out[i] = bit.tohex(self.h[i]) end
    return table.concat(out)
end

function R.sha256(text)
    local s = R.sha_new()
    if not s then return nil end
    s:update(tostring(text))
    return s:final()
end

-- ---------------------------------------------------------------- reading the client (every read is guarded)
local function guard(fn, ...)
    local ok, a, b = pcall(fn, ...)
    if ok then return a, b end
    return nil
end

local SWITCHES = {
    { key = 'bard', label = 'Bard song radius', does = 'the Bard sings at the retail song radius' },
    { key = 'raise', label = 'Raise grace and safe spot', does = 'the safe seconds after a Raise and the healer safe spot' },
    { key = 'swap', label = 'Mate gear swap', does = 'mates changing into cast, weapon skill and Engaged gear' },
    { key = 'gear', label = 'Gear wrappers', does = 'the Gear tab choices and the cast precast sets' },
}
R.SWITCHES = SWITCHES

local function age_text(secs)
    if secs == nil then return 'unknown' end
    secs = math.max(0, math.floor(secs))
    if secs < 120 then return secs .. ' s ago' end
    if secs < 7200 then return math.floor(secs / 60) .. ' min ago' end
    return math.floor(secs / 3600) .. ' h ago'
end
R.age_text = age_text

-- what the engine said about one slot in its [gown-debug] answer: { part = { k = v } }
local function parse_debug(lines)
    local out = { head = {}, hooks = {}, switches = {}, mates = {}, why = {}, rows = {}, other = {} }
    for _, l in ipairs(lines or {}) do
        local kv = {}
        for k, v in l:gmatch('(%w+)=(%S+)') do kv[k] = v end
        local p = kv.part
        if p == 'engine' then out.head = kv
        elseif p == 'hooks' then out.hooks = kv
        elseif p == 'switches' then out.switches = kv
        elseif p == 'mate' and kv.slot then out.mates[kv.slot] = kv
        elseif p == 'why' and kv.slot then out.why[kv.slot] = kv
        elseif p == 'row' and kv.slot then
            out.rows[kv.slot] = out.rows[kv.slot] or {}
            local list = out.rows[kv.slot]
            list[#list + 1] = kv
        elseif p == 'end' then out.last = kv
        else out.other[#out.other + 1] = kv end
    end
    return out
end
R.parse_debug = parse_debug

local function untoken(v)
    if v == nil then return nil end
    return (tostring(v):gsub('_', ' '))
end

-- env: all optional; every field is a function or a table the window code supplies, so a test can stand in for the game
--   env.version, env.build, env.now() (the add-on clock), env.root() (the config folder), env.addon_path
--   env.bridge (gambits_gown_bridge), env.gown (gr_gown), env.ed (gr_editor), env.tp (the chat queue), env.settings (the saved settings table)
--   env.errors (G.errlog.list), env.usernames, env.list_files(), env.engine_rows (the generated rows, job -> rows), env.party(), env.zone()
function R.gather(env)
    env = env or {}
    local snap = { version = env.version, build = env.build, clock = guard(env.now) or 0, wall = os.time() }
    local B = env.bridge
    snap.engine = { answered = false, push = nil, orders = nil, squad_mode = nil, aoe = nil, version_line = replies.version }
    if B then
        snap.engine.answered = guard(B.answered) == true
        snap.engine.push = B.push
        snap.engine.orders = B.orders
        snap.engine.squad_mode = guard(B.squad_mode)
        snap.engine.aoe = guard(B.aoe_range)
        snap.switch = {}
        for _, s in ipairs(SWITCHES) do
            local v = B.switch and B.switch[s.key]
            snap.switch[s.key] = v    -- true | false | nil (not heard)
        end
        snap.switch_line = replies.switch
        snap.last_error = B.last_error
        snap.all_ack = B.all_ack
    end
    local tp = env.tp
    if tp then
        snap.chat = { debug = tp.debug == true, hide = tp.hide == true, quiet = tp.quiet == true, push_on = tp.push_on == true, sent = tp.stats and tp.stats.sent }
        snap.queue = { pending = guard(function() return tp:pending() end) }
        local held, why = guard(function() return tp:held() end)
        snap.queue.held = held
        snap.queue.why = why
    end
    local cfg = env.settings
    if type(cfg) == 'table' then
        snap.settings = {}
        for _, k in ipairs({ 'theme', 'font', 'scale', 'opacity', 'density', 'interval', 'hide_echo', 'quiet', 'at_chat', 'mate_orders', 'button', 'gsq_enabled',
            'gear_gambits', 'gear_noblink', 'reduce_motion', 'win_w', 'win_h', 'refs', 'vault_on', 'first_run' }) do
            if cfg[k] ~= nil then snap.settings[#snap.settings + 1] = { k, cfg[k] } end
        end
    end
    snap.party = guard(env.party) or {}
    snap.zone = guard(env.zone)
    snap.player = guard(env.player)

    -- the mates: from the slots the engine has answered for
    snap.mates = {}
    if B then
        local slots = guard(B.slots) or {}
        local nowB = (B.settings and type(B.settings.now) == 'function' and guard(B.settings.now)) or os.time()
        for _, slot in ipairs(slots) do
            local st = guard(B.state, slot)
            if type(st) == 'table' then
                local m = { slot = slot, name = st.name, job = st.job, level = st.level, sub = st.sub, owner = st.owner, lit = st.lit == true, idle = st.idle == true,
                    needs_call = st.needs_call == true, out = st.out, known = st.known == true, unknown = st.unknown == true, stale = st.stale == true,
                    rows_count = st.rows_count, paused = st.paused == true, pause_reason = st.pause_reason, tier = st.tier, nlist = st.nlist, last = st.last,
                    squad_actions = st.squad_actions, mode = nil, erev = st.erev }
                m.tag = env.ed and env.ed.mate_ownership and guard(function() return env.ed.mate_ownership({ slot = slot }).tag end) or nil
                m.rows_total, m.rows_on = 0, 0
                for _, r in ipairs(st.rows or {}) do
                    m.rows_total = m.rows_total + 1
                    if r.on then m.rows_on = m.rows_on + 1 end
                end
                if st.last_at then m.last_age = nowB - st.last_at end
                if st.status_at then m.status_age = nowB - st.status_at end
                if st.last_ack then m.ack = { cmd = st.last_ack.cmd, ok = st.last_ack.ok, age = nowB - (st.last_ack.at or nowB) } end
                if st.error then m.err = { cmd = st.error.cmd, reason = st.error.reason, age = nowB - (st.error.at or nowB) } end
                if st.last_rule then m.rule = { op = st.last_rule.op, row = st.last_rule.row, ok = st.last_rule.ok, reason = st.last_rule.reason, age = nowB - (st.last_rule.at or nowB) } end
                local rows = env.engine_rows and env.engine_rows.jobs
                if rows and st.job then
                    local def = rows[tostring(st.job):upper()]
                    m.job_has_rules = def ~= nil and type(def.rows) == 'table' and #def.rows > 0
                end
                snap.mates[#snap.mates + 1] = m
            end
        end
    end
    snap.engine_debug = replies.debug_state ~= 'none' and { state = replies.debug_state, lines = replies.debug, at = replies.debug_at } or nil
    snap.replies = {}
    for _, r in ipairs(replies.list) do snap.replies[#snap.replies + 1] = { age = os.time() - r.wall, text = r.text } end
    snap.errors = {}
    for _, e in ipairs(env.errors or {}) do
        snap.errors[#snap.errors + 1] = { name = e.name, count = e.count, first = e.first, last = e.last, text = e.text or e.err }
    end
    snap.ring = R.ring()
    snap.usernames = env.usernames
    return snap
end

-- ---------------------------------------------------------------- Why nothing happened
-- Returns the verdict of one mate: { verdict = '...', blocks = true|false|nil, lines = { ... } }. A reason that cannot be known says 'unknown'.
-- the plain words of a row's skip kind
local KIND_WORDS = {
    off = 'OFF (the row switch is off)', coming_soon = 'not built yet (Coming soon)', out_of_fight = 'skipped: it runs only in a fight',
    level = 'skipped: her level is too low', sub_job = 'skipped: it needs another sub job', error_skip = 'skipped: it raised an error and rests 30 s',
    camp = 'skipped: she is held still at a camp', town = 'skipped: songs are quiet in town', offense_wait = 'skipped: offense is on hold',
    out_of_place = 'skipped: she is out of place and walks to her spot first', cond = 'skipped: condition false', error = 'ERROR in the row',
    nothing = 'skipped: nothing to do (no valid target in range, or recast not ready)', stuck = 'skipped: its walk made no progress',
    unknown = 'skipped: unknown reason', ran = 'RAN', not_reached = 'not reached',
}

-- "row 10 ally_tank_no_march: OFF; row 11 ...: skipped: condition false: not ally_has_song(...); row 17 sing_minuet: RAN" from the part=row lines
local function row_lines(rows)
    local out, i = {}, 1
    while i <= #rows do
        local r = rows[i]
        if r.k == 'earlier_won' then
            local j = i
            while rows[j + 1] and rows[j + 1].k == 'earlier_won' do j = j + 1 end
            out[#out + 1] = string.format('  rows %s to %s: not reached, row %s ran first', r.n, rows[j].n, r.d or '?')
            i = j + 1
        else
            local words = KIND_WORDS[r.k] or ('skipped: ' .. untoken(r.k or '?'))
            local det = r.d and r.d ~= '-' and (r.k == 'cond' or r.k == 'offense_wait' or r.k == 'ran') and (': ' .. r.d) or ''
            out[#out + 1] = string.format('  row %s %s: %s%s', r.n, r.id or '?', words, det)
            i = i + 1
        end
    end
    return out
end
R.row_lines = row_lines

function R.why(snap, m, dbg)
    local lines = {}
    local function add(text) lines[#lines + 1] = text end
    local eng = snap.engine or {}
    local verdict, blocks
    local d = dbg and dbg.why and dbg.why[tostring(m.slot)] or nil
    if not eng.answered then
        verdict, blocks = 'unknown: the engine has not answered yet (no [gown-status] line seen). Open the window once, or press Refresh in Options.', nil
    elseif not m.known or m.unknown or m.stale then
        verdict, blocks = 'unknown: no fresh answer from the engine for her (last status ' .. age_text(m.status_age) .. ').', nil
    elseif m.owner == 0 then
        verdict, blocks = 'NOT ACTIVE (Stock): Squads runs her. Gambits does nothing for her until you press Activate.', true
    elseif m.owner == 2 then
        verdict, blocks = 'STOPPED: Gambits holds her and runs no row until you press Activate.', true
    elseif m.needs_call then
        verdict, blocks = 'NEEDS A CALL: she was called before Gambits took her, so Squads still runs her until she is called again (Call squad).', true
    elseif m.idle then
        verdict, blocks = 'READY, not Active: Gambits owns her but she behaves as stock until you press Activate.', true
    elseif m.paused then
        verdict, blocks = 'PAUSED: ' .. tostring(m.pause_reason or 'reason unknown') .. '.', true
    elseif eng.squad_mode == 'squads' then
        verdict, blocks = 'SQUAD MODE is Squads: the engine runs no Gambits row in this mode.', true
    elseif m.job_has_rules == false then
        verdict, blocks = 'NO RULES for her job (' .. tostring(m.job) .. ') in this build: nothing can fire.', true
    elseif (m.rows_count or 0) == 0 and m.rows_total == 0 then
        verdict, blocks = 'her list is EMPTY: no row to evaluate.', true
    elseif m.rows_total > 0 and m.rows_on == 0 then
        verdict, blocks = 'every row of her list is switched OFF.', true
    elseif m.lit then
        verdict, blocks = 'ACTIVE: the engine says her rows run. If a row did not fire, see the last row and the condition below.', false
    else
        verdict, blocks = 'owned and loaded, but the engine reports no recent run (active=0). Unknown why.', nil
    end
    add('gate: ' .. verdict)
    -- switches that are OFF
    local off = {}
    for _, s in ipairs(SWITCHES) do
        if snap.switch and snap.switch[s.key] == false then off[#off + 1] = s.label .. ' (' .. s.does .. ' is stock)' end
    end
    if #off > 0 then
        add('override switches OFF: ' .. table.concat(off, '; '))
    else
        local heard = snap.switch ~= nil and (snap.switch.bard ~= nil or snap.switch.raise ~= nil or snap.switch.swap ~= nil or snap.switch.gear ~= nil)
        add(heard and 'override switches OFF: none' or 'override switches OFF: unknown (the engine has not told this add-on; the window assumes ON)')
    end
    -- the engine connection
    if eng.push == true or (snap.chat and snap.chat.push_on) then
        add('engine attached: yes (the server confirmed !gown push on)')
    else
        add('engine attached: NO or unknown (the server did not confirm !gown push on, so rows do not update by themselves)')
    end
    add('!ask router: ' .. (eng.orders == true and 'available' or (eng.orders == false and 'UNAVAILABLE (the server said it has no squad orders)' or 'unknown (not asked yet)')))
    -- the rows
    add(string.format('rules: %s rows known, %s switched on%s', tostring(m.rows_count or '?'), tostring(m.rows_total > 0 and m.rows_on or 'unknown'),
        m.tier and (', list level ' .. tostring(m.tier)) or ''))
    -- the last row and the first failed condition
    if m.last then
        add('last row that acted: ' .. tostring(m.last) .. (m.last_age and (', first seen ' .. age_text(m.last_age)) or ''))
    else
        add('last row that acted: none reported')
    end
    local cond = d and d.whyrow and d.whyrow ~= 'unknown' and untoken(d.whyrow) or nil
    add('first condition that failed: ' .. (cond or 'unknown (the client cannot see conditions; the engine reports them row by row only after !gown why, see the row list when there is one)'))
    if d and d.reason then add('engine reason: ' .. untoken(d.reason)) end
    local rowlist = dbg and dbg.rows and dbg.rows[tostring(m.slot)] or nil
    if rowlist and #rowlist > 0 then
        add('row by row, in list order, at her last decision (' .. (d and d.rowrec and d.rowrec:gsub('^age_(%d+)$', '%1 s ago') or '?') .. '):')
        for _, l in ipairs(row_lines(rowlist)) do add(l) end
    elseif d and d.rowrec == 'none' then
        add('row by row: unknown (the engine kept no decision for her: she was not evaluated in the last seconds, so she is not Active, or she is in Squads mode)')
    else
        add('row by row: unknown (no row record came from the engine; an older engine, or the report was made with /gambit debug local). With !gown why on the server log prints a [gown-why] line for every skipped row.')
    end
    -- what the server last said about her
    local said = { 'status ' .. age_text(m.status_age) }
    if m.ack then said[#said + 1] = 'ack ' .. tostring(m.ack.cmd) .. (m.ack.ok and ' ok ' or ' FAILED ') .. age_text(m.ack.age) end
    if m.err then said[#said + 1] = 'error ' .. tostring(m.err.cmd) .. ' ' .. tostring(m.err.reason) .. ' ' .. age_text(m.err.age) end
    if m.rule then said[#said + 1] = 'rule ' .. tostring(m.rule.op) .. ' ' .. tostring(m.rule.row) .. (m.rule.ok and ' ok ' or (' FAILED ' .. tostring(m.rule.reason) .. ' ')) .. age_text(m.rule.age) end
    add('last server reply for her: ' .. table.concat(said, '; '))
    return { verdict = verdict, blocks = blocks, lines = lines }
end

-- ---------------------------------------------------------------- the text of the file
local HEADER = {
    'GAMBITS REVAMPED DEBUG REPORT',
    'This file lists the add-on version, the files of the add-on folder, your override switches, the state of each mate and why a gambit may not have fired,',
    'the engine\'s own answer when it came, the last server lines, the add-on\'s errors and its recent log. It holds character names only: no account name,',
    'sign-in details, e-mail, IP address, and a Windows user folder is written %USER%. The add-on sent nothing: the file is on your PC and you choose whether to send it.',
}

local function section(out, title)
    out[#out + 1] = ''
    out[#out + 1] = '== ' .. title .. ' =='
end

function R.render(snap)
    snap.party, snap.mates, snap.replies, snap.errors, snap.ring = snap.party or {}, snap.mates or {}, snap.replies or {}, snap.errors or {}, snap.ring or {}
    local out = {}
    for _, l in ipairs(HEADER) do out[#out + 1] = l end
    section(out, 'Report')
    out[#out + 1] = 'created: ' .. os.date('%Y-%m-%d %H:%M:%S', snap.wall or os.time()) .. ' (this PC\'s clock)'
    out[#out + 1] = 'add-on: GambitsRevamped ' .. tostring(snap.version or '?') .. ', build ' .. tostring(snap.build or '?')
    out[#out + 1] = 'report format: ' .. R.VERSION
    out[#out + 1] = 'hashing: ' .. (snap.hash_mode or 'not run')
    local eng = snap.engine or {}
    out[#out + 1] = 'engine version line: ' .. tostring(eng.version_line or 'unknown (never asked this session)')
    out[#out + 1] = 'game and Ashita version: unknown (not exposed to add-ons)'
    out[#out + 1] = 'zone: ' .. tostring(snap.zone or 'unknown')
    if snap.player then out[#out + 1] = 'you: ' .. tostring(snap.player) end
    out[#out + 1] = 'party: ' .. (#snap.party > 0 and table.concat(snap.party, ', ') or 'unknown')

    section(out, 'Why nothing happened')
    local dbg = snap.engine_debug and parse_debug(snap.engine_debug.lines) or nil
    if #snap.mates == 0 then
        out[#out + 1] = 'No mate is known to the add-on: the engine has not answered for any slot yet (unknown). Open the window once, or press Refresh in Options.'
    end
    for _, m in ipairs(snap.mates) do
        local w = R.why(snap, m, dbg)
        out[#out + 1] = string.format('Mate %s: %s (%s %s%s)  state: %s', tostring(m.slot), tostring(m.name or 'unknown'), tostring(m.job or '?'), tostring(m.level or '?'),
            m.sub and ('/' .. m.sub) or '', tostring(m.tag or 'unknown'))
        for _, l in ipairs(w.lines) do out[#out + 1] = '  ' .. l end
    end

    section(out, 'Override switches (Options > Revamped overrides)')
    for _, s in ipairs(SWITCHES) do
        local v = snap.switch and snap.switch[s.key]
        out[#out + 1] = string.format('%-26s %s', s.label, v == true and 'ON' or (v == false and 'OFF' or 'ON (default, not heard from the engine)'))
    end
    out[#out + 1] = '!gown switch reply: ' .. tostring(snap.switch_line or 'not cached')

    section(out, 'Gate state of the add-on')
    out[#out + 1] = 'engine answered: ' .. tostring(eng.answered == true)
    out[#out + 1] = 'push confirmed: ' .. tostring(eng.push)
    out[#out + 1] = '!ask router (squad orders): ' .. (eng.orders == nil and 'unknown' or tostring(eng.orders))
    out[#out + 1] = 'squad mode: ' .. tostring(eng.squad_mode or 'unknown') .. ', buff range: ' .. tostring(eng.aoe or 'unknown')
    if snap.chat then
        out[#out + 1] = string.format('chat echo: %s; quiet filter: %s; debug echo: %s; lines sent this session: %s', snap.chat.hide and 'hidden' or 'shown',
            snap.chat.quiet and 'on' or 'off', snap.chat.debug and 'on' or 'off', tostring(snap.chat.sent))
    end
    if snap.queue then
        out[#out + 1] = 'send queue: ' .. tostring(snap.queue.pending) .. ' waiting' .. (snap.queue.held and (', held: ' .. tostring(snap.queue.why or snap.queue.held)) or '')
    end

    section(out, 'Mates (what the add-on knows)')
    if #snap.mates == 0 then out[#out + 1] = '(none)' end
    for _, m in ipairs(snap.mates) do
        out[#out + 1] = string.format('slot %s  %s  %s %s%s  owner=%s  lit=%s  idle=%s  needs_call=%s  out=%s  rows=%s/%s on  list level=%s  list id=%s  last=%s',
            tostring(m.slot), tostring(m.name or '?'), tostring(m.job or '?'), tostring(m.level or '?'), m.sub and ('/' .. m.sub) or '', tostring(m.owner), tostring(m.lit),
            tostring(m.idle), tostring(m.needs_call), tostring(m.out), tostring(m.rows_on), tostring(m.rows_total), tostring(m.tier), tostring(m.nlist), tostring(m.last))
    end

    section(out, 'Engine answer to !gown debug report')
    if snap.engine_debug then
        out[#out + 1] = 'state: ' .. snap.engine_debug.state
        for _, l in ipairs(snap.engine_debug.lines) do out[#out + 1] = l end
    else
        out[#out + 1] = snap.engine_request or 'not asked (/gambit debug local) or no answer: an engine without the debug command, or not connected. unknown.'
    end

    section(out, 'Window and settings')
    for _, kv in ipairs(snap.settings or {}) do out[#out + 1] = tostring(kv[1]) .. ' = ' .. tostring(kv[2]) end

    section(out, 'Last server lines ([gown-*], ' .. #snap.replies .. ' of ' .. R.REPLY_MAX .. ')')
    for _, r in ipairs(snap.replies) do out[#out + 1] = age_text(r.age) .. '  ' .. r.text end
    if #snap.replies == 0 then out[#out + 1] = '(none seen)' end

    section(out, 'Captured errors (' .. #snap.errors .. ')')
    local used = 0
    for _, e in ipairs(snap.errors) do
        local text = string.format('%s, x%s, first %s, last %s:\n%s', tostring(e.name), tostring(e.count), tostring(e.first), tostring(e.last), tostring(e.text))
        if used + #text > R.ERRORS_MAX then
            out[#out + 1] = '(more errors left out to keep the file small)'
            break
        end
        used = used + #text
        out[#out + 1] = text
    end
    if #snap.errors == 0 then out[#out + 1] = '(none this session)' end

    section(out, 'Install files (' .. tostring(snap.files and #snap.files or 0) .. ')')
    if snap.files_note then out[#out + 1] = snap.files_note end
    for _, f in ipairs(snap.files or {}) do
        out[#out + 1] = string.format('%s  %9s  %s', f.hash or '(no hash)', tostring(f.size or '?'), f.name)
    end
    if not snap.files or #snap.files == 0 then out[#out + 1] = snap.files_note or '(file list unavailable)' end

    -- the log goes last: it is the part that is cut first when the file is too big
    section(out, 'Log (the last ' .. #snap.ring .. ' lines of ' .. R.RING_MAX .. ')')
    local head = table.concat(out, '\n')
    local first = 1
    local function build()
        local parts = { head }
        for i = first, #snap.ring do parts[#parts + 1] = snap.ring[i] end
        return R.redact(table.concat(parts, '\n'), snap.usernames) .. '\n'
    end
    local text = build()
    while #text > R.FILE_MAX and first <= #snap.ring do
        first = math.min(#snap.ring + 1, first + 10)
        text = build()
    end
    if #text > R.FILE_MAX then text = text:sub(1, R.FILE_MAX - 44) .. '\n[cut: the file reached its size limit]\n' end
    return text
end

-- ---------------------------------------------------------------- one run: hash the files over frames, ask the engine, write the file
local job

function R.status()
    if not job then return 'idle' end
    return job.done and 'done' or 'working'
end

function R.last()
    return R.last_result
end

local function norm(path) return (tostring(path):gsub('\\', '/')) end

-- the names of the files under the add-on folder: the host listing when it has one, else the modules this add-on loaded
local function list_files(env)
    local base = norm(env.addon_path or '')
    if base ~= '' and not base:match('/$') then base = base .. '/' end
    local names = {}
    local fs = rawget(_G, 'ashita') and ashita.fs
    local list
    if env.list_files then list = guard(env.list_files)
    elseif fs and type(fs.get_dir) == 'function' then list = guard(fs.get_dir, base, '.*', true) end
    if type(list) == 'table' then
        for _, n in ipairs(list) do
            local rel = norm(n)
            if rel:sub(1, #base) == base then rel = rel:sub(#base + 1) end
            if rel ~= '' and not rel:match('/$') then names[#names + 1] = rel end
        end
        table.sort(names)
        return names, nil
    end
    -- no listing: the entry file, BUILD.txt and every module that was loaded from this folder
    names = { 'GambitsRevamped.lua', 'BUILD.txt' }
    local seen = { ['GambitsRevamped.lua'] = true, ['BUILD.txt'] = true }
    for mod in pairs(package.loaded) do
        if type(mod) == 'string' and (mod:match('^gr_') or mod:match('^gambits_') or mod:match('^xikit%.')) then
            local rel = mod:gsub('%.', '/') .. '.lua'
            if not seen[rel] then seen[rel] = true names[#names + 1] = rel end
        end
    end
    table.sort(names)
    return names, 'file listing unavailable here: the modules this add-on loaded are listed'
end

-- env: see R.gather, plus env.send_engine (function: asks the engine, true when queued), env.say(text), env.write(path, text) -> ok, err
-- opts.local_only: do not ask the engine
function R.begin(env, opts)
    if job and not job.done then return false, 'a report is already being made' end
    opts = opts or {}
    local names, note = list_files(env)
    job = { env = env, names = names, note = note, i = 0, files = {}, cur = nil, done = false, started = guard(env.now) or 0,
        engine = 'skipped', local_only = opts.local_only == true, hash = R.has_hash() }
    if not job.local_only and env.send_engine then
        R.debug_reset()
        if env.send_snap then
            -- `!gown why snap` first: the engine then keeps the row by row decision of its next ticks (memory only, 30 s), and the report line follows
            job.engine = guard(env.send_snap) and 'snap' or 'snap_failed'
            job.snap_at = guard(env.now) or 0
        end
        if job.engine ~= 'snap' then
            local ok = guard(env.send_engine)
            job.engine = ok and 'waiting' or 'not sent'
            job.asked_at = guard(env.now) or 0
        end
    end
    return true
end

local function read_budget(j, budget)
    local env = j.env
    local base = norm(env.addon_path or '')
    if base ~= '' and not base:match('/$') then base = base .. '/' end
    while budget > 0 do
        if not j.cur then
            j.i = j.i + 1
            local name = j.names[j.i]
            if not name then return true end
            local f = io.open(base .. name, 'rb')
            if f then
                j.cur = { name = name, f = f, size = 0, sha = j.hash and R.sha_new() or nil }
            else
                j.files[#j.files + 1] = { name = name, size = nil, hash = nil }
            end
        else
            local c = j.cur
            local chunk = c.f:read(math.min(budget, 65536))
            if chunk and #chunk > 0 then
                c.size = c.size + #chunk
                if c.sha then c.sha:update(chunk) end
                budget = budget - #chunk
            else
                c.f:close()
                j.files[#j.files + 1] = { name = c.name, size = c.size, hash = c.sha and c.sha:final() or nil }
                j.cur = nil
                budget = budget - 1
            end
        end
    end
    return false
end

function R.tick()
    if not job or job.done then return end
    local env = job.env
    local ok, err = pcall(function()
        if not job.hashed then
            job.hashed = read_budget(job, R.HASH_BUDGET)
            return
        end
        if job.engine == 'snap' then
            if (guard(env.now) or 0) - job.snap_at < R.SNAP_SECONDS then return end
            local okS = guard(env.send_engine)
            job.engine = okS and 'waiting' or 'not sent'
            job.asked_at = guard(env.now) or 0
            return
        end
        local waited = (guard(env.now) or 0) - (job.asked_at or job.started)
        local dbgState = replies.debug_state
        if job.engine == 'waiting' and dbgState ~= 'done' and waited < R.WAIT_SECONDS then return end
        local snap = R.gather(env)
        snap.files, snap.files_note = job.files, job.note
        snap.hash_mode = job.hash and 'SHA-256 of every file, computed in Lua by this add-on' or 'size only (this Lua has no bit library, so no SHA-256)'
        if job.engine == 'waiting' and dbgState ~= 'done' then
            snap.engine_request = dbgState == 'collecting' and nil or 'asked, no answer within ' .. R.WAIT_SECONDS .. ' s (an engine without the debug command, or not connected). unknown.'
        elseif job.engine == 'not sent' then
            snap.engine_request = 'not sent (the add-on has no connection to the server yet). unknown.'
        elseif job.engine == 'skipped' then
            snap.engine_request = 'not asked (/gambit debug local).'
        end
        local text = R.render(snap)
        local root = env.root and guard(env.root)
        local stamp = os.date('%Y%m%d-%H%M%S', snap.wall)
        local path = tostring(root or '') .. R.PREFIX .. stamp .. '.txt'
        local wrote, why = false, 'no folder'
        if root then
            if env.write then wrote, why = env.write(path, text)
            else
                local f, e = io.open(path, 'wb')
                if f then f:write(text) f:close() wrote = true else why = e end
            end
        end
        job.done = true
        R.last_result = { ok = wrote == true, path = path, bytes = #text, why = why, stamp = stamp }
        R.log('report', wrote and ('debug report written: ' .. #text .. ' bytes') or ('debug report not written: ' .. tostring(why)))
        if env.say then
            if wrote then
                env.say('debug report saved: ' .. path .. ' (' .. #text .. ' bytes). Read it, then send it only if you want to.')
            else
                env.say('debug report could not be written (' .. tostring(why) .. ').')
            end
        end
    end)
    if not ok then
        job.done = true
        R.last_result = { ok = false, why = tostring(err) }
        R.log('error', 'debug report failed: ' .. tostring(err))
        if env.say then env.say('debug report failed: ' .. tostring(err):match('^[^\n]*')) end
    end
end

function R.reset()
    job = nil
    R.last_result = nil
end

return R
