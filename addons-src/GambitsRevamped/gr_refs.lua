--[[
gr_refs.lua: the OBSIDIAN REFERENCES panel (release 1 step 5, docs/OBSIDIAN_REFERENCES.md; role (c) of docs/OBSIDIAN_AI_DESIGN.md).

Read only. It reads the plain markdown notes of the Squads vault (<install>\squad-chat\vault\Jobs and \Mobs) when the window opens,
keeps them in memory, and shows up to 3 notes beside the mate card (for her job) and the Selected gambit editor (for its action).
No AI call, no write, no command, no action: nothing here can change a row or reach the game. A missing vault shows one line,
'Obsidian vault not found', and nothing else changes.

Limits: at most 64 KB read per note, at most 200 notes per folder, excerpts of 200 characters. Directory listing uses
ashita.fs.get_dir (Ashita v4); without it only Jobs\<JOB>.md (a known name) can be read.
]]

local R = {
    on = true,              -- /gambit refs on|off (saved by the shell)
    MAX_BYTES = 64 * 1024,  -- per note
    MAX_NOTES = 200,        -- per folder
    MAX_SHOWN = 3,
    EXCERPT = 200,
    FOLDERS = { 'Jobs', 'Mobs' },
    vault = nil,            -- the vault folder found (with a trailing slash), or nil
    found = false,
    loaded = false,
    notes = {},             -- { title, source, rel, body, lower }
    memo = {},              -- query key -> result list (so a frame never searches)
}

local function sep(p)
    p = tostring(p or ''):gsub('\\', '/')
    if p ~= '' and not p:match('/$') then p = p .. '/' end
    return p
end

local function exists_dir(p)
    if ashita and ashita.fs and type(ashita.fs.exists) == 'function' then
        local ok, v = pcall(ashita.fs.exists, p)
        if ok then return v == true end
    end
    -- outside Ashita: a vault always has Index.md or Jobs/BRD.md style notes; probe one known file
    for _, f in ipairs({ 'Index.md', 'Jobs/WAR.md' }) do
        local h = io.open(p .. f, 'rb')
        if h then h:close() return true end
    end
    return false
end

-- the vault: an explicit folder (settings / R.set_path), else walk up from the addon folder to <install>\squad-chat\vault
function R.find_vault(addonPath, override)
    if override and override ~= '' then
        local p = sep(override)
        return exists_dir(p) and p or nil
    end
    local p = sep(addonPath)
    for _ = 1, 5 do
        if p == '' then break end
        local cand = p .. 'squad-chat/vault/'
        if exists_dir(cand) then return cand end
        local up = p:gsub('[^/]+/$', '')
        if up == p then break end
        p = up
    end
    return nil
end

-- safe small reader: one note, at most MAX_BYTES, never more
function R.read_file(path)
    local ok, f = pcall(io.open, path, 'rb')
    if not ok or not f then return nil end
    local okR, text = pcall(f.read, f, R.MAX_BYTES)
    pcall(f.close, f)
    if not okR or type(text) ~= 'string' then return nil end
    return text
end

-- front matter (--- key: value --- at the top); returns fields, the body after it
function R.parse(text)
    text = tostring(text or ''):gsub('\r\n', '\n')
    local fm, body = {}, text
    local head, rest = text:match('^%-%-%-\n(.-)\n%-%-%-\n?(.*)$')
    if head then
        body = rest
        for line in head:gmatch('[^\n]+') do
            local k, v = line:match('^%s*([%w_%-]+)%s*:%s*(.-)%s*$')
            if k then
                v = v:gsub('^["\'](.*)["\']$', '%1')
                fm[k:lower()] = v
            end
        end
    end
    return fm, body
end

-- plain text of a markdown body: links as their text, no headings marks, one line
local function plain(s)
    s = tostring(s or '')
    s = s:gsub('%[%[([^%]|]-)|([^%]]-)%]%]', '%2')
    s = s:gsub('%[%[([^%]]-)%]%]', function(l) return (l:match('([^/]+)$') or l) end)
    s = s:gsub('%[([^%]]-)%]%b()', '%1')
    s = s:gsub('[*_`]', '')
    s = s:gsub('\n%s*#+%s*', '\n'):gsub('^%s*#+%s*', '')
    s = s:gsub('^%s*[-*]%s+', '')
    s = s:gsub('\n%s*[-*]%s+', ' - ')
    s = s:gsub('%s+', ' ')
    return (s:gsub('^%s+', ''):gsub('%s+$', ''))
end

local function cut(s, n)
    if #s <= n then return s end
    s = s:sub(1, n - 3)
    s = s:gsub('[\128-\255]+$', '') -- never end inside a UTF-8 character
    return s .. '...'
end

local function list_md(dir)
    local fs = ashita and ashita.fs
    local names
    if fs and type(fs.get_dir) == 'function' then
        local ok, t = pcall(fs.get_dir, dir, '.*.md', true)
        if ok and type(t) == 'table' then names = t end
    end
    if not names and fs and type(fs.get_directory) == 'function' then
        local ok, t = pcall(fs.get_directory, dir, '.*.md', false)
        if ok and type(t) == 'table' then names = t end
    end
    local out = {}
    for _, n in ipairs(names or {}) do
        n = tostring(n):gsub('\\', '/'):match('([^/]+)$')
        if n and n:lower():match('%.md$') then out[#out + 1] = n end
        if #out >= R.MAX_NOTES then break end
    end
    table.sort(out)
    return out, names ~= nil
end

local function add_note(folder, name, root, label)
    root = root or R.vault
    local text = R.read_file(root .. folder .. '/' .. name)
    if not text then return end
    local fm, body = R.parse(text)
    local h1 = body:match('^%s*#%s+([^\n]+)') or body:match('\n#%s+([^\n]+)')
    local n = {
        title = (fm.title and fm.title ~= '' and fm.title) or (h1 and h1:gsub('%s+$', '')) or name:gsub('%.md$', ''),
        source = fm.source,
        rel = (label or '') .. folder .. '/' .. name,
        folder = folder,
        stem = name:gsub('%.md$', ''),
        body = body,
    }
    n.lower = (n.title .. '\n' .. body):lower()
    R.notes[#R.notes + 1] = n
end

-- the Gambits vault (docs/design/VAULT.md): <install>\Ashitaddons\GambitsVault\, the sibling of the addon folder, read only here.
-- Its Jobs and Mobs notes, and the Squads notes the Tactician writes under Squads\ there, are read like the old squad-chatault ones.
function R.find_gambits_vault(addonPath, override)
    local cands = {}
    if override and override ~= '' then cands[#cands + 1] = sep(override) end
    local base = sep(addonPath)
    local parent = base:gsub('[^/]+/$', '')
    if parent ~= '' and parent ~= base then cands[#cands + 1] = parent .. 'GambitsVault/' end
    for _, c in ipairs(cands) do
        local h = io.open(c .. '.gambits-vault', 'rb')
        if h then h:close() return c end
    end
    return nil
end

local function load_folder(root, label, folder)
    local names, listed = list_md(root .. folder .. '/')
    if not listed and folder == 'Jobs' then
        for _, j in ipairs({ 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG', 'SAM', 'NIN', 'DRG',
            'SMN', 'BLU', 'COR', 'PUP', 'DNC', 'SCH', 'GEO', 'RUN' }) do names[#names + 1] = j .. '.md' end
    end
    for _, name in ipairs(names) do pcall(add_note, folder, name, root, label) end
end

-- (re)read the notes: called on the window's closed -> open edge, never per frame
function R.load(addonPath, override, gambitsOverride)
    R.notes, R.memo, R.loaded = {}, {}, true
    R.vault = R.find_vault(addonPath, override)
    R.gvault = R.find_gambits_vault(addonPath, gambitsOverride)
    R.found = R.vault ~= nil or R.gvault ~= nil
    if R.gvault then
        for _, folder in ipairs(R.FOLDERS) do
            pcall(load_folder, R.gvault, 'GambitsVault/', folder)
            pcall(load_folder, R.gvault .. 'Squads/', 'GambitsVault/Squads/', folder)
        end
    end
    if not R.vault then return R.found end
    for _, folder in ipairs(R.FOLDERS) do
        local names, listed = list_md(R.vault .. folder .. '/')
        if not listed and folder == 'Jobs' then
            -- no directory listing: the job notes have known names
            for _, j in ipairs({ 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG', 'SAM', 'NIN', 'DRG',
                'SMN', 'BLU', 'COR', 'PUP', 'DNC', 'SCH', 'GEO', 'RUN' }) do names[#names + 1] = j .. '.md' end
        end
        for _, name in ipairs(names) do pcall(add_note, folder, name) end
    end
    return true
end

local STOP = { ['the'] = true, ['and'] = true, ['with'] = true, ['from'] = true, ['spell'] = true, ['ability'] = true, ['cast'] = true,
    ['use'] = true, ['item'] = true, ['self'] = true, ['ally'] = true, ['foe'] = true, ['party'] = true }

local function words_of(s)
    local out = {}
    for w in tostring(s or ''):lower():gmatch('[%a][%a\']+') do
        if #w >= 4 and not STOP[w] then out[#out + 1] = w end
    end
    return out
end

local function find_plain(hay, needle)
    return hay:find(needle, 1, true)
end

-- the excerpt: the line that mentions the first term found, else the start of the body
local function excerpt(n, terms)
    local body = n.body:gsub('\r', '')
    for _, term in ipairs(terms or {}) do
        for line in body:gmatch('[^\n]+') do
            if not line:match('^%s*#') and find_plain(line:lower(), term) then return cut(plain(line), R.EXCERPT) end
        end
    end
    local text = plain(body)
    local t = n.title
    if t and text:sub(1, #t) == t then text = text:sub(#t + 1):gsub('^%s+', '') end
    return cut(text, R.EXCERPT)
end

local function result(n, terms)
    return { title = n.title, excerpt = excerpt(n, terms), path = n.rel, source = n.source }
end

local function ranked(scored, terms)
    table.sort(scored, function(a, b)
        if a.score ~= b.score then return a.score > b.score end
        return a.n.rel < b.n.rel
    end)
    local out = {}
    for i = 1, math.min(R.MAX_SHOWN, #scored) do out[i] = result(scored[i].n, terms) end
    return out
end

-- up to 3 notes for a job: Jobs/<JOB>.md first, then notes that name the job
function R.for_job(job)
    job = tostring(job or ''):upper()
    if job == '' then return {} end
    local key = 'job:' .. job
    if R.memo[key] then return R.memo[key] end
    local lj, scored = job:lower(), {}
    for _, n in ipairs(R.notes) do
        local score
        if n.folder == 'Jobs' and n.stem:upper() == job then
            score = 100
        else
            local count = 0
            for _ in n.lower:gmatch('%f[%w]' .. lj .. '%f[%W]') do count = count + 1 end
            score = count
        end
        if score > 0 then scored[#scored + 1] = { n = n, score = score } end
    end
    R.memo[key] = ranked(scored, { lj })
    return R.memo[key]
end

-- up to 3 notes for an action name ("Sword Madrigal"): the full name counts most, then its words; the mate's job note gets a nudge
function R.for_action(action, job)
    action = tostring(action or '')
    if action == '' then return {} end
    job = tostring(job or ''):upper()
    local key = 'act:' .. action:lower() .. '|' .. job
    if R.memo[key] then return R.memo[key] end
    local full, words = action:lower(), words_of(action)
    local terms = { full }
    for _, w in ipairs(words) do terms[#terms + 1] = w end
    local scored = {}
    for _, n in ipairs(R.notes) do
        local score = 0
        if find_plain(n.lower, full) then score = score + 10 end
        for _, w in ipairs(words) do if find_plain(n.lower, w) then score = score + 2 end end
        if score > 0 and job ~= '' and n.folder == 'Jobs' and n.stem:upper() == job then score = score + 1 end
        if score > 0 then scored[#scored + 1] = { n = n, score = score } end
    end
    R.memo[key] = ranked(scored, terms)
    return R.memo[key]
end

-- ---------------------------------------------------------------- UI (ImGui), read only
local function draw_list(g, theme, label, list)
    local open = true
    if g.CollapsingHeader then
        open = g.CollapsingHeader(label)
    else
        if g.TextColored then g.TextColored(theme.gold, label) else g.Text(label) end
    end
    if not open then return end
    local muted, sec, txt = theme.muted or theme.secondary, theme.secondary, theme.text or theme.secondary
    local function line(col, s)
        if g.TextColored then g.TextColored(col, s) else g.Text(s) end
    end
    if not R.found then
        line(muted, 'Obsidian vault not found')
        return
    end
    if #list == 0 then
        line(muted, 'No notes in Jobs or Mobs for this.')
        return
    end
    local pushed = false
    if g.PushTextWrapPos then g.PushTextWrapPos(0) pushed = true end
    local ok, err = pcall(function()
        for _, r in ipairs(list) do
            line(theme.gold or txt, r.title .. (r.source and r.source ~= '' and ('  (' .. r.source .. ')') or ''))
            line(sec, r.excerpt ~= '' and r.excerpt or '(empty note)')
            line(muted, r.path)
        end
    end)
    if pushed and g.PopTextWrapPos then g.PopTextWrapPos() end
    if not ok then error(err, 0) end
end

-- the mate card: notes for her job
function R.draw_mate(g, theme, mate)
    if not R.on or not g or not mate or not mate.job then return end
    if not R.loaded then R.load(R.addonPath, R.override) end
    draw_list(g, theme, 'References: ' .. tostring(mate.job):upper() .. '##gr-refs-mate', R.found and R.for_job(mate.job) or {})
end

-- the Selected gambit editor: notes for its action
function R.draw_action(g, theme, actionName, job)
    if not R.on or not g or not actionName or actionName == '' then return end
    if not R.loaded then R.load(R.addonPath, R.override) end
    draw_list(g, theme, 'References: ' .. tostring(actionName) .. '##gr-refs-act', R.found and R.for_action(actionName, job) or {})
end

-- the window was opened: read the vault again (cached until the next open)
function R.on_open()
    if R.on then pcall(R.load, R.addonPath, R.override) end
end

return R
