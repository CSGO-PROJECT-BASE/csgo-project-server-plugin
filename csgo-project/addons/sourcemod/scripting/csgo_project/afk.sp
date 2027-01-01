/**
 * =============================================================================
 * CS:GO Project — afk.sp
 *
 * AFK handling (added 25 October 2026, plugin 2.26).
 *
 *   csgop_afk_warn_seconds (25): the player is warned on screen with a beep,
 *     then shown a countdown.
 *   csgop_afk_seconds (40): the player is marked AFK. At most once a round.
 *
 * Every mark is sent to the host as "player_afk", a removal as
 * "player_afk_removed", and a line goes into
 * logs/csgo_project_reports.log as well.
 * =============================================================================
 */

#define AFK_KICK_MESSAGE "Removed from the match for being AFK. You can rejoin, but your abandon countdown is running."

ConVar g_AfkSecondsCvar;
ConVar g_AfkWarnSecondsCvar;
ConVar g_AfkStrikesCvar;
StringMap g_AfkStrikes;                 // SteamID64 -> AFK marks this match.

static int s_AfkLastButtons[MAXPLAYERS + 1];
static bool s_AfkInput[MAXPLAYERS + 1];          // any input since the last tick
static int s_AfkIdleSeconds[MAXPLAYERS + 1];     // alive seconds with no input
static bool s_AfkMarkedThisRound[MAXPLAYERS + 1];
static bool s_AfkRoundOver = false;              // between round_end and round_start

void Afk_OnPluginStart() {
  g_AfkSecondsCvar = CreateConVar("csgop_afk_seconds", "40",
      "Seconds alive with no key or mouse input before a player in a live match is marked AFK. 0 turns AFK handling off.",
      0, true, 0.0);
  g_AfkWarnSecondsCvar = CreateConVar("csgop_afk_warn_seconds", "25",
      "Seconds alive with no input before the player is warned that they are about to be marked AFK.",
      0, true, 0.0);
  g_AfkStrikesCvar = CreateConVar("csgop_afk_strikes_to_remove", "3",
      "AFK marks in one match that get a player removed from it. 0 means warn only, never remove.",
      0, true, 0.0);
  g_AfkStrikes = new StringMap();
  HookEvent("round_start", Afk_Event_RoundStart, EventHookMode_PostNoCopy);
  HookEvent("round_end", Afk_Event_RoundEnd, EventHookMode_PostNoCopy);
  // Runs for the life of the plugin (no map change flag), so it never needs
  // restarting.
  CreateTimer(1.0, Afk_Timer_Tick, _, TIMER_REPEAT);
}

/**
 * Forgets every AFK count. Called with the abandon reset, which runs on a new
 * match load or a match reset but not between the maps of a series.
 */
void Afk_Reset() {
  if (g_AfkStrikes != null) {
    g_AfkStrikes.Clear();
  }
  for (int i = 0; i <= MaxClients; i++) {
    s_AfkIdleSeconds[i] = 0;
    s_AfkMarkedThisRound[i] = false;
  }
}

void Afk_OnClientPutInServer(int client) {
  s_AfkLastButtons[client] = 0;
  s_AfkInput[client] = false;
  s_AfkIdleSeconds[client] = 0;
  s_AfkMarkedThisRound[client] = false;
}

/** Called for every user command from OnPlayerRunCmd. Kept as cheap as possible. */
void Afk_OnRunCmd(int client, int buttons, const int mouse[2]) {
  if (buttons != s_AfkLastButtons[client] || mouse[0] != 0 || mouse[1] != 0) {
    s_AfkLastButtons[client] = buttons;
    s_AfkInput[client] = true;
  }
}

/** True when this player was marked AFK in the round now being played. */
bool Afk_MarkedThisRound(int client) {
  return client > 0 && client <= MaxClients && s_AfkMarkedThisRound[client];
}

public void Afk_Event_RoundStart(Event event, const char[] name, bool dontBroadcast) {
  s_AfkRoundOver = false;
  for (int i = 0; i <= MaxClients; i++) {
    s_AfkMarkedThisRound[i] = false;
  }
}

public void Afk_Event_RoundEnd(Event event, const char[] name, bool dontBroadcast) {
  s_AfkRoundOver = true;
}

public Action Afk_Timer_Tick(Handle timer) {
  int limit = g_AfkSecondsCvar.IntValue;
  int warn = g_AfkWarnSecondsCvar.IntValue;
  bool counting = limit > 0 && g_GameState == ContState_Live && !(g_IsPaused && g_PauseHolding) && !s_AfkRoundOver;
  // The count starts when round 1 really starts.
  bool firstFreeze = counting && GameRules_GetProp("m_totalRoundsPlayed") == 0 && GameRules_GetProp("m_bFreezePeriod") != 0;

  for (int i = 1; i <= MaxClients; i++) {
    if (!IsClientInGame(i) || IsFakeClient(i)) {
      continue;
    }
    if (firstFreeze) {
      s_AfkInput[i] = false;
      s_AfkIdleSeconds[i] = 0;
      continue;
    }
    if (s_AfkInput[i]) {
      s_AfkInput[i] = false;
      if (s_AfkIdleSeconds[i] >= warn && warn > 0 && counting) {
        PrintHintText(i, "Thanks, you are not AFK.");
      }
      s_AfkIdleSeconds[i] = 0;
      continue;
    }
    if (!counting || !IsPlayerAlive(i)) {
      continue;
    }
    int side = GetClientTeam(i);
    if (side != CS_TEAM_T && side != CS_TEAM_CT) {
      continue;
    }
    char auth[AUTH_LENGTH];
    if (!GetAuth(i, auth, sizeof(auth))) {
      continue;
    }
    ContTeam team = GetAuthMatchTeam(auth);
    if (team != ContTeam_1 && team != ContTeam_2) {
      continue;
    }

    if (s_AfkIdleSeconds[i] < limit) {
      s_AfkIdleSeconds[i]++;
    }
    int idle = s_AfkIdleSeconds[i];

    if (idle >= limit) {
      // Already marked this round: hold here, and the mark for the next round
      // comes on the first second of it.
      if (!s_AfkMarkedThisRound[i]) {
        s_AfkIdleSeconds[i] = 0;
        Afk_Mark(i, auth, team);
      }
    } else if (warn > 0 && idle >= warn && !s_AfkMarkedThisRound[i]) {
      if (idle == warn) {
        ClientCommand(i, "play buttons/blip1.wav");
        Csgop_Message(i, "{LIGHT_RED}Are you there?{NORMAL} Move your mouse or press a key, or you will be marked AFK.");
      }
      PrintCenterText(i, "AFK check: move in %d seconds or you will be marked AFK", limit - idle);
    }
  }
  return Plugin_Continue;
}

// A player stands still too long: tells their team mates.
static void Afk_Mark(int client, const char[] auth, ContTeam team) {
  s_AfkMarkedThisRound[client] = true;
  int strikes = 0;
  g_AfkStrikes.GetValue(auth, strikes);
  strikes++;
  g_AfkStrikes.SetValue(auth, strikes);

  int removeAt = g_AfkStrikesCvar.IntValue;
  int round = GameRules_GetProp("m_totalRoundsPlayed") + 1;
  char name[MAX_NAME_LENGTH];
  GetClientName(client, name, sizeof(name));

  LogMessage("[CS:GO Project] %s (%s) marked AFK (%d of %d), map %d round %d.",
             name, auth, strikes, removeAt, g_MapNumber + 1, round);
  char details[256];
  Format(details, sizeof(details),
         "\"steamid64\": \"%s\", \"team\": \"team%d\", \"afk_count\": %d, \"remove_at\": %d, "
         ... "\"map_number\": %d, \"round\": %d",
         auth, view_as<int>(team) + 1, strikes, removeAt, g_MapNumber, round);
  SendRemoteEvent("player_afk", details);

  if (removeAt > 0 && strikes >= removeAt) {
    Afk_Remove(client, auth, team, strikes, name, round);
    return;
  }

  ClientCommand(client, "play buttons/blip1.wav");
  if (removeAt > 0) {
    PrintCenterText(client, "You were marked AFK (%d of %d)", strikes, removeAt);
    Csgop_Message(client, "You were marked {LIGHT_RED}AFK{NORMAL} (%d of %d). This round does not count towards your match drops.",
                 strikes, removeAt);
    if (strikes == removeAt - 1) {
      Csgop_Message(client, "{LIGHT_RED}Last warning:{NORMAL} be AFK once more and you will be removed from the match.");
    }
  } else {
    PrintCenterText(client, "You were marked AFK");
    Csgop_Message(client, "You were marked {LIGHT_RED}AFK{NORMAL}. This round does not count towards your match drops.");
  }

  // Teammates only; the player has had their own message above.
  char line[256];
  if (removeAt > 0) {
    Format(line, sizeof(line), "{LIGHT_RED}%s{NORMAL} is AFK (%d of %d before they are removed).", name, strikes, removeAt);
  } else {
    Format(line, sizeof(line), "{LIGHT_RED}%s{NORMAL} is AFK.", name);
  }
  Colorize(line, sizeof(line));
  for (int i = 1; i <= MaxClients; i++) {
    if (i != client && IsValidClient(i) && !IsFakeClient(i) && GetClientMatchTeam(i) == team) {
      PrintToChat(i, "%s %s", CSGOP_CHAT_PREFIX, line);
    }
  }
}

static void Afk_Remove(int client, const char[] auth, ContTeam team, int strikes,
                       const char[] name, int round) {
  // Local audit copy, next to the player reports.
  char logPath[PLATFORM_MAX_PATH];
  BuildPath(Path_SM, logPath, sizeof(logPath), REPORTS_LOG_FILE);
  File log = OpenFile(logPath, "a");
  if (log != null) {
    char timeStamp[64];
    FormatTime(timeStamp, sizeof(timeStamp), "%Y-%m-%d %H:%M:%S", GetTime());
    log.WriteLine("[%s] match=%s AUTOMATIC AFK removal: %s(%s) marked AFK %d times, map %d round %d",
                  timeStamp, g_MatchID, name, auth, strikes, g_MapNumber + 1, round);
    delete log;
  }

  char escName[MAX_NAME_LENGTH * 2];
  JsonEscape(name, escName, sizeof(escName));
  char details[512];
  Format(details, sizeof(details),
         "\"reported\": {\"steamid64\": \"%s\", \"name\": \"%s\", \"team\": \"team%d\"}, "
         ... "\"afk_count\": %d, \"afk_seconds\": %d, \"map_number\": %d, \"round\": %d",
         auth, escName, view_as<int>(team) + 1, strikes, g_AfkSecondsCvar.IntValue, g_MapNumber, round);
  SendRemoteEvent("player_afk_removed", details);

  Csgop_MessageToAll("{LIGHT_RED}%s{NORMAL} was removed from the match for being AFK.", name);
  CreateTimer(0.1, Afk_Timer_Kick, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
}

public Action Afk_Timer_Kick(Handle timer, int userid) {
  int client = GetClientOfUserId(userid);
  if (client > 0 && IsClientConnected(client)) {
    KickClient(client, "%s", AFK_KICK_MESSAGE);
  }
  return Plugin_Stop;
}
