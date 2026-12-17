--[[
gr_menu.lua: the vocabulary data behind the add / edit menus, the menus generated from it, the plain sentence of a rule, the hard
rules (V1..), the stepper arithmetic and the snap-in timing. Pure Lua, no ImGui: the editor draws what this returns.

  * No menu entry is written by hand in the editor: adding an entry to V.TARGETS / V.CONDS / V.ACTIONS adds it to the menu, with
    its colour, its stepper, its filtering and its sentence. Ids the vocabulary has but this table does not describe are made
    from tools/presets/vocab_ids.json at build time (V.IDS) as plain entries, so every id is reachable.
  * An entry with `legacy` is something the Rule Set save path (!gsq) can carry today; an entry without is an engine rule and is
    offered only when the engine has the `!gown rule` commands (ctx.ruleCmds). Nothing is offered that cannot be run.
  * Nothing here is drawn or sent. Menu.build is cached by the caller (rebuilt when job, level, catalog or flags change).
]]

local V = {}

-- ---------------------------------------------------------------- data
-- group: foe / ally / self (the colour of the target). common + rank: the short list (at most 4 shown, the rest under `more`).
V.TARGETS = {
    { id = 'foe_party_target', label = 'Foe: party target', group = 'foe', legacy = 'TARGET', common = true, rank = 1 },
    { id = 'foe_casting', label = 'Foe: casting', group = 'foe', common = true, rank = 2 },
    { id = 'foe_extra_unclaimed', label = 'Foe: unclaimed', group = 'foe', common = true, rank = 3 },
    { id = 'foe_nearest', label = 'Foe: nearest', group = 'foe' },
    { id = 'foe_any', label = 'Foe: any', group = 'foe' },
    { id = 'foe_extra_aggro', label = 'Foe: on an ally', group = 'foe' },
    { id = 'foe_on_self', label = 'Foe: on me', group = 'foe' },
    { id = 'foe_on_leader', label = 'Foe: on the leader', group = 'foe' },
    { id = 'foe_hp_low', label = 'Foe: lowest HP', group = 'foe' },
    { id = 'foe_hp_high', label = 'Foe: highest HP', group = 'foe' },
    { id = 'foe_pull_target', label = 'Foe: pull target', group = 'foe' },
    { id = 'foe_of_tank', label = 'Foe: tank target', group = 'foe' },
    { id = 'ally_any', label = 'Ally: any', group = 'ally', legacy = 'PARTY', common = true, rank = 1 },
    { id = 'ally_tank', label = 'Ally: tank', group = 'ally', legacy = 'TANK', common = true, rank = 2 },
    { id = 'ally_caster', label = 'Ally: mage', group = 'ally', legacy = 'CASTER', common = true, rank = 3 },
    { id = 'ally_foe_target', label = 'Ally: has aggro', group = 'ally', legacy = 'TOP_ENMITY', common = true, rank = 4 },
    { id = 'ally_melee', label = 'Ally: melee', group = 'ally', legacy = 'MELEE' },
    { id = 'ally_ranged', label = 'Ally: ranged', group = 'ally', legacy = 'RANGED' },
    { id = 'ally_leader', label = 'Ally: the master', group = 'ally', legacy = 'MASTER', mateOnly = true },
    { id = 'ally_lowest_hp', label = 'Ally: lowest HP', group = 'ally' },
    { id = 'ally_lowest_mp', label = 'Ally: lowest MP', group = 'ally' },
    { id = 'ally_ko', label = 'Ally: knocked out', group = 'ally' },
    { id = 'ally_healer', label = 'Ally: healer', group = 'ally' },
    { id = 'ally_member', label = 'Ally: by job', group = 'ally' },
    { id = 'ally_partner', label = 'Ally: partner', group = 'ally' },
    { id = 'ally_out_of_range', label = 'Ally: out of range', group = 'ally',
      args = { { name = 'yalms', kind = 'yalms', min = 1, max = 25, step = 0.5, default = 12 } } },
    { id = 'party_area', label = 'Ally: the area', group = 'ally',
      args = { { name = 'yalms', kind = 'yalms', min = 1, max = 25, step = 0.5, default = 10 } } },
    { id = 'self', label = 'Self', group = 'self', legacy = 'SELF', common = true, rank = 1 },
    { id = 'self_pet', label = 'Self: pet', group = 'self' },
}

local PCT = { name = 'n', kind = 'percent', min = 1, max = 99, step = 5, default = 50 }
local TP = { name = 'n', kind = 'tp', min = 0, max = 3000, step = 100, default = 1000 }
local EFFECT = { name = 'effect', kind = 'effect' }

-- kinds: the target kinds the condition fits (nil = all). needTarget: the legacy target it needs (the server's rule).
V.CONDS = {
    { id = 'always', label = 'Always', group = 'Resources', legacy = 'ALWAYS', common = true, rank = 0 },
    { id = 'hp_below', label = 'HP below', group = 'Resources', legacy = 'HPP_LT', args = { PCT }, common = true, rank = 1 },
    { id = 'hp_above', label = 'HP at least', group = 'Resources', legacy = 'HPP_GTE', args = { PCT } },
    { id = 'mp_below', label = 'MP below', group = 'Resources', legacy = 'MPP_LT', args = { PCT }, common = true, rank = 2 },
    { id = 'mp_above', label = 'MP at least', group = 'Resources', legacy = 'MPP_GTE', args = { PCT } },
    { id = 'tp_at_least', label = 'TP at least', group = 'Resources', legacy = 'TP_GTE', args = { TP }, common = true, rank = 3 },
    { id = 'tp_below', label = 'TP below', group = 'Resources', legacy = 'TP_LT', args = { TP } },
    { id = 'has_status', label = 'Has effect', group = 'Status', legacy = 'STATUS', args = { EFFECT } },
    { id = 'missing_status', label = 'Missing effect', group = 'Status', legacy = 'NOT_STATUS', args = { EFFECT }, common = true, rank = 1 },
    { id = 'holds_hate', label = 'Holds the foe\'s attention', group = 'Fight', legacy = 'HAS_TOP_ENMITY', common = true, rank = 1 },
    { id = 'holds_hate', label = 'Does not hold the attention', group = 'Fight', legacy = 'NOT_HAS_TOP_ENMITY', neg = true },
    { id = 'foe_casting', label = 'Foe is casting', group = 'Foe', legacy = 'CASTING_MA', needTarget = 'TARGET', kinds = { 'foe' } },
    { id = 'foe_readying', label = 'Foe is readying a weapon skill', group = 'Foe', legacy = 'READYING_WS', needTarget = 'TARGET', kinds = { 'foe' } },
    { id = 'foe_readying', label = 'Foe is readying a special move', group = 'Foe', legacy = 'READYING_MS', needTarget = 'TARGET', kinds = { 'foe' } },
    { id = 'foe_readying', label = 'Foe is readying a job ability', group = 'Foe', legacy = 'READYING_JA', needTarget = 'TARGET', kinds = { 'foe' } },
    { id = 'no_shadows', label = 'No shadows', group = 'Status', kinds = { 'ally', 'self' } },
    { id = 'foe_within', label = 'Foe within', group = 'Position', kinds = { 'foe' },
      args = { { name = 'yalms', kind = 'yalms', min = 1, max = 25, step = 0.5, default = 8 } } },
}

-- The defined-value conditions (every value is its own selectable line, never a free N). One entry per value,
-- each with its own id and no argument; the values are the ones in gown_rows.lua R.DEFINED / R.STATUS_GROUPS (tests/engine/test_new_conditions.py
-- keeps the copies equal). `help` is the '? left' text (90 characters at most), the same sentence tools/condense/data_help.py writes.
V.DEFINED = {
    party_hurt = { counts = { 2, 3, 4 }, pcts = { 75, 50 } },
    self_tp_under = { 1000, 2000, 3000 },
    foe_near_camp = { 12, 15, 20 },
    party_ko = { 1, 2 },
    foe_count = { 2, 3 },
    -- `Foe: is <family>`: the xi.ecosystem keys, the same list as gown_rows.lua R.DEFINED.foe_family
    foe_family = { 'AMORPH', 'AQUAN', 'ARCANA', 'ARCHAIC_MACHINE', 'BEAST', 'BEASTMEN', 'BIRD', 'DEMON', 'DRAGON', 'ELEMENTAL', 'EMPTY', 'HUMANOID', 'LIZARD', 'LUMINIAN', 'LUMINION', 'PLANTOID', 'SUPREME_BEINGS', 'UNDEAD', 'VERMIN', 'VORAGEAN', 'STRUCTURES', 'WEAPONS' },
}
local function add_defined()
    local list = V.CONDS
    list[#list + 1] = { id = 'skillchain_open', label = 'Skillchain open', group = 'Fight',
                        help = 'Target a foe while a skillchain window is open.' }
    for _, count in ipairs(V.DEFINED.party_hurt.counts) do
        for _, pct in ipairs(V.DEFINED.party_hurt.pcts) do
            list[#list + 1] = { id = string.format('party_hurt_%d_%d', count, pct), label = string.format('Party: %d+ allies HP < %d%%', count, pct),
                                group = 'Party', help = string.format('Target an ally when %d or more party members are below %d%% HP.', count, pct) }
        end
    end

    for _, tp in ipairs(V.DEFINED.self_tp_under) do
        list[#list + 1] = { id = 'self_tp_under_' .. tp, label = string.format('Self: TP < %d', tp), group = 'Resources', kinds = { 'self' },
                            help = string.format('Target yourself when TP is below %d.', tp) }
    end

    list[#list + 1] = { id = 'status_erasable', label = 'Ally: status = Erasable', group = 'Status', kinds = { 'ally', 'self' },
                        help = 'Target an ally with an erasable effect (Slow, Weight, Elegy and so on).' }
    list[#list + 1] = { id = 'status_curable', label = 'Ally: status = Curable', group = 'Status', kinds = { 'ally', 'self' },
                        help = 'Target an ally with a curable effect (Poison, Paralysis, Blind, Silence and so on).' }
    list[#list + 1] = { id = 'foe_readying_move', label = 'Foe: readying a move', group = 'Foe', kinds = { 'foe' },
                        help = 'Target a foe that is readying a move.' }
    list[#list + 1] = { id = 'foe_casting', label = 'Foe: casting', group = 'Foe', kinds = { 'foe' },
                        help = 'Target a foe that is casting a spell.' }
    list[#list + 1] = { id = 'foe_action', label = 'Foe: casting or readying', group = 'Foe', kinds = { 'foe' },
                        help = 'Target a foe that is casting a spell or readying a move.' }

    -- round 2 (the 61 'Need <job>' rows). `mateOnly`: the player cannot read it (a camp, an enmity table, a pull target).
    -- KO counts are squad mates only: when the player is KO'd the server despawns the squad, so that case is 'squad despawns', never a row.
    for _, n in ipairs(V.DEFINED.foe_near_camp) do
        list[#list + 1] = { id = 'foe_near_camp_' .. n, label = string.format('Foe: near camp (%d yalms)', n), group = 'Foe', mateOnly = true,
                            help = string.format('Target when the foe is within %d yalms of the camp spot.', n) }
    end

    list[#list + 1] = { id = 'in_town', label = 'Self: in town', group = 'Position', kinds = { 'self' },
                        help = 'Target yourself while you are in a city.' }
    list[#list + 1] = { id = 'foe_hate_rising', label = 'Foe: hate rising', group = 'Foe', mateOnly = true,
                        help = 'Target when a member other than the tank just moved up a hate step on the foe.' }
    list[#list + 1] = { id = 'foe_unclaimed', label = 'Foe: unclaimed', group = 'Foe',
                        help = 'Target when the foe is not claimed by anyone.' }
    list[#list + 1] = { id = 'pull_target_found', label = 'Foe: pull target', group = 'Foe', mateOnly = true,
                        help = 'Target when a clean foe is there to pull around the camp spot.' }
    for _, n in ipairs(V.DEFINED.party_ko) do
        list[#list + 1] = { id = 'party_ko_' .. n, label = string.format('Party: %d+ allies KO', n), group = 'Party',
                            help = string.format('Target when %d or more squad mates are knocked out.', n) }
    end

    for _, n in ipairs(V.DEFINED.foe_count) do
        list[#list + 1] = { id = 'foe_count_' .. n, label = string.format('Foe: %d+ foes', n), group = 'Foe',
                            help = string.format('Target when %d or more foes are fighting the party.', n) }
    end

    -- the family lines: an ability that only helps against one family (Holy Circle: undead) fires only when the foe is that family
    for _, family in ipairs(V.DEFINED.foe_family) do
        local name = family:lower():gsub('_', ' '):gsub('(%a)(%a*)', function(a, b) return a:upper() .. b end)
        list[#list + 1] = { id = 'foe_is_' .. family:lower(), label = 'Foe: is ' .. name, group = 'Foe',
                            help = string.format('Target when the foe is %s %s.', name:match('^[AEIOUaeiou]') and 'an' or 'a', name) }
    end
end
add_defined()

-- The battlefield lines (Battlefield Gambits, core/server/gown_battle.lua): 'Battle:' and 'Foe:' lines, one per value, generated from gr_encounters.lua (itself
-- generated from the engine's data), so the menu offers exactly what the engine knows. They read the server's battlefield: only a mate can use them.
local okEnc, ENC = pcall(require, 'gr_encounters')
V.ENCOUNTERS = okEnc and type(ENC) == 'table' and ENC or nil
local function add_battle()
    if V.ENCOUNTERS == nil then return end
    local list, E = V.CONDS, V.ENCOUNTERS
    local function add(id, label, group, help)
        list[#list + 1] = { id = id, label = label, group = group, mateOnly = true, help = help }
    end

    add('battle_in_any', 'Battle: in a battlefield', 'Battle', 'When you are inside a battlefield (a BCNM, a Genkai fight).')
    for _, e in ipairs(E.encounters) do
        add('battle_in_' .. e.key, 'Battle: in ' .. e.name, 'Battle', 'When you are inside ' .. e.name .. ' (' .. e.where .. ').')
    end

    for _, n in ipairs(E.boss_hp) do
        add('battle_boss_hp_' .. n, string.format('Battle: boss HP < %d%%', n), 'Battle', string.format("When the fight's boss is under %d%% HP.", n))
    end

    add('battle_phase_2', 'Battle: phase 2', 'Battle', "When the boss passed its first HP step (the fight's own steps).")
    add('battle_phase_3', 'Battle: phase 3', 'Battle', "When the boss passed its second HP step (the fight's own steps).")
    add('battle_adds_up', 'Battle: adds up', 'Battle', "When one or more of the fight's adds are alive.")
    for _, n in ipairs(E.adds) do
        add('battle_adds_' .. n, string.format('Battle: %d+ adds', n), 'Battle', string.format("When %d or more of the fight's adds are alive.", n))
    end

    for _, sec in ipairs(E.time_left) do
        add('battle_time_left_' .. sec, string.format('Battle: time left < %d s', sec), 'Battle', string.format('When less than %d seconds are left in the battlefield.', sec))
    end

    add('foe_changed_form', 'Foe: changed form', 'Foe', 'When the boss just changed form (a new look or a new body).')
    for _, b in ipairs(E.bosses) do
        add('foe_is_' .. b.key, 'Foe: is ' .. b.label, 'Foe', 'When the foe you fight is ' .. b.label .. '.')
    end

    for _, m in ipairs(E.moves) do
        add('foe_readying_' .. m.key, 'Foe: readying ' .. m.label, 'Foe', 'When the foe just started ' .. m.label .. '.')
    end
end
add_battle()

-- engine actions (no legacy form). targets: the target kinds the action accepts. offense: needs the hate condition.
V.ACTIONS = {
    { id = 'weapon_skill', label = 'Weapon skill (best)', group = 'Attack', targets = { 'foe' }, offense = true, common = true, rank = 1 },
    { id = 'ranged_attack', label = 'Ranged attack', group = 'Attack', targets = { 'foe' }, offense = true },
    { id = 'stand', label = 'Stand at a spot', group = 'Move', targets = { 'ally' }, mateOnly = true, move = true },
    { id = 'wait', label = 'Wait', group = 'General' },
}

-- The skillchain lines ("Complete a Skillchain", "Close with this Skillchain"). One line per value, generated from gr_sc_data.lua (itself
-- generated from the server's weapon skill properties), the same ids core/server/gown_sc_rows.lua defines. They read the server's skillchain state:
-- only a mate can use them (the player's own weapon skills are never listed).
local okSC, SCD = pcall(require, 'gr_sc_data')
V.SC = okSC and type(SCD) == 'table' and SCD or nil
local function add_skillchain()
    if V.SC == nil then return end
    local S, list, acts = V.SC, V.CONDS, V.ACTIONS
    local function cond(id, label, help, kinds)
        list[#list + 1] = { id = id, label = label, group = 'Skillchain', mateOnly = true, kinds = kinds, help = help }
    end

    local function act(id, label, help)
        acts[#acts + 1] = { id = id, label = label, group = 'Skillchain', targets = { 'foe' }, offense = true, mateOnly = true, help = help }
    end

    cond('sc_window', 'Foe: skillchain window (text rows)', 'The window of a skillchain is open; a text row can name the opener (by) and the weapon skill (ws).', { 'foe' })
    cond('sc_window_open', 'Foe: skillchain window open', 'Target a foe while a skillchain window is open (3 s after the last weapon skill, until it runs out).', { 'foe' })
    for _, job in ipairs(S.jobs) do
        cond('sc_window_open_by_' .. job:lower(), 'Foe: window opened by ' .. job, 'Target a foe while the skillchain window was opened by a ' .. job .. ' of the party.', { 'foe' })
    end

    for _, w in ipairs(S.ws) do
        cond('sc_window_open_ws_' .. w.key, 'Foe: window opened by ' .. w.label, 'Target a foe while the skillchain window was opened by ' .. w.label .. '.', { 'foe' })
    end

    for _, tp in ipairs(S.tps) do
        cond('sc_ally_ready_' .. tp, string.format('Self: TP >= %d and an ally is ready to close', tp),
             string.format('When your TP is %d or more and an ally has the TP and a weapon skill that chains with yours.', tp), { 'self' })
    end

    cond('sc_closed', 'Foe: skillchain just closed', 'Target a foe while a closed skillchain is on it: the magic burst window.', { 'foe' })
    for _, p in ipairs(S.props) do
        cond('sc_closed_' .. p.key, 'Foe: skillchain closed (' .. p.label .. ')', 'Target a foe while a ' .. p.label .. ' skillchain is on it: burst it.', { 'foe' })
    end

    act('ws_close_chain', 'WS: close the skillchain', "Use the weapon skill that makes the best skillchain with the opener's property (needs the window open and 1000 TP).")
    act('ws_open_for_any', 'WS: open for an ally', 'Open with the weapon skill that chains best with a ready ally weapon skill.')
    for _, job in ipairs(S.jobs) do
        act('ws_open_for_' .. job:lower(), 'WS: open for ' .. job, 'Open with the weapon skill that chains best with a ready ' .. job .. "'s weapon skill.")
    end

    for _, w in ipairs(S.ws) do
        act('ws_use_' .. w.key, 'WS: ' .. w.label, 'Use ' .. w.label .. ' (opens a skillchain, or closes the one that is open).')
    end

    for _, w in ipairs(S.plain or {}) do
        act('ws_use_' .. w.key, 'WS: ' .. w.label, 'Use ' .. w.label .. ' (it makes no skillchain).')
    end
end
add_skillchain()

-- the legacy action kinds: the entries are generated from the learned data (spells, abilities, families)
V.KINDS = {
    family = { id = 'cast_family', group = 'Best of', verb = 'cast the best ', named = true },
    spell = { id = 'cast_spell', group = 'Magic', verb = 'cast ', named = true },
    ja = { id = 'use_ability', group = 'Ability', verb = 'use ', named = true },
}

-- what a spell / ability name is for. A name that matches nothing fits every target.
V.ALLY_ONLY = { 'CURE', 'CURA', 'REGEN', 'PROTECT', 'SHELL', 'HASTE', 'REFRESH', 'STONESKIN', 'BLINK', 'AQUAVEIL', 'RERAISE', 'RAISE',
                'ERASE', 'POISONA', 'PARALYNA', 'BLINDNA', 'SILENA', 'STONA', 'VIRUNA', 'CURSNA', 'SNEAK', 'INVISIBLE', 'DEODORIZE',
                'PHALANX', 'BARFIRE', 'BARBLIZZARD', 'BARAERO', 'BARSTONE', 'BARTHUNDER', 'BARWATER', 'ADLOQUIUM', 'HONOR_MARCH' }
V.FOE_ONLY = { 'DIA', 'BIO', 'SLOW', 'PARALYZE', 'BLIND', 'SILENCE', 'SLEEP', 'BIND', 'GRAVITY', 'DISPEL', 'STONE', 'WATER', 'AERO', 'FIRE',
               'BLIZZARD', 'THUNDER', 'BANISH', 'HOLY', 'DRAIN', 'ASPIR', 'POISON', 'FROST', 'BURN', 'CHOKE', 'RASP', 'SHOCK', 'DROWN',
               'FLARE', 'FREEZE', 'TORNADO', 'QUAKE', 'BURST', 'FLOOD', 'ABSORB', 'ADDLE', 'DISTRACT', 'FRAZZLE' }

V.MOVE_IDS = { stand = true, face = true, move_to = true, engage = true, disengage = true, retarget = true }
V.MAX_RULES = 32

-- the closed vocabulary ids (a copy of tools/presets/vocab_ids.json canonical; a test keeps it equal)
V.IDS = {
    actions = { 'cast_spell', 'cast_family', 'use_ability', 'weapon_skill', 'sing_song', 'sing_foe', 'stand', 'face', 'move_to', 'pull_ranged',
                'ranged_attack', 'burst', 'pet_command', 'say', 'engage', 'disengage', 'wait', 'sequence', 'set_reg', 'gear', 'item', 'roll', 'hold' },
    conditions = { 'fight_on', 'fight_off', 'always', 'hp_below', 'hp_above', 'mp_below', 'mp_above', 'tp_at_least', 'tp_below', 'allies_hp_below',
                   'has_status', 'missing_status', 'status_time_under', 'song_lacks', 'no_shadows', 'no_pet', 'no_luopan', 'runes_at_least', 'holds_hate',
                   'foe_not_on_self', 'standing_still', 'is_behind', 'self_pulling', 'pull_target_set', 'foe_within', 'foe_farther', 'foe_near_camp',
                   'foe_readying', 'foe_casting', 'foe_type', 'foe_steps', 'foes_at_least', 'foe_exists', 'healer_exists', 'ally_down', 'ability_ready',
                   'hit_rate_low', 'chain_window', 'party_has_job', 'phase_is', 'reg_is', 'reg_age_at_least', 'sub_job_is', 'partner_in_position',
                   'luopan_farther', 'roll_state', 'tank_hit_hard', 'in_town', 'is_in_front', 'is_at_side', 'target_facing', 'angle_to_target_between',
                   'distance_to', 'at_camp', 'camping', 'hit_since_last', 'below_for', 'foe_hp_phase', 'ko_count_at_least', 'opening_step', 'hate_safe',
                   'skillchain_open', 'party_hurt_2_75', 'party_hurt_2_50', 'party_hurt_3_75', 'party_hurt_3_50', 'party_hurt_4_75', 'party_hurt_4_50',
                   'self_tp_under_1000', 'self_tp_under_2000', 'self_tp_under_3000', 'status_erasable', 'status_curable', 'foe_readying_move', 'foe_action',
                   'foe_near_camp_12', 'foe_near_camp_15', 'foe_near_camp_20', 'foe_hate_rising', 'foe_unclaimed', 'pull_target_found',
                   'party_ko_1', 'party_ko_2', 'foe_count_2', 'foe_count_3', 'foe_is_amorph', 'foe_is_aquan', 'foe_is_arcana', 'foe_is_archaic_machine', 'foe_is_beast', 'foe_is_beastmen',
                   'foe_is_bird', 'foe_is_demon', 'foe_is_dragon', 'foe_is_elemental', 'foe_is_empty', 'foe_is_humanoid',
                   'foe_is_lizard', 'foe_is_luminian', 'foe_is_luminion', 'foe_is_plantoid', 'foe_is_supreme_beings', 'foe_is_undead',
                   'foe_is_vermin', 'foe_is_voragean', 'foe_is_structures', 'foe_is_weapons',
                   'fighters_need_songs', 'all_in_song_range', 'party_in_area',
                   'battle_in_any', 'battle_in_wings_of_fury', 'battle_in_maat_mnk', 'battle_boss_hp_75', 'battle_boss_hp_50', 'battle_boss_hp_25',
                   'battle_boss_hp_10', 'battle_phase_2', 'battle_phase_3', 'battle_adds_up', 'battle_adds_2', 'battle_adds_3',
                   'battle_time_left_300', 'battle_time_left_120', 'battle_time_left_60', 'foe_changed_form', 'foe_is_maat', 'foe_is_colo_colo',
                   'foe_is_furies', 'foe_readying_maat_hundred_fists', 'foe_readying_maat_asuran_fists', 'foe_readying_maat_dragon_kick',
                   'foe_readying_maat_howling_fist', 'foe_readying_maat_spinning_attack', 'foe_readying_maat_backhand_blow',
                   'foe_readying_maat_one_ilm_punch', 'foe_readying_maat_tackle', 'foe_readying_maat_combo' },
    targets = { 'self', 'ally_any', 'ally_lowest_hp', 'ally_lowest_mp', 'ally_ko', 'ally_tank', 'ally_healer', 'ally_caster', 'ally_melee', 'ally_ranged',
                'ally_leader', 'ally_member', 'ally_partner', 'ally_foe_target', 'camp_spot', 'ally_out_of_range', 'self_pet', 'party_area',
                'foe_party_target', 'foe_nearest', 'foe_any', 'foe_extra_unclaimed', 'foe_extra_aggro', 'foe_on_self', 'foe_on_leader', 'foe_hp_low',
                'foe_hp_high', 'foe_casting', 'foe_pull_target', 'foe_of_tank' },
}

-- ids the mate pair guard (gr_editor mate_pair_reason) compares against; the editor names no canonical id itself
V.PAIR_FOE_PARTY_TARGET = 'foe_party_target'
V.PAIR_TARGET_RELATIVE_CONDS = { hp_below = true, has_status = true, missing_status = true }

-- the skillchain ids of the closed list come from the generated data (appended last, like tools/presets/vocab_ids.json)
if V.SC ~= nil then
    for _, id in ipairs(V.SC.condIds) do V.IDS.conditions[#V.IDS.conditions + 1] = id end
    for _, id in ipairs(V.SC.actionIds) do V.IDS.actions[#V.IDS.actions + 1] = id end
end

local function tidy(id)
    local words = {}
    for w in tostring(id):gmatch('[^_]+') do
        words[#words + 1] = w:sub(1, 1):upper() .. w:sub(2):lower()
    end

    return table.concat(words, ' ')
end
V.tidy = tidy

-- the data with the ids it did not describe added as plain engine entries (made once)
local built
local function data()
    local count = #V.TARGETS + #V.CONDS + #V.ACTIONS   -- (an entry added to the tables later is picked up: nothing else changes)
    if built and built.count == count then return built end
    built = { targets = {}, conds = {}, actions = {}, count = count }
    for _, k in ipairs({ { 'targets', V.TARGETS, 'targets' }, { 'conds', V.CONDS, 'conditions' }, { 'actions', V.ACTIONS, 'actions' } }) do
        local have = {}
        for _, e in ipairs(k[2]) do
            built[k[1]][#built[k[1]] + 1] = e
            have[e.id] = true
        end

        for _, id in ipairs(V.IDS[k[3]]) do
            if not have[id] and not (k[1] == 'actions' and V.KINDS and (id == 'cast_spell' or id == 'cast_family' or id == 'use_ability')) and id ~= 'camp_spot' then
                local e = { id = id, label = tidy(id), group = k[1] == 'targets' and (id:match('^foe') and 'foe' or id:match('^self') and 'self' or 'ally') or 'General', auto = true }
                if k[1] == 'actions' and V.MOVE_IDS[id] then e.move, e.mateOnly = true, true end
                built[k[1]][#built[k[1]] + 1] = e
            end
        end
    end

    return built
end

function V.kind_of_legacy(target)
    if target == 'SELF' then return 'self' end
    if target == 'TARGET' then return 'foe' end
    return 'ally'
end

function V.entry_of(stage, id, legacy)
    local list = data()[stage == 'target' and 'targets' or stage == 'cond' and 'conds' or 'actions']
    for _, e in ipairs(list) do
        if (legacy and e.legacy == legacy) or (not legacy and e.id == id) then return e end
    end

    return nil
end

local function has(list, v)
    if list == nil then return true end
    for _, x in ipairs(list) do
        if x == v then return true end
    end

    return false
end

local function matches(name, list)
    for _, tok in ipairs(list) do
        if name == tok or name:sub(1, #tok + 1) == tok .. '_' then return true end
    end

    return false
end

-- may this spell / ability name be aimed at a target of this kind?
function V.fits_target(name, kind)
    name = tostring(name or ''):upper()
    if kind == 'foe' then return not matches(name, V.ALLY_ONLY) end
    return not matches(name, V.FOE_ONLY)
end

-- ---------------------------------------------------------------- the menus
local function by_rank(a, b)
    if (a.rank or 99) ~= (b.rank or 99) then return (a.rank or 99) < (b.rank or 99) end
    return a.label < b.label
end

-- splits the entries of one group into the short list (at most 4, the common ones) and the rest
local function split_group(id, color, label, list)
    local short, more = {}, {}
    local common = {}
    for _, e in ipairs(list) do
        if e.common then common[#common + 1] = e else more[#more + 1] = e end
    end

    table.sort(common, by_rank)
    for i, e in ipairs(common) do
        if i <= 4 then short[#short + 1] = e else more[#more + 1] = e end
    end

    table.sort(more, function(a, b) return a.label < b.label end)
    return { id = id, color = color, label = label, entries = short, more = more }
end

-- ctx: { job, level, sub, subLevel, scope = 'mate'|'player', cat, spells, jas, targetKind, targetLegacy, ruleCmds, showPlanned }
function V.build(stage, ctx)
    ctx = ctx or {}
    local cat, d = ctx.cat or {}, data()
    local out = { groups = {}, locked = {} }
    local function legacy_ok(e, listName, key)
        if e.legacy then
            local set = cat[listName]
            if type(set) ~= 'table' then return true end
            if key == 'conds' then return set[e.legacy] ~= nil end
            for _, id in ipairs(set) do
                if id == e.legacy then return true end
            end

            return false
        end

        return ctx.ruleCmds == true and not e.auto or (ctx.ruleCmds == true and ctx.showPlanned == true)
    end

    if stage == 'target' then
        local buckets = { foe = {}, ally = {}, self = {} }
        for _, e in ipairs(d.targets) do
            local fits = legacy_ok(e, 'targets') and has(e.jobs, ctx.job) and not (ctx.scope == 'player' and e.mateOnly)
            if fits then
                local b = buckets[e.group]
                b[#b + 1] = e
            end
        end

        for _, g in ipairs({ { 'foe', 'FOE' }, { 'ally', 'ALLY' }, { 'self', 'SELF' } }) do
            if #buckets[g[1]] > 0 then out.groups[#out.groups + 1] = split_group(g[1], g[1], g[2], buckets[g[1]]) end
        end
    elseif stage == 'cond' then
        local order, buckets = {}, {}
        for _, e in ipairs(d.conds) do
            local fits = legacy_ok(e, 'conds', 'conds') and has(e.kinds, ctx.targetKind) and (e.needTarget == nil or e.needTarget == ctx.targetLegacy)
                and not (ctx.scope == 'player' and e.mateOnly)
            if fits then
                if not buckets[e.group] then buckets[e.group] = {} order[#order + 1] = e.group end
                local b = buckets[e.group]
                b[#b + 1] = e
            end
        end

        for _, name in ipairs(order) do
            out.groups[#out.groups + 1] = split_group(name, nil, name, buckets[name])
        end
    elseif stage == 'action' then
        local kind = ctx.targetKind
        local lists = { family = {}, spell = {}, ja = {} }
        for _, f in ipairs(cat.families or {}) do lists.family[#lists.family + 1] = { name = f, level = 0 } end
        for _, sp in ipairs(ctx.spells or {}) do lists.spell[#lists.spell + 1] = sp end
        for _, ja in ipairs(ctx.jas or {}) do lists.ja[#lists.ja + 1] = ja end
        for _, k in ipairs({ 'family', 'spell', 'ja' }) do
            local spec, shown, locked = V.KINDS[k], {}, {}
            for _, a in ipairs(lists[k]) do
                local lv = a.sub and tonumber(ctx.subLevel) or tonumber(ctx.level)
                local entry = { id = spec.id .. ':' .. a.name, kind = k, name = a.name, label = (k == 'family' and 'Best of ' or '') .. (a.label or tidy(a.name)),
                                level = a.level or 0, sub = a.sub == true, group = spec.group, hint = a.sub and 'sub job' or ((a.level or 0) > 0 and ('Lv ' .. a.level) or nil) }
                if kind == nil or V.fits_target(a.name, kind) then
                    if lv and (a.level or 0) > lv then
                        entry.hint = 'needs Lv ' .. tostring(a.level)
                        locked[#locked + 1] = entry
                    else
                        shown[#shown + 1] = entry
                    end
                end
            end

            table.sort(shown, function(x, y) return x.label < y.label end)
            if #shown > 0 then
                -- most used: the first four (families come first by nature of the list); the rest under more
                local g = { id = spec.group, label = spec.group:upper(), entries = {}, more = {} }
                for i, e in ipairs(shown) do
                    local list = i <= 4 and g.entries or g.more
                    list[#list + 1] = e
                end

                out.groups[#out.groups + 1] = g
            end

            for _, e in ipairs(locked) do out.locked[#out.locked + 1] = e end
        end

        for _, e in ipairs(d.actions) do
            local fits = (ctx.ruleCmds == true) and has(e.targets, kind) and not (ctx.scope == 'player' and e.mateOnly)
            if fits and not (e.auto and not ctx.showPlanned) then
                local g
                for _, x in ipairs(out.groups) do
                    if x.id == e.group then g = x end
                end

                if not g then g = { id = e.group, label = e.group:upper(), entries = {}, more = {} } out.groups[#out.groups + 1] = g end
                g.entries[#g.entries + 1] = { id = e.id, kind = 'engine', label = e.label, group = e.group, engine = true, offense = e.offense, move = e.move }
            end
        end
    end

    return out
end

-- every entry of a built menu, flat
function V.flat(menu)
    local list = {}
    for _, g in ipairs(menu.groups) do
        for _, e in ipairs(g.entries) do list[#list + 1] = e end
        for _, e in ipairs(g.more) do list[#list + 1] = e end
    end

    return list
end

-- ---------------------------------------------------------------- the sentence of a rule
-- L: { target_label(id), cond_text(id, arg), action_text(r) } (the editor's own readable names)
function V.sentence(r, L, mate)
    if r == nil then return '' end
    if r.opaque then return 'This gambit uses options the editor cannot show. It is kept as it is.' end
    local who = L.target_label(r.target)
    local name = mate and mate.name or 'The mate'
    local act = ''
    if r.kind and V.KINDS[r.kind] then
        local spec = V.KINDS[r.kind]
        if r.name and r.name ~= '' then
            act = spec.verb .. tidy(r.name)
        end
    elseif r.kind then
        act = L.action_text(r):lower()
    end

    local when = {}
    for _, pair in ipairs({ { r.cond, r.arg }, { r.cond2, r.arg2 } }) do
        if pair[1] and pair[1] ~= 'ALWAYS' then when[#when + 1] = L.cond_text(pair[1], pair[2]) end
    end

    local text = who
    if #when > 0 then text = text .. ', when ' .. table.concat(when, ' and ') end
    if act ~= '' then
        text = text .. ': ' .. act .. '.'
    else
        text = text .. ' -> choose what ' .. name .. ' does.'
    end

    if r.retry and tonumber(r.retry) and tonumber(r.retry) > 0 then
        text = text .. ' Then waits ' .. r.retry .. ' s.'
    end

    return text
end

-- ---------------------------------------------------------------- row checks (data: id, applies, severity, message)
-- No house-rule checks (MASTER_REQUIREMENTS "The hard-rule checks are dropped"): a Dia line, an ungated weapon skill and the
-- like are accepted and saved like any row. Only two checks stay: V3 is the safety invariant (never the player's own character, any row,
-- on or off) and V9 is the crash guard (the mate has not learned it at her level).
V.RULES = {
    { id = 'V3', severity = 'block', always = true, message = 'This never moves or targets your own character. It is for squad mates.',
      applies = function(r, c) return V.MOVE_IDS[r.cid or ''] == true and (c.scope == 'player' or r.target == 'MASTER' or r.target == 'ally_leader') end },
    { id = 'V9', severity = 'block', message = 'Needs a higher level.',
      applies = function(r, c)
          local lv, limit = nil, c.level
          if c.levelOf then lv, limit = c.levelOf(r) end
          return lv ~= nil and limit ~= nil and lv > limit
      end },
}

-- the messages of one row. ctx: { job, sub, level, scope, levelOf }. V3 applies to every row; V9 only to a row that is ON.
function V.validate(r, ctx)
    local out = {}
    if r == nil then return out end
    for _, rule in ipairs(V.RULES) do
        if (rule.always or r.on ~= false) and rule.applies(r, ctx or {}) then out[#out + 1] = { id = rule.id, severity = rule.severity, message = rule.message } end
    end

    return out
end

function V.blocked(r, ctx)
    for _, m in ipairs(V.validate(r, ctx)) do
        if m.severity == 'block' then return m end
    end

    return nil
end

-- V11: the Rule Set is full
function V.full(count, max)
    if count >= (max or V.MAX_RULES) then return 'This Gambit List is full (' .. (max or V.MAX_RULES) .. ').' end
    return nil
end

-- ---------------------------------------------------------------- stepper and snap-in timing
-- one step of a number argument: dir -1 / +1, small = step 1 (Shift), big = step x5 (Ctrl). Returns the new value as a string.
function V.step(spec, value, dir, small, big)
    local step = spec.step or 1
    if small then step = 1 elseif big then step = step * 5 end
    local v = tonumber(value) or spec.default or spec.min or 0
    v = v + dir * step
    if spec.min and v < spec.min then v = spec.min end
    if spec.max and v > spec.max then v = spec.max end
    if step % 1 == 0 and v % 1 == 0 then return string.format('%d', v) end
    return string.format('%g', v)
end

V.DURATION = { add = 0.12, flash = 0.14, del = 0.10 }   -- seconds; none above 150 ms

local function ease_out(t)
    if t >= 1 then return 1 end
    if t <= 0 then return 0 end
    return 1 - (1 - t) ^ 3
end

-- the vertical offset (pixels) of a row below an insert (kind 'add': slides down from one row up) or a delete ('del': slides up from
-- one row down). elapsed: seconds since the change. Reduce motion: 0 always. Time based, so 30 and 144 FPS end the same.
function V.slide(kind, elapsed, rowH, reduce)
    if reduce then return 0 end
    local dur = V.DURATION[kind] or 0
    if dur == 0 or elapsed >= dur then return 0 end
    local left = 1 - ease_out(elapsed / dur)
    if kind == 'add' then return -rowH * left end
    return rowH * left
end

-- alpha of the gold flash on a new row (linear 1 -> 0)
function V.flash(elapsed, reduce)
    if reduce or elapsed >= V.DURATION.flash then return 0 end
    return 1 - elapsed / V.DURATION.flash
end

return V
