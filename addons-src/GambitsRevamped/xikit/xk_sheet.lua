--[[
xk_sheet.lua (xikit): the profile sheet of one squad mate, as the server answers `!squad sheet <slot>`: one short line per value, each carried by the
tag `squadsheet:` and closed by `end`.

  hdr|<name>|<job>|<main lv>|<sub>|<sub lv>|<role>|<mode>|<race>|<switch mask>      job|<job>|<lv>      exp|<job>|<lv>|<cur>|<needed>
  vital|<HP|MP|TP>|<cur>|<max>      stat|<label>|<n>      combat|<label>|<n>      haste|<label>|<n>
  eq|<slot 0-15>|<label>|<item name>|<item id>      ls|<slot>|<label>|<name>|<id>      note|<text>

  S = require('xk_sheet').new()
  S.feed(text)       one line without the tag; the sheet replaces the last one only when `end` arrives and a header was seen
  S.profile          the last complete sheet { hdr, jobs, exp, vitals, stats, combat, haste, eq, eqId, ls, note }
  S.SW_BIT / S.SWITCHES / S.has_bit(mask, bit)
]]

local M = { VERSION = 1 }

M.SWITCHES = { 'melee', 'ranged', 'ja', 'magic' }
M.SW_BIT = { melee = 1, ranged = 2, ja = 4, magic = 8 }
M.SLOT_LABEL = { 'Main', 'Sub', 'Ranged', 'Ammo', 'Head', 'Body', 'Hands', 'Legs', 'Feet', 'Neck', 'Waist', 'Ear 1', 'Ear 2', 'Ring 1', 'Ring 2', 'Back' }
M.SLOT_KEY = { [0] = 'main', 'sub', 'range', 'ammo', 'head', 'body', 'hands', 'legs', 'feet', 'neck', 'waist', 'ear1', 'ear2', 'ring1', 'ring2', 'back' }
M.SHEET_LEFT = { 0, 2, 4, 6, 8, 9, 11, 13 }
M.SHEET_RIGHT = { 1, 3, 5, 7, 10, 12, 14, 15 }
M.LOOK_SLOTS = { [0] = true, [1] = true, [2] = true, [4] = true, [5] = true, [6] = true, [7] = true, [8] = true }

function M.has_bit(mask, bit) return math.floor((tonumber(mask) or 0) / bit) % 2 == 1 end

function M.new()
    local self = { profile = nil, incoming = nil }
    function self.begin() self.incoming = {} end
    function self.feed(text)
        text = tostring(text or '')
        if text == 'end' then
            if self.incoming and self.incoming.hdr then self.profile = self.incoming end
            self.incoming = nil
            return true
        end
        local key, rest = text:match('^(%a+)|(.*)$')
        if not key then return false end
        local data = self.incoming
        if not data then data = {} self.incoming = data end
        if key == 'hdr' then
            local name, job, main, sub, subLevel, role, mode, race, mask = rest:match('^(.-)|([^|]*)|(%d+)|([^|]*)|(%d+)|([^|]*)|([^|]*)|([^|]*)|(%d+)$')
            if name then
                data.hdr = { name = name, job = job, main = tonumber(main), sub = sub, subLevel = tonumber(subLevel), role = role, mode = mode, race = race, mask = tonumber(mask) or 15 }
            end
        elseif key == 'job' then
            local job, level = rest:match('^([^|]+)|(%d+)$')
            if job then data.jobs = data.jobs or {} data.jobs[#data.jobs + 1] = { job, tonumber(level) } end
        elseif key == 'exp' then
            local job, level, cur, needed = rest:match('^([^|]*)|(%d+)|(%d+)|(%d+)$')
            if job then data.exp = { job = job, level = tonumber(level), cur = tonumber(cur), needed = tonumber(needed) } end
        elseif key == 'vital' then
            local label, cur, max = rest:match('^([^|]+)|(%d+)|(%d+)$')
            if label then data.vitals = data.vitals or {} data.vitals[#data.vitals + 1] = { label, tonumber(cur), tonumber(max) } end
        elseif key == 'stat' or key == 'combat' or key == 'haste' then
            local label, value = rest:match('^([^|]+)|(-?%d+)$')
            if label then
                local field = (key == 'stat') and 'stats' or key
                data[field] = data[field] or {}
                data[field][#data[field] + 1] = { label, tonumber(value) }
            end
        elseif key == 'eq' then
            -- the current server sends slot | label | name | id; older answers had no id, or the id stuck on the end of the name
            local slot, name, id = rest:match('^(%d+)|[^|]*|([^|]*)|(%d+)$')
            if not slot then
                slot, name = rest:match('^(%d+)|[^|]*|(.*)$')
                if slot then
                    local embedded = name and name:match('|(%d+)$')
                    if embedded ~= nil then id = embedded name = name:gsub('|%d+$', '') end
                end
            end
            if slot then
                data.eq = data.eq or {}
                data.eq[tonumber(slot)] = name
                if id ~= nil then data.eqId = data.eqId or {} data.eqId[tonumber(slot)] = tonumber(id) end
            end
        elseif key == 'ls' then
            local slot, name, id = rest:match('^(%d+)|[^|]*|([^|]*)|(%d+)$')
            if slot then data.ls = data.ls or {} data.ls[tonumber(slot)] = { name = name, id = tonumber(id) } end
        elseif key == 'note' then
            data.note = rest
        else
            return false
        end
        return true
    end
    return self
end

return M
