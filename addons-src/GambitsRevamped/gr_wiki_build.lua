--[[
gr_wiki_build.lua: builds the BG Wiki lookup pack (wiki/bgwiki_lookup.lua) inside Gambits Revamped, in pure Lua.

The fallback for players without the bundled Python helper (gr_wiki_helper.lua). It needs nothing but stock Ashita v4
(LuaJIT: io, os, string, the bit library) and the PUBLISHER'S OWN release files of ffxi-dev/wiki-dumps, which the
player puts here (gzipped as published, or already unpacked):

  <Ashita>/config/addons/GambitsRevamped/wiki/source/bg-wiki.jsonl.gz            (or bg-wiki.jsonl)
  <Ashita>/config/addons/GambitsRevamped/wiki/source/bg-wiki-redirects.jsonl.gz  (or bg-wiki-redirects.jsonl)
  <Ashita>/config/addons/GambitsRevamped/wiki/source/manifest.json               (optional: release date, byte sizes)
  <Ashita>/config/addons/GambitsRevamped/wiki/names.txt                          (optional: extra titles, one per line)

Why these files and not the SQLite index: the index is a derived file (built by a separate Python step, FTS5) and
a pure-Lua SQLite reader would be a second database engine to maintain. The JSONL archives are what the publisher
releases; a gzip inflater is about 200 lines and the records are flat JSON objects. Nothing is downloaded, nothing
is written outside wiki/, and no BG Wiki text lives in the repository.

/gambit wiki build [folder] starts it. The work runs in a coroutine, resumed once per frame for BUDGET seconds, so the
game keeps drawing; the Wiki panel shows a progress line. Memory is bounded: one line at a time (MAX_LINE), a 96 KB
inflate window, and only the wanted titles (MAX_NAMES) are kept.
]]

local unpack = rawget(_G, "unpack") or rawget(table, "unpack")
local bit = rawget(_G, 'bit') or (pcall(require, 'bit') and require('bit')) or nil

local B = {
    BUDGET = 0.006, -- seconds of work per frame
    CHECK = 4096, -- bytes between two clock checks
    MAX_LINE = 2 * 1024 * 1024,
    MAX_LINES = 130000,
    MAX_NAMES = 5000,
    MAX_SNIP = 300,
    MAX_SECTIONS = 3,
    MAX_BODY = 200000,
    FORMAT = 1,
    EDITION = 'Community retail BG Wiki; advisory only, not private-server authority.',
    RELEASES = 'https://github.com/ffxi-dev/wiki-dumps/releases/tag/',
}

-- ---------------------------------------------------------------- text helpers (match the helper's tools)
local FOLD = {} -- Latin-1 letters to their ASCII base (what NFKD + ascii-ignore gives for these)
do
    local map = {
        [0xC0] = 'A', [0xC1] = 'A', [0xC2] = 'A', [0xC3] = 'A', [0xC4] = 'A', [0xC5] = 'A', [0xC7] = 'C',
        [0xC8] = 'E', [0xC9] = 'E', [0xCA] = 'E', [0xCB] = 'E', [0xCC] = 'I', [0xCD] = 'I', [0xCE] = 'I', [0xCF] = 'I',
        [0xD1] = 'N', [0xD2] = 'O', [0xD3] = 'O', [0xD4] = 'O', [0xD5] = 'O', [0xD6] = 'O', [0xD9] = 'U', [0xDA] = 'U',
        [0xDB] = 'U', [0xDC] = 'U', [0xDD] = 'Y', [0xE0] = 'a', [0xE1] = 'a', [0xE2] = 'a', [0xE3] = 'a', [0xE4] = 'a',
        [0xE5] = 'a', [0xE7] = 'c', [0xE8] = 'e', [0xE9] = 'e', [0xEA] = 'e', [0xEB] = 'e', [0xEC] = 'i', [0xED] = 'i',
        [0xEE] = 'i', [0xEF] = 'i', [0xF1] = 'n', [0xF2] = 'o', [0xF3] = 'o', [0xF4] = 'o', [0xF5] = 'o', [0xF6] = 'o',
        [0xF9] = 'u', [0xFA] = 'u', [0xFB] = 'u', [0xFC] = 'u', [0xFD] = 'y', [0xFF] = 'y', [0xA0] = ' ',
    }
    for cp, ch in pairs(map) do
        FOLD[string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64)] = ch
    end
end

function B.ascii(s)
    s = tostring(s or ''):gsub('[\192-\255][\128-\191]*', function(u) return FOLD[u] or '' end)
    return (s:gsub('[%z\1-\31\127-\255]', ' '))
end

function B.squash(s)
    return (B.ascii(s):lower():gsub('[^a-z0-9]', ''))
end

function B.canon(s)
    local c = tostring(s or ''):gsub('_', ' '):lower():gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', '')
    return c
end

local function quote(s, safe)
    safe = safe or ''
    return (s:gsub('[^%w_%.%-~]', function(c)
        if safe:find(c, 1, true) then return c end
        return string.format('%%%02X', c:byte())
    end))
end

local function lua_str(s)
    return '"' .. B.ascii(s):gsub('\\', '\\\\'):gsub('"', '\\"') .. '"'
end

local function strip_action(n)
    n = n:gsub('^%s+', ''):gsub('%s+$', ''):gsub('%s*%b()%s*$', '')
    local low = n:lower()
    for _, p in ipairs({ 'cast ', 'use ', 'sing ', 'ready ', 'do ', 'weapon skill: ', 'weapon skill ' }) do
        if low:sub(1, #p) == p then n = n:sub(#p + 1) break end
    end
    return (n:gsub('^%s+', ''):gsub('%s+$', ''))
end

-- the names Gambits Revamped needs: the engine rows' actions and arguments, and every spell / ability a job learns
function B.names_from_rows(text, add)
    for raw in text:gmatch("actionName%s*=%s*'(.-[^\\])'") do
        local name = raw:gsub("\\'", "'")
        add(strip_action(name))
        local rest = name .. ' or '
        for part in rest:gmatch('(.-)%s+or%s+') do add(strip_action((part:gsub('%.%.%.', '')))) end
    end
    for _, key in ipairs({ 'spell', 'ability', 'family', 'skill', 'ws' }) do
        for v in text:gmatch('%f[%w]' .. key .. "%s*=%s*'([%w_: ]+)'") do
            if #v >= 2 and #v <= 60 and v:upper() ~= 'BEST' then add((v:gsub('_', ' '))) end
        end
    end
    for inner in text:gmatch('%f[%w]spells%s*=%s*(%b{})') do
        for v in inner:gmatch("'([%w_: ]+)'") do
            if #v >= 2 and #v <= 60 then add((v:gsub('_', ' '))) end
        end
    end
end

function B.names_from_levels(text, add)
    for v in text:gmatch('%["([a-z0-9:\'%-]+)"%]%s*=') do
        if #v >= 2 and #v <= 60 then add(v) end
    end
end

-- ---------------------------------------------------------------- wikitext to short excerpts
local function clean_lines(body)
    local parts = {}
    for raw in (body .. '\n'):gmatch('([^\n]*)\n') do
        local ln = raw:gsub('^%s+', ''):gsub('%s+$', '')
        local low = ln:lower()
        if ln ~= '' and low:sub(1, 9) ~= 'category:' and not low:find('%.jpg%f[^%w]') and not low:find('%.png%f[^%w]')
            and not low:find('%.gif%f[^%w]') then
            local k, v = ln:match('^|%s*([^=|]-)%s*=%s*(.*)$')
            local skip = false
            if k and #k >= 1 and #k <= 40 then
                v = v:gsub('%s+$', '')
                local kl = k:lower()
                if v == '' or kl == 'image' or kl == 'image size' or kl == 'ffxidb' then skip = true end
                ln = k .. ': ' .. v
            end
            if not skip then
                ln = ln:gsub('^[%*#:; ]+', ''):gsub('|', ' ')
                if ln ~= '' then parts[#parts + 1] = ln end
            end
        end
    end
    local text = B.ascii(table.concat(parts, '; ')):gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', '')
    if #text > B.MAX_SNIP then
        local cut = text:sub(1, B.MAX_SNIP - 3)
        local sp = cut:match('.*() ')
        text = ((sp and sp - 1 > B.MAX_SNIP / 2) and cut:sub(1, sp - 1) or cut) .. '...'
    end
    return text
end

local function plain(part)
    part = part:gsub('%[%[([^%]\n]-)%]%]', function(inner)
        local after = inner:match('^[^|]+|(.*)$')
        return after or inner
    end)
    part = part:gsub('<[^<>]*>', ' '):gsub('{{', ' '):gsub('}}', ' '):gsub("''", '')
    local out = {}
    for ln in (part .. '\n'):gmatch('([^\n]*)\n') do
        if ln:find('%S') then out[#out + 1] = ln:gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', ''):sub(1, 400) end
    end
    return table.concat(out, '\n'):sub(1, 40000)
end

-- up to MAX_SECTIONS { heading, text, url } from one article's wikitext (the first 12 non-empty sections are looked at)
function B.sections(wikitext, url)
    local s = tostring(wikitext or ''):sub(1, B.MAX_BODY):gsub('<!%-%-.-%-%->', ' ')
    local secs, label, buf, looked = {}, 'Overview', {}, 0
    local function flush()
        if looked >= 12 or #secs >= B.MAX_SECTIONS then return end
        local body = plain(table.concat(buf, '\n'))
        if body:find('%S') then
            looked = looked + 1
            local t = clean_lines(body)
            if #t >= 12 then
                local h = B.ascii(label):gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', ''):sub(1, 120)
                if h == '' then h = 'Overview' end
                secs[#secs + 1] = { h, t, h == 'Overview' and url or (url .. '#' .. quote(h:gsub(' ', '_'), '/')) }
            end
        end
    end
    local heads = 0
    for ln in (s .. '\n'):gmatch('([^\n]*)\n') do
        local eq, lab = ln:match('^%s*(==+)%s*(.-)%s*==+%s*$')
        if eq and #eq <= 6 and #lab >= 1 and #lab <= 180 and heads < 300 then
            heads = heads + 1
            flush()
            label, buf = lab, {}
        else
            buf[#buf + 1] = ln
        end
    end
    flush()
    return secs
end

function B.valid_url(u, title)
    if type(u) == 'string' and #u < 1800 and (u:find('^https://www%.bg%-wiki%.com/ffxi/') or u:find('^https://bg%-wiki%.com/ffxi/'))
        and not u:find('[?#]') then
        return u
    end
    return 'https://www.bg-wiki.com/ffxi/' .. quote(tostring(title):gsub(' ', '_'), ":'()/,-")
end

-- ---------------------------------------------------------------- a small JSON reader (the archive lines are flat objects)
local ESC = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }

local function utf8(cp)
    if cp < 0x80 then return string.char(cp) end
    if cp < 0x800 then return string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64) end
    if cp < 0x10000 then
        return string.char(0xE0 + math.floor(cp / 4096), 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
    end
    return string.char(0xF0 + math.floor(cp / 262144), 0x80 + math.floor(cp / 4096) % 64, 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
end

local function unescape(raw)
    local out, i = {}, 1
    while true do
        local b = raw:find('\\', i, true)
        if not b then out[#out + 1] = raw:sub(i) break end
        out[#out + 1] = raw:sub(i, b - 1)
        local c = raw:sub(b + 1, b + 1)
        if c == 'u' then
            local cp = tonumber(raw:sub(b + 2, b + 5), 16) or 63
            i = b + 6
            if cp >= 0xD800 and cp < 0xDC00 and raw:sub(i, i + 1) == '\\u' then
                local lo = tonumber(raw:sub(i + 2, i + 5), 16)
                if lo and lo >= 0xDC00 and lo < 0xE000 then
                    cp = 0x10000 + (cp - 0xD800) * 1024 + (lo - 0xDC00)
                    i = i + 6
                end
            end
            out[#out + 1] = utf8(cp)
        else
            out[#out + 1] = ESC[c] or c
            i = b + 2
        end
    end
    return table.concat(out)
end

-- the string starting at the quote at i: (value, index after it)
local function jstring(s, i)
    local j = i + 1
    while true do
        local q = s:find('["\\]', j)
        if not q then return nil end
        if s:byte(q) == 34 then
            local raw = s:sub(i + 1, q - 1)
            if raw:find('\\', 1, true) then raw = unescape(raw) end
            return raw, q + 1
        end
        j = q + 2
    end
end

local jvalue
local function skip(s, i) return s:find('[^ \t\r\n]', i) or #s + 1 end

jvalue = function(s, i, depth)
    i = skip(s, i)
    local c = s:sub(i, i)
    if c == '"' then return jstring(s, i) end
    if depth > 8 then return nil end
    if c == '{' or c == '[' then
        local obj, close, n = {}, c == '{' and '}' or ']', 0
        i = skip(s, i + 1)
        if s:sub(i, i) == close then return obj, i + 1 end
        while true do
            local k
            if c == '{' then
                if s:sub(i, i) ~= '"' then return nil end
                k, i = jstring(s, i)
                if not k then return nil end
                i = skip(s, i)
                if s:sub(i, i) ~= ':' then return nil end
                i = i + 1
            end
            local v
            v, i = jvalue(s, i, depth + 1)
            if i == nil then return nil end
            if c == '{' then obj[k] = v else n = n + 1 obj[n] = v end
            i = skip(s, i)
            local d = s:sub(i, i)
            if d == close then return obj, i + 1 end
            if d ~= ',' then return nil end
            i = skip(s, i + 1)
        end
    end
    local num = s:match('^-?%d+%.?%d*[eE]?[-+]?%d*', i)
    if num and num ~= '' then return tonumber(num), i + #num end
    if s:sub(i, i + 3) == 'true' then return true, i + 4 end
    if s:sub(i, i + 4) == 'false' then return false, i + 5 end
    if s:sub(i, i + 3) == 'null' then return false, i + 4 end
    return nil
end

function B.json(s)
    local v, i = jvalue(s, 1, 0)
    if i == nil then return nil end
    return v
end

-- the title of an archive line without decoding the whole line (the publisher writes "title" first)
local function fast_title(line)
    local q = line:match('^%s*{%s*"title"%s*:%s*()"')
    if not q then return nil end
    return (jstring(line, q))
end

-- ---------------------------------------------------------------- inflate (RFC 1951) and gzip (RFC 1952), streaming
local LBASE = { 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258 }
local LEXT = { 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0 }
local DBASE = { 1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577 }
local DEXT = { 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13 }
local CLORDER = { 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 }
local FAST = 9

local band, rshift, lshift
if bit then
    band, rshift, lshift = bit.band, bit.rshift, bit.lshift
else
    band = function(a, b) -- b is always 2^n - 1 here
        return a % (b + 1)
    end
    rshift = function(a, n) return math.floor(a / 2 ^ n) end
    lshift = function(a, n) return a * 2 ^ n end
end

local function rev(code, len)
    local r = 0
    for _ = 1, len do
        r = r * 2 + code % 2
        code = math.floor(code / 2)
    end
    return r
end

-- a Huffman table from code lengths (0-based symbol list): counts / symbols for the slow path, a 9-bit fast table
local function huffman(lengths, n)
    local count, offs, symbol, fast = {}, {}, {}, {}
    for l = 0, 15 do count[l] = 0 end
    for s = 0, n - 1 do count[lengths[s] or 0] = count[lengths[s] or 0] + 1 end
    count[0] = 0
    offs[1] = 0
    for l = 1, 14 do offs[l + 1] = offs[l] + count[l] end
    for s = 0, n - 1 do
        local l = lengths[s] or 0
        if l ~= 0 then
            symbol[offs[l]] = s
            offs[l] = offs[l] + 1
        end
    end
    -- canonical codes for the fast table
    local code, nextc = 0, {}
    for l = 1, 15 do
        code = (code + (count[l - 1] or 0)) * 2
        nextc[l] = code
    end
    for s = 0, n - 1 do
        local l = lengths[s] or 0
        if l ~= 0 then
            local c = nextc[l]
            nextc[l] = c + 1
            if l <= FAST then
                local r = rev(c, l)
                for f = 0, 2 ^ (FAST - l) - 1 do fast[r + f * 2 ^ l] = s * 16 + l end
            end
        end
    end
    return { count = count, symbol = symbol, fast = fast }
end

local FIXED_L, FIXED_D
do
    local l = {}
    for s = 0, 143 do l[s] = 8 end
    for s = 144, 255 do l[s] = 9 end
    for s = 256, 279 do l[s] = 7 end
    for s = 280, 287 do l[s] = 8 end
    FIXED_L = huffman(l, 288)
    local d = {}
    for s = 0, 29 do d[s] = 5 end
    FIXED_D = huffman(d, 30)
end

-- a gzip stream reader over a file: B.gunzip(fh, emit, tick) calls emit(string) with the output in pieces
function B.gunzip(fh, emit, tick)
    local buf, pos, consumed = '', 1, 0
    local bitbuf, bitcnt = 0, 0
    local function byte()
        if pos > #buf then
            buf = fh:read(65536) or ''
            pos = 1
            if buf == '' then return nil end
        end
        local b = buf:byte(pos)
        pos = pos + 1
        consumed = consumed + 1
        return b
    end
    local function need(n)
        while bitcnt < n do
            local b = byte()
            if not b then error('truncated gzip stream', 0) end
            bitbuf = bitbuf + lshift(b, bitcnt)
            bitcnt = bitcnt + 8
        end
    end
    local function bits(n)
        if n == 0 then return 0 end
        need(n)
        local v = band(bitbuf, lshift(1, n) - 1)
        bitbuf = rshift(bitbuf, n)
        bitcnt = bitcnt - n
        return v
    end
    local function abyte()
        if bitcnt >= 8 then return bits(8) end
        return byte() or error('truncated gzip stream', 0)
    end
    local function decode(h)
        -- fast path: up to 9 bits at once, padded with zero bits at the very end of the input
        while bitcnt < FAST do
            local b = byte()
            if not b then break end
            bitbuf = bitbuf + lshift(b, bitcnt)
            bitcnt = bitcnt + 8
        end
        local e = h.fast[band(bitbuf, 511)]
        if e then
            local l = band(e, 15)
            if l <= bitcnt then
                bitbuf = rshift(bitbuf, l)
                bitcnt = bitcnt - l
                return rshift(e, 4)
            end
        end
        local code, first, index = 0, 0, 0
        local count, symbol = h.count, h.symbol
        for len = 1, 15 do
            code = code + bits(1)
            local c = count[len]
            if code - c < first then return symbol[index + (code - first)] end
            index = index + c
            first = (first + c) * 2
            code = code * 2
        end
        error('bad Huffman code', 0)
    end

    local o, n = {}, 0 -- output with the last 32 KB kept for back references
    local since = 0
    local function flush(keep)
        local upto = n - keep
        if upto <= 0 then return end
        local pieces = {}
        for i = 1, upto, 4096 do
            pieces[#pieces + 1] = string.char(unpack(o, i, math.min(upto, i + 4095)))
        end
        local moved = {}
        for i = upto + 1, n do moved[i - upto] = o[i] end
        o, n = moved, n - upto
        emit(table.concat(pieces))
    end
    local function put(b)
        n = n + 1
        o[n] = b
        since = since + 1
        if since >= B.CHECK then
            since = 0
            if n >= 98304 then flush(32768) end
            tick(consumed)
        end
    end

    local function block_codes(hl, hd)
        while true do
            local sym = decode(hl)
            if sym < 256 then
                put(sym)
            elseif sym == 256 then
                return
            else
                sym = sym - 257
                if sym >= 29 then error('bad length symbol', 0) end
                local len = LBASE[sym + 1] + bits(LEXT[sym + 1])
                local ds = decode(hd)
                if ds >= 30 then error('bad distance symbol', 0) end
                local dist = DBASE[ds + 1] + bits(DEXT[ds + 1])
                if dist > n then error('distance too far back', 0) end
                for _ = 1, len do put(o[n + 1 - dist]) end
            end
        end
    end

    local function dynamic()
        local nlen, ndist, ncode = bits(5) + 257, bits(5) + 1, bits(4) + 4
        local cl = {}
        for i = 0, 18 do cl[i] = 0 end
        for i = 1, ncode do cl[CLORDER[i]] = bits(3) end
        local hc = huffman(cl, 19)
        local lengths, i = {}, 0
        while i < nlen + ndist do
            local sym = decode(hc)
            if sym < 16 then
                lengths[i] = sym
                i = i + 1
            else
                local rep
                local val = 0
                if sym == 16 then
                    if i == 0 then error('repeat with no length', 0) end
                    val, rep = lengths[i - 1], 3 + bits(2)
                elseif sym == 17 then
                    rep = 3 + bits(3)
                else
                    rep = 11 + bits(7)
                end
                for _ = 1, rep do
                    lengths[i] = val
                    i = i + 1
                end
            end
        end
        local ll, dl = {}, {}
        for s = 0, nlen - 1 do ll[s] = lengths[s] end
        for s = 0, ndist - 1 do dl[s] = lengths[nlen + s] end
        block_codes(huffman(ll, nlen), huffman(dl, ndist))
    end

    local members = 0
    while true do
        -- gzip member header
        local id1 = byte()
        if id1 == nil then break end
        local id2, cm, flg = byte(), byte(), byte()
        if id1 ~= 0x1f or id2 ~= 0x8b or cm ~= 8 then
            if members > 0 then break end -- trailing garbage after a whole member: ignore, like gzip does
            error('not a gzip file', 0)
        end
        for _ = 1, 6 do byte() end -- mtime, xfl, os
        if band(flg, 4) ~= 0 then
            local xlen = byte() + 256 * byte()
            for _ = 1, xlen do byte() end
        end
        if band(flg, 8) ~= 0 then repeat until (byte() or 0) == 0 end
        if band(flg, 16) ~= 0 then repeat until (byte() or 0) == 0 end
        if band(flg, 2) ~= 0 then byte() byte() end
        bitbuf, bitcnt = 0, 0
        repeat
            local final = bits(1)
            local kind = bits(2)
            if kind == 0 then
                bits(bitcnt % 8) -- to the byte boundary; whole bytes already in the bit buffer are used first
                local len = abyte() + 256 * abyte()
                local nlen = abyte() + 256 * abyte()
                if len + nlen ~= 65535 then error('bad stored block', 0) end
                for _ = 1, len do put(abyte()) end
            elseif kind == 1 then
                block_codes(FIXED_L, FIXED_D)
            elseif kind == 2 then
                dynamic()
            else
                error('bad block type', 0)
            end
        until final == 1
        -- the trailer: CRC-32 (not checked) and ISIZE; drop the partial byte left in the bit buffer
        bits(bitcnt % 8)
        for _ = 1, 8 do abyte() end
        bitbuf, bitcnt = 0, 0
        members = members + 1
        flush(0)
        o, n = {}, 0
    end
    flush(0)
    return consumed
end

-- ---------------------------------------------------------------- lines from a file (gzip or plain)
local function each_line(path, gz, on_line, tick)
    local fh = io.open(path, 'rb')
    if not fh then error('cannot open ' .. path, 0) end
    local parts, size, lines, skipping = {}, 0, 0, false
    local function emit(chunk)
        local i = 1
        while true do
            local nl = chunk:find('\n', i, true)
            local piece = chunk:sub(i, (nl or 0) - 1)
            if not nl then piece = chunk:sub(i) end
            if not skipping then
                size = size + #piece
                if size > B.MAX_LINE then
                    skipping, parts = true, {} -- an oversized line is dropped whole, never kept in memory
                else
                    parts[#parts + 1] = piece
                end
            end
            if not nl then return end
            if not skipping then
                lines = lines + 1
                if lines > B.MAX_LINES then error('too many lines in ' .. path, 0) end
                on_line(table.concat(parts))
            end
            parts, size, skipping = {}, 0, false
            i = nl + 1
        end
    end
    local ok, err = pcall(function()
        if gz then
            B.gunzip(fh, emit, tick)
        else
            local done = 0
            while true do
                local chunk = fh:read(65536)
                if not chunk then break end
                done = done + #chunk
                emit(chunk)
                tick(done)
            end
        end
        if #parts > 0 then on_line(table.concat(parts)) end
    end)
    fh:close()
    if not ok then error(err, 0) end
end

local function exists(p)
    local f = io.open(p, 'rb')
    if f then f:close() return true end
    return false
end

local function size_of(p)
    local f = io.open(p, 'rb')
    if not f then return 0 end
    local n = f:seek('end') or 0
    f:close()
    return n
end

local function read_all(p, cap)
    local f = io.open(p, 'rb')
    if not f then return nil end
    local s = f:read(cap or 8 * 1024 * 1024)
    f:close()
    return s
end

-- the archive file for a base name: the .jsonl.gz as published, or an unpacked .jsonl
function B.find_source(dir, base)
    if exists(dir .. base .. '.jsonl') then return dir .. base .. '.jsonl', false end
    if exists(dir .. base .. '.jsonl.gz') then return dir .. base .. '.jsonl.gz', true end
    return nil
end

-- ---------------------------------------------------------------- the build
--[[ opts: source (folder, ends with /), out (file path), addon (addon folder, for the rows / levels files), names
(extra name list), mkdir (function), clock (function) ]]
function B.run(opts, progress)
    local src = opts.source
    local art, art_gz = B.find_source(src, 'bg-wiki')
    local red, red_gz = B.find_source(src, 'bg-wiki-redirects')
    if not art or not red then
        error('missing source files: put bg-wiki.jsonl.gz and bg-wiki-redirects.jsonl.gz (ffxi-dev/wiki-dumps release) in ' .. src, 0)
    end
    progress.phase, progress.note = 'names', 'collecting names'

    -- release date from the publisher's manifest, when present
    local release = ''
    local mf = read_all(src .. 'manifest.json', 65536)
    if mf then
        local m = B.json(mf)
        if type(m) == 'table' and m.corpus == 'ffxi-wiki-dumps' and type(m.generated) == 'string' then
            release = m.generated:sub(1, 10):gsub('-', '.')
        end
    end

    -- wanted names, as lookup keys (and the exact spelling each name had)
    local wanted, exact, count = {}, {}, 0
    local function add(name)
        if type(name) ~= 'string' then return end
        local k = B.squash(name)
        if k == '' or #k < 2 then return end
        if not wanted[k] then
            count = count + 1
            if count > B.MAX_NAMES then error('too many names (more than ' .. B.MAX_NAMES .. ')', 0) end
            wanted[k] = true
            exact[k] = {}
        end
        exact[k][B.canon(name)] = true
    end
    local rows = opts.rows_text or read_all(opts.addon .. 'gr_engine_rows.lua')
    local levels = opts.levels_text or read_all(opts.addon .. 'gr_levels_data.lua')
    if rows then B.names_from_rows(rows, add) end
    if levels then B.names_from_levels(levels, add) end
    for _, name in ipairs(opts.names or {}) do add(name) end

    local t0 = opts.clock()
    local total = size_of(art) + size_of(red)
    local before = 0
    local function tick(done)
        progress.done = before + done
        progress.total = total
        if opts.clock() - t0 >= B.BUDGET then
            coroutine.yield()
            t0 = opts.clock()
        end
    end

    -- pass 1: redirects (src -> dst, both canonical). A wanted name that is only a redirect wants its target too.
    progress.phase, progress.note = 'redirects', 'reading redirects'
    local redirects, alias_of = {}, {}
    each_line(red, red_gz, function(line)
        local v = B.json(line)
        if type(v) == 'table' and type(v.from) == 'string' and type(v.to) == 'string' and #v.from <= 512 and #v.to <= 512 then
            local s, d = B.canon(v.from), B.canon((v.to:gsub('#.*$', '')))
            if s ~= '' and d ~= '' then
                redirects[#redirects + 1] = { s, d }
                local sk = B.squash(s)
                if wanted[sk] then
                    local dk = B.squash(d)
                    if dk ~= '' and not wanted[dk] then alias_of[dk] = true end
                end
            end
        end
    end, tick)
    before = size_of(red)
    for k in pairs(alias_of) do
        if not wanted[k] then wanted[k], exact[k] = true, {} end
    end

    -- pass 2: articles. Only lines whose title is wanted are decoded in full.
    progress.phase, progress.note = 'articles', 'reading articles'
    local cands, scanned = {}, 0
    each_line(art, art_gz, function(line)
        scanned = scanned + 1
        progress.scanned = scanned
        local title = fast_title(line)
        local v
        if title == nil then
            v = B.json(line)
            title = type(v) == 'table' and v.title or nil
        end
        if type(title) ~= 'string' or #title > 512 then return end
        local k = B.squash(title)
        if not wanted[k] or not title:sub(1, 1):find('%w') then return end
        v = v or B.json(line)
        if type(v) ~= 'table' or tonumber(v.ns) ~= 0 or type(v.wikitext) ~= 'string' then return end
        local url = B.valid_url(v.url, title)
        local revid = tonumber(v.revid)
        cands[k] = cands[k] or {}
        local list = cands[k]
        if #list < 8 then
            list[#list + 1] = { title = title, rev = revid and revid > 0 and math.floor(revid) or nil, url = url, s = B.sections(v.wikitext, url) }
        end
        progress.found = (progress.found or 0) + 1
    end, tick)
    progress.done = total

    -- choose one title per key: the exact spelling first, then the shortest, then by name (as the Python builder did)
    progress.phase, progress.note = 'writing', 'writing the pack'
    local titles, keys = {}, {}
    local klist = {}
    for k in pairs(wanted) do klist[#klist + 1] = k end
    table.sort(klist)
    for _, k in ipairs(klist) do
        local list = cands[k]
        if list then
            local ex = exact[k] or {}
            table.sort(list, function(a, b)
                local ea, eb = ex[B.canon(a.title)] and 0 or 1, ex[B.canon(b.title)] and 0 or 1
                if ea ~= eb then return ea < eb end
                if #a.title ~= #b.title then return #a.title < #b.title end
                return a.title < b.title
            end)
            local best = list[1]
            keys[k] = best.title
            titles[best.title] = titles[best.title] or best
        end
    end
    -- redirects that land on a carried title become extra keys; a wanted name that is a redirect points at its target
    local canon_to_title = {}
    for t in pairs(titles) do canon_to_title[B.canon(t)] = t end
    table.sort(redirects, function(a, b) if a[1] ~= b[1] then return a[1] < b[1] end return a[2] < b[2] end)
    for _, r in ipairs(redirects) do
        local t = canon_to_title[r[2]]
        local k = B.squash(r[1])
        if t and k ~= '' and not keys[k] then keys[k] = t end
    end
    for t in pairs(titles) do
        local k = B.squash(t)
        if not keys[k] then keys[k] = t end
    end

    local out = {
        '-- bgwiki_lookup.lua: GENERATED on this PC by Gambits Revamped (/gambit wiki build, gr_wiki_build.lua). Do not edit, do not commit.',
        '-- Excerpts: BG Wiki contributors, CC BY-SA (https://www.bg-wiki.com). Lossy, advisory only, not server authority.',
        'return {',
        '    format = ' .. B.FORMAT .. ',',
        '    release = ' .. lua_str(release) .. ',',
        '    source = ' .. lua_str(release ~= '' and (B.RELEASES .. release) or B.RELEASES) .. ',',
        '    license = ' .. lua_str('CC BY-SA; BG Wiki contributors') .. ',',
        '    attribution = ' .. lua_str('BG Wiki contributors (CC BY-SA), archive ffxi-dev/wiki-dumps ' .. release) .. ',',
        '    edition = ' .. lua_str(B.EDITION) .. ',',
        '    titles = {',
    }
    local tl = {}
    for t in pairs(titles) do tl[#tl + 1] = t end
    table.sort(tl)
    for _, t in ipairs(tl) do
        local e = titles[t]
        out[#out + 1] = string.format('        [%s] = { rev = %s, url = %s, s = {', lua_str(t), e.rev and tostring(e.rev) or 'nil', lua_str(e.url))
        for _, s in ipairs(e.s) do
            out[#out + 1] = string.format('            { h = %s, t = %s, u = %s },', lua_str(s[1]), lua_str(s[2]), lua_str(s[3]))
        end
        out[#out + 1] = '        } },'
    end
    out[#out + 1] = '    },'
    out[#out + 1] = '    keys = {'
    local kl = {}
    for k in pairs(keys) do kl[#kl + 1] = k end
    table.sort(kl)
    for _, k in ipairs(kl) do out[#out + 1] = string.format('        [%s] = %s,', lua_str(k), lua_str(keys[k])) end
    out[#out + 1] = '    },'
    out[#out + 1] = '}'
    local data = table.concat(out, '\n') .. '\n'

    local tmp = opts.out .. '.building'
    local f = io.open(tmp, 'wb')
    if not f then error('cannot write ' .. tmp, 0) end
    f:write(data)
    f:close()
    os.remove(opts.out)
    local okr, errr = os.rename(tmp, opts.out)
    if not okr then error('cannot replace ' .. opts.out .. ': ' .. tostring(errr), 0) end
    local missing = 0
    for k in pairs(wanted) do if not keys[k] and not alias_of[k] then missing = missing + 1 end end
    return { titles = #tl, keys = #kl, bytes = #data, missing = missing, release = release, scanned = scanned }
end

-- ---------------------------------------------------------------- the per-frame driver
B.job = nil -- { co, progress, result, err }

function B.start(opts)
    if B.job and B.job.co and coroutine.status(B.job.co) ~= 'dead' then return false, 'a build is already running' end
    opts.clock = opts.clock or os.clock
    local progress = { phase = 'start', note = 'starting', done = 0, total = 0 }
    local job = { progress = progress, started = opts.clock() }
    job.co = coroutine.create(function() return B.run(opts, progress) end)
    B.job = job
    return true
end

-- resume the build for one slice; returns 'running', 'done' or 'failed' (and calls on_end once at the end)
function B.step(on_end)
    local job = B.job
    if not job or not job.co then return nil end
    if coroutine.status(job.co) == 'dead' then return job.err and 'failed' or 'done' end
    local ok, res = coroutine.resume(job.co)
    if not ok then
        job.err = tostring(res)
        job.progress.phase, job.progress.note = 'failed', job.err
        if on_end then on_end(false, job.err) end
        return 'failed'
    end
    if coroutine.status(job.co) == 'dead' then
        job.result = res
        job.progress.phase = 'done'
        if on_end then on_end(true, res) end
        return 'done'
    end
    return 'running'
end

function B.stop()
    if B.job and B.job.co and coroutine.status(B.job.co) ~= 'dead' then
        B.job = { progress = { phase = 'failed', note = 'stopped' }, err = 'stopped' }
        return true
    end
    return false
end

-- one line for the panel
function B.status_line()
    local job = B.job
    if not job then return nil end
    local p = job.progress
    if p.phase == 'done' and job.result then
        local r = job.result
        return string.format('Wiki pack built: %d titles, %d keys, %d bytes (release %s).', r.titles, r.keys, r.bytes, r.release ~= '' and r.release or '?')
    end
    if p.phase == 'failed' then return 'Wiki pack build failed: ' .. tostring(p.note) end
    local pct = (p.total and p.total > 0) and math.floor(100 * (p.done or 0) / p.total) or 0
    return string.format('Building the wiki pack: %s, %d%% (%d articles read, %d kept).', tostring(p.note), pct, p.scanned or 0, p.found or 0)
end

function B.running()
    return B.job ~= nil and B.job.co ~= nil and coroutine.status(B.job.co) ~= 'dead'
end

B.exists = exists
return B
