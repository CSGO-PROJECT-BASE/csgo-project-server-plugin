# Settings and commands

Made from the code. Settings go in the server settings files in `csgo-project/cfg`.

## Settings

| Setting | Starts as | What it does |
|---|---|---|
| `csgop_abandon_timeout` | `300` | Seconds a mid-match disconnected player has to reconnect before being banned for the rest of the match (with maximum Elo loss). Cumulative per player; the clock never resets on rejoin. |
| `csgop_afk_seconds` | `40` | Seconds alive with no key or mouse input before a player in a live match is marked AFK. 0 turns AFK handling off. |
| `csgop_afk_strikes_to_remove` | `3` | AFK marks in one match that get a player removed from it. 0 means warn only, never remove. |
| `csgop_afk_warn_seconds` | `25` | Seconds alive with no input before the player is warned that they are about to be marked AFK. |
| `csgop_auto_ready_seconds` | `60` | Matchmaking matches only: seconds a team player can be on the server before they are readied automatically (0 = off). When the connect countdown ends with everyone connected, the match starts instead of failing. |
| `csgop_backup_system_enabled` | `1` | If 1, the engine writes a round backup file every round (needed by !stop and csgop_loadbackup). Set 0 to remove the per-round disk write if it causes round-start lag spikes. |
| `csgop_badreg_enable` | `1` | If 1, players can mark a bad hit registration with sm_badreg (!badreg / .badreg, bind F8 sm_badreg). |
| `csgop_block_map_change_in_match` | `1` | If 1, a map change the plugin did not ask for is refused while a match is loaded (stops the engine loading the map a second time when the first player joins). |
| `csgop_casual` | `0` | 1 = this is a casual server: no warmup, endless rounds, full buy every round, sides swap every csgop_casual_swap_rounds rounds, map changes by !rtv, and no match, Elo, drops or missions. Set it in the casual server's own server.cfg; match servers leave it at 0. |
| `csgop_casual_maps` | `de_mirage,de_inferno,de_nuke,de_overpass,de_ancient,de_anubis,de_vertigo,de_dust2,de_train,de_cache` | Casual server: the maps the !rtv vote picks from (comma separated). Maps the server does not have are left out. |
| `csgop_casual_money` | `16000` | Casual server: money every player has at the start of every round. |
| `csgop_casual_rtv_delay` | `60` | Casual server: seconds after a map loads before !rtv is accepted. |
| `csgop_casual_rtv_ratio` | `0.60` | Casual server: share of the players on the server who must type !rtv before the map vote opens. |
| `csgop_casual_swap_rounds` | `15` | Casual server: the teams swap sides after every this many rounds. |
| `csgop_casual_vote_time` | `20` | Casual server: seconds the map vote stays open. |
| `csgop_chat_log` | `1` | Send players' chat lines to the host so staff can read them on abusive chat reports (kept 7 days). 0 = off. |
| `csgop_check_auths` | `1` | If 1, players not on the match whitelist (from the matchmaking database) are kicked. |
| `csgop_damage_report_enabled` | `1` | If 1, per-enemy damage report lines are printed at the end of every round. |
| `csgop_demo_folder` | `demos` | Folder under the csgo directory that GOTV match demos are written to. Created if missing. Empty = the csgo directory itself. |
| `csgop_demo_name_format` | `{MAPNAME}_{DATE}_{TIME}` | GOTV demo filename pattern. Supports {MAPNAME}, {DATE} (YYYY-MM-DD), {TIME} (HH-MM-SS), {MATCHID}, {MAPNUMBER}. |
| `csgop_dm_auto` | `1` | 1 = when the server runs the game's deathmatch mode (game_type 1, game_mode 2) it is the deathmatch warm up server: 10 minute games, map vote at the end, no matches. 0 = leave deathmatch alone. |
| `csgop_dm_bots` | `6` | Deathmatch server: bots fill the server up to this many players while it is quiet and leave as real players join. 0 = no bots. |
| `csgop_dm_buy_seconds` | `15` | Deathmatch server: for this many seconds after spawning (and until they first shoot) a gun a player picks from the buy menu goes straight into their hands. After that the pick is saved for their next spawn instead. 0 = guns always go straight into their hands. |
| `csgop_dm_end_delay` | `10` | Deathmatch server: seconds the end of game scoreboard shows before the next map loads. |
| `csgop_dm_ffa` | `1` | Deathmatch server: 1 = free for all (shoot anybody), 0 = team deathmatch. |
| `csgop_dm_maps` | `de_mirage,de_dust2,de_ancient,de_anubis,de_inferno,de_overpass,de_nuke,de_cache,de_train` | Deathmatch server: the maps it plays and votes between (comma separated). Maps the server does not have are left out. |
| `csgop_dm_max_players` | `20` | Deathmatch server: how many players the server shows and lets in. The real number of slots comes from -maxplayers_override in the server's start command, so keep the two the same. |
| `csgop_dm_minutes` | `10` | Deathmatch server: minutes in one game before the map vote and map change. |
| `csgop_dm_vote_at` | `30` | Deathmatch server: the map vote opens when this many seconds of the game are left. |
| `csgop_dm_vote_time` | `20` | Deathmatch server: seconds the map vote stays open. |
| `csgop_drops_api_token` | empty | GAME_API_TOKEN from the DB API's .env on the VPS. |
| `csgop_drops_api_url` | empty | The website's internal DB API, e.g. https://db-api.example.com - where a player's role and !drops come from. Empty = roles only from donators.cfg/supporters.cfg. |
| `csgop_drops_daily_limit` | `40` | The daily limit !drops shows until the website or the host has said what it is. The host counts it. |
| `csgop_force_launcher_names` | `1` | Rename roster players to their launcher username while a match is loaded and keep it that way. |
| `csgop_forfeit_countdown` | `60` | Seconds the !ffw forfeit countdown runs while the opposing team is fully disconnected. |
| `csgop_fun_auto` | `1` | 1 = when the server runs Arms Race, Demolition, Flying Scoutsman or Danger Zone it is a fun modes server (Thursday fun modes day). 0 = never, for testing. |
| `csgop_fun_end_delay` | `15` | Seconds after a fun mode game ends before the next map loads. |
| `csgop_fun_maps_armsrace` | `ar_shoots,ar_baggage,ar_monastery,ar_lunacy,ar_dizzy,de_lake,de_safehouse,de_stmarc` | Maps for Arms Race, picked at random after each game. |
| `csgop_fun_maps_dangerzone` | `dz_blacksite,dz_sirocco,dz_vineyard,dz_ember` | Maps for Danger Zone, picked at random after each game. |
| `csgop_fun_maps_demolition` | `de_lake,de_safehouse,de_stmarc,de_sugarcane,de_bank,de_shortdust` | Maps for Demolition, picked at random after each game. |
| `csgop_fun_maps_flyingscoutsman` | `de_lake,de_safehouse,ar_dizzy,ar_lunacy,ar_shoots` | Maps for Flying Scoutsman, picked at random after each game. |
| `csgop_guard_chat_max` | `6` | Most chat messages one player can send in 3 seconds. 0 turns the limit off. |
| `csgop_guard_edict_limit` | `1800` | When this many entity slots (of 2048) are in use, guns lying on the floor are removed so the server cannot crash. 0 turns it off. |
| `csgop_guard_name_max` | `8` | Most new names one player can pick in 60 seconds before being kicked. 0 turns the limit off. |
| `csgop_guard_netchan_limit_msec` | `100` | Sets net_chan_limit_msec: a client whose packets take more than this many milliseconds of server time is kicked. 0 leaves the server's own setting alone. |
| `csgop_guard_radio_max` | `5` | Most radio, chat wheel and ping commands one player can send in 3 seconds. 0 turns the limit off. |
| `csgop_guard_settings_max` | `40` | Most settings changes (name, clan tag, rate...) one player can send in 10 seconds before being kicked. 0 turns the limit off. |
| `csgop_kick_when_no_match_loaded` | `0` | If 1, non-moderator players are kicked when no match is loaded. |
| `csgop_knife_cfg` | `csgo_project/knife.cfg` | Config executed for the knife round. |
| `csgop_knife_decision_time` | `60.0` | Seconds the winning captain has to decide sides after the knife round before the fallback (stay) is applied. |
| `csgop_league_matchstat` | `League` | Text shown under each team name on the scoreboard in a League match ("" = none). |
| `csgop_live_cfg` | `csgo_project/live.cfg` | Config executed when a competitive (5v5) match goes live (includes regulation + OT rules). |
| `csgop_max_tech_pause_duration` | `0` | Max seconds a technical pause may last before anyone can unpause (0 = unlimited). |
| `csgop_max_tech_pauses` | `1` | Max technical pauses per team for the whole game, halves and overtime included (0 = unlimited). |
| `csgop_max_timeouts_per_half` | `2` | Number of tactical timeouts each team may call per regulation half. |
| `csgop_max_timeouts_per_overtime` | `1` | Number of tactical timeouts each team may call per overtime period (replenished every OT period). |
| `csgop_minimum_ready_time` | `0` | Minimum seconds after match load before ready-up can complete. |
| `csgop_placement_matches` | `10` | Number of placement matches a player must complete. Used as the fallback total when the Elo backend response does not include a placementsRequired field. |
| `csgop_rank_chat_colors` | `1` | Re-send roster players' chat lines with their rank tag drawn in its ladder colour. |
| `csgop_recording_names` | `1` | Send every player list entry again shortly after each player joins, so recordings saved with a blank table list still name every player (1 = on). |
| `csgop_remote_log_header_key` | `Authorization` | Optional HTTP header name sent with remote log POSTs. |
| `csgop_remote_log_header_value` | empty | Optional HTTP header value sent with remote log POSTs. |
| `csgop_remote_log_url` | empty | URL to POST JSON match events to (Elo backend / event sink). Empty = disabled. |
| `csgop_rewards_announce_rarity` | `4` | Minimum skin rarity tier that is announced to the whole server when it drops (0=Consumer 1=Industrial 2=Mil-Spec 3=Restricted 4=Classified/pink 5=Covert/red). Set to 6 to disable server-wide announcements. |
| `csgop_rewards_api_token` | empty | UNUSED: take it out of the cfg. |
| `csgop_rewards_enabled` | `1` | If 1, item drops (cases + keys, donor bonus) are granted after every completed match. |
| `csgop_rewards_min_round_share` | `0.5` | Share of the rounds played a player must have been in the game for to get match drops (0 = no rule). |
| `csgop_rewards_on_forfeit` | `0` | When a match ends by forfeit/surrender the winners always get their drops. 1 = the losing team gets its loss drops too; 0 = the losing team gets nothing. |
| `csgop_rewards_rarity_colors` | `08 0B 0C 0E 07 02` | Chat colour byte per rarity tier (Consumer Industrial Mil-Spec Restricted Classified Covert), as hex 01-10. This build renders only the single-byte palette, not \\x07RRGGBB true colour. Run csgop_colortest in-game to see what each byte looks like, then retune. 0A and 0D are rejected (newline/carriage return). |
| `csgop_rewards_service_ptoken` | empty | UNUSED: take it out of the cfg. |
| `csgop_rewards_url` | empty | Base URL of the CS:GO Project coordinator hosting the inventory service, e.g. http://127.0.0.1:8080 — the plugin POSTs to <url>/v1/drops/match. Empty = disabled. |
| `csgop_server_mode` | empty | The mode this match server usually runs, for its name while it waits for a match: 5v5, WM, CUP, LEAGUE or MAJOR. Empty = the mode of the last match it had. |
| `csgop_stall_log_ms` | `20.0` | Log server frames longer than this many ms to logs/stalls.log (0 = off). |
| `csgop_start_extra_wait` | `120` | Matchmaking matches only: when the connect countdown ends and everyone missing is still loading or coming back from a crash, wait this many more seconds, once (0 = off). |
| `csgop_steam_retry_max` | `2` | How many times one player is told to rejoin on one map when Steam has not confirmed them. |
| `csgop_steam_retry_seconds` | `30` | Seconds a player may be in the game without Steam confirming them before the server tells their game to rejoin. 0 turns this off. |
| `csgop_stop_command_enabled` | `1` | If 1, both teams may use !stop to restore the last round backup. |
| `csgop_surrender_enabled` | `1` | If 1, teams may surrender via !surrender / !gg with a unanimous team vote. |
| `csgop_team_lock` | `1` | 1: during a match (knife round or coin flip until the end) nobody can switch team, go to spectate or become a coach. 0: off. |
| `csgop_teamdamage_limit` | `500` | Team damage in one match that gets a player removed and automatically reported for trolling. 0 turns this limit off. |
| `csgop_teamkill_limit` | `4` | Team kills in one match that get a player removed and automatically reported for trolling. 0 turns this limit off. |
| `csgop_time_to_start` | `300` | Seconds all expected players have to connect before the match can begin (the 5-minute countdown). |
| `csgop_timeout_length_seconds` | `30` | Duration in seconds of a tactical timeout. |
| `csgop_warmup_cfg` | `csgo_project/warmup.cfg` | Config executed during warmup periods. |
| `csgop_warmup_money` | `16000` | Money continuously granted to every player during warmup. |
| `csgop_wingman_live_cfg` | `csgo_project/live_wingman.cfg` | Config executed when a Wingman (2v2) match goes live (first to 9 of 16, 4-round OT periods). |
| `csgop_wingman_warmup_cfg` | `csgo_project/warmup_wingman.cfg` | Config executed during warmup periods of a Wingman (2v2) match. |

## Commands

Players type the ones that start with `sm_` in chat without it, for example `!ready`.

| Command | Who | What it does |
|---|---|---|
| `csgop_addkickedplayer` | Admins | csgop_addkickedplayer <team1/team2/spec> - re-whitelists the last kicked player |
| `csgop_addplayer` | Admins | csgop_addplayer <steamid> <team1/team2/spec> [name] - whitelists a player onto a team |
| `csgop_colortest` | Admins | Prints every chat palette byte so the rarity colours can be tuned by eye |
| `csgop_communityban` | Server console | csgop_communityban <steamid64> [reason] - removes a community-banned player and keeps them out |
| `csgop_communityunban` | Server console | csgop_communityunban <steamid64> - lets a player join again after their community ban is lifted |
| `csgop_creatematch` | Admins | Creates a match on the current map using current players |
| `csgop_debuginfo` | Admins | Dumps debug info to a file |
| `csgop_dm_lend` | Server console | Matchmaking host only. No number: answers whether this plugin can be lent. 1: lend this deathmatch server for the match config that follows. |
| `csgop_dm_return` | Server console | Matchmaking host only. csgop_dm_return <map>: back to deathmatch on that map once a lent match is over. |
| `csgop_dumpstats` | Admins | Dumps match stats to a file |
| `csgop_endmatch` | Admins | Force-ends the current match |
| `csgop_forceready` | Admins | Force-readies all teams |
| `csgop_givedrops` | Admins | csgop_givedrops <steamid/name/@all> <win/loss> - asks the host for match drops for the player's role (needs your own right to give items; not counted against the daily limit) |
| `csgop_holdspec` | Admins | Moves a match player to spectate and keeps them there until csgop_releasespec |
| `csgop_listbackups` | Admins | Lists round backup files for the current match |
| `csgop_loadbackup` | Admins | csgop_loadbackup <file> - restores a round backup file |
| `csgop_loadmatch` | Admins | Loads a match config file (KeyValues) relative to the csgo/ directory |
| `csgop_loadmatch_url` | Admins | Loads a match config over HTTP (requires the SteamWorks extension) |
| `csgop_pause` | Admins | Pauses the match as an admin |
| `csgop_releasespec` | Admins | Lets a player held by csgop_holdspec go back to their team |
| `csgop_reload_rewards` | Admins | Reloads donators.cfg and supporters.cfg |
| `csgop_removeplayer` | Admins | csgop_removeplayer <steamid> - removes a player from the whitelist |
| `csgop_rewards_test` | Admins | Asks the host whether it can give drops, without giving any |
| `csgop_setname` | Server console | csgop_setname <steamid64> "<name>" - the host's own command: a player in this match has a new launcher username |
| `csgop_status` | Admins |  |
| `csgop_unban` | Admins | csgop_unban <steamid64/name> - lifts an abandon ban and cancels the Elo penalty. No argument lists who is banned. |
| `csgop_unpause` | Admins | Unpauses the match as an admin |
| `sm_badreg` | Everyone | Marks this moment as bad hit registration for review |
| `sm_ban` | Everyone | Captain: bans a map during the veto |
| `sm_cancelffw` | Everyone | Cancels the forfeit countdown |
| `sm_coach` | Everyone | Moves the client to the coach slot of their team |
| `sm_cs` | Everyone | Shows CS:GO Project commands |
| `sm_csgoproject` | Everyone | Shows CS:GO Project commands |
| `sm_ct` | Everyone | Captain: take CT side after knife round win |
| `sm_drops` | Everyone | Shows your membership and how many drops you have had today |
| `sm_ffw` | Everyone | Starts the forfeit countdown when the enemy team left |
| `sm_gg` | Everyone | Votes to surrender the current map |
| `sm_notready` | Everyone | Marks the client as not ready |
| `sm_pause` | Everyone | Calls a tactical timeout (captains/moderators) |
| `sm_r` | Everyone | Marks the client as ready |
| `sm_ready` | Everyone | Marks the client as ready |
| `sm_report` | Everyone | Usage: !report PLAYERNAME REASON |
| `sm_rockthevote` | Everyone | Casual server: votes to change the map |
| `sm_rtv` | Everyone | Casual server: votes to change the map |
| `sm_stay` | Everyone | Captain: stay on the current side after knife round win |
| `sm_stop` | Everyone | Requests restoring the last round backup |
| `sm_surrender` | Everyone | Votes to surrender the current map |
| `sm_swap` | Everyone | Captain: swap sides after knife round win |
| `sm_switch` | Everyone | Captain: swap sides after knife round win |
| `sm_t` | Everyone | Captain: take T side after knife round win |
| `sm_tac` | Everyone | Calls a tactical timeout (captains/moderators) |
| `sm_tech` | Everyone | Calls a technical pause |
| `sm_timeout` | Everyone | Calls a tactical timeout (captains/moderators) |
| `sm_unbanplayer` | Admins | !unbanplayer <steamid64/name> - lifts an abandon ban and cancels the Elo penalty |
| `sm_unpause` | Everyone | Requests an unpause |
| `sm_unready` | Everyone | Marks the client as not ready |
