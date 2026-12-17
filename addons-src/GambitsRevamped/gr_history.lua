--[[
gr_history.lua: undo / redo of the last 20 changes of one Rule Set (add, set, move, delete, toggle, duplicate). Pure Lua.

An entry keeps the whole rule list before and after the change (copied once, when the change is made: never per frame), the
selected row before and after, and what happened (op, the row id, the position) so the engine commands of the inverse can be
built (gr_rulecmd.lua). The history is memory only: it is dropped when the window closes or another mate or set is picked.
]]

local H = { MAX = 20, MERGE_SECONDS = 0.4 }

function H.new()
    return { undo = {}, redo = {} }
end

-- a copy of one rule (the fields are plain values)
function H.copy_rule(r)
    local c = {}
    for k, v in pairs(r) do c[k] = v end
    return c
end

function H.copy_rules(rules)
    local list = {}
    for i, r in ipairs(rules) do list[i] = H.copy_rule(r) end
    return list
end

-- entry: { op, rid, index, before = rules, after = rules, selBefore, selAfter, key, at }
-- Edits of the same row and the same key within 0.4 s (a held stepper) are one entry.
function H.push(h, entry, now)
    local last = h.undo[#h.undo]
    entry.at = now or 0
    if last and entry.key and last.key == entry.key and (entry.at - last.at) <= H.MERGE_SECONDS and #h.redo == 0 then
        last.after, last.selAfter, last.at = entry.after, entry.selAfter, entry.at
        return last
    end

    h.undo[#h.undo + 1] = entry
    if #h.undo > H.MAX then table.remove(h.undo, 1) end
    h.redo = {}
    return entry
end

function H.can_undo(h) return h ~= nil and #h.undo > 0 end
function H.can_redo(h) return h ~= nil and #h.redo > 0 end

-- returns the entry to undo (its `before` is the state to go back to), or nil
function H.undo(h)
    local e = table.remove(h.undo)
    if e then h.redo[#h.redo + 1] = e end
    return e
end

function H.redo(h)
    local e = table.remove(h.redo)
    if e then h.undo[#h.undo + 1] = e end
    return e
end

function H.clear(h)
    h.undo, h.redo = {}, {}
end

return H
