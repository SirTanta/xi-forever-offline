--[[
gr_collapse.lua: collapsible groups for the plain pickers (the action list of your character's gambits, and any other picker that wants it).

A picker line list may carry fold headers and folded lines:
  { header = true, fold = 'PLD', foldOpen = true, text = 'PLD gambits' }   a group heading you click to open or close
  { text = 'Cure', inFold = 'PLD', ... }                                    a line (or a plain heading) that belongs to the group
The open / closed state is kept for this session per SCOPE (the list being edited, e.g. 'pc:PLD'), so opening BLM in your PLD list never
opens it in your BRD list. A group you never touched uses its foldOpen default. No ImGui here: pure tables, tested headless.
]]

local C = { STATE = {} }

local function scope_state(scope)
    scope = tostring(scope or '-')
    local s = C.STATE[scope]
    if not s then
        s = {}
        C.STATE[scope] = s
    end
    return s
end

function C.is_open(scope, key, default)
    local v = scope_state(scope)[tostring(key)]
    if v == nil then return default == true end
    return v
end

function C.set_open(scope, key, open) scope_state(scope)[tostring(key)] = open == true end

function C.toggle(scope, key, default)
    local open = not C.is_open(scope, key, default)
    C.set_open(scope, key, open)
    return open
end

function C.reset(scope)
    if scope == nil then C.STATE = {} else C.STATE[tostring(scope)] = nil end
end

-- the lines to draw: every fold heading (with .open set), the lines of the open groups, and every line outside a group
function C.visible(lines, scope)
    local out, open = {}, {}
    for _, l in ipairs(lines or {}) do
        if l.fold ~= nil then
            local copy = {}
            for k, v in pairs(l) do copy[k] = v end
            copy.open = C.is_open(scope, l.fold, l.foldOpen)
            open[l.fold] = copy.open
            out[#out + 1] = copy
        elseif l.inFold == nil or open[l.inFold] ~= false then
            out[#out + 1] = l
        end
    end
    return out
end

-- the heading's words: an arrow that says open or closed, then the group's text
function C.label(line, open)
    if open == nil then open = line.open end
    return (open and '[-] ' or '[+] ') .. tostring(line.text)
end

return C
