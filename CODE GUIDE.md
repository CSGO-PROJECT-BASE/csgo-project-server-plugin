# CS:GO Project server plugin: code guide

SourceMod plugins for the match servers. The match plugin is a changed version of get5. Next to it are two small ones: Honour Duels and Ghost Hunt.

Every file also says at the top what it does, and the bigger functions have a note above them. Three words in capitals have a fixed meaning in the code:

- **UNFINISHED** - not done. The code is commented out, and the note says what is missing.
- **NOT CONNECTED** - it works, but nothing in this release uses it. Most of it was called by our staff screens, which are not in here.
- **NOT USED** - old code that was replaced, kept because a test or another file still mentions it.

Dates in the notes are the day something was made or changed. "Review" means a second person read the change.

Some notes mention a file that is not in this release: our own plans (names in capitals that end in .md) and the scripts for our own servers. You don't need them.

## How it is built up

- **`csgo-project/addons/sourcemod/scripting/csgo_project.sp`** starts everything and holds the shared values. The pieces are in the folder csgo_project beside it, one file for each subject.
- A match goes through states: warm-up, ready, knife round, live, half time, over time, after the match. `csgo-project/addons/sourcemod/scripting/csgo_project/live.sp` and `csgo-project/addons/sourcemod/scripting/csgo_project/readyup.sp` move it on.
- The host tells the server which match to play, and gets the result back. Results are kept on disk until the host has them (resultqueue.sp).
- **`honour duels`** and **`ghost hunt`** are plugins of their own with their own read-me.
- **`tools`** are small programs for the machine the servers run on.

## Where to change common things

| You want to | Go to |
| --- | --- |
| Any setting | `SETTINGS.md` lists every one with its normal value |
| Rounds, money and over time | `csgo-project/cfg/csgo_project/live.cfg` and `csgo-project/cfg/csgo_project/live_wingman.cfg` |
| Who is a moderator | `csgo-project/addons/sourcemod/configs/csgo_project/moderators.cfg` |
| Pauses | pausing.sp |
| Leaving and coming back | leaves.sp |
| Team damage | teamharm.sp |
| Chat, names and ranks in chat | names_chat.sp |
| Deathmatch and its free guns | deathmatch.sp and deathmatch_buymenu.sp |
| The fun modes | funmodes.sp |
| A new command | admincommands.sp, and register it in csgo_project.sp |

Files without a folder in this table are in `csgo-project/addons/sourcemod/scripting/csgo_project`.

After a change, double-click `Compile.cmd`. SourceMod has to be beside it.

## Every file

Pictures, fonts, other people's code and generated word lists are left out.

### The top folder

| File | What it does |
| --- | --- |
| Compile.cmd | Compiles the match plugin only, sends nothing. Writes compile-log.txt. |
| SETTINGS.md | Every setting and command of the plugin. |

### csgo-project/addons/sourcemod/configs

| File | What it does |
| --- | --- |
| admins.cfg | Who is an admin on the servers. |

### csgo-project/addons/sourcemod/configs/csgo_project

| File | What it does |
| --- | --- |
| donators.cfg | Supporters added by hand (the file keeps its old name). |
| drop_collections.cfg | Not read since. Which skin collections could drop. |
| drop_exclusions.cfg | Not read since. Items that never drop. |
| example_league_match.cfg | The same for a team match, now the Major. |
| example_match.cfg | An example of the 5v5 match the host sends. |
| example_wingman_match.cfg | The same for Wingman. |
| moderators.cfg | Moderators who may always join. |
| price_sheet.tsv | Not read since. Item prices. |
| skin_collections.tsv | Which skin is in which collection. |
| supporters.cfg | Supporter+ members added by hand (old name again). |

### csgo-project/addons/sourcemod/gamedata/core.games/custom

| File | What it does |
| --- | --- |
| csgo-project-gentlist.txt | Helps SourceMod find the game's list of objects. It stopped random server crashes. |

### csgo-project/addons/sourcemod/scripting

| File | What it does |
| --- | --- |
| csgo_project.sp | The main file. The version number, all shared settings and state, the list of every other file, start up, map start and end, the match state changes, and most chat and admin commands being registered. |

### csgo-project/addons/sourcemod/scripting/csgo_project

| File | What it does |
| --- | --- |
| abandon.sp | The reconnect clock of a player who left. When it runs out they are out of the match and the host is told. |
| admincommands.sp | Admin commands: load, make or end a match, add or remove players, status for the host, and the !csgoproject help menu. |
| afk.sp | Away from keyboard: a warning, then the round does not count for drops, then out of the match. |
| backups.sp | Round backups: !stop when both teams ask, and admins loading one. Clears old ones after a match. |
| badreg.sp | !badreg: a player marks a shot that should have hit, and everything about that moment is written down. Also holds the settings for stalllog.sp. |
| casual.sp | A casual server: full money, side swaps, !rtv map vote, counts for nothing. No server uses it now. |
| chatlog.sp | Sends chat lines to the host in small batches, kept 7 days, so a chat report has proof. |
| chatsafe.sp | Cleans player text so it cannot fake colours, second lines or patterns in chat. Pure code. |
| coach.sp | !coach before the match, and remembering who coaches which team so a coach who rejoins is put back. |
| coachrule.sp | The pure rule: a coach may only coach their own team's side. |
| coachview.sp | A coach only sees their own living players, in first person, checked every tick. |
| coinflip.sp | Wingman's coin flip for sides instead of a knife round. |
| communityban.sp | A ban made in the admin launcher kicks the player here straight away and keeps them out. csgop_communityban. |
| coordinator.sp | Tells the host "the server is ready" and "the match failed to start". |
| damagereport.sp | Who did how much damage to whom, in chat and console at the end of each round. |
| deathmatch.sp | The deathmatch server: switches itself on, puts players on a team, map vote at the end, refuses matches. |
| deathmatch_buymenu.sp | Buying anywhere for free, and spawning with your last picked guns. |
| deathmatch_lend.sp | Lends the deathmatch server out for one match and brings it back. csgop_dm_lend, csgop_dm_return. |
| demos.sp | The server's own recording of every match: start, stop, file name, and suspects' names in it. |
| eloresults.sp | Builds the map result and the series result, and shows the rating and placement lines from the answer. |
| emptymatch.sp | When everybody has gone: the win for the team that stayed longest, or back to warm-up. |
| funmodes.sp | The plugin's half of Thursday fun modes: counts for nothing, refuses matches, picks the next map. |
| gamemode.sp | The rules that change with the mode, 5v5 or Wingman: rounds to win, half length, overtime, overtime money, which settings file. |
| http.sp | HTTP through SteamWorks, and the text escaping for the JSON that is sent. |
| kniferound.sp | The knife round, and the winning captain picking a side: !stay, !swap, !ct, !t. |
| lastround.sp | Leaving in the last round while dead, when your team loses, is not leaving early. Others still gone at the end are reported. |
| leaves.sp | Only reports how a player left (kicked, timed out, left) for the owner's numbers. |
| live.sp | Going live, the score, half time, overtime, player stats, the end of a map and the end of a series. |
| mapchange.sp | Moves the server to the match map and refuses any other map change while a match is loaded. |
| matchconfig.sp | Reads the match the host sends (from a file or a web address): teams, players, maps, mode. |
| names.sp | Every match player has their launcher name, put back if the game changes it. |
| names_chat.sp | The rank in its colour in front of chat lines, and hiding repeated "changed name" lines. |
| names_rename.sp | A launcher name change made during a match reaches the match. csgop_setname, from the host only. |
| pausing.sp | Tactical timeouts and technical pauses, their limits, and waiting for freeze time before the clock runs. !pause, !tac, !tech, !unpause. |
| playerjoinleave.sp | Players joining and leaving, and the plugin's one place for chat, key presses and settings changes. It passes each on to the feature that wants it. |
| playerreports.sp | !report in game: finds the player, sends the report, tells the reporter when staff have it. |
| queuerule.sp | Pure rules for the less important waiting messages: when they may be saved and sent. |
| readyup.sp | The connect countdown, automatic ready for matchmaking, !ready and !unready, and what happens when a match cannot start. |
| recordingnames.sp | Sends the player list again after each join, so every player's own recording has all names for clips. |
| reporting.sp | Turns every match event into a message to the host, and gives the same signal to other plugins. |
| resultqueue.sp | Keeps results, drop reports, player reports and some others on disk and sends each again until the host has it. Read its notes before any change. |
| rewards.sp | Drop settings and the drop commands being registered. Explains the old and new membership names. |
| rewards_admin.sp | Admin drop commands: csgop_givedrops, csgop_reload_rewards, csgop_rewards_test, csgop_colortest. |
| rewards_display.sp | How a drop looks in chat: wear, rarity colour, price, and the message to all for a rare one. |
| rewards_grant.sp | Who played enough rounds to earn drops, and the key that stops a match paying twice. |
| rewards_roles.sp | Looks up a player's membership when they join, and !drops. |
| rewards_send.sp | Tells the host who earned drops and shows its answer. The host picks and gives the items. |
| roundevents.sp | The game's round start, round end, side swap, match over and spawn, passed on to each feature. |
| seriesstate.sp | Clears everything about a match when it is over, and keeps the small file that lets a series carry on after a restart. |
| serverguard.sp | Blocks lag and crash tricks: gun dropping in warm-up, too many objects, chat, team, radio, settings and name spam. Also no spawn protection in warm-up. |
| servername.sp | Sets the server's name in our own format with the mode and match id. |
| stalllog.sp | Writes down every moment the server was too slow. |
| startrule.sp | The pure rule for when the connect time runs out: wait longer or fail, and the short reason sent to the host. |
| steamconfirm.sp | A player Steam has not confirmed is told to rejoin instead of being stuck and kicked. |
| surrender.sp | !surrender (the whole team has to agree) and !ffw, the win when the other team has gone. |
| team_league_branding.sp | Team names on the scoreboard, and team logos and locked clan tags in team matches (now the Major). |
| teamharm.sp | Adds up team kills and team damage and removes a player who passes the limit. |
| teamlock.sp | Nobody changes side or goes to spectate once a match has started. Also the admin hold: csgop_holdspec and csgop_releasespec. |
| util.sp | Small helpers: chat messages with our name in front, Steam ID changes, finding players, timers, safe text for messages to the host, reading a Steam ID list file. |
| veto.sp | Captains ban maps in turn. Only for matches made by hand: the host sends matches with the veto skipped. !ban. |
| warmup.sp | Sets the warm-up up, keeps money full and takes grenades away. |
| whitelist.sp | Who may be on the server, who is moderator, captain or player, which real side each team is on, and putting players on their team. |

### csgo-project/addons/sourcemod/scripting/include

| File | What it does |
| --- | --- |
| csgo_project.inc | The shared names (match states, teams, tiers) and the signals other plugins can listen to. |
| SteamWorks.inc | Other people's file: lets the plugin send and receive web requests. |

### csgo-project/cfg

| File | What it does |
| --- | --- |
| gamemode_competitive2v2_server.cfg | The same for Wingman. |
| gamemode_competitive_server.cfg | What a 5v5 match server runs on every map load, bot level 3 included. |
| gamemode_deathmatch_server.cfg | The same for the deathmatch server, bot level 2. |

### csgo-project/cfg/csgo_project

| File | What it does |
| --- | --- |
| knife.cfg | Game settings for the knife round: no guns, no money, no bomb. |
| live.cfg | Game settings for a live 5v5 match: rounds, money, overtime. |
| live_wingman.cfg | The same for a live Wingman match. |
| warmup.cfg | Game settings for the 5v5 warm-up. |
| warmup_wingman.cfg | The same for Wingman. |

### ghost hunt

| File | What it does |
| --- | --- |
| READ ME - Ghost Hunt.txt | How to put the mode on a server. |

### ghost hunt/csgo/addons/sourcemod/configs/csgo_project

| File | What it does |
| --- | --- |
| ghosthunt_maps.txt | The maps the mode runs on. |

### ghost hunt/csgo/addons/sourcemod/scripting

| File | What it does |
| --- | --- |
| csgo_project_ghosthunt.sp | The main file: version, settings, shared state, start up, and passing the game's events on. |

### ghost hunt/csgo/addons/sourcemod/scripting/ghosthunt

| File | What it does |
| --- | --- |
| afk.sp | A round a player was away in does not count. |
| drops.sp | Drop settings and shared lists for this mode. |
| drops_admin.sp | Admin drop commands. |
| drops_grant.sp | Who played enough rounds, and telling the host at the end. |
| drops_roles.sp | Membership look-up and !drops. |
| drops_send.sp | Keeps each drop report on disk and sends it until the host has it, then shows the answer. |
| ghosts.sp | What makes a ghost: fast, see-through, knife only, silent steps, sounds. |
| hunters.sp | Hunters' endless ammo, and campers getting haunted. |
| infection.sp | A dead hunter becomes a ghost, ghosts come back, the round ends with no hunters left. |
| lanterns.sp | The soul lanterns on the map. |
| look.sp | The dark Halloween light, colour and fog. |
| mainplugin.sp | Switches the match plugin off on Ghost Hunt maps and back on. |
| maplist.sp | Reads the Ghost Hunt map list and says if the mode is on. |
| mapvote.sp | The vote for the next map. |
| reveal.sp | Ghost outlines through walls, and who shows on the radar. |
| rounds.sp | Round start, freeze time, round end, score and the end of the match. |
| rules.sp | The server settings the mode changes, put back when the map ends. |
| spawning.sp | Random spawn spots around the map. |
| teams.sp | Who starts as a ghost, and moving players between the sides. |
| testing.sp | Admin test commands. |
| weapons.sp | Damage, and which weapons can be carried, bought and dropped. |

### ghost hunt/csgo/addons/sourcemod/scripting/include

| File | What it does |
| --- | --- |
| SteamWorks.inc | Other people's file: web requests. |

### honour duels

| File | What it does |
| --- | --- |
| Compile the plugin.bat | Compiles this plugin only. |
| Get the honour duel maps.bat | Fetches the maps. |
| READ ME - Honour Duels.txt | How the mode works and is set up. |

### honour duels/csgo/addons/sourcemod/scripting

| File | What it does |
| --- | --- |
| honour_duels.sp | The main file: version, settings, shared state, round rules, server name. |

### honour duels/csgo/addons/sourcemod/scripting/honour_duels

| File | What it does |
| --- | --- |
| arenas.sp | Finds the arenas on the map and picks a free one. |
| endofduel.sp | Ends, cancels or clears a duel. |
| equipment.sp | The guns and armour, no helmet, no grenades. |
| hostcommands.sp | The host's commands: hd_pair, hd_cancel, hd_status. |
| otherplugins.sp | Switches the match plugin and Ghost Hunt off while duels run. |
| players.sp | Joining, being put in your duel, leaving, and losing by not coming back. |
| rounds.sp | One round of a duel: countdown, spawn, freeze, kills. |

### honour duels/csgo/cfg

| File | What it does |
| --- | --- |
| gamemode_competitive_server.cfg | What a 5v5 match server runs on every map load, bot level 3 included. |

### tools

| File | What it does |
| --- | --- |
| cs_watch_anon.py | Makes a copy of a recording in which nobody can be recognised, for Case Watch. |
| demo-share.py | The service that lets the admin launcher download recordings from the box. |
