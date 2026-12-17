-- About Gambits Revamped (0.1.5): a read-only information boundary for the Options menu.
-- Pure data. No file, network, game-command, config-write or activation dependency.
-- Opening or closing the panel is a draw-state toggle only; a link is opened only when
-- the player presses its own button, through an opener the caller supplies.
local M = { VERSION = 1 }

-- Official public places only. No private repository, player detail, directory or token.
M.LINKS = {
    { id = 'releases', label = 'Releases (latest published test)', url = 'https://github.com/SirTanta/gambits-revamped-releases/releases' },
    { id = 'license', label = 'License text (GPL-3.0)', url = 'https://www.gnu.org/licenses/gpl-3.0.html' },
}

-- License verified from the shipped LICENSE file (GNU GPL v3) and NOTICE.md.
M.LICENSE = 'GNU General Public License, version 3 (GPL-3.0). The full text is the LICENSE file shipped with the add-on.'
M.AUTHOR = 'SirTanta'
M.CREDITS = {
    'Built on the Gambits 0.2.2 Ashita add-on (the /gambit window baseline).',
    'Runs on the Squads mate system and XI Forever Offline (Hurami89); game data from LandSandBoat.',
}
M.SUPPORT = 'To report a problem, press Report a problem in Options: it opens a pre-filled page in your browser and you press Submit yourself. Nothing is sent from the game.'

local function clean(value, fallback)
    if type(value) ~= 'string' then return fallback end
    value = value:gsub('[%c]', ' '):gsub('^%s+', ''):gsub('%s+$', '')
    if value == '' then return fallback end
    return value:sub(1, 80)
end

-- env.version: the add-on version string. env.build: the build id from BUILD.txt, or 'dev'.
-- Anything missing is shown as Unknown. The latest published test is never looked up here:
-- the installed build and the newest published one are different things.
function M.info(env)
    env = type(env) == 'table' and env or {}
    local version = clean(env.version, 'Unknown')
    local build = clean(env.build, 'Unknown')
    return {
        name = 'Gambits Revamped',
        installed_version = version,
        installed_build = build,
        latest_published = 'Not checked from the game. Open Releases to see it.',
        author = M.AUTHOR,
        license = M.LICENSE,
        credits = M.CREDITS,
        support = M.SUPPORT,
        links = M.LINKS,
    }
end

-- Open one listed link. Only a url from M.LINKS is ever passed on, only through the supplied
-- opener, and only when the caller is handling a button press. Returns true if the opener ran.
function M.open_link(id, opener)
    if type(opener) ~= 'function' then return false end
    for _, link in ipairs(M.LINKS) do
        if link.id == id then
            local ok, ran = pcall(opener, link.url)
            return ok and ran ~= false
        end
    end
    return false
end

return M
