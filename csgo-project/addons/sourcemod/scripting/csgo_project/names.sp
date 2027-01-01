/**
 * =============================================================================
 * CS:GO Project — names.sp
 *
 * In-game names are the launcher's, not the player's.
 *
 * The match config carries, per roster player, the username they chose in
 * the launcher ("players") and their rank tier when the lobby formed
 * ("ranks": "Star", "A1" .. "E3", or "" while they are still in placements).
 * While a match is loaded:
 *
 *   - every roster player is renamed to their launcher username ("a player")
 *     as soon as they are authed (the rank is no longer added to the name
 *     since 21 Nov 2026 - the in-game scoreboard shows it), and
 *     again whenever the engine or the player puts their own name back
 *     (player_changename, OnClientSettingsChanged);
 *   - their chat lines are re-sent with the rank in its ladder colour. The
 *     engine cannot colour part of a name, so the plugin intercepts the
 *     SayText2 user message, blocks it and prints its own copy of the line
 *     (the way chat-processor plugins do); the say command itself still
 *     reaches the server log and the demo untouched;
 *   - the names in the Elo/stats reports stay the bare username
 *     (Names_TrackClient): the tag is for people, not for the coordinator;
 *   - the "X changed name to Y" chat line is shown once per player per match
 *     (their first rename to the forced name). The client re-sends its own
 *     name every time any of its settings change, which happens many times
 *     while connecting, and each time the engine puts it back and the plugin
 *     renames them again - without this the chat got 10 to 20 lines per
 *     player. Those repeats are hidden (the SayText2 line and the
 *     player_changename event), the rename itself still happens.
 *
 * Moderators, spectators and anyone not on a roster are left alone. Original
 * names are put back when the match data is reset.
 * =============================================================================
 */

#define RANK_LENGTH 16
#define RANK_SEPARATOR " | "

StringMap g_LauncherNames;                        // SteamID64 -> launcher username.
StringMap g_PlayerRanks;                          // SteamID64 -> rank tier ("" = placements).
char g_NameBeforeForce[MAXPLAYERS + 1][MAX_NAME_LENGTH];  // "" = never renamed.
ConVar g_ForceNamesCvar;
ConVar g_RankChatColorsCvar;
bool g_NameChangeShown[MAXPLAYERS + 1];           // The one allowed "changed name" line went out.
bool g_NameAnnounce[MAXPLAYERS + 1];              // That one line is going out right now (see Names_EnforceClient).
bool g_NameEnforcing[MAXPLAYERS + 1];             // Names_EnforceClient is renaming this client right now.
bool g_NameQuiet;                                 // csgop_setname is renaming: no chat line at all (names_rename.sp).

void Names_OnPluginStart() {
  g_LauncherNames = new StringMap();
  g_PlayerRanks = new StringMap();
  g_ForceNamesCvar = CreateConVar("csgop_force_launcher_names", "1",
      "Rename roster players to their launcher username while a match is loaded and keep it that way.");
  g_RankChatColorsCvar = CreateConVar("csgop_rank_chat_colors", "1",
      "Re-send roster players' chat lines with their rank tag drawn in its ladder colour.");

  HookEvent("player_changename", Event_PlayerChangeNamePre, EventHookMode_Pre);
  HookEvent("player_changename", Event_PlayerChangeName, EventHookMode_Post);

  UserMsg sayText2 = GetUserMessageId("SayText2");
  if (sayText2 != INVALID_MESSAGE_ID) {
    HookUserMessage(sayText2, UserMsg_SayText2, true);
  } else {
    LogError("[CS:GO Project] SayText2 user message not found; rank chat colours disabled.");
  }
}

/**
 * Called from ResetMatchData: forgets the roster's names and ranks and gives
 * every renamed player their own name back.
 */
void Names_OnMatchReset() {
  g_LauncherNames.Clear();
  g_PlayerRanks.Clear();
  for (int i = 1; i <= MaxClients; i++) {
    if (g_NameBeforeForce[i][0] != '\0') {
      if (IsValidClient(i) && !IsFakeClient(i)) {
        SetClientName(i, g_NameBeforeForce[i]);
      }
      g_NameBeforeForce[i][0] = '\0';
    }
    g_NameChangeShown[i] = false;
  }
}

void Names_OnClientDisconnect(int client) {
  g_NameBeforeForce[client][0] = '\0';
  g_NameChangeShown[client] = false;
  g_NameEnforcing[client] = false;
  g_NameAnnounce[client] = false;
}

// ---------------------------------------------------------------------------
// Match config
// ---------------------------------------------------------------------------

/**
 * Reads the optional "ranks" block of a team section (the KeyValues cursor
 * sits on the team section): "<steamid>" "<tier>", one per roster player.
 */
void Names_LoadRanksFromKv(KeyValues kv) {
  if (!kv.JumpToKey("ranks")) {
    return;
  }
  if (kv.GotoFirstSubKey(false)) {
    do {
      char auth[AUTH_LENGTH], steam64[AUTH_LENGTH], rank[RANK_LENGTH];
      kv.GetSectionName(auth, sizeof(auth));
      kv.GetString(NULL_STRING, rank, sizeof(rank), "");
      TrimString(rank);
      if (ConvertAuthToSteam64(auth, steam64, sizeof(steam64))) {
        g_PlayerRanks.SetString(steam64, rank);
      }
    } while (kv.GotoNextKey(false));
    kv.GoBack();
  }
  kv.GoBack();
}

/**
 * Records a roster player's launcher username (the value of their "players"
 * entry). Empty names are ignored: with nothing to force, the player keeps
 * their own name.
 */
void Names_SetLauncherName(const char[] steam64, const char[] username) {
  if (strlen(username) > 0) {
    g_LauncherNames.SetString(steam64, username);
  }
}

bool Names_GetLauncherName(const char[] auth, char[] buffer, int maxlen) {
  return g_LauncherNames.GetString(auth, buffer, maxlen) && strlen(buffer) > 0;
}

bool Names_GetRank(const char[] auth, char[] buffer, int maxlen) {
  return g_PlayerRanks.GetString(auth, buffer, maxlen) && strlen(buffer) > 0;
}

/**
 * The name the server wants this roster player to carry: their launcher
 * username, with no rank added. False when the config
 * carried no username for them (a manual csgop_addplayer without a name, a
 * moderator, a spectator).
 */
bool Names_BuildForcedName(const char[] auth, char[] buffer, int maxlen) {
  char username[MAX_NAME_LENGTH];
  if (!Names_GetLauncherName(auth, username, sizeof(username))) {
    return false;
  }
  // 21 Nov 2026: the rank is no longer added to the name ("a player | C1"):
  // the in-game scoreboard shows each player's rank now. The name is the
  // bare launcher username; the rank still colours their chat lines below.
  strcopy(buffer, maxlen, username);
  return true;
}

/**
 * Stores the name the reports and chat reminders should use for a player:
 * their launcher username when the match config carried one, else whatever
 * the engine calls them. Replaces the bare GetClientName + g_PlayerNames
 * writes on connect/disconnect, so a forced "a player | C1" never reaches the
 * Elo payload as the player's name.
 */
void Names_TrackClient(int client, const char[] auth) {
  char name[MAX_NAME_LENGTH];
  if (!Names_GetLauncherName(auth, name, sizeof(name))) {
    GetClientName(client, name, sizeof(name));
  }
  g_PlayerNames.SetString(auth, name);
}

// ---------------------------------------------------------------------------
// Enforcement
// ---------------------------------------------------------------------------

/**
 * Renames the client to their forced name if they are a roster player and
 * do not carry it already. Safe to call from the name-change callbacks: a
 * client already named correctly is left alone, so the rename it causes does
 * not loop.
 */
/**
 * True when this client is a roster player whose name the plugin is forcing
 * right now; wanted gets the forced name.
 */
bool Names_IsForcedPlayer(int client, char[] wanted, int maxlen) {
  if (!g_ForceNamesCvar.BoolValue || g_GameState == ContState_None) {
    return false;
  }
  if (client < 1 || client > MaxClients || !IsAuthedPlayer(client)) {
    return false;
  }
  char auth[AUTH_LENGTH];
  if (!GetAuth(client, auth, sizeof(auth))) {
    return false;
  }
  return Names_BuildForcedName(auth, wanted, maxlen);
}

/**
 * True when `current` is the forced name, or the forced name with the mark
 * the engine puts in front of a name somebody else already carries:
 * "(1)a player", "(2)a player".
 *
 */
bool Names_IsForcedOrMarked(const char[] current, const char[] wanted) {
  if (StrEqual(current, wanted)) {
    return true;
  }
  if (current[0] != '(') {
    return false;
  }
  int i = 1;
  while (current[i] >= '0' && current[i] <= '9') {
    i++;
  }
  return i > 1 && current[i] == ')' && StrEqual(current[i + 1], wanted);
}

/**
 * Makes room for a forced name: a bot carrying exactly that name (the
 * stand-in that played for this player while they were away) is renamed, so
 * the returning player gets their own name and not "(1)name". The bot leaves
 * at the end of the round anyway.
 */
void Names_FreeNameFromBots(int client, const char[] wanted) {
  for (int i = 1; i <= MaxClients; i++) {
    if (i == client || !IsClientConnected(i) || !IsFakeClient(i)) {
      continue;
    }
    char held[MAX_NAME_LENGTH];
    GetClientName(i, held, sizeof(held));
    if (!StrEqual(held, wanted)) {
      continue;
    }
    char renamed[MAX_NAME_LENGTH];
    Format(renamed, sizeof(renamed), "%s (leaving)", wanted);
    SetClientName(i, renamed);
  }
}

void Names_EnforceClient(int client) {
  // Never from inside itself: SetClientName below fires the name-change
  // event, whose callback comes straight back here.
  if (client < 1 || client > MaxClients || g_NameEnforcing[client]) {
    return;
  }
  char wanted[MAX_NAME_LENGTH];
  if (!Names_IsForcedPlayer(client, wanted, sizeof(wanted))) {
    return;
  }
  char current[MAX_NAME_LENGTH];
  GetClientName(client, current, sizeof(current));
  if (StrEqual(current, wanted)) {
    return;
  }
  g_NameEnforcing[client] = true;
  Names_FreeNameFromBots(client, wanted);
  // Still taken (by another person): the engine has already given this
  // player the marked form, and asking again would only get the same answer.
  if (!Names_IsForcedOrMarked(current, wanted) || !Names_IsNameTaken(client, wanted)) {
    if (g_NameBeforeForce[client][0] == '\0') {
      strcopy(g_NameBeforeForce[client], MAX_NAME_LENGTH, current);
    }
    // The "changed name" chat line is sent from inside SetClientName. Only
    // the very first rename of this player may show it; the flag is up for
    // exactly that one call (see Names_FilterNameChangeLine).
    bool announce = !g_NameChangeShown[client];
    g_NameAnnounce[client] = announce;
    SetClientName(client, wanted);
    g_NameAnnounce[client] = false;
    if (announce) {
      g_NameChangeShown[client] = true;
    }
  }
  g_NameEnforcing[client] = false;
}

/**
 * True when somebody other than this client carries exactly this name.
 */
bool Names_IsNameTaken(int client, const char[] name) {
  for (int i = 1; i <= MaxClients; i++) {
    if (i == client || !IsClientConnected(i)) {
      continue;
    }
    char held[MAX_NAME_LENGTH];
    GetClientName(i, held, sizeof(held));
    if (StrEqual(held, name)) {
      return true;
    }
  }
  return false;
}

void Names_EnforceAll() {
  for (int i = 1; i <= MaxClients; i++) {
    if (IsAuthedPlayer(i)) {
      Names_EnforceClient(i);
    }
  }
}

/**
 * Keeps the name-change event of a forced player off the clients (the chat
 * line itself is handled in UserMsg_SayText2). The server-side Post hook
 * below still runs and puts the forced name back.
 */
public Action Event_PlayerChangeNamePre(Event event, const char[] name, bool dontBroadcast) {
  int client = GetClientOfUserId(event.GetInt("userid"));
  char wanted[MAX_NAME_LENGTH];
  if (g_NameQuiet || (client > 0 && Names_IsForcedPlayer(client, wanted, sizeof(wanted)))) {
    event.BroadcastDisabled = true;
  }
  return Plugin_Continue;
}

public void Event_PlayerChangeName(Event event, const char[] name, bool dontBroadcast) {
  int client = GetClientOfUserId(event.GetInt("userid"));
  if (client > 0) {
    Names_EnforceClient(client);
  }
}

/**
 * The engine re-applies the client's own "name" cvar whenever any of their
 * userinfo changes, which would quietly undo SetClientName; this puts the
 * forced name straight back.
 */
void Names_OnClientSettingsChanged(int client) {
  Names_EnforceClient(client);
}
