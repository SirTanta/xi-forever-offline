--[[
gio_util.lua: small shared helpers for the Gear Gambits import / export code (gear_io/). Pure Lua, no game calls.
]]

local U = {}

function U.trim(s) return (tostring(s or ''):gsub('^%s+', ''):gsub('%s+$', '')) end

-- a stable text hash (two 32-bit sums, no bit library needed): the same text gives the same 16 hex digits
function U.hash(text)
    text = tostring(text or '')
    local a, b = 5381, 52711
    for i = 1, #text do
        local c = text:byte(i)
        a = (a * 33 + c) % 4294967296
        b = (b * 31 + c * (i % 251 + 1)) % 4294967296
    end
    return string.format('%08x%08x', a, b)
end

function U.lower(s) return tostring(s or ''):lower() end

-- ---------------------------------------------------------------- jobs
U.JOBS = { 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG', 'SAM', 'NIN', 'DRG', 'SMN', 'BLU', 'COR', 'PUP', 'DNC', 'SCH', 'GEO', 'RUN' }
U.JOB_SET = {}
for _, j in ipairs(U.JOBS) do U.JOB_SET[j] = true end
local LONG = { warrior = 'WAR', monk = 'MNK', whitemage = 'WHM', blackmage = 'BLM', redmage = 'RDM', thief = 'THF', paladin = 'PLD', darkknight = 'DRK',
    beastmaster = 'BST', bard = 'BRD', ranger = 'RNG', samurai = 'SAM', ninja = 'NIN', dragoon = 'DRG', summoner = 'SMN', bluemage = 'BLU',
    corsair = 'COR', puppetmaster = 'PUP', dancer = 'DNC', scholar = 'SCH', geomancer = 'GEO', runefencer = 'RUN' }

-- 'RDM', 'rdm', 'Red Mage', 'redmage' -> 'RDM', or nil
function U.job_code(s)
    if type(s) ~= 'string' then return nil end
    local up = s:upper()
    if U.JOB_SET[up] then return up end
    return LONG[(s:lower():gsub('[%s_%-]', ''))]
end

-- a file name -> { char, job, ext, stem }. Accepts Name_JOB.ext, Name-JOB.ext, JOB.ext, Name.ext (also long job names).
function U.parse_filename(name)
    name = (tostring(name or ''):gsub('^.*[/\\]', ''))
    local stem, ext = name:match('^(.*)%.(%w+)$')
    if not stem then return { stem = name, ext = '' } end
    local out = { stem = stem, ext = ext:lower() }
    local char, jobtxt = stem:match('^(.-)[_%-]([%a%s]+)$')
    if char and char ~= '' and U.job_code(jobtxt) then out.char, out.job = char, U.job_code(jobtxt) return out end
    local j = U.job_code(stem)
    if j then out.job = j return out end
    -- Name_JOB_20261123 (an export stamp)
    local c2, j2 = stem:match('^(.-)[_%-](%a%a%a)[_%-]%d+$')
    if c2 and U.job_code(j2) then out.char, out.job = c2, U.job_code(j2) return out end
    if stem ~= '' and not stem:find('[_%-%s]') then out.char = stem end
    return out
end

-- a path -> { char, job, ext, stem }: the file name, and for a LuAshitacast profile (<Char>_<ServerId>/<JOB>.lua) the character from the folder
function U.parse_path(path)
    path = (tostring(path or ''):gsub('\\', '/'))
    local info = U.parse_filename(path)
    if not info.char then
        local dir = path:match('([^/]+)/[^/]+$')
        local c = dir and dir:match('^(.+)_%d+$')
        if c then info.char = c end
    end
    return info
end

-- ---------------------------------------------------------------- lists
function U.copy(t, depth)
    depth = depth or 0
    if type(t) ~= 'table' or depth > 20 then return t end
    local c = {}
    for k, v in pairs(t) do c[k] = U.copy(v, depth + 1) end
    return c
end

function U.sorted_keys(t)
    local ks = {}
    for k in pairs(t or {}) do ks[#ks + 1] = k end
    table.sort(ks, function(a, b) return tostring(a):lower() < tostring(b):lower() end)
    return ks
end

function U.push_unique(list, v)
    for _, x in ipairs(list) do if x == v then return false end end
    list[#list + 1] = v
    return true
end

-- every quoted string literal in a piece of Lua source (single or double quotes), in order and without duplicates
function U.literals(src)
    local out, seen = {}, {}
    src = tostring(src or ''):gsub('%-%-%[(=*)%[.-%]%1%]', ''):gsub('%-%-[^\n]*', '')
    for _, body in src:gmatch('(["\'])(.-)%1') do
        if body ~= '' and #body < 60 and not seen[body] then seen[body] = true out[#out + 1] = body end
    end
    return out
end

-- the source of the Lua function `fn` (a slice of `src`), from debug info; nil when unknown
function U.function_source(src, fn)
    if not debug or not debug.getinfo then return nil end
    local ok, info = pcall(debug.getinfo, fn, 'S')
    if not ok or type(info) ~= 'table' or not info.linedefined or info.linedefined <= 0 then return nil end
    local lines, n = {}, 0
    for ln in (src .. '\n'):gmatch('(.-)\r?\n') do
        n = n + 1
        if n >= info.linedefined and n <= info.lastlinedefined then lines[#lines + 1] = ln end
        if n > info.lastlinedefined then break end
    end
    return table.concat(lines, '\n')
end

-- 'Savage Blade' -> 'savageblade' (for loose name matching)
function U.key(s) return (tostring(s or ''):lower():gsub('[^%w]', '')) end

-- a set name never holds a + (A+B means the combine of A and B)
function U.safe_name(name) return (tostring(name or ''):gsub('%+', ' plus ')) end

U.TOWNS = { 'Windurst Woods', 'Windurst Waters', 'Windurst Walls', 'Port Windurst', 'Bastok Markets', 'Bastok Mines', 'Metalworks', 'Port Bastok',
    "Southern San d'Oria", "Northern San d'Oria", "Port San d'Oria", "Chateau d'Oraguille", "Ru'Lude Gardens", 'Upper Jeuno', 'Lower Jeuno',
    'Port Jeuno', 'Western Adoulin', 'Eastern Adoulin', 'Aht Urhgan Whitegate', 'Nashmau', 'Tavnazian Safehold', 'Selbina', 'Mhaura', 'Kazham',
    'Norg', 'Rabao', 'Heavens Tower' }

-- effect names the Gear Gambit List knows (gr_gear_lists.lua BUFF_IDS) -> the display name
U.BUFFS = { SLEEP = 'Sleep', POISON = 'Poison', PARALYSIS = 'Paralysis', BLINDNESS = 'Blindness', SILENCE = 'Silence', PETRIFICATION = 'Petrification',
    CURSE = 'Curse', STUN = 'Stun', BIND = 'Bind', WEIGHT = 'Weight', SLOW = 'Slow', CHARM = 'Charm', DOOM = 'Doom', AMNESIA = 'Amnesia',
    TERROR = 'Terror', PLAGUE = 'Plague', HASTE = 'Haste', STONESKIN = 'Stoneskin', PROTECT = 'Protect', SHELL = 'Shell', REGEN = 'Regen',
    REFRESH = 'Refresh', INVISIBLE = 'Invisible', SNEAK = 'Sneak', PHALANX = 'Phalanx' }

-- 'Doom' / 'doom' / 'DOOM' -> 'DOOM' when it is a known effect, else nil
function U.effect_id(name)
    local up = tostring(name or ''):upper():gsub('[^%w]', '')
    if U.BUFFS[up] then return up end
    return nil
end

U.SKILLS = { 'Healing Magic', 'Divine Magic', 'Enhancing Magic', 'Enfeebling Magic', 'Elemental Magic', 'Dark Magic', 'Ninjutsu', 'Singing',
    'Summoning Magic', 'Blue Magic', 'Geomancy' }
local SKILL_SYN = { singing = 'Singing', summoning = 'Summoning Magic', ninjutsu = 'Ninjutsu', geomancy = 'Geomancy', blue = 'Blue Magic',
    healing = 'Healing Magic', divine = 'Divine Magic', enhancing = 'Enhancing Magic', enfeebling = 'Enfeebling Magic', elemental = 'Elemental Magic',
    dark = 'Dark Magic', bluemagic = 'Blue Magic', summoningmagic = 'Summoning Magic', healingmagic = 'Healing Magic', divinemagic = 'Divine Magic',
    enhancingmagic = 'Enhancing Magic', enfeeblingmagic = 'Enfeebling Magic', elementalmagic = 'Elemental Magic', darkmagic = 'Dark Magic' }
-- 'Healing Magic', 'HealingMagic', 'healing' -> 'Healing Magic', or nil
function U.skill_name(s) return SKILL_SYN[U.key(s)] end

return U
