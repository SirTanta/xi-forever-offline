--[[
xk_gear_clear.lua (xikit): the NEW and CLEAR of the Gear Editor, PURE data logic shared by the main window (player and mates) and Squads.

A BUCKET is one job of one player or mate: { sets = { [name] = set }, modes = { [mode] = value } }. Everything here touches ONE bucket; the other jobs and the
other mates have their own buckets and are never reached.

  C.NEW_NAMES                      the names NEW offers, in order (no typing needed)
  C.next_name(bucket, wanted)      the first name of `wanted` (default C.NEW_NAMES) the bucket does not have, else 'New set', 'New set 2', ...
  C.new_set(bucket, name) -> name  creates an EMPTY set with that name (or the next free default)
  C.ask_text(job, who)             'Clear all PLD gear sets for the player? A backup is kept.'
  C.clear(bucket, backups, key) -> backup | nil    wipes sets and modes of the bucket; the backup (a deep copy) is kept in backups[key]
  C.can_undo(backups, key) / C.undo(bucket, backups, key) -> bool       put the cleared sets and modes back; the backup is used up
  C.is_empty(bucket)               true when the bucket has no sets
  C.next_step(bucket)              the offer after a clear: { 'Templates', 'Import', 'New set' }
]]

local C = { VERSION = 1 }

C.NEW_NAMES = { 'Idle', 'Engaged', 'Engaged.Acc', 'Engaged.DT', 'Idle.DT', 'Refresh', 'Town', 'Resting', 'FastCast', 'Midcast.Macc', 'WS', 'JA' }

local function has(bucket, name)
    if type(bucket.sets) ~= 'table' then return false end
    local want = tostring(name):lower()
    for k in pairs(bucket.sets) do if tostring(k):lower() == want then return true end end
    return false
end

-- The sets of each job, made empty in one press: one set per moment that job has, up to level 75. The NAME says when a set is worn
-- (gr_gear_lists.lua L.auto): Idle / Engaged / WS by the moment, JA.<ability> and WS.<weapon skill> for that one action, a family name
-- (Step, Roll, Jump...) for every ability of the family, Buff.<effect> while the effect is on you.
local MELEE = 'Idle|Idle.DT|Engaged|Engaged.Acc|Engaged.DT|WS|Waltz'
local MAGE = 'Idle|Idle.DT|Refresh|Resting|FastCast|Midcast'
local CURE = 'Healing|Healing.Self'
local function names(...)
    local out, seen = {}, {}
    for _, list in ipairs({ ... }) do
        for n in list:gmatch('[^|]+') do
            if not seen[n] then seen[n] = true out[#out + 1] = n end
        end
    end
    return out
end
-- a prefixed run: pre('JA.', 'Boost|Dodge') = 'JA.Boost|JA.Dodge'
local function pre(prefix, list) return (list:gsub('[^|]+', prefix .. '%0')) end
local function ja(list) return pre('JA.', list) end
local function ws(list) return pre('WS.', list) end

C.JOB_NAMES = {
    WAR = names(MELEE, 'Enmity', ja("Berserk|Aggressor|Warcry|Defender|Retaliation|Mighty Strikes|Tomahawk|Warrior's Charge"),
        ws("Raging Rush|King's Justice|Steel Cyclone|Rampage|Decimation")),
    MNK = names(MELEE, ja('Boost|Chakra|Chi Blast|Focus|Dodge|Counterstance|Footwork|Formless Strikes|Hundred Fists|Mantra'),
        ws("Howling Fist|Dragon Kick|Asuran Fists|Ascetic's Fury")),
    WHM = names(MAGE, CURE, 'Curaga|Cursna|Regen|Barspell|Stoneskin|Aquaveil|Enhancing|Enfeebling|Divine|Engaged|WS',
        ja('Benediction|Divine Seal|Afflatus Solace|Afflatus Misery|Devotion|Martyr'), ws('Hexa Strike|Black Halo')),
    BLM = names(MAGE, 'Elemental|Midcast.Macc|Enfeebling|Dark|Drain|Aspir|Stun|Stoneskin|Obi', ja('Manafont|Elemental Seal')),
    RDM = names(MAGE, CURE, 'Elemental|Midcast.Macc|Enfeebling|Enhancing|Phalanx|Stoneskin|Dark|Obi|Engaged|Engaged.Acc|Engaged.DT|WS',
        ja('Chainspell|Convert|Composure'), ws('Savage Blade|Chant du Cygne|Evisceration')),
    THF = names(MELEE, 'Preshot|RA|Buff.Sneak Attack|Buff.Trick Attack',
        ja('Steal|Mug|Flee|Hide|Perfect Dodge|Feint|Accomplice|Collaborator'), ws('Evisceration|Shark Bite|Dancing Edge')),
    PLD = names(MELEE, 'Enmity|FastCast|Midcast', CURE, 'Cover|Divine|Phalanx|Refresh',
        ja('Sentinel|Rampart|Shield Bash|Holy Circle|Fealty|Invincible|Chivalry|Majesty'),
        ws('Atonement|Chant du Cygne|Savage Blade|Spirits Within|Swift Blade')),
    DRK = names(MELEE, 'FastCast|Midcast|Dark|Drain|Aspir|Stun|Elemental|Enfeebling',
        ja('Blood Weapon|Last Resort|Souleater|Weapon Bash|Arcane Circle|Dark Seal|Diabolic Eye|Consume Mana'),
        ws('Guillotine|Cross Reaper|Spiral Hell|Spinning Slash')),
    BST = names(MELEE, ja('Reward|Call Beast|Charm|Sic|Familiar|Feral Howl|Killer Instinct'), ws('Rampage|Decimation|Mistral Axe')),
    BRD = names(MAGE, 'Singing|Ballad|Minuet|March|Madrigal|Mazurka|Paeon|Prelude|Minne|Mambo|Etude|Carol|Lullaby|Elegy|Requiem|Threnody|Finale',
        CURE, 'Engaged|WS', ja('Soul Voice|Nightingale|Troubadour|Pianissimo'), ws('Evisceration')),
    RNG = names(MELEE, 'Preshot|RA|RA.High|Buff.Barrage',
        ja('Eagle Eye Shot|Barrage|Sharpshot|Scavenge|Shadowbind|Camouflage|Velocity Shot|Unlimited Shot|Flashy Shot|Stealth Shot'),
        ws('Slug Shot|Sidewinder|Arching Arrow')),
    SAM = names(MELEE, 'Preshot|RA|Buff.Seigan',
        ja('Meditate|Third Eye|Hasso|Seigan|Sekkanoki|Meikyo Shisui|Warding Circle|Blade Bash|Shikikoyo'),
        ws('Tachi: Gekko|Tachi: Kasha|Tachi: Yukikaze|Tachi: Rana')),
    NIN = names(MELEE, 'FastCast|Midcast|Utsusemi|Ninjutsu|Preshot|RA', ja('Yonin|Innin|Sange|Mijin Gakure'),
        ws('Blade: Jin|Blade: Ku|Blade: Kamu|Blade: Retsu')),
    DRG = names(MELEE, 'Jump|Midcast', ja("High Jump|Angon|Call Wyvern|Spirit Link|Spirit Surge|Ancient Circle|Deep Breathing"),
        ws('Penta Thrust|Wheeling Thrust|Drakesbane|Impulse Drive')),
    SMN = names(MAGE, 'BloodPact', CURE, ja('Astral Flow|Elemental Siphon|Assault|Release')),
    BLU = names(MELEE, 'FastCast|Midcast|BlueMagic', CURE, 'Buff.Chain Affinity|Buff.Burst Affinity',
        ja('Azure Lore|Diffusion|Convergence'), ws('Savage Blade|Expiacion|Chant du Cygne')),
    COR = names(MELEE, 'Preshot|RA|Roll|QuickDraw', ja('Wild Card|Random Deal|Fold|Snake Eye'),
        ws('Slug Shot|Leaden Salute|Evisceration|Savage Blade')),
    PUP = names(MELEE, 'Maneuver', ja('Overdrive|Activate|Repair|Deploy|Role Reversal|Ventriloquy'),
        ws('Asuran Fists|Stringing Pummel|Howling Fist')),
    DNC = names(MELEE, 'Step|Samba|Jig|Flourish', ja('Trance|No Foot Rise|Fan Dance|Saber Dance|Contradance'),
        ws('Evisceration|Dancing Edge|Shark Bite')),
    SCH = names(MAGE, CURE, 'Elemental|Midcast.Macc|Enfeebling|Enhancing|Regen|Stoneskin|Dark|Obi|Buff.Sublimation', ja('Tabula Rasa')),
    GEO = names(MAGE, CURE, 'Geomancy|Elemental|Enfeebling|Dark|Obi', ja('Bolster|Full Circle|Life Cycle')),
    RUN = names(MELEE, 'Enmity|FastCast|Midcast|Enhancing|Phalanx|Regen',
        ja('Vallation|Valiance|Pflug|Swordplay|Embolden|Gambit|Rayke|Lunge|Swipe|Battuta|Elemental Sforzo|Vivacious Pulse'),
        ws('Ground Strike|Spinning Slash')),
}

-- the Live view's set pickers of a fresh job (the same keys gr_gear.lua writes): { key, set }. Each names what Auto would wear, so the
-- pickers show it and the player changes it there.
C.JOB_PICKS = {
    { '@pick:Offense:Normal', 'Engaged' }, { '@pick:Offense:Acc', 'Engaged.Acc' }, { '@pick:Offense:DT', 'Engaged.DT' },
    { '@pick:Idle:Normal', 'Idle' }, { '@pick:Idle:DT', 'Idle.DT' }, { '@pick:Idle:Refresh', 'Refresh' },
    { '@pick:CastStart:Normal', 'FastCast' },
}

-- makes every set of the job the bucket does not have yet (empty), returns how many and the first one made. A picker is filled in only for a
-- set made now, and never over a choice already there.
function C.job_sets(bucket, job)
    bucket.sets = bucket.sets or {}
    local made, first, new = 0, nil, {}
    for _, name in ipairs(C.JOB_NAMES[tostring(job or ''):upper()] or names(MELEE)) do
        if not has(bucket, name) then
            bucket.sets[name] = {}
            new[name] = true
            made, first = made + 1, first or name
        end
    end
    for _, p in ipairs(C.JOB_PICKS) do
        if new[p[2]] then
            bucket.modes = bucket.modes or {}
            if bucket.modes[p[1]] == nil then bucket.modes[p[1]] = p[2] end
        end
    end
    return made, first
end

local function deep(t)
    if type(t) ~= 'table' then return t end
    local o = {}
    for k, v in pairs(t) do o[k] = deep(v) end
    return o
end
C.deep = deep


function C.next_name(bucket, wanted)
    for _, n in ipairs(wanted or C.NEW_NAMES) do
        if not has(bucket, n) then return n end
    end
    local i = 1
    local name = 'New set'
    while has(bucket, name) do
        i = i + 1
        name = 'New set ' .. i
    end
    return name
end

function C.new_set(bucket, name)
    bucket.sets = bucket.sets or {}
    if name == nil or name == '' or has(bucket, name) then name = C.next_name(bucket) end
    bucket.sets[name] = {}
    return name
end

function C.ask_text(job, who)
    return string.format('Clear all %s gear sets for %s? A backup is kept.', tostring(job or '?'), tostring(who or '?'))
end

function C.is_empty(bucket)
    return bucket == nil or next(bucket.sets or {}) == nil
end

function C.clear(bucket, backups, key)
    if type(bucket) ~= 'table' or backups == nil or key == nil then return nil end
    local backup = { sets = deep(bucket.sets or {}), modes = deep(bucket.modes or {}), at = os.time() }
    backups[key] = backup
    bucket.sets = {}
    bucket.modes = {}
    return backup
end

function C.can_undo(backups, key) return backups ~= nil and backups[key] ~= nil end

function C.undo(bucket, backups, key)
    local b = backups and backups[key]
    if not (b and bucket) then return false end
    bucket.sets, bucket.modes = deep(b.sets), deep(b.modes)
    backups[key] = nil
    return true
end

function C.next_step() return { 'Templates', 'Import', 'New set' } end

return C
