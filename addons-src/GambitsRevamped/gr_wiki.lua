--[[
gr_wiki.lua: the local BG Wiki lookup for the /gambit window. Advisory and display only.

Two sources, tried in this order (docs/BGWIKI_LOOKUP.md):
  1. the bundled helper (gr_wiki_helper.lua): helper/bgwiki_helper.py on the bundled Python, reading the player's copy
     of the offline index config/addons/GambitsRevamped/wiki/bg-wiki.sqlite. Runs in the background, polled per frame.
  2. the Lua pack config/addons/GambitsRevamped/wiki/bgwiki_lookup.lua, built inside the addon by /gambit wiki build
     (gr_wiki_build.lua, pure Lua, from the publisher's JSONL archives in wiki/source/). Used when the helper is absent
     or does not answer.
Neither the index, the archives nor the pack is in the repository (BG Wiki text, CC BY-SA, BG Wiki contributors).

What it does: find a title for a term or a gambit's action, show up to 3 short source-linked excerpts (title,
section, revision link, attribution) in a small panel, and, only when the player presses 'Draft party message', put a
suggested /p line into the chat input (and on the clipboard). It never sends a chat line, never queues a command,
never changes a gambit, and reads the file only when a lookup is asked for (never on a tick).

  /gambit wiki <term>       look a term up (spell, ability, weapon skill, mob)
  /gambit wiki setup        what is installed (runtime, script, index, pack) and what is missing
  /gambit wiki build [dir]  build the Lua pack from the JSONL archives (in slices per frame; progress in the panel)
  /gambit wiki stop         stop a running build
  /gambit wiki reload       read the pack again after rebuilding it
]]

local W = {
    REL = 'wiki/bgwiki_lookup.lua',
    MAX_BYTES = 16 * 1024 * 1024,
    MAX_SNIP = 300,
    MAX_DRAFT = 120,
    state = { open = false },
    data = nil, -- the loaded table, false when missing / unreadable
    why = nil, -- why it is not loaded
    _drawn = false,
}

local opts = { root = function() return nil end, say = function() end, addon = function() return nil end, mkdir = function() end }

-- the helper launcher and the pack builder (optional modules: a missing one only removes that source)
local function optional(name)
    local ok, m = pcall(require, name)
    if ok and type(m) == 'table' then return m end
    local here = debug and debug.getinfo and debug.getinfo(1, 'S')
    local dir = here and type(here.source) == 'string' and here.source:match('^@(.*[/\\])') or nil
    if dir then
        local ok2, m2 = pcall(dofile, dir .. name .. '.lua')
        if ok2 and type(m2) == 'table' then return m2 end
    end
    return nil
end
W.helper = optional('gr_wiki_helper')
W.builder = optional('gr_wiki_build')

function W.init(o)
    for k, v in pairs(o or {}) do opts[k] = v end
    if W.helper then W.helper.init({ addon = opts.addon, root = opts.root, mkdir = opts.mkdir }) end
end

function W.key(s)
    return (tostring(s or ''):lower():gsub('[^%a%d]', ''))
end

function W.path()
    local r = opts.root and opts.root()
    return r and (r .. W.REL) or nil
end

-- the instructions shown when nothing can answer (also in docs/BGWIKI_LOOKUP.md)
W.HOW = {
    'BG Wiki helper not installed.',
    'Copy the offline index bg-wiki-2026.11.01.sqlite to <Ashita>/config/addons/GambitsRevamped/wiki/bg-wiki.sqlite',
    '(the helper itself comes with the Core tier, in addons/GambitsRevamped/helper/). Check with /gambit wiki setup.',
    'No helper? Put bg-wiki.jsonl.gz and bg-wiki-redirects.jsonl.gz (ffxi-dev/wiki-dumps) in wiki/source/, then /gambit wiki build.',
}

local function file_size(path)
    local f = io.open(path, 'rb')
    if not f then return nil end
    local n = f:seek('end')
    f:close()
    return n
end

-- read the data file as data: an empty environment, a size cap, and a shape check
function W.load(force)
    if W.data ~= nil and not force then return W.data end
    W.data, W.why = false, nil
    local path = W.path()
    if not path then W.why = 'no config folder' return false end
    local size = file_size(path)
    if not size then W.why = 'not installed' return false end
    if size > W.MAX_BYTES then W.why = 'data file too large' return false end
    local chunk, err = loadfile(path)
    if not chunk then W.why = 'unreadable: ' .. tostring(err):sub(1, 80) return false end
    if setfenv then setfenv(chunk, {}) end
    local ok, t = pcall(chunk)
    if not ok or type(t) ~= 'table' or t.format ~= 1 or type(t.titles) ~= 'table' or type(t.keys) ~= 'table' then
        W.why = 'not a format 1 lookup file'
        return false
    end
    local list = {}
    for k in pairs(t.keys) do
        if type(k) == 'string' then list[#list + 1] = k end
    end
    table.sort(list)
    t._list = list
    W.data = t
    return t
end

function W.installed()
    return W.load() ~= false
end

-- the term(s) worth trying for an engine row: its spell / ability / weapon skill, then its action name
function W.terms_for_row(row)
    local out = {}
    local function add(v)
        if type(v) == 'string' and v ~= '' and v:upper() ~= 'BEST' then out[#out + 1] = v:gsub('_', ' ') end
    end
    local a = type(row) == 'table' and type(row.action) == 'table' and row.action or {}
    local args = type(a.args) == 'table' and a.args or {}
    add(args.spell)
    if type(args.spells) == 'table' then add(args.spells[1]) end
    add(args.ability)
    add(args.ws)
    add(args.family)
    add(args.skill)
    if type(row) == 'table' and type(row.actionName) == 'string' then
        local n = row.actionName:gsub('%s*%b()%s*$', ''):gsub('^Cast%s+', ''):gsub('^Use%s+', '')
        add((n:gsub('%s+or%s+.*$', '')))
        add(row.actionName)
    end
    return out
end

-- one term: exact key, then the shortest key that starts with it, then one that contains it (bounded)
local function find(t, term)
    local k = W.key(term)
    if #k < 2 or #k > 80 then return nil, {} end
    local hit = t.keys[k]
    local also, seen = {}, {}
    if hit then seen[hit] = true end
    local best
    for pass = 1, 2 do
        for _, key in ipairs(t._list) do
            local ok = (pass == 1 and key:sub(1, #k) == k) or (pass == 2 and key ~= k and key:find(k, 1, true) ~= nil and key:sub(1, #k) ~= k)
            if ok then
                local title = t.keys[key]
                if not seen[title] then
                    seen[title] = true
                    if not hit and not best then best = title else also[#also + 1] = title end
                end
                if #also >= 5 then break end
            end
        end
        if #also >= 5 then break end
    end
    return hit or best, also
end

-- look up one term or a list of terms; returns { status = 'found'|'absent'|'not_installed', ... }
function W.lookup(terms)
    local t = W.load()
    if not t then return { status = 'not_installed', why = W.why } end
    if type(terms) ~= 'table' then terms = { terms } end
    for _, term in ipairs(terms) do
        local title, also = find(t, term)
        local e = title and t.titles[title]
        if type(e) == 'table' then
            local snips = {}
            for i = 1, math.min(3, type(e.s) == 'table' and #e.s or 0) do
                local s = e.s[i]
                if type(s) == 'table' then
                    snips[#snips + 1] = { heading = tostring(s.h or ''), text = tostring(s.t or ''):sub(1, W.MAX_SNIP), url = tostring(s.u or e.url or '') }
                end
            end
            return { status = 'found', term = term, title = title, rev = e.rev, url = tostring(e.url or ''), snippets = snips, also = also,
                attribution = tostring(t.attribution or 'BG Wiki contributors (CC BY-SA)'), release = tostring(t.release or '') }
        end
    end
    return { status = 'absent', term = terms[1] }
end

-- open the panel on a term (string) or a gambit row (table)
-- the helper's answer in the panel's shape (bounded, strings only)
local function from_helper(r)
    if type(r) ~= 'table' or r.status ~= 'found' then return nil end
    local snips = {}
    for i = 1, math.min(3, type(r.snippets) == 'table' and #r.snippets or 0) do
        local s = r.snippets[i]
        if type(s) == 'table' then
            snips[#snips + 1] = { heading = tostring(s.heading or ''), text = tostring(s.text or ''):sub(1, W.MAX_SNIP), url = tostring(s.url or r.url or '') }
        end
    end
    local also = {}
    if type(r.also) == 'table' then
        for i = 1, math.min(5, #r.also) do also[i] = tostring(r.also[i]) end
    end
    return { status = 'found', term = tostring(r.term or ''), title = tostring(r.title or '?'), rev = tonumber(r.rev), url = tostring(r.url or ''),
        snippets = snips, also = also, release = tostring(r.release or ''), via = 'helper',
        attribution = tostring(r.attribution or 'BG Wiki contributors (CC BY-SA)') }
end

-- the helper when it is installed (terms in turn, each answered in the background), else or on failure the Lua pack
local function resolve_terms(terms, st)
    local H = W.helper
    if H and H.usable() then
        local failed = false
        for i = 1, #terms do
            local r = H.ask(terms[i])
            if r == nil then return { status = 'pending', term = terms[i] } end
            local f = from_helper(r)
            if f then return f end
            if r.status ~= 'absent' then
                failed = true
                if st then st.helper_error = tostring(r.why or r.status) end
                break
            end
        end
        local res = W.lookup(terms)
        if res.status == 'not_installed' and not failed then return { status = 'absent', term = terms[1] } end
        return res
    end
    return W.lookup(terms)
end

-- open the panel on a term (string) or a gambit row (table)
function W.open(what)
    local terms = type(what) == 'table' and W.terms_for_row(what) or { tostring(what or '') }
    W.state = { open = true, terms = terms, draft = nil }
    W.state.result = resolve_terms(terms, W.state)
    return W.state.result
end

-- once per frame: one slice of a running pack build, and helper answers that arrived (never sends anything)
function W.tick()
    local B = W.builder
    if B and B.running() then
        B.step(function(ok, res)
            if ok then
                W.load(true)
                opts.say(B.status_line())
            else
                opts.say('BG Wiki pack build failed: ' .. tostring(res))
            end
        end)
    end
    local H = W.helper
    if H and H.busy() then
        local arrived = H.poll()
        local st = W.state
        if #arrived > 0 and st and st.open and st.result and st.result.status == 'pending' then
            st.result = resolve_terms(st.terms, st)
        end
    end
end

-- starts a queued helper process; called from packet_in and command, never from the render frame
function W.pump()
    local H = W.helper
    if H and H.pump then return H.pump() end
    return false
end

function W.close()
    W.state = { open = false }
end

-- the suggested party line: '/p <title>: <first excerpt, short> (BG Wiki)'. Built, never sent.
function W.draft_line(res)
    if type(res) ~= 'table' or res.status ~= 'found' then return nil end
    local first = res.snippets[1] and res.snippets[1].text or ''
    first = first:gsub('[^\32-\126]', ''):gsub('%s+', ' ')
    local head = '/p ' .. res.title .. ': '
    local tail = ' (BG Wiki)'
    local room = W.MAX_DRAFT - #head - #tail
    if #first > room then first = first:sub(1, math.max(0, room - 3)) .. '...' end
    return head .. first .. tail
end

-- put the draft into the chat input (not sent) and on the clipboard; returns where it went
function W.place_draft(line, imgui)
    local where = {}
    local ok = pcall(function()
        local c = AshitaCore:GetChatManager()
        c:SetInputTextRaw(line, #line)
    end)
    if ok then where[#where + 1] = 'chat input' end
    if imgui and imgui.SetClipboardText and pcall(imgui.SetClipboardText, line) then where[#where + 1] = 'clipboard' end
    return where
end

-- the small panel; drawn by the Selected gambit editor, or by the main window when that editor is not showing
function W.draw_panel(g, theme)
    W._drawn = true
    local st = W.state
    if not (st and st.open) or not g then return end
    local function col(c, text)
        if c and g.TextColored then g.TextColored(c, text) else g.Text(text) end
    end
    local function wrap(text)
        if g.TextWrapped then g.TextWrapped(text) else g.Text(text) end
    end
    theme = theme or {}
    if g.Separator then g.Separator() end
    local res = st.result or {}
    col(theme.gold, 'BG Wiki lookup (advisory, read only): ' .. tostring(st.terms and st.terms[1] or ''))
    if g.SameLine then g.SameLine() end
    if g.Button('Close##gr-wiki-close') then W.close() return end
    local line = W.builder and W.builder.status_line()
    if line then col(theme.muted, line) end
    if res.status == 'building' then return end
    if res.status == 'pending' then
        col(theme.muted, 'Looking it up with the BG Wiki helper...')
        return
    end
    if st.helper_error then col(theme.muted, '(helper: ' .. st.helper_error .. ')') end
    if res.status == 'not_installed' then
        col(theme.bad, W.HOW[1])
        for i = 2, #W.HOW do wrap(W.HOW[i]) end
        if res.why and res.why ~= 'not installed' then col(theme.muted, '(' .. res.why .. ')') end
        return
    end
    if res.status ~= 'found' then
        wrap('No BG Wiki entry for "' .. tostring(res.term or '') .. '" in the local index. Try /gambit wiki <name>.')
        return
    end
    col(theme.text, res.title .. '  (revision ' .. tostring(res.rev or '?') .. ')')
    for i, s in ipairs(res.snippets) do
        col(theme.secondary, string.format('%d. %s: %s', i, res.title, s.heading))
        wrap(s.text)
        col(theme.muted, s.url)
    end
    col(theme.muted, 'Source: ' .. res.attribution .. '. Lossy excerpt; not private server authority.' .. (res.via == 'helper' and ' (helper)' or ' (pack)'))
    if res.also and #res.also > 0 then col(theme.muted, 'Also: ' .. table.concat(res.also, ', ', 1, math.min(5, #res.also))) end
    if g.Button('Draft party message##gr-wiki-draft') then
        local draft = W.draft_line(res)
        local where = W.place_draft(draft, g)
        st.draft = { line = draft, where = where }
    end
    if st.draft then
        col(theme.muted, (#st.draft.where > 0 and ('Put in the ' .. table.concat(st.draft.where, ' and ') .. ', not sent: ') or 'Copy it yourself, not sent: ') .. st.draft.line)
    end
end

-- the /gambit wiki command
function W.command(words)
    local arg = {}
    for i = 2, #words do arg[#arg + 1] = words[i] end
    local term = table.concat(arg, ' ')
    local first = (arg[1] or ''):lower()
    local B, H = W.builder, W.helper
    local r = opts.root and opts.root()
    if first == 'setup' and #arg == 1 then
        local lines = H and H.report(W.path(), r and (r .. 'wiki/source/') or nil, B and B.find_source) or { 'gr_wiki_helper.lua is not loaded.' }
        for _, l in ipairs(lines) do opts.say('wiki setup ' .. l) end
        return
    end
    if first == 'build' and #arg <= 2 then
        if not B then opts.say('BG Wiki: gr_wiki_build.lua is not loaded.') return end
        if not r then opts.say('BG Wiki: no config folder.') return end
        local src = (arg[2] or (r .. 'wiki/source/')):gsub('\\', '/')
        if not src:match('/$') then src = src .. '/' end
        local names = {}
        local f = io.open(r .. 'wiki/names.txt', 'rb')
        if f then
            for ln in f:lines() do
                ln = ln:gsub('^%s+', ''):gsub('%s+$', '')
                if ln ~= '' and ln:sub(1, 1) ~= '#' then names[#names + 1] = ln end
            end
            f:close()
        end
        pcall(opts.mkdir, r .. 'wiki/')
        local ok, why = B.start({ source = src, out = W.path(), addon = opts.addon() or '', names = names })
        W.state = { open = true, terms = { 'pack build' }, result = { status = 'building' } }
        opts.say(ok and ('BG Wiki: building the pack from ' .. src .. ' (progress in the window).') or ('BG Wiki: ' .. tostring(why) .. '.'))
        return
    end
    if first == 'stop' and #arg == 1 then
        opts.say((B and B.stop()) and 'BG Wiki: build stopped.' or 'BG Wiki: no build is running.')
        return
    end
    if term:lower() == 'reload' then
        local t = W.load(true)
        opts.say(t and string.format('BG Wiki lookup loaded: %d titles, release %s.', (function() local n = 0 for _ in pairs(t.titles) do n = n + 1 end return n end)(), tostring(t.release))
            or ('BG Wiki lookup: ' .. tostring(W.why) .. '.'))
        return
    end
    if term == '' then
        opts.say('use: /gambit wiki <spell, ability or mob>  |  setup  |  build [folder]  |  stop  |  reload')
        return
    end
    local res = W.open(term)
    if res.status == 'found' then
        opts.say(string.format('BG Wiki: %s (%d excerpt(s)) in the window.', res.title, #res.snippets))
    elseif res.status == 'pending' then
        opts.say('BG Wiki: looking up "' .. term .. '" (the answer appears in the window).')
    elseif res.status == 'not_installed' then
        opts.say('BG Wiki helper not installed. See the window, or /gambit wiki setup.')
    else
        opts.say('BG Wiki: nothing for "' .. term .. '" in the local index.')
    end
end

return W
