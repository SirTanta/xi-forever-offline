--[[
gr_vault.lua: the Gambits vault sync, as the shell sees it (docs/design/VAULT.md, steps V3 to V5 with the Player and Gear notes of V6 and V7).

The shell calls five things, all guarded with pcall: V.init(deps) once, V.tick() every frame (it does nothing unless it is time), V.on_open() on the
window's closed to open edge, V.draw(imgui, theme) after the window, V.command(words) for `/gambit vault ...`.

OFF BY DEFAULT in release 1 (settings vault_on = false): with it off nothing is read, written or polled and the window is exactly as before.
`vault_up` (default ON, only matters when the vault is ON) turns the write-back off: down-only notes. `vault_path` is an explicit vault folder.

Where it writes: only inside the vault folder (a folder that holds the .gambits-vault marker; without the marker it stays read only), only
managed blocks, atomic, only when the block changed, batched, never in combat or while casting. It sends no chat line, no packet and no
command; the only game change it can ever make is an Accept click on a pending item (gr_vault_ui.lua -> gr_vault_up.lua -> deps.apply).
]]

local C = require('gr_vault_core')
local D = require('gr_vault_down')
local U = require('gr_vault_up')

local V = { VERSION = 1, q = C.queue_new(), found = nil, lastPass = -1000, forced = true, pausedUntil = 0, booted = false }
V.core, V.down, V.up = C, D, U

V.deps = {}

-- deps: { now = fn, addon_path = string, get = fn(key) -> value, set = fn(key, value) (and saves), snapshot = fn -> snapshot, busy = fn -> bool,
--         can_apply = fn, apply = fn, begin_item = fn, end_item = fn (optional), phrase_ok = fn (optional), say = fn(text) }
function V.init(deps)
    V.deps = deps or {}
    C.cfg.on = V.get('vault_on') == true
    C.cfg.up = V.get('vault_up') ~= false
    C.cfg.path = tostring(V.get('vault_path') or '')
    D.init(V.deps)
    U.init({ now = V.deps.now, root = V.root, can_apply = V.deps.can_apply, apply = V.deps.apply, phrase_ok = V.deps.phrase_ok,
        begin_item = V.deps.begin_item, end_item = V.deps.end_item })
    V.refresh_path()
end

function V.get(key)
    if V.deps.get then
        local ok, v = pcall(V.deps.get, key)
        if ok then return v end
    end
    return nil
end

function V.set(key, value)
    if V.deps.set then pcall(V.deps.set, key, value) end
end

local function now()
    return V.deps.now and V.deps.now() or os.clock()
end

function V.refresh_path()
    V.found = C.find(V.deps.addon_path, C.cfg.path)
    V.booted = false
    return V.found
end

-- the folder the vault writes to: only one that holds the marker (nil = read only or no vault)
function V.root()
    return V.found and V.found.marker and V.found.path or nil
end

function V.enabled() return C.cfg.on == true end

function V.set_on(on)
    C.cfg.on = on == true
    V.set('vault_on', C.cfg.on)
    if C.cfg.on then
        V.refresh_path()
        V.forced = true
    end
end

function V.set_up(on)
    C.cfg.up = on == true
    V.set('vault_up', C.cfg.up)
end

function V.set_path(path)
    C.cfg.path = tostring(path or '')
    V.set('vault_path', C.cfg.path)
    V.refresh_path()
    V.forced = true
end

-- one line for the window and the command
function V.status()
    if not C.cfg.on then return 'Vault: OFF' end
    if not V.found then return 'Vault: not found (put the GambitsVault folder next to the GambitsRevamped addon folder, or /gambit vault path <folder>)' end
    if not V.found.marker then return 'Vault: ' .. V.found.path .. ' has no .gambits-vault marker file: read only' end
    if V.pausedUntil > now() then return 'Vault: not writable (retrying)' end
    local n = U.count()
    return string.format('Vault: ON%s, %d change%s waiting, %d notes written', C.cfg.up and '' or ' (write-back off)', n, n == 1 and '' or 's', D.stats.written + D.stats.created)
end

function V.busy()
    if V.deps.busy then
        local ok, b = pcall(V.deps.busy)
        return not ok or b == true
    end
    return false
end

-- every frame; cheap unless a pass is due
function V.tick()
    if not C.cfg.on then return end
    local root = V.root()
    if not root then return end
    local t = now()
    if t < V.pausedUntil then return end
    local busy = V.busy()
    if not V.booted then
        V.booted = true
        pcall(C.repair, root)
    end
    if not busy and (V.forced or t - V.lastPass >= C.cfg.PASS_GAP) and V.deps.snapshot then
        V.lastPass, V.forced = t, false
        local ok, snap = pcall(V.deps.snapshot)
        if ok and type(snap) == 'table' then pcall(D.plan, snap, V.q, root, t) end
    end
    local errorsBefore = D.stats.errors
    C.queue_drain(V.q, t, busy)
    if D.stats.errors > errorsBefore and D.stats.lastErr then
        -- an unwritable vault (read only, disk full, locked): pause, one retry a minute, never block the game
        V.errStreak = (V.errStreak or 0) + 1
        if V.errStreak >= 3 then V.pausedUntil, V.errStreak = t + C.cfg.RETRY_GAP, 0 end
    elseif D.stats.errors == errorsBefore and V.errStreak and V.errStreak > 0 then
        V.errStreak = 0
    end
    if C.cfg.up then pcall(U.tick, t, busy) end
end

function V.on_open()
    if not C.cfg.on then return end
    V.refresh_path()
    V.forced = true
    if C.cfg.up then U.request_full() end
end

function V.sync()
    V.forced, V.pausedUntil = true, 0
end

function V.pull()
    if C.cfg.up then U.request_full() end
end

-- the window (gr_vault_ui.lua, loaded on demand so a missing or broken file never stops the sync)
function V.draw(g, theme)
    if not C.cfg.on and not (V.ui and V.ui.open and V.ui.open[1]) then return end
    if V.ui == nil then
        local ok, ui = pcall(require, 'gr_vault_ui')
        V.ui = ok and ui or false
        if V.ui then V.ui.attach(V) end
    end
    if V.ui then V.ui.draw(g, theme) end
end

-- /gambit vault on|off|up on|off|sync|pull|status|path <folder>|open
function V.command(words)
    local sub = tostring(words[2] or ''):lower()
    local arg = tostring(words[3] or ''):lower()
    if sub == 'on' or sub == 'off' then
        V.set_on(sub == 'on')
    elseif sub == 'up' and (arg == 'on' or arg == 'off') then
        V.set_up(arg == 'on')
    elseif sub == 'sync' then
        if not C.cfg.on then return 'Vault is OFF: /gambit vault on first' end
        V.sync()
    elseif sub == 'pull' then
        if not C.cfg.on then return 'Vault is OFF: /gambit vault on first' end
        V.pull()
    elseif sub == 'path' then
        V.set_path(words[3] or '')
    elseif sub == 'open' then
        V.ui_open()
    elseif sub ~= '' and sub ~= 'status' then
        return '/gambit vault on|off  |  up on|off  |  sync  |  pull  |  path <folder>  |  open  |  status'
    end
    return V.status()
end

function V.ui_open()
    if V.ui == nil then
        local ok, ui = pcall(require, 'gr_vault_ui')
        V.ui = ok and ui or false
        if V.ui then V.ui.attach(V) end
    end
    if V.ui then V.ui.open[1] = true end
end

return V
