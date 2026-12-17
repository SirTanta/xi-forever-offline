--[[
xk_transport.lua (xikit): how a product's window talks to the server WITHOUT typing and WITHOUT anything showing in the chat window.
Shared by both addons: one source here, byte equal copies in each addon (tools/release/build_shared.py).

Nothing the player does in the window is typed. Every control press becomes one command line for the server; this file carries that line:

  1. THE CHANNEL PACKET (preferred, needs the server module of the Squads update): a packet of its own (T.CHANNEL_ID) that carries the
     command text. It is not a chat packet, so it can never show in chat, never echo and never reach other players. The server module
     answers the first panel with the line `chan|1` when it handles this packet; until then this path stays off.
  2. THE HIDDEN CHAT PACKET (works on the released server today, no server change): the same command is built as the client's own
     chat packet (id 0x0B5, "say" kind) and handed to the packet manager. The client never typed it, so it never echoes it: no
     ">> /say" line, no "Name : !squad ..." line. The server takes a line that starts with "!" as a command and does not broadcast it,
     and the answers come back as data lines that the quiet chat filter keeps out of the chat window. This is how the dev team's
     own menu and bots reach the server, minus the echo.
  3. THE QUEUED COMMAND (last resort, only when the packet manager is not reachable): the client's command queue sends `/say <line>`;
     the echo it produces is hidden by the quiet chat filter. Still no chat window line, but it does pass through the client's chat
     input, so it is the last choice.

Pure Lua: the entry file gives it `host` = { add_packet = function(id, bytes) -> bool, queue_command = function(text) -> bool }.
The product keeps its own data line filter for the way back (the server's answers are data lines that start with a tag the product
hides, see xk_chat_quiet.lua). `send` returns true, how  where how is 'channel' | 'hidden' | 'queued'; only 'queued' passes through the
client's chat input and so can echo, the other two never echo.
Packet bytes are a 1 based table of numbers, the header filled the way the game's own client builds it (id low byte, size in dwords
times two with the id's ninth bit, two bytes of sync that the client fills).
]]

local T = { VERSION = 2, CHAT_ID = 0x0B5, CHANNEL_ID = 0x1F0, MAX_TEXT = 120 }

local function clean(text)
    text = tostring(text or ''):gsub('[%c]', ' ')
    if #text > T.MAX_TEXT then text = text:sub(1, T.MAX_TEXT) end
    return text
end

local function header(id, dwords)
    return (id % 256), (math.floor(id / 256) % 2) + dwords * 2
end

-- the chat packet: [id][size][sync 2][kind][unknown][text ... NUL][pad to 4]
function T.chat_bytes(text)
    text = clean(text)
    local len = 4 + 2 + #text + 1
    local size = math.ceil(len / 4) * 4
    local b = {}
    for i = 1, size do b[i] = 0 end
    b[1], b[2] = header(T.CHAT_ID, size / 4)
    b[5] = 0 -- kind: say
    for i = 1, #text do b[6 + i] = text:byte(i) end
    return b
end

-- the channel packet: [id][size][sync 2][version][reserved 3][text ... NUL][pad to 4]
function T.channel_bytes(text)
    text = clean(text)
    local len = 4 + 4 + #text + 1
    local size = math.ceil(len / 4) * 4
    local b = {}
    for i = 1, size do b[i] = 0 end
    b[1], b[2] = header(T.CHANNEL_ID, size / 4)
    b[5] = 1 -- channel protocol version
    for i = 1, #text do b[8 + i] = text:byte(i) end
    return b
end

-- the text of either packet back out (the tests and the fake host use it)
function T.text_of(bytes)
    local id = bytes[1] + ((bytes[2] % 2) * 256)
    local from = id == T.CHAT_ID and 7 or 9
    local out = {}
    for i = from, #bytes do
        if bytes[i] == 0 then break end
        out[#out + 1] = string.char(bytes[i])
    end
    return table.concat(out), id
end

function T.new(host)
    local self = { host = host, channel_ready = false, sent = 0, last_via = nil, failures = 0 }

    -- the line goes out by the best way that works; returns true, how  or  false, why
    function self.send(text)
        text = clean(text)
        if text == '' then return false, 'empty' end
        if self.channel_ready and host.add_packet then
            local ok, r = pcall(host.add_packet, T.CHANNEL_ID, T.channel_bytes(text))
            if ok and r ~= false then self.sent, self.last_via = self.sent + 1, 'channel' return true, 'channel' end
        end
        if host.add_packet then
            local ok, r = pcall(host.add_packet, T.CHAT_ID, T.chat_bytes(text))
            if ok and r ~= false then self.sent, self.last_via = self.sent + 1, 'hidden' return true, 'hidden' end
        end
        if host.queue_command then
            local ok, r = pcall(host.queue_command, '/say ' .. text)
            if ok and r ~= false then self.sent, self.last_via = self.sent + 1, 'queued' return true, 'queued' end
        end
        self.failures = self.failures + 1
        return false, 'no way to reach the server'
    end

    -- the server said (or stopped saying) that it handles the channel packet
    function self.set_channel(on)
        self.channel_ready = on == true
    end

    return self
end

return T
