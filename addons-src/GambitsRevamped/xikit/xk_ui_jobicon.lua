--[[
xk_ui_jobicon.lua (xikit): the picture of a job. The 32 x 32 pictures XIUI ships (addons/xiui/assets/jobs/FFXI/<job>.png) are read at runtime
from where XIUI is installed, never copied into an addon; an own picture (addons/<self_dir>/icons/<job>.png) wins when one is put there.
Nothing is needed for a window to work: without a picture the job letters are drawn.

  J = require('xk_ui_jobicon').new({ install = fn() -> the game folder with a trailing slash, self_dir = 'MyAddon', exists = fn(path) -> bool,
                                     imgui = fn() -> the ImGui table })
  J.icon(job) -> { image, ptr } | nil        J.draw(job, size) -> true when a picture was drawn, else the letters are drawn
]]

local M = { VERSION = 1 }

function M.new(env)
    local J = {}
    local cache, tries = {}, {}

    function J.icon(job)
        job = tostring(job or ''):lower()
        if job == '' then
            return nil
        end
        local cached = cache[job]
        if cached then
            return cached
        end
        if cached == false and (os.time() - (tries[job] or 0)) < 10 then
            return nil
        end
        local ok, texture = pcall(function()
            local ffi, d3d8 = require('ffi'), require('d3d8')
            local device = d3d8.get_device()
            local install = env.install()
            local path
            for _, cand in ipairs({ string.format('%saddons/%s/icons/%s.png', install, env.self_dir, job),
                                    string.format('%saddons/xiui/assets/jobs/FFXI/%s.png', install, job) }) do
                if device ~= nil and env.exists(cand) then path = cand break end
            end
            if path == nil then
                return nil
            end
            local raw = ffi.new('IDirect3DTexture8*[1]')
            if ffi.C.D3DXCreateTextureFromFileA(ffi.cast('IDirect3DDevice8*', device), path, raw) ~= 0 or raw[0] == nil then
                return nil
            end
            local image = d3d8.gc_safe_release(ffi.cast('IDirect3DTexture8*', raw[0]))
            return { image = image, ptr = tonumber(ffi.cast('uint32_t', image)) }
        end)
        texture = ok and texture or nil
        cache[job], tries[job] = texture or false, os.time()
        return texture
    end

    function J.draw(job, size)
        local g = env.imgui()
        local icon = J.icon(job)
        if icon and g.Image then
            return pcall(g.Image, icon.ptr, { size, size })
        end
        -- no icon file (XIUI not installed): the job letters instead, so the place is never blank
        pcall(g.Text, tostring(job or '?'):upper())
        return false
    end

    return J
end

return M
