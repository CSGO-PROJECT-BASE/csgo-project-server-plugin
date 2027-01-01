/**
 * =============================================================================
 * CS:GO Project — badreg.sp
 *
 * "That should have hit": a player presses one key (bind F8 sm_badreg, or
 * types !badreg / .badreg) and the server stamps everything the hitreg
 * investigation needs about that moment, so the shot can be found again and
 * checked frame by frame instead of argued about.
 *
 * Per marker (sequential id per map) it records:
 *  - the reporter's network state: current and average latency, average
 *    loss, choke, packets and data per second, both directions;
 *  - their last 8 shots (tick, weapon, eye position and angles, any damage
 *    they dealt on that or the next tick, and the nearest enemy plus how far
 *    the view ray passed from that enemy's head or chest);
 *  - a second line, same id, with their cl_interp, cl_interp_ratio,
 *    cl_updaterate, cl_cmdrate, rate and cl_lagcompensation once the client
 *    answers the cvar queries.
 *
 * Where it goes:
 *  - addons/sourcemod/logs/badreg.log, one tab-separated key=value line per
 *    marker (kept open and flushed, never printed to the server console:
 *    with -condebug every console line is an open/write/close on the game
 *    thread);
 *  - SendRemoteEvent("bad_reg", ...) so the event stream carries it;
 *  - the demos: the token BADREG#<id>@<servertick> is sent as a console
 *    TextMsg to the SourceTV client (recorded into the GOTV demo, invisible
 *    to players) and as a short chat line to the reporter only (recorded
 *    into their own POV recording). The demo tool (netprobe badreg) finds
 *    markers with the regex BADREG#(\d+)@(\d+).
 *
 * csgop_badreg_enable 0 turns the whole module off (command, shot buffer).
 *
 * Stall logger (same module, independent of csgop_badreg_enable):
 * GOTV demos of real matches show 70-110 ms server frames during live
 * rounds about once a minute, and the odd ~0.9 s freeze. To line those up
 * with whatever caused them (cron jobs, RCON polls, HTTP, disk) we need
 * wall-clock times. BadReg_OnGameFrame() (called from the plugin's single
 * OnGameFrame) measures the GetEngineTime() gap between server frames; when
 * it is over csgop_stall_log_ms (default 20, 0 = off) it appends one line to
 * addons/sourcemod/logs/stalls.log: wall clock with ms, the raw engine time
 * and GetTime() anchors, server tick, gap, match state, round number,
 * seconds since round start and since freeze end, and the human count.
 * At most 10 lines a second, never printed to the console. Per frame it
 * costs one GetEngineTime() call, a subtract and a compare.
 * =============================================================================
 */

#define BADREG_LOG_FILE "logs/badreg.log"
#define BADREG_SHOTS 8
#define BADREG_COOLDOWN 3.0
#define BADREG_MAX_PER_MAP 30
#define BADREG_CVAR_COUNT 6

ConVar g_BadRegEnableCvar;
ConVar g_StallLogMsCvar;

#define STALL_LOG_FILE "logs/stalls.log"
#define STALL_MAX_PER_SECOND 10

float s_StallThreshold = 0.020;   // seconds; 1.0e9 when disabled
float s_StallLastFrame = 0.0;
File s_StallFile = null;
int s_StallMapUnix = 0;           // GetTime() at map start
float s_StallMapEngine = 0.0;     // GetEngineTime() at map start
float s_StallRoundStart = 0.0;    // engine time of round_start
float s_StallFreezeEnd = 0.0;     // engine time of round_freeze_end
int s_StallWindow = 0;            // whole second the count below belongs to
int s_StallWindowCount = 0;
int s_StallDropped = 0;

enum struct BadRegShot {
  int tick;
  char weapon[32];
  float eye[3];
  float ang[3];
  char hit[96];
  char nearest[64];
  float missDist;
}

static File s_BadRegFile = null;
static int s_BadRegNextId = 1;
bool s_BadRegRoundEnded = false;
static float s_BadRegLast[MAXPLAYERS + 1];
static int s_BadRegCount[MAXPLAYERS + 1];

// Ring buffer of shots, flattened: index = client * BADREG_SHOTS + slot.
static BadRegShot s_BadRegShots[(MAXPLAYERS + 1) * BADREG_SHOTS];
static int s_BadRegShotHead[MAXPLAYERS + 1];
static int s_BadRegShotLen[MAXPLAYERS + 1];

// Pending cvar answers for each reporter's latest marker.
static int s_BadRegQueryId[MAXPLAYERS + 1];
static int s_BadRegQueryLeft[MAXPLAYERS + 1];
static char s_BadRegQueryBuf[MAXPLAYERS + 1][256];
static float s_BadRegQueryStarted[MAXPLAYERS + 1];

char g_BadRegCvarNames[BADREG_CVAR_COUNT][] = {
  "cl_interp", "cl_interp_ratio", "cl_updaterate", "cl_cmdrate", "rate", "cl_lagcompensation"
};

void BadReg_OnPluginStart() {
  g_BadRegEnableCvar = CreateConVar("csgop_badreg_enable", "1",
      "If 1, players can mark a bad hit registration with sm_badreg (!badreg / .badreg, bind F8 sm_badreg).");
  RegConsoleCmd("sm_badreg", Command_BadReg, "Marks this moment as bad hit registration for review");
  HookEvent("weapon_fire", BadReg_Event_WeaponFire, EventHookMode_Post);
  HookEvent("player_hurt", BadReg_Event_PlayerHurt, EventHookMode_Post);
  HookEvent("round_start", BadReg_Event_RoundStart, EventHookMode_PostNoCopy);
  HookEvent("round_end", BadReg_Event_RoundEnd, EventHookMode_PostNoCopy);
  HookEvent("round_freeze_end", BadReg_Event_FreezeEnd, EventHookMode_PostNoCopy);

  g_StallLogMsCvar = CreateConVar("csgop_stall_log_ms", "20.0",
      "Log server frames longer than this many ms to logs/stalls.log (0 = off).", _, true, 0.0);
  g_StallLogMsCvar.AddChangeHook(BadReg_OnStallCvarChanged);
  BadReg_UpdateStallThreshold();
  s_StallMapUnix = GetTime();
  s_StallMapEngine = GetEngineTime();
}

void BadReg_OnMapStart() {
  s_StallMapUnix = GetTime();
  s_StallMapEngine = GetEngineTime();
  s_StallLastFrame = 0.0;
  s_StallRoundStart = 0.0;
  s_StallFreezeEnd = 0.0;
  s_BadRegNextId = 1;
  s_BadRegRoundEnded = false;
  for (int i = 0; i <= MaxClients; i++) {
    BadReg_ResetClient(i);
  }
}

void BadReg_OnClientDisconnect(int client) {
  if (client > 0 && client <= MaxClients) {
    BadReg_ResetClient(client);
  }
}

void BadReg_OnPluginEnd() {
  if (s_BadRegFile != null) {
    delete s_BadRegFile;
    s_BadRegFile = null;
  }
  if (s_StallFile != null) {
    delete s_StallFile;
    s_StallFile = null;
  }
}

static void BadReg_ResetClient(int client) {
  s_BadRegLast[client] = 0.0;
  s_BadRegCount[client] = 0;
  s_BadRegShotHead[client] = 0;
  s_BadRegShotLen[client] = 0;
  s_BadRegQueryId[client] = 0;
  s_BadRegQueryLeft[client] = 0;
  s_BadRegQueryBuf[client][0] = '\0';
  s_BadRegQueryStarted[client] = 0.0;
}

static void BadReg_WriteLine(const char[] line) {
  if (s_BadRegFile == null) {
    char path[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, path, sizeof(path), BADREG_LOG_FILE);
    s_BadRegFile = OpenFile(path, "a");
    if (s_BadRegFile == null) {
      return;
    }
  }
  char stamp[32];
  FormatTime(stamp, sizeof(stamp), "%Y-%m-%d %H:%M:%S", GetTime());
  s_BadRegFile.WriteLine("time=%s\t%s", stamp, line);
  s_BadRegFile.Flush();
}

public void BadReg_Event_RoundStart(Event event, const char[] name, bool dontBroadcast) {
  s_BadRegRoundEnded = false;
  s_StallRoundStart = GetEngineTime();
  s_StallFreezeEnd = 0.0;
}

public void BadReg_Event_FreezeEnd(Event event, const char[] name, bool dontBroadcast) {
  s_StallFreezeEnd = GetEngineTime();
}

public void BadReg_Event_RoundEnd(Event event, const char[] name, bool dontBroadcast) {
  s_BadRegRoundEnded = true;
}

static bool BadReg_IsHuman(int client) {
  return client > 0 && client <= MaxClients && IsClientInGame(client) && !IsFakeClient(client);
}

/**
 * Distance from point p to the ray (origin, dir); dir must be unit length.
 * -1.0 when p is behind the shooter.
 */
static float BadReg_RayDist(const float origin[3], const float dir[3], const float p[3]) {
  float v[3];
  SubtractVectors(p, origin, v);
  float t = GetVectorDotProduct(v, dir);
  if (t < 0.0) {
    return -1.0;
  }
  float c[3];
  c[0] = origin[0] + dir[0] * t - p[0];
  c[1] = origin[1] + dir[1] * t - p[1];
  c[2] = origin[2] + dir[2] * t - p[2];
  return GetVectorLength(c);
}

// A shot was fired: notes where it went and who was near, to look at shots that
// should have hit.
public void BadReg_Event_WeaponFire(Event event, const char[] name, bool dontBroadcast) {
  if (!g_BadRegEnableCvar.BoolValue) {
    return;
  }
  int client = GetClientOfUserId(event.GetInt("userid"));
  if (!BadReg_IsHuman(client)) {
    return;
  }

  BadRegShot shot;
  shot.tick = GetGameTickCount();
  event.GetString("weapon", shot.weapon, 32);
  GetClientEyePosition(client, shot.eye);
  GetClientEyeAngles(client, shot.ang);
  shot.hit[0] = '\0';
  shot.nearest[0] = '\0';
  shot.missDist = -1.0;

  // Nearest enemy to the view ray (head or chest), present positions:
  // triage only, the lag-compensated positions are what the server used.
  float dir[3];
  GetAngleVectors(shot.ang, dir, NULL_VECTOR, NULL_VECTOR);
  int team = GetClientTeam(client);
  float best = -1.0;
  int bestClient = 0;
  float point[3];
  for (int i = 1; i <= MaxClients; i++) {
    if (i == client || !IsClientInGame(i) || !IsPlayerAlive(i)) {
      continue;
    }
    int otherTeam = GetClientTeam(i);
    if (otherTeam < 2 || otherTeam == team) {
      continue;
    }
    GetClientEyePosition(i, point);
    float d = BadReg_RayDist(shot.eye, dir, point);
    if (d >= 0.0 && (best < 0.0 || d < best)) {
      best = d;
      bestClient = i;
    }
    GetClientAbsOrigin(i, point);
    point[2] += 40.0;
    d = BadReg_RayDist(shot.eye, dir, point);
    if (d >= 0.0 && (best < 0.0 || d < best)) {
      best = d;
      bestClient = i;
    }
  }
  if (bestClient > 0) {
    GetClientName(bestClient, shot.nearest, 64);
    shot.missDist = best;
  }

  int slot = s_BadRegShotHead[client];
  s_BadRegShots[client * BADREG_SHOTS + slot] = shot;
  s_BadRegShotHead[client] = (slot + 1) % BADREG_SHOTS;
  if (s_BadRegShotLen[client] < BADREG_SHOTS) {
    s_BadRegShotLen[client]++;
  }
}

// Somebody was hit: links the hit to the shot.
public void BadReg_Event_PlayerHurt(Event event, const char[] name, bool dontBroadcast) {
  if (!g_BadRegEnableCvar.BoolValue) {
    return;
  }
  int attacker = GetClientOfUserId(event.GetInt("attacker"));
  int victim = GetClientOfUserId(event.GetInt("userid"));
  if (!BadReg_IsHuman(attacker) || victim <= 0 || s_BadRegShotLen[attacker] == 0) {
    return;
  }
  // Attach to the attacker's latest shot if it was fired this tick or the last.
  int slot = (s_BadRegShotHead[attacker] + BADREG_SHOTS - 1) % BADREG_SHOTS;
  int idx = attacker * BADREG_SHOTS + slot;
  if (GetGameTickCount() - s_BadRegShots[idx].tick > 1) {
    return;
  }
  char victimName[48];
  GetClientName(victim, victimName, sizeof(victimName));
  ReplaceString(victimName, sizeof(victimName), "\t", " ");
  ReplaceString(victimName, sizeof(victimName), ";", ",");
  char add[96];
  FormatEx(add, sizeof(add), "%s/hg%d/-%d", victimName, event.GetInt("hitgroup"), event.GetInt("dmg_health"));

  BadRegShot shot;
  shot = s_BadRegShots[idx];
  if (shot.hit[0] != '\0') {
    StrCat(shot.hit, 96, "+");
  }
  StrCat(shot.hit, 96, add);
  s_BadRegShots[idx] = shot;
}

static void BadReg_Phase(char[] buffer, int maxlen) {
  if (GameRules_GetProp("m_bWarmupPeriod") != 0) {
    strcopy(buffer, maxlen, "warmup");
  } else if (GameRules_GetProp("m_bFreezePeriod") != 0) {
    strcopy(buffer, maxlen, "freezetime");
  } else if (s_BadRegRoundEnded) {
    strcopy(buffer, maxlen, "round_end");
  } else {
    strcopy(buffer, maxlen, "live");
  }
}

/**
 * Console TextMsg (HUD_PRINTCONSOLE) to one client. Sent to the SourceTV
 * client it is recorded into the GOTV demo without anyone seeing it.
 */
static void BadReg_SendConsoleText(int target, const char[] text) {
  int clients[1];
  clients[0] = target;
  Handle msg = StartMessage("TextMsg", clients, 1, USERMSG_RELIABLE | USERMSG_BLOCKHOOKS);
  if (msg == null) {
    return;
  }
  if (GetUserMessageType() == UM_Protobuf) {
    Protobuf pb = UserMessageToProtobuf(msg);
    pb.SetInt("msg_dst", 2);
    pb.AddString("params", text);
    pb.AddString("params", "");
    pb.AddString("params", "");
    pb.AddString("params", "");
    pb.AddString("params", "");
  } else {
    BfWrite bf = UserMessageToBfWrite(msg);
    bf.WriteByte(2);
    bf.WriteString(text);
  }
  EndMessage();
}

// Command: shows your last shots.
public Action Command_BadReg(int client, int args) {
  if (!g_BadRegEnableCvar.BoolValue || !BadReg_IsHuman(client)) {
    return Plugin_Handled;
  }
  float now = GetEngineTime();
  if (s_BadRegLast[client] > 0.0 && now - s_BadRegLast[client] < BADREG_COOLDOWN) {
    PrintToChat(client, "%s Bad reg already noted a moment ago.", CSGOP_CHAT_PREFIX);
    return Plugin_Handled;
  }
  if (s_BadRegCount[client] >= BADREG_MAX_PER_MAP) {
    PrintToChat(client, "%s You have marked %d bad regs this map; that is the limit.",
                CSGOP_CHAT_PREFIX, BADREG_MAX_PER_MAP);
    return Plugin_Handled;
  }
  s_BadRegLast[client] = now;
  s_BadRegCount[client]++;

  int id = s_BadRegNextId++;
  int tick = GetGameTickCount();
  float interval = GetTickInterval();

  char mapName[PLATFORM_MAX_PATH];
  GetCurrentMap(mapName, sizeof(mapName));
  char demo[PLATFORM_MAX_PATH];
  int demoTick = -1;
  if (IsMatchDemoRecording()) {
    GetMatchDemoName(demo, sizeof(demo));
    demoTick = tick - GetMatchDemoStartTick();
  }
  int round = GameRules_GetProp("m_totalRoundsPlayed") + 1;
  char phase[16];
  BadReg_Phase(phase, sizeof(phase));

  char steamid[32];
  if (!GetClientAuthId(client, AuthId_SteamID64, steamid, sizeof(steamid))) {
    strcopy(steamid, sizeof(steamid), "unknown");
  }
  char playerName[64];
  GetClientName(client, playerName, sizeof(playerName));
  ReplaceString(playerName, sizeof(playerName), "\t", " ");

  // Last shots, oldest first.
  char shots[2048];
  shots[0] = '\0';
  int len = s_BadRegShotLen[client];
  for (int n = 0; n < len; n++) {
    int slot = (s_BadRegShotHead[client] + BADREG_SHOTS - len + n) % BADREG_SHOTS;
    BadRegShot shot;
    shot = s_BadRegShots[client * BADREG_SHOTS + slot];
    char one[256];
    FormatEx(one, sizeof(one), "%s%.3fs|%s|eye=%.1f,%.1f,%.1f|ang=%.2f,%.2f|near=%s|miss=%.1f|hit=%s",
             (n > 0) ? ";" : "",
             float(shot.tick - tick) * interval, shot.weapon,
             shot.eye[0], shot.eye[1], shot.eye[2], shot.ang[0], shot.ang[1],
             shot.nearest, shot.missDist, (shot.hit[0] != '\0') ? shot.hit : "-");
    ReplaceString(one, sizeof(one), "\t", " ");
    StrCat(shots, sizeof(shots), one);
  }

  char line[4096];
  FormatEx(line, sizeof(line),
           "id=%d\tkind=marker\tmatch=%s\tmap=%s\tround=%d\tphase=%s\tstate=%s\ttick=%d\tengine_time=%.4f"
           ... "\tdemo=%s\tdemo_tick=%d\tsteamid64=%s\tname=%s"
           ... "\tlat_out_ms=%.1f\tlat_in_ms=%.1f\tavglat_out_ms=%.1f\tavglat_in_ms=%.1f"
           ... "\tloss_out=%.4f\tloss_in=%.4f\tchoke_out=%.4f\tchoke_in=%.4f"
           ... "\tpkts_out=%.1f\tpkts_in=%.1f\tdata_out=%.0f\tdata_in=%.0f"
           ... "\tshots=%s",
           id, g_MatchID, mapName, round, phase, g_StateNames[view_as<int>(g_GameState)], tick, now,
           demo, demoTick, steamid, playerName,
           GetClientLatency(client, NetFlow_Outgoing) * 1000.0, GetClientLatency(client, NetFlow_Incoming) * 1000.0,
           GetClientAvgLatency(client, NetFlow_Outgoing) * 1000.0, GetClientAvgLatency(client, NetFlow_Incoming) * 1000.0,
           GetClientAvgLoss(client, NetFlow_Outgoing), GetClientAvgLoss(client, NetFlow_Incoming),
           GetClientAvgChoke(client, NetFlow_Outgoing), GetClientAvgChoke(client, NetFlow_Incoming),
           GetClientAvgPackets(client, NetFlow_Outgoing), GetClientAvgPackets(client, NetFlow_Incoming),
           GetClientAvgData(client, NetFlow_Outgoing), GetClientAvgData(client, NetFlow_Incoming),
           shots);
  BadReg_WriteLine(line);

  // Event stream (local events log + the host).
  char escName[128];
  JsonEscape(playerName, escName, sizeof(escName));
  char escDemo[PLATFORM_MAX_PATH];
  JsonEscape(demo, escDemo, sizeof(escDemo));
  char details[1024];
  FormatEx(details, sizeof(details),
           "\"badreg_id\": %d, \"tick\": %d, \"round\": %d, \"phase\": \"%s\", \"demo\": \"%s\", \"demo_tick\": %d, "
           ... "\"steamid64\": \"%s\", \"name\": \"%s\", \"ping_ms\": %d, \"loss_in\": %.4f, \"loss_out\": %.4f, "
           ... "\"choke_in\": %.4f, \"choke_out\": %.4f, \"backtrack_lock_2s\": %s, \"shots\": %d",
           id, tick, round, phase, escDemo, demoTick, steamid, escName,
           RoundToNearest(GetClientAvgLatency(client, NetFlow_Outgoing) * 1000.0),
           GetClientAvgLoss(client, NetFlow_Incoming), GetClientAvgLoss(client, NetFlow_Outgoing),
           GetClientAvgChoke(client, NetFlow_Incoming), GetClientAvgChoke(client, NetFlow_Outgoing),
           lockRecent ? "true" : "false", len);
  SendRemoteEvent("bad_reg", details);

  // Demo markers: GOTV (console text to the SourceTV client) and the
  // reporter's own recording (chat line to them only).
  char token[48];
  FormatEx(token, sizeof(token), "BADREG#%d@%d", id, tick);
  char tvText[96];
  FormatEx(tvText, sizeof(tvText), "[badreg] %s\n", token);
  for (int i = 1; i <= MaxClients; i++) {
    if (IsClientInGame(i) && IsClientSourceTV(i)) {
      BadReg_SendConsoleText(i, tvText);
    }
  }
  PrintToChat(client, "%s Bad reg noted (#%d), thanks. %s", CSGOP_CHAT_PREFIX, id, token);

  // Their interp/rate settings, answered asynchronously.
  if (s_BadRegQueryLeft[client] > 0) {
    BadReg_FlushQuery(client, true);
  }
  s_BadRegQueryId[client] = id;
  s_BadRegQueryLeft[client] = BADREG_CVAR_COUNT;
  s_BadRegQueryBuf[client][0] = '\0';
  s_BadRegQueryStarted[client] = now;
  for (int c = 0; c < BADREG_CVAR_COUNT; c++) {
    QueryClientConVar(client, g_BadRegCvarNames[c], BadReg_OnCvarAnswer, id);
  }
  CreateTimer(5.0, BadReg_Timer_FlushQuery, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
  return Plugin_Handled;
}

static void BadReg_FlushQuery(int client, bool incomplete) {
  char line[384];
  FormatEx(line, sizeof(line), "id=%d\tkind=cvars\tcomplete=%d\t%s",
           s_BadRegQueryId[client], incomplete ? 0 : 1, s_BadRegQueryBuf[client]);
  BadReg_WriteLine(line);
  s_BadRegQueryLeft[client] = 0;
  s_BadRegQueryBuf[client][0] = '\0';
}

public void BadReg_OnCvarAnswer(QueryCookie cookie, int client, ConVarQueryResult result,
                                const char[] cvarName, const char[] cvarValue, any value) {
  if (client <= 0 || client > MaxClients || s_BadRegQueryLeft[client] <= 0 || s_BadRegQueryId[client] != value) {
    return;
  }
  char part[64];
  if (result == ConVarQuery_Okay) {
    FormatEx(part, sizeof(part), "%s=%s\t", cvarName, cvarValue);
  } else {
    FormatEx(part, sizeof(part), "%s=?%d\t", cvarName, view_as<int>(result));
  }
  StrCat(s_BadRegQueryBuf[client], sizeof(s_BadRegQueryBuf[]), part);
  if (--s_BadRegQueryLeft[client] == 0) {
    s_BadRegQueryLeft[client] = 1;  // FlushQuery zeroes it
    BadReg_FlushQuery(client, false);
  }
}

public Action BadReg_Timer_FlushQuery(Handle timer, int userid) {
  int client = GetClientOfUserId(userid);
  // Only the marker this timer was made for: a newer marker restarts the clock.
  if (client > 0 && s_BadRegQueryLeft[client] > 0
      && GetEngineTime() - s_BadRegQueryStarted[client] >= 4.9) {
    BadReg_FlushQuery(client, true);
  }
  return Plugin_Stop;
}
