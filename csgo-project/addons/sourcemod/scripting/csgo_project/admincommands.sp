/**
 * =============================================================================
 * CS:GO Project — admincommands.sp
 *
 * Moderator console commands (the get5_* command set, renamed to cont_*),
 * the csgop_status JSON status output, stats/debug dumps, and the player-
 * facing !csgoproject help menu.
 * =============================================================================
 */

public Action Command_LoadMatch(int client, int args) {
  if (args < 1) {
    ReplyToCommand(client, "[CS:GO Project] Usage: csgop_loadmatch <filename>");
    return Plugin_Handled;
  }
  char arg[PLATFORM_MAX_PATH];
  GetCmdArg(1, arg, sizeof(arg));
  char error[256];
  if (!LoadMatchConfig(arg, error, sizeof(error))) {
    ReplyToCommand(client, "[CS:GO Project] Failed to load match config: %s", error);
  }
  return Plugin_Handled;
}

// UNFINISHED: a command to fetch a match from your own matchmaking. The part
// that does the work is not written yet, see LoadMatchFromExternalSource in
// matchconfig.sp. Take the comment marks off here, there, and at
// RegAdminCmd("csgop_loadmatch_external") in csgo_project.sp once it is.
// public Action Command_LoadMatchExternal(int client, int args) {
//   LoadMatchFromExternalSource();
//   ReplyToCommand(client, "[CS:GO Project] Requested a match from the matchmaking backend (see server log).");
//   return Plugin_Handled;
// }

public Action Command_LoadMatchUrl(int client, int args) {
  if (args < 1) {
    ReplyToCommand(client, "[CS:GO Project] Usage: csgop_loadmatch_url <url>");
    return Plugin_Handled;
  }
  if (g_GameState != ContState_None) {
    ReplyToCommand(client, "[CS:GO Project] A match is already loaded; use csgop_endmatch first.");
    return Plugin_Handled;
  }
  char url[512];
  GetCmdArg(1, url, sizeof(url));
  if (!LoadMatchFromUrl(url)) {
    ReplyToCommand(client, "[CS:GO Project] Failed to start match config download " ...
                           "(is the SteamWorks extension installed?).");
  }
  return Plugin_Handled;
}

/**
 * csgop_creatematch [mapname] [team1name] [team2name] [competitive|wingman]
 * Builds a match from the players currently on the server (their current CS
 * teams become team1=CT / team2=T), writes it to a config and loads it —
 * the rough equivalent of get5_creatematch / get5_scrim for manual use.
 * The mode defaults to competitive; pass "wingman" for a 2v2.
 */
public Action Command_CreateMatch(int client, int args) {
  if (g_GameState != ContState_None) {
    ReplyToCommand(client, "[CS:GO Project] A match is already loaded; use csgop_endmatch first.");
    return Plugin_Handled;
  }

  char mapName[PLATFORM_MAX_PATH];
  if (args >= 1) {
    GetCmdArg(1, mapName, sizeof(mapName));
  } else {
    GetCurrentMap(mapName, sizeof(mapName));
  }
  char team1Name[64] = "Team 1";
  char team2Name[64] = "Team 2";
  if (args >= 2) {
    GetCmdArg(2, team1Name, sizeof(team1Name));
  }
  if (args >= 3) {
    GetCmdArg(3, team2Name, sizeof(team2Name));
  }
  char modeName[32] = "competitive";
  if (args >= 4) {
    ContMode parsedMode;
    GetCmdArg(4, modeName, sizeof(modeName));
    if (!ParseGameMode(modeName, parsedMode)) {
      ReplyToCommand(client, "[CS:GO Project] Unknown mode: %s (use competitive or wingman)",
                     modeName);
      return Plugin_Handled;
    }
    // Write the canonical spelling into the config, so "2v2" lands as
    // "wingman".
    GetGameModeName(parsedMode, modeName, sizeof(modeName));
  }

  KeyValues kv = new KeyValues("Match");
  char matchId[CSGOP_MATCH_ID_LENGTH];
  Format(matchId, sizeof(matchId), "manual_%d", GetTime());
  kv.SetString("matchid", matchId);
  kv.SetString("mode", modeName);
  kv.SetNum("num_maps", 1);
  kv.SetNum("skip_veto", 1);
  kv.SetNum("skip_knife", 0);

  int countCT = 0, countT = 0;
  char auth[AUTH_LENGTH], playerName[MAX_NAME_LENGTH];
  kv.JumpToKey("maplist", true);
  kv.SetString(mapName, "");
  kv.GoBack();

  kv.JumpToKey("team1", true);
  kv.SetString("name", team1Name);
  kv.JumpToKey("players", true);
  for (int i = 1; i <= MaxClients; i++) {
    if (IsAuthedPlayer(i) && GetClientTeam(i) == CS_TEAM_CT && GetAuth(i, auth, sizeof(auth))) {
      GetClientName(i, playerName, sizeof(playerName));
      kv.SetString(auth, playerName);
      countCT++;
    }
  }
  kv.GoBack();
  kv.GoBack();

  kv.JumpToKey("team2", true);
  kv.SetString("name", team2Name);
  kv.JumpToKey("players", true);
  for (int i = 1; i <= MaxClients; i++) {
    if (IsAuthedPlayer(i) && GetClientTeam(i) == CS_TEAM_T && GetAuth(i, auth, sizeof(auth))) {
      GetClientName(i, playerName, sizeof(playerName));
      kv.SetString(auth, playerName);
      countT++;
    }
  }
  kv.GoBack();
  kv.GoBack();

  // A match needs at least one human, Steam-authorized player on each side;
  // fail early with a clear message instead of the generic config error.
  if (countCT < 1 || countT < 1) {
    delete kv;
    ReplyToCommand(client, "[CS:GO Project] Cannot create match: need at least one human player "
                           ... "on each side, found %d on CT and %d on T (bots and spectators do not count).",
                   countCT, countT);
    return Plugin_Handled;
  }

  // players_per_team reflects the smaller side so ready-up can complete.
  int perTeam = (countCT < countT) ? countCT : countT;
  if (perTeam < 1) {
    perTeam = 1;
  }
  kv.SetNum("players_per_team", perTeam);

  char path[PLATFORM_MAX_PATH];
  BuildPath(Path_SM, path, sizeof(path), "configs/csgo_project/manual_match.cfg");
  kv.Rewind();
  kv.ExportToFile(path);
  delete kv;

  char error[256];
  if (!LoadMatchConfig(path, error, sizeof(error))) {
    ReplyToCommand(client, "[CS:GO Project] Failed to create match: %s", error);
  } else {
    ReplyToCommand(client, "[CS:GO Project] Created %s match %s on %s (%d v %d).",
                   modeName, matchId, mapName, countCT, countT);
  }
  return Plugin_Handled;
}

// Command: ends the match.
public Action Command_EndMatch(int client, int args) {
  if (g_GameState == ContState_None) {
    ReplyToCommand(client, "[CS:GO Project] No match is loaded.");
    return Plugin_Handled;
  }
  // 26 Oct 2026: not in the short gap after a map or the match has ended.
  // The result and the drops have already been sent then, and ending it
  // again sent them a second time (with the next map's number, so the host
  // could count it twice). Results must never be counted twice.
  if (g_GameState == ContState_PostGame) {
    ReplyToCommand(client, "[CS:GO Project] The map has just ended and its result has been sent. "
                           ... "Wait for the next map to load (or the server to empty) before using csgop_endmatch.");
    return Plugin_Handled;
  }

  ContTeam winner = ContTeam_None;
  if (args >= 1) {
    char arg[16];
    GetCmdArg(1, arg, sizeof(arg));
    if (StrEqual(arg, "team1", false)) {
      winner = ContTeam_1;
    } else if (StrEqual(arg, "team2", false)) {
      winner = ContTeam_2;
    }
  }

  Csgop_MessageToAll("An admin force-ended the match.");
  if (winner != ContTeam_None) {
    ForfeitMatch(winner);
  } else {
    StopDemoRecording();
    StopRoundBackups();
    SendRemoteEvent("series_cancelled", "");
    DeleteSeriesStateFile();
    g_PendingWhitelistClear = true;
    ChangeState(ContState_None);
    CreateTimer(1.0, Timer_CheckWhitelistTeardown);
    ServerCommand("mp_warmup_start");
  }
  return Plugin_Handled;
}

/**
 * csgop_status: JSON status output, get5_status equivalent.
 */
public Action Command_Status(int client, int args) {
  char mapName[PLATFORM_MAX_PATH];
  GetCurrentMap(mapName, sizeof(mapName));

  char modeName[32];
  GetGameModeName(g_MatchMode, modeName, sizeof(modeName));

  char buffer[1024];
  Format(buffer, sizeof(buffer), "{");
  Format(buffer, sizeof(buffer), "%s\"plugin_version\": \"%s\"", buffer, PLUGIN_VERSION);
  Format(buffer, sizeof(buffer), "%s, \"gamestate\": \"%s\"", buffer,
         g_StateNames[view_as<int>(g_GameState)]);
  Format(buffer, sizeof(buffer), "%s, \"mode\": \"%s\"", buffer, modeName);

  if (g_GameState != ContState_None) {
    char t1[128], t2[128], id[128];
    JsonEscape(g_TeamNames[TEAM1], t1, sizeof(t1));
    JsonEscape(g_TeamNames[TEAM2], t2, sizeof(t2));
    JsonEscape(g_MatchID, id, sizeof(id));
    char side1[16], side2[16];
    CSTeamString(g_TeamSide[TEAM1], side1, sizeof(side1));
    CSTeamString(g_TeamSide[TEAM2], side2, sizeof(side2));

    Format(buffer, sizeof(buffer), "%s, \"matchid\": \"%s\"", buffer, id);
    Format(buffer, sizeof(buffer), "%s, \"map\": \"%s\", \"map_number\": %d, \"num_maps\": %d",
           buffer, mapName, g_MapNumber, g_NumberOfMapsInSeries);
    Format(buffer, sizeof(buffer),
           "%s, \"players_per_team\": %d, \"rounds_to_win\": %d", buffer,
           g_PlayersPerTeam, GetRoundsToWinRegulation());
    Format(buffer, sizeof(buffer), "%s, \"paused\": %s", buffer, g_IsPaused ? "true" : "false");
    Format(buffer, sizeof(buffer),
           "%s, \"team1\": {\"name\": \"%s\", \"side\": \"%s\", \"series_score\": %d, \"current_map_score\": %d}",
           buffer, t1, side1, g_TeamSeriesScore[TEAM1],
           IsMatchLive() ? GetMapScore(TEAM1) : 0);
    Format(buffer, sizeof(buffer),
           "%s, \"team2\": {\"name\": \"%s\", \"side\": \"%s\", \"series_score\": %d, \"current_map_score\": %d}",
           buffer, t2, side2, g_TeamSeriesScore[TEAM2],
           IsMatchLive() ? GetMapScore(TEAM2) : 0);
  }
  Format(buffer, sizeof(buffer), "%s}", buffer);
  ReplyToCommand(client, "%s", buffer);
  return Plugin_Handled;
}

// ---------------------------------------------------------------------------
// Whitelist management (get5_addplayer / removeplayer / addkickedplayer)
// ---------------------------------------------------------------------------
public Action Command_AddPlayer(int client, int args) {
  if (g_GameState == ContState_None) {
    ReplyToCommand(client, "[CS:GO Project] No match is loaded.");
    return Plugin_Handled;
  }
  if (args < 2) {
    ReplyToCommand(client, "[CS:GO Project] Usage: csgop_addplayer <steamid> <team1|team2|spec> [name]");
    return Plugin_Handled;
  }
  char authArg[AUTH_LENGTH], teamArg[16];
  GetCmdArg(1, authArg, sizeof(authArg));
  GetCmdArg(2, teamArg, sizeof(teamArg));
  char playerName[MAX_NAME_LENGTH];
  playerName[0] = '\0';
  if (args >= 3) {
    GetCmdArg(3, playerName, sizeof(playerName));
  }
  AddPlayerToWhitelist(client, authArg, teamArg, playerName);
  return Plugin_Handled;
}

/**
 * What csgop_addplayer does, as a function (7 Oct 2026), so that
 * csgop_addkickedplayer can call it directly. It used to build a console
 * command with the last leaver's name inside quotes, and a name with a quote
 * and a semicolon in it would then have run whatever followed as a server
 * command. An empty name means "no name given".
 */
void AddPlayerToWhitelist(int client, const char[] authArg, const char[] teamArg, const char[] playerName) {
  if (g_GameState == ContState_None) {
    ReplyToCommand(client, "[CS:GO Project] No match is loaded.");
    return;
  }
  char steam64[AUTH_LENGTH];
  if (!ConvertAuthToSteam64(authArg, steam64, sizeof(steam64))) {
    ReplyToCommand(client, "[CS:GO Project] Could not parse SteamID: %s", authArg);
    return;
  }
  if (GetAuthMatchTeam(steam64) != ContTeam_None) {
    ReplyToCommand(client, "[CS:GO Project] That player is already whitelisted; remove them first.");
    return;
  }

  if (StrEqual(teamArg, "team1", false)) {
    g_TeamAuths[TEAM1].PushString(steam64);
  } else if (StrEqual(teamArg, "team2", false)) {
    g_TeamAuths[TEAM2].PushString(steam64);
  } else if (StrEqual(teamArg, "spec", false)) {
    g_SpectatorAuths.PushString(steam64);
  } else {
    ReplyToCommand(client, "[CS:GO Project] Unknown team: %s (use team1, team2 or spec)", teamArg);
    return;
  }

  if (playerName[0] != '\0') {
    g_PlayerNames.SetString(steam64, playerName);
  }
  ReplyToCommand(client, "[CS:GO Project] Added %s to %s.", steam64, teamArg);
}

// Command: takes a player out of the match.
public Action Command_RemovePlayer(int client, int args) {
  if (args < 1) {
    ReplyToCommand(client, "[CS:GO Project] Usage: csgop_removeplayer <steamid>");
    return Plugin_Handled;
  }
  char authArg[AUTH_LENGTH], steam64[AUTH_LENGTH];
  GetCmdArg(1, authArg, sizeof(authArg));
  if (!ConvertAuthToSteam64(authArg, steam64, sizeof(steam64))) {
    ReplyToCommand(client, "[CS:GO Project] Could not parse SteamID: %s", authArg);
    return Plugin_Handled;
  }
  bool removed = false;
  int index;
  if ((index = g_TeamAuths[TEAM1].FindString(steam64)) != -1) {
    g_TeamAuths[TEAM1].Erase(index);
    removed = true;
  }
  if ((index = g_TeamAuths[TEAM2].FindString(steam64)) != -1) {
    g_TeamAuths[TEAM2].Erase(index);
    removed = true;
  }
  if ((index = g_SpectatorAuths.FindString(steam64)) != -1) {
    g_SpectatorAuths.Erase(index);
    removed = true;
  }
  if (removed) {
    ReplyToCommand(client, "[CS:GO Project] Removed %s from the whitelist.", steam64);
    if (g_CheckAuthsCvar.BoolValue) {
      EnforceWhitelistOnConnectedPlayers();
    }
  } else {
    ReplyToCommand(client, "[CS:GO Project] %s was not on the whitelist.", steam64);
  }
  return Plugin_Handled;
}

public Action Command_AddKickedPlayer(int client, int args) {
  if (args < 1) {
    ReplyToCommand(client, "[CS:GO Project] Usage: csgop_addkickedplayer <team1|team2|spec>");
    return Plugin_Handled;
  }
  if (strlen(g_LastKickedAuth) == 0) {
    ReplyToCommand(client, "[CS:GO Project] No player has been kicked/disconnected yet.");
    return Plugin_Handled;
  }
  char teamArg[16];
  GetCmdArg(1, teamArg, sizeof(teamArg));
  // The same code csgop_addplayer runs, called directly (see AddPlayerToWhitelist).
  AddPlayerToWhitelist(client, g_LastKickedAuth, teamArg, g_LastKickedName);
  return Plugin_Handled;
}

// ---------------------------------------------------------------------------
// Stats / debug dumps (get5_dumpstats / get5_debuginfo)
// ---------------------------------------------------------------------------
public Action Command_DumpStats(int client, int args) {
  char path[PLATFORM_MAX_PATH];
  if (args >= 1) {
    GetCmdArg(1, path, sizeof(path));
  } else {
    BuildPath(Path_SM, path, sizeof(path), "data/csgo_project_stats_%s.json", g_MatchID);
  }

  char players[4096];
  BuildPlayerStatsJson(players, sizeof(players));

  File file = OpenFile(path, "w");
  if (file == null) {
    ReplyToCommand(client, "[CS:GO Project] Could not open %s for writing.", path);
    return Plugin_Handled;
  }
  char id[128];
  JsonEscape(g_MatchID, id, sizeof(id));
  file.WriteLine("{\"matchid\": \"%s\", \"team1_series_score\": %d, \"team2_series_score\": %d, \"players\": [%s]}",
                 id, g_TeamSeriesScore[TEAM1], g_TeamSeriesScore[TEAM2], players);
  delete file;
  ReplyToCommand(client, "[CS:GO Project] Stats dumped to %s", path);
  return Plugin_Handled;
}

// Command: writes everything the plugin knows to a file, for finding a problem.
public Action Command_DebugInfo(int client, int args) {
  char path[PLATFORM_MAX_PATH];
  BuildPath(Path_SM, path, sizeof(path), "data/csgo_project_debuginfo.txt");
  File file = OpenFile(path, "w");
  if (file == null) {
    ReplyToCommand(client, "[CS:GO Project] Could not open %s for writing.", path);
    return Plugin_Handled;
  }
  char mapName[PLATFORM_MAX_PATH];
  GetCurrentMap(mapName, sizeof(mapName));
  file.WriteLine("CS:GO Project version: %s", PLUGIN_VERSION);
  file.WriteLine("Game state: %s", g_StateNames[view_as<int>(g_GameState)]);
  file.WriteLine("Match ID: %s", g_MatchID);
  file.WriteLine("Loaded config: %s", g_LoadedConfigFile);
  file.WriteLine("Map: %s (map %d of %d)", mapName, g_MapNumber + 1, g_NumberOfMapsInSeries);
  file.WriteLine("Series score: %s %d - %d %s", g_TeamNames[TEAM1], g_TeamSeriesScore[TEAM1],
                 g_TeamSeriesScore[TEAM2], g_TeamNames[TEAM2]);
  file.WriteLine("Team sides: team1=%d team2=%d", g_TeamSide[TEAM1], g_TeamSide[TEAM2]);
  file.WriteLine("Paused: %d (technical: %d, pausing team: %d)", g_IsPaused, g_PauseIsTechnical,
                 view_as<int>(g_PausingTeam));
  file.WriteLine("Whitelist sizes: team1=%d team2=%d spec=%d moderators=%d",
                 g_TeamAuths[TEAM1].Length, g_TeamAuths[TEAM2].Length,
                 g_SpectatorAuths.Length, g_ModeratorAuths.Length);
  file.WriteLine("Players connected: %d", GetRealClientCount());
  delete file;
  ReplyToCommand(client, "[CS:GO Project] Debug info dumped to %s", path);
  return Plugin_Handled;
}

// ---------------------------------------------------------------------------
// !csgoproject help menu (get5's !get5 menu equivalent)
// ---------------------------------------------------------------------------
public Action Command_ContMenu(int client, int args) {
  if (!IsValidClient(client)) {
    return Plugin_Handled;
  }
  ContTier tier = GetPlayerTier(client);
  Csgop_Message(client, "CS:GO Project commands (your tier: {GREEN}%s{NORMAL}):",
               tier == ContTier_Moderator ? "Moderator" : (tier == ContTier_Captain ? "Captain" : "Player"));
  Csgop_Message(client, "{GREEN}!ready{NORMAL}/{GREEN}!unready{NORMAL} — ready up  |  {GREEN}!coach{NORMAL} — coach your team");
  Csgop_Message(client, "{GREEN}!report NAME REASON{NORMAL} — report a player (private)");
  Csgop_Message(client, "{GREEN}!tech{NORMAL} — technical pause (1 per team per game)  |  {GREEN}!unpause{NORMAL} — resume");
  Csgop_Message(client, "{GREEN}!surrender{NORMAL} — vote to surrender  |  {GREEN}!ffw{NORMAL}/{GREEN}!cancelffw{NORMAL} — forfeit win");
  Csgop_Message(client, "{GREEN}!stop{NORMAL} — both teams restore the last round");
  if (tier >= ContTier_Captain) {
    if (ModeUsesKnifeRound()) {
      Csgop_Message(client, "Captain: {GREEN}!timeout{NORMAL}/{GREEN}!pause{NORMAL} — tactical timeout  |  {GREEN}!stay{NORMAL}/{GREEN}!swap{NORMAL}/{GREEN}!ct{NORMAL}/{GREEN}!t{NORMAL} — knife decision  |  {GREEN}!ban MAP{NORMAL} — veto");
    } else {
      Csgop_Message(client, "Captain: {GREEN}!timeout{NORMAL}/{GREEN}!pause{NORMAL} — tactical timeout  |  {GREEN}!ban MAP{NORMAL} — veto  (sides are decided by the coin flip, not a knife round)");
    }
  }
  if (tier == ContTier_Moderator) {
    Csgop_Message(client, "Moderator (console): csgop_loadmatch, csgop_endmatch, csgop_status, csgop_forceready, csgop_pause/unpause, csgop_addplayer, csgop_loadbackup, csgop_dumpstats");
  }
  return Plugin_Handled;
}
