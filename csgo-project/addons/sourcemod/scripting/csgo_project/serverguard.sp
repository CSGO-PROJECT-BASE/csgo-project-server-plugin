/**
 * =============================================================================
 * Server guard (8 Oct 2026)
 *
 * Blocks the cheap tricks people use to lag or crash a game server:
 *
 *  1. No weapon drops during warmup. Warmup has endless money and buying
 *     anywhere, so pressing G (or buying over a gun you already hold, or
 *     dying) could fill the map with guns until the server runs out of
 *     entity slots and crashes. The drop key does nothing in warmup, and any
 *     gun that still lands on the floor in warmup (death, buying over one,
 *     ctrl-buy for a team mate) is removed straight away. The warmup configs
 *     also turn the death drops off. A once-a-second sweep removes anything
 *     that got past both.
 *  2. Entity slot guard, all match stages. If the server gets close to the
 *     2048 entity limit, guns lying on the floor are removed (never the bomb)
 *     before the engine can crash. Normal matches never get near it.
 *  3. Chat flood: more than csgop_guard_chat_max messages in 3 seconds and the
 *     rest are not sent until the 3 seconds are up.
 *  4. Team switch spam: one jointeam / spectate per second.
 *  5. Radio, chat wheel and ping spam: csgop_guard_radio_max per 3 seconds.
 *  6. No spawn protection in warmup (25 Oct 2026): a player who spawns in
 *     warmup can be shot straight away (no see-through "can't be hurt"
 *     seconds). The warmup configs set mp_respawn_immunitytime 0 as well;
 *     this also clears it on each spawn, so it is gone even before a match
 *     config has loaded. Same on the deathmatch server (no spawn protection
 *     there either, 25 Oct 2026).
 *  7. Engine settings that limit what one client can make the server do:
 *     net_chan_limit_msec (kicks a client whose packets eat too much server
 *     time), sv_quota_stringcmdspersecond (console commands per second per
 *     client) and sv_allowupload 0 (no files uploaded by players).
 *  8. Name and settings change spam (22 Dec 2026). Every change of a
 *     player's settings (name, clan tag, rate and the like) makes the server
 *     work: the plugin puts the match name and the league tag back each
 *     time. A cheat can send hundreds a second to lag the server, or flood
 *     chat with name changes. More than csgop_guard_settings_max changes in
 *     10 seconds, or more than csgop_guard_name_max new names in 60 seconds,
 *     and the player is kicked with a plain reason. The first 20 seconds
 *     after joining are not counted (a game sends many while it connects).
 *     Renaming once or twice never comes near either limit.
 * =============================================================================
 */

#define GUARD_WINDOW 3.0
#define GUARD_TEAM_WAIT 1.0
#define GUARD_NOTICE_WAIT 3.0
#define GUARD_EDICT_CHECK_SECONDS 5.0
#define GUARD_SETTINGS_WINDOW 10.0
#define GUARD_NAME_WINDOW 60.0
#define GUARD_SETTINGS_GRACE 20.0

ConVar g_GuardNetchanLimitCvar;
ConVar g_GuardEdictLimitCvar;
ConVar g_GuardChatMaxCvar;
ConVar g_GuardRadioMaxCvar;
ConVar g_GuardSettingsMaxCvar;
ConVar g_GuardNameMaxCvar;

static bool g_GuardMapRunning = false;

// Per-client counters. Each client index remembers whose counters they are
// (user id), so a new player in the same slot starts from zero.
static int g_GuardUser[MAXPLAYERS + 1];
static float g_GuardChatStart[MAXPLAYERS + 1];
static int g_GuardChatCount[MAXPLAYERS + 1];
static float g_GuardRadioStart[MAXPLAYERS + 1];
static int g_GuardRadioCount[MAXPLAYERS + 1];
static float g_GuardTeamAt[MAXPLAYERS + 1];
static float g_GuardNoticeAt[MAXPLAYERS + 1];
static float g_GuardJoinedAt[MAXPLAYERS + 1];
static float g_GuardSettingsStart[MAXPLAYERS + 1];
static int g_GuardSettingsCount[MAXPLAYERS + 1];
static float g_GuardNameStart[MAXPLAYERS + 1];
static int g_GuardNameCount[MAXPLAYERS + 1];
static bool g_GuardNameWarned[MAXPLAYERS + 1];
static bool g_GuardKicked[MAXPLAYERS + 1];
static char g_GuardLastName[MAXPLAYERS + 1][MAX_NAME_LENGTH];

static char g_GuardRadioCommands[][] = {
  "player_ping", "playerchatwheel", "playerradio", "radio", "radio1", "radio2", "radio3",
  "coverme", "takepoint", "holdpos", "regroup", "followme", "takingfire",
  "go", "fallback", "sticktog", "getinpos", "stormfront", "report", "roger",
  "enemyspot", "needbackup", "sectorclear", "inposition", "reportingin",
  "getout", "negative", "enemydown", "compliment", "thanks", "cheer",
  "go_a", "go_b", "sorry", "needrop"
};

// Sets up the limits that protect the server against somebody flooding it.
void Guard_OnPluginStart() {
  g_GuardNetchanLimitCvar = CreateConVar("csgop_guard_netchan_limit_msec", "100",
      "Sets net_chan_limit_msec: a client whose packets take more than this many milliseconds of server time is kicked. 0 leaves the server's own setting alone.",
      _, true, 0.0);
  g_GuardEdictLimitCvar = CreateConVar("csgop_guard_edict_limit", "1800",
      "When this many entity slots (of 2048) are in use, guns lying on the floor are removed so the server cannot crash. 0 turns it off.",
      _, true, 0.0, true, 2040.0);
  g_GuardChatMaxCvar = CreateConVar("csgop_guard_chat_max", "6",
      "Most chat messages one player can send in 3 seconds. 0 turns the limit off.",
      _, true, 0.0);
  g_GuardRadioMaxCvar = CreateConVar("csgop_guard_radio_max", "5",
      "Most radio, chat wheel and ping commands one player can send in 3 seconds. 0 turns the limit off.",
      _, true, 0.0);
  g_GuardSettingsMaxCvar = CreateConVar("csgop_guard_settings_max", "40",
      "Most settings changes (name, clan tag, rate...) one player can send in 10 seconds before being kicked. 0 turns the limit off.",
      _, true, 0.0);
  g_GuardNameMaxCvar = CreateConVar("csgop_guard_name_max", "8",
      "Most new names one player can pick in 60 seconds before being kicked. 0 turns the limit off.",
      _, true, 0.0);

  AddCommandListener(Guard_Command_Drop, "drop");
  AddCommandListener(Guard_Command_Team, "jointeam");
  AddCommandListener(Guard_Command_Team, "spectate");
  for (int i = 0; i < sizeof(g_GuardRadioCommands); i++) {
    AddCommandListener(Guard_Command_Radio, g_GuardRadioCommands[i]);
  }

  HookEvent("player_spawn", Guard_Event_PlayerSpawn);

  CreateTimer(1.0, Timer_GuardWarmupSweep, _, TIMER_REPEAT);
  CreateTimer(GUARD_EDICT_CHECK_SECONDS, Timer_GuardEdicts, _, TIMER_REPEAT);
}

void Guard_OnMapStart() {
  g_GuardMapRunning = true;
  Guard_EnforceCvars();
}

void Guard_OnMapEnd() {
  g_GuardMapRunning = false;
}

void Guard_OnConfigsExecuted() {
  Guard_EnforceCvars();
}

void Guard_OnClientPutInServer(int client) {
  Guard_ResetClient(client);
}

// Starts a player's counters again.
static void Guard_ResetClient(int client) {
  g_GuardUser[client] = IsClientConnected(client) ? GetClientUserId(client) : 0;
  g_GuardChatStart[client] = 0.0;
  g_GuardChatCount[client] = 0;
  g_GuardRadioStart[client] = 0.0;
  g_GuardRadioCount[client] = 0;
  g_GuardTeamAt[client] = 0.0;
  g_GuardNoticeAt[client] = 0.0;
  g_GuardJoinedAt[client] = GetEngineTime();
  g_GuardSettingsStart[client] = 0.0;
  g_GuardSettingsCount[client] = 0;
  g_GuardNameStart[client] = 0.0;
  g_GuardNameCount[client] = 0;
  g_GuardNameWarned[client] = false;
  g_GuardKicked[client] = false;
  g_GuardLastName[client][0] = '\0';
  if (IsClientConnected(client)) {
    GetClientInfo(client, "name", g_GuardLastName[client], sizeof(g_GuardLastName[]));
  }
}

/** Makes sure the counters in this slot belong to the player in it. */
static void Guard_CheckOwner(int client) {
  if (g_GuardUser[client] != GetClientUserId(client)) {
    Guard_ResetClient(client);
  }
}

static void Guard_SetCvarInt(const char[] name, int value) {
  ConVar cv = FindConVar(name);
  if (cv != null && cv.IntValue != value) {
    cv.SetInt(value);
  }
}

// ---------------------------------------------------------------------------
// No spawn protection in warmup
// ---------------------------------------------------------------------------
public void Guard_Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast) {
  if (!Guard_IsWarmup() && !DM_IsOn()) {
    return;
  }
  int userid = event.GetInt("userid");
  // The game turns the protection on as part of the spawn; it is taken off
  // on the next frame, and once more a moment later in case the game sets it
  // again after the spawn has finished.
  RequestFrame(Guard_Frame_ClearSpawnProtection, userid);
  CreateTimer(0.2, Guard_Timer_ClearSpawnProtection, userid, TIMER_FLAG_NO_MAPCHANGE);
}

public void Guard_Frame_ClearSpawnProtection(int userid) {
  Guard_ClearSpawnProtection(GetClientOfUserId(userid));
}

public Action Guard_Timer_ClearSpawnProtection(Handle timer, int userid) {
  Guard_ClearSpawnProtection(GetClientOfUserId(userid));
  return Plugin_Stop;
}

static void Guard_ClearSpawnProtection(int client) {
  if (client <= 0 || !IsClientInGame(client) || !IsPlayerAlive(client) || (!Guard_IsWarmup() && !DM_IsOn())) {
    return;
  }
  if (HasEntProp(client, Prop_Send, "m_bGunGameImmunity") &&
      GetEntProp(client, Prop_Send, "m_bGunGameImmunity") != 0) {
    SetEntProp(client, Prop_Send, "m_bGunGameImmunity", 0);
  }
  if (HasEntProp(client, Prop_Send, "m_fImmuneToGunGameDamageTime")) {
    SetEntPropFloat(client, Prop_Send, "m_fImmuneToGunGameDamageTime", 0.0);
  }
}

void Guard_EnforceCvars() {
  int netchan = g_GuardNetchanLimitCvar.IntValue;
  if (netchan > 0) {
    Guard_SetCvarInt("net_chan_limit_msec", netchan);
  }
  // 40 is the engine's normal value: this only stops a config raising it.
  Guard_SetCvarInt("sv_quota_stringcmdspersecond", 40);
  Guard_SetCvarInt("sv_allowupload", 0);
}

/**
 * True during warmup: the plugin's own warmup stages, or the game itself
 * being in its warmup period (covers a server with no match loaded).
 */
bool Guard_IsWarmup() {
  if (g_GameState == ContState_Warmup || g_GameState == ContState_PreVeto ||
      g_GameState == ContState_Veto) {
    return true;
  }
  if (!g_GuardMapRunning) {
    return false;
  }
  return GameRules_GetProp("m_bWarmupPeriod") != 0;
}

/** One short notice per player every few seconds, so blocks never spam chat. */
static void Guard_Notice(int client, const char[] message) {
  float now = GetEngineTime();
  if (now - g_GuardNoticeAt[client] < GUARD_NOTICE_WAIT) {
    return;
  }
  g_GuardNoticeAt[client] = now;
  Csgop_Message(client, "%s", message);
}

// ---------------------------------------------------------------------------
// 1. Weapon drops in warmup
// ---------------------------------------------------------------------------
public Action Guard_Command_Drop(int client, const char[] command, int argc) {
  if (!IsValidClient(client) || IsFakeClient(client) || !Guard_IsWarmup()) {
    return Plugin_Continue;
  }
  // 28 Oct 2026: the GC's refund takes the gun out of the player's hands with
  // "drop cs_refund" and removes it straight away. Blocking that made every
  // refund of a held gun fail in warmup. Anyone typing it themselves only
  // loses their gun, because CS_OnCSWeaponDrop below removes it next frame.
  if (argc >= 1) {
    char marker[16];
    GetCmdArg(1, marker, sizeof(marker));
    if (StrEqual(marker, "cs_refund")) {
      return Plugin_Continue;
    }
  }
  Guard_CheckOwner(client);
  Guard_Notice(client, "You can't drop weapons during warmup.");
  return Plugin_Handled;
}

/**
 * Every drop the game makes (death, buying over a gun, ctrl-buy for a team
 * mate, and the drop key if it ever got through). In warmup the drop is let
 * happen, because stopping it part way through a buy or a death can leave a
 * player holding two guns in one slot, and the gun is removed on the next
 * frame instead.
 */
public Action CS_OnCSWeaponDrop(int client, int weaponIndex, bool donated) {
  if (Guard_IsWarmup() && weaponIndex > MaxClients && IsValidEntity(weaponIndex)) {
    RequestFrame(Guard_RemoveDroppedWeapon, EntIndexToEntRef(weaponIndex));
  }
  return Plugin_Continue;
}

public void Guard_RemoveDroppedWeapon(int ref) {
  int weapon = EntRefToEntIndex(ref);
  if (weapon == INVALID_ENT_REFERENCE || weapon <= MaxClients) {
    return;
  }
  if (Guard_IsFloorWeapon(weapon, true)) {
    RemoveEntity(weapon);
  }
}

/**
 * True for a weapon nobody is holding. allowBomb false leaves the bomb out
 * (it must never be removed during a live round).
 */
static bool Guard_IsFloorWeapon(int entity, bool allowBomb) {
  if (!IsValidEdict(entity)) {
    return false;
  }
  char cls[64];
  if (!GetEdictClassname(entity, cls, sizeof(cls)) || strncmp(cls, "weapon_", 7) != 0) {
    return false;
  }
  if (!allowBomb && StrEqual(cls, "weapon_c4")) {
    return false;
  }
  if (!HasEntProp(entity, Prop_Send, "m_hOwnerEntity")) {
    return false;
  }
  return GetEntPropEnt(entity, Prop_Send, "m_hOwnerEntity") == -1;
}

/** Safety net: in warmup nothing should be lying on the floor at all. */
public Action Timer_GuardWarmupSweep(Handle timer) {
  if (!g_GuardMapRunning || !Guard_IsWarmup()) {
    return Plugin_Continue;
  }
  int maxEnts = GetMaxEntities();
  for (int e = MaxClients + 1; e < maxEnts; e++) {
    if (Guard_IsFloorWeapon(e, true)) {
      RemoveEntity(e);
    }
  }
  return Plugin_Continue;
}

// ---------------------------------------------------------------------------
// 2. Entity slot guard
// ---------------------------------------------------------------------------
static int Guard_CountEdicts() {
  int used = 0;
  int maxEnts = GetMaxEntities();
  for (int e = 0; e < maxEnts; e++) {
    if (IsValidEdict(e)) {
      used++;
    }
  }
  return used;
}

// Removes loose items before the server runs out of room for them, which would
// crash it.
public Action Timer_GuardEdicts(Handle timer) {
  int limit = g_GuardEdictLimitCvar.IntValue;
  if (!g_GuardMapRunning || limit <= 0) {
    return Plugin_Continue;
  }
  int used = Guard_CountEdicts();
  if (used < limit) {
    return Plugin_Continue;
  }
  // Clear down to 200 under the limit so this does not fire every 5 seconds.
  int target = limit - 200;
  int removed = 0;
  int maxEnts = GetMaxEntities();
  for (int e = MaxClients + 1; e < maxEnts && used - removed > target; e++) {
    if (Guard_IsFloorWeapon(e, false)) {
      RemoveEntity(e);
      removed++;
    }
  }
  LogMessage("[CS:GO Project] Entity slots nearly full (%d in use, limit %d): removed %d guns lying on the floor.",
             used, limit, removed);
  Csgop_MessageToModerators("Entity slots nearly full ({LIGHT_RED}%d{NORMAL} in use). Removed {GREEN}%d{NORMAL} guns from the floor.",
                           used, removed);
  return Plugin_Continue;
}

// ---------------------------------------------------------------------------
// 3. Chat flood
// ---------------------------------------------------------------------------
/**
 * Called from OnClientSayCommand. Plugin_Handled stops the message.
 */
Action Guard_OnSay(int client) {
  int max = g_GuardChatMaxCvar.IntValue;
  if (max <= 0 || !IsValidClient(client) || IsFakeClient(client)) {
    return Plugin_Continue;
  }
  Guard_CheckOwner(client);
  float now = GetEngineTime();
  if (now - g_GuardChatStart[client] > GUARD_WINDOW) {
    g_GuardChatStart[client] = now;
    g_GuardChatCount[client] = 0;
  }
  g_GuardChatCount[client]++;
  if (g_GuardChatCount[client] > max) {
    Guard_Notice(client, "You are sending messages too fast. Wait a few seconds.");
    return Plugin_Handled;
  }
  return Plugin_Continue;
}

// ---------------------------------------------------------------------------
// 4. Team switch spam
// ---------------------------------------------------------------------------
public Action Guard_Command_Team(int client, const char[] command, int argc) {
  if (!IsValidClient(client) || IsFakeClient(client)) {
    return Plugin_Continue;
  }
  Guard_CheckOwner(client);
  float now = GetEngineTime();
  if (g_GuardTeamAt[client] > 0.0 && now - g_GuardTeamAt[client] < GUARD_TEAM_WAIT) {
    return Plugin_Handled;
  }
  g_GuardTeamAt[client] = now;
  return Plugin_Continue;
}

// ---------------------------------------------------------------------------
// 8. Name and settings change spam
// ---------------------------------------------------------------------------
/**
 * Called first for every settings change (playerjoinleave.sp). Returns true
 * when the player has been kicked, so the caller does no more work for them.
 */
bool Guard_OnClientSettingsChanged(int client) {
  if (client <= 0 || client > MaxClients || !IsClientConnected(client) || IsFakeClient(client) ||
      IsClientSourceTV(client) || IsClientReplay(client)) {
    return false;
  }
  Guard_CheckOwner(client);
  if (g_GuardKicked[client]) {
    return true;  // already on the way out; the kick takes a frame
  }
  float now = GetEngineTime();
  if (now - g_GuardJoinedAt[client] < GUARD_SETTINGS_GRACE) {
    // Connecting: the game sends a burst of these. Only remember the name.
    GetClientInfo(client, "name", g_GuardLastName[client], sizeof(g_GuardLastName[]));
    return false;
  }

  int settingsMax = g_GuardSettingsMaxCvar.IntValue;
  if (settingsMax > 0) {
    if (now - g_GuardSettingsStart[client] > GUARD_SETTINGS_WINDOW) {
      g_GuardSettingsStart[client] = now;
      g_GuardSettingsCount[client] = 0;
    }
    g_GuardSettingsCount[client]++;
    if (g_GuardSettingsCount[client] > settingsMax) {
      Guard_KickSpammer(client, "settings", g_GuardSettingsCount[client], GUARD_SETTINGS_WINDOW,
          "Your game sent too many settings changes. If you did not mean to, restart your game before you join again.");
      return true;
    }
  }

  // The name the player's own game asks for (not the match name the plugin
  // puts on them, and not a name change the host makes with csgop_setname).
  char name[MAX_NAME_LENGTH];
  GetClientInfo(client, "name", name, sizeof(name));
  if (StrEqual(name, g_GuardLastName[client]) || Guard_IsPluginGivenName(client, name)) {
    return false;
  }
  strcopy(g_GuardLastName[client], sizeof(g_GuardLastName[]), name);
  int nameMax = g_GuardNameMaxCvar.IntValue;
  if (nameMax <= 0) {
    return false;
  }
  if (now - g_GuardNameStart[client] > GUARD_NAME_WINDOW) {
    g_GuardNameStart[client] = now;
    g_GuardNameCount[client] = 0;
    g_GuardNameWarned[client] = false;
  }
  g_GuardNameCount[client]++;
  if (g_GuardNameCount[client] > nameMax) {
    Guard_KickSpammer(client, "name", g_GuardNameCount[client], GUARD_NAME_WINDOW,
        "You changed your name too many times. Wait a minute before you join again.");
    return true;
  }
  if (g_GuardNameCount[client] >= nameMax - 1 && !g_GuardNameWarned[client] && IsClientInGame(client)) {
    g_GuardNameWarned[client] = true;
    Csgop_Message(client, "{LIGHT_RED}Stop changing your name{NORMAL}, or you will be kicked.");
  }
  return false;
}

/**
 * True when this name is the match name the plugin itself put on the player
 * ("a player", or "(1)a player" while a stand-in still has it). Putting it on changes
 * the player's settings too, so it must not count as the player renaming.
 */
static bool Guard_IsPluginGivenName(int client, const char[] name) {
  char wanted[MAX_NAME_LENGTH];
  if (!IsClientInGame(client) || !Names_IsForcedPlayer(client, wanted, sizeof(wanted))) {
    return false;
  }
  if (StrEqual(name, wanted)) {
    return true;
  }
  int nameLen = strlen(name);
  int wantedLen = strlen(wanted);
  if (name[0] != '(' || nameLen <= wantedLen + 2) {
    return false;
  }
  return name[nameLen - wantedLen - 1] == ')' && StrEqual(name[nameLen - wantedLen], wanted);
}

static void Guard_KickSpammer(int client, const char[] what, int count, float window, const char[] reason) {
  g_GuardKicked[client] = true;
  LogMessage("[CS:GO Project] Kicking %L: %d %s changes in %.0f seconds", client, count, what, window);
  KickClient(client, "%s", reason);
}

// ---------------------------------------------------------------------------
// 5. Radio, chat wheel and ping spam
// ---------------------------------------------------------------------------
public Action Guard_Command_Radio(int client, const char[] command, int argc) {
  int max = g_GuardRadioMaxCvar.IntValue;
  if (max <= 0 || !IsValidClient(client) || IsFakeClient(client)) {
    return Plugin_Continue;
  }
  Guard_CheckOwner(client);
  float now = GetEngineTime();
  if (now - g_GuardRadioStart[client] > GUARD_WINDOW) {
    g_GuardRadioStart[client] = now;
    g_GuardRadioCount[client] = 0;
  }
  g_GuardRadioCount[client]++;
  if (g_GuardRadioCount[client] > max) {
    return Plugin_Handled;
  }
  return Plugin_Continue;
}
