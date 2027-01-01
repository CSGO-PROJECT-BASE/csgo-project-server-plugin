/*
 * CS:GO Project - Honour Duels (2 Nov 2026)
 *
 * One against one duels on a multi-arena aim map (the "am_" maps from the old
 * multi 1v1 servers): several small arenas walled off from each other inside
 * one map. Up to 10 players on the server, so up to 5 duels at once, each in
 * its own arena, each with its own score. No grenades, and body armour
 * without a helmet.
 *
 * How a duel goes:
 *   - The CS:GO Project host pairs two players (an accepted challenge from
 *     the launcher) with  hd_pair  over RCON. This plugin puts the pair in a
 *     free arena.
 *   - When both have joined, both are put at their ends of the arena, frozen,
 *     with a 5 second countdown. Then the round is live.
 *   - When one dies, the other scores, and after a moment both are put back
 *     at their ends with the 5 second countdown again.
 *   - First to the target (10 unless the host says otherwise) wins.
 *   - A player who leaves has 90 seconds to come back, or the other one wins.
 *   - Players in different arenas cannot hurt each other.
 *   - Anyone who joins without a duel is kicked after a short wait.
 *
 * The host reads what happens from the server's log (it already receives it
 * over the network). Every line this plugin writes for the host starts with
 * "HonourDuel " and is plain key=value pairs:
 *   HonourDuel arenas count=7 map=am_valve       when the map has loaded
 *   HonourDuel paired duel=<id> arena=<n>        a pair was given an arena
 *   HonourDuel refused duel=<id> reason=<word>   no room (full, bad, etc.)
 *   HonourDuel live duel=<id>                    the first round went live
 *   HonourDuel score duel=<id> a= b= ka= kb= hsa= hsb=
 *   HonourDuel left duel=<id> steam=<id64>       a player left mid duel
 *   HonourDuel end duel=<id> winner=<id64 or 0> a= b= ka= kb= hsa= hsb= how=played|forfeit
 *   HonourDuel cancelled duel=<id>
 *
 * Server commands (RCON):
 *   hd_pair <duel id> <steam64 A> <steam64 B> <first to> <main weapon or -> <pistol or ->
 *   hd_cancel <duel id | all>
 *   hd_status            the arenas and the duels, in the console
 *
 * The match plugin (10 Nov 2026): while duels are on, this plugin switches
 * the CS:GO Project match plugin and Ghost Hunt off, as before. It now
 * switches them back on again when the server goes back to normal use:
 * when hd_enable is set to 0, or when this plugin is unloaded. Only a plugin
 * that is in this server's plugins folder is switched back on (one moved to
 * plugins/disabled, as Set-Up-Duel-Server.bat does on server 3, stays off).
 *
 * Arenas are found by themselves from the map's spawn points: the spawns of
 * one side that sit close together are one end of an arena, and each T end is
 * matched with the CT end it can see (or the nearest one).
 */

#pragma semicolon 1
#pragma newdecls required
#pragma dynamic 131072   // finding the arenas uses a lot of room for a moment

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <cstrike>

#define HD_VERSION     "0.0.0"
#define PREFIX         " \x0B[Honour Duel]\x01 "
#define MAX_ARENAS     32
#define MAX_DUELS      16
#define MAX_SPAWNS     256
#define CLUSTER_UNITS  420.0
#define TEAM_SPEC      1
#define TEAM_T         2
#define TEAM_CT        3

#define STATE_FREE      0
#define STATE_WAITING   1
#define STATE_COUNTDOWN 2
#define STATE_LIVE      3
#define STATE_ENDED     4

public Plugin myinfo =
{
	name        = "CS:GO Project Honour Duels",
	author      = "CS:GO Project",
	description = "Several one against one duels at once on a multi-arena aim map",
	version     = HD_VERSION,
	url         = "https://www.example.com/"
};

ConVar cvEnable, cvCountdown, cvForfeit, cvKickUnpaired, cvKickGrace, cvRespawnDelay;

/* ------------------------------------------------------------------ */
/* Arenas                                                              */
/* ------------------------------------------------------------------ */

int   g_iArenas;
float g_fArenaPos[MAX_ARENAS][2][3];   // [arena][0 = T end, 1 = CT end][xyz]
float g_fArenaAng[MAX_ARENAS][2][3];
int   g_iArenaDuel[MAX_ARENAS];         // duel slot using it, or -1

/* ------------------------------------------------------------------ */
/* Duels                                                               */
/* ------------------------------------------------------------------ */

int    g_iState[MAX_DUELS];
char   g_sDuelId[MAX_DUELS][64];
char   g_sSteam[MAX_DUELS][2][24];      // [slot][0 = A, 1 = B]
int    g_iClient[MAX_DUELS][2];         // client index while in the server, 0 when not
int    g_iScore[MAX_DUELS][2];
int    g_iKills[MAX_DUELS][2];
int    g_iHeadshots[MAX_DUELS][2];
int    g_iFirstTo[MAX_DUELS];
char   g_sPrimary[MAX_DUELS][40];
char   g_sSecondary[MAX_DUELS][40];
int    g_iArena[MAX_DUELS];
int    g_iCount[MAX_DUELS];             // seconds left in the countdown
bool   g_bWentLive[MAX_DUELS];
float  g_fLeftAt[MAX_DUELS];            // when a player left mid duel, 0.0 = nobody gone
Handle g_hCountdown[MAX_DUELS];
int    g_iRound[MAX_DUELS];

int    g_iDuelOf[MAXPLAYERS + 1] = { -1, ... };
int    g_iSideOf[MAXPLAYERS + 1];
Handle g_hKickTimer[MAXPLAYERS + 1];

/* ------------------------------------------------------------------ */
/* Start up                                                            */
/* ------------------------------------------------------------------ */

// Sets up honour duels.
public void OnPluginStart()
{
	cvEnable       = CreateConVar("hd_enable", "1", "Honour duels on (1) or off (0).");
	cvCountdown    = CreateConVar("hd_countdown", "5", "Seconds both players are frozen before each round goes live.", _, true, 1.0, true, 15.0);
	cvForfeit      = CreateConVar("hd_forfeit_seconds", "90", "Seconds a player who left has to come back before the other one wins.", _, true, 10.0);
	cvKickUnpaired = CreateConVar("hd_kick_unpaired", "1", "Kick players who join without a duel.");
	cvKickGrace    = CreateConVar("hd_kick_grace", "20", "Seconds a player without a duel may stay, in case the host is still pairing them.", _, true, 5.0);
	cvRespawnDelay = CreateConVar("hd_respawn_delay", "1.5", "Seconds after a kill before both players are put back.", _, true, 0.2, true, 5.0);
	cvEnable.AddChangeHook(OnEnableChanged);

	RegServerCmd("hd_pair", Cmd_Pair, "hd_pair <duel id> <steam64 A> <steam64 B> <first to> <main weapon or -> <pistol or ->");
	RegServerCmd("hd_cancel", Cmd_Cancel, "hd_cancel <duel id | all>");
	RegServerCmd("hd_status", Cmd_Status, "Lists the arenas and the duels");

	HookEvent("player_spawn", Event_PlayerSpawn);
	HookEvent("player_death", Event_PlayerDeath);
	HookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);

	AddCommandListener(Listen_JoinTeam, "jointeam");
	AddCommandListener(Listen_Block, "kill");
	AddCommandListener(Listen_Block, "explode");

	for (int i = 0; i < MAX_DUELS; i++)
	{
		ClearDuel(i);
	}
	for (int c = 1; c <= MaxClients; c++)
	{
		if (IsClientInGame(c))
		{
			OnClientPutInServer(c);
		}
	}
}

public void OnMapStart()
{
	for (int i = 0; i < MAX_DUELS; i++)
	{
		g_hCountdown[i] = null;   // timers die with the map
	}
	for (int c = 0; c <= MAXPLAYERS; c++)
	{
		g_hKickTimer[c] = null;
	}
}

public void OnConfigsExecuted()
{
	if (!cvEnable.BoolValue)
	{
		// Duels are off: the server is back to normal use, so the match
		// plugin must be running.
		SwitchOtherPluginsBackOn("are off");
		return;
	}
	SwitchOtherPluginsOff();
	// Once more a moment later: if this plugin was just reloaded, the match
	// plugin it switched back on when it was unloaded is only loading now.
	CreateTimer(1.0, Timer_SwitchOtherPluginsOff, _, TIMER_FLAG_NO_MAPCHANGE);
	ApplyRules();
	SetServerName();
	CreateTimer(1.0, Timer_FindArenas, _, TIMER_FLAG_NO_MAPCHANGE);
}

// hd_enable set to 0 while the server is running: back to normal use.
// 11 Nov 2026: the server's name in the owner's format, put back over
// whatever server.cfg set every map. Set through the cvar, never a command
// line. When duels are turned off the match plugin names the server instead.
void SetServerName()
{
	ConVar hostname = FindConVar("hostname");
	if (hostname == null)
	{
		return;
	}
	char current[128];
	hostname.GetString(current, sizeof(current));
	if (!StrEqual(current, ".gg/your-invite | DUEL"))
	{
		hostname.SetString(".gg/your-invite | DUEL");
	}
}

public void OnEnableChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
	if (convar.BoolValue)
	{
		SetServerName();
	}
	if (!convar.BoolValue && StringToInt(oldValue) != 0)
	{
		SwitchOtherPluginsBackOn("were turned off");
	}
}

// This plugin is being unloaded: nothing is keeping the match plugin off any
// more, so it goes back on (10 Nov 2026). Before this, a server that stopped
// being a duel server ran without the match plugin until it was restarted.
public void OnPluginEnd()
{
	SwitchOtherPluginsBackOn("are being unloaded");
}

// The game's own rules for a duel server. The rounds are run by this plugin,
// so the game never ends a round, never respawns anyone by itself and has no
// buying, no bomb and no team balance.
void ApplyRules()
{
	SetCvar("mp_ignore_round_win_conditions", "1");
	SetCvar("mp_roundtime", "60");
	SetCvar("mp_roundtime_defuse", "60");
	SetCvar("mp_roundtime_hostage", "60");
	SetCvar("mp_freezetime", "0");
	SetCvar("mp_maxrounds", "0");
	SetCvar("mp_timelimit", "0");
	SetCvar("mp_warmuptime", "0");
	SetCvar("mp_do_warmup_period", "0");
	SetCvar("mp_respawn_on_death_t", "0");
	SetCvar("mp_respawn_on_death_ct", "0");
	SetCvar("mp_autoteambalance", "0");
	SetCvar("mp_limitteams", "0");
	SetCvar("mp_buytime", "0");
	SetCvar("mp_startmoney", "0");
	SetCvar("mp_maxmoney", "0");
	SetCvar("mp_death_drop_gun", "0");
	SetCvar("mp_death_drop_grenade", "0");
	SetCvar("mp_death_drop_defuser", "0");
	SetCvar("mp_give_player_c4", "0");
	SetCvar("mp_friendlyfire", "0");
	SetCvar("mp_teammates_are_enemies", "0");
	SetCvar("mp_free_armor", "0");
	SetCvar("mp_weapons_allow_map_placed", "0");
	SetCvar("mp_ct_default_primary", "");
	SetCvar("mp_t_default_primary", "");
	SetCvar("mp_ct_default_secondary", "");
	SetCvar("mp_t_default_secondary", "");
	SetCvar("mp_ct_default_grenades", "");
	SetCvar("mp_t_default_grenades", "");
	SetCvar("mp_force_pick_time", "1");
	SetCvar("mp_autokick", "0");
	SetCvar("mp_match_end_restart", "0");
	SetCvar("bot_quota", "0");
	SetCvar("sv_allow_votes", "0");
	SetCvar("sv_alltalk", "1");
	SetCvar("sv_deadtalk", "1");
	SetCvar("sv_talk_enemy_living", "1");
	SetCvar("sv_talk_enemy_dead", "1");
	ServerCommand("mp_warmup_end");
}

void SetCvar(const char[] name, const char[] value)
{
	ConVar cv = FindConVar(name);
	if (cv != null)
	{
		cv.SetString(value, true, false);
	}
}

/* ------------------------------------------------------------------ */
/* Small helpers                                                       */
/* ------------------------------------------------------------------ */

int FindDuel(const char[] id)
{
	for (int i = 0; i < MAX_DUELS; i++)
	{
		if (g_iState[i] != STATE_FREE && StrEqual(g_sDuelId[i], id))
		{
			return i;
		}
	}
	return -1;
}

int DuelOfSteam(const char[] steam)
{
	for (int i = 0; i < MAX_DUELS; i++)
	{
		if (g_iState[i] != STATE_FREE && (StrEqual(g_sSteam[i][0], steam) || StrEqual(g_sSteam[i][1], steam)))
		{
			return i;
		}
	}
	return -1;
}

int CountDuels()
{
	int n = 0;
	for (int i = 0; i < MAX_DUELS; i++)
	{
		if (g_iState[i] != STATE_FREE)
		{
			n++;
		}
	}
	return n;
}

bool IsSteam64(const char[] text)
{
	int len = strlen(text);
	if (len < 16 || len > 20)
	{
		return false;
	}
	for (int i = 0; i < len; i++)
	{
		if (!IsCharNumeric(text[i]))
		{
			return false;
		}
	}
	return true;
}

// One file per feature.
#include "honour_duels/otherplugins.sp"
#include "honour_duels/arenas.sp"
#include "honour_duels/hostcommands.sp"
#include "honour_duels/players.sp"
#include "honour_duels/rounds.sp"
#include "honour_duels/equipment.sp"
#include "honour_duels/endofduel.sp"
