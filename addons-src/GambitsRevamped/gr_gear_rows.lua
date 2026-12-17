--[[
gr_gear_rows.lua: Gear Gambits as ROWS OF THE MAIN LIST. There is no separate Gear Gambit List any more: a gear line is an ordinary row of the
player's Gambit list for the job, for example

    Self: casting     ->  Wear: Casting set
    Self: engaged     ->  Wear: Offense set
    Self: resting     ->  Wear: Idle set

The Wear action is picked from the sets list, never typed. The rows live in the player's list (gr_player.lua, saved per character and job); this file
only converts between the two shapes and moves what an older install had:

  R.lines_of(rows)            the rows of the player's list (P.wear_rows) as gear lines, what gr_gear.lua evaluates for a moment of play
  R.specs_of(list)            the wear_set lines of an old Gear Gambit List as row specs { when, set, on = false }, and how many lines could not move
  R.migrate(d, job, add)      move the lines of an old list not yet moved into the main list, every row OFF so nothing changes behaviour by surprise. Each
                              line is moved once (the old lines stay in the file, marked), so a later import moves its own; returns the count moved, or nil, why
  R.refs(rows)                the names of the sets the rows wear
  R.missing(rows, has)        the Wear rows that name a set that does not exist: { { id, set } } (they show "set missing", they never error)
  R.template_sets(job, tier)  the set names a Starter / Standard / Full template wears (the Templates button makes them empty)

The Experimental switch (Options > Experimental > Gear Gambits) governs whether Wear rows run: gr_gear.lua does nothing with them while it is OFF.
Nothing here equips; it only reads and converts.
]]

local R = { VERSION = 1 }

local Lists
function R.init(lists) Lists = lists end

local function deep(t)
    if type(t) ~= 'table' then return t end
    local o = {}
    for k, v in pairs(t) do o[k] = deep(v) end
    return o
end

function R.lines_of(rows)
    local out = {}
    for _, r in ipairs(rows or {}) do
        if r.on and r.set then
            out[#out + 1] = { id = r.id, on = true, when = deep(r.when or {}), act = { type = 'wear_set', set = r.set } }
        end
    end
    return out
end

function R.specs_of(list)
    local specs, skipped, lines = {}, 0, {}
    for _, line in ipairs(list and list.lines or {}) do
        if not line.moved and line.mine ~= 'rule' then  -- a line already moved (or skipped) is never looked at again; a rule of the Live view stays
            local a = line.act
            if type(a) == 'table' and a.type == 'wear_set' and a.set then
                specs[#specs + 1] = { when = deep(line.when or {}), set = a.set, on = false }
            else
                skipped = skipped + 1                -- wear_item, lock_slot and unlock_slot have no row of their own
            end
            lines[#lines + 1] = line
        end
    end
    return specs, skipped, lines
end

local function mark(lines)
    for _, line in ipairs(lines or {}) do line.moved = true end
end

-- Every later import appends its lines to the same older list, so each line carries its own "moved" mark and the move runs again for the new ones.
-- A list moved before the marks existed (migrated_to_main without moved_marked) has all of its present lines marked, once.
function R.migrate(d, job, add)
    if type(d) ~= 'table' or type(d.list) ~= 'table' then return 0 end
    if d.list.migrated_to_main and not d.list.moved_marked then
        mark(d.list.lines)
        d.list.moved_marked = true
        return 0
    end
    local specs, skipped, lines = R.specs_of(d.list)
    if #lines == 0 then return 0 end
    if #specs == 0 then
        mark(lines)
        d.list.migrated_to_main, d.list.moved_marked = true, true
        d.list.not_moved = (d.list.not_moved or 0) + skipped
        return 0
    end
    if not add then return nil, 'the main list is not ready' end
    local ids, why = add(job, specs)
    if not ids then return nil, why end
    mark(lines)
    d.list.migrated_to_main, d.list.moved_marked = true, true
    d.list.not_moved = (d.list.not_moved or 0) + skipped
    return #ids, skipped
end

function R.refs(rows)
    local out, seen = {}, {}
    for _, r in ipairs(rows or {}) do
        if r.set and not seen[r.set] then seen[r.set] = true out[#out + 1] = r.set end
    end
    return out
end

function R.missing(rows, has)
    local out = {}
    for _, r in ipairs(rows or {}) do
        if r.set and not has(r.set) then out[#out + 1] = { id = r.id, set = r.set } end
    end
    return out
end

function R.template_sets(job, tier)
    local out, seen = {}, {}
    if not Lists then return out end
    for _, line in ipairs(Lists.template(job, tier).lines) do
        local n = line.act and line.act.set
        if n and not seen[n] then seen[n] = true out[#out + 1] = n end
    end
    return out
end

return R
