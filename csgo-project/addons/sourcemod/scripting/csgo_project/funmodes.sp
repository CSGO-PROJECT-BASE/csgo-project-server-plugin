/**
 * Fun modes day (6 Dec 2026).
 *
 * Every Thursday (UK time, all day) the deathmatch server (server 5) and the
 * honour duel server (server 3) each run one of the old CS:GO fun modes
 * instead, two picked at random for the day from:
 *
 *   Arms Race         game_type 1, game_mode 0
 *   Demolition        game_type 1, game_mode 1
 *   Flying Scoutsman  game_type 0, game_mode 0, sv_skirmish_id 3
 *   Danger Zone       game_type 6
 *
 * The switch itself is done on the game server box by a small script of your own,
 * which changes those two servers' start
 * commands for the day and puts them back on Friday. This file is the
 * plugin's half, and like deathmatch.sp it switches on by itself whenever the
 * server is running one of those modes. csgop_fun_auto 0 stops it, for testing.
 *
 * What a fun server is:
 *   - No warmup, and the game's own rules for the mode.
 *   - When a game ends, the next map of the mode is loaded at random after
 *     csgop_fun_end_delay (15) seconds, never the same map twice in a row,
 *     from the maps in csgop_fun_maps_<mode> the server has.
 *   - Players are put on a team by themselves when they join (Danger Zone
 *     has its own way of joining, so it is left alone there).
 *   - Counts for nothing: the match plugin stays in its "no match loaded"
 *     state (no results, no Elo, no drops, no mission progress), a match
 *     config sent here is refused, and a match left saved on the server is
 *     thrown away at every map load.
 *   - The server is named ".gg/your-invite | FUN - <mode>", which is
 *     also how the launcher tells which mode is on.
 *
 */

#define FUN_MAX_MAPS 16

ConVar g_FunAutoCvar;
ConVar g_FunEndDelayCvar;
ConVar g_FunMapsArmsRaceCvar;
ConVar g_FunMapsDemolitionCvar;
ConVar g_FunMapsScoutsCvar;
ConVar g_FunMapsDangerZoneCvar;

bool g_FunGameOver = false;

/**
 * Which fun mode the server is running: "armsrace", "demolition",
 * "flyingscoutsman", "dangerzone", or "" when it is none of them.
 */
void Fun_Kind(char[] out, int size) {
  out[0] = '\0';
  if (g_FunAutoCvar == null || !g_FunAutoCvar.BoolValue) {
    return;
  }
  ConVar gameType = FindConVar("game_type");
  ConVar gameMode = FindConVar("game_mode");
  if (gameType == null || gameMode == null) {
    return;
  }
  int type = gameType.IntValue;
  int mode = gameMode.IntValue;
  if (type == 1 && mode == 0) {
    strcopy(out, size, "armsrace");
  } else if (type == 1 && mode == 1) {
    strcopy(out, size, "demolition");
  } else if (type == 6) {
    strcopy(out, size, "dangerzone");
  } else if (type == 0 && mode == 0) {
    ConVar skirmish = FindConVar("sv_skirmish_id");
    if (skirmish != null && skirmish.IntValue == 3) {
      strcopy(out, size, "flyingscoutsman");
    }
  }
}

/** True when this server is running one of the fun modes. */
bool Fun_IsOn() {
  char kind[24];
  Fun_Kind(kind, sizeof(kind));
  return kind[0] != '\0';
}

/** The mode's name as players see it, for the server name. */
void Fun_Title(char[] out, int size) {
  char kind[24];
  Fun_Kind(kind, sizeof(kind));
  if (StrEqual(kind, "armsrace")) {
    strcopy(out, size, "Arms Race");
  } else if (StrEqual(kind, "demolition")) {
    strcopy(out, size, "Demolition");
  } else if (StrEqual(kind, "flyingscoutsman")) {
    strcopy(out, size, "Flying Scoutsman");
  } else if (StrEqual(kind, "dangerzone")) {
    strcopy(out, size, "Danger Zone");
  } else {
    out[0] = '\0';
  }
}

// Sets up the fun modes.
void Fun_OnPluginStart() {
  g_FunAutoCvar = CreateConVar("csgop_fun_auto", "1",
      "1 = when the server runs Arms Race, Demolition, Flying Scoutsman or Danger Zone it is a fun modes "
      ... "server (Thursday fun modes day). 0 = never, for testing.");
  g_FunEndDelayCvar = CreateConVar("csgop_fun_end_delay", "15",
      "Seconds after a fun mode game ends before the next map loads.", _, true, 5.0, true, 60.0);
  g_FunMapsArmsRaceCvar = CreateConVar("csgop_fun_maps_armsrace",
      "ar_shoots,ar_baggage,ar_monastery,ar_lunacy,ar_dizzy,de_lake,de_safehouse,de_stmarc",
      "Maps for Arms Race, picked at random after each game.");
  g_FunMapsDemolitionCvar = CreateConVar("csgop_fun_maps_demolition",
      "de_lake,de_safehouse,de_stmarc,de_sugarcane,de_bank,de_shortdust",
      "Maps for Demolition, picked at random after each game.");
  g_FunMapsScoutsCvar = CreateConVar("csgop_fun_maps_flyingscoutsman",
      "de_lake,de_safehouse,ar_dizzy,ar_lunacy,ar_shoots",
      "Maps for Flying Scoutsman, picked at random after each game.");
  g_FunMapsDangerZoneCvar = CreateConVar("csgop_fun_maps_dangerzone",
      "dz_blacksite,dz_sirocco,dz_vineyard,dz_ember",
      "Maps for Danger Zone, picked at random after each game.");

  AddCommandListener(Fun_BlockMatchLoad, "csgop_loadmatch");
  AddCommandListener(Fun_BlockMatchLoad, "csgop_loadmatch_url");
  AddCommandListener(Fun_BlockMatchLoad, "csgop_loadmatch_external");
  AddCommandListener(Fun_BlockMatchLoad, "csgop_creatematch");
  HookEvent("player_connect_full", Fun_Event_ConnectFull, EventHookMode_Post);
  HookEvent("cs_win_panel_match", Fun_Event_GameOver, EventHookMode_PostNoCopy);
}

public Action Fun_BlockMatchLoad(int client, const char[] command, int argc) {
  if (!Fun_IsOn()) {
    return Plugin_Continue;
  }
  LogMessage("[CS:GO Project] Refused \"%s\": this server is running a fun mode for the day and never "
             ... "takes a match.", command);
  if (client > 0 && IsClientInGame(client)) {
    ReplyToCommand(client, "[CS:GO Project] This is a fun modes server today; it does not load matches.");
  }
  return Plugin_Handled;
}

void Fun_OnMapStart() {
  g_FunGameOver = false;
}

static void Fun_SetInt(const char[] name, int value) {
  ConVar cv = FindConVar(name);
  if (cv != null) {
    cv.SetInt(value);
  }
}

/** The rules, set after every cfg has run. */
void Fun_OnConfigsExecuted() {
  if (!Fun_IsOn()) {
    return;
  }
  // A saved or loaded match never survives a map load here (the same as the
  // deathmatch server: server 3 and 5 were copied from a match server).
  DM_DropLeftoverMatch();

  Fun_SetInt("mp_do_warmup_period", 0);
  Fun_SetInt("mp_warmuptime", 0);
  // The plugin loads the next map itself (Fun_Event_GameOver), so the game
  // must not restart the same map or open its own vote first.
  Fun_SetInt("mp_match_end_restart", 0);
  Fun_SetInt("mp_match_end_changelevel", 0);
  Fun_SetInt("mp_match_restart_delay", g_FunEndDelayCvar.IntValue + 5);

  char title[32];
  Fun_Title(title, sizeof(title));
  LogMessage("[CS:GO Project] Fun modes day: this server is running %s.", title);
}

/** Puts a player who has just joined onto a team (not in Danger Zone). */
public void Fun_Event_ConnectFull(Event event, const char[] name, bool dontBroadcast) {
  char kind[24];
  Fun_Kind(kind, sizeof(kind));
  if (kind[0] == '\0' || StrEqual(kind, "dangerzone")) {
    return;
  }
  int client = GetClientOfUserId(event.GetInt("userid"));
  if (client <= 0 || IsFakeClient(client)) {
    return;
  }
  CreateTimer(1.5, Fun_Timer_AutoJoin, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
}

public Action Fun_Timer_AutoJoin(Handle timer, int userid) {
  int client = GetClientOfUserId(userid);
  if (client <= 0 || !IsClientInGame(client) || IsFakeClient(client) || !Fun_IsOn()) {
    return Plugin_Stop;
  }
  if (GetClientTeam(client) >= CS_TEAM_T) {
    return Plugin_Stop;
  }
  int t = GetTeamClientCount(CS_TEAM_T);
  int ct = GetTeamClientCount(CS_TEAM_CT);
  int team = (t < ct) ? CS_TEAM_T : (ct < t ? CS_TEAM_CT : (GetRandomInt(0, 1) == 0 ? CS_TEAM_T : CS_TEAM_CT));
  ChangeClientTeam(client, team);
  return Plugin_Stop;
}

/** The game is over: load another map of the same mode a little later. */
public void Fun_Event_GameOver(Event event, const char[] name, bool dontBroadcast) {
  if (!Fun_IsOn() || g_FunGameOver) {
    return;
  }
  g_FunGameOver = true;
  CreateTimer(float(g_FunEndDelayCvar.IntValue), Fun_Timer_NextMap, _, TIMER_FLAG_NO_MAPCHANGE);
}

// Goes to the next map of the fun modes.
public Action Fun_Timer_NextMap(Handle timer) {
  char kind[24];
  Fun_Kind(kind, sizeof(kind));
  if (kind[0] == '\0') {
    return Plugin_Stop;
  }

  char list[512];
  if (StrEqual(kind, "armsrace")) {
    g_FunMapsArmsRaceCvar.GetString(list, sizeof(list));
  } else if (StrEqual(kind, "demolition")) {
    g_FunMapsDemolitionCvar.GetString(list, sizeof(list));
  } else if (StrEqual(kind, "flyingscoutsman")) {
    g_FunMapsScoutsCvar.GetString(list, sizeof(list));
  } else {
    g_FunMapsDangerZoneCvar.GetString(list, sizeof(list));
  }

  char current[PLATFORM_MAX_PATH];
  GetCurrentMap(current, sizeof(current));

  char maps[FUN_MAX_MAPS][64];
  int found = ExplodeString(list, ",", maps, FUN_MAX_MAPS, 64);
  char usable[FUN_MAX_MAPS][64];
  int count = 0;
  for (int i = 0; i < found; i++) {
    TrimString(maps[i]);
    if (maps[i][0] == '\0' || StrEqual(maps[i], current, false) || !IsMapValid(maps[i])) {
      continue;
    }
    strcopy(usable[count], 64, maps[i]);
    count++;
  }

  if (count == 0) {
    // Nothing else on the server: play this one again.
    LogMessage("[CS:GO Project] Fun modes day: no other %s map is on the server; playing %s again.", kind,
               current);
    ForceChangeLevel(current, "Fun modes day: next game");
    return Plugin_Stop;
  }
  int pick = GetRandomInt(0, count - 1);
  LogMessage("[CS:GO Project] Fun modes day: next %s map is %s.", kind, usable[pick]);
  ForceChangeLevel(usable[pick], "Fun modes day: next game");
  return Plugin_Stop;
}
