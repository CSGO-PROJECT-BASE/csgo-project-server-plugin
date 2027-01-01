/**
 * Casual server mode (24 Oct 2026).
 *
 * A server listed on the launcher's Servers tab that anyone can join, outside
 * matchmaking. Turned on with csgop_casual 1 in that server's own server.cfg;
 * every match server leaves it at 0 and nothing here runs.
 *
 * What a casual server is:
 *   - No warmup. Normal competitive rounds, and the match never ends: no round
 *     limit, no time limit, no clinch, no overtime.
 *   - Full buy every round: everyone starts every round on the maximum money
 *     (csgop_casual_money, 16000), late joiners included.
 *   - Sides swap every csgop_casual_swap_rounds rounds (15): after round 15, 30,
 *     45 ... every player moves to the other side and the two team scores swap
 *     with them, so each team keeps its own score.
 *   - The map changes only by rock the vote: !rtv (or "rtv" in chat). When
 *     csgop_casual_rtv_ratio (60%) of the players on the server have asked, a
 *     map vote opens with up to five maps from csgop_casual_maps, and the
 *     winner is loaded a few seconds after it closes.
 *   - Counts for nothing. The match plugin stays in its "no match loaded"
 *     state the whole time, which is the state where it sends no results, no
 *     Elo events, no drops and no mission progress -- and a match config sent
 *     to a casual server is refused (Casual_BlockMatchLoad), so it cannot be
 *     made into a ranked match by mistake.
 *
 */

#define CASUAL_MAX_VOTE_MAPS 5

ConVar g_CasualCvar;
ConVar g_CasualMoneyCvar;
ConVar g_CasualSwapRoundsCvar;
ConVar g_CasualRtvRatioCvar;
ConVar g_CasualRtvDelayCvar;
ConVar g_CasualVoteTimeCvar;
ConVar g_CasualMapsCvar;

// Rounds actually played on this map (a winner decided), for the side swaps.
int g_CasualRoundsPlayed = 0;
// Set at the end of every 15th round; the swap happens as the next round starts.
bool g_CasualSwapPending = false;
// Players who typed !rtv on this map.
bool g_CasualWantsRtv[MAXPLAYERS + 1];
bool g_CasualVoteRunning = false;
bool g_CasualMapChosen = false;
float g_CasualMapStartedAt = 0.0;
char g_CasualNextMap[PLATFORM_MAX_PATH];

bool Casual_IsOn() {
  return g_CasualCvar != null && g_CasualCvar.BoolValue;
}

// Sets up the casual mode.
void Casual_OnPluginStart() {
  g_CasualCvar = CreateConVar("csgop_casual", "0",
      "1 = this is a casual server: no warmup, endless rounds, full buy every round, sides swap every "
      ... "csgop_casual_swap_rounds rounds, map changes by !rtv, and no match, Elo, drops or missions. "
      ... "Set it in the casual server's own server.cfg; match servers leave it at 0.");
  g_CasualMoneyCvar = CreateConVar("csgop_casual_money", "16000",
      "Casual server: money every player has at the start of every round.", _, true, 800.0, true, 65535.0);
  g_CasualSwapRoundsCvar = CreateConVar("csgop_casual_swap_rounds", "15",
      "Casual server: the teams swap sides after every this many rounds.", _, true, 1.0);
  g_CasualRtvRatioCvar = CreateConVar("csgop_casual_rtv_ratio", "0.60",
      "Casual server: share of the players on the server who must type !rtv before the map vote opens.",
      _, true, 0.05, true, 1.0);
  g_CasualRtvDelayCvar = CreateConVar("csgop_casual_rtv_delay", "60",
      "Casual server: seconds after a map loads before !rtv is accepted.", _, true, 0.0);
  g_CasualVoteTimeCvar = CreateConVar("csgop_casual_vote_time", "20",
      "Casual server: seconds the map vote stays open.", _, true, 5.0, true, 60.0);
  g_CasualMapsCvar = CreateConVar("csgop_casual_maps",
      "de_mirage,de_inferno,de_nuke,de_overpass,de_ancient,de_anubis,de_vertigo,de_dust2,de_train,de_cache",
      "Casual server: the maps the !rtv vote picks from (comma separated). Maps the server does not have "
      ... "are left out.");
  g_CasualCvar.AddChangeHook(Casual_OnModeChanged);

  RegConsoleCmd("sm_rtv", Command_CasualRtv, "Casual server: votes to change the map");
  RegConsoleCmd("sm_rockthevote", Command_CasualRtv, "Casual server: votes to change the map");

  // A casual server never takes a match (see the file comment).
  AddCommandListener(Casual_BlockMatchLoad, "csgop_loadmatch");
  AddCommandListener(Casual_BlockMatchLoad, "csgop_loadmatch_url");
  AddCommandListener(Casual_BlockMatchLoad, "csgop_loadmatch_external");
  AddCommandListener(Casual_BlockMatchLoad, "csgop_creatematch");

  HookEvent("round_prestart", Casual_Event_RoundPrestart, EventHookMode_PostNoCopy);
  HookEvent("round_start", Casual_Event_RoundStart, EventHookMode_PostNoCopy);
  HookEvent("round_end", Casual_Event_RoundEnd);
  HookEvent("player_spawn", Casual_Event_PlayerSpawn);
}

public Action Casual_BlockMatchLoad(int client, const char[] command, int argc) {
  if (!Casual_IsOn()) {
    return Plugin_Continue;
  }
  LogMessage("[CS:GO Project] Refused \"%s\": this is a casual server (csgop_casual 1) and never takes a match. "
             ... "If a matchmaking host sent it, the host has this server in its match pool by mistake.", command);
  if (client > 0 && IsClientInGame(client)) {
    ReplyToCommand(client, "[CS:GO Project] This is a casual server; it does not load matches.");
  }
  return Plugin_Handled;
}

public void Casual_OnModeChanged(ConVar convar, const char[] oldValue, const char[] newValue) {
  // Nothing is done here (24 Oct 2026). Every map load runs server.cfg and
  // then SourceMod's cfg/sourcemod/csgo_project.cfg, so when the two
  // disagree this flips 0 -> 1 -> 0 on every map -- and it used to send
  // mp_restartgame each time, which an empty (hibernating) server held until
  // the first player joined: the game restarted under them. The rules are
  // applied once, from OnConfigsExecuted, with the value the cfgs left.
  LogMessage("[CS:GO Project] csgop_casual %s -> %s (takes effect on the next map load).", oldValue, newValue);
}

void Casual_OnMapStart() {
  g_CasualRoundsPlayed = 0;
  g_CasualSwapPending = false;
  g_CasualVoteRunning = false;
  g_CasualMapChosen = false;
  g_CasualNextMap[0] = '\0';
  g_CasualMapStartedAt = GetEngineTime();
  for (int i = 0; i <= MaxClients; i++) {
    g_CasualWantsRtv[i] = false;
  }
}

void Casual_OnConfigsExecuted() {
  if (Casual_IsOn()) {
    Casual_ApplySettings();
  }
}

static void Casual_SetInt(const char[] name, int value) {
  ConVar cv = FindConVar(name);
  if (cv != null) {
    cv.SetInt(value);
  }
}

/**
 * The rules, set after every cfg has run so a gamemode cfg cannot put warmup
 * or a round limit back.
 */
void Casual_ApplySettings() {
  int money = g_CasualMoneyCvar.IntValue;
  // No warmup.
  Casual_SetInt("mp_do_warmup_period", 0);
  Casual_SetInt("mp_warmuptime", 0);
  // Endless: a round limit nobody reaches, no time limit, no early win, no
  // overtime, and the engine's own halftime off (the swaps are done here).
  Casual_SetInt("mp_maxrounds", 9999);
  // 20 Dec 2026: bots on the highest level (the game's own file says 1)
  Casual_SetInt("bot_difficulty", 3);
  Casual_SetInt("sv_auto_adjust_bot_difficulty", 0);
  Casual_SetInt("mp_timelimit", 0);
  Casual_SetInt("mp_match_can_clinch", 0);
  Casual_SetInt("mp_overtime_enable", 0);
  Casual_SetInt("mp_halftime", 0);
  // Full buy every round.
  Casual_SetInt("mp_maxmoney", money);
  Casual_SetInt("mp_startmoney", money);
  Casual_SetInt("mp_afterroundmoney", money);
  // Anyone may come and go: keep the teams even.
  Casual_SetInt("mp_autoteambalance", 1);
  Casual_SetInt("mp_limitteams", 1);
  // No match is ever loaded here, so nobody is kicked for not being in one.
  if (g_KickWhenNoMatchLoadedCvar != null) {
    g_KickWhenNoMatchLoadedCvar.SetInt(0);
  }
  // A map that loaded in warmup leaves it now.
  if (GameRules_GetProp("m_bWarmupPeriod") != 0) {
    ServerCommand("mp_warmup_end");
  }
}

// ---------------------------------------------------------------------------
// Full buy
// ---------------------------------------------------------------------------
static void Casual_TopUp(int client) {
  int money = g_CasualMoneyCvar.IntValue;
  if (GetEntProp(client, Prop_Send, "m_iAccount") < money) {
    SetEntProp(client, Prop_Send, "m_iAccount", money);
  }
}

public void Casual_Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast) {
  if (!Casual_IsOn()) {
    return;
  }
  int client = GetClientOfUserId(event.GetInt("userid"));
  if (client > 0 && IsClientInGame(client)) {
    // The spawn itself sets the money; this lands just after it.
    CreateTimer(0.1, Casual_Timer_TopUp, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
  }
}

public Action Casual_Timer_TopUp(Handle timer, int userid) {
  int client = GetClientOfUserId(userid);
  if (client > 0 && IsClientInGame(client) && Casual_IsOn()) {
    Casual_TopUp(client);
  }
  return Plugin_Stop;
}

// ---------------------------------------------------------------------------
// Side swaps every 15 rounds
// ---------------------------------------------------------------------------
public void Casual_Event_RoundEnd(Event event, const char[] name, bool dontBroadcast) {
  if (!Casual_IsOn() || GameRules_GetProp("m_bWarmupPeriod") != 0) {
    return;
  }
  int winner = event.GetInt("winner");
  if (winner != CS_TEAM_T && winner != CS_TEAM_CT) {
    return;  // a draw or a restart is not a round played
  }
  g_CasualRoundsPlayed++;
  int every = g_CasualSwapRoundsCvar.IntValue;
  if (every > 0 && g_CasualRoundsPlayed % every == 0) {
    g_CasualSwapPending = true;
    Csgop_MessageToAll("Round %d: {GREEN}sides swap{NORMAL} next round.", g_CasualRoundsPlayed);
  }
}

/**
 * Before anyone respawns: everybody changes side, and the two team scores
 * change sides with them. Weapons and armour from the old side are taken away
 * so nobody starts the new half holding the other side's rifle.
 */
public void Casual_Event_RoundPrestart(Event event, const char[] name, bool dontBroadcast) {
  if (!Casual_IsOn() || !g_CasualSwapPending) {
    return;
  }
  g_CasualSwapPending = false;

  int ctScore = CS_GetTeamScore(CS_TEAM_CT);
  int tScore = CS_GetTeamScore(CS_TEAM_T);
  CS_SetTeamScore(CS_TEAM_CT, tScore);
  SetTeamScore(CS_TEAM_CT, tScore);
  CS_SetTeamScore(CS_TEAM_T, ctScore);
  SetTeamScore(CS_TEAM_T, ctScore);

  for (int i = 1; i <= MaxClients; i++) {
    if (!IsClientInGame(i)) {
      continue;
    }
    int team = GetClientTeam(i);
    if (team != CS_TEAM_T && team != CS_TEAM_CT) {
      continue;
    }
    if (IsPlayerAlive(i)) {
      Casual_StripWeapons(i);
      SetEntProp(i, Prop_Send, "m_ArmorValue", 0);
      SetEntProp(i, Prop_Send, "m_bHasHelmet", 0);
    }
    CS_SwitchTeam(i, team == CS_TEAM_T ? CS_TEAM_CT : CS_TEAM_T);
  }
  Csgop_MessageToAll("{GREEN}Sides swapped{NORMAL} after %d rounds. Full buy, good luck.", g_CasualRoundsPlayed);
  // Survivors keep what they hold into the next round; they hold nothing now,
  // so they are given the knife and their new side's pistol once it starts.
  CreateTimer(0.3, Casual_Timer_GiveDefaults, _, TIMER_FLAG_NO_MAPCHANGE);
}

public void Casual_Event_RoundStart(Event event, const char[] name, bool dontBroadcast) {
  if (!Casual_IsOn()) {
    return;
  }
  for (int i = 1; i <= MaxClients; i++) {
    if (IsClientInGame(i) && (GetClientTeam(i) == CS_TEAM_T || GetClientTeam(i) == CS_TEAM_CT)) {
      Casual_TopUp(i);
    }
  }
}

static void Casual_StripWeapons(int client) {
  int size = GetEntPropArraySize(client, Prop_Send, "m_hMyWeapons");
  for (int slot = 0; slot < size; slot++) {
    int weapon = GetEntPropEnt(client, Prop_Send, "m_hMyWeapons", slot);
    if (weapon != -1 && IsValidEntity(weapon)) {
      RemovePlayerItem(client, weapon);
      AcceptEntityInput(weapon, "Kill");
    }
  }
}

public Action Casual_Timer_GiveDefaults(Handle timer) {
  for (int i = 1; i <= MaxClients; i++) {
    if (!IsClientInGame(i) || !IsPlayerAlive(i)) {
      continue;
    }
    int team = GetClientTeam(i);
    if (team != CS_TEAM_T && team != CS_TEAM_CT) {
      continue;
    }
    if (GetPlayerWeaponSlot(i, CS_SLOT_KNIFE) == -1) {
      GivePlayerItem(i, "weapon_knife");
    }
    if (GetPlayerWeaponSlot(i, CS_SLOT_SECONDARY) == -1) {
      GivePlayerItem(i, team == CS_TEAM_T ? "weapon_glock" : "weapon_hkp2000");
    }
  }
  return Plugin_Stop;
}

// ---------------------------------------------------------------------------
// Rock the vote
// ---------------------------------------------------------------------------
static int Casual_HumanCount() {
  int count = 0;
  for (int i = 1; i <= MaxClients; i++) {
    if (IsClientInGame(i) && !IsFakeClient(i)) {
      count++;
    }
  }
  return count;
}

static int Casual_RtvNeeded() {
  int needed = RoundToCeil(float(Casual_HumanCount()) * g_CasualRtvRatioCvar.FloatValue);
  return needed < 1 ? 1 : needed;
}

static int Casual_RtvCount() {
  int count = 0;
  for (int i = 1; i <= MaxClients; i++) {
    if (g_CasualWantsRtv[i] && IsClientInGame(i) && !IsFakeClient(i)) {
      count++;
    }
  }
  return count;
}

public Action Command_CasualRtv(int client, int args) {
  Casual_Rtv(client);
  return Plugin_Handled;
}

/** "rtv" typed in chat without the ! (from OnClientSayCommand). True when it was one. */
bool Casual_OnSay(int client, const char[] text) {
  if (!Casual_IsOn() || client <= 0) {
    return false;
  }
  if (StrEqual(text, "rtv", false) || StrEqual(text, "rockthevote", false)) {
    Casual_Rtv(client);
    return true;
  }
  return false;
}

// A player wants another map.
void Casual_Rtv(int client) {
  if (client <= 0 || !IsClientInGame(client)) {
    return;
  }
  if (!Casual_IsOn()) {
    Csgop_Message(client, "Rock the vote is only on casual servers.");
    return;
  }
  if (g_CasualMapChosen) {
    Csgop_Message(client, "The next map is already chosen: {GREEN}%s{NORMAL}.", g_CasualNextMap);
    return;
  }
  if (g_CasualVoteRunning) {
    Csgop_Message(client, "The map vote is already open.");
    return;
  }
  int wait = RoundToCeil(g_CasualRtvDelayCvar.FloatValue - (GetEngineTime() - g_CasualMapStartedAt));
  if (wait > 0) {
    Csgop_Message(client, "Rock the vote opens in %d s.", wait);
    return;
  }
  if (g_CasualWantsRtv[client]) {
    Csgop_Message(client, "You have already asked for a new map (%d of %d).", Casual_RtvCount(), Casual_RtvNeeded());
    return;
  }
  g_CasualWantsRtv[client] = true;
  int have = Casual_RtvCount();
  int needed = Casual_RtvNeeded();
  Csgop_MessageToAll("%N wants a new map ({GREEN}%d{NORMAL} of %d). Type {GREEN}!rtv{NORMAL} to agree.",
                    client, have, needed);
  if (have >= needed) {
    Casual_StartMapVote();
  }
}

void Casual_OnClientDisconnect(int client) {
  if (client < 1 || client > MaxClients) {
    return;
  }
  g_CasualWantsRtv[client] = false;
  if (!Casual_IsOn() || g_CasualVoteRunning || g_CasualMapChosen) {
    return;
  }
  // Somebody leaving can bring the others over the line. Checked a moment
  // later, once they are no longer counted as on the server.
  CreateTimer(1.0, Casual_Timer_RecheckRtv, _, TIMER_FLAG_NO_MAPCHANGE);
}

public Action Casual_Timer_RecheckRtv(Handle timer) {
  if (Casual_IsOn() && !g_CasualVoteRunning && !g_CasualMapChosen) {
    int have = Casual_RtvCount();
    if (have > 0 && have >= Casual_RtvNeeded()) {
      Casual_StartMapVote();
    }
  }
  return Plugin_Stop;
}

// Starts the vote for the next map.
void Casual_StartMapVote() {
  if (g_CasualVoteRunning || g_CasualMapChosen) {
    return;
  }
  if (IsVoteInProgress()) {
    Csgop_MessageToAll("Another vote is running; the map vote opens when it ends. Type {GREEN}!rtv{NORMAL} again then.");
    for (int i = 0; i <= MaxClients; i++) {
      g_CasualWantsRtv[i] = false;
    }
    return;
  }

  char current[PLATFORM_MAX_PATH];
  GetCurrentMap(current, sizeof(current));
  char list[1024];
  g_CasualMapsCvar.GetString(list, sizeof(list));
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
  if (pool.Length == 0) {
    delete pool;
    Csgop_MessageToAll("There are no other maps to vote for (check csgop_casual_maps).");
    for (int i = 0; i <= MaxClients; i++) {
      g_CasualWantsRtv[i] = false;
    }
    return;
  }
  pool.Sort(Sort_Random, Sort_String);

  Menu menu = new Menu(Casual_MapVoteHandler,
                       MenuAction_VoteEnd | MenuAction_VoteCancel | MenuAction_End | MenuAction_Select);
  menu.SetTitle("Vote for the next map");
  char map[PLATFORM_MAX_PATH];
  int shown = pool.Length < CASUAL_MAX_VOTE_MAPS ? pool.Length : CASUAL_MAX_VOTE_MAPS;
  for (int i = 0; i < shown; i++) {
    pool.GetString(i, map, sizeof(map));
    menu.AddItem(map, map);
  }
  delete pool;
  menu.ExitButton = false;
  g_CasualVoteRunning = true;
  Csgop_MessageToAll("{GREEN}Rock the vote passed.{NORMAL} Vote for the next map.");
  menu.DisplayVoteToAll(g_CasualVoteTimeCvar.IntValue);
}

public int Casual_MapVoteHandler(Menu menu, MenuAction action, int param1, int param2) {
  if (action == MenuAction_End) {
    delete menu;
  } else if (action == MenuAction_VoteEnd) {
    char map[PLATFORM_MAX_PATH];
    menu.GetItem(param1, map, sizeof(map));
    Casual_ChangeMapTo(map);
  } else if (action == MenuAction_VoteCancel) {
    // Nobody voted: the first map offered (the list was shuffled).
    if (menu.ItemCount > 0) {
      char map[PLATFORM_MAX_PATH];
      menu.GetItem(0, map, sizeof(map));
      Casual_ChangeMapTo(map);
    } else {
      g_CasualVoteRunning = false;
    }
  }
  return 0;
}

void Casual_ChangeMapTo(const char[] map) {
  g_CasualVoteRunning = false;
  g_CasualMapChosen = true;
  strcopy(g_CasualNextMap, sizeof(g_CasualNextMap), map);
  Csgop_MessageToAll("Next map: {GREEN}%s{NORMAL}. Changing in 5 seconds.", map);
  DataPack pack;
  CreateDataTimer(5.0, Casual_Timer_ChangeMap, pack, TIMER_FLAG_NO_MAPCHANGE);
  pack.WriteString(map);
}

public Action Casual_Timer_ChangeMap(Handle timer, DataPack pack) {
  pack.Reset();
  char map[PLATFORM_MAX_PATH];
  pack.ReadString(map, sizeof(map));
  if (IsMapValid(map)) {
    ForceChangeLevel(map, "CS:GO Project casual: rock the vote");
  } else {
    g_CasualMapChosen = false;
    Csgop_MessageToAll("The map %s could not be loaded. Type {GREEN}!rtv{NORMAL} to vote again.", map);
  }
  return Plugin_Stop;
}
