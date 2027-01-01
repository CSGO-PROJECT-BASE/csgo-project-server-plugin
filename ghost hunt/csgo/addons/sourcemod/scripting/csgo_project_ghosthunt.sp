/*
 * CS:GO Project - Ghost Hunt (Halloween mode)
 *
 * Ghosts (T side) are knife only, fast, floaty, almost see-through and make
 * random ghostly sounds. Hunters (CT side) must survive the round timer.
 * A hunter who dies becomes a ghost. Ghosts who die come back after a few
 * seconds. Every few rounds is a Witching Hour round where the map goes
 * nearly black. Hunters who camp get haunted. No bomb, no hostages.
 *
 * Turns itself on for maps listed in
 *   addons/sourcemod/configs/csgo_project/ghosthunt_maps.txt
 * (csgop_gh_enable 2, the default), always (1) or never (0).
 *
 * Every server setting this mode changes is put back when the map ends.
 *
 * The match plugin (10 Nov 2026): on a Ghost Hunt map the CS:GO Project
 * match plugin is switched off (csgop_gh_stop_main 1), as before. It is now
 * switched back on when the next map is not a Ghost Hunt map, and when this
 * plugin is unloaded, so a server never stays without it. Only when it is in
 * this server's plugins folder (one moved to plugins/disabled stays off), and
 * never while the Honour Duels plugin is running with hd_enable 1 (that one
 * keeps the match plugin off on purpose).
 */

#pragma semicolon 1
#pragma newdecls required

// Working memory, in 4 byte cells (64 KB). Sending drops needs more than the
// compiler sets aside by itself, and running out would stop the plugin.
#pragma dynamic 16384

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <cstrike>
#undef REQUIRE_EXTENSIONS
#include <SteamWorks>   // optional: only needed for drops
#define REQUIRE_EXTENSIONS

#define GH_VERSION   "0.0.0"
#define TEAM_SPEC    1
#define TEAM_GHOST   2
#define TEAM_HUNTER  3
#define SND          "csgo_project/ghosthunt/"
#define PREFIX       " \x10[Ghost Hunt]\x01 "
#define MAX_SAMPLES  256

#define EF_BONEMERGE        1
#define EF_NOSHADOW         16
#define EF_NORECEIVESHADOW  64
#define EF_PARENT_ANIMATES  512

public Plugin myinfo =
{
	name        = "CS:GO Project Ghost Hunt",
	author      = "CS:GO Project",
	description = "Halloween infection mode: ghosts against hunters",
	version     = GH_VERSION,
	url         = "https://www.example.com/"
};

/* ------------------------------------------------------------------ */
/* Sounds                                                              */
/* ------------------------------------------------------------------ */

char g_sGhostSounds[][] =
{
	"boo2.wav", "boo3.wav",
	"moan1.wav", "moan2.wav", "wail1.wav",
	"whisper1.wav", "whisper2.wav",
	"laugh1.wav", "laugh3.wav",
	"child_laugh1.wav", "child_laugh2.wav", "child_laugh6.wav",
	"breath1.wav"
};

char g_sOtherSounds[][] =
{
	"witching_hour.wav", "haunted.wav", "lantern.wav", "turned.wav",
	"here_we_go_again.wav"
};

/* ------------------------------------------------------------------ */
/* Settings                                                            */
/* ------------------------------------------------------------------ */

ConVar cvVoteMaps, cvVoteSeconds, cvAllVoice;
ConVar cvEnable, cvAlpha, cvTwoGhostsAt, cvThreeGhostsAt, cvMinPlayers, cvMaxPlayers, cvRounds;
ConVar cvRoundMinutes, cvRespawn, cvGhostHealth, cvGhostSpeed, cvGhostGravity;
ConVar cvHitReveal, cvSoundMin, cvSoundMax;
ConVar cvCampRadius, cvCampWarn, cvCampGrace, cvCampDamage;
ConVar cvStandoffHunters, cvStandoffTime;
ConVar cvLanternEvery, cvLanternReveal, cvLanternHeal;
ConVar cvWitchingEvery, cvBrightFeel, cvBrightWitching, cvFog;
ConVar cvLastHunterHealth, cvRotate, cvQuipChance, cvStopMain, cvBots, cvTrace, cvAutoBhop;
bool  g_bForceWitch;
bool  g_bQuietMove[MAXPLAYERS + 1];   // a death caused by our own team move

/* ------------------------------------------------------------------ */
/* State                                                               */
/* ------------------------------------------------------------------ */

bool  g_bActive;          // mode is on for this map
bool  g_bFeelMap;         // a normal map that gets the Halloween look
bool  g_bRoundLive;       // between freeze end and round end
bool  g_bRoundOver;       // round already ended, waiting for the next one
bool  g_bWitching;        // this round is a Witching Hour round
bool  g_bStandoff;        // final standoff, camping allowed
bool  g_bLastHunterDone;
bool  g_bCounting;        // this round counts towards the match
bool  g_bHasDmSpawns;     // the map has deathmatch spawn points
int   g_iRoundsAll;       // every round, practice or not (for Witching Hour)
int   g_iSurvived[MAXPLAYERS + 1];   // rounds survived as a hunter this match
int   g_iSavedFrags[MAXPLAYERS + 1];
int   g_iSavedDeaths[MAXPLAYERS + 1];
bool  g_bScoreSaved[MAXPLAYERS + 1];
int   g_iTeamWins[4];                 // the match score we show, by team
bool  g_bMatchOver;
char  g_sNextMap[PLATFORM_MAX_PATH];  // where the match end goes, set by the map vote
bool  g_bMapVoteStarted;
int   g_iRoundSerial;
int   g_iRoundsPlayed;
float g_fRoundEndsAt;
float g_fNextLantern;

ArrayList g_hMaps;        // all Ghost Hunt maps (lower case)
ArrayList g_hFeelMaps;    // the normal maps that get the Halloween look
StringMap g_hSavedCvars;

float g_fSamples[MAX_SAMPLES][3];
float g_fSpawnSpots[MAX_SAMPLES][3];
int   g_iSpawnSpotCount;
int   g_iSampleCount, g_iSampleNext;

int   g_iLanternSprite = INVALID_ENT_REFERENCE;
int   g_iLanternLight  = INVALID_ENT_REFERENCE;
float g_fLanternPos[3];
float g_fLanternGone;

int   g_iMapFog   = INVALID_ENT_REFERENCE;   // the map's own fog
int   g_iFogFeel  = INVALID_ENT_REFERENCE;
int   g_iFogWitch = INVALID_ENT_REFERENCE;
int   g_iToneFeel  = INVALID_ENT_REFERENCE;
int   g_iToneWitch = INVALID_ENT_REFERENCE;
int   g_iCCFeel    = INVALID_ENT_REFERENCE;   // colour correction: the main darkening
int   g_iCCWitch   = INVALID_ENT_REFERENCE;
#define CC_FEEL  "materials/correction/ghosthunt_dark.raw"
#define CC_WITCH "materials/correction/ghosthunt_witching.raw"

float g_fAnchor[MAXPLAYERS + 1][3];
int   g_iCampSeconds[MAXPLAYERS + 1];
bool  g_bHaunted[MAXPLAYERS + 1];
float g_fNextHauntSound[MAXPLAYERS + 1];
float g_fNextGhostSound[MAXPLAYERS + 1];
float g_fSolidUntil[MAXPLAYERS + 1];
float g_fRevealUntil[MAXPLAYERS + 1];
int   g_iGlowRef[MAXPLAYERS + 1] = { INVALID_ENT_REFERENCE, ... };
int   g_iGhostStarts[MAXPLAYERS + 1];

/* ------------------------------------------------------------------ */
/* Start up                                                            */
/* ------------------------------------------------------------------ */

void Trace(const char[] fmt, any ...)
{
	if (cvTrace == null || !cvTrace.BoolValue)
	{
		return;
	}
	char buf[256];
	VFormat(buf, sizeof(buf), fmt, 2);
	PrintToServer("[GH] %.2f %s", GetEngineTime(), buf);
}

// Sets up Ghost Hunt.
public void OnPluginStart()
{
	GD_OnPluginStart();
	CreateConVar("csgop_gh_version", GH_VERSION, "Ghost Hunt version", FCVAR_NOTIFY | FCVAR_DONTRECORD);

	cvEnable           = CreateConVar("csgop_gh_enable", "2", "0 off, 1 always on, 2 on for maps in ghosthunt_maps.txt", _, true, 0.0, true, 2.0);
	cvAlpha            = CreateConVar("csgop_gh_alpha", "31", "How visible ghosts are, 0 to 255 (31 is about 12 percent)", _, true, 0.0, true, 255.0);
	cvTwoGhostsAt      = CreateConVar("csgop_gh_two_ghosts_at", "9", "Two starting ghosts from this many players", _, true, 2.0);
	cvThreeGhostsAt    = CreateConVar("csgop_gh_three_ghosts_at", "12", "Three starting ghosts from this many players", _, true, 2.0);
	cvMinPlayers       = CreateConVar("csgop_gh_min_players", "5", "Rounds only count towards the match once this many are playing", _, true, 2.0);
	cvMaxPlayers       = CreateConVar("csgop_gh_max_players", "15", "Most players allowed on the server", _, true, 2.0, true, 64.0);
	cvRounds           = CreateConVar("csgop_gh_rounds", "10", "Rounds in a Ghost Hunt match", _, true, 1.0);
	cvRoundMinutes     = CreateConVar("csgop_gh_round_minutes", "3", "Round length in minutes", _, true, 1.0);
	cvRespawn          = CreateConVar("csgop_gh_respawn", "5", "Seconds before a ghost comes back", _, true, 0.0);
	cvGhostHealth      = CreateConVar("csgop_gh_ghost_health", "100", "Ghost health", _, true, 1.0);
	cvGhostSpeed       = CreateConVar("csgop_gh_ghost_speed", "1.25", "Ghost speed (1 is normal)", _, true, 0.5, true, 3.0);
	cvGhostGravity     = CreateConVar("csgop_gh_ghost_gravity", "0.6", "Ghost gravity (1 is normal)", _, true, 0.1, true, 2.0);
	cvHitReveal        = CreateConVar("csgop_gh_hit_reveal", "1.0", "Seconds a ghost shows fully after hitting someone", _, true, 0.0);
	cvSoundMin         = CreateConVar("csgop_gh_sound_min", "6", "Fewest seconds between a ghost's sounds", _, true, 1.0);
	cvSoundMax         = CreateConVar("csgop_gh_sound_max", "14", "Most seconds between a ghost's sounds", _, true, 1.0);
	cvCampRadius       = CreateConVar("csgop_gh_camp_radius", "300", "Hunters must move further than this to not count as camping", _, true, 50.0);
	cvCampWarn         = CreateConVar("csgop_gh_camp_warn", "15", "Seconds in one spot before the warning", _, true, 1.0);
	cvCampGrace        = CreateConVar("csgop_gh_camp_grace", "5", "Seconds after the warning before the haunting", _, true, 0.0);
	cvCampDamage       = CreateConVar("csgop_gh_camp_damage", "5", "Health lost each second while haunted", _, true, 0.0);
	cvStandoffHunters  = CreateConVar("csgop_gh_standoff_hunters", "2", "Camping rule stops once this many hunters or fewer are left", _, true, 0.0);
	cvStandoffTime     = CreateConVar("csgop_gh_standoff_time", "45", "Camping rule stops in the last this many seconds", _, true, 0.0);
	cvLanternEvery     = CreateConVar("csgop_gh_lantern_every", "25", "Seconds between soul lanterns (0 turns them off)", _, true, 0.0);
	cvLanternReveal    = CreateConVar("csgop_gh_lantern_reveal", "3", "Seconds a soul lantern shows every ghost through walls", _, true, 0.0);
	cvLanternHeal      = CreateConVar("csgop_gh_lantern_heal", "15", "Health a soul lantern gives", _, true, 0.0);
	cvWitchingEvery    = CreateConVar("csgop_gh_witching_every", "3", "Every this many rounds is a Witching Hour round (0 turns it off)", _, true, 0.0);
	cvBrightFeel       = CreateConVar("csgop_gh_brightness_feel", "0.4", "How bright the normal maps given the Halloween look are (1.0 normal, lower is darker)", _, true, 0.05, true, 2.0);
	cvBrightWitching   = CreateConVar("csgop_gh_brightness_witching", "0.2", "How bright Witching Hour rounds are (1.0 normal, lower is darker)", _, true, 0.05, true, 2.0);
	cvFog              = CreateConVar("csgop_gh_fog", "1", "1 adds Halloween fog on normal maps and in Witching Hour", _, true, 0.0, true, 1.0);
	cvLastHunterHealth = CreateConVar("csgop_gh_last_hunter_health", "150", "Health the last hunter alive is given", _, true, 1.0);
	cvStopMain         = CreateConVar("csgop_gh_stop_main", "1", "1 switches the main CS:GO Project plugin off while Ghost Hunt is on (its ready up and knife round would break the mode)", _, true, 0.0, true, 1.0);
	cvQuipChance       = CreateConVar("csgop_gh_quip_chance", "1", "Percent chance each hunter says the round start line", _, true, 0.0, true, 100.0);
	cvRotate           = CreateConVar("csgop_gh_rotate", "1", "1 changes to another Ghost Hunt map when the match ends", _, true, 0.0, true, 1.0);
	cvVoteMaps         = CreateConVar("csgop_gh_vote_maps", "5", "How many maps to offer in the end of match map vote (0 skips the vote and picks one at random)", _, true, 0.0, true, 8.0);
	cvVoteSeconds      = CreateConVar("csgop_gh_vote_seconds", "20", "How long the end of match map vote stays open", _, true, 5.0, true, 40.0);

	cvBots             = CreateConVar("csgop_gh_bots", "0", "For testing: fill the server with bots up to this many players (0 = no bots)", _, true, 0.0, true, 15.0);
	cvBots.AddChangeHook(OnBotsChanged);
	cvAllVoice         = CreateConVar("csgop_gh_all_voice", "1", "1 lets everyone hear everyone on voice too, ghosts, hunters, dead and spectators (text chat is always for everyone)", _, true, 0.0, true, 1.0);
	cvAutoBhop         = CreateConVar("csgop_gh_ghost_autobhop", "1", "1 lets ghosts bunny hop by holding jump", _, true, 0.0, true, 1.0);
	cvTrace            = CreateConVar("csgop_gh_trace", "1", "1 prints each Ghost Hunt step in the server console (for finding crashes)", _, true, 0.0, true, 1.0);

	AutoExecConfig(true, "ghosthunt");   // cfg/sourcemod/ghosthunt.cfg

	// Admin test helpers
	RegAdminCmd("sm_gh_ghost",    Cmd_TestGhost,    ADMFLAG_SLAY, "Ghost Hunt test: turn yourself into a ghost now");
	RegAdminCmd("sm_gh_hunter",   Cmd_TestHunter,   ADMFLAG_SLAY, "Ghost Hunt test: turn yourself into a hunter now");
	RegAdminCmd("sm_gh_witching", Cmd_TestWitching, ADMFLAG_SLAY, "Ghost Hunt test: make the next round a Witching Hour round");
	RegAdminCmd("sm_gh_lantern",  Cmd_TestLantern,  ADMFLAG_SLAY, "Ghost Hunt test: put a soul lantern in front of you");
	RegAdminCmd("sm_gh_quip",     Cmd_TestQuip,     ADMFLAG_SLAY, "Ghost Hunt test: play the round start line now");
	RegAdminCmd("sm_gh_mapvote",  Cmd_TestMapVote,  ADMFLAG_SLAY, "Ghost Hunt test: start the next map vote now (the map only changes when the match ends)");

	g_hMaps       = new ArrayList(ByteCountToCells(PLATFORM_MAX_PATH));
	g_hFeelMaps   = new ArrayList(ByteCountToCells(PLATFORM_MAX_PATH));
	g_hSavedCvars = new StringMap();

	HookEvent("round_prestart",   Event_RoundPreStart, EventHookMode_Pre);
	HookEvent("round_start",      Event_RoundStart);
	HookEvent("round_freeze_end", Event_FreezeEnd);
	HookEvent("round_end",        Event_RoundEnd);
	HookEvent("player_spawn",     Event_PlayerSpawn);
	HookEvent("player_death",     Event_PlayerDeathPre, EventHookMode_Pre);
	HookEvent("player_death",     Event_PlayerDeath);

	AddCommandListener(Cmd_JoinTeam, "jointeam");
	AddCommandListener(Cmd_Drop, "drop");
	AddNormalSoundHook(Hook_Sound);

	CreateTimer(0.5, Timer_Tick, _, TIMER_REPEAT);
	CreateTimer(1.0, Timer_Afk, _, TIMER_REPEAT);

	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i))
		{
			OnClientPutInServer(i);
		}
	}
}

// Runs when a map starts: sky, sounds and models.
public void OnMapStart()
{
	ResetMapState();
	GD_OnMatchReset();
	LoadMapList();

	// Night sky as early as possible: players load the sky with the map, so
	// setting it later (once the settings have run) was sometimes too late
	{
		char now[PLATFORM_MAX_PATH];
		CurrentMapName(now, sizeof(now));
		if (cvEnable.IntValue != 0 && g_hFeelMaps.FindString(now) != -1)
		{
			ForceCvar("sv_skyname", "sky_csgo_night02");
		}
	}

	g_bHasDmSpawns = (FindEntityByClassname(-1, "info_deathmatch_spawn") != -1);
	g_iSpawnSpotCount = 0;
	static const char spawnClasses[][] = { "info_player_terrorist", "info_player_counterterrorist", "info_deathmatch_spawn" };
	for (int c = 0; c < sizeof(spawnClasses); c++)
	{
		int sp = -1;
		while ((sp = FindEntityByClassname(sp, spawnClasses[c])) != -1 && g_iSpawnSpotCount < MAX_SAMPLES)
		{
			if (HasEntProp(sp, Prop_Data, "m_bEnabled") && GetEntProp(sp, Prop_Data, "m_bEnabled") == 0)
			{
				continue;
			}
			GetEntPropVector(sp, Prop_Send, "m_vecOrigin", g_fSpawnSpots[g_iSpawnSpotCount]);
			g_iSpawnSpotCount++;
		}
	}

	int fog = FindEntityByClassname(-1, "env_fog_controller");
	g_iMapFog = (fog != -1) ? EntIndexToEntRef(fog) : INVALID_ENT_REFERENCE;

	// Settle on/off later, once the settings file has run. Load the sounds now
	// for any map that could use them.
	char map[PLATFORM_MAX_PATH];
	CurrentMapName(map, sizeof(map));
	if (cvEnable.IntValue == 0 && g_hMaps.FindString(map) == -1)
	{
		return;
	}
	if (cvEnable.IntValue != 1 && g_hMaps.FindString(map) == -1)
	{
		return;
	}

	char path[PLATFORM_MAX_PATH];
	int table = FindStringTable("soundprecache");
	for (int i = 0; i < sizeof(g_sGhostSounds); i++)
	{
		FormatEx(path, sizeof(path), "sound/%s%s", SND, g_sGhostSounds[i]);
		AddFileToDownloadsTable(path);
		FormatEx(path, sizeof(path), "*%s%s", SND, g_sGhostSounds[i]);
		AddToStringTable(table, path);
	}
	for (int i = 0; i < sizeof(g_sOtherSounds); i++)
	{
		FormatEx(path, sizeof(path), "sound/%s%s", SND, g_sOtherSounds[i]);
		AddFileToDownloadsTable(path);
		FormatEx(path, sizeof(path), "*%s%s", SND, g_sOtherSounds[i]);
		AddToStringTable(table, path);
	}
	PrecacheModel("sprites/glow01.vmt", true);
	AddFileToDownloadsTable(CC_FEEL);
	AddFileToDownloadsTable(CC_WITCH);
}

// Runs when the settings were read: turns the match plugin off and sets the
// rules.
public void OnConfigsExecuted()
{
	DecideActive();
	if (g_bActive && cvStopMain.BoolValue)
	{
		StopMainPlugin();
		// Once more a moment later: if this plugin was just reloaded, the main
		// plugin it switched back on when it was unloaded is only loading now.
		CreateTimer(1.0, Timer_StopMainPlugin, _, TIMER_FLAG_NO_MAPCHANGE);
	}
	else
	{
		// Not a Ghost Hunt map (or csgop_gh_stop_main 0): the main plugin must
		// be running again.
		StartMainPlugin("this map is not a Ghost Hunt map");
	}
	if (g_bActive)
	{
		if (g_bFeelMap)
		{
			ForceCvar("sv_skyname", "sky_csgo_night02");
		}
		ApplyRules();
		GD_OnConfigsExecuted();
	}
}

public void OnMapEnd()
{
	RestoreCvars();
	g_bActive = false;
}

public void OnPluginEnd()
{
	// Nothing keeps the main plugin off once Ghost Hunt is gone (10 Nov 2026).
	StartMainPlugin("Ghost Hunt is being unloaded");
	RestoreCvars();
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i))
		{
			RemoveGlow(i);
			MakeNormal(i);
		}
	}
}

// Puts every counter of the map back to the start.
void ResetMapState()
{
	g_bRoundLive      = false;
	g_bRoundOver      = false;
	g_bWitching       = false;
	g_bStandoff       = false;
	g_bLastHunterDone = false;
	g_bCounting       = false;
	g_bHasDmSpawns    = false;
	g_iRoundsAll      = 0;
	g_bMatchOver      = false;
	g_sNextMap[0]     = '\0';
	g_bMapVoteStarted = false;
	g_iRoundsPlayed   = 0;
	g_iSampleCount    = 0;
	g_iSampleNext     = 0;
	g_iLanternSprite  = INVALID_ENT_REFERENCE;
	g_iLanternLight   = INVALID_ENT_REFERENCE;
	g_iMapFog         = INVALID_ENT_REFERENCE;
	g_iFogFeel        = INVALID_ENT_REFERENCE;
	g_iFogWitch       = INVALID_ENT_REFERENCE;
	g_iToneFeel       = INVALID_ENT_REFERENCE;
	g_iToneWitch      = INVALID_ENT_REFERENCE;
	g_iCCFeel         = INVALID_ENT_REFERENCE;
	g_iCCWitch        = INVALID_ENT_REFERENCE;
	for (int i = 1; i <= MaxClients; i++)
	{
		g_iGlowRef[i] = INVALID_ENT_REFERENCE;
	}
}

/* ------------------------------------------------------------------ */
/* Clients                                                             */
/* ------------------------------------------------------------------ */

public void OnClientPutInServer(int client)
{
	g_iGhostStarts[client] = 0;
	g_bScoreSaved[client] = false;
	g_iSurvived[client] = 0;
	ClearClient(client);
	Afk_ClearClient(client);
	SDKHook(client, SDKHook_OnTakeDamage, Hook_TakeDamage);
	// No weapon pickup or equip hooks: they run inside the game's own spawn and
	// give-item code. Ghost weapons are checked from the half-second tick instead.
	SDKHook(client, SDKHook_PostThinkPost, Hook_PostThinkPost);
}

// A player is in: is there still a place?
public void OnClientPostAdminCheck(int client)
{
	if (!g_bActive || IsFakeClient(client) || IsClientSourceTV(client))
	{
		return;
	}
	int humans = 0;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientConnected(i) && !IsFakeClient(i) && !IsClientSourceTV(i))
		{
			humans++;
		}
	}
	if (humans > cvMaxPlayers.IntValue)
	{
		KickClient(client, "Ghost Hunt is full (%d players). Try again in a minute", cvMaxPlayers.IntValue);
		return;
	}
	GD_OnPlayerReady(client);   // their membership and today's drop count, for the end of match drops
}

public void OnClientDisconnect(int client)
{
	RemoveGlow(client);
	ClearClient(client);
}

void ClearClient(int client)
{
	g_iCampSeconds[client]    = 0;
	g_bHaunted[client]        = false;
	g_fSolidUntil[client]     = 0.0;
	g_fRevealUntil[client]    = 0.0;
	g_fNextGhostSound[client] = 0.0;
}

bool IsWarmup()
{
	return GameRules_GetProp("m_bWarmupPeriod") == 1;
}

bool InPlay()
{
	return g_bActive && !g_bMatchOver && !IsWarmup();
}

bool IsGhost(int client)
{
	return client > 0 && client <= MaxClients && IsClientInGame(client)
		&& IsPlayerAlive(client) && GetClientTeam(client) == TEAM_GHOST;
}

bool IsHunter(int client)
{
	return client > 0 && client <= MaxClients && IsClientInGame(client)
		&& IsPlayerAlive(client) && GetClientTeam(client) == TEAM_HUNTER;
}

int CountAlive(int team)
{
	int n = 0;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i) && IsPlayerAlive(i) && GetClientTeam(i) == team)
		{
			n++;
		}
	}
	return n;
}

int CountOnTeam(int team)
{
	int n = 0;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i) && GetClientTeam(i) == team)
		{
			n++;
		}
	}
	return n;
}

int CountPlaying()
{
	return CountOnTeam(TEAM_GHOST) + CountOnTeam(TEAM_HUNTER);
}

/* ------------------------------------------------------------------ */
/* The main tick: ghost sounds, see-through level, camping, lanterns   */
/* ------------------------------------------------------------------ */

// The heartbeat: ghosts, glows and lanterns.
public Action Timer_Tick(Handle timer)
{
	if (!g_bActive)
	{
		return Plugin_Continue;
	}

	if (IsWarmup())
	{
		static float s_lastWarmupEnd;
		if (GetGameTime() - s_lastWarmupEnd > 5.0 || GetGameTime() < s_lastWarmupEnd)
		{
			s_lastWarmupEnd = GetGameTime();
			ServerCommand("mp_warmup_end");   // Ghost Hunt has no warmup
		}
		return Plugin_Continue;
	}

	if (!InPlay())
	{
		return Plugin_Continue;
	}

	float now = GetGameTime();

	// Everyone left: the next people start a fresh match
	if (CountPlaying() == 0 && (g_iRoundsPlayed > 0 || g_bCounting))
	{
		g_iRoundsPlayed = 0;
		g_bCounting = false;
		g_bRoundLive = false;
		GD_OnMatchReset();
		g_iTeamWins[TEAM_GHOST] = 0;
		g_iTeamWins[TEAM_HUNTER] = 0;
		ShowTeamScores();
		return Plugin_Continue;
	}

	// A round that never went live (too few players at the start) would never end
	// on its own, so end it as a draw once enough players are here.
	if (!g_bRoundLive && !g_bRoundOver && GameRules_GetProp("m_bFreezePeriod") == 0 && CountPlaying() >= 2)
	{
		g_bRoundOver = true;
		EndRoundWith("EndRound_Draw", 3.0);
		PrintToChatAll("%sEnough players are here now. Starting a fresh round.", PREFIX);
		return Plugin_Continue;
	}

	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i) || !IsPlayerAlive(i))
		{
			continue;
		}
		int team = GetClientTeam(i);
		if (team == TEAM_GHOST)
		{
			GhostTick(i, now);
		}
		else if (team == TEAM_HUNTER)
		{
			HunterTick(i, now);
		}
	}

	if (!g_bRoundLive)
	{
		return Plugin_Continue;
	}

	// Ghosts all left the server: turn a random hunter
	if (CountOnTeam(TEAM_GHOST) == 0 && CountAlive(TEAM_HUNTER) >= 2)
	{
		int pick = RandomAliveHunter();
		if (pick > 0)
		{
			MovePlayer(pick, TEAM_GHOST, true);
			PrintToChatAll("%sThe ghosts left, so \x10%N\x01 has been turned.", PREFIX, pick);
		}
	}

	// Final standoff
	float left = g_fRoundEndsAt - now;
	if (!g_bStandoff && (CountAlive(TEAM_HUNTER) <= cvStandoffHunters.IntValue || left <= cvStandoffTime.FloatValue))
	{
		g_bStandoff = true;
		for (int i = 1; i <= MaxClients; i++)
		{
			g_bHaunted[i] = false;
			g_iCampSeconds[i] = 0;
		}
		PrintToChatAll("%s\x02FINAL STANDOFF.\x01 Hunters can hold their ground now.", PREFIX);
	}

	LanternTick(now);
	CheckRoundState();

	if (g_bRoundLive && now >= g_fRoundEndsAt)
	{
		EndRound(TEAM_HUNTER);
	}
	return Plugin_Continue;
}

int RandomAliveHunter()
{
	int list[MAXPLAYERS + 1], n = 0;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsHunter(i))
		{
			list[n++] = i;
		}
	}
	return n > 0 ? list[GetRandomInt(0, n - 1)] : 0;
}

// One file per feature. The order does not matter, except that drops.sp comes
#include "ghosthunt/mainplugin.sp"
#include "ghosthunt/maplist.sp"
#include "ghosthunt/rules.sp"
#include "ghosthunt/teams.sp"
#include "ghosthunt/rounds.sp"
#include "ghosthunt/mapvote.sp"
#include "ghosthunt/spawning.sp"
#include "ghosthunt/ghosts.sp"
#include "ghosthunt/hunters.sp"
#include "ghosthunt/infection.sp"
#include "ghosthunt/afk.sp"
#include "ghosthunt/weapons.sp"
#include "ghosthunt/lanterns.sp"
#include "ghosthunt/reveal.sp"
#include "ghosthunt/look.sp"
#include "ghosthunt/testing.sp"
#include "ghosthunt/drops.sp"
#include "ghosthunt/drops_roles.sp"
#include "ghosthunt/drops_grant.sp"
#include "ghosthunt/drops_send.sp"
#include "ghosthunt/drops_admin.sp"
