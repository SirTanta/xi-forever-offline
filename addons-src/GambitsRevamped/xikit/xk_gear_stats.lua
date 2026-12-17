--[[
xk_gear_stats.lua (xikit): the words for the stats of a piece of gear. PURE: no ImGui. Reads the generated table xk_gear_stattext.lua
(tools/gen_gear_stat_text.py: every stat id the server's gear carries, and what each latent effect is).

  S = require('xk_gear_stats')
  S.label(id)                  'Magic evasion'
  S.value_text(id, v)          '+10', or '-5%' for the damage-taken ids the server stores in 1/10000
  S.list(mods, order, labels)  { { id, label, value, text } ... }: every stat of a piece ({ [modId] = value }): the ids of `order` first, then the rest by id; the
                               ids that are plumbing (the add-effect machinery, Aftermath...) and zero values are left out
  S.latent(itemId)             { 'Evasion+5 when the weather is fire weather', ... }: what the piece does only under a condition
]]
local S = {}

local function load()
    for _, name in ipairs({ 'xikit.xk_gear_stattext', 'xk_gear_stattext' }) do
        local ok, m = pcall(require, name)
        if ok and type(m) == 'table' then return m end
    end
    return { labels = {}, hide = {}, per10k = {}, texts = {}, latent = {} }
end
local T = load()
S.data = T

function S.label(id, own)
    return (own and own[id]) or T.labels[id] or ('Stat ' .. tostring(id))
end

function S.value_text(id, v)
    v = tonumber(v) or 0
    if T.per10k[id] then
        local p = v / 100
        local s = string.format('%+.2f', p):gsub('0+$', ''):gsub('%.$', '')
        return s .. '%'
    end
    return string.format('%+d', v)
end

local function text_of(id, v, own)
    local label = S.label(id, own)
    local vt = S.value_text(id, v)
    if own and own[id] then return label .. vt end        -- the stats the game words without a space: Evasion+3
    return label .. ' ' .. vt
end

function S.list(mods, order, own)
    local out, seen = {}, {}
    local function add(id)
        local v = mods and mods[id]
        if v and v ~= 0 and not seen[id] and not T.hide[id] then
            seen[id] = true
            out[#out + 1] = { id = id, label = S.label(id, own), value = v, text = text_of(id, v, own) }
        end
    end
    for _, id in ipairs(order or {}) do add(id) end
    local rest = {}
    for id in pairs(mods or {}) do if not seen[id] then rest[#rest + 1] = id end end
    table.sort(rest)
    for _, id in ipairs(rest) do add(id) end
    return out
end

function S.latent(itemId, own)
    local out = {}
    for _, r in ipairs(T.latent[tonumber(itemId) or -1] or {}) do
        local id, v, t = r[1], r[2], r[3]
        if not T.hide[id] and v ~= 0 then
            out[#out + 1] = text_of(id, v, own) .. ' when ' .. tostring(T.texts[t] or 'a condition is met')
        end
    end
    return out
end

return S
