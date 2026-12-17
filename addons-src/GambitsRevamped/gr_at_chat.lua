--[[
gr_at_chat.lua: auto-translate in the chat lines of other characters (Options: "Auto-translate in bot chat").

The CLIENT does the rewrite, only while this add-on is loaded: a spell, job ability, weapon skill, item or zone name in an incoming line of
another character (party, say, tell, shout, linkshell: the chat modes of somebody's typing) becomes the client's auto-translate phrase, drawn
in {braces}. The server changes nothing (it used to wrap BotChat / BotTell for every bot; that wrap is gone).

  C = require('gr_at_chat').new({ translate = <xk_translate instance>, on = fn, active = fn, own = fn, names = fn, player_chat = {mode=true} })
  C.convert(message, mode)  ->  the new line, or nil when the line stays as it is

A line changes only when ALL of these hold: the setting is ON (on()), the player has an Active Gambits mate (active(): an owned but idle mate is
stock XI Forever), the mode is somebody's typing, the line is not one of ours ([gown-*] machine lines, squadpanel:), it carries no phrase yet,
it is not your own line, and it names at least one known phrase. The names of the party (and the first word of the line, the speaker) are
never turned. Any error leaves the line as it was.

The client shows a phrase of an incoming line as  0xEF 0x27 <phrase text> 0xEF 0x28  (the display form the chat manager hands to text_in), so
the phrases the helper builds (0xFD g 0x02 hi lo 0xFD, the wire form) are turned into that form here. What the client draws for it is only
confirmed in the game, see docs/AUTOTRANSLATE.md.
]]

local C = { VERSION = 1 }

C.OPEN, C.CLOSE = '\239\39', '\239\40'

local function plain_has_phrase(s)
    return s:find('\239\39', 1, true) ~= nil or s:find('\253', 1, true) ~= nil
end

-- the wire phrases of `wire` as the display form, and how many
local function to_display(T, wire)
    local out, i, n = {}, 1, 0
    while i <= #wire do
        local key = wire:byte(i) == 0xFD and T.keyAt(wire, i) or nil
        if key ~= nil then
            out[#out + 1] = C.OPEN .. T.strip(wire:sub(i, i + 5)) .. C.CLOSE
            i, n = i + 6, n + 1
        else
            out[#out + 1] = wire:sub(i, i)
            i = i + 1
        end
    end
    return table.concat(out), n
end

function C.new(o)
    o = o or {}
    local self = {}
    local T = o.translate

    local function speaker(text)
        -- the first word of the line is the speaker ("Name : text", "Name>> text", "(Name) text"): never turned
        return text:match("^[%(<%[]*([%a][%w_'%-]*)")
    end

    function self.convert(message, mode)
        if T == nil or type(message) ~= 'string' or message == '' then return nil end
        local ok, res = pcall(function()
            if o.on and not o.on() then return nil end
            if o.active and not o.active() then return nil end
            local low = (tonumber(mode) or -1) % 256
            if not (o.player_chat or {})[low] then return nil end
            if plain_has_phrase(message) or message:find('[gown-', 1, true) or message:find('squadpanel:', 1, true) then return nil end
            local who = speaker(message)
            local own = o.own and o.own() or nil
            if own and own ~= '' and who == own then return nil end
            local protect = {}
            for _, name in ipairs(o.names and o.names() or {}) do protect[#protect + 1] = name end
            if who then protect[#protect + 1] = who end
            local wire = T.prose(message, protect)
            if wire == message then return nil end
            local shown, n = to_display(T, wire)
            if n == 0 then return nil end
            return shown
        end)
        if ok then return res end
        return nil
    end

    return self
end

return C
