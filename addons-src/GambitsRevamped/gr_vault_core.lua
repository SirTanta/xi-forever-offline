--[[
gr_vault_core.lua: one line shim over the shared kit (core/shared/xikit/xk_vault_core.lua). It keeps the name and every field the
Gambits vault files (gr_vault_down, gr_vault_up, gr_vault_ui, gr_vault) and their tests use, with the Gambits names:
folder GambitsVault, marker .gambits-vault, state folder _gambits, block tag gambits, fence ```gambits.
]]
-- one vault, never two: when Squads made its notes folder first (XIVault, marker .xi-vault) and this add-on has none of its own yet,
-- this add-on uses that one (its own GambitsVault always wins when it exists).
return require('xikit.xk_vault_core').new({
    folder = 'GambitsVault', marker = '.gambits-vault', state_dir = '_gambits', tag = 'gambits', fence = 'gambits',
    legacy = { { folder = 'XIVault', marker = '.xi-vault', state_dir = '_xi', tag = 'xi' } },
})
