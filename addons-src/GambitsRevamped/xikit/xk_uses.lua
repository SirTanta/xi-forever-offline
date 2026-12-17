--[[
xk_uses.lua: the items a mate may use from the player's own bag (the "Uses" fold of a mate card), as one closed list that the window and the
server both read, so the picker, the stored switches and the rule that uses the item agree.

  U.ORDER                 the item keys in window order: potion, hi_potion, x_potion, ether, hi_ether, elixir, remedy, echo_drops, antidote, eye_drops, holy_water
  U.BY_KEY[key]           { key, id (the game's item id), name, plural, why (one line: when it is used) }
  U.bit(key)              the bit number of a key (1 to 11): the stored mask of one mate is the sum of 2^(bit-1) of the items switched on
  U.mask(keys)            the mask of a list or set of keys
  U.keys(mask)            the keys of a mask in window order
  U.key_of(text)          'Hi-Potion', 'hi potion', 'HI_POTION' -> 'hi_potion' (nil when it is not one of the list)
  U.line(slot, key, on)   the command line of one switch
Items are used on the mate herself, one from the player's own bag per use, never a free item.
]]

local U = { VERSION = 1 }

U.ORDER = { 'potion', 'hi_potion', 'x_potion', 'ether', 'hi_ether', 'elixir', 'remedy', 'echo_drops', 'antidote', 'eye_drops', 'holy_water' }
U.BY_KEY = {
    potion = { id = 4112, name = 'Potion', plural = 'Potions', why = 'Drinks one when her HP gets low.' },
    hi_potion = { id = 4116, name = 'Hi-Potion', plural = 'Hi-Potions', why = 'Drinks one when her HP gets low.' },
    x_potion = { id = 4120, name = 'X-Potion', plural = 'X-Potions', why = 'Drinks one when her HP is very low.' },
    ether = { id = 4128, name = 'Ether', plural = 'Ethers', why = 'Drinks one when her MP gets low.' },
    hi_ether = { id = 4132, name = 'Hi-Ether', plural = 'Hi-Ethers', why = 'Drinks one when her MP gets low.' },
    elixir = { id = 4145, name = 'Elixir', plural = 'Elixirs', why = 'Drinks one when her HP or MP is very low.' },
    remedy = { id = 4155, name = 'Remedy', plural = 'Remedies', why = 'Takes one when she is silenced, blind, poisoned, paralyzed or diseased.' },
    echo_drops = { id = 4151, name = 'Echo Drops', plural = 'Echo Drops', why = 'Takes one when she is silenced.' },
    antidote = { id = 4148, name = 'Antidote', plural = 'Antidotes', why = 'Takes one when she is poisoned.' },
    eye_drops = { id = 4150, name = 'Eye Drops', plural = 'Eye Drops', why = 'Takes one when she is blind.' },
    holy_water = { id = 4154, name = 'Holy Water', plural = 'Holy Water', why = 'Takes one when she is cursed or doomed.' },
}
local BIT = {}
for i, k in ipairs(U.ORDER) do BIT[k] = i U.BY_KEY[k].key = k end

function U.bit(key) return BIT[key] end

function U.mask(keys)
    local m = 0
    for k, v in pairs(keys or {}) do
        local key = type(k) == 'number' and v or (v and k)
        if key and BIT[key] then m = m + 2 ^ (BIT[key] - 1) end
    end
    return m
end

function U.keys(mask)
    mask = tonumber(mask) or 0
    local out = {}
    for i, k in ipairs(U.ORDER) do
        if math.floor(mask / 2 ^ (i - 1)) % 2 == 1 then out[#out + 1] = k end
    end
    return out
end

function U.key_of(text)
    local k = tostring(text or ''):lower():gsub('[%s%-]+', '_')
    if BIT[k] then return k end
    for _, key in ipairs(U.ORDER) do
        if U.BY_KEY[key].name:lower():gsub('[%s%-]+', '_') == k then return key end
    end
    return nil
end

function U.line(slot, key, on)
    if not BIT[key] then return nil end
    return string.format('!squad profile %d use %s %s', tonumber(slot) or 0, key, on and 'on' or 'off')
end

return U
