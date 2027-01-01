/**
 * =============================================================================
 * CS:GO Project — seriesstate.sp
 *
 * Clearing everything about a match (ResetMatchData), and the small file that lets
 * a series carry on after a server restart.
 * =============================================================================
 */

#define SERIES_STATE_FILE "data/csgo_project_series_state.cfg"

// ---------------------------------------------------------------------------
// Match data reset / persistence
// ---------------------------------------------------------------------------
void ResetMatchData() {
  ResetAbandonState();  // Clear in-memory bans + abandon clocks for the new match.
  g_MatchMode = ContMode_Competitive;  // Overwritten by the match config's "mode" key.
  g_EngineModeNeedsMapReload = false;
  g_SeriesMapNeedsReload = false;
  Names_OnMatchReset();  // Forget usernames/ranks; give renamed players their names back.
  Branding_OnMatchReset();  // Clear scoreboard team names, league logos and clan tags.
  ServerName_OnMatchReset();  // No match mode for the server's name any more.
  Rewards_OnMatchReset();  // Forget who played which rounds (match drop eligibility).
  g_MatchID = CONFIG_MATCHID_DEFAULT;
  g_LoadedConfigFile[0] = '\0';
  g_ReadyUrl[0] = '\0';
  g_AbortUrl[0] = '\0';
  Coach_OnMatchReset();  // Forget who coached (coach.sp).
  Sides_Reset();  // No half-time swap waiting (whitelist.sp).
  ReadyUp_OnMatchReset();  // No failed-start send-off waiting for a match that is gone (readyup.sp).
  SpecHold_OnMatchReset();  // Forget who an admin held in spectate (teamlock.sp).
  g_TeamAuths[TEAM1].Clear();
  g_TeamAuths[TEAM2].Clear();
  g_SpectatorAuths.Clear();
  g_MapPoolList.Clear();
  g_MapsToPlay.Clear();
  g_MapBans.Clear();
  g_PlayerStats.Clear();
  g_TeamCaptainAuths[TEAM1][0] = '\0';
  g_TeamCaptainAuths[TEAM2][0] = '\0';
  g_TeamNames[TEAM1] = "Team 1";
  g_TeamNames[TEAM2] = "Team 2";
  g_TeamSeriesScore[TEAM1] = 0;
  g_TeamSeriesScore[TEAM2] = 0;
  g_MapNumber = 0;
  g_KnifeWinnerTeam = ContTeam_None;
  g_PendingWhitelistClear = false;
  g_ForfeitingTeam = ContTeam_None;
  ResetReadyStatus();
  DeleteTimerSafe(g_CountdownTimer);
  DeleteTimerSafe(g_KnifeDecisionTimer);
  DeleteTimerSafe(g_ForfeitTimer);
  // 7 Oct 2026: a match that ended while it was paused (a surrender, a
  // forfeit or csgop_endmatch during a technical pause or a timeout) left the
  // pause switched on. Nothing cleared it until the next map change, so a new
  // match on the same map started with timeouts refused as "already paused".
  // A new match never starts paused: the leftover is cleared here.
  // (Also the pause that holds the game for the knife winner's side
  // decision, when a match was force-ended in those 60 seconds. It has its
  // own flag, so nothing is sent when there is nothing to undo.)
  DeleteTimerSafe(g_PauseTimer);
  if (g_IsPaused || g_KnifeDecisionPauseOn) {
    ServerCommand("mp_unpause_match");
  }
  g_KnifeDecisionPauseOn = false;
  g_IsPaused = false;
  g_PauseIsTechnical = false;
  g_PauseHolding = false;
  g_PausingTeam = ContTeam_None;
  g_TeamReadyForUnpause[TEAM1] = false;
  g_TeamReadyForUnpause[TEAM2] = false;
  g_TeamEmptySince[TEAM1] = 0;
  g_TeamEmptySince[TEAM2] = 0;
  // 10 Nov 2026 sweep: these were only reset at a map load. A new match on
  // the map the server is already on (no map change) kept the last match's
  // used technical pauses and tactical timeouts, so a team could be told it
  // had already used its pause before playing a round, and a remembered
  // halftime could make the first halftime of the new match be skipped.
  g_TechPausesUsed[TEAM1] = 0;
  g_TechPausesUsed[TEAM2] = 0;
  ResetTacticalTimeouts();
  g_LastSideSwapTotalRounds = -1;
}

/**
 * Persists minimal series state so a crashed/restarted server can resume the
 * series (get5 keeps a similar "matchconfig backup").
 */
void WriteSeriesStateFile() {
  char path[PLATFORM_MAX_PATH];
  BuildPath(Path_SM, path, sizeof(path), SERIES_STATE_FILE);
  KeyValues kv = new KeyValues("SeriesState");
  kv.SetString("config", g_LoadedConfigFile);
  kv.SetNum("map_number", g_MapNumber);
  kv.SetNum("team1_series_score", g_TeamSeriesScore[TEAM1]);
  kv.SetNum("team2_series_score", g_TeamSeriesScore[TEAM2]);
  kv.ExportToFile(path);
  delete kv;
}

void DeleteSeriesStateFile() {
  char path[PLATFORM_MAX_PATH];
  BuildPath(Path_SM, path, sizeof(path), SERIES_STATE_FILE);
  if (FileExists(path)) {
    DeleteFile(path);
  }
}

// After a crash or restart: goes on with the series where it was.
bool RestoreSeriesStateIfPresent() {
  char path[PLATFORM_MAX_PATH];
  BuildPath(Path_SM, path, sizeof(path), SERIES_STATE_FILE);
  if (!FileExists(path)) {
    return false;
  }
  KeyValues kv = new KeyValues("SeriesState");
  if (!kv.ImportFromFile(path)) {
    delete kv;
    return false;
  }
  char config[PLATFORM_MAX_PATH];
  kv.GetString("config", config, sizeof(config));
  int mapNumber = kv.GetNum("map_number", 0);
  int score1 = kv.GetNum("team1_series_score", 0);
  int score2 = kv.GetNum("team2_series_score", 0);
  delete kv;

  char error[256];
  if (!LoadMatchConfig(config, error, sizeof(error), true)) {
    LogError("[CS:GO Project] Failed to restore series after restart: %s", error);
    DeleteSeriesStateFile();
    return false;
  }
  g_MapNumber = mapNumber;
  g_TeamSeriesScore[TEAM1] = score1;
  g_TeamSeriesScore[TEAM2] = score2;
  WriteSeriesStateFile();  // Re-persist the corrected map number/scores.
  LogMessage("[CS:GO Project] Restored series state (map %d, score %d-%d).",
             mapNumber + 1, score1, score2);

  if (g_SkipVeto || g_MapsToPlay.Length > g_MapNumber) {
    GoToMapOrSetupWarmup();
  } else {
    // Veto had not completed before the restart; run it again.
    SetupWarmupStage();
    Csgop_MessageToAll("Map veto will begin when both teams are ready. Captains, type !ready.");
  }
  return true;
}
