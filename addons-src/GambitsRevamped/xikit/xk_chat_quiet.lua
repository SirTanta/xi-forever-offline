--[[
xk_chat_quiet.lua: the quiet chat filter of xikit. A product's addon keeps its own traffic out of the chat window: the server's data lines,
the "----== SystemMessage ==----" header lines, the echo of a command it sent, and the server words the product must not show.

  Q = require('xk_chat_quiet').new({ prefixes = { 'squadpanel:' }, hide_only = { '[server]' }, own_name = function() return 'Name' end,
                                     echo_window = 10, hide = true })
  Q.sent(text, now)                    remember a command that was sent (its echo comes back as "<own name> : <text>")
  Q.on_text(message, mode, now)  ->  blocked, tag, payload
        blocked  true = set e.blocked
        tag      the matched prefix of a DATA line (so the caller can parse it), else nil
        payload  the text after that prefix
  Q.plain(message)                     the bare text (colour codes, a leading timestamp and blanks removed)

What is never hidden: chat modes that carry other players' typing (say, tell, party, linkshell, shout, yell, emote), battle messages, the
game's own system lines. Only a line that starts with one of the listed prefixes is hidden, or the exact echo of a command this addon sent.
hide = false (a debug switch) shows everything but still reports tag and payload.
]]

local Q = { VERSION = 1 }

-- chat modes carrying other players' typing (low byte of e.mode)
Q.PLAYER_CHAT = { [1] = true, [2] = true, [3] = true, [4] = true, [5] = true, [6] = true, [26] = true, [27] = true }
Q.HEADER = '----== SystemMessage ==----'

local function plain(message)
    local t = tostring(message or '')
    t = t:gsub('%z', ''):gsub('[\30\31][^%[]', ''):gsub('\127[^%[]', ''):gsub('%c', ' ')
    t = t:gsub('^%s+', ''):gsub('^%[%d%d?:%d%d:%d%d%]%s*', '')
    return (t:gsub('%s+$', ''))
end
Q.plain = plain

function Q.new(opts)
    opts = opts or {}
    local self = { prefixes = opts.prefixes or {}, hide_only = opts.hide_only or {}, hide = opts.hide ~= false, echoes = {} }
    local window = opts.echo_window or 10

    function self.sent(text, now)
        self.echoes[#self.echoes + 1] = { text = tostring(text):gsub('^/say ', ''), at = now or 0 }
        while #self.echoes > 8 do table.remove(self.echoes, 1) end
    end

    local function echo_hit(t, now)
        local own = opts.own_name and opts.own_name() or nil
        for i, e in ipairs(self.echoes) do
            if now - e.at <= window then
                local candidates = { '>> ' .. '/say ' .. e.text, '>> ' .. e.text }
                if own and own ~= '' then candidates[#candidates + 1] = own .. ' : ' .. e.text end
                for _, c in ipairs(candidates) do
                    if t == c then table.remove(self.echoes, i) return true end
                end
            end
        end
        return false
    end

    function self.on_text(message, mode, now)
        now = now or 0
        local t = plain(message)
        local low = (tonumber(mode) or 0) % 256
        local player = Q.PLAYER_CHAT[low] == true
        -- the exact echo of our own command, even in a player chat mode
        if echo_hit(t, now) then return self.hide, nil, nil end
        if player then return false, nil, nil end
        for _, p in ipairs(self.prefixes) do
            local at = t:find(p, 1, true)
            if at == 1 or (at and at <= 6 and not t:sub(1, at - 1):find('[%w]')) then
                return self.hide, p, t:sub(at + #p)
            end
        end
        for _, p in ipairs(self.hide_only) do
            if t:sub(1, #p) == p then return self.hide, nil, nil end
        end
        if t == Q.HEADER then return self.hide, nil, nil end
        return false, nil, nil
    end

    return self
end

return Q
