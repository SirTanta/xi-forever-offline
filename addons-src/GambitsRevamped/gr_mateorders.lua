--[[
gr_mateorders.lua: the GEAR ORDERS of your mates (/gambit order <mate|party> gear ...), kept as lines of the mates' set file gear/gear_sets.txt.
PURE: text in, text out; no file access, no game calls (gr_mategear.lua reads and writes the file, the server reads it with the sets).

  ord|<scope>|<mate or *>|<job or *>|<key>|<value>          scope: mate (one mate, by name) or party (every mate of yours)

A key is a MOMENT her sets are found by (Engaged, Precast, Midcast, WS, Cure, Ballad, ...): the order names the set worn in its place
(`engaged Engaged.PDT`). Any other key is a MODE (Offense, Defense, Casting, ...): its value V puts her "<moment>.V" set on top
(`defense PDT` -> Engaged.PDT, WS.PDT, Midcast.PDT ... whichever she has). Precedence: her own order > the party's > her saved sets by name.
The server decides (core/server/gown_swap.lua); this file only keeps the lines. Alliance orders are not built (alliances are not).
]]

local O = { VERSION = 1 }

O.SCOPES = { 'mate', 'party' }
O.MAX_WORD = 24

-- a key or a value: letters, digits and dots, 1 to 24 of them (a set name such as Engaged.PDT)
function O.valid(w)
    return type(w) == 'string' and #w >= 1 and #w <= O.MAX_WORD and w:match('^[%w%.]+$') ~= nil
end

local function split(line)
    local out = {}
    for f in (line .. '|'):gmatch('([^|]*)|') do out[#out + 1] = f end
    return out
end

-- every order line: { scope, mate, job, key, value }
function O.parse(text)
    local out = {}
    for line in tostring(text or ''):gmatch('[^\r\n]+') do
        local f = split(line)
        if f[1] == 'ord' and (f[2] == 'mate' or f[2] == 'party' or f[2] == 'alliance') and f[5] and f[5] ~= '' and f[6] and f[6] ~= '' then
            out[#out + 1] = { scope = f[2], mate = f[3], job = f[4], key = f[5], value = f[6] }
        end
    end
    return out
end

local function same(a, b) return tostring(a or ''):lower() == tostring(b or ''):lower() end

-- the file again: the other lines as they were, then the order lines, one changed by `fn(order) -> keep`
local function rebuild(text, orders)
    local lines = {}
    for line in tostring(text or ''):gmatch('[^\r\n]+') do
        if line:sub(1, 4) ~= 'ord|' then lines[#lines + 1] = line end
    end
    for _, o in ipairs(orders) do
        lines[#lines + 1] = table.concat({ 'ord', o.scope, o.mate, o.job or '*', o.key, o.value }, '|')
    end
    return table.concat(lines, '\n') .. (#lines > 0 and '\n' or '')
end

-- one order: put (value) or take away (value nil). mate = her name, or '*' for the party. Returns the new text.
function O.put(text, scope, mate, key, value)
    local list, done = {}, false
    for _, o in ipairs(O.parse(text)) do
        if o.scope == scope and same(o.mate, mate) and same(o.key, key) then
            if value ~= nil and not done then
                list[#list + 1] = { scope = scope, mate = mate, job = '*', key = key, value = value }
                done = true
            end
        else
            list[#list + 1] = o
        end
    end
    if value ~= nil and not done then list[#list + 1] = { scope = scope, mate = mate, job = '*', key = key, value = value } end
    return rebuild(text, list)
end

-- every order of one scope (and mate): gone. Returns the new text and how many went.
function O.clear(text, scope, mate)
    local list, n = {}, 0
    for _, o in ipairs(O.parse(text)) do
        if o.scope == scope and (scope ~= 'mate' or same(o.mate, mate)) then n = n + 1 else list[#list + 1] = o end
    end
    return rebuild(text, list), n
end

-- the orders that reach one mate, by scope: { mate = { { key, value } ... }, party = { ... } } (sorted by key)
function O.of(text, mate)
    local out = { mate = {}, party = {}, alliance = {} }
    for _, o in ipairs(O.parse(text)) do
        if (o.scope == 'mate' and same(o.mate, mate)) or (o.scope ~= 'mate' and o.mate == '*') then
            table.insert(out[o.scope], { key = o.key, value = o.value })
        end
    end
    for _, l in pairs(out) do table.sort(l, function(a, b) return a.key:lower() < b.key:lower() end) end
    return out
end

-- the Gear tab strip: rows "<mate name>'s orders" and "Party orders", each piece { text, wins }, each row with a hover tip. A party key the mate's own order
-- also names does not win (the mate's does). Wording only: the orders, their keys and their precedence are unchanged.
function O.strip(text, mate)
    local by = O.of(text, mate)
    local hers = {}
    for _, o in ipairs(by.mate) do hers[o.key:lower()] = true end
    local who = (type(mate) == 'string' and mate ~= '') and mate or 'This mate'
    local rows = {
        { label = who .. "'s orders", scope = 'mate', items = {},
          tip = 'Gear orders for ' .. who .. ' only. An order names a moment or a mode (like engaged or defense) and a set; her gear changes when that moment or mode is active. A set she does not have is skipped. If the party has an order for the same key, her own order wins.' },
        { label = 'Party orders', scope = 'party', items = {},
          tip = 'Gear orders for the whole party: every mate of yours that has no order of her own for the same key. The same moments, modes and skipping apply. A set a mate does not have is skipped.' },
    }
    for _, o in ipairs(by.mate) do table.insert(rows[1].items, { text = o.key .. ' ' .. o.value, wins = true }) end
    for _, o in ipairs(by.party) do table.insert(rows[2].items, { text = o.key .. ' ' .. o.value, wins = not hers[o.key:lower()] }) end
    return rows
end

return O
