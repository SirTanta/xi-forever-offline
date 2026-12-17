--[[
xk_translate.lua: the auto-translate token helper of xikit (shared, byte equal in both addons and usable server side).
An FFXI auto-translate phrase travels as six bytes inside a chat line:  0xFD  g 0x02 hi lo  0xFD  (g 0x02: phrase / place / job
ability / spell / weapon skill table, g 0x07: item table). The key tables are DATA the product passes in (new(data)), generated from
the game's own table; this file holds no table, so it carries no product words.

  T = require('xk_translate').new(data)    data = { spell = {name=key}, ability = {}, ws = {}, zone = {}, item = {}, phrase = {} }
  T.encode(key)  T.keyAt(s, at)  T.word(name [, kind])  T.apply(text [, opts])  T.strip(wire)  T.zoneName(slug)  T.has(name [, kind])
  opts.protect = { names never turned }   opts.items = { item names that may be turned }   opts.max = phrases per line (default 6)
  opts.whole = true: a one-word name inside a longer capitalised name stays plain      T.prose(text [, protect])  a typed line, same rules

Only whole words and whole phrases in their exact spelling are turned; no entry = plain text, never a wrong phrase. Nothing here touches
the game: it only builds strings.
]]

local M = { VERSION = 1 }

function M.new(data)
local AT = { VERSION = 1 }

local D = type(data) == 'table' and data or {}
for _, k in ipairs({ 'spell', 'ability', 'ws', 'zone', 'item', 'phrase' }) do D[k] = D[k] or {} end
D.COVERAGE = D.COVERAGE or {}
AT.DATA = D

AT.OPEN = '\253'      -- 0xFD
AT.MAX = 6            -- phrases in one line (a phrase is 6 bytes; the line stays far under the chat limit)

-- plain words that are also names in the table: they are not turned when they just appear in a sentence (AT.word still turns them on request).
-- A name a mate says on purpose (Provoke, Flash, Convert, Cure, Third Eye ...) is NOT in this list.
AT.STOP = {}
for w in ([[Stay Hide Slow Burn Claw Flee Fold Heel Sic Mug Bind Yawn Warp Tame Rush Jump Ward Rest Charm Break Sleep Drain Stun Foil Rasp
    Jigs Lux Welt Unda Fight Aim Light Dark Water Wind Ice Fire Stone Escape Leave Reward Charge Steal Gust Soul Spirit Blood Divine Cover
    Circle Dodge Focus Boost Rage Aero Bio Gravity Scavenge Sprout Decoy Bounty Barrage Swipe]]):gmatch('%S+') do
    AT.STOP[w] = true
end

-----------------------------------
-- bytes
-----------------------------------
local floor = math.floor

function AT.encode(key)
    key = tonumber(key)
    if key == nil or key < 0 or key > 4294967295 or key ~= floor(key) then return nil end
    return string.char(0xFD, floor(key / 16777216) % 256, floor(key / 65536) % 256, floor(key / 256) % 256, key % 256, 0xFD)
end

-- the key of the first six-byte phrase of `s` ('\253....\253' at position `at`), or nil
function AT.keyAt(s, at)
    at = at or 1
    if s:byte(at) ~= 0xFD or s:byte(at + 5) ~= 0xFD then return nil end
    local a, b, c, d = s:byte(at + 1, at + 4)
    if a == 0xFD or b == 0xFD or c == 0xFD or d == 0xFD then return nil end
    return ((a * 256 + b) * 256 + c) * 256 + d
end

-----------------------------------
-- lookup
-----------------------------------
AT.KINDS = { 'phrase', 'spell', 'ability', 'ws', 'zone', 'item' }

function AT.lookup(kind, name)
    local t = D[kind]
    return t ~= nil and t[name] or nil
end

-- every kind but item, name -> key, in priority order (a name that is a spell and an ability is the spell)
local ALL, FIRST, REV
local function build()
    if ALL ~= nil then return end
    ALL, FIRST, REV = {}, {}, {}
    for _, kind in ipairs({ 'phrase', 'spell', 'ability', 'ws', 'zone' }) do
        for name, key in pairs(D[kind] or {}) do
            if ALL[name] == nil then ALL[name] = { key = key, kind = kind } end
        end
    end
    for kind, t in pairs(D) do
        if type(t) == 'table' and kind ~= 'COVERAGE' then
            for name, key in pairs(t) do if type(key) == 'number' and REV[key] == nil then REV[key] = name end end
        end
    end
    for name in pairs(ALL) do
        if not AT.STOP[name] then
            local c = name:sub(1, 1)
            FIRST[c] = FIRST[c] or {}
            FIRST[c][#FIRST[c] + 1] = name
        end
    end
    for _, list in pairs(FIRST) do table.sort(list, function(a, b) if #a ~= #b then return #a > #b end return a < b end) end
end

-- the six bytes of a name, or the plain name when the table has no entry. kind is optional (any kind, item last).
function AT.word(name, kind)
    build()
    local key
    if kind ~= nil then key = AT.lookup(kind, name)
    else
        local hit = ALL[name]
        key = hit ~= nil and hit.key or AT.lookup('item', name)
    end
    return (key ~= nil and AT.encode(key)) or name
end

function AT.has(name, kind)
    build()
    if kind ~= nil then return AT.lookup(kind, name) ~= nil end
    return ALL[name] ~= nil or AT.lookup('item', name) ~= nil
end

-----------------------------------
-- apply: a plain line -> the line with auto-translate bytes
-----------------------------------
local function wordChar(c) return c ~= nil and c ~= '' and c:find("^[%w'%-]") ~= nil end

-- does a whole word end at position j-1, i.e. may the next character (at j) follow a name? A possessive 's is fine ("Third Eye's up").
local function endsWord(text, j)
    local c = text:sub(j, j)
    if not wordChar(c) then return true end
    return c == "'" and text:sub(j + 1, j + 1) == 's' and not wordChar(text:sub(j + 2, j + 2))
end

-- a one-word name inside a longer capitalised name ("Beetle Shell", "Slice of Carp") is part of that name, not the spell or skill
local function insideName(text, a, b)
    return text:sub(1, a - 1):find("%u[%w'%-]* $") ~= nil or text:find('^ %u', b + 1) ~= nil or text:find('^ of %u', b + 1) ~= nil
end

local function protectedAt(ranges, a, b)
    for _, r in ipairs(ranges) do if a <= r[2] and b >= r[1] then return true end end
    return false
end

function AT.apply(text, opts)
    if type(text) ~= 'string' or text == '' then return text, 0 end
    build()
    opts = opts or {}
    local max = opts.max or AT.MAX
    local ranges = {}
    for _, p in ipairs(opts.protect or {}) do
        p = tostring(p or '')
        if #p >= 2 then
            local from = 1
            while true do
                local a, b = text:find(p, from, true)
                if a == nil then break end
                ranges[#ranges + 1] = { a, b }
                from = b + 1
            end
        end
    end
    -- the items of this line (and their plural 's'), longest first
    local items = {}
    for _, n in ipairs(opts.items or {}) do if type(n) == 'string' and n ~= '' and D.item[n] ~= nil then items[#items + 1] = n end end
    table.sort(items, function(a, b) return #a > #b end)

    local out, n, i, len = {}, 0, 1, #text
    while i <= len do
        local c = text:sub(i, i)
        local took = false
        if n < max and not wordChar(text:sub(i - 1, i - 1)) then
            -- an item of this line
            for _, name in ipairs(items) do
                if text:sub(i, i + #name - 1) == name then
                    local j = i + #name
                    local suffix = ''
                    local nx = text:sub(j, j)
                    if nx == 's' and not wordChar(text:sub(j + 1, j + 1)) then suffix, j = 's', j + 1 end
                    if endsWord(text, j) and not protectedAt(ranges, i, j - 1) then
                        out[#out + 1] = AT.encode(D.item[name]) .. suffix
                        n, i, took = n + 1, j, true
                        break
                    end
                end
            end
            if not took then
                local list = FIRST[c]
                if list ~= nil then
                    for _, name in ipairs(list) do
                        if #name <= len - i + 1 and text:sub(i, i + #name - 1) == name then
                            local j = i + #name
                            local last = name:sub(-1)
                            local endsPunct = last == '.' or last == '!' or last == '?'
                            if (endsPunct or endsWord(text, j)) and not protectedAt(ranges, i, j - 1)
                                and not (opts.whole and not endsPunct and not name:find(' ') and insideName(text, i, j - 1)) then
                                -- a phrase that ends in punctuation must end the sentence (a space or the end follows), not sit inside a word
                                local nx = text:sub(j, j)
                                if not endsPunct or nx == '' or nx == ' ' then
                                    out[#out + 1] = AT.encode(ALL[name].key)
                                    n, i, took = n + 1, j, true
                                    break
                                end
                            end
                        end
                    end
                end
            end
        end
        if not took then
            out[#out + 1] = c
            i = i + 1
        end
    end
    if n == 0 then return text, 0 end
    return table.concat(out), n
end

-- a line somebody else typed (prose): the item names it writes (two to four words only: a one-word item is ordinary speech), then apply
-- with whole = true (a one-word name inside a longer capitalised name stays plain). A line that would grow past MAX_WIRE stays plain.
AT.MAX_WIRE = 120

function AT.itemsIn(text)
    local words, found = {}, {}
    for a, b in text:gmatch("()[%w'%-]+()") do words[#words + 1] = { a, b - 1 } end
    for i = 1, #words do
        for last = i + 1, math.min(#words, i + 3) do
            local name = text:sub(words[i][1], words[last][2])
            if D.item[name] == nil and name:sub(-1) == 's' then name = name:sub(1, -2) end
            if D.item[name] ~= nil then found[#found + 1] = name end
        end
    end
    return found
end

function AT.prose(text, protect)
    local ok, wire = pcall(function() return (AT.apply(text, { items = AT.itemsIn(text), protect = protect, whole = true })) end)
    if ok and type(wire) == 'string' and #wire <= AT.MAX_WIRE then return wire end
    return text
end

-- the phrases of a wire line back as plain text (unknown key = '?')
function AT.strip(wire)
    if type(wire) ~= 'string' then return wire end
    build()
    local out, i, len = {}, 1, #wire
    while i <= len do
        local key = wire:byte(i) == 0xFD and AT.keyAt(wire, i) or nil
        if key ~= nil then
            out[#out + 1] = REV[key] or '?'
            i = i + 6
        else
            out[#out + 1] = wire:sub(i, i)
            i = i + 1
        end
    end
    return table.concat(out)
end

-- how many phrases a wire line carries
function AT.count(wire)
    local n, i = 0, 1
    while type(wire) == 'string' and i <= #wire do
        if wire:byte(i) == 0xFD and AT.keyAt(wire, i) ~= nil then n, i = n + 1, i + 6 else i = i + 1 end
    end
    return n
end

-- 'Southern_San_dOria' -> the table's own spelling of the zone, or the slug with spaces
function AT.zoneName(slug)
    slug = tostring(slug or '')
    if slug == '' then return nil end
    local want = slug:lower():gsub('[^%w]', '')
    AT.ZONE_IDX = AT.ZONE_IDX or (function()
        local t = {}
        for name in pairs(D.zone or {}) do
            local k = name:lower():gsub('[^%w]', '')
            if t[k] == nil or #name < #t[k] then t[k] = name end
        end
        return t
    end)()
    return AT.ZONE_IDX[want] or (slug:gsub('_', ' '))
end

-- coverage as the generator counted it: { kind = { server, at } }
function AT.coverage() return D.COVERAGE end

return AT
end

return M
