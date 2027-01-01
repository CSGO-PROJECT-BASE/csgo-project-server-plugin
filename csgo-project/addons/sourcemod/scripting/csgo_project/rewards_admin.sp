/**
 * =============================================================================
 * CS:GO Project — rewards_admin.sp
 *
 * Admin commands for drops: csgop_givedrops, csgop_reload_rewards, csgop_colortest
 * and csgop_rewards_test.
 * =============================================================================
 */

// ---------------------------------------------------------------------------
// Admin commands
// ---------------------------------------------------------------------------
public Action Command_GiveDrops(int client, int args) {
  if (args < 2) {
    ReplyToCommand(client, "[CS:GO Project] Usage: csgop_givedrops <steamid|name|@all> <win|loss>");
    return Plugin_Handled;
  }
  char targetArg[64], modeArg[16];
  GetCmdArg(1, targetArg, sizeof(targetArg));
  GetCmdArg(2, modeArg, sizeof(modeArg));

  bool winner;
  if (StrEqual(modeArg, "win", false)) {
    winner = true;
  } else if (StrEqual(modeArg, "loss", false) || StrEqual(modeArg, "lose", false)) {
    winner = false;
  } else {
    ReplyToCommand(client, "[CS:GO Project] Second argument must be win or loss.");
    return Plugin_Handled;
  }

  // 23 Dec 2026: the host checks the right to give items of whoever typed the
  // command, so it has to be a player on the server.
  char staffAuth[AUTH_LENGTH];
  if (client <= 0 || !GetAuth(client, staffAuth, sizeof(staffAuth))) {
    ReplyToCommand(client, "[CS:GO Project] Type csgop_givedrops in the game, not in the server console: the host checks your own right to give items.");
    return Plugin_Handled;
  }
  char claimKey[DROPS_CLAIM_KEY_LENGTH];
  ConVar hostport = FindConVar("hostport");
  Format(claimKey, sizeof(claimKey), "staff:%d:%d:%d", hostport != null ? hostport.IntValue : 0, GetTime(),
         GetURandomInt() % 1000000);
  char body[DROPS_REPORT_LENGTH];
  Rewards_StartReport(body, sizeof(body), claimKey, staffAuth);

  // @all: drops for every connected human player, each rolled independently.
  int players = 0;
  char auth[AUTH_LENGTH];
  if (StrEqual(targetArg, "@all", false) || StrEqual(targetArg, "all", false)) {
    for (int i = 1; i <= MaxClients && players < DROPS_REPORT_PLAYERS; i++) {
      if (IsAuthedPlayer(i) && GetAuth(i, auth, sizeof(auth))) {
        Rewards_AddPlayer(body, sizeof(body), auth, winner);
        players++;
      }
    }
  } else {
    if (!ConvertAuthToSteam64(targetArg, auth, sizeof(auth))) {
      int target = FindConnectedPlayerByName(targetArg, 0);
      if (target <= 0 || !GetAuth(target, auth, sizeof(auth))) {
        ReplyToCommand(client, "[CS:GO Project] No unique connected player or valid SteamID matched '%s'.", targetArg);
        return Plugin_Handled;
      }
    }
    Rewards_AddPlayer(body, sizeof(body), auth, winner);
    players = 1;
  }
  if (players == 0) {
    ReplyToCommand(client, "[CS:GO Project] There is nobody to give drops to.");
    return Plugin_Handled;
  }
  Rewards_SendReport("staff", body);
  ReplyToCommand(client, "[CS:GO Project] Asked the host to give %s drops to %d player(s). Its answer comes in chat.",
                 winner ? "win" : "loss", players);
  return Plugin_Handled;
}

public Action Command_ReloadRewards(int client, int args) {
  LoadDonatorsFile();
  ReplyToCommand(client, "[CS:GO Project] Reloaded %d hand-listed Supporter(s) and %d Supporter+. What can drop is decided by the host now.",
                 s_DonatorAuths.Length, s_SupporterAuths.Length);
  return Plugin_Handled;
}

/**
 * csgop_colortest — prints every single-byte chat colour so the real palette
 * can be read off in-game, then the current csgop_rewards_rarity_colors
 * mapping rendered with the tier names. 0x0A and 0x0D are skipped: they are
 * newline and carriage return, and would split the chat line.
 *
 * This exists because the palette varies between builds and \x07RRGGBB true
 * colour is not rendered here — guessing the mapping costs a recompile,
 * reading it off a screenshot costs nothing.
 */
public Action Command_ColorTest(int client, int args) {
  if (client == 0) {
    ReplyToCommand(client, "[CS:GO Project] csgop_colortest must be run in-game (chat colours "
                   ... "do not exist in the server console).");
    return Plugin_Handled;
  }
  PrintToChat(client, " \x01[\x04Colour test\x01] single-byte palette:");
  char swatch[2];
  swatch[1] = '\0';
  for (int byte = 0x01; byte <= 0x10; byte++) {
    if (byte == 0x0A || byte == 0x0D) {
      continue;  // newline / carriage return, not colours.
    }
    swatch[0] = byte;
    PrintToChat(client, " \x01%02X  %sAK-47 | Redline (Field-Tested)", byte, swatch);
  }

  PrintToChat(client, " \x01[\x04Colour test\x01] current rarity mapping:");
  char rarityName[24];
  char color[16];
  for (int tier = 0; tier < SKIN_RARITY_COUNT; tier++) {
    RarityNameFromTier(tier, rarityName, sizeof(rarityName));
    RarityColorCode(tier, color, sizeof(color));
    PrintToChat(client, " \x01%d = %02X  %s%s", tier, RarityColorByte(tier), color, rarityName);
  }
  PrintToChat(client, " \x01Retune with \x09cont_rewards_rarity_colors \"<6 hex bytes>\"\x01.");
  return Plugin_Handled;
}

/**
 * csgop_rewards_test — asks the host whether it can give drops, without giving
 * anything: what can drop, and how many drops are waiting to be given.
 */
public Action Command_RewardsTest(int client, int args) {
#if defined _SteamWorks_Included
  char url[320];
  Rewards_ReportUrl("check", url, sizeof(url));
  if (url[0] == '\0') {
    ReplyToCommand(client, "[CS:GO Project] csgop_rewards_url is empty or does not start with http:// (e.g. http://127.0.0.1:3100).");
    return Plugin_Handled;
  }
  Handle request = Csgop_NewHttpRequest(k_EHTTPMethodPOST, url);
  if (request == null) {
    ReplyToCommand(client, "[CS:GO Project] Failed to create the HTTP request.");
    return Plugin_Handled;
  }
  char body[256];
  Rewards_StartReport(body, sizeof(body), "check");
  Rewards_AddPlayer(body, sizeof(body), "76561197960265729", true);
  SteamWorks_SetHTTPRequestRawPostBody(request, "text/plain", body, strlen(body));
  SteamWorks_SetHTTPRequestNetworkActivityTimeout(request, 10);
  SteamWorks_SetHTTPCallbacks(request, RewardsTestCallback);
  if (!Http_Send(request, "rewards test")) {
    ReplyToCommand(client, "[CS:GO Project] SteamWorks refused to send the HTTP request.");
    return Plugin_Handled;
  }
  ReplyToCommand(client, "[CS:GO Project] Asking %s ... the answer is in the server console/log.", url);
#else
  ReplyToCommand(client, "[CS:GO Project] SteamWorks extension not loaded — HTTP is unavailable, rewards cannot work.");
#endif
  return Plugin_Handled;
}

#if defined _SteamWorks_Included
// The host's answer to the test command for drops.
public void RewardsTestCallback(Handle request, bool failure, bool requestSuccessful,
                                EHTTPStatusCode statusCode) {
  static char answer[4096];
  answer[0] = '\0';
  char pools[160], waiting[16], lists[256];
  int code = view_as<int>(statusCode);
  int size = 0;
  if (!failure && requestSuccessful) {
    size = ReadResponseBody(request, answer, sizeof(answer));
  }
  delete request;
  if (size >= sizeof(answer)) {
    LogError("[CS:GO Project] Rewards test: the host answered, but its answer is too long to read here (%d characters). This does not mean that drops are off.", size);
  } else if (GetResponseField(answer, "pools", pools, sizeof(pools)) && GetResponseField(answer, "waiting", waiting, sizeof(waiting))) {
    LogMessage("[CS:GO Project] Rewards test: the host can give drops (%s). Drops waiting to be given: %s.", pools, waiting);
    if (GetResponseField(answer, "lists", lists, sizeof(lists))) {
      LogMessage("[CS:GO Project] Rewards test: %s", lists);
    }
  } else if (code == 404) {
    LogError("[CS:GO Project] Rewards test: the host answered, but it is an older one that does not give drops (HTTP status 404).");
  } else if (code == 403) {
    LogError("[CS:GO Project] Rewards test: the host does not know this server as one of ours (HTTP status 403). Its address belongs in the host's matchmaking settings.");
  } else {
    ReplaceString(answer, sizeof(answer), "\n", " ");
    LogError("[CS:GO Project] Rewards test: no drops right now (HTTP status %d). %s", code, answer);
  }
}
#endif
