-- Local, inert snapshots of named Mate lists. Engine identity is authoritative.
local S = {}
local TIERS = { Beginner=true, Intermediate=true, Advanced=true }
local MAX = 262144

local function int(n, zero)
    n = tonumber(n)
    if n and n == math.floor(n) and n >= (zero and 0 or 1) and n <= 2147483647 then return n end
end

function S.identity(st, job)
    if type(st) ~= 'table' or not st.known or st.unknown or st.stale or st.job ~= job
       or type(job) ~= 'string' or not job:match('^%u%u%u$') then return end
    local mid, id, rev, live = int(st.mid), int(st.id), int(st.nseq, true), int(st.nlist, true)
    if mid and id and rev and live then return string.format('%d_%d_%s',mid,id,job) end
end

function S.model(rv, text, job)
    if type(text) ~= 'string' or #text > MAX or text:find('%z') then return end
    local parsed = rv.parse_text(text)
    local m = parsed.meta
    if m.job ~= job or m.format ~= '1' or m.kind ~= 'preset' or not TIERS[m.tier]
       or type(m.name) ~= 'string' or not m.name:match('%S') or #m.name > 60 or m.name:find('[%c#]') then return end
    local headings, seen = 0, {}
    for line in (text .. '\n'):gmatch('([^\n]*)\n') do
        if line:match('^%s*##') then headings = headings + 1 end
    end
    if headings ~= #parsed.rows or headings > 100 then return end
    for _, row in ipairs(parsed.rows) do
        if seen[row.id] or not row.target or not row.action then return end
        seen[row.id] = true
    end
    return parsed
end

function S.read(path)
    local f = io.open(path,'rb')
    if not f then return end
    local t = f:read(MAX + 1)
    f:close()
    if t and #t <= MAX then return t end
end

-- Immutable generations. Interrupted operations leave the prior version readable.
-- Never reuse an ID, including after tombstoning. Exports carry data, never identity.
function S.write(path, text)
    local exists = io.open(path,'rb')
    if exists then exists:close(); return false end
    local tmp = path .. '.tmp'
    local f = io.open(tmp,'wb')
    if not f then return false end
    local written = f:write(text)
    local closed = f:close()
    if written and closed and os.rename(tmp,path) then return true end
    os.remove(tmp)
    return false
end

function S.open(rv, path, key, job)
    local ok, files = pcall(function() return ashita.fs.get_directory(path,key .. '.*') end)
    if not ok or type(files) ~= 'table' then return end
    local high, items = 0, {}
    for _, file in pairs(files) do
        if type(file) == 'string' then
            local id, gen, ext = file:match('^' .. key .. '_(%d+)_(%d+)%.([a-z]+)$')
            id, gen = int(id), int(gen)
            if id and gen and (ext=='gambit' or ext=='deleted') then
                high = math.max(high,id)
                if not items[id] or items[id].gen < gen then
                    local raw = ext=='gambit' and S.read(path .. file) or nil
                    local m = raw and S.model(rv,raw,job)
                    items[id] = {id=id, gen=gen, text=m and raw or nil, model=m}
                end
            end
        end
    end
    local function put(id,gen,ext,text)
        return S.write(path .. string.format('%s_%d_%d.%s',key,id,gen,ext),text)
    end
    local P = {items=items}
    function P.save(id,text)
        local m = S.model(rv,text,job)
        local old = id and items[id]
        if not m or (id and not (old and old.model)) then return end
        id = id or (high + 1)
        local gen = old and old.gen+1 or 1
        if not int(id) or not int(gen) or not put(id,gen,'gambit',text) then return end
        high=math.max(high,id)
        items[id]={id=id,gen=gen,text=text,model=m}
        return id
    end
    function P.delete(id, expected)
        local old=items[id]
        if not old or old.gen~=expected or not old.model or not int(old.gen+1) then return false end
        if not put(id,old.gen+1,'deleted','deleted\n') then return false end
        items[id]={id=id,gen=old.gen+1}
        return true
    end
    return P
end
return S
