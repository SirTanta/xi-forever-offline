--[[
gio_static.lua: the STATIC parse (no code is run). A tolerant reader for the "sets" parts of a Lua gear file: statements of the shape
    sets.idle = { head = "X", ... }        sets.idle.DT = set_combine(sets.idle, { body = "Y" })        local sets = { Idle = { Head = 'X' } }
It is the fallback when the recording run fails (a file that does not run, a pasted fragment) and for text that is only a table.
Anything it does not understand is skipped, never guessed. gear.X references resolve when the file assigned gear.X earlier.
parse(text, opts) -> { sets = <nested table>, warnings = { ... }, commands = { { text = 'input /lockstyleset 12' }, ... } }   (the sets table has the shape the recording run would build)
]]

local St = {}
local mods
function St.init(m) mods = m end

local function tokenize(text)
    local toks, i, n = {}, 1, #text
    while i <= n do
        local c = text:sub(i, i)
        if c:match('%s') then
            i = i + 1
        elseif text:sub(i, i + 1) == '--' then
            local m = text:match('^%-%-%[(=*)%[', i)
            if m then
                local close = ']' .. m .. ']'
                local e = text:find(close, i, true)
                i = e and (e + #close) or (n + 1)
            else
                local e = text:find('\n', i, true)
                i = e and (e + 1) or (n + 1)
            end
        elseif c == '"' or c == "'" then
            local j, buf = i + 1, {}
            while j <= n do
                local d = text:sub(j, j)
                if d == '\\' then
                    local e = text:sub(j + 1, j + 1)
                    buf[#buf + 1] = (e == 'n' and '\n') or (e == 't' and '\t') or e
                    j = j + 2
                elseif d == c then break
                elseif d == '\n' then break
                else buf[#buf + 1] = d j = j + 1 end
            end
            toks[#toks + 1] = { t = 'str', v = table.concat(buf) }
            i = j + 1
        elseif c == '[' and text:match('^%[=*%[', i) then
            local m = text:match('^%[(=*)%[', i)
            local close = ']' .. m .. ']'
            local e = text:find(close, i + #m + 2, true)
            toks[#toks + 1] = { t = 'str', v = text:sub(i + #m + 2, (e or n + 1) - 1) }
            i = e and (e + #close) or (n + 1)
        elseif c:match('[%a_]') then
            local w = text:match('^[%w_]+', i)
            toks[#toks + 1] = { t = 'id', v = w }
            i = i + #w
        elseif c:match('%d') then
            local w = text:match('^[%w%.]+', i)
            toks[#toks + 1] = { t = 'num', v = tonumber(w) or 0 }
            i = i + #w
        elseif text:sub(i, i + 1) == '..' then
            toks[#toks + 1] = { t = 'sym', v = '..' }
            i = i + 2
        elseif text:sub(i, i + 1) == '==' then
            toks[#toks + 1] = { t = 'sym', v = '==' }
            i = i + 2
        else
            toks[#toks + 1] = { t = 'sym', v = c }
            i = i + 1
        end
    end
    return toks
end

function St.parse(text, opts)
    opts = opts or {}
    local Sb = mods.sandbox
    local S = mods.sets
    local toks = tokenize(tostring(text or ''))
    local pos = 1
    local store = { sets = {}, gear = {} }
    local warnings = {}
    local fail = {}
    local function peek(k) return toks[pos + (k or 0)] end
    local function is(tok, v) return tok and tok.t == 'sym' and tok.v == v end
    local function dynamic(path) return Sb.new_proxy(path or '?') end

    local parse_expr

    local function lookup(root, path)
        local t = store[root]
        if t == nil then return nil end
        for _, k in ipairs(path) do
            if type(t) ~= 'table' then return nil end
            t = t[k]
        end
        return t
    end

    local function parse_table()
        -- '{' already consumed
        local out, idx = {}, 1
        while pos <= #toks do
            local tk = peek()
            if is(tk, '}') then pos = pos + 1 return out end
            if is(tk, ',') or is(tk, ';') then pos = pos + 1
            else
                if tk.t == 'id' and is(peek(1), '=') and not is(peek(2), '=') then
                    local key = tk.v
                    pos = pos + 2
                    out[key] = parse_expr()
                elseif is(tk, '[') then
                    pos = pos + 1
                    local k = parse_expr()
                    if not is(peek(), ']') then error(fail) end
                    pos = pos + 1
                    if not is(peek(), '=') then error(fail) end
                    pos = pos + 1
                    out[type(k) == 'table' and '?' or k] = parse_expr()
                else
                    out[idx] = parse_expr()
                    idx = idx + 1
                end
            end
        end
        error(fail)
    end

    local function parse_primary()
        local tk = peek()
        if not tk then error(fail) end
        if tk.t == 'str' then pos = pos + 1 return tk.v end
        if tk.t == 'num' then pos = pos + 1 return tk.v end
        if is(tk, '{') then pos = pos + 1 return parse_table() end
        if is(tk, '(') then
            pos = pos + 1
            local v = parse_expr()
            if is(peek(), ')') then pos = pos + 1 end
            return v
        end
        if is(tk, '-') then pos = pos + 1 return -(tonumber(parse_primary()) or 0) end
        if tk.t == 'id' then
            if tk.v == 'true' then pos = pos + 1 return true end
            if tk.v == 'false' then pos = pos + 1 return false end
            if tk.v == 'nil' then pos = pos + 1 return nil end
            if tk.v == 'function' then error(fail) end
            -- a path: a.b['c'].d, optionally called
            local root = tk.v
            local path = {}
            pos = pos + 1
            while true do
                local n = peek()
                if is(n, '.') and peek(1) and peek(1).t == 'id' then path[#path + 1] = peek(1).v pos = pos + 2
                elseif is(n, '[') and peek(1) and peek(1).t == 'str' and is(peek(2), ']') then path[#path + 1] = peek(1).v pos = pos + 3
                else break end
            end
            if is(peek(), '(') or (peek() and peek().t == 'str' and #path == 0) or is(peek(), '{') then
                local args = {}
                if is(peek(), '(') then
                    pos = pos + 1
                    while pos <= #toks and not is(peek(), ')') do
                        if is(peek(), ',') then pos = pos + 1 else args[#args + 1] = parse_expr() end
                    end
                    pos = pos + 1
                else
                    args[1] = parse_primary()
                end
                local fname = root .. (#path > 0 and ('.' .. table.concat(path, '.')) or '')
                if fname == 'set_combine' or fname == 'gFunc.Combine' or fname == 'combine' then
                    local merged = {}
                    for _, a in ipairs(args) do
                        if type(a) == 'table' and not Sb.is_proxy(a) then
                            for k, v in pairs(a) do
                                local slot = S.slot_name(k)
                                if slot then merged[slot] = v end
                            end
                        end
                    end
                    return merged
                end
                if root == 'S' or root == 'T' or root == 'L' then return args[1] or {} end
                return dynamic(fname)
            end
            if root == 'empty' and #path == 0 then return 'empty' end
            local v = lookup(root, path)
            if v ~= nil then return v end
            return dynamic(root .. (#path > 0 and ('.' .. table.concat(path, '.')) or ''))
        end
        error(fail)
    end

    parse_expr = function()
        local left = parse_primary()
        while is(peek(), '..') do
            pos = pos + 1
            local right = parse_primary()
            if type(left) == 'string' and type(right) == 'string' then left = left .. right else left = dynamic('concat') end
        end
        return left
    end

    local function assign(root, path, value)
        local t = store[root]
        if t == nil then t = {} store[root] = t end
        for i = 1, #path - 1 do
            local k = path[i]
            if type(t[k]) ~= 'table' then t[k] = {} end
            t = t[k]
        end
        if #path == 0 then store[root] = value else t[path[#path]] = value end
    end

    local ROOTS = { sets = true, gear = true }
    while pos <= #toks do
        local tk = peek()
        local prev = toks[pos - 1]
        local start = pos
        local isroot = tk.t == 'id' and (ROOTS[tk.v] or (opts.roots and opts.roots[tk.v])) and not (prev and (is(prev, '.') or is(prev, ':')))
        if isroot then
            local root = tk.v
            local path = {}
            local p = pos + 1
            local ok = true
            while true do
                local n = toks[p]
                if is(n, '.') and toks[p + 1] and toks[p + 1].t == 'id' then path[#path + 1] = toks[p + 1].v p = p + 2
                elseif is(n, '[') and toks[p + 1] and toks[p + 1].t == 'str' and is(toks[p + 2], ']') then path[#path + 1] = toks[p + 1].v p = p + 3
                else break end
            end
            if is(toks[p], '=') and not is(toks[p + 1], '=') then
                pos = p + 1
                local okp, v = pcall(parse_expr)
                if okp then
                    if type(v) == 'table' or type(v) == 'string' then assign(root, path, v) end
                else
                    ok = false
                    warnings[#warnings + 1] = 'skipped a statement for ' .. root .. (#path > 0 and ('.' .. table.concat(path, '.')) or '')
                    pos = start + 1
                end
            else
                pos = start + 1
            end
            if not ok then pos = math.max(pos, start + 1) end
        else
            pos = pos + 1
        end
    end
    -- send_command('...') calls (also windower.send_command and the bare string form): reported, never run
    local commands = {}
    for i, tk in ipairs(toks) do
        local prev = toks[i - 1]
        local decl = prev and prev.t == 'id' and prev.v == 'function'
        if tk.t == 'id' and tk.v == 'send_command' and not is(prev, ':') and not decl then
            local a, b = toks[i + 1], toks[i + 2]
            -- only a call counts: an alias (`local s = send_command`), a test (`if send_command then`) or a declaration does not
            if a and (a.t == 'str' or is(a, '(')) then
                local arg = (a.t == 'str' and a) or (b and b.t == 'str' and b) or nil
                commands[#commands + 1] = { text = arg and arg.v or nil }
            end
        end
    end
    return { sets = store.sets, gear = store.gear, store = store, warnings = warnings, commands = commands }
end

return St
