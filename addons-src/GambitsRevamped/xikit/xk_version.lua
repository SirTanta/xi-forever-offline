--[[
xk_version.lua: version numbers of the shared kit. Every addon that uses the kit declares `needs_kit = <API level>`; a kit with a lower
API level refuses to load it (check) and says why. Additive changes keep the level; a breaking change bumps it and both addons move
together in the same release train.
]]

local V = {
    KIT = '1.0.0',         -- the kit's own version
    API = 1,               -- the API level an addon asks for
    HOOKS = 2,             -- the server hook level this kit's panel and profile code speaks
    PROFILE_SCHEMA = 1,    -- the per mate profile schema (xk_profiles)
    VAULT_SCHEMA = 1,      -- the vault schema
}

-- true when this kit can serve an addon that needs API level `need`; else false and the reason for errors.log
function V.check(need)
    need = tonumber(need) or 1
    if need > V.API then
        return false, string.format('this addon needs xikit API level %d, the kit in the folder is level %d (%s)', need, V.API, V.KIT)
    end
    return true
end

-- a build stamp the build script writes into xikit/BUILD (hash of the kit files); nil when not stamped
function V.stamp(read)
    local text = type(read) == 'function' and read('xikit/BUILD') or nil
    return text and (text:match('^%s*(%S+)') or nil) or nil
end

return V
