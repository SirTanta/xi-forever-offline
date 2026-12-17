--[[
gr_gear_trace.lua: the swap trace of Gear Gambits. Always on while Gear Gambits is ON, nothing at all while it is OFF.

One line per event in <config>/gear/trace.log: every trigger (status, action, manual Wear, Live pick), the status, the set asked for, what is
worn per slot, the planned changes, the exact bytes of every equip packet and whether the injection call worked, what the server answered (0x050)
and what is worn one second later; when nothing is sent, why. The file is capped (MAX bytes): when it grows past that it becomes trace.old.log
and a new one starts, so the two together never pass 2 x MAX.

Nothing here reads game memory or sends anything itself: the equip engine and the action pipeline hand it text and callbacks.
]]

local T = { VERSION = 1, MAX = 512 * 1024 }

local deps = {}
local ST = { later = {}, size = nil, path = nil, failed = false }
T._ST = ST

function T.init(d)
    if deps and ST.buf and #ST.buf > 0 then pcall(T.flush) end
    deps = d or {}
    ST.later, ST.size, ST.path, ST.failed = {}, nil, nil, false
    ST.buf, ST.bufSize = {}, 0
end

local function on() return deps.enabled == nil or deps.enabled() == true end
local function now() return deps.now and deps.now() or os.clock() end

function T.path()
    if ST.path then return ST.path end
    local root = deps.root and deps.root() or nil
    if type(root) ~= 'string' or root == '' then return nil end
    ST.path = root .. 'gear/trace.log'
    return ST.path
end

-- wall clock, then the add-on clock in seconds (the one every timeout uses) for the order within a second
local function stamp()
    return os.date('%H:%M:%S') .. string.format(' t=%.3f', tonumber(now()) or 0)
end

-- Lines are kept in memory and written in one open/write/close by flush(): called from the Gear tick (once a frame at most, never inside a packet
-- event), when the buffer gets big, and on a zone, a switch-off and an unload. The file and every line in it are the same as before.
T.FLUSH_BYTES = 16 * 1024
ST.buf, ST.bufSize = {}, 0

local function write_out(lines)
    local path = T.path()
    if not path then return end
    local ok = pcall(function()
        if ST.size == nil then
            local f = io.open(path, 'rb')
            ST.size = 0
            if f then ST.size = f:seek('end') or 0 f:close() end
        end
        local chunk, csize = {}, 0
        local function put()
            if #chunk == 0 then return end
            local f = io.open(path, 'ab')
            if not f then
                if deps.mkdir then pcall(deps.mkdir, path:match('^(.*)[/\\][^/\\]+$')) end
                f = io.open(path, 'ab')
            end
            if not f then error('cannot open ' .. path) end
            f:write(table.concat(chunk))
            f:close()
            ST.size = ST.size + csize
            chunk, csize = {}, 0
        end
        for _, line in ipairs(lines) do
            if ST.size + csize + #line > T.MAX then
                put()
                local old = path:gsub('%.log$', '.old.log')
                pcall(os.remove, old)
                pcall(os.rename, path, old)
                ST.size = 0
            end
            chunk[#chunk + 1] = line
            csize = csize + #line
        end
        put()
    end)
    if not ok then ST.size = nil end      -- a failed write loses that batch only: the next one tries again
end

function T.flush()
    if #ST.buf == 0 then return end
    local lines = ST.buf
    ST.buf, ST.bufSize = {}, 0
    write_out(lines)
end

-- append one line; a test may set deps.sink to catch the lines instead of a file
function T.line(text)
    if not on() then return end
    local line = stamp() .. ' ' .. tostring(text):gsub('[\r\n]+', ' | ') .. '\n'
    if deps.sink then deps.sink(line) return end
    if not T.path() then return end
    ST.buf[#ST.buf + 1] = line
    ST.bufSize = ST.bufSize + #line
    if ST.bufSize >= T.FLUSH_BYTES then T.flush() end
end

-- run fn after `seconds` (driven by T.tick from the Gear tick)
function T.later(seconds, fn)
    if not on() then return end
    ST.later[#ST.later + 1] = { at = now() + (tonumber(seconds) or 1), fn = fn }
end

function T.tick()
    if #ST.buf > 0 then T.flush() end
    if #ST.later == 0 then return end
    local t = now()
    local keep = {}
    for _, job in ipairs(ST.later) do
        if t >= job.at or t < job.at - 60 then
            local ok, err = pcall(job.fn)
            if not ok then T.line('trace error: ' .. tostring(err):sub(1, 160)) end
        else
            keep[#keep + 1] = job
        end
    end
    ST.later = keep
end

-- bytes as hex: "50 04 00 00 05 0b 08 00"
function T.hex(b)
    local out = {}
    for i = 1, #b do out[i] = string.format('%02x', (tonumber(b[i]) or 0) % 256) end
    return table.concat(out, ' ')
end

return T
