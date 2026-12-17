--[[
xk_item_icons.lua (xikit): the picture of an item from the game's own item data, as an ImGui texture. Every read is guarded: when the game, the
graphics device or the picture is not there the answer is nil and the caller draws a plain square with the slot name instead. Nothing here
writes, sends or equips anything.

  I = require('xk_item_icons').new({ load = fn(item id) -> { ptr = number } | nil, per_frame = 2 })    `load` is the host's texture loader (the default one
                                                                                                        reads the picture through the client's resource manager)
  I.icon(id)         the texture record or nil; a miss is remembered (a failed id is not tried again until I.reset())
  I.begin_frame()    call once per frame: at most `per_frame` new pictures are made per frame, so opening a list never stalls the client
  I.reset()
]]

local M = { VERSION = 1 }

-- the default loader: Ashita's resource manager and Direct3D 8. Any failure is nil.
function M.default_load(id)
    local ok, tex = pcall(function()
        local ffi, d3d8 = require('ffi'), require('d3d8')
        local device = d3d8.get_device()
        if device == nil then return nil end
        local item = AshitaCore:GetResourceManager():GetItemById(id)
        if item == nil or (tonumber(item.ImageSize) or 0) < 1 then return nil end
        local raw = ffi.new('IDirect3DTexture8*[1]')
        if ffi.C.D3DXCreateTextureFromFileInMemoryEx(ffi.cast('IDirect3DDevice8*', device), item.Bitmap, item.ImageSize, 0xFFFFFFFF, 0xFFFFFFFF, 1, 0,
            21, 1, 0xFFFFFFFF, 0xFFFFFFFF, 0xFF000000, nil, nil, raw) ~= 0 or raw[0] == nil then
            return nil
        end
        local image = d3d8.gc_safe_release(ffi.cast('IDirect3DTexture8*', raw[0]))
        return { image = image, ptr = tonumber(ffi.cast('uint32_t', image)) }
    end)
    return ok and tex or nil
end

function M.new(opts)
    opts = opts or {}
    local self = { cache = {}, made = 0, per_frame = opts.per_frame or 2, misses = 0 }
    local load = opts.load or M.default_load
    function self.begin_frame() self.made = 0 end
    function self.reset() self.cache = {} self.made = 0 end
    function self.icon(id)
        id = tonumber(id)
        if not id or id <= 0 then return nil end
        local c = self.cache[id]
        if c ~= nil then return c or nil end
        if self.made >= self.per_frame then return nil end
        self.made = self.made + 1
        local ok, tex = pcall(load, id)
        if ok and type(tex) == 'table' and tex.ptr then
            self.cache[id] = tex
            return tex
        end
        self.cache[id] = false
        self.misses = self.misses + 1
        return nil
    end
    return self
end

return M
