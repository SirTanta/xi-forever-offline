--[[
GambitsRevamped: the old Gambits window (0.2.2, FFXII style) under its own name, one addon for everything.
Command: /gambit (the old addon keeps /gambits and /gv2; this one never answers to those). Settings and files live in
config/addons/GambitsRevamped/. Every global, event id and ImGui id here is its own, so it can run next to Gambits,
GambitsV2, squadpanel and servermenu.

  /gambit                    show or hide the window
  /gambit show | hide
  /gambit theme <name>       ffxii, classic, squad, crimson, archades, bhujerba, nabudis, rabanastre (or a custom_ name)
  /gambit font <auto|default|ivalice>
  /gambit interval <seconds> time between two chat lines (default 1.5; 1.5 - 5.0: the server rate-limits chat commands)
  /gambit scale <70-200>     window size in percent
  /gambit opacity <40-100>
  /gambit mate <slot>        open on that squad mate (0 = you)
  /gambit ping [n] [gap]     measure n round trips
  /gambit wiki <term>        BG Wiki excerpts from your local index (advisory; gr_wiki.lua)
  /gambit wiki setup|build   bundled helper status / build the Lua pack in the addon (gr_wiki_helper.lua, gr_wiki_build.lua)
  /gambit help

Phase 1 (works against the installed server): the Rule Set editor over the old !gsq / !squad ruleset protocol.
Phase 2 (the Gambits engine): per mate rows from [gown-status] / [gown-row], sent as '!gown ...' strings only.
Nothing is polled: the engine is asked when the window opens, on Refresh, and after the window's own commands.
Files: GambitsRevamped.lua (this shell), gr_gsq.lua (old !gsq transport), gr_transport.lua (!gown queue), gr_editor.lua, gr_gown.lua (engine panel),
gambits_gown_bridge.lua (reply parser and command strings), gr_sheets.lua,
gr_levels_data.lua, gr_trust_spells.lua, themes/.
]]

addon.name    = 'GambitsRevamped'
addon.author  = 'SirTanta'
addon.version = '0.1.5b'
addon.desc    = 'Gambit Lists for your mates and you. Runs beside XI Forever Gambits. Switch on here or type /addon load GambitsRevamped; open with /gambit.'
addon.link    = ''

pcall(require, 'common')

-- the addon folder on the module path, so require('gr_editor'), require('gr_sheets') ... resolve here
do
    local dir = (type(addon) == 'table' and type(addon.path) == 'string') and addon.path or ''
    if dir ~= '' and not dir:match('[/\\]$') then
        dir = dir .. '/'
    end

    if dir ~= '' and not package.path:find(dir, 1, true) then
        package.path = dir .. '?.lua;' .. package.path
    end
end

local G = { open = { false }, errors = {} }   -- this shell's state
_G.GambitsRevamped = G

local function base_path()
    local p = (type(addon) == 'table' and type(addon.path) == 'string') and addon.path or ''
    if p ~= '' and not p:match('[/\\]$') then
        p = p .. '/'
    end

    return p
end

-- a file next to this one (require first, so Ashita's package path is used when it has the addon folder)
local function load_local(name)
    local ok, mod = pcall(require, name)
    if ok and type(mod) == 'table' then
        return mod
    end

    local ok2, mod2 = pcall(dofile, base_path() .. name .. '.lua')
    if ok2 and type(mod2) == 'table' then
        return mod2
    end

    error('GambitsRevamped: ' .. name .. '.lua could not be loaded: ' .. tostring(ok2 and 'not a module' or mod2))
end

local T  = load_local('gr_gsq')
local Ed = load_local('gr_editor')
local Transport = load_local('gr_transport')
local XTransport = (function()
    local ok, mod = pcall(require, 'xikit.xk_transport')
    if ok and type(mod) == 'table' then return mod end
    local ok2, mod2 = pcall(dofile, base_path() .. 'xikit/xk_transport.lua')
    if ok2 and type(mod2) == 'table' then return mod2 end
    error('GambitsRevamped: xikit/xk_transport.lua could not be loaded: ' .. tostring(ok2 and 'not a module' or mod))
end)()
local Echo = load_local('gr_echo')
local Gown = load_local('gr_gown')
local Bridge = load_local('gambits_gown_bridge')
G.T, G.Ed, G.Gown, G.Bridge = T, Ed, Gown, Bridge
do
    -- the Debug report (gr_debug_report.lua): a small in-memory log of this add-on's own chat lines, errors and sent lines, and the server lines it saw. Nothing is
    -- written or sent until the player presses Options > Debug report (or types /gambit debug). A missing module only means no report.
    local okDbg, Dbg = pcall(load_local, 'gr_debug_report')
    G.Dbg = okDbg and Dbg or nil
    if not okDbg then print('[GambitsRevamped] gr_debug_report.lua could not be loaded: ' .. tostring(Dbg)) end
end
do
    -- auto-translate in the chat lines of other characters (gr_at_chat.lua): the rewrite the server used to do for every bot, now here, with an
    -- Options box (G.settings.at_chat) and only while a Gambits mate is Active. Any failure to load = no rewrite.
    local okC, ATC = pcall(load_local, 'gr_at_chat')
    local okK, XT = pcall(function()
        local ok, mod = pcall(require, 'xikit.xk_translate')
        if ok and type(mod) == 'table' then return mod end
        return dofile(base_path() .. 'xikit/xk_translate.lua')
    end)
    local okD, data = pcall(load_local, 'gr_at_data')
    if okC and okK and okD and type(XT) == 'table' and type(XT.new) == 'function' then
        local function party_names()
            local out = {}
            pcall(function()
                local party = AshitaCore:GetMemoryManager():GetParty()
                for i = 0, 17 do
                    if party:GetMemberIsActive(i) == 1 then
                        local name = party:GetMemberName(i)
                        if type(name) == 'string' and name ~= '' then out[#out + 1] = name end
                    end
                end
            end)
            return out
        end
        G.atchat = ATC.new({
            translate = XT.new(data),
            player_chat = Transport.PLAYER_CHAT,
            on = function() return G.settings == nil or G.settings.at_chat ~= false end,
            active = function()
                for slot = 1, 8 do
                    local okS, st = pcall(Bridge.state, slot)
                    if okS and type(st) == 'table' and st.active and st.owner == 1 then return true end
                end
                return false
            end,
            own = function()
                local ok, name = pcall(function() return AshitaCore:GetMemoryManager():GetParty():GetMemberName(0) end)
                return ok and name or nil
            end,
            names = party_names,
        })
    else
        print('[GambitsRevamped] auto-translate in bot chat is off: ' .. tostring(okC and (okK and data or XT) or ATC))
    end
end
Ed.debugFlag = function() return G.tp ~= nil and G.tp.debug == true end -- the build and font lines under the window show only while /gambit echo debug is on
Ed.report = function(name, err) G.report(name, err) end -- a panel that falls back (FFXII screen, party column) logs why
do
    -- your own character (gr_player.lua): the Player entry of the window and the client-side player action path
    local okP, Pl = pcall(load_local, 'gr_player')
    G.P = okP and Pl or nil
    if not okP then print('[GambitsRevamped] gr_player.lua could not be loaded: ' .. tostring(Pl)) end
end
do
    -- Local Quick Check: a no-write, no-telemetry result boundary. It is shown
    -- only after the player presses the Options control; it never opens a ticket.
    local okQ, Qc = pcall(load_local, 'gr_quick_check')
    G.Qc = okQ and Qc or nil
    Ed.quick_check = function()
        if not (G.Qc and type(G.Qc.run) == 'function') then
            return { feature = 'Level-aware template preview', target = 'local preview facts', owner = 'Gambits Revamped client',
                     evaluated = 'BLOCKED', dispatched = 'NOT_DISPATCHED', observed_landed = 'UNKNOWN',
                     reason = 'Quick Check is unavailable in this build.', detail = 'checker_unavailable' }
        end
        return G.Qc.run({
            feature = 'Level-aware template preview',
            target = 'verified local game version, level, sync, and catalog facts',
            owner = 'Gambits Revamped client',
            evaluate = function()
                if not (G.P and type(G.P.template_preview) == 'function') then
                    return { state = 'BLOCKED', code = 'preview_unavailable',
                             reason = 'The local level-preview seam is unavailable. No list or automation changed.' }
                end
                -- Passing no facts is intentional: this verifies the honest refusal boundary.
                local out = G.P.template_preview(nil, nil)
                if type(out) == 'table' and out.status == 'REFUSED' then
                    return { state = 'BLOCKED', code = tostring(out.reason or 'facts_missing'),
                             reason = 'Verified game version, level/sync, and version-specific catalog facts are required. Nothing was changed or sent.' }
                end
                return { state = 'UNKNOWN', code = 'unexpected_preview_result',
                         reason = 'The local preview did not return its expected refusal. No action was sent.' }
            end,
        })
    end
end
do
    -- the FFXII gambit screen for the editable lists (gr_gambit_edit.lua) and the help bar texts (gr_help_text.lua)
    local okG, Ge = pcall(load_local, 'gr_gambit_edit')
    if okG then
        Ed.gambit_edit = Ge
        pcall(Ge.attach, Ed, Ed.ui)
    else
        print('[GambitsRevamped] gr_gambit_edit.lua could not be loaded: ' .. tostring(Ge))
    end
end
do
    -- Report a problem (gr_ticket.lua): a pre-filled GitHub issue page, opened only when the player presses the button
    local okTk, Tk = pcall(load_local, 'gr_ticket')
    G.Tk = okTk and Tk or nil
    Ed.ticket_open = G.Tk and G.Tk.show or nil
end
do
    -- About (gr_about.lua): read-only version, credits, license and official links. A link opens only from its own button.
    local okF, Fr = pcall(load_local, 'gr_first_run')
    Ed.first_run = okF and type(Fr) == 'table' and Fr or nil
    local okA, Ab = pcall(load_local, 'gr_about')
    if okA and type(Ab) == 'table' then
        Ed.about_info = function() return Ab.info({ version = addon.version, build = G.build_id and G.build_id() or nil }) end
        Ed.about_links = Ab.LINKS
        Ed.about_open = function(id) return Ab.open_link(id, G.Tk and G.Tk.launch or nil) end
    end
end
do
    -- the local BG Wiki lookup (gr_wiki.lua): display only, reads the player's own data file on demand
    local okW, Wk = pcall(load_local, 'gr_wiki')
    G.W = okW and Wk or nil
    Ed.wiki = G.W
end
do
    -- the Trust-summoning spells (generated list): left out of the editor's Specific Spell choices
    local okTr, trusts = pcall(load_local, 'gr_trust_spells')
    G.trusts = okTr and trusts or {}
end
do
    -- Obsidian References (read only, docs/OBSIDIAN_REFERENCES.md): a missing module or vault never stops the addon
    local okR, Refs = pcall(load_local, 'gr_refs')
    G.Refs = okR and Refs or nil
    if G.Refs then G.Refs.addonPath = base_path() Ed.refs = G.Refs end
end

do
    -- the Gambits vault sync (gr_vault.lua, docs/design/VAULT.md): OFF by default; a missing module or vault never stops the addon
    local okV, Vault = pcall(load_local, 'gr_vault')
    G.Vault = okV and Vault or nil
end

-- kit-register-begin
do
    -- The kit's Revamped switch (launcher_revamped.py, rv_switch.lua) names no add-on of ours. This add-on registers itself with it:
    -- one line, <folder>\<marker file>, in <Ashita>\config\addons\revamped\packages\gambits.txt (written only when it differs).
    pcall(function()
        local base = AshitaCore:GetInstallPath()
        if type(base) ~= 'string' or base == '' then return end
        base = (base:gsub('[/\\]+$', '')) .. '\\'
        local path = base .. 'config\\addons\\revamped\\packages\\gambits.txt'
        local want = 'GambitsRevamped\\gr_editor.lua'
        local f = io.open(path, 'rb')
        local have = f and f:read('*a') or ''
        if f then f:close() end
        if have:match('[^\r\n]+') == want then return end
        if ashita and ashita.fs and type(ashita.fs.create_directory) == 'function' then
            pcall(ashita.fs.create_directory, base .. 'config\\addons\\revamped')
            pcall(ashita.fs.create_directory, base .. 'config\\addons\\revamped\\packages')
        end
        local w = io.open(path, 'wb')
        if w then w:write(want .. '\r\n') w:close() end
    end)
end
-- kit-register-end

local imgui
do
    local ok, mod = pcall(require, 'imgui')
    if ok then
        imgui = mod
    end
end

local function chat_mode_open()
    local c = AshitaCore and AshitaCore.GetChatManager and AshitaCore:GetChatManager()
    if not c then return false end
    local ok, open = pcall(function() return c:IsInputOpen() end)
    return ok and (open == true or (type(open) == 'number' and open ~= 0))
end

local function in_game()
    local ok, v = pcall(function()
        return AshitaCore:GetMemoryManager():GetParty():GetMemberIsActive(0)
    end)
    return ok and (v == 1 or v == true)
end

local function player_name()
    local ok, n = pcall(function()
        local party = AshitaCore:GetMemoryManager():GetParty()
        if party:GetMemberIsActive(0) == 1 then return party:GetMemberName(0) end
        return nil
    end)
    return ok and type(n) == 'string' and n ~= '' and n or nil
end

local function now()
    if ashita and ashita.time and type(ashita.time.get_tick64) == 'function' then
        local ok, n = pcall(ashita.time.get_tick64)
        if ok and type(n) == 'number' then
            return n / 1000
        end
    end

    return os.clock()
end

-- chat lines carry no add-on tag; lines about something going wrong keep it, so you know who is talking
local raw_print = print
rawset(_G, 'print', function(first, ...)
    if G.Dbg and first ~= nil then G.Dbg.log('chat', first) end -- the Debug report's ring buffer keeps the line as the add-on said it
    if type(first) == 'string' and not first:find('error', 1, true) and not first:find('could not', 1, true) then
        first = first:gsub('^%[GambitsRevamped%] ', ''):gsub('^%[GearSwap%] ', '')
    end
    return raw_print(first, ...)
end)

local function log(text, err)
    if err then
        print('[GambitsRevamped] ' .. tostring(text))
    end
end

local function chat()
    local ok, c = pcall(function() return AshitaCore:GetChatManager() end)
    return ok and c or nil
end

-- ---------------------------------------------------------------- settings
local DEFAULTS = { theme = 'ffxii', font = 'auto', scale = 100, interval = 1.5, gsq_enabled = false, hide_echo = true, quiet = true, at_chat = true, win_w = 0, win_h = 0, opacity = 85, density = 'roomy', size_v = 0, refs = true, vault = '', gearswap = false, gear_gambits = false, gear_tp_guard = true, gear_noblink = false, vault_on = false, vault_up = true, vault_path = '', button = true, button_stay = false, btn_x = 0, btn_y = 0 }

local settingsLib
do
    local ok, mod = pcall(require, 'settings')
    if ok and type(mod) == 'table' and type(mod.load) == 'function' then
        settingsLib = mod
    end
end

local function clean_settings(s)
    -- an imported theme ("custom_<name>", from exports/themes/) is registered only once the editor has started: keep its name
    s.theme = (Ed.THEMES[s.theme or ''] or tostring(s.theme or ''):match('^custom_[%w_]+$')) and s.theme or 'ffxii'
    s.font = (s.font == 'default' or s.font == 'ivalice') and s.font or 'auto'
    s.scale = math.max(70, math.min(200, math.floor(((tonumber(s.scale) or 100) + 5) / 10) * 10))
    s.interval = math.max(1.5, math.min(5.0, tonumber(s.interval) or 1.5))
    -- the old Squad Rule Set editor (!gsq, gambits_squad.lua): OFF unless the player turned it on in Options (the player switched the server
    -- module off; every !gsq line then made the client say "A command error occurred")
    s.gsq_enabled = s.gsq_enabled == true
    s.hide_echo = s.hide_echo ~= false
    s.refs = s.refs ~= false -- Obsidian References panel (gr_refs.lua), default on
    s.vault = type(s.vault) == 'string' and s.vault or '' -- '' = find <install>/squad-chat/vault from the addon folder
    s.quiet = s.quiet ~= false -- the QUIET chat filter (gr_transport.lua), default on
    s.win_w = math.max(0, math.floor(tonumber(s.win_w) or 0)) -- the window size the player left (pixels; 0 = not set yet)
    s.win_h = math.max(0, math.floor(tonumber(s.win_h) or 0))
    s.opacity = math.max(40, math.min(100, math.floor(tonumber(s.opacity) or 85)))   -- window see-through: 100 = solid
    s.density = (s.density == 'compact' or s.density == 'normal') and s.density or 'roomy'   -- row spacing (View: Compact / Normal / Roomy)
    s.vault_on = s.vault_on == true -- the Gambits vault sync (gr_vault.lua): OFF by default in release 1
    s.vault_up = s.vault_up ~= false -- write-back (read my edits as pending changes), only matters when the vault is on
    s.vault_path = type(s.vault_path) == 'string' and s.vault_path or '' -- '' = the GambitsVault folder next to this addon folder
    s.gearswap = s.gearswap == true -- the GearSwap master switch (gr_gearsets.lua): OFF unless you turned it on
    s.theirs_paused = s.theirs_paused == true -- Pause XI Forever Gambits (gr_editor.lua): kept, so their Gambits stays paused after a restart
    s.theirs_ack = s.theirs_ack == true -- the player pressed the Pause XI Forever Gambits button once, either way: it stops pulsing for good
    s.mate_orders = s.mate_orders == true -- /say or /tell to a mate passed on as !ask chat (G.mate_order); settings file only, default OFF (and only with the party request router on the server)
    s.at_chat = s.at_chat ~= false -- Options: Auto-translate in bot chat (gr_at_chat.lua), default on (it was on for every player with an Active mate)
    s.reduce_motion = s.reduce_motion == true -- the wipe between two views (the mate Gear tab, xikit xk_wipe): off = it plays
    s.button = s.button ~= false -- the small floating Gambits button (gr_button.lua): on unless turned off
    s.button_stay = s.button_stay == true -- false: it hides while the window is open
    s.btn_x, s.btn_y = tonumber(s.btn_x) or 0, tonumber(s.btn_y) or 0 -- where the player left it (0, 0 = not placed yet)
    s.gear_gambits = s.gear_gambits == true -- Gear Gambits (gr_gear.lua), Options > Experimental: DISABLED in the first release
    s.gear_tp_guard = s.gear_tp_guard ~= false -- Gear: your weapons are not swapped while you hold TP (default ON)
    s.gear_noblink = s.gear_noblink == true -- No blink in combat (gr_noblink.lua): your look is not redrawn while engaged (default OFF)
    s.first_run = (s.first_run == 'yes' or s.first_run == 'no') and s.first_run or '' -- the first-run default gambits question (gr_first_run.lua): '' = not asked yet
    s.gear_ui = type(s.gear_ui) == 'table' and s.gear_ui or {} -- Gear windows: the set editor's place and size, the collapsed overview (gr_gear_ui.lua)
    s.gear_owner = type(s.gear_owner) == 'table' and s.gear_owner or {} -- per character: default owner and job overrides (older settings store just the default)
    if (tonumber(s.size_v) or 0) < 2 then s.win_w, s.win_h, s.size_v = 0, 0, 2 end   -- once: the old small size goes, 1100 x 700 is the default
    return s
end

local function load_settings()
    local s
    if settingsLib then
        local d = {}
        for k, v in pairs(DEFAULTS) do
            d[k] = v
        end

        local makeT = rawget(_G, 'T') -- Ashita's common.lua table helper (this file's own T is the transport)
        if type(makeT) == 'function' then
            d = makeT(d)
        end

        local ok, loaded = pcall(settingsLib.load, d)
        s = ok and loaded or nil

        -- Settings are per character. Ashita hands out a NEW table at login, logout and character switch (and saves that one), so keep it:
        -- an addon loaded at the title screen would otherwise keep the nobody's table, and Gear Gambits would not be per character.
        if type(settingsLib.register) == 'function' then
            pcall(settingsLib.register, 'settings', 'gambitsrevamped_character', function(new)
                if type(new) ~= 'table' or new == G.settings then return end
                G.settings = clean_settings(new)
                G.saved_fallback = nil -- the character table is the truth now, not the file read ahead of it
                if Ed.reset_switch_cache then pcall(Ed.reset_switch_cache) end -- the two buttons read the saved switches again (they cached the nobody's)
                if G.Refs then G.Refs.on, G.Refs.override = G.settings.refs, G.settings.vault end
                pcall(Ed.set_theme, G.settings.theme)
                if G.Gear then pcall(G.Gear.character_changed) end
                if G.P and G.P.reload_set then pcall(G.P.reload_set) end
            end)
        end
    end

    if type(s) ~= 'table' then
        s = {}
        for k, v in pairs(DEFAULTS) do
            s[k] = v
        end
    end

    s.poll_seconds = nil -- an old file may carry it: polling is gone, the value is dropped unread
    G.settings = clean_settings(s)
    if G.Refs then G.Refs.on, G.Refs.override = G.settings.refs, G.settings.vault end
end

local function save_settings()
    if settingsLib and type(settingsLib.save) == 'function' then
        pcall(settingsLib.save)
    end
end

-- The two saved switches (theirs_paused, sqa_off) belong to the CHARACTER profile. Ashita's settings lib only leaves its `defaults` table once
-- it knows the login (logged_in, name, server_id); an add-on loaded late (after the world is up) can sit on `defaults` for the whole session.
-- Until the profile is the one in G.settings the saved switches are not applied: they would be read from the wrong table.
local function profile_ready()
    if not settingsLib then return true end -- no settings lib: nothing is saved, nothing to wait for
    local ok, r = pcall(function()
        return settingsLib.logged_in == true and type(settingsLib.name) == 'string' and #settingsLib.name > 0 and (tonumber(settingsLib.server_id) or 0) > 0
    end)
    return ok and r == true
end

-- the character file read directly (<name>_<serverid>/settings.lua under config/addons/<this add-on>/), only for theirs_paused and sqa_off
local function read_character_flags()
    local ok, res = pcall(function()
        local name, sid = settingsLib and settingsLib.name, settingsLib and tonumber(settingsLib.server_id)
        if type(name) ~= 'string' or name == '' then name = player_name() end
        if not sid or sid <= 0 then sid = tonumber(AshitaCore:GetMemoryManager():GetParty():GetMemberServerId(0)) end
        if type(name) ~= 'string' or name == '' or not sid or sid <= 0 then return nil end
        local f = io.open(('%s\\config\\addons\\%s\\%s_%d\\settings.lua'):format(AshitaCore:GetInstallPath(), addon.name, name, sid), 'rb')
        if not f then return nil end
        local src = f:read('*a')
        f:close()
        local env = { require = function() end, T = function(t) return t or {} end }
        local fn = load(src, '=character settings', 't', env)
        local t = fn and fn()
        if type(t) ~= 'table' then return nil end
        return { theirs_paused = t.theirs_paused == true, sqa_off = t.sqa_off == true }
    end)
    return ok and res or nil
end

-- the saved switches as they stand now, or nil while they cannot be known yet: (theirs_paused, sqa_off, source)
local function saved_switches()
    if profile_ready() then return G.settings.theirs_paused == true, G.settings.sqa_off == true, 'profile' end
    -- still on `defaults` about 10 s into the game: read the character file ourselves, once; the lib's callback overrides it when it comes
    if G.booted_for_at ~= nil and now() - G.booted_for_at > 10 then
        if G.saved_fallback == nil then G.saved_fallback = read_character_flags() or false end
        if G.saved_fallback then return G.saved_fallback.theirs_paused == true, G.saved_fallback.sqa_off == true, 'file' end
    end
    return nil
end

-- run every frame in game: applies the saved switches once per session, each at its old delay, and only against the real profile
local function reapply_saved_switches()
    if G.booted_for_at == nil or (G.theirs_reapplied and G.sqa_reapplied) then return end
    local tp, sqa = saved_switches()
    if tp == nil then return end
    -- Pause XI Forever Gambits was pressed in an earlier session: quiet their squad actions once, after it had time to load.
    -- Their own commands only; nothing of theirs is edited. (XI Forever's launcher may not load their Gambits at all: the unload then answers "not loaded".)
    if tp and not G.theirs_reapplied and now() - G.booted_for_at > 12 then
        G.theirs_reapplied = true
        local c = chat()
        if c then
            pcall(function() c:QueueCommand(1, '/addon unload Gambits') end)
            if Ed._S then Ed._S.theirsLoaded = false end
            pcall(function() c:QueueCommand(1, '!idle on') end)
        end
    end
    -- Squad actions was turned off in an earlier session: the server keeps the switches, this asks once more after the squad had time to come out
    if sqa and not G.sqa_reapplied and now() - G.booted_for_at > 25 then
        G.sqa_reapplied = true
        if Ed.gown and Ed.gown.squads_actions then pcall(Ed.gown.squads_actions, true) end
    end
end

local function scale()
    return (G.settings and G.settings.scale or 100) / 100
end

local function s(px)
    return math.max(1, math.floor((px or 0) * scale() + 0.5))
end

-- ---------------------------------------------------------------- files (config/addons/GambitsRevamped/)
local function root()
    local ok, base = pcall(function() return AshitaCore:GetInstallPath() end)
    if not ok or type(base) ~= 'string' or base == '' then
        return nil
    end

    if not base:match('[/\\]$') then
        base = base .. '/'
    end

    local dir = base .. 'config/addons/GambitsRevamped/'
    if not G.rootMade then
        G.rootMade = true
        if ashita and ashita.fs and type(ashita.fs.create_directory) == 'function' then
            pcall(ashita.fs.create_directory, dir)
        end
    end

    return dir
end

local function serialize(v, indent)
    indent = indent or ''
    local t = type(v)
    if t == 'string' then
        return string.format('%q', v)
    elseif t == 'number' or t == 'boolean' then
        return tostring(v)
    elseif t ~= 'table' then
        return 'nil'
    end

    local keys = {}
    for k in pairs(v) do
        if type(k) == 'string' or type(k) == 'number' then
            keys[#keys + 1] = k
        end
    end

    table.sort(keys, function(a, b)
        if type(a) == type(b) then return a < b end
        return type(a) == 'number'
    end)

    local inner, parts = indent .. '    ', {}
    for _, k in ipairs(keys) do
        local key = type(k) == 'number' and ('[' .. k .. ']') or (k:match('^[%a_][%w_]*$') and k or ('[' .. string.format('%q', k) .. ']'))
        parts[#parts + 1] = inner .. key .. ' = ' .. serialize(v[k], inner)
    end

    return '{\n' .. table.concat(parts, ',\n') .. '\n' .. indent .. '}'
end
G.serialize = serialize

-- writes "return <value>" safely: .tmp, then replace (the old file is kept as .bak)
local function writefile(path, value, comment)
    local ok, text = pcall(serialize, value)
    if not ok then
        return false, text
    end

    local data = '-- ' .. (comment or 'GambitsRevamped') .. '\nreturn ' .. text .. '\n'
    local tmp, bak = path .. '.tmp', path .. '.bak'
    local f, err = io.open(tmp, 'wb')
    if not f then
        return false, err
    end

    f:write(data)
    f:close()
    os.remove(bak)
    os.rename(path, bak)
    local moved, why = os.rename(tmp, path)
    if not moved then
        os.rename(bak, path)
        return false, why
    end

    return true
end
G.writefile = writefile

-- ---------------------------------------------------------------- errors: kept, never lost in the chat
-- Every failure of a guarded handler (draw, present, events, commands) goes to config/addons/GambitsRevamped/errors.log with the
-- time, where, the build and the full traceback; a repeat only counts up. The chat gets one short pointer a minute at most; the
-- window shows the last one in red with a Copy button; /gambit errors prints the last five, /gambit errors clear forgets them.
G.BUILD = 'dev' -- an install may put its build id in BUILD.txt next to this file
G.errlog = { list = {}, chatAt = -1000, MAX = 20, FILE_MAX = 200 * 1024, CHAT_GAP = 60 }

function G.build_id()
    if G.buildRead == nil then
        G.buildRead = G.BUILD
        local f = io.open(base_path() .. 'BUILD.txt', 'rb')
        if f then
            local id = tostring(f:read('*l') or ''):match('^%s*(%S+)')
            f:close()
            if id then G.buildRead = id end
        end
    end
    return tostring(G.buildRead) .. ' v' .. tostring(addon.version)
end

local function traceback(e)
    local ok, tb = pcall(debug.traceback, tostring(e), 2)
    return ok and tb or tostring(e)
end
G.traceback = traceback

local function errlog_write(text)
    local dir = root()
    if not dir then return end
    local path = dir .. 'errors.log'
    local f = io.open(path, 'rb')
    if f then
        local size = f:seek('end') or 0
        f:close()
        if size > G.errlog.FILE_MAX then
            os.remove(path .. '.1')
            os.rename(path, path .. '.1')
        end
    end
    f = io.open(path, 'ab')
    if f then
        f:write(text)
        f:close()
    end
end

-- name: where (window, present, command ...); err: the error; tb: its traceback (optional)
local function report(name, err, tb)
    local E = G.errlog
    local t = now()
    local first = tostring(err):match('^[^\n]*') or ''
    if G.Dbg then G.Dbg.log('error', tostring(name) .. ': ' .. first) end
    local key = tostring(name) .. '|' .. first
    local item
    for _, it in ipairs(E.list) do
        if it.key == key then item = it break end
    end
    local stamp = os.date('%Y-%m-%d %H:%M:%S')
    if item then
        item.count, item.last, item.at = item.count + 1, stamp, t
        -- a repeat (60 a second while a panel fails) is one short line a minute in the file, with the count so far
        if t - (item.loggedAt or -1000) >= 60 then
            item.loggedAt = t
            pcall(errlog_write, string.format('[%s] repeat x%d %s: %s\n', stamp, item.count, tostring(name), first))
        end
    else
        item = { key = key, name = tostring(name), err = first, text = tb or tostring(err), count = 1, first = stamp, last = stamp,
                 at = t, loggedAt = t }
        E.list[#E.list + 1] = item
        if #E.list > E.MAX then table.remove(E.list, 1) end
        pcall(errlog_write, string.format('[%s] build %s, %s error:\n%s\n\n', stamp, G.build_id(), item.name, item.text))
    end
    E.last = item
    if t - E.chatAt >= E.CHAT_GAP then
        E.chatAt = t
        print('[GambitsRevamped] error in ' .. tostring(name) .. ': /gambit errors')
    end
end
G.report = report

local function guarded(name, fn)
    return function(...)
        local ok, err = xpcall(fn, traceback, ...)
        if not ok then
            report(name, tostring(err):match('^[^\n]*'), err)
        end
    end
end
G.guarded = guarded

-- the red line at the bottom of the window: the last error, cut to 120 characters, and Copy (the full text to the clipboard)
function G.draw_last_error()
    local it = G.errlog.last
    if not it or not imgui then return end
    local text = it.name .. ': ' .. it.err
    if #text > 120 then text = text:sub(1, 117) .. '...' end
    if it.count > 1 then text = text .. '  (x' .. it.count .. ')' end
    imgui.TextColored({ 1.0, 0.45, 0.40, 1.0 }, 'Last error: ' .. text)
    imgui.SameLine()
    if imgui.Button('Copy##gr-err-copy') then
        local full = string.format('GambitsRevamped %s, %s error (x%d, %s):\n%s', G.build_id(), it.name, it.count, it.last, it.text)
        if not (imgui.SetClipboardText and pcall(imgui.SetClipboardText, full)) then
            print('[GambitsRevamped] the clipboard is not available: the full text is in config/addons/GambitsRevamped/errors.log')
        end
    end
    if imgui.IsItemHovered() and imgui.SetTooltip then imgui.SetTooltip('Copy the full error (with its traceback) to paste it.') end
end

-- /gambit errors [clear]: the last five, full text, wrapped for the chat
function G.errors_command(word)
    local E = G.errlog
    if word == 'clear' then
        E.list, E.last = {}, nil
        pcall(errlog_write, string.format('[%s] cleared (/gambit errors clear)\n\n', os.date('%Y-%m-%d %H:%M:%S')))
        print('[GambitsRevamped] errors cleared.')
        return
    end
    if #E.list == 0 then
        print('[GambitsRevamped] no errors this session (the log is config/addons/GambitsRevamped/errors.log).')
        return
    end
    print(string.format('[GambitsRevamped] the last %d of %d errors (build %s; all in config/addons/GambitsRevamped/errors.log):',
        math.min(5, #E.list), #E.list, G.build_id()))
    for i = math.max(1, #E.list - 4), #E.list do
        local it = E.list[i]
        print(string.format('[GambitsRevamped] %d. %s error, x%d, %s:', i, it.name, it.count, it.last))
        for line in (it.text .. '\n'):gmatch('([^\n]*)\n') do
            line = line:gsub('\t', '  ')
            while #line > 110 do
                print('[GambitsRevamped]    ' .. line:sub(1, 110))
                line = '  ' .. line:sub(111)
            end
            if line:match('%S') then print('[GambitsRevamped]    ' .. line) end
        end
    end
end

-- ---------------------------------------------------------------- the window (whole-window theme, FFXIPort 1.2.0 pattern)
-- The colours, the style numbers and the font of the window are pushed by the shared kit (core/shared/xikit/xk_ui_chrome.lua), the same code
-- every window of the product uses. push_theme returns a token that pop_theme closes exactly (also after a failed push).
local Kit = {}
local function kit_module(name)
    local ok, mod = pcall(require, 'xikit.' .. name)
    if ok and type(mod) == 'table' then return mod end
    local ok2, mod2 = pcall(dofile, base_path() .. 'xikit/' .. name .. '.lua')
    if ok2 and type(mod2) == 'table' then return mod2 end
    error('GambitsRevamped: xikit/' .. name .. '.lua could not be loaded: ' .. tostring(ok2 and 'not a module' or mod2))
end
Kit.Chrome, Kit.Font = kit_module('xk_ui_chrome'), kit_module('xk_ui_font')
G.Kit = Kit

local function push_theme()
    local settings = G.settings or {}
    local token = Kit.Chrome.push(imgui, Ed.theme, {
        opacity = (settings.opacity or 85) / 100, density = settings.density or 'roomy', scale = scale(),
        font = G.font, fontPx = G.fontPx, fontMode = G.fontMode,
    })
    -- the custom font belongs to the FFXII look only: the other themes keep Ashita's own font
    if G.font and Ed.theme.ffxii and imgui.PushFont then
        if token.mode then G.fontMode = token.mode end
        G.fontStatus = token.font and ('FFXII font on (' .. tostring(G.fontMode) .. ')') or 'FFXII font: PushFont failed'
    end

    return token
end

local function pop_theme(token)
    Kit.Chrome.pop(imgui, token)
end

G.MIN_W, G.MIN_H = 720, 420  -- unscaled minimum window size

-- Saves the window size once it has stopped changing for a second (not every frame while the player drags it)
function G.remember_size()
    if not imgui.GetWindowSize then
        return
    end

    local a, b = imgui.GetWindowSize()
    local w = type(a) == 'table' and (a[1] or a.x) or a
    local h = type(a) == 'table' and (a[2] or a.y) or b
    w, h = math.floor(tonumber(w) or 0), math.floor(tonumber(h) or 0)
    if w <= 0 or h <= 0 then
        return
    end

    local t = now()
    if math.abs(w - G.settings.win_w) <= 1 and math.abs(h - G.settings.win_h) <= 1 then
        G.pendingSize = nil
        return
    end

    if G.pendingSize == nil or G.pendingSize.w ~= w or G.pendingSize.h ~= h then
        G.pendingSize = { w = w, h = h, at = t }
    elseif t - G.pendingSize.at >= 1.0 then
        G.settings.win_w, G.settings.win_h = w, h
        G.pendingSize = nil
        save_settings()
    end
end

-- /gambit ask and the header's Ask button: the shared Ask window opens only while Gambits Revamped is Activated (one plain line says so otherwise);
-- an open window can always be closed
function G.ask_toggle()
    if not G.Ask then return false end
    if not G.Ask.is_open() then
        local why = Ed.ask_gate and Ed.ask_gate() or nil
        if why then print('[GambitsRevamped] ' .. why) return false end
    end
    G.Ask.toggle()
    return true
end

-- the gear mini menu: a small window you can drag anywhere, open while the setting is on
function G.gear_mini()
    local token = push_theme()
    local open = { true }
    local ok, err = pcall(function()
        if imgui.Begin('Gear Gambits###gr-gear-mini', open, rawget(_G, 'ImGuiWindowFlags_AlwaysAutoResize') or 64) then G.Gear.draw_mini(imgui, Ed, Ed.ui) end
        imgui.End()
    end)
    pop_theme(token)
    if not open[1] then G.Gear.set_mini(false) end
    if not ok then error(err, 0) end
end

local function render()
    if not G.open[1] or imgui == nil then
        if G.Lay then G.Lay.clear('gr_window') end
        return
    end

    local token = push_theme()
    local began, shown = false, false
    local ok, err = xpcall(function()
        -- resizable (FFXIPort 1.2.0's pattern): the minimum grows with the scale; the size the player left is used again
        if imgui.SetNextWindowSizeConstraints then
            local big = rawget(_G, 'FLT_MAX') or 3.0e38
            imgui.SetNextWindowSizeConstraints({ s(G.MIN_W), s(G.MIN_H) }, { big, big })
        end

        if not G.sizeApplied and imgui.SetNextWindowSize then
            local w, h = G.settings.win_w, G.settings.win_h
            imgui.SetNextWindowSize({ w > 0 and w or s(1100), h > 0 and h or s(700) }, rawget(_G, 'ImGuiCond_Always') or 1)
            G.sizeApplied = true
        end

        local flags = rawget(_G, 'ImGuiWindowFlags_NoCollapse') or 0
        shown = imgui.Begin('Gambits Revamped##GambitsRevamped', G.open, flags)
        began = true
        if not G.open[1] and Ed.gambit_edit and Ed.gambit_edit.guard(function() G.open[1] = false end) then
            G.open[1] = true
        end
        if shown then
            local zoom = Kit.Chrome.zoom(token, scale())
            if (not token.font or token.plain) and zoom ~= 1 and imgui.SetWindowFontScale then
                imgui.SetWindowFontScale(zoom)
            end

            G.remember_size()
            if G.Lay and imgui.GetWindowPos and imgui.GetWindowSize then
                local px, py = imgui.GetWindowPos()
                local sw, sh = imgui.GetWindowSize()
                if type(px) == 'table' then px, py = px[1] or px.x, px[2] or px.y end
                if type(sw) == 'table' then sw, sh = sw[1] or sw.x, sw[2] or sw.y end
                if tonumber(px) and tonumber(py) and tonumber(sw) and tonumber(sh) then G.Lay.set('gr_window', px, py, sw, sh, 'win') end
            end
            if G.W then G.W._drawn = false end
            Ed.draw()
            if G.errlog.last then pcall(G.draw_last_error) end
            if G.Vault then pcall(G.Vault.draw, imgui, Ed.theme) end -- the 'Vault changes' window (its own window; draws only when something waits)
            -- /gambit wiki opened the panel and the Selected gambit editor did not draw it: show it here
            if G.W and G.W.state.open and not G.W._drawn then pcall(G.W.draw_panel, imgui, Ed.theme) end
        end
    end, traceback)

    if began then
        -- ImGui complains at End when SetCursorPos left the cursor past the last item (a list drawn over the window puts it back
        -- where it was): an empty item closes the window cleanly
        pcall(function() imgui.Dummy({ 0, 0 }) end)
        pcall(imgui.End)
    end

    pop_theme(token)
    if not ok then
        report('window', tostring(err):match('^[^\n]*'), err)
    end
end
G.render = render

-- ---------------------------------------------------------------- commands
local choose_font -- (defined with the fonts below; /gambit font calls it)
local function help()
    for _, line in ipairs({
        '/gambit  - show or hide the Gambits Revamped window (/gambit show, /gambit hide)',
        '/gambit ask  - the Ask the squad window (the Ask button in the window header)',
        '/gambit player on|off|why|menu  - your own character\'s automation (off by default; /gambit player alone says its state)',
        '/gambit order <mate|slot> pause|resume|songs ...|gear ...  - one order for one mate (/gambit order alone shows every form)',
        '/gambit gear on|off|status  - Gear Gambits (off by default; Options > Experimental)',
        '/gambit ping [n] [gap]  - n round trips to the server (and refusals by the game)',
        '/gambit theme ffxii|classic|squad|crimson|archades|bhujerba|nabudis|rabanastre',
        '/gambit mate <slot>  - open on that squad mate (0 = you)',
        '/gambit wiki <term>|reload  - BG Wiki excerpts from your local index (advisory, nothing is sent)',
        '/gambit wiki setup|build [folder]|stop  - helper status; build the Lua pack in slices (no Python needed)',
        '/gambit load [starter|standard|full]  - every squad mate to Gambits (Activate Gambits Revamped); /gambit stop  - Stop all (every mate stops, and your own Automate)',
        '/gambit opacity 40-100  - how see-through the window is (100 = solid)',
        '/gambit font auto|default|ivalice',
        '/gambit interval <1.5-5>  - seconds between two chat lines (now ' .. string.format('%.2f', T.get_interval()) .. ' s)',
        '/gambit scale <70-200>  - window size in percent',
        '/gambit blink on|off|now  - No blink: gear swaps (fights, Gear Gambits casts) do not redraw you unless the weapons change (default off); now = Update look. For a fixed look use the game\'s /lockstyle',
        '/gambit button on|off|stay|hide  - the small Gambits button that opens this window (stay = keep it while the window is open)',
        '/gambit rulecmds on|off  - Apply live: Save sends gambit edits as !gown rule lines (default on; off = the file only)',
        '/gambit gsq on|off  - the old Squad Gambit List editor (!gsq, needs gambits_squad.lua on the server; default off)',
        '/gambit echo on|off  - hide (on, default) or show this addon\'s own chat lines; echo debug shows everything and logs what it sends',
        '/gambit quiet on|off|list  - hide (on, default) the server\'s Gambits / Squads system lines in the chat; list shows what is hidden',
        '/gambit vault on|off|up on|off|sync|pull|path <folder>|open|status  - the Gambits vault notes (default OFF; your edits come back as PENDING changes you accept)',
        '/gambit refs on|off  - Obsidian References (read only notes from the Squads vault) beside the mate and the selected gambit',
        '/gambit ticket (or report)  - report a problem: opens a pre-filled GitHub page (nothing is sent from the game)',
        '/gambit errors [clear]  - the last five errors in full (all of them: config/addons/GambitsRevamped/errors.log)',
        '/gambit debug [local]  - the Debug report: one text file for when a gambit did not fire (nothing is sent; local = do not ask the engine)',
    }) do
        print('[GambitsRevamped] ' .. line)
    end
end

function G.command(words)
    local sub = string.lower(words[1] or '')
    if sub == '' or sub == 'show' or sub == 'toggle' then
        G.open[1] = (sub == 'show') or not G.open[1]
    elseif sub == 'hide' then
        G.open[1] = false
    elseif sub == 'button' then
        -- /gambit button on|off|stay|hide: the small floating Gambits button (gr_button.lua); stay = keep it while the window is open
        local word = string.lower(words[2] or '')
        if word == 'on' or word == 'off' then
            G.settings.button = word == 'on'
            save_settings()
        elseif word == 'stay' or word == 'hide' then
            G.settings.button, G.settings.button_stay = true, word == 'stay'
            save_settings()
        elseif word ~= '' and word ~= 'status' then
            print('[GambitsRevamped] button: use /gambit button on|off|stay|hide')
            return
        end
        print(string.format('[GambitsRevamped] the Gambits button is %s%s.', G.settings.button ~= false and 'ON' or 'OFF',
            (G.settings.button ~= false and G.settings.button_stay) and ' (it stays while the window is open)' or ''))
    elseif sub == 'blink' then
        -- /gambit blink on|off|now: No blink (gr_noblink.lua), saved, default OFF; now = Update look
        local word = string.lower(words[2] or '')
        if not G.NB then
            print('[GambitsRevamped] blink: gr_noblink.lua is not loaded')
            return
        end
        if word == 'on' or word == 'off' then
            G.NB.set_enabled(word == 'on')
        elseif word == 'now' or word == 'update' then
            local ok, why = G.NB.show_now()
            print('[GambitsRevamped] ' .. (ok and 'Update look: your character now shows the gear you wear.' or ('Update look: ' .. tostring(why))))
            return
        elseif word ~= '' and word ~= 'status' then
            print('[GambitsRevamped] blink: use /gambit blink on|off|now')
            return
        end
        print(string.format('[GambitsRevamped] No blink is %s%s.', G.NB.enabled() and 'ON' or 'OFF',
            G.NB.enabled() and ' (gear still swaps; only a weapon change redraws you; /gambit blink now shows your gear)' or ''))
    elseif sub == 'ask' then
        -- /gambit ask: the shared "Ask the squad" window (xikit xk_ask.lua, one window for both addons), one line per press through the shared hidden transport
        if G.Ask then G.ask_toggle() else print('[GambitsRevamped] ask: xikit/xk_ask.lua is not loaded') end
    elseif sub == 'mate' then
        -- /gambit mate <slot>: open on that squad mate (0 = you); the Squads menu's Gambits buttons use it
        G.open[1] = true
        local slot = tonumber(words[2])
        if slot and Ed.pick_mate then pcall(Ed.pick_mate, slot) end
    elseif sub == 'load' or sub == 'stop' then
        -- /gambit load [starter|standard|full] (the old words beginner|intermediate|advanced work too): every squad mate to Gambits (the Activate Gambits Revamped button); /gambit stop: Stop all
        local tier = string.lower(words[2] or '')
        tier = ({ starter = 'beginner', standard = 'intermediate', full = 'advanced' })[tier] or tier    -- the new words are the same levels as the old ones
        if sub == 'stop' then
            pcall(Ed.stop_all)
        elseif tier ~= '' and tier ~= 'beginner' and tier ~= 'intermediate' and tier ~= 'advanced' then
            print('[GambitsRevamped] use: /gambit load [starter|standard|full]  (default: the last level picked, else each mate keeps her own, Standard at first)')
        else
            pcall(Ed.activate_all, tier ~= '' and tier or nil) -- the same one-click flow as the button (load, recall if needed, confirm)
        end
    elseif sub == 'player' then
        -- /gambit player [menucheck on|off | debug [on|off] | menu]: your own character's automation (gr_player.lua)
        if G.P then G.P.command(words) else print('[GambitsRevamped] player: gr_player.lua is not loaded') end
    elseif sub == 'wiki' then
        -- /gambit wiki <term> | reload: the local BG Wiki lookup panel (gr_wiki.lua); display only
        if not G.W then print('[GambitsRevamped] wiki: gr_wiki.lua is not loaded') return end
        G.open[1] = true
        G.W.command(words)
    elseif sub == 'ticket' or sub == 'report' then
        -- /gambit ticket: the Report a problem window (gr_ticket.lua); opens a pre-filled GitHub page only when its button is pressed
        if G.Tk then G.Tk.show() else print('[GambitsRevamped] ticket: gr_ticket.lua is not loaded') end
    elseif sub == 'debug' then
        -- /gambit debug [local]: the Debug report (the Options button does the same)
        G.debug_report(string.lower(words[2] or '') == 'local')
    elseif sub == 'errors' then
        -- /gambit errors [clear]: the last five errors in full (they are all in config/addons/GambitsRevamped/errors.log)
        G.errors_command(string.lower(words[2] or ''))
    elseif sub == 'order' then
        -- /gambit order <mate|slot> pause|resume | songs <song ...> [on <member>] [once] | songs off (a GearSwap file can send it)
        G.order(words)
    elseif sub == 'ping' then
        G.open[1] = true
        Ed.ping(tonumber(words[2]) or 10, tonumber(words[3]))
    elseif sub == 'echo' then
        local tp, word = G.tp, string.lower(words[2] or '')
        if tp == nil then
            print('[GambitsRevamped] echo: the addon did not start')
        elseif word == 'on' or word == 'off' then
            tp:set_hide(word == 'on')
            tp:set_debug(false)
            G.settings.hide_echo = word == 'on'
            T.set_hide_echo(word == 'on')
            save_settings()
        elseif word == 'debug' then
            tp:set_debug(true) -- this session only
        elseif word ~= '' and word ~= 'status' then
            print('[GambitsRevamped] echo: use /gambit echo on|off|debug')
            return
        end

        if tp then
            local st = tp.stats
            print(string.format('[GambitsRevamped] echo is %s. hidden so far: %d echo, %d machine, %d reply, %d header lines; sent %d commands.',
                tp.debug and 'DEBUG (everything shows)' or (tp.hide and 'ON (own traffic hidden)' or 'OFF (everything shows)'),
                st.echo, st.machine, st.reply, st.header, st.sent))
        end
    elseif sub == 'quiet' then
        -- /gambit quiet on|off|list: the QUIET filter (gr_transport.lua T.QUIET, docs/CHAT_MESSAGES.md); saved, default on
        local tp, word = G.tp, string.lower(words[2] or '')
        if tp == nil then
            print('[GambitsRevamped] quiet: the addon did not start')
            return
        end
        if word == 'on' or word == 'off' then
            tp:set_quiet(word == 'on')
            G.settings.quiet = word == 'on'
            save_settings()
        elseif word == 'list' then
            for m, what in pairs(Transport.SERVER_MODES) do
                print(string.format('[GambitsRevamped]   mode %d hidden (except real game messages): %s', m, what))
            end
            for _, q in ipairs(Transport.QUIET) do
                print(string.format('[GambitsRevamped]   %s%s', q.what, ((tp.hidden or {})[q.what] or 0) > 0 and (' (hidden ' .. tp.hidden[q.what] .. ')') or ''))
            end
            print('[GambitsRevamped]   -- also hidden for ' .. Transport.ACT_WINDOW .. ' s after Activate Gambits Revamped / Call squad / Stop all / a load:')
            for _, q in ipairs(Transport.ACT_QUIET) do
                print(string.format('[GambitsRevamped]   %s%s', q.what, ((tp.hidden or {})[q.what] or 0) > 0 and (' (hidden ' .. tp.hidden[q.what] .. ')') or ''))
            end
            for _, h in ipairs(tp:hidden_counts()) do
                print(string.format('[GambitsRevamped]   hidden this session: %5d  %s', h.n, h.what))
            end
        elseif word ~= '' and word ~= 'status' then
            print('[GambitsRevamped] quiet: use /gambit quiet on|off|list')
            return
        end
        print(string.format('[GambitsRevamped] quiet is %s: %d lines hidden so far (%d known kinds, /gambit quiet list).',
            tp.debug and 'DEBUG (everything shows)' or (tp.quiet and 'ON' or 'OFF (everything shows)'), tp.stats.quiet or 0, #Transport.QUIET))
    elseif sub == 'refs' then
        -- /gambit refs on|off: the Obsidian References panel (gr_refs.lua, read only); saved, default on
        local word = string.lower(words[2] or '')
        if not G.Refs then print('[GambitsRevamped] refs: gr_refs.lua is not loaded') return end
        if word == 'on' or word == 'off' then
            G.Refs.on, G.settings.refs = word == 'on', word == 'on'
            save_settings()
            if G.Refs.on then pcall(G.Refs.load, G.Refs.addonPath, G.Refs.override) end
        elseif word ~= '' and word ~= 'status' then
            print('[GambitsRevamped] refs: use /gambit refs on|off')
            return
        end
        print(string.format('[GambitsRevamped] Obsidian References: %s%s', G.Refs.on and 'ON' or 'OFF',
            G.Refs.on and G.Refs.loaded and (G.Refs.found and string.format(' (%d notes, %s)', #G.Refs.notes, tostring(G.Refs.vault)) or ' (Obsidian vault not found)') or ''))
    elseif sub == 'vault' then
        -- /gambit vault on|off|up on|off|sync|pull|path <folder>|open|status: the Gambits vault sync (gr_vault.lua), OFF by default
        if not G.Vault then print('[GambitsRevamped] vault: gr_vault.lua is not loaded') return end
        local okV, msg = pcall(G.Vault.command, words)
        print('[GambitsRevamped] ' .. tostring(okV and msg or ('vault: ' .. tostring(msg))))
    elseif sub == 'gsq' then
        -- /gambit gsq on|off: the old Squad Rule Set editor (the same switch as Options > Enable Squad Rule Sets); off by default
        local word = string.lower(words[2] or '')
        if word == 'on' or word == 'off' then pcall(Ed.set_gsq, word == 'on') end
        print('[GambitsRevamped] Squad Gambit Lists (!gsq): ' .. (G.settings.gsq_enabled and 'ON' or 'OFF (nothing is sent to !gsq)'))
    elseif sub == 'gear' and string.lower(words[2] or '') == 'debug' then
        -- /gambit gear debug [on|off|dump]: the flicker probe of the Gear panel (the Gear tab and a mate's Gear view): every frame in which a size,
        -- a scroll position or the 'Asking the server...' state changes with no input, and every request the panel sends by itself, printed here
        -- and kept in config/addons/GambitsRevamped/gear_debug.log
        local okP, Probe = pcall(require, 'xikit.xk_gear_probe')
        if not okP then print('[GambitsRevamped] gear debug: xikit/xk_gear_probe.lua is not loaded') return end
        local probe = Probe.shared()
        local word = string.lower(words[3] or '')
        if word == 'dump' then
            local lines = probe.lines()
            for i = math.max(1, #lines - 29), #lines do print(lines[i]) end
            print('[GambitsRevamped] gear debug: ' .. #lines .. ' line(s) kept; the file is ' .. tostring((root() or '') .. 'gear_debug.log'))
            return
        end
        local on = (word == 'on') or (word == '' and not probe.on())
        if word == 'off' then on = false end
        probe.sink(function(line) print(line) end)
        probe.file(function(text)
            local dir = root()
            if not dir then return end
            local f = io.open(dir .. 'gear_debug.log', 'wb')
            if f then f:write(text) f:close() end
        end)
        probe.set(on)
        if not on then probe.flush(1e12) end
        print('[GambitsRevamped] gear debug: ' .. (on and 'ON. Use the Gear tab as you did when it flickered; lines appear here and in gear_debug.log. /gambit gear debug off to stop.' or 'OFF.'))
    elseif sub == 'gear' then
        -- /gambit gear on|off|status|template|capture|wear|lock|unlock|mode|owner|log: Gear Gambits (gr_gear.lua), DISABLED by default
        local rest = {}
        for i = 2, #words do rest[#rest + 1] = words[i] end
        if G.Gear then pcall(G.Gear.command, rest) else print('[GambitsRevamped] gear: gr_gear.lua is not loaded') end
    elseif sub == 'rulecmds' then
        -- /gambit rulecmds on|off: Apply live (the window's checkbox, default on). On: Save sends the edits as `!gown rule ...` lines
        -- (core/server/gown_rules.lua) and writes the file; off: Save writes the file only
        local word = string.lower(words[2] or '')
        if word == 'on' or word == 'off' then Ed.applyLive = word == 'on' end
        print('[GambitsRevamped] Apply live (rule commands to the engine): ' .. (Ed.applyLive and 'ON' or 'OFF (Save writes the file only)'))
    elseif sub == 'theme' then
        -- /gambit theme <name>: no word (or a word that is not a theme) says the theme in use and the choices; it never falls back to Classic
        local want = string.lower(words[2] or '')
        if not Ed.THEMES[want] and Ed.THEMES['custom_' .. want] then want = 'custom_' .. want end
        if want ~= '' and Ed.THEMES[want] then
            G.settings.theme = Ed.set_theme(want)
            save_settings()
        elseif want ~= '' then
            print('[GambitsRevamped] theme: there is no theme called ' .. tostring(words[2]) .. '. Nothing changed.')
        end
        local names = {}
        for _, k in ipairs(Ed.THEME_ORDER or {}) do names[#names + 1] = (tostring(k):gsub('^custom_', '')) end
        print('[GambitsRevamped] Theme: ' .. tostring(Ed.THEME_NAMES[Ed.themeName] or Ed.themeName) .. '  (/gambit theme ' .. table.concat(names, '|') .. ')')
    elseif sub == 'opacity' then
        local v = tonumber(words[2])
        if v then
            G.settings.opacity = math.max(40, math.min(100, math.floor(v)))
            save_settings()
        end

        print('[GambitsRevamped] Opacity ' .. tostring(G.settings.opacity) .. '  (/gambit opacity 40-100, 100 = solid)')
    elseif sub == 'font' then
        local want = string.lower(words[2] or '')
        if want == 'auto' or want == 'default' or want == 'ivalice' then
            G.settings.font = want
            save_settings()
            pcall(choose_font)
        end

        print('[GambitsRevamped] ' .. tostring(G.fontStatus) .. '  (/gambit font auto|default|ivalice)')
    elseif sub == 'interval' then
        local v = tonumber(words[2])
        if v then
            G.settings.interval = math.max(1.5, math.min(5.0, v))
            T.set_interval(G.settings.interval)
            save_settings()
        end

        print(string.format('[GambitsRevamped] Interval between chat lines: %.2f s', T.get_interval()))
    elseif sub == 'scale' then
        local v = tonumber(words[2])
        if v then
            G.settings.scale = v
            clean_settings(G.settings)
            save_settings()
        end

        print('[GambitsRevamped] Window size: ' .. G.settings.scale .. ' %')
    else
        help()
    end
end

-- ---------------------------------------------------------------- fonts
-- Three choices (/gambit font auto|default|ivalice):
--   auto     a readable font with the FFXII feel: FFXII.ttf next to this file if you put one there, else Candara, Trebuchet MS,
--            Segoe UI or Tahoma from the Windows fonts folder (the first that exists)
--   default  Ashita's normal font
--   ivalice  IvalicianGothic.ttf next to this file. That font is the in-world ALPHABET of Ivalice (every letter becomes a rune), fun for a
--            look but not readable; it is free for personal use only, so it is not shipped here: it is read from this folder, or from addons/Gambits/ if that old addon has it. It has no % sign, so "pct" is written.
-- All fonts are loaded once at start (Ashita only allows that then); the choice can change any time.
G.fontPx = Kit.Font.PX
G.fonts = {}

-- the files are looked for and loaded by the shared kit (core/shared/xikit/xk_ui_font.lua): the same fonts, in the same order, as every window of the product
local function load_fonts()
    local dir = base_path()
    local extra = { dir .. 'IvalicianGothic.ttf' }
    local okI, inst = pcall(function() return AshitaCore:GetInstallPath() end)
    if okI and type(inst) == 'string' then
        if not inst:match('[/\\]$') then inst = inst .. '/' end
        extra[#extra + 1] = inst .. 'addons/Gambits/IvalicianGothic.ttf'
    end

    local fonts = Kit.Font.load(imgui, {
        exists = function(path) return ashita and ashita.fs and ashita.fs.exists(path) end,
        dirs = { dir }, extra = extra, wanted_extra = G.settings and G.settings.font == 'ivalice',
    })
    G.fonts = { readable = fonts.readable, readableName = fonts.readableName, ivalice = fonts.extra }
end

-- picks the font for the current setting
choose_font = function()
    local mode = G.settings and G.settings.font or 'auto'
    local font, kind = Kit.Font.choose({ readable = G.fonts.readable, extra = G.fonts.ivalice }, mode == 'ivalice' and 'extra' or mode)
    G.font = font
    Ed.noPercent = (G.font ~= nil and G.font == G.fonts.ivalice)
    Ed.logoFont = nil -- (finalf.ttf is a damaged font file: loading it can break ImGui's font atlas, so it is not used)
    if kind == 'default' then
        G.fontStatus = 'Font: Ashita default'
    elseif kind == 'extra' then
        G.fontStatus = 'Font: Ivalician Gothic (runes, /gambit font auto for readable text)'
    elseif kind == 'readable' then
        G.fontStatus = 'Font: ' .. tostring(G.fonts.readableName)
    elseif kind == 'no_extra' then
        G.fontStatus = 'Font: IvalicianGothic.ttf not found (put it in this addon folder), using the default font'
    else
        G.fontStatus = 'Font: no usable font file found (put FFXII.ttf next to GambitsRevamped.lua), using the default font'
    end

    Ed.fontStatus = function() return G.fontStatus end
end

-- the Gambits vault (gr_vault.lua): the snapshot of what the addon holds, and the Accept hooks (a mate row ON/OFF through the engine queue,
-- a PC row ON/OFF through P.set_row). The sync itself sends nothing.
function G.init_vault()
    local V = G.Vault
    if not V then return end
    pcall(function()
        local Snap = load_local('gr_vault_snap')
        local okE, engineRows = pcall(load_local, 'gr_engine_rows')
        local function in_combat()
            local ok, st = pcall(function()
                local m = AshitaCore:GetMemoryManager()
                return m:GetEntity():GetStatus(m:GetParty():GetMemberTargetIndex(0))
            end)
            return ok and (st == 1 or st == 4) -- engaged (the fight is on) or in an event: the vault waits
        end
        local hooks = Snap.hooks({
            row = function(slot, id, on) return Gown.row(slot, id, on) end,
            set_row = function(id, on) if G.P then G.P.set_row(id, on) end end,
            stop = function(slot) return Gown.stop(slot) end,
            hold = function(slot) return Gown.hold(slot) end,
            player_switch = function(on) if G.P then return G.P.press_switch(on) end return false end,
            gear = G.Gear,
            -- line changes (reorder, level, wording of the closed vocabulary, add, remove): the window's own `!gown rule` lines
            live = function() return Ed.applyLive == true end,
            rule_lines = function(lines, slot, info) return Gown.rule_lines(lines, slot, info) end,
            cmd = Bridge.cmd,
            state = function(slot) return Gown.state(slot) end,
            refresh = function(slot) return Gown.refresh(slot) end,   -- the engine has not answered for her: ask for her status
            now = now,
            vocab = function(job)
                local j = okE and engineRows and engineRows.jobs and engineRows.jobs[tostring(job or ''):upper()]
                return j and j.rows or nil
            end,
            cmd_id = function(kind, args) return Ed.Rv.cmd_id(kind, args) end,
        })
        V.init({
            now = now, addon_path = base_path(),
            get = function(k) return G.settings[k] end,
            set = function(k, v) G.settings[k] = v save_settings() end,
            busy = in_combat,
            say = function(t) print('[GambitsRevamped] ' .. tostring(t)) end,
            can_apply = hooks.can_apply, apply = hooks.apply, begin_item = hooks.begin_item, end_item = hooks.end_item,
            snapshot = function()
                return Snap.build({
                    roster = function() return Ed.local_roster and Ed.local_roster() or {} end,
                    state = function(slot) return Gown.state(slot) end,
                    engine = okE and engineRows or nil,
                    player = function() return G.P and G.P.vault_snapshot and G.P.vault_snapshot() or nil end,
                    gear = function()
                        if G.Gear and G.Gear.vault_snapshot then return G.Gear.vault_snapshot() end
                        local Gs = Ed.gearsets
                        if not (Gs and Gs.read_player) then return nil end
                        local worn = Gs.read_player()
                        local items = {}
                        for _, w in ipairs(worn or {}) do
                            local info = Gs.item_info and Gs.item_info(w.id)
                            items[#items + 1] = { slot = (Gs.SLOT_NAMES or {})[w.slot + 1] or tostring(w.slot), item = (info and info.name) or ('#' .. tostring(w.id)) }
                        end
                        local p = G.P and G.P.vault_snapshot and G.P.vault_snapshot() or {}
                        return { enabled = false, char = p.char, job = p.job, worn = items }
                    end,
                })
            end,
        })
    end)
end

-- ---------------------------------------------------------------- start
function G.start()
    load_settings()
    pcall(load_fonts)
    pcall(choose_font)
    Ed.set_theme(G.settings.theme)
    if G.W then
        G.W.init({ root = root, addon = base_path, say = function(text) print('[GambitsRevamped] ' .. tostring(text)) end,
            mkdir = function(d) if ashita and ashita.fs and type(ashita.fs.create_directory) == 'function' then ashita.fs.create_directory(d) end end })
    end
    -- the !gown queue (gr_transport.lua): one command a second, own echo and machine lines hidden. It also waits for the
    -- old Rule Set transport, so the two never send chat lines in the same second.
    -- every activation / stop / load / automation / rule line the player should see: a LOCAL echo line (gr_echo.lua), never a server
    -- SystemMessage (the transport hides those and hands their words to this)
    G.echo = Echo.new({
        now = now,
        add = function(text)
            if G.Dbg then G.Dbg.log('echo', text) end
            local c = chat()
            if not c then print(text) return end
            local okA = pcall(function() c:AddChatMessage(Echo.MODE, false, text) end)
            if not okA and not pcall(function() c:AddToChat(Echo.MODE, text) end) then print(text) end
        end,
        name_of = function(slot)
            local okS, st = pcall(Bridge.state, slot)
            if okS and type(st) == 'table' and type(st.name) == 'string' and st.name ~= '' then return st.name end
            -- the status line may not carry the name yet ("Slot 2's list saved"): the window's roster knows it
            local okE, nm = pcall(function() return Ed.mate_name and Ed.mate_name(slot) end)
            return okE and nm or nil
        end,
    })
    -- the way out (xikit transport, shared with Squads): a hidden chat packet or the channel packet, never typed; the typed
    -- /say line is the last resort and only when the packet manager cannot be reached (its echo is then hidden by the queue below)
    G.xt = XTransport.new({
        add_packet = function(id, b)
            local okM, pm = pcall(function() return AshitaCore:GetPacketManager() end)
            if not okM or not pm then return false end
            local ok = pcall(pm.AddOutgoingPacket, pm, id, b)
            if not ok then
                local ok2 = pcall(pm.AddOutgoingPacket, pm, id, #b, b)
                if not ok2 then return false end
            end
            return true
        end,
        queue_command = function(text)
            local c = chat()
            if not c then return false end
            return pcall(function() c:QueueCommand(1, text) end)
        end,
    })
    G.tp = Transport.new({
        echo = G.echo,
        now = now,
        send = function(text)
            if Transport.sendable(text) then
                if G.Dbg then G.Dbg.log('sent', text) end
                local _, how = G.xt.send(text)
                return how
            end
        end,
        in_game = in_game,
        player_name = player_name,
        -- (held, why): why names the hold for the window's error line and Activate Gambits Revamped's failure
        input_open = function()
            if chat_mode_open() then return true, 'chat input open' end
            if T.quiet_for() < T.get_interval() then return true, 'chat quiet gap' end
            return false
        end,
        say = function(text) print('[GambitsRevamped] ' .. tostring(text)) end,
        hide = G.settings.hide_echo ~= false,
        quiet = G.settings.quiet ~= false,
        flow_active = function() return Ed ~= nil and Ed.flow_running ~= nil and Ed.flow_running() == true end,
        -- seconds since ANY line of this addon went out (the Rule Set lines and your character's /ma /ja lines too): the QUIET filter
        -- hides "...A command error occurred." and the >> /ma echo only within 3 s of one
        recent_send = function()
            local q = now() - (G.sent_at or -1000)
            if G.P and G.P.last_send then
                local okL, at = pcall(G.P.last_send)
                if okL and tonumber(at) then q = math.min(q, now() - at) end
            end
            return q
        end,
        debug = false, -- /gambit echo debug is for this session only, never saved
        interval = G.settings.interval,
    })
    Bridge.settings.now = now
    Gown.init({ bridge = Bridge, tp = G.tp, say = function(text) print('[GambitsRevamped] ' .. tostring(text)) end })
    G.booted_for = nil
    Ed.init({
        gown = Gown,
        -- the Ask button in the window header: the same shared Ask window as /gambit ask (G.Ask is made further down, so these look it up when pressed)
        ask_toggle = function() return G.ask_toggle() end,
        ask_is_open = function() return G.Ask ~= nil and G.Ask.is_open() == true end,
        transport = T,
        transport_config = { interval = G.settings.interval, hideEcho = G.settings.hide_echo ~= false },
        now = now, imgui = imgui, log = log, s = s, root = root, writefile = writefile,
        available = function()
            if imgui and imgui.GetContentRegionAvail then
                local a = imgui.GetContentRegionAvail()
                if type(a) == 'table' then
                    return tonumber(a[1] or a.x)
                end

                return tonumber(a)
            end
        end,
        input_open = function()
            local c = chat()
            if not c then
                return false
            end

            local ok, open = pcall(function() return c:IsInputOpen() end)
            return ok and (open == true or (type(open) == 'number' and open ~= 0))
        end,
        queue_command = function(line)
            -- a command with a bang (!idle on / off from the XI Forever Gambits button) comes back as a say line: let the quiet filter hide that echo
            if type(line) == 'string' and line:sub(1, 1) == '!' and G.tp and G.tp.echoes and G.tp.now then
                G.tp.echoes[#G.tp.echoes + 1] = { text = line, at = G.tp.now() }
            end
            local c = chat()
            if c then
                G.sent_at = now()
                pcall(function() c:QueueCommand(1, line) end)
            end
        end,
        on_theme = function(name)
            G.settings.theme = name
            save_settings()
        end,
        -- the old Squad Rule Set editor (!gsq): off unless the player turned it on (Options > Enable Squad Rule Sets)
        gsq_enabled = function() return G.settings.gsq_enabled == true end,
        -- the small Gambits button (gr_button.lua): on / off and "keep it while the window is open"
        button_on = function() return G.settings.button ~= false end,
        button_stays = function() return G.settings.button_stay == true end,
        set_button = function(on, stays)
            G.settings.button, G.settings.button_stay = on == true, stays == true
            save_settings()
        end,
        set_gsq_enabled = function(on)
            G.settings.gsq_enabled = on == true
            save_settings()
        end,
        -- Options > Experimental > Gear Gambits (gr_gear.lua): DISABLED by default
        gear_enabled = function() return G.settings.gear_gambits == true end,
        first_run_answer = function() return G.settings.first_run or '' end,
        set_first_run_answer = function(v)
            G.settings.first_run = (v == 'yes' or v == 'no') and v or ''
            save_settings()
        end,
        set_gear_enabled = function(on)
            if G.Gear then G.Gear.set_enabled(on == true) else G.settings.gear_gambits = false end
        end,
        trust_spells = G.trusts,
        get_scale = function()
            return G.settings.scale
        end,
        get_density = function()
            return G.settings.density
        end,
        set_density = function(d)
            G.settings.density = d
            clean_settings(G.settings)
            save_settings()
        end,
        set_scale = function(percent)
            G.settings.scale = percent
            clean_settings(G.settings)
            save_settings()
        end,
        -- Reduce motion: ONE saved setting (Options > Look and the gear view's switch write it; every animation reads Ed.reduceMotion, its mirror)
        theirs_paused = function()
            local tp = saved_switches()
            if tp == nil then return G.settings.theirs_paused == true end
            return tp
        end,
        profile_ready = profile_ready,   -- false while the settings are still the nobody's table: the buttons do not cache what they read
        theirs_ack = function() return G.settings.theirs_ack == true end,
        sqa_ack = function() return G.settings.sqa_ack == true end,   -- the player pressed Squad actions once: it stops pulsing
        set_sqa_ack = function() G.settings.sqa_ack = true save_settings() end,
        sqa_off = function()
            local _, sq = saved_switches()
            if sq == nil then return G.settings.sqa_off == true end
            return sq
        end,   -- the player turned Squad actions off: kept across restarts
        set_sqa_off = function(on) if G.saved_fallback then G.saved_fallback.sqa_off = on == true end G.settings.sqa_off = on == true G.settings.sqa_ack = true save_settings() end,
        set_theirs_paused = function(on)
            if G.saved_fallback then G.saved_fallback.theirs_paused = on == true end
            G.settings.theirs_paused = on == true
            G.settings.theirs_ack = true
            save_settings()
        end,
        at_chat = function() return G.settings.at_chat ~= false end,
        set_at_chat = function(on)
            G.settings.at_chat = on == true
            save_settings()
        end,
        set_reduce_motion = function(on)
            G.settings.reduce_motion = on == true
            Ed.reduceMotion = on == true
            save_settings()
        end,
    })
    Ed.reduceMotion = G.settings.reduce_motion == true
    if G.P then
        G.P.init({
            now = now, root = root, writefile = writefile, addon_path = base_path(), gown = Gown, bridge = Bridge,
            -- Gear Gambits owner switch: true only when the flag is ON and a full-Lua GearSwap owns this character's actions
            gear_blocks = function() return G.Gear ~= nil and G.Gear.blocks_gambits() == true end,
            -- Gear Gambits is NOT linked to this list: gear follows the action by set name (gr_gear_lists.lua L.auto), so no Wear
            -- action, no Wear rows here
            say = function(text) print('[GambitsRevamped] ' .. tostring(text)) end,
            -- seconds since this addon last put a chat line out (!gsq or !gown): the player path never sends in the same moment
            quiet_for = function()
                local q = T.quiet_for and T.quiet_for() or 99
                if G.tp and G.tp.last_send then q = math.min(q, now() - G.tp.last_send) end
                return q
            end,
        })
        Ed.player = G.P
        G.P.attach(Ed, Ed._S, Ed.ui)
    end
    do
        -- the Gear Sets tab (gr_gearsets.lua): mate gear status (ON), gear sets OFF by default, player validate only; never equips
        local okGs, Gs = pcall(load_local, 'gr_gearsets')
        if okGs then
            Gs.init({
                now = now, root = root, addon_path = base_path(),
                gear = function() return G.Gear end,   -- Gear Gambits (gr_gear.lua): loaded after this block, read at draw time
                get_enabled = function() return G.settings.gearswap == true end,
                set_enabled = function(on)
                    G.settings.gearswap = on == true
                    save_settings()
                end,
            })
            Gs.attach(Ed)
            Ed.gearsets = Gs
        else
            print('[GambitsRevamped] gr_gearsets.lua could not be loaded: ' .. tostring(Gs))
        end
    end
    do
        -- the Gear tab of a Squads mate (gr_mategear.lua): the shared xikit gear view over the xikit transport; the numbers are the Squads server's
        local okMg, Mg = pcall(load_local, 'gr_mategear')
        if okMg then
            Mg.init({
                editor = Ed, now = now, root = root, addon_path = base_path(),
                settings = function() return G.settings end,
                gear_send = function(target) return Gown.gear(target) end,      -- the Clear of the Orders strip: the engine reads the file again
                set_reduce = function(on) G.settings.reduce_motion = on == true Ed.reduceMotion = on == true save_settings() end,
                can_send = function() return (now() - (G.sent_at or -1000)) >= Mg.GAP end,
                send_raw = function(text)
                    if not G.xt then return false end
                    G.sent_at = now()
                    local ok = G.xt.send(text)
                    return ok == true
                end,
            })
            G.mategear = Mg
            if Ed.gearsets then Ed.gearsets.mategear = Mg end
        else
            print('[GambitsRevamped] gr_mategear.lua could not be loaded: ' .. tostring(Mg))
        end
    end
    do
        -- Gear Gambits (gr_gear.lua): DISABLED by default (Options > Experimental). Flag off: no hook of it does anything.
        local okG, Gear = pcall(load_local, 'gr_gear')
        if okG then
            Gear.init({
                now = now, root = root, addon_path = base_path(),
                load = load_local,
                say = function(text) print('[GambitsRevamped] ' .. tostring(text)) end,
                -- the gear code's running commentary (held, released, dressed) stays out of chat: only problems print
                log = function(text)
                    local t = tostring(text)
                    local low = t:lower()
                    for _, w in ipairs({ 'error', 'could not', 'did not', 'failed', 'not loaded', 'cannot' }) do
                        if low:find(w, 1, true) then print('[GambitsRevamped] gear: ' .. t) return end
                    end
                    if G.tp ~= nil and G.tp.debug == true then print('[GambitsRevamped] gear: ' .. t) end
                end,
                get_enabled = function() return G.settings.gear_gambits == true end,
                -- /gambit gear sets: the window opens on your own Player view, Gear tab
                open_gear_tab = function() G.open[1] = true if G.P and G.P.show_gear then G.P.show_gear() end end,
                set_enabled = function(on)
                    G.settings.gear_gambits = on == true
                    save_settings()
                end,
                get_tp_guard = function() return G.settings.gear_tp_guard ~= false end,
                on_equip_send = function() if G.NB then G.NB.note_send() end end, -- No blink: a Gear Gambits swap is in flight
                ask_stats = function()
                    if not G.xt or (now() - (G.sent_at or -1000)) < 1 then return false end
                    G.sent_at = now()
                    return G.xt.send('!squad profile me gv') == true
                end,
                get_mini = function() return G.settings.gear_mini == true end,
                set_mini = function(on)
                    G.settings.gear_mini = on == true
                    save_settings()
                end,
                set_tp_guard = function(on)
                    G.settings.gear_tp_guard = on ~= false
                    save_settings()
                end,
                get_owners = function() return G.settings.gear_owner end,
                get_ui = function() return G.settings.gear_ui end,
                save = save_settings,
                -- file access for the gear modules (sets, import, export, the GearSwap Lua): read whole, write whole (parent folders made, tmp + rename)
                read = function(path)
                    local f = io.open(path, 'rb')
                    if not f then return nil end
                    local text = f:read('*a')
                    f:close()
                    return text
                end,
                write = function(path, text)
                    local dir = tostring(path):match('^(.*)[/\\][^/\\]+$')
                    if dir and ashita and ashita.fs and ashita.fs.create_directory then
                        local acc = ''
                        for part in (dir .. '/'):gmatch('([^/\\]*)[/\\]') do
                            acc = acc .. part .. '/'
                            if part ~= '' and not part:find(':$') then pcall(ashita.fs.create_directory, acc) end
                        end
                    end
                    local tmp = tostring(path) .. '.tmp'
                    local f, err = io.open(tmp, 'wb')
                    if not f then return false, err end
                    f:write(text)
                    f:close()
                    os.remove(path)
                    local ok, why = os.rename(tmp, path)
                    if not ok then return false, why end
                    return true
                end,
                list_files = function(dir)
                    local out = {}
                    if ashita and ashita.fs and ashita.fs.get_dir then
                        local ok, list = pcall(ashita.fs.get_dir, dir, '.*', true)
                        if ok and type(list) == 'table' then out = list end
                    end
                    return out
                end,
                queue_command = function(text) AshitaCore:GetChatManager():QueueCommand(1, text) end,
                add_chat = function(_, text) print('[GearSwap] ' .. tostring(text)) end,
                cond_lib = function() return G.P and G.P.COND or nil end,
                -- My rules of the Live view: the Gambit list's condition lines and its evaluator, per condition with its target
                rule_lines = function() return G.P and G.P.rule_cond_lines and G.P.rule_cond_lines() or {} end,
                rule_cond = function(rule, c) if G.P and G.P.rule_true then return G.P.rule_true(rule, c) end return nil, 'unknown' end,
                auto_gear = true,   -- gear follows the action, by the names of your sets
                mkdir = function(dir) if ashita and ashita.fs and ashita.fs.create_directory then pcall(ashita.fs.create_directory, dir) end end,
                list_dir = function(dir)
                    local out = {}
                    if ashita and ashita.fs and ashita.fs.get_dir then
                        local ok, list = pcall(ashita.fs.get_dir, dir, '.*json', true)
                        if ok and type(list) == 'table' then out = list end
                    end
                    return out
                end,
            })
            G.Gear = Gear
            Ed.gear = Gear
            Gear.noblink = function() return G.NB end
        else
            print('[GambitsRevamped] gr_gear.lua could not be loaded: ' .. tostring(Gear))
        end
    end
    do
        -- No blink (gr_noblink.lua): OFF by default; while engaged or right after a Gear Gambits swap your own look update is held unless
        -- the weapons change, and shown once after the fight (or on Update look)
        local okN, NB = pcall(load_local, 'gr_noblink')
        if okN and type(NB) == 'table' then
            NB.init({
                enabled = function() return G.settings.gear_noblink == true end,
                set_enabled = function(on)
                    G.settings.gear_noblink = on == true
                    save_settings()
                end,
                my_id = function()
                    local m = AshitaCore:GetMemoryManager()
                    return m:GetParty():GetMemberServerId(0)
                end,
                status = function()
                    local m = AshitaCore:GetMemoryManager()
                    return m:GetEntity():GetStatus(m:GetParty():GetMemberTargetIndex(0))
                end,
                inject = function(id, b)
                    local pm = AshitaCore:GetPacketManager()
                    if pcall(pm.AddIncomingPacket, pm, id, b) then return true end
                    return (pcall(pm.AddIncomingPacket, pm, id, #b, b))
                end,
                now = now,
                log = function(text) print('[GambitsRevamped] ' .. tostring(text)) end,
                -- (12-12) the diagnostic lines go to the swap trace (gear/trace.log), written only while Gear Gambits is ON
                trace = function(text)
                    local m = G.Gear and G.Gear.modules and G.Gear.modules()
                    if m and m.trace and m.trace.line then m.trace.line(text) end
                end,
            })
            G.NB = NB
        else
            print('[GambitsRevamped] gr_noblink.lua could not be loaded: ' .. tostring(NB))
        end
    end
    -- no Speech tab: mates talking is Squads' chat, not a Gambits feature (gr_speech.lua is not loaded)
    do
        -- the weapon skill pick list (gr_wspick.lua): Auto or one of the weapon skills she can use now; only sends '!gown ws ...' through the quiet queue
        local okWs, Wsp = pcall(load_local, 'gr_wspick')
        if okWs then
            Wsp.init({ clock = os.clock, tag_first = Gown.tag_first, player_chat = function(m) return Transport.PLAYER_CHAT[(tonumber(m) or 0) % 256] == true end, send = function(text) return Gown.send(text) end })
            Wsp.attach(Ed)
            Ed.wspick = Wsp
            G.wspick = Wsp
        else
            print('[GambitsRevamped] gr_wspick.lua could not be loaded: ' .. tostring(Wsp))
        end
    end
    G.init_vault()
end

-- the engine rows view (gr_rowsview.lua): the engine's job rows (gr_engine_rows.lua, generated from core/server/gown_jobs/*_rows.lua)
-- are the only row source; a job without rows shows "no gambits yet".
function G.init_rowsview()
    pcall(function()
        local Rv = load_local('gr_rowsview')
        if not Rv then return end
        local okL, levels = pcall(load_local, 'gr_levels_data')
        local okE, engineRows = pcall(load_local, 'gr_engine_rows')
        local okR, ready = pcall(load_local, 'gr_ready')      -- the ready flags: a copy of the server's table, so the window greys what the server holds back
        Rv.init({ engine = okE and engineRows or nil, levels = okL and levels or nil, trusts = G.trusts, ready = okR and ready or nil })
        Ed.Rv = Rv
    end)
end

-- ---------------------------------------------------------------- the Debug report (gr_debug_report.lua)
-- Options > Debug report and /gambit debug: ONE text file, config/addons/GambitsRevamped/debug_report_<date>-<time>.txt, read only, nothing sent but the
-- one `!gown debug report` line that asks the engine for its own view (only on the press). The file passes the redaction in gr_debug_report.lua.
function G.debug_env()
    local okR, rows = pcall(load_local, 'gr_engine_rows')
    return {
        version = addon.version, build = (G.build_id():gsub(' v[^ ]*$', '')), now = now, root = root, addon_path = base_path(),
        bridge = Bridge, gown = Gown, ed = Ed, tp = G.tp, settings = G.settings, errors = G.errlog.list, engine_rows = okR and rows or nil,
        usernames = { os.getenv('USERNAME'), os.getenv('USER'), os.getenv('LOGNAME') },
        party = function()
            local names = {}
            local party = AshitaCore:GetMemoryManager():GetParty()
            for i = 0, 17 do
                if party:GetMemberIsActive(i) == 1 then
                    local name = party:GetMemberName(i)
                    if type(name) == 'string' and name ~= '' then names[#names + 1] = name end
                end
            end
            return names
        end,
        zone = function()
            local info = G.Tk and G.Tk.gather and G.Tk.gather({}) or {}
            if info.zone then return info.zone .. (info.zone_id and (' (' .. info.zone_id .. ')') or '') end
            return info.zone_id and tostring(info.zone_id) or nil
        end,
        player = function()
            local info = G.Tk and G.Tk.gather and G.Tk.gather({}) or {}
            return (player_name() or '?') .. ' ' .. tostring(info.job or '?') .. ' ' .. tostring(info.level or '?')
        end,
        send_snap = function() return G.tp ~= nil and Gown.send(Bridge.cmd.why_snap()) end,
        send_engine = function() return G.tp ~= nil and Gown.send(Bridge.cmd.debug_report()) end,
        say = function(text) print('[GambitsRevamped] ' .. tostring(text)) end,
        write = function(path, text)
            local f, err = io.open(path, 'wb')
            if not f then return false, err end
            f:write(text)
            f:close()
            return true
        end,
    }
end

function G.debug_report(local_only)
    if not G.Dbg then print('[GambitsRevamped] debug report: gr_debug_report.lua is not loaded') return false end
    local ok, why = G.Dbg.begin(G.debug_env(), { local_only = local_only == true })
    if not ok then print('[GambitsRevamped] debug report: ' .. tostring(why)) return false end
    print('[GambitsRevamped] debug report: working' .. (local_only and ' (this PC only)' or ' (asking the engine once)') .. '; the file path is printed here when it is written.')
    return true
end

-- the line under the Options button: the last result, or that one is being made
function G.debug_report_state()
    if not G.Dbg then return nil end
    if G.Dbg.status() == 'working' then return 'Working: reading files and waiting for the engine (up to 10 s).' end
    local r = G.Dbg.last()
    if not r then return nil end
    if r.ok then return string.format('Saved: debug_report_%s.txt (%d KB) in config/addons/GambitsRevamped/', r.stamp, math.max(1, math.floor(r.bytes / 1024 + 0.5))) end
    return 'Not saved: ' .. tostring(r.why)
end
Ed.debug_report = function() G.debug_report(false) end
Ed.debug_report_state = G.debug_report_state

ashita.events.register('load', 'gr_load', guarded('load', function()
    G.start()
    G.init_rowsview()
end))

ashita.events.register('unload', 'gr_unload', guarded('unload', function()
    G.at_chat_unloaded = true -- gr_at_chat.lua: no line is changed once the add-on is going away
    if G.tp ~= nil and G.booted_for ~= nil then
        -- always (once the character is in game), at once, through the raw sender (not the paced queue), whether or not this session ever sent push on: the engine keeps the
        -- push only as a 60 s lease, this just ends it now
        pcall(function() G.tp:send_now(Bridge.cmd.push(false)) end)
    end
    if G.Gear then pcall(G.Gear.unload) end
    if G.NB then pcall(G.NB.unload) end -- a look held during a fight is shown before the hook goes away
    if G.Ask then pcall(G.Ask.release) end -- the other addon takes the Ask window over
    Ed.on_unload()
    save_settings()
    G.tp = nil -- nothing more is sent after the push-off line
end))

-- /gambit order <mate> ...: the mate by her name (any start of it) or her slot 1..8, from the engine's own status lines
function G.order_slot(who)
    local n = tonumber(who)
    if n and n >= 1 and n <= 8 then return n end
    local want = tostring(who or ''):lower()
    if want == '' or not Bridge or not Bridge.state then return nil end
    for slot = 1, 8 do
        local st = Bridge.state(slot)
        local name = st and st.name and tostring(st.name):lower()
        if name and (name == want or name:sub(1, #want) == want) then return slot, st end
    end
    return nil
end

G.ORDER_USE = '[GambitsRevamped] use: /gambit order <mate|slot> pause | resume | songs <song ...> [on <member>] [once] | songs off'
    .. ' | gear [<moment|mode> <set|value|off>] | gear off;  /gambit order party gear ...'

-- /gambit order <mate|party> gear ...: mate gear orders (docs/design/mate-gear-scopes.md). Written as `ord|` lines of the mates'
-- set file (gr_mateorders.lua), then `!gown gear <slot|party>` makes the engine read them again, put on what changes and say what is in force.
--   gear                          what is in force and where it comes from
--   gear off                      clears that scope's orders
--   gear <moment> <set>           e.g. engaged Engaged.PDT: that set in place of her Engaged set
--   gear <mode> <value>           e.g. defense PDT: her "<moment>.PDT" sets on top
--   gear <key> off                clears one order
-- Her own order wins over the party's. Your own Gear Gambits are not touched. Alliance: not built yet.
function G.gear_order(scope, slot, name, words)
    if scope == 'alliance' then
        print('[GambitsRevamped] alliance gear orders come with alliances (not built yet); nothing was saved.')
        return false
    end
    local Mg = G.mategear
    local Mo = Mg and Mg.orders_mod and Mg.orders_mod()
    if not Mo then print('[GambitsRevamped] gear order: gr_mateorders.lua is not loaded.') return false end
    local who = scope == 'party' and '*' or name
    local target = scope == 'party' and 'party' or slot
    local label = scope == 'party' and 'the party' or name
    local key, value = words[4], words[5]
    if key ~= nil then
        local clear_all = key:lower() == 'off' and value == nil
        if not clear_all and (value == nil or not Mo.valid(key) or not Mo.valid(value)) then
            print('[GambitsRevamped] use: /gambit order <mate|party> gear <moment|mode> <set|value|off> (letters, digits and dots), gear off, or gear')
            return false
        end
        local wrote = Mg.orders_edit(function(text)
            if clear_all then return (Mo.clear(text, scope, who)) end
            return Mo.put(text, scope, who, key, value:lower() ~= 'off' and value or nil)
        end)
        if not wrote then print('[GambitsRevamped] gear order: the mates\' set file could not be written; nothing changed.') return false end
        if clear_all then print('[GambitsRevamped] gear orders of ' .. label .. ': cleared.')
        elseif value:lower() == 'off' then print('[GambitsRevamped] gear order of ' .. label .. ': ' .. key .. ' cleared.')
        else print('[GambitsRevamped] gear order of ' .. label .. ': ' .. key .. ' ' .. value .. '.') end
    end
    if Gown.gear(target) then return true end
    print('[GambitsRevamped] gear order: kept in the file; the engine was not told (the window has not reached the server yet). It is used at her next action.')
    return key ~= nil
end

function G.order(words)
    local who = string.lower(words[2] or '')
    local verb = string.lower(words[3] or '')
    if verb == 'gear' and (who == 'party' or who == 'alliance') then return G.gear_order(who, nil, nil, words) end
    local slot, st = G.order_slot(words[2])
    if not slot then
        print(words[2] and ('[GambitsRevamped] order: no squad mate called ' .. tostring(words[2]) .. ' (open the window once so it reads the squad).') or G.ORDER_USE)
        return false
    end
    st = st or (Bridge and Bridge.state and Bridge.state(slot))
    local name = (st and st.name) or ('slot ' .. slot)
    if verb == 'pause' or verb == 'stop' then
        -- she stays Gambits' and idle (her rows off) until resume; nothing of Squads changes
        if Gown.stop(slot) then print('[GambitsRevamped] ' .. name .. ': paused. /gambit order ' .. name .. ' resume runs her Gambits again.') return true end
    elseif verb == 'resume' or verb == 'go' then
        if Gown.resume(slot) then print('[GambitsRevamped] ' .. name .. ': Gambits run her again.') return true end
    elseif verb == 'songs' or verb == 'sing' then
        local list = {}
        for i = 4, #words do list[#list + 1] = string.lower(words[i]) end
        if #list == 0 then list = { 'off' } end
        if Gown.songs(slot, list) then return true end
    elseif verb == 'gear' then
        if not (st and st.name) then
            print('[GambitsRevamped] gear order: her name is not known yet (open the window once so it reads the squad); nothing was saved.')
            return false
        end
        return G.gear_order('mate', slot, name, words)
    else
        print(G.ORDER_USE)
        return false
    end
    print('[GambitsRevamped] order: not sent (the window has not reached the server yet, or a word has signs in it).')
    return false
end

-- the words of a multibox Bard / Geomancer GearSwap file, typed as `//gs c ...` in old macros, go to the squad mate of that job:
--   keep singing <song ...> [<Member>|self]  -> /gambit order <bard> songs <song ...> [on <Member>]
--   ping start | ping stop                   -> /gambit order <bard> resume | pause (the old files sang and bubbled on a ping loop)
--   indispell / geospell / entrust ...       -> said plainly: her bubbles are her rows (Indi- and Geo- per row); nothing is sent
-- Only when such a mate is in the squad; otherwise the line goes on to your own GearSwap file as before.
function G.mate_of_job(job)
    if not Bridge or not Bridge.state then return nil end
    for slot = 1, 8 do
        local st = Bridge.state(slot)
        if st and st.out ~= false and tostring(st.job or ''):upper() == job then return slot, st end
    end
    return nil
end
function G.gs_words(rest)
    if string.lower(rest[1] or '') ~= 'c' and string.lower(rest[1] or '') ~= 'cmd' then return false end
    local w2, w3 = string.lower(rest[2] or ''), string.lower(rest[3] or '')
    if w2 == 'keep' and w3 == 'singing' or w2 == 'ping' then
        local slot, st = G.mate_of_job('BRD')
        if not slot then return false end
        local who = tostring((st and st.name) or slot)
        if w2 == 'ping' then
            G.order({ 'order', tostring(slot), (w3 == 'stop' or w3 == 'off') and 'pause' or 'resume' })
            return true
        end
        local order = { 'order', tostring(slot), 'songs' }
        local last = #rest
        local target = rest[last]
        if last > 4 and target and (target:lower() == 'self' or target:sub(1, 1):match('%u')) then
            last = last - 1
        else
            target = nil
        end
        for i = 4, last do order[#order + 1] = rest[i] end
        if #order == 3 then order[4] = 'off' end
        if target and target:lower() ~= 'self' then order[#order + 1] = 'on' order[#order + 1] = target end
        print('[GambitsRevamped] keep singing -> ' .. who .. ' (/gambit order ' .. who .. ' songs ...)')
        G.order(order)
        return true
    end
    if w2 == 'indispell' or w2 == 'geospell' or w2 == 'entrust' or w2 == 'entruston' or w2 == 'indi' or w2 == 'geo' then
        local slot, st = G.mate_of_job('GEO')
        if not slot then return false end
        print('[GambitsRevamped] ' .. tostring((st and st.name) or ('slot ' .. slot)) .. ': her Indi- and Geo- bubbles are her Gambit rows (switch them in the window);'
            .. ' "' .. w2 .. '" is not an order yet, nothing was sent.')
        return true
    end
    return false
end

-- an order said or told to a mate: the server hands mates party chat only, so the add-on passes these on as !ask. `mates` = the names of the
-- party members that are not players. Returns the command to send and whether the typed line is dropped (a tell to a mate cannot arrive)
function G.mate_order(line, mates)
    local verb, rest = line:match('^/(%a+)%s+(.+)$')
    verb = verb and verb:lower()
    if verb == 's' or verb == 'say' then
        local who = rest:match('^(%a+)')
        if who and mates[who:lower()] then return '/say !ask chat ' .. rest, false end
    elseif verb == 't' or verb == 'tell' then
        local who, text = rest:match('^(%a+)%s+(.+)$')
        if who and mates[who:lower()] then return '/say !ask chat ' .. who .. ' ' .. text, true end
    end
end
function G.party_mates()
    local names = {}
    pcall(function()
        local party = AshitaCore:GetMemoryManager():GetParty()
        for i = 1, 5 do
            if party:GetMemberIsActive(i) == 1 and party:GetMemberServerId(i) >= 0x1000000 then names[party:GetMemberName(i):lower()] = true end
        end
    end)
    return names
end

ashita.events.register('command', 'gr_command', guarded('command', function(e)
    if G.Tk and G.Tk.pump then pcall(G.Tk.pump) end
    if G.W and G.W.pump then pcall(G.W.pump) end
    if e.blocked or type(e.command) ~= 'string' then
        return
    end

    local words = {}
    for word in e.command:gmatch('%S+') do
        words[#words + 1] = word
    end

    local first = string.lower(words[1] or '')
    if first == '/gambit' then
        e.blocked = true
        table.remove(words, 1)
        G.command(words)
        return
    end
    if first == '/gg' and G.Gear then
        e.blocked = true
        table.remove(words, 1)
        local okQ, errQ = pcall(G.Gear.quick, words)
        if not okQ then report('gear', errQ) end
        return
    end
    if first == '/gs' or first == '//gs' or first == '/gearswap' or first == '//gearswap' then
        -- the old GearSwap macro words for a Bard or Geomancer squad mate become Gambits orders (G.gs_words)
        local rest = {}
        for i = 2, #words do rest[#rest + 1] = words[i] end
        local okW, took = pcall(G.gs_words, rest)
        if okW and took then
            e.blocked = true
            return
        end
    end
    if (first == '/gs' or first == '/gearswap') and G.Gear then
        -- the full-Lua GearSwap emulation (Gear Gambits flag ON only): with the flag OFF this returns false and the line goes on as before
        local rest = {}
        for i = 2, #words do rest[#rest + 1] = words[i] end
        local okGs, handled = pcall(G.Gear.gs_command, rest)
        if okGs and handled then
            e.blocked = true
            return
        end
    end

    -- switch: settings.mate_orders (default OFF; true in the add-on's settings file AND a server with the party request router = a /say or /tell to a mate is passed on)
    local pass, drop = nil, nil
    if G.settings ~= nil and G.settings.mate_orders == true and Bridge.requests == true then pass, drop = G.mate_order(e.command, G.party_mates()) end
    if pass then
        if drop then e.blocked = true end
        AshitaCore:GetChatManager():QueueCommand(1, pass)
    end

    T.command_seen(e.command) -- any chat line counts for the interval between lines
    if G.P then pcall(G.P.command_seen, e.command) end -- an action / target / movement command you typed pauses your automation
end))

ashita.events.register('text_in', 'gr_text_in', guarded('text_in', function(e)
    -- classified even when another addon already hid the line (it stays hidden; this never un-hides)
    if Ed.text_in(e.message_modified, e.message) then
        e.blocked = true
    end
    -- your character's automation acts silently: the echo of its own /ma /ja /ws line and the game's refusal of it are hidden
    if G.P and G.P.text_in then
        local okH, hide = pcall(G.P.text_in, type(e.message) == 'string' and e.message ~= '' and e.message or e.message_modified, e.mode)
        if okH and hide then e.blocked = true end
    end

    local mode = tonumber(e.mode)
    local line = e.message_modified
    if type(line) ~= 'string' or line == '' then line = e.message end
    local shown_rest = nil
    if G.tp ~= nil then
        -- classified on the ORIGINAL text (other addons change message_modified). Only lines this addon can attribute to itself
        -- come back true: the echo of a command it sent, [gown-*] machine lines, [gown] / SystemMessage lines in its reply window.
        local original = type(e.message) == 'string' and e.message ~= '' and e.message or line
        local hide, rest = G.tp:on_text(original, mode, line)
        if hide then
            e.blocked = true
        elseif type(rest) == 'string' and rest ~= '' then
            -- one message that held several lines: the header / machine lines are cut, the line it did not recognise stays
            shown_rest = rest
        end
    elseif Transport.always_hidden(e.message, e.message_modified) then
        e.blocked = true -- before the transport exists (login): machine lines and SystemMessage headers are never shown
    end
    -- belt and braces: whatever happened above, a machine line / header is blocked
    if not e.blocked and Transport.always_hidden(e.message, e.message_modified) then
        e.blocked = true
    end

    -- the Squads server module says whether it handles the channel packet (`squadpanel:chan|1`, hidden by the QUIET list): the way out
    -- then uses it (xikit transport, order: channel, hidden chat packet, typed line). Player chat modes are never read.
    if G.xt and mode ~= nil and not Transport.PLAYER_CHAT[mode % 256] then
        local chan = Transport.plain(line):match('^squadpanel:chan|(%d+)')
        if chan then pcall(G.xt.set_channel, (tonumber(chan) or 0) >= 1) end
    end
    if G.mategear and mode ~= nil and not Transport.PLAYER_CHAT[mode % 256] then pcall(G.mategear.feed, Transport.plain(line)) end -- the gear view of a mate (`squadpanel:gv|`)
    if G.Gear and G.Gear.feed_stats and mode ~= nil and not Transport.PLAYER_CHAT[mode % 256] then pcall(G.Gear.feed_stats, Transport.plain(line)) end
    -- auto-translate in bot chat (gr_at_chat.lua): after everything above has read the line, a line of somebody's typing may show its names as phrases
    if G.atchat and not e.blocked and not G.at_chat_unloaded then
        local okA, shown = pcall(G.atchat.convert, shown_rest or line, mode)
        if okA and type(shown) == 'string' then e.message_modified = shown shown_rest = nil end
    end
    if shown_rest and not e.blocked then e.message_modified = shown_rest end
    Gown.feed(line, mode) -- the bridge reads the line before anything hides it; player chat modes are never read
    if G.Dbg and line:find('[gown', 1, true) and (mode == nil or not Transport.PLAYER_CHAT[mode % 256] or Gown.tag_first(line)) then
        G.Dbg.feed(line, now()) -- the Debug report keeps the last 20 [gown-*] lines and the engine's [gown-debug] answer (same rule as Gown.feed: never somebody's typing)
    end
    if G.speech then pcall(G.speech.feed, line, mode) end -- the Squad Speaker's [gown-speak] line (Speech tab)
    if G.wspick then pcall(G.wspick.feed, line, mode) end -- the weapon skill pick list's [gown-ws] line
end))

ashita.events.register('packet_in', 'gr_packet_in', guarded('packet_in', function(e)
    if e.id == 0x00B then
        T.zone(true)
    elseif e.id == 0x00A then
        T.zone(false)
    end
    if G.NB and (e.id == 0x00B or e.id == 0x00A) then pcall(G.NB.zone) end
    if G.P then G.P.packet_in(e) end
    if G.Gear then G.Gear.packet_in(e) end -- Gear Gambits: returns at once unless the flag is ON
    if G.NB then -- No blink in combat (OFF by default): only your own look update while engaged; any error lets the packet through
        local okN, errN = pcall(G.NB.packet_in, e)
        if not okN then report('no blink', errN) end
    end
    if G.Tk and G.Tk.pump then pcall(G.Tk.pump) end -- Report a problem: opens the queued browser page here, outside the render frame
    if G.W and G.W.pump then pcall(G.W.pump) end -- BG Wiki: starts a queued helper process here, outside the render frame
end))

-- your own actions (outgoing 0x01A) and movement keys: manual input pauses your character's automation (gr_player.lua)
pcall(ashita.events.register, 'packet_out', 'gr_packet_out', guarded('packet_out', function(e)
    -- Gear Gambits (flag ON only): the action is held, dressed and released. A packet it released itself is not "manual input" again.
    if G.Gear then
        local _, why = G.Gear.packet_out(e)
        if why == 'released' then return end
    end
    if G.P then G.P.packet_out(e) end
end))

pcall(ashita.events.register, 'key', 'gr_key', guarded('key', function(e)
    -- Up / Down move the row cursor while the window has the focus (blocked from the game then); otherwise a movement key
    if G.open[1] and Ed.on_key and Ed.on_key(e) then return end
    if G.P then G.P.key(e) end
end))

-- tells the Squads menu (servermenu) that this window is open, so it stops polling `!squad panel` while you work here
-- (two addons sending chat commands at the same moment makes the client answer "A command error occurred")
local openFlag = { at = 0, last = nil }
local function mark_open()
    local on = G.open[1] == true
    local t = os.time()
    if not on and openFlag.last == 0 then return end
    if on and openFlag.last == 1 and t - openFlag.at < 2 then return end
    local dir = root()
    if not dir then return end
    local f = io.open(dir .. 'open.txt', 'w')
    if f then
        f:write(on and tostring(t) or '0')
        f:close()
    end

    openFlag.at, openFlag.last = t, on and 1 or 0
end

-- the "Ask the squad" mini window: ONE window shared with Squads (core/shared/xikit/xk_ask.lua). Whichever addon draws first owns it, the
-- other draws nothing (the claim is a small file both read). It carries this window's look: the same theme push (colours, spacing, font).
do
    local okAsk, Ask = pcall(function()
        local ok, mod = pcall(require, 'xikit.xk_ask')
        if ok and type(mod) == 'table' then return mod end
        return dofile(base_path() .. 'xikit/xk_ask.lua')
    end)
    local dir
    local okI, base = pcall(function() return AshitaCore:GetInstallPath() end)
    if okI and type(base) == 'string' and base ~= '' then
        dir = (base:gsub('\\', '/'))
        if not dir:match('/$') then dir = dir .. '/' end
        dir = dir .. 'config/addons/xikit/'
        for _, fn in ipairs({ 'create_directory', 'create_dir' }) do
            if ashita and ashita.fs and type(ashita.fs[fn]) == 'function' then pcall(ashita.fs[fn], dir) break end
        end
    end
    local function read_file(path)
        local f = io.open(path, 'rb')
        if not f then return nil end
        local text = f:read('*a')
        f:close()
        return text
    end
    local function write_file(path, text)
        local f = io.open(path, 'wb')
        if not f then return false end
        f:write(text)
        f:close()
        return true
    end
    -- where the windows of both add-ons are (xikit xk_layout.lua): the Ask window and the small Gambits button snap to them, and to the small Squads button
    local okLay, Lay = pcall(function()
        local ok, mod = pcall(require, 'xikit.xk_layout')
        if ok and type(mod) == 'table' then return mod end
        return dofile(base_path() .. 'xikit/xk_layout.lua')
    end)
    if okLay and type(Lay) == 'table' and dir then
        G.Lay = Lay.new({ name = 'main', peers = { 'main', 'squads', 'wayfarers', 'bots' }, dir = dir, now = os.clock, read = read_file, write = write_file })
    end
    if okAsk and type(Ask) == 'table' and dir then
        G.Ask = Ask.new({
            name = 'Gambits', path = dir .. 'ask.txt', now = os.clock,
            read = read_file, write = write_file,
            layout = G.Lay,
            -- Ask the squad works only while Gambits Revamped is Activated: otherwise the panel shows one line and sends nothing
            gate = function() return Ed.ask_gate() end,
            -- Reduce motion (Options > Look, and the Gear view's): the request buttons appear at once, a press only flashes
            reduce = function() return G.settings.reduce_motion == true or Ed.reduceMotion == true end,
            send = function(line) return G.xt ~= nil and (G.xt.send(line)) == true end,
            -- the squad orders (Attack my target, Stop) show only when the server says it has them: the engine's `[gown-orders] on=1` (asked once, with
            -- `!gown orders`, when the panel opens without an answer, at most one in 15 seconds)
            orders = function()
                if G.orders ~= nil then return G.orders == true end
                return Bridge.orders == true
            end,
            -- the party request router (`!ask`) is only on a server that has our party_requests file; the engine says so in the same `[gown-orders]` line.
            -- nil = not answered yet, false = not on this server: the panel then shows one line instead of buttons that send a dead command
            requests = function() return Bridge.requests end,
            on_open = function()
                local t = now()
                if G.orders == nil and Bridge.orders == nil and (t - (G.orders_asked or -1000)) >= 15 then
                    G.orders_asked = t
                    pcall(Gown.send, Bridge.cmd.orders())
                end
            end,
            has_target = function()
                local okT, idx = pcall(function() return AshitaCore:GetMemoryManager():GetTarget():GetTargetIndex(0) end)
                if not okT or type(idx) ~= 'number' then return nil end
                return idx > 0
            end,
            theme = function() return Ed.theme end,
            scale = scale,
            chrome = { push = function() G.askToken = push_theme() return G.askToken end, pop = pop_theme },
            on_begin = function(g)
                -- the same font scale as the main window (when its own font is not in use)
                local tk = G.askToken or {}
                local zoom = Kit.Chrome.zoom(tk, scale())
                if (not tk.font or tk.plain) and zoom ~= 1 and g.SetWindowFontScale then g.SetWindowFontScale(zoom) end
            end,
            report = function(name, err) G.report(name, tostring(err):match('^[^\n]*'), err) end,
        })
    end
end

-- the small floating Gambits button (gr_button.lua): opens the window, snaps to the screen edges and to the Squads and Ask buttons
do
    local okB, Bt = pcall(load_local, 'gr_button')
    local okF, Float = pcall(require, 'xikit.xk_float')
    local okS, Snap = pcall(require, 'xikit.xk_ui_snap')
    if okB then
        G.Button = Bt.new({
            settings = function() return G.settings end,
            save = function() save_settings() end,
            theme = function() return Ed.theme end,
            scale = scale,
            is_open = function() return G.open[1] == true end,
            toggle = function() G.open[1] = not G.open[1] end,
            now = os.clock, layout = G.Lay,
            Float = okF and Float or nil, Snap = okS and Snap or nil,
        })
    else
        print('[GambitsRevamped] gr_button.lua could not be loaded: ' .. tostring(Bt))
    end
end

ashita.events.register('d3d_present', 'gr_present', guarded('present', function()
    if G.tp ~= nil then
        -- in game: nothing is sent here (the player's xi_map.log 2026-11-22: the burst at load was rate-limited). The engine is asked when the
        -- window opens for the first time (Gown.on_open boots: push on + one status request) and on Refresh.
        if G.booted_for == nil and in_game() then
            G.booted_for, G.push_warned = player_name() or '?', false
            G.booted_for_at = now()
        end
        pcall(reapply_saved_switches)
        -- the closed -> open edge first, so the first open's lines (boot) leave in this same frame
        if G.open[1] and not G.wasOpen then
            pcall(Ed.on_open)
            if G.Vault then pcall(G.Vault.on_open) end
            if G.Refs then pcall(G.Refs.on_open) end -- (also here: this block sets wasOpen, so the one below never runs in game)
            G.wasOpen = true
        end
        G.tp:tick()
        if G.echo then G.echo:tick() end
        -- an engine without !gown push never answers [gown-push]: say so once, because then nothing refreshes the window by itself
        -- (the bridge's own reading of [gown-push] counts too: either one seeing the confirmation is enough)
        pcall(Gown.keepalive, now())
        local booted, bootedAt = Gown.booted()
        G.booted_at = booted and bootedAt or nil
        if G.booted_at ~= nil and not G.push_warned and not G.tp.push_on and Bridge.push ~= true and now() - G.booted_at > 12 then
            G.push_warned = true
            print('[GambitsRevamped] the engine did not confirm !gown push on, so the engine rows will not update by themselves. Press Refresh (or update the engine).')
        end
    end

    if G.open[1] and not G.wasOpen then
        pcall(Ed.on_open) -- the closed -> open edge: one status request, nothing on a timer
        if G.Vault then pcall(G.Vault.on_open) end
        if G.Refs then pcall(G.Refs.on_open) end -- Obsidian References: the vault notes are read here, cached until the next open
    end
    G.wasOpen = G.open[1] == true
    if G.P and G.booted_for ~= nil then
        local okP, errP = xpcall(G.P.tick, traceback) -- your character's automation: acts only while the engine confirmed the switch for this job
        if not okP then report('player', tostring(errP):match('^[^\n]*'), errP) end
    end
    if G.W and G.W.tick then
        local okW, errW = pcall(G.W.tick) -- BG Wiki: one pack-build slice and any helper answers; never sends anything
        if not okW then report('wiki', errW) end
    end
    if G.Gear then
        local okG, errG = pcall(G.Gear.tick) -- Gear Gambits: returns at once unless the flag is ON
        if not okG then report('gear', errG) end
    end
    if G.NB then
        local okN, errN = pcall(G.NB.tick) -- No blink in combat: the held look is shown once the fight is over (or you died)
        if not okN then report('no blink', errN) end
    end
    if G.Tk then
        local okTk, errTk = xpcall(G.Tk.draw, traceback, imgui, { version = addon.version, build = G.build_id(), say = function(t) print('[GambitsRevamped] ' .. t) end })
        if not okTk then report('ticket', tostring(errTk):match('^[^\n]*'), errTk) end
    end
    -- the mini window stays open with Gear Gambits OFF: greyed, its On switch works (it opens only from the Gear tab or /gg)
    if G.Gear and G.settings and G.settings.gear_mini then
        local okM, errM = pcall(G.gear_mini)
        if not okM then report('gear mini', errM) end
    end
    if G.Ask and G.xt then G.Ask.draw(imgui) end -- the shared Ask window (a draw error is reported inside, never thrown)
    if G.Button then
        local okBt, errBt = xpcall(G.Button.draw, traceback, imgui) -- the small Gambits button; a failing draw is reported, never thrown
        if not okBt then report('button', tostring(errBt):match('^[^\n]*'), errBt) end
    end
    if G.Dbg and G.Dbg.status() == 'working' then
        local okDb, errDb = pcall(G.Dbg.tick) -- the Debug report: hashes a few files a frame, then writes its one file (only after the button was pressed)
        if not okDb then report('debug report', errDb) end
    end
    if G.Lay then pcall(G.Lay.tick) end -- the windows of this add-on are shown to the other add-on's windows (a small file twice a second)
    Ed.tick()
    if G.Vault then pcall(G.Vault.tick) end -- the vault sync: does nothing unless it is ON and a pass is due, never in combat
    render()
    pcall(mark_open)
end))

return G
