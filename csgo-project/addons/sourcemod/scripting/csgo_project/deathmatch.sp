/**
 * Deathmatch warm up server (25 Oct 2026).
 *
 * Server 5 always runs deathmatch, so players can warm up on it while the
 * launcher is searching for their match. It is listed on the launcher's
 * Servers tab as a casual server (casual_server= in the host's
 * csgo_project_casual_servers.cfg), which takes it out of the match pool
 * and lets players join it while they are queueing. When their match is
 * found, the launcher's Connect moves the open game over to the match server.
 *
 * How it switches on: by itself, whenever the server is running the game's
 * own deathmatch mode (game_type 1, game_mode 2 in the start command). Every
 * other server runs competitive, so nothing here ever runs on them. There is
 * no setting to put in a server.cfg (casual.sp explains why a setting that
 * server.cfg and the plugin's own cfg disagree on flips on every map load).
 * csgop_dm_auto 0 stops it, for testing.
 *
 * What the deathmatch server is:
 *   - No warmup. Every map is one csgop_dm_minutes (10) minute game of
 *     deathmatch, free for all (csgop_dm_ffa 1) so you can shoot anybody.
 *   - The game's own deathmatch rules for the rest: instant respawn, random
 *     spawns.
 *   - 2 Nov 2026: the buy menu works (it had none since spawn protection was
 *     turned off), guns are free, and every gun a player picks is saved so
 *     they spawn with it every time. See "Buy menu and saved guns" below.
 *   - Only our normal competitive maps (csgop_dm_maps).
 *   - Map vote at the end of every game: csgop_dm_vote_at (30) seconds before
 *     the time runs out, everybody gets a vote for the next map, five maps
 *     from the list picked at random (never the map just played). It stays
 *     open csgop_dm_vote_time (20) seconds, so it is settled before the end of
 *     game scoreboard comes up. The winner loads csgop_dm_end_delay (10)
 *     seconds after the game ends. Nobody voting = the first map offered.
 *   - Bots fill the server up to csgop_dm_bots (6) players while it is quiet,
 *     so there is something to shoot on your own, and leave one by one as
 *     real players join. 0 = never any bots.
 *   - Counts for nothing: like casual.sp, the match plugin stays in its "no
 *     match loaded" state, which sends no results, no Elo, no drops and no
 *     mission progress, and a match config sent here is refused.
 *   - 27 Oct 2026: a saved match left on the server (server 5's folder was
 *     copied from server 1, and a match the host sent before the server was
 *     taken out of the match pool is saved too) is thrown away on every map
 *     load and never brought back. That saved match is what told players
 *     "You are not part of this match" and asked them to ready up.
 *   - 27 Oct 2026: players are put on a team by themselves when they join
 *     (no team menu), and up to csgop_dm_max_players (20) players fit.
 *
 * Lent out for a match (9 Dec 2026). When every match server is busy and
 * enough players are searching to fill a match, the matchmaking host lends
 * this server out for one match:
 *   - "csgop_dm_lend" (no number) only answers "csgop_dm_lend: ready", so the
 *     host knows this plugin can be lent.
 *   - "csgop_dm_lend 1" comes just before the match config. The deathmatch
 *     rules stand aside, the players here are told a match is coming, and the
 *     match loads like on any match server: the plugin switches the game to
 *     competitive and reloads the map (ApplyEngineGameMode in gamemode.sp).
 *     The deathmatch settings the competitive server cfg does not cover
 *     (free for all, random spawns, respawning and so on) are put back to
 *     normal on that map load. If no match arrives within 90 seconds, the
 *     deathmatch rules come back.
 *   - "csgop_dm_return <map>" comes once the match is over and the server is
 *     empty: it switches the game back to deathmatch and loads the map. While
 *     a match is still loaded it answers "busy" and changes nothing.
 */

#define DM_MAX_VOTE_MAPS 5
// Buy menu and saved guns (2 Nov 2026), see deathmatch_buymenu.sp.
#define DM_SLOT_PRIMARY 0
#define DM_SLOT_SECONDARY 1
#define DM_MONEY 16000

ConVar g_DMAutoCvar;
ConVar g_DMMinutesCvar;
ConVar g_DMFfaCvar;
ConVar g_DMMapsCvar;
ConVar g_DMVoteAtCvar;
ConVar g_DMVoteTimeCvar;
ConVar g_DMEndDelayCvar;
ConVar g_DMBotsCvar;
ConVar g_DMMaxPlayersCvar;

bool g_DMVoteStarted = false;
bool g_DMGameOver = false;
char g_DMNextMap[PLATFORM_MAX_PATH];
// Lent out for a match (9 Dec 2026): set by "csgop_dm_lend 1", cleared when
// deathmatch loads again. g_DMWasOn: the deathmatch rules were set on an
// earlier map, so they need undoing when a match map loads here.
bool g_DMLent = false;
bool g_DMWasOn = false;
char g_DMReturnMap[PLATFORM_MAX_PATH];

/** True when the game is in its deathmatch mode (game_type 1 / game_mode 2), lent or not. */
bool DM_ModeIsDeathmatch() {
  ConVar gameType = FindConVar("game_type");
  ConVar gameMode = FindConVar("game_mode");
  return gameType != null && gameMode != null && gameType.IntValue == 1 && gameMode.IntValue == 2;
}

/**
 * True when this server is the deathmatch server (game_type 1 / game_mode 2)
 * and has not been lent out for a match.
 */
bool DM_IsOn() {
  if (g_DMAutoCvar == null || !g_DMAutoCvar.BoolValue || g_DMLent) {
    return false;
  }
  return DM_ModeIsDeathmatch();
}

// Sets up deathmatch.
void DM_OnPluginStart() {
  g_DMAutoCvar = CreateConVar("csgop_dm_auto", "1",
      "1 = when the server runs the game's deathmatch mode (game_type 1, game_mode 2) it is the deathmatch "
      ... "warm up server: 10 minute games, map vote at the end, no matches. 0 = leave deathmatch alone.",
      _, true, 0.0, true, 1.0);
  g_DMMinutesCvar = CreateConVar("csgop_dm_minutes", "10",
      "Deathmatch server: minutes in one game before the map vote and map change.", _, true, 2.0, true, 60.0);
  g_DMFfaCvar = CreateConVar("csgop_dm_ffa", "1",
      "Deathmatch server: 1 = free for all (shoot anybody), 0 = team deathmatch.", _, true, 0.0, true, 1.0);
  g_DMMapsCvar = CreateConVar("csgop_dm_maps",
      "de_mirage,de_dust2,de_ancient,de_anubis,de_inferno,de_overpass,de_nuke,de_cache,de_train",
      "Deathmatch server: the maps it plays and votes between (comma separated). Maps the server does not "
      ... "have are left out.");
  g_DMVoteAtCvar = CreateConVar("csgop_dm_vote_at", "30",
      "Deathmatch server: the map vote opens when this many seconds of the game are left.",
      _, true, 10.0, true, 120.0);
  g_DMVoteTimeCvar = CreateConVar("csgop_dm_vote_time", "20",
      "Deathmatch server: seconds the map vote stays open.", _, true, 5.0, true, 60.0);
  g_DMEndDelayCvar = CreateConVar("csgop_dm_end_delay", "10",
      "Deathmatch server: seconds the end of game scoreboard shows before the next map loads.",
      _, true, 3.0, true, 30.0);
  g_DMBotsCvar = CreateConVar("csgop_dm_bots", "6",
      "Deathmatch server: bots fill the server up to this many players while it is quiet and leave as "
      ... "real players join. 0 = no bots.", _, true, 0.0, true, 15.0);
  g_DMMaxPlayersCvar = CreateConVar("csgop_dm_max_players", "20",
      "Deathmatch server: how many players the server shows and lets in. The real number of slots comes from "
      ... "-maxplayers_override in the server's start command, so keep the two the same.", _, true, 2.0, true, 64.0);

  // The deathmatch server never takes a match.
  AddCommandListener(DM_BlockMatchLoad, "csgop_loadmatch");
  AddCommandListener(DM_BlockMatchLoad, "csgop_loadmatch_url");
  AddCommandListener(DM_BlockMatchLoad, "csgop_loadmatch_external");
  AddCommandListener(DM_BlockMatchLoad, "csgop_creatematch");

  // Lent out for a match when every match server is full (9 Dec 2026).
  RegServerCmd("csgop_dm_lend", DM_Command_Lend,
      "Matchmaking host only. No number: answers whether this plugin can be lent. 1: lend this deathmatch "
      ... "server for the match config that follows.");
  RegServerCmd("csgop_dm_return", DM_Command_Return,
      "Matchmaking host only. csgop_dm_return <map>: back to deathmatch on that map once a lent match is over.");

  HookEvent("cs_win_panel_match", DM_Event_GameOver, EventHookMode_PostNoCopy);
  // Players go straight onto a team when they join (27 Oct 2026).
  HookEvent("player_connect_full", DM_Event_ConnectFull, EventHookMode_Post);
  // Buy menu and saved guns (2 Nov 2026).
  DM_BuyOnPluginStart();
}

/**
 * Throws away any match the server is holding or has saved (27 Oct 2026).
 * The deathmatch server never runs a match, so anything here is left over:
 * a saved match file copied over with server 1's folder, or a match the host
 * sent before this server was taken out of the match pool. Nothing is sent
 * to the host, because a left over match may belong to another server.
 */
void DM_DropLeftoverMatch() {
  DeleteSeriesStateFile();
  if (g_GameState == ContState_None) {
    return;
  }
  LogMessage("[CS:GO Project] Deathmatch server: threw away a left over match (state %s). "
             ... "This server never runs matches.", g_StateNames[view_as<int>(g_GameState)]);
  StopDemoRecording();
  StopRoundBackups();
  ClearMatchWhitelist();
  g_PendingWhitelistClear = false;
  ChangeState(ContState_None);
  ResetMatchData();
}

/** Puts a player who has just joined onto a team, so nobody has to pick one. */
public void DM_Event_ConnectFull(Event event, const char[] name, bool dontBroadcast) {
  if (!DM_IsOn()) {
    return;
  }
  int client = GetClientOfUserId(event.GetInt("userid"));
  if (client <= 0 || IsFakeClient(client)) {
    return;
  }
  // A short wait so the game has finished its own join first (and the
  // one team change a second limit in serverguard.sp is not hit).
  CreateTimer(1.5, DM_Timer_AutoJoin, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
}

public Action DM_Timer_AutoJoin(Handle timer, int userid) {
  int client = GetClientOfUserId(userid);
  if (client <= 0 || !IsClientInGame(client) || IsFakeClient(client) || !DM_IsOn()) {
    return Plugin_Stop;
  }
  if (GetClientTeam(client) >= CS_TEAM_T) {
    return Plugin_Stop;  // already on a team (the game's own auto assign got there first)
  }
  // The side with fewer players; the game spawns them straight away.
  int t = GetTeamClientCount(CS_TEAM_T);
  int ct = GetTeamClientCount(CS_TEAM_CT);
  int team = (t < ct) ? CS_TEAM_T : (ct < t ? CS_TEAM_CT : (GetRandomInt(0, 1) == 0 ? CS_TEAM_T : CS_TEAM_CT));
  ChangeClientTeam(client, team);
  if (!IsPlayerAlive(client)) {
    CS_RespawnPlayer(client);
  }
  return Plugin_Stop;
}

public Action DM_BlockMatchLoad(int client, const char[] command, int argc) {
  if (!DM_IsOn()) {
    return Plugin_Continue;
  }
  LogMessage("[CS:GO Project] Refused \"%s\": this is the deathmatch warm up server and never takes a match. "
             ... "If a matchmaking host sent it, list this server as casual_server= on the host, not server=.",
             command);
  if (client > 0 && IsClientInGame(client)) {
    ReplyToCommand(client, "[CS:GO Project] This is the deathmatch server; it does not load matches.");
  }
  return Plugin_Handled;
}

void DM_OnMapStart() {
  // Deathmatch has loaded again: a lend that was on is over.
  if (DM_ModeIsDeathmatch()) {
    g_DMLent = false;
  }
  g_DMVoteStarted = false;
  g_DMGameOver = false;
  g_DMNextMap[0] = '\0';
  // Checks the clock once a second for the map vote. Cheap, and it does
  // nothing at all on a server that is not the deathmatch server.
  CreateTimer(1.0, DM_Timer_Clock, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
}

void DM_SetInt(const char[] name, int value) {
  ConVar cv = FindConVar(name);
  if (cv != null) {
    cv.SetInt(value);
  }
}

static void DM_SetString(const char[] name, const char[] value) {
  ConVar cv = FindConVar(name);
  if (cv != null) {
    cv.SetString(value);
  }
}

/**
 * The rules, set after every cfg has run (so neither a gamemode cfg nor
 * server.cfg can put warmup back or change the game length).
 */
void DM_OnConfigsExecuted() {
  if (!DM_IsOn()) {
    // A match map loading on the lent deathmatch server (9 Dec 2026).
    if (g_DMWasOn && !DM_ModeIsDeathmatch()) {
      DM_UndoRules();
    }
    return;
  }
  g_DMWasOn = true;
  // A saved or loaded match never survives a map load here (27 Oct 2026).
  DM_DropLeftoverMatch();
  int minutes = g_DMMinutesCvar.IntValue;
  int endDelay = g_DMEndDelayCvar.IntValue;

  DM_SetInt("mp_do_warmup_period", 0);
  DM_SetInt("mp_warmuptime", 0);
  // One game per map, csgop_dm_minutes long.
  DM_SetInt("mp_timelimit", minutes);
  DM_SetInt("mp_roundtime", minutes);
  DM_SetInt("mp_roundtime_defuse", minutes);
  DM_SetInt("mp_roundtime_hostage", minutes);
  DM_SetInt("mp_teammates_are_enemies", g_DMFfaCvar.IntValue);
  DM_SetInt("mp_randomspawn", 1);
  DM_SetInt("mp_respawn_on_death_ct", 1);
  DM_SetInt("mp_respawn_on_death_t", 1);
  // No spawn protection: you can be shot the moment you spawn (25 Oct 2026).
  DM_SetInt("mp_respawn_immunitytime", 0);
  // Buy menu (2 Nov 2026). The game's deathmatch only lets you buy while you
  // have spawn protection, and there is none here, so buying goes by the buy
  // time instead, which is longer than a whole game. What a pick actually does
  // is decided in DM_OnBuyCommand below. Money is only there so the buy menu
  // lets you click a gun; guns are free and money never goes down.
  DM_SetInt("mp_buy_during_immunity", 0);
  DM_SetInt("mp_buy_anywhere", 1);
  DM_SetInt("mp_buytime", 3600);
  DM_SetInt("mp_buy_allow_grenades", 0);
  DM_SetInt("mp_startmoney", DM_MONEY);
  DM_SetInt("mp_maxmoney", DM_MONEY);
  DM_SetInt("mp_autoteambalance", 1);
  DM_SetInt("mp_limitteams", 1);
  // The game puts joining players on a team itself, no team menu (27 Oct
  // 2026). DM_Timer_AutoJoin catches anybody it misses.
  DM_SetInt("mp_force_assign_teams", 1);
  // Up to csgop_dm_max_players (20) players (27 Oct 2026).
  DM_SetInt("sv_visiblemaxplayers", g_DMMaxPlayersCvar.IntValue);
  // The plugin changes the map itself once the vote is in; the game's own
  // restart waits a little longer so it never gets there first.
  DM_SetInt("mp_match_end_restart", 0);
  DM_SetInt("mp_match_end_changelevel", 0);
  DM_SetInt("mp_match_restart_delay", endDelay + 5);

  // Bots: fill up to csgop_dm_bots players while it is quiet. They only come
  // in once a real player is there, so an empty server still goes to sleep
  // and leaves its core to the match servers.
  int bots = g_DMBotsCvar.IntValue;
  DM_SetString("bot_quota_mode", "fill");
  DM_SetInt("bot_quota", bots);
  DM_SetInt("bot_join_after_player", 1);

  // No match is ever loaded here, so nobody is kicked for not being in one.
  if (g_KickWhenNoMatchLoadedCvar != null) {
    g_KickWhenNoMatchLoadedCvar.SetInt(0);
  }
  // A map that loaded in warmup leaves it now.
  if (GameRules_GetProp("m_bWarmupPeriod") != 0) {
    ServerCommand("mp_warmup_end");
  }
  LogMessage("[CS:GO Project] Deathmatch warm up server: %d minute games, %s, bots up to %d, %d players "
             ... "(this server has %d slots).", minutes, g_DMFfaCvar.BoolValue ? "free for all" : "team deathmatch",
             bots, g_DMMaxPlayersCvar.IntValue, MaxClients);
}

public Action DM_Timer_Clock(Handle timer) {
  if (!DM_IsOn() || g_DMVoteStarted || g_DMGameOver) {
    return Plugin_Continue;
  }
  int timeLeft;
  if (!GetMapTimeLeft(timeLeft) || timeLeft < 0) {
    return Plugin_Continue;
  }
  if (timeLeft <= g_DMVoteAtCvar.IntValue) {
    DM_StartMapVote();
  }
  return Plugin_Continue;
}

/**
 * Up to five maps from csgop_dm_maps the server has, never the current one,
 * in random order. The caller deletes the list.
 */
ArrayList DM_MapPool() {
  char current[PLATFORM_MAX_PATH];
  GetCurrentMap(current, sizeof(current));
  char list[1024];
  g_DMMapsCvar.GetString(list, sizeof(list));
  char maps[32][PLATFORM_MAX_PATH];
  int total = ExplodeString(list, ",", maps, sizeof(maps), sizeof(maps[]));
  ArrayList pool = new ArrayList(ByteCountToCells(PLATFORM_MAX_PATH));
  for (int i = 0; i < total; i++) {
    TrimString(maps[i]);
    if (maps[i][0] != '\0' && !StrEqual(maps[i], current, false) && IsMapValid(maps[i]) &&
        pool.FindString(maps[i]) == -1) {
      pool.PushString(maps[i]);
    }
  }
  pool.Sort(Sort_Random, Sort_String);
  return pool;
}

/** Sets the next map and tells the game too, as a fallback if the plugin's change never runs. */
static void DM_SetNextMap(const char[] map) {
  strcopy(g_DMNextMap, sizeof(g_DMNextMap), map);
  SetNextMap(map);
  DM_SetString("nextlevel", map);
}

// Starts the vote for the next map.
void DM_StartMapVote() {
  if (g_DMVoteStarted) {
    return;
  }
  g_DMVoteStarted = true;

  ArrayList pool = DM_MapPool();
  if (pool.Length == 0) {
    delete pool;
    LogMessage("[CS:GO Project] Deathmatch: no other map from csgop_dm_maps is on the server; staying on this one.");
    return;
  }
  // The first map offered is the pick if nobody votes, so set it now: the
  // game can end before the vote does.
  char map[PLATFORM_MAX_PATH];
  pool.GetString(0, map, sizeof(map));
  DM_SetNextMap(map);

  if (IsVoteInProgress()) {
    delete pool;
    Csgop_MessageToAll("Next map: {GREEN}%s{NORMAL}.", map);
    return;
  }

  Menu menu = new Menu(DM_MapVoteHandler, MenuAction_VoteEnd | MenuAction_VoteCancel | MenuAction_End);
  menu.SetTitle("Vote for the next deathmatch map");
  int shown = pool.Length < DM_MAX_VOTE_MAPS ? pool.Length : DM_MAX_VOTE_MAPS;
  for (int i = 0; i < shown; i++) {
    pool.GetString(i, map, sizeof(map));
    menu.AddItem(map, map);
  }
  delete pool;
  menu.ExitButton = false;
  Csgop_MessageToAll("{GREEN}Map vote:{NORMAL} pick the next map with the number keys.");
  menu.DisplayVoteToAll(g_DMVoteTimeCvar.IntValue);
}

public int DM_MapVoteHandler(Menu menu, MenuAction action, int param1, int param2) {
  if (action == MenuAction_End) {
    delete menu;
  } else if (action == MenuAction_VoteEnd) {
    char map[PLATFORM_MAX_PATH];
    menu.GetItem(param1, map, sizeof(map));
    DM_SetNextMap(map);
    Csgop_MessageToAll("Next map: {GREEN}%s{NORMAL}. It loads when this game ends.", map);
  } else if (action == MenuAction_VoteCancel) {
    // Nobody voted: the first map offered stays the pick (set when the vote opened).
    if (g_DMNextMap[0] != '\0') {
      Csgop_MessageToAll("Nobody voted. Next map: {GREEN}%s{NORMAL}.", g_DMNextMap);
    }
  }
  return 0;
}

/**
 * The game is over and the scoreboard is up: the winning map loads
 * csgop_dm_end_delay seconds later. A game that ended before the vote opened
 * (an admin ending it early) gets a map picked at random.
 */
public void DM_Event_GameOver(Event event, const char[] name, bool dontBroadcast) {
  if (!DM_IsOn() || g_DMGameOver) {
    return;
  }
  g_DMGameOver = true;
  if (g_DMNextMap[0] == '\0') {
    ArrayList pool = DM_MapPool();
    if (pool.Length > 0) {
      char map[PLATFORM_MAX_PATH];
      pool.GetString(0, map, sizeof(map));
      DM_SetNextMap(map);
    }
    delete pool;
  }
  if (g_DMNextMap[0] == '\0') {
    // Nothing else to go to: the same map again.
    char current[PLATFORM_MAX_PATH];
    GetCurrentMap(current, sizeof(current));
    DM_SetNextMap(current);
  }
  Csgop_MessageToAll("Good game. Next map: {GREEN}%s{NORMAL} in %d seconds.", g_DMNextMap,
                    g_DMEndDelayCvar.IntValue);
  CreateTimer(g_DMEndDelayCvar.FloatValue, DM_Timer_ChangeMap, _, TIMER_FLAG_NO_MAPCHANGE);
}

public Action DM_Timer_ChangeMap(Handle timer) {
  if (g_DMNextMap[0] != '\0' && IsMapValid(g_DMNextMap)) {
    ForceChangeLevel(g_DMNextMap, "CS:GO Project deathmatch: map vote");
  }
  return Plugin_Stop;
}
