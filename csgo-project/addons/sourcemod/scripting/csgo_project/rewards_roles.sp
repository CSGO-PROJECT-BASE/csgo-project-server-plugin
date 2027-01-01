/**
 * =============================================================================
 * CS:GO Project — rewards_roles.sp
 *
 * Supporter roles and the daily drop limit: the look-up on the website when a
 * player joins, the hand-made lists, and !drops. The host counts the limit.
 * "donator" in the code means Supporter and "supporter" means Supporter+, see
 * rewards.sp.
 * =============================================================================
 */

// ---------------------------------------------------------------------------
// Supporter roles and the daily drop limit
// ---------------------------------------------------------------------------
/**
 * Hand-made role grants: configs/csgo_project/donators.cfg and
 * supporters.cfg. These add to what the website says - a player gets the
 * higher of the two.
 */
void LoadDonatorsFile() {
  LoadSteamIdListFile(DONATORS_FILE, s_DonatorAuths, "hand-listed Supporter");
  LoadSteamIdListFile(SUPPORTERS_FILE, s_SupporterAuths, "hand-listed Supporter+");
}

static int RoleFromName(const char[] name) {
  if (StrEqual(name, "supporter", false)) {
    return ROLE_SUPPORTER;
  }
  if (StrEqual(name, "donator", false)) {
    return ROLE_DONATOR;
  }
  return ROLE_PLAYER;
}

void RoleDisplayName(int role, char[] buffer, int maxlen) {
  if (role == ROLE_SUPPORTER) {
    strcopy(buffer, maxlen, "Supporter+");
  } else if (role == ROLE_DONATOR) {
    strcopy(buffer, maxlen, "Supporter");
  } else {
    strcopy(buffer, maxlen, "Player");
  }
}

/**
 * The role drops are rolled for: the higher of what the website last said
 * and the hand-made lists.
 */
int RoleForAuth(const char[] steam64) {
  int role = ROLE_PLAYER;
  int apiRole;
  if (s_ApiRole != null && s_ApiRole.GetValue(steam64, apiRole) && apiRole > role) {
    role = apiRole;
  }
  if (s_SupporterAuths != null && s_SupporterAuths.FindString(steam64) != -1) {
    role = ROLE_SUPPORTER;
  } else if (role < ROLE_DONATOR && s_DonatorAuths != null && s_DonatorAuths.FindString(steam64) != -1) {
    role = ROLE_DONATOR;
  }
  return role;
}

bool DropsApiConfigured() {
  char url[8], token[8];
  g_DropsApiUrlCvar.GetString(url, sizeof(url));
  g_DropsApiTokenCvar.GetString(token, sizeof(token));
  return strlen(url) > 0 && strlen(token) > 0;
}

static int DailyLimit() {
  return s_ApiLimit >= 0 ? s_ApiLimit : g_DropsDailyLimitCvar.IntValue;
}

/**
 * The value of "key=..." in a key=value-per-line response. False if absent.
 */
bool GetResponseField(const char[] body, const char[] key, char[] value, int maxlen) {
  char needle[40];
  Format(needle, sizeof(needle), "%s=", key);
  int pos = 0;
  int len = strlen(body);
  int keyLen = strlen(needle);
  while (pos < len) {
    if (strncmp(body[pos], needle, keyLen) == 0) {
      int out = 0;
      int i = pos + keyLen;
      while (i < len && body[i] != '\n' && body[i] != '\r' && out < maxlen - 1) {
        value[out++] = body[i++];
      }
      value[out] = '\0';
      return true;
    }
    // Next line.
    while (pos < len && body[pos] != '\n') {
      pos++;
    }
    pos++;
  }
  value[0] = '\0';
  return false;
}

static void ApiBaseUrl(char[] url, int maxlen) {
  g_DropsApiUrlCvar.GetString(url, maxlen);
  int len = strlen(url);
  while (len > 0 && url[len - 1] == '/') {
    url[--len] = '\0';
  }
}

#if defined _SteamWorks_Included
Handle NewApiRequest(EHTTPMethod method, const char[] path) {
  char base[256], url[384], token[160], header[180];
  ApiBaseUrl(base, sizeof(base));
  Format(url, sizeof(url), "%s%s", base, path);
  Handle request = Csgop_NewHttpRequest(method, url);
  if (request == null) {
    return null;
  }
  g_DropsApiTokenCvar.GetString(token, sizeof(token));
  Format(header, sizeof(header), "Bearer %s", token);
  SteamWorks_SetHTTPRequestHeaderValue(request, "Authorization", header);
  SteamWorks_SetHTTPRequestNetworkActivityTimeout(request, 8);
  return request;
}

/** Returns the answer's length. When that is maxlen or more it did not fit, and body is empty. */
int ReadResponseBody(Handle request, char[] body, int maxlen) {
  int size = 0;
  body[0] = '\0';
  if (SteamWorks_GetHTTPResponseBodySize(request, size) && size > 0) {
    // Steam gives nothing at all for a buffer that is too small, not a part.
    if (size >= maxlen || !SteamWorks_GetHTTPResponseBodyData(request, body, size)) {
      body[0] = '\0';
      return size;
    }
    body[size] = '\0';
  }
  return size;
}
#endif

/**
 * Asks the website for a player's role and today's drop count. Called when
 * a player connects (OnClientPostAdminCheck) and by !drops. `replyUserId` is
 * the userid to answer in chat afterwards, or 0 to stay quiet.
 */
void Rewards_LookupPlayer(const char[] steam64, int replyUserId) {
#if defined _SteamWorks_Included
  if (!DropsApiConfigured()) {
    if (replyUserId != 0) {
      ReplyDropsStatus(GetClientOfUserId(replyUserId), steam64);
    }
    return;
  }
  char path[64];
  Format(path, sizeof(path), "/game/player?steam=%s", steam64);
  Handle request = NewApiRequest(k_EHTTPMethodGET, path);
  if (request == null) {
    return;
  }
  DataPack pack = new DataPack();
  pack.WriteString(steam64);
  pack.WriteCell(replyUserId);
  SteamWorks_SetHTTPRequestContextValue(request, pack);
  SteamWorks_SetHTTPCallbacks(request, PlayerLookupCallback);
  if (!Http_Send(request, "drops role lookup", pack) && replyUserId != 0) {
    ReplyDropsStatus(GetClientOfUserId(replyUserId), steam64);
  }
#else
  if (replyUserId != 0) {
    ReplyDropsStatus(GetClientOfUserId(replyUserId), steam64);
  }
#endif
}

#if defined _SteamWorks_Included
// The website's answer about a player's membership.
public void PlayerLookupCallback(Handle request, bool failure, bool requestSuccessful,
                                 EHTTPStatusCode statusCode, DataPack pack) {
  char steam64[AUTH_LENGTH];
  pack.Reset();
  pack.ReadString(steam64, sizeof(steam64));
  int replyUserId = pack.ReadCell();
  delete pack;

  char body[512], value[32];
  bool ok = !failure && requestSuccessful && statusCode == k_EHTTPStatusCode200OK;
  if (ok) {
    ReadResponseBody(request, body, sizeof(body));
    ok = GetResponseField(body, "ok", value, sizeof(value)) && StrEqual(value, "1");
  }
  delete request;

  if (!ok) {
    // Keep whatever was cached; a player with nothing cached is rolled as a
    // normal player, and the log says so for a top-up later if needed.
    LogError("[CS:GO Project] Drops: could not look up %s's role (HTTP %d) - using the last known role.",
             steam64, statusCode);
  } else {
    if (GetResponseField(body, "role", value, sizeof(value))) {
      s_ApiRole.SetValue(steam64, RoleFromName(value));
    }
    if (GetResponseField(body, "used", value, sizeof(value))) {
      s_ApiUsed.SetValue(steam64, StringToInt(value));
    }
    if (GetResponseField(body, "limit", value, sizeof(value))) {
      s_ApiLimit = StringToInt(value);
    }
  }

  if (replyUserId != 0) {
    ReplyDropsStatus(GetClientOfUserId(replyUserId), steam64);
  }
}
#endif

/**
 * The !drops chat answer: role, drops had today, the limit.
 */
static void ReplyDropsStatus(int client, const char[] steam64) {
  if (client <= 0 || !IsClientInGame(client)) {
    return;
  }
  char roleName[16];
  RoleDisplayName(RoleForAuth(steam64), roleName, sizeof(roleName));
  int used = 0;
  s_ApiUsed.GetValue(steam64, used);
  int limit = DailyLimit();
  PrintToChat(client, " \x01[\x04Drops\x01] Role: \x09%s\x01. Drops today: \x04%d\x01 of \x04%d\x01 "
              ... "(cases, souvenirs and capsules - skins don't count). Resets at midnight UK time.",
              roleName, used > limit ? limit : used, limit);
}

// Command !drops: your membership and how many drops you had today.
public Action Command_Drops(int client, int args) {
  if (client <= 0) {
    ReplyToCommand(client, "[CS:GO Project] !drops is for players in game.");
    return Plugin_Handled;
  }
  char steam64[AUTH_LENGTH];
  if (!GetAuth(client, steam64, sizeof(steam64))) {
    ReplyToCommand(client, "[CS:GO Project] Your Steam ID isn't ready yet - try again in a moment.");
    return Plugin_Handled;
  }
  // 7 Oct 2026: every !drops asks the website, and there was no limit on how
  // often, so one player could flood it from the game server. One look-up
  // per player every 20 seconds.
  int userId = GetClientUserId(client);
  float nowTime = GetEngineTime();
  if (s_DropsCmdUser[client] == userId && nowTime - s_DropsCmdAt[client] < DROPS_COMMAND_WAIT) {
    ReplyToCommand(client, "[CS:GO Project] You have just asked. Try !drops again in a few seconds.");
    return Plugin_Handled;
  }
  s_DropsCmdUser[client] = userId;
  s_DropsCmdAt[client] = nowTime;
  Rewards_LookupPlayer(steam64, userId);
  return Plugin_Handled;
}

/**
 * Hook from OnClientPostAdminCheck: fetch the player's role while they are
 * in warmup, so it is known by the time the match ends.
 */
void Rewards_OnPlayerAuthed(const char[] steam64) {
  Rewards_LookupPlayer(steam64, 0);
}

/**
 * One chat line when the daily limit cut a player's drops.
 */
void TellLimit(const char[] steam64, int allowed, int requested, int usedAfter) {
  int client = FindClientByAuth(steam64);
  if (client == -1 || allowed >= requested) {
    return;
  }
  if (allowed == 0) {
    PrintToChat(client, " \x01[\x04Drops\x01] Daily drop limit reached (%d of %d) - no cases this match, "
                ... "skins still drop. Back at midnight UK time.", usedAfter, DailyLimit());
  } else {
    PrintToChat(client, " \x01[\x04Drops\x01] Daily drop limit reached: you got %d of this match's %d drops "
                ... "(%d of %d today). Back at midnight UK time.", allowed, requested, usedAfter, DailyLimit());
  }
}
