/**
 * =============================================================================
 * CS:GO Project — matchconfig.sp
 *
 * Match config loading (file + URL), the player whitelist sourced from the
 * external matchmaking database, tier resolution (Moderator/Captain/Player),
 * team placement, and series-state persistence across server restarts.
 * Mirrors get5's matchconfig.sp.
 * =============================================================================
 */

/**
 * External integration point #1 (matchmaking backend).
 *
 * The external matchmaking application should push a match onto this server
 * exactly like it would with get5: either
 *   - call `csgop_loadmatch_url <url>` via RCON, where <url> returns the match
 *     config, or
 *   - upload a config file and call `csgop_loadmatch <file>`.
 *
 * This helper exists so a future backend wire-up only has to touch one place.
 *
 * Expected config schema (KeyValues; a JSON equivalent for the HTTP endpoint
 * is documented in the README), modeled on get5's match schema:
 *
 *   "Match" {
 *     "matchid"          "12345"
 *     "mode"             "competitive"  // "competitive" (5v5) or "wingman" (2v2)
 *     "num_maps"         "1"            // 1 or 3 or 5 (odd)
 *     "players_per_team" "5"            // defaults to 5 competitive / 2 wingman
 *     "skip_veto"        "1"            // external app usually picks the map
 *     "skip_knife"       "0"            // competitive only; wingman uses a coin flip
 *     "maplist" { "de_mirage" "" "de_inferno" "" ... }
 *     "kind"             "5v5"          // for the server's name: 5v5, WM, CUP, LEAGUE or MAJOR
 *     "team1" {
 *       "name"    "Team Alpha"       // matchmaking: "Team <captain>" (11 Nov 2026)
 *       "captain" "76561198000000001" // any SteamID format accepted
 *       "players" { "76561198000000001" "PlayerName" ... }   // launcher username, forced in-game
 *       "ranks"   { "76561198000000001" "C1" ... }           // optional; "" = in placements
 *     }
 *     "team2" { ... }
 *     "spectators" { "players" { ... } }
 *     "cvars" { "mp_maxrounds" "24" }  // "hostname" here is ignored: servername.sp names the server
 *   }
 */
// UNFINISHED, so it is commented out: it never fetched a match, it only wrote a
// line in the log. To finish it, give your matchmaking an address that answers with a match config
// and load it here, like the commented line below. It is not needed for normal
// play: the host sends every match with csgop_loadmatch_url or its own file.
// void LoadMatchFromExternalSource() {
//   // LoadMatchFromUrl("https://backend.example.com/api/server/match_config");
//   LogMessage("[CS:GO Project] LoadMatchFromExternalSource() is a stub. " ...
//              "Configure the matchmaking backend to call csgop_loadmatch_url.");
// }

// ---------------------------------------------------------------------------
// Match config loading
// ---------------------------------------------------------------------------
bool LoadMatchConfig(const char[] config, char[] error, int errorLen, bool restoring = false) {
  if (g_GameState != ContState_None) {
    strcopy(error, errorLen, "Cannot load a match config while a match is already loaded. Use csgop_endmatch first.");
    return false;
  }

  char path[PLATFORM_MAX_PATH];
  strcopy(path, sizeof(path), config);
  if (!FileExists(path)) {
    // Also try relative to the sourcemod directory.
    BuildPath(Path_SM, path, sizeof(path), "%s", config);
    if (!FileExists(path)) {
      Format(error, errorLen, "Match config file not found: %s", config);
      return false;
    }
  }

  KeyValues kv = new KeyValues("Match");
  if (!kv.ImportFromFile(path)) {
    delete kv;
    Format(error, errorLen, "Failed to parse match config as KeyValues: %s", path);
    return false;
  }

  ResetMatchData();

  kv.GetString("matchid", g_MatchID, sizeof(g_MatchID), CONFIG_MATCHID_DEFAULT);
  kv.GetString("ready_url", g_ReadyUrl, sizeof(g_ReadyUrl), "");
  kv.GetString("abort_url", g_AbortUrl, sizeof(g_AbortUrl), "");

  // The game mode the launcher/host picked for this match. "game_mode" is
  // accepted as an alias so either spelling works from the launcher side.
  char modeName[32];
  kv.GetString("mode", modeName, sizeof(modeName), "");
  if (strlen(modeName) == 0) {
    kv.GetString("game_mode", modeName, sizeof(modeName), "competitive");
  }
  if (!ParseGameMode(modeName, g_MatchMode)) {
    delete kv;
    Format(error, errorLen,
           "Unknown game mode \"%s\" in the match config (use \"competitive\" or \"wingman\")",
           modeName);
    ResetMatchData();
    return false;
  }

  g_NumberOfMapsInSeries = kv.GetNum("num_maps", 1);
  g_PlayersPerTeam = kv.GetNum("players_per_team", GetModeDefaultPlayersPerTeam());
  g_SkipVeto = kv.GetNum("skip_veto", 1) != 0;
  g_SkipKnife = kv.GetNum("skip_knife", 0) != 0;

  if (g_NumberOfMapsInSeries < 1 || g_NumberOfMapsInSeries % 2 == 0) {
    delete kv;
    strcopy(error, errorLen, "num_maps must be an odd number >= 1");
    ResetMatchData();
    return false;
  }

  // --- Map list ---
  if (kv.JumpToKey("maplist")) {
    if (kv.GotoFirstSubKey(false)) {
      do {
        char mapName[PLATFORM_MAX_PATH];
        kv.GetSectionName(mapName, sizeof(mapName));
        if (strlen(mapName) > 0) {
          g_MapPoolList.PushString(mapName);
        }
      } while (kv.GotoNextKey(false));
      kv.GoBack();
    }
    kv.GoBack();
  }
  if (g_MapPoolList.Length == 0) {
    char currentMap[PLATFORM_MAX_PATH];
    GetCurrentMap(currentMap, sizeof(currentMap));
    g_MapPoolList.PushString(currentMap);
  }

  // --- Teams ---
  if (!LoadTeamDataFromKv(kv, "team1", TEAM1) || !LoadTeamDataFromKv(kv, "team2", TEAM2)) {
    delete kv;
    strcopy(error, errorLen, "Match config must contain team1 and team2 sections with players");
    ResetMatchData();
    return false;
  }
  Branding_ReadMatchKv(kv);
  // The mode for the server's name (servername.sp, 11 Nov 2026).
  ServerName_ReadMatchKv(kv);

  if (kv.JumpToKey("spectators")) {
    if (kv.JumpToKey("players")) {
      if (kv.GotoFirstSubKey(false)) {
        do {
          char auth[AUTH_LENGTH], steam64[AUTH_LENGTH];
          kv.GetSectionName(auth, sizeof(auth));
          if (ConvertAuthToSteam64(auth, steam64, sizeof(steam64))) {
            g_SpectatorAuths.PushString(steam64);
          }
        } while (kv.GotoNextKey(false));
        kv.GoBack();
      }
      kv.GoBack();
    }
    kv.GoBack();
  }

  // Put the server into this match's engine game mode (competitive or
  // wingman) before the map change further down, so the map loads with the
  // right rules, scoreboard and buy menu. Done here rather than at the end so
  // that the mode's server defaults are executed BEFORE the match config's
  // own cvars below, and the launcher's cvars win.
  ApplyEngineGameMode();

  // --- Optional server cvars from the config ---
  if (kv.JumpToKey("cvars")) {
    if (kv.GotoFirstSubKey(false)) {
      do {
        char cvarName[MAX_CVAR_LENGTH], cvarValue[MAX_CVAR_LENGTH];
        kv.GetSectionName(cvarName, sizeof(cvarName));
        kv.GetString(NULL_STRING, cvarValue, sizeof(cvarValue));
        // 11 Nov 2026: the server's name is set by servername.sp, in the
        // owner's format, after the configs; an older host still sends one.
        if (StrEqual(cvarName, "hostname", false)) {
          continue;
        }
        ServerCommand("%s %s", cvarName, cvarValue);
      } while (kv.GotoNextKey(false));
      kv.GoBack();
    }
    kv.GoBack();
  }
  delete kv;

  strcopy(g_LoadedConfigFile, sizeof(g_LoadedConfigFile), path);

  // Series setup: team1 defends CT first by default; the knife round (or, in
  // Wingman, the coin flip) decides the real starting sides.
  g_TeamSide[TEAM1] = CS_TEAM_CT;
  g_TeamSide[TEAM2] = CS_TEAM_T;
  g_MapNumber = 0;

  if (g_SkipVeto) {
    // Series maps are the first num_maps entries of the map list, in order.
    int count = g_NumberOfMapsInSeries;
    if (count > g_MapPoolList.Length) {
      count = g_MapPoolList.Length;
    }
    char mapName[PLATFORM_MAX_PATH];
    for (int i = 0; i < count; i++) {
      g_MapPoolList.GetString(i, mapName, sizeof(mapName));
      g_MapsToPlay.PushString(mapName);
    }
  }

  // Kick anyone that is not whitelisted for this match (moderators excluded).
  if (g_CheckAuthsCvar.BoolValue) {
    EnforceWhitelistOnConnectedPlayers();
  }

  ChangeState(g_SkipVeto ? ContState_Warmup : ContState_PreVeto);

  // Roster players already on the server get their launcher name + rank now;
  // late joiners get theirs in OnClientPostAdminCheck.
  Names_EnforceAll();
  // Team names on the scoreboard (every match since 11 Nov 2026); 
  // League also gets its logos and clan tags.
  Branding_OnMatchLoaded();
  // The server's name: ".gg/your-invite | <mode> - <match id>".
  ServerName_Apply();

  Call_StartForward(g_OnSeriesInit);
  Call_PushString(g_MatchID);
  Call_Finish();

  char details[512];
  char t1[128], t2[128];
  JsonEscape(g_TeamNames[TEAM1], t1, sizeof(t1));
  JsonEscape(g_TeamNames[TEAM2], t2, sizeof(t2));
  Format(details, sizeof(details),
         "\"num_maps\": %d, \"players_per_team\": %d, \"team1\": \"%s\", \"team2\": \"%s\"",
         g_NumberOfMapsInSeries, g_PlayersPerTeam, t1, t2);
  SendRemoteEvent("series_start", details);

  Csgop_MessageToAll("Match {GREEN}%s{NORMAL} loaded: {GREEN}%s{NORMAL} vs {GREEN}%s{NORMAL} (Bo%d).",
                    g_MatchID, g_TeamNames[TEAM1], g_TeamNames[TEAM2], g_NumberOfMapsInSeries);
  if (IsWingman()) {
    Csgop_MessageToAll("Mode: {GREEN}Wingman{NORMAL} — {GREEN}%dv%d{NORMAL}, first to {GREEN}%d{NORMAL} rounds, halves of {GREEN}%d{NORMAL}. Sides are decided by a {GREEN}coin flip{NORMAL}.",
                      g_PlayersPerTeam, g_PlayersPerTeam, GetRoundsToWinRegulation(),
                      GetRegulationHalfLength());
  } else {
    Csgop_MessageToAll("Mode: {GREEN}Competitive{NORMAL} — {GREEN}%dv%d{NORMAL}, first to {GREEN}%d{NORMAL} rounds, halves of {GREEN}%d{NORMAL}.",
                      g_PlayersPerTeam, g_PlayersPerTeam, GetRoundsToWinRegulation(),
                      GetRegulationHalfLength());
  }
  LogMessage("[CS:GO Project] Match %s loaded in %s mode (%d players per team).",
             g_MatchID, modeName, g_PlayersPerTeam);

  WriteSeriesStateFile();

  if (restoring) {
    // The caller (RestoreSeriesStateIfPresent) applies the saved map number
    // and series scores, then kicks off the correct stage itself.
    return true;
  }

  if (g_SkipVeto) {
    GoToMapOrSetupWarmup();
  } else {
    SetupWarmupStage();
    Csgop_MessageToAll("Map veto will begin when both teams are ready. Captains, type !ready.");
  }
  return true;
}

// Reads one team from the match file: players, name, tag and logo.
static bool LoadTeamDataFromKv(KeyValues kv, const char[] section, int teamIndex) {
  if (!kv.JumpToKey(section)) {
    return false;
  }
  kv.GetString("name", g_TeamNames[teamIndex], sizeof(g_TeamNames[]),
               teamIndex == TEAM1 ? "Team 1" : "Team 2");
  // League: the team's tag and logo (empty in ordinary matches).
  Branding_LoadTeamFromKv(kv, teamIndex);

  char captain[AUTH_LENGTH];
  kv.GetString("captain", captain, sizeof(captain), "");
  if (strlen(captain) > 0) {
    ConvertAuthToSteam64(captain, g_TeamCaptainAuths[teamIndex], sizeof(g_TeamCaptainAuths[]));
  }

  bool foundPlayers = false;
  if (kv.JumpToKey("players")) {
    if (kv.GotoFirstSubKey(false)) {
      do {
        char auth[AUTH_LENGTH], steam64[AUTH_LENGTH], playerName[MAX_NAME_LENGTH];
        kv.GetSectionName(auth, sizeof(auth));
        kv.GetString(NULL_STRING, playerName, sizeof(playerName), "");
        if (ConvertAuthToSteam64(auth, steam64, sizeof(steam64))) {
          g_TeamAuths[teamIndex].PushString(steam64);
          if (strlen(playerName) > 0) {
            g_PlayerNames.SetString(steam64, playerName);
          }
          // The launcher username: what the player is renamed to in-game.
          Names_SetLauncherName(steam64, playerName);
          foundPlayers = true;
        }
      } while (kv.GotoNextKey(false));
      kv.GoBack();
    }
    kv.GoBack();
  }
  // Rank tiers, appended to the forced names ("a player | C1") and coloured in chat.
  Names_LoadRanksFromKv(kv);

  // Default the captain to the first listed player if none was set.
  if (strlen(g_TeamCaptainAuths[teamIndex]) == 0 && g_TeamAuths[teamIndex].Length > 0) {
    g_TeamAuths[teamIndex].GetString(0, g_TeamCaptainAuths[teamIndex], sizeof(g_TeamCaptainAuths[]));
  }

  kv.GoBack();
  return foundPlayers;
}

/**
 * Loads a match config over HTTP (external matchmaking app integration).
 * Requires the SteamWorks extension; identical mechanism to get5_loadmatch_url.
 */
bool LoadMatchFromUrl(const char[] url) {
#if defined _SteamWorks_Included
  Handle request = Csgop_NewHttpRequest(k_EHTTPMethodGET, url);
  if (request == null) {
    LogError("[CS:GO Project] Failed to create HTTP request for %s", url);
    return false;
  }
  SteamWorks_SetHTTPRequestNetworkActivityTimeout(request, 10);
  SteamWorks_SetHTTPCallbacks(request, MatchConfigRequestCallback);
  return Http_Send(request, "match config download");
#else
  LogError("[CS:GO Project] csgop_loadmatch_url requires the SteamWorks extension " ...
           "(https://github.com/KyleSanderson/SteamWorks). URL was: %s", url);
  return false;
#endif
}

#if defined _SteamWorks_Included
// The host's answer with the match file has arrived: checks it and loads it.
public void MatchConfigRequestCallback(Handle request, bool failure, bool requestSuccessful,
                                       EHTTPStatusCode statusCode) {
  if (failure || !requestSuccessful) {
    LogError("[CS:GO Project] HTTP match config download failed (status %d)", statusCode);
    delete request;
    return;
  }
  // 10 Nov 2026 sweep: an error answer (404, 500 and so on) is an error page,
  // not a match config. It used to be saved and loaded like one, and loading
  // starts by clearing whatever match the server already had.
  int code = view_as<int>(statusCode);
  if (code < 200 || code >= 300) {
    LogError("[CS:GO Project] HTTP match config download failed (status %d); nothing was loaded.", code);
    delete request;
    return;
  }
  char remoteConfig[PLATFORM_MAX_PATH];
  BuildPath(Path_SM, remoteConfig, sizeof(remoteConfig), "configs/csgo_project/remote_match.cfg");
  // If the file could not be written, the copy on disk is the LAST match's
  // config; loading it would set up an old match again.
  if (!SteamWorks_WriteHTTPResponseBodyToFile(request, remoteConfig)) {
    LogError("[CS:GO Project] Could not save the downloaded match config to %s; nothing was loaded.", remoteConfig);
    delete request;
    return;
  }
  delete request;

  char error[256];
  if (!LoadMatchConfig(remoteConfig, error, sizeof(error))) {
    LogError("[CS:GO Project] Failed to load downloaded match config: %s", error);
  }
}
#endif
