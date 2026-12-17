# GambitsRevamped (Ashita v4 addon)

One addon for everything Gambits. It is the installed Gambits 0.2.2 window (FFXII look: a job icon per squad mate, eight themes, the FFXII font, Gambit Lists list, gambits pane, HP/MP/TP and EXP bars, Export / Import gambits, Size) renamed to `GambitsRevamped`, command `/gambit`, settings in `config/addons/GambitsRevamped/`, with the Gambits engine rows added. It runs next to the old `Gambits` (`/gambits`, `/gv2`), `GambitsV2`, `squadpanel` and `servermenu` and shares no global, event id or window id with them.

Status: tested in the game on XI Forever v0.4.29 (12-17). The tests and verification notes live in the private source repository and are not part of this package.

## Install

1. Copy this whole folder to `<Ashita>\addons\GambitsRevamped\`.
2. In game: `/addon load GambitsRevamped`
3. Open the window: `/gambit`

## Commands

`/gambit` (show or hide), `/gambit ask` (the request buttons: Sneak, Invisible, Raise, Haste ... one mate answers, no typing in chat), `/gambit show|hide`, `/gambit theme <name>` (ffxii, classic, squad, crimson, archades, bhujerba, nabudis, rabanastre, or custom_<name>), `/gambit font auto|default|ivalice`, `/gambit scale 70-200`, `/gambit opacity 40-100`, `/gambit interval <s>`, `/gambit mate <slot>`, `/gambit ping`, `/gambit echo on|off|debug`, `/gambit quiet on|off|list`, `/gambit player [why | menucheck on|off | debug [on|off] | menu]`, `/gambit errors [clear]`, `/gambit help`.

## Errors (`/gambit errors`)

An error in the window, the per-frame code, an event or a command never only flashes by in the chat. Each one goes to `config/addons/GambitsRevamped/errors.log` (time, build, where, the full traceback; a repeat only counts up, one short line a minute; the file rotates to `errors.log.1` at 200 KB). The chat gets one line, `[GambitsRevamped] error in <where>: /gambit errors`, at most once a minute. The window shows the last one in red at the bottom with a **Copy** button (the full text to the clipboard). `/gambit errors` prints the last five in full, `/gambit errors clear` forgets them (the file stays). A panel that falls back to a simpler view (FFXII screen, party column, engine rows) logs why there too. The build id is `BUILD.txt` next to the addon when the install puts one there, else `dev`.

## Your character (Player entry, `gr_player.lua`)

The Player bar above the squad mates opens your own character: the Gambit List of your current job (Starter / Standard / Full; your own lists, written for a player and separate from the squad mates' (source `tools/player_sets.lua`, shipped in `gr_engine_rows.lua`)), each row's on/off and settings (saved in `config/addons/GambitsRevamped/player_rules.lua`), and the per-job switch **Automate my character**. The switch is the engine's (`!gown player <JOB> on|off`, default off, kept until you change it); the client-side path acts only while the engine has confirmed it for your current job. It queues `/ma`, `/ja`, `/ws`, `/ra` on `<t>`, `<me>` or `<pN>` only: it never moves, faces, targets or engages you, never chats, and pauses for 2 s on any manual input (movement, turning, target change, your own action or action command), and while chat input or the sub-target cursor is open, in cutscenes, dead, resting or mounted. A game menu pauses it only with `/gambit player menucheck on` (default off). In a fight = you are engaged, or your target fights the party (its battle target is one of you, an action packet between it and one of you in the last 12 s, or a party claim). Rows that walk, hold, pull, engage, sing or need another foe are shown as skipped. The Player panel always shows `Why not acting: <reason>` while the switch is on, and the chip reads `AUTOMATION ON, waiting: <reason>` in a fight; `/gambit player why` prints the full table once. It acts silently: the switch and status go as `!gown player ... machine` (no chat reply), and the echo of its own action line or the game's refusal of it is hidden. Your target counts when you are engaged on it (a squad_sandbox Dummy that a mate claimed included), when the party holds its claim, or when it is fighting one of you. Why a row did not fire: `/gambit player debug` prints the reasons once; `/gambit player debug on` shows a Last reason line per row in the Player panel.

## Two protocols

* Phase 1, the Gambit List editor (mate tabs, Gambit Lists by tier, Activate, rules, ON/OFF, arrows, Export / Import): the old `/say !gsq ...` and `!squad ruleset` lines through `gr_gsq.lua` (one line at a time, refused lines detected); dormant unless Options > Enable Squad Gambit Lists is on and the server answers its one probe. `!squad reapply` is never sent.
* Phase 2, the engine: the Engine button shows the selected mate's `[gown-row]` rows (only for mates the engine says it owns; their tab carries a `Gambits` badge), tier buttons, Stop, Hold. It sends only `!gown ...` strings built by `gambits_gown_bridge.lua`, through the rate limited queue `gr_transport.lua`.

Nothing is sent on a timer. The engine is asked when the character is in game (`!gown push on` plus one status), when the window opens, on Refresh and once behind each command of the window. The window's own echo and the engine's machine lines are hidden (`/gambit echo`); other chat is never touched. It never moves, faces, targets or engages your character.

## Quiet chat (`/gambit quiet on|off|list`)

On by default, saved in the settings. The text_in hook is registered when the addon loads, so it works with the window closed. It hides, at any time, the server's System lines whose text starts with a known prefix: the engine's `[gown]` and `[gown-*]` lines, `Gambits: ...`, `<name>: Gambits off, follows you ...`, the Squads lines `[squad]`, `[Squad]`, `squadpanel:`, `squadsheet:`, `GSQ|`, `TGST|`, the Squads replies `<name> is already with you.`, `<name> has been dismissed.`, `Your trusts and squad mates have been dismissed.`, the `----== SystemMessage ==----` header lines, the client echo `>> /say !gown|!gsq|!squad panel|!squad sheet ...`, and within 3 s of a line this addon sent `...A command error occurred.` and the `>> /ma|/ja|/ws|/ra` echo. Player chat (say, tell, party with the mates' own lines, linkshell, shout, yell, emote), battle messages and the game's own system messages (zone, items, `You cannot ...`) are never hidden. `/gambit quiet list` prints the active prefixes, `/gambit quiet off` shows everything (debugging), `/gambit echo debug` too. The full list of server-to-chat lines and which prefix hides each is `docs/CHAT_MESSAGES.md`; the prefixes are `T.QUIET` in `gr_transport.lua`.

## Files

`GambitsRevamped.lua` (shell), `gr_editor.lua` (the window), `gr_gsq.lua` (old protocol transport), `gr_transport.lua` (!gown queue), `gr_gown.lua`, `gambits_gown_bridge.lua`, `gr_sheets.lua`, `gr_menu.lua` (vocabulary menus, sentence, row checks: the human invariant and the level guard), `gr_player.lua` (your character: Player entry and the client-side action path), `gr_history.lua` (undo / redo), `gr_rulecmd.lua` (proposed `!gown rule` lines), `gr_levels_data.lua`, `gr_trust_spells.lua`, `gr_refs.lua` (Obsidian References, read only; docs/OBSIDIAN_REFERENCES.md), `gr_wiki.lua` (BG Wiki lookup, display only; docs/BGWIKI_LOOKUP.md), `gr_wiki_helper.lua` and `helper/` (the bundled Python helper), `gr_wiki_build.lua` (Lua pack fallback), `themes/` (Archades, Bhujerba, Nabudis, Rabanastre), `gambit_g.png`.

Fonts and icons: job icons are read from where XIUI is installed (`addons/xiui/assets/jobs/FFXI/<job>.png`, third party, not copied), or `icons/<job>.png` in this folder; without them the tabs show the job letters. IvalicianGothic.ttf (personal use only) is not shipped: put it in this folder for `/gambit font ivalice`.

Your own character's Gambit Lists (`config/addons/Gambits/jobs/<JOB>.lua`, read by autobox) are read and written exactly as the old window did; the level you pressed is remembered in `config/addons/GambitsRevamped/active_level.txt`.
