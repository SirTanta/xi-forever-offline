--[[
xk_items.lua: the items from inventory picker data of xikit. It READS the player's bags and answers "what do I have"; it never moves,
uses or equips anything, and it sends nothing. The caller gives it a small adaptor so the code runs on a fake in the tests:

  adaptor = { bags = { 0, ... }, max = function(bag) end, item = function(bag, index) -> id, count | nil end, name = function(id) -> text | nil end }
  I.from_ashita(AshitaCore, bags)     builds that adaptor over the Ashita memory and resource managers (nil when unavailable)
  I.list(adaptor [, filter])          { { id, name, count } ... } summed over the bags, sorted by name; filter(id, name) -> bool
  I.count(adaptor, id)                how many of one item the player carries
  I.matches(list, text)               the entries whose name contains text (case blind)
Consumption is the existing inventory rule of the game: one item from the player's own bag per use, never a free item.
]]

local I = { VERSION = 1, BAGS = { 0, 8, 10, 11, 12 } } -- inventory, satchel, sack, case and similar bags that hold consumables

function I.from_ashita(core, bags)
    if type(core) ~= 'table' then return nil end
    local ok, mem = pcall(function() return core:GetMemoryManager() end)
    if not ok or not mem then return nil end
    local okI, inv = pcall(function() return mem:GetInventory() end)
    local okR, res = pcall(function() return core:GetResourceManager() end)
    if not okI or not inv then return nil end
    return {
        bags = bags or I.BAGS,
        max = function(bag) local o, v = pcall(inv.GetContainerCountMax, inv, bag) return o and tonumber(v) or 0 end,
        item = function(bag, index)
            local o, it = pcall(inv.GetContainerItem, inv, bag, index)
            if not o or not it or (it.Id or 0) == 0 or (it.Id or 0) == 65535 then return nil end
            return it.Id, it.Count or 1
        end,
        name = function(id)
            if not okR or not res then return nil end
            local o, r = pcall(res.GetItemById, res, id)
            if not o or not r then return nil end
            local n = r.Name and r.Name[1] or nil
            return n and tostring(n) or nil
        end,
    }
end

function I.list(a, filter)
    local sums = {}
    for _, bag in ipairs(a.bags or I.BAGS) do
        local n = a.max(bag) or 0
        for index = 1, n do
            local id, count = a.item(bag, index)
            if id then sums[id] = (sums[id] or 0) + (tonumber(count) or 1) end
        end
    end
    local out = {}
    for id, count in pairs(sums) do
        local name = a.name and a.name(id) or nil
        name = name or ('item ' .. tostring(id))
        if not filter or filter(id, name) then out[#out + 1] = { id = id, name = name, count = count } end
    end
    table.sort(out, function(x, y) if x.name ~= y.name then return x.name < y.name end return x.id < y.id end)
    return out
end

function I.count(a, id)
    local total = 0
    for _, bag in ipairs(a.bags or I.BAGS) do
        for index = 1, a.max(bag) or 0 do
            local got, count = a.item(bag, index)
            if got == id then total = total + (tonumber(count) or 1) end
        end
    end
    return total
end

function I.matches(list, text)
    text = tostring(text or ''):lower()
    local out = {}
    for _, e in ipairs(list or {}) do
        if text == '' or e.name:lower():find(text, 1, true) then out[#out + 1] = e end
    end
    return out
end

return I
