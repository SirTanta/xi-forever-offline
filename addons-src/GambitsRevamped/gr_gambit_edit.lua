--[[
gr_gambit_edit.lua: the FFXII gambit screen for the lists you can EDIT (your character's list and the squad mates' lists).

  * One continuous rounded bar per gambit: 'ON  Ally: HP < 70%  > Cast Cure'. The condition half is ~58% of the bar, the action half the
    rest, divided only by the play arrow. The row number is large, light and overlaps the bar's left edge. Bars are blue (Self / Ally),
    copper-red (Foe) or dim grey (OFF), with a small tier dot at the far right end. Arrows (up / down) sit outside the bar's right end.
  * Clicking INSIDE the condition half opens a plain list on the LEFT (over the left column): 'Ally: HP < 70%', 'Foe: flying' ...
    Clicking the action half or the arrow opens a plain list of actions on the RIGHT. Lines are plain text with the pointing hand on the
    hovered line; Esc closes, Up / Down move the hand, Enter picks. The help bar (the '?' strip) shows the description of the hovered line.
  * The + Add gambit bar follows the last row (condition, then action).
  * Save (big, gold, Ctrl+S) is enabled only with unsaved changes; unsaved rows get a small dot. Move mode (M): the row lifts, Up / Down
    carry it, Enter drops, Esc cancels. Switching away with unsaved changes asks Save / Discard.
  * The lists slide in (the condition list from the LEFT edge, the action list ALWAYS from the RIGHT edge, even with no lines; 180 ms
    ease-out, a 20 ms stagger per line for the first 10); the bars fly in from the left (20 ms stagger for the first 10) when the screen
    opens and when you switch lists / mates. Setting 'Animations' in More (default on).
  * The big row number is ~1.6x the text size; its alpha starts at 45% and is raised per theme until it reads (GE.number_style).
  * The '?' on the toolbar explains the tier dots (Starter / Standard / Full).

The model is the ADAPTER the caller passes to GE.draw (gr_player.lua for you, gr_editor.lua for a mate):

  ad = { id, name, who, items = { { id, on, grey, why, cond, act, foe, tier, dirty, mine, help, sentence, canClear, canRestore } },
         cond_lines = fn() -> lines, act_lines = fn() -> lines,
         pick_cond = fn(i, line), pick_act = fn(i, line), add = fn(condLine, actLine), toggle = fn(i), clear = fn(i), restore = fn(i),
         order = fn() -> ids, set_order = fn(ids), move = fn(i, dir) -> newIndex,
         changes = fn() -> n, save = fn() -> success, discard = fn(), saved_text = fn() -> 'Saved rev N, HH:MM' | nil,
         more = fn() (extra items of the More menu), mates = bool }
  line = { text, help, group (header text) or header = true, cur = true }

No ImGui in the pure helpers (GE.ease, GE.cond_lines, GE.clamp); the drawing is guarded and never raises into the window.
]]

local H = require('gr_help_text')
local okFold, Fold = pcall(require, 'gr_collapse')
if not okFold or type(Fold) ~= 'table' then Fold = nil end

local GE = { VERSION = 1 }

local Ed, U
local S = { open = nil, hand = 1, sel = 1, bars = nil, rectLeft = nil, rectBars = nil, t0 = {}, pend = {}, anim = true, moving = nil,
    fid = 0, win = { x = 0, y = 0, w = 0, h = 0 } }
GE._S = S

-- ---------------------------------------------------------------- pure helpers
function GE.clamp(v, lo, hi) if v < lo then return lo elseif v > hi then return hi end return v end
function GE.ease(t) t = GE.clamp(t, 0, 1) return 1 - (1 - t) * (1 - t) * (1 - t) end

-- ---- contrast (WCAG relative luminance), used to pick the alpha of the big row number per theme
local function lin(v) v = v or 0 if v <= 0.03928 then return v / 12.92 end return ((v + 0.055) / 1.055) ^ 2.4 end
function GE.luminance(c) return 0.2126 * lin(c[1]) + 0.7152 * lin(c[2]) + 0.0722 * lin(c[3]) end
function GE.contrast(a, b)
    local la, lb = GE.luminance(a), GE.luminance(b)
    if la < lb then la, lb = lb, la end
    return (la + 0.05) / (lb + 0.05)
end
function GE.blend(fg, a, bg)
    return { fg[1] * a + bg[1] * (1 - a), fg[2] * a + bg[2] * (1 - a), fg[3] * a + bg[3] * (1 - a), 1 }
end

GE.NUM_ALPHA, GE.NUM_MAX, GE.NUM_CONTRAST, GE.NUM_SCALE = 0.45, 0.90, 3.0, 1.6

-- the bar body colours of a theme (what draw_bar paints): Self / Ally, Foe, OFF
function GE.bar_bodies(t)
    local foe = t.foe or { 0.80, 0.38, 0.28, 1 }
    local ally = t.ally or { 0.25, 0.42, 0.78, 1 }
    local function body(c) return { c[1] * 0.62, c[2] * 0.62, c[3] * 0.62, 1 } end
    return { ally = body(ally), foe = body(foe), off = { 0.20, 0.21, 0.25, 1 }, window = t.window or { 0.04, 0.04, 0.05, 1 } }
end

-- the number's colour: white (or black when the bars are light) at the lowest alpha, from 45%, that reaches 3:1 against the bar colours
-- (the number half lies on the bar, half on the window) -> { r, g, b, alpha, ratio }
-- every row number sits in one column: right-aligned a clear gap left of the bar, filled and empty rows alike
function GE.number_x(g, font, text, bx, lh)
    local tw = nil
    if g.CalcTextSize then
        local okW, a = pcall(g.CalcTextSize, text)
        if okW then tw = type(a) == 'table' and (a[1] or a.x) or tonumber(a) end
    end
    tw = (tw or (#text * lh * 0.55)) * (font and GE.NUM_SCALE or 1)
    return bx - U.s(10) - tw
end

function GE.number_style(t, bodies)
    local b = bodies or GE.bar_bodies(t)
    local function worst(fg, a)
        local r = 99
        for _, k in ipairs({ 'ally', 'foe', 'off', 'window' }) do
            local c = GE.contrast(GE.blend(fg, a, b[k]), b[k])
            if c < r then r = c end
        end
        return r
    end
    local best
    for _, fg in ipairs({ { 1, 1, 1 }, { 0, 0, 0 } }) do
        local a = GE.NUM_ALPHA
        while a < GE.NUM_MAX and worst(fg, a) < GE.NUM_CONTRAST do a = a + 0.05 end
        a = math.min(a, GE.NUM_MAX)
        local r = worst(fg, a)
        if not best or r > best.ratio + 0.01 then best = { fg[1], fg[2], fg[3], a, ratio = r } end
        if r >= GE.NUM_CONTRAST then break end
    end
    return best
end

-- What each job's engine pack can run (tools/engine_vocab_scan.py reads it from core/server; tests/ui/test_gambit_edit.py keeps this table
-- equal to the scan). A mate's left list offers nothing the engine would refuse.
GE.MATE_VOCAB = {
    BLM = { targets = { 'ally_any', 'ally_lowest_hp', 'ally_ko', 'party_area', 'foe_extra_aggro', 'foe_extra_unclaimed', 'foe_pull_target', 'ally_tank', 'ally_healer', 'ally_caster', 'foe' }, conds = { 'hp_below', 'mp_below', 'has_status', 'missing_status' } },
    BLU = { targets = { 'ally_any', 'ally_lowest_hp', 'ally_melee', 'camp_spot', 'ally_tank', 'ally_healer', 'ally_caster', 'foe' }, conds = { 'hp_below', 'mp_below', 'tp_at_least', 'has_status', 'missing_status' } },
    BRD = { targets = { 'foe_extra_aggro', 'ally_tank', 'ally_healer', 'ally_caster', 'foe' }, conds = { 'missing_status' } },
    DRG = { targets = { 'ally_tank', 'ally_healer', 'ally_caster', 'foe' }, conds = { 'hp_below', 'tp_at_least', 'has_status' } },
    DRK = { targets = { 'ally_tank', 'ally_healer', 'ally_caster', 'foe' }, conds = { 'hp_below', 'mp_below', 'tp_at_least', 'has_status' } },
    MNK = { targets = { 'ally_tank', 'ally_healer', 'ally_caster', 'foe' }, conds = { 'hp_below', 'tp_at_least', 'has_status' } },
    BST = { targets = { 'ally_any', 'ally_lowest_hp', 'ally_melee', 'camp_spot', 'ally_tank', 'ally_healer', 'ally_caster', 'foe' }, conds = { 'hp_below', 'mp_below', 'tp_at_least', 'has_status', 'missing_status' } },
    COR = { targets = { 'ally_any', 'ally_lowest_hp', 'ally_melee', 'camp_spot', 'ally_tank', 'ally_healer', 'ally_caster', 'foe' }, conds = { 'hp_below', 'mp_below', 'tp_at_least', 'has_status', 'missing_status' } },
    DNC = { targets = { 'ally_any', 'ally_lowest_hp', 'party_area', 'ally_tank', 'ally_healer', 'ally_caster', 'foe' }, conds = { 'hp_below', 'mp_below', 'tp_at_least', 'has_status', 'missing_status' } },
    GEO = { targets = { 'ally_any', 'ally_lowest_hp', 'party_area', 'ally_tank', 'ally_healer', 'ally_caster', 'foe' }, conds = { 'hp_below', 'mp_below', 'tp_at_least', 'has_status', 'missing_status' } },
    NIN = { targets = { 'camp_spot', 'foe_extra_aggro', 'foe_pull_target', 'ally_tank', 'ally_healer', 'ally_caster', 'foe' }, conds = { 'hp_below', 'tp_at_least', 'missing_status' } },
    PLD = { targets = { 'ally_lowest_hp', 'foe_extra_aggro', 'foe_pull_target', 'ally_tank', 'ally_healer', 'ally_caster', 'foe' }, conds = { 'hp_below', 'tp_at_least', 'missing_status' } },
    RDM = { targets = { 'ally_any', 'ally_lowest_hp', 'ally_melee', 'camp_spot', 'foe_extra_unclaimed', 'foe_pull_target', 'ally_tank', 'ally_healer', 'ally_caster', 'foe' }, conds = { 'hp_below', 'mp_below', 'has_status', 'missing_status' } },
    RNG = { targets = { 'camp_spot', 'foe_pull_target', 'ally_tank', 'ally_healer', 'ally_caster', 'foe' }, conds = { 'hp_below', 'tp_at_least', 'missing_status' } },
    RUN = { targets = { 'ally_any', 'ally_lowest_hp', 'party_area', 'ally_tank', 'ally_healer', 'ally_caster', 'foe' }, conds = { 'hp_below', 'mp_below', 'tp_at_least', 'has_status', 'missing_status' } },
    SAM = { targets = { 'ally_tank', 'ally_healer', 'ally_caster', 'foe' }, conds = { 'tp_at_least', 'has_status' } },
    SCH = { targets = { 'ally_any', 'ally_lowest_hp', 'party_area', 'camp_spot', 'foe_extra_aggro', 'foe_pull_target', 'ally_tank', 'ally_healer', 'ally_caster', 'foe' }, conds = { 'hp_below', 'mp_below', 'has_status', 'missing_status' } },
    SMN = { targets = { 'ally_any', 'ally_lowest_hp', 'ally_melee', 'camp_spot', 'foe_extra_aggro', 'ally_tank', 'ally_healer', 'ally_caster', 'foe' }, conds = { 'hp_below', 'mp_below', 'tp_at_least', 'has_status', 'missing_status' } },
    THF = { targets = { 'ally_lowest_hp', 'ally_tank', 'ally_healer', 'ally_caster', 'foe' }, conds = { 'hp_below', 'tp_at_least', 'has_status' } },
    WAR = { targets = { 'ally_tank', 'ally_healer', 'ally_caster', 'foe' }, conds = { 'hp_below', 'tp_at_least', 'has_status', 'missing_status' } },
    WHM = { targets = { 'ally_any', 'ally_lowest_hp', 'ally_ko', 'party_area', 'foe_extra_aggro', 'ally_tank', 'ally_healer', 'ally_caster', 'foe' }, conds = { 'hp_below', 'mp_below', 'has_status', 'missing_status' } },
}

GE.THRESHOLDS = { 90, 70, 50, 30, 10 }

-- the lines of the LEFT list from a closed vocabulary:
--   spec = { targets = { { rule, label, group, selfOnly = bool } }, effects = { 'STONE' | { id = 'SLEEP_I', label = 'Sleep' }, ... },
--            conds = { hp_below = true, ... } | nil (every condition), mates = bool, extra = { { text, ... } } }
-- (a mate's list passes conds: only what that job's engine pack can run, so Save never sends a line the engine refuses)
-- Each threshold is its own ready-made line ('Ally: HP < 70%'). A line carries what applying it sets: { rule, cond = {cond, args, neg} | nil }.
-- one block per heading, in a fixed order: appended lines used to land under whatever heading came last (Foe
-- lines sat under Party). A `Foe:` line is a Foe line whatever it was filed as.
GE.GROUP_ORDER = { 'Self', 'Ally', 'Party', 'Foe', 'Camp', 'Fight' }

-- ---------------------------------------------------------------- the '<JOB> gambits' group: sub-headings by target, then by purpose
-- ('the way this is just thrown in here is bad'). The picker's lines are cut at GE.PICKER_CHARS characters (8 px each in the
-- mock font) inside a list that is never narrower than GE.COND_MIN_W: tests/ui/test_picker_order.py holds every line of every job to it.
GE.PICKER_CHARS = 40
GE.COND_MIN_W = 380
GE.TARGET_HEADINGS = { 'Self', 'Ally tank', 'Ally healer', 'Ally mage', 'Ally fighter', 'Ally', 'Ally lowest HP', 'Ally knocked out', 'Party',
                       'Party leader', 'Foe', 'Camp', 'Fight', 'Never use', 'Other' }
local HEADING_RANK = {}
for i, h in ipairs(GE.TARGET_HEADINGS) do HEADING_RANK[h] = i end
GE.HEADING_RANK = HEADING_RANK

-- the sub-heading of a line, read off the words it shows (the user sorts by what the line says)
function GE.target_heading(text)
    text = tostring(text or '')
    local p = text:match('^(.-): ') or text:gsub(':$', '')
    if type(p) ~= 'string' then p = text end
    if p == 'Self' or p:sub(1, 5) == 'Self ' or p == 'Pet' then return 'Self' end
    if p == 'Never Use' then return 'Never use' end
    if p == 'Party leader' then return 'Party leader' end
    if p == 'Party' then return 'Party' end
    if p == 'Ally tank' then return 'Ally tank' end
    if p == 'Ally healer' then return 'Ally healer' end
    if p == 'Ally mage' then return 'Ally mage' end
    if p == 'Ally fighter' or p == 'Ally tank or fighter' then return 'Ally fighter' end
    if p == 'Ally lowest HP' then return 'Ally lowest HP' end
    if p == 'Ally knocked out' or p == 'Ally just raised' then return 'Ally knocked out' end
    if p:sub(1, 4) == 'Ally' then return 'Ally' end
    if p:sub(1, 3) == 'Foe' or p == "Leader's foe" or p == 'Nearest foe' then return 'Foe' end
    if p:sub(1, 4) == 'Camp' then return 'Camp' end
    if p:sub(1, 5) == 'Fight' then return 'Fight' end
    return 'Other'
end

-- purpose: heal and cure 1, buffs songs rolls 2, status removal 3, debuffs on the foe 4, positioning and movement 5, attacks and weapon skills 6, combat state 7
local CAT_RANK = { heal = 1, item = 1, buff = 2, song = 2, pet = 2, enfeeble = 4, hate = 4, movement = 5, ws = 6, nuke = 6 }
local STATUS_WORDS = { 'status =', 'silenced', 'poisoned', 'paralyzed', 'blind', 'cursed', 'curable', 'erasable', 'Silence', 'Poison' }
function GE.purpose(line)
    local text = tostring(line.text or '')
    local best = 7
    local function one(cat)
        local r = CAT_RANK[cat or ''] or 7
        if cat == 'heal' or cat == 'item' then
            for _, w in ipairs(STATUS_WORDS) do
                if text:find(w, 1, true) then r = 3 break end
            end
        end
        if r < best then best = r end
    end
    one(line.cat)
    for cat in pairs(line.cats or {}) do one(cat) end
    return best
end

-- the lines of one job group in order: sub-heading, purpose, the job's own order (line.order). Returns the lines with sub-headings between
-- emergencies first inside a purpose: the lower the HP or MP the line waits for, the nearer the top (a knocked out ally counts as 0)
function GE.urgency(text)
    text = tostring(text or '')
    if text:find('knocked out', 1, true) or text:find("KO'd", 1, true) then return 0 end
    local n = text:match('[HM]P <=? (%d+)%%')
    return n and tonumber(n) or 1000
end

function GE.sort_job_lines(lines)
    local keyed = {}
    for i, l in ipairs(lines) do
        if not l.header then
            keyed[#keyed + 1] = { l = l, h = HEADING_RANK[GE.target_heading(l.text)] or 99, p = GE.purpose(l), u = GE.urgency(l.text), o = tonumber(l.order) or i, i = i }
        end
    end
    table.sort(keyed, function(a, b)
        if a.h ~= b.h then return a.h < b.h end
        if a.p ~= b.p then return a.p < b.p end
        if a.u ~= b.u then return a.u < b.u end
        if a.o ~= b.o then return a.o < b.o end
        return a.i < b.i
    end)
    local out, last = {}, nil
    for _, k in ipairs(keyed) do
        local heading = GE.target_heading(k.l.text)
        if heading ~= last then
            out[#out + 1] = { header = true, sub = true, text = heading }
            last = heading
        end
        out[#out + 1] = k.l
    end
    return out
end

-- the action picker's job group: by kind (spells, abilities, songs, weapon skills ...), alphabetical inside each
GE.ACTION_KINDS = { 'Spells', 'Abilities', 'Songs', 'Weapon skills', 'Items', 'Pet commands', 'Movement', 'Other' }
local MOVEMENT_TYPES = { stand = true, follow = true, engage = true, move_to = true, stand_at = true, pull_ranged = true, face = true }
local SONG_TYPES = { song = true, song_one = true, sing_song = true }
function GE.action_kind(entry)
    local a = entry and entry.action or {}
    local kind, t = entry and entry.kind, a.type
    if SONG_TYPES[t] then return 'Songs' end
    if kind == 'spell' then return 'Spells' end
    if kind == 'ja' then return 'Abilities' end
    if kind == 'ws' then return 'Weapon skills' end
    if kind == 'item' then return 'Items' end
    if kind == 'pet' then return 'Pet commands' end
    if MOVEMENT_TYPES[t] then return 'Movement' end
    return 'Other'
end
function GE.sort_job_actions(lines)
    local rank = {}
    for i, k in ipairs(GE.ACTION_KINDS) do rank[k] = i end
    local keyed = {}
    for i, l in ipairs(lines) do
        local k = GE.action_kind(l.entry)
        keyed[#keyed + 1] = { l = l, k = k, r = rank[k], n = tostring(l.text):lower(), i = i }
    end
    table.sort(keyed, function(a, b)
        if a.r ~= b.r then return a.r < b.r end
        if a.n ~= b.n then return a.n < b.n end
        return a.i < b.i
    end)
    local out, last = {}, nil
    for _, k in ipairs(keyed) do
        if k.k ~= last then
            out[#out + 1] = { header = true, sub = true, text = k.k }
            last = k.k
        end
        out[#out + 1] = k.l
    end
    return out
end

function GE.grouped(lines)
    local by, names = {}, {}
    local function bucket(name)
        if not by[name] then
            by[name] = {}
            names[#names + 1] = name
        end
        return by[name]
    end
    for _, line in ipairs(lines) do
        if not line.header then
            local name = line.group or 'Other'
            if not line.own and type(line.text) == 'string' and line.text:sub(1, 4) == 'Foe:' then name = 'Foe' end
            local list = bucket(name)
            list[#list + 1] = line
        end
    end
    local rank = {}
    for i, n in ipairs(GE.GROUP_ORDER) do rank[n] = i end
    local first = {}
    for i, n in ipairs(names) do first[n] = i end
    local function job_group(n) return n:sub(-8) == ' gambits' end
    table.sort(names, function(a, b)
        local ra, rb = rank[a] or (100 + first[a]), rank[b] or (100 + first[b])
        if job_group(a) then ra = 0 end             -- the job's own gambits first, as in the player's list
        if job_group(b) then rb = 0 end
        return ra < rb
    end)
    local out = {}
    for _, name in ipairs(names) do
        out[#out + 1] = { header = true, text = name }
        local list = by[name]
        if job_group(name) then list = GE.sort_job_lines(list) end
        for _, line in ipairs(list) do
            if not line.header then line.group = name end
            out[#out + 1] = line
        end
    end
    return out
end

function GE.cond_lines(spec)
    local out = {}
    local function add(group, text, rule, cond, help)
        out[#out + 1] = { text = text, group = group, rule = rule, cond = cond, help = help }
    end
    local seen = {}
    local function has(c) return spec.conds == nil or spec.conds[c] == true end
    for _, t in ipairs(spec.targets or {}) do
        if not seen[t.group] then
            seen[t.group] = true
            out[#out + 1] = { header = true, text = t.group }
        end
        local g, lbl = t.group, t.label
        add(g, lbl, t.rule, nil, string.format(H.COND.target_only, (t.phrase or lbl)))
        local isFoe = t.rule:sub(1, 3) == 'foe'
        if not t.noHp and has('hp_below') then
            for _, p in ipairs(GE.THRESHOLDS) do
                add(g, string.format('%s: HP < %d%%', t.short or lbl, p), t.rule, { cond = 'hp_below', args = { n = p } },
                    string.format(H.COND.hp_below, t.phrase or lbl, p))
            end
        end
        if t.rule == 'self' then
            if has('mp_below') then
                for _, p in ipairs({ 70, 50, 30 }) do
                    add(g, string.format('Self: MP < %d%%', p), 'self', { cond = 'mp_below', args = { n = p } }, string.format(H.COND.mp_below, p))
                end
            end
            if has('tp_at_least') then
                for _, v in ipairs({ 1000, 2000, 3000 }) do
                    add(g, string.format('Self: TP >= %d', v), 'self', { cond = 'tp_at_least', args = { n = v } }, string.format(H.COND.tp, v))
                end
            end
        end
        if (t.rule == 'self' or spec.mates) and not isFoe then
            for _, e in ipairs(spec.effects or {}) do
                local id, nice = e, nil
                if type(e) == 'table' then id, nice = e.id, e.label end
                nice = nice or id:gsub('_', ' '):lower():gsub('(%a)(%w*)', function(a, b) return a:upper() .. b end)
                if has('has_status') then
                    add(g, string.format('%s: status = %s', t.short or lbl, nice), t.rule, { cond = 'has_status', args = { effect = id } },
                        string.format(H.COND.has, t.phrase or lbl, nice))
                end
                if has('missing_status') then
                    add(g, string.format('%s: no %s', t.short or lbl, nice), t.rule, { cond = 'missing_status', args = { effect = id } },
                        string.format(H.COND.lacks, t.phrase or lbl, nice))
                end
            end
        end
    end
    for _, x in ipairs(spec.extra or {}) do out[#out + 1] = x end
    return GE.grouped(out)
end

-- ---------------------------------------------------------------- ui plumbing
local COL = {}
local function colors()
    local t = Ed.theme
    if COL.theme == t then return COL end
    local u = U.u32
    local foe = t.foe or { 0.80, 0.38, 0.28, 1 }
    local ally = t.ally or { 0.25, 0.42, 0.78, 1 }
    local function body(c) return { c[1] * 0.62, c[2] * 0.62, c[3] * 0.62, 1 } end
    local ns = GE.number_style(t)
    COL = {
        theme = t,
        ally = u(body(ally)), allyTop = u({ ally[1] * 0.9 + 0.1, ally[2] * 0.9 + 0.1, ally[3] * 0.9 + 0.12, 0.40 }),
        foe = u(body(foe)), foeTop = u({ foe[1] * 0.9 + 0.1, foe[2] * 0.9 + 0.1, foe[3] * 0.9 + 0.1, 0.40 }),
        off = u({ 0.20, 0.21, 0.25, 1 }), offTop = u({ 0.6, 0.6, 0.65, 0.12 }),
        outline = u({ 0.01, 0.015, 0.03, 0.97 }), gold = u(t.gold or { 0.98, 0.86, 0.45, 1 }),
        num = u({ ns[1], ns[2], ns[3], ns[4] }), numOff = u({ ns[1], ns[2], ns[3], math.max(0.30, ns[4] - 0.10) }), white = u({ 1, 1, 1, 0.95 }), dim = u({ 1, 1, 1, 0.55 }),
        divider = u({ 0.01, 0.015, 0.03, 0.55 }), dot = u({ 0.98, 0.86, 0.45, 1 }),
        slot = u({ 0.14, 0.15, 0.19, 0.70 }), slotLine = u({ 0.55, 0.58, 0.66, 0.45 }),
        panel = { 0.02, 0.025, 0.035, 0.90 }, tiers = {},
    }
    return COL
end

local function g_() return U.imgui() end

local function time_now()
    local g = g_()
    local ok, v = pcall(g.GetTime)
    if ok and type(v) == 'number' then return v end
    return os.clock()
end
GE.time = time_now

function GE.attach(editor, ui)
    Ed, U = editor, ui
end

-- the help bar line (gr_editor.lua's desc_strip reads it): the hovered thing first
local function help(text)
    if Ed and Ed.set_help and text then Ed.set_help(text) end
end
GE.help = help

local function hover() local g = g_() return g.IsItemHovered and g.IsItemHovered() == true end

local function anim_on() return S.anim ~= false and not (Ed and Ed.reduceMotion) end
function GE.set_animations(v) S.anim = v ~= false end
function GE.animations() return S.anim ~= false end

-- the bars of this list fly in (once per list / mate / first open)
local function enter(adId)
    if S.t0[adId] == nil then S.t0[adId] = time_now() end
end
function GE.replay(adId) S.t0[adId or (S.ad and S.ad.id)] = nil end

-- ---------------------------------------------------------------- the panel (the plain lists)
function GE.close_list(immediate)
    if S.open then
        S.closing = { side = S.open, at = time_now(), lines = S.lines }
        if immediate or not anim_on() then S.closing = nil end
    end
    S.open, S.lines, S.target = nil, nil, nil
end

-- open the list of `side` ('cond' | 'act') for row i (nil = a new gambit)
function GE.open_list(side, i)
    local ad = S.ad
    if not ad then return false end
    local lines = side == 'cond' and ad.cond_lines({ row = i, act = S.stage and S.stage.act }) or ad.act_lines()
    if lines and ad.pair_reason then
        local choices = {}
        for k, line in ipairs(lines) do
            local why = not line.header and ad.pair_reason(side, i, line, S.stage)
            if why then
                local copy = {}
                for key, value in pairs(line) do copy[key] = value end
                copy.blockReason = why
                choices[k] = copy
            else choices[k] = line end
        end
        lines = choices
    end
    -- a list with nothing in it still slides in (and says so): the action list always comes from the right edge
    if not lines or #lines == 0 then lines = { { header = true, text = 'Nothing to pick here yet.' } } end
    -- collapsible groups (gr_collapse.lua): S.all keeps every line, S.lines the ones of the open groups; the state is per list (ad.id)
    S.all = lines
    if Fold then lines = Fold.visible(lines, ad.id) end
    S.open, S.lines, S.target, S.openAt, S.closing = side, lines, i, time_now(), nil
    S.openFrame = S.frame or 0
    S.hand = 1
    for k, l in ipairs(lines) do
        if l.cur then S.hand = k end
    end
    if lines[S.hand] and lines[S.hand].header then S.hand = S.hand + 1 end
    S.scrollHand = true
    if i then S.sel = i end
    return true
end

-- ---------------------------------------------------------------- MOVE FIRST: the third slide, from the BOTTOM edge
-- One pick per gambit: where she stands before the action goes out. The words are the server's (gown_rows.lua R.POS_WORDS); 'same as above' copies the
-- gambit above's spot. The footer sets the timeout (seconds she may take to get there) and the tolerance (yalms inside the reach she aims for).
GE.MOVE_TITLE = 'Move first'
GE.MOVE_ORDER = { 'stay', 'follow', 'foe_back', 'foe_side', 'tank_side', 'tank_back', 'backline', 'within_reach_of_group', 'reach_of_target' }
GE.MOVE_WORDS = { stay = 'stay where she stands', follow = 'follow at a distance', foe_back = 'behind the foe', foe_side = 'beside the foe', tank_side = 'beside the tank', tank_back = 'behind the tank', backline = 'in the backline',
                  within_reach_of_group = 'within reach of the group', reach_of_target = 'within reach of the target',
                  song_back = 'in song reach of the most members, tank first' }
S.moveFoot = S.moveFoot or { timeout = 8, tolerance = 1 }      -- yalms: nil = her default follow distance (the built-in row)

-- 'Move first: behind the foe' (nil for no pos); GE.move_short is the tag the bar carries ('Move: behind foe'), small enough to leave the action its room
GE.MOVE_SHORT = { stay = 'Stay', follow = 'Follow', foe_back = 'behind foe', foe_side = 'beside foe', tank_side = 'beside tank', tank_back = 'behind tank', backline = 'backline',
                  within_reach_of_group = 'group reach', reach_of_target = 'in reach' }
-- (B4,) movement lives in the gambit: Stay and Follow are the movement itself (the same words as the server's R.posText), the other spots are 'Move first'
function GE.move_text(pos)
    if type(pos) ~= 'table' or GE.MOVE_WORDS[pos.spot] == nil then return nil end
    if pos.spot == 'stay' then return 'Stay: she stands still' end
    if pos.spot == 'follow' then return pos.yalms ~= nil and string.format('Follow at %s yd', tostring(pos.yalms)) or 'Follow at her default distance' end
    return 'Move first: ' .. GE.MOVE_WORDS[pos.spot]
end
function GE.move_short(pos)
    if type(pos) ~= 'table' or GE.MOVE_SHORT[pos.spot] == nil then return nil end
    if pos.spot == 'stay' then return 'Stay' end
    if pos.spot == 'follow' then return pos.yalms ~= nil and string.format('Follow %s yd', tostring(pos.yalms)) or 'Follow' end
    return 'Move: ' .. GE.MOVE_SHORT[pos.spot]
end

-- the built-in row: every Gambits mate is given it at take-over, and a gambit without a movement setting leaves her on it
GE.MOVE_BUILTIN = 'Built in: she follows you at her job distance (WHM, BLM 15 yd, SCH 14, RNG 12, RDM 9). A gambit without a setting leaves her on it.'

-- the lines of the list for row i: None, the spots, Same as above (only when the gambit above has one)
function GE.move_lines(i)
    local ad = S.ad
    local cur = ad and ad.move_pos and ad.move_pos(i) or nil
    -- Stationary: this gambit has no movement setting, so it does not move her (the built-in follow row still does). Stay is the explicit pick.
    local lines = { { text = GE.MOVE_BUILTIN, header = true }, { text = 'Stationary: this gambit does not move her', pos = false, cur = cur == nil } }
    for _, spot in ipairs(GE.MOVE_ORDER) do
        lines[#lines + 1] = { text = GE.move_text({ spot = spot }) or ('Move first: ' .. GE.MOVE_WORDS[spot]), spot = spot, cur = cur ~= nil and cur.spot == spot }
    end

    local above = ad and ad.move_pos and i and i > 1 and ad.move_pos(i - 1) or nil
    if above ~= nil then lines[#lines + 1] = { text = 'Same as above: ' .. (GE.move_text(above) or ''), same = above } end
    return lines
end

function GE.open_move(i)
    local ad = S.ad
    if not (ad and ad.pick_move and i) then return false end
    local cur = ad.move_pos and ad.move_pos(i) or nil
    if cur ~= nil then S.moveFoot.timeout, S.moveFoot.tolerance = cur.timeout or S.moveFoot.timeout, cur.tolerance or S.moveFoot.tolerance end
    -- the follow distance is per gambit: always re-read it, so one gambit's Follow distance never leaks into the next gambit's pick
    S.moveFoot.yalms = cur ~= nil and cur.yalms or nil
    local lines = GE.move_lines(i)
    S.open, S.lines, S.target, S.openAt, S.closing = 'move', lines, i, time_now(), nil
    S.openFrame = S.frame or 0
    S.hand = 1
    for k, l in ipairs(lines) do if l.cur then S.hand = k end end
    S.scrollHand = true
    S.sel = i
    return true
end

-- the pos a pick makes: the spot plus the footer's numbers (false = none)
local function move_pos_of(line)
    if line.pos == false then return false end
    local src = line.same or { spot = line.spot }
    local yalms = src.yalms
    if src.spot == 'follow' and not line.same then yalms = S.moveFoot.yalms end      -- Follow carries the footer's distance (nil = her default)
    return { spot = src.spot, timeout = S.moveFoot.timeout, tolerance = S.moveFoot.tolerance, reach = src.reach, yalms = yalms }
end
GE.move_pos_of = move_pos_of

local function move_hand(delta)
    local lines = S.lines
    if not lines then return end
    local n = #lines
    local k = S.hand
    for _ = 1, n do
        k = k + delta
        if k < 1 or k > n then return end
        if not lines[k].header or lines[k].fold ~= nil then S.hand = k S.scrollHand = true return end
    end
end

local function pick_line(k)
    local ad, lines = S.ad, S.lines
    local line = lines and lines[k]
    if ad and line and line.fold ~= nil then return GE.toggle_fold(k) end
    if not (ad and line) or line.header then return end
    -- a greyed line (the PC engine cannot run it) is shown with its reason and is never picked
    if line.grey then
        if ad.reject then ad.reject(line.why or line.help or 'not for your character') end
        return false
    end
    if ad.pair_reason and line.blockReason then ad.reject(line.blockReason) return false end
    local side, i = S.open, S.target
    if side == 'move' then
        ad.pick_move(i, move_pos_of(line))
        GE.close_list()
        return
    end
    if i then
        local accepted
        if side == 'cond' then accepted = ad.pick_cond(i, line) else accepted = ad.pick_act(i, line) end
        if ad.pair_reason and accepted == false then return false end
        GE.close_list()
    else
        -- a new gambit: condition and action, in either order
        S.stage = S.stage or {}
        if side == 'cond' then S.stage.cond = line else S.stage.act = line end
        GE.close_list(true)
        if S.stage.cond and S.stage.act then
            -- Both adapters rebuild their items on the next draw. A refused pair creates no selection.
            local count = #ad.items
            local id = ad.add(S.stage.cond, S.stage.act)
            if id ~= false then S.appended = { ad = ad, count = count, id = id } end
            S.stage = nil
        else
            GE.open_list(side == 'cond' and 'act' or 'cond', nil)
        end
    end
end
GE.pick_line = pick_line

-- open or close the group whose heading is line k of the open list; the hand stays on that heading
function GE.toggle_fold(k)
    local ad, line = S.ad, S.lines and S.lines[k]
    if not (Fold and ad and line and line.fold ~= nil) then return end
    Fold.toggle(ad.id, line.fold, line.foldOpen)
    S.lines = Fold.visible(S.all or S.lines, ad.id)
    for n, l in ipairs(S.lines) do if l.fold == line.fold then S.hand = n break end end
end

-- where the plain list sits: the condition list over the left column, sliding in from the LEFT edge; the action list over the right part
-- of the bars, sliding in from the RIGHT edge. e = 0 (fully outside) .. 1 (in place).
-- the geometry lives in the shared kit (xikit/xk_slide.lua), which the Gear Editor and Squads use too; the plain math stays here as the fallback
local okSlide, Slide = pcall(require, 'xikit.xk_slide')
if not okSlide or type(Slide) ~= 'table' then Slide = nil end
GE.slide = Slide
function GE.panel_geom(side, rl, rb, e, minLeft, minRight, minBottom)
    if Slide then return Slide.geom(side, rl, rb, e, minLeft, minRight, minBottom) end
    if side == 'move' then
        local x0, y0 = math.min(rl.x, rb.x), math.min(rl.y, rb.y)
        local x1, y1 = math.max(rl.x + rl.w, rb.x + rb.w), math.max(rl.y + rl.h, rb.y + rb.h)
        local h = math.min(y1 - y0, math.max(minBottom or 200, math.floor((y1 - y0) * 0.42)))
        return x0, (y1 - h) + h * (1 - e), x1 - x0, h
    end
    local x, y, w, h
    if side == 'cond' then
        x, y, w, h = rl.x, rl.y, math.max(rl.w, minLeft or 250), rl.h
        x = x - w * (1 - e)
    else
        w = math.min(rb.w, math.max(minRight or 300, math.floor(rb.w * 0.46)))
        x, y, h = rb.x + rb.w - w, rb.y, rb.h
        x = x + w * (1 - e)
    end
    return x, y, w, h
end

-- the per-line slide: 20 ms stagger for the first 10 lines, 140 ms each
GE.COND_TITLE, GE.ACT_TITLE = 'Choose a target and condition', 'Choose an action'
GE.PANEL_DUR = 0.18   -- seconds, ease-out
GE.LINE_STAGGER, GE.LINE_FIRST, GE.LINE_DUR = 0.02, 10, 0.14
function GE.line_progress(k, since)
    if k > GE.LINE_FIRST then return GE.ease(GE.clamp((since - GE.LINE_STAGGER * GE.LINE_FIRST) / GE.LINE_DUR, 0, 1)) end
    return GE.ease(GE.clamp((since - GE.LINE_STAGGER * (k - 1)) / GE.LINE_DUR, 0, 1))
end

-- ---- the frame: the Gambits window's position and focus, read once per frame (gr_editor.lua's draw_ffxii_screen calls begin_frame
-- first). The list rects are stored RELATIVE to the window and stamped with the frame they were laid out in, so a rect from another
-- tab, another mate or an earlier frame is never used, and a moved window never leaves the list behind (the action list
-- was drawn from the window top, over the PC header, and followed the window instead of sitting over the bars).
local function xy(a, b)
    if type(a) == 'table' then return tonumber(a[1] or a.x) or 0, tonumber(a[2] or a.y) or 0 end
    return tonumber(a) or 0, tonumber(b) or 0
end

function GE.rel_rect(x, y, w, h)
    return { rx = x - S.win.x, ry = y - S.win.y, w = w, h = h, fid = S.fid }
end

-- the rect in screen coordinates for THIS frame's window position; nil when it was not laid out this frame
function GE.live_rect(r)
    if not r or r.fid ~= S.fid then return nil end
    return { x = r.rx + S.win.x, y = r.ry + S.win.y, w = r.w, h = r.h }
end

function GE.begin_frame()
    local g = g_()
    S.fid = S.fid + 1
    local prev = S.win
    local wx, wy, ww, wh = 0, 0, 0, 0
    pcall(function() if g.GetWindowPos then wx, wy = xy(g.GetWindowPos()) end end)
    pcall(function() if g.GetWindowSize then ww, wh = xy(g.GetWindowSize()) end end)
    S.win = { x = wx, y = wy, w = ww, h = wh }
    local focused = true
    pcall(function()
        if g.IsWindowFocused then focused = g.IsWindowFocused(rawget(_G, 'ImGuiFocusedFlags_RootAndChildWindows') or 3) == true end
    end)
    S.focused = focused
    if S.drag and (not focused or S.drag.fid ~= S.fid - 1 or wx ~= prev.x or wy ~= prev.y or ww ~= prev.w or wh ~= prev.h) then S.drag = nil end
    if S.open then
        -- the window is being dragged or resized, another window took the focus: the list closes
        local moved = math.abs(wx - prev.x) > 0.5 or math.abs(wy - prev.y) > 0.5
        local sized = prev.w > 0 and (math.abs(ww - prev.w) > 0.5 or math.abs(wh - prev.h) > 0.5)
        local grace = (time_now() - (S.openAt or 0)) > 0.15
        if moved or sized or (not focused and grace) then GE.close_list(true) end
    end
end

-- the small footer of the Move first list: timeout (1 to 30 s) and tolerance (0 to 5 yalms), each with - and +; a change is applied at once to a gambit
-- that already has a spot, and is what the next pick uses
GE.FOOT_STEPS = { timeout = { 1, 30, 1 }, tolerance = { 0, 5, 0.5 }, yalms = { 0.5, 20, 0.5 } }
GE.FOOT_YALMS_START = 6
function GE.foot_step(key, dir)
    local st = GE.FOOT_STEPS[key]
    local v
    if key == 'yalms' then
        -- the follow distance: nil is her default (the built-in row); + starts at 6 yd, - below 0.5 goes back to the default
        if S.moveFoot.yalms == nil then v = dir > 0 and GE.FOOT_YALMS_START or nil
        else
            v = S.moveFoot.yalms + dir * st[3]
            if v < st[1] then v = nil elseif v > st[2] then v = st[2] end
        end
    else
        v = math.max(st[1], math.min(st[2], (S.moveFoot[key] or 0) + dir * st[3]))
    end
    S.moveFoot[key] = v
    local ad, i = S.ad, S.target
    local cur = ad and ad.move_pos and i and ad.move_pos(i) or nil
    if cur ~= nil and ad.pick_move then
        local yalms = cur.yalms
        if cur.spot == 'follow' then yalms = S.moveFoot.yalms end
        ad.pick_move(i, { spot = cur.spot, timeout = S.moveFoot.timeout, tolerance = S.moveFoot.tolerance, reach = cur.reach, yalms = yalms })
    end
    return v
end

-- the footer's label for one field (the Follow distance reads 'her default' while it is unset)
function GE.foot_label(key)
    if key == 'yalms' then return 'Follow distance ' .. (S.moveFoot.yalms ~= nil and string.format('%.1f yd', S.moveFoot.yalms) or 'her default') end
    return (key == 'timeout' and 'Timeout ' or 'Tolerance ') .. string.format(key == 'timeout' and '%d s' or '%.1f yd', S.moveFoot[key])
end

function GE.move_footer(w, rowH)
    local g = g_()
    g.Separator()
    local p = U.screen_pos()
    local x = p[1] + U.s(10)
    for _, key in ipairs({ 'yalms', 'timeout', 'tolerance' }) do
        local label = GE.foot_label(key)
        U.otext(x, p[2] + U.s(4), label, Ed.theme.secondary)
        x = x + U.text_w(label) + U.s(8)
        for _, b in ipairs({ { '-', -1 }, { '+', 1 } }) do
            g.SetCursorScreenPos({ x, p[2] })
            if g.InvisibleButton('##ge-foot-' .. key .. b[1], { U.s(22), rowH }) then S.footStep = { key, b[2] } end
            U.otext(x + U.s(7), p[2] + U.s(4), b[1], hover() and Ed.theme.text or Ed.theme.gold)
            x = x + U.s(24)
        end

        x = x + U.s(16)
    end

    g.SetCursorScreenPos({ p[1], p[2] + rowH })
    if S.footStep then local k = S.footStep S.footStep = nil GE.foot_step(k[1], k[2]) end
end

-- drawn from gr_editor.lua after both panes: the lists over the left column / the right part of the bars
function GE.panel_pass()
    local ad = S.ad
    if not (ad and Ed) then return end
    if S.passFid == S.fid and S.fid > 0 then return end   -- once per frame (the Player view called it twice)
    S.passFid = S.fid
    -- the gambit bars were not drawn this frame (another tab, another screen): the list closes with them
    if S.open and S.drawFid ~= S.fid then GE.close_list(true) end
    local g = g_()
    local side, lines, at, closing = S.open, S.lines, S.openAt, false
    local e
    local dur = GE.PANEL_DUR
    if not side and S.closing then
        side, lines, at = S.closing.side, S.closing.lines, S.closing.at
        local k = (time_now() - at) / dur
        if k >= 1 then S.closing = nil return end
        e, closing = 1 - GE.ease(k), true
    elseif side then
        e = anim_on() and GE.ease((time_now() - at) / dur) or 1
    else
        return
    end
    local rl, rb = GE.live_rect(S.rectLeft), GE.live_rect(S.rectBars)
    if side == 'move' then
        if not (rl and rb) then return end
    elseif (side == 'cond' and not rl) or (side ~= 'cond' and not rb) then return end
    local x, y, w, h = GE.panel_geom(side, rl or rb, rb or rl, e, U.s(GE.COND_MIN_W), U.s(300), U.s(190))
    -- the rect the list ends in: it never leaves it (clipped while it slides)
    local home = side == 'cond' and rl or rb
    if side == 'move' then
        local x0, y0 = math.min(rl.x, rb.x), math.min(rl.y, rb.y)
        home = { x = x0, y = y0, w = math.max(rl.x + rl.w, rb.x + rb.w) - x0, h = math.max(rl.y + rl.h, rb.y + rb.h) - y0 }
    end
    S.panelDbg = S.panelDbg or {}
    S.panelDbg.side, S.panelDbg.x, S.panelDbg.y, S.panelDbg.w, S.panelDbg.e, S.panelDbg.closing = side, x, y, w, e, closing
    S.panelDbg.inX = (side == 'cond' or side == 'move') and (rl and rl.x or x) or (rb.x + rb.w - w)
    S.panelDbg.leftEdge, S.panelDbg.rightEdge = rl and rl.x or 0, rb and (rb.x + rb.w) or 0
    local c = colors()
    local sx, sy = xy(g.GetCursorScreenPos())
    local clipped = false
    if e < 1 and g.PushClipRect and g.PopClipRect then
        clipped = pcall(g.PushClipRect, { home.x, home.y }, { home.x + home.w, home.y + home.h }, true)
    end
    g.SetCursorScreenPos({ x, y })
    -- OPAQUE (full alpha): nothing of the column / bars underneath may show through the list
    local base = Ed.theme.window or Ed.theme.panel or c.panel
    local bg = { base[1], base[2], base[3], 1 }
    local ok, err = pcall(function()
        Ed.with_colors({ { 'ImGuiCol_ChildBg', bg }, { 'ImGuiCol_Border', Ed.theme.border } }, function()
            U.child('##ge-panel-' .. side, { w, h }, function()
                local lh = g.GetTextLineHeight and g.GetTextLineHeight() or U.s(16)
                local rowH = lh + U.s(8)
                local t = time_now()
                local pos0 = U.screen_pos()
                -- the small header line and the close X
                do
                    local hp = U.screen_pos()
                    local title = side == 'cond' and GE.COND_TITLE or (side == 'move' and GE.MOVE_TITLE or GE.ACT_TITLE)
                    -- which gambit this list is for: '#18  Choose an action'
                    if tonumber(S.sel) then title = '#' .. tostring(S.sel) .. '  ' .. title end
                    U.otext(hp[1] + U.s(10), hp[2] + U.s(4), title, Ed.theme.gold)
                    g.SetCursorScreenPos({ hp[1] + w - U.s(34), hp[2] })
                    local xhit = g.InvisibleButton('##ge-panel-close', { U.s(26), rowH })
                    local xcol = hover() and Ed.theme.text or Ed.theme.secondary
                    if hover() then help('Close this list (Esc)') end
                    U.otext(hp[1] + w - U.s(26), hp[2] + U.s(4), 'x', xcol)
                    if xhit and not closing then S.clickClose = true end
                    g.SetCursorScreenPos({ hp[1], hp[2] + rowH })
                    g.Separator()
                end
                for k, line in ipairs(lines) do
                    local p = U.screen_pos()
                    local px, py = p[1], p[2]
                    if line.fold ~= nil and Fold then
                        -- a job group heading: click to open or close it
                        g.SetCursorScreenPos({ px, py })
                        local hit = g.InvisibleButton('##ge-fold-' .. side .. '-' .. k, { w - U.s(16), rowH })
                        if hover() then help((line.help or line.text) .. (line.open and '  (click to close)' or '  (click to open)')) end
                        U.otext(px + U.s(10), py + U.s(4), Fold.label(line), line.open and Ed.theme.gold or Ed.theme.secondary)
                        if hit and not closing then S.clickLine = k end
                    elseif line.header then
                        U.otext(px + U.s(line.sub and 26 or 10), py + U.s(4), line.text, line.sub and Ed.theme.secondary or Ed.theme.muted)
                        g.Dummy({ 1, rowH })
                    else
                        local fly = 0
                        if anim_on() and not closing and side ~= 'move' then
                            fly = (1 - GE.line_progress(k, t - at)) * U.s(40) * (side == 'cond' and -1 or 1)
                        end
                        g.SetCursorScreenPos({ px, py })
                        local clicked = g.InvisibleButton('##ge-line-' .. side .. '-' .. k, { w - U.s(16), rowH })
                        if hover() then
                            S.hand = k
                            help(line.blockReason or line.help or line.text)
                        end
                        local isHand = (S.hand == k)
                        local col = (line.blockReason or line.grey) and Ed.theme.muted or (line.cur and Ed.theme.gold or (isHand and Ed.theme.text or Ed.theme.secondary))
                        if isHand then U.hand(px + U.s(4), py + (rowH - rowH * 0.9) / 2, rowH * 0.9) end
                        U.otext(px + U.s(30) + fly, py + U.s(4), U.fit_px(line.text, w - U.s(50)), col)
                        if isHand and S.scrollHand and g.SetScrollHereY then
                            pcall(g.SetScrollHereY, 0.5)
                            S.scrollHand = false
                        end
                        if clicked and not closing then S.clickLine = k end
                    end
                end
                if side == 'move' and not closing then GE.move_footer(w, rowH) end
                if pos0 then g.Dummy({ 1, U.s(4) }) end
            end)
        end)
    end)
    g.SetCursorScreenPos({ sx, sy })
    if clipped then pcall(g.PopClipRect) end
    if not ok then error(err, 0) end
    S.panelRect = { x = x, y = y, w = w, h = h }
    -- a left click anywhere outside the open list closes it (clicking away left it open). The click that opened
    -- it is ignored (a short grace after opening), and so is a click on a line inside it.
    if not closing and side and g.IsMouseClicked and g.IsMouseClicked(0) and (time_now() - (at or 0)) > 0.15 then
        local m = g.GetMousePos and { g.GetMousePos() } or nil
        local mx, my = m and (type(m[1]) == 'table' and (m[1][1] or m[1].x) or m[1]), m and (type(m[1]) == 'table' and (m[1][2] or m[1].y) or m[2])
        if tonumber(mx) and tonumber(my) and not (mx >= x and mx <= x + w and my >= y and my <= y + h) then
            S.clickClose = true
        end
    end
    if S.clickClose then
        S.clickClose = nil
        GE.close_list()
        return
    end
    -- a click outside the list closes it (not in the frame that opened it: that click is the one that opened it)
    if S.open and not closing and S.frame and S.openFrame and S.frame > S.openFrame and e >= 1 then
        local clicked = false
        pcall(function() clicked = g.IsMouseClicked and g.IsMouseClicked(0) == true end)
        if clicked then
            local mp = g.GetMousePos and g.GetMousePos()
            local mx, my = type(mp) == 'table' and (mp[1] or mp.x), type(mp) == 'table' and (mp[2] or mp.y)
            if mx and my and not (mx >= x and mx <= x + w and my >= y and my <= y + h) and not S.clickLine then
                GE.close_list()
                return
            end
        end
    end
    if S.clickLine then
        local k = S.clickLine
        S.clickLine = nil
        pick_line(k)
    end
end

-- true while the condition list covers the left column: the column draws nothing of its own then
function GE.left_hidden() return S.open == 'cond' end

function GE.mark_left(x, y, w, h) S.rectLeft = GE.rel_rect(x, y, w, h) end

-- ---------------------------------------------------------------- keys (gr_editor.lua's key event)
local VK = { ESC = 0x1B, ENTER = 0x0D, DEL = 0x2E, M = 0x4D, S = 0x53, UP = 0x26, DOWN = 0x28, CTRL = 0x11 }
function GE.wants_keys() return S.ad ~= nil and S.activeAt ~= nil and (time_now() - S.activeAt) < 1 end

-- returns true when the key was taken (the caller blocks it from the game)
function GE.on_key(vk, down, ctrl)
    if vk == VK.CTRL then S.ctrl = down return false end
    if not down or not GE.wants_keys() then return false end
    if S.guard then
        if vk == VK.ESC then S.pend.esc = true end
        return vk == VK.ESC or vk == VK.ENTER or vk == VK.UP or vk == VK.DOWN or vk == VK.M or vk == VK.DEL or vk == VK.S
    end
    if S.drag then
        if vk == VK.ESC then S.drag = nil return true end
        return vk == VK.ENTER or vk == VK.UP or vk == VK.DOWN or vk == VK.M or vk == VK.DEL or vk == VK.S
    end
    ctrl = ctrl or S.ctrl
    if ctrl and vk == VK.S then S.pend.save = true return true end
    if vk == VK.ESC then
        if S.open or S.moving or S.stage or S.guard then S.pend.esc = true return true end
        return false
    end
    if ctrl and (vk == VK.UP or vk == VK.DOWN) then S.pend.ctrlMove = vk == VK.DOWN and 1 or -1 return true end
    if S.open then
        if vk == VK.ENTER then S.pend.enter = true return true end
        if vk == VK.UP then move_hand(-1) return true end
        if vk == VK.DOWN then move_hand(1) return true end
        return false
    end
    if vk == VK.ENTER and S.moving then S.pend.enter = true return true end
    if vk == VK.DEL then S.pend.del = true return true end
    if vk == VK.M then S.pend.moveToggle = true return true end
    return false
end

-- ---------------------------------------------------------------- the actions of the toolbar
local function changes(ad) local ok, n = pcall(ad.changes) return ok and tonumber(n) or 0 end

function GE.save()
    local ad = S.ad
    if not ad then return false end
    if changes(ad) == 0 then return false end
    if not ad.save() then return false end
    S.stage, S.deleteAsk = nil, nil
    if S.guard then
        local chip = ad.save_chip and ad.save_chip()
        if chip == 'pending' then
            S.guardSaving = true
        elseif chip == 'error' then
            return false
        else
            local fn = S.guard
            S.guard, S.guardSaving = nil, nil
            fn()
        end
    end
    return true
end

function GE.discard()
    local ad = S.ad
    if not ad then return end
    if ad.discard then ad.discard() end
    S.stage, S.moving, S.selectedRow, S.deleteAsk = nil, nil, nil, nil
    GE.close_list(true)
end

function GE.begin_move()
    local ad = S.ad
    if not ad or S.moving then return end
    local it = ad.items[S.sel]
    if not it then return end
    S.moving = { snap = ad.snapshot and ad.snapshot() or nil, id = it.id }
end
function GE.drop_move() S.moving = nil end
function GE.cancel_move()
    if S.moving and S.moving.snap and S.ad and S.ad.restore_snapshot then S.ad.restore_snapshot(S.moving.snap) end
    S.moving = nil
end
local function move_row(dir)
    local ad = S.ad
    if not ad or not ad.items[S.sel] then return end
    if ad.delete_scope then
        local scope, lane, writable = ad.delete_scope()
        local s = S.selectedRow
        if not scope or writable == false or (s and (s.ad ~= ad or s.scope ~= scope or s.lane ~= lane)) then return end
    end
    local to = ad.move(S.sel, dir)
    if to then S.sel = to end
end

-- asks Save / Discard when there are unsaved changes, then runs fn. Returns true when it deferred (the caller must not go on).
function GE.list_busy()
    if S.guard or S.moving or S.open or (S.stage and (S.stage.cond or S.stage.act)) then
        if Ed.say then Ed.say('Finish or cancel the current edit before changing lists.', 'warn') end
        return true
    end
    return false
end

function GE.guard(fn)
    local ad = S.ad
    if S.guard then return true end -- keep the first requested action
    if ad and (changes(ad) > 0 or S.open or S.stage or S.moving or S.drag) then
        S.guard, S.guardError, S.guardSaving = fn, nil, nil
        return true
    end
    return false
end
function GE.dirty() return S.ad ~= nil and changes(S.ad) > 0 end

-- Numeric indices are drawing positions, never identities for destructive actions.
local function same_scope(ad)
    if not (ad and ad.delete_scope) then return nil end
    return ad.delete_scope()
end

local function highlight(ad,i)
    local it = ad.items[i]
    local scope, lane = same_scope(ad)
    S.sel, S.deleteAsk = i, nil
    S.selectedRow = it and scope and { id=it.id, ad=ad, scope=scope, lane=lane } or nil
end

local function selected_row(ad)
    local s = S.selectedRow
    local scope, lane = same_scope(ad)
    if not (s and s.ad==ad and s.scope==scope and s.lane==lane) then return end
    for i, it in ipairs(ad.items) do
        if it.id==s.id then return it, i end
    end
end

-- Scroll-independent controls for the highlighted gambit, never an implicit row 1.
local function can_step(ad, i, dir)
    if not i or S.drag or S.open or S.stage or S.guard or S.moving or S.deleteAsk then return false end
    local scope, _, writable = same_scope(ad)
    local a, b = ad.items[i], ad.items[i + dir]
    if not scope or writable == false or not a or not b or a.pending or b.pending then return false end
    return not (ad.mate and Ed.move_only and Ed.move_only(ad.mate))
end

local function step_selected(ad, dir)
    local _, i = selected_row(ad)
    if not can_step(ad, i, dir) then return end
    S.sel = i
    move_row(dir) -- same actor draft as the row arrows; Save remains explicit
end

local function ask_delete(ad)
    local it, i = selected_row(ad)
    if it and it.canClear and not (S.open or S.guard or S.moving or S.stage) then
        local scope, lane = same_scope(ad)
        S.deleteAsk = { selected=S.selectedRow, i=i, scope=scope, lane=lane, record=it.deleteRecord, text=it.act or it.id }
    end
end

local function process_pending()
    local p, ad = S.pend, S.ad
    if p.esc then
        p.esc = nil
        if S.deleteAsk then S.deleteAsk = nil
        elseif S.guard then S.guard, S.guardSaving, S.guardError = nil, nil, nil
        elseif S.open then GE.close_list()
        elseif S.moving then GE.cancel_move()
        elseif S.stage then S.stage = nil end
    end
    if p.save then p.save = nil GE.save() end
    if p.enter then
        p.enter = nil
        if S.open then pick_line(S.hand) elseif S.moving then GE.drop_move() end
    end
    if p.ctrlMove then local d = p.ctrlMove p.ctrlMove = nil move_row(d) end
    if p.moveToggle then
        p.moveToggle = nil
        if S.moving then GE.drop_move() else GE.begin_move() end
    end
    if p.del then
        p.del = nil
        ask_delete(ad)
    end
end

-- ---------------------------------------------------------------- drawing
local function gold_button(label, w, enabled)
    local g = g_()
    local t = Ed.theme
    local list
    if enabled then
        list = { { 'ImGuiCol_Button', t.goGold or { 0.86, 0.68, 0.18, 1 } }, { 'ImGuiCol_ButtonHovered', { 0.98, 0.80, 0.30, 1 } },
                 { 'ImGuiCol_ButtonActive', { 0.80, 0.60, 0.12, 1 } }, { 'ImGuiCol_Text', t.goText or { 0.12, 0.08, 0.02, 1 } } }
    else
        list = { { 'ImGuiCol_Button', { 0.22, 0.22, 0.26, 1 } }, { 'ImGuiCol_ButtonHovered', { 0.22, 0.22, 0.26, 1 } },
                 { 'ImGuiCol_ButtonActive', { 0.22, 0.22, 0.26, 1 } }, { 'ImGuiCol_Text', { 0.55, 0.55, 0.60, 1 } } }
    end
    local hit = false
    Ed.with_colors(list, function() hit = g.Button(label, { w, 0 }) end)
    return hit
end

-- (the row editor's buttons are the same height as the header and tab buttons: the frame height, 0; and the same 6 px between them)
local function plain_button(label, w, on)
    local g = g_()
    local list = on and { { 'ImGuiCol_Button', Ed.theme.tabSel } } or {}
    local hit = false
    Ed.with_colors(list, function() hit = g.Button(label, { w, 0 }) end)
    return hit
end

-- the tier dot legend ('?' on the toolbar): { { tier, label, color, text }, ... }
GE.TIER_ORDER = { 'Beginner', 'Intermediate', 'Advanced' }
local TIER_TEXT = { Beginner = 'in every list: Starter, Standard and Full', Intermediate = 'in the Standard and Full lists',
                    Advanced = 'only in the Full list' }
function GE.tier_legend()
    local out = {}
    local Rv = Ed and Ed.Rv
    for _, tn in ipairs(GE.TIER_ORDER) do
        local label = (Rv and Rv.tier_label and Rv.tier_label(tn)) or tn
        local col = (Ed and Ed.TIER_TINT and Ed.TIER_TINT[tn]) or (Ed and Ed.theme and Ed.theme.ally) or { 0.3, 0.5, 0.8, 1 }
        out[#out + 1] = { tier = tn, label = label, color = col, text = label .. ': ' .. TIER_TEXT[tn] }
    end
    return out
end

local function tier_tooltip()
    local g = g_()
    local legend = GE.tier_legend()
    if g.BeginTooltip then
        g.BeginTooltip()
        pcall(function()
            U.colored(Ed.theme.gold, 'The dot at the end of a gambit')
            for _, e in ipairs(legend) do
                local p = U.screen_pos()
                local x, y, sz = p[1], p[2], U.s(10)
                pcall(function()
                    g.GetWindowDrawList():AddCircleFilled({ x + sz * 0.6, y + U.s(8) }, sz * 0.5, U.u32(e.color), 12)
                end)
                g.Dummy({ sz + U.s(6), U.s(14) })
                U.same(U.s(2))
                U.colored(Ed.theme.text, e.text)
            end
        end)
        g.EndTooltip()
    elseif g.SetTooltip then
        local o = { 'The dot at the end of a gambit:' }
        for _, e in ipairs(legend) do o[#o + 1] = e.text end
        g.SetTooltip(table.concat(o, '\n'))
    end
end
GE.tier_tooltip = tier_tooltip

-- a button as wide as its text needs (plus padding), never narrower than `min` px: a fixed width cut 'Delete Row' to 'Delete Rov' in the game's font
local function fit_w(label, min)
    return math.max(U.s(min), math.ceil(U.text_w((tostring(label):gsub('##.*', '')))) + U.s(24))
end

local function toolbar(ad)
    local g = g_()
    local t = Ed.theme
    local n = changes(ad)
    local label = n > 0 and string.format('Save (%d change%s)##ge-save', n, n == 1 and '' or 's') or 'Save##ge-save'
    local w = math.max(U.s(110), U.text_w(label:gsub('##.*', '')) + U.s(34))
    if gold_button(label, w, n > 0) then
        if n > 0 then GE.save() elseif Ed.say then Ed.say('Nothing to save: no gambit has changed.', 'warn') end   -- an answer in the frame of every press
    end
    if hover() then help(n > 0 and H.fmt(n == 1 and 'save' or 'save_n', n) or H.T.save_none) end
    if n > 0 then
        U.same(U.s(6))
        if plain_button('Discard##ge-discard', fit_w('Discard', 76)) then GE.discard() end
        if hover() then help(H.T.discard) end
    end
    U.same(U.s(6))
    local chosen = selected_row(ad)
    if gold_button('Delete Row##ge-delete-row', fit_w('Delete Row', 105), chosen and chosen.canClear) then
        ask_delete(ad)
        if not S.deleteAsk and Ed.say then Ed.say('Select a removable row by clicking its number first.', 'warn') end
    end
    if hover() then help('Delete the selected custom row. Shipped and shared rules are protected.') end
    U.same(U.s(6))
    -- Row switches and up/down arrows act directly. Keyboard reordering is unchanged.
    if plain_button('More##ge-more', fit_w('More', 70)) then if g.OpenPopup then g.OpenPopup('##ge-moremenu') end end
    if hover() then help(H.T.more) end
    U.same(U.s(6))
    plain_button('?##ge-tierhelp', math.max(U.s(30), math.ceil(U.text_w('?')) + U.s(24)))
    if hover() then
        help(H.T.tier_help)
        S.tierHelpShown = time_now()
        pcall(tier_tooltip)
    end
    if g.BeginPopup and g.BeginPopup('##ge-moremenu') then
        local ok, err = pcall(function()
            -- Movement is a mate filter, not row reordering. Keep its count under More.
            if ad.view_chip then ad.view_chip(help) end
            if ad.more then ad.more(help) end
            local box = { S.anim ~= false }
            if g.Checkbox('Animations##ge-anim', box) then S.anim = box[1] end
            if hover() then help(H.T.more_anim) end
            if Ed.density_picker then pcall(Ed.density_picker, '##ge-density') end
            if hover() then help(H.T.more_spacing) end
        end)
        g.EndPopup()
        if not ok then error(err, 0) end
    end
    if g.BeginPopup and g.BeginPopup('##ge-ctx') then
        local it = ad.items[S.sel]
        local ok, err = pcall(function()
            if it and it.canClear and g.Selectable('Delete this row##ge-ctx-clear') then ask_delete(ad) end
            if it and it.canRestore and g.Selectable('Restore this gambit##ge-ctx-restore') then ad.restore(S.sel) end
            if it and not it.soon and g.Selectable((it.on and 'Switch off' or 'Switch on') .. '##ge-ctx-toggle') then ad.toggle(S.sel) end
            if it and ad.pick_move and g.Selectable('Move first...##ge-ctx-move') then GE.open_move(S.sel) end
        end)
        g.EndPopup()
        if not ok then error(err, 0) end
    end
    local ask = S.deleteAsk
    if ask then
        local current, i = selected_row(ad)
        local scope, lane = same_scope(ad)
        if not (current and current.canClear and ask.selected==S.selectedRow and ask.i==i
            and ask.scope==scope and ask.lane==lane and ask.record==current.deleteRecord) then
            S.deleteAsk = nil
        else
            U.wrapped(t.gold, 'Delete row ' .. tostring(i) .. ': ' .. tostring(ask.text) .. '? Save keeps the change.')
            if plain_button('Cancel##ge-delete-cancel', fit_w('Cancel', 75)) then S.deleteAsk = nil end
            U.same(U.s(6))
            if plain_button('Confirm Delete##ge-delete-confirm', fit_w('Confirm Delete', 120)) and S.deleteAsk==ask then
                S.deleteAsk, S.selectedRow = nil, nil
                ad.clear(i)
            end
        end
    end
    -- the state chip: 'Saved rev N, HH:MM' (on a line of its own when the window is too narrow for it beside the buttons)
    local text = ad.saved_text and ad.saved_text() or nil
    local chipW = U.text_w(text or 'Not saved yet') + U.s(14)
    if Ed.same_if_fits then Ed.same_if_fits(chipW) else U.same(U.s(14)) end   -- the longest text ('... not applied yet') goes on its own line when it does not fit
    if text then U.colored(t.secondary, text) else U.colored(t.muted, 'Not saved yet') end
    if hover() then help(text and H.T.state_chip or H.T.state_chip_none) end
    local chip = ad.save_chip and ad.save_chip()   -- [Pending] / [Saved] / [Error] right behind it, in the frame of the press
    if chip then
        U.same(U.s(8))
        Ed.kit.rows.chip(U, t, chip)
    end

    -- Block underlying clicks while an editor exit or list switch is unresolved.
    local title = 'Unsaved Gambit Changes##ge-guard'
    local modal = g.OpenPopup and g.BeginPopupModal and g.EndPopup and g.CloseCurrentPopup
    if S.guard and modal then g.OpenPopup(title) end
    local began = modal and g.BeginPopupModal(title, nil, rawget(_G,'ImGuiWindowFlags_AlwaysAutoResize') or 64)
    if (began or (S.guard and not modal)) then
        local fn
        if not S.guard then
            if began then g.CloseCurrentPopup() end
        else
            local guardChip = ad.save_chip and ad.save_chip()
            if S.guardSaving and guardChip == 'saved' then
                fn = S.guard
                S.guard, S.guardSaving = nil, nil
            elseif S.guardSaving and guardChip == 'error' then
                S.guardSaving, S.guardError = nil, 'The server did not confirm the change. Your list did not switch.'
            end
            if S.guard then
                U.colored(t.gold, 'Save your changes before leaving this list?')
                local unfinished = S.open or S.stage or S.moving or S.drag
                if S.guardSaving then
                    U.colored(t.secondary, 'Waiting for the server to confirm the save...')
                elseif unfinished then
                    U.colored(t.secondary, 'Finish the current row before saving, or discard the edit.')
                elseif S.guardError then
                    U.colored(t.secondary, S.guardError)
                end
                local canSave = not unfinished and not S.guardSaving and changes(ad) > 0
                if gold_button('Save##ge-guard-save', U.s(92), canSave) and canSave then
                    -- Defer UI navigation until after EndPopup to preserve the ImGui stack.
                    local pending = S.guard
                    S.guard = nil
                    local ok = GE.save()
                    chip = ad.save_chip and ad.save_chip()
                    if ok and chip ~= 'pending' and chip ~= 'error' then fn = pending
                    else
                        S.guard = pending
                        S.guardSaving = ok and chip == 'pending' or nil
                        S.guardError = not S.guardSaving and 'Save did not complete. Your list did not switch.' or nil
                    end
                end
                U.same(U.s(8))
                if plain_button('Discard##ge-guard-discard', U.s(92)) and not S.guardSaving and S.guard then
                    fn = S.guard
                    GE.discard()
                    S.drag, S.guard, S.guardError = nil, nil, nil
                end
                U.same(U.s(8))
                if plain_button('Keep Editing##ge-guard-cancel', U.s(115)) then
                    S.guard, S.guardSaving, S.guardError = nil, nil, nil
                end
            end
            if began and not S.guard then g.CloseCurrentPopup() end
        end
        if began then g.EndPopup() end
        if fn then fn() end
    end
end

local function header(ad)
    local t = Ed.theme
    local g = g_()
    local p = U.screen_pos()
    local sx, sy = p[1], p[2]
    local lh = g.GetTextLineHeight and g.GetTextLineHeight() or U.s(16)
    local b = lh * 1.3
    local c = colors()
    pcall(function()
        local draw = g.GetWindowDrawList()
        draw:AddRectFilled({ sx + U.s(4), sy + U.s(2) }, { sx + U.s(4) + b, sy + U.s(2) + b }, c.gold, U.s(4))
        draw:AddText({ sx + U.s(4) + b * 0.28, sy + U.s(2) + (b - lh) / 2 }, U.u32({ 0.15, 0.1, 0.02, 1 }), 'G')
    end)
    local state = ad.state_text and ad.state_text() or nil
    U.otext(sx + U.s(12) + b, sy + U.s(2) + (b - lh) / 2, ad.name or '', t.text)
    if state then
        U.otext(sx + U.s(24) + b + U.text_w(ad.name or ''), sy + U.s(2) + (b - lh) / 2, state.text, state.color or t.secondary)
    end
    g.Dummy({ 1, b + U.s(6) })
end

-- one small filled triangle (up / down / right); the vertex tables are reused (nothing is made per frame)
local TA, TB, TC = { 0, 0 }, { 0, 0 }, { 0, 0 }
local function tri(draw, kind, cx, cy, r, col)
    if kind == 'up' then
        TA[1], TA[2], TB[1], TB[2], TC[1], TC[2] = cx - r, cy + r * 0.7, cx + r, cy + r * 0.7, cx, cy - r * 0.8
    elseif kind == 'down' then
        TA[1], TA[2], TB[1], TB[2], TC[1], TC[2] = cx - r, cy - r * 0.7, cx + r, cy - r * 0.7, cx, cy + r * 0.8
    else
        TA[1], TA[2], TB[1], TB[2], TC[1], TC[2] = cx - r * 0.6, cy - r, cx - r * 0.6, cy + r, cx + r * 0.9, cy
    end
    draw:AddTriangleFilled(TA, TB, TC, col)
end

-- the zone labels are made once per row number
local LBL = {}
local function labels(i)
    local l = LBL[i]
    if not l then
        l = { select = '##ge-select-' .. i, on = '##ge-on-' .. i, cond = '##ge-cond-' .. i, act = '##ge-act-' .. i, tier = '##ge-tier-' .. i, up = '##ge-up-' .. i, dn = '##ge-dn-' .. i,
              num = tostring(i) }
        LBL[i] = l
    end
    return l
end

local PA, PB, PC, PD = { 0, 0 }, { 0, 0 }, { 0, 0 }, { 0, 0 }
local function v2(t, x, y) t[1], t[2] = x, y return t end

-- the bar itself (called through pcall: a draw failure never reaches the window)
local function paint_bar(g, c, it, i, bx, y, barW, h, split, selected, off, lh, lblNum)
    local draw = g.GetWindowDrawList()
    local body = (off or it.grey) and c.off or (it.foe and c.foe or c.ally)
    local top = (off or it.grey) and c.offTop or (it.foe and c.foeTop or c.allyTop)
    draw:AddRectFilled(v2(PA, bx, y), v2(PB, bx + barW, y + h), body, h * 0.5)
    draw:AddRectFilled(v2(PA, bx + 2, y + 2), v2(PB, bx + barW - 2, y + h * 0.5), top, h * 0.5)
    draw:AddLine(v2(PA, split, y + h * 0.18), v2(PB, split, y + h * 0.82), c.divider, 1)
    draw:AddRect(v2(PA, bx, y), v2(PB, bx + barW, y + h), selected and c.gold or c.outline, h * 0.5, 0, selected and 2.5 or 2)
    tri(draw, 'right', split + U.s(11), y + h * 0.5, h * 0.22, off and c.dim or c.white)
    local fs = (g.GetFontSize and g.GetFontSize() or lh) * GE.NUM_SCALE
    local font = g.GetFont and g.GetFont() or nil
    local nx = GE.number_x(g, font, lblNum, bx, lh)
    if font then
        draw:AddText(font, fs, v2(PA, nx, y + (h - fs) / 2), off and c.numOff or c.num, lblNum)
    else
        draw:AddText(v2(PA, nx, y + (h - lh) / 2), off and c.numOff or c.num, lblNum)
    end
    local onT = off and 'OFF' or 'ON'
    -- ON and OFF share one centre
    local off_w = U.text_w('OFF')
    local tx, ty = bx + U.s(24) + math.floor((off_w - U.text_w(onT)) / 2), y + (h - lh) / 2
    local tc = (off or it.grey) and c.dim or c.white
    draw:AddText(v2(PA, tx, ty), tc, onT)
    draw:AddText(v2(PA, tx + 1, ty), tc, onT)
    if it.dirty then draw:AddCircleFilled(v2(PA, bx + U.s(10), y + h * 0.5), U.s(4), c.dot, 10) end
    if it.tier and Ed.TIER_TINT and Ed.TIER_TINT[it.tier] then
        local col = c.tiers[it.tier]
        if not col then col = U.u32(Ed.TIER_TINT[it.tier]) c.tiers[it.tier] = col end
        draw:AddCircleFilled(v2(PA, bx + barW - U.s(14), y + h * 0.5), U.s(5), col, 12)
    end
    local ax = bx + barW + U.s(6)
    tri(draw, 'up', ax + U.s(10), y + h * 0.28, U.s(6), c.dim)
    tri(draw, 'down', ax + U.s(10), y + h * 0.74, U.s(6), c.dim)
end

local function zone(g, label, zx, zy, zw, zh)
    g.SetCursorScreenPos(v2(PC, zx, zy))
    local hit = g.InvisibleButton(label, v2(PD, math.max(1, zw), zh))
    return hit, g.IsItemHovered and g.IsItemHovered() == true
end

-- Drag a number, not a bar. Only the visible spaces BETWEEN legal rows receive a drop.
-- Hold the original ImGui item active; do not use payload bindings or dispatch any command.
local function draggable(it)
    local r = it and it.row or {}
    return it and it.id and not (it.pending or it.soon or it.locked or it.shared or r.shared or r.plumbing or r.locked)
end

local function route(items, from, to)
    if from == to or not items[to] then return false end
    for i = math.min(from, to), math.max(from, to) do
        if not draggable(items[i]) or items[i].group ~= items[from].group then return false end
    end
    return true
end

function GE.drag_rows(ad, x, y, gutter, width, height, stride, settled)
    local g = g_()
    if not (ad.drag_scope and g.IsMouseDown and g.IsMouseReleased and g.IsMouseDragging
        and g.IsItemActive and g.IsMouseHoveringRect and g.GetMousePos and g.IsWindowHovered) then
        S.drag = nil
        return
    end
    local d = S.drag
    if not d and (not g.IsMouseClicked or not g.IsMouseDown(0)) then return end
    local rows, gap = ad.items, stride - height
    if not settled or not S.focused or S.open or S.closing or S.guard or S.deleteAsk or S.stage or S.moving or gap <= 0 then
        S.drag = nil
        return
    end
    local scope, key = ad.drag_scope()
    if not scope then S.drag = nil return end
    if not d then
        if not g.IsMouseClicked(0) or not g.IsWindowHovered() then return end
        local seen, ids = {}, {}
        for i, it in ipairs(rows) do
            if not it.id or seen[it.id] then return end
            seen[it.id], ids[i] = true, it.id
        end
        for i, it in ipairs(rows) do
            local top = y + (i - 1) * stride
            if draggable(it) and g.IsMouseHoveringRect({ x, top }, { x + gutter, top + height }, true) then
                d = { ad = ad, scope = scope, key = key, from = i, ids = ids, frame = S.frame - 1 }
                break
            end
        end
        if not d then return end
    end
    S.drag = nil
    if d.frame + 1 ~= S.frame or d.ad ~= ad or scope ~= d.scope or key ~= d.key or #d.ids ~= #rows then return end
    for i, it in ipairs(rows) do if it.id ~= d.ids[i] then return end end
    if not draggable(rows[d.from]) then return end
    g.SetCursorScreenPos({ x, y + (d.from - 1) * stride })
    g.InvisibleButton('##ge-grab-' .. d.from, { gutter, height })
    local released = g.IsMouseReleased(0)
    S.grabbed = true
    if released and not d.armed then
        local top = y + (d.from - 1) * stride
        if g.IsWindowHovered() and g.IsMouseHoveringRect({ x, top }, { x + gutter, top + height }, true) then highlight(ad, d.from) end
        return
    end
    if not released then
        if not g.IsItemActive() or not g.IsMouseDown(0) then return end
        d.frame, d.armed = S.frame, d.armed or g.IsMouseDragging(0, 4)
        S.drag, S.grabbed = d, true
        d.fid = S.fid
    end
    if not d.armed or not g.IsWindowHovered(rawget(_G, 'ImGuiHoveredFlags_AllowWhenBlockedByActiveItem') or 128) then return end
    local draw, c = g.GetWindowDrawList(), colors()
    local dest
    for k = 0, #rows do
        local to = k < d.from and k + 1 or k
        local bottom = y + k * stride
        if (k == 0 or draggable(rows[k])) and (k == #rows or draggable(rows[k + 1])) and route(rows, d.from, to) then
            local over = g.IsMouseHoveringRect({ x, bottom - gap }, { x + gutter + width, bottom }, true)
            local mid = bottom - gap / 2
            draw:AddLine({ x, mid }, { x + gutter + width, mid }, over and c.gold or c.dim, over and 3 or 1)
            if over then dest = to end
        end
    end
    if released then
        if dest then
            highlight(ad, d.from)
            local to = ad.move(d.from, dest > d.from and 1 or -1, dest)
            if to then S.sel = to end
        end
        return
    end
    local mx, my = xy(g.GetMousePos())
    local row = rows[d.from]
    local ghost = tostring(d.from) .. '  ' .. (row.cond or '') .. ' -> ' .. (row.act or '')
    draw:AddRectFilled({ mx + 6, my + 6 }, { mx + 6 + width, my + 6 + height }, c.off, 4)
    draw:AddText({ mx + 10, my + 8 }, c.white, U.fit_px(ghost, width - 10))
end

local function draw_bar(ad, i, it, x, y, barW, h, fly, lh)
    local g = g_()
    local c = colors()
    local t = Ed.theme
    local L = labels(i)
    local selected = (S.drawSelection == i)
    local off = not it.on
    local bx = x + fly
    local split = bx + math.floor(barW * 0.58)
    local arrowW = U.s(20)
    pcall(paint_bar, g, c, it, i, bx, y, barW, h, split, selected, off, lh, L.num)
    local onW = U.s(24) + U.text_w('OFF') + U.s(10)
    local textCol = (off or it.grey) and t.muted or t.text
    local condW = split - bx - onW - U.s(10)
    local actX = split + U.s(26)
    local mvW = it.moveText and (U.text_w(it.moveText) + U.s(14)) or 0       -- 'Move first: behind the foe' sits at the right end of the action half
    local lastW = (ad.is_last and ad.is_last(it)) and (U.text_w('LAST') + U.s(16)) or 0   -- the row the engine says acted last
    local actW = barW - (actX - bx) - U.s(32) - mvW - lastW
    if it._cw ~= condW or it._aw ~= actW or it._c ~= it.cond or it._a ~= it.act then
        it._cw, it._aw, it._c, it._a = condW, actW, it.cond, it.act
        it._fc, it._fa = U.fit_px(it.cond or '', condW), U.fit_px(it.act or '', actW)
    end
    local ty = y + (h - lh) / 2
    U.otext(bx + onW + U.s(14), ty, it._fc, selected and t.gold or textCol)
    U.otext(actX, ty, it._fa, selected and t.gold or textCol)
    if it.moveText then U.otext(bx + barW - U.s(32) - mvW + U.s(6), ty, it.moveText, selected and t.gold or t.muted) end
    if lastW > 0 then
        local lx = bx + barW - U.s(32) - mvW - lastW + U.s(4)
        pcall(function()
            g.GetWindowDrawList():AddRectFilled(v2(PA, lx, y + h * 0.2), v2(PB, lx + lastW - U.s(8), y + h * 0.8), U.u32(t.ok), 4)
        end)
        U.otext(lx + U.s(4), ty, 'LAST', { 0.04, 0.06, 0.05, 1 })
    end
    if it.soon then   -- the row is not ready: its word sits on the bar, greyed, and the switch does nothing
        local word = '[' .. tostring(it.soon) .. ']'
        U.otext(split - U.text_w(word) - U.s(12), ty, word, t.muted)
    end
    if selected then U.hand(split + U.s(2), y + h * 0.55, h * 0.8) end
    if S.grabbed then return end -- the grip owns the pointer until release
    local numberW = U.s(34)
    local hit, hov = zone(g, L.select, bx - numberW, y, numberW, h)
    if hov then help('Select this row without changing whether it is ON or OFF.') S.hovered = i end
    if hit then highlight(ad,i) end
    hit, hov = zone(g, L.on, bx, y, onW + U.s(10), h)
    if hov then help(it.soon and (tostring(it.soon) .. ': switched off for now.') or H.T.on_off) S.hovered = i end
    if hit then highlight(ad,i) ad.toggle(i) end
    hit, hov = zone(g, L.cond, bx + onW + U.s(10), y, split - bx - onW - U.s(10), h)
    if hov then help(it.helpLeft or H.T.cond_half) S.hovered = i end
    if hit then highlight(ad,i) GE.open_list('cond', i) end
    if hov and g.IsMouseClicked and g.IsMouseClicked(1) and g.OpenPopup then highlight(ad,i) g.OpenPopup('##ge-ctx') end
    hit, hov = zone(g, L.act, split, y, barW - (split - bx) - U.s(28) - mvW, h)
    if hov then help(it.helpRight or H.T.act_half) S.hovered = i end
    if hit then highlight(ad,i) GE.open_list('act', i) end
    if it.moveText then
        hit, hov = zone(g, '##ge-mv-' .. tostring(i), bx + barW - U.s(28) - mvW, y, mvW, h)
        if hov then help((it.moveFull or 'Move first') .. ': where she stands before this gambit acts. Click to change it.') S.hovered = i end
        if hit then S.sel = i GE.open_move(i) end
    end
    hov = select(2, zone(g, L.tier, bx + barW - U.s(28), y, U.s(28), h))
    if hov then help(H.T.tier_dot) S.hovered = i end
    local ax = bx + barW + U.s(6)
    hit, hov = zone(g, L.up, ax, y, arrowW, h * 0.5)
    if hov then help(H.T.up) end
    if hit then highlight(ad,i) step_selected(ad, -1) end
    hit, hov = zone(g, L.dn, ax, y + h * 0.5, arrowW, h * 0.5)
    if hov then help(H.T.down) end
    if hit then highlight(ad,i) step_selected(ad, 1) end
end

local function reorder_buttons(ad, width, h)
    local g, theme = g_(), Ed.theme
    local _, i = selected_row(ad)
    local gap = U.s(8)
    local bw = math.min(math.max(U.s(124), U.text_w('Move Down') + U.s(30)), (width - gap - U.s(4)) / 2)
    local start = math.max(0, width - bw * 2 - gap - U.s(3))
    if g.SetCursorPosX and g.GetCursorPosX then g.SetCursorPosX(g.GetCursorPosX() + start) end
    local function one(label, dir)
        local enabled = can_step(ad, i, dir)
        local bg = enabled and {0.08,0.27,0.46,1} or {0.18,0.19,0.22,1}
        local origin, hit = U.screen_pos(), false
        Ed.with_colors({
            { 'ImGuiCol_Button', bg },
            { 'ImGuiCol_ButtonHovered', enabled and {0.12,0.38,0.60,1} or bg },
            { 'ImGuiCol_ButtonActive', enabled and {0.04,0.18,0.34,1} or bg },
            { 'ImGuiCol_Text', enabled and {1,1,1,1} or {0.60,0.62,0.65,1} },
        }, function() hit = g.Button(label, {bw,h}) end)
        local hv = hover()      -- asked right after the button, before the outline is drawn (the item under the mouse is still this button)
        if g.GetWindowDrawList then
            pcall(function()
                local x0, y0 = origin[1], origin[2]
                g.GetWindowDrawList():AddRect({x0,y0}, {x0+bw,y0+h}, U.u32(enabled and theme.gold or theme.muted), U.s(5), 0, enabled and 2 or 1)
            end)
        end
        local why = enabled and 'Move the highlighted row one place. Save to keep the new order.' or 'Select a movable row by its number. The list must be editable.'
        if hv then help(why) end
        if hv and g_().SetTooltip then g_().SetTooltip(why) end
        if hit and enabled then step_selected(ad, dir) end
    end
    one('Move Up##ge-step-up', -1)
    U.same(gap)
    one('Move Down##ge-step-down', 1)
end

function GE.draw(ad, height)
    local now_ = time_now()
    -- the bars fly in again when the screen comes back after it was not drawn (the window was closed or another tab was open)
    if S.activeAt == nil or now_ - S.activeAt > 0.5 then S.drag, S.grabbed = nil, nil S.t0[ad.id] = nil GE.close_list(true) end
    S.ad, S.activeAt = ad, now_
    S.frame = (S.frame or 0) + 1
    local g = g_()
    colors()
    if S.adId ~= ad.id then
        S.adId, S.sel, S.moving, S.stage = ad.id, 1, nil, nil
        S.selectedRow, S.deleteAsk, S.pend.del = nil, nil, nil
        GE.close_list(true)
        GE.replay(ad.id)
    end
    process_pending()
    local selected, selectedIndex = selected_row(ad)
    if not selected then S.selectedRow, S.deleteAsk = nil, nil
    elseif not S.open then S.sel = selectedIndex end
    enter(ad.id)
    S.hovered = nil
    header(ad)
    if ad.status_lines then   -- which list is edited, which one runs, what 'not applied yet' means, the row that acted last
        local ok, lines = pcall(ad.status_lines)
        if ok and type(lines) == 'table' then
            for _, l in ipairs(lines) do U.wrapped(l.color or Ed.theme.secondary, l.text) end
        end
    end
    toolbar(ad)
    U.wrapped(Ed.theme.secondary, 'Select a gambit to edit it. Choose + Add gambit below the last row to add one.')
    U.screen_pos()   -- value unused; the call stays so the frame's call trace is unchanged
    local W = 400
    pcall(function() local a = g.GetContentRegionAvail() W = type(a) == 'table' and (a[1] or a.x) or a end)
    local _, D = Ed.density()
    local lh = g.GetTextLineHeight and g.GetTextLineHeight() or U.s(16)
    local h = math.max(U.s(D.pill or 28), lh + U.s(10))
    local rowH = h + U.s(D.gap or 8)
    local items = ad.items
    if S.appended then
        if S.appended.ad == ad and #items == S.appended.count + 1 then
            -- Mate inserts before shared rows, not at the end.
            for i = #items, 1, -1 do
                if items[i].id == S.appended.id or (not S.appended.id and items[i].pending) then highlight(ad,i) break end
            end
        end
        S.appended = nil
    end
    -- the row cursor: arrow keys move it while no list is open
    local dl = (Ed.nav_delta and not S.open) and Ed.nav_delta() or 0
    if S.open and Ed.nav_delta then
        local d2 = Ed.nav_delta()
        if d2 ~= 0 then move_hand(d2) end
    end
    if dl ~= 0 and not S.drag then
        if S.moving then move_row(dl) else highlight(ad,GE.clamp(S.sel + dl, 1, math.max(1, #items))) end
    end
    S.sel = GE.clamp(S.sel, 1, math.max(1, #items))
    local _, drawSelection = selected_row(ad)
    S.drawSelection = drawSelection
    -- (placement) a stand line selected: the strip of dropdowns under the bars (anchor, side, yalms, next to, apart) takes its room
    local selIt = items[GE.clamp(S.sel, 1, math.max(1, #items))]
    local placeH = (ad.placement_height and selIt) and ad.placement_height(selIt) or 0
    local controlH = math.max(U.s(34), lh + U.s(14))
    reorder_buttons(ad, W, controlH)
    local listH = math.max(rowH * 3, height - U.s(100) - lh - U.s(6) - placeH - controlH - U.s(6))
    local numPad, arrowsW = U.s(34), U.s(34)
    local barW = math.max(U.s(160), W - numPad - arrowsW - U.s(12))
    local t = time_now()
    local t0 = S.t0[ad.id] or t
    U.child('##ge-bars', { 0, listH }, function()
        local q = U.screen_pos()
        local qx, qy = q[1], q[2]
        local handles = rawget(_G, 'ImGuiHoveredFlags_AllowWhenBlockedByActiveItem') and ad.drag_scope
        if handles then qy = qy + rowH - h end
        local av = W
        pcall(function() local a = g.GetContentRegionAvail() av = type(a) == 'table' and (a[1] or a.x) or a end)
        S.rectBars, S.drawFid = GE.rel_rect(qx, qy, av, listH), S.fid
        -- fit the gambit area: the number column, the arrows and a scrollbar's width are left free (the action text never runs past)
        barW = math.max(U.s(160), av - numPad - arrowsW - U.s(16))
        S.barW, S.barAvail, S.numPad, S.arrowsW = barW, av, numPad, arrowsW
        -- Claim the grip BEFORE drawing the number's selection zone. A tap still selects.
        if handles then
            local settled = not anim_on() or t - t0 >= 0.20 + GE.LINE_STAGGER * math.min(math.max(#items - 1, 0), GE.LINE_FIRST)
            GE.drag_rows(ad, qx, qy, numPad, barW, h, rowH, settled)
        else
            S.drag, S.grabbed = nil, nil
        end
        for i, it in ipairs(items) do
            local fly = 0
            if anim_on() then
                local k = GE.clamp((t - t0 - GE.LINE_STAGGER * math.min(i - 1, GE.LINE_FIRST)) / 0.20, 0, 1)
                fly = -(1 - GE.ease(k)) * (barW * 0.6)
            end
            local y = qy + (i - 1) * rowH
            if i == 1 then S.fly1 = fly end
            g.SetCursorScreenPos({ qx + numPad, y })
            draw_bar(ad, i, it, qx + numPad, y, barW, h, fly, lh)
            g.SetCursorScreenPos({ qx, y + rowH })
        end
        local n = #items
        -- Place the add target at the first free position. No synthetic numbered rows.
        g.SetCursorScreenPos({ qx, qy + n * rowH })
        local add
        Ed.with_colors({ { 'ImGuiCol_Button', { 0.26, 0.29, 0.33, 1 } },
                         { 'ImGuiCol_ButtonHovered', { 0.36, 0.40, 0.45, 1 } },
                         { 'ImGuiCol_ButtonActive', { 0.19, 0.22, 0.26, 1 } } }, function()
            add = g.Button('+ Add gambit##ge-add-gambit', { math.max(1, av - U.s(6)), h })
        end)
        if hover() then help('Add a gambit: choose its condition, then its action.') end
        if add and not S.grabbed and not S.guard and not S.open and not S.moving then
            S.stage = S.stage or {}
            GE.open_list(S.stage.cond and 'act' or 'cond', nil)
        end
        g.Dummy({ 1, U.s(4) })
    end)
    if S.grabbed and (not g.IsMouseDown or not g.IsMouseDown(0)) then S.grabbed = nil end
    if placeH > 0 and ad.placement and selIt then pcall(ad.placement, selIt, GE.clamp(S.sel, 1, math.max(1, #items))) end
    -- the keyboard cursor / selection explains itself in the help bar when the mouse is not on something
    local it = items[S.sel]
    if it then
        Ed.set_help_default(it.help or it.sentence or ((it.cond or '') .. '  ->  ' .. (it.act or '')), ad.who)
    else
        Ed.set_help_default(H.T.header, ad.who)
    end
end

return GE
