--[[
gio_xml.lua: a small tolerant XML reader for the old Ashitacast and Spellcast files (gear_io/). Not a validating parser.
parse(text) -> root element, or nil + why.  An element is { name = 'lowercase', attrs = { lowername = value }, children = { elements }, text = 'inner text' }.
Comments, the XML declaration, DOCTYPE and CDATA are handled; entities (&amp; &apos; &quot; &lt; &gt; &#NN;) are decoded.
]]

local X = {}

local ENT = { amp = '&', apos = "'", quot = '"', lt = '<', gt = '>' }
local function decode(s)
    return (s:gsub('&(#?x?%w+);', function(e)
        if ENT[e] then return ENT[e] end
        local n = e:match('^#(%d+)$') or nil
        if n then n = tonumber(n) return n < 128 and string.char(n) or '?' end
        local h = e:match('^#x(%x+)$')
        if h then n = tonumber(h, 16) return n < 128 and string.char(n) or '?' end
        return '&' .. e .. ';'
    end))
end
X.decode = decode

local function parse_attrs(s)
    local a = {}
    for k, q, v in s:gmatch('([%w_:%-%.]+)%s*=%s*(["\'])(.-)%2') do a[k:lower()] = decode(v) end
    return a
end

function X.parse(text)
    if type(text) ~= 'string' then return nil, 'no text' end
    text = text:gsub('^\239\187\191', '')
    local pos, n = 1, #text
    local root = { name = '#root', attrs = {}, children = {}, text = '' }
    local stack = { root }
    local depth = 0
    while pos <= n do
        local lt = text:find('<', pos, true)
        local cur = stack[#stack]
        if not lt then
            cur.text = cur.text .. decode(text:sub(pos))
            break
        end
        if lt > pos then cur.text = cur.text .. decode(text:sub(pos, lt - 1)) end
        if text:sub(lt, lt + 3) == '<!--' then
            local e = text:find('-->', lt + 4, true)
            if not e then return nil, 'comment is not closed' end
            pos = e + 3
        elseif text:sub(lt, lt + 8) == '<![CDATA[' then
            local e = text:find(']]>', lt + 9, true)
            if not e then return nil, 'CDATA is not closed' end
            cur.text = cur.text .. text:sub(lt + 9, e - 1)
            pos = e + 3
        elseif text:sub(lt, lt + 1) == '<?' or text:sub(lt, lt + 1) == '<!' then
            local e = text:find('>', lt, true)
            if not e then return nil, 'bad declaration' end
            pos = e + 1
        elseif text:sub(lt, lt + 1) == '</' then
            local e = text:find('>', lt, true)
            if not e then return nil, 'bad closing tag' end
            local nm = text:sub(lt + 2, e - 1):match('^%s*([^%s>]+)')
            nm = nm and nm:lower()
            -- close up to the matching open tag (a stray close is ignored)
            for i = #stack, 2, -1 do
                if stack[i].name == nm then
                    for _ = #stack, i, -1 do stack[#stack] = nil depth = depth - 1 end
                    break
                end
            end
            pos = e + 1
        else
            -- an opening tag: find the closing '>' that is not inside quotes
            local i, q = lt + 1, nil
            while i <= n do
                local c = text:sub(i, i)
                if q then
                    if c == q then q = nil end
                elseif c == '"' or c == "'" then q = c
                elseif c == '>' then break end
                i = i + 1
            end
            if i > n then return nil, 'tag is not closed' end
            local inner = text:sub(lt + 1, i - 1)
            local self_close = inner:sub(-1) == '/'
            if self_close then inner = inner:sub(1, -2) end
            local nm, rest = inner:match('^%s*([^%s/]+)(.*)$')
            if not nm then return nil, 'empty tag' end
            local el = { name = nm:lower(), attrs = parse_attrs(rest or ''), children = {}, text = '' }
            cur.children[#cur.children + 1] = el
            if not self_close then
                depth = depth + 1
                if depth > 60 then return nil, 'nested too deeply' end
                stack[#stack + 1] = el
            end
            pos = i + 1
        end
    end
    local first = root.children[1]
    if not first then return nil, 'no element' end
    return first
end

-- every direct child with this (lowercase) name
function X.kids(el, name)
    local out = {}
    for _, c in ipairs(el and el.children or {}) do if name == nil or c.name == name then out[#out + 1] = c end end
    return out
end

function X.kid(el, name)
    for _, c in ipairs(el and el.children or {}) do if c.name == name then return c end end
    return nil
end

function X.text(el) return (tostring(el and el.text or ''):gsub('^%s+', ''):gsub('%s+$', '')) end

return X
