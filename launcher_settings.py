"""Where every game setting lives in the launcher's World, Rules, Squad and Era pages, and how it is shown.

One line per setting. A NEW SETTING NEEDS A LINE HERE (dev\\launcher-tests\\test_settings.py fails when a key that
RatesTab.collect() returns has no line), otherwise it only shows on the classic settings list.

The values themselves still live in the Rates tab's own Tk variables (launcher_gui.RatesTab), which stays the one
place that reads, checks and saves them: the pages made from this table are another view of the same variables, so
rates.json comes out exactly as before. Nothing in this file needs Tk."""

# how a setting is drawn
RATE = "rate"          # a multiplier with minus / plus (1 = the era's own pace); a RATE_FIELDS number
PERCENT = "percent"    # a 0-1 RATE_FIELDS number shown as a percentage
NUMBER = "number"      # a whole RATE_FIELDS number (run speed, level cap)
FLAG = "flag"          # a RATE_FIELDS 1 / 0 shown as a switch
SWITCH = "switch"      # an on / off value of the tab (attr = the tab's BooleanVar)
COUNT = "count"        # a whole number of the tab (attr = the tab's StringVar), with lo, hi, step
CHOICE = "choice"      # one of a few named values of the tab (attr = the tab's StringVar), with options

SETTINGS = []


def S(key, page, section, kind, label, tip="", note="", dev=False, attr=None, **more):
    entry = {"key": key, "keys": more.pop("keys", (key,)), "page": page, "section": section, "kind": kind, "label": label,
             "tip": tip, "note": note, "dev": dev, "attr": attr or key}
    entry.update(more)
    SETTINGS.append(entry)


# ---------------------------------------------------------------- World: who else lives in Vana'diel
# (2026-12-03) World page tips rewritten by TheGreatCacnea (#art-and-writing); labels kept
S("crowds_per_zone", "world", "Town crowds", COUNT, "Adventurers per area", attr="crowds_size", lo=0, hi=40, step=5,
  tip="How many background adventurers each town has, 0-40. Outposts get a quarter of that. Bot players don't "
      "count toward it.")
S("crowds_chat", "world", "Town crowds", SWITCH, "Crowd chat",
  tip="Town crowds and bot players shout for parties, sell their crafted items, and make small talk in /say when "
      "you are near. Off when Town crowds is off.")
S("crowds_chat_amount", "world", "Town crowds", CHOICE, "Chat amount",
  options=(("quiet", "Quiet"), ("normal", "Normal"), ("busy", "Busy")))
S("crowd_gates", "world", "Town crowds", SWITCH, "Come and go through the gates",
  tip="Townsfolk walk in and out through the zone lines and Mog House doors, or warp from the Home Point. "
      "Off = they appear and fade at the Home Point.")
S("crowd_meet", "world", "Town crowds", SWITCH, "Stop for each other",
  tip="Two townsfolk passing each other may stop, turn and wave before moving on.")
S("crowds_field_parties", "world", "Field parties", COUNT, "Parties per area", dev=True, lo=0, hi=3, step=1,
  tip="Players get this from their world choice.")
S("bots_online", "world", "Bot players", COUNT, "Online at a time", lo=0, hi=1500, step=10,
  tip="How many bot players are online at once: this number or 60% of the roster, whichever is smaller. Lower it "
      "if the game stutters. Usually 0-550; up to 1500 for strong PCs (the launcher asks first).")
S("bots_roster", "world", "Bot players", COUNT, "Roster size", lo=0, hi=2000, step=50,
  tip="How many bot players live in your world in total, online or not. Usually 0-600; up to 2000 for strong PCs "
      "(the launcher asks first).")
S("bots_growth", "world", "Bot players", CHOICE, "Bot growth",
  options=(("off", "Off"), ("realistic", "Realistic"), ("fast", "Fast")),
  tip="Bots level, craft and earn gil while you are not playing.")
S("bots_pass_loot", "world", "Bot players", SWITCH, "Bots pass all loot",
  tip="Bot players in your party pass on every drop right away, so it goes to you without waiting out the lot "
      "timer.")
S("bot_social", "world", "Bot players", SWITCH, "Emotes and greetings",
  tip="Bot players react with emotes: they cheer level ups, bow when they join you, wave goodbye, panic when badly "
      "hurt, and answer each other's emotes in town.")
S("bot_memory", "world", "Bot players", SWITCH, "Remember where they died",
  tip="A bot player keeps away from the camp it died at, and after dying twice while hunting in an area it hunts "
      "somewhere else for a while. Deaths while in your party don't count.")
S("bot_story", "world", "Bot players", SWITCH, "Life stories",
  tip="Each bot player remembers its milestones between play sessions, so in a chat it still knows what it did "
      "yesterday. Read a bot's story with !bots story Name.")
S("bot_gates", "world", "Bot players", SWITCH, "Use the town gates",
  tip="A bot player heading out to hunt runs to the town gate first, and one coming home walks in through the "
      "gate. Off = they leave from and come back to their own spot.")
S("bot_signet", "world", "Bot players", SWITCH, "Bots get Signet",
  tip="Bot players always have Signet, so they get crystals and conquest points and help their nation in Conquest "
      "while you play. If Conquest is on too, its changes while you are away come on top of theirs, so regions may "
      "change hands faster.")
S("bots_head_start", "world", "Bot players", SWITCH, "One-time head start",
  tip="The starting bots get a few months of history - levels 1-75 (most 10-30), subjobs, crafts, gil, gear - as if the "
      "server had been running a while. Used at your next PLAY, then this switch goes away.")
S("crowds_chat_ai", "world", "AI chat", SWITCH, "AI-written town and bot chatter",
  tip="Your local Ollama model writes some of what town crowds and bot players say, mixed in with the built-in "
      "lines, including bots' replies when you talk to them. Runs quietly in the background. Off = built-in lines "
      "only; to quiet the crowds, turn off Town crowds > Crowd chat.")   # (2026-11-30, Quaiton: "turned it off, still talking")
S("squad_chat", "world", "AI chat", SWITCH, "Squad mates talk",
  tip="Squad mates answer you in party chat with your local Ollama model, each in their own personality. Off = "
      "they use their built-in lines.")
# (2026-12-11, the shared chat brain's script mode, an idea from Squad Chatter) lighter: no model, no video memory
S("squad_chat_written", "world", "AI chat", SWITCH, "Squad mates: written lines, no AI",
  tip="With \"Squad mates talk\" on: they answer, react to your emotes and greet you as a group from the lines written "
      "for each of them, without the local AI. Nothing is loaded on your graphics card for squad chat. Turn off "
      "\"AI-written town and bot chatter\" too and Ollama is not started at all.")
S("events", "world", "Seasonal events", CHOICE, "", options=(("By date", "By date"), ("Always on", "Always on"), ("Off", "Off")),
  tip="By date = each event switched on below runs on its own dates. Always on = they run all year (for trying them out). "
      "Off = no seasonal events at all.")
S("event_harvest", "world", "Seasonal events", SWITCH, "Harvest Festival")
S("event_starlight", "world", "Seasonal events", SWITCH, "Starlight Celebration")
S("event_egg_hunt", "world", "Seasonal events", SWITCH, "Egg Hunt")
S("event_horro", "world", "Seasonal events", SWITCH, "Horro's Visit")
S("event_doll", "world", "Seasonal events", SWITCH, "Doll Festival")

# (2026-12-04, D10) settings the server does not use with Squad bags (squad.lua). The Rules page greys
# their switches while Squad bags is on; their saved values stay and count again without it.
LEVEL3_UNUSED = ("squad_keep_gear",)
LEVEL3_UNUSED_NOTE = "Not used with Squad bags."

# the switch beside a section's title turns the whole feature on or off
MASTERS = {"Town crowds": "crowds", "Field parties": "crowds_field", "Bot players": "bots",
           "Auction house": "ah_sim", "Conquest": "conquest_sim"}
SECTION_NOTES = {
    "Squad perks": "What your squad mates get that other players don't. For squad mates that come as characters of their own "
                   "(Squadmates New). All off = they play by the same rules as a bot player you invite.",
    "Town crowds": "Background adventurers resting, shopping and walking around in towns and outposts. Bot players "
                   "have their own section.",
    "Field parties": "Background parties camping and fighting out in the field, away from you. Separate from bot players.",
    "Bot players": "Real characters with no game window: /sea them, /check them, invite them.",
    "Auction house": "Keeps the auction house stocked and buys what you list. You and the bot players still sell "
                     "there as usual.",
    "Conquest": "The other nations and the beastmen keep fighting while you are away, so regions can change hands.",
    "Seasonal events": "Harvest Festival, Starlight, Egg Hunt, Horro's Visit.",
    "Battle": "Out of era. 1x and half are the era's values; the lines marked experimental have not been tried much.",
    "Damage": "Out of era and experimental. 1x is the era. Plain melee hits have no line of their own: to hit harder "
              "across the board, lower the monster HP under Battle (half the HP is double the damage).",
}

# ---------------------------------------------------------------- Rules: how fast and how forgiving
S("map.EXP_RATE", "rules", "Experience and fame", RATE, "From monsters",
  tip="Keep this at 1 with the era experience tables: they already carry the era's pace.")
S("main.EXP_RATE", "rules", "Experience and fame", RATE, "From quests", tip="Experience from quests and scripts.")
S("main.BOOK_EXP_RATE", "rules", "Experience and fame", RATE, "From FoV/GoV pages", step=0.125,
  tip="Experience from Fields of Valor and Grounds of Valor pages.")
S("map.EXP_LOSS_RATE", "rules", "Experience and fame", RATE, "Lost on death", tip="0 = none.")
S("main.FAME_RATE", "rules", "Experience and fame", RATE, "Fame from quests", tip="1 = retail.")
S("main.ASSAULT_POINT_RATE", "rules", "Experience and fame", RATE, "Assault points",
  tip="Assault points and promotion (rank) points from each Assault you finish. 1 = retail. Steel and Silver keep 1.")
S("main.EXP_CHAIN_TIME_MULTIPLIER", "rules", "Experience and fame", RATE, "Experience chain time", step=0.5,
  tip="How long you have to reach the next monster and keep an experience chain going. 1x = the era: against monsters "
      "below level 10 that is 50 seconds for the first chain, shrinking to 10 seconds for chain 5; from level 60 it is "
      "350 seconds down to 70. 2x = twice as long. (Gilder)")
S("main.NM_LOTTERY_CHANCE", "rules", "Notorious monsters", RATE, "Lottery spawn chance", special={-1: "always"},
  tip="Leaping Lizzy, Valkurm Emperor and the like: the chance each time its placeholder is killed. 1 = retail; 2x = twice "
      "as likely (a 15% chance becomes 30%). One step below 0 is 'always': the NM always comes next.")
S("main.NM_LOTTERY_COOLDOWN", "rules", "Notorious monsters", RATE, "Wait after a kill",
  tip="The time after a kill before the NM can be rolled again. 1 = retail, 2x = twice as long, 0 = none.")
S("main.MOB_RESPAWN_RATE", "rules", "Notorious monsters", RATE, "Regular monster respawn wait",
  tip="How long ordinary monsters take to come back, outside and in dungeons. 1x = the era (about 5 minutes outside "
      "and often 15 to 20 in dungeons), 0.5x = half, never under 30 seconds. The number of monsters in an area stays "
      "the same, and notorious monsters use the setting below. Needs a server restart. (P, Syfin)")
S("main.NM_TIMED_RESPAWN", "rules", "Notorious monsters", RATE, "Timed NM wait",
  tip="How long a notorious monster with its own timer takes to come back (the Orcish Barricader and Wallbreacher, "
      "and the big ones like Fafnir and King Behemoth). 1x = retail, 0.1x = a tenth (70 minutes becomes about 7), "
      "never under a minute. (Truth)")
# (2026-11-22, suggestions: Hexblood, Poptart) out of era and not tried much: the section says so
S("map.SUBJOB_RATIO", "rules", "Battle", RATE, "Support job level (experimental)", step=1,
  special={1: "half", 2: "two thirds", 3: "equal"},
  tip="How high your support job goes next to your main job. Half = the era (75/37). Two thirds = 75/50. "
      "Equal = 75/75. Your squad mates follow it too. Experimental: the game was never balanced for it. (Hexblood)")
S("map.PLAYER_HP_MULTIPLIER", "rules", "Battle", RATE, "Your HP (experimental)",
  tip="Your own HP and your squad mates', before gear, food and traits are added. 1x = the era, 0.5x = half, "
      "up to 3x. Bot players and monsters keep theirs. Experimental. (delukard)")
S("map.PLAYER_MP_MULTIPLIER", "rules", "Battle", RATE, "Your MP (experimental)",
  tip="Your own MP and your squad mates', before gear, food and traits are added. 1x = the era, up to 3x. "
      "A job without MP still has none. Experimental. (delukard)")
S("map.MOB_HP_MULTIPLIER", "rules", "Battle", RATE, "Monster HP (experimental)",
  tip="The HP of ordinary monsters. 1x = the era, 0.5x = half, 2x = double (the most the server takes). "
      "Experimental. (Poptart)")
S("map.NM_HP_MULTIPLIER", "rules", "Battle", RATE, "Notorious monster HP (experimental)",
  tip="The HP of notorious monsters. 1x = the era. Experimental.")
S("map.MOB_MP_MULTIPLIER", "rules", "Battle", RATE, "Monster MP (experimental)",
  tip="The MP of ordinary monsters. 1x = the era. Experimental.")
S("map.NM_MP_MULTIPLIER", "rules", "Battle", RATE, "Notorious monster MP (experimental)",
  tip="The MP of notorious monsters. 1x = the era. Experimental.")
S("map.PLAYER_TP_MULTIPLIER", "rules", "Battle", RATE, "TP gain: you and your squad",
  tip="How fast you, your squad mates and pets gain TP. 1x = the era.")
S("map.MOB_TP_MULTIPLIER", "rules", "Battle", RATE, "TP gain: monsters",
  tip="How fast monsters gain TP, so how often they use their special attacks. 1x = the era.")
# (2026-11-22, Poptart; the user: the one "damage taken" rule and the per-type ones as well) Damage: what you take, and
# what each kind of attack of yours deals. A monster's own spells and special attacks are not touched by the "you deal"
# lines (server: scripts/globals/spells/damage_spell.lua, calculateSkillTypeMultiplier).
S("main.PLAYER_DAMAGE_TAKEN_MULTIPLIER", "rules", "Damage", RATE, "Damage you and your squad take",
  tip="Every hit, spell and breath that lands on you or a squad mate. 1x = the era, 0.5x = half, 2x = double. It sits "
      "apart from the damage reduction on gear, so gear still counts in full. Bot players and trusts are not changed. (Poptart)")
S("main.WEAPON_SKILL_POWER", "rules", "Damage", RATE, "You deal: weapon skills",
  tip="Damage of your and your squad's weapon skills. 1x = the era.")
S("main.ELEMENTAL_POWER", "rules", "Damage", RATE, "You deal: elemental magic",
  tip="Damage of elemental magic (Fire, Stone, Thunder and the like) cast by you, your squad, trusts and pets. 1x = the era.")
S("main.DARK_POWER", "rules", "Damage", RATE, "You deal: dark magic",
  tip="Damage of dark magic (Bio, Drain and the like) cast by you, your squad, trusts and pets. 1x = the era.")
S("main.DIVINE_POWER", "rules", "Damage", RATE, "You deal: divine magic",
  tip="Damage of divine magic (Banish, Holy) cast by you, your squad, trusts and pets. 1x = the era.")
S("main.NINJUTSU_POWER", "rules", "Damage", RATE, "You deal: ninjutsu",
  tip="Damage of ninjutsu (Katon, Hyoton and the like) cast by you, your squad and trusts. 1x = the era.")
S("main.BLUE_POWER", "rules", "Damage", RATE, "You deal: blue magic",
  tip="Damage of blue magic. 1x = the era.")
S("main.ENABLE_COP", "rules", "Expansions", FLAG, "Chains of Promathia")
S("main.ENABLE_TOAU", "rules", "Expansions", FLAG, "Treasures of Aht Urhgan")
S("pankration", "rules", "Expansions", SWITCH, "Pankration",
  tip="The Pit in The Colosseum (Aht Urhgan Whitegate, Sept 2007): its door opens and Zandjarl trades Imperial coins "
      "for jettons at the era's rates. More of Pankration comes in later updates. On by default; off closes the door "
      "again. Applied at server start.")
S("map.DROP_RATE_MULTIPLIER", "rules", "Loot and gil", RATE, "Monster item drops")
S("map.CRYSTAL_DROP_RATE", "rules", "Loot and gil", RATE, "Elemental crystals",
  tip="How often monsters drop elemental crystals (you still need Signet, or Sanction and Sigil where those apply). "
      "1x = the era (about half the time solo under Signet). Above 2x a kill can give two crystals. Handy for "
      "crafting without the auction house, such as on a hardcore character. (Mike, Syfin)")
S("map.MOB_GIL_MULTIPLIER", "rules", "Loot and gil", RATE, "Gil from monsters")
S("main.GIL_RATE", "rules", "Loot and gil", RATE, "Gil from quests")
S("map.ALL_MOBS_GIL_BONUS", "rules", "Loot and gil", NUMBER, "Gil from every monster", step=1,
  tip="Every monster drops this much gil for each of its levels, on top of what it carries anyway: at 5, a level 30 "
      "monster drops 150 gil more. 0 = off, the era: only beastmen and a few others carry gil. (VRTRA)")
S("main.SEAL_DROP_MINUTES", "rules", "Loot and gil", NUMBER, "Wait between seals (minutes)", step=1,
  tip="After a Beastmen's or Kindred's Seal drops, your party gets no other for this many minutes. 5 = as it has "
      "been here, 0 = no wait: every monster that can drop one may. Made for worlds without an auction house, "
      "where seals are the way to spells and gear. (delukard)")
S("main.AH_PRICE_RATE", "rules", "Loot and gil", RATE, "Auction house prices",
  tip="What things cost on the auction house: the simulator's listings and the bot players' own sales. 1x = the "
      "prices as they are, lower is cheaper, higher is dearer. A change restocks the auction house at your next PLAY.")
S("main.AH_OUT_OF_ERA", "rules", "Loot and gil", FLAG, "Out of era items",
  tip="Off = the auction house simulator stocks only items of the era (through Treasures of Aht Urhgan), so newer food "
      "like Altana's Repast and newer gear never show up for sale. On = every item the auction house menus can show. "
      "A change restocks the auction house at your next PLAY.")
S("main.NPC_SELL_RATE", "rules", "Loot and gil", RATE, "NPC sell prices",
  tip="The gil NPC shops pay for your items. 1x = retail, 2x = twice as much. Iron, Steel and Silver characters always "
      "sell at 1x. (Tailspin33)")
S("main.CASKET_DROP_RATE", "rules", "Loot and gil", PERCENT, "Treasure casket chance", step=0.05)
S("main.TABS_RATE", "rules", "Loot and gil", RATE, "Tabs from Fields of Valor")
S("main.ENABLE_FIELD_SUPPORT", "rules", "Comforts", FLAG, "Field Support",
  tip="On = the Field Manuals sell Field Support for tabs again: Regen, Refresh, Protect, Shell, Reraise, Sneak and "
      "Invisible, and food. Off = the era feel (the default). (RoflPidgey)")
S("main.FOV_RETAIL_EXP", "rules", "Comforts", FLAG, "Retail page EXP",
  tip="On = a finished Fields of Valor or Grounds of Valor page gives its full experience reward, as on retail (a "
      "page worth 1,000 gives 1,000 EXP; more when \"Experience from Fields/Grounds pages\" is above 1x). Off = the era "
      "cap (the default): a page gives about one monster's worth, at most 200 / 250 / 300 by level. Iron, Steel and "
      "Silver characters always keep the cap.")
S("main.SQUAD_FALLEN_RECALL", "rules", "Comforts", FLAG, "Call fallen mates anytime",
  tip="On = a squad mate that fell can be called back right away, even in the middle of a fight (how it worked "
      "before v0.4.19). Off = the default: a fallen mate can't be called back until the fight is over and a short "
      "wait has passed; a Raise still brings it back at once. Iron, Steel and Silver characters always wait.")
S("main.QUIET_CHATTER", "rules", "Comforts", FLAG, "No squad or bot chatter",
  tip="On = squad mates and bot players stay silent: no greetings when called, no fight, idle or camp lines, no AI "
      "chat, and bot players neither talk (say, shout, party, linkshell) nor emote. They play exactly as before. A "
      "bot still answers a /tell, and what the puller is waiting for is in the Squads menu. Off = the default. "
      "Town crowds have their own switch (WORLD > Town crowds > Crowd chat). (Tetsu)")
S("main.DYNAMIS_LOCKOUT", "rules", "Comforts", FLAG, "Dynamis wait",
  tip="On = 72 hours between Dynamis runs after you register an hourglass, as on Phoenix (the default). Off = no wait.")
S("fast_travel", "rules", "Travel", SWITCH, "Fast travel", keys=("main.HOMEPOINT_TELEPORT", "main.ENABLE_SURVIVAL_GUIDE"),
  command="set_fast_travel",
  tip="Home Point and Survival Guide teleports (touch one once, then teleport to it for a fee). "
      "Off = classic travel: walk, chocobos, airships and Teleport spells.")
S("main.JEUNO_OP_WARP", "rules", "Travel", FLAG, "Outpost warp NPC in Jeuno",
  tip="An Outpost Warper stands by Home Point #1 in Lower Jeuno and sends you to any outpost whose supplies you "
      "delivered for your nation, for the same fee as your nation's own outpost teleporters (gil only). Off = the era "
      "(the default): no such NPC. (Akiraheaven, as on HorizonXI)")
S("map.BASE_SPEED", "rules", "Travel", NUMBER, "Run speed", step=5, tip="40 = the era (Aht Urhgan), as on Phoenix. 50 = today's retail.")
S("map.MOUNT_SPEED", "rules", "Travel", NUMBER, "Mount speed", step=5, tip="Chocobos and other mounts. 80 = retail.")
S("main.MOUNTS", "rules", "Travel", FLAG, "Mounts",
  tip="Raptors, tigers, crabs and more, earned in the game (monster and NM drops, battlefields, ranks, missions, "
      "Garrison, festivals, online Tetra Master) and ridden with /mount or the Mounts menu, with the chocobo's rules "
      "(level 20, Chocobo License) and the Chocobo Whistle from Chocobo Raising (one charge a ride). !mounts lists yours. Off = none earned and only chocobos can be ridden. On by default.")
S("main.CHOCOBO_RAISING_PACE", "rules", "Travel", NUMBER, "Chocobo raising pace", step=1,
  tip="How fast a chocobo you raise at the stables grows. 0 = the era (default): one raising day is one real day, so an "
      "egg is an adult on day 29, about a month. 1 = one Vana'diel week a raising day (7 h 41 min): adult in about 9 days. "
      "2 = one Vana'diel day (58 min): adult in about 28 hours. Mounts are called with the Chocobo Whistle you get from "
      "raising. A chocobo already being raised keeps its age when you change this.")
S("main.ZONE_AUTO_DISMOUNT", "rules", "Travel", FLAG, "Auto-dismount at zone lines",
  tip="Riding a rented chocobo into a town (or anywhere riding isn't allowed): on = you get off and go through, like "
      "retail today. Off = the era: the zone line turns you back until you get off. Your own mounts (raptor, crab...) "
      "ride on into any area that allows riding; into a town the same switch decides. Off by default. (Josh)")
S("main.SNEAK_INVIS_DURATION_MULTIPLIER", "rules", "Travel", RATE, "Sneak and Invisible duration",
  tip="How long Sneak, Invisible and Deodorize last. 1x = the era's (a random 30 seconds to 5 minutes), "
      "2x = twice as long. (Yache)")
S("map.SKILLUP_CHANCE_MULTIPLIER", "rules", "Skills and crafting", RATE, "Combat and magic skills",
  tip="How often combat and magic skills go up. At 10x and more each skill-up is also bigger (10x = three times, 20x = five times).")
S("defense_skillups_always", "rules", "Skills and crafting", SWITCH, "Defensive skill-ups on every hit",
  tip="Parrying, Shield and Guard skill up whenever you are attacked, whether you parried, blocked or guarded or not "
      "(the later game). Off = the era: they only go up when you actually parry, block or guard. (Darkroot)")
S("map.BLUE_LEARN_MULTIPLIER", "rules", "Skills and crafting", RATE, "Learning blue magic",
  tip="How often a Blue Mage learns a spell from a monster it defeats. 1x = retail (about 1 in 3 when your skill is close enough), "
      "2x = about 2 in 3, 3x = nearly every time. Your blue magic skill still has to be close enough to the spell's level.")
S("map.CRAFT_CHANCE_MULTIPLIER", "rules", "Skills and crafting", RATE, "Crafting skill-ups",
  tip="How often crafting skills go up. At 10x and more each skill-up is also bigger (10x = three times, 20x = five times), "
      "like combat skills. (Albe)")
S("map.CRAFT_HQ_CHANCE_MULTIPLIER", "rules", "Skills and crafting", RATE, "High-quality crafts")
S("map.FISHING_SKILL_MULTIPLIER", "rules", "Skills and crafting", RATE, "Fishing skill-ups")
S("main.DIG_SKILL_RATE", "rules", "Skills and crafting", RATE, "Chocobo digging skill",
  tip="How much each find while chocobo digging counts toward your digging skill. 1x = the era (months to reach 100), "
      "2x = twice as fast. There is no daily digging limit on your own world. (delukard)")
S("map.FISHING_MINIGAME", "rules", "Skills and crafting", FLAG, "Fishing minigame",
  tip="On = today's fishing, where you fight the fish on screen. Off = era fishing: the bite line tells you what is on "
      "the hook, then you reel in (confirm) or let it go (cancel). The fishing screen still opens, but there is nothing "
      "to win in it: your skill decides the catch, lost catches and broken lines or rods.")
S("all_crafts", "rules", "Skills and crafting", SWITCH, "Every craft can reach 100",
  tip="Off = only one craft can reach 100, like the retail rule.")
S("main.GUILD_ALL_CONTRACTS", "rules", "Skills and crafting", FLAG, "Guild points from every guild",
  tip="On = every guild's Union Representative takes its daily items, whichever guild you are under contract with, and "
      "each guild has its own daily most. Changing the contract never blocks the rest of the day. Off = the game's own "
      "rule: one contract, and only that guild takes items. (shamwow_guy)")
S("full_bags", "rules", "Comforts", SWITCH, "Full bags from the start",
  tip="Inventory, Mog Safe, Mog Satchel, Mog Sack, Mog Case and every Mog Wardrobe open at 80. Off = the classic way: "
      "30 slots, and the Gobbiebag quests (and Phoenix's wardrobe rewards) add space, and Mog Wardrobe 8 is open at 80 "
      "for costumes, event gear and beta gifts only. Bags never shrink. Steel and Silver characters always earn their "
      "bags the classic way.")
S("modern_stacks", "rules", "Comforts", SWITCH, "Modern item stacks",
  tip="Items stack as in today's game (sheepskin, goblin helms and the like to 12, and some to 99). "
      "Off = the era: most of those don't stack at all.",
  note="Before switching this off, empty or split your stacks of those items.")
# (XITrove M3) off by default. The switch is a wish: main.XITROVE_ENABLED is written true only when the safety check of
# that PLAY passes (launcher_trove.start_gate); it is not part of rate profiles or presets.
S("xitrove", "rules", "Comforts", SWITCH, "XITrove account storage (test)",
  tip="Storage for 1,000 item stacks, shared by the characters of your account (XITrove add-on, /trove). Checked at "
      "every PLAY; when a check fails it stays off for that session and the log says why. Off = nothing is deleted: "
      "stored items wait until it is on again.",
  note="Use it on ONE PC per character. With \"play on another PC\", switch it on only on the PC that keeps the items.")
S("short_quest_waits", "rules", "Comforts", SWITCH, "Short quest waits",
  tip="Chocobo's Wounds 1 minute between feedings (era: a game day each), Forge Your Destiny 1 hour at the forge "
      "(era: three game days), Aht Urhgan missions about 1 minute between missions (era: a game day or Japanese "
      "midnight), relic weapons at Switchstix under an hour / 2 hours / 1 hour (era: Japanese midnight / 7 days / "
      "84 hours), ENM key items 1 hour (era: 5 days), the Requiem of Sin letter about 1 hour (era: the next conquest "
      "tally). Off = the era waits.")
S("main.NEW_CHARACTER_CUTSCENE", "rules", "Comforts", FLAG, "New-character cutscenes")
# (2026-11-22, suggestions) out of era, so off by default
S("main.CASKET_SHOW_CODE", "rules", "Comforts", FLAG, "Caskets tell you the code",
  tip="A locked treasure casket tells your party its two-digit combination when you touch it; enter it to open. "
      "Off = the era's guessing game.")
S("main.TRADEABLE_DROPS", "rules", "Comforts", FLAG, "Tradeable drops",
  tip="Monster drops that Square Enix later made Rare/Ex come as the item they were before: the same stats and look, "
      "but you can trade, bazaar and sell them. Bounding Boots become Leaping Boots, Empress Hairpin Emperor Hairpin, "
      "Peacock Amulet Peacock Charm, Velocious Belt Speed Belt, Shikaree Ring Archer's Ring, Valis Bow Eurytos Bow, "
      "Retaliators Cross-Counters, Crier's Gaiters Herald's Gaiters. Not for Hardcore or Randomized characters. "
      "Off by default (as before). Needs a server with the 2026-12-01 map update.")
S("main.CONQUEST_OWN_FIRST", "rules", "Comforts", FLAG, "Your nation always 1st",
  tip="Your nation counts as 1st in Conquest wherever the game asks: its shops' 1st-place items, the Conquest "
      "Overseers, Signet. The real tally and who holds each region don't change. Off by default (the era: the tally "
      "decides). (Akiraheaven)")
S("main.GUILD_SHOPS_ALWAYS_OPEN", "rules", "Comforts", FLAG, "Guild shops always open",
  tip="Guild shops have no closing hours and no weekly holiday. On by default. Off = the era: each guild shop keeps "
      "its opening hours. (Dugahst)")
S("main.GUILD_SHOPS_ALWAYS_STOCKED", "rules", "Comforts", FLAG, "Guild shops never run out",
  tip="Everything a guild shop stocks is back to its usual amount whenever you shop there, even right after you bought "
      "it out. Prices stay the game's own. Off = the era: stock refills a little each day.")
S("map.FULL_MERITS", "rules", "Comforts", FLAG, "Full merits",
  tip="Every merit starts at its own maximum, with nothing to spend (switch it off again and you have the merits "
      "you bought). Off = you earn and raise them yourself, within the era's group limits (for example only one "
      "attribute to 5/5, and only a few combat skills to 8/8).")
S("map.MERIT_CAPS_EXPANDED", "rules", "Comforts", FLAG, "Expanded merit caps",
  tip="You still earn every merit point and buy every upgrade, but the limits are the later game's: HP and MP to 15, "
      "every attribute to 15/15, every combat skill to 8/8, and each job's group 2 merits to 5/5 (ten a job). What "
      "an upgrade does stays the era's, merits the era doesn't have stay off, and at level 75 only the first 10 "
      "upgrades of HP and MP count. Iron, Steel and Silver characters always keep the era's limits. Off = the era's "
      "limits. Upgrades you buy above the era's limits are kept if you switch it off again, and come back when you "
      "switch it on. 'Full merits' on overrides this. Takes effect the next time you log in. (Penta, JDHenry86, krazy)")
S("gear_scaling_sync", "rules", "Comforts", SWITCH, "Gear scaling under level sync",
  tip="Gear above your synced or capped level stays on, with its stats scaled down to that level (the later game's "
      "way). Off = the era, as Phoenix: that gear comes off when you sync or enter a capped area. (UnNamedKiller)")
S("mazurka_retail", "rules", "Comforts", SWITCH, "Mazurka wherever retail allows it",
  tip="On = Raptor and Chocobo Mazurka work everywhere they do on retail, dungeons and towers included. "
      "Off = the era module's shorter list of zones, and the launcher leaves the zone files alone (the default). Takes effect at your next PLAY.")
S("dyna_currency_ah", "rules", "Comforts", SWITCH, "Dynamis currency on the auction house",
  tip="Bronzepieces, Whiteshells, Byne Bills and the 100 and 10,000 pieces can be put up on the auction house, "
      "and bought there, as on HorizonXI. The launcher changes one mark in the game's item file when you press PLAY "
      "(switching it off puts the mark back). Off = the era: the game will not let you sell them there. (Torvo)")
S("main.AF_UPGRADE_MIDNIGHT", "rules", "Comforts", FLAG, "Shorter AF and relic armor +1 wait",
  tip="Sagheera in Port Jeuno has your upgraded Artifact or relic armor +1 ready at the next Vana'diel midnight (about "
      "an hour). Off = the era, as on Phoenix (the default): ready after the next weekly conquest tally. (Phenomffxi)")
S("map.AH_ANYWHERE", "rules", "Comforts", FLAG, "Auction house from anywhere",
  tip="For the ahgo add-on (OPTIONS > Addons): its /ah command opens the auction house wherever you stand, and with "
      "this on you can bid and sell there from any area. Off = the era: the auction house only answers in areas "
      "that have one, so /ah works in the cities and nowhere else. (Velderen)")
S("main.LAND_KINGS_TIMED", "rules", "Comforts", FLAG, "Land kings on a timer",
  tip="Fafnir, Adamantoise and Behemoth. Off = as it has been here: you call one at its ??? with the item "
      "(Honey Wine, Blue Pondweed, Beastly Shank). On = the era: the ??? is gone, a king appears by itself 21 to 24 "
      "hours after the last one fell, and from the fourth kill in a row Nidhogg, Aspidochelone or King Behemoth "
      "can come in its place. The hours count while the servers are off too. (sparkiie)")
S("main.NM_TIMER_MODE", "rules", "Comforts", NUMBER, "Timed NMs between sessions", step=1,
  tip="What happens to timed NMs (Argus, Leech King and the like) while your servers are off. "
      "0 = the game's own: every start rolls fresh timers, so short sessions can miss them. 1 = paused (default): a "
      "timer stops while the servers are off and goes on where it was. 2 = real time: timers keep running while "
      "they're off, so one that came due while you were away is up soon after you start. Lottery NMs follow the "
      "lottery settings instead, and the land kings their own switch. Monsters that grow into an NM when left "
      "alone (Voluptuous Vilma, Father Frost, Taisaijin, the Leshys) keep their count the same way. "
      "(Trinity, Akiraheaven, VRTRA, Art-Machine)")
S("main.EPHEMERAL_MOOGLES", "rules", "Comforts", FLAG, "Ephemeral Moogles",
  tip="The crafting guilds' Ephemeral Moogles (from Seekers of Adoulin) are there and keep your crystals for you. "
      "On by default. (Gilder, stanky kong)")
S("main.ANCESTRY_MOOGLES", "rules", "Comforts", FLAG, "Ancestry Moogles",
  tip="The Ancestry Moogles in Port San d'Oria, Port Bastok and Windurst Walls (from Seekers of Adoulin) change your "
      "race, face, hair and size, free and as often as you like. On for a new install. (Yenkei)")
S("main.TREASURE_WAIT_MULTIPLIER", "rules", "Comforts", RATE, "Chest and coffer wait", step=0.25,
  tip="After a treasure chest or coffer is opened, the next one in that area is an illusion (no loot) for 15 to 60 "
      "minutes. 1x = the era, 0.5x = half as long, 0 = every chest and coffer gives its loot. (Rysan, Frost)")
S("map.MAX_MERIT_POINTS", "rules", "Comforts", NUMBER, "Merit points you can hold", step=5,
  tip="30 = the default here (the earliest era held 10). Up to 99.")

# ---------------------------------------------------------------- Rules > Tetra Master (2026-11-21)
S("main.TM_CARD_DROP_RATE", "rules", "Tetra Master", RATE, "Cards from monsters",
  tip="How often monsters and notorious monsters drop their Tetra Master card. 1x = about 1 in 50 kills for a common "
      "card, 0x = no cards from monsters.")
S("main.TM_CASKET_CARD_RATE", "rules", "Tetra Master", RATE, "Cards from caskets",
  tip="How often a treasure casket holds a Tetra Master card. 1x = about 1 in 7 caskets, 0x = none.")
S("main.TM_GIL_RATE", "rules", "Tetra Master", RATE, "Gil for a win",
  tip="Gil for beating the computer. 1x = 100 / 300 / 800 gil on Easy / Normal / Hard (double for a perfect game).")
S("main.TM_PRICE_RATE", "rules", "Tetra Master", RATE, "Card prices",
  tip="What card traders like Luto Mewrilah charge. 1x = 150 to about 1,100 gil a card.")

# ---------------------------------------------------------------- Rules > Squad: rules for the whole squad
# (2026-11-21, Hurami: moved from the Squad page's top line to the Rules page, in a Squad section)
S("squad_call_cooldown", "rules", "Squad", COUNT, "Call timer (min)", lo=0, hi=30, step=1,
  tip="Minutes before a squad mate can be called again. 0-30.")
S("spell_scrolls", "rules", "Squad", SWITCH, "Spells from scrolls",
  tip="Spells of level 18 and up must be bought and given to your squad once (trade the scroll to a mate, or "
      "!squad give). Blue magic from 18 is learned from monsters you defeat with a squad Blue Mage out. "
      "Below 18 everything stays automatic. Always on for Randomized characters.")
# (2026-12-13, the owner) what the squad may wear is ONE choice of three: it was two switches on two pages (Squad gets all
# gear; Squad bags, level 3) and nothing named the state with both off. The tab's squad_gear shows and sets their two values
# (launcher_pages.squad_gear_var), so rates.json and the server read the same keys as before. Squad bags
# (squad-bags-levels-plan-2026-12-03.md) is for the whole world and counts only together with XITrove.
S("squad_gear", "rules", "Squad", CHOICE, "Squad gear", keys=("squad_all_gear", "xitrove_squad_bags"),
  options=(("all", "All gear"), ("given", "Gear you give"), ("bags", "Squad bags")),
  tip="What your squad mates can wear. All gear: anything their job and level allow, nothing to trade first. Gear you "
      "give: trade a piece once (or !squad give) and it is unlocked for the whole squad, for good. Squad bags: every mate "
      "has its own bag and wears, eats, drinks, shoots and uses ONLY what is in it; put things in by trading them to that "
      "mate, or with its Bag button in the Squads menu. Going back keeps the bags and what is in them, and the old outfits "
      "come back. Not for hardcore: while an Iron, Steel or Silver character is in the world, All gear counts as Gear you "
      "give.",
  note="Squad bags is a preview, not finished: gear that is not in a mate's bag comes off. It switches on XITrove too.")
S("squad_keep_gear", "rules", "Squad", SWITCH, "Keep gear you give",
  tip="Trading a piece to a mate (or !squad give) unlocks it for the whole squad and you keep yours. "
      "Off = the squad takes the piece (one-of-a-kind gear is always kept). Not for hardcore: while an Iron, Steel or "
      "Silver character is in the world this counts as off, and a piece you give is the squad's for good.")
S("main.SQUAD_MATES_RAISABLE", "rules", "Squad", FLAG, "Fallen mates can be Raised",
  tip="A squad mate that falls stays where it fell for 5 minutes; Raise, Raise II, Raise III or Arise brings it back. "
      "Off = it is sent home at once. On by default. (Meli)")
S("training_dummies", "rules", "Squad", SWITCH, "Training dummies",
  tip="For testing: !sandbox puts dummies of level 1 to 99 in Rolanberry Fields that never die and never attack. "
      "Off for a new install; on = the dummies are there.")

# ---------------------------------------------------------------- Rules > Party buffs (2026-11-23)
BUFF_RANGE_WARNING = ("Extended keeps the old party-wide reach: buffs land on every party member and squad mate at any distance. "
                      "Some add-ons that move your party automatically (positioning, songs, rolls, healer placement) may not "
                      "work with Retail, and that is the reason to pick Extended. Retail is recommended.")
BUFF_RANGE_NOTE = ("Retail: a buff lands only on mates standing inside the effect's radius, like real players, so positioning "
                   "matters. Extended: it lands on everyone in the party, wherever they stand, so placement has no effect.")
# (2026-12-14, the owner; Discord tealeah) one switch per perk; it was one choice for all of them (Squadmate comforts / Normal
# rules). launcher_core.SQUAD_PERK_KEYS
SQUAD_PERKS_SECTION = "Squad perks"
SQUAD_PERKS_ALL = "All of them at once"
for _name, _label, _tip in (
        ("supplies", "Free supplies", "Food, medicine, juices, ammunition, ninja tools and cards cost your squad mates nothing. Off = they "
         "need their own. With Squad bags they always use what is in their bag."),
        ("spells", "Share learned spells", "A spell your squad learned from a scroll is known by every squad mate whose job and level "
         "can cast it, and a Blue Mage learns for the whole squad. Off = they know what a bot player of their jobs and levels knows."),
        ("maxSkills", "Skills at maximum", "Combat and magic skills are always at the cap for their level. Off = they skill up as they fight."),
        ("keepLevel", "Never lose a level", "When a squad mate falls it can lose experience, but never a level. Off = it can lose a level, "
         "as you can."),
        ("callBack", "Call back after a fall", "A squad mate that fell comes back when you call it. Off = a Raise brings it back, or it "
         "returns to its Home Point and waits there, as bot players do."),
        ("fastRest", "Fast resting", "They get HP and MP back faster while they rest. Off = they rest as slowly as a player."),
        ("noShare", "No share of gil and drops", "They take no part of the gil or the treasure. Off = they keep their share of the gil, "
         "and take drops they need if Bots pass all loot (World > Bot players) is off too. With Squad bags they never sell or throw "
         "anything away: empty their bags yourself."),
        ("ownerMerits", "Your merits replace theirs", "Squad mates fight with your merits while they are in your area. Their own are kept but do "
         "not count. Off = each uses its own: set them with Recruits' merits on the Squad page."),
        ("ownerProgress", "Share your progress", "Your limit breaks, your weapon skills from quests and the jobs you unlocked count for them too. "
         "Off = they have only their own."),
        ("jobAnywhere", "Change jobs anywhere", "They can change jobs wherever you are. Off = a change waits until they are in a town."),
        ("levelLimit", "Never above your level", "A squad mate with a higher level plays at yours. Off = it plays at its own level."),
        ("noAfflictor", "No Curse in Beadeaux", "The Afflictors in Beadeaux do not curse your squad mates. Off = they are cursed as you are.")):
    S("squad_perk_" + _name, "rules", SQUAD_PERKS_SECTION, SWITCH, _label, tip=_tip + " From the next PLAY.")
# (2026-12-11, Hurami: "aggro off by default and the slider will turn it on") SprinklesAK's perk "Monsters don't notice it"
S("squad_aggro", "rules", "Squad", SWITCH, "Monsters notice squad mates",
  tip="For squad mates that come as characters of their own (Squadmates New). Off (the default) = monsters never start "
      "a fight with your squad mates on their own, as with the classic squad; once a fight is on they take part as "
      "always. On = monsters notice them by sight, sound and magic like any player, so a puller has to mind what it "
      "walks past. For the whole world; from the next PLAY.")
S("buff_range", "rules", "Party buffs", CHOICE, "Buff range",
  options=(("retail", "Retail (recommended)"), ("extended", "Extended")),
  tip="Retail: trusts, squad mates and pets are covered by party buffs (Protectra, Curaga, songs, rolls, Warcry) only inside "
      "the effect's radius, like real players, and cast at the normal spell range. Gambits and Squads Revamped movement is "
      "designed for Retail range. Extended is supported for buffs only; positioning is not tuned for it."
      "\n\n" + BUFF_RANGE_WARNING + "\n\n" + BUFF_RANGE_NOTE)

# ---------------------------------------------------------------- Era: the dev PC only (players are locked to the era values)
S("main.MAX_LEVEL", "era", "Era", NUMBER, "Level cap", dev=True, step=1)
S("era_exp", "era", "Era", SWITCH, "Aht Urhgan-era experience tables", dev=True,
  tip="Kill exp and the per-monster cap. Keep 'From monsters' at 1 with this on.")
S("main.RESTRICT_CONTENT", "era", "Era", FLAG, "Hide switched-off content", dev=True)
S("main.HALLOWEEN_2005", "era", "Era", FLAG, "Harvest Festival", dev=True, tip="Oct 20 - Nov 1.")
S("main.ENABLE_WOTG", "era", "Later expansions", FLAG, "Wings of the Goddess", dev=True)
S("main.ENABLE_ACP", "era", "Later expansions", FLAG, "A Crystalline Prophecy", dev=True)
S("main.ENABLE_AMK", "era", "Later expansions", FLAG, "A Moogle Kupo d'Etat", dev=True)
S("main.ENABLE_ASA", "era", "Later expansions", FLAG, "A Shantotto Ascension", dev=True)
S("main.ENABLE_ABYSSEA", "era", "Later expansions", FLAG, "Abyssea", dev=True)
S("main.ENABLE_SOA", "era", "Later expansions", FLAG, "Seekers of Adoulin", dev=True)
S("main.ENABLE_ROV", "era", "Later expansions", FLAG, "Rhapsodies of Vana'diel", dev=True)
S("main.ENABLE_TVR", "era", "Later expansions", FLAG, "Voracious Resurgence", dev=True)
S("main.ENABLE_VOIDWATCH", "era", "Out-of-era content", FLAG, "Voidwatch NPCs", dev=True)
S("main.ENABLE_TRUST_QUESTS", "era", "Out-of-era content", FLAG, "Trust quest NPCs", dev=True)
S("main.ENABLE_DAILY_TALLY", "era", "Out-of-era content", FLAG, "Gobbie Mystery Box", dev=True)
S("weddings", "era", "Out-of-era content", SWITCH, "Weddings", dev=True,
  tip="The 2009 wedding service: Wedding Masters in the three palaces, marriage certificates, Matrimony rings and the "
      "wedding shops. On for players too (they never see this switch). Applied at server start.")
S("main.ROE_EXP_RATE", "era", "Out-of-era content", RATE, "RoE experience", dev=True,
  tip="Experience from Records of Eminence.")
S("map.CAPACITY_RATE", "era", "Out-of-era content", RATE, "Capacity points", dev=True)
S("main.SPARKS_RATE", "era", "Out-of-era content", RATE, "RoE sparks", dev=True, tip="Sparks from Records of Eminence.")

# which sections sit in which column of a page, left to right
LAYOUT = {
    "world": (("Town crowds", "Field parties"), ("Bot players", "Auction house", "Conquest"), ("AI chat", "Seasonal events")),
    "rules": (("Experience and fame", "Notorious monsters", "Battle", "Damage"), ("Loot and gil", "Travel", "Squad", "Squad perks", "Expansions"),
              ("Skills and crafting", "Comforts", "Tetra Master", "Party buffs")),
    "squad": (("Squad rules",),),
    "era": (("Era",), ("Later expansions",), ("Out-of-era content",)),
}

# keys collect() returns that are not settings a person picks
INTERNAL = {"bots_head_start_done", "claim_shield", "defaults_version", "training_dummies_explicit"}


def covered_keys():
    """Every rates.json key that has a place on the new pages (a line above, or a section's own switch)."""
    keys = set(MASTERS.values())
    for entry in SETTINGS:
        keys.update(entry["keys"])
    return keys


def missing_keys(rates):
    """Keys of a collected set of rates that the new pages do not show (should be empty)."""
    return sorted(set(rates) - covered_keys() - INTERNAL)


def section_entries(page, section, player=False, preview=()):
    """preview: the names of unreleased options this install may show anyway (config.json "preview")."""
    return [e for e in SETTINGS if e["page"] == page and e["section"] == section
            and not (player and e["dev"] and e.get("preview") not in preview)]


def sections(page, player=False, preview=()):
    """The page's columns, each a list of (section title, entries); sections with nothing to show are left out,
    except those that are only a switch beside the title."""
    columns = []
    for names in LAYOUT[page]:
        column = []
        for name in names:
            entries = section_entries(page, name, player, preview)
            if entries or name in MASTERS:
                column.append((name, entries))
        columns.append(column)
    return columns


def preset_now(core, rates, names, player=False):
    """Which of the named rate presets the rates match exactly (the first one), or None.
    player: a player install keeps the hidden options at their era values (core.lock_player_rates), so its rates are
    compared with the preset after the same lock. (2026-11-22, EyalRA: Relaxed solo and Fast were never shown as
    SELECTED there, and counted as "your own rates", because both presets set hidden options.)"""
    for name in names:
        want = core.apply_preset(rates, name)
        if (core.lock_player_rates(want) if player else want) == rates:
            return name
    return None
