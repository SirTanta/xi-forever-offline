--[[
xk_layout.lua (xikit): where the windows of the add-ons on the screen are, so a floating window can snap to a neighbour that belongs to the OTHER add-on, and
where a floating window was left. Both add-ons run in their own Lua state, so the exchange is two tiny files in the shared kit folder:

  layout_<name>.txt   what ONE add-on shows now:  v1|<heartbeat>  then one line per window  key|kind|x|y|w|h   (kind = btn | win)
  pos.txt             where floating windows were left (shared by both):   key|x|y   one line per key

  Lay = require('xikit.xk_layout').new({
      name = 'Squads',                      this add-on (the name of its layout file)
      peers = { 'One', 'Two' },            every add-on that writes a layout file (this one may be listed: it is skipped)
      dir = '<install>/config/addons/xikit/',
      read = function(path) -> text|nil, write = function(path, text) -> boolean,
      now = os.clock,                       one clock for the whole game process
  })
  Lay.set(key, x, y, w, h, kind)    this frame: the window `key` is shown here (numbers only, nothing allocated)
  Lay.clear(key)                    the window `key` is not shown
  Lay.tick()                        once per frame: writes this add-on's file when something moved (and as a heartbeat), reads the others twice a second
  n = Lay.others(key, out)          fills out[1..n] with { x, y, w, h, small } of every OTHER shown window (this add-on's own and the peers' fresh ones)
  x, y = Lay.pos(key)               where `key` was left (nil when never)         Lay.save_pos(key, x, y)    remember it

A peer whose heartbeat is older than FRESH seconds is gone (unloaded, crashed): its windows are not neighbours any more.
]]

local Y = { VERSION = 1, FRESH = 3.0, EVERY = 0.5, BEAT = 1.0, SETTLE = 0.2 }

local function num(v) return tonumber(v) or 0 end

function Y.new(env)
    local O = {}
    local me = tostring(env.name or 'addon')
    local slots, order = {}, {}
    local peerRects = {}
    local lastWrite, lastRead, dirty = -100, -100, true
    local posCache, posLoaded = {}, false
    local posPath = (env.dir or '') .. 'pos.txt'

    local function now() return env.now() end

    local function slot(key)
        local s = slots[key]
        if not s then
            s = { key = key, x = 0, y = 0, w = 0, h = 0, kind = 'win', on = false }
            slots[key] = s
            order[#order + 1] = s
        end
        return s
    end

    function O.set(key, x, y, w, h, kind)
        local s = slot(key)
        if not s.on or (kind ~= nil and kind ~= s.kind) or math.abs(s.x - x) >= 0.5 or math.abs(s.y - y) >= 0.5 or math.abs(s.w - w) >= 0.5 or math.abs(s.h - h) >= 0.5 then dirty = true end
        s.x, s.y, s.w, s.h, s.on = x, y, w, h, true
        if kind then s.kind = kind end
    end

    function O.clear(key)
        local s = slots[key]
        if s and s.on then s.on = false dirty = true end
    end

    local function file_text(t)
        local out = { string.format('v1|%.2f', t) }
        for _, s in ipairs(order) do
            if s.on then out[#out + 1] = string.format('%s|%s|%.0f|%.0f|%.0f|%.0f', s.key, s.kind, s.x, s.y, s.w, s.h) end
        end
        return table.concat(out, '\n')
    end

    local function read_peer(name)
        local text = env.read and env.read((env.dir or '') .. 'layout_' .. name .. '.txt')
        if type(text) ~= 'string' then return end
        local first = true
        for line in text:gmatch('[^\r\n]+') do
            if first then
                first = false
                local beat = tonumber(line:match('^v1|([%d%.%-]+)'))
                local t = now()
                local fresh = beat ~= nil and t - beat <= Y.FRESH and beat <= t + 1
                if not fresh then return end
            else
                local key, kind, x, y, w, h = line:match('^([^|]+)|([^|]+)|(%-?%d+)|(%-?%d+)|(%d+)|(%d+)$')
                if key then peerRects[#peerRects + 1] = { x = num(x), y = num(y), w = num(w), h = num(h), small = kind == 'btn' } end
            end
        end
    end

    function O.tick()
        local t = now()
        if (dirty and t - lastWrite >= Y.SETTLE) or t - lastWrite >= Y.BEAT then
            lastWrite, dirty = t, false
            if env.write then pcall(env.write, (env.dir or '') .. 'layout_' .. me .. '.txt', file_text(t)) end
        end
        if t - lastRead >= Y.EVERY then
            lastRead = t
            peerRects = {}
            for _, name in ipairs(env.peers or {}) do
                if name ~= me then read_peer(name) end
            end
        end
    end

    -- (no closure here: this runs every frame for the small buttons)
    function O.others(key, out)
        local n = 0
        for i = 1, #order do
            local s = order[i]
            if s.on and s.key ~= key then
                n = n + 1
                local r = out[n]
                if not r then r = {} out[n] = r end
                r.x, r.y, r.w, r.h, r.small = s.x, s.y, s.w, s.h, s.kind == 'btn'
            end
        end
        for i = 1, #peerRects do
            local p = peerRects[i]
            n = n + 1
            local r = out[n]
            if not r then r = {} out[n] = r end
            r.x, r.y, r.w, r.h, r.small = p.x, p.y, p.w, p.h, p.small
        end
        return n
    end

    local function load_pos()
        local text = env.read and env.read(posPath)
        posCache = {}
        if type(text) == 'string' then
            for key, x, y in text:gmatch('([^|\r\n]+)|(%-?%d+)|(%-?%d+)') do posCache[key] = { num(x), num(y) } end
        end
    end

    function O.pos(key)
        if not posLoaded then posLoaded = true load_pos() end
        local p = posCache[key]
        if p then return p[1], p[2] end
        return nil
    end

    function O.save_pos(key, x, y)
        load_pos()                      -- the other add-on may have saved its own windows since
        posLoaded = true
        posCache[key] = { math.floor(x + 0.5), math.floor(y + 0.5) }
        if not env.write then return false end
        local keys = {}
        for k in pairs(posCache) do keys[#keys + 1] = k end
        table.sort(keys)
        local out = {}
        for _, k in ipairs(keys) do out[#out + 1] = string.format('%s|%d|%d', k, posCache[k][1], posCache[k][2]) end
        local ok = env.write(posPath, table.concat(out, '\n'))
        return ok ~= false
    end

    return O
end

return Y
