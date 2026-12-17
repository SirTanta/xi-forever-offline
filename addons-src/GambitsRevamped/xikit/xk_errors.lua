--[[
xk_errors.lua: the errors log of xikit. A failing call inside a draw or an event is caught, kept (the last 50) and appended to
<dir>/errors.log; the window's Copy error button puts text() on the clipboard. Nothing here throws.

  E = require('xk_errors').new({ dir = '<settings folder>/', write = function(path, text) end, clock = os.time })
  E.log(where, err)   E.wrap(where, fn, ...) -> ok, ...   E.text() -> the last errors, one block   E.count   E.clear()
]]

local M = { VERSION = 1, KEEP = 50 }

function M.new(opts)
    opts = opts or {}
    local E = { list = {}, count = 0 }
    local clock = opts.clock or os.time

    local function append(line)
        if not opts.dir or opts.dir == '' then return end
        local path = opts.dir .. 'errors.log'
        if opts.write then
            pcall(opts.write, path, line)
            return
        end
        local ok, f = pcall(io.open, path, 'ab')
        if ok and f then pcall(f.write, f, line) pcall(f.close, f) end
    end

    function E.log(where, err)
        local line = string.format('[%s] %s: %s\n', tostring(clock()), tostring(where or '?'), tostring(err))
        E.count = E.count + 1
        E.list[#E.list + 1] = line
        if #E.list > M.KEEP then table.remove(E.list, 1) end
        append(line)
    end

    function E.wrap(where, fn, ...)
        local r = { pcall(fn, ...) }
        if not r[1] then E.log(where, r[2]) return false end
        return (unpack or rawget(table, 'unpack'))(r, 1, #r)
    end

    function E.text() return table.concat(E.list) end
    function E.clear() E.list, E.count = {}, 0 end
    return E
end

return M
