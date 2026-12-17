--[[
gr_gear_json.lua: a small JSON encoder / decoder for the gear set files (gr_gear_sets.lua). Pure Lua, no game calls.
Keys are written sorted so a saved file diffs cleanly. A table with the keys 1..n is an array, anything else an object.
decode returns the value, or nil and a short reason (a bad file never raises).
]]

local J = {}

local ESC = { ['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b', ['\f'] = '\\f', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t' }

local function quote(s)
    return '"' .. s:gsub('[%c"\\]', function(c) return ESC[c] or string.format('\\u%04x', c:byte()) end) .. '"'
end

local function is_array(t)
    local n = 0
    for k in pairs(t) do
        if type(k) ~= 'number' or k < 1 or k % 1 ~= 0 then return false end
        n = n + 1
    end
    for i = 1, n do if t[i] == nil then return false end end
    return n > 0
end

local function enc(v, indent, depth)
    local t = type(v)
    if t == 'nil' then return 'null' end
    if t == 'boolean' then return tostring(v) end
    if t == 'number' then
        if v ~= v or v == math.huge or v == -math.huge then return 'null' end
        if v % 1 == 0 and math.abs(v) < 1e15 then return string.format('%d', v) end
        return string.format('%.14g', v)
    end
    if t == 'string' then return quote(v) end
    if t ~= 'table' then return 'null' end
    if depth > 40 then error('json: too deep') end
    local pad, pad2 = indent .. '  ', indent
    local parts = {}
    if is_array(v) then
        for i = 1, #v do parts[#parts + 1] = pad .. enc(v[i], pad, depth + 1) end
        return '[\n' .. table.concat(parts, ',\n') .. '\n' .. pad2 .. ']'
    end
    local keys = {}
    for k in pairs(v) do
        if type(k) == 'string' or type(k) == 'number' then keys[#keys + 1] = k end
    end
    if #keys == 0 then return '{}' end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    for _, k in ipairs(keys) do parts[#parts + 1] = pad .. quote(tostring(k)) .. ': ' .. enc(v[k], pad, depth + 1) end
    return '{\n' .. table.concat(parts, ',\n') .. '\n' .. pad2 .. '}'
end

function J.encode(v)
    local ok, out = pcall(enc, v, '', 0)
    if not ok then return nil, tostring(out) end
    return out .. '\n'
end

-- ---------------------------------------------------------------- decode
local function utf8_char(cp)
    if cp < 0x80 then return string.char(cp) end
    if cp < 0x800 then return string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64) end
    return string.char(0xE0 + math.floor(cp / 4096), 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
end

local function dec(s, i, depth)
    if depth > 40 then error('too deep') end
    i = s:find('%S', i) or #s + 1
    local c = s:sub(i, i)
    if c == '{' then
        local out = {}
        i = s:find('%S', i + 1) or #s + 1
        if s:sub(i, i) == '}' then return out, i + 1 end
        while true do
            i = s:find('%S', i) or #s + 1
            if s:sub(i, i) ~= '"' then error('object key expected at ' .. i) end
            local k
            k, i = dec(s, i, depth + 1)
            i = s:find('%S', i) or #s + 1
            if s:sub(i, i) ~= ':' then error('":" expected at ' .. i) end
            local v
            v, i = dec(s, i + 1, depth + 1)
            out[k] = v
            i = s:find('%S', i) or #s + 1
            local d = s:sub(i, i)
            if d == '}' then return out, i + 1 end
            if d ~= ',' then error('"," or "}" expected at ' .. i) end
            i = i + 1
        end
    elseif c == '[' then
        local out = {}
        i = s:find('%S', i + 1) or #s + 1
        if s:sub(i, i) == ']' then return out, i + 1 end
        while true do
            local v
            v, i = dec(s, i, depth + 1)
            out[#out + 1] = v
            i = s:find('%S', i) or #s + 1
            local d = s:sub(i, i)
            if d == ']' then return out, i + 1 end
            if d ~= ',' then error('"," or "]" expected at ' .. i) end
            i = i + 1
        end
    elseif c == '"' then
        local buf, j = {}, i + 1
        while true do
            local k = s:find('["\\]', j)
            if not k then error('unterminated string') end
            buf[#buf + 1] = s:sub(j, k - 1)
            if s:sub(k, k) == '"' then return table.concat(buf), k + 1 end
            local e = s:sub(k + 1, k + 1)
            if e == 'u' then
                local hex = s:sub(k + 2, k + 5)
                if not hex:match('^%x%x%x%x$') then error('bad \\u escape') end
                buf[#buf + 1] = utf8_char(tonumber(hex, 16))
                j = k + 6
            else
                local map = { b = '\b', f = '\f', n = '\n', r = '\r', t = '\t', ['"'] = '"', ['\\'] = '\\', ['/'] = '/' }
                if not map[e] then error('bad escape') end
                buf[#buf + 1] = map[e]
                j = k + 2
            end
        end
    elseif s:sub(i, i + 3) == 'true' then return true, i + 4
    elseif s:sub(i, i + 4) == 'false' then return false, i + 5
    elseif s:sub(i, i + 3) == 'null' then return nil, i + 4
    end
    local num = s:match('^-?%d+%.?%d*[eE]?[+-]?%d*', i)
    if num and num ~= '' and num ~= '-' then return tonumber(num), i + #num end
    error('unexpected character at ' .. i)
end

function J.decode(text)
    if type(text) ~= 'string' then return nil, 'no text' end
    if text:sub(1, 3) == '\239\187\191' then text = text:sub(4) end
    local ok, v, i = pcall(dec, text, 1, 0)
    if not ok then return nil, (tostring(v):gsub('^.-:%d+: ', '')) end
    if (text:find('%S', i) or #text + 1) <= #text then return nil, 'extra text after the value' end
    return v
end

return J
