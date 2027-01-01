/**
 * =============================================================================
 * CS:GO Project — util.sp
 * Generic helpers (chat messaging with the [CS:GO Project] tag, Steam ID
 * normalization, team helpers, timers). Mirrors get5's util.sp role.
 * =============================================================================
 */

// "CS:GO" in white (\x01), "Project" in blue (\x0C ~ #4E7CFF,
// closest chat palette match to #4E82FF).
#define CSGOP_CHAT_PREFIX  "\x01[CS:GO \x0CProject\x01]"
#define CSGOP_CHAT_PREFIX_PLAIN "[CS:GO Project]"

/**
 * Replaces {GREEN}/{NORMAL}/... style tokens with CS:GO chat color bytes
 * (same convention as get5's Colorize()).
 */
void Colorize(char[] message, int maxlen) {
  ReplaceString(message, maxlen, "{NORMAL}", "\x01");
  ReplaceString(message, maxlen, "{DARK_RED}", "\x02");
  ReplaceString(message, maxlen, "{PURPLE}", "\x03");
  ReplaceString(message, maxlen, "{GREEN}", "\x04");
  ReplaceString(message, maxlen, "{MOSS_GREEN}", "\x05");
  ReplaceString(message, maxlen, "{LIGHT_GREEN}", "\x06");
  ReplaceString(message, maxlen, "{LIGHT_RED}", "\x07");
  ReplaceString(message, maxlen, "{GRAY}", "\x08");
  ReplaceString(message, maxlen, "{YELLOW}", "\x09");
  ReplaceString(message, maxlen, "{ORANGE}", "\x10");
}

/**
 * Prints a chat message to one client with the CS:GO Project prefix.
 */
void Csgop_Message(int client, const char[] format, any...) {
  char buffer[512];
  VFormat(buffer, sizeof(buffer), format, 3);
  Colorize(buffer, sizeof(buffer));
  if (client == 0) {
    // Strip color bytes for the server console.
    char plain[512];
    StripColorBytes(buffer, plain, sizeof(plain));
    PrintToServer("%s %s", CSGOP_CHAT_PREFIX_PLAIN, plain);
  } else if (IsValidClient(client)) {
    PrintToChat(client, "%s %s", CSGOP_CHAT_PREFIX, buffer);
  }
}

/**
 * Prints a chat message to all clients with the CS:GO Project prefix.
 */
void Csgop_MessageToAll(const char[] format, any...) {
  char buffer[512];
  VFormat(buffer, sizeof(buffer), format, 2);
  Colorize(buffer, sizeof(buffer));
  for (int i = 1; i <= MaxClients; i++) {
    if (IsValidClient(i) && !IsFakeClient(i)) {
      PrintToChat(i, "%s %s", CSGOP_CHAT_PREFIX, buffer);
    }
  }
  char plain[512];
  StripColorBytes(buffer, plain, sizeof(plain));
  PrintToServer("%s %s", CSGOP_CHAT_PREFIX_PLAIN, plain);
}

/**
 * Prints a chat message to every member of a match team.
 */
void Csgop_MessageToTeam(ContTeam team, const char[] format, any...) {
  char buffer[512];
  VFormat(buffer, sizeof(buffer), format, 3);
  Colorize(buffer, sizeof(buffer));
  for (int i = 1; i <= MaxClients; i++) {
    if (IsValidClient(i) && !IsFakeClient(i) && GetClientMatchTeam(i) == team) {
      PrintToChat(i, "%s %s", CSGOP_CHAT_PREFIX, buffer);
    }
  }
}

/**
 * Prints a chat message to moderators only (28 Sep 2026). Moderators are
 * whoever IsPlayerModerator() says: SourceMod admins with map-change rights
 * and the SteamIDs in configs/csgo_project/moderators.cfg. The server log
 * always gets the line too, so nothing is lost when no moderator is on.
 */
void Csgop_MessageToModerators(const char[] format, any...) {
  char buffer[512];
  VFormat(buffer, sizeof(buffer), format, 2);
  Colorize(buffer, sizeof(buffer));
  for (int i = 1; i <= MaxClients; i++) {
    if (IsValidClient(i) && !IsFakeClient(i) && IsPlayerModerator(i)) {
      PrintToChat(i, "%s %s", CSGOP_CHAT_PREFIX, buffer);
    }
  }
  char plain[512];
  StripColorBytes(buffer, plain, sizeof(plain));
  PrintToServer("%s %s", CSGOP_CHAT_PREFIX_PLAIN, plain);
}

/**
 * Removes SourceMod chat color control bytes from a string.
 */
void StripColorBytes(const char[] input, char[] output, int maxlen) {
  int o = 0;
  for (int i = 0; input[i] != '\0' && o < maxlen - 1; i++) {
    if (input[i] >= '\x01' && input[i] <= '\x10') {
      continue;
    }
    output[o++] = input[i];
  }
  output[o] = '\0';
}

bool IsValidClient(int client) {
  return client > 0 && client <= MaxClients && IsClientConnected(client) && IsClientInGame(client);
}

bool IsAuthedPlayer(int client) {
  return IsValidClient(client) && !IsFakeClient(client) && IsClientAuthorized(client);
}

/**
 * Returns the client index currently connected with the given SteamID64,
 * or -1 if that player is not on the server.
 */
int FindClientByAuth(const char[] steam64) {
  char clientAuth[AUTH_LENGTH];
  for (int i = 1; i <= MaxClients; i++) {
    if (IsAuthedPlayer(i) && GetAuth(i, clientAuth, sizeof(clientAuth)) &&
        StrEqual(clientAuth, steam64)) {
      return i;
    }
  }
  return -1;
}

/**
 * Returns the number of human players currently on the server.
 */
int GetRealClientCount() {
  int count = 0;
  for (int i = 1; i <= MaxClients; i++) {
    if (IsAuthedPlayer(i)) {
      count++;
    }
  }
  return count;
}

/**
 * Kicks every human client from the server (moderators included). Used by the
 * post-match and failed-start force-disconnects.
 */
void KickAllPlayers(const char[] reason) {
  for (int i = 1; i <= MaxClients; i++) {
    if (IsValidClient(i) && !IsFakeClient(i)) {
      KickClient(i, "[CS:GO Project] %s", reason);
    }
  }
}

/**
 * Converts a CS side (CS_TEAM_CT / CS_TEAM_T) to a printable string.
 */
void CSTeamString(int csTeam, char[] buffer, int maxlen) {
  if (csTeam == CS_TEAM_CT) {
    strcopy(buffer, maxlen, "CT");
  } else if (csTeam == CS_TEAM_T) {
    strcopy(buffer, maxlen, "T");
  } else if (csTeam == CS_TEAM_SPECTATOR) {
    strcopy(buffer, maxlen, "spectator");
  } else {
    strcopy(buffer, maxlen, "none");
  }
}

/**
 * Formats seconds as M:SS for the connect countdown display.
 */
void FormatTimeString(int totalSeconds, char[] buffer, int maxlen) {
  if (totalSeconds < 0) {
    totalSeconds = 0;
  }
  Format(buffer, maxlen, "%d:%02d", totalSeconds / 60, totalSeconds % 60);
}

/**
 * Normalizes any SteamID input (STEAM_X:Y:Z, [U:1:Z], 64-bit) to SteamID64,
 * so whitelist entries from the matchmaking database always compare equal.
 * Returns false if the client/steamid could not be resolved.
 *
 * 10 Nov 2026: players were put on the wrong team and given somebody else's
 * name after leaving and joining again ("it put my name (1)koletis", then
 * "now my name is MUKI" and on the enemy side). The cache below is per slot
 * and was emptied in OnClientDisconnect, but code that runs while the game
 * is still finishing off the leaver (the player_disconnect event in
 * leaves.sp, and anything else that fires during the disconnect) asked for
 * the leaver's id again and filled the cache back up after it had been
 * emptied. The next person to join into that slot was then taken for the
 * player who left it: forced to their name, put on their team, and the host
 * was told the leaver was back while the real player's abandon clock kept
 * running.
 *
 * Now the cache remembers which connection (userid) it belongs to and is
 * only used for that same connection. A new player in the slot always has a
 * new userid, so they always get their own id looked up.
 */
bool GetAuth(int client, char[] auth, int maxlen) {
  if (!IsAuthedPlayer(client)) {
    return false;
  }
  int userid = GetClientUserId(client);
  // Serve from the per-client cache; GetClientAuthId hits the engine and
  // formats the 64-bit ID every call, which is too slow for hot paths.
  if (g_ClientAuthCache[client][0] != '\0' && g_ClientAuthCacheUserId[client] == userid) {
    strcopy(auth, maxlen, g_ClientAuthCache[client]);
    return true;
  }
  if (!GetClientAuthId(client, AuthId_SteamID64, auth, maxlen)) {
    return false;
  }
  strcopy(g_ClientAuthCache[client], AUTH_LENGTH, auth);
  g_ClientAuthCacheUserId[client] = userid;
  return true;
}

/**
 * Converts a config-provided Steam ID in any common format to SteamID64.
 * Accepts: 7656119... (steam64), STEAM_X:Y:Z, [U:1:Z] or U:1:Z.
 */
bool ConvertAuthToSteam64(const char[] input, char[] output, int maxlen) {
  if (strlen(input) >= 15 && strncmp(input, "7656", 4) == 0) {
    strcopy(output, maxlen, input);
    return true;
  }

  int accountId = -1;
  if (strncmp(input, "STEAM_", 6) == 0) {
    // STEAM_X:Y:Z -> accountid = Z*2 + Y
    char pieces[3][16];
    if (ExplodeString(input[6], ":", pieces, 3, 16) == 3) {
      accountId = StringToInt(pieces[2]) * 2 + StringToInt(pieces[1]);
    }
  } else {
    // [U:1:Z] or U:1:Z
    char temp[64];
    strcopy(temp, sizeof(temp), input);
    ReplaceString(temp, sizeof(temp), "[", "");
    ReplaceString(temp, sizeof(temp), "]", "");
    char pieces[3][16];
    if (ExplodeString(temp, ":", pieces, 3, 16) == 3) {
      accountId = StringToInt(pieces[2]);
    }
  }

  if (accountId < 0) {
    return false;
  }

  // steam64 = accountId + 76561197960265728. Done as string math to avoid
  // 32-bit integer overflow inside SourcePawn cells.
  int low = 960265728 + accountId;
  int high = 76561197;
  if (low >= 1000000000) {
    low -= 1000000000;
    high += 1;
  }
  Format(output, maxlen, "%d%09d", high, low);
  return true;
}

/**
 * Executes a CS:GO Project stage cfg from cfg/csgo_project/.
 */
void ExecuteMatchConfigCfg(const char[] cfgName) {
  if (strlen(cfgName) == 0) {
    return;
  }
  ServerCommand("exec \"%s\"", cfgName);
}

/**
 * Deletes a timer handle if set. (Same convention as get5's util.)
 */
void DeleteTimerSafe(Handle &timer) {
  if (timer != null) {
    delete timer;  // KillTimer + null
    timer = null;
  }
}

/**
 * Escapes a string for embedding into a JSON payload.
 *
 */
void JsonEscape(const char[] input, char[] output, int maxlen) {
  Http_JsonEscape(input, output, maxlen);
}

/**
 * Loads a one-SteamID-per-line file (any SteamID format; blank lines and
 * lines starting with / or # are skipped) from under addons/sourcemod into
 * `list` as SteamID64s. Shared by moderators.cfg, donators.cfg and
 * supporters.cfg.
 */
void LoadSteamIdListFile(const char[] relPath, ArrayList list, const char[] label) {
  list.Clear();
  char path[PLATFORM_MAX_PATH];
  BuildPath(Path_SM, path, sizeof(path), relPath);
  if (!FileExists(path)) {
    return;
  }
  File file = OpenFile(path, "r");
  if (file == null) {
    return;
  }
  char line[128], steam64[AUTH_LENGTH];
  while (file.ReadLine(line, sizeof(line))) {
    TrimString(line);
    if (strlen(line) == 0 || line[0] == '/' || line[0] == '#') {
      continue;
    }
    if (ConvertAuthToSteam64(line, steam64, sizeof(steam64))) {
      list.PushString(steam64);
    }
  }
  delete file;
  LogMessage("[CS:GO Project] Loaded %d %s(s) from %s", list.Length, label, path);
}

#if defined _SteamWorks_Included
/**
 * Creates a SteamWorks HTTP request, or returns null when the extension is
 * not loaded. Every caller already treats null as "could not send"; without
 * this check a server missing SteamWorks threw a native error from inside
 * the match flow (every state change posts an event) instead of logging
 * locally as intended.
 */
Handle Csgop_NewHttpRequest(EHTTPMethod method, const char[] url) {
  if (!Http_Available()) {
    static bool warned = false;
    if (!warned) {
      warned = true;
      LogError("[CS:GO Project] The SteamWorks extension is not loaded, so nothing can be sent over HTTP "
               ... "(events, Elo results, drops). Install SteamWorks and restart the server.");
    }
    return null;
  }
  return SteamWorks_CreateHTTPRequest(method, url);
}
#endif
