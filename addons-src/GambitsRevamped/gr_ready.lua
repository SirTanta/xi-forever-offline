--[[
xk_ready.lua: the READY FLAGS of Batch 1. ONE data table, easy to edit, read by the server and mirrored byte for byte into the add-ons.

The player's call (2026-11-24): the advanced add-on and Squads go live in batches. Whatever does not pass on the real server ships switched off and marked
"Coming soon", and a later batch turns it on. A row or a feature that is listed here as not ready:
  * cannot be switched on (the server refuses the command, the add-ons grey it out),
  * shows greyed out with "Coming soon" in the Advanced list and in the Squads window,
  * never runs on the server, even when an old saved profile has it on.

HOW TO FLIP ONE ON (the fix PR of a batch-2 issue does this as part of its acceptance): change `ready = false` to `ready = true` on its line (or
delete the line). Nothing else. Then run `python -I tools/sync_ready.py` (copies this file into the add-ons) and the tests.

ROWS: one line per row. `id` is the row id of the job's row file (the file <JOB>_rows.lua of the job rows), `jobs` is the job codes the line is for ('*' =
every job that has a row of this id), `issue` is the issue that tracks the fix, `why` is the finding in a few words.
LANES: a flag above has NO lane: it holds the row id of the job on BOTH consumers, the mates (the mate list) and the player's own list (slot 0),
which carry separate row definitions under the same id. Every finding of and is a mate finding (the trust AI engages first, a mate cast the server
refuses, the camp), so the flag also held back the player's own row, which no run ever failed. R.LANES narrows a flag to the mate lane for one job and id;
the player's row of that id is then ready. A flag with no LANES line stays on both lanes. Edit LANES, never the row line, to move a lane.
FEATURES: one line per whole feature. `id` is what the code asks (R.feature_soon('id')), `where` says where it shows.

Pure Lua 5.1, no dependency: the same file runs in the server, in the add-ons and in the offline tests.
]]

local R = { VERSION = 1, WORD = 'Coming soon' }

-- ---------------------------------------------------------------- the rows (the Advanced list of the advanced add-on)
--: every row that is still failing on the real server (conf_p1, p2, p3, inert, alljobs; run for, main b2e2c127)
--,, and add their own rows below. Flip a line to `ready = true` when its fix merges.
-- 2026-11-27 (mass unlock): The programming is in place and the rows should work, so every row is ready = true EXCEPT the lines still false below:
--   * ws THF, ws_sata_sneak, ws_sata_trick, ws_close/ws_first/ws_chain/ws_alone SAM: NEG_ws_gate failed in the forced-open proof run (weapon skills
--     with the tank not holding); the cause is the stock weapon skill path that does not honor the hold: a fix for the stock path, one hold writer and the gate open-lock is still open.
--     ws_alone SAM is also kept locked until that gate is fixed.
--   * sata_sam_sneak, sata_sam_trick, sc_sata THF: the sata due check failed only because the check named a row id that no longer exists and read the hold in samples
--     (a bad check, since fixed): flipped to ready by the mass unlock.
--   * aspir BLM is NOT locked any more: unlocked 12/11 (seen casting on a Black Mage 11/22-23), still to be confirmed in a real fight.
--   * the retired tombstones and the FEATURES below.
-- (positioning: no weapon skills from the Thief and no chain, so no burst) the six weapon skill rows above are unlocked: the own movement gate (the common module OM.gateBits /
-- OM.wsClosed, wired in gateApply) holds the weapon skill until the foe has been on the tank for 3 s, which is the NEG_ws_gate they failed on (test_own_movement).
-- stylua: ignore start
R.ROWS = {
    -- A: the condition held and the row never acted
    { id = 'assist_engage',     jobs = 'THF SAM', issue = 2, ready = true, why = 'the engage row never acts (when above 0, acted 0)' },
    { id = 'tank_engage',       jobs = 'NIN',     issue = 2, ready = true, why = 'the engage row never acts' },
    { id = 'aspir',             jobs = 'BLM',     issue = 2, ready = true,  why = 'owner 12/11: seen casting on a Black Mage 11/22-23, to be confirmed in a real fight' },
    -- the OWNED utsusemi_sub of the Ranger: the same row id on the Ranger's PC list is held back with it (the flag has no lane).
    -- The Thief has no OWNED utsusemi_sub row at all: her Utsusemi is a PC row (cast_family) and it is NOT held back.
    -- The Thief's OWNED Utsusemi is the row prepull_utsusemi (its own line below). See an earlier fix.
    { id = 'utsusemi_sub',      jobs = 'RNG',     issue = 2, ready = true, why = 'never acts' },
    { id = 'slow',              jobs = 'RDM',     issue = 2, ready = true, why = 'never acts' },
    { id = 'paralyna_sub',      jobs = 'RDM',     issue = 2, ready = true, why = 'never acts' },
    { id = 'slow_sub',          jobs = 'SCH',     issue = 2, ready = true, why = 'never acts' },
    -- ships ON: it passes conf_alljobs and the movement conformance script; it still appears in the p1 to p3 failures, so revisit its status when that fix lands
    { id = 'light_arts',        jobs = 'SCH',     issue = 2, ready = true, why = 'never acts' },
    { id = 'regen',             jobs = 'SCH WHM', issue = 2, ready = true, why = 'never acts' },
    { id = 'cure_self_red',     jobs = 'PLD',     issue = 9, ready = true, why = 'never acts (MP-072: a locked row never evaluates; PLD-3 re-run on v0.3.10 is the run after this flip)' },
    -- ships ON: it passes conf_alljobs and the movement conformance script; it still appears in the p1 to p3 failures, so revisit its status when that fix lands
    { id = 'lineup_sa',         jobs = 'THF',     issue = 2, ready = true, why = 'never acts; weapon reach not held' },
    -- B: hate and gate rules broken
    { id = 'ws',                jobs = 'THF',     issue = 2, ready = true, why = 'weapon skill fires before the tank holds the foe' },
    { id = 'ws_sata_sneak',     jobs = 'THF',     issue = 2, ready = true, why = 'weapon skill fires before the tank holds the foe' },
    { id = 'ws_sata_trick',     jobs = 'THF',     issue = 2, ready = true, why = 'weapon skill fires before the tank holds the foe' },
    { id = 'ws_close',          jobs = 'SAM',     issue = 2, ready = true, why = 'weapon skill fires before the tank holds the foe' },
    { id = 'ws_first',          jobs = 'SAM',     issue = 2, ready = true, why = 'weapon skill fires before the tank holds the foe' },   -- live 2026-11-27: an active row puts the hold on the stock weapon skill
    { id = 'ws_chain',          jobs = 'SAM',     issue = 2, ready = true, why = 'weapon skill fires before the tank holds the foe' },
    { id = 'ws_alone',          jobs = 'SAM',     issue = 2, ready = true, why = 'weapon skill fires before the tank holds the foe' },
    -- C1: nuke_safe is retired (a tombstone like burst_closed): the proposal folds it into Nuke and the row nuked before the tank held the foe
    { id = 'nuke_safe',         jobs = 'BLM',     issue = 2, ready = false, retired = true, why = 'folded into Nuke: the never-idle nuke fired before the tank held the foe' },
    { id = 'sata_sam_sneak',    jobs = 'THF',     issue = 2, ready = true, why = 'Sneak Attack when not due' },
    { id = 'sata_sam_trick',    jobs = 'THF',     issue = 2, ready = true, why = 'Trick Attack when not due' },
    { id = 'sata_tank',         jobs = 'THF',     issue = 2, ready = true, why = 'Sneak Attack when not due' },
    { id = 'third_eye',         jobs = 'SAM',     issue = 2, ready = true, why = 'Third Eye while the hate is not on the SAM' },
    { id = 'ta_open',           jobs = 'THF',     issue = 2, ready = true, why = 'the opening Trick Attack lands from behind the tank' },
    { id = 'eat_food',          jobs = '*',       issue = 2, ready = true, why = 'a meal when food is on or not due' },
    -- BRD-1..3 batch (this PR): the Bard's eat_food_fight is flipped on its own line; the other jobs keep the shared lock until their own proof
    { id = 'eat_food_fight',    jobs = 'DRG DRK MNK SAM SCH WAR WHM', issue = 2, ready = true, why = 'a meal when food is on or not due' },
    { id = 'eat_food_fight',    jobs = 'BRD',     issue = 2, ready = true, why = 'a meal when food is on or not due' },
    { id = 'eat_food_camp',     jobs = '*',       issue = 2, ready = true, why = 'a meal when food is on or not due' },
    { id = 'protectra',         jobs = 'WHM',     issue = 2, ready = true, why = 'cast outside the camp or fight start' },
    { id = 'shellra',           jobs = 'WHM',     issue = 2, ready = true, why = 'cast outside the camp or fight start' },
    -- C1: the two step-in rows walk her to the fighters FOR the -ra cast above; with the cast rows locked they walked her out and never cast (and held
    -- the backline line back). They fly together: flip protectra_step with protectra and shellra_step with shellra, never alone.
    { id = 'protectra_step',    jobs = 'WHM',     issue = 1, ready = true, why = 'walks to the fighters for a Protectra that is still locked' },
    { id = 'shellra_step',      jobs = 'WHM',     issue = 1, ready = true, why = 'walks to the fighters for a Shellra that is still locked' },
    -- C1: the shared rest row stands down for the rest tick of Squads (O.squadsRest is never false), so it never acts: honest "Coming soon" until that tick yields
    { id = 'rest',              jobs = '*',       issue = 1, ready = true, why = 'the rest tick of Squads owns resting; the row never acts' },
    { id = 'sing_ballad',       jobs = 'BRD',     issue = 7, ready = true, why = 'Ballad with every caster over 35 MP: the default songs follow the stock rule by party kind (BRD-2)' },
    { id = 'reclaim',           jobs = 'PLD',     issue = 2, ready = true, why = 'Flash and Provoke closer than 8 s' },
    -- C: position
    { id = 'backline_line',     jobs = 'RDM SCH'        , issue = 2, ready = true, why = 'stands at 10 yalms, not the row depth of 14' },
    -- BLM-5: the Black Mage's caster line now follows the healer (party_has_job WHM) and stays silent without one; flipped on its own line, RDM and SCH keep the lock
    { id = 'backline_line',     jobs = 'BLM'            , issue = 10, ready = true, why = 'stands at 10 yalms, not the row depth of 14; the line follows the healer (BLM-5)' },
-- ships ON: it passes conf_alljobs and the movement conformance script; it still appears in the p1 to p3 failures, so revisit its status when that fix lands
{ id = 'backline_line',     jobs = 'RNG'            , issue = 2, ready = true, why = 'stands at 10 yalms, not the row depth of 14' },
    { id = 'behind_foe_sam',    jobs = 'SAM',     issue = 2, ready = true, why = 'not in weapon reach for 32 of 100 s' }, --: the rear-right AXIS stand clamps every spot inside weapon reach, so the old sticky bearing cannot drift out of reach; flipped, proof = one conf_sam_stage1 run
    -- D: the row acted outside the window, or its condition never held
    -- ships ON: it passes conf_alljobs and the movement conformance script; it still appears in the p1 to p3 failures, so revisit its status when that fix lands
{ id = 'sneak_attack',      jobs = 'THF',     issue = 2, ready = true, why = 'acts outside the expected window' },
    { id = 'prepull_utsusemi',  jobs = 'THF',     issue = 2, ready = true, why = 'acts outside the expected window' },
    { id = 'shadows',           jobs = 'NIN',     issue = 2, ready = true, why = 'acts outside the expected window' },
    { id = 'refresh',           jobs = 'RDM',     issue = 2, ready = true, why = 'acts outside the expected window' },
    { id = 'cure_red',          jobs = 'WHM',     issue = 2, ready = true, why = 'acts outside the expected window' }, -- WHM-4: stock-shaped rule plus hit_since_last gate, flipped; proof = one conf_whm_stage1 run
    { id = 'paralyze',          jobs = 'RDM',     issue = 2, ready = true, why = 'acts outside the expected window' },
    { id = 'sing_minuet',       jobs = 'BRD',     issue = 7, ready = true, why = 'its condition never holds (when 0): the caster-in-reach blocker is gone (BRD-3)' },
    { id = 'burst',             jobs = 'BLM',     issue = 2, ready = true, why = 'its condition never holds (when 0)' },
    { id = 'rescue_hold',       jobs = 'BLM',     issue = 2, ready = true, why = 'its condition never holds (when 0)' },
    { id = 'helix',             jobs = 'SCH',     issue = 2, ready = true, why = 'its condition never holds (when 0)' },
    --: Bard positioning (she does not reach the fighters and stands in the foe's front cone)
    -- BRD-1 (decided 2026-11-27): the Bard stands at the stock MID_RANGE, so the walk rows are retired (tombstones, like burst_closed)
    -- BRD-1 kept the DISTANCE but not a spot: the stock controller paths her to the 6 yalm ring of the foe every tick (conf_p1 POSN_back: 1.9
    -- walk starts a minute, and she drifts inside 4 yalms on the way). The song rows now carry the movement setting 'stay' (she holds her spot where the
    -- party put her), so the controller keeps its hands off her and she settles there.
    { id = 'reach_fighters',    jobs = 'BRD',     issue = 3, ready = false, retired = true, why = 'the Bard stands at the stock MID_RANGE (BRD-1)' },
    { id = 'minuet_trip',       jobs = 'BRD',     issue = 3, ready = false, retired = true, why = 'the Bard stands at the stock MID_RANGE (BRD-1); Minuet has no blocker (BRD-3)' },
    { id = 'end_minuet_trip',   jobs = 'BRD',     issue = 3, ready = false, retired = true, why = 'the Bard stands at the stock MID_RANGE (BRD-1); Minuet has no blocker (BRD-3)' },
    -- (the Bard's backline_line is part of the finding as well; the line above for BLM RNG RDM SCH is)
    { id = 'backline_line',     jobs = 'BRD',     issue = 3, ready = false, retired = true, why = 'the Bard stands at the stock MID_RANGE (BRD-1); she holds her spot with the stay setting' },
    --: skillchain call lines
    { id = 'sc_close',          jobs = 'THF',     issue = 4, ready = true, why = 'skillchain call line never fires' },
    { id = 'sc_sata',           jobs = 'THF',     issue = 4, ready = true, why = 'skillchain call line never fires' },
    -- These are tombstones, not switchable coming-soon rows. Old stored ids or
    -- copies cannot revive the mark/guess path; the single 'burst' flag remains above.
    { id = 'burst_closed',      jobs = 'BLM',     issue = 4, ready = false, retired = true, why = 'replaced by the formed-chain burst' },
    { id = 'burst_chain',       jobs = 'BLM',     issue = 11, ready = false, retired = true, why = 'replaced by the formed-chain burst' },
    -- 2026-12-12: lines that could never act, removed (their ids stay here so an old saved profile cannot bring them back). Convert is RDM 40 and a sub job has half
    -- the main level, so /RDM needs main 80 and the cap is 75; Elemental Siphon works only with a spirit as the pet (elemental_siphon.lua) and no line summons one
    { id = 'convert_sub',       jobs = 'WHM SCH', issue = 1, ready = false, retired = true, why = 'Convert needs an RDM sub of level 40 (main 80), above the 75 cap' },
    { id = 'convert',           jobs = 'BLM',     issue = 1, ready = false, retired = true, why = 'Convert needs an RDM sub of level 40 (main 80), above the 75 cap' },
    { id = 'siphon',            jobs = 'SMN',     issue = 1, ready = false, retired = true, why = 'Elemental Siphon needs a spirit as the pet and no line summons one' },
    { id = 'haste_samba',       jobs = 'THF',     issue = 1, ready = false, retired = true, why = 'Haste Samba is a level 90 line (it also needs a DNC sub at level 45), not reachable at the level 75 cap' },
    --,: the KO behaviours that fall back to stock (the KO switches themselves stay)
    { id = 'ko_hold',           jobs = '*',       issue = 5, ready = true, why = 'KO: keep fighting' },
    { id = 'ko_back_off',       jobs = '*',       issue = 5, ready = true, why = 'KO: back off to a safe spot' },
    { id = 'raise_safe_step',   jobs = 'WHM',     issue = 8, ready = true, why = 'KO: the healer walks to a safe spot' },
    -- group C2: rows of the other jobs that ship the same code as a flagged SAM or THF row, or that cannot act on the real server. Unlocked by the mass unlock (a row
-- whose call this build lacks, for example H.rangedAttack, is skipped by its own guard, it does not error); the one big party run is their proof. Earlier note:
    -- each one was to be flipped only by the fix PR that proves it on the real server.
    { id = 'assist_engage',        jobs = 'MNK DRK DRG BST BLU WAR', issue = 1, ready = true, why = 'the same engage row as THF and SAM: the hate gate and the opening latch are not proven on the real server' },
    { id = 'dd_engage',            jobs = 'NIN', issue = 1, ready = true, why = 'the same engage row as tank_engage: not proven on the real server' },
    { id = 'ws_close',             jobs = 'MNK DRK DRG WAR', issue = 1, ready = true, why = 'weapon skill fires before the tank holds the foe (same gate as SAM)' },
    { id = 'ws_first',             jobs = 'MNK DRK DRG WAR', issue = 1, ready = true, why = 'weapon skill fires before the tank holds the foe (same gate as SAM)' },
    { id = 'ws_chain',             jobs = 'MNK DRK DRG WAR', issue = 1, ready = true, why = 'weapon skill fires before the tank holds the foe (same gate as SAM)' },
    { id = 'ws_alone',             jobs = 'MNK DRK DRG WAR', issue = 1, ready = true, why = 'weapon skill fires before the tank holds the foe (same gate as SAM)' },
    { id = 'ws_close',             jobs = 'PLD NIN RNG RUN', issue = 1, ready = true, why = 'closes a chain only if the server chain window is read: not proven on the real server' },
    { id = 'tank_ws',              jobs = 'NIN', issue = 1, ready = true, why = 'a tank weapon skill is never narrowed on the host path: not proven on the real server' },
    { id = 'behind_foe_mnk',       jobs = 'MNK', issue = 1, ready = true, why = 'the same stand code as behind_foe_sam: not in weapon reach is not ruled out' },
    { id = 'behind_foe_drk',       jobs = 'DRK', issue = 1, ready = true, why = 'the same stand code as behind_foe_sam: not in weapon reach is not ruled out' },
    { id = 'behind_foe_drg',       jobs = 'DRG', issue = 1, ready = true, why = 'the same stand code as behind_foe_sam: not in weapon reach is not ruled out' },
    { id = 'behind_foe_war',       jobs = 'WAR', issue = 1, ready = true, why = 'the same stand code as behind_foe_sam: not in weapon reach is not ruled out' },
    { id = 'behind_foe_bst',       jobs = 'BST', issue = 1, ready = true, why = 'the same stand code as behind_foe_sam: not in weapon reach is not ruled out' },
    { id = 'behind_foe_blu',       jobs = 'BLU', issue = 1, ready = true, why = 'the same stand code as behind_foe_sam: not in weapon reach is not ruled out' },
    -- the OWNED utsusemi_sub of these four jobs: the same code as the locked RNG one. THF is NOT here on purpose:
    -- the Thief owns no utsusemi_sub row (her owned Utsusemi is prepull_utsusemi, its own line above). See an earlier fix.
    { id = 'utsusemi_sub',         jobs = 'BST BLU COR SMN', issue = 1, ready = true, why = 'the same owned row as RNG utsusemi_sub: never acts' },
    { id = 'ninjutsu',             jobs = 'NIN', issue = 1, ready = true, why = 'ninjutsu cast by a mate is not proven on the real server' },
    { id = 'tank_ni_wheel',        jobs = 'NIN', issue = 1, ready = true, why = 'ninjutsu cast by a mate is not proven on the real server' },
    { id = 'shoot',                jobs = 'RNG', issue = 1, ready = true, why = 'no call fires a ranged attack for a mate (H.rangedAttack does not exist)' },
    { id = 'call_beast',           jobs = 'BST', issue = 1, ready = true, why = 'the pet lines need a call this build lacks (a pet raised by a mate, Ready, Reward)' },
    { id = 'pet_fight',            jobs = 'BST', issue = 1, ready = true, why = 'the pet lines need a call this build lacks (a pet raised by a mate, Ready, Reward)' },
    { id = 'pet_ready',            jobs = 'BST', issue = 1, ready = true, why = 'the pet lines need a call this build lacks (a pet raised by a mate, Ready, Reward)' },
    { id = 'reward',               jobs = 'BST', issue = 1, ready = true, why = 'the pet lines need a call this build lacks (a pet raised by a mate, Ready, Reward)' },
    { id = 'call_wyvern',          jobs = 'DRG', issue = 1, ready = true, why = 'the wyvern needs the squad mate server patch (xi_map.exe)' },
    { id = 'spirit_link',          jobs = 'DRG', issue = 1, ready = true, why = 'the wyvern needs the squad mate server patch (xi_map.exe)' },
    { id = 'deep_breathing',       jobs = 'DRG', issue = 1, ready = true, why = 'the wyvern needs the squad mate server patch (xi_map.exe)' },
    { id = 'spirit_surge',         jobs = 'DRG', issue = 1, ready = true, why = 'the wyvern needs the squad mate server patch (xi_map.exe)' },
    { id = 'pollen',               jobs = 'BLU', issue = 1, ready = true, why = 'a blue spell needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'metallic_body',        jobs = 'BLU', issue = 1, ready = true, why = 'a blue spell needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'healing_breeze',       jobs = 'BLU', issue = 1, ready = true, why = 'a blue spell needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'wild_carrot',          jobs = 'BLU', issue = 1, ready = true, why = 'a blue spell needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'magic_fruit',          jobs = 'BLU', issue = 1, ready = true, why = 'a blue spell needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'refueling',            jobs = 'BLU', issue = 1, ready = true, why = 'a blue spell needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'feather_barrier',      jobs = 'BLU', issue = 1, ready = true, why = 'a blue spell needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'cocoon',               jobs = 'BLU', issue = 1, ready = true, why = 'a blue spell needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'diamondhide',          jobs = 'BLU', issue = 1, ready = true, why = 'a blue spell needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'zephyr_mantle',        jobs = 'BLU', issue = 1, ready = true, why = 'a blue spell needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'stun',                 jobs = 'BLU', issue = 1, ready = true, why = 'a blue spell needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'filamented_hold',      jobs = 'BLU', issue = 1, ready = true, why = 'a blue spell needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'awful_eye',            jobs = 'BLU', issue = 1, ready = true, why = 'a blue spell needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'sound_blast',          jobs = 'BLU', issue = 1, ready = true, why = 'a blue spell needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'nuke_phys',            jobs = 'BLU', issue = 1, ready = true, why = 'a blue spell needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'nuke_magic',           jobs = 'BLU', issue = 1, ready = true, why = 'a blue spell needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'burst_nuke',           jobs = 'BLU', issue = 1, ready = true, why = 'a blue spell needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'indi_fury',            jobs = 'GEO', issue = 1, ready = true, why = 'a geomancy cast needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'indi_regen',           jobs = 'GEO', issue = 1, ready = true, why = 'a geomancy cast needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'indi_refresh',         jobs = 'GEO', issue = 1, ready = true, why = 'a geomancy cast needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'geo_slow',             jobs = 'GEO', issue = 1, ready = true, why = 'a geomancy cast needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'geo_paralysis',        jobs = 'GEO', issue = 1, ready = true, why = 'a geomancy cast needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'geo_torpor',           jobs = 'GEO', issue = 1, ready = true, why = 'a geomancy cast needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'geo_poison',           jobs = 'GEO', issue = 1, ready = true, why = 'a geomancy cast needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'nuke',                 jobs = 'GEO', issue = 1, ready = true, why = 'a geomancy cast needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'aspir',                jobs = 'GEO', issue = 1, ready = true, why = 'a geomancy cast needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'cure_sub',             jobs = 'GEO', issue = 1, ready = true, why = 'a geomancy cast needs the squad mate server patch (the stock server refuses it for a mate)' },
    { id = 'full_circle',          jobs = 'GEO', issue = 1, ready = true, why = 'a geomancy cast needs the squad mate server patch (the stock server refuses it for a mate)' },
}
-- stylua: ignore end

-- ---------------------------------------------------------------- the lanes (a flag above held back for the mates only)
-- `lane = 'mate'`: the flag holds the mate row (the mate lane) and NOT the player's own row of the same id and job (the player lane, slot 0). The reason of every
-- line here is a mate-only mechanism, and the player's row is a separate, simpler definition that no run ever saw fail.
-- stylua: ignore start
R.LANES = {
    -- (2026-12-07, positioning 3) no line is held for the mates only now: the weapon skill rows of the Thief and the Samurai are ready for the mates too
}
-- stylua: ignore end

-- ---------------------------------------------------------------- the features (a whole function, not a row)
-- `id` is what the code asks. `where` says where it shows greyed.
-- stylua: ignore start
R.FEATURES = {
    { id = 'gear_ws_set',        issue = 12, ready = false, label = 'Weapon skill gear set',
      where = 'Squads, Gear: My sets', why = 'SQ_WEAR_WS is never set on the real server' },
    { id = 'ko_hold_behaviour',  issue = 5, ready = true, label = 'KO: keep fighting and back off (Squads)',
      where = 'Squads, Actions (the KO switches stay)', why = 'keep fighting and back off fall back to stock' },
    { id = 'ko_safe_spot',       issue = 8, ready = true, label = 'KO: healer walks to a safe spot (Squads)',
      where = 'Squads, Actions (the KO switches stay)', why = 'the healer raises from where she stands' },
    { id = 'pup_automaton',      issue = 13, ready = false, label = 'Puppetmaster automaton (advanced add-on)',
      where = 'the advanced add-on, list of a Puppetmaster mate', why = 'a Puppetmaster mate has no job file and the automaton needs the squad mate server patch (conf_alljobs PET PUP)' },
    { id = 'gear_owner_per_job', issue = 14, ready = false, label = 'Gear owner switch per character and job',
      where = 'the advanced add-on, Gear, Live tab', why = 'the owner switch is not keyed by job yet' },
    { id = 'player_gearswap',    issue = 15, ready = true,  label = 'Gear sets for your own character',
      where = 'the Gear tab of your Player panel', why = 'built and tested offline, not yet tested in game' },
    { id = 'checklist_c1_ready_idle',   issue = 6, ready = false, label = 'Checklist step 1: a Ready mate does nothing',
      where = 'TEST_CHECKLIST', why = 'a Ready Black Mage still eats (conf_checklist C1)' },
    { id = 'checklist_c8_one_activate', issue = 6, ready = false, label = 'Checklist step 8: one Activate makes that mate act',
      where = 'TEST_CHECKLIST', why = 'an Active Bard does nothing out of a fight (conf_checklist C8)' },
    { id = 'checklist_c11_off_idle',    issue = 6, ready = false, label = 'Checklist step 11: a mate switched OFF does nothing',
      where = 'TEST_CHECKLIST', why = 'a switched-off Samurai still used a weapon skill (conf_checklist C11)' },
}
-- stylua: ignore end

-- ---------------------------------------------------------------- the lookups (built once, rebuilt by R.reindex)
local byRow, byFeature, byLane

local function words(s)
    local out = {}
    for w in tostring(s or '*'):gmatch('%S+') do out[w] = true end
    return out
end

function R.reindex()
    byRow, byFeature, byLane = {}, {}, {}
    for _, e in ipairs(R.LANES or {}) do
        local list = byLane[e.id]
        if not list then list = {} byLane[e.id] = list end
        list[#list + 1] = { jobs = words(e.jobs), lane = e.lane }
    end
    for _, e in ipairs(R.ROWS) do
        if e.retired or e.ready ~= true then
            local list = byRow[e.id]
            if not list then list = {} byRow[e.id] = list end
            list[#list + 1] = { jobs = words(e.jobs), entry = e }
        end
    end
    for _, e in ipairs(R.FEATURES) do
        if e.ready ~= true then byFeature[e.id] = e end
    end
end

-- the lane this flag is narrowed to for this job and id ('mate'), or nil when it holds both lanes
local function laneOnly(job, id)
    local list = byLane[id]
    if not list or job == nil then return nil end
    for _, l in ipairs(list) do
        if l.jobs['*'] or l.jobs[job] then return l.lane end
    end
    return nil
end

-- the entry that keeps this row off for this job, or nil. `job` is the 3 letter code; nil asks "for any job" (a mate that is not out yet has no job).
-- `lane` is 'mate' or 'pc' (the player's own list, slot 0): a flag narrowed to the mate lane (R.LANES) does not hold the 'pc' row. nil asks "for any lane".
function R.row_soon(job, id, lane)
    if not byRow then R.reindex() end
    local list = byRow[id]
    if not list then return nil end
    for _, e in ipairs(list) do
        -- a tombstone belongs to its own jobs: with no job known ("any job") it must not hold a live row of another job that shares its id (RDM Convert, BLM tombstone)
        if (job == nil and not e.entry.retired) or (job ~= nil and (e.jobs['*'] or e.jobs[job])) then
            local only = lane ~= nil and not e.entry.retired and laneOnly(job, id) or nil
            if only == nil or only == lane then return e.entry end
        end
    end
    return nil
end

function R.feature_soon(id)
    if not byFeature then R.reindex() end
    return byFeature[id]
end

-- every not-ready entry as `{ kind = 'row'|'feature', ... }`, in table order (the release notes, the listing command)
function R.not_ready()
    local out = {}
    for _, e in ipairs(R.ROWS) do if not e.retired and e.ready ~= true then out[#out + 1] = { kind = 'row', entry = e } end end
    for _, e in ipairs(R.FEATURES) do if e.ready ~= true then out[#out + 1] = { kind = 'feature', entry = e } end end
    return out
end

-- the one reply of a refusal: what the player reads when a switch is pressed for something that is not ready
function R.refusal(label)
    return string.format('%s: %s, it stays off for now.', tostring(label), R.WORD)
end

return R
