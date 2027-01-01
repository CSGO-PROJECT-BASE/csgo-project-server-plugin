/**
 * =============================================================================
 * CS:GO Project match plugin for CS:GO.
 *
 * A heavily customized fork of the get5 competitive match plugin architecture
 * (https://github.com/splewis/get5), rebranded and extended for the
 * CS:GO Project platform:
 *
 *  - get5-style match state machine, match configs, ready-up, knife round,
 *    pausing, backups, surrender/forfeit, GOTV demos, remote JSON event log.
 *  - Player tiers (Moderator / Captain / Player) with database-driven
 *    whitelisting (placeholder integration points, see whitelist.sp).
 *  - Per-round damage report lines in chat + console at round end.
 *  - Captain-only knife-round side decision.
 *  - Captain-called tactical timeouts (!timeout / .timeout).
 *  - 5-minute connect countdown before the match may begin.
 *  - Warmup with constant max money and no weapon purchase limits.
 *  - Two game modes, chosen by the launcher in the match config's "mode" key:
 *    Competitive (5v5) — MR15 regulation (first to 16 of 30) with 6-round OT
 *    periods ($10,000 starts, win the period 4 rounds to 2 or better, 3-3
 *    repeats), sides decided by a knife round; and Wingman (2v2) — MR8
 *    regulation (first to 9 of 16) with 4-round OT periods ($7,000 starts,
 *    win the period 3 rounds to 1 or better, 2-2 repeats), sides decided by a
 *    coin flip at ready-up. See csgo_project/gamemode.sp.
 *  - Elo backend + report system stubs wired to the remote log pattern.
 * =============================================================================
 */

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <cstrike>
// Optional: remembers each player's saved guns on the deathmatch server.
#undef REQUIRE_EXTENSIONS
#include <clientprefs>
#define REQUIRE_EXTENSIONS

#undef REQUIRE_EXTENSIONS
// SteamWorks powers csgop_loadmatch_url and HTTP POSTs to csgop_remote_log_url.
// The plugin compiles and runs without it; HTTP features then log locally.
#tryinclude <SteamWorks>

#include "include/csgo_project.inc"

#pragma semicolon 1
#pragma newdecls required

#define PLUGIN_VERSION "0.0.0"
#define CSGOP_MATCH_ID_LENGTH 64
#define AUTH_LENGTH 32
#define MAX_CVAR_LENGTH 128
#define CONFIG_MATCHID_DEFAULT "manual"

#define TEAM1 view_as<int>(ContTeam_1)
#define TEAM2 view_as<int>(ContTeam_2)

// ---------------------------------------------------------------------------
// ConVars (all get5_* equivalents renamed to cont_*)
// ---------------------------------------------------------------------------
ConVar g_CheckAuthsCvar;
ConVar g_KickWhenNoMatchLoadedCvar;
ConVar g_TimeToStartCvar;
ConVar g_KnifeDecisionTimeCvar;
ConVar g_MaxTimeoutsPerHalfCvar;
ConVar g_MaxTimeoutsPerOvertimeCvar;
ConVar g_TimeoutLengthCvar;
ConVar g_MaxTechPausesCvar;
ConVar g_MaxTechPauseDurationCvar;
ConVar g_WarmupMoneyCvar;
ConVar g_RemoteLogURLCvar;
ConVar g_RemoteLogHeaderKeyCvar;
ConVar g_RemoteLogHeaderValueCvar;
ConVar g_DemoNameFormatCvar;
ConVar g_StopCommandEnabledCvar;
ConVar g_BackupSystemEnabledCvar;
ConVar g_WarmupCfgCvar;
ConVar g_KnifeCfgCvar;
ConVar g_LiveCfgCvar;
ConVar g_WingmanWarmupCfgCvar;
ConVar g_WingmanLiveCfgCvar;
ConVar g_MinimumReadyTimeCvar;
ConVar g_SurrenderEnabledCvar;
ConVar g_ForfeitCountdownCvar;
ConVar g_DamageReportEnabledCvar;
ConVar g_AbandonTimeoutCvar;
ConVar g_PlacementMatchesCvar;

// ---------------------------------------------------------------------------
// Core match state
// ---------------------------------------------------------------------------
ContState g_GameState = ContState_None;
// The mode this match is played under, from the match config the launcher
// pushed. Everything that differs between modes reads this through the
// accessors in csgo_project/gamemode.sp.
ContMode g_MatchMode = ContMode_Competitive;
// Raised when a match load switched the server between competitive and
// Wingman: the engine only applies that on a map load, so the match map is
// (re)loaded even when the server is already sitting on it.
bool g_EngineModeNeedsMapReload = false;
// 24 Nov 2026: raised when a series moves on to its next map. The map is
// loaded fresh even when it is the one already loaded (the Weekly Cup final
// plays the night's map three times), because the game is still in its
// "match over" state: without a load, players who stayed were left on the end
// screen and anyone who reconnected could not move in warmup.
bool g_SeriesMapNeedsReload = false;
// The one map change the plugin itself has asked for and is waiting on (see
// Timer_ChangeMap and Command_MapChangeGuard in mapchange.sp). Any other
// "map" or "changelevel" typed into the server while a match is loaded is
// refused.
char g_ExpectedMapChange[PLATFORM_MAX_PATH];
float g_ExpectedMapChangeAt = 0.0;
ConVar g_BlockMapChangeInMatchCvar;
char g_MatchID[CSGOP_MATCH_ID_LENGTH];
char g_LoadedConfigFile[PLATFORM_MAX_PATH];
char g_ReadyUrl[256];  // Coordinator callback hit when the server is set up on the match map.
char g_AbortUrl[256];  // Coordinator callback hit when the 5-minute connect window expires unmet.

// Team data. Indexed by TEAM1 / TEAM2 (ContTeam cast to int).
char g_TeamNames[2][64];
char g_TeamCaptainAuths[2][AUTH_LENGTH];
ArrayList g_TeamAuths[2];           // SteamID64 whitelist per team.
ArrayList g_SpectatorAuths;         // Extra whitelisted spectators (casters etc).
ArrayList g_ModeratorAuths;         // Permanent moderator whitelist (file-backed).
int g_TeamSide[2];                  // Current CS side (CS_TEAM_CT / CS_TEAM_T) per team.
int g_TeamSeriesScore[2];           // Maps won in the series.
int g_PlayersPerTeam = 5;

// Map pool / series.
ArrayList g_MapPoolList;            // Veto pool from the match config.
ArrayList g_MapsToPlay;             // Final series map order.
ArrayList g_MapBans;                // Maps banned during veto (for status/log).
int g_MapNumber = 0;                // 0-indexed map of the series.
int g_NumberOfMapsInSeries = 1;
bool g_SkipVeto = true;
bool g_SkipKnife = false;
ContTeam g_VetoTurn = ContTeam_1;

// Ready system + connect countdown.
bool g_ClientReady[MAXPLAYERS + 1];
int g_CountdownEndTime = 0;         // Epoch when the 5-min connect window ends.
Handle g_CountdownTimer = null;

// Knife round.
ContTeam g_KnifeWinnerTeam = ContTeam_None;
Handle g_KnifeDecisionTimer = null;
// True while the game is held paused for the knife winner's side decision
// (7 Oct 2026). That pause does not go through g_IsPaused, so a match that
// was force-ended in those 60 seconds used to leave the game paused.
bool g_KnifeDecisionPauseOn = false;

// Pausing / timeouts.
bool g_IsPaused = false;
bool g_PauseIsTechnical = false;
ContTeam g_PausingTeam = ContTeam_None;
int g_TacticalTimeoutsUsed[2];      // Per team; reset at regulation halftime and each OT period.
int g_TechPausesUsed[2];            // Per team, for the whole game (map).
bool g_TeamReadyForUnpause[2];
Handle g_PauseTimer = null;
int g_PauseEndTime = 0;
// 11 Dec 2026: the game only stops for a pause once the next round's freeze
// time begins. g_PauseHolding is false from the moment a pause is called
// until the game has really stopped; the timeout clock only runs once it is
// true. g_PauseSecondsLeft is what is left of a tactical timeout.
bool g_PauseHolding = false;
int g_PauseSecondsLeft = 0;

// Damage tracking (per round). g_DamageDone/g_HitsDone[attacker][victim].
int g_DamageDone[MAXPLAYERS + 1][MAXPLAYERS + 1];
int g_HitsDone[MAXPLAYERS + 1][MAXPLAYERS + 1];
int g_LastKnownHealth[MAXPLAYERS + 1];
// Per-round enemy damage per attacker; flushed into g_PlayerStats at round
// end so the very hot player_hurt path never touches the StringMap.
int g_RoundDamageStat[MAXPLAYERS + 1];
// Cached SteamID64 per client index (cleared on disconnect) so hot paths
// avoid repeated engine auth lookups + string formatting.
char g_ClientAuthCache[MAXPLAYERS + 1][AUTH_LENGTH];
// The userid of the connection the cached SteamID64 belongs to. Every new
// connection gets a new userid, so the cache is only used for the same
// connection that filled it (10 Nov 2026, see GetAuth in util.sp).
int g_ClientAuthCacheUserId[MAXPLAYERS + 1];

// Per-map player stats keyed by SteamID64:
// [kills, deaths, assists, damage, headshots, mvps].
// Headshots are stored as a raw count, not a percentage: counts aggregate
// correctly across maps and matches downstream, percentages do not.
#define STAT_KILLS 0
#define STAT_DEATHS 1
#define STAT_ASSISTS 2
#define STAT_DAMAGE 3
#define STAT_HEADSHOTS 4
#define STAT_MVPS 5
#define STAT_FIELDS 6
StringMap g_PlayerStats;
StringMap g_PlayerNames;            // SteamID64 -> last known name.

// Surrender / forfeit.
bool g_ClientVotedSurrender[MAXPLAYERS + 1];
Handle g_ForfeitTimer = null;
ContTeam g_ForfeitingTeam = ContTeam_None;
// When each team was first seen with nobody at all on the server during the
// live match (0 = somebody is here). Kept by the abandon tick. See
// AwardForfeitIfOtherTeamGone (7 Oct 2026).
int g_TeamEmptySince[2];

// Backups (!stop).
bool g_TeamWantsStop[2];

// Abandon / ban system (5-minute mid-match disconnect countdown, see abandon.sp).
// Bans are in-memory and last only for the current match.
ArrayList g_BannedAuths;          // SteamID64s banned this match (abandoners).
StringMap g_AbandonSecondsLeft;   // SteamID64 -> seconds left before ban; persists across rejoins.
Handle g_AbandonTimer = null;     // 1s repeating tick while the live match config is loaded.

// Demos.
char g_DemoFileName[PLATFORM_MAX_PATH];
bool g_IsDemoRecording = false;

// Kicked-player memory for csgop_addkickedplayer.
char g_LastKickedAuth[AUTH_LENGTH];
char g_LastKickedName[MAX_NAME_LENGTH];

// Whitelist teardown flag: set in post-game so the match whitelist is purged
// once the last non-moderator player leaves the server.
bool g_PendingWhitelistClear = false;

// Round count at which the last halftime side swap was applied; guards
// against announce_phase_end double-firing for the same halftime.
int g_LastSideSwapTotalRounds = -1;

// Forwards (see include/csgo_project.inc).
GlobalForward g_OnGameStateChanged;
GlobalForward g_OnSeriesInit;
// 18 Nov 2026: the match whose round backups are cleared away after it ends (backups.sp).
char g_RoundBackupsToClear[CSGOP_MATCH_ID_LENGTH];
GlobalForward g_OnKnifeRoundWon;
GlobalForward g_OnCoinFlip;
GlobalForward g_OnMapResult;
GlobalForward g_OnSeriesResult;
GlobalForward g_OnReportSubmitted;
GlobalForward g_OnDemoFinished;
GlobalForward g_OnMatchPaused;
GlobalForward g_OnMatchUnpaused;

char g_StateNames[][32] = {
  "none", "pre_veto", "veto", "warmup", "knife", "waiting_for_knife_decision",
  "going_live", "live", "pending_restore", "post_game", "coin_flip"
};

// ---------------------------------------------------------------------------
// Module includes (get5-style layout: one file per concern).
// ---------------------------------------------------------------------------
#include "csgo_project/http.sp"
#include "csgo_project/util.sp"
#include "csgo_project/chatsafe.sp"
#include "csgo_project/names.sp"
#include "csgo_project/names_chat.sp"
#include "csgo_project/names_rename.sp"
#include "csgo_project/gamemode.sp"
#include "csgo_project/matchconfig.sp"
#include "csgo_project/mapchange.sp"
#include "csgo_project/coordinator.sp"
#include "csgo_project/whitelist.sp"
#include "csgo_project/seriesstate.sp"
#include "csgo_project/coach.sp"
#include "csgo_project/warmup.sp"
#include "csgo_project/team_league_branding.sp"
#include "csgo_project/servername.sp"
#include "csgo_project/readyup.sp"
#include "csgo_project/veto.sp"
#include "csgo_project/kniferound.sp"
#include "csgo_project/coinflip.sp"
#include "csgo_project/pausing.sp"
#include "csgo_project/damagereport.sp"
#include "csgo_project/live.sp"
#include "csgo_project/surrender.sp"
#include "csgo_project/backups.sp"
#include "csgo_project/demos.sp"
#include "csgo_project/reporting.sp"
#include "csgo_project/queuerule.sp"
#include "csgo_project/resultqueue.sp"
#include "csgo_project/eloresults.sp"
#include "csgo_project/playerreports.sp"
#include "csgo_project/abandon.sp"
#include "csgo_project/teamharm.sp"
#include "csgo_project/communityban.sp"
#include "csgo_project/leaves.sp"
#include "csgo_project/lastround.sp"
#include "csgo_project/steamconfirm.sp"
#include "csgo_project/afk.sp"
#include "csgo_project/rewards.sp"
#include "csgo_project/rewards_display.sp"
#include "csgo_project/rewards_roles.sp"
#include "csgo_project/rewards_grant.sp"
#include "csgo_project/rewards_send.sp"
#include "csgo_project/rewards_admin.sp"
// Casual servers (csgop_casual 1): endless full-buy rounds, side swaps, !rtv (24 Oct 2026).
#include "csgo_project/casual.sp"
// Deathmatch warm up server (server 5, game_type 1 / game_mode 2): 10 minute
// games on the competitive maps, map vote at the end (25 Oct 2026).
#include "csgo_project/deathmatch.sp"
#include "csgo_project/deathmatch_lend.sp"
#include "csgo_project/deathmatch_buymenu.sp"
// Thursday fun modes day (server 3 and 5): Arms Race, Demolition, Flying
// Scoutsman, Danger Zone (6 Dec 2026).
#include "csgo_project/funmodes.sp"
#include "csgo_project/admincommands.sp"
// Players' own match recordings get the whole player list a moment after they
// start, even when the game saves their table list blank (26 Oct 2026).
#include "csgo_project/recordingnames.sp"
#include "csgo_project/serverguard.sp"
#include "csgo_project/teamlock.sp"
#include "csgo_project/coachview.sp"
#include "csgo_project/chatlog.sp"
// "That should have hit" markers + server stall logger for the hitreg investigation (sm_badreg).
#include "csgo_project/badreg.sp"
#include "csgo_project/stalllog.sp"
// Players joining and leaving, matches everybody left, and the round events.
#include "csgo_project/playerjoinleave.sp"
#include "csgo_project/emptymatch.sp"
#include "csgo_project/roundevents.sp"

public Plugin myinfo = {
  name = "CS:GO Project",
  author = "CS:GO Project (forked from splewis/get5 architecture)",
  description = "CS:GO Project competitive match plugin for CS:GO",
  version = PLUGIN_VERSION,
  url = "https://github.com/splewis/get5"
};

// ---------------------------------------------------------------------------
// Plugin lifecycle
// ---------------------------------------------------------------------------
public void OnPluginStart() {
  // --- ConVars -------------------------------------------------------------
  g_CheckAuthsCvar = CreateConVar("csgop_check_auths", "1",
      "If 1, players not on the match whitelist (from the matchmaking database) are kicked.");
  g_KickWhenNoMatchLoadedCvar = CreateConVar("csgop_kick_when_no_match_loaded", "0",
      "If 1, non-moderator players are kicked when no match is loaded.");
  g_TimeToStartCvar = CreateConVar("csgop_time_to_start", "300",
      "Seconds all expected players have to connect before the match can begin (the 5-minute countdown).");
  g_KnifeDecisionTimeCvar = CreateConVar("csgop_knife_decision_time", "60.0",
      "Seconds the winning captain has to decide sides after the knife round before the fallback (stay) is applied.");
  g_MaxTimeoutsPerHalfCvar = CreateConVar("csgop_max_timeouts_per_half", "2",
      "Number of tactical timeouts each team may call per regulation half.");
  g_MaxTimeoutsPerOvertimeCvar = CreateConVar("csgop_max_timeouts_per_overtime", "1",
      "Number of tactical timeouts each team may call per overtime period (replenished every OT period).");
  g_TimeoutLengthCvar = CreateConVar("csgop_timeout_length_seconds", "30",
      "Duration in seconds of a tactical timeout.");
  // 25 Oct 2026: one technical pause per team for the whole game (halves and
  // overtime included). live.cfg and live_wingman.cfg set it too, because a
  // server keeps the value its old autoexec file was written with.
  g_MaxTechPausesCvar = CreateConVar("csgop_max_tech_pauses", "1",
      "Max technical pauses per team for the whole game, halves and overtime included (0 = unlimited).");
  g_MaxTechPauseDurationCvar = CreateConVar("csgop_max_tech_pause_duration", "0",
      "Max seconds a technical pause may last before anyone can unpause (0 = unlimited).");
  g_WarmupMoneyCvar = CreateConVar("csgop_warmup_money", "16000",
      "Money continuously granted to every player during warmup.");
  g_BlockMapChangeInMatchCvar = CreateConVar("csgop_block_map_change_in_match", "1",
      "If 1, a map change the plugin did not ask for is refused while a match is loaded (stops the engine loading the map a second time when the first player joins).");
  g_RemoteLogURLCvar = CreateConVar("csgop_remote_log_url", "",
      "URL to POST JSON match events to (Elo backend / event sink). Empty = disabled.");
  g_RemoteLogHeaderKeyCvar = CreateConVar("csgop_remote_log_header_key", "Authorization",
      "Optional HTTP header name sent with remote log POSTs.");
  g_RemoteLogHeaderValueCvar = CreateConVar("csgop_remote_log_header_value", "",
      "Optional HTTP header value sent with remote log POSTs.");
  // csgop_demo_name_format, csgop_demo_folder, csgop_demo_name_suspects (demos.sp).
  CreateDemoConVars();
  // csgop_auto_ready_seconds (readyup.sp, 25 Oct 2026).
  CreateReadyUpConVars();
  g_StopCommandEnabledCvar = CreateConVar("csgop_stop_command_enabled", "1",
      "If 1, both teams may use !stop to restore the last round backup.");
  g_BackupSystemEnabledCvar = CreateConVar("csgop_backup_system_enabled", "1",
      "If 1, the engine writes a round backup file every round (needed by !stop and csgop_loadbackup). "
      ... "Set 0 to remove the per-round disk write if it causes round-start lag spikes.");
  g_WarmupCfgCvar = CreateConVar("csgop_warmup_cfg", "csgo_project/warmup.cfg",
      "Config executed during warmup periods.");
  g_KnifeCfgCvar = CreateConVar("csgop_knife_cfg", "csgo_project/knife.cfg",
      "Config executed for the knife round.");
  g_LiveCfgCvar = CreateConVar("csgop_live_cfg", "csgo_project/live.cfg",
      "Config executed when a competitive (5v5) match goes live (includes regulation + OT rules).");
  g_WingmanWarmupCfgCvar = CreateConVar("csgop_wingman_warmup_cfg", "csgo_project/warmup_wingman.cfg",
      "Config executed during warmup periods of a Wingman (2v2) match.");
  g_WingmanLiveCfgCvar = CreateConVar("csgop_wingman_live_cfg", "csgo_project/live_wingman.cfg",
      "Config executed when a Wingman (2v2) match goes live (first to 9 of 16, 4-round OT periods).");
  g_MinimumReadyTimeCvar = CreateConVar("csgop_minimum_ready_time", "0",
      "Minimum seconds after match load before ready-up can complete.");
  g_SurrenderEnabledCvar = CreateConVar("csgop_surrender_enabled", "1",
      "If 1, teams may surrender via !surrender / !gg with a unanimous team vote.");
  g_ForfeitCountdownCvar = CreateConVar("csgop_forfeit_countdown", "60",
      "Seconds the !ffw forfeit countdown runs while the opposing team is fully disconnected.");
  g_DamageReportEnabledCvar = CreateConVar("csgop_damage_report_enabled", "1",
      "If 1, per-enemy damage report lines are printed at the end of every round.");
  g_AbandonTimeoutCvar = CreateConVar("csgop_abandon_timeout", "300",
      "Seconds a mid-match disconnected player has to reconnect before being banned for the rest of "
      ... "the match (with maximum Elo loss). Cumulative per player; the clock never resets on rejoin.");
  g_PlacementMatchesCvar = CreateConVar("csgop_placement_matches", "10",
      "Number of placement matches a player must complete. Used as the fallback total when the Elo "
      ... "backend response does not include a placementsRequired field.");

  CreateConVar("csgop_version", PLUGIN_VERSION,
      "CS:GO Project plugin version", FCVAR_SPONLY | FCVAR_REPLICATED | FCVAR_NOTIFY | FCVAR_DONTRECORD);

  // Rewards module cvars/commands (must precede AutoExecConfig so its cvars
  // land in the autoexec config too).
  Rewards_OnPluginStart();
  // Team kill / team damage limit and the automatic trolling report.
  TeamHarm_OnPluginStart();
  // AFK players: warned, marked, then removed (csgop_afk_*).
  Afk_OnPluginStart();
  CommunityBan_OnPluginStart();
  Leaves_OnPluginStart();
  // Leaving in the last round, and leavers still gone at the end (lastround.sp).
  LastRound_OnPluginStart();
  // Player list sent again after each join, for players' recordings (csgop_recording_names).
  RecordingNames_OnPluginStart();
  // Players Steam has not confirmed are told to rejoin (csgop_steam_retry_seconds).
  SteamConfirm_OnPluginStart();
  // Casual server mode (csgop_casual, !rtv).
  Casual_OnPluginStart();
  // Deathmatch warm up server (switches on by itself in deathmatch mode).
  DM_OnPluginStart();
  // Thursday fun modes day (switches on by itself in those modes).
  Fun_OnPluginStart();

  AutoExecConfig(true, "csgo_project");

  // --- Client chat commands (registered as sm_ console commands so that the
  // --- ! and . chat prefixes both work automatically, as in get5). ---------
  RegConsoleCmd("sm_ready", Command_Ready, "Marks the client as ready");
  RegConsoleCmd("sm_r", Command_Ready, "Marks the client as ready");
  RegConsoleCmd("sm_unready", Command_NotReady, "Marks the client as not ready");
  RegConsoleCmd("sm_notready", Command_NotReady, "Marks the client as not ready");
  RegConsoleCmd("sm_pause", Command_TacticalPause, "Calls a tactical timeout (captains/moderators)");
  RegConsoleCmd("sm_tac", Command_TacticalPause, "Calls a tactical timeout (captains/moderators)");
  RegConsoleCmd("sm_timeout", Command_TacticalPause, "Calls a tactical timeout (captains/moderators)");
  RegConsoleCmd("sm_tech", Command_TechPause, "Calls a technical pause");
  RegConsoleCmd("sm_unpause", Command_Unpause, "Requests an unpause");
  RegConsoleCmd("sm_stay", Command_Stay, "Captain: stay on the current side after knife round win");
  RegConsoleCmd("sm_swap", Command_Swap, "Captain: swap sides after knife round win");
  RegConsoleCmd("sm_switch", Command_Swap, "Captain: swap sides after knife round win");
  RegConsoleCmd("sm_ct", Command_Ct, "Captain: take CT side after knife round win");
  RegConsoleCmd("sm_t", Command_T, "Captain: take T side after knife round win");
  RegConsoleCmd("sm_stop", Command_Stop, "Requests restoring the last round backup");
  RegConsoleCmd("sm_coach", Command_Coach, "Moves the client to the coach slot of their team");
  RegConsoleCmd("sm_surrender", Command_Surrender, "Votes to surrender the current map");
  RegConsoleCmd("sm_gg", Command_Surrender, "Votes to surrender the current map");
  RegConsoleCmd("sm_ffw", Command_Ffw, "Starts the forfeit countdown when the enemy team left");
  RegConsoleCmd("sm_cancelffw", Command_CancelFfw, "Cancels the forfeit countdown");
  RegConsoleCmd("sm_report", Command_Report, "Usage: !report PLAYERNAME REASON");
  RegConsoleCmd("sm_ban", Command_VetoBan, "Captain: bans a map during the veto");
  RegConsoleCmd("sm_csgoproject", Command_ContMenu, "Shows CS:GO Project commands");
  RegConsoleCmd("sm_cs", Command_ContMenu, "Shows CS:GO Project commands");

  // --- Map change guard (mapchange.sp). -------------------------------------
  AddCommandListener(Command_MapChangeGuard, "map");
  AddCommandListener(Command_MapChangeGuard, "changelevel");
  Demos_OnPluginStart();

  // --- Admin console commands (get5_* equivalents). ------------------------
  RegAdminCmd("csgop_loadmatch", Command_LoadMatch, ADMFLAG_CHANGEMAP,
              "Loads a match config file (KeyValues) relative to the csgo/ directory");
  RegAdminCmd("csgop_loadmatch_url", Command_LoadMatchUrl, ADMFLAG_CHANGEMAP,
              "Loads a match config over HTTP (requires the SteamWorks extension)");
  // UNFINISHED, see matchconfig.sp:
  // RegAdminCmd("csgop_loadmatch_external", Command_LoadMatchExternal, ADMFLAG_CHANGEMAP,
  //             "Pulls the next match from the CS:GO Project matchmaking backend (stub)");
  RegAdminCmd("csgop_creatematch", Command_CreateMatch, ADMFLAG_CHANGEMAP,
              "Creates a match on the current map using current players");
  RegAdminCmd("csgop_endmatch", Command_EndMatch, ADMFLAG_CHANGEMAP, "Force-ends the current match");
  RegAdminCmd("csgop_status", Command_Status, 0, "Prints JSON match status");
  RegAdminCmd("csgop_forceready", Command_ForceReady, ADMFLAG_CHANGEMAP, "Force-readies all teams");
  RegAdminCmd("csgop_pause", Command_AdminPause, ADMFLAG_CHANGEMAP, "Pauses the match as an admin");
  RegAdminCmd("csgop_unpause", Command_AdminUnpause, ADMFLAG_CHANGEMAP, "Unpauses the match as an admin");
  RegAdminCmd("csgop_addplayer", Command_AddPlayer, ADMFLAG_CHANGEMAP,
              "csgop_addplayer <steamid> <team1|team2|spec> [name] - whitelists a player onto a team");
  RegAdminCmd("csgop_removeplayer", Command_RemovePlayer, ADMFLAG_CHANGEMAP,
              "csgop_removeplayer <steamid> - removes a player from the whitelist");
  RegAdminCmd("csgop_addkickedplayer", Command_AddKickedPlayer, ADMFLAG_CHANGEMAP,
              "csgop_addkickedplayer <team1|team2|spec> - re-whitelists the last kicked player");
  // Undoing an abandon ban: lets them back in, restores their countdown, and
  // cancels the maximum Elo loss. See the note above UnbanAbandoner in
  // abandon.sp - the Elo half is the part a moderator cannot do by hand.
  RegAdminCmd("csgop_unban", Command_UnbanPlayer, ADMFLAG_CHANGEMAP,
              "csgop_unban <steamid64|name> - lifts an abandon ban and cancels the Elo penalty. No argument lists who is banned.");
  // The same command in chat. Deliberately not !unban: !ban is the map veto
  // here and sm_unban is SourceMod's own ban list.
  RegAdminCmd("sm_unbanplayer", Command_UnbanPlayer, ADMFLAG_CHANGEMAP,
              "!unbanplayer <steamid64|name> - lifts an abandon ban and cancels the Elo penalty");
  RegAdminCmd("csgop_dumpstats", Command_DumpStats, ADMFLAG_CHANGEMAP, "Dumps match stats to a file");
  RegAdminCmd("csgop_debuginfo", Command_DebugInfo, ADMFLAG_CHANGEMAP, "Dumps debug info to a file");
  RegAdminCmd("csgop_listbackups", Command_ListBackups, ADMFLAG_CHANGEMAP,
              "Lists round backup files for the current match");
  RegAdminCmd("csgop_loadbackup", Command_LoadBackup, ADMFLAG_CHANGEMAP,
              "csgop_loadbackup <file> - restores a round backup file");

  // --- Events ---------------------------------------------------------------
  HookEvent("player_hurt", Event_PlayerHurt);
  HookEvent("player_spawn", Event_PlayerSpawn);
  HookEvent("player_death", Event_PlayerDeath);
  HookEvent("round_mvp", Event_RoundMvp);
  HookEvent("round_start", Event_RoundStart);
  HookEvent("round_end", Event_RoundEnd);
  HookEvent("announce_phase_end", Event_SideSwap);
  HookEvent("cs_win_panel_match", Event_MatchOver);

  // --- Forwards ---------------------------------------------------------------
  g_OnGameStateChanged = new GlobalForward("Csgop_OnGameStateChanged", ET_Ignore, Param_Cell, Param_Cell);
  g_OnSeriesInit = new GlobalForward("Csgop_OnSeriesInit", ET_Ignore, Param_String);
  g_OnKnifeRoundWon = new GlobalForward("Csgop_OnKnifeRoundWon", ET_Ignore, Param_Cell, Param_Cell);
  g_OnCoinFlip = new GlobalForward("Csgop_OnCoinFlip", ET_Ignore, Param_Cell);
  g_OnMapResult = new GlobalForward("Csgop_OnMapResult", ET_Ignore, Param_String, Param_Cell,
                                    Param_Cell, Param_Cell, Param_Cell);
  g_OnSeriesResult = new GlobalForward("Csgop_OnSeriesResult", ET_Ignore, Param_Cell, Param_Cell, Param_Cell);
  g_OnReportSubmitted = new GlobalForward("Csgop_OnReportSubmitted", ET_Ignore, Param_Cell,
                                          Param_String, Param_String);
  g_OnDemoFinished = new GlobalForward("Csgop_OnDemoFinished", ET_Ignore, Param_String);
  g_OnMatchPaused = new GlobalForward("Csgop_OnMatchPaused", ET_Ignore, Param_Cell, Param_Cell);
  g_OnMatchUnpaused = new GlobalForward("Csgop_OnMatchUnpaused", ET_Ignore, Param_Cell);

  // --- Data structures --------------------------------------------------------
  g_TeamAuths[TEAM1] = new ArrayList(ByteCountToCells(AUTH_LENGTH));
  g_TeamAuths[TEAM2] = new ArrayList(ByteCountToCells(AUTH_LENGTH));
  g_SpectatorAuths = new ArrayList(ByteCountToCells(AUTH_LENGTH));
  g_ModeratorAuths = new ArrayList(ByteCountToCells(AUTH_LENGTH));
  g_MapPoolList = new ArrayList(ByteCountToCells(PLATFORM_MAX_PATH));
  g_MapsToPlay = new ArrayList(ByteCountToCells(PLATFORM_MAX_PATH));
  g_MapBans = new ArrayList(ByteCountToCells(PLATFORM_MAX_PATH));
  g_PlayerStats = new StringMap();
  g_PlayerNames = new StringMap();
  g_BannedAuths = new ArrayList(ByteCountToCells(AUTH_LENGTH));
  g_AbandonSecondsLeft = new StringMap();

  LoadModeratorsFile();

  // Forced launcher usernames + rank tags (cvars, player_changename, SayText2).
  Names_OnPluginStart();
  NamesRename_OnPluginStart();

  // League scoreboard branding (csgop_league_matchstat).
  Branding_OnPluginStart();
  // The server's name in the owner's format (csgop_server_mode), 11 Nov 2026.
  ServerName_OnPluginStart();

  // Continuous warmup-money refill; only acts during warmup-ish states.
  CreateTimer(1.0, Timer_WarmupMoney, _, TIMER_REPEAT);
  // Server guard (8 Oct 2026): no weapon drops in warmup, entity slot guard,
  // chat / team switch / radio spam limits (serverguard.sp).
  Guard_OnPluginStart();
  // Nobody changes side once the match has started (teamlock.sp, 22 Dec 2026).
  TeamLock_OnPluginStart();
  // Coaches see only their own team, first person (coachview.sp, 22 Dec 2026).
  CoachView_OnPluginStart();
  ChatLog_OnPluginStart();
  // Match results and drops the host did not answer are sent again from here
  // (resultqueue.sp, 7 Oct 2026). No map-change flag: it must carry on.
  CreateTimer(5.0, Timer_ResultQueue, _, TIMER_REPEAT);
  // 26 Oct 2026: anything still waiting from before a crash, restart or
  // reload is read back from addons/sourcemod/data/csgo_project and sent
  // again (resultqueue.sp).
  ResultQueue_LoadSaved();

  // Bad-reg markers (sm_badreg, csgop_badreg_enable) and the stall logger (csgop_stall_log_ms).
  BadReg_OnPluginStart();

  LogMessage("CS:GO Project %s loaded.", PLUGIN_VERSION);
}

public void OnConfigsExecuted() {
  // No player-callable votes at any time (map voting + vote-kicking players).
  EnforceVotePolicy();
  // Engine limits on what one client can make the server do (serverguard.sp).
  Guard_OnConfigsExecuted();
  // Casual server: its rules go on after every cfg has run.
  Casual_OnConfigsExecuted();
  // Deathmatch server: its rules too.
  DM_OnConfigsExecuted();
  // Fun modes day server: its rules too.
  Fun_OnConfigsExecuted();
  // The server's name, put back over whatever server.cfg set (11 Nov 2026).
  // A series restored below loads its match and names the server again.
  ServerName_Apply();
  // If a series is in progress across a map change, restore it. Never on the
  // deathmatch server: it never runs matches, so a saved one there is left
  // over and is thrown away by DM_OnConfigsExecuted (27 Oct 2026).
  if (g_GameState == ContState_None && !DM_IsOn() && !Fun_IsOn() && RestoreSeriesStateIfPresent()) {
    return;
  }
  // Arriving on a series map after changelevel: set up warmup + countdown.
  if (g_GameState == ContState_Warmup || g_GameState == ContState_PreVeto) {
    SetupWarmupStage();
  }
  // A map change during the few seconds of a coin flip kills its timers with
  // every other timer. Re-run it here rather than leaving the match stuck in
  // a state nothing can move it out of.
  if (g_GameState == ContState_CoinFlip) {
    StartCoinFlip();
  }
}

// Runs when a map starts: resets everything and reads what was saved.
public void OnMapStart() {
  EnforceVotePolicy();
  ResultQueue_OnMapStart();
  Reports_OnMapStart();
  Guard_OnMapStart();
  ResetRoundDamageData();
  g_IsPaused = false;
  g_PauseIsTechnical = false;
  g_PauseHolding = false;
  ResetDemoStateForMap();
  g_LastSideSwapTotalRounds = -1;
  g_TeamWantsStop[TEAM1] = false;
  g_TeamWantsStop[TEAM2] = false;
  g_KnifeDecisionPauseOn = false;  // a map load starts unpaused
  g_TeamEmptySince[TEAM1] = 0;
  g_TeamEmptySince[TEAM2] = 0;
  g_TechPausesUsed[TEAM1] = 0;
  g_TechPausesUsed[TEAM2] = 0;
  ResetTacticalTimeouts();
  LastRound_Reset();
  SteamConfirm_OnMapStart();
  BadReg_OnMapStart();
  Casual_OnMapStart();
  DM_OnMapStart();
  Fun_OnMapStart();
  // Saved results not yet in memory are picked up again (resultqueue.sp).
  ResultQueue_LoadSaved();
}

public void OnMapEnd() {
  Guard_OnMapEnd();
  // Chat lines still waiting go to the host before the map changes.
  ChatLog_OnMapEnd();
  DeleteTimerSafe(g_CountdownTimer);
  DeleteTimerSafe(g_KnifeDecisionTimer);
  DeleteTimerSafe(g_PauseTimer);
  DeleteTimerSafe(g_ForfeitTimer);
  // The per-player abandon seconds persist across the map change (series); only
  // the ticking timer is torn down here and restarted when the next map goes live.
  DeleteTimerSafe(g_AbandonTimer);
  DeleteTimerSafe(g_DemoStartTimer);
  // A finished match's recording still getting its last seconds is closed now.
  FinishPendingDemoStop();
}

public void OnPluginEnd() {
  ChatLog_OnPluginEnd();
  CloseEventLogFile();
  BadReg_OnPluginEnd();
  Demos_OnPluginEnd();
}

// ---------------------------------------------------------------------------
// State machine
// ---------------------------------------------------------------------------
void ChangeState(ContState newState) {
  if (newState == g_GameState) {
    return;
  }
  ContState oldState = g_GameState;
  g_GameState = newState;
  // 11 Nov 2026: back to no match -- the team names come off the scoreboard
  // and the server's name goes back to waiting for a match.
  if (newState == ContState_None) {
    Branding_OnNoMatch();
    ServerName_Apply();
  }
  LogMessage("[CS:GO Project] Game state: %s -> %s",
             g_StateNames[view_as<int>(oldState)], g_StateNames[view_as<int>(newState)]);

  Call_StartForward(g_OnGameStateChanged);
  Call_PushCell(oldState);
  Call_PushCell(newState);
  Call_Finish();

  char details[256];
  Format(details, sizeof(details), "\"old_state\": \"%s\", \"new_state\": \"%s\"",
         g_StateNames[view_as<int>(oldState)], g_StateNames[view_as<int>(newState)]);
  SendRemoteEvent("game_state_changed", details);
}

bool IsMatchLive() {
  return g_GameState == ContState_Live || g_GameState == ContState_GoingLive ||
         g_GameState == ContState_PendingRestore;
}

// Any state past ready-up where an empty server silently resets itself back
// to warmup (so the plugin must follow it there if everyone leaves).
bool IsPostReadyMatchState() {
  return g_GameState == ContState_KnifeRound ||
         g_GameState == ContState_WaitingForKnifeRoundDecision ||
         g_GameState == ContState_CoinFlip || IsMatchLive();
}

// ---------------------------------------------------------------------------
// Server policy enforcement (votes / warmup utility)
// ---------------------------------------------------------------------------
static void ForceConVarInt(const char[] name, int value) {
  ConVar cv = FindConVar(name);
  if (cv != null) {
    cv.SetInt(value);
  }
}

/**
 * Disables all player-callable votes. This covers BOTH end-of-match map voting
 * and vote-kicking players. Enforced from OnMapStart / OnConfigsExecuted so it
 * holds regardless of which cfg files are installed or the current match stage
 * (moderators can still kick via the admin command set — that is not a vote).
 */
void EnforceVotePolicy() {
  ForceConVarInt("sv_allow_votes", 0);
  ForceConVarInt("sv_vote_issue_kick_allowed", 0);
  ForceConVarInt("sv_vote_issue_changelevel_allowed", 0);
  ForceConVarInt("sv_vote_issue_nextlevel_allowed", 0);
  ForceConVarInt("mp_endmatch_votenextmap", 0);
}
